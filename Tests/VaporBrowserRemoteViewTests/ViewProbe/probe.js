// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

'use strict';
// The view probe: a marker that encodes the count of inputs the page received, an input
// log, and the content a software snapshot may leave out. Loaded from a loopback server
// with a non-persistent store; it makes no network request.
(() => {
  const marker = document.getElementById('marker');
  const cells = [];
  for (let i = 0; i < 16; i++) { const cell = document.createElement('i'); marker.appendChild(cell); cells.push(cell); }
  let seq = 0;
  const showSeq = () => { for (let i = 0; i < 16; i++) cells[i].className = (seq >> (15 - i)) & 1 ? 'on' : ''; };
  showSeq();

  const hover = document.getElementById('hover');
  const log = [];
  const record = (event) => {
    if (log.length >= 2000) log.shift();
    log.push({
      type: event.type, key: event.key, code: event.code, trusted: event.isTrusted,
      active: navigator.userActivation ? navigator.userActivation.isActive : null,
      focus: document.hasFocus(), hover: hover.matches(':hover'),
      x: event.clientX, y: event.clientY, data: event.data === undefined ? null : event.data,
      inputType: event.inputType || null, detail: event.detail, button: event.button,
      meta: !!event.metaKey, ctrl: !!event.ctrlKey, alt: !!event.altKey, shift: !!event.shiftKey,
      deltaY: event.deltaY, target: event.target && event.target.id || null,
    });
  };
  const counted = new Set(['input', 'mousedown', 'keydown']);
  for (const type of ['mousedown', 'mouseup', 'click', 'dblclick', 'contextmenu', 'mousemove', 'wheel', 'keydown',
    'keyup', 'beforeinput', 'input', 'compositionstart', 'compositionupdate', 'compositionend', 'change', 'paste', 'copy', 'cut']) {
    addEventListener(type, (event) => {
      record(event);
      if (counted.has(type) && !(type === 'keydown' && event.repeat)) { seq = (seq + 1) & 0xffff; showSeq(); }
    }, { capture: true, passive: type === 'wheel' || type === 'mousemove' });
  }

  const results = { confirm: null, prompt: null, camera: null, clipboard: null, webgl: null, video: null };
  document.getElementById('alert').onclick = () => alert('probe alert');
  document.getElementById('confirm').onclick = () => { results.confirm = confirm('probe confirm'); };
  document.getElementById('prompt').onclick = () => { results.prompt = prompt('probe prompt', 'default'); };
  document.getElementById('camera').onclick = () => {
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) { results.camera = 'unavailable'; return; }
    navigator.mediaDevices.getUserMedia({ video: true })
      .then((stream) => { stream.getTracks().forEach((t) => t.stop()); results.camera = 'granted'; },
            (error) => { results.camera = error.name; });
  };
  document.getElementById('clipboard').onclick = () => {
    navigator.clipboard.writeText('probe').then(() => { results.clipboard = 'written'; }, (e) => { results.clipboard = e.name; });
  };

  // Known colours, so a snapshot can be checked pixel by pixel.
  const webgl = document.getElementById('webgl').getContext('webgl');
  const drawWebGL = () => { if (!webgl) return; webgl.clearColor(1, 0, 1, 1); webgl.clear(webgl.COLOR_BUFFER_BIT); };
  results.webgl = webgl ? 'context' : 'unavailable';
  const accelerated = document.getElementById('canvas2d').getContext('2d');
  const drawAccelerated = () => { accelerated.fillStyle = 'rgb(0,255,255)'; accelerated.fillRect(0, 0, 512, 256); };
  const software = document.getElementById('canvassw').getContext('2d', { willReadFrequently: true });
  software.fillStyle = 'rgb(255,128,0)';
  software.fillRect(0, 0, 120, 80);
  const source = document.createElement('canvas');
  source.width = 64; source.height = 64;
  const sourceContext = source.getContext('2d');
  const drawSource = () => { sourceContext.fillStyle = 'rgb(255,255,0)'; sourceContext.fillRect(0, 0, 64, 64); };
  drawSource();
  const video = document.getElementById('video');
  try {
    video.srcObject = source.captureStream(10);
    video.play().then(() => { results.video = 'playing'; }, (e) => { results.video = e.name; });
  } catch (error) { results.video = error.name; }
  const redraw = () => { drawWebGL(); drawAccelerated(); drawSource(); };
  redraw();
  setInterval(redraw, 100);

  // The second origin's port; the page builds the address itself.
  const framePort = Number.parseInt(new URLSearchParams(location.search).get('framePort') || '', 10);
  if (Number.isInteger(framePort) && framePort > 0 && framePort < 65536) {
    document.getElementById('frame').src = 'http://localhost:' + framePort + '/frame.html';
  }

  // Counters the measurement reads: whether timers and animation frames run.
  const counters = { raf: 0, timeouts: 0, mutatedAt: 0 };
  const tick = () => { counters.raf++; requestAnimationFrame(tick); };
  requestAnimationFrame(tick);
  setInterval(() => { counters.timeouts++; }, 10);

  window.probe = {
    seq: () => seq,
    log: () => log.slice(),
    clearLog: () => { log.length = 0; },
    results: () => Object.assign({}, results),
    counters: () => Object.assign({ visibility: document.visibilityState }, counters),
    rect: (id) => { const r = document.getElementById(id).getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; },
    mutate: () => { document.getElementById('panel').dataset.mutation = String(Date.now()); },
    // A change the page makes on its own, from its own timer; the time it happened.
    scheduleMutation: (ms) => {
      counters.mutatedAt = 0;
      setTimeout(() => { counters.mutatedAt = Date.now(); document.getElementById('panel').dataset.own = String(counters.mutatedAt); }, ms);
    },
  };
})();
