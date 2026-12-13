"""B5 read-only invoice details; use end-user JWT and RLS."""
from datetime import date, timedelta
import os
import re
from uuid import UUID

import httpx
from supabase_http import supabase_client
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
import auth_client

router = APIRouter(prefix="/api/cloud", tags=["Cloud Invoice Details"])
FINANCE_ROLES = {"owner", "manager", "accountant"}
NO_CACHE = {"Cache-Control": "no-store, private", "X-Content-Type-Options": "nosniff"}
MAX_LINES = 1000


def invalid():
    return HTTPException(503, "Saved invoice data failed integrity checks")


def money(value):
    if type(value) is not int or not 0 <= value <= 9223372036854775807:
        raise ValueError("Invalid saved amount")
    return value


async def read_invoice(request: Request, invoice_id: UUID) -> dict:
    if os.getenv("DISPATCHLY_AUTH_MODE", "local").strip().lower() != "supabase":
        raise HTTPException(404, "Cloud invoice details unavailable")
    ctx = await auth_client.authorized_agency(request, FINANCE_ROLES)
    agency = str(UUID(str(ctx["agency"]["id"])))
    scheme, _, token = request.headers.get("authorization", "").partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Valid session required")
    url, key = auth_client.supabase_settings()
    headers = {"apikey": key, "Authorization": f"Bearer {token.strip()}",
               "Accept": "application/json", "Cache-Control": "no-store", "Prefer": "count=exact"}
    iid = str(invoice_id)

    async with supabase_client(20) as client:
        async def rows(table, params):
            try:
                response = await client.get(f"{url.rstrip('/')}/rest/v1/{table}",
                                            headers=headers, params=params)
            except httpx.RequestError:
                raise HTTPException(503, "Invoice database unavailable") from None
            if response.status_code == 401:
                raise HTTPException(401, "Session expired")
            if response.status_code == 403:
                raise HTTPException(403, "Invoice access denied")
            if response.status_code not in (200, 206):
                raise HTTPException(503, "Invoice data unavailable")
            try:
                data = response.json()
                count = response.headers.get("content-range", "").rsplit("/", 1)[-1]
                if (not isinstance(data, list) or not all(isinstance(x, dict) for x in data)
                        or not count.isdecimal() or int(count) != len(data)):
                    raise ValueError("Incomplete response")
            except (ValueError, TypeError):
                raise HTTPException(503, "Invoice data incomplete; cannot generate PDF") from None
            return data

        invoices = await rows("invoices", {
            "select": "id,agency_id,carrier_id,invoice_number,status,period_start,period_end,fee_type,fee_bps,weekly_fee_cents,total_gross_cents,fee_cents,issued_date,recorded_payment_cents",
            "id": f"eq.{iid}", "agency_id": f"eq.{agency}", "limit": "2"})
        if not invoices:
            raise HTTPException(404, "Invoice not found")
        if len(invoices) != 1:
            raise invalid()
        inv = invoices[0]
        try:
            if inv["id"] != iid or inv["agency_id"] != agency:
                raise ValueError("Identity mismatch")
            carrier = str(UUID(inv["carrier_id"]))
        except (KeyError, TypeError, ValueError, AttributeError):
            raise invalid() from None
        if inv.get("status") not in ("draft", "issued", "paid", "void"):
            raise HTTPException(409, "Unsupported invoice status")
        if inv.get("status") != "draft" and not inv.get("invoice_number"):
            raise HTTPException(409, "No official invoice number; historical or cancelled draft export unavailable")

        lines = await rows("invoice_lines", {
            "select": "id,agency_id,carrier_id,invoice_id,load_id,line_type,description,gross_cents,fee_bps,fee_cents,voided_at",
            "invoice_id": f"eq.{iid}", "agency_id": f"eq.{agency}",
            "carrier_id": f"eq.{carrier}", "order": "id.asc", "limit": str(MAX_LINES + 1)})
        links = await rows("agency_carriers", {
            "select": "carrier_id,carrier:carriers(id,legal_name)",
            "agency_id": f"eq.{agency}", "carrier_id": f"eq.{carrier}", "limit": "2"})

    try:
        if len(links) != 1:
            raise ValueError("Missing carrier")
        link = links[0]
        if link["carrier_id"] != carrier or link["carrier"]["id"] != carrier:
            raise ValueError("Carrier mismatch")
        name = link["carrier"]["legal_name"]
    except (KeyError, TypeError, ValueError, AttributeError):
        raise invalid() from None
    return validate_invoice_snapshot(inv, lines, agency, carrier, iid, ctx["agency"].get("name"), name)


def validate_invoice_snapshot(inv, lines, agency, carrier, iid, agency_name, name):
    """Apply the same saved-snapshot checks before staff or a carrier can render a PDF."""
    try:
        if not isinstance(inv, dict) or not isinstance(lines, list) or not 1 <= len(lines) <= MAX_LINES:
            raise ValueError("Missing or oversized invoice data")
        if inv["id"] != iid or inv["agency_id"] != agency or inv["carrier_id"] != carrier:
            raise ValueError("Invoice identity mismatch")
        status = inv["status"]
        if status not in ("draft", "issued", "paid", "void"):
            raise ValueError("Unsupported invoice status")
        if status == "draft":
            if inv["invoice_number"] is not None:
                raise ValueError("Unexpected issued number")
        elif (not isinstance(inv["invoice_number"], str) or not inv["invoice_number"].strip()
              or len(inv["invoice_number"]) > 120):
            raise ValueError("Invalid invoice number")
        if status != "draft":
            date.fromisoformat(inv["issued_date"])
        paid = inv.get("recorded_payment_cents")
        if paid is not None and (money(paid) > money(inv["fee_cents"]) or (status == "paid" and paid != inv["fee_cents"])):
            raise ValueError("Invalid payment balance")
        if date.fromisoformat(inv["period_end"]) != date.fromisoformat(inv["period_start"]) + timedelta(days=6):
            raise ValueError("Invalid week")
        if not isinstance(name, str) or not name.strip() or len(name) > 500:
            raise ValueError("Invalid carrier name")
        gross, fee = money(inv["total_gross_cents"]), money(inv["fee_cents"])
        bps, weekly = money(inv["fee_bps"]), money(inv["weekly_fee_cents"])
        kind = inv["fee_type"]
        if kind not in ("percentage", "flat") or bps > 10000:
            raise ValueError("Invalid rate")
        seen_ids, seen_loads = set(), set()
        for line in lines:
            lid = str(UUID(line["id"]))
            if (lid in seen_ids or line["agency_id"] != agency or line["carrier_id"] != carrier
                    or line["invoice_id"] != iid or (line["voided_at"] is not None) != (status == "void")):
                raise ValueError("Line identity mismatch")
            seen_ids.add(lid)
            g, f, b = money(line["gross_cents"]), money(line["fee_cents"]), money(line["fee_bps"])
            if not isinstance(line["description"], str) or len(line["description"]) > 1000:
                raise ValueError("Invalid description")
            if kind == "percentage":
                load = str(UUID(line["load_id"]))
                if (load in seen_loads or line["line_type"] != "load_fee" or b != bps
                        or f != (g * bps + 5000) // 10000):
                    raise ValueError("Invalid load fee")
                seen_loads.add(load)
            elif (len(lines) != 1 or line["line_type"] != "weekly_flat" or line["load_id"] is not None
                  or g != 0 or b != 0 or f != weekly):
                raise ValueError("Invalid flat fee")
        if sum(x["gross_cents"] for x in lines) != gross or sum(x["fee_cents"] for x in lines) != fee:
            raise ValueError("Totals mismatch")
        if (kind == "flat" and (bps != 0 or gross != 0 or fee != weekly)) or (kind == "percentage" and weekly != 0):
            raise ValueError("Pricing mismatch")
    except (KeyError, TypeError, ValueError, AttributeError, ArithmeticError):
        raise invalid() from None

    if not isinstance(agency_name, str) or not agency_name.strip():
        agency_name = f"Agency {agency}"
    return {"invoice": inv, "lines": lines, "agency_name": agency_name[:500], "carrier_name": name, "currency": "USD"}


@router.get("/invoices/{invoice_id}")
async def invoice_details(invoice_id: UUID, request: Request):
    return JSONResponse(await read_invoice(request, invoice_id), headers=NO_CACHE)

# Compatibility for older callers.
read_draft = read_invoice
