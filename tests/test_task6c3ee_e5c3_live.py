"""Dispatchly TMS E5-C3: LIVE recovery acceptance (development only).

Makes real HTTP calls using an interactive user JWT. Does not use a service-role
key, alter Storage objects via SQL, overwrite/delete objects, or change SQLite.

Modes:
  missing         New reservation, no Storage object -> recover/upload/attest
  existing        New reservation, directly upload bytes -> recover/attest
  expired-prepare New reservation, print targeted SQL to expire it in DEV
  expired-run     Recover existing, manually expired reservation

One disposable delivered/pending load per new-reservation scenario. Not CI.
"""
from __future__ import annotations

import argparse
import getpass
import hashlib
import json
from pathlib import Path
from urllib.parse import quote
from uuid import UUID

import httpx

BUCKET = "dispatchly-documents"
PDF_MIME = "application/pdf"
MAX_BYTES = 6 * 1024 * 1024


def fail(message: str) -> None:
    raise SystemExit(f"FAIL: {message}")


def uuid_value(value: str) -> str:
    try:
        return str(UUID(value))
    except ValueError:
        fail("Invalid UUID provided")


def expect_http(resp: httpx.Response, expected: set[int], label: str) -> None:
    if resp.status_code not in expected:
        try:
            body = json.dumps(resp.json(), ensure_ascii=False)[:350]
        except ValueError:
            body = resp.text[:350]
        fail(f"{label}: HTTP {resp.status_code}, response: {body}")


def parse_dict(resp: httpx.Response, label: str) -> dict:
    try:
        obj = resp.json()
    except ValueError:
        fail(f"{label}: non-JSON response")
    if not isinstance(obj, dict):
        fail(f"{label}: expected JSON object")
    return obj


def parse_rows(resp: httpx.Response, label: str) -> list[dict]:
    try:
        rows = resp.json()
    except ValueError:
        fail(f"{label}: invalid JSON")
    if not isinstance(rows, list) or not all(isinstance(x, dict) for x in rows):
        fail(f"{label}: expected list")
    return rows


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--mode", required=True, choices=["missing", "existing", "expired-prepare", "expired-run"])
    p.add_argument("--supabase-url", required=True, help="HTTPS URL of Supabase DEVELOPMENT project")
    p.add_argument("--publishable-key", required=True, help="Supabase publishable/anon key (never service_role)")
    p.add_argument("--api-base", default="http://127.0.0.1:8000", help="Local FastAPI server URL")
    p.add_argument("--agency", required=True, help="Selected development agency UUID")
    p.add_argument("--load", required=True, help="Disposable delivered/pending load UUID")
    p.add_argument("--file", required=True, type=Path, help="Real disposable test PDF")
    p.add_argument("--document-id", help="Required for expired-run")
    p.add_argument("--confirm-dev", action="store_true", help="Acknowledge real DEV records will be created/modified")
    args = p.parse_args()

    if not args.confirm_dev:
        fail("Add --confirm-dev after confirming all IDs refer to disposable DEVELOPMENT records")
    if not args.supabase_url.startswith("https://"):
        fail("Supabase project must use an HTTPS URL")
    if not args.api_base.startswith("http://127.0.0.1:") and not args.api_base.startswith("http://localhost:"):
        fail("Use a local FastAPI development server, not a public API host")
    if "service_role" in args.publishable_key.lower() or args.publishable_key.startswith("sb_secret_"):
        fail("Do not use a service-role/secret key")
    agency = uuid_value(args.agency)
    load = uuid_value(args.load)
    file_name = args.file.name
    if not args.file.is_file():
        fail("PDF file missing")
    data = args.file.read_bytes()
    if not 20 <= len(data) <= MAX_BYTES or not data.startswith(b"%PDF-") or b"%%EOF" not in data[-2048:]:
        fail("Use a valid disposable PDF, at most 6 MiB")
    import re
    if len(file_name) > 180 or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._() -]{0,179}", file_name) or not file_name.lower().endswith(".pdf"):
        fail("Use a simple ASCII .pdf filename, max 180 characters")
    token = getpass.getpass("Enter authorized DEVELOPMENT user JWT (hidden): ").strip()
    if not token:
        fail("JWT required")
    auth = {"apikey": args.publishable_key, "Authorization": f"Bearer {token}", "Accept": "application/json"}
    pod_headers = {"Authorization": f"Bearer {token}", "X-Agency-ID": agency, "X-Filename": file_name, "Content-Type": PDF_MIME}
    supabase = args.supabase_url.rstrip("/")
    base = args.api_base.rstrip("/")

    with httpx.Client(timeout=50, follow_redirects=False) as client:
        def select_docs(doc_id: str) -> dict:
            resp = client.get(f"{supabase}/rest/v1/documents", headers=auth, params={
                "select": "id,agency_id,carrier_id,load_id,pod_state,pod_recovery_count,attestation_version,validation_sha256,server_validated_at,upload_confirmed_at,object_path,reservation_expires_at",
                "id": f"eq.{doc_id}", "agency_id": f"eq.{agency}", "load_id": f"eq.{load}", "limit": "1",
            })
            expect_http(resp, {200}, "Read POD metadata")
            rows = parse_rows(resp, "Read POD metadata")
            if len(rows) != 1:
                fail("POD document not visible through agency-scoped query")
            return rows[0]

        def recover(doc_id: str, file_bytes: bytes = data, agency_override: str | None = None, use_auth: bool = True) -> httpx.Response:
            head = dict(pod_headers)
            if agency_override is not None:
                head["X-Agency-ID"] = agency_override
            if not use_auth:
                head.pop("Authorization", None)
            return client.post(f"{base}/api/cloud/loads/{load}/pod/{doc_id}/recover", headers=head, content=file_bytes)

        if args.mode == "expired-run":
            if not args.document_id:
                fail("expired-run requires --document-id from expired-prepare")
            doc_id = uuid_value(args.document_id)
            before = select_docs(doc_id)
            if before.get("pod_state") != "reserved":
                fail("Expected a reserved document; do not test an already finalized POD")
            print("PASS: Existing reserved document located")
        else:
            # Protect against accidentally using a completed or non-delivered load.
            resp = client.get(f"{supabase}/rest/v1/loads", headers=auth, params={
                "select": "id,status,pod_status", "id": f"eq.{load}", "agency_id": f"eq.{agency}", "limit": "1",
            })
            expect_http(resp, {200}, "Preflight load query")
            rows = parse_rows(resp, "Preflight load query")
            if len(rows) != 1 or rows[0].get("status") != "delivered" or rows[0].get("pod_status") != "pending":
                fail("Use a disposable delivered load with POD pending")
            print("PASS: Development load is delivered / POD pending")
            resp = client.post(f"{supabase}/rest/v1/rpc/dispatchly_reserve_pod_upload", headers={**auth, "Content-Type": "application/json"}, json={
                "p_agency_id": agency, "p_load_id": load, "p_filename": file_name,
                "p_mime_type": PDF_MIME, "p_size_bytes": len(data),
            })
            expect_http(resp, {200}, "Reserve POD via authenticated Supabase RPC")
            reservation = parse_dict(resp, "Reserve POD")
            doc_id = uuid_value(str(reservation.get("document_id", "")))
            path = reservation.get("object_path", "")
            if not isinstance(path, str) or not path.startswith(f"{agency}/") or not path.endswith(f"/{doc_id}.pdf"):
                fail("Unexpected server-generated reservation path")
            print("PASS: Real Supabase reservation created", doc_id)
            if args.mode == "expired-prepare":
                print("\nNEXT: Run this SQL in DEVELOPMENT SQL Editor (only targets this disposable reservation):\n")
                print(f"UPDATE public.documents SET reservation_expires_at = now() - interval '1 minute' WHERE id = '{doc_id}'::uuid AND agency_id = '{agency}'::uuid AND load_id = '{load}'::uuid AND pod_state = 'reserved' RETURNING id, pod_state, reservation_expires_at, pod_recovery_count;")
                print("\nThen rerun with --mode expired-run --document-id", doc_id, "using the SAME --file and --load.")
                print("Do not upload the file separately for this expired-reservation scenario.")
                return
            if args.mode == "existing":
                response = client.post(
                    f"{supabase}/storage/v1/object/{BUCKET}/{quote(path, safe='/')}",
                    headers={**auth, "Content-Type": PDF_MIME, "x-upsert": "false"},
                    content=data,
                )
                expect_http(response, {200, 201}, "Direct authenticated Storage upload")
                print("PASS: Actual Storage object uploaded before recovery")
            else:
                # The file was intentionally not uploaded.
                print("PASS: Storage object intentionally absent for recovery")

        # Negative API authorization checks on the same disposable doc.
        wrong_agency = "11111111-1111-4111-8111-111111111111"
        if wrong_agency == agency:
            wrong_agency = "22222222-2222-4222-8222-222222222222"
        resp = recover(doc_id, agency_override=wrong_agency)
        expect_http(resp, {403, 404}, "Wrong agency denied")
        print("PASS: Wrong-agency recovery denied")
        resp = recover(doc_id, use_auth=False)
        expect_http(resp, {401}, "Missing-JWT recovery denied")
        print("PASS: Unauthenticated recovery denied")

        # Real recovery, actual FastAPI + Supabase DB + Storage.
        resp = recover(doc_id)
        expect_http(resp, {200}, "Real POD recovery")
        result = parse_dict(resp, "Real POD recovery")
        if result.get("recovery") != "completed" or str(result.get("id")) != doc_id:
            fail(f"Unexpected recovery response: {result}")
        print("PASS: Recovery returned completed for SAME document ID")

        doc = select_docs(doc_id)
        if doc.get("pod_state") != "uploaded" or doc.get("attestation_version") != 1:
            fail("POD not marked uploaded + attested")
        if doc.get("validation_sha256") != hashlib.sha256(data).hexdigest() or not doc.get("server_validated_at"):
            fail("Stored attestation missing or hash does not match test PDF")
        print("PASS: Stored POD marked uploaded, server-attested and hash matched")
        # Confirm the normal E3 private-download endpoint serves exactly the
        # bytes that were attested. This also exercises its digest check.
        resp = client.get(
            f"{base}/api/cloud/loads/{load}/pod/{doc_id}/download",
            headers={"Authorization": f"Bearer {token}", "X-Agency-ID": agency},
        )
        expect_http(resp, {200}, "Private download after recovery")
        if not hashlib.sha256(resp.content).digest() == hashlib.sha256(data).digest():
            fail("Private download bytes differ from validated POD")
        print("PASS: Private download matches validated POD bytes")
        if args.mode == "expired-run":
            if doc.get("pod_recovery_count") != 1:
                fail("Expected exactly one expired-reservation renewal")
            print("PASS: Expired reservation renewed exactly once")

        resp = recover(doc_id)
        expect_http(resp, {200}, "Idempotent retry after completion")
        result = parse_dict(resp, "Idempotent retry")
        if result.get("recovery") != "already_completed":
            fail(f"Expected already_completed; got {result}")
        print("PASS: Completed document retry is idempotent")

        # Modified PDF still passes signature checks, but must not match digest.
        modified = data + b"\nE5-C3 altered content\n"
        if len(modified) <= MAX_BYTES:
            resp = recover(doc_id, file_bytes=modified)
            expect_http(resp, {409}, "Changed bytes denied")
            print("PASS: Changed bytes rejected after completion")
        print("\nALL AUTOMATED E5-C3 LIVE CHECKS PASSED FOR MODE:", args.mode)
        print("Document ID:", doc_id)
        print("Check the read-only audit SQL from the instructions before closing E5-C3.")


if __name__ == "__main__":
    try:
        main()
    except (httpx.RequestError, OSError) as exc:
        fail(f"Network/file error: {type(exc).__name__}: {exc}")
