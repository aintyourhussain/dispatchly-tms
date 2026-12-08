"""Read-only deployment smoke checks for Dispatchly's public cloud entry points."""

from __future__ import annotations

import argparse
import json
import math
import re
from dataclasses import dataclass
from html.parser import HTMLParser
from http.client import HTTPException
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


LOOPBACK_HOSTS = {"127.0.0.1", "::1", "localhost"}
LEGACY_ASSETS = {
    "/static/cloud-auth.js": {"text/javascript", "application/javascript"},
    "/static/cloud-workspace.js": {"text/javascript", "application/javascript"},
    "/static/cloud-platform.js": {"text/javascript", "application/javascript"},
    "/static/cloud-carrier-access.js": {"text/javascript", "application/javascript"},
    "/static/cloud-workspace.css": {"text/css"},
}
REACT_ASSET_TYPES = {
    "js": {"text/javascript", "application/javascript"},
    "css": {"text/css"},
}
REACT_ASSET = re.compile(r"/web-assets/[A-Za-z0-9_.-]+\.(js|css)")
UNASSIGNED_ID = "00000000-0000-4000-8000-000000000000"
MAX_BODY = 2 * 1024 * 1024


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class CloudPage(HTMLParser):
    def __init__(self):
        super().__init__()
        self.fields = set()
        self.asset_paths = set()

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if element_id := attrs.get("id"):
            self.fields.add(element_id)
        if tag == "script" and (src := attrs.get("src")):
            self.asset_paths.add(src.partition("?")[0])
        elif tag == "link" and attrs.get("rel") == "stylesheet" and (href := attrs.get("href")):
            self.asset_paths.add(href.partition("?")[0])


@dataclass
class Result:
    status: int
    media_type: str
    cache_control: str
    frame_options: str
    location: str
    body: bytes

    def json(self) -> dict:
        try:
            payload = json.loads(self.body)
        except (ValueError, RecursionError):
            return {}
        return payload if isinstance(payload, dict) else {}


def parse_origin(value: str) -> str:
    try:
        origin = urlsplit(value)
        origin.port
    except ValueError:
        raise argparse.ArgumentTypeError("expected a valid HTTP or HTTPS origin") from None
    if (
        not origin.hostname
        or origin.username is not None
        or origin.password is not None
        or origin.path not in {"", "/"}
        or "?" in value
        or "#" in value
    ):
        raise argparse.ArgumentTypeError("provide only the origin without credentials, path, query, or fragment")
    if origin.scheme != "https" and not (origin.scheme == "http" and origin.hostname in LOOPBACK_HOSTS):
        raise argparse.ArgumentTypeError("HTTPS is required except for local loopback checks")
    return f"{origin.scheme}://{origin.netloc}"


def fetch(opener, origin: str, path: str, timeout: float, method: str) -> Result:
    headers = {"User-Agent": "Dispatchly deployment smoke check"}
    data = None
    if method == "POST":
        headers["Content-Type"] = "application/json"
        data = b"{}"
    request = Request(origin + path, headers=headers, data=data, method=method)
    try:
        response = opener.open(request, timeout=timeout)
    except HTTPError as error:
        response = error
    with response:
        body = response.read(MAX_BODY + 1)
        if len(body) > MAX_BODY:
            raise ValueError("response too large")
        return Result(
            response.status if not isinstance(response, HTTPError) else response.code,
            response.headers.get_content_type(),
            response.headers.get("Cache-Control", ""),
            response.headers.get("X-Frame-Options", ""),
            response.headers.get("Location", ""),
            body,
        )


def parse_page(result: Result) -> CloudPage:
    page = CloudPage()
    page.feed(result.body.decode("utf-8", errors="replace"))
    return page


def is_uncached_html(result: Result) -> bool:
    return (
        result.media_type == "text/html"
        and "no-store" in result.cache_control.lower()
        and result.frame_options.upper() == "DENY"
    )


def react_assets(page: CloudPage) -> dict[str, str]:
    return {path: match[1] for path in page.asset_paths if (match := REACT_ASSET.fullmatch(path))}


def is_react_page(result: Result) -> bool:
    if not is_uncached_html(result):
        return False
    page = parse_page(result)
    return (
        "root" in page.fields
        and "sign-in" not in page.fields
        and set(react_assets(page).values()) == REACT_ASSET_TYPES.keys()
    )


def is_legacy_page(result: Result) -> bool:
    if not is_uncached_html(result):
        return False
    page = parse_page(result)
    return {"sign-in", "onboarding", "platform-shell"} <= page.fields and LEGACY_ASSETS.keys() <= page.asset_paths


def is_cloud_health(result: Result) -> bool:
    payload = result.json()
    return payload.get("status") == "ok" and payload.get("authentication") == "supabase"


def run(origin: str, timeout: float) -> int:
    opener = build_opener(NoRedirect())
    failures = 0

    def check(path, status, predicate=None, *, method="GET"):
        nonlocal failures
        label = f"{method} {path}"
        try:
            response = fetch(opener, origin, path, timeout, method)
            if response.status != status:
                reason = f"expected HTTP {status}, received HTTP {response.status}"
            elif predicate and not predicate(response):
                reason = "unexpected response content or headers"
            else:
                print(f"PASS {label}")
                return response
        except (OSError, HTTPException, ValueError):
            reason = "request failed or response exceeded the size limit"
        failures += 1
        print(f"FAIL {label} ({reason})")

    check("/api/health", 200, is_cloud_health)
    check("/api/ready", 200, lambda r: r.json().get("status") == "ready")
    entry = check("/", 200, is_react_page)
    for path in ("/loads", "/platform"):
        check(path, 200, lambda r: is_react_page(r) and (entry is None or r.body == entry.body))
    check("/legacy/", 200, is_legacy_page)
    check("/app/loads", 307, lambda r: r.location == "/loads")
    check("/web-assets/missing.js", 404, lambda r: r.media_type == "application/json")
    if entry:
        for path, extension in sorted(react_assets(parse_page(entry)).items()):
            check(path, 200, lambda r: r.media_type in REACT_ASSET_TYPES[extension] and bool(r.body))
    check("/api/auth/config", 200, lambda r: "no-store" in r.cache_control.lower() and bool(r.json().get("publishable_key")))
    check("/api/carrier/v1/auth/config", 200, lambda r: "no-store" in r.cache_control.lower()
          and r.json().get("email_verification_required") is True)
    for path in ("/api/auth/me", "/api/cloud/platform/context", "/api/cloud/platform/agencies",
                 "/api/cloud/loads", "/api/cloud/invoices", "/api/carrier/v1/workspaces",
                 "/api/carrier/v1/dashboard"):
        check(path, 401, lambda r: r.media_type == "application/json")
    for path in (
        f"/api/cloud/invoices/{UNASSIGNED_ID}/pdf",
        f"/api/cloud/loads/{UNASSIGNED_ID}/pod/{UNASSIGNED_ID}/download",
        f"/api/carrier/v1/invoices/{UNASSIGNED_ID}/pdf",
    ):
        check(path, 401, lambda r: r.media_type == "application/json")
    check("/api/cloud/platform/agency-search", 401, method="POST")
    check("/api/loads", 503)
    for path in ("/docs", "/openapi.json"):
        check(path, 404)
    for path, media_types in LEGACY_ASSETS.items():
        check(path, 200, lambda r: r.media_type in media_types and bool(r.body))

    if failures:
        print(f"{failures} cloud deployment checks failed.")
    else:
        print("Cloud deployment checks passed. Authenticated workflows require separate staging verification.")
    return int(failures > 0)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin", type=parse_origin, help="HTTPS origin or HTTP loopback origin")
    parser.add_argument("--timeout", type=float, default=5, help="per-request timeout in seconds (default 5)")
    args = parser.parse_args()
    if not math.isfinite(args.timeout) or args.timeout <= 0:
        parser.error("--timeout must be a positive number of seconds")
    return run(args.origin, args.timeout)


if __name__ == "__main__":
    raise SystemExit(main())
