// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

'use strict';
// The motion probe: an animated WebGL canvas, a large 2D canvas (the size at which WebKit
// draws a canvas with the GPU; the page cannot confirm it), an H.264 video file, and a
// countdown the page changes on its own. It makes no network request beyond its own origin.
(() => {
  const state = { raf: 0, webglFrames: 0, canvasFrames: 0, countdown: 0, changedAt: 0, timeouts: 0 };
  const hue = (t, offset) => {
    const a = (t / 400 + offset) % 1;
    return [Math.abs(Math.sin(a * Math.PI)), Math.abs(Math.sin((a + 0.33) * Math.PI)), Math.abs(Math.sin((a + 0.66) * Math.PI))];
  };
  const gl = document.getElementById('webgl').getContext('webgl');
  const canvas = document.getElementById('accel').getContext('2d');
  const draw = (now) => {
    state.raf++;
    if (gl) {
      const [r, g, b] = hue(now, 0);
      gl.clearColor(r * 0.8, g * 0.8, b * 0.8, 1);
      gl.clear(gl.COLOR_BUFFER_BIT);
      state.webglFrames++;
    }
    const [r, g, b] = hue(now, 0.5);
    canvas.fillStyle = `rgb(${Math.round(r * 200)},${Math.round(g * 200)},${Math.round(b * 200)})`;
    canvas.fillRect(0, 0, 1024, 1024);
    canvas.fillStyle = '#000';
    canvas.fillRect((now / 2) % 1024, 0, 128, 1024);
    state.canvasFrames++;
    requestAnimationFrame(draw);
  };
  requestAnimationFrame(draw);
  setInterval(() => { state.timeouts++; }, 10);

  const countdown = document.getElementById('countdown');
  setInterval(() => {
    state.countdown++;
    countdown.textContent = String(state.countdown);
    state.changedAt = Date.now();
  }, 500);

  const video = document.getElementById('video');
  window.motion = {
    state: () => Object.assign({
      visibility: document.visibilityState, videoTime: video.currentTime, videoReady: video.readyState,
      videoPaused: video.paused, videoError: video.error ? video.error.code : 0,
    }, state),
    rect: (id) => { const r = document.getElementById(id).getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; },
  };
})();
