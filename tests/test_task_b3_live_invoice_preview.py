"""Dispatchly TMS B3 — read-only live invoice preview acceptance (Development).

Examples (PowerShell, run from project root):
  python tests/test_task_b3_live_invoice_preview.py --kind percentage `
      --expected-project-ref DEV_REF --agency AGENCY_UUID `
      --carrier CARRIER_UUID --period-start 2026-11-16 --confirm-dev --require-ready

This runner does NOT create or modify invoices. It uses the signed-in user's JWT.
"""
from __future__ import annotations

import argparse
import getpass
import os
import sys
from datetime import date, timedelta
from urllib.parse import urlparse
from uuid import UUID

import httpx


def require(condition: bool, description: str) -> None:
    if not condition:
        raise RuntimeError(description)
    print("PASS:", description)


def parsed_uuid(value: str, description: str) -> str:
    try:
        return str(UUID(value))
    except (ValueError, AttributeError, TypeError):
        raise RuntimeError(f"Invalid {description} UUID") from None


def parse_json(response: httpx.Response, label: str) -> object:
    try:
        return response.json()
    except ValueError:
        raise RuntimeError(f"{label}: non-JSON HTTP {response.status_code}") from None


def read_invoice_snapshot(db: httpx.Client, headers: dict, agency: str, carrier: str) -> list[dict]:
    r = db.get("/rest/v1/invoices", headers=headers, params={
        "select": "id,status,fee_cents,total_gross_cents,period_start,period_end,issued_at,paid_at", "agency_id": f"eq.{agency}",
        "carrier_id": f"eq.{carrier}", "order": "id.asc", "limit": "1000",
    })
    require(r.status_code == 200, "Read-only invoice list available to caller")
    rows = parse_json(r, "Invoice list")
    require(isinstance(rows, list) and len(rows) < 1000,
            "Invoice count is within test audit limit")
    return rows


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--kind", choices=["percentage", "flat"], required=True)
    ap.add_argument("--api-base", default="http://127.0.0.1:8000")
    ap.add_argument("--supabase-url", default=os.getenv("E5C3_SUPABASE_URL", ""))
    ap.add_argument("--publishable-key", default=os.getenv("E5C3_PUBLIC_KEY", ""))
    ap.add_argument("--expected-project-ref", required=True)
    ap.add_argument("--agency", required=True)
    ap.add_argument("--carrier", required=True)
    ap.add_argument("--period-start", required=True)
    ap.add_argument("--confirm-dev", action="store_true")
    ap.add_argument("--require-ready", action="store_true")
    args = ap.parse_args()

    require(args.confirm_dev, "Development testing explicitly confirmed")
    api_host = urlparse(args.api_base)
    require(api_host.scheme == "http" and api_host.hostname in {"localhost", "127.0.0.1"},
            "FastAPI host is localhost")
    ref = args.expected_project_ref.strip()
    supa = urlparse(args.supabase_url)
    require(bool(ref) and supa.scheme == "https" and supa.hostname == f"{ref}.supabase.co",
            "Supabase URL matches explicit Development project reference")
    key = args.publishable_key.strip()
    require(bool(key) and not key.startswith(("sb_secret_", "service_role")),
            "Public/anon key (not service role) supplied")
    agency = parsed_uuid(args.agency, "agency")
    carrier = parsed_uuid(args.carrier, "carrier")
    try:
        start = date.fromisoformat(args.period_start)
        end = start + timedelta(days=6)
    except (ValueError, OverflowError):
        raise RuntimeError("Invalid seven-day billing period") from None
    jwt = getpass.getpass("Development user JWT (hidden): ").strip()
    require(bool(jwt) and not jwt.startswith(("sb_", "service_role")),
            "Development end-user JWT entered without printing it")
    app_headers = {"Authorization": f"Bearer {jwt}", "X-Agency-ID": agency}
    db_headers = {"Authorization": f"Bearer {jwt}", "apikey": key,
                  "Accept": "application/json"}
    endpoint = "/api/cloud/billing/preview"
    params = {"carrier_id": carrier, "period_start": start.isoformat(),
              "period_end": end.isoformat()}

    with (httpx.Client(base_url=args.api_base.rstrip("/"), timeout=30,
                       follow_redirects=False) as app,
          httpx.Client(base_url=args.supabase_url.rstrip("/"), timeout=30,
                       follow_redirects=False) as db):
        cfg = app.get("/api/auth/config")
        require(cfg.status_code == 200, "FastAPI authentication config accessible")
        cfg_data = parse_json(cfg, "FastAPI auth config")
        require(isinstance(cfg_data, dict) and any(
            isinstance(v, str) and urlparse(v).hostname == f"{ref}.supabase.co"
            for v in cfg_data.values()), "FastAPI points to selected Development project")
        openapi = app.get("/openapi.json")
        require(openapi.status_code == 200, "FastAPI OpenAPI accessible")
        doc = parse_json(openapi, "FastAPI OpenAPI")
        require(isinstance(doc, dict) and "get" in doc.get("paths", {}).get(endpoint, {}),
                "B3 read-only GET endpoint registered")

        initial_snapshot = read_invoice_snapshot(db, db_headers, agency, carrier)

        r = app.get(endpoint, headers={"X-Agency-ID": agency}, params=params)
        require(r.status_code in {401, 403}, "Missing JWT preview denied")
        wrong_agency = "11111111-1111-4111-8111-111111111111"
        if wrong_agency == agency:
            wrong_agency = "22222222-2222-4222-8222-222222222222"
        r = app.get(endpoint, headers={**app_headers, "X-Agency-ID": wrong_agency}, params=params)
        require(r.status_code in {401, 403, 404}, "Wrong agency denied")
        r = app.get(endpoint, headers=app_headers, params={**params, "fee_cents": 1})
        require(r.status_code == 422, "Caller cannot override amounts")

        first = app.get(endpoint, headers=app_headers, params=params)
        require(first.status_code == 200, f"Real preview returned HTTP 200 (got {first.status_code})")
        data = parse_json(first, "Cloud preview")
        require(isinstance(data, dict) and data.get("preview_only") is True,
                "Returned preview marked read-only")
        require(data.get("agency_id") == agency and data.get("carrier_id") == carrier,
                "Preview belongs to requested agency and carrier")
        require(data.get("fee_type") == args.kind and data.get("currency") == "USD",
                "Preview uses requested carrier's pricing method")
        require(first.headers.get("Cache-Control") == "no-store",
                "Preview not cached")
        require(type(data.get("can_create")) is bool,
                "Preview reports creatable/blocked status")
        require(sum(x["fee_cents"] for x in data["lines"]) == data["fee_cents"]
                and sum(x["gross_cents"] for x in data["lines"]) == data["total_gross_cents"]
                and len(data["lines"]) == data["line_count"],
                "Line amounts reconcile to preview totals")
        if args.require_ready:
            require(data["can_create"], "Preview is ready for B2 draft creation")
        else:
            print("INFO: can_create =", data["can_create"],
                  "; block_reason =", data.get("block_reason"))
        second = app.get(endpoint, headers=app_headers, params=params)
        require(second.status_code == 200 and parse_json(second, "Repeated preview") == data,
                "Repeated preview returns same calculation when records unchanged")
        final_snapshot = read_invoice_snapshot(db, db_headers, agency, carrier)
        require(final_snapshot == initial_snapshot, "Invoice records and totals unchanged by preview")

    print(f"ALL B3 LIVE {args.kind.upper()} PREVIEW CHECKS PASSED")
    print("No invoice created. You may safely preview the same period again.")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, httpx.RequestError, KeyError, TypeError, ValueError) as exc:
        print("FAIL:", str(exc))
        sys.exit(1)
