#!/usr/bin/env python3
# OneTri verify tool: QOI (from the engine) -> LOSSLESS WebP.
# Policy (user directives): screenshots are NEVER png; intermediates must
# not be huge either (QOI ~35 KB vs PPM ~3 MB for our flat shots).
# The qoi file is deleted after conversion; only .webp persists.
# Roundtrip is asserted pixel-exact.
import sys, os
from PIL import Image

def qoi_decode(path):
    data = open(path, 'rb').read()
    assert data[:4] == b'qoif', "not a qoi"
    w = int.from_bytes(data[4:8], 'big')
    h = int.from_bytes(data[8:12], 'big')
    ch = data[12]
    assert ch == 3, "expected RGB qoi"
    pos, index = 14, [None] * 64
    pr = pg = pb = 0
    run = 0
    px = bytearray()
    n = w * h
    while len(px) // 3 < n:
        if run > 0:
            run -= 1
            px += bytes((pr, pg, pb))
            continue
        b0 = data[pos]; pos += 1
        if b0 == 0xfe:                      # QOI_OP_RGB
            pr, pg, pb = data[pos], data[pos+1], data[pos+2]; pos += 3
            px += bytes((pr, pg, pb))
        elif b0 >> 6 == 0:                  # QOI_OP_INDEX
            pr, pg, pb = index[b0 & 63]
            px += bytes((pr, pg, pb))
        elif b0 >> 6 == 1:                  # QOI_OP_DIFF
            dr = ((b0 >> 4) & 3) - 2
            dg = ((b0 >> 2) & 3) - 2
            db = (b0 & 3) - 2
            pr = (pr + dr) & 255; pg = (pg + dg) & 255; pb = (pb + db) & 255
            px += bytes((pr, pg, pb))
        elif b0 >> 6 == 2:                  # QOI_OP_LUMA
            dg = (b0 & 63) - 32
            b1 = data[pos]; pos += 1
            dr = dg + ((b1 >> 4) & 15) - 8
            db = dg + (b1 & 15) - 8
            pr = (pr + dr) & 255; pg = (pg + dg) & 255; pb = (pb + db) & 255
            px += bytes((pr, pg, pb))
        else:                               # QOI_OP_RUN
            run = (b0 & 63) + 1             # encoded as count-1
            continue
        key = (pr * 3 + pg * 5 + pb * 7) % 64
        index[key] = (pr, pg, pb)
    assert len(px) == n * 3, f"qoi size mismatch: {len(px)//3} vs {n}"
    return Image.frombytes('RGB', (w, h), bytes(px))

def main():
    src, dst = sys.argv[1], sys.argv[2]
    assert dst.endswith('.webp'), "destination must be .webp (never png)"
    im = qoi_decode(src)
    im.save(dst, format='WEBP', lossless=True)
    back = Image.open(dst); back.load()
    assert back.convert('RGB').tobytes() == im.tobytes(), "webp roundtrip NOT lossless"
    os.remove(src)
    print(f"OK lossless webp: {dst} ({os.path.getsize(dst)} bytes)")

if __name__ == "__main__":
    main()
