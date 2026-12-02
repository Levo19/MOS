// ============================================================
// MOS Admin — Service Worker
// Cambia VERSION en cada deploy para invalidar caché
// ============================================================

// ── Firebase Cloud Messaging (background push) ───────────────
// 🛡️ Envuelto en try/catch: si gstatic falla al cargar (blip de red durante
//    install), el SW NO debe quedar sin instalar. Sin esto, un importScripts
//    fallido aborta TODO el SW → el dispositivo se queda pegado en la versión
//    vieja (el activate/skipWaiting nuevo nunca corre). Si FCM falla, perdemos
//    push en background pero la app SÍ actualiza y opera offline.
try {
  importScripts('https://www.gstatic.com/firebasejs/10.12.0/firebase-app-compat.js');
  importScripts('https://www.gstatic.com/firebasejs/10.12.0/firebase-messaging-compat.js');

  firebase.initializeApp({
    apiKey:            'AIzaSyA_gfynRxAmlbGgHWoioaj5aeaxnnywP88',
    projectId:         'proyectomos-push',
    messagingSenderId: '328735199478',
    appId:             '1:328735199478:web:947f338ae9716a7c049cd7'
  });

  const _fcmMsg = firebase.messaging();

  // ⚠️ [740] NO llamar showNotification aquí para los avisos VISIBLES: llegaban DOS veces.
  // El SDK de Firebase, al recibir un push cuyo payload trae `notification`, PRIMERO la
  // muestra él mismo y RECIÉN DESPUÉS invoca este handler (firebase-messaging-compat
  // 10.12.0: `n.notification && await showNotification(...)` seguido de
  // `t.onBackgroundMessageHandler && ...`). Así que mostrarla aquí otra vez la duplica —
  // y como la del SDK no lleva `tag`, tampoco se colapsaban entre sí.
  // La Edge `push` ya manda webpush.notification con título, cuerpo, icon, badge y vibrate,
  // así que la que muestra el SDK se ve exactamente igual que la que mostrábamos nosotros.
  // Este handler queda SOLO para los comandos data-only (sin `notification`), que el SDK
  // no muestra: ahí sí hay que reenviarlos al cliente.
  _fcmMsg.onBackgroundMessage(payload => {
    if (payload.data && payload.data.action) {
      self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(clients => {
        clients.forEach(c => c.postMessage({ type: 'mos_command', data: payload.data }));
      });
    }
    // Aviso visible → ya lo mostró el SDK. No hacer nada más.
  });
} catch (err) {
  // FCM no disponible — la app sigue actualizándose y operando.
  console.warn('[SW MOS] FCM no se pudo inicializar (push background off):', err);
}

const VERSION = '2.44.82';
const CACHE   = 'mos-v' + VERSION;
// [egress · piloto] Cache dedicado de imágenes de Supabase Storage. Nombre ESTABLE (no cuelga de VERSION)
//   para que las fotos sobrevivan a los updates de la app y NO se re-descarguen en cada deploy/sesión.
const IMG_CACHE = 'mos-img-v2';   // v2: reset tras pasar a nombres de archivo únicos (v1 pudo quedar con entradas incoherentes de pruebas).
// ⚠️ Los assets propios versionados (app.js/api.js) DEBEN cachearse con EL MISMO
// `?v=` que index.html usa en su <script src>, o el match offline falla por
// query-string distinto (cache-first/fallback compara la URL completa, query
// incluida). Mantener este `?v=` == VERSION y == el de index.html en cada bump.
const ASSETS  = [
  './',
  './index.html',
  './turno.html',
  './liquidacion.html',
  './js/app.js?v=' + VERSION,
  './js/api.js?v=' + VERSION,
  './js/buzon.js?v=' + VERSION,
  // [755] Tailwind horneado: antes venía del CDN (que además ni offline servía).
  // [perf sueltos] YA NO se lista aquí con ?v=VERSION: index.html lo pide con SU propio ?v= (p. ej. 2.43.808, solo
  // cambia al regenerar el CSS) y el precache quedaba con otra URL => sin red, MOS sin CSS. Ahora lo precachea
  // _assetsVersionadosDe() con la URL EXACTA que pide el HTML (igual que los demás ?v= propios: adhesivo, editor…).
  './manifest.json',
  './version.json',
  // [v2.43.149] Cachear módulos centralizados también — con cache-buster
  // para forzar download nuevo. Sin esto el HTTP cache podía servir versión
  // vieja del archivo (los bumps de sw.js no invalidan recursos no-listados).
  './assets/membrete/membrete-modal.js?v=' + VERSION,
  './assets/seguridad/seguridad-modal.js?v=' + VERSION,
  './assets/storage/telemetria-storage.js?v=' + VERSION   // [1066]
];

// ── Instalar: cachear secuencial con reporte de progreso ──
// postMessage al cliente por cada asset → banner muestra barra real.
// 🔥 SKIP_WAITING AUTOMÁTICO: la nueva versión activa inmediatamente
// sin esperar clic del usuario. El banner se mantiene visible (informa
// al user que va a recargar) y el cliente reacciona a controllerchange
// para hacer el reload suave.
// [perf sueltos] Assets propios VERSIONADOS que las páginas piden (<script src> / <link href> relativos con ?v=):
// se precachean con la URL EXACTA del HTML (mismo query) => el match offline acierta sin depender de que alguien
// sincronice a mano el ?v= de sw.js con el de index.html. Si la página no baja (sin red), devuelve [] y el install
// sigue con la lista fija de siempre.
const PAGINAS_CON_ASSETS = ['./index.html', './liquidacion.html', './turno.html'];
async function _assetsVersionadosDe(pagina) {
  try {
    const res = await fetch(new Request(pagina, { cache: 'no-store' }));
    if (!res || !res.ok) return [];
    const html = await res.text();
    const out = [];
    const re = /<(?:script|link)\b[^>]*?\b(?:src|href)\s*=\s*"([^"]+)"/gi;
    let m;
    while ((m = re.exec(html))) {
      const u = m[1];
      if (/^(?:[a-z]+:|\/\/|\/|#)/i.test(u) || u.indexOf('?v=') === -1) continue;   // solo relativos propios con ?v=
      const rel = u.startsWith('./') ? u : './' + u;
      if (out.indexOf(rel) === -1) out.push(rel);
    }
    return out;
  } catch (_) { return []; }
}

self.addEventListener('install', e => {
  e.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    const lista = ASSETS.slice();
    for (const pag of PAGINAS_CON_ASSETS) {
      for (const u of await _assetsVersionadosDe(pag)) { if (lista.indexOf(u) === -1) lista.push(u); }
    }
    const total = lista.length;
    let done = 0;
    async function _broadcast(payload) {
      const cs = await self.clients.matchAll({ includeUncontrolled: true, type: 'window' });
      cs.forEach(c => { try { c.postMessage(payload); } catch(_){} });
    }
    await _broadcast({ type: 'sw-install-progress', done: 0, total, version: VERSION });
    for (const url of lista) {
      try {
        await cache.add(new Request(url, { cache: 'no-store' }));
      } catch (err) { console.warn('[SW MOS] No se pudo cachear:', url, err); }
      done++;
      await _broadcast({ type: 'sw-install-progress', done, total, version: VERSION });
    }
    await _broadcast({ type: 'sw-install-done', total, version: VERSION });
    // Activar inmediato — toma el control al recargar
    self.skipWaiting();
  })());
});

// ── Activar: borrar cachés viejos y reclamar clientes ───────
// [2.43.709] 'da-device-cache' NO es un caché de assets: es la TERCERA réplica del
//   mos_device_id que device-auth.js guarda (localStorage → IndexedDB → Cache) para
//   sobrevivir a un "borrar datos del sitio". Este activate la venía borrando en CADA
//   bump de versión, dejando la identidad del equipo colgando de dos patas.
// [FASE 0 storage] MOS comparte origen con ME (mosexpress-*) y WH (warehouse-*, wh-img-*): SOLO se borran
//   las cachés propias (mos-v*, mos-img-*). La regex es estricta: 'mos-' es prefijo de 'mosexpress-'.
const CACHES_INTOCABLES = ['da-device-cache', IMG_CACHE];
self.addEventListener('activate', e => {
  e.waitUntil(
    caches.keys()
      .then(keys => Promise.all(
        keys.filter(k => /^mos-(v|img)/.test(k) && k !== CACHE && CACHES_INTOCABLES.indexOf(k) === -1).map(k => caches.delete(k))
      ))
      .then(() => self.clients.claim())
  );
});

// ── Fetch: estrategia híbrida ─────────────────────────────────
//   - Network-first (con timeout 2.5s y fallback cache): HTML, app.js,
//     api.js, version.json. Garantiza versión fresca SIEMPRE que haya
//     red. Si red lenta o offline → cache.
//   - Cache-first: el resto (imágenes, fonts, manifest, etc.).
// Esto resuelve el "veo versión vieja aunque haya deployado nueva":
// la próxima vez que abras la app, los archivos críticos vienen frescos.
//
// 🛡️ CONTRATO: TODA rama de respondWith resuelve a un Response válido.
//   El error "Failed to convert value to 'Response'" se produce cuando
//   respondWith recibe una promesa que cumple con undefined/no-Response.
//   El bug anterior usaba `Promise.race([fetch, timeoutQueRECHAZA])`:
//   si fetch fallaba/rechazaba antes y no había caché, el `return fetch()`
//   del catch volvía a rechazar → respondWith con promesa rechazada
//   (error de red), y bajo ciertos timings podía colar valores no-Response.
//   Ahora: timeout que RESUELVE a null (no rechaza), guards explícitos,
//   y un Response de fallback 504 si todo falla → nunca undefined, nunca
//   rechazo sin manejar.

// Response de último recurso — garantiza que respondWith jamás vea undefined.
function _respFallback(msg) {
  return new Response(msg || 'Sin conexión y sin caché disponible.', {
    status: 504,
    statusText: 'Gateway Timeout',
    headers: { 'Content-Type': 'text/plain; charset=utf-8' }
  });
}

// [perf sueltos] Último recurso SIN RED: mismo path en NUESTRA caché aunque el ?v= difiera (solo se usa cuando la
// red ya falló; con red siempre manda la URL exacta). Acotado a CACHE para no tomar entradas de otra app del origen.
async function _matchMismoPath(req) {
  try { if (new URL(req.url).pathname.endsWith('version.json')) return null; } catch (_) { return null; }   // version.json: nunca ignoreSearch
  try { const c = await caches.open(CACHE); return (await c.match(req, { ignoreSearch: true })) || null; } catch (_) { return null; }
}

// Cachea en background sin bloquear la respuesta. Solo respuestas 200 'basic'.
function _putEnCache(req, res) {
  try {
    if (res && res.status === 200 && res.type === 'basic') {
      const clone = res.clone();
      caches.open(CACHE).then(c => c.put(req, clone)).catch(() => {});
    }
  } catch (_) {}
}

self.addEventListener('fetch', e => {
  // No-GET (POST a supabase rpc/get_flags, etc.) → passthrough nativo del
  // navegador: NO llamamos respondWith, el browser maneja la request.
  if (e.request.method !== 'GET') return;

  let url;
  try { url = new URL(e.request.url); } catch (_) { return; }

  // [egress · piloto] Imágenes de Supabase Storage → CACHE-FIRST en IMG_CACHE (dedicado, sobrevive updates).
  //   Las URLs llevan ?v=<ts> versionado en la BD → una foto reemplazada = URL nueva = cache-miss = baja la
  //   nueva → NUNCA foto vieja. Corta el re-download por sesión (baja el Cached Egress). SOLO /storage/v1/;
  //   rest/functions/auth de Supabase caen al passthrough de abajo (datos SIEMPRE en vivo, jamás cacheados).
  if (url.hostname.endsWith('.supabase.co') && url.pathname.startsWith('/storage/v1/')) {
    e.respondWith((async () => {
      try {
        const cache = await caches.open(IMG_CACHE);
        const hit = await cache.match(e.request);
        if (hit) return hit;
        const res = await fetch(e.request);
        try { if (res && (res.status === 200 || res.status === 0)) cache.put(e.request, res.clone()).catch(() => {}); } catch (_) {}
        return res;
      } catch (_) {
        try { const c = await caches.open(IMG_CACHE); const h = await c.match(e.request); if (h) return h; } catch (_) {}
        return _respFallback('imagen no disponible sin conexión');
      }
    })());
    return;
  }

  // Cross-origin (firebase CDN, supabase, gstatic, etc.) → passthrough nativo.
  if (url.origin !== self.location.origin) return;

  const path = url.pathname;
  const esCritico =
    path === '/' ||
    path.endsWith('/') ||
    path.endsWith('.html') ||
    path.endsWith('app.js') ||
    path.endsWith('api.js') ||
    path.endsWith('version.json');

  if (esCritico) {
    // ── Network-first con timeout 2.5s → cache fallback ──
    // El timeout RESUELVE a null (no rechaza) para no convertir un
    // "lento" en un "error". Cada paso devuelve un Response real.
    e.respondWith((async () => {
      // [FIX versión-pegada] Pedir los críticos con cache:'no-store' → NUNCA el caché HTTP del navegador
      //   (que servía el index.html/app.js VIEJO aunque se borrara el caché del SW → app quedaba pegada en
      //   una versión anterior). Con no-store la red trae SIEMPRE lo último de GitHub Pages.
      // 1) Intentar red con tope de 2.5s. fetch puede rechazar (offline);
      //    lo envolvemos para que devuelva null en vez de propagar.
      const netPromise = fetch(e.request.url, { cache: 'no-store' }).catch(() => null);
      const timeout = new Promise(resolve => setTimeout(() => resolve(null), 2500));
      const res = await Promise.race([netPromise, timeout]);

      if (res) {
        _putEnCache(e.request, res);
        return res;
      }

      // 2) Red lenta/caída → caché, SOLO URL exacta (con red lenta jamás un app.js de otra versión bajo un HTML nuevo).
      const cached = await caches.match(e.request);
      if (cached) return cached;

      // 3) Sin caché → esperar a la red completa (sin timeout) por si
      //    solo fue lentitud. Envuelto: si falla, no rechazamos.
      const netFull = await netPromise.catch(() => null)
        || await fetch(e.request.url, { cache: 'no-store' }).catch(() => null);
      if (netFull) {
        _putEnCache(e.request, netFull);
        return netFull;
      }

      // 3b) La red falló DE VERDAD (no solo lenta) → mismo path con otro ?v= en nuestra caché (nunca version.json).
      const mismo = await _matchMismoPath(e.request);
      if (mismo) return mismo;

      // 4) Todo falló (offline real sin caché) → Response de fallback.
      //    Garantiza que respondWith NUNCA reciba undefined ni rechazo.
      return _respFallback('Recurso no disponible offline: ' + path);
    })());
    return;
  }

  // ── Cache-first para assets estáticos (imágenes, fonts, manifest…) ──
  e.respondWith((async () => {
    const cached = await caches.match(e.request);
    if (cached) return cached;
    const res = await fetch(e.request).catch(() => null);
    if (res) {
      _putEnCache(e.request, res);
      return res;
    }
    const mismo = await _matchMismoPath(e.request);
    if (mismo) return mismo;
    return _respFallback('Asset no disponible offline: ' + path);
  })());
});

// ── Mensaje SKIP_WAITING desde la app ───────────────────────
self.addEventListener('message', e => {
  if (e.data === 'SKIP_WAITING') self.skipWaiting();
});
