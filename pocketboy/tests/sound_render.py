"""Turns what tests/sound_record.lua noted down into sound files, to hear how close the pack comes to a Game Boy.

    python tests/sound_render.py WORK PACK [ASSETS] [--ffmpeg PATH] [--jitter MS]

WORK has writes.txt and played.txt from sound_record.lua. It writes:
  WORK/gameboy.wav   the sound chip worked out exactly from the game's writes, as a real Game Boy plays it
  WORK/pack.wav      the sounds the pack played, mixed the way Minecraft does, each started up to JITTER ms late
Sounds named block.note_block.* (older versions of the pack) are taken from Minecraft's own files in ASSETS
(an "assets" folder of a Minecraft launcher, with indexes/ and objects/).
"""
import argparse
import json
import math
import random
import subprocess
import wave
from pathlib import Path

RATE = 44100
TICK = 3 * 70224 / 4194304      # three Game Boy frames


def write_wav(path, samples, scale=0.8):
    peak = max(1e-9, max(abs(v) for v in samples))
    data = bytearray()
    for v in samples:
        data += int(max(-32767, min(32767, v / peak * scale * 32767))).to_bytes(2, "little", signed=True)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(bytes(data))


def gameboy(writes, length):
    """A Game Boy sound chip, run from the logged register writes."""
    reg = {a: 0 for a in range(0xFF10, 0xFF40)}
    ch = [dict(on=False, vol=0, env=0, len=0, phase=0.0, timer=0, lfsr=0x7FFF, acc=0.0) for _ in range(4)]
    sweep = dict(x=0, timer=0, on=False)
    out = [0.0] * int(length * RATE)
    seq_step, seq_acc = 0, 0.0
    duty = [[0, 0, 0, 0, 0, 0, 0, 1], [1, 0, 0, 0, 0, 0, 0, 1], [1, 0, 0, 0, 0, 1, 1, 1], [0, 1, 1, 1, 1, 1, 1, 0]]
    hp, cap = 0.0, 0.999958 ** (4194304 / RATE)
    i = 0

    def trigger(c):
        k = ch[c]
        k["on"] = True
        if c == 2:
            k["len"] = k["len"] or 256
            k["phase"] = 0.0
            return
        k["len"] = k["len"] or 64
        e = reg[0xFF12 + c * 5] if c < 2 else reg[0xFF21]
        k["vol"], k["env"] = e >> 4, e & 7
        if c == 3:
            k["lfsr"] = 0x7FFF
        if c == 0:
            sweep["x"] = (reg[0xFF14] & 7) << 8 | reg[0xFF13]
            per, sh = reg[0xFF10] >> 4 & 7, reg[0xFF10] & 7
            sweep["timer"], sweep["on"] = per or 8, bool(per or sh)

    def write(a, v):
        reg[a] = v
        if a in (0xFF11, 0xFF16, 0xFF20):
            ch[(a - 0xFF11) // 5]["len"] = 64 - (v & 63)
        elif a == 0xFF1B:
            ch[2]["len"] = 256 - v
        elif a in (0xFF14, 0xFF19, 0xFF1E, 0xFF23) and v & 128:
            trigger((a - 0xFF14) // 5)
        if a == 0xFF26 and not v & 128:
            for k in ch:
                k["on"] = False

    def dac(c):
        return reg[0xFF1A] & 128 if c == 2 else (reg[0xFF12 + c * 5] if c < 2 else reg[0xFF21]) & 0xF8

    for when, a, v in writes:
        stop = min(len(out), int(when * RATE))
        while i < stop:
            seq_acc += 512 / RATE
            while seq_acc >= 1:                     # frame sequencer, 512 times a second
                seq_acc -= 1
                seq_step = (seq_step + 1) % 8
                if seq_step % 2 == 0:               # length, 256 Hz
                    for c, k in enumerate(ch):
                        en = reg[0xFF14 + c * 5] & 64 if c < 3 else reg[0xFF23] & 64
                        if en and k["len"] > 0:
                            k["len"] -= 1
                            if k["len"] == 0:
                                k["on"] = False
                if seq_step in (2, 6) and sweep["on"]:  # sweep, 128 Hz
                    sweep["timer"] -= 1
                    if sweep["timer"] <= 0:
                        per, sh = reg[0xFF10] >> 4 & 7, reg[0xFF10] & 7
                        sweep["timer"] = per or 8
                        if per:
                            d = sweep["x"] >> sh
                            x = sweep["x"] - d if reg[0xFF10] & 8 else sweep["x"] + d
                            if x > 2047:
                                ch[0]["on"] = False
                            elif sh:
                                sweep["x"] = x
                                reg[0xFF13], reg[0xFF14] = x & 255, reg[0xFF14] & 0xF8 | x >> 8
                if seq_step == 7:                   # volume envelopes, 64 Hz
                    for c in (0, 1, 3):
                        k = ch[c]
                        e = reg[0xFF12 + c * 5] if c < 2 else reg[0xFF21]
                        if e & 7:
                            k["env"] -= 1
                            if k["env"] <= 0:
                                k["env"] = e & 7
                                if e & 8 and k["vol"] < 15:
                                    k["vol"] += 1
                                elif not e & 8 and k["vol"] > 0:
                                    k["vol"] -= 1
            left = right = 0.0
            for c, k in enumerate(ch):
                if not dac(c):
                    continue
                level = 0.0
                if k["on"]:
                    if c < 2:
                        base = 0xFF10 + c * 5
                        x = (reg[base + 4] & 7) << 8 | reg[base + 3]
                        f = 131072 / (2048 - x)
                        pattern = duty[reg[base + 1] >> 6]
                        total = 0
                        for s in range(4):          # a little oversampling
                            total += pattern[int((k["phase"] + f / RATE * s / 4) % 1 * 8)]
                        k["phase"] = (k["phase"] + f / RATE) % 1
                        level = total / 4 * k["vol"]
                    elif c == 2:
                        x = (reg[0xFF1E] & 7) << 8 | reg[0xFF1D]
                        f = 65536 / (2048 - x)
                        n = int(k["phase"] * 32) % 32
                        b = reg[0xFF30 + n // 2]
                        s = b >> 4 if n % 2 == 0 else b & 15
                        shift = reg[0xFF1C] >> 5 & 3
                        level = (s >> (shift - 1)) if shift else 0
                        k["phase"] = (k["phase"] + f / RATE) % 1
                    else:
                        nr = reg[0xFF22]
                        div = nr & 7
                        clock = 524288 / (div or 0.5) / 2 ** ((nr >> 4) + 1)
                        k["acc"] += clock / RATE
                        total, count = 0, 0
                        while k["acc"] >= 1:
                            k["acc"] -= 1
                            bit = (k["lfsr"] ^ k["lfsr"] >> 1) & 1
                            k["lfsr"] = k["lfsr"] >> 1 | bit << 14
                            if nr & 8:
                                k["lfsr"] = k["lfsr"] & ~0x40 | bit << 6
                            total += 0 if k["lfsr"] & 1 else 1
                            count += 1
                        k["last"] = total / count if count else k.get("last", 0)
                        level = k["last"] * k["vol"]
                analog = level / 7.5 - 1
                if reg[0xFF25] & (1 << c):
                    right += analog
                if reg[0xFF25] & (16 << c):
                    left += analog
            m = reg[0xFF24]
            mixed = (left * ((m >> 4 & 7) + 1) + right * ((m & 7) + 1)) / 16
            if not reg[0xFF26] & 128:
                mixed = 0.0
            o = mixed - hp
            hp = mixed - o * cap
            out[i] = o
            i += 1
        if a is not None:
            write(a, v)
    return out


def load_sound(file, ffmpeg, cache):
    if file not in cache:
        raw = subprocess.run([ffmpeg, "-v", "error", "-i", str(file), "-f", "s16le", "-ac", "1", "-ar", str(RATE), "-"],
                             capture_output=True, check=True).stdout
        cache[file] = [int.from_bytes(raw[j:j + 2], "little", signed=True) / 32768 for j in range(0, len(raw), 2)]
    return cache[file]


def minecraft(played, pack, assets, ffmpeg, length, jitter, offset):
    """Mixes the played sounds like Minecraft: each one resampled by its pitch and scaled by its volume."""
    events = json.loads((pack / "assets/minecraft/sounds.json").read_text(encoding="utf-8"))
    objects = None
    if assets:
        index = sorted((assets / "indexes").glob("*.json"), key=lambda f: f.stat().st_mtime)[-1]
        objects = json.loads(index.read_text(encoding="utf-8"))["objects"]
    rnd, cache = random.Random(1), {}
    out = [0.0] * int(length * RATE)
    for tick, name, volume, pitch in played:
        if name.startswith("minecraft:") or "." in name and name.split(".")[0] == "block":
            short = name.split(".")[-1]
            short = {"basedrum": "bd"}.get(short, short)
            h = objects[f"minecraft/sounds/note/{short}.ogg"]["hash"]
            file = assets / "objects" / h[:2] / h
        else:
            choice = rnd.choice(events[name]["sounds"])
            file = pack / "assets/minecraft/sounds" / (choice["name"] + ".ogg")
        data = load_sound(file, ffmpeg, cache)
        start = int((tick * TICK + offset + rnd.uniform(0, jitter / 1000)) * RATE)
        pos = 0.0
        j = start
        while j < len(out) and pos < len(data) - 1:
            if j >= 0:
                k = int(pos)
                f = pos - k
                out[j] += (data[k] * (1 - f) + data[k + 1] * f) * volume
            pos += pitch
            j += 1
    return out


def main():
    p = argparse.ArgumentParser()
    p.add_argument("work", type=Path)
    p.add_argument("pack", type=Path)
    p.add_argument("assets", type=Path, nargs="?")
    p.add_argument("--ffmpeg", default="ffmpeg")
    p.add_argument("--jitter", type=float, default=10)
    p.add_argument("--only", choices=["gameboy", "pack"])
    a = p.parse_args()
    writes = []
    for line in (a.work / "writes.txt").read_text().split():
        writes.append(line)
    writes = [(float(writes[i]), int(writes[i + 1]), int(writes[i + 2])) for i in range(0, len(writes), 3)]
    played = []
    for line in (a.work / "played.txt").read_text().splitlines():
        t, n, v, pi = line.split()
        played.append((int(t), n, float(v), float(pi)))
    length = max(writes[-1][0], played[-1][0] * TICK) + 1
    # Line up the ticks with the time of the game: the first sound was played a few ticks after its note started.
    starts = [t for t, a_, v in writes if a_ in (0xFF14, 0xFF19, 0xFF1E, 0xFF23) and v & 128]
    first = played[0][0]
    late = min(range(1, 8), key=lambda k: min(abs(t - (first - k) * TICK) for t in starts))
    offset = -late * TICK + TICK
    if a.only != "pack":
        write_wav(a.work / "gameboy.wav", gameboy(writes + [(length, None, None)], length))
    if a.only != "gameboy":
        write_wav(a.work / "pack.wav", minecraft(played, a.pack, a.assets, a.ffmpeg, length, a.jitter, offset))
    print("written to", a.work)


if __name__ == "__main__":
    main()
