"""B5 mock API tests: no Supabase network or writes. Run from project root."""
import copy
import os
import sys
from pathlib import Path
from unittest.mock import patch
from uuid import UUID
import httpx
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import auth_client
import cloud_invoice_read as read
import cloud_invoice_pdf as pdf

A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
C = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
I = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
L = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
D = "ffffffff-ffff-4fff-8fff-ffffffffffff"
H = {"Authorization": "Bearer qa-token", "X-Agency-ID": A}
state = {"mode": "percentage", "role": "owner", "fault": None}
calls = []

async def auth(request, roles):
    assert roles == {"owner", "manager", "accountant"}
    if request.headers.get("authorization") != H["Authorization"]:
        raise HTTPException(401)
    if request.headers.get("x-agency-id") != A or state["role"] not in roles:
        raise HTTPException(403)
    return {"agency": {"id": A, "name": "Development Agency", "role": state["role"]}}


def fixture():
    flat = state["mode"] == "flat"
    inv = {"id": I, "agency_id": A, "carrier_id": C, "invoice_number": None,
           "status": "draft", "period_start": "2026-11-17", "period_end": "2026-11-23",
           "fee_type": state["mode"], "fee_bps": 0 if flat else 600,
           "weekly_fee_cents": 30000 if flat else 0,
           "total_gross_cents": 0 if flat else 200000, "fee_cents": 30000 if flat else 12000}
    line = {"id": D, "agency_id": A, "carrier_id": C, "invoice_id": I,
            "load_id": None if flat else L, "line_type": "weekly_flat" if flat else "load_fee",
            "description": "Weekly dispatch service fee" if flat else "Dispatch fee for load QA-1 <test> & safe",
            "gross_cents": inv["total_gross_cents"], "fee_bps": inv["fee_bps"],
            "fee_cents": inv["fee_cents"], "voided_at": None}
    return {"invoice": inv, "lines": [line], "agency_name": "Development Agency", "carrier_name": "Sample Carrier", "currency": "USD"}


def handler(req):
    calls.append(req)
    assert req.method == "GET" and req.headers["Authorization"] == H["Authorization"]
    assert req.headers["apikey"] == "qa-public" and req.url.params["agency_id"] == f"eq.{A}"
    data = fixture()
    fault = state["fault"]
    if fault == "network":
        raise httpx.ConnectError("QA", request=req)
    if req.url.path.endswith("/invoices"):
        assert req.url.params["id"] == f"eq.{I}"
        if fault == "issued": data["invoice"]["status"] = "issued"
        if fault in ("official-issued", "official-paid", "official-void"):
            status = fault.split("-")[1]
            data["invoice"].update(status=status, invoice_number="INV-2026-000001", issued_date="2026-11-24", recorded_payment_cents=data["invoice"]["fee_cents"] if status=="paid" else 0)
        if fault == "wrong-agency": data["invoice"]["agency_id"] = B
        result = [] if fault == "missing" else [data["invoice"]]
    elif req.url.path.endswith("/invoice_lines"):
        assert req.url.params["invoice_id"] == f"eq.{I}" and req.url.params["carrier_id"] == f"eq.{C}"
        result = data["lines"]
        if fault == "official-void": result[0]["voided_at"] = "2026-11-24T00:00:00Z"
        if fault == "bad-total": result[0]["fee_cents"] += 1
        if fault == "wrong-carrier": result[0]["carrier_id"] = B
        if fault == "truncated":
            return httpx.Response(206, json=result, headers={"Content-Range": "0-0/2"})
    elif req.url.path.endswith("/agency_carriers"):
        assert req.url.params["carrier_id"] == f"eq.{C}"
        result = [{"carrier_id": C, "carrier": {"id": C, "legal_name": "Sample Carrier"}}]
    else:
        raise AssertionError(req.url.path)
    cr = f"0-{len(result)-1}/{len(result)}" if result else "*/0"
    return httpx.Response(200, json=result, headers={"Content-Range": cr})


def main():
    app = FastAPI()
    app.include_router(read.router)
    app.include_router(pdf.router)
    original = httpx.AsyncClient
    base = f"/api/cloud/invoices/{I}"
    with patch.dict(os.environ, {"DISPATCHLY_AUTH_MODE": "supabase"}), \
         patch.object(auth_client, "authorized_agency", side_effect=auth), \
         patch.object(auth_client, "supabase_settings", return_value=("https://qa.supabase.co", "qa-public")), \
         patch.object(httpx, "AsyncClient", side_effect=lambda *a, **kw: original(*a, transport=httpx.MockTransport(handler), **kw)), \
         TestClient(app) as client:
        for mode, expected in [("percentage", 12000), ("flat", 30000)]:
            state["mode"] = mode
            r = client.get(base, headers=H)
            assert r.status_code == 200 and r.json()["invoice"]["fee_cents"] == expected, r.text
            r = client.get(base + "/pdf", headers=H)
            assert r.status_code == 200 and r.content.startswith(b"%PDF-"), r.status_code
            assert r.headers["content-type"] == "application/pdf" and "no-store" in r.headers["cache-control"]
            assert f"draft-{I}.pdf" in r.headers["content-disposition"]
            print(f"PASS: {mode} details and private PDF")
        for role in ("owner", "manager", "accountant"):
            state["role"] = role
            assert client.get(base + "/pdf", headers=H).status_code == 200
        print("PASS: Finance roles permitted")
        state["role"] = "dispatcher"
        n = len(calls)
        assert client.get(base + "/pdf", headers=H).status_code == 403
        state["role"] = "owner"
        assert client.get(base + "/pdf", headers={**H, "X-Agency-ID": B}).status_code == 403
        assert client.get(base + "/pdf", headers={}).status_code == 401
        assert len(calls) == n
        print("PASS: Unauthorized role, agency and missing JWT denied")
        for fault, expected in [("missing", 404), ("issued", 409), ("wrong-agency", 503), ("bad-total", 503), ("wrong-carrier", 503), ("truncated", 503), ("network", 503)]:
            state["fault"] = fault
            r = client.get(base + "/pdf", headers=H)
            assert r.status_code == expected, (fault, r.status_code, r.text)
            print(f"PASS: {fault} rejected")
        for status in ("issued", "paid", "void"):
            state["fault"] = "official-"+status
            r = client.get(base + "/pdf", headers=H)
            assert r.status_code == 200 and r.content.startswith(b"%PDF-") and f"{status}-{I}.pdf" in r.headers["content-disposition"], (status,r.status_code)
            print(f"PASS: official {status} PDF endpoint")
        state["fault"] = None
        with patch.dict(os.environ, {"DISPATCHLY_AUTH_MODE": "local"}):
            n = len(calls)
            assert client.get(base + "/pdf", headers=H).status_code == 404
            assert len(calls) == n
        print("PASS: Local mode remains isolated")
    print("ALL B5 DRAFT INVOICE API AND PDF MOCK TESTS PASSED")

if __name__ == "__main__":
    main()
