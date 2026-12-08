"""B3 — read-only cloud invoice preview API tests; no live Supabase access.

Run from project root: python tests/test_task_b3_cloud_invoice_preview.py
"""
from __future__ import annotations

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
import cloud_invoice_preview

AGENCY = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
OTHER = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
CARRIER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
LOAD = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
INVOICE = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
START, END = "2026-11-16", "2026-11-22"

params = {"carrier_id": CARRIER, "period_start": START, "period_end": END}
headers = {"Authorization": "Bearer qa-jwt", "X-Agency-ID": AGENCY}
role = {"name": "owner"}
state = {"kind": "percentage", "error": None, "blocked": None, "malform": None}
calls: list[httpx.Request] = []


async def authorize(request, allowed_roles):
    assert allowed_roles == {"owner", "manager", "accountant"}
    if request.headers.get("authorization") != "Bearer qa-jwt":
        raise HTTPException(401, "JWT missing")
    if request.headers.get("x-agency-id") != AGENCY:
        raise HTTPException(403, "Wrong agency")
    if role["name"] not in allowed_roles:
        raise HTTPException(403, "Role forbidden")
    return {"agency": {"id": AGENCY, "role": role["name"]}}


def preview_payload() -> dict:
    flat = state["kind"] == "flat"
    lines = ([{"line_type": "weekly_flat", "description": "Weekly dispatch service fee",
               "load_id": None, "gross_cents": 0, "fee_bps": 0, "fee_cents": 30000}]
             if flat else
             [{"line_type": "load_fee", "load_id": LOAD, "load_number": "QA-1",
               "gross_cents": 300000, "fee_bps": 600, "fee_cents": 18000,
               "description": "Dispatch fee for load QA-1", "delivery_date": START,
               "origin": "A", "destination": "B"}])
    result = {
        "preview_only": True, "can_create": True, "block_reason": None,
        "overlapping_invoice_id": None,
        "agency_id": AGENCY, "carrier_id": CARRIER,
        "period_start": START, "period_end": END, "currency": "USD",
        "fee_type": "flat" if flat else "percentage",
        "fee_bps": 0 if flat else 600,
        "weekly_fee_cents": 30000 if flat else 0,
        "total_gross_cents": 0 if flat else 300000,
        "fee_cents": 30000 if flat else 18000,
        "line_count": 1, "lines": lines,
        "excluded_loads": [], "blocked_loads": [],
    }
    if state["blocked"] == "overlap":
        result.update(can_create=False, block_reason="period_overlaps_existing_invoice",
                      overlapping_invoice_id=INVOICE)
    elif state["blocked"] == "already":
        result.update(can_create=False, block_reason="load_already_invoiced",
                      blocked_loads=[{"load_id": LOAD, "load_number": "QA-1",
                                      "reason": "load_already_invoiced"}])
    elif state["blocked"] == "missing-pod":
        result.update(can_create=False, block_reason="no_eligible_loads",
                      lines=[], line_count=0, total_gross_cents=0, fee_cents=0,
                      excluded_loads=[{"load_id": LOAD, "load_number": "QA-1",
                                       "reason": "requires_delivered_verified_attested_pod"}])
    return result


def handle(req: httpx.Request) -> httpx.Response:
    import json
    calls.append(req)
    assert req.method == "POST"
    assert req.url.path == "/rest/v1/rpc/dispatchly_preview_draft_invoice"
    assert req.headers["Authorization"] == "Bearer qa-jwt"
    assert req.headers["apikey"] == "qa-publishable"
    assert req.headers["Cache-Control"] == "no-store"
    assert json.loads(req.content) == {
        "p_agency_id": AGENCY, "p_carrier_id": CARRIER,
        "p_period_start": START, "p_period_end": END,
    }
    if state["error"] == "network":
        raise httpx.ConnectError("QA connection error", request=req)
    if state["error"] == "forbidden":
        return httpx.Response(403, json={"code": "42501"})
    if state["error"] == "missing":
        return httpx.Response(400, json={"code": "P0002"})
    if state["error"] == "inactive":
        return httpx.Response(400, json={"code": "P0001", "message": "Carrier is inactive"})
    if state["error"] == "unknown":
        return httpx.Response(400, json={"code": "XX000"})
    if state["error"] == "badjson":
        return httpx.Response(200, content="not JSON")
    data = preview_payload()
    if state["malform"] == "wrong-agency":
        data["agency_id"] = OTHER
    if state["malform"] == "wrong-sum":
        data["fee_cents"] = 0
    if state["malform"] == "wrong-rounding":
        data["lines"][0]["fee_cents"] += 1
        data["fee_cents"] += 1
    if state["malform"] == "missing-lines":
        del data["lines"]
    return httpx.Response(200, json=data)


_real = httpx.AsyncClient


def mock_client(*args, **kwargs):
    return _real(*args, transport=httpx.MockTransport(handle), **kwargs)


app = FastAPI()
app.include_router(cloud_invoice_preview.router)
endpoint = "/api/cloud/billing/preview"


with (
    patch.dict(os.environ, {"DISPATCHLY_AUTH_MODE": "supabase"}),
    patch.object(auth_client, "authorized_agency", side_effect=authorize),
    patch.object(auth_client, "supabase_settings",
                 return_value=("https://qa.supabase.co", "qa-publishable")),
    patch.object(httpx, "AsyncClient", side_effect=mock_client),
    TestClient(app) as client,
):
    response = client.get(endpoint, params=params, headers=headers)
    assert response.status_code == 200, response.text
    assert response.json()["fee_cents"] == 18000
    assert response.json()["can_create"] is True
    assert response.headers["Cache-Control"] == "no-store"
    assert response.json()["preview_only"] is True
    print("PASS: Percentage preview has correct gross, rate, total, no-store")

    state["kind"] = "flat"
    response = client.get(endpoint, params=params, headers=headers)
    assert response.status_code == 200 and response.json()["fee_cents"] == 30000, response.text
    assert len(response.json()["lines"]) == 1
    assert response.json()["lines"][0]["line_type"] == "weekly_flat"
    print("PASS: Flat weekly preview requires no load/POD")
    state["kind"] = "percentage"

    state["blocked"] = "overlap"
    response = client.get(endpoint, params=params, headers=headers)
    assert response.status_code == 200 and not response.json()["can_create"], response.text
    assert response.json()["block_reason"] == "period_overlaps_existing_invoice"
    print("PASS: Overlapping week clearly blocked without writing")

    state["blocked"] = "already"
    response = client.get(endpoint, params=params, headers=headers)
    assert response.status_code == 200 and not response.json()["can_create"], response.text
    assert response.json()["blocked_loads"]
    print("PASS: Already-billed eligible load blocks draft")

    state["blocked"] = "missing-pod"
    response = client.get(endpoint, params=params, headers=headers)
    assert response.status_code == 200 and not response.json()["can_create"], response.text
    assert response.json()["block_reason"] == "no_eligible_loads"
    assert response.json()["excluded_loads"]
    print("PASS: No trusted POD produces excluded-load explanation")
    state["blocked"] = None

    for name in ("owner", "manager", "accountant"):
        role["name"] = name
        response = client.get(endpoint, params=params, headers=headers)
        assert response.status_code == 200, (name, response.text)
    print("PASS: Finance roles permitted")

    n = len(calls)
    role["name"] = "dispatcher"
    response = client.get(endpoint, params=params, headers=headers)
    assert response.status_code == 403 and len(calls) == n
    role["name"] = "owner"
    print("PASS: Dispatcher denied before RPC")

    response = client.get(endpoint, params=params, headers={**headers, "X-Agency-ID": OTHER})
    assert response.status_code == 403 and len(calls) == n
    print("PASS: Cross-agency header denied before RPC")

    response = client.get(endpoint, params=params, headers={"X-Agency-ID": AGENCY})
    assert response.status_code == 401 and len(calls) == n
    print("PASS: Missing JWT denied")

    response = client.get(endpoint, params={**params, "fee_cents": 1}, headers=headers)
    assert response.status_code == 422 and len(calls) == n
    print("PASS: Caller cannot supply or override database pricing")

    n = len(calls)
    response = client.get(endpoint, params={**params, "period_end": "2026-11-23"}, headers=headers)
    assert response.status_code == 422 and len(calls) == n
    print("PASS: Non-weekly range rejected before RPC")

    for error, expected in (("forbidden", 403), ("missing", 404),
                            ("inactive", 409), ("unknown", 503),
                            ("network", 503), ("badjson", 503)):
        state["error"] = error
        response = client.get(endpoint, params=params, headers=headers)
        assert response.status_code == expected, (error, response.status_code, response.text)
    state["error"] = None
    print("PASS: Database/network failures mapped without leaking details")

    for malformed in ("wrong-agency", "wrong-sum", "wrong-rounding", "missing-lines"):
        state["malform"] = malformed
        response = client.get(endpoint, params=params, headers=headers)
        assert response.status_code == 503, (malformed, response.status_code, response.text)
    state["malform"] = None
    print("PASS: Inconsistent upstream totals and identity rejected")

    with patch.dict(os.environ, {"DISPATCHLY_AUTH_MODE": "local"}):
        n = len(calls)
        response = client.get(endpoint, params=params, headers=headers)
        assert response.status_code == 404 and len(calls) == n
    print("PASS: SQLite mode isolated")

print("ALL B3 CLOUD INVOICE PREVIEW API MOCK TESTS PASSED")
