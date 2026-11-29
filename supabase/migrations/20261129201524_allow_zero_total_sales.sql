CREATE OR REPLACE FUNCTION public.importb2b_complete_sale(p_customer_id uuid, p_items jsonb, p_payment_method_id uuid, p_shipping_ars numeric DEFAULT 0, p_discount_ars numeric DEFAULT 0, p_notes text DEFAULT NULL::text, p_holder text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid:=public.importb2b_shared_owner(); v_actor uuid:=auth.uid();
  v_sale_id uuid;
  v_sale_code text;
  v_method public.importb2b_payment_methods;
  v_customer public.importb2b_customers;
  x jsonb;
  v_variant public.importb2b_product_variants;
  v_product public.importb2b_products;
  v_qty numeric;
  v_price numeric;
  v_cost numeric;
  v_available numeric;
  v_subtotal numeric:=0;
  v_profit numeric:=0;
  v_base numeric;
  v_adjustment numeric:=0;
  v_total numeric;
  v_movement_id uuid;
  v_settlement_id uuid;
  v_payment_status text:='paid';
  v_expected date;
  v_desc text;
  v_provider text;
  v_holder text:=lower(trim(coalesce(p_holder,'')));
  v_fin_method text;
begin
  if v_uid is null then raise exception 'No autenticado'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'La venta necesita al menos un producto'; end if;
  if coalesce(p_shipping_ars,0)<0 or coalesce(p_discount_ars,0)<0 then raise exception 'Envío o descuento inválido'; end if;

  select * into v_method from public.importb2b_payment_methods
  where id=p_payment_method_id and owner_id=v_uid and active=true;
  if v_method.id is null then raise exception 'Forma de pago no válida'; end if;

  v_fin_method:=coalesce(v_method.finance_payment_method,'transferencia');
  if v_method.finance_mode='movement' then
    if v_holder not in ('nahuel','esteban') then raise exception 'Elegí quién recibe el dinero: Nahuel o Esteban'; end if;
    if v_fin_method not in ('efectivo','transferencia') then raise exception 'Forma financiera no soportada por ventas ARS'; end if;
  end if;

  if p_customer_id is not null then
    select * into v_customer from public.importb2b_customers
    where id=p_customer_id and owner_id=v_uid and active=true;
    if v_customer.id is null then raise exception 'Cliente no válido'; end if;
  end if;
  if v_method.finance_mode='receivable' and v_customer.id is null then raise exception 'La venta a cuenta corriente necesita un cliente'; end if;

  v_sale_code:='V-'||lpad(nextval('public.importb2b_sale_number_seq')::text,6,'0');
  insert into public.importb2b_sales(
    owner_id,sale_code,status,customer_id,subtotal_ars,discount_ars,fee_ars,shipping_ars,total_ars,
    profit_ars,original_payment_method,notes,seller_name,source,sold_at,created_by,stock_link_status
  ) values(
    v_uid,v_sale_code,'completed',p_customer_id,0,coalesce(p_discount_ars,0),0,coalesce(p_shipping_ars,0),0,
    0,v_method.name,p_notes,coalesce((select full_name from public.profiles where id=v_actor),auth.email()),
    'central_pos',now(),v_actor,'linked'
  ) returning id into v_sale_id;

  for x in select value from jsonb_array_elements(p_items)
  loop
    v_qty:=coalesce(nullif(x->>'quantity','')::numeric,0);
    if v_qty<=0 then raise exception 'Cantidad inválida'; end if;
    select * into v_variant from public.importb2b_product_variants
    where id=(x->>'variant_id')::uuid and owner_id=v_uid and active=true for update;
    if v_variant.id is null then raise exception 'Variante no encontrada'; end if;
    select * into v_product from public.importb2b_products where id=v_variant.product_id and owner_id=v_uid and active=true;
    if v_product.id is null then raise exception 'Producto no encontrado'; end if;

    select coalesce(sum(quantity_delta) filter(where bucket='on_hand'),0)-coalesce(sum(quantity_delta) filter(where bucket='reserved'),0)
    into v_available from public.importb2b_inventory_movements where variant_id=v_variant.id;
    if v_available<v_qty then raise exception 'Stock insuficiente para % / %. Disponible: %',v_product.name,v_variant.variant_name,v_available; end if;

    v_price:=coalesce(nullif(x->>'unit_price_ars','')::numeric,v_variant.price_ars,0);
    v_cost:=coalesce(v_variant.cost_ars,0);
    if v_price<0 then raise exception 'Precio inválido'; end if;

    insert into public.importb2b_sale_items(owner_id,sale_id,product_id,variant_id,original_item_name,quantity,unit_price_ars,unit_cost_ars,line_total_ars,source_payload)
    values(v_uid,v_sale_id,v_product.id,v_variant.id,v_product.name||case when v_variant.variant_name<>'Única' then ' - '||v_variant.variant_name else '' end,
      v_qty,v_price,v_cost,v_qty*v_price,'{}'::jsonb);

    insert into public.importb2b_inventory_movements(owner_id,product_id,variant_id,bucket,movement_type,quantity_delta,unit_cost_ars,reference_type,reference_id,note,created_by)
    values(v_uid,v_product.id,v_variant.id,'on_hand','sale',-v_qty,v_cost,'sale',v_sale_id::text,'Venta '||v_sale_code,v_actor);

    v_subtotal:=v_subtotal+(v_qty*v_price);
    v_profit:=v_profit+(v_qty*(v_price-v_cost));
  end loop;

  if coalesce(p_discount_ars,0)>v_subtotal+coalesce(p_shipping_ars,0) then raise exception 'El descuento supera el total base'; end if;
  v_base:=v_subtotal-coalesce(p_discount_ars,0)+coalesce(p_shipping_ars,0);
  if v_method.adjustment_kind='percent' then v_adjustment:=round(v_base*coalesce(v_method.adjustment_value,0)/100.0,2);
  elsif v_method.adjustment_kind='fixed' then v_adjustment:=coalesce(v_method.adjustment_value,0); else v_adjustment:=0; end if;
  if v_method.adjustment_direction='discount' then v_adjustment:=-abs(v_adjustment); else v_adjustment:=abs(v_adjustment); end if;
  v_total:=v_base+v_adjustment;
  if v_total<0 then raise exception 'Total final inválido'; end if;

  v_profit:=v_profit-coalesce(p_discount_ars,0)+v_adjustment;

  update public.importb2b_sales set subtotal_ars=v_subtotal,discount_ars=coalesce(p_discount_ars,0),fee_ars=v_adjustment,
    shipping_ars=coalesce(p_shipping_ars,0),total_ars=v_total,profit_ars=v_profit,original_payment_method=v_method.name,updated_at=now()
  where id=v_sale_id;

  v_desc:='Venta '||v_sale_code||' · '||v_method.name;
  if v_total=0 then
    v_payment_status:='paid';
  elsif v_method.finance_mode='movement' then
    insert into public.movements(kind,amount,currency,payment_method,category,description,occurred_at,quote_type,quote_ars,ars_equivalent,
      created_by,source_type,source_id,cash_holder,transfer_holder,usdt_holder)
    values('income',v_total,'ARS',v_fin_method,'VENTA',v_desc,now(),null,null,v_total,v_actor,'sale',v_sale_id,
      case when v_fin_method='efectivo' then v_holder else null end,
      case when v_fin_method='transferencia' then v_holder else null end,
      null)
    returning id into v_movement_id;
    v_payment_status:='paid';
  elsif v_method.finance_mode='settlement' then
    if v_method.settlement_business_days then v_expected:=public.importb2b_add_business_days(v_uid,current_date,coalesce(v_method.settlement_days,0));
    else v_expected:=current_date+coalesce(v_method.settlement_days,0); end if;
    v_provider:=case when v_method.code='go_cuotas' then 'go_cuotas' when v_method.code='credit' then 'tarjeta_credito' else 'otro' end;
    insert into public.settlements(provider,description,gross_amount,fees_amount,expected_at,status,destination_method,created_by,source_type,source_id,payment_method_id)
    values(v_provider,v_desc,v_total,case when v_method.code='go_cuotas' then round(v_total*0.10,2) else 0 end,v_expected,'pending','transferencia',v_actor,'sale',v_sale_id,v_method.id)
    returning id into v_settlement_id;
    v_payment_status:='settling';
  elsif v_method.finance_mode='receivable' then
    insert into public.receivables(client_name,client_phone,description,total_amount,paid_amount,due_at,status,created_by,customer_id,source_type,source_id)
    values(v_customer.full_name,v_customer.phone,v_desc,v_total,0,null,'pending',v_actor,v_customer.id,'sale',v_sale_id);
    v_payment_status:='pending';
  else v_payment_status:='pending'; end if;

  insert into public.importb2b_sale_payments(owner_id,sale_id,payment_method_id,base_amount_ars,adjustment_amount_ars,amount_ars,status,movement_id,settlement_id)
  values(v_uid,v_sale_id,v_method.id,v_base,v_adjustment,v_total,v_payment_status,v_movement_id,v_settlement_id);

  return jsonb_build_object('sale_id',v_sale_id,'sale_code',v_sale_code,'subtotal_ars',v_subtotal,'discount_ars',coalesce(p_discount_ars,0),
    'shipping_ars',coalesce(p_shipping_ars,0),'adjustment_ars',v_adjustment,'total_ars',v_total,'profit_ars',v_profit,
    'payment_method',v_method.name,'finance_mode',v_method.finance_mode,'movement_id',v_movement_id,'settlement_id',v_settlement_id,
    'expected_settlement_at',v_expected,'customer_id',p_customer_id,'holder',nullif(v_holder,''),'sold_at',now(),'stock_link_status','linked');
end;
$function$
