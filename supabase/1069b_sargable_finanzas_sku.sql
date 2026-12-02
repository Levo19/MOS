-- 1069b · perf · predicados de fecha sargables: finanzas_dia_sku, finanzas_dia_sku_tickets y el lateral de
--         colaboraciones de liquidaciones_pendientes — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1069b_generar.cjs desde pg_get_functiondef VIVO (2026-12-01 23:38 Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, volatilidad y GRANTs (los ACL no se tocan).
-- Solo cambia la PLANIFICACIÓN: ninguna firma, ningún cálculo, ningún orden de salida explícito.
--   mos.finanzas_dia_sku(jsonb)           : 1 predicado(s)
--   mos.finanzas_dia_sku_tickets(jsonb)   : 2 predicado(s)
--   mos.liquidaciones_pendientes(jsonb)   : 1 predicado(s) (+1 sin tocar a propósito)
-- Equivalencia: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'. Exacta también con null (null en ambos lados).
--               Las columnas convertidas (me.ventas.fecha, wh.envasados.fecha) son timestamptz; los límites son date.
-- ORDEN DE APLICACIÓN: 1067 (ix_wh_envasados_fecha) -> 1069a (índices de expresión en mos.productos) -> 1068 -> 1069b.
--   Sin 1069a/1067 sigue siendo correcto (misma salida), solo gana menos.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1069b_ensayo.mjs"  (crea 1067+1069a en la tx, aplica 1069b, compara, ROLLBACK)
-- Rollback:    1069b_rollback.sql (versiones vivas previas, verbatim salvo fin de línea CRLF->LF)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── mos.finanzas_dia_sku(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.finanzas_dia_sku(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1069b] perf: ventas del día por rango sargable (ix_me_ventas_fecha). Requiere 1069a para el resto de la ganancia.
declare
  v_fecha text := nullif(btrim(coalesce(p->>'fecha','')),'');
  v_sku   text := upper(btrim(coalesce(p->>'skuBase','')));
  v_d     date;
  v_margen numeric;
  v_costo_canon numeric := 0;
  v_out   jsonb;
begin
  if not mos._claim_ok() then return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA'); end if;
  if v_sku = '' then return jsonb_build_object('ok',false,'error','Requiere skuBase'); end if;
  v_d := coalesce(v_fecha::date, (now() at time zone 'America/Lima')::date);

  -- margen de respaldo (el mismo que usa el resumen del día para los SKU sin costo)
  v_margen := coalesce((select nullif(btrim(valor),'')::numeric from mos.config
                         where clave = 'finMargenDefault' limit 1), 15);

  -- costo por unidad BASE del canónico del grupo
  select coalesce(pr.precio_costo,0) into v_costo_canon
    from mos.productos pr
   where upper(btrim(coalesce(pr.sku_base,''))) = v_sku
     and coalesce(nullif(pr.factor_conversion,0),1) = 1
   order by pr.codigo_barra limit 1;

  with vcobr as (
    -- mismo universo que finanzas_dia: cobrado, sin anular, sin crédito
    select v.id_venta
      from me.ventas v
     where v.fecha >= ((v_d)::timestamp at time zone 'America/Lima') and v.fecha < (((v_d) + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
       and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO')
  ),
  lin as (
    select upper(btrim(coalesce(d.cod_barras,''))) as cb,
           upper(btrim(coalesce(d.sku,'')))       as sk,
           coalesce(d.cantidad,0)::numeric         as cantidad,
           coalesce(d.subtotal, d.precio * d.cantidad, 0)::numeric as ingreso,
           coalesce(d.nombre,'')                   as nombre_venta,
           coalesce(d.unidad_medida,'')            as um
      from me.ventas_detalle d
      join vcobr v on v.id_venta = d.id_venta
  ),
  -- se resuelve el PRODUCTO REAL de cada línea (la presentación exacta que pasó por caja)
  res as (
    select l.*,
           pr.id_producto, pr.descripcion, pr.codigo_barra,
           coalesce(nullif(pr.factor_conversion,0),1)::numeric as factor,
           coalesce(pr.precio_venta,0)::numeric as precio_lista
      from lin l
      left join lateral (
        select * from mos.productos q
         where upper(btrim(coalesce(q.codigo_barra,''))) = l.cb
            or upper(btrim(coalesce(q.codigo_barra,''))) = l.sk
            or upper(btrim(coalesce(q.id_producto,'')))  = l.sk
         order by q.id_producto limit 1
      ) pr on true
     where upper(btrim(coalesce(pr.sku_base,''))) = v_sku
  ),
  grp as (
    select coalesce(nullif(r.codigo_barra,''), r.cb, r.sk) as clave,
           max(coalesce(nullif(r.descripcion,''), r.nombre_venta)) as nombre,
           max(r.factor)        as factor,
           max(r.precio_lista)  as precio_lista,
           max(r.um)            as um,
           sum(r.cantidad)      as cantidad,
           sum(r.cantidad * r.factor) as unidades_base,
           mos._r2(sum(r.ingreso))    as ingreso,
           count(*)             as lineas
      from res r
     group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'clave',        g.clave,
           'nombre',       g.nombre,
           'factor',       g.factor,
           'esBase',       (g.factor = 1),
           'unidad',       g.um,
           'cantidad',     g.cantidad,
           'unidadesBase', g.unidades_base,
           'lineas',       g.lineas,
           'ingreso',      g.ingreso,
           'precioProm',   case when g.cantidad > 0 then mos._r2(g.ingreso / g.cantidad) else 0 end,
           'precioLista',  g.precio_lista,
           -- costo: SIEMPRE el del canónico × unidades base. Es lo que hace comparable a una
           -- presentación con su granel: mismo costo por unidad, distinto precio.
           'costo',        case when v_costo_canon > 0
                                then mos._r2(g.unidades_base * v_costo_canon)
                                else mos._r2(g.ingreso * (1 - v_margen/100)) end,
           'esEstimado',   (v_costo_canon <= 0),
           'margenPct',    case when v_costo_canon > 0 and g.ingreso > 0
                                then round(((g.ingreso - (g.unidades_base * v_costo_canon)) / g.ingreso) * 1000) / 10.0
                                else null end
         ) order by g.ingreso desc), '[]'::jsonb)
    into v_out
    from grp g;

  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'skuBase',        v_sku,
    'fecha',          to_char(v_d,'YYYY-MM-DD'),
    'costoUnitBase',  v_costo_canon,
    'margenDefault',  v_margen,
    'items',          coalesce(v_out,'[]'::jsonb)
  ));
end;
$function$;

-- ───────────── mos.finanzas_dia_sku_tickets(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.finanzas_dia_sku_tickets(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1069b] perf: ventas del día por rango sargable (x2: conteo y lista). Requiere 1069a para el resto de la ganancia.
declare
  v_fecha text := nullif(btrim(coalesce(p->>'fecha','')),'');
  v_sku   text := upper(btrim(coalesce(p->>'skuBase','')));
  v_clave text := nullif(btrim(coalesce(p->>'clave','')),'');
  v_seg   text := nullif(btrim(coalesce(p->>'segmentoId','')),'');
  v_lim   int  := greatest(1, least(200, coalesce((p->>'limite')::int, 80)));
  v_d     date;
  v_tramos jsonb;
  v_tot   int := 0;
  v_out   jsonb;
begin
  if not mos._claim_ok() then return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA'); end if;
  if v_sku = '' then return jsonb_build_object('ok',false,'error','Requiere skuBase'); end if;
  v_d := coalesce(v_fecha::date, (now() at time zone 'America/Lima')::date);
  select t.tramos into v_tramos from mos.precio_tramos t where upper(btrim(t.sku_base)) = v_sku;

  -- ¿Cuántos tickets del día tienen una línea de este SKU que además pase el filtro pedido?
  select count(*)::int into v_tot
    from me.ventas v
   where v.fecha >= ((v_d)::timestamp at time zone 'America/Lima') and v.fecha < (((v_d) + 1)::timestamp at time zone 'America/Lima')
     and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
     and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO')
     and mos._tk_linea_ok(v.id_venta, v_sku, v_clave, v_seg, v_tramos);

  select coalesce(jsonb_agg(x.obj order by x.orden desc), '[]'::jsonb) into v_out
    from (
      select v.fecha as orden, jsonb_build_object(
        'idVenta',     v.id_venta,
        'hora',        to_char(v.fecha at time zone 'America/Lima','HH24:MI'),
        'correlativo', coalesce(v.correlativo,''),
        'tipoDoc',     coalesce(v.tipo_doc,''),
        'formaPago',   coalesce(v.forma_pago,''),
        'vendedor',    coalesce(v.vendedor,''),
        'cliente',     coalesce(nullif(btrim(v.cliente_nombre),''),''),
        'total',       coalesce(v.total,0),
        'lineas',      coalesce((
          select jsonb_agg(jsonb_build_object(
                   'nombre',   coalesce(d.nombre,''),
                   'cantidad', coalesce(d.cantidad,0),
                   'precio',   coalesce(d.precio,0),
                   'subtotal', coalesce(d.subtotal, d.precio*d.cantidad, 0),
                   'unidad',   coalesce(d.unidad_medida,''),
                   'segmento', coalesce(nullif(btrim(d.segmento_nombre),''), ''),
                   'esEste',   exists (
                     select 1 from mos.productos pr
                      where upper(btrim(coalesce(pr.sku_base,''))) = v_sku
                        and (upper(btrim(coalesce(pr.codigo_barra,''))) = upper(btrim(coalesce(d.cod_barras,'')))
                          or upper(btrim(coalesce(pr.codigo_barra,''))) = upper(btrim(coalesce(d.sku,'')))
                          or upper(btrim(coalesce(pr.id_producto,'')))  = upper(btrim(coalesce(d.sku,'')))))
                 ) order by d.linea)
            from me.ventas_detalle d where d.id_venta = v.id_venta), '[]'::jsonb)
      ) obj
      from me.ventas v
     where v.fecha >= ((v_d)::timestamp at time zone 'America/Lima') and v.fecha < (((v_d) + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
       and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO')
       and mos._tk_linea_ok(v.id_venta, v_sku, v_clave, v_seg, v_tramos)
     order by v.fecha desc
     limit v_lim
    ) x;

  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'skuBase', v_sku, 'fecha', to_char(v_d,'YYYY-MM-DD'),
    'filtroClave', coalesce(v_clave,''), 'filtroSegmento', coalesce(v_seg,''),
    'total', v_tot, 'mostrados', jsonb_array_length(coalesce(v_out,'[]'::jsonb)),
    'tickets', coalesce(v_out,'[]'::jsonb)));
end;
$function$;

-- ───────────── mos.liquidaciones_pendientes(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.liquidaciones_pendientes(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1069b] perf: lateral de colaboraciones (wh.envasados) por rango del día de la fila (ix_wh_envasados_fecha de 1067). Consumo a crédito y filtro to_char sin tocar.
declare
  v_hasta text := coalesce(nullif(btrim(coalesce(p->>'hasta','')), ''),
                           to_char((now() at time zone 'America/Lima')::date, 'YYYY-MM-DD'));
  v_desde text;
  v_arr   jsonb;
  v_fr    jsonb;
begin
  if not mos._claim_ok() then return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA'); end if;
  v_desde := coalesce(nullif(btrim(coalesce(p->>'desde','')), ''),
                      to_char(v_hasta::date - 29, 'YYYY-MM-DD'));
  v_fr := mos._frescura_sombra();

  with filtrado as (
    select
      coalesce(d.id_personal,'')                                       as id_personal,
      coalesce(d.nombre,'')                                            as nombre,
      upper(coalesce(d.rol,''))                                        as rol,
      coalesce(d.app_origen,'')                                        as app_origen,
      (lower(coalesce(d.virtual,'false')) = 'true'
        or coalesce(d.id_personal,'') like 'MEX:%')                    as virtual,
      to_char((d.fecha at time zone 'America/Lima')::date, 'YYYY-MM-DD') as f,
      coalesce(d.auditado, false)                                      as auditado,
      coalesce(d.monto_base, 0)                                        as monto_base,
      coalesce(d.pago_envasado, 0)                                     as pago_envasado,
      coalesce(d.bono_meta, 0)                                         as bono_meta,
      coalesce(d.bonificacion, 0)                                      as bonificacion,
      coalesce(d.sancion, 0)                                           as sancion,
      coalesce(d.total_dia, 0)                                         as total_dia,
      coalesce(d.score_final, 0)                                       as score_final,
      coalesce(d.evaluaciones_count, 0)::int                           as evaluaciones_count,
      coalesce(d.auditorias_hechas, 0)::int                            as auditorias_hechas,
      coalesce(d.meta_auditorias, 0)::int                             as meta_auditorias,
      coalesce(d.cumplio_auditorias, false)                           as cumplio_auditorias,
      coalesce(d.tarifa_envasado, 0)                                   as tarifa_envasado,
      coalesce(d.bonificacion_motivo,'')                               as bonificacion_motivo,
      coalesce(d.sancion_motivo,'')                                    as sancion_motivo,
      coalesce(d.productos_envasados, 0)                               as productos_envasados,
      coalesce(d.envasados_colab, 0)                                   as envasados_colab,
      coalesce(d.pago_envasado_colab, 0)                               as pago_envasado_colab,
      -- [422] consumo a crédito de ESE día (deuda viva de esa fecha, doc exacto)
      coalesce(cdia.total, 0)                                          as consumo_total,
      coalesce(cdia.n, 0)                                              as consumo_n,
      coalesce(colab.nombres, '{}'::text[]) as envasado_colaboradores
    from mos.liquidaciones_dia d
    left join mos.personal per on per.id_personal = d.id_personal
    left join lateral (
      select round(coalesce(sum(v.total),0)::numeric,2) as total, count(*)::int as n
        from me.ventas v
       where btrim(coalesce(per.documento,'')) <> ''
         and upper(v.forma_pago) = 'CREDITO'
         and btrim(coalesce(v.cliente_doc,'')) = btrim(per.documento)
         and (v.fecha at time zone 'America/Lima')::date = (d.fecha at time zone 'America/Lima')::date
    ) cdia on true
    left join lateral (
      select array_agg(distinct nm) as nombres from (
        select case when lower(btrim(e.usuario)) = lower(btrim(coalesce(d.nombre,''))) then e.colaborador else e.usuario end as nm
          from wh.envasados e
         where e.fecha >= (((d.fecha at time zone 'America/Lima')::date)::timestamp at time zone 'America/Lima') and e.fecha < ((((d.fecha at time zone 'America/Lima')::date) + 1)::timestamp at time zone 'America/Lima')
           and coalesce(btrim(e.colaborador),'') <> ''
           and lower(btrim(e.usuario)) <> lower(btrim(e.colaborador))
           and (lower(btrim(e.usuario)) = lower(btrim(coalesce(d.nombre,''))) or lower(btrim(e.colaborador)) = lower(btrim(coalesce(d.nombre,''))))
      ) s where coalesce(btrim(nm),'') <> ''
    ) colab on true
    where upper(coalesce(d.estado,'')) = 'PENDIENTE'
      and to_char((d.fecha at time zone 'America/Lima')::date, 'YYYY-MM-DD') between v_desde and v_hasta
  ),
  por_persona as (
    select
      id_personal,
      max(nombre)     filter (where true) as nombre,
      max(rol)        as rol,
      max(app_origen) as app_origen,
      bool_or(virtual) as virtual,
      jsonb_agg(
        jsonb_build_object(
          'fecha',             f,
          'presente',          true,
          'auditado',          auditado,
          'montoBase',         monto_base,
          'pagoEnvasado',      pago_envasado,
          'bonoMeta',          bono_meta,
          'bonificacion',      bonificacion,
          'sancion',           sancion,
          'totalDia',          total_dia,
          'scoreFinal',        score_final,
          'evaluacionesCount', evaluaciones_count,
          'auditoriasHechas',   auditorias_hechas,
          'metaAuditorias',     meta_auditorias,
          'cumplioAuditorias',  cumplio_auditorias,
          'tarifaEnvasado',    tarifa_envasado,
          'bonificacionMotivo', bonificacion_motivo,
          'sancionMotivo',      sancion_motivo,
          'productosEnvasados', productos_envasados,
          'envasadosColab',     envasados_colab,
          'pagoEnvasadoColab',  pago_envasado_colab,
          'envasadoColaboradores', to_jsonb(envasado_colaboradores),
          'consumoDia',         jsonb_build_object('total', consumo_total, 'n', consumo_n)
        ) order by f
      )                                                  as dias,
      round(sum(total_dia)::numeric, 2)                  as total,
      round(sum(consumo_total)::numeric, 2)              as consumo_total,
      count(*)::int                                      as cantidad_dias
    from filtrado
    group by id_personal
  )
  select coalesce(jsonb_agg(
           jsonb_build_object(
             'idPersonal',   id_personal,
             'nombre',       nombre,
             'rol',          rol,
             'appOrigen',    app_origen,
             'virtual',      virtual,
             'dias',         dias,
             'total',        total,
             'consumoTotal', consumo_total,
             'cantidadDias', cantidad_dias
           )
           order by total desc, nombre asc
         ), '[]'::jsonb)
    into v_arr
  from por_persona
  where cantidad_dias > 0;

  return jsonb_build_object(
           'ok',    true,
           'data',  v_arr,
           'rango', jsonb_build_object('desde', v_desde, 'hasta', v_hasta),
           'fast',  true
         ) || v_fr;
end;
$function$;

select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('mos','finanzas_dia_sku'),('mos','finanzas_dia_sku_tickets'),('mos','liquidaciones_pendientes'))
 order by 1;
