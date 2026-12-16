#!/usr/bin/env python3
# OneTri Linux build.
# Packs a self-contained zip: the verified source tree PLUS the daslang
# runtime closure PLUS run.sh (play) and check.sh (self-verify).  There is no
# C++ build here: the interpreter/engine host is the Linux executable, same
# as in every verification run.  The zip is verified by unpacking it and
# RUNNING check.sh from the extracted tree: both selftests + both goldens.
#
# Portable path parameters (all optional; environment equivalents in caps):
#   --source-root DIR    source checkout       (ONETRI_SOURCE_ROOT)
#   --sdk-dir DIR        runtime/content root  (ONETRI_SDK_DIR)
#   --bundle-dir DIR     official SDK/bundle   (ONETRI_DASLANG_SDK_DIR/DASLANG_ROOT)
#   --runtime-root DIR   complete staged tree  (ONETRI_RUNTIME_ROOT)
#   --content-dir DIR    daslib/modules/skills (ONETRI_CONTENT_DIR)
#   --release-dir DIR    output directory      (ONETRI_RELEASE_DIR)
#   --output FILE        exact zip path        (ONETRI_LINUX_ZIP)
#   --temp-dir DIR       scratch parent        (ONETRI_TEMP_DIR, default: system)
#   --skip-check         pack without running the relocated check.sh
#   --no-restore         never invoke tools/mksdk.sh automatically
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import manifest

RUNLIBS = ["liblibDaScriptDyn.so", "liblibDaScriptDyn_runtime.so", "daslang.so", "libglfw.so.3.5"]

RUN_SH = """#!/bin/bash
# OneTri / Forest Maze - Linux play script.
#   ./run.sh                        - OneTri (the engine loads engine/app.das)
#   ./run.sh -script maze/app.das   - Forest Maze
#   ./run.sh -script chat/app.das   - AI chat
# The launcher is bin/onetri - the COMPILED ENGINE EXECUTABLE (PLAN
# ADDENDUM #8) that loads the plain-text scripts at runtime; the GL
# backend opens a window (llvmpipe or any real GPU); -backend null is
# the headless logic mode (no pixels by design - no own rasterizer).
cd "$(dirname "$0")"
export LD_LIBRARY_PATH="$PWD/lib"
exec ./bin/onetri "$@"
"""

CHECK_SH = """#!/bin/bash
# OneTri / Forest Maze - Linux self-verify (selftests + goldens).
set -e
cd "$(dirname "$0")"
export LD_LIBRARY_PATH="$PWD/lib"
fail() { echo "LINUX CHECK FAILED: $1"; exit 1; }

cmp -s ./bin/onetri ./bin/daslang || fail "bin/daslang is not the sandboxed host alias"

OUT=$(./bin/onetri -- -selftest 2>&1) || fail "engine selftest crashed"
echo "$OUT" | grep -q "SELFTEST RESULT OK" || { echo "$OUT" | tail -5; fail "engine selftest"; }

OUT=$(./bin/onetri -script maze/app.das -- -selftest 2>&1) || fail "maze selftest crashed"
echo "$OUT" | grep -q "MZTEST RESULT OK" || { echo "$OUT" | tail -5; fail "maze selftest"; }

OUT=$(./bin/onetri -script chat/app.das -- -selftest 2>&1) || fail "chat selftest crashed"
echo "$OUT" | grep -q "CHAT SELFTEST RESULT OK" || { echo "$OUT" | tail -5; fail "chat selftest"; }

OUT=$(./bin/onetri -- -backend null -max-frames 1000 -click-frame 30,60 -mouse-x 1279 -mouse-y 400 2>&1) || fail "onetri golden crashed"
echo "$OUT" | grep -q "POLYCHECK tris 1000 frames 1000" || { echo "$OUT"; fail "onetri polycheck"; }
echo "$OUT" | grep -q "STATE gs=5 score=0 lives=3 kills=0 wave=1 grazes=0 bullets=3 enemies=4" || { echo "$OUT"; fail "onetri golden"; }

OUT=$(./bin/onetri -script maze/app.das -- -backend null -auto-solve -seed 7 -max-frames 9000 2>&1) || fail "maze golden crashed"
echo "$OUT" | grep -q "POLYCHECK tris 7177 frames 7177" || { echo "$OUT"; fail "maze polycheck"; }
echo "$OUT" | grep -q "STATE px=2.1 py=4.5 yaw=6.2 won=1 time=79.0 frames=7177 seed=7" || { echo "$OUT"; fail "maze golden"; }

echo "LINUX CHECK OK"
"""


def env_path(name, default=None):
    value = os.environ.get(name)
    return os.path.abspath(value) if value else default


def parse_args(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--source-root", default=env_path("ONETRI_SOURCE_ROOT", ROOT))
    ap.add_argument("--sdk-dir", default=env_path("ONETRI_SDK_DIR"))
    ap.add_argument("--bundle-dir", default=env_path(
        "ONETRI_DASLANG_SDK_DIR", env_path("DASLANG_ROOT")))
    ap.add_argument("--runtime-root", default=env_path("ONETRI_RUNTIME_ROOT"))
    ap.add_argument("--content-dir", default=env_path("ONETRI_CONTENT_DIR"))
    ap.add_argument("--release-dir", default=env_path("ONETRI_RELEASE_DIR"))
    ap.add_argument("--output", default=env_path("ONETRI_LINUX_ZIP"))
    ap.add_argument("--temp-dir", default=os.environ.get("ONETRI_TEMP_DIR"))
    ap.add_argument("--skip-check", action="store_true")
    ap.add_argument("--no-restore", action="store_true")
    return ap.parse_args(argv)


def resolve_runtime(args):
    source_root = os.path.abspath(args.source_root)
    sdk = os.path.abspath(args.sdk_dir) if args.sdk_dir else os.path.join(source_root, "sdk")
    bundle_explicit = bool(args.bundle_dir)
    bundle = (os.path.abspath(args.bundle_dir) if args.bundle_dir
              else "/var/tmp/dsdk/daslang_bundle")

    def runtime_from(root):
        libs = {f: os.path.join(root, "lib", f) for f in RUNLIBS}
        return {
            "root": root,
            "bin": os.path.join(root, "bin", "daslang"),
            "host": os.path.join(root, "bin", "onetri"),
            "libs": libs,
        }

    if args.runtime_root:
        runtime = runtime_from(os.path.abspath(args.runtime_root))
    else:
        sdk_runtime = runtime_from(sdk)
        if (os.path.isfile(sdk_runtime["bin"])
                and all(os.path.isfile(p) for p in sdk_runtime["libs"].values())):
            runtime = sdk_runtime
        else:
            runtime = runtime_from(bundle)
        # The host is project-built and normally lives in the workspace sdk
        # even when the upstream runtime closure comes from the SDK bundle.
        if not os.path.isfile(runtime["host"]):
            runtime["host"] = os.path.join(sdk, "bin", "onetri")

    content = args.content_dir
    if not content:
        for candidate in (args.runtime_root, sdk, bundle):
            if candidate and os.path.isdir(os.path.join(candidate, "daslib")):
                content = candidate
                break
    if not content:
        content = sdk
    return source_root, sdk, bundle, runtime, os.path.abspath(content), bundle_explicit


def runtime_rows(runtime):
    rows = []
    # bin/daslang is a sandboxed compatibility alias of the host, not the
    # unrestricted stock SDK launcher.  This keeps developer/assistant
    # script-first invocations on the same path-based sandbox as bin/onetri.
    wanted = [
        ("onetri/bin/onetri", runtime["host"]),
        ("onetri/bin/daslang", runtime["host"]),
    ] + [("onetri/lib/" + name, path) for name, path in runtime["libs"].items()]
    for zrel, src in wanted:
        if not os.path.isfile(src):
            print("MISSING runtime file:", src)
            sys.exit(1)
        data = open(src, "rb").read()
        import hashlib
        rows.append((zrel, hashlib.sha256(data).hexdigest(), len(data)))
    return rows


def main(argv=None):
    args = parse_args(argv)
    source_root, sdk, bundle, runtime, content, bundle_explicit = resolve_runtime(args)
    release_dir = (os.path.abspath(args.release_dir) if args.release_dir
                   else os.path.join(source_root, "release"))
    zip_path = (os.path.abspath(args.output) if args.output
                else os.path.join(release_dir, "onetri-linux.zip"))
    os.makedirs(os.path.dirname(zip_path), exist_ok=True)

    # Restore only when the caller did not provide a complete runtime and did
    # not opt out.  mksdk.sh receives the same path parameters.
    if not args.no_restore and (
            not os.path.isfile(runtime["bin"])
            or not os.path.isfile(runtime["host"])):
        env = dict(os.environ)
        env["ONETRI_WORKSPACE"] = source_root
        env["ONETRI_SDK_DIR"] = sdk
        if bundle_explicit:
            env["ONETRI_DASLANG_SDK_DIR"] = bundle
        else:
            # Let mksdk.sh use (and populate) its own work directory.
            env.pop("ONETRI_DASLANG_SDK_DIR", None)
            env.pop("DASLANG_ROOT", None)
        print("[mklinux] restoring the daslang runtime (tools/mksdk.sh)...")
        subprocess.run(["bash", os.path.join(source_root, "tools", "mksdk.sh")],
                       check=True, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, env=env)
        source_root, sdk, bundle, runtime, content, bundle_explicit = resolve_runtime(args)

    rows = manifest.collect(source_root)
    mrows = runtime_rows(runtime)
    temp_parent = args.temp_dir
    if temp_parent:
        os.makedirs(temp_parent, exist_ok=True)
    tmp = tempfile.mkdtemp(dir=temp_parent)
    ex = tempfile.mkdtemp(dir=temp_parent)
    try:
        run_p = os.path.join(tmp, "run.sh")
        chk_p = os.path.join(tmp, "check.sh")
        manifest_p = os.path.join(tmp, "MANIFEST.txt")
        open(run_p, "w", newline="\n").write(RUN_SH)
        open(chk_p, "w", newline="\n").write(CHECK_SH)
        open(manifest_p, "w", newline="\n").write(manifest.render(rows + mrows))
        os.chmod(run_p, 0o755)
        os.chmod(chk_p, 0o755)

        if os.path.exists(zip_path):
            os.remove(zip_path)
        with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as z:
            for rel, _d, _s in rows:
                z.write(os.path.join(source_root, rel), "onetri/" + rel)
            z.write(manifest_p, "onetri/MANIFEST.txt")
            z.write(runtime["host"], "onetri/bin/daslang")
            z.write(runtime["host"], "onetri/bin/onetri")
            for name, path in runtime["libs"].items():
                z.write(path, "onetri/lib/" + name)
            # das root = the binary's parent: ship the module sources the
            # verified tree uses (daslib, modules, skills).  Module caches
            # contain machine-local absolute paths and are never shipped.
            for tree in ("daslib", "modules", "skills"):
                tdir = os.path.join(content, tree)
                if not os.path.isdir(tdir):
                    continue
                for dirpath, dirnames, filenames in os.walk(tdir):
                    dirnames[:] = [d for d in dirnames if d != "__pycache__"]
                    for fn in sorted(filenames):
                        if fn == ".das_module.manifest":
                            continue
                        full = os.path.join(dirpath, fn)
                        rel = os.path.relpath(full, content)
                        z.write(full, "onetri/" + rel)
            z.write(run_p, "onetri/run.sh")
            z.write(chk_p, "onetri/check.sh")

        # verify: unpack + RUN check.sh
        with zipfile.ZipFile(zip_path) as z:
            if z.testzip() is not None:
                print("CORRUPT ENTRY in the linux zip")
                sys.exit(1)
            z.extractall(ex)
        base = os.path.join(ex, "onetri")
        for rel in ("bin/daslang", "bin/onetri", "run.sh", "check.sh"):
            os.chmod(os.path.join(base, rel), 0o755)
        for f in RUNLIBS:
            os.chmod(os.path.join(base, "lib", f), 0o755)
        if not args.skip_check:
            r = subprocess.run(["bash", os.path.join(base, "check.sh")],
                               capture_output=True, text=True, timeout=900)
            print(r.stdout.strip()[-400:])
            if r.returncode != 0 or "LINUX CHECK OK" not in r.stdout:
                print("LINUX BUILD FAILED (check.sh)")
                sys.exit(1)
        print("linux zip:", zip_path, "(%d bytes)" % os.path.getsize(zip_path))
        print("LINUX BUILD OK")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
        shutil.rmtree(ex, ignore_errors=True)


if __name__ == "__main__":
    main()
