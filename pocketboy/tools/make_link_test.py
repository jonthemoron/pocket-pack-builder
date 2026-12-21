"""Assembles tests/link_send.gb and tests/link_answer.gb, two tiny test games for the link cable.

link_send.gb waits about 3 seconds, then sends the bytes 0 to 63 with its own clock and keeps what comes back at C000.
link_answer.gb waits for the clock of the other console, keeps each byte at C000 and answers the next one with it inverted.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def assemble(parts):
    """parts: bytes, label names (str) and ("jr", label) for relative jumps."""
    at, labels, out = 0x150, {}, []
    for p in parts:
        if isinstance(p, str):
            labels[p] = at
        else:
            at += 2 if isinstance(p, tuple) else len(p)
    at = 0x150
    for p in parts:
        if isinstance(p, str):
            continue
        if isinstance(p, tuple):
            out.append(bytes([0x20 if p[0] == "jrnz" else 0x18, (labels[p[1]] - (at + 2)) & 255]))
            at += 2
        else:
            out.append(p)
            at += len(p)
    return b"".join(out)


def cartridge(code, title):
    rom = bytearray(0x8000)
    rom[0x100:0x104] = b"\x00\xc3\x50\x01"                   # jump to 0x150
    rom[0x134:0x134 + len(title)] = title
    total = 0
    for b in rom[0x134:0x14D]:
        total = total - b - 1 & 255
    rom[0x14D] = total
    rom[0x150:0x150 + len(code)] = code
    return bytes(rom)


START = [b"\xf3\x31\xfe\xff\x21\x00\xc0"]                    # di, ld sp,FFFE, ld hl,C000
WAIT = ["wait", b"\xf0\x02\xcb\x7f", ("jrnz", "wait")]       # until the byte has gone
PAUSE = [b"\x0e\x06", "outer", b"\x11\xff\xff", "inner", b"\x1b\x7a\xb3", ("jrnz", "inner"), b"\x0d", ("jrnz", "outer")]
SEND = START + PAUSE + [b"\x06\x00", "loop", b"\x78\xe0\x01\x3e\x81\xe0\x02"] + WAIT + [
    b"\xf0\x01\x22\x0e\x40", "delay", b"\x0d", ("jrnz", "delay"),
    b"\x04\x78\xfe\x40", ("jrnz", "loop"), "done", ("jr", "done")]
ANSWER = START + [b"\x3e\x55\xe0\x01", "next", b"\x3e\x80\xe0\x02"] + WAIT + [
    b"\xf0\x01\x22\x2f\xe0\x01", ("jr", "next")]

if __name__ == "__main__":
    (ROOT / "tests/link_send.gb").write_bytes(cartridge(assemble(SEND), b"LINK SEND"))
    (ROOT / "tests/link_answer.gb").write_bytes(cartridge(assemble(ANSWER), b"LINK ANSWER"))
    print("link test games written")
