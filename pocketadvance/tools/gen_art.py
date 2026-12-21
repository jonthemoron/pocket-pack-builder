"""Draws every texture of the pack. Needs Pillow. Usage: python tools/gen_art.py"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "pack/assets/pocketadvance/textures/gba"
OUT.mkdir(parents=True, exist_ok=True)
Image.new("RGBA", (4, 4), (14, 15, 18, 255)).save(OUT / "dark.png")

S = 6               # supersampling, saved at 3 texture pixels per Game Boy Advance pixel
W, H = 420, 232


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
    text = lambda x, y, t, size, c: d.text((x * S, y * S), t, font=font(int(size * S)), fill=c, anchor="mm")
    shell, edge, light, dent = (64, 112, 116), (34, 66, 72), (96, 150, 150), (50, 92, 97)
    # shoulder buttons look out at the top
    dy = 2 if pressed else 0
    for x, t in ((14, "L"), (328, "R")):
        box(x, dy, 78, 24, 8, (40, 44, 52))
        box(x + 1.5, 1 + dy, 75, 20, 7, (112, 118, 128) if pressed else (158, 164, 172))
        text(x + 39, 7.5 + dy, t, 8, (70, 76, 86))
    # shell: rounder at the bottom corners
    for grow, c in ((0, edge), (1.6, light), (3.2, shell)):
        box(grow, 14 + grow, W - 2 * grow, 150, 26 - grow, c)
        box(grow, 90 + grow * .4, W - 2 * grow, H - 90 - grow * 1.4, 62 - grow, c)
        d.rectangle((grow * S, 60 * S, (W - grow) * S - 1, 130 * S), fill=c)
    # screen surround: the picture covers x 90..330, y 26..186
    box(80, 18, 260, 190, 12, (28, 30, 38))
    box(81, 19, 258, 188, 11, (44, 46, 56))
    box(88, 24, 244, 164, 2, (20, 21, 27))
    box(90, 26, 240, 160, 0, (8, 8, 12))
    text(210, 197.5, "POCKET ADVANCE", 8, (190, 194, 208))
    disc(322, 197.5, 2.2, (110, 230, 90))
    # buttons sit lower and darker while pressed
    dy = 1 if pressed else 0
    k, rim = ((112, 118, 128), (40, 70, 76)) if pressed else ((176, 182, 190), (40, 70, 76))
    disc(43, 92, 31, dent)
    for x, y, w, h in ((18, 84.5, 50, 15), (35.5, 67, 15, 50)):
        box(x - 1, y - 1, w + 2, h + (3 if not pressed else 2), 4, rim)
    for x, y, w, h in ((18, 84.5, 50, 15), (35.5, 67, 15, 50)):
        box(x, y + dy, w, h, 3, k)
    disc(43, 92 + dy, 4.5, tuple(v - 14 for v in k))
    for pts in (((43, 70), (39.5, 75), (46.5, 75)), ((43, 114), (39.5, 109), (46.5, 109)),
                ((21, 92), (26, 88.5), (26, 95.5)), ((65, 92), (60, 88.5), (60, 95.5))):
        d.polygon([(x * S, (y + dy) * S) for x, y in pts], fill=tuple(v - 40 for v in k))
    for x, y, t in ((391, 78, "A"), (362, 108, "B")):
        disc(x, y, 17, dent)
        if not pressed:
            disc(x, y + 2, 14, (96, 102, 112))
        disc(x, y + dy, 14, k)
        text(x, y + dy, t, 13, tuple(v - 70 for v in k))
    for y, t in ((151, "START"), (173, "SELECT")):
        box(26, y - 7, 34, 14, 7, dent)
        disc(34, y + dy, 5.2, k)
        text(53 if t == "START" else 54.5, y, t, 4.4, (206, 222, 222))
    for i in range(5):
        box(350 + i * 9 - abs(i - 2), 150 + i * 5, 4.4, 34, 2.2, edge)
    return im.resize((W * 3, H * 3), Image.LANCZOS)


console(False).save(OUT / "console.png", optimize=True)
console(True).save(OUT / "console_pressed.png", optimize=True)


def message(name, title, *lines):
    im = Image.new("RGB", (960, 640), (18, 20, 34))
    d = ImageDraw.Draw(im)
    rows = [(title, 72, (120, 230, 210))] + [("", 16, 0)] + [(t, 44, (226, 230, 240)) for t in lines]
    y = 320 - sum(s + 16 for _, s, _ in rows) / 2
    for text, size, color in rows:
        if text:
            d.text((480, y + size / 2), text, font=font(size), fill=color, anchor="mm")
        y += size + 16
    im.quantize(16).save(OUT / f"{name}.png", optimize=True)


message("loading", "LOADING")
message("no_game", "NO GAME", "Run build.py with your game file", "to make a pack that has one")
message("old_mod", "NEWER MOD NEEDED", "This needs a Hold My Items version", "with config.set and files")
message("failed", "GAME DID NOT START", "The game file may be damaged.", "Details are in the Minecraft log")

shot = Image.new("RGBA", (440, 440), (56, 60, 78, 255))
shot.alpha_composite(console(False).resize((W, H), Image.LANCZOS), (10, 104))
shot.resize((128, 128), Image.LANCZOS).convert("RGB").save(ROOT / "pack/pack.png", optimize=True)
