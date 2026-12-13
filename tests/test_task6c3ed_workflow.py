
"""Task 6C.3E-D2 — Cloud status workflow API tests."""

import os
import sys
import tempfile

from pathlib import Path
from unittest.mock import patch

from fastapi import HTTPException
from fastapi.testclient import TestClient


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

AGENCY_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
AGENCY_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
LOAD_ID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

with tempfile.TemporaryDirectory() as temp:
    os.environ["DISPATCHLY_DATA_DIR"] = temp
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
    os.environ["DISPATCHLY_ENV"] = "development"

    import auth_client
    import cloud_load_status

    from app import app

    role = {"value": "owner"}
    rpc_calls = []
    history_calls = []

    async def fake_authorize(request, allowed_roles):
        if request.headers.get("authorization") != (
            "Bearer qa-test-token"
        ):
            raise HTTPException(
                401, "Invalid session"
            )

        if request.headers.get("x-agency-id") != AGENCY_A:
            raise HTTPException(
                403, "Wrong agency"
            )

        if role["value"] not in allowed_roles:
            raise HTTPException(
                403, "Role denied"
            )

        return {
            "agency": {
                "id": AGENCY_A,
                "role": role["value"],
            }
        }

    async def fake_rpc(request, payload):
        assert payload["p_agency_id"] == AGENCY_A
        assert payload["p_load_id"] == LOAD_ID
        rpc_calls.append(payload)
        return LOAD_ID

    async def fake_events(
        request,
        agency_id,
        load_id,
    ):
        assert agency_id == AGENCY_A
        assert load_id == LOAD_ID
        history_calls.append(load_id)
        return []

    headers = {
        "Authorization": "Bearer qa-test-token",
        "X-Agency-ID": AGENCY_A,
    }

    status_url = (
        f"/api/cloud/loads/{LOAD_ID}/status"
    )

    events_url = (
        f"/api/cloud/loads/{LOAD_ID}/events"
    )

    with (
        patch.object(
            auth_client,
            "authorized_agency",
            side_effect=fake_authorize,
        ),
        patch.object(
            cloud_load_status,
            "call_transition_rpc",
            side_effect=fake_rpc,
        ),
        patch.object(
            cloud_load_status,
            "get_status_events",
            side_effect=fake_events,
        ),
        TestClient(app) as client,
    ):

        # Owner can dispatch.
        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "dispatched",
            },
        )

        assert response.status_code == 200, response.text
        assert response.json()["status"] == "dispatched"
        print("PASS: Owner status transition")

        stop_url = f"/api/cloud/loads/{LOAD_ID}/stops/{AGENCY_B}/status"
        assert client.put(
            stop_url, headers=headers,
            json={"expected_status":"pending","next_status":"in_progress"},
        ).status_code == 404
        print("PASS: Multi-stop status workflow remains disabled")

        # Manager can cancel with a reason.
        role["value"] = "manager"

        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "cancelled",
                "reason": "Broker cancelled the load",
            },
        )

        assert response.status_code == 200, response.text
        assert rpc_calls[-1]["p_reason"] == (
            "Broker cancelled the load"
        )
        print("PASS: Manager cancellation")

        # Dispatcher can update normal progress.
        role["value"] = "dispatcher"

        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "dispatched",
                "next_status": "picked_up",
            },
        )

        assert response.status_code == 200, response.text
        print("PASS: Dispatcher operational transition")

        before = len(rpc_calls)

        # Dispatcher cannot cancel.
        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "cancelled",
                "reason": "Broker cancelled the load",
            },
        )

        assert response.status_code == 403
        print("PASS: Dispatcher cancellation denied")

        # Accountant cannot change load status.
        role["value"] = "accountant"

        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "dispatched",
            },
        )

        assert response.status_code == 403
        print("PASS: Accountant write denied")

        # Accountant can read permitted history.
        response = client.get(
            events_url,
            headers=headers,
        )

        assert response.status_code == 200
        assert response.json() == []
        print("PASS: Accountant history read")

        role["value"] = "owner"

        # Session missing.
        response = client.put(
            status_url,
            headers={"X-Agency-ID": AGENCY_A},
            json={
                "expected_status": "booked",
                "next_status": "dispatched",
            },
        )

        assert response.status_code == 401
        print("PASS: Missing session rejected")

        # Wrong agency.
        response = client.put(
            status_url,
            headers={
                **headers,
                "X-Agency-ID": AGENCY_B,
            },
            json={
                "expected_status": "booked",
                "next_status": "dispatched",
            },
        )

        assert response.status_code == 403
        print("PASS: Cross-agency request rejected")

        # Missing cancellation reason.
        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "cancelled",
            },
        )

        assert response.status_code == 422
        print("PASS: Cancellation reason required")

        # No-op status transition.
        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "booked",
            },
        )

        assert response.status_code == 422
        print("PASS: No-op transition rejected")

        # Unknown status.
        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "unknown_status",
            },
        )

        assert response.status_code == 422
        print("PASS: Invalid status rejected")

        # Reject client-controlled agency.
        response = client.put(
            status_url,
            headers=headers,
            json={
                "expected_status": "booked",
                "next_status": "dispatched",
                "agency_id": AGENCY_B,
            },
        )

        assert response.status_code == 422
        print("PASS: Agency injection rejected")

        assert len(rpc_calls) == before
        print("PASS: Rejected calls never reach RPC")

        # Existing local SQLite mode is isolated.
        with patch.dict(
            os.environ,
            {"DISPATCHLY_AUTH_MODE": "local"},
        ):
            response = client.put(
                status_url,
                headers=headers,
                json={
                    "expected_status": "booked",
                    "next_status": "dispatched",
                },
            )

            assert response.status_code == 404
            print("PASS: Local mode remains isolated")

print("ALL STATUS WORKFLOW API TESTS PASSED")
