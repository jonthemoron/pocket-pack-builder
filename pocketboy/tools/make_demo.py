"""Assembles demo.gb, a tiny original test game: walk around with the arrows, A plays a note.
With --color it makes demo_color.gbc, the same game for the Game Boy Color: it runs at double speed, uses the second
video bank and colour palettes, and shows the time from the cartridge clock.

It uses the same hardware features real games depend on: bank switching, sprite DMA from high
memory, VBlank, timer and line interrupts, HALT, background scrolling and a window status bar.
Usage: python tools/make_demo.py [--color]
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
COLOR = "--color" in sys.argv
rom = bytearray(0x10000)        # 64 KiB, MBC1 (MBC3 with a clock for the colour version)
labels, fixes = {}, []
pos = 0


def org(a):
    global pos
    pos = a


def db(*v):
    global pos
    for b in v:
        rom[pos] = b & 255
        pos += 1


def label(n):
    labels[n] = pos


def jr(op, n):
    db(op, 0)
    fixes.append((pos - 1, n, True))


def abs16(op, n):
    db(op, 0, 0)
    fixes.append((pos - 2, n, False))


ld_a = lambda v: db(0x3E, v)
out = lambda reg, v: (ld_a(v), db(0xE0, reg))
load = lambda reg: db(0xF0, reg)
store = lambda reg: db(0xE0, reg)
NZ, Z, NC, C, ALWAYS = 0x20, 0x28, 0x30, 0x38, 0x18
# variables in high memory
VBL, KEYS, CAMX, PX, PY, FRAME, TICKS, OLD, SPLITS = 0x90, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98

# interrupt vectors
org(0x40); abs16(0xC3, "vblank")
org(0x48); abs16(0xC3, "line")
org(0x50); abs16(0xC3, "timer")
org(0x100); db(0x00); abs16(0xC3, "main")
for i, ch in enumerate(b"COLOR DEMO" if COLOR else b"POCKET DEMO"):
    rom[0x134 + i] = ch
rom[0x147], rom[0x148] = 0x01, 0x01
if COLOR:
    rom[0x143], rom[0x147], rom[0x149] = 0xC0, 0x10, 0x02

org(0x150)
label("main")
db(0xF3, 0x31, 0xFE, 0xFF)                          # DI, LD SP
label("wait")
load(0x44); db(0xFE, 0x90); jr(NZ, "wait")          # wait for VBlank, then screen off
out(0x40, 0)
# tiles come from bank 2, the map from bank 3
ld_a(2); db(0xEA, 0x00, 0x20)
db(0x21, 0x00, 0x40, 0x11, 0x00, 0x80, 0x01, 0x00, 0x08); abs16(0xCD, "copy")
ld_a(3); db(0xEA, 0x00, 0x20)
db(0x21, 0x00, 0x40, 0x11, 0x00, 0x98, 0x01, 0x00, 0x08); abs16(0xCD, "copy")
if COLOR:
    out(0x4D, 1); db(0x10, 0x00)                    # double speed
    out(0x4F, 1)                                    # tile colours go to video bank 1
    db(0x21, 0x00, 0x48, 0x11, 0x00, 0x98, 0x01, 0x00, 0x08); abs16(0xCD, "copy")
    out(0x4F, 0)
    db(0x21, 0x00, 0x50)                            # palettes
    for index in (0x68, 0x6A):
        out(index, 0x80); db(0x06, 64)
        label(f"pal{index}"); db(0x2A); store(index + 1); db(0x05); jr(NZ, f"pal{index}")
    ld_a(0x0A); db(0xEA, 0x00, 0x00)                # opens the clock
# clear the sprite buffer at C000
db(0x21, 0x00, 0xC0, 0x06, 0xA0, 0xAF)
label("clr"); db(0x22, 0x05); jr(NZ, "clr")
# DMA routine to FF80
db(0x21); fixes.append((pos, "dma", False)); db(0, 0)
db(0x0E, 0x80, 0x06, 0x0A)
label("cpdma"); db(0x2A, 0xE2, 0x0C, 0x05); jr(NZ, "cpdma")
for r, v in ((VBL, 0), (CAMX, 0), (PX, 80), (PY, 72), (FRAME, 0), (TICKS, 0), (OLD, 0), (SPLITS, 0)):
    out(r, v)
for r, v in ((0x47, 0xE4), (0x48, 0xD0), (0x49, 0xE0), (0x42, 0), (0x43, 0), (0x4A, 128), (0x4B, 7),
             (0x45, 63), (0x41, 0x40), (0x06, 0), (0x07, 0x04), (0x26, 0x80), (0x25, 0xFF), (0x24, 0x77),
             (0x0F, 0), (0xFF, 0x07), (0x40, 0xF3)):
    out(r, v)
db(0xFB)

label("loop")
db(0x76, 0x00)
load(VBL); db(0xA7); jr(Z, "loop")
db(0xAF); store(VBL)
load(FRAME); db(0x3C); store(FRAME)
# read keys: low nibble = directions, high nibble = buttons, 1 = pressed
out(0x00, 0x20); load(0x00); load(0x00); db(0x2F, 0xE6, 0x0F, 0x47)
out(0x00, 0x10); load(0x00); load(0x00); db(0x2F, 0xE6, 0x0F, 0xCB, 0x37, 0xB0); store(KEYS)
out(0x00, 0x30)
# move: right and left scroll the world, up and down move the walker
load(KEYS); db(0xCB, 0x47); jr(Z, "nr"); load(CAMX); db(0x3C); store(CAMX); label("nr")
load(KEYS); db(0xCB, 0x4F); jr(Z, "nl"); load(CAMX); db(0x3D); store(CAMX); label("nl")
load(KEYS); db(0xCB, 0x57); jr(Z, "nu"); load(PY); db(0xFE, 20); jr(C, "nu"); db(0x3D); store(PY); label("nu")
load(KEYS); db(0xCB, 0x5F); jr(Z, "nd"); load(PY); db(0xFE, 130); jr(NC, "nd"); db(0x3C); store(PY); label("nd")
# A: one note per press
load(KEYS); db(0xE6, 0x10, 0x47); load(OLD); db(0xB8); jr(Z, "ns"); db(0x78); store(OLD); db(0xA7); jr(Z, "ns")
out(0x11, 0x80); out(0x12, 0xF3); out(0x13, 0xD6); out(0x14, 0x86)
label("ns")
# walker: a 2x1 metasprite, two animation frames while a direction is held
db(0x21, 0x00, 0xC0)
load(PY); db(0x22); load(PX); db(0x22)
load(KEYS); db(0xE6, 0x0F); jr(Z, "still")
load(FRAME); db(0xE6, 0x08, 0x0F, 0x0F, 0x0F, 0xE6, 0x01)
label("still"); db(0xC6, 0x10, 0x22, 0xAF, 0x22)
# a cloud sprite behind the background that drifts by itself, and one flipped beside it
load(FRAME); db(0x47)
ld_a(60); db(0x22, 0x78, 0x22); ld_a(0x12); db(0x22); ld_a(0x91 if COLOR else 0x90); db(0x22)
ld_a(60); db(0x22, 0x78, 0xC6, 0x08, 0x22); ld_a(0x12); db(0x22); ld_a(0xB1 if COLOR else 0xB0); db(0x22)
# status bar: show the frame counter as two hex digits in the window
load(FRAME); db(0x47, 0xCB, 0x37, 0xE6, 0x0F, 0xC6, 0x20, 0xEA, 0x0A, 0x9C)
db(0x78, 0xE6, 0x0F, 0xC6, 0x20, 0xEA, 0x0B, 0x9C)
if COLOR:
    db(0xAF, 0xEA, 0x00, 0x60, 0x3C, 0xEA, 0x00, 0x60)              # latch the clock
    db(0x11, 0x2C, 0x9C)
    for reg in (10, 9, 8):
        ld_a(reg); db(0xEA, 0x00, 0x40, 0xFA, 0x00, 0xA0); abs16(0xCD, "two")
abs16(0xC3, "loop")

if COLOR:
    # writes A as two digits to DE and leaves one place free
    label("two")
    db(0x06, 0x20)
    label("tens"); db(0xFE, 10); jr(C, "ones"); db(0xD6, 10, 0x04); jr(ALWAYS, "tens")
    label("ones"); db(0x4F, 0x78, 0x12, 0x13, 0x79, 0xC6, 0x20, 0x12, 0x13, 0x13, 0xC9)

label("copy")
db(0x2A, 0x12, 0x13, 0x0B, 0x78, 0xB1); jr(NZ, "copy"); db(0xC9)
label("dma")
db(0x3E, 0xC0, 0xE0, 0x46, 0x3E, 0x28, 0x3D, 0x20, 0xFD, 0xC9)

label("vblank")
db(0xF5, 0xC5, 0xD5, 0xE5, 0xCD, 0x80, 0xFF)
# hills scroll at half speed above line 63
load(CAMX); db(0xCB, 0x3F); store(0x43)
ld_a(1); store(VBL)
db(0xE1, 0xD1, 0xC1, 0xF1, 0xD9)
label("line")
db(0xF5)
label("hb"); load(0x41); db(0xE6, 0x03); jr(NZ, "hb")
load(CAMX); store(0x43)
load(SPLITS); db(0x3C); store(SPLITS)
db(0xF1, 0xD9)
label("timer")
db(0xF5); load(TICKS); db(0x3C); store(TICKS); db(0xF1, 0xD9)

# graphics, bank 2
tiles = {
    0x00: ["........"] * 8,
    0x01: ["########", "#oooooo#", "#oooooo#", "#oooooo#", "########", "oo#oooo#", "oo#oooo#", "oo#oooo#"],
    0x02: ["o.o..o.o", "oooooooo", "oooooooo", "####o###", "#o###o##", "##o###o#", "########", "########"],
    0x03: ["########", "###o####", "########", "#o####o#", "########", "####o###", "##o#####", "########"],
    0x04: ["...oo...", "..oooo..", ".oooooo.", "oooooooo", "oooooooo", "oooooooo", "oooooooo", "oooooooo"],
    0x05: ["oooooooo"] * 8,
    0x06: ["........", "..####..", ".#oooo#.", "#oo##oo#", "#oo##oo#", ".#oooo#.", "..####..", "........"],
    0x10: ["..####..", ".#oooo#.", ".#o##o#.", "..####..", ".######.", "#.####.#", "..#..#..", ".##..##."],
    0x11: ["..####..", ".#oooo#.", ".#o##o#.", "..####..", "########", "..####..", ".##..#..", "......##"],
    0x12: ["........", "..oo....", ".oooo.oo", "oooooooo", "oooooooo", ".ooooooo", "........", "........"],
    0x13: ["########"] + ["........"] * 7,
}
digits = ["757", "262", "717", "717", "557", "747", "747", "711", "757", "757", "757", "657", "747", "657", "747", "747"]
font = {"0": "75557", "1": "26227", "2": "71747", "3": "71717", "4": "55711", "5": "74717", "6": "74757", "7": "71111",
        "8": "75757", "9": "75717", "A": "75755", "B": "65656", "C": "74447", "D": "65556", "E": "74647", "F": "74644",
        "R": "65655", "M": "57755", "S": "74717", "O": "75557", "K": "55655", "P": "75744", "T": "72222",
        "L": "44447", ":": "02020"}
glyph = lambda c: ["........"] + ["." + format(int(r), "03b").replace("0", ".").replace("1", "#") + "...." for r in font[c]] + ["........"] * 2
for i, c in enumerate("0123456789ABCDEF"):
    tiles[0x20 + i] = glyph(c)
extra = {c: 0x30 + i for i, c in enumerate("RMSOKPTL:")}
for c, t in extra.items():
    tiles[t] = glyph(c)
for t, rows in tiles.items():
    org(2 * 0x4000 + t * 16)
    for r in rows:
        v = [".o+#".index(ch) for ch in r]
        db(sum((c & 1) << 7 - i for i, c in enumerate(v)), sum((c >> 1) << 7 - i for i, c in enumerate(v)))

# maps, bank 3: 9800 = world, 9C00 = status bar
world = [[0] * 32 for _ in range(32)]
for x in range(32):
    world[7][x] = 5
    if x % 8 in (2, 3, 4): world[6][x] = 5 if x % 8 == 3 else 4
    if x % 8 == 3: world[5][x] = 4
    world[14][x] = 2
    world[15][x] = world[16][x] = world[17][x] = 3
for x in (5, 6, 7, 18, 19, 27):
    world[11][x] = 1
for x in (6, 18, 24, 28):
    world[9][x] = 6
text = lambda s: [0 if c == " " else extra.get(c, 0x20 + "0123456789ABCDEF".find(c)) for c in s]
bar = [[0] * 32 for _ in range(32)]
bar[0] = [0x13] * 32
bar[0][1:6] = [0x13] * 5
bar[1][1:15] = (text("COLOR DEMO" if COLOR else "POCKET DEMO") + [0] * 14)[:14]
if COLOR:
    bar[1][14] = bar[1][17] = extra[":"]
bar[0] = (text(" ") + text("FRAME") + [0] * 32)[:32]
org(3 * 0x4000)
for grid in (world, bar):
    for row in grid:
        db(*row)

if COLOR:
    look = {1: 1, 2: 2, 3: 1, 4: 3, 5: 3, 6: 4}     # which palette each tile uses
    org(3 * 0x4000 + 0x800)
    for row in world:
        db(*[look.get(t, 0) for t in row])
    db(*[5] * 1024)
    sky, dark = (140, 206, 255), (24, 32, 56)
    palettes = [[sky, (255, 255, 255), (90, 160, 230), dark],
                [sky, (232, 150, 90), (200, 110, 60), (140, 66, 34)],
                [sky, (104, 208, 72), (60, 160, 50), (140, 66, 34)],
                [sky, (120, 200, 150), (80, 170, 120), (40, 110, 90)],
                [sky, (255, 224, 64), (230, 170, 30), (170, 90, 10)],
                [(40, 48, 96), (90, 100, 160), (255, 220, 90), (255, 255, 255)]] + [[sky] * 4] * 2
    palettes += [[sky, (255, 214, 170), (240, 80, 60), (190, 30, 50)],
                 [sky, (255, 255, 255), (230, 240, 255), (200, 220, 250)]] + [[sky] * 4] * 6
    org(3 * 0x4000 + 0x1000)
    for p in palettes:
        for r, g, b in p:
            v = r >> 3 | g >> 3 << 5 | b >> 3 << 10
            db(v & 255, v >> 8)

for at, name, rel in fixes:
    if rel:
        d = labels[name] - at - 1
        assert -128 <= d < 128, name
        rom[at] = d & 255
    else:
        rom[at], rom[at + 1] = labels[name] & 255, labels[name] >> 8
total = 0
for b in rom[0x134:0x14D]:
    total = total - b - 1 & 255
rom[0x14D] = total
target = "demo_color.gbc" if COLOR else "demo.gb"
(ROOT / target).write_bytes(rom)
print(target + " written")
