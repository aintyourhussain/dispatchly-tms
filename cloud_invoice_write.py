"""Dispatchly TMS — B2.3 secure cloud draft invoice creation.

Requires migration 20261124000100_cloud_draft_invoice_rpc.sql.
Does not affect the existing SQLite invoice endpoints.
"""

from __future__ import annotations

import os
from datetime import date, timedelta
from uuid import UUID

import httpx
from supabase_http import supabase_client
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel

import auth_client


router = APIRouter(prefix="/api/cloud", tags=["Cloud Invoice Management"])

# Draft creation only. Issuance and payment permissions are separate B4/B6 work.
DRAFT_ROLES = {"owner", "manager", "accountant"}


class DraftInvoiceRequest(BaseModel):
    carrier_id: UUID
    period_start: date
    period_end: date

    class Config:
        extra = "forbid"


@router.post("/invoices", status_code=201)
async def create_cloud_draft_invoice(body: DraftInvoiceRequest, request: Request):
    if os.getenv("DISPATCHLY_AUTH_MODE", "local").strip().lower() != "supabase":
        raise HTTPException(404, "Cloud invoice creation unavailable")

    if body.period_end != body.period_start + timedelta(days=6):
        raise HTTPException(422, "Weekly invoices require exactly seven consecutive dates")

    # Verifies JWT and agency membership. Never accept the agency from JSON.
    context = await auth_client.authorized_agency(request, DRAFT_ROLES)
    agency_id = str(UUID(str(context["agency"]["id"])))

    authorization = request.headers.get("authorization", "")
    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Valid session required")

    url, publishable_key = auth_client.supabase_settings()
    payload = {
        "p_agency_id": agency_id,
        "p_carrier_id": str(body.carrier_id),
        "p_period_start": body.period_start.isoformat(),
        "p_period_end": body.period_end.isoformat(),
    }

    try:
        async with supabase_client(25) as client:
            result = await client.post(
                f"{url.rstrip('/')}/rest/v1/rpc/dispatchly_create_draft_invoice",
                headers={
                    "apikey": publishable_key,
                    "Authorization": f"Bearer {token.strip()}",
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                },
                json=payload,
            )
    except httpx.RequestError:
        # Unknown outcome: the database may have committed before the timeout.
        # A retry is safely rejected if the same period has an active invoice.
        raise HTTPException(
            503,
            "Invoice creation result uncertain; refresh invoice list before retrying",
        ) from None

    if result.status_code != 200:
        try:
            error_data = result.json()
        except ValueError:
            error_data = {}
        if not isinstance(error_data, dict):
            error_data = {}
        code = error_data.get("code")
        message = error_data.get("message", "")

        if result.status_code == 401:
            raise HTTPException(401, "Session expired")
        if code == "42501" or result.status_code == 403:
            raise HTTPException(403, "Invoice creation not authorized")
        if code == "P0002":
            raise HTTPException(404, "Agency carrier not found")
        if code == "22023":
            raise HTTPException(422, "Invalid invoice billing period or type")
        if code in {"P0001", "23505"} or result.status_code == 409:
            allowed_messages = {
                "Carrier is inactive",
                "An active invoice already overlaps this billing period",
                "An eligible load is already present on an active invoice",
                "No delivered loads with trusted verified PODs in this billing period",
            }
            detail = message if message in allowed_messages else "Invoice conflicts with current billing rules"
            raise HTTPException(409, detail)
        raise HTTPException(503, "Invoice database operation failed")

    try:
        record = result.json()
        if not isinstance(record, dict):
            raise ValueError("RPC did not return an object")
        if (
            record.get("status") != "draft"
            or str(UUID(str(record["agency_id"]))) != agency_id
            or str(UUID(str(record["carrier_id"]))) != str(body.carrier_id)
        ):
            raise ValueError("Invoice RPC returned unexpected identity")
        # Validate response fields that the frontend will rely on.
        invoice_id = str(UUID(str(record["id"])))
        if record.get("period_start") != body.period_start.isoformat():
            raise ValueError("Unexpected start date")
        if record.get("period_end") != body.period_end.isoformat():
            raise ValueError("Unexpected end date")
        if record.get("fee_type") not in ("percentage", "flat"):
            raise ValueError("Unexpected pricing type")
        if type(record.get("fee_cents")) is not int or record["fee_cents"] < 0:
            raise ValueError("Invalid invoice fee")
    except (ValueError, TypeError, KeyError):
        raise HTTPException(
            503, "Invoice may have been created; refresh invoice list before retrying"
        ) from None

    return {
        "id": invoice_id,
        "status": "draft",
        "agency_id": agency_id,
        "carrier_id": str(body.carrier_id),
        "period_start": body.period_start.isoformat(),
        "period_end": body.period_end.isoformat(),
        "fee_type": record["fee_type"],
        "total_gross_cents": record["total_gross_cents"],
        "fee_cents": record["fee_cents"],
        "line_count": record["line_count"],
    }
