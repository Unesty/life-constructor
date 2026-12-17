#!/usr/bin/env python3
"""Protected-tree integrity check (trusted computing base).

Why: edits to the engine, the sandbox host, the build/test definitions and
the CI config must never happen silently.  This check compares the protected
files against tools/protected.sha256 and fails on:

  * a changed protected file that is not in the manifest's new state,
  * a missing manifest entry (file deleted),
  * a new file in a protected tree (not listed),
  * a required CTest test that is not registered (tests were removed or
    disabled), when --build-dir is given.

Changing a protected file on purpose is done like this, and it is visible in
review because tools/protected.sha256 changes in the same diff:

    python3 tools/integrity_check.py --update

Limits: anyone with write access can run --update.  The check is only
enforceable together with a protected branch, required CI status checks and
CODEOWNERS review (see .github/).  Those cannot be configured from the repo.

Usage:
    python3 tools/integrity_check.py [--root DIR] [--build-dir DIR] [--update]
Exit status: 0 = clean, 1 = violation, 2 = usage / environment error.
"""
import argparse
import hashlib
import os
import subprocess
import sys

MANIFEST_REL = "tools/protected.sha256"

# Directories whose every file is protected.
PROTECTED_DIRS = [
    "engine",            # renderer, app shell, sandbox API
    "game",              # trusted game logic
    "maze",              # trusted maze
    "tools/host",        # sandbox host (C++)
    "cmake",             # test/package definitions
    ".github",           # CI workflow and CODEOWNERS
]
# Individual files that are protected.
PROTECTED_FILES = [
    "CMakeLists.txt",
    "CMakePresets.json",
    "tools/gl_draw_guard.py",
    "tools/integrity_check.py",
    "tools/manifest.py",
    "tools/arch_check.sh",
    "chat/tools.das",         # chat sandbox tool boundary
    "chat/self_program.das",  # move-program protocol
    "chat/agent.das",
]
# Tests that must stay registered.  Removing or disabling one fails the check.
REQUIRED_TESTS = [
    "engine_selftest",
    "maze_selftest",
    "engine_golden",
    "engine_menu",
    "maze_golden",
    "chat_selftest",
    "sandbox_isolation",
    "gl_draw_guard",
    "integrity",
]
SKIP_DIR_NAMES = {"__pycache__"}


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 16), b""):
            h.update(chunk)
    return h.hexdigest()


def collect_protected(root):
    """Return {relative_path: sha256} for every protected file on disk."""
    found = {}
    for d in PROTECTED_DIRS:
        base = os.path.join(root, d)
        if not os.path.isdir(base):
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = [x for x in dirnames if x not in SKIP_DIR_NAMES]
            for name in filenames:
                full = os.path.join(dirpath, name)
                rel = os.path.relpath(full, root).replace(os.sep, "/")
                found[rel] = sha256_file(full)
    for rel in PROTECTED_FILES:
        full = os.path.join(root, rel)
        if os.path.isfile(full):
            found[rel] = sha256_file(full)
    return found


def read_manifest(path):
    entries = {}
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            digest, _, rel = line.partition("  ")
            if len(digest) != 64 or not rel:
                raise ValueError("malformed manifest line: " + line)
            entries[rel] = digest
    return entries


def write_manifest(path, entries):
    lines = [
        "# OneTri protected-tree manifest (SHA-256 of trusted files).",
        "# Regenerate with: python3 tools/integrity_check.py --update",
        "# A changed file here must be reviewed; this file changes in the same diff.",
    ]
    for rel in sorted(entries):
        lines.append("%s  %s" % (entries[rel], rel))
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")


def registered_tests(ctest_cmd, build_dir):
    """Names of tests that CTest registers in build_dir (ctest -N)."""
    out = subprocess.run(ctest_cmd + ["-N"], cwd=build_dir,
                         capture_output=True, text=True, timeout=120)
    if out.returncode != 0:
        raise RuntimeError("ctest -N failed: " + out.stderr.strip())
    names = set()
    for line in out.stdout.splitlines():
        # lines look like: "  Test  #3: engine_golden"
        if "Test" in line and "#" in line and ":" in line:
            names.add(line.split(":", 1)[1].strip())
    return names


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    ap.add_argument("--root", default=None,
                    help="repository root (default: parent of tools/)")
    ap.add_argument("--build-dir", default=None,
                    help="CMake build directory; enables the required-test check")
    ap.add_argument("--ctest", default="ctest",
                    help="ctest executable (CMake passes its own)")
    ap.add_argument("--update", action="store_true",
                    help="rewrite tools/protected.sha256 from the current tree")
    args = ap.parse_args()

    root = os.path.abspath(args.root or os.path.join(os.path.dirname(__file__), ".."))
    manifest_path = os.path.join(root, MANIFEST_REL)
    current = collect_protected(root)

    if args.update:
        write_manifest(manifest_path, current)
        print("INTEGRITY: wrote %s (%d files)" % (MANIFEST_REL, len(current)))
        return 0

    if not os.path.isfile(manifest_path):
        print("INTEGRITY FAILED: %s is missing; run --update and review the diff"
              % MANIFEST_REL)
        return 1
    try:
        expected = read_manifest(manifest_path)
    except (OSError, ValueError) as e:
        print("INTEGRITY FAILED: cannot read manifest: %s" % e)
        return 2

    problems = []
    for rel in sorted(set(expected) | set(current)):
        if rel not in current:
            problems.append("removed protected file: %s" % rel)
        elif rel not in expected:
            problems.append("new file in protected tree (not in manifest): %s" % rel)
        elif current[rel] != expected[rel]:
            problems.append("changed protected file: %s" % rel)

    if args.build_dir:
        try:
            names = registered_tests([args.ctest], os.path.abspath(args.build_dir))
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as e:
            print("INTEGRITY FAILED: %s" % e)
            return 2
        for t in REQUIRED_TESTS:
            if t not in names:
                problems.append("required test not registered: %s" % t)

    if problems:
        print("INTEGRITY FAILED: protected trusted files differ from %s" % MANIFEST_REL)
        for p in problems:
            print("  - " + p)
        print("If the change is intended, run: python3 tools/integrity_check.py --update")
        return 1
    print("INTEGRITY OK: %d protected files match %s%s" % (
        len(current), MANIFEST_REL,
        ", %d required tests registered" % len(REQUIRED_TESTS) if args.build_dir else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
