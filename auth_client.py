
"""Dispatchly TMS - Supabase authentication and agency access."""

from __future__ import annotations

import asyncio
import os
import base64
import json
from urllib.parse import urlsplit
from uuid import UUID

import httpx
from supabase_http import supabase_client
from fastapi import HTTPException, Request


ROLES = frozenset({
    "owner",
    "manager",
    "dispatcher",
    "accountant",
    "viewer",
})


def supabase_settings() -> tuple[str, str]:
    url = os.getenv("SUPABASE_URL", "").strip().rstrip("/")

    key = (
        os.getenv("SUPABASE_PUBLISHABLE_KEY", "").strip()
        or os.getenv("SUPABASE_ANON_KEY", "").strip()
    )

    parsed = urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password
            or parsed.path or parsed.query or parsed.fragment or not key):
        raise HTTPException(
            503, "Supabase Auth is not configured"
        )

    public_key = key.startswith("sb_publishable_")
    if not public_key and key.count(".") == 2:
        try:
            segment = key.split(".")[1]
            claims = json.loads(base64.urlsafe_b64decode(segment + "=" * (-len(segment) % 4)))
            public_key = isinstance(claims, dict) and claims.get("role") == "anon"
        except (ValueError, TypeError):
            public_key = False
    # This checks the key type before it can be sent to a browser; Supabase
    # still validates its authenticity and every user JWT independently.
    if not public_key:
        raise HTTPException(
            503, "A public Supabase API key is required"
        )

    return url, key

async def _supabase_get(
    path: str,
    token: str,
    params: dict | None = None,
):
    url, key = supabase_settings()

    try:
        async with supabase_client(10) as client:
            response = await client.get(
                url + path,
                headers={
                    "apikey": key,
                    "Authorization": f"Bearer {token}",
                },
                params=params,
            )
    except httpx.RequestError:
        raise HTTPException(
            503, "Authentication service temporarily unavailable"
        ) from None

    if response.status_code in (401, 403) and path == "/auth/v1/user":
        raise HTTPException(401, "Invalid or expired session")

    if response.status_code >= 400:
        if path.startswith("/rest/v1/"):
            try:
                error = response.json()
            except ValueError:
                error = None
            code = error.get("code") if isinstance(error, dict) else None
            if code == "42501":
                raise HTTPException(403, {"code": "database_access_denied", "upstream_code": code})
            if response.status_code == 401:
                raise HTTPException(401, "Invalid or expired session")
            if code in {"PGRST200", "PGRST201", "PGRST204", "PGRST205", "42703", "42P01"}:
                raise HTTPException(
                    503,
                    {
                        "code": "supabase_schema_unavailable",
                        "upstream_code": code,
                    },
                )
        raise HTTPException(
            503, "Agency authorization service unavailable"
        )

    try:
        return response.json()
    except ValueError:
        raise HTTPException(
            503, "Invalid authentication service response"
        ) from None


def _uuid(value: str) -> str:
    try:
        return str(UUID(str(value)))
    except (ValueError, AttributeError, TypeError):
        raise HTTPException(
            401, "Invalid authentication identity"
        ) from None


async def authenticated_context(request: Request) -> dict:
    authorization = request.headers.get("authorization", "")

    scheme, _, token = authorization.partition(" ")
    token = token.strip()

    if (
        scheme.lower() != "bearer"
        or not token
        or len(token) > 8192
    ):
        raise HTTPException(
            401, "Valid bearer token required"
        )

    # Supabase verifies the actual access token.
    user = await _supabase_get(
        "/auth/v1/user",
        token,
    )

    if (
        not isinstance(user, dict)
        or not user.get("id")
        or user.get("is_anonymous")
    ):
        raise HTTPException(
            401, "Invalid authentication identity"
        )

    user_id = _uuid(user["id"])

    # Query using the USER token, not a secret admin key.
    # PostgreSQL RLS restricts what this identity can see.
    members_result = _supabase_get(
        "/rest/v1/agency_members",
        token,
        {
            "select": "agency_id,role,status",
            "user_id": f"eq.{user_id}",
            "status": "eq.active",
        },
    )

    agencies_result = _supabase_get(
        "/rest/v1/agencies",
        token,
        {
            "select": "id,name,status",
            "status": "eq.active",
        },
    )

    members, agencies = await asyncio.gather(members_result, agencies_result, return_exceptions=True)
    for result in (members, agencies):
        if isinstance(result, BaseException):
            raise result

    if not isinstance(members, list) or not isinstance(agencies, list):
        raise HTTPException(
            503, "Unexpected agency service response"
        )

    visible = {
        str(a.get("id")): a
        for a in agencies
        if isinstance(a, dict)
        and a.get("status") == "active"
    }

    authorized = []

    for member in members:
        if (
            not isinstance(member, dict)
            or member.get("status") != "active"
        ):
            continue

        agency_id = str(member.get("agency_id", ""))
        role = member.get("role")

        if agency_id in visible and role in ROLES:
            authorized.append({
                "id": agency_id,
                "name": visible[agency_id].get("name", ""),
                "role": role,
            })

    if not authorized:
        raise HTTPException(
            403, "No active agency membership"
        )

    return {
        "user_id": user_id,
        "email": user.get("email"),
        "agencies": authorized,
    }


async def authorized_agency(
    request: Request,
    allowed_roles: set[str],
) -> dict:

    context = await authenticated_context(request)

    agency_id = request.headers.get("x-agency-id", "")

    try:
        agency_id = str(UUID(agency_id))
    except (TypeError, ValueError):
        raise HTTPException(
            400, "Choose a valid agency"
        ) from None

    for agency in context["agencies"]:
        if agency["id"] == agency_id:

            if agency["role"] not in allowed_roles:
                raise HTTPException(
                    403, "Role not permitted"
                )

            return {
                "user_id": context["user_id"],
                "agency": agency,
            }

    raise HTTPException(
        403, "Agency access denied"
    )
