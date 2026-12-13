// Set DISPATCHLY_PGLITE_MODULE to an installed PGlite package path if needed.
const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { PGlite } = require(process.env.DISPATCHLY_PGLITE_MODULE || '@electric-sql/pglite')

const agency = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
const otherAgency = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
const carrier = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
const secondCarrier = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
const unrelated = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
const db = new PGlite()

async function main() {
  await db.exec(`
    CREATE ROLE anon;
    CREATE ROLE authenticated;
    CREATE ROLE service_role;
    CREATE SCHEMA dispatchly_private;
    CREATE TABLE public.carriers(id uuid PRIMARY KEY, legal_name text);
    CREATE TABLE public.agency_carriers(agency_id uuid, carrier_id uuid);
    CREATE TABLE public.loads(agency_id uuid, carrier_id uuid, delivery_date date, status text, pod_status text, gross_cents bigint);
    CREATE FUNCTION dispatchly_private.has_role(agency uuid, roles text[]) RETURNS boolean
    LANGUAGE sql STABLE AS $$
      SELECT agency = current_setting('qa.agency')::uuid AND current_setting('qa.role') = ANY(roles)
    $$;
    GRANT USAGE ON SCHEMA dispatchly_private TO authenticated;
    GRANT SELECT ON public.carriers, public.agency_carriers, public.loads TO authenticated;
    ALTER TABLE public.loads ENABLE ROW LEVEL SECURITY;
    CREATE POLICY scoped_loads ON public.loads FOR SELECT TO authenticated
      USING (agency_id = current_setting('qa.agency')::uuid);
    INSERT INTO public.carriers VALUES ('${carrier}','First carrier'), ('${secondCarrier}','Second carrier'), ('${unrelated}','Other tenant carrier');
    INSERT INTO public.agency_carriers VALUES ('${agency}','${carrier}'), ('${agency}','${secondCarrier}'), ('${otherAgency}','${unrelated}');
    INSERT INTO public.loads VALUES
      ('${agency}', '${carrier}', '2026-12-01', 'delivered', 'verified', 9007199254740993),
      ('${agency}', '${carrier}', '2026-12-03', 'in_transit', 'pending', 900),
      ('${agency}', '${secondCarrier}', '2026-12-05', 'delivered', 'uploaded', 50000),
      ('${otherAgency}', '${unrelated}', '2026-12-01', 'delivered', 'verified', 999999);
    SET qa.agency = '${agency}';
    SET qa.role = 'owner';
  `)
  await db.exec(readFileSync(join(__dirname, '../supabase/migrations/20261208000100_operations_report.sql'), 'utf8'))
  await db.exec('SET ROLE authenticated')
  const run = async (tenant, start, end, carrierId = null) => {
    const { rows: [{ report }] } = await db.query(
      'SELECT public.dispatchly_operations_report($1,$2,$3,$4) AS report', [tenant, start, end, carrierId],
    )
    return report
  }
  const all = await run(agency, '2026-12-01', '2026-12-05')
  assert.equal(all.buckets.length, 5)
  assert.deepEqual(all.buckets.map(b => b.delivered), [1, 0, 0, 0, 1])
  assert.equal(all.buckets[0].freight_cents, '9007199254740993')
  assert.deepEqual(all.rows.map(row => [row.carrier_id, row.total, row.delivered, row.pod_verified]),
    [[carrier, 2, 1, 1], [secondCarrier, 1, 1, 0]])
  assert.deepEqual(all.carriers.map(row => row.id), [carrier, secondCarrier])
  const filtered = await run(agency, '2026-12-01', '2026-12-16', secondCarrier)
  assert.deepEqual(filtered.buckets.map(b => [b.start, b.end, b.delivered]),
    [['2026-12-01','2026-12-07',1], ['2026-12-08','2026-12-14',0], ['2026-12-15','2026-12-16',0]])
  assert.equal(filtered.rows.length, 1)
  assert.deepEqual((await run(agency, '2026-12-01', '2026-12-05', unrelated)).rows, [])
  await assert.rejects(run(otherAgency, '2026-12-01', '2026-12-05'), { code: '42501' })
  await assert.rejects(run(agency, '2026-12-05', '2026-12-01'), { code: '22023' })
  await db.exec("SET qa.role = 'dispatcher'")
  await assert.rejects(run(agency, '2026-12-01', '2026-12-05'), { code: '42501' })
  await db.exec('RESET ROLE; SET ROLE anon')
  await assert.rejects(run(agency, '2026-12-01', '2026-12-05'), { code: '42501' })
  console.log('PASS operations report date buckets, exact cents, carrier filtering and permissions')
}

main().catch(error => { console.error(error); process.exitCode = 1 }).finally(() => db.close())
