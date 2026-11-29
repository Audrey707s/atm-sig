// Regression coverage for the Production WhatsApp date parser and both guided flows.
// Uses an isolated in-memory PostgreSQL-compatible database; never writes to Production.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { PGlite } from '@electric-sql/pglite'

const read = (path) => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const migration = read('supabase/migrations/20261129050000_whatsapp_datetime_edge_cases.sql')
const guidedMigration = read('supabase/migrations/20261129051000_whatsapp_guided_deadline_context.sql')
function functionSql(source, name) {
  const start = source.indexOf(`CREATE OR REPLACE FUNCTION public.${name}`)
  assert.notEqual(start, -1, `missing migration function: ${name}`)
  const next = source.indexOf('\n\nCREATE OR REPLACE FUNCTION public.', start + 1)
  const commit = source.indexOf('\n\ncommit;', start)
  const end = next >= 0 ? next : commit >= 0 ? commit : source.length
  return source.slice(start, end).trim()
}

const db = new PGlite()
const actor = '895a2716-2c9f-4823-891f-abe4f0e148d1'
try {
  await db.exec(`
    CREATE ROLE authenticated;
    CREATE TYPE public.org_unit_type AS ENUM ('unit','section','department');
    CREATE TABLE public.roles(id integer PRIMARY KEY, level integer NOT NULL);
    CREATE TABLE public.users(id uuid PRIMARY KEY, role_id integer NOT NULL, status text NOT NULL, org_unit_id integer);
    CREATE TABLE public.org_units(id integer PRIMARY KEY, parent_id integer, name text, type public.org_unit_type);
    CREATE TABLE public.task_categories(id integer PRIMARY KEY, org_unit_id integer, name text, is_active boolean);
    INSERT INTO public.roles VALUES (6,6);
    INSERT INTO public.users VALUES ('${actor}',6,'aktif',1);
    CREATE FUNCTION public.wa_operation_catalog() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
      SELECT '{"task_create":{"minimumRole":2,"fields":{"judul":"Judul","mulai":"Tanggal mulai","tenggat":"Tenggat","seksi":"Seksi"},"required":["judul","mulai","tenggat"],"task":false}}'::jsonb
    $$;
    CREATE FUNCTION public.wa_parse_form(text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.can_manage_org_unit(integer) RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT true $$;
  `)
  await db.exec(functionSql(migration, 'wa_natural_timestamp'))
  await db.exec(functionSql(guidedMigration, 'atm_ai_guided_fields'))
  await db.exec(functionSql(migration, 'wa_task_create_draft'))

  const { rows: [{ today }] } = await db.query("select (now() at time zone 'Asia/Jakarta')::date::text today")
  const plusDays = async (n) => (await db.query(
    "select ((now() at time zone 'Asia/Jakarta')::date + $1::int)::text d", [n]
  )).rows[0].d
  const tomorrow = await plusDays(1)
  const dayAfter = await plusDays(2)
  const cases = [
    ['besok jam 4.30', null],
    ['senin depan jam 4.30', null],
    ['besok senin jam 4.30', null],
    ['BESOK JAM 4.30', null],
    ['besok jam 4.30 sore', `${tomorrow} 16:30`],
    ['besok jam 16.30', `${tomorrow} 16:30`],
    ['besok jam 04.30', `${tomorrow} 04:30`],
    ['besok jam 12 siang', `${tomorrow} 12:00`],
    ['besok jam 12 pagi', `${tomorrow} 00:00`],
    ['besok jam 12 malam', `${dayAfter} 00:00`],
    ['jam 12.30 malam besok', `${dayAfter} 00:30`],
    ['besok jam 04.30 dini hari', `${tomorrow} 04:30`],
    ['besok jam 4 malam', null],
    ['30 November 2026 jam 16.30', '2026-11-30 16:30'],
    ['2026-02-30 08:00', null],
    ['besok jam 24.00', null],
    ['besok jam 16.60', null],
  ]
  for (const [input, expected] of cases) {
    const { rows: [{ result }] } = await db.query('select public.wa_natural_timestamp($1) result', [input])
    assert.equal(result, expected, `date parser mismatch for: ${input}`)
  }

  const nativeAmbiguous = (await db.query(
    'select public.wa_task_create_draft($1::uuid,$2::jsonb,$3) result',
    [actor, JSON.stringify({ judul: 'meet senin sore' }), 'senin depan jam 4.30']
  )).rows[0].result
  assert.match(nativeAmbiguous.prompt, /masih ambigu/i)
  assert.equal(nativeAmbiguous.data.judul, 'meet senin sore')

  const nativeStart = (await db.query(
    'select public.wa_task_create_draft($1::uuid,$2::jsonb,$3) result',
    [actor, JSON.stringify({ judul: 'meet senin sore' }), 'besok jam 16.30']
  )).rows[0].result
  assert.equal(nativeStart.data.mulai, `${tomorrow} 16:30`)
  assert.match(nativeStart.prompt, /tenggat/i)

  const nativeDeadline = (await db.query(
    'select public.wa_task_create_draft($1::uuid,$2::jsonb,$3) result',
    [actor, JSON.stringify({ judul: 'meet senin sore', mulai: `${tomorrow} 16:30` }), 'besok jam 15.30']
  )).rows[0].result
  assert.match(nativeDeadline.prompt, /30-11-2026 16:30|waktu mulai tercatat/i)
  assert.equal(nativeDeadline.data.mulai, `${tomorrow} 16:30`)
  assert.equal(nativeDeadline.data.tenggat, undefined)

  const agentAmbiguous = (await db.query(
    "select public.atm_ai_guided_fields($1::uuid,'task_create',$2::jsonb,null) result",
    [actor, JSON.stringify({ judul: 'meet senin sore', mulai: 'besok jam 4.30' })]
  )).rows[0].result
  assert.equal(agentAmbiguous.field, 'mulai')
  assert.match(agentAmbiguous.question, /masih ambigu/i)

  const agentDeadline = (await db.query(
    "select public.atm_ai_guided_fields($1::uuid,'task_create',$2::jsonb,null) result",
    [actor, JSON.stringify({ judul: 'meet senin sore', mulai: `${tomorrow} 16:30`, tenggat: `${tomorrow} 15:30` })]
  )).rows[0].result
  assert.equal(agentDeadline.field, 'tenggat')
  assert.match(agentDeadline.question, /16:30 WIB.*15:30 WIB/)
  console.log(`WhatsApp date regressions passed (${cases.length} parser cases + 5 guided-flow cases; today WIB ${today}).`)
} finally {
  await db.close()
}
