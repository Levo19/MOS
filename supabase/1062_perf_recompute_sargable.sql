-- 1062 · TANDA A2 (perf · DINERO/LIQUIDACIONES) · recompute de liquidaciones con predicados sargables — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1062_generar.cjs desde pg_get_functiondef VIVO (2026-12-01 22:29 Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, volatilidad y GRANTs (los ACL no se tocan).
-- Cambios (solo planificación; NINGÚN cálculo de dinero cambia, ninguna firma cambia):
--   mos.recomputar_zona_dia        : filas de liquidaciones_dia del día -> rango (ix_mos_liqdia_fecha)
--   mos.recomputar_dia             : envasados x3, wh.auditorias (coalesce), me.ventas fallback de zona, me.auditorias -> rango
--   mos._venta_cobrada_persona_dia : me.ventas del día -> rango (ix_me_ventas_fecha / ix_me_ventas_fecha_zona)
--   mos._venta_cobrada_zona        : me.ventas del día -> rango
-- Equivalencia: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'   (todas las columnas son timestamptz; exacta).
--               p_dia/v_dia null: antes '= null' (0 filas) y ahora '>= null' (0 filas): idéntico.
-- NO incluido (a propósito): calcular la venta de zona una sola vez por zona-día. recomputar_dia lee la venta
--   DESPUÉS de tomar el FOR UPDATE de la fila; precalcularla antes del lock rompería la autocorrección ante dos
--   ventas concurrentes de la misma zona (ver informe A2).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1062_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1062_rollback.sql (versiones vivas previas, verbatim)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── mos.recomputar_zona_dia(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.recomputar_zona_dia(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1062] perf: filas del día por rango sargable sobre liquidaciones_dia.fecha (misma semántica).
declare
  v_zona    text := btrim(coalesce(p->>'zona',''));
  v_fecha_s text := nullif(btrim(coalesce(p->>'fecha','')), '');
  v_dia     date;
  v_n int := 0;
  rec record;
begin
  if coalesce((select valor from mos.config where clave='MOS_ACCESOS_DIRECTO' limit 1),'0') <> '1' then
    return jsonb_build_object('ok',false,'error','MOS_ACCESOS_DIRECTO_OFF');
  end if;
  if v_fecha_s is null then return jsonb_build_object('ok',false,'error','fecha requerida'); end if;
  begin v_dia := v_fecha_s::date; exception when others then v_dia := (now() at time zone 'America/Lima')::date; end;

  for rec in
    select id_personal from mos.liquidaciones_dia
     where fecha >= (v_dia::timestamp at time zone 'America/Lima') and fecha < ((v_dia + 1)::timestamp at time zone 'America/Lima')
       and coalesce(zona,'') = v_zona
       and upper(coalesce(rol,'')) in ('CAJERO','VENDEDOR')
  loop
    perform mos.recomputar_dia(jsonb_build_object('idPersonal',rec.id_personal,'fecha',v_fecha_s));
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('ok',true,'zona',v_zona,'fecha',v_dia,'recalculadas',v_n);
end;
$function$;

-- ───────────── mos.recomputar_dia(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.recomputar_dia(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1062] perf: los 6 predicados de día por rango sargable (envasados x3, auditorías WH, ventas fallback, auditorías ME). Ningún cálculo de dinero cambia.
declare
  v_idp     text := nullif(btrim(coalesce(p->>'idPersonal','')), '');
  v_fecha_s text := nullif(btrim(coalesce(p->>'fecha','')), '');
  v_id_dia  text;
  v_dia     date;
  r         mos.liquidaciones_dia%rowtype;
  v_rol     text;
  v_nomfull text;
  v_zona    text;
  v_fijo    numeric;
  v_tarifa  numeric;
  v_prod    numeric := 0;
  v_pagoenv numeric := 0;
  -- [418] 🤝 colaborativo
  v_unid_cr numeric := 0;  v_pago_cr numeric := 0;   -- registros donde SOY creador con colaborador
  v_unid_in numeric := 0;  v_pago_in numeric := 0;   -- registros donde SOY el colaborador invitado
  v_envcolab  numeric := 0;
  v_pagocolab numeric := 0;
  v_vcob    numeric := 0;
  v_vzona   numeric := 0;
  v_meta    numeric := 0;
  v_pct     numeric := 0;
  v_pool    numeric := 0;
  v_bono    numeric := 0;
  v_prog    numeric := 0;
  v_aud     numeric := 0;
  v_metaaud numeric;
  v_total   numeric;
begin
  if coalesce((select valor from mos.config where clave='MOS_ACCESOS_DIRECTO' limit 1),'0') <> '1' then
    return jsonb_build_object('ok',false,'error','MOS_ACCESOS_DIRECTO_OFF');
  end if;
  if v_idp is null or v_fecha_s is null then
    return jsonb_build_object('ok',false,'error','idPersonal y fecha requeridos');
  end if;
  v_id_dia := mos._liqdia_key(v_idp, v_fecha_s);
  begin v_dia := v_fecha_s::date; exception when others then v_dia := (now() at time zone 'America/Lima')::date; end;

  select * into r from mos.liquidaciones_dia where id_dia = v_id_dia for update;
  if not found then return jsonb_build_object('ok',false,'error','NO_EXISTE','skipped',true); end if;

  -- [500x C1] NO recomputar el dinero de una fila PAGADA o VETADA: el monto está SELLADO
  -- (pagado o retenido). Sin esto, una venta tardía disparaba el trigger → reescribía
  -- total_dia/bono_meta de una fila ya pagada/vetada (el número se movía bajo el sello).
  if upper(coalesce(r.estado,'PENDIENTE')) in ('PAGADA','VETADA') then
    return jsonb_build_object('ok',true,'skipped','ESTADO_'||upper(coalesce(r.estado,'')));
  end if;

  v_rol := upper(coalesce(r.rol,''));
  if v_rol in ('MASTER','ADMIN','ADMINISTRADOR') then
    return jsonb_build_object('ok',true,'skipped','ROL_BLOQUEADO');
  end if;

  v_zona    := coalesce(r.zona,'');
  v_fijo    := mos._fijo_personal(v_idp, v_rol, v_zona, v_dia);   -- [846] base de la zona, vigente ese día
  v_tarifa  := coalesce(mos._numn((select valor from mos.config where clave='tarifa_envasado' limit 1)),0.10);
  v_metaaud := coalesce(mos._numn((select valor from mos.config where clave='evalMetaAuditorias' limit 1)),0);
  -- nombre canónico: persona real (nombre+apellido) o el nombre de la fila (temporal ME)
  v_nomfull := coalesce((select btrim(nombre||' '||coalesce(apellido,'')) from mos.personal where id_personal = v_idp limit 1),
                        r.nombre);

  if v_rol in ('ENVASADOR','ALMACENERO') then
    -- pago por envasado PROPIO: unidades producidas (no anuladas, SIN colaborador) × tarifa
    select coalesce(sum(unidades_producidas),0) into v_prod
      from wh.envasados
     where fecha >= (v_dia::timestamp at time zone 'America/Lima') and fecha < ((v_dia + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(estado,'')) <> 'ANULADO'
       and mos._norm_nom(usuario) = mos._norm_nom(v_nomfull)
       and btrim(coalesce(colaborador,'')) = '';
    -- [418] 🤝 como CREADOR: cobro total − mitad_redondeada del invitado (por registro,
    -- el creador absorbe el céntimo impar → la suma de ambos SIEMPRE = unid × tarifa)
    select coalesce(sum(round(unidades_producidas * v_tarifa, 2) - round(unidades_producidas * v_tarifa / 2, 2)),0),
           coalesce(sum(unidades_producidas),0)
      into v_pago_cr, v_unid_cr
      from wh.envasados
     where fecha >= (v_dia::timestamp at time zone 'America/Lima') and fecha < ((v_dia + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(estado,'')) <> 'ANULADO'
       and mos._norm_nom(usuario) = mos._norm_nom(v_nomfull)
       and btrim(coalesce(colaborador,'')) <> '';
    -- [418] 🤝 como INVITADO: mitad redondeada por registro
    select coalesce(sum(round(unidades_producidas * v_tarifa / 2, 2)),0),
           coalesce(sum(unidades_producidas),0)
      into v_pago_in, v_unid_in
      from wh.envasados
     where fecha >= (v_dia::timestamp at time zone 'America/Lima') and fecha < ((v_dia + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(estado,'')) <> 'ANULADO'
       and btrim(coalesce(colaborador,'')) <> ''
       and mos._norm_nom(colaborador) = mos._norm_nom(v_nomfull);
    v_envcolab  := coalesce(v_unid_cr,0) + coalesce(v_unid_in,0);
    v_pagocolab := round(coalesce(v_pago_cr,0) + coalesce(v_pago_in,0), 2);
    v_pagoenv := round(coalesce(v_prod,0) * v_tarifa, 2) + v_pagocolab;
    v_bono := 0;
    -- auditorías ejecutadas en almacén
    select count(*) into v_aud from wh.auditorias
     where coalesce(fecha_ejecucion, fecha_asignacion) >= (v_dia::timestamp at time zone 'America/Lima')
       and coalesce(fecha_ejecucion, fecha_asignacion) < ((v_dia + 1)::timestamp at time zone 'America/Lima')
       and upper(coalesce(estado,'')) in ('EJECUTADA','COMPLETADA','OK')
       and mos._norm_nom(usuario) = mos._norm_nom(v_nomfull);

  elsif v_rol in ('CAJERO','VENDEDOR') then
    -- [ext · identidad NOMBRE|ZONA] La fila YA ES por zona (Sergio|ZONA-01 vs Sergio|ZONA-02)
    -- → se usa r.zona directo, cada fila cobra su zona. FALLBACK (filas viejas MEX:nombre sin
    -- zona o pulso vacío): derivar la zona dominante de me.ventas (con tiebreaker H1).
    v_zona := nullif(btrim(coalesce(r.zona,'')), '');
    if v_zona is null then
      select v.zona_id into v_zona
        from me.ventas v
       where v.fecha >= (v_dia::timestamp at time zone 'America/Lima') and v.fecha < ((v_dia + 1)::timestamp at time zone 'America/Lima')
         and mos._norm_nom(v.vendedor) = mos._norm_nom(v_nomfull)
         and v.forma_pago ~* '^(efectivo|virtual|mixto)'
         and coalesce(v.zona_id,'') <> ''
       group by v.zona_id order by sum(v.total) desc, v.zona_id asc limit 1;
    end if;
    v_zona := coalesce(v_zona, '');
    -- comisión 5% del excedente de zona, proporcional a lo cobrado por la persona
    v_vcob  := mos._venta_cobrada_persona_dia(r.id_dia, v_nomfull, v_zona, v_dia);   -- [733] equipo + nombre exacto
    v_vzona := mos._venta_cobrada_zona(v_zona, v_dia);
    v_meta  := mos._meta_zona(v_zona, v_dia);   -- [730] la política que regía ESE día
    v_pct   := mos._comision_pct(v_zona, v_dia);
    v_pool  := round(greatest(0::numeric, v_vzona - v_meta) * v_pct / 100.0, 2);
    v_bono  := case when v_vzona > 0 then round(v_pool * (v_vcob / v_vzona), 2) else 0 end;
    v_prog  := case when v_meta > 0 then round(v_vcob / v_meta * 100, 1) else 0 end;
    v_pagoenv := 0; v_prod := 0;
    -- auditorías de ventas (ME) ejecutadas
    select count(*) into v_aud from me.auditorias
     where fecha >= (v_dia::timestamp at time zone 'America/Lima') and fecha < ((v_dia + 1)::timestamp at time zone 'America/Lima')
       and mos._norm_nom(vendedor) = mos._norm_nom(v_nomfull);
  else
    v_pagoenv := 0; v_bono := 0;
  end if;

  -- total preservando lo manual (bonificacion/sancion ya en la fila)
  v_total := mos._liqdia_total(v_fijo, v_pagoenv, v_bono, coalesce(r.bonificacion,0), coalesce(r.sancion,0));

  update mos.liquidaciones_dia set
      monto_base          = v_fijo,
      pago_envasado       = v_pagoenv,
      bono_meta           = v_bono,
      tarifa_envasado     = v_tarifa,
      productos_envasados = coalesce(v_prod,0),
      envasados_colab     = coalesce(v_envcolab,0),
      pago_envasado_colab = coalesce(v_pagocolab,0),
      venta_cobrada       = coalesce(v_vcob,0),
      venta_zona          = coalesce(v_vzona,0),
      meta_zona           = coalesce(v_meta,0),
      progreso_venta_pct  = coalesce(v_prog,0),
      auditorias_hechas   = coalesce(v_aud,0),
      meta_auditorias     = case when v_metaaud > 0 then v_metaaud else meta_auditorias end,
      cumplio_auditorias  = (coalesce(v_aud,0) >= case when v_metaaud>0 then v_metaaud else coalesce(meta_auditorias,0) end),
      -- persiste la zona derivada (cajero/vendedor); no blanquea una zona existente
      zona                = coalesce(nullif(btrim(coalesce(v_zona,'')), ''), zona),
      total_dia           = v_total,
      ts_actualizado      = now()
    where id_dia = v_id_dia;

  return jsonb_build_object('ok',true,'idDia',v_id_dia,'rol',v_rol,
    'montoBase',v_fijo,'pagoEnvasado',v_pagoenv,'bonoMeta',v_bono,
    'envasadosColab',v_envcolab,'pagoEnvasadoColab',v_pagocolab,
    'ventaCobrada',v_vcob,'ventaZona',v_vzona,'auditorias',v_aud,'totalDia',v_total);
end;
$function$;

-- ───────────── mos._venta_cobrada_persona_dia(text, text, text, date) ─────────────
CREATE OR REPLACE FUNCTION mos._venta_cobrada_persona_dia(p_id_dia text, p_nombre text, p_zona text, p_dia date)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
-- [1062] perf: día por rango sargable sobre me.ventas.fecha (usa ix_me_ventas_fecha_zona). Misma suma.
  -- [733] La venta de cada quien se atribuye por EQUIPO + NOMBRE EXACTO.
  --  · equipo: los dispositivos de esa persona-día (mos.accesos_dispositivos) → cubre la
  --    EXTENSIÓN DE DISPOSITIVO: dos equipos de la misma persona suman en una sola tarjeta.
  --  · nombre exacto (con tildes, sin _norm_nom): "Jesús" y "Jesus" son DOS personas distintas.
  --    Antes _norm_nom los fusionaba y CADA UNO se llevaba la venta del otro → la comisión de la
  --    zona se habría pagado dos veces completa el día que se alcance la meta.
  --  · los equipos se comparten entre turnos (536 casos en 30 días), por eso exige AMBAS cosas.
  --  · si esa persona-día no tiene equipos registrados, cae a solo-nombre (datos viejos).
  select coalesce(sum(v.total),0)::numeric
    from me.ventas v
   where v.fecha >= (p_dia::timestamp at time zone 'America/Lima') and v.fecha < ((p_dia + 1)::timestamp at time zone 'America/Lima')
     and upper(btrim(coalesce(v.zona_id,''))) = upper(btrim(coalesce(p_zona,'')))
     and v.forma_pago ~* '^(efectivo|virtual|mixto)'
     and upper(btrim(coalesce(v.vendedor,''))) = upper(btrim(coalesce(p_nombre,'')))
     and (
          not exists (select 1 from mos.accesos_dispositivos a where a.id_dia = p_id_dia)
          or v.dispositivo_id in (select a.device_id from mos.accesos_dispositivos a where a.id_dia = p_id_dia)
     );
$function$;

-- ───────────── mos._venta_cobrada_zona(text, date) ─────────────
CREATE OR REPLACE FUNCTION mos._venta_cobrada_zona(p_zona text, p_dia date)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
-- [1062] perf: día por rango sargable sobre me.ventas.fecha (usa ix_me_ventas_fecha_zona). Misma suma.
  select coalesce(sum(v.total),0)::numeric
    from me.ventas v
   where v.fecha >= (p_dia::timestamp at time zone 'America/Lima') and v.fecha < ((p_dia + 1)::timestamp at time zone 'America/Lima')
     and upper(btrim(coalesce(v.zona_id,''))) = upper(btrim(coalesce(p_zona,'')))
     and v.forma_pago ~* '^(efectivo|virtual|mixto)';
$function$;

select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('mos','recomputar_zona_dia'),('mos','recomputar_dia'),
                                  ('mos','_venta_cobrada_persona_dia'),('mos','_venta_cobrada_zona'))
 order by 1;
