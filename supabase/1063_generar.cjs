// node "<repo>/supabase/1063_generar.cjs" · Genera 1063_perf_presencia_throttle.sql y 1063_rollback.sql
// desde pg_get_functiondef VIVO. Solo lectura en la BD (tx read only + rollback). Cada reemplazo verifica
// el conteo EXACTO de coincidencias: si la versión viva cambió, el generador falla en vez de adivinar.
const {Client}=require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');
const fs=require('fs');
const OUT=require('path').join(__dirname,'/');
// Umbrales (ver informe A2):
//   dispositivos.ultima_conexion     : 2 min  (NO 5: el panel MOS cuenta "ME en línea" con Ultima_Conexion < 5 min;
//                                              con 5 min de throttle + pulso de 40 s la edad llegaría a ~5:40 y parpadearía)
//   liquidaciones_dia.ultima_conexion: 1 min  (panel "live" < 5 min; nombre_zona_ocupado muestra HH24:MI)
//   accesos_dispositivos (upsert)    : 1 min
//   dispositivos en estado_bloqueo_usuario: 90 s (su poll es de 120 s)
const UMB_DISP="interval '2 minutes'";
const UMB_LIQ="interval '1 minute'";
// estado_bloqueo_usuario: 90 s (QA A2). Si solo queda el poll de 120 s (ME en segundo plano / WH), con 2 min un
// poll que llega a los 119,x s se omitiría y la marca llegaría a ~4:30 contra el corte "< 5 min" del panel.
// Con 90 s el poll de 120 s SIEMPRE escribe (edad máxima ~2 min + jitter).
const UMB_EBU="interval '90 seconds'";
const FUNCS=[
  ['mos.registrar_ingreso_personal','jsonb'],
  ['mos.heartbeat_personal','jsonb'],
  ['mos.estado_bloqueo_usuario','jsonb'],
];
function rep(src,from,to,n,label){
  const cnt=src.split(from).length-1;
  if(cnt!==n) throw new Error(`${label}: se esperaban ${n} coincidencias, hay ${cnt}`);
  return src.split(from).join(to);
}
function tag(src,label,txt){
  return rep(src,'AS $function$\n',`AS $function$\n-- [1063] ${txt}\n`,1,label+' tag');
}
const PATCH={
 'mos.registrar_ingreso_personal'(s){
  const L='rip';
  s=tag(s,L,'perf: throttle de escrituras de presencia (dispositivos 2 min; liquidaciones_dia y accesos 1 min) solo cuando la fila ya está como la dejaría el UPDATE. Ningún dato de dinero cambia.');
  s=rep(s,
`    update mos.dispositivos set ultima_conexion = now() where id_dispositivo = v_dev and upper(coalesce(estado,'')) = 'ACTIVO';
`,
`    -- [1063] throttle: solo si la marca tiene más de 2 min (lectores: cron 2 días; panel en línea < 5 y <= 12 min)
    update mos.dispositivos set ultima_conexion = now() where id_dispositivo = v_dev and upper(coalesce(estado,'')) = 'ACTIVO'
       and (ultima_conexion is null or ultima_conexion < now() - ${UMB_DISP});
`,1,L+' dispositivos');
  s=rep(s,
`        ts_actualizado  = v_now
      where id_dia = v_id_dia;
    -- [ext] registrar/refrescar el device de la sesión (principal si es el 1º ACTIVO)
`,
`        ts_actualizado  = v_now
      where id_dia = v_id_dia
        -- [1063] throttle: NO se reescribe si la fila ya quedó exactamente como la dejaría este UPDATE
        -- (sesión ACTIVA, sin salida, presente, misma zona/equipo/temporal/meta) y su ultima_conexion tiene
        -- menos de 1 min. Solo ultima_conexion y ts_actualizado quedan hasta 1 min atrás. Null-safe: ante
        -- cualquier NULL el coalesce da false y se escribe como antes.
        and not coalesce((
              ultima_conexion >= v_now - ${UMB_LIQ}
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
`,1,L+' liquidaciones_dia');
  s=rep(s,
`      on conflict (id_dia, device_id) do update set estado='ACTIVA', ultima_conexion=v_now, rol=excluded.rol;
`,
`      on conflict (id_dia, device_id) do update set estado='ACTIVA', ultima_conexion=v_now, rol=excluded.rol
        -- [1063] throttle: ya ACTIVA, mismo rol y marca de menos de 1 min => no se reescribe
        where mos.accesos_dispositivos.estado is distinct from 'ACTIVA'
           or mos.accesos_dispositivos.rol is distinct from excluded.rol
           or mos.accesos_dispositivos.ultima_conexion is null
           or mos.accesos_dispositivos.ultima_conexion < v_now - ${UMB_LIQ};
`,1,L+' accesos');
  return s;
 },
 'mos.heartbeat_personal'(s){
  const L='hb';
  s=tag(s,L,'perf: throttle (liquidaciones_dia 1 min si el estado_sesion no cambiaría; dispositivos 2 min). Retorno ok idéntico. minutos_activos (solo se muestra, no se paga) puede quedar hasta 1 min atrás.');
  s=rep(s,
`      ts_actualizado  = v_now
    where id_dia = v_id_dia;
  get diagnostics v_n = row_count;
`,
`      ts_actualizado  = v_now
    where id_dia = v_id_dia
      -- [1063] throttle: marca de menos de 1 min y estado_sesion que este UPDATE no cambiaría => no se reescribe
      and not coalesce((ultima_conexion >= v_now - ${UMB_LIQ}
                        and (estado_sesion = 'ACTIVA' or estado_sesion in ('CERRADA','FORZADA_11PM','AUTOCIERRE'))), false);
  get diagnostics v_n = row_count;
  -- [1063] la fila existe pero el throttle no la reescribió: el retorno sigue siendo ok (paridad)
  if v_n = 0 and exists (select 1 from mos.liquidaciones_dia where id_dia = v_id_dia) then
    v_n := 1;
  end if;
`,1,L+' liquidaciones_dia');
  s=rep(s,
`     and dd.id_dispositivo = a.device_id and upper(coalesce(dd.estado,'')) = 'ACTIVO';
`,
`     and dd.id_dispositivo = a.device_id and upper(coalesce(dd.estado,'')) = 'ACTIVO'
     and (dd.ultima_conexion is null or dd.ultima_conexion < v_now - ${UMB_DISP});
`,1,L+' dispositivos');
  return s;
 },
 'mos.estado_bloqueo_usuario'(s){
  const L='ebu';
  s=tag(s,L,'perf: throttle del heartbeat de dispositivo (90 s: el poll es de 120 s y siempre escribe) cuando sesión/zona/estación no cambian. Bloqueo y respuesta idénticos.');
  s=rep(s,
`             ultima_estacion = case when coalesce(v_esta,'') <> '' then v_esta else ultima_estacion end
       where id_dispositivo = v_dev;
`,
`             ultima_estacion = case when coalesce(v_esta,'') <> '' then v_esta else ultima_estacion end
       where id_dispositivo = v_dev
         -- [1063] throttle: marca de menos de 90 s y nada más que cambiar => no se reescribe (null-safe)
         and not coalesce((ultima_conexion >= v_now - ${UMB_EBU}
              and (v_nombre = '' or ultima_sesion = v_nombre)
              and (coalesce(v_zona,'') = '' or ultima_zona = v_zona)
              and (coalesce(v_esta,'') = '' or ultima_estacion = v_esta)), false);
`,1,L+' dispositivos');
  return s;
 },
};
(async()=>{
  const c=new Client({connectionString:fs.readFileSync('C:/Users/ISO/.sb_db.url','utf8').trim(),ssl:{rejectUnauthorized:false}});
  await c.connect();
  await c.query('begin transaction read only');
  const fwd=[],rb=[];
  for(const [f,a] of FUNCS){
    const r=await c.query(`select pg_get_functiondef($1::regprocedure) d`,[`${f}(${a})`]);
    let live=r.rows[0].d.replace(/\r\n/g,'\n');
    if(!live.endsWith('\n'))live+='\n';
    const neu=PATCH[f](live);
    fwd.push(`-- ───────────── ${f}(${a}) ─────────────\n`+neu.replace(/\n$/,'')+';\n');
    rb.push(`-- ───────────── ${f}(${a}) (versión viva al ${new Date().toISOString().slice(0,10)}) ─────────────\n`+live.replace(/\n$/,'')+';\n');
  }
  await c.query('rollback');await c.end();
  const lima=new Intl.DateTimeFormat('sv-SE',{timeZone:'America/Lima',dateStyle:'short',timeStyle:'short'}).format(new Date());
  const head=`-- 1063 · TANDA A2 (perf) · throttle de escrituras de presencia — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1063_generar.cjs desde pg_get_functiondef VIVO (${lima} Lima). create or replace conserva firma,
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

`;
  const tail=`
select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('mos','registrar_ingreso_personal'),('mos','heartbeat_personal'),('mos','estado_bloqueo_usuario'))
 order by 1;
`;
  fs.writeFileSync(OUT+'1063_perf_presencia_throttle.sql',head+fwd.join('\n')+tail);
  fs.writeFileSync(OUT+'1063_rollback.sql',`-- 1063 ROLLBACK · restaura las 3 funciones a su versión viva previa (pg_get_functiondef, generado ${lima} Lima).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '5s';

`+rb.join('\n')+tail);
  console.log('OK generado');
})().catch(e=>{console.log('FAIL',e.message);process.exitCode=1});
