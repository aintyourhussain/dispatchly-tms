"""Dispatchly TMS E3: agency-scoped POD upload, download and review.

Use only a verified Supabase user JWT; never a service-role key.
"""
from __future__ import annotations
import hashlib
import hmac

from pod_attestation import (
    sign_pod_upload,
    signing_key,
)

import os
import re
from urllib.parse import quote
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import BaseModel, Field

import auth_client

router = APIRouter(prefix="/api/cloud", tags=["Cloud POD Management"])
BUCKET = "dispatchly-documents"
MAX_BYTES = 6 * 1024 * 1024
UPLOAD_ROLES = {"owner", "manager", "dispatcher"}
REVIEW_ROLES = {"owner", "manager"}
READ_ROLES = {"owner", "manager", "dispatcher", "accountant"}
MIME_EXTENSIONS = {
    "application/pdf": {".pdf"},
    "image/jpeg": {".jpg", ".jpeg"},
    "image/png": {".png"},
}
FILENAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._() -]{0,179}$")


class RejectPODBody(BaseModel):
    reason: str = Field(min_length=5, max_length=500)

    class Config:
        extra = "forbid"


def cloud_only() -> None:
    if os.getenv("DISPATCHLY_AUTH_MODE", "local").strip().lower() != "supabase":
        raise HTTPException(404, "Cloud POD management unavailable")


async def agency_context(request: Request, roles: set[str]) -> tuple[str, dict[str, str]]:
    cloud_only()
    context = await auth_client.authorized_agency(request, roles)
    agency_id = str(UUID(str(context["agency"]["id"])))
    scheme, _, token = request.headers.get("authorization", "").partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Valid authenticated session required")
    _, key = auth_client.supabase_settings()
    return agency_id, {
        "apikey": key,
        "Authorization": f"Bearer {token.strip()}",
        "Accept": "application/json",
    }


def endpoint(path: str) -> str:
    url, _ = auth_client.supabase_settings()
    return f"{url.rstrip('/')}{path}"


def upstream_error(response: httpx.Response, operation: str) -> None:
    if response.status_code < 400:
        return
    try:
        data = response.json()
    except ValueError:
        data = {}
    code = data.get("code") if isinstance(data, dict) else None
    if response.status_code == 401:
        raise HTTPException(401, "Session expired")
    if response.status_code == 403 or code == "42501":
        raise HTTPException(403, f"{operation} permission denied")
    if code == "P0002":
        raise HTTPException(404, "Load or POD not found")
    if code in {"P0001", "23505"} or response.status_code == 409:
        raise HTTPException(409, f"{operation} is not eligible; refresh first")
    if code in {"22023", "23502", "23514"} or response.status_code == 413:
        raise HTTPException(422 if response.status_code != 413 else 413, f"Invalid {operation.lower()} request")
    raise HTTPException(503, f"{operation} temporarily unavailable")


async def rpc(request_headers: dict[str, str], name: str, payload: dict):
    allowed = {
        "dispatchly_reserve_pod_upload",
        "dispatchly_verify_pod",
        "dispatchly_reject_pod",
        "dispatchly_complete_pod_upload_attested",
        "dispatchly_recover_pod_reservation",
        "dispatchly_carrier_app_reserve_pod",
        "dispatchly_carrier_app_complete_pod",
        "dispatchly_carrier_app_recover_pod",
        "dispatchly_carrier_app_list_pods",
        "dispatchly_carrier_app_pod_download_ref",
    }
    if name not in allowed:
        raise RuntimeError("Unrecognized POD RPC")
    try:
        async with httpx.AsyncClient(timeout=20, follow_redirects=False) as client:
            response = await client.post(
                endpoint(f"/rest/v1/rpc/{name}"),
                headers={**request_headers, "Content-Type": "application/json"},
                json=payload,
            )
    except httpx.RequestError:
        raise HTTPException(503, "POD database connection unavailable") from None
    upstream_error(response, "POD operation")
    try:
        return response.json()
    except ValueError:
        raise HTTPException(503, "Invalid POD database response") from None


def validate_filename(filename: str | None, mime: str) -> str:
    if not filename or not FILENAME.fullmatch(filename):
        raise HTTPException(422, "Filename must use simple ASCII characters (max 180)")
    if mime not in MIME_EXTENSIONS:
        raise HTTPException(415, "Only PDF, JPEG and PNG PODs are supported")
    suffix = "." + filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
    if suffix not in MIME_EXTENSIONS[mime]:
        raise HTTPException(422, "Filename extension and Content-Type do not match")
    return filename


def validate_signature(data: bytes, mime: str) -> None:
    valid = {
        "application/pdf": lambda b: len(b) >= 20 and b.startswith(b"%PDF-") and b"%%EOF" in b[-2048:],
        "image/jpeg": lambda b: b.startswith(b"\xff\xd8\xff") and b.endswith(b"\xff\xd9"),
        "image/png": lambda b: b.startswith(b"\x89PNG\r\n\x1a\n") and b.endswith(b"\x00\x00\x00\x00IEND\xaeB`\x82"),
    }
    if not valid[mime](data):
        raise HTTPException(422, "File content does not match the declared format")


async def limited_body(request: Request) -> bytes:
    declared = request.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > MAX_BYTES:
        raise HTTPException(413, "POD exceeds the 6 MiB limit")
    content = bytearray()
    async for part in request.stream():
        if len(content) + len(part) > MAX_BYTES:
            raise HTTPException(413, "POD exceeds the 6 MiB limit")
        content.extend(part)
    if not content:
        raise HTTPException(422, "Empty POD file")
    return bytes(content)


async def pod_file(request: Request) -> tuple[str, str, bytes]:
    """Read and validate the original bytes before creating a reservation."""
    mime = request.headers.get("content-type", "").split(";", 1)[0].strip().lower()
    filename = validate_filename(request.headers.get("x-filename"), mime)
    blob = await limited_body(request)
    validate_signature(blob, mime)
    try:
        signing_key()
    except RuntimeError:
        raise HTTPException(503, "POD attestation configuration unavailable") from None
    return filename, mime, blob


def verified_reservation(
    data: object, agency_id: str, load_id: UUID, mime: str, carrier_id: str | None = None,
) -> tuple[str, str]:
    if not isinstance(data, dict) or data.get("bucket_id") != BUCKET:
        raise HTTPException(503, "Invalid POD upload reservation")
    try:
        document_id = str(UUID(str(data["document_id"])))
        path = str(data["object_path"])
        segments = path.split("/")
        if len(segments) != 4:
            raise ValueError("Invalid path structure")
        if segments[0] != agency_id or segments[2] != str(load_id):
            raise ValueError("Invalid agency or load path")
        UUID(segments[1])
        if carrier_id is not None and segments[1] != carrier_id:
            raise ValueError("Invalid carrier path")
        expected_ext = {"application/pdf": ".pdf", "image/jpeg": ".jpg", "image/png": ".png"}[mime]
        if segments[3] != document_id + expected_ext:
            raise ValueError("Invalid document path")
        if data.get("mime_type") != mime:
            raise ValueError("Invalid reservation MIME")
    except (KeyError, TypeError, ValueError):
        raise HTTPException(503, "Invalid POD upload reservation") from None
    return document_id, path

def validated_pod_download_reference(
    doc: dict,
    agency_id: str,
    load_id: UUID,
    document_id: UUID,
) -> tuple[str, str]:
    """
    Verify the entire immutable Storage path matches
    the selected agency, carrier, load and document.
    """

    mime = doc.get("mime_type")

    if (
        mime not in MIME_EXTENSIONS
        or doc.get("bucket_id") != BUCKET
    ):
        raise HTTPException(
            503, "Invalid POD storage reference"
        )

    path = str(doc.get("object_path") or "")
    parts = path.split("/")

    expected_extension = {
        "application/pdf": ".pdf",
        "image/jpeg": ".jpg",
        "image/png": ".png",
    }[mime]

    try:
        valid = (
            len(parts) == 4
            and str(UUID(str(doc.get("id"))))
                == str(document_id)
            and str(UUID(str(doc.get("agency_id"))))
                == agency_id
            and str(UUID(str(doc.get("load_id"))))
                == str(load_id)
            and str(UUID(str(doc.get("carrier_id"))))
                == parts[1]
            and parts[0] == agency_id
            and parts[2] == str(load_id)
            and parts[3] ==
                f"{document_id}{expected_extension}"
        )
    except (TypeError, ValueError):
        valid = False

    if not valid:
        raise HTTPException(
            503, "Invalid POD storage reference"
        )

    return path, mime


async def upload_object(headers: dict[str, str], path: str, mime: str, blob: bytes) -> None:
    url = endpoint(f"/storage/v1/object/{BUCKET}/{quote(path, safe='/')}")
    try:
        async with httpx.AsyncClient(timeout=45, follow_redirects=False) as client:
            response = await client.post(
                url, headers={**headers, "Content-Type": mime, "x-upsert": "false", "Cache-Control": "no-store"},
                content=blob,
            )
    except httpx.RequestError:
        raise HTTPException(503, "Storage upload result uncertain; do not retry blindly") from None
    upstream_error(response, "POD Storage upload")


async def read_uploaded_pod_bytes(
    headers: dict[str, str],
    path: str,
) -> bytes:
    """
    Read the actual stored object using the
    authenticated uploader's Supabase JWT.

    Never use a service-role key.
    """

    url = endpoint(
        f"/storage/v1/object/authenticated/"
        f"{BUCKET}/{quote(path, safe='/')}"
    )

    content = bytearray()

    try:
        async with httpx.AsyncClient(
            timeout=45,
            follow_redirects=False,
        ) as client:

            async with client.stream(
                "GET",
                url,
                headers={
                    **headers,
                    "Cache-Control": "no-store",
                },
            ) as response:

                if response.status_code == 401:
                    raise HTTPException(
                        401,
                        "Session expired",
                    )

                if response.status_code != 200:
                    raise HTTPException(
                        503,
                        "Reserved POD read-back failed",
                    )

                async for chunk in response.aiter_bytes():
                    if len(content) + len(chunk) > MAX_BYTES:
                        raise HTTPException(
                            502,
                            "Stored POD exceeds allowed size",
                        )

                    content.extend(chunk)

    except httpx.RequestError:
        raise HTTPException(
            503,
            "Storage read-back unavailable",
        ) from None

    if not content:
        raise HTTPException(
            502,
            "Stored POD is empty",
        )

    return bytes(content)

async def query_documents(headers: dict[str, str], agency_id: str, load_id: UUID, document_id: UUID | None = None) -> list[dict]:
    params = {
        "select": "id,agency_id,carrier_id,load_id,filename,bucket_id,object_path,mime_type,pod_state,uploaded_at,upload_confirmed_at,verified_at,reviewed_by,reviewed_at,rejection_reason,validation_sha256,server_validated_at,attestation_version",
        "agency_id": f"eq.{agency_id}",
        "load_id": f"eq.{load_id}",
        "kind": "eq.pod",
        "pod_state": "in.(uploaded,verified,rejected)",
        "order": "uploaded_at.desc",
        "limit": "50",
    }
    if document_id is not None:
        params["id"] = f"eq.{document_id}"
    try:
        async with httpx.AsyncClient(timeout=20, follow_redirects=False) as client:
            response = await client.get(endpoint("/rest/v1/documents"), headers=headers, params=params)
    except httpx.RequestError:
        raise HTTPException(503, "POD list temporarily unavailable") from None
    upstream_error(response, "POD read")
    try:
        rows = response.json()
    except ValueError:
        raise HTTPException(503, "Invalid POD list response") from None
    if not isinstance(rows, list) or any(
        not isinstance(row, dict) or str(row.get("agency_id")) != agency_id or str(row.get("load_id")) != str(load_id)
        for row in rows
    ):
        raise HTTPException(503, "Invalid agency-scoped POD response")
    return rows


@router.post("/loads/{load_id}/pod", status_code=201)
async def upload_pod(load_id: UUID, request: Request):
    agency_id, headers = await agency_context(request, UPLOAD_ROLES)
    filename, mime, blob = await pod_file(request)
    reservation = await rpc(headers, "dispatchly_reserve_pod_upload", {
        "p_agency_id": agency_id, "p_load_id": str(load_id),
        "p_filename": filename, "p_mime_type": mime, "p_size_bytes": len(blob),
    })
    return await upload_reserved_pod(
        reservation, headers, agency_id, load_id, filename, mime, blob
    )


async def upload_reserved_pod(
    reservation: dict, headers: dict[str, str], agency_id: str, load_id: UUID,
    filename: str, mime: str, blob: bytes, carrier_id: str | None = None,
) -> dict:
    """Transfer, read back, attest and finalize one existing reservation."""
    document_id, path = verified_reservation(reservation, agency_id, load_id, mime, carrier_id)
    if reservation.get("expected_size_bytes") != len(blob):
        raise HTTPException(503, "POD reservation size mismatch")
    try:
        await upload_object(headers, path, mime, blob)
    except HTTPException as exc:
        # The Android client can recover a known document even if the
        # transport lost the Storage response for the first attempt.
        if carrier_id is None or exc.status_code in (401, 403):
            raise
        raise HTTPException(exc.status_code, {
            "message": "Storage upload did not finish. Recover this POD with the original file.",
            "document_id": document_id,
        }) from exc
    try:
        stored_blob = await read_uploaded_pod_bytes(headers, path)
        validate_signature(stored_blob, mime)
        if not hmac.compare_digest(stored_blob, blob):
            raise HTTPException(502, "Stored file differs from validated upload")
        attestation = sign_pod_upload(
            agency_id=agency_id,
            load_id=load_id,
            document_id=document_id,
            content=stored_blob,
            mime_type=mime,
        )
    except (HTTPException, RuntimeError, ValueError) as exc:
        raise HTTPException(
            503,
            {"message": ("Storage upload may have succeeded, but finalization failed. Do not retry blindly."),
             "document_id": document_id},
        ) from exc
    try:
        completed = await complete_attestation(
            headers, agency_id, load_id, document_id, attestation, carrier_id
        )
    except HTTPException as exc:
        raise HTTPException(503, {
            "message": "Storage upload may have succeeded, but finalization failed. Do not retry blindly.",
            "document_id": document_id,
        }) from exc
    if str(completed) != document_id:
        raise HTTPException(503, "Unexpected POD completion response")
    return {"id": document_id, "load_id": str(load_id), "pod_status": "uploaded", "filename": filename}


async def complete_attestation(
    headers: dict[str, str], agency_id: str, load_id: UUID, document_id: str,
    attestation: dict, carrier_id: str | None = None,
):
    payload = {
        "p_agency_id": agency_id,
        "p_load_id": str(load_id),
        "p_document_id": document_id,
        "p_sha256": attestation["sha256"],
        "p_signature": attestation["signature"],
        "p_size_bytes": attestation["size_bytes"],
        "p_mime_type": attestation["mime_type"],
    }
    rpc_name = "dispatchly_complete_pod_upload_attested"
    if carrier_id is not None:
        rpc_name = "dispatchly_carrier_app_complete_pod"
        payload["p_carrier_id"] = carrier_id
    return await rpc(headers, rpc_name, payload)


@router.get("/loads/{load_id}/pod")
async def list_pods(load_id: UUID, request: Request):
    agency_id, headers = await agency_context(request, READ_ROLES)
    rows = await query_documents(headers, agency_id, load_id)
    return [{k: value for k, value in row.items() if k not in {"object_path", "bucket_id", "agency_id", "carrier_id", "load_id", "validation_sha256", "attestation_version", "server_validated_at"}} for row in rows]


@router.get("/loads/{load_id}/pod/{document_id}/download")
async def download_pod(load_id: UUID, document_id: UUID, request: Request):
    agency_id, headers = await agency_context(request, READ_ROLES)
    docs = await query_documents(headers, agency_id, load_id, document_id)
    if len(docs) != 1:
        raise HTTPException(404, "POD document not found")
    return await download_pod_document(docs[0], headers, agency_id, load_id, document_id)


async def download_pod_document(
    doc: dict, headers: dict[str, str], agency_id: str, load_id: UUID, document_id: UUID,
) -> Response:
    """Serve a scoped POD reference after checking its stored bytes."""
    path, mime = validated_pod_download_reference(
        doc,
        agency_id,
        load_id,
        document_id,
    )
    url = endpoint(f"/storage/v1/object/authenticated/{BUCKET}/{quote(path, safe='/')}")
    try:
        async with httpx.AsyncClient(timeout=45, follow_redirects=False) as client:
            async with client.stream("GET", url, headers=headers) as upstream:
                if upstream.status_code == 401:
                    raise HTTPException(401, "Session expired")
                if upstream.status_code in (403, 404):
                    raise HTTPException(404, "POD not found or access denied")
                if upstream.status_code != 200:
                    raise HTTPException(503, "POD download temporarily unavailable")
                content = bytearray()
                async for chunk in upstream.aiter_bytes():
                    if len(content) + len(chunk) > MAX_BYTES:
                        raise HTTPException(502, "Stored POD exceeds allowed size")
                    content.extend(chunk)
    except httpx.RequestError:
      raise HTTPException(
        503, "Private POD download temporarily unavailable"
    ) from None
    # Verify that the bytes still match the accepted file format.
    try:
        validate_signature(bytes(content), mime)
    except HTTPException:
        raise HTTPException(
            502,
            "Stored POD failed file validation",
        ) from None

    # Check SHA-256 integrity for attested PODs.
    if doc.get("attestation_version") == 1:

        expected_hash = doc.get("validation_sha256")

        actual_hash = hashlib.sha256(
            bytes(content)
        ).hexdigest()

        if (
            not isinstance(expected_hash, str)
            or not hmac.compare_digest(
                expected_hash,
                actual_hash,
            )
        ):
            raise HTTPException(
                502,
                "Stored POD integrity verification failed",
            )

    name = re.sub(r"[^A-Za-z0-9._() -]", "_", str(doc.get("filename") or "pod"))[:180]
    return Response(
        content=bytes(content),
        media_type=mime,
        headers={
            "Content-Disposition": f'attachment; filename="{name}"',
            "Cache-Control": "no-store, private",
            "X-Content-Type-Options": "nosniff",
        },
    )


async def carrier_pod_document(
    headers: dict[str, str], agency_id: str, carrier_id: str, load_id: UUID, document_id: UUID,
) -> dict:
    """Fetch a download reference after the database checks the carrier grant."""
    doc = await rpc(headers, "dispatchly_carrier_app_pod_download_ref", {
        "p_agency_id": agency_id,
        "p_carrier_id": carrier_id,
        "p_load_id": str(load_id),
        "p_document_id": str(document_id),
    })
    if (
        not isinstance(doc, dict)
        or doc.get("agency_id") != agency_id
        or doc.get("carrier_id") != carrier_id
        or doc.get("load_id") != str(load_id)
        or doc.get("id") != str(document_id)
    ):
        raise HTTPException(503, "Invalid carrier POD response")
    return doc


@router.post("/loads/{load_id}/pod/{document_id}/verify")
async def verify_pod(load_id: UUID, document_id: UUID, request: Request):
    agency_id, headers = await agency_context(request, REVIEW_ROLES)
    result = await rpc(headers, "dispatchly_verify_pod", {
        "p_agency_id": agency_id,
        "p_load_id": str(load_id),
        "p_document_id": str(document_id),
    })
    if str(result) != str(document_id):
        raise HTTPException(503, "Invalid POD verification response")
    return {"id": str(document_id), "pod_status": "verified"}


@router.post("/loads/{load_id}/pod/{document_id}/reject")
async def reject_pod(load_id: UUID, document_id: UUID, body: RejectPODBody, request: Request):
    agency_id, headers = await agency_context(request, REVIEW_ROLES)
    reason = body.reason.strip()
    if not 5 <= len(reason) <= 500:
        raise HTTPException(422, "Rejection reason must be 5-500 characters")
    result = await rpc(headers, "dispatchly_reject_pod", {
        "p_agency_id": agency_id,
        "p_load_id": str(load_id),
        "p_document_id": str(document_id),
        "p_reason": reason,
    })
    if str(result) != str(document_id):
        raise HTTPException(503, "Invalid POD rejection response")
    return {"id": str(document_id), "pod_status": "pending", "document_state": "rejected"}
