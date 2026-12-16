#!/usr/bin/env python3
"""GL draw-call guard (static, no GPU or apitrace needed).

Rule: the game draws exactly ONE triangle per frame, and that draw lives in
exactly one place: the single glDrawArrays(GL_TRIANGLES, 0, 3) in
engine/render.das (r_gl_tri).  Every other protected or model-owned source
tree must contain zero GL draw calls.

The null-backend tests cannot see GL calls, and tools/gltrace_check.sh needs
apitrace plus Xvfb.  This guard runs on every build, so a raw draw added
anywhere in the trusted tree or in model-owned games/scripts fails CTest.

Usage: python3 tools/gl_draw_guard.py [workspace_root]
Exit status 0 when the rule holds, 1 otherwise.
"""
import os
import re
import sys

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                       os.path.join(os.path.dirname(__file__), ".."))

# Protected and model-owned trees.  chat/ is a separate UI application with
# its own viewer and is intentionally not policed here; the sandbox already
# denies models any GL module.
SCAN_DIRS = ["engine", "game", "maze", "games", "scripts"]
SCAN_EXT = (".das", ".py", ".sh", ".cmake", ".c", ".cpp", ".h", ".hpp")

# Any reference to a GL draw entry point, called or not (`glDrawArrays(`,
# `@@glDrawArrays`, `glMultiDrawArrays`...), so a function-pointer draw
# cannot hide from the guard.
DRAW_RE = re.compile(r"\bgl(?:Multi)?Draw[A-Za-z]*\b")
ALLOWED_FILE = os.path.join("engine", "render.das")
ALLOWED_COUNT = 1


def strip_comments(text):
    # Remove // line comments and # line comments (das/py/sh) so that
    # documentation mentioning a draw call does not count as a draw.
    out = []
    for line in text.splitlines():
        cut = line.find("//")
        if cut >= 0:
            line = line[:cut]
        out.append(line)
    return "\n".join(out)


def main():
    problems = []
    hits = {}
    for d in SCAN_DIRS:
        base = os.path.join(ROOT, d)
        if not os.path.isdir(base):
            continue
        for dirpath, _dirs, files in os.walk(base):
            for name in files:
                if not name.endswith(SCAN_EXT):
                    continue
                path = os.path.join(dirpath, name)
                rel = os.path.relpath(path, ROOT)
                try:
                    with open(path, "r", encoding="utf-8", errors="replace") as f:
                        text = strip_comments(f.read())
                except OSError as e:
                    problems.append(f"cannot read {rel}: {e}")
                    continue
                n = len(DRAW_RE.findall(text))
                if n:
                    hits[rel] = n

    render_count = hits.pop(ALLOWED_FILE, 0)
    if render_count != ALLOWED_COUNT:
        problems.append(
            f"{ALLOWED_FILE}: {render_count} GL draw calls, expected {ALLOWED_COUNT}")
    for rel, n in sorted(hits.items()):
        problems.append(f"{rel}: {n} GL draw call(s) outside engine/render.das")

    if problems:
        print("GL DRAW GUARD FAILED: one triangle per frame is the only allowed draw")
        for p in problems:
            print("  - " + p)
        return 1
    print(f"GL DRAW GUARD OK: {ALLOWED_FILE} has {ALLOWED_COUNT} draw, no other draws")
    return 0


if __name__ == "__main__":
    sys.exit(main())
