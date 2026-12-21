"""Makes the instrument sounds of the pack: short pieces of the Game Boy's own tones and noise.

The wave channel plays a shape that each game chooses, so for it there are pure tones, which main.lua adds up
into that shape.

    python tools/gen_sounds.py [path to ffmpeg]

Needs ffmpeg with libvorbis. Writes pack/assets/minecraft/sounds/pocketboy/*.ogg, pack/assets/minecraft/sounds.json
and pack/assets/pocketboy/holdmyitems/sounds.lua, which tells main.lua what there is.

main.lua plays one piece per channel 20 times a second while a note lasts. Each piece is 70 ms long and fades in and
out over 20 ms, so the pieces blend into one long note. Minecraft changes the pitch by playing a piece faster or
slower, which also changes its length, so there is a piece every quarter octave and the pitch changes by 9 % at most.
"""
import json
import math
import random
import shutil
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OGG = ROOT / "pack/assets/minecraft/sounds/pocketboy"
RATE = 44100
PIECE, FADE = 0.070, 0.020          # seconds
LOUD = 0.25                         # a full swing of one channel; four channels together stay below 1

TONE_BASE, TONE_STEPS = 32.703, 32  # quarter octaves from C1 (32.7 Hz) up to 7 kHz
NOISE_BASE, NOISE_STEPS = 1024, 19  # half octaves of the noise clock, 1 kHz to 512 kHz
HIT_BASE, HIT_STEPS = 1024, 10      # whole octaves for drum hits
# Size of the pure tones (1 = a channel's full swing). The lowest tone of a square wave is 4 / pi = 1.27.
SINE = 1.5
HIT_LENGTHS = [0.020, 0.030, 0.045, 0.070, 0.100, 0.150, 0.220]

# 8 steps of the pulse channels: 12.5 %, 25 %, 50 % and 75 % (75 % sounds like 25 %, so it uses the same pieces)
DUTIES = [[0, 0, 0, 0, 0, 0, 0, 1], [1, 0, 0, 0, 0, 0, 0, 1], [1, 0, 0, 0, 0, 1, 1, 1]]


def harmonics(steps, count):
    """Fourier coefficients (cos, sin) of a stepped wave with len(steps) equal steps, harmonics 1..count."""
    n, out = len(steps), []
    mean = sum(steps) / n
    for h in range(1, count + 1):
        a = b = 0.0
        for i, v in enumerate(steps):
            # integral of cos/sin(2 pi h x) over the step [i/n, (i+1)/n]
            x0, x1 = 2 * math.pi * h * i / n, 2 * math.pi * h * (i + 1) / n
            a += (v - mean) * (math.sin(x1) - math.sin(x0)) / (math.pi * h)
            b += (v - mean) * (math.cos(x0) - math.cos(x1)) / (math.pi * h)
        out.append((a, b))
    return out


COS = [math.cos(2 * math.pi * i / 2048) for i in range(2048)]
SIN = [math.sin(2 * math.pi * i / 2048) for i in range(2048)]


def tone(coef, freq):
    """One piece of a stepped wave at freq, without anything above what the ear hears at the highest pitch."""
    top = min(len(coef), int(RATE / 2 / 1.1 / freq))
    size = len(COS)
    table = [0.0] * size
    for h in range(top):
        a, b = coef[h]
        if abs(a) + abs(b) < 1e-6:
            continue
        n = h + 1
        for i in range(size):
            j = n * i % size
            table[i] += a * COS[j] + b * SIN[j]
    out, phase = [], 0.0
    for _ in range(round(PIECE * RATE)):
        p = phase * size
        i = int(p)
        f = p - i
        out.append((table[i % size] * (1 - f) + table[(i + 1) % size] * f) * 2)
        phase = (phase + freq / RATE) % 1
    return out


def noise(clock, short, length, seed):
    """The noise channel: a shift register clocked at `clock` Hz, averaged over each output sample."""
    state = (0x7FFF if not seed else random.Random(seed).randrange(1, 0x7FFF))
    out, t, step = [], 0.0, clock / RATE
    for _ in range(round(length * RATE)):
        t += step
        total, count = 0.0, 0
        while t >= 1:
            bit = (state ^ state >> 1) & 1
            state = state >> 1 | bit << 14
            if short:
                state = state & ~0x40 | bit << 6
            total += 1 - (state & 1) * 2
            count += 1
            t -= 1
        level = total / count if count else (out[-1] if out else 1.0)
        out.append(level)
    mean = sum(out) / len(out)
    return [v - mean for v in out]


def fade(samples, attack, release):
    """Fades in and out along a quarter sine, so two pieces that overlap keep the same loudness on average."""
    n, a, r = len(samples), round(attack * RATE), round(release * RATE)
    return [v * math.sin(math.pi / 2 * min(1, (i + 1) / a if a else 1, (n - i) / r if r else 1)) for i, v in enumerate(samples)]


def hit(samples, length):
    """A drum: noise whose volume falls to nothing over `length`. Like on a Game Boy, the noise only goes up from
    silence, so each hit also pushes the speaker out once, which gives drums their thump. The same filter as in the
    console takes that push away again afterwards."""
    n, tail = round(length * RATE), round(0.05 * RATE)
    keep = 0.999958 ** (4194304 / RATE)
    out, last_in, last_out = [], 0.0, 0.0
    for i in range(n + tail):
        level = (samples[i] + 1) * max(0.0, 1 - i / n) if i < n else 0.0     # 0 to 2, like a channel from silence
        o = level - last_in + keep * last_out
        last_in, last_out = level, o
        out.append(o)
    return fade(out, 0.0005, 0.02)


def write(name, samples, folder):
    # 1 is the full swing of a Game Boy channel at its loudest, like the pulse channels at volume 15
    data = bytearray()
    for v in samples:
        data += int(round(max(-1.0, min(1.0, v * LOUD)) * 32767)).to_bytes(2, "little", signed=True)
    with wave.open(str(folder / f"{name}.wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(bytes(data))


def main():
    ffmpeg = sys.argv[1] if len(sys.argv) > 1 else shutil.which("ffmpeg")
    if not ffmpeg:
        sys.exit("ffmpeg is needed: python tools/gen_sounds.py path/to/ffmpeg")
    if OGG.exists():
        shutil.rmtree(OGG)
    OGG.mkdir(parents=True)
    events = {}
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)

        def make(event, *variants):
            files = []
            for i, samples in enumerate(variants):
                name = event + (f"_{i}" if len(variants) > 1 else "")
                write(name, samples, tmp)
                files.append({"name": f"pocketboy/{name}", "preload": True})
            events[f"pocketboy.{event}"] = {"sounds": files}

        for d, steps in enumerate(DUTIES):
            coef = harmonics(steps, 700)
            for k in range(TONE_STEPS):
                make(f"d{d}_{k}", fade(tone(coef, TONE_BASE * 2 ** (k / 4)), FADE, FADE))
        # pure tones for the wave channel: main.lua adds them up into the shape the game chose
        for k in range(TONE_STEPS):
            make(f"s_{k}", fade(tone([(0.0, SINE / 2)], TONE_BASE * 2 ** (k / 4)), FADE, FADE))
        for k in range(NOISE_STEPS):
            clock = NOISE_BASE * 2 ** (k / 2)
            # three versions of the long noise, so that repeating pieces don't make a pattern
            make(f"n15_{k}", *[fade(noise(clock, False, PIECE, s), FADE, FADE) for s in (0, 1, 2)])
            make(f"n7_{k}", fade(noise(clock, True, PIECE, 0), FADE, FADE))
        for j in range(HIT_STEPS):
            clock = HIT_BASE * 2 ** j
            long15, long7 = noise(clock, False, max(HIT_LENGTHS) + 0.06, 3), noise(clock, True, max(HIT_LENGTHS) + 0.06, 0)
            for b, length in enumerate(HIT_LENGTHS):
                make(f"h15_{j}_{b}", hit(long15, length))
                make(f"h7_{j}_{b}", hit(long7, length))

        wavs = sorted(tmp.glob("*.wav"))
        for i in range(0, len(wavs), 40):
            for f in wavs[i:i + 40]:
                subprocess.run([ffmpeg, "-v", "error", "-y", "-i", str(f), "-c:a", "libvorbis", "-q:a", "4",
                                "-map_metadata", "-1", str(OGG / (f.stem + ".ogg"))], check=True)

    (ROOT / "pack/assets/minecraft/sounds.json").write_text(json.dumps(events, indent=1) + "\n", encoding="utf-8")
    lines = ["-- made by tools/gen_sounds.py: which instrument sounds the pack has",
             "shared.pocketboy_sounds = {",
             f"    tone = {{ base = {TONE_BASE}, steps = {TONE_STEPS} }},     -- a piece every quarter octave",
             f"    noise = {{ base = {NOISE_BASE}, steps = {NOISE_STEPS} }},   -- every half octave of the noise clock",
             f"    hit = {{ base = {HIT_BASE}, steps = {HIT_STEPS}, lengths = {{ {', '.join(str(v) for v in HIT_LENGTHS)} }} }},",
             f"    duties = {{ 0, 1, 2, 1 }},     -- pieces for 12.5, 25, 50 and 75 %",
             f"    sine = {SINE},     -- size of the pure tones; 1 is as big as a channel's full swing",
             "}", ""]
    (ROOT / "pack/assets/pocketboy/holdmyitems/sounds.lua").write_text("\n".join(lines), encoding="utf-8", newline="\n")
    size = sum(f.stat().st_size for f in OGG.iterdir())
    print(f"{len(list(OGG.iterdir()))} sound files, {size // 1024} KB, {len(events)} sounds")


if __name__ == "__main__":
    main()
