
"""Dispatchly TMS — Authenticated cloud operations.

Task 6C.1:
Read-only agency-scoped APIs using Supabase Auth and RLS.

Never use a service-role key for these requests.
"""

from __future__ import annotations

import os

from fastapi import APIRouter, HTTPException, Request

import auth_client


router = APIRouter(
    prefix="/api/cloud",
    tags=["Cloud Operations"],
)

OPERATIONS_ROLES = {
    "owner",
    "manager",
    "dispatcher",
    "accountant",
}

FINANCE_ROLES = {
    "owner",
    "manager",
    "accountant",
}


async def cloud_read(
    request: Request,
    table: str,
    columns: str,
    roles: set[str],
    order: str,
):
    """Authorize user and return agency-scoped rows."""

    if os.getenv(
        "DISPATCHLY_AUTH_MODE", "local"
    ).lower() != "supabase":
        raise HTTPException(
            404, "Cloud operations are not enabled"
        )

    # Verifies token, membership, agency and role.
    context = await auth_client.authorized_agency(
        request,
        roles,
    )

    agency_id = context["agency"]["id"]

    # Reuse the caller's verified access token.
    # The Supabase database applies this user's RLS.
    token = request.headers["authorization"].split(
        " ", 1
    )[1].strip()

    params = {
        "select": columns,
        "agency_id": f"eq.{agency_id}",
        "order": order,
        "limit": "100",
    }

    records = await auth_client._supabase_get(
        f"/rest/v1/{table}",
        token,
        params,
    )

    if not isinstance(records, list):
        raise HTTPException(
            503, "Unexpected Supabase response"
        )

    return records


@router.get("/carriers")
async def cloud_carriers(request: Request):
    return await cloud_read(
        request,
        table="agency_carriers",
        columns=(
    "carrier_id,status,"
    "fee_type,fee_bps,weekly_fee_cents,"
    "carrier:carriers("
    "id,legal_name,usdot,mc)"
    ),
        roles=OPERATIONS_ROLES,
        order="created_at.desc",
    )


@router.get("/brokers")
async def cloud_brokers(request: Request):
    return await cloud_read(
        request,
        table="brokers",
        columns="id,name,mc,email,phone",
        roles=OPERATIONS_ROLES,
        order="name.asc",
    )


@router.get("/loads")
async def cloud_loads(request: Request):
    return await cloud_read(
        request,
        table="loads",
        columns=(
            "id,load_number,carrier_id,broker_id,truck_id,driver_id,"
            "origin,destination,pickup_date,"
            "delivery_date,gross_cents,"
            "status,pod_status,created_at"
        ),
        roles=OPERATIONS_ROLES,
        order="created_at.desc",
    )


@router.get("/invoices")
async def cloud_invoices(request: Request):
    return await cloud_read(
        request,
        table="invoices",
        columns=(
            "id,invoice_number,carrier_id,"
            "period_start,period_end,"
            "total_gross_cents,fee_cents,status,issued_date,recorded_payment_cents"
        ),
        roles=FINANCE_ROLES,
        order="created_at.desc",
    )
