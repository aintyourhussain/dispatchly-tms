"""Offline tests for autocomplete and EveryCity/Census import (no network)."""
from pathlib import Path
import csv
import io
import json
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from city_autocomplete import suggest_cities
from scripts import update_us_cities as importer
from scripts.update_us_cities import parse_gazetteer, parse_everycity, merge_cities, update


def create_census_zip():
    raw = ('USPS|GEOID|NAME\nGA|0001|Savannah city\nMN|0002|Savage city\n'
           'IL|0003|Savanna city\nFL|0004|Harbor Junction CDP\n').encode('utf-8')
    memory = io.BytesIO()
    with zipfile.ZipFile(memory, 'w') as archive:
        archive.writestr('2025_Gaz_place_national.txt', raw)
    return memory.getvalue()


def create_everycity_csv():
    csv_buffer = io.StringIO()
    writer = csv.writer(csv_buffer)
    writer.writerow(['geoid', 'city', 'state', 'place_type', 'pop_2025'])
    writer.writerow(['001', 'Savannah', 'GA', 'incorporated_place', '149000'])
    writer.writerow(['002', 'Savannah', 'TN', 'incorporated_place', '7000'])
    for index in range(15_000):
        writer.writerow([f'{index+100:07}', f'Fixture City {index}', 'TX', 'incorporated_place', '100'])
    return csv_buffer.getvalue().encode('utf-8')


def main():
    matches = suggest_cities('sav')['results']
    assert matches and matches[0]['label'] == 'Savannah, GA'
    assert all(place['city'].casefold().startswith('sav') for place in matches)
    assert suggest_cities('Sav, GA')['results'] == [matches[0]]
    assert suggest_cities('s')['results'] == []
    assert suggest_cities('zzzzzz')['results'] == []

    census = parse_gazetteer(create_census_zip())
    assert any(item['city'] == 'Harbor Junction' and item['state'] == 'FL' for item in census)
    site = parse_everycity(create_everycity_csv(), verify_hash=False)
    assert len(site) == 15_002
    merged = merge_cities(site, census)
    assert sum(x['city'] == 'Savannah' and x['state'] == 'GA' for x in merged) == 1
    assert next(x for x in merged if x['city'] == 'Savannah' and x['state'] == 'GA')['population'] == 149000
    assert any(x['city'] == 'Harbor Junction' and x['state'] == 'FL' for x in merged)
    assert len(merged) == len(site) + 3
    with tempfile.TemporaryDirectory() as tempdir:
        directory = Path(tempdir)
        site_file = directory / 'cities-basic-v2025.csv'
        census_file = directory / 'national-place.zip'
        site_file.write_bytes(create_everycity_csv())
        census_file.write_bytes(create_census_zip())
        original_output, original_meta = importer.OUTPUT, importer.METADATA
        importer.OUTPUT = directory / 'us_places_2025.json'
        importer.METADATA = directory / 'us_places_sources.json'
        try:
            info = update('both', site_file, census_file, verify_site_hash=False)
            stored = json.loads(importer.OUTPUT.read_text(encoding='utf-8'))
            assert info['total_unique'] == len(merged) == len(stored)
            assert info['sources'] == ['everycity', 'census']
            assert info['warnings'] == []
        finally:
            importer.OUTPUT, importer.METADATA = original_output, original_meta
    print('PASS: city suggestions, separate state filter, CSV import, Census CDP merge, de-duplication')


if __name__ == '__main__':
    main()
