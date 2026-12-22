-- [1056] Control de cajas: solo MASTER marca · motivo obligatorio al anular · historial de las
--        anulaciones automáticas del cierre · estado del captor de Yape para el cajero (27-nov-2026)
-- Decisiones del dueño (MASTER) 27-nov. Parte EXACTA de las versiones vivas (pg_get_functiondef 27-nov),
-- generado con parches por ancla de coincidencia única; cada función lleva el md5 de la viva que reemplaza.
--
-- 1. mos.control_caja_marcar: solo el MASTER (mos.personal con mos.rol_nivel(rol) >= 3; hoy OP004 Luis
--    Vasquez) → otro admin recibe {ok:false, error:'SOLO_MASTER', mensaje}. Además (ESTRICTO, QA M1) la
--    sesión del equipo del JWT (sub = deviceId de mint-mos; mos.dispositivos.ultima_sesion) debe coincidir
--    con p.usuario: sesión de otra persona o no verificable (sin sub, equipo desconocido, ultima_sesion
--    vacía) → SOLO_MASTER con su mensaje. p.usuario lo declara el cliente: sin esto bastaba escribir el
--    nombre del MASTER.
--    mos.reporte_cajas_semana sigue abierta a admins y devuelve puede_marcar:bool (misma regla).
--    Nuevas: mos._control_caja_es_master(text), mos._control_caja_sesion_estado(text) → 'OK'|'SIN_SESION'|
--    'OTRA_PERSONA', mos._control_caja_puede_marcar(text) (sin grants).
-- 2. me.anular_venta: motivo obligatorio (trim, >= 5 caracteres, se guarda hasta 500) → error
--    'MOTIVO_REQUERIDO' (+ codigo, sin_motivo, mensaje). Orden (QA B1): app → idVenta → lock y FOR UPDATE
--    → no encontrada → noop idempotente (ya ANULADO%) → motivo → clave admin (la verificación del PIN se
--    movió del inicio a este punto; no consume intento si falta el motivo). me.anular_venta_directo (ruta de MosExpress) reescribe error como
--    'MOTIVO_REQUERIDO: Actualiza MosExpress: el motivo de la anulación es obligatorio.' porque el ME
--    vivo muestra el campo error tal cual en el aviso.
--    me.convertir_nv_cpe (ANULADO_CONVERSION, 1046/1047) NO pasa por anular_venta: escribe su propio
--    historial con motivo automático 'Convertida a <tipo> <corr>' → no se toca.
-- 3. me.cerrar_caja y me.cerrar_caja_forzado: los POR_COBRAR que anulan escriben historial_cambios
--    {ts, usuario:'SISTEMA', rol:'SISTEMA', cajero:<vendedor de la caja>, source:'CIERRE_CAJA',
--     accion:'anular_por_cierre', cierre:<CERRADA|CERRADA_AUTO|FORZADO>, id_caja, antes:<forma_pago previa>,
--     cambios:[{campo:'FormaPago', antes, despues:'ANULADO'}], autorizadoPor:<null|admin del forzado>,
--     motivo:'Cierre de caja: falta de pago (venta no culminada)'}.
--    El cálculo de dinero (efectivo, ingresos, egresos, monto_final, descuadre) NO cambia: el único
--    cambio es la columna historial_cambios en el mismo UPDATE de la anulación.
--    mos.reporte_cajas_semana: esos anulados salen con anulado_por 'SISTEMA', motivo, source
--    'CIERRE_CAJA', automatico:true, cajero, flag 'ANULADO_POR_CIERRE'; resumen.anulados_cierre_n.
--    La alerta ANULACIONES (y el promedio de la zona) cuenta SOLO anulaciones manuales: las del cierre
--    no la disparan. Por caja: anulados_manuales_n y anulados_cierre_n (anulados_n sigue siendo el total).
--    (Los 17 anulados previos a 1056 siguen sin historial: no hay dato para reconstruirlos.)
-- 4. me.captor_estado(p{zona}) NUEVA, solo lectura, token de MosExpress o MOS (authenticated):
--    {ok, zona, configurado, conectado, recibiendo, ultimo_yape_ts, ultimo_latido_ts, nivel:'OK'|'AVISO',
--     codigo:'OK'|'NO_CONFIGURADO'|'DESCONECTADO'|'SIN_YAPES', mensaje, equipos, ventas_virtuales_sin_yape,
--     minutos_sin_latido, minutos_sin_yape}. Zona acepta 'ZONA-01', 'Z01', '01', '1';
--    zona 0 o que no exista (mos.zonas activa o con cajas en me.cajas) → ZONA_INVALIDA (QA B2).
--
-- 5. me.datos_turno (ticket Z; viva = 1055): cada ticket ANULADO% trae motivoAnul, anuladoPor y anuladoTs
--    (texto ISO) de la última entrada de historial_cambios que pasó a ANULADO% (incluye SISTEMA /
--    CIERRE_CAJA); null si no hay. Solo agrega campos: ningún total, lista ni comisión cambia.
--
-- Rollback: 1056_rollback.sql (las 7 versiones vivas íntegras + drop de las 4 nuevas).

begin;
set local lock_timeout = '5s';

-- ── nuevas: MASTER del control de cajas ──
-- MASTER = persona activa de mos.personal con mos.rol_nivel(rol) >= 3, con el mismo cruce de nombre
-- que mos._control_caja_rol_ok (nombre, nombre + apellido o id_personal). La lista extra de config
-- (COSTO_PRECIO_USUARIOS_EXTRA) NO da MASTER.
create or replace function mos._control_caja_es_master(p_usuario text)
 returns boolean
 language sql
 stable security definer
 set search_path to ''
as $function$
  select case when btrim(coalesce(p_usuario, '')) = '' then false else
    exists (
      select 1 from mos.personal pe
       where coalesce(pe.estado, true)
         and mos.rol_nivel(pe.rol) >= 3
         and (
              upper(regexp_replace(btrim(coalesce(pe.nombre, '')), '[[:space:]]+', ' ', 'g'))
                = upper(regexp_replace(btrim(p_usuario), '[[:space:]]+', ' ', 'g'))
           or upper(regexp_replace(btrim(coalesce(pe.nombre, '') || ' ' || coalesce(pe.apellido, '')), '[[:space:]]+', ' ', 'g'))
                = upper(regexp_replace(btrim(p_usuario), '[[:space:]]+', ' ', 'g'))
           or upper(btrim(coalesce(pe.id_personal, ''))) = upper(btrim(p_usuario))
         )
    ) end;
$function$;
revoke all on function mos._control_caja_es_master(text) from public, anon, authenticated;

-- Sesión del equipo del JWT (sub = deviceId que firma mint-mos) frente al usuario declarado.
-- ESTRICTO (QA M1): 'OK' solo si el equipo existe y su ultima_sesion coincide con p_usuario (misma
-- comparación que control_caja_marcar usa para coincide_sesion: nombre completo o primer nombre).
-- 'SIN_SESION' = sin sub, equipo desconocido o ultima_sesion vacía (no verificable).
-- 'OTRA_PERSONA' = el equipo tiene abierta la sesión de otra persona.
create or replace function mos._control_caja_sesion_estado(p_usuario text)
 returns text
 language sql
 stable security definer
 set search_path to ''
as $function$
  select coalesce((
    select case
             when nullif(btrim(coalesce(d.ultima_sesion, '')), '') is null then 'SIN_SESION'
             when upper(regexp_replace(btrim(coalesce(p_usuario, '')), '[[:space:]]+', ' ', 'g'))
                    = upper(regexp_replace(btrim(d.ultima_sesion), '[[:space:]]+', ' ', 'g'))
               or upper(split_part(btrim(coalesce(p_usuario, '')), ' ', 1)) = upper(split_part(btrim(d.ultima_sesion), ' ', 1))
             then 'OK'
             else 'OTRA_PERSONA' end
      from mos.dispositivos d
     where d.id_dispositivo = nullif(coalesce(me.jwt_sub(), ''), '')
     limit 1), 'SIN_SESION');
$function$;
revoke all on function mos._control_caja_sesion_estado(text) from public, anon, authenticated;

-- Puede marcar = es MASTER y la sesión de su equipo está verificada ('OK').
create or replace function mos._control_caja_puede_marcar(p_usuario text)
 returns boolean
 language sql
 stable security definer
 set search_path to ''
as $function$
  select mos._control_caja_es_master(p_usuario)
     and mos._control_caja_sesion_estado(p_usuario) = 'OK';
$function$;
revoke all on function mos._control_caja_puede_marcar(text) from public, anon, authenticated;

-- ── nueva: me.captor_estado (aviso del captor de Yape para el cajero) ──
create or replace function me.captor_estado(p jsonb default '{}'::jsonb)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
declare
  v_tz    constant text := 'America/Lima';
  v_app   text := me.jwt_app();
  v_raw   text := upper(btrim(coalesce(p->>'zona', '')));
  v_num   text;
  v_zona  text;
  v_now   timestamptz := now();
  v_hoy   date := (now() at time zone 'America/Lima')::date;
  v_ini   timestamptz := ((now() at time zone 'America/Lima')::date)::timestamp at time zone 'America/Lima';
  v_eq    int := 0;
  v_lat   timestamptz;
  v_uy    timestamptz;
  v_conf  boolean;
  v_con   boolean;
  v_rec   boolean;
  v_dorm  boolean;
  v_vir   int := 0;
  v_cod   text;
  v_msg   text;
  v_lat_t text;
  v_uy_t  text;
begin
  if coalesce(v_app, '') not in ('mosExpress', 'MOS') then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;
  v_num := (regexp_match(v_raw, '^(?:ZONA|Z)?[-_ ]?0*([0-9]{1,3})$'))[1];
  if v_num is null then
    return jsonb_build_object('ok', false, 'error', 'ZONA_INVALIDA',
      'mensaje', 'Zona inválida: usa el formato ZONA-01.');
  end if;
  v_zona := 'ZONA-' || lpad(v_num::int::text, 2, '0');
  -- QA B2: zona 0 o que no exista en las zonas reales (mos.zonas activas o con cajas en me.cajas)
  if v_num::int = 0
     or not (exists (select 1 from mos.zonas z where z.id_zona = v_zona and coalesce(z.estado, true))
             or exists (select 1 from me.cajas k where k.zona_id = v_zona)) then
    return jsonb_build_object('ok', false, 'error', 'ZONA_INVALIDA',
      'mensaje', 'Zona inválida: ' || v_zona || ' no existe.');
  end if;

  -- equipos activos que capturan Yapes en la zona y su última señal (latido o captura)
  select count(*), max(greatest(d.ultimo_latido, d."ultima_señal"))
    into v_eq, v_lat
    from mos.yape_dispositivos d
   where d.zona = v_zona and d.activo and coalesce(d.captura_yapes, true);

  -- último Yape registrado en la zona (ventana de 60 días, índice por día)
  select max(y.ts_notificacion) into v_uy
    from mos.yapes_entrantes y
   where y.zona = v_zona and y.dia >= v_hoy - 60;

  -- ventas con parte virtual de la zona desde el último Yape (de hoy), con 10 min de gracia
  select count(*) into v_vir
    from me.ventas v
   where v.zona_id = v_zona
     and v.fecha > greatest(coalesce(v_uy, v_ini), v_ini)
     and v.fecha < v_now - interval '10 minutes'
     and upper(coalesce(v.forma_pago, '')) not like 'ANULADO%'
     and coalesce(me._monto_virtual(v.forma_pago, v.total), 0) > 0;

  v_conf := v_eq > 0;
  v_con  := v_conf and v_lat is not null and v_lat > v_now - interval '15 minutes';
  -- dormido: con señal pero 3 o más cobros virtuales sin ningún Yape en la última hora
  v_dorm := v_vir >= 3 and (v_uy is null or v_uy < v_now - interval '60 minutes');
  v_rec  := v_uy is not null
            and (v_uy > v_now - interval '6 hours' or (v_uy at time zone v_tz)::date = v_hoy)
            and not v_dorm;

  v_lat_t := case when v_lat is null then null
                  when (v_lat at time zone v_tz)::date = v_hoy then 'las ' || to_char(v_lat at time zone v_tz, 'HH24:MI')
                  else 'las ' || to_char(v_lat at time zone v_tz, 'HH24:MI') || ' del ' || to_char(v_lat at time zone v_tz, 'DD/MM') end;
  v_uy_t  := case when v_uy is null then null
                  when (v_uy at time zone v_tz)::date = v_hoy then 'las ' || to_char(v_uy at time zone v_tz, 'HH24:MI')
                  else 'las ' || to_char(v_uy at time zone v_tz, 'HH24:MI') || ' del ' || to_char(v_uy at time zone v_tz, 'DD/MM') end;

  if not v_conf then
    v_cod := 'NO_CONFIGURADO';
    v_msg := 'El captor de Yape de esta zona no está configurado: los Yapes no se registran automáticamente.';
  elsif not v_con then
    v_cod := 'DESCONECTADO';
    v_msg := case when v_lat is null
                  then 'El captor de Yape de esta zona nunca se conectó: los Yapes no se registran automáticamente.'
                  else 'El captor de Yape de esta zona está desconectado desde ' || v_lat_t
                       || ': los Yapes no se registran automáticamente. Revisa el celular del captor (internet, batería y app abierta).' end;
  elsif v_dorm then
    v_cod := 'SIN_YAPES';
    v_msg := 'El captor de Yape de esta zona tiene señal, pero no registra Yapes '
             || case when v_uy is null then 'en los últimos 60 días' else 'desde ' || v_uy_t end
             || ' (hoy: ' || v_vir || ' cobros virtuales sin Yape). Revisa que el celular del captor reciba las notificaciones de Yape.';
  else
    v_cod := 'OK';
    v_msg := case when v_uy is not null and (v_uy at time zone v_tz)::date = v_hoy
                  then 'Captor de Yape conectado. Último Yape a ' || v_uy_t || '.'
                  else 'Captor de Yape conectado. Aún no llegan Yapes hoy.' end;
  end if;

  return jsonb_build_object(
    'ok', true,
    'zona', v_zona,
    'configurado', v_conf,
    'conectado', v_con,
    'recibiendo', v_rec,
    'ultimo_yape_ts', v_uy,
    'ultimo_latido_ts', v_lat,
    'minutos_sin_latido', case when v_lat is null then null else greatest(0, floor(extract(epoch from (v_now - v_lat)) / 60))::int end,
    'minutos_sin_yape', case when v_uy is null then null else greatest(0, floor(extract(epoch from (v_now - v_uy)) / 60))::int end,
    'equipos', v_eq,
    'ventas_virtuales_sin_yape', v_vir,
    'nivel', case when v_cod = 'OK' then 'OK' else 'AVISO' end,
    'codigo', v_cod,
    'mensaje', v_msg);
end;
$function$;
revoke all on function me.captor_estado(jsonb) from public, anon;
grant execute on function me.captor_estado(jsonb) to authenticated, service_role;

-- ── me.anular_venta(jsonb) (viva md5 aa0b41fcad5ae7e798e69f175f4c6ee8) ──
CREATE OR REPLACE FUNCTION me.anular_venta(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_app    text := me.jwt_app();
  v_id     text := nullif(btrim(coalesce(p->>'idVenta','')),'');
  v_mot    text := left(btrim(coalesce(p->>'motivo','')), 500);
  v_user   text := nullif(btrim(coalesce(p->>'usuario','')),'');
  v_rol    text := coalesce(nullif(btrim(coalesce(p->>'rol','')),''),'');
  v_auth   jsonb := coalesce(p->'autorizadoPor','null'::jsonb);
  v_ant    text;  v_hist jsonb;
  v_rep    jsonb;  v_caja text;  v_zona text;  v_cerr boolean;  v_tot jsonb;
  v_items  jsonb := '[]'::jsonb;  v_k text;  v_v numeric;
  v_repres jsonb := null;  v_pkres jsonb := null;
  v_rvf jsonb;
begin
  /* [1056] la clave admin se verifica más abajo: después del noop idempotente y del motivo. */
  -- Gate restringido a ('','MOS') A PROPÓSITO: el reposo de stock anidado (me.zona_registrar_guia)
  -- gatea mos._claim_ok() = jwt_app in ('','MOS) → un token 'mosExpress' pasaría el gate de aquí pero
  -- el reposo anidado lo rechazaría (APP_NO_AUTORIZADA) → se anularía + descontaría pickup SIN reponer
  -- stock = fantasma asimétrico que nunca se auto-cura (la 2da llamada es noop). Bloqueando 'mosExpress'
  -- aquí, los dos efectos quedan simétricos. ME tiene su propio anular (Caja.gs) por service_role ('').
  if v_app not in ('','MOS') then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;
  if v_id is null then return jsonb_build_object('ok', false, 'error', 'idVenta requerido'); end if;

  -- [500x] lock por venta ANTES del FOR UPDATE (mismo orden lock→row que confirmar/directo/editar,
  -- sin ABBA): serializa la anulación con un cobro en vuelo de la misma venta.
  perform pg_advisory_xact_lock(hashtext('cobro:'||v_id));
  select forma_pago, historial_cambios into v_ant, v_hist
  from me.ventas where id_venta = v_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Venta '||v_id||' no encontrada');
  end if;

  -- IDEMPOTENCIA (money-critical): si ya está ANULADO%, no re-disparar stock ni pickup.
  if upper(coalesce(v_ant,'')) like 'ANULADO%' then
    return jsonb_build_object('ok', true, 'noop', true, 'mensaje', 'Venta ya estaba anulada');
  end if;

  /* [1056] motivo obligatorio (trim, 5 o más caracteres), ANTES de la clave admin: un motivo
     faltante no consume intento de PIN ni deja auditoría de clave. */
  if char_length(v_mot) < 5 then
    return jsonb_build_object('ok', false, 'error', 'MOTIVO_REQUERIDO', 'codigo', 'MOTIVO_REQUERIDO',
      'sin_motivo', v_mot = '',
      'mensaje', case when v_mot = ''
                      then 'Falta el motivo de la anulación: es obligatorio (mínimo 5 caracteres).'
                      else 'El motivo de la anulación debe tener al menos 5 caracteres.' end);
  end if;
  v_rvf := mos.reverificar_clave_admin(coalesce(p->>'claveAdmin',''), 'ANULACION', coalesce(p->>'idVenta',''), coalesce(p->>'app','MOS'));
  if v_rvf is not null then return v_rvf; end if;

  -- 1) Marcar ANULADO + historial (transición única gracias al guard de arriba).
  update me.ventas
    set forma_pago = 'ANULADO',
        historial_cambios = me._venta_hist_append(v_hist, jsonb_build_object(
          'ts', to_jsonb(now()), 'usuario', coalesce(v_user,''), 'rol', v_rol,
          'source', 'ME_ANULAR_VENTA', 'accion', 'anular_venta_interna',
          'cambios', jsonb_build_array(jsonb_build_object('campo','FormaPago','antes',coalesce(v_ant,''),'despues','ANULADO')),
          'autorizadoPor', v_auth, 'motivo', v_mot)),
        updated_at = now()
    where id_venta = v_id;

  -- [500x] anular cualquier cobro ASIGNADO vivo de esta venta (no dejar un cobro huérfano sobre un
  -- ticket ANULADO; el cajero no debe intentar cobrarlo).
  update me.creditos_cobro_asignado
     set estado='CANCELADO_ANULACION', fecha_res=now(), razon='Venta anulada', updated_at=now()
   where id_venta = v_id and upper(coalesce(estado,''))='ASIGNADO';

  -- Datos para reposición + pickup (lectura; mismas cantidades que descontó el cierre).
  v_rep  := me.venta_reposicion_datos(v_id);
  v_caja := coalesce(v_rep->>'id_caja','');
  v_cerr := coalesce((v_rep->>'caja_cerrada')::boolean, false);
  v_zona := coalesce(v_rep->>'zona','');
  v_tot  := coalesce(v_rep->'totales_por_cod','{}'::jsonb);

  -- 2) Reposición de stock SOLO si la caja ya cerró (su descuento ya ocurrió). Idempotente por
  --    idGuia 'ANUL:<id>'. ATÓMICA: si zona_registrar_guia LANZA (error real), todo el anular hace
  --    rollback → sin stock fantasma ni reposición perdida; el usuario reintenta limpio (no es noop
  --    porque forma_pago no se commiteó). Un {ok:false} normal NO lanza (no aplica acá: ENTRADA válida).
  if v_cerr and v_zona <> '' and jsonb_typeof(v_tot)='object' then
    for v_k, v_v in select key, value::numeric from jsonb_each_text(v_tot) loop
      if v_v > 0 then
        v_items := v_items || jsonb_build_array(jsonb_build_object('cod_barras', v_k, 'cantidad', v_v));
      end if;
    end loop;
    if jsonb_array_length(v_items) > 0 then
      v_repres := me.zona_registrar_guia(jsonb_build_object(
        'idGuia', 'ANUL:'||v_id, 'zona', v_zona, 'tipo', 'ENTRADA',
        'items', v_items, 'usuario', coalesce(v_user,''), 'origen', 'MOS_ANULAR'));
    end if;
  end if;

  -- 3) Descontar del pickup origen en WH (cross-app, MISMA tx → atómico). "Pickup no encontrado"
  --    devuelve {ok:false} SIN lanzar (caso normal best-effort: el pickup ya cerró o no existe) →
  --    el anular igual commitea. Solo un error SQL real (lock, etc.) lanza → rollback → retry limpio.
  --    Atómico evita el doble-descuento del pickup (NO idempotente) ante un retry tras fallo parcial.
  if v_caja <> '' and jsonb_typeof(v_tot)='object' and v_tot <> '{}'::jsonb then
    v_items := '[]'::jsonb;
    for v_k, v_v in select key, value::numeric from jsonb_each_text(v_tot) loop
      if v_v > 0 then
        v_items := v_items || jsonb_build_array(jsonb_build_object('codigoBarra', v_k, 'cantidad', v_v));
      end if;
    end loop;
    if jsonb_array_length(v_items) > 0 then
      v_pkres := wh.pickup_descontar_venta(jsonb_build_object('idCaja', v_caja, 'itemsAnulados', v_items));
    end if;
  end if;

  return jsonb_build_object('ok', true, 'mensaje', 'Venta anulada correctamente',
    'idVenta', v_id, 'antes', coalesce(v_ant,''),
    'reposicion', v_repres, 'pickup', v_pkres);
end;
$function$;

-- ── me.anular_venta_directo(jsonb) (viva md5 c80e558983edbe5e4a0eb9cee7663579) ──
CREATE OR REPLACE FUNCTION me.anular_venta_directo(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_app    text := me.jwt_app();
  v_claims jsonb := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb);
  v_res    jsonb;
begin
  -- Gate del POS ME: token mosExpress (o MOS). Mismo criterio que cobrar/creditar_venta_directo.
  if v_app not in ('mosExpress', 'MOS') then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;
  -- Kill-switch (paridad con COBRO_OFF): OFF → el front NO cae a GAS, reporta no-disponible.
  if coalesce((select valor from mos.config where clave = 'ME_ANULAR_DIRECTO' limit 1), '0') <> '1' then
    return jsonb_build_object('ok', false, 'error', 'ME_ANULAR_DIRECTO_OFF');
  end if;

  -- Elevar el claim a MOS (transaction-local) para que el reposo anidado autorice; reusar me.anular_venta
  -- ÍNTEGRO (atómico/idempotente). Restaurar el claim al final (el rollback lo revierte igual si algo lanza).
  perform set_config('request.jwt.claims', (v_claims || jsonb_build_object('app', 'MOS'))::text, true);
  v_res := me.anular_venta(p);
  perform set_config('request.jwt.claims', v_claims::text, true);
  /* [1056] MosExpress muestra el campo error tal cual: se antepone el código y se agrega el texto,
     así una versión vieja (que no manda motivo) muestra qué hacer. */
  if coalesce(v_res->>'error', '') = 'MOTIVO_REQUERIDO' then
    v_res := v_res || jsonb_build_object('error', 'MOTIVO_REQUERIDO: ' ||
      case when coalesce((v_res->>'sin_motivo')::boolean, true)
           then 'Actualiza MosExpress: el motivo de la anulación es obligatorio.'
           else 'el motivo de la anulación debe tener al menos 5 caracteres.' end);
  end if;
  return v_res;
end;
$function$;

-- ── me.cerrar_caja(jsonb) (viva md5 23d87c35618bd48922e18ceac0baf2fc) ──
CREATE OR REPLACE FUNCTION me.cerrar_caja(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_app      text := me.jwt_app();
  v_id       text := nullif(btrim(coalesce(p->>'id_caja','')), '');
  v_estado_f text := coalesce(nullif(p->>'estado_final',''), 'CERRADA');
  v_caja     me.cajas%rowtype;
  v_sub      text := coalesce(me.jwt_sub(),'');   -- [595] deviceId del equipo que llama
  v_ids_anular text[] := case
       when jsonb_typeof(p->'ids_anular') = 'array'
       then array(select jsonb_array_elements_text(p->'ids_anular'))
       else null end;
  v_anulados text[];
  v_efe      numeric := 0;
  v_ing      numeric := 0;
  v_egr      numeric := 0;
  v_auto     numeric;
  v_final    numeric;
  v_cobros   int := 0;
  v_efectos  jsonb := null;
begin
  if v_app <> 'mosExpress' then return jsonb_build_object('status','error','error','APP_NO_AUTORIZADA'); end if;
  if coalesce((select valor from mos.config where clave='ME_CIERRE_DIRECTO' limit 1),'0') <> '1' then
    return jsonb_build_object('status','error','error','CIERRE_DIRECTO_DESACTIVADO');
  end if;
  if v_id is null then return jsonb_build_object('status','error','error','ID_CAJA_REQUERIDO'); end if;

  perform pg_advisory_xact_lock(hashtext('cerrarcaja:'||v_id));
  select * into v_caja from me.cajas where id_caja = v_id limit 1;
  if not found then return jsonb_build_object('status','error','error','CAJA_NO_ENCONTRADA'); end if;

  -- idempotencia: ya cerrada → dedup (cualquier equipo; un re-tap no molesta)
  if v_caja.estado in ('CERRADA','CERRADA_AUTO') then
    return jsonb_build_object('status','success','dedup',true,'id_caja',v_id,
      'estado',v_caja.estado,'monto_final',v_caja.monto_final,'vendedor',v_caja.vendedor,
      'zona',v_caja.zona_id,'printnode_id',v_caja.printnode_id);
  end if;

  -- [595] SOLO EL EQUIPO DUEÑO (el que abrió la caja) puede cerrarla. Bloquea que una EXTENSIÓN
  -- (que comparte la caja del amo por dedup) cierre la caja del amo. sub del JWT ME = deviceId.
  -- Fail-open: sin sub (cron/service_role) o caja sin dispositivo (legacy) → no bloquea.
  if coalesce((select valor from mos.config where clave='ME_SOLO_DUENO_CIERRA' limit 1),'1') = '1'
     and v_sub <> '' and coalesce(v_caja.dispositivo_id,'') <> ''
     and v_sub <> v_caja.dispositivo_id then
    return jsonb_build_object('status','error','error','SOLO_EQUIPO_PRINCIPAL_CIERRA',
      'mensaje','Solo el equipo que abrió la caja puede cerrarla. Este es un 2º equipo (extensión).');
  end if;

  -- solo una caja ABIERTA puede transicionar a CERRADA
  if v_caja.estado <> 'ABIERTA' then
    return jsonb_build_object('status','error','error','CAJA_ESTADO_INVALIDO','estado',v_caja.estado);
  end if;

  -- ── 2. Anular POR_COBRAR de la caja (o la lista explícita) ──
  with anuladas as (
    update me.ventas
       set forma_pago = 'ANULADO',
       historial_cambios = me._venta_hist_append(historial_cambios, jsonb_build_object(
         'ts', to_jsonb(now()), 'usuario', 'SISTEMA', 'rol', 'SISTEMA', 'cajero', coalesce(v_caja.vendedor, ''),
         'source', 'CIERRE_CAJA', 'accion', 'anular_por_cierre', 'cierre', v_estado_f, 'id_caja', v_id,
         'antes', coalesce(forma_pago, ''),
         'cambios', jsonb_build_array(jsonb_build_object('campo', 'FormaPago', 'antes', coalesce(forma_pago, ''), 'despues', 'ANULADO')),
         'autorizadoPor', null::text,
         'motivo', 'Cierre de caja: falta de pago (venta no culminada)'))
     where upper(forma_pago) = 'POR_COBRAR'
       and ( (v_ids_anular is not null and id_venta = any(v_ids_anular))
             or (v_ids_anular is null and id_caja = v_id) )
    returning id_venta
  )
  select array_agg(id_venta) into v_anulados from anuladas;
  v_anulados := coalesce(v_anulados, array[]::text[]);

  -- ── 3. Efectivo de ventas NO anuladas de la caja (EFECTIVO + parte EFE de MIXTO) ──
  with cobradas as (
    select distinct nullif(btrim(substring(m.obs from 'ticket ([^ ]+)')),'') as id_venta
    from me.movimientos_extra m
    where m.concepto = 'Abono deuda' and coalesce(m.obs,'') <> ''
  )
  select coalesce(sum(
    case
      when upper(v.forma_pago) = 'EFECTIVO' then v.total
      when upper(v.forma_pago) like 'MIXTO%' then coalesce((regexp_match(v.forma_pago,'EFE:([0-9.]+)'))[1]::numeric, 0)
      else 0
    end), 0)
  into v_efe
  from me.ventas v
  where v.id_caja = v_id
    and v.id_venta not in (select id_venta from cobradas where id_venta is not null);

  -- ── 4. Ingresos / egresos ──
  select coalesce(sum(case when tipo='INGRESO' then monto else 0 end),0),
         coalesce(sum(case when tipo='EGRESO'  then monto else 0 end),0)
  into v_ing, v_egr
  from me.movimientos_extra where id_caja = v_id;

  -- ── 5. montoFinal: declarado o auto ──
  v_auto := round(coalesce(v_caja.monto_inicial,0) + v_efe + v_ing - v_egr, 2);
  if p ? 'monto_final' and nullif(btrim(coalesce(p->>'monto_final','')),'') is not null then
    v_final := round((p->>'monto_final')::numeric, 2);
  else
    v_final := v_auto;
  end if;

  -- ── 6. Marcar CERRADA ──
  update me.cajas
     set estado = v_estado_f, monto_final = v_final, fecha_cierre = now()
   where id_caja = v_id;

  -- ── 7. Cancelar cobros ASIGNADO de la caja ──
  update me.creditos_cobro_asignado
     set estado = 'CANCELADO_CIERRE_CAJA', fecha_res = now()
   where caja_destino = v_id and estado = 'ASIGNADO';
  get diagnostics v_cobros = row_count;

  -- ── 8. Efectos idempotentes (descuento stock + guía + pickup WH). Best-effort. ──
  begin
    v_efectos := me.cerrar_caja_efectos(jsonb_build_object('id_caja', v_id));
  exception when others then
    v_efectos := jsonb_build_object('ok', false, 'error', SQLERRM);
  end;

  return jsonb_build_object(
    'status','success','dedup',false,'id_caja',v_id,'estado',v_estado_f,
    'vendedor',v_caja.vendedor,'zona',v_caja.zona_id,'printnode_id',v_caja.printnode_id,
    'monto_inicial',v_caja.monto_inicial,'efectivo_ventas',v_efe,'ingresos',v_ing,'egresos',v_egr,
    'monto_final',v_final,'monto_final_auto',v_auto,'descuadre',round(v_final - v_auto, 2),
    'ids_anulados',to_jsonb(v_anulados),'tickets_anulados',array_length(v_anulados,1),
    'cobros_cancelados',v_cobros,'efectos',v_efectos
  );
end;
$function$;

-- ── me.cerrar_caja_forzado(jsonb) (viva md5 c9075f0ef0c3761435dd9f1601d85cc4) ──
CREATE OR REPLACE FUNCTION me.cerrar_caja_forzado(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_idcaja  text := btrim(coalesce(p->>'idCaja', p->>'id_caja', ''));
  v_clave   text := btrim(coalesce(p->>'claveAdmin', p->>'clave', ''));
  v_motivo  text := btrim(coalesce(p->>'motivo',''));
  v_caja    me.cajas%rowtype;
  v_auth    jsonb; v_cerrpor text;
  v_anulados text[]; v_efe numeric; v_ing numeric; v_egr numeric; v_auto numeric;
  v_cobros int := 0; v_efectos jsonb; v_guia boolean := false;
begin
  if coalesce(me.jwt_app(),'') <> 'MOS' then return jsonb_build_object('ok',false,'error','APP_NO_AUTORIZADA'); end if;
  -- kill-switch: OFF → CIERRE_OFF → _desempacarME null → GAS
  if coalesce((select valor from mos.config where clave='ME_CIERRE_FORZADO_DIRECTO' limit 1),'0') <> '1' then
    return jsonb_build_object('ok',false,'error','CIERRE_OFF');
  end if;
  if v_idcaja = '' then return jsonb_build_object('ok',false,'error','ID_CAJA_REQUERIDO'); end if;
  if v_clave  = '' then return jsonb_build_object('ok',true,'autorizado',false,'error','Clave requerida'); end if;
  -- serializar cierres concurrentes de la MISMA caja (defensa además de los row-locks + kardex único)
  perform pg_advisory_xact_lock(hashtext('cerrarcaja:'||v_idcaja));

  -- 0) validar PIN admin (global+personal, bcrypt, lockout, auditoría)
  v_auth := mos.verificar_clave_admin(v_clave, 'CIERRE_CAJA_FORZADO', v_idcaja, 'MOS', '',
                                      coalesce(nullif(v_motivo,''),'Cierre forzado desde MOS/Cajas'), null, null);
  if coalesce((v_auth->>'autorizado')::boolean, false) <> true then
    return jsonb_build_object('ok',true,'autorizado',false,'error', coalesce(v_auth->>'error','Clave incorrecta'));
  end if;
  v_cerrpor := coalesce(nullif(v_auth->>'nombre',''), 'admin');

  select * into v_caja from me.cajas where id_caja = v_idcaja limit 1;
  if not found then return jsonb_build_object('ok',false,'error','CAJA_NO_ENCONTRADA'); end if;

  -- idempotencia: ya cerrada → dedup SIN tocar stock. ⚠️ NO re-corremos efectos: una caja ya
  -- cerrada YA tuvo su descuento (por el path directo → guard idempotente, o por GAS legacy → SIN
  -- entrada de guard en el kardex). Re-correr descontaría de nuevo las viejas = doble descuento de
  -- stock. El GAS regeneraba la guía solo si faltaba; ese repair no vale el riesgo de doble stock.
  if v_caja.estado in ('CERRADA','CERRADA_AUTO') then
    return jsonb_build_object('ok',true,'autorizado',true,'yaCerrada',true,'idCaja',v_idcaja,
      'estado',v_caja.estado,'montoFinal',v_caja.monto_final,'cerradoPor',v_cerrpor,
      'printNodeId',v_caja.printnode_id,'estacion',v_caja.estacion,'zona',v_caja.zona_id,
      'guiaRegenerada',false,'devueltosACredito',0,'cobrosLiberados',0);
  end if;
  if v_caja.estado <> 'ABIERTA' then
    return jsonb_build_object('ok',false,'error','CAJA_ESTADO_INVALIDO','estado',v_caja.estado);
  end if;

  -- 1) anular POR_COBRAR de la caja (paridad Caja.gs)
  with anuladas as (
    update me.ventas set forma_pago='ANULADO',
       historial_cambios = me._venta_hist_append(historial_cambios, jsonb_build_object(
         'ts', to_jsonb(now()), 'usuario', 'SISTEMA', 'rol', 'SISTEMA', 'cajero', coalesce(v_caja.vendedor, ''),
         'source', 'CIERRE_CAJA', 'accion', 'anular_por_cierre', 'cierre', 'FORZADO', 'id_caja', v_idcaja,
         'antes', coalesce(forma_pago, ''),
         'cambios', jsonb_build_array(jsonb_build_object('campo', 'FormaPago', 'antes', coalesce(forma_pago, ''), 'despues', 'ANULADO')),
         'autorizadoPor', v_cerrpor,
         'motivo', 'Cierre de caja: falta de pago (venta no culminada)'))
     where id_caja = v_idcaja and upper(coalesce(forma_pago,''))='POR_COBRAR'
    returning id_venta
  )
  select coalesce(array_agg(id_venta), array[]::text[]) into v_anulados from anuladas;

  -- 2) efectivo de ventas NO anuladas (EFECTIVO + parte EFE de MIXTO)
  --    [fix doble-conteo] excluye ventas cobradas vía cobro (asignado/directo): su plata es el INGRESO
  --    'Abono deuda', no el efectivo de la venta (si no, 2x). Ver 27_fase2_cerrar_caja.
  with cobradas as (   -- [perf 100x] set materializado + anti-join exacto (ver 27/111)
    select distinct nullif(btrim(substring(m.obs from 'ticket ([^ ]+)')),'') as id_venta
    from me.movimientos_extra m
    where m.concepto = 'Abono deuda' and coalesce(m.obs,'') <> ''
  )
  select coalesce(sum(case
           when upper(v.forma_pago)='EFECTIVO' then v.total
           when upper(v.forma_pago) like 'MIXTO%' then coalesce((regexp_match(v.forma_pago,'EFE:([0-9.]+)'))[1]::numeric,0)
           else 0 end),0)
    into v_efe from me.ventas v
   where v.id_caja = v_idcaja
     and v.id_venta not in (select id_venta from cobradas where id_venta is not null);
  select coalesce(sum(case when tipo='INGRESO' then monto else 0 end),0),
         coalesce(sum(case when tipo='EGRESO'  then monto else 0 end),0)
    into v_ing, v_egr from me.movimientos_extra where id_caja = v_idcaja;
  v_auto := round(coalesce(v_caja.monto_inicial,0) + v_efe + v_ing - v_egr, 2);

  -- 3) cerrar caja + cancelar cobros ASIGNADO de la caja
  update me.cajas set estado='CERRADA', monto_final=v_auto, fecha_cierre=now() where id_caja = v_idcaja;
  update me.creditos_cobro_asignado set estado='CANCELADO_CIERRE_CAJA', fecha_res=now()
   where caja_destino = v_idcaja and estado='ASIGNADO';
  get diagnostics v_cobros = row_count;

  -- 4) efectos idempotentes (stock me.stock_zonas + guía + pickup)
  v_efectos := me.cerrar_caja_efectos(jsonb_build_object('id_caja', v_idcaja));
  v_guia := coalesce((v_efectos->>'ok')::boolean,false) and coalesce((v_efectos->>'vacio')::boolean,false) = false;

  return jsonb_build_object('ok',true,'autorizado',true,'yaCerrada',false,'idCaja',v_idcaja,
    'estado','CERRADA','vendedor',v_caja.vendedor,'estacion',v_caja.estacion,'zona',v_caja.zona_id,
    'printNodeId',v_caja.printnode_id,'montoInicial',v_caja.monto_inicial,
    'efectivoVentas',v_efe,'ingresos',v_ing,'egresos',v_egr,'montoFinal',v_auto,'montoFinalAuto',v_auto,
    'devueltosACredito',coalesce(array_length(v_anulados,1),0),'idsDevueltosACredito',to_jsonb(v_anulados),
    'anulados',coalesce(array_length(v_anulados,1),0),'cobrosLiberados',v_cobros,
    'cerradoPor',v_cerrpor,'guiaRegenerada',v_guia,'efectos',v_efectos->'data',
    'mensaje','Caja cerrada por '||v_cerrpor||' · S/ '||to_char(v_auto,'FM999999990.00'));
end;
$function$;

-- ── mos.control_caja_marcar(jsonb) (viva md5 2e2da88eb3a7c6966ec52042e642c0cc) ──
CREATE OR REPLACE FUNCTION mos.control_caja_marcar(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_usr  text := btrim(coalesce(p->>'usuario', ''));
  v_tipo text := upper(btrim(coalesce(p->>'tipo', '')));
  v_ref  text := btrim(coalesce(p->>'ref', ''));
  v_borrar boolean := p ? 'estado' and jsonb_typeof(p->'estado') = 'null';
  v_est  text := case when jsonb_typeof(p->'estado') = 'string' then upper(btrim(p->>'estado')) end;
  v_nota text := left(nullif(btrim(coalesce(p->>'nota', '')), ''), 500);
  v_sub  text := nullif(coalesce(me.jwt_sub(), ''), '');
  v_ses  text;
  v_coin boolean;
  v_ok   boolean;
  v_old  jsonb;
  v_row  mos.control_caja_revision%rowtype;
begin
  if coalesce(me.jwt_app(), '') <> 'MOS' then
    return jsonb_build_object('ok', false, 'error', 'NO_AUTORIZADO');
  end if;
  if v_usr = '' or not mos._control_caja_rol_ok(v_usr) then
    return jsonb_build_object('ok', false, 'error', 'ROL_NO_AUTORIZADO');
  end if;
  /* [1056] decisión del dueño 27-nov: solo el MASTER marca revisiones (los admins solo leen). */
  if not mos._control_caja_es_master(v_usr) then
    return jsonb_build_object('ok', false, 'error', 'SOLO_MASTER',
      'mensaje', 'Solo el usuario MASTER puede marcar revisiones en el Control de cajas.');
  end if;
  if mos._control_caja_sesion_estado(v_usr) <> 'OK' then
    return jsonb_build_object('ok', false, 'error', 'SOLO_MASTER',
      'mensaje', case mos._control_caja_sesion_estado(v_usr)
                   when 'OTRA_PERSONA' then 'Este equipo tiene abierta la sesión de otra persona: solo el MASTER, desde su propia sesión, puede marcar revisiones.'
                   else 'No se pudo verificar la sesión de este equipo: entra a MOS con tu usuario y vuelve a abrir el reporte.' end);
  end if;
  if v_tipo not in ('CAJA', 'EXTRA', 'VENTA', 'YAPE', 'ANULADO') or v_ref = '' then
    return jsonb_build_object('ok', false, 'error', 'PARAMETROS_INVALIDOS');
  end if;
  if not v_borrar and coalesce(v_est, '') not in ('OK', 'OBSERVADO') then
    return jsonb_build_object('ok', false, 'error', 'ESTADO_INVALIDO');
  end if;

  -- usuario declarado vs equipo del JWT (sub = id del dispositivo; ultima_sesion = quién entró en él)
  if v_sub is not null then
    select nullif(btrim(coalesce(d.ultima_sesion, '')), '') into v_ses
      from mos.dispositivos d where d.id_dispositivo = v_sub limit 1;
    if v_ses is not null then
      v_coin := upper(regexp_replace(v_usr, '[[:space:]]+', ' ', 'g')) = upper(regexp_replace(v_ses, '[[:space:]]+', ' ', 'g'))
             or upper(split_part(v_usr, ' ', 1)) = upper(split_part(v_ses, ' ', 1));
    end if;
  end if;

  v_ok := case v_tipo
    when 'CAJA'    then exists (select 1 from me.cajas where id_caja = v_ref)
    when 'EXTRA'   then exists (select 1 from me.movimientos_extra where id_extra = v_ref)
    when 'VENTA'   then exists (select 1 from me.ventas where id_venta = v_ref)
    when 'ANULADO' then exists (select 1 from me.ventas where id_venta = v_ref and upper(coalesce(forma_pago, '')) like 'ANULADO%')
    when 'YAPE'    then v_ref ~ '^[0-9]{1,18}$' and exists (select 1 from mos.yapes_entrantes where id = v_ref::bigint)
  end;
  if not v_ok then
    return jsonb_build_object('ok', false, 'error', 'REFERENCIA_NO_EXISTE');
  end if;

  perform pg_advisory_xact_lock(hashtext('ctrlcaja:' || v_tipo || ':' || v_ref));
  select to_jsonb(r) into v_old from mos.control_caja_revision r where r.tipo = v_tipo and r.ref = v_ref;

  if v_borrar then
    delete from mos.control_caja_revision where tipo = v_tipo and ref = v_ref;
    if v_old is not null then
      insert into mos.control_caja_revision_log (tipo, ref, accion, estado, nota, usuario, antes,
                                                 jwt_sub, sesion_equipo, coincide_sesion)
        values (v_tipo, v_ref, 'BORRAR', null, v_nota, v_usr, v_old, v_sub, v_ses, v_coin);
    end if;
    return jsonb_build_object('ok', true, 'borrado', v_old is not null, 'tipo', v_tipo, 'ref', v_ref, 'revision', null);
  end if;

  insert into mos.control_caja_revision (tipo, ref, estado, nota, usuario, ts)
    values (v_tipo, v_ref, v_est, v_nota, v_usr, now())
  on conflict (tipo, ref) do update
    set estado = excluded.estado, nota = excluded.nota, usuario = excluded.usuario, ts = excluded.ts
  returning * into v_row;

  insert into mos.control_caja_revision_log (tipo, ref, accion, estado, nota, usuario, antes,
                                             jwt_sub, sesion_equipo, coincide_sesion)
    values (v_tipo, v_ref, 'MARCAR', v_est, v_nota, v_usr, v_old, v_sub, v_ses, v_coin);

  return jsonb_build_object('ok', true, 'tipo', v_tipo, 'ref', v_ref,
    'revision', jsonb_build_object('estado', v_row.estado, 'nota', v_row.nota, 'usuario', v_row.usuario, 'ts', v_row.ts));
end; $function$;

-- ── mos.reporte_cajas_semana(jsonb) (viva md5 c9f9c4f5941e55ba6d81d7f3b86acbd0) ──
CREATE OR REPLACE FUNCTION mos.reporte_cajas_semana(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_usr   text := btrim(coalesce(p->>'usuario', ''));
  v_tz    constant text := 'America/Lima';
  v_now   timestamptz := now();
  v_hoy   date := (now() at time zone 'America/Lima')::date;
  v_desde date;
  v_hasta date;
  v_zona  text := upper(coalesce(nullif(btrim(p->>'zona'), ''), 'TODAS'));
  v_lite  boolean := coalesce(p->>'ventas', '') = 'OBSERVABLES';
  v_res jsonb; v_cajas jsonb; v_extras jsonb; v_ventas jsonb; v_anul jsonb; v_yapes jsonb;
  v_cli jsonb; v_tv jsonb;
  v_pm boolean;
begin
  if coalesce(me.jwt_app(), '') <> 'MOS' then
    return jsonb_build_object('ok', false, 'error', 'NO_AUTORIZADO');
  end if;
  if v_usr = '' or not mos._control_caja_rol_ok(v_usr) then
    return jsonb_build_object('ok', false, 'error', 'ROL_NO_AUTORIZADO');
  end if;
  v_pm := mos._control_caja_puede_marcar(v_usr);
  if v_zona not in ('TODAS', 'ZONA-01', 'ZONA-02') then
    return jsonb_build_object('ok', false, 'error', 'ZONA_INVALIDA');
  end if;
  begin
    v_desde := coalesce(nullif(btrim(p->>'desde'), '')::date, date_trunc('week', v_hoy::timestamp)::date);
    v_hasta := coalesce(nullif(btrim(p->>'hasta'), '')::date, v_hoy);
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'FECHA_INVALIDA');
  end;
  if v_hasta < v_desde or v_hasta - v_desde > 31 then
    return jsonb_build_object('ok', false, 'error', 'RANGO_INVALIDO');
  end if;

  drop table if exists _rcs_k;
  drop table if exists _rcs_v;
  drop table if exists _rcs_e;
  drop table if exists _rcs_y;
  drop table if exists _rcs_cand;
  drop table if exists _rcs_cap;

  -- cajas: apertura o cierre en el rango (Lima) + las ABIERTAS aún (si el rango llega a hoy)
  create temp table _rcs_k on commit drop as
  select k.id_caja, coalesce(k.zona_id, '') zona_id, coalesce(k.vendedor, '') vendedor,
         coalesce(k.estacion, '') estacion, coalesce(k.estado, '') estado,
         k.fecha_apertura, k.fecha_cierre,
         round(coalesce(k.monto_inicial, 0), 2) monto_inicial, k.monto_final,
         (k.fecha_apertura at time zone v_tz)::date dia
    from me.cajas k
   where k.zona_id like 'ZONA-%'
     and (v_zona = 'TODAS' or k.zona_id = v_zona)
     and ( (k.fecha_apertura at time zone v_tz)::date between v_desde and v_hasta
        or (k.fecha_cierre at time zone v_tz)::date between v_desde and v_hasta
        or (k.estado = 'ABIERTA' and v_hasta >= v_hoy) );
  create unique index on _rcs_k (id_caja);

  -- zona/día con captor Yape activo (equipo activo que captura + al menos 1 Yape ese día)
  create temp table _rcs_cap on commit drop as
  select distinct y.zona, y.dia
    from mos.yapes_entrantes y
   where y.dia between (select coalesce(min(dia), v_desde) from _rcs_k) and v_hasta
     and exists (select 1 from mos.yape_dispositivos d
                  where d.activo and d.captura_yapes and d.zona = y.zona);

  -- ventas de esas cajas
  create temp table _rcs_v on commit drop as
  with b as (
    select v.id_venta, v.id_caja, coalesce(nullif(v.zona_id, ''), k.zona_id) zona_id, v.fecha,
           coalesce(v.vendedor, '') vendedor, coalesce(v.correlativo, '') correlativo,
           coalesce(nullif(v.tipo_doc, ''), 'NOTA_DE_VENTA') tipo_doc,
           coalesce(v.cliente_doc, '') cliente_doc, coalesce(v.cliente_nombre, '') cliente_nombre,
           round(coalesce(v.total, 0), 2) total, coalesce(v.forma_pago, '') forma_pago,
           upper(btrim(coalesce(v.forma_pago, ''))) fp,
           v.nf_estado, coalesce(v.obs, '') obs, v.historial_cambios,
           k.fecha_cierre caja_cierre,
           (v.fecha at time zone v_tz)::date dia,
           false tardio
      from me.ventas v
      join _rcs_k k on k.id_caja = v.id_caja
    union all
    -- anulaciones TARDÍAS: venta de una caja de antes del rango, anulada dentro del rango
    -- (prefiltro por updated_at, que me.anular_venta pone en now(); el filtro fino es el ts del historial)
    select v.id_venta, v.id_caja, coalesce(nullif(v.zona_id, ''), k2.zona_id), v.fecha,
           coalesce(v.vendedor, ''), coalesce(v.correlativo, ''),
           coalesce(nullif(v.tipo_doc, ''), 'NOTA_DE_VENTA'),
           coalesce(v.cliente_doc, ''), coalesce(v.cliente_nombre, ''),
           round(coalesce(v.total, 0), 2), coalesce(v.forma_pago, ''),
           upper(btrim(coalesce(v.forma_pago, ''))),
           v.nf_estado, coalesce(v.obs, ''), v.historial_cambios,
           k2.fecha_cierre, (v.fecha at time zone v_tz)::date,
           true
      from me.ventas v
      join me.cajas k2 on k2.id_caja = v.id_caja
     where v.forma_pago = 'ANULADO'
       and (v.updated_at at time zone v_tz)::date between v_desde and v_hasta
       and k2.zona_id like 'ZONA-%'
       and (v_zona = 'TODAS' or k2.zona_id = v_zona)
       and not exists (select 1 from _rcs_k kk where kk.id_caja = v.id_caja)
  ), m as (
    select b.*,
           case when b.fp like 'ANULADO%' then 'ANULADO'
                when b.fp in ('', 'EFECTIVO') then 'EFECTIVO'
                when b.fp = 'VIRTUAL' then 'VIRTUAL'
                when b.fp in ('CREDITO', 'PLANILLA') then 'CREDITO'
                when b.fp = 'POR_COBRAR' then 'POR_COBRAR'
                when b.fp like 'MIXTO%' then 'MIXTO'
                else 'VIRTUAL' end metodo,
           me._monto_virtual(b.forma_pago, b.total) vir_raw,
           (btrim(b.cliente_doc) !~ '^[0]*$' and btrim(b.cliente_doc) not in ('66666', '99999999')
             and upper(btrim(b.cliente_nombre)) not in ('', 'VARIOS', 'CLIENTES VARIOS', 'CLIENTE VARIOS')) cli_ok
      from b
  )
  select m.*,
         round(case when m.metodo = 'EFECTIVO' then m.total
                    when m.metodo = 'MIXTO' then
                      coalesce(((regexp_match(m.forma_pago, 'EFE:[[:space:]]*([0-9]+(?:\.[0-9]+)?)', 'i'))[1])::numeric,
                               m.total - coalesce(m.vir_raw, 0))
                    else 0 end, 2) efe,
         round(case when m.metodo = 'VIRTUAL' then m.total
                    when m.metodo = 'MIXTO' then coalesce(m.vir_raw, 0)
                    else 0 end, 2) vir,
         round(case when upper(m.forma_pago) = 'EFECTIVO' then m.total
                    when upper(m.forma_pago) like 'MIXTO%'
                      then coalesce((regexp_match(m.forma_pago, 'EFE:([0-9.]+)'))[1]::numeric, 0)
                    else 0 end, 2) efe_arqueo,
         ab.id_caja abono_caja,
         case when m.metodo = 'ANULADO' then null
              when ab.id_caja is not null and y1.id is null and yg.id_yape is null then null
              else m.vir_raw end vir_ver,
         coalesce(y1.id, yg.id_yape) id_yape,
         exists (select 1 from _rcs_cap c where c.zona = m.zona_id and c.dia = m.dia) captor,
         an.e anul_hist,
         mos._control_caja_ts(an.e->>'ts') anul_ts,
         (an.e is not null and btrim(coalesce(an.e->>'ts', '')) <> ''
           and mos._control_caja_ts(an.e->>'ts') is null) anul_ts_ilegible
    from m
    left join (
      select distinct on (a.id_venta) a.id_venta, a.id_caja
        from (select nullif(btrim(substring(x.obs from 'ticket ([^ ]+)')), '') id_venta, x.id_caja, x.ts
                from me.movimientos_extra x
               where x.concepto = 'Abono deuda' and coalesce(x.obs, '') <> '') a
       where a.id_venta is not null
       order by a.id_venta, a.ts) ab on ab.id_venta = m.id_venta
    left join lateral (
      select y.id from mos.yapes_entrantes y
       where y.id_venta = m.id_venta and y.estado = 'MATCHEADO' limit 1) y1 on true
    left join lateral (
      select yv.id_yape from mos.yape_ventas yv where yv.id_venta = m.id_venta) yg on true
    left join lateral (
      select h.e from jsonb_array_elements(case when jsonb_typeof(m.historial_cambios) = 'array'
                                                then m.historial_cambios else '[]'::jsonb end)
                      with ordinality h(e, o)
       where m.metodo = 'ANULADO'
         and exists (select 1 from jsonb_array_elements(case when jsonb_typeof(h.e->'cambios') = 'array'
                                                             then h.e->'cambios' else '[]'::jsonb end) c
                      where upper(coalesce(c->>'despues', '')) like 'ANULADO%')
       order by h.o desc limit 1) an on true
   where not m.tardio
      or (mos._control_caja_ts(an.e->>'ts') at time zone v_tz)::date between v_desde and v_hasta;
  create index on _rcs_v (id_caja);

  -- candidatos de Yape para virtuales sin verificar (solo lectura)
  create temp table _rcs_cand on commit drop as
  with sv as (
    select v.id_venta, v.id_caja, v.zona_id, v.fecha, v.vir_ver
      from _rcs_v v
     where v.metodo in ('VIRTUAL', 'MIXTO') and v.vir_ver is not null and v.vir_ver > 0 and v.id_yape is null
  )
  select s.id_venta, y.id, y.monto, coalesce(y.pagador, '') pagador, y.ts_notificacion ts, null::text combo_con,
         null::bigint combo_yape
    from sv s
    join mos.yapes_entrantes y
      on y.estado in ('NUEVO', 'AMBIGUO') and y.monto is not null and y.zona = s.zona_id
     and y.ts_notificacion between s.fecha - interval '20 minutes' and s.fecha + interval '20 minutes'
     and round(y.monto, 1) = round(s.vir_ver, 1)
  union all
  select s.id_venta, y.id, y.monto, coalesce(y.pagador, ''), y.ts_notificacion, s2.id_venta, null::bigint
    from sv s
    join sv s2 on s2.id_caja = s.id_caja and s2.id_venta <> s.id_venta
              and s2.fecha between s.fecha - interval '20 minutes' and s.fecha + interval '20 minutes'
    join mos.yapes_entrantes y
      on y.estado in ('NUEVO', 'AMBIGUO') and y.monto is not null and y.zona = s.zona_id
     and y.ts_notificacion between least(s.fecha, s2.fecha) - interval '20 minutes'
                               and greatest(s.fecha, s2.fecha) + interval '20 minutes'
     and round(y.monto, 1) = round(s.vir_ver + s2.vir_ver, 1)
     and round(y.monto, 1) <> round(s.vir_ver, 1)
  union all
  select s.id_venta, y.id, y.monto, coalesce(y.pagador, ''), y.ts_notificacion, null::text, y2.id
    from sv s
    join mos.yapes_entrantes y
      on y.estado in ('NUEVO', 'AMBIGUO') and y.monto is not null and y.zona = s.zona_id
     and y.ts_notificacion between s.fecha - interval '20 minutes' and s.fecha + interval '20 minutes'
     and y.monto < s.vir_ver and s.vir_ver >= 20
    join mos.yapes_entrantes y2
      on y2.id <> y.id and y2.estado in ('NUEVO', 'AMBIGUO') and y2.monto is not null and y2.zona = s.zona_id
     and y2.ts_notificacion between s.fecha - interval '20 minutes' and s.fecha + interval '20 minutes'
     and round(y.monto + y2.monto, 1) = round(s.vir_ver, 1);

  -- extras de esas cajas con flags
  create temp table _rcs_e on commit drop as
  with b as (
    select x.id_extra, x.id_caja, coalesce(nullif(x.zona_id, ''), k.zona_id) zona_id,
           coalesce(x.ts, x.created_at) ts, upper(coalesce(nullif(x.tipo, ''), 'EGRESO')) tipo,
           round(coalesce(x.monto, 0), 2) monto, coalesce(x.concepto, '') concepto, coalesce(x.obs, '') obs,
           coalesce(x.registrado_por, '') registrado_por,
           me._movext_editado(x.historial_cambios) editado,
           exists (select 1 from jsonb_array_elements(me._movext_hist(x.historial_cambios)) h
                    where upper(coalesce(h->>'accion', '')) = 'CREAR') desde_mos,
           k.vendedor cajero, k.fecha_cierre, x.tipo tipo_raw, false tardio
      from me.movimientos_extra x
      join _rcs_k k on k.id_caja = x.id_caja
    union all
    -- extras TARDÍOS: caja de antes del rango, extra registrado dentro del rango
    select x.id_extra, x.id_caja, coalesce(nullif(x.zona_id, ''), k2.zona_id),
           coalesce(x.ts, x.created_at), upper(coalesce(nullif(x.tipo, ''), 'EGRESO')),
           round(coalesce(x.monto, 0), 2), coalesce(x.concepto, ''), coalesce(x.obs, ''),
           coalesce(x.registrado_por, ''),
           me._movext_editado(x.historial_cambios),
           exists (select 1 from jsonb_array_elements(me._movext_hist(x.historial_cambios)) h
                    where upper(coalesce(h->>'accion', '')) = 'CREAR'),
           coalesce(k2.vendedor, ''), k2.fecha_cierre, x.tipo, true
      from me.movimientos_extra x
      join me.cajas k2 on k2.id_caja = x.id_caja
     where (coalesce(x.ts, x.created_at) at time zone v_tz)::date between v_desde and v_hasta
       and k2.zona_id like 'ZONA-%'
       and (v_zona = 'TODAS' or k2.zona_id = v_zona)
       and not exists (select 1 from _rcs_k kk where kk.id_caja = x.id_caja)
  )
  select b.*,
         array_remove(array[
           case when (b.concepto || ' ' || b.obs) ~* 'cierr' then 'CIERRE' end,
           case when b.tipo = 'EGRESO'
                 and length(regexp_replace(b.concepto, '[^[:alpha:]]', '', 'g')) < 4 then 'EGRESO_SIN_CONCEPTO' end,
           case when b.editado then 'EDITADO' end,
           case when b.tipo = 'EGRESO' and b.monto > 100 then 'EGRESO_MAYOR_100' end,
           case when b.fecha_cierre is not null and b.ts > b.fecha_cierre then 'POST_CIERRE' end,
           case when b.desde_mos then 'DESDE_MOS' end,
           case when b.registrado_por <> ''
                 and upper(regexp_replace(btrim(b.registrado_por), '[[:space:]]+', ' ', 'g'))
                  <> upper(regexp_replace(btrim(b.cajero), '[[:space:]]+', ' ', 'g')) then 'OTRO_USUARIO' end,
           case when b.concepto not in ('Retiro jefe', 'Pago proveedor', 'Gasto operativo', 'Fondo cambio',
                                        'Abono deuda', 'Adelanto cliente', 'Retorno efectivo', 'Otro ingreso')
                then 'CONCEPTO_LIBRE' end,
           case when b.obs ~* '\y(desayuno|almuerzo|cena|adelanto|pasaje|men[uú])\y' then 'CONSUMO_PERSONAL' end,
           case when b.tardio then 'TARDIO_OTRA_SEMANA' end
         ], null) flags
    from b;

  -- Yapes leídos por el captor en el rango
  create temp table _rcs_y on commit drop as
  select y.id, coalesce(y.zona, '') zona, y.ts_notificacion ts, y.ts_recibido, y.monto,
         coalesce(y.pagador, '') pagador, coalesce(y.estado, '') estado, y.id_venta,
         coalesce(y.match_por, '') match_por, coalesce(y.dispositivo, '') dispositivo,
         coalesce((select jsonb_agg(jsonb_build_object('id_venta', v.id_venta, 'correlativo', coalesce(v.correlativo, ''),
                                     'total', round(coalesce(v.total, 0), 2),
                                     'vir', round(coalesce(me._monto_virtual(v.forma_pago, v.total), 0), 2),
                                     'id_caja', v.id_caja, 'vendedor', coalesce(v.vendedor, ''))
                                   order by v.fecha)
                     from (select y.id_venta x where y.id_venta is not null
                           union
                           select yv.id_venta from mos.yape_ventas yv where yv.id_yape = y.id) ids
                     join me.ventas v on v.id_venta = ids.x),
                  '[]'::jsonb) tickets
    from mos.yapes_entrantes y
   where y.dia between v_desde and v_hasta
     and (v_zona = 'TODAS' or y.zona = v_zona);

  -- ── cajas ──
  with ag as (
    select k.id_caja ag_caja,
           count(v.id_venta) filter (where v.metodo <> 'ANULADO') ventas_n,
           coalesce(sum(v.total) filter (where v.metodo <> 'ANULADO'), 0) ventas_total,
           coalesce(sum(v.total) filter (where v.metodo = 'EFECTIVO'), 0) m_efe,
           coalesce(sum(v.total) filter (where v.metodo = 'VIRTUAL'), 0) m_vir,
           coalesce(sum(v.total) filter (where v.metodo = 'CREDITO'), 0) m_cre,
           coalesce(sum(v.total) filter (where v.metodo = 'POR_COBRAR'), 0) m_pc,
           coalesce(sum(v.total) filter (where v.metodo = 'MIXTO'), 0) m_mix,
           coalesce(sum(v.total) filter (where v.fp = 'PLANILLA'), 0) planilla,
           count(v.id_venta) filter (where v.fp = 'ANULADO') anul_n,
           coalesce(sum(v.total) filter (where v.fp = 'ANULADO'), 0) anul_total,
           coalesce(max(v.total) filter (where v.fp = 'ANULADO'), 0) anul_max,
           count(v.id_venta) filter (where v.fp = 'ANULADO' and coalesce(v.anul_hist->>'source', '') <> 'CIERRE_CAJA') anul_man_n,
           coalesce(sum(v.total) filter (where v.fp = 'ANULADO' and coalesce(v.anul_hist->>'source', '') <> 'CIERRE_CAJA'), 0) anul_man_total,
           coalesce(max(v.total) filter (where v.fp = 'ANULADO' and coalesce(v.anul_hist->>'source', '') <> 'CIERRE_CAJA'), 0) anul_man_max,
           count(v.id_venta) filter (where v.fp = 'ANULADO' and v.anul_hist->>'source' = 'CIERRE_CAJA') anul_cierre_n,
           count(v.id_venta) filter (where v.fp = 'ANULADO_CONVERSION') conv_n,
           count(v.id_venta) filter (where v.fp = 'ANULADO' and v.caja_cierre is not null
                                       and v.anul_ts > v.caja_cierre) anul_post,
           coalesce(sum(v.efe_arqueo) filter (where v.abono_caja is null), 0) efe_arqueo,
           coalesce(sum(v.efe_arqueo) filter (where v.abono_caja is not null), 0) abonado_otra,
           count(distinct (v.cliente_doc, v.cliente_nombre)) filter (where v.metodo <> 'ANULADO' and v.cli_ok) clientes_n,
           count(v.id_venta) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null and v.id_yape is not null) vv_n,
           count(v.id_venta) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null and v.id_yape is null and v.captor) vsv_n,
           coalesce(sum(v.vir_ver) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null and v.id_yape is null and v.captor), 0) vsv_total,
           count(v.id_venta) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null and v.id_yape is null and not v.captor) vsc_n,
           count(v.id_venta) filter (where v.metodo in ('CREDITO', 'POR_COBRAR') and not v.cli_ok) cred_sin_cli
      from _rcs_k k
      left join _rcs_v v on v.id_caja = k.id_caja
     group by k.id_caja
  ), ex as (
    select k.id_caja,
           count(e.id_extra) extras_n,
           coalesce(sum(e.monto) filter (where e.tipo = 'INGRESO'), 0) ing,
           coalesce(sum(e.monto) filter (where e.tipo = 'EGRESO'), 0) egr,
           coalesce(sum(e.monto) filter (where e.tipo = 'INGRESO_VIRTUAL'), 0) ing_v,
           coalesce(sum(e.monto) filter (where e.tipo = 'EGRESO_VIRTUAL'), 0) egr_v,
           coalesce(sum(e.monto) filter (where e.tipo_raw = 'INGRESO'), 0) arq_ing,
           coalesce(sum(e.monto) filter (where e.tipo_raw = 'EGRESO'), 0) arq_egr,
           count(e.id_extra) filter (where 'CIERRE' = any (e.flags)) ext_cierre,
           count(e.id_extra) filter (where exists (select 1 from unnest(e.flags) f
                                                    where mos._control_caja_nivel(f) = 'MEDIA')) ext_media,
           count(e.id_extra) filter (where 'POST_CIERRE' = any (e.flags)) ext_post,
           count(e.id_extra) filter (where e.desde_mos) ext_mos
      from _rcs_k k
      left join _rcs_e e on e.id_caja = k.id_caja
     group by k.id_caja
  ), ya as (
    -- cada Yape sin venta se atribuye a UNA caja: la de su zona abierta en ese momento con apertura más reciente
    select distinct on (y.id) y.id, k.id_caja
      from mos.yapes_entrantes y
      join _rcs_k k
        on y.zona = k.zona_id
       and y.ts_notificacion >= k.fecha_apertura
       and y.ts_notificacion <= coalesce(k.fecha_cierre, v_now)
     where y.estado in ('NUEVO', 'AMBIGUO') and y.monto is not null
       and y.ts_notificacion < v_now - interval '30 minutes'
       and y.ts_notificacion >= (select min(fecha_apertura) from _rcs_k)
     order by y.id, k.fecha_apertura desc, k.id_caja
  ), ys as (
    select ya.id_caja, count(*) yapes_sin_venta from ya group by ya.id_caja
  ), za as (
    -- promedio de anulaciones por caja de cada zona en el rango (para la alerta relativa)
    select k.zona_id, avg(coalesce(ag2.anul_man_n, 0)) prom_anul
      from _rcs_k k join ag ag2 on ag2.ag_caja = k.id_caja
     group by k.zona_id
  ), c as (
    select k.*, ag.*, ex.extras_n, ex.ing, ex.egr, ex.ing_v, ex.egr_v, ex.ext_cierre, ex.ext_media,
           ex.ext_post, ex.ext_mos, coalesce(ys.yapes_sin_venta, 0) yapes_sin_venta,
           coalesce(za.prom_anul, 0) prom_anul,
           round(k.monto_inicial + ag.efe_arqueo + ex.arq_ing - ex.arq_egr, 2) esperado
      from _rcs_k k
      join ag on ag.ag_caja = k.id_caja
      join ex on ex.id_caja = k.id_caja
      left join ys on ys.id_caja = k.id_caja
      left join za on za.zona_id = k.zona_id
  ), al as (
    select c.id_caja, coalesce(jsonb_agg(jsonb_build_object('codigo', a.codigo,
                                   'nivel', coalesce(a.nivel, mos._control_caja_nivel(a.codigo)), 'texto', a.texto)
                                   order by case coalesce(a.nivel, mos._control_caja_nivel(a.codigo))
                                              when 'ALTA' then 1 when 'MEDIA' then 2 else 3 end, a.codigo)
                                 filter (where a.codigo is not null), '[]'::jsonb) alertas
      from c
      left join lateral (values
        (case when c.estado = 'ABIERTA' and v_now - c.fecha_apertura > interval '14 hours' then 'ABIERTA_MAS_14H' end, null::text,
         'Caja abierta hace ' || round(extract(epoch from (v_now - c.fecha_apertura)) / 3600, 1) || ' h'),
        (case when c.estado = 'ABIERTA' and c.dia < v_hoy then 'ABIERTA_DIA_ANTERIOR' end, null,
         'Caja abierta desde el ' || to_char(c.dia, 'DD/MM') || ' y no se cerró'),
        (case when c.estado <> 'ABIERTA' and c.monto_final is not null and round(c.monto_final - c.esperado, 2) <> 0
              then 'DIFERENCIA' end,
         case when abs(c.monto_final - c.esperado) >= 5 then 'ALTA' else 'MEDIA' end,
         'Cerró con S/ ' || to_char(c.monto_final, 'FM999999990.00') || ' y el arqueo da S/ '
           || to_char(c.esperado, 'FM999999990.00') || ' (diferencia S/ '
           || to_char(round(c.monto_final - c.esperado, 2), 'FM999999990.00') || ')'),
        (case when c.esperado < 0 then 'ESPERADO_NEGATIVO' end, null,
         'El efectivo esperado es negativo: S/ ' || to_char(c.esperado, 'FM999999990.00')),
        (case when c.ext_cierre > 0 then 'EXTRA_CIERRE' end, null,
         c.ext_cierre || ' extra(s) mencionan el cierre: posible doble resta del efectivo'),
        (case when c.ext_media > 0 then 'EXTRAS_OBSERVADOS' end, null,
         c.ext_media || ' extra(s) observados (editados, sin concepto, egreso > S/ 100 o después del cierre)'),
        (case when c.vsv_n > 0 then 'VIRTUAL_SIN_YAPE' end, null,
         c.vsv_n || ' venta(s) virtual(es) sin Yape que las verifique (S/ ' || to_char(c.vsv_total, 'FM999999990.00') || ')'),
        (case when c.yapes_sin_venta > 0 then 'YAPE_SIN_VENTA' end, null,
         c.yapes_sin_venta || ' Yape(s) recibidos con la caja abierta y sin venta después de 30 min'),
        (case when (c.anul_man_n >= 3
                    and (c.anul_man_n > 2 * c.prom_anul or c.anul_man_n > 0.05 * (c.ventas_n + c.anul_man_n)))
                    or c.anul_man_max > 50 then 'ANULACIONES' end, null,
         c.anul_man_n || ' anulación(es) manual(es) por S/ ' || to_char(c.anul_man_total, 'FM999999990.00')
           || ' (promedio de la zona ' || to_char(round(c.prom_anul, 1), 'FM9990.0') || ' por caja; '
           || to_char(round(100.0 * c.anul_man_n / greatest(c.ventas_n + c.anul_man_n, 1), 1), 'FM9990.0') || ' % de los tickets)'
           || case when c.anul_man_max > 50 then ' · una de S/ ' || to_char(c.anul_man_max, 'FM999999990.00') else '' end),
        (case when c.cred_sin_cli > 0 then 'CREDITO_SIN_CLIENTE' end, null,
         c.cred_sin_cli || ' venta(s) a crédito o por cobrar sin cliente identificado'),
        (case when c.ext_post + c.anul_post > 0 then 'POST_CIERRE' end, null,
         'Después del cierre: ' || c.ext_post || ' extra(s) y ' || c.anul_post || ' anulación(es)'),
        (case when c.estado = 'CERRADA_AUTO' then 'CERRADA_AUTO' end, null,
         'La caja la cerró el sistema, no el cajero'),
        (case when c.vsc_n > 0 then 'SIN_CAPTOR' end, null,
         c.vsc_n || ' venta(s) virtual(es) sin captor Yape en la zona ese día: no se pueden verificar'),
        (case when c.ext_mos > 0 then 'EXTRA_DESDE_MOS' end, null,
         c.ext_mos || ' extra(s) creados desde MOS')
      ) a(codigo, nivel, texto) on true
     group by c.id_caja
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id_caja', c.id_caja, 'zona_id', c.zona_id, 'vendedor', c.vendedor, 'estacion', c.estacion,
           'estado', c.estado, 'fecha_apertura', c.fecha_apertura, 'fecha_cierre', c.fecha_cierre,
           'horas', round(extract(epoch from (coalesce(c.fecha_cierre, v_now) - c.fecha_apertura)) / 3600, 1),
           'monto_inicial', c.monto_inicial, 'monto_final', c.monto_final,
           'esperado_efectivo', c.esperado,
           'diferencia', case when c.estado <> 'ABIERTA' and c.monto_final is not null
                              then round(c.monto_final - c.esperado, 2) end,
           'ventas_n', c.ventas_n, 'ventas_total', round(c.ventas_total, 2),
           'por_metodo', jsonb_build_object('EFECTIVO', round(c.m_efe, 2), 'VIRTUAL', round(c.m_vir, 2),
                                            'CREDITO', round(c.m_cre, 2), 'POR_COBRAR', round(c.m_pc, 2),
                                            'MIXTO', round(c.m_mix, 2)),
           'anulados_n', c.anul_n, 'anulados_total', round(c.anul_total, 2),
           'anulados_manuales_n', c.anul_man_n, 'anulados_cierre_n', c.anul_cierre_n,
           'extras_n', c.extras_n, 'extras_ingreso', round(c.ing, 2), 'extras_egreso', round(c.egr, 2),
           'clientes_n', c.clientes_n,
           'virtual_verificado_n', c.vv_n, 'virtual_sin_verificar_n', c.vsv_n,
           'virtual_sin_verificar_total', round(c.vsv_total, 2),
           'alertas', al.alertas,
           'revision', (select jsonb_build_object('estado', r.estado, 'nota', r.nota, 'usuario', r.usuario, 'ts', r.ts)
                          from mos.control_caja_revision r where r.tipo = 'CAJA' and r.ref = c.id_caja),
           'efectivo_ventas', round(c.efe_arqueo, 2),
           'abonado_en_otra_caja', round(c.abonado_otra, 2),
           'extras_ingreso_virtual', round(c.ing_v, 2), 'extras_egreso_virtual', round(c.egr_v, 2),
           'planilla', round(c.planilla, 2), 'conversiones_n', c.conv_n,
           'virtual_sin_captor_n', c.vsc_n
         ) order by c.fecha_apertura, c.zona_id), '[]'::jsonb)
    into v_cajas
    from c join al on al.id_caja = c.id_caja;

  -- ── extras ──
  select coalesce(jsonb_agg(jsonb_build_object(
           'id_extra', e.id_extra, 'id_caja', e.id_caja, 'zona_id', e.zona_id, 'ts', e.ts, 'tipo', e.tipo,
           'monto', e.monto, 'concepto', e.concepto, 'obs', e.obs, 'registrado_por', e.registrado_por,
           'editado', e.editado, 'flags', to_jsonb(e.flags),
           'nivel', (select case when bool_or(mos._control_caja_nivel(f) = 'ALTA') then 'ALTA'
                                 when bool_or(mos._control_caja_nivel(f) = 'MEDIA') then 'MEDIA'
                                 when count(*) > 0 then 'BAJA' end
                       from unnest(e.flags) f),
           'desde_mos', e.desde_mos,
           'tardio', e.tardio,
           'revision', (select jsonb_build_object('estado', r.estado, 'nota', r.nota, 'usuario', r.usuario, 'ts', r.ts)
                          from mos.control_caja_revision r where r.tipo = 'EXTRA' and r.ref = e.id_extra)
         ) order by e.ts nulls last, e.id_extra), '[]'::jsonb)
    into v_extras
    from _rcs_e e;

  -- ── ventas ──
  select coalesce(jsonb_agg(jsonb_build_object(
           'id_venta', v.id_venta, 'id_caja', v.id_caja, 'zona_id', v.zona_id, 'fecha', v.fecha,
           'vendedor', v.vendedor, 'correlativo', v.correlativo, 'tipo_doc', v.tipo_doc,
           'cliente_doc', v.cliente_doc, 'cliente_nombre', v.cliente_nombre, 'total', v.total,
           'forma_pago', v.forma_pago, 'metodo', v.metodo, 'efe', v.efe, 'vir', v.vir,
           'verificado', case when v.metodo = 'ANULADO' or v.vir_ver is null then null
                              when v.id_yape is not null then true
                              when not v.captor then null
                              else false end,
           'estado_virtual', case when v.metodo <> 'ANULADO' and v.vir_ver is null and v.vir_raw is not null
                                  then 'COBRO_ABONO'
                                  when v.metodo = 'ANULADO' or v.vir_ver is null then null
                                  when v.id_yape is not null then 'VERIFICADO'
                                  when not v.captor then 'SIN_CAPTOR'
                                  else 'SIN_VERIFICAR' end,
           'id_yape', v.id_yape, 'nf_estado', v.nf_estado,
           'cobrado_en', v.abono_caja,
           'flags', to_jsonb(array_remove(array[
              case when v.metodo in ('CREDITO', 'POR_COBRAR') and not v.cli_ok then 'CREDITO_SIN_CLIENTE' end,
              case when v.metodo <> 'ANULADO' and v.vir_ver is not null and v.id_yape is null and v.captor then 'VIRTUAL_SIN_YAPE' end,
              case when v.fp = 'ANULADO' and v.total > 50 then 'ANULADO_MAYOR_50' end,
              case when v.fp = 'ANULADO' and v.caja_cierre is not null
                    and v.anul_ts > v.caja_cierre then 'ANULADO_POST_CIERRE' end,
              case when v.anul_ts_ilegible then 'TS_ILEGIBLE' end,
              case when v.abono_caja is not null then 'COBRADO_EN_OTRA_CAJA' end], null)),
           'yapes', case when v.id_yape is not null then
                      (select jsonb_agg(jsonb_build_object('id', y.id, 'monto', y.monto, 'pagador', coalesce(y.pagador, ''),
                                                           'ts', y.ts_notificacion))
                         from mos.yapes_entrantes y where y.id = v.id_yape) end,
           'candidatos', case when v.metodo <> 'ANULADO' and v.vir_ver is not null and v.id_yape is null then
                           (select coalesce(jsonb_agg(jsonb_build_object('id', cd.id, 'monto', cd.monto, 'pagador', cd.pagador,
                                                                         'ts', cd.ts, 'combo_con', cd.combo_con,
                                                                         'combo_yape', cd.combo_yape)
                                                      order by abs(extract(epoch from (cd.ts - v.fecha)))), '[]'::jsonb)
                              from _rcs_cand cd where cd.id_venta = v.id_venta) end,
           'revision', (select jsonb_build_object('estado', r.estado, 'nota', r.nota, 'usuario', r.usuario, 'ts', r.ts)
                          from mos.control_caja_revision r where r.tipo = 'VENTA' and r.ref = v.id_venta)
         ) order by v.fecha, v.id_venta), '[]'::jsonb)
    into v_ventas
    from _rcs_v v
   where not v.tardio
     and (not v_lite
      or v.metodo <> 'EFECTIVO'
      or (v.metodo in ('CREDITO', 'POR_COBRAR') and not v.cli_ok)
      or v.abono_caja is not null
      or exists (select 1 from mos.control_caja_revision r where r.tipo = 'VENTA' and r.ref = v.id_venta));

  -- ── anulados (solo ANULADO real; ANULADO_CONVERSION no es anulación) ──
  select coalesce(jsonb_agg(jsonb_build_object(
           'id_venta', v.id_venta, 'id_caja', v.id_caja, 'zona_id', v.zona_id, 'fecha', v.fecha,
           'vendedor', v.vendedor, 'correlativo', v.correlativo, 'cliente_nombre', v.cliente_nombre,
           'total', v.total,
           'anulado_por', nullif(btrim(coalesce(v.anul_hist->>'usuario', '')), ''),
           'anulado_ts', v.anul_ts,
           'anulado_ts_raw', v.anul_hist->>'ts',
           'tardio', v.tardio,
           'flags', to_jsonb(array_remove(array[
              case when v.total > 50 then 'ANULADO_MAYOR_50' end,
              case when v.caja_cierre is not null and v.anul_ts > v.caja_cierre then 'ANULADO_POST_CIERRE' end,
              case when v.anul_ts_ilegible then 'TS_ILEGIBLE' end,
              case when v.anul_hist is null then 'SIN_HISTORIAL' end,
              case when v.anul_hist->>'source' = 'CIERRE_CAJA' then 'ANULADO_POR_CIERRE' end,
              case when v.tardio then 'TARDIO_OTRA_SEMANA' end], null)),
           'motivo', coalesce(nullif(btrim(coalesce(v.anul_hist->>'motivo', '')), ''), nullif(btrim(v.obs), '')),
           'antes', (select c->>'antes' from jsonb_array_elements(case when jsonb_typeof(v.anul_hist->'cambios') = 'array'
                                                                      then v.anul_hist->'cambios' else '[]'::jsonb end) c
                      where upper(coalesce(c->>'despues', '')) like 'ANULADO%' limit 1),
           'autorizado_por', case jsonb_typeof(v.anul_hist->'autorizadoPor')
                               when 'object' then v.anul_hist->'autorizadoPor'->>'nombre'
                               when 'string' then v.anul_hist->>'autorizadoPor' end,
           'source', v.anul_hist->>'source',
           'sin_historial', v.anul_hist is null,
           'automatico', coalesce(v.anul_hist->>'source', '') = 'CIERRE_CAJA',
           'cajero', nullif(btrim(coalesce(v.anul_hist->>'cajero', '')), ''),
           'revision', (select jsonb_build_object('estado', r.estado, 'nota', r.nota, 'usuario', r.usuario, 'ts', r.ts)
                          from mos.control_caja_revision r where r.tipo = 'ANULADO' and r.ref = v.id_venta)
         ) order by v.fecha, v.id_venta), '[]'::jsonb)
    into v_anul
    from _rcs_v v
   where v.fp = 'ANULADO';

  -- ── Yapes ──
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', y.id, 'zona', y.zona, 'ts', y.ts, 'ts_recibido', y.ts_recibido, 'monto', y.monto,
           'pagador', y.pagador, 'estado', y.estado, 'id_venta', y.id_venta, 'match_por', y.match_por,
           'dispositivo', y.dispositivo, 'tickets', y.tickets,
           'suma_tickets', s.suma,
           'diferencia', case when jsonb_array_length(y.tickets) > 0 and y.monto is not null
                              then round(y.monto - s.suma, 2) end,
           'flags', to_jsonb(array_remove(array[
              case when y.estado in ('NUEVO', 'AMBIGUO') and y.monto is not null
                    and y.ts < v_now - interval '30 minutes' then 'SIN_VENTA_30M' end,
              case when jsonb_array_length(y.tickets) > 0 and y.monto is not null
                    and round(y.monto, 1) <> round(s.suma, 1) then 'DIFERENCIA_TICKETS' end], null)),
           'revision', (select jsonb_build_object('estado', r.estado, 'nota', r.nota, 'usuario', r.usuario, 'ts', r.ts)
                          from mos.control_caja_revision r where r.tipo = 'YAPE' and r.ref = y.id::text)
         ) order by y.ts, y.id), '[]'::jsonb)
    into v_yapes
    from _rcs_y y
    cross join lateral (select round(coalesce(sum((t->>'vir')::numeric), 0), 2) suma
                          from jsonb_array_elements(y.tickets) t) s;

  -- ── tickets virtuales ──
  select coalesce(jsonb_agg(jsonb_build_object(
           'id_venta', v.id_venta, 'id_caja', v.id_caja, 'zona_id', v.zona_id, 'fecha', v.fecha,
           'vendedor', v.vendedor, 'correlativo', v.correlativo, 'cliente_nombre', v.cliente_nombre,
           'vir', round(v.vir_ver, 2),
           'estado', case when v.id_yape is not null then 'VERIFICADO'
                          when not v.captor then 'SIN_CAPTOR' else 'SIN_VERIFICAR' end,
           'id_yape', v.id_yape,
           'candidatos_n', case when v.id_yape is null
                                then (select count(*) from _rcs_cand cd where cd.id_venta = v.id_venta) else 0 end
         ) order by v.fecha, v.id_venta), '[]'::jsonb)
    into v_tv
    from _rcs_v v
   where v.metodo <> 'ANULADO' and v.vir_ver is not null;

  -- ── clientes por caja (identificados; sin VARIOS/66666) ──
  select coalesce(jsonb_agg(jsonb_build_object('id_caja', g.id_caja, 'cliente_doc', g.cliente_doc,
                                               'cliente_nombre', g.cliente_nombre, 'n', g.n, 'total', g.total)
                            order by g.id_caja, g.total desc), '[]'::jsonb)
    into v_cli
    from (select v.id_caja, v.cliente_doc, v.cliente_nombre, count(*) n, round(sum(v.total), 2) total
            from _rcs_v v where v.metodo <> 'ANULADO' and v.cli_ok
           group by 1, 2, 3) g;

  -- ── resumen ──
  select jsonb_build_object(
    'cajas_abiertas', (select count(*) from _rcs_k where estado = 'ABIERTA'),
    'cajas_cerradas', (select count(*) from _rcs_k where estado <> 'ABIERTA'),
    'ventas_n', count(*) filter (where v.metodo <> 'ANULADO'),
    'ventas_total', round(coalesce(sum(v.total) filter (where v.metodo <> 'ANULADO'), 0), 2),
    'efectivo', round(coalesce(sum(v.total) filter (where v.metodo = 'EFECTIVO'), 0), 2),
    'virtual', round(coalesce(sum(v.total) filter (where v.metodo = 'VIRTUAL'), 0), 2),
    'credito', round(coalesce(sum(v.total) filter (where v.metodo = 'CREDITO'), 0), 2),
    'por_cobrar', round(coalesce(sum(v.total) filter (where v.metodo = 'POR_COBRAR'), 0), 2),
    'mixto_efe', round(coalesce(sum(v.efe) filter (where v.metodo = 'MIXTO'), 0), 2),
    'mixto_vir', round(coalesce(sum(v.vir) filter (where v.metodo = 'MIXTO'), 0), 2),
    'planilla', round(coalesce(sum(v.total) filter (where v.fp = 'PLANILLA'), 0), 2),
    'anulados_n', count(*) filter (where v.fp = 'ANULADO' and not v.tardio),
    'anulados_total', round(coalesce(sum(v.total) filter (where v.fp = 'ANULADO' and not v.tardio), 0), 2),
    'conversiones_n', count(*) filter (where v.fp = 'ANULADO_CONVERSION'),
    'tardios_anulados_n', count(*) filter (where v.tardio),
    'anulados_cierre_n', count(*) filter (where v.fp = 'ANULADO' and not v.tardio
                                            and v.anul_hist->>'source' = 'CIERRE_CAJA'),
    'tardios_extras_n', (select count(*) from _rcs_e where tardio),
    'extras_ingreso', (select round(coalesce(sum(monto), 0), 2) from _rcs_e where tipo = 'INGRESO' and not tardio),
    'extras_egreso', (select round(coalesce(sum(monto), 0), 2) from _rcs_e where tipo = 'EGRESO' and not tardio),
    'extras_virtual_neto', (select round(coalesce(sum(case when tipo = 'INGRESO_VIRTUAL' then monto
                                                           when tipo = 'EGRESO_VIRTUAL' then -monto else 0 end), 0), 2)
                              from _rcs_e where not tardio),
    'extras_no_permitidos_n', (select count(*) from _rcs_e e
                                where exists (select 1 from unnest(e.flags) f
                                               where mos._control_caja_nivel(f) in ('ALTA', 'MEDIA'))),
    'yapes_sin_match_n', (select count(*) from _rcs_y where estado in ('NUEVO', 'AMBIGUO') and monto is not null),
    'yapes_sin_match_total', (select round(coalesce(sum(monto), 0), 2) from _rcs_y
                               where estado in ('NUEVO', 'AMBIGUO') and monto is not null),
    'yapes_captor_n', (select count(*) from _rcs_y where monto is not null),
    'yapes_captor_total', (select round(coalesce(sum(monto), 0), 2) from _rcs_y where monto is not null),
    'virtual_verificado_n', count(*) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null and v.id_yape is not null),
    'virtual_verificado_total', round(coalesce(sum(v.vir_ver) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null
                                                                        and v.id_yape is not null), 0), 2),
    'virtual_sin_verificar_n', count(*) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null
                                                  and v.id_yape is null and v.captor),
    'virtual_sin_verificar_total', round(coalesce(sum(v.vir_ver) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null
                                                                           and v.id_yape is null and v.captor), 0), 2),
    'virtual_sin_captor_n', count(*) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null
                                               and v.id_yape is null and not v.captor),
    'virtual_sin_captor_total', round(coalesce(sum(v.vir_ver) filter (where v.metodo <> 'ANULADO' and v.vir_ver is not null
                                                                        and v.id_yape is null and not v.captor), 0), 2),
    'alertas_n', (select count(*) from jsonb_array_elements(v_cajas) c, jsonb_array_elements(c->'alertas') a
                   where a->>'nivel' in ('ALTA', 'MEDIA')),
    'alertas_alta_n', (select count(*) from jsonb_array_elements(v_cajas) c, jsonb_array_elements(c->'alertas') a
                        where a->>'nivel' = 'ALTA'))
    into v_res
    from _rcs_v v;

  return jsonb_build_object(
    'ok', true,
    'puede_marcar', coalesce(v_pm, false),
    'desde', v_desde, 'hasta', v_hasta, 'zona', v_zona, 'generado_ts', v_now,
    'resumen', v_res,
    'cajas', v_cajas, 'extras', v_extras, 'ventas', v_ventas, 'anulados', v_anul,
    'yapes', v_yapes, 'tickets_virtuales', v_tv, 'clientes', v_cli);
end; $function$;

-- ── me.datos_turno(text) (viva md5 9be07ba2c60b0eb0acca52881c09f9c2) ──
CREATE OR REPLACE FUNCTION me.datos_turno(p_id_caja text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

  -- ── 2 + 2b. VENTAS_CABECERA + DETALLE (tickets con items) ──
  -- Mapeo GAS→columnas:
  --   1=Fecha→fecha 2=Vendedor 4=Cliente_Doc 5=Cliente_Nombre 6=Total
  --   7=Tipo_Doc 8=FormaPago→forma_pago(metodo) 9=Correlativo
  --   10=ID_Caja 12=Estado_Envio 14=Obs
  with tk as (
    select v.id_venta, v.fecha, v.vendedor, v.cliente_doc, v.cliente_nombre,
           v.total, v.tipo_doc, v.forma_pago, v.correlativo, v.estado_envio, v.obs,
           v.created_at, v.historial_cambios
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
      'yape',        (select jsonb_build_object('pagador', coalesce(y.pagador,''), 'monto', y.monto,
                                'hora', to_char(y.ts_notificacion at time zone v_tz,'HH24:MI'))
                        from mos.yapes_entrantes y
                       where y.estado = 'MATCHEADO' and (y.id_venta = tk.id_venta
                         or exists (select 1 from mos.yape_ventas yv where yv.id_yape = y.id and yv.id_venta = tk.id_venta)) limit 1),
      'asignadoA',   coalesce((select cp.nombre_dia from mos.creditos_planilla cp
                                where cp.id_venta = tk.id_venta and cp.estado = 'ASIGNADO' limit 1),''),
      'items',       coalesce(items.its, '[]'::jsonb),
      /* [1056] anulación: última entrada del historial que pasó a ANULADO% (null si no es anulado o no hay) */
      'motivoAnul',  nullif(btrim(coalesce(an.e->>'motivo', '')), ''),
      'anuladoPor',  nullif(btrim(coalesce(an.e->>'usuario', '')), ''),
      'anuladoTs',   nullif(btrim(coalesce(an.e->>'ts', '')), '')
    )
    -- orden estable por created_at luego id (igual orden de aparición en la Hoja)
    order by tk.created_at nulls last, tk.id_venta
  ), '[]'::jsonb)
  into v_tickets
  from tk
  left join items on items.id_venta = tk.id_venta
  left join lateral (
    select h.e
      from jsonb_array_elements(case when jsonb_typeof(tk.historial_cambios) = 'array'
                                     then tk.historial_cambios else '[]'::jsonb end) with ordinality h(e, o)
     where upper(coalesce(tk.forma_pago, '')) like 'ANULADO%'
       and exists (select 1 from jsonb_array_elements(case when jsonb_typeof(h.e->'cambios') = 'array'
                                                          then h.e->'cambios' else '[]'::jsonb end) c
                    where upper(coalesce(c->>'despues', '')) like 'ANULADO%')
     order by h.o desc limit 1) an on true;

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
      where to_char(a.fecha at time zone v_tz,'YYYY-MM-DD') = v_fecha_dia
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
      and to_char(j.fecha at time zone v_tz,'YYYY-MM-DD') = v_fecha_dia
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

notify pgrst, 'reload schema';

commit;
