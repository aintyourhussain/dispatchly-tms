"""Agency-scoped truck route planning for an existing saved load."""

import asyncio
import os
from uuid import UUID

import httpx
from fastapi import APIRouter, HTTPException, Request
from pydantic import Field

import auth_client
from cloud_load_write import require_cloud_mode
from supabase_http import supabase_client
from truck_routing import HereRouting, Input, Plan, RoutingError, RoutingProvider


router = APIRouter(prefix="/api/cloud/loads", tags=["Truck Navigation"])
ROLES = {"owner", "manager", "dispatcher"}


class AddressSearch(Input):
    query: str = Field(min_length=5, max_length=250)


async def load_scope(request: Request, load_id: UUID) -> tuple[str, str]:
    require_cloud_mode()
    context = await auth_client.authorized_agency(request, ROLES)
    agency_id = context["agency"]["id"]
    token = request.headers["authorization"].split(" ", 1)[1].strip()
    rows = await auth_client._supabase_get("/rest/v1/loads", token, {
        "select": "id,agency_id",
        "agency_id": f"eq.{agency_id}",
        "id": f"eq.{load_id}",
        "limit": "1",
    })
    if not isinstance(rows, list):
        raise HTTPException(503, "Load access could not be confirmed")
    if not rows or rows[0] != {"id": str(load_id), "agency_id": agency_id}:
        raise HTTPException(404, "Load unavailable")
    return agency_id, token


def routing_key() -> str:
    key = os.getenv("DISPATCHLY_HERE_API_KEY", "").strip()
    if os.getenv("DISPATCHLY_NAVIGATION_PROVIDER") != "here" or not key:
        raise HTTPException(503, {"code": "navigation_disabled",
                                  "message": "Truck route planning is unavailable for this deployment."})
    return key


async def reserve_requests(agency: str, token: str, units: int) -> None:
    url, key = auth_client.supabase_settings()
    try:
        async with supabase_client(5) as client:
            response = await client.post(f"{url}/rest/v1/rpc/dispatchly_navigation_quota", json={
                "p_agency_id": agency, "p_units": units,
            }, headers={"apikey": key, "Authorization": f"Bearer {token}"})
        if response.status_code in (401, 403):
            raise HTTPException(response.status_code, "Route planning access denied")
        response.raise_for_status()
        allowed = response.json()
    except (httpx.HTTPError, ValueError):
        raise HTTPException(503, {"code": "navigation_quota_unavailable",
                                  "message": "Navigation usage could not be checked."}) from None
    if allowed is False:
        raise HTTPException(429, {"code": "navigation_quota_exceeded",
                                  "message": "Your agency has reached its daily navigation request limit."})
    if allowed is not True:
        raise HTTPException(503, "Navigation usage could not be checked")


async def plan_legs(provider: RoutingProvider, plan: Plan) -> dict:
    loaded = provider.routes(plan.pickup, plan.delivery, plan.via, plan.loaded_truck, plan.alternatives, plan.include_tolls)
    if plan.deadhead_origin is None or plan.deadhead_truck is None:
        return {"provider": provider.name, "loaded": await loaded, "deadhead": None}
    deadhead = provider.routes(plan.deadhead_origin, plan.pickup, [], plan.deadhead_truck, 0, plan.include_tolls)
    loaded_result, deadhead_result = await asyncio.gather(loaded, deadhead, return_exceptions=True)
    for result in (loaded_result, deadhead_result):
        if isinstance(result, BaseException):
            raise result
    return {"provider": provider.name, "loaded": loaded_result, "deadhead": deadhead_result}


@router.post("/{load_id}/navigation/geocode")
async def geocode_load_stop(load_id: UUID, body: AddressSearch, request: Request):
    agency, token = await load_scope(request, load_id)
    key = routing_key()
    if len(body.query.strip()) < 5:
        raise HTTPException(422, "Enter a complete street address")
    await reserve_requests(agency, token, 1)
    async with httpx.AsyncClient(timeout=httpx.Timeout(12, connect=4), follow_redirects=False) as client:
        try:
            return {"provider": "HERE", "matches": await HereRouting(client, key).geocode(body.query.strip())}
        except RoutingError as error:
            raise HTTPException(error.status, error.detail) from None


@router.post("/{load_id}/navigation/plan")
async def plan_load_route(load_id: UUID, body: Plan, request: Request):
    agency, token = await load_scope(request, load_id)
    key = routing_key()
    legs_and_alternatives = body.alternatives + (2 if body.deadhead_origin is not None else 1)
    await reserve_requests(agency, token, legs_and_alternatives * (2 if body.include_tolls else 1))
    async with httpx.AsyncClient(timeout=httpx.Timeout(12, connect=4), follow_redirects=False) as client:
        try:
            return await plan_legs(HereRouting(client, key), body)
        except RoutingError as error:
            raise HTTPException(error.status, error.detail) from None
