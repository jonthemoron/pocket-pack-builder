"""Gets your saves back out of Hold My Items, as .sav files for other emulators.

    python export_save.py holdmyitems_options.json          writes a .sav file for each game
    python export_save.py holdmyitems_options.json -o DIR   writes them into another folder

The options file is in the "config" folder of your Minecraft profile. On Windows you can also drop it onto "Export save.bat".
It is only read, never changed. Saves of the Pocket Console and Pocket Advance packs are found, both with the same tool.
"""
import argparse
import base64
import json
import re
import struct
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
GBA_NOTE = 16       # mGBA puts the state of the clock chip behind the save of some games, not every emulator expects that


class ExportError(Exception):
    pass


def clock_note(state, now):
    """The pack's clock ("base held carry") the way other emulators put it behind a save."""
    m = re.fullmatch(r"(-?\d+) (-?\d*) ([01])", state)
    if not m:
        return b""
    seconds = max(0, int(m[2]) if m[2] else now - int(m[1]))
    days = seconds // 86400
    high = days >> 8 & 1 | (64 if m[2] else 0) | (128 if m[3] == "1" or days > 511 else 0)
    registers = (seconds % 60, seconds // 60 % 60, seconds // 3600 % 24, days & 255, high)
    return struct.pack("<10IQ", *registers, *registers, now)


def read_saves(path, now):
    """Returns a list of (name, save)."""
    try:
        options = json.loads(path.read_text(encoding="utf-8"))
    except ValueError:
        options = None
    if not isinstance(options, dict):
        raise ExportError("This is not the options file. Use holdmyitems_options.json from the config folder of your Minecraft profile.")

    def data(key):
        value = options.get(key)
        try:
            return base64.b64decode(value["data"], validate=True)
        except (TypeError, KeyError, ValueError):
            return None

    saves = []
    for key in options:
        m = re.fullmatch(r"(.+):save\.([0-9a-f]{16})", key)
        save = data(key) if m else None
        if not save:
            continue
        clock = data(f"{m[1]}:clock.{m[2]}")
        if clock:
            save += clock_note(clock.decode("ascii", "replace"), now)
        elif len(save) % 512 == GBA_NOTE:
            save = save[:-GBA_NOTE]
        name = re.sub(r"^pocket_(console|advance)_+(?=.)", "", m[1])
        name = re.sub(r"[^\w-]+|_+", " ", name).strip().upper() or "GAME"
        saves.append((name, save))
    if not saves:
        raise ExportError("There are no saves of Pocket Console or Pocket Advance in this file. "
                          "Save inside the game first and wait a few seconds.")
    return saves


def export(path, folder):
    made = []
    for name, save in read_saves(path, int(time.time())):
        target, n = folder / f"{name}.sav", 2
        while target.exists():              # never write over an older save
            target, n = folder / f"{name} ({n}).sav", n + 1
        target.write_bytes(save)
        made.append(target)
    return made


def main():
    p = argparse.ArgumentParser(description="Gets your saves back out of Hold My Items, as .sav files for other emulators.")
    p.add_argument("options", type=Path, help="holdmyitems_options.json")
    p.add_argument("-o", "--out", type=Path, default=HERE, help="folder for the .sav files")
    a = p.parse_args()
    try:
        made = export(a.options, a.out)
    except (ExportError, OSError) as e:
        sys.exit(f"Could not export: {e}")
    for target in made:
        print(f"Made: {target}")
    print("Most emulators want the .sav file next to the game and with the same name as the game.")


if __name__ == "__main__":
    main()
