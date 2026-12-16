#!/usr/bin/env python3
# OneTri web end-to-end: the REAL browser test (headless chromium + CDP).
#
# Serves onetri/web/ on 127.0.0.1 with COOP/COEP headers (the pthreads
# in the wasm runtime need cross-origin isolation), launches headless
# chromium, and drives it through tools/webrun_cdp.mjs:
#   selftest  - ?auto=selftest -> console pane must show the assertion lines
#               ending with "SELFTEST RESULT OK"
#   smoke     - ?auto=smoke    -> "POLYCHECK tris 60 frames 60"
#   playshot  - ?auto=play     -> viewport screenshot of the running game,
#               converted to lossless WebP (the chromium PNG is an
#               intermediate and is deleted; policy V6)
#
# Usage: python3 tools/webrun_chrome.py selftest|smoke|playshot
import functools, hashlib, http.server, json, os, subprocess, sys, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WEB = os.path.join(ROOT, "web")
PORT = 8123
NODE = "/var/tmp/node-v24.10.0-linux-x64/bin/node"

# every request the served site makes - the single-file build must produce
# exactly one (its own document); asserted when E2E_DOC is set
REQUESTS = []

class Handler(http.server.SimpleHTTPRequestHandler):
    def log_request(self, code="-", size="-"):
        REQUESTS.append(self.path)
        super().log_request(code, size)
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cross-Origin-Resource-Policy", "cross-origin")
        self.send_header("Cache-Control", "no-store")
        super().end_headers()
    def log_message(self, *a):
        pass

def main():
    what = sys.argv[1] if len(sys.argv) > 1 else ""
    if what not in ("selftest", "smoke", "playshot"):
        print("usage: webrun_chrome.py selftest|smoke|playshot")
        return 2
    serve_dir = os.environ.get("E2E_SERVE_DIR", WEB)
    srv = http.server.ThreadingHTTPServer(
        ("127.0.0.1", PORT), functools.partial(Handler, directory=serve_dir))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        chrome = subprocess.Popen(
            ["chromium", "--headless=new", "--no-sandbox", "--disable-dev-shm-usage",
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
        if what == "playshot":
            png = result["png"]
            from PIL import Image
            im = Image.open(png).convert("RGB")
            total = im.size[0] * im.size[1]
            px = im.load()
            white = sum(1 for y in range(0, im.size[1], 2)
                          for x in range(0, im.size[0], 2)
                          if px[x, y][0] > 200 and px[x, y][1] > 200 and px[x, y][2] > 200) * 4
            print("framebuffer shot: %s, white pixels ~%d of %d" % (im.size, white, total))
            print("console:", (result.get("console") or "")[-240:])
            try:
                os.remove(png)  # PNG never persists (policy V6)
            except OSError:
                pass
            dst = os.path.join(ROOT, "verify", "web_browser_play.webp")
            im.save(dst, format="WEBP", lossless=True)
            print("saved %s (%d bytes)" % (dst, os.path.getsize(dst)))
            ok = (im.size == (1280, 800) and white > 50
                  and result.get("poly") is True)
        else:
            print("browser console: %d assertion lines, wanted text found: %s"
                  % (result.get("assertions", 0), result.get("found")))
            if not result.get("found"):
                print((result.get("text") or "")[-800:])
            ok = bool(result.get("found"))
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
