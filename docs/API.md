# RaceMenu for people who make mods

Your mod can put pages and rows into RaceMenu: sliders, switches, lists, buttons, bars and text. RaceMenu draws them, reads controller,
keyboard and mouse, and does search, favourites, undo and "undo everything" for them. Your mod is told what the player changed. It works the
same with the standalone menu and with a body mod behind it. API version **1**. For now the download holds the menu with a body mod (Immersive Bodies) only. RaceMenu 0.19.0 or newer; pages below pages and
hair lists need 0.20.0, a menu of your own 0.22.0.

- [A page in ten lines](#a-page-in-ten-lines)
- [The library](#the-library)
- [Rows](#rows)
- [Pages below pages](#pages-below-pages)
- [Hair lists](#hair-lists)
- [A menu of your own](#a-menu-of-your-own)
- [Good to know](#good-to-know)
- [Events, for native plugins or without the library](#events)
- [Another engine behind the menu](#another-engine-behind-the-menu)

`examples/racemenu_example.luau` has one row of every kind. Copy it into your `scripts` folder to try it.

## A page in ten lines

```luau
local RaceMenu = require("racemenu")
local page = RaceMenu.page({ mod = "my_mod", page = "main", title = "My Mod" })

page:slider("speed", { name = "Speed", min = 0, max = 3, step = 0.1, base = 1, value = vise.storage.get("speed") or 1 }, function(value)
	vise.storage.set("speed", value)
end)
page:switch("on", { name = "Switched on" }, function(value) print(value) end)
page:show()
```

The library is `scripts/lib/racemenu.luau`, which RaceMenu installs. If your mod should also run without RaceMenu, ship a copy of that file
unchanged: then your page simply never shows. The order in which scripts load does not matter.

## The library

`RaceMenu.page(about)` gives a page. `about`:

| Field | |
|---|---|
| `mod`, `page` | names in letters, digits, `_`, `-` and `.`, at most 64. `mod` must be yours alone |
| `title` | what the tab is called |
| `icon` | a white PNG with transparent ground, about 64 x 64, from the `scripts` folder: `"my_mod/icon.png"`. Without one: the title where it has room, else its first two letters |
| `into` | puts the rows on one of the menu's own pages instead of a new tab: `"Presets"`, `"Character"`, `"Body"`, `"Skin"`, `"Head"`, `"Face"`, `"Eyes"`, `"Mouth"`, `"Hair"`, `"Makeup"`, `"Piercings"`, `"Tattoos"`; with a body mod also `"Workout"`. The title is their heading. Where the menu has no such page, it gets a tab of its own |
| `under` | another page of yours, or its `"mod/page"`: this page is no tab, see [Pages below pages](#pages-below-pages) |
| `lead` | `"Lucia"` or `"Jason"`: only for that one |
| `order` | where the tab stands, 100 if you leave it out; smaller comes first |
| `note` | a line below the rows |
| `shot`, `behind` | what the camera shows, see [Rows](#rows) |
| `color` | `"9E4A66"`: this colour while the page is up, in place of the gold and of the white of what is chosen, and a little of it in the dark behind (0.22.0) |
| `alone`, `view`, `menu`, `sticks` | see [A menu of your own](#a-menu-of-your-own) |

| Call | |
|---|---|
| `page:slider` / `switch` / `list` / `button` / `bar` / `text` `(id, about, callback)` | adds a row, gives the row |
| `page:link(id, { name, to, text })` | a row that opens another page |
| `page:hair(id, about, callback)` | a list of hairstyles, see [Hair lists](#hair-lists) |
| `page:group("Heading")` | the heading of the rows after it |
| `page:show()` | puts the page into the menu. Again after you added or cleared rows |
| `page:clear()` | takes all rows away |
| `page:row(id)` | a row by its id |
| `page:remove()` | takes the page away |
| `page:open()` | opens RaceMenu on this page |
| `row:set(value, text)` | changes the row yourself, also while the menu is open. Your callback is not called. `text` is shown in place of the value |
| `row:update({ ... })` | changes `name`, `hint`, `off`, `min`, `max`, `options`, `value` or `text` |
| `row.value` | the value now |
| `RaceMenu.open("Hair")`, `RaceMenu.open("my_mod/main")`, `RaceMenu.open()` | opens the menu there |
| `RaceMenu.close(save)` | closes it. `false`: everything is undone |
| `RaceMenu.say("Text")` | a line on the screen |
| `RaceMenu.on("opened", f)`, `RaceMenu.on("closed", f)`, `RaceMenu.on("ready", f)` | `f` gets a table: `lead`, for opened `engine` and `outfits`, for closed `saved` |

Your callback gets the value, and a table with `how`, `old`, `lead`, `page`, `row` and for lists `option` (the text). `how` is `"change"`,
`"undo"`, `"redo"`, `"reset"` or `"discard"` (the player undid everything while closing). Do the same for all of them: put the value on.
A button's callback gets the text that was typed, or `""`.

## Rows

Every row has an `id`, which must be the only one of that name in your mod, and:

| Field | For | |
|---|---|---|
| `name`, `hint`, `group` | all | the hint shows below the list while the player is on the row |
| `value` | all but button | what it is now. For a list the number of the line, or its text |
| `base` | slider, switch, list | what Reset goes to |
| `min`, `max`, `step` | slider, bar | 0 to 1 if you leave them out. Without `step` one press is 4 % of the way |
| `percent`, `unit`, `decimals` | slider, bar | how the number is written |
| `low`, `high` | slider | words for its ends |
| `options` | list | the lines, at most 3000 |
| `rest` | list | `false`: only what is chosen counts. Resting on a line, leaving the list, and left and right tell you nothing; choosing the same line again does. No undo for it (0.22.0) |
| `confirm`, `ask` | button | asks "are you sure" first; asks for a text first |
| `text` | all | shown in place of the value |
| `off` | all | grey, and does nothing |
| `shot`, `behind` | all | what the camera shows on this row: `face`, `eyes`, `mouth`, `upper`, `chest`, `hips`, `legs`, `body`, `hands`, `feet`; from behind |
| `words` | all | more words that search finds it by |

## Pages below pages

```luau
local top = RaceMenu.page({ mod = "my_mod", page = "main", title = "My Mod" })
local wavy = RaceMenu.page({ mod = "my_mod", page = "wavy", title = "Wavy", under = top })
top:link("to_wavy", { name = "Wavy", to = wavy, text = "14 styles" })
top:show()
wavy:show()
```

Back goes one page up, to the row it came from. There can be more than one level. Search finds the rows of all of them, and `wavy:open()`
opens the menu there. Every page needs its own `show()`. The page on top can also stand on one of the menu's own pages
with `into` (0.20.1).

## Hair lists

```luau
local short = wavy:hair("short", { name = "Short", only = { "1A2B3C4D:5E6F7A8B" }, add = "Add more" }, function(style, on)
	-- on: it was put into the list, otherwise taken out
	save(style.key, on)
end)
short:update({ only = { ... } }) -- sets the list yourself; your callback is not called
```

The row opens the styles in `only`, from the menu's own list of hairstyles: with its names, pictures and favourites. Resting on one shows it on
the character; when the list closes, the engine puts back what was worn, also what your mod had put on. The first line, `add`, opens the
whole list, where a press puts a style in or takes it out, as many as the player likes. In the short list a press takes one out.

`only` holds `"ITEM:VARIANT"` or `"ITEM"`, in hex; at most 3000. `style` has `key` (that text), `name`, `item`, `variant` and `pieces`: every piece it puts on, each
with `item`, `variant` and `slot`, the hair and the bands that belong to it. A hair colour is never among them (0.20.3): the same hair in many colours is one line, and the player keeps the colour worn. The row counts its styles unless you give a `text`. These
choices are kept at once: undo, and "undo everything", leave them alone. With an older engine behind the menu the row says that it needs a newer one.

## A menu of your own

```luau
local main = RaceMenu.page({ mod = "my_mod", page = "main", title = "Scenes", menu = "My Mod", alone = true, view = "game", color = "9E4A66" })
main:list("scene", { name = "Scene", options = names, rest = false }, function(value) play(value) end)
main:show()
main:open()
```

With `alone = true` on every page of your mod, they are a menu of their own in RaceMenu's layout (0.22.0). They are never among RaceMenu's
pages, and while they are up they are the only ones; `page:open()`, or `racemenu.open` with `mod`, is the only way in. `menu` is the name on top, else
it is `mod`. Pages below pages, search, favourites and undo work as always.

Such a menu only draws and reads the buttons, which are kept from the game as always. There is no camera, no light and no animation,
the character is neither held nor protected, and it also opens in a vehicle or while a script has the character. That is `view = "game"`, the only view it has so far: say it, so that
your menu stays as it is should others come. `lead` and `into` mean nothing here, `lead` in the events is empty, and `hair` rows do not work.
`racemenu.opened` and `racemenu.closed` carry `mod` and `page` (the page that is up) for it, and neither for RaceMenu itself. With `sticks = "camera"` on a page (0.22.5) both sticks go past the menu: the game turns its own camera with the right one, a mod that asks XInput or
SDL for the gamepad's axes gets them, and only the D-pad moves in the menu. The character still does not walk, and buttons and triggers stay hidden. Circle closes it at once;
close it yourself with `racemenu.close`. It also closes when the character dies or your pages are removed. Opening it while RaceMenu is up does nothing.

## Good to know

- **RaceMenu keeps nothing for you.** Save your values yourself, for example in `vise.storage`, and give them back as `value`.
- **A slider calls you often**, up to once a frame while it is dragged. Do heavy work later.
- **A list calls you while the player looks through it**: resting on a line puts it on, going back calls you with the old value. If that is
  too heavy, wait for `closed`.
- What your mod sets with `row:set` is not the player's change, so "undo everything" leaves it alone.
- One page holds 300 rows. More than 17 tabs scroll, so prefer one page per mod, or `into`.
- An error in your callback goes to `vise.log` with "racemenu library:", and the menu goes on. A page or row that is wrong is refused with
  the reason in the same log.
- Add-ons cannot change the menu's own sliders, and the outfit pages of a body mod take no rows of others.

## Events

The library only sends and hears VISE events. A native plugin can do the same with `emit_event` and `subscribe_event`, payloads as JSON.
A script's event holds 4 KB in one text, a plugin's 16 KB; both hold 32 KB in all and 512 values.

To the menu:

| Event | Payload |
|---|---|
| `racemenu.hello` | `from`: any text of yours. The menu answers with `racemenu.ready` |
| `racemenu.page` | the page's fields and `rows`, a list of rows with `id`, `kind` (`slider`, `switch`, `list`, `button`, `bar`, `text`, `link`, `hair`) and the fields above; for `hair` the styles are in `options`, not `only`. `options` can be a list, or one text with a line for each. With `more = true` the rows are added to the page; without it they replace it |
| `racemenu.set` | `mod`, `row`, and any of `value`, `text`, `name`, `hint`, `off`, `min`, `max`, `options` (with `more = true`: added) |
| `racemenu.remove` | `mod`, and `page` for only that one |
| `racemenu.open` | `page`: `"Hair"` or `"my_mod/main"`; `mod` for the log |
| `racemenu.close` | `save` |
| `racemenu.say` | `text` |

From the menu:

| Event | Payload |
|---|---|
| `racemenu.ready` | `api`, `engine`, `open`, `to`: what `from` was. Comes without `to` when RaceMenu starts or is loaded again. Send your pages then |
| `racemenu.changed` | `mod`, `page`, `row`, `kind`, `value`, `old`, `option`, `how`, `lead`. For `hair`: `value` is true for put in, `style` its key, `option` its name, `pieces` as `ITEM:VARIANT:SLOT`, parted by commas |
| `racemenu.pressed` | `mod`, `page`, `row`, `text`, `lead` |
| `racemenu.opened` | `lead`, `engine` (`"alone"`, or `"body"` with a body mod), `outfits`; for a menu of a mod's own `mod` and `page` |
| `racemenu.closed` | `lead`, `saved`; for a menu of a mod's own `mod` and `page` |

Everybody hears every event, so look at `mod` first. The other `racemenu.` events (`state`, `list`, `look`, `said`, `cmd`, `pics`, `input`,
`move`, `pointer`) are between the menu and its engine and can change without notice.

```c
/* In a VISE plugin: a page with one switch. Send it when "racemenu.ready" comes. */
const char *json = "{\"mod\":\"my_plugin\",\"page\":\"main\",\"title\":\"My Plugin\","
                   "\"rows\":[{\"id\":\"on\",\"kind\":\"switch\",\"name\":\"Switched on\",\"value\":true}]}";
vise_str_view_t name = { "racemenu.page", 13 }, payload = { json, strlen(json) };
host->emit_event(host->ctx, name, payload, VISE_EVENT_EMIT_DEFERRED);
```

## Another engine behind the menu

The menu's own pages come from an engine: `racemenu_core.asi`, or a body mod in its place that knows more. Immersive Bodies is one: it brings
its clothes, physics and outfit pages by itself. An engine is a plugin that exports three functions:

```c
unsigned racemenu_version(void);                      /* 1, or 0 while it does not want to be used */
void racemenu_send(const unsigned char *line, size_t length);      /* a command of the menu: UTF-8, parted by tabs */
size_t racemenu_read(unsigned what, unsigned *seen, unsigned char *out, size_t room); /* 0 the page, 1 a list, 2 where the bones are */
```

The first engine with version 1 is taken. `crates/vi-body/src/wardrobe_studio/race_menu.rs` of Immersive Bodies is the example to follow; its `write_state`
writes the lines that `scripts/racemenu.luau` reads. `racemenu_core.asi` stands aside only for `vi_body.asi`.

## Animations to look at

Put one text file per mod in `scripts/racemenu/animations`; the format is in the README.md there. RaceMenu shows them under
Animation > Test and keeps in `tried.tsv` which ones played (0.21.0).
