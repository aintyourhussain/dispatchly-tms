
"""Task 6C.3E-C3 — Fleet API authorization tests."""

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
TRUCK = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
DRIVER = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"

with tempfile.TemporaryDirectory() as temp:
    os.environ["DISPATCHLY_DATA_DIR"] = temp
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
    os.environ["DISPATCHLY_ENV"] = "development"

    import auth_client
    import cloud_fleet_write
    from app import app

    current_role = {"value": "owner"}
    writes = []

    async def fake_authorize(request, allowed_roles):
        if request.headers.get("authorization") != (
            "Bearer qa-test-token"
        ):
            raise HTTPException(401, "Invalid session")

        if request.headers.get("x-agency-id") != AGENCY_A:
            raise HTTPException(403, "Wrong agency")

        if current_role["value"] not in allowed_roles:
            raise HTTPException(403, "Role denied")

        return {
            "agency": {
                "id": AGENCY_A,
                "role": current_role["value"],
            }
        }

    async def fake_rpc(request, function_name, payload):
        assert payload["p_agency_id"] == AGENCY_A
        writes.append((function_name, payload))
        return TRUCK if "truck" in function_name else DRIVER

    async def fake_read(
        request, resource, agency_id, carrier_id=None
    ):
        assert agency_id == AGENCY_A
        return []

    headers = {
        "Authorization": "Bearer qa-test-token",
        "X-Agency-ID": AGENCY_A,
    }

    truck = {
        "carrier_id": CARRIER,
        "unit_number": "QA-101",
        "equipment": "Dry Van",
    }

    driver = {
        "carrier_id": CARRIER,
        "name": "QA Test Driver",
        "phone": "555-0100",
    }

    with (
        patch.object(
            auth_client,
            "authorized_agency",
            side_effect=fake_authorize,
        ),
        patch.object(
            cloud_fleet_write,
            "fleet_rpc",
            side_effect=fake_rpc,
        ),
        patch.object(
            cloud_fleet_write,
            "fleet_read",
            side_effect=fake_read,
        ),
        TestClient(app) as client,
    ):
        result = client.post(
            "/api/cloud/trucks", headers=headers, json=truck
        )
        assert result.status_code == 201, result.text
        assert writes[-1][0] == "dispatchly_create_truck"
        print("PASS: Owner creates truck")

        result = client.patch(
            f"/api/cloud/trucks/{TRUCK}",
            headers=headers,
            json={
                "unit_number": "QA-102",
                "equipment": "Flatbed",
                "status": "active",
            },
        )
        assert result.status_code == 200, result.text
        assert writes[-1][0] == "dispatchly_update_truck"
        print("PASS: Owner edits truck")

        result = client.post(
            "/api/cloud/drivers", headers=headers, json=driver
        )
        assert result.status_code == 201, result.text
        assert writes[-1][0] == "dispatchly_create_driver"
        print("PASS: Owner creates driver")

        result = client.patch(
            f"/api/cloud/drivers/{DRIVER}",
            headers=headers,
            json={
                "name": "Updated QA Driver",
                "phone": "555-0200",
                "status": "inactive",
            },
        )
        assert result.status_code == 200, result.text
        assert writes[-1][0] == "dispatchly_update_driver"
        print("PASS: Owner edits driver")

        current_role["value"] = "manager"
        result = client.post(
            "/api/cloud/trucks", headers=headers, json=truck
        )
        assert result.status_code == 201
        print("PASS: Manager creates truck")

        current_role["value"] = "dispatcher"
        for url in ("/api/cloud/trucks", "/api/cloud/drivers"):
            result = client.get(url, headers=headers)
            assert result.status_code == 200
        print("PASS: Dispatcher can read fleet")

        before = len(writes)
        result = client.post(
            "/api/cloud/trucks", headers=headers, json=truck
        )
        assert result.status_code == 403
        print("PASS: Dispatcher cannot create")

        current_role["value"] = "owner"

        result = client.post(
            "/api/cloud/trucks",
            headers={**headers, "X-Agency-ID": AGENCY_B},
            json=truck,
        )
        assert result.status_code == 403
        print("PASS: Cross-agency API write rejected")

        result = client.post(
            "/api/cloud/trucks",
            headers={"X-Agency-ID": AGENCY_A},
            json=truck,
        )
        assert result.status_code == 401
        print("PASS: Missing session rejected")

        result = client.post(
            "/api/cloud/trucks",
            headers=headers,
            json={**truck, "agency_id": AGENCY_B},
        )
        assert result.status_code == 422
        print("PASS: Agency injection rejected")

        result = client.patch(
            f"/api/cloud/drivers/{DRIVER}",
            headers=headers,
            json={
                "name": "QA Test Driver",
                "phone": None,
                "status": "unknown",
            },
        )
        assert result.status_code == 422
        print("PASS: Invalid status rejected")

        result = client.patch(
            f"/api/cloud/trucks/{TRUCK}",
            headers=headers,
            json={
                "unit_number": "QA-102",
                "equipment": "Flatbed",
                "status": "active",
                "carrier_id": CARRIER,
            },
        )
        assert result.status_code == 422
        print("PASS: Carrier reassignment rejected")

        assert len(writes) == before
        print("PASS: Rejected requests never reached RPC")

        with patch.dict(
            os.environ,
            {"DISPATCHLY_AUTH_MODE": "local"},
        ):
            result = client.post(
                "/api/cloud/trucks",
                headers=headers,
                json=truck,
            )
            assert result.status_code == 404
            print("PASS: Local mode isolated")

print("ALL FLEET API TESTS PASSED")
