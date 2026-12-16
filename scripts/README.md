# Model-written sandboxed programs

The chat model may create ordinary `.das` programs in this directory and run
them with the `run` tool.  The compiled host executes them in the strict
`SandboxRun` profile:

- only a small allowlist of pure modules (`math`, `strings`, safe `daslib`
  helpers) is available;
- filesystem, network, process, GLFW, OpenGL, audio, LLVM, live-coding and
  other system modules are unavailable;
- `unsafe` blocks, arbitrary annotations/options and direct native module
  imports are rejected;
- the heap and stack are bounded.

Model-written engine games belong in `games/`, not here.  The protected
`chat/`, `engine/`, `game/`, `maze/`, `tools/` and CMake sources are read-only.
