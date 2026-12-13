"""Provider-neutral truck planning inputs and the HERE online planning adapter."""

import asyncio
import json
import logging
from datetime import datetime
from decimal import Decimal, ROUND_CEILING
from time import perf_counter
from typing import Literal, Protocol

import httpx
from pydantic import BaseModel, ConfigDict, Field, ValidationError, model_validator


logger = logging.getLogger("uvicorn.error.dispatchly.navigation")
Hazmat = Literal["explosive", "gas", "flammable", "combustible", "organic", "poison",
                 "radioactive", "corrosive", "poisonousInhalation", "harmfulToWater", "other"]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", allow_inf_nan=False)


class Point(Input):
    lat: float = Field(ge=-90, le=90, strict=True)
    lng: float = Field(ge=-180, le=180, strict=True)


class AxleGroups(Input):
    single_lb: Decimal | None = Field(default=None, gt=0)
    tandem_lb: Decimal | None = Field(default=None, gt=0)
    triple_lb: Decimal | None = Field(default=None, gt=0)


class TruckProfile(Input):
    equipment_type: str = Field(min_length=1, max_length=60, pattern=r"\S")
    tractor: bool = Field(strict=True)
    height_in: Decimal = Field(gt=0, le=600)
    length_in: Decimal = Field(gt=0, le=2400)
    width_in: Decimal = Field(gt=0, le=600)
    actual_weight_lb: Decimal = Field(gt=0, le=1000000)
    rated_combination_weight_lb: Decimal = Field(gt=0, le=1000000)
    axle_count: int = Field(ge=2, le=30, strict=True)
    trailer_count: int = Field(ge=0, le=4, strict=True)
    trailer_axle_count: int = Field(ge=0, le=28, strict=True)
    heaviest_axle_lb: Decimal | None = Field(default=None, gt=0)
    axle_groups: AxleGroups | None = None
    hazmat: list[Hazmat] = Field(max_length=11)
    tunnel_category: Literal["B", "C", "D", "E", "notApplicable"]
    confirmed: bool = Field(strict=True)

    @model_validator(mode="after")
    def complete_configuration(self):
        if not self.confirmed:
            raise ValueError("Confirm the actual truck configuration")
        if self.actual_weight_lb > self.rated_combination_weight_lb:
            raise ValueError("Actual weight exceeds the rated combination weight")
        if (bool(self.trailer_count) != bool(self.trailer_axle_count)
                or self.trailer_axle_count < self.trailer_count
                or self.axle_count - self.trailer_axle_count < 2):
            raise ValueError("Check the trailer and axle counts")
        axle_weights = ([weight for weight in self.axle_groups.model_dump().values() if weight is not None]
                        if self.axle_groups else [self.heaviest_axle_lb])
        if (not axle_weights or any(weight is None or weight > self.actual_weight_lb for weight in axle_weights)
                or (self.axle_groups and self.heaviest_axle_lb is not None)):
            raise ValueError("Enter applicable axle group weights or the heaviest single axle")
        if not self.hazmat and self.tunnel_category != "notApplicable":
            raise ValueError("Choose the hazardous goods associated with the tunnel category")
        return self


class Plan(Input):
    pickup: Point
    delivery: Point
    via: list[Point] = Field(default_factory=list, max_length=5)
    deadhead_origin: Point | None = None
    loaded_truck: TruckProfile
    deadhead_truck: TruckProfile | None = None
    stops_confirmed: bool = Field(strict=True)
    alternatives: int = Field(default=1, ge=0, le=2, strict=True)
    include_tolls: bool = Field(default=False, strict=True)

    @model_validator(mode="after")
    def complete_trip(self):
        if not self.stops_confirmed:
            raise ValueError("Confirm the truck entrances before routing")
        if (self.deadhead_origin is None) != (self.deadhead_truck is None):
            raise ValueError("Deadhead requires a confirmed start and an actual deadhead truck profile")
        points = [self.pickup, *self.via, self.delivery]
        if any(start == end for start, end in zip(points, points[1:])) or self.deadhead_origin == self.pickup:
            raise ValueError("Consecutive routing stops must be different")
        return self


class RoutingError(Exception):
    def __init__(self, status: int, code: str, message: str, notices: list[str] | None = None):
        super().__init__(message)
        self.status = status
        self.detail = {"code": code, "message": message}
        if notices:
            self.detail["notices"] = notices


class RoutingProvider(Protocol):
    name: str

    async def geocode(self, query: str) -> list[dict]: ...

    async def routes(self, origin: Point, destination: Point, stops: list[Point],
                     truck: TruckProfile, alternatives: int, include_tolls: bool) -> list[dict]: ...


def metric(value: Decimal, multiplier: str) -> str:
    # Round up so a route is never calculated for a smaller or lighter rig.
    return str(int((value * Decimal(multiplier)).to_integral_value(rounding=ROUND_CEILING)))


def here_vehicle(truck: TruckProfile) -> dict[str, str]:
    settings = {
        "commercial": "true",
        "height": metric(truck.height_in, "2.54"),
        "width": metric(truck.width_in, "2.54"),
        "length": metric(truck.length_in, "2.54"),
        "currentWeight": metric(truck.actual_weight_lb, "0.45359237"),
        "grossWeight": metric(truck.rated_combination_weight_lb, "0.45359237"),
        "axleCount": str(truck.axle_count),
        "trailerCount": str(truck.trailer_count),
    }
    if truck.tractor:
        settings["type"] = "tractor"
    if truck.trailer_count:
        settings["trailerAxleCount"] = str(truck.trailer_axle_count)
    if truck.axle_groups:
        settings["weightPerAxleGroup"] = ",".join(
            f"{group}:{metric(weight, '0.45359237')}"
            for group, weight in (("single", truck.axle_groups.single_lb), ("tandem", truck.axle_groups.tandem_lb),
                                  ("triple", truck.axle_groups.triple_lb)) if weight is not None
        )
    elif truck.heaviest_axle_lb is not None:
        settings["weightPerAxle"] = metric(truck.heaviest_axle_lb, "0.45359237")
    if truck.hazmat:
        settings["shippedHazardousGoods"] = ",".join(sorted(set(truck.hazmat)))
    if truck.tunnel_category != "notApplicable":
        settings["tunnelCategory"] = truck.tunnel_category
    return {f"vehicle[{key}]": value for key, value in settings.items()}


def notices(record: dict) -> list[dict]:
    result = record.get("notices", [])
    if not isinstance(result, list) or any(
        not isinstance(item, dict) or not isinstance(item.get("code"), str)
        or item.get("severity") not in {"critical", "warning", "info"}
        for item in result
    ):
        raise ValueError("Invalid notices")
    return result


def public_code(value: str) -> str:
    return value[:80] if value.isascii() and value.isalnum() else "providerNotice"


def route_result(payload: dict, alternatives: int, include_tolls: bool) -> list[dict]:
    accepted, blocked = [], set()
    top = notices(payload)
    if any(item["severity"] == "critical" for item in top):
        raise RoutingError(422, "route_restricted", "HERE reported a critical route restriction.",
                           [public_code(item["code"]) for item in top if item["severity"] == "critical"][:12])
    routes = payload.get("routes")
    if not isinstance(routes, list):
        if any(item["code"] == "noRouteFound" for item in top):
            routes = []
        else:
            raise ValueError("Invalid route list")
    for route in routes[:alternatives + 1]:
        sections = route["sections"]
        if not isinstance(sections, list) or not sections:
            raise ValueError("Missing route sections")
        route_notices = [*top, *notices(route)]
        distance, duration, base_duration, toll_count = 0, 0, 0, 0
        shapes, incidents = [], set()
        for section in sections:
            route_notices.extend(notices(section))
            # Span-level restriction notices refer to the section notices by index.
        critical = {public_code(item["code"]) for item in route_notices
                    if item["severity"] == "critical" or item["code"].startswith("violated")}
        if any(section.get("transport", {}).get("mode") not in {"truck", "ferry"} for section in sections):
            critical.add("unexpectedTransportMode")
        if not any(section.get("transport", {}).get("mode") == "truck" for section in sections):
            critical.add("missingTruckSection")
        if critical:
            blocked.update(critical)
            continue
        for section in sections:
            summary = section["summary"]
            base = summary.get("baseDuration")
            if base is None and section["transport"]["mode"] == "ferry":
                base = summary["duration"]
            for value in (summary["length"], summary["duration"], base):
                if type(value) is not int or value < 0:
                    raise ValueError("Invalid route summary")
            distance += summary["length"]
            duration += summary["duration"]
            base_duration += base
            shapes.append(section["polyline"])
            toll_count += len(section.get("tolls", []))
            for incident in section.get("incidents", []):
                incident_type = incident.get("type")
                if isinstance(incident_type, str):
                    incidents.add(public_code(incident_type))
        if not all(isinstance(shape, str) and shape for shape in shapes) or distance <= 0 or duration <= 0:
            raise ValueError("Invalid route geometry")
        codes = sorted({public_code(item["code"]) for item in route_notices})[:20]
        toll_data_missing = any(code.startswith("tollsData") or code == "currencyUnsupported" for code in codes)
        arrival = sections[-1].get("arrival", {}).get("time")
        if arrival is not None:
            if not isinstance(arrival, str) or len(arrival) > 40 or datetime.fromisoformat(arrival).tzinfo is None:
                raise ValueError("Invalid arrival time")
        accepted.append({
            "distance_m": distance, "duration_s": duration, "traffic_delay_s": max(0, duration - base_duration),
            "arrival": arrival, "polylines": shapes,
            "toll_segments": None if toll_data_missing or not include_tolls else toll_count,
            "traffic_incidents": sorted(incidents)[:16], "notices": codes,
        })
    if not accepted:
        if blocked:
            raise RoutingError(422, "route_restricted", "Every returned route has an unresolved restriction.",
                               sorted(blocked)[:12])
        raise RoutingError(422, "route_not_found", "No truck route was found for these stops and vehicle.")
    if blocked:
        for result in accepted:
            result["notices"].append("restrictedAlternativeOmitted")
    return accepted


class HereRouting:
    name = "HERE"

    def __init__(self, client: httpx.AsyncClient, key: str):
        self.client = client
        self.key = key

    async def request(self, endpoint: str, params: dict) -> dict:
        started = perf_counter()
        service = "route" if endpoint.endswith("/routes") else "geocode"
        status = 0
        try:
            async with asyncio.timeout(16), self.client.stream(
                "GET", endpoint, params={**params, "apiKey": self.key},
            ) as response:
                status = response.status_code
                if status == 429:
                    raise RoutingError(429, "navigation_provider_rate_limit", "HERE is temporarily limiting requests.")
                if status != 200:
                    raise RoutingError(503, "navigation_provider_unavailable", "HERE planning is temporarily unavailable.")
                content = bytearray()
                async for chunk in response.aiter_bytes(chunk_size=32768):
                    content.extend(chunk)
                    if len(content) > 1024 * 1024:
                        raise ValueError("Oversized provider response")
                data = json.loads(content)
                if not isinstance(data, dict):
                    raise ValueError("Invalid provider response")
                return data
        except (httpx.HTTPError, TimeoutError, ValueError):
            raise RoutingError(503, "navigation_provider_unavailable", "HERE planning is temporarily unavailable.") from None
        finally:
            logger.info("provider=here operation=%s status=%d duration_ms=%.1f",
                        service, status, (perf_counter() - started) * 1000)

    async def geocode(self, query: str) -> list[dict]:
        data = await self.request("https://geocode.search.hereapi.com/v1/geocode",
                                  {"q": query, "limit": 5, "in": "countryCode:USA"})
        try:
            matches = []
            for item in data["items"][:5]:
                if item["resultType"] not in {"houseNumber", "place"}:
                    continue
                access = item.get("access")
                point = Point.model_validate(access[0] if access else item["position"])
                matches.append({"label": str(item["address"]["label"])[:250], "point": point.model_dump(),
                                "entrance_provided": bool(access)})
            return matches
        except (ValidationError, KeyError, ValueError, TypeError, IndexError, AttributeError):
            raise RoutingError(503, "navigation_provider_response", "HERE returned an unexpected address response.") from None

    async def routes(self, origin: Point, destination: Point, stops: list[Point],
                     truck: TruckProfile, alternatives: int, include_tolls: bool) -> list[dict]:
        params = {
            "transportMode": "truck", "routingMode": "fast",
            "origin": f"{origin.lat},{origin.lng}", "destination": f"{destination.lat},{destination.lng}",
            "return": "summary,polyline,incidents", "spans": "incidents", "alternatives": alternatives,
            **here_vehicle(truck),
        }
        if stops:
            params["via"] = [f"{stop.lat},{stop.lng}" for stop in stops]
        if include_tolls:
            params["return"] += ",tolls"
        payload = await self.request("https://router.hereapi.com/v8/routes", params)
        try:
            return route_result(payload, alternatives, include_tolls)
        except (KeyError, ValueError, TypeError, AttributeError):
            raise RoutingError(503, "navigation_provider_response", "HERE returned an unexpected truck route response.") from None
