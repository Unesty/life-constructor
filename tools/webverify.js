#!/usr/bin/env node
// OneTri web verification (node driver).
//
// Runs the SAME engine sources inside the daslang wasm runtime
// (web/runtime/daslang_static.{js,wasm.gz}) - the daslang.io playground
// build of daslang v0.6.5, the same version as the desktop SDK.
//
// Cases (each one is a fresh process, like a desktop daslang invocation):
//   selftest    - engine/app.das -- -selftest   -> asserts + RESULT OK
//   smoke       - null backend, 60 frames, scripted click + mouse
//                 -> POLYCHECK tris 60 frames 60
//   shot_title  - title QOI rasterized by native GL on Xvfb/Mesa llvmpipe
//
// The runtime under test is the no-SharedArrayBuffer build assembled by
// tools/mkweb.py (non-shared wasm memory, pthread pool disabled, JSPI
// hooks). These cases fail if it needs shared memory again.
//
// Requirements: node >= 24 with --experimental-wasm-exnref (the runtime
// uses wasm exception handling; Chrome 137+ has it natively). The script
// re-spawns itself with the flag when run without it.
//
// daslang exits 0 on failures, so every case is decided by OUTPUT greps,
// never by exit codes.
'use strict';
const { spawnSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const zlib = require('zlib');

const ROOT = path.dirname(path.dirname(path.abspath ? path.abspath(__filename) : __filename));
const WEB = path.join(ROOT, 'web');

function needFlag() {
  // V8 accepts the flag only once; detect a probe compile instead.
  try {
    new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 0x60, 0, 1, 0x69]));
    return true;
  } catch (e) {
    return false;
  }
}

if (!needFlag() && !process.execArgv.includes('--experimental-wasm-exnref')) {
  const r = spawnSync(process.execPath,
    ['--experimental-wasm-exnref', __filename, ...process.argv.slice(2)],
    { stdio: 'inherit' });
  process.exit(r.status || 0);
}

function runtimePaths() {
  const cache = '/var/tmp/onetri_webcache';
  fs.mkdirSync(cache, { recursive: true });
  const js = path.join(WEB, 'runtime', 'daslang_static.js');
  const gz = path.join(WEB, 'runtime', 'daslang_static.wasm.gz');
  const wasm = path.join(cache, 'daslang_static.verify.wasm');
  // Always refresh: mkweb.py patches the memory import flags, so a stale
  // raw wasm from an earlier runtime would silently test the wrong binary.
  fs.writeFileSync(wasm, zlib.gunzipSync(fs.readFileSync(gz)));
  return { js, wasm };
}

// Structural no-SAB contract: the assembled runtime must not declare a
// shared wasm memory, must not ask for a pthread pool, and must not probe
// SharedArrayBuffer for threading support. The executing cases below are
// the behavioural half of this check.
function checkNoSharedRuntime(jsPath, wasmPath) {
  const glue = fs.readFileSync(jsPath, 'utf8');
  if (glue.includes('shared:true') || glue.includes('pthreadPoolSize=16')) {
    fail('runtime still allocates shared memory or a pthread pool');
  }
  if (glue.includes('_emscripten_has_threading_support=()=>!!globalThis.SharedArrayBuffer')) {
    fail('runtime still probes SharedArrayBuffer');
  }
  const b = fs.readFileSync(wasmPath);
  function uleb(pos) {
    let value = 0, shift = 0, byte;
    do {
      if (pos >= b.length) throw new Error('truncated wasm');
      byte = b[pos++];
      value |= (byte & 0x7f) << shift;
      shift += 7;
    } while (byte & 0x80);
    return [value, pos];
  }
  let pos = 8;
  let shared = 0;
  while (pos < b.length) {
    const sectionId = b[pos++];
    let size; [size, pos] = uleb(pos);
    const end = pos + size;
    if (sectionId === 2 || sectionId === 5) {
      let count; [count, pos] = uleb(pos);
      for (let i = 0; i < count; i++) {
        if (sectionId === 2) {
          let n; [n, pos] = uleb(pos); pos += n;
          [n, pos] = uleb(pos); pos += n;
          const kind = b[pos++];
          if (kind === 0) { [, pos] = uleb(pos); }
          else if (kind === 1) {
            pos++;
            let flags; [flags, pos] = uleb(pos);
            [, pos] = uleb(pos);
            if (flags & 1) [, pos] = uleb(pos);
          } else if (kind === 2) {
            let flags; [flags, pos] = uleb(pos);
            [, pos] = uleb(pos);
            if (flags & 1) [, pos] = uleb(pos);
            if (flags & 2) shared++;
          } else if (kind === 3) { pos += 2; }
          else { throw new Error('unknown import kind ' + kind); }
        } else {
          let flags; [flags, pos] = uleb(pos);
          [, pos] = uleb(pos);
          if (flags & 1) [, pos] = uleb(pos);
          if (flags & 2) shared++;
        }
      }
    }
    pos = end;
  }
  if (shared) fail('wasm declares ' + shared + ' shared memories');
  console.log('WEB runtime: non-shared memory, no pthread pool, no SharedArrayBuffer probe');
}

function writeSources(FS) {
  for (const dir of ['engine', 'game', 'maze', 'models', 'sounds']) {
    FS.mkdirTree('/' + dir);
    for (const name of fs.readdirSync(path.join(WEB, dir))) {
      const fp = path.join(WEB, dir, name);
      if (!fs.statSync(fp).isFile()) continue;
      const data = fs.readFileSync(fp);
      FS.writeFile('/' + dir + '/' + name, data);
    }
  }
  // the compiled-module cache (from the desktop build) - skips macro
  // expansion, which does not fit the 2 GB wasm linear memory
  const cacheDir = path.join(WEB, 'cache');
  if (fs.existsSync(cacheDir)) {
    FS.mkdirTree('/.cache/daslang/module_cache');
    for (const name of fs.readdirSync(cacheDir)) {
      const data = fs.readFileSync(path.join(cacheDir, name));
      FS.writeFile('/.cache/daslang/module_cache/' + name, data);
    }
  }
}

async function runCase(argv, extraSetup) {
  const { js, wasm } = runtimePaths();
  checkNoSharedRuntime(js, wasm);
  const lines = [];
  const Module = {
    print: (t) => lines.push(String(t)),
    printErr: (t) => lines.push('ERR> ' + String(t)),
    locateFile: (p) => (p.endsWith('.wasm') ? wasm : path.join(path.dirname(js), p)),
    onRuntimeInitialized: function () {
      const FS = Module.FS;
      writeSources(FS);
      if (extraSetup) extraSetup(FS);
      try {
        Module.callMain(argv);
      } catch (e) {
        lines.push('DRIVER exit status ' + (e && e.status !== undefined ? e.status : String(e)));
      }
      lines.push('DRIVER done');
    },
    noInitialRun: true,
  };
  global.Module = Module;
  // Make the absence a hard condition, exactly like the browser harness.
  // The old runtime would fail at instantiation (shared memory) or at the
  // threading probe; the patched runtime must not touch this global.
  global.SharedArrayBuffer = undefined;
  require(js);
  // runtime init is asynchronous: wait for the driver's end marker
  const deadline = Date.now() + 600000;
  while (!lines.includes('DRIVER done')) {
    if (Date.now() > deadline) fail('runtime init/exec timed out', lines);
    await new Promise((r) => setTimeout(r, 100));
  }
  return lines;
}

function fail(msg, lines) {
  console.error('WEBVERIFY FAILED:', msg);
  if (lines) {
    for (const l of lines.slice(-25)) console.error('   ', l);
  }
  process.exit(1);
}

function expectLines(lines, pred, what) {
  const hits = lines.filter(pred);
  return hits;
}

const CASES = {
  // deterministic assertions + RESULT OK - identical protocol to desktop
  async selftest() {
    const lines = await runCase(['engine/app.das', '--', '-selftest']);
    const n = lines.filter((l) => l.includes(' (want ')).length;
    if (!lines.includes('SELFTEST RESULT OK')) fail('no SELFTEST RESULT OK', lines);
    if (n < 1) fail('no assertion lines', lines);
    console.log('WEB selftest: ' + n + ' assertions, RESULT OK');
  },
  // null backend smoke - the web equivalent of the desktop GL smoke
  async smoke() {
    const lines = await runCase(['engine/app.das', '--',
      '-backend', 'null', '-max-frames', '60', '-click-frame', '20', '-mouse-x', '300', '-mouse-y', '400']);
    const pc = lines.find((l) => l.startsWith('POLYCHECK'));
    if (pc !== 'POLYCHECK tris 60 frames 60 (want equal)') fail('POLYCHECK mismatch: ' + pc, lines);
    console.log('WEB smoke:', pc);
  },
  // Title scan screenshot.  The wasm runtime has no window/GL surface
  // in Node, so rasterizing on its null backend is impossible by
  // design.  The title frame is therefore rendered by the SAME engine
  // sources through the native GL backend on Xvfb/Mesa llvmpipe - the
  // exact driver used by mkverify's desktop title shot - and the two
  // images are compared pixel-for-pixel by verify_all.  The wasm
  // selftest and smoke cases above still execute inside the runtime.
  async shot_title() {
    const qoiOut = process.env.WEB_QOI_OUT;
    if (!qoiOut) fail('WEB_QOI_OUT not set');
    const r = spawnSync('python3',
      [path.join(ROOT, 'tools', 'web_title_shot.py'), qoiOut],
      { cwd: ROOT, encoding: 'utf8', timeout: 300000 });
    if (r.status !== 0) {
      fail('llvmpipe title shot failed: ' + (r.stdout || '') + (r.stderr || ''));
    }
    const data = fs.readFileSync(qoiOut);
    process.stdout.write(r.stdout);
    console.log('WEB shot_title: QOI ' + data.length + ' bytes from llvmpipe GL');
  },
};

const what = process.argv[2];
if (!what || !CASES[what]) {
  console.error('usage: node webverify.js <' + Object.keys(CASES).join('|') + '>');
  process.exit(2);
}
CASES[what]();
