# Pocket Console for Hold My Items

The [web page](../README.md) builds this pack too, without Python.

A resource pack that runs Game Boy and Game Boy Color games on a handheld console made of particles.
It needs Hold My Items 6.0 or newer and Python 3 for putting your game into the pack.

## Set up

1. Drop your own game file (`.gb` or `.gbc`) onto `Build pack.bat`, or run `python build.py "My Game.gb"`.
   You get a file called `Pocket Console - <game>.zip`.
2. Put that zip into your `resourcepacks` folder and turn it on.
3. Only for Hold My Items versions without `particles.canvas`: set **Particle limit** to **4000 or more** in its settings.
   Newer versions show the whole screen with one particle, so the default of 256 is enough.
4. Rename any item to `Game Boy` in an anvil and hold it in your main hand.

### What needs which Hold My Items version

| | 6.0 | with `config.set`, `particles.canvas` and `realTime` |
|---|---|---|
| Game Boy games | yes | yes |
| Game Boy Color games | no | yes |
| Saves stay after closing Minecraft | no | yes |
| Games with a clock (like Pokémon Gold, Silver and Crystal) | the clock stands still | the clock runs, also while Minecraft is closed |

### Starting from a save you already have

Drop the game and its save file (`.sav` or `.srm`) onto `Build pack.bat` together,
or run `python build.py "My Game.gb" "My Game.sav"`.

- The game starts from that save the first time. After that the pack keeps your progress itself and your file is never changed.
- If Minecraft already has a save for this pack, that one stays. To use the file instead, delete the old one with **Saved data**
  on this pack's page in Hold My Items' Pack Options.
- Use the save the game made itself. Save states from other emulators don't work.
- The save has to belong to the same version of the game.
- The time of games with a clock comes along if the other emulator wrote it into the file, like mGBA, VBA, BGB and SameBoy do.
  Otherwise you may have to set the time in the game again.
- With Hold My Items 6.0 the game starts from the file each time you start Minecraft, because that version can't keep saves.

### Getting a save out again

Drop `holdmyitems_options.json` from the `config` folder of your Minecraft profile onto `Export save.bat`,
or run `python export_save.py holdmyitems_options.json`. You get a `.sav` file for each game, next to the script.

- Save inside the game and wait a few seconds first. The options file is only read, never changed.
- It finds the saves of Pocket Console and Pocket Advance packs, whichever of the two builders you use.
- The files are named after the pack. Most emulators want the same name as the game, so rename them if needed.
- The time of games with a clock comes along.

### Two games and a link cable

Drop several games onto `Build pack.bat` at once (or `python build.py "Red.gb" "Blue.gb"`) to put them into one pack.
The builder tells you which item name holds which game: "Game Boy" is the first one, "Game Boy 2" the second, and so on.
Hold one in each hand and they are connected with a link cable, for trading and playing against each other.

- Both consoles appear side by side. The keys go to one of them; G gives them to the other one.
- Each game keeps its own save. A save file you drop with them goes with the game of the same name.
- The same game can't be in both hands. To trade between two saves of one game, build it twice with different names.

### Using shaders

Hold My Items 6.0.2 and newer show the console with shaders too. Shader packs still light and tone the picture like any
other particle, so its colours change a little from pack to pack.

### Demo games

`demo.gb` and `demo_color.gbc` are the same small original game for both consoles, so you can check that everything works first.
The one for the Game Boy Color also shows its cartridge clock.
Turn on only one of these packs at a time.

## Controls

| Game Boy | Key |
|---|---|
| D-pad | Arrow keys |
| A | X |
| B | Z |
| Start | Enter |
| Select | Backspace |
| Big screen on/off | V |
| Keys to the other console | G |

Keys, colours, sound volume and screen size are in `pack/assets/pocketboy/holdmyitems/settings.lua`.
Build the pack again after changing them.

## Good to know

- Putting the item away pauses the game. Holding it again carries on.
- The game runs at 60 frames per second and shows every third one, because Hold My Items scripts run 20 times a second.
- Sound uses short recordings of the Game Boy's own tones and noise, played 20 times a second, so notes hold, fade and slide like on the console.
  The third sound channel plays a shape that each game draws itself. The pack takes that shape apart into pure tones and plays them together, so it sounds like that game's own shape.
  Very fast effects are simplified, and long notes can sound a little rough, because Minecraft can't start sounds at exact moments.
  The pack only adds its own sounds and doesn't change any of Minecraft's.
- Saving inside a game works like on the real console: use the game's own save menu and wait a few seconds before closing Minecraft.
  This needs a Hold My Items version with `config.set`. With older versions, saves only last until you close Minecraft.
- Progress you didn't save in the game lasts until you close Minecraft.
- Saves are in `config/holdmyitems_options.json`, together with the options of your other packs, so back up that file.
  They belong to the name of the pack's zip file: if you rename it, the game starts without its save until you change the name back.
- To delete a save, use **Saved data** on this pack's page in Hold My Items' Pack Options.
  A pack that was built with a save file then starts from that file again.
- Games that run on both consoles start in colour. Their colours are softened a little like on the real screen,
  `gameColors = "vivid"` in the settings turns that off.
- Game Boy Advance games need the separate Pocket Advance pack.
- A pack you build contains your game, so don't share it.

## For development

- `tools/gen_core.py` builds `core.lua` from `tools/core_template.lua`.
- `tools/gen_art.py` draws the textures (needs Pillow). `tools/make_demo.py` assembles the test games.
- `tools/gen_sounds.py` makes the instrument sounds and `sounds.json` (needs ffmpeg with libvorbis).
- `tests/link_test.lua` connects two copies of the emulator with the test games from `tools/make_link_test.py`.
- `tests/` runs the emulator in the Lua engine from the mod:
  compile `Run.java` against `luaj-jse-3.0.1.jar`, then run `cpu_test.lua`, `ppu_test.lua`, `color_test.lua`, `cart_test.lua` and `pack_test.lua` with it.
  `save_test.gb` is a tiny game that counts presses of A in its save memory.
- `tests/sound_record.lua` notes down what a pack plays, `tests/sound_render.py` turns that into sound files:
  the exact Game Boy sound next to the pack's, to compare them by ear.
