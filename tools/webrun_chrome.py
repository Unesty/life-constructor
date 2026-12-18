#!/usr/bin/env python3
# OneTri web end-to-end: the REAL browser test (headless chromium + CDP).
#
# Serves onetri/web/ on 127.0.0.1 as a plain static site - NO COOP/COEP,
# no service worker and no cross-origin isolation - launches headless
# chromium, hides SharedArrayBuffer from the page, and drives it through
# tools/webrun_cdp.mjs. This is the GitHub Pages hosting model.
#
# Set E2E_ISOLATED=1 to A/B against the old header-based setup. Set
# CHROMIUM=/path/to/chrome-headless-shell when chromium is not on PATH:
#   selftest  - ?auto=selftest -> console pane must show the assertion lines
#               ending with "SELFTEST RESULT OK"
#   smoke     - ?auto=smoke    -> "POLYCHECK tris 60 frames 60"
#   playshot  - ?auto=play     -> viewport screenshot of the running game,
#               converted to lossless WebP (the chromium PNG is an
#               intermediate and is deleted; policy V6)
#   plain     - no query/click -> normal user load must start by itself with
#               no visible debug/error output and a rendered canvas
#
# Usage: python3 tools/webrun_chrome.py selftest|smoke|playshot|plain
import functools, hashlib, http.server, json, os, subprocess, sys, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WEB = os.path.join(ROOT, "web")
PORT = 8123
NODE = os.environ.get("NODE", "/var/tmp/node-v24.10.0-linux-x64/bin/node")

# every request the served site makes - the single-file build must produce
# exactly one (its own document); asserted when E2E_DOC is set
REQUESTS = []

class Handler(http.server.SimpleHTTPRequestHandler):
    def log_request(self, code="-", size="-"):
        REQUESTS.append(self.path)
        super().log_request(code, size)
    def end_headers(self):
        if os.environ.get("E2E_ISOLATED") == "1":
            self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
            self.send_header("Cross-Origin-Resource-Policy", "cross-origin")
        self.send_header("Cache-Control", "no-store")
        super().end_headers()
    def log_message(self, *a):
        pass

def main():
    what = sys.argv[1] if len(sys.argv) > 1 else ""
    if what not in ("selftest", "smoke", "playshot", "plain"):
        print("usage: webrun_chrome.py selftest|smoke|playshot|plain")
        return 2
    serve_dir = os.environ.get("E2E_SERVE_DIR", WEB)
    srv = http.server.ThreadingHTTPServer(
        ("127.0.0.1", PORT), functools.partial(Handler, directory=serve_dir))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        chrome_bin = os.environ.get("CHROMIUM", "chromium")
        chrome = subprocess.Popen(
            [chrome_bin, "--headless=new", "--no-sandbox", "--disable-dev-shm-usage",
             "--enable-unsafe-swiftshader", "--use-gl=angle", "--use-angle=swiftshader",
             # the profile lives outside the workspace snapshot: a chromium
             # profile in the workspace grows unbounded (measured 875 MB)
             "--user-data-dir=/tmp/chrome_e2e_profile",
             "--remote-debugging-port=9223", "about:blank"],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        ws_url = None
        t0 = time.time()
        while time.time() - t0 < 30 and ws_url is None:
            line = chrome.stderr.readline()
            if "DevTools listening on" in line:
                ws_url = line.split("DevTools listening on")[1].strip()
        if not ws_url:
            print("chromium did not expose a DevTools socket")
            return 1
        env = dict(os.environ)
        r = subprocess.run([NODE, os.path.join(ROOT, "tools", "webrun_cdp.mjs"),
                            ws_url, what, "/var/tmp"],
                           capture_output=True, text=True, env=env, timeout=480)
        chrome.terminate()
        result = None
        for line in r.stdout.splitlines():
            if line.startswith("CDP-RESULT "):
                result = json.loads(line[len("CDP-RESULT "):])
        if result is None:
            print("no CDP result; stdout:", r.stdout[-500:], "stderr:", r.stderr[-500:])
            return 1
        if os.environ.get("E2E_RESULT_OUT"):
            with open(os.environ["E2E_RESULT_OUT"], "w") as f:
                json.dump(result, f)
        # The whole point of this suite is that the game must not need
        # SharedArrayBuffer or cross-origin isolation.
        jspi_ok = result.get("jspi") is True
        sab_ok = (result.get("sab") == "undefined"
                  and result.get("isolated") is False and jspi_ok)
        # The site must also boot into a usable page: it starts by itself,
        # keeps debug/status UI hidden, and fetches/compiles the wasm exactly
        # once. The single-file document has no network runtime and is checked
        # elsewhere.
        if os.environ.get("E2E_DOC"):
            shell_ok = True
        else:
            aspect = result.get("aspect") or {}
            shell_ok = (result.get("autoStarted") is True
                        and result.get("buttons") is True
                        and result.get("debugVisible") is False
                        and result.get("wasmRequests") == 1
                        and aspect.get("ok") is True)
            if not shell_ok:
                print("SHELL CONTRACT VIOLATED: autoStarted=%r buttons=%r "
                      "debugVisible=%r wasmRequests=%r aspect=%r"
                      % (result.get("autoStarted"), result.get("buttons"),
                         result.get("debugVisible"), result.get("wasmRequests"),
                         aspect))
        if os.environ.get("E2E_ERROR_PROBE") == "1":
            error_ok = result.get("errorVisible") is True
            if not error_ok:
                print("ERROR OUTPUT CONTRACT VIOLATED: the injected error "
                      "did not become visible")
        else:
            error_ok = True
        msaa = result.get("msaa") or {}
        if what in ("playshot", "plain"):
            msaa_ok = (msaa.get("samples") or 0) > 0
            print("MSAA: %r samples (driver max %r)"
                  % (msaa.get("samples"), msaa.get("maxSamples")))
            if not msaa_ok:
                print("MSAA CONTRACT VIOLATED: the WebGL context has no "
                      "multisample buffer")
        else:
            msaa_ok = True
        if not sab_ok:
            print("NO-SAB CONTRACT VIOLATED: crossOriginIsolated=%r, "
                  "SharedArrayBuffer=%r, JSPI=%r"
                  % (result.get("isolated"), result.get("sab"), result.get("jspi")))
        if what in ("playshot", "plain"):
            png = result["png"]
            from PIL import Image
            im = Image.open(png).convert("RGB")
            total = im.size[0] * im.size[1]
            px = im.load()
            nonblack = sum(1 for y in range(0, im.size[1], 2)
                             for x in range(0, im.size[0], 2)
                             if max(px[x, y]) > 40) * 4
            print("framebuffer shot: %s, non-black pixels ~%d of %d"
                  % (im.size, nonblack, total))
            print("console:", (result.get("console") or "")[-240:])
            try:
                os.remove(png)  # PNG never persists (policy V6)
            except OSError:
                pass
            dst = os.path.join(ROOT, "verify", "web_browser_play.webp")
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            im.save(dst, format="WEBP", lossless=True)
            print("saved %s (%d bytes)" % (dst, os.path.getsize(dst)))
            audio_ok = result.get("ao") == 13
            if not audio_ok:
                print("AUDIO CONTRACT VIOLATED: %r of 13 clips reached the page"
                      % result.get("ao"))
            ok = (im.size == (1280, 800) and nonblack > 50
                  and result.get("found") is True
                  and (what == "plain" or result.get("poly") is True)
                  and audio_ok and sab_ok and shell_ok and error_ok and msaa_ok)
        else:
            print("browser console: %d assertion lines, wanted text found: %s"
                  % (result.get("assertions", 0), result.get("found")))
            if not result.get("found"):
                print((result.get("text") or "")[-800:])
            ok = bool(result.get("found")) and sab_ok and shell_ok and error_ok
        if os.environ.get("E2E_DOC"):
            expected = "/" + os.environ["E2E_DOC"]
            extra = sorted(set(r.split("?")[0] for r in REQUESTS if r.split("?")[0] != expected))
            print("requests seen: %d%s" % (len(REQUESTS),
                  "" if not extra else ", UNEXPECTED: %s" % extra))
            ok = ok and not extra and len(REQUESTS) == 1
        print("WEB E2E %s: %s" % (what, "OK" if ok else "FAILED"))
        return 0 if ok else 1
    finally:
        srv.shutdown()

if __name__ == "__main__":
    sys.exit(main())
