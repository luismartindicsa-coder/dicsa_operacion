begin;

-- Seed while legacy writers are blocked. No existing voucher or line is changed.
set local lock_timeout = '10s';
lock table public.men_cash_vouchers in share row exclusive mode;

create table public.men_cash_voucher_sequences (
  voucher_type text primary key check (voucher_type in ('deposit', 'expense')),
  last_value bigint not null check (last_value >= 0)
);
insert into public.men_cash_voucher_sequences (voucher_type, last_value)
-- Deposits resume at 1010 as explicitly selected by the operator. Historical
-- manual series (10001, 100076, etc.) remain reserved without moving this series.
select seed.voucher_type, case when seed.voucher_type = 'deposit' then 1009::bigint
else greatest(seed.floor_value, coalesce(max(
  nullif(regexp_replace(v.folio, '[^0-9]', '', 'g'), '')::bigint
), 0)) end
from (values ('deposit', 250::bigint), ('expense', 18420::bigint))
  as seed(voucher_type, floor_value)
left join public.men_cash_vouchers v on v.voucher_type = seed.voucher_type
group by seed.voucher_type, seed.floor_value;

alter table public.men_cash_voucher_sequences enable row level security;
revoke all on public.men_cash_voucher_sequences from public, anon, authenticated;
grant select on public.men_cash_voucher_sequences to authenticated;
create policy men_cash_voucher_sequences_read on public.men_cash_voucher_sequences
  for select to authenticated using (true);

-- Keep issued numeric identities even if the corresponding voucher is deleted.
-- Historical aliases (e.g. 00999 and 999) reserve the same number, unchanged.
create table public.men_cash_voucher_issued_folios (
  voucher_type text not null check (voucher_type in ('deposit', 'expense')),
  numeric_folio bigint not null,
  primary key (voucher_type, numeric_folio)
);
insert into public.men_cash_voucher_issued_folios(voucher_type, numeric_folio)
select distinct voucher_type, nullif(regexp_replace(folio, '[^0-9]', '', 'g'), '')::bigint
from public.men_cash_vouchers where regexp_replace(folio, '[^0-9]', '', 'g') <> '';
alter table public.men_cash_voucher_issued_folios enable row level security;
revoke all on public.men_cash_voucher_issued_folios from public, anon, authenticated;
grant select on public.men_cash_voucher_issued_folios to authenticated;
create policy men_cash_voucher_issued_folios_read on public.men_cash_voucher_issued_folios
  for select to authenticated using (true);

-- This is only a preview; the trigger assigns/reserves the final value on save.
create function public.men_next_cash_voucher_folio(p_voucher_type text)
returns bigint language plpgsql stable security invoker
set search_path = pg_catalog, public
as $$
declare candidate bigint;
begin
  select last_value + 1 into candidate from public.men_cash_voucher_sequences
    where voucher_type = p_voucher_type;
  if not found then raise exception 'Tipo de voucher inválido.' using errcode = '22023'; end if;
  while exists (select 1 from public.men_cash_voucher_issued_folios
      where voucher_type = p_voucher_type and numeric_folio = candidate) loop
    candidate := candidate + 1;
  end loop;
  return candidate;
end;
$$;
revoke all on function public.men_next_cash_voucher_folio(text) from public, anon;
grant execute on function public.men_next_cash_voucher_folio(text) to authenticated;

-- Fail rather than renumber anything if a legacy database contains duplicates.
create unique index if not exists men_cash_vouchers_type_folio_uidx
  on public.men_cash_vouchers(voucher_type, folio);

create function public.assign_men_cash_voucher_folio()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare assigned bigint; numeric_folio bigint;
begin
  if new.voucher_type is null or new.voucher_type not in ('deposit', 'expense') then
    raise exception 'Tipo de voucher inválido.' using errcode = '22023';
  end if;
  if tg_op = 'UPDATE' and new.folio is not distinct from old.folio
      and new.voucher_type is not distinct from old.voucher_type then
    return new;
  end if;
  if new.folio is null or btrim(new.folio) = '' then
    if tg_op <> 'INSERT' then
      raise exception 'No se puede regenerar el folio de un voucher existente.' using errcode = '22023';
    end if;
    -- UPDATE holds the type's row lock until the entire save commits/rolls back.
    loop
      update public.men_cash_voucher_sequences set last_value = last_value + 1
        where voucher_type = new.voucher_type returning last_value into assigned;
      if not found then raise exception 'Consecutivo de Menudeo no configurado.'; end if;
      insert into public.men_cash_voucher_issued_folios(voucher_type, numeric_folio)
        values(new.voucher_type, assigned) on conflict do nothing;
      exit when found;
    end loop;
    new.folio := assigned::text;
  else
    -- Manual/legacy writes reserve the number under the same type lock. Deposits
    -- keep the selected series; expenses retain their historical max+1 rule.
    numeric_folio := nullif(regexp_replace(new.folio, '[^0-9]', '', 'g'), '')::bigint;
    update public.men_cash_voucher_sequences
      set last_value = case when new.voucher_type = 'expense'
        then greatest(last_value, coalesce(numeric_folio, 0)) else last_value end
      where voucher_type = new.voucher_type;
    if numeric_folio is not null then
      insert into public.men_cash_voucher_issued_folios(voucher_type, numeric_folio)
        values(new.voucher_type, numeric_folio);
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.assign_men_cash_voucher_folio() from public, anon, authenticated;
create trigger trg_assign_men_cash_voucher_folio
  before insert or update of folio, voucher_type on public.men_cash_vouchers
  for each row execute function public.assign_men_cash_voucher_folio();

-- A repeated creation request after a lost response returns the same voucher.
create table public.men_cash_voucher_create_receipts (
  actor_id uuid not null default auth.uid(),
  request_id uuid not null,
  request_body jsonb not null,
  result jsonb not null,
  primary key (actor_id, request_id)
);
alter table public.men_cash_voucher_create_receipts enable row level security;
revoke all on public.men_cash_voucher_create_receipts from public, anon, authenticated;
grant select, insert on public.men_cash_voucher_create_receipts to authenticated;
create policy men_cash_voucher_create_receipts_own on public.men_cash_voucher_create_receipts
  for all to authenticated using (actor_id = auth.uid()) with check (actor_id = auth.uid());

create function public.men_create_cash_voucher(
  p_request_id uuid, p_voucher jsonb, p_lines jsonb
) returns jsonb language plpgsql security invoker
set search_path = pg_catalog, public
set lock_timeout = '10s'
as $$
declare
  body jsonb := jsonb_build_object('voucher', p_voucher, 'lines', p_lines);
  prior public.men_cash_voucher_create_receipts;
  saved public.men_cash_vouchers;
  open_cut_id uuid;
  result jsonb;
begin
  if auth.uid() is null then raise exception 'Se requiere una sesión.' using errcode = '42501'; end if;
  if p_request_id is null or p_voucher is null or p_lines is null
      or jsonb_typeof(p_voucher) <> 'object' or jsonb_typeof(p_lines) <> 'array' then
    raise exception 'Solicitud de voucher inválida.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('men-voucher:' || auth.uid()::text || p_request_id::text, 0));
  select * into prior from public.men_cash_voucher_create_receipts
    where actor_id = auth.uid() and request_id = p_request_id;
  if found then
    if prior.request_body <> body then
      raise exception 'La solicitud cambió durante el reintento. Recupera el voucher guardado antes de editarlo.' using errcode = '22023';
    end if;
    return prior.result;
  end if;
  if jsonb_array_length(p_lines) = 0 then
    raise exception 'El voucher necesita al menos un renglón.' using errcode = '22023';
  end if;
  -- Do not accept a stale/closed cash session from the client.
  select id into open_cut_id from public.men_cash_cuts
    where closed_at is null order by opened_at desc, id limit 1 for share;
  if not found then
    raise exception 'No hay una caja abierta en Menudeo. Abre caja antes de guardar depósitos o gastos.' using errcode = '22023';
  end if;
  insert into public.men_cash_vouchers (
    voucher_date, folio, voucher_type, cash_cut_id,
    person_catalog_id, person_label, person_label_snapshot,
    rubric_catalog_id, rubric, rubric_label_snapshot, comment, total_amount
  ) values (
    (p_voucher->>'voucher_date')::date, p_voucher->>'folio', p_voucher->>'voucher_type', open_cut_id,
    coalesce(p_voucher->>'person_catalog_id', ''), p_voucher->>'person_label', p_voucher->>'person_label_snapshot',
    coalesce(p_voucher->>'rubric_catalog_id', ''), p_voucher->>'rubric', p_voucher->>'rubric_label_snapshot',
    coalesce(p_voucher->>'comment', ''), (select sum((x->>'amount')::numeric) from jsonb_array_elements(p_lines) x)
  ) returning * into saved;
  insert into public.men_cash_voucher_lines (
    voucher_id, line_order, concept_catalog_id, concept, concept_label_snapshot,
    unit, quantity, company, driver, destination, subconcept, subconcept_snapshot,
    mode, mode_snapshot, amount, comment
  ) select saved.id, ordinal::integer,
    coalesce(line->>'concept_catalog_id', ''), line->>'concept', line->>'concept_label_snapshot',
    coalesce(line->>'unit', ''), coalesce(line->>'quantity', ''), coalesce(line->>'company', ''),
    coalesce(line->>'driver', ''), coalesce(line->>'destination', ''), coalesce(line->>'subconcept', ''),
    coalesce(line->>'subconcept_snapshot', ''), coalesce(line->>'mode', ''), coalesce(line->>'mode_snapshot', ''),
    (line->>'amount')::numeric, coalesce(line->>'comment', '')
  from jsonb_array_elements(p_lines) with ordinality as entries(line, ordinal);
  result := jsonb_build_object('id', saved.id, 'folio', saved.folio);
  insert into public.men_cash_voucher_create_receipts(actor_id, request_id, request_body, result)
    values (auth.uid(), p_request_id, body, result);
  return result;
end;
$$;
revoke all on function public.men_create_cash_voucher(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.men_create_cash_voucher(uuid, jsonb, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
