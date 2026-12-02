// 1062 · ENSAYO (QA) · recompute de liquidaciones: versión VIVA vs 1062, dentro de UNA transacción que SIEMPRE
// termina en ROLLBACK (nunca commit). Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1062_ensayo.mjs"
//   opciones: --force-drift   (ensaya aunque la versión viva ya no coincida con 1062_rollback.sql)
//             --sin-insert    (omite la venta simulada en me.ventas)
// Método (cadena viva de hoy):
//   0) drift: lo vivo debe ser idéntico a 1062_rollback.sql.
//   1) casos reales: hoy, ayer, hace 14 días, el día de la última venta cobrada por 'Abono deuda' y el último día
//      con ventas CREDITO/POR_COBRAR/PLANILLA; todas las zonas con filas o ventas ese día (incluida la zona '').
//   2) foto0 de mos.liquidaciones_dia de esos días. SAVEPOINT.
//   3) VIVA: helpers (_venta_cobrada_zona / _venta_cobrada_persona_dia) por zona y por fila, recomputar_zona_dia por
//      zona-día, recomputar_dia por CADA fila (todos los roles: ejercita envasado/auditorías WH), foto A; buffers;
//      venta simulada (clon de una venta real con id ZZ-ENSAYO) => el trigger tg_recompute_venta corre de verdad;
//      foto A' de la zona-día de la venta. ROLLBACK TO SAVEPOINT (vuelve a foto0, se verifica).
//   4) se aplica 1062 en la MISMA transacción y se repite 3) => B y B'.
//   5) compara A vs B y A' vs B' fila por fila y columna por columna (incluye ts_actualizado: now() es fijo en la tx).
// lock_timeout 2s · statement_timeout 30s. Correr fuera del horario de venta (inserta y bloquea me.ops_meta 'ventas'
// unos ms hasta el rollback).
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const FWD = fs.readFileSync(path.join(DIR, '1062_perf_recompute_sargable.sql'), 'utf8').replace(/\r\n/g, '\n');
const RB = fs.readFileSync(path.join(DIR, '1062_rollback.sql'), 'utf8').replace(/\r\n/g, '\n');
const ARGS = process.argv.slice(2);
const FORCE_DRIFT = ARGS.includes('--force-drift');
const SIN_INSERT = ARGS.includes('--sin-insert');

const FUNCS = [
  ['mos.recomputar_zona_dia', 'jsonb'], ['mos.recomputar_dia', 'jsonb'],
  ['mos._venta_cobrada_persona_dia', 'text, text, text, date'], ['mos._venta_cobrada_zona', 'text, date'],
];
function bloques(sql) {
  const out = {};
  const re = /^-- ─+ ([a-z_]+\.[a-z_]+)\(([a-z, ]+)\)[^\n]*\n([\s\S]*?\$function\$\n?);\n/gm;
  let m;
  while ((m = re.exec(sql))) out[`${m[1]}(${m[2]})`] = m[3].replace(/\n$/, '') + '\n';
  return out;
}
const RB_DEFS = bloques(RB);
const FWD_DEFS = bloques(FWD);
const norm = s => s.replace(/\r\n/g, '\n').replace(/\n+$/, '');

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1062 ensayo · hora Lima ${lima}`);
const q = async (sql, params) => (await c.query(sql, params)).rows;
async function explain(sql, params) {
  const r = await q(`explain (analyze, buffers, format json) ${sql}`, params);
  const e = r[0]['QUERY PLAN'][0];
  return { buf: (e.Plan['Shared Hit Blocks'] || 0) + (e.Plan['Shared Read Blocks'] || 0), ms: +e['Execution Time'].toFixed(1) };
}
const fmt = m => `${m.buf} buf / ${m.ms} ms`;

// Columnas de ASISTENCIA que el recompute NUNCA escribe: un pulso real (heartbeat/registrar_ingreso) que commitea
// durante el ensayo las cambia (READ COMMITTED). Se informan aparte; no son diferencia de dinero. ts_actualizado
// sí lo escribe el recompute (= now() de la tx, igual en ambas corridas); solo puede moverlo un pulso concurrente
// en filas que el recompute salta (PAGADA/VETADA/rol bloqueado).
const PRES = new Set(['ultima_conexion', 'minutos_activos', 'estado_sesion', 'hora_salida', 'presente', 'reconexiones', 'ts_actualizado']);
const concurrentes = [];
function diffFilas(A, B, tolerarPres = true) {
  const out = [];
  const ids = new Set([...Object.keys(A), ...Object.keys(B)]);
  for (const id of ids) {
    if (!A[id] || !B[id]) { out.push(`${id}: fila presente solo en ${A[id] ? 'VIVA' : '1062'}`); continue; }
    const cols = new Set([...Object.keys(A[id]), ...Object.keys(B[id])]);
    for (const k of cols) {
      if (JSON.stringify(A[id][k]) === JSON.stringify(B[id][k])) continue;
      if (tolerarPres && PRES.has(k)) { concurrentes.push(`${id}.${k}`); continue; }
      out.push(`${id}.${k}: ${JSON.stringify(A[id][k])} != ${JSON.stringify(B[id][k])}`);
    }
  }
  return out;
}

let exitCode = 0;
try {
  await c.connect();
  await q('begin');
  await q("set local lock_timeout = '2s'");
  await q("set local statement_timeout = '30s'");

  // ── 0. drift ──
  const drift = [];
  for (const [f, a] of FUNCS) {
    const key = `${f}(${a})`;
    if (!RB_DEFS[key] || !FWD_DEFS[key]) throw new Error(`bloque no encontrado en 1062/rollback para ${key}`);
    const live = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(live) === norm(FWD_DEFS[key])) drift.push(`${key}: YA TIENE 1062 aplicado`);
    else if (norm(live) !== norm(RB_DEFS[key])) drift.push(`${key}: la versión viva difiere de 1062_rollback.sql`);
  }
  if (drift.length) {
    console.log('DRIFT:\n  ' + drift.join('\n  '));
    if (!FORCE_DRIFT) { console.log('Abortado (regenerar con 1062_generar.cjs, o --force-drift).'); exitCode = 2; throw new Error('drift'); }
  } else console.log('drift: OK (vivo == 1062_rollback.sql)');
  const directo = (await q(`select coalesce((select valor from mos.config where clave='MOS_ACCESOS_DIRECTO' limit 1),'0') v`))[0].v;
  console.log(`MOS_ACCESOS_DIRECTO = ${directo}${directo !== '1' ? '  (OFF: el recompute no corre; el ensayo no prueba nada)' : ''}`);

  // ── 1. casos reales ──
  const hoy = (await q(`select (now() at time zone 'America/Lima')::date::text d`))[0].d;
  const etiquetas = {};
  const addDia = (d, et) => { if (d) etiquetas[d] = etiquetas[d] ? etiquetas[d] + ' + ' + et : et; };
  addDia(hoy, 'hoy');
  addDia((await q(`select ($1::date - 1)::text d`, [hoy]))[0].d, 'ayer');
  addDia((await q(`select ($1::date - 14)::text d`, [hoy]))[0].d, 'hace 14 días');
  addDia((await q(`
    select (v.fecha at time zone 'America/Lima')::date::text d
      from me.movimientos_extra m
      join me.ventas v on v.id_venta = nullif(btrim(substring(m.obs from 'ticket ([^ ]+)')),'')
     where m.concepto = 'Abono deuda' order by m.ts desc nulls last limit 1`))[0]?.d, 'venta cobrada por Abono deuda');
  addDia((await q(`
    select (fecha at time zone 'America/Lima')::date::text d from me.ventas
     where forma_pago ~* '^(credito|por_cobrar|planilla)' order by fecha desc limit 1`))[0]?.d, 'crédito/por cobrar/planilla');
  const dias = Object.keys(etiquetas).sort();
  const zonaDias = await q(`
    select d::text dia, z zona from (
      select (fecha at time zone 'America/Lima')::date d, coalesce(zona,'') z from mos.liquidaciones_dia
       where (fecha at time zone 'America/Lima')::date = any($1::date[])
      union
      select (fecha at time zone 'America/Lima')::date, coalesce(zona_id,'') from me.ventas
       where (fecha at time zone 'America/Lima')::date = any($1::date[])) s
     order by 1, 2`, [dias]);
  console.log('días: ' + dias.map(d => `${d} (${etiquetas[d]})`).join(' · '));
  console.log('zona-días: ' + zonaDias.map(r => `${r.dia}/${r.zona || "''"}`).join(' '));

  const foto = async () => {
    const rows = await q(`select id_dia, to_jsonb(l) j from mos.liquidaciones_dia l
                           where (fecha at time zone 'America/Lima')::date = any($1::date[]) order by id_dia`, [dias]);
    const o = {}; for (const r of rows) o[r.id_dia] = r.j; return o;
  };
  const filas = await q(`
    select l.id_dia, l.id_personal, upper(coalesce(l.rol,'')) rol, coalesce(l.zona,'') zona, coalesce(l.estado,'') estado,
           (l.fecha at time zone 'America/Lima')::date::text dia,
           coalesce((select btrim(p.nombre||' '||coalesce(p.apellido,'')) from mos.personal p where p.id_personal = l.id_personal limit 1), l.nombre) nomfull
      from mos.liquidaciones_dia l where (l.fecha at time zone 'America/Lima')::date = any($1::date[]) order by l.id_dia`, [dias]);
  console.log(`filas de liquidaciones_dia en los días: ${filas.length} (` +
    Object.entries(filas.reduce((a, f) => (a[f.rol + '/' + (f.estado || '-')] = (a[f.rol + '/' + (f.estado || '-')] || 0) + 1, a), {})).map(([k, v]) => `${k}:${v}`).join(' ') + ')');

  // venta a clonar: la más reciente cobrada de hoy con zona (si no hay, la más reciente cobrada con zona)
  const src = (await q(`
    select id_venta, coalesce(zona_id,'') zona, (fecha at time zone 'America/Lima')::date::text dia, total from me.ventas
     where forma_pago ~* '^(efectivo|virtual|mixto)' and coalesce(zona_id,'') <> ''
     order by ((fecha at time zone 'America/Lima')::date = $1::date) desc, fecha desc limit 1`, [hoy]))[0];
  const idClon = 'ZZ-ENSAYO-1062-' + Date.now();
  if (!SIN_INSERT) {
    if (!dias.includes(src.dia)) dias.push(src.dia);
    console.log(`venta simulada: clon de ${src.id_venta} (${src.dia}/${src.zona}, S/ ${src.total}) como ${idClon}`);
    await q(`create function pg_temp.zz_ensayo_ins(p_src text, p_new text) returns int language plpgsql as $f$
      begin
        insert into me.ventas
        select (jsonb_populate_record(null::me.ventas,
                  to_jsonb(v) || jsonb_build_object('id_venta', p_new, 'ref_local', null))).*
          from me.ventas v where v.id_venta = p_src;
        return 1;
      end $f$`);
  }

  const foto0 = await foto();
  await q('savepoint s_ensayo');

  async function corrida(etq) {
    const R = { helpers: {}, res: {}, buf: {} };
    for (const zd of zonaDias)
      R.helpers[`vzona ${zd.dia}/${zd.zona}`] = (await q(`select mos._venta_cobrada_zona($1, $2::date)::text v`, [zd.zona, zd.dia]))[0].v;
    for (const f of filas)
      R.helpers[`vcob ${f.id_dia}`] = (await q(`select mos._venta_cobrada_persona_dia($1, $2, $3, $4::date)::text v`, [f.id_dia, f.nomfull, f.zona, f.dia]))[0].v;
    for (const zd of zonaDias)
      R.res[`zona_dia ${zd.dia}/${zd.zona}`] = (await q(`select mos.recomputar_zona_dia($1)::text j`, [JSON.stringify({ zona: zd.zona, fecha: zd.dia })]))[0].j;
    for (const f of filas)
      R.res[`dia ${f.id_dia}`] = (await q(`select mos.recomputar_dia($1)::text j`, [JSON.stringify({ idPersonal: f.id_personal, fecha: f.dia })]))[0].j;
    R.filas = await foto();
    // costos (se miden DESPUÉS de la foto; repetir el recompute es idempotente dentro de la tx)
    for (const zd of zonaDias)
      R.buf[`recomputar_zona_dia ${zd.dia}/${zd.zona || "''"}`] = await explain(`select mos.recomputar_zona_dia($1)`, [JSON.stringify({ zona: zd.zona, fecha: zd.dia })]);
    const zd0 = zonaDias.find(z => z.dia === hoy && z.zona !== '') || zonaDias.find(z => z.zona !== '');
    if (zd0) {
      R.buf[`_venta_cobrada_zona ${zd0.dia}/${zd0.zona}`] = await explain(`select mos._venta_cobrada_zona($1, $2::date)`, [zd0.zona, zd0.dia]);
      const f0 = filas.find(f => f.dia === zd0.dia && f.zona === zd0.zona);
      if (f0) R.buf[`_venta_cobrada_persona_dia ${f0.id_dia}`] = await explain(`select mos._venta_cobrada_persona_dia($1, $2, $3, $4::date)`, [f0.id_dia, f0.nomfull, f0.zona, f0.dia]);
    }
    const env = filas.find(f => ['ENVASADOR', 'ALMACENERO'].includes(f.rol) && !['PAGADA', 'VETADA'].includes(f.estado.toUpperCase()));
    if (env) R.buf[`recomputar_dia ${env.rol} ${env.id_dia}`] = await explain(`select mos.recomputar_dia($1)`, [JSON.stringify({ idPersonal: env.id_personal, fecha: env.dia })]);
    if (!SIN_INSERT) {
      // venta simulada: corre TODO el trigger de verdad (tg_recompute_venta -> recomputar_zona_dia -> recomputar_dia x N)
      await q('savepoint s_ins');
      R.buf['INSERT me.ventas (con triggers)'] = await explain(`select pg_temp.zz_ensayo_ins($1, $2)`, [src.id_venta, idClon]);
      R.filasIns = await foto();
      await q('rollback to savepoint s_ins');
    }
    console.log(`  corrida ${etq}: ${Object.keys(R.res).length} llamadas de recompute, ${Object.keys(R.filas).length} filas`);
    return R;
  }

  // ── 3. VIVA ──
  const A = await corrida('VIVA');
  await q('rollback to savepoint s_ensayo');
  const dRest = diffFilas(foto0, await foto());
  if (dRest.length) throw new Error('rollback to savepoint no restauró foto0: ' + dRest.slice(0, 3).join(' | '));

  // ── 4. aplicar 1062 en la misma tx ──
  await q(FWD.replace(/^set local [^\n]*\n/gm, ''));
  await q("set local statement_timeout = '30s'");
  const B = await corrida('1062');

  // ── 5. comparación ──
  let fallos = 0;
  const cmpObj = (nombre, a, b) => {
    const ks = new Set([...Object.keys(a), ...Object.keys(b)]);
    let n = 0, d = [];
    for (const k of ks) { n++; if (a[k] !== b[k]) d.push(`${k}: ${a[k]} != ${b[k]}`); }
    console.log(`${nombre} | ${n} casos | idéntico: ${d.length ? 'NO' : 'SÍ'}${d.length ? '\n    ' + d.slice(0, 10).join('\n    ') : ''}`);
    fallos += d.length;
  };
  console.log('\nresultado | casos | idéntico');
  cmpObj('helpers (_venta_cobrada_zona por zona-día, _venta_cobrada_persona_dia por fila)', A.helpers, B.helpers);
  cmpObj('retorno jsonb de recomputar_zona_dia / recomputar_dia', A.res, B.res);
  const dF = diffFilas(A.filas, B.filas);
  const ncol = Object.values(A.filas)[0] ? Object.keys(Object.values(A.filas)[0]).length : 0;
  console.log(`filas liquidaciones_dia tras recompute (${Object.keys(A.filas).length} filas x ${ncol} columnas) | idéntico: ${dF.length ? 'NO\n    ' + dF.slice(0, 10).join('\n    ') : 'SÍ'}`);
  fallos += dF.length;
  if (!SIN_INSERT) {
    const dI = diffFilas(A.filasIns, B.filasIns);
    const tocadas = diffFilas(A.filas, A.filasIns, false).length;
    console.log(`filas tras venta simulada (trigger real; ${tocadas} celdas cambiaron por la venta en VIVA) | idéntico: ${dI.length ? 'NO\n    ' + dI.slice(0, 10).join('\n    ') : 'SÍ'}`);
    fallos += dI.length;
  }
  const cambiosVsFoto0 = diffFilas(foto0, A.filas, false).filter(s => !PRES.has((s.match(/\.([a-z_]+): /) || [])[1]));
  console.log(`(informativo) celdas que el recompute VIVO cambia respecto de lo guardado (excluye ts_actualizado): ${cambiosVsFoto0.length}` +
    (cambiosVsFoto0.length ? '\n    ' + cambiosVsFoto0.slice(0, 8).join('\n    ') : ''));

  const conc = [...new Set(concurrentes)];
  console.log(`(informativo) celdas de ASISTENCIA movidas por pulsos reales concurrentes (el recompute no las escribe; toleradas): ${conc.length}${conc.length ? ' -> ' + conc.slice(0, 8).join(', ') : ''}`);
  console.log('\ncosto | VIVA | 1062');
  for (const k of Object.keys(A.buf)) console.log(`${k} | ${fmt(A.buf[k])} | ${B.buf[k] ? fmt(B.buf[k]) : '-'}`);
  console.log(fallos ? `\nRESULTADO: ${fallos} diferencia(s) -> NO aplicar` : '\nRESULTADO: IDÉNTICO en todos los casos');
  if (fallos) exitCode = 1;
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  process.exitCode = exitCode;
}
