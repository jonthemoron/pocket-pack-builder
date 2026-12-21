-- two consoles on one link cable, with tests/link_send.gb and tests/link_answer.gb (tools/make_link_test.py)
dofile("pack/assets/pocketboy/holdmyitems/core.lua")
local function cart(file)
    local data = readfile(file)
    local banks = {}
    return { banks = #data / 16384, mapper = 0, ramSize = 0, sram = {}, bank = function(n)
        if not banks[n] then
            local t = {}
            for i = 1, 16384 do t[i] = data:byte(n * 16384 + i) end
            banks[n] = t
        end
        return banks[n]
    end }
end
local n = 0
local function eq(a, b, what) n = n + 1 if a ~= b then error(what .. ": got " .. tostring(a) .. ", expected " .. tostring(b), 2) end end
local function run(A, B, frames, slice)
    for _ = 1, frames do
        local a, b = false, false
        while not (a and b) do
            if not a then a = A.frame(false, slice) end
            if not b then b = B.frame(false, slice) end
        end
    end
end
local function pair()
    local A, B = shared.pocketboy_core(cart("tests/link_send.gb")), shared.pocketboy_core(cart("tests/link_answer.gb"))
    A.link, B.link = B.linkIn, A.linkIn
    return A, B
end

local A, B = pair()
run(A, B, 300, 228)
for i = 0, 63 do
    eq(B.read(0xC000 + i), i, "answering console got byte " .. i)
    eq(A.read(0xC000 + i), i == 0 and 0x55 or (255 - (i - 1)), "sending console got answer " .. i)
end

A = shared.pocketboy_core(cart("tests/link_send.gb"))
for _ = 1, 300 do A.frame(false) end
eq(A.read(0xC000), 255, "no cable: ones come back") eq(A.read(0xC03F), 255, "no cable, last byte")

A, B = shared.pocketboy_core(cart("tests/link_send.gb")), shared.pocketboy_core(cart("tests/link_send.gb"))
A.link, B.link = B.linkIn, A.linkIn
run(A, B, 300, 228)
eq(A.read(0xC000), 255, "both send the clock") eq(B.read(0xC03F), 255, "both send the clock, last byte")
print("link: " .. n .. " checks passed")
