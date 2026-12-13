
"""Dispatchly TMS — Task 6C.3E cloud load writes."""

from __future__ import annotations

import asyncio
import base64
import logging
import os
import re
from datetime import date
from typing import Literal
from uuid import UUID

import httpx
from supabase_http import supabase_client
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
logger = logging.getLogger(__name__)

STOP_RPC_FALLBACKS = {
    "dispatchly_create_load_with_stops": "dispatchly_create_load",
    "dispatchly_update_load_with_stops": "dispatchly_update_load",
    "dispatchly_create_imported_load_with_stops": "dispatchly_create_imported_load",
    "dispatchly_import_load_with_confirmation_stops": "dispatchly_import_load_with_confirmation",
}


class StopDetails(BaseModel):
    stop_type: Literal["pickup", "delivery"]
    facility: str | None = Field(default=None, max_length=160)
    location: str = Field(min_length=2, max_length=200)
    address: str | None = Field(default=None, max_length=300)
    scheduled_date: date | None = None
    scheduled_time: str | None = Field(default=None, max_length=80)
    instructions: str | None = Field(default=None, max_length=500)

    class Config:
        extra = "forbid"


class LoadDetails(BaseModel):
    carrier_id: UUID
    load_number: str = Field(min_length=1, max_length=60)
    origin: str = Field(min_length=2, max_length=200)
    destination: str = Field(min_length=2, max_length=200)
    pickup_date: date
    delivery_date: date
    gross_cents: int = Field(ge=0)
    stops: list["StopDetails"] | None = Field(default=None, max_length=50)

    @model_validator(mode="after")
    def validate_stops(self):
        if self.stops is not None and (
            len(self.stops) < 2
            or self.stops[0].stop_type != "pickup"
            or self.stops[-1].stop_type != "delivery"
        ):
            raise ValueError("The first stop must be pickup and the last stop must be delivery")
        return self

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
        "dispatchly_create_load_with_stops",
        "dispatchly_update_load",
        "dispatchly_update_load_with_stops",
        "dispatchly_create_imported_load",
        "dispatchly_create_imported_load_with_stops",
        "dispatchly_import_load_with_confirmation",
        "dispatchly_import_load_with_confirmation_stops",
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
        async with supabase_client(15) as client:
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
            if function_name in {
                "dispatchly_create_imported_load",
                "dispatchly_create_imported_load_with_stops",
                "dispatchly_import_load_with_confirmation",
                "dispatchly_import_load_with_confirmation_stops",
            }:
                raise HTTPException(409, "A matching load already exists or multiple brokers match. Refresh and check the agency directory.")
            raise HTTPException(
                409,
                "Load conflicts with an existing record "
                "or cannot be edited in its current state",
            )

        if code == "PGRST202" and function_name in STOP_RPC_FALLBACKS:
            raise HTTPException(
                503, {"code": "multi_stop_setup_incomplete"}
            )

        if code in {
            "22023", "22003", "22007", "23514",
            "23502", "23503"
        }:
            raise HTTPException(
                422, "Invalid load or related records"
            )
        if code == "PGRST202" and function_name in {
            "dispatchly_import_load_with_confirmation",
            "dispatchly_import_load_with_confirmation_stops",
        }:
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


async def call_load_rpc_with_legacy_fallback(
    request: Request,
    function_name: str,
    payload: dict,
    stop_count: int,
) -> str:
    try:
        return await call_load_rpc(request, function_name, payload)
    except HTTPException as error:
        stops = payload["p_stops"]
        if (
            stop_count != 2
            or any(stop.get(field) for stop in stops for field in ("facility", "address", "scheduled_time", "instructions"))
            or stops[0]["location"].strip() != payload["p_origin"]
            or stops[1]["location"].strip() != payload["p_destination"]
            or stops[0].get("scheduled_date") != payload["p_pickup_date"]
            or stops[1].get("scheduled_date") != payload["p_delivery_date"]
            or function_name not in STOP_RPC_FALLBACKS
            or error.status_code != 503
            or not isinstance(error.detail, dict)
            or error.detail.get("code") != "multi_stop_setup_incomplete"
        ):
            raise

        logger.warning(
            "Multi-stop RPC unavailable; saving a two-stop route "
            "through the legacy load workflow"
        )
        legacy_payload = {
            key: value for key, value in payload.items()
            if key != "p_stops"
        }
        return await call_load_rpc(
            request,
            STOP_RPC_FALLBACKS[function_name],
            legacy_payload,
        )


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
    function_name = "dispatchly_create_load"
    if body.stops is not None:
        payload["p_stops"] = [stop.model_dump(mode="json") for stop in body.stops]
        function_name = "dispatchly_create_load_with_stops"

    load_id = (
        await call_load_rpc_with_legacy_fallback(
            request, function_name, payload, len(body.stops)
        )
        if body.stops is not None
        else await call_load_rpc(request, function_name, payload)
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
    function_name = "dispatchly_create_imported_load"
    if body.stops is not None:
        payload["p_stops"] = [stop.model_dump(mode="json") for stop in body.stops]
        function_name = "dispatchly_create_imported_load_with_stops"
    load_id = (
        await call_load_rpc_with_legacy_fallback(
            request, function_name, payload, len(body.stops)
        )
        if body.stops is not None
        else await call_load_rpc(request, function_name, payload)
    )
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
        function_name = "dispatchly_import_load_with_confirmation"
        if body.stops is not None:
            payload["p_stops"] = [stop.model_dump(mode="json") for stop in body.stops]
            function_name = "dispatchly_import_load_with_confirmation_stops"
        load_id = (
            await call_load_rpc_with_legacy_fallback(
                request, function_name, payload, len(body.stops)
            )
            if body.stops is not None
            else await call_load_rpc(request, function_name, payload)
        )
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
    function_name = "dispatchly_update_load"
    if body.stops is not None:
        payload["p_stops"] = [stop.model_dump(mode="json") for stop in body.stops]
        function_name = "dispatchly_update_load_with_stops"

    updated_id = (
        await call_load_rpc_with_legacy_fallback(
            request, function_name, payload, len(body.stops)
        )
        if body.stops is not None
        else await call_load_rpc(request, function_name, payload)
    )

    return {
        "id": updated_id,
        "agency_id": agency_id,
        "message": "Load updated",
    }
