alter table public.importb2b_expenses add column payment_splits jsonb, add column request_id uuid;
create unique index importb2b_expense_request_unique on public.importb2b_expenses(owner_id,request_id) where request_id is not null;
create or replace function public.importb2b_create_split_expense(p_payload jsonb,p_splits jsonb,p_request_id uuid) returns jsonb language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); r jsonb; eid bigint; mid uuid; x jsonb; a numeric; total numeric:=0; target numeric; ids jsonb:='[]'; d date;
begin
if uid is null or p_request_id is null then raise exception 'Solicitud inválida'; end if;
perform pg_advisory_xact_lock(hashtextextended(uid::text||p_request_id::text,0));
select id into eid from public.importb2b_expenses where owner_id=uid and request_id=p_request_id;
if found then return jsonb_build_object('expense_id',eid); end if;
target:=(p_payload->>'amountArs')::numeric;
d:=(p_payload->>'date')::date;
if target is null or target<=0 or target::text in ('NaN','Infinity','-Infinity') then raise exception 'Ingresá el monto ARS'; end if;
if jsonb_typeof(p_splits) is distinct from 'array' or jsonb_array_length(p_splits) not between 1 and 4 then raise exception 'Distribución inválida'; end if;
for x in select value from jsonb_array_elements(p_splits) loop
a:=(x->>'amount')::numeric;
if a is null or a<=0 or a::text in ('NaN','Infinity','-Infinity') or x->>'method' is null or x->>'holder' is null or x->>'method' not in ('efectivo','transferencia') or x->>'holder' not in ('nahuel','esteban') then raise exception 'Cuenta o importe inválido'; end if;
total:=total+round(a,2);
end loop;
if total<>round(target,2) then raise exception 'La suma de los pagos debe coincidir con el gasto'; end if;
r:=public.importb2b_create_expense(d,p_payload->>'type',p_payload->>'provider',p_payload->>'description',round(target,2),(p_payload->>'amountUsd')::numeric,(p_payload->>'dollarRate')::numeric,(p_payload->>'orderId')::bigint,null,null,null);
eid:=(r->>'expense_id')::bigint;
for x in select value from jsonb_array_elements(p_splits) loop
a:=round((x->>'amount')::numeric,2);
insert into public.movements(kind,amount,currency,payment_method,category,description,occurred_at,ars_equivalent,created_by,source_type,cash_holder,transfer_holder)
values('expense',a,'ARS',x->>'method',upper(coalesce(p_payload->>'type','GASTO')),'Gasto #'||eid::text||' · '||coalesce(p_payload->>'description','')||' · pago dividido',d::timestamp at time zone 'America/Argentina/Cordoba',a,uid,'manual',case when x->>'method'='efectivo' then x->>'holder' end,case when x->>'method'='transferencia' then x->>'holder' end) returning id into mid;
ids:=ids||jsonb_build_array(x||jsonb_build_object('movement_id',mid));
end loop;
update public.importb2b_expenses set payment_splits=ids,request_id=p_request_id where id=eid;
return jsonb_build_object('expense_id',eid,'payments',ids);
end $$;
revoke all on function public.importb2b_create_split_expense(jsonb,jsonb,uuid) from public,anon;
grant execute on function public.importb2b_create_split_expense(jsonb,jsonb,uuid) to authenticated;
create or replace function public.importb2b_delete_split_expense(p_id bigint) returns void language plpgsql security invoker set search_path='' as $$
declare e public.importb2b_expenses;x jsonb;
begin
if auth.uid() is null then raise exception 'No autenticado';end if;
select * into e from public.importb2b_expenses where id=p_id for update;
if e.id is null or e.payment_splits is null then raise exception 'Gasto dividido no encontrado';end if;
for x in select value from jsonb_array_elements(e.payment_splits) loop
if exists(select 1 from public.movements where id=(x->>'movement_id')::uuid) then perform public.importb2b_delete_manual_movement((x->>'movement_id')::uuid);end if;
end loop;
delete from public.importb2b_expenses where id=e.id;
end $$;
revoke all on function public.importb2b_delete_split_expense(bigint) from public,anon;
grant execute on function public.importb2b_delete_split_expense(bigint) to authenticated;
