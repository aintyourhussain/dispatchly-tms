
"""Dispatchly TMS — Task 6C.3E cloud load writes."""

from __future__ import annotations

import asyncio
import base64
import os
import re
from datetime import date
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import Response
from pydantic import BaseModel, Field, model_validator
from pydantic import ValidationError
from starlette.datastructures import UploadFile

import auth_client
from cloud_broker_write import BrokerFields, normalized_broker


router = APIRouter(
    prefix="/api/cloud",
    tags=["Cloud Load Management"],
)

WRITE_ROLES = {"owner", "manager"}


class LoadDetails(BaseModel):
    carrier_id: UUID
    load_number: str = Field(min_length=1, max_length=60)
    origin: str = Field(min_length=2, max_length=200)
    destination: str = Field(min_length=2, max_length=200)
    pickup_date: date
    delivery_date: date
    gross_cents: int = Field(ge=0)

    class Config:
        extra = "forbid"


class LoadFields(LoadDetails):
    broker_id: UUID


class ConfirmedImport(LoadDetails):
    new_broker: BrokerFields
    reviewed: bool = Field(strict=True)

    @model_validator(mode="after")
    def review_confirmed(self):
        if not self.reviewed:
            raise ValueError("Review the draft before creating the broker and load")
        return self


class DocumentImport(LoadDetails):
    broker_id: UUID | None = None
    new_broker: BrokerFields | None = None
    reviewed: bool = Field(strict=True)

    @model_validator(mode="after")
    def validate_selection(self):
        if not self.reviewed or (self.broker_id is None) == (self.new_broker is None):
            raise ValueError("Review the load and provide one broker")
        return self


def require_cloud_mode() -> None:
    if os.getenv(
        "DISPATCHLY_AUTH_MODE", "local"
    ).strip().lower() != "supabase":
        raise HTTPException(
            status_code=404,
            detail="Cloud load management unavailable",
        )


def normalize_load(body: LoadDetails) -> dict:
    number = body.load_number.strip()
    origin = body.origin.strip()
    destination = body.destination.strip()

    if not 1 <= len(number) <= 60:
        raise HTTPException(
            422, "Load number must contain 1–60 characters"
        )

    if not 2 <= len(origin) <= 200:
        raise HTTPException(422, "Invalid origin")

    if not 2 <= len(destination) <= 200:
        raise HTTPException(422, "Invalid destination")

    if body.delivery_date < body.pickup_date:
        raise HTTPException(
            422,
            "Delivery date cannot be before pickup date",
        )

    if body.gross_cents > 9_223_372_036_854_775_807:
        raise HTTPException(422, "Gross amount is too large")

    return {
        "p_carrier_id": str(body.carrier_id),
        "p_load_number": number,
        "p_origin": origin,
        "p_destination": destination,
        "p_pickup_date": body.pickup_date.isoformat(),
        "p_delivery_date": body.delivery_date.isoformat(),
        "p_gross_cents": body.gross_cents,
    }


async def call_load_rpc(
    request: Request,
    function_name: str,
    payload: dict,
) -> str:

    allowed = {
        "dispatchly_create_load",
        "dispatchly_update_load",
        "dispatchly_create_imported_load",
        "dispatchly_import_load_with_confirmation",
    }

    if function_name not in allowed:
        raise HTTPException(500, "Invalid load operation")

    url, key = auth_client.supabase_settings()

    authorization = request.headers.get(
        "authorization", ""
    )

    scheme, _, access_token = authorization.partition(" ")

    if scheme.lower() != "bearer" or not access_token.strip():
        raise HTTPException(401, "Valid session required")

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.post(
                f"{url.rstrip('/')}/rest/v1/rpc/{function_name}",
                headers={
                    "apikey": key,
                    "Authorization": (
                        f"Bearer {access_token.strip()}"
                    ),
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                },
                json=payload,
            )

    except httpx.RequestError:
        raise HTTPException(
            503,
            "Connection interrupted. Refresh the load list "
            "before attempting another save.",
        ) from None

    try:
        result = response.json()
    except ValueError:
        result = None

    if response.status_code >= 400:
        code = (
            result.get("code")
            if isinstance(result, dict)
            else None
        )
        if os.getenv("DISPATCHLY_ENV") == "development":
          print(
            "\n[LOAD RPC ERROR]",
            "\nFunction:", function_name,
            "\nHTTP Status:", response.status_code,
            "\nPostgreSQL Code:", code,
            "\nMessage:", (
                result.get("message")
                if isinstance(result, dict)
                else "No structured error"
            ),
            "\n",
            flush=True,
        )
        if response.status_code == 401:
            raise HTTPException(401, "Session expired")

        if code == "42501" or response.status_code == 403:
            raise HTTPException(
                403, "Load write permission denied"
            )

        if code == "P0002":
            raise HTTPException(
                404, "Load not found in selected agency"
            )

        if code in {"23505", "P0001"}:
            if function_name in {"dispatchly_create_imported_load", "dispatchly_import_load_with_confirmation"}:
                raise HTTPException(409, "A matching load already exists or multiple brokers match. Refresh and check the agency directory.")
            raise HTTPException(
                409,
                "Load conflicts with an existing record "
                "or cannot be edited in its current state",
            )

        if code in {
            "22023", "22003", "23514",
            "23502", "23503"
        }:
            raise HTTPException(
                422, "Invalid load or related records"
            )
        if code == "PGRST202" and function_name == "dispatchly_import_load_with_confirmation":
            raise HTTPException(503, {"code": "rate_confirmation_storage_setup_incomplete"})

        raise HTTPException(
            503, "Load database operation unavailable"
        )

    if not isinstance(result, str):
        raise HTTPException(
            503, "Unexpected database response"
        )

    try:
        return str(UUID(result))
    except (TypeError, ValueError):
        raise HTTPException(
            503, "Invalid load ID returned"
        ) from None


@router.post("/loads", status_code=201)
async def create_cloud_load(
    body: LoadFields,
    request: Request,
):
    require_cloud_mode()

    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )

    agency_id = str(context["agency"]["id"])

    payload = {**normalize_load(body), "p_broker_id": str(body.broker_id)}
    payload["p_agency_id"] = agency_id

    load_id = await call_load_rpc(
        request,
        "dispatchly_create_load",
        payload,
    )

    return {
        "id": load_id,
        "agency_id": agency_id,
        "message": "Load created",
    }


@router.post("/loads/import-confirmed", status_code=201)
async def create_imported_load(body: ConfirmedImport, request: Request):
    require_cloud_mode()
    context = await auth_client.authorized_agency(request, WRITE_ROLES)
    agency_id = str(context["agency"]["id"])
    payload = {**normalize_load(body), "p_agency_id": agency_id,
               "p_new_broker": normalized_broker(body.new_broker)}
    load_id = await call_load_rpc(request, "dispatchly_create_imported_load", payload)
    return {"id": load_id, "agency_id": agency_id, "message": "Load created"}


@router.post("/loads/import-with-document", status_code=201)
async def import_load_with_document(request: Request):
    # Import locally because the extraction module uses the existing load authorization.
    from cloud_rate_confirmation import MAX_BYTES, file_item

    require_cloud_mode()
    context = await auth_client.authorized_agency(request, WRITE_ROLES)
    agency_id = str(context["agency"]["id"])
    size = request.headers.get("content-length", "")
    if not size.isdecimal():
        raise HTTPException(411, "The upload must include its size")
    if int(size) > MAX_BYTES + 65536:
        raise HTTPException(413, "Maximum confirmation size is 6 MiB")

    async with request.form(max_files=1, max_fields=1, max_part_size=16384) as form:
        upload = form.get("document")
        metadata = form.get("draft")
        if not isinstance(upload, UploadFile) or not isinstance(metadata, str):
            raise HTTPException(422, "A reviewed load draft and confirmation are required")
        try:
            body = DocumentImport.model_validate_json(metadata)
        except ValidationError:
            raise HTTPException(422, "Check the reviewed load and broker information") from None
        data = await upload.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            raise HTTPException(413, "Maximum confirmation size is 6 MiB")
        mime = upload.content_type or ""
        await asyncio.to_thread(file_item, data, mime)
        filename = re.split(r"[/\\]", upload.filename or "")[-1]
        filename = re.sub(r"[^A-Za-z0-9._() -]", "_", filename).strip(" .")[:160]
        payload = {
            **normalize_load(body), "p_agency_id": agency_id,
            "p_existing_broker_id": str(body.broker_id) if body.broker_id else None,
            "p_new_broker": normalized_broker(body.new_broker) if body.new_broker else None,
            "p_filename": filename or "rate-confirmation", "p_mime_type": mime,
            "p_data_base64": base64.b64encode(data).decode("ascii"),
        }
        load_id = await call_load_rpc(request, "dispatchly_import_load_with_confirmation", payload)
    return {"id": load_id, "agency_id": agency_id, "message": "Load and rate confirmation saved"}


@router.get("/loads/{load_id}/rate-confirmation")
async def download_rate_confirmation(load_id: UUID, request: Request):
    import json
    from cloud_admin import rpc

    try:
        result = await rpc(request, "dispatchly_get_rate_confirmation", {"p_load_id": str(load_id)},
                           {"owner", "manager", "dispatcher", "accountant"})
    except HTTPException as error:
        if error.status_code == 404:
            raise HTTPException(404, "No saved rate confirmation is available for this load.") from None
        raise
    try:
        document = json.loads(result.body)
        name, mime = document["filename"], document["mime_type"]
        if not re.fullmatch(r"[A-Za-z0-9._() -]{1,160}", name) or mime not in {"application/pdf", "image/jpeg", "image/png"}:
            raise ValueError()
        data = base64.b64decode(document["content"])
        if not 0 < len(data) <= 6 * 1024 * 1024:
            raise ValueError()
    except (KeyError, TypeError, ValueError):
        raise HTTPException(503, "The saved rate confirmation is unavailable") from None
    return Response(data, media_type=mime, headers={
        "Content-Disposition": f'attachment; filename="{name}"',
        "Cache-Control": "no-store, private", "X-Content-Type-Options": "nosniff",
    })


@router.patch("/loads/{load_id}")
async def update_cloud_load(
    load_id: UUID,
    body: LoadFields,
    request: Request,
):
    require_cloud_mode()

    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )

    agency_id = str(context["agency"]["id"])

    payload = {**normalize_load(body), "p_broker_id": str(body.broker_id)}
    payload["p_agency_id"] = agency_id
    payload["p_load_id"] = str(load_id)

    updated_id = await call_load_rpc(
        request,
        "dispatchly_update_load",
        payload,
    )

    return {
        "id": updated_id,
        "agency_id": agency_id,
        "message": "Load updated",
    }
