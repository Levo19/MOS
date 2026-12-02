-- 1063 · TANDA A2 (perf) · throttle de escrituras de presencia — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1063_generar.cjs desde pg_get_functiondef VIVO (2026-12-01 22:45 Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path y GRANTs.
-- Cambios (NINGÚN dato de dinero; total_dia/monto_base/bono no se tocan en estas funciones):
--   mos.registrar_ingreso_personal : dispositivos.ultima_conexion solo si > 2 min; UPDATE de liquidaciones_dia omitido
--                                    solo si la fila ya está igual y su marca < 1 min; upsert de accesos idem 1 min.
--   mos.heartbeat_personal         : liquidaciones_dia solo si marca > 1 min o estado_sesion cambiaría; dispositivos > 2 min.
--                                    El retorno ok se conserva (si la fila existe y no se reescribió, ok=true).
--   mos.estado_bloqueo_usuario     : dispositivos solo si marca > 90 s o cambian sesión/zona/estación (su poll es de
--                                    120 s: con 90 s cada poll escribe aunque llegue con jitter a los 119 s).
-- Umbral de dispositivos = 2 min en el pulso de ME (no 5): el panel MOS cuenta equipos ME "en línea" con
-- Ultima_Conexion < 5 min.
-- minutos_activos NO se acumula por pulso (es greatest(previo, now - hora_ingreso)); se muestra en el panel y no
-- entra en ningún cálculo de pago. Con el throttle puede quedar hasta 1 min atrás; el cierre 11pm lo recalcula.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
-- Ensayo QA:   node "<repo>/supabase/1063_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1063_rollback.sql (versiones vivas previas, verbatim)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── mos.registrar_ingreso_personal(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.registrar_ingreso_personal(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1063] perf: throttle de escrituras de presencia (dispositivos 2 min; liquidaciones_dia y accesos 1 min) solo cuando la fila ya está como la dejaría el UPDATE. Ningún dato de dinero cambia.
declare
  v_idp     text := nullif(btrim(coalesce(p->>'idPersonal','')), '');
  v_rol     text := upper(btrim(coalesce(p->>'rol','')));
  v_nombre  text := btrim(coalesce(p->>'nombre',''));
  v_app     text := btrim(coalesce(p->>'appOrigen',''));
  v_zona    text := btrim(coalesce(p->>'zona',''));
  v_dev     text := btrim(coalesce(p->>'deviceId',''));
  v_temp    boolean := coalesce((p->>'esTemporal')::boolean, false);
  -- [415] marcadores del cliente nuevo. AUSENTES ambos = llamador legacy
  -- (login WH / ME viejo cacheado) → semántica original intacta.
  v_login   boolean := coalesce(p->>'esLogin','') = '1';
  v_marcado boolean := (p ? 'esLogin') or (p ? 'sesionVigente');
  v_attach  boolean;
  v_dia     date := (now() at time zone 'America/Lima')::date;
  v_fecha_s text := to_char(v_dia, 'YYYY-MM-DD');
  v_fecha   timestamptz := ((v_fecha_s || ' 00:00:00')::timestamp at time zone 'America/Lima');
  v_now     timestamptz := now();
  v_id_dia  text;
  v_fijo    numeric;
  v_metaaud numeric;
  v_exists  boolean := false;
  v_ingreso timestamptz;
  v_estado_ses text;
begin
  if coalesce((select valor from mos.config where clave='MOS_ACCESOS_DIRECTO' limit 1),'0') <> '1' then
    return jsonb_build_object('ok',false,'error','MOS_ACCESOS_DIRECTO_OFF');
  end if;
  if coalesce(me.jwt_app(),'') = '' then
    return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA');
  end if;
  if v_idp is null then
    return jsonb_build_object('ok',false,'error','idPersonal requerido');
  end if;
  -- [FIX 502] Un login REAL cuenta como USO del DISPOSITIVO -> refresca su ultima_conexion para que
  -- el cron de inactividad (2 dias) no suspenda un equipo EN USO (antes solo lo refrescaba el device-gate
  -- verificar_dispositivo, no el login/venta). deviceId opcional; solo toca equipos ya ACTIVOS.
  if v_dev ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    -- [1063] throttle: solo si la marca tiene más de 2 min (lectores: cron 2 días; panel en línea < 5 y <= 12 min)
    update mos.dispositivos set ultima_conexion = now() where id_dispositivo = v_dev and upper(coalesce(estado,'')) = 'ACTIVO'
       and (ultima_conexion is null or ultima_conexion < now() - interval '2 minutes');
  end if;
  -- MASTER/ADMIN no liquidan jornal (paridad con upsert_liquidacion_dia).
  if v_rol in ('MASTER','ADMIN','ADMINISTRADOR') then
    return jsonb_build_object('ok',true,'skipped','ROL_BLOQUEADO');
  end if;

  v_id_dia  := mos._liqdia_key(v_idp, v_fecha_s);
  v_fijo    := mos._fijo_personal(v_idp, v_rol, v_zona, (now() at time zone 'America/Lima')::date);   -- [846]
  v_metaaud := coalesce(mos._numn((select valor from mos.config where clave='evalMetaAuditorias' limit 1)), 0);

  -- ¿ya existe la fila del día? (creada por login previo, snapshot, o ajuste manual)
  -- (v_estado_ses CRUDO, igual que el original → reconexiones cuenta idéntico en legacy)
  select true, hora_ingreso, coalesce(estado_sesion,'')
    into v_exists, v_ingreso, v_estado_ses
    from mos.liquidaciones_dia where id_dia = v_id_dia for update;

  if v_exists then
    -- [415] cliente nuevo + PULSO (no login) + sesión ya cerrada → NO resucitar.
    -- El heartbeat de un equipo con la sesión cerrada (cron 11pm / cierre desde
    -- otro equipo / cascada / limpiar-fantasmas 402) recibe la orden de cerrar.
    -- Un LOGIN explícito (esLogin=1: wizard o retoma con PIN) SÍ reabre.
    if v_marcado and not v_login
       and upper(v_estado_ses) in ('CERRADA','FORZADA_11PM','AUTOCIERRE') then
      return jsonb_build_object('ok',true,'sesionCerrada',true,'idDia',v_id_dia,
        'motivo','SESION_'||upper(v_estado_ses));
    end if;
    -- [415] ¿este device puede atarse/refrescarse y representar la sesión?
    --   legacy → siempre (comportamiento original) · login explícito → sí ·
    --   pulso → SOLO si ya está atado y ACTIVA hoy (un acceso CERRADO no se
    --   re-activa con un ping — el vínculo muerto se queda muerto, regla dueño).
    v_attach := (not v_marcado) or v_login
                or (v_dev <> '' and exists(
                     select 1 from mos.accesos_dispositivos
                      where id_dia = v_id_dia and device_id = v_dev
                        and upper(coalesce(estado,'')) = 'ACTIVA'));
    -- SOLO asistencia. NO se toca dinero (monto_base/pago_envasado/bono_meta/total_dia)
    -- ni manual (bonificacion/sancion/estado/id_pago). reconexiones++ si estaba cerrada.
    -- [415] device_id/zona de la fila SOLO los pisa un equipo atado (v_attach):
    -- un pulso de un 2º equipo stale ya no roba la titularidad de la sesión.
    update mos.liquidaciones_dia set
        hora_ingreso    = coalesce(hora_ingreso, v_now),         -- primer login: se fija una vez
        ultima_conexion = v_now,
        estado_sesion   = 'ACTIVA',
        hora_salida     = null,                                   -- reabre si volvió a entrar
        presente        = true,
        zona            = case when v_attach and v_zona <> '' then v_zona else zona end,
        device_id       = case when v_attach and v_dev  <> '' then v_dev  else device_id end,
        es_temporal     = v_temp,
        meta_auditorias = case when v_metaaud > 0 then v_metaaud else meta_auditorias end,
        reconexiones    = reconexiones + case when v_estado_ses in ('CERRADA','FORZADA_11PM','AUTOCIERRE') then 1 else 0 end,
        ts_actualizado  = v_now
      where id_dia = v_id_dia
        -- [1063] throttle: NO se reescribe si la fila ya quedó exactamente como la dejaría este UPDATE
        -- (sesión ACTIVA, sin salida, presente, misma zona/equipo/temporal/meta) y su ultima_conexion tiene
        -- menos de 1 min. Solo ultima_conexion y ts_actualizado quedan hasta 1 min atrás. Null-safe: ante
        -- cualquier NULL el coalesce da false y se escribe como antes.
        and not coalesce((
              ultima_conexion >= v_now - interval '1 minute'
          and hora_ingreso is not null
          and estado_sesion = 'ACTIVA'
          and hora_salida is null
          and presente is true
          and (not (v_attach and v_zona <> '') or zona = v_zona)
          and (not (v_attach and v_dev <> '') or device_id = v_dev)
          and es_temporal is not distinct from v_temp
          and (not (v_metaaud > 0) or meta_auditorias::text = v_metaaud::text)
        ), false);
    -- [ext] registrar/refrescar el device de la sesión (principal si es el 1º ACTIVO)
    if v_dev <> '' and v_attach then
      insert into mos.accesos_dispositivos (id_dia, device_id, rol, es_principal, estado)
      values (v_id_dia, v_dev, v_rol,
              not exists(select 1 from mos.accesos_dispositivos where id_dia=v_id_dia and es_principal and upper(coalesce(estado,''))='ACTIVA'),
              'ACTIVA')
      on conflict (id_dia, device_id) do update set estado='ACTIVA', ultima_conexion=v_now, rol=excluded.rol
        -- [1063] throttle: ya ACTIVA, mismo rol y marca de menos de 1 min => no se reescribe
        where mos.accesos_dispositivos.estado is distinct from 'ACTIVA'
           or mos.accesos_dispositivos.rol is distinct from excluded.rol
           or mos.accesos_dispositivos.ultima_conexion is null
           or mos.accesos_dispositivos.ultima_conexion < v_now - interval '1 minute';
    end if;
    return jsonb_build_object('ok',true,'created',false,'idDia',v_id_dia,'horaIngreso',coalesce(v_ingreso,v_now));
  end if;

  -- [415] fila del día INEXISTENTE + cliente nuevo SIN login explícito → una
  -- zombi de otro día (o con reloj corrido — el server NO confía en la fecha
  -- del cliente) jamás crea la fila del día nuevo. El cliente se desloguea.
  if v_marcado and not v_login then
    return jsonb_build_object('ok',true,'sesionCerrada',true,'idDia',v_id_dia,
      'motivo','SIN_FILA_DIA');
  end if;

  -- FILA NUEVA: aparece YA en personal del día con su fijo. Autos en 0 (los llena el
  -- recompute / Fase 2). total_dia = fijo (capped ≥0). estado PENDIENTE, sesión ACTIVA.
  insert into mos.liquidaciones_dia (
    id_dia, fecha, id_personal, nombre, rol, app_origen, virtual,
    monto_base, pago_envasado, bono_meta, bonificacion, sancion,
    bonificacion_motivo, sancion_motivo, total_dia, auditado,
    evaluaciones_count, score_final, tarifa_envasado, presente, estado, id_pago,
    es_temporal, zona, device_id, hora_ingreso, ultima_conexion, estado_sesion,
    minutos_activos, reconexiones, meta_auditorias,
    ts_creado, ts_actualizado
  ) values (
    v_id_dia, v_fecha, v_idp, v_nombre, v_rol, v_app,
    case when v_idp like 'MEX:%' then 'true' else 'false' end,
    coalesce(v_fijo,0), 0, 0, 0, 0,
    '', '', mos._liqdia_total(v_fijo, 0, 0, 0, 0), false,
    0, 0, coalesce(mos._numn((select valor from mos.config where clave='tarifa_envasado' limit 1)),0),
    true, 'PENDIENTE', '',
    v_temp, v_zona, v_dev, v_now, v_now, 'ACTIVA',
    0, 0, v_metaaud,
    v_now, v_now
  )
  on conflict (id_dia) do nothing;

  if not found then
    -- carrera: otra tx la insertó → reintentar como UPDATE de asistencia.
    return mos.registrar_ingreso_personal(p);
  end if;
  -- [ext] la fila nació → su device es el PRINCIPAL de la sesión.
  if v_dev <> '' then
    insert into mos.accesos_dispositivos (id_dia, device_id, rol, es_principal, estado)
    values (v_id_dia, v_dev, v_rol, true, 'ACTIVA')
    on conflict (id_dia, device_id) do update set estado='ACTIVA', es_principal=true, ultima_conexion=v_now;
  end if;
  return jsonb_build_object('ok',true,'created',true,'idDia',v_id_dia,'horaIngreso',v_now,'montoBase',coalesce(v_fijo,0));
end;
$function$;

-- ───────────── mos.heartbeat_personal(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.heartbeat_personal(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1063] perf: throttle (liquidaciones_dia 1 min si el estado_sesion no cambiaría; dispositivos 2 min). Retorno ok idéntico. minutos_activos (solo se muestra, no se paga) puede quedar hasta 1 min atrás.
declare
  v_idp     text := nullif(btrim(coalesce(p->>'idPersonal','')), '');
  v_fecha_s text := to_char((now() at time zone 'America/Lima')::date, 'YYYY-MM-DD');
  v_now     timestamptz := now();
  v_id_dia  text;
  v_n int;
begin
  if coalesce((select valor from mos.config where clave='MOS_ACCESOS_DIRECTO' limit 1),'0') <> '1' then
    return jsonb_build_object('ok',false,'error','MOS_ACCESOS_DIRECTO_OFF');
  end if;
  if coalesce(me.jwt_app(),'') = '' then return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA'); end if;
  if v_idp is null then return jsonb_build_object('ok',false,'error','idPersonal requerido'); end if;

  v_id_dia := mos._liqdia_key(v_idp, v_fecha_s);
  update mos.liquidaciones_dia set
      ultima_conexion = v_now,
      estado_sesion   = case when estado_sesion in ('CERRADA','FORZADA_11PM','AUTOCIERRE') then estado_sesion else 'ACTIVA' end,
      minutos_activos = least(1440, greatest(coalesce(minutos_activos,0),
                          round(extract(epoch from (v_now - coalesce(hora_ingreso, v_now)))/60.0))),
      ts_actualizado  = v_now
    where id_dia = v_id_dia
      -- [1063] throttle: marca de menos de 1 min y estado_sesion que este UPDATE no cambiaría => no se reescribe
      and not coalesce((ultima_conexion >= v_now - interval '1 minute'
                        and (estado_sesion = 'ACTIVA' or estado_sesion in ('CERRADA','FORZADA_11PM','AUTOCIERRE'))), false);
  get diagnostics v_n = row_count;
  -- [1063] la fila existe pero el throttle no la reescribió: el retorno sigue siendo ok (paridad)
  if v_n = 0 and exists (select 1 from mos.liquidaciones_dia where id_dia = v_id_dia) then
    v_n := 1;
  end if;
  -- [FIX 502] el heartbeat (app abierta y activa) cuenta como USO del/los dispositivo(s) atados a la
  -- sesion -> refresca su ultima_conexion para que el cron 2d no suspenda un equipo que se esta usando.
  update mos.dispositivos dd set ultima_conexion = v_now
    from mos.accesos_dispositivos a
   where a.id_dia = v_id_dia and upper(coalesce(a.estado,'')) = 'ACTIVA'
     and dd.id_dispositivo = a.device_id and upper(coalesce(dd.estado,'')) = 'ACTIVO'
     and (dd.ultima_conexion is null or dd.ultima_conexion < v_now - interval '2 minutes');
  return jsonb_build_object('ok', v_n>0, 'idDia', v_id_dia);
end;
$function$;

-- ───────────── mos.estado_bloqueo_usuario(jsonb) ─────────────
CREATE OR REPLACE FUNCTION mos.estado_bloqueo_usuario(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
-- [1063] perf: throttle del heartbeat de dispositivo (90 s: el poll es de 120 s y siempre escribe) cuando sesión/zona/estación no cambian. Bloqueo y respuesta idénticos.
declare
  v_nombre    text := btrim(coalesce(p->>'nombre',''));
  v_idp       text := btrim(coalesce(p->>'idPersonal',''));
  v_app       text := mos._norm_app(coalesce(p->>'appOrigen',''));
  v_dev       text := btrim(coalesce(p->>'deviceId',''));
  v_zona      text := btrim(coalesce(p->>'idZona',''));
  v_esta      text := btrim(coalesce(p->>'idEstacion',''));
  v_nom_norm  text := lower(btrim(coalesce(p->>'nombre','')));
  v_now       timestamptz := now();
  v_persona   mos.personal%rowtype;
  v_found     boolean := false;
  v_inactivo_pm boolean := false;
  v_idp_reg   text;
  v_nom_reg   text;
  v_unlock    timestamptz;
  v_fb        timestamptz;
  v_motivo    text;
  v_unlock_vig boolean;
  v_bloqueado boolean;
  v_flag_clave text;
begin
  -- ── KILL-SWITCH server-side APP-AWARE (cutover por app, sin redeploy): cada app tiene su flag en mos.config.
  -- WH→WH_BLOQUEO_DIRECTO ; ME→ME_BLOQUEO_DIRECTO ; otra app→siempre OFF (no migrada). Si el flag != '1' → OFF →
  -- esa app cae a GAS. INERTE por default (flag ausente/'0'). Va PRIMERO: en OFF no hace heartbeat ni lee nada.
  v_flag_clave := case
    when v_app = 'warehousemos' then 'WH_BLOQUEO_DIRECTO'
    when v_app = 'mosexpress'   then 'ME_BLOQUEO_DIRECTO'
    else 'BLOQUEO_DIRECTO_APP_NO_MIGRADA'
  end;
  if coalesce((select valor from mos.config where clave = v_flag_clave limit 1), '0') <> '1' then
    return jsonb_build_object('ok', false, 'error', v_flag_clave || '_OFF');
  end if;

  -- Validación de entrada (paridad: requiere nombre o idPersonal).
  if v_nombre = '' and v_idp = '' then
    return jsonb_build_object('ok', false, 'error', 'Requiere nombre o idPersonal');
  end if;

  -- ── (2a) HEARTBEAT de dispositivo (tolerante; no-op si la fila no existe) ──
  if v_dev ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    begin
      -- Auto-resolver estación de Almacén para WH sin estación explícita (paridad Bloqueos.gs:80-99).
      if v_esta = '' and v_app = 'warehousemos' then
        select e.id_estacion, coalesce(nullif(v_zona,''), e.id_zona)
          into v_esta, v_zona
          from mos.estaciones e
         where position('warehouse' in lower(coalesce(e.app_origen,''))) > 0
           and coalesce(e.activo, true) = true
         order by e.id_estacion
         limit 1;
        v_esta := coalesce(v_esta, '');
        v_zona := coalesce(v_zona, '');
      end if;
      update mos.dispositivos
         set ultima_conexion = v_now,
             ultima_sesion   = case when v_nombre <> '' then v_nombre else ultima_sesion end,
             ultima_zona     = case when coalesce(v_zona,'') <> '' then v_zona else ultima_zona end,
             ultima_estacion = case when coalesce(v_esta,'') <> '' then v_esta else ultima_estacion end
       where id_dispositivo = v_dev
         -- [1063] throttle: marca de menos de 90 s y nada más que cambiar => no se reescribe (null-safe)
         and not coalesce((ultima_conexion >= v_now - interval '90 seconds'
              and (v_nombre = '' or ultima_sesion = v_nombre)
              and (coalesce(v_zona,'') = '' or ultima_zona = v_zona)
              and (coalesce(v_esta,'') = '' or ultima_estacion = v_esta)), false);
    exception when others then null; -- nunca bloquea la respuesta de bloqueo
    end;
  end if;

  -- ── (2b) HEARTBEAT de personal (por idPersonal, o por nombre completo) ──
  begin
    if v_idp <> '' then
      update mos.personal set ultima_conexion = v_now where id_personal = v_idp;
    elsif v_nom_norm <> '' then
      update mos.personal set ultima_conexion = v_now
       where lower(btrim(coalesce(nombre,'') || ' ' || coalesce(apellido,''))) = v_nom_norm
         and (v_app = '' or mos._norm_app(app_origen) = v_app);
    end if;
  exception when others then null;
  end;

  -- ── (1a) estaInactivoEnPM: SOLO apps != mosexpress. idPersonal primero, nombre como fallback. ──
  if v_app <> 'mosexpress' then
    if v_idp <> '' then
      select * into v_persona from mos.personal where id_personal = v_idp limit 1;
      v_found := found;
    end if;
    if not v_found and v_nom_norm <> '' then
      select * into v_persona from mos.personal
       where lower(btrim(coalesce(nombre,'') || ' ' || coalesce(apellido,''))) = v_nom_norm
         and (v_app = '' or mos._norm_app(app_origen) = v_app)
       limit 1;
      v_found := found;
    end if;
    if v_found then
      v_inactivo_pm := (coalesce(v_persona.estado, true) = false);
    end if;
  end if;

  v_idp_reg := case when v_found then coalesce(v_persona.id_personal,'') else v_idp end;
  v_nom_reg := case when v_found
                    then btrim(coalesce(v_persona.nombre,'') || ' ' || coalesce(v_persona.apellido,''))
                    else v_nombre end;

  -- ── (1b) bloqueos_usuario: fila más relevante (unlock vigente primero, luego bloqueo más reciente). ──
  select b.unlock_hasta, b.fecha_bloqueo, coalesce(b.motivo,'')
    into v_unlock, v_fb, v_motivo
    from mos.bloqueos_usuario b
   where ( (v_idp_reg <> '' and b.id_personal = v_idp_reg)
        or (v_nom_reg <> '' and lower(btrim(coalesce(b.nombre,''))) = lower(btrim(v_nom_reg))) )
     and (v_app = '' or mos._norm_app(b.app_origen) = v_app)
   order by (b.unlock_hasta is not null and b.unlock_hasta > v_now) desc,
            coalesce(b.fecha_bloqueo, b.unlock_hasta, '-infinity'::timestamptz) desc
   limit 1;

  v_unlock_vig := (v_unlock is not null and v_unlock > v_now);
  v_bloqueado  := (v_inactivo_pm or v_fb is not null) and not v_unlock_vig;

  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'bloqueado',     v_bloqueado,
    'inactivo',      (v_inactivo_pm or v_fb is not null),
    'unlockHasta',   case when v_unlock is not null then (extract(epoch from v_unlock) * 1000)::bigint else 0 end,
    'unlockVigente', v_unlock_vig,
    'msRestantes',   case when v_unlock_vig
                          then greatest(0, floor(extract(epoch from (v_unlock - v_now)) * 1000))::bigint
                          else 0 end,
    'motivo',        coalesce(v_motivo, ''),
    'idPersonal',    coalesce(v_idp_reg, ''),
    'nombre',        coalesce(v_nom_reg, '')
  ));
end; $function$;

select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('mos','registrar_ingreso_personal'),('mos','heartbeat_personal'),('mos','estado_bloqueo_usuario'))
 order by 1;
