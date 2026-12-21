-- Game Boy Color: the picture against a plain pixel-by-pixel one, then memory banks, copying, speed, palettes and the clock
dofile("pack/assets/pocketboy/holdmyitems/core.lua")
local band, floor, rnd = bit32.band, math.floor, math.random
math.randomseed(11)
local function cart(extra)
    local c = { banks = 2, mapper = 0, ramSize = 0, sram = {}, color = true, bank = function(n)
        local t = {}
        for i = 1, 16384 do t[i] = n == 0 and 0 or (i * 7) % 256 end
        if n == 0 then t[0x101], t[0x102] = 0x18, 0xFE end
        return t
    end }
    for k, v in pairs(extra or {}) do c[k] = v end
    return c
end
local n = 0
local function eq(a, b, what) n = n + 1 if a ~= b then error(what .. ": got " .. tostring(a) .. ", expected " .. tostring(b), 2) end end

---------------------------------------------------------------- picture
local bad = 0
for case = 1, cases do
    local M = shared.pocketboy_core(cart())
    M.frame(false)
    local vram, pal, oam = { [0] = {}, {} }, {}, {}
    for b = 0, 1 do
        M.write(0xFF4F, b)
        for a = 0x8000, 0x9FFF do
            local v = rnd(0, 3) == 0 and 0 or rnd(0, 255)
            vram[b][a] = v
            M.write(a, v)
        end
    end
    for i = 0, 127 do
        local index = i < 64 and 0xFF68 or 0xFF6A
        if i % 64 == 0 then M.write(index, 0x80) end
        pal[i] = rnd(0, 255)
        M.write(index + 1, pal[i])
    end
    for i = 0, 39 do
        local crowd = rnd(0, 1) == 0
        oam[i] = { y = crowd and rnd(60, 80) or rnd(0, 170), x = rnd(0, 1) == 0 and rnd(40, 70) or rnd(0, 175), t = rnd(0, 255), at = rnd(0, 255) }
        local a = 0xFE00 + i * 4
        M.write(a, oam[i].y) M.write(a + 1, oam[i].x) M.write(a + 2, oam[i].t) M.write(a + 3, oam[i].at)
    end
    local scy, scx, wy, wx, lcdc = rnd(0, 255), rnd(0, 255), rnd(0, 160), rnd(0, 175), 128 + rnd(0, 127)
    M.write(0xFF42, scy) M.write(0xFF43, scx) M.write(0xFF4A, wy) M.write(0xFF4B, wx) M.write(0xFF40, lcdc)
    M.frame(true)

    local function color(p, c)
        local i = p * 8 + c * 2
        return pal[i] + pal[i + 1] % 128 * 256
    end
    local function tilePixel(b, addr, x, y)
        local lo, hi = vram[b][addr + y * 2], vram[b][addr + y * 2 + 1]
        return floor(lo / 2 ^ (7 - x)) % 2 + floor(hi / 2 ^ (7 - x)) % 2 * 2
    end
    local function mapPixel(map, x, y)
        local m = map + floor(y / 8) * 32 + floor(x / 8)
        local t, at = vram[0][m], vram[1][m]
        local addr = band(lcdc, 16) ~= 0 and 0x8000 + t * 16 or 0x9000 + (t > 127 and t - 256 or t) * 16
        local px, py = x % 8, y % 8
        if band(at, 32) ~= 0 then px = 7 - px end
        if band(at, 64) ~= 0 then py = 7 - py end
        return tilePixel(band(at, 8) ~= 0 and 1 or 0, addr, px, py), at % 8, at > 127
    end
    local wrong, where, win = 0, nil, 0
    local h = band(lcdc, 4) ~= 0 and 16 or 8
    for y = 0, 143 do
        local sprites = {}
        for i = 0, 39 do
            local top = oam[i].y - 16
            if y >= top and y < top + h and #sprites < 10 then sprites[#sprites + 1] = oam[i] end
        end
        local winHere = band(lcdc, 32) ~= 0 and y >= wy and wx < 167
        for x = 0, 159 do
            local c, p, front
            if winHere and x >= wx - 7 then
                c, p, front = mapPixel(band(lcdc, 64) ~= 0 and 0x9C00 or 0x9800, x - wx + 7, win)
            else
                c, p, front = mapPixel(band(lcdc, 8) ~= 0 and 0x9C00 or 0x9800, (x + scx) % 256, (y + scy) % 256)
            end
            local want = color(p, c)
            if band(lcdc, 2) ~= 0 then
                for _, s in ipairs(sprites) do
                    local px, py = x - s.x + 8, y - s.y + 16
                    if px >= 0 and px < 8 then
                        if band(s.at, 32) ~= 0 then px = 7 - px end
                        if band(s.at, 64) ~= 0 then py = h - 1 - py end
                        local sc = tilePixel(band(s.at, 8) ~= 0 and 1 or 0, 0x8000 + (h == 16 and s.t - s.t % 2 or s.t) * 16, px, py)
                        if sc ~= 0 then
                            local hidden = lcdc % 2 == 1 and c ~= 0 and (front or s.at > 127)
                            if not hidden then want = color(8 + s.at % 8, sc) end
                            break
                        end
                    end
                end
            end
            if M.pix[y * 160 + x + 1] ~= want then
                wrong = wrong + 1
                where = where or (x .. "," .. y)
            end
        end
        if winHere then win = win + 1 end
    end
    if wrong > 0 then
        bad = bad + 1
        print(string.format("case %d: %d wrong pixels, first at %s LCDC %02X WX %d WY %d", case, wrong, where, lcdc, wx, wy))
    end
end
print(string.format("colour picture: %d random frames, %d with differences", cases, bad))

---------------------------------------------------------------- memory
local M = shared.pocketboy_core(cart())
for b = 1, 7 do M.write(0xFF70, b) M.write(0xD123, b * 3) M.write(0xDFFF, b + 90) end
for b = 0, 7 do
    M.write(0xFF70, b)
    local r = b == 0 and 1 or b
    eq(M.read(0xD123), r * 3, "work memory bank " .. b) eq(M.read(0xF123), r * 3, "its mirror") eq(M.read(0xDFFF), r + 90, "its end")
    eq(M.read(0xFF70), 248 + b, "bank register")
end
M.write(0xC050, 77) eq(M.read(0xE050), 77, "mirror of the fixed bank")
M.write(0xFF4F, 0) M.write(0x8005, 1) M.write(0xFF4F, 1) M.write(0x8005, 2) eq(M.read(0xFF4F), 255, "video bank register")
eq(M.read(0x8005), 2, "video bank 1") M.write(0xFF4F, 0) eq(M.read(0x8005), 1, "video bank 0")

M.write(0xFF68, 0x80 + 63) M.write(0xFF69, 0x55) eq(M.read(0xFF68), 0xC0, "palette index wraps")
M.write(0xFF68, 63) eq(M.read(0xFF69), 0x55, "palette memory") M.write(0xFF69, 0x44) eq(M.read(0xFF68), 127, "palette index stays")

---------------------------------------------------------------- copying
local function copy(from, to, v)
    M.write(0xFF51, floor(from / 256)) M.write(0xFF52, from % 256) M.write(0xFF53, floor(to / 256)) M.write(0xFF54, to % 256) M.write(0xFF55, v)
end
M.write(0xFF4F, 1)
copy(0x4100, 0x9200, 3)
for i = 0, 63 do eq(M.read(0x9200 + i), M.read(0x4100 + i), "copy at once") end
eq(M.read(0xFF55), 255, "copy done")
M.frame(false)
copy(0x4200, 0x8800, 0x80 + 20)
eq(M.read(0xFF55), 20, "copy per line waits during the vertical blank")
M.frame(false)
eq(M.read(0xFF55), 255, "copy per line done")
for i = 0, 335 do eq(M.read(0x8800 + i), M.read(0x4200 + i), "copy per line") end
copy(0x4200, 0x8800, 0x80 + 20) M.write(0xFF55, 0) eq(M.read(0xFF55), 148, "copy stopped")

---------------------------------------------------------------- speed: a counting loop in both speeds, 60 frames each
local function count(double)
    local code = { 0x3E, double and 1 or 0, 0xE0, 0x4D, 0x10, 0x00, 0x01, 0, 0, 0x03, 0x18, 0xFD }
    local c = cart()
    local old = c.bank
    c.bank = function(b) local t = old(b) if b == 0 then t[0x101], t[0x102], t[0x103] = 0xC3, 0x50, 0x01 for i, v in ipairs(code) do t[0x150 + i] = v end end return t end
    local m = shared.pocketboy_core(c)
    for _ = 1, 3 do m.frame(false) end
    local ly, changes, last = 0, 0, nil
    eq(m.speed(), double and 2 or 1, "speed") eq(m.read(0xFF4D), double and 254 or 126, "speed register")
    eq(m.read(0xFF44), 144, "line at the end of a frame")
    local d0 = m.read(0xFF04) m.frame(false)
    return (m.read(0xFF04) - d0) % 256
end
local slow, fast = count(false), count(true)
eq(slow == 274 % 256 or slow == 275 % 256, true, "divider in one frame") eq(fast == 548 % 256 or fast == 549 % 256, true, "divider at double speed")

---------------------------------------------------------------- clock
local time = 1000000
local state = {}
local function clockCart() return cart({ mapper = 3, ramSize = 0x8000, now = function() return time end, clock = state }) end
M = shared.pocketboy_core(clockCart())
M.write(0, 10)
local function reg(r) M.write(0x4000, r) return M.read(0xA000) end
local function latch() M.write(0x6000, 0) M.write(0x6000, 1) end
local function set(r, v) M.write(0x4000, r) M.write(0xA000, v) end
local function at(d, h, m, s, what) latch() eq(reg(11) + reg(12) % 2 * 256, d, what .. " days") eq(reg(10), h, what .. " hours") eq(reg(9), m, what .. " minutes") eq(reg(8), s, what .. " seconds") end
at(0, 0, 0, 0, "new clock")
time = time + 3725.5 eq(reg(8), 0, "clock shows the old time until it is asked again") at(0, 1, 2, 5, "after an hour")
set(12, 64) set(8, 30) set(9, 59) set(10, 23) set(11, 255) time = time + 500 at(255, 23, 59, 30, "stopped clock")
eq(band(reg(12), 64), 64, "stopped") set(12, 0) time = time + 31 at(256, 0, 0, 1, "day 256")
M = shared.pocketboy_core(clockCart()) M.write(0, 10) time = time + 86400 at(257, 0, 0, 1, "after a restart")
time = time + 86400 * 255 at(0, 0, 0, 1, "day 512") eq(reg(12), 128, "day counter overflow")
set(12, 0) time = time + 60 at(0, 0, 1, 1, "overflow cleared") eq(reg(12), 0, "overflow stays cleared")
M = shared.pocketboy_core(cart({ mapper = 3, ramSize = 0x8000 })) M.write(0, 10) latch() eq(reg(8), 0, "no clock available") set(8, 4) eq(reg(8), 0, "no clock to set")
print("colour hardware and clock: " .. n .. " checks passed")
