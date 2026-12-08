"""Dispatchly TMS E5-D2: actual concurrent POD requests (DEV ONLY).

Requires three DIFFERENT disposable delivered/pending loads, one per mode.
Uses a real authenticated user JWT (entered without terminal echo), HTTPX,
Supabase PostgREST, FastAPI and private Storage; no service-role key.

Usage: python tests/test_task6c3ee_e5d2_concurrency_live.py \
    --mode reserve|recover|review --load <UUID> \
    --expected-project-ref <YOUR_DEV_PROJECT_REF> \
    --file qa-pod-e5c3.pdf --confirm-dev

Reads E5C3_SUPABASE_URL, E5C3_PUBLIC_KEY, E5C3_AGENCY environment variables.
The test CREATES real records. It NEVER deletes, rewrites or cleans up files.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import getpass
import hashlib
import os
from pathlib import Path
import re
from threading import Barrier
from typing import Any
from urllib.parse import urlparse
from uuid import UUID

import httpx

MAX_BYTES = 6 * 1024 * 1024
BUCKET = "dispatchly-documents"


class AcceptanceFailure(Exception):
    pass


def check(condition: bool, message: str) -> None:
    if not condition:
        raise AcceptanceFailure(message)


def uuid_str(value: str) -> str:
    try:
        return str(UUID(value))
    except (ValueError, TypeError, AttributeError) as exc:
        raise AcceptanceFailure("Invalid UUID argument") from exc


def json_object(resp: httpx.Response) -> dict[str, Any]:
    try:
        payload = resp.json()
    except ValueError as exc:
        raise AcceptanceFailure(f"Expected JSON; HTTP {resp.status_code}") from exc
    check(isinstance(payload, dict), f"Expected JSON object; HTTP {resp.status_code}")
    return payload


def json_rows(resp: httpx.Response) -> list[dict[str, Any]]:
    try:
        payload = resp.json()
    except ValueError as exc:
        raise AcceptanceFailure(f"Expected JSON array; HTTP {resp.status_code}") from exc
    check(isinstance(payload, list) and all(isinstance(x, dict) for x in payload),
          f"Expected JSON rows; HTTP {resp.status_code}")
    return payload


def http_ok(response: httpx.Response, label: str, success: tuple[int, ...] = (200,)) -> None:
    if response.status_code not in success:
        code = ""
        try:
            payload = response.json()
            if isinstance(payload, dict):
                code = str(payload.get("code", ""))[:40]
        except ValueError:
            pass
        raise AcceptanceFailure(f"{label}: HTTP {response.status_code}, code={code or 'n/a'}")


def report_pair(label: str, results: list[httpx.Response]) -> None:
    check(len(results) == 2, "Two concurrent responses required")
    for index, resp in enumerate(results, 1):
        sqlstate = ""
        try:
            payload = resp.json()
            if isinstance(payload, dict):
                sqlstate = str(payload.get("code", ""))[:30]
        except ValueError:
            pass
        print(f"{label} request {index}: HTTP {resp.status_code}"
              + (f", DB code {sqlstate}" if sqlstate else ""))


def active_pod(doc: dict[str, Any]) -> bool:
    if doc.get("pod_state") in ("uploaded", "verified"):
        return True
    if doc.get("pod_state") != "reserved":
        return False
    expires = doc.get("reservation_expires_at")
    if not isinstance(expires, str):
        # Fail safely: do not ignore a reserved record with unclear expiry.
        return True
    try:
        expiry = datetime.fromisoformat(expires.replace("Z", "+00:00"))
        return expiry > datetime.now(timezone.utc)
    except ValueError:
        return True


def race_two(first, second) -> list[httpx.Response]:
    """Release two independent HTTP clients against the same target together."""
    gate = Barrier(2)

    def call(fn):
        gate.wait(timeout=15)
        with httpx.Client(timeout=65, follow_redirects=False) as client:
            return fn(client)

    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = [pool.submit(call, first), pool.submit(call, second)]
        return [future.result(timeout=100) for future in futures]


class LiveContext:
    def __init__(self, url: str, key: str, token: str,
                 api: str, agency: str, load: str,
                 data: bytes, filename: str):
        self.url = url.rstrip("/")
        self.api = api.rstrip("/")
        self.agency = agency
        self.load = load
        self.data = data
        self.filename = filename
        self.headers = {
            "apikey": key,
            "Authorization": f"Bearer {token}",
            "Accept": "application/json",
        }
        self.pod_headers = {
            "Authorization": f"Bearer {token}",
            "X-Agency-ID": agency,
            "X-Filename": filename,
            "Content-Type": "application/pdf",
        }

    def reserve(self, client: httpx.Client) -> httpx.Response:
        return client.post(
            f"{self.url}/rest/v1/rpc/dispatchly_reserve_pod_upload",
            headers={**self.headers, "Content-Type": "application/json"},
            json={
                "p_agency_id": self.agency,
                "p_load_id": self.load,
                "p_filename": self.filename,
                "p_mime_type": "application/pdf",
                "p_size_bytes": len(self.data),
            },
        )

    def recover(self, client: httpx.Client, doc_id: str) -> httpx.Response:
        return client.post(
            f"{self.api}/api/cloud/loads/{self.load}/pod/{doc_id}/recover",
            headers=self.pod_headers,
            content=self.data,
        )

    def review(self, client: httpx.Client, doc_id: str, action: str) -> httpx.Response:
        kwargs = {"json": {"reason": "E5-D2 concurrent review test rejection"}} if action == "reject" else {}
        return client.post(
            f"{self.api}/api/cloud/loads/{self.load}/pod/{doc_id}/{action}",
            headers={"Authorization": self.pod_headers["Authorization"], "X-Agency-ID": self.agency},
            **kwargs,
        )

    def fetch_load(self) -> dict[str, Any]:
        with httpx.Client(timeout=25, follow_redirects=False) as client:
            resp = client.get(
                f"{self.url}/rest/v1/loads",
                headers=self.headers,
                params={
                    "select": "id,agency_id,carrier_id,status,pod_status",
                    "id": f"eq.{self.load}", "agency_id": f"eq.{self.agency}", "limit": "2",
                },
            )
        http_ok(resp, "Read load")
        rows = json_rows(resp)
        check(len(rows) == 1, "Load not visible in selected agency")
        return rows[0]

    def fetch_docs(self) -> list[dict[str, Any]]:
        with httpx.Client(timeout=25, follow_redirects=False) as client:
            resp = client.get(
                f"{self.url}/rest/v1/documents",
                headers=self.headers,
                params={
                    "select": (
                        "id,agency_id,carrier_id,load_id,kind,pod_state,"
                        "reservation_expires_at,object_path,bucket_id,"
                        "validation_sha256,server_validated_at,attestation_version,"
                        "upload_confirmed_at"
                    ),
                    "agency_id": f"eq.{self.agency}",
                    "load_id": f"eq.{self.load}",
                    "kind": "eq.pod", "limit": "100",
                },
            )
        http_ok(resp, "Read POD records")
        return json_rows(resp)

    def preflight(self) -> None:
        load = self.fetch_load()
        check(load.get("status") == "delivered" and load.get("pod_status") == "pending",
              "Use a fresh disposable DELIVERED load with POD PENDING")
        docs = self.fetch_docs()
        check(len(docs) == 0,
              "Use a NEW disposable load with no previous POD documents or reservations")
        print("PASS: Fresh development load preflight; no POD history")

    def active_records(self) -> list[dict[str, Any]]:
        return [d for d in self.fetch_docs() if active_pod(d)]

    def assert_one_attested(self, doc_id: str) -> dict[str, Any]:
        active = self.active_records()
        check(len(active) == 1 and active[0].get("id") == doc_id,
              f"Exactly one active POD expected, got {len(active)}")
        doc = active[0]
        check(doc.get("pod_state") == "uploaded", "POD must be uploaded")
        check(doc.get("attestation_version") == 1 and bool(doc.get("server_validated_at")),
              "POD trusted attestation missing")
        check(doc.get("validation_sha256") == hashlib.sha256(self.data).hexdigest(),
              "POD SHA-256 mismatch")
        check(bool(doc.get("upload_confirmed_at")), "POD upload confirmation missing")
        check(doc.get("bucket_id") == BUCKET, "POD bucket mismatch")
        path = doc.get("object_path")
        check(isinstance(path, str) and path.startswith(self.agency + "/")
              and path.endswith("/" + doc_id + ".pdf"), "POD object path mismatch")
        with httpx.Client(timeout=45, follow_redirects=False) as client:
            resp = client.get(
                f"{self.api}/api/cloud/loads/{self.load}/pod/{doc_id}/download",
                headers={"Authorization": self.pod_headers["Authorization"], "X-Agency-ID": self.agency},
            )
        http_ok(resp, "Authenticated private POD download")
        check(resp.content == self.data, "Downloaded object differs from the original bytes")
        print("PASS: Single active POD; exact bytes, private download and attestation match")
        return doc

    def create_reservation(self) -> str:
        with httpx.Client(timeout=40, follow_redirects=False) as client:
            resp = self.reserve(client)
        http_ok(resp, "Create disposable POD reservation")
        result = json_object(resp)
        doc_id = uuid_str(str(result.get("document_id", "")))
        path = result.get("object_path")
        check(isinstance(path, str) and path.startswith(self.agency + "/")
              and path.endswith("/" + doc_id + ".pdf"),
              "Unexpected server-generated POD reservation path")
        return doc_id

    def complete_by_recovery(self, doc_id: str) -> None:
        with httpx.Client(timeout=75, follow_redirects=False) as client:
            resp = self.recover(client, doc_id)
        http_ok(resp, "Complete POD by real FastAPI recovery")
        data = json_object(resp)
        check(data.get("id") == doc_id
              and data.get("recovery") in ("completed", "already_completed"),
              "Recovery returned unexpected document ID/state")
        self.assert_one_attested(doc_id)


def scenario_reserve(ctx: LiveContext) -> str:
    print("TEST D2-A — Simultaneous POD reservations")
    ctx.preflight()
    results = race_two(ctx.reserve, ctx.reserve)
    report_pair("Reservation", results)
    successes = [r for r in results if r.status_code == 200]
    others = [r for r in results if r.status_code != 200]
    check(len(successes) >= 1, "Both reservation requests failed")
    check(all(r.status_code in (400, 409, 422) for r in others),
          "Unexpected response during reservation race")
    ids = {uuid_str(str(json_object(r).get("document_id", ""))) for r in successes}
    check(len(ids) == 1, "Two concurrent reservations returned DIFFERENT document IDs")
    doc_id = ids.pop()
    active = ctx.active_records()
    check(len(active) == 1 and active[0].get("id") == doc_id,
          "Duplicate active POD reservations detected")
    print("PASS: One active reservation after two simultaneous requests")
    ctx.complete_by_recovery(doc_id)
    return doc_id


def scenario_recover(ctx: LiveContext) -> str:
    print("TEST D2-B — Simultaneous recovery of the SAME POD")
    ctx.preflight()
    doc_id = ctx.create_reservation()
    print("Reserved disposable document:", doc_id)
    results = race_two(
        lambda c: ctx.recover(c, doc_id),
        lambda c: ctx.recover(c, doc_id),
    )
    report_pair("Recovery", results)
    check(all(r.status_code in (200, 409, 503) for r in results),
          "Unexpected recovery status (authorization or server error)")
    for response in results:
        if response.status_code == 200:
            check(json_object(response).get("id") == doc_id,
                  "Concurrent recovery returned another document")
    # Reconcile actual state before any serial retry. Never overwrite objects.
    docs = [d for d in ctx.fetch_docs() if d.get("id") == doc_id]
    check(len(docs) == 1, "Original reservation missing or duplicated")
    if docs[0].get("pod_state") != "uploaded":
        print("INFO: Concurrent response left a reserved document; one bounded retry")
        with httpx.Client(timeout=75, follow_redirects=False) as client:
            retry = ctx.recover(client, doc_id)
        http_ok(retry, "Reconcile incomplete concurrent recovery")
        check(json_object(retry).get("id") == doc_id,
              "Reconciled recovery returned another document")
    ctx.assert_one_attested(doc_id)
    with httpx.Client(timeout=75, follow_redirects=False) as client:
        final = ctx.recover(client, doc_id)
    http_ok(final, "Idempotent reconciliation of completed POD")
    check(json_object(final).get("recovery") == "already_completed",
          "Second recovery didn't return already_completed")
    print("PASS: Concurrent recovery converged on original document, no overwrite")
    return doc_id


def scenario_review(ctx: LiveContext) -> str:
    print("TEST D2-C — Simultaneous POD verify versus reject")
    ctx.preflight()
    doc_id = ctx.create_reservation()
    ctx.complete_by_recovery(doc_id)
    results = race_two(
        lambda c: ctx.review(c, doc_id, "verify"),
        lambda c: ctx.review(c, doc_id, "reject"),
    )
    report_pair("Review", results)
    passed = [r for r in results if r.status_code == 200]
    check(len(passed) == 1, "Exactly one competing review decision must succeed")
    check(all(r.status_code in (200, 409, 503) for r in results),
          "Unexpected competing review response")
    success_action = "verify" if results[0].status_code == 200 else "reject"
    rows = [d for d in ctx.fetch_docs() if d.get("id") == doc_id]
    check(len(rows) == 1, "POD disappeared after review race")
    doc = rows[0]
    load = ctx.fetch_load()
    active = ctx.active_records()
    if success_action == "verify":
        check(doc.get("pod_state") == "verified" and load.get("pod_status") == "verified",
              "Verify won but document/load status is inconsistent")
        check(len(active) == 1 and active[0].get("id") == doc_id,
              "Verified POD uniqueness violated")
    else:
        check(doc.get("pod_state") == "rejected" and load.get("pod_status") == "pending",
              "Reject won but document/load status is inconsistent")
        check(len(active) == 0, "Rejected POD must not remain active")
    check(doc.get("attestation_version") == 1
          and doc.get("validation_sha256") == hashlib.sha256(ctx.data).hexdigest(),
          "Review modified original POD attestation")
    print(f"PASS: Exactly one decision won ({success_action}); load/document consistent")
    return doc_id


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--mode", required=True, choices=("reserve", "recover", "review"))
    parser.add_argument("--load", required=True, help="Fresh disposable delivered/pending load UUID")
    parser.add_argument("--file", type=Path, required=True, help="Disposable PDF <= 6 MiB")
    parser.add_argument("--expected-project-ref", required=True,
                        help="Development project reference from Supabase dashboard")
    parser.add_argument("--api-base", default="http://127.0.0.1:8000")
    parser.add_argument("--confirm-dev", action="store_true")
    args = parser.parse_args()

    check(args.confirm_dev, "Add --confirm-dev: this test writes REAL development records")
    check(args.api_base.startswith(("http://127.0.0.1:", "http://localhost:")),
          "FastAPI host must be local")
    url = os.getenv("E5C3_SUPABASE_URL", "").strip().rstrip("/")
    key = os.getenv("E5C3_PUBLIC_KEY", "").strip()
    agency = uuid_str(os.getenv("E5C3_AGENCY", ""))
    load = uuid_str(args.load)
    host = urlparse(url).hostname or ""
    check(urlparse(url).scheme == "https" and host.endswith(".supabase.co"),
          "E5C3_SUPABASE_URL must be a Supabase HTTPS project URL")
    check(host == f"{args.expected_project_ref}.supabase.co",
          "Supabase URL doesn't match explicitly confirmed development project ref")
    check(bool(key) and not key.startswith("sb_secret_"),
          "Set E5C3_PUBLIC_KEY to public/anon key, NEVER service-role/secret")
    check(args.file.is_file(), "Test PDF file missing")
    content = args.file.read_bytes()
    check(20 <= len(content) <= MAX_BYTES and content.startswith(b"%PDF-")
          and b"%%EOF" in content[-2048:], "Expected valid disposable PDF <= 6 MiB")
    check(len(args.file.name) <= 180 and bool(re.fullmatch(
        r"[A-Za-z0-9][A-Za-z0-9._() -]{0,179}", args.file.name))
        and args.file.name.lower().endswith(".pdf"), "Use a simple ASCII .pdf filename")
    token = getpass.getpass("Development user JWT (hidden; Owner/Manager for review): ").strip()
    check(bool(token), "JWT required; do not paste it into chat")
    print("MODE:", args.mode, "| DEVELOPMENT LOAD:", load)
    ctx = LiveContext(url, key, token, args.api_base, agency, load, content, args.file.name)
    if args.mode == "reserve":
        doc_id = scenario_reserve(ctx)
    elif args.mode == "recover":
        doc_id = scenario_recover(ctx)
    else:
        doc_id = scenario_review(ctx)
    print(f"\nALL E5-D2 {args.mode.upper()} INVARIANTS PASSED")
    print("POD document ID:", doc_id)
    print("NEXT: Run the read-only E5-D2 SQL audit for this disposable load.")


if __name__ == "__main__":
    try:
        main()
    except (AcceptanceFailure, httpx.RequestError, TimeoutError, OSError) as exc:
        print(f"FAIL: {type(exc).__name__}: {exc}")
        raise SystemExit(1) from None
