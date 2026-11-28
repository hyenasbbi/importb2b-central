alter table public.importb2b_reseller_links add column price_markup_ars numeric not null default 0 check(price_markup_ars>=0 and price_markup_ars<=100000000);
create or replace function public.reseller_link_create_priced(p_categories text[],p_markup numeric) returns jsonb language plpgsql security definer set search_path='' as $$
declare l public.importb2b_reseller_links;
begin
if auth.uid() is null then raise exception 'Authentication required'; end if;
if cardinality(p_categories) is null or cardinality(p_categories)=0 or cardinality(p_categories)>30 then raise exception 'Invalid categories'; end if;
if p_markup is null or p_markup<0 or p_markup>100000000 or p_markup::text in ('NaN','Infinity','-Infinity') then raise exception 'Aumento inválido'; end if;
insert into public.importb2b_reseller_links(categories,price_markup_ars) values(p_categories,round(p_markup,2)) returning * into l;
return jsonb_build_object('token',l.token,'expires_at',l.expires_at,'id',l.id);
end $$;
revoke all on function public.reseller_link_create_priced(text[],numeric) from public,anon;
grant execute on function public.reseller_link_create_priced(text[],numeric) to authenticated;
CREATE OR REPLACE FUNCTION public.reseller_link_catalog(p_token uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare l public.importb2b_reseller_links; result jsonb;
begin
 select * into l from public.importb2b_reseller_links where token=p_token and revoked_at is null and expires_at>now();
 if not found then return jsonb_build_object('valid',false); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'category',p.category,'images',
 (select coalesce(jsonb_agg(jsonb_build_object('url',i.image_url,'thumb',coalesce(i.thumbnail_url,i.image_url)) order by i.is_primary desc,i.sort_order),'[]'::jsonb) from public.importb2b_product_images i where i.product_id=p.id),
 'variants',(select coalesce(jsonb_agg(jsonb_build_object('name',v.variant_name,'price',v.price_ars+l.price_markup_ars,'stock',greatest(0,coalesce(st.available,0))) order by v.variant_name),'[]'::jsonb) from public.importb2b_product_variants v left join public.importb2b_stock_summary st on st.variant_id=v.id where v.product_id=p.id and v.active=true)
 ) order by p.category,p.name),'[]'::jsonb) into result
 from public.importb2b_products p where p.active=true and p.category=any(l.categories) and p.owner_id=(select owner_id from public.importb2b_products where active=true limit 1);
 return jsonb_build_object('valid',true,'expires_at',l.expires_at,'categories',to_jsonb(l.categories),'products',result);
end $function$
