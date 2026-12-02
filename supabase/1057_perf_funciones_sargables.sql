-- 1057 · TANDA A (perf) · funciones con predicados sargables — MOS/ME (rzbzdeipbtqkzjqdchqk)
-- Generado desde pg_get_functiondef VIVO (2026-12-01 ~21:30 Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, proconfig y GRANTs (los ACL no se tocan).
-- Cambios (solo lectura/planificación, ningún cálculo de dinero cambia):
--   me.datos_turno         : subconsulta 'yape' por ticket -> coalesce(directo por ux_yapes_venta, enlazado por yape_ventas)
--                            auditorías del día y jornadas (actores) por rango [ini,fin) con guarda v_fecha_dia=''
--   me.meta_progreso_zona  : (v.fecha at time zone Lima)::date = d  -> rango
--   mos.resumen_todos_dia  : 10 predicados de día -> rango
--   mos.eco_status         : 3 predicados de hoy -> rango
--   mos.finanzas_dia       : 4 predicados de día -> rango; detalleTickets con desempate estable (fecha desc, id_venta) en el mismo minuto
--   mos.cabina_semanal     : 1 '= gs.d::date' + 2 'between v_lun and v_fin' -> rango
-- Equivalencia: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'   (exacta; Lima UTC-5 fijo desde 1994).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1057_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1057_rollback.sql (versiones vivas previas, verbatim)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── me.datos_turno(text) ─────────────
CREATE OR REPLACE FUNCTION me.datos_turno(p_id_caja text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1057] perf: 'yape' por ticket via ux_yapes_venta / yape_ventas (antes OR que barría todos los MATCHEADO); auditorías y jornadas del día por rango sargable.
declare
  v_tz constant text := 'America/Lima';
  v_caja      jsonb;
  v_zona      text;
  v_cajero    text;
  v_fecha_dia text;
  v_monto_ini numeric;

  -- totales
  v_t_efectivo numeric := 0;
  v_t_virtual  numeric := 0;
  v_ext_ing    numeric := 0;
  v_ext_egr    numeric := 0;
  v_ext_ing_v  numeric := 0;
  v_ext_egr_v  numeric := 0;
  v_monto_final_efe numeric := 0;
  v_virtual_final   numeric := 0;
  v_t_credito  numeric := 0;
  v_t_anul     numeric := 0;
  v_t_sincob   numeric := 0;
  -- [1055] ventas de esta caja cobradas por un extra 'Abono deuda' (regla de me.cerrar_caja)
  v_t_efectivo_bruto numeric := 0;
  v_cob_otra   numeric := 0;
  v_cob_otra_n integer := 0;
  v_cob_misma  numeric := 0;
  v_cob_abono_det jsonb := '[]'::jsonb;
  v_t_virtual_bruto numeric := 0;
  v_cob_otra_vir   numeric := 0;
  v_cob_otra_vir_n integer := 0;
  v_cob_misma_vir  numeric := 0;

  -- agregados jsonb
  v_tickets    jsonb := '[]'::jsonb;
  v_anulados   jsonb := '[]'::jsonb;
  v_sincobrar  jsonb := '[]'::jsonb;
  v_creditos   jsonb := '[]'::jsonb;
  v_cobrados   jsonb := '[]'::jsonb;
  v_extras     jsonb := '[]'::jsonb;
  v_corr       jsonb := '{}'::jsonb;
  v_vendedores jsonb := '[]'::jsonb;
  v_pmap       jsonb := '{}'::jsonb;
  v_p_total    numeric := 0;
  v_impresoras jsonb := '[]'::jsonb;
  v_auditorias jsonb := '{}'::jsonb;
  v_audit_lower jsonb := '{}'::jsonb;
  v_actores    jsonb := '[]'::jsonb;
  -- [1057] día de la caja como rango [ini, fin) en hora Lima; quedan null si la caja no tiene fecha_apertura
  v_dia_ini    timestamptz;
  v_dia_fin    timestamptz;

  -- meta / policy
  v_pol           jsonb;
  v_meta_diaria   numeric := 0;
  v_comision_pct  numeric := 0;
  v_meta_audit    numeric := 0;
  v_configurada   boolean := false;
  v_total_cobrado numeric := 0;
  v_meta_lograda  boolean := false;
  v_excedente     numeric := 0;
  v_comision_total numeric := 0;
  v_total_cob_pmap numeric := 0;
  v_comision_vend  jsonb := '[]'::jsonb;
  v_meta           jsonb;
begin
  if p_id_caja is null or btrim(p_id_caja) = '' then
    return jsonb_build_object('ok', false, 'error', 'idCaja requerido');
  end if;

  -- ── 1. CAJAS ───────────────────────────────────────────────
  select
    jsonb_build_object(
      'idCaja',       k.id_caja,
      'cajero',       coalesce(k.vendedor,''),
      'estacion',     coalesce(k.estacion,''),
      'zona',         coalesce(k.zona_id,''),
      'fechaApert',   case when k.fecha_apertura is not null
                           then to_char(k.fecha_apertura at time zone v_tz, 'DD/MM/YYYY HH24:MI') else '' end,
      'fechaDia',     case when k.fecha_apertura is not null
                           then to_char(k.fecha_apertura at time zone v_tz, 'YYYY-MM-DD') else '' end,
      'montoInicial', coalesce(k.monto_inicial,0),
      'estado',       coalesce(k.estado,''),
      'montoFinal',   coalesce(k.monto_final,0),
      'fechaCierre',  case when k.fecha_cierre is not null
                           then to_char(k.fecha_cierre at time zone v_tz, 'DD/MM/YYYY HH24:MI') else '' end
    ),
    coalesce(k.zona_id,''),
    coalesce(k.vendedor,''),
    case when k.fecha_apertura is not null
         then to_char(k.fecha_apertura at time zone v_tz, 'YYYY-MM-DD') else '' end,
    coalesce(k.monto_inicial,0)
  into v_caja, v_zona, v_cajero, v_fecha_dia, v_monto_ini
  from me.cajas k
  where k.id_caja = p_id_caja
  limit 1;

  if v_caja is null then
    return jsonb_build_object('ok', false, 'error', 'Caja no encontrada: ' || p_id_caja);
  end if;

  -- [1057] rango sargable del día (guarda: con v_fecha_dia = '' no se castea y los rangos quedan null => 0 filas, igual que antes)
  if v_fecha_dia <> '' then
    v_dia_ini := (v_fecha_dia::date)::timestamp at time zone v_tz;
    v_dia_fin := (v_fecha_dia::date + 1)::timestamp at time zone v_tz;
  end if;

  -- ── 2 + 2b. VENTAS_CABECERA + DETALLE (tickets con items) ──
  -- Mapeo GAS→columnas:
  --   1=Fecha→fecha 2=Vendedor 4=Cliente_Doc 5=Cliente_Nombre 6=Total
  --   7=Tipo_Doc 8=FormaPago→forma_pago(metodo) 9=Correlativo
  --   10=ID_Caja 12=Estado_Envio 14=Obs
  with tk as (
    select v.id_venta, v.fecha, v.vendedor, v.cliente_doc, v.cliente_nombre,
           v.total, v.tipo_doc, v.forma_pago, v.correlativo, v.estado_envio, v.obs,
           v.created_at
    from me.ventas v
    where v.id_caja = p_id_caja
  ),
  items as (
    select d.id_venta,
           jsonb_agg(
             jsonb_build_object(
               'sku',      coalesce(d.sku,''),
               'nombre',   coalesce(d.nombre,''),
               'cantidad', coalesce(d.cantidad,0),
               'precio',   coalesce(d.precio,0),
               'subtotal', coalesce(d.subtotal,0)
             ) order by d.linea
           ) as its
    from me.ventas_detalle d
    join tk on tk.id_venta = d.id_venta
    group by d.id_venta
  )
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'idVenta',     coalesce(tk.id_venta,''),
      'hora',        case when tk.fecha is not null then to_char(tk.fecha at time zone v_tz,'HH24:MI') else '' end,
      'vendedor',    coalesce(tk.vendedor,''),
      'clienteDoc',  coalesce(tk.cliente_doc,''),
      'clienteNom',  coalesce(tk.cliente_nombre,''),
      'total',       coalesce(tk.total,0),
      'tipoDoc',     coalesce(nullif(tk.tipo_doc,''),'NOTA_DE_VENTA'),
      'metodo',      coalesce(nullif(tk.forma_pago,''),'EFECTIVO'),
      'correlativo', coalesce(tk.correlativo,''),
      'estado',      coalesce(nullif(tk.estado_envio,''),'COMPLETADO'),
      'obs',         coalesce(tk.obs,''),
      -- [848] a qué turno se le asignó este crédito ('' = todavía sin dueño)
      -- [855] Yape que verifica este ticket ('' = todavía sin verificar)
      -- [1057] misma regla que [855] (MATCHEADO directo por id_venta o enlazado en yape_ventas), en 2 búsquedas
      -- por índice: ux_yapes_venta (único por id_venta) y yape_ventas_pkey (único por id_venta). Si existieran
      -- ambos, gana el directo (antes era indeterminado: limit 1 sin order by).
      'yape',        coalesce(
                       (select jsonb_build_object('pagador', coalesce(y.pagador,''), 'monto', y.monto,
                                  'hora', to_char(y.ts_notificacion at time zone v_tz,'HH24:MI'))
                          from mos.yapes_entrantes y
                         where y.id_venta = tk.id_venta and y.estado = 'MATCHEADO' limit 1),
                       (select jsonb_build_object('pagador', coalesce(y2.pagador,''), 'monto', y2.monto,
                                  'hora', to_char(y2.ts_notificacion at time zone v_tz,'HH24:MI'))
                          from mos.yape_ventas yv
                          join mos.yapes_entrantes y2 on y2.id = yv.id_yape
                         where yv.id_venta = tk.id_venta and y2.estado = 'MATCHEADO' limit 1)),
      'asignadoA',   coalesce((select cp.nombre_dia from mos.creditos_planilla cp
                                where cp.id_venta = tk.id_venta and cp.estado = 'ASIGNADO' limit 1),''),
      'items',       coalesce(items.its, '[]'::jsonb)
    )
    -- orden estable por created_at luego id (igual orden de aparición en la Hoja)
    order by tk.created_at nulls last, tk.id_venta
  ), '[]'::jsonb)
  into v_tickets
  from tk
  left join items on items.id_venta = tk.id_venta;

  -- ── 3. MOVIMIENTOS_EXTRA ───────────────────────────────────
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'tipo',     coalesce(nullif(e.tipo,''),'EGRESO'),
      'monto',    coalesce(e.monto,0),
      'concepto', coalesce(e.concepto,''),
      'obs',      coalesce(e.obs,''),
      'hora',     case when e.ts is not null then to_char(e.ts at time zone v_tz,'HH24:MI') else '' end
    ) order by e.ts nulls last, e.id_extra
  ), '[]'::jsonb)
  into v_extras
  from me.movimientos_extra e
  where e.id_caja = p_id_caja;

  -- ── 4. Clasificación de tickets ────────────────────────────
  select
    coalesce(jsonb_agg(t order by ord) filter (where t->>'metodo' like 'ANULADO%' /* [1046] incl. ANULADO_CONVERSION */), '[]'::jsonb),
    coalesce(jsonb_agg(t order by ord) filter (where t->>'metodo' = 'POR_COBRAR'), '[]'::jsonb),
    coalesce(jsonb_agg(t order by ord) filter (where t->>'metodo' = 'CREDITO'), '[]'::jsonb),
    coalesce(jsonb_agg(t order by ord) filter (where t->>'metodo' not like 'ANULADO%' /* [1046] */ and t->>'metodo' <> 'POR_COBRAR'), '[]'::jsonb)
  into v_anulados, v_sincobrar, v_creditos, v_cobrados
  from jsonb_array_elements(v_tickets) with ordinality as a(t, ord);

  -- ── 4b. Totales efectivo / virtual (solo cobrados, sin CREDITO) ──
  -- _parseMetodo:
  --   '' / POR_COBRAR / CREDITO / ANULADO -> {0,0}
  --   EFECTIVO -> {efe:total}
  --   VIRTUAL  -> {vir:total}
  --   MIXTO*   -> VIR:n / EFE:n (si falta EFE => round(total-vir,2))
  --   default  -> {vir:total}
  with cob as (
    select t->>'idVenta' as id_venta, t->>'metodo' as metodo, (t->>'total')::numeric as total
    from jsonb_array_elements(v_cobrados) t
    where t->>'metodo' not in ('CREDITO','PLANILLA')   -- [617] PLANILLA no entra al arqueo
  ),
  parsed as (
    select
      id_venta,
      case
        when upper(btrim(metodo)) = 'EFECTIVO' then total
        when upper(btrim(metodo)) = 'VIRTUAL'  then 0
        when upper(btrim(metodo)) like 'MIXTO%' then
          case
            when (regexp_match(metodo, 'EFE:([0-9.]+)', 'i')) is not null
              then ((regexp_match(metodo, 'EFE:([0-9.]+)', 'i'))[1])::numeric
            else round((total - coalesce(((regexp_match(metodo,'VIR:([0-9.]+)','i'))[1])::numeric, 0)) * 100) / 100
          end
        else 0  -- default rama -> efe 0
      end as efe,
      case
        when upper(btrim(metodo)) = 'EFECTIVO' then 0
        when upper(btrim(metodo)) = 'VIRTUAL'  then total
        when upper(btrim(metodo)) like 'MIXTO%' then
          coalesce(((regexp_match(metodo,'VIR:([0-9.]+)','i'))[1])::numeric, 0)
        else total  -- default rama -> vir total
      end as vir
    from cob
  ),
  -- [1055] misma regla que me.cerrar_caja / me.cerrar_caja_forzado: una venta cuyo id aparece en un
  -- extra 'Abono deuda' (obs 'ticket <id>') NO suma efectivo en esta caja; ese dinero entró por el
  -- INGRESO del abono en la caja donde se cobró. Si no, el Z la cuenta 2 veces.
  -- Misma regla para la parte virtual: el abono INGRESO_VIRTUAL ya la suma en la caja del cobro.
  -- cajaAbono = caja del primer abono (informativo, igual que 1054).
  ab as (
    select distinct on (a.id_venta) a.id_venta, a.id_caja
    from (
      select nullif(btrim(substring(m.obs from 'ticket ([^ ]+)')),'') as id_venta, m.id_caja, m.ts, m.id_extra
      from me.movimientos_extra m
      where m.concepto = 'Abono deuda' and coalesce(m.obs,'') <> ''
    ) a
    where a.id_venta is not null
    order by a.id_venta, a.ts nulls last, a.id_extra
  )
  select
    round(coalesce(sum(p.efe),0)*100)/100,
    round(coalesce(sum(p.efe) filter (where ab.id_venta is null),0)*100)/100,
    round(coalesce(sum(p.vir),0)*100)/100,
    round(coalesce(sum(p.vir) filter (where ab.id_venta is null),0)*100)/100,
    round(coalesce(sum(p.efe) filter (where ab.id_venta is not null and ab.id_caja is distinct from p_id_caja),0)*100)/100,
    count(*) filter (where ab.id_venta is not null and ab.id_caja is distinct from p_id_caja and p.efe <> 0),
    round(coalesce(sum(p.efe) filter (where ab.id_venta is not null and ab.id_caja = p_id_caja),0)*100)/100,
    round(coalesce(sum(p.vir) filter (where ab.id_venta is not null and ab.id_caja is distinct from p_id_caja),0)*100)/100,
    count(*) filter (where ab.id_venta is not null and ab.id_caja is distinct from p_id_caja and p.vir <> 0),
    round(coalesce(sum(p.vir) filter (where ab.id_venta is not null and ab.id_caja = p_id_caja),0)*100)/100,
    coalesce(jsonb_agg(jsonb_build_object(
        'idVenta',   p.id_venta,
        'efectivo',  p.efe,
        'virtual',   p.vir,
        'medio',     case when p.vir = 0 then 'EFE' when p.efe = 0 then 'VIR' else 'MIXTO' end,
        'cajaAbono', coalesce(ab.id_caja,''),
        'mismaCaja', coalesce(ab.id_caja = p_id_caja, false)
      ) order by p.id_venta) filter (where ab.id_venta is not null and (p.efe <> 0 or p.vir <> 0)), '[]'::jsonb)
  into v_t_efectivo_bruto, v_t_efectivo, v_t_virtual_bruto, v_t_virtual, v_cob_otra, v_cob_otra_n, v_cob_misma,
       v_cob_otra_vir, v_cob_otra_vir_n, v_cob_misma_vir, v_cob_abono_det
  from parsed p
  left join ab on ab.id_venta = p.id_venta;

  -- ── 4c. Totales de extras por tipo ─────────────────────────
  select
    coalesce(sum(monto) filter (where tipo='INGRESO'),0),
    coalesce(sum(monto) filter (where tipo='EGRESO'),0),
    coalesce(sum(monto) filter (where tipo='INGRESO_VIRTUAL'),0),
    coalesce(sum(monto) filter (where tipo='EGRESO_VIRTUAL'),0)
  into v_ext_ing, v_ext_egr, v_ext_ing_v, v_ext_egr_v
  from (
    select t->>'tipo' as tipo, (t->>'monto')::numeric as monto
    from jsonb_array_elements(v_extras) t
  ) x;

  v_monto_final_efe := round((v_monto_ini + v_t_efectivo + v_ext_ing - v_ext_egr)*100)/100;
  v_virtual_final   := round((v_t_virtual + v_ext_ing_v - v_ext_egr_v)*100)/100;

  select coalesce(sum((t->>'total')::numeric),0) into v_t_credito  from jsonb_array_elements(v_creditos) t;
  select coalesce(sum((t->>'total')::numeric),0) into v_t_anul     from jsonb_array_elements(v_anulados) t;
  select coalesce(sum((t->>'total')::numeric),0) into v_t_sincob   from jsonb_array_elements(v_sincobrar) t;

  -- ── 5. Correlativos por tipo (noAnul = metodo<>ANULADO) ────
  select coalesce(jsonb_object_agg(tipodoc, arr), '{}'::jsonb)
  into v_corr
  from (
    select t->>'tipoDoc' as tipodoc,
           jsonb_agg((t->>'correlativo') order by ord) as arr
    from jsonb_array_elements(v_tickets) with ordinality as a(t,ord)
    where t->>'metodo' not like 'ANULADO%' /* [1046] */
      and coalesce(t->>'tipoDoc','') <> ''
      and coalesce(t->>'correlativo','') <> ''
    group by t->>'tipoDoc'
  ) g;

  -- ── 6. pMap (desempeño, noAnul) + pTotal ───────────────────
  select
    coalesce(jsonb_object_agg(nombre, jsonb_build_object('tks', tks, 'total', total)), '{}'::jsonb),
    coalesce(sum(total),0)
  into v_pmap, v_p_total
  from (
    select coalesce(nullif(t->>'vendedor',''),'Sin nombre') as nombre,
           count(*) as tks,
           sum((t->>'total')::numeric) as total
    from jsonb_array_elements(v_tickets) t
    where t->>'metodo' not like 'ANULADO%' /* [1046] */
    group by 1
  ) p;

  -- vendedoresList: vendedores noAnul, distintos del cajero, en orden de aparición
  select coalesce(jsonb_agg(vend order by ord), '[]'::jsonb)
  into v_vendedores
  from (
    select vend, min(ord) as ord
    from (
      select t->>'vendedor' as vend, ord
      from jsonb_array_elements(v_tickets) with ordinality as a(t,ord)
      where t->>'metodo' not like 'ANULADO%' /* [1046] */
        and coalesce(t->>'vendedor','') <> ''
        and t->>'vendedor' <> v_cajero
    ) s
    group by vend
  ) u;

  -- ── 7. IMPRESORAS (TICKET, activas, con printNodeId) + estación nombre ──
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id',          coalesce(i.id_impresora,''),
      'nombre',      coalesce(i.nombre,''),
      'printNodeId', btrim(i.printnode_id),
      'zona',        coalesce(i.id_zona,''),
      'estacion',    coalesce(nullif(es.nombre,''), coalesce(i.id_estacion,''))
    ) order by i.id_impresora
  ), '[]'::jsonb)
  into v_impresoras
  from mos.impresoras i
  left join mos.estaciones es on es.id_estacion = i.id_estacion
  where (i.activo is true or lower(coalesce(i.activo::text,'')) in ('1','true'))
    and upper(coalesce(i.tipo,'')) = 'TICKET'
    and coalesce(btrim(i.printnode_id),'') <> '';

  -- ── 8. AUDITORÍAS del día filtradas por zona ───────────────
  if v_fecha_dia <> '' then
    select
      coalesce(jsonb_object_agg(vend, cnt), '{}'::jsonb),
      coalesce(jsonb_object_agg(lower(vend), cnt), '{}'::jsonb)
    into v_auditorias, v_audit_lower
    from (
      select btrim(a.vendedor) as vend, count(*) as cnt
      from me.auditorias a
      where a.fecha >= v_dia_ini and a.fecha < v_dia_fin
        and coalesce(btrim(a.vendedor),'') <> ''
        and (
          btrim(coalesce(v_zona,'')) = ''
          or coalesce(upper(btrim(a.zona_id)),'') = ''
          or upper(btrim(a.zona_id)) = upper(btrim(v_zona))
        )
      group by btrim(a.vendedor)
    ) z;
  end if;

  -- ── ACTORES DE LA ZONA ─────────────────────────────────────
  -- Union: keys(pMap) + cajero + keys(auditorias) + JORNADAS(dia/zona/appOrigen=ME)
  -- Dedup case-insensitive preservando capitalización (primera vista), sort asc.
  with src as (
    select jsonb_object_keys(v_pmap) as nombre
    union all
    select v_cajero
    union all
    select jsonb_object_keys(v_auditorias)
    union all
    select j.nombre
    from mos.jornadas j
    where v_fecha_dia <> ''
      and j.fecha >= v_dia_ini and j.fecha < v_dia_fin
      and (coalesce(upper(j.app_origen),'') = '' or upper(j.app_origen) = 'ME')
      and (
        btrim(coalesce(v_zona,'')) = ''
        or coalesce(upper(btrim(j.zona)),'') = ''
        or upper(btrim(j.zona)) = upper(btrim(v_zona))
      )
  ),
  cleaned as (
    select btrim(nombre) as nombre
    from src
    where coalesce(btrim(nombre),'') <> ''
  ),
  dedup as (
    select distinct on (lower(nombre)) nombre
    from cleaned
    order by lower(nombre)
  )
  select coalesce(jsonb_agg(nombre order by lower(nombre)), '[]'::jsonb)
  into v_actores
  from dedup;

  -- ── META DIARIA + COMISIÓN (politica_json por zona, sin fallback) ──
  if coalesce(btrim(v_zona),'') <> '' then
    select z.politica_json into v_pol from mos.zonas z where z.id_zona = v_zona limit 1;
    if v_pol is not null then
      if (v_pol->>'metaDiaria') is not null and (v_pol->>'metaDiaria')::numeric > 0 then
        v_meta_diaria := (v_pol->>'metaDiaria')::numeric;
      end if;
      if (v_pol->>'comisionExcedentePct') is not null and (v_pol->>'comisionExcedentePct')::numeric >= 0 then
        v_comision_pct := (v_pol->>'comisionExcedentePct')::numeric;
      end if;
      if (v_pol->>'metaAuditorias') is not null and (v_pol->>'metaAuditorias')::numeric > 0 then
        v_meta_audit := (v_pol->>'metaAuditorias')::numeric;
      end if;
      if v_meta_diaria > 0 then v_configurada := true; end if;
    end if;
  end if;

  -- [1055] meta/comisión siguen con efectivo y virtual BRUTOS (sin cambio de comportamiento de comisiones)
  v_total_cobrado  := round((v_t_efectivo_bruto + v_t_virtual_bruto)*100)/100;
  v_meta_lograda   := v_total_cobrado >= v_meta_diaria;
  v_excedente      := greatest(0, round((v_total_cobrado - v_meta_diaria)*100)/100);
  v_comision_total := round(v_excedente * v_comision_pct)/100;

  -- pMapCobrado (cobrados, sin CREDITO) → comisión por vendedor
  with cob as (
    select coalesce(nullif(t->>'vendedor',''),'Sin nombre') as nombre,
           (t->>'total')::numeric as total
    from jsonb_array_elements(v_cobrados) t
    where t->>'metodo' not in ('CREDITO','PLANILLA')   -- [617] PLANILLA no entra al arqueo
  ),
  agg as (
    select nombre, count(*) as tks, sum(total) as total
    from cob group by nombre
  ),
  tot as ( select coalesce(sum(total),0) as tt from agg )
  select coalesce(sum(agg.total),0) into v_total_cob_pmap from agg;

  with cob as (
    select coalesce(nullif(t->>'vendedor',''),'Sin nombre') as nombre,
           (t->>'total')::numeric as total
    from jsonb_array_elements(v_cobrados) t
    where t->>'metodo' not in ('CREDITO','PLANILLA')   -- [617] PLANILLA no entra al arqueo
  ),
  agg as (
    select nombre, sum(total) as total
    from cob group by nombre
  )
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'nombre',  nombre,
      'venta',   round(total*100)/100,
      'pct',     round(pctv*1000)/10,
      'comision', case when v_comision_total > 0 then round(v_comision_total * pctv * 100)/100 else 0 end
    ) order by total desc, nombre
  ), '[]'::jsonb)
  into v_comision_vend
  from (
    select nombre, total,
           case when v_total_cob_pmap > 0 then total / v_total_cob_pmap else 0 end as pctv
    from agg
  ) s;

  v_meta := jsonb_build_object(
    'configurada',  v_configurada,
    'metaDiaria',   v_meta_diaria,
    'comisionPct',  v_comision_pct,
    'totalCobrado', v_total_cobrado,
    'metaLograda',  v_meta_lograda,
    'excedente',    v_excedente,
    'faltante',     case when v_meta_lograda then 0 else round((v_meta_diaria - v_total_cobrado)*100)/100 end,
    'progresoPct',  case when v_meta_diaria > 0 then round(v_total_cobrado / v_meta_diaria * 1000)/10 else 0 end,
    'comisionTotal', v_comision_total,
    'comisionPorVendedor', v_comision_vend
  );

  -- ── Salida ─────────────────────────────────────────────────
  return jsonb_build_object(
    'ok', true,
    'data', jsonb_build_object(
      'caja',           v_caja,
      'tickets',        v_tickets,
      'anulados',       v_anulados,
      'sinCobrar',      v_sincobrar,
      'creditos',       v_creditos,
      'cobrados',       v_cobrados,
      'extras',         v_extras,
      -- [1055] ventas de esta caja cobradas por 'Abono deuda' (excluidas del efectivo del arqueo)
      'cobradosPorAbono', v_cob_abono_det,
      'corrPorTipo',    v_corr,
      'vendedores',     v_vendedores,
      'pMap',           v_pmap,
      'pTotal',         v_p_total,
      'impresoras',     v_impresoras,
      'auditorias',     v_auditorias,
      'auditoriasLower', v_audit_lower,
      'actoresZona',    v_actores,
      -- [855] cierre: cuánto de lo cobrado por VIRTUAL tiene su Yape verificado
      'yapes', (
        select jsonb_build_object(
          'verificados',      count(*) filter (where mos._venta_cubierta(v.id_venta)),
          'sinVerificar',     count(*) filter (where not mos._venta_cubierta(v.id_venta)),
          'montoVerificado',  coalesce(sum(v.total) filter (where mos._venta_cubierta(v.id_venta)),0),
          'montoSinVerificar',coalesce(sum(v.total) filter (where not mos._venta_cubierta(v.id_venta)),0),
          'ambiguos', (select count(*) from mos.yapes_entrantes ya
                        where ya.estado='AMBIGUO'
                          and ya.dia = (select max((v2.fecha at time zone v_tz)::date)
                                          from me.ventas v2 where v2.id_caja = p_id_caja)),
          'sinUsar',  (select count(*) from mos.yapes_entrantes yn
                        where yn.estado='NUEVO' and yn.monto is not null
                          and yn.dia = (select max((v3.fecha at time zone v_tz)::date)
                                          from me.ventas v3 where v3.id_caja = p_id_caja)))
          from me.ventas v
         where v.id_caja = p_id_caja
           and me._monto_virtual(v.forma_pago, v.total) is not null),
      'metaAudit',      v_meta_audit,
      'meta',           v_meta,
      'totales', jsonb_build_object(
        'efectivo',             v_t_efectivo,
        'virtual',              v_t_virtual,
        'credito',              v_t_credito,
        'anulados',             v_t_anul,
        'sinCobrar',            v_t_sincob,
        'extrasIngreso',        v_ext_ing,
        'extrasEgreso',         v_ext_egr,
        'extrasIngresoVirtual', v_ext_ing_v,
        'extrasEgresoVirtual',  v_ext_egr_v,
        'montoFinalEfe',        v_monto_final_efe,
        'virtualFinal',         v_virtual_final,
        'efectivoBruto',        v_t_efectivo_bruto,
        'cobradoOtraCaja',      v_cob_otra,
        'cobradoOtraCajaN',     v_cob_otra_n,
        'cobradoMismaCaja',     v_cob_misma,
        'virtualBruto',         v_t_virtual_bruto,
        'cobradoOtraCajaVir',   v_cob_otra_vir,
        'cobradoOtraCajaVirN',  v_cob_otra_vir_n,
        'cobradoMismaCajaVir',  v_cob_misma_vir
      )
    )
  );
end;
$function$;

-- ───────────── me.meta_progreso_zona(jsonb) ─────────────
CREATE OR REPLACE FUNCTION me.meta_progreso_zona(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1057] perf: día por rango sargable sobre me.ventas.fecha (misma semántica, Lima sin horario de verano).
declare
  v_zona  text := upper(btrim(coalesce(p->>'zona','')));
  v_dia   date := (now() at time zone 'America/Lima')::date;
  v_meta  numeric;
  v_total numeric := 0;
begin
  if v_zona = '' then
    return jsonb_build_object('ok', false, 'error', 'Requiere zona');
  end if;

  -- [729/730] meta de la política de la zona, vigencia por día, SIN default global.
  v_meta := mos._meta_zona(v_zona, v_dia);

  select coalesce(sum(v.total), 0) into v_total
    from me.ventas v
   where upper(coalesce(v.zona_id, '')) = v_zona
     and v.fecha >= (v_dia::timestamp at time zone 'America/Lima') and v.fecha < ((v_dia + 1)::timestamp at time zone 'America/Lima')
     and upper(coalesce(v.forma_pago, '')) not like 'ANULADO%' /* [1046] */ and upper(coalesce(v.forma_pago, '')) not in ('POR_COBRAR','CREDITO');

  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'zona',       v_zona,
    'dia',        to_char(v_dia, 'YYYY-MM-DD'),
    'tieneMeta',  coalesce(v_meta, 0) > 0,
    'metaDiaria', round(coalesce(v_meta, 0) * 100) / 100,
    'lleva',      round(v_total * 100) / 100,
    'faltan',     case when coalesce(v_meta,0) > 0 then greatest(0, round((v_meta - v_total)*100)/100) else 0 end,
    'pct',        case when coalesce(v_meta,0) > 0 then round(v_total / v_meta * 1000) / 10 else 0 end
  ));
exception when others then
  return jsonb_build_object('ok', false, 'error', 'EXCEPCION', 'detalle', SQLERRM);
end;
$function$;

-- ───────────── mos.resumen_todos_dia(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.resumen_todos_dia(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '30s'
AS $function$
-- [1057] perf: predicados de día por rango sargable (fecha >= inicio Lima and fecha < fin Lima), misma semántica.
declare
  v_fecha      date := coalesce(nullif(btrim(coalesce(p->>'fecha','')), '')::date, (now() at time zone 'America/Lima')::date);
  v_meta_cajero numeric := mos._cfg_num('evalMetaCajero', 2000);
  v_bono_base   numeric := mos._cfg_num('evalBonoMetaBase', 8);
  v_bono_doble  numeric := mos._cfg_num('evalBonoMetaDoble', 15);
  v_tarifa_env  numeric := mos._cfg_num('evalTarifaEnvasadoPorUnidad', 0.10);
  v_meta_aud_def numeric := mos._cfg_num('evalMetaAuditorias', 30);
  -- pesos del score (cfg/100, mismos defaults que _getEvalConfig / mos.resumen_dia 122)
  v_peso_ventas  numeric := mos._cfg_num('evalPesoVentas',  30) / 100.0;
  v_peso_audit   numeric := mos._cfg_num('evalPesoAudit',   20) / 100.0;
  v_peso_limp    numeric := mos._cfg_num('evalPesoLimp',    15) / 100.0;
  v_peso_control numeric := mos._cfg_num('evalPesoControl', 35) / 100.0;
  v_rd          jsonb;
  v_data        jsonb;
begin
  if not mos._claim_ok() then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;

  -- ── (1) Motor de dinero ya validado para TODO el personal real evaluable ─────────────────────────
  -- mos.resumen_dia re-evalúa su propio gate (inofensivo; ya pasamos el nuestro). Devuelve .data = array
  -- de objetos por persona real con presente/auditado/aplicaBonoMeta + dinero + KPIs.
  v_rd := mos.resumen_dia(v_fecha, null);
  if coalesce((v_rd->>'ok')::boolean, false) is not true then
    return v_rd;  -- propagar fallo (p.ej. gate)
  end if;

  with
  -- ── Maestro de personas (para evaluable / excluidos / matching) ─────────────────────────────────
  pm as (
    select p2.id_personal,
           coalesce(p2.nombre,'')   as nombre,
           coalesce(p2.apellido,'') as apellido,
           upper(coalesce(p2.rol,''))       as rol,
           coalesce(p2.app_origen,'')       as app_origen,
           coalesce(p2.monto_base,0)::numeric as monto_base,
           lower(btrim(coalesce(p2.nombre,'')))                                  as n1,
           lower(btrim(coalesce(p2.nombre,'') || ' ' || coalesce(p2.apellido,''))) as nfull,
           ( upper(coalesce(p2.app_origen,'')) <> 'MOS'
             and upper(coalesce(p2.rol,'')) not in ('MASTER','ADMINISTRADOR','ADMIN') ) as evaluable
    from mos.personal p2
    where p2.estado = true
  ),
  -- excluidos: NO-evaluables, clave full-name SOLO si tiene espacio (nombre+apellido). Réplica exacta.
  excluidos as (
    select distinct nfull as clave
    from pm
    where not evaluable
      and nfull <> ''
      and position(' ' in nfull) > 0
  ),
  -- genéricos ME por rol (plantilla de montoBase para virtuales). lower(nombre||' '||apellido) ~ 'generic'
  genericos as (
    select rol, monto_base
    from pm
    where lower(app_origen) = 'mosexpress'
      and (lower(mos.unaccent_simple(nombre || ' ' || apellido)) like '%generic%')
  ),
  -- ── Roles del día ME (réplica de rolesDelDia) ────────────────────────────────────────────────────
  -- 2a. Cajeros: cualquier caja abierta ese día. nombre tal cual (sin lower) como en el GAS (clave del map).
  caj as (
    select distinct btrim(coalesce(c.vendedor,'')) as nombre
    from me.cajas c
    where c.fecha_apertura >= (v_fecha::timestamp at time zone 'America/Lima') and c.fecha_apertura < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
      and btrim(coalesce(c.vendedor,'')) <> ''
  ),
  -- 2b. Vendedores: cualquier venta del día (el GAS NO filtra forma_pago para presencia/rol). Solo
  --     si el nombre no quedó ya como cajero.
  ven as (
    select distinct btrim(coalesce(v.vendedor,'')) as nombre
    from me.ventas v
    where v.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and v.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
      and btrim(coalesce(v.vendedor,'')) <> ''
  ),
  roles_dia as (
    select nombre, 'CAJERO'::text as rol from caj
    union
    select nombre, 'VENDEDOR'::text as rol from ven v2
    where not exists (select 1 from caj where caj.nombre = v2.nombre)
  ),
  -- ── Virtuales candidatos: nombre del día que NO es excluido y NO matchea persona evaluable ────────
  --    matching: existe evaluable con (nfull = nLow) OR (n1 = nLow). (preferencia mosExpress no cambia
  --    el resultado booleano "hay match"; solo importa para reasignar rol, que NO aplica a virtuales.)
  virt as (
    select rd.nombre,
           lower(btrim(rd.nombre)) as nlow,
           rd.rol
    from roles_dia rd
    where lower(btrim(rd.nombre)) not in (select clave from excluidos)
      and not exists (
        select 1 from pm
        where pm.evaluable
          and ( pm.nfull = lower(btrim(rd.nombre))
             or pm.n1    = lower(btrim(rd.nombre)) )
      )
  ),
  -- montoBase del virtual: genérico del rol detectado, si no el primero, si no 0. (réplica _genericoPorRol)
  virt_base as (
    select v3.nombre, v3.nlow, v3.rol,
           coalesce(
             (select g.monto_base from genericos g where upper(coalesce(g.rol,'')) = v3.rol limit 1),
             (select g.monto_base from genericos g limit 1),
             0
           )::numeric as monto_base
    from virt v3
  ),
  -- ── DINERO del virtual (réplica inline de getResumenDia para rol POS) ─────────────────────────────
  -- ventas cobradas del día, match contención bidireccional vs nlow; zona por zona_id de la venta.
  vventas as (
    select vb.nlow,
           -- [UNIF id · fix 500x 2026-07-18] zona de la VENTA primero (como el recompute 289 que puebla la
           -- mega tabla: usa v.zona_id). Antes `coalesce(c.zona_id, v.zona_id)` tomaba la zona de la CAJA,
           -- que en cajas mal configuradas (ej. zona_id 'SINZONA') difería de la mega → clave distinta →
           -- comisión NO aparecía. La caja queda solo como fallback si la venta no trae zona.
           coalesce(nullif(v.zona_id,''), nullif(c.zona_id,''), '') as zona,
           coalesce(v.total,0)::numeric as total
    from virt_base vb
    join me.ventas v
      on lower(btrim(coalesce(v.vendedor,''))) <> ''
     and ( lower(btrim(v.vendedor)) = vb.nlow
        or position(vb.nlow in lower(btrim(v.vendedor))) > 0
        or position(lower(btrim(v.vendedor)) in vb.nlow) > 0 )
    left join me.cajas c on c.id_caja = v.id_caja
    where v.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and v.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
      and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%' /* [1046] */ and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO')
  ),
  vventas_tot as (
    select nlow, round(sum(total),2) as ventas_reales from vventas group by nlow
  ),
  vventas_zona as (
    select nlow, zona, sum(total) as tot from vventas where zona <> '' group by nlow, zona
  ),
  -- [fix 500x 2026-07-18] zona principal = la de la MEGA TABLA (liquidaciones_dia) cuando existe fila ese
  -- día (es la fuente de verdad del dinero, seteada al crear la liquidación en ME). Solo si NO hay fila se
  -- deriva de ventas. Antes se derivaba SIEMPRE de ventas → cajas/ventas con zona_id espuria ('SINZONA')
  -- daban una zona distinta a la mega → la clave canónica no matcheaba → comisión NO aparecía.
  vzona_ppal as (
    select vb.nlow,
           coalesce(
             (select nullif(split_part(l.id_personal,'|',2),'')
                from mos.liquidaciones_dia l
               where l.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and l.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
                 and l.id_personal like 'MEX:%'
                 and mos._norm_nom(replace(split_part(l.id_personal,'|',1),'MEX:','')) = mos._norm_nom(vb.nombre)
               order by coalesce(l.total_dia,0) desc, l.id_personal
               limit 1),
             (select vzp.zona from vventas_zona vzp where vzp.nlow = vb.nlow order by vzp.tot desc, vzp.zona limit 1)
           ) as zona
    from virt_base vb
  ),
  vmeta as (
    select vb.nlow,
           coalesce(
             nullif( (select (z.politica_json->>'metaDiaria')::numeric
                        from mos.zonas z
                       where z.id_zona = zp.zona
                         and z.politica_json is not null
                         and (z.politica_json->>'metaDiaria') ~ '^-?[0-9]+(\.[0-9]+)?$'
                         and (z.politica_json->>'metaDiaria')::numeric > 0), 0),
             v_meta_cajero) as meta_venta
    from virt_base vb
    left join vzona_ppal zp on zp.nlow = vb.nlow
  ),
  -- ── EVALUACIONES activas del día del virtual (id 'MEX:'||nombre) — réplica EXACTA de 122 ────────────
  -- El virtual SÍ recibe evaluaciones (hay filas MEX:<nombre> en mos.evaluaciones). La ÚNICA diferencia
  -- con una persona real es que montoBase viene del genérico ME y no existe fila en mos.personal; TODO
  -- lo demás (evals/bono/sanción/score) es idéntico. Por eso replicamos ev_agg/ev_checks/detalles igual.
  -- 1) agregados escalares por virtual (MAX limpieza, OR aplica*, SUMA sanción/bonif, comentarios)
  vev_agg as (
    select 'MEX:'||vb.nombre as idp,
           count(*)::int                                    as cnt,
           coalesce(max(coalesce(e.limpieza_pct,0)),0)      as max_limp,
           coalesce(max(coalesce(e.limpieza_prof_pct,0)),0) as max_limp_prof,
           bool_and(coalesce(e.aplica_comision,  true))     as aplica_comision,
           bool_and(coalesce(e.aplica_bono_meta, true))     as aplica_bono_meta,
           round(coalesce(sum(case when coalesce(e.sancion,0)      > 0 then e.sancion      else 0 end),0),2) as sancion_total,
           round(coalesce(sum(case when coalesce(e.bonificacion,0) > 0 then e.bonificacion else 0 end),0),2) as bonificacion_total,
           string_agg(case when coalesce(btrim(e.comentario),'') <> ''
                           then '[' || coalesce(e.hora,'') || '] ' || e.comentario end,
                      E'\n' order by e.hora)                 as comentarios
    from virt_base vb
    join mos.evaluaciones e
      on mos._norm_nom(replace(split_part(e.id_personal,'|',1),'MEX:','')) = mos._norm_nom(vb.nombre)
     and coalesce(e.activo, true) = true
     and e.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and e.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
    group by vb.nombre
  ),
  -- 2) control_checks: desplegar llaves, OR acumulado, checkTotal=#distintas, checkCount=#true
  vev_checks_raw as (
    select 'MEX:'||vb.nombre as idp, kv.key as ckey,
           (kv.value = to_jsonb(true) or lower(kv.value::text) in ('true','"true"','1','"1"')) as cval
    from virt_base vb
    join mos.evaluaciones e
      on mos._norm_nom(replace(split_part(e.id_personal,'|',1),'MEX:','')) = mos._norm_nom(vb.nombre)
     and coalesce(e.activo, true) = true
     and e.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and e.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
     and jsonb_typeof(coalesce(e.control_checks,'{}'::jsonb)) = 'object'
    cross join lateral jsonb_each(coalesce(e.control_checks, '{}'::jsonb)) kv
  ),
  vev_checks_key as (
    select idp, ckey, bool_or(cval) as on_acum
    from vev_checks_raw group by idp, ckey
  ),
  vev_checks as (
    select idp,
           count(*)::int                                  as check_total_seen,
           count(*) filter (where on_acum)::int           as check_count,
           coalesce(jsonb_object_agg(ckey, true) filter (where on_acum), '{}'::jsonb) as checks_acum
    from vev_checks_key
    group by idp
  ),
  -- 3) detalles sanción / bonificación [{hora,monto,motivo}] (orden por hora, igual que el push del GAS)
  vev_san_det as (
    select 'MEX:'||vb.nombre as idp,
           coalesce(jsonb_agg(jsonb_build_object(
             'hora', coalesce(e.hora,''),
             'monto', e.sancion,
             'motivo', coalesce(e.sancion_motivo,'')
           ) order by e.hora), '[]'::jsonb) as detalle
    from virt_base vb
    join mos.evaluaciones e
      on mos._norm_nom(replace(split_part(e.id_personal,'|',1),'MEX:','')) = mos._norm_nom(vb.nombre)
     and coalesce(e.activo, true) = true
     and e.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and e.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
     and coalesce(e.sancion,0) > 0
    group by vb.nombre
  ),
  vev_bon_det as (
    select 'MEX:'||vb.nombre as idp,
           coalesce(jsonb_agg(jsonb_build_object(
             'hora', coalesce(e.hora,''),
             'monto', e.bonificacion,
             'motivo', coalesce(e.bonificacion_motivo,'')
           ) order by e.hora), '[]'::jsonb) as detalle
    from virt_base vb
    join mos.evaluaciones e
      on mos._norm_nom(replace(split_part(e.id_personal,'|',1),'MEX:','')) = mos._norm_nom(vb.nombre)
     and coalesce(e.activo, true) = true
     and e.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and e.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
     and coalesce(e.bonificacion,0) > 0
    group by vb.nombre
  ),
  -- ── AUDITORÍAS del día del virtual (réplica _calcularKpisAutoDia POS: me.auditorias) ────────────────
  -- nombre virtual es un solo token (sin apellido) ⇒ n1 = nlow. Match contención bidireccional vs vendedor.
  vaud as (
    select vb.nlow, count(*)::numeric as hechas
    from virt_base vb
    join me.auditorias a
      on lower(btrim(coalesce(a.vendedor,''))) <> ''
     and ( lower(btrim(a.vendedor)) = vb.nlow
        or position(vb.nlow in lower(btrim(a.vendedor))) > 0
        or position(lower(btrim(a.vendedor)) in vb.nlow) > 0 )
    where a.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and a.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
    group by vb.nlow
  ),
  virt_calc as (
    select vb.nombre, vb.nlow, vb.rol, vb.monto_base,
           coalesce(vt.ventas_reales,0)::numeric  as ventas_reales,
           coalesce(vm.meta_venta, v_meta_cajero) as meta_venta,
           coalesce(zp.zona,'')                   as zona_principal,
           coalesce(va.hechas,0)::numeric         as auditorias_hechas,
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
           coalesce(bd.detalle,'[]'::jsonb)       as bonificaciones_detalle
    from virt_base vb
    left join vventas_tot vt on vt.nlow = vb.nlow
    left join vmeta       vm on vm.nlow = vb.nlow
    left join vzona_ppal  zp on zp.nlow = vb.nlow
    left join vaud        va on va.nlow = vb.nlow
    left join vev_agg     ea on ea.idp = 'MEX:'||vb.nombre
    left join vev_checks  ec on ec.idp = 'MEX:'||vb.nombre
    left join vev_san_det sd on sd.idp = 'MEX:'||vb.nombre
    left join vev_bon_det bd on bd.idp = 'MEX:'||vb.nombre
  ),
  -- derivados del virtual (checkTotal def 9, controlPct, ventasPct/auditPct, bonoMeta, score, metaPct)
  virt_der as (
    select vc.*,
      (case when vc.check_total_seen > 0 then vc.check_total_seen else 9 end) as check_total,
      (case when vc.meta_venta > 0
            then least(100, (vc.ventas_reales / vc.meta_venta) * 100) else 0 end) as ventas_pct,
      (case when v_meta_aud_def > 0
            then least(100, (vc.auditorias_hechas / v_meta_aud_def) * 100) else 0 end) as audit_pct
    from virt_calc vc
  ),
  virt_fin as (
    select vd.*,
      (case when vd.check_total > 0 then (vd.check_count::numeric / vd.check_total) * 100 else 0 end) as control_pct,
      -- baseEfectiva: presente=true y rol POS (no envasador) ⇒ montoBase del genérico
      round(vd.monto_base,2) as base_efectiva,
      -- bonoMeta bruto (POS, aplicaBonoMeta, meta>0)
      (case when vd.aplica_bono_meta and vd.meta_venta > 0 then
          case when vd.ventas_reales >= vd.meta_venta * 2 then v_bono_doble
               when vd.ventas_reales >= vd.meta_venta     then v_bono_base
               else 0 end
        else 0 end) as bono_meta_bruto
    from virt_der vd
  ),
  -- objeto por virtual con shape IDÉNTICO al de resumen_dia (122, paritario) + virtual:true.
  -- Réplica de getResumenDia para un MEX leyendo SUS evaluaciones (id 'MEX:'||nombre):
  --   evaluacionesCount=count, auditado=(count>0), maxLimp/maxLimpProf, checks*, sanción/bonif SUMA+detalles,
  --   aplicaComision/aplicaBonoMeta (AND), montoBase=genérico del rol, baseEfectiva=(presente?montoBase:0),
  --   bonoMeta efectivo=(presente&&auditado)?bruto:0, metaEfectivo, auditPct desde me.auditorias,
  --   scoreFinal con los 4 pesos, totalDia=max(0, base+metaEfectivo+0+bonif-sancion).
  virt_json as (
    select jsonb_build_object(
      -- ── PREEXISTENTES / paritarios con resumen_dia ──
      -- [UNIF id 2026-07-18] clave CANÓNICA MEX:<NOMBRE>|<ZONA> (mos._identidad_persona), = la que usa
      -- liquidaciones_dia/veto/pago/recompute → el lápiz de Liquidación y el botón Auditar leen el MISMO id,
      -- el JOIN liq (abajo) matchea → ventaZona/comisión aparecen, y "Sin meta" desaparece.
      'idPersonal',     mos._identidad_persona(null, vc.nombre, vc.zona_principal, true),
      'nombre',         vc.nombre,                              -- GAS: apellido vacío → trim(nombre||' '||'')
      'rol',            vc.rol,
      'appOrigen',      'mosExpress',
      'presente',       true,                                  -- existe por evidencia operativa del día
      'auditado',       vc.auditado,
      'aplicaBonoMeta', vc.aplica_bono_meta,
      'ventasReales',   round(vc.ventas_reales,2),
      'envasados',      0::numeric,
      'metaVenta',      vc.meta_venta,
      'zonaPrincipal',  vc.zona_principal,
      -- montoBase EFECTIVO = (presente AND no-envasador) ? genérico : 0. presente=true, rol POS ⇒ baseEfectiva.
      'montoBase',      round(vc.base_efectiva,2),
      'pagoEnvasado',   0::numeric,
      -- bonoMeta efectivo (metaEfectivo) = (presente AND auditado) ? bruto : 0
      'bonoMeta',       (case when vc.auditado then vc.bono_meta_bruto else 0 end),
      'tarifaEnvasado', v_tarifa_env,
      -- ── paridad getResumenDia / resumen_dia 122 — leyendo evaluaciones del MEX ──
      'evaluacionesCount', vc.eval_count,
      'aplicaComision',    vc.aplica_comision,
      'kpis', jsonb_build_object(
        'ventasReales',     round(vc.ventas_reales,2),
        'envasados',        0::numeric,
        'metaVenta',        vc.meta_venta,
        'zonaPrincipal',    vc.zona_principal,
        'ventasPct',        round(vc.ventas_pct,1),
        'auditPct',         round(vc.audit_pct,1),
        'auditoriasHechas', vc.auditorias_hechas,
        'metaAuditorias',   v_meta_aud_def
      ),
      'manual', jsonb_build_object(
        'limpiezaPct',     vc.max_limp,
        'limpiezaProfPct', vc.max_limp_prof,
        'checksAcum',      vc.checks_acum,
        'checkCount',      vc.check_count,
        'checkTotal',      vc.check_total,
        'controlPct',      round(vc.control_pct,1),
        'comentarios',     vc.comentarios
      ),
      -- scoreFinal con los 4 pesos (crudos al score, round 1 dec) — idéntico a 122
      'scoreFinal',    round( ( vc.ventas_pct * v_peso_ventas
                              + vc.audit_pct  * v_peso_audit
                              + ((vc.max_limp + vc.max_limp_prof) / 2.0) * v_peso_limp
                              + vc.control_pct * v_peso_control
                              )::numeric, 1),
      'bonusPctScore', 0,
      'bonusScore',    0,
      -- metaPct (POS, aplicaBonoMeta, meta>0): round(real/meta*1000)/10
      'metaPct',       (case when vc.aplica_bono_meta and vc.meta_venta > 0
                             then round(vc.ventas_reales / vc.meta_venta * 1000) / 10.0
                             else 0 end),
      'sancion',                vc.sancion_total,
      'sancionesDetalle',       vc.sanciones_detalle,
      'bonificacion',           vc.bonificacion_total,
      'bonificacionesDetalle',  vc.bonificaciones_detalle,
      'tarifaDiaria',     round(vc.monto_base,2),               -- tarifa configurada (= montoBase genérico)
      'unidadesEnvasadas', 0::numeric,
      -- totalDia = max(0, round(baseEfectiva + 0(bonus) + metaEfectivo + 0(envasado) + bonif - sancion, 2))
      'totalDia',       greatest(0, round(
                          vc.base_efectiva + 0 + (case when vc.auditado then vc.bono_meta_bruto else 0 end)
                          + 0 + vc.bonificacion_total - vc.sancion_total, 2)),
      'virtual',        true
    -- [UNIF id 2026-07-18] id_key CANÓNICO = idPersonal (arriba) → el JOIN liq (mos.liquidaciones_dia)
    -- matchea la fila de la mega tabla y los kpis ventaZona/comisión/envasados afloran. La union `todos`
    -- ya NO antepone 'MEX:' porque esta clave ya viene completa (MEX:<NOMBRE>|<ZONA>).
    ) as obj, mos._identidad_persona(null, vc.nombre, vc.zona_principal, true) as id_key
    from virt_fin vc
  ),
  -- ── (1) items reales (presente=true) con virtual:false ───────────────────────────────────────────
  reales_json as (
    select (elem || jsonb_build_object('virtual', false)) as obj,
           elem->>'idPersonal' as id_key
    from jsonb_array_elements(coalesce(v_rd->'data','[]'::jsonb)) as elem
    where coalesce((elem->>'presente')::boolean, false) = true
  ),
  -- ── union real + virtual ─────────────────────────────────────────────────────────────────────────
  todos as (
    select obj, id_key from reales_json
    union all
    select obj, id_key from virt_json   -- id_key ya es canónico MEX:<NOMBRE>|<ZONA> (no re-prefijar)
  ),
  -- ── (3) cruce liquidaciones_dia → liqEstado/vetada ────────────────────────────────────────────────
  liq as (
    select btrim(l.id_personal) as id_personal,
           upper(coalesce(l.estado,'')) as estado,
           coalesce(l.venta_zona, 0)          as venta_zona,
           coalesce(l.bono_meta, 0)           as bono_meta,
           coalesce(l.productos_envasados, 0) as productos_envasados,
           -- [fix 2026-07-18] dinero DE RECORD (mega tabla = lo que se paga; modelo comisión)
           coalesce(l.monto_base, 0)          as monto_base,
           coalesce(l.pago_envasado, 0)       as pago_envasado,
           coalesce(l.sancion, 0)             as sancion,
           coalesce(l.bonificacion, 0)        as bonificacion,
           coalesce(l.total_dia, 0)           as total_dia
    from mos.liquidaciones_dia l
    where l.fecha >= (v_fecha::timestamp at time zone 'America/Lima') and l.fecha < ((v_fecha + 1)::timestamp at time zone 'America/Lima')
      and btrim(coalesce(l.id_personal,'')) <> ''
  ),
  fin as (
    select t.id_key,
           t.obj
             || jsonb_build_object('liqEstado', coalesce(nullif(lq.estado,''), 'PENDIENTE'))
             || (case when coalesce(nullif(lq.estado,''),'') = 'VETADA'
                      then jsonb_build_object('vetada', true)
                      else '{}'::jsonb end)
             -- [v2.43.388] Exponer en kpis los valores CANÓNICOS de la mega tabla que este
             -- RPC (modelo viejo de bono) NO trae: venta de zona, comisión 5% del excedente
             -- y envasados reales. Así el modal Auditar es IDÉNTICO se abra desde Personal
             -- del día (RPC 105) o desde Liquidaciones (este RPC). Solo cuando la fila existe;
             -- si no, se conserva lo computado (no pisa con ceros).
             || (case when lq.id_personal is not null
                      then jsonb_build_object('kpis',
                             coalesce(t.obj->'kpis','{}'::jsonb)
                               || jsonb_build_object(
                                    'ventaZona', lq.venta_zona,
                                    'comision',  lq.bono_meta,
                                    'envasados', lq.productos_envasados))
                      else '{}'::jsonb end)
             -- [fix 2026-07-18] DINERO DE RECORD. Antes el bonoMeta/totalDia de este RPC seguían el modelo
             -- VIEJO (bono plano por umbral = 0 en config hoy) → el lápiz mostraba TOTAL S/50 mientras
             -- Auditar/mega mostraba S/122.99 (base + comisión) = subpago. Ahora, cuando hay fila en la mega
             -- tabla (fuente de verdad de lo que se paga), se toman de ELLA los campos de dinero → ambos
             -- modales muestran EXACTO lo mismo. Los campos de evaluación (score/checks/limpieza/auditorías)
             -- se conservan de este RPC (los computa de las evaluaciones).
             || (case when lq.id_personal is not null
                      then jsonb_build_object(
                             'montoBase',    lq.monto_base,
                             'bonoMeta',     lq.bono_meta,
                             'pagoEnvasado', lq.pago_envasado,
                             'sancion',      lq.sancion,
                             'bonificacion', lq.bonificacion,
                             'totalDia',     lq.total_dia)
                      else '{}'::jsonb end) as obj
    from todos t
    left join liq lq on lq.id_personal = t.id_key
  )
  select coalesce(jsonb_agg(f.obj order by f.id_key), '[]'::jsonb)
    into v_data
  from fin f;

  return jsonb_build_object(
    'ok', true,
    'fecha', to_char(v_fecha,'YYYY-MM-DD'),
    'data', v_data
  ) || mos._frescura_sombra();
end;
$function$;

-- ───────────── mos.eco_status(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.eco_status(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1057] perf: ventas/cajas/guías de hoy por rango sargable (misma semántica).
declare
  v_now  timestamptz := now();
  v_hoy  date         := (v_now at time zone 'America/Lima')::date;
  v_me   jsonb;
  v_wh   jsonb;
begin
  if not mos._claim_ok() then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;

  -- helper inline para "hace N min / Nh" (replica exacto la fórmula del GAS contra v_now)
  -- diffMin = round((now - ts)/60000ms);  <60 → 'hace N min'  ; else → 'hace round(N/60)h'
  --   (se usa abajo vía expresión repetida porque plpgsql no permite función anidada).

  -- ── ZONAS_CONFIG derivado (mapas serie→zona y estacion(nombre)→zona) ──────────────────────
  with
  serie_zona as (
    -- distinct-on(serie): primera (id_estacion menor) gana, igual semántica que "primera fila de la hoja gana"
    select distinct on (sd.serie)
           btrim(sd.serie) as serie, sd.id_zona as zona
    from mos.series_documentales sd
    where coalesce(sd.activo, false) = true
      and nullif(btrim(sd.serie), '') is not null
      and nullif(btrim(sd.id_zona), '') is not null
    order by sd.serie, sd.id_estacion
  ),
  est_zona as (
    -- estZonaMap[Estacion_Nombre] → Zona_ID ; primera (id_estacion menor) gana
    select distinct on (btrim(e.nombre))
           btrim(e.nombre) as nombre, e.id_zona as zona
    from mos.estaciones e
    where nullif(btrim(e.nombre), '') is not null
      and nullif(btrim(e.id_zona), '') is not null
    order by btrim(e.nombre), e.id_estacion
  ),

  -- ════════════════════ MosExpress ════════════════════
  -- Ventas de HOY no anuladas (GAS: estado === 'ANULADO' se salta; comparación case-sensitive exacta).
  ventas_hoy as (
    select
      v.total,
      v.fecha,
      -- zona: primero por correlativo (split('-')[0] → serie → zona), luego estZonaMap[estacion], luego 'Sin zona'
      coalesce(
        (select sz.zona from serie_zona sz
          where sz.serie = btrim(split_part(coalesce(v.correlativo,''), '-', 1))
            and nullif(btrim(coalesce(v.correlativo,'')), '') is not null),
        (select ez.zona from est_zona ez where ez.nombre = btrim(coalesce(v.estacion,''))),
        'Sin zona'
      ) as zona
    from me.ventas v
    where v.fecha is not null
      and v.fecha >= (v_hoy::timestamp at time zone 'America/Lima') and v.fecha < ((v_hoy + 1)::timestamp at time zone 'America/Lima')
      and coalesce(v.estado_envio,'') <> 'ANULADO'
      and coalesce(v.forma_pago,'') <> 'ANULADO_CONVERSION'  -- [1046] la NV convertida ya cuenta en su CPE
  ),
  ventas_tot as (
    select
      count(*)                         as ventas_hoy,
      coalesce(sum(total), 0)          as total_hoy,
      max(fecha)                       as ultima_venta
    from ventas_hoy
  ),
  -- agregado por zona (ordenado por total desc como el GAS)
  zonas_agg as (
    select
      zona,
      count(*)                         as ventas,
      round(coalesce(sum(total),0), 2) as total,
      max(fecha)                       as ultima_venta
    from ventas_hoy
    group by zona
  ),
  zonas_arr as (
    select coalesce(jsonb_agg(
             jsonb_build_object(
               'zona',        za.zona,
               'ventas',      za.ventas,
               'total',       za.total,
               'ultimaVenta',
                 case when za.ultima_venta is null then 'Sin ventas'
                      when round(extract(epoch from (v_now - za.ultima_venta))/60.0) < 60
                        then 'hace ' || round(extract(epoch from (v_now - za.ultima_venta))/60.0)::int || ' min'
                      else 'hace ' || round(round(extract(epoch from (v_now - za.ultima_venta))/60.0)/60.0)::int || 'h'
                 end,
               'ultimaVentaTs', mos._iso_z(za.ultima_venta)
             )
             order by za.total desc
           ), '[]'::jsonb) as arr
    from zonas_agg za
  ),
  -- Personal del día = todas las cajas abiertas hoy (por fecha_apertura en Lima).
  -- estado: ABIERTA → 'activo', resto → 'cerrado'. desde=HH:mm apertura, hasta=HH:mm cierre (o '').
  -- zona: zona_id directa → estZonaMap[estacion] → '—'. Orden: activos primero, luego por 'desde' asc.
  personal_rows as (
    select
      coalesce(nullif(btrim(c.vendedor),''), '—')                        as nombre,
      btrim(coalesce(c.estacion,''))                                     as estacion,
      coalesce(
        nullif(btrim(coalesce(c.zona_id,'')), ''),
        (select ez.zona from est_zona ez where ez.nombre = btrim(coalesce(c.estacion,''))),
        '—'
      )                                                                  as zona,
      case when upper(coalesce(c.estado,'')) = 'ABIERTA' then 'activo' else 'cerrado' end as estado,
      to_char(c.fecha_apertura at time zone 'America/Lima', 'HH24:MI')   as desde,
      case when c.fecha_cierre is not null
           then to_char(c.fecha_cierre at time zone 'America/Lima', 'HH24:MI')
           else '' end                                                   as hasta
    from me.cajas c
    where c.fecha_apertura is not null
      and c.fecha_apertura >= (v_hoy::timestamp at time zone 'America/Lima') and c.fecha_apertura < ((v_hoy + 1)::timestamp at time zone 'America/Lima')
  ),
  personal_arr as (
    select coalesce(jsonb_agg(
             jsonb_build_object(
               'nombre',   pr.nombre,
               'estacion', pr.estacion,
               'zona',     pr.zona,
               'estado',   pr.estado,
               'desde',    pr.desde,
               'hasta',    pr.hasta
             )
             order by (case when pr.estado = 'activo' then 0 else 1 end), pr.desde
           ), '[]'::jsonb) as arr,
           bool_or(pr.estado = 'activo') as algun_activo
    from personal_rows pr
  ),

  -- ════════════════════ warehouseMos ════════════════════
  -- Guías de HOY: tipo contiene ENTRADA o INGRESO → entradasHoy; resto → salidasHoy.
  guias_hoy as (
    select
      (upper(coalesce(g.tipo,'')) like '%ENTRADA%' or upper(coalesce(g.tipo,'')) like '%INGRESO%') as es_entrada,
      g.fecha
    from wh.guias g
    where g.fecha is not null
      and g.fecha >= (v_hoy::timestamp at time zone 'America/Lima') and g.fecha < ((v_hoy + 1)::timestamp at time zone 'America/Lima')
  ),
  guias_tot as (
    select
      count(*) filter (where es_entrada)        as entradas_hoy,
      count(*) filter (where not es_entrada)    as salidas_hoy,
      max(fecha)                                as ultima_guia
    from guias_hoy
  ),
  -- Sesión ACTIVA (GAS toma la primera ACTIVA recorriendo de abajo hacia arriba → la última fila ACTIVA).
  -- Resolvemos usuario/rol vía mos.personal (la sombra no trae usuario/rol/entrada). Ver GAP G1.
  sesion_act as (
    select
      coalesce(
        nullif(btrim(concat_ws(' ', pe.nombre, pe.apellido)), ''),
        s.id_personal
      )                                          as usuario,
      coalesce(pe.rol, '')                       as rol,
      coalesce(substr(btrim(s.hora_inicio), 1, 5), '--:--') as desde
    from wh.sesiones s
    left join mos.personal pe on pe.id_personal = s.id_personal
    where upper(coalesce(s.estado,'')) = 'ACTIVA'
    order by s.fecha_inicio desc nulls last, s.id_sesion desc
    limit 1
  ),
  -- stockCritico: filas de wh.stock con cantidad < stock_minimo (resuelto desde mos.productos). Paridad alertaMinimo (113).
  prod_by_id as (
    select pr.id_producto as k, pr.stock_minimo from mos.productos pr
  ),
  prod_by_sku as (
    select distinct on (pr.sku_base) pr.sku_base as k, pr.stock_minimo
    from mos.productos pr where nullif(btrim(pr.sku_base),'') is not null
    order by pr.sku_base, pr.id_producto
  ),
  prod_by_cb as (
    select distinct on (pr.codigo_barra) pr.codigo_barra as k, pr.stock_minimo
    from mos.productos pr where nullif(btrim(pr.codigo_barra),'') is not null
    order by pr.codigo_barra, pr.id_producto
  ),
  stock_crit as (
    select count(*) as n
    from wh.stock s
    left join prod_by_id  pid on pid.k = s.cod_producto
    left join prod_by_sku psk on psk.k = s.cod_producto
    left join prod_by_cb  pcb on pcb.k = s.cod_producto
    where coalesce(s.cantidad_disponible, 0)
          < coalesce(pid.stock_minimo, psk.stock_minimo, pcb.stock_minimo, 0)
  )

  -- ── ARMADO FINAL ──────────────────────────────────────────────────────────────────────────
  select
    jsonb_build_object(
      'color',
        case when vt.ventas_hoy > 0 or pa.algun_activo then 'green' else 'yellow' end,
      'ventasHoy',   vt.ventas_hoy,
      'totalHoy',    round(vt.total_hoy, 2),
      'ultimaVenta',
        case when vt.ultima_venta is not null then
               case when round(extract(epoch from (v_now - vt.ultima_venta))/60.0) < 60
                      then 'hace ' || round(extract(epoch from (v_now - vt.ultima_venta))/60.0)::int || ' min'
                    else 'hace ' || round(round(extract(epoch from (v_now - vt.ultima_venta))/60.0)/60.0)::int || 'h'
               end
             when vt.ventas_hoy > 0 then 'hoy'
             else 'Sin ventas hoy' end,
      'ultimaVentaTs', mos._iso_z(vt.ultima_venta),
      'zonas',       za.arr,
      'personal',    pa.arr,
      'error',       null
    ) as me,
    jsonb_build_object(
      'color',
        case when gt.entradas_hoy > 0 or gt.salidas_hoy > 0 or sa.usuario is not null
             then 'green' else 'yellow' end,
      'entradasHoy', gt.entradas_hoy,
      'salidasHoy',  gt.salidas_hoy,
      'ultimaGuia',
        case when gt.ultima_guia is not null then
               case when round(extract(epoch from (v_now - gt.ultima_guia))/60.0) < 60
                      then 'hace ' || round(extract(epoch from (v_now - gt.ultima_guia))/60.0)::int || ' min'
                    else 'hace ' || round(round(extract(epoch from (v_now - gt.ultima_guia))/60.0)/60.0)::int || 'h'
               end
             when (gt.entradas_hoy + gt.salidas_hoy) > 0 then 'hoy'
             else 'Sin guías hoy' end,
      'ultimaGuiaTs', mos._iso_z(gt.ultima_guia),
      'sesionActiva',
        case when sa.usuario is null then null
             else jsonb_build_object('usuario', sa.usuario, 'rol', sa.rol, 'desde', sa.desde) end,
      'stockCritico', sc.n,
      'error',        null
    ) as wh
  into v_me, v_wh
  from ventas_tot vt
  cross join zonas_arr za
  cross join personal_arr pa
  cross join guias_tot gt
  cross join stock_crit sc
  left join lateral (select * from sesion_act) sa on true;

  return jsonb_build_object(
           'ok', true,
           'data', jsonb_build_object(
             'ok', true,
             'me', v_me,
             'wh', v_wh
           )
         ) || mos._frescura_sombra();
end;
$function$;

-- ───────────── mos.finanzas_dia(text) ─────────────
CREATE OR REPLACE FUNCTION mos.finanzas_dia(p_fecha text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '30s'
 SET work_mem TO '16MB'
AS $function$
-- [1057] perf: ventas/liquidaciones/gastos del día por rango sargable (misma semántica; no cambia ningún cálculo de dinero).
declare
  v_margen numeric := 20;
  v_d      date;
  v_data   jsonb;
  v_hb     timestamptz;
  v_ttl    int;
  v_fresh  boolean;

  v_ventas_brutas      numeric := 0;
  v_total_efectivo     numeric := 0;
  v_total_virtual      numeric := 0;
  v_total_mixto        numeric := 0;
  v_porcobrar_monto    numeric := 0;
  v_credito_monto      numeric := 0;
  v_ventas_netas       numeric := 0;
  v_tickets            int := 0;
  v_tickets_totales    int := 0;
  v_porcobrar_n        int := 0;
  v_creditos_n         int := 0;
  v_anulados_n         int := 0;
  v_ticket_promedio    numeric := 0;
  v_bydoc              jsonb := '{}'::jsonb;
  v_bymetodo           jsonb;
  v_detalle_tickets    jsonb := '[]'::jsonb;

  v_costo_total        numeric := 0;
  v_costo_real         numeric := 0;
  v_costo_estimado     numeric := 0;
  v_items              int := 0;
  v_unidades           numeric := 0;
  v_skus_distintos     int := 0;
  v_sin_costo          jsonb := '[]'::jsonb;
  v_cant_estimados     int := 0;
  v_margen_prom_pct    numeric := 0;
  v_detalle_productos  jsonb := '[]'::jsonb;

  v_gasto_personal     numeric := 0;
  v_personas           int := 0;
  v_personal_detalle   jsonb := '[]'::jsonb;

  v_gasto_otros        numeric := 0;
  v_gastos_fijos       numeric := 0;
  v_gastos_variables   numeric := 0;
  v_gastos_bycat       jsonb := '{}'::jsonb;
  v_gastos_detalle     jsonb := '[]'::jsonb;

  v_utilidad_bruta     numeric := 0;
  v_total_gastos       numeric := 0;
  v_utilidad_neta      numeric := 0;
  v_margen_bruto_pct   numeric := 0;
  v_margen_neto_pct    numeric := 0;
  v_costos_fijos       numeric := 0;
  v_margen_contrib     numeric := 0;
  v_break_even_ventas  numeric;
  v_break_even_pct     numeric := 0;
  v_supera_be          boolean := false;
begin
  if not mos._claim_ok() then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;

  if p_fecha is null or btrim(p_fecha) = '' then
    v_d := (now() at time zone 'America/Lima')::date;
  else
    begin
      v_d := p_fecha::date;
    exception when others then
      return jsonb_build_object('ok', false, 'error', 'Fecha inválida (YYYY-MM-DD)');
    end;
  end if;

  select valor::numeric into v_margen
  from mos.config
  where clave = 'finMargenDefault' and valor ~ '^[0-9]+(\.[0-9]+)?$';
  if v_margen is null or v_margen < 0 or v_margen >= 100 then v_margen := 20; end if;

  with del_dia as (
    select v.id_venta,
           coalesce(v.total,0)::numeric as total,
           upper(coalesce(v.forma_pago,'')) as fp,
           v.forma_pago,
           coalesce(nullif(v.tipo_doc,''),'NOTA_DE_VENTA') as tipo_doc,
           coalesce(v.vendedor,'') as vendedor,
           coalesce(v.correlativo,'') as correlativo,
           coalesce(v.cliente_nombre,'') as cliente_nombre,
           coalesce(v.cliente_doc,'') as cliente_doc,
           v.fecha
    from me.ventas v
    where v.fecha >= (v_d::timestamp at time zone 'America/Lima') and v.fecha < ((v_d + 1)::timestamp at time zone 'America/Lima')
  ),
  clasif as (
    select d.*,
           (d.fp like 'ANULADO%')                                    as es_anulado,   -- C2: prefijo
           (d.fp not like 'ANULADO%')                                as no_anulado,   -- C2: prefijo
           (d.fp not like 'ANULADO%' and d.fp not in ('POR_COBRAR','CREDITO')) as es_cobrado,  -- C2: prefijo
           (d.fp = 'POR_COBRAR')                                     as es_porcobrar,
           (d.fp = 'CREDITO')                                        as es_credito
    from del_dia d
  ),
  cob as (
    select
      sum( case
             when fp='EFECTIVO' then total
             when fp='VIRTUAL'  then 0
             when fp like 'MIXTO%' then
               coalesce( (substring(upper(forma_pago) from 'EFE:([0-9.]+)'))::numeric,
                         round(total - coalesce((substring(upper(forma_pago) from 'VIR:([0-9.]+)'))::numeric,0), 2) )
             else 0 end ) as tot_efe,
      sum( case
             when fp='EFECTIVO' then 0
             when fp='VIRTUAL'  then total
             when fp like 'MIXTO%' then coalesce((substring(upper(forma_pago) from 'VIR:([0-9.]+)'))::numeric,0)
             else total end ) as tot_vir,
      sum( case when fp like 'MIXTO%' then total else 0 end ) as tot_mixto,
      count(*) as n_cobrados
    from clasif where es_cobrado
  )
  select
    coalesce((select mos._r2(sum(total)) from clasif where no_anulado), 0),
    coalesce((select tot_efe   from cob), 0),
    coalesce((select tot_vir   from cob), 0),
    coalesce((select tot_mixto from cob), 0),
    coalesce((select mos._r2(sum(total)) from clasif where es_porcobrar), 0),
    coalesce((select mos._r2(sum(total)) from clasif where es_credito), 0),
    coalesce((select n_cobrados from cob), 0),
    coalesce((select count(*)::int from clasif where no_anulado), 0),
    coalesce((select count(*)::int from clasif where es_porcobrar), 0),
    coalesce((select count(*)::int from clasif where es_credito), 0),
    coalesce((select count(*)::int from clasif where es_anulado), 0),
    coalesce((select jsonb_object_agg(tipo_doc, monto)
              from (select tipo_doc, mos._r2(sum(total)) as monto
                    from clasif where no_anulado group by tipo_doc) q), '{}'::jsonb),
    coalesce((
      select jsonb_agg(jsonb_build_object(
               'idVenta',     id_venta,
               'total',       total,
               'tipoDoc',     tipo_doc,
               'formaPago',   case when coalesce(forma_pago,'')='' then 'EFECTIVO' else forma_pago end,
               'estado',      case when fp like 'ANULADO%' then 'ANULADO'    -- C2: prefijo
                                   when fp='POR_COBRAR' then 'POR_COBRAR'
                                   when fp='CREDITO' then 'CREDITO'
                                   else 'COBRADO' end,
               'vendedor',    vendedor,
               'correlativo', correlativo,
               'cliente',     cliente_nombre,
               'clienteDoc',  cliente_doc,
               'hora',        to_char(fecha at time zone 'America/Lima', 'HH24:MI')
             )
             -- [1057] desempate estable dentro del mismo minuto (antes dependía del orden físico de lectura)
             order by to_char(fecha at time zone 'America/Lima', 'HH24:MI') desc, fecha desc, id_venta)
      from clasif), '[]'::jsonb)
  into
    v_ventas_brutas, v_total_efectivo, v_total_virtual, v_total_mixto,
    v_porcobrar_monto, v_credito_monto,
    v_tickets, v_tickets_totales, v_porcobrar_n, v_creditos_n, v_anulados_n,
    v_bydoc, v_detalle_tickets;

  v_total_efectivo := mos._r2(v_total_efectivo);
  v_total_virtual  := mos._r2(v_total_virtual);
  v_total_mixto    := mos._r2(v_total_mixto);
  v_ventas_netas   := mos._r2(v_total_efectivo + v_total_virtual);
  v_ticket_promedio := case when v_tickets > 0 then mos._r2(v_ventas_netas / v_tickets) else 0 end;

  v_bymetodo := jsonb_build_object(
    'EFECTIVO',   v_total_efectivo,
    'VIRTUAL',    v_total_virtual,
    'MIXTO',      v_total_mixto,
    'POR_COBRAR', mos._r2(v_porcobrar_monto),
    'CREDITO',    mos._r2(v_credito_monto)
  );

  with vcobr as (
    select v.id_venta
    from me.ventas v
    where v.fecha >= (v_d::timestamp at time zone 'America/Lima') and v.fecha < ((v_d + 1)::timestamp at time zone 'America/Lima')
      and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'           -- C2: prefijo
      and upper(coalesce(v.forma_pago,'')) not in ('POR_COBRAR','CREDITO')
  ),
  det as (
    select upper(trim(d.sku)) as nsku_l,
           upper(trim(coalesce(d.cod_barras,''))) as ncod_l,
           coalesce(d.cantidad,0)::numeric as cantidad,
           coalesce(d.precio,0)::numeric as precio,
           coalesce(d.subtotal, d.precio * d.cantidad, 0)::numeric as subtotal_l,   -- [817]
           d.sku as sku_raw, d.nombre as nombre_raw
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
    select distinct on (upper(trim(sku_base)))
           upper(trim(sku_base)) nsku,
           coalesce(precio_costo,0)::numeric costo,
           coalesce(descripcion,'') descripcion,
           coalesce(codigo_barra,'') codigo_barra,
           coalesce(precio_venta,0)::numeric precio_venta
    from mos.productos where sku_base is not null and trim(sku_base)<>''
    order by upper(trim(sku_base)), case when coalesce(factor_conversion,1)=1 then 0 else 1 end, id_producto
  ),
  det_res as (
    select dt.cantidad, dt.precio, dt.subtotal_l, dt.nombre_raw,
           coalesce(mi.factor, mc1.factor, mc2.factor, msk.factor, 1) as factor,
           coalesce(mi.nsku, mc1.nsku, mc2.nsku, msk.nsku) as nsku_match,
           coalesce(
             mi.nsku, mc1.nsku, mc2.nsku, msk.nsku,
             nullif(dt.nsku_l,''), nullif(dt.ncod_l,''),
             upper(left(trim(coalesce(dt.nombre_raw,'')),30))
           ) as grupo_sku
    from det dt
    left join m_id  mi  on mi.k  = dt.nsku_l
    left join m_cod mc1 on mc1.k = dt.nsku_l
    left join m_cod mc2 on mc2.k = dt.ncod_l
    left join m_sku msk on msk.k = dt.nsku_l
  ),
  lineas as (
    select dr.*,
           coalesce(cn.costo,0) as costo_canon_unit,
           (dr.cantidad * dr.factor) as unidades_base,
           coalesce(dr.subtotal_l, dr.precio * dr.cantidad) as ingreso_linea,
           coalesce(cn.descripcion,'') as canon_desc,
           coalesce(cn.codigo_barra,'') as canon_cod,
           coalesce(cn.precio_venta,0) as canon_precio,
           (cn.nsku is not null) as tiene_canon,
           case when coalesce(cn.costo,0) > 0
                then (dr.cantidad * dr.factor) * cn.costo
                else coalesce(dr.subtotal_l, dr.precio * dr.cantidad) * (1 - v_margen/100)
           end as costo_linea,
           (coalesce(cn.costo,0) <= 0) as es_estimado
    from det_res dr
    left join canon cn on cn.nsku = dr.nsku_match
  ),
  grp as (
    select grupo_sku,
           sum(unidades_base) as cantidad,
           sum(cantidad)      as cant_present,
           sum(ingreso_linea) as ingreso,
           bool_or(es_estimado) as es_estimado,
           (array_agg(costo_canon_unit) filter (where tiene_canon))[1] as costo_unit_canon,
           (array_agg(canon_desc)       filter (where tiene_canon))[1] as canon_desc,
           (array_agg(nombre_raw))[1] as nombre_fallback,
           (array_agg(canon_cod)        filter (where tiene_canon))[1] as canon_cod,
           (array_agg(canon_precio)     filter (where tiene_canon))[1] as canon_precio
    from lineas
    group by grupo_sku
  )
  select
    coalesce(mos._r2((select sum(costo_linea) from lineas)),0),
    coalesce(mos._r2((select sum(costo_linea) from lineas where not es_estimado)),0),
    coalesce(mos._r2((select sum(costo_linea) from lineas where es_estimado)),0),
    coalesce((select count(*)::int from det),0),
    coalesce((select round(sum(unidades_base))::numeric from lineas),0),
    coalesce((select count(*)::int from grp),0),
    coalesce((select jsonb_agg(grupo_sku) from grp where es_estimado), '[]'::jsonb),
    coalesce((select count(*)::int from grp where es_estimado),0),
    coalesce((
      select case when sum(ingreso_linea) > 0
        then round( ((sum(ingreso_linea)-sum(costo_linea))/sum(ingreso_linea)) * 1000 ) / 10.0
        else 0 end
      from lineas),0),
    coalesce((
      select jsonb_agg(jsonb_build_object(
               'sku',            grupo_sku,
               'nombre',         coalesce(canon_desc, nombre_fallback),
               'cantidad',       round(cantidad*100)/100,
               'cantPresent',    round(cant_present*100)/100,
               'precio',         case when cantidad > 0 then mos._r2(ingreso/cantidad) else 0 end,
               'costoUnit',      mos._r2(coalesce(costo_unit_canon,0)),
               'costoTotal',     mos._r2(coalesce(costo_unit_canon,0) * cantidad),
               'esEstimado',     es_estimado,
               'sinCosto',       es_estimado,
               'codigoCanonico', coalesce(canon_cod,''),
               'precioCanonico', coalesce(canon_precio,0),
               -- [796] INGRESO por producto: cuánto se COBRÓ realmente de ese grupo_sku. El CTE
               -- `grp` ya lo tenía calculado (sum(ingreso_linea)) pero nunca se exponía, así que el
               -- overlay "Productos Vendidos" mostraba costo sin nada contra qué compararlo y no
               -- se podía ver a simple vista un producto cuyo costo supera su propia venta.
               'ingreso',        mos._r2(ingreso),
               -- [796] MARGEN REAL de la línea, solo cuando el costo es REAL. Si es estimado el
               -- margen sería tautológico (= al default) y mentiría: va null y el front pinta el
               -- chip "est. N%". Mismo costoTotal que se muestra arriba → el chip cuadra con la fila.
               'margenPct',      case when not es_estimado and ingreso > 0
                                      then round( ((ingreso - mos._r2(coalesce(costo_unit_canon,0) * cantidad))
                                                   / ingreso * 100)::numeric, 1)
                                      else null end
             ) order by cantidad desc)
      from grp), '[]'::jsonb)
  into
    v_costo_total, v_costo_real, v_costo_estimado, v_items, v_unidades,
    v_skus_distintos, v_sin_costo, v_cant_estimados, v_margen_prom_pct, v_detalle_productos;

  with liq as (
    select lower(trim(l.nombre)) as k,
           l.nombre,
           upper(coalesce(l.estado,'PENDIENTE')) as estado,
           case when coalesce(l.total_dia,0)>0 then l.total_dia::numeric else coalesce(l.monto_base,0)::numeric end as monto,
           coalesce(l.id_personal,'') as id_personal,
           coalesce(l.rol,'') as rol,
           coalesce(l.app_origen,'') as app_origen,
           l.id_dia
    from mos.liquidaciones_dia l
    where l.presente = true and l.nombre is not null and trim(l.nombre)<>''
      and l.fecha >= (v_d::timestamp at time zone 'America/Lima') and l.fecha < ((v_d + 1)::timestamp at time zone 'America/Lima')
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
    select *, row_number() over (partition by coalesce(nullif(id_personal,''), k), rol order by id_dia) rn from liq  -- [732] identidad real, no nombre
  ),
  liq1 as (
    select * from liq_dedup where rn = 1
  ),
  resuelto as (
    select l.*,
           coalesce(
             nullif(upper(l.rol), ''),   -- [732] el rol de LA FILA manda sobre el lookup por nombre
             (select upper(p.rol) from mos.personal p
              where p.rol is not null and trim(p.rol)<>''
                and (
                  ( (p.apellido is null or trim(p.apellido)='') and lower(trim(p.nombre)) = l.k )
                  or ( p.apellido is not null and trim(p.apellido)<>'' and lower(trim(p.nombre)||' '||trim(p.apellido)) = l.k )
                )
              limit 1),
             upper(l.rol)
           ) as rol_final,
           (l.estado = 'VETADA') as vetada
    from liq1 l
  )
  select
    coalesce(mos._r2(sum(case when not vetada then monto else 0 end)),0),
    coalesce(count(*) filter (where not vetada)::int, 0),
    coalesce(jsonb_agg(jsonb_build_object(
        'idJornada',  '',
        'idPersonal', id_personal,
        'nombre',     nombre,
        'rol',        rol_final,
        'zona',       '',
        'appOrigen',  app_origen,
        'monto',      case when vetada then 0 else monto end,
        'fuente',     case when vetada then 'ELIMINADA' else 'AUTO_VENTA' end,
        'vetada',     vetada,
        'presente',   true,
        'liqEstado',  estado
      )), '[]'::jsonb)
  into v_gasto_personal, v_personas, v_personal_detalle
  from resuelto;

  with g as (
    select coalesce(g.monto,0)::numeric as monto,
           coalesce(nullif(g.categoria,''),'OTROS') as categoria,
           g.tipo,
           g.id_gasto, g.fecha, g.descripcion, g.comprobante, g.registrado_por
    from mos.gastos g
    where g.fecha >= (v_d::timestamp at time zone 'America/Lima') and g.fecha < ((v_d + 1)::timestamp at time zone 'America/Lima')
      -- [735] El sueldo NO puede entrar dos veces. Ya viene por v_gasto_personal (bruto, desde
      -- liquidaciones_dia y asignado al día que se trabajó). La fila JORNALES de mos.gastos es el
      -- COMPROBANTE DE CAJA del pago (neto de consumos, fechado el primer día liquidado): sirve
      -- para tesorería, no para el resultado. Sin este filtro, el día de pago los costos fijos se
      -- duplicaban y el punto de equilibrio salía inflado (5-ago: S/481.60 cuando eran S/240.80).
      and upper(coalesce(g.categoria,'')) <> 'JORNALES'
  )
  select
    coalesce(mos._r2(sum(monto)),0),
    coalesce(mos._r2(sum(monto) filter (where tipo = 'FIJO')),0),
    coalesce((select jsonb_object_agg(categoria, m)
              from (select categoria, mos._r2(sum(monto)) m from g group by categoria) q), '{}'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object(
                'idGasto',       id_gasto,
                'fecha',         fecha,
                'categoria',     categoria,
                'tipo',          tipo,
                'descripcion',   descripcion,
                'monto',         monto,
                'comprobante',   comprobante,
                'registradoPor', registrado_por
              )) from g), '[]'::jsonb)
  into v_gasto_otros, v_gastos_fijos, v_gastos_bycat, v_gastos_detalle
  from g;

  v_gasto_otros      := mos._r2(v_gasto_otros);
  v_gastos_fijos     := mos._r2(v_gastos_fijos);
  v_gastos_variables := mos._r2(v_gasto_otros - v_gastos_fijos);

  v_utilidad_bruta := mos._r2(v_ventas_netas - v_costo_total);
  v_total_gastos   := mos._r2(v_gasto_personal + v_gasto_otros);
  v_utilidad_neta  := mos._r2(v_utilidad_bruta - v_total_gastos);
  v_margen_bruto_pct := case when v_ventas_netas > 0 then mos._r2(v_utilidad_bruta / v_ventas_netas * 100) else 0 end;
  v_margen_neto_pct  := case when v_ventas_netas > 0 then mos._r2(v_utilidad_neta  / v_ventas_netas * 100) else 0 end;

  v_costos_fijos  := mos._r2(v_gasto_personal + v_gastos_fijos);
  v_margen_contrib := case when v_ventas_netas > 0 then (v_ventas_netas - v_costo_total) / v_ventas_netas else 0 end;
  if v_margen_contrib > 0 then
    v_break_even_ventas := mos._r2(v_costos_fijos / v_margen_contrib);
  else
    v_break_even_ventas := null;
  end if;
  v_break_even_pct := case
    when v_break_even_ventas is not null and v_ventas_netas > 0
    then mos._r2(least(v_break_even_ventas / v_ventas_netas * 100, 100))
    else 0 end;
  v_supera_be := (v_break_even_ventas is not null) and (v_ventas_netas >= v_break_even_ventas);

  v_data := jsonb_build_object(
    'fecha',              to_char(v_d, 'YYYY-MM-DD'),
    'ventasBrutas',       v_ventas_brutas,
    'ventasNetas',        v_ventas_netas,
    'tickets',            v_tickets,
    'anulados',           v_anulados_n,
    'creditos',           v_creditos_n,
    'ticketPromedio',     v_ticket_promedio,
    'cobrado',            v_ventas_netas,
    'cobradoEfectivo',    v_total_efectivo,
    'cobradoVirtual',     v_total_virtual,
    'creditoOtorgado',    mos._r2(v_porcobrar_monto + v_credito_monto),
    'byDoc',              v_bydoc,
    'byMetodo',           v_bymetodo,
    'detalleTickets',     v_detalle_tickets,
    'costoVentas',        v_costo_total,
    'costoVentasReal',    v_costo_real,
    'costoVentasEstimado',v_costo_estimado,
    'itemsVendidos',      v_items,
    'unidadesVendidas',   v_unidades,
    'skusDistintos',      v_skus_distintos,
    'productosSinCosto',  v_sin_costo,
    'cantidadEstimados',  v_cant_estimados,
    'margenPromedioPct',  v_margen_prom_pct,
    'defaultMargenUsado', v_margen,
    'detalleProductos',   v_detalle_productos,
    'utilidadBruta',      v_utilidad_bruta,
    'margenBrutoPct',     v_margen_bruto_pct,
    'gastoPersonal',      v_gasto_personal,
    'personalDetalle',    v_personal_detalle,
    'personas',           v_personas,
    'gastoOtros',         v_gasto_otros,
    'gastosFijos',        v_gastos_fijos,
    'gastosVariables',    v_gastos_variables,
    'gastosByCategoria',  v_gastos_bycat,
    'gastosDetalle',      v_gastos_detalle,
    'totalGastos',        v_total_gastos,
    'utilidadNeta',       v_utilidad_neta,
    'margenNetoPct',      v_margen_neto_pct,
    'costosFijos',        v_costos_fijos,
    'margenContribPct',   mos._r2(v_margen_contrib * 100),
    'breakEvenVentas',    v_break_even_ventas,
    'breakEvenPct',       v_break_even_pct,
    'superaBreakEven',    v_supera_be
  );

  begin
    select (valor)::timestamptz into v_hb from mos.config where clave = 'MOS_SYNC_HEARTBEAT' limit 1;
  exception when others then v_hb := null;
  end;
  begin
    select (valor)::int into v_ttl from mos.config where clave = 'MOS_SYNC_TTL_MIN' limit 1;
  exception when others then v_ttl := null;
  end;
  v_ttl := coalesce(v_ttl, 30);
  if v_ttl < 15   then v_ttl := 15;   end if;
  if v_ttl > 1440 then v_ttl := 1440; end if;
  v_fresh := (v_hb is not null) and (now() - v_hb < make_interval(mins => v_ttl));

  return jsonb_build_object('ok', true, 'data', v_data)
         || jsonb_build_object('_fresh', v_fresh, '_heartbeat', v_hb, '_now', now(), '_ttl_min', v_ttl);
end;
$function$;

-- ───────────── mos.cabina_semanal(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.cabina_semanal(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET work_mem TO '24MB'
AS $function$
-- [1057] perf: ventas por día/semana por rango sargable (misma semántica).
declare
  v_off   int  := coalesce(nullif(p->>'offset','')::int, 0);
  v_hoy   date := (now() at time zone 'America/Lima')::date;
  v_lun   date := (v_hoy - (extract(isodow from v_hoy)::int - 1)) + (v_off * 7);
  v_dom   date := v_lun + 6;
  v_fin   date := least(v_dom, v_hoy);
  v_fr jsonb; v_tr jsonb;
  v_acum numeric; v_util numeric; v_gastos numeric; v_rent numeric; v_com numeric; v_meta numeric; v_meta_dia numeric; v_equil numeric;
  v_dias jsonb; v_comtop jsonb; v_top jsonb; v_heat jsonb; v_zonas jsonb; v_repos numeric; v_cons int;
begin
  -- ═════ 💰 DINERO ═════
  v_fr := mos.finanzas_rango(to_char(v_lun,'YYYY-MM-DD'), to_char(v_fin,'YYYY-MM-DD'));
  v_acum   := coalesce((v_fr->'data'->'totales'->>'ventasNetas')::numeric, 0);
  v_util   := coalesce((v_fr->'data'->'totales'->>'utilidadNeta')::numeric, 0);
  v_gastos := coalesce((v_fr->'data'->'totales'->>'totalGastos')::numeric, 0);
  v_rent   := coalesce((v_fr->'data'->'totales'->>'margenBrutoPct')::numeric, 0);
  -- punto de equilibrio (break-even) de la semana = gastos ÷ ratio de margen bruto (venta que cubre costos)
  v_equil  := case when v_rent > 0 then round(v_gastos / (v_rent/100.0), 0) else null end;

  -- META REAL de la semana (completa lun..dom) y META AL DÍA (solo días transcurridos lun..v_fin, para el "ritmo")
  select coalesce(sum(mos._meta_zona(zz.id_zona, gs.d::date)), 0) into v_meta
    from mos.zonas zz cross join generate_series(v_lun, v_dom, interval '1 day') gs(d)
   where coalesce(zz.politica_json ? 'metaDiaria', false);
  select coalesce(sum(mos._meta_zona(zz.id_zona, gs.d::date)), 0) into v_meta_dia
    from mos.zonas zz cross join generate_series(v_lun, v_fin, interval '1 day') gs(d)
   where coalesce(zz.politica_json ? 'metaDiaria', false);

  -- días: venta real (de finanzas_rango) + meta real de ese día
  select jsonb_agg(jsonb_build_object(
      'fecha', to_char(gs.d,'YYYY-MM-DD'),
      'dow', trim(to_char(gs.d,'Dy')),
      'venta', coalesce((select (s->>'ventasNetas')::numeric from jsonb_array_elements(v_fr->'data'->'serie') s where s->>'fecha' = to_char(gs.d,'YYYY-MM-DD')), 0),
      'meta',  (select coalesce(sum(mos._meta_zona(zz.id_zona, gs.d::date)),0) from mos.zonas zz where zz.politica_json ? 'metaDiaria'),
      -- punto de equilibrio de ESE día: se toma el OFICIAL de finanzas_dia (breakEvenVentas),
      -- el mismo que muestra el módulo Finanzas y el drill. NO derivar de finanzas_rango: su
      -- gasto/planilla por día se calcula distinto y daba un break-even inflado (incongruente).
      'equil', case when gs.d > v_hoy then null
                    else (mos.finanzas_dia(to_char(gs.d,'YYYY-MM-DD'))->'data'->>'breakEvenVentas')::numeric end,
      -- venta por zona (bruta) para pintar la barra apilada Z-01/Z-02
      'vz', (select coalesce(jsonb_agg(x order by (x->>'zona')),'[]'::jsonb) from (
               select jsonb_build_object('zona', zona_id, 'venta', round(sum(total))) x
                 from me.ventas
                where fecha >= (gs.d::date::timestamp at time zone 'America/Lima') and fecha < ((gs.d::date + 1)::timestamp at time zone 'America/Lima')
                  and coalesce(zona_id,'') in ('ZONA-01','ZONA-02')
                  and upper(coalesce(forma_pago,'')) not like 'ANULADO%'
                group by zona_id) t),
      'futuro', gs.d > v_hoy
    ) order by gs.d) into v_dias
    from generate_series(v_lun, v_dom, interval '1 day') gs(d);

  -- comisiones de la semana + top personas (bono_meta = comisión por excedente sobre meta)
  select coalesce(sum(bono_meta),0) into v_com from mos.liquidaciones_dia where fecha between v_lun and v_fin;
  -- nombre legible: mos.personal → o extraer de la clave "MEX:NOMBRE|ZONA" → o el id crudo
  select coalesce(jsonb_agg(x order by (x->>'monto')::numeric desc), '[]'::jsonb) into v_comtop
    from ( select jsonb_build_object(
                    'nombre', initcap(lower(coalesce(
                       (select btrim(pe.nombre||' '||coalesce(pe.apellido,'')) from mos.personal pe where pe.id_personal = l.id_personal),
                       nullif(btrim(split_part(split_part(l.id_personal,':',2),'|',1)),''),
                       l.id_personal))),
                    'zona', nullif(split_part(l.id_personal,'|',2),''),
                    'monto', round(sum(l.bono_meta),2)) x
             from mos.liquidaciones_dia l
            where l.fecha between v_lun and v_fin and coalesce(l.bono_meta,0) > 0
            group by l.id_personal order by sum(l.bono_meta) desc limit 6 ) t;

  -- ═════ 📦 PRODUCTOS ═════
  select coalesce(jsonb_agg(x order by (x->>'u')::numeric desc), '[]'::jsonb) into v_top
    from ( select jsonb_build_object('nombre', max(dt.nombre), 'sku', dt.sku, 'u', round(sum(dt.cantidad),1)) x
             from me.ventas_detalle dt
             join me.ventas v on v.id_venta = dt.id_venta
            where v.fecha >= (v_lun::timestamp at time zone 'America/Lima') and v.fecha < ((v_fin + 1)::timestamp at time zone 'America/Lima')
              and coalesce(v.zona_id,'') in ('ZONA-01','ZONA-02')
              and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
              and upper(coalesce(v.estado_envio,'')) <> 'ANULADO'
              and nullif(btrim(coalesce(dt.sku,'')),'') is not null
            group by dt.sku order by sum(dt.cantidad) desc limit 7 ) t;

  select count(*) into v_cons from wh.considerados where estado = 'ACTIVO';

  -- reposición media: horas desde que se pidió hasta que se despachó (items ya despachados, últimas 3 sem)
  select round(avg(extract(epoch from ((it->>'tsDespacho')::timestamptz - (it->>'tsSolicitud')::timestamptz))/3600.0)::numeric, 1)
    into v_repos
    from wh.pickups pk cross join lateral jsonb_array_elements(coalesce(pk.items,'[]'::jsonb)) it
   where nullif(it->>'tsDespacho','') is not null and nullif(it->>'tsSolicitud','') is not null
     and (it->>'tsDespacho')::timestamptz > now() - interval '21 days'
     and (it->>'tsDespacho')::timestamptz >= (it->>'tsSolicitud')::timestamptz;

  -- ═════ 👥 PERSONAL — carga por hora × zona (tickets + venta) ═════
  select coalesce(jsonb_agg(jsonb_build_object('zona', zona, 'horas', horas) order by zona), '[]'::jsonb) into v_heat
    from ( select q.zona_id zona,
                  jsonb_agg(jsonb_build_object('h', q.hr, 'tk', q.tk, 'venta', q.vt) order by q.hr) horas
             from ( select v.zona_id,
                           extract(hour from (v.fecha at time zone 'America/Lima'))::int hr,
                           count(*) tk, round(sum(v.total)) vt
                      from me.ventas v
                     where v.fecha >= (v_lun::timestamp at time zone 'America/Lima') and v.fecha < ((v_fin + 1)::timestamp at time zone 'America/Lima')
                       and coalesce(v.zona_id,'') in ('ZONA-01','ZONA-02')
                       and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
                       and extract(hour from (v.fecha at time zone 'America/Lima')) between 7 and 19
                     group by 1,2 ) q
            group by q.zona_id ) t;

  -- ═════ 🗺️ ZONAS — estancados (bcg=PERRO) + stock por zona ═════
  select coalesce(jsonb_agg(jsonb_build_object(
           'zona', ze.zona_id, 'estancados', ze.perro, 'skus', ze.skus, 'stockU', coalesce(sz.u,0)
         ) order by ze.zona_id), '[]'::jsonb) into v_zonas
    from ( select zona_id, count(*) filter (where upper(coalesce(bcg,''))='PERRO') perro, count(*) skus
             from me.zona_esperado where zona_id in ('ZONA-01','ZONA-02') group by zona_id ) ze
    left join ( select zona_id, round(sum(cantidad)) u from me.stock_zonas
                 where zona_id in ('ZONA-01','ZONA-02') and cantidad between 0 and 1000000 group by zona_id ) sz
      on sz.zona_id = ze.zona_id;

  -- ═════ ⚖️ TRIBUTARIO (mes en curso) ═════
  v_tr := mos.trib_resumen_mes(jsonb_build_object('mes', extract(month from v_hoy)::int, 'anio', extract(year from v_hoy)::int));

  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'semana', jsonb_build_object('inicio', to_char(v_lun,'YYYY-MM-DD'), 'fin', to_char(v_dom,'YYYY-MM-DD'),
       'offset', v_off, 'esActual', (v_off = 0),
       'label', to_char(v_lun,'DD') || ' – ' || to_char(v_dom,'DD Mon')),
    'dinero', jsonb_build_object('dias', coalesce(v_dias,'[]'::jsonb), 'acumulado', v_acum, 'meta', v_meta,
       'metaAlDia', v_meta_dia, 'rentabilidad', v_rent, 'utilidad', v_util, 'gastos', v_gastos, 'comisiones', v_com,
       'equilibrio', v_equil, 'comisionesTop', v_comtop),
    'productos', jsonb_build_object('top', v_top, 'considerados', v_cons, 'reposHoras', v_repos, 'reposMeta', 2),
    'personal', jsonb_build_object('heat', v_heat),
    'zonas', v_zonas,
    'tributario', coalesce(v_tr->'data','{}'::jsonb) ));
end $function$;

select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('me','datos_turno'),('me','meta_progreso_zona'),('mos','resumen_todos_dia'),
                                  ('mos','eco_status'),('mos','finanzas_dia'),('mos','cabina_semanal'))
 order by 1;
