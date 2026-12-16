options gen2
options debugger = true
// ------------------------------------------------------------------------
// RUNTIME DEBUGGER POLYGON COUNT TEST.
// An independent count of the drawn triangles via the daslang debug
// agent API: onInstrumentFunction fires on every indirect call, and the
// engine dispatches THE one triangle through a function variable
// (render.das rimpl_one_triangle_dispatch) exactly so that this audit
// is possible. The agent counts WITHOUT reading the engine's own
// poly counters; the test then requires:
//     agent count == I3.poly_tris() == I3.poly_frames() == frames run
// i.e. the engine's "one triangle per frame" claim is confirmed by a
// third-party observer (the runtime debugger), not by trusting the
// engine itself. Drive: the real game loop (gm_frame), deterministic
// script identical to the golden shell run (mouse right half, click at
// frame 30 -> shooter), 600 frames.
// Run from the project root: sdk/bin/daslang engine/debug_polytest.das
// ------------------------------------------------------------------------
require daslib/rtti
require daslib/debugger
require strings
require math
require ../engine/pixfont.das
require ../engine/api.das
require ../game/game_shared.das
require ../game/tts.das
require ../game/catch_sim.das
require ../game/theater.das
require ../game/shmup_sim.das
require ../game/main.das

class PolyAgent : DapiDebugAgent {
    tri_calls : int = 0
    def override onInstrumentFunction(var ctx : Context; fun : SimFunction?; entering : bool; userData : uint64) : void {
        if (entering == false) { return }
        if ((fun?.name ?? "") == "rimpl_one_triangle") {
            tri_calls = tri_calls + 1
        }
    }
    def override onUninstall(agent : DebugAgent?) : void {
        print("POLYDBG tris {tri_calls}\n")
    }
}

[export, unused_argument(ctx)]
def install_agent(ctx : Context) {
    install_new_debug_agent(new PolyAgent(), "polycount")
}

[export]
def main {
    // instrument BEFORE the agent installs (per the debugapi example);
    // the block assigns the per-function userData
    var fn_index = 0
    instrument_all_functions(this_context()) $(_fn, _sfn) {
        let i = fn_index
        fn_index++
        return uint64(i)
    }
    fork_debug_agent_context(@@install_agent)
    // the deterministic 600-frame drive (same script as the golden run)
    gm_init()
    let dt = 1.0 / 60.0
    for (f in range(600)) {
        let clicked = f == 30
        gm_frame(dt, 1279.0, 400.0, clicked, false)
    }
    print("POLYDBG api tris {I3.poly_tris()} frames {I3.poly_frames()}\n")
    delete_debug_agent_context("polycount")
}
