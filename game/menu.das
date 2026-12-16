options gen2
// ------------------------------------------------------------------------
// OneTri main menu (ADDENDUM #28).
//
// The original title scan is the boot screen; a click on it opens this
// menu. Exactly ONE option is on screen at a time (the one-polygon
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

def menu_build {
    // one option per screen; UP / DOWN are the top/bottom buttons
    build_scan("UP", -1, 40, 6, false)
    build_scan("SELECT GAME", -1, 160, 5, true)
    build_scan(menu_name(menu_sel), -1, 290, 10, true)
    build_scan("CLICK TO PLAY", -1, 560, 4, true)
    build_scan("DOWN", -1, 710, 6, true)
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
