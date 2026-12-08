"""Carrier mobile POD routes backed by the shared attestation pipeline."""

from __future__ import annotations

import hashlib
from uuid import UUID

from fastapi import APIRouter, Header, HTTPException, Request, Response

import cloud_carrier_app_auth
import cloud_pod
from cloud_pod_recovery import recover_attested_pod

router = APIRouter(prefix="/api/carrier/v1", tags=["Carrier App POD"])

POD_LIST_FIELDS = {
    "id", "filename", "mime_type", "pod_state", "uploaded_at",
    "upload_confirmed_at", "verified_at", "reviewed_at", "rejection_reason",
}


@router.post("/loads/{load_id}/pod", status_code=201)
async def upload_pod(
    load_id: UUID, request: Request, response: Response,
    upload_id: UUID = Header(alias="X-Upload-Id"),
):
    agency_id, carrier_id, headers = await cloud_carrier_app_auth.workspace(request)
    filename, mime, blob = await cloud_pod.pod_file(request)
    reservation = await cloud_pod.rpc(headers, "dispatchly_carrier_app_reserve_pod", {
        "p_agency_id": agency_id,
        "p_carrier_id": carrier_id,
        "p_load_id": str(load_id),
        "p_filename": filename,
        "p_mime_type": mime,
        "p_size_bytes": len(blob),
        "p_upload_id": str(upload_id),
        "p_request_sha256": hashlib.sha256(blob).hexdigest(),
    })
    if not isinstance(reservation, dict) or type(reservation.get("created")) is not bool:
        raise HTTPException(503, "Invalid POD reservation response")

    if reservation["created"]:
        return await cloud_pod.upload_reserved_pod(
            reservation, headers, agency_id, load_id, filename, mime, blob, carrier_id,
        )

    # An Android retry keeps the original upload ID and bytes. If the first
    # request reached Storage or the database, continue that same reservation.
    try:
        document_id = UUID(str(reservation.get("document_id")))
    except ValueError:
        raise HTTPException(503, "Invalid POD reservation response") from None
    result = await recover_attested_pod(
        headers, agency_id, load_id, document_id, filename, mime, blob, carrier_id,
    )
    response.status_code = 200
    return {**result, "filename": filename}


@router.get("/loads/{load_id}/pod")
async def list_pods(load_id: UUID, request: Request):
    agency_id, carrier_id, headers = await cloud_carrier_app_auth.workspace(request)
    rows = await cloud_pod.rpc(headers, "dispatchly_carrier_app_list_pods", {
        "p_agency_id": agency_id, "p_carrier_id": carrier_id, "p_load_id": str(load_id),
    })
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        raise HTTPException(503, "Invalid carrier POD list")
    return {"items": [{key: value for key, value in row.items() if key in POD_LIST_FIELDS} for row in rows]}


@router.get("/loads/{load_id}/pod/{document_id}/download")
async def download_pod(load_id: UUID, document_id: UUID, request: Request):
    agency_id, carrier_id, headers = await cloud_carrier_app_auth.workspace(request)
    doc = await cloud_pod.carrier_pod_document(headers, agency_id, carrier_id, load_id, document_id)
    return await cloud_pod.download_pod_document(doc, headers, agency_id, load_id, document_id)


@router.post("/loads/{load_id}/pod/{document_id}/recover")
async def recover_pod(load_id: UUID, document_id: UUID, request: Request):
    agency_id, carrier_id, headers = await cloud_carrier_app_auth.workspace(request)
    filename, mime, blob = await cloud_pod.pod_file(request)
    return await recover_attested_pod(
        headers, agency_id, load_id, document_id, filename, mime, blob, carrier_id,
    )
