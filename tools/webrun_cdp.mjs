#!/usr/bin/env node
// OneTri browser E2E driver (CDP).
// Connects to headless chromium's DevTools socket, navigates to the page,
// and polls the DOM until the expected text appears (or a timeout). For
// playshot it waits a few real seconds and captures the viewport PNG.
//
// usage: node webrun_cdp.mjs <ws-url> <mode> <outdir>
//   mode: selftest | smoke | playshot
// prints "CDP-RESULT <json>" on completion.
'use strict';
import fs from 'fs';
import path from 'path';

const [wsUrl, mode, outdir] = process.argv.slice(2);
const BASE = process.env.E2E_PATH || '/';
const URL_ = {
  selftest: 'http://127.0.0.1:8123' + BASE + '?auto=selftest',
  smoke: 'http://127.0.0.1:8123' + BASE + '?auto=smoke',
  playshot: 'http://127.0.0.1:8123' + BASE + '?auto=play',
}[mode];
if (!wsUrl || !URL_) { console.error('bad args'); process.exit(2); }

const ws = new WebSocket(wsUrl);
let id = 0;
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
  }
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

ws.onopen = async () => {
  try {
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    const S = (method, params) => send(method, params, sessionId);
    await S('Page.enable');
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
        ao: w.__ao ? w.__ao.loaded : -1
      });
    })()`;

    if (mode === 'playshot') {
      // Optional real input: click the middle of the game canvas through
      // CDP. The intro triangle is a fullscreen triangle with the game
      // origin at its center, so this exercises browser -> GLFW -> game.
      if (process.env.E2E_CLICK === '1') {
        const rect = await S('Runtime.evaluate', { expression:
          `(function () {
            const f = document.getElementById("framebox") &&
                      document.getElementById("framebox").firstElementChild;
            if (!f) return "";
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
        }
      }
      // Let the game boot and render. The frame grabs a lossless PNG of
      // the real framebuffer at draw call 480; POLYCHECK prints at 600.
      const deadline = Date.now() + 180000;
      let textValue = '', shot = '';
      while (Date.now() < deadline) {
        await sleep(2000);
        const text = await S('Runtime.evaluate',
          { expression: 'document.getElementById("console").innerText', returnByValue: true });
        textValue = (text.result && text.result.value) || '';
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
        if (textValue.includes('POLYCHECK tris 600 frames 600') && shot) break;
        if (textValue.includes('[aborted]') || textValue.includes('[play failed]')) break;
      }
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
        console.log('CDP-RESULT ' + JSON.stringify({ png,
          console: textValue.slice(-600),
          poly: textValue.includes('POLYCHECK tris 600 frames 600'),
          isolated: c.isolated,
          sab: c.sab,
          jspi: c.jspi,
          ao: c.ao }));
        process.exit(textValue.includes('POLYCHECK tris 600 frames 600') ? 0 : 1);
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
        { expression: 'document.getElementById("console").innerText', returnByValue: true });
      text = (r.result && r.result.value) || '';
      if (text.includes(want) || text.includes('[aborted]') ||
          text.includes('exited with code')) break;
    }
    const lines = text.split('\n').filter((l) => l.includes(' (want ')).length;
    const ctx = await S('Runtime.evaluate', { expression: contextExpr, returnByValue: true });
    const c = JSON.parse(ctx.result.value);
    console.log('CDP-RESULT ' + JSON.stringify({ found: text.includes(want),
      assertions: lines, text: text,
      isolated: c.isolated,
      sab: c.sab,
      jspi: c.jspi }));
    process.exit(text.includes(want) ? 0 : 1);
  } catch (e) {
    console.error('CDP error:', e.message);
    process.exit(1);
  }
};
ws.onerror = (e) => { console.error('CDP socket error'); process.exit(1); };
