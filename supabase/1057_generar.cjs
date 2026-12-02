// node <repo>/supabase/1057_generar.cjs · Genera 1057_perf_funciones_sargables.sql y 1057_rollback.sql desde pg_get_functiondef VIVO.
// Solo lectura en la BD (tx read only + rollback). Cada reemplazo verifica conteo exacto.
const {Client}=require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');
const fs=require('fs');
const OUT=require('path').join(__dirname,'/');
const TZ="'America/Lima'";
const FUNCS=[
  ['me.datos_turno','text'],
  ['me.meta_progreso_zona','jsonb'],
  ['mos.resumen_todos_dia','jsonb'],
  ['mos.eco_status','jsonb'],
  ['mos.finanzas_dia','text'],
  ['mos.cabina_semanal','jsonb'],
];
function rep(src,from,to,n,label){
  const cnt=src.split(from).length-1;
  if(cnt!==n) throw new Error(`${label}: se esperaban ${n} coincidencias, hay ${cnt}`);
  return src.split(from).join(to);
}
// (X at time zone 'America/Lima')::date = VAR  ->  X >= (VAR::timestamp at time zone ..) and X < ((VAR + 1)::timestamp at time zone ..)
function sargEq(src,n,label){
  const re=/\(([a-z_]+\.)?([a-z_]+) at time zone 'America\/Lima'\)::date = (v_[a-z]+|gs\.d::date)/g;
  let cnt=0;
  const out=src.replace(re,(m,al,col,v)=>{cnt++;const c=(al||'')+col;
    return `${c} >= (${v}::timestamp at time zone ${TZ}) and ${c} < ((${v} + 1)::timestamp at time zone ${TZ})`;});
  if(cnt!==n) throw new Error(`${label}: sargEq esperaba ${n}, hubo ${cnt}`);
  return out;
}
function sargBetween(src,n,label){
  const re=/\(([a-z_]+\.)?([a-z_]+) at time zone 'America\/Lima'\)::date between (v_[a-z]+) and (v_[a-z]+)/g;
  let cnt=0;
  const out=src.replace(re,(m,al,col,a,b)=>{cnt++;const c=(al||'')+col;
    return `${c} >= (${a}::timestamp at time zone ${TZ}) and ${c} < ((${b} + 1)::timestamp at time zone ${TZ})`;});
  if(cnt!==n) throw new Error(`${label}: sargBetween esperaba ${n}, hubo ${cnt}`);
  return out;
}
function tag(src,label,txt){
  // comentario en línea propia justo después de AS $function$
  return rep(src,'AS $function$\n',`AS $function$\n-- [1057] ${txt}\n`,1,label+' tag');
}
const PATCH={
 'me.datos_turno'(s){
  const L='datos_turno';
  s=tag(s,L,"perf: 'yape' por ticket via ux_yapes_venta / yape_ventas (antes OR que barría todos los MATCHEADO); auditorías y jornadas del día por rango sargable.");
  s=rep(s,
`      'yape',        (select jsonb_build_object('pagador', coalesce(y.pagador,''), 'monto', y.monto,
                                'hora', to_char(y.ts_notificacion at time zone v_tz,'HH24:MI'))
                        from mos.yapes_entrantes y
                       where y.estado = 'MATCHEADO' and (y.id_venta = tk.id_venta
                         or exists (select 1 from mos.yape_ventas yv where yv.id_yape = y.id and yv.id_venta = tk.id_venta)) limit 1),`,
`      -- [1057] misma regla que [855] (MATCHEADO directo por id_venta o enlazado en yape_ventas), en 2 búsquedas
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
                         where yv.id_venta = tk.id_venta and y2.estado = 'MATCHEADO' limit 1)),`,1,L+' yape');
  s=rep(s,
`  v_actores    jsonb := '[]'::jsonb;
`,
`  v_actores    jsonb := '[]'::jsonb;
  -- [1057] día de la caja como rango [ini, fin) en hora Lima; quedan null si la caja no tiene fecha_apertura
  v_dia_ini    timestamptz;
  v_dia_fin    timestamptz;
`,1,L+' declare');
  s=rep(s,
`  if v_caja is null then
    return jsonb_build_object('ok', false, 'error', 'Caja no encontrada: ' || p_id_caja);
  end if;
`,
`  if v_caja is null then
    return jsonb_build_object('ok', false, 'error', 'Caja no encontrada: ' || p_id_caja);
  end if;

  -- [1057] rango sargable del día (guarda: con v_fecha_dia = '' no se castea y los rangos quedan null => 0 filas, igual que antes)
  if v_fecha_dia <> '' then
    v_dia_ini := (v_fecha_dia::date)::timestamp at time zone v_tz;
    v_dia_fin := (v_fecha_dia::date + 1)::timestamp at time zone v_tz;
  end if;
`,1,L+' rango');
  s=rep(s,
`      where to_char(a.fecha at time zone v_tz,'YYYY-MM-DD') = v_fecha_dia
`,
`      where a.fecha >= v_dia_ini and a.fecha < v_dia_fin
`,1,L+' auditorias');
  s=rep(s,
`      and to_char(j.fecha at time zone v_tz,'YYYY-MM-DD') = v_fecha_dia
`,
`      and j.fecha >= v_dia_ini and j.fecha < v_dia_fin
`,1,L+' jornadas');
  return s;
 },
 'me.meta_progreso_zona'(s){
  s=tag(s,'meta','perf: día por rango sargable sobre me.ventas.fecha (misma semántica, Lima sin horario de verano).');
  return sargEq(s,1,'meta');
 },
 'mos.resumen_todos_dia'(s){
  s=tag(s,'rtd','perf: predicados de día por rango sargable (fecha >= inicio Lima and fecha < fin Lima), misma semántica.');
  return sargEq(s,10,'rtd');
 },
 'mos.eco_status'(s){
  s=tag(s,'eco','perf: ventas/cajas/guías de hoy por rango sargable (misma semántica).');
  return sargEq(s,3,'eco');
 },
 'mos.finanzas_dia'(s){
  s=tag(s,'fin','perf: ventas/liquidaciones/gastos del día por rango sargable (misma semántica; no cambia ningún cálculo de dinero).');
  s=rep(s,
`             ) order by to_char(fecha at time zone 'America/Lima', 'HH24:MI') desc)
`,
`             )
             -- [1057] desempate estable dentro del mismo minuto (antes dependía del orden físico de lectura)
             order by to_char(fecha at time zone 'America/Lima', 'HH24:MI') desc, fecha desc, id_venta)
`,1,'fin orden');
  return sargEq(s,4,'fin');
 },
 'mos.cabina_semanal'(s){
  s=tag(s,'cab','perf: ventas por día/semana por rango sargable (misma semántica).');
  s=sargEq(s,1,'cab');
  return sargBetween(s,2,'cab');
 },
};
(async()=>{
  const c=new Client({connectionString:fs.readFileSync('C:/Users/ISO/.sb_db.url','utf8').trim(),ssl:{rejectUnauthorized:false}});
  await c.connect();
  await c.query('begin transaction read only');
  let fwd=[],rb=[];
  for(const [f,a] of FUNCS){
    const r=await c.query(`select pg_get_functiondef($1::regprocedure) d`,[`${f}(${a})`]);
    let live=r.rows[0].d.replace(/\r\n/g,'\n');
    if(!live.endsWith('\n'))live+='\n';
    const neu=PATCH[f](live);
    fwd.push(`-- ───────────── ${f}(${a}) ─────────────\n`+neu.replace(/\n$/,'')+';\n');
    rb.push(`-- ───────────── ${f}(${a}) (versión viva al 2026-12-01) ─────────────\n`+live.replace(/\n$/,'')+';\n');
  }
  await c.query('rollback');await c.end();
  const head=`-- 1057 · TANDA A (perf) · funciones con predicados sargables — MOS/ME (rzbzdeipbtqkzjqdchqk)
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

`;
  const tail=`
select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('me','datos_turno'),('me','meta_progreso_zona'),('mos','resumen_todos_dia'),
                                  ('mos','eco_status'),('mos','finanzas_dia'),('mos','cabina_semanal'))
 order by 1;
`;
  fs.writeFileSync(OUT+'1057_perf_funciones_sargables.sql',head+fwd.join('\n')+tail);
  fs.writeFileSync(OUT+'1057_rollback.sql',`-- 1057 ROLLBACK · restaura las 6 funciones a su versión viva previa (pg_get_functiondef del 2026-12-01).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
-- Nota: los fines de línea se normalizan a LF. La versión viva de mos.finanzas_dia tenía UN CRLF al final de
-- un comentario ('-- [732] el rol de LA FILA manda sobre el lookup por nombre'); al restaurar queda LF
-- (sin efecto en la ejecución). Todo lo demás es byte a byte la versión viva previa.
set local lock_timeout = '5s';

`+rb.join('\n')+tail);
  console.log('OK generado');
})().catch(e=>{console.log('FAIL',e.message);process.exitCode=1});
