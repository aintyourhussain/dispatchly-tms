"""Exercise the compiled React app served by the real FastAPI routes.

Supabase Auth and hosted business responses are fixtures. No live writes.
"""
import json
import os
import sys
from datetime import date, timedelta
from email.parser import BytesParser
from email.policy import default as email_policy
from pathlib import Path
from urllib.parse import parse_qs, urlparse

from fastapi.testclient import TestClient
from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
os.environ.update(DISPATCHLY_ENV="development", DISPATCHLY_AUTH_MODE="supabase")
from app import app

BASE = "https://dispatchly.test"
PROVIDER = "https://auth.dispatchly.test"
A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
U = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
C = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
BROKER = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
LOAD = "ffffffff-ffff-4fff-8fff-ffffffffffff"
INVOICE = "11111111-1111-4111-8111-111111111111"
DELIVERED = "22222222-2222-4222-8222-222222222222"
DOCUMENT = "33333333-3333-4333-8333-333333333333"
agencies = [{"id": A, "name": "Meridian Dispatch", "role": "owner"},
            {"id": B, "name": "Atlas Dispatch", "role": "viewer"}]
state = {"platform": False, "onboarding": False, "pending": False, "invoice_created": False}
loads = [{
    "id": DELIVERED, "carrier_id": C, "broker_id": BROKER, "load_number": "MD-1842",
    "origin": "Fresno, CA", "destination": "Phoenix, AZ", "status": "delivered", "pod_status": "uploaded",
    "pickup_date": "2026-11-23", "delivery_date": "2026-11-24", "gross_cents": 264500,
}]
checks = []
mobile_accounts = []
platform_agencies = [
    {"id": A, "name": "Meridian Dispatch", "owner_emails": ["owner@dispatchly.test"], "status": "active",
     "review_status": "approved", "subscription_status": "active", "plan_name": "Operations", "monthly_cents": 19900,
     "access_until": "2027-01-01T00:00:00Z", "created_at": "2026-10-05", "member_count": 12, "entitled": True, "revision": 1},
    {"id": B, "name": "Atlas Dispatch", "owner_emails": ["atlas@dispatchly.test"], "status": "suspended",
     "review_status": "pending", "subscription_status": "none", "plan_name": None, "monthly_cents": 0,
     "access_until": None, "created_at": "2026-11-28", "member_count": 1, "entitled": False, "revision": 0},
]
platform_receipts = []
invoice = {"id": INVOICE, "agency_id": A, "carrier_id": C, "invoice_number": None,
           "status": "draft", "period_start": "2026-11-16", "period_end": "2026-11-22",
           "total_gross_cents": 150000, "fee_cents": 9000, "recorded_payment_cents": None}


def handle(route, client):
    url = urlparse(route.request.url)
    path, method = url.path, route.request.method
    headers = route.request.headers
    agency = headers.get("x-agency-id")
    if method == "OPTIONS":
        return route.fulfill(status=204, headers={
            "Access-Control-Allow-Origin": BASE, "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
            "Access-Control-Allow-Headers": "authorization,apikey,content-type",
        })
    status = 200
    if path == "/auth/v1/token":
        metadata = {"full_name": "Platform Administrator" if state["platform"] else "Morgan Rivera"}
        result = {"access_token": "mock-access", "refresh_token": "mock-refresh", "expires_in": 3600,
                  "user": {"id": U, "email": "owner@dispatchly.test", "user_metadata": metadata}}
    elif path == "/auth/v1/logout":
        state["logout_calls"] = state.get("logout_calls", 0) + 1
        assert url.query == "scope=local"
        result = {}
        if state.get("logout_unavailable"):
            status = 503
    elif path == "/auth/v1/verify":
        assert json.loads(route.request.post_data)["type"] == "invite"
        result = {"access_token":"employee-setup-token","user":{"id":U,"email":"employee@dispatchly.test",
                  "user_metadata":{"dispatchly_employee_code":"a"*64}}}
    elif path == "/auth/v1/user" and method == "PUT":
        assert headers["authorization"] == "Bearer employee-setup-token"
        state["employee_password_set"] = True
        result = {}
    elif path == "/api/auth/config":
        result = {"url": PROVIDER, "publishable_key": "mock-public", "password_recovery": True}
    elif path == "/api/cloud/platform/context":
        if state.get("workspace_setup_incomplete"):
            return route.fulfill(status=503, json={"detail": "Workspace setup incomplete. Contact the platform administrator."})
        memberships = [{**item, "accessible": True} for item in agencies]
        if state["onboarding"]:
            memberships = [{"id": A, "name": "Meridian Dispatch", "accessible": False,
                            "review_status": "pending", "membership_status": "active"}] if state["pending"] else []
        result = {"platform_admin": state["platform"], "memberships": memberships}
    elif path == "/api/auth/me":
        result = {"user_id": U, "email": "owner@dispatchly.test", "agencies": agencies}
    elif path == "/api/cloud/onboarding/agency":
        state["pending"] = True
        result = {"agency_id": A, "review_status": "pending"}
    elif path == "/api/cloud/onboarding/accept":
        assert state.get("employee_password_set") and headers["authorization"] == "Bearer employee-setup-token"
        assert json.loads(route.request.post_data) == {"code":"a"*64}
        result = {"agency_id":A}
    elif path == "/api/auth/agency-check":
        checks.append(agency)
        result = {"agency": next(item for item in agencies if item["id"] == agency), "user_id": U}
    elif path == "/api/cloud/carriers":
        assert agency == A
        result = [{"carrier_id": C, "status": "active", "fee_type": "percentage", "fee_bps": 600,
                   "carrier": {"id": C, "legal_name": "Meridian Freight", "usdot": "1234", "mc": "4321"}}]
    elif path.startswith(f"/api/cloud/carriers/{C}/app-access"):
        assert agency == A
        if state.get("mobile_access_unavailable"):
            return route.fulfill(status=503, json={"detail": {
                "code": "carrier_app_access_setup_incomplete",
            }})
        if method == "POST":
            email = json.loads(route.request.post_data)["email"]
            mobile_accounts.append({"user_id": U, "email": email, "status": "active", "granted_at": "2026-11-25T12:00:00Z"})
        if method == "DELETE":
            mobile_accounts[0]["status"] = "revoked"
        result = {"accounts": mobile_accounts, "history": []}
    elif path == "/api/cloud/brokers":
        result = [{"id": BROKER, "name": "Example Brokerage", "mc": "2345", "email": None, "phone": None}]
    elif path == "/api/cloud/rate-confirmation/extract":
        assert agency == A and headers["x-ai-consent"] == "yes"
        existing = state.get("match_existing_broker")
        result = {"fields":{"load_number":"MD 1900","origin":"Denver, CO","destination":"Wichita, KS",
                     "pickup_date":"2026-11-26","delivery_date":"2026-11-27","gross_usd":"1800.00",
                     "carrier_mc":None if existing else "4321","carrier_name":"Meridian Freight" if existing else "Document carrier name",
                     "broker_name":"Example Brokerage" if existing else "Summit Logistics",
                     "broker_mc":"2345" if existing else "99100","commodity":"Machinery"},
                  "warnings":[],"additional_stops":[],"review_required":True}
    elif path == "/api/cloud/loads/import-with-document":
        content_type = headers["content-type"]
        message = BytesParser(policy=email_policy).parsebytes(
            f"Content-Type: {content_type}\r\n\r\n".encode() + route.request.post_data_buffer)
        parts = {part.get_param("name", header="content-disposition"): part for part in message.iter_parts()}
        body = json.loads(parts["draft"].get_payload(decode=True))
        assert parts["document"].get_filename() == "rate.pdf" and parts["document"].get_payload(decode=True) == b"fixture"
        assert agency == A and body["reviewed"] is True
        if state.get("match_existing_broker"):
            assert body["broker_id"] == BROKER and "new_broker" not in body
        else:
            assert body["broker_id"] is None and body["new_broker"]["name"] == "Summit Logistics"
        assert body["carrier_id"] == C and body["gross_cents"] == 180000
        result, status = {"id":LOAD,"agency_id":A}, 201
    elif path == "/api/cloud/loads":
        assert agency == A
        if method == "POST":
            body = json.loads(route.request.post_data)
            assert body["carrier_id"] == C and body["broker_id"] == BROKER and body["gross_cents"] == 150000
            loads.append({**body, "id": LOAD, "status": "booked", "pod_status": "pending"})
            result, status = {"id": LOAD, "agency_id": A}, 201
        else:
            result = loads
    elif path == "/api/cloud/dashboard":
        assert agency == A
        if state.get("dashboard_missing"):
            return route.fulfill(status=503, json={"detail": {"code": "agency_dashboard_setup_incomplete"}})
        tomorrow = (date.today() + timedelta(days=1)).isoformat()
        result = {"active_carriers": 24, "active_trucks": 38, "active_drivers": 41, "active_loads": 106,
                  "delivered_loads": 68, "pending_pods": 9, "awaiting_review": 3,
                  "pickups": [dict(loads[0], load_number="MD-1846", origin="Reno, NV", pickup_date=tomorrow)],
                  "deliveries": [dict(loads[0], load_number="MD-1845", delivery_date=tomorrow)], "activity": []}
    elif path == "/api/cloud/reports/billing":
        period = parse_qs(url.query)
        result = {"start": period["start"][0], "end": period["end"][0],
                  "rows": [{"carrier_name": "Meridian Freight", "issued_cents": "1583000", "recorded_cents": "1229000",
                            "outstanding_cents": "354000", "draft_cents": "42000", "unknown_balance_count": 0,
                            "draft_count": 2, "issued_count": 4, "paid_count": 12, "void_count": 0}],
                  "loads": {"delivered_gross_cents": "21478000", "total": 84, "delivered": 68, "pod_verified": 59}}
    elif path == f"/api/cloud/loads/{DELIVERED}/pod":
        assert agency == A
        result = [{"id": DOCUMENT, "filename": "signed-delivery.pdf", "mime_type": "application/pdf",
                   "pod_state": loads[0]["pod_status"], "uploaded_at": "2026-11-24T17:00:00Z", "rejection_reason": None}]
    elif path == f"/api/cloud/loads/{DELIVERED}/events":
        assert agency == A
        result = []
    elif path == f"/api/cloud/loads/{DELIVERED}/pod/{DOCUMENT}/verify":
        assert agency == A and method == "POST"
        loads[0]["pod_status"] = "verified"
        result = {}
    elif path == "/api/cloud/billing/preview":
        assert agency == A and method == "GET"
        selection = {key: values[0] for key, values in parse_qs(url.query).items()}
        assert selection == {"carrier_id": C, "period_start": "2026-11-16", "period_end": "2026-11-22"}
        result = {**selection, "agency_id": A, "preview_only": True, "can_create": True,
                  "total_gross_cents": 150000, "fee_cents": 9000, "fee_type": "percentage",
                  "fee_bps": 600, "weekly_fee_cents": 0, "excluded_loads": [], "blocked_loads": [],
                  "lines": [{"load_number": "MD-1826", "delivery_date": "2026-11-19", "origin": "Denver, CO",
                             "destination": "Wichita, KS", "gross_cents": 150000, "fee_cents": 9000}]}
    elif path == "/api/cloud/invoices":
        assert agency == A
        if method == "POST":
            selection = json.loads(route.request.post_data)
            assert selection == {key: invoice[key] for key in ("carrier_id", "period_start", "period_end")}
            state["invoice_created"] = True
            result, status = invoice, 201
        else:
            result = [invoice] if state["invoice_created"] else []
    elif path == f"/api/cloud/invoices/{INVOICE}/issue":
        assert method == "POST" and agency == A
        invoice.update(status="issued", invoice_number="INV-2026-000001", recorded_payment_cents=0)
        result = invoice
    elif path == f"/api/cloud/invoices/{INVOICE}/payments":
        assert agency == A
        if method == "POST":
            body = json.loads(route.request.post_data)
            assert body["amount_cents"] == 3000 and body["request_id"]
            invoice["recorded_payment_cents"] = body["amount_cents"]
        result = {**invoice, "outstanding_cents": 9000 - invoice["recorded_payment_cents"], "payments": []}
    elif path == f"/api/cloud/invoices/{INVOICE}/pdf":
        assert agency == A
        return route.fulfill(status=200, content_type="application/pdf", body=b"%PDF-1.4\n%%EOF")
    elif path in ("/api/cloud/settings/team", "/api/cloud/settings/employees") and method == "GET":
        result = {"members": [{"user_id": U, "email": "owner@dispatchly.test", "role": "owner", "status": "active",
                               "carrier_ids": []}], "invites": [], "events": []}
    elif path == "/api/cloud/settings/employees" and method == "POST":
        assert agency == A and json.loads(route.request.post_data)["role"] == "dispatcher"
        result, status = {"code":"a"*64}, 202
    elif path in ("/api/cloud/trucks", "/api/cloud/drivers", "/api/cloud/platform/plans"):
        result = {"plans": []} if path.endswith("/plans") else []
    elif path == "/api/cloud/platform/agency-search":
        assert state["platform"]
        query = json.loads(route.request.post_data)
        result = {"rows": [row for row in platform_agencies
                           if not query["review_status"] or row["review_status"] == query["review_status"]],
                  "next_cursor": None,
                  "summary": {"agencies": 2, "pending": 1, "active": 1, "blocked": 1,
                              "estimated_mrr_cents": "19900", "recorded_receipts_month_cents": "19900"}}
    elif path == f"/api/cloud/platform/agencies/{A}/receipts" and method == "POST":
        assert state["platform"]
        platform_receipts.append(json.loads(route.request.post_data))
        result = {"duplicate": False}
    elif path == f"/api/cloud/platform/agencies/{B}/change":
        assert state["platform"] and method == "POST"
        body = json.loads(route.request.post_data)
        assert body == {"revision": 0, "action": "approve", "reason": "Reviewed operating details"}
        platform_agencies[1].update(review_status="approved", status="active", subscription_status="trial",
                                    entitled=True, revision=1)
        result = {}
    elif path == f"/api/cloud/platform/agencies/{B}/history":
        assert state["platform"]
        result = {"applicants": [{"name": "Alex Morgan", "company": "Atlas Dispatch", "job_title": "Owner"}],
                  "events": [], "receipts": []}
    elif path == f"/api/cloud/platform/agencies/{A}/history":
        assert state["platform"]
        result = {"applicants": [], "events": [], "receipts": [
            {"id": "receipt-1", **item} for item in platform_receipts]}
    elif path == "/api/cities":
        result = {"results": []}
    elif path.startswith(("/api/", "/auth/")):
        status, result = 404, {"detail": "Not part of this fixture"}
    else:
        response = client.get(path, follow_redirects=False)
        forwarded = {name: response.headers[name] for name in ("content-type", "location") if name in response.headers}
        return route.fulfill(status=response.status_code, headers=forwarded, body=response.content)
    route.fulfill(status=status, json=result, headers={"Access-Control-Allow-Origin": BASE})


def login(page):
    page.get_by_label("Email address").fill("owner@dispatchly.test")
    page.get_by_label("Password", exact=True).fill("sample-test-password")
    page.locator('form button[type="submit"], form button:not([type])').filter(has_text="Sign in").click()


def open_sign_out(page):
    account = page.get_by_role("region", name="Signed-in account")
    if not account.is_visible():
        page.locator("button.mobile-toggle").click()
    account.get_by_role("button", name="Sign out", exact=True).click()
    return page.get_by_role("dialog", name="Sign out?")


def sign_out(page):
    open_sign_out(page).get_by_role("button", name="Sign out", exact=True).click()
    expect(page.get_by_role("heading", name="Sign in to Dispatchly")).to_be_visible()
    expect(page).to_have_url(BASE + "/")


def main():
    assert (ROOT / "frontend/dist/index.html").is_file(), "Run npm run build in frontend first"
    pictures = os.getenv("TMS_REACT_PREVIEW_DIR")
    with TestClient(app) as client, sync_playwright() as playwright:
        entry = client.get("/")
        assert entry.status_code == 200
        assert '<div id="root"></div>' in entry.text and '/web-assets/' in entry.text
        for path in ("/loads", "/platform"):
            direct = client.get(path)
            assert direct.status_code == 200 and direct.content == entry.content
        legacy = client.get("/legacy/")
        assert legacy.status_code == 200 and 'id="sign-in"' in legacy.text
        redirect = client.get("/app/loads", follow_redirects=False)
        assert redirect.status_code == 307 and redirect.headers["location"] == "/loads"
        for path in ("/web-assets/missing.js", "/unknown-page", "/api/cloud/unknown-route"):
            missing = client.get(path)
            assert missing.status_code == 404 and missing.headers["content-type"].startswith("application/json")
        for path in (
            "/api/carrier/v1/workspaces",
            f"/api/carrier/v1/invoices/{INVOICE}/pdf",
            f"/api/cloud/invoices/{INVOICE}/pdf",
            f"/api/cloud/loads/{LOAD}/pod/{INVOICE}/download",
        ):
            protected = client.get(path)
            assert protected.status_code == 401 and protected.headers["content-type"].startswith("application/json")
        executable = os.getenv("CHROMIUM_PATH")
        browser = playwright.chromium.launch(**({"executable_path": executable} if executable else {}), headless=True)
        page = browser.new_page(viewport={"width": 1440, "height": 950})
        page.set_default_timeout(8000)
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.route("**/*", lambda route: handle(route, client))

        def photo(name):
            if pictures:
                directory = Path(pictures)
                directory.mkdir(parents=True, exist_ok=True)
                page.screenshot(path=str(directory / f"{name}.png"), full_page=True)

        sign_in_heading = page.get_by_role("heading", name="Sign in to Dispatchly")
        page.goto(BASE + "/")
        expect(sign_in_heading).to_be_visible()
        photo("react-sign-in")
        page.goto(BASE + "/loads")
        expect(sign_in_heading).to_be_visible()
        state["workspace_setup_incomplete"] = True
        login(page)
        expect(page.get_by_role("alert")).to_have_text("Workspace setup incomplete. Contact the platform administrator.")
        expect(sign_in_heading).to_be_visible()
        state["workspace_setup_incomplete"] = False
        login(page)
        expect(page.get_by_role("heading", name="Loads", exact=True)).to_be_visible()
        # A hard refresh returns the same protected route. The in-memory session must sign in again.
        page.reload()
        expect(page).to_have_url(BASE + "/loads")
        expect(sign_in_heading).to_be_visible()
        login(page)
        expect(page.get_by_role("heading", name="Loads", exact=True)).to_be_visible()
        page.get_by_role("button", name="Create Load Manually").click()
        dialog = page.get_by_role("dialog")
        dialog.get_by_label("Load number").fill("QA-100")
        dialog.get_by_label("Carrier").select_option(C)
        dialog.get_by_label("Broker").select_option(BROKER)
        dialog.get_by_label("Gross freight (USD)").fill("1500")
        dialog.get_by_label("Pickup location").fill("Dallas, TX")
        dialog.get_by_label("Delivery location").fill("Atlanta, GA")
        dialog.get_by_label("Pickup date").fill("2026-11-26")
        dialog.get_by_label("Delivery date").fill("2026-11-27")
        dialog.get_by_role("button", name="Create load", exact=True).click()
        expect(page.get_by_role("button", name="View load QA-100")).to_be_visible()
        photo("react-loads")
        page.get_by_role("button", name="View load QA-100").click()
        details = page.get_by_role("dialog")
        expect(details.get_by_role("heading", name="Financial overview")).to_be_visible()
        for width in (320, 390, 1440):
            page.set_viewport_size({"width": width, "height": 900})
            details.get_by_text("More actions", exact=True).click()
            menu_bounds = details.locator(".load-action-items").bounding_box()
            drawer_bounds = details.bounding_box()
            assert menu_bounds and drawer_bounds
            assert drawer_bounds["x"] <= menu_bounds["x"]
            assert menu_bounds["x"] + menu_bounds["width"] <= min(width, drawer_bounds["x"] + drawer_bounds["width"])
            details.get_by_role("button", name="Edit load").click(trial=True)
            details.get_by_text("More actions", exact=True).click()
        page.set_viewport_size({"width": 1440, "height": 950})
        photo("load-details")
        page.keyboard.press("Escape")
        page.get_by_role("button", name="Import Rate Confirmation with AI").click()
        imported = page.get_by_role("dialog")
        imported.get_by_label("Rate confirmation").set_input_files({"name":"rate.pdf","mimeType":"application/pdf","buffer":b"fixture"})
        imported.get_by_role("checkbox", name="I authorize", exact=False).check()
        imported.get_by_role("button", name="Extract details").click()
        expect(imported.get_by_label("Broker name")).to_have_value("Summit Logistics")
        expect(imported.get_by_role("combobox", name="Carrier", exact=False)).to_have_value(C)
        photo("rate-confirmation-review")
        imported.get_by_role("checkbox", name="I reviewed", exact=False).check()
        imported.get_by_role("button", name="Create load", exact=True).click()
        expect(imported).to_have_count(0)
        state["match_existing_broker"] = True
        page.get_by_role("button", name="Import Rate Confirmation with AI").click()
        imported.get_by_label("Rate confirmation").set_input_files({"name":"rate.pdf","mimeType":"application/pdf","buffer":b"fixture"})
        imported.get_by_role("checkbox", name="I authorize", exact=False).check()
        imported.get_by_role("button", name="Extract details").click()
        expect(imported.get_by_text("Agency broker Example Brokerage", exact=False)).to_be_visible()
        expect(imported.get_by_role("combobox", name="Carrier", exact=False)).to_have_value(C)
        expect(imported.get_by_role("combobox", name="Broker", exact=False)).to_have_count(0)
        imported.get_by_role("checkbox", name="I reviewed", exact=False).check()
        imported.get_by_role("button", name="Create load", exact=True).click()
        expect(imported).to_have_count(0)
        state["match_existing_broker"] = False
        nav = page.get_by_role("navigation", name="Workspace")
        nav.get_by_role("link", name="Carriers", exact=True).click()
        expect(page.get_by_role("button", name="Meridian Freight", exact=True)).to_be_visible()
        photo("react-carriers")
        page.get_by_role("button", name="Meridian Freight", exact=True).click()
        expect(page.get_by_role("heading", name="Carrier overview")).to_be_visible()
        page.keyboard.press("Escape")
        state["mobile_access_unavailable"] = True
        page.get_by_role("button", name="Mobile App Access").click()
        expect(dialog.get_by_role("alert")).to_contain_text("Mobile App Access setup is incomplete.")
        expect(dialog.get_by_role("button", name="Grant access")).to_be_disabled()
        state["mobile_access_unavailable"] = False
        dialog.get_by_role("button", name="Try again").click()
        expect(dialog.get_by_role("button", name="Grant access")).to_be_enabled()
        dialog.get_by_label("Verified carrier email").fill("driver@dispatchly.test")
        page.once("dialog", lambda confirmation: confirmation.accept())
        dialog.get_by_role("button", name="Grant access").click()
        expect(dialog.get_by_text("driver@dispatchly.test", exact=True)).to_be_visible()
        page.once("dialog", lambda confirmation: confirmation.accept())
        dialog.get_by_role("button", name="Revoke access for driver@dispatchly.test").click()
        expect(dialog.get_by_text("Revoked", exact=False).first).to_be_visible()
        page.keyboard.press("Escape")
        expect(dialog).to_have_count(0)
        nav.get_by_role("link", name="Billing & Invoices").click()
        weekly = page.locator("#weekly-billing")
        weekly.get_by_role("combobox").select_option(C)
        weekly.get_by_label("Period start").fill("2026-11-16")
        weekly.get_by_role("button", name="Preview billing").click()
        expect(weekly.get_by_text("MD-1826", exact=True)).to_be_visible()
        photo("react-billing-preview")
        weekly.get_by_role("button", name="Create draft invoice").click()
        expect(page.get_by_text("Draft created for $90.00.", exact=True)).to_be_visible()
        page.get_by_role("button", name="Issue", exact=True).click()
        dialog.get_by_role("button", name="Issue invoice", exact=True).click()
        expect(page.get_by_text("INV-2026-000001", exact=True)).to_be_visible()
        page.get_by_role("button", name="Record payment", exact=True).click()
        dialog.get_by_label("Amount received (USD)").fill("30.00")
        dialog.get_by_role("button", name="Record payment", exact=True).click()
        expect(page.get_by_text("Partially Paid", exact=True).last).to_be_visible()
        with page.expect_download() as download:
            page.get_by_role("button", name="PDF", exact=True).click()
        assert download.value.suggested_filename.endswith(".pdf")
        photo("react-billing")
        for screen in ("Brokers", "Fleet Management", "Drivers", "Reports & Analytics", "Team Management", "Settings"):
            nav.get_by_role("link", name=screen, exact=True).click()
            expect(page.get_by_role("heading", name=screen, exact=True)).to_be_visible()
            for width in (1024, 390):
                page.set_viewport_size({"width": width, "height": 900})
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), (screen, width)
            page.set_viewport_size({"width": 1440, "height": 950})
            if screen == "Reports & Analytics":
                expect(page.get_by_role("heading", name="Carrier breakdown")).to_be_visible()
                with page.expect_download() as export:
                    page.get_by_role("button", name="Export CSV").click()
                assert export.value.suggested_filename.endswith(".csv")
                photo("react-reports")
            if screen == "Team Management":
                page.get_by_role("button", name="+ Add Employee").click()
                employee = page.get_by_role("dialog")
                employee.get_by_label("Full name").fill("Alex Morgan")
                employee.get_by_label("Email", exact=True).fill("employee@dispatchly.test")
                photo("employee-management")
                employee.get_by_role("button", name="Request account setup").click()
                expect(employee.get_by_label("Invitation code")).to_have_value("a"*64)
                page.keyboard.press("Escape")
        state["dashboard_missing"] = True
        page.get_by_role("navigation", name="Workspace").get_by_role("link", name="Dashboard").click()
        expect(page.get_by_text("Operations totals need a database setup update.", exact=False)).to_be_visible()
        expect(page.get_by_role("heading", name="Recent loads")).to_be_visible()
        expect(page.get_by_role("link", name="Active loads 106")).to_have_count(0)
        state["dashboard_missing"] = False
        page.get_by_role("button", name="Retry operations totals").click()
        expect(page.get_by_role("link", name="Active loads 106")).to_be_visible()
        expect(page.get_by_text("$214,780.00", exact=True)).to_be_visible()
        photo("react-dashboard")
        page.get_by_role("link", name="New load", exact=True).click()
        expect(page.get_by_role("dialog", name="Create load manually")).to_be_visible()
        page.keyboard.press("Escape")
        nav.get_by_role("link", name="Dashboard").click()
        page.get_by_role("link", name="PODs awaiting review").click()
        expect(page.get_by_label("POD status")).to_have_value("uploaded")
        expect(page.get_by_text("MD-1842", exact=True)).to_be_visible()
        page.get_by_role("button", name="Manage POD").click()
        expect(page.get_by_text("signed-delivery.pdf")).to_be_visible()
        page.get_by_role("button", name="Verify", exact=True).click()
        page.get_by_role("button", name="Confirm verification").click()
        expect(page.get_by_text("Proof of delivery verified.")).to_be_visible()
        page.keyboard.press("Escape")
        page.get_by_label("Select agency").select_option(B)
        expect(page.get_by_role("heading", name="Your agency workspace")).to_be_visible()
        expect(page.get_by_text("QA-100")).to_have_count(0)
        expect(page.get_by_role("navigation").get_by_role("link", name="Billing & Invoices")).to_have_count(0)
        assert A in checks and B in checks
        page.get_by_label("Select agency").select_option(A)
        expect(page.get_by_role("link", name="Active loads 106")).to_be_visible()
        for width in (1920, 1440, 1280, 1024):
            page.set_viewport_size({"width": width, "height": 950})
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
        page.set_viewport_size({"width": 768, "height": 950})
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        photo("react-tablet")
        page.set_viewport_size({"width": 390, "height": 844})
        page.get_by_role("button", name="Workspace menu").click()
        expect(page.get_by_role("navigation").get_by_role("link", name="POD Management")).to_be_visible()
        page.get_by_role("navigation").get_by_role("link", name="POD Management").click()
        expect(page.get_by_role("heading", name="POD Management", exact=True)).to_be_visible()
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        photo("react-mobile-pod")
        dialog = open_sign_out(page)
        page.keyboard.press("Escape")
        expect(dialog).to_have_count(0)
        account = page.get_by_role("region", name="Signed-in account")
        expect(account.get_by_text("Morgan Rivera", exact=True)).to_be_visible()
        expect(account.get_by_text("owner@dispatchly.test", exact=True)).to_be_visible()
        expect(account.locator(".sidebar-account-avatar")).to_have_text("MR")
        state["logout_unavailable"] = True
        dialog = open_sign_out(page)
        calls_before = state.get("logout_calls", 0)
        dialog.get_by_role("button", name="Sign out", exact=True).evaluate("(button) => { button.click(); button.click() }")
        expect(dialog.get_by_role("alert")).to_contain_text("Sign-out could not be confirmed")
        assert state["logout_calls"] == calls_before + 1
        state["logout_unavailable"] = False
        dialog.get_by_role("button", name="Sign out", exact=True).click()
        expect(page).to_have_url(BASE + "/")
        expect(page.get_by_role("heading", name="Sign in to Dispatchly")).to_be_visible()

        page.set_viewport_size({"width": 1440, "height": 950})
        page.goto(BASE + "/platform?view=applications")
        login(page)
        expect(page).to_have_url(BASE + "/dashboard")
        expect(page.get_by_role("navigation", name="Platform navigation")).to_have_count(0)
        sign_out(page)

        state["onboarding"] = True
        login(page)
        page.get_by_label("Agency name").fill("Meridian Dispatch")
        page.get_by_role("button", name="Submit application").click()
        expect(page.get_by_text("Pending approval", exact=False).first).to_be_visible()
        photo("react-onboarding")

        state.update(platform=True, onboarding=False)
        page.set_viewport_size({"width": 1440, "height": 950})
        page.goto(BASE + "/platform")
        login(page)
        expect(page.get_by_role("heading", name="Platform Administration")).to_be_visible()
        account = page.get_by_role("region", name="Signed-in account")
        expect(account.get_by_text("Platform Administrator", exact=True)).to_be_visible()
        expect(account.locator(".sidebar-account-avatar")).to_have_text("PA")
        expect(page.get_by_role("heading", name="Subscription finances")).to_be_visible()
        photo("react-platform")
        platform_nav = page.get_by_role("navigation", name="Platform navigation")
        platform_nav.get_by_role("link", name="Applications").click()
        expect(page.get_by_role("heading", name="Application queue")).to_be_visible()
        expect(page.get_by_label("Review status")).to_have_value("pending")
        page.get_by_role("button", name="Review application").click()
        expect(page.get_by_label("Action")).to_have_value("approve")
        expect(page.get_by_text("Alex Morgan", exact=True)).to_be_visible()
        photo("react-platform-review")
        page.keyboard.press("Escape")
        photo("react-platform-applications")
        page.get_by_role("button", name="Review application").click()
        page.get_by_label("Reason").fill("Reviewed operating details")
        page.get_by_role("button", name="Confirm change").click()
        expect(page.get_by_text("Agency updated.", exact=True)).to_be_visible()
        expect(page.get_by_text("No agencies match these filters.")).to_be_visible()
        platform_nav.get_by_role("link", name="Subscriptions").click()
        expect(page.get_by_role("heading", name="Agency subscriptions")).to_be_visible()
        agency = page.get_by_role("row").filter(has_text="Meridian Dispatch")
        agency.get_by_role("button", name="Record payment").click()
        payment = page.get_by_role("dialog")
        payment.get_by_label("Payment reference").fill("arctic-receipt-001")
        payment.get_by_label("Amount received (USD)").fill("199.25")
        payment.get_by_role("button", name="Record payment").click()
        expect(page.get_by_text("Payment recorded.", exact=True)).to_be_visible()
        assert platform_receipts[-1]["amount_cents"] == 19925
        agency.get_by_role("button", name="Activity").click()
        expect(page.get_by_role("dialog").get_by_text("$199.25", exact=True)).to_be_visible()
        page.keyboard.press("Escape")
        page.set_viewport_size({"width": 390, "height": 844})
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        photo("react-mobile-platform")
        setup = browser.new_page()
        setup.route("**/*", lambda route: handle(route, client))
        setup.goto(BASE + "/#employee_setup=example-employee-link-token")
        setup.get_by_label("New password", exact=True).fill("sample-test-password")
        setup.get_by_label("Confirm new password").fill("sample-test-password")
        setup.get_by_role("button", name="Set password and activate").click()
        expect(setup.get_by_text("Agency access activated.", exact=False)).to_be_visible()
        setup.close()
        assert not errors, errors
        print("PASS compiled FastAPI root and direct routes, refresh, legacy backup, protected API routes, and browser workflows using fixtures")
        browser.close()


if __name__ == "__main__":
    main()
