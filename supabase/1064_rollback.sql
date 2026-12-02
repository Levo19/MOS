-- 1064 ROLLBACK · restaura mos.yape_pendientes_anuncio a su versión viva previa (pg_get_functiondef 2026-12-01,
-- verbatim), elimina yape_anuncio_ok (mos + me) y las columnas entregado_ts / entregado_a / entregas.
-- Orden: primero la función (deja de leer las columnas), después las RPC nuevas, al final las columnas.
-- ME 2.8.361 sigue funcionando tras el rollback: sin data.ack en la respuesta no manda ok (vuelve al modo de 2.8.360).
-- Aviso: un Yape entregado en modo ack hace < 45 s y aún sin ok puede cantarse una vez más tras el rollback.
-- me.yape_pendientes_anuncio (wrapper sql) no cambia en 1064: no se toca.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── mos.yape_pendientes_anuncio(jsonb) (versión viva al 2026-12-01) ─────────────
CREATE OR REPLACE FUNCTION mos.yape_pendientes_anuncio(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_zona text := nullif(btrim(coalesce(p->>'zona','')),''); v_out jsonb;
begin
  if coalesce(me.jwt_app(),'') not in ('','MOS','mosExpress') then
    return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA');
  end if;
  with pend as (
    select id, monto, pagador, estado, id_venta, raw,
           to_char(ts_notificacion at time zone 'America/Lima','HH24:MI') hora
      from mos.yapes_entrantes
     where not anunciado
       and ts_notificacion > now() - interval '30 minutes'
       and (v_zona is null or coalesce(zona,'') = '' or upper(btrim(zona)) = upper(v_zona))
     order by ts_notificacion
     limit 20
  ), marca as (
    update mos.yapes_entrantes set anunciado = true where id in (select id from pend) returning id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'monto', monto, 'pagador', coalesce(pagador,''), 'hora', hora,
           'estado', estado, 'idVenta', coalesce(id_venta,''),
           'frase', case when monto is null then 'Llegó un Yape que no pude leer'
                         else trim(to_char(trunc(monto),'FM999999990')) || ' soles' ||
                              case when monto <> trunc(monto)
                                   then ' con ' || to_char(round((monto - trunc(monto)) * 100), 'FM90') else '' end ||
                              case when coalesce(pagador,'') <> '' then ' de ' || pagador else '' end end
         ) order by id), '[]'::jsonb) into v_out
    from pend, (select count(*) from marca) _;
  return jsonb_build_object('ok',true,'data', jsonb_build_object('yapes', v_out));
end $function$;

drop function if exists me.yape_anuncio_ok(jsonb);
drop function if exists mos.yape_anuncio_ok(jsonb);

alter table mos.yapes_entrantes drop column if exists entregado_ts;
alter table mos.yapes_entrantes drop column if exists entregado_a;
alter table mos.yapes_entrantes drop column if exists entregas;

notify pgrst, 'reload schema';

select count(*) quedan_ok from pg_proc where proname = 'yape_anuncio_ok';
