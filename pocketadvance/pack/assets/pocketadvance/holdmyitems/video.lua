-- Game Boy Advance emulator, part 2: picture, timers, DMA and the registers that control them. There is no sound.
--
-- A line of the picture is a list of 240 numbers that say which colour of which layer is there:
--   layer * 512 + colour   layers 0-3 are the backgrounds, 4 the sprites (colours 256-511), 5 the empty background
--   + 3072                 the same without fading to black or white
--   8192 + 15 bit colour   (40960 + with fading) for backgrounds without a palette
--   131072 * (top + 1) + below   two layers mixed
-- The list P translates these numbers to colours.
local floor, sort = math.floor, table.sort
local band, bor, bxor = bit32.band, bit32.bor, bit32.bxor
local DIRECT, MIX = 8192, 131072

shared.pocketadvance_machine = function(rom, env)
    local m = shared.pocketadvance_cpu(rom, env)
    local VR, PA, OA, IO, R = m.VR, m.PA, m.OA, m.IO, m.R
    local raise = m.raise

    ---------------------------------------------------------------- colours
    local COLOR = {}
    local function rgb(c)
        local v = COLOR[c]
        if not v then
            local r, g, b = c % 32 / 31, floor(c / 32) % 32 / 31, floor(c / 1024) % 32 / 31
            if env.natural then         -- softer, like the real screen
                r, g, b = r ^ 2.6, g ^ 2.6, b ^ 2.6
                r, g, b = (.84 * r + .16 * g) ^ (1 / 2.2), (.09 * r + .78 * g + .13 * b) ^ (1 / 2.2), (.10 * r + .12 * g + .78 * b) ^ (1 / 2.2)
            end
            v = floor(r * 255 + .5) * 65536 + floor(g * 255 + .5) * 256 + floor(b * 255 + .5)
            COLOR[c] = v
        end
        return v
    end

    local P, mixed = {}, {}
    local effect, fade, first, second, eva, evb, evy = 0, false, 0, 0, 0, 0, 0
    local function has(mask, bit) return floor(mask / 2 ^ bit) % 2 == 1 end
    local function faded(c, layer)
        if not fade or not has(first, layer) then return c end
        local r, g, b = c % 32, floor(c / 32) % 32, floor(c / 1024) % 32
        if effect == 2 then
            r, g, b = r + floor((31 - r) * evy / 16), g + floor((31 - g) * evy / 16), b + floor((31 - b) * evy / 16)
        else
            r, g, b = r - floor(r * evy / 16), g - floor(g * evy / 16), b - floor(b * evy / 16)
        end
        return r + g * 32 + b * 1024
    end
    local function setColor(i)          -- i from 0
        local c = PA[i + 1] % 32768
        local v = rgb(c)
        if i > 255 then
            P[2048 + i], P[5120 + i] = rgb(faded(c, 4)), v
            return
        end
        for l = 0, 1536, 512 do P[l + i], P[l + 3072 + i] = v, v end
        if i == 0 then P[2560], P[5632] = rgb(faded(c, 5)), v end
        if fade then for l = 0, 3 do P[l * 512 + i] = rgb(faded(c, l)) end end
    end
    local function raw(v)               -- 15 bit colour of an unmixed number
        if v >= DIRECT then return (v - DIRECT) % 32768 end
        return PA[v % 512 + 1] % 32768
    end
    local function mix(key)
        local low = key % MIX
        local a, b = raw((key - low) / MIX - 1), raw(low)
        local r = floor((a % 32 * eva + b % 32 * evb) / 16)
        local g = floor((floor(a / 32) % 32 * eva + floor(b / 32) % 32 * evb) / 16)
        local l = floor((floor(a / 1024) % 32 * eva + floor(b / 1024) % 32 * evb) / 16)
        P[key] = rgb((r < 31 and r or 31) + (g < 31 and g or 31) * 32 + (l < 31 and l or 31) * 1024)
        mixed[#mixed + 1] = key
    end

    ---------------------------------------------------------------- tiles
    -- Unpacked rows of tiles, found by their contents, so they stay valid when the game changes its graphics.
    local rows, rowCount = {}, 0
    local function cacheFor(base, flip, big)     -- base: number of colour 0, big: 8 bits per pixel
        local k = base * 4 + (flip and 1 or 0) + (big and 2 or 0)
        local c = rows[k]
        if not c then
            c = { base = base, flip = flip }
            rows[k] = c
        end
        return c
    end
    local function row4(c, w)           -- 8 pixels of 4 bits, entry 9: has no gaps
        local t, base, flip, full, rest = {}, c.base, c.flip, true, w
        for i = 1, 8 do
            local n = rest % 16
            rest = (rest - n) / 16
            if n == 0 then full = false end
            t[flip and 9 - i or i] = n > 0 and base + n
        end
        t[9] = full
        rowCount = rowCount + 1
        c[w] = t
        return t
    end
    local function row8(c, w)           -- 4 pixels of 8 bits
        local t, base, flip, rest = {}, c.base, c.flip, w
        for i = 1, 4 do
            local n = rest % 256
            rest = (rest - n) / 256
            t[flip and 5 - i or i] = n > 0 and base + n
        end
        rowCount = rowCount + 1
        c[w] = t
        return t
    end

    local version = 0                   -- goes up when video memory or a register changes
    local tileRows = {}
    local L = {}                        -- the line that is being drawn
    for i = 1, 240 do L[i] = 0 end
    local T = {}                        -- one layer on its own, for mixing and mosaic

    -- draws pixels x0 to x1 - 1 of a background line into D; base: number of the layer's colour 0
    local function textLine(bg, y, x0, x1, D, base)
        local cnt = IO[8 + bg * 2]
        local size = floor(cnt / 16384)
        local wide, high = size % 2 == 1, size >= 2
        local hofs = IO[16 + bg * 4] % (wide and 512 or 256)
        y = (y + IO[18 + bg * 4]) % (high and 512 or 256)
        local fine, ty, tx = y % 8, floor(y / 8), floor(hofs / 8)
        local big = floor(cnt / 128) % 2 == 1
        local k = tileRows[bg]
        if not k or k.version ~= version or k.ty ~= ty or k.tx ~= tx or k.base ~= base then
            if not k then
                k = { A = {}, S = {}, C = {} }
                tileRows[bg] = k
            end
            k.version, k.ty, k.tx, k.base = version, ty, tx, base
            local A, S, C = k.A, k.S, k.C
            local chars = floor(cnt / 4) % 4 * 4096 + 1
            local map = floor(cnt / 256) % 32 * 512 + ty % 32 * 16 + 1
            if ty >= 32 then map = map + (wide and 1024 or 512) end
            for i = 0, 30 do
                local x = (tx + i) % (wide and 64 or 32)
                local at = map
                if x >= 32 then at, x = at + 512, x - 32 end
                local e = VR[at + floor(x / 2)]
                if x % 2 == 0 then e = e % 65536 else e = (e - e % 65536) / 65536 end
                local tile = e % 1024
                local flip = e % 2048 >= 1024
                if big then
                    A[i], S[i] = chars + tile * 16, 2
                    if e % 4096 >= 2048 then A[i], S[i] = A[i] + 14, -2 end
                    C[i] = cacheFor(base, flip, true)
                else
                    A[i], S[i] = chars + tile * 8, 1
                    if e % 4096 >= 2048 then A[i], S[i] = A[i] + 7, -1 end
                    C[i] = cacheFor(base + (e - e % 4096) / 256, flip)
                end
            end
        end
        local A, S, C = k.A, k.S, k.C
        local x = -(hofs % 8)
        for i = 0, 30 do
            if x + 8 > x0 and x < x1 then
                local at = A[i] + S[i] * fine
                if big then
                    if at < 16384 then
                        local c = C[i]
                        local a, b = VR[at], VR[at + 1]
                        if c.flip then a, b = b, a end
                        for h = 0, 4, 4 do
                            if a ~= 0 then
                                local t = c[a] or row8(c, a)
                                for j = 1, 4 do
                                    local p, q = t[j], x + h + j
                                    if p and q > x0 and q <= x1 then D[q] = p end
                                end
                            end
                            a = b
                        end
                    end
                else
                    local w = at < 16385 and VR[at] or 0
                    if w ~= 0 then
                        local c = C[i]
                        local t = c[w] or row4(c, w)
                        if x >= x0 and x + 8 <= x1 then
                            if t[9] then
                                D[x + 1] = t[1] D[x + 2] = t[2] D[x + 3] = t[3] D[x + 4] = t[4]
                                D[x + 5] = t[5] D[x + 6] = t[6] D[x + 7] = t[7] D[x + 8] = t[8]
                            else
                                local p = t[1] if p then D[x + 1] = p end
                                p = t[2] if p then D[x + 2] = p end
                                p = t[3] if p then D[x + 3] = p end
                                p = t[4] if p then D[x + 4] = p end
                                p = t[5] if p then D[x + 5] = p end
                                p = t[6] if p then D[x + 6] = p end
                                p = t[7] if p then D[x + 7] = p end
                                p = t[8] if p then D[x + 8] = p end
                            end
                        else
                            for j = 1, 8 do
                                local p, q = t[j], x + j
                                if p and q > x0 and q <= x1 then D[q] = p end
                            end
                        end
                    end
                end
            end
            x = x + 8
        end
    end

    local function s16(v) return v >= 32768 and v - 65536 or v end
    local refX, refY = { [2] = 0, [3] = 0 }, { [2] = 0, [3] = 0 }  -- where rotated backgrounds start on this line
    local function latch(bg, which)
        local i = bg * 16 + (which == 1 and 8 or 12)
        local v = IO[i] + IO[i + 2] % 4096 * 65536
        if v >= 0x8000000 then v = v - 0x10000000 end
        if which == 1 then refX[bg] = v else refY[bg] = v end
    end
    local function byteAt(o)            -- of video memory
        local k = o % 4
        return floor(VR[(o - k) / 4 + 1] / 256 ^ k) % 256
    end
    local function affineLine(bg, x0, x1, D, base, back)     -- back: so many lines further up, for mosaic
        local cnt = IO[8 + bg * 2]
        local size = 128 * 2 ^ floor(cnt / 16384)
        local wrap = floor(cnt / 8192) % 2 == 1
        local chars, map, cols = floor(cnt / 4) % 4 * 16384, floor(cnt / 256) % 32 * 2048, size / 8
        local dx, dy = s16(IO[bg * 16]), s16(IO[bg * 16 + 4])
        local px = refX[bg] + x0 * dx - back * s16(IO[bg * 16 + 2])
        local py = refY[bg] + x0 * dy - back * s16(IO[bg * 16 + 6])
        for q = x0 + 1, x1 do
            local x, y = (px - px % 256) / 256, (py - py % 256) / 256
            if wrap then x, y = x % size, y % size end
            if x >= 0 and y >= 0 and x < size and y < size then
                local fx, fy = x % 8, y % 8
                local n = byteAt(chars + byteAt(map + (y - fy) / 8 * cols + (x - fx) / 8) * 64 + fy * 8 + fx)
                if n > 0 then D[q] = base + n end
            end
            px, py = px + dx, py + dy
        end
    end
    local function bitmapLine(mode, x0, x1, D, base, back)
        local dx, dy = s16(IO[0x20]), s16(IO[0x24])
        local px = refX[2] + x0 * dx - back * s16(IO[0x22])
        local py = refY[2] + x0 * dy - back * s16(IO[0x26])
        local start = mode ~= 3 and IO[0] % 32 >= 16 and 40960 or 0
        local width, height = 240, 160
        if mode == 5 then width, height = 160, 128 end
        local direct = DIRECT + (base >= 3072 and 0 or 32768)
        if not fade then direct = DIRECT end
        if mode == 4 and dx == 256 and dy == 0 and px % 1024 == 0 and px >= 0 and px + (x1 - x0) * 256 <= 61440 and x0 % 4 == 0 then
            local y = floor(py / 256)
            if y < 0 or y >= 160 then return end
            local c, at = cacheFor(base, false, true), (start + y * 240 + px / 256) / 4 + 1
            for q = x0, x1 - 1, 4 do
                local w = VR[at]
                at = at + 1
                if w ~= 0 then
                    local t = c[w] or row8(c, w)
                    for j = 1, 4 do
                        local p = t[j]
                        if p and q + j <= x1 then D[q + j] = p end
                    end
                end
            end
            return
        end
        for q = x0 + 1, x1 do
            local x, y = (px - px % 256) / 256, (py - py % 256) / 256
            if x >= 0 and y >= 0 and x < width and y < height then
                if mode == 4 then
                    local n = byteAt(start + y * 240 + x)
                    if n > 0 then D[q] = base + n end
                else
                    local o = y * width + x
                    local h = o % 2
                    local w = VR[(start / 2 + o - h) / 2 + 1]
                    if h == 0 then w = w % 32768 else w = floor(w / 65536) % 32768 end
                    local v = direct + w
                    if not P[v] then P[v] = rgb(direct > DIRECT and faded(w, 2) or w) end
                    D[q] = v
                end
            end
            px, py = px + dx, py + dy
        end
    end

    -- puts a layer on top of the line so far, mixing it with what is there when that is allowed
    local function blend(x0, x1, D)
        for q = x0 + 1, x1 do
            local v = T[q]
            if v then
                local below = D[q]
                if below >= MIX then below = floor(below / MIX) - 1 end
                local layer = below >= DIRECT and 2 or floor(below % 3072 / 512)
                if floor(second / 2 ^ layer) % 2 == 1 then
                    local key = (v + 1) * MIX + below
                    if not P[key] then mix(key) end
                    D[q] = key
                else D[q] = v end
            end
        end
    end
    local function clear(x0, x1) for q = x0 + 1, x1 do T[q] = false end end

    ---------------------------------------------------------------- sprites
    local SHAPES = { [0] = { 8, 8, 16, 16, 32, 32, 64, 64 }, { 16, 8, 32, 8, 32, 16, 64, 32 }, { 8, 16, 8, 32, 16, 32, 32, 64 } }
    local lines, windowLines, spritesOld = {}, {}, true
    local function sortSprites()        -- which sprites are on which line, the ones in front last
        spritesOld = false
        for p = 0, 3 do lines[p] = {} end
        windowLines = {}
        for i = 127, 0, -1 do
            local a, b, c = OA[i * 4 + 1], OA[i * 4 + 2], OA[i * 4 + 3]
            local kind, affine = floor(a / 1024) % 4, floor(a / 256) % 4
            local shape = SHAPES[floor(a / 16384)]
            if affine ~= 2 and kind < 3 and shape then
                local s = floor(b / 16384) * 2 + 1
                local w, h = shape[s], shape[s + 1]
                local o = { y = a % 256, x = b % 512, w = w, h = h, bw = w, bh = h, tile = c % 1024, pal = floor(c / 4096),
                    big = floor(a / 8192) % 2 == 1, semi = kind == 1, mosaic = floor(a / 4096) % 2 == 1 }
                if o.x >= 240 then o.x = o.x - 512 end
                if affine % 2 == 1 then
                    if affine == 3 then o.bw, o.bh = w * 2, h * 2 end
                    local g = floor(b / 512) % 32 * 16
                    o.pa, o.pb, o.pc, o.pd = s16(OA[g + 4]), s16(OA[g + 8]), s16(OA[g + 12]), s16(OA[g + 16])
                else
                    o.hflip, o.vflip = floor(b / 4096) % 2 == 1, floor(b / 8192) % 2 == 1
                end
                if o.x > -o.bw then
                    local to = kind == 2 and windowLines or lines[floor(c / 1024) % 4]
                    for y = o.y, o.y + o.bh - 1 do
                        local l = y % 256
                        if l < 160 then
                            if not to[l] then to[l] = {} end
                            to[l][#to[l] + 1] = o
                            if o.semi then to[l].semi = true end
                        end
                    end
                end
            end
        end
    end

    local function sprite(o, y, x0, x1, D, base)
        local dispcnt = IO[0]
        local line = (y - o.y) % 256
        local mosaic = o.mosaic and IO[0x4C] >= 256
        local mh, mv = floor(IO[0x4C] / 256) % 16 + 1, floor(IO[0x4C] / 4096) + 1
        if mosaic then
            line = line - y % mv
            if line < 0 then line = 0 end
        end
        local linear = floor(dispcnt / 64) % 2 == 1
        local unit = o.big and 2 or 1
        local step = linear and o.w / 8 * unit or 32
        local tile = o.tile
        if o.big and not linear then tile = tile - tile % 2 end
        local from = dispcnt % 8 >= 3 and 512 or 0
        local cache = cacheFor(base + (o.big and 0 or o.pal * 16), o.hflip, o.big)
        if not o.pa and not mosaic then
            if o.vflip then line = o.h - 1 - line end
            local fine = line % 8
            local start = tile + (line - fine) / 8 * step
            local last = o.w / 8 - 1
            for i = 0, last do
                local x = o.x + (o.hflip and last - i or i) * 8
                if x + 8 > x0 and x < x1 then
                    local n = (start + i * unit) % 1024
                    if not linear then n = start % 1024 - start % 32 + (start + i * unit) % 32 end
                    if n >= from then
                        if o.big then
                            local at = 16385 + n * 8 + fine * 2
                            local a, b = VR[at] or 0, VR[at + 1] or 0
                            if o.hflip then a, b = b, a end
                            for h = 0, 4, 4 do
                                if a ~= 0 then
                                    local t = cache[a] or row8(cache, a)
                                    for j = 1, 4 do
                                        local p, q = t[j], x + h + j
                                        if p and q > x0 and q <= x1 then D[q] = p end
                                    end
                                end
                                a = b
                            end
                        else
                            local w = VR[16385 + n * 8 + fine]
                            if w ~= 0 then
                                local t = cache[w] or row4(cache, w)
                                for j = 1, 8 do
                                    local p, q = t[j], x + j
                                    if p and q > x0 and q <= x1 then D[q] = p end
                                end
                            end
                        end
                    end
                end
            end
            return
        end
        -- rotated, stretched or in coarse blocks: every pixel on its own
        local pa, pb, pc, pd = o.pa or 256, o.pb or 0, o.pc or 0, o.pd or 256
        local w, h = o.w, o.h
        local cy = line - o.bh / 2
        for i = 0, o.bw - 1 do
            local q = o.x + i
            if q >= x0 and q < x1 then
                local c = i
                if mosaic then
                    c = i - q % mh
                    if c < 0 then c = 0 end
                end
                c = c - o.bw / 2
                local x, y2 = floor((pa * c + pb * cy) / 256) + w / 2, floor((pc * c + pd * cy) / 256) + h / 2
                if x >= 0 and y2 >= 0 and x < w and y2 < h then
                    if o.hflip then x = w - 1 - x end
                    if o.vflip then y2 = h - 1 - y2 end
                    local fx, fy = x % 8, y2 % 8
                    local n = tile + (y2 - fy) / 8 * step
                    local c = n + (x - fx) / 8 * unit
                    if linear then n = c % 1024 else n = n % 1024 - n % 32 + c % 32 end
                    if n >= from then
                        if o.big then
                            local v = byteAt(65536 + (n * 32 + fy * 8 + fx) % 32768)
                            if v > 0 then D[q + 1] = base + v end
                        else
                            local v = floor(VR[16385 + n * 8 + fy] / 16 ^ fx) % 16
                            if v > 0 then D[q + 1] = base + o.pal * 16 + v end
                        end
                    end
                end
            end
        end
    end

    ---------------------------------------------------------------- one line
    local O, SEMI = {}, 1048576         -- sprites of a line: number + SEMI if it mixes + 2 * SEMI * priority
    local KINDS = { [0] = { 1, 1, 1, 1 }, { 1, 1, 2, false }, { false, false, 2, 2 }, { false, false, 3, false }, { false, false, 3, false }, { false, false, 3, false }, {}, {} }
    local function layers(y, x0, x1, D, mask)       -- mask: what this part of the line shows, bit 5: effects
        local dispcnt = IO[0]
        local mode = dispcnt % 8
        local shown = band(floor(dispcnt / 256) % 32, mask)
        local effects = mask >= 32
        local plain = (fade and not effects) and 3072 or 0
        local empty = 2560 + plain
        for q = x0 + 1, x1 do D[q] = empty end
        -- Sprites don't mix with each other, only with what lies behind all of them.
        local all = effects and effect == 1 and has(first, 4)
        local mixing = false
        if shown >= 16 then
            for p = 0, 3 do
                local l = lines[p][y]
                if l and (all or l.semi) then mixing = true end
            end
        end
        if mixing then
            for q = x0 + 1, x1 do O[q] = false end
            for p = 3, 0, -1 do
                local l = lines[p][y]
                for i = 1, l and #l or 0 do
                    sprite(l[i], y, x0, x1, O, 2304 + plain + p * 2 * SEMI + ((all or l[i].semi) and SEMI or 0))
                end
            end
        end
        for p = 3, 0, -1 do
            for bg = 3, 0, -1 do
                if floor(shown / 2 ^ bg) % 2 == 1 and IO[8 + bg * 2] % 4 == p then
                    local kind = KINDS[mode][bg + 1]
                    local mosaic = floor(IO[8 + bg * 2] / 64) % 2 == 1 and IO[0x4C] % 256 or 0
                    local mixes = effects and effect == 1 and has(first, bg)
                    local to = D
                    local mh, start = mosaic % 16 + 1, x0
                    if mixes or mosaic > 0 then
                        start = x0 - x0 % mh        -- a block may begin outside of this part
                        clear(start, x1)
                        to = T
                    end
                    local base = bg * 512 + plain
                    local back = mosaic > 0 and y % (floor(mosaic / 16) + 1) or 0
                    if kind == 1 then textLine(bg, y - back, start, x1, to, base)
                    elseif kind == 2 then affineLine(bg, start, x1, to, base, back)
                    elseif kind == 3 then bitmapLine(mode, start, x1, to, base, back) end
                    if to == T then
                        if mh > 1 then
                            for q = x1 - 1, x0, -1 do T[q + 1] = T[q - q % mh + 1] end
                        end
                        if mixes then blend(x0, x1, D)
                        else for q = x0 + 1, x1 do if T[q] then D[q] = T[q] end end end
                    end
                end
            end
            if mixing then              -- sprites were put together before
                local from, any = p * 2 * SEMI, false
                for q = x0 + 1, x1 do
                    local v = O[q]
                    if v and v >= from and v < from + 2 * SEMI then
                        v = v - from
                        if v >= SEMI then T[q], any = v - SEMI, true else D[q], T[q] = v, false end
                    else T[q] = false end
                end
                if any then blend(x0, x1, D) end
            else
                local l = shown >= 16 and lines[p][y]
                if l then for i = 1, #l do sprite(l[i], y, x0, x1, D, 2304 + plain) end end
            end
        end
    end

    local W, B = {}, {}                 -- line and mask of the sprite window
    local function drawLine(y)
        local dispcnt = IO[0]
        if dispcnt % 256 >= 128 then    -- switched off: white
            if not P[DIRECT + 32767] then P[DIRECT + 32767] = rgb(32767) end
            for q = 1, 240 do L[q] = DIRECT + 32767 end
            return
        end
        local windows = floor(dispcnt / 8192)
        if windows == 0 then layers(y, 0, 240, L, 63) return end
        local outside = IO[0x4A] % 64
        local parts = { 0, 240, outside }
        for w = 1, 0, -1 do
            if floor(windows / 2 ^ w) % 2 == 1 then
                local v, h = IO[0x44 + w * 2], IO[0x40 + w * 2]
                local y0, y1 = floor(v / 256), v % 256
                if y0 <= y1 and y >= y0 and y < y1 or y0 > y1 and (y >= y0 or y < y1) then
                    local a, b = floor(h / 256), h % 256
                    local mask = floor(IO[0x48] / 256 ^ w) % 64
                    if b > 240 then b = 240 end
                    if a > 240 then a = 240 end
                    local spans = a <= b and { a, b } or { a, 240, 0, b }
                    for s = 1, #spans, 2 do
                        local from, to = spans[s], spans[s + 1]
                        if from < to then
                            local new = {}
                            for i = 1, #parts, 3 do
                                local p0, p1, k = parts[i], parts[i + 1], parts[i + 2]
                                if p0 < from then
                                    new[#new + 1] = p0 new[#new + 1] = p1 < from and p1 or from new[#new + 1] = k
                                end
                                if p1 > to then
                                    new[#new + 1] = p0 > to and p0 or to new[#new + 1] = p1 new[#new + 1] = k
                                end
                            end
                            new[#new + 1] = from new[#new + 1] = to new[#new + 1] = mask
                            parts = new
                        end
                    end
                end
            end
        end
        for i = 1, #parts, 3 do layers(y, parts[i], parts[i + 1], L, parts[i + 2]) end
        -- the window made of sprites lies under the other two
        if windows >= 4 and dispcnt % 8192 >= 4096 and windowLines[y] then
            for q = 1, 240 do B[q] = false end
            for _, o in ipairs(windowLines[y]) do sprite(o, y, 0, 240, B, 2304) end
            layers(y, 0, 240, W, floor(IO[0x4A] / 256) % 64)
            local free = {}
            for q = 1, 240 do free[q] = true end
            for w = 0, 1 do
                if floor(windows / 2 ^ w) % 2 == 1 then
                    local v, h = IO[0x44 + w * 2], IO[0x40 + w * 2]
                    local y0, y1 = floor(v / 256), v % 256
                    if y0 <= y1 and y >= y0 and y < y1 or y0 > y1 and (y >= y0 or y < y1) then
                        local a, b = floor(h / 256), h % 256
                        for q = 1, 240 do
                            if a <= b and q > a and q <= b or a > b and (q > a or q <= b) then free[q] = false end
                        end
                    end
                end
            end
            for q = 1, 240 do if B[q] and free[q] then L[q] = W[q] end end
        end
    end

    ---------------------------------------------------------------- drawing as late as possible
    local vc, phase, drawing, done = 0, 0, false, 0     -- line, 1 in its blank part, is this frame shown, lines done
    local colorsOld, allColorsOld, memoryOld = {}, true, true
    local function flush(to)
        if to > 160 then to = 160 end
        if done >= to then return end
        if memoryOld then version, memoryOld = version + 1, false end
        if #mixed > 50000 then colorsOld[0] = true end      -- forgets the mixed colours
        if rowCount > 60000 then rows, rowCount, tileRows = {}, 0, {} end
        if spritesOld then sortSprites() end
        if allColorsOld or next(colorsOld) then
            if allColorsOld then
                local b = IO[0x50]
                effect, first, second = floor(b / 64) % 4, b % 64, floor(b / 256) % 64
                eva, evb, evy = IO[0x52] % 32, floor(IO[0x52] / 256) % 32, IO[0x54] % 32
                if eva > 16 then eva = 16 end
                if evb > 16 then evb = 16 end
                if evy > 16 then evy = 16 end
                fade = effect >= 2
                P = {}
                for i = 0, 511 do setColor(i) end
                allColorsOld = false
            else
                for i in pairs(colorsOld) do setColor(i) end
                for i = 1, #mixed do P[mixed[i]] = nil end
            end
            colorsOld, mixed = {}, {}
        end
        local b2, b3, b4, b5 = s16(IO[0x22]), s16(IO[0x26]), s16(IO[0x32]), s16(IO[0x36])
        for y = done, to - 1 do
            drawLine(y)
            env.line(y, L, P)
            refX[2], refY[2], refX[3], refY[3] = refX[2] + b2, refY[2] + b3, refX[3] + b4, refY[3] + b5
        end
        done = to
    end
    local function soon()               -- something changes now: draw what came before it
        if drawing and vc < 160 and done < vc + phase then flush(vc + phase) end
    end
    function m.display(what, i)
        if drawing and vc < 160 and done < vc + phase then flush(vc + phase) end
        if what == 6 then memoryOld = true elseif what == 5 then colorsOld[i - 1] = true else spritesOld = true end
    end

    ---------------------------------------------------------------- DMA
    local DMA = {}
    for i = 0, 3 do DMA[i] = { s = 0, d = 0, n = 0, c = 0 } end
    local STEP = { [0] = 1, -1, 0, 1 }
    local stolen = 0                    -- cycles the processor had to wait
    local function runDma(i)
        local t = DMA[i]
        local c, n = t.c, t.n
        local size = c % 2048 >= 1024 and 4 or 2
        local ds, ss = STEP[floor(c / 32) % 4] * size, STEP[floor(c / 128) % 4] * size
        local s, d = t.s - t.s % size, t.d - t.d % size
        local card = d >= 0x0D000000 and d < 0x0E000000 or s >= 0x0D000000 and s < 0x0E000000
        if card and d >= 0x0D000000 then m.eeWidth(n) end
        if s >= 0x08000000 and s < 0x0E000000 then ss = size end
        if s < 0x02000000 then ss = 0 end
        if size == 4 then m.copy32(s, d, n, ss, ds) else m.copy16(s, d, n, ss, ds) end
        if card and d >= 0x0D000000 then m.eeDone() end
        t.s, t.d = s + n * ss, d + n * ds
        stolen = stolen + n * (size == 4 and 3 or 2)
        if c % 1024 >= 512 and c % 16384 >= 4096 then     -- again next time
            local l = IO[0xB8 + i * 12] % (i == 3 and 65536 or 16384)
            t.n = l > 0 and l or (i == 3 and 65536 or 16384)
            if floor(c / 32) % 4 == 3 then t.d = t.to end
        else
            t.c = c % 32768
            IO[0xBA + i * 12] = t.c
        end
        if c % 32768 >= 16384 then raise(256 * 2 ^ i) end
    end
    local function dmaAt(when)          -- 1: start of the vertical, 2: of a horizontal blank
        for i = 0, 3 do
            local c = DMA[i].c
            if c >= 32768 and floor(c / 4096) % 4 == when then runDma(i) end
        end
    end

    ---------------------------------------------------------------- timers
    local TM = {}
    for i = 0, 3 do TM[i] = { on = false, c = 0, reload = 0, count = 0, part = 0, pre = 1 } end
    local PRE = { [0] = 1, 64, 256, 1024 }
    local running = 0
    local function advance(cycles)
        local over = 0
        for i = 0, 3 do
            local t = TM[i]
            if t.on then
                local n = over
                if not t.chained then
                    local all = t.part + cycles
                    t.part = all % t.pre
                    n = (all - t.part) / t.pre
                end
                over = 0
                n = t.count + n
                if n >= 65536 then
                    local span = 65536 - t.reload
                    n = n - 65536
                    over = floor(n / span) + 1
                    n = t.reload + n % span
                    if t.c % 128 >= 64 then raise(8 * 2 ^ i) end
                end
                t.count = n
            else over = 0 end
        end
    end

    ---------------------------------------------------------------- registers
    local keys = 1023
    local function status()
        local v = IO[4]
        v = v - v % 8
        if vc >= 160 and vc < 227 then v = v + 1 end
        if phase == 1 then v = v + 2 end
        if vc == floor(v / 256) then v = v + 4 end
        return v
    end
    local function read(o)
        if o == 4 then return status() elseif o == 6 then return vc elseif o == 0x130 then return keys
        elseif o >= 0x100 and o < 0x110 then
            if o % 4 == 0 then return TM[(o - 0x100) / 4].count end
        elseif o == 0x200 then return (m.irqRegisters())
        elseif o == 0x202 then local _, f = m.irqRegisters() return f
        elseif o == 0x208 then local _, _, e = m.irqRegisters() return e
        elseif o == 0x84 then return IO[o] >= 128 and 128 or 0
        elseif o >= 0x10 and o < 0x48 or o >= 0xA0 and o < 0xB8 or o == 0x4C or o == 0x54 then return 0
        elseif o >= 0xB8 and o < 0xE0 then return (o - 0xBA) % 12 == 0 and IO[o] or 0 end
        return IO[o]
    end
    local function write(o, v, part)
        if part then                    -- only one byte of it
            if o == 0x202 then v = part == 1 and v * 256 or v
            elseif o == 0x300 then
                if part == 1 then m.halt() end
                return
            else
                local old = o >= 0x200 and o <= 0x208 and read(o) or IO[o]
                v = part == 1 and old % 256 + v * 256 or old - old % 256 + v
            end
        end
        if o < 0x60 then
            if o == 6 then return end
            if o == 4 then IO[4] = v - v % 8 return end
            local same = IO[o] == v
            if not same then
                soon()
                IO[o] = v
                memoryOld = true
                if o >= 0x50 then allColorsOld = true end
            end
            if o >= 0x28 and o < 0x40 and o % 16 >= 8 then
                if same then soon() end
                latch(floor(o / 16), o % 16 < 12 and 1 or 2)
            end
        elseif o >= 0xB0 and o < 0xE0 then
            IO[o] = v
            local i = floor((o - 0xB0) / 12)
            if o == 0xBA + i * 12 then
                local t = DMA[i]
                local old = t.c
                t.c = v
                if v >= 32768 and old < 32768 then
                    local at = 0xB0 + i * 12
                    t.s = IO[at] + IO[at + 2] % (i == 0 and 2048 or 4096) * 65536
                    t.d = IO[at + 4] + IO[at + 6] % (i == 3 and 4096 or 2048) * 65536
                    t.to = t.d
                    local n = IO[at + 8] % (i == 3 and 65536 or 16384)
                    t.n = n > 0 and n or (i == 3 and 65536 or 16384)
                    if v % 16384 < 4096 then runDma(i) end
                end
            end
        elseif o >= 0x100 and o < 0x110 then
            local t = TM[floor((o - 0x100) / 4)]
            if o % 4 == 0 then t.reload = v return end
            IO[o] = v
            local on = v % 256 >= 128
            if on and not t.on then t.count, t.part = t.reload, 0 end
            t.on, t.c, t.pre, t.chained = on, v, PRE[v % 4], v % 8 >= 4 and o > 0x102
            running = 0
            for i = 0, 3 do if TM[i].on then running = running + 1 end end
        elseif o == 0x130 then return
        elseif o == 0x200 then m.setIrq(1, v) elseif o == 0x202 then m.setIrq(2, v) elseif o == 0x208 then m.setIrq(3, v)
        elseif o == 0x204 then
            local old = IO[o]
            IO[o] = v
            if old ~= v then m.retime() end
        elseif o < 0x400 then IO[o] = v end
    end
    m.connect(read, write)
    IO[0] = 0x80
    IO[0x20], IO[0x26], IO[0x30], IO[0x36] = 256, 256, 256, 256
    IO[0x88], IO[0x134] = 0x200, 0x8000

    ---------------------------------------------------------------- time
    local DRAW, BLANK = 1006, 226       -- cycles of the two parts of a line
    R[17] = DRAW
    m.frames = 0

    function m.setKeys(pressed) keys = 1023 - pressed end

    -- Runs to the start of the next vertical blank. With a deadline it may return false before that: call it again.
    local started = false
    function m.frame(draw, late)
        if not started then
            started = true
            drawing = draw
            done = 0
            if vc >= 160 then
                local k = IO[0x132]     -- interrupt from buttons
                if k % 32768 >= 16384 then
                    local want, down = k % 1024, 1023 - keys
                    local hit = band(want, down)
                    if k >= 32768 and hit == want or k < 32768 and hit > 0 then raise(4096) end
                end
            end
        end
        while true do
            m.run()
            if phase == 0 then
                phase = 1
                R[17] = R[17] + BLANK - stolen
                stolen = 0
                if running > 0 then advance(DRAW) end
                if vc < 160 then dmaAt(2) end
                if IO[4] % 32 >= 16 then raise(2) end
            else
                phase = 0
                vc = vc + 1
                if vc == 228 then vc = 0 end
                R[17] = R[17] + DRAW - stolen
                stolen = 0
                if running > 0 then advance(BLANK) end
                if vc == floor(IO[4] / 256) and IO[4] % 64 >= 32 then raise(4) end
                if vc == 160 then
                    if drawing then flush(160) end
                    drawing = false
                    for bg = 2, 3 do latch(bg, 1) latch(bg, 2) end
                    if IO[4] % 16 >= 8 then raise(1) end
                    dmaAt(1)
                    m.frames = m.frames + 1
                    started = false
                    return true
                end
                if late and vc % 8 == 0 then
                    if drawing and vc < 160 then flush(vc) end      -- in parts, so it can stop in between
                    if late() then return false end
                end
            end
        end
    end
    return m
end
