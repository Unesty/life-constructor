options gen2
// ------------------------------------------------------------------------
// Shared LOUD command-line helpers (engine/app.das and maze/app.das).
// get_command_line_arguments returns [binary, script, "--", user args...]:
// apps parse ONLY what follows the "--" separator. A bad value, a missing
// value or an unknown argument must PRINT its reason and stop - silent
// defaults once fired a screenshot at frame 0 and silently skipped
// -place (the 2026-09-12 bug audit; user: failures print reasons).
// ------------------------------------------------------------------------
require daslib/clargs
require daslib/strings_convert

// the user arguments (everything after "--")
var cli_tail : array<string>

def cli_collect {
    resize(cli_tail, 0)
    let args <- get_command_line_arguments()
    var started = false
    for (a in args) {
        if (started == false) {
            if (a == "--") { started = true }
            continue
        }
        push(cli_tail, a)
    }
}

def cli_int(s, what : string) : int {
    let v = try_to_int(s)
    if (is_ok(v) == false) {
        panic("APP ERROR: {what} expects an integer, got '{s}'")
    }
    return v ?? 0
}

def cli_float(s, what : string) : float {
    let v = try_to_float(s)
    if (is_ok(v) == false) {
        panic("APP ERROR: {what} expects a number, got '{s}'")
    }
    return v ?? 0.0
}
