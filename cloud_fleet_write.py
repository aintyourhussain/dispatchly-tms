
"""Dispatchly TMS — Secure cloud fleet registration."""

from __future__ import annotations

import os
from typing import Literal
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field

import auth_client


router = APIRouter(
    prefix="/api/cloud",
    tags=["Cloud Fleet Management"],
)

WRITE_ROLES = {"owner", "manager"}
READ_ROLES = {
    "owner", "manager", "dispatcher", "accountant"
}

TABLES = {
    "trucks": (
        "id,agency_id,carrier_id,"
        "unit_number,equipment,status"
    ),
    "drivers": (
        "id,agency_id,carrier_id,"
        "name,phone,status"
    ),
}

RPCS = {
    "dispatchly_create_truck",
    "dispatchly_update_truck",
    "dispatchly_create_driver",
    "dispatchly_update_driver",
}


class StrictBody(BaseModel):
    class Config:
        extra = "forbid"


class TruckCreate(StrictBody):
    carrier_id: UUID
    unit_number: str = Field(min_length=1, max_length=40)
    equipment: str = Field(min_length=2, max_length=100)


class TruckUpdate(StrictBody):
    unit_number: str = Field(min_length=1, max_length=40)
    equipment: str = Field(min_length=2, max_length=100)
    status: Literal["active", "inactive"]


class DriverCreate(StrictBody):
    carrier_id: UUID
    name: str = Field(min_length=2, max_length=160)
    phone: str | None = Field(default=None, max_length=40)


class DriverUpdate(StrictBody):
    name: str = Field(min_length=2, max_length=160)
    phone: str | None = Field(default=None, max_length=40)
    status: Literal["active", "inactive"]


def require_cloud_mode():
    if os.getenv(
        "DISPATCHLY_AUTH_MODE", "local"
    ).strip().lower() != "supabase":
        raise HTTPException(
            404, "Cloud fleet management unavailable"
        )


def trimmed_required(value: str, label: str, low: int, high: int):
    result = value.strip()
    if not low <= len(result) <= high:
        raise HTTPException(
            422, f"{label} must have {low}-{high} characters"
        )
    return result


def session_headers(request: Request) -> dict:
    auth = request.headers.get("authorization", "")
    scheme, _, token = auth.partition(" ")

    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Valid session required")

    _, key = auth_client.supabase_settings()

    return {
        "apikey": key,
        "Authorization": f"Bearer {token.strip()}",
        "Accept": "application/json",
    }


async def fleet_rpc(
    request: Request,
    function_name: str,
    payload: dict,
) -> str:
    if function_name not in RPCS:
        raise HTTPException(500, "Unknown fleet operation")

    url, _ = auth_client.supabase_settings()
    headers = session_headers(request)
    headers["Content-Type"] = "application/json"

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.post(
                f"{url.rstrip('/')}/rest/v1/rpc/{function_name}",
                headers=headers,
                json=payload,
            )
    except httpx.RequestError:
        raise HTTPException(
            503,
            "Connection interrupted. Refresh the fleet "
            "list before retrying.",
        ) from None

    try:
        data = response.json()
    except ValueError:
        data = None

    if response.status_code >= 400:
        code = (
            data.get("code")
            if isinstance(data, dict)
            else None
        )

        if response.status_code == 401:
            raise HTTPException(401, "Session expired")

        if code == "42501" or response.status_code == 403:
            raise HTTPException(
                403, "Fleet write permission denied"
            )

        if code == "P0002":
            raise HTTPException(404, "Resource not found")

        if code in {"23505", "P0001"}:
            raise HTTPException(
                409,
                "Duplicate unit number or resource is "
                "assigned to an open load",
            )

        if code in {"22023", "23502", "23503", "23514"}:
            raise HTTPException(
                422, "Invalid fleet information"
            )

        if code == "PGRST202":
            raise HTTPException(
                503,
                "Fleet database function not available"
            )

        raise HTTPException(
            503, "Fleet database operation unavailable"
        )

    if not isinstance(data, str):
        raise HTTPException(
            503, "Unexpected fleet database response"
        )

    try:
        return str(UUID(data))
    except (TypeError, ValueError):
        raise HTTPException(
            503, "Invalid resource ID returned"
        ) from None


async def fleet_read(
    request: Request,
    resource: str,
    agency_id: str,
    carrier_id: UUID | None = None,
) -> list:
    if resource not in TABLES:
        raise HTTPException(500, "Unknown fleet resource")

    url, _ = auth_client.supabase_settings()

    params = {
        "select": TABLES[resource],
        "agency_id": f"eq.{agency_id}",
        "order": "created_at.desc",
        "limit": "200",
    }

    if carrier_id is not None:
        params["carrier_id"] = f"eq.{carrier_id}"

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.get(
                f"{url.rstrip('/')}/rest/v1/{resource}",
                headers=session_headers(request),
                params=params,
            )
    except httpx.RequestError:
        raise HTTPException(
            503, "Fleet records temporarily unavailable"
        ) from None

    if response.status_code == 401:
        raise HTTPException(401, "Session expired")

    if response.status_code == 403:
        raise HTTPException(
            403, "Fleet read permission denied"
        )

    if response.status_code != 200:
        raise HTTPException(
            503, "Unable to retrieve fleet records"
        )

    try:
        rows = response.json()
    except ValueError:
        rows = None

    if not isinstance(rows, list):
        raise HTTPException(
            503, "Unexpected fleet response"
        )

    # Defense in depth, in addition to Supabase RLS.
    if any(
        not isinstance(row, dict)
        or str(row.get("agency_id")) != agency_id
        for row in rows
    ):
        raise HTTPException(
            503, "Invalid agency-scoped fleet response"
        )

    return rows


@router.get("/trucks")
async def list_cloud_trucks(
    request: Request,
    carrier_id: UUID | None = None,
):
    require_cloud_mode()
    context = await auth_client.authorized_agency(
        request, READ_ROLES
    )
    return await fleet_read(
        request,
        "trucks",
        str(context["agency"]["id"]),
        carrier_id,
    )


@router.get("/drivers")
async def list_cloud_drivers(
    request: Request,
    carrier_id: UUID | None = None,
):
    require_cloud_mode()
    context = await auth_client.authorized_agency(
        request, READ_ROLES
    )
    return await fleet_read(
        request,
        "drivers",
        str(context["agency"]["id"]),
        carrier_id,
    )


@router.post("/trucks", status_code=201)
async def create_cloud_truck(
    body: TruckCreate,
    request: Request,
):
    require_cloud_mode()
    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )
    agency_id = str(context["agency"]["id"])

    resource_id = await fleet_rpc(
        request,
        "dispatchly_create_truck",
        {
            "p_agency_id": agency_id,
            "p_carrier_id": str(body.carrier_id),
            "p_unit_number": trimmed_required(
                body.unit_number, "Unit number", 1, 40
            ),
            "p_equipment": trimmed_required(
                body.equipment, "Equipment", 2, 100
            ),
        },
    )

    return {
        "id": resource_id,
        "agency_id": agency_id,
        "message": "Truck created",
    }


@router.patch("/trucks/{truck_id}")
async def update_cloud_truck(
    truck_id: UUID,
    body: TruckUpdate,
    request: Request,
):
    require_cloud_mode()
    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )
    agency_id = str(context["agency"]["id"])

    resource_id = await fleet_rpc(
        request,
        "dispatchly_update_truck",
        {
            "p_agency_id": agency_id,
            "p_truck_id": str(truck_id),
            "p_unit_number": trimmed_required(
                body.unit_number, "Unit number", 1, 40
            ),
            "p_equipment": trimmed_required(
                body.equipment, "Equipment", 2, 100
            ),
            "p_status": body.status,
        },
    )

    return {
        "id": resource_id,
        "agency_id": agency_id,
        "message": "Truck updated",
    }


@router.post("/drivers", status_code=201)
async def create_cloud_driver(
    body: DriverCreate,
    request: Request,
):
    require_cloud_mode()
    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )
    agency_id = str(context["agency"]["id"])

    resource_id = await fleet_rpc(
        request,
        "dispatchly_create_driver",
        {
            "p_agency_id": agency_id,
            "p_carrier_id": str(body.carrier_id),
            "p_name": trimmed_required(
                body.name, "Driver name", 2, 160
            ),
            "p_phone": (
                (body.phone or "").strip() or None
            ),
        },
    )

    return {
        "id": resource_id,
        "agency_id": agency_id,
        "message": "Driver created",
    }


@router.patch("/drivers/{driver_id}")
async def update_cloud_driver(
    driver_id: UUID,
    body: DriverUpdate,
    request: Request,
):
    require_cloud_mode()
    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )
    agency_id = str(context["agency"]["id"])

    resource_id = await fleet_rpc(
        request,
        "dispatchly_update_driver",
        {
            "p_agency_id": agency_id,
            "p_driver_id": str(driver_id),
            "p_name": trimmed_required(
                body.name, "Driver name", 2, 160
            ),
            "p_phone": (
                (body.phone or "").strip() or None
            ),
            "p_status": body.status,
        },
    )

    return {
        "id": resource_id,
        "agency_id": agency_id,
        "message": "Driver updated",
    }
