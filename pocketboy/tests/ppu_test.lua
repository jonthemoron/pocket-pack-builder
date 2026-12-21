-- the strip renderer against a plain pixel-by-pixel one, on random video memory and registers
dofile("pack/assets/pocketboy/holdmyitems/core.lua")
local function bank() local t = {} for i = 1, 16384 do t[i] = 0 end t[0x101], t[0x102] = 0x18, 0xFE return t end
local band = bit32.band
local function pixels(M)
    local r = M.read
    local lcdc, scy, scx, wy, wx = r(0xFF40), r(0xFF42), r(0xFF43), r(0xFF4A), r(0xFF4B)
    local pal = { r(0xFF47), r(0xFF48), r(0xFF49) }
    local function shade(p, c) return math.floor(pal[p] / 4 ^ c) % 4 end
    local function tilePixel(addr, x, y)
        local lo, hi = r(addr + y * 2), r(addr + y * 2 + 1)
        return math.floor(lo / 2 ^ (7 - x)) % 2 + math.floor(hi / 2 ^ (7 - x)) % 2 * 2
    end
    local function mapPixel(map, x, y)
        local t = r(map + math.floor(y / 8) * 32 + math.floor(x / 8))
        local addr = (band(lcdc, 16) ~= 0) and 0x8000 + t * 16 or 0x9000 + (t > 127 and t - 256 or t) * 16
        return tilePixel(addr, x % 8, y % 8)
    end
    local out, win = {}, 0
    local h = band(lcdc, 4) ~= 0 and 16 or 8
    for y = 0, 143 do
        local sprites = {}
        for s = 0, 39 do
            local a = 0xFE00 + s * 4
            local top = r(a) - 16
            if y >= top and y < top + h and #sprites < 10 then
                sprites[#sprites + 1] = { x = r(a + 1) - 8, top = top, t = r(a + 2), at = r(a + 3), i = s }
            end
        end
        table.sort(sprites, function(p, q) if p.x ~= q.x then return p.x < q.x end return p.i < q.i end)
        local winHere = band(lcdc, 1) ~= 0 and band(lcdc, 32) ~= 0 and y >= wy and wx < 167
        for x = 0, 159 do
            local c = 0
            if band(lcdc, 1) ~= 0 then
                if winHere and x >= wx - 7 then
                    c = mapPixel(band(lcdc, 64) ~= 0 and 0x9C00 or 0x9800, x - wx + 7, win)
                else
                    c = mapPixel(band(lcdc, 8) ~= 0 and 0x9C00 or 0x9800, (x + scx) % 256, (y + scy) % 256)
                end
            end
            local v = shade(1, c)
            if band(lcdc, 2) ~= 0 then
                for _, s in ipairs(sprites) do
                    if x >= s.x and x < s.x + 8 then
                        local px, py = x - s.x, y - s.top
                        if band(s.at, 32) ~= 0 then px = 7 - px end
                        if band(s.at, 64) ~= 0 then py = h - 1 - py end
                        local t = h == 16 and s.t - s.t % 2 or s.t
                        local sc = tilePixel(0x8000 + t * 16, px, py)
                        if sc ~= 0 then
                            if s.at < 128 or c == 0 then v = shade(band(s.at, 16) ~= 0 and 3 or 2, sc) end
                            break
                        end
                    end
                end
            end
            out[y * 160 + x] = v
        end
        if winHere then win = win + 1 end
    end
    return out
end

math.randomseed(7)
local rnd = math.random
local bad = 0
for case = 1, cases do
    local M = shared.pocketboy_core({ bank = bank, banks = 2, mapper = 0, ramSize = 0, sram = {} })
    M.frame(false)
    for a = 0x8000, 0x9FFF do M.write(a, rnd(0, 3) == 0 and 0 or rnd(0, 255)) end
    for a = 0xFE00, 0xFE9F, 4 do
        local crowd = rnd(0, 1) == 0
        M.write(a, crowd and rnd(60, 80) or rnd(0, 170)) M.write(a + 1, rnd(0, 175))
        M.write(a + 2, rnd(0, 255)) M.write(a + 3, rnd(0, 15) * 16)
    end
    M.write(0xFF42, rnd(0, 255)) M.write(0xFF43, rnd(0, 255))
    M.write(0xFF4A, rnd(0, 160)) M.write(0xFF4B, rnd(0, 175))
    M.write(0xFF47, rnd(0, 2) == 0 and 0xE4 or rnd(0, 255)) M.write(0xFF48, rnd(0, 255)) M.write(0xFF49, rnd(0, 255))
    M.write(0xFF40, 128 + rnd(0, 127))
    M.frame(true)
    local want, wrong, where = pixels(M), 0, nil
    for i = 0, 23039 do
        local s = math.floor(i / 8) + 1
        local b = 7 - i % 8
        local got = math.floor(M.lo[s] / 2 ^ b) % 2 + math.floor(M.hi[s] / 2 ^ b) % 2 * 2
        if got ~= want[i] then
            wrong = wrong + 1
            where = where or i
        end
    end
    if wrong > 0 then
        bad = bad + 1
        print(string.format("case %d: %d wrong pixels, first at %d,%d LCDC %02X WX %d WY %d", case, wrong, where % 160,
            math.floor(where / 160), M.read(0xFF40), M.read(0xFF4B), M.read(0xFF4A)))
    end
end
print(string.format("picture: %d random frames, %d with differences", cases, bad))
