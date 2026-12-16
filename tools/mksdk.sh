#!/bin/bash
# OneTri - daslang SDK restore for a new sandbox session.
#
# WHY: only /home/user persists between sessions, and the workspace has a
# ~128 MB snapshot budget. onetri/sdk keeps the small SDK parts (stub
# binary, module .das sources, daslib, skills) but NOT the ~50 MB of
# runtime .so libraries. This script downloads the official daslang bundle
# (11 s), extracts it to /var/tmp (disk, not the RAM-backed /tmp!) and
# installs the runtime closure into sdk/bin + sdk/lib.
#
# It also installs the system packages a newly installed Debian sandbox needs.
# Run once at session start before running the engine or verify.
set -e
# Path/toolchain parameters.  The defaults reproduce the original sandbox
# layout; a different machine can set ONETRI_SDK_DIR, ONETRI_SDK_WORK_DIR,
# ONETRI_DASLANG_SDK_DIR (or DASLANG_ROOT), ONETRI_NODE24_DIR, etc.
WS="${ONETRI_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}"
SDK="${ONETRI_SDK_DIR:-$WS/sdk}"
V="${ONETRI_DASLANG_VERSION:-${DASLANG_VERSION:-0.6.5}}"
WORK="${ONETRI_SDK_WORK_DIR:-${ONETRI_TEMP_DIR:-/var/tmp}/dsdk}"
PLATFORM="${ONETRI_DASLANG_PLATFORM:-linux-x86_64}"
BUNDLE="daslang-bundle-${PLATFORM}.zip"
URL="${ONETRI_DASLANG_BUNDLE_URL:-https://github.com/GaijinEntertainment/daScript/releases/download/v${V}/${BUNDLE}}"
Z="${ONETRI_DASLANG_BUNDLE_ZIP:-$WORK/$BUNDLE}"
B="${ONETRI_DASLANG_SDK_DIR:-${DASLANG_ROOT:-$WORK/daslang_bundle}}"
NODE24="${ONETRI_NODE24_DIR:-${ONETRI_TOOLS_DIR:-/var/tmp}/node-v24.10.0-linux-x64}"
SWAP_DIR="${ONETRI_SWAP_DIR:-/var/tmp}"

# 1. system packages (VM convenience only - the CMake build never calls this)
if [ "${ONETRI_INSTALL_SYSTEM_PACKAGES:-1}" = "1" ]; then
    if ! command -v xvfb-run > /dev/null 2>&1 || ! command -v unzip > /dev/null 2>&1 \
       || ! ldconfig -p 2>/dev/null | grep -q libOpenGL.so; then
        echo "[mksdk] installing system packages..."
        sudo apt-get update -qq > /dev/null 2>&1 || true
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
            unzip xvfb libgl1 libgl-dev libopengl0 libglu1-mesa > /dev/null
    fi
fi
# NOTE: libgl-dev is REQUIRED, not cosmetic - the dasbind GL binding in
# dasModuleOpenGL resolves the linker-name symlink "libGL.so" (which only
# -dev packages install). With just libgl1 you get "failed to bind
# glClearColor" at the first GL call.

# 1b. swap file - the wasm runtime (web verify) and any C++ build need
# more virtual memory than the 1.9 GB physical RAM provides. Idempotent.
if [ "${ONETRI_SETUP_SWAP:-1}" = "1" ] \
   && ! swapon --show=NAME 2>/dev/null | grep -q swapfile; then
    if [ -f "$SWAP_DIR/swapfile" ]; then
        sudo swapon "$SWAP_DIR/swapfile" 2>/dev/null || true
    else
        echo "[mksdk] creating a 4 GB swap file..."
        sudo fallocate -l 4G "$SWAP_DIR/swapfile"
        sudo chmod 600 "$SWAP_DIR/swapfile"
        sudo mkswap "$SWAP_DIR/swapfile" > /dev/null
        sudo swapon "$SWAP_DIR/swapfile"
    fi
fi

# 1c. node 24 - the wasm verification host (tools/webverify.js). Node 20
# cannot instantiate the runtime (no exnref). Idempotent, /var/tmp only.
if [ "${ONETRI_INSTALL_NODE:-1}" = "1" ] && [ ! -x "$NODE24/bin/node" ]; then
    echo "[mksdk] fetching node 24 (wasm verification host)..."
    mkdir -p "$(dirname "$NODE24")"
    curl -sL -o "$WORK/node24.tar.xz" \
        https://nodejs.org/dist/v24.10.0/node-v24.10.0-linux-x64.tar.xz
    tar xf "$WORK/node24.tar.xz" -C "$(dirname "$NODE24")"
fi

# 2. bundle download + extract (idempotent)
if [ ! -x "$B/bin/daslang" ]; then
    if [ -n "${ONETRI_DASLANG_SDK_DIR:-}${DASLANG_ROOT:-}" ]; then
        echo "[mksdk] no daslang executable under $B" >&2
        exit 1
    fi
    echo "[mksdk] downloading daslang bundle v${V}..."
    mkdir -p "$WORK"
    curl -sL -o "$Z" "$URL"
    rm -rf "$WORK/daslang_bundle"
    unzip -q "$Z" -d "$WORK"
fi
[ -x "$B/bin/daslang" ] || {
    # Official archives extract to a single top-level directory.
    for candidate in "$WORK"/*/bin/daslang; do
        [ -x "$candidate" ] || continue
        B="$(dirname "$(dirname "$candidate")")"
        break
    done
}
[ -x "$B/bin/daslang" ] || { echo "[mksdk] no daslang runtime at $B"; exit 1; }

# 3. install runtime closure into the workspace sdk
mkdir -p "$SDK/bin" "$SDK/lib"
cp "$B/bin/daslang" "$SDK/bin/"
for f in liblibDaScriptDyn.so liblibDaScriptDyn_runtime.so daslang.so libglfw.so.3.5; do
    cp "$B/lib/$f" "$SDK/lib/"
done
# cp keeps the target's old mode; the persisted stub may have lost +x
chmod 755 "$SDK/bin/daslang"

# 3a. script libraries and native modules.  A source-only checkout has no
# sdk/daslib at all, so restore the same curated closure the package uses
# from the official bundle.  This keeps sdk/bin/daslang runnable directly.
if [ "${ONETRI_RESTORE_CONTENT:-1}" = "1" ]; then
    if [ -d "$B/daslib" ]; then
        mkdir -p "$SDK/daslib"
        cp -r "$B/daslib/." "$SDK/daslib/"
    fi
    mkdir -p "$SDK/modules"
    for mod in dasAudio dasClipboard dasGlfw dasGlsl dasOpenGL dasStbImage dasHV dasLiveHost dasOPENAI; do
        if [ -d "$B/modules/$mod" ]; then
            cp -r "$B/modules/$mod" "$SDK/modules/"
        fi
    done
    # Older sessions restored dasImgui; remove it so the SDK tree matches
    # the ImGui-free runtime closure.  The optional OpenGL renderer
    # backend is ImGui-only too, so drop it and its descriptor entry.
    rm -rf "$SDK/modules/dasImgui"
    rm -f "$SDK/modules/dasOpenGL/opengl/opengl_imgui_driver.das"
    if [ -f "$SDK/modules/dasOpenGL/.das_module" ]; then
        sed -i '/opengl_imgui_driver/d' "$SDK/modules/dasOpenGL/.das_module"
    fi
fi

# 3b. JIT runtime (PLAN ADDENDUM #7: the executable runs scripts through
# its interpreter OR its built-in LLVM JIT; the JIT needs the bundle's
# dasLLVM module + a system LLVM 22 runtime library - the bundle binary
# is built against LLVM 22.1.5, LLVM-C is additive within the major).
# Idempotent + GRACEFUL: any failure here only disables -jit, the
# interpreter (the default engine) keeps working.
LLVM_ROOT="${ONETRI_LLVM_ROOT:-/usr/lib/llvm-22}"
if [ "${ONETRI_INSTALL_JIT:-1}" = "1" ] \
   && [ ! -f "$SDK/modules/dasLLVM/dasModuleLLVM.shared_module" ]; then
    if [ -d "$B/modules/dasLLVM" ]; then
        cp -r "$B/modules/dasLLVM" "$SDK/modules/dasLLVM"
    else
        echo "[mksdk] WARN: no dasLLVM in the bundle - JIT disabled"
    fi
fi
if [ "${ONETRI_INSTALL_JIT:-1}" = "1" ] \
   && ! ls "$LLVM_ROOT/lib/libLLVM-22.so" >/dev/null 2>&1 \
   && ! ls "$LLVM_ROOT/lib/libLLVM.so.1" >/dev/null 2>&1; then
    echo "[mksdk] installing LLVM 22 runtime (apt.llvm.org) for -jit..."
    curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key \
        | sudo gpg --dearmor --yes -o /etc/apt/trusted.gpg.d/llvm-snapshot.gpg 2>/dev/null \
        || curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key \
        | sudo tee /etc/apt/trusted.gpg.d/llvm-snapshot.asc > /dev/null
    echo "deb http://apt.llvm.org/trixie/ llvm-toolchain-trixie-22 main" \
        | sudo tee /etc/apt/sources.list.d/llvm22.list > /dev/null
    sudo apt-get update -qq > /dev/null 2>&1 || true
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq libllvm22 > /dev/null \
        || echo "[mksdk] WARN: libllvm22 failed to install - JIT disabled"
fi
rm -f "$SDK/lib/LLVM.dll.so"
if ls "$LLVM_ROOT/lib/libLLVM-22.so" >/dev/null 2>&1; then
    ln -s "$LLVM_ROOT/lib/libLLVM-22.so" "$SDK/lib/LLVM.dll.so"
    echo "[mksdk] JIT: llvm-22 runtime + dasLLVM module installed (-jit enabled)"
else
    echo "[mksdk] JIT: no libLLVM-22 on the system - scripts run on the interpreter"
fi

# 3c. the ENGINE HOST executable (PLAN ADDENDUM #8): the compiled engine
# that loads the plain-text scripts at runtime. Idempotent; the zip ships
# it as onetri/bin/onetri and run.sh/check.sh launch IT, not bin/daslang.
if [ "${ONETRI_BUILD_HOST:-1}" = "1" ]; then
    if command -v "${CXX:-c++}" > /dev/null 2>&1; then
        ONETRI_WORKSPACE="$WS" ONETRI_SDK_DIR="$SDK" \
        ONETRI_DASLANG_SDK_DIR="$B" ONETRI_DASLANG_LIBRARY_DIR="$SDK/lib" \
        ONETRI_HOST_OUTPUT="$SDK/bin/onetri" \
            bash "$(dirname "$0")/mkhost.sh" > /dev/null 2>&1 \
            && echo "[mksdk] engine host: $SDK/bin/onetri" \
            || echo "[mksdk] WARN: the engine host build failed - the interpreter launcher still works"
    else
        echo "[mksdk] WARN: no C++ compiler - the engine host is not built"
    fi
fi

# 4. verify
"$SDK/bin/daslang" -version
echo "[mksdk] sdk ready at $SDK"
