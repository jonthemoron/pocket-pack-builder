shared.pocketboy_settings = {
    -- The console appears while you hold an item with one of these names (any item, renamed in an anvil).
    -- With several games in the pack, "Game Boy 2" is the second game and so on. Hold one in each hand to link them.
    names = { "Game Boy", "GameBoy", "Pocket Boy" },

    -- Game Boy games: "green" or "gray"
    colors = "green",

    -- Game Boy Color games: "natural" is softer, like on the real screen, "vivid" shows the colours at full strength
    gameColors = "natural",

    -- 0 turns sound off, 1 is the loudest
    volume = 0.5,

    -- GLFW key codes: https://www.glfw.org/docs/latest/group__keys.html
    keys = {
        right = 262, left = 263, up = 265, down = 264,   -- arrow keys
        a = 88,         -- X
        b = 90,         -- Z
        start = 257,    -- Enter
        select = 259,   -- Backspace
        zoom = 86,      -- V: switch between the console and a big screen
        swap = 71,      -- G: with a console in each hand, the keys go to the other one
    },

    -- Size of one Game Boy pixel and the middle of the screen, in view units.
    console = { pixel = 0.0026, x = 0, y = 0.217 },
    zoomed  = { pixel = 0.0047, x = 0, y = 0.090 },
    -- with a console in each hand: the one in the main hand, the other one is mirrored to the left
    pair    = { pixel = 0.0021, x = 0.26, y = 0.217 },
}
