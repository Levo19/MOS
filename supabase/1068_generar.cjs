// node "<repo>/supabase/1068_generar.cjs" · Genera 1068_desempates_sargable.sql y 1068_rollback.sql
// desde pg_get_functiondef VIVO. Solo lectura en la BD (tx read only + rollback).
// Dos cambios por función (mos.personal_dia_zona, mos.reporte_zona_productos):
//  1) Conversión sargable de 1057/1062/1065 (misma transformación, mismas guardas), SOLO en cadenas de AND:
//       (X at time zone 'America/Lima')::date =  R  ->  X >= (R)::ts@Lima and X < ((R) + 1)::ts@Lima
//       (X at time zone 'America/Lima')::date between A and B -> X >= (A)::ts@Lima and X < ((B) + 1)::ts@Lima
//  2) DESEMPATE ESTABLE en cada ORDER BY no único (clave única de la fila al final). Sin esto, el orden de los
//     empates depende del plan (y la conversión 1 cambia el plan): por eso 1065 dejó fuera estas 2 funciones.
//     Con el desempate, el orden queda fijo (con cualquier plan, índice o versión de PG).
//     Ojo: frente a lo VIVO, el orden de los empates puede cambiar UNA vez (igual que finanzas_dia en 1057), y en
//     los sitios donde el desempate decide QUÉ fila se toma (distinct on / limit 1 / limit 150) el contenido puede
//     diferir solo si hay un empate real (antes lo decidía el plan). Ver 1068_ensayo.mjs.
// Guardas (si alguna falla, el generador ABORTA en vez de adivinar): conteo EXACTO de predicados convertidos,
// de predicados excluidos (bajo OR) y de cada texto de ORDER BY reemplazado.
// Fuera de 1068 a propósito: mos.fin_rentabilidad_zonas (dinero; 'top' usa LIMIT 60 con empates).
const {Client}=require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');
const fs=require('fs');
const OUT=require('path').join(__dirname,'/');
const TZ="'America/Lima'";

// [función, args, n predicados a convertir, n excluidos (bajo OR), etiqueta, [líneas a excluir], [[desde, hasta, n]] desempates]
const FUNCS=[
  ['mos.personal_dia_zona','jsonb',10,2,
   '10 predicados de día -> rango (la línea de me.presencia, bajo OR, no se toca) + desempates estables en 8 ORDER BY.',
   ["(mp.last_seen at time zone 'America/Lima')::date = v_fec or"],
   [
     // roster almacén: distinct on (id_personal) con empate en fecha_inicio -> sesión fija
     ['       order by s.id_personal, s.fecha_inicio desc\n',
      '       order by s.id_personal, s.fecha_inicio desc, s.id_sesion desc\n',1],
     // detalle de envasado por hora
     ["'colaborador', nullif(btrim(coalesce(e.colaborador,'')),'')) order by e.fecha) det",
      "'colaborador', nullif(btrim(coalesce(e.colaborador,'')),'')) order by e.fecha, e.id_envasado) det",1],
     // detalle de guías (almacén y zona)
     ["'doc', nullif(btrim(coalesce(g.numero_documento,'')),'')) order by g.fecha desc) det",
      "'doc', nullif(btrim(coalesce(g.numero_documento,'')),'')) order by g.fecha desc, g.id_guia desc) det",2],
     // tarjetas de almacén (dos personas con el mismo nombre y el mismo nro de auditados)
     ['    ) order by coalesce(a.n,0) desc, coalesce(r.nombre_disp,r.nombre_first))\n',
      '    ) order by coalesce(a.n,0) desc, coalesce(r.nombre_disp,r.nombre_first), r.id_personal)\n',1],
     // roster zona: distinct on (k) con varios candidatos de id_personal null -> fila fija
     ['order by k, id_personal nulls last\n',
      'order by k, id_personal nulls last, nombre_disp, rol\n',1],
     // tickets del vendedor (orden y corte de 150)
     ["'MATCHEADO')) order by t.fecha desc)",
      "'MATCHEADO')) order by t.fecha desc, t.id_venta desc)",1],
     ['order by v2.fecha desc limit 150) t) det',
      'order by v2.fecha desc, v2.id_venta desc limit 150) t) det',1],
   ]],
  ['mos.reporte_zona_productos','jsonb',6,0,
   '6 predicados de rango -> sargables + desempates estables en 9 ORDER BY (3 limit 1 de catálogo, personal, vendedores, padres, hijos).',
   [],
   [
     // producto vendido: limit 1 con empate (miembros factor 1 del mismo sku_base) -> el más reciente (convención de wh.stock_enriquecido)
     ["(p2.tipo_producto::text = 'CANONICO') desc\n       limit 1",
      "(p2.tipo_producto::text = 'CANONICO') desc, p2.created_at desc nulls last, p2.id_producto desc\n       limit 1",1],
     ["order by (g.tipo_producto::text = 'CANONICO') desc, g.codigo_barra limit 1",
      "order by (g.tipo_producto::text = 'CANONICO') desc, g.codigo_barra, g.id_producto limit 1",1],
     ["(coalesce(nullif(btrim(r.codigo_producto_base),''),'') = '') desc, r.codigo_barra\n       limit 1",
      "(coalesce(nullif(btrim(r.codigo_producto_base),''),'') = '') desc, r.codigo_barra, r.id_producto\n       limit 1",1],
     // personal: se expone la clave del group by (zona + persona) para desempatar
     ["select coalesce(jsonb_agg(x order by (x->>'total')::numeric desc), '[]'::jsonb) into v_pers from (",
      "select coalesce(jsonb_agg(x order by (x->>'total')::numeric desc, q.z, q.k), '[]'::jsonb) into v_pers from (",1],
     ["             'pendiente', bool_or(coalesce(l.estado,'') <> 'PAGADA')) x\n",
      "             'pendiente', bool_or(coalesce(l.estado,'') <> 'PAGADA')) x, l.zona z, coalesce(nullif(l.id_personal,''), l.nombre) k\n",1],
     // vendedores: idem con la clave (zona, vend)
     ["select coalesce(jsonb_agg(x order by (x->>'venta')::numeric desc), '[]'::jsonb) into v_vend from (",
      "select coalesce(jsonb_agg(x order by (x->>'venta')::numeric desc, q.z, q.k), '[]'::jsonb) into v_vend from (",1],
     ["case when j.pago is null then null else round(j.pago,2) end) order by j.dia)) x\n",
      "case when j.pago is null then null else round(j.pago,2) end) order by j.dia)) x, j.zona z, j.vend k\n",1],
     // padres (clave = cod) e hijos (clave = hcod dentro del padre)
     ["select coalesce(jsonb_agg(x order by (x->>'venta')::numeric desc), '[]'::jsonb) into v_padres from (",
      "select coalesce(jsonb_agg(x order by (x->>'venta')::numeric desc, x->>'cod'), '[]'::jsonb) into v_padres from (",1],
     ["'origen', origen, 'peso', peso) order by venta desc)) x",
      "'origen', origen, 'peso', peso) order by venta desc, hcod)) x",1],
   ]],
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
  return rep(src,'AS $function$\n',`AS $function$\n-- [1068] perf: ${txt}\n`,1,label+' tag');
}

let c;
(async()=>{
  c=new Client({connectionString:fs.readFileSync('C:/Users/ISO/.sb_db.url','utf8').trim(),ssl:{rejectUnauthorized:false}});
  await c.connect();
  await c.query('begin transaction read only');
  const fwd=[],rb=[],names=[];
  for(const [f,a,n,nSkip,txt,skip,des] of FUNCS){
    const r=await c.query(`select pg_get_functiondef($1::regprocedure) d`,[`${f}(${a})`]);
    let live=r.rows[0].d.replace(/\r\n/g,'\n');
    if(!live.endsWith('\n'))live+='\n';
    let neu=tag(live,f,txt);
    neu=sargAll(neu,n,nSkip,f,skip||[]);
    for(const [from,to,k] of des) neu=rep(neu,from,to,k,`${f} desempate ${JSON.stringify(from.trim().slice(0,50))}`);
    fwd.push(`-- ───────────── ${f}(${a}) ─────────────\n`+neu.replace(/\n$/,'')+';\n');
    rb.push(`-- ───────────── ${f}(${a}) (versión viva al ${new Date().toISOString().slice(0,10)}) ─────────────\n`+live.replace(/\n$/,'')+';\n');
    names.push(f.split('.'));
  }
  await c.query('rollback');await c.end();
  const lima=new Intl.DateTimeFormat('sv-SE',{timeZone:'America/Lima',dateStyle:'short',timeStyle:'short'}).format(new Date());
  const lst=FUNCS.map(([f,a,n,ns,,,des])=>`--   ${(f+'('+a+')').padEnd(36)}: ${n} predicado(s)${ns?` (+${ns} bajo OR sin tocar)`:''} · ${des.reduce((s,d)=>s+d[2],0)} ORDER BY con desempate`).join('\n');
  const head=`-- 1068 · perf · desempates estables + predicados de fecha sargables — MOS (rzbzdeipbtqkzjqdchqk)
-- Generado por 1068_generar.cjs desde pg_get_functiondef VIVO (${lima} Lima). create or replace conserva firma,
-- SECURITY DEFINER, search_path, volatilidad, SET statement_timeout y GRANTs (los ACL no se tocan).
${lst}
-- Equivalencia de fechas: (ts at time zone 'America/Lima')::date = d  <=>  ts >= d::timestamp at time zone 'America/Lima'
--               and ts < (d+1)::timestamp at time zone 'America/Lima'; 'between' análogo. Exacta en lógica de 3 valores.
-- Desempates: cada ORDER BY no único termina en la clave única de la fila (id_sesion, id_envasado, id_guia, id_venta,
--   id_producto, clave del group by). El CONTENIDO es el mismo multiconjunto; solo cambia (una vez) el orden de los
--   empates. Excepción: en distinct on / limit 1 / limit 150 el desempate elige la fila cuando hay un empate real
--   (antes la elegía el plan). Los consumidores (MOS app.js · Personal del día, reporte-zonas.html) no dependen de la
--   posición entre llamadas: pintan en el orden recibido o reordenan por valor en el cliente.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>   (apply.cjs ya envuelve en begin/commit)
-- Ensayo QA:   node "<repo>/supabase/1068_ensayo.mjs"  (siempre ROLLBACK)
-- Rollback:    1068_rollback.sql (versiones vivas previas, verbatim)
set local lock_timeout = '5s';
set local statement_timeout = '60s';

`;
  const tail=`
select n.nspname||'.'||p.proname as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (${names.map(([s,p])=>`('${s}','${p}')`).join(',')})
 order by 1;
`;
  fs.writeFileSync(OUT+'1068_desempates_sargable.sql',head+fwd.join('\n')+tail);
  fs.writeFileSync(OUT+'1068_rollback.sql',`-- 1068 ROLLBACK · restaura las ${FUNCS.length} funciones a su versión viva previa (pg_get_functiondef, generado ${lima} Lima).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '5s';

`+rb.join('\n')+tail);
  console.log(`OK generado (${FUNCS.length} funciones)`);
})().catch(async e=>{console.log('FAIL',e.message);process.exitCode=1;try{await c.query('rollback');}catch{} try{await c.end();}catch{}});
