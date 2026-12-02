/* ============================================================
 *  seguridad-modal.js   [v1.0.0]
 *  Sistema centralizado de Seguridad (dispositivos + horarios).
 *  Standalone — cargado por MOS, WH, ME via script tag.
 *  2026-07-16 — Buzón (solo MOS): SOLO solicitudes PENDIENTE_APROBACION (sin pestañas
 *    Suspendidos/Todos); badge tiempo real (se limpia al aprobar, poll 30s); auto-refresh
 *    del modal SIN parpadeo (silencioso + diff por id+estado, no re-dibuja si no cambió).
 * ============================================================ */
(function() {
  'use strict';
  if (window.SeguridadSystem && window.SeguridadSystem.__loaded) return;

  var _config = {
    apiPost: null,
    usuario:    function() { return ''; },
    rol:        function() { return ''; },
    idPersonal: function() { return ''; },
    app:        'MOS',
    unwrapData: true,
    endpointPrefix: ''
  };

  // ── CSS inyectado ──────────────────────────────────────────
  function _injectCss() {
    if (document.getElementById('seg-css')) return;
    var s = document.createElement('style');
    s.id = 'seg-css';
    s.textContent = [
      '.seg-overlay{position:fixed;inset:0;background:rgba(2,6,23,.78);backdrop-filter:blur(12px);z-index:99994;display:flex;align-items:center;justify-content:center;padding:16px;animation:seg-in .25s ease-out}',
      '@keyframes seg-in{from{opacity:0}to{opacity:1}}',
      '@keyframes seg-out{to{opacity:0;transform:scale(.96)}}',
      '.seg-modal{width:100%;max-width:640px;background:linear-gradient(180deg,#0a1424,#070d18);border:1px solid rgba(99,102,241,.4);border-radius:18px;box-shadow:0 30px 70px -10px rgba(99,102,241,.25);display:flex;flex-direction:column;max-height:92vh;overflow:hidden;animation:seg-pop .35s cubic-bezier(.34,1.56,.64,1)}',
      '@keyframes seg-pop{from{transform:scale(.9);opacity:0}to{transform:scale(1);opacity:1}}',
      '.seg-head{padding:18px 22px;border-bottom:1px solid #1e293b;background:linear-gradient(135deg,rgba(99,102,241,.12),rgba(99,102,241,.04));display:flex;align-items:center;gap:14px}',
      '.seg-emoji{font-size:36px;line-height:1}',
      '.seg-h1{font-size:14px;font-weight:900;color:#a5b4fc;letter-spacing:.8px}',
      '.seg-sub{font-size:11px;color:#94a3b8;margin-top:3px}',
      '.seg-tabs{display:flex;gap:4px;padding:10px 22px;border-bottom:1px solid #1e293b;background:#0a1424}',
      '.seg-tab{padding:8px 14px;border-radius:8px 8px 0 0;font-size:12px;font-weight:700;color:#64748b;cursor:pointer;border:none;background:transparent;transition:all .15s}',
      '.seg-tab.active{color:#a5b4fc;background:rgba(99,102,241,.12);border-bottom:2px solid #a5b4fc}',
      '.seg-tab:hover:not(.active){background:rgba(99,102,241,.06);color:#cbd5e1}',
      '.seg-body{padding:18px 22px;display:flex;flex-direction:column;gap:12px;max-height:60vh;overflow-y:auto}',
      '.seg-card{padding:14px;background:rgba(15,23,42,.4);border:1px solid #1e293b;border-radius:12px;transition:all .15s}',
      '.seg-card:hover{border-color:rgba(99,102,241,.3);transform:translateY(-1px)}',
      '.seg-card-titulo{font-size:13px;font-weight:800;color:#f1f5f9}',
      '.seg-card-sub{font-size:11px;color:#94a3b8;margin-top:2px}',
      '.seg-card-row{display:flex;align-items:center;gap:10px;margin-bottom:8px}',
      '.seg-card-actions{display:flex;gap:8px;flex-wrap:nowrap;margin-top:8px}.seg-card-actions .seg-btn{min-width:0;white-space:nowrap;padding-left:10px;padding-right:10px}',
      '.seg-chip{padding:3px 10px;border-radius:9999px;font-size:10px;font-weight:800;border:1px solid;display:inline-block}',
      '.seg-chip-info{color:#94a3b8;border-color:rgba(148,163,184,.35);background:rgba(148,163,184,.08)}',
      '.seg-chip-warn{color:#fbbf24;border-color:rgba(251,191,36,.5);background:rgba(251,191,36,.12)}',
      '.seg-chip-ok{color:#34d399;border-color:rgba(52,211,153,.5);background:rgba(52,211,153,.12)}',
      '.seg-chip-error{color:#f87171;border-color:rgba(248,113,113,.5);background:rgba(248,113,113,.14)}',
      '.seg-btn{padding:8px 14px;border-radius:8px;font-size:12px;font-weight:800;border:1px solid;cursor:pointer;transition:all .15s}',
      '.seg-btn:hover{transform:translateY(-1px)}',
      '.seg-btn-primary{background:linear-gradient(135deg,#6366f1,#4f46e5);color:#fff;border-color:#6366f1}',
      '.seg-btn-ok{background:rgba(52,211,153,.12);color:#34d399;border-color:rgba(52,211,153,.45)}',
      '.seg-btn-warn{background:rgba(248,113,113,.12);color:#fca5a5;border-color:rgba(248,113,113,.4)}',
      '.seg-btn-info{background:rgba(99,102,241,.12);color:#a5b4fc;border-color:rgba(99,102,241,.4)}',
      '.seg-input{width:100%;padding:9px 12px;background:#0a1424;border:1px solid #1e293b;color:#f1f5f9;border-radius:8px;font-size:13px}',
      '.seg-input:focus{outline:none;border-color:#6366f1}',
      '.seg-spin{display:inline-block;animation:seg-spin 1s linear infinite}',
      '@keyframes seg-spin{from{transform:rotate(0)}to{transform:rotate(360deg)}}',
      // Badge admin alertas
      '.seg-badge{position:fixed;top:16px;right:16px;z-index:99988;background:linear-gradient(135deg,#dc2626,#b91c1c);color:#fff;padding:10px 16px;border-radius:9999px;font-size:13px;font-weight:900;cursor:pointer;box-shadow:0 10px 24px -4px rgba(220,38,38,.6);animation:seg-pulse-red 2s ease-in-out infinite;display:flex;align-items:center;gap:8px}',
      '@keyframes seg-pulse-red{0%,100%{box-shadow:0 10px 24px -4px rgba(220,38,38,.6)}50%{box-shadow:0 14px 36px -4px rgba(220,38,38,.95)}}',
      // Widget dashboard horario
      '.seg-widget{display:inline-flex;align-items:center;gap:10px;padding:8px 14px;border-radius:12px;background:linear-gradient(135deg,rgba(251,191,36,.15),rgba(245,158,11,.08));border:1px solid rgba(251,191,36,.4);box-shadow:0 0 16px rgba(251,191,36,.2);animation:seg-pulse-amber 3s ease-in-out infinite;cursor:pointer;transition:all .15s}',
      '.seg-widget:hover{transform:scale(1.04)}',
      '.seg-widget.urgente{background:linear-gradient(135deg,rgba(248,113,113,.18),rgba(220,38,38,.08));border-color:rgba(248,113,113,.6);box-shadow:0 0 18px rgba(248,113,113,.35);animation:seg-pulse-red 1.5s ease-in-out infinite}',
      '@keyframes seg-pulse-amber{0%,100%{box-shadow:0 0 16px rgba(251,191,36,.2)}50%{box-shadow:0 0 24px rgba(251,191,36,.5)}}',
      '.seg-widget-icono{font-size:18px}',
      '.seg-widget-text{display:flex;flex-direction:column;line-height:1.1}',
      '.seg-widget-titulo{font-size:10px;font-weight:700;color:#fbbf24;text-transform:uppercase;letter-spacing:.5px}',
      '.seg-widget.urgente .seg-widget-titulo{color:#fca5a5}',
      '.seg-widget-tiempo{font-size:14px;font-weight:900;color:#f1f5f9;font-family:Consolas,monospace}',
      // Toast
      '.seg-toast{position:fixed;top:16px;right:16px;z-index:99996;background:linear-gradient(180deg,#1e293b,#0f172a);border:1px solid rgba(99,102,241,.4);border-radius:12px;padding:14px 18px;color:#f1f5f9;font-size:13px;font-weight:600;max-width:340px;animation:seg-slide .4s cubic-bezier(.34,1.56,.64,1);box-shadow:0 20px 40px -10px rgba(0,0,0,.6)}',
      '@keyframes seg-slide{from{opacity:0;transform:translateX(40px)}to{opacity:1;transform:translateX(0)}}',
      '.seg-toast-success{border-color:rgba(52,211,153,.5)}',
      '.seg-toast-error{border-color:rgba(248,113,113,.5)}',
      // Pinpad
      '.seg-pinpad{display:flex;gap:6px;justify-content:center;margin:8px 0}',
      '.seg-pin-dot{width:14px;height:14px;border-radius:50%;border:2px solid #1e293b;background:transparent}',
      '.seg-pin-dot.filled{background:#a5b4fc;border-color:#a5b4fc}'
    ].join('\n');
    document.head.appendChild(s);
  }

  // ── Sonidos Web Audio ──────────────────────────────────────
  var _audioCtx = null;
  function _ac() {
    if (!_audioCtx) {
      try { _audioCtx = new (window.AudioContext || window.webkitAudioContext)(); }
      catch(_) { return null; }
    }
    return _audioCtx;
  }
  function _beep(freq, durMs, type) {
    if (localStorage.getItem('mos_sound_off') === '1') return;
    var ctx = _ac(); if (!ctx) return;
    try {
      var osc = ctx.createOscillator();
      var g = ctx.createGain();
      osc.type = type || 'sine';
      osc.frequency.setValueAtTime(freq, ctx.currentTime);
      g.gain.setValueAtTime(.16, ctx.currentTime);
      g.gain.exponentialRampToValueAtTime(.001, ctx.currentTime + durMs / 1000);
      osc.connect(g); g.connect(ctx.destination);
      osc.start(ctx.currentTime);
      osc.stop(ctx.currentTime + durMs / 1000);
    } catch(_) {}
  }
  var sonidos = {
    click:        function() { _beep(900, 50); },
    alerta:       function() { [880,1100].forEach(function(f,i){ setTimeout(function(){ _beep(f, 100, 'sine'); }, i*100); }); },
    urgente:      function() { [1100,1100,1100].forEach(function(f,i){ setTimeout(function(){ _beep(f, 150, 'square'); }, i*180); }); },
    aprobado:     function() { [660,990,1320].forEach(function(f,i){ setTimeout(function(){ _beep(f, 200); }, i*150); }); },
    rechazado:    function() { _beep(220, 280, 'sawtooth'); setTimeout(function(){ _beep(110, 320, 'sawtooth'); }, 220); },
    warning:      function() { _beep(440, 180, 'triangle'); }
  };

  // ── Toast ──────────────────────────────────────────────────
  function _toast(msg, opts) {
    opts = opts || {};
    _injectCss();
    var div = document.createElement('div');
    div.className = 'seg-toast' + (opts.error ? ' seg-toast-error' : (opts.success ? ' seg-toast-success' : ''));
    div.innerHTML = msg;
    document.body.appendChild(div);
    setTimeout(function() {
      div.style.animation = 'seg-slide .4s reverse';
      setTimeout(function() { div.remove(); }, 400);
    }, opts.duracion || 4000);
  }

  // ── Modales nativos sustitutos (memoria: prohibido prompt/confirm/alert) ──
  function _modalPrompt(opts) {
    return new Promise(function(resolve) {
      _injectCss();
      var id = 'segPrompt_' + Date.now();
      var defaultVal = opts.default || '';
      var html = ''
        + '<div class="seg-overlay" id="' + id + '" style="z-index:99998">'
        +   '<div class="seg-modal" style="max-width:420px">'
        +     '<div class="seg-head">'
        +       '<div class="seg-emoji">' + (opts.emoji || '✏') + '</div>'
        +       '<div style="flex:1"><div class="seg-h1">' + _esc(opts.title || 'Ingresar') + '</div>'
        +         (opts.subtitle ? '<div class="seg-sub">' + _esc(opts.subtitle) + '</div>' : '') + '</div>'
        +     '</div>'
        +     '<div class="seg-body">'
        +       (opts.label ? '<label style="font-size:11px;color:#94a3b8;font-weight:700">' + _esc(opts.label) + '</label>' : '')
        +       '<input class="seg-input" id="' + id + '_in" type="' + (opts.type || 'text') + '" '
        +         'value="' + _esc(defaultVal) + '" placeholder="' + _esc(opts.placeholder || '') + '" '
        +         (opts.maxlength ? 'maxlength="' + opts.maxlength + '" ' : '')
        +         'style="font-size:14px">'
        +     '</div>'
        +     '<div style="padding:14px 22px;border-top:1px solid #1e293b;display:flex;gap:8px">'
        +       '<button class="seg-btn seg-btn-warn" style="flex:1" id="' + id + '_cn">Cancelar</button>'
        +       '<button class="seg-btn seg-btn-primary" style="flex:2" id="' + id + '_ok">Aceptar</button>'
        +     '</div>'
        +   '</div>'
        + '</div>';
      document.body.insertAdjacentHTML('beforeend', html);
      var inp = document.getElementById(id + '_in');
      setTimeout(function() { inp && inp.focus(); inp && inp.select(); }, 50);
      var cerrar = function(valor) {
        var ov = document.getElementById(id);
        if (ov) { ov.style.animation = 'seg-out .22s ease-out forwards'; setTimeout(function(){ ov.remove(); }, 220); }
        resolve(valor);
      };
      document.getElementById(id + '_ok').onclick = function() { cerrar(inp.value); };
      document.getElementById(id + '_cn').onclick = function() { cerrar(null); };
      inp.onkeydown = function(e) {
        if (e.key === 'Enter') cerrar(inp.value);
        else if (e.key === 'Escape') cerrar(null);
      };
    });
  }
  function _modalConfirm(opts) {
    return new Promise(function(resolve) {
      _injectCss();
      var id = 'segConfirm_' + Date.now();
      var html = ''
        + '<div class="seg-overlay" id="' + id + '" style="z-index:99998">'
        +   '<div class="seg-modal" style="max-width:420px;border-color:rgba(248,113,113,.4)">'
        +     '<div class="seg-head" style="background:linear-gradient(135deg,rgba(248,113,113,.12),rgba(220,38,38,.04))">'
        +       '<div class="seg-emoji">' + (opts.emoji || '⚠') + '</div>'
        +       '<div style="flex:1"><div class="seg-h1" style="color:#fca5a5">' + _esc(opts.title || 'Confirmar') + '</div></div>'
        +     '</div>'
        +     '<div class="seg-body"><div style="font-size:13px;color:#cbd5e1;padding:8px 0">'
        +       _esc(opts.message || '¿Estás seguro?') + '</div></div>'
        +     '<div style="padding:14px 22px;border-top:1px solid #1e293b;display:flex;gap:8px">'
        +       '<button class="seg-btn seg-btn-warn" style="flex:1" id="' + id + '_cn">' + _esc(opts.cancelLabel || 'Cancelar') + '</button>'
        +       '<button class="seg-btn seg-btn-primary" style="flex:2" id="' + id + '_ok">' + _esc(opts.okLabel || 'Confirmar') + '</button>'
        +     '</div>'
        +   '</div>'
        + '</div>';
      document.body.insertAdjacentHTML('beforeend', html);
      var cerrar = function(v) {
        var ov = document.getElementById(id);
        if (ov) { ov.style.animation = 'seg-out .22s ease-out forwards'; setTimeout(function(){ ov.remove(); }, 220); }
        resolve(v);
      };
      document.getElementById(id + '_ok').onclick = function() { cerrar(true); };
      document.getElementById(id + '_cn').onclick = function() { cerrar(false); };
    });
  }

  // ── Helpers API ────────────────────────────────────────────
  // [CERO-GAS] Acciones migradas a RPC directa mos.* (via DeviceAuth.rpc, cargado en las 3 apps). Devuelven
  // {ok,data} → se desenvuelve .data. Sin DeviceAuth → cae al apiPost GAS. Solo reads + writes horario
  // Supabase-native + request #25 (NO device auth-writes: aprobar/rechazar/reactivar/desbloquear = Fase 4.2).
  var _RPC_DIRECT = {
    getPersonalConHorarioCustom: 'personal_horario_custom',
    getHorariosApps:             'horarios_apps',
    setHorarioApp:               'actualizar_horario_app',
    setHorarioCustomPersonal:    'set_horario_custom_personal',
    notificarmeCuandoAbra:       'notificar_apertura_pedir',
    // [cero-GAS 406] extensión de horario directo a Supabase (reemplaza SeguridadAlerts.gs).
    solicitarExtensionHorario:   'solicitar_extension_horario',
    extenderHorarioHoy:          'extender_horario_hoy',
    // [511] flujo remoto: listar alertas al buzón + aprobar/rechazar extensión (1h al UUID).
    listarSeguridadAlertas:      'seguridad_alertas',
    aprobarExtensionHorario:     'aprobar_extension_horario',
    rechazarExtensionHorario:    'rechazar_extension_horario',
    // [cero-GAS] validar horario → mos.resolver_horario_personal (330, grant anon 391). data
    // {permitido,motivo,fuente,dia,apertura,cierre} casa con lo que consume el widget.
    verificarHorario:            'resolver_horario_personal'
  };
  function _api(action, params) {
    var _rpcFn = _RPC_DIRECT[action];
    // verificarHorario necesita la app para leer el horario correcto (mosExpress/warehouseMos/MOS).
    if (action === 'verificarHorario' && params && !params.app) {
      try { params = Object.assign({}, params, { app: _config.app || '' }); } catch (_) {}
    }
    if (_rpcFn && window.DeviceAuth && typeof DeviceAuth.rpc === 'function') {
      return DeviceAuth.rpc(_rpcFn, params || {}).then(function(r) {
        if (r && r.ok === false) throw new Error(r.error || 'Backend rechazó');
        return r && r.data ? r.data : r;
      });
    }
    // [cero-GAS 2026-07-14] La acción SÍ está migrada a RPC directa pero DeviceAuth no cargó (estado roto):
    // NO caer a GAS — fail-closed con error claro. Antes esto resolvía al GAS con la clave/global potencialmente
    // desincronizado. (Las acciones NO migradas —si hubiera— conservan apiPost abajo para no romper nada.)
    if (_rpcFn) return Promise.reject(new Error('Auth no disponible · reintenta'));
    if (!_config.apiPost) return Promise.reject(new Error('SeguridadSystem no inicializado'));
    var fullAction = _config.endpointPrefix + action;
    var p = _config.apiPost(fullAction, params || {});
    return Promise.resolve(p).then(function(r) {
      if (r && r.ok === false) throw new Error(r.error || 'Backend rechazó');
      return _config.unwrapData ? r : (r && r.data ? r.data : r);
    });
  }
  function _esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function(c) {
      return { '&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;' }[c];
    });
  }
  function _humanizarFecha(iso) {
    if (!iso) return '—';
    try {
      var d = new Date(iso);
      var diff = (Date.now() - d.getTime()) / 1000;
      if (diff < 60) return 'hace ' + Math.floor(diff) + 's';
      if (diff < 3600) return 'hace ' + Math.floor(diff / 60) + 'min';
      if (diff < 86400) return 'hace ' + Math.floor(diff / 3600) + 'h';
      return 'hace ' + Math.floor(diff / 86400) + 'd';
    } catch(_) { return iso ? String(iso).substring(0, 16) : '—'; }
  }

  // ════════════════════════════════════════════════════════════
  // BADGE FLOTANTE alertas admin
  // ════════════════════════════════════════════════════════════
  var _badgeTimer = null;
  // [v1.0.1 FIX] Persistir último count visto en localStorage por usuario para que
  // el sonido NO suene en cada recarga de página con alertas ya conocidas.
  function _badgeCountVisto() {
    try { return parseInt(localStorage.getItem('seg_badge_count_visto') || '0') || 0; }
    catch(_) { return 0; }
  }
  function _badgeCountVistoSet(n) {
    try { localStorage.setItem('seg_badge_count_visto', String(n)); } catch(_) {}
  }
  // [v1.0.4] Badge de alertas ARRASTRABLE (burbuja movible que recuerda su lugar).
  // Antes estaba fijo arriba-derecha y tapaba los toasts. Ahora el admin lo mueve a
  // donde quiera; la posición se persiste en localStorage. El clic sigue abriendo el
  // modal salvo que haya sido un arrastre.
  function _badgeRestaurarPos(el) {
    try {
      var p = JSON.parse(localStorage.getItem('seg_badge_pos') || 'null');
      if (p && typeof p.left === 'number' && typeof p.top === 'number') {
        var w = el.offsetWidth || 180, h = el.offsetHeight || 40;
        var left = Math.max(4, Math.min(window.innerWidth  - w - 4, p.left));
        var top  = Math.max(4, Math.min(window.innerHeight - h - 4, p.top));
        el.style.left = left + 'px'; el.style.top = top + 'px';
        el.style.right = 'auto'; el.style.bottom = 'auto';
      }
    } catch (_) {}
  }
  function _badgeHacerArrastrable(el) {
    el.style.touchAction = 'none';
    el.style.cursor = 'grab';
    var sx = 0, sy = 0, ox = 0, oy = 0, moved = false, dragging = false;
    el.addEventListener('pointerdown', function(e) {
      dragging = true; moved = false;
      var r = el.getBoundingClientRect();
      ox = r.left; oy = r.top; sx = e.clientX; sy = e.clientY;
      try { el.setPointerCapture(e.pointerId); } catch (_) {}
      el.style.cursor = 'grabbing';
    });
    el.addEventListener('pointermove', function(e) {
      if (!dragging) return;
      var dx = e.clientX - sx, dy = e.clientY - sy;
      if (!moved && (Math.abs(dx) > 4 || Math.abs(dy) > 4)) moved = true;
      if (!moved) return;
      var w = el.offsetWidth, h = el.offsetHeight;
      var nx = Math.max(4, Math.min(window.innerWidth  - w - 4, ox + dx));
      var ny = Math.max(4, Math.min(window.innerHeight - h - 4, oy + dy));
      el.style.left = nx + 'px'; el.style.top = ny + 'px';
      el.style.right = 'auto'; el.style.bottom = 'auto';
    });
    var fin = function(e) {
      if (!dragging) return;
      dragging = false; el.style.cursor = 'grab';
      try { el.releasePointerCapture(e.pointerId); } catch (_) {}
      if (moved) {
        el._segDragged = true;   // que el click siguiente NO abra el modal
        try {
          var r = el.getBoundingClientRect();
          localStorage.setItem('seg_badge_pos', JSON.stringify({ left: Math.round(r.left), top: Math.round(r.top) }));
        } catch (_) {}
      }
    };
    el.addEventListener('pointerup', fin);
    el.addEventListener('pointercancel', fin);
  }
  // [buzón] Cuenta SOLICITUDES pendientes (PENDIENTE_APROBACION), con filtro de rol (admin no ve MOS).
  // Un equipo SUSPENDIDO no cuenta (no es una solicitud). Fuente única: listar_dispositivos.
  function _contarPendientes(disps) {
    var arr = Array.isArray(disps) ? disps : [];
    var rolUser = ''; try { rolUser = String((_config.rol && _config.rol()) || '').toUpperCase(); } catch(_){}
    var esMaster = rolUser === 'MASTER';
    var n = 0;
    for (var i = 0; i < arr.length; i++) {
      if (String(arr[i].Estado || '').toUpperCase() !== 'PENDIENTE_APROBACION') continue;
      if (!esMaster) { var a = String(arr[i].App || '').toUpperCase(); if (a === 'MOS' || a === 'PROYECTOMOS') continue; }
      n++;
    }
    return n;
  }
  // Crea / actualiza / quita la burbuja flotante según el count. opts.silent = no sonar (auto-refresh/modal).
  function _actualizarBadgeDOM(count, opts) {
    opts = opts || {};
    var existing = document.getElementById('segBadge');
    if (!count || count <= 0) {                 // sin solicitudes → sin burbuja (tiempo real)
      if (existing) existing.remove();
      _badgeCountVistoSet(0);
      return;
    }
    if (!existing) {
      var div = document.createElement('div');
      div.id = 'segBadge';
      div.className = 'seg-badge';
      div.title = 'Arrástrame para moverme · clic para ver solicitudes';
      div.onclick = function() { if (div._segDragged) { div._segDragged = false; return; } abrirModalAlertas(); };
      document.body.appendChild(div);
      _badgeRestaurarPos(div);
      _badgeHacerArrastrable(div);
      existing = div;
    }
    var ultimoVisto = _badgeCountVisto();
    if (!opts.silent && count > ultimoVisto) { try { sonidos.alerta(); } catch(_){} }   // suena solo si subió
    _badgeCountVistoSet(count);
    existing.innerHTML = '📨 <span>' + count + ' solicitud' + (count > 1 ? 'es' : '') + '</span>';
  }
  var _badgeRefreshFn = null;
  var _badgeBusy = false, _badgeBusyTs = 0, _badgeVisOn = false;   // [perf D4]
  // Re-conteo inmediato del badge (tras aprobar/rechazar → la burbuja se limpia al instante, sin esperar el poll).
  function _refrescarBadge() { if (_badgeRefreshFn) { try { _badgeRefreshFn(); } catch(_){} } }
  function arrancarBadgeAlertas() {
    if (_badgeTimer) { try { clearInterval(_badgeTimer); } catch(_){} _badgeTimer = null; }
    _badgeRefreshFn = null; _badgeBusy = false;   // [perf QA] al detener el badge no queda un refresh colgado
    _injectCss();
    var refresh = function() {
      if (document.hidden) return;   // [perf] no consulta con la pestaña oculta
      if (_badgeBusy && Date.now() - _badgeBusyTs < 60000) return;   // [perf D4] guarda en vuelo (tope 60 s)
      if (!(window.DeviceAuth && typeof DeviceAuth.rpc === 'function')) return;
      _badgeBusy = true; _badgeBusyTs = Date.now();
      // [511] Buzón unificado: accesos UUID pendientes + solicitudes de extensión de horario.
      Promise.all([
        DeviceAuth.rpc('listar_dispositivos', {}).then(function(r){ return (r && r.data) ? (Array.isArray(r.data) ? r.data : (r.data.data || [])) : []; }).catch(function(){ return []; }),
        _fetchExtensiones()
      ]).then(function(res){
        var disps = res[0], exts = res[1];
        _alertasState.extensiones = exts;
        _actualizarBadgeDOM(_contarPendientes(disps) + exts.length, {});   // background: suena si subió
        _badgeBusy = false;
      }).catch(function(){ _badgeBusy = false; });
    };
    _badgeRefreshFn = refresh;
    refresh();
    _badgeTimer = setInterval(refresh, 90000);   // [perf D4] 30s→90s (badge en toda pestaña); al volver a visible y tras aprobar/rechazar se re-cuenta al instante
    if (!_badgeVisOn) { _badgeVisOn = true; document.addEventListener('visibilitychange', function() { if (!document.hidden && _badgeRefreshFn) { try { _badgeRefreshFn(); } catch(_){} } }); }
  }

  // ════════════════════════════════════════════════════════════
  // MODAL Solicitudes de acceso (buzón · solo PENDIENTE_APROBACION, sin pestañas)
  // ════════════════════════════════════════════════════════════
  var _alertasState = { dispositivos: [], extensiones: [] };
  // [511] Trae las solicitudes de EXTENSIÓN DE HORARIO pendientes (buzón unificado). Siempre visibles a
  // cualquier admin (no es acceso a MOS → sin filtro master). Devuelve [] ante error (no rompe el badge).
  function _fetchExtensiones() {
    if (!(window.DeviceAuth && typeof DeviceAuth.rpc === 'function')) return Promise.resolve([]);
    return DeviceAuth.rpc('seguridad_alertas', { tipo: 'EXTENSION_HORARIO_PENDIENTE' })
      .then(function(r){ var d = r && r.data; return (d && Array.isArray(d.items)) ? d.items : []; })
      .catch(function(){ return []; });
  }

  function abrirModalAlertas() {
    _injectCss();
    if (document.getElementById('segAlertasOverlay')) return;
    document.body.insertAdjacentHTML('beforeend', ''
      + '<div class="seg-overlay" id="segAlertasOverlay">'
      +   '<div class="seg-modal">'
      +     '<div class="seg-head">'
      +       '<div class="seg-emoji">📨</div>'
      +       '<div style="flex:1;min-width:0">'
      +         '<div class="seg-h1">SOLICITUDES DE ACCESO</div>'
      +         '<div class="seg-sub" id="segAlertasSub">cargando…</div>'
      +       '</div>'
      +     '</div>'
      +     '<div class="seg-body" id="segAlertasBody">'
      +       '<div style="text-align:center;color:#94a3b8;padding:20px">cargando…</div>'
      +     '</div>'
      +     '<div style="padding:14px 22px;border-top:1px solid #1e293b">'
      +       '<button class="seg-btn seg-btn-warn" style="width:100%" onclick="SeguridadSystem._alertasCerrar()">Cerrar</button>'
      +     '</div>'
      +   '</div>'
      + '</div>');
    _alertasLastSig = null;   // fuerza el 1er render
    _alertasCargar(false);
    // [dueño 2026-07-16] tiempo real SIN parpadeo: refresca en SILENCIO cada 5s (sin spinner) y solo
    // re-dibuja si la lista CAMBIÓ (diff por id+estado). Si otro admin aprueba, la solicitud desaparece sola.
    if (_alertasPollTimer) { clearInterval(_alertasPollTimer); }
    _alertasPollTimer = setInterval(function () {
      if (!document.getElementById('segAlertasOverlay')) { clearInterval(_alertasPollTimer); _alertasPollTimer = null; return; }
      _alertasCargar(true);   // silent
    }, 5000);
  }
  var _alertasLastSig = null;
  var _alertasPollTimer = null;
  // [dueño 2026-07-16] El buzón es SOLO solicitudes de acceso (PENDIENTE_APROBACION) → sin pestañas.
  // silent=true (auto-refresh cada 5s): NO muestra spinner; `_alertasRender` solo re-dibuja si la lista cambió.
  function _alertasCargar(silent) {
    var body = document.getElementById('segAlertasBody');
    if (!body) return;
    if (!silent) body.innerHTML = '<div style="text-align:center;color:#94a3b8;padding:20px"><span class="seg-spin">◐</span> cargando…</div>';
    var _rpcSeg = (window.DeviceAuth && typeof DeviceAuth.rpc === 'function')
      ? DeviceAuth.rpc : function() { return Promise.reject(new Error('DeviceAuth no disponible')); };
    // [511] Buzón unificado: dispositivos (accesos UUID) + extensiones de horario.
    Promise.all([
      _rpcSeg('listar_dispositivos', {}).then(function(r){ return r && r.data ? r.data : []; }).catch(function(){ return null; }),
      _fetchExtensiones()
    ]).then(function(res) {
        var rd = res[0], exts = res[1] || [];
        // [fix 500x S5] error de red en dispositivos → NO parpadear a "vacío": conservar lo previo.
        if (rd === null && !exts.length) return;
        var disps = (rd === null) ? _alertasState.dispositivos : (Array.isArray(rd) ? rd : ((rd && rd.data) || []));
        _alertasState.dispositivos = disps;
        _alertasState.extensiones  = exts;
        _alertasRender(!silent);   // no-silent (apertura/acción) fuerza el dibujo
        _actualizarBadgeDOM(_contarPendientes(disps) + exts.length, { silent: true });
      });
  }
  // [dueño 2026-07-15] Tipo de equipo desde el User_Agent (para el buzón: móvil vs PC).
  function _tipoDispo(ua) {
    var s = String(ua || '');
    if (/Mobi|Android|iPhone|iPod|Windows Phone|BlackBerry/i.test(s)) return { ico: '📱', label: 'Móvil' };
    if (/iPad|Tablet/i.test(s)) return { ico: '📲', label: 'Tablet' };
    if (!s) return { ico: '❔', label: '—' };
    return { ico: '🖥️', label: 'PC' };
  }
  // [537] Identidad visual por app — el admin decide por APP, no por UUID (cada UUID
  // pertenece a UNA app). El UUID corto queda como mini-texto de soporte.
  function _appVisual(app) {
    var a = String(app || '').toLowerCase();
    if (a === 'mosexpress')   return { ico: '🛒', label: 'MosExpress',  color: '#34d399' };
    if (a === 'warehousemos') return { ico: '📦', label: 'Warehouse',   color: '#fbbf24' };
    if (a === 'mos' || a === 'proyectomos') return { ico: '🛡️', label: 'MOS Admin', color: '#818cf8' };
    return { ico: '❔', label: (app || 'app desconocida'), color: '#94a3b8' };
  }
  // [537] "¿Quién estuvo/está en ese equipo?" — 1º snapshot de la solicitud (datos_extra @533),
  // 2º contexto vivo del dispositivo (RPC 537), 3º "nunca se inició sesión".
  function _lineaSesion(dx, dev) {
    dx = dx || {}; dev = dev || {};
    var quien  = String(dx.solicitante || dev.ultimaSesion || '').trim();
    var estSes = String(dx.sesionEstado || '').toUpperCase();
    var det    = String(dx.sesionDetalle || '').trim();
    if (quien && quien.toUpperCase() !== 'DESCONOCIDO') {
      // det ya viene autodescriptivo ("sesión ABIERTA · últ. actividad HH:MM") → no duplicar
      if (estSes === 'ABIERTA')
        return '🟢 <b>' + _esc(quien) + '</b> · ' + (det ? _esc(det) : 'sesión ABIERTA');
      if (estSes === 'CERRADA')
        return '⚪ Último: <b>' + _esc(quien) + '</b> · ' + (det ? _esc(det) : 'sesión cerrada');
      return '👤 Último en el equipo: <b>' + _esc(quien) + '</b>'
           + (dev.ultimaConexion ? ' · conex. ' + _humanizarFecha(dev.ultimaConexion) : '');
    }
    return '🆕 Nunca se inició sesión en este equipo';
  }
  // [511] Tarjeta de solicitud de EXTENSIÓN DE HORARIO (buzón). El aprobador es cualquier admin MOS (sin
  // re-clave: la sesión MOS ya es admin). Concede 1h al UUID que la pidió (backend aprobar_extension_horario).
  function _renderExtCard(e) {
    // [537 rediseño dueño] Jerarquía: APP (grande) → quién/sesión → motivo. El UUID solo
    // como mini-texto de soporte (cada UUID pertenece a una única app).
    var dx = e.datos_extra_json || {};
    var dev8 = ''; try { dev8 = String(e.idDispositivo || dx.deviceId || '').substring(0, 8); } catch(_){}
    var motivo = String(dx.motivo || '').trim();
    var av = _appVisual((e.device && e.device.app) || dx.app);
    var tipoEq = _tipoDispo(e.device && e.device.userAgent);
    return ''
      + '<div class="seg-card" style="display:block;border-color:rgba(251,191,36,.45);background:linear-gradient(180deg,rgba(251,191,36,.07),transparent)">'
      +   '<div class="seg-card-row" style="align-items:flex-start">'
      +     '<div style="font-size:30px;line-height:1;margin-top:2px">' + av.ico + '</div>'
      +     '<div style="flex:1;min-width:0">'
      +       '<div class="seg-card-titulo" style="color:' + av.color + '">' + _esc(av.label)
      +         ' <span style="font-weight:400;color:#94a3b8;font-size:12px">· ' + tipoEq.ico + ' ' + tipoEq.label + '</span></div>'
      +       '<div class="seg-card-sub" style="margin-top:3px">' + _lineaSesion(dx, e.device) + '</div>'
      +       (motivo ? '<div class="seg-card-sub" style="margin-top:3px">📝 «' + _esc(motivo) + '»</div>' : '')
      +       '<div style="font-size:10px;color:#64748b;margin-top:4px">' + _humanizarFecha(e.fecha)
      +         (dev8 ? ' · equipo nº ' + _esc(dev8) : '') + '</div>'
      +     '</div>'
      +     '<span class="seg-chip seg-chip-warn" style="white-space:nowrap">⏰ +1 HORA</span>'
      +   '</div>'
      +   '<div class="seg-card-actions" style="display:flex;gap:8px;margin-top:10px">'
      +     '<button class="seg-btn seg-btn-ok" style="flex:2" onclick="SeguridadSystem._aprobarExt(\'' + _esc(e.idAlerta) + '\')">✓ Aprobar 1 hora</button>'
      +     '<button class="seg-btn seg-btn-warn" style="flex:1" onclick="SeguridadSystem._rechazarExt(\'' + _esc(e.idAlerta) + '\')">✗ Rechazar</button>'
      +   '</div>'
      + '</div>';
  }
  function _aprobarExt(idAlerta) {
    if (!idAlerta || _accionEnVuelo['ext_' + idAlerta]) return;
    _accionEnVuelo['ext_' + idAlerta] = true;
    var por = 'admin';
    try { por = (_config.nombre && _config.nombre()) || (_config.idPersonal && _config.idPersonal()) || 'admin'; } catch(_){}
    _api('aprobarExtensionHorario', { idAlerta: idAlerta, aprobadoPor: por }).then(function() {
      try { sonidos.aprobado ? sonidos.aprobado() : sonidos.click(); } catch(_){}
      _toast('✅ Extensión de 1h concedida', { success: true });
      _refrescarBadge(); _alertasCargar(false);
    }).catch(function(e) { _toast('❌ ' + _esc(e && e.message), { error: true }); })
      .then(function(){ delete _accionEnVuelo['ext_' + idAlerta]; });
  }
  function _rechazarExt(idAlerta) {
    if (!idAlerta || _accionEnVuelo['ext_' + idAlerta]) return;
    _accionEnVuelo['ext_' + idAlerta] = true;
    var por = 'admin';
    try { por = (_config.nombre && _config.nombre()) || (_config.idPersonal && _config.idPersonal()) || 'admin'; } catch(_){}
    _api('rechazarExtensionHorario', { idAlerta: idAlerta, aprobadoPor: por }).then(function() {
      try { sonidos.click(); } catch(_){}
      _toast('Solicitud de extensión rechazada', {});
      _refrescarBadge(); _alertasCargar(false);
    }).catch(function(e) { _toast('❌ ' + _esc(e && e.message), { error: true }); })
      .then(function(){ delete _accionEnVuelo['ext_' + idAlerta]; });
  }

  function _alertasRender(force) {
    var body = document.getElementById('segAlertasBody');
    var sub  = document.getElementById('segAlertasSub');
    if (!body) return;
    var disps = _alertasState.dispositivos || [];
    var exts  = _alertasState.extensiones || [];   // [511] solicitudes de extensión de horario
    // [dueño 2026-07-16] SOLO solicitudes de acceso (PENDIENTE_APROBACION). Un suspendido no es accionable
    // desde el buzón (pide reactivación con su botón → cae aquí como PENDIENTE). MOS solo lo ve/aprueba el MASTER.
    var rolUser = '';
    try { rolUser = String((_config.rol && _config.rol()) || '').toUpperCase(); } catch(_){}
    var esMaster = rolUser === 'MASTER';
    var lista = disps.filter(function(d) {
      if (String(d.Estado || '').toUpperCase() !== 'PENDIENTE_APROBACION') return false;
      if (!esMaster) { var a = String(d.App || '').toUpperCase(); if (a === 'MOS' || a === 'PROYECTOMOS') return false; }
      return true;
    });
    // [anti-parpadeo] firma de la lista (incluye extensiones); si no cambió y no es forzado, NO re-dibuja.
    var sig = lista.map(function(d){ return String(d.ID_Dispositivo||'') + ':' + String(d.Estado||''); }).join(',')
            + '|EXT:' + exts.map(function(e){ return String(e.idAlerta||'') + ':' + String(e.estado||''); }).join(',');
    if (!force && sig === _alertasLastSig) return;
    _alertasLastSig = sig;
    var total = lista.length + exts.length;
    if (sub) sub.textContent = (total === 0)
      ? 'sin solicitudes pendientes'
      : (total + ' solicitud' + (total > 1 ? 'es' : '')
         + (exts.length && !lista.length ? ' de extensión' : (exts.length ? '' : ' de acceso')));
    if (total === 0) {
      body.innerHTML = '<div style="text-align:center;color:#34d399;padding:30px 0;font-size:14px">✅ Sin solicitudes pendientes<br><small style="color:#64748b">Los accesos de equipos y las extensiones de horario aparecerán acá al instante</small></div>';
      return;
    }
    // [511] Sección de EXTENSIONES DE HORARIO (arriba) → cualquier admin aprueba 1h al equipo.
    var extHtml = exts.map(_renderExtCard).join('');
    body.innerHTML = extHtml + lista.map(function(d) {
      var est = String(d.Estado || '').toUpperCase();
      var chipCls = est === 'ACTIVO' ? 'seg-chip-ok'
                  : est === 'PENDIENTE_APROBACION' ? 'seg-chip-warn'
                  : est === 'SUSPENDIDO' ? 'seg-chip-error'
                  : 'seg-chip-info';
      var diasInactivo = '';
      if (d.Ultima_Conexion) {
        var ms = Date.now() - new Date(d.Ultima_Conexion).getTime();
        if (!isNaN(ms)) diasInactivo = Math.floor(ms / (24 * 60 * 60 * 1000)) + 'd';
      }
      var actions = '';
      if (est === 'PENDIENTE_APROBACION') {
        actions = ''
          + '<button class="seg-btn seg-btn-ok" style="flex:2" onclick="SeguridadSystem._aprobar(\'' + _esc(d.ID_Dispositivo) + '\')">✓ Aprobar</button>'
          + '<button class="seg-btn seg-btn-info" style="flex:1" title="Renombrar" onclick="SeguridadSystem._renombrar(\'' + _esc(d.ID_Dispositivo) + '\')">✏</button>'
          + '<button class="seg-btn seg-btn-warn" style="flex:1" onclick="SeguridadSystem._rechazar(\'' + _esc(d.ID_Dispositivo) + '\')">✗ Rechazar</button>';
      } else if (est === 'SUSPENDIDO') {
        actions = ''
          + '<button class="seg-btn seg-btn-ok" onclick="SeguridadSystem._reactivar(\'' + _esc(d.ID_Dispositivo) + '\')">✓ Reactivar</button>'
          + '<button class="seg-btn seg-btn-warn" onclick="SeguridadSystem._desbloqueoTemp(\'' + _esc(d.ID_Dispositivo) + '\',\'' + _esc(d.Nombre_Equipo || '') + '\')">🚨 Desbloqueo temp</button>';
      } else {
        actions = ''
          + '<button class="seg-btn seg-btn-warn" onclick="SeguridadSystem._desbloqueoTemp(\'' + _esc(d.ID_Dispositivo) + '\',\'' + _esc(d.Nombre_Equipo || '') + '\')">🚨 Desbloqueo temp</button>';
      }
      var _tipo = _tipoDispo(d.User_Agent);
      var _av = _appVisual(d.App);
      var _lin = _lineaSesion({ solicitante: d.Ultima_Sesion }, { ultimaConexion: d.Ultima_Conexion });
      var _chipTxt = est === 'PENDIENTE_APROBACION' ? '🆕 NUEVO EQUIPO' : est;
      return ''
        + '<div class="seg-card" style="display:block">'
        +   '<div class="seg-card-row" style="align-items:flex-start">'
        +     '<div style="font-size:30px;line-height:1;margin-top:2px">' + _av.ico + '</div>'
        +     '<div style="flex:1;min-width:0">'
        +       '<div class="seg-card-titulo" style="color:' + _av.color + '">' + _esc(_av.label)
        +         ' <span style="font-weight:400;color:#94a3b8;font-size:12px">· ' + _tipo.ico + ' ' + _tipo.label
        +         (d.Nombre_Equipo ? ' · ' + _esc(d.Nombre_Equipo) : '') + '</span></div>'
        +       '<div class="seg-card-sub" style="margin-top:3px">' + _lin + '</div>'
        +       '<div style="font-size:10px;color:#64748b;margin-top:4px">última conexión ' + _humanizarFecha(d.Ultima_Conexion)
        +         (diasInactivo ? ' (' + diasInactivo + ')' : '') + ' · equipo nº ' + _esc(String(d.ID_Dispositivo || '').substring(0, 8)) + '</div>'
        +     '</div>'
        +     '<span class="seg-chip ' + chipCls + '" style="white-space:nowrap">' + _chipTxt + '</span>'
        +   '</div>'
        +   '<div class="seg-card-actions" style="display:flex;gap:8px;margin-top:10px">' + actions + '</div>'
        + '</div>';
    }).join('');
  }
  function _alertasCerrar() {
    if (_alertasPollTimer) { clearInterval(_alertasPollTimer); _alertasPollTimer = null; }
    var ov = document.getElementById('segAlertasOverlay');
    if (ov) { ov.style.animation = 'seg-out .22s ease-out forwards'; setTimeout(function(){ ov.remove(); }, 220); }
  }

  // Acciones admin — [CERO-GAS] escritura DIRECTA a la sombra vía RPCs probados (mos.aprobar_dispositivo /
  // revocar_dispositivo, sin gate de claim, barrera = bcrypt) con PROMPT DE CLAVE. Antes iban por GAS SIN clave
  // (cualquiera en el panel aprobaba) → esto es cero-GAS + más seguro. Los RPCs escriben la sombra autoritativa
  // (MOS_DISPOSITIVOS_DIRECTO=1) → el resembrado espeja a la Hoja para lectores legacy.
  var _accionEnVuelo = {};   // lock anti doble-click por deviceId+action
  // Pide clave admin (8 díg) y ejecuta el RPC de device-write. Cero-fallback (sin DeviceAuth → error claro).
  function _deviceAuthWrite(rpcFn, extraParams, id, okMsg, subtitulo) {
    var lockKey = rpcFn + '_' + id;
    if (_accionEnVuelo[lockKey]) return Promise.resolve();
    return _modalPrompt({
      title: 'Confirmar con clave', subtitle: subtitulo || 'Requiere clave de administrador',
      label: 'Clave admin (8 dígitos):', type: 'password', maxlength: 8, placeholder: '••••••••', emoji: '🔒'
    }).then(function(clave) {
      if (clave === null) return;   // cancelado
      if (!/^\d{8}$/.test(String(clave || ''))) { _toast('⚠ Clave debe ser 8 dígitos', { error: true }); return; }
      if (!window.DeviceAuth || typeof DeviceAuth.rpc !== 'function') { _toast('❌ Auth no disponible', { error: true }); return; }
      _accionEnVuelo[lockKey] = true;
      sonidos.click();
      var params = Object.assign({ id_dispositivo: String(id), clave_admin: String(clave), app: _config.app }, extraParams || {});
      var _libera = function() { delete _accionEnVuelo[lockKey]; };
      return DeviceAuth.rpc(rpcFn, params).then(function(r) {
        if (r && r.ok === false) { _toast('❌ ' + _esc(r.error || 'Error'), { error: true }); return; }
        if (r && r.autorizado === false) { sonidos.rechazado(); _toast('❌ ' + _esc(r.error || 'Clave incorrecta'), { error: true }); return; }
        // [dueño 2026-07-15] tiempo real: si otro admin ya lo aprobó (activación atómica server), avisar sin re-cantar éxito.
        if (r && r.ya_aprobado) { _toast('ℹ Ya lo aprobó otro admin', {}); _alertasCargar(false); return; }
        sonidos.aprobado(); _toast(okMsg, { success: true }); _alertasCargar(false);
      }).catch(function(e) { sonidos.rechazado(); _toast('❌ ' + _esc(e.message), { error: true }); })
        .then(_libera, _libera);
    });
  }
  // [849] El BUZÓN es el camino remoto: quien aprueba acá no está delante del equipo.
  // Se marca `origen: 'PANEL'` para que el aviso diga "aprobado desde el panel" y no se
  // confunda con una reactivación in situ.
  function _aprobar(id) {
    return _deviceAuthWrite('aprobar_dispositivo', { origen: 'PANEL' }, id, '✅ Dispositivo aprobado', 'Aprobar dispositivo pendiente');
  }
  function _renombrar(id) {
    _modalPrompt({
      title: 'Renombrar dispositivo',
      label: 'Nuevo nombre:',
      placeholder: 'Ej: Caja 1 · TV Almacén',
      emoji: '✏'
    }).then(function(nombre) {
      if (!nombre || !nombre.trim()) return;
      _deviceAuthWrite('aprobar_dispositivo', { nombre_equipo: nombre, origen: 'PANEL' }, id,
        '✅ Dispositivo aprobado como "' + _esc(nombre) + '"', 'Aprobar y renombrar');
    });
  }
  function _rechazar(id) {
    _modalConfirm({
      title: 'Rechazar dispositivo',
      message: 'El dispositivo quedará bloqueado y no podrá acceder.',
      okLabel: 'Rechazar',
      emoji: '✗'
    }).then(function(ok) {
      if (!ok) return;
      _deviceAuthWrite('revocar_dispositivo', { nuevo_estado: 'INACTIVO' }, id, '🗑 Dispositivo rechazado', 'Rechazar dispositivo');
    });
  }
  function _reactivar(id) {
    _deviceAuthWrite('aprobar_dispositivo', { es_reactivar: true, origen: 'PANEL' }, id, '✅ Dispositivo reactivado', 'Reactivar dispositivo suspendido');
  }

  // ════════════════════════════════════════════════════════════
  // MODAL Desbloqueo Temporal de Emergencia
  // ════════════════════════════════════════════════════════════
  function _desbloqueoTemp(deviceId, nombre) {
    _injectCss();
    if (document.getElementById('segDesbOverlay')) return;
    document.body.insertAdjacentHTML('beforeend', ''
      + '<div class="seg-overlay" id="segDesbOverlay" style="z-index:99996">'
      +   '<div class="seg-modal" style="max-width:480px;border-color:rgba(248,113,113,.5)">'
      +     '<div class="seg-head" style="background:linear-gradient(135deg,rgba(248,113,113,.15),rgba(220,38,38,.05))">'
      +       '<div class="seg-emoji">🚨</div>'
      +       '<div style="flex:1;min-width:0">'
      +         '<div class="seg-h1" style="color:#fca5a5">DESBLOQUEO TEMPORAL</div>'
      +         '<div class="seg-sub">' + _esc(nombre || String(deviceId || '').substring(0, 12)) + '</div>'
      +       '</div>'
      +     '</div>'
      +     '<div class="seg-body">'
      +       '<div style="background:rgba(248,113,113,.08);border:1px solid rgba(248,113,113,.3);border-radius:8px;padding:10px;font-size:12px;color:#fca5a5">'
      +         '⚠ Solo para emergencias (sospecha de fraude, soporte temporal, etc). Después del periodo el dispositivo VUELVE a bloquearse automáticamente.'
      +       '</div>'
      +       '<div><label style="font-size:11px;color:#94a3b8;font-weight:700">Razón:</label>'
      +       '<textarea class="seg-input" id="segDesbRazon" rows="2" placeholder="Ej: cliente reclamó, soporte tec urgente..."></textarea></div>'
      +       '<div><label style="font-size:11px;color:#94a3b8;font-weight:700">Duración:</label>'
      +       '<div style="display:flex;gap:6px;margin-top:4px">'
      +         '<button class="seg-btn seg-btn-info" onclick="SeguridadSystem._desbDur(0.5)" id="segDesbB05">30 min</button>'
      +         '<button class="seg-btn seg-btn-info" onclick="SeguridadSystem._desbDur(2)" id="segDesbB2">2 horas</button>'
      +         '<button class="seg-btn seg-btn-info" onclick="SeguridadSystem._desbDur(12)" id="segDesbB12">Hasta fin del día</button>'
      +       '</div></div>'
      +       '<div><label style="font-size:11px;color:#94a3b8;font-weight:700">Clave Admin (8 dig):</label>'
      +       '<input class="seg-input" id="segDesbClave" type="password" maxlength="8" placeholder="• • • • • • • •" style="text-align:center;letter-spacing:6px;font-family:monospace;font-size:18px"></div>'
      +     '</div>'
      +     '<div style="padding:14px 22px;border-top:1px solid #1e293b;display:flex;gap:8px">'
      +       '<button class="seg-btn seg-btn-warn" style="flex:1" onclick="SeguridadSystem._desbCerrar()">Cancelar</button>'
      +       '<button class="seg-btn seg-btn-primary" style="flex:2" onclick="SeguridadSystem._desbConfirmar(\'' + _esc(deviceId) + '\')">Confirmar desbloqueo</button>'
      +     '</div>'
      +   '</div>'
      + '</div>');
    window._segDesbDuracion = 2;
    _desbDur(2);
  }
  function _desbDur(h) {
    window._segDesbDuracion = h;
    document.querySelectorAll('#segDesbOverlay .seg-btn-info, #segDesbOverlay .seg-btn-primary').forEach(function(b) {
      if (b.id && b.id.indexOf('segDesbB') === 0) {
        b.classList.remove('seg-btn-primary');
        b.classList.add('seg-btn-info');
      }
    });
    var id = h === 0.5 ? 'segDesbB05' : h === 2 ? 'segDesbB2' : 'segDesbB12';
    var b = document.getElementById(id);
    if (b) { b.classList.remove('seg-btn-info'); b.classList.add('seg-btn-primary'); }
  }
  function _desbConfirmar(deviceId) {
    var razon = (document.getElementById('segDesbRazon') || {}).value || '';
    var clave = (document.getElementById('segDesbClave') || {}).value || '';
    if (!razon.trim()) { _toast('⚠ Ingresa una razón', { error: true }); return; }
    if (!/^\d{8}$/.test(clave)) { _toast('⚠ Clave debe ser 8 dígitos', { error: true }); return; }
    sonidos.click();
    if (!window.DeviceAuth || typeof DeviceAuth.rpc !== 'function') { _toast('❌ Auth no disponible', { error: true }); return; }
    // [CERO-GAS #26 acción] RPC directo mos.desbloquear_temporal_dispositivo (SQL 354, clave bcrypt server-side).
    // La sombra queda ACTIVO + desbloqueo_temporal_hasta; el cron mos-revertir-desbloqueos re-suspende al vencer.
    DeviceAuth.rpc('desbloquear_temporal_dispositivo', {
      deviceId: deviceId, claveAdmin: clave, razon: razon,
      duracionHoras: window._segDesbDuracion || 2
    }).then(function(r) {
      if (r && r.ok === false) { sonidos.rechazado(); _toast('❌ ' + _esc(r.error || 'Error'), { error: true }); return; }
      var d = (r && r.data) ? r.data : r;
      if (d && d.autorizado === false) {
        sonidos.rechazado();
        _toast('❌ ' + _esc(d.error || 'Clave incorrecta'), { error: true });
        return;
      }
      sonidos.aprobado();
      _toast('✅ Desbloqueo temporal hasta ' + String(d.hasta).substring(11, 16), { success: true });
      // [CERO-GAS #26] Push a admins-MOS desde el frontend (reemplaza _enviarPushTodos del GAS). Fire-and-forget.
      try {
        if (typeof _config.pushAudiencia === 'function') {
          _config.pushAudiencia({ roles: ['MASTER','ADMINISTRADOR','ADMIN'] },
            '🚨 Desbloqueo TEMPORAL de dispositivo',
            'Hasta ' + String(d.hasta).substring(11, 16) + ' · ' + (d.autorizadoPor || ''),
            { tipo: 'desbloqueo_temp' });
        }
      } catch(_){}
      _desbCerrar();
      if (document.getElementById('segAlertasOverlay')) _alertasCargar(false);
      _refrescarBadge();
    }).catch(function(e) { sonidos.rechazado(); _toast('❌ ' + _esc(e.message), { error: true }); });
  }
  function _desbCerrar() {
    var ov = document.getElementById('segDesbOverlay');
    if (ov) { ov.style.animation = 'seg-out .22s ease-out forwards'; setTimeout(function(){ ov.remove(); }, 220); }
    // [v1.0.3 FIX] Limpiar duración global para que no contamine la próxima invocación
    try { delete window._segDesbDuracion; } catch(_) { window._segDesbDuracion = undefined; }
  }

  // ════════════════════════════════════════════════════════════
  // MODAL Solicitar Acceso (operador WH/ME)
  // ════════════════════════════════════════════════════════════
  function abrirModalSolicitarAcceso(opts) {
    opts = opts || {};
    _injectCss();
    if (document.getElementById('segSolOverlay')) return;
    document.body.insertAdjacentHTML('beforeend', ''
      + '<div class="seg-overlay" id="segSolOverlay">'
      +   '<div class="seg-modal" style="max-width:520px">'
      +     '<div class="seg-head">'
      +       '<div class="seg-emoji">📱</div>'
      +       '<div style="flex:1;min-width:0">'
      +         '<div class="seg-h1">DISPOSITIVO NO AUTORIZADO</div>'
      +         '<div class="seg-sub">Pide aprobación para acceder a la app</div>'
      +       '</div>'
      +     '</div>'
      +     '<div class="seg-body">'
      +       '<div class="seg-card" style="border-color:rgba(99,102,241,.4)">'
      +         '<div class="seg-card-titulo">🔓 IN-SITU (admin presente)</div>'
      +         '<div class="seg-card-sub" style="margin-bottom:8px">El admin escribe su clave 8 dig en este dispositivo.</div>'
      +         '<input class="seg-input" id="segSolClave" type="password" maxlength="8" placeholder="• • • • • • • •" style="text-align:center;letter-spacing:6px;font-family:monospace;font-size:18px;margin-bottom:8px">'
      +         '<button class="seg-btn seg-btn-primary" style="width:100%" onclick="SeguridadSystem._solInSitu()">Aprobar in-situ</button>'
      +       '</div>'
      +       '<div class="seg-card" style="border-color:rgba(251,191,36,.4)">'
      +         '<div class="seg-card-titulo">🌐 REMOTO (admin a distancia)</div>'
      +         '<div class="seg-card-sub" style="margin-bottom:8px">Le envío al admin · él aprueba desde MOS · esperas aquí hasta recibir aprobación.</div>'
      +         '<button class="seg-btn seg-btn-primary" style="width:100%;background:linear-gradient(135deg,#fbbf24,#f59e0b);border-color:#fbbf24;color:#0a1424" onclick="SeguridadSystem._solRemoto()">Enviar solicitud al admin</button>'
      +       '</div>'
      +     '</div>'
      +   '</div>'
      + '</div>');
  }
  function _solInSitu() {
    var clave = (document.getElementById('segSolClave') || {}).value || '';
    if (!/^\d{8}$/.test(clave)) { _toast('⚠ Clave debe ser 8 dígitos', { error: true }); return; }
    sonidos.click();
    var deviceId = (window.WH_CONFIG && window.WH_CONFIG.deviceId)
                || localStorage.getItem('mosexpress_deviceId')
                || localStorage.getItem('wh_device_id') || '';
    if (!window.DeviceAuth || typeof DeviceAuth.rpc !== 'function') { _toast('❌ Auth no disponible', { error: true }); return; }
    // [CERO-GAS] Aprobación in-situ → RPC probado mos.aprobar_dispositivo (clave bcrypt server-side, escribe la
    // sombra autoritativa que lee mint/verificar). Reemplaza el GAS aprobarDispositivoEnSitu.
    DeviceAuth.rpc('aprobar_dispositivo', {
      id_dispositivo: deviceId,
      clave_admin: clave,
      app: _config.app,
      nombre_equipo: navigator.userAgent.substring(0, 60),
      origen: 'INSITU'   // [849] aprobación con el equipo delante
    }).then(function(r) {
      if (r && r.ok === false) { sonidos.rechazado(); _toast('❌ ' + _esc(r.error || 'Error'), { error: true }); return; }
      var d = (r && r.data) ? r.data : r;
      if (d && d.autorizado === false) {
        sonidos.rechazado();
        _toast('❌ ' + _esc(d.error || 'Clave incorrecta'), { error: true });
        return;
      }
      sonidos.aprobado();
      _toast('✅ Aprobado por ' + (d.aprobadoPor || d.nombre || 'admin') + '. Recargando...', { success: true });
      setTimeout(function() { window.location.reload(); }, 1800);
    }).catch(function(e) { sonidos.rechazado(); _toast('❌ ' + _esc(e.message), { error: true }); });
  }
  function _solRemoto() {
    sonidos.click();
    // El registro como PENDIENTE ya se hizo en consultarEstadoDispositivo (auto-crea
    // PENDIENTE_APROBACION cuando consulta un deviceId nuevo).
    // [512] Un pendiente NO tiene login aún → el buzón mostraría "Sin nombre". Pedimos el PIN
    // del solicitante para IDENTIFICARLO (identificar_solicitante estampa su nombre en el device)
    // → el admin ve QUIÉN pide en la alerta flotante. Best-effort: si cancela o el PIN no matchea,
    // igual se envía la solicitud (queda "Sin nombre", como antes).
    _modalPrompt({
      title: '¿Quién solicita?',
      label: 'Tu PIN (para que el admin sepa quién pide acceso):',
      type: 'password', maxlength: 8, placeholder: '••••', emoji: '👤'
    }).then(function(pin) {
      var _dev = '';
      try {
        _dev = (window.DeviceAuth && DeviceAuth.deviceId && DeviceAuth.deviceId())
            || localStorage.getItem('wh_device_id')
            || localStorage.getItem('mosexpress_deviceId')
            || localStorage.getItem('mos_device_id') || '';
      } catch(_){}
      if (pin && /^\d{3,8}$/.test(String(pin)) && _dev && window.DeviceAuth && typeof DeviceAuth.rpc === 'function') {
        try { DeviceAuth.rpc('identificar_solicitante', { deviceId: _dev, pin: String(pin) }).catch(function(){}); } catch(_){}
      }
      var ov = document.getElementById('segSolOverlay'); if (ov) ov.remove();
      _esperandoAprobacion();
    });
  }
  function _esperandoAprobacion() {
    // [v1.0.3 FIX] Limpiar timer huérfano de invocación previa
    if (window._segEspTimer) { try { clearInterval(window._segEspTimer); } catch(_){} window._segEspTimer = null; }
    window._segEspPollingActive = false;
    document.body.insertAdjacentHTML('beforeend', ''
      + '<div class="seg-overlay" id="segEspOverlay">'
      +   '<div class="seg-modal" style="max-width:460px">'
      +     '<div class="seg-head">'
      +       '<div class="seg-emoji"><span class="seg-spin">◐</span></div>'
      +       '<div style="flex:1"><div class="seg-h1">ESPERANDO APROBACIÓN</div><div class="seg-sub" id="segEspSub">enviada · 0 seg</div></div>'
      +     '</div>'
      +     '<div class="seg-body">'
      +       '<div style="text-align:center;padding:20px 0">'
      +         '<div style="font-size:48px"><span class="seg-spin">◐</span></div>'
      +         '<div style="margin-top:14px;font-size:13px;color:#cbd5e1">Tu solicitud llegó al admin.</div>'
      +         '<div style="margin-top:4px;font-size:13px;color:#cbd5e1">Esperando que la apruebe.</div>'
      +         '<div style="margin-top:14px;font-size:11px;color:#64748b">Cuando te aprueben sonará un chime y entrarás automático.</div>'
      +       '</div>'
      +     '</div>'
      +     '<div style="padding:14px 22px;border-top:1px solid #1e293b">'
      +       '<button class="seg-btn seg-btn-warn" style="width:100%" onclick="SeguridadSystem._espCerrar()">Cancelar y volver</button>'
      +     '</div>'
      +   '</div>'
      + '</div>');
    window._segEspInicio = Date.now();
    window._segEspTimer = setInterval(function() {
      var sec = Math.floor((Date.now() - window._segEspInicio) / 1000);
      var sub = document.getElementById('segEspSub');
      if (sub) sub.textContent = 'enviada · ' + (sec < 60 ? sec + ' seg' : Math.floor(sec / 60) + ' min ' + (sec % 60) + ' seg');
      // [v1.0.3 FIX] Anti-overlap: si polling anterior aún en vuelo, saltar tick
      if (window._segEspPollingActive) return;
      window._segEspPollingActive = true;
      // [CERO-GAS] Polling de estado → RPC mos.consultar_estado_dispositivo (via DeviceAuth.rpc,
      // cargado en las 3 apps). Antes _config.apiPost('consultarEstadoDispositivo') resolvía al GAS.
      var deviceId = (window.WH_CONFIG && window.WH_CONFIG.deviceId)
                  || localStorage.getItem('mosexpress_deviceId')
                  || localStorage.getItem('wh_device_id') || '';
      var _poll = (window.DeviceAuth && typeof DeviceAuth.rpc === 'function')
        ? DeviceAuth.rpc('consultar_estado_dispositivo', { deviceId: deviceId })
        : Promise.reject(new Error('DeviceAuth no disponible'));
      _poll.then(function(r) {
        var d = (r && r.data ? r.data : r);
        if (d && String(d.estado).toUpperCase() === 'ACTIVO') {
          clearInterval(window._segEspTimer);
          window._segEspTimer = null;
          sonidos.aprobado();
          var sub2 = document.getElementById('segEspOverlay');
          if (sub2) sub2.innerHTML = ''
            + '<div class="seg-modal" style="max-width:460px;text-align:center;padding:40px">'
            +   '<div style="font-size:72px">🎉</div>'
            +   '<div style="font-size:18px;font-weight:900;color:#34d399;margin-top:10px">¡APROBADO!</div>'
            +   '<div style="font-size:12px;color:#cbd5e1;margin-top:10px">Iniciando aplicación…</div>'
            + '</div>';
          setTimeout(function() { window.location.reload(); }, 2000);
        }
      }).catch(function() {})
        .then(function() { window._segEspPollingActive = false; });
    }, 3000);
  }
  function _espCerrar() {
    if (window._segEspTimer) clearInterval(window._segEspTimer);
    var ov = document.getElementById('segEspOverlay');
    if (ov) ov.remove();
  }

  // ════════════════════════════════════════════════════════════
  // WIDGET "Mi horario" en dashboard WH
  // ════════════════════════════════════════════════════════════
  var _widgetTimer = null;
  var _widgetCierreHoy = null;  // "HH:MM" string
  var _widgetAlertas30 = false;
  var _widgetAlertas5 = false;
  var _widgetUltimoDia = null;  // [v1.0.1 FIX] YYYY-MM-DD para resetear alertas al cambiar de día

  function arrancarWidgetMiHorario(containerId) {
    _injectCss();
    var refresh = function() {
      _api('verificarHorario', { idPersonal: _config.idPersonal(), rol: _config.rol() }).then(function(d) {
        if (!d || !d.permitido) { _widgetCierreHoy = null; _widgetRender(containerId); return; }
        _widgetCierreHoy = d.cierre || null;
        _widgetRender(containerId);
      }).catch(function() {});
    };
    refresh();
    if (_widgetTimer) clearInterval(_widgetTimer);
    _widgetTimer = setInterval(function() { _widgetRender(containerId); }, 60000);
  }
  function _widgetRender(containerId) {
    var cont = document.getElementById(containerId);
    if (!cont) return;
    if (!_widgetCierreHoy) {
      cont.innerHTML = '<div class="seg-widget"><span class="seg-widget-icono">🕐</span><div class="seg-widget-text"><span class="seg-widget-titulo">Sin horario</span><span class="seg-widget-tiempo">—</span></div></div>';
      return;
    }
    var partes = String(_widgetCierreHoy).split(':');
    var hh = parseInt(partes[0]) || 0;
    var mm = parseInt(partes[1]) || 0;
    var ahora = new Date();
    // [v1.0.1 FIX] Resetear flags de alerta si cambió el día calendario
    // [v1.0.4 FIX] padStart para consistencia ('2026-6-3' vs '2026-06-03')
    var hoyKey = ahora.getFullYear() + '-'
               + String(ahora.getMonth() + 1).padStart(2, '0') + '-'
               + String(ahora.getDate()).padStart(2, '0');
    if (_widgetUltimoDia !== hoyKey) {
      _widgetAlertas30 = false;
      _widgetAlertas5 = false;
      _widgetUltimoDia = hoyKey;
    }
    var cierreFecha = new Date();
    cierreFecha.setHours(hh, mm, 0, 0);
    // [v1.0.2 FIX] Si el cierre es ANTES que ahora (cruza medianoche),
    // sumar 1 día al cierre (turno noche 14:00-02:00, son las 23:00 → cierre mañana 02:00)
    if (cierreFecha.getTime() < ahora.getTime() && hh < 12) {
      cierreFecha.setDate(cierreFecha.getDate() + 1);
    }
    var diff = (cierreFecha.getTime() - ahora.getTime()) / 60000;  // min
    if (diff <= 0) {
      cont.innerHTML = '<div class="seg-widget urgente" onclick="SeguridadSystem.abrirModalHorarioOperador()"><span class="seg-widget-icono">🌙</span><div class="seg-widget-text"><span class="seg-widget-titulo">Fuera de horario</span><span class="seg-widget-tiempo">Cerrado</span></div></div>';
      return;
    }
    var horasRest = Math.floor(diff / 60);
    var minRest   = Math.floor(diff % 60);
    var texto = horasRest > 0 ? (horasRest + 'h ' + minRest + 'm') : (minRest + ' min');
    var urgente = diff < 30;
    // [v1.0.3 FIX] Alertas con umbral: dispara una vez al ENTRAR a la ventana.
    // Antes era ventana 1 min (29 < diff < 31), que con polling 60s podía saltarse.
    if (diff <= 30 && !_widgetAlertas30) {
      _widgetAlertas30 = true;
      _toast('⚠ Quedan ' + Math.ceil(diff) + ' min para cerrar tu jornada', { error: true });
      sonidos.warning();
    }
    if (diff <= 5 && !_widgetAlertas5) {
      _widgetAlertas5 = true;
      _toast('🚨 Quedan ' + Math.ceil(diff) + ' min para cerrar tu jornada', { error: true, duracion: 8000 });
      sonidos.urgente();
    }
    cont.innerHTML = ''
      + '<div class="seg-widget' + (urgente ? ' urgente' : '') + '" onclick="SeguridadSystem.abrirModalHorarioOperador()">'
      +   '<span class="seg-widget-icono">' + (urgente ? '⚠' : '🕐') + '</span>'
      +   '<div class="seg-widget-text">'
      +     '<span class="seg-widget-titulo">' + (urgente ? 'CIERRE PRÓXIMO' : 'Tu jornada') + '</span>'
      +     '<span class="seg-widget-tiempo">' + texto + '</span>'
      +   '</div>'
      + '</div>';
  }

  function abrirModalHorarioOperador() {
    _injectCss();
    if (document.getElementById('segHorOverlay')) return;
    _api('verificarHorario', { idPersonal: _config.idPersonal(), rol: _config.rol() }).then(function(d) {
      var permitido = d && d.permitido;
      var apertura = d && d.apertura || '—';
      var cierre   = d && d.cierre || '—';
      var fuente   = d && d.fuente || 'app';
      document.body.insertAdjacentHTML('beforeend', ''
        + '<div class="seg-overlay" id="segHorOverlay">'
        +   '<div class="seg-modal" style="max-width:440px">'
        +     '<div class="seg-head">'
        +       '<div class="seg-emoji">🕐</div>'
        +       '<div style="flex:1"><div class="seg-h1">TU HORARIO</div><div class="seg-sub">' + (fuente === 'custom' ? 'Horario personalizado' : 'Horario general de la app') + '</div></div>'
        +     '</div>'
        +     '<div class="seg-body" style="text-align:center">'
        +       '<div style="font-size:13px;color:#94a3b8">Hoy</div>'
        +       '<div style="font-size:32px;font-weight:900;color:#fbbf24;font-family:Consolas,monospace;margin:8px 0">' + apertura + ' — ' + cierre + '</div>'
        +       (permitido ? '<div class="seg-chip seg-chip-ok">🟢 Estás en horario</div>' : '<div class="seg-chip seg-chip-error">🔴 Fuera de horario</div>')
        +     '</div>'
        +     '<div style="padding:14px 22px;border-top:1px solid #1e293b">'
        +       '<button class="seg-btn seg-btn-warn" style="width:100%" onclick="SeguridadSystem._horCerrar()">Cerrar</button>'
        +     '</div>'
        +   '</div>'
        + '</div>');
    });
  }
  function _horCerrar() {
    var ov = document.getElementById('segHorOverlay');
    if (ov) { ov.style.animation = 'seg-out .22s ease-out forwards'; setTimeout(function(){ ov.remove(); }, 220); }
  }

  // ════════════════════════════════════════════════════════════
  // MODAL Fuera de horario + solicitar extensión + notif al abrir
  // ════════════════════════════════════════════════════════════
  // ══ [UNIFICADO 2026-07-20 · pedido dueño] PANTALLA ÚNICA DE BLOQUEO fuera-de-horario ══
  // Fullscreen, NO descartable (antes "Cerrar y volver" dejaba la app usable detrás = agujero).
  // Countdown vivo + panel "🔓 Opciones de acceso" desplegable (in-situ / remoto / avisarme).
  // ANTI-F5: al mostrarse persiste el veredicto en localStorage (seg_fuera_cache_<app>) y
  // enforceBoot() lo re-aplica AL INSTANTE en cada carga evaluando el horario con reloj LOCAL
  // (sin esperar red). Se limpia solo cuando: el reloj entra a la ventana permitida, una
  // extensión se activa, o el server confirma permitido (horarioPermitido()).
  var _fueraTick = null;
  function _fueraCacheKey() { return 'seg_fuera_cache_' + ((_config && _config.app) || 'app'); }
  function _hhmmAMin(t) {
    var m = String(t || '').match(/^(\d{1,2}):(\d{2})/);
    return m ? (parseInt(m[1],10) * 60 + parseInt(m[2],10)) : null;
  }
  // ¿El reloj local está DENTRO de la ventana [apertura, cierre)? null si horario ilegible.
  function _dentroDeVentana(apertura, cierre) {
    var a = _hhmmAMin(apertura), c = _hhmmAMin(cierre);
    if (a == null || c == null) return null;
    var now = new Date(); var mm = now.getHours() * 60 + now.getMinutes();
    return (a <= c) ? (mm >= a && mm < c) : (mm >= a || mm < c);   // soporta ventana que cruza medianoche
  }
  function _fueraCountdownTxt(apertura) {
    var a = _hhmmAMin(apertura);
    if (a == null) return '';
    var now = new Date(); var mm = now.getHours() * 60 + now.getMinutes();
    var falta = a - mm; if (falta <= 0) falta += 24 * 60;
    var h = Math.floor(falta / 60), m = falta % 60;
    return 'Faltan ' + (h > 0 ? h + 'h ' : '') + m + 'm para abrir';
  }
  function abrirModalFueraHorario(motivo, apertura, cierre) {
    _injectCss();
    if (document.getElementById('segFueraOverlay')) return;
    // persistir veredicto (anti-F5)
    try { localStorage.setItem(_fueraCacheKey(), JSON.stringify({ motivo: motivo || 'fuera', apertura: apertura || '', cierre: cierre || '', ts: Date.now() })); } catch(_) {}
    var app = (_config && _config.app) || '';
    var titulo = app === 'warehouseMos' ? 'ALMACÉN CERRADO' : app === 'mosExpress' ? 'POS CERRADO' : 'APP CERRADA';
    var msg = motivo === 'antes_apertura'
      ? 'Puedes acceder a partir de ' + (apertura || '—')
      : motivo === 'despues_cierre'
      ? 'La jornada cerró a las ' + (cierre || '—')
      : motivo === 'dia_cerrado'
      ? 'Hoy no es día laboral'
      : 'Acceso restringido en este momento';
    sonidos.rechazado();
    document.body.insertAdjacentHTML('beforeend', ''
      + '<div class="seg-overlay" id="segFueraOverlay" style="flex-direction:column;background:linear-gradient(160deg,rgba(30,7,12,.97),rgba(2,6,23,.98));backdrop-filter:blur(16px)">'
      +   '<div style="max-width:460px;width:100%;text-align:center;padding:10px">'
      +     '<div style="font-size:74px;line-height:1;margin-bottom:14px;filter:drop-shadow(0 8px 30px rgba(239,68,68,.35))">🌙</div>'
      +     '<div style="font-size:26px;font-weight:900;letter-spacing:.06em;color:#fca5a5">' + titulo + '</div>'
      +     '<div style="font-size:13px;color:#94a3b8;margin-top:6px">' + _esc(msg) + '</div>'
      +     '<div style="margin-top:14px;display:inline-flex;gap:8px;align-items:center;background:rgba(239,68,68,.08);border:1px solid rgba(239,68,68,.28);border-radius:999px;padding:7px 16px">'
      +       '<span style="font-size:12px;color:#e2e8f0">Horario: <b style="color:#fbbf24">' + _esc(apertura || '—') + ' – ' + _esc(cierre || '—') + '</b></span>'
      +     '</div>'
      +     '<div id="segFueraFaltan" style="font-size:12px;color:#64748b;margin-top:10px">' + _fueraCountdownTxt(apertura) + '</div>'
      +     '<style>'
      +       '.seg-lock{width:76px;height:76px;border-radius:50%;margin:24px auto 0;display:flex;align-items:center;justify-content:center;font-size:36px;background:rgba(239,68,68,.12);border:2px solid rgba(239,68,68,.4);cursor:pointer;transition:transform .15s,box-shadow .25s,background .35s,border-color .35s;animation:segLockFloat 3s ease-in-out infinite;user-select:none}'
      +       '.seg-lock:hover{transform:scale(1.14);box-shadow:0 0 0 10px rgba(239,68,68,.1);animation:segLockWiggle .5s ease-in-out}'
      +       '.seg-lock:active{transform:scale(.9)}'
      +       '.seg-lock.abierto{background:rgba(16,185,129,.15);border-color:rgba(16,185,129,.55);box-shadow:0 0 0 10px rgba(16,185,129,.1);animation:none}'
      +       '.seg-lock-ico{display:inline-block;transition:transform .3s cubic-bezier(.3,1.6,.4,1)}'
      +       '.seg-lock.abierto .seg-lock-ico{transform:rotate(-12deg) scale(1.1)}'
      +       '@keyframes segLockWiggle{0%,100%{rotate:0deg}25%{rotate:-11deg}75%{rotate:11deg}}'
      +       '@keyframes segLockFloat{0%,100%{transform:translateY(0)}50%{transform:translateY(-5px)}}'
      +       '.seg-opciones{overflow:hidden;max-height:0;opacity:0;transform:translateY(-10px);transition:max-height .45s cubic-bezier(.3,.9,.4,1),opacity .3s ease,transform .38s ease;margin-top:12px;background:rgba(15,23,42,.8);border:1px solid #1e293b;border-radius:18px;text-align:left}'
      +       '.seg-opciones.abierta{max-height:320px;opacity:1;transform:none}'
      +       '.seg-opciones .seg-btn{opacity:0;transform:translateY(6px);transition:opacity .3s ease,transform .3s ease}'
      +       '.seg-opciones.abierta .seg-btn{opacity:1;transform:none}'
      +       '.seg-opciones.abierta .seg-btn:nth-child(1){transition-delay:.10s}'
      +       '.seg-opciones.abierta .seg-btn:nth-child(2){transition-delay:.18s}'
      +       '.seg-opciones.abierta .seg-btn:nth-child(3){transition-delay:.26s}'
      +       '@media (prefers-reduced-motion:reduce){.seg-lock{animation:none}.seg-opciones,.seg-opciones .seg-btn{transition:none}}'
      +     '</style>'
      +     '<div class="seg-lock" id="segFueraLock" onclick="SeguridadSystem._fueraToggleOpciones()" title="Opciones de acceso" role="button" aria-label="Opciones de acceso">'
      +       '<span class="seg-lock-ico" id="segFueraLockIco">🔒</span>'
      +     '</div>'
      +     '<div id="segFueraLockHint" style="font-size:11px;color:#64748b;margin-top:10px">Toca el candado · opciones de acceso</div>'
      +     '<div id="segFueraOpciones" class="seg-opciones" style="padding:12px">'
      +       '<button class="seg-btn seg-btn-primary" style="width:100%" onclick="SeguridadSystem._fueraExtenderInSitu()">🔑 Activar in-situ (admin o master presente)</button>'
      +       '<button class="seg-btn seg-btn-secondary" style="width:100%;margin-top:8px" onclick="SeguridadSystem._fueraSolicitarExtension()">📨 Solicitar permiso remoto (1 hora)</button>'
      +       '<button class="seg-btn seg-btn-info" style="width:100%;margin-top:8px" onclick="SeguridadSystem._fueraNotificarme(\'' + _esc(apertura || '') + '\')">🔔 Avisarme cuando abra</button>'
      +     '</div>'
      +   '</div>'
      + '</div>');
    // countdown vivo + auto-desbloqueo cuando el reloj ENTRA a la ventana
    if (_fueraTick) clearInterval(_fueraTick);
    _fueraTick = setInterval(function() {
      var el = document.getElementById('segFueraFaltan');
      if (!el) { clearInterval(_fueraTick); _fueraTick = null; return; }
      el.textContent = _fueraCountdownTxt(apertura);
      if (_dentroDeVentana(apertura, cierre) === true) { horarioPermitido(); }
    }, 30000);
  }
  function _fueraToggleOpciones() {
    var pan  = document.getElementById('segFueraOpciones');
    var lock = document.getElementById('segFueraLock');
    var ico  = document.getElementById('segFueraLockIco');
    var hint = document.getElementById('segFueraLockHint');
    if (!pan) return;
    var abrir = !pan.classList.contains('abierta');
    pan.classList.toggle('abierta', abrir);
    if (lock) lock.classList.toggle('abierto', abrir);
    if (ico)  ico.textContent = abrir ? '🔓' : '🔒';
    if (hint) hint.textContent = abrir ? 'Elige cómo quieres entrar' : 'Toca el candado · opciones de acceso';
    try { navigator.vibrate && navigator.vibrate(abrir ? [14, 30, 20] : 12); } catch(_) {}
    try { abrir ? sonidos.aprobado() : sonidos.click(); } catch(_) { try { sonidos.click(); } catch(__) {} }
  }
  // El server (o el reloj) confirma que YA se puede: limpiar cache + cerrar la pantalla.
  function horarioPermitido() {
    try { localStorage.removeItem(_fueraCacheKey()); } catch(_) {}
    _fueraCerrar();
  }
  // ANTI-F5: aplicar el último veredicto persistido AL INSTANTE en cada boot (reloj local).
  // La verificación server-side posterior refina (horarioPermitido() la limpia si procede).
  function enforceBoot() {
    try {
      var raw = localStorage.getItem(_fueraCacheKey());
      if (!raw) return false;
      var c = JSON.parse(raw);
      // extensión vigente pisa el bloqueo
      try { if (window.ExtensorHorario && ExtensorHorario.vigente && ExtensorHorario.vigente() > 0) { horarioPermitido(); return false; } } catch(_) {}
      var dentro = _dentroDeVentana(c.apertura, c.cierre);
      if (dentro === true) { try { localStorage.removeItem(_fueraCacheKey()); } catch(_) {} return false; }
      abrirModalFueraHorario(c.motivo, c.apertura, c.cierre);
      return true;
    } catch(_) { return false; }
  }
  // [v1.0.0 EXT-HORARIO] Nueva opción in-situ: admin/master presente con clave.
  // Usa el módulo compartido ExtensorHorario que abre modal moderno con opciones
  // 20m/1h/2h. Aplica directo al UUID del dispositivo, sin intervención remota.
  // Auditoría tier 2 en AUDITORIA_ADMIN automática.
  function _fueraExtenderInSitu() {
    sonidos.click();
    if (!window.ExtensorHorario) {
      _toast('⚠ Módulo de extensión no cargado — recarga la app', { error: true });
      return;
    }
    var deviceId = '';
    try {
      deviceId = (window.DeviceAuth && DeviceAuth.deviceId())
              || localStorage.getItem('mosexpress_deviceId')
              || localStorage.getItem('wh_device_id')
              || localStorage.getItem('mos_device_id')
              || '';
    } catch(_) {}
    // [v1.0.0 EXT-HORARIO] Inferir app y gasUrl del entorno.
    // _config.app es STRING ('MOS'/'mosExpress'/'warehouseMos'/'MOS'); apiPost
    // es la función que la app pasó en iniciar(). La URL del GAS la sacamos de
    // globales conocidas porque _config no la expone explícitamente.
    var app = (_config && _config.app) || (window.WH_CONFIG ? 'warehouseMos' : 'mosExpress');
    // Normalizar — backend valida con String(...).toLowerCase()
    if (app === 'MOS' && window.WH_CONFIG) app = 'warehouseMos';
    var gasUrl = (window.WH_CONFIG && window.WH_CONFIG.mosGasUrl)
              || window.MOS_GAS_URL
              || (window.config && window.config.value && window.config.value.mosUrl)
              || '';
    // [CERO-GAS 2026-07-19] gasUrl ya NO es requerido: ExtensorHorario v1.0.3 es 100% Supabase
    // (las apps purgaron sus URLs GAS — WH 2.13.459 / ME 2.8.221). Solo exigimos deviceId.
    if (!deviceId) {
      _toast('⚠ Configuración incompleta', { error: true });
      return;
    }
    // No cerramos el modal fuera-horario primero: ExtensorHorario tiene z-index
    // mayor (99996 vs 99994) y queda apilado encima. Si el operador cancela
    // la extensión, vuelve al modal fuera-horario en lugar de a la app bloqueada.
    ExtensorHorario.abrir({
      mosGasUrl: gasUrl,
      app:       app,
      deviceId:  deviceId,
      onSuccess: function(d) {
        _fueraCerrar();  // Solo cerrar fuera-horario tras éxito
        _toast('🔓 Extensión activa · +' + d.minutos + ' min', { success: true });
        // Recargar tras 1.5s para que la app refresque su estado fuera-horario
        setTimeout(function() { try { location.reload(); } catch(_){} }, 1500);
      }
    });
  }

  // [511] Solicitud remota: 1 HORA fija (sin preguntar minutos), envía UUID + app para que el admin
  // conceda el desbloqueo a ESTE equipo. Solo se pide el motivo.
  function _fueraSolicitarExtension() {
    _modalPrompt({
      title: 'Solicitar extensión (1 hora)',
      label: 'Explícale al admin por qué necesitas 1 hora más:',
      placeholder: 'Ej: cliente importante, inventario...',
      emoji: '⏰'
    }).then(function(motivo) {
      if (!motivo || !motivo.trim()) { _toast('⚠ Ingresa un motivo', { error: true }); return; }
      sonidos.click();
      var _dev = '';
      try {
        _dev = (window.DeviceAuth && DeviceAuth.deviceId && DeviceAuth.deviceId())
            || localStorage.getItem('wh_device_id')
            || localStorage.getItem('mosexpress_deviceId')
            || localStorage.getItem('mos_device_id') || '';
      } catch(_){}
      var _app = (_config && _config.app) || (window.WH_CONFIG ? 'warehouseMos' : 'mosExpress');
      if (_app === 'MOS' && window.WH_CONFIG) _app = 'warehouseMos';
      _api('solicitarExtensionHorario', { idPersonal: _config.idPersonal(), minutos: 60, motivo: motivo, deviceId: _dev, app: _app }).then(function() {
        // [SEGURIDAD 535] Enviar la solicitud NO desbloquea: la pantalla se queda y un
        // polling espera la aprobación del admin (forzar_horario_hasta futuro en el device).
        _toast('📨 Solicitud enviada · espera la aprobación del admin', { success: true });
        _fueraEsperarAprobacion(_dev);
      }).catch(function(e) { _toast('❌ ' + _esc(e.message), { error: true }); });
    });
  }
  // [SEGURIDAD 535] Espera de aprobación remota SIN cerrar el bloqueo: pollea el device cada
  // 5s; al ver forzar_horario_hasta (o desbloqueo temporal) con vigencia futura, guarda la
  // extensión local y recién ahí libera la pantalla. Se detiene solo al cerrar/liberar.
  var _fueraPollAprob = null;
  function _fueraEsperarAprobacion(deviceId) {
    if (_fueraPollAprob) return;
    var hint = document.getElementById('segFueraLockHint');
    if (hint) hint.textContent = '📨 Solicitud enviada · esperando aprobación del admin…';
    var t0 = Date.now();
    _fueraPollAprob = setInterval(function() {
      if (!document.getElementById('segFueraOverlay')) { clearInterval(_fueraPollAprob); _fueraPollAprob = null; return; }
      if (Date.now() - t0 > 15 * 60000) { clearInterval(_fueraPollAprob); _fueraPollAprob = null; return; }
      if (!(window.DeviceAuth && typeof DeviceAuth.rpc === 'function')) return;
      DeviceAuth.rpc('verificar_horario_dispositivo', { deviceId: deviceId }).then(function(r) {
        var d = (r && r.data) ? r.data : r;
        var hasta = (d && (d.forzarHorarioHasta || d.desbloqueoTemporalHasta)) || '';
        var ms = Date.parse(hasta || '') - Date.now();
        if (ms > 0) {
          clearInterval(_fueraPollAprob); _fueraPollAprob = null;
          try { window.ExtensorHorario && ExtensorHorario.guardarLocal && ExtensorHorario.guardarLocal(hasta); } catch(_) {}
          try { sonidos.aprobado(); } catch(_) {}
          try { navigator.vibrate && navigator.vibrate([15, 40, 15, 40, 30]); } catch(_) {}
          _toast('🎉 ¡Extensión aprobada! +' + Math.max(1, Math.round(ms / 60000)) + ' min', { success: true });
          horarioPermitido();
        }
      }).catch(function() {});
    }, 5000);
  }
  function _fueraNotificarme(apertura) {
    sonidos.click();
    var _dev = ''; try { _dev = (window.DeviceAuth && DeviceAuth.deviceId && DeviceAuth.deviceId()) || ''; } catch(_){}
    _api('notificarmeCuandoAbra', { idPersonal: _config.idPersonal(), apertura: apertura, deviceId: _dev }).then(function() {
      _toast('🔔 Te avisaremos cuando abra', { success: true });
    }).catch(function(e) { _toast('❌ ' + _esc(e.message), { error: true }); });
  }
  function _fueraCerrar() {
    // [UNIFICADO] ya no hay botón "Cerrar y volver": esto solo lo llaman los caminos de ÉXITO
    // (extensión activada / permitido confirmado) → también limpian el cache anti-F5.
    try { localStorage.removeItem(_fueraCacheKey()); } catch(_) {}
    if (_fueraTick) { clearInterval(_fueraTick); _fueraTick = null; }
    if (_fueraPollAprob) { clearInterval(_fueraPollAprob); _fueraPollAprob = null; }
    var ov = document.getElementById('segFueraOverlay');
    if (ov) { ov.style.animation = 'seg-out .22s ease-out forwards'; setTimeout(function(){ ov.remove(); }, 220); }
  }

  // ════════════════════════════════════════════════════════════
  // MODAL Configurar Horarios (admin MOS) — 3 tabs
  // ════════════════════════════════════════════════════════════
  var _cfgState = { tab: 'porApp', horarios: null, excepciones: [] };
  var APPS_CONOCIDAS = [
    { key: 'mosExpress',   label: '🛒 MosExpress' },
    { key: 'warehouseMos', label: '📦 Warehouse' },
    { key: 'MOS',          label: '🛡 MOS' }
  ];
  var DIAS = [
    { k: 'lun', label: 'Lun' }, { k: 'mar', label: 'Mar' }, { k: 'mie', label: 'Mié' },
    { k: 'jue', label: 'Jue' }, { k: 'vie', label: 'Vie' }, { k: 'sab', label: 'Sáb' },
    { k: 'dom', label: 'Dom' }
  ];

  function abrirModalConfigHorarios() {
    _injectCss();
    if (document.getElementById('segCfgOverlay')) return;
    document.body.insertAdjacentHTML('beforeend', ''
      + '<div class="seg-overlay" id="segCfgOverlay">'
      +   '<div class="seg-modal" style="max-width:760px">'
      +     '<div class="seg-head">'
      +       '<div class="seg-emoji">🕐</div>'
      +       '<div style="flex:1"><div class="seg-h1">CONFIGURAR HORARIOS</div><div class="seg-sub">por app · excepciones · extender hoy</div></div>'
      +     '</div>'
      +     '<div class="seg-tabs">'
      +       '<button class="seg-tab active" id="segCfgTabApp" onclick="SeguridadSystem._cfgTab(\'porApp\')">Por App</button>'
      +       '<button class="seg-tab"        id="segCfgTabExc" onclick="SeguridadSystem._cfgTab(\'excepciones\')">Excepciones</button>'
      +       '<button class="seg-tab"        id="segCfgTabHoy" onclick="SeguridadSystem._cfgTab(\'extenderHoy\')">Extender HOY</button>'
      +     '</div>'
      +     '<div class="seg-body" id="segCfgBody">'
      +       '<div style="text-align:center;color:#94a3b8;padding:30px"><span class="seg-spin">◐</span> cargando…</div>'
      +     '</div>'
      +     '<div style="padding:14px 22px;border-top:1px solid #1e293b">'
      +       '<button class="seg-btn seg-btn-warn" style="width:100%" onclick="SeguridadSystem._cfgCerrar()">Cerrar</button>'
      +     '</div>'
      +   '</div>'
      + '</div>');
    _cfgCargar();
  }
  function _cfgTab(tab) {
    _cfgState.tab = tab;
    ['segCfgTabApp', 'segCfgTabExc', 'segCfgTabHoy'].forEach(function(id) {
      var b = document.getElementById(id); if (b) b.classList.remove('active');
    });
    var btnId = { porApp: 'segCfgTabApp', excepciones: 'segCfgTabExc', extenderHoy: 'segCfgTabHoy' }[tab];
    var btn = document.getElementById(btnId);
    if (btn) btn.classList.add('active');
    _cfgRender();
  }
  function _cfgCargar() {
    var body = document.getElementById('segCfgBody');
    if (!body) return;
    body.innerHTML = '<div style="text-align:center;color:#94a3b8;padding:30px"><span class="seg-spin">◐</span> cargando…</div>';
    Promise.all([
      _api('getHorariosApps', {}).catch(function() { return {}; }),
      _api('getPersonalConHorarioCustom', {}).catch(function() { return []; })
    ]).then(function(arr) {
      _cfgState.horarios = arr[0] || {};
      _cfgState.excepciones = Array.isArray(arr[1]) ? arr[1] : ((arr[1] && arr[1].data) || []);
      _cfgRender();
    }).catch(function(e) {
      body.innerHTML = '<div style="color:#f87171;padding:20px;text-align:center">❌ ' + _esc(e.message) + '</div>';
    });
  }
  function _cfgRender() {
    var body = document.getElementById('segCfgBody');
    if (!body) return;
    if (_cfgState.tab === 'porApp')           body.innerHTML = _cfgRenderApps();
    else if (_cfgState.tab === 'excepciones') body.innerHTML = _cfgRenderExcepciones();
    else                                      body.innerHTML = _cfgRenderExtenderHoy();
  }
  function _cfgRenderApps() {
    var html = '<div style="font-size:11px;color:#64748b;margin-bottom:6px">Horario global aplicado a TODOS los usuarios de cada app (salvo excepciones).</div>';
    APPS_CONOCIDAS.forEach(function(app) {
      var h = (_cfgState.horarios && _cfgState.horarios[app.key]) || {};
      var dias = h.dias || {};
      html += ''
        + '<div class="seg-card">'
        +   '<div class="seg-card-titulo">' + app.label + '</div>'
        +   '<div style="display:grid;grid-template-columns:repeat(7,1fr);gap:4px;margin-top:8px">'
        +   DIAS.map(function(d) {
              var v = dias[d.k] || {};
              var act = v.activo !== false;
              return ''
                + '<div style="text-align:center">'
                +   '<div style="font-size:10px;color:#94a3b8">' + d.label + '</div>'
                +   '<input type="checkbox" ' + (act ? 'checked' : '') + ' id="seg_' + app.key + '_' + d.k + '_act" style="margin:4px 0">'
                +   '<input class="seg-input" type="time" value="' + (v.apertura || '07:00') + '" id="seg_' + app.key + '_' + d.k + '_ap" style="padding:3px;font-size:10px;margin-bottom:2px">'
                +   '<input class="seg-input" type="time" value="' + (v.cierre   || '19:00') + '" id="seg_' + app.key + '_' + d.k + '_ci" style="padding:3px;font-size:10px">'
                + '</div>';
            }).join('')
        +   '</div>'
        +   '<button class="seg-btn seg-btn-primary" style="width:100%;margin-top:10px" onclick="SeguridadSystem._cfgGuardarApp(\'' + app.key + '\')">Guardar ' + _esc(app.label) + '</button>'
        + '</div>';
    });
    return html;
  }
  function _cfgGuardarApp(appKey) {
    sonidos.click();
    var dias = {};
    DIAS.forEach(function(d) {
      dias[d.k] = {
        activo: !!(document.getElementById('seg_' + appKey + '_' + d.k + '_act') || {}).checked,
        apertura: (document.getElementById('seg_' + appKey + '_' + d.k + '_ap') || {}).value || '07:00',
        cierre:   (document.getElementById('seg_' + appKey + '_' + d.k + '_ci') || {}).value || '19:00'
      };
    });
    _api('setHorarioApp', { app: appKey, dias: dias }).then(function() {
      sonidos.aprobado();
      _toast('✅ Horario guardado para ' + appKey, { success: true });
      _cfgCargar();
    }).catch(function(e) { _toast('❌ ' + _esc(e.message), { error: true }); });
  }
  function _cfgRenderExcepciones() {
    var html = '<div style="font-size:11px;color:#64748b;margin-bottom:8px">Excepciones por usuario (típico WH: turno noche, envasador 14-23h).</div>';
    if (!_cfgState.excepciones.length) {
      html += '<div style="text-align:center;color:#94a3b8;padding:14px">— Sin excepciones configuradas —</div>';
    } else {
      _cfgState.excepciones.forEach(function(p) {
        var hc = {};
        try { hc = typeof p.horarioCustom === 'string' ? JSON.parse(p.horarioCustom) : (p.horarioCustom || {}); } catch(_) {}
        var activo = hc.activo !== false;
        html += ''
          + '<div class="seg-card">'
          +   '<div class="seg-card-row">'
          +     '<div style="flex:1">'
          +       '<div class="seg-card-titulo">' + _esc(p.nombre || p.idPersonal) + '</div>'
          +       '<div class="seg-card-sub">' + _esc(p.rol || '—') + ' · ' + _esc(hc.motivo || 'sin motivo') + '</div>'
          +     '</div>'
          +     '<span class="seg-chip ' + (activo ? 'seg-chip-ok' : 'seg-chip-info') + '">' + (activo ? 'ACTIVO' : 'INACTIVO') + '</span>'
          +   '</div>'
          +   '<div class="seg-card-actions">'
          +     '<button class="seg-btn seg-btn-info" onclick="SeguridadSystem._cfgEditExc(\'' + _esc(p.idPersonal) + '\')">✏ Editar</button>'
          +     '<button class="seg-btn seg-btn-warn" onclick="SeguridadSystem._cfgQuitarExc(\'' + _esc(p.idPersonal) + '\')">🗑 Quitar</button>'
          +   '</div>'
          + '</div>';
      });
    }
    html += '<button class="seg-btn seg-btn-primary" style="width:100%;margin-top:10px" onclick="SeguridadSystem._cfgNuevaExc()">+ Nueva excepción</button>';
    return html;
  }
  function _cfgNuevaExc() {
    _modalPrompt({
      title: 'Nueva excepción',
      label: 'idPersonal del usuario:',
      placeholder: 'Ej: P001 · P012',
      emoji: '➕'
    }).then(function(idP) {
      if (!idP || !idP.trim()) return;
      _cfgEditExc(idP.trim());
    });
  }
  function _cfgEditExc(idPersonal) {
    sonidos.click();
    var p = _cfgState.excepciones.find(function(x) { return x.idPersonal === idPersonal; }) || {};
    var hc = {};
    try { hc = typeof p.horarioCustom === 'string' ? JSON.parse(p.horarioCustom) : (p.horarioCustom || {}); } catch(_) {}
    _modalPrompt({
      title: 'Motivo',
      label: '¿Por qué este usuario tiene horario distinto?',
      default: hc.motivo || 'turno noche',
      placeholder: 'Ej: envasador turno noche',
      emoji: '📝'
    }).then(function(motivo) {
      if (motivo === null) return;
      _modalPrompt({
        title: 'Apertura',
        label: 'Hora de apertura (HH:MM):',
        default: (hc.dias && hc.dias.lun && hc.dias.lun.apertura) || '14:00',
        type: 'time',
        emoji: '🌅'
      }).then(function(ap) {
        if (!ap) return;
        _modalPrompt({
          title: 'Cierre',
          label: 'Hora de cierre (HH:MM):',
          default: (hc.dias && hc.dias.lun && hc.dias.lun.cierre) || '23:00',
          type: 'time',
          emoji: '🌙'
        }).then(function(ci) {
          if (!ci) return;
          var dias = {};
          DIAS.forEach(function(d) {
            dias[d.k] = { activo: d.k !== 'dom', apertura: ap, cierre: ci };
          });
          _api('setHorarioCustomPersonal', {
            idPersonal: idPersonal,
            horarioCustom: { activo: true, dias: dias, motivo: motivo, ts: new Date().toISOString() }
          }).then(function() {
            sonidos.aprobado();
            _toast('✅ Excepción guardada', { success: true });
            _cfgCargar();
          }).catch(function(e) { _toast('❌ ' + _esc(e.message), { error: true }); });
        });
      });
    });
  }
  function _cfgQuitarExc(idPersonal) {
    _modalConfirm({
      title: 'Quitar excepción',
      message: 'El usuario volverá al horario general de la app.',
      okLabel: 'Quitar',
      emoji: '🗑'
    }).then(function(ok) {
      if (!ok) return;
      sonidos.click();
      _api('setHorarioCustomPersonal', { idPersonal: idPersonal, horarioCustom: { activo: false } }).then(function() {
        _toast('🗑 Excepción quitada');
        _cfgCargar();
      }).catch(function(e) { _toast('❌ ' + _esc(e.message), { error: true }); });
    });
  }
  function _cfgRenderExtenderHoy() {
    return ''
      + '<div style="font-size:11px;color:#64748b;margin-bottom:8px">Empuja el cierre del horario SOLO para hoy. A las 00:00 vuelve a lo normal.</div>'
      + '<div class="seg-card">'
      +   '<div class="seg-card-titulo">Extender cierre de hoy</div>'
      +   '<div style="margin-top:10px"><label style="font-size:11px;color:#94a3b8">App:</label>'
      +     '<select class="seg-input" id="segExtApp">'
      +       APPS_CONOCIDAS.map(function(a) { return '<option value="' + a.key + '">' + a.label + '</option>'; }).join('')
      +     '</select></div>'
      +   '<div style="margin-top:8px"><label style="font-size:11px;color:#94a3b8">Nuevo cierre (HH:MM):</label>'
      +     '<input class="seg-input" type="time" id="segExtCierre" value="23:00"></div>'
      +   '<div style="margin-top:8px"><label style="font-size:11px;color:#94a3b8">Razón:</label>'
      +     '<input class="seg-input" type="text" id="segExtRazon" placeholder="Inventario, evento..."></div>'
      +   '<button class="seg-btn seg-btn-primary" style="width:100%;margin-top:10px" onclick="SeguridadSystem._cfgExtenderHoy()">Aplicar extensión HOY</button>'
      + '</div>';
  }
  function _cfgExtenderHoy() {
    var app    = (document.getElementById('segExtApp')    || {}).value || 'warehouseMos';
    var cierre = (document.getElementById('segExtCierre') || {}).value || '';
    var razon  = (document.getElementById('segExtRazon')  || {}).value || '';
    if (!/^\d{2}:\d{2}$/.test(cierre)) { _toast('⚠ Cierre inválido', { error: true }); return; }
    if (!razon.trim()) { _toast('⚠ Ingresa una razón', { error: true }); return; }
    sonidos.click();
    _api('extenderHorarioHoy', { app: app, cierre: cierre, razon: razon }).then(function() {
      sonidos.aprobado();
      _toast('✅ Cierre extendido hoy hasta ' + cierre, { success: true });
      // [CERO-GAS] Push "Cierre extendido" desde el frontend (reemplaza _enviarPushTodos del GAS).
      try {
        if (typeof _config.pushAudiencia === 'function') {
          _config.pushAudiencia({ roles: ['MASTER','ADMINISTRADOR','ADMIN'] },
            '🕐 Cierre extendido', app + ' cierra hoy ' + cierre + ' (' + razon + ')',
            { tipo: 'ext_horario_app' });
        }
      } catch(_){}
    }).catch(function(e) { _toast('❌ ' + _esc(e.message), { error: true }); });
  }
  function _cfgCerrar() {
    var ov = document.getElementById('segCfgOverlay');
    if (ov) { ov.style.animation = 'seg-out .22s ease-out forwards'; setTimeout(function(){ ov.remove(); }, 220); }
  }

  // ── INICIAR ────────────────────────────────────────────────
  function iniciar(config) {
    if (config) {
      Object.keys(config).forEach(function(k) { _config[k] = config[k]; });
    }
    _injectCss();
  }

  // ── EXPORT ─────────────────────────────────────────────────
  window.SeguridadSystem = {
    __loaded:                 true,
    iniciar:                  iniciar,
    arrancarBadgeAlertas:     arrancarBadgeAlertas,
    abrirModalAlertas:        abrirModalAlertas,
    abrirModalSolicitarAcceso: abrirModalSolicitarAcceso,
    abrirModalFueraHorario:   abrirModalFueraHorario,
    enforceBoot:              enforceBoot,
    horarioPermitido:         horarioPermitido,
    _fueraToggleOpciones:     _fueraToggleOpciones,
    abrirModalHorarioOperador: abrirModalHorarioOperador,
    abrirModalConfigHorarios: abrirModalConfigHorarios,
    arrancarWidgetMiHorario:  arrancarWidgetMiHorario,
    sonidos:                  sonidos,
    toast:                    _toast,
    // Internals
    _alertasCerrar:        _alertasCerrar,
    _aprobar:              _aprobar,
    _renombrar:            _renombrar,
    _rechazar:             _rechazar,
    _reactivar:            _reactivar,
    _aprobarExt:           _aprobarExt,     // [511] aprobar extensión de horario (1h al UUID)
    _rechazarExt:          _rechazarExt,    // [511] rechazar extensión de horario
    _desbloqueoTemp:       _desbloqueoTemp,
    _desbDur:              _desbDur,
    _desbConfirmar:        _desbConfirmar,
    _desbCerrar:           _desbCerrar,
    _solInSitu:            _solInSitu,
    _solRemoto:            _solRemoto,
    _espCerrar:            _espCerrar,
    _horCerrar:            _horCerrar,
    _fueraExtenderInSitu:  _fueraExtenderInSitu,
    _fueraSolicitarExtension: _fueraSolicitarExtension,
    _fueraNotificarme:     _fueraNotificarme,
    _fueraCerrar:          _fueraCerrar,
    _cfgTab:               _cfgTab,
    _cfgCerrar:            _cfgCerrar,
    _cfgGuardarApp:        _cfgGuardarApp,
    _cfgEditExc:           _cfgEditExc,
    _cfgQuitarExc:         _cfgQuitarExc,
    _cfgNuevaExc:          _cfgNuevaExc,
    _cfgExtenderHoy:       _cfgExtenderHoy
  };
})();
