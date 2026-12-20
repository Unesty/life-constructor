#!/usr/bin/env python3
"""Structural checks for the OneTri Android APK.

Verifies that the package contains the native arm64 library and the
user-editable daScript tree, and that no broad storage permission is
requested just to edit those files.
"""
import os
import stat
import struct
import sys
import zipfile

path = sys.argv[1] if len(sys.argv) > 1 else "release/onetri-android.apk"
abi = sys.argv[2] if len(sys.argv) > 2 else "arm64-v8a"
elf_machine = {"arm64-v8a": 183, "x86_64": 62}
assert abi in elf_machine, "unsupported ABI: %s" % abi
assert os.path.isfile(path), "missing APK: %s" % path

with zipfile.ZipFile(path) as z:
    names = set(z.namelist())
    required = [
        "AndroidManifest.xml",
        "lib/%s/libonetri.so" % abi,
        "assets/onetri.das_project",
        "assets/EDIT_DASCRIPT.txt",
        "assets/dirlist.txt",
        "assets/engine/app.das",
        "assets/game/main.das",
        "assets/game/game_shared.das",
        "assets/maze/app.das",
        "assets/maze/maze_sim.das",
        "assets/maze/maze_render.das",
    ]
    missing = [n for n in required if n not in names]
    assert not missing, "missing APK entries: %s" % missing

    das = [n for n in names if n.startswith("assets/") and n.endswith(".das")]
    assert len(das) >= 20, "only %d daScript assets in APK" % len(das)

    # Every entry the Android extractor will request must exist. Otherwise
    # launch logs "asset missing" and a broken tree is silently unpacked.
    listed = z.read("assets/dirlist.txt").decode("utf-8").splitlines()
    not_in_apk = [p for p in listed if "assets/" + p not in names]
    assert not not_in_apk, "dirlist entries absent from APK: %s" % not_in_apk[:8]
    assert not [p for p in listed if p.startswith(".cache/")], \
        "host module cache leaked into APK"
    assert not [p for p in listed if p.endswith(".manifest")], \
        "desktop module manifest leaked into APK"

    # The APK must not ask for broad/root-style storage access: the host
    # extracts into app-specific external storage instead.
    manifest = z.read("AndroidManifest.xml")
    forbidden = [
        b"android.permission.WRITE_EXTERNAL_STORAGE",
        b"android.permission.READ_EXTERNAL_STORAGE",
        b"android.permission.MANAGE_EXTERNAL_STORAGE",
    ]
    found = [p.decode() for p in forbidden if p in manifest]
    assert not found, "unexpected storage permissions: %s" % found

    lib = z.read("lib/%s/libonetri.so" % abi)
    assert lib[:4] == b"\x7fELF", "libonetri.so is not ELF"
    assert lib[4] == 2, "libonetri.so is not 64-bit"
    e_machine = struct.unpack_from("<H", lib, 18)[0]
    assert e_machine == elf_machine[abi], \
        "libonetri.so has ELF machine %d, expected %s (%d)" % (e_machine, abi, elf_machine[abi])

    # Zip entries must be ordinary readable files; nothing here relies on
    # device-side root or on changing APK ownership.
    for n in das:
        mode = (z.getinfo(n).external_attr >> 16) & 0o777
        if mode:
            assert mode & stat.S_IRUSR, "%s is not owner-readable" % n

print("ANDROID APK OK: %d editable daScript files, %s native library, no storage permission"
      % (len(das), abi))
