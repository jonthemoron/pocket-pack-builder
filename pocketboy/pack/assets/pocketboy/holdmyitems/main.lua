-- Shows the console with particles, reads the keys and runs the game.
--
-- With particles.canvas (newer Hold My Items versions) the screen is one particle that shows a picture we draw on.
-- Without it, one particle is one strip of 8 pixels, cropped out of a texture that holds all 65536 possible strips.
-- particles.spawn and sound.playSound make this script wait for the next frame, but a particle's own
-- ticker does not. So one invisible particle (the "host") has a ticker that does all of that work.

local CFG = shared.pocketboy_settings
local ROMS = shared.pocketboy_roms or { shared.pocketboy_rom }    -- the games build.py put into the pack
local STRIPS = 2880                     -- 20 per line, 144 lines
local SPAWN_PER_TICK = 480
local DEPTH = -0.63
local TEX = "pocketboy:gb/"
local BODY_W, BODY_H = 216, 344         -- console picture, in Game Boy pixels
local SCREEN_CX, SCREEN_CY = 108, 89    -- middle of its screen
local PRESSED = {                       -- areas of the console picture that change when a button is down
    up = { 40, 203, 16, 18 }, down = { 40, 235, 16, 18 },
    left = { 23, 220, 18, 16 }, right = { 55, 220, 18, 16 },
    a = { 161, 201, 30, 30 }, b = { 123, 219, 30, 30 },
    select = { 68, 279, 32, 16 }, start = { 110, 279, 32, 16 },
}
local BUTTONS = { "right", "left", "up", "down", "a", "b", "select", "start" }

-- "Game Boy" holds the first game, "Game Boy 2" the second one and so on
local slots = {}
for _, n in ipairs(CFG.names) do
    slots[n:lower()] = 1
    for k = 1, #ROMS do slots[n:lower() .. " " .. k] = k end
end

---------------------------------------------------------------- cartridge
local B64 = {}
do
    local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, 64 do B64[chars:byte(i)] = i - 1 end
    B64[61] = 0
end

-- 16 KiB of base64 to a table of bytes
local function decodeBank(text)
    local out, n, byte = {}, 0, string.byte
    for i = 1, #text, 4 do
        local a, b, c, d = byte(text, i, i + 3)
        b, c, d = B64[b], B64[c], B64[d]
        local b2, c2 = b % 16, c % 4
        out[n + 1] = B64[a] * 4 + (b - b2) / 16
        out[n + 2] = b2 * 16 + (c - c2) / 4
        out[n + 3] = c2 * 64 + d
        n = n + 3
    end
    for i = n, 16385, -1 do out[i] = nil end
    return out
end

-- Everything about the console in one hand.
local function newConsole(ROM, slot, hand)
    -- Hold My Items versions with "config.set" keep the cartridge memory when Minecraft closes
    local KEY = ROM and "save." .. ROM.id
    local RAM_BYTES = ROM and (ROM.mapper == 2 and 512 or ROM.ramSize) or 0
    local hasClock = ROM and ROM.clock and realTime ~= nil
    local canStore = config.set ~= nil and (RAM_BYTES > 0 or hasClock)
    local CLOCK_KEY = ROM and "clock." .. ROM.id
    if canStore then
        config.add{ id = KEY, type = "data" }
        if hasClock then config.add{ id = CLOCK_KEY, type = "data" } end
    end

    -- the state of the clock chip as text: "base held carry"
    local function loadClock(text)
        local base, held, carry = (text or ""):match("^(%-?%d+) (%-?%d*) ([01])$")
        if not base then return {} end
        return { base = tonumber(base), held = tonumber(held), carry = carry == "1" or nil }
    end

    local function writeClock()
        local c = shared.pocketboy_clocks[ROM.id]
        if not c.base then return end
        config.set(CLOCK_KEY, string.format("%d %s %d", c.base, c.held and string.format("%d", c.held) or "", c.carry and 1 or 0))
    end

    local function loadSave()
        local sram = {}
        local data = canStore and config.get(KEY)
        if data then
            for i = 1, math.min(#data, RAM_BYTES), 64 do
                local part = { data:byte(i, math.min(i + 63, #data, RAM_BYTES)) }
                for k = 1, #part do sram[i + k - 1] = part[k] end
            end
        end
        return sram
    end

    local function writeSave(sram)
        local empty = ROM.mapper == 2 and 15 or 255
        local parts, bytes, char, unpack = {}, {}, string.char, table.unpack or unpack
        for i = 1, RAM_BYTES, 64 do
            for k = 1, 64 do bytes[k] = sram[i + k - 1] or empty end
            parts[#parts + 1] = char(unpack(bytes, 1, 64))
        end
        if hasClock then writeClock() end
        return config.set(KEY, table.concat(parts))
    end

    -- a save from another emulator that build.py put into rom.lua
    local function startSave()
        local sram = {}
        for b, text in ipairs(ROM.startSave) do
            local part = decodeBank(text)
            for i = 1, math.min(16384, RAM_BYTES - (b - 1) * 16384) do sram[(b - 1) * 16384 + i] = part[i] end
        end
        return sram
    end

    -- 15-bit colour (5 bits each for red, green and blue) to 0xRRGGBB
    local function rgb(v)
        local r = v % 32
        local g = (v - r) / 32 % 32
        local b = math.floor(v / 1024)
        if CFG.gameColors == "vivid" then
            r, g, b = r * 255 / 31, g * 255 / 31, b * 255 / 31
        else                                -- the colours of the real screen run into each other a little
            r, g, b = (r * 26 + g * 4 + b * 2) * 255 / 992, (g * 24 + b * 8) * 255 / 992, (r * 6 + g * 4 + b * 22) * 255 / 992
        end
        return math.floor(r + 0.5) * 65536 + math.floor(g + 0.5) * 256 + math.floor(b + 0.5)
    end

    local function insertCartridge(rom)
        local decoded = {}
        -- cartridge memory stays in "shared", so it survives a resource reload and leaving the world
        local saves = shared.pocketboy_saves or {}
        shared.pocketboy_saves = saves
        local import = rom.start and not saves[rom.id] and not (canStore and config.has(KEY))
        saves[rom.id] = saves[rom.id] or (import and startSave or loadSave)()
        local clocks = shared.pocketboy_clocks or {}
        shared.pocketboy_clocks = clocks
        if hasClock and import and rom.startClock then
            clocks[rom.id] = loadClock(rom.startClock)
        elseif hasClock and not clocks[rom.id] then
            clocks[rom.id] = loadClock(canStore and config.get(CLOCK_KEY))
        end
        if import and canStore then writeSave(saves[rom.id]) end
        return {
            banks = #rom.banks,
            mapper = rom.mapper,
            ramSize = rom.ramSize,
            sram = saves[rom.id],
            color = rom.color,
            rgb = rgb,
            now = hasClock and realTime.now or nil,
            clock = clocks[rom.id],
            bank = function(n)
                local b = decoded[n]
                if not b then
                    b = decodeBank(rom.banks[n + 1])
                    decoded[n] = b
                end
                return b
            end,
        }
    end

    ---------------------------------------------------------------- state
    local canvas = ROM and particles.canvas and particles.canvas("screen" .. slot, 160, 144)
    local playable = ROM and (canvas or not ROM.color)
    local machine
    if playable then
        local running = shared.pocketboy_machines or {}
        shared.pocketboy_machines = running
        local old = running[ROM.id]
        if old and old.id == ROM.id and ROM.start and old.from ~= ROM.start and not (canStore and config.has(KEY)) then
            old = nil                       -- the pack was rebuilt with a save: start over with it
            shared.pocketboy_saves[ROM.id] = nil
            shared.pocketboy_clocks[ROM.id] = nil
        end
        if old and old.id == ROM.id and old.core == ROM.core then
            machine = old.machine           -- resource reload: carry on where the game was
        else
            machine = shared.pocketboy_core(insertCartridge(ROM))
            running[ROM.id] = { id = ROM.id, core = ROM.core, from = ROM.start, machine = machine }
        end
        shared.pocketboy_running = running[ROM.id]
    end

    -- The game writes a save in many small steps, so it is stored once the cartridge has been left alone for a second.
    local seenWrites, quiet = machine and machine.ramWrites or 0, 0
    local unsaved = canStore and seenWrites > 0     -- a resource reload may have come before the last save was stored
    local stored = canStore and config.has(KEY)
    if machine and hasClock and canStore and not config.has(CLOCK_KEY) then
        writeClock()                        -- a new clock starts at zero now, also if the game never sets it
    end

    local function store()
        unsaved = false
        if writeSave(shared.pocketboy_saves[ROM.id]) then stored = true end
    end

    local function watchSave()
        if not canStore then return end
        if machine.ramWrites ~= seenWrites then
            seenWrites = machine.ramWrites
            unsaved, quiet = true, 0
        elseif unsaved then
            quiet = quiet + 1
            if quiet >= 20 then store() end
        elseif stored and not config.has(KEY) then
            -- "Delete saved data" was used: start over with an empty cartridge
            shared.pocketboy_saves[ROM.id] = nil
            shared.pocketboy_clocks[ROM.id] = nil
            machine = shared.pocketboy_core(insertCartridge(ROM))
            shared.pocketboy_machines[ROM.id] = { id = ROM.id, core = ROM.core, from = ROM.start, machine = machine }
            shared.pocketboy_running = shared.pocketboy_machines[ROM.id]
            seenWrites, stored = 0, config.has(KEY)
        end
    end

    local active, zoomed = true, false
    local paired, hidden, focused = false, false, true
    local host, hostAge = nil, 0
    local strip, born, shownLo, shownHi = {}, {}, {}, {}
    local stripCount, nextStrip = 0, 1
    local button, notice = {}, nil
    local screen                            -- the particle that shows the canvas
    local backdrop                          -- the console, or the border of the big screen
    local ready = false
    local tickCount = 0
    local down = {}
    local zoomHeld = false
    local queued = {}                       -- sounds waiting to be played

    local U0, U1, V = {}, {}, {}            -- texture position for each byte value
    for i = 0, 255 do
        U0[i], U1[i], V[i] = (i * 8 + 0.02) / 2048, (i * 8 + 7.98) / 2048, (i + 0.5) / 256
    end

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
            backdrop = rectangle("dark", at.x, at.y, 168 * p, 152 * p, 1, 1)
        else
            local cx, cy = at.x + (BODY_W / 2 - SCREEN_CX) * p, at.y + (SCREEN_CY - BODY_H / 2) * p
            backdrop = rectangle("console", cx, cy, BODY_W * p, BODY_H * p, 1, 1)
            local uv = OPTIONS.uv
            for name, r in pairs(PRESSED) do
                local u0, v0, u1, v1 = r[1] / BODY_W, r[2] / BODY_H, (r[1] + r[3]) / BODY_W, (r[2] + r[4]) / BODY_H
                OPTIONS.uv = { u0, v0, u1, v0, u1, v1, u0, v1 }
                button[name] = rectangle("console_pressed",
                    at.x + (r[1] + r[3] / 2 - SCREEN_CX) * p, at.y + (SCREEN_CY - r[2] - r[4] / 2) * p,
                    r[3] * p, r[4] * p, 2, 0)
            end
            OPTIONS.uv = uv
        end
        notice = rectangle(playable and "limit" or ROM and "old_mod" or "no_game", at.x, at.y, 160 * p, 144 * p, 20, playable and 0 or 1)
    end

    local function spawnScreen()
        if screen and screen.dead then screen = nil end
        if not screen then
            local at = layout()
            screen = rectangle(canvas.texture, at.x, at.y, 160 * at.pixel, 144 * at.pixel, 5, 1)
        end
        return screen ~= nil
    end

    -- fills empty places in the strip grid; also replaces strips the game has dropped
    local function spawnStrips()
        local at = layout()
        local p = at.pixel
        local texture = CFG.colors == "gray" and "strips_gray" or "strips_green"
        local spawned, checked = 0, 0
        while spawned < SPAWN_PER_TICK and checked < 600 do
            checked = checked + 1
            local i = nextStrip
            local s = strip[i]
            if s and (s.dead or (not s.spawned and tickCount - born[i] > 8)) then
                strip[i] = nil
                stripCount = stripCount - 1
                s = nil
            end
            if not s then
                local col = (i - 1) % 20
                local row = (i - 1 - col) / 20
                -- a little overlap, so no gaps show between the strips
                s = rectangle(texture, at.x + (col * 8 + 4 - 80) * p, at.y + (72 - row - 0.5) * p, 8.04 * p, 1.04 * p, 5, 1)
                if not s then return false end          -- particle limit reached
                strip[i], born[i] = s, tickCount
                shownLo[i], shownHi[i] = -1, -1
                stripCount = stripCount + 1
                spawned = spawned + 1
            end
            nextStrip = i % STRIPS + 1
        end
        return true
    end

    ---------------------------------------------------------------- sound
    -- The pack has short pieces of the Game Boy's own tones and noise (tools/gen_sounds.py). While a channel plays, one
    -- piece is played for it every tick. The pieces fade into each other, so they sound like one long note.
    local SOUNDS = shared.pocketboy_sounds
    local voices, waveCache = {}, {}

    -- the step of the pieces closest to freq, and the pitch that turns it into freq
    local function nearest(freq, base, steps, perOctave)
        local k = math.floor(math.log(freq / base) / math.log(2) * perOctave + 0.5)
        if k < 0 then k = 0 elseif k > steps - 1 then k = steps - 1 end
        local pitch = freq / (base * 2 ^ (k / perOctave))
        if pitch < 0.5 or pitch > 2 then return nil end
        return k, pitch
    end

    -- The wave channel plays 32 steps that the game chooses. They are taken apart into pure tones (their harmonics), and
    -- the loudest of those are played with the pack's pure-tone pieces, so together they sound like the game's own shape.
    -- Returns a list of { how many times higher than the note, how loud }.
    local COS, SIN = {}, {}
    for i = 0, 31 do COS[i], SIN[i] = math.cos(2 * math.pi * i / 32), math.sin(2 * math.pi * i / 32) end
    local waveCount = 0
    local function readWave()
        local w = {}
        for i = 0, 15 do
            local b = machine.read(0xFF30 + i)
            w[i * 2], w[i * 2 + 1] = (b - b % 16) / 16, b % 16
        end
        local key = table.concat(w, ",", 0, 31)
        local found = waveCache[key]
        if found then return found end
        local parts = {}
        for h = 1, 24 do
            local re, im = 0, 0
            for i = 0, 31 do
                local j = h * i % 32
                re, im = re + w[i] * COS[j], im + w[i] * SIN[j]
            end
            -- each step holds its level, which makes the higher harmonics a little softer
            local x = math.pi * h / 32
            parts[#parts + 1] = { h, math.sqrt(re * re + im * im) / 16 * math.sin(x) / x / 7.5 }
        end
        table.sort(parts, function(p, q) return p[2] > q[2] end)
        found = {}
        local top = parts[1][2]
        for i = 1, 12 do
            if parts[i][2] < top * 0.025 or parts[i][2] < 0.002 then break end
            found[i] = parts[i]
        end
        if waveCount > 256 then waveCache, waveCount = {}, 0 end     -- for games that keep changing the shape
        waveCache[key], waveCount = found, waveCount + 1
        return found
    end

    local hitUntil = 0                      -- a drum hit covers channel 4 until this tick
    local function hear()
        machine.voices(voices)
        local gain = CFG.volume * 2
        for ch = 1, 4 do
            local v = voices[ch]
            local on, freq, vol = v[1], v[2], v[3]
            local name, pitch
            if ch == 4 then
                local hits = SOUNDS.hit
                if v[4] and v[5] < 0.25 then
                    -- a short noise, usually a drum: one piece that fades out by itself
                    local j, p = nearest(freq, hits.base, hits.steps, 1)
                    if j then
                        local best, bestDiff = 0, 1e9
                        for b, len in ipairs(hits.lengths) do
                            local diff = math.abs(math.log(len / p / v[5]))
                            if diff < bestDiff then best, bestDiff = b - 1, diff end
                        end
                        name, pitch, vol = (v[6] and "h7_" or "h15_") .. j .. "_" .. best, p, v[7]
                        hitUntil = tickCount + math.ceil(v[5] * 20)
                    end
                elseif on and tickCount >= hitUntil then
                    local k, p = nearest(freq, SOUNDS.noise.base, SOUNDS.noise.steps, 2)
                    if k then name, pitch = (v[6] and "n7_" or "n15_") .. k, p end
                end
            elseif on or v[4] then
                if not on then vol = v[7] end               -- the note was over before this tick ended
                if ch == 3 then
                    for _, part in ipairs(readWave()) do
                        local k, p = nearest(freq * part[1], SOUNDS.tone.base, SOUNDS.tone.steps, 4)
                        local loud = math.min(1, vol * part[2] / SOUNDS.sine * gain)
                        if k and loud > 0 then queued[#queued + 1] = { "pocketboy.s_" .. k, loud, p } end
                    end
                else
                    local k, p = nearest(freq, SOUNDS.tone.base, SOUNDS.tone.steps, 4)
                    if k then name, pitch = "d" .. SOUNDS.duties[v[5] + 1] .. "_" .. k, p end
                end
            end
            if name and vol > 0 then
                queued[#queued + 1] = { "pocketboy." .. name, math.min(1, vol * gain), pitch }
            end
        end
    end

    local function hostTick(p)
        if not active or p ~= host then
            p:kill()
            return
        end
        if hostAge == 0 and not hidden then spawnFrame() end
        hostAge = hostAge + 1
        if playable and not hidden then
            local ok
            if canvas then ok = spawnScreen() else ok = spawnStrips() end
            if notice then notice.alpha = ok and 0 or 1 end
        end
        for i = 1, #queued do
            local q = queued[i]
            sound.playSound(q[1], q[2], q[3])
            queued[i] = nil
        end
    end

    local function removeAll()
        for i = 1, STRIPS do
            if strip[i] then strip[i]:kill() end
            strip[i] = nil
        end
        stripCount, nextStrip = 0, 1
        for _, b in pairs(button) do b:kill() end
        if screen then screen:kill() end
        if backdrop then backdrop:kill() end
        if notice then notice:kill() end
        button, notice, backdrop, screen = {}, nil, nil, nil
        if host then host:kill() end
        host, hostAge = nil, 0
    end

    ---------------------------------------------------------------- keys
    local watching = signals and signals.watchKey and signals.keyHeld
    local function watchKeys()
        if watching then
            for _, code in pairs(CFG.keys) do signals.watchKey(code) end
        end
    end
    local function held(name)
        local code = CFG.keys[name]
        if watching then return signals.keyHeld(code) end
        return keybind.isKeyPressed(code)
    end

    local function readKeys()
        for _, name in ipairs(BUTTONS) do
            local now = focused and held(name) or false
            if now ~= down[name] then
                down[name] = now
                if button[name] then button[name].alpha = now and 1 or 0 end
            end
        end
        machine.keys(
            15 - (down.right and 1 or 0) - (down.left and 2 or 0) - (down.up and 4 or 0) - (down.down and 8 or 0),
            15 - (down.a and 1 or 0) - (down.b and 2 or 0) - (down.select and 4 or 0) - (down.start and 8 or 0))
    end

    ---------------------------------------------------------------- picture
    local SHADES = CFG.colors == "gray" and { 0xF0F0EC, 0xA8AAA8, 0x5C5E62, 0x18181E } or { 0xE0EEBA, 0x96BA60, 0x427048, 0x122A28 }
    local dots = {}                         -- the shade of every pixel, for games without colour
    local BIT = {}                          -- BIT[k][v]: bit of byte v that is pixel k, from left to right
    for k = 1, 8 do
        BIT[k] = {}
        for v = 0, 255 do BIT[k][v] = math.floor(v / 2 ^ (8 - k)) % 2 end
    end

    local function drawCanvas()
        if machine.pix then
            canvas:pixels(machine.pix)
        else
            local lo, hi, changed = machine.lo, machine.hi, false
            for i = 1, STRIPS do
                local l, h = lo[i], hi[i]
                if l ~= shownLo[i] or h ~= shownHi[i] then
                    shownLo[i], shownHi[i], changed = l, h, true
                    local o = (i - 1) * 8
                    for k = 1, 8 do
                        local bits = BIT[k]
                        dots[o + k] = SHADES[1 + bits[l] + 2 * bits[h]]
                    end
                end
            end
            if not changed then return end
            canvas:pixels(dots)
        end
        canvas:show()
    end

    local function showPicture()
        if canvas then return drawCanvas() end
        local lo, hi = machine.lo, machine.hi
        local setUV
        for i = 1, STRIPS do
            local l, h = lo[i], hi[i]
            if l ~= shownLo[i] or h ~= shownHi[i] then
                local s = strip[i]
                if s then
                    setUV = setUV or s.setUV
                    local u0, u1, v = U0[l], U1[l], V[h]
                    setUV(s, u0, v, u1, v, u1, v, u0, v)
                    shownLo[i], shownHi[i] = l, h
                end
            end
        end
    end

    ---------------------------------------------------------------- one step of this console
    local self = { slot = slot }
    function self.machine() return machine end
    function self.ready() return ready end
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
        if unsaved then store() end
        removeAll()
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
            if host and (host.dead or (not host.spawned and tickCount - born.host > 20)) then removeAll() end
            if not host then
                born.host = tickCount
                host = rectangle("dark", 0, 0, 0.001, 0.001, -10, 0, hostTick)
            end
            ready = machine and (hidden or (canvas and screen or stripCount == STRIPS)) or false
            if ready then
                watchSave()
                readKeys()
            end
        end
        return ready
    end

    -- after the last frame of a tick
    function self.finish()
        if not hidden then showPicture() end
        if CFG.volume > 0 and SOUNDS then hear() end
    end

    watchKeys()
    return self
end

---------------------------------------------------------------- update, for each hand
local consoles = {}                     -- by hand
local focus = "MAIN_HAND"               -- the console that gets the keys
local swapHeld = false
local keyHeld = signals and signals.keyHeld or function(code) return keybind.isKeyPressed(code) end

-- How many frames are due, 60 for every second that has passed. Counting ticks or steps isn't enough: versions of
-- Hold My Items differ in their steps per tick, and a busy game leaves out whole ticks.
local MOST = 6                          -- frames in one tick, for catching up
local now = realTime and realTime.now    -- older versions don't have it, there a tick is 3 frames
local function newClock()
    local last
    return function()
        local t = now and now() or last and last + 0.05 or 0
        local passed = last and t - last or 0.05
        last = t
        if passed < 0 or passed > 0.5 then passed = 0.05 end     -- the game was paused
        return passed * 60
    end
end

-- Both consoles run in turns of 228 cycles (two lines of the screen), so they can talk over the link cable.
local function runLinked(a, b, draw)
    a.link, b.link = b.linkIn, a.linkIn
    local doneA, doneB = false, false
    while not (doneA and doneB) do
        if not doneA then doneA = a.frame(draw, 228) end
        if not doneB then doneB = b.frame(draw, 228) end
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
            local s = o and CFG.keys.swap and keyHeld(CFG.keys.swap)
            if s and not swapHeld then
                focus = other
                c.unzoom()             -- the big screen belongs to the console with the keys
            end
            swapHeld = s
        end
    end
    if not c then return end
    c.place(o ~= nil, o ~= nil and o.zoomed() and focus == other)
    if not c.begin(context.firstStep, focus == hand) then return end
    if not context.firstStep then return end                    -- all frames of a tick run in its first step

    local m = c.machine()
    local pair = o and o.ready() and o.machine()
    if pair and hand ~= "MAIN_HAND" then return end             -- the main hand runs both
    c.clock = c.clock or newClock()
    c.owed = math.min((c.owed or 0.5) + c.clock(), MOST + 0.5)
    local n = math.floor(c.owed)
    if n == 0 then return end
    c.owed = c.owed - n
    if not pair then m.link = nil end
    local start = now and now() or 0
    local late = false
    for i = 1, n do
        -- a computer that is too slow for this gives up the rest, or it would never catch up
        late = i > 3 and now and now() - start > 0.035
        local draw = late or i == n
        if pair then runLinked(m, pair, draw) else m.frame(draw) end
        if late then break end
    end
    c.finish()
    if pair then o.finish() end
end
