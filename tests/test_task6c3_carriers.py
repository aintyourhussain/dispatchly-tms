
"""Dispatchly TMS — Task 6C.3 carrier API tests."""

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
CARRIER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

with tempfile.TemporaryDirectory() as temp:
    os.environ["DISPATCHLY_DATA_DIR"] = temp
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
    os.environ["DISPATCHLY_ENV"] = "development"
    os.environ["SUPABASE_URL"] = (
        "https://example.supabase.co"
    )
    os.environ["SUPABASE_PUBLISHABLE_KEY"] = (
        "sb_publishable_test"
    )

    import auth_client
    import cloud_carrier_write
    from app import app

    current_role = "owner"
    rpc_calls = []

    async def fake_authorize(request, allowed_roles):
        token = request.headers.get(
            "authorization", ""
        )

        if token != "Bearer valid-test-token":
            raise HTTPException(
                401, "Invalid or missing session"
            )

        selected_agency = request.headers.get(
            "x-agency-id"
        )

        if selected_agency != AGENCY_A:
            raise HTTPException(
                403, "Agency access denied"
            )

        if current_role not in allowed_roles:
            raise HTTPException(
                403, "Role not permitted"
            )

        return {
            "user_id": "11111111-1111-4111-8111-111111111111",
            "agency": {
                "id": AGENCY_A,
                "name": "Test Agency",
                "role": current_role,
            },
        }

    async def fake_rpc(request, function_name, payload):
        rpc_calls.append((function_name, payload))

        assert payload["p_agency_id"] == AGENCY_A

        if function_name not in {
            "dispatchly_create_carrier",
            "dispatchly_update_carrier_terms",
        }:
            raise AssertionError("Unexpected RPC")

        return CARRIER

    headers = {
        "Authorization": "Bearer valid-test-token",
        "X-Agency-ID": AGENCY_A,
    }

    with patch.object(
        auth_client,
        "authorized_agency",
        side_effect=fake_authorize,
    ), patch.object(
        cloud_carrier_write,
        "_post_rpc",
        side_effect=fake_rpc,
    ):
        with TestClient(app) as client:

            # 1. Owner creates percentage-based carrier.
            response = client.post(
                "/api/cloud/carriers",
                headers=headers,
                json={
                    "legal_name": "ABC Trucking LLC",
                    "usdot": "1234567",
                    "mc": "765432",
                    "fee_type": "percentage",
                    "fee_bps": 700,
                    "weekly_fee_cents": 0,
                },
            )

            assert response.status_code == 201, response.text
            assert response.json()["id"] == CARRIER

            name, payload = rpc_calls[-1]
            assert name == "dispatchly_create_carrier"
            assert payload["p_fee_bps"] == 700

            print("PASS: Owner can create carrier")

            # 2. Owner updates pricing to flat weekly fee.
            response = client.patch(
                f"/api/cloud/carriers/{CARRIER}/terms",
                headers=headers,
                json={
                    "fee_type": "flat",
                    "fee_bps": 0,
                    "weekly_fee_cents": 30000,
                },
            )

            assert response.status_code == 200, response.text

            name, payload = rpc_calls[-1]
            assert name == "dispatchly_update_carrier_terms"
            assert payload["p_carrier_id"] == CARRIER
            assert payload["p_weekly_fee_cents"] == 30000

            print("PASS: Owner can update agency pricing")

            calls_before = len(rpc_calls)

            # 3. Missing token.
            response = client.post(
                "/api/cloud/carriers",
                headers={"X-Agency-ID": AGENCY_A},
                json={"legal_name": "No Session LLC"},
            )

            assert response.status_code == 401
            assert len(rpc_calls) == calls_before

            print("PASS: Missing session rejected")

            # 4. Cross-agency write.
            response = client.post(
                "/api/cloud/carriers",
                headers={
                    **headers,
                    "X-Agency-ID": AGENCY_B,
                },
                json={"legal_name": "Other Agency LLC"},
            )

            assert response.status_code == 403
            assert len(rpc_calls) == calls_before

            print("PASS: Cross-agency write rejected")

            # 5. Dispatcher cannot create or edit.
            current_role = "dispatcher"

            response = client.post(
                "/api/cloud/carriers",
                headers=headers,
                json={"legal_name": "Not Authorized LLC"},
            )
            assert response.status_code == 403

            response = client.patch(
                f"/api/cloud/carriers/{CARRIER}/terms",
                headers=headers,
                json={"fee_type": "percentage", "fee_bps": 500},
            )
            assert response.status_code == 403
            assert len(rpc_calls) == calls_before

            print("PASS: Dispatcher carrier writes rejected")

            # 6. Invalid fee combination.
            current_role = "owner"

            response = client.post(
                "/api/cloud/carriers",
                headers=headers,
                json={
                    "legal_name": "Invalid Fee LLC",
                    "fee_type": "flat",
                    "fee_bps": 700,
                    "weekly_fee_cents": 30000,
                },
            )

            assert response.status_code == 422
            assert len(rpc_calls) == calls_before

            print("PASS: Invalid fee combination rejected")

            # 7. Client cannot supply its own agency ID.
            response = client.post(
                "/api/cloud/carriers",
                headers=headers,
                json={
                    "legal_name": "Injected Agency LLC",
                    "agency_id": AGENCY_B,
                },
            )

            assert response.status_code == 422
            assert len(rpc_calls) == calls_before

            print("PASS: Body agency injection rejected")

            # 8. Old SQLite endpoints stay blocked.
            response = client.get("/api/loads")
            assert response.status_code == 503

            print("PASS: Legacy SQLite APIs remain blocked")

print("ALL TASK 6C.3 CARRIER API TESTS PASSED")
