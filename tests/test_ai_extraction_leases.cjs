const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { randomUUID } = require('node:crypto')
const { PGlite } = require(process.env.DISPATCHLY_PGLITE_MODULE || '@electric-sql/pglite')

async function run() {
  const db = new PGlite()
  const agency = randomUUID()
  const otherAgency = randomUUID()
  const owner = randomUUID()
  const manager = randomUUID()
  const fingerprint = 'a'.repeat(64)
  const lease = randomUUID()
  const replacement = randomUUID()
  try {
    await db.exec(`
      CREATE ROLE anon;
      CREATE ROLE authenticated;
      CREATE SCHEMA auth;
      CREATE SCHEMA dispatchly_private;
      CREATE TABLE agencies (id uuid PRIMARY KEY);
      CREATE TABLE auth.users (id uuid PRIMARY KEY);
      CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT current_setting('qa.uid')::uuid $$;
      CREATE FUNCTION dispatchly_private.has_role(uuid, text[]) RETURNS boolean LANGUAGE sql AS $$
        SELECT ($1 = '${agency}' AND auth.uid() IN ('${owner}', '${manager}'))
            OR ($1 = '${otherAgency}' AND auth.uid() = '${owner}')
      $$;
      INSERT INTO agencies VALUES ('${agency}'), ('${otherAgency}');
      INSERT INTO auth.users VALUES ('${owner}'), ('${manager}');
      SET qa.uid = '${owner}';
    `)
    for (const file of [
      '20261209000200_shared_ai_extraction_quota.sql',
      '20261212000200_ai_extraction_document_leases.sql',
    ]) await db.exec(readFileSync('supabase/migrations/' + file, 'utf8'))
    const start = async (tenant, digest, holder) => (await db.query(
      'SELECT public.dispatchly_begin_ai_extraction($1,$2,$3,60) AS result', [tenant, digest, holder]
    )).rows[0].result
    const finish = async (tenant, digest, holder) => (await db.query(
      'SELECT public.dispatchly_end_ai_extraction($1,$2,$3) AS result', [tenant, digest, holder]
    )).rows[0].result
    await db.exec('SET ROLE authenticated')
    assert.equal(await start(agency, fingerprint, lease), 0)
    await db.exec(`SET qa.uid = '${manager}'`)
    assert.equal(await start(agency, fingerprint, replacement), -1)
    assert.equal(await finish(agency, fingerprint, lease), false)
    await assert.rejects(start(otherAgency, fingerprint, replacement), { code: '42501' })
    await assert.rejects(db.query('SELECT * FROM dispatchly_private.ai_extraction_document_leases'), { code: '42501' })
    await db.exec(`SET qa.uid = '${owner}'`)
    assert.equal(await start(otherAgency, fingerprint, replacement), 0)
    assert.equal(await finish(otherAgency, fingerprint, replacement), true)
    await db.exec(`RESET ROLE; UPDATE dispatchly_private.ai_extraction_document_leases
      SET expires_at = now() - interval '1 second' WHERE agency_id = '${agency}'; SET ROLE authenticated`)
    assert.equal(await start(agency, fingerprint, replacement), 0)
    assert.equal(await finish(agency, fingerprint, lease), false)
    assert.equal(await finish(agency, fingerprint, replacement), true)
    for (const character of ['b', 'c']) assert.equal(await start(agency, character.repeat(64), randomUUID()), 0)
    const quotaDelay = await start(agency, 'd'.repeat(64), randomUUID())
    assert.ok(quotaDelay > 0 && quotaDelay <= 60)
    await db.exec(`SET qa.uid = '${manager}'`)
    assert.equal(await start(agency, 'd'.repeat(64), randomUUID()), 0)
    console.log('PASS shared extraction leases, tenant and caller scoping, expiry, duplicate denial and upload quota')
  } finally {
    await db.close()
  }
}

run().catch(error => { console.error(error); process.exitCode = 1 })
