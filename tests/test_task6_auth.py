
"""Dispatchly TMS Task 6 authentication tests.

Uses a temporary SQLite database and mocked Supabase
responses. Does not access the live Supabase project.
"""

import os
import sys
import tempfile

from pathlib import Path
from unittest.mock import patch

from fastapi import HTTPException
from fastapi.testclient import TestClient


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))


with tempfile.TemporaryDirectory() as scratch:

    os.environ["DISPATCHLY_DATA_DIR"] = scratch
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"

    os.environ["SUPABASE_URL"] = (
        "https://example.supabase.co"
    )

    os.environ["SUPABASE_PUBLISHABLE_KEY"] = (
        "sb_publishable_example"
    )

    import auth_client
    from app import app

    user_id = "00000000-0000-4000-8000-000000000001"
    agency_a = "00000000-0000-4000-8000-000000000002"
    agency_b = "00000000-0000-4000-8000-000000000003"

    async def mock_supabase_get(
        path,
        token,
        params=None,
    ):
        if token != "verified-test-token":
            raise HTTPException(
                401, "Invalid or expired session"
            )

        if path == "/auth/v1/user":
            return {
                "id": user_id,
                "email": "test@example.test",
            }

        if path == "/rest/v1/agency_members":
            return [{
                "agency_id": agency_a,
                "role": "dispatcher",
                "status": "active",
            }]

        if path == "/rest/v1/agencies":
            return [
                {
                    "id": agency_a,
                    "name": "Test Agency",
                    "status": "active",
                },
                {
                    "id": agency_b,
                    "name": "Other Agency",
                    "status": "active",
                },
            ]

        raise AssertionError(path)

    with TestClient(app) as client:

        # The health endpoint stays accessible.
        assert client.get(
            "/api/health"
        ).status_code == 200

        # Login page and public configuration.
        assert client.get("/").status_code == 200

        assert client.get(
            "/api/auth/config"
        ).status_code == 200

        # Legacy SQLite endpoints must be blocked.
        assert client.get(
            "/api/loads"
        ).status_code == 503

        assert client.post(
            "/api/carriers",
            json={"name": "Unauthorized"},
        ).status_code == 503

        # Missing token must be rejected.
        assert client.get(
            "/api/auth/me"
        ).status_code == 401

        with patch.object(
            auth_client,
            "_supabase_get",
            side_effect=mock_supabase_get,
        ):

            headers = {
                "Authorization": (
                    "Bearer verified-test-token"
                )
            }

            # Verified test identity.
            me = client.get(
                "/api/auth/me",
                headers=headers,
            )

            assert me.status_code == 200, me.text
            assert len(me.json()["agencies"]) == 1

            # Assigned agency is accessible.
            allowed = client.get(
                "/api/auth/agency-check",
                headers={
                    **headers,
                    "X-Agency-ID": agency_a,
                },
            )

            assert allowed.status_code == 200

            # Another agency must be forbidden.
            denied = client.get(
                "/api/auth/agency-check",
                headers={
                    **headers,
                    "X-Agency-ID": agency_b,
                },
            )

            assert denied.status_code == 403

            # Invalid token must be rejected.
            invalid = client.get(
                "/api/auth/me",
                headers={
                    "Authorization": "Bearer forged"
                },
            )

            assert invalid.status_code == 401

    print(
        "PASS: legacy endpoints fail closed "
        "in Supabase mode"
    )

    print(
        "PASS: authorized agency accepted; "
        "another agency denied; invalid token rejected"
    )
