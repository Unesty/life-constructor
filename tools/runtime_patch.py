#!/usr/bin/env python3
# OneTri web runtime patch: run the threaded daslang wasm build without
# SharedArrayBuffer.
#
# The pinned daslang.io runtime is a -pthread build. Its JavaScript allocates
# shared WebAssembly memory and its wasm module declares a shared memory
# import, so a plain (non cross-origin-isolated) page cannot instantiate it.
# The game itself needs no worker: it can run cooperatively on the main
# thread, suspended once per frame at glfwSwapBuffers through JS Promise
# Integration (JSPI). This module makes the minimal, deterministic changes
# to both halves of the runtime:
#
#   wasm: clear the shared flag on the memory import;
#   js:   allocate non-shared memory, disable the pthread pool and the
#         mailbox wait that is illegal on non-shared memory, and expose the
#         JSPI entry/return hooks the single-file shell already proved.
#
# Everything is anchor-checked. A runtime update that changes any anchor
# fails the build instead of silently shipping a still-shared runtime.
# The patch is idempotent so tools/mksingle.py can consume an already
# patched web/runtime tree.
import re

MARKER = "/* OneTri no-SharedArrayBuffer runtime patch */"


def _replace_once(text, old, new, what):
    n = text.count(old)
    if n != 1:
        raise SystemExit("runtime patch: %s anchor count %d (expected 1)" % (what, n))
    return text.replace(old, new)


def _uleb(data, pos):
    value = 0
    shift = 0
    while True:
        if pos >= len(data):
            raise SystemExit("runtime patch: truncated wasm LEB128")
        b = data[pos]
        pos += 1
        value |= (b & 0x7f) << shift
        if not (b & 0x80):
            return value, pos
        shift += 7
        if shift > 35:
            raise SystemExit("runtime patch: oversized wasm LEB128")


def _unshare_memory_type(data, pos, end, what):
    """Clear the shared bit of one wasm memory type at pos; return (pos, found)."""
    flags, pos = _uleb(data, pos)
    if flags & 0x02:
        # The flags byte is the LEB128 we just read. It must fit one byte
        # for the in-place clear; wasm memory flags are tiny by definition.
        flags_pos = pos - 1
        if flags > 0x7f or data[flags_pos] != flags:
            raise SystemExit("runtime patch: unsupported multi-byte memory flags")
        data[flags_pos] = flags & ~0x02
        found = 1
    else:
        found = 0
    # limits: minimum and optional maximum
    _, pos = _uleb(data, pos)
    if flags & 0x01:
        _, pos = _uleb(data, pos)
    if pos > end:
        raise SystemExit("runtime patch: truncated memory type in " + what)
    return pos, found


def patch_wasm_unshared(raw, require_shared=True):
    """Return the wasm module with every shared memory made non-shared.

    require_shared=False makes an already-patched module a no-op; the
    build passes True so an unexpected runtime identity cannot slip by.
    """
    data = bytearray(raw)
    if bytes(data[:8]) != b"\x00asm\x01\x00\x00\x00":
        raise SystemExit("runtime patch: not a wasm32 module")
    pos = 8
    found = 0
    while pos < len(data):
        section_id = data[pos]
        pos += 1
        size, pos = _uleb(data, pos)
        end = pos + size
        if end > len(data):
            raise SystemExit("runtime patch: truncated wasm section")
        if section_id == 2:  # imports
            count, p = _uleb(data, pos)
            for _ in range(count):
                n, p = _uleb(data, p)
                p += n
                n, p = _uleb(data, p)
                p += n
                if p >= end:
                    raise SystemExit("runtime patch: truncated import entry")
                kind = data[p]
                p += 1
                if kind == 0:
                    _, p = _uleb(data, p)
                elif kind == 1:
                    p += 1
                    flags, p = _uleb(data, p)
                    _, p = _uleb(data, p)
                    if flags & 1:
                        _, p = _uleb(data, p)
                elif kind == 2:
                    p, n = _unshare_memory_type(data, p, end, "import")
                    found += n
                elif kind == 3:
                    p += 2
                elif kind == 4:
                    p += 1
                    flags, p = _uleb(data, p)
                    _, p = _uleb(data, p)
                    if flags & 1:
                        _, p = _uleb(data, p)
                else:
                    raise SystemExit("runtime patch: unknown import kind %d" % kind)
            if p != end:
                raise SystemExit("runtime patch: import section size mismatch")
        elif section_id == 5:  # locally defined memories
            count, p = _uleb(data, pos)
            for _ in range(count):
                p, n = _unshare_memory_type(data, p, end, "memory section")
                found += n
        pos = end
    if not found and require_shared:
        raise SystemExit("runtime patch: no shared wasm memory found")
    return bytes(data)


def patch_glue(glue):
    """Return (patched_glue, info) with JSPI and no-SharedArrayBuffer hooks.

    info carries the runtime-specific minified import/export names the shell
    needs for JSPI: the glfwSwapBuffers import and the wasm entry export.
    """
    if MARKER in glue:
        m_swap = re.search(r'globalThis\.__onetriSwapImport="([^"]+)"', glue)
        m_main = re.search(r'globalThis\.__onetriMainExport="([^"]+)"', glue)
        if not m_main or not m_swap:
            raise SystemExit("runtime patch: patched runtime lost its JSPI markers")
        return glue, {"main": m_main.group(1), "swap": m_swap.group(1)}
    m_main = re.search(r'_main=Module\["_main"\]=wasmExports\["([^"]+)"\]', glue)
    m_swap = re.search(r'([A-Za-z0-9_$]+):_glfwSwapBuffers', glue)
    if not m_main or not m_swap:
        raise SystemExit("runtime patch: could not identify the runtime JSPI symbols")
    main_exp, swap_imp = m_main.group(1), m_swap.group(1)
    info = {"main": main_exp, "swap": swap_imp}

    glue = _replace_once(
        glue,
        "wasmMemory=new WebAssembly.Memory({initial:INITIAL_MEMORY/65536,maximum:32768,shared:true})",
        "wasmMemory=new WebAssembly.Memory({initial:INITIAL_MEMORY/65536,maximum:32768,shared:false})",
        "non-shared wasm memory")
    glue = _replace_once(
        glue,
        "initMainThread(){var pthreadPoolSize=16;",
        "initMainThread(){var pthreadPoolSize=0;",
        "pthread pool")
    glue = _replace_once(
        glue,
        "var ___pthread_create_js=(pthread_ptr,attr,startRoutine,arg)=>{",
        "var ___pthread_create_js=(pthread_ptr,attr,startRoutine,arg)=>{return 6;",
        "pthread_create")
    glue = _replace_once(
        glue,
        "var _emscripten_has_threading_support=()=>!!globalThis.SharedArrayBuffer;",
        "var _emscripten_has_threading_support=()=>false;",
        "threading support probe")
    # A socket helper does `data instanceof SharedArrayBuffer`. With the
    # constructor absent on a plain page that expression would throw if the
    # path ever ran; data is already a private sliced ArrayBuffer here.
    glue = glue.replace("data instanceof SharedArrayBuffer", "false")
    glue = _replace_once(
        glue,
        "var __emscripten_thread_mailbox_await=pthread_ptr=>{"
        "if(!waitAsyncPolyfilled){var wait=Atomics.waitAsync((growMemViews(),HEAP32),"
        "pthread_ptr>>2,pthread_ptr);wait.value.then(checkMailbox);"
        "var waitingAsync=pthread_ptr+120;"
        "Atomics.store((growMemViews(),HEAP32),waitingAsync>>2,1)}}",
        "var __emscripten_thread_mailbox_await=pthread_ptr=>{}",
        "main-thread mailbox wait")
    # Audio teardown can race a context that the page already closed; these
    # guards come from the working single-file shell.
    glue = glue.replace(
        "_emscripten_destroy_web_audio_node=objectHandle=>{emAudio[objectHandle].disconnect();delete emAudio[objectHandle]}",
        "_emscripten_destroy_web_audio_node=objectHandle=>{var n=emAudio[objectHandle];if(n&&n.disconnect)n.disconnect();delete emAudio[objectHandle]}")
    glue = glue.replace(
        "_emscripten_destroy_audio_context=contextHandle=>{emAudio[contextHandle].suspend();delete emAudio[contextHandle]}",
        "_emscripten_destroy_audio_context=contextHandle=>{var c=emAudio[contextHandle];if(c&&c.suspend)c.suspend();delete emAudio[contextHandle]}")
    assign_old = '_main=Module["_main"]=wasmExports["%s"];' % main_exp
    assign_new = ('_main=Module["_main"]=(typeof WebAssembly.promising=="function"?'
                  'WebAssembly.promising(wasmExports["%s"]):wasmExports["%s"]);'
                  % (main_exp, main_exp))
    glue = _replace_once(glue, assign_old, assign_new, "JSPI main export")
    call_old = ("try{var ret=entryFunction(argc,argv);exitJS(ret,true);"
                "return ret}catch(e){return handleException(e)}")
    call_new = ("try{var ret=entryFunction(argc,argv);"
                "if(ret&&typeof ret.then==\"function\"){return ret}"
                "exitJS(ret,true);return ret}catch(e){return handleException(e)}")
    glue = _replace_once(glue, call_old, call_new, "JSPI callMain")
    glue = MARKER + (
        '\nglobalThis.__onetriSwapImport="%s";'
        'globalThis.__onetriMainExport="%s";\n' % (swap_imp, main_exp)) + glue
    return glue, info


def patch_files(js_path, wasm_gz_path):
    """Patch a web/runtime pair in place; return the JSPI symbol info."""
    import gzip
    with open(js_path, encoding="utf-8") as f:
        original = f.read()
    already_patched = MARKER in original
    glue, info = patch_glue(original)
    with open(js_path, "w", encoding="utf-8", newline="\n") as f:
        f.write(glue)
    with gzip.open(wasm_gz_path, "rb") as f:
        raw = f.read()
    patched = patch_wasm_unshared(raw, require_shared=not already_patched)
    with open(wasm_gz_path, "wb") as f:
        f.write(gzip.compress(patched, compresslevel=9, mtime=0))
    return info