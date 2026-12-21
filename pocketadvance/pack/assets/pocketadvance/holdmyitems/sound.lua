-- Sound for the emulator in Lua, which doesn't make sound itself.
--
-- Most games play their music with Nintendo's music engine. The engine keeps what each of its channels plays in memory:
-- which instrument sample, how far into it, how fast and how loud. build.py made sound files from the game's samples
-- (samples.py). Once a tick this looks at the engine's channels and plays those files with Minecraft's sounds:
--   * when a note starts, the start of its sample (the "head"), once;
--   * while a note with a loop is held, one short piece of the loop every tick, from where the engine is in the loop.
--     The pieces fade into each other, and they follow the engine's volume, so notes fade and stop like in the game.
-- The engine's four channels of the older Game Boy kind use the instrument sounds of the Game Boy pack.

shared.pocketadvance_listener = function(m, SAMPLES, GB, game)
    local floor, max, min, sqrt, log = math.floor, math.max, math.min, math.sqrt, math.log
    local r8, r32 = m.r8, m.r32
    local ID = 0x68736D53                   -- "Smsh": the engine is set up
    local VERSIONS = { 0.25, 1, 4 }         -- like samples.py
    local TICK, PIECE, FADE = 0.05, 0.10, 0.02
    -- how loud a sample and a Game Boy channel play: measured in Minecraft against mGBA (what the add-on plays)
    local DIRECT, PSG = 0.7, 1.4
    local prefix = "pocketadvance.g" .. game .. "."
    local voices, now, out = {}, 0, {}

    local function push(name, volume, pitch)
        if volume <= 0.001 then return end
        out[#out + 1] = { name, min(1, volume), max(0.5, min(2, pitch)) }
    end

    -- which of the three versions of a file, and how fast to play it
    local function version(p)
        if p < 0.5 then return 0, p * 4 elseif p > 2 then return 2, p / 4 end
        return 1, p
    end

    ---------------------------------------------------------------- samples
    local function direct(a, c, gain, pcmFreq)
        local v = voices[c]
        if not v then v = {} voices[c] = v end
        local st = r8(a)
        if st % 8 == 0 and st % 256 < 64 then v.wav = nil return end     -- off
        if st >= 128 then return end        -- just started: the engine sets it up in its next frame
        local wav = r32(a + 0x24)
        local s = SAMPLES and SAMPLES[wav]
        if not s then v.wav = nil return end
        local pos = r32(a + 0x28) - wav - 16
        local p
        if r8(a + 1) % 16 >= 8 then p = pcmFreq / s.rate     -- an instrument that ignores the note
        else p = r32(a + 0x20) / s.rate end
        if p <= 0 then return end
        local started = wav ~= v.wav or pos < v.pos and (not s.loop or pos < s.loop)
        v.wav, v.pos = wav, pos
        local vi, rp = version(p)
        if started then
            -- the channel's volume without the envelope: the sample's own start shapes the note
            push(prefix .. s.n .. "h_" .. vi, (r8(a + 2) + r8(a + 3)) / 512 * gain, rp)
            v.loopAt = now + (s.loop or s.size) / (s.rate * p) - 0.02
            return
        end
        if not s.loop or now < v.loopAt then return end
        local env = (r8(a + 10) + r8(a + 11)) / 512
        local n = s.size - s.loop
        local hop = max(1, floor(TICK * s.rate * VERSIONS[vi + 1] + 0.5))
        local count = n <= hop and 1 or math.ceil(n / hop)
        local k = min(count - 1, max(0, floor(((pos - s.loop) % n) / hop)))
        -- slower pieces last longer and more of them overlap
        local overlap = max(1, (PIECE / rp - FADE) / TICK)
        push(prefix .. s.n .. "p" .. k .. "_" .. vi, env * gain / sqrt(overlap), rp)
    end

    ---------------------------------------------------------------- the Game Boy channels
    local function nearest(freq, base, steps, perOctave)
        if freq <= 0 then return nil end
        local k = floor(log(freq / base) / log(2) * perOctave + 0.5)
        if k < 0 then k = 0 elseif k > steps - 1 then k = steps - 1 end
        local pitch = freq / (base * 2 ^ (k / perOctave))
        if pitch < 0.5 or pitch > 2 then return nil end
        return k, pitch
    end

    -- the wave channel's 32 steps, taken apart into pure tones like in the Game Boy pack
    local waves, waveCount = {}, 0
    local COS, SIN = {}, {}
    for i = 0, 31 do COS[i], SIN[i] = math.cos(2 * math.pi * i / 32), math.sin(2 * math.pi * i / 32) end
    local function wave(at)
        local w = {}
        for i = 0, 15 do
            local b = r8(at + i)
            w[i * 2], w[i * 2 + 1] = floor(b / 16), b % 16
        end
        local key = table.concat(w, ",", 0, 31)
        local found = waves[key]
        if found then return found end
        local parts = {}
        for h = 1, 24 do
            local re, im = 0, 0
            for i = 0, 31 do
                local j = h * i % 32
                re, im = re + w[i] * COS[j], im + w[i] * SIN[j]
            end
            local x = math.pi * h / 32
            parts[#parts + 1] = { h, sqrt(re * re + im * im) / 16 * math.sin(x) / x / 7.5 }
        end
        table.sort(parts, function(p, q) return p[2] > q[2] end)
        found = {}
        for i = 1, 12 do
            if parts[i][2] < parts[1][2] * 0.025 or parts[i][2] < 0.002 then break end
            found[i] = parts[i]
        end
        if waveCount > 64 then waves, waveCount = {}, 0 end
        waves[key], waveCount = found, waveCount + 1
        return found
    end

    local function cgb(a, gain)
        local st = r8(a)
        if st % 8 == 0 and st % 256 < 64 then return end
        local kind = r8(a + 1) % 8
        local sides = (r8(a + 2) > 0 and 1 or 0) + (r8(a + 3) > 0 and 1 or 0)
        local vol = r8(a + 9) / 15 * sides / 2 * gain
        if vol <= 0 then return end
        local x = r32(a + 0x20)
        if kind == 1 or kind == 2 then
            local k, p = nearest(131072 / (2048 - x % 2048), GB.tone.base, GB.tone.steps, 4)
            if k then push("pocketadvance.gb.d" .. GB.duties[r32(a + 0x24) % 4 + 1] .. "_" .. k, vol, p) end
        elseif kind == 3 then
            local f = 65536 / (2048 - x % 2048)
            local at = r32(a + 0x24)
            if at < 0x02000000 then return end
            for _, part in ipairs(wave(at)) do
                local k, p = nearest(f * part[1], GB.tone.base, GB.tone.steps, 4)
                if k then push("pocketadvance.gb.s_" .. k, vol * part[2] / GB.sine, p) end
            end
        elseif kind == 4 then
            local r, s = x % 8, floor(x / 16) % 16
            local clock = 524288 / (r == 0 and 0.5 or r) / 2 ^ (s + 1)
            local k, p = nearest(clock, GB.noise.base, GB.noise.steps, 2)
            if k then push((floor(x / 8) % 2 == 1 and "pocketadvance.gb.n7_" or "pocketadvance.gb.n15_") .. k, vol, p) end
        end
    end

    -- Once a tick: what to play, as { name, volume, pitch }. gain is the volume setting.
    return function(gain)
        out = {}
        now = now + TICK
        local si = r32(0x03007FF0)
        if si < 0x03000000 or si >= 0x03008000 then return out end
        local id = r32(si)
        if id ~= ID and id ~= ID + 1 then return out end
        local master = (r8(si + 7) % 16 + 1) / 16
        local pcmFreq = r32(si + 0x14)
        for c = 0, min(r8(si + 6), 12) - 1 do
            direct(si + 0x50 + c * 0x40, c, gain * master * DIRECT, pcmFreq)
        end
        local cg = r32(si + 0x1C)
        if GB and cg >= 0x03000000 and cg < 0x03008000 then
            for c = 0, 3 do cgb(cg + c * 0x40, gain * PSG) end
        end
        return out
    end
end
