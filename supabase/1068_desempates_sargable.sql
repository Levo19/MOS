-- 1068 · perf · desempates estables + predicados de fecha sargables — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1068_generar.cjs desde pg_get_functiondef VIVO (2026-12-01 23:25 Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, volatilidad, SET statement_timeout y GRANTs (los ACL no se tocan).
--   mos.personal_dia_zona(jsonb)        : 10 predicado(s) (+2 bajo OR sin tocar) · 8 ORDER BY con desempate
--   mos.reporte_zona_productos(jsonb)   : 6 predicado(s) · 9 ORDER BY con desempate
-- Equivalencia de fechas: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'; 'between' análogo. Exacta en lógica de 3 valores.
-- Desempates: cada ORDER BY no único termina en la clave única de la fila (id_sesion, id_envasado, id_guia, id_venta,
--   id_producto, clave del group by). El CONTENIDO es el mismo multiconjunto; solo cambia (una vez) el orden de los
--   empates. Excepción: en distinct on / limit 1 / limit 150 el desempate elige la fila cuando hay un empate real
--   (antes la elegía el plan). Los consumidores (MOS app.js · Personal del día, reporte-zonas.html) no dependen de la
--   posición entre llamadas: pintan en el orden recibido o reordenan por valor en el cliente.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1068_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1068_rollback.sql (versiones vivas previas, verbatim)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── mos.personal_dia_zona(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.personal_dia_zona(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1068] perf: 10 predicados de día -> rango (la línea de me.presencia, bajo OR, no se toca) + desempates estables en 8 ORDER BY.
declare
  v_app  text := coalesce(me.jwt_app(),'');
  v_zona text := upper(nullif(btrim(coalesce(p->>'zona','')),''));
  v_fec  date := coalesce(nullif(p->>'fecha','')::date, (now() at time zone 'America/Lima')::date);
  v_meta int  := coalesce((p->>'meta')::int, 30);
  v_es_hoy boolean := (v_fec = (now() at time zone 'America/Lima')::date);
  v_out  jsonb;
begin
  if v_app not in ('MOS','mosExpress') and coalesce((nullif(current_setting('request.jwt.claims', true),'')::jsonb)->>'role','') <> 'service_role' then
    return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA');
  end if;
  if v_zona is null then return jsonb_build_object('ok',false,'error','zona requerida'); end if;

  if v_zona in ('ALMACEN','ALMACÉN','ALM') then
    with roster as (
      select distinct on (s.id_personal)
             s.id_personal,
             nullif(btrim(coalesce(pp.nombre,'') || ' ' || coalesce(pp.apellido,'')),'') nombre_disp,
             coalesce(nullif(btrim(pp.nombre),''), s.id_personal) nombre_first,
             initcap(coalesce(nullif(pp.rol,''),'Almacenero')) rol,
             nullif(left(coalesce(s.hora_inicio,''),5),'') hora_ini
        from wh.sesiones s
        left join mos.personal pp on pp.id_personal = s.id_personal
       where s.fecha_inicio >= ((v_fec)::timestamp at time zone 'America/Lima') and s.fecha_inicio < (((v_fec) + 1)::timestamp at time zone 'America/Lima')
         and upper(coalesce(pp.rol,'')) <> 'MASTER'
         and not (upper(coalesce(pp.rol,'')) = 'ADMIN' and coalesce(pp.app_origen,'') = 'MOS')
       order by s.id_personal, s.fecha_inicio desc, s.id_sesion desc
    ),
    aud as (
      select lower(btrim(a.usuario)) k,
             count(distinct a.cod_producto) n,
             jsonb_agg(distinct jsonb_build_object(
               'producto', coalesce(
                   (select pr.descripcion from mos.productos pr where pr.codigo_barra=a.cod_producto or pr.id_producto=a.cod_producto limit 1),
                   (select pr.descripcion from mos.equivalencias eq join mos.productos pr on pr.sku_base=eq.sku_base where eq.codigo_barra=a.cod_producto and coalesce(eq.activo,true)=true limit 1),
                   a.cod_producto),
               'sistema', a.stock_sistema, 'real', a.stock_fisico, 'diff', a.diferencia,
               'hora', to_char(coalesce(a.fecha_ejecucion,a.fecha_asignacion) at time zone 'America/Lima','HH24:MI'))) det
        from wh.auditorias a
       where coalesce(a.fecha_ejecucion, a.fecha_asignacion) >= ((v_fec)::timestamp at time zone 'America/Lima') and coalesce(a.fecha_ejecucion, a.fecha_asignacion) < (((v_fec) + 1)::timestamp at time zone 'America/Lima')
         and coalesce(nullif(btrim(a.usuario),''),'') <> ''
       group by lower(btrim(a.usuario))
    ),
    env as (
      select lower(btrim(e.usuario)) k,
             coalesce(sum(e.unidades_producidas),0) unid,
             round(avg(nullif(e.eficiencia_pct,0)))::int efic,
             jsonb_agg(jsonb_build_object(
               'producto', coalesce((select pr.descripcion from mos.productos pr where pr.codigo_barra=e.cod_producto_envasado or pr.codigo_barra=e.cod_producto_base limit 1), coalesce(e.cod_producto_envasado,e.cod_producto_base)),
               'esperadas', e.unidades_esperadas, 'producidas', e.unidades_producidas,
               'eficiencia', round(coalesce(e.eficiencia_pct,0))::int,
               'hora', to_char(e.fecha at time zone 'America/Lima','HH24:MI'),
               'colaborador', nullif(btrim(coalesce(e.colaborador,'')),'')) order by e.fecha, e.id_envasado) det
        from wh.envasados e
       where e.fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and e.fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and coalesce(nullif(btrim(e.usuario),''),'') <> ''
       group by lower(btrim(e.usuario))
    ),
    gui as (
      select lower(btrim(g.usuario)) k, count(*) n,
             jsonb_agg(jsonb_build_object(
               'id', g.id_guia,
               'tipo', g.tipo,
               'dir', case when g.tipo like 'INGRESO%' then 'in' else 'out' end,
               'hora', to_char(g.fecha at time zone 'America/Lima','HH24:MI'),
               'estado', g.estado, 'monto', g.monto_total,
               'doc', nullif(btrim(coalesce(g.numero_documento,'')),'')) order by g.fecha desc, g.id_guia desc) det
        from wh.guias g
       where g.fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and g.fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and coalesce(nullif(btrim(g.usuario),''),'') <> ''
       group by lower(btrim(g.usuario))
    )
    select jsonb_agg(jsonb_build_object(
      'idPersonal', r.id_personal,
      'nombre', coalesce(r.nombre_disp, r.nombre_first),
      'rol', r.rol,
      'horaInicio', r.hora_ini,
      'auditados', coalesce(a.n,0),
      'meta', v_meta,
      'conteoDetalle', coalesce(a.det,'[]'::jsonb),
      'rolKind','alm',
      'envasadoUnid', coalesce(e.unid,0),
      'eficiencia', coalesce(e.efic,0),
      'envasado', coalesce(e.det,'[]'::jsonb),
      'guiasN', coalesce(g.n,0),
      'guias', coalesce(g.det,'[]'::jsonb)
    ) order by coalesce(a.n,0) desc, coalesce(r.nombre_disp,r.nombre_first), r.id_personal)
    into v_out
    from roster r
    left join aud a on a.k = lower(btrim(coalesce(r.nombre_disp,''))) or a.k = lower(btrim(r.nombre_first))
    left join env e on e.k = lower(btrim(coalesce(r.nombre_disp,''))) or e.k = lower(btrim(r.nombre_first))
    left join gui g on g.k = lower(btrim(coalesce(r.nombre_disp,''))) or g.k = lower(btrim(r.nombre_first));

  else
    with roster0 as (
      select mp.id_personal, mp.nombre nombre_disp, lower(btrim(mp.nombre)) k, initcap(coalesce(nullif(mp.rol,''),'Vendedor')) rol
        from me.presencia mp
       where v_es_hoy and upper(coalesce(mp.zona,'')) = v_zona
         and lower(coalesce(mp.rol,'')) not in ('master','admin')
         and ( (mp.last_seen at time zone 'America/Lima')::date = v_fec or (mp.ingreso at time zone 'America/Lima')::date = v_fec )
      union all
      select null::text, x.vendedor, lower(btrim(x.vendedor)) k, 'Vendedor'
        from (
          select distinct vendedor from me.ventas
           where (not v_es_hoy) and fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and upper(coalesce(zona_id,''))=v_zona
             and upper(coalesce(forma_pago,'')) not like 'ANULADO%' and coalesce(nullif(btrim(vendedor),''),'')<>''
          union
          select distinct vendedor from me.auditorias
           where (not v_es_hoy) and fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and upper(coalesce(zona_id,''))=v_zona
             and coalesce(nullif(btrim(vendedor),''),'')<>''
        ) x
    ),
    roster as (
      select distinct on (k) k, id_personal, nombre_disp, rol
        from roster0 where coalesce(nullif(btrim(nombre_disp),''),'') <> '' order by k, id_personal nulls last, nombre_disp, rol
    ),
    aud as (
      select lower(btrim(a.vendedor)) k,
             count(distinct a.cod_barras) n,
             jsonb_agg(distinct jsonb_build_object(
               'producto', coalesce(
                   (select pr.descripcion from mos.productos pr where pr.codigo_barra=a.cod_barras limit 1),
                   (select pr.descripcion from mos.equivalencias eq join mos.productos pr on pr.sku_base=eq.sku_base where eq.codigo_barra=a.cod_barras and coalesce(eq.activo,true)=true limit 1),
                   a.cod_barras),
               'sistema', a.cant_sistema, 'real', a.cant_real, 'diff', a.diferencia,
               'hora', to_char(a.fecha at time zone 'America/Lima','HH24:MI'))) det
        from me.auditorias a
       where a.fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and a.fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and upper(coalesce(a.zona_id,'')) = v_zona
         and coalesce(nullif(btrim(a.vendedor),''),'') <> ''
       group by lower(btrim(a.vendedor))
    ),
    ven as (
      select lower(btrim(v.vendedor)) k,
             coalesce(sum(v.total),0) monto, count(*) tickets,
             count(distinct coalesce(nullif(btrim(v.cliente_nombre),''), v.cliente_doc, 'varios')) nclientes,
             (select jsonb_agg(jsonb_build_object(
                  'idVenta', t.id_venta,
                  'cliente', coalesce(nullif(btrim(t.cliente_nombre),''),'Cliente varios'),
                  'doc', nullif(btrim(coalesce(t.cliente_doc,'')),''),
                  'hora', to_char(t.fecha at time zone 'America/Lima','HH24:MI'),
                  'monto', t.total, 'forma', t.forma_pago, 'tipoDoc', t.tipo_doc,
                  'corr', nullif(btrim(coalesce(t.correlativo,'')),''),
                  'verif', exists(select 1 from mos.yapes_entrantes ye where ye.id_venta = t.id_venta and upper(coalesce(ye.estado,'')) = 'MATCHEADO')) order by t.fecha desc, t.id_venta desc)
                from (
                  select v2.id_venta, v2.fecha, v2.total, v2.forma_pago, v2.tipo_doc, v2.correlativo, v2.cliente_nombre, v2.cliente_doc
                    from me.ventas v2
                   where v2.vendedor = v.vendedor and v2.fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and v2.fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and upper(coalesce(v2.zona_id,''))=v_zona
                     and upper(coalesce(v2.forma_pago,'')) not like 'ANULADO%'
                   order by v2.fecha desc, v2.id_venta desc limit 150) t) det
        from me.ventas v
       where v.fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and v.fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and upper(coalesce(v.zona_id,'')) = v_zona
         and upper(coalesce(v.forma_pago,'')) not like 'ANULADO%'
         and coalesce(nullif(btrim(v.vendedor),''),'') <> ''
       group by v.vendedor
    ),
    gui as (
      select lower(btrim(g.usuario)) k, count(*) n,
             jsonb_agg(jsonb_build_object(
               'id', g.id_guia,
               'tipo', g.tipo,
               'dir', case when g.tipo like 'INGRESO%' then 'in' else 'out' end,
               'hora', to_char(g.fecha at time zone 'America/Lima','HH24:MI'),
               'estado', g.estado, 'monto', g.monto_total,
               'doc', nullif(btrim(coalesce(g.numero_documento,'')),'')) order by g.fecha desc, g.id_guia desc) det
        from wh.guias g
       where g.fecha >= ((v_fec)::timestamp at time zone 'America/Lima') and g.fecha < (((v_fec) + 1)::timestamp at time zone 'America/Lima') and coalesce(nullif(btrim(g.usuario),''),'') <> ''
       group by lower(btrim(g.usuario))
    )
    select jsonb_agg(jsonb_build_object(
      'idPersonal', coalesce(r.id_personal,''),
      'nombre', r.nombre_disp,
      'rol', r.rol,
      'auditados', coalesce(a.n,0),
      'meta', v_meta,
      'conteoDetalle', coalesce(a.det,'[]'::jsonb),
      'rolKind','zona',
      'vendido', coalesce(vn.monto,0),
      'tickets', coalesce(vn.tickets,0),
      'nclientes', coalesce(vn.nclientes,0),
      'ventas', coalesce(vn.det,'[]'::jsonb),
      'guiasN', coalesce(g.n,0),
      'guias', coalesce(g.det,'[]'::jsonb)
    ) order by coalesce(vn.monto,0) desc, r.nombre_disp)
    into v_out
    from roster r
    left join aud a on a.k = r.k
    left join ven vn on vn.k = r.k
    left join gui g on g.k = r.k;
  end if;

  return jsonb_build_object('ok',true,'zona',v_zona,'fecha',v_fec,'meta',v_meta,'esHoy',v_es_hoy,
    'personal', coalesce(v_out,'[]'::jsonb));
end; $function$;

-- ───────────── mos.reporte_zona_productos(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.reporte_zona_productos(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '25s'
AS $function$
-- [1068] perf: 6 predicados de rango -> sargables + desempates estables en 9 ORDER BY (3 limit 1 de catálogo, personal, vendedores, padres, hijos).
declare
  v_hoy   date := (now() at time zone 'America/Lima')::date;
  v_dias  int  := least(greatest(coalesce(nullif(p->>'dias','')::int, 1), 1), 62);
  v_desde date;
  v_zona  text := upper(coalesce(nullif(btrim(p->>'zona'),''), 'TODAS'));
  v_vend jsonb; v_alm jsonb; v_res jsonb; v_diario jsonb; v_padres jsonb; v_pers jsonb; v_cajas jsonb;
begin
  if coalesce(me.jwt_app(), '') <> 'MOS' then
    return jsonb_build_object('ok', false, 'error', 'NO_AUTORIZADO');
  end if;
  v_desde := v_hoy - (v_dias - 1);
  drop table if exists _rzp;

  create temp table _rzp on commit drop as
  with lin as (
    select coalesce(v.zona_id,'SIN_ZONA') zona,
           (v.fecha at time zone 'America/Lima')::date dia,
           v.id_venta, upper(btrim(coalesce(v.vendedor,''))) vend, d.nombre, d.cod_barras, d.sku, d.cantidad,
           coalesce(d.subtotal, d.cantidad*d.precio) rev,
           upper(coalesce(d.unidad_medida,'')) in ('KGM','KG','LTR','L','MTR','M','GR','GMS','G') peso
      from me.ventas v
      join me.ventas_detalle d on d.id_venta = v.id_venta
     where coalesce(v.forma_pago,'') not like 'ANULADO%'
       and v.fecha >= ((v_desde)::timestamp at time zone 'America/Lima') and v.fecha < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
       and (v_zona = 'TODAS' or v.zona_id = v_zona)
       and coalesce(v.zona_id,'') <> 'ZONA_MOCK_FALLBACK'
  )
  select l.*, pr.codigo_barra pcod, pr.descripcion pdesc, pr.tipo_producto::text tipo,
         coalesce(pr.precio_costo,0) costo_propio,
         rt.root_sku, rt.f,
         ro.codigo_barra rcod, ro.descripcion rdesc, ro.unidad_medida rum, coalesce(ro.precio_costo,0) rcosto
    from lin l
    -- producto vendido: código de barras → sku → equivalencia (canónico de su grupo)
    left join lateral (
      select p2.* from mos.productos p2
       where p2.codigo_barra = l.cod_barras or p2.id_producto = l.sku
          or (p2.sku_base = (select e.sku_base from mos.equivalencias e
                              where e.codigo_barra = l.cod_barras and coalesce(e.activo,true) limit 1)
              and coalesce(nullif(p2.factor_conversion,0),1) = 1)
       order by (p2.codigo_barra = l.cod_barras) desc, (p2.id_producto = l.sku) desc,
                (p2.tipo_producto::text = 'CANONICO') desc, p2.created_at desc nulls last, p2.id_producto desc
       limit 1
    ) pr on true
    -- miembro factor 1 del grupo (para presentaciones colgadas de un derivado)
    left join lateral (
      select g.* from mos.productos g
       where g.sku_base = pr.sku_base and coalesce(nullif(g.factor_conversion,0),1) = 1
       order by (g.tipo_producto::text = 'CANONICO') desc, g.codigo_barra, g.id_producto limit 1
    ) gm on pr.tipo_producto::text = 'PRESENTACION'
    -- raíz (padre) + fracción del hijo respecto a la unidad del padre
    left join lateral (
      select case
               when pr.id_producto is null then null
               when pr.tipo_producto::text = 'DERIVADO' and nullif(btrim(pr.codigo_producto_base),'') is not null
                 then pr.codigo_producto_base
               when pr.tipo_producto::text = 'PRESENTACION' and gm.tipo_producto::text = 'DERIVADO'
                    and nullif(btrim(gm.codigo_producto_base),'') is not null
                 then gm.codigo_producto_base
               else pr.sku_base end root_sku,
             case
               when pr.id_producto is null then 1
               /* venta por peso: la cantidad ya está en kg/l del padre */
               when l.peso then 1
               when pr.tipo_producto::text = 'DERIVADO'
                 then coalesce(nullif(pr.factor_conversion_base,0),1)
               when pr.tipo_producto::text = 'PRESENTACION' and gm.tipo_producto::text = 'DERIVADO'
                 then coalesce(nullif(pr.factor_conversion,0),1) * coalesce(nullif(gm.factor_conversion_base,0),1)
               else coalesce(nullif(pr.factor_conversion,0),1) end f
    ) rt on true
    left join lateral (
      select r.* from mos.productos r
       where r.sku_base = rt.root_sku and coalesce(nullif(r.factor_conversion,0),1) = 1
       order by (r.tipo_producto::text = 'CANONICO') desc,
                (coalesce(nullif(btrim(r.codigo_producto_base),''),'') = '') desc, r.codigo_barra, r.id_producto
       limit 1
    ) ro on true;

  alter table _rzp add column origen text, add column costo numeric;
  /* QA: un costo solo vale si es menor que el precio unitario de esa venta; si no, es dato dudoso
     del catálogo (costo de bulto, etc.) → se estima al 15% y se marca DUDOSO para corregirlo. */
  update _rzp set
    origen = case when costo_propio > 0 and not (peso and tipo = 'PRESENTACION')
                    then case when cantidad > 0 and costo_propio < rev / cantidad then 'REAL' else 'DUDOSO' end
                  when rcosto > 0
                    then case when cantidad > 0 and rcosto * f < rev / cantidad then 'PADRE' else 'DUDOSO' end
                  else 'EST' end
   where true;
  update _rzp set costo = case origen
    when 'REAL'  then cantidad * costo_propio
    when 'PADRE' then cantidad * f * rcosto
    else rev * 0.85 end
   where true;

  -- resumen
  select jsonb_build_object(
      'venta', round(coalesce(sum(rev),0),2),
      'costo', round(coalesce(sum(costo),0),2),
      'utilidad', round(coalesce(sum(rev-costo),0),2),
      'tickets', count(distinct id_venta),
      'ventaConCosto', round(coalesce(sum(rev) filter (where origen in ('REAL','PADRE')),0),2),
      'ventaDudosa', round(coalesce(sum(rev) filter (where origen = 'DUDOSO'),0),2))
    into v_res from _rzp;

  -- personal (bruto, sin vetadas) por persona
  select coalesce(jsonb_agg(x order by (x->>'total')::numeric desc, q.z, q.k), '[]'::jsonb) into v_pers from (
    select jsonb_build_object('nombre', max(l.nombre), 'rol', max(l.rol), 'zona', l.zona,
             'dias', count(distinct (l.fecha at time zone 'America/Lima')::date),
             'base', round(sum(coalesce(l.monto_base,0)),2),
             'extras', round(sum(coalesce(l.total_dia,0) - coalesce(l.monto_base,0)),2),
             'total', round(sum(coalesce(l.total_dia,0)),2),
             'pendiente', bool_or(coalesce(l.estado,'') <> 'PAGADA')) x, l.zona z, coalesce(nullif(l.id_personal,''), l.nombre) k
      from mos.liquidaciones_dia l
     where l.fecha >= ((v_desde)::timestamp at time zone 'America/Lima') and l.fecha < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
       and coalesce(l.estado,'') <> 'VETADA'
       and l.zona like 'ZONA-%'
       and (v_zona = 'TODAS' or l.zona = v_zona)
     group by coalesce(nullif(l.id_personal,''), l.nombre), l.zona) q;

  /* QA: el personal sin zona (almacén) no se carga a ninguna zona; se informa aparte */
  select jsonb_build_object('total', round(coalesce(sum(coalesce(l.total_dia,0)),0),2),
           'personas', count(distinct coalesce(nullif(l.id_personal,''), l.nombre)))
    into v_alm
    from mos.liquidaciones_dia l
   where l.fecha >= ((v_desde)::timestamp at time zone 'America/Lima') and l.fecha < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
     and coalesce(l.estado,'') <> 'VETADA'
     and coalesce(l.zona,'') not like 'ZONA-%';

  /* vendedores: ventas por ticket (nombre exacto) ⟗ liquidaciones (pago bruto, sin vetadas) por zona+día */
  select coalesce(jsonb_agg(x order by (x->>'venta')::numeric desc, q.z, q.k), '[]'::jsonb) into v_vend from (
    select jsonb_build_object(
             'nombre', coalesce(max(j.nombre), j.vend), 'zona', j.zona,
             'rol', coalesce(max(j.rol), 'SIN_FICHA'),
             'dias', count(*) filter (where j.pago is not null),
             'diasVenta', count(*) filter (where coalesce(j.venta,0) > 0),
             'pago', round(coalesce(sum(j.pago),0),2),
             'venta', round(coalesce(sum(j.venta),0),2),
             'utilidad', round(coalesce(sum(j.uti),0),2),
             'tickets', coalesce(sum(j.tk),0),
             'dd', jsonb_agg(jsonb_build_array(j.dia, round(coalesce(j.venta,0),2), round(coalesce(j.uti,0),2),
                                               case when j.pago is null then null else round(j.pago,2) end) order by j.dia)) x, j.zona z, j.vend k
      from (
        select coalesce(a.zona, b.zona) zona, coalesce(a.dia, b.dia) dia, coalesce(a.vend, b.vend) vend,
               b.nombre, b.rol, b.pago, a.venta, a.uti, a.tk
          from (select zona, dia, vend, sum(rev) venta, sum(rev-costo) uti, count(distinct id_venta) tk
                  from _rzp where vend <> '' and zona like 'ZONA-%' group by 1,2,3) a
          full join (
                select l.zona, (l.fecha at time zone 'America/Lima')::date dia, upper(btrim(l.nombre)) vend,
                       max(l.nombre) nombre, max(l.rol) rol, sum(coalesce(l.total_dia,0)) pago
                  from mos.liquidaciones_dia l
                 where l.fecha >= ((v_desde)::timestamp at time zone 'America/Lima') and l.fecha < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
                   and coalesce(l.estado,'') <> 'VETADA'
                   and l.zona like 'ZONA-%'
                   and (v_zona = 'TODAS' or l.zona = v_zona)
                 group by 1,2,3) b
            on a.zona = b.zona and a.dia = b.dia and a.vend = b.vend
      ) j
     group by j.vend, j.zona) q;

  -- serie diaria: venta, utilidad, personal
  select coalesce(jsonb_agg(x order by x->>'dia'), '[]'::jsonb) into v_diario from (
    select jsonb_build_object('dia', g.dia,
             'venta', round(coalesce(s.venta,0),2), 'utilidad', round(coalesce(s.uti,0),2),
             'personal', round(coalesce(pp.pers,0),2)) x
      from generate_series(v_desde, v_hoy, interval '1 day') gs(d)
      cross join lateral (select gs.d::date dia) g
      left join (select dia, sum(rev) venta, sum(rev-costo) uti from _rzp group by dia) s on s.dia = g.dia
      left join (select (l.fecha at time zone 'America/Lima')::date dia, sum(coalesce(l.total_dia,0)) pers
                   from mos.liquidaciones_dia l
                  where coalesce(l.estado,'') <> 'VETADA' and l.zona like 'ZONA-%'
                    and (v_zona = 'TODAS' or l.zona = v_zona)
                    and l.fecha >= ((v_desde)::timestamp at time zone 'America/Lima') and l.fecha < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
                  group by 1) pp on pp.dia = g.dia) q;

  -- padres con sus hijos (2 niveles: hijo → padre, una sola pasada)
  select coalesce(jsonb_agg(x order by (x->>'venta')::numeric desc, x->>'cod'), '[]'::jsonb) into v_padres from (
    select jsonb_build_object(
             'cod', pk, 'nombre', max(pnombre), 'um', max(pum), 'costoPadre', max(rcosto),
             'cantBase', round(sum(cant_base)::numeric,3),
             'venta', round(sum(venta),2), 'costo', round(sum(costo),2), 'utilidad', round(sum(venta-costo),2),
             'origen', case when bool_or(origen='DUDOSO') then 'DUDOSO'
                            when bool_and(origen='EST') then 'EST' when bool_or(origen='EST') then 'MIXTO' else 'REAL' end,
             'hijos', jsonb_agg(jsonb_build_object('cod', hcod, 'nombre', hnombre, 'tipo', tipo,
                       'fraccion', f, 'cant', round(cant::numeric,3),
                       'precio', round(venta/nullif(cant,0),2), 'costoUnit', round(costo/nullif(cant,0),2),
                       'venta', round(venta,2), 'costo', round(costo,2), 'utilidad', round(venta-costo,2),
                       'origen', origen, 'peso', peso) order by venta desc, hcod)) x
      from (
        select coalesce(rcod, pcod, cod_barras, nombre) pk,
               max(coalesce(rdesc, pdesc, nombre)) pnombre, max(coalesce(rum,'NIU')) pum, max(rcosto) rcosto,
               coalesce(pcod, cod_barras, nombre) hcod, max(coalesce(pdesc, nombre)) hnombre, max(tipo) tipo,
               max(f) f, sum(cantidad) cant, sum(cantidad*f) cant_base, sum(rev) venta, sum(costo) costo,
               case when bool_or(origen='DUDOSO') then 'DUDOSO'
                    when bool_and(origen='EST') then 'EST' when bool_or(origen='EST') then 'MIXTO'
                    when bool_or(origen='PADRE') then 'PADRE' else 'REAL' end origen,
               bool_or(peso) peso
          from _rzp group by 1, 5) h
     group by pk) q;

  -- cajas del período (cerradas / abiertas) para el aviso "hoy en vivo"
  select jsonb_build_object(
           'cerradas', count(*) filter (where upper(coalesce(c.estado,'')) like 'CERRAD%'),
           'abiertas', count(*) filter (where upper(coalesce(c.estado,'')) not like 'CERRAD%'))
    into v_cajas
    from me.cajas c
   where c.fecha_apertura >= ((v_desde)::timestamp at time zone 'America/Lima') and c.fecha_apertura < (((v_hoy) + 1)::timestamp at time zone 'America/Lima')
     and (v_zona = 'TODAS' or c.zona_id = v_zona)
     and coalesce(c.zona_id,'') like 'ZONA-%';

  return jsonb_build_object('ok', true, 'zona', v_zona, 'dias', v_dias, 'desde', v_desde, 'hasta', v_hoy,
    'resumen', v_res || jsonb_build_object('personal',
        coalesce((select round(sum((x->>'total')::numeric),2) from jsonb_array_elements(v_pers) x),0)),
    'diario', v_diario, 'padres', v_padres, 'personal', v_pers, 'vendedores', v_vend, 'almacen', v_alm, 'cajas', v_cajas,
    'generado', to_char(now() at time zone 'America/Lima','YYYY-MM-DD HH24:MI'));
end; $function$;

select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('mos','personal_dia_zona'),('mos','reporte_zona_productos'))
 order by 1;
