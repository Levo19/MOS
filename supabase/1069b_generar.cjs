// node "<repo>/supabase/1069b_generar.cjs" · Genera 1069b_sargable_finanzas_sku.sql y 1069b_rollback.sql
// desde pg_get_functiondef VIVO. Solo lectura en la BD (tx read only + rollback).
// Transformación (misma de 1057/1062/1065/1068), SOLO dentro de cadenas de AND (nunca bajo un OR):
//   (X at time zone 'America/Lima')::date = R  ->  X >= (R)::ts@Lima and X < ((R) + 1)::ts@Lima
// Guardas (si alguna falla, el generador ABORTA): conteo EXACTO de predicados convertidos y de líneas excluidas;
// el token previo debe ser where/and/on y el siguiente no puede ser 'or'.
// Por qué ahora: 1065 dejó finanzas_dia_sku / _tickets y liquidaciones_pendientes como "sin ganancia" porque su costo
// real estaba en otra parte (recorrido de mos.productos por línea, que arregla 1069a; envasados sin índice por fecha,
// que arregla 1067). Con esos índices, el Seq Scan de me.ventas (2.880 páginas) pasa a ser el costo dominante.
// liquidaciones_pendientes (DINERO: lista de pagos pendientes): SOLO se convierte el lateral de colaboraciones
// (wh.envasados, para que use ix_wh_envasados_fecha de 1067). El lateral de consumo a crédito (me.ventas) y el filtro
// to_char(...) between v_desde and v_hasta NO se tocan.
const {Client}=require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');
const fs=require('fs');
const OUT=require('path').join(__dirname,'/');
const TZ="'America/Lima'";

// [función, args, n predicados a convertir, n excluidos, etiqueta, [subcadenas de líneas a excluir]]
const FUNCS=[
  ['mos.finanzas_dia_sku','jsonb',1,0,'ventas del día por rango sargable (ix_me_ventas_fecha). Requiere 1069a para el resto de la ganancia.',[]],
  ['mos.finanzas_dia_sku_tickets','jsonb',2,0,'ventas del día por rango sargable (x2: conteo y lista). Requiere 1069a para el resto de la ganancia.',[]],
  ['mos.liquidaciones_pendientes','jsonb',1,1,
   'lateral de colaboraciones (wh.envasados) por rango del día de la fila (ix_wh_envasados_fecha de 1067). Consumo a crédito y filtro to_char sin tocar.',
   ["and (v.fecha at time zone 'America/Lima')::date = (d.fecha at time zone 'America/Lima')::date"]],
];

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
  return rep(src,'AS $function$\n',`AS $function$\n-- [1069b] perf: ${txt}\n`,1,label+' tag');
}


let c;
(async()=>{
  c=new Client({connectionString:fs.readFileSync('C:/Users/ISO/.sb_db.url','utf8').trim(),ssl:{rejectUnauthorized:false}});
  await c.connect();
  await c.query('begin transaction read only');
  const fwd=[],rb=[],names=[];
  for(const [f,a,n,nSkip,txt,skip] of FUNCS){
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
  const lst=FUNCS.map(([f,a,n,ns])=>`--   ${(f+'('+a+')').padEnd(38)}: ${n} predicado(s)${ns?` (+${ns} sin tocar a propósito)`:''}`).join('\n');
  const head=`-- 1069b · perf · predicados de fecha sargables: finanzas_dia_sku, finanzas_dia_sku_tickets y el lateral de
--         colaboraciones de liquidaciones_pendientes — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1069b_generar.cjs desde pg_get_functiondef VIVO (${lima} Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, volatilidad y GRANTs (los ACL no se tocan).
-- Solo cambia la PLANIFICACIÓN: ninguna firma, ningún cálculo, ningún orden de salida explícito.
${lst}
-- Equivalencia: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'. Exacta también con null (null en ambos lados).
--               Las columnas convertidas (me.ventas.fecha, wh.envasados.fecha) son timestamptz; los límites son date.
-- ORDEN DE APLICACIÓN: 1067 (ix_wh_envasados_fecha) -> 1069a (índices de expresión en mos.productos) -> 1068 -> 1069b.
--   Sin 1069a/1067 sigue siendo correcto (misma salida), solo gana menos.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1069b_ensayo.mjs"  (crea 1067+1069a en la tx, aplica 1069b, compara, ROLLBACK)
-- Rollback:    1069b_rollback.sql (versiones vivas previas, verbatim salvo fin de línea CRLF->LF)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

`;
  const tail=`
select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (${names.map(([s,p])=>`('${s}','${p}')`).join(',')})
 order by 1;
`;
  fs.writeFileSync(OUT+'1069b_sargable_finanzas_sku.sql',head+fwd.join('\n')+tail);
  fs.writeFileSync(OUT+'1069b_rollback.sql',`-- 1069b ROLLBACK · restaura las ${FUNCS.length} funciones a su versión viva previa (pg_get_functiondef, generado ${lima} Lima).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '5s';

`+rb.join('\n')+tail);
  console.log(`OK generado (${FUNCS.length} funciones)`);
})().catch(async e=>{console.log('FAIL',e.message);process.exitCode=1;try{await c.query('rollback');}catch{} try{await c.end();}catch{}});
