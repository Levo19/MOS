// 1059 · ENSAYO (QA) · me.zona_stock por zona: version VIVA vs 1059 dentro de UNA transaccion que SIEMPRE termina en
// ROLLBACK. Uso:
//   node "C:/Users/ISO/ecosistema MOS/<repo o worktree>/supabase/1059_ensayo.mjs"
// Verifica:
//   A) sin parametro ({} / null / zona vacia / zona sin alfanumericos) la salida de 1059 es IDENTICA (texto jsonb) a
//      la viva, y no trae la llave 'zona'.
//   B) con p.zona (cada zona real, en variantes de mayusculas/guiones/espacios) la salida es el SUBCONJUNTO EXACTO de
//      la tabla completa (mismas filas, mismo orden), con eco 'zona' normalizado; zona inexistente => stock [] + eco.
//   C) la union de todas las zonas filtradas = tabla completa.
//   D) 1059_rollback.sql deja la funcion con el md5 previo.
// lock_timeout 2s · statement_timeout 30s · ROLLBACK siempre (tambien ante error).
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const require = createRequire(import.meta.url);
const { Client } = require('C:/Users/ISO/LaJuntaDePaty/node_modules/pg');

const DIR = path.dirname(fileURLToPath(import.meta.url));
const sinSets = s => s.replace(/\r\n/g, '\n').replace(/^set local .*$/gm, '');   // el ensayo mantiene 2s/30s
const FWD = sinSets(fs.readFileSync(path.join(DIR, '1059_zona_stock_por_zona.sql'), 'utf8'));
const RB = sinSets(fs.readFileSync(path.join(DIR, '1059_rollback.sql'), 'utf8'));

const c = new Client({ connectionString: fs.readFileSync('C:/Users/ISO/.sb_db.url', 'utf8').trim(), ssl: { rejectUnauthorized: false }, connectionTimeoutMillis: 25000 });
const q = async (sql, params) => (await c.query(sql, params)).rows;
const lima = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Lima', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
console.log(`1059 ensayo · hora Lima ${lima}`);

let fallas = 0;
const ok = (cond, msg) => { console.log(`${cond ? 'OK  ' : 'FALLA'} ${msg}`); if (!cond) fallas++; };
const norm = s => String(s || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
const SIN_PARAM = [['{}', `'{}'::jsonb`], ['null', 'null::jsonb'], ['default', null], ['zona vacia', `'{"zona":""}'::jsonb`],
                   ['zona "- "', `'{"zona":"- "}'::jsonb`], ['otra llave', `'{"x":1}'::jsonb`]];
const llamar = async (expr) => {
  const sql = expr === null ? 'select me.zona_stock()::text t' : `select me.zona_stock(${expr})::text t`;
  const t0 = Date.now();
  const r = (await q(sql))[0].t;
  return { t: r, ms: Date.now() - t0 };
};

await c.connect();
try {
  await q('begin');
  await q(`set local lock_timeout = '2s'`);
  await q(`set local statement_timeout = '30s'`);
  const md5Previo = (await q(`select md5(pg_get_functiondef('me.zona_stock(jsonb)'::regprocedure)) m`))[0].m;
  console.log('md5 vivo previo:', md5Previo);

  // ── VIVA ──
  const viva = {};
  for (const [k, e] of SIN_PARAM) viva[k] = await llamar(e);
  const completa = JSON.parse(viva['{}'].t);
  console.log(`viva: ${completa.stock.length} filas, ${viva['{}'].t.length} bytes, ${viva['{}'].ms} ms`);
  const zonas = (await q(`select distinct zona_id from me.stock_zonas order by 1`)).map(r => r.zona_id);
  console.log('zonas en me.stock_zonas:', zonas.join(', '));

  // ── 1059 dentro de la tx ──
  await c.query(FWD.replace(/^\s*select 'me\.zona_stock'[\s\S]*$/m, ''));
  const md5Nuevo = (await q(`select md5(pg_get_functiondef('me.zona_stock(jsonb)'::regprocedure)) m`))[0].m;
  ok(md5Nuevo !== md5Previo, `1059 instalada en la tx (md5 ${md5Nuevo})`);
  const priv = (await q(`select string_agg(grantee, ',' order by grantee) g from information_schema.routine_privileges
                           where routine_schema = 'me' and routine_name = 'zona_stock'`))[0].g;
  ok(priv === 'authenticated,postgres,service_role', `grants identicos a los vivos (${priv})`);

  // A) sin parametro: identica
  for (const [k, e] of SIN_PARAM) {
    const n = await llamar(e);
    ok(n.t === viva[k].t, `A sin parametro [${k}]: texto identico a la viva (${n.t.length} bytes, ${n.ms} ms)`);
    ok(!('zona' in JSON.parse(n.t)), `A sin parametro [${k}]: sin llave 'zona'`);
  }

  // B) filtrada: subconjunto exacto + eco
  const union = [];
  for (const z of zonas) {
    const esperado = completa.stock.filter(r => norm(r.Zona_ID) === norm(z));
    const variantes = [z, z.toLowerCase(), z.replace(/-/g, ' '), ' ' + z + ' '];
    let primera = null;
    for (const v of variantes) {
      const n = await llamar(`$$${JSON.stringify({ zona: v })}$$::jsonb`);
      const j = JSON.parse(n.t);
      const igual = JSON.stringify(j.stock) === JSON.stringify(esperado);
      ok(j.ok === true && j.zona === norm(z) && igual,
         `B zona "${v}": ${j.stock.length}/${completa.stock.length} filas, eco=${j.zona}, subconjunto exacto=${igual} (${n.t.length} bytes, ${n.ms} ms)`);
      if (primera === null) primera = j.stock;
    }
    union.push(...primera);
  }
  const inex = JSON.parse((await llamar(`'{"zona":"ZONA-INEXISTENTE-1059"}'::jsonb`)).t);
  ok(inex.ok === true && Array.isArray(inex.stock) && inex.stock.length === 0 && inex.zona === 'ZONAINEXISTENTE1059',
     `B zona inexistente: stock [] con eco (${JSON.stringify(inex)})`);

  // C) union de zonas = completa (mismo orden: zona_id, cod_barras)
  ok(JSON.stringify(union) === JSON.stringify(completa.stock), `C union de las ${zonas.length} zonas = tabla completa (${union.length} filas)`);

  // D) rollback restaura la viva
  await c.query(RB.replace(/^\s*select 'me\.zona_stock'[\s\S]*$/m, ''));
  const md5Rb = (await q(`select md5(pg_get_functiondef('me.zona_stock(jsonb)'::regprocedure)) m`))[0].m;
  ok(md5Rb === md5Previo, `D 1059_rollback.sql restaura el md5 previo (${md5Rb})`);
  const tras = await llamar(`'{}'::jsonb`);
  ok(tras.t === viva['{}'].t, 'D tras rollback la salida sin parametro sigue identica');
} catch (e) {
  fallas++;
  console.log('ERROR', e.message);
} finally {
  await c.query('rollback').catch(() => {});
  const md5Final = (await q(`select md5(pg_get_functiondef('me.zona_stock(jsonb)'::regprocedure)) m`))[0].m;
  console.log('ROLLBACK hecho · md5 vivo tras el ensayo:', md5Final);
  await c.end();
}
console.log(fallas ? `RESULTADO: ${fallas} FALLA(S)` : 'RESULTADO: GO (0 fallas)');
process.exitCode = fallas ? 1 : 0;
