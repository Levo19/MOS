// node "<repo>/supabase/1065_generar.cjs" · Genera 1065_perf_sargable_lote2.sql y 1065_rollback.sql
// desde pg_get_functiondef VIVO. Solo lectura en la BD (tx read only + rollback).
// Transformación (misma de 1057/1062), SOLO dentro de cadenas de AND (nunca bajo un OR):
//   (X at time zone 'America/Lima')::date =  R      ->  X >= (R)::ts@Lima and X < ((R) + 1)::ts@Lima
//   (X at time zone 'America/Lima')::date >= R      ->  X >= (R)::ts@Lima
//   (X at time zone 'America/Lima')::date <= R      ->  X <  ((R) + 1)::ts@Lima
//   (X at time zone 'America/Lima')::date between A and B -> X >= (A)::ts@Lima and X < ((B) + 1)::ts@Lima
// Guardas (si alguna falla, el generador ABORTA en vez de adivinar):
//   · conteo EXACTO de predicados por función (si la versión viva cambió, no genera);
//   · el token previo al predicado debe ser where/and/on, y el siguiente no puede ser 'or';
//   · líneas excluidas a propósito (bajo OR, o columnas que no son timestamptz) se cuentan aparte, también exacto.
// Todas las columnas X convertidas son timestamptz (verificado en information_schema; ver informe) y todos los R
// son de tipo date (variables declaradas date, p_x::date, (now() at time zone ..)::date, (col at time zone ..)::date).
const {Client}=require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');
const fs=require('fs');
const OUT=require('path').join(__dirname,'/');
const TZ="'America/Lima'";

// CANDIDATOS: las 26 funciones ensayadas el 01-dic (todas convertibles con guardas). Solo las de INCLUIR van a
// 1065: son las que dieron salida IDÉNTICA byte a byte en todos los casos y bajan buffers y/o tiempo de verdad.
// Con SARG_TODAS=1 se generan las 26 (para re-ensayar el lote completo; NO para aplicar).
// Fuera de 1065 (ver informe):
//   · orden de empates distinto (misma información, distinto orden en arrays con ORDER BY no único):
//       mos.fin_rentabilidad_zonas (además 'top' usa LIMIT 60 con empates), mos.reporte_zona_productos, mos.personal_dia_zona
//   · sin ganancia (el costo está en otra parte): mos.liquidaciones_pendientes, mos.finanzas_dia_sku, mos.finanzas_dia_sku_tickets,
//       me.creditos_pendientes, me.zona_panel, mos.regulador_reporte, mos.cabina_drill (7%)
//   · rango abierto '>= v_desde' que pasa a index scan y LEE MÁS buffers (menos ms, más páginas): mos.analitica_producto,
//       me.analitica_pos, mos.insights_stock, mos.stock_unificado, mos.productos_sin_venta, mos.ranking_zonas,
//       mos.catalogo_stock_resumen, mos.productos_proveedor_stock, me._riz_ventas_base (además devuelve filas sin ORDER BY)
const INCLUIR=new Set(['mos.resumen_dia','me.radio_ventas','mos.finanzas_dia_sku_tramos','mos.cabina_heat_dias',
  'mos.cabina_dia_zonas','mos.finanzas_rango','mos.prov_stock_ubicaciones']);
// [función, args, n predicados a convertir, n predicados que se dejan (bajo OR / no aplica), texto de la etiqueta, [subcadenas de líneas a excluir]]
const FUNCS=[
  ['mos.resumen_dia','date, text',11,0,'11 predicados de día (ventas x2, envasados, auditorías ME, auditorías WH, evaluaciones x4, sesiones WH, cajas) -> rango. Ningún cálculo cambia.'],
  ['mos.liquidaciones_pendientes','jsonb',2,0,'créditos del día (me.ventas) y colaboraciones (wh.envasados) por rango del día de la fila. El filtro to_char(...) between v_desde and v_hasta (texto) NO se toca.'],
  ['me.radio_ventas','',4,0,'ventas de hoy / 7 / 30 días por rango sargable (ix_me_ventas_fecha).'],
  ['mos.finanzas_dia_sku','jsonb',1,0,'ventas del día por rango sargable.'],
  ['mos.finanzas_dia_sku_tickets','jsonb',2,0,'ventas del día por rango sargable (x2).'],
  ['mos.finanzas_dia_sku_tramos','jsonb',2,0,'ventas del día por rango sargable (x2).'],
  ['me.creditos_pendientes','integer',1,0,'turnos abiertos del día del ticket por rango (liquidaciones_dia.fecha).'],
  ['mos.cabina_drill','jsonb',1,0,'semana por rango sargable.'],
  ['mos.cabina_heat_dias','jsonb',1,0,'semana por rango sargable.'],
  ['mos.cabina_dia_zonas','jsonb',1,0,'día por rango sargable.'],
  ['me.zona_panel','jsonb',3,0,'guías de las 4 semanas objetivo y plan_log de 7 días por rango sargable.'],
  ['mos.finanzas_rango','text, text',3,0,'ventas, liquidaciones y gastos del rango por rango sargable.'],
  ['mos.fin_rentabilidad_zonas','jsonb',3,0,'ventas del rango por rango sargable (x3).'],
  ['mos.analitica_producto','jsonb',2,0,'ventas desde v_desde por rango sargable.'],
  ['me.analitica_pos','jsonb',1,0,'ventas desde v_desde por rango sargable.'],
  ['mos.insights_stock','jsonb',1,0,'ventas desde v_desde por rango sargable.'],
  ['mos.stock_unificado','jsonb',1,0,'ventas desde v_desde por rango sargable.'],
  ['mos.productos_sin_venta','jsonb',1,0,'ventas desde v_desde por rango sargable.'],
  ['mos.ranking_zonas','jsonb',1,0,'ventas desde v_desde por rango sargable.'],
  ['mos.catalogo_stock_resumen','jsonb',1,0,'ventas desde v_desde por rango sargable.'],
  ['mos.productos_proveedor_stock','jsonb',1,0,'ventas desde v_desde por rango sargable.'],
  ['mos.prov_stock_ubicaciones','jsonb',2,0,'guías y ventas del rango por rango sargable.'],
  ['me._riz_ventas_base','date, date',2,0,'ventas [p_desde, p_hasta] por rango sargable.'],
  ['mos.regulador_reporte','jsonb',6,0,'guías, mermas, envasados y liquidaciones por rango del día.'],
  ['mos.reporte_zona_productos','jsonb',6,0,'ventas, liquidaciones y cajas del rango por rango sargable.'],
  ['mos.personal_dia_zona','jsonb',10,2,'10 predicados de día -> rango. La línea de me.presencia (bajo OR) NO se toca.',
     ["(mp.last_seen at time zone 'America/Lima')::date = v_fec or"]],
];
const TODAS = process.env.SARG_TODAS === '1';

function rep(src,from,to,n,label){
  const cnt=src.split(from).length-1;
  if(cnt!==n) throw new Error(`${label}: se esperaban ${n} coincidencias, hay ${cnt}`);
  return src.split(from).join(to);
}
const RE_LHS=/\((coalesce\([a-z_0-9.]+, *[a-z_0-9.]+\)|[a-z_0-9]+(?:\.[a-z_0-9]+)?) at time zone 'America\/Lima'\)::date\s*(between\b|>=|<=|=|<(?!>))\s*/g;
const STOP=/^\s+(and|or|then|group|order|limit|union|else|end|from|returning)\b/i;
// lee una expresión desde i hasta un terminador de nivel 0; devuelve [expr, fin]
function leerExpr(s,i,label){
  let d=0, cas=0, j=i;
  for(;j<s.length;j++){
    const ch=s[j];
    if(d===0 && cas===0){
      if(ch==='\n'||ch===';'||ch===','||ch===')') break;
      if(s.startsWith('--',j)||s.startsWith('/*',j)) break;
      if(/\s/.test(ch) && STOP.test(s.slice(j))) break;
    }
    if(ch==='(') d++;
    else if(ch===')') d--;
    else if(/[a-z_]/i.test(ch) && (j===0||!/[a-z_0-9.]/i.test(s[j-1]))){
      const w=(s.slice(j).match(/^[a-z_]+/i)||[''])[0].toLowerCase();
      if(w==='case') cas++;
      if(w==='end' && cas>0){ cas--; j+=2; continue; }
    }
  }
  const e=s.slice(i,j).trimEnd();
  if(!e) throw new Error(`${label}: expresión vacía en ${JSON.stringify(s.slice(i-60,i+40))}`);
  return [e, i+e.length];
}
function sargAll(src,n,nSkip,label,skipLines=[]){
  let out='', last=0, cnt=0, skipped=0, m;
  RE_LHS.lastIndex=0;
  while((m=RE_LHS.exec(src))){
    const st=m.index;
    const lineStart=src.lastIndexOf('\n',st)+1, lineEnd=src.indexOf('\n',st);
    const line=src.slice(lineStart,lineEnd<0?undefined:lineEnd);
    if(skipLines.some(sk=>line.includes(sk))){ skipped++; continue; }
    const X=m[1], op=m[2];
    let i=st+m[0].length, nuevo, fin;
    if(op==='between'){
      const [a,fa]=leerExpr(src,i,label);
      const mm=src.slice(fa).match(/^\s+and\s+/i);
      if(!mm) throw new Error(`${label}: between sin and en ${JSON.stringify(line)}`);
      const [b,fb]=leerExpr(src,fa+mm[0].length,label);
      nuevo=`${X} >= ((${a})::timestamp at time zone ${TZ}) and ${X} < (((${b}) + 1)::timestamp at time zone ${TZ})`; fin=fb;
    } else {
      const [r,fr]=leerExpr(src,i,label);
      if(op==='=')  nuevo=`${X} >= ((${r})::timestamp at time zone ${TZ}) and ${X} < (((${r}) + 1)::timestamp at time zone ${TZ})`;
      if(op==='>=') nuevo=`${X} >= ((${r})::timestamp at time zone ${TZ})`;
      if(op==='<=') nuevo=`${X} < (((${r}) + 1)::timestamp at time zone ${TZ})`;
      if(op==='<')  nuevo=`${X} < ((${r})::timestamp at time zone ${TZ})`;
      fin=fr;
    }
    // guardas de contexto: solo cadenas de AND
    const antes=src.slice(0,st).replace(/\s+$/,'');
    if(!/(\bwhere|\band|\bon)$/i.test(antes)) throw new Error(`${label}: contexto previo no es where/and/on: ${JSON.stringify(line.trim())}`);
    if(/^\s+or\b/i.test(src.slice(fin))) throw new Error(`${label}: predicado seguido de OR: ${JSON.stringify(line.trim())}`);
    out+=src.slice(last,st)+nuevo; last=fin; cnt++;
    RE_LHS.lastIndex=fin;
  }
  out+=src.slice(last);
  if(cnt!==n) throw new Error(`${label}: se esperaban ${n} predicados a convertir, hubo ${cnt}`);
  if(skipped!==nSkip) throw new Error(`${label}: se esperaban ${nSkip} excluidos, hubo ${skipped}`);
  return out;
}
function tag(src,label,txt){
  return rep(src,'AS $function$\n',`AS $function$\n-- [1065] perf: ${txt}\n`,1,label+' tag');
}

let c;
(async()=>{
  c=new Client({connectionString:fs.readFileSync('C:/Users/ISO/.sb_db.url','utf8').trim(),ssl:{rejectUnauthorized:false}});
  await c.connect();
  await c.query('begin transaction read only');
  const fwd=[],rb=[],names=[];
  const lista=FUNCS.filter(f=>TODAS||INCLUIR.has(f[0]));
if(lista.length!==(TODAS?FUNCS.length:INCLUIR.size)) throw new Error('INCLUIR nombra funciones que no están en FUNCS');
  for(const [f,a,n,nSkip,txt,skip] of lista){
    const r=await c.query(`select pg_get_functiondef($1::regprocedure) d`,[`${f}(${a})`]);
    let live=r.rows[0].d.replace(/\r\n/g,'\n');
    if(!live.endsWith('\n'))live+='\n';
    let neu=tag(live,f,txt);
    neu=sargAll(neu,n,nSkip,f,skip||[]);
    fwd.push(`-- ───────────── ${f}(${a}) ─────────────\n`+neu.replace(/\n$/,'')+';\n');
    rb.push(`-- ───────────── ${f}(${a}) (versión viva al ${new Date().toISOString().slice(0,10)}) ─────────────\n`+live.replace(/\n$/,'')+';\n');
    names.push(f.split('.'));
  }
  await c.query('rollback');await c.end();
  const lima=new Intl.DateTimeFormat('sv-SE',{timeZone:'America/Lima',dateStyle:'short',timeStyle:'short'}).format(new Date());
  const lst=lista.map(([f,a,n,ns])=>`--   ${(f+'('+a+')').padEnd(44)}: ${n} predicado(s)${ns?` (+${ns} bajo OR sin tocar)`:''}`).join('\n');
  const head=`-- 1065 · perf · LOTE 2 de predicados de fecha sargables — MOS/ME/WH (rzbzdeipbtqkzjqdchqk)
-- Generado por 1065_generar.cjs desde pg_get_functiondef VIVO (${lima} Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, volatilidad y GRANTs (los ACL no se tocan).
-- Solo cambia la PLANIFICACIÓN: ninguna firma, ningún cálculo, ningún orden de salida explícito.
${lst}
-- Equivalencia: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'; '>= d', '<= d' y 'between' análogos.
--               Exacta también en lógica de 3 valores (null en ts o en d da null en ambos lados). Todas las columnas
--               convertidas son timestamptz y todos los límites son de tipo date.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1065_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1065_rollback.sql (versiones vivas previas, verbatim)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

`;
  const tail=`
select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (${names.map(([s,p])=>`('${s}','${p}')`).join(',')})
 order by 1;
`;
  fs.writeFileSync(OUT+'1065_perf_sargable_lote2.sql',head+fwd.join('\n')+tail);
  fs.writeFileSync(OUT+'1065_rollback.sql',`-- 1065 ROLLBACK · restaura las ${lista.length} funciones a su versión viva previa (pg_get_functiondef, generado ${lima} Lima).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '5s';

`+rb.join('\n')+tail);
  console.log(`OK generado (${lista.length} funciones)`);
})().catch(async e=>{console.log('FAIL',e.message);process.exitCode=1;try{await c.query('rollback');}catch{} try{await c.end();}catch{}});
