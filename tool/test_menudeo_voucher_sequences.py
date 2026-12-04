"""Integration test against an EMPTY, disposable PostgreSQL database.

Requires psycopg and DICSA_TEST_DATABASE_URL (localhost, menudeo_folios_test).
Uses independent connections to exercise real row-lock contention.
"""
import json
import os
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier

import psycopg
from psycopg.conninfo import conninfo_to_dict
from psycopg.types.json import Jsonb

DSN = os.environ['DICSA_TEST_DATABASE_URL']
info = conninfo_to_dict(DSN)
assert info.get('host') in ('localhost', '127.0.0.1')
assert info.get('dbname') == 'menudeo_folios_test'
ROOT = Path(__file__).resolve().parents[1]
ACTOR = str(uuid.uuid4())


def connection(authenticated=True):
    c = psycopg.connect(DSN, autocommit=True)
    if authenticated:
        c.execute("select set_config('request.jwt.claim.sub', %s, false)", (ACTOR,))
        c.execute('set role authenticated')
    return c


def migration(name):
    return (ROOT / 'supabase/migrations' / name).read_text()


def snapshot(c):
    return [c.execute(f'select to_jsonb(t) from {table} t order by id').fetchall()
            for table in ('men_cash_vouchers', 'men_cash_voucher_lines')]


def watermark(c, kind):
    return c.execute('select last_value from men_cash_voucher_sequences where voucher_type=%s', (kind,)).fetchone()[0]


def create(c, kind='deposit', folio=None, request=None, bad_line=False):
    voucher = dict(voucher_date='2026-12-04', voucher_type=kind, folio=folio,
                   person_label='PRUEBA', person_label_snapshot='PRUEBA',
                   rubric='PRUEBA', rubric_label_snapshot='PRUEBA')
    lines = [dict(concept='PRUEBA', concept_label_snapshot='PRUEBA', amount=100)]
    if bad_line:
        lines.append(dict(concept=None, concept_label_snapshot='INVALIDO', amount=50))
    return c.execute('select men_create_cash_voucher(%s,%s,%s)',
                     (request or uuid.uuid4(), Jsonb(voucher), Jsonb(lines))).fetchone()[0]


def fails(action, code):
    try:
        action()
    except psycopg.Error as error:
        assert error.sqlstate == code, (error.sqlstate, str(error))
    else:
        raise AssertionError(f'Expected {code}')


with connection(False) as c:
    assert c.execute("select to_regclass('public.men_cash_vouchers')").fetchone()[0] is None
    c.execute("""
      create role authenticated; create role anon; create schema auth;
      create function auth.uid() returns uuid language sql stable as $$
        select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
      grant usage on schema auth to authenticated;
      create table men_cash_cuts(id uuid primary key default gen_random_uuid(),
        opened_at timestamptz default now(), closed_at timestamptz);
      grant select, update on men_cash_cuts to authenticated;
      insert into men_cash_cuts default values;
    """)
    c.execute(migration('20260414123000_create_menudeo_cash_vouchers.sql'))
    c.execute('alter table men_cash_vouchers add column cash_cut_id uuid references men_cash_cuts(id)')
    c.execute(migration('20260629124500_persist_menudeo_voucher_catalog_snapshots.sql'))
    c.execute("""
      insert into men_cash_vouchers(voucher_date,folio,voucher_type,person_label,rubric)
        select '2026-01-01', n::text,'deposit','HISTORICO','HISTORICO' from generate_series(1,999) n;
      insert into men_cash_vouchers(voucher_date,folio,voucher_type,person_label,rubric)
        values ('2026-01-01','SIN-NUMERO','deposit','HISTORICO','HISTORICO'),
               ('2026-01-01','0000998','deposit','HISTORICO','HISTORICO'),
               ('2026-01-01','G-99999','expense','HISTORICO','HISTORICO');
      insert into men_cash_voucher_lines(voucher_id,concept,amount)
        select id,'HISTORICO',25 from men_cash_vouchers;
    """)
    before = snapshot(c)
    c.execute(migration('20261204120000_fix_menudeo_voucher_sequences.sql'))
    assert snapshot(c) == before
    assert c.execute("select men_next_cash_voucher_folio('deposit')").fetchone()[0] == 1010
    # Exercise the original boundary on this disposable database only.
    c.execute("update men_cash_voucher_sequences set last_value=999 where voucher_type='deposit'")
    print('PASS installation preserves all 1002 existing vouchers and lines')

with connection() as c:
    for kind, expected in [('deposit', 1000), ('expense', 100000)]:
        for n in range(expected, expected + 3):
            assert create(c, kind)['folio'] == str(n)
    print('PASS deposits 999 -> 1000 -> 1001 -> 1002; expenses 99999 -> 100000 -> 100001 -> 100002')
    state = snapshot(c)
    latest = watermark(c, 'deposit')
    fails(lambda: create(c, bad_line=True), '23502')
    assert snapshot(c) == state and watermark(c, 'deposit') == latest
    request = uuid.uuid4()
    saved = create(c, request=request)
    state = snapshot(c)
    assert create(c, request=request) == saved
    assert snapshot(c) == state
    fails(lambda: create(c, folio='8888', request=request), '22023')
    assert snapshot(c) == state
    fails(lambda: create(c, folio=saved['folio']), '23505')
    assert snapshot(c) == state
    print('PASS failed lines roll back the whole save; lost-response retries do not duplicate or overwrite')
    c.execute('delete from men_cash_vouchers where id=%s', (saved['id'],))
    assert int(create(c)['folio']) == int(saved['folio']) + 1
    latest = watermark(c, 'deposit')
    assert create(c, folio='D-0009999')['folio'] == 'D-0009999'
    assert int(create(c)['folio']) == latest + 1
    c.execute("""insert into men_cash_vouchers(voucher_date,folio,voucher_type,person_label,rubric)
      values('2026-12-04','12000','deposit','LEGACY','LEGACY')""")
    latest = watermark(c, 'deposit')
    assert int(create(c)['folio']) == latest + 1
    # Reserve the next two numbers, then delete one: both must still be skipped.
    latest = watermark(c, 'deposit')
    reserved = create(c, folio=str(latest + 1))
    create(c, folio=f'D-000{latest + 2}')
    c.execute('delete from men_cash_vouchers where id=%s', (reserved['id'],))
    assert c.execute("select men_next_cash_voucher_folio('deposit')").fetchone()[0] == latest + 3
    assert int(create(c)['folio']) == latest + 3
    fails(lambda: create(c, folio=reserved['folio']), '23505')
    fails(lambda: c.execute("update men_cash_voucher_sequences set last_value=0"), '42501')
    fails(lambda: c.execute("delete from men_cash_voucher_create_receipts"), '42501')
    print('PASS deleted maximum not reused; manual/legacy/prefixed and deleted folios are skipped without jumping series; counters protected')

    # Hold the deposit row lock; expense saves must remain independent.
    with connection() as first, connection() as second:
        first.execute('begin')
        one = create(first)
        with ThreadPoolExecutor(1) as pool:
            pending = pool.submit(create, second)
            time.sleep(0.2)
            assert not pending.done(), 'Second deposit should wait on the row lock'
            create(c, 'expense')
            first.execute('commit')
            assert int(pending.result(timeout=5)['folio']) == int(one['folio']) + 1
    print('PASS actual PostgreSQL contention waits for commit; expense and deposit sequences are independent')

    for kind in ('deposit', 'expense'):
        start = watermark(c, kind)
        barrier = Barrier(12)

        def parallel_save(_):
            with connection() as worker:
                barrier.wait(timeout=5)
                return create(worker, kind)

        with ThreadPoolExecutor(12) as pool:
            results = list(pool.map(parallel_save, range(12)))
        assert sorted(int(r['folio']) for r in results) == list(range(start + 1, start + 13))
        assert len({r['id'] for r in results}) == 12
        # Two requests retried concurrently must resolve to the same ID/folio.
        request = uuid.uuid4()
        with connection() as a, connection() as b, ThreadPoolExecutor(2) as pool:
            r1 = pool.submit(create, a, kind, None, request)
            r2 = pool.submit(create, b, kind, None, request)
            assert r1.result() == r2.result()
    print('PASS 12 simultaneous saves per flow and simultaneous retries produce unique stable folios')

with connection(False) as c:
    # Original rows/lines, including labels, amounts and timestamps, are untouched.
    after = snapshot(c)
    for originals, current in zip(before, after):
        by_id = {r[0]['id']: r[0] for r in current}
        assert all(by_id[r[0]['id']] == r[0] for r in originals)
    c.execute('update men_cash_cuts set closed_at=now()')
with connection() as c:
    state = snapshot(c)
    fails(lambda: create(c), '22023')
    assert snapshot(c) == state
    c.execute('reset role; set role anon')
    fails(lambda: create(c), '42501')
print('PASS history remains unchanged; closed cash sessions and anonymous calls rejected')
