"""Dispatchly TMS B3 — read-only, agency-scoped cloud invoice preview."""

from __future__ import annotations

import os
from datetime import date, timedelta
from decimal import Decimal, ROUND_HALF_UP
from uuid import UUID

import httpx
from supabase_http import supabase_client
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse

import auth_client

router = APIRouter(prefix="/api/cloud", tags=["Cloud Invoice Management"])
PREVIEW_ROLES = {"owner", "manager", "accountant"}
RPC_NAME = "dispatchly_preview_draft_invoice"


def _nonnegative_integer(value: object) -> bool:
    return type(value) is int and 0 <= value <= 9_223_372_036_854_775_807


def _checked_preview(data: object, agency: str, carrier: UUID,
                     start: date, end: date) -> dict:
    """Fail closed if PostgREST returns incomplete/inconsistent billing data."""
    try:
        if not isinstance(data, dict):
            raise ValueError("Unexpected response type")
        if data.get("preview_only") is not True or type(data.get("can_create")) is not bool:
            raise ValueError("Not a preview")
        if str(UUID(str(data["agency_id"]))) != agency:
            raise ValueError("Wrong agency")
        if str(UUID(str(data["carrier_id"]))) != str(carrier):
            raise ValueError("Wrong carrier")
        if data.get("period_start") != start.isoformat() or data.get("period_end") != end.isoformat():
            raise ValueError("Wrong period")
        if data.get("currency") != "USD":
            raise ValueError("Unsupported currency")
        kind = data.get("fee_type")
        if kind not in {"percentage", "flat"}:
            raise ValueError("Unknown fee type")
        bps, weekly = data.get("fee_bps"), data.get("weekly_fee_cents")
        if not _nonnegative_integer(bps) or bps > 2500 or not _nonnegative_integer(weekly):
            raise ValueError("Invalid carrier pricing")
        if not all(_nonnegative_integer(data.get(k)) for k in
                   ("fee_cents", "total_gross_cents", "line_count")):
            raise ValueError("Invalid amounts or line count")
        lines = data.get("lines")
        excluded = data.get("excluded_loads")
        blocked = data.get("blocked_loads")
        if not isinstance(lines, list) or not isinstance(excluded, list) or not isinstance(blocked, list):
            raise ValueError("Missing line collections")
        if len(lines) != data["line_count"]:
            raise ValueError("Wrong line count")
        if any(not isinstance(x, dict) for x in lines + excluded + blocked):
            raise ValueError("Invalid line collection")
        if any(x.get("reason") != "requires_delivered_verified_attested_pod" for x in excluded):
            raise ValueError("Invalid exclusion reason")
        if any(x.get("reason") != "load_already_invoiced" for x in blocked):
            raise ValueError("Invalid blocked-load reason")
        for x in excluded + blocked:
            UUID(str(x["load_id"]))

        total_gross = 0
        total_fees = 0
        if kind == "flat":
            if bps != 0 or len(lines) != 1 or lines[0].get("line_type") != "weekly_flat":
                raise ValueError("Invalid flat line")
            line = lines[0]
            if (line.get("load_id") is not None or line.get("gross_cents") != 0
                    or line.get("fee_bps") != 0 or line.get("fee_cents") != weekly):
                raise ValueError("Invalid weekly flat charge")
            if excluded or blocked:
                raise ValueError("Flat billing cannot include per-load diagnostics")
            total_fees = weekly
        else:
            if weekly != 0:
                raise ValueError("Percentage quote has weekly fee")
            seen: set[str] = set()
            for line in lines:
                load_id = str(UUID(str(line["load_id"])))
                if load_id in seen or line.get("line_type") != "load_fee":
                    raise ValueError("Duplicate/invalid load line")
                seen.add(load_id)
                gross = line.get("gross_cents")
                fee = line.get("fee_cents")
                if not _nonnegative_integer(gross) or not _nonnegative_integer(fee):
                    raise ValueError("Invalid line amount")
                if line.get("fee_bps") != bps:
                    raise ValueError("Mismatched line rate")
                expected = int((Decimal(gross) * Decimal(bps) / Decimal(10000))
                               .quantize(Decimal("1"), rounding=ROUND_HALF_UP))
                if fee != expected:
                    raise ValueError("Incorrect line rounding")
                total_gross += gross
                total_fees += fee
        if data["total_gross_cents"] != total_gross or data["fee_cents"] != total_fees:
            raise ValueError("Invoice totals inconsistent with lines")

        block_reason = data.get("block_reason")
        allowed_reasons = {None, "period_overlaps_existing_invoice",
                           "load_already_invoiced", "no_eligible_loads"}
        if block_reason not in allowed_reasons:
            raise ValueError("Invalid block reason")
        if data["can_create"] != (block_reason is None):
            raise ValueError("Invalid create status")
        if kind == "percentage" and not lines and block_reason not in {
                "no_eligible_loads", "period_overlaps_existing_invoice"}:
            raise ValueError("Cannot create zero-line percentage invoice")
        overlap = data.get("overlapping_invoice_id")
        if overlap is not None:
            UUID(str(overlap))
        if block_reason == "period_overlaps_existing_invoice" and overlap is None:
            raise ValueError("Missing overlapping invoice")
        if block_reason != "period_overlaps_existing_invoice" and overlap is not None:
            raise ValueError("Unexpected overlapping invoice")
        if block_reason == "load_already_invoiced" and not blocked:
            raise ValueError("Missing billed load")
    except (KeyError, TypeError, ValueError, ArithmeticError, OverflowError):
        raise HTTPException(503, "Invoice preview response failed integrity checks") from None
    return data


@router.get("/billing/preview")
async def preview_cloud_invoice(request: Request, carrier_id: UUID,
                                period_start: date, period_end: date):
    if os.getenv("DISPATCHLY_AUTH_MODE", "local").strip().lower() != "supabase":
        raise HTTPException(404, "Cloud invoice preview unavailable")

    if set(request.query_params.keys()) - {"carrier_id", "period_start", "period_end"}:
        raise HTTPException(422, "Unsupported billing preview query fields")

    try:
        correct_period = (period_end == period_start + timedelta(days=6))
    except OverflowError:
        correct_period = False
    if not correct_period:
        raise HTTPException(422, "Weekly invoices require exactly seven consecutive dates")

    context = await auth_client.authorized_agency(request, PREVIEW_ROLES)
    agency_id = str(UUID(str(context["agency"]["id"])))

    header = request.headers.get("authorization", "")
    scheme, _, token = header.partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Valid session required")

    url, key = auth_client.supabase_settings()
    payload = {
        "p_agency_id": agency_id,
        "p_carrier_id": str(carrier_id),
        "p_period_start": period_start.isoformat(),
        "p_period_end": period_end.isoformat(),
    }

    try:
        async with supabase_client(20) as client:
            result = await client.post(
                f"{url.rstrip('/')}/rest/v1/rpc/{RPC_NAME}",
                headers={
                    "apikey": key,
                    "Authorization": f"Bearer {token.strip()}",
                    "Accept": "application/json",
                    "Content-Type": "application/json",
                    "Cache-Control": "no-store",
                },
                json=payload,
            )
    except httpx.RequestError:
        raise HTTPException(503, "Invoice preview database unavailable") from None

    if result.status_code != 200:
        try:
            err = result.json()
        except ValueError:
            err = {}
        if not isinstance(err, dict):
            err = {}
        code, message = err.get("code"), err.get("message")
        if result.status_code == 401:
            raise HTTPException(401, "Session expired")
        if code == "42501" or result.status_code == 403:
            raise HTTPException(403, "Invoice preview not authorized")
        if code == "P0002":
            raise HTTPException(404, "Agency carrier not found")
        if code == "22023":
            raise HTTPException(422, "Invalid billing period or type")
        if code == "P0001" and message == "Carrier is inactive":
            raise HTTPException(409, "Carrier is inactive")
        raise HTTPException(503, "Invoice preview operation failed")

    try:
        raw_data = result.json()
    except ValueError:
        raise HTTPException(503, "Invoice preview response failed integrity checks") from None
    data = _checked_preview(raw_data, agency_id, carrier_id, period_start, period_end)
    return JSONResponse(
        content=data,
        headers={"Cache-Control": "no-store", "Pragma": "no-cache",
                 "X-Content-Type-Options": "nosniff"},
    )
