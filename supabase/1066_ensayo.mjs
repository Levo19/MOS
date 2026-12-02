// 1066 · ENSAYO (QA) · telemetría de almacenamiento. Todo corre dentro de UNA transacción que SIEMPRE termina en
// ROLLBACK. Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1066_ensayo.mjs"
// Método:
//   - Aplica 1066 dentro de la tx (tablas/RPC/cron nuevos: no hay locks sobre objetos vivos salvo cron.job).
//   - Simula el JWT con set_config('request.jwt.claims') local a la tx: claim vacío / app desconocida (rechazo),
//     ME / WH / MOS (aceptado, app tomada del claim), payload basura (PAYLOAD_INVALIDO), throttle del histórico.
//   - Equipos SINTÉTICOS zz-ensayo-1066-* (no existen en mos.dispositivos): se comprueba el semáforo de cada caso.
//   - storage_equipos con claim MOS + un MASTER real (solo lectura) y con un usuario inexistente (rechazo).
//   - Purga: filas retrasadas 31 días salen; las de hoy quedan.
//   - Al final aplica 1066_rollback.sql dentro de la misma tx y verifica que no queda nada.
// lock_timeout 2s · statement_timeout 30s.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const FWD = fs.readFileSync(path.join(DIR, '1066_storage_telemetria.sql'), 'utf8');
const RB = fs.readFileSync(path.join(DIR, '1066_rollback.sql'), 'utf8');
const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1066 ensayo · hora Lima ${lima}`);
const q = async (sql, params) => (await c.query(sql, params)).rows;
let fallos = 0;
const ok = (cond, msg, extra) => { console.log((cond ? '  OK   ' : '  FALLA ') + msg + (extra !== undefined ? ' · ' + JSON.stringify(extra) : '')); if (!cond) fallos++; };
const claim = async (app) => q(`select set_config('request.jwt.claims', $1, true)`, [app === null ? '' : JSON.stringify({ app })]);
const rep = async (p) => (await q(`select mos.reportar_storage($1::jsonb) r`, [JSON.stringify(p)]))[0].r;
const MB = 1024 * 1024;
const base = (dev, extra) => Object.assign({ deviceId: dev, version: '9.9.9', usage: 123456, quota: 600000000, lsTotal: 1000,
  lsPorApp: { ME: 600, WH: 200, MOS: 100, COMP: 50, OTRAS: 50 }, top: [{ k: 'mosexpress_db', c: 500, a: 'ME' }],
  colas: { pending_sales: 0, cola_cobros: 0, wh_queue: 0, mas_antigua: null }, persist: true, evento: 'diario' }, extra || {});

try {
  await c.connect();
  await q(`begin`);
  await q(`set local lock_timeout = '2s'`);
  await q(`set local statement_timeout = '30s'`);
  await c.query(FWD);
  console.log('1066 aplicado dentro de la tx');

  // ── autorización de reportar_storage ──
  await claim(null);
  ok((await rep(base('zz-ensayo-1066-a'))).error === 'APP_NO_AUTORIZADA', 'claim vacío rechazado');
  await claim('otraApp');
  ok((await rep(base('zz-ensayo-1066-a'))).error === 'APP_NO_AUTORIZADA', 'claim desconocido rechazado');
  await claim('mosExpress');
  ok((await rep(base(''))).error === 'DEVICE_REQUERIDO', 'deviceId vacío rechazado');
  ok((await rep(base('zz-ensayo-1066-a', { usage: 'abc' }))).error === 'PAYLOAD_INVALIDO', 'usage no numérico → PAYLOAD_INVALIDO');
  ok((await rep(base('zz-ensayo-1066-a', { colas: { pending_sales: 1, mas_antigua: 'no-fecha' } }))).error === 'PAYLOAD_INVALIDO', 'mas_antigua inválida → PAYLOAD_INVALIDO');

  // ── casos de semáforo ──
  const r1 = await rep(base('zz-ensayo-1066-a', { app: 'WH' }));   // app del payload se IGNORA: manda el claim
  ok(r1.ok && r1.app === 'ME' && r1.hist === true, 'ME verde aceptado (app desde claim, 1ª fila de histórico)', r1);
  const r1b = await rep(base('zz-ensayo-1066-a', { lsTotal: 1500 }));
  ok(r1b.ok && r1b.hist === false, 'segundo diario < 10 min: pisa el último, sin histórico nuevo', r1b);
  await claim('warehouseMos');
  ok((await rep(base('zz-ensayo-1066-b', { lsTotal: Math.round(3.5 * MB) }))).app === 'WH', 'WH amarillo (> 3 MB)');
  ok((await rep(base('zz-ensayo-1066-c', { lsTotal: Math.round(4.5 * MB) }))).ok, 'WH rojo (> 4 MB)');
  const vieja = new Date(Date.now() - 3 * 3600e3).toISOString();
  ok((await rep(base('zz-ensayo-1066-d', { colas: { wh_queue: 2, mas_antigua: vieja } }))).ok, 'WH rojo (cola > 2 h)');
  ok((await rep(base('zz-ensayo-1066-e', { colas: { wh_queue: 1, mas_antigua: new Date().toISOString() } }))).ok, 'WH amarillo (cola reciente)');
  await claim('MOS');
  ok((await rep(base('zz-ensayo-1066-f', { evento: 'cuota' }))).ok, 'MOS rojo (evento cuota)');
  ok((await rep(base('zz-ensayo-1066-f', { evento: 'diario' }))).ok, 'MOS diario posterior conserva ultimo_cuota_ts');
  // top: solo 5, textos acotados; basura en lsPorApp se descarta
  const topLargo = Array.from({ length: 9 }, (_, i) => ({ k: 'x'.repeat(200) + i, c: i, a: 'OTRAS' }));
  ok((await rep(base('zz-ensayo-1066-g', { top: topLargo, lsPorApp: { ME: 'mucho', WH: 10 } }))).ok, 'top largo aceptado');
  const g = (await q(`select top_claves, ls_chars_por_app from mos.dispositivo_storage where device_id = 'zz-ensayo-1066-g'`))[0];
  ok(g.top_claves.length === 5 && g.top_claves[0].k.length === 80, 'top recortado a 5 y claves a 80 chars');
  ok(JSON.stringify(g.ls_chars_por_app) === '{"WH":10}', 'lsPorApp no numérico descartado', g.ls_chars_por_app);
  const f = (await q(`select evento, ultimo_cuota_ts is not null t from mos.dispositivo_storage where device_id = 'zz-ensayo-1066-f'`))[0];
  ok(f.evento === 'diario' && f.t === true, 'ultimo_cuota_ts sobrevive al diario');
  const nh = (await q(`select count(*)::int n from mos.dispositivo_storage_hist where device_id = 'zz-ensayo-1066-f'`))[0].n;
  ok(nh === 2, 'histórico: cuota y diario son filas distintas', nh);

  // ── panel ──
  const master = (await q(`select nombre from mos.personal where upper(rol) = 'MASTER' and coalesce(estado, true) limit 1`))[0];
  await claim('mosExpress');
  ok((await q(`select mos.storage_equipos($1::jsonb) r`, [JSON.stringify({ usuario: master && master.nombre })]))[0].r.error === 'NO_AUTORIZADO', 'panel con claim ME rechazado');
  await claim('MOS');
  ok((await q(`select mos.storage_equipos($1::jsonb) r`, [JSON.stringify({ usuario: 'zz nadie 1066' })]))[0].r.error === 'ROL_NO_AUTORIZADO', 'panel con usuario no admin rechazado');
  if (!master) { console.log('  (sin MASTER activo en mos.personal: no se prueba el panel autorizado)'); fallos++; }
  else {
    const t0 = Date.now();
    const pr = (await q(`select mos.storage_equipos($1::jsonb) r`, [JSON.stringify({ usuario: master.nombre })]))[0].r;
    console.log(`  panel en ${Date.now() - t0} ms · ${pr.data.length} filas`);
    const sem = Object.fromEntries(pr.data.filter(x => x.deviceId.startsWith('zz-ensayo-1066-')).map(x => [x.deviceId.slice(-1), x.semaforo + ':' + x.motivos.join('|')]));
    const esperado = { a: 'verde:', b: 'amarillo:LS_MAYOR_3MB', c: 'rojo:LS_MAYOR_4MB', d: 'rojo:COLA_MAS_2H', e: 'amarillo:COLA_PENDIENTE', f: 'rojo:CUOTA_24H', g: 'verde:' };
    for (const k of Object.keys(esperado)) ok(sem[k] === esperado[k], `semáforo ${k} = ${esperado[k]}`, sem[k]);
    ok(pr.data[0].semaforo === 'rojo', 'orden: rojos primero');
  }

  // ── purga ──
  await q(`update mos.dispositivo_storage set ts = now() - interval '31 days' where device_id = 'zz-ensayo-1066-a'`);
  await q(`update mos.dispositivo_storage_hist set ts = now() - interval '31 days' where device_id = 'zz-ensayo-1066-a'`);
  await q(`select mos.cron_storage_purga()`);
  const quedan = await q(`select (select count(*)::int from mos.dispositivo_storage where device_id = 'zz-ensayo-1066-a') m,
                                 (select count(*)::int from mos.dispositivo_storage_hist where device_id = 'zz-ensayo-1066-a') h,
                                 (select count(*)::int from mos.dispositivo_storage where device_id like 'zz-ensayo-1066-%') resto`);
  ok(quedan[0].m === 0 && quedan[0].h === 0 && quedan[0].resto === 6, 'purga: > 30 días fuera, el resto queda', quedan[0]);
  const job = await q(`select schedule from cron.job where jobname = 'mos-storage-purga'`);
  ok(job.length === 1 && job[0].schedule === '47 8 * * *', 'job cron mos-storage-purga programado', job);
  const rls = await q(`select relname, relrowsecurity from pg_class where oid in ('mos.dispositivo_storage'::regclass, 'mos.dispositivo_storage_hist'::regclass)`);
  ok(rls.every(x => x.relrowsecurity), 'RLS activado en ambas tablas');
  const gr = await q(`select count(*)::int n from information_schema.role_table_grants where table_schema = 'mos' and table_name like 'dispositivo_storage%' and grantee in ('anon','authenticated')`);
  ok(gr[0].n === 0, 'sin grants de tabla para anon/authenticated');

  // ── rollback dentro de la tx ──
  await c.query(RB);
  const resto = await q(`select to_regclass('mos.dispositivo_storage') t, to_regclass('mos.dispositivo_storage_hist') h,
                                (select count(*)::int from cron.job where jobname = 'mos-storage-purga') j,
                                (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'mos'
                                   and p.proname in ('reportar_storage','storage_equipos','cron_storage_purga')) f`);
  ok(!resto[0].t && !resto[0].h && resto[0].j === 0 && resto[0].f === 0, '1066_rollback.sql deja todo limpio', resto[0]);
} catch (e) {
  fallos++;
  console.log('ERROR', e.message);
} finally {
  try { await q(`rollback`); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (_) {}
  await c.end().catch(() => {});
  console.log(fallos ? `RESULTADO: ${fallos} falla(s)` : 'RESULTADO: todo OK');
  process.exitCode = fallos ? 1 : 0;
}
