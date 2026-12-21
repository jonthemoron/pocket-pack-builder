# Pocket Advance for Hold My Items

The [web page](../README.md) builds this pack too, without Python.

A resource pack that runs Game Boy Advance games on a handheld console made of particles.
It needs a Hold My Items version with `particles.canvas`, `config.set`, `files` and `realTime`, and Python 3 for putting your game into
the pack.

The same pack works in two ways:

| | Without add-on | With the mod "WebAssembly for Hold My Items" |
|---|---|---|
| Emulator | written in Lua | mGBA |
| Speed | Simple games at full speed, big ones slower | full speed |
| Sound | games with Nintendo's music engine, see below | yes |

Saves work both ways, so you can add or remove that mod later and keep playing.

## Set up

1. Drop your own game file (`.gba`) onto `Build pack.bat`, or run `python build.py "My Game.gba"`.
   You get a file called `Pocket Advance - <game>.zip`.
2. Put that zip into your `resourcepacks` folder and turn it on.
3. Rename any item to `Game Boy Advance` (or `GBA`) in an anvil and hold it in your main hand.

`demo/demo.gba` is a small original game, so you can check that everything works first.
Turn on only one of these packs at a time. The Pocket Console pack for older games can be on as well.

### Starting from a save you already have

Drop the game and its save file (`.sav` or `.srm`) onto `Build pack.bat` together,
or run `python build.py "My Game.gba" "My Game.sav"`.

- The game starts from that save the first time. After that the pack keeps your progress itself and your file is never changed.
- If Minecraft already has a save for this pack, that one stays. To use the file instead, delete the old one with **Saved data**
  on this pack's page in Hold My Items' Pack Options.
- Use the save the game made itself. Save states from other emulators don't work.
- The save has to belong to the same version of the game.
- Saves with 512 bytes, 8, 32, 64 and 128 KB work. Files from cheat devices (`.gsv`, `.sps`) have to be converted first.

### Getting a save out again

Drop `holdmyitems_options.json` from the `config` folder of your Minecraft profile onto `Export save.bat`,
or run `python export_save.py holdmyitems_options.json`. You get a `.sav` file for each game, next to the script.

- Save inside the game and wait a few seconds first. The options file is only read, never changed.
- It finds the saves of Pocket Console and Pocket Advance packs, whichever of the two builders you use.
- The files are named after the pack. Most emulators want the same name as the game, so rename them if needed.

### Two games and a link cable

Drop several games onto `Build pack.bat` at once (or `python build.py "Ruby.gba" "Sapphire.gba"`) to put them into one pack.
The builder tells you which item name holds which game: "Game Boy Advance" is the first one, "Game Boy Advance 2" the second, and so on.
Hold one in each hand and they are connected with a link cable, for trading and playing against each other.

- The cable needs the add-on "WebAssembly for Hold My Items". Without it both games run, but unconnected.
- Both consoles appear side by side. The keys go to one of them; G gives them to the other one.
- Each game keeps its own save. A save file you drop with them goes with the game of the same name.
- The same game can't be in both hands. To trade between two saves of one game, build it twice with different names.
- The cable connects two consoles. The wireless adapter and games for more than two players don't work.

## Controls

| Game Boy Advance | Key |
|---|---|
| D-pad | Arrow keys |
| A | X |
| B | Z |
| L | C |
| R | V |
| Start | Enter |
| Select | Backspace |
| Big screen on/off | B |
| Keys to the other console | G |

Keys, colours, sound volume and screen size are in `pack/assets/pocketadvance/holdmyitems/settings.lua`.
Build the pack again after changing them.

## Good to know

- Putting the item away pauses the game. Holding it again carries on.
- Without the add-on, a game that is too heavy runs in slow motion. `luaTime` in `settings.lua` gives it more time.
- At full speed the game runs at 60 frames per second and the pack shows every third one, because Hold My Items scripts run 20 times a second.
- Use the game's own save menu and wait a few seconds before closing Minecraft. Saves are in
  `config/holdmyitems_options.json`, together with the options of your other packs, so back up that file.
- A save belongs to the name of the pack's zip file: if you rename it, the game starts without its save until you change the name back.
- To delete a save, use **Saved data** on this pack's page in Hold My Items' Pack Options.
  A pack that was built with a save file then starts from that file again.
- Progress you didn't save in the game lasts until you close Minecraft.
- Games with a clock get the time of your computer.
- No BIOS file is needed. Rumble, tilt and light sensors don't work.
- With the add-on, sound follows the "Players" volume and comes about a sixth of a second late.
- Without the add-on, games that use Nintendo's music engine still have sound. Most Game Boy Advance games do, the Pokémon
  games among them. The builder takes the game's instrument samples out of it, and while you play, the pack plays them with
  Minecraft's sounds whenever the game's music engine uses them. The builder says when a game doesn't use the engine.
  - It is close to the real music, but Minecraft can only start sounds 20 times a second, so fast notes are a little loose,
    and long held notes can sound slightly grainy. Echo and a few special instruments are missing.
  - It follows the "Players" volume. The pack gets bigger: about 4 MB more for Pokémon Emerald.
- A pack you build contains your game, so don't share it.

## For development

- `build.py` adds the game as `game.gba` (`game2.gba` and so on for more games) and a short `rom.lua` that says how
  each one saves. A save file becomes `start.sav` (`start2.sav`, ...).
- `cpu.lua` and `video.lua` are the emulator in Lua. It turns pieces of the game's code into Lua functions, and draws
  the picture line by line.
- `emulator/` connects [mGBA](https://mgba.io) 0.10.5 to the script and compiles it to `emulator.wasm`.
  `console.c` also has the link cable: the script runs both consoles in short turns and carries the data between them.
  mGBA is made by Vicki Pfau and others and is under the Mozilla Public License 2.0. Whoever gets `emulator.wasm` from you
  also has to get the changed source code, so `build.py` puts that folder into every pack.
- `demo/make_demo.py` builds the demo game (needs Zig). `tools/gen_art.py` draws the textures (needs Pillow).
- `tests/link/` has two small test games that trade data over the cable, and `Link.java`, which links them in the emulator.
- `tests/pack_test.lua` plays a pack without a window, inside the mod, with or without the add-on. `tests/render.py` draws what was on screen.
- Sound without the add-on: `samples.py` finds the instruments of Nintendo's music engine in a game, and `vorbis.py` turns them
  into Ogg Vorbis files with plain Python. `sound.lua` reads the engine's channels in the game's memory once a tick and plays them.
  The engine's Game Boy channels use the instrument sounds of the Pocket Console pack (`tools/copy_gb_sounds.py`).
