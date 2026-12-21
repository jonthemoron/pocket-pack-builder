-- Runs a built (unzipped) pack the way Hold My Items does: same script order, 3 steps per tick and hand,
-- particles created between ticks, tickers on the main thread. Writes what is on screen for render.py.
-- It runs inside the mod, which provides config, files, particles.canvas and realTime, with or without the add-on.
-- Arguments: pack=DIR work=DIR ticks=N keys="tick:name+name,tick:,..." limit=N shots="tick,tick" reload=TICK wipe=TICK
-- offhand=NAME puts an item with that name into the other hand
limit = limit or 4000
ticks = ticks or 200
local live, pending, sounds, now, calls = {}, {}, {}, 0, 0
local inTicker = false
local blocking = 0
local heldItem = "Game Boy Advance"
particles = { MAX = limit }
function particles.spawn(o)
    if not inTicker then blocking = blocking + 1 end
    assert(o.texture, "texture is required")
    if #live + #pending >= limit then return nil end
    local p = { texture = o.texture, zIndex = o.zIndex or 0, alpha = o.alpha or 1, dead = false, spawned = false, ticker = o.ticker,
        x = o.pos[1], y = o.pos[2], size = o.size, quad = {}, uv = {}, n = #live + #pending }
    for i = 1, 8 do p.quad[i], p.uv[i] = o.quad[i], o.uv[i] end
    function p:kill() self.dead = true end
    function p.setUV(self, ...)
        calls = calls + 1
        local v = { ... }
        assert(#v == 8)
        for i = 1, 8 do
            assert(v[i] >= 0 and v[i] <= 1)
            self.uv[i] = v[i]
        end
    end
    pending[#pending + 1] = p
    return p
end
particles.canvas = realcanvas
if shared.wasm then                     -- notes down what is played, to compare it with a recording
    local tools = shared.wasm
    local open = tools.stream
    shared.wasm = { load = tools.load, file = tools.file, stream = function(...)
        local real = open(...)
        return { play = function(_, program, at, n) append(work .. "/played.pcm", program:read(at, n * 4)) real:play(program, at, n) end,
            volume = function(_, v) real:volume(v) end, stop = function() real:stop() end }
    end }
end
print("CHECK add-on: " .. tostring(shared.wasm ~= nil))
-- counts the sounds the pack plays; the real sound.playSound stays behind it
local soundCount, soundNames, soundBad = 0, {}, 0
if sound and sound.playSound then
    local real = sound.playSound
    sound = { playSound = function(name, volume, pitch)
        assert(inTicker, "sound played from the script thread")
        if pitch < 0.5 or pitch > 2 or volume < 0 or volume > 1 then soundBad = soundBad + 1 end
        soundCount = soundCount + 1
        local kind = name:match("^pocketadvance%.(g[%db]+)%.") or name
        soundNames[kind] = (soundNames[kind] or 0) + 1
        real(name, volume, pitch)
    end }
end
local pressedNow, watched = {}, {}
signals = { watchKey = function(c) watched[c] = true end, keyHeld = function(c) assert(watched[c], "key not watched") return pressedNow[c] or false end }
keybind = { isKeyPressed = function() error("should use signals") end }
context, arm, matrices = {}, {}, { translate = function() end }
local function inHand() if context.isMain then return heldItem end return offhand end
item = { isEmpty = function() return inHand() == nil end, getName = function() return inHand() end }

local updates = {}
Loader = { load = function(_, path)
    local text = assert(readfile(pack .. "/assets/" .. path:gsub(":", "/")), path)
    local env = setmetatable({}, { __index = _G })
    local t = millis()
    assert(load(text, path, "t", env))()
    print(string.format("loaded %-40s %.0f ms", path, millis() - t))
    if env.update then updates[#updates + 1] = env.update end
end }
local function loadPack() updates = {} assert(load(assert(readfile(pack .. "/assets/pocketadvance/holdmyitems/loader.lua"))))() end
loadPack()

local plan = {}
for at, names in (keys or ""):gmatch("(%d+):([%w+]*)") do
    local set = {}
    for n in names:gmatch("%w+") do set[n] = true end
    plan[tonumber(at)] = set
end
local wantShot = {}
for s in tostring(shots or ticks):gmatch("%d+") do wantShot[tonumber(s)] = true end

local worst, total, counted, firstPicture = 0, 0, 0, nil
for tick = 1, ticks do
    now = tick
    if plan[tick] then
        if plan[tick].drop then heldItem = "Stone" for _, p in ipairs(live) do p.dead = true end end
        if plan[tick].hold then heldItem = "Game Boy Advance" end
        pressedNow = {}
        for n in pairs(plan[tick]) do
            local c = shared.pocketadvance_settings.keys[n]
            if c then pressedNow[c] = true end
        end
    end
    -- particle engine
    inTicker = true
    for _, p in ipairs(live) do
        if not p.dead and p.ticker then p.ticker(p) end
    end
    inTicker = false
    local keep = {}
    for _, p in ipairs(live) do if not p.dead then keep[#keep + 1] = p end end
    for _, p in ipairs(pending) do
        if not p.dead then p.spawned = true keep[#keep + 1] = p end
    end
    live, pending = keep, {}
    -- scripts
    tickbegin()
    if tick == reload then reloadpacks() for _, p in ipairs(live) do p.dead = true end loadPack() end
    if tick == wipe then config.set("save." .. shared.pocketadvance_rom.id, nil) end
    local t = millis()
    for step = 0, 2 do
        for _, main in ipairs({ true, false }) do
            context.isMain, context.step, context.steps, context.firstStep = main, step, 3, step == 0
            for _, u in ipairs(updates) do u() end
        end
    end
    t = millis() - t
    local run = shared.pocketadvance_running
    if run and run.started and not firstPicture then firstPicture = tick end
    if firstPicture and tick > firstPicture + 100 then
        total, counted = total + t, counted + 1
        if t > worst then worst = t end
    end
    if wantShot[tick] then
        local out = {}
        table.sort(live, function(a, b) if a.zIndex ~= b.zIndex then return a.zIndex < b.zIndex end return a.n < b.n end)
        for _, p in ipairs(live) do
            if p.alpha > 0.003 and not p.dead then
                local v = { p.texture, p.x, p.y }
                for i = 1, 8 do v[#v + 1] = p.quad[i] * p.size end
                for i = 1, 8 do v[#v + 1] = p.uv[i] end
                out[#out + 1] = table.concat(v, " ")
            end
        end
        writefile(work .. "/shot" .. tick .. ".txt", table.concat(out, "\n"))
        saveshot(work .. "/shot" .. tick .. ".rgb")
    end
end
print("CHECK particles on screen: " .. #live .. ", all there after tick " .. tostring(firstPicture))
print("CHECK spawn calls that make the script wait: " .. blocking)
local kinds = {}
for k, v in pairs(soundNames) do kinds[#kinds + 1] = k .. "=" .. v end
table.sort(kinds)
print("CHECK sounds played: " .. soundCount .. " (" .. table.concat(kinds, " ") .. "), out of range: " .. soundBad)
if shared.pocketadvance_running.speed then print("CHECK game speed in percent", shared.pocketadvance_running.speed / 3 * 100) end
if counted > 0 then
    print(string.format("CHECK script time per 50 ms tick: average %.1f ms, worst %.1f ms", total / counted, worst))
end
