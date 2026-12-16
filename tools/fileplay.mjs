// full-game file:// check: chromium started with --enable-features=SharedArrayBuffer
// --allow-file-access-from-files runs the unpatched runtime from file://;
// this script asserts the full game actually runs there.
// usage: node fileplay.mjs <devtools_ws_url>
import fs from 'fs';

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
    if (!page) { console.log('FILEPLAY ERR: no onetri page'); process.exit(1); }
    const { sessionId } = await send('Target.attachToTarget', { targetId: page.targetId, flatten: true });
    const S = (m, p) => send(m, p, sessionId);
    await S('Runtime.enable');
    const want = 'POLYCHECK tris 600 frames 600';
    let text = '';
    for (let i = 0; i < 50; i++) {
      await new Promise((r) => setTimeout(r, 5000));
      const r2 = await S('Runtime.evaluate', { expression: 'document.getElementById("console").innerText', returnByValue: true });
      text = (r2.result && r2.result.value) || '';
      if (text.includes(want) || text.includes('runtime failed')) break;
    }
    const r3 = await S('Runtime.evaluate', { expression:
      'JSON.stringify({poly: document.getElementById("console").innerText.includes("POLYCHECK tris 600 frames 600"), ' +
      'audio: document.getElementById("console").innerText.split("AO loaded").length - 1, ' +
      'banner: (function(){var b=document.getElementById("banner");return b?getComputedStyle(b).display:"none";})(), ' +
      'jspi: window.__JSPI === true, shot: window.__shotDataUrl || "no shot"})', returnByValue: true });
    const v = JSON.parse(r3.result.value);
    console.log('FILEPLAY poly=%s audio=%d banner=%s jspi=%s', v.poly, v.audio, v.banner, v.jspi);
    if (v.poly && v.audio === 8 && v.banner === 'none' && v.jspi &&
        typeof v.shot === 'string' && v.shot.startsWith('data:image/png')) {
      fs.writeFileSync('/var/tmp/onetri_file_play.png', Buffer.from(v.shot.slice(v.shot.indexOf(',') + 1), 'base64'));
      console.log('FILEPLAY OK (full game from file://)');
      process.exit(0);
    }
    console.log('FILEPLAY ERR: full game did not run from file://');
    process.exit(1);
  } catch (e) { console.log('FILEPLAY ERR:', e.message); process.exit(1); }
};
