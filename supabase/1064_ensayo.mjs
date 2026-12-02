// 1064 · ENSAYO (QA) · anuncio de Yape en dos fases (entrega + ok). UNA transacción que SIEMPRE termina en ROLLBACK.
// Uso:  node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1064_ensayo.mjs"   [--force-drift]
// Método:
//   - Drift: pg_get_functiondef VIVO de mos.yape_pendientes_anuncio debe ser idéntico al bloque de 1064_rollback.sql.
//   - Yapes SINTÉTICOS (notif_key zz-ensayo-1064-*, zona ZZ-ENSAYO-1064) creados dentro de la tx. Las comparaciones
//     filtran SOLO esos ids (un Yape real con zona '' en la ventana también se entregaría, pero se descarta y su cambio
//     se deshace con el ROLLBACK).
//   - Modo viejo: la MISMA llamada con la versión VIVA y con 1064 (SAVEPOINT / ROLLBACK TO) -> retorno y filas idénticos.
//   - now() es constante en la tx: "pasaron N s" se simula retrasando entregado_ts N segundos.
//   - Dos equipos: deviceId distintos intercalados; la carrera real (dos tx en vuelo) no se puede reproducir sin
//     commit: se verifica con EXPLAIN que el plan lleva LockRows (FOR UPDATE SKIP LOCKED) y el re-chequeo en el UPDATE.
// lock_timeout 2s · statement_timeout 30s. ALTER TABLE toma ACCESS EXCLUSIVE sobre mos.yapes_entrantes hasta el
// ROLLBACK: se mide y se informa la duración (debe ser de pocos segundos).
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const rd = f => fs.readFileSync(path.join(DIR, f), 'utf8').replace(/\r\n/g, '\n');
const FWD = rd('1064_yape_anuncio_ack.sql'), RB = rd('1064_rollback.sql');
const FORCE_DRIFT = process.argv.includes('--force-drift');
const sinSetLocal = s => s.replace(/^set local [^\n]*\n/gm, '');
function bloque(sql, key) {
  const re = new RegExp(`^-- ─+ ${key.replace(/[.()]/g, m => '\\' + m)}[^\\n]*\\n([\\s\\S]*?\\$function\\$);\\n`, 'm');
  const m = re.exec(sql); if (!m) throw new Error('bloque no encontrado: ' + key);
  return m[1] + '\n';
}
const norm = s => s.replace(/\r\n/g, '\n').replace(/\n+$/, '');

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1064 ensayo · hora Lima ${lima}`);
const q = async (sql, params) => (await c.query(sql, params)).rows;
const ZONA = 'ZZ-ENSAYO-1064';
const TAG = 'zz-ensayo-1064-' + crypto.randomUUID();
const DEV_A = 'ZZ-DEV-A-' + crypto.randomUUID().slice(0, 8), DEV_B = 'ZZ-DEV-B-' + crypto.randomUUID().slice(0, 8);
let fallas = 0, pasos = 0;
const ok = (cond, msg, extra) => { pasos++; if (cond) console.log('  OK   ' + msg); else { fallas++; console.log('  FALLA ' + msg + (extra !== undefined ? ' -> ' + JSON.stringify(extra) : '')); } };

let IDS = [];
const claims = app => q(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ app })]);
const llamar = async (fn, p) => (await q(`select ${fn}($1::jsonb) r`, [JSON.stringify(p)]))[0].r;
const mios = r => ((r && r.data && r.data.yapes) || []).filter(y => IDS.includes(Number(y.id)));
const atrasar = (seg, ids = IDS) => q(`update mos.yapes_entrantes set entregado_ts = entregado_ts - make_interval(secs => $1)
                                        where id = any($2) and entregado_ts is not null`, [seg, ids]);
const opsMeta = async () => (await q(`select coalesce((select version from me.ops_meta where dominio = 'yapes'), -1)::bigint v`))[0].v;

let exitCode = 0, tLock = null;
try {
  await c.connect();
  await q(`set lock_timeout = '2s'`);
  await q(`set statement_timeout = '30s'`);
  await q('begin');

  // ── drift ──
  const vivo = (await q(`select pg_get_functiondef('mos.yape_pendientes_anuncio(jsonb)'::regprocedure) d`))[0].d;
  const wrap = (await q(`select pg_get_functiondef('me.yape_pendientes_anuncio(jsonb)'::regprocedure) d`))[0].d;
  const yaOk = (await q(`select count(*)::int n from pg_proc where proname = 'yape_anuncio_ok'`))[0].n;
  const drift = [];
  if (norm(vivo) === norm(bloque(FWD, 'mos.yape_pendientes_anuncio(jsonb)'))) drift.push('mos.yape_pendientes_anuncio: YA TIENE 1064');
  else if (norm(vivo) !== norm(bloque(RB, 'mos.yape_pendientes_anuncio(jsonb)'))) drift.push('mos.yape_pendientes_anuncio: vivo difiere de 1064_rollback.sql');
  if (!/select mos\.yape_pendientes_anuncio\(p\);/.test(wrap)) drift.push('me.yape_pendientes_anuncio: wrapper distinto al esperado');
  if (yaOk) drift.push('yape_anuncio_ok ya existe');
  if (drift.length) {
    console.log('DRIFT:\n  ' + drift.join('\n  '));
    if (!FORCE_DRIFT) { exitCode = 2; throw new Error('drift'); }
  } else console.log('drift: OK (vivo == 1064_rollback.sql, wrapper me.* esperado, yape_anuncio_ok no existe)');

  const trig = (await q(`select pg_get_triggerdef(t.oid) d from pg_trigger t where tgrelid = 'mos.yapes_entrantes'::regclass and not tgisinternal`)).map(x => x.d);
  console.log('triggers vivos: ' + JSON.stringify(trig));
  ok(trig.length === 1 && /UPDATE OF estado, id_venta, monto ON/.test(trig[0]), 'tg_yape_toca_ops_meta: AFTER INSERT OR UPDATE OF estado, id_venta, monto (no mira anunciado/entregado_*)');
  const reales = (await q(`select count(*)::int n from mos.yapes_entrantes where not anunciado and ts_notificacion > now() - interval '30 minutes'
                            and coalesce(zona,'') = ''`))[0].n;
  console.log(`Yapes REALES sin anunciar en ventana con zona '' (se filtran del ensayo): ${reales}`);

  // ── siembra ──
  await claims('mosExpress');
  const seed = await q(`insert into mos.yapes_entrantes (notif_key, ts_notificacion, monto, pagador, raw, zona, estado, anunciado)
      values ($1||'-1', now() - interval '3 minutes', 5.00, 'Javier', 'ensayo 1064', $2, 'NUEVO', false),
             ($1||'-2', now() - interval '2 minutes', 5.60, 'Cintia', 'ensayo 1064', $2, 'NUEVO', false),
             ($1||'-3', now() - interval '1 minutes', null, null,      'ensayo 1064', $2, 'NUEVO', false),
             ($1||'-4', now() - interval '40 minutes', 9.00, 'Viejo', 'ensayo 1064', $2, 'NUEVO', false),
             ($1||'-5', now() - interval '1 minutes', 7.00, 'Ya',    'ensayo 1064', $2, 'NUEVO', true),
             ($1||'-6', now() - interval '1 minutes', 3.00, 'Otra',  'ensayo 1064', 'ZZ-OTRA-ZONA', 'NUEVO', false)
      returning id::int`, [TAG, ZONA]);
  IDS = seed.map(x => x.id);
  const [Y1, Y2, Y3] = IDS;
  const esperados = [Y1, Y2, Y3];
  console.log('sintéticos: ' + IDS.join(','));
  const estadoViejo = async () => (await q(`select id::int, anunciado from mos.yapes_entrantes where id = any($1) order by id`, [IDS]));

  // ── 1) modo viejo: VIVA vs 1064 ──
  console.log('\n[1] modo viejo (sin ack_mode) VIVA vs 1064');
  await q('savepoint s_viva');
  const rViva = await llamar('me.yape_pendientes_anuncio', { zona: ZONA });
  const eViva = await estadoViejo();
  await q('rollback to savepoint s_viva');

  const t0 = Date.now();
  await q(sinSetLocal(FWD));
  tLock = Date.now();
  console.log(`  1064 aplicado dentro de la tx (${tLock - t0} ms)`);
  await q('savepoint s_fwd');
  const r1064 = await llamar('me.yape_pendientes_anuncio', { zona: ZONA });
  const e1064 = await estadoViejo();
  ok(JSON.stringify(mios(rViva)) === JSON.stringify(mios(r1064)), 'retorno idéntico (VIVA == 1064)', { viva: mios(rViva), v1064: mios(r1064) });
  ok(JSON.stringify(Object.keys(rViva.data).sort()) === JSON.stringify(Object.keys(r1064.data).sort()), 'mismas claves en data (sin "ack" en modo viejo)', Object.keys(r1064.data));
  ok(JSON.stringify(eViva) === JSON.stringify(e1064), 'filas idénticas (anunciado) VIVA == 1064', { eViva, e1064 });
  ok(JSON.stringify(mios(r1064).map(y => y.id)) === JSON.stringify(esperados), 'entrega Y1,Y2,Y3 (no el de 40 min, ni el ya anunciado, ni otra zona)', mios(r1064).map(y => y.id));
  console.log('  frases: ' + mios(r1064).map(y => y.frase).join(' | '));
  const ent1 = await q(`select count(*)::int n from mos.yapes_entrantes where id = any($1) and (entregado_ts is not null or entregas <> 0)`, [IDS]);
  ok(ent1[0].n === 0, 'modo viejo no toca entregado_ts/entregas');
  const r1064b = await llamar('me.yape_pendientes_anuncio', { zona: ZONA });
  ok(mios(r1064b).length === 0, 'modo viejo: segunda llamada no repite');
  await q('rollback to savepoint s_fwd');

  // ── 2) ack_mode: entrega + ok ──
  console.log('\n[2] ack_mode: entrega + ok');
  const v0 = await opsMeta();
  const sOps0 = (await q(`select coalesce(sum(n_tup_upd + n_tup_ins),0)::int n from pg_stat_xact_user_tables where schemaname='me' and relname='ops_meta'`))[0].n;
  const rA = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(rA.ok === true && rA.data.ack === true && rA.data.reentregaSeg === 45, 'responde data.ack=true y reentregaSeg=45', rA.data && { ack: rA.data.ack, r: rA.data.reentregaSeg });
  ok(JSON.stringify(mios(rA).map(y => y.id)) === JSON.stringify(esperados), 'entrega Y1,Y2,Y3', mios(rA).map(y => y.id));
  ok(JSON.stringify(mios(rA).map(y => y.frase)) === JSON.stringify(mios(r1064).map(y => y.frase)), 'frases iguales al modo viejo');
  ok(mios(rA).every(y => y.entrega === 1), 'entrega = 1');
  let f = await q(`select id::int, anunciado, entregado_ts = now() ent_now, entregado_a, entregas from mos.yapes_entrantes where id = any($1) order by id`, [esperados]);
  ok(f.every(x => !x.anunciado && x.ent_now && x.entregado_a === DEV_A && x.entregas === 1), 'NO marca anunciado; entregado_ts=now(), entregado_a=A, entregas=1', f);
  const rB = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  ok(mios(rB).length === 0, 'equipo B (ack) en seguida: no recibe nada (ventana 45 s)', mios(rB));
  const rOld = await llamar('me.yape_pendientes_anuncio', { zona: ZONA });
  ok(mios(rOld).length === 0, 'equipo viejo 2.8.360 en seguida: tampoco (no se canta dos veces en la transición)', mios(rOld));
  const rOk = await llamar('me.yape_anuncio_ok', { ids: esperados });
  ok(rOk.ok && rOk.data.marcados === 3, 'yape_anuncio_ok marca 3', rOk);
  f = await q(`select bool_and(anunciado) a from mos.yapes_entrantes where id = any($1)`, [esperados]);
  ok(f[0].a === true, 'anunciado = true tras ok');
  const rOk2 = await llamar('me.yape_anuncio_ok', { ids: esperados });
  ok(rOk2.ok && rOk2.data.marcados === 0, 'ok repetido es idempotente (marcados 0)', rOk2);
  await atrasar(60);
  const rA2 = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(mios(rA2).length === 0, 'tras ok no se re-entrega nunca (aunque pasen 60 s)', mios(rA2));
  const v1 = await opsMeta();
  const sOps1 = (await q(`select coalesce(sum(n_tup_upd + n_tup_ins),0)::int n from pg_stat_xact_user_tables where schemaname='me' and relname='ops_meta'`))[0].n;
  ok(v0 === v1 && sOps0 === sOps1, `trigger: entrega/ok/entregado_ts no tocan me.ops_meta (version ${v0}->${v1}, escrituras ${sOps0}->${sOps1})`);
  await q('rollback to savepoint s_fwd');

  // ── 3) ack sin ok: re-entrega a los 45 s y tope de 3 ──
  console.log('\n[3] ack sin ok: re-entrega a los 45 s, tope 3');
  await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  await atrasar(44);
  let r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  ok(mios(r).length === 0, 'a los 44 s: nadie lo recibe', mios(r));
  await atrasar(2);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  ok(JSON.stringify(mios(r).map(y => y.id)) === JSON.stringify(esperados) && mios(r).every(y => y.entrega === 2), 'a los 46 s: re-entrega a B (entrega=2)', mios(r).map(y => [y.id, y.entrega]));
  f = await q(`select bool_and(entregado_a = $2 and not anunciado and entregado_ts = now()) b from mos.yapes_entrantes where id = any($1)`, [esperados, DEV_B]);
  ok(f[0].b === true, 'entregado_a=B, entregado_ts renovado, sigue sin anunciar');
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(mios(r).length === 0, 'A justo después: nada (la ventana se renovó)', mios(r));
  await atrasar(46);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(mios(r).length === 3 && mios(r).every(y => y.entrega === 3), 'tercera entrega (A, entrega=3)', mios(r).map(y => [y.id, y.entrega]));
  await atrasar(46);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  ok(mios(r).length === 0, 'tope: tras 3 entregas sin ok no se canta más en modo ack', mios(r));
  // ok tardío de una entrega previa sigue valiendo
  r = await llamar('me.yape_anuncio_ok', { ids: [Y1] });
  ok(r.data.marcados === 1, 'ok tardío (Y1) marca anunciado');
  // ok parcial: Y2 sigue pendiente, Y1 no
  await q(`update mos.yapes_entrantes set entregas = 0 where id = any($1)`, [esperados]);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(JSON.stringify(mios(r).map(y => y.id)) === JSON.stringify([Y2, Y3]), 'ok parcial: solo Y2,Y3 vuelven', mios(r).map(y => y.id));
  await q('rollback to savepoint s_fwd');

  // ── 3b) tope por equipo: el mismo equipo hasta 6 entregas, los demás hasta 3 (QA final) ──
  console.log('\n[3b] tope por equipo: mismo deviceId hasta 6, otro equipo hasta 3');
  const seq = [];
  for (let k = 0; k < 7; k++) {
    if (k) await atrasar(46);
    r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
    seq.push(mios(r).length ? mios(r)[0].entrega : 0);
  }
  ok(JSON.stringify(seq) === '[1,2,3,4,5,6,0]', 'A solo: entregas 1..6 y la 7.ª no llega (voz que falla calla a los ~4-5 min)', seq);
  await atrasar(46);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  ok(mios(r).length === 0, 'B tras 6 de A: nada', mios(r));
  await q('rollback to savepoint s_fwd');
  await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  await atrasar(46); await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  await atrasar(46); await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  await atrasar(46);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  ok(mios(r).length === 0, 'tras 3 entregas a A: B (otro equipo) ya no lo recibe', mios(r));
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(mios(r).length === 3 && mios(r).every(y => y.entrega === 4), 'A (mismo equipo) sí: entrega=4', mios(r).map(y => [y.id, y.entrega]));
  await atrasar(46);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true });
  ok(mios(r).length === 0, 'sin deviceId tras 4: nada (tope general 3)', mios(r));
  await q('rollback to savepoint s_fwd');

  // ── 4) dos equipos ──
  console.log('\n[4] dos equipos (A y B) con ack_mode');
  const rA4 = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  await atrasar(10);
  const rB4 = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  ok(mios(rA4).length === 3 && mios(rB4).length === 0, 'B consulta 10 s después de A: no recibe ninguno de los de A');
  await q(`insert into mos.yapes_entrantes (notif_key, ts_notificacion, monto, pagador, raw, zona, estado)
           values ($1||'-7', now(), 1.50, 'Nuevo', 'ensayo 1064', $2, 'NUEVO')`, [TAG, ZONA]);
  const y7 = (await q(`select id::int from mos.yapes_entrantes where notif_key = $1||'-7'`, [TAG]))[0].id; IDS.push(y7);
  const rB5 = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_B });
  const rA5 = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(JSON.stringify(mios(rB5).map(y => y.id)) === JSON.stringify([y7]) && mios(rA5).length === 0, 'Yape nuevo: lo recibe solo el primero que consulta (B), A no', { B: mios(rB5).map(y => y.id), A: mios(rA5).map(y => y.id) });
  const okB = await llamar('me.yape_anuncio_ok', { ids: [y7] });
  ok(okB.data.marcados === 1, 'B confirma y7');
  // Plan: la selección lleva LockRows (FOR UPDATE SKIP LOCKED) y usa el índice parcial
  const plan = (await q(`explain select y.id from mos.yapes_entrantes y
       where not y.anunciado and y.ts_notificacion > now() - interval '30 minutes'
         and (y.entregado_ts is null or y.entregado_ts < now() - interval '45 seconds')
         and (y.entregas < 3 or ($2::text is not null and y.entregado_a = $2 and y.entregas < 6))
         and ($1::text is null or coalesce(y.zona,'') = '' or upper(btrim(y.zona)) = upper($1))
       order by y.ts_notificacion limit 20 for update skip locked`, [ZONA, DEV_A])).map(x => x['QUERY PLAN']).join('\n');
  console.log(plan.split('\n').map(l => '      ' + l).join('\n'));
  ok(/LockRows/.test(plan), 'plan con LockRows (SKIP LOCKED)');
  ok(/ix_yapes_no_anunciado/.test(plan), 'usa ix_yapes_no_anunciado');
  const src = (await q(`select prosrc from pg_proc where oid = 'mos.yape_pendientes_anuncio(jsonb)'::regprocedure`))[0].prosrc;
  ok(/for update skip locked/.test(src) && /where u\.id in \(select id from cand\)\s+and not u\.anunciado\s+and \(u\.entregado_ts is null or u\.entregado_ts < now\(\) - interval '45 seconds'\)/.test(src),
     'UPDATE re-chequea el predicado (EvalPlanQual descarta la fila que otro equipo entregó entre tanto)');
  ok(/where m\.id in \(select id from pend\)\s+and not m\.anunciado\s+and \(m\.entregado_ts is null or m\.entregado_ts < now\(\) - interval '45 seconds'\)\s+returning m\.id/.test(src) && /from marca;/.test(src),
     'modo viejo: UPDATE re-chequea not anunciado + ventana 45 s y responde desde RETURNING (QA BAJO-1b)');
  await q('rollback to savepoint s_fwd');

  // ── 5) auth, entrada hostil, grants ──
  console.log('\n[5] auth, entrada hostil, grants');
  await claims('WH');
  r = await llamar('me.yape_anuncio_ok', { ids: [Y1] });
  ok(r.ok === false && r.error === 'APP_NO_AUTORIZADA', 'ok con app WH: APP_NO_AUTORIZADA', r);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true });
  ok(r.ok === false && r.error === 'APP_NO_AUTORIZADA', 'pendientes ack con app WH: APP_NO_AUTORIZADA', r);
  await claims('mosExpress');
  r = await llamar('me.yape_anuncio_ok', { ids: ['x', -1, '1; drop table', 1.5, null, '99999999999999999999'] });
  ok(r.ok && r.data.marcados === 0, 'ids basura: marcados 0, sin error', r);
  r = await llamar('me.yape_anuncio_ok', { ids: 'no-array' });
  ok(r.ok && r.data.marcados === 0, 'ids no-array: marcados 0', r);
  r = await llamar('me.yape_anuncio_ok', {});
  ok(r.ok && r.data.marcados === 0, 'sin ids: marcados 0', r);
  r = await llamar('me.yape_anuncio_ok', { ids: [String(Y1), Y1, Y2] });
  ok(r.ok && r.data.marcados === 2, 'ids como texto y repetidos: marca 2 distintos', r);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: 'false' });
  ok(r.ok && r.data.ack === undefined, "ack_mode:'false' -> modo viejo");
  const g = (await q(`select has_function_privilege('anon','me.yape_anuncio_ok(jsonb)','execute') a,
                             has_function_privilege('authenticated','me.yape_anuncio_ok(jsonb)','execute') b,
                             has_function_privilege('service_role','me.yape_anuncio_ok(jsonb)','execute') s,
                             (select prosecdef from pg_proc where oid='me.yape_anuncio_ok(jsonb)'::regprocedure) d1,
                             (select prosecdef from pg_proc where oid='mos.yape_anuncio_ok(jsonb)'::regprocedure) d2,
                             (select 'search_path=""' = any(proconfig) from pg_proc where oid='mos.yape_anuncio_ok(jsonb)'::regprocedure) cfg`))[0];
  ok(g.a && g.b && g.s && g.d1 && g.d2 && g.cfg === true, 'grants anon/authenticated/service_role + security definer + search_path vacío', g);
  await q('rollback to savepoint s_fwd');

  // ── 6) rollback.sql deja la versión viva ──
  console.log('\n[6] 1064_rollback.sql');
  await q(sinSetLocal(RB).replace(/^notify [^\n]*\n/m, ''));
  const tras = (await q(`select pg_get_functiondef('mos.yape_pendientes_anuncio(jsonb)'::regprocedure) d`))[0].d;
  ok(norm(tras) === norm(vivo), 'función restaurada == viva previa');
  const quedan = (await q(`select (select count(*)::int from pg_proc where proname='yape_anuncio_ok') f,
     (select count(*)::int from information_schema.columns where table_schema='mos' and table_name='yapes_entrantes'
        and column_name in ('entregado_ts','entregado_a','entregas')) c`))[0];
  ok(quedan.f === 0 && quedan.c === 0, 'sin yape_anuncio_ok ni columnas nuevas', quedan);
  r = await llamar('me.yape_pendientes_anuncio', { zona: ZONA, ack_mode: true, deviceId: DEV_A });
  ok(r.ok && r.data.ack === undefined && mios(r).length === 3, 'ME 2.8.361 tras rollback: sin data.ack -> modo de hoy (marca al entregar)');
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log(`\nROLLBACK hecho (nada quedó aplicado)${tLock ? ` · lock de tabla retenido ${Date.now() - tLock} ms` : ''}`); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  console.log(`pasos ${pasos} · fallas ${fallas}`);
  process.exitCode = exitCode || (fallas ? 1 : 0);
}
