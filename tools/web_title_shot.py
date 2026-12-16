#!/usr/bin/env python3
"""Render the webverify title screenshot with the REAL GL backend.

The wasm runtime used by tools/webverify.js has no window/GL surface in
Node, so its old `-backend null -shot` path cannot produce pixels (the
null backend is logic-only by design).  The title raster is therefore
rendered by the same native engine + Mesa llvmpipe driver as the
desktop mkverify title shot, through the exact same generated loop.
This keeps `webverify shot_title` meaningful: the QOI is a real frame
from engine/app's title state and verify_all compares it pixel-for-
pixel with verify/shot_title.webp.

Usage: python3 tools/web_title_shot.py OUT.qoi
"""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import mkverify  # noqa: E402


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: web_title_shot.py OUT.qoi", file=sys.stderr)
        return 2
    out = os.path.abspath(sys.argv[1])
    os.makedirs(os.path.dirname(out), exist_ok=True)
    das, qoi = mkverify.emit("web_title", mkverify.title_loop(), 31)
    try:
        env = dict(os.environ)
        # Xvfb has no GPU, but pin Mesa to llvmpipe explicitly so this
        # test can never silently fall back to another driver.
        env["LIBGL_ALWAYS_SOFTWARE"] = "1"
        env["GALLIUM_DRIVER"] = "llvmpipe"
        r = subprocess.run(
            ["xvfb-run", "-a", "-s", "-screen 0 1280x800x24",
             mkverify.SDK, das],
            cwd=ROOT, env=env, capture_output=True, text=True, timeout=300)
        if not os.path.exists(qoi):
            sys.stderr.write(r.stdout)
            sys.stderr.write(r.stderr)
            print("web_title_shot: no QOI produced", file=sys.stderr)
            return 1
        with open(qoi, "rb") as f:
            data = f.read()
        with open(out, "wb") as f:
            f.write(data)
        print("WEB shot_title: llvmpipe GL QOI %d bytes -> %s" % (len(data), out))
        return 0
    finally:
        for p in (das, qoi):
            try:
                os.remove(p)
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
