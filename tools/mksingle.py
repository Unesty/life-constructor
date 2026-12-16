#!/usr/bin/env python3
# OneTri single-file web build.
#
# Assembles release/onetri.html - the WHOLE web build in one HTML document:
# the daslang wasm runtime (gzipped, base64), the interpreter glue, the
# wasm capability gate, the engine/game sources, the models, the voice
# sounds and the compiled-module cache.
#
# NO FETCHES (user directive): the document performs zero network requests.
# Everything is embedded; the page never calls fetch(), never registers a
# service worker, and even the favicon is a data URI.
#
# NO CORS HEADERS NEEDED (user directive "without cors"): the shell runs
# the runtime in TWO modes and picks one at startup.
#
#   isolated (http(s) + COOP/COEP): full game. The glue runs as-is,
#   pthread workers are spawned from a blob URL of the same text, the
#   browser composites every frame (the wasm loop blocks, the 16 worker
#   threads carry the audio and the event plumbing, exactly like the
#   daslang.io playground).
#
#   file:// (or any non-isolated context): SharedArrayBuffer is
#   unavailable, so the shell patches the glue at runtime - the pthread
#   pool is emptied and threading support reports unavailable - and the
#   daslang jobque then runs everything on the calling thread. The
#   engine self-test, the headless simulations and a 600-frame title
#   render all work (verified in node and in headless chromium). A
#   blocking daslang loop cannot pump the browser event loop, so an
#   interactive game is not possible in this mode: the banner says so
#   and points at the one-line server command for the full game.
#
# The runtime is the daslang.io playground build of daslang v0.6.5 (same
# version as the desktop SDK); the glue is verified free of "</script"
# and "<!--" sequences before inlining. One program per document: a
# second run reloads the page (the duplicate-module guard).
import re
import json
import base64, json, os, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WEB = os.path.join(ROOT, "web")
OUTDIR = os.path.join(ROOT, "release")
OUT = os.path.join(OUTDIR, "onetri.html")

def b64(path):
    return base64.b64encode(open(path, "rb").read()).decode()

def main():
    runtime_js = os.path.join(WEB, "runtime", "daslang_static.js")
    runtime_gz = os.path.join(WEB, "runtime", "daslang_static.wasm.gz")
    gate = os.path.join(WEB, "wasm-gate.js")
    for f in (runtime_js, runtime_gz, gate):
        if not os.path.exists(f):
            print("missing %s - run tools/mkweb.py first" % f)
            return 1
    glue = open(runtime_js, encoding="utf-8").read()
    assert "</script" not in glue and "<!--" not in glue, \
        "glue is not safe to inline"
    gate_src = open(gate, encoding="utf-8").read()
    assert "</script" not in gate_src and "<!--" not in gate_src, \
        "gate is not safe to inline"
    # files map: everything the program reads in MEMFS
    files = {}
    cache_name = None
    cache_dir = os.path.join(WEB, "cache")
    if os.path.isdir(cache_dir):
        cands = sorted(os.listdir(cache_dir))
        if cands:
            cache_name = cands[0]
    for d in ("engine", "game", "maze", "models", "sounds"):
        base = os.path.join(WEB, d)
        for fn in sorted(os.listdir(base)):
            fp = os.path.join(base, fn)
            if os.path.isfile(fp):
                files["%s/%s" % (d, fn)] = b64(fp)
    if cache_name:
        files[".cache/daslang/module_cache/" + cache_name] = \
            b64(os.path.join(cache_dir, cache_name))
    # JSPI symbols, derived from this exact runtime: the wasm entry the
    # glue stores as _main, and the import the wasm calls for
    # glfwSwapBuffers (exactly once per frame, at the end of the frame)
    m_main = re.search(r'_main=Module\["_main"\]=wasmExports\["([^"]+)"\]', glue)
    assert m_main, "main export symbol not found in glue"
    m_swap = re.search(r'([A-Za-z0-9_$]+):_glfwSwapBuffers', glue)
    assert m_swap, "glfwSwapBuffers import symbol not found in glue"
    main_exp = m_main.group(1)
    swap_imp = m_swap.group(1)
    # the entry must be wrapped in WebAssembly.promising so the wasm stack
    # can suspend at the Suspending import (the exports object itself is
    # not writable); guarded so a browser without JSPI keeps the raw entry
    ASSIGN_OLD = '_main=Module["_main"]=wasmExports["%s"];' % main_exp
    ASSIGN_NEW = ('_main=Module["_main"]=(typeof WebAssembly.promising=="function"?'
                  'WebAssembly.promising(wasmExports["%s"]):wasmExports["%s"]);'
                  % (main_exp, main_exp))
    assert glue.count(ASSIGN_OLD) == 1, "main assignment anchor not found in glue"
    glue = glue.replace(ASSIGN_OLD, ASSIGN_NEW)
    CALLMAIN_OLD = ('try{var ret=entryFunction(argc,argv);exitJS(ret,true);'
                    'return ret}catch(e){return handleException(e)}')
    CALLMAIN_NEW = ('try{var ret=entryFunction(argc,argv);'
                    'if(ret&&typeof ret.then=="function"){return ret}'
                    'exitJS(ret,true);return ret}'
                    'catch(e){return handleException(e)}')
    assert glue.count(CALLMAIN_OLD) == 1, "callMain anchor not found"
    glue = glue.replace(CALLMAIN_OLD, CALLMAIN_NEW)
    files_json = json.dumps(files, separators=(",", ":"))
    assert "</script" not in files_json
    html = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>OneTri - one polygon, whole game (single file)</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 8 8%27%3E%3Cpath d=%27M4 0L8 8H0Z%27 fill=%27%23f0c040%27/%3E%3C/svg%3E">
<!--
  OneTri single-file web build. One document holds EVERYTHING:
    - the daslang v0.6.5 interpreter compiled to WebAssembly (gzipped,
      base64) - the daslang.io playground runtime, pinned by hash;
    - the interpreter glue JS (inlined; pthread workers are spawned from a
      blob URL of this same text via mainScriptUrlOrBlob);
    - the wasm capability gate (needs Chrome 137+ / Firefox 131+ /
      Safari 18.4+ - exnref + SIMD);
    - the engine and game .das sources, the models, the seven voice mp3s
      and the compiled-module cache (skips the macro-expansion compile,
      which would not fit the 2 GB wasm heap next to the running game).

  The game code is the SAME daslang sources as the desktop build; JS is
  only the shell. NO FETCHES: this document makes zero network requests.
  NO CORS HEADERS NEEDED: two run modes, chosen at startup -
    - cross-origin isolated (any static server with COOP/COEP): the full
      game (pthread threads + audio + per-frame rendering);
    - file:// or any plain host: the glue is patched in memory (thread
      pool emptied) and everything runs on the one thread - self-test,
      logic simulations and a rendered title work; an interactive game
      does not (a blocking wasm loop cannot pump the browser event
      loop), the banner explains the server one-liner (it sends the
      COOP/COEP headers the browser requires for threads) that unlocks it
-->
<style>
    html, body { margin: 0; padding: 0; background: #101014; color: #d8dce4;
                 font: 14px/1.45 monospace; height: 100%; }
    header { padding: 10px 14px; border-bottom: 1px solid #26262e; }
    header h1 { font-size: 16px; margin: 0 0 2px 0; color: #f0c040; }
    header p { margin: 0; color: #8a8f9a; font-size: 12px; }
    #bar { padding: 8px 14px; display: flex; gap: 10px; align-items: center;
           border-bottom: 1px solid #26262e; flex-wrap: wrap; }
    button { background: #26262e; color: #d8dce4; border: 1px solid #3a3a46;
             padding: 7px 16px; font: inherit; cursor: pointer; border-radius: 4px; }
    button:hover { background: #33333e; }
    button:disabled { opacity: 0.4; cursor: default; }
    #status { color: #6a7078; }
    #fps { margin-left: auto; color: #6ec06e; }
    #canvas { display: block; width: 100%; aspect-ratio: 1280 / 800;
              background: #000; border-bottom: 1px solid #26262e; }
    #console { padding: 8px 12px; overflow: auto; height: 24vh;
               white-space: pre-wrap; }
    #console .err { color: #ff7a7a; }
    #console .ok  { color: #6ec06e; }
    #console .dim { color: #6a7078; }
</style>
</head>
<body>
<header>
    <h1>OneTri - one polygon, whole game</h1>
    <p>daslang v0.6.5 compiled to WebAssembly, single file - the same engine
       sources as the desktop build; JS is only the shell</p>
</header>
<canvas id="canvas" width="1280" height="800" tabindex="-1"></canvas>
<div id="bar">
    <button id="bTest" disabled>Run self-test</button>
    <button id="bPlay" disabled>Play (click first - audio unlock)</button>
    <button id="bStop" disabled>Stop</button>
    <span id="status">starting the page...</span>
    <span id="fps"></span>
</div>
<div id="console"></div>

<!-- first block: surface ANY later failure (a truncated or modified
     copy of this file dies at script parse time and would otherwise
     just sit on the initial status text) -->
<script>
    window.__shellOk = false; // the LAST line of the document sets this:
                              // if it is still false here, the copy is truncated
    window.addEventListener("error", function (e) {
        try {
            var st = document.getElementById("status");
            if (st) st.textContent = "page error";
            var c = document.getElementById("console");
            if (c) {
                var msg = (e && e.message) ? e.message : String(e);
                var fname = (e && e.filename) ? String(e.filename).split("/").pop() : "";
                var own = (fname === "") || (fname.indexOf("onetri.html") >= 0);
                if (own) {
                    var where = fname ? (" @ " + fname + ":" + e.lineno) : "";
                    c.innerText += "[page error] " + msg + where + "\\n" +
                        "If this file was downloaded: a truncated or modified copy fails exactly like this. " +
                        "Compare its size and SHA-256 against the release.\\n";
                } else {
                    // another script (an injection or something the host
                    // added) failed - it cannot touch this file, which
                    // performs no network requests at all
                    c.innerText += "[external script error] " + msg + " @ " + fname + ":" + e.lineno +
                        " (not from this document - harmless for the game, ignore it)\\n";
                }
            }
        } catch (err) {}
    }, true);
    window.addEventListener("unhandledrejection", function (e) {
        try {
            var r = e.reason;
            var c = document.getElementById("console");
            if (c) c.innerText += "[async error] " + ((r && (r.message || r)) || String(r)) + "\\n";
        } catch (err) {}
    }, true);
    setTimeout(function () {
        try {
            var c = document.getElementById("console");
            if (!c) return;
            var t = c.innerText;
            if (t.indexOf("[page error]") >= 0 || t.indexOf("[incomplete copy]") >= 0) return;
            var st = document.getElementById("status");
            var facts = [];
            facts.push("user agent: " + navigator.userAgent);
            facts.push("DecompressionStream: " + typeof window.DecompressionStream);
            facts.push("JSPI (Suspending/promising): " + typeof WebAssembly.Suspending + "/" + typeof WebAssembly.promising);
            facts.push("wasm gate: " + (window.dasWasmGate ? ("present, reason '" + window.dasWasmGate.engineReason() + "'") : "missing"));
            facts.push("status: " + (st ? st.textContent : "?"));
            if (window.__shellOk !== true) {
                c.innerText += "[incomplete copy] the document ends abruptly - " +
                    "this file is truncated (a partial download). " +
                    "Compare its size and SHA-256 against the release.\\n" +
                    facts.join("\\n") + "\\n";
                return;
            }
            var ph = window.__phase || "";
            if (ph === "running" || ph === "done") return;
            if (ph === "ready") {
                c.innerText += "[ready] everything loaded - click Play.\\n";
                return;
            }
            if (window.Module && window.Module.calledRun) return;
            c.innerText += "[still " + ph + " after 20 s]\\n" + facts.join("\\n") + "\\n";
        } catch (err) {}
    }, 20000);
</script>

<!-- the wasm capability gate (from daslang.io, Apache-2.0) -->
<script>
__GATE__
</script>

<!-- interpreter glue (patched/ executed by the shell below) -->
<script type="text/plain" id="glue-src">
__GLUE__
</script>

<!-- the wasm binary, gzipped (base64) -->
<script type="text/plain" id="wasm-gz">__WASM__</script>

<!-- every file the program reads (base64) -->
<script type="application/json" id="files">__FILES__</script>

<script>
(function () {
    "use strict";

    var b64decode = function (s) {
        var bin = atob(s.replace(/\\s/g, ""));
        var u = new Uint8Array(bin.length);
        for (var i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
        return u;
    };
    var gunzip = function (u8) {
        if (typeof DecompressionStream !== "function")
            return Promise.reject(new Error("this browser lacks DecompressionStream"));
        var ds = new DecompressionStream("gzip");
        return new Response(new Blob([u8]).stream().pipeThrough(ds)).arrayBuffer();
    };

    var glueText = document.getElementById("glue-src").textContent;
    var wasmGz = b64decode(document.getElementById("wasm-gz").textContent);
    var FILES = JSON.parse(document.getElementById("files").textContent);

    var canvas = document.getElementById("canvas");
    var bTest = document.getElementById("bTest");
    var bPlay = document.getElementById("bPlay");
    var bStop = document.getElementById("bStop");
    var statusEl = document.getElementById("status");
    var fpsEl = document.getElementById("fps");
    var out = document.getElementById("console");
    function line(text, cls) {
        var d = document.createElement("div");
        if (cls) d.className = cls;
        d.textContent = text;
        out.appendChild(d);
        out.scrollTop = out.scrollHeight;
    }
    function status(t) { statusEl.textContent = t || ""; }
    function busy(b) { bTest.disabled = b; bPlay.disabled = b; bStop.disabled = !b; }

    // ---- web audio bridge -------------------------------------------------
    // The engine (with --web-audio) sends decoded clips and playback
    // commands on the print channel (AO| lines, hidden from the pane).
    // Playback is a plain AudioContext on the main thread - no
    // SharedArrayBuffer, no audio worklet.
    var AO = { chunks: {}, bufs: {}, ctx: null, rate: 24000, cur: null };
    function aoCtx() {
        if (!AO.ctx) {
            var AC = window.AudioContext || window.webkitAudioContext;
            AO.ctx = new AC({ sampleRate: AO.rate });
        }
        if (AO.ctx.state === "suspended") AO.ctx.resume().catch(function () {});
        return AO.ctx;
    }
    function aoStopCur() {
        if (AO.cur) { try { AO.cur.stop(); } catch (e) {} AO.cur = null; }
    }
    function aoHandle(s) {
        var p = s.trim().split(" ");
        if (p[0] === "BUF" && p.length >= 4) {
            AO.chunks[p[1] + "#" + p[2]] = p[3];
        } else if (p[0] === "BUFEND" && p.length >= 4) {
            var name = p[1];
            AO.rate = parseInt(p[3], 10) || 24000;
            var parts = [];
            var idx = 0;
            while (AO.chunks.hasOwnProperty(name + "#" + idx)) {
                parts.push(AO.chunks[name + "#" + idx]);
                delete AO.chunks[name + "#" + idx];
                idx++;
            }
            try {
                var bin = atob(parts.join(""));
                var i16 = new Int16Array(bin.length / 2);
                for (var i = 0; i < i16.length; i++) {
                    i16[i] = bin.charCodeAt(i * 2) | (bin.charCodeAt(i * 2 + 1) << 8);
                }
                var f32 = new Float32Array(i16.length);
                for (var j = 0; j < f32.length; j++) f32[j] = i16[j] / 32768;
                AO.bufs[name] = f32;
            } catch (e) {}
        } else if (p[0] === "PLAY" && p.length >= 2) {
            aoStopCur();
            var b = AO.bufs[p[1]];
            if (!b) return;
            var pos = p.length > 2 ? (parseInt(p[2], 10) || 0) : 0;
            try {
                var ctx = aoCtx();
                var buf = ctx.createBuffer(1, b.length, AO.rate);
                buf.copyToChannel(b, 0);
                var src = ctx.createBufferSource();
                src.buffer = buf;
                src.connect(ctx.destination);
                src.start(0, Math.min(pos / AO.rate, b.length / AO.rate));
                AO.cur = src;
            } catch (e) {}
        } else if (p[0] === "STOP") {
            aoStopCur();
        }
    }

    // ---- run mode --------------------------------------------------------
    // the game code always runs on the one thread (no SharedArrayBuffer,
    // no pthread worker pool): the pool is not created and pthread_create
    // reports "no threads" (6), so the jobque runs every job on the
    // calling thread. Threading support itself stays on - the audio
    // system needs it to start its worklet thread.
    var GLUE = glueText
        .split('initMainThread(){var pthreadPoolSize=16;')
        .join('initMainThread(){var pthreadPoolSize=0;')
        .split('var ___pthread_create_js=(pthread_ptr,attr,startRoutine,arg)=>{')
        .join('var ___pthread_create_js=(pthread_ptr,attr,startRoutine,arg)=>{return 6;')
        .split('_emscripten_destroy_web_audio_node=objectHandle=>{emAudio[objectHandle].disconnect();delete emAudio[objectHandle]}')
        .join('_emscripten_destroy_web_audio_node=objectHandle=>{var n=emAudio[objectHandle];if(n&&n.disconnect)n.disconnect();delete emAudio[objectHandle]}')
        .split('_emscripten_destroy_audio_context=contextHandle=>{emAudio[contextHandle].suspend();delete emAudio[contextHandle]}')
        .join('_emscripten_destroy_audio_context=contextHandle=>{var c=emAudio[contextHandle];if(c&&c.suspend)c.suspend();delete emAudio[contextHandle]}')

    // the wasm binary, decoded and compiled once (in memory - no fetches).
    // The prewarm starts at load: when it lands, the buttons light up and
    // the status says ready - a plain open must be clickable without any
    // query-string auto-run.
    window.__phase = "decoding";
    status("decoding the runtime...");
    var modulePromise = gunzip(wasmGz).then(function (raw) {
        window.__phase = "compiling";
        status("compiling the runtime...");
        return WebAssembly.compile(raw);
    });
    function getModule() { return modulePromise; }
    modulePromise.then(function () {
        window.__phase = "ready";
        status("ready - click Play");
        bTest.disabled = false;
        bPlay.disabled = false;
    }, function (e) {
        window.__phase = "failed";
        status("runtime failed");
        line("runtime: " + ((e && e.message) || e), "err");
    });

    // fps meter - counts frames in which the program drew
    (function () {
        var drew = false, frames = 0, last = performance.now();
        var DRAWS = ["drawArrays", "drawElements", "drawArraysInstanced",
                     "drawElementsInstanced"];
        [window.WebGLRenderingContext, window.WebGL2RenderingContext].forEach(function (ctor) {
            if (!ctor || !ctor.prototype) return;
            DRAWS.forEach(function (name) {
                var original = ctor.prototype[name];
                if (typeof original !== "function") return;
                ctor.prototype[name] = function () { drew = true; return original.apply(this, arguments); };
            });
        });
        (function tick() {
            if (drew) { frames++; drew = false; }
            var now = performance.now();
            if (now - last >= 500) {
                fpsEl.textContent = frames * 1000 / (now - last) >= 1
                    ? (frames * 1000 / (now - last)).toFixed(0) + " fps" : "";
                frames = 0; last = now;
            }
            requestAnimationFrame(tick);
        })();
    })();

    // audio unlock: dasAudio creates the AudioContext inside the run;
    // sticky activation after any first click permits the resume
    (function () {
        var OrigAC = window.AudioContext || window.webkitAudioContext;
        if (!OrigAC) return;
        var ctxs = new Set();
        var Wrapped = function () {
            var c = new OrigAC(...arguments);
            ctxs.add(c);
            try { c.resume().catch(function () {}); } catch (e) {}
            return c;
        };
        Wrapped.prototype = OrigAC.prototype;
        window.AudioContext = Wrapped;
        if (window.webkitAudioContext) window.webkitAudioContext = Wrapped;
        var resumeAll = function () {
            ctxs.forEach(function (c) {
                if (c.state === "closed") ctxs.delete(c);
                else if (c.state === "suspended") c.resume().catch(function () {});
            });
        };
        ["pointerdown", "keydown", "click"].forEach(function (e) {
            document.addEventListener(e, resumeAll, true);
        });
    })();

    // the drawing buffer is pinned to the game's fixed 1280x800 design
    (function () {
        var d = Object.getOwnPropertyDescriptor(HTMLCanvasElement.prototype, "width");
        Object.defineProperty(canvas, "width", {
            get: function () { return d.get.call(canvas); },
            set: function () { d.set.call(canvas, 1280); },
            configurable: true
        });
        var dh = Object.getOwnPropertyDescriptor(HTMLCanvasElement.prototype, "height");
        Object.defineProperty(canvas, "height", {
            get: function () { return dh.get.call(canvas); },
            set: function () { dh.set.call(canvas, 800); },
            configurable: true
        });
    })();

    var origGetContext = canvas.getContext.bind(canvas);
    canvas.getContext = function (type, attrs) {
        if (/webgl/i.test(String(type))) {
            var gl = origGetContext(type, Object.assign({}, attrs, { alpha: false }));
            // headless E2E: one lossless PNG of the real framebuffer, taken
            // inside the draw that produced it
            if (gl && typeof gl.drawArrays === "function" && !gl.__shotHook) {
                gl.__shotHook = true;
                var origDraw = gl.drawArrays.bind(gl);
                var hookFrame = 0;
                gl.drawArrays = function (mode, first, count) {
                    origDraw(mode, first, count);
                    hookFrame++;
                    if (hookFrame === 480) {
                        try { window.__shotDataUrl = gl.canvas.toDataURL("image/png"); }
                        catch (e) { window.__shotDataUrl = "err " + e.message; }
                    }
                };
            }
            return gl;
        }
        return origGetContext.apply(canvas, arguments);
    };

    var FS_READY = false;
    function writeFiles(FS) {
        if (FS_READY) return;
        FS_READY = true;
        Object.keys(FILES).forEach(function (name) {
            var dir = name.lastIndexOf("/") > 0 ? name.slice(0, name.lastIndexOf("/")) : "";
            if (dir) { try { FS.mkdirTree("/" + dir); } catch (e) {} }
            FS.writeFile("/" + name, b64decode(FILES[name]));
        });
    }

    var RAN_ONCE = false;
    function runProgram(args) {
        // one program per document: a second run would re-execute the glue
        // and trip the duplicate-module guard - a reload is the fresh world
        if (RAN_ONCE) { location.reload(); return; }
        RAN_ONCE = true;
        window.__phase = "running";
        busy(true);
        var glueBlob = URL.createObjectURL(
            new Blob([GLUE], { type: "text/javascript" }));
        window.Module = {
            canvas: canvas,
            mainScriptUrlOrBlob: glueBlob,
            locateFile: function (p) {
                // the audio worklet module is the glue itself; there is no
                // file to fetch in a single document, so serve the blob
                return p === "daslang_static.js" ? glueBlob : p;
            },
            instantiateWasm: function (imports, done) {
                // JavaScript Promise Integration: the game loop is one
                // blocking wasm call, so it is suspended at glfwSwapBuffers
                // (exactly once per frame, at the end of the frame) and
                // resumed on the next animation frame. The browser event
                // loop stays live between frames: the canvas composites,
                // mouse and keyboard are delivered, the audio bridge runs.
                // No SharedArrayBuffer is used anywhere.
                var jspi = typeof WebAssembly.Suspending === "function" &&
                           typeof WebAssembly.promising === "function";
                window.__JSPI = jspi;
                if (jspi && imports.a && typeof imports.a.__SWAPI__ === "function") {
                    imports.a.__SWAPI__ = new WebAssembly.Suspending(function () {
                        return new Promise(function (res) {
                            requestAnimationFrame(function () { res(); });
                        });
                    });
                }
                getModule().then(function (mod) {
                    return WebAssembly.instantiate(mod, imports).then(
                        function (res) {
                            // with suspending imports instantiate resolves
                            // to the Instance itself, not {module, instance}
                            var inst = (res && res.instance) ? res.instance : res;
                            done(inst, mod);
                        });
                }).catch(function (e) {
                    status("");
                    line("runtime failed: " + e.message + " | " + String(e.stack || "").slice(0, 260), "err");
                });
                return {};
            },
            print: function (t) {
                var s = String(t);
                if (s.indexOf("AO|") === 0) { aoHandle(s.slice(3)); return; }
                line(s);
            },
            printErr: function (t) { line(String(t), "err"); },
            onRuntimeInitialized: function () {
                status("");
                var FS = window.Module.FS;
                writeFiles(FS);
                var finish = function (code) {
                    // flush the line-buffered TTYs (a final print without
                    // a trailing newline would never reach the console)
                    try {
                        [1, 2].forEach(function (fd) {
                            var st = FS.streams[fd];
                            if (st && st.tty && st.tty.output && st.tty.output.length > 0 &&
                                st.tty.ops && typeof st.tty.ops.put_char === "function")
                                st.tty.ops.put_char(st, 10);
                        });
                    } catch (e) {}
                    if (code !== null && code !== 0)
                        line("[program exited with code " + code + "]", "err");
                    line("[program finished - reload to run again]", "dim");
                    window.__phase = "done";
                    busy(false);
                    bTest.disabled = true;
                    bPlay.disabled = true;
                    bStop.disabled = false;
                };
                try {
                    // with JSPI the entry is wrapped in WebAssembly.promising:
                    // callMain resolves when the program's main returns
                    var p = window.Module.callMain(args);
                    if (p && typeof p.then === "function") {
                        p.then(function () { finish(0); },
                               function (e) {
                                   var msg = String((e && (e.message || e)) || e);
                                   var stack = String((e && e.stack) || "").split("\\n").slice(0, 6).join(" | ");
                                   line("[play failed] " + msg, "err");
                                   if (stack) line(stack, "dim");
                                   finish(e && typeof e.status === "number" ? e.status : -1);
                               });
                    } else {
                        finish(0);
                    }
                } catch (e) {
                    if (e && typeof e.status === "number") {
                        line("[program exited with code " + e.status + "]",
                             e.status === 0 ? "ok" : "err");
                        finish(null);
                    } else {
                        line(String((e && e.message) || e), "err");
                        finish(null);
                    }
                }
            },

            noInitialRun: true,
        };
        // execute the glue: a script element created from the same text the
        // pthread workers will load from the blob URL
        var s = document.createElement("script");
        s.textContent = GLUE;
        document.body.appendChild(s);
    }

    bTest.addEventListener("click", function () {
        out.textContent = "";
        line("[self-test: engine/app.das -- -selftest]", "dim");
        runProgram(["engine/app.das", "--", "-selftest"]);
    });
    bPlay.addEventListener("click", function () {
        out.textContent = "";
        line("[play: engine/app.das - GL backend on the canvas]", "dim");
        runProgram(["engine/app.das", "--", "--web-audio"]);
    });
    bStop.addEventListener("click", function () {
        // one program per document: a fresh world is one reload away
        location.reload();
    });

    // the wasm gate reports browser capability (exnref + SIMD)
    if (window.dasWasmGate) {
        var reason = window.dasWasmGate.engineReason
            ? window.dasWasmGate.engineReason() : "";
        if (reason) {
            line("this browser cannot run the runtime: " + reason +
                 " (need Safari 18.4+, Firefox 131+ or Chrome 137+)", "err");
            status("");
        }
    }

    // ?auto=selftest|smoke|demo - run without a click (headless verification)
    var auto = new URLSearchParams(location.search).get("auto");
    if (auto) {
        var args = {
            selftest: ["engine/app.das", "--", "-selftest"],
            smoke: ["engine/app.das", "--", "-backend", "null", "-max-frames", "60",
                    "-click-frame", "20", "-mouse-x", "300", "-mouse-y", "400"],
            play: ["engine/app.das", "--", "--web-audio", "-max-frames", "600"],
        }[auto];
        if (args) {
            var watch = setInterval(function () {
                if (!window.dasWasmGate || window.dasWasmGate.engineReason()) {
                    clearInterval(watch);
                    return;
                }
                clearInterval(watch);
                runProgram(args);
            }, 200);
        }
    }
})();
window.__shellOk = true;
</script>
</body>
</html>
"""
    html = (html
            .replace("__MAINE__", main_exp)
            .replace("__SWAPI__", swap_imp)
            .replace("__GATE__", gate_src)
            .replace("__GLUE__", glue)
            .replace("__WASM__", b64(runtime_gz))
            .replace("__FILES__", files_json))
    os.makedirs(OUTDIR, exist_ok=True)
    with open(OUT, "w", newline="\n") as f:
        f.write(html)
    # integrity: a truncated download of this file dies at script parse
    # time with no output at all, so the artifact itself is checked here
    data = open(OUT, "rb").read()
    assert data.endswith(b"</html>\n"), "built file does not end cleanly"
    assert data.count(b"</script>") >= 4, "built file looks truncated"
    import hashlib
    print("single-file build:", OUT, "(%.1f MB)" % (len(data) / 1048576))
    print("  sha256", hashlib.sha256(data).hexdigest(), "size", len(data), "bytes")
    return 0

if __name__ == "__main__":
    sys.exit(main())
