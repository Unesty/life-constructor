#!/usr/bin/env python3
# OneTri release packaging.
# 1. regenerate MANIFEST.txt (SHA-256 of every shipped file)
# 2. pack release/onetri-desktop.zip - top-level folder "onetri/",
#    MANIFEST.txt included; the runtime (sdk/) and the generated
#    verify/ folder are NOT shipped
# 3. unpack the zip again and hash-check every file against the
#    manifest; "RELEASE OK" only when all 37 files match
# The zip is the user-facing deliverable: on Windows unpack it, drop
# bin\daslang.exe in, run check.bat, then run.bat.
import hashlib, os, shutil, sys, tempfile, zipfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import manifest

ROOT = manifest.ROOT
RELDIR = os.environ.get("ONETRI_RELEASE_DIR", os.path.join(ROOT, "release"))
ZIP = os.path.join(RELDIR, "onetri-desktop.zip")
TOP = "onetri"
WEBZIP = os.path.join(RELDIR, "onetri-web.zip")
WEBTOP = "onetri-web"
TMPDIR = os.environ.get("ONETRI_TEMP_DIR")
if TMPDIR:
    os.makedirs(TMPDIR, exist_ok=True)

def build_zip(rows):
    os.makedirs(RELDIR, exist_ok=True)
    if os.path.exists(ZIP):
        os.remove(ZIP)
    with zipfile.ZipFile(ZIP, "w", zipfile.ZIP_DEFLATED) as z:
        for rel, _digest, _size in rows:
            z.write(os.path.join(ROOT, rel), TOP + "/" + rel)
        z.write(os.path.join(ROOT, "MANIFEST.txt"), TOP + "/MANIFEST.txt")

def verify_zip(rows):
    tmp = tempfile.mkdtemp(dir=TMPDIR)
    try:
        with zipfile.ZipFile(ZIP) as z:
            bad = z.testzip()
            if bad is not None:
                print("CORRUPT ENTRY in zip:", bad)
                return False
            z.extractall(tmp)
        base = os.path.join(tmp, TOP)
        problems = 0
        for rel, digest, size in rows:
            full = os.path.join(base, rel)
            if not os.path.exists(full):
                print("MISSING in zip:", rel)
                problems += 1
                continue
            data = open(full, "rb").read()
            if hashlib.sha256(data).hexdigest() != digest or len(data) != size:
                print("HASH MISMATCH in zip:", rel)
                problems += 1
        if not os.path.exists(os.path.join(base, "MANIFEST.txt")):
            print("MISSING in zip: MANIFEST.txt")
            problems += 1
        return problems == 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

def build_webzip():
    web = os.path.join(ROOT, "web")
    names = []
    for dirpath, dirnames, filenames in os.walk(web):
        dirnames[:] = [d for d in dirnames if d not in (".cache",)]
        for fn in filenames:
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, web).replace(os.sep, "/")
            names.append((rel, full))
    names.sort()
    if os.path.exists(WEBZIP):
        os.remove(WEBZIP)
    with zipfile.ZipFile(WEBZIP, "w", zipfile.ZIP_DEFLATED) as z:
        for rel, full in names:
            z.write(full, WEBTOP + "/" + rel)
    return names

def verify_webzip(names):
    tmp = tempfile.mkdtemp(dir=TMPDIR)
    try:
        with zipfile.ZipFile(WEBZIP) as z:
            if z.testzip() is not None:
                print("CORRUPT ENTRY in the web zip")
                return False
            z.extractall(tmp)
        for rel, full in names:
            got = os.path.join(tmp, WEBTOP, rel)
            if not os.path.exists(got):
                print("MISSING in web zip:", rel)
                return False
            if open(full, "rb").read() != open(got, "rb").read():
                print("MISMATCH in web zip:", rel)
                return False
        return True
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

def main():
    rows = manifest.collect()
    manifest.main()
    build_zip(rows)
    ok = verify_zip(rows)
    n = len(rows) + 1  # + MANIFEST.txt
    print("release zip:", ZIP, "(%d files, %d bytes)" % (n, os.path.getsize(ZIP)))
    wnames = build_webzip()
    wok = verify_webzip(wnames)
    print("web zip:", WEBZIP, "(%d files, %d bytes)" % (len(wnames), os.path.getsize(WEBZIP)))
    ok = ok and wok
    print("RELEASE OK" if ok else "RELEASE FAILED")
    sys.exit(0 if ok else 1)

if __name__ == "__main__":
    main()
