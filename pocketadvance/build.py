"""Puts your own Game Boy Advance game into the pack.

    python build.py "My Game.gba"          writes "Pocket Advance - MY GAME.zip"
    python build.py "My Game.gba" -o DIR   writes it into another folder
    python build.py "My Game.gba" "My Game.sav"   also takes along a save from another emulator
    python build.py "Ruby.gba" "Sapphire.gba"     puts both games into one pack, to link them (hold one in each hand)

On Windows you can also drop the files onto "Build pack.bat".
The finished pack contains the game, so keep it to yourself.
"""
import argparse
import hashlib
import json
import sys
import zipfile
from pathlib import Path

import samples

HERE = Path(__file__).resolve().parent
DATA = "assets/pocketadvance/holdmyitems"
SAVE_FILES = (".sav", ".srm")


class BuildError(Exception):
    pass


def read_game(path):
    if path.suffix.lower() == ".zip":
        with zipfile.ZipFile(path) as z:
            games = [n for n in z.namelist() if n.lower().endswith(".gba")]
            if len(games) != 1:
                raise BuildError(f"The zip should hold exactly one .gba file, this one has {len(games)}.")
            return z.read(games[0])
    return path.read_bytes()


def check(rom):
    """Returns the title or raises BuildError."""
    if len(rom) < 0xC0 or rom[0xB2] != 0x96 or rom[0xBD] != -(sum(rom[0xA0:0xBD]) + 0x19) & 255:
        raise BuildError("This is not a Game Boy Advance game, or the file is damaged. "
                         "Game Boy and Game Boy Color games need the Pocket Console pack.")
    if len(rom) > 32 * 1024 * 1024:
        raise BuildError("This file is larger than 32 MB, the most a cartridge can hold.")
    return "".join(chr(b) if 32 <= b < 127 else " " for b in rom[0xA0:0xAC]).strip() or "GAME"


# Games carry the name of the library they save with.
SAVES = ((b"FLASH1M_V", "flash128"), (b"FLASH512_V", "flash64"), (b"FLASH_V", "flash64"), (b"EEPROM_V", "eeprom"),
         (b"SRAM_V", "sram"), (b"SRAM_F_V", "sram"))


SIZES = {"sram": 0x8000, "flash64": 0x10000, "flash128": 0x20000, "eeprom": 0x2000}


def save_kind(rom):
    return next((kind for mark, kind in SAVES if mark in rom), "sram")


def fit(save, size):
    """The first part of a save file, if the rest is only filler, a copy or a short note from another emulator."""
    rest = save[size:]
    if len(save) < size or len(rest) > 64 and len(set(rest)) > 1 and rest != (save[:size] * (len(rest) // size + 1))[:len(rest)]:
        raise BuildError(f"This save file doesn't fit the game. The game saves {size:,} bytes, the file has {len(save):,}. "
                         "Use the game's own save (.sav or .srm), not a save state.")
    if len(set(save[:size])) == 1:
        raise BuildError("This save file is empty.")
    return save[:size]


def read_save(path, kind):
    save = path.read_bytes()
    if save[:8] == b"ADVSAVEG" or b"SharkPortSave" in save[:32]:
        raise BuildError("This save file is from a cheat device. Convert it to a .sav file first.")
    if kind == "eeprom":
        if len(save) == 0x22000:            # some RetroArch cores put both kinds of save chip into one file
            save = save[0x20000:]
        if 512 <= len(save) <= 512 + 64:    # the small chip
            return fit(save, 512)
    return fit(save, SIZES[kind])


def rom_entry(rom, n=1, start=None):
    """What the scripts need to know about game n. The game itself is game.gba (game2.gba, ... for the others)."""
    tag = "" if n == 1 else str(n)
    first = f', start = "{hashlib.sha1(start).hexdigest()[:8]}", startFile = "start{tag}.sav"' if start else ""
    return (f'{{ id = "{hashlib.sha1(rom).hexdigest()[:16]}", size = {len(rom)}, file = "game{tag}.gba", '
            f'save = "{save_kind(rom)}", clock = {str(b"SIIRTC_V" in rom).lower()}{first} }}')


def rom_script(rom, start=None):
    return f"shared.pocketadvance_rom = {rom_entry(rom, 1, start)}\n"


MAX_GAMES = 4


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
    """games: [(game, save or None)]. Returns ([title], target, [has sound without the add-on])."""
    titles, entries, files, seen = [], [], {}, set()
    events = json.loads((HERE / "pack/assets/minecraft/sounds.json").read_text(encoding="utf-8"))
    tables, sounding = [], []
    for n, (game, save) in enumerate(games, 1):
        rom = read_game(game)
        if rom in seen:
            raise BuildError(f"{game.name} is in the list twice.")
        seen.add(rom)
        titles.append(check(rom))
        start = read_save(save, save_kind(rom)) if save else None
        tag = "" if n == 1 else str(n)
        entries.append(rom_entry(rom, n, start))
        files[f"game{tag}.gba"] = rom
        if start:
            files[f"start{tag}.sav"] = start
        # sound for the emulator in Lua: the instruments of Nintendo's music engine, if the game uses it
        found = samples.engine(rom) and samples.find(rom)
        sounding.append(bool(found))
        if found:
            more, table = samples.make_sounds(rom, n, files.__setitem__)
            events.update(more)
            tables.append(f"[{n}] = {table},")
    script = "shared.pocketadvance_roms = {\n" + "".join(f"    {e},\n" for e in entries) + "}\n"
    script += "shared.pocketadvance_rom = shared.pocketadvance_roms[1]\n"
    # the samples of each game by address: number, rate, length and where the loop starts
    script += "shared.pocketadvance_samples = {\n" + "\n".join(tables) + "\n}\n"
    safe = " + ".join("".join(c for c in t if c.isalnum() or c in " -_").strip() or "GAME" for t in titles)
    target = folder / f"Pocket Advance - {safe}.zip"
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for f in sorted((HERE / "pack").rglob("*")):
            if f.is_file() and f.name not in ("rom.lua", "sounds.json") and f.suffix not in (".gba", ".sav"):
                z.write(f, f.relative_to(HERE / "pack").as_posix())
        # mGBA's licence asks for its text and the changed source code to come along
        for f in sorted((HERE / "emulator").iterdir()):
            if f.is_file():
                z.write(f, f"emulator source/{f.name}")
        z.writestr(f"{DATA}/rom.lua", script)
        z.writestr("assets/minecraft/sounds.json", json.dumps(events, indent=1) + "\n")
        for name, data in files.items():
            z.writestr(name if name.startswith("assets/") else f"{DATA}/{name}", data)
    return titles, target, sounding


def build(game, folder, save=None):
    titles, target, _ = build_many([(game, save)], folder)
    return titles[0], target


def main():
    p = argparse.ArgumentParser(description="Puts your own Game Boy Advance game into the pack.")
    p.add_argument("files", type=Path, nargs="+", help=".gba file (or a zip with one inside), and a .sav file if you have one")
    p.add_argument("-o", "--out", type=Path, default=HERE, help="folder for the finished pack")
    a = p.parse_args()
    try:
        games = sort_files(a.files)
        titles, target, sounding = build_many(games, a.out)
    except (BuildError, OSError, zipfile.BadZipFile) as e:
        sys.exit(f"Could not build the pack: {e}")
    for n, title in enumerate(titles, 1):
        print(f"Game: {title}" if len(titles) == 1 else
              f'Game {n}: {title}, on an item named "Game Boy Advance{"" if n == 1 else f" {n}"}"')
    for n, (title, has) in enumerate(zip(titles, sounding), 1):
        if not has:
            print(f"Note: {title} doesn't use Nintendo's music engine, so without the add-on it has no sound.")
    if len(titles) > 1:
        print("Hold two of them, one in each hand, to link them with a cable. G gives the keys to the other one.")
        print("The add-on \"WebAssembly for Hold My Items\" is needed for the cable.")
    for game, save in games:
        if not save:
            continue
        print(f"Save: {save.name} for {game.name}")
        print("      The game starts from it, unless Minecraft already has a save for this pack. To use this one instead,")
        print("      delete the old one with \"Saved data\" on the pack's page in Hold My Items' Pack Options.")
    print(f"Made: {target}")


if __name__ == "__main__":
    main()
