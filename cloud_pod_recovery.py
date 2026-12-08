"""Dispatchly TMS E5-C2: recover an interrupted POD upload safely.

Uses an authenticated user's JWT. Does not use service-role credentials,
replace Storage objects, or modify the existing E4 frontend.
"""
from __future__ import annotations

import hashlib
import hmac
from urllib.parse import quote
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Request

import cloud_pod
from pod_attestation import sign_pod_upload

router = APIRouter(prefix="/api/cloud", tags=["Cloud POD Recovery"])


def recovery_error(message: str, document_id: UUID, status: int = 503) -> HTTPException:
    """Return the known document ID so callers can reconcile uncertain results."""
    return HTTPException(
        status,
        {"message": message, "document_id": str(document_id)},
    )


async def read_reserved_object(
    headers: dict[str, str], path: str
) -> bytes | None:
    """Read a reserved object; only an explicit Storage 404 means absent.

    A 401, 403, timeout, unexpected redirect, or other error is NOT treated
    as a missing file. No Storage changes occur in this function.
    """
    url = cloud_pod.endpoint(
        f"/storage/v1/object/authenticated/"
        f"{cloud_pod.BUCKET}/{quote(path, safe='/')}"
    )
    try:
        async with httpx.AsyncClient(
            timeout=45, follow_redirects=False
        ) as client:
            async with client.stream(
                "GET", url,
                headers={**headers, "Cache-Control": "no-store"},
            ) as response:
                if response.status_code == 404:
                    return None
                if response.status_code == 401:
                    raise HTTPException(401, "Session expired")
                if response.status_code == 403:
                    raise HTTPException(403, "POD Storage access denied")
                if response.status_code != 200:
                    raise HTTPException(
                        503, "POD Storage read temporarily unavailable"
                    )
                content = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(content) + len(chunk) > cloud_pod.MAX_BYTES:
                        raise HTTPException(502, "Stored POD exceeds 6 MiB")
                    content.extend(chunk)
    except httpx.RequestError:
        raise HTTPException(503, "POD Storage read result uncertain") from None

    if not content:
        raise HTTPException(502, "Stored POD is empty")
    return bytes(content)


@router.post("/loads/{load_id}/pod/{document_id}/recover")
async def recover_pod(
    load_id: UUID, document_id: UUID, request: Request
):
    """Retry a particular reservation using the ORIGINAL file bytes.

    The database RPC checks agency, carrier, original uploader, expiry,
    recovery attempts, load status and concurrent active reservations.
    """
    agency_id, headers = await cloud_pod.agency_context(
        request, cloud_pod.UPLOAD_ROLES
    )
    filename, mime, blob = await cloud_pod.pod_file(request)
    return await recover_attested_pod(
        headers, agency_id, load_id, document_id, filename, mime, blob
    )


async def recover_attested_pod(
    headers: dict[str, str], agency_id: str, load_id: UUID, document_id: UUID,
    filename: str, mime: str, blob: bytes, carrier_id: str | None = None,
) -> dict:
    """Continue one reservation through the same Storage and attestation checks."""
    payload = {
        "p_agency_id": agency_id,
        "p_load_id": str(load_id),
        "p_document_id": str(document_id),
    }
    rpc_name = "dispatchly_recover_pod_reservation"
    if carrier_id is not None:
        rpc_name = "dispatchly_carrier_app_recover_pod"
        payload["p_carrier_id"] = carrier_id
        payload["p_request_sha256"] = hashlib.sha256(blob).hexdigest()
    reservation = await cloud_pod.rpc(headers, rpc_name, payload)
    if not isinstance(reservation, dict):
        raise HTTPException(503, "Invalid POD recovery response")

    if str(reservation.get("document_id")) != str(document_id):
        raise HTTPException(503, "Recovery document ID mismatch")

    if reservation.get("state") == "already_completed":
        # The original RPC already finalized successfully despite an
        # interrupted response. Confirm the supplied file is the same.
        if carrier_id is None:
            docs = await cloud_pod.query_documents(headers, agency_id, load_id, document_id)
            if len(docs) != 1:
                raise HTTPException(409, "Completed POD record unavailable")
            doc = docs[0]
        else:
            doc = await cloud_pod.carrier_pod_document(headers, agency_id, carrier_id, load_id, document_id)
        expected = doc.get("validation_sha256")
        if (
            doc.get("attestation_version") != 1
            or not isinstance(expected, str)
            or not hmac.compare_digest(
                expected, hashlib.sha256(blob).hexdigest()
            )
        ):
            raise HTTPException(
                409, "Provided file does not match the completed POD"
            )
        status = doc.get("pod_state")
        if status not in ("uploaded", "verified"):
            raise HTTPException(409, "Completed POD state changed")
        return {
            "id": str(document_id),
            "load_id": str(load_id),
            "pod_status": status,
            "recovery": "already_completed",
        }

    if reservation.get("state") != "reserved":
        raise HTTPException(409, "POD cannot be recovered in this state")

    recovered_id, path = cloud_pod.verified_reservation(
        reservation, agency_id, load_id, mime, carrier_id,
    )
    if (
        recovered_id != str(document_id)
        or reservation.get("filename") != filename
        or reservation.get("expected_size_bytes") != len(blob)
    ):
        raise HTTPException(409, "Original POD reservation does not match file")

    try:
        stored_blob = await read_reserved_object(headers, path)
    except HTTPException as exc:
        if exc.status_code in (401, 403):
            raise
        raise recovery_error(
            "Storage availability uncertain; retry recovery with the same file",
            document_id,
        ) from exc

    if stored_blob is None:
        # Only an authenticated 404 permits uploading to the SAME path.
        # The existing upload_object helper uses x-upsert: false.
        try:
            await cloud_pod.upload_object(headers, path, mime, blob)
        except HTTPException as exc:
            raise recovery_error(
                "Storage upload result uncertain or conflicting; "
                "retry recovery with the same file, never overwrite",
                document_id,
                409 if exc.status_code == 409 else 503,
            ) from exc
        try:
            stored_blob = await read_reserved_object(headers, path)
        except HTTPException as exc:
            raise recovery_error(
                "Storage upload may have succeeded but read-back failed; "
                "retry recovery with the same file",
                document_id,
            ) from exc
        if stored_blob is None:
            raise recovery_error(
                "Stored POD not yet visible; retry recovery with the same file",
                document_id,
            )

    if not hmac.compare_digest(stored_blob, blob):
        raise HTTPException(
            409, "Existing Storage object differs; no overwrite performed"
        )
    try:
        cloud_pod.validate_signature(stored_blob, mime)
    except HTTPException as exc:
        raise HTTPException(422, "Stored POD failed file validation") from exc

    try:
        attestation = sign_pod_upload(
            agency_id=agency_id,
            load_id=str(load_id),
            document_id=str(document_id),
            content=stored_blob,
            mime_type=mime,
        )
    except (RuntimeError, TypeError, ValueError) as exc:
        raise recovery_error(
            "Trusted POD validation unavailable", document_id
        ) from exc

    try:
        completed = await cloud_pod.complete_attestation(
            headers, agency_id, load_id, str(document_id), attestation, carrier_id,
        )
    except HTTPException as exc:
        raise recovery_error(
            "Finalization result uncertain; retry recovery using the same file",
            document_id,
        ) from exc

    if str(completed) != str(document_id):
        raise recovery_error(
            "Unexpected completion response; check the document before retry",
            document_id,
        )

    return {
        "id": str(document_id),
        "load_id": str(load_id),
        "pod_status": "uploaded",
        "recovery": "completed",
    }
