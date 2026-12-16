options gen2
options persistent_heap
require math
require ../engine/api.das

var px = 120.0
var py = 240.0
var vx = 4.0
var vy = 3.0
var score = 0
var bounces = 0

def update_game {
    px += vx
    py += vy
    if (px < 40.0 || px > 600.0) {
        vx = -vx
        px = clamp(px, 40.0, 600.0)
        bounces ++
        score ++
    }
    if (py < 40.0 || py > 440.0) {
        vy = -vy
        py = clamp(py, 40.0, 440.0)
        bounces ++
        score ++
    }
}

[export]
def main {
    I3.init(RenderBackend.none)
    for (i in range(300)) {
        update_game()
        I3.frame() $() {
            I3.tri(px, py, px + 28.0, py + 8.0, px + 8.0, py + 28.0,
                   float3(1.0, 0.15, 0.15))
        }
    }
    let ok = score > 0 && bounces == score && I3.poly_tris() == I3.poly_frames()
    print("TRIANGLE_BOUNCE score={score} bounces={bounces}\n")
    print("POLYCHECK tris={I3.poly_tris()} frames={I3.poly_frames()}\n")
    print(ok ? "SELFTEST OK\n" : "SELFTEST FAILED\n")
}