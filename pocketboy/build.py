"""Puts your own Game Boy game into the pack.

    python build.py "My Game.gb"          writes "Pocket Console - MY GAME.zip"
    python build.py "My Game.gb" -o DIR   writes it into another folder
    python build.py "My Game.gb" "My Game.sav"   also takes along a save from another emulator
    python build.py "Red.gb" "Blue.gb"           puts both games into one pack, to link them (hold one in each hand)

On Windows you can also drop the files onto "Build pack.bat".
Game Boy (.gb) and Game Boy Color (.gbc) games work.
The finished pack contains the game, so keep it to yourself.
"""
import argparse
import base64
import hashlib
import struct
import sys
import time
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
BANK = 0x4000
MAPPERS = {0x00: 0, 0x08: 0, 0x09: 0, 0x01: 1, 0x02: 1, 0x03: 1, 0x05: 2, 0x06: 2,
           0x0F: 3, 0x10: 3, 0x11: 3, 0x12: 3, 0x13: 3,
           0x19: 5, 0x1A: 5, 0x1B: 5, 0x1C: 5, 0x1D: 5, 0x1E: 5}
CLOCK = {0x0F, 0x10}
RAM = {0: 0, 1: 0x800, 2: 0x2000, 3: 0x8000, 4: 0x20000, 5: 0x10000}


SAVE_FILES = (".sav", ".srm")


class BuildError(Exception):
    pass


def read_game(path):
    if path.suffix.lower() == ".zip":
        with zipfile.ZipFile(path) as z:
            games = [n for n in z.namelist() if n.lower().endswith((".gb", ".gbc"))]
            if len(games) != 1:
                raise BuildError(f"The zip should hold exactly one .gb or .gbc file, this one has {len(games)}.")
            return z.read(games[0])
    return path.read_bytes()


def check(rom):
    """Returns (title, mapper, ram size, color, clock, warnings) or raises BuildError."""
    if len(rom) < 0x8000:
        raise BuildError("This file is too small to be a Game Boy game.")
    total = 0
    for b in rom[0x134:0x14D]:
        total = total - b - 1 & 255
    if total != rom[0x14D]:
        raise BuildError("This is not a Game Boy game, or the file is damaged (the header checksum is wrong). "
                         "Game Boy Advance (.gba) games need the Pocket Advance pack.")
    color = rom[0x143] > 127            # also true for games that run on both consoles
    kind = rom[0x147]
    if kind not in MAPPERS:
        raise BuildError(f"This cartridge type (0x{kind:02X}) isn't supported.")
    warnings = []
    if color:
        warnings.append("This is a Game Boy Color game. It needs a Hold My Items version with particles.canvas.")
    if kind in CLOCK:
        warnings.append("This game has a clock. It needs a Hold My Items version with realTime, otherwise it stands still.")
    if kind in (0x03, 0x06, 0x09, 0x0F, 0x10, 0x13, 0x1B, 0x1E):
        warnings.append("This game can save. Keeping saves after closing Minecraft needs a Hold My Items version with config.set.")
    title = "".join(chr(b) if 32 <= b < 127 else " " for b in rom[0x134:0x13F if color else 0x143]).strip() or "GAME"
    return title, MAPPERS[kind], RAM.get(rom[0x149], 0), color, kind in CLOCK, warnings


def fit(save, size):
    """The first part of a save file, if the rest is only filler, a copy or a short note from another emulator."""
    rest = save[size:]
    if len(save) < size or len(rest) > 64 and len(set(rest)) > 1 and rest != (save[:size] * (len(rest) // size + 1))[:len(rest)]:
        raise BuildError(f"This save file doesn't fit the game. The game saves {size:,} bytes, the file has {len(save):,}. "
                         "Use the game's own save (.sav or .srm), not a save state.")
    if len(set(save[:size])) == 1:
        raise BuildError("This save file is empty.")
    return save[:size]


def read_clock(note, now):
    """Other emulators put the clock behind the save: its registers twice and the time at which that was.
    Returns the clock as main.lua stores it ("base held carry"), or None."""
    if len(note) not in (44, 48):
        return None
    sec, minute, hour, day, high = (v & 255 for v in struct.unpack_from("<5I", note))
    at = int.from_bytes(note[40:], "little")
    if not 0 < at <= now + 86400:           # no usable time: carry on from now
        at = now
    seconds = ((day + (high & 1) * 256) * 24 + hour % 32) * 3600 + minute % 64 * 60 + sec % 64
    return f"{at - seconds} {seconds if high & 64 else ''} {high >> 7}"


def read_save(path, mapper, ram, clock):
    """Returns (save, clock, warnings)."""
    size = 512 if mapper == 2 else ram
    if not size:
        raise BuildError("This game has no save memory, so it can't use a save file.")
    data = path.read_bytes()
    save = fit(data, size)
    if mapper == 2:                         # this chip keeps only 4 bits of each byte
        save = bytes(b & 15 for b in save)
    state = read_clock(data[size:], int(time.time())) if clock else None
    if clock and not state:
        return save, None, ["The save file has no clock in it, so you may have to set the time in the game again."]
    return save, state, []


def rom_script(rom, mapper, ram, color, clock, start=None, start_clock=None):
    size = 0x8000
    while size < len(rom):
        size *= 2
    rom = rom.ljust(size, b"\xff")
    core = (HERE / "pack/assets/pocketboy/holdmyitems/core.lua").read_bytes()
    lines = ["shared.pocketboy_rom = {",
             f'    id = "{hashlib.sha1(rom).hexdigest()[:16]}",',
             f'    core = "{hashlib.sha1(core).hexdigest()[:8]}",',
             f"    mapper = {mapper},",
             f"    ramSize = {ram},",
             f"    color = {str(color).lower()},",
             f"    clock = {str(clock).lower()},"]
    if start:
        lines += [f'    start = "{hashlib.sha1(start).hexdigest()[:8]}",', "    startSave = {"]
        lines += [f'"{base64.b64encode(start[i:i + BANK]).decode()}",' for i in range(0, len(start), BANK)]
        lines.append("    },")
    if start_clock:
        lines.append(f'    startClock = "{start_clock}",')
    lines.append("    banks = {")
    lines += [f'"{base64.b64encode(rom[i:i + BANK]).decode()}",' for i in range(0, size, BANK)]
    return "\n".join(lines + ["}}", ""])


MAX_GAMES = 8


def sort_files(files):
    """Returns [(game, save or None)], sorted by file name. Windows hands over dropped files in any order.
    A save goes with the game of the same name, or with the only game."""
    saves = [f for f in files if f.suffix.lower() in SAVE_FILES]
    games = sorted((f for f in files if f not in saves), key=lambda f: f.name.lower())
    if not games:
        raise BuildError("Use at least one game, and a .sav or .srm file with it if you want to start from that save.")
    if len(games) > MAX_GAMES:
        raise BuildError(f"A pack holds at most {MAX_GAMES} games.")
    paired = {}
    for save in saves:
        match = [g for g in games if g.stem.lower() == save.stem.lower()] or (games if len(games) == 1 else [])
        if len(match) != 1 or match[0] in paired:
            raise BuildError(f"Which game does {save.name} belong to? Give the save the same name as its game.")
        paired[match[0]] = save
    return [(g, paired.get(g)) for g in games]


def build_many(games, folder):
    """games: [(game, save or None)]. Returns ([title], target, warnings)."""
    titles, scripts, warnings, ids = [], ["shared.pocketboy_roms = {}"], [], set()
    for n, (game, save) in enumerate(games, 1):
        rom = read_game(game)
        title, mapper, ram, color, clock, notes = check(rom)
        start, start_clock = None, None
        if save:
            start, start_clock, more = read_save(save, mapper, ram, clock)
            notes += more
        script = rom_script(rom, mapper, ram, color, clock, start, start_clock)
        if script in ids:
            raise BuildError(f"{game.name} is in the list twice.")
        ids.add(script)
        titles.append(title)
        warnings += [f"{title}: {w}" if len(games) > 1 else w for w in notes]
        scripts.append(script.replace("shared.pocketboy_rom = {", f"shared.pocketboy_roms[{n}] = {{", 1))
    scripts.append("shared.pocketboy_rom = shared.pocketboy_roms[1]\n")
    safe = " + ".join("".join(c for c in t if c.isalnum() or c in " -_").strip() or "GAME" for t in titles)
    target = folder / f"Pocket Console - {safe}.zip"
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for f in sorted((HERE / "pack").rglob("*")):
            if f.is_file() and f.name != "rom.lua":
                z.write(f, f.relative_to(HERE / "pack").as_posix())
        z.writestr("assets/pocketboy/holdmyitems/rom.lua", "\n".join(scripts))
    return titles, target, warnings


def build(game, folder, save=None):
    titles, target, warnings = build_many([(game, save)], folder)
    return titles[0], target, warnings


def main():
    p = argparse.ArgumentParser(description="Puts your own Game Boy game into the pack.")
    p.add_argument("files", type=Path, nargs="+", help=".gb or .gbc file (or a zip with one inside), and a .sav file if you have one")
    p.add_argument("-o", "--out", type=Path, default=HERE, help="folder for the finished pack")
    a = p.parse_args()
    try:
        games = sort_files(a.files)
        titles, target, warnings = build_many(games, a.out)
    except (BuildError, OSError, zipfile.BadZipFile) as e:
        sys.exit(f"Could not build the pack: {e}")
    for n, title in enumerate(titles, 1):
        print(f"Game: {title}" if len(titles) == 1 else f'Game {n}: {title}, on an item named "Game Boy{"" if n == 1 else f" {n}"}"')
    for w in warnings:
        print(f"Note: {w}")
    if len(titles) > 1:
        print("Hold two of them, one in each hand, to link them with a cable. G gives the keys to the other one.")
    for game, save in games:
        if not save:
            continue
        print(f"Save: {save.name} for {game.name}")
        print("      The game starts from it, unless Minecraft already has a save for this pack. To use this one instead,")
        print("      delete the old one with \"Saved data\" on the pack's page in Hold My Items' Pack Options.")
    print(f"Made: {target}")


if __name__ == "__main__":
    main()
