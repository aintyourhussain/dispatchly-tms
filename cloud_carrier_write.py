
"""Dispatchly TMS — Secure cloud carrier writes."""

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
    tags=["Cloud Carrier Management"],
)

WRITE_ROLES = {"owner", "manager"}


class CarrierTerms(BaseModel):
    fee_type: Literal["percentage", "flat"] = "percentage"
    fee_bps: int = Field(default=600, ge=0, le=2500)
    weekly_fee_cents: int = Field(
        default=0, ge=0, le=10_000_000
    )

    class Config:
        extra = "forbid"


class CarrierCreate(CarrierTerms):
    legal_name: str = Field(min_length=2, max_length=160)
    usdot: str | None = Field(default=None, max_length=25)
    mc: str | None = Field(default=None, max_length=25)


def validate_terms(terms: CarrierTerms):
    if terms.fee_type == "percentage":
        if not (
            1 <= terms.fee_bps <= 2500
            and terms.weekly_fee_cents == 0
        ):
            raise HTTPException(
                422,
                "Percentage requires fee_bps 1–2500 "
                "and weekly_fee_cents 0",
            )

    elif terms.fee_type == "flat":
        if not (
            terms.fee_bps == 0
            and 1 <= terms.weekly_fee_cents <= 10_000_000
        ):
            raise HTTPException(
                422,
                "Flat fee requires fee_bps 0 "
                "and a positive weekly fee",
            )


def check_cloud_mode():
    if os.getenv(
        "DISPATCHLY_AUTH_MODE", "local"
    ).strip().lower() != "supabase":
        raise HTTPException(
            404, "Cloud carrier management unavailable"
        )


async def _post_rpc(
    request: Request,
    function_name: str,
    payload: dict,
):
    """Call an allowlisted PostgreSQL RPC with user JWT."""

    allowed = {
        "dispatchly_create_carrier",
        "dispatchly_update_carrier_terms",
        "dispatchly_delete_unused_carrier",
    }

    if function_name not in allowed:
        raise HTTPException(500, "Unknown carrier operation")

    url, key = auth_client.supabase_settings()

    token = request.headers.get(
        "authorization", ""
    ).partition(" ")[2].strip()

    if not token:
        raise HTTPException(401, "Session required")

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.post(
                f"{url}/rest/v1/rpc/{function_name}",
                headers={
                    "apikey": key,
                    "Authorization": f"Bearer {token}",
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                },
                json=payload,
            )

    except httpx.RequestError:
        # Do not retry automatically: an insert might
        # already have succeeded before a timeout.
        raise HTTPException(
            503,
            "Cloud write outcome uncertain. "
            "Refresh records before trying again.",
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
                403, "Carrier write permission denied"
            )

        if code == "23503":
            raise HTTPException(409, "Carrier has linked records or Carrier App access history and cannot be deleted")

        if code == "23505":
            raise HTTPException(
                409, "Carrier identifier already exists"
            )

        if code == "P0002":
            raise HTTPException(
                404, "Carrier relationship unavailable"
            )

        if code in {"22023", "23514", "23502"}:
            raise HTTPException(
                422, "Invalid carrier information"
            )

        raise HTTPException(
            503,
            "Carrier database operation unavailable",
        )

    if not isinstance(data, str):
        raise HTTPException(
            503, "Unexpected carrier RPC response"
        )

    try:
        return str(UUID(data))
    except (ValueError, TypeError):
        raise HTTPException(
            503, "Invalid carrier ID returned"
        ) from None


@router.post("/carriers", status_code=201)
async def create_cloud_carrier(
    request: Request,
    body: CarrierCreate,
):
    check_cloud_mode()

    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )

    name = body.legal_name.strip()

    if len(name) < 2:
        raise HTTPException(422, "Carrier name is required")

    validate_terms(body)

    agency_id = context["agency"]["id"]

    carrier_id = await _post_rpc(
        request,
        "dispatchly_create_carrier",
        {
            "p_agency_id": agency_id,
            "p_legal_name": name,
            "p_usdot": (body.usdot or "").strip() or None,
            "p_mc": (body.mc or "").strip() or None,
            "p_fee_type": body.fee_type,
            "p_fee_bps": body.fee_bps,
            "p_weekly_fee_cents": body.weekly_fee_cents,
        },
    )

    return {
        "id": carrier_id,
        "agency_id": agency_id,
        "message": "Carrier created",
    }


@router.patch("/carriers/{carrier_id}/terms")
async def update_cloud_carrier_terms(
    carrier_id: UUID,
    body: CarrierTerms,
    request: Request,
):
    check_cloud_mode()

    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )

    validate_terms(body)

    agency_id = context["agency"]["id"]

    updated_id = await _post_rpc(
        request,
        "dispatchly_update_carrier_terms",
        {
            "p_agency_id": agency_id,
            "p_carrier_id": str(carrier_id),
            "p_fee_type": body.fee_type,
            "p_fee_bps": body.fee_bps,
            "p_weekly_fee_cents": body.weekly_fee_cents,
        },
    )

    return {
        "id": updated_id,
        "agency_id": agency_id,
        "message": "Carrier pricing updated",
    }


@router.delete("/carriers/{carrier_id}")
async def delete_unused_cloud_carrier(carrier_id: UUID, request: Request):
    check_cloud_mode()
    context = await auth_client.authorized_agency(request, WRITE_ROLES)
    if request.query_params or await request.body():
        raise HTTPException(422, "Carrier deletion accepts only the carrier ID in the path")
    agency_id = context["agency"]["id"]
    deleted_id = await _post_rpc(request, "dispatchly_delete_unused_carrier", {
        "p_agency_id": agency_id, "p_carrier_id": str(carrier_id),
    })
    if deleted_id != str(carrier_id):
        raise HTTPException(503, "Deletion outcome uncertain. Refresh carrier records before retrying.")
    return {"id": deleted_id, "agency_id": agency_id, "message": "Carrier deleted"}
