// node "<repo>/supabase/1062_generar.cjs" · Genera 1062_perf_recompute_sargable.sql y 1062_rollback.sql
// desde pg_get_functiondef VIVO. Solo lectura en la BD (tx read only + rollback). Cada reemplazo verifica
// el conteo EXACTO de coincidencias: si la versión viva cambió, el generador falla en vez de adivinar.
const {Client}=require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');
const fs=require('fs');
const OUT=require('path').join(__dirname,'/');
const TZ="'America/Lima'";
const FUNCS=[
  ['mos.recomputar_zona_dia','jsonb'],
  ['mos.recomputar_dia','jsonb'],
  ['mos._venta_cobrada_persona_dia','text, text, text, date'],
  ['mos._venta_cobrada_zona','text, date'],
];
function rep(src,from,to,n,label){
  const cnt=src.split(from).length-1;
  if(cnt!==n) throw new Error(`${label}: se esperaban ${n} coincidencias, hay ${cnt}`);
  return src.split(from).join(to);
}
// (X at time zone 'America/Lima')::date = VAR  ->  X >= (VAR::timestamp at time zone ..) and X < ((VAR + 1)::timestamp at time zone ..)
function sargEq(src,n,label){
  const re=/\(([a-z_]+\.)?([a-z_]+) at time zone 'America\/Lima'\)::date = (v_dia|p_dia)/g;
  let cnt=0;
  const out=src.replace(re,(m,al,col,v)=>{cnt++;const c=(al||'')+col;
    return `${c} >= (${v}::timestamp at time zone ${TZ}) and ${c} < ((${v} + 1)::timestamp at time zone ${TZ})`;});
  if(cnt!==n) throw new Error(`${label}: sargEq esperaba ${n}, hubo ${cnt}`);
  return out;
}
function tag(src,label,txt){
  // comentario en línea propia justo después de AS $function$ (nunca '--' al final de una línea con código)
  return rep(src,'AS $function$\n',`AS $function$\n-- [1062] ${txt}\n`,1,label+' tag');
}
const PATCH={
 'mos.recomputar_zona_dia'(s){
  s=tag(s,'rzd','perf: filas del día por rango sargable sobre liquidaciones_dia.fecha (misma semántica).');
  return sargEq(s,1,'rzd');
 },
 'mos.recomputar_dia'(s){
  const L='rd';
  s=tag(s,L,'perf: los 6 predicados de día por rango sargable (envasados x3, auditorías WH, ventas fallback, auditorías ME). Ningún cálculo de dinero cambia.');
  s=sargEq(s,5,L);
  s=rep(s,
`     where (coalesce(fecha_ejecucion, fecha_asignacion) at time zone 'America/Lima')::date = v_dia
`,
`     where coalesce(fecha_ejecucion, fecha_asignacion) >= (v_dia::timestamp at time zone ${TZ})
       and coalesce(fecha_ejecucion, fecha_asignacion) < ((v_dia + 1)::timestamp at time zone ${TZ})
`,1,L+' wh.auditorias');
  return s;
 },
 'mos._venta_cobrada_persona_dia'(s){
  s=tag(s,'vcp','perf: día por rango sargable sobre me.ventas.fecha (usa ix_me_ventas_fecha_zona). Misma suma.');
  return sargEq(s,1,'vcp');
 },
 'mos._venta_cobrada_zona'(s){
  s=tag(s,'vcz','perf: día por rango sargable sobre me.ventas.fecha (usa ix_me_ventas_fecha_zona). Misma suma.');
  return sargEq(s,1,'vcz');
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
  const head=`-- 1062 · TANDA A2 (perf · DINERO/LIQUIDACIONES) · recompute de liquidaciones con predicados sargables — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1062_generar.cjs desde pg_get_functiondef VIVO (${lima} Lima). create or replace conserva firma,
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

`;
  const tail=`
select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('mos','recomputar_zona_dia'),('mos','recomputar_dia'),
                                  ('mos','_venta_cobrada_persona_dia'),('mos','_venta_cobrada_zona'))
 order by 1;
`;
  fs.writeFileSync(OUT+'1062_perf_recompute_sargable.sql',head+fwd.join('\n')+tail);
  fs.writeFileSync(OUT+'1062_rollback.sql',`-- 1062 ROLLBACK · restaura las 4 funciones a su versión viva previa (pg_get_functiondef, generado ${lima} Lima).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '5s';

`+rb.join('\n')+tail);
  console.log('OK generado');
})().catch(e=>{console.log('FAIL',e.message);process.exitCode=1});
