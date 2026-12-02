-- 1066 · ALMACENAMIENTO FASE 2 · telemetría del almacenamiento por equipo — MOS (rzbzdeipbtqkzjqdchqk)
-- Contexto: MOS (/MOS/), ME (/MosExpress/) y WH (/warehouseMos-/) comparten el origen levo19.github.io (~5 MB de
-- localStorage + IndexedDB). Fase 0 (desalojo ordenado) y Fase 1 (catálogos a IDB) ya viven; faltaba VER qué equipo
-- está cerca del tope y por qué. Cada app manda 1 reporte al día (y uno extra cuando su rutina de cuota llena falla)
-- por el módulo común assets/storage/telemetria-storage.js.
-- Objetos nuevos (NINGUNO toca dinero, ventas, stock ni colas; solo lectura/registro de lo que el equipo informa):
--   mos.dispositivo_storage        último reporte por (device_id, app). RLS activado, sin políticas: solo SECURITY DEFINER.
--   mos.dispositivo_storage_hist   histórico corto (30 días) para ver la tendencia y los eventos de cuota.
--   mos.reportar_storage(p)        lo llaman ME/WH/MOS con su JWT de app (claim app = mosExpress/warehouseMos/MOS).
--   mos.storage_equipos(p)         panel MOS «Equipos y almacenamiento» (claim MOS + usuario MASTER/ADMIN).
--   mos.cron_storage_purga()       + job pg_cron 'mos-storage-purga' diario 03:47 Lima (08:47 UTC).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
-- Ensayo QA:   node "<repo>/supabase/1066_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1066_rollback.sql
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ───────────── tablas ─────────────
create table if not exists mos.dispositivo_storage (
  device_id        text        not null,
  app              text        not null,
  version          text        not null default '',
  ts               timestamptz not null default now(),
  usage_bytes      bigint,
  quota_bytes      bigint,
  ls_chars_total   integer     not null default 0,
  ls_chars_por_app jsonb       not null default '{}'::jsonb,
  top_claves       jsonb       not null default '[]'::jsonb,
  colas            jsonb       not null default '{}'::jsonb,
  persist          boolean,
  evento           text        not null default 'diario',
  ultimo_cuota_ts  timestamptz,
  constraint dispositivo_storage_pk primary key (device_id, app),
  constraint dispositivo_storage_evento_ck check (evento in ('diario', 'cuota')),
  constraint dispositivo_storage_app_ck check (app in ('ME', 'WH', 'MOS'))
);
comment on table mos.dispositivo_storage is
  '[1066] Último reporte de almacenamiento del navegador por equipo y app (telemetria-storage.js). ultimo_cuota_ts = último evento de cuota llena.';

create table if not exists mos.dispositivo_storage_hist (
  id               bigserial   primary key,
  device_id        text        not null,
  app              text        not null,
  version          text        not null default '',
  ts               timestamptz not null default now(),
  usage_bytes      bigint,
  quota_bytes      bigint,
  ls_chars_total   integer     not null default 0,
  ls_chars_por_app jsonb       not null default '{}'::jsonb,
  top_claves       jsonb       not null default '[]'::jsonb,
  colas            jsonb       not null default '{}'::jsonb,
  persist          boolean,
  evento           text        not null default 'diario'
);
create index if not exists dispositivo_storage_hist_ts_idx on mos.dispositivo_storage_hist (ts);
create index if not exists dispositivo_storage_hist_dev_idx on mos.dispositivo_storage_hist (device_id, app, ts desc);
comment on table mos.dispositivo_storage_hist is
  '[1066] Histórico corto (30 días, cron mos-storage-purga) de los reportes de almacenamiento.';

-- RLS activado y SIN políticas: nadie lee/escribe directo por PostgREST; solo las RPC SECURITY DEFINER.
alter table mos.dispositivo_storage enable row level security;
alter table mos.dispositivo_storage_hist enable row level security;
revoke all on mos.dispositivo_storage from anon, authenticated;
revoke all on mos.dispositivo_storage_hist from anon, authenticated;
revoke all on sequence mos.dispositivo_storage_hist_id_seq from anon, authenticated;

-- ───────────── mos.reportar_storage(jsonb) ─────────────
-- La app NO se toma del payload: sale del claim del JWT (mismo criterio que reportar_quota_dispositivo, pero sin
-- aceptar el claim vacío: aquí cada app llama con su propio token, y anon no debe poder escribir telemetría).
-- Todo dato del equipo se acota (largo de textos, 5 claves del top, enteros) para que un cliente roto no infle la tabla.
-- Histórico: una fila por (equipo, app, evento) cada 10 min como máximo; el último estado se pisa siempre.
CREATE OR REPLACE FUNCTION mos.reportar_storage(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '5s'
AS $function$
declare
  v_claim  text := coalesce(me.jwt_app(), '');
  v_app    text;
  v_dev    text := left(btrim(coalesce(p->>'deviceId', '')), 100);
  v_ver    text := left(btrim(coalesce(p->>'version', '')), 40);
  v_evt    text := case when coalesce(p->>'evento', '') = 'cuota' then 'cuota' else 'diario' end;
  v_usage  bigint;
  v_quota  bigint;
  v_ls     integer;
  v_porapp jsonb := '{}'::jsonb;
  v_top    jsonb := '[]'::jsonb;
  v_colas  jsonb := '{}'::jsonb;
  v_pers   boolean;
  v_now    timestamptz := now();
  v_hist   boolean;
begin
  v_app := case v_claim when 'mosExpress' then 'ME' when 'warehouseMos' then 'WH' when 'MOS' then 'MOS' else null end;
  if v_app is null then
    return jsonb_build_object('ok', false, 'error', 'APP_NO_AUTORIZADA');
  end if;
  if v_dev = '' or v_dev = 'unknown' then
    return jsonb_build_object('ok', false, 'error', 'DEVICE_REQUERIDO');
  end if;
  begin
    v_usage := case when nullif(btrim(coalesce(p->>'usage', '')), '') is null then null
                    else least(greatest(round((p->>'usage')::numeric), 0), 1e15)::bigint end;
    v_quota := case when nullif(btrim(coalesce(p->>'quota', '')), '') is null then null
                    else least(greatest(round((p->>'quota')::numeric), 0), 1e15)::bigint end;
    v_ls    := least(greatest(round(coalesce(nullif(btrim(coalesce(p->>'lsTotal', '')), '')::numeric, 0)), 0), 2e9)::integer;
    v_pers  := case p->>'persist' when 'true' then true when 'false' then false else null end;
    if jsonb_typeof(p->'lsPorApp') = 'object' then
      select coalesce(jsonb_object_agg(left(k, 12), least(greatest(round(v::numeric), 0), 2e9)::bigint), '{}'::jsonb)
        into v_porapp
        from (select e.key k, e.value #>> '{}' v
                from jsonb_each(p->'lsPorApp') e
               where jsonb_typeof(e.value) = 'number'
               limit 10) s;
    end if;
    if jsonb_typeof(p->'top') = 'array' then
      select coalesce(jsonb_agg(jsonb_build_object(
               'k', left(coalesce(x->>'k', ''), 80),
               'c', least(greatest(round(coalesce(nullif(x->>'c', '')::numeric, 0)), 0), 2e9)::bigint,
               'a', left(coalesce(x->>'a', ''), 12)) order by o), '[]'::jsonb)
        into v_top
        from jsonb_array_elements(p->'top') with ordinality t(x, o)
       where jsonb_typeof(x) = 'object' and o <= 5;
    end if;
    if jsonb_typeof(p->'colas') = 'object' then
      v_colas := jsonb_build_object(
        'pending_sales', least(greatest(round(coalesce(nullif(p->'colas'->>'pending_sales', '')::numeric, 0)), 0), 1e6)::int,
        'cola_cobros',   least(greatest(round(coalesce(nullif(p->'colas'->>'cola_cobros', '')::numeric, 0)), 0), 1e6)::int,
        'wh_queue',      least(greatest(round(coalesce(nullif(p->'colas'->>'wh_queue', '')::numeric, 0)), 0), 1e6)::int,
        'mas_antigua',   case when nullif(p->'colas'->>'mas_antigua', '') is null then null
                              else to_jsonb((p->'colas'->>'mas_antigua')::timestamptz) end);
    end if;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'PAYLOAD_INVALIDO');
  end;

  insert into mos.dispositivo_storage as s
         (device_id, app, version, ts, usage_bytes, quota_bytes, ls_chars_total, ls_chars_por_app, top_claves, colas,
          persist, evento, ultimo_cuota_ts)
  values (v_dev, v_app, v_ver, v_now, v_usage, v_quota, v_ls, v_porapp, v_top, v_colas,
          v_pers, v_evt, case when v_evt = 'cuota' then v_now else null end)
  on conflict (device_id, app) do update
     set version          = excluded.version,
         ts               = excluded.ts,
         usage_bytes      = excluded.usage_bytes,
         quota_bytes      = excluded.quota_bytes,
         ls_chars_total   = excluded.ls_chars_total,
         ls_chars_por_app = excluded.ls_chars_por_app,
         top_claves       = excluded.top_claves,
         colas            = excluded.colas,
         persist          = excluded.persist,
         evento           = excluded.evento,
         ultimo_cuota_ts  = coalesce(excluded.ultimo_cuota_ts, s.ultimo_cuota_ts);

  select not exists (
    select 1 from mos.dispositivo_storage_hist h
     where h.device_id = v_dev and h.app = v_app and h.evento = v_evt
       and h.ts > v_now - interval '10 minutes'
  ) into v_hist;
  if v_hist then
    insert into mos.dispositivo_storage_hist
           (device_id, app, version, ts, usage_bytes, quota_bytes, ls_chars_total, ls_chars_por_app, top_claves, colas,
            persist, evento)
    values (v_dev, v_app, v_ver, v_now, v_usage, v_quota, v_ls, v_porapp, v_top, v_colas, v_pers, v_evt);
  end if;

  return jsonb_build_object('ok', true, 'app', v_app, 'hist', v_hist);
end;
$function$;
revoke all on function mos.reportar_storage(jsonb) from public;
grant execute on function mos.reportar_storage(jsonb) to anon, authenticated, service_role;

-- ───────────── mos.storage_equipos(jsonb) ─────────────
-- Panel MOS. Autorización como reporte_cajas_semana: claim MOS + usuario (nombre, nombre+apellido o id_personal)
-- activo en mos.personal con rol_nivel >= 2 (ADMIN/ADMINISTRADOR/MASTER). Sin la lista extra de costo/precio.
-- Semáforo (motivos en el arreglo 'motivos'):
--   rojo     localStorage > 4 MiB (chars) · evento de cuota llena en las últimas 24 h ·
--            alguna cola con elementos cuyo más antiguo tenía > 2 h al momento del reporte.
--   amarillo localStorage > 3 MiB · alguna cola con elementos (aunque sean recientes).
--   verde    lo demás.
CREATE OR REPLACE FUNCTION mos.storage_equipos(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '15s'
AS $function$
declare
  v_usr text := btrim(coalesce(p->>'usuario', ''));
  v_arr jsonb;
begin
  if coalesce(me.jwt_app(), '') <> 'MOS' then
    return jsonb_build_object('ok', false, 'error', 'NO_AUTORIZADO');
  end if;
  if v_usr = '' or not exists (
    select 1 from mos.personal pe
     where coalesce(pe.estado, true)
       and mos.rol_nivel(pe.rol) >= 2
       and (
            upper(regexp_replace(btrim(coalesce(pe.nombre, '')), '[[:space:]]+', ' ', 'g'))
              = upper(regexp_replace(v_usr, '[[:space:]]+', ' ', 'g'))
         or upper(regexp_replace(btrim(coalesce(pe.nombre, '') || ' ' || coalesce(pe.apellido, '')), '[[:space:]]+', ' ', 'g'))
              = upper(regexp_replace(v_usr, '[[:space:]]+', ' ', 'g'))
         or upper(btrim(coalesce(pe.id_personal, ''))) = upper(v_usr)
       )
  ) then
    return jsonb_build_object('ok', false, 'error', 'ROL_NO_AUTORIZADO');
  end if;

  with base as (
    select s.*,
           d.nombre_equipo, d.ultima_sesion, d.ultima_zona, d.estado as estado_disp,
           coalesce((s.colas->>'pending_sales')::int, 0) + coalesce((s.colas->>'cola_cobros')::int, 0)
             + coalesce((s.colas->>'wh_queue')::int, 0) as colas_n,
           case when s.colas->>'mas_antigua' is null then null
                else s.ts - (s.colas->>'mas_antigua')::timestamptz end as colas_edad
      from mos.dispositivo_storage s
      left join mos.dispositivos d on d.id_dispositivo = s.device_id
  ), eval as (
    select b.*,
           array_remove(array[
             case when b.ls_chars_total > 4194304 then 'LS_MAYOR_4MB' end,
             case when b.ultimo_cuota_ts > now() - interval '24 hours' then 'CUOTA_24H' end,
             case when b.colas_n > 0 and b.colas_edad > interval '2 hours' then 'COLA_MAS_2H' end
           ], null) as rojos,
           array_remove(array[
             case when b.ls_chars_total > 3145728 and b.ls_chars_total <= 4194304 then 'LS_MAYOR_3MB' end,
             case when b.colas_n > 0 and not coalesce(b.colas_edad > interval '2 hours', false) then 'COLA_PENDIENTE' end
           ], null) as amarillos
      from base b
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'deviceId',      e.device_id,
           'app',           e.app,
           'nombre',        coalesce(nullif(e.nombre_equipo, ''), ''),
           'usuario',       coalesce(e.ultima_sesion, ''),
           'zona',          coalesce(e.ultima_zona, ''),
           'estado',        coalesce(e.estado_disp, ''),
           'version',       e.version,
           'ts',            mos._iso_z(e.ts),
           'usage',         e.usage_bytes,
           'quota',         e.quota_bytes,
           'lsTotal',       e.ls_chars_total,
           'lsPorApp',      e.ls_chars_por_app,
           'top',           e.top_claves,
           'colas',         e.colas,
           'persist',       e.persist,
           'evento',        e.evento,
           'ultimoCuotaTs', mos._iso_z(e.ultimo_cuota_ts),
           'semaforo',      case when cardinality(e.rojos) > 0 then 'rojo'
                                 when cardinality(e.amarillos) > 0 then 'amarillo' else 'verde' end,
           'motivos',       to_jsonb(e.rojos || e.amarillos)
         ) order by case when cardinality(e.rojos) > 0 then 0 when cardinality(e.amarillos) > 0 then 1 else 2 end,
                    e.ls_chars_total desc, e.ts desc), '[]'::jsonb)
    into v_arr
    from eval e;

  return jsonb_build_object('ok', true, 'data', v_arr, 'generado', mos._iso_z(now()));
end;
$function$;
revoke all on function mos.storage_equipos(jsonb) from public;
grant execute on function mos.storage_equipos(jsonb) to anon, authenticated, service_role;

-- ───────────── purga 30 días ─────────────
-- Histórico > 30 días fuera. El último estado de un equipo que no reporta hace > 30 días también sale (equipo
-- muerto/reinstalado: no debe seguir pintando el panel). Si vuelve a reportar, reaparece solo.
CREATE OR REPLACE FUNCTION mos.cron_storage_purga()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  delete from mos.dispositivo_storage_hist where ts < now() - interval '30 days';
  delete from mos.dispositivo_storage where ts < now() - interval '30 days';
end;
$function$;
revoke all on function mos.cron_storage_purga() from public, anon, authenticated;

-- Job nuevo poco frecuente (1/día, 03:47 Lima). cron.schedule con nombre existente lo reemplaza (pg_cron 1.6).
select cron.schedule('mos-storage-purga', '47 8 * * *', 'select mos.cron_storage_purga();');
