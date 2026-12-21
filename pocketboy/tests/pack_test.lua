-- Runs a built (unzipped) pack the way Hold My Items does: same script order, 3 steps per tick and hand,
-- particles created between ticks, tickers on the main thread. Writes what is on screen for render.py.
-- canvas=1 offers particles.canvas, hour=1 offers realTime.
-- Arguments: pack=DIR work=DIR ticks=N keys="tick:name+name,tick:,..." limit=N shots="tick,tick"
-- offhand=NAME puts an item with that name into the other hand
limit = limit or 4000
ticks = ticks or 200
local live, pending, sounds, now, calls = {}, {}, {}, 0, 0
local inTicker = false
local blocking = 0
local heldItem = "Game Boy"
particles = { MAX = limit }
config = config or {}                   -- without config.set, like in Hold My Items 6.0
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
local drawn, shows = {}, 0
if canvas then
    particles.canvas = particles.canvas or function(name, w, h)
        local c = { texture = "canvas:" .. name, width = w, height = h }
        function c:pixels(list) for i = 1, w * h do drawn[i] = assert(list[i]) end end
        function c:show() shows = shows + 1 end
        return c
    end
end
if hour then realTime = { now = function() return 1000000 + now / 20 end } end
sound = { playSound = function(name, volume, pitch)
    assert(inTicker, "sound played from the script thread")
    assert(pitch >= 0.49 and pitch <= 2.01, "pitch out of range: " .. pitch)
    sounds[#sounds + 1] = string.format("%d:%s@%.2f", now, name:match("[^.]+$"), pitch)
end }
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
assert(load(assert(readfile(pack .. "/assets/pocketboy/holdmyitems/loader.lua"))))()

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
        if plan[tick].hold then heldItem = "Game Boy" end
        pressedNow = {}
        for n in pairs(plan[tick]) do
            local c = shared.pocketboy_settings.keys[n]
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
    local t = millis()
    for step = 0, 2 do
        for _, main in ipairs({ true, false }) do
            context.isMain, context.step, context.steps, context.firstStep = main, step, 3, step == 0
            for _, u in ipairs(updates) do u() end
        end
    end
    t = millis() - t
    if (#live >= 2880 or shows > 0) and not firstPicture then firstPicture = tick end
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
        if shows > 0 then
            local hex = {}
            for i = 1, #drawn do hex[i] = string.format("%06x", drawn[i]) end
            writefile(work .. "/shot" .. tick .. ".canvas", table.concat(hex))
        end
    end
end
print("particles on screen: " .. #live .. ", all there after tick " .. tostring(firstPicture))
print("spawn calls that make the script wait: " .. blocking)
if counted > 0 then
    print(string.format("script time per 50 ms tick: average %.1f ms, worst %.1f ms (strip updates per tick: %.0f)", total / counted, worst, calls / ticks))
end
if shows > 0 then print("pictures drawn: " .. shows) end
print("sounds: " .. (#sounds == 0 and "none" or table.concat(sounds, " ", 1, math.min(#sounds, 12))))
local m = shared.pocketboy_running and shared.pocketboy_running.machine
if m and dump then
    local s = {}
    for a = 0xFF90, 0xFF98 do s[#s + 1] = string.format("%02X", m.read(a)) end
    print("demo variables: " .. table.concat(s, " "))
end
