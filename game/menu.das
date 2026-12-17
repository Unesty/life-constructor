options gen2
// ------------------------------------------------------------------------
// OneTri main menu (ADDENDUM #28).
//
// The tri.das opening hands off to this menu after its final prompt.
// Exactly ONE option is on screen at a time (the one-polygon
// rule applies to the text too: the same traced pixel font renders
// it). The UP / DOWN text buttons sit at the top and bottom; clicking
// them (or the arrow keys) moves the selection, clicking the centre
// starts the chosen game. The options are the three games:
// CATCH, SHOOTER and FOREST MAZE.
// ------------------------------------------------------------------------
require ../engine/api.das
require ../engine/pixfont.das

let MENU_COUNT = 3
var menu_sel = 0

def menu_name(i : int) : string {
    if (i == 0) { return "CATCH" }
    if (i == 1) { return "SHOOTER" }
    return "FOREST MAZE"
}

def menu_help(i : int) : string {
    if (i == 0) { return "CLICK TRIANGLE TO CATCH" }
    if (i == 1) { return "MOVE MOUSE AUTO FIRE" }
    return "WASD MOVE MOUSE LOOK"
}

def menu_build {
    // One choice at a time, with a plain-language description and
    // controls. The top and bottom zones are also clickable.
    build_scan("CHOOSE GAME", -1, 45, 6, false)
    build_scan(menu_name(menu_sel), -1, 190, 10, true)
    build_scan(menu_help(menu_sel), -1, 315, 4, true)
    build_scan("UP DOWN CHANGE", -1, 545, 4, true)
    build_scan("CLICK CENTER PLAY", -1, 675, 4, true)
    scan_cycles = true
}

def menu_set(i : int) {
    var n = i % MENU_COUNT
    if (n < 0) { n = n + MENU_COUNT }
    menu_sel = n
    menu_build()
}

def menu_move(d : int) {
    menu_set(menu_sel + d)
}

def menu_reset(sel : int = 0) {
    menu_sel = 0
    menu_set(sel)
}

// click routing: top/bottom button zones switch the option, the
// centre starts it. Returns 1 when the caller should start the game.
def menu_click(x, y : float) : int {
    if (y < 140.0) {
        menu_move(-1)
        return 0
    }
    if (y > 650.0) {
        menu_move(1)
        return 0
    }
    return 1
}
