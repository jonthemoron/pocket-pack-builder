# Pocket Pack Builder

Play your own Game Boy, Game Boy Color and Game Boy Advance games in your hand in Minecraft, with the mod Hold My Items.
This web page turns a game file into a resource pack that runs it on a handheld console.

![The console in the hand, running the demo game](pocketboy/preview.png)

## Use it

1. Open `index.html` in a browser and drop in your game. Add its `.sav` file if you want to carry on from a save.
2. Build the pack and put the zip into your `resourcepacks` folder.
3. Turn it on, rename any item to `Game Boy` or `Game Boy Advance` in an anvil, and hold it.

The page needs no installation and no internet. Your files stay on your computer.

You need Hold My Items 6.0.2 or newer. Big Game Boy Advance games also need the add-on "WebAssembly for Hold My Items"
to run at full speed, and so does the link cable between two Game Boy Advance games.

The page can also turn the saves in `holdmyitems_options.json` back into `.sav` files for other emulators.

A finished pack contains your game, so don't share it. Only use games you own.

More about each pack: [Pocket Console](pocketboy/README.md) (Game Boy and Color) and [Pocket Advance](pocketadvance/README.md).

## For development

- `python build_page.py` puts everything into `index.html`. Run it after changing a pack or anything in `src/`.
- `src/engine.js` builds the packs and `src/page.html` is the page.
- `pocketboy/` and `pocketadvance/` hold the packs, and builders for the command line that need only Python.
  Both kinds of builder make packs with exactly the same files, so change them together.

## Credits

Made by jonthemoron. This is not an official Hold My Items add-on, and it has no affiliation with Nintendo. It contains no commercial games.

Pocket Advance contains a build of [mGBA](https://mgba.io) 0.10.5 by Vicki Pfau and others, under the Mozilla Public License 2.0.
Its licence and the changed source code are in `pocketadvance/emulator/`.
