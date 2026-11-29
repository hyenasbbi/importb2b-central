create or replace function public.importb2b_add_receivable_amount(p_id uuid,p_amount numeric,p_reason text,p_expected_total numeric) returns void language plpgsql security invoker set search_path='' as $$
declare r public.receivables;
begin
if auth.uid() is null then raise exception 'No autenticado'; end if;
if p_amount is null or p_amount<=0 or p_amount::text in ('NaN','Infinity','-Infinity') or round(p_amount,2)<=0 then raise exception 'Ingresá un importe mayor a cero'; end if;
if nullif(trim(p_reason),'') is null then raise exception 'Ingresá el motivo'; end if;
select * into r from public.receivables where id=p_id for update;
if r.id is null or r.status in ('paid','cancelled') then raise exception 'Cuenta no disponible'; end if;
if r.total_amount is distinct from p_expected_total then raise exception 'La cuenta cambió. Cerrá y volvé a abrir para revisar el saldo.'; end if;
update public.receivables set total_amount=total_amount+round(p_amount,2),
description=concat_ws(E'\n',nullif(description,''),'Importe agregado '||to_char(now() at time zone 'America/Argentina/Cordoba','DD/MM/YYYY HH24:MI')||' · $'||round(p_amount,2)::text||' · '||trim(p_reason)),
updated_at=now() where id=p_id;
end $$;
revoke all on function public.importb2b_add_receivable_amount(uuid,numeric,text,numeric) from public,anon;
grant execute on function public.importb2b_add_receivable_amount(uuid,numeric,text,numeric) to authenticated;
CREATE OR REPLACE FUNCTION public.importb2b_reconcile_finance_commented(p_method text, p_holder text, p_target_balance numeric, p_comment text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_method text := lower(trim(coalesce(p_method,'')));
  v_holder text := lower(trim(coalesce(p_holder,'')));
  v_target numeric := coalesce(p_target_balance,0);
  v_current numeric := 0;
  v_delta numeric := 0;
  v_kind text;
  v_currency text;
  v_label text;
  v_quote numeric := null;
  v_ars numeric := 0;
  v_id uuid;
begin
  if v_uid is null then raise exception 'No autenticado'; end if;
    if v_uid not in ('9503c97f-e84e-467c-b22e-14745e6f62d9'::uuid,'ff1ccd91-3b9a-4c37-bf19-dd28adabbb39'::uuid) then raise exception 'No autorizado'; end if;
  if nullif(trim(p_comment),'') is null then raise exception 'Ingresá un comentario'; end if;
  if v_target::text in ('NaN','Infinity','-Infinity') then raise exception 'Saldo inválido'; end if;
  if v_method not in ('efectivo','transferencia','usdt') then raise exception 'Método inválido'; end if;
  if v_holder not in ('nahuel','esteban') then raise exception 'Titular inválido'; end if;

  if v_method='efectivo' then
    select coalesce(sum(case when kind='income' then amount else -amount end),0)
      into v_current
    from public.movements
    where currency='ARS' and payment_method='efectivo'
      and lower(coalesce(cash_holder,''))=v_holder;
    v_currency:='ARS'; v_label:='Efectivo';
  elsif v_method='transferencia' then
    select coalesce(sum(case when kind='income' then amount else -amount end),0)
      into v_current
    from public.movements
    where currency='ARS' and payment_method='transferencia'
      and lower(coalesce(transfer_holder,''))=v_holder;
    v_currency:='ARS'; v_label:='Transferencias';
  else
    select coalesce(sum(case when kind='income' then amount else -amount end),0)
      into v_current
    from public.movements
    where currency='USDT' and payment_method='usdt'
      and lower(coalesce(usdt_holder,''))=v_holder;
    v_currency:='USDT'; v_label:='USDT';
  end if;

  v_delta := v_target - v_current;
  if abs(v_delta) < 0.000001 then
    return jsonb_build_object(
      'changed',false,'method',v_method,'holder',v_holder,
      'previous_balance',v_current,'new_balance',v_target,'delta',0
    );
  end if;

  v_kind := case when v_delta>0 then 'income' else 'expense' end;

  if v_currency='USDT' then
    select sell_ars into v_quote
    from public.quote_snapshots
    order by captured_at desc
    limit 1;
    v_ars := abs(v_delta) * coalesce(v_quote,0);
  else
    v_ars := abs(v_delta);
  end if;

  insert into public.movements(
    kind,amount,currency,payment_method,category,description,
    occurred_at,quote_type,quote_ars,ars_equivalent,created_by,
    source_type,cash_holder,transfer_holder,usdt_holder
  )
  values(
    v_kind,abs(v_delta),v_currency,v_method,'RECUENTO DE CAJA',
    case when v_kind='income' then 'Ingreso por recuento · ' else 'Egreso por recuento · ' end
      || v_label || ' · ' || initcap(v_holder) || ' · ' || trim(p_comment),
    now(),
    case when v_currency='USDT' then 'sell' else null end,
    case when v_currency='USDT' then v_quote else null end,
    v_ars,v_uid,'finance_recount',
    case when v_method='efectivo' then v_holder else null end,
    case when v_method='transferencia' then v_holder else null end,
    case when v_method='usdt' then v_holder else null end
  )
  returning id into v_id;

  insert into public.audit_log(entity_type,entity_id,action,actor_id,new_data)
  values(
    'movement',v_id,'RECONCILE',v_uid,
    jsonb_build_object(
      'method',v_method,'holder',v_holder,'previous_balance',v_current,
      'new_balance',v_target,'delta',v_delta,'comment',trim(p_comment)
    )
  );

  return jsonb_build_object(
    'changed',true,'movement_id',v_id,'method',v_method,'holder',v_holder,
    'previous_balance',v_current,'new_balance',v_target,'delta',v_delta,'kind',v_kind
  );
end;
$function$
