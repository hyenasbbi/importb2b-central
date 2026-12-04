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
   update public.movements set amount=v_net,ars_equivalent=v_net where id=s.movement_id;
 end if;
 update public.settlements set fees_amount=gross_amount-v_net,updated_at=now() where id=s.id;
 insert into public.audit_log(entity_type,entity_id,action,actor_id,old_data,new_data)
 values('settlement',s.id,'UPDATE',auth.uid(),to_jsonb(s),jsonb_build_object('event','settlement_net_adjustment','gross',s.gross_amount,'previous_net',s.net_amount,'net',v_net,'delta',delta,'fees',s.gross_amount-v_net,'effective_percent',round((s.gross_amount-v_net)/s.gross_amount*100,4),'reference_date',p_date,'comment',trim(p_comment)));
 return jsonb_build_object('net',v_net,'fees',s.gross_amount-v_net,'delta',delta);
end $$;
revoke all on function public.importb2b_adjust_settlement_net(uuid,numeric,numeric,date,text) from public,anon;
grant execute on function public.importb2b_adjust_settlement_net(uuid,numeric,numeric,date,text) to authenticated;
