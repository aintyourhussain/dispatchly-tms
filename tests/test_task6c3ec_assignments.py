
"""Task 6C.3E-C — Assignment API authorization tests."""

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
TRUCK_ID = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
DRIVER_ID = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"

with tempfile.TemporaryDirectory() as temp:
    os.environ["DISPATCHLY_DATA_DIR"] = temp
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
    os.environ["DISPATCHLY_ENV"] = "development"
    os.environ["SUPABASE_URL"] = "https://example.supabase.co"
    os.environ["SUPABASE_PUBLISHABLE_KEY"] = "sb_publishable_test"

    import auth_client
    import cloud_load_assignment
    from app import app

    context = {"role": "owner"}
    calls = []

    async def fake_authorize(request, allowed_roles):
        if request.headers.get("authorization") != (
            "Bearer valid-test-token"
        ):
            raise HTTPException(401, "Invalid session")

        if request.headers.get("x-agency-id") != AGENCY_A:
            raise HTTPException(403, "Agency denied")

        if context["role"] not in allowed_roles:
            raise HTTPException(403, "Role denied")

        return {
            "agency": {
                "id": AGENCY_A,
                "role": context["role"],
            }
        }

    async def fake_rpc(request, payload):
        assert payload["p_agency_id"] == AGENCY_A
        assert payload["p_load_id"] == LOAD_ID
        calls.append(payload)
        return LOAD_ID

    headers = {
        "Authorization": "Bearer valid-test-token",
        "X-Agency-ID": AGENCY_A,
    }

    body = {
        "truck_id": TRUCK_ID,
        "driver_id": DRIVER_ID,
    }

    path = f"/api/cloud/loads/{LOAD_ID}/assignment"

    with patch.object(
        auth_client,
        "authorized_agency",
        side_effect=fake_authorize,
    ), patch.object(
        cloud_load_assignment,
        "call_assignment_rpc",
        side_effect=fake_rpc,
    ):
        with TestClient(app) as client:

            # Owner assignment.
            response = client.put(
                path, headers=headers, json=body
            )
            assert response.status_code == 200, response.text
            assert response.json()["id"] == LOAD_ID
            assert calls[-1]["p_truck_id"] == TRUCK_ID
            assert calls[-1]["p_driver_id"] == DRIVER_ID
            print("PASS: Owner can assign resources")

            # Manager assignment.
            context["role"] = "manager"
            response = client.put(
                path, headers=headers, json=body
            )
            assert response.status_code == 200, response.text
            print("PASS: Manager can assign resources")

            before = len(calls)

            # Missing session.
            response = client.put(
                path,
                headers={"X-Agency-ID": AGENCY_A},
                json=body,
            )
            assert response.status_code == 401
            print("PASS: Missing session rejected")

            # Cross-agency request.
            response = client.put(
                path,
                headers={
                    **headers,
                    "X-Agency-ID": AGENCY_B,
                },
                json=body,
            )
            assert response.status_code == 403
            print("PASS: Wrong agency rejected")

            # Dispatcher and Accountant cannot write.
            for role in ("dispatcher", "accountant", "viewer"):
                context["role"] = role
                response = client.put(
                    path, headers=headers, json=body
                )
                assert response.status_code == 403
                print(f"PASS: {role} write rejected")

            context["role"] = "owner"

            # Invalid truck UUID.
            response = client.put(
                path,
                headers=headers,
                json={**body, "truck_id": "not-a-uuid"},
            )
            assert response.status_code == 422
            print("PASS: Invalid truck UUID rejected")

            # Incomplete assignment.
            response = client.put(
                path,
                headers=headers,
                json={"truck_id": TRUCK_ID},
            )
            assert response.status_code == 422
            print("PASS: Missing driver rejected")

            # Reject client-supplied agency ID.
            response = client.put(
                path,
                headers=headers,
                json={**body, "agency_id": AGENCY_B},
            )
            assert response.status_code == 422
            print("PASS: Agency injection rejected")

            # Reject client-supplied load status.
            response = client.put(
                path,
                headers=headers,
                json={**body, "status": "dispatched"},
            )
            assert response.status_code == 422
            print("PASS: Status injection rejected")

            assert len(calls) == before
            print("PASS: Rejected calls never reached RPC")

            # Supabase assignment route is not available
            # in local SQLite mode.
            with patch.dict(
                os.environ,
                {"DISPATCHLY_AUTH_MODE": "local"},
            ):
                response = client.put(
                    path, headers=headers, json=body
                )
                assert response.status_code == 404
                print("PASS: Local mode unchanged")

print("ALL ASSIGNMENT API TESTS PASSED")
