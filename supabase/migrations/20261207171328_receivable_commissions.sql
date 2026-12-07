-- Commission is withheld from this collection. Only net cash enters Finance.
-- amount / ars_equivalent continue to mean the gross amount applied to the receivable.
alter table public.receivable_payments
 add column commission_percent numeric(5,2) not null default 0 check(commission_percent>=0 and commission_percent<100),
 add column commission_amount numeric(18,4) not null default 0 check(commission_amount>=0 and commission_amount<amount),
 add column commission_ars numeric(18,4) not null default 0 check(commission_ars>=0 and commission_ars<=ars_equivalent),
 add column commission_note text,
 add column commission_beneficiary text,
 add column net_amount numeric(18,4) generated always as (amount-commission_amount) stored,
 add column net_ars numeric(18,4) generated always as (ars_equivalent-commission_ars) stored;

create or replace function public.importb2b_collect_receivable_commission(p_id uuid,p_amount numeric,p_method text,p_holder text,p_rate numeric,p_request_id uuid,p_commission_percent numeric,p_comment text)
returns uuid language plpgsql security invoker set search_path='' as $$
declare r public.receivables; old public.receivable_payments; amount numeric; rate numeric; ars numeric; mid uuid; pid uuid; pct numeric; commission numeric; commission_ars numeric; net numeric; net_ars numeric; comment text;
begin
 if auth.uid() is null then raise exception 'Iniciá sesión'; end if;
 if p_request_id is null then raise exception 'Falta identificador del cobro'; end if;
 if p_method is null or p_method not in ('transferencia','efectivo','usdt') or p_holder is null or p_holder not in ('nahuel','esteban') then raise exception 'Revisá método y titular'; end if;
 if p_amount is null or p_amount::text in ('NaN','Infinity','-Infinity') or p_amount<=0 then raise exception 'Ingresá un importe positivo'; end if;
 if p_commission_percent is null or p_commission_percent::text in ('NaN','Infinity','-Infinity') or p_commission_percent<0 or p_commission_percent>=100 then raise exception 'La comisión debe ser entre 0%% y menos de 100%%'; end if;
 pct:=round(p_commission_percent,2);
 if pct>=100 then raise exception 'La comisión debe ser menor a 100%%'; end if;
 comment:=case when pct>0 then coalesce(nullif(trim(p_comment),''),'Comisión por venta retenida por el revendedor') end;
 amount:=round(p_amount,case when p_method='usdt' then 4 else 2 end);
 rate:=case when p_method='usdt' then round(p_rate,4) end;
 if p_method='usdt' and (rate is null or rate<=0 or rate::text in ('NaN','Infinity','-Infinity')) then raise exception 'Ingresá la cotización ARS por USDT'; end if;
 ars:=round(case when p_method='usdt' then amount*rate else amount end,2);
 if amount<=0 or ars<=0 then raise exception 'Importe demasiado pequeño'; end if;
 commission:=round(amount*pct/100,case when p_method='usdt' then 4 else 2 end);
 commission_ars:=round(case when p_method='usdt' then commission*rate else commission end,2);
 net:=amount-commission; net_ars:=ars-commission_ars;
 if net<=0 or net_ars<=0 then raise exception 'La comisión debe dejar un neto positivo'; end if;
 select * into r from public.receivables where id=p_id for update;
 if r.id is null then raise exception 'Cuenta no disponible'; end if;
 select * into old from public.receivable_payments where created_by=auth.uid() and request_id=p_request_id;
 if old.id is not null then
  if old.receivable_id<>p_id or old.amount<>amount or old.payment_method<>p_method or old.quote_ars is distinct from rate or coalesce(old.cash_holder,old.transfer_holder,old.usdt_holder)<>p_holder or old.commission_percent<>pct or old.commission_note is distinct from comment then raise exception 'El identificador corresponde a otro cobro'; end if;
  return old.id;
 end if;
 if r.status in ('paid','cancelled') then raise exception 'Esta cuenta ya está cerrada'; end if;
 if ars>r.total_amount-r.paid_amount then raise exception 'El equivalente en pesos supera el saldo pendiente'; end if;
 insert into public.movements(kind,amount,currency,payment_method,category,description,occurred_at,quote_type,quote_ars,ars_equivalent,created_by,cash_holder,transfer_holder,usdt_holder,source_type,source_id)
 values('income',net,case when p_method='usdt' then 'USDT' else 'ARS' end,p_method,'COBRO DE CLIENTE','Cobro a '||r.client_name||case when pct>0 then ' · Neto con comisión retenida '||pct::text||'%' else '' end,now(),case when p_method='usdt' then 'buy' end,rate,net_ars,auth.uid(),case when p_method='efectivo' then p_holder end,case when p_method='transferencia' then p_holder end,case when p_method='usdt' then p_holder end,'receivable',r.id) returning id into mid;
 insert into public.receivable_payments(receivable_id,amount,payment_method,cash_holder,transfer_holder,usdt_holder,quote_type,quote_ars,ars_equivalent,movement_id,created_by,request_id,commission_percent,commission_amount,commission_ars,commission_note,commission_beneficiary)
 values(r.id,amount,p_method,case when p_method='efectivo' then p_holder end,case when p_method='transferencia' then p_holder end,case when p_method='usdt' then p_holder end,case when p_method='usdt' then 'buy' end,rate,ars,mid,auth.uid(),p_request_id,pct,commission,commission_ars,comment,case when pct>0 then r.client_name end) returning id into pid;
 update public.receivables set paid_amount=paid_amount+ars,status=case when paid_amount+ars>=total_amount then 'paid' else 'partial' end,updated_at=now() where id=r.id;
 if pct>0 then
  insert into public.audit_log(entity_type,entity_id,action,actor_id,old_data,new_data)
  values('receivable',r.id,'UPDATE',auth.uid(),to_jsonb(r),jsonb_build_object('event','receivable_commission_collection','payment_id',pid,'movement_id',mid,'sale_id',case when r.source_type='sale' then r.source_id end,'client',r.client_name,'currency',case when p_method='usdt' then 'USDT' else 'ARS' end,'gross_amount',amount,'gross_ars',ars,'commission_percent',pct,'commission_amount',commission,'commission_ars',commission_ars,'net_amount',net,'net_ars',net_ars,'quote_ars',rate,'pending_ars',r.total_amount-r.paid_amount-ars,'comment',comment));
 end if;
 return pid;
end $$;
revoke all on function public.importb2b_collect_receivable_commission(uuid,numeric,text,text,numeric,uuid,numeric,text) from public,anon;
grant execute on function public.importb2b_collect_receivable_commission(uuid,numeric,text,text,numeric,uuid,numeric,text) to authenticated;


-- Keep cached clients on the same validated implementation with no commission by default.
create or replace function public.importb2b_collect_receivable_currency(p_id uuid,p_amount numeric,p_method text,p_holder text,p_rate numeric,p_request_id uuid)
returns uuid language plpgsql security invoker set search_path='' as $$
begin
 return public.importb2b_collect_receivable_commission(p_id,p_amount,p_method,p_holder,p_rate,p_request_id,0,null);
end $$;
revoke all on function public.importb2b_collect_receivable_currency(uuid,numeric,text,text,numeric,uuid) from public,anon;
grant execute on function public.importb2b_collect_receivable_currency(uuid,numeric,text,text,numeric,uuid) to authenticated;
