"""Copies the instrument sounds of the Game Boy pack (Pocket Console, made by its tools/gen_sounds.py) into this pack.
Game Boy Advance games play the console's older sound channels with them.

    python tools/copy_gb_sounds.py path/to/pocketboy
"""
import json
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
source = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT.parent / "pocketboy")
src = source / "pack/assets/minecraft/sounds/pocketboy"
dst = ROOT / "pack/assets/minecraft/sounds/pocketadvance/gb"
if dst.exists():
    shutil.rmtree(dst)
dst.mkdir(parents=True)
events = {}
for f in sorted(src.glob("*.ogg")):
    if not re.match(r"(d\d|s|n15|n7)_\d+(_\d)?\.ogg$", f.name):      # drum hits are left out
        continue
    shutil.copy(f, dst / f.name)
old = json.loads((source / "pack/assets/minecraft/sounds.json").read_text(encoding="utf-8"))
for name, e in old.items():
    short = name.split(".", 1)[1]
    files = [s["name"].split("/", 1)[1] for s in e["sounds"]]
    if all((dst / f"{f}.ogg").exists() for f in files):
        events[f"pocketadvance.gb.{short}"] = {"sounds": [{"name": f"pocketadvance/gb/{f}", "preload": True} for f in files]}
(ROOT / "pack/assets/minecraft/sounds.json").write_text(json.dumps(events, indent=1) + "\n", encoding="utf-8")
info = (source / "pack/assets/pocketboy/holdmyitems/sounds.lua").read_text(encoding="utf-8")
info = info.replace("tools/gen_sounds.py", "Pocket Console's tools/gen_sounds.py, copied by tools/copy_gb_sounds.py")
info = info.replace("shared.pocketboy_sounds", "shared.pocketadvance_gb_sounds")
(ROOT / "pack/assets/pocketadvance/holdmyitems/gbsounds.lua").write_text(info, encoding="utf-8", newline="\n")
print(len(list(dst.iterdir())), "sound files,", len(events), "sounds")
