"""Draws the particles listed by pack_test.lua. Usage: render.py PACKDIR SHOT.txt OUT.png"""
import sys
from pathlib import Path
from PIL import Image

pack, shot, out = map(Path, sys.argv[1:4])
VH, VW = 882, 1568                      # view at depth 0.63: 1 pixel = 0.001 units
im = Image.new("RGB", (VW, VH), (96, 132, 170))
tex = {}
for line in shot.read_text().splitlines():
    f = line.split()
    if f[0].startswith("canvas:"):
        tex[f[0]] = Image.frombytes("RGB", (160, 144), bytes.fromhex(shot.with_suffix(".canvas").read_text())).convert("RGBA")
    elif f[0] not in tex:
        tex[f[0]] = Image.open(pack / "assets/pocketboy/textures" / (f[0].split(":")[1] + ".png")).convert("RGBA")
    t = tex[f[0]]
    n = [float(v) for v in f[1:]]
    x, y, q, uv = n[0], n[1], n[2:10], n[10:]
    l, r = VW / 2 + (x + q[0]) * 1000, VW / 2 + (x + q[2]) * 1000
    a, b = VH / 2 - (y + q[1]) * 1000, VH / 2 - (y + q[5]) * 1000
    box = (uv[0] * t.width, uv[1] * t.height, uv[2] * t.width, uv[5] * t.height)
    L, R, T, B = round(l), round(r), round(a), round(b)
    if R <= L or B <= T:
        continue
    if box[3] - box[1] < 0.01:          # one texel row
        row = int(box[1])
        piece = Image.new("RGBA", (R - L, 1))
        for i in range(R - L):
            piece.putpixel((i, 0), t.getpixel((min(t.width - 1, int(box[0] + (i + .5) / (R - L) * (box[2] - box[0]))), row)))
        piece = piece.resize((R - L, B - T))
    else:
        piece = t.resize((R - L, B - T), Image.NEAREST if f[0].startswith("canvas:") else Image.BILINEAR, box=box)
    im.paste(piece, (L, T), piece)
im.save(out)
