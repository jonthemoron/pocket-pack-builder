"""Puts everything into one file: python build_page.py writes index.html.

The packs in the folders pocketadvance and pocketboy go into it, without a game.
"""
import base64
import hashlib
import io
import json
import re
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
GBA, GB = HERE / "pocketadvance", HERE / "pocketboy"
sys.path.insert(0, str(GBA))
import vorbis  # noqa: E402

GAMES = (".gb", ".gbc", ".gba", ".sav", ".srm")


def pack(files):
    """A zip as base64. files: [(name in the zip, bytes)]"""
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, data in files:
            # always the same date, so that the page only changes when a pack does
            z.writestr(zipfile.ZipInfo(name), data, zipfile.ZIP_DEFLATED, 9)
    return base64.b64encode(out.getvalue()).decode()


def folder(path, scripts):
    """The files of a pack, without rom.lua, which holds the game."""
    files = [(f.relative_to(path).as_posix(), f.read_bytes()) for f in sorted(path.rglob("*")) if f.is_file() and f.name != "rom.lua"]
    names = {n for n, _ in files}
    assert not any(n.lower().endswith(GAMES) for n in names), "a game is in the pack folder"
    assert {"pack.mcmeta", scripts + "loader.lua", scripts + "main.lua", "assets/minecraft/sounds.json"} <= names, "the pack folder isn't complete"
    return files


def main():
    source = [(f.name, f.read_bytes()) for f in sorted((GBA / "emulator").iterdir()) if f.is_file()]
    _, comment, setup = vorbis.headers(8000)
    data = {
        "packs": {
            "gba": pack(folder(GBA / "pack", "assets/pocketadvance/holdmyitems/") + [(f"emulator source/{n}", d) for n, d in source]),
            "gb": pack(folder(GB / "pack", "assets/pocketboy/holdmyitems/")),
            "source": pack(source),
            "demos": pack([("STAR CATCH.gba", (GBA / "demo/demo.gba").read_bytes()), ("COLOR DEMO.gbc", (GB / "demo_color.gbc").read_bytes())]),
        },
        "core": hashlib.sha1((GB / "pack/assets/pocketboy/holdmyitems/core.lua").read_bytes()).hexdigest()[:8],
        "vorbis": {"comment": base64.b64encode(comment).decode(), "setup": base64.b64encode(setup).decode(),
                   "floor": vorbis.FLOOR, "codes": vorbis.VALUE_CODES},
    }
    # the pixel letters of the demo game
    letters = (GBA / "demo/make_demo.py").read_text(encoding="utf-8").split("FONT = {")[1].split("}")[0]
    font = dict(re.findall(r'"(.)": "(\d{5})"', letters))
    console = base64.b64encode((GBA / "pack/assets/pocketadvance/textures/gba/console.png").read_bytes()).decode()
    page = (HERE / "src/page.html").read_text(encoding="utf-8")
    for mark, value in (("@@CONSOLE@@", "data:image/png;base64," + console), ("@@FONT@@", json.dumps(font, separators=(",", ":"))),
                        ("@@ENGINE@@", (HERE / "src/engine.js").read_text(encoding="utf-8")),
                        ("@@DATA@@", json.dumps(data, separators=(",", ":")))):
        assert page.count(mark) == 1, mark
        page = page.replace(mark, value)
    target = HERE / "index.html"
    target.write_text(page, encoding="utf-8", newline="\n")
    print(f"Made: {target.name}, {target.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
