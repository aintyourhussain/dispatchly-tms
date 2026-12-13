"""Carrier app read APIs backed by the same saved records as the TMS."""

from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import JSONResponse, Response
from starlette.concurrency import run_in_threadpool

import cloud_carrier_app_auth as auth
from cloud_invoice_lifecycle import check_balance
from cloud_invoice_pdf import render_pdf
from cloud_invoice_read import NO_CACHE, validate_invoice_snapshot


router = APIRouter(prefix="/api/carrier/v1", tags=["Carrier App"])
Limit = Annotated[int, Query(ge=1, le=100)]
Offset = Annotated[int, Query(ge=0, le=2147483547)]
LoadStatus = Literal["booked", "dispatched", "picked_up", "in_transit", "delivered", "cancelled"]
FleetStatus = Literal["active", "inactive"]
InvoiceStatus = Literal["issued", "paid", "void"]


def invalid_response():
    return HTTPException(503, "Carrier data unavailable")


async def read(request: Request, operation: str, **params) -> tuple[str, str, dict]:
    # Each read RPC calls require_carrier_app_access with the same JWT and
    # selected IDs in the transaction that returns the records.
    headers = await auth.carrier_headers(request)
    agency, carrier = auth.workspace_ids(request)
    result = await auth.mobile_rpc(
        headers,
        f"dispatchly_carrier_app_{operation}",
        {"p_agency_id": agency, "p_carrier_id": carrier, **params},
    )
    if not isinstance(result, dict):
        raise invalid_response()
    return agency, carrier, result


def check_record(record, agency: str, carrier: str, **identity):
    expected = {"agency_id": agency, "carrier_id": carrier, **identity}
    if not isinstance(record, dict) or any(record.get(key) != value for key, value in expected.items()):
        raise invalid_response()


def page(result, agency: str, carrier: str, limit: int, offset: int, **identity) -> dict:
    items = result.get("items")
    next_offset = result.get("next_offset")
    if not isinstance(items, list) or len(items) > limit or (
        next_offset is not None and
        (type(next_offset) is not int or next_offset != offset + limit or len(items) != limit)
    ):
        raise invalid_response()
    for item in items:
        check_record(item, agency, carrier, **identity)
    return {"items": items, "next_offset": next_offset}


def check_official_invoice(invoice):
    try:
        check_balance(invoice)
        number = invoice["invoice_number"]
        if invoice["status"] not in ("issued", "paid", "void") or not isinstance(number, str) or not number.strip():
            raise ValueError("Missing official number")
    except (KeyError, TypeError, ValueError):
        raise invalid_response() from None


async def list_records(request, collection, limit, offset, status, *, truck_id=None, driver_id=None):
    agency, carrier, result = await read(
        request, "list", p_collection=collection, p_limit=limit, p_offset=offset, p_status=status,
        p_truck_id=str(truck_id) if truck_id else None, p_driver_id=str(driver_id) if driver_id else None,
    )
    data = page(result, agency, carrier, limit, offset)
    if collection == "invoices":
        for item in data["items"]:
            check_official_invoice(item)
    return JSONResponse(data, headers=NO_CACHE)


@router.get("/dashboard")
async def dashboard(request: Request):
    _, _, result = await read(request, "dashboard")
    return JSONResponse(result, headers=NO_CACHE)


@router.get("/loads")
async def loads(
    request: Request, limit: Limit = 50, offset: Offset = 0, status: LoadStatus | None = None,
    truck_id: UUID | None = None, driver_id: UUID | None = None,
):
    return await list_records(request, "loads", limit, offset, status, truck_id=truck_id, driver_id=driver_id)


@router.get("/loads/{load_id}")
async def load_details(load_id: UUID, request: Request):
    agency, carrier, result = await read(request, "load", p_load_id=str(load_id))
    check_record(result, agency, carrier, id=str(load_id))
    return JSONResponse(result, headers=NO_CACHE)


@router.get("/fleet")
async def fleet(request: Request, limit: Limit = 50, offset: Offset = 0, status: FleetStatus | None = None):
    return await list_records(request, "fleet", limit, offset, status)


@router.get("/drivers")
async def drivers(request: Request, limit: Limit = 50, offset: Offset = 0, status: FleetStatus | None = None):
    return await list_records(request, "drivers", limit, offset, status)


@router.get("/invoices")
async def invoices(request: Request, limit: Limit = 50, offset: Offset = 0, status: InvoiceStatus | None = None):
    return await list_records(request, "invoices", limit, offset, status)


async def read_invoice(request: Request, invoice_id: UUID) -> dict:
    iid = str(invoice_id)
    agency, carrier, result = await read(request, "invoice", p_invoice_id=iid)
    invoice = result.get("invoice")
    check_record(invoice, agency, carrier, id=iid)
    check_official_invoice(invoice)
    return validate_invoice_snapshot(
        invoice, result.get("lines"), agency, carrier, iid, result.get("agency_name"), result.get("carrier_name"),
    )


@router.get("/invoices/{invoice_id}")
async def invoice_details(invoice_id: UUID, request: Request):
    return JSONResponse(await read_invoice(request, invoice_id), headers=NO_CACHE)


@router.get("/invoices/{invoice_id}/pdf")
async def invoice_pdf(invoice_id: UUID, request: Request):
    snapshot = await read_invoice(request, invoice_id)
    try:
        pdf = await run_in_threadpool(render_pdf, snapshot)
    except Exception:
        raise HTTPException(503, "Invoice PDF generation failed") from None
    return Response(pdf, media_type="application/pdf", headers={
        **NO_CACHE, "Content-Disposition": f'attachment; filename="invoice-{invoice_id}.pdf"',
    })


@router.get("/invoices/{invoice_id}/payments")
async def payments(invoice_id: UUID, request: Request, limit: Limit = 50, offset: Offset = 0):
    iid = str(invoice_id)
    agency, carrier, result = await read(request, "payments", p_invoice_id=iid, p_limit=limit, p_offset=offset)
    return JSONResponse(page(result, agency, carrier, limit, offset, invoice_id=iid), headers=NO_CACHE)


async def read_activity(request, load_id, limit, offset):
    agency, carrier, result = await read(
        request, "activity", p_load_id=str(load_id) if load_id else None, p_limit=limit, p_offset=offset,
    )
    identity = {"load_id": str(load_id)} if load_id is not None else {}
    return JSONResponse(page(result, agency, carrier, limit, offset, **identity), headers=NO_CACHE)


@router.get("/activity")
async def activity(request: Request, limit: Limit = 50, offset: Offset = 0):
    return await read_activity(request, None, limit, offset)


@router.get("/loads/{load_id}/activity")
async def load_activity(load_id: UUID, request: Request, limit: Limit = 50, offset: Offset = 0):
    return await read_activity(request, load_id, limit, offset)
