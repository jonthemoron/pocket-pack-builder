-- Shows the console with particles, reads the keys and runs the game.
--
-- There are two emulators. With the add-on "WebAssembly for Hold My Items" it is mGBA (emulator.wasm), which is fast and
-- has sound. Without the add-on it is the one written in Lua (cpu.lua and video.lua), which is slower. Its sound comes
-- from sound.lua, which plays the game's instruments with Minecraft's sounds while the game's music engine uses them.
-- The picture goes onto a particles.canvas, which one particle shows.
-- particles.spawn makes this script wait for the next frame, but a particle's own ticker does not.
-- So one invisible particle (the "host") has a ticker that makes the others.

local CFG = shared.pocketadvance_settings
local ROMS = shared.pocketadvance_roms or { shared.pocketadvance_rom }  -- the games build.py put into the pack
local DEPTH = -0.63
local TEX = "pocketadvance:gba/"
local W, H = 240, 160
local BODY_W, BODY_H = 420, 232         -- console picture, in Game Boy Advance pixels
local SCREEN_CX, SCREEN_CY = 210, 106   -- middle of its screen
local PRESSED = {                       -- areas of the console picture that change when a button is down
    up = { 35, 67, 16, 18 }, down = { 35, 99, 16, 18 },
    left = { 18, 84, 18, 16 }, right = { 50, 84, 18, 16 },
    a = { 374, 61, 34, 34 }, b = { 345, 91, 34, 34 },
    select = { 26, 166, 34, 14 }, start = { 26, 144, 34, 14 },
    l = { 14, 0, 78, 16 }, r = { 328, 0, 78, 16 },
}
-- in the order of the bits the emulator expects
local BUTTONS = { "a", "b", "select", "start", "right", "left", "up", "down", "r", "l" }

-- "Game Boy Advance" holds the first game, "Game Boy Advance 2" the second one and so on
local slots = {}
for _, n in ipairs(CFG.names) do
    slots[n:lower()] = 1
    for k = 1, #ROMS do slots[n:lower() .. " " .. k] = k end
end

local addon = shared.wasm               -- nil without the add-on
if CFG.emulator == "lua" then addon = nil end
local supported = particles.canvas and config.set and files and realTime
local running = shared.pocketadvance_games or {}  -- the games by id, they carry on through a resource reload
shared.pocketadvance_games = running

-- How many frames are due, 60 for every second that has passed. Counting ticks or steps isn't enough: versions of
-- Hold My Items differ in their steps per tick, and a busy game leaves out whole ticks.
local MOST = 9                          -- frames in one tick, for catching up
local function newClock()
    local last
    return function()
        local t = realTime.now()
        local passed = last and t - last or 0.05
        last = t
        if passed < 0 or passed > 0.5 then passed = 0.05 end     -- the game was paused
        return passed * 60
    end
end

-- Everything about the console in one hand.
local function newConsole(ROM, slot, hand)
    ---------------------------------------------------------------- game
    local canvas = ROM and supported and particles.canvas("screen" .. slot, W, H)
    local speaker = canvas and addon and CFG.volume > 0 and addon.stream("pocketadvance:game" .. slot, 32768, 2)
    if speaker then speaker:volume(CFG.volume) end

    local KEY = ROM and "save." .. ROM.id
    if canvas then config.add{ id = KEY, type = "data" } end
    local stored = canvas and config.has(KEY)
    local game                              -- { id, started, problem } and the functions below

    local function storedSave()
        if ROM.start and not config.has(KEY) then
            -- the first start: build.py was given a save from another emulator
            local save = files.read("pocketadvance:holdmyitems/" .. (ROM.startFile or "start.sav"))
            if save then
                stored = config.set(KEY, save)
                return save
            end
        end
        return config.get(KEY, "")
    end

    -- build.py puts the game next to this script
    local function readGame()
        local data = files.read("pocketadvance:holdmyitems/" .. (ROM.file or "game.gba"))
        return data and #data == ROM.size and data or nil
    end

    ---------------------------------------------------------------- the emulator in the add-on
    -- how far the local time is ahead of UTC, in seconds
    local function clockOffset()
        local now = realTime.now()
        local d = realTime.date(now)
        local utc = math.floor(now) % 86400
        local offset = d.hour * 3600 + d.minute * 60 + d.second - utc
        if offset > 14 * 3600 then offset = offset - 86400 end
        if offset < -12 * 3600 then offset = offset + 86400 end
        return offset
    end

    -- It is prepared on another thread, start carries on when it is ready.
    local function fastGame()
        local p = addon.load("pocketadvance:holdmyitems/emulator.wasm")
        local g = { id = ROM.id, from = ROM.start, fast = true }
        function g.start()
            if p:error() then g.problem = true return end
            if not p:ready() then return end
            local data, save = readGame(), storedSave()
            if not data then g.problem = true return end
            local romAt, saveAt = p:call("alloc", #data), p:call("alloc", #save + 4)
            if romAt == 0 or saveAt == 0 then g.problem = true return end
            p:write(romAt, data)
            p:write(saveAt, save)
            if p:call("load", romAt, ROM.size, saveAt, #save, clockOffset()) ~= 0 then g.problem = true return end
            g.started = true
        end
        function g.colors() p:call("colors", CFG.gameColors ~= "vivid") end
        function g.show()
            p:draw(g.canvas, p:call("picture"))
            g.canvas:show()
            g.sound()
        end
        function g.sound()
            local n = p:call("soundFrames")
            if g.speaker and n > 0 then g.speaker:play(p, p:call("sound"), n) end
        end
        local clock, owed = newClock(), 0.5
        -- calls run(draw) for each frame that is due, only the last one is drawn
        function g.frames(run)
            owed = math.min(owed + clock(), MOST + 0.5)
            local n = math.floor(owed)
            for i = 1, n do
                run(i == n)
                if i % 6 == 0 then g.sound() end        -- the emulator only has room for 7 frames of sound
            end
            owed = owed - n
            return n > 0
        end
        function g.step(keys)
            if g.frames(function(draw) p:call("frame", keys, draw) end) then g.show() end
        end
        -- for the link cable, see console.c
        g.keys, g.player = 0, -1
        function g.run(draw, cycles) return p:call("run", g.keys, draw, cycles) end
        function g.cable(player)
            if player ~= g.player then
                g.player = player
                p:call("link", player)
            end
        end
        function g.take() return p:call("linkTake"), p:call("linkData"), p:call("linkCycles") end
        function g.receive(mode, data, cycles) return p:call("linkReceive", mode, data, cycles) end
        function g.reply(data) p:call("linkReply", data) end
        function g.peek(address) return p:call("peek", address) end
        -- returns the save if there is a new one; now: don't wait until the game is done with writing
        function g.newSave(now)
            local size = p:call("newSave", now or false)
            return size > 0 and p:read(p:call("saveData"), size) or nil
        end
        return g
    end

    ---------------------------------------------------------------- the emulator in Lua
    -- It gets a part of each tick. A game that needs more runs slower, and then fewer of its frames are drawn.
    local function luaGame()
        local g = { id = ROM.id, from = ROM.start }
        local m
        local owed, draw, sinceDrawn = 0.5, nil, 0
        local clock = newClock()
        local speed = 3                     -- frames per tick lately, 3 is full speed
        local stop = 0
        local now = realTime.now
        local function late() return now() >= stop end

        function g.start()
            local data = readGame()
            if not data then g.problem = true return end
            m = shared.pocketadvance_machine({ data = data, size = ROM.size, save = ROM.save, clock = ROM.clock }, {
                natural = CFG.gameColors ~= "vivid",
                date = realTime.date,
                line = function(y, L, P) g.canvas:pixels(L, P, 0, y, W, 1) end,
            })
            if ROM.save then m.loadSave(storedSave()) end
            if CFG.volume > 0 and sound and sound.playSound then
                local list = shared.pocketadvance_samples
                g.listen = shared.pocketadvance_listener(m, list and list[slot], shared.pocketadvance_gb_sounds, slot)
            end
            g.started = true
        end
        function g.colors() end
        function g.step(keys)
            stop = now() + CFG.luaTime / 1000
            owed = math.min(owed + clock(), MOST + 0.5)
            m.setKeys(keys)
            local n = 0
            while owed >= 1 do
                if draw == nil then
                    draw = sinceDrawn >= (speed > 2.6 and 2 or 5)
                end
                if not m.frame(draw, late) then break end
                if draw then g.canvas:show() end
                sinceDrawn = draw and 0 or sinceDrawn + 1
                draw = nil
                owed, n = owed - 1, n + 1
                if owed >= 1 and late() then break end
            end
            speed = speed * 0.95 + n * 0.05
            g.speed = speed
            if g.listen then
                local q = g.sounds or {}
                for _, s in ipairs(g.listen(CFG.volume)) do q[#q + 1] = s end
                g.sounds = q
            end
        end
        local seen, same, kept = 0, 0, 0
        function g.newSave(at_once)
            if m.saveWrites ~= seen then seen, same = m.saveWrites, 0 else same = same + 1 end
            if seen == kept or (not at_once and same < 20) then return end
            kept = seen
            return m.saveData()
        end
        return g
    end

    local function insertCartridge()
        game = (addon and fastGame or luaGame)()
        running[ROM.id] = game
        shared.pocketadvance_running = game
    end

    if canvas then
        local old = running[ROM.id]
        local import = old and ROM.start and old.from ~= ROM.start and not config.has(KEY)     -- rebuilt with a save
        if old and old.id == ROM.id and (old.fast or false) == (addon ~= nil) and not import then
            game = old                      -- resource reload: carry on where the game was
            shared.pocketadvance_running = game
            if game.started then game.colors() end
        else
            insertCartridge()
        end
        game.canvas, game.speaker = canvas, speaker
    end

    ---------------------------------------------------------------- saves
    local function watchSave(now)
        local save = game.newSave(now)
        if save then
            if config.set(KEY, save) then stored = true end
        elseif stored and not config.has(KEY) then
            -- "Delete saved data" was used: start over with an empty cartridge
            stored = false
            insertCartridge()
            game.canvas, game.speaker = canvas, speaker
        end
    end

    ---------------------------------------------------------------- state
    local active, zoomed = true, false
    local paired, hidden, focused = false, false, true
    local host, hostAge, hostBorn = nil, 0, 0
    local button = {}
    local backdrop, screen, notice          -- particles
    local noticeName
    local tickCount = 0
    local keys = 0
    local down = {}
    local zoomHeld = false

    ---------------------------------------------------------------- particles
    local OPTIONS = {
        anchor = "screen", follow = "attached", hand = hand,
        light = "fullbright", blend = "alpha", layer = "interface",   -- shaders can't paint over it
        collision = false, occlude = false, persistent = true,
        size = 1, pos = {}, quad = {}, uv = { 0, 0, 1, 0, 1, 1, 0, 1 },
    }

    -- a w x h rectangle (view units) centred on x, y
    local function rectangle(texture, x, y, w, h, z, alpha, ticker)
        local o = OPTIONS
        o.texture, o.zIndex, o.alpha, o.ticker = texture:find(":", 1, true) and texture or TEX .. texture, z, alpha, ticker
        o.pos[1], o.pos[2], o.pos[3] = x, y, DEPTH
        local q = o.quad
        q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8] = -w / 2, h / 2, w / 2, h / 2, w / 2, -h / 2, -w / 2, -h / 2
        return particles.spawn(o)
    end

    -- next to each other while both hands hold a console
    local function layout()
        if zoomed then return CFG.zoomed end
        local at = paired and CFG.pair or CFG.console
        if hand == "OFF_HAND" then return { pixel = at.pixel, x = -at.x, y = at.y } end
        return at
    end

    local function spawnFrame()
        local at = layout()
        local p = at.pixel
        if zoomed then
            backdrop = rectangle("dark", at.x, at.y, (W + 8) * p, (H + 8) * p, 1, 1)
            return
        end
        local cx, cy = at.x + (BODY_W / 2 - SCREEN_CX) * p, at.y + (SCREEN_CY - BODY_H / 2) * p
        backdrop = rectangle("console", cx, cy, BODY_W * p, BODY_H * p, 1, 1)
        local uv = OPTIONS.uv
        for name, r in pairs(PRESSED) do
            local u0, v0, u1, v1 = r[1] / BODY_W, r[2] / BODY_H, (r[1] + r[3]) / BODY_W, (r[2] + r[4]) / BODY_H
            OPTIONS.uv = { u0, v0, u1, v0, u1, v1, u0, v1 }
            button[name] = rectangle("console_pressed",
                at.x + (r[1] + r[3] / 2 - SCREEN_CX) * p, at.y + (SCREEN_CY - r[2] - r[4] / 2) * p,
                r[3] * p, r[4] * p, 2, down[name] and 1 or 0)
        end
        OPTIONS.uv = uv
    end

    local function hostTick(p)
        if not active or p ~= host then
            p:kill()
            return
        end
        -- sound.playSound makes the script wait, so the host plays what the emulator in Lua asked for
        local q = game and game.sounds
        if q then
            game.sounds = nil
            for i = 1, math.min(#q, 48) do sound.playSound(q[i][1], q[i][2], q[i][3]) end
        end
        if hidden then return end
        if hostAge == 0 then spawnFrame() end
        hostAge = hostAge + 1
        local at = layout()
        local want = not ROM and "no_game" or not supported and "old_mod" or game.problem and "failed"
            or not game.started and "loading" or nil
        if want ~= noticeName then
            if notice then notice:kill() notice = nil end
            if want then notice = rectangle(want, at.x, at.y, W * at.pixel, H * at.pixel, 20, 1) end
            noticeName = want
        end
        if canvas and (not screen or screen.dead) then
            screen = rectangle(canvas.texture, at.x, at.y, W * at.pixel, H * at.pixel, 5, 1)
        end
    end

    local function removeAll()
        for _, b in pairs(button) do b:kill() end
        if backdrop then backdrop:kill() end
        if screen then screen:kill() end
        if notice then notice:kill() end
        if host then host:kill() end
        button, backdrop, screen, notice, noticeName = {}, nil, nil, nil, nil
        host, hostAge = nil, 0
    end

    ---------------------------------------------------------------- keys
    local function held(name)
        return signals.keyHeld(CFG.keys[name])
    end

    local function readKeys()
        keys = 0
        for i, name in ipairs(BUTTONS) do
            local now = focused and held(name) or false
            if now then keys = keys + 2 ^ (i - 1) end
            if now ~= down[name] then
                down[name] = now
                if button[name] then button[name].alpha = now and 1 or 0 end
            end
        end
    end

    ---------------------------------------------------------------- this console, for update()
    local self = { slot = slot }
    function self.game() return game end
    function self.zoomed() return zoomed end
    function self.unzoom()
        if zoomed then zoomed = false removeAll() end
    end

    -- paired: the other hand holds a console too. hide: it shows its big screen.
    function self.place(pair, hide)
        if pair ~= paired or hide ~= hidden then
            paired, hidden = pair, hide
            removeAll()
        end
    end

    function self.close()
        active = false
        removeAll()
        if speaker then speaker:stop() end
        if game and game.started then watchSave(true) end
    end

    -- before the game runs; returns true when it can run
    function self.begin(first, isFocused)
        focused = isFocused
        -- the particles replace the hand and the item
        arm.visible = false
        matrices.translate(0, -50, 0)
        if first then
            tickCount = tickCount + 1
            local z = focused and held("zoom")
            if z and not zoomHeld then
                zoomed = not zoomed
                removeAll()
            end
            zoomHeld = z
            if host and (host.dead or (not host.spawned and tickCount - hostBorn > 20)) then removeAll() end
            if not host then
                hostBorn = tickCount
                host = rectangle("dark", 0, 0, 0.001, 0.001, -10, 0, hostTick)
            end
            if game and not game.started and not game.problem and (hostAge > 1 or hidden) then
                game.start()
                if game.started then game.colors() end
            end
            if game and game.started then
                watchSave()
                readKeys()
                game.keys = keys
            end
        end
        return game and game.started and keys
    end

    if CFG.keys then
        for _, code in pairs(CFG.keys) do signals.watchKey(code) end
    end
    return self
    end

---------------------------------------------------------------- update, for each hand
local consoles = {}                     -- by hand
local focus = "MAIN_HAND"               -- the console that gets the keys
local swapHeld = false
local SLICE = 2048                      -- cycles, about 1/137 of a frame

-- The other console started a transfer over the cable: it gets this one's answer.
local function carry(from, to)
    local mode, data, cycles = from.take()
    if mode ~= 0 then from.reply(to.receive(mode, data, cycles)) end
end

-- Both consoles run in turns of a few thousand cycles, so they can talk over the link cable.
local function runLinked(a, b, draw)
    a.cable(0)
    b.cable(1)
    local ta, tb, doneA, doneB = 0, 0, false, false
    while not (doneA and doneB) do
        local first = not doneA and (doneB or ta <= tb)
        local g, other = first and a or b, first and b or a
        local r = g.run(draw, math.max(first and tb - ta or ta - tb, 0) + SLICE)
        local done = r % 2 == 1
        local n = math.floor(r / 4)
        if first then ta, doneA = ta + n, done else tb, doneB = tb + n, done end
        if r % 4 >= 2 then carry(g, other) end
    end
end

function update()
    local hand = context.isMain and "MAIN_HAND" or "OFF_HAND"
    local other = context.isMain and "OFF_HAND" or "MAIN_HAND"
    local c, o = consoles[hand], consoles[other]
    if context.firstStep then
        local slot = not item.isEmpty() and slots[item.getName():lower()] or nil
        if slot and o and o.slot == slot then slot = nil end    -- one cartridge can't be in both hands
        if (c and c.slot) ~= slot then
            if c then c.close() end
            c = slot and newConsole(ROMS[slot], slot, hand) or nil
            consoles[hand] = c
        end
        if not consoles[focus] then focus = c and hand or other end
        if c and focus == hand then
            local s = o and CFG.keys.swap and signals.keyHeld(CFG.keys.swap)
            if s and not swapHeld then
                focus = other
                c.unzoom()             -- the big screen belongs to the console with the keys
            end
            swapHeld = s
        end
    end
    if not c then return end
    c.place(o ~= nil, o ~= nil and o.zoomed() and focus == other)
    local keys = c.begin(context.firstStep, focus == hand)
    if not keys or not context.firstStep then return end        -- all frames of a tick run in its first step

    local g = c.game()
    local og = o and o.game()
    local linked = g.run and og and og.run and og.started
    if not linked then
        if g.cable then g.cable(-1) end
        g.step(keys)
        return
    end
    if hand == "MAIN_HAND" and g.frames(function(draw) runLinked(g, og, draw) end) then     -- the main hand runs both
        g.show()
        og.show()
    end
end
