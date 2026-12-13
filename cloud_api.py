
"""Dispatchly TMS — Authenticated cloud operations.

Task 6C.1:
Read-only agency-scoped APIs using Supabase Auth and RLS.

Never use a service-role key for these requests.
"""

from __future__ import annotations

import asyncio
import os
import logging
from uuid import UUID

from typing import Annotated, Literal

from fastapi import APIRouter, HTTPException, Query, Request

import auth_client


router = APIRouter(
    prefix="/api/cloud",
    tags=["Cloud Operations"],
)
logger = logging.getLogger("uvicorn.error.dispatchly.cloud_operations")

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


Limit = Annotated[int, Query(ge=1, le=100)]
Offset = Annotated[int, Query(ge=0, le=2147483547)]
STOP_COLUMNS = (
    "id,sequence_no,stop_type,facility,location,address,"
    "scheduled_date,scheduled_time,instructions,status,pod_status"
)


async def read_scope(request: Request, roles: set[str]) -> tuple[str, str]:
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

    # Reuse the caller's verified access token.
    # The Supabase database applies this user's RLS.
    token = request.headers["authorization"].split(
        " ", 1
    )[1].strip()
    return context["agency"]["id"], token


async def read_rows(
    scope: tuple[str, str], table: str, columns: str, order: str, limit: int, offset: int,
):
    agency_id, token = scope
    params = {
        "select": columns,
        "agency_id": f"eq.{agency_id}",
        "order": order,
        "limit": str(limit),
    }
    if offset:
        params["offset"] = str(offset)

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


async def cloud_read(
    request: Request, table: str, columns: str, roles: set[str], order: str,
    limit: int = 100, offset: int = 0,
):
    return await read_rows(await read_scope(request, roles), table, columns, order, limit, offset)


async def read_shipment_stops(scope: tuple[str, str], loads: list[dict]) -> list[dict]:
    if not loads:
        return []
    try:
        routes = {str(UUID(load["id"])): [] for load in loads}
    except (KeyError, TypeError, ValueError, AttributeError):
        raise HTTPException(503, {"code": "shipment_records_unavailable"}) from None
    carriers = {load["id"]: load.get("carrier_id") for load in loads}
    agency_id, token = scope
    params = {
        "select": f"load_id,carrier_id,{STOP_COLUMNS}",
        "agency_id": f"eq.{agency_id}",
        "load_id": f"in.({','.join(routes)})",
        "order": "load_id.asc,sequence_no.asc,id.asc",
        "limit": "500",
    }
    offset = 0
    for _ in range(32):
        params["offset"] = str(offset)
        rows = await auth_client._supabase_get("/rest/v1/load_stops", token, params)
        if not isinstance(rows, list) or offset + len(rows) > 50 * len(routes):
            raise HTTPException(503, {"code": "shipment_stops_unavailable"})
        if not rows:
            break
        for row in rows:
            if not isinstance(row, dict) or row.get("load_id") not in routes:
                raise HTTPException(503, {"code": "shipment_stops_unavailable"})
            load_id = row["load_id"]
            if not carriers.get(load_id) or row.get("carrier_id") != carriers[load_id]:
                raise HTTPException(503, {"code": "shipment_stops_unavailable"})
            routes[load_id].append({key: value for key, value in row.items() if key not in {"load_id", "carrier_id"}})
        offset += len(rows)
    else:
        raise HTTPException(503, {"code": "shipment_stops_unavailable"})
    result = []
    for load in loads:
        stops = routes[load["id"]]
        complete = (
            len(stops) >= 2
            and stops[0].get("stop_type") == "pickup"
            and stops[-1].get("stop_type") == "delivery"
            and [stop.get("sequence_no") for stop in stops] == list(range(1, len(stops) + 1))
        )
        result.append({**load, "stops": stops, "multi_stop_available": complete})
    return result


@router.get("/carriers")
async def cloud_carriers(request: Request, limit: Limit = 100, offset: Offset = 0):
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
        order="created_at.desc,carrier_id.desc",
        limit=limit, offset=offset,
    )


@router.get("/brokers")
async def cloud_brokers(request: Request, limit: Limit = 100, offset: Offset = 0):
    return await cloud_read(
        request,
        table="brokers",
        columns="id,name,mc,email,phone",
        roles=OPERATIONS_ROLES,
        order="name.asc,id.asc",
        limit=limit, offset=offset,
    )


@router.get("/loads")
async def cloud_loads(request: Request, limit: Limit = 100, offset: Offset = 0,
                      view: Literal["full", "dashboard"] = "full"):
    scope = await read_scope(request, OPERATIONS_ROLES)
    order = "created_at.desc,id.desc"
    if view == "dashboard":
        return await read_rows(
            scope, "loads", "id,load_number,origin,destination,pickup_date,delivery_date,gross_cents,status",
            order, limit, offset,
        )

    base_columns = (
        "id,load_number,carrier_id,broker_id,truck_id,driver_id,origin,destination,"
        "pickup_date,delivery_date,gross_cents,status,pod_status,created_at"
    )
    stop_columns = f"stops:load_stops!load_stops_load_fk({STOP_COLUMNS})"
    request_id = getattr(request.state, "request_id", "-")
    try:
        records = await read_rows(scope, "loads", f"{base_columns},{stop_columns}", order, limit, offset)
    except HTTPException as error:
        if error.status_code not in {403, 503}:
            raise
        detail = error.detail if isinstance(error.detail, dict) else {}
        logger.warning(
            "request_id=%s shipment stop projection unavailable status=%d code=%s",
            request_id, error.status_code, detail.get("upstream_code", "unknown"),
        )
        try:
            records = await read_rows(scope, "loads", base_columns, order, limit, offset)
        except HTTPException as base_error:
            logger.warning("request_id=%s base shipment query unavailable status=%d", request_id, base_error.status_code)
            if base_error.status_code == 503:
                raise HTTPException(503, {"code": "shipment_records_unavailable"}) from None
            raise
        if any(not isinstance(record, dict) for record in records):
            raise HTTPException(503, {"code": "shipment_records_unavailable"})
        try:
            async with asyncio.timeout(8):
                return await read_shipment_stops(scope, records)
        except TimeoutError:
            logger.warning("request_id=%s direct shipment stop query timed out", request_id)
        except HTTPException as stop_error:
            if stop_error.status_code not in {403, 503}:
                raise
            stop_detail = stop_error.detail if isinstance(stop_error.detail, dict) else {}
            logger.warning(
                "request_id=%s direct shipment stop query unavailable status=%d code=%s",
                request_id, stop_error.status_code, stop_detail.get("upstream_code", "unknown"),
            )
        return [{**record, "stops": [], "multi_stop_available": False} for record in records]

    if any(not isinstance(record, dict) for record in records):
        raise HTTPException(503, {"code": "shipment_records_unavailable"})
    return [{**record, "multi_stop_available": True} for record in records]


@router.get("/invoices")
async def cloud_invoices(request: Request, limit: Limit = 100, offset: Offset = 0):
    return await cloud_read(
        request,
        table="invoices",
        columns=(
            "id,invoice_number,carrier_id,"
            "period_start,period_end,"
            "total_gross_cents,fee_cents,status,issued_date,recorded_payment_cents"
        ),
        roles=FINANCE_ROLES,
        order="created_at.desc,id.desc",
        limit=limit, offset=offset,
    )
