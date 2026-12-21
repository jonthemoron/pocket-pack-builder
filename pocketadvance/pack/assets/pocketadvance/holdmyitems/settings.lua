shared.pocketadvance_settings = {
    -- The console appears while you hold an item with one of these names (any item, renamed in an anvil).
    -- With several games in the pack, "Game Boy Advance 2" is the second game and so on.
    -- Hold one in each hand to link them with a cable (needs the add-on "WebAssembly for Hold My Items").
    names = { "Game Boy Advance", "GameBoy Advance", "GBA", "Pocket Advance" },

    -- "natural" is softer, like on the real screen, "vivid" shows the colours at full strength
    gameColors = "natural",

    -- "auto" uses the fast emulator if the add-on "WebAssembly for Hold My Items" is installed, otherwise the one in Lua.
    -- "lua" always uses the one in Lua.
    emulator = "auto",

    -- For the emulator in Lua: how many thousandths of a second it may use in each tick, which has 50.
    -- More makes big games faster, but hand animations may stutter.
    luaTime = 36,

    -- 0 turns sound off, 1 is the loudest. Without the add-on, only games with Nintendo's music engine have sound.
    volume = 0.6,

    -- GLFW key codes: https://www.glfw.org/docs/latest/group__keys.html
    keys = {
        right = 262, left = 263, up = 265, down = 264,   -- arrow keys
        a = 88,         -- X
        b = 90,         -- Z
        l = 67,         -- C
        r = 86,         -- V
        start = 257,    -- Enter
        select = 259,   -- Backspace
        zoom = 66,      -- B: switch between the console and a big screen
        swap = 71,      -- G: with a console in each hand, the keys go to the other one
    },

    -- Size of one Game Boy Advance pixel and the middle of the screen, in view units.
    console = { pixel = 0.0021, x = 0, y = -0.11 },
    zoomed  = { pixel = 0.0042, x = 0, y = 0.07 },
    -- with a console in each hand: the one in the main hand, the other one is mirrored to the left
    pair    = { pixel = 0.0013, x = 0.29, y = -0.11 },
}
