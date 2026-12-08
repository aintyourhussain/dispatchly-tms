
"""
Dispatchly TMS — Task 6C.3E-D2
Secure cloud load status workflow.

Uses the authenticated user's Supabase JWT.
Never uses the service-role key.
"""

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
    tags=["Cloud Load Status Workflow"],
)

STATUS_ROLES = {
    "owner", "manager", "dispatcher"
}

READ_ROLES = {
    "owner", "manager", "dispatcher", "accountant"
}

LOAD_STATUSES = (
    "booked",
    "dispatched",
    "picked_up",
    "in_transit",
    "delivered",
    "cancelled",
)

LoadStatus = Literal[
    "booked",
    "dispatched",
    "picked_up",
    "in_transit",
    "delivered",
    "cancelled",
]


class StatusTransitionBody(BaseModel):
    expected_status: LoadStatus
    next_status: LoadStatus
    reason: str | None = Field(
        default=None,
        max_length=500,
    )

    class Config:
        extra = "forbid"


def require_cloud_mode() -> None:
    mode = os.getenv(
        "DISPATCHLY_AUTH_MODE", "local"
    ).strip().lower()

    if mode != "supabase":
        raise HTTPException(
            status_code=404,
            detail="Cloud status workflow unavailable",
        )


def get_session_headers(request: Request) -> dict:
    authorization = request.headers.get(
        "authorization", ""
    )

    scheme, _, token = authorization.partition(" ")

    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(
            status_code=401,
            detail="Valid session required",
        )

    _, publishable_key = (
        auth_client.supabase_settings()
    )

    return {
        "apikey": publishable_key,
        "Authorization": f"Bearer {token.strip()}",
        "Accept": "application/json",
        "Content-Type": "application/json",
    }


def handle_rpc_error(response: httpx.Response) -> None:
    if response.status_code < 400:
        return

    try:
        data = response.json()
    except ValueError:
        data = {}

    if not isinstance(data, dict):
        data = {}

    code = data.get("code")
    message = data.get("message", "")

    if response.status_code == 401:
        raise HTTPException(
            401, "Session expired"
        )

    if code == "42501" or response.status_code == 403:
        raise HTTPException(
            403, "Status change permission denied"
        )

    if code == "P0002":
        raise HTTPException(
            404, "Load not found in selected agency"
        )

    if code == "P0001":
        if "refresh first" in message.lower():
            raise HTTPException(
                409,
                "Load status has changed. Refresh first.",
            )

        raise HTTPException(
            409,
            "Invalid status transition or load not eligible",
        )

    if code in {"22023", "23502", "23514"}:
        raise HTTPException(
            422, "Invalid transition information"
        )

    if code == "PGRST202":
        raise HTTPException(
            503, "Status workflow RPC unavailable"
        )

    raise HTTPException(
        503, "Status workflow database operation unavailable"
    )


async def call_transition_rpc(
    request: Request,
    payload: dict,
) -> str:
    url, _ = auth_client.supabase_settings()

    endpoint = (
        f"{url.rstrip('/')}/rest/v1/rpc/"
        "dispatchly_transition_load"
    )

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.post(
                endpoint,
                headers=get_session_headers(request),
                json=payload,
            )

    except httpx.RequestError:
        raise HTTPException(
            503,
            "Connection interrupted. Refresh the load "
            "before attempting another status change.",
        ) from None

    handle_rpc_error(response)

    try:
        result = response.json()
    except ValueError:
        result = None

    if not isinstance(result, str):
        raise HTTPException(
            503,
            "Unexpected status workflow response",
        )

    try:
        return str(UUID(result))
    except (TypeError, ValueError):
        raise HTTPException(
            503,
            "Invalid load ID returned",
        ) from None


async def get_status_events(
    request: Request,
    agency_id: str,
    load_id: str,
) -> list:
    url, _ = auth_client.supabase_settings()

    try:
        async with httpx.AsyncClient(
            timeout=15,
            follow_redirects=False,
        ) as client:
            response = await client.get(
                f"{url.rstrip('/')}/rest/v1/load_events",
                headers=get_session_headers(request),
                params={
                    "select": (
                        "id,agency_id,carrier_id,load_id,"
                        "event_type,note,actor_id,"
                        "previous_status,new_status,created_at"
                    ),
                    "agency_id": f"eq.{agency_id}",
                    "load_id": f"eq.{load_id}",
                    "order": "created_at.desc,id.desc",
                    "limit": "100",
                },
            )

    except httpx.RequestError:
        raise HTTPException(
            503, "Status history temporarily unavailable"
        ) from None

    if response.status_code == 401:
        raise HTTPException(401, "Session expired")

    if response.status_code == 403:
        raise HTTPException(
            403, "Status history access denied"
        )

    if response.status_code != 200:
        raise HTTPException(
            503, "Unable to retrieve status history"
        )

    try:
        rows = response.json()
    except ValueError:
        rows = None

    if not isinstance(rows, list):
        raise HTTPException(
            503, "Invalid history response"
        )

    # Defense in depth beyond Supabase RLS.
    for row in rows:
        if (
            not isinstance(row, dict)
            or str(row.get("agency_id")) != agency_id
            or str(row.get("load_id")) != load_id
        ):
            raise HTTPException(
                503, "Invalid agency-scoped history"
            )

    return rows


@router.put("/loads/{load_id}/status")
async def transition_cloud_load(
    load_id: UUID,
    body: StatusTransitionBody,
    request: Request,
):
    require_cloud_mode()

    # Cancellation is restricted to Owner/Manager.
    allowed_roles = (
        {"owner", "manager"}
        if body.next_status == "cancelled"
        else STATUS_ROLES
    )

    context = await auth_client.authorized_agency(
        request,
        allowed_roles,
    )

    agency_id = str(context["agency"]["id"])

    reason = (
        body.reason.strip()
        if body.reason is not None
        else None
    )

    if body.expected_status == body.next_status:
        raise HTTPException(
            422,
            "New status must differ from current status",
        )

    if body.next_status == "cancelled":
        if not reason or len(reason) < 5:
            raise HTTPException(
                422,
                "Cancellation requires a reason of "
                "at least 5 characters",
            )

    payload = {
        "p_agency_id": agency_id,
        "p_load_id": str(load_id),
        "p_expected_status": body.expected_status,
        "p_next_status": body.next_status,
        "p_reason": reason,
    }

    updated_id = await call_transition_rpc(
        request,
        payload,
    )

    return {
        "id": updated_id,
        "agency_id": agency_id,
        "previous_status": body.expected_status,
        "status": body.next_status,
        "message": "Load status updated successfully",
    }


@router.get("/loads/{load_id}/events")
async def list_cloud_load_events(
    load_id: UUID,
    request: Request,
):
    require_cloud_mode()

    context = await auth_client.authorized_agency(
        request,
        READ_ROLES,
    )

    agency_id = str(context["agency"]["id"])

    return await get_status_events(
        request,
        agency_id,
        str(load_id),
    )
