"""Measure startup and FastAPI request paths against a deterministic local Supabase stub."""

import argparse
import asyncio
import base64
import json
import os
from pathlib import Path
from statistics import median, quantiles
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import perf_counter
from unittest.mock import patch

import httpx
from fastapi.testclient import TestClient


USER = "00000000-0000-4000-8000-000000000001"
AGENCY = "00000000-0000-4000-8000-000000000002"
CARRIER = "00000000-0000-4000-8000-000000000003"


def summarize(values):
    result = {"samples": len(values), "median_ms": round(median(values), 1)}
    if len(values) >= 20:
        result["p95_ms"] = round(quantiles(values, n=100, method="inclusive")[94], 1)
    return result


def import_times(source, samples):
    values = []
    for _ in range(samples):
        result = subprocess.check_output([
            sys.executable, "-c", "from time import perf_counter;"
            "start=perf_counter(); import app; print((perf_counter()-start)*1000)",
        ], cwd=source, text=True)
        values.append(float(result.strip()))
    return summarize(values)


def endpoints(source, samples, upstream_ms):
    sys.path.insert(0, str(source))
    from app import app

    headers = {"Authorization": "Bearer benchmark-token", "X-Agency-Id": AGENCY, "X-Carrier-Id": CARRIER}
    canned = {
        "/auth/v1/health": {},
        "/auth/v1/user": {"id": USER, "email": "test@example.test", "email_confirmed_at": "2026-12-08"},
        "/rest/v1/agency_members": [{"agency_id": AGENCY, "status": "active", "role": "owner"}],
        "/rest/v1/agencies": [{"id": AGENCY, "status": "active", "name": "Test"}],
        "/rest/v1/loads": [],
        "/rest/v1/rpc/dispatchly_agency_dashboard": {},
        "/rest/v1/rpc/dispatchly_carrier_app_workspace": True,
        "/rest/v1/rpc/dispatchly_carrier_app_list": {"items": [], "next_offset": None},
        "/rest/v1/rpc/dispatchly_platform_context": {"platform_admin": False, "memberships": [{
            "id": AGENCY, "name": "Test", "role": "owner", "accessible": True,
            "membership_status": "active", "agency_status": "active",
        }]},
    }
    call_count = client_count = 0
    real_client = httpx.AsyncClient

    async def stub(request):
        nonlocal call_count
        call_count += 1
        await asyncio.sleep(upstream_ms / 1000)
        return httpx.Response(200, json=canned[request.url.path])

    def make_client(*args, **kwargs):
        nonlocal client_count
        client_count += 1
        return real_client(*args, transport=httpx.MockTransport(stub), **kwargs)

    results = {}
    with patch.object(httpx, "AsyncClient", side_effect=make_client), TestClient(app) as client:
        paths = ("/api/health", "/api/ready", "/api/auth/me", "/api/cloud/dashboard",
                 "/api/cloud/loads", "/api/carrier/v1/loads", "/api/cloud/platform/context")
        scenarios = {path: (path,) for path in paths}
        scenarios["previous_workspace_bootstrap"] = ("/api/cloud/platform/context", "/api/auth/me", "/api/auth/agency-check")
        for scenario, steps in scenarios.items():
            for path in steps:
                client.get(path, headers=headers).raise_for_status()
            call_count = client_count = 0
            elapsed = []
            for _ in range(samples):
                start = perf_counter()
                for path in steps:
                    response = client.get(path, headers=headers)
                    response.raise_for_status()
                elapsed.append((perf_counter() - start) * 1000)
            results[scenario] = {
                **summarize(elapsed), "upstream_calls": call_count,
                "new_http_clients": client_count, "response_bytes": len(response.content),
            }
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--samples", type=int, default=25)
    parser.add_argument("--imports", type=int, default=9)
    parser.add_argument("--upstream-ms", type=int, default=35)
    args = parser.parse_args()
    if min(args.samples, args.imports) <= 0 or args.upstream_ms < 0:
        parser.error("Use positive sample counts and a nonnegative upstream delay")
    source = args.source.resolve()
    with TemporaryDirectory() as scratch, patch.dict(os.environ, {
        "DISPATCHLY_ENV": "development", "DISPATCHLY_AUTH_MODE": "supabase",
        "DISPATCHLY_DATA_DIR": scratch, "SUPABASE_URL": "https://mock.supabase.co",
        "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_benchmark",
        "DISPATCHLY_POD_ATTESTATION_KEY_B64": base64.b64encode(bytes(range(32))).decode(),
    }):
        print(json.dumps({
            "mocked_upstream_ms": args.upstream_ms,
            "fresh_process_app_import": import_times(source, args.imports),
            "warm_asgi": endpoints(source, args.samples, args.upstream_ms),
        }, indent=2))


if __name__ == "__main__":
    main()
