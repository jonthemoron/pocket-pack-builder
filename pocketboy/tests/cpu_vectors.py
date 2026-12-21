"""Independent model of the SM83 CPU. Writes random single-instruction cases for cpu_test.lua.

Deliberately written straight from the documented behaviour, sharing nothing with gen_core.py.
Usage: python tests/cpu_vectors.py OUT.lua [cases per opcode]
"""
import random
import sys

ILLEGAL = {0xD3, 0xDB, 0xDD, 0xE3, 0xE4, 0xEB, 0xEC, 0xED, 0xF4, 0xFC, 0xFD}
SKIP = ILLEGAL | {0x10, 0x76, 0xCB}


class Cpu:
    def __init__(self, regs, sp, pc, mem):
        self.r = dict(regs)
        self.sp, self.pc, self.mem, self.writes = sp, pc, mem, {}

    def rd(self, a):
        return self.mem.get(a & 0xFFFF, 0)

    def wr(self, a, v):
        self.mem[a & 0xFFFF] = v & 255
        self.writes[a & 0xFFFF] = v & 255

    def pair(self, p):
        return self.r[p[0]] << 8 | self.r[p[1]]

    def setpair(self, p, v):
        self.r[p[0]], self.r[p[1]] = v >> 8 & 255, v & 255

    def flags(self, z=None, n=None, h=None, c=None):
        f = self.r["f"]
        for bit, v in ((7, z), (6, n), (5, h), (4, c)):
            if v is not None:
                f = f & ~(1 << bit) | (1 << bit if v else 0)
        self.r["f"] = f

    def flag(self, bit):
        return self.r["f"] >> bit & 1

    def imm(self):
        v = self.rd(self.pc)
        self.pc = self.pc + 1 & 0xFFFF
        return v

    def imm16(self):
        lo = self.imm()
        return lo | self.imm() << 8

    def get8(self, i):
        return self.rd(self.pair("hl")) if i == 6 else self.r["bcdehl?a"[i]]

    def put8(self, i, v):
        if i == 6:
            self.wr(self.pair("hl"), v)
        else:
            self.r["bcdehl?a"[i]] = v & 255

    def push(self, v):
        self.sp = self.sp - 1 & 0xFFFF
        self.wr(self.sp, v >> 8)
        self.sp = self.sp - 1 & 0xFFFF
        self.wr(self.sp, v)

    def pop(self):
        lo = self.rd(self.sp)
        self.sp = self.sp + 1 & 0xFFFF
        hi = self.rd(self.sp)
        self.sp = self.sp + 1 & 0xFFFF
        return hi << 8 | lo

    def cond(self, i):
        return [not self.flag(7), self.flag(7), not self.flag(4), self.flag(4)][i]

    def alu(self, kind, v):
        a, c = self.r["a"], self.flag(4)
        if kind in (0, 1):
            c = c if kind == 1 else 0
            t = a + v + c
            self.flags(t & 255 == 0, 0, (a & 15) + (v & 15) + c > 15, t > 255)
            self.r["a"] = t & 255
        elif kind in (2, 3, 7):
            c = c if kind == 3 else 0
            t = a - v - c
            self.flags(t & 255 == 0, 1, (a & 15) < (v & 15) + c, t < 0)
            if kind != 7:
                self.r["a"] = t & 255
        else:
            t = a & v if kind == 4 else a ^ v if kind == 5 else a | v
            self.flags(t == 0, 0, kind == 4, 0)
            self.r["a"] = t

    def rotate(self, kind, v):
        c = self.flag(4)
        if kind == 0: t, k = (v << 1 | v >> 7) & 255, v >> 7
        elif kind == 1: t, k = (v >> 1 | v << 7) & 255, v & 1
        elif kind == 2: t, k = (v << 1 | c) & 255, v >> 7
        elif kind == 3: t, k = v >> 1 | c << 7, v & 1
        elif kind == 4: t, k = v << 1 & 255, v >> 7
        elif kind == 5: t, k = v >> 1 | v & 128, v & 1
        elif kind == 6: t, k = (v << 4 | v >> 4) & 255, 0
        else: t, k = v >> 1, v & 1
        self.flags(t == 0, 0, 0, k)
        return t

    def spe(self):
        e = self.imm()
        self.flags(0, 0, (self.sp & 15) + (e & 15) > 15, (self.sp & 255) + e > 255)
        return self.sp + (e - 256 if e > 127 else e) & 0xFFFF

    def step(self):
        """Runs one instruction and returns its length in machine cycles."""
        o = self.imm()
        x, y, z = o >> 6, o >> 3 & 7, o & 7
        p, q = y >> 1, y & 1
        r = self.r
        if o == 0xCB:
            o = self.imm()
            x, y, z = o >> 6, o >> 3 & 7, o & 7
            v = self.get8(z)
            if x == 1:
                self.flags(not v >> y & 1, 0, 1)
                return 3 if z == 6 else 2
            self.put8(z, self.rotate(y, v) if x == 0 else v & ~(1 << y) if x == 2 else v | 1 << y)
            return 4 if z == 6 else 2
        if x == 1:
            self.put8(y, self.get8(z))
            return 2 if 6 in (y, z) else 1
        if x == 2:
            self.alu(y, self.get8(z))
            return 2 if z == 6 else 1
        if x == 0:
            if z == 0:
                if y == 0: return 1
                if y == 1:
                    a = self.imm16()
                    self.wr(a, self.sp & 255)
                    self.wr(a + 1, self.sp >> 8)
                    return 5
                e = self.imm()
                if y == 3 or self.cond(y - 4):
                    self.pc = self.pc + (e - 256 if e > 127 else e) & 0xFFFF
                    return 3
                return 2
            if z == 1:
                rr = ["bc", "de", "hl", None][p]
                if q == 0:
                    v = self.imm16()
                    if rr: self.setpair(rr, v)
                    else: self.sp = v
                    return 3
                v, hl = self.pair(rr) if rr else self.sp, self.pair("hl")
                self.flags(None, 0, (hl & 0xFFF) + (v & 0xFFF) > 0xFFF, hl + v > 0xFFFF)
                self.setpair("hl", hl + v & 0xFFFF)
                return 2
            if z == 2:
                a = self.pair(["bc", "de", "hl", "hl"][p])
                if q == 0: self.wr(a, r["a"])
                else: r["a"] = self.rd(a)
                if p == 2: self.setpair("hl", a + 1 & 0xFFFF)
                if p == 3: self.setpair("hl", a - 1 & 0xFFFF)
                return 2
            if z == 3:
                d = -1 if q else 1
                if p == 3: self.sp = self.sp + d & 0xFFFF
                else:
                    rr = ["bc", "de", "hl"][p]
                    self.setpair(rr, self.pair(rr) + d & 0xFFFF)
                return 2
            if z in (4, 5):
                v = self.get8(y)
                t = v + 1 & 255 if z == 4 else v - 1 & 255
                self.flags(t == 0, z == 5, v & 15 == (15 if z == 4 else 0))
                self.put8(y, t)
                return 3 if y == 6 else 1
            if z == 6:
                self.put8(y, self.imm())
                return 3 if y == 6 else 2
            a = r["a"]
            if y < 4:
                r["a"] = self.rotate(y, a)
                self.flags(0)
            elif y == 4:
                if not self.flag(6):
                    c = self.flag(4)
                    t = a
                    if self.flag(5) or a & 15 > 9: t += 6
                    if c or a > 0x99:
                        t += 0x60
                        c = 1
                    self.flags(None, None, 0, c)
                else:
                    t = a - (6 if self.flag(5) else 0) - (0x60 if self.flag(4) else 0)
                    self.flags(None, None, 0)
                r["a"] = t & 255
                self.flags(r["a"] == 0)
            elif y == 5:
                r["a"] = a ^ 255
                self.flags(None, 1, 1)
            elif y == 6: self.flags(None, 0, 0, 1)
            else: self.flags(None, 0, 0, not self.flag(4))
            return 1
        # x == 3
        if z == 0:
            if y < 4:
                if self.cond(y):
                    self.pc = self.pop()
                    return 5
                return 2
            if y == 4:
                self.wr(0xFF00 + self.imm(), r["a"])
                return 3
            if y == 5:
                self.sp = self.spe()
                return 4
            if y == 6:
                r["a"] = self.rd(0xFF00 + self.imm())
                return 3
            self.setpair("hl", self.spe())
            return 3
        if z == 1:
            if q == 0:
                v = self.pop()
                if p == 3: r["a"], r["f"] = v >> 8, v & 0xF0
                else: self.setpair(["bc", "de", "hl"][p], v)
                return 3
            if p < 2:
                self.pc = self.pop()
                return 4
            if p == 2:
                self.pc = self.pair("hl")
                return 1
            self.sp = self.pair("hl")
            return 2
        if z == 2:
            if y < 4:
                a = self.imm16()
                if self.cond(y):
                    self.pc = a
                    return 4
                return 3
            if y in (4, 6):
                a = 0xFF00 + r["c"]
                if y == 4: self.wr(a, r["a"])
                else: r["a"] = self.rd(a)
                return 2
            a = self.imm16()
            if y == 5: self.wr(a, r["a"])
            else: r["a"] = self.rd(a)
            return 4
        if z == 3:
            if y == 0:
                self.pc = self.imm16()
                return 4
            return 1            # DI, EI
        if z == 4:
            a = self.imm16()
            if self.cond(y):
                self.push(self.pc)
                self.pc = a
                return 6
            return 3
        if z == 5:
            if q == 0:
                self.push(r["a"] << 8 | r["f"] if p == 3 else self.pair(["bc", "de", "hl"][p]))
                return 4
            a = self.imm16()
            self.push(self.pc)
            self.pc = a
            return 6
        if z == 6:
            self.alu(y, self.imm())
            return 2
        self.push(self.pc)
        self.pc = y * 8
        return 4


def main():
    rng = random.Random(20261214)
    per = int(sys.argv[2]) if len(sys.argv) > 2 else 40
    cases = [(o,) for o in range(256) if o not in SKIP] + [(0xCB, o) for o in range(256)]
    edge = [0, 1, 0x0F, 0x10, 0x7F, 0x80, 0x99, 0x9A, 0xF0, 0xFF]
    uses_hl = lambda c: (c[0] == 0xCB and c[1] & 7 == 6) or c[0] in (0x22, 0x2A, 0x32, 0x3A, 0x34, 0x35, 0x36) or (
        0x40 <= c[0] < 0xC0 and (c[0] & 7 == 6 or 0x70 <= c[0] < 0x78))
    with open(sys.argv[1], "w", newline="\n") as f:
        f.write("return {\n")
        for code in cases:
            for _ in range(per):
                byte = lambda: rng.choice(edge) if rng.random() < .4 else rng.randrange(256)
                ram = lambda: rng.randrange(0xC200, 0xDDF0)
                regs = {k: byte() for k in "abcdehl"}
                regs["f"] = rng.randrange(16) << 4
                if uses_hl(code):
                    a = ram()
                    regs["h"], regs["l"] = a >> 8, a & 255
                if code[0] in (0x02, 0x0A): regs["b"] = rng.randrange(0xC2, 0xDD)
                if code[0] in (0x12, 0x1A): regs["d"] = rng.randrange(0xC2, 0xDD)
                if code[0] in (0xE2, 0xF2): regs["c"] = rng.randrange(0x80, 0xFF)
                stack = code[0] >= 0xC0 and code[0] & 7 in (0, 1, 4, 5, 7) and code[0] not in (0xE0, 0xF0, 0xE8, 0xF8, 0xE9, 0xF9)
                sp = ram() if stack else rng.randrange(0x10000)
                pc = rng.randrange(0xC000, 0xC100)
                a1, a2 = byte(), byte()
                if code[0] in (0xE0, 0xF0): a1 = rng.randrange(0x80, 0xFF)
                if code[0] in (0x08, 0xEA, 0xFA): a2 = rng.randrange(0xC2, 0xDD)
                mem = {}
                for i, v in enumerate(list(code) + [a1, a2]): mem[pc + i] = v
                hl, bc, de = regs["h"] << 8 | regs["l"], regs["b"] << 8 | regs["c"], regs["d"] << 8 | regs["e"]
                for a in (hl, bc, de, a2 << 8 | a1, sp, sp + 1, 0xFF00 + regs["c"], 0xFF00 + a1):
                    if (0xC200 <= a < 0xDE00 or 0xFF80 <= a < 0xFFFF) and a not in mem: mem[a] = byte()
                start = dict(mem)
                cpu = Cpu(regs, sp, pc, mem)
                t = cpu.step()
                num = lambda d: ",".join(f"{k},{v}" for k, v in d.items())
                order = "afbcdehl"
                f.write("{{%s,%d,%d},{%s},{%s,%d,%d},{%s},%d},\n" % (
                    ",".join(str(regs[k]) for k in order), sp, pc, num(start),
                    ",".join(str(cpu.r[k]) for k in order), cpu.sp, cpu.pc, num(cpu.writes), t))
        f.write("}\n")


if __name__ == "__main__":
    main()
