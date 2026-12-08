
"""Dispatchly TMS — Secure cloud truck/driver assignment."""

from __future__ import annotations

import os
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel

import auth_client


router = APIRouter(
    prefix="/api/cloud",
    tags=["Cloud Load Assignment"],
)

WRITE_ROLES = {"owner", "manager"}


class AssignmentFields(BaseModel):
    truck_id: UUID
    driver_id: UUID

    class Config:
        extra = "forbid"


def require_cloud_mode() -> None:
    if os.getenv(
        "DISPATCHLY_AUTH_MODE", "local"
    ).strip().lower() != "supabase":
        raise HTTPException(
            status_code=404,
            detail="Cloud assignments unavailable",
        )


async def call_assignment_rpc(
    request: Request,
    payload: dict,
) -> str:
    url, key = auth_client.supabase_settings()

    authorization = request.headers.get(
        "authorization", ""
    )

    scheme, _, token = authorization.partition(" ")

    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Valid session required")

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.post(
                (
                    f"{url.rstrip('/')}/rest/v1/rpc/"
                    "dispatchly_assign_load_resources"
                ),
                headers={
                    "apikey": key,
                    "Authorization": f"Bearer {token.strip()}",
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                },
                json=payload,
            )

    except httpx.RequestError:
        raise HTTPException(
            503,
            "Connection interrupted. Refresh the load "
            "before retrying the assignment.",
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

        if response.status_code == 401:
            raise HTTPException(401, "Session expired")

        if code == "42501" or response.status_code == 403:
            raise HTTPException(
                403, "Assignment permission denied"
            )

        if code == "P0002":
            raise HTTPException(
                404, "Load not found in selected agency"
            )

        if code in {"P0001", "23514"}:
            raise HTTPException(
                409,
                "Assignment conflict or load not eligible",
            )

        if code in {"22023", "23503", "23502"}:
            raise HTTPException(
                422, "Invalid truck, driver, or carrier"
            )

        if code == "PGRST202":
            raise HTTPException(
                503,
                "Assignment database function unavailable",
            )

        raise HTTPException(
            503, "Assignment database operation unavailable"
        )

    if not isinstance(result, str):
        raise HTTPException(
            503, "Unexpected assignment response"
        )

    try:
        return str(UUID(result))
    except (TypeError, ValueError):
        raise HTTPException(
            503, "Invalid load ID returned"
        ) from None


@router.put("/loads/{load_id}/assignment")
async def assign_cloud_load_resources(
    load_id: UUID,
    body: AssignmentFields,
    request: Request,
):
    require_cloud_mode()

    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )

    agency_id = str(context["agency"]["id"])

    payload = {
        "p_agency_id": agency_id,
        "p_load_id": str(load_id),
        "p_truck_id": str(body.truck_id),
        "p_driver_id": str(body.driver_id),
    }

    assigned_id = await call_assignment_rpc(
        request,
        payload,
    )

    return {
        "id": assigned_id,
        "agency_id": agency_id,
        "truck_id": str(body.truck_id),
        "driver_id": str(body.driver_id),
        "message": "Truck and driver assigned",
    }
