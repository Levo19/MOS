// 1067 · ENSAYO (QA) · índices. UNA transacción que SIEMPRE termina en ROLLBACK (nunca commit). Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1067_ensayo.mjs"
// En la tx se ejecutan las sentencias de 1067 SIN "concurrently" (dentro de una tx no se puede; el efecto en el
// catálogo y en los planes es el mismo). Toma locks de tabla mientras dure la tx (< 2 s): correr fuera de venta.
//   1) drift: las 3 definiciones a borrar siguen siendo las de 1067_rollback.sql y el índice nuevo no existe.
//   2) EXPLAIN (ANALYZE, BUFFERS) de cada lector antes y después: get_flags (rev), presencia_por_zona/enviar_mensaje,
//      purgante_estado, cuota de pendientes, y la consulta de envasado de recomputar_dia.
//   3) se aplica 1067_rollback.sql y se verifica que pg_indexes quede IDÉNTICO al de antes.
// lock_timeout 2s · statement_timeout 30s.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');
const DIR = path.dirname(fileURLToPath(import.meta.url));
const sent = f => fs.readFileSync(path.join(DIR, f), 'utf8').replace(/\r\n/g, '\n').split('\n')
  .filter(l => /^(create|drop) index/.test(l)).map(l => l.replace(/ concurrently/, ''));
const FWD = sent('1067_indices_hot.sql'), RB = sent('1067_rollback.sql');
const ORIG = fs.readFileSync(path.join(DIR, '1067_rollback.sql'), 'utf8').replace(/\r\n/g, '\n')
  .split('\n').filter(l => /^--   CREATE INDEX /.test(l)).map(l => l.slice(5));

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const q = async s => (await c.query(s)).rows;
const SNAP = `select indexname, indexdef from pg_indexes where (schemaname, tablename) in (('mos','dispositivos'),('me','presencia'),('wh','envasados')) order by 1`;
const LECT = [
  ['get_flags · rev', `select id_dispositivo from mos.dispositivos where estado in ('INACTIVO','SUSPENDIDO') and ultima_conexion > now() - interval '30 days' order by ultima_conexion desc limit 500`],
  ['purgante_estado · viv', `select d.id_dispositivo from mos.dispositivos d where d.app in ('MOS','mosExpress','mosGo') and d.estado = 'ACTIVO' and d.ultima_conexion > now() - interval '7 days'`],
  ['registrar_dispositivo · cuota', `select count(*) from mos.dispositivos where estado='PENDIENTE_APROBACION' and coalesce(pendiente_desde, ultima_conexion) > now() - interval '1 hour'`],
  ['presencia_por_zona · exists', `select 1 from me.presencia pr where pr.zona = 'ZONA-01' and pr.last_seen > now() - interval '90 seconds'`],
  ['enviar_mensaje · destinatarios', `select pr.id_personal from me.presencia pr where pr.last_seen > now() - interval '2 minutes' and coalesce(pr.push_token,'') <> '' and pr.zona = 'ZONA-01'`],
  ['recomputar_dia · envasado propio (ayer)', `select coalesce(sum(unidades_producidas),0) from wh.envasados where fecha >= (((now() at time zone 'America/Lima')::date - 1)::timestamp at time zone 'America/Lima') and fecha < (((now() at time zone 'America/Lima')::date)::timestamp at time zone 'America/Lima') and upper(coalesce(estado,'')) <> 'ANULADO' and btrim(coalesce(colaborador,'')) = ''`],
];
let exitCode = 0;
try {
  await c.connect();
  await q('begin');
  await q("set local lock_timeout = '2s'");
  await q("set local statement_timeout = '30s'");
  // 1) drift
  const vivo = await q(SNAP);
  const defs = vivo.map(r => r.indexdef);
  const faltan = ORIG.filter(o => !defs.includes(o));
  const yaNuevo = vivo.some(r => r.indexname === 'ix_wh_envasados_fecha');
  if (faltan.length || yaNuevo) { console.log('DRIFT:', faltan.length ? 'definición viva distinta/ausente: ' + faltan.join(' | ') : '', yaNuevo ? 'ix_wh_envasados_fecha YA existe' : ''); exitCode = 2; throw new Error('drift'); }
  console.log(`drift: OK (3 definiciones vivas == 1067_rollback.sql; índice nuevo ausente) · ${FWD.length} sentencias`);
  // 2) lectores antes/después
  const med = async () => { const o = {}; for (const [n, s] of LECT) { await q(s); const e = (await q('explain (analyze, buffers, format json) ' + s))[0]['QUERY PLAN'][0];
    const nodos = JSON.stringify(e.Plan).match(/"Node Type":"[^"]+"|"Index Name":"[^"]+"/g).map(x => x.split(':')[1].replace(/"/g, '')).join('>');
    o[n] = `${(e.Plan['Shared Hit Blocks'] || 0) + (e.Plan['Shared Read Blocks'] || 0)}b ${e['Execution Time'].toFixed(3)}ms [${nodos}]`; } return o; };
  const A = await med();
  for (const s of FWD) await q(s);
  const B = await med();
  console.log('\nlector | VIVO | con 1067');
  for (const [n] of LECT) console.log(`${n} | ${A[n]} | ${B[n]}`);
  // 3) rollback
  for (const s of RB) await q(s);
  const tras = await q(SNAP);
  const ok = JSON.stringify(tras) === JSON.stringify(vivo);
  console.log(`\nrollback deja pg_indexes IDÉNTICO al vivo: ${ok ? 'SÍ' : 'NO'}`);
  if (!ok) exitCode = 1;
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  process.exitCode = exitCode;
}
