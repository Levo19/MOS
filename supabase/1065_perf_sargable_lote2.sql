-- 1065 · perf · LOTE 2 de predicados de fecha sargables — MOS/ME/WH (rzbzdeipbtqkzjqdchqk)
-- Generado por 1065_generar.cjs desde pg_get_functiondef VIVO (2026-12-01 23:16 Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, volatilidad y GRANTs (los ACL no se tocan).
-- Solo cambia la PLANIFICACIÓN: ninguna firma, ningún cálculo, ningún orden de salida explícito.
--   mos.resumen_dia(date, text)                 : 11 predicado(s)
--   me.radio_ventas()                           : 4 predicado(s)
--   mos.finanzas_dia_sku_tramos(jsonb)          : 2 predicado(s)
--   mos.cabina_heat_dias(jsonb)                 : 1 predicado(s)
--   mos.cabina_dia_zonas(jsonb)                 : 1 predicado(s)
--   mos.finanzas_rango(text, text)              : 3 predicado(s)
--   mos.prov_stock_ubicaciones(jsonb)           : 2 predicado(s)
-- Equivalencia: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'; '>= d', '<= d' y 'between' análogos.
--               Exacta también en lógica de 3 valores (null en ts o en d da null en ambos lados). Todas las columnas
--               convertidas son timestamptz y todos los límites son de tipo date.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1065_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1065_rollback.sql (versiones vivas previas, verbatim)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── mos.resumen_dia(date, text) ─────────────
CREATE OR REPLACE FUNCTION mos.resumen_dia(p_fecha date, p_id_personal text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1065] perf: 11 predicados de día (ventas x2, envasados, auditorías ME, auditorías WH, evaluaciones x4, sesiones WH, cajas) -> rango. Ningún cálculo cambia.
declare
  v_meta_cajero    numeric := mos._cfg_num('evalMetaCajero', 2000);
  v_bono_base      numeric := mos._cfg_num('evalBonoMetaBase', 8);
  v_bono_doble     numeric := mos._cfg_num('evalBonoMetaDoble', 15);
  v_tarifa_env     numeric := mos._cfg_num('evalTarifaEnvasadoPorUnidad', 0.10);
  v_meta_aud_def   numeric := mos._cfg_num('evalMetaAuditorias', 30);
  -- pesos (cfg/100, mismos defaults que _getEvalConfig)
  v_peso_ventas    numeric := mos._cfg_num('evalPesoVentas',   30) / 100.0;
  v_peso_audit     numeric := mos._cfg_num('evalPesoAudit',    20) / 100.0;
  v_peso_limp      numeric := mos._cfg_num('evalPesoLimp',     15) / 100.0;
  v_peso_control   numeric := mos._cfg_num('evalPesoControl',  35) / 100.0;
  v_out            jsonb;
begin
  if not mos._claim_ok() then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;

  with
  -- ── Personal evaluable (igual que 93) ────────────────────────────────────────────────────────────
  per as (
    select p.id_personal, p.nombre, coalesce(p.apellido,'') as apellido, upper(coalesce(p.rol,'')) as rol,
           p.app_origen, coalesce(p.monto_base,0)::numeric as monto_base,
           lower(btrim(p.nombre)) as n1,
           lower(btrim(p.nombre || ' ' || coalesce(p.apellido,''))) as nfull
    from mos.personal p
    where p.estado = true
      and upper(coalesce(p.app_origen,'')) <> 'MOS'
      and upper(coalesce(p.rol,'')) not in ('MASTER','ADMINISTRADOR','ADMIN')
      and (p_id_personal is null or p.id_personal = p_id_personal)
  ),
  -- ── VENTAS COBRADAS del día (igual que 93) ────────────────────────────────────────────────────────
  v_ventas as (
    select pr.id_personal,
           coalesce(c.zona_id,'') as zona,
           coalesce(v.total,0)::numeric as total
    from me.ventas v
    join per pr
      on pr.rol in ('CAJERO','VENDEDOR')
     and lower(btrim(coalesce(v.vendedor,''))) <> ''
     and ( lower(btrim(v.vendedor)) = pr.n1
        or position(pr.n1 in lower(btrim(v.vendedor))) > 0
        or position(lower(btrim(v.vendedor)) in pr.n1) > 0 )
    left join me.cajas c on c.id_caja = v.id_caja
    where v.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and v.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
      and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%' /* [1046] */ and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO')
  ),
  ventas_tot as (
    select id_personal, round(sum(total),2) as ventas_reales
    from v_ventas group by id_personal
  ),
  ventas_zona as (
    select id_personal, zona, sum(total) as tot
    from v_ventas where zona <> '' group by id_personal, zona
  ),
  zona_ppal as (
    select distinct on (id_personal) id_personal, zona
    from ventas_zona
    order by id_personal, tot desc, zona
  ),
  -- meta de VENTA y de AUDITORÍAS efectivas por persona POS (politica zona ppal si >0, si no defaults)
  meta_pers as (
    select pr.id_personal,
           coalesce(
             nullif( (select (z.politica_json->>'metaDiaria')::numeric
                        from mos.zonas z
                       where z.id_zona = zp.zona
                         and z.politica_json is not null
                         and (z.politica_json->>'metaDiaria') ~ '^-?[0-9]+(\.[0-9]+)?$'
                         and (z.politica_json->>'metaDiaria')::numeric > 0), 0),
             v_meta_cajero) as meta_venta,
           coalesce(
             nullif( (select (z.politica_json->>'metaAuditorias')::numeric
                        from mos.zonas z
                       where z.id_zona = zp.zona
                         and z.politica_json is not null
                         and (z.politica_json->>'metaAuditorias') ~ '^-?[0-9]+(\.[0-9]+)?$'
                         and (z.politica_json->>'metaAuditorias')::numeric > 0), 0),
             v_meta_aud_def) as meta_aud
    from per pr
    left join zona_ppal zp on zp.id_personal = pr.id_personal
    where pr.rol in ('CAJERO','VENDEDOR')
  ),
  -- ── ENVASADOS COMPLETADO del día (igual que 93) ───────────────────────────────────────────────────
  env_tot as (
    select pr.id_personal, sum(coalesce(e.unidades_producidas,0)::numeric) as envasados
    from wh.envasados e
    join per pr
      on pr.rol in ('ENVASADOR','ALMACENERO')
     and lower(btrim(coalesce(e.usuario,''))) <> ''
     and ( lower(btrim(e.usuario)) = pr.nfull
        or position(pr.n1 in lower(btrim(e.usuario))) > 0
        or position(lower(btrim(e.usuario)) in pr.nfull) > 0 )
    where e.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and e.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
      and upper(coalesce(e.estado,'')) = 'COMPLETADO'
    group by pr.id_personal
  ),
  -- ── AUDITORÍAS del día (réplica de _calcularKpisAutoDia auditoriasHechas) ───────────────────────────
  -- CAJERO/VENDEDOR → me.auditorias: match por PRIMER nombre (n1), contención bidireccional vs vendedor.
  aud_me as (
    select pr.id_personal, count(*)::numeric as hechas
    from me.auditorias a
    join per pr
      on pr.rol in ('CAJERO','VENDEDOR')
     and lower(btrim(coalesce(a.vendedor,''))) <> ''
     and ( lower(btrim(a.vendedor)) = pr.n1
        or position(pr.n1 in lower(btrim(a.vendedor))) > 0
        or position(lower(btrim(a.vendedor)) in pr.n1) > 0 )
    where a.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and a.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
    group by pr.id_personal
  ),
  -- ALMACENERO/ENVASADOR → wh.auditorias estado='EJECUTADA', match por nombre+apellido contención.
  --   GAS: uW===nfull OR uW contiene primer nombre OR nfull contiene uW. Réplica exacta.
  aud_wh as (
    select pr.id_personal, count(*)::numeric as hechas
    from wh.auditorias a
    join per pr
      on pr.rol in ('ALMACENERO','ENVASADOR')
     and lower(btrim(coalesce(a.usuario,''))) <> ''
     and ( lower(btrim(a.usuario)) = pr.nfull
        or position(pr.n1 in lower(btrim(a.usuario))) > 0
        or position(lower(btrim(a.usuario)) in pr.nfull) > 0 )
    where upper(coalesce(a.estado,'')) = 'EJECUTADA'
      and a.fecha_ejecucion >= ((p_fecha)::timestamp at time zone 'America/Lima') and a.fecha_ejecucion < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
    group by pr.id_personal
  ),
  aud_pers as (
    select pr.id_personal,
           coalesce(am.hechas, aw.hechas, 0)::numeric as auditorias_hechas
    from per pr
    left join aud_me am on am.id_personal = pr.id_personal
    left join aud_wh aw on aw.id_personal = pr.id_personal
  ),
  -- ── EVALUACIONES activas del día por persona (ACUMULATIVO MAX/OR/SUMA) ──────────────────────────────
  -- 1) agregados escalares por persona
  ev_agg as (
    select e.id_personal,
           count(*)::int                                   as cnt,
           coalesce(max(coalesce(e.limpieza_pct,0)),0)     as max_limp,
           coalesce(max(coalesce(e.limpieza_prof_pct,0)),0) as max_limp_prof,
           bool_and(coalesce(e.aplica_comision,  true))    as aplica_comision,
           bool_and(coalesce(e.aplica_bono_meta, true))    as aplica_bono_meta,
           round(coalesce(sum(case when coalesce(e.sancion,0)      > 0 then e.sancion      else 0 end),0),2) as sancion_total,
           round(coalesce(sum(case when coalesce(e.bonificacion,0) > 0 then e.bonificacion else 0 end),0),2) as bonificacion_total,
           string_agg(case when coalesce(btrim(e.comentario),'') <> ''
                           then '[' || coalesce(e.hora,'') || '] ' || e.comentario end,
                      E'\n' order by e.hora)                as comentarios
    from mos.evaluaciones e
    join per pr on pr.id_personal = e.id_personal
    where coalesce(e.activo, true) = true
      and e.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and e.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
    group by e.id_personal
  ),
  -- 2) control_checks: desplegar todas las llaves de todas las evals del día.
  --    OR acumulado por llave; checkTotal = #llaves distintas vistas; checkCount = #llaves true.
  ev_checks_raw as (
    select e.id_personal, kv.key as ckey,
           (kv.value = to_jsonb(true) or lower(kv.value::text) in ('true','"true"','1','"1"')) as cval
    from mos.evaluaciones e
    join per pr on pr.id_personal = e.id_personal
    cross join lateral jsonb_each(coalesce(e.control_checks, '{}'::jsonb)) kv
    where coalesce(e.activo, true) = true
      and e.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and e.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
      and jsonb_typeof(coalesce(e.control_checks,'{}'::jsonb)) = 'object'
  ),
  ev_checks_key as (
    select id_personal, ckey, bool_or(cval) as on_acum
    from ev_checks_raw group by id_personal, ckey
  ),
  ev_checks as (
    select id_personal,
           count(*)::int                                  as check_total_seen,
           count(*) filter (where on_acum)::int           as check_count,
           coalesce(jsonb_object_agg(ckey, true) filter (where on_acum), '{}'::jsonb) as checks_acum
    from ev_checks_key
    group by id_personal
  ),
  -- 3) detalles de sanción / bonificación [{hora,monto,motivo}] (orden por hora, igual que el push del GAS)
  ev_san_det as (
    select e.id_personal,
           coalesce(jsonb_agg(jsonb_build_object(
             'hora', coalesce(e.hora,''),
             'monto', e.sancion,
             'motivo', coalesce(e.sancion_motivo,'')
           ) order by e.hora), '[]'::jsonb) as detalle
    from mos.evaluaciones e
    join per pr on pr.id_personal = e.id_personal
    where coalesce(e.activo, true) = true
      and e.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and e.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
      and coalesce(e.sancion,0) > 0
    group by e.id_personal
  ),
  ev_bon_det as (
    select e.id_personal,
           coalesce(jsonb_agg(jsonb_build_object(
             'hora', coalesce(e.hora,''),
             'monto', e.bonificacion,
             'motivo', coalesce(e.bonificacion_motivo,'')
           ) order by e.hora), '[]'::jsonb) as detalle
    from mos.evaluaciones e
    join per pr on pr.id_personal = e.id_personal
    where coalesce(e.activo, true) = true
      and e.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and e.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
      and coalesce(e.bonificacion,0) > 0
    group by e.id_personal
  ),
  -- ── PRESENCIA (igual que 93) ──────────────────────────────────────────────────────────────────────
  pres_wh as (
    select distinct pr.id_personal
    from per pr
    join wh.sesiones s on s.id_personal = pr.id_personal
    where lower(coalesce(pr.app_origen,'')) = 'warehousemos'
      and s.fecha_inicio >= ((p_fecha)::timestamp at time zone 'America/Lima') and s.fecha_inicio < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
  ),
  pres_me_caja as (
    select distinct pr.id_personal
    from per pr
    join me.cajas c
      on lower(coalesce(pr.app_origen,'')) = 'mosexpress'
     and lower(btrim(coalesce(c.vendedor,''))) <> ''
     and ( lower(btrim(c.vendedor)) = pr.n1
        or position(pr.n1 in lower(btrim(c.vendedor))) > 0
        or position(lower(btrim(c.vendedor)) in pr.n1) > 0 )
    where c.fecha_apertura >= ((p_fecha)::timestamp at time zone 'America/Lima') and c.fecha_apertura < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
  ),
  pres_me_venta as (
    select distinct pr.id_personal
    from per pr
    join me.ventas v
      on lower(coalesce(pr.app_origen,'')) = 'mosexpress'
     and lower(btrim(coalesce(v.vendedor,''))) <> ''
     and ( lower(btrim(v.vendedor)) = pr.n1
        or position(pr.n1 in lower(btrim(v.vendedor))) > 0
        or position(lower(btrim(v.vendedor)) in pr.n1) > 0 )
    where v.fecha >= ((p_fecha)::timestamp at time zone 'America/Lima') and v.fecha < (((p_fecha) + 1)::timestamp at time zone 'America/Lima')
  ),
  -- ── ENSAMBLE por persona ──────────────────────────────────────────────────────────────────────────
  base as (
    select pr.*,
           coalesce(vt.ventas_reales,0)::numeric  as ventas_reales,
           coalesce(et.envasados,0)::numeric      as envasados,
           coalesce(mp.meta_venta, v_meta_cajero) as meta_venta,
           coalesce(mp.meta_aud,  v_meta_aud_def) as meta_aud,
           coalesce(ap.auditorias_hechas,0)::numeric as auditorias_hechas,
           coalesce(zp.zona,'')                   as zona_principal,
           coalesce(ea.cnt,0)                     as eval_count,
           coalesce(ea.cnt,0) > 0                 as auditado,
           coalesce(ea.aplica_bono_meta, true)    as aplica_bono_meta,
           coalesce(ea.aplica_comision,  true)    as aplica_comision,
           coalesce(ea.max_limp,0)                as max_limp,
           coalesce(ea.max_limp_prof,0)           as max_limp_prof,
           coalesce(ea.sancion_total,0)           as sancion_total,
           coalesce(ea.bonificacion_total,0)      as bonificacion_total,
           coalesce(ea.comentarios,'')            as comentarios,
           coalesce(ec.check_total_seen,0)        as check_total_seen,
           coalesce(ec.check_count,0)             as check_count,
           coalesce(ec.checks_acum,'{}'::jsonb)   as checks_acum,
           coalesce(sd.detalle,'[]'::jsonb)       as sanciones_detalle,
           coalesce(bd.detalle,'[]'::jsonb)       as bonificaciones_detalle,
           ( pr.id_personal in (select id_personal from pres_wh)
          or pr.id_personal in (select id_personal from pres_me_caja)
          or pr.id_personal in (select id_personal from pres_me_venta) ) as presente,
           (pr.rol = 'ENVASADOR')                 as envasador_puro
    from per pr
    left join ventas_tot vt on vt.id_personal = pr.id_personal
    left join env_tot    et on et.id_personal = pr.id_personal
    left join meta_pers  mp on mp.id_personal = pr.id_personal
    left join aud_pers   ap on ap.id_personal = pr.id_personal
    left join zona_ppal  zp on zp.id_personal = pr.id_personal
    left join ev_agg     ea on ea.id_personal = pr.id_personal
    left join ev_checks  ec on ec.id_personal = pr.id_personal
    left join ev_san_det sd on sd.id_personal = pr.id_personal
    left join ev_bon_det bd on bd.id_personal = pr.id_personal
  ),
  calc as (
    select b.*,
      -- checkTotal con default 9 (igual que el GAS: `|| 9`)
      (case when b.check_total_seen > 0 then b.check_total_seen else 9 end) as check_total,
      -- bonoMeta bruto (solo CAJERO/VENDEDOR con meta>0 y aplicaBonoMeta)
      case
        when b.aplica_bono_meta and b.rol in ('CAJERO','VENDEDOR') and b.meta_venta > 0 then
          case
            when b.ventas_reales >= b.meta_venta * 2 then v_bono_doble
            when b.ventas_reales >= b.meta_venta     then v_bono_base
            else 0 end
        else 0 end as bono_meta_bruto,
      case when b.rol in ('ENVASADOR','ALMACENERO')
           then round(b.envasados * v_tarifa_env, 2) else 0 end as pago_env_bruto
    from base b
  ),
  kpi as (
    select c.*,
      -- controlPct = checkCount/checkTotal*100
      (case when c.check_total > 0 then (c.check_count::numeric / c.check_total) * 100 else 0 end) as control_pct,
      -- ventasPct/auditPct (min 100). ENVASADOR usa metaEnvasador para ventasPct en el GAS, pero ese
      -- ventasPct NO afecta dinero ni el panel; el score de envasador pondera ventas igual. Para POS
      -- ventasPct=ventas/metaVenta. Para roles WH ventasPct=0 (no aplica). Réplica honesta: ver NOTA P.
      (case when c.rol in ('CAJERO','VENDEDOR') and c.meta_venta > 0
            then least(100, (c.ventas_reales / c.meta_venta) * 100) else 0 end) as ventas_pct,
      (case when c.meta_aud > 0
            then least(100, (c.auditorias_hechas / c.meta_aud) * 100) else 0 end) as audit_pct
    from calc c
  ),
  fin as (
    select k.*,
      -- DINERO efectivo (idéntico a 93)
      (case when k.presente and not k.envasador_puro then k.monto_base else 0 end) as monto_base_out,
      (case when k.presente and k.auditado and not k.envasador_puro then k.bono_meta_bruto else 0 end) as bono_meta_out,
      (case when k.presente then k.pago_env_bruto else 0 end) as pago_env_out,
      -- scoreFinal (round 1 dec)
      round( ( k.ventas_pct * v_peso_ventas
             + k.audit_pct  * v_peso_audit
             + (( k.max_limp + k.max_limp_prof) / 2.0) * v_peso_limp
             + (case when k.check_total > 0 then (k.check_count::numeric / k.check_total)*100 else 0 end) * v_peso_control
             )::numeric, 1) as score_final,
      -- metaPct (solo POS con aplicaBonoMeta y meta>0): round(real/meta*1000)/10
      (case when k.aplica_bono_meta and k.rol in ('CAJERO','VENDEDOR') and k.meta_venta > 0
            then round(k.ventas_reales / k.meta_venta * 1000) / 10.0
            else 0 end) as meta_pct
    from kpi k
  )
  select jsonb_build_object(
    'ok', true,
    'fecha', to_char(p_fecha,'YYYY-MM-DD'),
    'data', coalesce((
      select jsonb_agg(jsonb_build_object(
        -- ── PREEXISTENTES (93) — NO TOCAR nombre/tipo/semántica ──
        'idPersonal',     f.id_personal,
        'nombre',         btrim(f.nombre || ' ' || f.apellido),
        'rol',            f.rol,
        'appOrigen',      f.app_origen,
        'presente',       f.presente,
        'auditado',       f.auditado,
        'aplicaBonoMeta', f.aplica_bono_meta,
        'ventasReales',   round(f.ventas_reales,2),
        'envasados',      f.envasados,
        'metaVenta',      f.meta_venta,
        'zonaPrincipal',  f.zona_principal,
        'montoBase',      round(f.monto_base_out,2),
        'pagoEnvasado',   round(f.pago_env_out,2),
        'bonoMeta',       f.bono_meta_out,
        'tarifaEnvasado', v_tarifa_env,
        -- ── NUEVOS (paridad getResumenDia) ──
        'evaluacionesCount', f.eval_count,
        'aplicaComision',    f.aplica_comision,
        'kpis', jsonb_build_object(
          'ventasReales',     round(f.ventas_reales,2),
          'envasados',        f.envasados,
          'metaVenta',        f.meta_venta,
          'zonaPrincipal',    f.zona_principal,
          'ventasPct',        round(f.ventas_pct,1),
          'auditPct',         round(f.audit_pct,1),
          'auditoriasHechas', f.auditorias_hechas,
          'metaAuditorias',   f.meta_aud
        ),
        'manual', jsonb_build_object(
          'limpiezaPct',     f.max_limp,
          'limpiezaProfPct', f.max_limp_prof,
          'checksAcum',      f.checks_acum,
          'checkCount',      f.check_count,
          'checkTotal',      f.check_total,
          'controlPct',      round(f.control_pct,1),
          'comentarios',     f.comentarios
        ),
        'scoreFinal',    f.score_final,
        'bonusPctScore', 0,
        'bonusScore',    0,
        'metaPct',       f.meta_pct,
        'sancion',                f.sancion_total,
        'sancionesDetalle',       f.sanciones_detalle,
        'bonificacion',           f.bonificacion_total,
        'bonificacionesDetalle',  f.bonificaciones_detalle,
        'tarifaDiaria',     round(f.monto_base,2),
        'unidadesEnvasadas', f.envasados,
        -- totalDia = max(0, round(base + 0 + meta + envasado + bonif - sancion, 2))
        'totalDia', greatest(0, round(
                       f.monto_base_out + 0 + f.bono_meta_out + f.pago_env_out
                       + f.bonificacion_total - f.sancion_total, 2))
      ) order by f.id_personal)
      from fin f), '[]'::jsonb)
  ) into v_out;

  return v_out;
end;
$function$;

-- ───────────── me.radio_ventas() ─────────────
CREATE OR REPLACE FUNCTION me.radio_ventas()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'me', 'public'
AS $function$
-- [1065] perf: ventas de hoy / 7 / 30 días por rango sargable (ix_me_ventas_fecha).
declare
  v_hoy   date := (now() at time zone 'America/Lima')::date;
  v_prod  jsonb;
  v_skus  jsonb;
  v_rango text;
  v_fb    boolean;
begin
  -- SKUs de la tienda: vendidos en 30d; fallback "alguna vez" si 30d vacío.
  select coalesce(jsonb_agg(sku), '[]'::jsonb) into v_skus
  from (
    select distinct d.sku
    from me.ventas v
    join me.ventas_detalle d on d.id_venta = v.id_venta
    where v.fecha is not null
      and coalesce(v.estado_envio,'COMPLETADO') not in ('ANULADO','HUERFANA_LIMPIADA')
      and d.sku is not null and btrim(d.sku) <> '' and coalesce(d.cantidad,0) > 0
      and v.fecha >= ((v_hoy - 29)::timestamp at time zone 'America/Lima')
  ) x;
  if v_skus = '[]'::jsonb then
    select coalesce(jsonb_agg(sku), '[]'::jsonb) into v_skus
    from (
      select distinct d.sku
      from me.ventas v
      join me.ventas_detalle d on d.id_venta = v.id_venta
      where v.fecha is not null
        and coalesce(v.estado_envio,'COMPLETADO') not in ('ANULADO','HUERFANA_LIMPIADA')
        and d.sku is not null and btrim(d.sku) <> '' and coalesce(d.cantidad,0) > 0
    ) x;
    v_rango := 'alguna_vez';
  else
    v_rango := '30d';
  end if;

  -- ¿Hay ventas HOY? Si no, el top cae a 7d (es_fallback_7d=true).
  select not exists (
    select 1
    from me.ventas v
    join me.ventas_detalle d on d.id_venta = v.id_venta
    where v.fecha is not null
      and coalesce(v.estado_envio,'COMPLETADO') not in ('ANULADO','HUERFANA_LIMPIADA')
      and d.sku is not null and btrim(d.sku) <> '' and coalesce(d.cantidad,0) > 0
      and v.fecha >= ((v_hoy)::timestamp at time zone 'America/Lima') and v.fecha < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
  ) into v_fb;

  -- Top 20 productos por cantidad vendida (hoy, o últimos 7 días si hoy vacío).
  select coalesce(jsonb_agg(to_jsonb(t) order by t.vendidos desc), '[]'::jsonb) into v_prod
  from (
    select d.sku,
           max(d.nombre)        as nombre,
           sum(d.cantidad)::float8 as vendidos
    from me.ventas v
    join me.ventas_detalle d on d.id_venta = v.id_venta
    where v.fecha is not null
      and coalesce(v.estado_envio,'COMPLETADO') not in ('ANULADO','HUERFANA_LIMPIADA')
      and d.sku is not null and btrim(d.sku) <> '' and coalesce(d.cantidad,0) > 0
      and upper(coalesce(v.forma_pago,'')) <> 'ANULADO_CONVERSION'  -- [1046] no duplicar unidades NV+CPE
      and v.fecha >= ((case when v_fb then v_hoy - 6 else v_hoy end)::timestamp at time zone 'America/Lima')
      and v.fecha < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
    group by d.sku
    order by vendidos desc
    limit 20
  ) t;

  return jsonb_build_object(
    'status',            'ok',
    'fecha',             to_char(v_hoy,'YYYY-MM-DD'),
    'es_fallback_7d',    v_fb,
    'productos',         v_prod,
    'skus_de_la_tienda', v_skus,
    'rango_filtro',      v_rango
  );
end;
$function$;

-- ───────────── mos.finanzas_dia_sku_tramos(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.finanzas_dia_sku_tramos(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1065] perf: ventas del día por rango sargable (x2).
declare
  v_fecha text := nullif(btrim(coalesce(p->>'fecha','')),'');
  v_sku   text := upper(btrim(coalesce(p->>'skuBase','')));
  v_d     date;
  v_tramos jsonb;
  v_base  numeric := 0;
  v_costo numeric := 0;
  v_margen numeric;
  v_out   jsonb;
  v_recon int := 0;
begin
  if not mos._claim_ok() then return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA'); end if;
  if v_sku = '' then return jsonb_build_object('ok',false,'error','Requiere skuBase'); end if;
  v_d := coalesce(v_fecha::date, (now() at time zone 'America/Lima')::date);

  select t.tramos into v_tramos from mos.precio_tramos t where upper(btrim(t.sku_base)) = v_sku;
  v_margen := coalesce((select nullif(btrim(valor),'')::numeric from mos.config where clave='finMargenDefault' limit 1), 15);

  select coalesce(pr.precio_venta,0), coalesce(pr.precio_costo,0) into v_base, v_costo
    from mos.productos pr
   where upper(btrim(coalesce(pr.sku_base,''))) = v_sku
     and coalesce(nullif(pr.factor_conversion,0),1) = 1
   order by pr.codigo_barra limit 1;

  with vcobr as (
    select v.id_venta from me.ventas v
     where v.fecha >= ((v_d)::timestamp at time zone 'America/Lima') and v.fecha < (((v_d) + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
       and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO')
  ),
  lin as (
    select coalesce(d.cantidad,0)::numeric as cant,
           coalesce(d.subtotal, d.precio*d.cantidad, 0)::numeric as ingreso,
           nullif(btrim(coalesce(d.segmento_id,'')),'')     as seg_id,
           nullif(btrim(coalesce(d.segmento_nombre,'')),'') as seg_nom,
           d.segmento_pct                                    as seg_pct,
           (d.segmento_id is not null)                       as grabado
      from me.ventas_detalle d
      join vcobr v on v.id_venta = d.id_venta
     where exists (
       select 1 from mos.productos pr
        where upper(btrim(coalesce(pr.sku_base,''))) = v_sku
          and (upper(btrim(coalesce(pr.codigo_barra,''))) = upper(btrim(coalesce(d.cod_barras,'')))
            or upper(btrim(coalesce(pr.codigo_barra,''))) = upper(btrim(coalesce(d.sku,'')))
            or upper(btrim(coalesce(pr.id_producto,'')))  = upper(btrim(coalesce(d.sku,''))))
          and coalesce(nullif(pr.factor_conversion,0),1) = 1)
  ),
  clas as (
    -- [821] manda lo GRABADO. Solo si la venta es anterior al cambio se reconstruye con los
    -- tramos vigentes, y se cuenta aparte para poder avisarlo.
    select l.cant, l.ingreso, l.grabado,
           case when l.grabado then l.seg_id
                else (select s.value->>'id' from jsonb_array_elements(coalesce(v_tramos,'[]'::jsonb)) s
                       where (case when coalesce((s.value->>'minIncl')::boolean,true)
                                   then l.cant*1000 >= coalesce((s.value->>'min')::numeric,0)
                                   else l.cant*1000 >  coalesce((s.value->>'min')::numeric,0) end)
                         and (case when coalesce((s.value->>'maxIncl')::boolean,true)
                                   then l.cant*1000 <= coalesce((s.value->>'max')::numeric,1e12)
                                   else l.cant*1000 <  coalesce((s.value->>'max')::numeric,1e12) end)
                       limit 1) end as seg_id,
           case when l.grabado then l.seg_nom
                else (select coalesce(nullif(btrim(s.value->>'nombre'),''),
                             coalesce(s.value->>'min','0')||'–'||coalesce(s.value->>'max','∞')||' g')
                        from jsonb_array_elements(coalesce(v_tramos,'[]'::jsonb)) s
                       where (case when coalesce((s.value->>'minIncl')::boolean,true)
                                   then l.cant*1000 >= coalesce((s.value->>'min')::numeric,0)
                                   else l.cant*1000 >  coalesce((s.value->>'min')::numeric,0) end)
                         and (case when coalesce((s.value->>'maxIncl')::boolean,true)
                                   then l.cant*1000 <= coalesce((s.value->>'max')::numeric,1e12)
                                   else l.cant*1000 <  coalesce((s.value->>'max')::numeric,1e12) end)
                       limit 1) end as seg_nom,
           case when l.grabado then l.seg_pct
                else (select (s.value->>'ajustePct')::numeric from jsonb_array_elements(coalesce(v_tramos,'[]'::jsonb)) s
                       where (case when coalesce((s.value->>'minIncl')::boolean,true)
                                   then l.cant*1000 >= coalesce((s.value->>'min')::numeric,0)
                                   else l.cant*1000 >  coalesce((s.value->>'min')::numeric,0) end)
                         and (case when coalesce((s.value->>'maxIncl')::boolean,true)
                                   then l.cant*1000 <= coalesce((s.value->>'max')::numeric,1e12)
                                   else l.cant*1000 <  coalesce((s.value->>'max')::numeric,1e12) end)
                       limit 1) end as seg_pct
      from lin l
  ),
  grp as (
    select coalesce(c.seg_id,'__base__') as id,
           coalesce(c.seg_nom,'Sin tramo · precio base') as etiqueta,
           coalesce(c.seg_pct,0)   as ajuste,
           (c.seg_id is null)      as es_base,
           bool_and(c.grabado)     as todo_grabado,
           count(*)                as lineas,
           sum(c.cant)             as cantidad,
           mos._r2(sum(c.ingreso)) as ingreso
      from clas c group by 1,2,3,4
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', g.id, 'etiqueta', g.etiqueta, 'ajustePct', g.ajuste, 'esBase', g.es_base,
           'grabado', g.todo_grabado,
           'lineas', g.lineas, 'cantidad', g.cantidad, 'ingreso', g.ingreso,
           'precioKg', case when g.cantidad > 0 then mos._r2(g.ingreso/g.cantidad) else 0 end,
           'precioEsperado', mos._r2(v_base * (1 + g.ajuste/100)),
           'costo', case when v_costo > 0 then mos._r2(g.cantidad * v_costo)
                         else mos._r2(g.ingreso * (1 - v_margen/100)) end,
           'esEstimado', (v_costo <= 0),
           'margenPct', case when v_costo > 0 and g.ingreso > 0
                             then round(((g.ingreso - g.cantidad*v_costo)/g.ingreso)*1000)/10.0 else null end
         ) order by g.es_base, g.ajuste desc), '[]'::jsonb)
    into v_out from grp g;

  select count(*)::int into v_recon
    from me.ventas_detalle d
    join me.ventas v on v.id_venta = d.id_venta
   where v.fecha >= ((v_d)::timestamp at time zone 'America/Lima') and v.fecha < (((v_d) + 1)::timestamp at time zone 'America/Lima')
     and d.segmento_id is null
     and exists (select 1 from mos.productos pr
                  where upper(btrim(coalesce(pr.sku_base,''))) = v_sku
                    and coalesce(nullif(pr.factor_conversion,0),1) = 1
                    and (upper(btrim(coalesce(pr.codigo_barra,''))) = upper(btrim(coalesce(d.cod_barras,'')))
                      or upper(btrim(coalesce(pr.id_producto,''))) = upper(btrim(coalesce(d.sku,'')))));

  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'skuBase', v_sku,
    'tieneTramos', (v_tramos is not null and jsonb_typeof(v_tramos)='array' and jsonb_array_length(v_tramos) > 0)
                   or jsonb_array_length(coalesce(v_out,'[]'::jsonb)) > 1,
    'precioBase', v_base, 'costoUnit', v_costo, 'margenDefault', v_margen,
    'reconstruidas', v_recon,
    'tramos', coalesce(v_out,'[]'::jsonb)));
end;
$function$;

-- ───────────── mos.cabina_heat_dias(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.cabina_heat_dias(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1065] perf: semana por rango sargable.
declare
  v_off int := coalesce(nullif(p->>'offset','')::int, 0);
  v_hoy date := (now() at time zone 'America/Lima')::date;
  v_lun date := (v_hoy - (extract(isodow from v_hoy)::int - 1)) + (v_off * 7);
  v_dom date := v_lun + 6;
  v_fin date := least(v_dom, v_hoy);
  v_max numeric; v_dias jsonb;
begin
  create temporary table _hb on commit drop as
    select (v.fecha at time zone 'America/Lima')::date dia,
           v.zona_id zona,
           extract(hour from (v.fecha at time zone 'America/Lima'))::int hr,
           count(*) tk, round(sum(v.total)) vt
      from me.ventas v
     where v.fecha >= ((v_lun)::timestamp at time zone 'America/Lima') and v.fecha < (((v_fin) + 1)::timestamp at time zone 'America/Lima')
       and coalesce(v.zona_id,'') in ('ZONA-01','ZONA-02')
       and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
       and extract(hour from (v.fecha at time zone 'America/Lima')) between 7 and 19
     group by 1,2,3;

  select coalesce(max(vt),1) into v_max from _hb;

  select jsonb_agg(jsonb_build_object(
           'fecha', to_char(gs.d,'YYYY-MM-DD'),
           'dow', trim(to_char(gs.d,'Dy')),
           'futuro', gs.d > v_hoy,
           'total', coalesce((select round(sum(vt)) from _hb where dia = gs.d::date), 0),
           'tickets', coalesce((select sum(tk) from _hb where dia = gs.d::date), 0),
           'heat', coalesce((
              select jsonb_agg(jsonb_build_object('zona', zona,
                       'horas', (select jsonb_agg(jsonb_build_object('h', hr, 'tk', tk, 'venta', vt) order by hr)
                                   from _hb b2 where b2.dia = gs.d::date and b2.zona = z.zona)) order by zona)
                from (select distinct zona from _hb where dia = gs.d::date) z
           ), '[]'::jsonb)
         ) order by gs.d) into v_dias
    from generate_series(v_lun, v_dom, interval '1 day') gs(d);

  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'semana', jsonb_build_object('inicio', to_char(v_lun,'YYYY-MM-DD'), 'fin', to_char(v_dom,'YYYY-MM-DD'),
       'label', to_char(v_lun,'DD') || ' – ' || to_char(v_dom,'DD Mon')),
    'maxVenta', v_max, 'dias', coalesce(v_dias, '[]'::jsonb) ));
end $function$;

-- ───────────── mos.cabina_dia_zonas(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.cabina_dia_zonas(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1065] perf: día por rango sargable.
declare
  v_fecha date;
  v_cobro jsonb; v_comis jsonb; v_metas jsonb; v_out jsonb;
begin
  begin v_fecha := (p->>'fecha')::date; exception when others then return jsonb_build_object('ok',false,'error','fecha inválida'); end;

  -- venta + tickets + cobro (efectivo/virtual/credito/planilla, con MIXTO parseado) por zona
  with v as (
    select coalesce(nullif(zona_id,''),'∅') zona, total, upper(coalesce(forma_pago,'')) fp, forma_pago fpraw
      from me.ventas
     where fecha >= ((v_fecha)::timestamp at time zone 'America/Lima') and fecha < (((v_fecha) + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(forma_pago,'')) not like 'ANULADO%'
  )
  select coalesce(jsonb_object_agg(zona, jsonb_build_object(
           'venta', round(venta,2), 'tickets', tk,
           'efectivo', round(ef,2), 'virtual', round(vir,2), 'credito', round(cred,2), 'planilla', round(pla,2)
         )),'{}'::jsonb) into v_cobro
    from ( select zona, sum(total) venta, count(*) tk,
                  sum(case when fp='EFECTIVO' then total when fp like 'MIXTO%' then coalesce(substring(fpraw from 'EFE:([0-9.]+)')::numeric,0) else 0 end) ef,
                  sum(case when fp='VIRTUAL' then total when fp like 'MIXTO%' then coalesce(substring(fpraw from 'VIR:([0-9.]+)')::numeric,0) else 0 end) vir,
                  sum(case when fp='CREDITO' then total else 0 end) cred,
                  sum(case when fp='PLANILLA' then total else 0 end) pla
             from v group by zona ) q;

  -- comisiones por zona (lista de vendedores con bono ese día)
  select coalesce(jsonb_object_agg(zona, arr),'{}'::jsonb) into v_comis
    from ( select coalesce(nullif(split_part(l.id_personal,'|',2),''), l.zona, '∅') zona,
                  jsonb_agg(jsonb_build_object(
                    'nombre', initcap(lower(coalesce(
                       (select btrim(pe.nombre||' '||coalesce(pe.apellido,'')) from mos.personal pe where pe.id_personal=l.id_personal),
                       nullif(btrim(split_part(split_part(l.id_personal,':',2),'|',1)),''), l.id_personal))),
                    'rol', l.rol, 'comision', round(coalesce(l.bono_meta,0),2), 'vendido', round(coalesce(l.venta_cobrada,0),2))
                    order by l.bono_meta desc) arr
             from mos.liquidaciones_dia l
            where l.fecha::date = v_fecha and coalesce(l.bono_meta,0) > 0
            group by 1 ) q;

  -- meta por zona ese día (versionada)
  select coalesce(jsonb_object_agg(id_zona, mos._meta_zona(id_zona, v_fecha)),'{}'::jsonb) into v_metas
    from mos.zonas where politica_json ? 'metaDiaria';

  -- ensamblar por zona (unión de zonas presentes en venta)
  select coalesce(jsonb_agg(jsonb_build_object(
           'zona', z,
           'meta', coalesce((v_metas->>z)::numeric,0),
           'venta', coalesce((v_cobro->z->>'venta')::numeric,0),
           'tickets', coalesce((v_cobro->z->>'tickets')::int,0),
           'efectivo', coalesce((v_cobro->z->>'efectivo')::numeric,0),
           'virtual', coalesce((v_cobro->z->>'virtual')::numeric,0),
           'credito', coalesce((v_cobro->z->>'credito')::numeric,0),
           'planilla', coalesce((v_cobro->z->>'planilla')::numeric,0),
           'comisionTotal', coalesce((select sum((e->>'comision')::numeric) from jsonb_array_elements(coalesce(v_comis->z,'[]'::jsonb)) e),0),
           'comisiones', coalesce(v_comis->z,'[]'::jsonb)
         ) order by coalesce((v_cobro->z->>'venta')::numeric,0) desc), '[]'::jsonb) into v_out
    from ( select jsonb_object_keys(v_cobro) z ) zs
   where z <> '∅';

  return jsonb_build_object('ok',true,'data', jsonb_build_object(
    'fecha', to_char(v_fecha,'YYYY-MM-DD'), 'porZona', coalesce(v_out,'[]'::jsonb) ));
end $function$;

-- ───────────── mos.finanzas_rango(text, text) ─────────────
CREATE OR REPLACE FUNCTION mos.finanzas_rango(p_desde text, p_hasta text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '30s'
AS $function$
-- [1065] perf: ventas, liquidaciones y gastos del rango por rango sargable.
declare
  v_margen numeric := 20;
  v_data   jsonb;
begin
  select valor::numeric into v_margen
  from mos.config
  where clave = 'finMargenDefault' and valor ~ '^[0-9]+(\.[0-9]+)?$';
  if v_margen is null or v_margen < 0 or v_margen >= 100 then v_margen := 20; end if;

  with dias as (
    select to_char(d, 'YYYY-MM-DD') as dia
    from generate_series(p_desde::date, p_hasta::date, interval '1 day') as d
  ),
  vcobr as (
    select to_char(v.fecha at time zone 'America/Lima', 'YYYY-MM-DD') as dia,
           v.id_venta, coalesce(v.total,0)::numeric as total,
           upper(coalesce(v.forma_pago,'')) as fp, v.forma_pago
    from me.ventas v
    where upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'              -- C2: prefijo
      and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO','PLANILLA')
      and v.fecha >= ((p_desde::date)::timestamp at time zone 'America/Lima') and v.fecha < (((p_hasta::date) + 1)::timestamp at time zone 'America/Lima')
  ),
  neto as (
    select dia, mos._r2(sum(
      ( case
          when fp='EFECTIVO' then total
          when fp='VIRTUAL'  then 0
          when fp like 'MIXTO%' then
            coalesce( (substring(upper(forma_pago) from 'EFE:([0-9.]+)'))::numeric,
                      round(total - coalesce((substring(upper(forma_pago) from 'VIR:([0-9.]+)'))::numeric,0), 2) )
          else 0 end )
      +
      ( case
          when fp='EFECTIVO' then 0
          when fp='VIRTUAL'  then total
          when fp like 'MIXTO%' then coalesce((substring(upper(forma_pago) from 'VIR:([0-9.]+)'))::numeric,0)
          else total end )
    )) as ventas_netas
    from vcobr group by dia
  ),
  det as (
    select v.dia, upper(trim(d.sku)) as nsku_l, upper(trim(coalesce(d.cod_barras,''))) as ncod_l,
           coalesce(d.cantidad,0)::numeric as cantidad, coalesce(d.precio,0)::numeric as precio
    from me.ventas_detalle d
    join vcobr v on v.id_venta = d.id_venta
  ),
  m_id as (
    select distinct on (upper(trim(id_producto))) upper(trim(id_producto)) k,
           upper(trim(sku_base)) nsku, coalesce(factor_conversion,1)::numeric factor
    from mos.productos where id_producto is not null and trim(id_producto)<>''
    order by upper(trim(id_producto)), id_producto desc
  ),
  m_cod as (
    select distinct on (upper(trim(codigo_barra))) upper(trim(codigo_barra)) k,
           upper(trim(sku_base)) nsku, coalesce(factor_conversion,1)::numeric factor
    from mos.productos where codigo_barra is not null and trim(codigo_barra)<>''
    order by upper(trim(codigo_barra)), id_producto desc
  ),
  m_sku as (
    select distinct on (upper(trim(sku_base))) upper(trim(sku_base)) k,
           upper(trim(sku_base)) nsku, coalesce(factor_conversion,1)::numeric factor
    from mos.productos where sku_base is not null and trim(sku_base)<>''
    order by upper(trim(sku_base)), id_producto asc
  ),
  canon as (
    select distinct on (upper(trim(sku_base))) upper(trim(sku_base)) nsku,
           coalesce(precio_costo,0)::numeric costo
    from mos.productos where sku_base is not null and trim(sku_base)<>''
    order by upper(trim(sku_base)), case when coalesce(factor_conversion,1)=1 then 0 else 1 end, id_producto
  ),
  det_res as (
    select dt.dia, dt.cantidad, dt.precio,
           coalesce(mi.factor, mc1.factor, mc2.factor, msk.factor, 1) as factor,
           coalesce(mi.nsku, mc1.nsku, mc2.nsku, msk.nsku) as nsku
    from det dt
    left join m_id  mi  on mi.k  = dt.nsku_l
    left join m_cod mc1 on mc1.k = dt.nsku_l
    left join m_cod mc2 on mc2.k = dt.ncod_l
    left join m_sku msk on msk.k = dt.nsku_l
  ),
  cogs as (
    select dr.dia, mos._r2(sum(
      case when coalesce(cn.costo,0) > 0
           then (dr.cantidad * dr.factor) * cn.costo
           else (dr.precio * dr.cantidad) * (1 - v_margen/100)
      end
    )) as costo_ventas
    from det_res dr
    left join canon cn on cn.nsku = dr.nsku
    group by dr.dia
  ),
  liq as (
    select to_char(l.fecha at time zone 'America/Lima','YYYY-MM-DD') as dia,
           lower(trim(l.nombre)) as k,
           upper(coalesce(l.estado,'PENDIENTE')) as estado,
           case when coalesce(l.total_dia,0)>0 then l.total_dia::numeric else coalesce(l.monto_base,0)::numeric end as monto,
           l.id_dia
    from mos.liquidaciones_dia l
    where l.presente = true and l.nombre is not null and trim(l.nombre)<>''
      and l.fecha >= ((p_desde::date)::timestamp at time zone 'America/Lima') and l.fecha < (((p_hasta::date) + 1)::timestamp at time zone 'America/Lima')
      and not exists (
        select 1 from mos.personal p
        where (
            ( (p.apellido is null or trim(p.apellido)='') and lower(trim(p.nombre)) = lower(trim(l.nombre)) )
            or ( p.apellido is not null and trim(p.apellido)<>'' and lower(trim(p.nombre)||' '||trim(p.apellido)) = lower(trim(l.nombre)) )
          )
          and ( upper(coalesce(p.app_origen,''))='MOS'
             or upper(coalesce(p.rol,'')) in ('MASTER','ADMINISTRADOR','ADMIN')
             or ( coalesce(p.rol,'')<>'' and upper(p.rol) not in ('ALMACENERO','ENVASADOR','OPERADOR','CAJERO','VENDEDOR') ) )
      )
  ),
  liq_dedup as (
    select dia, k, estado, monto, row_number() over (partition by dia, k order by id_dia) rn
    from liq
  ),
  personal as (
    select dia, mos._r2(sum(case when estado<>'VETADA' then monto else 0 end)) total_personal
    from liq_dedup where rn=1 group by dia
  ),
  gastos as (
    select to_char(g.fecha at time zone 'America/Lima','YYYY-MM-DD') as dia,
           mos._r2(sum(coalesce(g.monto,0)::numeric)) total_gastos_otros
    from mos.gastos g
    where g.fecha >= ((p_desde::date)::timestamp at time zone 'America/Lima') and g.fecha < (((p_hasta::date) + 1)::timestamp at time zone 'America/Lima')
    group by dia
  ),
  pl as (
    select d.dia,
           coalesce(n.ventas_netas,0) ventas_netas, coalesce(c.costo_ventas,0) costo_ventas,
           coalesce(pe.total_personal,0) personal, coalesce(ga.total_gastos_otros,0) gastos_otros
    from dias d
    left join neto n on n.dia=d.dia
    left join cogs c on c.dia=d.dia
    left join personal pe on pe.dia=d.dia
    left join gastos ga on ga.dia=d.dia
  ),
  pl2 as (
    select dia, ventas_netas, costo_ventas,
           mos._r2(ventas_netas - costo_ventas) utilidad_bruta,
           mos._r2(personal + gastos_otros) total_gastos
    from pl
  ),
  pl3 as (
    select dia, ventas_netas, costo_ventas, utilidad_bruta, total_gastos,
           mos._r2(utilidad_bruta - total_gastos) utilidad_neta,
           case when ventas_netas>0 then mos._r2(utilidad_bruta/ventas_netas*100) else 0 end margen_bruto_pct
    from pl2
  )
  select jsonb_build_object(
    'ok', true,
    'data', jsonb_build_object(
      'serie', coalesce((
        select jsonb_agg(jsonb_build_object(
          'fecha',dia,'utilidadNeta',utilidad_neta,'ventasNetas',ventas_netas,
          'costoVentas',costo_ventas,'totalGastos',total_gastos,
          'utilidadBruta',utilidad_bruta,'margenBrutoPct',margen_bruto_pct
        ) order by dia) from pl3), '[]'::jsonb),
      'totales', (
        select jsonb_build_object(
          'ventasNetas',sum(ventas_netas),'costoVentas',sum(costo_ventas),
          'utilidadBruta',sum(utilidad_bruta),'totalGastos',sum(total_gastos),'utilidadNeta',sum(utilidad_neta),
          'margenBrutoPct', case when sum(ventas_netas)>0 then mos._r2(sum(utilidad_bruta)/sum(ventas_netas)*100) else 0 end,
          'margenNetoPct',  case when sum(ventas_netas)>0 then mos._r2(sum(utilidad_neta)/sum(ventas_netas)*100) else 0 end
        ) from pl3),
      'desde', p_desde, 'hasta', p_hasta
    )
  ) into v_data;

  -- [FIX cero-GAS] mergear el latido de la sombra (_fresh/_heartbeat/_now/_ttl_min) → el frontend
  -- (_getFinanzasRangoDirecto exige _fresh===true) usa Supabase cuando el sync está fresco (<TTL), y solo
  -- cae a GAS si la sombra está vieja. Sin esto, _fresh venía undefined → finanzas caía a GAS SIEMPRE.
  return v_data || mos._frescura_sombra();
end;
$function$;

-- ───────────── mos.prov_stock_ubicaciones(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.prov_stock_ubicaciones(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1065] perf: guías y ventas del rango por rango sargable.
declare
  v_prov  text := nullif(btrim(coalesce(p->>'idProveedor','')), '');
  v_desde date := (date_trunc('week', (now() at time zone 'America/Lima'))::date) - 28;
  v_hasta date := (date_trunc('week', (now() at time zone 'America/Lima'))::date) - 1;
  v_tope  numeric := 8;
  v_out   jsonb;
begin
  if not mos._claim_ok() then return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA'); end if;
  if v_prov is null then return jsonb_build_object('ok',false,'error','Requiere idProveedor'); end if;

  with
  padres as (
    select distinct on (pp.id_pp)
           upper(btrim(pr.codigo_barra)) as padre_cb,
           upper(btrim(coalesce(nullif(pp.codigo_barra,''), pr.codigo_barra))) as cb_prov,  -- [616]
           coalesce(nullif(btrim(pr.sku_base),''), pr.id_producto) as padre_sku,
           pr.descripcion as padre_desc,
           upper(coalesce(nullif(btrim(pr.unidad),''),'NIU')) as padre_unidad
      from mos.proveedores_productos pp
      join mos.productos pr
        on upper(btrim(pr.codigo_barra)) = upper(btrim(pp.codigo_barra))
        or coalesce(nullif(btrim(pr.sku_base),''), pr.id_producto) = btrim(pp.sku_base)
     where pp.id_proveedor = v_prov
       and coalesce(pp.activa, true)
       and nullif(btrim(pr.codigo_barra),'') is not null
     order by pp.id_pp,
              (upper(btrim(pr.codigo_barra)) = upper(btrim(pp.codigo_barra))) desc,
              (pr.tipo_producto::text = 'CANONICO') desc,
              pr.codigo_barra
  ),
  familia as (
    select pa.padre_cb, pa.cb_prov, pa.padre_sku, pa.padre_desc, pa.padre_unidad,
           pa.padre_cb as cod, pa.padre_desc as nombre, 1::numeric as factor,
           true as es_padre, false as solo_demanda, 0 as orden
      from padres pa
    union all
    select pa.padre_cb, pa.cb_prov, pa.padre_sku, pa.padre_desc, pa.padre_unidad,
           upper(btrim(e.codigo_barra)), coalesce(nullif(btrim(e.descripcion),''), pa.padre_desc),
           1::numeric, false, false, 1
      from padres pa
      join mos.equivalencias e on btrim(e.sku_base) = pa.padre_sku
     where coalesce(e.activo,true) and nullif(btrim(e.codigo_barra),'') is not null
    union all
    select pa.padre_cb, pa.cb_prov, pa.padre_sku, pa.padre_desc, pa.padre_unidad,
           upper(btrim(d.codigo_barra)), d.descripcion,
           coalesce(nullif(d.factor_conversion_base,0), 1)::numeric, false, false, 2
      from padres pa
      join mos.productos d on btrim(d.codigo_producto_base) = pa.padre_sku
     where nullif(btrim(d.codigo_barra),'') is not null
       and d.tipo_producto::text is distinct from 'PRESENTACION'
       and upper(btrim(d.codigo_barra)) <> pa.padre_cb
    union all
    select pa.padre_cb, pa.cb_prov, pa.padre_sku, pa.padre_desc, pa.padre_unidad,
           upper(btrim(pz.codigo_barra)), pz.descripcion,
           coalesce(nullif(pz.factor_conversion,0), 1)::numeric, false, true, 3
      from padres pa
      join mos.productos pz on coalesce(nullif(btrim(pz.sku_base),''), pz.id_producto) = pa.padre_sku
     where pz.tipo_producto::text = 'PRESENTACION'
       and nullif(btrim(pz.codigo_barra),'') is not null
       and upper(btrim(pz.codigo_barra)) <> pa.padre_cb
  ),
  fam as (select distinct on (padre_cb, cod) * from familia order by padre_cb, cod, orden),
  dem_alm as (
    select cod, greatest(0, sum(x))/4.0 as x_sem from (
      select upper(btrim(gd.cod_producto)) cod,
             case when g.tipo = 'SALIDA_ZONA' then gd.cant_recibida else -gd.cant_recibida end as x
        from wh.guia_detalle gd
        join wh.guias g on g.id_guia = gd.id_guia
       where g.tipo in ('SALIDA_ZONA','INGRESO_DEVOLUCION_ZONA')
         and upper(coalesce(g.estado,'')) <> 'ANULADA'
         and g.fecha >= ((v_desde)::timestamp at time zone 'America/Lima') and g.fecha < (((v_hasta) + 1)::timestamp at time zone 'America/Lima')
    ) t group by cod
  ),
  dem_zona as (
    select upper(btrim(vd.cod_barras)) cod, upper(btrim(v.zona_id)) zona,
           sum(vd.cantidad)/4.0 as x_sem
      from me.ventas_detalle vd
      join me.ventas v on v.id_venta = vd.id_venta
     where nullif(btrim(v.zona_id),'') is not null
       and v.fecha >= ((v_desde)::timestamp at time zone 'America/Lima') and v.fecha < (((v_hasta) + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
     group by 1,2
  ),
  filas_alm as (
    select f.padre_cb, f.cb_prov, f.padre_unidad, 'ALMACEN'::text as ubi_id, 'ALMACEN'::text as ubi_tipo,
           f.cod, f.nombre, f.factor, f.es_padre, f.solo_demanda, f.orden,
           case when f.solo_demanda then 0 else coalesce(s.cantidad_disponible, 0) end::numeric as stock,
           coalesce(d.x_sem, 0)::numeric as dem_sem
      from fam f
      left join wh.stock s on upper(btrim(s.cod_producto)) = f.cod
      left join dem_alm d on d.cod = f.cod
     where coalesce(s.cantidad_disponible,0) <> 0 or coalesce(d.x_sem,0) > 0 or f.es_padre
  ),
  zonas_rel as (
    select distinct f.padre_cb, z.zona from fam f
      join (select upper(btrim(cod_barras)) cod, upper(btrim(zona_id)) zona from me.stock_zonas where cantidad <> 0
            union select cod, zona from dem_zona) z on z.cod = f.cod
     where z.zona not like '%MOCK%' and z.zona not like '%FALLBACK%' and z.zona not like '%TEST%'
  ),
  filas_zona as (
    select f.padre_cb, f.cb_prov, f.padre_unidad, zr.zona as ubi_id, 'ZONA'::text as ubi_tipo,
           f.cod, f.nombre, f.factor, f.es_padre, f.solo_demanda, f.orden,
           case when f.solo_demanda then 0 else coalesce(sz.cantidad, 0) end::numeric as stock,
           coalesce(dz.x_sem, 0)::numeric as dem_sem
      from fam f
      join zonas_rel zr on zr.padre_cb = f.padre_cb
      left join me.stock_zonas sz on upper(btrim(sz.cod_barras)) = f.cod and upper(btrim(sz.zona_id)) = zr.zona
      left join dem_zona dz on dz.cod = f.cod and dz.zona = zr.zona
     where coalesce(sz.cantidad,0) <> 0 or coalesce(dz.x_sem,0) > 0
  ),
  todas as (select * from filas_alm union all select * from filas_zona),
  lineas as (
    select t.*,
           round(t.stock * t.factor, 3) as stock_eq,
           round(t.dem_sem * t.factor, 3) as dem_eq,
           case when t.dem_sem > 0 then round(t.stock / t.dem_sem, 1) else null end as cubre_sem,
           greatest(0, round(t.dem_sem - t.stock, 3)) as falta_und,
           round(greatest(0, t.dem_sem - t.stock) * t.factor, 3) as falta_eq,
           (t.stock < 0 and t.dem_sem > 0 and abs(t.stock) > t.dem_sem * v_tope) as stock_corrupto
      from todas t
  ),
  ubis as (
    select padre_cb, max(cb_prov) as cb_prov, max(padre_unidad) as unidad, ubi_id, ubi_tipo,
           round(sum(stock_eq), 3) as total_eq,
           round(sum(dem_eq), 3)   as demanda_eq_sem,
           round(sum(falta_eq), 3) as falta_bruta_eq,
           round(greatest(0, max(case when es_padre then stock_eq else 0 end)), 3) as padre_disp_eq,
           count(*) filter (where stock <> 0 and not solo_demanda) as n_pres,
           count(*) filter (where stock < 0) as n_negativos,
           bool_or(stock_corrupto) as hay_corrupto,
           jsonb_agg(jsonb_build_object(
             'cod', cod, 'nombre', nombre, 'esPadre', es_padre, 'factor', factor,
             'soloDemanda', solo_demanda,
             'stock', stock, 'stockEq', stock_eq,
             'demandaSem', round(dem_sem, 2), 'cubreSem', cubre_sem,
             'faltaUnd', falta_und, 'faltaEq', falta_eq, 'stockCorrupto', stock_corrupto
           ) order by orden, nombre) as lineas
      from lineas group by 1,4,5
  ),
  ubis2 as (
    select u.*,
           case when u.demanda_eq_sem > 0 then round(u.total_eq / u.demanda_eq_sem, 1) else null end as cubre_sem,
           least(u.falta_bruta_eq, case when u.demanda_eq_sem > 0 then round(u.demanda_eq_sem * v_tope, 3)
                                        else u.falta_bruta_eq end) as falta_eq
      from ubis u
  ),
  ubis3 as (
    select u.*, least(u.falta_eq, u.padre_disp_eq) as falta_envasar_eq,
           greatest(0, round(u.falta_eq - u.padre_disp_eq, 3)) as falta_comprar_eq
      from ubis2 u
  ),
  por_producto as (
    select padre_cb, max(cb_prov) as cb_prov, max(unidad) as unidad,
           jsonb_agg(jsonb_build_object(
             'id', ubi_id, 'tipo', ubi_tipo,
             'totalEq', total_eq, 'demandaEqSem', demanda_eq_sem,
             'cubreSem', cubre_sem,
             'faltaEq', falta_eq, 'faltaBrutaEq', falta_bruta_eq,
             'faltaComprarEq', falta_comprar_eq, 'faltaEnvasarEq', falta_envasar_eq,
             'padreDispEq', padre_disp_eq,
             'nPresentaciones', n_pres, 'nNegativos', n_negativos,
             'hayCorrupto', hay_corrupto,
             'lineas', lineas
           ) order by (ubi_tipo <> 'ALMACEN'), ubi_id) as ubicaciones
      from ubis3 group by 1
  )
  select jsonb_build_object(
    'ok', true,
    'ventana', jsonb_build_object('desde', v_desde, 'hasta', v_hasta, 'semanas', 4),
    'data', jsonb_build_object('productos', coalesce(jsonb_agg(jsonb_build_object(
              'codigoBarra', padre_cb,        -- código CANÓNICO del catálogo (el bueno)
              'codigoProv',  cb_prov,         -- [616] el que tiene guardado el proveedor
              'unidad', unidad, 'ubicaciones', ubicaciones)), '[]'::jsonb))
  ) into v_out
  from por_producto;

  return coalesce(v_out, jsonb_build_object('ok',true,'data',jsonb_build_object('productos','[]'::jsonb)));
end;
$function$;

select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('mos','resumen_dia'),('me','radio_ventas'),('mos','finanzas_dia_sku_tramos'),('mos','cabina_heat_dias'),('mos','cabina_dia_zonas'),('mos','finanzas_rango'),('mos','prov_stock_ubicaciones'))
 order by 1;
