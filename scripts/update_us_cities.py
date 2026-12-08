"""Update Dispatchly TMS city suggestions from downloadable public U.S. data.

Sources (2025 vintage):
  1. Every City in the USA: free basic 19,483-city CSV (CC0/public domain)
     https://www.everycityintheusa.com/data/cities-basic-v2025.csv
  2. U.S. Census National Places Gazetteer: incorporated + CDP place names
     https://www2.census.gov/geo/docs/maps-data/data/gazetteer/
       2025_Gazetteer/2025_Gaz_place_national.zip

Run: python scripts/update_us_cities.py
You may also pass --site-file path/to/cities-basic-v2025.csv to avoid a download.
The program never overwrites the previous directory when both sources fail.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import re
import sys
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "data" / "us_places_2025.json"
METADATA = ROOT / "data" / "us_places_sources.json"
SITE_URL = "https://www.everycityintheusa.com/data/cities-basic-v2025.csv"
CENSUS_URL = ("https://www2.census.gov/geo/docs/maps-data/data/gazetteer/"
              "2025_Gazetteer/2025_Gaz_place_national.zip")
# Official checksum displayed on the website's free CSV documentation (2025 vintage).
SITE_SHA256 = "04ef32336e00862aca13bc10399d85fa972dc3f5262c2d8bebac0d51c7a7910d"
SUFFIX = re.compile(r"\s+(?:city|town|village|borough|CDP|municipality|comunidad|"
                    r"urban county|charter township|balance)\s*$", re.IGNORECASE)


def fetch(url: str, *, max_size: int = 15_000_000, timeout: float = 25) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "DispatchlyTMS-CityImporter/1.1"})
    with urllib.request.urlopen(req, timeout=timeout) as response:
        raw = response.read(max_size + 1)
    if len(raw) > max_size:
        raise ValueError("Downloaded file is unexpectedly large")
    return raw


def parse_everycity(raw: bytes, *, verify_hash: bool = True) -> list[dict]:
    if verify_hash:
        digest = hashlib.sha256(raw).hexdigest()
        if digest != SITE_SHA256:
            raise ValueError("Unexpected Every City 2025 CSV checksum: " + digest +
                             " (download the published 2025 basic CSV)")
    rows = csv.DictReader(io.StringIO(raw.decode("utf-8-sig")))
    expected = {"city", "state", "geoid", "pop_2025", "place_type"}
    if not rows.fieldnames or not expected.issubset(rows.fieldnames):
        raise ValueError("Unexpected Every City CSV fields: " + repr(rows.fieldnames))
    items: list[dict] = []
    for row in rows:
        city = (row.get("city") or "").strip()
        state = (row.get("state") or "").strip().upper()
        if not city or len(state) != 2 or not state.isalpha():
            continue
        population = None
        try:
            if row.get("pop_2025"):
                population = max(0, int(row["pop_2025"]))
        except (TypeError, ValueError):
            pass
        items.append({"city": city, "state": state, "population": population,
                      "source": "everycity"})
    if len(items) < 15_000:
        raise ValueError("Every City CSV contained too few valid city rows")
    return items


def parse_gazetteer(raw: bytes) -> list[dict]:
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        choices = [n for n in archive.namelist() if n.lower().endswith((".txt", ".csv"))]
        if not choices:
            raise ValueError("Census archive has no places table")
        text = archive.read(choices[0]).decode("utf-8-sig", errors="replace")
    header = text.splitlines()[0] if text else ""
    delimiter = "|" if header.count("|") > header.count("\t") else "\t"
    rows = csv.DictReader(io.StringIO(text), delimiter=delimiter)
    if not rows.fieldnames or not {"USPS", "NAME"}.issubset(rows.fieldnames):
        raise ValueError("Unexpected Census Gazetteer fields: " + repr(rows.fieldnames))
    items: list[dict] = []
    for row in rows:
        state = (row.get("USPS") or "").strip().upper()
        city = SUFFIX.sub("", (row.get("NAME") or "").strip()).strip()
        if city and len(state) == 2 and state.isalpha() and state != "PR":
            items.append({"city": city, "state": state, "population": None,
                          "source": "census"})
    if not items:
        raise ValueError("Census ZIP contained no place records")
    return items


def merge_cities(*sources: list[dict]) -> list[dict]:
    """Prefer EveryCity display names and populations; supplement with Census CDPs."""
    unique: dict[tuple[str, str], dict] = {}
    for entries in sources:
        for entry in entries:
            key = (entry["city"].casefold(), entry["state"])
            if key not in unique:
                unique[key] = entry
            elif unique[key].get("source") != "everycity" and entry.get("source") == "everycity":
                unique[key] = entry
    return sorted(unique.values(), key=lambda x: (x["city"].casefold(), x["state"]))


def update(source: str = "both", site_file: Path | None = None,
           census_file: Path | None = None, timeout: float = 25,
           verify_site_hash: bool = True) -> dict:
    site: list[dict] = []
    census: list[dict] = []
    errors: list[str] = []
    if source in ("both", "site"):
        try:
            raw = site_file.read_bytes() if site_file else fetch(SITE_URL, timeout=timeout)
            site = parse_everycity(raw, verify_hash=verify_site_hash)
        except Exception as exc:
            errors.append("Every City: " + str(exc))
    if source in ("both", "census"):
        try:
            raw = census_file.read_bytes() if census_file else fetch(CENSUS_URL, timeout=timeout)
            census = parse_gazetteer(raw)
        except Exception as exc:
            errors.append("Census: " + str(exc))
    if not (site or census):
        raise RuntimeError("No sources could be loaded; existing city list unchanged. " +
                           "; ".join(errors))
    merged = merge_cities(site, census)
    info = {"total_unique": len(merged), "everycity_rows": len(site),
            "census_rows": len(census), "sources": [s for s, x in (("everycity", site), ("census", census)) if x],
            "vintage": 2025, "warnings": errors}
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    tmp = OUTPUT.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(merged, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    tmp.replace(OUTPUT)
    tmp_meta = METADATA.with_suffix(".json.tmp")
    tmp_meta.write_text(json.dumps(info, indent=2) + "\n", encoding="utf-8")
    tmp_meta.replace(METADATA)
    return info


def main() -> int:
    parser = argparse.ArgumentParser(description="Import the full U.S. city directory for Dispatchly TMS")
    parser.add_argument("--source", choices=("both", "site", "census"), default="both")
    parser.add_argument("--site-file", type=Path, help="Local downloaded cities-basic-v2025.csv")
    parser.add_argument("--census-file", type=Path, help="Local downloaded Census National Places ZIP")
    parser.add_argument("--skip-site-hash", action="store_true", help="Only if the source published a revised file")
    args = parser.parse_args()
    try:
        info = update(args.source, args.site_file, args.census_file,
                      verify_site_hash=not args.skip_site_hash)
        print(f"Imported {info['total_unique']:,} distinct U.S. city/place suggestions.")
        print(f"Every City rows: {info['everycity_rows']:,}; Census place rows: {info['census_rows']:,}.")
        if info["warnings"]:
            for warning in info["warnings"]:
                print("WARNING: " + warning, file=sys.stderr)
            print("A partial directory was saved; rerun when both sources are available.")
        print("Restart Dispatchly TMS to activate the updated directory.")
        return 0
    except Exception as exc:
        print("City directory update failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
