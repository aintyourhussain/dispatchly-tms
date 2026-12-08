"""Exercise the actual FastAPI routers and gateway against a mocked Supabase."""

import json
import os
import sys
from pathlib import Path
from unittest.mock import patch
from uuid import UUID

import httpx
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
os.environ["DISPATCHLY_AUTH_MODE"] = "supabase"
from app import app


AGENCY, OTHER_AGENCY, CARRIER, OTHER_CARRIER, OWNER, MANAGER, DRIVER, USER = (
    str(UUID(int=value)) for value in range(1, 9)
)
PORTAL = "/api/carrier/v1"
TMS = f"/api/cloud/carriers/{CARRIER}/app-access"
EMAIL = "carrier@example.invalid"
IDENTITIES = {
    "owner": (OWNER, "owner"), "manager": (MANAGER, "manager"), "dispatcher": (DRIVER, "dispatcher"),
    "carrier": (USER, None), "unconfirmed": (USER, None), "anonymous": (USER, None),
}

grants = set()
events = []
unavailable = set()
upstream_errors = {}


def headers(token, agency=AGENCY, carrier=CARRIER):
    return {"Authorization": f"Bearer {token}", "X-Agency-Id": agency, "X-Carrier-Id": carrier}


def response(status, payload):
    return httpx.Response(status, json=payload)


def provider(request):
    assert request.headers["apikey"] == "sb_publishable_carrier_test"
    token = request.headers["Authorization"].split()[1]
    identity = IDENTITIES.get(token)
    if identity is None:
        return response(401, {"message": "internal auth detail"})
    uid, role = identity
    path = request.url.path
    if path == "/auth/v1/user":
        return response(200, {
            "id": uid, "email": EMAIL,
            "email_confirmed_at": None if token == "unconfirmed" else "2026-01-01T00:00:00Z",
            "is_anonymous": token == "anonymous",
        })
    if path == "/rest/v1/agency_members":
        return response(200, [{"agency_id": AGENCY, "role": role, "status": "active"}] if role else [])
    if path == "/rest/v1/agencies":
        return response(200, [{"id": AGENCY, "name": "Dispatch", "status": "active"}] if role else [])
    name = path.split("/")[-1]
    body = json.loads(request.content)
    if name in upstream_errors:
        return response(404, {"code": upstream_errors[name], "message": "private provider details"})
    if name == "dispatchly_carrier_app_workspaces":
        assert body == {}
        workspaces = [{"agency_id": a, "agency_name": "Dispatch", "carrier_id": c, "carrier_name": "Carrier"}
                      for a, c in sorted(grants - unavailable)] if token == "carrier" else []
        return response(200, {"workspaces": workspaces})
    pair = (body["p_agency"], body["p_carrier"])
    if name == "dispatchly_carrier_app_workspace":
        return response(200, True) if token == "carrier" and pair in grants - unavailable else response(
            403, {"code": "42501", "message": "internal SQL detail"}
        )
    assert role in {"owner", "manager"} and pair == (AGENCY, CARRIER)
    if name == "dispatchly_carrier_app_access_grant":
        if body["p_email"] != EMAIL:
            return response(400, {"code": "P0002", "message": "internal SQL detail"})
        if pair not in grants:
            grants.add(pair)
            events.append({"action": "granted", "user_id": USER})
    if name == "dispatchly_carrier_app_access_revoke":
        assert body["p_user"] == USER
        if pair in grants:
            grants.remove(pair)
            events.append({"action": "revoked", "user_id": USER})
    return response(200, {"accounts": [{"user_id": USER, "status": "active" if pair in grants else "revoked"}],
                          "history": list(events)})


real_async_client = httpx.AsyncClient
with patch.dict(os.environ, {
    "DISPATCHLY_AUTH_MODE": "supabase",
    "SUPABASE_URL": "https://carrier-demo.example.invalid",
    "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_carrier_test",
    "DISPATCHLY_ENV": "development",
}), patch.object(httpx, "AsyncClient", side_effect=lambda **kwargs: real_async_client(
    transport=httpx.MockTransport(provider), **kwargs
)), TestClient(app) as client:
    config = client.get(f"{PORTAL}/auth/config")
    assert config.status_code == 200 and "no-store" in config.headers["Cache-Control"]
    assert config.json()["email_verification_required"] is True
    assert client.get(f"{PORTAL}/workspaces").status_code == 401
    assert client.get(f"{PORTAL}/workspaces", headers=headers("invalid")).status_code == 401
    assert client.get(f"{PORTAL}/workspaces", headers=headers("anonymous")).status_code == 401
    assert client.get(f"{PORTAL}/workspaces", headers=headers("unconfirmed")).status_code == 403
    assert client.get(f"{PORTAL}/workspaces", headers=headers("carrier")).json() == {"workspaces": []}
    assert client.get(f"{PORTAL}/workspace", headers={"Authorization": "Bearer carrier"}).status_code == 400
    assert client.get(f"{PORTAL}/workspace", headers=headers("carrier")).status_code == 403
    with patch.dict(upstream_errors, {
        "dispatchly_carrier_app_access_list": "PGRST202",
        "dispatchly_carrier_app_access_grant": "PGRST202",
        "dispatchly_carrier_app_access_revoke": "PGRST202",
        "dispatchly_carrier_app_workspaces": "PGRST202",
    }):
        staff = headers("owner")
        for result in (
            client.get(TMS, headers=staff),
            client.post(TMS, headers=staff, json={"email": EMAIL}),
            client.delete(f"{TMS}/{USER}", headers=staff),
        ):
            assert result.status_code == 503
            detail = result.json()["detail"]
            assert detail["code"] == "carrier_app_access_setup_incomplete"
            assert "Carrier App Access migration" in detail["message"]
            assert "private provider details" not in result.text
        result = client.get(f"{PORTAL}/workspaces", headers=headers("carrier"))
        assert result.status_code == 503
        assert result.json()["detail"] == "Carrier database operation unavailable"
    for token in ("carrier", "dispatcher"):
        assert client.get(TMS, headers=headers(token)).status_code == 403
        assert client.post(TMS, headers=headers(token), json={"email": EMAIL}).status_code == 403
        assert client.delete(f"{TMS}/{USER}", headers=headers(token)).status_code == 403
    assert client.get("/api/cloud/loads", headers=headers("carrier")).status_code == 403
    assert client.post(TMS, headers=headers("owner"), json={"email": "bad"}).status_code == 422
    assert client.post(TMS, headers=headers("owner"), json={"email": EMAIL, "role": "owner"}).status_code == 422
    unknown = client.post(TMS, headers=headers("owner"), json={"email": "other@example.invalid"})
    assert unknown.status_code == 404 and "internal SQL detail" not in unknown.text
    assert client.post(TMS, headers=headers("owner"), json={"email": EMAIL.upper()}).status_code == 200
    assert client.post(TMS, headers=headers("manager"), json={"email": EMAIL}).json()["history"] == [
        {"action": "granted", "user_id": USER}
    ]
    assert client.get(TMS, headers=headers("manager")).json()["accounts"][0]["status"] == "active"
    assert client.get(f"{PORTAL}/workspace", headers=headers("carrier")).json() == {
        "agency_id": AGENCY, "carrier_id": CARRIER,
    }
    assert client.get(f"{PORTAL}/workspace", headers=headers("carrier", agency=OTHER_AGENCY)).status_code == 403
    assert client.get(f"{PORTAL}/workspace", headers=headers("carrier", carrier=OTHER_CARRIER)).status_code == 403
    assert client.get(f"{PORTAL}/workspace", headers=headers("owner")).status_code == 403
    grants.add((OTHER_AGENCY, CARRIER))
    assert len(client.get(f"{PORTAL}/workspaces", headers=headers("carrier")).json()["workspaces"]) == 2
    unavailable.add((AGENCY, CARRIER))
    assert client.get(f"{PORTAL}/workspace", headers=headers("carrier")).status_code == 403
    assert client.get(f"{PORTAL}/workspace", headers=headers("carrier", agency=OTHER_AGENCY)).status_code == 200
    unavailable.clear()
    result = client.delete(f"{TMS}/{USER}", headers=headers("manager"))
    assert result.status_code == 200 and result.json()["history"][-1]["action"] == "revoked"
    assert client.get(f"{PORTAL}/workspace", headers=headers("carrier")).status_code == 403
    with patch.dict(os.environ, {"DISPATCHLY_AUTH_MODE": "local"}):
        assert client.get(f"{PORTAL}/auth/config").status_code == 404

print("PASS carrier Auth boundary, grant/revoke HTTP flow, role/agency/carrier gates, and SQLite mode isolation")
