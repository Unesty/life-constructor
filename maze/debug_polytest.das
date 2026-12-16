options gen2
options debugger = true
// ------------------------------------------------------------------------
// FOREST MAZE - RUNTIME DEBUGGER POLYGON COUNT TEST.
// The same independent-observer audit as engine/debug_polytest.das, for
// the maze: a daslang debug agent counts every rimpl_one_triangle call
// through onInstrumentFunction (the engine dispatches THE triangle via
// a function variable exactly so this is possible) WITHOUT reading the
// engine's poly counters. Drive: the maze driver (auto-solve, seed 7,
// null backend) until the win scan finished; the run must solve the
// maze, and the agent count must equal the api counters and the frames.
// Run from the project root: sdk/bin/daslang maze/debug_polytest.das
// ------------------------------------------------------------------------
require daslib/rtti
require daslib/debugger
require strings
require math
require ../engine/pixfont.das
require ../engine/api.das
require ../maze/maze_sim.das
require ../maze/maze_render.das

class PolyAgent : DapiDebugAgent {
    tri_calls : int = 0
    def override onInstrumentFunction(var ctx : Context; fun : SimFunction?; entering : bool; userData : uint64) : void {
        if (entering == false) { return }
        if ((fun?.name ?? "") == "rimpl_one_triangle") {
            tri_calls = tri_calls + 1
        }
    }
    def override onUninstall(agent : DebugAgent?) : void {
        print("MAZEPOLYDBG tris {tri_calls}\n")
    }
}

[export, unused_argument(ctx)]
def install_agent(ctx : Context) {
    install_new_debug_agent(new PolyAgent(), "polycount")
}

[export]
def main {
    var fn_index = 0
    instrument_all_functions(this_context()) $(_fn, _sfn) {
        let i = fn_index
        fn_index++
        return uint64(i)
    }
    fork_debug_agent_context(@@install_agent)
    // the deterministic maze solve (same script as the maze e2e golden)
    mz_reset(7)
    mzr_init(RenderBackend.none)
    var frame = 0
    while (mz_win_wait == false && frame < 15000) {
        mz_ap_frame(1.0 / 60.0)          // the deterministic solver
        mz_scan_step()                   // scans end by themselves
        I3.frame() $() {
            mzr_frame()
        }
        frame = frame + 1
    }
    if (mz_won == false) {
        panic("MAZEPOLYDBG ERROR: the auto-solver did not reach the glow in 15000 frames")
    }
    print("MAZEPOLYDBG solved in {frame} frames\n")
    print("MAZEPOLYDBG api tris {I3.poly_tris()} frames {I3.poly_frames()}\n")
    delete_debug_agent_context("polycount")
}
