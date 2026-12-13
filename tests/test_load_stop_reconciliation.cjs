const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { PGlite } = require(process.env.DISPATCHLY_PGLITE_MODULE || '@electric-sql/pglite')

const read = file => readFileSync('supabase/migrations/' + file, 'utf8')
const original = read('20261209000100_multistop_loads.sql')
const repair = read('20261212000100_reconcile_legacy_load_stops.sql')
const diagnostics = readFileSync('supabase/admin/stability_schema_diagnostics.sql', 'utf8')
const agency = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
const other = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
const carrier = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
const seeded = '11111111-1111-4111-8111-111111111111'
const legacy = '22222222-2222-4222-8222-222222222222'

async function run() {
  const db = new PGlite()
  try {
    await db.exec(`
      CREATE ROLE anon;
      CREATE ROLE authenticated;
      CREATE SCHEMA dispatchly_private;
      CREATE SCHEMA auth;
      CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;
      CREATE FUNCTION dispatchly_private.has_role(uuid, text[]) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
      CREATE FUNCTION dispatchly_private.can_access_carrier(uuid, uuid) RETURNS boolean
      LANGUAGE sql AS $$ SELECT $1 = current_setting('qa.agency')::uuid $$;
      GRANT USAGE ON SCHEMA dispatchly_private TO authenticated;
      CREATE TABLE loads (
        id uuid PRIMARY KEY, agency_id uuid NOT NULL, carrier_id uuid NOT NULL,
        broker_id uuid, truck_id uuid, driver_id uuid, load_number text,
        origin text, destination text, pickup_date date, delivery_date date,
        gross_cents bigint, status text, pod_status text, created_at timestamptz DEFAULT now(),
        UNIQUE (agency_id, carrier_id, id)
      );
      CREATE TABLE load_events (agency_id uuid, carrier_id uuid, load_id uuid, event_type text, note text, actor_id uuid);
      CREATE TABLE brokers (id uuid, agency_id uuid, name text, mc text, email text, phone text);
      CREATE TABLE trucks (id uuid, agency_id uuid, carrier_id uuid, unit_number text, equipment text, status text);
      CREATE TABLE drivers (id uuid, agency_id uuid, carrier_id uuid, name text, phone text, status text);
      CREATE TABLE invoices (id uuid, status text);
      CREATE TABLE documents (id uuid, status text);
      INSERT INTO invoices VALUES ('${seeded}', 'issued');
      INSERT INTO documents VALUES ('${seeded}', 'verified');
      INSERT INTO loads (id, agency_id, carrier_id, origin, destination, status, pod_status)
      VALUES ('${seeded}', '${agency}', '${carrier}', 'Dallas', 'Atlanta', 'delivered', 'verified');
    `)
    await db.exec(diagnostics)
    await db.exec(original)
    await db.exec(repair)
    const loadStops = async id => (await db.query(
      'SELECT id, stop_type, status, pod_status FROM load_stops WHERE load_id = $1 ORDER BY sequence_no', [id]
    )).rows
    const originalStops = await loadStops(seeded)
    assert.equal(originalStops.length, 2)
    assert.equal(originalStops[1].pod_status, 'verified')

    // Simulate compatible partial drift, one unambiguous legacy route, and one ambiguous partial route.
    await db.exec(`
      DROP POLICY load_stops_read ON load_stops;
      DROP INDEX load_stops_carrier_status_idx;
      ALTER TABLE load_stops DISABLE ROW LEVEL SECURITY;
      INSERT INTO loads (id, agency_id, carrier_id, origin, destination, status, pod_status)
      VALUES ('${legacy}', '${other}', '${carrier}', 'Austin', 'Albany', 'in_transit', 'pending');
      DELETE FROM load_stops WHERE load_id = '${seeded}' AND sequence_no = 2;
    `)
    await db.exec(diagnostics)
    await db.exec(repair)
    const backfilled = await loadStops(legacy)
    assert.deepEqual(backfilled.map(stop => [stop.stop_type, stop.status, stop.pod_status]),
      [['pickup', 'completed', 'not_required'], ['delivery', 'pending', 'pending']])
    assert.deepEqual(await loadStops(seeded), originalStops.slice(0, 1))
    assert.equal((await db.query('SELECT status FROM invoices')).rows[0].status, 'issued')
    assert.equal((await db.query('SELECT status FROM documents')).rows[0].status, 'verified')
    await db.exec(repair)
    assert.deepEqual(await loadStops(legacy), backfilled)
    await db.exec(`SET qa.agency = '${agency}'; SET ROLE authenticated`)
    assert.deepEqual(await loadStops(legacy), [])
    assert.deepEqual(await loadStops(seeded), originalStops.slice(0, 1))
    await db.exec('RESET ROLE; ALTER TABLE load_stops DROP COLUMN facility')
    await assert.rejects(db.exec(repair), { message: /column definitions require manual reconciliation/ })
    await db.exec('ROLLBACK')
    await db.exec(diagnostics)
    console.log('PASS multi-stop baseline, compatible drift, backfill, repeat execution, RLS and structural drift rejection')
  } finally {
    await db.close()
  }
}

run().catch(error => { console.error(error); process.exitCode = 1 })
