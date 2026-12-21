-- Game Boy Advance emulator, part 1: memory, processor and the functions of the console's BIOS.
--
-- Interpreting every instruction would be far too slow in Lua. So pieces of the game's code are translated into Lua
-- functions the first time they run, with the console's registers as local variables. Most instructions become one line.
local byte, char, concat, floor = string.byte, string.char, table.concat, math.floor
local unpack = table.unpack or unpack
local band, bor, bxor, arshift, rrot = bit32.band, bit32.bor, bit32.bxor, bit32.arshift, bit32.rrotate
local M, HI = 4294967296, 2147483648
local IWB, EWB, VRB = 0x03000000 - 4, 0x02000000 - 4, 0x06000000 - 4   -- where each table's entry 0 would be

shared.pocketadvance_cpu = function(rom, env)
    local m = {}                        -- what part 2 and the script use
    local IW, EW, VR, PA, OA, IO = {}, {}, {}, {}, {}, {}
    for i = 1, 8192 do IW[i] = 0 end
    for i = 1, 65536 do EW[i] = 0 end
    for i = 1, 24576 do VR[i] = 0 end
    for i = 1, 512 do PA[i], OA[i] = 0, 0 end
    for i = 0, 1023 do IO[i] = 0 end
    m.IW, m.EW, m.VR, m.PA, m.OA, m.IO = IW, EW, VR, PA, OA, IO
    local R = {}                        -- 1-15: r0-r14, 17: cycles left, 18: last result (N and Z), 19: C, 20: V
    for i = 1, 20 do R[i] = 0 end
    R[18] = 1
    m.R = R

    ---------------------------------------------------------------- cartridge
    local PAGE = 3072
    local RP, loaded = {}, 0            -- pages of 768 words, read from the file when first used
    local data, romSize = rom.data, rom.size
    local gpio                          -- clock chip: { data, direction, readable }

    local function page(n)
        if loaded >= 4000 then
            for k in pairs(RP) do RP[k] = nil end
            loaded = 0
        end
        loaded = loaded + 1
        local s, at, p = data, n * PAGE, {}
        if at + PAGE > #s then          -- the end of the game
            s, at = s:sub(at + 1), 0
            s = s .. ("\255"):rep(PAGE - #s)
        end
        for w = 1, 768, 4 do
            local a, b, c, d, e, f, g, h, i, j, k, l, q, r, t, u = byte(s, at + 1, at + 16)
            p[w] = a + b * 256 + c * 65536 + d * 16777216
            p[w + 1] = e + f * 256 + g * 65536 + h * 16777216
            p[w + 2] = i + j * 256 + k * 65536 + l * 16777216
            p[w + 3] = q + r * 256 + t * 65536 + u * 16777216
            at = at + 16
        end
        if n == 0 and gpio and gpio[3] == 1 then
            p[50], p[51] = gpio[1] + gpio[2] * 65536, 1
        end
        RP[n + 1] = p
        return p
    end

    ---------------------------------------------------------------- save chip
    local kind = rom.save               -- "sram", "flash64", "flash128", "eeprom" or nil
    local saveSize = kind == "sram" and 32768 or kind == "flash64" and 65536 or kind == "flash128" and 131072
        or kind == "eeprom" and 8192 or 0
    local SECTOR = 1024
    local SV, parts, dirty = {}, {}, {}
    m.saveSize, m.saveWrites = saveSize, 0
    function m.loadSave(s)
        for i = 1, saveSize, 64 do
            local v = { byte(s, i, i + 63) }
            for k = 1, 64 do SV[i + k - 1] = v[k] or 255 end
        end
        parts, dirty = {}, {}
    end
    function m.saveData()
        for p = 0, saveSize / SECTOR - 1 do
            if dirty[p] or not parts[p + 1] then
                local t = {}
                for i = 0, SECTOR - 1, 64 do
                    local o = p * SECTOR + i
                    t[#t + 1] = char(unpack(SV, o + 1, o + 64))
                end
                parts[p + 1] = concat(t)
            end
        end
        dirty = {}
        return concat(parts)
    end
    local function keep(i, v)
        if SV[i + 1] ~= v then
            SV[i + 1] = v
            dirty[floor(i / SECTOR)] = true
            m.saveWrites = m.saveWrites + 1
        end
    end

    local flash = { step = 0, mode = 0, bank = 0 }
    local function saveRead(a)
        a = a % 65536
        if kind == "sram" then return SV[a % 32768 + 1] end
        if kind ~= "flash64" and kind ~= "flash128" then return 255 end
        if flash.mode == 2 and a < 2 then
            if kind == "flash128" then return a == 0 and 0x62 or 0x13 end
            return a == 0 and 0x32 or 0x1B
        end
        return SV[flash.bank * 65536 + a + 1]
    end
    local function saveWrite(a, v)
        a = a % 65536
        if kind == "sram" then keep(a % 32768, v) return end
        if kind ~= "flash64" and kind ~= "flash128" then return end
        local f = flash
        if f.mode == 1 then
            local i = f.bank * 65536 + a
            keep(i, band(v, SV[i + 1]))
            f.mode = 0
        elseif f.mode == 3 then
            f.mode = 0
            if a == 0 and kind == "flash128" then f.bank = v % 2 end
        elseif f.step == 0 then
            if a == 0x5555 and v == 0xAA then f.step = 1 elseif v == 0xF0 then f.mode = 0 end
        elseif f.step == 1 then
            f.step = a == 0x2AAA and v == 0x55 and 2 or 0
        else
            f.step = 0
            if f.erase then
                f.erase = nil
                if v == 0x10 and a == 0x5555 then
                    for i = 0, saveSize - 1 do keep(i, 255) end
                elseif v == 0x30 then
                    local o = f.bank * 65536 + a - a % 4096
                    for i = o, o + 4095 do keep(i, 255) end
                end
            elseif a == 0x5555 then
                if v == 0x90 then f.mode = 2 elseif v == 0xF0 then f.mode = 0 elseif v == 0xA0 then f.mode = 1
                elseif v == 0xB0 then f.mode = 3 elseif v == 0x80 then f.erase = true end
            end
        end
    end

    -- EEPROM: one bit at a time, sent by DMA channel 3
    local ee = { bits = {}, wide = true, out = 0 }
    local function eeDone()             -- a whole message has arrived
        local b, n = ee.bits, ee.wide and 14 or 6
        ee.bits = {}
        if #b < n + 2 or b[1] ~= 1 then return end
        local a = 0
        for i = 3, n + 2 do a = a * 2 + b[i] end
        a = a % 1024 * 8
        if b[2] == 1 then ee.at, ee.out = a, 0
        elseif #b >= n + 66 then
            for k = 0, 7 do
                local v = 0
                for i = 1, 8 do v = v * 2 + b[n + 2 + k * 8 + i] end
                keep(a + k, v)
            end
        end
    end
    local function eeRead()
        if not ee.at then return 1 end
        local i = ee.out - 4
        ee.out = ee.out + 1
        if i < 0 then return 0 end
        if i >= 64 then ee.at = nil return 1 end
        return floor(SV[ee.at + floor(i / 8) + 1] / 2 ^ (7 - i % 8)) % 2
    end
    local eeFrom = kind ~= "eeprom" and M or romSize > 0x1000000 and 0x0DFFFF00 or 0x0D000000

    ---------------------------------------------------------------- clock chip
    -- Three wires, commands and answers go over them one bit at a time, lowest bit first.
    local clock
    if rom.clock and env.date then
        gpio = { 0, 0, 0 }
        clock = { step = 0, value = 0, count = 0, left = 0, control = 0x40, data = {} }
    end
    local function bcd(v) return floor(v / 10) * 16 + v % 10 end
    local function clockByte()
        local k, v = clock, clock.value
        k.value, k.count = 0, 0
        if k.command then
            if k.command == 4 then k.control = v end
            k.left = k.left - 1
            if k.left <= 0 then k.command = nil end
            return
        end
        if v % 16 ~= 6 then return end
        local c, d = floor(v / 16) % 8, env.date()
        local hour = d.hour
        if band(k.control, 0x40) == 0 then hour = hour % 12 end
        hour = bcd(hour) + (d.hour >= 12 and 0x80 or 0)
        local all = { bcd(d.year % 100), bcd(d.month), bcd(d.day), d.weekday % 7, hour, bcd(d.minute), bcd(d.second) }
        if c == 0 then k.control, k.data = 0, {}
        elseif c == 2 then k.data = all
        elseif c == 6 then k.data = { all[5], all[6], all[7] }
        elseif c == 4 then k.data = { k.control }
        else k.data = {} end
        k.left, k.at = #k.data, 1
        k.command, k.read = k.left > 0 and c or nil, v >= 128
    end
    local function clockPins()
        local k, p = clock, gpio[1]
        local sck, sio, cs = p % 2, floor(p / 2) % 2, floor(p / 4) % 2
        if k.step == 0 then
            if sck == 1 and cs == 0 then k.step = 1 end
        elseif k.step == 1 then
            if sck == 1 and cs == 1 then
                k.step, k.command, k.value, k.count = 2, nil, 0, 0
            elseif sck == 0 then k.step = 0 end
        elseif sck == 1 and cs == 0 then k.step, k.command, k.value, k.count = 1, nil, 0, 0
        elseif sck == 0 then k.bit = sio
        elseif k.command and k.read then
            local bit = floor(k.data[k.at] / 2 ^ k.count) % 2
            k.count = k.count + 1
            if k.count == 8 then
                k.count, k.at, k.left = 0, k.at + 1, k.left - 1
                if k.left <= 0 then k.command = nil end
            end
            gpio[1] = band(gpio[1], gpio[2]) + band(5 + bit * 2, 15 - gpio[2])
        else
            k.value = k.value + (k.bit or 0) * 2 ^ k.count
            k.count = k.count + 1
            if k.count == 8 then clockByte() end
        end
    end
    local function gpioWrite(a, v)
        if a == 0xC4 then
            gpio[1] = band(gpio[1], 15 - gpio[2]) + band(v, gpio[2])
            clockPins()
        elseif a == 0xC6 then gpio[2] = v % 16
        elseif a == 0xC8 then gpio[3] = v % 2 RP[1] = nil
        else return end
        local p = RP[1] or page(0)
        if gpio[3] == 1 then p[50] = gpio[1] + gpio[2] * 65536 end
    end

    ---------------------------------------------------------------- memory
    m.display = function() end          -- part 2: called before anything that can be seen changes
    local CI, CE = {}, {}               -- words of translated code in the two work memories
    local code = {}                     -- address (+1 for Thumb) -> function
    local function changed(list, i)
        for _, pc in ipairs(list[i]) do code[pc] = nil end
        list[i] = nil
    end

    local ioRead, ioWrite
    local r32, w32, w16, w8
    local function slow(a)              -- a is a multiple of 4
        local g = floor(a / 16777216)
        if g == 3 then return IW[a % 32768 / 4 + 1]
        elseif g == 2 then return EW[a % 262144 / 4 + 1]
        elseif g == 4 then
            local o = a % 16777216
            if o >= 1024 then return 0 end
            return ioRead(o) + ioRead(o + 2) * 65536
        elseif g == 5 then
            local i = a % 1024 / 2
            return PA[i + 1] + PA[i + 2] * 65536
        elseif g == 6 then
            local o = a % 131072
            if o >= 98304 then o = o - 32768 end
            return VR[o / 4 + 1]
        elseif g == 7 then
            local i = a % 1024 / 2
            return OA[i + 1] + OA[i + 2] * 65536
        elseif g >= 8 and g < 14 then
            local o = a % 33554432
            if o >= romSize then
                local h = o / 2 % 65536
                return h + (h + 1) % 65536 * 65536
            end
            local i = o % PAGE
            local p = (o - i) / PAGE
            return (RP[p + 1] or page(p))[i / 4 + 1]
        elseif g == 14 then return saveRead(a) * 0x01010101 end
        return 0
    end

    function r32(a)
        local v
        if a < 0x04000000 then
            v = IW[(a - IWB) / 4] or EW[(a - EWB) / 4]
        elseif a >= 0x08000000 then
            local o = a - 0x08000000
            local i = o % PAGE
            local p = RP[(o - i) / PAGE + 1]
            if p then v = p[i / 4 + 1] end
        else
            v = VR[(a - VRB) / 4]
        end
        if v then return v end
        local k = a % 4
        if k == 0 then return slow(a % M) end
        return rrot(slow((a - k) % M), k * 8)
    end
    local function r16(a)
        local k, v = a % 4
        if a < 0x04000000 then
            v = IW[(a - k - IWB) / 4] or EW[(a - k - EWB) / 4]
        elseif a >= 0x08000000 then
            if a >= eeFrom and a < 0x0E000000 then return eeRead() end
            local o = a - 0x08000000
            local i = o % PAGE
            local p = RP[(o - i) / PAGE + 1]
            if p then v = p[(i - k) / 4 + 1] end
        end
        if not v then v = slow((a - k) % M) end
        if k == 0 then return v % 65536 elseif k == 2 then return (v - v % 65536) / 65536 end
        if k == 1 then return rrot(v % 65536, 8) end
        return rrot((v - v % 65536) / 65536, 8)
    end
    local function r8(a)
        local k, v = a % 4
        if a < 0x04000000 then
            v = IW[(a - k - IWB) / 4] or EW[(a - k - EWB) / 4]
        elseif a >= 0x08000000 then
            if a >= 0x0E000000 then return saveRead(a) end
            local o = a - 0x08000000
            local i = o % PAGE
            local p = RP[(o - i) / PAGE + 1]
            if p then v = p[(i - k) / 4 + 1] end
        end
        if not v then v = slow((a - k) % M) end
        if k == 0 then return v % 256 elseif k == 1 then return (v % 65536 - v % 256) / 256
        elseif k == 2 then return (v % 16777216 - v % 65536) / 65536 end
        return (v - v % 16777216) / 16777216
    end
    local function rs16(a)
        local v
        if a % 2 == 1 then
            v = r8(a)
            return v < 128 and v or v + 0xFFFFFF00
        end
        v = r16(a)
        return v < 32768 and v or v + 0xFFFF0000
    end
    local function rs8(a)
        local v = r8(a)
        return v < 128 and v or v + 0xFFFFFF00
    end

    function w32(a, v)
        if a < 0x04000000 then
            local i = (a - IWB) / 4
            local old = IW[i]
            if old then
                if CI[i] and old ~= v then changed(CI, i) end
                IW[i] = v
                return
            end
            i = (a - EWB) / 4
            old = EW[i]
            if old then
                if CE[i] and old ~= v then changed(CE, i) end
                EW[i] = v
                return
            end
        end
        a = (a - a % 4) % M
        local g = floor(a / 16777216)
        if g == 3 then w32(0x03000000 + a % 32768, v)
        elseif g == 2 then w32(0x02000000 + a % 262144, v)
        elseif g == 6 then
            local o = a % 131072
            if o >= 98304 then o = o - 32768 end
            o = o / 4 + 1
            if VR[o] ~= v then m.display(6) VR[o] = v end
        elseif g == 14 then saveWrite(a, v % 256)
        elseif g >= 4 and g < 14 then
            w16(a, v % 65536)
            w16(a + 2, (v - v % 65536) / 65536)
        end
    end
    function w16(a, v)
        a = a - a % 2
        local k = a % 4
        if a < 0x04000000 then
            local i, T, C = (a - k - IWB) / 4, IW, CI
            local old = T[i]
            if not old then
                i, T, C = (a - k - EWB) / 4, EW, CE
                old = T[i]
                if not old then
                    local g = floor(a / 16777216)
                    if g == 3 then w16(0x03000000 + a % 32768, v) elseif g == 2 then w16(0x02000000 + a % 262144, v) end
                    return
                end
            end
            local lo, new = old % 65536
            if k == 0 then new = old - lo + v else new = lo + v * 65536 end
            if C[i] and old ~= new then changed(C, i) end
            T[i] = new
            return
        end
        a = a % M
        local g = floor(a / 16777216)
        if g == 4 then
            local o = a % 16777216
            if o < 1024 then ioWrite(o, v) end
        elseif g == 5 then
            local i = a % 1024 / 2 + 1
            if PA[i] ~= v then m.display(5, i) PA[i] = v end
        elseif g == 6 then
            local o = a % 131072
            if o >= 98304 then o = o - 32768 end
            local i = (o - k) / 4 + 1
            local old = VR[i]
            local lo, new = old % 65536
            if k == 0 then new = old - lo + v else new = lo + v * 65536 end
            if old ~= new then m.display(6) VR[i] = new end
        elseif g == 7 then
            local i = a % 1024 / 2 + 1
            if OA[i] ~= v then m.display(7) OA[i] = v end
        elseif g == 8 then
            if gpio then gpioWrite(a % 16777216, v) end
        elseif a >= eeFrom and g == 13 then ee.bits[#ee.bits + 1] = v % 2
        elseif g == 14 then saveWrite(a, v % 256) end
    end
    function w8(a, v)
        local k = a % 4
        if a < 0x04000000 then
            local i, T, C = (a - k - IWB) / 4, IW, CI
            local old = T[i]
            if not old then
                i, T, C = (a - k - EWB) / 4, EW, CE
                old = T[i]
                if not old then
                    local g = floor(a / 16777216)
                    if g == 3 then w8(0x03000000 + a % 32768, v) elseif g == 2 then w8(0x02000000 + a % 262144, v) end
                    return
                end
            end
            local new
            if k == 0 then new = old - old % 256 + v
            elseif k == 1 then new = old - old % 65536 + old % 256 + v * 256
            elseif k == 2 then new = old - old % 16777216 + old % 65536 + v * 65536
            else new = old % 16777216 + v * 16777216 end
            if C[i] and old ~= new then changed(C, i) end
            T[i] = new
            return
        end
        a = a % M
        local g = floor(a / 16777216)
        if g == 4 then
            local o = a % 16777216
            if o < 1024 then ioWrite(o - o % 2, v, o % 2) end
        elseif g == 5 then w16(a, v * 257)
        elseif g == 6 then
            if a % 131072 < (IO[0] % 8 >= 3 and 81920 or 65536) then w16(a, v * 257) end
        elseif g == 14 then saveWrite(a, v) end
    end
    m.r32, m.r16, m.r8, m.w32, m.w16, m.w8 = r32, r16, r8, w32, w16, w8

    -- where a block of n words lies, if it can be copied without looking at every address
    local function block(a, n, write)
        local T, i
        if a >= 0x03000000 and a + n * 4 <= 0x03008000 then T, i = IW, (a - IWB) / 4
        elseif a >= 0x02000000 and a + n * 4 <= 0x02040000 then T, i = EW, (a - EWB) / 4
        elseif a >= 0x06000000 and a + n * 4 <= 0x06018000 then T, i = VR, (a - VRB) / 4
        else return end
        if write then
            if T == VR then m.display(6)
            else
                local C = T == IW and CI or CE
                if next(C) then
                    for k = i, i + n - 1 do if C[k] then changed(C, k) end end
                end
            end
        end
        return T, i
    end
    local function copy32(s, d, n, ss, ds)          -- addresses are multiples of 4, ss and ds are -4, 0 or 4
        if ds == 4 and ss >= 0 and n > 3 then
            local S, si
            if ss == 4 then S, si = block(s, n) end
            local D, di = block(d, n, true)
            if D then
                if ss == 0 then
                    local v = r32(s)
                    for i = di, di + n - 1 do D[i] = v end
                elseif S then
                    si = si - di
                    for i = di, di + n - 1 do D[i] = S[i + si] end
                else
                    for i = di, di + n - 1 do D[i] = r32(s) s = s + 4 end
                end
                return
            end
        end
        for _ = 1, n do w32(d, r32(s)) s, d = s + ss, d + ds end
    end
    local function copy16(s, d, n, ss, ds)
        if n > 7 and s % 4 == 0 and d % 4 == 0 and ss == 2 and ds == 2 and s < 0x0D000000 and d >= 0x02000000 and d < 0x07000000 then
            copy32(s, d, floor(n / 2), 4, 4)
            if n % 2 == 1 then w16(d + n * 2 - 2, r16(s + n * 2 - 2)) end
            return
        end
        for _ = 1, n do w16(d, r16(s)) s, d = s + ss, d + ds end
    end

    ---------------------------------------------------------------- interrupts and modes
    local mode, irqOff, spsr = 0x1F, false, {}
    local halted, waitMask, waitBack = false, 0, 0
    local IE, IF, IME = 0, 0, 0
    local stash                         -- cycles left when the main loop should look at interrupts first
    local banks = { [0x1F] = {}, [0x12] = {}, [0x13] = {}, [0x11] = {}, [0x17] = {}, [0x1B] = {} }
    local fiq = { 0, 0, 0, 0, 0 }
    local function enter(new)
        if new == 0x10 then new = 0x1F end
        if new == mode or not banks[new] then return end
        local b = banks[mode]
        b[1], b[2] = R[14], R[15]
        if mode == 0x11 or new == 0x11 then
            for i = 1, 5 do fiq[i], R[i + 8] = R[i + 8], fiq[i] end
        end
        b = banks[new]
        R[14], R[15] = b[1], b[2]
        mode = new
    end
    local function flags(nz, cf, vf)
        return (nz >= HI and HI or 0) + (nz == 0 and 0x40000000 or 0) + cf * 0x20000000 + vf * 0x10000000
    end
    local function setFlags(v)
        local top = floor(v / 268435456)
        R[18] = top >= 8 and HI or floor(top / 4) % 2 == 1 and 0 or 1
        R[19], R[20] = floor(top / 2) % 2, top % 2
    end
    local function setStatus(v)
        setFlags(v)
        irqOff = floor(v / 128) % 2 == 1
        enter(v % 32)
    end
    local function look()
        if not irqOff and IME == 1 and band(IE, IF) ~= 0 then stash, R[17] = R[17], 0 end
    end

    local IRQ_BACK, WAIT = 0x138, 0x1C0 -- made-up addresses in the BIOS
    code[IRQ_BACK] = function()         -- the game's interrupt handler is done
        local sp = R[14]
        R[1], R[2], R[3], R[4], R[13] = r32(sp), r32(sp + 4), r32(sp + 8), r32(sp + 12), r32(sp + 16)
        local back, s = r32(sp + 20) - 4, spsr[0x12] or 0x1F
        R[14] = sp + 24
        setStatus(s)
        look()
        return floor(s / 32) % 2 == 1 and back + 1 or back
    end
    code[WAIT] = function()             -- waiting for certain interrupts
        local seen = r16(0x03007FF8)
        if band(seen, waitMask) ~= 0 then
            w16(0x03007FF8, band(seen, 65535 - waitMask))
            return waitBack
        end
        halted = true
        R[17] = 0
        return WAIT
    end
    function m.raise(bit)               -- bit: 1, 2, 4 ...
        if IF % (bit * 2) < bit then IF = IF + bit end
    end

    ---------------------------------------------------------------- arithmetic for translated code
    local function mul(a, b)
        local al = a % 65536
        return ((a - al) / 65536 * b % 65536 * 65536 + al * b) % M
    end
    local function long(a, b, signed, lo0, hi0)
        local al, bl = a % 65536, b % 65536
        local ah, bh = (a - al) / 65536, (b - bl) / 65536
        local p = al * bl
        local mid = al * bh + ah * bl + floor(p / 65536)
        local lo, hi = mid % 65536 * 65536 + p % 65536, ah * bh + floor(mid / 65536)
        if signed then
            if a >= HI then hi = hi - b end
            if b >= HI then hi = hi - a end
        end
        if lo0 then
            lo = lo + lo0
            if lo >= M then lo = lo - M hi = hi + 1 end
            hi = hi + hi0
        end
        return lo, hi % M
    end
    local function vAdd(a, b, c)        -- does the signed result not fit
        local s = (a >= HI and a - M or a) + (b >= HI and b - M or b) + (c or 0)
        return (s >= HI or s < -HI) and 1 or 0
    end
    local function vSub(a, b, c)
        local s = (a >= HI and a - M or a) - (b >= HI and b - M or b) - 1 + (c or 1)
        return (s >= HI or s < -HI) and 1 or 0
    end
    local function shift(how, v, n)     -- by a register
        n = n % 256
        if n == 0 then return v end
        if how == 0 then return n < 32 and v * 2 ^ n % M or 0
        elseif how == 1 then return n < 32 and floor(v / 2 ^ n) or 0
        elseif how == 2 then return arshift(v, n < 31 and n or 31) end
        return rrot(v, n % 32)
    end
    local function shiftC(how, v, n, c)
        n = n % 256
        if n == 0 then return c end
        if how == 0 then return n <= 32 and floor(v / 2 ^ (32 - n)) % 2 or 0
        elseif how == 1 then return n <= 32 and floor(v / 2 ^ (n - 1)) % 2 or 0
        elseif how == 2 then return floor(v / 2 ^ ((n < 32 and n or 32) - 1)) % 2 end
        return floor(v / 2 ^ ((n - 1) % 32)) % 2
    end

    ---------------------------------------------------------------- BIOS functions
    local function s32(v) return v >= HI and v - M or v end
    local function s16(v) return v >= 32768 and v - 65536 or v end
    local function trunc(v) return v < 0 and -floor(-v) or floor(v) end
    local function store(d, b, n, half)         -- n unpacked bytes to memory
        for i = n + 1, n + 4 do b[i] = b[i] or 0 end
        local i = 1
        if d % 4 == 0 then
            while i + 3 <= n do
                w32(d, b[i] + b[i + 1] * 256 + b[i + 2] * 65536 + b[i + 3] * 16777216)
                d, i = d + 4, i + 4
            end
        end
        if half then
            while i <= n do w16(d, b[i] + b[i + 1] * 256) d, i = d + 2, i + 2 end
        else
            while i <= n do w8(d, b[i]) d, i = d + 1, i + 1 end
        end
    end
    local function lz77(half)
        local s, d = R[1], R[2]
        local n, b, at = floor(r32(s) / 256), {}, 1
        s = s + 4
        while at <= n do
            local f = r8(s)
            s = s + 1
            for _ = 1, 8 do
                if f >= 128 then
                    local x, y = r8(s), r8(s + 1)
                    s = s + 2
                    local back = x % 16 * 256 + y + 1
                    for _ = 1, floor(x / 16) + 3 do b[at] = b[at - back] or 0 at = at + 1 end
                    f = (f - 128) * 2
                else
                    b[at] = r8(s)
                    s, at, f = s + 1, at + 1, f * 2
                end
                if at > n then break end
            end
        end
        store(d, b, n, half)
    end
    local function runLength(half)
        local s, d = R[1], R[2]
        local n, b, at = floor(r32(s) / 256), {}, 1
        s = s + 4
        while at <= n do
            local f = r8(s)
            s = s + 1
            if f >= 128 then
                local v = r8(s)
                s = s + 1
                for _ = 1, f - 125 do b[at] = v at = at + 1 end
            else
                for _ = 0, f do b[at] = r8(s) s, at = s + 1, at + 1 end
            end
        end
        store(d, b, n, half)
    end
    local function huffman()
        local s, d = R[1], R[2]
        local head = r32(s)
        local bits, n = head % 16, floor(head / 256)
        local tree = s + 5
        s = s + 4 + (r8(s + 4) + 1) * 2
        local node, out, have, word, left, done = tree, 0, 0, 0, 0, 0
        while done < n do
            if left == 0 then word, s, left = r32(s), s + 4, 32 end
            local bit = word >= HI and 1 or 0
            word, left = word * 2 % M, left - 1
            local v = r8(node)
            local child = node - node % 2 + v % 64 * 2 + 2 + bit
            if floor(v / (bit == 1 and 64 or 128)) % 2 == 1 then
                out, have = out + r8(child) % 2 ^ bits * 2 ^ have, have + bits
                if have >= 32 then
                    w32(d, out)
                    d, done, out, have = d + 4, done + 4, 0, 0
                end
                node = tree
            else
                node = child
            end
        end
    end
    local function unfilter(size, half)
        local s, d = R[1], R[2]
        local n, b, old = floor(r32(s) / 256), {}, 0
        s = s + 4
        if size == 1 then
            for i = 1, n do old = (old + r8(s)) % 256 b[i] = old s = s + 1 end
        else
            for i = 1, n, 2 do old = (old + r16(s)) % 65536 b[i], b[i + 1] = old % 256, floor(old / 256) s = s + 2 end
        end
        store(d, b, n, half)
    end
    local function bitUnpack()
        local s, d, p = R[1], R[2], R[3]
        local n, from, to, base = r16(p), r8(p + 2), r8(p + 3), r32(p + 4)
        local zero = base >= HI
        base = base % HI
        local out, have = 0, 0
        for _ = 1, n do
            local v = r8(s)
            s = s + 1
            for _ = 1, 8 / from do
                local x = v % 2 ^ from
                v = floor(v / 2 ^ from)
                if x ~= 0 or zero then x = x + base end
                out, have = bor(out, bit32.lshift(x, have)), have + to
                if have >= 32 then w32(d, out) d, out, have = d + 4, 0, 0 end
            end
        end
    end
    local function affine(object)
        local s, d, step = R[1], R[2], object and R[4] or 2
        for _ = 1, R[3] do
            local ox, oy, cx, cy = 0, 0, 0, 0
            if not object then
                ox, oy, cx, cy = s32(r32(s)), s32(r32(s + 4)), s16(r16(s + 8)), s16(r16(s + 10))
                s = s + 12
            end
            local sx, sy, t = s16(r16(s)), s16(r16(s + 2)), floor(r16(s + 4) / 256) / 128 * math.pi
            s = s + 8
            local c, n = math.cos(t), math.sin(t)
            local a, b, e, f = c * sx, -n * sx, n * sy, c * sy
            w16(d, trunc(a) % 65536)
            w16(d + step, trunc(b) % 65536)
            w16(d + step * 2, trunc(e) % 65536)
            w16(d + step * 3, trunc(f) % 65536)
            d = d + step * 4
            if not object then
                w32(d, trunc(ox - (a * cx + b * cy)) % M)
                w32(d + 4, trunc(oy - (e * cx + f * cy)) % M)
                d = d + 8
            end
        end
    end
    local function arctan(i)
        local a = -floor(i * i / 16384)
        local b = floor(0xA9 * a / 16384) + 0x390
        for _, k in ipairs({ 0x91C, 0xFB6, 0x16AA, 0x2081, 0x3651, 0xA2F9 }) do b = floor(b * a / 16384) + k end
        return floor(i * b / 65536), a % M, b % M
    end
    local function arctan2(x, y)
        local function at(p, q) return (arctan(trunc(p * 16384 / q))) end
        if y == 0 then return x >= 0 and 0 or 0x8000 end
        if x == 0 then return y >= 0 and 0x4000 or 0xC000 end
        if y >= 0 then
            if x >= 0 then
                if x >= y then return at(y, x) end
            elseif -x >= y then return at(y, x) + 0x8000 end
            return 0x4000 - at(x, y)
        end
        if x <= 0 then
            if -x > -y then return at(y, x) + 0x8000 end
        elseif x >= -y then return at(y, x) + 0x10000 end
        return 0xC000 - at(x, y)
    end
    local function divide(a, b)
        a, b = s32(a), s32(b)
        if b == 0 then R[1], R[2], R[4] = a < 0 and M - 1 or 1, a % M, 1 return end
        local q = trunc(a / b)
        R[1], R[2], R[4] = q % M, (a - q * b) % M, math.abs(q) % M
    end
    local function cpuSet(fast)
        local s, d, c = R[1], R[2], R[3]
        local n, fill = c % 2097152, floor(c / 16777216) % 2 == 1
        if fast then copy32(s - s % 4, d - d % 4, floor((n + 7) / 8) * 8, fill and 0 or 4, 4)
        elseif floor(c / 67108864) % 2 == 1 then copy32(s - s % 4, d - d % 4, n, fill and 0 or 4, 4)
        else copy16(s - s % 2, d - d % 2, n, fill and 0 or 2, 2) end
        R[17] = R[17] - n * 2
    end
    local function wait(clear, mask, back)
        IME, waitMask, waitBack = 1, mask, back
        if clear then
            w16(0x03007FF8, band(r16(0x03007FF8), 65535 - mask))
            halted, R[17] = true, 0
        end
        return WAIT
    end
    local reset
    local function swi(n, back)
        R[17] = R[17] - 40
        if n == 5 then return wait(true, 1, back)
        elseif n == 4 then return wait(R[1] ~= 0, R[2] % 65536, back)
        elseif n == 2 or n == 3 then halted, R[17] = true, 0
        elseif n == 6 then divide(R[1], R[2])
        elseif n == 7 then divide(R[2], R[1])
        elseif n == 8 then R[1] = floor(math.sqrt(R[1]))
        elseif n == 9 then
            local v, a, b = arctan(s16(R[1] % 65536))
            R[1], R[2], R[4] = v % M, a, b
        elseif n == 10 then R[1], R[4] = arctan2(s16(R[1] % 65536), s16(R[2] % 65536)) % 65536, 0x170
        elseif n == 11 then cpuSet(false) elseif n == 12 then cpuSet(true)
        elseif n == 13 then R[1] = 0xBAAE187F
        elseif n == 14 then affine(false) elseif n == 15 then affine(true)
        elseif n == 16 then bitUnpack() elseif n == 17 then lz77(false) elseif n == 18 then lz77(true)
        elseif n == 19 then huffman() elseif n == 20 then runLength(false) elseif n == 21 then runLength(true)
        elseif n == 22 then unfilter(1, false) elseif n == 23 then unfilter(1, true) elseif n == 24 then unfilter(2, true)
        elseif n == 31 then R[1] = floor(r32(R[1] + 4) / 2 ^ ((180 - R[2] - R[3] / 256) / 12)) % M
        elseif n == 0 then return reset()
        elseif n == 1 then
            local f = R[1]
            local function on(b) return floor(f / b) % 2 == 1 end
            ioWrite(0, 0x80)
            if on(1) then copy32(0, 0x02000000, 65536, 0, 4) end
            if on(2) then copy32(0, 0x03000000, 8064, 0, 4) end
            if on(4) then copy32(0, 0x05000000, 256, 0, 4) end
            if on(8) then copy32(0, 0x06000000, 24576, 0, 4) end
            if on(16) then copy32(0, 0x07000000, 256, 0, 4) end
            if on(128) then
                for i = 4, 0x5E, 2 do ioWrite(i, (i == 0x20 or i == 0x26 or i == 0x30 or i == 0x36) and 0x100 or 0) end
                for i = 0xB0, 0xDE, 2 do ioWrite(i, 0) end
                for i = 0x100, 0x10E, 2 do ioWrite(i, 0) end
                ioWrite(0x200, 0) ioWrite(0x202, 65535) ioWrite(0x208, 0)
            end
        end
        return back
    end

    ---------------------------------------------------------------- reading instructions
    -- Thumb instructions become the matching ARM ones. The second operand is k (a number) or m (a register) with
    -- st and sa (kind and amount of a shift) or rs (shift by that register).
    local ALU = { [0] = "and", "eor", "sub", "rsb", "add", "adc", "sbc", "rsc", "tst", "teq", "cmp", "cmn", "orr", "mov", "bic", "mvn" }
    local SMALL = { [0] = "and", [1] = "eor", [5] = "adc", [6] = "sbc", [8] = "tst", [10] = "cmp", [11] = "cmn", [12] = "orr", [14] = "bic", [15] = "mvn" }
    local SIZES = { [0] = 4, 2, 1, -1, 4, 2, 1, -2 }
    local function thumb(a)
        local h = r16(a)
        local top = floor(h / 2048)     -- highest 5 bits
        local r0, r3, r6, r8 = h % 8, floor(h / 8) % 8, floor(h / 64) % 8, floor(h / 256) % 8
        if top < 3 then
            local n = floor(h / 64) % 32
            if n == 0 and top > 0 then n = 32 end
            return { op = "mov", s = true, d = r0, m = r3, st = top, sa = n }
        elseif top == 3 then
            local o = { op = floor(h / 512) % 2 == 1 and "sub" or "add", s = true, d = r0, n = r3 }
            if floor(h / 1024) % 2 == 1 then o.k = r6 else o.m = r6 end
            return o
        elseif top < 8 then
            return { op = top == 4 and "mov" or top == 5 and "cmp" or top == 6 and "add" or "sub", s = true, d = r8, n = r8, k = h % 256 }
        elseif top == 8 then
            if floor(h / 1024) % 2 == 0 then
                local f = floor(h / 64) % 16
                if f == 2 or f == 3 or f == 4 or f == 7 then
                    return { op = "mov", s = true, d = r0, m = r0, st = f == 7 and 3 or f - 2, rs = r3 }
                elseif f == 9 then return { op = "rsb", s = true, d = r0, n = r3, k = 0 }
                elseif f == 13 then return { op = "mul", s = true, d = r0, m = r0, rs = r3 } end
                return { op = SMALL[f], s = true, d = r0, n = r0, m = r3 }
            end
            local d, s, g = r0 + floor(h / 128) % 2 * 8, r3 + floor(h / 64) % 2 * 8, floor(h / 256) % 4
            if g == 3 then return { op = "bx", m = s } end
            return { op = g == 0 and "add" or g == 1 and "cmp" or "mov", s = g == 1, d = d, n = d, m = s }
        elseif top == 9 then
            return { op = "ldr", size = 4, d = r8, at = a - a % 4 + 4 + h % 256 * 4 }
        elseif top < 12 then
            local f = floor(h / 512) % 8
            return { op = f < 3 and "str" or "ldr", size = SIZES[f], d = r0, n = r3, m = r6, up = true, pre = true }
        elseif top < 18 then
            local size = top < 14 and 4 or top < 16 and 1 or 2
            return { op = top % 2 == 1 and "ldr" or "str", size = size, d = r0, n = r3, k = floor(h / 64) % 32 * size, up = true, pre = true }
        elseif top < 20 then
            return { op = top == 19 and "ldr" or "str", size = 4, d = r8, n = 13, k = h % 256 * 4, up = true, pre = true }
        elseif top == 20 then return { op = "mov", d = r8, k = a - a % 4 + 4 + h % 256 * 4 }
        elseif top == 21 then return { op = "add", d = r8, n = 13, k = h % 256 * 4 }
        elseif top < 24 then
            local f = floor(h / 256) % 16
            if f == 0 then return { op = floor(h / 128) % 2 == 1 and "sub" or "add", d = 13, n = 13, k = h % 128 * 4 }
            elseif f == 4 or f == 5 then return { op = "stm", n = 13, list = h % 256 + (f == 5 and 16384 or 0), pre = true, wb = true }
            elseif f == 12 or f == 13 then return { op = "ldm", n = 13, list = h % 256 + (f == 13 and 32768 or 0), up = true, wb = true } end
            return { op = "nop" }
        elseif top < 26 then
            return { op = top == 25 and "ldm" or "stm", n = r8, list = h % 256, up = true, wb = true }
        elseif top < 28 then
            local c, o = floor(h / 256) % 16, h % 256
            if c == 15 then return { op = "swi", k = o } elseif c == 14 then return { op = "nop" } end
            return { op = "b", cc = c, to = a + 4 + (o >= 128 and o - 256 or o) * 2 }
        elseif top == 28 then
            local o = h % 2048
            return { op = "b", to = a + 4 + (o >= 1024 and o - 2048 or o) * 2 }
        elseif top == 30 then
            local o, l = h % 2048, r16(a + 2)
            o = (o >= 1024 and o - 2048 or o) * 4096
            if floor(l / 2048) == 31 then return { op = "bl", to = (a + 4 + o + l % 2048 * 2) % M, double = true } end
            return { op = "mov", d = 14, k = (a + 4 + o) % M }
        elseif top == 31 then return { op = "blh", k = h % 2048 * 2 } end
        return { op = "nop" }
    end

    local function arm(a)
        local w = r32(a)
        local cc, b = floor(w / 268435456), floor(w / 1048576) % 256     -- b: bits 20 to 27
        local lo = floor(w / 16) % 16   -- bits 4 to 7
        local n, d, rs, mm = floor(w / 65536) % 16, floor(w / 4096) % 16, floor(w / 256) % 16, w % 16
        local function bit(x) return floor(w / 2 ^ x) % 2 == 1 end
        local o
        local function shifted()
            o.m, o.st, o.sa = mm, floor(w / 32) % 4, floor(w / 128) % 32
            if o.sa == 0 and o.st > 0 then
                if o.st == 3 then o.rrx = true else o.sa = 32 end
            end
        end
        if floor(w / 16) % 16777216 == 0x12FFF1 then o = { op = "bx", m = mm }
        elseif b < 64 then
            if b < 32 and lo == 9 then
                if b < 4 then o = { op = "mul", s = bit(20), d = n, m = mm, rs = rs, add = bit(21) and d or nil }
                elseif b >= 8 and b < 16 then
                    o = { op = "long", s = bit(20), d = d, hi = n, m = mm, rs = rs, add = bit(21), signed = bit(22) }
                else o = { op = "swp", d = d, n = n, m = mm, byte = bit(22) } end
            elseif b < 32 and lo > 8 and lo % 2 == 1 then
                o = { op = bit(20) and "ldr" or "str", d = d, n = n, up = bit(23), pre = bit(24), wb = bit(21) or not bit(24) }
                o.size = (not bit(20) or lo == 11) and 2 or lo == 13 and -1 or -2
                if bit(22) then o.k = rs * 16 + mm else o.m = mm end
            elseif floor(b / 8) % 4 == 2 and b % 2 == 0 then
                if bit(21) then
                    o = { op = "msr", spsr = bit(22), control = bit(16), top = bit(19) }
                    if bit(25) then o.k = rrot(w % 256, rs * 2) else o.m = mm end
                else o = { op = "mrs", d = d, spsr = bit(22) } end
            else
                o = { op = ALU[floor(b / 2) % 16], s = bit(20), d = d, n = n }
                if bit(25) then
                    o.k = rrot(w % 256, rs * 2)
                    if rs > 0 then o.kc = o.k >= HI and 1 or 0 end
                elseif bit(4) then o.m, o.st, o.rs = mm, floor(w / 32) % 4, rs
                else shifted() end
            end
        elseif b < 128 then
            o = { op = bit(20) and "ldr" or "str", size = bit(22) and 1 or 4, d = d, n = n, up = bit(23), pre = bit(24), wb = bit(21) or not bit(24) }
            if bit(25) then shifted() else o.k = w % 4096 end
        elseif b < 160 then
            o = { op = bit(20) and "ldm" or "stm", n = n, list = w % 65536, up = bit(23), pre = bit(24), user = bit(22), wb = bit(21) }
        elseif b < 192 then
            local x = w % 16777216
            o = { op = bit(24) and "bl" or "b", to = (a + 8 + (x >= 8388608 and x - 16777216 or x) * 4) % M }
        elseif b >= 240 then o = { op = "swi", k = floor(w / 65536) % 256 }
        else o = { op = "nop" } end
        if cc < 14 then o.cc = cc elseif cc == 15 then o = { op = "nop" } end
        if (o.op == "ldr" or o.op == "str") and o.n == 15 and o.k and o.pre then o.at = a + 8 + (o.up and o.k or -o.k) end
        return o
    end

    ---------------------------------------------------------------- which flags matter (1: N and Z, 2: C, 4: V)
    local CCUSE = { [0] = 1, 1, 2, 2, 1, 1, 4, 4, 3, 3, 5, 5, 5, 5 }
    local ARITH = { sub = true, rsb = true, add = true, adc = true, sbc = true, rsc = true, cmp = true, cmn = true }
    local LOGIC = { ["and"] = true, eor = true, tst = true, teq = true, orr = true, mov = true, bic = true, mvn = true }
    local TEST = { tst = true, teq = true, cmp = true, cmn = true }
    local function decode(a, t)
        local o = t and thumb(a) or arm(a)
        o.a = a
        o.next = a + (t and not o.double and 2 or 4)
        local op = o.op
        local use, def = o.cc and CCUSE[o.cc] or 0, 0
        if op == "adc" or op == "sbc" or op == "rsc" or o.rrx then use = bor(use, 2) end
        if op == "mrs" or op == "msr" then use = 7 end
        if o.s then
            if ARITH[op] then def = 7
            elseif LOGIC[op] then
                def = 1
                if o.rs then def, use = 3, bor(use, 2)
                elseif o.kc or o.rrx or (o.sa and o.sa > 0) then def = 3 end
            else def = 1 end
        end
        o.use, o.def = use, o.cc and 0 or def
        local result = ARITH[op] or LOGIC[op]
        o.stop = op == "bl" or op == "bx" or op == "swi" or op == "blh" or op == "msr"
            or (op == "ldr" or result and not TEST[op]) and o.d == 15
            or op == "ldm" and o.list >= 32768 or (op == "ldm" or op == "stm") and o.user
        return o
    end
    local function liveAt(a, t)         -- flags that code outside of the piece still needs
        local need, dead = 0, 0
        for _ = 1, 12 do
            local o = decode(a, t)
            need = bor(need, band(o.use, 7 - dead))
            dead = bor(dead, o.def)
            if dead == 7 then return need end
            if o.op == "b" then
                if o.cc then break end
                a = o.to
            elseif o.op == "swi" or o.op == "msr" then break
            elseif o.stop then
                if o.cc or env.strict then break end
                return need             -- functions don't hand flags to each other
            else a = o.next end
        end
        return bor(need, 7 - dead)
    end

    ---------------------------------------------------------------- translating
    local HEAD = "local R,IW,R4,R2,R1,S2,S1,W4,W2,W1,band,bor,bxor,arshift,rrot,mul,long,vSub,vAdd,shift,shiftC,swi,special=... return function() local c,pc,t,u,fa,fb,ft,sw=R[17] "
    local num = tostring               -- whole numbers are written without a point, up to 2 ^ 53
    local special
    local LIMIT = env.pieceSize or 160  -- instructions in one piece
    m.pieces, m.translated = 0, 0

    local READ = { [4] = "R4(", [2] = "R2(", [1] = "R1(", [-1] = "S1(", [-2] = "S2(" }
    local WRITE = { [4] = "W4(", [2] = "W2(", [1] = "W1(" }
    local CUT = { [4] = "", [2] = "%65536", [1] = "%256" }
    local function plain(e) return e:match("^r%d+$") or e:match("^%d+$") end

    local function build(pc)
        local t = pc % 2 == 1
        local T1 = t and 1 or 0
        local entry = pc - T1
        local list, at, label, work, count = {}, {}, {}, { entry }, 0
        -- follow all branches from here
        local head = 1
        while head <= #work and count < LIMIT do
            local a = work[head]
            head = head + 1
            while not at[a] and count < LIMIT do
                local o = decode(a, t)
                count = count + 1
                at[a], list[count] = o, o
                if o.op == "b" then
                    work[#work + 1] = o.to
                    if not o.cc then break end
                elseif o.stop and not o.cc then break end
                a = o.next
            end
        end
        table.sort(list, function(x, y) return x.a < y.a end)
        label[entry] = true
        for i, o in ipairs(list) do
            o.i = i
            if o.op == "b" and at[o.to] then label[o.to] = true end
            local following = list[i + 1]
            o.falls = not ((o.op == "b" or o.stop) and not o.cc)
            if o.falls and at[o.next] and (not following or following.a ~= o.next) then label[o.next] = true end
        end
        -- which flags are needed after each instruction
        local outside = {}
        local function liveIn(a)
            local o = at[a]
            if o then return o.live or 0 end
            if not outside[a] then outside[a] = liveAt(a, t) end
            return outside[a]
        end
        repeat
            local again = false
            for i = #list, 1, -1 do
                local o = list[i]
                local out = 0
                if o.op == "b" then out = liveIn(o.to)
                elseif o.op == "swi" or o.op == "msr" or o.stop and env.strict then out = 7 end
                if o.falls then out = bor(out, liveIn(o.next)) end
                local live = bor(o.use, band(out, 7 - o.def))
                if live ~= o.live or out ~= o.out then o.live, o.out, again = live, out, true end
            end
        until not again

        local L, used, written = {}, {}, {}
        local loadFlags, needSpecial = false, false
        local cycles = 0
        -- cycles to fetch an instruction, and what a jump and a look at memory cost on top
        local pace, jump, pause = 1, 2, 0
        if entry >= 0x08000000 then
            local w = IO[0x204]
            local seq, other = w % 32 >= 16 and 2 or 3, ({ [0] = 5, 4, 3, 9 })[floor(w / 4) % 4]
            pace = t and seq or seq * 2
            jump, pause = other + seq, w >= 16384 and 0 or other - seq
        elseif entry < 0x03000000 then pace, jump = t and 3 or 6, t and 6 or 12 end
        local here
        local function put(s) L[#L + 1] = s end
        local function reg(n)
            if n == 15 then return num(here.a + (t and 4 or here.rs and 12 or 8)) end
            used[n] = true
            return "r" .. n
        end
        local function set(n)
            used[n], written[n] = true, true
            return "r" .. n
        end
        local function spend()
            if cycles > 0 then put("c=c-" .. cycles) cycles = 0 end
        end
        local function go(e) put("pc=" .. e .. " goto X") end

        -- Flags are kept as a note how to find them out: { "val", a } or { "sub" or "add", a, b }.
        -- Without a note they are in nz, cf and vf.
        local fz, fc, fv
        local function materialize(mask)
            if mask % 2 == 1 then
                if fz then
                    put(fz[1] == "val" and "nz=" .. fz[2] or "nz=(" .. fz[2] .. (fz[1] == "sub" and "-" or "+") .. fz[3] .. ")%4294967296")
                    loadFlags = true
                end
                fz = nil
            end
            if mask % 4 >= 2 then
                if fc then
                    put("cf=" .. fc[2] .. (fc[1] == "sub" and ">=" .. fc[3] or "+" .. fc[3] .. ">=4294967296") .. " and 1 or 0")
                    loadFlags = true
                end
                fc = nil
            end
            if mask >= 4 then
                if fv then
                    put("vf=" .. (fv[1] == "sub" and "vSub(" or "vAdd(") .. fv[2] .. "," .. fv[3] .. ")")
                    loadFlags = true
                end
                fv = nil
            end
        end
        local function forget() fz, fc, fv = nil, nil, nil end
        local function clobber(r, live) -- a variable is about to change
            local function on(f) return f and (f[2] == r or f[3] == r) end
            local z, c, v = on(fz), on(fc), on(fv)
            if z or c or v then materialize(band((z and 1 or 0) + (c and 2 or 0) + (v and 4 or 0), live)) end
            if z then fz = nil end
            if c then fc = nil end
            if v then fv = nil end
        end
        local function signed(e)
            local n = tonumber(e)
            return n and num((n + HI) % M) or "(" .. e .. "+2147483648)%4294967296"
        end
        local function cond(cc)
            if not (fz and fc and fv) then loadFlags = true end
            local function sum(f) return "(" .. f[2] .. (f[1] == "sub" and "-" or "+") .. f[3] .. ")%4294967296" end
            local function zero()
                if not fz then return "nz==0" elseif fz[1] == "val" then return fz[2] .. "==0"
                elseif fz[1] == "sub" then return fz[2] .. "==" .. fz[3] end
                return sum(fz) .. "==0"
            end
            local function minus() return (not fz and "nz" or fz[1] == "val" and fz[2] or sum(fz)) .. ">=2147483648" end
            local function carry()
                if not fc then return "cf==1" elseif fc[1] == "sub" then return fc[2] .. ">=" .. fc[3] end
                return fc[2] .. "+" .. fc[3] .. ">=4294967296"
            end
            local function over() return (not fv and "vf" or (fv[1] == "sub" and "vSub(" or "vAdd(") .. fv[2] .. "," .. fv[3] .. ")") .. "==1" end
            local k, e = cc - cc % 2
            if k == 0 then e = zero() elseif k == 2 then e = carry() elseif k == 4 then e = minus() elseif k == 6 then e = over()
            elseif k == 8 then
                if fc and fz and fc.tag == fz.tag and fc[1] == "sub" then e = fc[2] .. ">" .. fc[3]
                else e = carry() .. " and not(" .. zero() .. ")" end
            elseif fv and fz and fv[1] == "sub" and fv.tag == fz.tag then
                if fv[3] == "0" then e = fv[2] .. "<2147483648" .. (k == 12 and " and " .. fv[2] .. ">0" or "")
                else e = signed(fv[2]) .. (k == 10 and ">=" or ">") .. signed(fv[3]) end
            else
                e = "(" .. minus() .. ")==(" .. over() .. ")"
                if k == 12 then e = e .. " and not(" .. zero() .. ")" end
            end
            return cc % 2 == 1 and "not(" .. e .. ")" or e
        end

        -- second operand: an expression, and one for its carry
        local function operand(o)
            if o.k then return num(o.k), o.kc and tostring(o.kc) end
            local r = reg(o.m)
            if o.rs then
                local n = reg(o.rs)
                return "shift(" .. o.st .. "," .. r .. "," .. n .. ")", "shiftC(" .. o.st .. "," .. r .. "," .. n .. ",cf)"
            elseif o.rrx then
                loadFlags = true
                return "cf*2147483648+(" .. r .. "-" .. r .. "%2)/2", r .. "%2"
            end
            local n, k = o.sa or 0, o.st
            if n == 0 then return r end
            local p = num(2 ^ n)
            local low = r .. "%" .. p .. ">=" .. num(2 ^ (n - 1)) .. " and 1 or 0"
            if k == 0 then
                return r .. "*" .. p .. "%4294967296", r .. "%" .. num(2 ^ (33 - n)) .. ">=" .. num(2 ^ (32 - n)) .. " and 1 or 0"
            elseif k == 1 then
                if n == 32 then return "0", low end
                return "(" .. r .. "-" .. r .. "%" .. p .. ")/" .. p, low
            elseif k == 2 then
                return "arshift(" .. r .. "," .. (n < 31 and n or 31) .. ")", low
            end
            return "rrot(" .. r .. "," .. n .. ")", low
        end

        -- returns the new program counter when the result goes there
        local function alu(o)
            local op, live = o.op, o.out
            local d = not TEST[op] and o.d or nil
            local s = o.s and d ~= 15
            if not s then live = 0 end
            local arith, wantC = ARITH[op], live % 4 >= 2
            local withCarry = op == "adc" or op == "sbc" or op == "rsc"
            if o.rrx or withCarry or (o.rs and s and wantC) then materialize(2) loadFlags = true end
            local b, carry = operand(o)
            local a = op ~= "mov" and op ~= "mvn" and reg(o.n) or nil
            if d and d ~= 15 then clobber("r" .. d, o.live) end
            if arith then
                if op == "rsb" or op == "rsc" then a, b, op = b, a, op == "rsb" and "sub" or "sbc" end
                local sub = op == "sub" or op == "cmp" or op == "sbc"
                if withCarry or s and (live >= 2 or not d and live > 0) then
                    local function hold(name, e)
                        if plain(e) and e ~= "r" .. (d or "") then return e end
                        clobber(name, s and 0 or o.live)
                        put(name .. "=" .. e)
                        return name
                    end
                    a, b = hold("fa", a), hold("fb", b)
                end
                if withCarry then
                    put("t=" .. a .. (sub and "-" or "+") .. b .. (sub and "-1+cf" or "+cf"))
                    if live >= 4 then put("vf=" .. (sub and "vSub(" or "vAdd(") .. a .. "," .. b .. ",cf)") end
                    if wantC then put(sub and "cf=t>=0 and 1 or 0" or "cf=t>=4294967296 and 1 or 0") end
                    if d == 15 then return "t%4294967296" end
                    put(set(d) .. "=t%4294967296")
                    if s then
                        forget()
                        fz = { "val", "r" .. d }
                    end
                    return
                end
                local e = "(" .. a .. (sub and "-" or "+") .. b .. ")%4294967296"
                if b == "0" then e = a
                elseif d == 13 and o.k and o.n == 13 then e = "r13" .. (sub and "-" or "+") .. b end    -- never wraps around
                if d == 15 then return e end
                if d then put(set(d) .. "=" .. e) end
                if s then
                    local tag, k = {}, sub and "sub" or "add"
                    fz = d and { "val", "r" .. d, tag = tag } or { k, a, b, tag = tag }
                    if live >= 2 or not d then fc, fv = { k, a, b, tag = tag }, { k, a, b, tag = tag } else fc, fv = nil, nil end
                end
                return
            end
            -- logical operations
            if carry and wantC then
                if o.rrx then put("u=" .. b) b = "u" end
                fc = nil
                put("cf=" .. carry)
                loadFlags = true
            end
            local e
            if op == "mov" then e = b
            elseif op == "mvn" then e = o.k and num(M - 1 - o.k) or "4294967295-" .. (plain(b) or "(" .. b .. ")")
            elseif op == "and" or op == "tst" then
                local k = o.k and o.k + 1
                if k and k > 1 and k < M and band(k, o.k) == 0 then e = a .. "%" .. num(k) else e = "band(" .. a .. "," .. b .. ")" end
            elseif op == "eor" or op == "teq" then e = "bxor(" .. a .. "," .. b .. ")"
            elseif op == "orr" then e = "bor(" .. a .. "," .. b .. ")"
            elseif o.k then e = "band(" .. a .. "," .. num(M - 1 - o.k) .. ")"
            else e = a .. "-band(" .. a .. "," .. b .. ")" end
            if d == 15 then return e end
            if d then
                if e ~= "r" .. d then put(set(d) .. "=" .. e) end
                if s then fz = { "val", "r" .. d } end
            elseif live % 2 == 1 then
                put("ft=" .. e)
                fz = { "val", "ft" }
            end
        end

        local function memory(o)
            local load = o.op == "ldr"
            cycles = cycles + (load and 3 or 1) + pause
            if o.at then                -- a fixed address
                if not load then put(WRITE[o.size] .. num(o.at) .. "," .. reg(o.d) .. CUT[o.size] .. ")") return end
                if o.d ~= 15 then clobber("r" .. o.d, o.live) end
                local v
                if o.size == 4 and o.at % 4 == 0 and o.at >= 0x08000000 and o.at < 0x0D000000 and not (gpio and o.at < 0x08000100) then
                    v = num(r32(o.at))
                else v = READ[o.size] .. num(o.at) .. ")" end
                if o.d == 15 then return v end
                put(set(o.d) .. "=" .. v)
                return
            end
            local base, off = reg(o.n)
            if o.k then off = o.k > 0 and (o.up and "+" or "-") .. num(o.k) or ""
            else
                if o.rrx then materialize(2) end
                local e = operand(o)
                off = (o.up and "+" or "-") .. (plain(e) or "(" .. e .. ")")
            end
            local moved = off == "" and base or "(" .. base .. off .. ")%4294967296"
            local address = not o.pre and base or o.m and moved or base .. off
            local value = not load and (o.d == 15 and num(o.a + 12) or reg(o.d))
            if o.wb and o.n ~= 15 then
                clobber("r" .. o.n, o.live)
                put("t=" .. address .. (load and "" or " u=" .. value))
                address, value = "t", "u"
                if not (load and o.d == o.n) then put(set(o.n) .. "=" .. (o.pre and "t%4294967296" or moved)) end
            end
            local direct = o.n == 13 and o.k and o.size == 4 and address ~= "t"     -- the stack is in fast memory
            local index = direct and "(r13-" .. num(IWB - (o.up and o.k or -o.k)) .. ")/4"
            if load then
                local e = READ[o.size] .. address .. ")"
                if direct then e = "IW[" .. index .. "] or " .. e end
                if o.d == 15 then return e end
                clobber("r" .. o.d, o.live)
                put(set(o.d) .. "=" .. e)
            elseif direct then
                put("t=" .. index .. " if IW[t] then IW[t]=" .. value .. " else W4(" .. address .. "," .. value .. ") end")
            else
                put(WRITE[o.size] .. address .. "," .. value .. CUT[o.size] .. ")")
            end
        end

        local function many(o)          -- ldm and stm
            local regs = {}
            for i = 0, 15 do if floor(o.list / 2 ^ i) % 2 == 1 then regs[#regs + 1] = i end end
            local n, load, base = #regs, o.op == "ldm", reg(o.n)
            cycles = cycles + n + (load and 2 or 1) + pause
            if o.wb then clobber("r" .. o.n, o.live) end
            if n == 0 then
                put(set(o.n) .. "=" .. base .. (o.up and "+64" or "-64"))
                return
            end
            local start = o.up and (o.pre and 4 or 0) or (o.pre and -4 * n or 4 - 4 * n)
            local after = "(" .. base .. (o.up and "+" or "-") .. 4 * n .. ")%4294967296"
            if o.n == 13 then after = "r13" .. (o.up and "+" or "-") .. 4 * n end
            local stack = o.n == 13
            local function plus(i, size) return i > 1 and "+" .. (i - 1) * size or "" end
            put("u=" .. base .. (start > 0 and "+" .. start or start < 0 and "-" .. -start or ""))
            if stack then put("t=(u-" .. num(IWB) .. ")/4") end
            if load then
                local target = {}
                for _, r in ipairs(regs) do if r ~= 15 then clobber("r" .. r, o.live) end end
                if o.wb then put(set(o.n) .. "=" .. after) end
                for i, r in ipairs(regs) do target[i] = r == 15 and "pc" or set(r) end
                if stack then
                    put("if IW[t] and IW[t+" .. n - 1 .. "] then")
                    for i, r in ipairs(target) do put(r .. "=IW[t" .. plus(i, 1) .. "]") end
                    put("else")
                end
                for i, r in ipairs(target) do put(r .. "=R4(u" .. plus(i, 4) .. ")") end
                if stack then put("end") end
                return o.list >= 32768 and "pc" or nil
            end
            local value = {}
            for i, r in ipairs(regs) do
                value[i] = r == 15 and num(o.a + 12) or r == o.n and o.wb and i > 1 and after or reg(r)
            end
            if stack then
                put("if IW[t] and IW[t+" .. n - 1 .. "] then")
                for i, v in ipairs(value) do put("IW[t" .. plus(i, 1) .. "]=" .. v) end
                put("else")
            end
            for i, v in ipairs(value) do put("W4(u" .. plus(i, 4) .. "," .. v .. ")") end
            if stack then put("end") end
            if o.wb then put(set(o.n) .. "=" .. after) end
        end

        -- a loop that only looks at memory and changes nothing is waiting for an interrupt
        local function waiting(o)
            local first = at[o.to]
            if o.i - first.i > 12 then return false end
            local wrote, early = {}, {}
            for i = first.i, o.i do
                local x = list[i]
                local op = x.op
                if i > first.i and x.a ~= list[i - 1].next then return false end
                if x.stop or op == "str" or op == "stm" or op == "swp" or op == "mrs" or op == "long" or op == "ldm" or x.wb then return false end
                if op == "adc" or op == "sbc" or op == "rsc" then return false end
                local function look(r) if r and r ~= 15 and not wrote[r] then early[r] = true end end
                if op ~= "b" and op ~= "nop" then
                    if op ~= "mov" and op ~= "mvn" then look(x.n) end
                    look(x.m) look(x.rs) look(x.add)
                    if not TEST[op] then
                        if x.cc then early[x.d] = true end
                        wrote[x.d] = true
                    end
                end
            end
            for r in pairs(wrote) do if early[r] then return false end end
            return true
        end

        for i, o in ipairs(list) do
            here = o
            if label[o.a] then
                materialize(o.live)
                forget()
                spend()
                put("::L" .. o.a .. "::")
            end
            cycles = cycles + pace
            local op = o.op
            if op == "b" then
                if not o.cc then cycles = cycles + jump end
                spend()
                local test = o.cc and cond(o.cc)
                materialize(o.out)
                if test then put("if " .. test .. " then c=c-" .. jump) end
                if at[o.to] then
                    if o.to <= o.a then
                        if waiting(o) then put("c=0") end
                        put("if c<=0 then pc=" .. num(o.to + T1) .. " goto X end")
                    end
                    put("goto L" .. o.to)
                else go(num(o.to + T1)) end
                if test then put("end") else forget() end
            else
                if o.stop then
                    if op ~= "swi" and op ~= "msr" then cycles = cycles + jump end
                    spend()
                end
                if o.cc then
                    local test = cond(o.cc)
                    materialize(o.live)
                    forget()
                    put("if " .. test .. " then")
                end
                if o.stop then materialize(o.out) end
                local target            -- expression for a new program counter
                if ARITH[op] or LOGIC[op] then target = alu(o)
                elseif op == "ldr" or op == "str" then target = memory(o)
                elseif (op == "ldm" or op == "stm") and not o.user then target = many(o)
                elseif op == "mul" then
                    cycles = cycles + 2
                    local a, b, plus = reg(o.m), reg(o.rs), o.add and reg(o.add)
                    clobber("r" .. o.d, o.live)
                    put("t=" .. a .. "*" .. b .. " if t>=9007199254740992 then t=mul(" .. a .. "," .. b .. ") end")
                    put(set(o.d) .. "=" .. (plus and "(t+" .. plus .. ")" or "t") .. "%4294967296")
                    if o.s then fz = { "val", "r" .. o.d } end
                elseif op == "long" then
                    cycles = cycles + 3
                    local call = "long(" .. reg(o.m) .. "," .. reg(o.rs) .. "," .. tostring(o.signed)
                    if o.add then call = call .. "," .. reg(o.d) .. "," .. reg(o.hi) end
                    clobber("r" .. o.d, o.live)
                    clobber("r" .. o.hi, o.live)
                    put(set(o.d) .. "," .. set(o.hi) .. "=" .. call .. ")")
                    if o.s then
                        put("ft=r" .. o.hi .. " if ft==0 and r" .. o.d .. ">0 then ft=1 end")
                        fz = { "val", "ft" }
                    end
                elseif op == "swp" then
                    local a, v = reg(o.n), reg(o.m)
                    clobber("r" .. o.d, o.live)
                    put("t=" .. a .. " u=" .. v .. " " .. set(o.d) .. "=" .. (o.byte and "R1(t) W1(t,u%256)" or "R4(t) W4(t,u)"))
                elseif op == "mrs" then
                    materialize(7)
                    loadFlags = true
                    put(set(o.d) .. "=special(1," .. tostring(o.spsr) .. ",nz,cf,vf)")
                elseif op == "bl" then
                    put(set(14) .. "=" .. num(o.next + T1))
                    go(num(o.to + T1))
                elseif op == "blh" then
                    put("t=" .. reg(14) .. "+" .. o.k .. " " .. set(14) .. "=" .. num(o.next + 1))
                    go("t-t%2+1")
                elseif op == "bx" then go(reg(o.m))
                elseif op == "swi" or op == "msr" or o.user then
                    materialize(7)
                    needSpecial = true
                    if op == "swi" then put("sw=0 t=" .. o.k)
                    elseif op == "msr" then
                        put("sw=" .. (o.spsr and 3 or 2) .. " t=" .. (o.k and num(o.k) or reg(o.m)) .. " u=" .. (o.control and 1 or 0) + (o.top and 2 or 0))
                    else
                        for r = 0, 14 do set(r) end
                        put("sw=4 t=" .. num(o.a))
                    end
                    go(num(o.next + T1))
                end
                if target then
                    if o.s and o.d == 15 then       -- back from an exception
                        needSpecial = true
                        put("sw=5 t=0")
                        go(target)
                    else go(t and "(" .. target .. ")" or target)
                        L[#L] = "t=" .. target .. " pc=t-t%" .. (t and "2+1" or "4") .. " goto X"
                    end
                end
                if o.cc then
                    if o.s and not o.stop then materialize(o.out) end
                    forget()
                    put("end")
                end
                if o.stop then forget() end
            end
            -- when the next instruction isn't right behind this one
            local following = list[i + 1]
            if o.falls and not (following and following.a == o.next) then
                spend()
                materialize(o.out)
                forget()
                if at[o.next] then
                    put("goto L" .. o.next)
                else go(num(o.next + T1)) end
            end
        end
        -- put it together: load registers, the code, store registers
        local names, from = {}, {}
        for r = 0, 14 do if used[r] then names[#names + 1] = "r" .. r from[#from + 1] = "R[" .. r + 1 .. "]" end end
        local src = { HEAD }
        if #names > 0 then src[2] = "local " .. concat(names, ",") .. "=" .. concat(from, ",") .. " " end
        src[#src + 1] = loadFlags and "local nz,cf,vf=R[18],R[19],R[20] " or "local nz,cf,vf "
        if list[1].a ~= entry then src[#src + 1] = "goto L" .. entry .. " " end
        src[#src + 1] = concat(L, "\n")
        src[#src + 1] = "\n::X:: R[17]=c "
        for r = 0, 14 do if written[r] then src[#src + 1] = "R[" .. r + 1 .. "]=r" .. r .. " " end end
        if loadFlags then src[#src + 1] = "R[18],R[19],R[20]=nz,cf,vf " end
        if needSpecial then src[#src + 1] = "if sw then if sw==0 then return swi(t,pc) end return special(sw,t,u,pc) end " end
        src[#src + 1] = "return pc end"
        src = concat(src)
        local chunk, err = load(src, "=gba", "t", {})
        if not chunk then error(err .. "\n" .. src) end
        m.pieces, m.translated = m.pieces + 1, m.translated + count
        if env.trace then env.trace(pc, src) end
        return chunk(R, IW, r32, r16, r8, rs16, rs8, w32, w16, w8, band, bor, bxor, arshift, rrot, mul, long, vSub, vAdd,
            shift, shiftC, swi, special), list
    end

    -- 1: mrs, 2 and 3: msr, 5: return from an exception, 4: ldm and stm for another mode's registers
    function special(what, a, b, c, d)
        if what == 1 then
            if a then return spsr[mode] or 0 end
            return flags(b, c, d) + (irqOff and 128 or 0) + mode
        elseif what == 2 then
            if b >= 2 then setFlags(a) end
            if b % 2 == 1 then
                irqOff = floor(a / 128) % 2 == 1
                enter(a % 32)
                look()
            end
            return c
        elseif what == 3 then
            local old = spsr[mode] or 0
            local high, low = old - old % 16777216, old % 256
            if b >= 2 then high = a - a % 16777216 end
            if b % 2 == 1 then low = a % 256 end
            spsr[mode] = high + low
            return c
        elseif what == 5 then
            local s = spsr[mode] or 0x1F
            setStatus(s)
            look()
            return floor(s / 32) % 2 == 1 and c - c % 2 + 1 or c - c % 4
        end
        local o = arm(a)                -- a is the address of the instruction, c the one after it
        local load, n, address = o.op == "ldm", 0, R[o.n + 1]
        for i = 0, 15 do n = n + floor(o.list / 2 ^ i) % 2 end
        local after = o.up and address + n * 4 or address - n * 4
        address = o.up and (o.pre and address + 4 or address) or (o.pre and address - 4 * n or address - 4 * n + 4)
        local back = load and o.list >= 32768
        local user = mode ~= 0x1F and not back and banks[0x1F]
        for i = 0, 15 do
            if floor(o.list / 2 ^ i) % 2 == 1 then
                local other = user and i >= 13 and i < 15
                if load then
                    local v = r32(address)
                    if i == 15 then c = v elseif other then user[i - 12] = v else R[i + 1] = v end
                else w32(address, i == 15 and a + 12 or other and user[i - 12] or R[i + 1]) end
                address = address + 4
            end
        end
        if o.wb then R[o.n + 1] = after % M end
        if back then return special(5, 0, 0, c) end
        return c
    end

    local kept = {}                     -- pieces of code in memory: games copy the same code there again and again
    local function translate(pc)
        local raw = pc
        pc = pc % M
        if pc % 2 == 0 then pc = pc - pc % 4 end
        if pc ~= raw and code[pc] then return code[pc] end
        if pc < 0x02000000 then error(string.format("the game jumped to %08X", pc)) end
        local base = pc - pc % 2
        if base >= 0x04000000 then
            local run = build(pc)
            code[pc] = run
            return run
        end
        local inner = base >= 0x03000000
        local B, T, C = inner and 0x03000000 or 0x02000000, inner and IW or EW, inner and CI or CE
        base = B + (base - B) % (inner and 32768 or 262144)
        pc = base + pc % 2
        if code[pc] then return code[pc] end
        local found
        kept[pc] = kept[pc] or {}
        for _, k in ipairs(kept[pc]) do
            local same = true
            for i, v in pairs(k.words) do if T[i] ~= v then same = false break end end
            if same then found = k break end
        end
        if not found then
            local run, list = build(pc)
            local words = {}
            for _, o in ipairs(list) do
                for a = o.a, o.next - 1, 2 do
                    local i = floor((a - B) / 4) + 1
                    words[i] = T[i]
                end
            end
            found = { words = words, run = run }
            if #kept[pc] >= 8 then table.remove(kept[pc], 1) end
            table.insert(kept[pc], found)
        end
        for i in pairs(found.words) do
            local l = C[i]
            if not l then l = {} C[i] = l end
            local known = false
            for _, p in ipairs(l) do if p == pc then known = true break end end
            if not known then l[#l + 1] = pc end
        end
        code[pc] = found.run
        return found.run
    end

    ---------------------------------------------------------------- running
    local pc
    local function interrupt()          -- what the BIOS does before the game's own handler
        local back = pc - pc % 2
        spsr[0x12] = flags(R[18], R[19], R[20]) + (pc % 2 == 1 and 32 or 0) + mode
        enter(0x12)
        irqOff = true
        local sp = R[14] - 24
        w32(sp, R[1]) w32(sp + 4, R[2]) w32(sp + 8, R[3]) w32(sp + 12, R[4]) w32(sp + 16, R[13]) w32(sp + 20, back + 4)
        R[14], R[15], R[1] = sp, IRQ_BACK, 0x04000000
        pc = r32(0x03007FFC)
        R[17] = R[17] - 30
    end

    function m.run()                    -- until the cycles in R[17] are used up
        while true do
            if band(IE, IF) ~= 0 then
                halted = false
                if IME == 1 and not irqOff then interrupt() end
            end
            if halted then R[17] = 0 return end
            local code = code
            while R[17] > 0 do
                pc = (code[pc] or translate(pc))()
            end
            if not stash then return end
            R[17], stash = stash, nil
        end
    end
    function reset()
        for _, b in pairs(banks) do b[1], b[2] = 0x03007F00, 0 end
        banks[0x12][1], banks[0x13][1] = 0x03007FA0, 0x03007FE0
        mode, irqOff = 0x1F, false
        for i = 1, 15 do R[i] = 0 end
        for i = 0x7E00, 0x7FFC, 4 do IW[i / 4 + 1] = 0 end
        R[14] = 0x03007F00
        pc = 0x08000000
        return pc
    end
    reset()
    m.loadSave("")

    function m.connect(read, write) ioRead, ioWrite = read, write end   -- part 2 has the registers of the other chips
    function m.irqRegisters() return IE, IF, IME end
    function m.setIrq(which, v)
        if which == 1 then IE = v elseif which == 2 then IF = band(IF, 65535 - v) else IME = v % 2 end
    end
    function m.retime()                 -- the speed of the cartridge has changed
        for pc in pairs(code) do if pc >= 0x08000000 then code[pc] = nil end end
    end
    function m.halt() halted = true end
    m.copy32, m.copy16, m.eeDone = copy32, copy16, eeDone
    function m.eeWidth(n)
        if n == 9 or n == 73 then ee.wide = false elseif n == 17 or n == 81 then ee.wide = true end
    end
    function m.where() return pc end
    return m
end
