# Final development release

On Windows, run `START_WINDOWS.bat`, then open **http://127.0.0.1:8000** for the React workspace. The launcher uses the existing Python environment and private `.env.development`. See the [React setup guide](docs/REACT_DEPLOYMENT.md) and [release configuration](docs/FINAL_RELEASE.md) for prerequisites.

The original SQLite-only setup is documented below. Run `START_WINDOWS.bat --local` to start it explicitly.

# Dispatchly TMS — Sprint 1 Functional Build

**Design:** Approved Executive Workspace direction  
**Brand:** Original Dispatchly logo, unchanged  
**Release:** Local development starter, not production SaaS  
**Built:** November 3, 2026

This repository contains a *working* local web TMS. It is not the earlier HTML-only mockup. Data is stored in a SQLite database and edited through a FastAPI backend. The workspace starts with a clean database ready for your carriers and loads (optional demo seeding is available via `python scripts/seed_demo_data.py`).

## Get started (Windows)

1. Extract `Dispatchly_TMS_Sprint1.zip` into a folder.
2. Install Python 3.11 or later, if necessary, from the official Python site.
3. Run `START_WINDOWS.bat --local`. The first run installs the Python dependencies.
4. Open **http://127.0.0.1:8000** in Chrome or Edge.
5. Keep the server terminal open. Press Ctrl+C to stop it.

Or run the commands yourself:

```powershell
py -3 -m venv .venv
.venv\Scripts\activate
python -m pip install -r requirements.txt
python app.py
```

## macOS / Linux

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
python app.py
```

Open **http://127.0.0.1:8000**. Interactive API documentation is available at **http://127.0.0.1:8000/docs**.


## NEW: Full U.S. city directory for Pickup & Delivery autocomplete

Both Pickup and Delivery fields have a searchable list. Type `sav` and select a city such as `Savannah, GA` or `Savannah, TN`. Type `sav, ga` to restrict the matches to Georgia. Keyboard: up/down arrows, Enter, Escape. Free-text manual entry remains possible for warehouses or places absent from the reference datasets.

**This downloadable project includes a small offline starter directory. The full 2025 directories must be imported once on your own connected computer.** We could not bundle the raw 19,483-row CSV in this release because the site download was not reachable from the build environment; the updater downloads its public CSV directly when run locally.

### Fast setup (Windows)

1. Open `UPDATE_US_CITIES.bat` in the extracted project folder while connected to the internet.
2. It downloads **Every City in the USA** 2025 public-domain basic CSV (19,483 city records), plus the **official 2025 Census National Places Gazetteer** (includes most CDPs).
3. It merges entries by `(city name, state abbreviation)` and writes `data/us_places_2025.json` plus `data/us_places_sources.json` describing the import.
4. **Restart** Dispatchly TMS. The complete list now works locally without contacting either site for every keystroke.

`IMPORT_EVERY_US_CITY.bat` downloads only the 19,483-city website list; `UPDATE_US_CITIES.bat` is preferred because the Census supplement includes places the website does not.

### Alternative: manually download the site's CSV

If automatic downloads are blocked, use the website's public CSV download at https://www.everycityintheusa.com/data/city-population-csv/ and save `cities-basic-v2025.csv` in your project folder. Then open a terminal in that folder:

```powershell
py -3 scripts\update_us_cities.py --source site --site-file cities-basic-v2025.csv
```

Or download the Census ZIP from https://www.census.gov/geographies/reference-files/time-series/geo/gazetteer-files.2025.html and run both together:

```powershell
py -3 scripts\update_us_cities.py --site-file cities-basic-v2025.csv --census-file 2025_Gaz_place_national.zip
```

macOS/Linux:

```bash
python3 scripts/update_us_cities.py
```

### What this does and does not cover

- **Every City in the USA** lists 19,483 incorporated/consolidated city records across the 50 states + DC, with city, USPS state, population, and Census GEOID, as of the 2025 population-estimates vintage. It excludes most unincorporated places and CDPs.
- **Census National Places Gazetteer** supplements incorporated cities with many CDPs. It still does not list every rural road, township, warehouse, or unincorporated freight destination.
- The application searches a local JSON directory; **no outside API calls occur while typing locations**. No API keys are required for this autocomplete feature.
- The site's 2025 basic CSV checksum is verified against its published SHA-256 before import. If the site changes the 2025 file, check the new hash before bypassing validation.
- The city directory is **global reference data**, not private carrier/customer data. After a successful import, verify the console counts; `data/us_places_sources.json` records which source(s) succeeded. If one download fails, the other dataset may still import; warnings will be printed.
- This project is still a **local Sprint 1 app using SQLite**; it is not yet Supabase-hosted and does not contain production agency authentication.
- **Existing users:** keep your `data/dispatchly.db` and `data/uploads` folder intact. Copy the updated code into your existing installation; do not overwrite real data with sample data.

## Working screens

| Area | Functional behavior |
|---|---|
| Dashboard | Stats read from saved data; upcoming pickups; sample route visualization |
| Carriers | Add carrier; view carrier record and pricing agreement |
| Fleet | Add truck; link it to one specific carrier |
| Drivers | Add driver; link them to one specific carrier |
| Brokers | Add broker; link them to freight loads |
| Loads | Create load and view details; load list, search, filter |
| Dispatch Board | Booked, dispatched, in-transit, delivered pipeline |
| Dispatch Assignment | Assign carrier-owned truck and driver; reject cross-carrier assignments and overlapping equipment commitments |
| Load Status | Status transitions saved in an event timeline |
| POD Documents | Upload PDF/PNG/JPG (up to 8 MB), review, verify after delivery |
| Weekly Billing | Carrier selection; two calendar dates; quick previous/next week controls; preview eligible loads |
| Invoices | Create weekly draft, view template, issue, mark paid, delete draft, export PDF |
| Reports | Carrier and financial totals from SQLite data |

## Weekly invoice business rules

These were based on the user-supplied `INVOICE TEMPLATE.docx`, not the earlier single-load billing concept.

1. Select **one carrier**.
2. Select **seven consecutive calendar dates**. Quick buttons select this/last/previous/next week. Each carrier can have its own percentage or flat-weekly agreement.
3. Loads qualify when the **delivery date** falls within the range, load status is `delivered`, and POD is `verified`.
4. The invoice preview lists each qualifying load with its load number, broker, origin, destination, pickup/delivery dates, gross, and applicable dispatch fee.
5. The system creates **one invoice per carrier per non-overlapping period**. A load may appear on only one invoice. Issued invoices are not silently modified.
6. Percentage fees are calculated per load and rounded to cents. A flat-rate carrier pays **one agreed weekly amount**, not a weekly fee plus load percentages. A flat weekly charge may be due even for a week with zero completed loads, depending on the agreement.
7. The invoice follows the existing Dispatchly layout: original logo, *Dispatcher Invoice* title, header details, load table, total gross revenue, total dispatch fees, and total amount due. Because one week's loads can involve **different brokers**, the broker name appears with each load rather than in a single header field.
8. Invoices have `draft → issued → paid` states. The PDF is generated on the server with ReportLab.

**Illustration:** Two loads of $2,300 and $1,200 at 8.5% produce a single weekly invoice with $3,500 gross and $297.50 dispatch fees, NOT two separate invoices.

## Architecture (first development vertical slice)

```text
Executive Workspace (HTML, CSS, vanilla JavaScript)
                |
                | JSON REST requests
                v
        FastAPI application
   carrier / driver / truck / broker / load / POD / billing services
                |
          SQLite database
                |
         Private local uploads
                |
         ReportLab invoice PDF
```

- `app.py` — backend, schema, validations, invoice calculation, PDF generation
- `static/index.html` — app shell, original logo, navigation
- `static/styles.css` — Executive Workspace visual system
- `static/app.js` — connected screens, API calls, forms, and interactions
- `static/assets/original-dispatchly-logo.jpg` — **unchanged user-supplied original**
- `static/assets/original-logo-crop.png` — pixel-preserving whitespace crop for invoice layout
- `data/dispatchly.db` — generated after first run (local persistent data)
- `data/uploads/` — generated POD storage
- `tests/test_workflow.py` — end-to-end workflow and invoice PDF verification

## Test workflow

1. In **Carriers**, add a company with a percentage or flat weekly fee.
2. Add its truck in **Fleet** and driver in **Drivers**.
3. Add a broker in **Brokers**.
4. Create a load via **New load** and choose its carrier and broker.
5. Open the load and assign the correct truck + driver.
6. Advance the status to **Dispatched**, **Picked Up**, **In Transit**, and **Delivered**.
7. Upload a sample POD and click **Verify POD**.
8. Go to **Billing** and choose the carrier and week containing the **delivery date**.
9. Preview eligible loads, create a draft invoice, review it, click **Open PDF**, issue it, and optionally record payment.

Test dependencies: `pip install -r requirements-dev.txt`. Run `python tests/test_workflow.py`.

## Important limitations — must address before real carrier data or deployment

**This is a development build, not a production-secure app. Do NOT host it publicly or enter real carrier, driver, financial, or identity information yet.**

- No login, user roles, permissions, tenant identity, or hardened agency isolation yet. The first development workspace uses agency ID 1. Multiple dispatch agencies are a *future architecture goal*, not a implemented permission boundary.
- No encrypted cloud document storage, virus scan, or production-grade document authorization.
- No broker/load-board/ELD integrations, GPS, real maps, email sending, payment processing, or automatic FMCSA verification.
- No full editing workflows for existing carriers, load rates, contracts, accounting adjustments, or invoice disputes yet.
- No live-production backup/restore pipeline, observability, audit ownership, or migration management.
- The visual route network is illustrative and should not be interpreted as live telemetry.

## Recommended next sprint

1. Add authentication and real agency membership with secure sessions.
2. Implement carrier-scoped and dispatcher-scoped authorization on every API route and private document.
3. Migrate from the local SQLite starter to production PostgreSQL with migrations.
4. Add editable carrier fee agreements with versioning; protect issued invoice snapshots.
5. Extend dispatch assignment controls and document verification audit histories.
6. Add automated tests for permission isolation, billing adjustments, and invoice PDF pagination.
7. Prepare the Next.js / NestJS production architecture previously discussed, or deliberately retain and harden FastAPI after a stack decision.

The purpose of this sprint is to validate the *real connected workflow* and the approved Executive Workspace design before the team spends time on production infrastructure.
#   d i s p a t c h l y - t m s  
 