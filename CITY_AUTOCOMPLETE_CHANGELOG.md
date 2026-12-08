# Complete U.S. City Directory — Update notes

- Kept the existing Pickup and Delivery autocomplete controls and their keyboard/mouse behavior.
- Switched the optional importer to use the free, public-domain **Every City in the USA** 2025 basic CSV (19,483 included cities) AND the **U.S. Census 2025 National Places Gazetteer** (additional CDPs).
- Normalizes city + state, removes duplicates, prioritizes the website's names/population where available.
- Keeps a small offline starter list; imported data is stored in `data/us_places_2025.json` after you run the updater.
- Added `UPDATE_US_CITIES.bat` (both data sources) and `IMPORT_EVERY_US_CITY.bat` (website only).
- Added a `--site-file` flag to use a manually downloaded CSV if automated internet downloads are blocked.
- Added checksum verification for the website's published 2025 basic CSV.
- Added tests for file parsing, merging, duplicate removal, and the existing dispatch-to-invoice workflow.
- No schema changes to carriers, brokers, loads, documents, or invoices. Existing data should be preserved during upgrades.

**Not bundled:** The full external CSV could not be downloaded inside the build environment. Run the updater on your connected computer to populate it. No claim of a pre-populated nationwide dataset is made.
