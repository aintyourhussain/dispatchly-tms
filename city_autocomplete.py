"""Local, privacy-friendly U.S. city/state suggestions for Dispatchly TMS.

The nationwide directory is shared reference data; it contains no customer records.
Use scripts/update_us_cities.py to import Every City's free CSV + Census places.
"""
from __future__ import annotations

import json
from functools import lru_cache
from pathlib import Path

ROOT = Path(__file__).resolve().parent
FULL_DIRECTORY = ROOT / "data" / "us_places_2025.json"
METADATA = ROOT / "data" / "us_places_sources.json"
FALLBACK_DIRECTORY = ROOT / "static" / "assets" / "us_cities_fallback.json"
PREFERRED = {"Savannah, GA", "Atlanta, GA", "Dallas, TX", "Houston, TX",
             "Chicago, IL", "Los Angeles, CA", "Miami, FL", "New York, NY",
             "Jacksonville, FL", "Charlotte, NC", "Memphis, TN",
             "Daytona Beach, FL", "Indianapolis, IN", "Phoenix, AZ",
             "Nashville, TN", "Seattle, WA", "San Antonio, TX",
             "Orlando, FL", "Tampa, FL"}


@lru_cache(maxsize=1)
def load_cities() -> list[dict]:
    source = FULL_DIRECTORY if FULL_DIRECTORY.is_file() else FALLBACK_DIRECTORY
    with source.open("r", encoding="utf-8") as handle:
        entries = json.load(handle)
    results = []
    for entry in entries:
        city = str(entry.get("city", "")).strip()
        state = str(entry.get("state", "")).strip().upper()
        if city and len(state) == 2:
            try:
                population = int(entry.get("population") or 0)
            except (ValueError, TypeError):
                population = 0
            results.append({"city": city, "state": state, "label": f"{city}, {state}",
                            "population": population})
    return results


def suggest_cities(query: str, limit: int = 10) -> dict:
    q = " ".join(query.strip().split())[:80]
    city_query, separator, state_query = q.partition(",")
    city_prefix = city_query.strip().casefold()
    state_prefix = state_query.strip().upper()
    source = "full-directory" if FULL_DIRECTORY.exists() else "offline-starter"
    if len(city_prefix) < 2:
        return {"results": [], "source": source}
    matches = [x for x in load_cities()
               if x["city"].casefold().startswith(city_prefix)
               and (not separator or not state_prefix or x["state"].startswith(state_prefix))]
    matches.sort(key=lambda x: (0 if x["label"] in PREFERRED else 1,
                                -x["population"], len(x["city"]),
                                x["city"].casefold(), x["state"]))
    # Keep existing API contract: the UI only needs city, state and label.
    return {"results": [{"city": x["city"], "state": x["state"], "label": x["label"]}
                        for x in matches[:max(1, min(limit, 20))]], "source": source}
