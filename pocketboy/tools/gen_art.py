"""Draws every texture of the pack. Needs Pillow. Usage: python tools/gen_art.py"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "pack/assets/pocketboy/textures/gb"
OUT.mkdir(parents=True, exist_ok=True)
GREEN = [(224, 238, 186), (150, 186, 96), (66, 112, 72), (18, 42, 40)]
GRAY = [(240, 240, 236), (168, 170, 168), (92, 94, 98), (24, 24, 30)]

# All 65536 strips: column = low bits, row = high bits, 8 pixels each.
for name, shades in (("green", GREEN), ("gray", GRAY)):
    im = Image.new("P", (2048, 256))
    im.putpalette([v for c in shades for v in c] + [0] * (768 - 12))
    im.putdata([(lo >> 7 - b & 1) | (hi >> 7 - b & 1) << 1 for hi in range(256) for lo in range(256) for b in range(8)])
    im.save(OUT / f"strips_{name}.png", optimize=True)

Image.new("RGBA", (4, 4), (14, 15, 18, 255)).save(OUT / "dark.png")

S = 8               # supersampling, saved at 2 texture pixels per Game Boy pixel
W, H = 216, 344


def font(size):
    for f in ("arialbd.ttf", "DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(f, size)
        except OSError:
            pass
    return ImageFont.load_default(size)


def console(pressed):
    im = Image.new("RGBA", (W * S, H * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    box = lambda x, y, w, h, r, c: d.rounded_rectangle((x * S, y * S, (x + w) * S - 1, (y + h) * S - 1), r * S, fill=c)
    disc = lambda x, y, r, c: d.ellipse(((x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S), fill=c)
    shell, edge, light = (206, 204, 196), (150, 148, 142), (226, 224, 217)
    box(0, 0, W, H, 12, edge)
    box(1.5, 1.5, W - 3, H - 3, 11, light)
    box(3, 3.5, W - 5, H - 5, 10, shell)
    # screen surround: the picture covers x 28..188, y 17..161
    box(12, 7, W - 24, 168, 9, (176, 174, 168))
    box(13, 8, W - 26, 166, 8, (72, 74, 88))
    box(26, 15, 164, 148, 2, (40, 42, 50))
    box(28, 17, 160, 144, 0, (18, 42, 40))
    disc(20, 80, 2.4, (214, 52, 48))
    d.text((W / 2 * S, 168.5 * S), "POCKET CONSOLE", font=font(int(6 * S)), fill=(190, 192, 204), anchor="mm")
    # buttons sit lower and darker while pressed
    dy = 1 if pressed else 0
    k = (30, 31, 36) if pressed else (46, 48, 54)
    ring = (184, 182, 174)
    disc(48, 228, 29, ring)
    if not pressed:
        box(25, 222.5, 46, 14, 3, (120, 118, 112))
        box(41, 206.5, 14, 46, 3, (120, 118, 112))
    box(25, 221 + dy, 46, 14, 3, k)
    box(41, 205 + dy, 14, 46, 3, k)
    disc(48, 228 + dy, 4.5, tuple(v - 10 for v in k))
    for pts in (((48, 208), (44.5, 213), (51.5, 213)), ((48, 248), (44.5, 243), (51.5, 243)),
                ((28, 228), (33, 224.5), (33, 231.5)), ((68, 228), (63, 224.5), (63, 231.5))):
        d.polygon([(x * S, (y + dy) * S) for x, y in pts], fill=tuple(v + 24 for v in k))
    for x, y, t in ((176, 216, "A"), (138, 234, "B")):
        disc(x, y, 15, ring)
        c = (112, 22, 58) if pressed else (164, 36, 86)
        if not pressed:
            disc(x, y + 1.8, 12, (104, 24, 56))
        disc(x, y + dy, 12, c)
        d.text((x * S, (y + dy) * S), t, font=font(12 * S), fill=tuple(min(255, v + 50) for v in c), anchor="mm")
    for x, t in ((84, "SELECT"), (126, "START")):
        box(x - 14, 283, 28, 8, 4, ring)
        box(x - 11, 284.5 + dy, 22, 5, 2.5, (74, 74, 80) if pressed else (112, 112, 118))
        d.text((x * S, 298 * S), t, font=font(6 * S), fill=(92, 96, 130), anchor="mm")
    for i in range(6):
        x = 148 + i * 9
        d.line((x * S, 334 * S, (x + 12) * S, 308 * S), fill=(160, 158, 152), width=int(3.4 * S))
    return im.resize((W * 2, H * 2), Image.LANCZOS)


console(False).save(OUT / "console.png", optimize=True)
console(True).save(OUT / "console_pressed.png", optimize=True)


def message(name, lines):
    im = Image.new("RGB", (640, 576), GREEN[0])
    d = ImageDraw.Draw(im)
    y = 288 - sum(s + 14 for _, s in lines) / 2
    for text, size in lines:
        d.text((320, y + size / 2), text, font=font(size), fill=GREEN[3], anchor="mm")
        y += size + 14
    im.quantize(16).save(OUT / f"{name}.png", optimize=True)


message("limit", [("PARTICLE LIMIT", 56), ("TOO LOW", 56), ("", 12), ("Open the Hold My Items", 38), ("settings and set", 38),
                  ("Particle limit", 38), ("to 4000 or more", 38)])
message("old_mod", [("COLOR GAME", 64), ("", 12), ("Needs a newer", 38), ("Hold My Items with", 38), ("particles.canvas", 38)])
message("no_game", [("NO GAME", 64), ("", 12), ("Run build.py with your", 38), ("game file to make", 38), ("a pack that has one", 38)])

shot = Image.new("RGBA", (432, 432), (56, 60, 78, 255))
shot.alpha_composite(console(False).resize((216, 344), Image.LANCZOS), (108, 44))
shot.resize((128, 128), Image.LANCZOS).convert("RGB").save(ROOT / "pack/pack.png", optimize=True)
