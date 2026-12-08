"""Dispatchly E5-C2 FastAPI recovery checks (mocked; no live Supabase)."""
from __future__ import annotations

import base64
import hashlib
import os
import sys
from pathlib import Path
from unittest.mock import AsyncMock, patch

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import cloud_pod
import cloud_pod_recovery

AGENCY = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
OTHER_AGENCY = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
CARRIER = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
LOAD = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
DOC = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
PATH = f"{AGENCY}/{CARRIER}/{LOAD}/{DOC}.pdf"
PDF = b"%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

RESERVED = {
    "document_id": DOC,
    "state": "reserved",
    "bucket_id": "dispatchly-documents",
    "object_path": PATH,
    "filename": "qa-pod.pdf",
    "mime_type": "application/pdf",
    "expected_size_bytes": len(PDF),
    "recovery_count": 1,
}
COMPLETED = {
    "document_id": DOC,
    "state": "already_completed",
    "pod_status": "uploaded",
}

role = {"value": "owner"}
scenario = {"recovery": RESERVED, "database_error": None}
rpc_calls = []

async def fake_authorize(request, allowed_roles):
    cloud_pod.cloud_only()
    if request.headers.get("authorization") != "Bearer qa-jwt":
        raise HTTPException(401, "Missing JWT")
    if request.headers.get("x-agency-id") != AGENCY:
        raise HTTPException(403, "Wrong agency")
    if role["value"] not in allowed_roles:
        raise HTTPException(403, "Role not allowed")
    return AGENCY, {"Authorization": "Bearer qa-jwt", "apikey": "qa-publishable"}

async def fake_rpc(headers, name, payload):
    rpc_calls.append((name, payload))
    assert payload["p_agency_id"] == AGENCY
    assert payload["p_load_id"] == LOAD
    assert payload["p_document_id"] == DOC
    if name == "dispatchly_recover_pod_reservation":
        if scenario["database_error"]:
            raise scenario["database_error"]
        return scenario["recovery"]
    if name == "dispatchly_complete_pod_upload_attested":
        assert payload["p_sha256"] == hashlib.sha256(PDF).hexdigest()
        assert payload["p_size_bytes"] == len(PDF)
        assert payload["p_mime_type"] == "application/pdf"
        assert len(payload["p_signature"]) == 64
        return DOC
    raise AssertionError("Unexpected RPC: " + name)

app = FastAPI()
app.include_router(cloud_pod_recovery.router)
url = f"/api/cloud/loads/{LOAD}/pod/{DOC}/recover"
headers = {
    "Authorization": "Bearer qa-jwt",
    "X-Agency-ID": AGENCY,
    "X-Filename": "qa-pod.pdf",
    "Content-Type": "application/pdf",
}
QA_KEY = base64.b64encode(bytes(range(32))).decode("ascii")

with (
    patch.dict(os.environ, {
        "DISPATCHLY_AUTH_MODE": "supabase",
        "DISPATCHLY_POD_ATTESTATION_KEY_B64": QA_KEY,
    }),
    patch.object(cloud_pod, "agency_context", side_effect=fake_authorize),
    patch.object(cloud_pod, "rpc", new=AsyncMock(side_effect=fake_rpc)),
    patch.object(cloud_pod, "upload_object", new=AsyncMock()) as upload,
    patch.object(cloud_pod, "query_documents", new=AsyncMock(return_value=[{
        "id": DOC, "pod_state": "uploaded", "attestation_version": 1,
        "validation_sha256": hashlib.sha256(PDF).hexdigest(),
    }])),
    patch.object(cloud_pod_recovery, "read_reserved_object", new=AsyncMock()) as reader,
    TestClient(app) as client,
):
    reader.return_value = PDF
    r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 200, r.text
    assert r.json()["recovery"] == "completed"
    assert upload.await_count == 0
    assert [name for name, _ in rpc_calls] == [
        "dispatchly_recover_pod_reservation",
        "dispatchly_complete_pod_upload_attested",
    ]
    print("PASS: Existing file is reused and attested without overwrite")

    rpc_calls.clear()
    upload.reset_mock()
    reader.side_effect = [None, PDF]
    r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 200, r.text
    assert upload.await_count == 1
    print("PASS: Missing file uploaded once to original path and finalized")

    rpc_calls.clear()
    upload.reset_mock()
    reader.side_effect = None
    reader.return_value = PDF + b"tampered"
    r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 409, r.text
    assert upload.await_count == 0
    assert [name for name, _ in rpc_calls] == [
        "dispatchly_recover_pod_reservation"
    ]
    print("PASS: Different stored bytes rejected without overwrite or finalization")

    rpc_calls.clear()
    reader.return_value = PDF
    scenario["recovery"] = COMPLETED
    r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 200, r.text
    assert r.json()["recovery"] == "already_completed"
    assert [name for name, _ in rpc_calls] == [
        "dispatchly_recover_pod_reservation"
    ]
    print("PASS: Previously completed attested upload returns idempotent status")

    rpc_calls.clear()
    r = client.post(url, headers=headers, content=PDF + b"changed")
    assert r.status_code == 409, r.text
    print("PASS: Completed POD with a different file rejected")
    scenario["recovery"] = RESERVED

    rpc_calls.clear()
    r = client.post(url, headers={**headers, "X-Agency-ID": OTHER_AGENCY}, content=PDF)
    assert r.status_code == 403 and not rpc_calls
    print("PASS: Wrong agency denied before database calls")

    role["value"] = "accountant"
    rpc_calls.clear()
    r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 403 and not rpc_calls
    print("PASS: Accountant recovery denied")
    role["value"] = "owner"

    rpc_calls.clear()
    r = client.post(url, headers={k:v for k,v in headers.items() if k != "Authorization"}, content=PDF)
    assert r.status_code == 401 and not rpc_calls
    print("PASS: Missing JWT denied")

    rpc_calls.clear()
    scenario["database_error"] = HTTPException(409, "Reservation expired")
    r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 409, r.text
    assert [name for name, _ in rpc_calls] == [
        "dispatchly_recover_pod_reservation"
    ]
    print("PASS: Expired/unrecoverable reservation rejected")
    scenario["database_error"] = None

    rpc_calls.clear()
    upload.reset_mock()
    reader.return_value = None
    reader.side_effect = [None, None]
    r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 503
    assert r.json()["detail"]["document_id"] == DOC
    assert upload.await_count == 1
    assert [name for name, _ in rpc_calls] == [
        "dispatchly_recover_pod_reservation"
    ]
    print("PASS: Uncertain Storage result preserves same document ID")

    rpc_calls.clear()
    with patch.dict(os.environ, {"DISPATCHLY_AUTH_MODE": "local"}):
        r = client.post(url, headers=headers, content=PDF)
    assert r.status_code == 404 and not rpc_calls
    print("PASS: SQLite local mode remains isolated")

print("ALL E5-C2 FASTAPI RECOVERY TESTS PASSED")
