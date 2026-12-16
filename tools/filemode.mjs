// plain file:// check: the REAL user path. The document is opened
// without any query string; this script waits for the prewarm to
// enable the buttons, clicks "Run self-test" like a user would, and
// asserts the full self-test passes.
// usage: node filemode.mjs <devtools_ws_url>
const ws = new WebSocket(process.argv[2]);
let id = 0; const pending = new Map();
function send(method, params, sessionId) {
  return new Promise((res, rej) => { const m = ++id; pending.set(m, { res, rej }); ws.send(JSON.stringify({ id: m, method, params, sessionId })); });
}
ws.onmessage = (ev) => { const m = JSON.parse(ev.data); if (m.id && pending.has(m.id)) { const p = pending.get(m.id); m.error ? p.rej(new Error(m.error.message)) : p.res(m.result); } };
ws.onopen = async () => {
  try {
    await new Promise((r) => setTimeout(r, 1500));
    const { targetInfos } = await send('Target.getTargets', {});
    const page = targetInfos.find((t) => t.type === 'page' && t.url.includes('onetri.html'));
    if (!page) { console.log('FILEMODE ERR: no page target'); process.exit(1); }
    const { sessionId } = await send('Target.attachToTarget', { targetId: page.targetId, flatten: true });
    const S = (m, p) => send(m, p, sessionId);
    await S('Runtime.enable');
    // wait for the prewarm to enable the buttons (decoding + compiling)
    let enabled = false, phase = '';
    const dl1 = Date.now() + 180000;
    while (Date.now() < dl1) {
      await new Promise((r) => setTimeout(r, 3000));
      const r = await S('Runtime.evaluate', { expression: 'JSON.stringify({phase: window.__phase || "?", test: document.getElementById("bTest").disabled, play: document.getElementById("bPlay").disabled})', returnByValue: true });
      const v = JSON.parse(r.result.value);
      phase = v.phase;
      if (!v.test && !v.play) { enabled = true; break; }
      if (v.phase === 'failed') break;
    }
    console.log('FILEMODE prewarm:', enabled ? 'buttons enabled' : ('NOT enabled (phase ' + phase + ')'));
    if (!enabled) {
      const pane = await S('Runtime.evaluate', { expression: 'document.getElementById("console").innerText.slice(-400)', returnByValue: true });
      console.log('FILEMODE pane:', String(pane.result.value).replace(/\n/g, ' | '));
      process.exit(1);
    }
    await S('Runtime.evaluate', { expression: 'document.getElementById("bTest").click()', returnByValue: true });
    const want = 'SELFTEST RESULT OK';
    const dl2 = Date.now() + 300000;
    let text = '';
    while (Date.now() < dl2) {
      await new Promise((r) => setTimeout(r, 4000));
      const r = await S('Runtime.evaluate', { expression: 'document.getElementById("console").innerText', returnByValue: true });
      text = (r.result && r.result.value) || '';
      if (text.includes(want) || text.includes('exited with code') || text.includes('runtime failed')) break;
    }
    const q = async (expr) => { try { const r = await S('Runtime.evaluate', { expression: expr, returnByValue: true }); return r.result && r.result.value; } catch (e) { return 'ERR ' + e.message; } };
    const asserts = await q('document.getElementById("console").innerText.split("\\n").filter(function(l){return l.indexOf(" (want ") >= 0;}).length');
    const ph = await q('window.__phase');
    console.log('FILEMODE asserts:', asserts);
    console.log('FILEMODE selftest OK:', text.includes(want));
    console.log('FILEMODE phase:', ph);
    console.log('FILEMODE tail:', text.slice(-220).replace(/\n/g, ' | '));
    process.exit(text.includes(want) ? 0 : 1);
  } catch (e) { console.log('FILEMODE ERR:', e.message); process.exit(1); }
};
