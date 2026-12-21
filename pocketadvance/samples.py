"""Finds the instrument samples of games that use Nintendo's music engine (often called "Sappy" or MP2000), which
most Game Boy Advance games do.

The engine keeps instruments in tables of 12 bytes: a type, a few settings and a pointer to a sample. A sample starts
with 16 bytes: type 0, 0x4000 if it loops, its rate times 1024, where the loop starts and its length, then one signed
byte per step. find() looks for table entries that point at such samples.
"""
import math
import re
import struct

ROM = 0x08000000
# type byte of an instrument that plays a sample: 0x00, with fixed pitch 0x08, reversed 0x10 / 0x18
# (all of it is a lookahead, so that a match at an odd address doesn't hide the entry behind it)
ENTRY = re.compile(rb"(?=[\x00\x08\x10\x18][\x00-\x7f][\x00-\xff]{5}[\x08\x09])", re.S)


def engine(rom):
    """True if the game has the music engine: its code holds the engine's mark "Smsh"."""
    return b"Smsh" in rom


def header(rom, at):
    if at < 0 or at + 16 > len(rom):
        return None
    kind, status, freq, loop, size = struct.unpack_from("<HHIII", rom, at)
    if kind != 0 or status not in (0, 0x4000):
        return None
    if not 2000 * 1024 <= freq <= 48000 * 1024 or not 16 <= size <= 0x400000 or loop > size:
        return None
    if at + 16 + size > len(rom):
        return None
    return {"address": ROM + at, "rate": freq / 1024, "loops": status == 0x4000, "loop": loop, "size": size}


def find(rom):
    """The samples of the game, by address in the console's memory, sorted."""
    found = {}
    pointers = {}
    for m in ENTRY.finditer(rom):
        at = m.start()
        if at % 4:
            continue
        p = struct.unpack_from("<I", rom, at + 4)[0] - ROM
        pointers[p] = pointers.get(p, 0) + 1
    for p in pointers:
        if p in found or p % 4:
            continue
        h = header(rom, p)
        if h:
            found[p] = h
    return [found[p] for p in sorted(found)]


def pcm(rom, s):
    """The steps of a sample, from -1 to 1."""
    at = s["address"] - ROM + 16
    raw = rom[at:at + s["size"]]
    return [(b - 256 if b > 127 else b) / 128 for b in raw]


# ---------------------------------------------------------------- sound files for Minecraft
# Minecraft plays a sound at most twice as fast or half as fast. Each file is written three times, saying that its
# rate is a quarter, once or four times the real one: together they reach three octaves up and down.
VERSIONS = (0.25, 1, 4)
TICK = 0.05                     # seconds
PIECE, FADE = 0.10, 0.02        # a piece of a loop, and how long it fades in and out


def _fade(x, rate, start, end):
    """Fades in over `start` seconds and out over `end` seconds, along a quarter sine."""
    n = len(x)
    a, b = max(1, int(start * rate)), max(1, int(end * rate))
    out = list(x)
    for i in range(min(a, n)):
        out[i] *= math.sin(1.5707963 * (i + 0.5) / a)
    for i in range(min(b, n)):
        out[n - 1 - i] *= math.sin(1.5707963 * (i + 0.5) / b)
    return out


def clips(s, x):
    """The pieces of sample s (steps x): yields (name, steps, rate factor or None for every version).

    head: the sample from its start, played once when a note starts. With a loop it ends shortly after the loop starts.
    Pieces of the loop: while the note is held, one is played every tick, chosen by where the engine is in the loop.
    They are cut differently for each version, so that each lasts about PIECE seconds however fast it is played."""
    rate = s["rate"]
    if not s["loops"]:
        yield "h", _fade(x, rate, 0.0005, 0.003), None
        return
    loop = x[s["loop"]:]
    n = len(loop)
    extra = int(0.04 * rate)
    head = x[:s["loop"]] + [loop[i % n] for i in range(extra)]
    yield "h", _fade(head, rate, 0.0005, 0.025), None
    for v, f in enumerate(VERSIONS):
        hop = max(1, int(TICK * rate * f + 0.5))         # main.lua works these out the same way
        length = max(2, int(PIECE * rate * f + 0.5))
        count = 1 if n <= hop else -(-n // hop)
        for k in range(count):
            piece = [loop[(k * hop + i) % n] for i in range(length)]
            yield f"p{k}_{v}", _fade(piece, rate * f, FADE, FADE), f


def make_sounds(rom, game, put):
    """Makes the sound files of a game. put(path, bytes) stores a file of the pack. Returns (sounds.json entries,
    Lua table text). game is the number of the game in the pack."""
    import vorbis
    events, lines = {}, []
    for i, s in enumerate(find(rom)):
        x = pcm(rom, s)
        for name, steps, factor in clips(s, x):
            data = vorbis.encode(steps)
            for v, f in enumerate(VERSIONS):
                if factor is not None and factor != f:
                    continue
                key = f"{name}_{v}" if factor is None else name
                file = f"pocketadvance/g{game}/{i}{key}"
                put(f"assets/minecraft/sounds/{file}.ogg", vorbis.ogg(data, max(1, round(s["rate"] * f))))
                events[f"pocketadvance.g{game}.{i}{key}"] = {"sounds": [{"name": file, "preload": True}]}
        lines.append(f"    [0x{s['address']:08x}] = {{ n = {i}, rate = {s['rate']}, size = {s['size']}"
                     + (f", loop = {s['loop']}" if s["loops"] else "") + " },")
    table = "{\n" + "\n".join(lines) + "\n}"
    return events, table
