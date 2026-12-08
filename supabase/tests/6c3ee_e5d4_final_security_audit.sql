"""Dispatchly TMS — E5-D4B real read-only security probes.

Run against LOCAL FastAPI configured for Supabase DEVELOPMENT, using a
DEVELOPMENT end-user JWT and publishable key (never service_role).

The only POST requests use an all-zero/nonexistent document and/or load UUID.
They must be denied and cannot legitimately affect business records.
No uploads, edits, deletes, or valid POD reviews are attempted.

Prerequisites: E5-D4A SQL audit and the E5-B3B/E5-C1 cutover tests passed.
"""
from __future__ import annotations

import argparse
import getpass
import hashlib
import os
import sys
from urllib.parse import quote, urlparse
from uuid import UUID, uuid5, NAMESPACE_DNS

import httpx

ZERO = "00000000-0000-0000-0000-000000000000"
MAX_BYTES = 6 * 1024 * 1024


class QAError(Exception):
    """An acceptance assertion failed."""


def check(condition: bool, description: str) -> None:
    if not condition:
        raise QAError(description)
    print(f"PASS: {description}")


def canonical_uuid(s: str, label: str) -> str:
    try:
        return str(UUID(s.strip()))
    except (ValueError, AttributeError) as exc:
        raise QAError(f"Invalid {label} UUID") from exc


def error_code(response: httpx.Response) -> str:
    try:
        body = response.json()
    except ValueError:
        return ""
    return str(body.get("code", "")) if isinstance(body, dict) else ""


def denied(response: httpx.Response) -> bool:
    """Only authentication/permission denial; not an ordinary business error."""
    code = error_code(response)
    if code == "P0002":  # Database function was accessible: not found is NOT denial.
        return False
    if code in {"42501", "PGRST202", "PGRST301"}:
        return True
    if response.status_code in (401, 403):
        return True
    if response.status_code == 404:
        try:
            body = response.json()
            message = str(body.get("message", "")).lower() if isinstance(body, dict) else ""
            return "function" in message and ("find" in message or "schema cache" in message)
        except ValueError:
            return False
    return False


def response_summary(response: httpx.Response) -> str:
    return f"HTTP {response.status_code} / code {error_code(response) or 'none'}"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--api-base", default="http://127.0.0.1:8000")
    parser.add_argument("--supabase-url", default=os.getenv("E5C3_SUPABASE_URL", ""))
    parser.add_argument("--publishable-key", default=os.getenv("E5C3_PUBLIC_KEY", ""))
    parser.add_argument("--expected-project-ref", default=os.getenv("E5D2_DEV_PROJECT_REF", ""))
    parser.add_argument("--agency", default=os.getenv("E5C3_AGENCY", ""))
    parser.add_argument("--load", required=True, help="Existing Development load ID (read only)")
    parser.add_argument("--document-id", required=True, help="Existing uploaded/verified attested POD ID")
    parser.add_argument("--confirm-dev", action="store_true")
    args = parser.parse_args()

    if not args.confirm_dev:
        raise QAError("Pass --confirm-dev after confirming DEVELOPMENT environment")
    api = urlparse(args.api_base)
    check(api.scheme == "http" and api.hostname in ("127.0.0.1", "localhost"),
          "FastAPI target is localhost (never a production endpoint)")
    if not args.expected_project_ref.strip():
        raise QAError("Specify --expected-project-ref to prevent pointing at the wrong Supabase project")
    ref = args.expected_project_ref.strip()
    supabase_url = args.supabase_url.rstrip("/")
    parsed = urlparse(supabase_url)
    check(parsed.scheme == "https" and parsed.hostname == f"{ref}.supabase.co",
          "Supabase URL matches the explicitly selected Development project")
    key = args.publishable_key.strip()
    if not key or key.startswith(("sb_secret_", "service_role")):
        raise QAError("Use only the Development publishable/anon key, NEVER a secret/service-role key")

    agency = canonical_uuid(args.agency, "agency")
    load_id = canonical_uuid(args.load, "load")
    doc_id = canonical_uuid(args.document_id, "document")
    other_agency = str(uuid5(NAMESPACE_DNS, "dispatchly-e5-d4-negative-" + agency))
    if other_agency == agency:
        raise QAError("Test agency collision")
    jwt = getpass.getpass("Enter Development end-user access JWT (hidden): ").strip()
    if not jwt or jwt.startswith(("sb_secret_", "sb_publishable_")):
        raise QAError("Please provide a valid end-user access JWT, not an API key")

    allowed = {"Authorization": f"Bearer {jwt}", "X-Agency-ID": agency}
    cross = {**allowed, "X-Agency-ID": other_agency}
    no_auth = {"X-Agency-ID": agency}
    invalid_auth = {"Authorization": "Bearer invalid.jwt.qa", "X-Agency-ID": agency}
    base_path = f"/api/cloud/loads/{load_id}/pod"
    download_path = f"{base_path}/{doc_id}/download"

    with httpx.Client(base_url=args.api_base.rstrip("/"), timeout=25, follow_redirects=False) as app:
        # Ensure the local FastAPI server is connected to the SAME selected
        # Development project, not a production project in another terminal.
        config_response = app.get("/api/auth/config")
        if config_response.status_code != 200:
            raise QAError("FastAPI auth config unavailable; verify development env and restart server")
        config = config_response.json()
        if not isinstance(config, dict):
            raise QAError("FastAPI auth config did not return an object")
        config_urls = [value for value in config.values()
                       if isinstance(value, str) and value.startswith("https://")
                       and ".supabase.co" in value]
        check(any(urlparse(value).hostname == f"{ref}.supabase.co"
                  for value in config_urls),
              "Local FastAPI auth configuration matches selected Development Supabase project")

        # Authorized positive baseline, no writes.
        schema = app.get("/openapi.json")
        if schema.status_code != 200:
            raise QAError(f"Cannot check FastAPI route registration: {response_summary(schema)}")
        paths = schema.json().get("paths", {})
        expected_routes = [
            "/api/cloud/loads/{load_id}/pod",
            "/api/cloud/loads/{load_id}/pod/{document_id}/download",
            "/api/cloud/loads/{load_id}/pod/{document_id}/verify",
            "/api/cloud/loads/{load_id}/pod/{document_id}/reject",
            "/api/cloud/loads/{load_id}/pod/{document_id}/recover",
        ]
        check(all(route in paths for route in expected_routes),
              "All E5 POD routes are registered in FastAPI")
        r = app.get(base_path, headers=allowed)
        check(r.status_code == 200, "Authorized POD listing works for the selected agency")
        r = app.get(download_path, headers=allowed)
        if r.status_code != 200:
            raise QAError(f"Own attested POD download failed: {response_summary(r)}")
        content = r.content
        check(0 < len(content) <= MAX_BYTES, "Authorized private download is nonempty and size bounded")
        check("no-store" in r.headers.get("cache-control", "").lower(),
              "Authenticated download uses no-store caching")
        check(r.headers.get("x-content-type-options", "").lower() == "nosniff",
              "Authenticated download has nosniff header")

        r = app.get(base_path, headers=no_auth)
        check(r.status_code in (401, 403), "Missing JWT cannot list agency PODs")
        r = app.get(base_path, headers=invalid_auth)
        check(r.status_code in (401, 403), "Invalid JWT cannot list agency PODs")
        r = app.get(base_path, headers=cross)
        check(r.status_code in (401, 403, 404), "Unrelated agency header cannot list agency PODs")
        r = app.get(download_path, headers=no_auth)
        check(r.status_code in (401, 403), "Missing JWT cannot download the private POD")
        r = app.get(download_path, headers=cross)
        check(r.status_code in (401, 403, 404), "Unrelated agency header cannot download the private POD")

        # Mutating routes are probed only with a NONEXISTENT document ID.
        # The agency header is wrong so authorization should reject first.
        invalid_doc_path = f"{base_path}/{ZERO}"
        r = app.post(f"{invalid_doc_path}/verify", headers=cross)
        check(r.status_code in (401, 403, 404), "Cross-agency verify probe denied (nonexistent document)")
        r = app.post(f"{invalid_doc_path}/reject", headers=cross,
                     json={"reason": "E5-D4 authorization-only QA probe"})
        check(r.status_code in (401, 403, 404), "Cross-agency reject probe denied (nonexistent document)")
        # No recovery POST is needed: E5-C3 already tested wrong-agency
        # recovery in the live environment. This checkpoint is read-only.

    # Verify that direct DB role boundaries are enforced by PostgREST.
    # The all-zero UUIDs GUARANTEE that even a misconfigured function cannot
    # complete a real reservation; a business-rule error is *not* acceptance.
    supabase_headers = {"apikey": key, "Authorization": f"Bearer {jwt}",
                        "Content-Type": "application/json"}
    anon_headers = {"apikey": key, "Content-Type": "application/json"}
    legacy_payload = {"p_agency_id": agency, "p_load_id": ZERO, "p_document_id": ZERO}
    attested_payload = {**legacy_payload,
                        "p_sha256": "0" * 64, "p_signature": "0" * 64,
                        "p_size_bytes": 1, "p_mime_type": "application/pdf"}
    with httpx.Client(base_url=supabase_url, timeout=25, follow_redirects=False) as db:
        r = db.post("/rest/v1/rpc/dispatchly_complete_pod_upload",
                    headers=supabase_headers, json=legacy_payload)
        check(denied(r), f"Legacy completion RPC blocked for authenticated JWT ({response_summary(r)})")
        r = db.post("/rest/v1/rpc/dispatchly_complete_pod_upload",
                    headers=anon_headers, json=legacy_payload)
        check(denied(r), f"Legacy completion RPC blocked for anonymous role ({response_summary(r)})")
        r = db.post("/rest/v1/rpc/dispatchly_complete_pod_upload_attested",
                    headers=anon_headers, json=attested_payload)
        check(denied(r), f"Trusted completion RPC blocks anonymous role ({response_summary(r)})")

        # Compare actual downloaded bytes with the server-stored attestation.
        q = {"select": "id,object_path,bucket_id,validation_sha256,attestation_version",
             "id": f"eq.{doc_id}", "agency_id": f"eq.{agency}", "load_id": f"eq.{load_id}"}
        r = db.get("/rest/v1/documents", headers=supabase_headers, params=q)
        if r.status_code != 200:
            raise QAError(f"Unable to read owned document metadata: {response_summary(r)}")
        rows = r.json()
        check(isinstance(rows, list) and len(rows) == 1,
              "Authenticated JWT sees exactly its own selected POD metadata")
        doc = rows[0]
        check(doc.get("attestation_version") == 1 and
              doc.get("validation_sha256") == hashlib.sha256(content).hexdigest(),
              "Authenticated downloaded bytes match server-attested SHA-256")
        object_path = doc.get("object_path")
        bucket = doc.get("bucket_id")
        check(bucket == "dispatchly-documents" and isinstance(object_path, str),
              "Selected POD resides in expected private Storage bucket")
        r = db.get("/storage/v1/object/authenticated/"
                   + quote(bucket, safe="") + "/" + quote(object_path, safe="/"),
                   headers=anon_headers)
        check(r.status_code != 200 and r.status_code < 500,
              f"Anonymous user cannot retrieve private object ({response_summary(r)})")

    print("\nALL E5-D4B LIVE SECURITY PROBES PASSED")
    print("NOTE: Separate-account authorization and Storage UPDATE/DELETE review remain manual acceptance steps.")


if __name__ == "__main__":
    try:
        main()
    except (QAError, httpx.HTTPError, ValueError) as exc:
        print(f"\nE5-D4B FAILED: {exc}", file=sys.stderr)
        sys.exit(1)
