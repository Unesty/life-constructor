#!/usr/bin/env python3
# OneTri web build.
#
# Assembles onetri/web/ - a self-contained static site that runs the
# SAME engine sources in the browser:
#   web/engine, web/game, web/maze, web/models, web/sounds  copies of the package
#   web/runtime/daslang_static.js                  the daslang interpreter
#                                                  compiled to wasm (glue)
#   web/runtime/daslang_static.wasm.gz             the runtime binary (gzip;
#                                                  decompressed in the page)
#   web/wasm-gate.js, web/coi-serviceworker.js     browser support files
#   web/index.html, web/run-frame.html             the shell (this project)
#
# The runtime is the daslang.io playground build of daslang v0.6.5 - the
# SAME version as the desktop SDK (tools/mksdk.sh). It is downloaded once,
# pinned by SHA-256 in web/RUNTIME_INFO.txt and cached in the workspace in
# gzipped form (8.3 MB; the raw binary is 42.7 MB).
#
# NOTE: daslang exits 0 on failures; the site itself is verified by
# tools/webverify.js (node) and tools/webrun_chrome.py (headless browser).
import glob, gzip, hashlib, json, os, shutil, sys, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WEB = os.path.join(ROOT, "web")
CACHE = "/var/tmp/onetri_webcache"
BASE = "https://daslang.io/playground"
FILES_BASE = "https://daslang.io/files"

RUNTIME_JS_URL = BASE + "/daslang_static.js"
RUNTIME_WASM_URL = BASE + "/daslang_static.wasm"
GATE_URL = FILES_BASE + "/wasm-gate.js"
COI_URL = "https://daslang.io/coi-serviceworker.js"

COPY_DIRS = ["engine", "game", "maze", "models", "sounds"]

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def fetch(url, dest):
    if os.path.exists(dest) and os.path.getsize(dest) > 0:
        return
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    print("fetch", url)
    with urllib.request.urlopen(url, timeout=300) as r, open(dest, "wb") as f:
        while True:
            chunk = r.read(1 << 20)
            if not chunk:
                break
            f.write(chunk)

def copy_tree(src_rel):
    src = os.path.join(ROOT, src_rel)
    dst = os.path.join(WEB, src_rel)
    if os.path.exists(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst)

def main():
    os.makedirs(WEB, exist_ok=True)
    # 1. package copies (the site is self-contained)
    for d in COPY_DIRS:
        copy_tree(d)
    # 2. runtime download + cache
    os.makedirs(CACHE, exist_ok=True)
    js = os.path.join(CACHE, "daslang_static.js")
    wasm = os.path.join(CACHE, "daslang_static.wasm")
    fetch(RUNTIME_JS_URL, js)
    fetch(RUNTIME_WASM_URL, wasm)
    gate = os.path.join(CACHE, "wasm-gate.js")
    fetch(GATE_URL, gate)
    coi = os.path.join(CACHE, "coi-serviceworker.js")
    try:
        fetch(COI_URL, coi)
    except Exception as e:
        print("coi-serviceworker fetch failed (%s) - isolation must come" % e)
        print("from server headers; web/README section covers this")
        coi = None
    # 3. install into web/
    rt = os.path.join(WEB, "runtime")
    os.makedirs(rt, exist_ok=True)
    shutil.copy(js, os.path.join(rt, "daslang_static.js"))
    gz = os.path.join(rt, "daslang_static.wasm.gz")
    with open(wasm, "rb") as fin, gzip.open(gz, "wb", compresslevel=9) as fout:
        shutil.copyfileobj(fin, fout)
    shutil.copy(gate, os.path.join(WEB, "wasm-gate.js"))
    if coi:
        shutil.copy(coi, os.path.join(WEB, "coi-serviceworker.js"))
    # 4. pin the runtime identity
    info = os.path.join(WEB, "RUNTIME_INFO.txt")
    with open(info, "w", newline="\n") as f:
        f.write("# OneTri web runtime - daslang playground build\n")
        f.write("js_url: %s\n" % RUNTIME_JS_URL)
        f.write("wasm_url: %s\n" % RUNTIME_WASM_URL)
        f.write("js_sha256: %s\n" % sha256(js))
        f.write("wasm_sha256: %s\n" % sha256(wasm))
        f.write("wasm_bytes: %d\n" % os.path.getsize(wasm))
        f.write("wasm_gz_bytes: %d\n" % os.path.getsize(gz))
    # 5a. the desktop module cache - the wasm interpreter loads these
    # serialized modules instead of re-expanding every macro (the compile
    # phase does not fit the 2 GB wasm linear memory alongside the run).
    # Stale entries are ignored by content hash, so this is always safe.
    cachedst = os.path.join(WEB, "cache")
    if os.path.exists(cachedst):
        shutil.rmtree(cachedst)
    os.makedirs(cachedst, exist_ok=True)
    cache_names = []
    cachesrc = os.path.join(ROOT, ".cache", "daslang", "module_cache")
    if os.path.isdir(cachesrc):
        # only the CURRENT engine/app.das entry - every source edit and
        # every verification driver leaves its own ~5 MB cache file here,
        # and the wasm runtime ignores stale hashes anyway
        cands = [fn for fn in os.listdir(cachesrc)
                 if fn.startswith("app-") and fn.endswith(".dascache")]
        if cands:
            cands.sort(key=lambda fn: os.path.getmtime(os.path.join(cachesrc, fn)))
            newest = cands[-1]
            shutil.copy(os.path.join(cachesrc, newest), os.path.join(cachedst, newest))
            cache_names.append(newest)
    print("  module cache entries:", len(cache_names))
    # 5. file manifest the shell fetches and writes into the frame's MEMFS
    names = []
    for d in COPY_DIRS:
        base = os.path.join(WEB, d)
        for fn in sorted(os.listdir(base)):
            if os.path.isfile(os.path.join(base, fn)):
                names.append("%s/%s" % (d, fn))
    for fn in cache_names:
        names.append("cache/" + fn)
    with open(os.path.join(WEB, "files.json"), "w", newline="\n") as f:
        json.dump(names, f, indent=1)
        f.write("\n")
    # 6. summary
    n_src = sum(len(files) for d in COPY_DIRS
                for _, _, files in os.walk(os.path.join(WEB, d)))
    print("web site ready at", WEB)
    print("  sources+data files:", n_src)
    print("  runtime js: %d bytes, wasm gz: %d bytes (raw %d)"
          % (os.path.getsize(os.path.join(rt, "daslang_static.js")),
             os.path.getsize(gz), os.path.getsize(wasm)))
    print("  runtime wasm sha256:", sha256(wasm))

if __name__ == "__main__":
    main()
