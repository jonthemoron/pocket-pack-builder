-- Game Boy and Game Boy Color core for Hold My Items packs.
-- core.lua is built by tools/gen_core.py from tools/core_template.lua: edit those two, not core.lua.
--
-- The picture is kept as "strips": 8 pixels packed into two bytes (low and high colour bit),
-- 20 strips per line. That is how the hardware stores tiles, and one particle draws one strip.
-- Game Boy Color games fill M.pix instead: one colour per pixel, 160 per line.

---------------------------------------------------------------- lookup tables
-- 8-bit logic through tables is faster here than calling bit32.
local AND, OR, XOR, NOT, HALF, SWAP, REV, SIGN = {}, {}, {}, {}, {}, {}, {}, {}
for a = 0, 255 do
    local ra, ro, rx = {}, {}, {}
    for b = 0, 255 do
        ra[b] = bit32.band(a, b)
        ro[b] = bit32.bor(a, b)
        rx[b] = bit32.bxor(a, b)
    end
    AND[a], OR[a], XOR[a] = ra, ro, rx
    NOT[a] = 255 - a
    HALF[a] = bit32.rshift(a, 1)
    SWAP[a] = (a % 16) * 16 + bit32.rshift(a, 4)
    SIGN[a] = a > 127 and a - 256 or a
    local r, v = 0, a
    for _ = 1, 8 do
        r = r * 2 + v % 2
        v = bit32.rshift(v, 1)
    end
    REV[a] = r
end
local SHL, SHR = {}, {}     -- SHL[n][v] = (v << n) & 255, SHR[n][v] = v >> n
for n = 0, 8 do
    SHL[n], SHR[n] = {}, {}
    for v = 0, 255 do
        SHL[n][v] = bit32.band(bit32.lshift(v, n), 255)
        SHR[n][v] = bit32.rshift(v, n)
    end
end

-- A palette maps the 4 colours to 4 shades. Each output bit plane is therefore one of the 16
-- possible functions of the two input planes; bit c of the index is the output for colour c.
local PLANE = {
    [0] = function() return 0 end,
    function(l, h) return NOT[OR[l][h]] end,
    function(l, h) return AND[l][NOT[h]] end,
    function(_, h) return NOT[h] end,
    function(l, h) return AND[h][NOT[l]] end,
    function(l) return NOT[l] end,
    function(l, h) return XOR[l][h] end,
    function(l, h) return NOT[AND[l][h]] end,
    function(l, h) return AND[l][h] end,
    function(l, h) return NOT[XOR[l][h]] end,
    function(l) return l end,
    function(l, h) return OR[l][NOT[h]] end,
    function(_, h) return h end,
    function(l, h) return OR[h][NOT[l]] end,
    function(l, h) return OR[l][h] end,
    function() return 255 end,
}
local PAL_LO, PAL_HI = {}, {}
for p = 0, 255 do
    local lo, hi, v, bit = 0, 0, p, 1
    for _ = 0, 3 do
        local s = v % 4
        v = (v - s) / 4
        if s % 2 == 1 then lo = lo + bit end
        if s >= 2 then hi = hi + bit end
        bit = bit * 2
    end
    PAL_LO[p], PAL_HI[p] = PLANE[lo], PLANE[hi]
end

-- NIB[low * 16 + high + 1] = the 4 colours (1 to 4) of the pixels in two half bytes, from left to right
local NIB = {}
for l = 0, 15 do
    for h = 0, 15 do
        local q, b = {}, 8
        for i = 1, 4 do
            q[i] = (AND[l][b] ~= 0 and 1 or 0) + (AND[h][b] ~= 0 and 2 or 0) + 1
            b = b / 2
        end
        NIB[l * 16 + h + 1] = q
    end
end
local HIGH, LOW = {}, {}    -- byte to half byte: HIGH[v] = (v >> 4), LOW[v] = v & 15
for v = 0, 255 do HIGH[v], LOW[v] = SHR[4][v], v % 16 end

local NEVER = 1073741824

---------------------------------------------------------------- machine
-- cart.bank(n) returns 16 KiB as a table with indices 1..16384; cart.banks is the bank count.
-- Optional: cart.color = true for Game Boy Color games, cart.rgb(v) turns their 15-bit colours into something else,
-- cart.now() returns the time in seconds for the clock chip and cart.clock is the table that keeps its state.
local function newMachine(cart)
    local M = { lo = {}, hi = {}, serial = {}, ramWrites = 0 }
    local outLo, outHi = M.lo, M.hi
    for i = 1, 2880 do outLo[i], outHi[i] = 0, 0 end
    local cgb = cart.color == true

    -- CPU registers. Flags are kept in a lazy form:
    --   Z is set when fZ == 0, H is bit 4 of hx ~ hy ~ hr, fN and fC are 0 or 1
    local A, B, C, D, E, H, L = 0x01, 0x00, 0x13, 0x00, 0xD8, 0x01, 0x4D
    local SP, PC = 0xFFFE, 0x0100
    if cgb then A, B, C, D, E, H, L = 0x11, 0x00, 0x00, 0xFF, 0x56, 0x00, 0x0D end
    local fZ, fN, fC, hx, hy, hr = 0, 0, 1, 16, 0, 0
    local IME, halted, skipInt = false, false, false
    local cyc, nextEvt = 0, 0       -- time in machine cycles (4 clocks)

    -- memory; behind the normal 64 KiB are the second video bank (0x10000) and work memory banks 2 to 7 (0x12000)
    local mem = {}
    for i = 0, cgb and 0x17FFF or 65535 do mem[i] = 0 end
    local vOff, wOff = 0, 0         -- added to an address in switchable memory
    local speed, speedArmed = 1, false
    local rom0, romb = {}, cart.bank(1 % cart.banks)
    do
        local b = cart.bank(0)
        for i = 1, 16384 do rom0[i - 1] = b[i] end
    end
    local sram = cart.sram
    local ramOn, ramBase = false, 0
    local bankLo, bankHi, bankMode = 1, 0, 0
    local mapper, romBanks, ramSize = cart.mapper, cart.banks, cart.ramSize

    -- interrupts, timer, joypad
    local IF, IE = 1, 0
    local divBase = 0
    local timerOn, timerPer, tima, tma, timaAt = false, 256, 0, 0, 0
    local evtTimer = NEVER
    local evtSerial = NEVER                 -- when a byte sent over the link cable has arrived
    local inFrame = false
    local keysDir, keysBtn, joySel = 15, 15, 48

    -- picture
    local LCDC, STAT, SCY, SCX, LY, LYC = 0x91, 0, 0, 0, 0, 0
    local BGP, OBP0, OBP1, WY, WX = 0xFC, 0xFF, 0xFF, 0, 0
    local lineAt, phase, evtPPU = 0, 1, 63
    local winLine, frameAt, frameDone, rendering = 0, 0, false, true
    local oamDirty, oamTall = true, false
    local pix, colors, palBytes, rgb, bgUnder, taken
    local spriteMark = 0
    local dmaSrc, dmaDst, dmaLeft = 0, 0, 0         -- blocks of 16 bytes still to copy, one per line
    if cgb then
        rgb = cart.rgb or function(v) return v end
        pix, bgUnder, taken = {}, {}, {}
        M.pix = pix
        for i = 1, 23040 do pix[i] = rgb(0x7FFF) end
        for x = 1, 160 do bgUnder[x], taken[x] = 1, 0 end
        -- palettes 1 to 8 are for the background, 9 to 16 for sprites
        colors, palBytes = {}, {}
        for i = 1, 16 do colors[i] = { rgb(0x7FFF), rgb(0x7FFF), rgb(0x7FFF), rgb(0x7FFF) } end
        for i = 0, 127 do palBytes[i] = i % 2 == 0 and 0xFF or 0x7F end
    end

    ------------------------------------------------------------ picture
    local bl, bh, tl, th, occ = {}, {}, {}, {}, {}
    for i = 0, 24 do bl[i], bh[i], tl[i], th[i], occ[i] = 0, 0, 0, 0, 0 end
    local lineSprites, lineCount = {}, {}
    for y = 0, 143 do lineSprites[y], lineCount[y] = {}, 0 end

    -- per line: the first 10 sprites in OAM order, then sorted by x (stable), as the hardware does.
    -- A Game Boy Color leaves them in OAM order.
    local function indexSprites(tall)
        oamDirty, oamTall = false, tall
        for y = 0, 143 do lineCount[y] = 0 end
        local h = tall and 16 or 8
        for s = 0xFE00, 0xFE9C, 4 do
            local y0 = mem[s] - 16
            if y0 > -h and y0 < 144 then
                local x = mem[s + 1]
                for y = (y0 < 0 and 0 or y0), (y0 + h > 144 and 143 or y0 + h - 1) do
                    local n = lineCount[y]
                    if n < 10 then
                        local list = lineSprites[y]
                        local i = n
                        while i > 0 and not cgb and mem[list[i] + 1] > x do
                            list[i + 1] = list[i]
                            i = i - 1
                        end
                        list[i + 1] = s
                        lineCount[y] = n + 1
                    end
                end
            end
        end
    end

    local function fetchTiles(map, tx, row, count, unsigned)
        local fy = row % 8
        local ma = map + (row - fy) * 4
        fy = fy * 2
        for i = 0, count - 1 do
            local t = mem[ma + (tx + i) % 32]
            local ad
            if unsigned or t > 127 then ad = 0x8000 + t * 16 + fy else ad = 0x9000 + t * 16 + fy end
            tl[i], th[i] = mem[ad], mem[ad + 1]
        end
    end

    local function putSprite(c, i, m, sl, sh, behind)
        local o = occ[c]
        local vis = AND[m][NOT[o]]
        occ[c] = OR[o][m]
        if behind then vis = AND[vis][NOT[OR[bl[c]][bh[c]]]] end
        if vis ~= 0 then
            local keep = NOT[vis]
            outLo[i] = AND[outLo[i]][keep] + AND[sl][vis]
            outHi[i] = AND[outHi[i]][keep] + AND[sh][vis]
        end
    end

    local function renderLine()
        local y = LY
        local base = y * 20 + 1
        local lcdc = LCDC
        local unsigned = AND[lcdc][16] ~= 0
        if lcdc % 2 == 1 then
            local fx = SCX % 8
            fetchTiles(AND[lcdc][8] ~= 0 and 0x9C00 or 0x9800, (SCX - fx) / 8, (y + SCY) % 256, 21, unsigned)
            if fx == 0 then
                for c = 0, 19 do bl[c], bh[c] = tl[c], th[c] end
            else
                local l, r = SHL[fx], SHR[8 - fx]
                for c = 0, 19 do
                    bl[c] = l[tl[c]] + r[tl[c + 1]]
                    bh[c] = l[th[c]] + r[th[c + 1]]
                end
            end
            if AND[lcdc][32] ~= 0 and y >= WY and WX < 167 then
                local wx = WX - 7
                local f = wx % 8
                local c0 = (wx - f) / 8
                fetchTiles(AND[lcdc][64] ~= 0 and 0x9C00 or 0x9800, 0, winLine, 21, unsigned)
                winLine = winLine + 1
                if f == 0 then
                    for c = c0, 19 do bl[c], bh[c] = tl[c - c0], th[c - c0] end
                else
                    local l, r = SHL[8 - f], SHR[f]
                    local keep = 255 - r[255]
                    if c0 >= 0 then
                        bl[c0] = AND[bl[c0]][keep] + r[tl[0]]
                        bh[c0] = AND[bh[c0]][keep] + r[th[0]]
                    end
                    for c = c0 + 1, 19 do
                        bl[c] = l[tl[c - c0 - 1]] + r[tl[c - c0]]
                        bh[c] = l[th[c - c0 - 1]] + r[th[c - c0]]
                    end
                end
            end
        else
            for c = 0, 19 do bl[c], bh[c] = 0, 0 end
        end

        if BGP == 0xE4 then
            for c = 0, 19 do outLo[base + c], outHi[base + c] = bl[c], bh[c] end
        else
            local pl, ph = PAL_LO[BGP], PAL_HI[BGP]
            for c = 0, 19 do
                local l, h = bl[c], bh[c]
                outLo[base + c], outHi[base + c] = pl(l, h), ph(l, h)
            end
        end

        if AND[lcdc][2] ~= 0 then
            local tall = AND[lcdc][4] ~= 0
            if oamDirty or tall ~= oamTall then indexSprites(tall) end
            local n = lineCount[y]
            if n > 0 then
                for c = 0, 19 do occ[c] = 0 end
                local list = lineSprites[y]
                for k = 1, n do
                    local s = list[k]
                    local row, x, t, at = y - mem[s] + 16, mem[s + 1] - 8, mem[s + 2], mem[s + 3]
                    if AND[at][64] ~= 0 then row = (tall and 15 or 7) - row end
                    if tall then t = t - t % 2 end
                    local ad = 0x8000 + t * 16 + row * 2
                    local l, h = mem[ad], mem[ad + 1]
                    if AND[at][32] ~= 0 then l, h = REV[l], REV[h] end
                    local m = OR[l][h]
                    if m ~= 0 and x > -8 and x < 160 then
                        local p = AND[at][16] ~= 0 and OBP1 or OBP0
                        local sl, sh = PAL_LO[p](l, h), PAL_HI[p](l, h)
                        local behind = at > 127
                        local f = x % 8
                        local c = (x - f) / 8
                        if f == 0 then
                            putSprite(c, base + c, m, sl, sh, behind)
                        else
                            local r, q = SHR[f], SHL[8 - f]
                            if c >= 0 then putSprite(c, base + c, r[m], r[sl], r[sh], behind) end
                            if c < 19 then putSprite(c + 1, base + c + 1, q[m], q[sl], q[sh], behind) end
                        end
                    end
                end
            end
        end
    end

    ------------------------------------------------------------ picture in colour
    -- draws tiles from screen position sx (can be left of the screen) to the right edge
    local function colorTiles(map, tx, row, sx, unsigned, base, under)
        local fy = row % 8
        local ma = map + (row - fy) * 4
        for x = sx, 159, 8 do
            local m = ma + tx
            tx = tx == 31 and 0 or tx + 1
            local t, at = mem[m], mem[m + 0x8000]
            local ad = ((unsigned or t > 127) and 0x8000 or 0x9000) + t * 16 + (AND[at][64] ~= 0 and 7 - fy or fy) * 2
            if AND[at][8] ~= 0 then ad = ad + 0x8000 end
            local l, h = mem[ad], mem[ad + 1]
            if AND[at][32] ~= 0 then l, h = REV[l], REV[h] end
            local c = colors[at % 8 + 1]
            local p, q = NIB[HIGH[l] * 16 + HIGH[h] + 1], NIB[LOW[l] * 16 + LOW[h] + 1]
            if x >= 0 and x < 153 then
                local o = base + x
                pix[o], pix[o + 1], pix[o + 2], pix[o + 3] = c[p[1]], c[p[2]], c[p[3]], c[p[4]]
                pix[o + 4], pix[o + 5], pix[o + 6], pix[o + 7] = c[q[1]], c[q[2]], c[q[3]], c[q[4]]
            else
                for i = 0, 7 do
                    if x + i >= 0 and x + i < 160 then
                        pix[base + x + i] = c[i < 4 and p[i + 1] or q[i - 3]]
                    end
                end
            end
            if under then               -- 1: sprites are always in front, 2 to 4: colour, 6 to 8: with priority
                local over = at > 127 and 4 or 0
                for i = 0, 7 do
                    if x + i >= 0 and x + i < 160 then
                        local v = i < 4 and p[i + 1] or q[i - 3]
                        bgUnder[x + i + 1] = v == 1 and 1 or v + over
                    end
                end
            end
        end
    end

    local function renderColor()
        local y, lcdc = LY, LCDC
        local base = y * 160 + 1
        local unsigned = AND[lcdc][16] ~= 0
        local n, tall = 0, AND[lcdc][4] ~= 0
        if AND[lcdc][2] ~= 0 then
            if oamDirty or tall ~= oamTall then indexSprites(tall) end
            n = lineCount[y]
        end
        local fx = SCX % 8
        local window = AND[lcdc][32] ~= 0 and y >= WY and WX < 167
        if not window or WX > 7 then
            colorTiles(AND[lcdc][8] ~= 0 and 0x9C00 or 0x9800, (SCX - fx) / 8, (y + SCY) % 256, -fx, unsigned, base, n > 0)
        end
        if window then
            colorTiles(AND[lcdc][64] ~= 0 and 0x9C00 or 0x9800, 0, winLine, WX - 7, unsigned, base, n > 0)
            winLine = winLine + 1
        end
        if n == 0 then return end
        spriteMark = spriteMark + 1     -- marks pixels of this line that already have a sprite
        local line = spriteMark
        local list, master = lineSprites[y], lcdc % 2 == 1
        for k = 1, n do
            local s = list[k]
            local row, x, t, at = y - mem[s] + 16, mem[s + 1] - 8, mem[s + 2], mem[s + 3]
            if x > -8 and x < 160 then
                if AND[at][64] ~= 0 then row = (tall and 15 or 7) - row end
                if tall then t = t - t % 2 end
                local ad = (AND[at][8] ~= 0 and 0x10000 or 0x8000) + t * 16 + row * 2
                local l, h = mem[ad], mem[ad + 1]
                if OR[l][h] ~= 0 then
                    if AND[at][32] ~= 0 then l, h = REV[l], REV[h] end
                    local c = colors[at % 8 + 9]
                    local p, q = NIB[HIGH[l] * 16 + HIGH[h] + 1], NIB[LOW[l] * 16 + LOW[h] + 1]
                    local limit = not master and 9 or at > 127 and 2 or 6
                    for i = (x < 0 and -x or 0), (x > 152 and 159 - x or 7) do
                        local v = i < 4 and p[i + 1] or q[i - 3]
                        local at1 = x + i + 1
                        if v > 1 and taken[at1] ~= line then
                            taken[at1] = line
                            if bgUnder[at1] < limit then pix[base + x + i] = c[v] end
                        end
                    end
                end
            end
        end
    end

    local function blank()
        if cgb then
            local white = rgb(0x7FFF)
            for i = 1, 23040 do pix[i] = white end
            return
        end
        for i = 1, 2880 do outLo[i], outHi[i] = 0, 0 end
    end

    -- filled in below: copies one block of 16 bytes into video memory
    local dmaBlock

    local function raise(bit)
        if AND[IF][bit] == 0 then IF = IF + bit end
        nextEvt = 0
    end

    local function ppuEvent()
        if LCDC < 128 then                          -- screen off: only keep the frame rate going
            evtPPU = evtPPU + 17556 * speed
            frameDone = true
            if rendering then blank() end
        elseif phase == 1 then                      -- end of the visible part of a line
            if rendering then
                if cgb then renderColor() else renderLine() end
            elseif AND[LCDC][32] ~= 0 and (cgb or LCDC % 2 == 1) and LY >= WY and WX < 167 then
                winLine = winLine + 1
            end
            if AND[STAT][8] ~= 0 then raise(2) end
            phase = 0
            evtPPU = evtPPU + 51 * speed
            if dmaLeft > 0 then dmaBlock() end
        else                                        -- start of the next line
            LY = LY + 1
            if LY > 153 then
                LY = 0
                winLine = 0
            end
            lineAt = evtPPU
            if LY < 144 then
                if AND[STAT][32] ~= 0 then raise(2) end
                phase = 1
                evtPPU = evtPPU + 63 * speed
            else
                if LY == 144 then
                    raise(1)
                    if AND[STAT][16] ~= 0 then raise(2) end
                    frameDone = true
                end
                evtPPU = evtPPU + 114 * speed
            end
            if LY == LYC and AND[STAT][64] ~= 0 then raise(2) end
        end
    end

    ------------------------------------------------------------ timer
    local function timaNow()
        if not timerOn then return tima end
        local d = cyc - timaAt
        local v = tima + (d - d % timerPer) / timerPer
        return v > 255 and 255 or v
    end
    local function timerSchedule()
        evtTimer = timerOn and timaAt + (256 - tima) * timerPer or NEVER
        nextEvt = 0
    end
    local function timerEvent()
        timaAt = evtTimer
        tima = tma
        raise(4)
        timerSchedule()
    end

    ------------------------------------------------------------ cartridge
    local function selectRom(n)
        romb = cart.bank(n % romBanks)
    end
    -- clock chip: "base" is the time at which it would have been at zero, "held" its seconds while it is stopped
    local now, clock, latched, latchWas = cart.now, cart.clock, {}, 1
    for i = 8, 12 do latched[i] = 0 end
    if now and clock and not clock.base then clock.base = math.floor(now()) end
    local function clockSeconds()
        local s = clock.held or math.floor(now()) - clock.base
        if s < 0 then s = 0 end
        if s >= 44236800 then               -- 512 days
            s = s % 44236800
            clock.carry = true
            if clock.held then clock.held = s else clock.base = math.floor(now()) - s end
        end
        return s
    end
    local function clockParts(to)
        local s = clockSeconds()
        local days = math.floor(s / 86400)
        to[8], to[9], to[10] = s % 60, math.floor(s / 60) % 60, math.floor(s / 3600) % 24
        to[11] = days % 256
        to[12] = (days > 255 and 1 or 0) + (clock.held and 64 or 0) + (clock.carry and 128 or 0)
        return to
    end
    local function clockWrite(reg, v)
        local t = clockParts({})
        latched[reg] = reg < 10 and v % 64 or reg == 10 and v % 32 or reg == 11 and v or AND[v][193]
        t[reg] = latched[reg]
        local s = t[8] + t[9] * 60 + t[10] * 3600 + (t[11] + t[12] % 2 * 256) * 86400
        clock.carry = t[12] > 127
        clock.base = math.floor(now()) - s
        clock.held = AND[t[12]][64] ~= 0 and s or nil
        M.ramWrites = M.ramWrites + 1
    end

    local function mapperWrite(a, v)
        if mapper == 1 then
            if a < 0x2000 then
                ramOn = v % 16 == 10
            elseif a < 0x4000 then
                bankLo = v % 32
                if bankLo == 0 then bankLo = 1 end
                selectRom(bankHi * 32 + bankLo)
            else
                if a < 0x6000 then
                    bankHi = v % 4
                    selectRom(bankHi * 32 + bankLo)
                else
                    bankMode = v % 2
                end
                ramBase = (bankMode == 1 and bankHi * 8192 < ramSize) and bankHi * 8192 or 0
            end
        elseif mapper == 2 then
            if a < 0x4000 then
                if AND[(a - a % 256) / 256][1] == 0 then
                    ramOn = v % 16 == 10
                else
                    v = v % 16
                    selectRom(v == 0 and 1 or v)
                end
            end
        elseif mapper == 3 then
            if a < 0x2000 then
                ramOn = v % 16 == 10
            elseif a < 0x4000 then
                if romBanks <= 128 then v = v % 128 end
                selectRom(v == 0 and 1 or v)
            elseif a < 0x6000 then
                -- 8 to 12 select the clock registers
                if v < 8 then ramBase = ramSize > 0 and (v * 8192) % ramSize or 0 else ramBase = -v end
            else
                if v == 1 and latchWas == 0 and now and clock then clockParts(latched) end
                latchWas = v
            end
        elseif mapper == 5 then
            if a < 0x2000 then
                ramOn = v % 16 == 10
            elseif a < 0x3000 then
                bankLo = v
                selectRom(bankHi * 256 + bankLo)
            elseif a < 0x4000 then
                bankHi = v % 2
                selectRom(bankHi * 256 + bankLo)
            elseif a < 0x6000 then
                ramBase = ramSize > 0 and ((v % 16) * 8192) % ramSize or 0
            end
        end
    end
    local function ramRead(a)
        if not ramOn then return 255 end
        if ramBase < 0 then return latched[-ramBase] or 255 end
        if mapper == 2 then return 240 + (sram[a % 512 + 1] or 15) end
        return sram[ramBase + a - 0x9FFF] or 255
    end
    local function ramWrite(a, v)
        if not ramOn then return end
        if ramBase < 0 then
            if now and clock and latched[-ramBase] then clockWrite(-ramBase, v) end
            return
        end
        M.ramWrites = M.ramWrites + 1
        if mapper == 2 then
            sram[a % 512 + 1] = v % 16
        elseif ramBase + a - 0xA000 < ramSize then
            sram[ramBase + a - 0x9FFF] = v
        end
    end

    ------------------------------------------------------------ sound
    -- Nothing is synthesised. A note's settings are kept when it starts, and M.voices works out what each
    -- channel sounds like now, so the frontend can play something close.
    local soundTime = 0                 -- seconds at cyc = 0
    local voice = { {}, {}, {}, {} }
    local function seconds() return soundTime + cyc / (1048576 * speed) end
    local function note(ch)
        local v, r = voice[ch], 0xFF0B + ch * 5
        v.at, v.started = seconds(), true
        if ch == 3 then
            v.lenOn, v.len = AND[mem[0xFF1E]][64] ~= 0, (256 - mem[0xFF1B]) / 256
        else
            local e = mem[r + 2]
            v.vol, v.up, v.per = (e - e % 16) / 16, AND[e][8] ~= 0, e % 8
            v.lenOn, v.len = AND[mem[r + 4]][64] ~= 0, (64 - mem[r + 1] % 64) / 256
            v.duty = (mem[r + 1] - mem[r + 1] % 64) / 64
        end
        if ch == 1 then
            local w = mem[0xFF10]
            v.sweep, v.down, v.shift = (w - w % 16) / 16 % 8, AND[w][8] ~= 0, w % 8
            v.x = (mem[0xFF14] % 8) * 256 + mem[0xFF13]
        end
    end
    -- out[ch] = { on, freq, volume 0..1, started since the last call, duty (1, 2) or seconds the note lasts (3, 4),
    --            short noise (4), volume when it started }
    -- freq is the tone in Hz, or for channel 4 the clock of its noise
    function M.voices(out)
        local now, power = seconds(), mem[0xFF26] > 127
        local route, master = mem[0xFF25], mem[0xFF24]
        local left, right = (AND[master][112] / 16 + 1) / 8, (master % 8 + 1) / 8
        for ch = 1, 4 do
            local v, o, r = voice[ch], out[ch] or {}, 0xFF0B + ch * 5
            out[ch] = o
            local t, vol, freq, last = now - (v.at or now), 0, 0, 1e9
            if v.lenOn then last = v.len end
            if ch == 3 then
                local s = AND[mem[0xFF1C]][96] / 32
                vol = mem[0xFF1A] > 127 and (s == 1 and 1 or s == 2 and 0.5 or s == 3 and 0.25 or 0) or 0
                freq = 65536 / (2048 - (mem[0xFF1E] % 8) * 256 - mem[0xFF1D])
            else
                if v.vol then
                    local steps = v.per > 0 and math.floor(t * 64 / v.per) or 0
                    vol = math.max(0, math.min(15, v.vol + (v.up and steps or -steps))) / 15
                    if not v.up and v.per > 0 then last = math.min(last, v.vol * v.per / 64) end
                end
                if mem[r + 2] < 8 then vol = 0 end          -- the channel is switched off
                if ch == 4 then
                    local n = mem[0xFF22]
                    local div = n % 8
                    freq = 524288 / (div == 0 and 0.5 or div) / 2 ^ ((n - n % 16) / 16 + 1)
                    o[6] = AND[n][8] ~= 0
                else
                    local x = (mem[r + 4] % 8) * 256 + mem[r + 3]
                    if ch == 1 and v.x and v.sweep > 0 and v.shift > 0 then
                        x = v.x
                        for _ = 1, math.min(64, math.floor(t * 128 / v.sweep)) do
                            local d = math.floor(x / 2 ^ v.shift)
                            x = v.down and x - d or x + d
                            if x > 2047 then vol, last = 0, 0 break end
                        end
                    end
                    freq = 131072 / (2048 - x)
                end
            end
            local side = (AND[route][2 ^ (ch - 1)] ~= 0 and right or 0)
            local other = (AND[route][2 ^ (ch + 3)] ~= 0 and left or 0)
            local heard = power and v.at and (side > other and side or other) or 0
            local first = ch == 3 and vol or (v.vol or 0) / 15
            if ch ~= 3 and mem[r + 2] < 8 then first = 0 end
            o[7] = first * heard                            -- the volume when the note started
            vol = vol * heard
            if t >= last then vol = 0 end
            o[1], o[2], o[3], o[4] = vol > 0, freq, vol, v.started or false
            o[5] = ch < 3 and (mem[r + 1] - mem[r + 1] % 64) / 64 or last
            v.started = false
        end
        return out
    end

    ------------------------------------------------------------ memory map
    local function ioRead(a)
        if a == 0xFF44 then
            return LY
        elseif a == 0xFF41 then
            local mode = 0
            if LCDC > 127 then
                local d = cyc - lineAt
                mode = LY > 143 and 1 or d < 20 * speed and 2 or d < 63 * speed and 3 or 0
            end
            return 128 + STAT + (LY == LYC and 4 or 0) + mode
        elseif a == 0xFF00 then
            local v = 15
            if joySel < 32 then v = AND[v][keysBtn] end
            if joySel % 32 < 16 then v = AND[v][keysDir] end
            return 192 + joySel + v
        elseif a == 0xFF04 then
            local d = cyc - divBase
            return ((d - d % 64) / 64) % 256
        elseif a == 0xFF05 then
            return timaNow()
        elseif a == 0xFF0F then
            return 224 + IF
        elseif a == 0xFF26 then
            return mem[a] > 127 and 240 or 112
        elseif a == 0xFF40 then return LCDC
        elseif a == 0xFF42 then return SCY
        elseif a == 0xFF43 then return SCX
        elseif a == 0xFF45 then return LYC
        elseif a == 0xFF47 then return BGP
        elseif a == 0xFF48 then return OBP0
        elseif a == 0xFF49 then return OBP1
        elseif a == 0xFF4A then return WY
        elseif a == 0xFF4B then return WX
        elseif a == 0xFF06 then return tma
        elseif a == 0xFF07 then return 248 + mem[a]
        elseif a == 0xFF02 then return 126 + mem[a]
        elseif a == 0xFF01 or a == 0xFF46 or (a >= 0xFF10 and a < 0xFF40) then return mem[a]
        elseif cgb then
            if a == 0xFF4D then return (speed == 2 and 254 or 126) + (speedArmed and 1 or 0)
            elseif a == 0xFF4F then return vOff == 0 and 254 or 255
            elseif a == 0xFF55 then return (dmaLeft > 0 and 0 or 128) + mem[a]
            elseif a == 0xFF68 or a == 0xFF6A then return OR[mem[a]][64]
            elseif a == 0xFF69 then return palBytes[mem[0xFF68] % 64]
            elseif a == 0xFF6B then return palBytes[64 + mem[0xFF6A] % 64]
            elseif a == 0xFF70 then return 248 + mem[a]
            end
        end
        return 255
    end

    local function rd(a)
        if a < 0x4000 then return rom0[a] end
        if a < 0x8000 then return romb[a - 0x3FFF] end
        if a < 0xA000 then return mem[a + vOff] end
        if a < 0xC000 then return ramRead(a) end
        if a < 0xD000 then return mem[a] end
        if a < 0xE000 then return mem[a + wOff] end
        if a < 0xFE00 then return mem[a < 0xF000 and a - 0x2000 or a - 0x2000 + wOff] end
        if a < 0xFF00 then return a < 0xFEA0 and mem[a] or 255 end
        if a < 0xFF80 then return ioRead(a) end
        if a < 0xFFFF then return mem[a] end
        if a == 0xFFFF then return IE end
        return rom0[a - 0x10000]
    end

    local IOW = {
        [0xFF00] = function(v) joySel = AND[v][48] end,
        [0xFF02] = function(v)
            mem[0xFF02] = AND[v][129]
            if v > 127 and v % 2 == 1 and M.link then
                -- this console sends the clock: the 8 bits take 1024 cycles, or 32 when a colour game asks for more speed
                evtSerial = cyc + (cgb and AND[v][2] ~= 0 and 32 or 1024)
                nextEvt = 0
            elseif v > 127 and v % 2 == 1 then      -- no cable connected: 8 one bits come back
                local s = M.serial
                if #s < 4096 then s[#s + 1] = mem[0xFF01] end
                mem[0xFF01] = 255
                mem[0xFF02] = 1
                raise(8)
            end
        end,
        [0xFF04] = function()
            divBase = cyc
            if timerOn then
                tima = timaNow()
                timaAt = cyc
                timerSchedule()
            end
        end,
        [0xFF05] = function(v)
            tima, timaAt = v, cyc
            timerSchedule()
        end,
        [0xFF06] = function(v) tma = v end,
        [0xFF07] = function(v)
            tima = timaNow()
            timaAt = cyc
            mem[0xFF07] = v % 8
            timerOn = AND[v][4] ~= 0
            local s = v % 4
            timerPer = s == 0 and 256 or s == 1 and 4 or s == 2 and 16 or 64
            timerSchedule()
        end,
        [0xFF0F] = function(v)
            IF = v % 32
            nextEvt = 0
        end,
        [0xFF14] = function(v) mem[0xFF14] = v if v > 127 then note(1) end end,
        [0xFF19] = function(v) mem[0xFF19] = v if v > 127 then note(2) end end,
        [0xFF1E] = function(v) mem[0xFF1E] = v if v > 127 then note(3) end end,
        [0xFF23] = function(v) mem[0xFF23] = v if v > 127 then note(4) end end,
        [0xFF40] = function(v)
            local was = LCDC
            LCDC = v
            if was > 127 and v < 128 then
                LY, winLine = 0, 0
                evtPPU = frameAt + 17556 * speed
                if evtPPU <= cyc then evtPPU = cyc + 1 end
                nextEvt = 0
            elseif was < 128 and v > 127 then
                LY, winLine, lineAt, phase = 0, 0, cyc, 1
                evtPPU = cyc + 63 * speed
                if LYC == 0 and AND[STAT][64] ~= 0 then raise(2) end
                nextEvt = 0
            end
        end,
        [0xFF41] = function(v) STAT = AND[v][120] end,
        [0xFF42] = function(v) SCY = v end,
        [0xFF43] = function(v) SCX = v end,
        [0xFF44] = function() end,
        [0xFF45] = function(v)
            LYC = v
            if LCDC > 127 and LY == v and AND[STAT][64] ~= 0 then raise(2) end
        end,
        [0xFF46] = function(v)
            mem[0xFF46] = v
            local src = v * 256
            for i = 0, 159 do mem[0xFE00 + i] = rd(src + i) end
            oamDirty = true
        end,
        [0xFF47] = function(v) BGP = v end,
        [0xFF48] = function(v) OBP0 = v end,
        [0xFF49] = function(v) OBP1 = v end,
        [0xFF4A] = function(v) WY = v end,
        [0xFF4B] = function(v) WX = v end,
    }

    if cgb then
        dmaBlock = function()
            for i = 0, 15 do mem[0x8000 + (dmaDst + i) % 0x2000 + vOff] = rd((dmaSrc + i) % 65536) end
            dmaSrc, dmaDst, dmaLeft = (dmaSrc + 16) % 65536, (dmaDst + 16) % 0x2000, dmaLeft - 1
            mem[0xFF55] = dmaLeft > 0 and dmaLeft - 1 or 127
            cyc = cyc + 8 * speed
        end
        mem[0xFF55] = 127
        IOW[0xFF4D] = function(v) speedArmed = v % 2 == 1 end
        IOW[0xFF4F] = function(v) vOff = v % 2 * 0x8000 end
        IOW[0xFF51] = function(v) dmaSrc = v * 256 + dmaSrc % 256 end
        IOW[0xFF52] = function(v) dmaSrc = dmaSrc - dmaSrc % 256 + v - v % 16 end
        IOW[0xFF53] = function(v) dmaDst = v % 32 * 256 + dmaDst % 256 end
        IOW[0xFF54] = function(v) dmaDst = dmaDst - dmaDst % 256 + v - v % 16 end
        IOW[0xFF55] = function(v)
            if v < 128 and dmaLeft > 0 then         -- stops a copy that runs line by line
                dmaLeft = 0
                return
            end
            dmaLeft = v % 128 + 1
            mem[0xFF55] = dmaLeft - 1
            if v < 128 then
                while dmaLeft > 0 do dmaBlock() end
            elseif LCDC < 128 or (phase == 0 and LY < 144) then
                dmaBlock()
            end
        end
        -- palette memory: an index that can step forward by itself, and the two bytes of each colour
        local function palette(index, first)
            return function(v)
                local i = mem[index]
                local b = first + i % 64
                palBytes[b] = v
                if i > 127 then mem[index] = 128 + (i + 1) % 64 end
                local lo = b - b % 2
                local c = lo / 2 % 4
                colors[(lo / 2 - c) / 4 + 1][c + 1] = rgb(palBytes[lo] + palBytes[lo + 1] % 128 * 256)
            end
        end
        IOW[0xFF69] = palette(0xFF68, 0)
        IOW[0xFF6B] = palette(0xFF6A, 64)
        IOW[0xFF70] = function(v)
            v = v % 8
            mem[0xFF70] = v
            wOff = v < 2 and 0 or 0x3000 + v * 0x1000
        end
    end

    -- the STOP instruction changes the speed when the game asked for that before
    local function stop()
        if speedArmed then
            speedArmed = false
            local f = speed == 1 and 2 or 0.5
            speed = 3 - speed
            evtPPU = cyc + math.ceil((evtPPU - cyc) * f)
            lineAt = cyc - math.floor((cyc - lineAt) * f)
            frameAt = cyc - math.floor((cyc - frameAt) * f)
            divBase = cyc
            nextEvt = 0
        end
        return 1
    end

    local function wr(a, v)
        if a < 0x8000 then
            mapperWrite(a, v)
        elseif a < 0xA000 then
            mem[a + vOff] = v
        elseif a < 0xC000 then
            ramWrite(a, v)
        elseif a < 0xD000 then
            mem[a] = v
        elseif a < 0xE000 then
            mem[a + wOff] = v
        elseif a < 0xFE00 then
            mem[a < 0xF000 and a - 0x2000 or a - 0x2000 + wOff] = v
        elseif a < 0xFF00 then
            if a < 0xFEA0 then
                mem[a] = v
                oamDirty = true
            end
        elseif a < 0xFF80 then
            local f = IOW[a]
            if f then f(v) else mem[a] = v end
        elseif a < 0xFFFF then
            mem[a] = v
        else
            IE = v
            nextEvt = 0
        end
    end

    ------------------------------------------------------------ CPU
    local function getF()
        return (fZ == 0 and 128 or 0) + fN * 64 + AND[XOR[XOR[hx][hy]][hr]][16] * 2 + fC * 16
    end
    local function setF(v)
        fZ = v > 127 and 0 or 1
        fN = AND[v][64] ~= 0 and 1 or 0
        hx, hy, hr = AND[v][32] ~= 0 and 16 or 0, 0, 0
        fC = AND[v][16] ~= 0 and 1 or 0
    end
    local function push(v)
        local lo = v % 256
        local s = SP == 0 and 65535 or SP - 1
        wr(s, (v - lo) / 256)
        s = s == 0 and 65535 or s - 1
        wr(s, lo)
        SP = s
    end
    local function pop()
        local s = SP
        SP = s > 65533 and s - 65534 or s + 2
        return rd(s) + rd(s == 65535 and 0 or s + 1) * 256
    end

    local ops, cb = {}, {}
    ops[0x00] = function()
        return 1
    end
    ops[0x10] = function()
        PC = PC + 1 return stop()
    end
    ops[0x76] = function()
        halted = true nextEvt = 0 return 1
    end
    ops[0xF3] = function()
        IME = false return 1
    end
    ops[0xFB] = function()
        if not IME then IME, skipInt, nextEvt = true, true, 0 end return 1
    end
    ops[0xD3] = function()
        return 1
    end
    ops[0xDB] = function()
        return 1
    end
    ops[0xDD] = function()
        return 1
    end
    ops[0xE3] = function()
        return 1
    end
    ops[0xE4] = function()
        return 1
    end
    ops[0xEB] = function()
        return 1
    end
    ops[0xEC] = function()
        return 1
    end
    ops[0xED] = function()
        return 1
    end
    ops[0xF4] = function()
        return 1
    end
    ops[0xFC] = function()
        return 1
    end
    ops[0xFD] = function()
        return 1
    end
    ops[0xCB] = function()
        local o = rd(PC) PC = PC + 1 return cb[o]()
    end
    ops[0x34] = function()
        local a = H * 256 + L local x = rd(a) local r = x == 255 and 0 or x + 1 wr(a, r) hx, hy, hr = x, 1, r fZ, fN = r, 0 return 3
    end
    ops[0x35] = function()
        local a = H * 256 + L local x = rd(a) local r = x == 0 and 255 or x - 1 wr(a, r) hx, hy, hr = x, 1, r fZ, fN = r, 1 return 3
    end
    ops[0x36] = function()
        wr(H * 256 + L, rd(PC)) PC = PC + 1 return 3
    end
    ops[0x04] = function()
        local x = B local r = x == 255 and 0 or x + 1 B = r hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1
    end
    ops[0x05] = function()
        local x = B local r = x == 0 and 255 or x - 1 B = r hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1
    end
    ops[0x06] = function()
        B = rd(PC) PC = PC + 1 return 2
    end
    ops[0x0C] = function()
        local x = C local r = x == 255 and 0 or x + 1 C = r hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1
    end
    ops[0x0D] = function()
        local x = C local r = x == 0 and 255 or x - 1 C = r hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1
    end
    ops[0x0E] = function()
        C = rd(PC) PC = PC + 1 return 2
    end
    ops[0x14] = function()
        local x = D local r = x == 255 and 0 or x + 1 D = r hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1
    end
    ops[0x15] = function()
        local x = D local r = x == 0 and 255 or x - 1 D = r hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1
    end
    ops[0x16] = function()
        D = rd(PC) PC = PC + 1 return 2
    end
    ops[0x1C] = function()
        local x = E local r = x == 255 and 0 or x + 1 E = r hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1
    end
    ops[0x1D] = function()
        local x = E local r = x == 0 and 255 or x - 1 E = r hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1
    end
    ops[0x1E] = function()
        E = rd(PC) PC = PC + 1 return 2
    end
    ops[0x24] = function()
        local x = H local r = x == 255 and 0 or x + 1 H = r hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1
    end
    ops[0x25] = function()
        local x = H local r = x == 0 and 255 or x - 1 H = r hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1
    end
    ops[0x26] = function()
        H = rd(PC) PC = PC + 1 return 2
    end
    ops[0x2C] = function()
        local x = L local r = x == 255 and 0 or x + 1 L = r hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1
    end
    ops[0x2D] = function()
        local x = L local r = x == 0 and 255 or x - 1 L = r hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1
    end
    ops[0x2E] = function()
        L = rd(PC) PC = PC + 1 return 2
    end
    ops[0x3C] = function()
        local x = A local r = x == 255 and 0 or x + 1 A = r hx, hy, hr = x, 1, r fZ, fN = r, 0 return 1
    end
    ops[0x3D] = function()
        local x = A local r = x == 0 and 255 or x - 1 A = r hx, hy, hr = x, 1, r fZ, fN = r, 1 return 1
    end
    ops[0x3E] = function()
        A = rd(PC) PC = PC + 1 return 2
    end
    ops[0x40] = function()
        return 1
    end
    ops[0x41] = function()
        B = C return 1
    end
    ops[0x42] = function()
        B = D return 1
    end
    ops[0x43] = function()
        B = E return 1
    end
    ops[0x44] = function()
        B = H return 1
    end
    ops[0x45] = function()
        B = L return 1
    end
    ops[0x46] = function()
        B = rd(H * 256 + L) return 2
    end
    ops[0x47] = function()
        B = A return 1
    end
    ops[0x48] = function()
        C = B return 1
    end
    ops[0x49] = function()
        return 1
    end
    ops[0x4A] = function()
        C = D return 1
    end
    ops[0x4B] = function()
        C = E return 1
    end
    ops[0x4C] = function()
        C = H return 1
    end
    ops[0x4D] = function()
        C = L return 1
    end
    ops[0x4E] = function()
        C = rd(H * 256 + L) return 2
    end
    ops[0x4F] = function()
        C = A return 1
    end
    ops[0x50] = function()
        D = B return 1
    end
    ops[0x51] = function()
        D = C return 1
    end
    ops[0x52] = function()
        return 1
    end
    ops[0x53] = function()
        D = E return 1
    end
    ops[0x54] = function()
        D = H return 1
    end
    ops[0x55] = function()
        D = L return 1
    end
    ops[0x56] = function()
        D = rd(H * 256 + L) return 2
    end
    ops[0x57] = function()
        D = A return 1
    end
    ops[0x58] = function()
        E = B return 1
    end
    ops[0x59] = function()
        E = C return 1
    end
    ops[0x5A] = function()
        E = D return 1
    end
    ops[0x5B] = function()
        return 1
    end
    ops[0x5C] = function()
        E = H return 1
    end
    ops[0x5D] = function()
        E = L return 1
    end
    ops[0x5E] = function()
        E = rd(H * 256 + L) return 2
    end
    ops[0x5F] = function()
        E = A return 1
    end
    ops[0x60] = function()
        H = B return 1
    end
    ops[0x61] = function()
        H = C return 1
    end
    ops[0x62] = function()
        H = D return 1
    end
    ops[0x63] = function()
        H = E return 1
    end
    ops[0x64] = function()
        return 1
    end
    ops[0x65] = function()
        H = L return 1
    end
    ops[0x66] = function()
        H = rd(H * 256 + L) return 2
    end
    ops[0x67] = function()
        H = A return 1
    end
    ops[0x68] = function()
        L = B return 1
    end
    ops[0x69] = function()
        L = C return 1
    end
    ops[0x6A] = function()
        L = D return 1
    end
    ops[0x6B] = function()
        L = E return 1
    end
    ops[0x6C] = function()
        L = H return 1
    end
    ops[0x6D] = function()
        return 1
    end
    ops[0x6E] = function()
        L = rd(H * 256 + L) return 2
    end
    ops[0x6F] = function()
        L = A return 1
    end
    ops[0x70] = function()
        wr(H * 256 + L, B) return 2
    end
    ops[0x71] = function()
        wr(H * 256 + L, C) return 2
    end
    ops[0x72] = function()
        wr(H * 256 + L, D) return 2
    end
    ops[0x73] = function()
        wr(H * 256 + L, E) return 2
    end
    ops[0x74] = function()
        wr(H * 256 + L, H) return 2
    end
    ops[0x75] = function()
        wr(H * 256 + L, L) return 2
    end
    ops[0x77] = function()
        wr(H * 256 + L, A) return 2
    end
    ops[0x78] = function()
        A = B return 1
    end
    ops[0x79] = function()
        A = C return 1
    end
    ops[0x7A] = function()
        A = D return 1
    end
    ops[0x7B] = function()
        A = E return 1
    end
    ops[0x7C] = function()
        A = H return 1
    end
    ops[0x7D] = function()
        A = L return 1
    end
    ops[0x7E] = function()
        A = rd(H * 256 + L) return 2
    end
    ops[0x7F] = function()
        return 1
    end
    ops[0x80] = function()
        local x = B local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x81] = function()
        local x = C local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x82] = function()
        local x = D local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x83] = function()
        local x = E local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x84] = function()
        local x = H local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x85] = function()
        local x = L local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x86] = function()
        local x = rd(H * 256 + L) local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 2
    end
    ops[0x87] = function()
        local x = A local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0xC6] = function()
        local x = rd(PC) PC = PC + 1 local r = A + x if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 2
    end
    ops[0x88] = function()
        local x = B local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x89] = function()
        local x = C local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x8A] = function()
        local x = D local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x8B] = function()
        local x = E local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x8C] = function()
        local x = H local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x8D] = function()
        local x = L local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0x8E] = function()
        local x = rd(H * 256 + L) local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 2
    end
    ops[0x8F] = function()
        local x = A local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 1
    end
    ops[0xCE] = function()
        local x = rd(PC) PC = PC + 1 local r = A + x + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A, fZ, fN = r, r, 0 return 2
    end
    ops[0x90] = function()
        local x = B local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x91] = function()
        local x = C local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x92] = function()
        local x = D local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x93] = function()
        local x = E local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x94] = function()
        local x = H local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x95] = function()
        local x = L local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x96] = function()
        local x = rd(H * 256 + L) local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 2
    end
    ops[0x97] = function()
        local x = A local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0xD6] = function()
        local x = rd(PC) PC = PC + 1 local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 2
    end
    ops[0x98] = function()
        local x = B local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x99] = function()
        local x = C local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x9A] = function()
        local x = D local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x9B] = function()
        local x = E local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x9C] = function()
        local x = H local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x9D] = function()
        local x = L local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0x9E] = function()
        local x = rd(H * 256 + L) local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 2
    end
    ops[0x9F] = function()
        local x = A local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 1
    end
    ops[0xDE] = function()
        local x = rd(PC) PC = PC + 1 local r = A - x - fC if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r A = r fZ, fN = r, 1 return 2
    end
    ops[0xA0] = function()
        local x = B A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0xA1] = function()
        local x = C A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0xA2] = function()
        local x = D A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0xA3] = function()
        local x = E A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0xA4] = function()
        local x = H A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0xA5] = function()
        local x = L A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0xA6] = function()
        local x = rd(H * 256 + L) A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 2
    end
    ops[0xA7] = function()
        local x = A A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0xE6] = function()
        local x = rd(PC) PC = PC + 1 A = AND[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 16, 0, 0 return 2
    end
    ops[0xA8] = function()
        local x = B A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xA9] = function()
        local x = C A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xAA] = function()
        local x = D A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xAB] = function()
        local x = E A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xAC] = function()
        local x = H A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xAD] = function()
        local x = L A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xAE] = function()
        local x = rd(H * 256 + L) A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    ops[0xAF] = function()
        A, fZ, fN, fC = 0, 0, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xEE] = function()
        local x = rd(PC) PC = PC + 1 A = XOR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    ops[0xB0] = function()
        local x = B A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xB1] = function()
        local x = C A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xB2] = function()
        local x = D A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xB3] = function()
        local x = E A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xB4] = function()
        local x = H A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xB5] = function()
        local x = L A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xB6] = function()
        local x = rd(H * 256 + L) A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    ops[0xB7] = function()
        local x = A A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0xF6] = function()
        local x = rd(PC) PC = PC + 1 A = OR[A][x] fZ, fN, fC = A, 0, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    ops[0xB8] = function()
        local x = B local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 1
    end
    ops[0xB9] = function()
        local x = C local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 1
    end
    ops[0xBA] = function()
        local x = D local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 1
    end
    ops[0xBB] = function()
        local x = E local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 1
    end
    ops[0xBC] = function()
        local x = H local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 1
    end
    ops[0xBD] = function()
        local x = L local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 1
    end
    ops[0xBE] = function()
        local x = rd(H * 256 + L) local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 2
    end
    ops[0xBF] = function()
        local x = A local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 1
    end
    ops[0xFE] = function()
        local x = rd(PC) PC = PC + 1 local r = A - x if r < 0 then r = r + 256 fC = 1 else fC = 0 end hx, hy, hr = A, x, r fZ, fN = r, 1 return 2
    end
    ops[0x01] = function()
        C = rd(PC) B = rd(PC + 1) PC = PC + 2 return 3
    end
    ops[0x03] = function()
        if C == 255 then C = 0 B = B == 255 and 0 or B + 1 else C = C + 1 end return 2
    end
    ops[0x0B] = function()
        if C == 0 then C = 255 B = B == 0 and 255 or B - 1 else C = C - 1 end return 2
    end
    ops[0x09] = function()
        local l = L + C local y = B local h = H + y if l > 255 then l = l - 256 h = h + 1 end if h > 255 then h = h - 256 fC = 1 else fC = 0 end hx, hy, hr = H, y, h H, L, fN = h, l, 0 return 2
    end
    ops[0x11] = function()
        E = rd(PC) D = rd(PC + 1) PC = PC + 2 return 3
    end
    ops[0x13] = function()
        if E == 255 then E = 0 D = D == 255 and 0 or D + 1 else E = E + 1 end return 2
    end
    ops[0x1B] = function()
        if E == 0 then E = 255 D = D == 0 and 255 or D - 1 else E = E - 1 end return 2
    end
    ops[0x19] = function()
        local l = L + E local y = D local h = H + y if l > 255 then l = l - 256 h = h + 1 end if h > 255 then h = h - 256 fC = 1 else fC = 0 end hx, hy, hr = H, y, h H, L, fN = h, l, 0 return 2
    end
    ops[0x21] = function()
        L = rd(PC) H = rd(PC + 1) PC = PC + 2 return 3
    end
    ops[0x23] = function()
        if L == 255 then L = 0 H = H == 255 and 0 or H + 1 else L = L + 1 end return 2
    end
    ops[0x2B] = function()
        if L == 0 then L = 255 H = H == 0 and 255 or H - 1 else L = L - 1 end return 2
    end
    ops[0x29] = function()
        local l = L + L local y = H local h = H + y if l > 255 then l = l - 256 h = h + 1 end if h > 255 then h = h - 256 fC = 1 else fC = 0 end hx, hy, hr = H, y, h H, L, fN = h, l, 0 return 2
    end
    ops[0x31] = function()
        SP = rd(PC) + rd(PC + 1) * 256 PC = PC + 2 return 3
    end
    ops[0x33] = function()
        SP = SP == 65535 and 0 or SP + 1 return 2
    end
    ops[0x3B] = function()
        SP = SP == 0 and 65535 or SP - 1 return 2
    end
    ops[0x39] = function()
        local s = SP % 256 local y = (SP - s) / 256 local l = L + s local h = H + y if l > 255 then l = l - 256 h = h + 1 end if h > 255 then h = h - 256 fC = 1 else fC = 0 end hx, hy, hr = H, y, h H, L, fN = h, l, 0 return 2
    end
    ops[0x02] = function()
        wr(B * 256 + C, A) return 2
    end
    ops[0x12] = function()
        wr(D * 256 + E, A) return 2
    end
    ops[0x0A] = function()
        A = rd(B * 256 + C) return 2
    end
    ops[0x1A] = function()
        A = rd(D * 256 + E) return 2
    end
    ops[0x22] = function()
        wr(H * 256 + L, A) if L == 255 then L = 0 H = H == 255 and 0 or H + 1 else L = L + 1 end return 2
    end
    ops[0x32] = function()
        wr(H * 256 + L, A) if L == 0 then L = 255 H = H == 0 and 255 or H - 1 else L = L - 1 end return 2
    end
    ops[0x2A] = function()
        A = rd(H * 256 + L) if L == 255 then L = 0 H = H == 255 and 0 or H + 1 else L = L + 1 end return 2
    end
    ops[0x3A] = function()
        A = rd(H * 256 + L) if L == 0 then L = 255 H = H == 0 and 255 or H - 1 else L = L - 1 end return 2
    end
    ops[0x08] = function()
        local a = rd(PC) + rd(PC + 1) * 256 PC = PC + 2 local s = SP % 256 wr(a, s) wr((a + 1) % 65536, (SP - s) / 256) return 5
    end
    ops[0xE0] = function()
        wr(0xFF00 + rd(PC), A) PC = PC + 1 return 3
    end
    ops[0xF0] = function()
        A = rd(0xFF00 + rd(PC)) PC = PC + 1 return 3
    end
    ops[0xE2] = function()
        wr(0xFF00 + C, A) return 2
    end
    ops[0xF2] = function()
        A = rd(0xFF00 + C) return 2
    end
    ops[0xEA] = function()
        wr(rd(PC) + rd(PC + 1) * 256, A) PC = PC + 2 return 4
    end
    ops[0xFA] = function()
        A = rd(rd(PC) + rd(PC + 1) * 256) PC = PC + 2 return 4
    end
    ops[0xE8] = function()
        local u = rd(PC) PC = PC + 1 local s = SP % 256 local t = s + u if t > 255 then t = t - 256 fC = 1 else fC = 0 end hx, hy, hr = s, u, t fZ, fN = 1, 0 local v = (SP + SIGN[u]) % 65536 SP = v return 4
    end
    ops[0xF8] = function()
        local u = rd(PC) PC = PC + 1 local s = SP % 256 local t = s + u if t > 255 then t = t - 256 fC = 1 else fC = 0 end hx, hy, hr = s, u, t fZ, fN = 1, 0 local v = (SP + SIGN[u]) % 65536 L = v % 256 H = (v - L) / 256 return 3
    end
    ops[0xF9] = function()
        SP = H * 256 + L return 2
    end
    ops[0xC1] = function()
        local v = pop() C = v % 256 B = (v - C) / 256 return 3
    end
    ops[0xC5] = function()
        push(B * 256 + C) return 4
    end
    ops[0xD1] = function()
        local v = pop() E = v % 256 D = (v - E) / 256 return 3
    end
    ops[0xD5] = function()
        push(D * 256 + E) return 4
    end
    ops[0xE1] = function()
        local v = pop() L = v % 256 H = (v - L) / 256 return 3
    end
    ops[0xE5] = function()
        push(H * 256 + L) return 4
    end
    ops[0xF1] = function()
        local v = pop() local f = v % 256 A = (v - f) / 256 setF(f) return 3
    end
    ops[0xF5] = function()
        push(A * 256 + getF()) return 4
    end
    ops[0x18] = function()
        PC = (PC + 1 + SIGN[rd(PC)]) % 65536 return 3
    end
    ops[0xC3] = function()
        PC = rd(PC) + rd(PC + 1) * 256 return 4
    end
    ops[0xE9] = function()
        PC = H * 256 + L return 1
    end
    ops[0xCD] = function()
        local a = rd(PC) + rd(PC + 1) * 256 push(PC + 2) PC = a return 6
    end
    ops[0xC9] = function()
        PC = pop() return 4
    end
    ops[0xD9] = function()
        PC = pop() IME, nextEvt = true, 0 return 4
    end
    ops[0x20] = function()
        if fZ ~= 0 then PC = PC + 1 + SIGN[rd(PC)] return 3 end PC = PC + 1 return 2
    end
    ops[0xC2] = function()
        if fZ ~= 0 then PC = rd(PC) + rd(PC + 1) * 256 return 4 end PC = PC + 2 return 3
    end
    ops[0xC4] = function()
        if fZ ~= 0 then local a = rd(PC) + rd(PC + 1) * 256 push(PC + 2) PC = a return 6 end PC = PC + 2 return 3
    end
    ops[0xC0] = function()
        if fZ ~= 0 then PC = pop() return 5 end return 2
    end
    ops[0x28] = function()
        if fZ == 0 then PC = PC + 1 + SIGN[rd(PC)] return 3 end PC = PC + 1 return 2
    end
    ops[0xCA] = function()
        if fZ == 0 then PC = rd(PC) + rd(PC + 1) * 256 return 4 end PC = PC + 2 return 3
    end
    ops[0xCC] = function()
        if fZ == 0 then local a = rd(PC) + rd(PC + 1) * 256 push(PC + 2) PC = a return 6 end PC = PC + 2 return 3
    end
    ops[0xC8] = function()
        if fZ == 0 then PC = pop() return 5 end return 2
    end
    ops[0x30] = function()
        if fC == 0 then PC = PC + 1 + SIGN[rd(PC)] return 3 end PC = PC + 1 return 2
    end
    ops[0xD2] = function()
        if fC == 0 then PC = rd(PC) + rd(PC + 1) * 256 return 4 end PC = PC + 2 return 3
    end
    ops[0xD4] = function()
        if fC == 0 then local a = rd(PC) + rd(PC + 1) * 256 push(PC + 2) PC = a return 6 end PC = PC + 2 return 3
    end
    ops[0xD0] = function()
        if fC == 0 then PC = pop() return 5 end return 2
    end
    ops[0x38] = function()
        if fC == 1 then PC = PC + 1 + SIGN[rd(PC)] return 3 end PC = PC + 1 return 2
    end
    ops[0xDA] = function()
        if fC == 1 then PC = rd(PC) + rd(PC + 1) * 256 return 4 end PC = PC + 2 return 3
    end
    ops[0xDC] = function()
        if fC == 1 then local a = rd(PC) + rd(PC + 1) * 256 push(PC + 2) PC = a return 6 end PC = PC + 2 return 3
    end
    ops[0xD8] = function()
        if fC == 1 then PC = pop() return 5 end return 2
    end
    ops[0xC7] = function()
        push(PC) PC = 0 return 4
    end
    ops[0xCF] = function()
        push(PC) PC = 8 return 4
    end
    ops[0xD7] = function()
        push(PC) PC = 16 return 4
    end
    ops[0xDF] = function()
        push(PC) PC = 24 return 4
    end
    ops[0xE7] = function()
        push(PC) PC = 32 return 4
    end
    ops[0xEF] = function()
        push(PC) PC = 40 return 4
    end
    ops[0xF7] = function()
        push(PC) PC = 48 return 4
    end
    ops[0xFF] = function()
        push(PC) PC = 56 return 4
    end
    ops[0x27] = function()
        local a, adj = A, 0 if fN == 0 then if AND[XOR[XOR[hx][hy]][hr]][16] ~= 0 or a % 16 > 9 then adj = 6 end if fC == 1 or a > 0x99 then adj = adj + 0x60 fC = 1 end a = (a + adj) % 256 else if AND[XOR[XOR[hx][hy]][hr]][16] ~= 0 then adj = 6 end if fC == 1 then adj = adj + 0x60 end a = (a - adj) % 256 end A, fZ = a, a hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0x2F] = function()
        A = 255 - A fN = 1 hx, hy, hr = 16, 0, 0 return 1
    end
    ops[0x37] = function()
        fC, fN = 1, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0x3F] = function()
        fC, fN = 1 - fC, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0x07] = function()
        local x = A local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end A, fZ, fN = r, 1, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0x0F] = function()
        local x = A local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end A, fZ, fN = r, 1, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0x17] = function()
        local x = A local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end A, fZ, fN = r, 1, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    ops[0x1F] = function()
        local x = A local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 A, fZ, fN = r, 1, 0 hx, hy, hr = 0, 0, 0 return 1
    end
    cb[0x00] = function()
        local x = B local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x80] = function()
        B = AND[B][254] return 2
    end
    cb[0xC0] = function()
        B = OR[B][1] return 2
    end
    cb[0x40] = function()
        fZ, fN = AND[B][1], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x01] = function()
        local x = C local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x81] = function()
        C = AND[C][254] return 2
    end
    cb[0xC1] = function()
        C = OR[C][1] return 2
    end
    cb[0x41] = function()
        fZ, fN = AND[C][1], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x02] = function()
        local x = D local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x82] = function()
        D = AND[D][254] return 2
    end
    cb[0xC2] = function()
        D = OR[D][1] return 2
    end
    cb[0x42] = function()
        fZ, fN = AND[D][1], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x03] = function()
        local x = E local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x83] = function()
        E = AND[E][254] return 2
    end
    cb[0xC3] = function()
        E = OR[E][1] return 2
    end
    cb[0x43] = function()
        fZ, fN = AND[E][1], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x04] = function()
        local x = H local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x84] = function()
        H = AND[H][254] return 2
    end
    cb[0xC4] = function()
        H = OR[H][1] return 2
    end
    cb[0x44] = function()
        fZ, fN = AND[H][1], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x05] = function()
        local x = L local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x85] = function()
        L = AND[L][254] return 2
    end
    cb[0xC5] = function()
        L = OR[L][1] return 2
    end
    cb[0x45] = function()
        fZ, fN = AND[L][1], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x06] = function()
        local a = H * 256 + L local x = rd(a) local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0x86] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][254]) return 4
    end
    cb[0xC6] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][1]) return 4
    end
    cb[0x46] = function()
        fZ, fN = AND[rd(H * 256 + L)][1], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x07] = function()
        local x = A local r = x * 2 if r > 255 then r = r - 255 fC = 1 else fC = 0 end A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x87] = function()
        A = AND[A][254] return 2
    end
    cb[0xC7] = function()
        A = OR[A][1] return 2
    end
    cb[0x47] = function()
        fZ, fN = AND[A][1], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x08] = function()
        local x = B local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x88] = function()
        B = AND[B][253] return 2
    end
    cb[0xC8] = function()
        B = OR[B][2] return 2
    end
    cb[0x48] = function()
        fZ, fN = AND[B][2], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x09] = function()
        local x = C local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x89] = function()
        C = AND[C][253] return 2
    end
    cb[0xC9] = function()
        C = OR[C][2] return 2
    end
    cb[0x49] = function()
        fZ, fN = AND[C][2], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x0A] = function()
        local x = D local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x8A] = function()
        D = AND[D][253] return 2
    end
    cb[0xCA] = function()
        D = OR[D][2] return 2
    end
    cb[0x4A] = function()
        fZ, fN = AND[D][2], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x0B] = function()
        local x = E local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x8B] = function()
        E = AND[E][253] return 2
    end
    cb[0xCB] = function()
        E = OR[E][2] return 2
    end
    cb[0x4B] = function()
        fZ, fN = AND[E][2], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x0C] = function()
        local x = H local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x8C] = function()
        H = AND[H][253] return 2
    end
    cb[0xCC] = function()
        H = OR[H][2] return 2
    end
    cb[0x4C] = function()
        fZ, fN = AND[H][2], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x0D] = function()
        local x = L local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x8D] = function()
        L = AND[L][253] return 2
    end
    cb[0xCD] = function()
        L = OR[L][2] return 2
    end
    cb[0x4D] = function()
        fZ, fN = AND[L][2], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x0E] = function()
        local a = H * 256 + L local x = rd(a) local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0x8E] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][253]) return 4
    end
    cb[0xCE] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][2]) return 4
    end
    cb[0x4E] = function()
        fZ, fN = AND[rd(H * 256 + L)][2], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x0F] = function()
        local x = A local r = HALF[x] if r * 2 ~= x then r = r + 128 fC = 1 else fC = 0 end A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x8F] = function()
        A = AND[A][253] return 2
    end
    cb[0xCF] = function()
        A = OR[A][2] return 2
    end
    cb[0x4F] = function()
        fZ, fN = AND[A][2], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x10] = function()
        local x = B local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x90] = function()
        B = AND[B][251] return 2
    end
    cb[0xD0] = function()
        B = OR[B][4] return 2
    end
    cb[0x50] = function()
        fZ, fN = AND[B][4], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x11] = function()
        local x = C local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x91] = function()
        C = AND[C][251] return 2
    end
    cb[0xD1] = function()
        C = OR[C][4] return 2
    end
    cb[0x51] = function()
        fZ, fN = AND[C][4], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x12] = function()
        local x = D local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x92] = function()
        D = AND[D][251] return 2
    end
    cb[0xD2] = function()
        D = OR[D][4] return 2
    end
    cb[0x52] = function()
        fZ, fN = AND[D][4], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x13] = function()
        local x = E local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x93] = function()
        E = AND[E][251] return 2
    end
    cb[0xD3] = function()
        E = OR[E][4] return 2
    end
    cb[0x53] = function()
        fZ, fN = AND[E][4], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x14] = function()
        local x = H local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x94] = function()
        H = AND[H][251] return 2
    end
    cb[0xD4] = function()
        H = OR[H][4] return 2
    end
    cb[0x54] = function()
        fZ, fN = AND[H][4], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x15] = function()
        local x = L local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x95] = function()
        L = AND[L][251] return 2
    end
    cb[0xD5] = function()
        L = OR[L][4] return 2
    end
    cb[0x55] = function()
        fZ, fN = AND[L][4], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x16] = function()
        local a = H * 256 + L local x = rd(a) local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0x96] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][251]) return 4
    end
    cb[0xD6] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][4]) return 4
    end
    cb[0x56] = function()
        fZ, fN = AND[rd(H * 256 + L)][4], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x17] = function()
        local x = A local r = x * 2 + fC if r > 255 then r = r - 256 fC = 1 else fC = 0 end A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x97] = function()
        A = AND[A][251] return 2
    end
    cb[0xD7] = function()
        A = OR[A][4] return 2
    end
    cb[0x57] = function()
        fZ, fN = AND[A][4], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x18] = function()
        local x = B local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x98] = function()
        B = AND[B][247] return 2
    end
    cb[0xD8] = function()
        B = OR[B][8] return 2
    end
    cb[0x58] = function()
        fZ, fN = AND[B][8], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x19] = function()
        local x = C local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x99] = function()
        C = AND[C][247] return 2
    end
    cb[0xD9] = function()
        C = OR[C][8] return 2
    end
    cb[0x59] = function()
        fZ, fN = AND[C][8], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x1A] = function()
        local x = D local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x9A] = function()
        D = AND[D][247] return 2
    end
    cb[0xDA] = function()
        D = OR[D][8] return 2
    end
    cb[0x5A] = function()
        fZ, fN = AND[D][8], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x1B] = function()
        local x = E local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x9B] = function()
        E = AND[E][247] return 2
    end
    cb[0xDB] = function()
        E = OR[E][8] return 2
    end
    cb[0x5B] = function()
        fZ, fN = AND[E][8], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x1C] = function()
        local x = H local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x9C] = function()
        H = AND[H][247] return 2
    end
    cb[0xDC] = function()
        H = OR[H][8] return 2
    end
    cb[0x5C] = function()
        fZ, fN = AND[H][8], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x1D] = function()
        local x = L local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x9D] = function()
        L = AND[L][247] return 2
    end
    cb[0xDD] = function()
        L = OR[L][8] return 2
    end
    cb[0x5D] = function()
        fZ, fN = AND[L][8], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x1E] = function()
        local a = H * 256 + L local x = rd(a) local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0x9E] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][247]) return 4
    end
    cb[0xDE] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][8]) return 4
    end
    cb[0x5E] = function()
        fZ, fN = AND[rd(H * 256 + L)][8], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x1F] = function()
        local x = A local h = HALF[x] local r = h + fC * 128 fC = h * 2 ~= x and 1 or 0 A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0x9F] = function()
        A = AND[A][247] return 2
    end
    cb[0xDF] = function()
        A = OR[A][8] return 2
    end
    cb[0x5F] = function()
        fZ, fN = AND[A][8], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x20] = function()
        local x = B local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA0] = function()
        B = AND[B][239] return 2
    end
    cb[0xE0] = function()
        B = OR[B][16] return 2
    end
    cb[0x60] = function()
        fZ, fN = AND[B][16], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x21] = function()
        local x = C local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA1] = function()
        C = AND[C][239] return 2
    end
    cb[0xE1] = function()
        C = OR[C][16] return 2
    end
    cb[0x61] = function()
        fZ, fN = AND[C][16], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x22] = function()
        local x = D local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA2] = function()
        D = AND[D][239] return 2
    end
    cb[0xE2] = function()
        D = OR[D][16] return 2
    end
    cb[0x62] = function()
        fZ, fN = AND[D][16], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x23] = function()
        local x = E local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA3] = function()
        E = AND[E][239] return 2
    end
    cb[0xE3] = function()
        E = OR[E][16] return 2
    end
    cb[0x63] = function()
        fZ, fN = AND[E][16], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x24] = function()
        local x = H local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA4] = function()
        H = AND[H][239] return 2
    end
    cb[0xE4] = function()
        H = OR[H][16] return 2
    end
    cb[0x64] = function()
        fZ, fN = AND[H][16], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x25] = function()
        local x = L local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA5] = function()
        L = AND[L][239] return 2
    end
    cb[0xE5] = function()
        L = OR[L][16] return 2
    end
    cb[0x65] = function()
        fZ, fN = AND[L][16], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x26] = function()
        local a = H * 256 + L local x = rd(a) local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0xA6] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][239]) return 4
    end
    cb[0xE6] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][16]) return 4
    end
    cb[0x66] = function()
        fZ, fN = AND[rd(H * 256 + L)][16], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x27] = function()
        local x = A local r = x * 2 if r > 255 then r = r - 256 fC = 1 else fC = 0 end A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA7] = function()
        A = AND[A][239] return 2
    end
    cb[0xE7] = function()
        A = OR[A][16] return 2
    end
    cb[0x67] = function()
        fZ, fN = AND[A][16], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x28] = function()
        local x = B local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA8] = function()
        B = AND[B][223] return 2
    end
    cb[0xE8] = function()
        B = OR[B][32] return 2
    end
    cb[0x68] = function()
        fZ, fN = AND[B][32], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x29] = function()
        local x = C local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xA9] = function()
        C = AND[C][223] return 2
    end
    cb[0xE9] = function()
        C = OR[C][32] return 2
    end
    cb[0x69] = function()
        fZ, fN = AND[C][32], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x2A] = function()
        local x = D local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xAA] = function()
        D = AND[D][223] return 2
    end
    cb[0xEA] = function()
        D = OR[D][32] return 2
    end
    cb[0x6A] = function()
        fZ, fN = AND[D][32], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x2B] = function()
        local x = E local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xAB] = function()
        E = AND[E][223] return 2
    end
    cb[0xEB] = function()
        E = OR[E][32] return 2
    end
    cb[0x6B] = function()
        fZ, fN = AND[E][32], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x2C] = function()
        local x = H local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xAC] = function()
        H = AND[H][223] return 2
    end
    cb[0xEC] = function()
        H = OR[H][32] return 2
    end
    cb[0x6C] = function()
        fZ, fN = AND[H][32], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x2D] = function()
        local x = L local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xAD] = function()
        L = AND[L][223] return 2
    end
    cb[0xED] = function()
        L = OR[L][32] return 2
    end
    cb[0x6D] = function()
        fZ, fN = AND[L][32], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x2E] = function()
        local a = H * 256 + L local x = rd(a) local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0xAE] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][223]) return 4
    end
    cb[0xEE] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][32]) return 4
    end
    cb[0x6E] = function()
        fZ, fN = AND[rd(H * 256 + L)][32], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x2F] = function()
        local x = A local h = HALF[x] fC = h * 2 ~= x and 1 or 0 local r = x > 127 and h + 128 or h A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xAF] = function()
        A = AND[A][223] return 2
    end
    cb[0xEF] = function()
        A = OR[A][32] return 2
    end
    cb[0x6F] = function()
        fZ, fN = AND[A][32], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x30] = function()
        local x = B local r = SWAP[x] fC = 0 B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB0] = function()
        B = AND[B][191] return 2
    end
    cb[0xF0] = function()
        B = OR[B][64] return 2
    end
    cb[0x70] = function()
        fZ, fN = AND[B][64], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x31] = function()
        local x = C local r = SWAP[x] fC = 0 C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB1] = function()
        C = AND[C][191] return 2
    end
    cb[0xF1] = function()
        C = OR[C][64] return 2
    end
    cb[0x71] = function()
        fZ, fN = AND[C][64], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x32] = function()
        local x = D local r = SWAP[x] fC = 0 D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB2] = function()
        D = AND[D][191] return 2
    end
    cb[0xF2] = function()
        D = OR[D][64] return 2
    end
    cb[0x72] = function()
        fZ, fN = AND[D][64], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x33] = function()
        local x = E local r = SWAP[x] fC = 0 E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB3] = function()
        E = AND[E][191] return 2
    end
    cb[0xF3] = function()
        E = OR[E][64] return 2
    end
    cb[0x73] = function()
        fZ, fN = AND[E][64], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x34] = function()
        local x = H local r = SWAP[x] fC = 0 H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB4] = function()
        H = AND[H][191] return 2
    end
    cb[0xF4] = function()
        H = OR[H][64] return 2
    end
    cb[0x74] = function()
        fZ, fN = AND[H][64], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x35] = function()
        local x = L local r = SWAP[x] fC = 0 L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB5] = function()
        L = AND[L][191] return 2
    end
    cb[0xF5] = function()
        L = OR[L][64] return 2
    end
    cb[0x75] = function()
        fZ, fN = AND[L][64], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x36] = function()
        local a = H * 256 + L local x = rd(a) local r = SWAP[x] fC = 0 wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0xB6] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][191]) return 4
    end
    cb[0xF6] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][64]) return 4
    end
    cb[0x76] = function()
        fZ, fN = AND[rd(H * 256 + L)][64], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x37] = function()
        local x = A local r = SWAP[x] fC = 0 A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB7] = function()
        A = AND[A][191] return 2
    end
    cb[0xF7] = function()
        A = OR[A][64] return 2
    end
    cb[0x77] = function()
        fZ, fN = AND[A][64], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x38] = function()
        local x = B local r = HALF[x] fC = r * 2 ~= x and 1 or 0 B, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB8] = function()
        B = AND[B][127] return 2
    end
    cb[0xF8] = function()
        B = OR[B][128] return 2
    end
    cb[0x78] = function()
        fZ, fN = AND[B][128], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x39] = function()
        local x = C local r = HALF[x] fC = r * 2 ~= x and 1 or 0 C, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xB9] = function()
        C = AND[C][127] return 2
    end
    cb[0xF9] = function()
        C = OR[C][128] return 2
    end
    cb[0x79] = function()
        fZ, fN = AND[C][128], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x3A] = function()
        local x = D local r = HALF[x] fC = r * 2 ~= x and 1 or 0 D, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xBA] = function()
        D = AND[D][127] return 2
    end
    cb[0xFA] = function()
        D = OR[D][128] return 2
    end
    cb[0x7A] = function()
        fZ, fN = AND[D][128], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x3B] = function()
        local x = E local r = HALF[x] fC = r * 2 ~= x and 1 or 0 E, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xBB] = function()
        E = AND[E][127] return 2
    end
    cb[0xFB] = function()
        E = OR[E][128] return 2
    end
    cb[0x7B] = function()
        fZ, fN = AND[E][128], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x3C] = function()
        local x = H local r = HALF[x] fC = r * 2 ~= x and 1 or 0 H, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xBC] = function()
        H = AND[H][127] return 2
    end
    cb[0xFC] = function()
        H = OR[H][128] return 2
    end
    cb[0x7C] = function()
        fZ, fN = AND[H][128], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x3D] = function()
        local x = L local r = HALF[x] fC = r * 2 ~= x and 1 or 0 L, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xBD] = function()
        L = AND[L][127] return 2
    end
    cb[0xFD] = function()
        L = OR[L][128] return 2
    end
    cb[0x7D] = function()
        fZ, fN = AND[L][128], 0 hx, hy, hr = 16, 0, 0 return 2
    end
    cb[0x3E] = function()
        local a = H * 256 + L local x = rd(a) local r = HALF[x] fC = r * 2 ~= x and 1 or 0 wr(a, r) fZ, fN = r, 0 hx, hy, hr = 0, 0, 0 return 4
    end
    cb[0xBE] = function()
        local a = H * 256 + L wr(a, AND[rd(a)][127]) return 4
    end
    cb[0xFE] = function()
        local a = H * 256 + L wr(a, OR[rd(a)][128]) return 4
    end
    cb[0x7E] = function()
        fZ, fN = AND[rd(H * 256 + L)][128], 0 hx, hy, hr = 16, 0, 0 return 3
    end
    cb[0x3F] = function()
        local x = A local r = HALF[x] fC = r * 2 ~= x and 1 or 0 A, fZ, fN = r, r, 0 hx, hy, hr = 0, 0, 0 return 2
    end
    cb[0xBF] = function()
        A = AND[A][127] return 2
    end
    cb[0xFF] = function()
        A = OR[A][128] return 2
    end
    cb[0x7F] = function()
        fZ, fN = AND[A][128], 0 hx, hy, hr = 16, 0, 0 return 2
    end

    local function interrupt(p)
        local bit, vec = 1, 0x40
        while AND[p][bit] == 0 do
            bit = bit * 2
            vec = vec + 8
        end
        IF = IF - bit
        IME = false
        push(PC)
        PC = vec
        cyc = cyc + 5
    end

    local function step()
        local a = PC
        PC = a == 65535 and 0 or a + 1
        cyc = cyc + ops[rd(a)]()
    end

    -- runs until the next frame is complete; draw = false skips making the picture
    -- Link cable. M.link(byte) is set by whoever connects two consoles: it hands the byte to the other one and
    -- returns the byte that comes back. M.linkIn is what the other console calls when this one gets the clock from it.
    local function serialDone()
        evtSerial = NEVER
        local s = M.serial
        if #s < 4096 then s[#s + 1] = mem[0xFF01] end
        mem[0xFF01] = M.link and M.link(mem[0xFF01]) or 255
        mem[0xFF02] = AND[mem[0xFF02]][1]
        raise(8)
    end
    function M.linkIn(byte)
        if evtSerial ~= NEVER then return 255 end           -- both send the clock: nothing arrives
        local old = mem[0xFF01]
        mem[0xFF01] = byte
        if mem[0xFF02] > 127 and mem[0xFF02] % 2 == 0 then  -- waiting for a byte
            mem[0xFF02] = mem[0xFF02] - 128
            raise(8)
        end
        return old
    end

    -- Runs until the end of the frame, or for at most slice cycles: returns true once the frame is complete.
    -- Two linked consoles run in turns of a few hundred cycles, so they answer each other in time.
    function M.frame(draw, slice)
        if not inFrame then
            rendering = draw
            frameDone = false
            frameAt = cyc
            inFrame = true
        end
        local stop = slice and cyc + slice or NEVER
        while not frameDone do
            if cyc >= stop then return false end
            if skipInt then                         -- EI takes effect after one more instruction
                skipInt = false
                if not halted then step() end
            else
                local p = AND[IE % 32][IF]
                if p > 0 then
                    halted = false
                    if IME then interrupt(p) end
                end
            end
            nextEvt = evtPPU < evtTimer and evtPPU or evtTimer
            if evtSerial < nextEvt then nextEvt = evtSerial end
            if stop < nextEvt then nextEvt = stop end
            if halted then
                if cyc < nextEvt then cyc = nextEvt end
            else
                while cyc < nextEvt do
                    local a, o = PC, nil
                    if a < 0x4000 then
                        o = rom0[a]
                    elseif a < 0x8000 then
                        o = romb[a - 0x3FFF]
                    else
                        o = rd(a)
                        if a > 65534 then a = a - 65536 end
                    end
                    PC = a + 1
                    cyc = cyc + ops[o]()
                end
            end
            while cyc >= evtTimer do timerEvent() end
            if cyc >= evtSerial then serialDone() end
            if cyc >= evtPPU then ppuEvent() end
        end
        -- keep the clock small
        local t = cyc
        soundTime = soundTime + t / (1048576 * speed)
        cyc, evtPPU, lineAt, timaAt = 0, evtPPU - t, lineAt - t, timaAt - t
        divBase = divBase - t
        if divBase < -268435456 then divBase = divBase + 268435456 end
        if timerOn then evtTimer = evtTimer - t end
        if evtSerial ~= NEVER then evtSerial = evtSerial - t end
        inFrame = false
        return true
    end

    -- dir: right, left, up, down; btn: A, B, select, start (bits 0 to 3, 0 = pressed, like the hardware)
    function M.keys(dir, btn)
        if AND[keysDir][NOT[dir]] ~= 0 or AND[keysBtn][NOT[btn]] ~= 0 then raise(16) end
        keysDir, keysBtn = dir, btn
    end

    for a, v in pairs({
        [0xFF10] = 0x80, [0xFF11] = 0xBF, [0xFF12] = 0xF3, [0xFF14] = 0xBF, [0xFF16] = 0x3F, [0xFF19] = 0xBF,
        [0xFF1A] = 0x7F, [0xFF1B] = 0xFF, [0xFF1C] = 0x9F, [0xFF1E] = 0xBF, [0xFF20] = 0xFF, [0xFF23] = 0xBF,
        [0xFF24] = 0x77, [0xFF25] = 0xF3, [0xFF26] = 0xF1,
    }) do mem[a] = v end

    M.read, M.write = rd, wr
    function M.speed() return speed end
    return M
end

shared.pocketboy_core = newMachine
