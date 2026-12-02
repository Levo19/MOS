// 1063 · ENSAYO (QA) · throttle de presencia: versión VIVA vs 1063 dentro de UNA transacción que SIEMPRE termina
// en ROLLBACK. Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1063_ensayo.mjs"   [--force-drift]
// Método:
//   - Persona y equipos SINTÉTICOS creados dentro de la tx (ZZ-ENSAYO-1063 + 4 dispositivos uuid nuevos): no se
//     toma ningún lock sobre filas de personas o equipos reales.
//   - now() es constante dentro de la tx: dos llamadas seguidas ven el MISMO v_now. "Pasado el umbral" se simula
//     retrasando la marca (liquidaciones/accesos) o con equipos creados con marcas de distinta edad (dispositivos
//     tiene trigger de marca monótona, no se puede retrasar con UPDATE).
//   - La misma secuencia de pasos corre con la versión VIVA y con 1063 (SAVEPOINT / ROLLBACK TO): por paso se
//     compara el retorno jsonb y el estado de las filas sintéticas (deben ser IDÉNTICOS) y se cuentan las
//     escrituras con pg_stat_xact_user_tables y el ctid (deben BAJAR solo donde corresponde al throttle).
// lock_timeout 2s · statement_timeout 30s.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const FWD = fs.readFileSync(path.join(DIR, '1063_perf_presencia_throttle.sql'), 'utf8').replace(/\r\n/g, '\n');
const RB = fs.readFileSync(path.join(DIR, '1063_rollback.sql'), 'utf8').replace(/\r\n/g, '\n');
const FORCE_DRIFT = process.argv.includes('--force-drift');
const FUNCS = [['mos.registrar_ingreso_personal', 'jsonb'], ['mos.heartbeat_personal', 'jsonb'], ['mos.estado_bloqueo_usuario', 'jsonb']];
function bloques(sql) {
  const out = {};
  const re = /^-- ─+ ([a-z_]+\.[a-z_]+)\(([a-z, ]+)\)[^\n]*\n([\s\S]*?\$function\$\n?);\n/gm;
  let m;
  while ((m = re.exec(sql))) out[`${m[1]}(${m[2]})`] = m[3].replace(/\n$/, '') + '\n';
  return out;
}
const RB_DEFS = bloques(RB), FWD_DEFS = bloques(FWD);
const norm = s => s.replace(/\r\n/g, '\n').replace(/\n+$/, '');

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1063 ensayo · hora Lima ${lima}`);
const q = async (sql, params) => (await c.query(sql, params)).rows;

const IDP = 'ZZ-ENSAYO-1063';
const NOM = 'ZZ Ensayo 1063';
const D = { d1: crypto.randomUUID(), d2: crypto.randomUUID(), d3: crypto.randomUUID(), d4: crypto.randomUUID(), d5: crypto.randomUUID(), d6: crypto.randomUUID() };
const TABLAS = ['dispositivos', 'liquidaciones_dia', 'accesos_dispositivos'];

async function contadores() {
  const r = await q(`select relname, n_tup_upd::int u, n_tup_ins::int i from pg_stat_xact_user_tables
                      where schemaname = 'mos' and relname = any($1)`, [TABLAS]);
  const o = {}; for (const t of TABLAS) o[t] = { u: 0, i: 0 };
  for (const x of r) o[x.relname] = { u: x.u, i: x.i };
  return o;
}
async function estado(idDia) {
  const liq = (await q(`select ctid::text ctid, to_jsonb(l) j from mos.liquidaciones_dia l where id_dia = $1`, [idDia]))[0] || null;
  const acc = await q(`select ctid::text ctid, to_jsonb(a) j from mos.accesos_dispositivos a where id_dia = $1 order by device_id`, [idDia]);
  const dis = await q(`select ctid::text ctid, to_jsonb(d) j from mos.dispositivos d where id_dispositivo = any($1) order by id_dispositivo`, [Object.values(D)]);
  return { liq, acc, dis };
}
const sinCtid = e => ({ liq: e.liq ? [e.liq.j] : [], acc: e.acc.map(x => x.j), dis: e.dis.map(x => x.j) });
// Compara VIVA vs 1063: TODAS las columnas idénticas, salvo las marcas que el throttle deja de adelantar
// (ultima_conexion, ts_actualizado): en 1063 pueden quedar ATRÁS de la viva, como máximo el umbral de su tabla.
const UMBRAL_S = { liq: 60, acc: 60, dis: 120 };
const MARCAS = new Set(['ultima_conexion', 'ts_actualizado']);
function compararEstado(a, b) {
  const dif = [], atrasos = [];
  for (const t of ['liq', 'acc', 'dis']) {
    if (a[t].length !== b[t].length) { dif.push(`${t}: ${a[t].length} filas != ${b[t].length}`); continue; }
    for (let i = 0; i < a[t].length; i++) {
      const ks = new Set([...Object.keys(a[t][i]), ...Object.keys(b[t][i])]);
      for (const k of ks) {
        const va = a[t][i][k], vb = b[t][i][k];
        if (JSON.stringify(va) === JSON.stringify(vb)) continue;
        if (MARCAS.has(k) && va && vb) {
          const atras = (Date.parse(va) - Date.parse(vb)) / 1000;
          if (atras > 0 && atras <= UMBRAL_S[t]) { atrasos.push(`${t}.${k} -${atras.toFixed(0)}s`); continue; }
        }
        dif.push(`${t}[${i}].${k}: VIVA ${JSON.stringify(va)} != 1063 ${JSON.stringify(vb)}`);
      }
    }
  }
  return { dif, atrasos };
}

let exitCode = 0;
try {
  await c.connect();
  await q('begin');
  await q("set local lock_timeout = '2s'");
  await q("set local statement_timeout = '30s'");

  // ── drift ──
  const drift = [];
  for (const [f, a] of FUNCS) {
    const key = `${f}(${a})`;
    if (!RB_DEFS[key] || !FWD_DEFS[key]) throw new Error(`bloque no encontrado para ${key}`);
    const live = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    if (norm(live) === norm(FWD_DEFS[key])) drift.push(`${key}: YA TIENE 1063 aplicado`);
    else if (norm(live) !== norm(RB_DEFS[key])) drift.push(`${key}: la versión viva difiere de 1063_rollback.sql`);
  }
  if (drift.length) {
    console.log('DRIFT:\n  ' + drift.join('\n  '));
    if (!FORCE_DRIFT) { console.log('Abortado (regenerar con 1063_generar.cjs, o --force-drift).'); exitCode = 2; throw new Error('drift'); }
  } else console.log('drift: OK (vivo == 1063_rollback.sql)');

  // ── datos sintéticos (solo existen dentro de esta tx) ──
  await q(`select set_config('request.jwt.claims', '{"app":"mosExpress"}', true)`);
  const hoyS = (await q(`select to_char((now() at time zone 'America/Lima')::date,'YYYY-MM-DD') d`))[0].d;
  const idDia = (await q(`select mos._liqdia_key($1, $2) k`, [IDP, hoyS]))[0].k;
  await q(`insert into mos.dispositivos (id_dispositivo, nombre_equipo, app, estado, ultima_conexion, ultima_sesion, ultima_zona, ultima_estacion) values
     ($1, 'ZZ ensayo d1', 'mosExpress', 'ACTIVO', now() - interval '10 minutes', null, null, null),
     ($2, 'ZZ ensayo d2', 'mosExpress', 'ACTIVO', now() - interval '3 minutes', $5, 'ZONA-ZZ', null),
     ($3, 'ZZ ensayo d3', 'mosExpress', 'ACTIVO', now() - interval '1 minute', $5, 'ZONA-ZZ', null),
     ($4, 'ZZ ensayo d4', 'mosExpress', 'ACTIVO', null, $5, 'ZONA-ZZ', null),
     ($6, 'ZZ ensayo d5', 'mosExpress', 'ACTIVO', now() - interval '119 seconds', $5, 'ZONA-ZZ', null),
     ($7, 'ZZ ensayo d6', 'mosExpress', 'ACTIVO', now() - interval '121 seconds', $5, 'ZONA-ZZ', null)`, [D.d1, D.d2, D.d3, D.d4, NOM, D.d5, D.d6]);
  console.log(`sintéticos: idDia ${idDia} · d1 marca -10 min · d2 -3 min · d3 -1 min · d4 null · d5 -119 s · d6 -121 s`);

  const base = { idPersonal: IDP, nombre: NOM, rol: 'VENDEDOR', appOrigen: 'mosExpress', zona: 'ZONA-ZZ', deviceId: D.d1, esTemporal: true };
  const rip = x => ['select mos.registrar_ingreso_personal($1)::text j', [JSON.stringify({ ...base, ...x })]];
  const hb = () => ['select mos.heartbeat_personal($1)::text j', [JSON.stringify({ idPersonal: IDP })]];
  const ebu = (dev, zona) => ['select mos.estado_bloqueo_usuario($1)::text j', [JSON.stringify({ nombre: NOM, idPersonal: IDP, appOrigen: 'mosExpress', deviceId: dev, idZona: zona })]];
  const atras = (seg) => [`update mos.liquidaciones_dia set ultima_conexion = now() - ($2 || ' seconds')::interval where id_dia = $1`, [idDia, String(seg)], `update mos.accesos_dispositivos set ultima_conexion = now() - ($2 || ' seconds')::interval where id_dia = $1`];
  // [etiqueta, llamada, preparación opcional (no se cuenta), esperado con 1063 {disp, liq, acc} updates]
  const PASOS = [
    ['1 login (crea fila; d1 -10 min)',                 rip({ esLogin: '1', sesionVigente: '1' }), null],
    ['2 pulso inmediato (marcas frescas)',              rip({ esLogin: '', sesionVigente: '1' }), null],
    ['3 pulso con marcas liq/acc de -90 s',             rip({ esLogin: '', sesionVigente: '1' }), 90],
    ['4 pulso inmediato otra vez',                      rip({ esLogin: '', sesionVigente: '1' }), null],
    ['5 pulso con cambio de zona (equipo atado)',       rip({ esLogin: '', sesionVigente: '1', zona: 'ZONA-YY' }), null],
    ['6 heartbeat_personal inmediato',                  hb(), null],
    ['7 heartbeat_personal con marca de -90 s',         hb(), 90],
    ['8 pulso tras sesión CERRADA (debe ordenar cerrar)', rip({ esLogin: '', sesionVigente: '1', zona: 'ZONA-YY' }), 'cerrar'],
    ['9 login que reabre la sesión CERRADA',            rip({ esLogin: '1', sesionVigente: '1', zona: 'ZONA-YY' }), null],
    ['10 estado_bloqueo d2 (marca -3 min)',             ebu(D.d2, 'ZONA-ZZ'), null],
    ['11 estado_bloqueo d3 (marca -1 min, sin cambios)', ebu(D.d3, 'ZONA-ZZ'), null],
    ['12 estado_bloqueo d3 con otra zona',              ebu(D.d3, 'ZONA-YY'), null],
    ['13 estado_bloqueo d4 (marca null)',               ebu(D.d4, 'ZONA-ZZ'), null],
    ['14 registrar_ingreso legacy (sin esLogin/sesionVigente)', rip({}), null],
    ['15 estado_bloqueo poll a los 119 s (d5, sin cambios) -> debe escribir', ebu(D.d5, 'ZONA-ZZ'), null],
    ['16 estado_bloqueo poll a los 121 s (d6, sin cambios) -> debe escribir', ebu(D.d6, 'ZONA-ZZ'), null],
  ];

  async function corrida() {
    const out = [];
    for (const [etq, [sql, params], prep] of PASOS) {
      if (typeof prep === 'number') { const [a, p, b] = atras(prep); await q(a, p); await q(b, [idDia, String(prep)]); }
      if (prep === 'cerrar') await q(`update mos.liquidaciones_dia set estado_sesion = 'CERRADA', hora_salida = now() where id_dia = $1`, [idDia]);
      const e0 = await estado(idDia), c0 = await contadores();
      const ret = (await q(sql, params))[0].j;
      const e1 = await estado(idDia), c1 = await contadores();
      const w = {}; for (const t of TABLAS) w[t] = (c1[t].u - c0[t].u) + (c1[t].i - c0[t].i);
      out.push({ etq, ret, est: sinCtid(e1), w, ctidLiq: (e0.liq && e0.liq.ctid) !== (e1.liq && e1.liq.ctid) });
    }
    return out;
  }

  await q('savepoint s_ensayo');
  const A = await corrida();
  await q('rollback to savepoint s_ensayo');
  await q(FWD.replace(/^set local [^\n]*\n/gm, ''));
  await q("set local statement_timeout = '30s'");
  const B = await corrida();

  let fallos = 0;
  console.log('\npaso | retorno idéntico | filas idénticas (salvo marca atrasada dentro del umbral) | escrituras VIVA disp/liq/acc -> 1063 | ctid liq cambió VIVA->1063');
  for (let i = 0; i < A.length; i++) {
    const a = A[i], b = B[i];
    const r = a.ret === b.ret;
    const { dif, atrasos } = compararEstado(a.est, b.est);
    if (!r || dif.length) fallos++;
    const fw = w => `${w.dispositivos}/${w.liquidaciones_dia}/${w.accesos_dispositivos}`;
    console.log(`${a.etq} | ${r ? 'SÍ' : 'NO'} | ${dif.length ? 'NO' : 'SÍ'}${atrasos.length ? ' (' + atrasos.join(', ') + ')' : ''} | ${fw(a.w)} -> ${fw(b.w)} | ${a.ctidLiq ? 'sí' : 'no'} -> ${b.ctidLiq ? 'sí' : 'no'}`);
    if (!r) console.log(`    retorno VIVA ${a.ret}\n    retorno 1063 ${b.ret}`);
    for (const d of dif.slice(0, 8)) console.log('    ' + d);
  }
  const tot = X => X.reduce((s, p) => s + p.w.dispositivos + p.w.liquidaciones_dia + p.w.accesos_dispositivos, 0);
  console.log(`\nescrituras totales en ${A.length} pasos: VIVA ${tot(A)} -> 1063 ${tot(B)}`);
  console.log(fallos ? `\nRESULTADO: ${fallos} paso(s) con diferencia de retorno o de estado -> NO aplicar` : '\nRESULTADO: retorno y estado IDÉNTICOS en todos los pasos; solo cambian las escrituras');
  if (fallos) exitCode = 1;
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  process.exitCode = exitCode;
}
