-- 1064 · Anuncio por voz del Yape confirmado en DOS FASES (entrega + ok) — MOS (rzbzdeipbtqkzjqdchqk)
-- Partió de pg_get_functiondef VIVO de mos.yape_pendientes_anuncio / me.yape_pendientes_anuncio (2026-12-01).
--
-- Problema: la consulta que ENTREGA el Yape lo marca anunciado=true en el mismo statement. Si la respuesta no llega
-- (timeout 12 s, red) o la pestaña muere antes de hablar, el Yape queda anunciado y no suena nunca.
--
-- Diseño (compatible con ME viejos que nunca mandan ack):
--   * p.ack_mode = true  -> entrega los Yapes con  not anunciado AND (entregado_ts is null OR entregado_ts < now()-45 s)
--                           AND (entregas < 3 OR (entregado_a = p.deviceId AND entregas < 6)); marca entregado_ts = now(),
--                           entregado_a = p.deviceId, entregas + 1 (siempre).
--                           NO marca anunciado. Responde data.ack = true (el cliente solo manda ok si lo ve).
--                           Concurrencia: FOR UPDATE SKIP LOCKED + re-chequeo del predicado en el UPDATE (EvalPlanQual)
--                           -> dos equipos nunca reciben el mismo Yape dentro de la ventana de 45 s.
--   * mos.yape_anuncio_ok(p {ids:[...]}) -> anunciado = true (tras hablar). Wrapper me.* con el mismo patrón.
--   * sin ack_mode       -> igual al actual (marca anunciado al entregar). Agregados: (a) no entrega un Yape que un
--                           equipo nuevo recibió en modo ack hace < 45 s (entregado_ts reciente; vacuo sin equipos ack);
--                           (b) el UPDATE re-chequea not anunciado + ventana de 45 s y la respuesta sale de su RETURNING:
--                           solo se devuelve lo que ESTA llamada marcó (cierra la carrera 2.8.360/2.8.361 y la de dos
--                           2.8.360 simultáneos). En secuencia el retorno es idéntico al vivo.
--   * Tope de entregas sin ok: 3 en general; el MISMO equipo que lo tuvo último puede seguir hasta 6 (su cola de voz o
--     un ok perdido no le quitan el Yape a la caja que lo está cantando). Con 6 entregas cada >= 45 s, una voz que
--     falla siempre deja de repetirse a los ~4-5 min en vez de durante toda la ventana de 30 min.
--   * Ventana de 30 min: se mide desde ts_notificacion y NO se extiende con las re-entregas (decisión QA BAJO-5): un
--     Yape que sigue sin ok a los 30 min de llegado deja de entregarse aunque le queden entregas.
--
-- Índice ix_yapes_no_anunciado (ts_notificacion) WHERE NOT anunciado: sigue sirviendo a ambos modos (mismo predicado
-- parcial + rango por ts_notificacion; entregado_ts/entregas se filtran en heap sobre un puñado de filas).
-- Trigger tg_yape_toca_ops_meta: AFTER INSERT OR UPDATE OF estado, id_venta, monto -> actualizar entregado_ts,
-- entregado_a, entregas o anunciado NO lo dispara (sin bump de me.ops_meta, sin eco realtime).
-- No toca match/verificación (yape-matchear), dinero ni ventas.
--
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1064_ensayo.mjs"   (siempre ROLLBACK)
-- Rollback:    1064_rollback.sql
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- Columnas nuevas: nullable / default constante -> solo metadatos (sin reescritura de la tabla).
alter table mos.yapes_entrantes add column if not exists entregado_ts timestamptz;
alter table mos.yapes_entrantes add column if not exists entregado_a text;
alter table mos.yapes_entrantes add column if not exists entregas smallint not null default 0;

-- ───────────── mos.yape_pendientes_anuncio(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.yape_pendientes_anuncio(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_zona text := nullif(btrim(coalesce(p->>'zona','')),''); v_out jsonb;
  v_ack boolean := lower(coalesce(p->>'ack_mode','')) in ('true','1','t','yes','si');
  v_dev text := nullif(left(btrim(coalesce(p->>'deviceId','')), 80), '');
begin
  if coalesce(me.jwt_app(),'') not in ('','MOS','mosExpress') then
    return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA');
  end if;

  if v_ack then
    /* [1064] fase 1: entregar sin marcar anunciado. SKIP LOCKED evita esperar al otro equipo; el re-chequeo
       del predicado en el UPDATE (EvalPlanQual) descarta la fila que otro equipo acaba de entregar. */
    with cand as (
      select y.id
        from mos.yapes_entrantes y
       where not y.anunciado
         and y.ts_notificacion > now() - interval '30 minutes'
         and (y.entregado_ts is null or y.entregado_ts < now() - interval '45 seconds')
         and (y.entregas < 3 or (v_dev is not null and y.entregado_a = v_dev and y.entregas < 6))
         and (v_zona is null or coalesce(y.zona,'') = '' or upper(btrim(y.zona)) = upper(v_zona))
       order by y.ts_notificacion
       limit 20
       for update skip locked
    ), ent as (
      update mos.yapes_entrantes u
         set entregado_ts = now(), entregado_a = v_dev,
             entregas = u.entregas + 1
       where u.id in (select id from cand)
         and not u.anunciado
         and (u.entregado_ts is null or u.entregado_ts < now() - interval '45 seconds')
         and (u.entregas < 3 or (v_dev is not null and u.entregado_a = v_dev and u.entregas < 6))
      returning u.id, u.monto, u.pagador, u.estado, u.id_venta, u.entregas,
                to_char(u.ts_notificacion at time zone 'America/Lima','HH24:MI') hora
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', id, 'monto', monto, 'pagador', coalesce(pagador,''), 'hora', hora,
             'estado', estado, 'idVenta', coalesce(id_venta,''), 'entrega', entregas,
             'frase', case when monto is null then 'Llegó un Yape que no pude leer'
                           else trim(to_char(trunc(monto),'FM999999990')) || ' soles' ||
                                case when monto <> trunc(monto)
                                     then ' con ' || to_char(round((monto - trunc(monto)) * 100), 'FM90') else '' end ||
                                case when coalesce(pagador,'') <> '' then ' de ' || pagador else '' end end
           ) order by id), '[]'::jsonb) into v_out
      from ent;
    return jsonb_build_object('ok',true,'data', jsonb_build_object('yapes', v_out, 'ack', true, 'reentregaSeg', 45));
  end if;

  with pend as (
    select id
      from mos.yapes_entrantes
     where not anunciado
       and ts_notificacion > now() - interval '30 minutes'
       and (entregado_ts is null or entregado_ts < now() - interval '45 seconds')
       and (v_zona is null or coalesce(zona,'') = '' or upper(btrim(zona)) = upper(v_zona))
     order by ts_notificacion
     limit 20
  ), marca as (
    update mos.yapes_entrantes m set anunciado = true
     where m.id in (select id from pend)
       and not m.anunciado
       and (m.entregado_ts is null or m.entregado_ts < now() - interval '45 seconds')
    returning m.id, m.monto, m.pagador, m.estado, m.id_venta,
              to_char(m.ts_notificacion at time zone 'America/Lima','HH24:MI') hora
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
    from marca;
  return jsonb_build_object('ok',true,'data', jsonb_build_object('yapes', v_out));
end $function$;

-- ───────────── mos.yape_anuncio_ok(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.yape_anuncio_ok(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_ids bigint[]; v_n int := 0;
begin
  if coalesce(me.jwt_app(),'') not in ('','MOS','mosExpress') then
    return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA');
  end if;
  /* [1064] fase 2: el equipo ya habló. Solo ids numéricos, sin repetidos, máximo 50; orden por id (locks en orden). */
  select array_agg(x order by x) into v_ids
    from (select distinct e::bigint x
            from jsonb_array_elements_text(case when jsonb_typeof(p->'ids') = 'array' then p->'ids' else '[]'::jsonb end) e
           where e ~ '^[0-9]{1,18}$'
           limit 50) s;
  if v_ids is null then
    return jsonb_build_object('ok',true,'data', jsonb_build_object('marcados', 0));
  end if;
  update mos.yapes_entrantes set anunciado = true
   where id = any(v_ids) and not anunciado;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok',true,'data', jsonb_build_object('marcados', v_n));
end $function$;

CREATE OR REPLACE FUNCTION me.yape_anuncio_ok(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select mos.yape_anuncio_ok(p);
$function$;

revoke all on function mos.yape_anuncio_ok(jsonb) from public;
revoke all on function me.yape_anuncio_ok(jsonb) from public;
grant execute on function mos.yape_anuncio_ok(jsonb) to anon, authenticated, service_role;
grant execute on function me.yape_anuncio_ok(jsonb) to anon, authenticated, service_role;

-- PostgREST: refrescar el caché de esquema para que /rpc/yape_anuncio_ok exista sin esperar.
notify pgrst, 'reload schema';

-- comprobación
select (select count(*) from pg_proc where proname = 'yape_anuncio_ok') funciones_ok,
       (select count(*) from information_schema.columns
         where table_schema = 'mos' and table_name = 'yapes_entrantes'
           and column_name in ('entregado_ts','entregado_a','entregas')) columnas;
