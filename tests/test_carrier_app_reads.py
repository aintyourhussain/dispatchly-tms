"""Exercise the carrier HTTP routes and real PDF renderer with mocked Supabase."""

import io
import json
import os
import sys
from pathlib import Path
from unittest.mock import patch

import httpx
from fastapi.testclient import TestClient
from pypdf import PdfReader

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

# These tests use cloud routes only, so importing the app must not create a
# local SQLite database when the script is run outside the offline runner.
with patch.dict(os.environ, {"DISPATCHLY_AUTH_MODE": "supabase", "DISPATCHLY_ENV": "development"}):
    from app import app

ROOT = "/api/carrier/v1"
AGENCY = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
CARRIER = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
USER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
LOAD = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
INVOICE = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
OTHER = "ffffffff-ffff-4fff-8fff-ffffffffffff"
VOID = "abababab-abab-4bab-8bab-abababababab"
DRAFT = "cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd"
PAID = "efefefef-efef-4fef-8fef-efefefefefef"
HEADERS = {"Authorization": "Bearer mock-carrier", "X-Agency-Id": AGENCY, "X-Carrier-Id": CARRIER}
SCOPE = {"agency_id": AGENCY, "carrier_id": CARRIER}
INV = {
    **SCOPE, "id": INVOICE, "invoice_number": "INV-2026-000001", "status": "issued",
    "payment_status": "partially_paid", "fee_type": "flat", "fee_bps": 0, "weekly_fee_cents": 9000,
    "total_gross_cents": 0, "fee_cents": 9000, "recorded_payment_cents": 2500, "outstanding_cents": 6500,
    "period_start": "2026-01-12", "period_end": "2026-01-18", "issued_date": "2026-01-19",
}
LINE = {
    **SCOPE, "id": OTHER, "invoice_id": INVOICE, "load_id": None, "line_type": "weekly_flat",
    "description": "Weekly dispatch service", "gross_cents": 0, "fee_bps": 0, "fee_cents": 9000,
    "voided_at": None,
}
TOTALS = {
    "currency": "USD", "total_loads": 4, "active_loads": 2, "delivered_loads": 2,
    "pending_pods": 1, "awaiting_pod_review": 1, "verified_pods": 1, "total_trucks": 2, "total_drivers": 3,
    "delivered_gross_cents": "345000", "dispatch_fee_cents": "9000",
    "recorded_payment_cents": "2500", "outstanding_cents": "6500", "unknown_invoice_balances": 0,
}
state = {"active": True, "wrong_line": False, "wrong_record": False}
requests = []
client_type = httpx.AsyncClient


def provider(request):
    requests.append(request)
    assert request.headers["apikey"] == "sb_publishable_mobile_test"
    bearer = request.headers["authorization"]
    if request.url.path == "/auth/v1/user":
        if bearer != "Bearer mock-carrier":
            return httpx.Response(401, json={"message": "rejected JWT"})
        return httpx.Response(200, json={"id": USER, "email": "test@example.invalid", "email_confirmed_at": "2026-01-01"})
    assert bearer == "Bearer mock-carrier"
    name = request.url.path.split("/")[-1]
    body = json.loads(request.content)
    assert name != "dispatchly_carrier_app_workspace"
    if not state["active"] or body["p_agency_id"] != AGENCY or body["p_carrier_id"] != CARRIER:
        return httpx.Response(403, json={"code": "42501"})
    if name == "dispatchly_carrier_app_dashboard":
        return httpx.Response(200, json=TOTALS)
    operation = name.removeprefix("dispatchly_carrier_app_")
    if operation == "list":
        collection = body["p_collection"]
        if collection == "invoices":
            assert body["p_status"] in (None, "issued")
            return httpx.Response(200, json={"items": [INV], "next_offset": None})
        record = {**SCOPE, "id": LOAD}
        if collection == "loads":
            assert body["p_status"] == "delivered" and body["p_truck_id"] == OTHER
            assert body["p_offset"] == 2 and body["p_limit"] == 1
            record.update(load_number="M-100", status="delivered", stops=[{
                "sequence_no":1,"stop_type":"pickup","location":"Dallas, TX","status":"completed",
            }])
        elif collection == "fleet":
            record.update(unit_number="T-100", availability="assigned", current_assignment={"load_id": LOAD})
        elif collection == "drivers":
            record.update(name="Driver Test", availability="available")
        else:
            raise AssertionError(collection)
        if state["wrong_record"]:
            record["carrier_id"] = OTHER
        return httpx.Response(200, json={"items": [record], "next_offset": 3 if collection == "loads" else None})
    if operation == "load":
        if body["p_load_id"] != LOAD:
            return httpx.Response(400, json={"code": "P0002"})
        return httpx.Response(200, json={**SCOPE, "id": LOAD, "load_number": "M-100", "pod_status": "uploaded",
            "stops":[{"sequence_no":1,"stop_type":"pickup","location":"Dallas, TX","status":"completed"}]})
    if operation in ("invoice", "payments"):
        iid = body["p_invoice_id"]
        if iid not in (INVOICE, VOID, PAID):
            return httpx.Response(400, json={"code": "P0002"})
        if operation == "payments":
            return httpx.Response(200, json={"items": [{**SCOPE, "id": OTHER, "invoice_id": iid, "amount_cents": 2500}], "next_offset": None})
        inv, line = dict(INV), dict(LINE)
        if iid == VOID:
            inv.update(id=VOID, status="void", payment_status="void", outstanding_cents=0, recorded_payment_cents=0)
            line.update(invoice_id=VOID, voided_at="2026-01-20T12:15:00+00:00")
        elif iid == PAID:
            inv.update(id=PAID, status="paid", payment_status="paid", outstanding_cents=0, recorded_payment_cents=9000)
            line.update(invoice_id=PAID)
        if state["wrong_line"]:
            line["agency_id"] = OTHER
        return httpx.Response(200, json={"invoice": inv, "lines": [line], "agency_name": "Agency test", "carrier_name": "Carrier test"})
    if operation == "activity":
        assert body["p_load_id"] in (None, LOAD)
        items = [{**SCOPE, "id": LOAD, "load_id": LOAD, "event_type": "load_created"}]
        return httpx.Response(200, json={"items": items, "next_offset": None})
    raise AssertionError(operation)


def upstream_client(*args, **kwargs):
    return client_type(*args, transport=httpx.MockTransport(provider), **kwargs)


with patch.dict(os.environ, {
    "DISPATCHLY_AUTH_MODE": "supabase",
    "SUPABASE_URL": "https://supabase.example.invalid",
    "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_mobile_test",
}), patch.object(httpx, "AsyncClient", side_effect=upstream_client), TestClient(app) as client:
    assert client.get(ROOT + "/dashboard").status_code == 401
    assert client.get(ROOT + "/dashboard", headers={**HEADERS, "Authorization": "Bearer expired"}).status_code == 401
    assert client.get(ROOT + "/dashboard", headers={"Authorization": HEADERS["Authorization"]}).status_code == 400
    for forged in ({"X-Agency-Id": OTHER}, {"X-Carrier-Id": OTHER}):
        assert client.get(ROOT + "/dashboard", headers={**HEADERS, **forged}).status_code == 403
    state["active"] = False
    assert client.get(ROOT + "/dashboard", headers=HEADERS).status_code == 403
    state["active"] = True
    assert client.get(ROOT + "/dashboard", headers=HEADERS).json() == TOTALS
    path = f"{ROOT}/loads?offset=2&limit=1&status=delivered&truck_id={OTHER}"
    records = client.get(path, headers=HEADERS)
    assert records.status_code == 200 and records.json()["next_offset"] == 3
    assert records.json()["items"][0]["stops"][0]["location"] == "Dallas, TX"
    assert "no-store" in records.headers["cache-control"]
    state["wrong_record"] = True
    assert client.get(path, headers=HEADERS).status_code == 503
    state["wrong_record"] = False
    assert client.get(ROOT + "/loads?limit=101", headers=HEADERS).status_code == 422
    load_details = client.get(f"{ROOT}/loads/{LOAD}", headers=HEADERS).json()
    assert load_details["pod_status"] == "uploaded" and load_details["stops"][0]["sequence_no"] == 1
    assert client.get(f"{ROOT}/loads/{OTHER}", headers=HEADERS).status_code == 404
    assert client.get(ROOT + "/fleet", headers=HEADERS).json()["items"][0]["current_assignment"]["load_id"] == LOAD
    assert client.get(ROOT + "/drivers", headers=HEADERS).json()["items"][0]["availability"] == "available"
    assert client.get(ROOT + "/invoices?status=draft", headers=HEADERS).status_code == 422
    assert client.get(ROOT + "/invoices", headers=HEADERS).json()["items"][0]["payment_status"] == "partially_paid"
    assert client.get(f"{ROOT}/invoices/{DRAFT}", headers=HEADERS).status_code == 404
    assert client.get(f"{ROOT}/invoices/{DRAFT}/pdf", headers=HEADERS).status_code == 404
    assert client.get(f"{ROOT}/invoices/{INVOICE}", headers=HEADERS).json()["invoice"]["outstanding_cents"] == 6500
    assert client.get(f"{ROOT}/invoices/{INVOICE}/payments", headers=HEADERS).json()["items"][0]["amount_cents"] == 2500
    assert client.post(f"{ROOT}/invoices/{INVOICE}/payments", headers=HEADERS, json={}).status_code == 405
    for iid, label in ((INVOICE, "Weekly dispatch service"), (PAID, "PAID INVOICE"), (VOID, "VOID INVOICE")):
        response = client.get(f"{ROOT}/invoices/{iid}/pdf", headers=HEADERS)
        assert response.status_code == 200 and response.headers["content-type"] == "application/pdf"
        assert label in PdfReader(io.BytesIO(response.content)).pages[0].extract_text()
    state["wrong_line"] = True
    assert client.get(f"{ROOT}/invoices/{INVOICE}/pdf", headers=HEADERS).status_code == 503
    state["wrong_line"] = False
    for path in ("/activity", f"/loads/{LOAD}/activity"):
        assert client.get(ROOT + path, headers=HEADERS).json()["items"][0]["event_type"] == "load_created"
    assert client.get(ROOT + "/activity?offset=-1", headers=HEADERS).status_code == 422

print("PASS carrier read HTTP routes, scope enforcement, pagination, unofficial invoice denial and official PDFs")
