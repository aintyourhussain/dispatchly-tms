
"""Task 6C.3E-E3 API tests, including E5-B3.
No live Supabase changes.
"""

import os
import sys
import json
import base64
import hashlib

from pathlib import Path
from unittest.mock import patch, AsyncMock

import httpx
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient


# ---------------------------------------------------------
# PROJECT IMPORTS
# ---------------------------------------------------------

sys.path.insert(
    0,
    str(Path(__file__).resolve().parents[1])
)

import auth_client
import cloud_pod


# ---------------------------------------------------------
# TEST CONSTANTS
# ---------------------------------------------------------

AGENCY = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
OTHER_AGENCY = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
CARRIER = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
LOAD = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
DOC = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"

PATH = f"{AGENCY}/{CARRIER}/{LOAD}/{DOC}.pdf"

PDF = b"%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

QA_SIGNING_KEY = base64.b64encode(
    bytes(range(32))
).decode("ascii")

role = {"value": "owner"}

calls = []


# ---------------------------------------------------------
# MOCK AUTHORIZATION
# ---------------------------------------------------------

async def fake_authorize(request, allowed_roles):

    if request.headers.get("authorization") != "Bearer qa-jwt":
        raise HTTPException(401, "Missing JWT")

    if request.headers.get("x-agency-id") != AGENCY:
        raise HTTPException(403, "Wrong agency")

    if role["value"] not in allowed_roles:
        raise HTTPException(403, "Role not allowed")

    return {
        "agency": {
            "id": AGENCY,
            "role": role["value"],
        }
    }


# ---------------------------------------------------------
# MOCK SUPABASE REQUEST HANDLER
# ---------------------------------------------------------

def supabase_handler(req: httpx.Request) -> httpx.Response:

    path = req.url.path

    calls.append((req.method, path))

    assert req.headers.get("authorization") == "Bearer qa-jwt"
    assert req.headers.get("apikey") == "qa-publishable"

    # Reserve POD upload
    if path.endswith("/dispatchly_reserve_pod_upload"):

        body = json.loads(req.content)

        assert body["p_agency_id"] == AGENCY
        assert body["p_load_id"] == LOAD
        assert body["p_size_bytes"] == len(PDF)

        return httpx.Response(
            200,
            json={
                "document_id": DOC,
                "bucket_id": "dispatchly-documents",
                "object_path": PATH,
                "mime_type": "application/pdf",
                "expected_size_bytes": len(PDF),
            },
        )

    # Complete attested POD upload
    if path.endswith("/dispatchly_complete_pod_upload_attested"):

        body = json.loads(req.content)

        assert body["p_agency_id"] == AGENCY
        assert body["p_load_id"] == LOAD
        assert body["p_document_id"] == DOC

        assert (
            body["p_sha256"]
            == hashlib.sha256(PDF).hexdigest()
        )

        assert body["p_size_bytes"] == len(PDF)
        assert body["p_mime_type"] == "application/pdf"
        assert len(body["p_signature"]) == 64

        return httpx.Response(200, json=DOC)

    # Verify POD
    if path.endswith("/dispatchly_verify_pod"):

        return httpx.Response(200, json=DOC)

    # Reject POD
    if path.endswith("/dispatchly_reject_pod"):

        return httpx.Response(200, json=DOC)

    # Retrieve POD documents
    if path.endswith("/rest/v1/documents"):

        return httpx.Response(
            200,
            json=[
                {
                    "id": DOC,
                    "agency_id": AGENCY,
                    "carrier_id": CARRIER,
                    "load_id": LOAD,
                    "bucket_id": "dispatchly-documents",
                    "object_path": PATH,
                    "filename": "test-pod.pdf",
                    "mime_type": "application/pdf",
                    "pod_state": "uploaded",
                    "uploaded_at": "2026-11-22T00:00:00Z",
                }
            ],
        )

    # Upload binary PDF to private Storage
    if path.endswith(
        "/storage/v1/object/dispatchly-documents/" + PATH
    ):

        assert req.method == "POST"
        assert req.headers["x-upsert"] == "false"
        assert req.content == PDF

        return httpx.Response(
            200,
            json={"Key": PATH},
        )

    # Read authenticated private Storage object
    if path.endswith(
        "/storage/v1/object/authenticated/"
        "dispatchly-documents/" + PATH
    ):

        assert req.method == "GET"

        return httpx.Response(
            200,
            content=PDF,
        )

    return httpx.Response(
        404,
        json={"message": "Not found"},
    )


# ---------------------------------------------------------
# MOCK HTTP CLIENT
# ---------------------------------------------------------

original_async_client = httpx.AsyncClient


def mocked_async_client(*args, **kwargs):

    kwargs["transport"] = httpx.MockTransport(
        supabase_handler
    )

    return original_async_client(
        *args,
        **kwargs,
    )


# ---------------------------------------------------------
# FASTAPI TEST APPLICATION
# ---------------------------------------------------------

app = FastAPI()

app.include_router(cloud_pod.router)

headers = {
    "Authorization": "Bearer qa-jwt",
    "X-Agency-ID": AGENCY,
}

upload_headers = {
    **headers,
    "X-Filename": "test-pod.pdf",
    "Content-Type": "application/pdf",
}


# ---------------------------------------------------------
# MAIN TEST EXECUTION
# ---------------------------------------------------------

with (
    patch.dict(
        os.environ,
        {
            "DISPATCHLY_AUTH_MODE": "supabase",
            "DISPATCHLY_POD_ATTESTATION_KEY_B64": QA_SIGNING_KEY,
        },
    ),

    patch.object(
        auth_client,
        "authorized_agency",
        side_effect=fake_authorize,
    ),

    patch.object(
        auth_client,
        "supabase_settings",
        return_value=(
            "https://qa.supabase.co",
            "qa-publishable",
        ),
    ),

    patch.object(
        httpx,
        "AsyncClient",
        side_effect=mocked_async_client,
    ),

    TestClient(app) as client,
):

    url = f"/api/cloud/loads/{LOAD}/pod"

    # -----------------------------------------------------
    # TEST 1: Authorized POD upload
    # -----------------------------------------------------

    r = client.post(
        url,
        headers=upload_headers,
        content=PDF,
    )

    assert r.status_code == 201, r.text
    assert r.json()["pod_status"] == "uploaded"

    print(
        "PASS: Authorized binary upload, "
        "reservation, Storage and completion"
    )

    # -----------------------------------------------------
    # TEST 2: E5-B3 Storage byte integrity
    # -----------------------------------------------------

    before = sum(
        path.endswith(
            "/dispatchly_complete_pod_upload_attested"
        )
        for _, path in calls
    )

    with patch.object(
        cloud_pod,
        "read_uploaded_pod_bytes",
        new=AsyncMock(
            return_value=PDF + b"tampered"
        ),
    ) as mocked_read:

        response = client.post(
            url,
            headers=upload_headers,
            content=PDF,
        )

        assert response.status_code == 503, response.text

        mocked_read.assert_awaited()

    after = sum(
        path.endswith(
            "/dispatchly_complete_pod_upload_attested"
        )
        for _, path in calls
    )

    assert before == after, (
        "Completion RPC must not be called "
        "when Storage bytes do not match"
    )

    print(
        "PASS: Mismatched Storage bytes cannot be attested"
    )

    # -----------------------------------------------------
    # TEST 3: Agency-scoped POD listing
    # -----------------------------------------------------

    r = client.get(
        url,
        headers=headers,
    )

    assert r.status_code == 200, r.text
    assert r.json()[0]["id"] == DOC
    assert "object_path" not in r.json()[0]

    print(
        "PASS: Agency-scoped POD list "
        "omits internal object path"
    )

    # -----------------------------------------------------
    # TEST 4: Private authenticated download
    # -----------------------------------------------------

    r = client.get(
        f"{url}/{DOC}/download",
        headers=headers,
    )

    assert r.status_code == 200, r.text
    assert r.content == PDF

    assert r.headers["content-disposition"].startswith(
        "attachment;"
    )

    print(
        "PASS: Authenticated private POD download"
    )

    # -----------------------------------------------------
    # TEST 5: Owner can verify POD
    # -----------------------------------------------------

    r = client.post(
        f"{url}/{DOC}/verify",
        headers=headers,
    )

    assert r.status_code == 200, r.text
    assert r.json()["pod_status"] == "verified"

    print("PASS: Owner POD approval")

    # -----------------------------------------------------
    # TEST 6: Owner can reject POD
    # -----------------------------------------------------

    r = client.post(
        f"{url}/{DOC}/reject",
        headers=headers,
        json={
            "reason": "Signature missing",
        },
    )

    assert r.status_code == 200, r.text
    assert r.json()["document_state"] == "rejected"

    print("PASS: Owner POD rejection")

    # -----------------------------------------------------
    # TEST 7: Empty rejection reason denied
    # -----------------------------------------------------

    r = client.post(
        f"{url}/{DOC}/reject",
        headers=headers,
        json={
            "reason": " ",
        },
    )

    assert r.status_code == 422, r.text

    print(
        "PASS: Empty rejection reason denied"
    )

    # -----------------------------------------------------
    # TEST 8: Spoofed PDF rejected
    # -----------------------------------------------------

    before = len(calls)

    r = client.post(
        url,
        headers=upload_headers,
        content=b"not a real PDF",
    )

    assert r.status_code == 422, r.text
    assert len(calls) == before

    print(
        "PASS: Spoofed PDF rejected before Storage RPC"
    )

    # -----------------------------------------------------
    # TEST 9: Invalid extension rejected
    # -----------------------------------------------------

    r = client.post(
        url,
        headers={
            **headers,
            "X-Filename": "file.exe",
            "Content-Type": "application/pdf",
        },
        content=PDF,
    )

    assert r.status_code == 422, r.text
    assert len(calls) == before

    print("PASS: Invalid extension rejected")

    # -----------------------------------------------------
    # TEST 10: Oversized file rejected
    # -----------------------------------------------------

    r = client.post(
        url,
        headers=upload_headers,
        content=(
            b"%PDF-" + b"0" * cloud_pod.MAX_BYTES
        ),
    )

    assert r.status_code == 413, r.text
    assert len(calls) == before

    print("PASS: Oversized file rejected")

    # -----------------------------------------------------
    # TEST 11: Dispatcher cannot approve POD
    # -----------------------------------------------------

    role["value"] = "dispatcher"

    before = len(calls)

    r = client.post(
        f"{url}/{DOC}/verify",
        headers=headers,
    )

    assert r.status_code == 403, r.text
    assert len(calls) == before

    print(
        "PASS: Dispatcher cannot approve POD"
    )

    # -----------------------------------------------------
    # TEST 12: Accountant read-only permissions
    # -----------------------------------------------------

    role["value"] = "accountant"

    r = client.get(
        url,
        headers=headers,
    )

    assert r.status_code == 200, r.text

    before = len(calls)

    r = client.post(
        url,
        headers=upload_headers,
        content=PDF,
    )

    assert r.status_code == 403, r.text
    assert len(calls) == before

    print(
        "PASS: Accountant can read but not upload"
    )

    # -----------------------------------------------------
    # TEST 13: Cross-agency access denied
    # -----------------------------------------------------

    role["value"] = "owner"

    before = len(calls)

    r = client.get(
        url,
        headers={
            **headers,
            "X-Agency-ID": OTHER_AGENCY,
        },
    )

    assert r.status_code == 403, r.text
    assert len(calls) == before

    print(
        "PASS: Cross-agency requests denied"
    )

    # -----------------------------------------------------
    # TEST 14: Unauthenticated access denied
    # -----------------------------------------------------

    r = client.get(
        url,
        headers={
            "X-Agency-ID": AGENCY,
        },
    )

    assert r.status_code == 401, r.text
    assert len(calls) == before

    print(
        "PASS: Unauthenticated requests denied"
    )

    # -----------------------------------------------------
    # TEST 15: Local SQLite mode remains isolated
    # -----------------------------------------------------

    with patch.dict(
        os.environ,
        {
            "DISPATCHLY_AUTH_MODE": "local",
        },
    ):

        before = len(calls)

        r = client.get(
            url,
            headers=headers,
        )

        assert r.status_code == 404, r.text
        assert len(calls) == before

        print(
            "PASS: Local SQLite mode isolated"
        )


# ---------------------------------------------------------
# FINAL RESULT
# ---------------------------------------------------------

print()
print("=" * 60)
print("ALL E3 FASTAPI TESTS PASSED")
print("E5-B3 STORAGE INTEGRITY TEST PASSED")
print("=" * 60)
