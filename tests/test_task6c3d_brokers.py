
"""Dispatchly TMS — Broker API authorization tests."""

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
BROKER_ID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

with tempfile.TemporaryDirectory() as temp:
    os.environ["DISPATCHLY_DATA_DIR"] = temp
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
    os.environ["DISPATCHLY_ENV"] = "development"
    os.environ["SUPABASE_URL"] = "https://example.supabase.co"
    os.environ["SUPABASE_PUBLISHABLE_KEY"] = "sb_publishable_test"

    import auth_client
    import cloud_broker_write
    from app import app

    role = "owner"
    calls = []

    async def fake_authorize(request, roles):
        if request.headers.get("authorization") != (
            "Bearer valid-test-token"
        ):
            raise HTTPException(401, "Invalid session")

        if request.headers.get("x-agency-id") != AGENCY_A:
            raise HTTPException(403, "Agency denied")

        if role not in roles:
            raise HTTPException(403, "Role denied")

        return {
            "user_id": "11111111-1111-4111-8111-111111111111",
            "agency": {
                "id": AGENCY_A,
                "name": "Agency A",
                "role": role,
            },
        }

    async def fake_rpc(request, function_name, payload):
        assert payload["p_agency_id"] == AGENCY_A
        calls.append((function_name, payload))
        return BROKER_ID

    headers = {
        "Authorization": "Bearer valid-test-token",
        "X-Agency-ID": AGENCY_A,
    }

    broker = {
        "name": "Example Logistics LLC",
        "mc": "123456",
        "email": "dispatch@example.com",
        "phone": "555-0100",
    }

    with patch.object(
        auth_client,
        "authorized_agency",
        side_effect=fake_authorize,
    ), patch.object(
        cloud_broker_write,
        "call_broker_rpc",
        side_effect=fake_rpc,
    ):
        with TestClient(app) as client:

            # Owner can create.
            response = client.post(
                "/api/cloud/brokers",
                headers=headers,
                json=broker,
            )
            assert response.status_code == 201, response.text
            assert response.json()["id"] == BROKER_ID
            assert calls[-1][0] == "dispatchly_create_broker"
            print("PASS: Owner can create broker")

            # Owner can edit broker.
            response = client.patch(
                f"/api/cloud/brokers/{BROKER_ID}",
                headers=headers,
                json={
                    **broker,
                    "phone": "555-0200",
                },
            )
            assert response.status_code == 200, response.text
            assert calls[-1][0] == "dispatchly_update_broker"
            assert calls[-1][1]["p_broker_id"] == BROKER_ID
            print("PASS: Owner can edit broker")

            before = len(calls)

            # Missing session.
            response = client.post(
                "/api/cloud/brokers",
                headers={"X-Agency-ID": AGENCY_A},
                json=broker,
            )
            assert response.status_code == 401
            print("PASS: Missing session rejected")

            # Cross-agency access.
            response = client.post(
                "/api/cloud/brokers",
                headers={
                    **headers,
                    "X-Agency-ID": AGENCY_B,
                },
                json=broker,
            )
            assert response.status_code == 403
            print("PASS: Cross-agency write rejected")

            # Dispatcher cannot create or edit.
            role = "dispatcher"
            assert client.post(
                "/api/cloud/brokers",
                headers=headers,
                json=broker,
            ).status_code == 403

            assert client.patch(
                f"/api/cloud/brokers/{BROKER_ID}",
                headers=headers,
                json=broker,
            ).status_code == 403
            print("PASS: Dispatcher write rejected")

            role = "owner"

            # Reject invalid email.
            response = client.post(
                "/api/cloud/brokers",
                headers=headers,
                json={**broker, "email": "invalid-email"},
            )
            assert response.status_code == 422
            print("PASS: Invalid email rejected")

            # Reject attempted agency injection.
            response = client.post(
                "/api/cloud/brokers",
                headers=headers,
                json={**broker, "agency_id": AGENCY_B},
            )
            assert response.status_code == 422
            print("PASS: Agency injection rejected")

            # None of the rejected calls reached PostgreSQL.
            assert len(calls) == before

            # Existing SQLite endpoints remain locked.
            assert client.get("/api/loads").status_code == 503
            print("PASS: Legacy SQLite API remains blocked")

print("ALL BROKER API TESTS PASSED")
