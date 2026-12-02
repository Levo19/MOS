/* ============================================================
 *  telemetria-storage.js   [v1.0.1 · 1066 · ALMACENAMIENTO FASE 2]
 *  v1.0.1 (QA): estimate/persisted/persist con tope de 5 s y persist() pedido una sola vez por equipo y app.
 *  Telemetría del almacenamiento del navegador por equipo. Módulo COMÚN, sin dependencias,
 *  cargado por MOS, ME y WH vía <script src=".../MOS/assets/storage/telemetria-storage.js?v=...">.
 *
 *  POR QUÉ: las tres apps comparten el origen levo19.github.io (~5 MB de localStorage + IndexedDB).
 *  Fase 0 ordenó el desalojo y Fase 1 mandó los catálogos a IndexedDB, pero nadie VEÍA qué equipo
 *  está cerca del tope ni qué clave lo llena. Este módulo mide y reporta; el panel MOS
 *  (Config → Infra → «Equipos y almacenamiento») lo muestra con semáforo (mos.storage_equipos).
 *
 *  USO (cada app, después del login):
 *    StorageTele.iniciar({ app: 'ME'|'WH'|'MOS', version: '2.8.362', rpc: function(nombre, p) { ... },
 *                          deviceId: 'uuid' | function () { return 'uuid'; },     // opcional
 *                          colas: function () { return { wh_queue: n, mas_antigua: ms }; } });  // opcional
 *    StorageTele.cuota();   // desde la rutina de "cuota llena" de la app (reporte extra, con tope 1 cada 10 min)
 *  `rpc` lo inyecta cada app con SU cliente autenticado (JWT con claim app): el servidor toma la app del claim.
 *
 *  REGLAS: solo LEE (jamás escribe ni borra claves ajenas; la única escritura es la marca diaria propia de la
 *  app, con try/catch). Nunca lanza hacia la app: todo va en try/catch y las promesas se tragan su error.
 * ============================================================ */
(function (w) {
  'use strict';
  if (w.StorageTele && w.StorageTele.__v) return;

  var VERSION = '1.0.1';
  // Marca "ya reporté hoy" por app, con el prefijo de la propia app (así el desalojo de cada una la reconoce).
  var MARCA = { ME: 'mosexpress_stele_dia', WH: 'wh_stele_dia', MOS: 'mos_stele_dia' };
  // Clave del deviceId de cada app (fallback si la app no lo pasa y DeviceAuth no está).
  var DEV_KEY = { ME: 'mosexpress_deviceId', WH: 'wh_device_id', MOS: 'mos_device_id' };
  // persist() se pide UNA sola vez por equipo y app (Firefox muestra un diálogo de permiso: no insistir cada día).
  var MARCA_PERSIST = { ME: 'mosexpress_stele_persist', WH: 'wh_stele_persist', MOS: 'mos_stele_persist' };
  var TOPE_MS = 5000;   // estimate/persisted/persist con tope: una promesa colgada no puede dejar enVuelo=true
  var CUOTA_MIN_MS = 10 * 60 * 1000;   // tope de reportes de cuota: 1 cada 10 min por sesión
  var cfg = null, enVuelo = false, cuotaPend = false, ultCuota = 0, reloj = null, falloSesion = 0;

  // Dueño de cada clave de localStorage por prefijo. El orden importa: '_mos_syncing' es de ME (mutex de su cola).
  function dueno(k) {
    if (k === 'pending_sales' || k === '_mos_syncing' || k.indexOf('mosexpress_') === 0 || k.indexOf('me_') === 0) return 'ME';
    if (k.indexOf('wh_') === 0 || k.indexOf('cam_') === 0) return 'WH';
    if (k.indexOf('mos_') === 0 || k.indexOf('MOS_') === 0 || k.indexOf('rizGrp_') === 0) return 'MOS';
    if (k.indexOf('da_') === 0 || k.indexOf('seg_') === 0 || k === 'ext_horario_hasta') return 'COMP';
    return 'OTRAS';
  }

  function hoyLima() {
    try { return new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Lima' }).format(new Date()); }
    catch (_) { return new Date(Date.now() - 5 * 3600e3).toISOString().slice(0, 10); }
  }
  function lsGet(k) { try { return w.localStorage.getItem(k); } catch (_) { return null; } }
  // Promesa con tope: si no responde en `ms`, resuelve con `def` (nunca rechaza).
  function conTope(p, ms, def) {
    return new Promise(function (res) {
      var t = setTimeout(function () { res(def); }, ms);
      Promise.resolve(p).then(function (v) { clearTimeout(t); res(v); }, function () { clearTimeout(t); res(def); });
    });
  }

  // Fecha (ms) de un elemento de cola, probando los campos que usan las colas de ME/WH. NaN si no se sabe.
  function tsItem(it) {
    if (!it || typeof it !== 'object') return NaN;
    var h = it.raw_data && it.raw_data.header;
    var c = [it.ts, it.timestamp, it.fecha_local, h && h.fecha_local, it.fecha, it.creado];
    for (var i = 0; i < c.length; i++) {
      if (c[i] == null || c[i] === '') continue;
      var t = typeof c[i] === 'number' ? c[i] : Date.parse(c[i]);
      if (isFinite(t) && t > 0) return t;
    }
    return NaN;
  }
  // Lee una cola JSON (arreglo, o {data:[...]} como guarda WH sin comprimir). Comprimida/rota → null.
  function leerCola(k) {
    var raw = lsGet(k);
    if (!raw) return [];
    try {
      var o = JSON.parse(raw);
      if (Array.isArray(o)) return o;
      if (o && Array.isArray(o.data)) return o.data;
    } catch (_) {}
    return null;
  }

  // Foto del almacenamiento: recorrido de localStorage (chars de clave + valor), top 5 y colas. Síncrono y barato.
  function medirLS() {
    var porApp = { ME: 0, WH: 0, MOS: 0, COMP: 0, OTRAS: 0 }, total = 0, lista = [];
    try {
      var ls = w.localStorage, n = ls.length;
      for (var i = 0; i < n; i++) {
        var k = ls.key(i);
        if (k == null) continue;
        var v = ls.getItem(k), c = k.length + (v ? v.length : 0), a = dueno(k);
        porApp[a] += c; total += c;
        lista.push({ k: k, c: c, a: a });
      }
    } catch (_) {}
    lista.sort(function (x, y) { return y.c - x.c; });

    var colas = { pending_sales: 0, cola_cobros: 0, wh_queue: 0, mas_antigua: null }, min = Infinity;
    function contar(clave, campo, filtro) {
      var arr = leerCola(clave);
      if (!arr) return;
      var nn = 0;
      for (var j = 0; j < arr.length; j++) {
        if (filtro && !filtro(arr[j])) continue;
        nn++;
        var t = tsItem(arr[j]);
        if (t < min) min = t;
      }
      colas[campo] = nn;
    }
    try { contar('pending_sales', 'pending_sales'); } catch (_) {}
    try { contar('mosexpress_mut_dinero_pend', 'cola_cobros'); } catch (_) {}
    try { contar('wh_queue', 'wh_queue', function (it) { return !it || it.status !== 'synced'; }); } catch (_) {}
    // Hook de la app (p. ej. WH con la cola comprimida en LZString): sus números mandan sobre los genéricos.
    try {
      var h = cfg && typeof cfg.colas === 'function' ? cfg.colas() : null;
      if (h && typeof h === 'object') {
        ['pending_sales', 'cola_cobros', 'wh_queue'].forEach(function (c) { if (typeof h[c] === 'number' && isFinite(h[c])) colas[c] = h[c]; });
        var hm = typeof h.mas_antigua === 'number' ? h.mas_antigua : Date.parse(h.mas_antigua);
        if (isFinite(hm) && hm > 0 && hm < min) min = hm;
      }
    } catch (_) {}
    if (isFinite(min) && (colas.pending_sales + colas.cola_cobros + colas.wh_queue) > 0) colas.mas_antigua = new Date(min).toISOString();
    return { lsTotal: total, lsPorApp: porApp, top: lista.slice(0, 5), colas: colas };
  }

  function deviceId() {
    try {
      var d = cfg && cfg.deviceId;
      if (typeof d === 'function') d = d();
      if (d) return String(d);
      if (w.DeviceAuth && typeof w.DeviceAuth.deviceId === 'function') { var x = w.DeviceAuth.deviceId(); if (x) return String(x); }
    } catch (_) {}
    return (cfg && lsGet(DEV_KEY[cfg.app])) || '';
  }

  // Medición completa (estimate + persist + localStorage). Siempre resuelve, nunca rechaza.
  function medir() {
    var st = w.navigator && w.navigator.storage, est = {}, pers = null;
    var pEst = Promise.resolve();
    try { if (st && st.estimate) pEst = conTope(st.estimate(), TOPE_MS, null).then(function (e) { est = e || {}; }); } catch (_) {}
    var pPer = Promise.resolve();
    try {
      if (st && st.persisted) {
        pPer = conTope(st.persisted(), TOPE_MS, null).then(function (p) {
          if (p == null) return;
          if (p || !st.persist) { pers = !!p; return; }
          pers = false;
          // Pedir almacenamiento persistente una sola vez por equipo (Chrome/Safari deciden sin diálogo; Firefox
          // pregunta y la promesa puede quedar esperando: tope de 5 s y no se vuelve a pedir).
          var mk = cfg && MARCA_PERSIST[cfg.app];
          if (!mk || lsGet(mk)) return;
          try { w.localStorage.setItem(mk, String(Date.now())); } catch (_) {}
          var req;
          try { req = st.persist(); } catch (_) { return; }
          return conTope(req, TOPE_MS, null).then(function (q) { if (q != null) pers = !!q; });
        });
      }
    } catch (_) {}
    return Promise.all([pEst, pPer]).then(function () {
      var m = medirLS();
      m.usage = typeof est.usage === 'number' ? est.usage : null;
      m.quota = typeof est.quota === 'number' ? est.quota : null;
      m.persist = pers;
      return m;
    }, function () { return medirLS(); });
  }

  function enviar(evento) {
    if (!cfg || typeof cfg.rpc !== 'function' || enVuelo) return Promise.resolve(false);
    var dev = deviceId();
    if (!dev) return Promise.resolve(false);
    enVuelo = true;
    return medir().then(function (m) {
      var p = { deviceId: dev, version: String(cfg.version || ''), evento: evento, usage: m.usage, quota: m.quota,
                lsTotal: m.lsTotal, lsPorApp: m.lsPorApp, top: m.top, colas: m.colas, persist: m.persist };
      var r;
      try { r = cfg.rpc('reportar_storage', p); } catch (_) { r = null; }
      return Promise.resolve(r).then(function (j) {
        var ok = !!(j && j.ok === true);
        if (ok && evento === 'diario') { try { w.localStorage.setItem(MARCA[cfg.app], hoyLima()); } catch (_) {} }
        // Rechazo definitivo del servidor (app/dispositivo no válidos): no insistir en esta sesión.
        if (!ok && j && j.ok === false) falloSesion = 99;
        else if (!ok) falloSesion++;
        return ok;
      }, function () { falloSesion++; return false; });
    }).then(function (ok) { enVuelo = false; return ok; }, function () { enVuelo = false; return false; });
  }

  // Reporte diario: solo si hoy (Lima) no se reportó ya desde esta app en este equipo.
  function diario() {
    try {
      if (!cfg || falloSesion >= 3) return;
      if (w.document && w.document.hidden) return;   // se reintenta en el siguiente tic con la pestaña visible
      if (lsGet(MARCA[cfg.app]) === hoyLima()) return;
      enviar('diario');
    } catch (_) {}
  }

  function cuota() {
    try {
      if (!cfg) { cuotaPend = true; return; }        // llegó antes del login: se manda al iniciar
      var ahora = Date.now();
      if (ahora - ultCuota < CUOTA_MIN_MS || falloSesion >= 99) return;
      ultCuota = ahora;
      // Diferido: se llama dentro de la rutina de cuota llena (síncrona); medir aquí no debe atrasarla.
      // Si justo hay otro reporte en vuelo, se espera una vez (si no, el evento de cuota se perdería 10 min).
      setTimeout(function () { try { if (enVuelo) setTimeout(function () { enviar('cuota'); }, 8000); else enviar('cuota'); } catch (_) {} }, 1500);
    } catch (_) {}
  }

  function iniciar(o) {
    try {
      if (!o || !MARCA[o.app] || typeof o.rpc !== 'function') return false;
      cfg = { app: o.app, version: o.version || '', rpc: o.rpc, deviceId: o.deviceId, colas: o.colas };
      if (reloj) return true;                         // segundo login en la misma pestaña: solo refresca cfg
      // Primer intento a los 20 s (no compite con el arranque); luego cada hora por si la app cruza la medianoche.
      setTimeout(function () {
        if (cuotaPend) { cuotaPend = false; cuota(); }
        diario();
      }, 20000);
      reloj = setInterval(diario, 60 * 60 * 1000);
      return true;
    } catch (_) { return false; }
  }

  w.StorageTele = { __v: VERSION, iniciar: iniciar, cuota: cuota, medir: medir, dueno: dueno };
})(window);
