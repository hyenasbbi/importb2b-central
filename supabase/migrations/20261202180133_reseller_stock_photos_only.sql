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
 (select coalesce(jsonb_agg(jsonb_build_object('url',i.image_url,'thumb',coalesce(i.thumbnail_url,i.image_url)) order by i.is_primary desc,i.sort_order),'[]'::jsonb) from public.importb2b_product_images i where i.product_id=p.id and i.image_url ~ '^https://[^[:space:]]+$'),
 'variants',(select coalesce(jsonb_agg(jsonb_build_object('name',v.variant_name,'price',v.price_ars+l.price_markup_ars,'stock',greatest(0,coalesce(st.available,0))) order by v.variant_name),'[]'::jsonb) from public.importb2b_product_variants v left join public.importb2b_stock_summary st on st.variant_id=v.id where v.product_id=p.id and v.active=true and coalesce(st.available,0)>0)
 ) order by p.category,p.name),'[]'::jsonb) into result
 from public.importb2b_products p where exists(select 1 from public.importb2b_product_images i where i.product_id=p.id and i.image_url ~ '^https://[^[:space:]]+$') and exists(select 1 from public.importb2b_product_variants v join public.importb2b_stock_summary st on st.variant_id=v.id where v.product_id=p.id and v.active=true and st.available>0) and p.active=true and p.category=any(l.categories) and p.owner_id=(select owner_id from public.importb2b_products where active=true limit 1);
 return jsonb_build_object('valid',true,'expires_at',l.expires_at,'categories',to_jsonb(l.categories),'products',result);
end $function$
;
