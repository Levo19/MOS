// 1065 · ENSAYO (QA) · compara la salida VIVA vs 1065 de cada función, dentro de UNA transacción REPEATABLE READ
// que SIEMPRE termina en ROLLBACK (nunca commit). Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1065_ensayo.mjs"
//   opciones: --force-drift   (ensaya aunque la versión viva ya no coincida con 1065_rollback.sql)
//             --solo=<regex>  (solo las funciones cuyo nombre calza)
// Método:
//   0) drift: lo vivo debe ser idéntico a 1065_rollback.sql (si no, 1065 pisaría un cambio posterior).
//   1) casos reales (3+ por función): hoy, ayer, hace 7 y 14 días, el día de mayor venta de los últimos 60,
//      las zonas reales, los 3 SKU / códigos de barra / proveedores con más movimiento, personas con fila ese día.
//   2) VIVA: por caso, salida (texto jsonb, o multiconjunto ordenado si la función devuelve filas) + buffers
//      (EXPLAIN ANALYZE BUFFERS). Cada llamada va entre SAVEPOINT y ROLLBACK TO SAVEPOINT: deshace tablas temporales
//      y cualquier escritura.
//   3) se aplica 1065 en la MISMA transacción y se repite 2).
//   4) compara byte a byte. La foto es la misma en ambas corridas (REPEATABLE READ: ninguna venta concurrente
//      puede colarse entre VIVA y 1065; now() también es fijo en la tx).
// claims: request.jwt.claims = {"app":"MOS"} (las funciones exigen _claim_ok / jwt_app MOS).
// lock_timeout 2s · statement_timeout 30s. Correr fuera del horario de venta.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const FWD = fs.readFileSync(path.join(DIR, '1065_perf_sargable_lote2.sql'), 'utf8').replace(/\r\n/g, '\n');
const RB = fs.readFileSync(path.join(DIR, '1065_rollback.sql'), 'utf8').replace(/\r\n/g, '\n');
const ARGS = process.argv.slice(2);
const FORCE_DRIFT = ARGS.includes('--force-drift');
const SOLO = (ARGS.find(a => a.startsWith('--solo=')) || '').slice(7);
const SOLO_RE = SOLO ? new RegExp(SOLO) : null;

function bloques(sql) {
  const out = {};
  const re = /^-- ─+ ([a-z_]+\.[a-z_]+)\(([a-z, ]*)\)[^\n]*\n([\s\S]*?\$function\$\n?);\n/gm;
  let m;
  while ((m = re.exec(sql))) out[`${m[1]}(${m[2]})`] = m[3].replace(/\n$/, '') + '\n';
  return out;
}
const RB_DEFS = bloques(RB);
const FWD_DEFS = bloques(FWD);
const KEYS = Object.keys(FWD_DEFS);
const norm = s => s.replace(/\r\n/g, '\n').replace(/\n+$/, '');

function canon(x) {
  if (Array.isArray(x)) return x.map(canon).map(v => JSON.stringify(v)).sort().map(s => JSON.parse(s));
  if (x && typeof x === 'object') { const o = {}; for (const k of Object.keys(x).sort()) o[k] = canon(x[k]); return o; }
  return x;
}
function firstDiff(a, b, p = '$') {
  if (JSON.stringify(a) === JSON.stringify(b)) return null;
  if (typeof a !== typeof b || a === null || b === null || Array.isArray(a) !== Array.isArray(b))
    return `${p}: ${JSON.stringify(a)?.slice(0, 140)} != ${JSON.stringify(b)?.slice(0, 140)}`;
  if (Array.isArray(a)) {
    if (a.length !== b.length) return `${p}: largo ${a.length} != ${b.length}`;
    for (let i = 0; i < a.length; i++) { const d = firstDiff(a[i], b[i], `${p}[${i}]`); if (d) return d; }
    return null;
  }
  if (typeof a === 'object') {
    for (const k of new Set([...Object.keys(a), ...Object.keys(b)])) { const d = firstDiff(a[k], b[k], `${p}.${k}`); if (d) return d; }
    return null;
  }
  return `${p}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`;
}

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1065 ensayo · hora Lima ${lima}`);
const q = async (sql, params) => (await c.query(sql, params)).rows;

let exitCode = 0;
try {
  await c.connect();
  await q('begin isolation level repeatable read');
  await q("set local lock_timeout = '2s'");
  await q("set local statement_timeout = '30s'");
  await q(`set local request.jwt.claims = '{"app":"MOS"}'`);

  // ── 0. drift ──
  const drift = [];
  for (const key of KEYS) {
    if (!RB_DEFS[key]) throw new Error(`bloque no encontrado en 1065_rollback.sql para ${key}`);
    const live = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(live) === norm(FWD_DEFS[key])) drift.push(`${key}: YA TIENE 1065 aplicado`);
    else if (norm(live) !== norm(RB_DEFS[key])) drift.push(`${key}: la versión viva difiere de 1065_rollback.sql`);
  }
  if (drift.length) {
    console.log('DRIFT:\n  ' + drift.join('\n  '));
    if (!FORCE_DRIFT) { console.log('Abortado (regenerar con 1065_generar.cjs, o --force-drift).'); exitCode = 2; throw new Error('drift'); }
  } else console.log(`drift: OK (${KEYS.length} funciones, vivo == 1065_rollback.sql)`);

  // ── 1. casos reales ──
  const d = async e => (await q(`select (${e})::text d`))[0].d;
  const hoy = await d(`(now() at time zone 'America/Lima')::date`);
  const ayer = await d(`(now() at time zone 'America/Lima')::date - 1`);
  const h7 = await d(`(now() at time zone 'America/Lima')::date - 7`);
  const h14 = await d(`(now() at time zone 'America/Lima')::date - 14`);
  const h30 = await d(`(now() at time zone 'America/Lima')::date - 30`);
  const h60 = await d(`(now() at time zone 'America/Lima')::date - 60`);
  const pico = (await q(`select (fecha at time zone 'America/Lima')::date::text d from me.ventas
                          where fecha >= now() - interval '60 days' group by 1 order by count(*) desc limit 1`))[0].d;
  const dias = [...new Set([hoy, ayer, h7, h14, pico])];
  const zonas = (await q(`select id_zona from mos.zonas order by 1`)).map(r => r.id_zona);
  const zonasVenta = (await q(`select zona_id z from me.ventas where fecha >= now() - interval '60 days' and coalesce(zona_id,'') <> ''
                                group by 1 order by count(*) desc limit 2`)).map(r => r.z);
  const skus = (await q(`select p.sku_base s from me.ventas_detalle d join me.ventas v on v.id_venta = d.id_venta
                           join mos.productos p on p.codigo_barra = d.cod_barras
                          where v.fecha >= now() - interval '30 days' and coalesce(p.sku_base,'') <> ''
                          group by 1 order by count(*) desc limit 3`)).map(r => r.s);
  const cbs = (await q(`select d.cod_barras cb, v.zona_id z from me.ventas_detalle d join me.ventas v on v.id_venta = d.id_venta
                         where v.fecha >= now() - interval '30 days' and coalesce(d.cod_barras,'') <> '' and coalesce(v.zona_id,'') <> ''
                         group by 1, 2 order by count(*) desc limit 3`));
  const provs = (await q(`select id_proveedor p from wh.guias where coalesce(id_proveedor,'') <> '' and fecha >= now() - interval '90 days'
                           group by 1 order by count(*) desc limit 3`)).map(r => r.p);
  const pers = (await q(`select id_personal p, (fecha at time zone 'America/Lima')::date::text d from mos.liquidaciones_dia
                          where (fecha at time zone 'America/Lima')::date = any($1::date[]) and coalesce(id_personal,'') <> ''
                            and exists (select 1 from mos.personal pp where pp.id_personal = liquidaciones_dia.id_personal)
                          order by venta_cobrada desc nulls last, id_personal limit 4`, [dias]));
  console.log(`días: ${dias.join(' ')} (pico ${pico}) · zonas: ${zonas.join(',')} · skus: ${skus.join(',')} · provs: ${provs.join(',')}`);

  // resumen_dia alimenta materializar_liquidacion_dia (dinero): se ensaya cada día de las últimas 2 semanas + el pico
  const dias15 = [...new Set([...(await q(`select (((now() at time zone 'America/Lima')::date) - g)::text d from generate_series(0, 14) g`)).map(r => r.d), pico])];
  const J = o => JSON.stringify(o);
  const CASOS = {
    'mos.resumen_dia(date, text)': [...dias15.map(x => [`'${x}'::date, null`, `${x} todos`]),
                                    ...pers.map(r => [`'${r.d}'::date, '${r.p}'`, `${r.d} ${r.p}`])],
    'mos.liquidaciones_pendientes(jsonb)': [[J({}), 'default (30 días)'], [J({ desde: h60, hasta: hoy }), '60 días'], [J({ desde: h14, hasta: ayer }), 'h14..ayer']],
    'me.radio_ventas()': [['', 'única (sin parámetros; usa now())']],
    'mos.finanzas_dia_sku(jsonb)': dias.slice(1).flatMap(x => skus.slice(0, 2).map(s => [J({ fecha: x, skuBase: s }), `${x} ${s}`])),
    'mos.finanzas_dia_sku_tickets(jsonb)': [ayer, pico, h7].flatMap(x => skus.slice(0, 2).map(s => [J({ fecha: x, skuBase: s }), `${x} ${s}`])),
    'mos.finanzas_dia_sku_tramos(jsonb)': [hoy, ayer, pico, h7].flatMap(x => skus.map(s => [J({ fecha: x, skuBase: s }), `${x} ${s}`])),
    'me.creditos_pendientes(integer)': [['7', '7 días'], ['30', '30 días'], ['120', '120 días']],
    'mos.cabina_drill(jsonb)': [[J({ tipo: 'hora', hora: 10, offset: 0 }), 'hora 10 sem 0'], [J({ tipo: 'hora', hora: 18, offset: -1 }), 'hora 18 sem -1'],
                                [J({ tipo: 'zona', zona: zonasVenta[0] || 'ZONA-01', offset: 0 }), 'zona sem 0'], [J({ tipo: 'zona', zona: zonasVenta[0] || 'ZONA-01', offset: -2 }), 'zona sem -2'],
                                [J({ tipo: 'dia', fecha: ayer }), 'dia ayer']],
    'mos.cabina_heat_dias(jsonb)': [[J({ offset: 0 }), 'sem 0'], [J({ offset: -1 }), 'sem -1'], [J({ offset: -3 }), 'sem -3']],
    'mos.cabina_dia_zonas(jsonb)': dias.map(x => [J({ fecha: x }), x]),
    'me.zona_panel(jsonb)': zonas.map(z => [J({ zona: z }), z]),
    'mos.finanzas_rango(text, text)': [[`'${ayer}', '${hoy}'`, 'ayer..hoy'], [`'${h30}', '${hoy}'`, '30 días'], [`'${h14}', '${h7}'`, 'h14..h7'], [`'${pico}', '${pico}'`, 'pico'], [`'${h60}', '${hoy}'`, '60 días']],
    'mos.fin_rentabilidad_zonas(jsonb)': [[J({}), 'default (desde 2026-01-01)'], [J({ desde: h30, hasta: hoy }), '30 días'], [J({ desde: h7, hasta: ayer }), 'h7..ayer']],
    'mos.analitica_producto(jsonb)': [...skus.map(s => [J({ skuBase: s }), `${s} 30d`]), [J({ skuBase: skus[0], dias: 7 }), `${skus[0]} 7d`]],
    'me.analitica_pos(jsonb)': cbs.map(r => [J({ codigoBarra: r.cb, zona: r.z }), `${r.cb} ${r.z}`]),
    'mos.insights_stock(jsonb)': [[J({ dias: 7 }), '7'], [J({ dias: 30 }), '30'], [J({ dias: 90 }), '90']],
    'mos.stock_unificado(jsonb)': [...skus.map(s => [J({ skuBase: s }), `${s} 7d`]), [J({ skuBase: skus[0], rangoDias: 30 }), `${skus[0]} 30d`]],
    'mos.productos_sin_venta(jsonb)': [[J({ dias: 7 }), '7'], [J({ dias: 30 }), '30'], [J({ dias: 60 }), '60']],
    'mos.ranking_zonas(jsonb)': [[J({ dias: 1 }), '1'], [J({ dias: 7 }), '7'], [J({ dias: 30 }), '30']],
    'mos.catalogo_stock_resumen(jsonb)': [[J({ dias: 7 }), '7'], [J({ dias: 30 }), '30'], [J({ dias: 90 }), '90']],
    'mos.productos_proveedor_stock(jsonb)': [...provs.map(p => [J({ idProveedor: p }), `${p} 30d`]), [J({ idProveedor: provs[0], rangoDias: 7 }), `${provs[0]} 7d`]],
    'mos.prov_stock_ubicaciones(jsonb)': provs.map(p => [J({ idProveedor: p }), p]),
    'me._riz_ventas_base(date, date)': [[`'${h30}'::date, '${hoy}'::date`, '30 días'], [`'${h7}'::date, '${ayer}'::date`, 'h7..ayer'], [`'${pico}'::date, '${pico}'::date`, 'pico']],
    'mos.regulador_reporte(jsonb)': [[J({}), 'única (sin parámetros; usa now())']],
    'mos.reporte_zona_productos(jsonb)': [[J({ zona: zonasVenta[0], dias: 1 }), `${zonasVenta[0]} 1d`], [J({ zona: zonasVenta[0], dias: 7 }), `${zonasVenta[0]} 7d`],
                                          [J({ dias: 30 }), 'TODAS 30d'], ...(zonasVenta[1] ? [[J({ zona: zonasVenta[1], dias: 14 }), `${zonasVenta[1]} 14d`]] : [])],
    'mos.personal_dia_zona(jsonb)': [...[hoy, ayer, h7].flatMap(x => zonasVenta.map(z => [J({ zona: z, fecha: x }), `${z} ${x}`])),
                                     [J({ zona: 'ALMACEN', fecha: ayer }), `ALMACEN ${ayer}`]],
  };
  const SETOF = new Set(['me._riz_ventas_base(date, date)']);
  const expr = (key, args) => {
    const fn = key.slice(0, key.indexOf('('));
    const lit = /^[{\[]/.test(args) ? `'${args.replace(/'/g, "''")}'::jsonb` : args;
    return SETOF.has(key)
      ? `(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text), '[]'::jsonb)::text from ${fn}(${lit}) t)`
      : `${fn}(${lit})::text`;
  };
  const sel = KEYS.filter(k => !SOLO_RE || SOLO_RE.test(k));
  for (const k of sel) if (!CASOS[k] || CASOS[k].length === 0) throw new Error(`sin casos para ${k}`);

  async function corrida(etq) {
    const R = {};
    for (const k of sel) for (const [args, label] of CASOS[k]) {
      const id = `${k} · ${label}`;
      await q('savepoint s1');
      let out, buf, ms;
      try {
        out = (await q(`select ${expr(k, args)} as j`))[0].j;
        await q('rollback to savepoint s1');
        const e = (await q(`explain (analyze, buffers, format json) select ${expr(k, args)}`))[0]['QUERY PLAN'][0];
        buf = (e.Plan['Shared Hit Blocks'] || 0) + (e.Plan['Shared Read Blocks'] || 0); ms = e['Execution Time'];
      } catch (e) { out = 'ERROR: ' + e.message; }
      await q('rollback to savepoint s1');
      R[id] = { k, out, buf, ms };
    }
    console.log(`  corrida ${etq}: ${Object.keys(R).length} casos`);
    return R;
  }

  // ── 2. VIVA ──
  const A = await corrida('VIVA');
  // ── 3. 1065 en la misma tx ──
  await q(FWD.replace(/^set local [^\n]*\n/gm, ''));
  await q("set local statement_timeout = '30s'");
  for (const key of KEYS) {
    const now = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(now) !== norm(FWD_DEFS[key])) throw new Error(`tras aplicar 1065 en la tx, ${key} no quedó igual al archivo`);
  }
  const B = await corrida('1065');

  // ── 4. comparación ──
  let fallos = 0;
  const porFn = {};
  console.log('\nfunción · caso | idéntico | buffers VIVA -> 1065 | ms VIVA -> 1065 | nota');
  for (const id of Object.keys(A)) {
    const a = A[id], b = B[id];
    const ident = a.out === b.out;
    let nota = '';
    if (!ident) {
      fallos++;
      try {
        const ja = JSON.parse(a.out), jb = JSON.parse(b.out);
        nota = JSON.stringify(canon(ja)) === JSON.stringify(canon(jb)) ? 'SOLO ORDEN DE EMPATES en ' + firstDiff(ja, jb) : firstDiff(ja, jb);
      } catch { nota = `${a.out.slice(0, 120)} != ${b.out.slice(0, 120)}`; }
    }
    if (/^ERROR/.test(a.out)) nota += ` [error en ambas: ${a.out.slice(0, 90)}]`;
    else if (/"ok": false/.test(a.out)) nota += ` [caso devuelve ok:false: ${a.out.slice(0, 90)}]`;
    const f = porFn[a.k] ||= { n: 0, ok: 0, bA: 0, bB: 0, mA: 0, mB: 0 };
    f.n++; if (ident) f.ok++; f.bA += a.buf || 0; f.bB += b.buf || 0; f.mA += a.ms || 0; f.mB += b.ms || 0;
    console.log(`${id} | ${ident ? 'SÍ' : 'NO'} | ${a.buf ?? '-'} -> ${b.buf ?? '-'} | ${a.ms?.toFixed(1) ?? '-'} -> ${b.ms?.toFixed(1) ?? '-'} | ${nota} | ${a.out.length} car.`);
  }
  console.log('\nRESUMEN por función | casos | idénticos | buffers totales VIVA -> 1065 | ms totales VIVA -> 1065');
  for (const [k, f] of Object.entries(porFn))
    console.log(`${k} | ${f.n} | ${f.ok}/${f.n} | ${f.bA} -> ${f.bB} (${f.bA ? Math.round(100 - 100 * f.bB / f.bA) : 0}% menos) | ${f.mA.toFixed(0)} -> ${f.mB.toFixed(0)}`);
  console.log(fallos ? `\nRESULTADO: ${fallos} caso(s) con diferencia -> NO aplicar esas funciones` : '\nRESULTADO: IDÉNTICO en todos los casos');
  if (fallos) exitCode = 1;
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  process.exitCode = exitCode;
}
