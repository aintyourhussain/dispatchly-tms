// Isolated PostgreSQL fixture. Set DISPATCHLY_PGLITE_MODULE to the installed package path.
const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { PGlite } = require(process.env.DISPATCHLY_PGLITE_MODULE || '@electric-sql/pglite')
const db = new PGlite()
const agency = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
const owner = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
const employee = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
const carrier = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
async function main() {
  await db.exec(`
    create role anon; create role authenticated;
    create schema auth; create schema dispatchly_private;
    create table auth.users(id uuid primary key,email text,encrypted_password text);
    create table agencies(id uuid primary key,status text);
    create table agency_members(agency_id uuid,user_id uuid,role text,status text,created_at timestamptz default now(),primary key(agency_id,user_id));
    create table agency_carriers(agency_id uuid,carrier_id uuid,status text);
    create table brokers(id uuid primary key default gen_random_uuid(),agency_id uuid,name text,mc text,email text,phone text);
    create table loads(id uuid primary key default gen_random_uuid(),agency_id uuid,carrier_id uuid,load_number text,unique(agency_id,load_number));
    create table dispatcher_assignments(agency_id uuid,user_id uuid,carrier_id uuid,primary key(agency_id,user_id,carrier_id));
    create table dispatchly_private.team_invites(id uuid primary key default gen_random_uuid(),agency_id uuid,email text,role text,code_hash bytea,created_by uuid,created_at timestamptz default now(),expires_at timestamptz,consumed_at timestamptz,revoked_at timestamptz);
    create table dispatchly_private.team_events(agency_id uuid,actor_id uuid,action text,created_at timestamptz default now());
    create function auth.uid() returns uuid language sql stable as $$select current_setting('qa.uid')::uuid$$;
    create function dispatchly_private.has_role(a uuid,r text[]) returns boolean language sql stable as $$
      select exists(select 1 from public.agency_members where agency_id=a and user_id=auth.uid() and status='active' and role=any(r))$$;
    create function dispatchly_private.platform_entitled(uuid) returns boolean language sql as $$select true$$;
    create function dispatchly_private.can_access_carrier(a uuid,c uuid) returns boolean language sql as $$
      select exists(select 1 from public.agency_carriers where agency_id=a and carrier_id=c)$$;
    create function dispatchly_private.confirmed_email() returns text language sql as $$select email from auth.users where id=auth.uid()$$;
    create function dispatchly_private.team_log(uuid,text,jsonb) returns void language sql as $$
      insert into dispatchly_private.team_events(agency_id,actor_id,action) values($1,auth.uid(),$2)$$;
    create function public.dispatchly_create_broker(uuid,text,text,text,text) returns uuid language sql as $$
      insert into public.brokers(agency_id,name,mc,email,phone) values($1,$2,$3,$4,$5) returning id$$;
    create function public.dispatchly_create_load(uuid,uuid,uuid,text,text,text,date,date,bigint) returns uuid language sql as $$
      insert into public.loads(agency_id,carrier_id,load_number) values($1,$2,$4) returning id$$;
    insert into agencies values ('${agency}','active');
    insert into auth.users values ('${owner}','owner@example.test','fixture'), ('${employee}','employee@example.test',null);
    insert into agency_members(agency_id,user_id,role,status) values ('${agency}','${owner}','owner','active');
    insert into agency_carriers values ('${agency}','${carrier}','active');
    set qa.uid = '${owner}';
  `)
  for (const file of ['20261126000100_confirmed_rate_confirmation_import.sql','20261126000200_employee_activation.sql',
    '20261126000300_saved_rate_confirmation.sql']) {
    await db.exec(readFileSync('supabase/migrations/' + file, 'utf8'))
  }
  const importSql = 'select public.dispatchly_create_imported_load($1,$2,$3,$4,\'Origin\',\'Destination\',current_date,current_date,100)'
  const importLoad = (name, mc, number) => db.query(importSql, [agency, carrier, {p_name:name,p_mc:mc}, number])
  await importLoad('Test Broker', 'MC-555', 'LOAD-1')
  await assert.rejects(importLoad('Other Name', '555', 'LOAD-2'), {code:'23505'})
  await assert.rejects(importLoad('Rollback Broker', '777', 'LOAD-1'), {code:'23505'})
  assert.equal((await db.query('select count(*)::int as total from brokers')).rows[0].total, 1)
  const doc = Buffer.from('%PDF-fixture').toString('base64')
  const attach = "select public.dispatchly_import_load_with_confirmation($1,$2,null,$3,$4,'Origin','Destination',current_date,current_date,100,'rate.pdf','application/pdf',$5) as id"
  const withDocument = (broker, load) => db.query(attach,[agency,carrier,broker,load,doc])
  const saved = await withDocument({p_name:'Different display name',p_mc:'555'},'MATCH-1')
  assert.equal((await db.query('select count(*)::int as total from brokers')).rows[0].total,1)
  await withDocument({p_name:'Additional Broker',p_mc:'999'},'MATCH-2')
  await assert.rejects(withDocument({p_name:'Do Not Persist',p_mc:'666'},'MATCH-2'),{code:'23505'})
  assert.equal((await db.query('select count(*)::int as total from brokers')).rows[0].total,2)
  const fetched=await db.query('select public.dispatchly_get_rate_confirmation($1,$2) as doc',[agency,saved.rows[0].id])
  assert.equal(fetched.rows[0].doc.content,doc)
  await assert.rejects(db.query('select public.dispatchly_get_rate_confirmation($1,$2)',[carrier,saved.rows[0].id]),{code:'42501'})
  const prepare = "select public.dispatchly_prepare_employee($1,'employee@example.test','New Employee',$2,$3) as invitation"
  const setup = await db.query(prepare,[agency,'dispatcher',[carrier]])
  await assert.rejects(db.query(prepare,[agency,'dispatcher',[]]), {code:'P0001'})
  await db.exec(`set qa.uid = '${employee}'`)
  const activate = () => db.query('select public.dispatchly_accept_team_invite($1)',[setup.rows[0].invitation.code])
  await assert.rejects(activate(), {code:'42501'})
  await db.query("update auth.users set encrypted_password='fixture' where id=$1",[employee])
  await activate()
  await assert.rejects(activate(), {code:'P0002'})
  assert.equal((await db.query('select count(*)::int as total from dispatcher_assignments')).rows[0].total, 1)
  await assert.rejects(db.query(prepare,[agency,'manager',[]]), {code:'42501'})
  console.log('PASS PostgreSQL migrations, broker duplicate and rollback, employee password gate, assignment and replay')
}
main().catch(error => { console.error(error); process.exitCode = 1 }).finally(() => db.close())
