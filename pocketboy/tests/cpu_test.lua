-- every opcode against the cases from cpu_vectors.py
dofile("tests/core_test_build.lua")
local function bank() local t = {} for i = 1, 16384 do t[i] = 0 end return t end
local M = shared.pocketboy_core({ bank = bank, banks = 2, mapper = 0, ramSize = 0, sram = {} })
local names = { "A", "F", "B", "C", "D", "E", "H", "L", "SP", "PC" }
local total, failed, seen = 0, 0, {}
for part = 1, parts do
    for _, c in ipairs(dofile(work .. "/vec" .. part .. ".lua")) do
        local s, m, want, writes, cycles = c[1], c[2], c[3], c[4], c[5]
        for i = 1, #m, 2 do M.write(m[i], m[i + 1]) end
        local pc = s[10]
        local code = string.format("%02X %02X", M.read(pc), M.read(pc + 1))
        M.set(s[1], s[2], s[3], s[4], s[5], s[6], s[7], s[8], s[9], s[10])
        local t = M.step()
        local got, bad = { M.get() }, nil
        for i = 1, 10 do
            if got[i] ~= want[i] then bad = names[i] .. " is " .. tostring(got[i]) .. ", expected " .. want[i] end
        end
        for i = 1, #writes, 2 do
            if M.read(writes[i]) ~= writes[i + 1] then bad = "memory " .. writes[i] end
        end
        if t ~= cycles then bad = "took " .. t .. " cycles, expected " .. cycles end
        total = total + 1
        if bad then
            failed = failed + 1
            local k = code:sub(1, 2) == "CB" and code or code:sub(1, 2)
            if not seen[k] then
                seen[k] = true
                print("FAIL " .. k .. ": " .. bad)
            end
        end
    end
end
print(string.format("cpu: %d cases, %d failed", total, failed))
