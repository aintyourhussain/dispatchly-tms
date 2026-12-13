
"""Task 6C.3E — Cloud load API tests."""

import base64
import json
import os
import sys
import tempfile

from pathlib import Path
from io import BytesIO
from unittest.mock import patch

from fastapi import HTTPException
from fastapi.testclient import TestClient
from PyPDF2 import PdfWriter


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

AGENCY_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
AGENCY_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
CARRIER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
BROKER = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
LOAD_ID = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"

with tempfile.TemporaryDirectory() as temp:
    os.environ["DISPATCHLY_DATA_DIR"] = temp
    os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
    os.environ["DISPATCHLY_ENV"] = "development"
    os.environ["SUPABASE_URL"] = "https://example.supabase.co"
    os.environ["SUPABASE_PUBLISHABLE_KEY"] = "sb_publishable_test"

    import auth_client
    import cloud_load_write
    from app import app

    current_role = "owner"
    calls = []
    stop_schema_missing = {"value": False}

    async def fake_authorize(request, allowed_roles):
        if request.headers.get("authorization") != (
            "Bearer valid-test-token"
        ):
            raise HTTPException(401, "Invalid session")

        if request.headers.get("x-agency-id") != AGENCY_A:
            raise HTTPException(403, "Wrong agency")

        if current_role not in allowed_roles:
            raise HTTPException(403, "Role denied")

        return {
            "agency": {
                "id": AGENCY_A,
                "role": current_role,
            }
        }

    async def fake_rpc(request, function_name, payload):
        assert payload["p_agency_id"] == AGENCY_A
        calls.append((function_name, payload))
        if stop_schema_missing["value"] and function_name.endswith("_with_stops"):
            raise HTTPException(
                503, {"code":"multi_stop_setup_incomplete"}
            )
        return LOAD_ID

    headers = {
        "Authorization": "Bearer valid-test-token",
        "X-Agency-ID": AGENCY_A,
    }

    load = {
        "carrier_id": CARRIER,
        "broker_id": BROKER,
        "load_number": "QA-10001",
        "origin": "Dallas, TX",
        "destination": "Atlanta, GA",
        "pickup_date": "2026-11-23",
        "delivery_date": "2026-11-25",
        "gross_cents": 250000,
    }
    stops = [
        {"stop_type":"pickup","location":"Dallas, TX","scheduled_date":"2026-11-23"},
        {"stop_type":"delivery","location":"Memphis, TN","scheduled_date":"2026-11-24"},
        {"stop_type":"delivery","location":"Atlanta, GA","scheduled_date":"2026-11-25"},
    ]

    with patch.object(
        auth_client,
        "authorized_agency",
        side_effect=fake_authorize,
    ), patch.object(
        cloud_load_write,
        "call_load_rpc",
        side_effect=fake_rpc,
    ):
        with TestClient(app) as client:

            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json=load,
            )
            assert response.status_code == 201, response.text
            assert response.json()["id"] == LOAD_ID
            assert calls[-1][0] == "dispatchly_create_load"
            print("PASS: Owner creates load")

            single_route = [
                {"stop_type":"pickup","location":"Dallas, TX","scheduled_date":"2026-11-23"},
                {"stop_type":"delivery","location":"Atlanta, GA","scheduled_date":"2026-11-25"},
            ]
            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={**load, "stops":single_route},
            )
            assert response.status_code == 201, response.text
            assert calls[-1][0] == "dispatchly_create_load_with_stops"

            stop_schema_missing["value"] = True
            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={**load, "stops":single_route},
            )
            assert response.status_code == 201, response.text
            assert calls[-2][0] == "dispatchly_create_load_with_stops"
            assert calls[-1][0] == "dispatchly_create_load"
            count = len(calls)
            response = client.post("/api/cloud/loads", headers=headers, json={
                **load, "stops": [{**single_route[0], "facility": "Retain this facility"}, single_route[1]],
            })
            assert response.status_code == 503 and response.json()["detail"]["code"] == "multi_stop_setup_incomplete"
            assert len(calls) == count + 1 and calls[-1][0] == "dispatchly_create_load_with_stops"
            stop_schema_missing["value"] = False
            print("PASS: Single-route create falls back when stop schema is unavailable")

            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={**load, "stops":stops},
            )
            assert response.status_code == 201, response.text
            assert calls[-1][0] == "dispatchly_create_load_with_stops"
            assert calls[-1][1]["p_stops"][1]["location"] == "Memphis, TN"
            before_invalid = len(calls)
            invalid_stops = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={**load, "stops":[stops[1],stops[0]]},
            )
            assert invalid_stops.status_code == 422
            assert len(calls) == before_invalid
            print("PASS: Ordered stop validation and atomic multi-stop load writer selection")

            document = BytesIO()
            writer = PdfWriter()
            for _ in range(14):
                writer.add_blank_page(612, 792)
            writer.write(document)
            original = document.getvalue()
            imported = client.post(
                "/api/cloud/loads/import-with-document", headers=headers,
                data={"draft": json.dumps({**load, "stops":stops, "reviewed": True})},
                files={"document": ("rate.pdf", original, "application/pdf")},
            )
            assert imported.status_code == 201, imported.text
            function, payload = calls[-1]
            assert function == "dispatchly_import_load_with_confirmation_stops"
            assert payload["p_stops"][2]["location"] == "Atlanta, GA"
            assert payload["p_existing_broker_id"] == BROKER
            assert base64.b64decode(payload["p_data_base64"]) == original
            invalid = client.post(
                "/api/cloud/loads/import-with-document", headers=headers,
                data={"draft": json.dumps({**load, "reviewed": True})},
                files={"document": ("rate.pdf", b"invalid", "application/pdf")},
            )
            assert invalid.status_code == 415
            print("PASS: Multipart import preserves the original 14-page PDF and rejects invalid files")

            response = client.patch(
                f"/api/cloud/loads/{LOAD_ID}",
                headers=headers,
                json={**load, "stops":stops, "gross_cents": 275000},
            )
            assert response.status_code == 200, response.text
            assert calls[-1][0] == "dispatchly_update_load_with_stops"
            assert calls[-1][1]["p_load_id"] == LOAD_ID
            print("PASS: Owner edits load")

            before = len(calls)

            response = client.post(
                "/api/cloud/loads",
                headers={"X-Agency-ID": AGENCY_A},
                json=load,
            )
            assert response.status_code == 401
            print("PASS: Missing session denied")

            response = client.post(
                "/api/cloud/loads",
                headers={
                    **headers,
                    "X-Agency-ID": AGENCY_B,
                },
                json=load,
            )
            assert response.status_code == 403
            print("PASS: Wrong agency denied")

            current_role = "dispatcher"

            assert client.post(
                "/api/cloud/loads",
                headers=headers,
                json=load,
            ).status_code == 403

            assert client.patch(
                f"/api/cloud/loads/{LOAD_ID}",
                headers=headers,
                json=load,
            ).status_code == 403

            current_role = "owner"
            print("PASS: Dispatcher writes denied")

            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={
                    **load,
                    "pickup_date": "2026-11-26",
                    "delivery_date": "2026-11-25",
                },
            )
            assert response.status_code == 422
            print("PASS: Reversed dates rejected")

            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={**load, "gross_cents": -100},
            )
            assert response.status_code == 422
            print("PASS: Negative gross rejected")

            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={**load, "agency_id": AGENCY_B},
            )
            assert response.status_code == 422
            print("PASS: Agency injection rejected")

            response = client.post(
                "/api/cloud/loads",
                headers=headers,
                json={**load, "status": "delivered"},
            )
            assert response.status_code == 422
            print("PASS: Status injection rejected")

            assert len(calls) == before, (
                "Rejected requests reached the database RPC"
            )

            assert client.get("/api/loads").status_code == 503
            print("PASS: Legacy SQLite API remains blocked")

print("ALL LOAD API TESTS PASSED")
