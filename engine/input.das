options gen2
// Physical mouse-button edge detection shared by the desktop shell and
// engine selftests. Scripted click-frame inputs remain explicit pulses.
var lmb_down_prev = false

def lmb_pressed(down : bool) : bool {
    let pressed = down && lmb_down_prev == false
    lmb_down_prev = down
    return pressed
}

def lmb_reset {
    lmb_down_prev = false
}
