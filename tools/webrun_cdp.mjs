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
    await S('Page.navigate', { url: URL_ });
    await sleep(2000);

    if (mode === 'playshot') {
      // real seconds of gameplay, then the in-frame screenshot of the
      // framebuffer (taken by the draw hook at hook frame 480)
      await sleep(11000);
      try {
        // single-file build: the hook lives on the top window; site build:
        // inside the run frame
        const r = await S('Runtime.evaluate', { expression:
          `(function(){
            if (window.__shotDataUrl) return JSON.stringify({ shot: window.__shotDataUrl });
            const f = document.getElementById("framebox") &&
                      document.getElementById("framebox").firstElementChild;
            if (f && f.contentWindow && f.contentWindow.__shotDataUrl)
              return JSON.stringify({ shot: f.contentWindow.__shotDataUrl });
            return "no shot"; })()`,
          returnByValue: true });
        const v = r.result && r.result.value;
        if (!v || v === "no shot") { console.log('CDP-ERR shot not found: ' + v); process.exit(1); }
        const parsed = JSON.parse(v);
        if (!parsed.shot || typeof parsed.shot !== "string" || !parsed.shot.startsWith("data:image/png")) {
          console.log('CDP-ERR bad shot: ' + String(parsed.shot).slice(0, 80));
          process.exit(1);
        }
        const b64 = parsed.shot.slice(parsed.shot.indexOf(",") + 1);
        const png = path.join(outdir, 'onetri_e2e.png');
        fs.writeFileSync(png, Buffer.from(b64, 'base64'));
        const text = await S('Runtime.evaluate',
          { expression: 'document.getElementById("console").innerText', returnByValue: true });
        console.log('CDP-RESULT ' + JSON.stringify({ png,
          console: (text.result.value || '').slice(-600),
          poly: (text.result.value || '').includes('POLYCHECK tris 600 frames 600') }));
        process.exit(0);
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
    console.log('CDP-RESULT ' + JSON.stringify({ found: text.includes(want), assertions: lines, text: text.slice(-4000) }));
    process.exit(text.includes(want) ? 0 : 1);
  } catch (e) {
    console.error('CDP error:', e.message);
    process.exit(1);
  }
};
ws.onerror = (e) => { console.error('CDP socket error'); process.exit(1); };
