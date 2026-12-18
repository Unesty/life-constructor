#!/usr/bin/env node
// OneTri browser E2E driver (CDP).
// Connects to headless chromium's DevTools socket, navigates to the page,
// and polls the DOM until the expected text appears (or a timeout). For
// playshot it waits a few real seconds and captures the viewport PNG.
//
// usage: node webrun_cdp.mjs <ws-url> <mode> <outdir>
//   mode: selftest | smoke | playshot | plain
//   plain is the real user path: no query string, no clicks, automatic start
// prints "CDP-RESULT <json>" on completion.
'use strict';
import fs from 'fs';
import path from 'path';

const [wsUrl, mode, outdir] = process.argv.slice(2);
const BASE = process.env.E2E_PATH || '/';
// A click run uses the real Play button (the page's ?e2e=1 bounds it at
// 600 frames); an ordinary run uses the automatic play path.
const playUrl = process.env.E2E_CLICK === '1' ? '?e2e=1' : '?auto=play';
const URL_ = {
  selftest: 'http://127.0.0.1:8123' + BASE + '?auto=selftest',
  smoke: 'http://127.0.0.1:8123' + BASE + '?auto=smoke',
  playshot: 'http://127.0.0.1:8123' + BASE + playUrl,
  plain: 'http://127.0.0.1:8123' + BASE,
}[mode];
if (!wsUrl || !URL_) { console.error('bad args'); process.exit(2); }

const ws = new WebSocket(wsUrl);
let id = 0;
let wasmRequests = 0;
const pending = new Map();

function send(method, params, sessionId) {
  return new Promise((resolve, reject) => {
    const mid = ++id;
    pending.set(mid, { resolve, reject });
    ws.send(JSON.stringify({ id: mid, method, params, sessionId }));
  });
}

ws.onmessage = (ev) => {
  const m = JSON.parse(ev.data);
  if (m.id && pending.has(m.id)) {
    const p = pending.get(m.id);
    pending.delete(m.id);
    if (m.error) p.reject(new Error(m.error.message));
    else p.resolve(m.result);
  } else if (m.method === 'Network.requestWillBeSent' &&
             m.params.request.url.includes('daslang_static.wasm.gz')) {
    // More than one request means the frame's fallback started a second
    // download/compile because the parent did not ack the module request.
    wasmRequests++;
  }
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

ws.onopen = async () => {
  try {
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    const S = (method, params) => send(method, params, sessionId);
    await S('Page.enable');
    await S('Network.enable');
    // Make the absence a hard condition, not an accident of the browser's
    // isolation policy: the runtime must not even be able to construct a
    // SharedArrayBuffer. This runs in the page and every iframe.
    await S('Page.addScriptToEvaluateOnNewDocument', { source: `
      Object.defineProperty(globalThis, 'SharedArrayBuffer', {
        value: undefined, writable: false, configurable: false
      });
    ` });
    await S('Page.navigate', { url: URL_ });
    await sleep(2000);

    const contextExpr = `(function () {
      var f = document.getElementById("framebox") &&
              document.getElementById("framebox").firstElementChild;
      // Site: the game is in the run frame. Single-file: it is this window.
      var w = (f && f.contentWindow) || window;
      return JSON.stringify({
        isolated: w.crossOriginIsolated === true,
        sab: typeof w.SharedArrayBuffer,
        jspi: w.__JSPI === true,
        ao: w.__ao ? w.__ao.loaded : -1,
        msaa: w.__msaa || null,
        buttons: window.__buttonsEnabledAtReady === true,
        autoStarted: window.__autoStarted === true,
        debugVisible: (function () {
          function visible(el) {
            if (!el) return false;
            var st = getComputedStyle(el);
            var r = el.getBoundingClientRect();
            return st.display !== "none" && st.visibility !== "hidden" &&
                   r.width > 1 && r.height > 1 && r.right > 0 && r.left < innerWidth &&
                   r.bottom > 0 && r.top < innerHeight;
          }
          return visible(document.getElementById("hud")) ||
                 visible(document.getElementById("console")) ||
                 visible(document.getElementById("errors"));
        })()
      });
    })()`;

    async function measureAspect() {
      const r = await S('Runtime.evaluate', { expression:
        `(function () {
          var f = document.getElementById("framebox") &&
                  document.getElementById("framebox").firstElementChild;
          if (!f) return JSON.stringify({ ok: false, why: "no frame" });
          var fr = f.getBoundingClientRect();
          var c = f.contentWindow.document.getElementById("canvas").getBoundingClientRect();
          var want = 1280 / 800;
          var frRatio = fr.width / Math.max(1, fr.height);
          var cRatio = c.width / Math.max(1, c.height);
          return JSON.stringify({
            ok: Math.abs(frRatio - want) < 0.02 && Math.abs(cRatio - want) < 0.02 &&
                Math.abs(c.width - fr.width) < 2 && Math.abs(c.height - fr.height) < 2,
            frame: [fr.width, fr.height], canvas: [c.width, c.height],
            frameRatio: frRatio, canvasRatio: cRatio
          });
        })()`, returnByValue: true });
      return JSON.parse((r.result && r.result.value) || '{"ok":false}');
    }
    // Resize the actual browser viewport and prove the letterboxed frame
    // and its canvas keep the 1280x800 aspect instead of stretching.
    async function aspectAfterResize() {
      await S('Emulation.setDeviceMetricsOverride',
              { width: 1000, height: 700, deviceScaleFactor: 1, mobile: false });
      await sleep(500);
      return measureAspect();
    }

    if (mode === 'playshot' || mode === 'plain') {
      // The fullscreen page starts by itself. Wait for that, then deliver a
      // real click to the game canvas (also unlocks Web Audio in a browser).
      // The plain mode deliberately never clicks: it proves automatic start.
      if (mode === 'playshot' && process.env.E2E_CLICK === '1') {
        let clicked = false;
        const clickDeadline = Date.now() + 180000;
        while (Date.now() < clickDeadline && !clicked) {
          const rect = await S('Runtime.evaluate', { expression:
            `(function () {
              var f = document.getElementById("framebox") &&
                      document.getElementById("framebox").firstElementChild;
              if (!f || window.__autoStarted !== true) return "";
              const r = f.getBoundingClientRect();
              return JSON.stringify({ x: r.left + r.width / 2, y: r.top + r.height / 2 });
            })()`, returnByValue: true });
          if (rect.result && rect.result.value) {
            const pt = JSON.parse(rect.result.value);
            await S('Input.dispatchMouseEvent', { type: 'mouseMoved', x: pt.x, y: pt.y });
            await S('Input.dispatchMouseEvent', { type: 'mousePressed', x: pt.x, y: pt.y,
                                                  button: 'left', clickCount: 1 });
            await S('Input.dispatchMouseEvent', { type: 'mouseReleased', x: pt.x, y: pt.y,
                                                  button: 'left', clickCount: 1 });
            clicked = true;
          } else {
            await sleep(250);
          }
        }
        if (!clicked) {
          console.log('CDP-ERR game never auto-started');
          process.exit(1);
        }
      }
      // Let the game boot and render. The frame grabs a lossless PNG of
      // the real framebuffer at draw call 480; the bounded play mode prints
      // POLYCHECK at 600. A plain unbounded page has no POLYCHECK, so it
      // completes as soon as the auto-started canvas has produced a frame.
      const deadline = Date.now() + 180000;
      let textValue = '', shot = '', auto = false;
      while (Date.now() < deadline) {
        await sleep(2000);
        const text = await S('Runtime.evaluate',
          { expression: 'document.getElementById("console").textContent', returnByValue: true });
        textValue = (text.result && text.result.value) || '';
        const a = await S('Runtime.evaluate',
          { expression: 'window.__autoStarted === true', returnByValue: true });
        auto = !!(a.result && a.result.value);
        if (!shot) {
          const r = await S('Runtime.evaluate', { expression:
            `(function(){
              if (window.__shotDataUrl) return window.__shotDataUrl;
              const f = document.getElementById("framebox") &&
                        document.getElementById("framebox").firstElementChild;
              if (f && f.contentWindow && f.contentWindow.__shotDataUrl)
                return f.contentWindow.__shotDataUrl;
              return ""; })()`,
            returnByValue: true });
          shot = (r.result && r.result.value) || '';
        }
        if (mode === 'plain') {
          if (auto && shot) break;
        } else if (textValue.includes('POLYCHECK tris 600 frames 600') && shot) break;
        if (textValue.includes('[aborted]') || textValue.includes('[play failed]')) break;
      }
      const runOk = mode === 'plain'
        ? (auto && shot.startsWith('data:image/png') &&
           !textValue.includes('[aborted]') && !textValue.includes('[play failed]'))
        : textValue.includes('POLYCHECK tris 600 frames 600');
      try {
        if (!shot.startsWith('data:image/png')) {
          console.log('CDP-ERR bad shot: ' + String(shot).slice(0, 80));
          process.exit(1);
        }
        const b64 = shot.slice(shot.indexOf(',') + 1);
        const png = path.join(outdir, 'onetri_e2e.png');
        fs.writeFileSync(png, Buffer.from(b64, 'base64'));
        const ctx = await S('Runtime.evaluate', { expression: contextExpr, returnByValue: true });
        const c = JSON.parse(ctx.result.value);
        let errorVisible = null;
        if (process.env.E2E_ERROR_PROBE === '1') {
          // Prove the normal page has no output, then inject one failure into
          // the game frame: only that failure may become visible.
          await S('Runtime.evaluate', { expression:
            `(function () {
              const f = document.getElementById("framebox").firstElementChild;
              f.contentWindow.dispatchEvent(new ErrorEvent("error", {
                message: "deliberate error-output probe"
              }));
            })()` });
          await sleep(500);
          const ep = await S('Runtime.evaluate', { expression:
            `(function () {
              const e = document.getElementById("errors");
              return !!e && getComputedStyle(e).display !== "none" &&
                     e.textContent.includes("deliberate error-output probe");
            })()`, returnByValue: true });
          errorVisible = !!(ep.result && ep.result.value);
        }
        const aspect = await aspectAfterResize();
        console.log('CDP-RESULT ' + JSON.stringify({ png,
          console: textValue.slice(-600),
          found: runOk,
          errorVisible,
          poly: textValue.includes('POLYCHECK tris 600 frames 600'),
          isolated: c.isolated,
          sab: c.sab,
          jspi: c.jspi,
          ao: c.ao,
          msaa: c.msaa,
          buttons: c.buttons,
          autoStarted: c.autoStarted,
          debugVisible: c.debugVisible,
          wasmRequests, aspect }));
        process.exit(runOk ? 0 : 1);
      } catch (e) {
        console.log('CDP-ERR ' + e.message);
        process.exit(1);
      }
    }

    // selftest / smoke: poll the console pane
    const want = mode === 'selftest' ? 'SELFTEST RESULT OK' : 'POLYCHECK tris 60 frames 60';
    const deadline = Date.now() + 420000;
    let text = '';
    while (Date.now() < deadline) {
      await sleep(2000);
      const r = await S('Runtime.evaluate',
        { expression: 'document.getElementById("console").textContent', returnByValue: true });
      text = (r.result && r.result.value) || '';
      if (text.includes(want) || text.includes('[aborted]') ||
          text.includes('exited with code')) break;
    }
    const lines = text.split('\n').filter((l) => l.includes(' (want ')).length;
    const ctx = await S('Runtime.evaluate', { expression: contextExpr, returnByValue: true });
    const c = JSON.parse(ctx.result.value);
    const aspect = await aspectAfterResize();
    console.log('CDP-RESULT ' + JSON.stringify({ found: text.includes(want),
      assertions: lines, text: text,
      isolated: c.isolated,
      sab: c.sab,
      jspi: c.jspi,
      msaa: c.msaa,
      buttons: c.buttons,
      autoStarted: c.autoStarted,
      debugVisible: c.debugVisible,
      wasmRequests, aspect }));
    process.exit(text.includes(want) ? 0 : 1);
  } catch (e) {
    console.error('CDP error:', e.message);
    process.exit(1);
  }
};
ws.onerror = (e) => { console.error('CDP socket error'); process.exit(1); };
