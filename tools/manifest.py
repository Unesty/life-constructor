#!/usr/bin/env python3
# OneTri integrity manifest.
# Writes MANIFEST.txt: SHA-256 and size of every source and data file that
# ships in the package (sdk/ and verify/ are excluded - the first is a
# restored runtime, the second is generated output). Purpose: an installed
# copy of the package can be checked against the authoritative tree, one
# file at a time (Windows: certutil -hashfile <path> SHA256).
import argparse
import hashlib
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "MANIFEST.txt")
# Build/install/staging directories are products, not source inputs.  The
# names below cover both the legacy VM layout and CMake out-of-tree builds.
EXCLUDE_DIRS = {
    ".git", "sdk", "verify", "release", "web", "__pycache__", ".cache",
    "build", "builds", "cmake-build-debug", "cmake-build-release",
    "_build", "CMakeFiles", "runs", ".selftest_tmp", ".mock_tmp",
}
EXCLUDE_FILES = {"MANIFEST.txt"}

def collect(root=None):
    root = os.path.abspath(root or os.environ.get("ONETRI_SOURCE_ROOT") or ROOT)
    rows = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in EXCLUDE_DIRS]
        for fn in sorted(filenames):
            if fn in EXCLUDE_FILES:
                continue
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            data = open(full, "rb").read()
            rows.append((rel, hashlib.sha256(data).hexdigest(), len(data)))
    return sorted(rows)

def render(rows):
    """Return MANIFEST.txt text for (relative-path, sha256, size) rows."""
    rows = list(rows)
    out = [
        "# OneTri integrity manifest - SHA-256 of every shipped file.\n",
        "# Regenerate: python3 tools/manifest.py\n",
        "# Check one file on Windows: certutil -hashfile <path> SHA256\n",
        "# files: %d\n" % len(rows),
    ]
    for rel, digest, size in rows:
        out.append("%s  %9d  %s\n" % (digest, size, rel))
    return "".join(out)

def runtime_rows(root=None, runtime_root=None):
    # The zip ships the engine runtime restored into sdk/ (excluded from the
    # walk): the compiled engine host (PLAN ADDENDUM #8), the dev launcher
    # and the shared libraries. Hash them under their zip paths; the host is
    # mandatory - a missing one fails the manifest.
    root = os.path.abspath(root or os.environ.get("ONETRI_SOURCE_ROOT") or ROOT)
    explicit_runtime = runtime_root or os.environ.get("ONETRI_RUNTIME_ROOT")
    runtime_root = os.path.abspath(
        explicit_runtime or os.path.join(root, "sdk"))
    sys.path.insert(0, os.path.join(root, "tools"))
    import mklinux
    wanted = [
        ("onetri/bin/onetri", os.path.join(runtime_root, "bin", "onetri")),
        # The shipped bin/daslang is the sandboxed host alias, not the
        # unrestricted SDK launcher.
        ("onetri/bin/daslang", os.path.join(runtime_root, "bin", "onetri")),
    ] + [("onetri/lib/" + f, os.path.join(runtime_root, "lib", f))
         for f in mklinux.RUNLIBS]
    missing = [src for _zrel, src in wanted if not os.path.isfile(src)]
    if missing:
        if explicit_runtime:
            for src in missing:
                print("MISSING runtime file:", src)
            sys.exit(1)
        # Source-only checkout: sdk/ is restored on demand by mksdk.sh and
        # the CMake package generates its own complete manifest.
        print("runtime not restored; writing a source-only MANIFEST.txt",
              file=sys.stderr)
        return []
    rows = []
    for zrel, src in wanted:
        data = open(src, "rb").read()
        rows.append((zrel, hashlib.sha256(data).hexdigest(), len(data)))
    return rows

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", default=None, help="source tree (default: project)")
    ap.add_argument("--out", default=None, help="manifest path")
    ap.add_argument("--runtime-root", default=None,
                    help="runtime tree containing bin/ and lib/")
    args = ap.parse_args(argv)
    root = os.path.abspath(args.root or os.environ.get("ONETRI_SOURCE_ROOT") or ROOT)
    out = os.path.abspath(args.out or os.path.join(root, "MANIFEST.txt"))
    rows = collect(root) + runtime_rows(root, args.runtime_root)
    with open(out, "w", newline="\n") as f:
        f.write(render(rows))
    print("manifest written:", out, "(%d files)" % len(rows))

if __name__ == "__main__":
    main()
