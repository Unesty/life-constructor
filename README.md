# OneTri — the triangle game on daslang

A re-implementation of the 2022 dasbox game "Triangle — 1 polygon" on
modern daslang (formerly daScript). All engine and game code is daslang;
no custom C++ anywhere.

Desktop and web run the same sources; the web shell is JavaScript only
(see "Web" below).

## The rule

The game renders **exactly one triangle per frame** — nothing else, no
textures, vertex colors only:

- **opening / gameover / win**: the opening's TRIANGLE mark and the
  completion text are traced pixel by pixel (each pixel of the built-in
  3×5 font becomes a pixel quad); during the cinematic the single
  triangle itself is animated through the 2022 juggling/moving/dancing beats
- **catch**: the triangle itself slides along an invisible circle (its
  center is far off-screen) from one screen corner to another
- **theater**: the triangle displays one polygon of the loaded 3D model
  per frame, in sequence, rotating
- **shmup**: the triangle time-shares between the ship, the enemies and
  the bullets (one of them per frame); the full simulation runs
  logically every frame

The verification counts submitted polygons and asserts
`triangles == frames` (the POLYCHECK line).

## Modes

| state | behavior |
|---|---|
| opening | tri.das opening: red triangle on screen from frame one for 3 seconds, then juggling → moving → talking/dancing → click the triangle to purr → thank-you → lets-play; restored 2022 audio clips; final click → menu |
| menu | one choice at a time with a mode-specific hint: **CATCH** = click the triangle; **SHOOTER** = move the mouse to aim, auto-fire; **FOREST MAZE** = WASD to move, mouse to look. Up/Down or the top/bottom click zones change mode; click the centre or press Enter to start. The selected mode also gets a distinct animated triangle and spoken cue where available. |
| catch | click the triangle mid-flight; 5 lives (the color encodes them); win at 15 catches |
| win   | click → theater |
| theater | click cycles cube / pyramid / crystal / starship |
| shmup | endless survival: the ship follows the mouse and autofires; 3 lives; 100 points per kill |
| maze | the embedded forest maze (the same code as the standalone `maze/app.das`); mouse look, **LMB forward / RMB back**, WASD/arrows, ESC → menu; 2 m visibility with grey fog |
| gameover | click → menu |

In any game ESC returns to the menu; ESC in the menu quits.

Voice: 7 male TTS lines, one channel — a new line interrupts the
current one, which resumes (last-in-first-out) when the new one ends.
The tri.das opening also restores its five original 2022 MP3 cues
(sussy, dance, thank, purr and lets-play). It starts with the red triangle
itself; no title text or emoji glyph is shown before the opening animation.

## Running (desktop)

Windows package layout (mirror of the old dasbox pack):

```
bin\onetri.exe       compiled engine host
bin\daslang.exe      sandboxed compatibility alias (a copy of onetri.exe)
engine\  game\       daslang sources
models\  sounds\     data (copied unchanged from the 2022 pack)
run.bat              launcher
```

`run.bat` starts the game; optional flags: `-backend gl|null`,
`-max-frames N`, `-shot PATH -shot-frame F`, `-click-frame F1,F2,...`,
`-mouse-x X -mouse-y Y`, `-selftest`. ESC quits.

Linux (development sandbox):

```sh
tools/mksdk.sh                       # restore the daslang runtime
sdk/bin/daslang engine/app.das       # play (needs a display)
sdk/bin/daslang maze/app.das         # the maze standalone (also in the menu)
sdk/bin/daslang chat/app.das         # AI chat (needs Ollama; see below)
```

## Portable CMake build and package

The normal build does not require the original VM's `/var/tmp`, Xvfb,
llvmpipe, Node, browser, apt packages or absolute checkout paths.  It needs
CMake 3.21+, a C++17 compiler for the small engine host, and either network
access (the official daslang 0.6.5 SDK is downloaded into the build tree) or
an already extracted SDK passed with `ONETRI_DASLANG_SDK_DIR`.

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
ctest --test-dir build --output-on-failure

# equivalent named preset (binary dir: build/portable)
cmake --preset portable
cmake --build --preset portable
ctest --preset portable

# relocatable zip in build/packages/ (top-level directory: onetri/)
cmake --build build --target onetri_verify_package

# or a plain install tree (default prefix is build/install)
cmake --install build --prefix /path/to/onetri-install
```

The build stages a complete runnable tree in
`build/stage/onetri/`; `run.sh` starts the game and `check.sh` runs the same
selftests and null-backend goldens as CTest.  The zip is unpacked into a
fresh temporary directory by `onetri_verify_package`, its MANIFEST hashes are
checked, and its `check.sh` is executed there, so the package cannot silently
depend on the build directory.

Useful cache variables (all paths may point outside the checkout):

| Variable | Meaning |
|---|---|
| `ONETRI_DASLANG_SDK_DIR` | Extracted official SDK/bundle: `bin/`, `lib/`, `include/`, `daslib/`, `modules/` |
| `ONETRI_DASLANG_CONTENT_DIR` | Curated `daslib/modules/skills` tree to ship (default: `<source>/sdk` when present) |
| `ONETRI_DOWNLOAD_DASLANG` | Download the official SDK when no SDK dir is given (`ON` by default) |
| `ONETRI_DASLANG_BUNDLE_URL` / `ONETRI_DASLANG_BUNDLE_SHA256` | Override the SDK archive and its digest |
| `ONETRI_STAGE_DIR`, `ONETRI_TEMP_DIR`, `ONETRI_DOWNLOAD_DIR` | Staging, scratch and download locations (all under the build tree by default) |
| `CMAKE_INSTALL_PREFIX` | Install destination (defaults to `build/install`) |
| `CMAKE_TOOLCHAIN_FILE`, `CMAKE_CXX_COMPILER` | Standard CMake toolchain selection |
| `ONETRI_BUILD_HOST=OFF` | Stage the interpreter runtime without the sandbox host (development only; never for model scripts) |
| `ONETRI_ENABLE_VM_TESTS=ON` | Additionally register the VM-only regression stand |

Examples:

```sh
# offline build against an existing SDK and a custom toolchain
cmake -S . -B /tmp/onetri-build \
  -DONETRI_DASLANG_SDK_DIR=/opt/daslang-bundle \
  -DONETRI_DOWNLOAD_DASLANG=OFF \
  -DCMAKE_TOOLCHAIN_FILE=/opt/toolchains/linux-x86_64.cmake

# VM-only checks remain available, but are not part of the portable build
cmake -S . -B build-vm -DONETRI_ENABLE_VM_TESTS=ON
cmake --build build-vm --target vm_verify
```

Run a staged or installed copy:

```sh
./run.sh                              # tri.das opening, then menu/game
./run.sh -menu                        # skip the opening; open the main menu
./run.sh -script maze/app.das         # standalone maze (compiled host)
./run.sh --chat                       # AI chat (same as ./chat.sh)
./chat.sh -- --models                 # list exact model tags on the server
./check.sh                            # portable regression, no display needed
```

`bin/onetri` can also be invoked directly from any working directory: the
entry script and runtime data are resolved from the package root.  The
runtime is fully ImGui-free: game, maze and the chat front-end all draw
through their own GLFW/OpenGL code, and the staged module set contains no
ImGui module.  `bin/onetri --help` (or `-h`) prints the host option summary
and exits before resolving or running a script; the sandboxed
`bin/daslang --help` alias provides the same help.  Arguments intended for
the script itself go after `--`. To skip the 2022-style opening and open
the game menu directly, run `./run.sh -menu` (equivalent to
`./bin/onetri -- -menu`). `-menu-select 1` opens with SHOOTER selected;
values 0, 1 and 2 select CATCH, SHOOTER and FOREST MAZE.

### Model-script sandbox

The chat's `run`/`move` tools never invoke the stock `daslang` launcher.
They invoke the compiled `bin/onetri` host with an explicit profile:

| Profile | Used by | Boundary |
| --- | --- | --- |
| `SandboxRun` | `scripts/*.das`, `run`, reminder | Pure allowlisted modules only; no filesystem, network, process, GLFW, OpenGL, audio, LLVM or unsafe code. |
| `SandboxMove` | `move(code)` | Same strict runtime, with helper imports disabled; the model supplies animation code, not files/modules. |
| `SandboxEngine` | `games/*.das` | `engine/api.das` is redirected to the headless one-triangle API; exactly one triangle per frame, no GL backend, no extra windows. |
| `TrustedChat` | immutable configured test only | Protected test suite; the model cannot write its sources. |
| `TrustedEngine` | `engine/app.das`, `maze/app.das` | The normal game/maze entry points only. |

Trusted is a property of an exact protected entry point, not a command-line
capability.  `-trusted-engine` or `-trusted-chat` on `scripts/`, `games/`, a
temporary file, or any other path is ignored and the host re-derives the
least-privilege sandbox profile.  This applies to the assistant/developer
exactly as it applies to the chat model.

In a host build the staged/package `bin/daslang` is a byte-for-byte copy of
`bin/onetri`, not the unrestricted stock SDK launcher.  It accepts the
traditional `daslang script.das [args]` spelling, so the assistant cannot
side-step the policy by using the familiar launcher.  The stock SDK launcher
is not shipped in host packages.  `ONETRI_BUILD_HOST=OFF` remains an
interpreter-only development mode and provides no sandbox; it must not be
used to run model-written programs.

`write` is an allowlist too: only `scripts/`, `games/` and the configured
context JSON are writable.  The default reminder lives at
`scripts/reminder.das`, so it remains model-editable inside the sandbox; a
legacy `chat/reminder.das` configuration is read-only.  `chat/`, `engine/`,
`game/`, `maze/`, `tools/`, CMake files and the rest of the project are
read-only.  A model helper module is resolved only inside `scripts/` or
`games/` and remains in the same sandbox.  Existing path components are also
checked for symlinks: a link below `scripts/` cannot redirect a write into a
protected source tree, and `read`/`search`/`open`/`run` refuse links that
would leave the workspace (search also skips links during recursive walks).

The boundary is enforced in `tools/host/onetri_host.cpp` and `chat/tools.das`,
not by the prompt: dynamic modules are allowlisted before their descriptors
run, every `require` is checked after path resolution, textual `include` is
restricted to the same model-owned files, annotations/options/unsafe are
restricted, and heap/stack are bounded.  The portable CTest suite includes
adversarial probes (`cmake/SandboxCheck.cmake`) for system imports, builtin
file APIs, private renderer access, non-triangle draw calls, extra windows,
missing/extra triangles, helper/include escapes, assistant trusted-flag and
`bin/daslang` entry points, and symlink read/write/run escapes.  Package verification repeats
those probes against the relocated ZIP, checks that `bin/daslang` is the
sandboxed host alias, and rejects non-allowlisted modules, ImGui files,
caches and test artefacts.

The checkout is source-only: `sdk/` is not stored in the workspace.  CMake
uses the downloaded SDK bundle for both runtime and script libraries, while
the legacy helpers below recreate `sdk/bin`, `sdk/lib`, `sdk/daslib` and the
curated module closure on demand.

The older VM helpers remain available and are also parameterizable:
`tools/mksdk.sh` accepts `ONETRI_SDK_DIR`, `ONETRI_SDK_WORK_DIR`,
`ONETRI_DASLANG_SDK_DIR`, `ONETRI_NODE24_DIR`, `ONETRI_SWAP_DIR` and
`ONETRI_INSTALL_{SYSTEM_PACKAGES,NODE,JIT}`; `tools/mkhost.sh` accepts
`ONETRI_DASLANG_INCLUDE_DIR`, `ONETRI_DASLANG_LIBRARY_DIR` and
`ONETRI_HOST_OUTPUT`; `tools/mklinux.py` accepts
`--source-root/--sdk-dir/--bundle-dir/--runtime-root/--output/--temp-dir`.
They are convenience wrappers for the original regression stand, not
requirements of the CMake build.

## AI chat (Ollama)

The chat is a separate full-screen application; it deliberately uses four
filled triangles for the mouth and does not change the game's
one-triangle-per-frame rule.  The user types a message, a worker thread
calls the configured OpenAI-compatible API, and the answer is revealed while
the mouth follows a text-driven viseme (lip-sync).  The mouth shape is loaded
from the supplied red four-triangle model `chat/lips.obj`, scaled with its
aspect ratio preserved; `chat/mouth.das` alternates triangle winding and
separates the upper/lower lips for the lip-sync aperture.

Configuration is plain JSON in `chat/config.json`:

```json
{
  "provider": "ollama",
  "base_url": "http://127.0.0.1:11434/v1",
  "api_key": "",
  "model": "nemotron-3.5-bolt:e2b",
  "temperature": 0.4,
  "max_tokens": 1536,
  "reasoning_effort": "none",
  "timeout_seconds": 300,
  "request_retries": 1,
  "run_timeout_seconds": 300,
  "max_tool_rounds": 16,
  "max_context_messages": 80,
  "max_context_chars": 24000,
  "max_tool_output_bytes": 32768,
  "max_read_file_bytes": 1048576,
  "max_run_output_bytes": 262144,
  "max_write_bytes": 262144,
  "context_path": "chat/context.json",
  "reminder_path": "scripts/reminder.das",
  "runs_dir": "chat/runs"
}
```

`model` must be an **exact tag reported by the server**.  The marketing name
"Nemotron 3.5 Bolt e2b" is the intended local model, but the tag in a
particular Ollama installation must be checked, not guessed:

```sh
ollama list                       # authoritative local tags
./chat.sh -- --models             # queries /api/tags (Ollama) or /models
# exits 0 only when the configured model tag is present
./chat.sh -- --config /path/to/other.json --models
```

### Local Ollama setup (verified)

On this Linux VM Ollama **0.40.21** is installed system-wide and its service is
active on `127.0.0.1:11434`.  The imported model is the official
`NVIDIA-Nemotron-3.5-Bolt-E2B-2GB` Q4_K_M GGUF, exposed under the exact local
tag **`nemotron-3.5-bolt:e2b`**.  The same helper can recreate that tag on
another machine (it is not run by CMake and needs no root):

```sh
# one-time system install (Linux): https://ollama.com/download
curl -fsSL https://ollama.com/install.sh -o /tmp/ollama-install.sh
sudo sh /tmp/ollama-install.sh
sudo systemctl enable --now ollama

# downloads ~4.1 GB into ~/.cache/onetri/models and runs `ollama create`
bash tools/ollama_nemotron_e2b.sh
ollama list
```

For the chat, `reasoning_effort: "none"` is sent as an extra top-level field
on the OpenAI-compatible request.  Ollama accepts it and skips the model's
thinking channel, so short answers and tool calls return promptly instead of
spending the whole `max_tokens` budget on hidden reasoning.  Set it to `""`
for servers that do not support the field. The helper gives the imported model
an 8192-token context so tool definitions and a few source files fit together.

The model has exactly nine tools: `read`, `search`, `write`, `context_edit`, `undo`,
`open`, `move`, `run`, `test`.  `run`/`test` accept only workspace-relative `.das` files and
execute them with `daslang` (no shell).  Their stdout and stderr are combined
into a log under `chat/runs/`; the tool result given to the model contains the
log path, exit status, total/stored byte counts and a truncation flag, not the
output.  `open` shows a file in the chat's viewer without inlining it into the
model context.

Reliability limits are explicit in `chat/config.json`:

- `read` first enforces a hard file-size guard of `max_read_file_bytes`
  (1 MiB by default), then caps the returned content at
  `max_tool_output_bytes` (32 KiB by default).  A file exactly at a limit is
  accepted; one byte more is refused with `ok:false` (not a process exit
  code).  `offset`/`limit` line ranges are applied before the response cap,
  so they can inspect a large file without loading it into the prompt.  The
  result includes `file_bytes`, `returned_bytes` and `truncated`; oversized
  content keeps both head and tail with a marker.
- `run`/`test` merge stdout and stderr into one stream; there are no separate
  per-stream limits.  The stored log keeps at most `max_run_output_bytes`
  (256 KiB by default), with two thirds head and one third tail, so compiler
  errors remain visible.  `output_bytes` is the original combined size,
  `stored_bytes` is the log size after capping/UTF-8 sanitizing, and
  `truncated` says whether the cap was hit.  Exactly 256 KiB is stored
  unchanged; 256 KiB + 1 byte is truncated.  The child is currently captured
  in memory before this cap is applied, so this is a stored-log/prompt limit,
  not a live memory quota for a noisy child.
- `write` accepts at most `max_write_bytes` (256 KiB) per call; `move(code)`
  remains limited to 32 KiB of source.  The size check uses the raw byte
  length and accepts the exact limit.
- `run` returns the child exit code.  Compile/runtime failures are nonzero and
  make the tool result `ok:false`; spawn failure is `-1`; timeout returns
  `popen_timed_out` (2147483393 on this runtime) after killing the child tree.
  `run` never inlines stdout/stderr into the model context: the model must
  read `output_file`.
- The stored `chat/context.json` history is model-managed and is not silently
  trimmed by the host.  The prompt view is bounded by `max_context_messages`
  and the approximate `max_context_chars` limit: old complete turns are
  omitted from the request first, and oversized tool payloads are shortened
  only in the request copy.  When old history grows, the host emits a context
  pressure notice (including an ephemeral request-local nudge) and the model
  compacts the file itself.  A memory-only edit omits the `messages` key;
  a compaction supplies `memory` plus old `user`/`assistant` messages.  For
  small self-edits of short/medium histories, `context_edit` can append a
  prompt note, rephrase one old message, remove low-value messages, or
  replace a group of old turns without rewriting the JSON file.  The host
  preserves the live turn, rejects tool-protocol messages and malformed
  `messages` entries, requires a real summary before deleting substantial
  history, warns when compacting unread hidden history, and saves
  `chat/runs/context-before-compact.json` before an accepted edit.
- Model requests have a 300 s timeout and one retry.  Tool programs also get
  300 s, up to 16 tool rounds, and a 1536-token answer budget.  The default
  temperature is 0.4 for more repeatable code generation.

All size floors are at least 1024 bytes even if a smaller value is written in
the JSON.  These limits are enforced by the host, not left to the model's
discretion.

After a `.das` write the host tracks verification: it nudges the model to
`run` the file and then `read` the resulting log (up to four nudges per turn).
A failed run followed by a success claim gets a host warning appended, and an
empty answer after a tool error reports that error instead of a false
"Готово".  `write` also reports `compile_checked`/`compile_ok`; safe,
compile-validated repairs handle common local-model escaping, missing
`[export]` on `main`, and missing `require math` without hiding diagnostics
when no repair compiles.

`move(code)` is Triangle's direct self-control tool.  The model supplies a
short daslang program, not a filename, and the chat executes it immediately
for the existing window (no shell and no second window).  The program calls
`triangle(seconds,cx,cy,size,angle,r,g,b)` (or explicit `frame(...)` vertices)
and uses ordinary loops/math to invent its own motion and emotions; there are
no pre-baked dance or emotion commands.  While the program runs and while its
frames are shown, the lips are hidden and Triangle's authored triangle is
drawn in the chat window.  Failed direct code returns its compiler/runtime
error to the model so it can correct the program.  The program and its output
are still logged under `chat/runs/`.

Triangle's replies can also be spoken by local TTS (`espeak-ng`/`espeak`,
configured by `tts_*` in `chat/config.json`); synthesis/playback runs on a
worker thread, so the chat stays responsive and a missing audio device does
not affect text or lip-sync.

`chat/context.json` is the model's editable long-term memory and
conversation.  `context_edit` is the small-edit interface: it can append a
prompt-engineering note to memory, rewrite individual old messages, remove
low-value old messages, or replace a group of old turns while the host keeps
the live turn.  `write` remains available for full JSON edits/compaction.
`scripts/reminder.das` is executed in the strict sandbox before every user
turn and its stdout is included in the system prompt; the model can edit it
with `write`, and a reminder edit takes effect on the next turn.  The legacy
`chat/reminder.das` path is protected source and is never model-writable.
Replacement context JSON is validated before it is accepted: memory must be
present and non-empty, stored messages must be user/assistant objects only
(no bare strings or tool protocol), and the live turn is always supplied by
the host.  A memory-only edit preserves all messages; an explicit `messages`
array replaces old history and may be empty when the memory contains a real
summary (at least 100 Unicode characters when nearly all old history is
removed).  Unknown top-level fields are rejected so a summary cannot be
hidden outside `memory`.  Practical long-context and continuation results
are in `docs/context_compaction/README.md`.

The offline `chat_selftest` covers the mouth geometry, exact tool set, path
restrictions, context edits/compaction guards (including per-message
`context_edit` and live-turn protection), reminder execution, the direct
`move(code)` runner (including visible-triangle normalization and
compile-error feedback), self-program playback/lip hiding, the run/test
output-file contract, read/write/run size limits, context budgeting and the
TTS argv path.

## Verification

The portable regression (no display, Xvfb, Node or browser) is CTest:

```sh
cmake --build build --parallel
ctest --test-dir build --output-on-failure
```

It runs the engine selftest, the maze selftest, the chat selftest (offline;
no Ollama needed) and both deterministic null-backend golden runs.  The
optional VM stand runs the complete historical
regression (about two minutes):

```sh
bash tools/verify_all.sh
# or, from a CMake build configured with -DONETRI_ENABLE_VM_TESTS=ON:
cmake --build build-vm --target vm_verify
```

Stages: runtime restore, engine self-test, 9 screenshot drivers,
4 trail composites, full game on the GL backend under Xvfb, verify/
folder audit, web/wasm and single-file checks. It exits nonzero at the first
failed stage.

The individual steps, if needed separately:

```sh
sdk/bin/daslang engine/app.das -- -selftest    # deterministic asserts
python3 tools/mkverify.py                      # driver runs + screenshots
python3 tools/trail.py                         # multi-frame composites
```

- `-selftest` runs the pure-logic suite (voice stack, ring geometry,
  catch scoring, model parser, shmup collisions) headless — no window,
  no audio device; all assertion lines must end with `SELFTEST RESULT OK`.
- `tools/mkverify.py` emits driver scripts that import the real game
  modules and replay scripted time/mouse/clicks, producing screenshots
  (QOI inside the engine → lossless WebP on disk, never PNG).
- `tools/trail.py` composites many frames into one image, making visible
  the shapes the single-polygon rule hides per frame: the traced text,
  the ring arc, the model wireframe, the bullet trajectories.
- POLYCHECK `tris frames` must always show equal numbers; the GL stage
  pins the exact line `POLYCHECK tris 60 frames 60`.

## Integrity

`MANIFEST.txt` lists the SHA-256 hash and size of every shipped file.
Regenerate it after changing sources: `python3 tools/manifest.py`.
On Windows, compare one file with `certutil -hashfile <path> SHA256`.

## Layout

```
engine/app.das        shell: window, loop, input, CLI, selftest dispatch
engine/render.das     the single polygon: gl + null backends, counters
engine/pixfont.das    3x5 pixel font + scan builder + trace renderer
engine/sound.das      voice state machine (interrupt + LIFO resume)
engine/audio_out.das  dasAudio glue (miniaudio decode, tail playback)
engine/selftest.das   assertion harness (SELFTEST protocol)
game/main.das         state machine + per-state triangle dispatch
game/menu.das         one-option-per-screen game menu (UP/DOWN buttons)
game/game_shared.das  enum, PRNG, geometry, full-screen scans
game/catch_sim.das    catch mode (ring runs, scoring, lives)
game/theater.das      obj parser + model cycling view
game/shmup_sim.das    shmup simulation + slot rendering
game/tts.das          voice line mapping
chat/app.das          AI chat: full-screen mouth, input, worker turn
chat/lips.obj         supplied four-triangle lip reference (Blender OBJ)
chat/mouth.das        OBJ loader, proportional red mouth and lip-sync
chat/config.das/json  Ollama / OpenAI-compatible JSON configuration
chat/models.das       exact server model-tag discovery (--models)
chat/context.das/json editable model memory and conversation
scripts/reminder.das  editable sandboxed daslang reminder, run every turn
chat/tools.das        read/search/write/open/move/run/test
chat/self_program.das agent-authored frame protocol and playback
chat/tts.das          local espeak-ng/espeak speech, off the UI thread
chat/agent.das        model + tool rounds and context persistence
chat/selftest.das     offline chat checks (CTest: chat_selftest)
CMakeLists.txt        portable build/stage/install/CPack entry point
cmake/                portable launchers, SDK download and package checks
tools/mksdk.sh        parameterizable runtime restore for a fresh sandbox
tools/verify_all.sh   optional VM-only regression stand (all stages)
tools/mkverify.py     verification driver generator
tools/trail.py        multi-frame trail composites
tools/qoi2webp.py     screenshot converter (lossless)
tools/manifest.py     writes MANIFEST.txt (SHA-256 of shipped files)
MANIFEST.txt          integrity manifest (generated)
tools/mkweb.py        assembles web/ (runtime + sources + shell)
tools/webverify.js    wasm verification (node): selftest/smoke/shot
tools/webrun_chrome.py + webrun_cdp.mjs
                      real-browser end-to-end (headless chromium)
check.bat             Windows self-check for the installed package
PLAN.txt NOTES.txt    plan, environment and API findings
```

## Web (daslang compiled to WebAssembly)

`tools/mkweb.py` assembles `web/` — a self-contained static site running
the SAME engine sources in the browser:

```
web/engine game/ models/ sounds/   copies of the package sources + data
web/runtime/daslang_static.js      the daslang interpreter as wasm glue
web/runtime/daslang_static.wasm.gz the runtime binary (gzip, 8.3 MB)
web/cache/*.dascache               compiled-module cache from the desktop build
web/index.html web/run-frame.html  the shell (one program per frame)
web/files.json web/RUNTIME_INFO.txt  manifest + pinned runtime hashes
```

The runtime is the daslang.io playground build of v0.6.5 — the same
version as the desktop SDK. The page compiles it once, hands the module
to a run frame (an adaptation of the playground frame, Apache-2.0), writes
the sources and the compiled-module cache into the frame's in-memory file
system, and invokes the program as `engine/app.das` — no JavaScript game
code anywhere, JS is only the shell. Browsers from 2025 on (Chrome 137+,
Firefox 131+, Safari 18.4+; the wasm gate checks exnref + SIMD).

The page is a fullscreen game canvas: it starts on its own without a
Play button or a permission prompt, shows no status/debug output while
loading and running, and only displays output if something fails.

**No SharedArrayBuffer is required.** `tools/mkweb.py` applies
`tools/runtime_patch.py` to the pinned runtime: the wasm memory import
loses its shared flag, the glue allocates ordinary memory, the pthread
pool and mailbox wait are disabled, and the entry is wrapped for JS
Promise Integration. The game runs cooperatively on the main thread,
suspending once per frame at `glfwSwapBuffers`; there is no Web Worker
and no cross-origin-isolation requirement. Serve `web/` with any plain
static server, for example `python3 -m http.server 8000 -d web`, or host
it on GitHub Pages — no COOP/COEP headers and no service worker.

Two caveats, both inherent to the wasm interpreter build:

- the 2 GB wasm linear memory cannot hold the macro-expansion compile and
  the running game at once, so the site ships the desktop build's
  compiled-module cache and skips the compile phase (daslang loads
  `.dascache` when its content hash matches — stale entries are ignored);
- the runtime's frame-box reconcile would shrink the WebGL drawing buffer
  to the CSS box, so the frame pins the buffer to the game's fixed
  1280x800 design and lets CSS scale it.

Verification (all inside the wasm runtime, then a real browser):

```sh
node tools/webverify.js selftest     # 366 assertions + RESULT OK in wasm
node tools/webverify.js smoke        # POLYCHECK tris 60 frames 60 in wasm
python3 tools/webrun_chrome.py selftest   # plain static host, SAB hidden
python3 tools/webrun_chrome.py playshot   # 600 frames, audio + framebuffer
E2E_CLICK=1 python3 tools/webrun_chrome.py playshot  # + a real CDP click
python3 tools/webrun_chrome.py plain      # normal URL: automatic quiet start
E2E_ERROR_PROBE=1 python3 tools/webrun_chrome.py plain  # errors alone appear
```

The browser harness serves the site with **no COOP/COEP**, sets
`crossOriginIsolated=false` and replaces `SharedArrayBuffer` with
`undefined` before any page script runs. It fails unless the game still
renders 600 frames, prints `POLYCHECK tris 600 frames 600`, loads all
13 audio clips and reports `jspi=true`. The `plain` mode opens the normal
URL with no query string and no click: it requires automatic start, a
fullscreen aspect-correct canvas and no visible debug/status/error output.
With `E2E_ERROR_PROBE=1` it injects one frame error afterwards and verifies
that the error is the only output that becomes visible.

`node` must be >= 24 (`--experimental-wasm-exnref`, the script re-spawns
itself with the flag). The web title screenshot is pixel-identical to the
desktop one — `verify_all.sh` asserts that.

### GitHub Pages

`.github/workflows/pages.yml` builds this same `web/` site in CI, runs
the wasm self-test and smoke check, runs the real browser game on a
plain HTTP origin with `SharedArrayBuffer` hidden, and deploys to GitHub
Pages on pushes to `main`/`master` (and manual `workflow_dispatch` runs).
Pull requests build and verify without deploying. The workflow uses the
repository's existing Pages site; if Pages is not enabled yet, set
**Settings → Pages → Build and deployment → Source** to
**GitHub Actions** once.

### Single HTML file

`python3 tools/mksingle.py` (also stage 9 of `verify_all.sh`) produces
`release/onetri.html` (~18 MB): the wasm runtime, the JS glue, the
capability gate, all sources, models, sounds and the compiled-module
cache in one document. It performs zero network requests; a server log
shows exactly one fetch — the document itself. **No SharedArrayBuffer
is used anywhere.**

Just open the file:

- `file://` — double-click or `chromium release/onetri.html`. The game
  runs with rendering, mouse input and sound. No flags, no headers,
  no server. (`--allow-file-access-from-files` is only needed by the
  headless E2E, not by a normal user.)
- any static host — same behavior, with or without isolation headers.

How the interactive loop works without SharedArrayBuffer: the wasm
program is one blocking call, so the page wraps the entry in
`WebAssembly.promising` and suspends it at `glfwSwapBuffers`
(`WebAssembly.Suspending`) — the stack parks at the end of every frame
and resumes on the next animation frame. The browser event loop stays
live between frames: the canvas composites, the mouse and keyboard are
delivered, and the audio bridge runs. This needs JavaScript Promise
Integration (Chrome 137+; also current Firefox/Safari). Without JSPI
the page falls back to the unpaced run: the self-test, the logic
simulations and the final frame still work, and the console says so.

Sound: the dasAudio device needs an audio worklet, and a worklet can
only receive the runtime's shared memory through a clone that browsers
block without cross-origin isolation — so on the web the device is
skipped entirely (`--web-audio`). The engine still decodes every clip
(miniaudio, in wasm; the shooter-entry line is a wav synthesized
with piper, same male narrator), converts it to 16-bit mono and pushes it to the
page over the print channel; playback commands are one-line messages
executed by a plain `AudioContext` on the main thread. The voice
stack (stop/resume) is engine logic and unchanged.

Browsers: Chrome 137+, Firefox 131+, Safari 18.4+; interactive pacing
additionally requires JSPI support (see above).

## Android

`.github/workflows/android.yml` builds native APKs with the Android
NDK. `onetri-android-arm64-v8a` is the phone build; the
`onetri-android-x86_64` build is launched on an Android emulator in CI
before the artifacts are accepted. The APK contains the daScript
compiler/runtime, the native GLES3 host, and the editable `engine/`,
`game/`, `maze/`, `models/` and `sounds/` tree — no WebView and no
separate download. The launcher label is the triangle symbol `△`. Local and CI builds use
the same committed debug key, so new APKs install as updates. Uninstall
once if Android reports a signature conflict with an earlier build that
used a different CI-generated key.

Local build (the script downloads the NDK/build-tools/platform and the
pinned daScript source when they are not already present):

```sh
bash tools/android/mkandroid.sh
# APK: release/onetri-android.apk
```

The device keeps a **user-writable copy** of the daScript sources in its
app-specific external storage (run OneTri once to create it):

```
Android/data/io.daslang.onetri/files/onetri/
```

No root, no storage permission and no network are needed to edit them.
Open the folder over USB/MTP, or use `adb`:

```sh
adb pull /sdcard/Android/data/io.daslang.onetri/files/onetri .
# edit onetri/game/*.das or onetri/engine/*.das
adb push onetri/. /sdcard/Android/data/io.daslang.onetri/files/onetri/
```

The game is compiled from that folder on every launch. Existing files
are never overwritten by an app update; delete a file (or the folder
contents) and restart to restore the APK originals. An
`EDIT_DASCRIPT.txt` with these instructions is placed next to the
sources on the device. CI checks that the APK contains the editable
tree and no broad storage permission, then launches it on an emulator
and waits for `ONETRI ready` (the first initialized renderer frame).

## Release package

`python3 tools/mkrelease.py` (also stage 7 of `verify_all.sh`) packs two
release zips into `release/`:

- `onetri-desktop.zip` — top-level folder `onetri\` with sources, data,
  tools, README and MANIFEST.txt; the runtime (`sdk/`) and the generated
  `verify/` folder are not shipped. Before reporting `RELEASE OK` the
  tool unpacks the zip again and hash-checks every file against the
  manifest.
- `onetri-web.zip` — the web site (serve the unpacked folder), every
  entry byte-compared after packing.

Windows setup from the desktop zip:

1. unpack `onetri\` anywhere
2. copy `bin\daslang.exe` (see "Packaging for Windows") into `onetri\bin\`
3. run `check.bat` — it runs the engine self-test and reports OK/FAILED
4. start the game with `run.bat`

## Packaging for Windows

1. Download `daslang-bundle-windows-x86_64.zip` from the daslang
   releases (v0.6.5 or later).
2. Copy `bin\daslang.exe` (and the runtime libraries it needs, per the
   bundle layout) into the package `bin\`.
3. Ship `engine\ game\ models\ sounds\ run.bat README.md`.
4. Compare the copy against `MANIFEST.txt` (SHA-256 per file).
5. Optional: `daslang -exe engine\app.das` produces a single standalone
   executable (JIT-AOT); evaluate at packaging time.

`run.bat` checks for `bin\daslang.exe` and `engine\app.das` before
starting and prints the exact fix when either is missing.
