"""Draws the particles listed by pack_test.lua. Usage: render.py PACKDIR SHOT.txt OUT.png"""
import sys
from pathlib import Path
from PIL import Image

pack, shot, out = map(Path, sys.argv[1:4])
VH, VW = 882, 1568                      # view at depth 0.63: 1 pixel = 0.001 units
im = Image.new("RGB", (VW, VH), (96, 132, 170))
for line in shot.read_text().splitlines():
    f = line.split()
    canvas = "hmi_canvas" in f[0]
    if canvas:
        t = Image.frombytes("RGB", (240, 160), shot.with_suffix(".rgb").read_bytes()).convert("RGBA")
    else:
        t = Image.open(pack / "assets/pocketadvance/textures" / (f[0].split(":")[1] + ".png")).convert("RGBA")
    n = [float(v) for v in f[1:]]
    x, y, q, uv = n[0], n[1], n[2:10], n[10:]
    l, r = round(VW / 2 + (x + q[0]) * 1000), round(VW / 2 + (x + q[2]) * 1000)
    a, b = round(VH / 2 - (y + q[1]) * 1000), round(VH / 2 - (y + q[5]) * 1000)
    if r <= l or b <= a:
        continue
    box = (uv[0] * t.width, uv[1] * t.height, uv[2] * t.width, uv[5] * t.height)
    piece = t.resize((r - l, b - a), Image.NEAREST if canvas else Image.BILINEAR, box=box)
    im.paste(piece, (l, a), piece)
im.save(out)
