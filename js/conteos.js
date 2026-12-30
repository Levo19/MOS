// Conteos: la vista del jefe. Se carga solo al abrirla (MOS.abrirConteos). No tiene productos, enlaces ni nombres: todo llega de la base.
// Archivo armado por un programa: no se edita a mano.
window.Conteos = (() => {
'use strict';
const C = (() => {
// EL CÁLCULO. No sabe de pantallas, de celulares ni de MOS: recibe tickets, envíos y conteos, y devuelve cuánto queda.
// Todas las horas son milisegundos (Date.now()). Lo anotado nunca se borra: se agrega.
//
// UNA SOLA CUENTA (2o):  quedan = último conteo + envíos del almacén posteriores − ventas con ticket posteriores.
// No pregunta nada. Lo dudoso se resuelve con la hora, y el próximo conteo lo corrige:
//   · La hora del conteo es la de «Guardar conteo». Con varios lugares, la del primero.
//   · Envío: vale la hora de la guía. Después del conteo suma, aunque todavía esté en camino. Antes, o a la misma hora, no suma: se toma como ya contado.
//   · Venta: vale la hora del ticket, también si subió tarde o si su hora no es exacta. Después del conteo resta. Antes, o a la misma hora, no resta.
//   · Venta anulada: no resta, sin importar cuándo ni por qué se anuló. Si la venta es anterior al conteo, anularla no suma.
//   · Kilos o sacos: vale el número como lo anotó el almacén, en kilos.
//   · Dos conteos: vale el último que se guardó, sea de quien sea. Si se borra, vuelve a valer el anterior.
// Lo que se anotó con las versiones de antes (respuestas, llegadas, salidas, mercadería a mano y notas) sigue guardado y no entra en la cuenta.
//
// Ticket (lo da la fuente):  { id, k, cant, hora, llego, anulado: ms|null }
// Envío:                     { id: 'g-…', tipo: 'envio', k, cant, hora }      cant = kilos o unidades
// Eventos que se usan:
//    conteo { id, tipo, k, quien, hora, partes: [{ lugar: 'tienda'|'otro', cant, ini, hora }], de?, debia? }   de = el conteo que completa, por contar en otro lugar · debia = lo que debía haber al guardar
//    borra  { id, tipo, k, ref, quien, hora }                                                                    ref = id del conteo equivocado

const red = (x) => +x.toFixed(3);
const sum = (xs) => red(xs.reduce((a, b) => a + b, 0));
/** Un conteo vale 8 días: la base manda las ventas de los últimos 9. */
const VENCE = 8 * 864e5;

/** Pasa las líneas de venta al producto que se cuenta. codigos: Map(código vendido -> [clave, factor]).
 *  Un pack de 6 baja 6. Lo que no está en la lista se ignora. Un ticket con dos líneas del mismo producto es una venta. */
function normaliza(lineas, codigos) {
  const m = new Map();
  for (const l of lineas) {
    const c = codigos.get(String(l.cod)); if (!c || !(l.cant > 0)) continue;
    const id = l.id + '|' + c[0], cant = red(l.cant * (l.peso ? 1 : c[1])), a = m.get(id);
    if (a) a.cant = red(a.cant + cant);
    else m.set(id, { id, k: c[0], cant, hora: l.hora, llego: l.llego ?? l.hora, anulado: l.anulado ?? null, horaSegura: l.horaSegura !== false });
  }
  return [...m.values()];
}

/** Junta lo guardado en dos celulares sin repetir ni perder nada. */
function une(...listas) {
  const m = new Map(); for (const e of listas.flat()) if (!m.has(e.id)) m.set(e.id, e);
  return [...m.values()];
}

/** Separa por producto una sola vez, para no recorrer todo en cada tarjeta. */
function porProducto(tickets, envios, eventos) {
  const t = new Map(), g = new Map(), c = new Map(), pon = (m, x) => { if (!m.has(x.k)) m.set(x.k, []); m.get(x.k).push(x); };
  const fuera = new Set(eventos.filter((x) => x.tipo === 'borra').map((x) => x.ref));
  for (const x of tickets) pon(t, x);
  for (const x of envios) if (x.id.startsWith('g-')) pon(g, x);
  for (const x of eventos) if (x.tipo === 'conteo' && !fuera.has(x.id)) pon(c, x);
  return (k) => ({ tickets: t.get(k) ?? [], envios: g.get(k) ?? [], conteos: c.get(k) ?? [] });
}

const conteo = (c) => { const p = c.partes.find((x) => x.lugar === 'tienda') ?? c.partes[0]; return { ...c, cant: sum(c.partes.map((x) => x.cant)), T: p.hora }; };
/** Lo que entró y salió después de una hora, en orden. */
function movimientos({ tickets, envios }, desde, hasta = Infinity) {
  const en = (x) => x.hora > desde && x.hora <= hasta;
  return [...envios.filter(en).map((x) => ({ tipo: 'envio', ref: x.id, cant: x.cant, cambio: x.cant, hora: x.hora })),
    ...tickets.filter((x) => en(x) && x.anulado == null).map((x) => ({ tipo: 'venta', ref: x.id, cant: x.cant, cambio: -x.cant, hora: x.hora }))]
    .sort((a, b) => a.hora - b.hora || (a.ref < b.ref ? -1 : 1));
}

/** Estado de un producto. d = porProducto(...)(clave) · ahora: para saber si el conteo ya venció · desde = la fuente trae todos los tickets a partir de esta hora.
 *  Devuelve { quedan, contado, vendido, llego, conteo, movs, conteos: [{ c, parte?, primero?, debia?, dif? }], vencido? }. quedan = null: sin contar. Puede salir menor que cero si se vendió más de lo contado. */
function estado(d, ahora = 0, desde = -Infinity) {
  const cs = d.conteos.map(conteo).sort((a, b) => a.hora - b.hora || (a.id < b.id ? -1 : 1)), v = cs.at(-1), por = new Map(cs.map((c) => [c.id, c])), siguen = new Set(cs.map((c) => c.de).filter(Boolean));
  // «hay más en otro lugar» completa el mismo conteo: se compara con el que había antes de los dos
  const conteos = cs.map((c, i) => {
    const suyos = new Set(); for (let x = c; x && !suyos.has(x.id); x = por.get(x.de)) suyos.add(x.id); const b = cs.slice(0, i).findLast((x) => !suyos.has(x.id)), parte = siguen.has(c.id) ? { parte: true } : {};
    if (!b) return { c, ...parte, primero: true };
    const debia = b.T >= desde && c.T - b.T <= VENCE ? red(b.cant + sum(movimientos(d, b.T, c.T).map((m) => m.cambio))) : c.debia;   // con las ventas a la vista se calcula; si ya no se leen, queda lo que se anotó al guardar
    return { c, ...parte, ...(debia === undefined ? {} : { debia, dif: red(c.cant - debia) || 0 }) };
  });
  const base = { quedan: null, contado: v?.cant ?? null, vendido: 0, llego: 0, conteo: v ?? null, movs: [], conteos };
  if (!v) return base; if (ahora - v.T > VENCE || v.T < desde) return { ...base, vencido: true };
  const movs = movimientos(d, v.T), total = (tipo) => sum(movs.filter((m) => m.tipo === tipo).map((m) => m.cant));
  return { ...base, movs, vendido: total('venta'), llego: total('envio'), quedan: red(v.cant + sum(movs.map((m) => m.cambio))) };
}

/** Cuánto debía haber en un conteo que todavía no se guarda. Vacío si no hay con qué comparar. */
const alGuardar = (d, ev, desde) => estado({ ...d, conteos: [...d.conteos, ev] }, ev.hora, desde).conteos.find((x) => x.c.id === ev.id).debia;

/** Las diferencias de un producto: cuántas veces faltó y cuánto suma; lo mismo con lo que sobró. */
function diferencias(e) {
  const xs = e.conteos.filter((x) => x.dif !== undefined && !x.parte), f = xs.filter((x) => x.dif < 0), s = xs.filter((x) => x.dif > 0);
  return { falto: f.length, faltaron: sum(f.map((x) => -x.dif)), sobro: s.length, sobraron: sum(s.map((x) => x.dif)) };
}

/** Lo que falta pedir. null = no se contó, no se sabe. */
function faltaPedir(p, e) {
  if (e.quedan === null) return null;
  const x = p.meta - Math.max(0, e.quedan);
  return x <= 0 ? 0 : red(Math.ceil(x / p.paso - 1e-9) * p.paso);
}
/** El nombre escrito siempre igual: sin tildes, en minúsculas y con guiones. */
const corto = (n) => String(n ?? '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-/, '').slice(0, 20).replace(/-$/, '');

return { red, VENCE, normaliza, une, porProducto, estado, alGuardar, diferencias, faltaPedir, corto };
})();
const J = (() => {
// LO QUE VE EL JEFE. Recibe lo que entrega la base y separa: no cuadra, cuadra, primer conteo y sin contar. No sabe de pantallas ni de zonas.
// La cuenta es la misma de quien cuenta (calculo.mjs): lo que había en el conteo anterior + envíos − ventas = lo que debía haber.
function resumen(D, C) {
  const de = C.porProducto(D.tickets, D.envios, D.eventos), dobles = guiasDobles(D.envios), g = { no: [], cuadra: [], primero: [], sin: [] }; let ultimo = null;
  for (const p of D.lista) {
    const d = de(p.k), e = C.estado(d, D.ahora, D.desde), x = e.conteos.at(-1), c = x?.c ?? null, r = { p, quedan: e.quedan, c, vencido: !!e.vencido };
    if (c && (!ultimo || c.hora > ultimo.hora)) ultimo = { quien: c.quien, hora: c.hora, producto: p.n };
    if (!c || e.vencido) { g.sin.push(r); continue; }
    if (x.dif === undefined) { g.primero.push(r); continue; }
    // de dónde sale lo que debía haber: el conteo anterior que no es parte de este mismo, y lo que se movió entre los dos
    const suyos = new Set(), por = new Map(e.conteos.map((y) => [y.c.id, y.c])); for (let y = c; y && !suyos.has(y.id); y = por.get(y.de)) suyos.add(y.id);
    const antes = e.conteos.slice(0, -1).findLast((y) => !suyos.has(y.c.id))?.c ?? null, entre = (y) => antes && y.hora > antes.T && y.hora <= c.T;
    const visto = !!antes && antes.T >= D.desde && c.T - antes.T <= C.VENCE, envios = visto ? d.envios.filter(entre) : [], ventas = visto ? d.tickets.filter((t) => entre(t) && t.anulado == null) : [];
    Object.assign(r, { debia: x.debia, dif: x.dif, antes, visto, envios, ventas: C.red(ventas.reduce((a, t) => a + t.cant, 0)), notas: [] });
    if (x.dif) {
      const n = new Set(), abiertas = (T) => d.envios.filter((y) => y.abrio < T && y.hora > T);
      if (abiertas(c.T).length || (antes && abiertas(antes.T).length)) n.add('Una guía estaba abierta mientras contaban. Puede explicar parte de la diferencia.');
      if (envios.some((y) => y.reabierta)) n.add('Hay una guía reabierta y sin cerrar.');
      if (envios.some((y) => y.sinMov)) n.add('Un envío no tiene la hora en que salió del almacén. Se usó la hora de la guía.');
      if (envios.some((y) => dobles.has(y.guia))) n.add('Hay dos guías iguales del almacén con menos de 2 horas entre ellas. Revise si es la misma entrega.');
      r.notas = [...n]; g.no.push(r);
    } else g.cuadra.push(r);
  }
  g.no.sort((a, b) => Math.abs(b.dif) - Math.abs(a.dif) || (a.p.n < b.p.n ? -1 : 1));
  return { ...g, total: D.lista.length, contados: D.lista.length - g.sin.length, ultimo };
}
/** Guías con los mismos productos y las mismas cantidades, a menos de 2 horas una de otra. No prueba nada: solo se marca. */
function guiasDobles(envios) {
  const g = new Map(); for (const e of envios) { const x = g.get(e.guia) ?? { hora: Infinity, l: new Map() }; x.hora = Math.min(x.hora, e.hora); x.l.set(e.k, +((x.l.get(e.k) ?? 0) + e.cant).toFixed(3)); g.set(e.guia, x); }
  const iguales = new Map(), r = new Set();
  for (const [id, x] of g) { const f = [...x.l].map(([k, c]) => k + '=' + c).sort().join('|'); if (!iguales.has(f)) iguales.set(f, []); iguales.get(f).push([x.hora, id]); }
  for (const xs of iguales.values()) { xs.sort((a, b) => a[0] - b[0]); for (let i = 1; i < xs.length; i++) if (xs[i][0] - xs[i - 1][0] < 72e5) { r.add(xs[i][1]); r.add(xs[i - 1][1]); } }
  return r;
}

return { resumen, guiasDobles };
})();
const Z = (() => {
// ZONA 1 Y ALMACÉN, para la pantalla del jefe. Solo ordena lo que entrega la base; no sabe de pantallas.
const MARCAS = { mientras: 'Hubo movimiento mientras contaban.', abierta: 'Está en una guía sin cerrar. No se sabe si ya se movió y no se aplicó.', sin_hora: 'No figura la hora en que se movió. Se usó la de su guía.', sumada: 'Sumaron a una guía que ya había salido antes de contar. Lo sumado no se aplicó.', tocada: 'Tocaron su guía después de contar. Vuelvan a contarlo y toquen «Corregir».', anulada: 'Su guía está anulada y no consta cuándo. Si fue después de contar, vuelvan a contarlo y toquen «Corregir».', tocada1: 'Tocaron su guía después de contar. Ese cambio no se aplicó.', anulada1: 'Su guía está anulada y no consta cuándo. Si fue después de contar, no se aplicó. Si ya lo contaron de nuevo, siga.', vieja: 'Llegó tarde un conteo de antes de quitarlo o de corregirlo, y se sumó. Revise quién contó.', dos_correcciones: 'Dos personas lo corrigieron a la vez. Vale la última.', vieja_sr: 'Llegó un conteo de antes de quitarlo, de algo sin registrar, y se sumó. Revise quién contó.', sueltas: 'Se movieron unidades sueltas y solo se contaron cajas. No se aplicó.', raro: 'Hay un movimiento de un tipo que no se conoce. No se aplicó.', compartido: 'Se movió un código que sirve para dos productos. No se aplicó.', dudosa: 'El celular tenía mal la hora. Se usó la de cuando llegó.', negativo: 'Salió más de lo que se contó. Quedó en 0.', sin_registrar: 'No está en el catálogo.', aparte: 'Se contó aparte, antes de entrar a la lista. No está sumado.' };
/** Zona 2: los tres grupos, en el orden en que salen. */
const GRUPOS = [['lista', 'Se sigue comprando'], ['dudoso', 'Dudosos'], ['otro', 'No debería haber']];
/** Zona 2: marca lo que está en una guía sin cerrar que no se sabe si ya salió. También en lo que cuadra: si salió, falta. No cambia ninguna cuenta. */
function marcaGuias(R, guias) {
  for (const r of [...R.no, ...R.cuadra]) if (guias.some(([k, , , abrio]) => k === r.p.k && abrio < r.c.T)) r.notas = [...(r.notas ?? []), 'Está en una guía del almacén sin cerrar. No se sabe si ya salió y no se sumó.'];
  return R;
}
/** Lo contado, lo que falta y lo que no está en el catálogo. */
function resumenHoja(D, cat) {
  const p = new Map(cat.productos.map(([k, n, u, f]) => [k, { k, n, u, f }])), m = new Map(), viejo = new Map((D.tarde ?? []).filter((x) => x[2]).map((x) => [x[1], x[2]]));
  for (const [k, c, n, quien, cant, veces, desde, hasta, dudosa, equipo, ultima] of D.partes) { const id = k !== null ? 'k|' + k : 'c|' + c, x = m.get(id) ?? { id, p: p.get(k) ?? { k, c, n: n ?? k, u: 'und', f: 1 }, sinRegistrar: k === null, total: 0, partes: [], hasta: 0 }; x.total = +(x.total + +cant).toFixed(3); x.partes.push({ quien, cant: +cant, veces, desde, hasta, equipo, ultima }); x.hasta = Math.max(x.hasta, hasta); x.dudosa ||= dudosa; m.set(id, x); }
  const de = (k, c) => m.get(k !== null ? 'k|' + k : 'c|' + c);
  for (const [k, c, quien, cant, hora, antes, vale, equipo, seq] of D.correcciones ?? []) { const x = de(k, c); if (x) (x.corr ??= []).push({ quien, cant: +cant, hora, antes: antes ?? [], vale, equipo, seq }); }
  for (const [k, c, a] of D.avisos ?? []) { const x = de(k, c); if (x) (x.avisos ??= []).push(MARCAS[a] ?? a); }
  const xs = [...m.values()].sort((a, b) => b.hasta - a.hasta), contados = xs.filter((x) => !x.sinRegistrar), ya = new Set(contados.map((x) => x.p.k));
  return { contados, sin: [...p.values()].filter((x) => !ya.has(x.k)).map((x) => ({ p: x })), registrar: xs.filter((x) => x.sinRegistrar), tarde: (D.tarde ?? []).map(([k, c, n, quien, tipo, cant, hora, recibida]) => ({ p: p.get(k) ?? { k, c, n: n ?? viejo.get(c) ?? k ?? c, u: 'und' }, quien, tipo, cant: +cant, hora, recibida })), total: p.size, ultimo: xs[0] ? { quien: xs[0].partes.reduce((a, b) => (b.hasta > a.hasta ? b : a)).quien, hora: xs[0].hasta } : null };
}

/** Una línea del corte, con nombres. cant = null es «Sin contar», nunca cero. */
const linea = ([producto, codigo, nombre, unidad, factor, contado, movido, cant, costo, costoDe, venta, quien, desde, marcas, grupo]) => ({ producto, codigo, nombre, unidad, factor: +factor, contado, movido, cant, costo, costoDe, venta, quien, desde, marcas: marcas ?? [], grupo: grupo ?? null });
/** Las filas del Excel y del PDF: los números van como números. */
function filas(lineas, hora, precios) {
  const cab = ['Producto', 'Código MOS', 'Unidad', 'Cantidad al corte', 'Contado', 'Se movió después de contar', ...(precios ? ['Costo', 'Origen del costo', 'Venta'] : []), 'Contó', 'Empezó a contar', 'Avisos'], n = (x) => (x === null || x === undefined ? '' : +x);
  return [cab, ...lineas.map((l) => [l.nombre, l.producto ?? 'Sin registrar: ' + l.codigo, l.unidad === 'kg' ? 'kg' : 'und', l.cant === null ? 'Sin contar' : +l.cant, n(l.contado), n(l.movido), ...(precios ? [n(l.costo), { registrado: 'Registrado', calculado: 'Calculado de otra presentación', falta: 'Falta' }[l.costoDe], n(l.venta)] : []), l.quien ?? '', l.desde ? hora(l.desde) : '', l.marcas.map((m) => MARCAS[m] ?? m).join(' ')])];
}

/** Zona 2, lo que no está en la lista, por grupo: lo contado y, de los dudosos, también lo que falta. aparte: se contó antes de entrar a la lista. */
function porGrupo(D, R, lista = []) {
  const suyos = new Set(D.correcciones ? lista.map((p) => String(p.c).trim().toUpperCase()) : []);
  const dud = new Map(D.z2.dud.map(([k, c, n]) => [k !== null ? 'k|' + k : 'c|' + c, n])), g = { dudoso: [], otro: [], aparte: [], faltan: [] }, ya = new Set();
  for (const x of [...R.contados, ...R.registrar].sort((a, b) => b.hasta - a.hasta)) { const l = !x.sinRegistrar && Object.hasOwn(D.z2.de, x.p.k); if (D.correcciones && (l || (x.sinRegistrar && suyos.has(x.p.c)))) continue; ya.add(x.id); g[l ? 'aparte' : dud.has(x.id) ? 'dudoso' : 'otro'].push(x); }
  for (const [id, n] of dud) if (!ya.has(id)) g.faltan.push(n); return g;
}
return { MARCAS, GRUPOS, porGrupo, marcaGuias, resumenHoja, linea, filas };
})();
const V = (() => {
// LA PANTALLA DEL JEFE, dentro de MOS. Se carga solo al abrirla. Todo lo que muestra viene de la base; aquí no hay productos, enlaces ni nombres.
// Con Zona 1 y Almacén. Las partes marcadas son del corte: mos-b4/hacer.mjs las quita y mos-c35/hacer.mjs las deja.
//   Conteos.abrir({ rpc, sesion, zona })      rpc(funcion, datos) -> respuesta o null si no hay conexión
const LLAVE = 'mos_conteos_llave';
const ESTILO = `#cnt{position:fixed;inset:0;z-index:45;background:#0b1220;color:#e2e8f0;overflow-y:auto;overscroll-behavior:contain;font:16px/1.4 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}#cnt *{box-sizing:border-box}#cnt button,#cnt input,#cnt select{font-family:inherit}#cnt p{margin:0}
#cnt .in{max-width:720px;margin:0 auto;padding:calc(12px + env(safe-area-inset-top)) 14px 90px}#cnt h1{font-size:20px;font-weight:700;color:#fff;margin:0}#cnt h2{font-size:15px;font-weight:700;color:#ffd700;margin:22px 0 8px}
#cnt header{display:flex;align-items:center;gap:10px}#cnt header h1{flex:1;min-width:0}#cnt .sub{color:#94a3b8;margin:6px 0;font-size:15px}
#cnt button,#cnt a.b{min-height:46px;padding:8px 14px;border-radius:12px;border:1px solid #334155;background:#1e293b;color:#e2e8f0;font-size:16px;text-align:center;display:inline-flex;align-items:center;justify-content:center;text-decoration:none}
#cnt button.pri{background:#ffd700;border-color:#ffd700;color:#1a1400;font-weight:700}#cnt button:disabled{opacity:.5}#cnt button.an{width:100%;margin-top:10px}
#cnt .f{display:block;width:100%;text-align:left;margin:0 0 8px;padding:12px;background:#131c2e;border-radius:12px;border:1px solid #243049}#cnt .f b{color:#fff;overflow-wrap:anywhere}#cnt .f .l{display:flex;gap:12px;justify-content:space-between;align-items:flex-start}
#cnt .d{white-space:nowrap;font-weight:700;font-size:17px}#cnt .fa{color:#fca5a5}#cnt .so{color:#fcd34d}#cnt .ok{color:#86efac}#cnt .nota{color:#fcd34d;font-size:14px;margin:6px 0 0}
#cnt ul{list-style:none;margin:0;padding:0}#cnt li.m{display:flex;gap:10px;padding:8px 0;border-top:1px solid #243049}#cnt li.m span{flex:1;min-width:0}#cnt .tabs{display:flex;flex-wrap:wrap;gap:8px;margin:14px 0}#cnt .tabs button{white-space:nowrap}#cnt .tabs [aria-pressed=true]{background:#ffd700;color:#1a1400;border-color:#ffd700;font-weight:700}
#cnt input,#cnt select{width:100%;min-height:50px;border-radius:12px;border:1px solid #475569;background:#0f172a;color:#fff;font-size:18px;padding:8px 12px;margin-top:6px}#cnt label{display:block;margin-top:14px}#cnt .err{color:#fca5a5;min-height:22px;margin:8px 0}#cnt .av{background:#3b2a0a;border:1px solid #a16207;border-radius:12px;padding:10px 12px;margin:10px 0}
#cnt .op{display:flex;gap:10px;align-items:center;padding:10px 0}#cnt .op input{width:22px;min-height:22px;margin:0;flex:none}#cnt .en{user-select:all;overflow-wrap:anywhere;background:#0f172a;border:1px dashed #475569;border-radius:12px;padding:12px}
#cnt .z{width:100%;min-height:78px;margin-top:12px;font-size:20px;font-weight:700;flex-direction:column}#cnt .z small{font-weight:400;font-size:15px;color:#94a3b8}#cnt .dos{display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-top:10px}#cnt .lk{background:none;border:0;color:#94a3b8;text-decoration:underline;width:100%;margin-top:14px}
${`#cntImp{display:none}@media print{body>*{display:none!important}body>#cntImp{display:block!important;color:#000;background:#fff;font:10pt Arial,sans-serif}#cntImp table{width:100%;border-collapse:collapse}#cntImp td,#cntImp th{border-bottom:1px solid #999;padding:3px 5px;text-align:left}#cntImp .n{text-align:right;white-space:nowrap}#cntImp thead{display:table-header-group}#cntImp tr{break-inside:avoid}}` + ''}`;
const h = (t) => String(t ?? '').replace(/[&<>"']/g, (c) => '&#' + c.charCodeAt(0) + ';'), LIMA = { timeZone: 'America/Lima' };
const FH = new Intl.DateTimeFormat('es-PE', { ...LIMA, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }), FD = new Intl.DateTimeFormat('en-CA', LIMA), FC = new Intl.DateTimeFormat('es-PE', { ...LIMA, day: '2-digit', month: '2-digit' });
const cuando = (t, ahora) => (FD.format(t) === FD.format(ahora) ? 'hoy' : FD.format(t) === FD.format(ahora - 864e5) ? 'ayer' : 'el ' + FC.format(t)) + ' a las ' + FH.format(t);
const cant = (n, p) => (Math.round(n * 1000) / 1000).toLocaleString('en-US', { maximumFractionDigits: 3 }) + (p.u === 'und' ? '' : ' ' + h(p.u));
const al = () => [...crypto.getRandomValues(new Uint8Array(32))].map((x) => x.toString(16).padStart(2, '0')).join('');
/** Cambia un PIN recién escrito por un permiso de 12 horas en este celular. El PIN no se guarda. */
async function permiso(rpc, idPersonal, pin, deposito = localStorage) {
  const llave = al(), r = await rpc('z2_conteo_jefe_entrar', { idPersonal, pin, llave }); if (r?.ok) deposito.setItem(LLAVE, JSON.stringify({ llave, de: idPersonal, hasta: Date.now() + r.horas * 36e5 })); return r;
}
const DICE = { APP_NO_AUTORIZADA: 'MOS no reconoció este celular. Cierre MOS y vuelva a entrar.', SIN_PERMISO: 'Esta pantalla no está disponible para su usuario.', PIN_MALO: 'Ese PIN no es. Pruebe otra vez.', FALTA_PAGINA: 'Falta poner la dirección de la página de conteo.', TRES: 'Ya hay 3 enlaces que sirven. Corte uno primero.', DATOS: 'Revise los datos.', CAMBIO: 'Alguien acaba de contar este producto. No se quitó nada. Revise la cantidad y toque otra vez.', RECONTARON: 'Ya volvieron a contar este producto. No se devolvió lo de antes.', YA_ABIERTO: 'Ese conteo ya estaba abierto.', YA_CERRADO: 'Ese conteo ya se cerró.', YA_NO: 'Eso ya no estaba. La lista se actualizó.', CONTO_OTRA_VEZ: 'Esa persona ya volvió a contar este producto. No se devolvió.', NADA_CONTADO: 'Todavía no hay nada contado.', RECIEN: 'Ya se hizo un corte hace menos de un minuto. Está en «Cortes».', NO_HAY: 'Ese corte no está.', APAGADO: 'Los precios todavía están apagados.', YA_ESTA: 'Ese corte ya está con la dueña.', RED: 'No hay conexión. Pruebe otra vez.' };
const dice = (r) => (r?.error === 'ESPERE' ? 'Demasiados intentos. Espere ' + r.minutos + (r.minutos === 1 ? ' minuto.' : ' minutos.') : DICE[r?.error] ?? 'No se pudo. Pruebe otra vez.');
const PEST = [['no', 'No cuadra'], ['cuadra', 'Cuadra'], ['primero', 'Primer conteo'], ['sin', 'Sin contar']], NOMBRES = { 'ZONA-02': 'Zona 2', 'ZONA-01': 'Zona 1', ALMACEN: 'Almacén' }, PESTH = [['contados', 'Contados'], ['sin', 'Sin contar'], ['registrar', 'Sin registrar'], ['tarde', 'Llegaron después']], soles = (x) => 'S/ ' + (+x).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 4 });

function crear({ C, J, Z, doc = document, deposito = localStorage, ventana = window }) {
  let raiz = null, op = null, D = null, R = null, guias = [], pest = 'no', sel = null, reloj = 0, vez = 0, en = '', aviso = '', nuevo = null, sacado = null, foco = null, donde = 0, cat = null, pesth = 'contados', busca = '', E = null, deshace = null, corte = null, armado = null, previo = null, vaciado = null, DF = null, RF = null, G = null, g2 = 'lista', gc = 'lista';
  const hD = () => (op.zona === 'ZONA-02' ? DF : D), hR = () => (op.zona === 'ZONA-02' ? RF : R);   // en Zona 2, lo de fuera de la lista va en su propia hoja
  const $ = (s) => raiz.querySelector(s), guardada = () => { try { const x = JSON.parse(deposito.getItem(LLAVE)); return x && x.de === op.sesion?.idPersonal && x.hasta > Date.now() ? x.llave : null; } catch { return null; } };
  const pide = async (fn, d) => { try { return (await op.rpc(fn, { llave: guardada(), zona: op.zona, ...d })) ?? { ok: false, error: 'RED' }; } catch { return { ok: false, error: 'RED' }; } };
  const pinta = (t) => { raiz.innerHTML = '<div class="in">' + t + '</div>'; }, cab = (t, b = '') => `<header><button data-a="atras" aria-label="Volver">←</button><h1>${h(t)}</h1>${b}</header>`;
  function pin(msg = '') {
    parar(); en = 'pin'; D = null; pinta(cab('Conteos') + `<p class="sub">Escriba su PIN de MOS. En este celular no se lo pide otra vez por 12 horas.</p><form><label>PIN<input id="cpin" type="password" inputmode="numeric" autocomplete="off" maxlength="20"></label><p class="err" role="alert">${h(msg)}</p><button class="pri an">Entrar</button></form>`); $('#cpin').focus();
  }
  async function entra() { const i = $('#cpin'), b = $('form button'), p = i.value; if (!p || b.disabled) return; b.disabled = true; let r; try { r = await permiso(op.rpc, op.sesion?.idPersonal, p, deposito); } catch { r = null; } if (en !== 'pin') return; i.value = ''; if (r?.ok) return lee(); pin(dice(r ?? { error: 'RED' })); }
  function parar() { ventana.clearTimeout(reloj); reloj = 0; }
  /** Se vuelve a leer cada minuto mientras está abierta y a la vista. Las ventas viajan solo si cambiaron. */
  async function lee() {
    parar(); if (!guardada()) return pin(); if (!op.zona) return inicio(); if (op.zona !== 'ZONA-02') return leeHoja(); const yo = ++vez; if (!D) { en = 'cargando'; pinta(cab('Conteos') + '<p class="sub">Leyendo…</p>'); }
    const [r, g, f] = await Promise.all([pide('z2_conteo_jefe_leer', { mt: D?.mt }), pide('z2_conteo_jefe_hoja', { que: 'guias' }), pide('z2_conteo_jefe_hoja', { que: 'ver', marca: cat?.marca })]); if (yo !== vez || !raiz) return; if (g.ok) guias = g.guias;
    if (f.ok && f.z2) { if (f.catalogo.productos) cat = f.catalogo; DF = f; RF = Z.resumenHoja(DF, cat); G = Z.porGrupo(DF, RF, r.ok ? r.lista : D?.lista); } else if (f.error === 'ZONA') { DF = RF = G = null; g2 = 'lista'; }
    if (r.ok) { D = { ...r, tickets: r.tickets ?? D.tickets }; R = Z.marcaGuias(J.resumen(D, C), guias); aviso = ''; if (en === 'cargando' || en === 'pin') en = 'lista'; if (en === 'lista' || en === 'producto') muestra(); else if (en === 'linea') pintaLinea(); }
    else if (r.error === 'PIN') { deposito.removeItem(LLAVE); return pin(); } else if (r.error !== 'RED') { D = null; en = 'no'; return pinta(cab('Conteos') + `<p class="av">${h(dice(r))}</p>`); }
    else if (!D) { en = 'no'; pinta(cab('Conteos') + `<p class="av">${h(DICE.RED)}</p><button class="pri an" data-a="leer">Probar otra vez</button>`); } else { aviso = 'Sin conexión. Datos ' + cuando(D.ahora, Date.now()) + '.'; if (en === 'lista') muestra(); }
    programa();
  }
  const programa = () => { parar(); reloj = ventana.setTimeout(() => (doc.visibilityState === 'hidden' ? programa() : lee()), 60000); };
  const difer = (r) => (r.dif === undefined ? '' : r.dif === 0 ? '<span class="d ok">Cuadra</span>' : r.dif < 0 ? `<span class="d fa">Faltan ${cant(-r.dif, r.p)}</span>` : `<span class="d so">Sobran ${cant(r.dif, r.p)}</span>`), quien = (c) => h(c.quien || 'Sin nombre') + ', ' + cuando(c.T ?? c.hora, D.ahora);
  function fila(r) {
    const t = !r.c ? '' : r.vencido ? `<p class="sub">Último conteo: ${cant(r.c.cant, r.p)}. ${quien(r.c)}. Ya pasó más de una semana.</p>` : `<p class="sub">${r.dif ? 'Debía haber ' + cant(r.debia, r.p) + '. ' : ''}Contó ${cant(r.c.cant, r.p)}. ${quien(r.c)}</p>`;
    return `<button class="f" data-k="${h(r.p.k)}"><span class="l"><b>${h(r.p.n)}</b>${difer(r)}</span>${t}${(r.notas ?? []).map((n) => `<p class="nota">${h(n)}</p>`).join('')}</button>`;
  }
  function muestra() {
    const y = raiz.scrollTop; if (op.zona !== 'ZONA-02') return pintaHoja(); if (en === 'producto') { const r = PEST.flatMap(([k]) => R[k]).find((x) => x.p.k === sel); if (r) { producto(r); raiz.scrollTop = y; return; } en = 'lista'; }
    const u = R.ultimo, n = R[pest]; if (G && g2 !== 'lista') return pintaGrupo(y);
    pinta(cab('Conteo ' + (NOMBRES[D.zona] ?? D.zona), '<button class="pri" data-a="enlaces">Enviar enlace</button>') + `<p class="sub">${R.contados} de ${R.total} contados${u ? '. Último: ' + h(u.quien || 'sin nombre') + ', ' + cuando(u.hora, D.ahora) : ''}</p>` + (aviso ? `<p class="av" role="status">${h(aviso)}</p>` : '') + (D.activo ? '' : '<p class="av">El conteo está apagado: por ahora nadie puede contar.</p>')
      + '<div class="dos"><button data-a="antes">Hacer corte</button><button data-a="cortes">Cortes</button></div>' + barraGrupos() + (G?.aparte.length ? '<h2>Contado aparte, antes de entrar a la lista</h2>' + G.aparte.map(filaFuera).join('') : '') + `<div class="tabs">${PEST.map(([k, t]) => `<button data-p="${k}" aria-pressed="${k === pest}">${t} (${R[k].length})</button>`).join('')}</div>` + (pest === 'primero' && n.length ? '<p class="sub">Todavía no hay un conteo anterior para comparar.</p>' : '') + (n.length ? n.map(fila).join('') : `<p class="sub">${pest === 'no' ? 'Todo lo contado cuadra.' : 'No hay productos aquí.'}</p>`) + (DF?.correcciones ? otraVez() : '')); rearma(); raiz.scrollTop = y;
  }
  const barraGrupos = () => (!G ? '' : `<div class="tabs" aria-label="Grupos">${Z.GRUPOS.map(([k, n]) => `<button data-g2="${k}" aria-pressed="${k === g2}">${n} (${k === 'lista' ? R.contados + ' de ' + R.total : k === 'dudoso' ? G.dudoso.length + ' de ' + (G.dudoso.length + G.faltan.length) : G.otro.length})</button>`).join('')}</div>`), filaFuera = (x) => { const p = pesth; pesth = 'contados'; const f = filaHoja(x); pesth = p; return f; };
  const otraVez = () => (DF?.hoja && !DF.hoja.cerrada && DF.partes.length ? `<button class="lk" data-a="otra">${DF.correcciones ? 'Empezar otro conteo' : 'Empezar otro conteo de lo que no está en la lista'}</button>` : '');
  /** El producto de la lista, en la hoja: de ahí salen quién contó, las correcciones y el botón para quitar. */
  const enHoja = (p) => (!DF?.correcciones ? [] : [...RF.contados, ...RF.registrar].filter((x) => (x.sinRegistrar ? x.p.c === String(p.c).trim().toUpperCase() : DF.z2.de[x.p.k]?.[0] === p.k)));
  /** Zona 2: los dudosos o lo que no debería haber. */
  function pintaGrupo(y) {
    const xs = G[g2], tarde = RF.tarde, vivo = DF.hoja && !DF.hoja.cerrada;
    pinta(cab('Conteo ' + NOMBRES['ZONA-02'], '<button class="pri" data-a="enlaces">Enviar enlace</button>') + (aviso ? `<p class="av" role="status">${h(aviso)}</p>` : '') + (D.activo ? '' : '<p class="av">El conteo está apagado: por ahora nadie puede contar.</p>') + '<div class="dos"><button data-a="antes">Hacer corte</button><button data-a="cortes">Cortes</button></div>' + barraGrupos()
      + (tarde.length ? `<p class="av">${tarde.length === 1 ? 'Llegó 1 anotación' : 'Llegaron ' + tarde.length + ' anotaciones'} de un conteo anterior. No están sumadas: ${tarde.slice(0, 20).map((x) => h(x.p.n) + ' (' + (x.tipo === 'borra' ? 'borró' : cant(x.cant, x.p)) + ', ' + h(x.quien) + ')').join(', ')}${tarde.length > 20 ? '…' : '.'}</p>` : '')
      + (xs.length ? xs.map(filaFuera).join('') : `<p class="sub">${g2 === 'dudoso' ? 'Todavía no se contó ninguno.' : 'No se encontró nada.'}</p>`) + (g2 === 'dudoso' && G.faltan.length ? `<h2>Sin contar (${G.faltan.length})</h2>` + G.faltan.map((n) => `<div class="f"><b>${h(n)}</b></div>`).join('') : '')
      + otraVez()); rearma(); raiz.scrollTop = y;
  }
  const quita = (r) => `<button class="an" data-quitar="${h(r.c.id)}">Quitar lo que contó ${h(r.c.quien || 'Sin nombre')}</button>`;
  /** Lo que se acaba de quitar, con «Deshacer» por 10 segundos. */
  const barra = () => { const d = deshace; if (aviso && (en === 'producto' || en === 'linea')) return `<p class="av" role="status">${h(aviso)}</p>`; if (!d || d.zona !== op.zona || d.sel !== sel || Date.now() > d.fin) return ''; return `<div class="av" role="status"><p>Se quitó lo de <b>${h(d.n)}</b>: ${d.cant}. No se borró: queda anotado.</p><button class="an" data-a="devolver">Deshacer</button></div>`; };
  const vuelveAPintar = () => { if (raiz && en === 'producto' && R) muestra(); else if (raiz && en === 'linea' && hR()) pintaLinea(); };
  /** Un toque quita. Lo quitado queda anulado en la base, con quién y cuándo. */
  async function quitar(que, d, b) {
    if (b.disabled) return; b.disabled = true; const zona = op.zona, s = sel, dato = que === 'devolver' ? deshace.d : d.d; if (que === 'devolver') deshace = null; const pon = (r) => { if (r.ok && que === 'quitar') { deshace = { ...d, zona, sel: s, fin: Date.now() + 1e4 }; ventana.setTimeout(vuelveAPintar, 10100); } };
    if (zona !== 'ZONA-02') return leeHoja(que, dato, pon);
    const r = await pide('z2_conteo_jefe_hoja', { que, ...dato }); if (!raiz || op.zona !== zona) return; if (r.error === 'PIN') { deposito.removeItem(LLAVE); return pin(); } pon(r); await lee(); if (!r.ok) { aviso = dice(r); vuelveAPintar(); aviso = ''; }
  }
  function producto(r) {
    const p = r.p, m = (t, x, v) => `<li class="m"><span>${x}${t ? `<br><small class="sub">${t}</small>` : ''}</span><b>${v}</b></li>`; let t = '';
    if (r.dif !== undefined) t = (r.visto ? '<h2>De dónde sale</h2><ul>' + m(quien(r.antes), 'Conteo anterior', cant(r.antes.partes.reduce((a, x) => a + x.cant, 0), p)) + r.envios.map((e) => m(cuando(e.hora, D.ahora), 'Envío del almacén', '+ ' + cant(e.cant, p))).join('') + (r.ventas ? m('', 'Ventas con ticket', '− ' + cant(r.ventas, p)) : '') : '<h2>De dónde sale</h2><p class="sub">El conteo anterior es de hace más de una semana. Se usa lo que el celular calculó al guardar.</p><ul>') + m('', 'Debía haber', cant(r.debia, p)) + m(quien(r.c), 'Contó', cant(r.c.cant, p)) + '</ul>' + (DF?.correcciones ? '' : quita(r));
    else t = r.c ? '<ul>' + m(quien(r.c), 'Contó', cant(r.c.cant, p)) + '</ul>' + (DF?.correcciones ? '' : quita(r)) : '<p class="sub">Todavía nadie lo contó.</p>';
    pinta(cab(p.n) + barra() + `<p style="margin:14px 0 0">${difer(r)}</p>` + (r.notas ?? []).map((n) => `<p class="av">${h(n)}</p>`).join('') + t + enHoja(p).map((x) => (x.avisos ?? []).map((a) => `<p class="nota">${h(a)}</p>`).join('') + (x.corr?.some((z) => z.vale) ? `<p class="sub">${corrige(x.corr.find((z) => z.vale), x.p)}</p>` : '') + `<button class="an" data-l="${h(x.id)}">Ver quién contó</button>`).join('') + (r.quedan === null ? '' : `<h2>Ahora</h2><p>Quedan <b>${cant(r.quedan, p)}</b>, según el último conteo, los envíos y las ventas.</p>`));
  }
  // ---- Las tres zonas
  function inicio() { op.zona = null; D = R = null; en = 'inicio'; pinta(cab('Conteos') + Object.entries(NOMBRES).map(([k, n]) => `<button class="z" data-z="${k}">${n}<small>Todo el catálogo</small></button>`).join('') + '<button class="z" data-a="valor">Precios pactados<small>Avance y enlace de la dueña</small></button>'); }
  async function leeHoja(que, d = {}, hecho = null) {
    parar(); const yo = ++vez; if (!D) { en = 'cargando'; pinta(cab('Conteo ' + NOMBRES[op.zona]) + '<p class="sub">Leyendo…</p>'); }
    const r = await pide('z2_conteo_jefe_hoja', { que, ...d, marca: cat?.marca }); if (!raiz) return; hecho?.(r); if (yo !== vez) return;
    if (r.ok) { if (r.catalogo.productos) cat = r.catalogo; D = r; R = Z.resumenHoja(D, cat); aviso = ''; if (en === 'cargando' || en === 'pin') en = 'lista'; if (en === 'lista') pintaHoja(); else if (en === 'linea') pintaLinea(); }
    else if (r.error === 'PIN') { deposito.removeItem(LLAVE); return pin(); } else if (r.error === 'APP_NO_AUTORIZADA' || r.error === 'SIN_PERMISO') { D = null; en = 'no'; return pinta(cab('Conteos') + `<p class="av">${h(dice(r))}</p>`); }
    else if (!D) { en = 'no'; pinta(cab('Conteos') + `<p class="av">${h(dice(r))}</p><button class="pri an" data-a="leer">Probar otra vez</button>`); } else { aviso = r.error === 'RED' ? 'Sin conexión. Datos ' + cuando(D.ahora, Date.now()) + '.' : dice(r); if (en === 'lista') pintaHoja(); else if (en === 'linea') { if (r.error === 'RED') pintaLinea(); else { const a = aviso; await leeHoja(); if (raiz && en === 'linea' && !aviso) { aviso = a; pintaLinea(); aviso = ''; } return; } } }
    programa();
  }
  const corrige = (z, p) => `<b>${h(z.quien)}</b> lo corrigió a ${cant(z.cant, p)}, ${cuando(z.hora, D.ahora)}. Antes ${z.antes.length ? 'había ' + cant(z.antes.reduce((a, y) => a + +y[1], 0), p) + ' (' + z.antes.map(([q, n]) => h(q) + ' ' + cant(+n, p)).join(', ') + ')' : 'no había nada'}.`;
  function filaHoja(x) {
    if (pesth === 'sin') return `<div class="f"><b>${h(x.p.n)}</b></div>`; if (pesth === 'tarde') return `<div class="f"><span class="l"><b>${h(x.p.n)}</b><span class="d">${x.tipo === 'borra' ? 'Borró' : cant(x.cant, x.p)}</span></span><p class="sub">${h(x.quien)}, contó ${cuando(x.hora, D.ahora)}. Llegó ${cuando(x.recibida, D.ahora)}.</p></div>`;
    return `<button class="f" data-l="${h(x.id)}"><span class="l"><b>${h(x.p.n)}</b><span class="d">${cant(x.total, x.p)}</span></span><p class="sub">${x.partes.map((y) => h(y.quien) + (x.partes.length > 1 ? ' ' + cant(y.cant, x.p) : '') + ', ' + cuando(y.hasta, D.ahora)).join('. ')}${x.sinRegistrar ? '. Código ' + h(x.p.c) : ''}${x.p.f !== 1 ? '. Cada uno trae ' + x.p.f : ''}</p>${x.dudosa ? `<p class="nota">${Z.MARCAS.dudosa}</p>` : ''}${(x.avisos ?? []).map((a) => `<p class="nota">${h(a)}</p>`).join('')}${x.corr?.some((z) => z.vale) ? `<p class="sub">${corrige(x.corr.find((z) => z.vale), x.p)}</p>` : ''}</button>`;
  }
  /** Un producto de Zona 1 o Almacén: quién contó cuánto, y lo que se quitó. */
  function pintaLinea() {
    const y = raiz.scrollTop, D = hD(), R = hR(), x = [...R.contados, ...R.registrar].find((z) => z.id === sel), vivo = D.hoja && !D.hoja.cerrada, q = (D.quitadas ?? []).filter((z) => (z[0] !== null ? 'k|' + z[0] : 'c|' + z[1]) === sel), k = sel.slice(2), f = cat.productos.find((z) => z[0] === k), p = x?.p ?? (sel[0] === 'k' && f ? { k, n: f[1], u: f[2], f: f[3] } : { n: q[0]?.[2] ?? k, u: 'und', f: 1 });
    pinta(cab(p.n) + barra() + `<p style="margin:14px 0 0">${x ? 'Contado: <b>' + cant(x.total, p) + '</b>' : '<b>Sin contar</b>'}</p>` + (p.f !== 1 ? `<p class="sub">Cada uno trae ${p.f}.</p>` : '') + (x ? '<h2>Quién contó</h2>' + x.partes.map((z) => `<div class="f l"><p><b>${h(z.quien)}</b>: ${cant(z.cant, p)}<br><span class="sub">${cuando(z.hasta, D.ahora)}</span></p>${vivo ? `<button data-quitar="${h(z.equipo)}" aria-label="Quitar lo que contó ${h(z.quien)}">Quitar</button>` : ''}</div>`).join('') : '')
      + (x?.avisos ?? []).map((a) => `<p class="av">${h(a)}</p>`).join('') + (x?.corr ? '<h2>Correcciones</h2>' + x.corr.map((z) => `<div class="f"><p>${corrige(z, p)}</p>${z.vale && vivo ? `<button class="an" data-corr="${z.seq}">Volver a lo de antes</button>` : z.vale ? '' : '<p class="sub">Después lo corrigieron otra vez.</p>'}</div>`).join('') : '')
      + (q.length ? '<h2>Se quitó</h2>' + q.map((z) => `<div class="f"><p><b>${h(z[3])}</b>: ${z[4] === null ? 'nada' : cant(+z[4], p)}</p><p class="sub">Lo quitó ${h(z[6])} ${cuando(z[5], D.ahora)}. No suma.</p></div>`).join('') : '')); raiz.scrollTop = y;
  }
  const listaHoja = () => { const q = busca.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().trim(), xs = R[pesth].filter((x) => !q || x.p.n.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().includes(q)); return (xs.slice(0, 100).map(filaHoja).join('') || `<p class="sub">${q ? 'No hay productos con ese nombre.' : 'No hay productos aquí.'}</p>`) + (xs.length > 100 ? `<p class="sub">Se ven 100 de ${xs.length}. Escriba un nombre para buscar.</p>` : ''); };
  function pintaHoja() {
    const y = raiz.scrollTop, o = D.hoja, vivo = o && !o.cerrada, u = R.ultimo, foco2 = doc.activeElement?.id === 'cbu';
    pinta(cab('Conteo ' + NOMBRES[op.zona], vivo ? '<button class="pri" data-a="enlaces">Enviar enlace</button>' : '') + (aviso ? `<p class="av" role="status">${h(aviso)}</p>` : '') + (D.activo ? '' : '<p class="av">El conteo está apagado: por ahora nadie puede contar.</p>')
      + (vivo ? `<p class="sub">Abierto ${cuando(o.abierta, D.ahora)}. ${R.contados.length} de ${R.total} contados${u ? '. Último: ' + h(u.quien) + ', ' + cuando(u.hora, D.ahora) : ''}</p>${'<div class="dos"><button data-a="antes">Hacer corte</button><button data-a="cortes">Cortes</button></div>' + ''}`
        : `<p class="sub">${o ? 'El último conteo se cerró ' + cuando(o.cerrada, D.ahora) + '.' : 'Todavía no se ha contado aquí.'}</p><button class="pri an" data-a="abrir">Abrir conteo nuevo</button>${'<button class="an" data-a="cortes">Cortes</button>' + ''}`)
      + (o ? `<div class="tabs">${PESTH.filter(([k]) => k === 'contados' || k === 'sin' || R[k].length).map(([k, t]) => `<button data-h="${k}" aria-pressed="${k === pesth}">${t} (${R[k].length})</button>`).join('')}</div><input id="cbu" type="search" placeholder="Buscar por nombre" aria-label="Buscar" value="${h(busca)}"><div id="cli" style="margin-top:12px">${listaHoja()}</div>` : '') + (vivo ? `<button class="lk" data-a="cerrar">${1 ? 'Cerrar sin hacer corte' : 'Cerrar conteo'}</button>` : ''));
    rearma(); raiz.scrollTop = y; if (foco2) { const i = $('#cbu'); i.focus(); i.setSelectionRange(busca.length, busca.length); }
  }
   // ---- El corte
  async function sigue(que, d = {}) { const yo = ++vez; parar(); pinta(cab('Corte') + '<p class="sub">Leyendo…</p>'); const r = await pide('z2_conteo_jefe_corte', { que, ...d }); if (yo !== vez || !raiz) return null; if (r.error === 'PIN') { deposito.removeItem(LLAVE); pin(); return null; } if (!r.ok) { pinta(cab('Corte') + `<p class="av">${h(dice(r))}</p>`); return null; } return r; }
  /** En Zona 1 y Almacén contar otra vez suma. Por eso estos avisos llevan un botón por producto; en Zona 2 contar reemplaza y basta el texto. */
  const RECUENTA = ['sumada', 'tocada', 'anulada', 'vieja'], de1 = (m, l) => ((op.zona !== 'ZONA-02' || (l?.grupo && l.grupo !== 'lista')) && Z.MARCAS[m + '1'] ? m + '1' : m);
  const recontar = (r) => (!r.recontar?.length ? '' : '<h2>Para volver a contar</h2><p class="sub">El botón quita lo que contaron todos los celulares de ese producto. Queda «Sin contar» y lo cuentan de cero.</p>' + r.recontar.slice(0, 100).map(([k, n, u, c, ms, , q]) => `<div class="f"><span class="l"><b>${h(n)}</b><span class="d">${cant(+c, { u })}</span></span><p class="nota">${RECUENTA.filter((m) => ms.includes(m)).map((m) => h(Z.MARCAS[de1(m)])).join(' ')}${ms.includes('vieja') ? ' Contó ' + h(q) + '. Para quitar solo a uno, abra el producto en la lista de conteos.' : ''}</p><button class="an" data-vaciar="${h(k)}" aria-label="Volver a contar ${h(n)}">Volver a contar</button></div>`).join('') + (r.recontar.length > 100 ? `<p class="sub">Se ven 100 de ${r.recontar.length}.</p>` : ''));
  const barraTodo = () => { const d = vaciado; return !d || d.zona !== op.zona || Date.now() > d.fin ? '' : `<div class="av" role="status"><p><b>${h(d.n)}</b> quedó sin contar. Pida que lo cuenten otra vez. No se borró: queda anotado.</p><button class="an" data-a="devolverTodo">Deshacer</button></div>`; };
  async function antes() { en = 'corte'; previo = null; const r = await sigue('antes', { id: D.hoja?.id }); if (r) { previo = r; pintaAntes(); } }
  /** Quita, o devuelve, lo que todos contaron de un producto, y vuelve a leer sin salir de la pantalla. */
  async function vaciar(que, d) {
    const yo = ++vez, zona = op.zona, id = D.hoja?.id, sigo = () => yo === vez && raiz && en === 'corte'; for (const b of raiz.querySelectorAll('button:not([data-a=atras])')) b.disabled = true;
    const r = await pide('z2_conteo_jefe_corte', { que, id, k: d.k, marca: cat?.marca, ...(que === 'vaciar' ? { hasta: d.hasta } : { partes: d.partes }) }); if (!sigo()) return;
    if (r.error === 'PIN') { deposito.removeItem(LLAVE); return pin(); } if (r.error === 'RED') return pintaAntes(dice(r));
    vaciado = r.ok && que === 'vaciar' ? { ...d, zona, partes: r.partes, fin: Date.now() + 1e4 } : null; if (vaciado) ventana.setTimeout(() => { if (raiz && en === 'corte' && previo) pintaAntes(); }, 10100);
    const n = await pide('z2_conteo_jefe_corte', { que: 'antes', id }); if (!sigo()) return; if (n.error === 'PIN') { deposito.removeItem(LLAVE); return pin(); }
    if (n.ok) previo = n; else if (n.error !== 'RED') { previo = null; return pinta(cab('Corte') + `<p class="av">${h(dice(n))}</p>`); }
    pintaAntes(!r.ok ? dice(r) : n.ok ? '' : dice(n));
  }
  function pintaAntes(msg = '') {
    const r = previo, y = raiz.scrollTop, z2 = op.zona === 'ZONA-02', av = Object.entries(r.avisos).filter(([k]) => z2 || !RECUENTA.includes(k));
    pinta(cab('Corte de ' + NOMBRES[op.zona]) + (msg ? `<p class="av" role="alert">${h(msg)}</p>` : '') + barraTodo() + (r.grupos ? '<ul style="margin-top:14px">' + Z.GRUPOS.map(([k, n]) => { const [si, no] = r.grupos[k] ?? [0, 0]; return `<li class="m"><span>${n}</span><b>${k === 'otro' ? si + (si === 1 ? ' encontrado' : ' encontrados') : si + ' de ' + (si + no)}</b></li>`; }).join('') + '</ul>' : `<p style="margin:14px 0 0"><b>${r.contados}</b> ${r.contados === 1 ? 'producto contado' : 'productos contados'}.</p>`) + (r.sinContar ? `<p class="av"><b>${r.sinContar} sin contar.</b> En la lista saldrán como «Sin contar», no como 0.</p>` : '') + (r.proveedorAbiertas ? `<p class="av"><b>${r.proveedorAbiertas === 1 ? 'Hay 1 ingreso de proveedor sin cerrar.' : 'Hay ' + r.proveedorAbiertas + ' ingresos de proveedor sin cerrar.'}</b> Ciérrenlos antes del corte. Si siguieron escaneando algo ya contado, saldrá abajo con su botón.</p>` : '') + (r.sinRegistrar ? `<p class="av">${r.sinRegistrar === 1 ? '1 no está' : r.sinRegistrar + ' no están'} en el catálogo. Salen aparte, con el nombre que escribieron.</p>` : '') + av.map(([k, n]) => `<p class="av">${n === 1 ? '1 producto' : n + ' productos'}: ${h(Z.MARCAS[k] ?? k)}</p>`).join('') + recontar(r)
      + (r.equipos.length ? '<h2>Celulares que contaron</h2><p class="sub">Si uno no se conecta hace rato, puede tener conteos sin subir. Pídale que abra la página con internet antes de cortar.</p><ul>' + r.equipos.map((x) => `<li class="m"><span>${h(x.n)}${x.subio === false ? '<br><span class="sub">Entró a esta zona y no ha subido nada en este conteo.</span>' : ''}</span><b>${x.visto ? cuando(x.visto, r.hora) : 'nunca'}</b></li>`).join('') + '</ul>' : '')
      + `<p class="sub" style="margin-top:16px">La lista queda fija con la hora de ahora y ya no se puede cambiar. ${z2 ? 'La Zona 2 sigue abierta y lo que cuenten se suma a esto. Para el próximo conteo, toque «Empezar otro conteo».' : 'El conteo se cierra. Lo que llegue después se guarda aparte.'}</p><button class="pri an" data-a="cortar">Hacer el corte</button>`); raiz.scrollTop = msg || Date.now() - (vaciado?.fin ?? 0) < -9000 ? 0 : y;   // lo que acaba de pasar se dice arriba
  }
  async function cortar() { previo = null; pc = 'si'; gc = 'lista'; const r = await sigue('hacer', { id: D.hoja?.id }); if (r) { avanza(); verCorte(r.id); } }   // un paso más: «atrás» muestra los cortes, después la zona. Sin esto, desde las zonas salía de MOS
  async function cortes() { en = 'corte'; const r = await sigue('lista'); if (!r) return; pinta(cab('Cortes de ' + NOMBRES[op.zona]) + '<div style="margin-top:14px">' + (r.cortes.map((x) => `<button class="f" data-corte="${x.id}"><b>${cuando(x.hora, Date.now())}</b><p class="sub">Lo hizo ${h(x.hizo)}. ${x.contados} contados, ${x.sinContar} sin contar.</p></button>`).join('') || '<p class="sub">Todavía no hay cortes.</p>') + '</div>'); }
  async function verCorte(id) { en = 'corte'; const r = await sigue('ver', { id }); if (!r) return; corte = { ...r.corte, lineas: r.lineas.map(Z.linea).map((l) => ({ ...l, marcas: l.marcas.map((m) => de1(m, l)) })), tarde: r.tarde }; pintaCorte(); raiz.scrollTop = 0; }
  const cuantoCosta = (l) => (l.costoDe === 'falta' ? 'Costo: falta' : 'Costo ' + soles(l.costo) + (l.costoDe === 'calculado' ? ' (calculado)' : '')) + ' · ' + (l.venta === null ? 'Venta: falta' : 'Venta ' + soles(l.venta)), PC = [['si', 'Contados', (l) => l.cant !== null], ['no', 'Sin contar', (l) => l.cant === null], ['ojo', 'Con aviso', (l) => l.marcas.length > 0]]; let pc = 'si';
  function pintaCorte() {
    const k = corte, hayG = k.lineas.some((l) => l.grupo), de = hayG ? k.lineas.filter((l) => l.grupo === gc) : k.lineas, xs = de.filter(PC.find((x) => x[0] === pc)[2]);
    pinta(cab('Corte de ' + NOMBRES[k.zona]) + `<p class="sub">${cuando(k.hora, Date.now())}. Lo hizo ${h(k.hizo)}.</p><div class="dos"><button class="pri" data-a="excel">Excel</button><button class="pri" data-a="pdf">PDF o imprimir</button></div>${k.precios ? `<button class="an" data-pasar="${k.id}">Pasar a la dueña</button>` : ''}<p class="err" role="alert" id="cex"></p>` + (k.tarde.length ? `<p class="av">${k.tarde.length === 1 ? 'Llegó 1 anotación' : 'Llegaron ' + k.tarde.length + ' anotaciones'} después del corte. No cambian esta lista: ${k.tarde.slice(0, 20).map((x) => h(x[2] ?? x[0] ?? x[1]) + ' (' + (x[4] === 'borra' ? 'borró' : +x[5]) + ', ' + h(x[3]) + ')').join(', ')}${k.tarde.length > 20 ? '…' : '.'}</p>` : '')
      + (hayG ? `<div class="tabs" aria-label="Grupos">${Z.GRUPOS.map(([c, t]) => `<button data-gc="${c}" aria-pressed="${c === gc}">${t} (${k.lineas.filter((l) => l.grupo === c).length})</button>`).join('')}</div>` : '') + `<div class="tabs">${PC.map(([c, t, f]) => `<button data-pc="${c}" aria-pressed="${c === pc}">${t} (${de.filter(f).length})</button>`).join('')}</div>` + xs.slice(0, 200).map((l) => `<div class="f"><span class="l"><b>${h(l.nombre)}</b><span class="d">${l.cant === null ? 'Sin contar' : cant(l.cant, { u: l.unidad })}</span></span>${k.precios ? `<p class="sub">${cuantoCosta(l)}</p>` : ''}${l.cant !== null && +l.movido ? `<p class="sub">Contó ${h(l.quien)}: ${cant(l.contado, { u: l.unidad })}. Después ${l.movido > 0 ? 'entraron' : 'salieron'} ${cant(Math.abs(l.movido), { u: l.unidad })}.</p>` : ''}${l.marcas.map((m) => `<p class="nota">${h(Z.MARCAS[m] ?? m)}</p>`).join('')}</div>`).join('') + (xs.length > 200 ? `<p class="sub">Se ven 200 de ${xs.length}. El Excel y el PDF los traen todos.</p>` : xs.length ? '' : '<p class="sub">No hay productos aquí.</p>'));
  }
  /** Un corte de Zona 2 sale separado por grupo; los demás, y los de antes, en una sola parte. */
  const partes = () => (corte.lineas.some((l) => l.grupo) ? Z.GRUPOS.map(([k, n]) => { const xs = corte.lineas.filter((l) => l.grupo === k), si = xs.filter((l) => l.cant !== null).length; return { n, xs, dice: k === 'otro' ? (si ? si + (si === 1 ? ' encontrado' : ' encontrados') : 'No se encontró nada') : si + ' contados, ' + (xs.length - si) + ' sin contar' }; }) : [{ n: 'Corte', xs: corte.lineas, dice: '' }]);
  const titulo = () => 'Corte de ' + NOMBRES[corte.zona] + ', ' + new Intl.DateTimeFormat('es-PE', { timeZone: 'America/Lima', day: '2-digit', month: '2-digit', year: 'numeric' }).format(corte.hora) + ' ' + FH.format(corte.hora), archivo = () => 'Corte_' + NOMBRES[corte.zona].replace(' ', '_').replace('é', 'e') + '_' + FD.format(corte.hora) + '_' + FH.format(corte.hora).replace(':', '');
  function excel() { const X = ventana.XLSX; if (!X?.utils) { $('#cex').textContent = 'El Excel todavía está cargando. Pruebe otra vez en un momento.'; return; } const wb = X.utils.book_new(); for (const g of partes()) { const ws = X.utils.aoa_to_sheet([[titulo() + '. Lo hizo ' + corte.hizo], g.dice ? [g.n + ': ' + g.dice] : [], ...Z.filas(g.xs, (t) => FD.format(t) + ' ' + FH.format(t), corte.precios)]); ws['!cols'] = [44, 18, 8, 16, 10, 14, ...(corte.precios ? [10, 24, 10] : []), 18, 18, 50].map((wch) => ({ wch })); X.utils.book_append_sheet(wb, ws, g.n); } X.writeFile(wb, archivo() + '.xlsx'); }
  /** El PDF sale por la impresión del celular: «Guardar como PDF». */
  function pdf() { doc.getElementById('cntImp')?.remove(); const d = doc.createElement('div'), t = doc.title; d.id = 'cntImp'; const nn = (x) => (x === null ? '' : (+x).toLocaleString('en-US', { maximumFractionDigits: 4 })); d.innerHTML = `<h1 style="font-size:14pt">${h(titulo())}</h1><p>Lo hizo ${h(corte.hizo)}. ${corte.contados} contados, ${corte.sinContar} sin contar.</p>${partes().map((g) => `${g.dice ? `<h2 style="font-size:12pt;margin:14pt 0 4pt">${h(g.n)}: ${h(g.dice)}</h2>` : ''}${!g.xs.length ? '' : `<table><thead><tr><th>Producto</th><th class="n">Cantidad</th>${corte.precios ? '<th class="n">Costo</th><th class="n">Venta</th>' : ''}<th>Contó</th></tr></thead><tbody>${g.xs.map((l) => `<tr><td>${h(l.nombre)}${l.codigo ? ' (sin registrar)' : ''}</td><td class="n">${l.cant === null ? 'Sin contar' : cant(l.cant, { u: l.unidad })}</td>${corte.precios ? `<td class="n">${l.costoDe === 'falta' ? 'Falta' : nn(l.costo) + (l.costoDe === 'calculado' ? ' *' : '')}</td><td class="n">${l.venta === null ? 'Falta' : nn(l.venta)}</td>` : ''}<td>${h(l.quien)}</td></tr>`).join('')}</tbody></table>`}`).join('')}${corte.precios ? '<p>* Costo calculado desde otra presentación.</p>' : ''}`; doc.body.appendChild(d); doc.title = archivo(); const fin = () => { d.remove(); doc.title = t; ventana.removeEventListener('afterprint', fin); }; ventana.addEventListener('afterprint', fin); ventana.print(); }
  // ---- Los precios de la dueña: pasarle un corte, su enlace y cuánto le falta. Los precios los pone ella en su página
  let V1 = { zonas: [], enlaces: [] };
  async function pideValor(d) { const yo = ++vez; parar(); const r = await pide('z2_conteo_jefe_valor', d); if (yo !== vez || !raiz) return null; if (r.error === 'PIN') { deposito.removeItem(LLAVE); pin(); return null; } return r; }
  async function valor(msg = '') { en = 'valor'; pinta(cab('Precios pactados') + '<p class="sub">Leyendo…</p>'); const r = await pideValor({ que: 'ver' }); if (!r) return; if (!r.ok) return pinta(cab('Precios pactados') + `<p class="av">${h(dice(r))}</p>`); V1 = r; pintaValor(msg); raiz.scrollTop = 0; }
  function pintaValor(msg = '') {
    const e = V1.enlaces[0];
    pinta(cab('Precios pactados') + (msg ? `<p class="av" role="status">${h(msg)}</p>` : '') + '<div style="margin-top:14px">' + (V1.zonas.length ? V1.zonas.map((x) => `<div class="f"><span class="l"><b>${NOMBRES[x.zona]}</b><span class="d">${soles(x.total)}</span></span><p class="sub">${x.faltan ? (x.faltan === 1 ? 'Falta 1 de ' : 'Faltan ' + x.faltan + ' de ') + x.contados : 'Todos con precio'}${x.ultimo ? '. Último cambio ' + cuando(x.ultimo, Date.now()) : ''}</p></div>`).join('') : '<p class="sub">Abra un corte y toque «Pasar a la dueña».</p>') + '</div>'
      + '<h2>Enlace de la dueña</h2>' + (nuevo ? `<p class="en">${h(nuevo)}</p><p class="sub">Se muestra solo esta vez. Quien lo abra ve los costos: envíelo solo a ella.</p><a class="b" style="width:100%;margin-top:10px;background:#16a34a;border-color:#16a34a;color:#fff" target="_blank" rel="noopener noreferrer" href="https://wa.me/?text=${encodeURIComponent('Enlace para poner los precios: ' + nuevo)}">Enviar por WhatsApp</a><button class="an" data-a="copiar">Copiar</button>` : '')
      + (e ? `<div class="f" style="margin-top:12px"><p>Sirve hasta ${cuando(e.vence, Date.now())}. ${e.aparatos} de ${e.maximo} aparatos.</p><p class="sub">${e.visto ? 'Lo usaron ' + cuando(e.visto, Date.now()) + '.' : 'Todavía no lo abren.'}</p>${nuevo ? '' : '<button data-a="crearValor">Cambiar enlace</button> '}<button data-apagar="${e.id}">Apagar enlace</button></div>` : '<p class="sub">Ninguno sirve ahora.</p><button class="pri an" data-a="crearValor">Crear enlace</button>'));
  }
  async function pasar(id) { const r = await pideValor({ que: 'pasar', id }); if (!r) return; if (!r.ok && r.error !== 'YA_ESTA') { pintaCorte(); $('#cex').textContent = dice(r); return; } avanza(); nuevo = null; valor(r.ok ? NOMBRES[r.zona] + ' ya está con la dueña.' + (r.vinieron ? ` ${r.vinieron === 1 ? '1 precio vino puesto' : r.vinieron + ' precios vinieron puestos'}.` : '') : dice(r)); }
  async function enlaceValor(d, b) { if (b.disabled) return; b.disabled = true; const r = await pideValor(d); if (!r) return; if (!r.ok) return pintaValor(dice(r)); nuevo = r.enlace ?? null; valor(d.que === 'cortar' ? 'El enlace ya no sirve. Los precios siguen guardados.' : ''); }
  async function traeEnlaces() { const x = await pide('z2_conteo_jefe_hoja', { que: 'enlaces' }); if (!raiz || en !== 'enlaces') return false; if (x.ok) { E = x; return true; } if (x.error === 'PIN') { deposito.removeItem(LLAVE); pin(); } else if (!E) pinta(cab('Enviar enlace') + `<p class="av">${h(dice(x))}</p>`); return false; }
  /** Los enlaces y los celulares son solo los de esta zona. */
  async function enlacesDe() { en = 'enlaces'; E = null; pinta(cab('Enviar enlace') + '<p class="sub">Leyendo…</p>'); if (await traeEnlaces()) { enlaces(); raiz.scrollTop = 0; } }
  /** Sacar vale para ese celular y ese nombre. Otro navegador con otro nombre podría entrar: se dice, y se ofrece cortar el enlace ahí mismo. */
  const salio = () => { if (!sacado) return ''; const l = E.enlaces.some((x) => x.id === sacado.enlace); return `<div class="av" role="status"><p><b>${h(sacado.n)}</b> ya no puede entrar${l ? ' con este enlace. Con otro navegador y otro nombre, sí podría.' : '.'}</p>${l ? '<p>Si otra persona se llama igual, que escriba también su apellido.</p>' : ''}${l ? `<button class="an" data-cortar="${h(sacado.enlace)}" data-si-dice="Sí, cortar. Salen todos">Cortar el enlace</button>` : ''}</div>`; };
  function enlaces(msg = '') {
    en = 'enlaces'; const v = E.enlaces, q = E.equipos;
    pinta(cab('Enviar enlace') + `<p class="sub">Este enlace es para <b>${NOMBRES[op.zona]}</b>.</p>` + salio() + (nuevo ? `<h2>Enlace listo</h2><p class="en">${h(nuevo)}</p><p class="sub">Se muestra solo esta vez. Quien lo abra escribe su nombre y empieza a contar.</p><a class="b" style="width:100%;margin-top:10px;background:#16a34a;border-color:#16a34a;color:#fff" target="_blank" rel="noopener noreferrer" href="https://wa.me/?text=${encodeURIComponent('Enlace para contar en ' + NOMBRES[op.zona] + ': ' + nuevo)}">Enviar por WhatsApp</a><button class="an" data-a="copiar">Copiar</button>`
      : `<form><label>Cuántos días sirve<select id="cdi"><option>1</option><option>7</option><option selected>14</option><option>30</option></select></label><label>Cuántos celulares<select id="cma"><option>1</option><option>3</option><option selected>6</option><option>10</option><option>20</option></select></label>${v.length ? '<label class="op"><input type="checkbox" id="cco">Cortar los enlaces anteriores</label>' : ''}<p class="err" role="alert">${h(msg)}</p><button class="pri an">Crear enlace</button></form>`)
      + `<h2>Enlaces que sirven (${v.length})</h2>` + (v.length ? v.map((x) => { const n = x.usados; return `<div class="f"><p>Creado ${cuando(x.creado, E.ahora)}. ${n} de ${x.maximo} celulares.</p><p class="sub">Vence ${cuando(x.vence, E.ahora)}</p><button data-cortar="${x.id}">Cortar</button></div>`; }).join('') : '<p class="sub">Ninguno.</p>')
      + `<h2>Celulares (${q.length})</h2>` + (q.length ? q.map((x) => `<div class="f l"><p><b>${h(x.n)}</b><br><span class="sub">Visto ${x.visto ? cuando(x.visto, E.ahora) : 'nunca'}</span></p><button data-sacar="${x.id}"${x.zonas.length > 1 ? ` data-si-dice="Sí, sacar de ${h(x.zonas.map((z) => NOMBRES[z]).join(', ').replace(/, ([^,]*)$/, ' y $1'))}"` : ''}>Sacar</button></div>`).join('') : '<p class="sub">Ninguno.</p>') + '<p class="sub">Si corta un enlace o saca un celular, lo que tenga sin subir queda en ese celular. Sube cuando entre con un enlace nuevo de esta zona, y sigue siendo suyo.</p>');
  }
  async function cambia(d, boton) {
    if (boton.disabled) return; boton.disabled = true; const r = await pide('z2_conteo_jefe_enlace', d);
    if (!raiz || en !== 'enlaces') return; if (r.error === 'PIN') { deposito.removeItem(LLAVE); return pin(); } if (!r.ok) return enlaces(dice(r));
    if (r.enlace) nuevo = r.enlace; sacado = d.que === 'celular' ? E.equipos.find((y) => String(y.id) === String(d.id)) ?? null : null; if (!(await traeEnlaces())) return; enlaces(); raiz.scrollTop = 0;
  }
  /** Cortar y sacar piden un segundo toque en el mismo botón. */
  /** El segundo toque. La pantalla se vuelve a dibujar sola cada rato: lo ya tocado una vez se conserva 10 segundos, solo en esa zona. */
  const deQue = (b) => op.zona + '|' + (b.dataset.a ?? b.dataset.cortar ?? b.dataset.sacar ?? b.dataset.apagar), arma = (b, t) => { b.dataset.si = 1; b.textContent = t; }, seguro = (b, t) => { if (b.dataset.si) { armado = null; return true; } arma(b, t); armado = { que: deQue(b), t, en: Date.now() }; return false; };
  const rearma = () => { if (!armado) return; const b = Date.now() - armado.en < 1e4 && [...raiz.querySelectorAll('[data-a],[data-cortar],[data-sacar]')].find((x) => deQue(x) === armado.que); if (b) arma(b, armado.t); else armado = null; };
  function atras() { if (en === 'valor') { nuevo = null; vez++; if (corte) { en = 'corte'; pintaCorte(); raiz.scrollTop = 0; } else inicio(); } else if (en === 'corte' && corte) { corte = null; cortes(); } else if (en === 'producto' || en === 'linea' || en === 'enlaces' || en === 'corte') { en = 'lista'; nuevo = null; corte = null;  vez++; if (D) { muestra(); lee(); } else lee(); raiz.scrollTop = donde; } else if (op.zona && en !== 'pin') { vez++; parar(); busca = ''; pesth = 'contados'; inicio(); } else cerrar(); }
  async function toca(e) {
    const b = e.target.closest('button'); if (!b) return; const d = b.dataset; if (en === 'lista') donde = raiz.scrollTop;   // para volver al mismo lugar de la lista
    if (d.a === 'atras') ventana.history.state?.conteos ? ventana.history.back() : atras(); else if (d.a === 'leer') lee(); else if (d.a === 'valor') { avanza(); corte = null; nuevo = null; valor(); } else if (d.pasar) { if (!b.disabled) { b.disabled = true; pasar(d.pasar); } } else if (d.a === 'crearValor') { if (!V1.enlaces.length || seguro(b, 'Sí, cambiar. El de ahora deja de servir')) enlaceValor({ que: 'crear' }, b); } else if (d.apagar) { if (seguro(b, 'Sí, apagar')) enlaceValor({ que: 'cortar', id: d.apagar }, b); } else if (d.a === 'enlaces') { avanza(); nuevo = sacado = null; enlacesDe(); } else if (d.z) { avanza(); op.zona = d.z; D = null; lee(); raiz.scrollTop = 0; } else if (d.h) { pesth = d.h; pintaHoja(); } else if (d.l) { avanza(); sel = d.l; en = 'linea'; aviso = ''; pintaLinea(); raiz.scrollTop = 0; }
    else if (d.vaciar) { const x = previo?.recontar.find((z) => z[0] === d.vaciar); if (x) vaciar('vaciar', { k: x[0], n: x[1], hasta: x[5] }); } else if (d.a === 'devolverTodo') { if (vaciado) vaciar('devolver', vaciado); }
    else if (d.corr) { const x = [...hR().contados, ...hR().registrar].find((z) => z.id === sel), y = x?.corr?.find((z) => String(z.seq) === d.corr); if (y) quitar('quitar', { d: { id: hD().hoja.id, equipo: y.equipo, hasta: y.seq, [x.sinRegistrar ? 'c' : 'k']: x.p[x.sinRegistrar ? 'c' : 'k'] }, n: y.quien, cant: 'corrección a ' + cant(y.cant, x.p) }, b); }
    else if (d.a === 'devolver') { if (deshace) quitar('devolver', null, b); } else if (d.quitar) { const r = en === 'producto' && PEST.flatMap(([k]) => R[k]).find((x) => x.p.k === sel); if (r) quitar('quitar', { d: { ref: d.quitar }, n: r.c.quien || 'Sin nombre', cant: cant(r.c.cant, r.p) }, b); else if (en === 'linea') { const x = [...hR().contados, ...hR().registrar].find((z) => z.id === sel), y = x?.partes.find((z) => String(z.equipo) === d.quitar); if (y) quitar('quitar', { d: { id: hD().hoja.id, equipo: y.equipo, hasta: y.ultima, [x.sinRegistrar ? 'c' : 'k']: x.p[x.sinRegistrar ? 'c' : 'k'] }, n: y.quien, cant: cant(y.cant, x.p) }, b); } } else if (d.pc) { pc = d.pc; pintaCorte(); } else if (d.gc) { gc = d.gc; pc = corte.lineas.some((l) => l.grupo === gc && l.cant !== null) ? 'si' : 'no'; pintaCorte(); } else if (d.g2) { g2 = d.g2; muestra(); }
    else if (d.a === 'otra') { if (seguro(b, 'Lo contado queda guardado y se empieza de cero. Haga antes el corte. Toque otra vez')) { b.disabled = true; const r = await pide('z2_conteo_jefe_hoja', { que: 'abrir', id: DF.hoja.id }); if (!raiz || op.zona !== 'ZONA-02') return; if (r.error === 'PIN') { deposito.removeItem(LLAVE); return pin(); } await lee(); if (!r.ok && en === 'lista') { aviso = dice(r); muestra(); aviso = ''; } } }
    else if (d.a === 'abrir') { if (seguro(b, 'Sí, abrir para que cuenten')) { b.disabled = true; leeHoja('abrir'); } } else if (d.a === 'cerrar') { if (seguro(b, 1 ? 'Sirve para una prueba: no queda una lista. Toque otra vez' : 'Ya nadie podrá contar. Toque otra vez')) { b.disabled = true; leeHoja('cerrar', { id: D.hoja.id }); } } else if (d.a === 'antes') { avanza(); corte = null; antes(); } else if (d.a === 'cortar') { b.disabled = true; cortar(); } else if (d.a === 'cortes') { avanza(); corte = null; cortes(); } else if (d.corte) { avanza(); pc = 'si'; gc = 'lista'; verCorte(d.corte); } else if (d.a === 'excel') excel(); else if (d.a === 'pdf') pdf();
    else if (d.p) { pest = d.p; muestra(); } else if (d.k) { avanza(); sel = d.k; en = 'producto'; muestra(); raiz.scrollTop = 0; }
    else if (d.cortar) { if (seguro(b, d.siDice || 'Sí, cortar')) cambia({ que: 'cortar', id: d.cortar }, b); } else if (d.sacar) { if (seguro(b, d.siDice || 'Sí, sacar')) cambia({ que: 'celular', id: d.sacar }, b); }
    else if (d.a === 'copiar') { try { await ventana.navigator.clipboard.writeText(nuevo); b.textContent = 'Copiado'; } catch { b.textContent = 'No se pudo. Mantenga el dedo en el enlace.'; } }
  }
  const envia = (e) => { e.preventDefault(); if (en === 'pin') entra(); else if (en === 'enlaces') cambia({ que: 'crear', dias: +$('#cdi').value, maximo: +$('#cma').value, cortar: !!$('#cco')?.checked }, $('form .pri')); };
  // el botón «atrás» del celular vuelve un paso, no sale de MOS
  const avanza = () => { try { ventana.history.pushState({ conteos: 1 }, ''); } catch { /* sin historial */ } }, vuelve = () => { if (raiz) atras(); }, seVe = () => { if (doc.visibilityState === 'visible' && D && (en === 'lista' || en === 'producto' || en === 'linea')) lee(); };
  // los números del PIN no deben llegar a los atajos de teclado de MOS
  const teclas = (e) => e.stopPropagation();
  function abrir(o) {
    if (raiz) return; op = { zona: null, ...o }; foco = doc.activeElement; raiz = doc.createElement('div'); raiz.id = 'cnt'; raiz.setAttribute('role', 'dialog'); raiz.setAttribute('aria-label', 'Conteos'); if (!doc.getElementById('cntEst')) { const s = doc.createElement('style'); s.id = 'cntEst'; s.textContent = ESTILO; doc.head.appendChild(s); }
    doc.body.appendChild(raiz); raiz.addEventListener('click', toca); raiz.addEventListener('submit', envia); raiz.addEventListener('input', (e) => { if (e.target.id === 'cbu') { busca = e.target.value; $('#cli').innerHTML = listaHoja(); } }); raiz.addEventListener('keydown', teclas); ventana.addEventListener('popstate', vuelve); doc.addEventListener('visibilitychange', seVe); avanza(); pest = 'no'; D = null; lee();
  }
  function cerrar() { parar(); vez++; if (!raiz) return; ventana.removeEventListener('popstate', vuelve); doc.removeEventListener('visibilitychange', seVe); raiz.remove(); raiz = null; en = ''; D = R = E = nuevo = cat = deshace = previo = vaciado = DF = RF = G = null; g2 = 'lista'; corte = null; doc.getElementById('cntImp')?.remove();  foco?.focus?.(); }
  return { abrir, cerrar };
}

return { LLAVE, cuando, cant, permiso, crear };
})();
return { ...V.crear({ C, J, Z }), permiso: V.permiso };
})();
