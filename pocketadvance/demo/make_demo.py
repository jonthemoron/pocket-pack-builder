"""Builds demo.gba, a small original game: run with the arrows, jump with A and catch the turning stars.
It uses what real games use: scrolling layers, turning sprites, a sky coloured line by line, see-through clouds,
sound and a saved best score. Needs Zig. Usage: python make_demo.py path/to/zig
"""
import math
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ZIG = sys.argv[1]
FONT = {"0": "75557", "1": "26227", "2": "71747", "3": "71717", "4": "55711", "5": "74717", "6": "74757", "7": "71111",
        "8": "75757", "9": "75717", "A": "75755", "B": "65656", "C": "74447", "D": "65556", "E": "74647", "F": "74644",
        "G": "74557", "H": "55755", "I": "72227", "J": "11157", "K": "55655", "L": "44447", "M": "57755", "N": "65555",
        "O": "75557", "P": "75744", "Q": "75571", "R": "65655", "S": "74717", "T": "72222", "U": "55557", "V": "55552",
        "W": "55775", "X": "55255", "Y": "55222", "Z": "71247", ":": "02020", "!": "22202", "-": "00700"}
tiles, seen = [], {}


def tile(rows):
    """rows: 8 lists of 8 colour numbers"""
    key = tuple(v for r in rows for v in r)
    if key not in seen:
        seen[key] = len(tiles)
        tiles.append(key)
    return seen[key]


def glyph(c):
    rows = [[0] * 8 for _ in range(8)]
    for y, from_row in enumerate((0, 1, 1, 2, 3, 3, 4)):
        bits = int(FONT[c][from_row])
        for x in range(6):
            if bits >> 2 - x // 2 & 1:
                rows[y][x + 1] = 1
    for y in range(7, 0, -1):           # a shadow, so the text can be read on every background
        for x in range(7, 0, -1):
            if rows[y][x] == 0 and rows[y - 1][x - 1] == 1:
                rows[y][x] = 2
    return rows


tile([[0] * 8] * 8)
letters = [0] * 128
for ch in FONT:
    letters[ord(ch)] = tile(glyph(ch))


def layer(width, pixel, palette):
    """A map of width x 32 tiles made from pixel(x, y)."""
    out = []
    for block in range(width // 32):
        for ty in range(32):
            for tx in range(block * 32, block * 32 + 32):
                out.append(tile([[pixel(tx * 8 + x, ty * 8 + y) if ty < 20 else 0 for x in range(8)] for y in range(8)]) | palette << 12)
    return out


def wave(x, *parts):
    return sum(a * math.sin(2 * math.pi * n * x / 256 + p) for a, n, p in parts)


def cloud(x, y):
    for cx, cy, r in ((40, 34, 13), (56, 30, 17), (74, 35, 12), (170, 56, 10), (184, 52, 14), (199, 57, 9)):
        if (x - cx) ** 2 + (1.5 * (y - cy)) ** 2 < r * r and y < cy + 5:
            return 1 if y < cy - 2 else 2
    return 0


def hills(x, y):
    far, near = 88 + wave(x, (9, 2, 0), (6, 5, 1)), 112 + wave(x, (8, 3, 2), (4, 7, 0))
    if y >= near:
        return 4 if y < near + 2 else 3
    return 0 if y < far else 2 if y < far + 2 else 1


PLATFORMS = [(6, 11, 13), (15, 19, 10), (24, 30, 13), (33, 36, 9), (40, 46, 12), (50, 54, 9), (57, 61, 13)]


def ground(x, y):
    tx, ty = x // 8, y // 8
    if ty >= 17:
        if y < 138 + (x * 7 // 3 & 1):
            return 1
        if y < 141 + (x * 5 // 4 % 3 == 0):
            return 2
        return 4 if (x * 13 + y * 29) % 37 < 2 else 3
    for a, b, row in PLATFORMS:
        if a <= tx < b and ty == row:
            edge = x == a * 8 or x == b * 8 - 1
            line = y % 8
            return 0 if edge and line in (0, 7) else 5 if line < 2 else 6 if line < 6 and x % 8 != 7 else 7
    return 0


maps = {"CLOUDS": layer(32, cloud, 1), "HILLS": layer(32, hills, 2), "GROUND": layer(64, ground, 3)}

HERO = """
................
.....######.....
...##oooooo##...
..#oooooooooo#..
.#oo++oooooooo#.
.#o++ooooooooo#.
#oo+ooo#oo#oooo#
#oooooo#oo#oooo#
#oooooo#oo#oooo#
#ooooooooooooxx#
#oooo=oooo=ooxx#
#ooooo====ooxxx#
.#oooooooooxxx#.
.#xoooooxxxxxx#.
..###xxxxxx###..
.....######....."""
STAR = """
.......##.......
.......##.......
......#oo#......
......#oo#......
.....#oooo#.....
######o++o######
#ooooo++++oooox#
.#ooo++++++oox#.
..#ooo++++oox#..
...#ooo++oox#...
...#oooooooo#...
..#oooooooooo#..
..#oooo##xxoo#..
.#ooo##..##xxx#.
.#o##......##x#.
.##..........##."""


def sprite(art):
    rows = [["." "#o+x=".index(c) for c in r] for r in art.strip().splitlines()]
    assert len(rows) == 16 and all(len(r) == 16 for r in rows), [len(r) for r in rows]
    return [v for ty in (0, 8) for tx in (0, 8) for y in range(8) for v in rows[ty + y][tx:tx + 8]]


def words(values):
    return [sum(v << 4 * i for i, v in enumerate(values[k:k + 8])) for k in range(0, len(values), 8)]


def rgb(*colors):
    return [(c >> 19 & 31) | (c >> 11 & 31) << 5 | (c >> 3 & 31) << 10 for c in colors] + [0] * (16 - len(colors))


def sky(top, bottom):
    out = []
    for y in range(160):
        t = min(1, y / 118)
        c = [round((top >> s & 255) + ((bottom >> s & 255) - (top >> s & 255)) * t) for s in (16, 8, 0)]
        out += rgb(c[0] << 16 | c[1] << 8 | c[2])[:1]
    return out


palettes = {
    "DAY": rgb(0, 0xFFFFFF, 0x183048) + rgb(0, 0xFFFFFF, 0xD8E8F8) + rgb(0, 0x78B8A8, 0x98D0B8, 0x489868, 0x68B878)
    + rgb(0, 0x88E058, 0x48A038, 0xA86840, 0x885030, 0xF8D878, 0xD09048, 0x885028),
    "NIGHT": rgb(0, 0xFFF8C0, 0x100828) + rgb(0, 0x8080B8, 0x606098) + rgb(0, 0x383870, 0x485090, 0x202850, 0x304070)
    + rgb(0, 0x388878, 0x205858, 0x483058, 0x382048, 0x9888C8, 0x605090, 0x382860),
}
sprite_colors = rgb(0, 0x203040, 0x40C8E8, 0xE8FFFF, 0x2088B8, 0x103048) + rgb(0, 0x805008, 0xF8C820, 0xFFF8B0, 0xE09010, 0)

# two bars of an original tune: note numbers, 0 is a pause
TUNE = [72, 0, 76, 79, 0, 76, 72, 0, 74, 0, 77, 81, 0, 77, 74, 0, 71, 0, 74, 79, 0, 74, 71, 0, 72, 76, 79, 84, 0, 79, 76, 0]
BASS = [48, 0, 0, 48, 0, 0, 55, 0, 50, 0, 0, 50, 0, 0, 57, 0, 43, 0, 0, 43, 0, 0, 50, 0, 48, 0, 0, 48, 0, 0, 52, 0]
freq = lambda n, octave: 0 if n == 0 else 2048 - round(131072 / (440 * 2 ** ((n + octave - 69) / 12)))


def array(kind, name, values):
    return f"static const {kind} {name}[{len(values)}] = {{{','.join(map(str, values))}}};\n"


out = array("u32", "TILES", [w for t in tiles for w in words(t)])
out += array("u32", "SPRITES", words(sprite(HERO)) + words(sprite(STAR)))
for n, m in maps.items():
    out += array("u16", n, m)
for n, p in palettes.items():
    out += array("u16", n, p)
out += array("u16", "SPRITE_COLORS", sprite_colors)
out += array("u16", "SKY_DAY", sky(0x3890F0, 0xC8F0F8)) + array("u16", "SKY_NIGHT", sky(0x080828, 0x584080))
out += array("u16", "LETTERS", letters)
out += array("short", "SINE", [round(256 * math.sin(2 * math.pi * i / 256)) for i in range(256)])
out += array("u8", "PLATFORMS", [v for p in PLATFORMS for v in p])
out += array("u16", "TUNE", [freq(n, 0) for n in TUNE]) + array("u16", "BASS", [freq(n, 12) for n in BASS])
(HERE / "art.h").write_text(out)

elf = HERE / "demo.elf"
subprocess.run([ZIG, "cc", "-target", "thumb-freestanding-eabi", "-mcpu=arm7tdmi", "-O2", "-ffreestanding", "-fno-builtin",
                "-nostdlib", "-fno-sanitize=all", "-Wl,-T," + (HERE / "demo.ld").as_posix(), "-o", str(elf), str(HERE / "demo.c")], check=True)
subprocess.run([ZIG, "objcopy", "-O", "binary", str(elf), str(HERE / "demo.gba")], check=True)
elf.unlink()
(HERE / "art.h").unlink()
rom = bytearray((HERE / "demo.gba").read_bytes())
rom[0xA0:0xAC] = b"STAR CATCH".ljust(12, b"\0")
rom[0xAC:0xB2] = b"ZZZE00"
rom[0xB2] = 0x96
rom[0xBD] = -(sum(rom[0xA0:0xBD]) + 0x19) & 255
rom += b"\xff" * (-len(rom) % 0x8000)
(HERE / "demo.gba").write_bytes(rom)
print(f"demo.gba: {len(rom) // 1024} KB, {len(tiles)} tiles")
