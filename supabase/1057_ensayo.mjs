// 1057 · ENSAYO (QA) · compara la salida VIVA vs 1057 para las 6 funciones, dentro de UNA transacción
// que SIEMPRE termina en ROLLBACK (nunca commit). Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1057_ensayo.mjs"
//   opciones: --force-drift  (ensaya aunque la versión viva ya no coincida con 1057_rollback.sql)
//             --skip-cabina  (omite mos.cabina_semanal, la más pesada)
// Imprime por función: params -> idéntico sí/no -> buffers y ms antes/después.
// Correr fuera del horario de venta. lock_timeout 2s; statement_timeout 30s (60s solo para cabina_semanal).
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
// normaliza CRLF (git con core.autocrlf=true puede dejar CRLF en el checkout)
const FWD = fs.readFileSync(path.join(DIR, '1057_perf_funciones_sargables.sql'), 'utf8').replace(/\r\n/g, '\n');
const RB = fs.readFileSync(path.join(DIR, '1057_rollback.sql'), 'utf8').replace(/\r\n/g, '\n');
const ARGS = process.argv.slice(2);
const FORCE_DRIFT = ARGS.includes('--force-drift');
const SKIP_CAB = ARGS.includes('--skip-cabina');

const FUNCS = [
  ['me.datos_turno', 'text'], ['me.meta_progreso_zona', 'jsonb'], ['mos.resumen_todos_dia', 'jsonb'],
  ['mos.eco_status', 'jsonb'], ['mos.finanzas_dia', 'text'], ['mos.cabina_semanal', 'jsonb'],
];

// bloques "-- ───── fn(args) ... ─────" -> texto de la función tal como quedó en el archivo
function bloques(sql) {
  const out = {};
  const re = /^-- ─+ ([a-z_]+\.[a-z_]+)\(([a-z]+)\)[^\n]*\n([\s\S]*?\$function\$\n?);\n/gm;
  let m;
  while ((m = re.exec(sql))) out[`${m[1]}(${m[2]})`] = m[3].replace(/\n$/, '') + '\n';
  return out;
}
const RB_DEFS = bloques(RB);
const FWD_DEFS = bloques(FWD);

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
    const ks = new Set([...Object.keys(a), ...Object.keys(b)]);
    for (const k of ks) { const d = firstDiff(a[k], b[k], `${p}.${k}`); if (d) return d; }
    return null;
  }
  return `${p}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`;
}
// forma canónica con arrays ordenados: si coincide así, la diferencia es SOLO de orden de empates
function canon(x) {
  if (Array.isArray(x)) return x.map(canon).map(v => JSON.stringify(v)).sort().map(s => JSON.parse(s));
  if (x && typeof x === 'object') { const o = {}; for (const k of Object.keys(x).sort()) o[k] = canon(x[k]); return o; }
  return x;
}

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1057 ensayo · hora Lima ${lima}`);

async function q(sql, params) { return (await c.query(sql, params)).rows; }
async function call(fn, arg) {
  const t = Date.now();
  const r = await q(`select ${fn}($1)::text as j`, [arg]);
  return { txt: r[0].j, ms: Date.now() - t };
}
async function medir(fn, arg) {
  const r = await q(`explain (analyze, buffers, format json) select ${fn}($1)`, [arg]);
  const e = r[0]['QUERY PLAN'][0];
  const pl = e.Plan;
  return { buf: (pl['Shared Hit Blocks'] || 0) + (pl['Shared Read Blocks'] || 0), read: pl['Shared Read Blocks'] || 0, ms: Math.round(e['Execution Time']) };
}
async function explainBuf(sql, params) {
  const r = await q(`explain (analyze, buffers, format json) ${sql}`, params);
  const e = r[0]['QUERY PLAN'][0];
  return `${(e.Plan['Shared Hit Blocks'] || 0) + (e.Plan['Shared Read Blocks'] || 0)} buf / ${e['Execution Time'].toFixed(1)} ms`;
}

let exitCode = 0;
try {
  await c.connect();
  await c.query('begin');
  await c.query("set local lock_timeout = '2s'");
  await c.query("set local statement_timeout = '30s'");

  // ── 0. drift: la versión viva debe ser la del rollback (si no, 1057 pisaría un cambio posterior) ──
  let drift = [];
  for (const [f, a] of FUNCS) {
    const key = `${f}(${a})`;
    const live = (await q(`select pg_get_functiondef($1::regprocedure) d`, [key]))[0].d;
    const norm = s => s.replace(/\r\n/g, '\n').replace(/\n+$/, '');
    if (!RB_DEFS[key] || !FWD_DEFS[key]) throw new Error(`bloque no encontrado en 1057/rollback para ${key}`);
    if (norm(live) === norm(FWD_DEFS[key])) drift.push(`${key}: YA TIENE 1057 aplicado`);
    else if (norm(live) !== norm(RB_DEFS[key])) drift.push(`${key}: la versión viva difiere de 1057_rollback.sql`);
  }
  if (drift.length) {
    console.log('DRIFT:\n  ' + drift.join('\n  '));
    if (!FORCE_DRIFT) { console.log('Abortado (regenerar 1057 desde pg_get_functiondef vivo, o --force-drift).'); exitCode = 2; throw new Error('drift'); }
  } else console.log('drift: OK (vivo == 1057_rollback.sql)');

  // ── 1. parámetros reales ──
  const hoy = (await q(`select (now() at time zone 'America/Lima')::date::text d`))[0].d;
  const ayer = (await q(`select ((now() at time zone 'America/Lima')::date - 1)::text d`))[0].d;
  const hace14 = (await q(`select ((now() at time zone 'America/Lima')::date - 14)::text d`))[0].d;
  const cajaGrande = (await q(`
    select c.id_caja from me.cajas c
     where c.fecha_apertura >= ((now() at time zone 'America/Lima')::date::timestamp at time zone 'America/Lima')
     order by (select count(*) from me.ventas v where v.id_caja = c.id_caja) desc, c.id_caja limit 1`))[0]?.id_caja;
  const cajaAbierta = (await q(`select id_caja from me.cajas where upper(coalesce(estado,'')) = 'ABIERTA' order by fecha_apertura desc nulls last limit 1`))[0]?.id_caja;
  const abono = (await q(`
    select m.id_caja as caja_cobro, v.id_caja as caja_venta
      from me.movimientos_extra m
      left join me.ventas v on v.id_venta = nullif(btrim(substring(m.obs from 'ticket ([^ ]+)')),'')
     where m.concepto = 'Abono deuda' order by m.ts desc nulls last limit 1`))[0] || {};
  const cajaYape = (await q(`
    select v.id_caja from mos.yapes_entrantes y join me.ventas v on v.id_venta = y.id_venta
     where y.estado = 'MATCHEADO' and v.id_caja is not null
     order by y.ts_notificacion desc nulls last limit 1`))[0]?.id_caja;
  const zonas = (await q(`select id_zona from mos.zonas order by 1`)).map(r => r.id_zona);

  const casos = [];
  const dt = new Set([cajaGrande, cajaAbierta, abono.caja_cobro, abono.caja_venta, cajaYape].filter(Boolean));
  for (const id of dt) casos.push(['me.datos_turno', id, `caja ${id}${id === cajaGrande ? ' (más grande hoy)' : ''}${id === cajaAbierta ? ' (abierta)' : ''}${id === abono.caja_cobro ? ' (cobró Abono deuda)' : ''}${id === abono.caja_venta ? ' (venta cobrada por abono)' : ''}${id === cajaYape ? ' (último Yape MATCHEADO)' : ''}`]);
  for (const z of [...zonas, 'ZONA-XX']) casos.push(['me.meta_progreso_zona', JSON.stringify({ zona: z }), `zona ${z}`]);
  for (const d of [hoy, ayer, hace14]) casos.push(['mos.resumen_todos_dia', JSON.stringify({ fecha: d }), `fecha ${d}`]);
  casos.push(['mos.eco_status', '{}', `hoy ${hoy}`]);
  for (const d of [hoy, ayer, hace14, '']) casos.push(['mos.finanzas_dia', d, `fecha '${d}'`]);
  if (!SKIP_CAB) for (const o of [0, -1, -2]) casos.push(['mos.cabina_semanal', JSON.stringify({ offset: o }), `offset ${o}`]);

  // ── 2. ANTES (versión viva) ──
  const res = [];
  for (const [fn, arg, label] of casos) {
    if (fn === 'mos.cabina_semanal') await c.query("set local statement_timeout = '60s'");
    const v = await call(fn, arg);
    const m = await medir(fn, arg);
    res.push({ fn, arg, label, antes: v.txt, mA: m });
    if (fn === 'mos.cabina_semanal') await c.query("set local statement_timeout = '30s'");
  }

  // consultas internas clave (no dependen de la versión)
  const internas = [];
  if (cajaGrande) {
    internas.push(['datos_turno · yape por ticket (OR viejo)', await explainBuf(`
      select count(*), count(yape) from (select (select 1 from mos.yapes_entrantes y where y.estado='MATCHEADO' and (y.id_venta = v.id_venta
        or exists (select 1 from mos.yape_ventas yv where yv.id_yape = y.id and yv.id_venta = v.id_venta)) limit 1) yape
        from me.ventas v where v.id_caja = $1) s`, [cajaGrande])]);
    internas.push(['datos_turno · yape por ticket (1057)', await explainBuf(`
      select count(*), count(yape) from (select coalesce((select 1 from mos.yapes_entrantes y where y.id_venta = v.id_venta and y.estado='MATCHEADO' limit 1),
        (select 1 from mos.yape_ventas yv join mos.yapes_entrantes y2 on y2.id = yv.id_yape where yv.id_venta = v.id_venta and y2.estado='MATCHEADO' limit 1)) yape
        from me.ventas v where v.id_caja = $1) s`, [cajaGrande])]);
  }
  internas.push(['me.ventas del día (::date =)', await explainBuf(`select count(*) from me.ventas v where (v.fecha at time zone 'America/Lima')::date = $1::date`, [hoy])]);
  internas.push(['me.ventas del día (rango)', await explainBuf(`select count(*) from me.ventas v where v.fecha >= ($1::date::timestamp at time zone 'America/Lima') and v.fecha < (($1::date + 1)::timestamp at time zone 'America/Lima')`, [hoy])]);
  internas.push(['me.auditorias del día (to_char =)', await explainBuf(`select count(*) from me.auditorias a where to_char(a.fecha at time zone 'America/Lima','YYYY-MM-DD') = $1`, [hoy])]);
  internas.push(['me.auditorias del día (rango)', await explainBuf(`select count(*) from me.auditorias a where a.fecha >= ($1::date::timestamp at time zone 'America/Lima') and a.fecha < (($1::date + 1)::timestamp at time zone 'America/Lima')`, [hoy])]);
  // guarda de datos_turno: con rango null no hay error y da 0 filas (igual que to_char(...) = '' )
  const guarda = (await q(`select (select count(*) from me.auditorias a where a.fecha >= null::timestamptz and a.fecha < null::timestamptz) a,
                                  (select count(*) from mos.jornadas j where j.fecha >= null::timestamptz and j.fecha < null::timestamptz) j`))[0];

  // ── 3. aplicar 1057 DENTRO de la misma tx ──
  const fwdBody = FWD.replace(/^set local [^\n]*\n/gm, '');
  await c.query(fwdBody);
  await c.query("set local statement_timeout = '30s'");

  // ── 4. DESPUÉS ──
  for (const r of res) {
    if (r.fn === 'mos.cabina_semanal') await c.query("set local statement_timeout = '60s'");
    const v = await call(r.fn, r.arg);
    const m = await medir(r.fn, r.arg);
    r.despues = v.txt; r.mD = m;
    if (r.fn === 'mos.cabina_semanal') await c.query("set local statement_timeout = '30s'");
  }

  // ── 5. reporte ──
  console.log('\nfunción | params | idéntico | buffers antes -> después | ms antes -> después');
  let fallos = 0;
  for (const r of res) {
    let ident = r.antes === r.despues ? 'SÍ' : 'NO';
    let nota = '';
    if (ident === 'NO') {
      const A = JSON.parse(r.antes), B = JSON.parse(r.despues);
      if (JSON.stringify(canon(A)) === JSON.stringify(canon(B))) {
        ident = 'NO (solo orden de empates)';
        // finanzas_dia: 1057 agrega desempate estable (fecha desc, id_venta) a detalleTickets -> esperado
        if (r.fn === 'mos.finanzas_dia') {
          const a2 = JSON.parse(r.antes), b2 = JSON.parse(r.despues);
          if (a2.data) delete a2.data.detalleTickets; if (b2.data) delete b2.data.detalleTickets;
          if (JSON.stringify(a2) === JSON.stringify(b2)) ident = 'SÍ (contenido idéntico; detalleTickets solo reordena empates del mismo minuto: desempate 1057 esperado)';
          else fallos++;
        }
      }
      else fallos++;
      nota = '\n      primera diferencia: ' + firstDiff(A, B);
    }
    const okFlag = (() => { try { return JSON.parse(r.antes).ok; } catch { return '?'; } })();
    console.log(`${r.fn} | ${r.label} (ok=${okFlag}) | ${ident} | ${r.mA.buf} -> ${r.mD.buf} (read ${r.mA.read}->${r.mD.read}) | ${r.mA.ms} -> ${r.mD.ms}${nota}`);
  }
  console.log('\nconsultas internas clave:');
  for (const [k, v] of internas) console.log(`  ${k}: ${v}`);
  console.log(`  guarda v_fecha_dia='' (rango null): auditorias=${guarda.a} jornadas=${guarda.j} (esperado 0/0, sin error)`);
  console.log(fallos ? `\nRESULTADO: ${fallos} caso(s) con diferencia de contenido -> NO aplicar` : '\nRESULTADO: salida idéntica en todos los casos');
  if (fallos) exitCode = 1;
} catch (e) {
  if (e.message !== 'drift') { console.log('ERROR', e.message); exitCode = exitCode || 1; }
} finally {
  try { await c.query('rollback'); console.log('ROLLBACK hecho (nada quedó aplicado)'); } catch (e) { console.log('rollback:', e.message); }
  await c.end().catch(() => {});
  process.exitCode = exitCode;
}
