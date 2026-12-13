"""Carrier login/workspace HTTP boundary and agency staff access administration."""

from __future__ import annotations

import re
from uuid import UUID

import httpx
from supabase_http import supabase_client
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field

import auth_client
from cloud_load_write import require_cloud_mode

router = APIRouter(prefix="/api/carrier/v1", tags=["Carrier App"])
staff_router = APIRouter(prefix="/api/cloud/carriers", tags=["Carrier App access"])
STAFF_ROLES = {"owner", "manager"}


def provider_headers(request: Request) -> dict:
    require_cloud_mode()
    scheme, _, token = request.headers.get("authorization", "").partition(" ")
    token = token.strip()
    if scheme.lower() != "bearer" or not token or len(token) > 8192 or any(c.isspace() for c in token):
        raise HTTPException(401, "Valid bearer token required")
    _, key = auth_client.supabase_settings()
    return {"Authorization": f"Bearer {token}", "apikey": key, "Cache-Control": "no-store"}


async def carrier_headers(request: Request) -> dict:
    headers = provider_headers(request)
    # Supabase verifies the JWT. A valid session and a grant are separate checks.
    user = await auth_client._supabase_get("/auth/v1/user", headers["Authorization"][7:])
    if not isinstance(user, dict) or not user.get("id") or user.get("is_anonymous"):
        raise HTTPException(401, "Invalid carrier session")
    auth_client._uuid(user["id"])
    if not user.get("email") or not user.get("email_confirmed_at"):
        raise HTTPException(403, "Verify your email before using Dispatchly Carrier")
    return headers


async def mobile_rpc(headers: dict, name: str, payload: dict):
    """Forward the caller JWT. SQL checks the agency/carrier relationship again."""
    url, _ = auth_client.supabase_settings()
    try:
        async with supabase_client(15) as client:
            result = await client.post(
                f"{url}/rest/v1/rpc/{name}", headers=headers, json=payload
            )
    except httpx.RequestError:
        raise HTTPException(503, "Carrier service temporarily unavailable") from None
    try:
        data = result.json()
    except ValueError:
        data = None
    if result.status_code != 200:
        code = data.get("code") if isinstance(data, dict) else None
        if result.status_code == 401:
            raise HTTPException(401, "Invalid or expired session")
        if code == "42501" or result.status_code == 403:
            raise HTTPException(403, "Carrier operation permission denied")
        if code == "P0002":
            detail = ("No eligible verified carrier login or active carrier relationship was found"
                      if name == "dispatchly_carrier_app_access_grant" else "Carrier record unavailable")
            raise HTTPException(404, detail)
        if code in {"P0001", "23503", "23505"}:
            raise HTTPException(409, "Carrier operation conflicts with existing records")
        if code in {"22023", "23514"}:
            raise HTTPException(422, "Invalid carrier operation input")
        if code == "PGRST202" and name.startswith("dispatchly_carrier_app_access_"):
            raise HTTPException(503, {
                "code": "carrier_app_access_setup_incomplete",
                "message": "Mobile App Access setup is incomplete. Check the Carrier App Access "
                           "migration and Supabase schema cache.",
            })
        raise HTTPException(503, "Carrier database operation unavailable")
    if data is None:
        raise HTTPException(503, "Invalid carrier database response")
    return data


def workspace_ids(request: Request) -> tuple[str, str]:
    try:
        agency_id = str(UUID(request.headers.get("x-agency-id", "")))
        carrier_id = str(UUID(request.headers.get("x-carrier-id", "")))
    except ValueError:
        raise HTTPException(400, "Select a workspace using X-Agency-Id and X-Carrier-Id") from None
    return agency_id, carrier_id


async def workspace(request: Request) -> tuple[str, str, dict]:
    headers = await carrier_headers(request)
    agency_id, carrier_id = workspace_ids(request)
    allowed = await mobile_rpc(headers, "dispatchly_carrier_app_workspace", {
        "p_agency": agency_id, "p_carrier": carrier_id,
    })
    if allowed is not True:
        raise HTTPException(403, "Carrier workspace access denied")
    return agency_id, carrier_id, headers


@router.get("/auth/config")
def carrier_auth_config():
    require_cloud_mode()
    url, key = auth_client.supabase_settings()
    return {"url": url, "publishable_key": key, "email_verification_required": True}


@router.get("/workspaces")
async def list_carrier_workspaces(request: Request):
    data = await mobile_rpc(await carrier_headers(request), "dispatchly_carrier_app_workspaces", {})
    if not isinstance(data, dict) or not isinstance(data.get("workspaces"), list):
        raise HTTPException(503, "Invalid carrier workspace response")
    return data


@router.get("/workspace")
async def selected_carrier_workspace(request: Request):
    agency_id, carrier_id, _ = await workspace(request)
    return {"agency_id": agency_id, "carrier_id": carrier_id}


class GrantBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    email: str = Field(min_length=3, max_length=254)


async def staff_access(request: Request, operation: str, carrier_id: UUID, **fields):
    headers = provider_headers(request)
    context = await auth_client.authorized_agency(request, STAFF_ROLES)
    data = await mobile_rpc(headers, operation, {
        "p_agency": context["agency"]["id"], "p_carrier": str(carrier_id), **fields,
    })
    if not isinstance(data, dict) or not all(isinstance(data.get(key), list) for key in ("accounts", "history")):
        raise HTTPException(503, "Invalid carrier access response")
    return data


@staff_router.get("/{carrier_id}/app-access")
async def list_carrier_access(carrier_id: UUID, request: Request):
    return await staff_access(request, "dispatchly_carrier_app_access_list", carrier_id)


@staff_router.post("/{carrier_id}/app-access")
async def grant_carrier_access(carrier_id: UUID, body: GrantBody, request: Request):
    email = body.email.strip().lower()
    if not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email):
        raise HTTPException(422, "Enter a valid carrier email address")
    return await staff_access(request, "dispatchly_carrier_app_access_grant", carrier_id, p_email=email)


@staff_router.delete("/{carrier_id}/app-access/{user_id}")
async def revoke_carrier_access(carrier_id: UUID, user_id: UUID, request: Request):
    return await staff_access(request, "dispatchly_carrier_app_access_revoke", carrier_id, p_user=str(user_id))
