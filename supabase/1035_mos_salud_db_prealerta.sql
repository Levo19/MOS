-- [1035] PRE-ALERTA de salud de la base (Supabase rzbzdeipbtqkzjqdchqk, compute Small) → push SOLO al MASTER.
--
-- Por qué: los incidentes de "base ahogada" (12-ago, 29-ago, 05-sep, 26-sep, 07-oct) se notaron recién
-- cuando el panel ya fallaba ("signal is aborted"). La caída TOTAL la cubre el vigilante externo
-- (Telegram); esto es la alerta TEMPRANA mientras la base todavía responde.
--
-- Mecanismo de push REUTILIZADO (sin inventar nada nuevo):
--   mos.emitir_push(p jsonb)  → net.http_post a la Edge `push` (op=send) con x-push-cron del Vault
--   audiencia {roles:['MASTER']} → mos.push_tokens_para la rutea solo por la app admin (MOS_PUSH_APP_ADMIN=MOS);
--   los ascendidos NO la reciben porque su rama exige ADMIN/ADMINISTRADOR en la audiencia [941].
--   Es el mismo patrón que mos.cron_yape_vigilar (MosGuard/Yape solo al dueño).
--
-- Señales (todas baratas: pg_stat_activity en memoria + últimas 400 filas de cron.job_run_details por PK):
--   conexiones  : backends cliente vs max_connections (90 en Small).
--   consultas   : consultas activas > 3 s apiladas, o corriendo > 30 s (ext: supabase_admin/realtime/pg_dump).
--                 Recordatorio: authenticated tiene statement_timeout=8s y anon 3s → una consulta de >30 s
--                 solo puede ser service_role/postgres/cron/Edge; varias a la vez = base lenta.
--   idle_tx     : transacciones abiertas e inmóviles > 180 s (idle_in_transaction_session_timeout=0 en esta
--                 base: nadie las mata y retienen bloqueos/snapshot).
--   bloqueos    : consultas esperando un lock > 5 s.
--   cron        : "job startup timeout" en los últimos 10 min (la FIRMA del ahogo, ver incidente 12-ago),
--                 tareas atascadas esperando conexión > 60 s, y tareas normalmente rápidas que tardaron > 15 s.
--   reinicio    : pg_postmaster_start_time() hace < 11 min (aviso único, sin "normalizado").
--
-- Anti-spam: 1 push por TIPO cada 30 min como máximo; todas las señales de una corrida van en UN solo push;
-- "normalizado" tras 2 corridas seguidas sanas (≈10 min) y solo si ese episodio llegó a avisar.
-- Rebote: conexiones/consultas/bloqueos exigen 2 corridas seguidas (salvo nivel severo → inmediato).
--
-- Costo: la función mide < 2 ms (35 buffers en cron.job_run_details, ~20 filas de pg_stat_activity).
-- El cron corre con statement_timeout=5s y lock_timeout=1s para no empeorar una base ahogada.
-- Minuto 2,7,12… para no sumarse a la ola de crons de :00/:05.
--
-- Umbrales: defaults en la función; se pueden ajustar SIN redeploy con mos.config 'SALUD_DB_UMBRALES'
-- (jsonb, solo las claves a cambiar). Apagar avisos sin quitar el cron: 'SALUD_DB_PREALERTA' = 'OFF'
-- (sigue midiendo y guardando muestras). mos.salud_db_muestras guarda 7 días de lecturas para recalibrar.

begin;

-- ── 1. Estado por tipo de alerta (mínimo) ──
create table if not exists mos.salud_db_alertas (
  tipo             text primary key,
  activa           boolean     not null default false,
  desde            timestamptz,
  consec_hit       int         not null default 0,
  consec_ok        int         not null default 0,
  ultimo_push_ts   timestamptz,
  pushes_episodio  int         not null default 0,
  ultimo_motivo    text,
  ultimo_valor     jsonb,
  actualizado      timestamptz not null default now()
);
alter table mos.salud_db_alertas enable row level security;   -- deny-all: sin políticas
revoke all on mos.salud_db_alertas from public, anon, authenticated;

-- ── 2. Muestras (7 días) para recalibrar con datos reales ──
create table if not exists mos.salud_db_muestras (
  id          bigint generated always as identity primary key,
  ts          timestamptz not null default now(),
  valores     jsonb       not null,
  disparadas  text[]      not null default '{}'
);
create index if not exists salud_db_muestras_ts_idx on mos.salud_db_muestras (ts);
alter table mos.salud_db_muestras enable row level security;
revoke all on mos.salud_db_muestras from public, anon, authenticated;

-- ── 3. Interruptor + overrides de umbrales ──
insert into mos.config (clave, valor, descripcion) values
  ('SALUD_DB_PREALERTA', 'ON', '[1035] ON/OFF de la pre-alerta push al MASTER cuando la base está bajo presión (OFF sigue midiendo).'),
  ('SALUD_DB_UMBRALES',  '{}', '[1035] jsonb con overrides de umbrales de mos.salud_db_vigilar (ej {"conn_alerta":65}).')
on conflict (clave) do nothing;

-- ── 4. Vigilante ──
create or replace function mos.salud_db_vigilar()
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
 set lock_timeout to '1s'
as $function$
declare
  u jsonb := jsonb_build_object(
    'conn_alerta', 60,  'conn_severo', 75,
    'act_seg', 3,       'act_alerta', 6,      'act_severo', 12,
    'lenta_seg', 30,    'lenta_alerta', 2,    'lenta_severo_seg', 90,
    'idle_tx_seg', 180,
    'bloq_seg', 5,      'bloq_alerta', 3,     'bloq_severo', 6,
    'st_alerta', 3,     'atasc_alerta', 2,
    'cron_lento_seg', 15, 'cron_lento_alerta', 2,
    'cron_lento_excluir', jsonb_build_array('mos-considerados-avisar','riz-reconciliar-stock','nightly-analyze'),
    'rate_min', 30,     'ok_para_normalizar', 2,  'reinicio_min', 11);
  u0 jsonb; v_k text;
  v_txt text;
  v_on boolean := true;
  v_dash constant text := 'https://supabase.com/dashboard/project/rzbzdeipbtqkzjqdchqk';
  -- actividad
  a_conn int; a_max int; a_act int; a_lentas int; a_lenta_max numeric; a_idle int; a_idle_max numeric; a_bloq int;
  -- cron
  v_self_job bigint; v_excl bigint[]; c_st int; c_st_jobs int; c_atasc int; c_lentos int;
  v_uptime_min numeric;
  v_sig jsonb := '[]'::jsonb;
  s jsonb; r mos.salud_db_alertas%rowtype;
  v_hit boolean; v_sev boolean; v_need int; v_motivo text; v_parts text[];
  v_alert_motivos text[] := '{}'; v_alert_tipos text[] := '{}';
  v_norm_txt text[] := '{}'; v_norm_tipos text[] := '{}';
  v_disparadas text[] := '{}';
  v_errs text[] := '{}';
  v_res jsonb; v_cuerpo text; v_push_alerta jsonb; v_push_norm jsonb;
begin
  u0 := u;
  -- ── configuración (interruptor + overrides) ──
  begin
    select upper(btrim(valor)) into v_txt from mos.config where clave = 'SALUD_DB_PREALERTA';
    v_on := coalesce(v_txt, 'ON') <> 'OFF';
    v_txt := null;
    select valor into v_txt from mos.config where clave = 'SALUD_DB_UMBRALES';
    if nullif(btrim(coalesce(v_txt,'')),'') is not null and jsonb_typeof(v_txt::jsonb) = 'object' then
      u := u || v_txt::jsonb;
      -- QA: un override no entero ("60.5", "abc", null) reventaría los ::int de abajo y dejaría el cron fallando
      -- en bucle → cada clave inválida vuelve a su default (queda anotado en errores).
      for v_k in select e.key from jsonb_each(u) e
                  where e.key <> 'cron_lento_excluir' and coalesce(e.value #>> '{}', '') !~ '^[0-9]+$' loop
        if u0 ? v_k then u := jsonb_set(u, array[v_k], u0 -> v_k); else u := u - v_k; end if;
        v_errs := v_errs || ('umbral inválido ignorado: ' || v_k);
      end loop;
      if jsonb_typeof(u->'cron_lento_excluir') is distinct from 'array' then
        u := jsonb_set(u, '{cron_lento_excluir}', u0 -> 'cron_lento_excluir');
        v_errs := v_errs || 'cron_lento_excluir debe ser arreglo';
      end if;
    end if;
  exception when others then v_errs := v_errs || ('config: ' || sqlerrm);
  end;

  -- ── señal: actividad (una sola pasada por pg_stat_activity, vive en memoria compartida) ──
  begin
    select count(*) filter (where a.backend_type = 'client backend'),
           count(*) filter (where x.ext and a.state = 'active'
                              and a.query_start < now() - make_interval(secs => (u->>'act_seg')::float8)),
           count(*) filter (where x.ext and a.state = 'active'
                              and a.query_start < now() - make_interval(secs => (u->>'lenta_seg')::float8)),
           max(extract(epoch from now() - a.query_start)) filter (where x.ext and a.state = 'active'
                              and a.query_start < now() - make_interval(secs => (u->>'lenta_seg')::float8)),
           count(*) filter (where x.ext and a.state in ('idle in transaction','idle in transaction (aborted)')
                              and a.state_change < now() - make_interval(secs => (u->>'idle_tx_seg')::float8)),
           max(extract(epoch from now() - coalesce(a.xact_start, a.state_change))) filter (where x.ext
                              and a.state in ('idle in transaction','idle in transaction (aborted)')
                              and a.state_change < now() - make_interval(secs => (u->>'idle_tx_seg')::float8)),
           count(*) filter (where x.ext and a.wait_event_type = 'Lock'
                              and a.query_start < now() - make_interval(secs => (u->>'bloq_seg')::float8))
      into a_conn, a_act, a_lentas, a_lenta_max, a_idle, a_idle_max, a_bloq
      from pg_catalog.pg_stat_activity a
      cross join lateral (select (a.backend_type = 'client backend'
                                  and a.pid <> pg_catalog.pg_backend_pid()
                                  and coalesce(a.usename::text,'') not in ('supabase_admin','supabase_realtime_admin','supabase_replication_admin')
                                  and coalesce(a.application_name,'') not ilike 'pg\_dump%') as ext) x;
    a_max := current_setting('max_connections')::int;
  exception when others then
    a_conn := null; a_act := null; a_idle := null; a_bloq := null;
    v_errs := v_errs || ('actividad: ' || sqlerrm);
  end;

  -- ── señal: pg_cron (últimas 400 corridas por PK descendente ≈ 2 h; nunca un seq scan de los 66 MB) ──
  begin
    select j.jobid into v_self_job from cron.job j where j.jobname = 'mos-salud-db' limit 1;
    select coalesce(array_agg(j.jobid), '{}') into v_excl
      from cron.job j
     where j.jobname in (select jsonb_array_elements_text(coalesce(u->'cron_lento_excluir','[]'::jsonb)));
    with rr as (
      select d.runid, d.jobid, d.status, d.return_message, d.start_time, d.end_time
        from cron.job_run_details d
       order by d.runid desc
       limit 400
    ), ref as (
      -- runid es secuencial al encolar: toda fila con runid <= ref.m se encoló hace > 60 s.
      select max(rr.runid) m from rr where rr.start_time < now() - interval '60 seconds'
    )
    select count(*)               filter (where rr.status = 'failed' and rr.return_message ilike '%startup timeout%'
                                            and rr.start_time > now() - interval '10 minutes'),
           count(distinct rr.jobid) filter (where rr.status = 'failed' and rr.return_message ilike '%startup timeout%'
                                            and rr.start_time > now() - interval '10 minutes'),
           count(*)               filter (where rr.status in ('starting','connecting','sending')
                                            and rr.runid <= ref.m
                                            and (rr.start_time is null or rr.start_time > now() - interval '30 minutes')
                                            and rr.jobid is distinct from v_self_job),
           count(*)               filter (where rr.status = 'succeeded'
                                            and rr.start_time > now() - interval '10 minutes'
                                            and rr.end_time - rr.start_time > make_interval(secs => (u->>'cron_lento_seg')::float8)
                                            and rr.jobid is distinct from v_self_job
                                            and not (rr.jobid = any(v_excl)))
      into c_st, c_st_jobs, c_atasc, c_lentos
      from rr cross join ref;
  exception when others then
    c_st := null;
    v_errs := v_errs || ('cron: ' || sqlerrm);
  end;

  v_uptime_min := extract(epoch from now() - pg_catalog.pg_postmaster_start_time()) / 60.0;

  -- ── armar señales (hit null = no se pudo medir → no toca el estado) ──
  v_sig := v_sig || jsonb_build_object(
    'tipo','conexiones', 'need', 2,
    'hit',    case when a_conn is null then null else a_conn >= (u->>'conn_alerta')::int end,
    'severo', coalesce(a_conn >= (u->>'conn_severo')::int, false),
    'motivo', format('%s de %s conexiones ocupadas (%s%%)', a_conn, a_max,
                     round(100.0 * coalesce(a_conn,0) / greatest(coalesce(a_max,1),1))),
    'valor',  jsonb_build_object('conexiones', a_conn, 'max', a_max));

  v_parts := '{}';
  if a_act >= (u->>'act_alerta')::int then
    v_parts := v_parts || format('%s consultas atascadas hace más de %s s', a_act, u->>'act_seg');
  end if;
  if a_lentas >= (u->>'lenta_alerta')::int or a_lenta_max >= (u->>'lenta_severo_seg')::numeric then
    v_parts := v_parts || format('%s consulta(s) corriendo más de %s s (la más larga %s s)',
                                 a_lentas, u->>'lenta_seg', round(a_lenta_max));
  end if;
  v_sig := v_sig || jsonb_build_object(
    'tipo','consultas', 'need', 2,
    'hit',    case when a_act is null then null else cardinality(v_parts) > 0 end,
    'severo', coalesce(a_act >= (u->>'act_severo')::int or a_lenta_max >= (u->>'lenta_severo_seg')::numeric, false),
    'motivo', array_to_string(v_parts, ' y '),
    'valor',  jsonb_build_object('activas_lentas', a_act, 'lentas', a_lentas, 'lenta_max_s', round(coalesce(a_lenta_max,0))));

  v_sig := v_sig || jsonb_build_object(
    'tipo','idle_tx', 'need', 1,
    'hit',    case when a_idle is null then null else a_idle >= 1 end,
    'severo', true,
    'motivo', format('%s transacción(es) abierta(s) sin moverse (la más vieja %s min) que retienen bloqueos',
                     a_idle, round(coalesce(a_idle_max,0) / 60.0)),
    'valor',  jsonb_build_object('idle_tx', a_idle, 'idle_tx_max_s', round(coalesce(a_idle_max,0))));

  v_sig := v_sig || jsonb_build_object(
    'tipo','bloqueos', 'need', 2,
    'hit',    case when a_bloq is null then null else a_bloq >= (u->>'bloq_alerta')::int end,
    'severo', coalesce(a_bloq >= (u->>'bloq_severo')::int, false),
    'motivo', format('%s consultas esperando un bloqueo hace más de %s s', a_bloq, u->>'bloq_seg'),
    'valor',  jsonb_build_object('bloqueos', a_bloq));

  v_parts := '{}';
  if c_st >= (u->>'st_alerta')::int then
    v_parts := v_parts || format('%s tareas programadas no lograron arrancar en 10 min (job startup timeout, %s distintas)', c_st, c_st_jobs);
  end if;
  if c_atasc >= (u->>'atasc_alerta')::int then
    v_parts := v_parts || format('%s tareas esperando conexión hace más de 1 min', c_atasc);
  end if;
  if c_lentos >= (u->>'cron_lento_alerta')::int then
    v_parts := v_parts || format('%s tareas que suelen tardar milisegundos tardaron más de %s s', c_lentos, u->>'cron_lento_seg');
  end if;
  v_sig := v_sig || jsonb_build_object(
    'tipo','cron', 'need', 1,
    'hit',    case when c_st is null then null else cardinality(v_parts) > 0 end,
    'severo', true,
    'motivo', array_to_string(v_parts, ' y '),
    'valor',  jsonb_build_object('startup_timeout_10m', c_st, 'startup_jobs', c_st_jobs, 'atascados', c_atasc, 'lentos', c_lentos));

  v_sig := v_sig || jsonb_build_object(
    'tipo','reinicio', 'need', 1,
    'hit',    v_uptime_min < (u->>'reinicio_min')::numeric,
    'severo', true,
    'motivo', format('la base se reinició hace %s min (si no fue manual, fue por falta de recursos)', round(v_uptime_min)),
    'valor',  jsonb_build_object('uptime_min', round(v_uptime_min)));

  -- ── máquina de estados por tipo ──
  for s in select e from jsonb_array_elements(v_sig) e loop
    continue when jsonb_typeof(s->'hit') is distinct from 'boolean';
    v_hit  := (s->>'hit')::boolean;
    v_sev  := coalesce((s->>'severo')::boolean, false);
    v_need := coalesce((s->>'need')::int, 1);
    v_motivo := s->>'motivo';

    insert into mos.salud_db_alertas (tipo) values (s->>'tipo') on conflict (tipo) do nothing;
    select * into r from mos.salud_db_alertas where tipo = s->>'tipo' for update;

    if v_hit then
      v_disparadas := v_disparadas || (s->>'tipo');
      r.consec_hit := r.consec_hit + 1;
      r.consec_ok  := 0;
      if r.consec_hit >= v_need or v_sev then
        if not r.activa then
          r.activa := true;
          r.desde := now() - make_interval(mins => 5 * (r.consec_hit - 1));
          r.pushes_episodio := 0;
        end if;
        r.ultimo_motivo := v_motivo;
        if v_on and (r.ultimo_push_ts is null
                     or r.ultimo_push_ts < now() - make_interval(mins => (u->>'rate_min')::int)) then
          v_alert_motivos := v_alert_motivos || v_motivo;
          v_alert_tipos   := v_alert_tipos || r.tipo;
          r.ultimo_push_ts := now();
          r.pushes_episodio := r.pushes_episodio + 1;
        end if;
      end if;
    else
      r.consec_hit := 0;
      if r.activa then
        r.consec_ok := r.consec_ok + 1;
        if r.consec_ok >= (u->>'ok_para_normalizar')::int then
          if v_on and r.pushes_episodio > 0 and r.tipo <> 'reinicio' then
            v_norm_tipos := v_norm_tipos || r.tipo;
            v_norm_txt := v_norm_txt || format('%s (duró ~%s min)',
              case r.tipo when 'conexiones' then 'conexiones'
                          when 'consultas'  then 'consultas lentas'
                          when 'idle_tx'    then 'transacciones colgadas'
                          when 'bloqueos'   then 'bloqueos'
                          when 'cron'       then 'tareas programadas'
                          else r.tipo end,
              greatest(1, round(extract(epoch from now() - coalesce(r.desde, now())) / 60.0)));
          end if;
          r.activa := false; r.consec_ok := 0; r.pushes_episodio := 0; r.desde := null;
        end if;
      else
        r.consec_ok := 0;
      end if;
    end if;

    update mos.salud_db_alertas
       set activa = r.activa, desde = r.desde, consec_hit = r.consec_hit, consec_ok = r.consec_ok,
           ultimo_push_ts = r.ultimo_push_ts, pushes_episodio = r.pushes_episodio,
           ultimo_motivo = r.ultimo_motivo, ultimo_valor = s->'valor', actualizado = now()
     where tipo = r.tipo;
  end loop;

  -- ── push (UNO por corrida, mismo emisor que yape/estrellas → solo MASTER) ──
  if cardinality(v_alert_motivos) > 0 then
    v_cuerpo := array_to_string(v_alert_motivos, ' · ');
    v_cuerpo := upper(left(v_cuerpo, 1)) || substr(v_cuerpo, 2) || '. Si sigue, revisa Supabase o reinicia.';
    begin
      v_push_alerta := mos.emitir_push(jsonb_build_object(
        'audiencia', jsonb_build_object('roles', jsonb_build_array('MASTER')),
        'titulo',    '⚠️ Base de datos bajo presión',
        'cuerpo',    v_cuerpo,
        'data',      jsonb_build_object('tipo','salud_db', 'alertas', array_to_string(v_alert_tipos, ','), 'url', v_dash)));
    exception when others then v_push_alerta := jsonb_build_object('ok', false, 'error', sqlerrm);
    end;
    if coalesce((v_push_alerta->>'ok')::boolean, false) is false then
      -- no se pudo encolar → liberar el anti-spam para reintentar en la próxima corrida (5 min)
      update mos.salud_db_alertas
         set ultimo_push_ts = null, pushes_episodio = greatest(pushes_episodio - 1, 0)
       where tipo = any(v_alert_tipos);
    end if;
  end if;

  if cardinality(v_norm_txt) > 0 then
    begin
      v_push_norm := mos.emitir_push(jsonb_build_object(
        'audiencia', jsonb_build_object('roles', jsonb_build_array('MASTER')),
        'titulo',    '✅ Base de datos normalizada',
        'cuerpo',    'Volvió a la normalidad: ' || array_to_string(v_norm_txt, ', ') || '.',
        'data',      jsonb_build_object('tipo','salud_db_ok', 'alertas', array_to_string(v_norm_tipos, ','), 'url', v_dash)));
    exception when others then v_push_norm := jsonb_build_object('ok', false, 'error', sqlerrm);
    end;
  end if;

  -- ── muestra + purga (1 vez por hora) ──
  insert into mos.salud_db_muestras (valores, disparadas)
  values (jsonb_build_object(
            'conexiones', a_conn, 'max', a_max, 'activas_lentas', a_act, 'lentas', a_lentas,
            'lenta_max_s', round(coalesce(a_lenta_max,0)), 'idle_tx', a_idle, 'bloqueos', a_bloq,
            'startup_timeout_10m', c_st, 'atascados', c_atasc, 'cron_lentos', c_lentos,
            'uptime_min', round(v_uptime_min), 'errores', to_jsonb(v_errs)),
          v_disparadas);
  if extract(minute from now()) < 5 then
    delete from mos.salud_db_muestras where ts < now() - interval '7 days';
  end if;

  v_res := jsonb_build_object('ok', true, 'on', v_on, 'disparadas', to_jsonb(v_disparadas),
                              'avisadas', to_jsonb(v_alert_tipos), 'normalizadas', to_jsonb(v_norm_tipos),
                              'push', v_push_alerta, 'push_ok', v_push_norm, 'errores', to_jsonb(v_errs));
  if cardinality(v_alert_tipos) > 0 or cardinality(v_norm_tipos) > 0 or cardinality(v_errs) > 0 then
    insert into mos.cron_log (job, ok, resultado) values ('salud_db', cardinality(v_errs) = 0, v_res);
  end if;
  return v_res;
end;
$function$;

revoke all on function mos.salud_db_vigilar() from public, anon, authenticated, service_role;

-- ── 5. Cron cada 5 min (minutos 2,7,12…), timeout corto. cron.schedule con el mismo nombre = upsert. ──
select cron.schedule('mos-salud-db', '2-59/5 * * * *',
  $cron$set statement_timeout = '5s'; select mos.salud_db_vigilar();$cron$);

commit;

-- ── Pruebas tras aplicar (solo lectura salvo la corrida manual) ──
-- select mos.salud_db_vigilar();                                   -- base sana: disparadas=[] (o ['reinicio'] si uptime<11 min)
-- select * from mos.salud_db_alertas order by tipo;
-- select ts, valores, disparadas from mos.salud_db_muestras order by ts desc limit 12;
-- select jobid, schedule, command, active from cron.job where jobname = 'mos-salud-db';
-- Prueba de push SIN esperar presión real (manda 1 push al master y vuelve a la normalidad):
--   update mos.config set valor = '{"conn_alerta":1,"conn_severo":1}' where clave = 'SALUD_DB_UMBRALES';
--   select mos.salud_db_vigilar();                                 -- debe llegar "⚠️ Base de datos bajo presión: N de 90 conexiones…"
--   update mos.config set valor = '{}' where clave = 'SALUD_DB_UMBRALES';
--   -- las 2 corridas siguientes del cron mandan "✅ Base de datos normalizada: conexiones (duró ~10 min)."
-- Recalibrar tras 7 días:
--   select max((valores->>'conexiones')::int) max_conn, max((valores->>'activas_lentas')::int) max_act,
--          max((valores->>'bloqueos')::int) max_bloq, count(*) filter (where cardinality(disparadas) > 0) corridas_con_hit
--     from mos.salud_db_muestras;

-- ── ROLLBACK ──
-- begin;
--   select cron.unschedule('mos-salud-db');
--   drop function if exists mos.salud_db_vigilar();
--   drop table if exists mos.salud_db_muestras;
--   drop table if exists mos.salud_db_alertas;
--   delete from mos.config where clave in ('SALUD_DB_PREALERTA','SALUD_DB_UMBRALES');
-- commit;
