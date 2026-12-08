"""Mobile POD HTTP integration against modeled Auth, PostgREST and Storage."""

import base64
import hashlib
import json
import os
import sys
from pathlib import Path
from unittest.mock import patch

import httpx
from fastapi import FastAPI
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cloud_carrier_app_pod import router

AGENCY = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
CARRIER = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
OTHER = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
LOAD = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
DOCUMENT = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
UPLOAD = "11111111-1111-4111-8111-111111111111"
OBJECT_PATH = f"{AGENCY}/{CARRIER}/{LOAD}/{DOCUMENT}.pdf"
POD_URL = f"/api/carrier/v1/loads/{LOAD}/pod"
DOC_URL = POD_URL + "/" + DOCUMENT
PDF = b"%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"
SHA = hashlib.sha256(PDF).hexdigest()
ENV = {
    "DISPATCHLY_AUTH_MODE": "supabase",
    "SUPABASE_URL": "https://pod-test.supabase.co",
    "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_mock_for_pod_test",
    "DISPATCHLY_POD_ATTESTATION_KEY_B64": base64.b64encode(bytes(range(32))).decode(),
}
AUTH = {"Authorization": "Bearer mock-carrier-session", "X-Agency-Id": AGENCY, "X-Carrier-Id": CARRIER}
FILE = {**AUTH, "Content-Type": "application/pdf", "X-Filename": "pod.pdf", "X-Upload-Id": UPLOAD}


def test_mobile_pod_http():
    app = FastAPI()
    app.include_router(router)
    calls = []
    state = {"reserved": False, "uploaded": False, "stored": None, "workspace": True}
    original_client = httpx.AsyncClient

    def upstream(request):
        path = request.url.path
        calls.append((request.method, path))
        assert request.headers["authorization"] == AUTH["Authorization"]
        assert request.headers["apikey"] == ENV["SUPABASE_PUBLISHABLE_KEY"]
        if path == "/auth/v1/user":
            return httpx.Response(200, json={
                "id": OTHER, "email": "carrier@example.invalid", "email_confirmed_at": "2026-01-01T00:00:00Z",
            })
        if path.startswith("/rest/v1/rpc/"):
            arguments = json.loads(request.content)
            operation = path.rsplit("/", 1)[-1]
            if operation == "dispatchly_carrier_app_workspace":
                return httpx.Response(200, json=(
                    state["workspace"] and arguments == {"p_agency": AGENCY, "p_carrier": CARRIER}
                ))
            assert arguments["p_agency_id"] == AGENCY
            assert arguments["p_carrier_id"] == CARRIER
            if arguments["p_load_id"] != LOAD:
                return httpx.Response(404, json={"code": "P0002"})
            if operation == "dispatchly_carrier_app_reserve_pod":
                assert arguments["p_upload_id"] == UPLOAD
                if arguments["p_request_sha256"] != SHA:
                    return httpx.Response(400, json={"code": "P0001"})
                created = not state["reserved"]
                state["reserved"] = True
                return httpx.Response(200, json={
                    "created": created, "document_id": DOCUMENT, "bucket_id": "dispatchly-documents",
                    "object_path": OBJECT_PATH, "mime_type": "application/pdf",
                    "expected_size_bytes": len(PDF),
                })
            if operation == "dispatchly_carrier_app_recover_pod":
                if arguments["p_request_sha256"] != SHA:
                    return httpx.Response(400, json={"code": "P0001"})
                return httpx.Response(200, json={
                    "state": "already_completed" if state["uploaded"] else "reserved",
                    "document_id": DOCUMENT, "bucket_id": "dispatchly-documents", "object_path": OBJECT_PATH,
                    "filename": "pod.pdf", "mime_type": "application/pdf", "expected_size_bytes": len(PDF),
                })
            if operation == "dispatchly_carrier_app_complete_pod":
                assert arguments["p_document_id"] == DOCUMENT
                assert arguments["p_sha256"] == SHA and len(arguments["p_signature"]) == 64
                assert state["stored"] == PDF
                state["uploaded"] = True
                return httpx.Response(200, json=DOCUMENT)
            if operation == "dispatchly_carrier_app_pod_download_ref":
                assert arguments["p_document_id"] == DOCUMENT
                return httpx.Response(200, json={
                    "id": DOCUMENT, "agency_id": AGENCY, "carrier_id": CARRIER, "load_id": LOAD,
                    "filename": "pod.pdf", "mime_type": "application/pdf", "bucket_id": "dispatchly-documents",
                    "object_path": OBJECT_PATH, "pod_state": "uploaded", "attestation_version": 1,
                    "validation_sha256": SHA,
                })
            if operation == "dispatchly_carrier_app_list_pods":
                return httpx.Response(200, json=[{
                    "id": DOCUMENT, "pod_state": "rejected", "rejection_reason": "Delivery date is unreadable",
                    "object_path": OBJECT_PATH, "reviewed_by": OTHER,
                }])
        if path == f"/storage/v1/object/dispatchly-documents/{OBJECT_PATH}":
            assert request.method == "POST" and request.headers["x-upsert"] == "false"
            if state["stored"] is not None:
                return httpx.Response(409)
            state["stored"] = request.content
            return httpx.Response(200, json={})
        if path == f"/storage/v1/object/authenticated/dispatchly-documents/{OBJECT_PATH}":
            assert request.method == "GET"
            if state["stored"] is None:
                return httpx.Response(404)
            return httpx.Response(200, content=state["stored"])
        raise AssertionError(f"Unexpected provider route: {path}")

    def mock_client(*args, **kwargs):
        return original_client(*args, **kwargs, transport=httpx.MockTransport(upstream))

    with patch.dict(os.environ, ENV), patch.object(httpx, "AsyncClient", side_effect=mock_client), TestClient(app) as client:
        assert client.get(POD_URL).status_code == 401
        for header in ["X-Carrier-Id", "X-Agency-Id"]:
            assert client.get(POD_URL, headers={**AUTH, header: OTHER}).status_code == 403
        state["workspace"] = False
        assert client.post(POD_URL, headers=FILE, content=PDF).status_code == 403
        state["workspace"] = True
        assert client.get(POD_URL.replace(LOAD, OTHER), headers=AUTH).status_code == 404
        assert client.post(POD_URL, headers=FILE, content=b"pretend PDF").status_code == 422
        assert client.post(POD_URL, headers={**FILE, "Content-Type": "text/plain"}, content=PDF).status_code == 415
        assert client.post(POD_URL, headers={**FILE, "Content-Length": "6291457"}, content=PDF).status_code == 413
        assert not state["reserved"]

        completed = client.post(POD_URL, headers=FILE, content=PDF)
        assert completed.status_code == 201, completed.text
        assert completed.json() == {"id": DOCUMENT, "load_id": LOAD, "pod_status": "uploaded", "filename": "pod.pdf"}
        retry = client.post(POD_URL, headers=FILE, content=PDF)
        assert retry.status_code == 200 and retry.json()["recovery"] == "already_completed"
        assert sum(method == "POST" and path.startswith("/storage/") for method, path in calls) == 1
        assert client.post(POD_URL, headers=FILE, content=PDF.replace(b"<<>>", b"<< /Type /Page >>")).status_code == 409

        # Storage never saw a first attempt. Recovery uploads to the original path.
        state.update(uploaded=False, stored=None)
        recovered = client.post(DOC_URL + "/recover", headers=FILE, content=PDF)
        assert recovered.status_code == 200 and recovered.json()["recovery"] == "completed"
        assert sum(method == "POST" and path.startswith("/storage/") for method, path in calls) == 2
        assert client.get(POD_URL, headers=AUTH).json()["items"] == [{
            "id": DOCUMENT, "pod_state": "rejected", "rejection_reason": "Delivery date is unreadable",
        }]
        download = client.get(DOC_URL + "/download", headers=AUTH)
        assert download.status_code == 200 and download.content == PDF
        assert download.headers["content-type"] == "application/pdf"
        state["stored"] = PDF.replace(b"<<>>", b"<< /Type /Page >>")
        assert client.get(DOC_URL + "/download", headers=AUTH).status_code == 502
        assert client.post(DOC_URL + "/verify", headers=AUTH).status_code == 404
        assert client.post(DOC_URL + "/reject", headers=AUTH).status_code == 404


if __name__ == "__main__":
    test_mobile_pod_http()
    print("PASS: mobile POD authorization, validation, attestation, duplicate retry, recovery and download")
