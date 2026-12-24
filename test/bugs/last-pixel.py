"""Whether a PNG (8 bits, RGB or RGBA) is red near its end and white in its middle, for scripts/bugs-check.sh."""
import struct, sys, zlib
d = open(sys.argv[1], "rb").read(); i = 8; z = b""
while i < len(d):
    n, k = struct.unpack(">I4s", d[i:i + 8]); c = d[i + 8:i + 8 + n]; i += n + 12
    if k == b"IHDR": w, h, depth, kind = struct.unpack(">IIBB", c[:10])
    if k == b"IDAT": z += c
b = {2: 3, 6: 4}[kind] * depth // 8; raw = zlib.decompress(z); row = w * b + 1; last = bytearray(row - 1); at = {}
for y in range(h):
    f, line = raw[y * row], bytearray(raw[y * row + 1:(y + 1) * row])
    # Only the first pixels are wanted, but filters look left and up: 8 pixels do.
    for x in range(8 * b):
        a = line[x - b] if x >= b else 0; u = last[x]; q = last[x - b] if x >= b else 0
        if f == 1: v = a
        elif f == 2: v = u
        elif f == 3: v = (a + u) // 2
        elif f == 4:
            p = a + u - q; pa, pb, pc = abs(p - a), abs(p - u), abs(p - q); v = a if pa <= pb and pa <= pc else u if pb <= pc else q
        else: v = 0
        line[x] = (line[x] + v) & 255
    last = line; s = depth // 8; at[y] = (line[0], line[s], line[2 * s])
r, m = at[h - 40], at[h // 2]
print("red" if r[0] > 200 and r[1] < 80 and m[1] > 200 else "end %s middle %s of %dx%d" % (r, m, w, h))
