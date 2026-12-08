
"""Dispatchly TMS — Agency-authorized broker writes."""

from __future__ import annotations

import os
import re
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field

import auth_client


router = APIRouter(
    prefix="/api/cloud",
    tags=["Cloud Broker Management"],
)

WRITE_ROLES = {"owner", "manager"}


class BrokerFields(BaseModel):
    name: str = Field(min_length=2, max_length=160)
    mc: str | None = Field(default=None, max_length=25)
    email: str | None = Field(default=None, max_length=254)
    phone: str | None = Field(default=None, max_length=40)

    class Config:
        extra = "forbid"


def normalized_broker(body: BrokerFields) -> dict:
    name = body.name.strip()

    if len(name) < 2:
        raise HTTPException(
            422, "Broker name must contain at least two characters"
        )

    email = (body.email or "").strip() or None

    if email and not re.fullmatch(
        r"[^@\s]+@[^@\s]+\.[^@\s]+", email
    ):
        raise HTTPException(422, "Invalid broker email")

    return {
        "p_name": name,
        "p_mc": (body.mc or "").strip() or None,
        "p_email": email,
        "p_phone": (body.phone or "").strip() or None,
    }


def require_cloud_mode():
    if os.getenv(
        "DISPATCHLY_AUTH_MODE", "local"
    ).strip().lower() != "supabase":
        raise HTTPException(
            404, "Cloud broker management unavailable"
        )


async def call_broker_rpc(
    request: Request,
    function_name: str,
    payload: dict,
) -> str:
    allowed = {
        "dispatchly_create_broker",
        "dispatchly_update_broker",
    }

    if function_name not in allowed:
        raise HTTPException(500, "Unknown broker operation")

    url, key = auth_client.supabase_settings()

    auth_header = request.headers.get("authorization", "")
    scheme, _, token = auth_header.partition(" ")

    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Valid session required")

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.post(
                f"{url}/rest/v1/rpc/{function_name}",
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
            "Connection interrupted. Refresh brokers before retrying.",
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
                403, "Broker write permission denied"
            )

        if code == "P0002":
            raise HTTPException(
                404, "Broker not found in selected agency"
            )

        if code == "23505":
            raise HTTPException(
                409, "Broker already exists"
            )

        if code in {"22023", "23514", "23502"}:
            raise HTTPException(
                422, "Invalid broker information"
            )

        raise HTTPException(
            503, "Broker database operation unavailable"
        )

    if not isinstance(result, str):
        raise HTTPException(
            503, "Unexpected broker RPC response"
        )

    try:
        return str(UUID(result))
    except (TypeError, ValueError):
        raise HTTPException(
            503, "Invalid broker ID returned"
        ) from None


@router.post("/brokers", status_code=201)
async def create_cloud_broker(
    body: BrokerFields,
    request: Request,
):
    require_cloud_mode()

    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )

    payload = normalized_broker(body)
    payload["p_agency_id"] = context["agency"]["id"]

    broker_id = await call_broker_rpc(
        request,
        "dispatchly_create_broker",
        payload,
    )

    return {
        "id": broker_id,
        "agency_id": context["agency"]["id"],
        "message": "Broker created",
    }


@router.patch("/brokers/{broker_id}")
async def update_cloud_broker(
    broker_id: UUID,
    body: BrokerFields,
    request: Request,
):
    require_cloud_mode()

    context = await auth_client.authorized_agency(
        request, WRITE_ROLES
    )

    payload = normalized_broker(body)
    payload["p_agency_id"] = context["agency"]["id"]
    payload["p_broker_id"] = str(broker_id)

    updated_id = await call_broker_rpc(
        request,
        "dispatchly_update_broker",
        payload,
    )

    return {
        "id": updated_id,
        "agency_id": context["agency"]["id"],
        "message": "Broker updated",
    }
