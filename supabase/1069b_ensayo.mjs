// 1069b · ENSAYO (QA) · UNA transacción REPEATABLE READ que SIEMPRE termina en ROLLBACK (nunca commit). Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1069b_ensayo.mjs"
//   opciones: --force-drift · --solo=<regex>
// Método:
//   0) drift: lo vivo de las 3 funciones == 1069b_rollback.sql.
//   1) casos reales: finanzas_dia_sku y _tickets (hoy, ayer, h7, pico × 3 SKU con más venta; tickets también con
//      filtro de clave, segmento '__base__' y límite 200); liquidaciones_pendientes en 7/30/60/120 días, ventanas
//      pasadas (hasta = h30, h60, h90), un solo día y los días con colaboraciones de envasado.
//   2) VIVA: salida (texto jsonb) + buffers/ms (EXPLAIN ANALYZE BUFFERS, incluye lo anidado).
//   3) IDX: se crean en la tx (sin CONCURRENTLY) el índice de 1067 (wh.envasados(fecha)) y los 3 de 1069a, + ANALYZE
//      mos.productos. Se repite 2) con las funciones VIVAS.
//   4) 1069b: se aplica 1069b en la misma tx y se repite 2).
//   5) veredicto byte a byte VIVA == IDX == 1069b. REPEATABLE READ: misma foto y now() fijo en las 3 corridas.
//   4b) (dinero) lateral de colaboraciones de liquidaciones_pendientes: viejo vs sargable fila por fila en TODAS las
//      filas de mos.liquidaciones_dia, cualquier estado. Cualquier diferencia cuenta como falla.
// ⚠ Desde el paso 3 hasta el ROLLBACK la tx bloquea ESCRITURAS en mos.productos y wh.envasados (CREATE INDEX no
//   concurrente toma ShareLock): unos segundos. Correr fuera del horario de venta / envasado.
// claims {"app":"MOS"} · lock_timeout 2s · statement_timeout 30s.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const rd = f => fs.readFileSync(path.join(DIR, f), 'utf8').replace(/\r\n/g, '\n');
const FWD = rd('1069b_sargable_finanzas_sku.sql'), RB = rd('1069b_rollback.sql');
// sentencias sueltas de un archivo de índices (sin comentarios), sin CONCURRENTLY
const sentencias = s => s.split('\n').filter(l => !/^\s*--/.test(l)).join('\n').split(';').map(x => x.trim()).filter(Boolean)
  .map(x => x.replace(/ concurrently/i, ''));
const IDX_SQL = [...sentencias(rd('1067_indices_hot.sql')).filter(x => /ix_wh_envasados_fecha/.test(x)),
                 ...sentencias(rd('1069a_indices_productos.sql'))];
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
const RB_DEFS = bloques(RB), FWD_DEFS = bloques(FWD), KEYS = Object.keys(FWD_DEFS);
const norm = s => s.replace(/\r\n/g, '\n').replace(/\n+$/, '');
function firstDiff(a, b, p = '$') {
  if (JSON.stringify(a) === JSON.stringify(b)) return null;
  if (typeof a !== typeof b || a === null || b === null || Array.isArray(a) !== Array.isArray(b))
    return `${p}: ${JSON.stringify(a)?.slice(0, 140)} != ${JSON.stringify(b)?.slice(0, 140)}`;
  if (Array.isArray(a)) {
    if (a.length !== b.length) return `${p}: largo ${a.length} != ${b.length}`;
    for (let i = 0; i < a.length; i++) { const d = firstDiff(a[i], b[i], `${p}[${i}]`); if (d) return d; }
    return null;
  }
  if (typeof a === 'object') { for (const k of new Set([...Object.keys(a), ...Object.keys(b)])) { const d = firstDiff(a[k], b[k], `${p}.${k}`); if (d) return d; } return null; }
  return `${p}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`;
}
const dif = (x, y) => { try { return firstDiff(JSON.parse(x), JSON.parse(y)); } catch { return `${x.slice(0, 100)} != ${y.slice(0, 100)}`; } };

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1069b ensayo · hora Lima ${lima}`);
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
    if (!RB_DEFS[key]) throw new Error(`bloque no encontrado en 1069b_rollback.sql para ${key}`);
    const live = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(live) === norm(FWD_DEFS[key])) drift.push(`${key}: YA TIENE 1069b aplicado`);
    else if (norm(live) !== norm(RB_DEFS[key])) drift.push(`${key}: la versión viva difiere de 1069b_rollback.sql`);
  }
  if (drift.length) {
    console.log('DRIFT:\n  ' + drift.join('\n  '));
    if (!FORCE_DRIFT) { console.log('Abortado (regenerar con 1069b_generar.cjs, o --force-drift).'); exitCode = 2; throw new Error('drift'); }
  } else console.log(`drift: OK (${KEYS.length} funciones, vivo == 1069b_rollback.sql)`);
  const yaIdx = (await q(`select indexname from pg_indexes where indexname in ('ix_wh_envasados_fecha','ix_productos_sku_base_norm','ix_productos_cb_norm','ix_productos_id_norm')`)).map(r => r.indexname);
  console.log(`índices de 1067/1069a ya vivos: ${yaIdx.length ? yaIdx.join(', ') : 'ninguno (se crean en la tx)'}`);

  // ── 1. casos reales ──
  const d = async e => (await q(`select (${e})::text d`))[0].d;
  const H = n => d(`(now() at time zone 'America/Lima')::date - ${n}`);
  const hoy = await H(0), ayer = await H(1), h7 = await H(7), h30 = await H(30), h60 = await H(60), h90 = await H(90), h120 = await H(120);
  const pico = (await q(`select (fecha at time zone 'America/Lima')::date::text d from me.ventas
                          where fecha >= now() - interval '60 days' group by 1 order by count(*) desc limit 1`))[0].d;
  const skus = (await q(`select p.sku_base s from me.ventas_detalle dd join me.ventas v on v.id_venta = dd.id_venta
                           join mos.productos p on p.codigo_barra = dd.cod_barras
                          where v.fecha >= now() - interval '30 days' and coalesce(p.sku_base,'') <> ''
                          group by 1 order by count(*) desc limit 3`)).map(r => r.s);
  // clave real (código de barras de una presentación del 1er SKU) para el filtro de tickets
  const clave = (await q(`select dd.cod_barras cb from me.ventas_detalle dd join me.ventas v on v.id_venta = dd.id_venta
                            join mos.productos p on p.codigo_barra = dd.cod_barras
                           where v.fecha >= now() - interval '30 days' and p.sku_base = $1
                           group by 1 order by count(*) desc limit 1`, [skus[0]]))[0]?.cb || '';
  // días con colaboraciones de envasado (el lateral que cambia en liquidaciones_pendientes)
  const colab = (await q(`select (fecha at time zone 'America/Lima')::date::text d from wh.envasados
                           where coalesce(btrim(colaborador),'') <> '' group by 1 order by 1 desc limit 3`)).map(r => r.d);
  console.log(`días: hoy ${hoy} ayer ${ayer} h7 ${h7} pico ${pico} · skus: ${skus.join(',')} · clave: ${clave} · días con colaboración: ${colab.join(' ')}`);
  const J = o => JSON.stringify(o);
  const CASOS = {
    'mos.finanzas_dia_sku(jsonb)': [hoy, ayer, h7, pico].flatMap(x => skus.map(s => [J({ fecha: x, skuBase: s }), `${x} ${s}`])),
    'mos.finanzas_dia_sku_tickets(jsonb)': [
      ...[ayer, h7, pico].flatMap(x => skus.slice(0, 2).map(s => [J({ fecha: x, skuBase: s }), `${x} ${s}`])),
      [J({ fecha: pico, skuBase: skus[0], limite: 200 }), `${pico} ${skus[0]} límite 200`],
      ...(clave ? [[J({ fecha: ayer, skuBase: skus[0], clave }), `${ayer} ${skus[0]} clave ${clave}`]] : []),
      [J({ fecha: ayer, skuBase: skus[0], segmentoId: '__base__' }), `${ayer} ${skus[0]} segmento __base__`],
    ],
    'mos.liquidaciones_pendientes(jsonb)': [
      [J({}), 'default (30 días)'],
      [J({ desde: h7, hasta: hoy }), '7 días'], [J({ desde: h30, hasta: hoy }), '30 días'],
      [J({ desde: h60, hasta: hoy }), '60 días'], [J({ desde: h120, hasta: hoy }), '120 días'],
      [J({ hasta: h30 }), 'ventana que termina en h30'], [J({ hasta: h60 }), 'ventana que termina en h60'], [J({ hasta: h90 }), 'ventana que termina en h90'],
      [J({ desde: ayer, hasta: ayer }), 'un solo día (ayer)'],
      ...colab.map(x => [J({ desde: x, hasta: x }), `día con colaboración ${x}`]),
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
  // ── 3. índices de 1067 + 1069a en la tx ──
  for (const s of IDX_SQL) await q(s);
  console.log(`  índices creados en la tx: ${IDX_SQL.length} sentencias (${IDX_SQL.map(s => s.split(/\s+/).slice(0, 7).join(' ')).join(' | ')})`);
  const B = await corrida('IDX');
  // ── 4. 1069b ──
  await q(FWD.replace(/^set local [^\n]*\n/gm, ''));
  await q("set local statement_timeout = '30s'");
  for (const key of KEYS) {
    const now = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(now) !== norm(FWD_DEFS[key])) throw new Error(`tras aplicar 1069b en la tx, ${key} no quedó igual al archivo`);
  }
  const C = await corrida('IDX+1069b');

  // ── 4b. DINERO: equivalencia directa del lateral de colaboraciones de liquidaciones_pendientes sobre TODAS las filas
  //     de mos.liquidaciones_dia (PENDIENTE, PAGADA, VETADA): predicado viejo vs sargable, fila por fila. La función solo
  //     lee PENDIENTE y hoy ningún PENDIENTE tiene colaboraciones, así que esta prueba cubre las que sí existen.
  const EQ = "with base as (\n  select d.id_dia, d.estado,\n    (select array_agg(distinct nm) from (\n        select case when lower(btrim(e.usuario)) = lower(btrim(coalesce(d.nombre,''))) then e.colaborador else e.usuario end as nm\n          from wh.envasados e\n         where (e.fecha at time zone 'America/Lima')::date = (d.fecha at time zone 'America/Lima')::date\n           and coalesce(btrim(e.colaborador),'') <> '' and lower(btrim(e.usuario)) <> lower(btrim(e.colaborador))\n           and (lower(btrim(e.usuario)) = lower(btrim(coalesce(d.nombre,''))) or lower(btrim(e.colaborador)) = lower(btrim(coalesce(d.nombre,''))))\n      ) s where coalesce(btrim(nm),'') <> '') viejo,\n    (select array_agg(distinct nm) from (\n        select case when lower(btrim(e.usuario)) = lower(btrim(coalesce(d.nombre,''))) then e.colaborador else e.usuario end as nm\n          from wh.envasados e\n         where e.fecha >= (((d.fecha at time zone 'America/Lima')::date)::timestamp at time zone 'America/Lima') and e.fecha < ((((d.fecha at time zone 'America/Lima')::date) + 1)::timestamp at time zone 'America/Lima')\n           and coalesce(btrim(e.colaborador),'') <> '' and lower(btrim(e.usuario)) <> lower(btrim(e.colaborador))\n           and (lower(btrim(e.usuario)) = lower(btrim(coalesce(d.nombre,''))) or lower(btrim(e.colaborador)) = lower(btrim(coalesce(d.nombre,''))))\n      ) s where coalesce(btrim(nm),'') <> '') nuevo\n  from mos.liquidaciones_dia d)\nselect estado, count(*) filas, count(*) filter (where viejo is not null) con_colaboradores,\n       count(*) filter (where viejo is distinct from nuevo) distintas\n  from base group by rollup(estado) order by 1";
  const eqR = await q(EQ);
  console.log('\nlateral de colaboraciones, viejo vs sargable (todas las filas): ' + eqR.map(r => `${r.estado ?? 'TOTAL'} ${r.filas} filas / ${r.con_colaboradores} con colaboradores / ${r.distintas} distintas`).join(' · '));
  const eqDif = +(eqR.find(r => r.estado === null) || {}).distintas || 0;

  // ── 5. comparación ──
  let fallos = eqDif;
  const porFn = {};
  console.log('\nfunción · caso | VIVA==IDX | VIVA==IDX+1069b | buffers VIVA -> IDX -> IDX+1069b | ms VIVA -> IDX -> IDX+1069b | detalle');
  for (const id of Object.keys(A)) {
    const a = A[id], b = B[id], cc = C[id];
    const i1 = a.out === b.out, i2 = a.out === cc.out;
    let nota = '';
    if (!i1) { fallos++; nota += 'IDX: ' + dif(a.out, b.out) + ' '; }
    if (!i2) { fallos++; nota += '1069b: ' + dif(a.out, cc.out); }
    if (/^ERROR/.test(a.out)) nota += ` [error: ${a.out.slice(0, 90)}]`;
    else if (/"ok": false/.test(a.out)) nota += ` [ok:false: ${a.out.slice(0, 90)}]`;
    if (a.k.startsWith('mos.liquidaciones_pendientes') && !/^ERROR/.test(a.out)) {
      try { const j = JSON.parse(a.out); const dd = (j.data || []).flatMap(p => p.dias || []);
        nota += ` [${(j.data || []).length} personas, ${dd.length} días, ${dd.filter(x => (x.envasadoColaboradores || []).length).length} con colaboradores]`; } catch {}
    }
    const f = porFn[a.k] ||= { n: 0, ok: 0, bA: 0, bB: 0, bC: 0, mA: 0, mB: 0, mC: 0 };
    f.n++; if (i1 && i2) f.ok++; f.bA += a.buf || 0; f.bB += b.buf || 0; f.bC += cc.buf || 0; f.mA += a.ms || 0; f.mB += b.ms || 0; f.mC += cc.ms || 0;
    console.log(`${id} | ${i1 ? 'SÍ' : 'NO'} | ${i2 ? 'SÍ' : 'NO'} | ${a.buf ?? '-'} -> ${b.buf ?? '-'} -> ${cc.buf ?? '-'} | ${a.ms?.toFixed(0) ?? '-'} -> ${b.ms?.toFixed(0) ?? '-'} -> ${cc.ms?.toFixed(0) ?? '-'} | ${nota} | ${a.out.length} car.`);
  }
  console.log('\nRESUMEN por función | casos | idénticos (las 3 corridas) | buffers VIVA -> IDX -> IDX+1069b | ms VIVA -> IDX -> IDX+1069b');
  for (const [k, f] of Object.entries(porFn))
    console.log(`${k} | ${f.n} | ${f.ok}/${f.n} | ${f.bA} -> ${f.bB} -> ${f.bC} (${f.bA ? Math.round(100 - 100 * f.bC / f.bA) : 0}% menos) | ${f.mA.toFixed(0)} -> ${f.mB.toFixed(0)} -> ${f.mC.toFixed(0)}`);
  console.log(fallos ? `\nRESULTADO: ${fallos} diferencia(s) -> NO aplicar` : '\nRESULTADO: IDÉNTICO byte a byte en todos los casos (VIVA == IDX == IDX+1069b)');
  if (fallos) exitCode = 1;
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  process.exitCode = exitCode;
}
