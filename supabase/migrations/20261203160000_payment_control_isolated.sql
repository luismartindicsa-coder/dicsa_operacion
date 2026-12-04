begin;
-- Isolated planning/control storage: no operational triggers or foreign keys.
create table public.finanzas_payment_control_plans (
 id text primary key,
 revision integer not null check(revision>0),
 document jsonb not null check(jsonb_typeof(document)='object'),
 updated_at timestamptz not null default now(),
 updated_by uuid not null references auth.users(id)
);
create table public.finanzas_payment_control_history (
 plan_id text not null references public.finanzas_payment_control_plans(id),
 revision integer not null,
 document jsonb not null,
 reason text not null,
 created_at timestamptz not null default now(),
 created_by uuid not null references auth.users(id),
 primary key(plan_id,revision)
);
create function public.finanzas_control_can_manage() returns boolean
language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.profiles where user_id=auth.uid() and is_active=true
 and role in ('admin','direccion','ops_manager','finanzas','contabilidad','accounting'));
$$;
alter table public.finanzas_payment_control_plans enable row level security;
alter table public.finanzas_payment_control_history enable row level security;
revoke all on public.finanzas_payment_control_plans,public.finanzas_payment_control_history from anon,authenticated;
grant select on public.finanzas_payment_control_plans,public.finanzas_payment_control_history to authenticated;
create policy control_read on public.finanzas_payment_control_plans for select to authenticated using(public.finanzas_control_can_manage());
create policy control_history_read on public.finanzas_payment_control_history for select to authenticated using(public.finanzas_control_can_manage());
create function public.finanzas_save_payment_control(p_id text,p_expected_revision integer,p_document jsonb,p_reason text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare prior public.finanzas_payment_control_plans; saved public.finanzas_payment_control_plans; item jsonb; event jsonb; ids text[]:='{}'; total numeric; held numeric; last_day date; field record; previous_item jsonb; previous_events jsonb;
begin
 if not public.finanzas_control_can_manage() then raise exception 'Sin permiso para el control de pagos' using errcode='42501'; end if;
 if p_id is null or length(p_id) not between 1 and 100 or p_expected_revision is null or p_expected_revision<0
 or p_document is null or p_document->>'id' is distinct from p_id or coalesce(length(btrim(p_reason)),0)=0
 or jsonb_typeof(p_document->'entries') is distinct from 'array'
 or jsonb_typeof(p_document->'baseline') is distinct from 'array'
 or jsonb_typeof(p_document->'opening') is distinct from 'object'
 or jsonb_typeof(p_document->'floors') is distinct from 'object'
 or coalesce(p_document->>'start','') !~ '^\d{4}-\d{2}-\d{2}$'
 or coalesce(p_document->>'end','') !~ '^\d{4}-\d{2}-\d{2}$'
 or coalesce(p_document->>'status','') not in ('BORRADOR','APROBADO')
 or coalesce(length(btrim(p_document->>'name')),0)=0
 or (p_document->>'start')::date > (p_document->>'end')::date
 or pg_column_size(p_document)>15000000 then raise exception 'Presupuesto inválido'; end if;
 for field in select key,value from jsonb_each(p_document->'opening') union all select key,value from jsonb_each(p_document->'floors') loop
  if field.key not in ('BANCO','BOVEDA','CAJA') or (field.value<>'null'::jsonb and (jsonb_typeof(field.value)<>'number' or field.value::text::numeric not between 0 and 100000000000000 or field.value::text::numeric<>trunc(field.value::text::numeric))) then raise exception 'Saldo o piso inválido'; end if;
 end loop;
 for item in select value from jsonb_array_elements(p_document->'entries') loop
  if coalesce(length(item->>'id'),0)=0 or (item->>'id')=any(ids)
   or coalesce(length(btrim(item->>'name')),0)=0
   or coalesce(item->>'date','') !~ '^\d{4}-\d{2}-\d{2}$'
   or coalesce(item->>'category','') not in ('COBRANZA','FINANCIAMIENTO','MATERIAL NUEVO','REZAGO','NOMINA','OPERACION','SERVICIOS','IMPUESTOS','CREDITO','TARJETA','OTRO','TRASPASO')
   or coalesce(item->>'kind','') not in ('PAGO','COBRO')
   or coalesce(item->>'channel','') not in ('BANCO','BOVEDA','CAJA','POR_ASIGNAR')
   or coalesce(item->>'confidence','') not in ('CONFIRMADO','META','CONDICIONAL')
   or jsonb_typeof(item->'amount') is distinct from 'number'
   or (item->>'amount')::numeric not between 1 and 100000000000000
   or (item->>'amount')::numeric<>trunc((item->>'amount')::numeric)
   or (item->>'date')::date not between (p_document->>'start')::date and (p_document->>'end')::date
   or jsonb_typeof(item->'events') is distinct from 'array'
   or jsonb_typeof(item->'funding') is distinct from 'array'
   then raise exception 'Partida inválida'; end if;
  ids:=array_append(ids,item->>'id'); total:=0; held:=0; last_day:=null;
  for event in select value from jsonb_array_elements(item->'funding') loop
   if coalesce(event->>'date','') !~ '^\d{4}-\d{2}-\d{2}$' or (event->>'date')::date>(item->>'date')::date
    or jsonb_typeof(event->'amount') is distinct from 'number' or (event->>'amount')::numeric<0 or (event->>'amount')::numeric<>trunc((event->>'amount')::numeric) then raise exception 'Aportación inválida'; end if;
   total:=total+(event->>'amount')::numeric;
  end loop;
  if total>(item->>'amount')::numeric then raise exception 'Las aportaciones exceden el presupuesto'; end if;
  total:=0;
  for event in select value from jsonb_array_elements(item->'events') loop
   if coalesce(event->>'date','') !~ '^\d{4}-\d{2}-\d{2}$' or coalesce(length(btrim(event->>'reference')),0)=0 or coalesce(event->>'type','') not in ('REAL','APARTAR','LIBERAR')
    or jsonb_typeof(event->'amount') is distinct from 'number'
    or (event->>'amount')::numeric not between 1 and 100000000000000
    or (event->>'amount')::numeric<>trunc((event->>'amount')::numeric)
    or (event->>'date')::date not between (p_document->>'start')::date and least((p_document->>'end')::date,(now() at time zone 'America/Mexico_City')::date)
    then raise exception 'Movimiento interno inválido'; end if;
   if last_day is not null and (event->>'date')::date<last_day then raise exception 'Movimientos fuera de secuencia'; end if;
   last_day:=(event->>'date')::date;
   if item->>'channel'='POR_ASIGNAR' then raise exception 'Asigna ubicación antes de registrar'; end if;
   if event->>'type'='REAL' then total:=total+(event->>'amount')::numeric; held:=greatest(0,held-(event->>'amount')::numeric);
   elsif item->>'kind'<>'PAGO' then raise exception 'No se aparta para un cobro';
   elsif event->>'type'='APARTAR' then held:=held+(event->>'amount')::numeric;
   else held:=held-(event->>'amount')::numeric; end if;
   if held<0 or held+total>(item->>'amount')::numeric then raise exception 'Reserva fuera del saldo pendiente'; end if;
  end loop;
  if total>(item->>'amount')::numeric then raise exception 'Registro mayor al presupuesto de la partida'; end if;
 end loop;
 perform pg_advisory_xact_lock(hashtextextended('finanzas-control:'||p_id,0));
 select * into prior from public.finanzas_payment_control_plans where id=p_id for update;
 if coalesce(prior.revision,0)<>p_expected_revision then raise exception 'El presupuesto cambió en otra sesión. Reabre el control antes de guardar.' using errcode='PT409'; end if;
 if prior.document->>'status'='APROBADO' and (p_document->'baseline' is distinct from prior.document->'baseline' or p_document->>'status'<>'APROBADO') then
  raise exception 'La base aprobada es inmutable; registra ajustes sobre el plan vigente';
 end if;
 if prior.revision is not null then
  for previous_item in select value from jsonb_array_elements(prior.document->'entries') loop
   previous_events:=previous_item->'events';
   if jsonb_array_length(previous_events)>0 then
    select value into item from jsonb_array_elements(p_document->'entries') where value->>'id'=previous_item->>'id';
    if item is null or item->>'kind' is distinct from previous_item->>'kind' or item->>'channel' is distinct from previous_item->>'channel'
     or ((select coalesce(jsonb_agg(value order by ordinality),'[]'::jsonb) from jsonb_array_elements(item->'events') with ordinality where ordinality<=jsonb_array_length(previous_events)) is distinct from previous_events
      and not (p_reason like 'Corrección interna:%' and item->>'category'<>'TRASPASO'
       and jsonb_array_length(item->'events')=jsonb_array_length(previous_events)-1
       and item->'events'=(select coalesce(jsonb_agg(value order by ordinality),'[]'::jsonb) from jsonb_array_elements(previous_events) with ordinality where ordinality<jsonb_array_length(previous_events))))
     then raise exception 'Los registros existentes no se borran ni se reasignan'; end if;
    if p_document->'opening' is distinct from prior.document->'opening' or p_document->>'start' is distinct from prior.document->>'start' then raise exception 'No cambies el saldo inicial después de registrar operaciones'; end if;
   end if;
  end loop;
 end if;
 insert into public.finanzas_payment_control_plans(id,revision,document,updated_by)
 values(p_id,p_expected_revision+1,p_document,auth.uid()) on conflict(id) do update
 set revision=excluded.revision,document=excluded.document,updated_by=excluded.updated_by,updated_at=now() returning * into saved;
 insert into public.finanzas_payment_control_history(plan_id,revision,document,reason,created_by)
 values(p_id,saved.revision,p_document,p_reason,auth.uid());
 return to_jsonb(saved);
end $$;
revoke all on function public.finanzas_control_can_manage(),public.finanzas_save_payment_control(text,integer,jsonb,text) from public,anon;
grant execute on function public.finanzas_control_can_manage(),public.finanzas_save_payment_control(text,integer,jsonb,text) to authenticated;
commit;
