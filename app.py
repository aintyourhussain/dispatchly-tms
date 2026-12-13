"""Dispatchly TMS API with Supabase cloud mode and a local SQLite demo."""
from __future__ import annotations

import io
import os
import re
import sqlite3
import uuid
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path
from xml.sax.saxutils import escape as xml_escape
from typing import Literal

import cloud_load_write
import httpx
from supabase_http import ApiTiming, lifespan, supabase_client
from fastapi import (
    FastAPI, HTTPException, File, UploadFile, Query, Request
)
from fastapi.responses import FileResponse, Response, JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field
from city_autocomplete import suggest_cities
from auth_client import (
    authenticated_context,
    authorized_agency,
    supabase_settings,
)
from cloud_api import router as cloud_router
from cloud_carrier_write import router as cloud_write_router
from cloud_broker_write import router as broker_write_router
from cloud_load_write import router as load_write_router
from cloud_load_assignment import router as load_assignment_router
from cloud_fleet_write import router as fleet_write_router
from cloud_load_status import router as load_status_router
from cloud_pod import router as cloud_pod_router
from cloud_pod_recovery import router as cloud_pod_recovery_router
from cloud_invoice_write import router as cloud_invoice_write_router
import cloud_invoice_preview
import cloud_invoice_read
import cloud_invoice_pdf
import cloud_invoice_lifecycle
import cloud_admin
import cloud_platform
import cloud_rate_confirmation
import cloud_carrier_app_auth
import cloud_carrier_app_pod
import cloud_carrier_app_read
import cloud_navigation

from config import (
    ROOT,
    DATA_DIR,
    DB_PATH,
    UPLOADS,
    ensure_local_directories,
)
from database import db_session, rows, one
from pod_attestation import signing_key

# Temporary single-agency development identity
# This will be replaced during multi-tenant authentication.
AGENCY_ID = 1

NOW = lambda: datetime.now(timezone.utc).isoformat(timespec='seconds')
app = FastAPI(title='Dispatchly TMS API', version='0.1.0', lifespan=lifespan)
app.mount('/static', StaticFiles(directory=ROOT / 'static'), name='static')
# Task 6C — Secure Supabase read-only API
app.include_router(cloud_router)
app.include_router(cloud_write_router)
app.include_router(broker_write_router)
app.include_router(load_write_router)
app.include_router(load_assignment_router)
app.include_router(fleet_write_router)
app.include_router(load_status_router)
app.include_router(cloud_pod_router)
app.include_router(cloud_pod_recovery_router)
app.include_router(cloud_invoice_write_router)
app.include_router(cloud_invoice_preview.router)
app.include_router(cloud_invoice_read.router)
app.include_router(cloud_invoice_pdf.router)
app.include_router(cloud_invoice_lifecycle.router)
app.include_router(cloud_admin.router)
app.include_router(cloud_platform.router)
app.include_router(cloud_rate_confirmation.router)
app.include_router(cloud_carrier_app_auth.router)
app.include_router(cloud_carrier_app_auth.staff_router)
app.include_router(cloud_carrier_app_read.router)
app.include_router(cloud_carrier_app_pod.router)
app.include_router(cloud_navigation.router)
def production_mode() -> bool:
    return os.environ.get("DISPATCHLY_ENV", "development").strip().lower() == "production"


def supabase_mode() -> bool:
    mode = os.environ.get(
        "DISPATCHLY_AUTH_MODE", "local"
    ).strip().lower()

    if mode not in {"local", "supabase"}:
        raise RuntimeError(
            "DISPATCHLY_AUTH_MODE must be local or supabase"
        )

    # Prevent explicitly marked production deployments
    # from using the unprotected local mode.
    if production_mode() and mode != "supabase":
        raise RuntimeError(
            "Production cannot use local authentication mode"
        )

    return mode == "supabase"


@app.middleware("http")
async def gate_legacy_api(request: Request, call_next):
    if supabase_mode():
        path = request.url.path

        allowed = {
            "/api/health",
            "/api/ready",
            "/api/cities",
            "/api/auth/config",
            "/api/auth/me",
            "/api/auth/agency-check",
        }

        # Old endpoints still rely on AGENCY_ID = 1.
        # Never expose those records in Supabase mode.
        if (
        path.startswith("/api/")
        and path not in allowed
        and not path.startswith(("/api/cloud/", "/api/carrier/v1/"))
        ):
            return JSONResponse(
                status_code=503,
                content={
                    "detail": (
                        "Legacy SQLite endpoint disabled "
                        "in Supabase mode"
                    )
                },
            )

        if path in {"/docs", "/redoc", "/openapi.json"}:
            return JSONResponse(
                status_code=404,
                content={"detail": "Not found"},
            )

    return await call_next(request)


@app.middleware("http")
async def cloud_response_headers(request: Request, call_next):
    response = await call_next(request)
    if supabase_mode():
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["Referrer-Policy"] = "no-referrer"
        if request.url.path == "/" or request.url.path.startswith("/api/"):
            response.headers["Cache-Control"] = "private, no-store"
    return response



app.add_middleware(ApiTiming)


def missing(entity):
    raise HTTPException(404, f'{entity} not found in current agency')


def money_cents(value) -> int:
    try:
        d = Decimal(str(value)).quantize(Decimal('.01'), rounding=ROUND_HALF_UP)
    except (InvalidOperation, ValueError, TypeError):
        raise HTTPException(422, 'Invalid monetary amount')
    if not d.is_finite() or d < 0 or d > 100_000_000:
        raise HTTPException(422, 'Monetary amount must be between 0 and 100,000,000')
    return int(d * 100)


def bps_for_rate(value) -> int:
    try:
        d = Decimal(str(value))
    except (InvalidOperation, ValueError, TypeError):
        raise HTTPException(422, 'Invalid rate')
    if not d.is_finite() or d < 0 or d > 25:
        raise HTTPException(422, 'Percentage rate must be between 0 and 25')
    return int((d * 100).quantize(Decimal('1'), rounding=ROUND_HALF_UP))


def fee_for(gross_cents: int, bps: int) -> int:
    return (gross_cents * bps + 5000) // 10000


def parse_date(s: str):
    try:
        return date.fromisoformat(s)
    except (TypeError, ValueError):
        raise HTTPException(422, 'Invalid date, expected YYYY-MM-DD')


def require(db, table, object_id):
    if table not in {'carriers','drivers','trucks','brokers','loads','invoices'}:
        raise RuntimeError('Invalid internal table')
    record = one(db, f'SELECT * FROM {table} WHERE id=? AND agency_id=?', (object_id, AGENCY_ID))
    if not record:
        missing(table[:-1].title())
    return record


def initialize():
    with db_session() as db:
        db.executescript('''
        CREATE TABLE IF NOT EXISTS agencies (
            id INTEGER PRIMARY KEY, name TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS carriers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            agency_id INTEGER NOT NULL REFERENCES agencies(id),
            name TEXT NOT NULL, usdot TEXT DEFAULT '', mc TEXT DEFAULT '',
            contact_name TEXT DEFAULT '', email TEXT DEFAULT '', equipment TEXT DEFAULT 'Dry Van',
            fee_type TEXT NOT NULL CHECK(fee_type IN ('percentage','flat')),
            fee_bps INTEGER NOT NULL DEFAULT 600,
            weekly_fee_cents INTEGER NOT NULL DEFAULT 30000,
            status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','inactive')),
            created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS drivers (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id), name TEXT NOT NULL,
            phone TEXT DEFAULT '', status TEXT NOT NULL DEFAULT 'available', created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS trucks (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id), unit_number TEXT NOT NULL,
            equipment TEXT DEFAULT 'Dry Van', status TEXT NOT NULL DEFAULT 'available', created_at TEXT NOT NULL,
            UNIQUE(agency_id, carrier_id, unit_number)
        );
        CREATE TABLE IF NOT EXISTS brokers (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            name TEXT NOT NULL, mc TEXT DEFAULT '', email TEXT DEFAULT '',
            phone TEXT DEFAULT '', created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS loads (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id),
            broker_id INTEGER NOT NULL REFERENCES brokers(id),
            load_number TEXT NOT NULL, origin TEXT NOT NULL, destination TEXT NOT NULL,
            pickup_date TEXT NOT NULL, delivery_date TEXT NOT NULL,
            gross_cents INTEGER NOT NULL CHECK(gross_cents>=0),
            status TEXT NOT NULL DEFAULT 'booked'
              CHECK(status IN ('booked','dispatched','picked_up','in_transit','delivered','cancelled')),
            pod_status TEXT NOT NULL DEFAULT 'pending'
              CHECK(pod_status IN ('pending','uploaded','verified')),
            driver_id INTEGER REFERENCES drivers(id), truck_id INTEGER REFERENCES trucks(id),
            created_at TEXT NOT NULL, UNIQUE(agency_id, load_number)
        );
        CREATE TABLE IF NOT EXISTS documents (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            load_id INTEGER NOT NULL REFERENCES loads(id), kind TEXT NOT NULL,
            filename TEXT NOT NULL, file_key TEXT NOT NULL UNIQUE,
            verified_at TEXT, uploaded_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS load_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            load_id INTEGER NOT NULL REFERENCES loads(id), event_type TEXT NOT NULL,
            note TEXT NOT NULL, created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS invoices (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id),
            invoice_number TEXT UNIQUE, period_start TEXT NOT NULL, period_end TEXT NOT NULL,
            fee_type TEXT NOT NULL, fee_bps INTEGER NOT NULL DEFAULT 0,
            total_gross_cents INTEGER NOT NULL DEFAULT 0, fee_cents INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','issued','paid')),
            issued_date TEXT, paid_date TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS invoice_lines (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            invoice_id INTEGER NOT NULL REFERENCES invoices(id) ON DELETE CASCADE,
            load_id INTEGER NOT NULL UNIQUE REFERENCES loads(id),
            gross_cents INTEGER NOT NULL, fee_bps INTEGER NOT NULL, fee_cents INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS ix_loads_carrier ON loads(agency_id,carrier_id,delivery_date);
        CREATE INDEX IF NOT EXISTS ix_invoices_dates ON invoices(agency_id,carrier_id,period_start,period_end);
        ''')
        db.execute('INSERT OR IGNORE INTO agencies(id,name) VALUES (?,?)',(AGENCY_ID,'Northstar Dispatch'))


if not supabase_mode():
    ensure_local_directories()
    initialize()
elif production_mode():
    try:
        supabase_settings()
        signing_key()
    except HTTPException as exc:
        raise RuntimeError(f"Production configuration invalid: {exc.detail}") from None


class CarrierCreate(BaseModel):
    name: str = Field(min_length=2,max_length=180)
    usdot: str = Field(default='',max_length=40)
    mc: str = Field(default='',max_length=40)
    contact_name: str = Field(default='',max_length=180)
    email: str = Field(default='',max_length=180)
    equipment: str = Field(default='Dry Van',max_length=90)
    fee_type: Literal['percentage','flat'] = 'percentage'
    fee_percent: float = Field(default=6,ge=0,le=25)
    weekly_fee: float = Field(default=300,ge=0,le=100000000)


class DriverCreate(BaseModel):
    carrier_id: int
    name: str = Field(min_length=2,max_length=180)
    phone: str = Field(default='',max_length=60)


class TruckCreate(BaseModel):
    carrier_id: int
    unit_number: str = Field(min_length=1,max_length=60)
    equipment: str = Field(default='Dry Van',max_length=90)


class BrokerCreate(BaseModel):
    name: str = Field(min_length=2,max_length=180)
    mc: str = Field(default='',max_length=60)
    email: str = Field(default='',max_length=180)
    phone: str = Field(default='',max_length=60)


class LoadCreate(BaseModel):
    carrier_id: int
    broker_id: int
    load_number: str = Field(min_length=2,max_length=90)
    origin: str = Field(min_length=2,max_length=200)
    destination: str = Field(min_length=2,max_length=200)
    pickup_date: str
    delivery_date: str
    gross: float = Field(ge=0,le=100000000)


class AssignRequest(BaseModel):
    truck_id: int
    driver_id: int


class StatusRequest(BaseModel):
    status: Literal['dispatched','picked_up','in_transit','delivered','cancelled']


class InvoiceRequest(BaseModel):
    carrier_id: int
    period_start: str
    period_end: str


def load_query(where='', params=()):
    with db_session() as db:
        return rows(db, '''SELECT l.*,c.name carrier_name,c.fee_type,b.name broker_name,
           t.unit_number truck_number,d.name driver_name,
           (SELECT COUNT(*) FROM invoice_lines il WHERE il.load_id=l.id) invoiced
           FROM loads l JOIN carriers c ON c.id=l.carrier_id
           JOIN brokers b ON b.id=l.broker_id
           LEFT JOIN trucks t ON t.id=l.truck_id LEFT JOIN drivers d ON d.id=l.driver_id
           WHERE l.agency_id=? '''+ where + ' ORDER BY l.delivery_date DESC,l.id DESC', (AGENCY_ID,*params))


@app.get("/")
def index():
    if supabase_mode():
        return react_page()
    return FileResponse(ROOT / "static" / "index.html")


REACT_BUILD = ROOT / "frontend" / "dist"
REACT_PAGES = {
    "dashboard", "dispatch", "tracking", "loads", "carriers", "brokers", "trucks", "drivers",
    "pod", "billing", "reports", "settings", "team", "platform", "help",
}


def react_page():
    entry = REACT_BUILD / "index.html"
    if not supabase_mode():
        raise HTTPException(404, "Workspace page unavailable")
    if not entry.is_file():
        return Response(
            "The workspace is temporarily unavailable. Use /legacy/ while the new frontend is being built.",
            status_code=503, media_type="text/plain", headers={"Cache-Control": "private, no-store"},
        )
    return FileResponse(entry, headers={"Cache-Control": "private, no-store"})


# Explicit page paths keep the SPA shell away from API and document routes.
for react_path in sorted(REACT_PAGES):
    app.add_api_route(f"/{react_path}", react_page, methods=["GET"], include_in_schema=False)


@app.get("/legacy", include_in_schema=False)
@app.get("/legacy/", include_in_schema=False)
def legacy_workspace():
    if not supabase_mode():
        raise HTTPException(404, "Workspace page unavailable")
    return FileResponse(ROOT / "static" / "login.html", headers={"Cache-Control": "private, no-store"})


@app.get("/app", include_in_schema=False)
@app.get("/app/", include_in_schema=False)
@app.get("/app/{page}", include_in_schema=False)
def old_react_path(request: Request, page: str = ""):
    if not supabase_mode() or (page and page not in REACT_PAGES):
        raise HTTPException(404, "Workspace page unavailable")
    query = f"?{request.url.query}" if request.url.query else ""
    return RedirectResponse(f"/{page}{query}", headers={"Cache-Control": "private, no-store"})


@app.get("/web-assets/{filename}", include_in_schema=False)
def react_asset(filename: str):
    directory = (REACT_BUILD / "web-assets").resolve()
    asset = (directory / filename).resolve()
    if not supabase_mode() or asset.parent != directory or not asset.is_file():
        raise HTTPException(404, "Asset unavailable")
    return FileResponse(asset, headers={"Cache-Control": "public, max-age=31536000, immutable"})


@app.get("/api/health")
def health():
    return {
        "status": "ok",
        "mode": (
            "supabase-auth-foundation"
            if supabase_mode()
            else "local-development"
        ),
        "authentication": (
            "supabase"
            if supabase_mode()
            else "not-implemented"
        ),
    }


@app.get("/api/ready")
async def readiness():
    """Check cloud configuration and Auth reachability for the hosting probe."""
    if not supabase_mode():
        return {"status": "ready"}
    try:
        url, key = supabase_settings()
        signing_key()
        async with supabase_client(3) as client:
            response = await client.get(f"{url}/auth/v1/health", headers={"apikey": key})
        response.raise_for_status()
        if not isinstance(response.json(), dict):
            raise ValueError("Unexpected Auth settings")
    except (HTTPException, RuntimeError, httpx.HTTPError, ValueError):
        return JSONResponse({"status": "unavailable"}, status_code=503)
    return {"status": "ready"}


@app.get("/api/auth/config")
def auth_public_config():
    if not supabase_mode():
        raise HTTPException(404, "Not enabled")

    url, key = supabase_settings()

    return JSONResponse({
        "url": url,
        "publishable_key": key,
        "password_recovery": os.getenv("DISPATCHLY_PASSWORD_RECOVERY") == "1",
    }, headers={"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"})


@app.get("/api/auth/me")
async def auth_me(request: Request):
    if not supabase_mode():
        raise HTTPException(404, "Not enabled")

    return await authenticated_context(request)


@app.get("/api/auth/agency-check")
async def auth_agency_check(request: Request):
    if not supabase_mode():
        raise HTTPException(404, "Not enabled")

    return await authorized_agency(
        request,
        {
            "owner",
            "manager",
            "dispatcher",
            "accountant",
            "viewer",
        },
    )




@app.get('/api/cities')
def city_suggestions(q: str = Query('', max_length=80), limit: int = Query(10, ge=1, le=20)):
    """Case-insensitive city-name prefix autocomplete; no external API key."""
    return suggest_cities(q, limit)


@app.get('/api/overview')
def overview():
    with db_session() as db:
        n=lambda q:db.execute(q,(AGENCY_ID,)).fetchone()[0]
        stats = {
            'carriers':n("SELECT count(*) FROM carriers WHERE agency_id=? AND status='active'"),
            'active_loads':n("SELECT count(*) FROM loads WHERE agency_id=? AND status IN ('booked','dispatched','picked_up','in_transit')"),
            'in_transit':n("SELECT count(*) FROM loads WHERE agency_id=? AND status IN ('picked_up','in_transit')"),
            'delivered':n("SELECT count(*) FROM loads WHERE agency_id=? AND status='delivered'"),
            'pending_pod':n("SELECT count(*) FROM loads WHERE agency_id=? AND status='delivered' AND pod_status!='verified'"),
            'receivable_cents':n("SELECT COALESCE(sum(fee_cents),0) FROM invoices WHERE agency_id=? AND status='issued'"),
            'billed_cents':n("SELECT COALESCE(sum(fee_cents),0) FROM invoices WHERE agency_id=? AND status IN ('issued','paid')"),
        }
        stats['upcoming'] = rows(db,'''SELECT l.id,l.load_number,l.origin,l.destination,l.pickup_date,l.status,c.name carrier_name
                FROM loads l JOIN carriers c ON c.id=l.carrier_id WHERE l.agency_id=?
                AND l.status IN ('booked','dispatched') ORDER BY l.pickup_date ASC LIMIT 5''',(AGENCY_ID,))
        return stats


@app.get('/api/carriers')
def carriers():
    with db_session() as db:
        return rows(db,'''SELECT c.*,(SELECT count(*) FROM trucks t WHERE t.carrier_id=c.id) truck_count,
               (SELECT count(*) FROM drivers d WHERE d.carrier_id=c.id) driver_count,
               (SELECT count(*) FROM loads l WHERE l.carrier_id=c.id) load_count
               FROM carriers c WHERE c.agency_id=? ORDER BY c.id DESC''',(AGENCY_ID,))


@app.post('/api/carriers',status_code=201)
def add_carrier(body:CarrierCreate):
    with db_session() as db:
        cur=db.execute('''INSERT INTO carriers(agency_id,name,usdot,mc,contact_name,email,equipment,fee_type,fee_bps,weekly_fee_cents,created_at)
                       VALUES(?,?,?,?,?,?,?,?,?,?,?)''',(AGENCY_ID,body.name.strip(),body.usdot,body.mc,body.contact_name,body.email,body.equipment,body.fee_type,bps_for_rate(body.fee_percent),money_cents(body.weekly_fee),NOW()))
        return {'id':cur.lastrowid,'message':'Carrier created'}


@app.get('/api/drivers')
def drivers():
    with db_session() as db:
        return rows(db,'SELECT d.*,c.name carrier_name FROM drivers d JOIN carriers c ON d.carrier_id=c.id WHERE d.agency_id=? ORDER BY d.id DESC',(AGENCY_ID,))


@app.post('/api/drivers',status_code=201)
def add_driver(body:DriverCreate):
    with db_session() as db:
        require(db,'carriers',body.carrier_id)
        cur=db.execute('INSERT INTO drivers(agency_id,carrier_id,name,phone,status,created_at) VALUES(?,?,?,?,?,?)',(AGENCY_ID,body.carrier_id,body.name.strip(),body.phone,'available',NOW()))
        return {'id':cur.lastrowid}


@app.get('/api/trucks')
def trucks():
    with db_session() as db:
        return rows(db,'SELECT t.*,c.name carrier_name FROM trucks t JOIN carriers c ON t.carrier_id=c.id WHERE t.agency_id=? ORDER BY t.id DESC',(AGENCY_ID,))


@app.post('/api/trucks',status_code=201)
def add_truck(body:TruckCreate):
    with db_session() as db:
        require(db,'carriers',body.carrier_id)
        try:
            cur=db.execute('INSERT INTO trucks(agency_id,carrier_id,unit_number,equipment,status,created_at) VALUES(?,?,?,?,?,?)',(AGENCY_ID,body.carrier_id,body.unit_number.strip(),body.equipment,'available',NOW()))
        except sqlite3.IntegrityError:
            raise HTTPException(409,'Truck unit number already exists for this carrier')
        return {'id':cur.lastrowid}


@app.get('/api/brokers')
def brokers():
    with db_session() as db:
        return rows(db,'SELECT * FROM brokers WHERE agency_id=? ORDER BY id DESC',(AGENCY_ID,))


@app.post('/api/brokers',status_code=201)
def add_broker(body:BrokerCreate):
    with db_session() as db:
        cur=db.execute('INSERT INTO brokers(agency_id,name,mc,email,phone,created_at) VALUES(?,?,?,?,?,?)',(AGENCY_ID,body.name.strip(),body.mc,body.email,body.phone,NOW()))
        return {'id':cur.lastrowid}


@app.get('/api/loads')
def loads():
    return load_query()


@app.post('/api/loads',status_code=201)
def add_load(body:LoadCreate):
    pu,de=parse_date(body.pickup_date),parse_date(body.delivery_date)
    if de<pu:
        raise HTTPException(422,'Delivery date cannot be before pickup date')
    with db_session() as db:
        carrier=require(db,'carriers',body.carrier_id)
        if carrier['status']!='active':
            raise HTTPException(422,'Cannot book a load for an inactive carrier')
        require(db,'brokers',body.broker_id)
        try:
            cur=db.execute('''INSERT INTO loads(agency_id,carrier_id,broker_id,load_number,origin,destination,pickup_date,delivery_date,gross_cents,created_at)
                  VALUES(?,?,?,?,?,?,?,?,?,?)''',(AGENCY_ID,body.carrier_id,body.broker_id,body.load_number.strip(),body.origin.strip(),body.destination.strip(),pu.isoformat(),de.isoformat(),money_cents(body.gross),NOW()))
        except sqlite3.IntegrityError:
            raise HTTPException(409,'This load number already exists for this agency')
        db.execute('INSERT INTO load_events(agency_id,load_id,event_type,note,created_at) VALUES(?,?,?,?,?)',(AGENCY_ID,cur.lastrowid,'created','Load booked for carrier',NOW()))
        return {'id':cur.lastrowid}


@app.get('/api/loads/{load_id}')
def load_detail(load_id:int):
    with db_session() as db:
        require(db,'loads',load_id)
        record=load_query('AND l.id=?',(load_id,))[0]
        record['events']=rows(db,'SELECT * FROM load_events WHERE load_id=? AND agency_id=? ORDER BY id DESC',(load_id,AGENCY_ID))
        record['documents']=rows(db,'SELECT id,kind,filename,uploaded_at,verified_at FROM documents WHERE load_id=? AND agency_id=? ORDER BY id DESC',(load_id,AGENCY_ID))
        return record


@app.post('/api/loads/{load_id}/assign')
def assign_load(load_id:int,body:AssignRequest):
    with db_session() as db:
        l=require(db,'loads',load_id)
        if l['status'] in {'delivered','cancelled'}:
            raise HTTPException(409,'Cannot assign a delivered or cancelled load')
        truck=require(db,'trucks',body.truck_id)
        driver=require(db,'drivers',body.driver_id)
        if truck['carrier_id']!=l['carrier_id'] or driver['carrier_id']!=l['carrier_id']:
            raise HTTPException(422,'Driver and truck must belong to this load carrier')
        # Prevent date overlap with other assigned loads (including booked reservations).
        conflict=db.execute('''SELECT load_number FROM loads WHERE agency_id=? AND id!=?
           AND status IN ('booked','dispatched','picked_up','in_transit') AND
           (truck_id=? OR driver_id=?) AND pickup_date<=? AND delivery_date>=? LIMIT 1''',
           (AGENCY_ID,load_id,body.truck_id,body.driver_id,l['delivery_date'],l['pickup_date'])).fetchone()
        if conflict:
            raise HTTPException(409,f'Truck or driver conflicts with active load {conflict[0]}')
        db.execute('UPDATE loads SET truck_id=?,driver_id=? WHERE id=? AND agency_id=?',(body.truck_id,body.driver_id,load_id,AGENCY_ID))
        db.execute('INSERT INTO load_events(agency_id,load_id,event_type,note,created_at) VALUES(?,?,?,?,?)',(AGENCY_ID,load_id,'assigned',f"Assigned {truck['unit_number']} / {driver['name']}",NOW()))
        return {'message':'Equipment and driver assigned'}


@app.post('/api/loads/{load_id}/status')
def change_status(load_id:int,body:StatusRequest):
    allowed={
        'booked':{'dispatched','cancelled'},
        'dispatched':{'picked_up','cancelled'},
        'picked_up':{'in_transit','delivered'},
        'in_transit':{'delivered'},
        'delivered':set(), 'cancelled':set()
    }
    with db_session() as db:
        l=require(db,'loads',load_id)
        if body.status not in allowed[l['status']]:
            raise HTTPException(409,f"Cannot change {l['status']} to {body.status}")
        if body.status=='dispatched' and (not l['truck_id'] or not l['driver_id']):
            raise HTTPException(422,'Assign a truck and driver before dispatching')
        db.execute('UPDATE loads SET status=? WHERE id=? AND agency_id=?',(body.status,load_id,AGENCY_ID))
        db.execute('INSERT INTO load_events(agency_id,load_id,event_type,note,created_at) VALUES(?,?,?,?,?)',(AGENCY_ID,load_id,'status',f"Status changed to {body.status}",NOW()))
        return {'status':body.status}


ALLOWED_CONTENT={'application/pdf':'.pdf','image/png':'.png','image/jpeg':'.jpg'}


@app.post('/api/loads/{load_id}/pod')
async def upload_pod(load_id:int,file:UploadFile=File(...)):
    with db_session() as db:
        l=require(db,'loads',load_id)
        if l['status']=='cancelled':
            raise HTTPException(409,'Cannot attach POD to a cancelled load')
        suffix=ALLOWED_CONTENT.get(file.content_type or '')
        if not suffix:
            raise HTTPException(415,'Upload a PDF, PNG or JPG document')
        content=await file.read(8*1024*1024+1)
        if len(content)>8*1024*1024:
            raise HTTPException(413,'Maximum document size is 8 MB')
        if not ((suffix=='.pdf' and content.startswith(b'%PDF')) or
                (suffix=='.png' and content.startswith(b'\x89PNG\r\n\x1a\n')) or
                (suffix=='.jpg' and content.startswith(b'\xff\xd8'))):
            raise HTTPException(415,'File content does not match its declared type')
        key=uuid.uuid4().hex+suffix
        (UPLOADS / key).write_bytes(content)
        safe_name=Path(file.filename or ('document'+suffix)).name[:180]
        db.execute('INSERT INTO documents(agency_id,load_id,kind,filename,file_key,uploaded_at) VALUES(?,?,?,?,?,?)',(AGENCY_ID,load_id,'POD',safe_name,key,NOW()))
        db.execute('UPDATE loads SET pod_status=? WHERE id=? AND agency_id=?',('uploaded',load_id,AGENCY_ID))
        db.execute('INSERT INTO load_events(agency_id,load_id,event_type,note,created_at) VALUES(?,?,?,?,?)',(AGENCY_ID,load_id,'pod_uploaded','POD uploaded for review',NOW()))
        return {'message':'POD uploaded for verification'}


@app.post('/api/loads/{load_id}/pod-verify')
def verify_pod(load_id:int):
    with db_session() as db:
        l=require(db,'loads',load_id)
        if l['status']!='delivered' or l['pod_status']!='uploaded':
            raise HTTPException(409,'POD may only be verified for delivered loads with an uploaded document')
        doc=one(db,"SELECT * FROM documents WHERE load_id=? AND agency_id=? AND kind='POD' ORDER BY id DESC LIMIT 1",(load_id,AGENCY_ID))
        if not doc:raise HTTPException(409,'No POD document found')
        db.execute('UPDATE documents SET verified_at=? WHERE id=?',(NOW(),doc['id']))
        db.execute("UPDATE loads SET pod_status='verified' WHERE id=? AND agency_id=?",(load_id,AGENCY_ID))
        db.execute('INSERT INTO load_events(agency_id,load_id,event_type,note,created_at) VALUES(?,?,?,?,?)',(AGENCY_ID,load_id,'pod_verified','POD verified for billing',NOW()))
        return {'pod_status':'verified'}


@app.get('/api/documents/{doc_id}')
def download_document(doc_id:int):
    with db_session() as db:
        doc=one(db,'SELECT * FROM documents WHERE id=? AND agency_id=?',(doc_id,AGENCY_ID))
        if not doc:missing('Document')
    path=UPLOADS / doc['file_key']
    if not path.is_file():missing('Stored document')
    return FileResponse(path,filename=doc['filename'])


def draft_preview(db,carrier_id:int,start:str,end:str):
    car=require(db,'carriers',carrier_id)
    start_date,end_date=parse_date(start),parse_date(end)
    if end_date<start_date:raise HTTPException(422,'End date must not precede start date')
    if (end_date-start_date).days!=6:raise HTTPException(422,'Weekly invoices must cover exactly seven consecutive dates')
    overlap=rows(db,'''SELECT id,invoice_number,period_start,period_end FROM invoices WHERE agency_id=? AND carrier_id=?
       AND NOT(period_end<? OR period_start>?)''',(AGENCY_ID,carrier_id,start,end))
    candidates=rows(db,'''SELECT l.*,b.name broker_name FROM loads l JOIN brokers b ON b.id=l.broker_id
        WHERE l.agency_id=? AND l.carrier_id=? AND l.delivery_date BETWEEN ? AND ?
        AND l.status='delivered' ORDER BY l.delivery_date,l.id''',(AGENCY_ID,carrier_id,start,end))
    eligible=[]; unready=[]
    for l in candidates:
        existing=one(db,'SELECT invoice_id FROM invoice_lines WHERE load_id=?',(l['id'],))
        if existing:
            l['reason']='Already included in invoice'
            unready.append(l)
        elif l['pod_status']!='verified':
            l['reason']='POD not verified'
            unready.append(l)
        else:
            eligible.append(l)
    gross=sum(l['gross_cents'] for l in eligible)
    line_items=[]
    for l in eligible:
        fee=fee_for(l['gross_cents'],car['fee_bps']) if car['fee_type']=='percentage' else 0
        line_items.append({**l,'fee_bps':car['fee_bps'] if car['fee_type']=='percentage' else 0,'fee_cents':fee})
    total_fee=sum(l['fee_cents'] for l in line_items) if car['fee_type']=='percentage' else car['weekly_fee_cents']
    return {'carrier':car,'period_start':start,'period_end':end,
            'eligible':line_items,'unready':unready,'overlap':overlap,
            'total_gross_cents':gross,'total_fee_cents':total_fee,
            'fee_type':car['fee_type'],'fee_bps':car['fee_bps']}


@app.get('/api/billing/preview')
def billing_preview(carrier_id:int,period_start:str,period_end:str):
    with db_session() as db:
        return draft_preview(db,carrier_id,period_start,period_end)


@app.get('/api/invoices')
def invoice_list():
    with db_session() as db:
        return rows(db,'''SELECT i.*,c.name carrier_name, (SELECT count(*) FROM invoice_lines x WHERE x.invoice_id=i.id) load_count
            FROM invoices i JOIN carriers c ON i.carrier_id=c.id WHERE i.agency_id=? ORDER BY i.id DESC''',(AGENCY_ID,))


@app.post('/api/invoices',status_code=201)
def create_invoice(body:InvoiceRequest):
    with db_session() as db:
        db.execute('BEGIN IMMEDIATE')
        p=draft_preview(db,body.carrier_id,body.period_start,body.period_end)
        if p['overlap']:
            raise HTTPException(409,'An invoice already covers some or all of these dates for this carrier')
        if not p['eligible'] and p['fee_type']!='flat':
            raise HTTPException(422,'No delivered loads with verified POD are available in this date range')
        cur=db.execute('''INSERT INTO invoices(agency_id,carrier_id,period_start,period_end,fee_type,fee_bps,total_gross_cents,fee_cents,created_at)
                       VALUES(?,?,?,?,?,?,?,?,?)''',(AGENCY_ID,body.carrier_id,body.period_start,body.period_end,p['fee_type'],p['fee_bps'],p['total_gross_cents'],p['total_fee_cents'],NOW()))
        invoice_id=cur.lastrowid
        no=f'INV-{date.today().year}-{invoice_id:05d}'
        db.execute('UPDATE invoices SET invoice_number=? WHERE id=?',(no,invoice_id))
        for line in p['eligible']:
            db.execute('INSERT INTO invoice_lines(agency_id,invoice_id,load_id,gross_cents,fee_bps,fee_cents) VALUES(?,?,?,?,?,?)',(AGENCY_ID,invoice_id,line['id'],line['gross_cents'],line['fee_bps'],line['fee_cents']))
        return {'id':invoice_id,'invoice_number':no}


@app.get('/api/invoices/{invoice_id}')
def invoice_detail(invoice_id:int):
    with db_session() as db:
        rec=one(db,'''SELECT i.*,c.name carrier_name,c.email carrier_email FROM invoices i
              JOIN carriers c ON i.carrier_id=c.id WHERE i.id=? AND i.agency_id=?''',(invoice_id,AGENCY_ID))
        if not rec:missing('Invoice')
        rec['lines']=rows(db,'''SELECT li.*,l.load_number,l.origin,l.destination,l.pickup_date,l.delivery_date,b.name broker_name
             FROM invoice_lines li JOIN loads l ON li.load_id=l.id JOIN brokers b ON l.broker_id=b.id
             WHERE li.invoice_id=? AND li.agency_id=? ORDER BY l.delivery_date,l.id''',(invoice_id,AGENCY_ID))
        return rec


@app.post('/api/invoices/{invoice_id}/issue')
def issue_invoice(invoice_id:int):
    with db_session() as db:
        inv=require(db,'invoices',invoice_id)
        if inv['status']!='draft':raise HTTPException(409,'Only draft invoices can be issued')
        db.execute('UPDATE invoices SET status=?,issued_date=? WHERE id=? AND agency_id=?',('issued',date.today().isoformat(),invoice_id,AGENCY_ID))
        return {'status':'issued'}


@app.post('/api/invoices/{invoice_id}/mark-paid')
def paid_invoice(invoice_id:int):
    with db_session() as db:
        inv=require(db,'invoices',invoice_id)
        if inv['status']!='issued':raise HTTPException(409,'Issue the invoice before recording payment')
        db.execute('UPDATE invoices SET status=?,paid_date=? WHERE id=? AND agency_id=?',('paid',date.today().isoformat(),invoice_id,AGENCY_ID))
        return {'status':'paid'}


@app.delete('/api/invoices/{invoice_id}')
def delete_draft(invoice_id:int):
    with db_session() as db:
        inv=require(db,'invoices',invoice_id)
        if inv['status']!='draft':raise HTTPException(409,'Only drafts may be deleted')
        db.execute('DELETE FROM invoice_lines WHERE invoice_id=? AND agency_id=?',(invoice_id,AGENCY_ID))
        db.execute('DELETE FROM invoices WHERE id=? AND agency_id=?',(invoice_id,AGENCY_ID))
        return {'message':'Draft deleted; loads are eligible for invoicing again'}


def dollars(cents):
    return f'${cents/100:,.2f}'


def pretty(d):
    return datetime.strptime(d,'%Y-%m-%d').strftime('%m/%d/%Y') if d else '—'


def create_invoice_pdf(inv):
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_CENTER
    from reportlab.lib.styles import ParagraphStyle
    from reportlab.platypus import SimpleDocTemplate, Table, TableStyle, Paragraph, Spacer, Image

    output=io.BytesIO()
    doc=SimpleDocTemplate(output,pagesize=(595.28,841.89),rightMargin=24,leftMargin=24,topMargin=22,bottomMargin=28,
        title=f"Dispatchly — {inv['invoice_number']}")
    navy=colors.HexColor('#103d80')
    dark=colors.HexColor('#112b4b')
    ink=colors.HexColor('#172b45')
    pale=colors.HexColor('#eef5fc')
    base=ParagraphStyle('base',fontName='Helvetica',fontSize=8.2,leading=11,textColor=ink)
    bold=ParagraphStyle('bold',parent=base,fontName='Helvetica-Bold')
    small=ParagraphStyle('small',parent=base,fontSize=6.7,leading=8.4)
    center=ParagraphStyle('center',parent=base,alignment=TA_CENTER)
    heading=ParagraphStyle('heading',parent=base,fontName='Helvetica-Bold',fontSize=21,leading=25,alignment=TA_CENTER,textColor=dark)
    cell=ParagraphStyle('cell',parent=base,fontSize=6.9,leading=9)
    cells=ParagraphStyle('cells',parent=cell,alignment=TA_CENTER)
    white=ParagraphStyle('white',parent=base,fontName='Helvetica-Bold',fontSize=7.2,textColor=colors.white)
    story=[]
    logo=ROOT / 'static/assets/original-logo-crop.png'
    if logo.is_file():
        story.append(Image(str(logo),width=203,height=133))
    story.extend([Spacer(1,4),Paragraph('Dispatchly TMS | Dispatcher Invoice',heading),Spacer(1,8)])
    meta=[
        [Paragraph('Invoice From:',white),Paragraph('Dispatchly',bold)],
        [Paragraph('Broker:',white),Paragraph('See broker listed with each load',base)],
        [Paragraph('Carrier:',white),Paragraph(xml_escape(inv['carrier_name']),bold)],
        [Paragraph('Invoice Date:',white),Paragraph(pretty(inv['issued_date'] or date.today().isoformat()),base)],
        [Paragraph('Invoice Number:',white),Paragraph(inv['invoice_number'],base)],
        [Paragraph('Billing Period:',white),Paragraph(pretty(inv['period_start'])+' – '+pretty(inv['period_end']),bold)],
    ]
    t=Table(meta,colWidths=[145,358],rowHeights=[24]*len(meta))
    t.setStyle(TableStyle([('BACKGROUND',(0,0),(0,-1),navy),('GRID',(0,0),(-1,-1),.45,colors.HexColor('#1b2e45')),
             ('VALIGN',(0,0),(-1,-1),'MIDDLE'),('LEFTPADDING',(0,0),(-1,-1),10),('RIGHTPADDING',(0,0),(-1,-1),8)]))
    story += [t,Spacer(1,19),Paragraph('<b>Load Details</b>',ParagraphStyle('sub',parent=base,fontSize=14,leading=18)),Spacer(1,8)]
    headers=['Load # / Broker','Pickup','Delivery','Pickup Date','Delivery Date','Gross $','Fee %','Dispatch Fee $']
    content=[[Paragraph(h,cells) for h in headers]]
    for item in inv['lines']:
        content.append([
            Paragraph('<b>'+xml_escape(item['load_number'])+'</b><br/>'+xml_escape(item['broker_name']),cell),
            Paragraph(xml_escape(item['origin']),cell),Paragraph(xml_escape(item['destination']),cell),
            Paragraph(pretty(item['pickup_date']),cells),Paragraph(pretty(item['delivery_date']),cells),
            Paragraph(dollars(item['gross_cents']),cells),
            Paragraph((str(Decimal(item['fee_bps'])/100)+'%') if inv['fee_type']=='percentage' else 'Flat',cells),
            Paragraph(dollars(item['fee_cents']) if inv['fee_type']=='percentage' else 'Not per load',cells),
        ])
    if not inv['lines']:
        content.append([Paragraph('No completed loads in this billing period',center)]+['']*7)
    t=Table(content,colWidths=[90,76,74,63,66,58,40,80],repeatRows=1,hAlign='CENTER')
    t.setStyle(TableStyle([('BACKGROUND',(0,0),(-1,0),colors.HexColor('#edf0f4')),
       ('GRID',(0,0),(-1,-1),.4,colors.HexColor('#26374b')),
       ('VALIGN',(0,0),(-1,-1),'MIDDLE'),('TOPPADDING',(0,0),(-1,-1),8),('BOTTOMPADDING',(0,0),(-1,-1),8),
       ('LEFTPADDING',(0,0),(-1,-1),5),('RIGHTPADDING',(0,0),(-1,-1),5)]))
    story += [t,Spacer(1,21)]
    total=[
      [Paragraph('Description',white),Paragraph('Amount',white)],
      [Paragraph('<b>Total Gross Revenue</b>',base),Paragraph(dollars(inv['total_gross_cents']),bold)],
      [Paragraph('<b>Total Dispatch Fees</b>',base),Paragraph(dollars(inv['fee_cents']),bold)],
      [Paragraph('<b>Total Amount Due</b>',bold),Paragraph(dollars(inv['fee_cents']),bold)]
    ]
    t=Table(total,colWidths=[348,155],rowHeights=[27,29,29,31])
    t.setStyle(TableStyle([('BACKGROUND',(0,0),(-1,0),navy),('LINEBELOW',(0,1),(-1,-1),.65,colors.HexColor('#ced8e5')),
       ('LINEBEFORE',(1,0),(1,-1),.7,colors.HexColor('#1d3554')),
       ('VALIGN',(0,0),(-1,-1),'MIDDLE'),('LEFTPADDING',(0,0),(-1,-1),11),('RIGHTPADDING',(0,0),(-1,-1),10)]))
    story += [t,Spacer(1,38),Paragraph('<b>Dispatchly TMS</b>',center)]
    if inv['fee_type']=='flat':
        story += [Spacer(1,10),Paragraph('Weekly flat dispatch fee as agreed with the carrier.',center)]
    doc.build(story)
    return output.getvalue()


@app.get('/api/invoices/{invoice_id}/pdf')
def invoice_pdf(invoice_id:int):
    inv=invoice_detail(invoice_id)
    data=create_invoice_pdf(inv)
    return Response(content=data,media_type='application/pdf',headers={'Content-Disposition':f'inline; filename="{inv["invoice_number"]}.pdf"'})


if __name__=='__main__':
    import uvicorn
    uvicorn.run('app:app',host='127.0.0.1',port=8000,reload=False)
