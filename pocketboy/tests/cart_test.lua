-- bank switching and cartridge memory for each supported chip; bank n is filled with the number n
dofile("pack/assets/pocketboy/holdmyitems/core.lua")
local function cart(mapper, banks, ram)
    return { banks = banks, mapper = mapper, ramSize = ram, sram = {}, bank = function(n)
        local t = {}
        for i = 1, 16384 do t[i] = n % 256 end
        return t
    end }
end
local n = 0
local function eq(a, b, what) n = n + 1 if a ~= b then error(what .. ": got " .. tostring(a) .. ", expected " .. tostring(b), 2) end end
local function ramTest(M, banks, select, name)
    M.write(0xA000, 1) eq(M.read(0xA000), 255, name .. " memory starts closed")
    M.write(0x0000, 0x0A)
    for b = 0, banks - 1 do select(b) M.write(0xA000, b + 10) M.write(0xBFFF, b + 50) end
    for b = 0, banks - 1 do select(b) eq(M.read(0xA000), b + 10, name) eq(M.read(0xBFFF), b + 50, name) end
    M.write(0x0000, 0) eq(M.read(0xA000), 255, name .. " memory closes")
end
local M = shared.pocketboy_core(cart(0, 2, 0)) eq(M.read(0x7FFF), 1, "plain")
M = shared.pocketboy_core(cart(1, 128, 0x8000))
for b = 1, 127 do
    M.write(0x2000, b % 32) M.write(0x4000, math.floor(b / 32))
    eq(M.read(0x4000), b % 32 == 0 and b + 1 or b, "MBC1 bank " .. b)
end
eq(M.read(0), 0, "MBC1 bank 0")
M.write(0x6000, 1) ramTest(M, 4, function(b) M.write(0x4000, b) end, "MBC1")
M = shared.pocketboy_core(cart(2, 16, 0))
for b = 0, 15 do M.write(0x2100, b) eq(M.read(0x7FFF), b == 0 and 1 or b, "MBC2 bank " .. b) end
M.write(0x0000, 0x0A) M.write(0xA005, 0x37) eq(M.read(0xA205), 0xF7, "MBC2 memory")
M = shared.pocketboy_core(cart(3, 128, 0x8000))
for b = 0, 127 do M.write(0x2000, b) eq(M.read(0x4000), b == 0 and 1 or b, "MBC3 bank " .. b) end
ramTest(M, 4, function(b) M.write(0x4000, b) end, "MBC3")
M = shared.pocketboy_core(cart(5, 512, 0x20000))
for _, b in ipairs({ 0, 1, 31, 32, 255, 256, 511 }) do
    M.write(0x2000, b % 256) M.write(0x3000, math.floor(b / 256)) eq(M.read(0x4000), b % 256, "MBC5 bank " .. b)
end
eq(M.read(0x4001), 255, "MBC5 511")
ramTest(M, 16, function(b) M.write(0x4000, b) end, "MBC5")
print("cartridge: " .. n .. " checks passed")
