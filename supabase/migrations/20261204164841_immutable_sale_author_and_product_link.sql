create or replace function public.importb2b_lock_sale_author()
returns trigger language plpgsql set search_path='' as $$
begin
 if TG_OP='INSERT' then
   if auth.uid() is null then raise exception 'Iniciá sesión para registrar una venta'; end if;
   new.created_by:=auth.uid();
   select coalesce(nullif(trim(full_name),''),auth.uid()::text) into new.seller_name from public.profiles where id=auth.uid();
   new.seller_name:=coalesce(new.seller_name,auth.uid()::text);
 elsif new.created_by is distinct from old.created_by or new.seller_name is distinct from old.seller_name then
   raise exception 'El usuario que registró la venta no se puede modificar';
 end if;
 return new;
end $$;
create trigger lock_sale_author before insert or update on public.importb2b_sales for each row execute function public.importb2b_lock_sale_author();

create or replace function public.importb2b_require_sale_products()
returns trigger language plpgsql set search_path='' as $$
begin
 if not exists(select 1 from public.importb2b_sales where id=new.id) then return null; end if;
 if not exists(select 1 from public.importb2b_sale_items where sale_id=new.id)
 or exists(select 1 from public.importb2b_sale_items i left join public.importb2b_product_variants v on v.id=i.variant_id
 where i.sale_id=new.id and (i.product_id is null or i.variant_id is null or v.id is null or v.product_id is distinct from i.product_id)) then
 raise exception 'La venta debe estar vinculada a un producto y su opción de stock antes de guardarse';
 end if;
 return null;
end $$;
create constraint trigger require_sale_products after insert on public.importb2b_sales deferrable initially deferred for each row execute function public.importb2b_require_sale_products();

create or replace function public.importb2b_prevent_sale_unlink()
returns trigger language plpgsql set search_path='' as $$
begin
 if old.product_id is not null and old.variant_id is not null and
 (new.product_id is null or new.variant_id is null or not exists(select 1 from public.importb2b_product_variants where id=new.variant_id and product_id=new.product_id)) then
 raise exception 'No se puede quitar el producto vinculado a la venta';
 end if;
 return new;
end $$;
create trigger prevent_sale_unlink before update on public.importb2b_sale_items for each row execute function public.importb2b_prevent_sale_unlink();
revoke all on function public.importb2b_lock_sale_author(),public.importb2b_require_sale_products(),public.importb2b_prevent_sale_unlink() from public,anon;
