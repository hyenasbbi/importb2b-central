-- Keep native currency and the agreed exchange rate on every payment.
alter table public.receivable_payments
 add column usdt_holder text check (usdt_holder in ('nahuel','esteban')),
 add column request_id uuid;
create unique index receivable_payment_request_unique on public.receivable_payments(created_by,request_id) where request_id is not null;

create or replace function public.importb2b_collect_receivable_currency(p_id uuid,p_amount numeric,p_method text,p_holder text,p_rate numeric,p_request_id uuid)
returns uuid language plpgsql security invoker set search_path='' as $$
declare r public.receivables; old public.receivable_payments; amount numeric; rate numeric; ars numeric; mid uuid; pid uuid;
begin
 if auth.uid() is null then raise exception 'Iniciá sesión'; end if;
 if p_request_id is null then raise exception 'Falta identificador del cobro'; end if;
 if p_method is null or p_method not in ('transferencia','efectivo','usdt') or p_holder is null or p_holder not in ('nahuel','esteban') then raise exception 'Revisá método y titular'; end if;
 if p_amount is null or p_amount::text in ('NaN','Infinity','-Infinity') or p_amount<=0 then raise exception 'Ingresá un importe positivo'; end if;
 amount:=round(p_amount,case when p_method='usdt' then 4 else 2 end);
 rate:=case when p_method='usdt' then round(p_rate,4) end;
 if p_method='usdt' and (rate is null or rate<=0 or rate::text in ('NaN','Infinity','-Infinity')) then raise exception 'Ingresá la cotización ARS por USDT'; end if;
 ars:=round(case when p_method='usdt' then amount*rate else amount end,2);
 if amount<=0 or ars<=0 then raise exception 'Importe demasiado pequeño'; end if;
 select * into r from public.receivables where id=p_id for update;
 if r.id is null then raise exception 'Cuenta no disponible'; end if;
 select * into old from public.receivable_payments where created_by=auth.uid() and request_id=p_request_id;
 if old.id is not null then
  if old.receivable_id<>p_id or old.amount<>amount or old.payment_method<>p_method or old.quote_ars is distinct from rate or coalesce(old.cash_holder,old.transfer_holder,old.usdt_holder)<>p_holder then raise exception 'El identificador corresponde a otro cobro'; end if;
  return old.id;
 end if;
 if r.status in ('paid','cancelled') then raise exception 'Esta cuenta ya está cerrada'; end if;
 if ars>r.total_amount-r.paid_amount then raise exception 'El equivalente en pesos supera el saldo pendiente'; end if;
 insert into public.movements(kind,amount,currency,payment_method,category,description,occurred_at,quote_type,quote_ars,ars_equivalent,created_by,cash_holder,transfer_holder,usdt_holder,source_type,source_id)
 values('income',amount,case when p_method='usdt' then 'USDT' else 'ARS' end,p_method,'COBRO DE CLIENTE','Cobro a '||r.client_name,now(),case when p_method='usdt' then 'buy' end,rate,ars,auth.uid(),case when p_method='efectivo' then p_holder end,case when p_method='transferencia' then p_holder end,case when p_method='usdt' then p_holder end,'receivable',r.id) returning id into mid;
 insert into public.receivable_payments(receivable_id,amount,payment_method,cash_holder,transfer_holder,usdt_holder,quote_type,quote_ars,ars_equivalent,movement_id,created_by,request_id)
 values(r.id,amount,p_method,case when p_method='efectivo' then p_holder end,case when p_method='transferencia' then p_holder end,case when p_method='usdt' then p_holder end,case when p_method='usdt' then 'buy' end,rate,ars,mid,auth.uid(),p_request_id) returning id into pid;
 update public.receivables set paid_amount=paid_amount+ars,status=case when paid_amount+ars>=total_amount then 'paid' else 'partial' end,updated_at=now() where id=r.id;
 return pid;
end $$;
revoke all on function public.importb2b_collect_receivable_currency(uuid,numeric,text,text,numeric,uuid) from public,anon;
grant execute on function public.importb2b_collect_receivable_currency(uuid,numeric,text,text,numeric,uuid) to authenticated;

create or replace function public.importb2b_settle_currency(p_id uuid,p_method text,p_holder text,p_amount numeric,p_rate numeric,p_expected_net numeric,p_comment text)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare s public.settlements; m public.movements; amount numeric; rate numeric; ars numeric; mid uuid;
begin
 if auth.uid() is null then raise exception 'Iniciá sesión'; end if;
 if p_method is null or p_method not in ('transferencia','efectivo','usdt') or p_holder is null or p_holder not in ('nahuel','esteban') then raise exception 'Revisá método y titular'; end if;
 if p_amount is null or p_amount<=0 or p_amount::text in ('NaN','Infinity','-Infinity') then raise exception 'Ingresá un importe positivo'; end if;
 amount:=round(p_amount,case when p_method='usdt' then 4 else 2 end);
 rate:=case when p_method='usdt' then round(p_rate,4) end;
 if p_method='usdt' and (rate is null or rate<=0 or rate::text in ('NaN','Infinity','-Infinity')) then raise exception 'Ingresá la cotización ARS por USDT'; end if;
 ars:=round(case when p_method='usdt' then amount*rate else amount end,2);
 if amount<=0 or ars<=0 then raise exception 'Importe demasiado pequeño'; end if;
 select * into s from public.settlements where id=p_id for update;
 if s.id is null or s.status='cancelled' then raise exception 'Liquidación no disponible'; end if;
 if s.status='settled' then raise exception 'Esta liquidación ya fue acreditada'; end if;
 if s.net_amount is distinct from p_expected_net then raise exception 'El neto cambió. Cerrá y revisá la liquidación'; end if;
 if ars>s.gross_amount then raise exception 'El equivalente recibido supera el importe bruto'; end if;
 if ars<>round(s.net_amount,2) and nullif(trim(p_comment),'') is null then raise exception 'Comentá la diferencia con el neto registrado'; end if;
 insert into public.movements(kind,amount,currency,payment_method,category,description,occurred_at,quote_type,quote_ars,ars_equivalent,created_by,cash_holder,transfer_holder,usdt_holder,source_type,source_id)
 values('income',amount,case when p_method='usdt' then 'USDT' else 'ARS' end,p_method,'LIQUIDACIÓN','Liquidación · '||coalesce(s.description,s.provider),now(),case when p_method='usdt' then 'buy' end,rate,ars,auth.uid(),case when p_method='efectivo' then p_holder end,case when p_method='transferencia' then p_holder end,case when p_method='usdt' then p_holder end,'settlement',s.id) returning id into mid;
 update public.settlements set status='settled',fees_amount=gross_amount-ars,settled_at=now(),destination_method=p_method,destination_cash_holder=case when p_method='efectivo' then p_holder end,destination_transfer_holder=case when p_method='transferencia' then p_holder end,movement_id=mid,updated_at=now() where id=s.id;
 insert into public.audit_log(entity_type,entity_id,action,actor_id,old_data,new_data) values('settlement',s.id,'settled',auth.uid(),to_jsonb(s),jsonb_build_object('event','settlement_net_adjustment','gross',s.gross_amount,'previous_net',s.net_amount,'net',ars,'delta',ars-s.net_amount,'fees',s.gross_amount-ars,'effective_percent',round((s.gross_amount-ars)/s.gross_amount*100,4),'reference_date',(now() at time zone 'America/Argentina/Buenos_Aires')::date,'comment',p_comment,'currency',case when p_method='usdt' then 'USDT' else 'ARS' end,'amount',amount,'quote_ars',rate,'holder',p_holder,'movement_id',mid));
 return jsonb_build_object('movement_id',mid,'amount_ars',ars,'amount',amount,'status','settled');
end $$;
revoke all on function public.importb2b_settle_currency(uuid,text,text,numeric,numeric,numeric,text) from public,anon;
grant execute on function public.importb2b_settle_currency(uuid,text,text,numeric,numeric,numeric,text) to authenticated;

create or replace function public.importb2b_register_purchase_currency(p_order_id bigint,p_amount numeric,p_method text,p_holder text,p_request_id uuid,p_rate numeric)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare o public.importb2b_orders; m public.movements; mid uuid; amount numeric; rate numeric; ars numeric; s record;
begin
 if auth.uid() is null then raise exception 'Iniciá sesión'; end if;
 if p_request_id is null then raise exception 'Falta identificador del pago'; end if;
 if p_method is null or p_method not in ('transferencia','efectivo','usdt') or p_holder is null or p_holder not in ('nahuel','esteban') then raise exception 'Revisá método y titular'; end if;
 if p_amount is null or p_amount<=0 or p_amount::text in ('NaN','Infinity','-Infinity') then raise exception 'Ingresá un importe positivo'; end if;
 amount:=round(p_amount,case when p_method='usdt' then 4 else 2 end);
 rate:=case when p_method='usdt' then round(p_rate,4) end;
 if p_method='usdt' and (rate is null or rate<=0 or rate::text in ('NaN','Infinity','-Infinity')) then raise exception 'Ingresá la cotización ARS por USDT'; end if;
 ars:=round(case when p_method='usdt' then amount*rate else amount end,2);
 if amount<=0 or ars<=0 then raise exception 'Importe demasiado pequeño'; end if;
 select * into o from public.importb2b_orders where id=p_order_id for update;
 if o.id is null then raise exception 'Pedido no encontrado'; end if;
 select * into m from public.movements where created_by=auth.uid() and purchase_request_id=p_request_id;
 if m.id is not null then
  if m.source_id is distinct from o.finance_reference_id or m.amount<>amount or m.payment_method<>p_method or m.quote_ars is distinct from rate or coalesce(m.cash_holder,m.transfer_holder,m.usdt_holder)<>p_holder then raise exception 'El identificador ya se usó para otro pago'; end if;
  return jsonb_build_object('movement_id',m.id,'amount_ars',m.ars_equivalent,'replayed',true);
 end if;
 insert into public.movements(kind,amount,currency,payment_method,category,description,occurred_at,quote_type,quote_ars,ars_equivalent,created_by,source_type,source_id,cash_holder,transfer_holder,usdt_holder,purchase_request_id)
 values('expense',amount,case when p_method='usdt' then 'USDT' else 'ARS' end,p_method,'COMPRA','Compra / mercadería · Pedido #'||o.order_number,now(),case when p_method='usdt' then 'buy' end,rate,ars,auth.uid(),'purchase_order',o.finance_reference_id,case when p_method='efectivo' then p_holder end,case when p_method='transferencia' then p_holder end,case when p_method='usdt' then p_holder end,p_request_id) returning id into mid;
 select * into s from public.importb2b_purchase_payment_status where order_id=o.id;
 update public.importb2b_orders set purchase_payment_method=p_method,purchase_payment_holder=p_holder,purchase_payment_amount_ars=s.movement_ars,purchase_payment_movement_id=mid,purchase_paid_at=now(),updated_at=now() where id=o.id;
 return jsonb_build_object('movement_id',mid,'amount_ars',ars,'registered_ars',s.registered_ars);
end $$;
revoke all on function public.importb2b_register_purchase_currency(bigint,numeric,text,text,uuid,numeric) from public,anon;
grant execute on function public.importb2b_register_purchase_currency(bigint,numeric,text,text,uuid,numeric) to authenticated;

-- A purchase payment must use its own recorded rate, never today's or the order's rate.
create or replace function public.importb2b_guard_purchase_movement()
returns trigger language plpgsql security invoker set search_path='' as $$
declare o public.importb2b_orders; s record; incoming numeric;
begin
 if tg_op='UPDATE' then
  if (old.source_type='purchase_order' or new.source_type='purchase_order') and
   row(old.source_type,old.source_id,old.kind,old.amount,old.currency,old.quote_ars,old.quote_type,old.ars_equivalent,old.purchase_request_id,old.created_by)
   is distinct from row(new.source_type,new.source_id,new.kind,new.amount,new.currency,new.quote_ars,new.quote_type,new.ars_equivalent,new.purchase_request_id,new.created_by)
   then raise exception 'Los importes, la cotización y el origen de un pago de compra están protegidos'; end if;
  return new;
 end if;
 if new.source_type='purchase_order' and new.kind='expense' then
  if new.purchase_request_id is null then raise exception 'Registrá el pago desde la compra'; end if;
  select * into o from public.importb2b_orders where finance_reference_id=new.source_id for update;
  if o.id is null then raise exception 'Compra no encontrada'; end if;
  select * into s from public.importb2b_purchase_payment_status where order_id=o.id;
  if new.currency='USDT' and (new.quote_ars is null or new.quote_ars<=0 or new.quote_ars::text in ('NaN','Infinity','-Infinity')) then raise exception 'Cotización inválida'; end if;
  incoming:=round(case when new.currency='USDT' then new.amount*new.quote_ars when new.currency='ARS' then new.amount end,2);
  if incoming is null or incoming<=0 or incoming::text in ('NaN','Infinity','-Infinity') then raise exception 'Monto o cotización inválidos'; end if;
  if s.total_ars is null or s.total_ars<=0 then raise exception 'La compra no tiene cotización válida'; end if;
  if round(s.registered_ars+incoming,2)>s.total_ars then raise exception 'La mercadería ya está registrada o el pago supera el saldo pendiente'; end if;
  new.ars_equivalent:=incoming;
 end if;
 return new;
end $$;

-- Batch uses the same receipt + pricing logic; one failure rolls back every row.
create or replace function public.importb2b_receive_order_batch(p_order_id bigint,p_rows jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare o public.importb2b_orders; alloc public.importb2b_order_item_allocations; x jsonb; n integer; units numeric:=0; result jsonb;
begin
 if auth.uid() is null then raise exception 'Iniciá sesión'; end if;
 if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows)=0 then raise exception 'No hay unidades para recibir'; end if;
 select * into o from public.importb2b_orders where id=p_order_id;
 if o.id is null or o.purchase_status='cancelled' then raise exception 'Compra no disponible'; end if;
 perform 1 from public.importb2b_order_item_allocations a join public.importb2b_order_items i on i.id=a.order_item_id where i.order_id=p_order_id order by a.id for update of a;
 perform 1 from public.importb2b_order_items where order_id=p_order_id order by id for update;
 if exists(select 1 from public.importb2b_order_items i where i.order_id=p_order_id and i.stock_link_status is distinct from 'historical' and (i.excluded_from_stock or i.quantity<>(select coalesce(sum(a.ordered_quantity),0) from public.importb2b_order_item_allocations a where a.order_item_id=i.id))) then raise exception 'Vinculá y distribuí todos los productos antes de recibir el pedido completo'; end if;
 select count(*) into n from public.importb2b_order_item_allocations a join public.importb2b_order_items i on i.id=a.order_item_id where i.order_id=p_order_id and i.stock_link_status is distinct from 'historical' and a.ordered_quantity>a.received_quantity;
 if n<>jsonb_array_length(p_rows) or n<>(select count(distinct value->>'allocation_id') from jsonb_array_elements(p_rows)) then raise exception 'La recepción cambió. Cerrá y revisá las unidades'; end if;
 for x in select value from jsonb_array_elements(p_rows) order by value->>'allocation_id' loop
  select a.* into alloc from public.importb2b_order_item_allocations a join public.importb2b_order_items i on i.id=a.order_item_id where a.id=(x->>'allocation_id')::uuid and i.order_id=p_order_id and i.stock_link_status is distinct from 'historical';
  if alloc.id is null or alloc.ordered_quantity-alloc.received_quantity is distinct from (x->>'quantity')::numeric then raise exception 'La recepción cambió. Cerrá y revisá las unidades'; end if;
  result:=public.importb2b_receive_with_price(alloc.id,(x->>'quantity')::numeric,(x->>'price')::numeric,'Recepción completa · Pedido #'||o.order_number);
  units:=units+(x->>'quantity')::numeric;
 end loop;
 return jsonb_build_object('received',units,'order_id',o.id,'order_status',result->>'order_status');
end $$;
revoke all on function public.importb2b_receive_order_batch(bigint,jsonb) from public,anon;
grant execute on function public.importb2b_receive_order_batch(bigint,jsonb) to authenticated;

create or replace function public.importb2b_adjust_settlement_net(p_id uuid,p_net numeric,p_expected_net numeric,p_date date,p_comment text)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare s public.settlements; delta numeric; v_net numeric;
begin
 if auth.uid() is null then raise exception 'Iniciá sesión';end if;
 if p_net is null or p_net::text in ('NaN','Infinity','-Infinity') or p_net<=0 or p_date is null or nullif(trim(p_comment),'') is null then raise exception 'Completá importe positivo, fecha y comentario';end if;
 select * into s from public.settlements where id=p_id for update;
 if s.id is null or s.status='cancelled' then raise exception 'Liquidación no disponible';end if;
 if s.net_amount is distinct from p_expected_net then raise exception 'La liquidación cambió. Recargá y revisá el importe';end if;
 v_net:=round(p_net,2);
 if v_net>s.gross_amount then raise exception 'El neto no puede superar el importe bruto';end if;
 delta:=v_net-s.net_amount;
 if s.status='settled' then
   perform 1 from public.movements where id=s.movement_id and source_type='settlement' and source_id=s.id for update;
   if not found then raise exception 'No se encontró el movimiento original para corregirlo';end if;
   update public.movements set amount=case when currency='USDT' then round(v_net/nullif(quote_ars,0),4) else v_net end,ars_equivalent=v_net where id=s.movement_id;
 end if;
 update public.settlements set fees_amount=gross_amount-v_net,updated_at=now() where id=s.id;
 insert into public.audit_log(entity_type,entity_id,action,actor_id,old_data,new_data)
 values('settlement',s.id,'UPDATE',auth.uid(),to_jsonb(s),jsonb_build_object('event','settlement_net_adjustment','gross',s.gross_amount,'previous_net',s.net_amount,'net',v_net,'delta',delta,'fees',s.gross_amount-v_net,'effective_percent',round((s.gross_amount-v_net)/s.gross_amount*100,4),'reference_date',p_date,'comment',trim(p_comment)));
 return jsonb_build_object('net',v_net,'fees',s.gross_amount-v_net,'delta',delta);
end $$;
revoke all on function public.importb2b_adjust_settlement_net(uuid,numeric,numeric,date,text) from public,anon;
grant execute on function public.importb2b_adjust_settlement_net(uuid,numeric,numeric,date,text) to authenticated;

-- Shared staff may receive stock while ownership stays with the original company.
do $patch$
declare definition text;
begin
 select pg_get_functiondef('public.importb2b_receive_order_allocation(uuid,numeric,text)'::regprocedure) into definition;
 definition:=replace(definition,'where id=p_allocation_id and owner_id=uid for update','where id=p_allocation_id for update');
 definition:=replace(definition,'values(uid,a.product_id,a.variant_id','values(a.owner_id,a.product_id,a.variant_id');
 definition:=replace(definition,'where id=i.order_id and owner_id=uid','where id=i.order_id');
 execute definition;
 select pg_get_functiondef('public.importb2b_receive_with_price(uuid,numeric,numeric,text)'::regprocedure) into definition;
 definition:=replace(definition,'where id=p_allocation_id and owner_id=auth.uid() for update','where id=p_allocation_id for update');
 execute definition;
end $patch$;
