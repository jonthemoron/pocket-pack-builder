"""Writes the unrolled opcode table into core.lua. Usage: python tools/gen_core.py"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
R = ["B", "C", "D", "E", "H", "L", None, "A"]
PAIR = [("B", "C"), ("D", "E"), ("H", "L")]
HCLR = "hx, hy, hr = 0, 0, 0"
COND = ["fZ ~= 0", "fZ == 0", "fC == 0", "fC == 1"]
NN = "rd(PC) + rd(PC + 1) * 256"
HALFBIT = "AND[XOR[XOR[hx][hy]][hr]][16] ~= 0"
out = []


def op(table, number, body):
    out.append(f"    {table}[0x{number:02X}] = function()\n        {body}\n    end")


def src(i):
    return "rd(H * 256 + L)" if i == 6 else R[i]


def alu(kind, value):
    head = f"local x = {value} "
    add = ("local r = A + x%s if r > 255 then r = r - 256 fC = 1 else fC = 0 end "
           "hx, hy, hr = A, x, r A, fZ, fN = r, r, 0")
    sub = ("local r = A - x%s if r < 0 then r = r + 256 fC = 1 else fC = 0 end "
           "hx, hy, hr = A, x, r %sfZ, fN = r, 1")
    return head + [
        add % "", add % " + fC", sub % ("", "A = r "), sub % (" - fC", "A = r "),
        "A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0",
        "A = XOR[A][x] fZ, fN, fC = A, 0, 0 " + HCLR,
        "A = OR[A][x] fZ, fN, fC = A, 0, 0 " + HCLR,
        sub % ("", ""),
    ][kind]


# control
op("ops", 0x00, "return 1")
op("ops", 0x10, "PC = PC + 1 return stop()")
op("ops", 0x76, "halted = true nextEvt = 0 return 1")
op("ops", 0xF3, "IME = false return 1")
op("ops", 0xFB, "if not IME then IME, skipInt, nextEvt = true, true, 0 end return 1")
for n in (0xD3, 0xDB, 0xDD, 0xE3, 0xE4, 0xEB, 0xEC, 0xED, 0xF4, 0xFC, 0xFD):
    op("ops", n, "return 1")        # these lock up the real CPU; no game uses them
op("ops", 0xCB, "local o = rd(PC) PC = PC + 1 return cb[o]()")

# 8-bit increments and loads
op("ops", 0x34, "local a = H * 256 + L local x = rd(a) local r = x == 255 and 0 or x + 1 wr(a, r) "
                "hx, hy, hr = x, 1, r fZ, fN = r, 0 return 3")
op("ops", 0x35, "local a = H * 256 + L local x = rd(a) local r = x == 0 and 255 or x - 1 wr(a, r) "
                "hx, hy, hr = x, 1, r fZ, fN = r, 1 return 3")
op("ops", 0x36, "wr(H * 256 + L, rd(PC)) PC = PC + 1 return 3")
for i, r in enumerate(R):
    if r:
        op("ops", 0x04 + i * 8, f"local x = {r} local r = x == 255 and 0 or x + 1 {r} = r "
                                "hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1")
        op("ops", 0x05 + i * 8, f"local x = {r} local r = x == 0 and 255 or x - 1 {r} = r "
                                "hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1")
        op("ops", 0x06 + i * 8, f"{r} = rd(PC) PC = PC + 1 return 2")
for d in range(8):
    for s in range(8):
        n = 0x40 + d * 8 + s
        if n == 0x76:
            continue
        if d == 6:
            op("ops", n, f"wr(H * 256 + L, {R[s]}) return 2")
        elif s == 6:
            op("ops", n, f"{R[d]} = rd(H * 256 + L) return 2")
        elif s == d:
            op("ops", n, "return 1")
        else:
            op("ops", n, f"{R[d]} = {R[s]} return 1")

# 8-bit arithmetic
for k in range(8):
    for s in range(8):
        n = 0x80 + k * 8 + s
        if n == 0xAF:
            op("ops", n, f"A, fZ, fN, fC = 0, 0, 0, 0 {HCLR} return 1")
        else:
            op("ops", n, alu(k, src(s)) + (" return 2" if s == 6 else " return 1"))
    op("ops", 0xC6 + k * 8, alu(k, "rd(PC) PC = PC + 1") + " return 2")

# 16-bit loads and arithmetic
ADDHL = ("if h > 255 then h = h - 256 fC = 1 else fC = 0 end hx, hy, hr = H, y, h "
         "H, L, fN = h, l, 0 return 2")
for i, (h, l) in enumerate(PAIR):
    op("ops", 0x01 + i * 16, f"{l} = rd(PC) {h} = rd(PC + 1) PC = PC + 2 return 3")
    op("ops", 0x03 + i * 16, f"if {l} == 255 then {l} = 0 {h} = {h} == 255 and 0 or {h} + 1 else {l} = {l} + 1 end return 2")
    op("ops", 0x0B + i * 16, f"if {l} == 0 then {l} = 255 {h} = {h} == 0 and 255 or {h} - 1 else {l} = {l} - 1 end return 2")
    op("ops", 0x09 + i * 16, f"local l = L + {l} local y = {h} local h = H + y "
                             "if l > 255 then l = l - 256 h = h + 1 end " + ADDHL)
op("ops", 0x31, f"SP = {NN} PC = PC + 2 return 3")
op("ops", 0x33, "SP = SP == 65535 and 0 or SP + 1 return 2")
op("ops", 0x3B, "SP = SP == 0 and 65535 or SP - 1 return 2")
op("ops", 0x39, "local s = SP % 256 local y = (SP - s) / 256 local l = L + s local h = H + y "
                "if l > 255 then l = l - 256 h = h + 1 end " + ADDHL)
op("ops", 0x02, "wr(B * 256 + C, A) return 2")
op("ops", 0x12, "wr(D * 256 + E, A) return 2")
op("ops", 0x0A, "A = rd(B * 256 + C) return 2")
op("ops", 0x1A, "A = rd(D * 256 + E) return 2")
INC = "if L == 255 then L = 0 H = H == 255 and 0 or H + 1 else L = L + 1 end"
DEC = "if L == 0 then L = 255 H = H == 0 and 255 or H - 1 else L = L - 1 end"
op("ops", 0x22, f"wr(H * 256 + L, A) {INC} return 2")
op("ops", 0x32, f"wr(H * 256 + L, A) {DEC} return 2")
op("ops", 0x2A, f"A = rd(H * 256 + L) {INC} return 2")
op("ops", 0x3A, f"A = rd(H * 256 + L) {DEC} return 2")
op("ops", 0x08, f"local a = {NN} PC = PC + 2 local s = SP % 256 wr(a, s) wr((a + 1) % 65536, (SP - s) / 256) return 5")
op("ops", 0xE0, "wr(0xFF00 + rd(PC), A) PC = PC + 1 return 3")
op("ops", 0xF0, "A = rd(0xFF00 + rd(PC)) PC = PC + 1 return 3")
op("ops", 0xE2, "wr(0xFF00 + C, A) return 2")
op("ops", 0xF2, "A = rd(0xFF00 + C) return 2")
op("ops", 0xEA, f"wr({NN}, A) PC = PC + 2 return 4")
op("ops", 0xFA, f"A = rd({NN}) PC = PC + 2 return 4")
SPE = ("local u = rd(PC) PC = PC + 1 local s = SP % 256 local t = s + u "
       "if t > 255 then t = t - 256 fC = 1 else fC = 0 end "
       "hx, hy, hr = s, u, t fZ, fN = 1, 0 local v = (SP + SIGN[u]) % 65536 ")
op("ops", 0xE8, SPE + "SP = v return 4")
op("ops", 0xF8, SPE + "L = v % 256 H = (v - L) / 256 return 3")
op("ops", 0xF9, "SP = H * 256 + L return 2")

# stack and jumps
for i, (h, l) in enumerate(PAIR):
    op("ops", 0xC1 + i * 16, f"local v = pop() {l} = v % 256 {h} = (v - {l}) / 256 return 3")
    op("ops", 0xC5 + i * 16, f"push({h} * 256 + {l}) return 4")
op("ops", 0xF1, "local v = pop() local f = v % 256 A = (v - f) / 256 setF(f) return 3")
op("ops", 0xF5, "push(A * 256 + getF()) return 4")
op("ops", 0x18, "PC = (PC + 1 + SIGN[rd(PC)]) % 65536 return 3")
op("ops", 0xC3, f"PC = {NN} return 4")
op("ops", 0xE9, "PC = H * 256 + L return 1")
op("ops", 0xCD, f"local a = {NN} push(PC + 2) PC = a return 6")
op("ops", 0xC9, "PC = pop() return 4")
op("ops", 0xD9, "PC = pop() IME, nextEvt = true, 0 return 4")
for i, c in enumerate(COND):
    op("ops", 0x20 + i * 8, f"if {c} then PC = PC + 1 + SIGN[rd(PC)] return 3 end PC = PC + 1 return 2")
    op("ops", 0xC2 + i * 8, f"if {c} then PC = {NN} return 4 end PC = PC + 2 return 3")
    op("ops", 0xC4 + i * 8, f"if {c} then local a = {NN} push(PC + 2) PC = a return 6 end PC = PC + 2 return 3")
    op("ops", 0xC0 + i * 8, f"if {c} then PC = pop() return 5 end return 2")
for i in range(8):
    op("ops", 0xC7 + i * 8, f"push(PC) PC = {i * 8} return 4")

# flags and BCD
op("ops", 0x27, "local a, adj = A, 0 if fN == 0 then "
                f"if {HALFBIT} or a % 16 > 9 then adj = 6 end "
                "if fC == 1 or a > 0x99 then adj = adj + 0x60 fC = 1 end a = (a + adj) % 256 "
                f"else if {HALFBIT} then adj = 6 end if fC == 1 then adj = adj + 0x60 end a = (a - adj) % 256 end "
                f"A, fZ = a, a {HCLR} return 1")
op("ops", 0x2F, "A = 255 - A fN = 1 hx, hy, hr = 16, 0, 0 return 1")
op("ops", 0x37, f"fC, fN = 1, 0 {HCLR} return 1")
op("ops", 0x3F, f"fC, fN = 1 - fC, 0 {HCLR} return 1")

# rotates, shifts and bits
ROT = [
    "local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end",
    "local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end",
    "local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end",
    "local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0",
    "local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end",
    "local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h",
    "local r = SWAP[x] fC = 0",
    "local r = HALF[x] fC = r * 2 ~= x and 1 or 0",
]
for i, n in enumerate((0x07, 0x0F, 0x17, 0x1F)):
    op("ops", n, f"local x = A {ROT[i]} A, fZ, fN = r, 1, 0 {HCLR} return 1")
for k in range(8):
    m = 1 << k
    for s in range(8):
        if s == 6:
            at = "local a = H * 256 + L "
            op("cb", k * 8 + s, at + f"local x = rd(a) {ROT[k]} wr(a, r) fZ, fN = r, 0 {HCLR} return 4")
            op("cb", 0x80 + k * 8 + s, at + f"wr(a, AND[rd(a)][{255 - m}]) return 4")
            op("cb", 0xC0 + k * 8 + s, at + f"wr(a, OR[rd(a)][{m}]) return 4")
        else:
            op("cb", k * 8 + s, f"local x = {R[s]} {ROT[k]} {R[s]}, fZ, fN = r, r, 0 {HCLR} return 2")
            op("cb", 0x80 + k * 8 + s, f"{R[s]} = AND[{R[s]}][{255 - m}] return 2")
            op("cb", 0xC0 + k * 8 + s, f"{R[s]} = OR[{R[s]}][{m}] return 2")
        op("cb", 0x40 + k * 8 + s, f"fZ, fN = AND[{src(s)}][{m}], 0 hx, hy, hr = 16, 0, 0 return {3 if s == 6 else 2}")

assert len(out) == 512 and len({line.split(" =")[0] for line in out}) == 512, len(out)

TEST = """    function M.set(a, f, b, c, d, e, h, l, sp, pc)
        A, B, C, D, E, H, L, SP, PC = a, b, c, d, e, h, l, sp, pc
        setF(f)
        IME, halted, skipInt = false, false, false
    end
    function M.get() return A, getF(), B, C, D, E, H, L, SP, PC end
    function M.step()
        local t = cyc
        step()
        return cyc - t
    end
"""
template = (ROOT / "tools/core_template.lua").read_text(encoding="utf-8").replace("--@OPS@", "\n".join(out))
(ROOT / "pack/assets/pocketboy/holdmyitems/core.lua").write_text(
    template.replace("--@TEST@\n", ""), encoding="utf-8", newline="\n")
(ROOT / "tests/core_test_build.lua").write_text(
    template.replace("--@TEST@\n", TEST), encoding="utf-8", newline="\n")
print("core.lua written")
