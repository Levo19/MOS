// 1068 · ENSAYO (QA) · compara la salida VIVA vs 1068 de mos.personal_dia_zona y mos.reporte_zona_productos,
// dentro de UNA transacción REPEATABLE READ que SIEMPRE termina en ROLLBACK (nunca commit). Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1068_ensayo.mjs"
//   opciones: --force-drift   (ensaya aunque la versión viva ya no coincida con 1068_rollback.sql)
//             --solo=<regex>  (solo las funciones cuyo nombre calza)
// Método:
//   0) drift: lo vivo debe ser idéntico a 1068_rollback.sql (si no, 1068 pisaría un cambio posterior).
//   1) casos reales: personal_dia_zona en hoy/ayer/h7/h14/pico × zonas con venta + ALMACEN en 5 días;
//      reporte_zona_productos con 1/7/14/30/62 días × zonas con venta + TODAS.
//   2) VIVA: salida (texto jsonb) + buffers y ms (EXPLAIN ANALYZE BUFFERS de la llamada, incluye lo anidado).
//      Cada llamada entre SAVEPOINT y ROLLBACK TO SAVEPOINT (reporte_zona_productos crea una tabla temporal).
//   3) se aplica 1068 en la MISMA transacción y se repite 2). REPEATABLE READ: misma foto, now() fijo.
//   4) veredicto por caso:
//        IDÉNTICO          = mismo texto byte a byte;
//        MISMO CONTENIDO   = mismo multiconjunto en todos los niveles (arrays ordenados canónicamente), y se listan
//                            los arrays que cambiaron SOLO el orden de empates (ruta generalizada con [*]);
//        CONTENIDO DISTINTO = falla (se muestra la primera diferencia).
//      Además, por cada array que cambió de orden se verifica que la clave de orden PRINCIPAL (la que ya existía en
//      lo vivo) siga en el mismo orden: así se prueba que solo se movieron filas EMPATADAS.
// claims: request.jwt.claims = {"app":"MOS"}. lock_timeout 2s · statement_timeout 30s.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const FWD = fs.readFileSync(path.join(DIR, '1068_desempates_sargable.sql'), 'utf8').replace(/\r\n/g, '\n');
const RB = fs.readFileSync(path.join(DIR, '1068_rollback.sql'), 'utf8').replace(/\r\n/g, '\n');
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
const C = x => JSON.stringify(canon(x));
function firstDiff(a, b, p = '$') {
  if (JSON.stringify(a) === JSON.stringify(b)) return null;
  if (typeof a !== typeof b || a === null || b === null || Array.isArray(a) !== Array.isArray(b))
    return `${p}: ${JSON.stringify(a)?.slice(0, 160)} != ${JSON.stringify(b)?.slice(0, 160)}`;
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
// Clave de orden PRINCIPAL que ya tenía lo vivo, por ruta generalizada (para probar que solo se mueven empates).
const SORTKEY = {
  'personal': (e, ctx) => ctx.fn.startsWith('mos.personal_dia_zona')
    ? (e.rolKind === 'alm' ? [-(+e.auditados || 0), e.nombre] : [-(+e.vendido || 0), e.nombre])
    : [-(+e.total || 0)],
  'personal[*].envasado': e => [e.hora],
  'personal[*].guias': e => [e.hora],   // fecha desc; hora = HH24:MI de esa fecha (misma secuencia si solo se mueven empates)
  'personal[*].ventas': e => [e.hora],
  'vendedores': e => [-(+e.venta || 0)],
  'padres': e => [-(+e.venta || 0)],
  'padres[*].hijos': e => [-(+e.venta || 0)],
};
function cmpKey(a, b) { for (let i = 0; i < Math.max(a.length, b.length); i++) { if (a[i] < b[i]) return -1; if (a[i] > b[i]) return 1; } return 0; }
// Recorre a/b (mismo multiconjunto) y anota cada array que cambió SOLO de orden; verifica la clave principal.
function cambiosOrden(a, b, p, out, ctx) {
  if (JSON.stringify(a) === JSON.stringify(b)) return;
  if (Array.isArray(a) && Array.isArray(b)) {
    const g = p.replace(/\[\d+\]/g, '[*]').replace(/^\$\.?/, '');
    const mismoPos = a.length === b.length && a.every((x, i) => C(x) === C(b[i]));
    if (!mismoPos) {
      const r = out[g] ||= { veces: 0, claveOk: true, sinClave: false };
      r.veces++;
      const kf = SORTKEY[g];
      if (kf) {
        const ka = a.map(e => kf(e, ctx)), kb = b.map(e => kf(e, ctx));
        if (JSON.stringify(ka) !== JSON.stringify(kb)) r.claveOk = false;
      } else r.sinClave = true;
      // emparejar por contenido para seguir bajando (arrays anidados dentro de elementos que se movieron)
      const pool = new Map();
      b.forEach(x => { const k = C(x); (pool.get(k) || pool.set(k, []).get(k)).push(x); });
      a.forEach((x, i) => { const m = pool.get(C(x)); if (m && m.length) cambiosOrden(x, m.shift(), `${p}[${i}]`, out, ctx); });
    } else a.forEach((x, i) => cambiosOrden(x, b[i], `${p}[${i}]`, out, ctx));
    return;
  }
  if (a && b && typeof a === 'object') for (const k of Object.keys(a)) cambiosOrden(a[k], b[k], `${p}.${k}`, out, ctx);
}

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1068 ensayo · hora Lima ${lima}`);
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
    if (!RB_DEFS[key]) throw new Error(`bloque no encontrado en 1068_rollback.sql para ${key}`);
    const live = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(live) === norm(FWD_DEFS[key])) drift.push(`${key}: YA TIENE 1068 aplicado`);
    else if (norm(live) !== norm(RB_DEFS[key])) drift.push(`${key}: la versión viva difiere de 1068_rollback.sql`);
  }
  if (drift.length) {
    console.log('DRIFT:\n  ' + drift.join('\n  '));
    if (!FORCE_DRIFT) { console.log('Abortado (regenerar con 1068_generar.cjs, o --force-drift).'); exitCode = 2; throw new Error('drift'); }
  } else console.log(`drift: OK (${KEYS.length} funciones, vivo == 1068_rollback.sql)`);

  // ── 1. casos reales ──
  const d = async e => (await q(`select (${e})::text d`))[0].d;
  const hoy = await d(`(now() at time zone 'America/Lima')::date`);
  const ayer = await d(`(now() at time zone 'America/Lima')::date - 1`);
  const h7 = await d(`(now() at time zone 'America/Lima')::date - 7`);
  const h14 = await d(`(now() at time zone 'America/Lima')::date - 14`);
  const pico = (await q(`select (fecha at time zone 'America/Lima')::date::text d from me.ventas
                          where fecha >= now() - interval '60 days' group by 1 order by count(*) desc limit 1`))[0].d;
  const dias = [...new Set([hoy, ayer, h7, h14, pico])];
  const zonasVenta = (await q(`select zona_id z from me.ventas where fecha >= now() - interval '60 days' and coalesce(zona_id,'') like 'ZONA-%'
                                group by 1 order by count(*) desc limit 3`)).map(r => r.z);
  // días con envasados / sesiones de almacén (para que ALMACEN tenga datos reales)
  const diasAlm = (await q(`select (fecha at time zone 'America/Lima')::date::text d from wh.envasados
                             where fecha >= now() - interval '60 days' group by 1 order by count(*) desc limit 3`)).map(r => r.d);
  console.log(`días: ${dias.join(' ')} (pico ${pico}) · zonas: ${zonasVenta.join(',')} · días almacén: ${diasAlm.join(' ')}`);
  const J = o => JSON.stringify(o);
  const CASOS = {
    'mos.personal_dia_zona(jsonb)': [
      ...dias.flatMap(x => zonasVenta.map(z => [J({ zona: z, fecha: x }), `${z} ${x}`])),
      ...[...new Set([...dias, ...diasAlm])].map(x => [J({ zona: 'ALMACEN', fecha: x }), `ALMACEN ${x}`]),
    ],
    'mos.reporte_zona_productos(jsonb)': [
      ...[1, 7, 30].flatMap(n => zonasVenta.map(z => [J({ zona: z, dias: n }), `${z} ${n}d`])),
      ...[1, 7, 14, 30, 62].map(n => [J({ dias: n }), `TODAS ${n}d`]),
    ],
  };
  const sel = KEYS.filter(k => !SOLO_RE || SOLO_RE.test(k));
  for (const k of sel) if (!CASOS[k] || CASOS[k].length === 0) throw new Error(`sin casos para ${k}`);
  const expr = (key, args) => `${key.slice(0, key.indexOf('('))}('${args.replace(/'/g, "''")}'::jsonb)::text`;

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
  // ── 3. 1068 en la misma tx ──
  await q(FWD.replace(/^set local [^\n]*\n/gm, ''));
  await q("set local statement_timeout = '30s'");
  for (const key of KEYS) {
    const now = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(now) !== norm(FWD_DEFS[key])) throw new Error(`tras aplicar 1068 en la tx, ${key} no quedó igual al archivo`);
  }
  const B = await corrida('1068');

  // ── 4. comparación ──
  let fallos = 0;
  const porFn = {}, ordenGlobal = {};
  console.log('\nfunción · caso | veredicto | buffers VIVA -> 1068 | ms VIVA -> 1068 | detalle');
  for (const id of Object.keys(A)) {
    const a = A[id], b = B[id];
    let ver, nota = '';
    if (a.out === b.out) ver = 'IDÉNTICO';
    else {
      let ja, jb;
      try { ja = JSON.parse(a.out); jb = JSON.parse(b.out); } catch { ja = jb = undefined; }
      if (ja !== undefined && C(ja) === C(jb)) {
        ver = 'MISMO CONTENIDO';
        const o = {};
        cambiosOrden(ja, jb, '$', o, { fn: a.k });
        nota = 'orden de empates en: ' + Object.entries(o).map(([g, r]) => `${g} x${r.veces}${r.sinClave ? '' : (r.claveOk ? ' (clave principal intacta)' : ' (¡CLAVE PRINCIPAL ALTERADA!)')}`).join(', ');
        for (const [g, r] of Object.entries(o)) {
          const t = ordenGlobal[`${a.k} · ${g}`] ||= { casos: 0, claveOk: true };
          t.casos++; if (!r.claveOk) t.claveOk = false;
          if (!r.claveOk) { fallos++; }
        }
      } else { ver = 'CONTENIDO DISTINTO'; fallos++; nota = ja !== undefined ? firstDiff(ja, jb) : `${a.out.slice(0, 120)} != ${b.out.slice(0, 120)}`; }
    }
    if (/^ERROR/.test(a.out)) nota += ` [error: ${a.out.slice(0, 90)}]`;
    else if (/"ok": false/.test(a.out)) nota += ` [ok:false: ${a.out.slice(0, 90)}]`;
    const f = porFn[a.k] ||= { n: 0, id: 0, mc: 0, bA: 0, bB: 0, mA: 0, mB: 0 };
    f.n++; if (ver === 'IDÉNTICO') f.id++; if (ver === 'MISMO CONTENIDO') f.mc++;
    f.bA += a.buf || 0; f.bB += b.buf || 0; f.mA += a.ms || 0; f.mB += b.ms || 0;
    console.log(`${id} | ${ver} | ${a.buf ?? '-'} -> ${b.buf ?? '-'} | ${a.ms?.toFixed(1) ?? '-'} -> ${b.ms?.toFixed(1) ?? '-'} | ${nota} | ${a.out.length} car.`);
  }
  console.log('\nRESUMEN por función | casos | idénticos | mismo contenido (solo orden de empates) | buffers VIVA -> 1068 | ms VIVA -> 1068');
  for (const [k, f] of Object.entries(porFn))
    console.log(`${k} | ${f.n} | ${f.id} | ${f.mc} | ${f.bA} -> ${f.bB} (${f.bA ? Math.round(100 - 100 * f.bB / f.bA) : 0}% menos) | ${f.mA.toFixed(0)} -> ${f.mB.toFixed(0)}`);
  console.log('\nARRAYS QUE CAMBIARON SOLO EL ORDEN DE EMPATES (ruta · casos · clave principal):');
  const og = Object.entries(ordenGlobal);
  if (!og.length) console.log('  (ninguno)');
  for (const [g, t] of og) console.log(`  ${g} · ${t.casos} caso(s) · ${t.claveOk ? 'intacta' : 'ALTERADA'}`);
  console.log(fallos ? `\nRESULTADO: ${fallos} diferencia(s) de CONTENIDO o de clave principal -> NO aplicar` : '\nRESULTADO: mismo contenido en todos los casos (solo cambia el orden de empates donde se indica)');
  if (fallos) exitCode = 1;
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  process.exitCode = exitCode;
}
