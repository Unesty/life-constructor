# Model-written engine games

This is the only game directory the chat model may write.  It is intentionally
separate from the protected `game/` baseline.  Ordinary model programs belong
in `scripts/`.

Write a game as `games/<name>.das`, run it with the `run` tool, and keep the
engine contract:

```das
options gen2
require ../engine/api.das

[export]
def main {
    I3.init(RenderBackend.none)
    for (i in range(120)) {
        I3.frame() $() {
            I3.tri(10.0, 10.0, 20.0, 10.0, 10.0, 20.0, float3(1.0, 0.1, 0.1))
        }
    }
    print("POLYCHECK tris={I3.poly_tris()} frames={I3.poly_frames()}\n")
}
```

The host runs this directory with the `SandboxEngine` profile:
`engine/api.das` is redirected to the headless `engine/sandbox_api.das`, exactly
one triangle per frame is enforced at runtime, and filesystem, network, GLFW,
OpenGL, audio, LLVM, live-coding and ImGui modules are unavailable.  A direct
`require ../engine/render.das`, a second triangle in one frame, or an attempt
to create a window fails the run.
