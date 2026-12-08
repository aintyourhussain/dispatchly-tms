
"""Dispatchly TMS — Task 6C cloud API tests."""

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
USER_ID = "11111111-1111-4111-8111-111111111111"
CARRIER_A = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

with tempfile.TemporaryDirectory() as temp:
    os.environ["DISPATCHLY_DATA_DIR"] = temp
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
    os.environ["DISPATCHLY_ENV"] = "development"
    os.environ["SUPABASE_URL"] = "https://example.supabase.co"
    os.environ["SUPABASE_PUBLISHABLE_KEY"] = "sb_publishable_test"

    import auth_client
    from app import app

    role = "owner"
    data_queries = []

    async def fake_supabase_get(path, token, params=None):
        if token != "test-valid-token":
            raise HTTPException(401, "Invalid token")

        if path == "/auth/v1/user":
            return {
                "id": USER_ID,
                "email": "test@example.test",
            }

        if path == "/rest/v1/agency_members":
            return [{
                "agency_id": AGENCY_A,
                "role": role,
                "status": "active",
            }]

        if path == "/rest/v1/agencies":
            return [
                {
                    "id": AGENCY_A,
                    "name": "Agency A",
                    "status": "active",
                },
                {
                    "id": AGENCY_B,
                    "name": "Agency B",
                    "status": "active",
                },
            ]

        # Every cloud business query must be agency-scoped.
        assert params is not None
        assert params["agency_id"] == f"eq.{AGENCY_A}"
        assert params["limit"] == "100"

        data_queries.append(path)

        if path == "/rest/v1/agency_carriers":
            return [{
                "carrier_id": CARRIER_A,
                "status": "active",
                "carrier": {
                    "id": CARRIER_A,
                    "legal_name": "ABC Trucking",
                    "usdot": "1234567",
                    "mc": "765432",
                },
            }]

        if path == "/rest/v1/brokers":
            return [{
                "id": USER_ID,
                "name": "Test Broker",
            }]

        if path == "/rest/v1/loads":
            return [{
                "id": USER_ID,
                "load_number": "TMS-1001",
                "carrier_id": CARRIER_A,
                "origin": "Savannah, GA",
                "destination": "Dallas, TX",
                "gross_cents": 250000,
                "status": "booked",
            }]

        if path == "/rest/v1/invoices":
            return [{
                "id": USER_ID,
                "carrier_id": CARRIER_A,
                "fee_cents": 17500,
                "status": "draft",
            }]

        raise AssertionError(f"Unexpected API: {path}")

    headers = {
        "Authorization": "Bearer test-valid-token",
        "X-Agency-ID": AGENCY_A,
    }

    with patch.object(
        auth_client,
        "_supabase_get",
        side_effect=fake_supabase_get,
    ):
        with TestClient(app) as client:

            # Unauthenticated access must fail.
            response = client.get("/api/cloud/loads")
            assert response.status_code == 401, response.text

            # Another agency must be forbidden.
            response = client.get(
                "/api/cloud/loads",
                headers={
                    **headers,
                    "X-Agency-ID": AGENCY_B,
                },
            )
            assert response.status_code == 403, response.text

            # The authorized agency can read its records.
            for endpoint in (
                "carriers",
                "brokers",
                "loads",
                "invoices",
            ):
                response = client.get(
                    f"/api/cloud/{endpoint}",
                    headers=headers,
                )
                assert response.status_code == 200, (
                    endpoint, response.text
                )
                assert isinstance(response.json(), list)

            assert len(data_queries) == 4

            # Dispatchers cannot access billing.
            role = "dispatcher"

            response = client.get(
                "/api/cloud/loads",
                headers=headers,
            )
            assert response.status_code == 200

            response = client.get(
                "/api/cloud/invoices",
                headers=headers,
            )
            assert response.status_code == 403

            # Viewers cannot access operational records.
            role = "viewer"

            response = client.get(
                "/api/cloud/loads",
                headers=headers,
            )
            assert response.status_code == 403

            # Legacy SQLite API remains blocked.
            response = client.get("/api/loads")
            assert response.status_code == 503

    print("PASS: Missing session rejected")
    print("PASS: Cross-agency access rejected")
    print("PASS: Authorized cloud reads allowed")
    print("PASS: Cloud queries scoped to agency")
    print("PASS: Dispatcher cannot access invoices")
    print("PASS: Viewer cannot access operational loads")
    print("PASS: Legacy SQLite API remains blocked")
