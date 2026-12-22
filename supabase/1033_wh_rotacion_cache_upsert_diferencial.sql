-- ════════════════════════════════════════════════════════════════════════════
-- 1033 · wh.rotacion_cache_refrescar — refresco DIFERENCIAL (upsert + delete
--        solo de lo que cambió) en lugar de DELETE total + INSERT total.
-- ════════════════════════════════════════════════════════════════════════════
-- MOTIVO
--   Supabase Small se colgó 2 veces por carga sostenida (CPU 78% / Disk IO 78%).
--   Medición pg_stat_user_tables (wh.rotacion_cache, ~33h):
--     n_tup_ins = 237,724 · n_tup_del = 237,421 · n_tup_upd = 0 · filas vivas 6,349
--   El cron 'wh-rotacion-cache-horaria' ('7 * * * *' → wh.cron_rotacion_cache()
--   → wh.rotacion_cache_refrescar(8)) borra y reinserta las ~6,350 filas cada
--   hora aunque casi nada cambie → ~12,700 tuplas escritas/hora + 3 índices +
--   autovacuum cada hora → churn de WAL (WAL ~1GB para una BD de ~300MB).
--
-- QUÉ CAMBIA (partiendo de pg_get_functiondef VIVO del 2026-10-07, no de 424)
--   · El cálculo del conjunto (guias_win/det/filas/conv) es IDÉNTICO, copiado
--     de la versión viva sin tocar una coma de lógica.
--   · Un solo statement con CTEs de modificación:
--       del → DELETE solo de claves (cod_producto, semana, id_zona) que ya no
--             existen en el conjunto nuevo (rollover semanal, guía anulada…).
--       ups → INSERT … ON CONFLICT (PK) DO UPDATE … WHERE el valor cambió.
--             La comparación es por TEXTO (unidades::text, kg_equiv::text) para
--             que hasta la escala del numeric quede idéntica (5.0 ≠ 5.00 en jsonb).
--   · Latido: refrescado_en ahora se pone a now() solo en filas escritas. Para
--     preservar EXACTAMENTE la semántica que usa el único lector de esa columna
--     (mos.wh_rotacion_semanal: max(refrescado_en) < now()-2h ⇒ cálculo en vivo),
--     si en la corrida no se escribió ninguna fila se toca UNA fila (la más
--     antigua) con refrescado_en = now(). Así max(refrescado_en) = hora del
--     último refresco exitoso, igual que hoy.
--   · Se mantiene: advisory lock (serializa refrescos), security definer,
--     search_path '', firma, grants (create or replace los conserva) y el
--     contrato de retorno ('ok','filas' = total de filas del conjunto,'ms'),
--     agregando 'escritas' y 'borradas' para monitoreo en mos.cron_log.
--
-- ATOMICIDAD
--   Igual o mejor que hoy: todo ocurre en la transacción de la función. Los
--   lectores (MVCC) ven la foto anterior completa hasta el commit; nunca vacía
--   ni a medias. Además ya no se bloquean (row lock) las ~6,350 filas cada hora,
--   solo las que cambian.
--
-- ÍNDICES
--   No hace falta índice nuevo: ya existe la PK rotacion_cache_pkey
--   (cod_producto, semana, id_zona), que es el árbitro del ON CONFLICT. El
--   conjunto calculado no puede repetir clave (det agrupa por cb,sem,zona; la
--   zona real nunca es '' porque se normaliza a 'SIN_ZONA'; conv es distinct on).
--
-- ESTIMACIÓN (datos reales 06–07 oct): horas con guías de salida tocan entre 3
--   y 117 claves (×2 por la fila total id_zona='') → 0–~240 filas/hora; horas
--   sin guías → 1 fila (latido). Lunes: ~800 DELETE del lote que sale de la
--   ventana (1 vez/semana). Antes: ~12,700 tuplas/hora fijas.
--
-- NO aplicar sin QA. Verificación y rollback al final del archivo.
-- ════════════════════════════════════════════════════════════════════════════

create or replace function wh.rotacion_cache_refrescar(p_semanas integer default 8)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_n int := greatest(1, least(12, coalesce(p_semanas, 8)));
  v_ini timestamptz;
  v_filas int;
  v_escritas int;
  v_borradas int;
  v_t0 timestamptz := clock_timestamp();
begin
  -- [rev B4] serializar refreshes concurrentes (cron + manual futuro).
  perform pg_advisory_xact_lock(hashtext('wh_rotcache_refresh'));

  v_ini := ((date_trunc('week', now() at time zone 'America/Lima') at time zone 'America/Lima')
            - ((v_n - 1)::text || ' weeks')::interval);

  -- [1033] sin DELETE total: se calcula el conjunto y se aplica solo el diferencial.
  with guias_win as (
    select g.id_guia,
           to_char(g.fecha at time zone 'America/Lima', 'IYYY"-W"IW') as sem,
           coalesce(nullif(btrim(g.id_zona), ''), 'SIN_ZONA')          as zona
    from wh.guias g
    where g.tipo like 'SALIDA%'
      and upper(coalesce(g.estado, '')) in ('CERRADA', 'AUTOCERRADA')
      and g.fecha is not null
      and g.fecha >= v_ini
      and g.fecha <= now()
  ),
  det as (
    select upper(btrim(d.cod_producto)) as cb, gw.sem, gw.zona,
           sum(coalesce(d.cant_recibida, 0)) as unidades
    from wh.guia_detalle d
    join guias_win gw on gw.id_guia = d.id_guia
    where upper(coalesce(d.observacion, '')) <> 'ANULADO'
      and coalesce(btrim(d.cod_producto), '') <> ''
      and coalesce(d.cant_recibida, 0) > 0
    group by 1, 2, 3
  ),
  -- por zona + fila total (zona='')
  filas as (
    select cb, sem, zona, unidades from det
    union all
    select cb, sem, '' as zona, sum(unidades) from det group by cb, sem
  ),
  -- factor de conversión a canónico por producto (regla mos._venta_canonico):
  --   derivado → factor_conversion_base (porción) · peso → 1:1 · presentación → factor_conversion
  -- [rev C1] distinct on: codigo_barra NO tiene unique en mos.productos.
  -- [rev B2] derivado ANTES que peso. [rev B1] presentación fraccionaria también convierte.
  -- [rev pase2-M1] equivalencias activas con el factor de su grupo; prio 0 = productos gana.
  conv as (
    select distinct on (cb) cb, f_canon from (
      select upper(btrim(pr.codigo_barra)) as cb,
             case
               when coalesce(nullif(btrim(pr.codigo_producto_base), ''), '') <> ''
                    and coalesce(pr.factor_conversion_base, 0) > 0
                 then pr.factor_conversion_base
               when upper(coalesce(pr.unidad_medida, '')) in
                    ('KGM','KG','LTR','L','MTR','M','GR','GMS','G','GRAMO','GRAMOS','KILO','KILOS','LITRO','LITROS')
                 then 1::numeric
               when coalesce(nullif(pr.factor_conversion, 0), 1) <> 1
                 then coalesce(nullif(pr.factor_conversion, 0), 1)
               else 1::numeric
             end as f_canon,
             0 as prio, pr.id_producto as ord
      from mos.productos pr
      where coalesce(btrim(pr.codigo_barra), '') <> ''
      union all
      select upper(btrim(e.codigo_barra)),
             coalesce(dueño.f, 1::numeric),
             1 as prio, e.id_equiv
      from mos.equivalencias e
      left join lateral (
        select case
                 when coalesce(nullif(btrim(d.codigo_producto_base), ''), '') <> ''
                      and coalesce(d.factor_conversion_base, 0) > 0
                   then d.factor_conversion_base
                 else 1::numeric
               end as f
        from mos.productos d
        where (coalesce(nullif(btrim(d.sku_base), ''), d.id_producto) = e.sku_base
               or d.id_producto = e.sku_base)
          and coalesce(nullif(d.factor_conversion, 0), 1) = 1
        limit 1
      ) dueño on true
      where e.activo and coalesce(btrim(e.codigo_barra), '') <> ''
    ) u
    order by cb, prio, ord
  ),
  -- conjunto final (idéntico al SELECT del INSERT de la versión anterior);
  -- referenciado 3 veces → Postgres lo materializa una sola vez.
  nuevo as (
    select f.cb as cod_producto, f.sem as semana, f.zona as id_zona, f.unidades,
           case when c.cb is not null then round(f.unidades * c.f_canon, 3) end as kg_equiv
    from filas f
    left join conv c on c.cb = f.cb
  ),
  -- DELETE solo de claves que ya no existen (disjuntas de las que toca ups).
  del as (
    delete from wh.rotacion_cache rc
    where not exists (
      select 1 from nuevo n
      where n.cod_producto = rc.cod_producto
        and n.semana       = rc.semana
        and n.id_zona      = rc.id_zona)
    returning 1
  ),
  -- UPSERT: inserta claves nuevas; actualiza SOLO si el valor cambió (comparación
  -- textual → idéntico incluso en escala del numeric).
  ups as (
    insert into wh.rotacion_cache as rc
           (cod_producto, semana, id_zona, unidades, kg_equiv, refrescado_en)
    select n.cod_producto, n.semana, n.id_zona, n.unidades, n.kg_equiv, now()
    from nuevo n
    on conflict (cod_producto, semana, id_zona) do update
       set unidades      = excluded.unidades,
           kg_equiv      = excluded.kg_equiv,
           refrescado_en = excluded.refrescado_en
     where (rc.unidades::text, rc.kg_equiv::text)
           is distinct from (excluded.unidades::text, excluded.kg_equiv::text)
    returning 1
  )
  select (select count(*) from nuevo),
         (select count(*) from ups),
         (select count(*) from del)
    into v_filas, v_escritas, v_borradas;

  -- Latido: preserva max(refrescado_en) = hora del último refresco exitoso
  -- (lo usa mos.wh_rotacion_semanal como guardia de frescura de 2h). Solo si
  -- no se escribió ninguna fila; toca 1 sola fila (la más antigua → rota).
  if v_escritas = 0 then
    update wh.rotacion_cache t
       set refrescado_en = now()
     where (t.cod_producto, t.semana, t.id_zona) = (
             select o.cod_producto, o.semana, o.id_zona
             from wh.rotacion_cache o
             order by o.refrescado_en, o.cod_producto, o.semana, o.id_zona
             limit 1);
  end if;

  return jsonb_build_object('ok', true, 'filas', v_filas,
                            'escritas', v_escritas, 'borradas', v_borradas,
                            'ms', round(extract(milliseconds from clock_timestamp() - v_t0)));
end; $function$;

-- (create or replace conserva grants; se reafirman por claridad, idénticos a 424)
revoke all on function wh.rotacion_cache_refrescar(int) from public, anon;
grant execute on function wh.rotacion_cache_refrescar(int) to service_role;


-- ════════════════════════════════════════════════════════════════════════════
-- VERIFICACIÓN (correr tras aplicar)
-- ════════════════════════════════════════════════════════════════════════════
-- 1) Correr el refresco y ver el diferencial:
--      select wh.rotacion_cache_refrescar(8);
--    Esperado: 'filas' ≈ total (~6,350); 'escritas' pequeño (0 → se hizo latido);
--    'borradas' 0 salvo lunes/anulaciones. Una 2ª corrida inmediata: escritas=0, borradas=0.
--
-- 2) Equivalencia de contenido tabla vs cálculo fresco (debe dar n iguales y md5 igual).
--    refrescado_en se excluye a propósito (es la única columna con semántica por fila
--    distinta; el lector solo usa su max()).
--
-- with params as (
--   select ((date_trunc('week', now() at time zone 'America/Lima') at time zone 'America/Lima')
--           - ('7 weeks')::interval) as v_ini
-- ),
-- guias_win as (
--   select g.id_guia, to_char(g.fecha at time zone 'America/Lima', 'IYYY"-W"IW') as sem,
--          coalesce(nullif(btrim(g.id_zona), ''), 'SIN_ZONA') as zona
--   from wh.guias g, params
--   where g.tipo like 'SALIDA%' and upper(coalesce(g.estado, '')) in ('CERRADA','AUTOCERRADA')
--     and g.fecha is not null and g.fecha >= params.v_ini and g.fecha <= now()
-- ),
-- det as (
--   select upper(btrim(d.cod_producto)) as cb, gw.sem, gw.zona, sum(coalesce(d.cant_recibida,0)) as unidades
--   from wh.guia_detalle d join guias_win gw on gw.id_guia = d.id_guia
--   where upper(coalesce(d.observacion,'')) <> 'ANULADO' and coalesce(btrim(d.cod_producto),'') <> ''
--     and coalesce(d.cant_recibida,0) > 0
--   group by 1,2,3
-- ),
-- filas as (select cb, sem, zona, unidades from det
--           union all select cb, sem, '', sum(unidades) from det group by cb, sem),
-- conv as (
--   select distinct on (cb) cb, f_canon from (
--     select upper(btrim(pr.codigo_barra)) as cb,
--            case when coalesce(nullif(btrim(pr.codigo_producto_base),''),'') <> '' and coalesce(pr.factor_conversion_base,0) > 0 then pr.factor_conversion_base
--                 when upper(coalesce(pr.unidad_medida,'')) in ('KGM','KG','LTR','L','MTR','M','GR','GMS','G','GRAMO','GRAMOS','KILO','KILOS','LITRO','LITROS') then 1::numeric
--                 when coalesce(nullif(pr.factor_conversion,0),1) <> 1 then coalesce(nullif(pr.factor_conversion,0),1)
--                 else 1::numeric end as f_canon, 0 as prio, pr.id_producto as ord
--     from mos.productos pr where coalesce(btrim(pr.codigo_barra),'') <> ''
--     union all
--     select upper(btrim(e.codigo_barra)), coalesce(dueño.f, 1::numeric), 1, e.id_equiv
--     from mos.equivalencias e
--     left join lateral (
--       select case when coalesce(nullif(btrim(d.codigo_producto_base),''),'') <> '' and coalesce(d.factor_conversion_base,0) > 0
--                   then d.factor_conversion_base else 1::numeric end as f
--       from mos.productos d
--       where (coalesce(nullif(btrim(d.sku_base),''), d.id_producto) = e.sku_base or d.id_producto = e.sku_base)
--         and coalesce(nullif(d.factor_conversion,0),1) = 1
--       limit 1) dueño on true
--     where e.activo and coalesce(btrim(e.codigo_barra),'') <> ''
--   ) u order by cb, prio, ord
-- ),
-- nuevo as (
--   select f.cb as cod_producto, f.sem as semana, f.zona as id_zona, f.unidades,
--          case when c.cb is not null then round(f.unidades * c.f_canon, 3) end as kg_equiv
--   from filas f left join conv c on c.cb = f.cb
-- )
-- select 'calculo' as fuente, count(*) n,
--        md5(string_agg(cod_producto||'|'||semana||'|'||id_zona||'|'||unidades::text||'|'||coalesce(kg_equiv::text,'~'),
--                       ',' order by cod_producto, semana, id_zona)) h
-- from nuevo
-- union all
-- select 'tabla', count(*),
--        md5(string_agg(cod_producto||'|'||semana||'|'||id_zona||'|'||unidades::text||'|'||coalesce(kg_equiv::text,'~'),
--                       ',' order by cod_producto, semana, id_zona))
-- from wh.rotacion_cache;
--
-- 3) Frescura del lector intacta (debe ser ≈ hora del último cron, < 2h):
--      select max(refrescado_en), now() - max(refrescado_en) as edad from wh.rotacion_cache;
--
-- 4) Churn (comparar contra la medición base 237,724 ins / 237,421 del en 33h):
--      select n_tup_ins, n_tup_upd, n_tup_hot_upd, n_tup_del, n_dead_tup
--      from pg_stat_user_tables where relid = 'wh.rotacion_cache'::regclass;
--      select ts, resultado from mos.cron_log where job = 'wh-rotacion-cache' order by ts desc limit 24;


-- ════════════════════════════════════════════════════════════════════════════
-- ROLLBACK — definición VIVA original (pg_get_functiondef, 2026-10-07), íntegra.
-- Para revertir: descomentar y ejecutar este bloque.
-- ════════════════════════════════════════════════════════════════════════════
-- CREATE OR REPLACE FUNCTION wh.rotacion_cache_refrescar(p_semanas integer DEFAULT 8)
--  RETURNS jsonb
--  LANGUAGE plpgsql
--  SECURITY DEFINER
--  SET search_path TO ''
-- AS $function$
-- declare
--   v_n int := greatest(1, least(12, coalesce(p_semanas, 8)));
--   v_ini timestamptz;
--   v_filas int;
--   v_t0 timestamptz := clock_timestamp();
-- begin
--   -- [rev B4] serializar refreshes concurrentes (cron + manual futuro): sin esto,
--   -- dos delete+insert cruzados bajo READ COMMITTED terminan en PK violation.
--   perform pg_advisory_xact_lock(hashtext('wh_rotcache_refresh'));
--
--   v_ini := ((date_trunc('week', now() at time zone 'America/Lima') at time zone 'America/Lima')
--             - ((v_n - 1)::text || ' weeks')::interval);
--
--   delete from wh.rotacion_cache;
--
--   with guias_win as (
--     select g.id_guia,
--            to_char(g.fecha at time zone 'America/Lima', 'IYYY"-W"IW') as sem,
--            coalesce(nullif(btrim(g.id_zona), ''), 'SIN_ZONA')          as zona
--     from wh.guias g
--     where g.tipo like 'SALIDA%'
--       and upper(coalesce(g.estado, '')) in ('CERRADA', 'AUTOCERRADA')
--       and g.fecha is not null
--       and g.fecha >= v_ini
--       and g.fecha <= now()
--   ),
--   det as (
--     select upper(btrim(d.cod_producto)) as cb, gw.sem, gw.zona,
--            sum(coalesce(d.cant_recibida, 0)) as unidades
--     from wh.guia_detalle d
--     join guias_win gw on gw.id_guia = d.id_guia
--     where upper(coalesce(d.observacion, '')) <> 'ANULADO'
--       and coalesce(btrim(d.cod_producto), '') <> ''
--       and coalesce(d.cant_recibida, 0) > 0
--     group by 1, 2, 3
--   ),
--   -- por zona + fila total (zona='')
--   filas as (
--     select cb, sem, zona, unidades from det
--     union all
--     select cb, sem, '' as zona, sum(unidades) from det group by cb, sem
--   ),
--   -- factor de conversión a canónico por producto (regla mos._venta_canonico):
--   --   derivado → factor_conversion_base (porción) · peso → 1:1 · presentación → factor_conversion
--   -- [rev C1] distinct on: codigo_barra NO tiene unique en mos.productos — un cb duplicado
--   --   histórico duplicaría el left join y reventaría la PK del insert (refresh congelado).
--   -- [rev B2] derivado ANTES que peso: un derivado mal etiquetado KGM debe usar su porción.
--   -- [rev B1] presentación fraccionaria (0<factor<1) también convierte (alineado con SQL 425).
--   conv as (
--     -- [rev pase2-M1] las guías registran el codigoBarra REAL escaneado — que puede ser una
--     -- EQUIVALENCIA activa (top-3 de rotación del almacén salía kg NULL). Se agregan con el
--     -- factor de su grupo: 1:1 si el dueño es canónico/granel, ×porción si el dueño es derivado.
--     -- prio 0 = productos gana sobre equivalencia ante colisión histórica de cb.
--     select distinct on (cb) cb, f_canon from (
--       select upper(btrim(pr.codigo_barra)) as cb,
--              case
--                when coalesce(nullif(btrim(pr.codigo_producto_base), ''), '') <> ''
--                     and coalesce(pr.factor_conversion_base, 0) > 0
--                  then pr.factor_conversion_base
--                when upper(coalesce(pr.unidad_medida, '')) in
--                     ('KGM','KG','LTR','L','MTR','M','GR','GMS','G','GRAMO','GRAMOS','KILO','KILOS','LITRO','LITROS')
--                  then 1::numeric
--                when coalesce(nullif(pr.factor_conversion, 0), 1) <> 1
--                  then coalesce(nullif(pr.factor_conversion, 0), 1)
--                else 1::numeric
--              end as f_canon,
--              0 as prio, pr.id_producto as ord
--       from mos.productos pr
--       where coalesce(btrim(pr.codigo_barra), '') <> ''
--       union all
--       select upper(btrim(e.codigo_barra)),
--              coalesce(dueño.f, 1::numeric),
--              1 as prio, e.id_equiv
--       from mos.equivalencias e
--       left join lateral (
--         select case
--                  when coalesce(nullif(btrim(d.codigo_producto_base), ''), '') <> ''
--                       and coalesce(d.factor_conversion_base, 0) > 0
--                    then d.factor_conversion_base
--                  else 1::numeric
--                end as f
--         from mos.productos d
--         where (coalesce(nullif(btrim(d.sku_base), ''), d.id_producto) = e.sku_base
--                or d.id_producto = e.sku_base)
--           and coalesce(nullif(d.factor_conversion, 0), 1) = 1
--         limit 1
--       ) dueño on true
--       where e.activo and coalesce(btrim(e.codigo_barra), '') <> ''
--     ) u
--     order by cb, prio, ord
--   )
--   insert into wh.rotacion_cache (cod_producto, semana, id_zona, unidades, kg_equiv, refrescado_en)
--   select f.cb, f.sem, f.zona, f.unidades,
--          case when c.cb is not null then round(f.unidades * c.f_canon, 3) end,
--          now()
--   from filas f
--   left join conv c on c.cb = f.cb;
--
--   get diagnostics v_filas = row_count;
--   return jsonb_build_object('ok', true, 'filas', v_filas,
--                             'ms', round(extract(milliseconds from clock_timestamp() - v_t0)));
-- end; $function$;
--
-- (wh.cron_rotacion_cache() y el cron.job 46 NO se modifican en 1033.)
