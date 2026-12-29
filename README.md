# Open RaceMenu Port

A character editor for the story mode of **Leonida**, made after Skyrim's RaceMenu: sliders for face and body, hair, makeup, tattoos,
presets, and an outfit menu in place of the wardrobe. For Lucia and Jason.

> **This is vibecoded.** All of it was written by Claude (Anthropic's AI). MasterRoshiHehe decided what it should do and tried it in the
> game. No human has reviewed it line by line.

> **Not affiliated with the rightful copyright owners.** Unofficial, free fan project. The names and content of Leonida and Skyrim belong
> to their owners, who reserve all rights to them. No game files are included. Offline story mode only.

**Contains nudity.** **For now it needs [Immersive Bodies](https://github.com/MasterRoshiHehe/Immersive-Bodies)**, which does the work behind
the sliders. A menu that runs on its own is built, but not tried in the game yet, so it is not in the download.

## What it does

- **Face**: 38 sliders for head, ears, neck, jaw, chin, cheeks, nose, mouth, teeth and eyes.
- **Body**: every slider of Immersive Bodies, presets, workout bodies, physics.
- **Looks**: hair, makeup, piercings, tattoos, skin details and body hair that the game has. Faces and hair of more than 900 adults in the game.
- **Lists** with pictures taken in your own game, search and favourites.
- **Outfit menu**: opens in place of the wardrobe with the same categories. Layer pieces, name and sort outfits, and set the shape of her chest
  for each top.
- **For mods**: pages and rows of their own, with a few lines of script. See [docs/API.md](docs/API.md).
- **Preview**: animations, also from your own lists (`scripts\racemenu\animations`), a light, a camera you can turn. The character can't be hurt while the menu is open.
- Controller, keyboard and mouse all work at any time.

## You need

| What | Version |
|---|---|
| Leonida, Xbox Series version, running on PC through a runtime | **1.0.2.1** |
| [VISE](https://github.com/letilav0/VISE), with `enable_overlay=true` in `vise.ini` | **1.0.0** or **1.2.0** |
| [Immersive Bodies](https://github.com/MasterRoshiHehe/Immersive-Bodies) | **1.5.3-r77** |

## Install

1. Close the game and back up your save.
2. Install Immersive Bodies.
3. Download the zip from this page's **Releases** and copy its `plugins` and `scripts` folders into your VISE folder (the folder with
   `vise_core.dll` in it).

When you update, keep `scripts\racemenu\previews` (your pictures) and `scripts\.data` (your favourites).

To remove it, delete `plugins\racemenu.asi`, `scripts\racemenu.luau`, `scripts\lib\racemenu.luau`, `scripts\outfit_menu.luau` and
`scripts\racemenu`.

## Open it

On foot, choose **RaceMenu** on the phone's home screen or press **F12**. The outfit menu opens when you use a wardrobe. Hold **L1** or
**Shift** while it opens to get the game's own wardrobe instead.

| Controller | Keyboard | |
|---|---|---|
| D-pad, left stick | arrows | choose, change. With L1 / Shift: small steps |
| L2 / R2 | Q / E | category |
| Cross | Enter | open a list, take it |
| Circle | Esc | back, done |
| Square | R | reset the row. In a list: take pictures |
| Triangle / R1 | Z / Y | undo / redo |
| L1 + Triangle | M | animations |
| L1 + Square | N | clothes off and on |
| Create, touchpad | F | search |
| Options | Tab | presets |
| Right stick | A D W S | turn, zoom |
| R3 / L3 | V / T | what the camera shows / light |

Triangle in a list, L1 + Cross on a page, **G** or a click on the star marks a favourite. With the mouse, drag beside the panel to turn the camera.
More settings are at the top of `scripts\racemenu.luau`.

## Good to know

- Only hair, makeup and tattoos that the game has. No free colours and no sculpting brush.
- Jaw, chin, cheeks, nose, lip volume and mouth width work with one version of the runtime only. Elsewhere they are grey.
- **Add to her wardrobe** in the outfit menu does not work yet: the game refuses the piece.
- Only adults are in the lists of faces, hair and bodies. That check is fixed and has no setting.
- Something wrong? Look for `racemenu:` in `vise.log` and `[race menu]` in `logs\vi-body.log`.

## Build

`scripts` needs no build. `racemenu.asi` is C, built with MinGW-w64 and `sdk/include` from VISE:

```
x86_64-w64-mingw32-gcc -shared -O2 -s -o racemenu.asi src/*.c third_party/minhook/src/{buffer,hook,trampoline}.c third_party/minhook/src/hde/hde64.c -I <VISE>/sdk/include \
  -lpsapi -ld3d11 -ldxgi -lole32 -loleaut32 -luuid -lwindowscodecs -lgdi32 -luser32
```

The part inside the body plugin is `race_menu.rs` and `outfit_menu.rs` in Immersive Bodies.

## Credits

- **expired6978**: RaceMenu for Skyrim, the idea and the layout.
- **Wuerfelhusten**: [open-racemenu](https://github.com/Wuerfelhusten/open-racemenu) (GPL-3.0-or-later), the example for this one. No code or
  pictures of either are in here.
- **fxceless**: [VICBBE](https://github.com/Fkuloff/VICBBE) (GPL-3.0-or-later), the body mod behind it.
- **Modmee**, by KLVS and the Z-ROX contributors: [Modmee Character Editor](https://github.com/Modmee/modmee-character-editor)
  (GPL-3.0-or-later), how a head's skin is reached and the adults-only tables.
- **ACDevkit and the Kerosene contributors**: [Kerosene](https://github.com/ACDevkit/Kerosene) (MIT), the light.
- **Tsuda Kageyu**: MinHook (BSD-2, [licence](third_party/minhook/LICENSE.txt)). **letilav0**: VISE (MIT).
- **Claude** (Anthropic): co-author, wrote the code.

GPL-3.0-or-later. See [LICENSE](LICENSE).
