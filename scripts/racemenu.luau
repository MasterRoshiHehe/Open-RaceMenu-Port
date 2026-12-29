--!strict
-- RaceMenu for Leonida 0.23.0: a character editor in the manner of Skyrim's RaceMenu, for Lucia and Jason. Other mods add
-- pages and rows of their own: docs/API.md.
--
-- Open it on foot from the phone (the RaceMenu app on the home screen) or with F12. Controller, keyboard and mouse all
-- work in it at any time, whatever the game itself is played with. What the sliders do is done by the engine:
-- racemenu_core.asi, or in its place the body mod, vi_body.asi, which brings its clothes, physics and outfit menu along.
-- racemenu.asi carries the commands to it. This script draws the menu and moves the camera.
--
-- Change a setting and save the file: VISE reloads the script at once.

local SETTINGS = {
	-- The keyboard key that opens it, by its Windows number (0x7B = F12). 0 switches it off.
	open_key = 0x7B,
	-- Hide the game's own display while the menu is open.
	hide_hud = true,
	-- Turn the camera the other way with the right stick.
	invert_turn = false,
	-- How fast a dragged mouse turns the camera, and how fast its pointer goes.
	mouse_turn = 1.0,
	-- At 1 the arrow is Windows' own pointer and goes as fast as on the desktop; at another speed the menu draws it.
	mouse_speed = 1.0,
	-- Making the pictures of the lists: a bigger number waits longer for each one, for when they show the one before.
	picture_wait = 1.0,
}

-- What the camera shows. at: the point it follows; up: metres above it; far: distance; fov: degrees from
-- top to bottom; tilt: how far above that point it stands, in radians.
type Shot = { at: string, up: number, far: number, fov: number, tilt: number }
local SHOTS: { [string]: Shot } = {
	face = { at = "head", up = 0.03, far = 1.25, fov = 24, tilt = 0 },
	eyes = { at = "head", up = 0.05, far = 1.10, fov = 17, tilt = 0 },
	mouth = { at = "head", up = -0.01, far = 1.10, fov = 17, tilt = 0 },
	upper = { at = "arms", up = 0.02, far = 2.00, fov = 32, tilt = 0 },
	chest = { at = "arms", up = -0.14, far = 1.70, fov = 28, tilt = 0 },
	hips = { at = "pelvis", up = 0.02, far = 1.90, fov = 30, tilt = 0 },
	legs = { at = "legs", up = 0.02, far = 2.60, fov = 32, tilt = 0 },
	body = { at = "middle", up = 0.04, far = 3.90, fov = 32, tilt = 0 },
	hands = { at = "rhand", up = 0.00, far = 1.20, fov = 22, tilt = 0.10 },
	feet = { at = "feet", up = 0.04, far = 1.50, fov = 26, tilt = 0.28 },
}
local SHOT_ROUND = { "face", "upper", "hips", "body", "feet" } -- R3 goes through these

-- The light at the camera, which shines the way you look: strength per step of L3, for LIGHT_FAR metres away.
local LIGHTS = { 0, 130, 300, 700 }
local LIGHT_NAMES = { "Off", "Soft", "Bright", "Very bright" }
local LIGHT_FAR = 1.7

local PI = math.pi

-- Game actions that must not happen while the menu is open.
local BLOCK: { number } = {
	0xAC4BD4F1, 0x4CF871D0, 0x0F39B3D4, 0x972F8D1E, 0x580C4473, -- wheel, phone, radar, character wheel, HUD special
	0xD9D0E1C0, 0x8FFC75D6, 0xCEFD9220, -- jump, sprint, enter vehicle
	0x07CE1E61, 0xF84FA74F, 0xB2F377E8, 0xE30CD707, -- attack, aim, melee, reload
	0xDE794E3E, 0xDB096B85, 0x06052D11, -- cover, duck, dive
	0x7DCA9C75, 0xB73BCA77, 0xF19BE385, 0x9469BE68, 0xCEE12B50, -- talk, context, context 2, draw weapon, ability
	0xD0842EDF, 0xF78D7337, 0x7F8D09B8, 0x9959A6F0, -- next/previous weapon, next camera, look behind
	0xF6BB7378, 0x424BD2D2, 0xFEFAB9B4, 0x63A0D258, 0x65D24C98, 0x22E0F7E7, 0x9785CE13, 0x889A626F,
	0x4D8FB4C1, 0xFDA83190, 0xA987235F, 0xD2047988, -- move, look
	0xD82E0BD2, 0x4A903C11, -- pause menu
}
local LOOK: { [number]: boolean } = { [0xA987235F] = true, [0xD2047988] = true } -- those of them that turn the game's camera

local function call(name: string, sig: string, ...: any): (boolean, any, any, any)
	return pcall(vise.native.call :: any, name, sig, ...)
end

local function log(text: string)
	vise.log("racemenu: " .. text)
end

-- The pages and rows of other mods. What it does is further down, under "Other mods".
local Addon = {
	API = 1,
	pages = {} :: { [string]: any }, -- by "mod/page"
	rows = {} :: { [string]: any }, -- by the id they have in the menu: "@mod/row"
	tabs = {} :: { any }, -- the pages that are tabs of the menu now, behind the engine's
	at = nil :: any, -- the page that is up, nil: one of the engine's
	news = false, -- something is new: `build` in the next tick
	core = { rows = {} :: { any }, tabs = {} :: { string }, undo = "", redo = "" }, -- what the engine said last
	undo = {} :: { any }, redo = {} :: { any }, -- every change in its order; of the engine's only that there was one
	ask = nil :: any, -- another mod wants the menu open, or shut
	saved = true, -- how the menu was closed
	lead = "", -- whom it was open for
	want = nil :: any, -- a list of hairstyles that the engine was asked for
	showing = false, -- the engine shows a hairstyle that is only looked at
	take = nil :: any,
	solo = nil :: any, -- another mod's menu of its own is up, or asked for: { mod, page }. The engine has no part in it
}

-- To the engine, or to the mod that a row belongs to.
local function send(line: string)
	if Addon.take(line) and (Addon.solo == nil or Addon.outside(line)) then
		vise.events.emit("racemenu.cmd", { c = line })
	end
end

local function pics_send(line: string)
	vise.events.emit("racemenu.pics.cmd", { c = line })
end

local function clamp(v: number, lo: number, hi: number): number
	return math.max(lo, math.min(hi, v))
end

-- The text without its last character. VISE's Luau has no utf8 library, so the bytes are looked at here:
-- 0x80 to 0xBF continue a character.
local function shorter(s: string): string
	local n = #s
	while n > 1 do
		local b = string.byte(s, n)
		if b < 0x80 or b > 0xBF then
			break
		end
		n -= 1
	end
	return string.sub(s, 1, n - 1)
end

-- What vi_body says ---------------------------------------------------------

type Row = {
	id: string,
	tab: number,
	heading: string,
	name: string,
	value: string,
	-- n number, o list, s step only, t switch, a button, f an outfit, p the page of the saved outfits, b a bar and i a text to read
	kind: string,
	flags: string,
	at: number,
	min: number,
	max: number,
	base: number,
	was: number,
	ends: string?, -- what the ends of a slider are, "least|most"
	top: boolean?, -- a favourite, listed above the headings
	addon: any, -- what another mod said about it, nil: it is the engine's
	part: string?, -- it leads to the rows with this heading, see Addon.in_parts
}
type Item = { y: number, h: number, heading: string?, row: Row? }

local kv: { [string]: string } = {}
local rows: { Row } = {}
local items: { Item } = {}
local items_h = 0
local tabs: { string } = {}
local look: { [string]: { number } } = {}

local ROW_H, HEAD_H = 41, 52

-- The outfit menu is these pages too: vi_body says which menu is up. It lies over the game's own wardrobe page.
local Outfit = {
	tests = {} :: { any }, tests_id = "", -- animations to look at: see Outfit.pick_move
	clip_long = {} :: { [string]: number }, -- seconds, of those that have a timer
	clip = nil :: any, -- the one that plays now
	tried = {} :: { [string]: string }, -- how each of them went
	GOOD = { 0.45, 0.85, 0.50 }, BAD = { 0.95, 0.42, 0.38 }, -- the colours for it
	cut_of = "", cut = 0, -- where the name of one is broken into two lines
	on = false,
	by_model = false, -- how the clothes of a list are grouped, see Outfit.sort
	camera = false, -- the player turned the view, so it is ours; before that the wardrobe's own camera stays
	turn = 0, -- L1 or R1 was pressed: the tab before or after this one
	l1 = 2, -- L1 is 0 up, 1 down, 2 down and used for something
	asked = "", -- the title of a list that is asked for from the options, not by its own row
	-- What the player rests on is shown on the character, as in the wardrobe. It is worn only when it is chosen.
	at = "", -- the row or line that the player is on
	rest = 0.0, -- for how long
	shown = "", -- what vi_body was last told to show
	quiet = false, -- it was just chosen: what is worn is shown until the player moves on
}

local function has(r: Row, flag: string): boolean
	return string.find(r.flags, flag, 1, true) ~= nil
end

-- What the character can do in front of the camera; racemenu.asi starts it. The dances are the game's own scenarios, by the
-- hash of their names (VISE's scenario list), with the clip of each for where a scenario does not start; "*" is her or him.
-- The gestures are clips of hers: everyday ones that bring a hand or an arm to her chest, measured on her body with the pose
-- of every clip (test/gesture-check), so that what her hands push can be seen.
type Move = { any }
local STAND, TALK = "ambient@scenarios@stand@%s@average@base", "gameplay@gestures@amb@female@%s@standing"
local ALL_MOVES: { Move } = {
	{ "Stand still", "still" },
	{ "Walk", "walk" },
	{ "Run", "run" },
	{ "Sprint", "sprint" },
	{ "Hip-Hop, easy", 0x24B4D1A8, "dance@hiphop@low@*" },
	{ "Hip-Hop", 0x2D4B22B4, "dance@hiphop@med@*" },
	{ "Hip-Hop, wild", 0xA9227024, "dance@hiphop@high@*" },
	{ "Latin, easy", 0x77B9DB1C, "dance@latin@low@*" },
	{ "Latin", 0x562CB17D, "dance@latin@med@*" },
	{ "Latin, wild", 0xC8C29E86, "dance@latin@high@*" },
	{ "Techno, easy", 0x431C74E2, "dance@techno@low@*" },
	{ "Techno", 0x7785B0CE, "dance@techno@med@*" },
	{ "Techno, wild", 0xAF92DD46, "dance@techno@high@*" },
	{ "Techno, hands up", 0xC3ED327F, "dance@techno@handsinair@high@*" },
	{ "Rock, easy", 0x34958448, "dance@rock@low@*" },
	{ "Rock", 0x6BDDE801, "dance@rock@med@*" },
	{ "Rock, wild", 0x7801796B, "dance@rock@high@*" },
	{ "Drunk dancing", 0x49BEC0A6, "dance@drunk@med@*" },
	{ "Stretch", 0x65591ABB, "stretch@*" },
	{ "Stretch the arms", 0xD9FB3C93, "stretch@arms@*" },
	{ "Arms crossed", 0, "armscrossed@*" },
	{ "Hand on her chest", 0, "neutral@shouter@karen", "k_neg_touchchest_frontmid_r_001" },
	{ "Hand on her chest, upset", 0, "street@aggro@s4s", "s4s_neg_touchchest_frontmid_r_001" },
	{ "Who, me?", 0, "common", "f_rel_pointself_frontmid_r_003" },
	{ "Not me!", 0, "common", "f_neg_pointself_frontmid_lr_001" },
	{ "Shrug, hands on her chest", 0, "neutral", "fnu_con_shrug_touchchest_lr_002" },
	{ "Taken aback", 0, "common@silent", "f_shock_lookaway_frontmid_r_001" },
	{ "Big laugh", 0, "neutral@shouter@karen", "k_neg_chuckle_frontmid_lr_001" },
	{ "Cheering", 0, "cheer@*" },
	{ "Worried", 0, "stressed@*" },
	{ "Not feeling well", 0, "ill@*" },
	{ "Looking something over", 0, "inspect@*" },
}
local MOVES = ALL_MOVES -- those of the lead: see set_lead_moves

local function set_lead_moves(lead: string)
	MOVES = {}
	for _, m in ipairs(ALL_MOVES) do
		if m[2] ~= 0 or lead == "Lucia" then
			table.insert(MOVES, m)
		end
	end
	for _, m in ipairs(Outfit.tests) do
		table.insert(MOVES, m)
	end
end

-- The group of the list that a move is in.
function Outfit.move_group(m: any): string
	return m.group or if type(m[2]) == "string" then "Moving" elseif m[4] then "Gestures"
		elseif string.sub(m[3], 1, 6) == "dance@" then "Dancing" else "Standing"
end

-- "still", or: scenario, dictionary, clip and the name for the log.
local function move_words(m: any, lead: string): string
	if type(m[2]) == "string" then
		return m[2]
	elseif m.kind == "clip" then
		local dict, clip = string.match(m.file, "^([^/]+)/(.+)$")
		return string.format("0x00000000 %08x %08x\t%s", vise.joaat(dict) % 4294967296, vise.joaat(clip) % 4294967296, m.file)
	elseif m.kind then
		return string.format(if m.kind == "face" then "face %08x\t%s" else "0x%08x\t%s", vise.joaat(m.file) % 4294967296, m.file)
	end
	local dict = if m[4] then string.format(TALK, m[3]) else string.format(STAND, (string.gsub(m[3], "%*", if lead == "Lucia" then "female_a" else "male_a")))
	return string.format("0x%08x %08x %08x\t%s", m[2], vise.joaat(dict) % 4294967296, vise.joaat(m[4] or "base") % 4294967296, m[1])
end
local MOVE_ROW = "move"
local LIGHT_ROW = "light"
local OWN_ROWS = { -- in the order they are put in, each above the last
	{ id = MOVE_ROW, name = "Animation", kind = "m", words = "body preview animation dance dancing walk walking run running stretch gesture arms crossed hand chest laugh" },
	{ id = LIGHT_ROW, name = "Light", kind = "l", words = "body preview light lamp dark night bright camera" },
}

-- The menu's own rows, which vi_body does not know: under the clothes in Body or on top of it, and where a search asks for them.
local function add_own_row(own: any, to: { Row }, now: { [string]: string })
	local at, tab = 0, 0
	if now.mode == "outfit" and own.id ~= MOVE_ROW then
		return
	end
	if (now.find or "") ~= "" then
		for w in string.gmatch(string.lower(now.find), "%S+") do
			if not string.find(own.words, w, 1, true) then
				return
			end
		end
	else
		local alone = now.engine == "alone" -- no clothes there: they open the page
		for i, r in ipairs(to) do
			if r.heading == "Clothes" and r.addon == nil then
				at, tab = i, r.tab
			elseif alone and r.addon == nil and Addon.core.tabs[r.tab + 1] == "Body" then
				tab = r.tab
				alone = false
				at = -1
			end
		end
		if at == 0 then
			return
		end
		at = math.max(at, 0)
	end
	table.insert(to, at + 1, { id = own.id, tab = tab, heading = "Preview", name = own.name, value = "", kind = own.kind, flags = "",
		at = 0, min = 0, max = 0, base = 0, was = 0 })
end

-- Favourites: in VISE's storage (scripts/.data/racemenu.json), a list of names for each list of the menu. Names, because
-- numbers change with the mod and with the game.
local Fav = {
	kept = {} :: { [string]: { string } },
	place = "", -- the page that `top` was made for
	top = {} :: { [string]: boolean }, -- its favourites when it came up; what is marked later moves up the next time
	MOST = 300, -- in one list
}

function Fav.list(list: string): { string }
	local names = Fav.kept[list]
	if names == nil then
		names = {}
		local ok, saved = pcall(vise.storage.get, "racemenu.fav." .. list)
		if ok and type(saved) == "table" then
			for _, name in ipairs(saved :: any) do
				if type(name) == "string" then
					table.insert(names, name)
				end
			end
		end
		Fav.kept[list] = names
	end
	return names
end

function Fav.has(list: string, name: string): boolean
	return table.find(Fav.list(list), name) ~= nil
end

function Fav.row(r: Row): string
	return r.heading .. "/" .. r.name
end

-- The page's favourites above everything else.
function Fav.first(all: { Row }, now: { [string]: string }): { Row }
	local place = (now.mode or "") .. "/" .. (if Addon.at then Addon.at.key else now.tab or "") .. "/" .. (Addon.part or "") .. "/" .. (now.page or "") .. "/" .. (now.find or "")
	if place ~= Fav.place then
		Fav.place, Fav.top = place, {}
		for _, name in ipairs(Fav.list("rows")) do
			Fav.top[name] = true
		end
	end
	local top, rest = {}, {}
	for _, r in ipairs(all) do
		r.top = Fav.top[Fav.row(r)] == true and (now.order or "") == "" -- a page with an order of the player's own keeps it
		table.insert(if r.top then top else rest, r)
	end
	return table.move(rest, 1, #rest, #top + 1, top)
end

function Addon.read_state(text: string)
	local new_kv: { [string]: string } = {}
	local new_rows: { Row } = {}
	for line in string.gmatch(text, "[^\n]+") do
		local f = string.split(line, "\t")
		if f[1] == "r" and #f >= 8 then
			local function num(i: number): number
				return tonumber(f[i] or "") or 0
			end
			local value = f[6]
			if string.match(value, "^%+0[ %%]") then
				value = "0"
			elseif value == "ON" or value == "OFF" then
				value = if value == "ON" then "On" else "Off"
			end
			table.insert(new_rows, {
				id = f[2], tab = num(3), heading = f[4], name = f[5], value = value, kind = f[7], flags = f[8],
				at = num(9), min = num(10), max = num(11), base = num(12), was = num(13), ends = f[14],
			})
		elseif #f >= 2 then
			new_kv[f[1]] = f[2]
		end
	end
	if Addon.solo then -- nothing of the engine's is in it
		new_kv = { open = new_kv.open or "0", notice = new_kv.notice or "", engine = new_kv.engine or kv.engine or "", find = Addon.solo.find }
		new_rows = {}
	end
	Outfit.on = new_kv.mode == "outfit"
	ROW_H = if Outfit.on then 50 else 41
	kv = new_kv
	local core = Addon.core
	core.rows, core.undo, core.redo = new_rows, kv.undo or "", kv.redo or ""
	core.tabs = if Addon.solo then {} elseif kv.tabs then string.split(kv.tabs, "|") else core.tabs
	Addon.build()
end

-- The long pages. Each of their headings is a page to go into.
Addon.PARTS = { Body = true, Skin = true, Workout = true }

-- Of a long page: what is on the heading that the player went into, or a row for each heading. Favourites, what is worn
-- while looking, the page's own heading and a heading with one row stay as they are.
function Addon.in_parts(all: { Row }): { Row }
	if (kv.find or "") ~= "" then
		return all
	end
	local tab = Addon.core.tabs[(tonumber(kv.tab or "") or 0) + 1] or ""
	if Outfit.on or Addon.solo or Addon.at or not Addon.PARTS[tab] then
		Addon.part = nil
		return all
	end
	local of: { [string]: { Row } }, order = {}, {}
	for _, r in ipairs(all) do
		if of[r.heading] == nil then
			of[r.heading] = {}
			table.insert(order, r.heading)
		end
		table.insert(of[r.heading], r)
	end
	if Addon.part and of[Addon.part] then
		return of[Addon.part]
	end
	Addon.part = nil
	local top, parts, last, n = {}, {}, {}, 0
	for _, r in ipairs(all) do
		if r.top then
			table.insert(top, r)
		end
	end
	for _, heading in ipairs(order) do
		local list = of[heading]
		local plain = heading == "Preview" or heading == "Clothes" or heading == tab
		if plain or #list == 1 then
			for _, r in ipairs(list) do
				if not r.top then
					table.insert(if plain then top else last, r)
				end
			end
			continue
		end
		local changed = 0
		for _, r in ipairs(list) do
			changed += if has(r, "c") then 1 else 0
		end
		n += 1
		table.insert(parts, { id = "part:" .. heading, tab = list[1].tab, heading = "Pages", name = heading, part = heading,
			value = if changed > 0 then changed .. " changed" else "", kind = "p", flags = "", at = 0, min = 0, max = 0, base = 0, was = 0 })
	end
	if n < 2 then
		return all
	end
	table.move(parts, 1, #parts, #top + 1, top)
	return table.move(last, 1, #last, #top + 1, top)
end

-- The page from what the engine and the other mods have said.
function Addon.build()
	Addon.news = false
	local all = Addon.merge()
	for _, own in ipairs(OWN_ROWS) do
		if Addon.solo == nil and (Addon.at == nil or (kv.find or "") ~= "") then
			add_own_row(own, all, kv)
		end
	end
	rows = Addon.in_parts(Fav.first(all, kv))
	items = {}
	local y, last = 0, ""
	-- The wardrobe's own pages have no headings.
	local plain = if (kv.find or "") ~= "" then ""
		elseif not Outfit.on then (if rows[1] and rows[1].top then "" else Addon.part or "")
		elseif (kv.page or "") ~= "" then kv.page else tabs[(tonumber(kv.tab) or 0) + 1] or ""
	for _, r in ipairs(rows) do
		local heading = if r.top then "Favourites" elseif r.heading == plain then "" else r.heading
		if heading == "" then
			last = ""
		elseif heading ~= last then
			last = heading
			table.insert(items, { y = y, h = HEAD_H, heading = last })
			y += HEAD_H
		end
		table.insert(items, { y = y, h = ROW_H, row = r })
		y += ROW_H
	end
	items_h = y
end

-- The menu ------------------------------------------------------------------

type Option = { label: string, run: () -> (), now: string? }
type Dialog = { title: string, text: string, options: { Option }, sel: number, back: () -> () }
type Picker = { id: string, name: string, numbers: { number }, names: { string }, sel: number, on: number, start: number, rest: number,
	put: ((number) -> ())?, -- nil: vi_body does it
	key: string, -- where its pictures are kept, "" for a list that gets none
	marks: { string }, -- the name of each line's picture
	pics: { [string]: Pic }, have: number, asked: number, -- asked: until when to wait for them before drawing
	find: string, show: { number }, -- the lines that the search leaves
	kinds: { string }, kind: { number }, only: number, -- what the lines can be, what each is (0: neither), what is shown (0: all)
	calm: boolean?, -- only what is chosen counts, not what the player rests on
	quiet: boolean, -- the line was chosen by a search, not by the player: it is not put on yet
	-- The groups of the wardrobe: a line can be a group (`in_group`: the one it is in), and the page shows what is in `way`.
	size: { number }, -- of a piece's name: how much of it is the model, the rest is the colour
	raw: any, -- the list as vi_body has sent it, before it was sorted by model
	models: any, -- sorted by model: the pieces of each group
	tree: boolean, outfits: boolean, groups: { [number]: string }, in_group: { string }, way: string, trail: { string },
	hair: any, -- a list of hairstyles of another mod, see Addon.hairs
	from: any, -- the list below this one
	moves: { any }?, -- the animations: what each line is
	unfit: { [number]: boolean } } -- found not to fit while the pictures were made
type Pic = { file: string, col: number, row: number, cols: number, rows: number }
-- Pictures being made: vi_body puts on one line after the other, racemenu.asi takes the picture.
type Make = { list: { number }, i: number, t: number, step: string, settle: number, shot: string, high: number, least: number, most: number,
	made: number, missed: number, unfit: number, row: number, began: number, reply: string }
type Keys = { title: string, text: string, row: number, col: number, shift: boolean, live: boolean,
	inline: boolean, -- typed into the search field with a real keyboard, and the page below goes on
	change: ((string) -> ())?,
	done: (string) -> (), back: () -> () }

local ui = {
	open = false,
	asked = 0.0, -- when "open" was sent, 0 = not waiting
	tab = 0,
	sel = {} :: { [string]: string }, -- the row that was chosen, per tab
	at = {} :: { [string]: number }, -- and its place
	focus = "",
	scroll = 0.0,
	ping = 0.0,
	check = 0.0,
	dialog = nil :: Dialog?,
	pick = nil :: Picker?,
	make = nil :: Make?,
	keys = nil :: Keys?,
	want_list = "",
	toast = "",
	toast_until = 0.0,
	notice = "",
	block_until = 0.0,
	pad = true, -- the last button came from a controller
	shot = nil :: string?, -- chosen with R3, until the category changes
	light = 1,
	move = 1, -- what the character does, a line of MOVES
	mouse = false, -- the pointer is shown: the mouse was used last
	loose = false, -- the list was moved with the wheel or its bar and does not follow the chosen row
	grab = 0.0, -- where on its handle the scroll bar was taken
	free = false, -- the sticks are for the camera behind the menu, which is not this menu's
	drawn = false, -- the open menu has been on the screen
	undrawn = 0.0, -- seconds since it was last drawn
	draw_error = "", -- why the last drawing failed
	w = 1920.0,
	h = 1080.0,
}

local function say(text: string)
	if text ~= "" then
		ui.toast = text
		ui.toast_until = vise.time.clock() + 4.5
	end
end

-- Marks a line of a list as a favourite, or takes the mark away.
function Fav.flip(list: string, name: string, label: string)
	local names = Fav.list(list)
	local at = table.find(names, name)
	if at then
		table.remove(names, at)
	elseif #names >= Fav.MOST then
		say("This list has " .. Fav.MOST .. " favourites already.")
		return
	else
		table.insert(names, name)
	end
	local ok, saved = pcall(vise.storage.set, "racemenu.fav." .. list, names)
	if not ok or saved == false then
		log("favourites not saved: " .. tostring(saved))
		say("The favourite could not be saved. It is gone after a restart.")
	else
		say(label .. (if at then " is no favourite any more." else " is a favourite. It is on top when the list opens again."))
	end
end

local function sel_key(): string
	return if (kv.find or "") ~= "" then "find" elseif Outfit.on and (kv.page or "") ~= "" then "page"
		elseif Addon.sub() or (Addon.solo and Addon.at) then Addon.at.key
		elseif Addon.part then ui.tab .. "/" .. Addon.part else tostring(ui.tab)
end

-- The chosen row and its place among `rows`.
local function chosen(): (Row?, number)
	local key = sel_key()
	local id = ui.sel[key]
	for i, r in ipairs(rows) do
		if r.id == id then
			ui.at[key] = i
			return r, i
		end
	end
	-- A piece that was taken off has left the list of what is worn: the next one takes its place.
	if Outfit.on and key ~= "find" and key ~= "page" and string.sub(id or "", 1, 1) == "w" then
		for i = math.min(ui.at[key] or 0, #rows), 1, -1 do
			if string.sub(rows[i].id, 1, 1) == "w" then
				return rows[i], i
			end
		end
	end
	return rows[1], if #rows > 0 then 1 else 0
end

-- A box, or the keyboard on the screen, is over the page.
local function covered(): boolean
	return ui.dialog ~= nil or (ui.keys ~= nil and not ui.keys.inline)
end

local function choose_row(i: number)
	local r = rows[i]
	if r then
		ui.sel[sel_key()] = r.id
	end
end

-- Buttons -------------------------------------------------------------------

type Bind = { pad: { string }, keys: { number }, letters: { number }? }
local BINDS: { [string]: Bind } = {
	up = { pad = { "DPAD_UP" }, keys = { 0x26 } },
	down = { pad = { "DPAD_DOWN" }, keys = { 0x28 } },
	left = { pad = { "DPAD_LEFT" }, keys = { 0x25 } },
	right = { pad = { "DPAD_RIGHT" }, keys = { 0x27 } },
	accept = { pad = { "A" }, keys = { 0x0D } },
	back = { pad = { "B" }, keys = { 0x1B } },
	reset = { pad = { "X" }, keys = {}, letters = { 0x52 } }, -- R
	undo = { pad = { "Y" }, keys = {}, letters = { 0x5A } }, -- Z
	redo = { pad = { "RB" }, keys = {}, letters = { 0x59 } }, -- Y
	prev = { pad = { "LT" }, keys = {}, letters = { 0x51 } }, -- Q
	next = { pad = { "RT" }, keys = {}, letters = { 0x45 } }, -- E
	light = { pad = { "L3" }, keys = {}, letters = { 0x54 } }, -- T
	shot = { pad = { "R3" }, keys = {}, letters = { 0x56 } }, -- V
	find = { pad = { "VIEW", "TOUCHPAD" }, keys = {}, letters = { 0x46 } }, -- F
	save = { pad = { "START" }, keys = { 0x09 } }, -- Tab
	star = { pad = {}, keys = {}, letters = { 0x47 } }, -- G; on the controller L1 + the button of "accept"
	bare = { pad = {}, keys = {}, letters = { 0x4E } }, -- N; on the controller L1 + the button of "reset"
	move = { pad = {}, keys = {}, letters = { 0x4D } }, -- M; on the controller L1 + the button of "undo"
	capitals = { pad = { "LB" }, keys = {} },
	rub = { pad = {}, keys = { 0x08 } }, -- Backspace
}

-- Mouse and keyboard, from racemenu.asi while the menu is open: it keeps them from the game, and VISE does not see them then.
local mouse = {
	x = 0.0, -- in the menu's units
	y = 0.0,
	px = 0.5, -- in parts of the window
	py = 0.5,
	down = 0, -- buttons: 1 left, 2 right, 4 middle
	was = 0,
	wheel = 0,
	dx = 0.0,
	dy = 0.0,
	turning = false, -- a drag that began beside the panel turns the camera
	keys = {} :: { [number]: boolean },
	new_keys = {} :: { [number]: boolean }, -- pressed since the last tick
	asked = nil :: string?, -- the button whose hint was clicked
	real = false, -- Windows shows the arrow, so it is not drawn
	asked_real = false, -- racemenu.asi was asked for that
}

local function key_down(k: number): boolean
	return mouse.keys[k] == true or mouse.new_keys[k] == true or vise.input.is_key_down(k)
end
local function key_hit(k: number): boolean
	return mouse.new_keys[k] == true or vise.input.just_pressed(k)
end
local function bit(set: number, one: number): boolean
	return bit32.band(set, one) ~= 0
end

-- The controller comes from racemenu.asi too: while the menu is open every other mod, and VISE, sees one that nobody touches.
local pad = { on = false, buttons = 0, new = 0, axes = {} :: { [string]: number } }
local PAD_BITS: { [string]: number } = {
	DPAD_UP = 0x1, DPAD_DOWN = 0x2, DPAD_LEFT = 0x4, DPAD_RIGHT = 0x8, START = 0x10, VIEW = 0x20, L3 = 0x40, R3 = 0x80,
	LB = 0x100, RB = 0x200, A = 0x1000, B = 0x2000, X = 0x4000, Y = 0x8000, LT = 0x10000, RT = 0x20000, TOUCHPAD = 0x80000,
}
local function pad_down(name: string): boolean
	if pad.on then
		return bit(bit32.bor(pad.buttons, pad.new), PAD_BITS[name] or 0)
	end
	return vise.input.pad_is_down(name :: any)
end
local function pad_axis(name: string): number
	if pad.on then
		return pad.axes[name] or 0
	end
	return vise.input.pad_axis(name :: any)
end

vise.events.on("racemenu.input", function(payload: any)
	if type(payload) ~= "table" or not ui.open then
		return
	end
	local keys: { [number]: boolean } = {}
	for k in string.gmatch(tostring(payload.k or ""), "%d+") do
		local n = tonumber(k) :: number
		keys[n] = true
		if not mouse.keys[n] then
			mouse.new_keys[n] = true
		end
	end
	mouse.keys = keys
	local buttons = tonumber(payload.p) or -1
	pad.on = buttons >= 0
	if pad.on then
		pad.new = bit32.bor(pad.new, bit32.band(buttons, bit32.bnot(pad.buttons))) -- a short press is not lost
		pad.buttons = buttons
		local a = string.split(tostring(payload.a or ""), " ")
		for i, name in ipairs({ "LX", "LY", "RX", "RY" }) do
			pad.axes[name] = tonumber(a[i] or "") or 0
		end
	end
	mouse.down = tonumber(payload.b) or 0
	mouse.wheel += tonumber(payload.w) or 0
	local x, y = tonumber(payload.x), tonumber(payload.y)
	if x and y and (payload.m == 1 or mouse.down ~= 0) then
		if not ui.mouse then
			mouse.x, mouse.y = x * ui.w * 1080 / ui.h, y * 1080
		end
		mouse.dx += tonumber(payload.dx) or 0
		mouse.dy += tonumber(payload.dy) or 0
		mouse.px, mouse.py = x, y
		ui.mouse, ui.pad = true, false
	end
	mouse.real = payload.c == 1
end)

-- Windows' own pointer, in the menu's shape, is as quick as the mouse; what is drawn here is as late as the picture.
local function ask_pointer()
	local want = ui.open and ui.mouse and ui.make == nil and SETTINGS.mouse_speed == 1
	if want ~= mouse.asked_real then
		mouse.asked_real = want
		vise.events.emit("racemenu.pointer", { c = if want then "1" else "0" })
	end
end

local held: { [string]: number } = {} -- seconds since the press; below 0: was down before this page came up

local function is_down(name: string, b: Bind, letters: boolean): (boolean, boolean)
	for _, p in ipairs(b.pad) do
		if pad_down(p) then
			return true, true
		end
	end
	if not ui.free and (name == "up" or name == "down" or name == "left" or name == "right") then
		local x, y = pad_axis("LX"), pad_axis("LY")
		local flat = math.abs(x) > math.abs(y)
		local v = if name == "up" then y elseif name == "down" then -y elseif name == "right" then x else -x
		if v > 0.6 and flat == (name == "left" or name == "right") then
			return true, true
		end
	end
	for _, k in ipairs(b.keys) do
		if key_down(k) then
			return true, false
		end
	end
	if letters and b.letters then
		for _, k in ipairs(b.letters) do
			if key_down(k) then
				return true, false
			end
		end
	end
	return false, false
end

local hits: { [string]: boolean } = {} -- pressed in this tick

-- L1 and R1 go through the outfit menu's tabs, as in the wardrobe. L1 is also held for other things, so it counts when it
-- is let go and nothing else was done. From inside a list they do the same: L2 and R2 are for its pages.
function Outfit.shoulders()
	Outfit.turn = 0
	if not Outfit.on or ui.make or ui.keys or ui.dialog then
		Outfit.l1 = 2
		return
	end
	local list = ui.pick ~= nil
	if hits.redo and ui.pad then
		hits.redo, Outfit.turn = false, 1
	elseif list and not ui.pad and (hits.prev or hits.next) then
		Outfit.turn = if hits.next then 1 else -1
	end
	if pad_down("LB") then
		Outfit.l1 = if Outfit.l1 == 0 then 1 else Outfit.l1
		for name, hit in pairs(hits) do
			if hit and name ~= "capitals" then
				Outfit.l1 = 2
			end
		end
		if math.abs(pad_axis("RX")) > 0.3 or math.abs(pad_axis("RY")) > 0.3 then
			Outfit.l1 = 2
		end
	else
		if Outfit.l1 == 1 then
			Outfit.turn = -1
		end
		Outfit.l1 = 0
	end
	if Outfit.turn ~= 0 and not list then
		hits.prev, hits.next = Outfit.turn < 0, Outfit.turn > 0
	end
end

local function read_buttons(dt: number)
	local letters = ui.keys == nil
	for name, b in pairs(BINDS) do
		local down, pad = is_down(name, b, letters)
		local t = held[name]
		hits[name] = false
		if not down then
			held[name] = nil
		elseif t == nil then
			held[name] = 0
			hits[name] = true
			ui.pad = pad
			ui.loose = false
			if pad then
				ui.mouse = false
			end
		elseif t >= 0 then
			held[name] = t + dt
		end
	end
	local asked = mouse.asked
	if asked then
		mouse.asked = nil
		hits[asked] = true
	end
	Outfit.shoulders()
	if pad_down("LB") and ui.keys == nil then
		if hits.reset then
			hits.reset, hits.bare = false, true
		elseif hits.undo then
			hits.undo, hits.move = false, true
		elseif hits.accept and ui.dialog == nil then
			hits.accept, hits.star = false, true
		end
	end
end

-- A new page is up: what is still held down counts only after it was let go.
local function fresh_buttons()
	for name, b in pairs(BINDS) do
		held[name] = if held[name] ~= nil or is_down(name, b, true) then -1 else nil
		hits[name] = false
	end
end

local since_repeat: { [string]: number } = {}
-- Pressed, or held and due again: after `wait` seconds, then every `every`.
local function pressed(name: string, every: number, dt: number): boolean
	if hits[name] then
		since_repeat[name] = 0
		return true
	end
	local t = held[name]
	if t == nil or t < 0.38 then
		return false
	end
	local s = (since_repeat[name] or 0) + dt
	if s >= every then
		since_repeat[name] = s % every
		return true
	end
	since_repeat[name] = s
	return false
end

-- Walls: how far the camera can go from her towards where it wants to be, as in Better Shower ----

local hit_bufs = { buffer.create(4), buffer.create(16), buffer.create(16), buffer.create(16) }

local function wall_at(ped: any, sx: number, sy: number, sz: number, ex: number, ey: number, ez: number): number?
	-- Map (1) and objects (16); things without collision (4) do not count.
	local ok, h = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32",
		sx, sy, sz, ex, ey, ez, 17, ped, 4)
	if not ok or type(h) ~= "number" or h <= 0 then
		return nil
	end
	local hit, at = hit_bufs[1], hit_bufs[2]
	buffer.writei32(hit, 0, 0)
	local got, status = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32",
		math.floor(h), hit, at, hit_bufs[3], hit_bufs[4], false)
	if not got or status ~= 2 or buffer.readi32(hit, 0) == 0 then
		return nil
	end
	local x, y, z = buffer.readf32(at, 0) - sx, buffer.readf32(at, 4) - sy, buffer.readf32(at, 8) - sz
	local far = math.sqrt(x * x + y * y + z * z)
	return if far > 0.05 and far < 1000 then far else nil
end

-- Scene: camera, light, the character stands still ----------------------------

type View = { x: number, y: number, z: number, far: number, fov: number, yaw: number, tilt: number }
local scene = {
	on = false,
	ped = nil :: any,
	cam = nil :: any,
	old_cam = nil :: any, -- eases out, then goes
	old_until = 0.0,
	yaw = 0.0,
	zoom = 1.0,
	lift = 0.0,
	turned = false, -- the yaw is on the character's back because of the row
	shown = "",
	now = nil :: View?,
	reach = nil :: number?, -- metres from her to the camera, less than wanted before a wall
	heading = 0.0,
	other = nil :: number?, -- the way somebody else stands whom the camera looks at
	no_cam = false,
	held = false, -- the character is kept in place and the game's display hidden
	placed = false, -- the player put the camera where it is, so changing pages leaves it there
	was = nil :: { shown: string, turned: boolean, yaw: number, zoom: number, lift: number }?, -- before pictures were made
}

local function stop_scene(at_once: boolean)
	if not scene.on then
		return
	end
	scene.on = false
	if scene.held and scene.ped ~= nil and vise.native.handle_valid(scene.ped) then
		call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", scene.ped, false)
	end
	if scene.held and SETTINGS.hide_hud then
		call("0xE51744387071BD00", "b->", true)
	end
	if scene.cam ~= nil then
		call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, not at_once, 350, true, false, 0)
		if at_once then
			call("CAMERA::SET_CAM_ACTIVE", "i32,b->", scene.cam, false)
			call("CAMERA::DESTROY_CAM", "i32,b->", scene.cam, false)
		else
			scene.old_cam = scene.cam
			scene.old_until = vise.time.clock() + 0.6
		end
		scene.cam = nil
	end
	scene.now, scene.reach = nil, nil
end

local function drop_old_cam()
	if scene.old_cam ~= nil then
		call("CAMERA::SET_CAM_ACTIVE", "i32,b->", scene.old_cam, false)
		call("CAMERA::DESTROY_CAM", "i32,b->", scene.old_cam, false)
		scene.old_cam = nil
	end
end

-- Keeps the character in place and hides the game's display. The wardrobe does both itself.
local function hold_scene()
	scene.held = true
	call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", scene.ped, true)
	if SETTINGS.hide_hud then
		call("0xE51744387071BD00", "b->", false)
	end
end

local function face_scene()
	local ok_h, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", scene.ped)
	scene.heading = if ok_h and type(h) == "number" then h else 0
end

local function start_scene()
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if not ok or not vise.native.handle_valid(ped) then
		return
	end
	drop_old_cam()
	scene.on = true
	scene.ped = ped
	scene.now = nil
	scene.no_cam = false
	scene.yaw, scene.zoom, scene.lift, scene.turned, scene.shown = 0.35, 1, 0, false, ""
	scene.other, scene.placed, scene.was, scene.held = nil, false, nil, false
	if not Outfit.on or kv.away == "1" then
		hold_scene()
	end
	face_scene()
end

-- Whether the camera goes to what is chosen. In the outfit menu only between its first tab, the outfits, and its last,
-- what is worn: there are the clothes. In RaceMenu until the player has moved the camera.
local function scene_follows(r: Row?): boolean
	if Outfit.on then
		local tab = if r then r.tab else ui.tab
		return tab > 0 and tab < #tabs - 1
	end
	return not scene.placed
end

-- The point a shot follows. A bone that is missing falls back to the middle of the body.
local function anchor(name: string): (number?, number, number)
	local function mean(a: string, b: string): { number }?
		local p, q = look[a], look[b]
		if p and q then
			return { (p[1] + q[1]) / 2, (p[2] + q[2]) / 2, (p[3] + q[3]) / 2 }
		end
		return p or q
	end
	local body = look.body
	if not body then
		return nil, 0, 0
	end
	local feet = mean("lfoot", "rfoot")
	local p: { number }? = nil
	local up = 0
	if name == "arms" then
		p, up = mean("larm", "rarm"), 0.45
	elseif name == "feet" then
		p, up = feet, -0.9
	elseif name == "legs" then
		p, up = if feet and look.pelvis then { look.pelvis[1], look.pelvis[2], (look.pelvis[3] + feet[3]) / 2 } else nil, -0.45
	elseif name == "middle" then
		p, up = if feet and look.head
			then { body[1], body[2], (look.head[3] + 0.12 + feet[3]) / 2 }
			else nil, -0.05
	else
		p, up = look[name], if name == "head" then 0.65 else 0
	end
	if p then
		return p[1], p[2], p[3]
	end
	return body[1], body[2], body[3] + up
end

-- What to show for a row, and whether from behind.
local function shot_for(r: Row?): (string, boolean)
	local tab = tabs[(if r then r.tab else ui.tab) + 1] or ""
	local name = if r then string.lower(r.name) else ""
	local heading = if r then r.part or r.heading else ""
	local by = if r then r.addon else Addon.at
	if by then
		return by.shot, by.behind
	end
	local function is(...: string): boolean
		for _, w in ipairs({ ... }) do
			if string.find(name, w, 1, true) then
				return true
			end
		end
		return false
	end
	if Outfit.on then
		if r and (r.kind == "n" or string.find(r.id, "^[hbnu]%x")) then
			return "chest", false
		elseif tab == "Tops" then
			return "upper", false
		elseif tab == "Bottoms" then
			return "legs", false
		elseif tab == "Footwear" or is("sock", "anklet") then
			return "feet", false
		elseif is("mask", "hat", "cap", "beanie", "glasses", "earring", "head", "hair", "neck") then
			return "face", false
		elseif is("glove", "ring", "watch", "bracelet", "nail") then
			return "hands", false
		end
		return "body", false
	elseif tab == "Head" or tab == "Face" or tab == "Hair" or tab == "Piercings" then
		return "face", false
	elseif tab == "Eyes" then
		return "eyes", false
	elseif tab == "Mouth" then
		return "mouth", false
	elseif tab == "Makeup" then
		if is("toe") then
			return "feet", false
		elseif is("nail") then
			return "hands", false
		end
		return "face", false
	elseif tab == "Body" or tab == "Skin" then
		if is("butt", "glute") then
			return "hips", true
		elseif is("back", "lat") and heading == "Shoulders and Back" then
			return "upper", true
		elseif heading == "Chest" or is("breast", "chest") then
			return "chest", false
		elseif heading == "Waist" or heading == "Hips and Butt" or heading == "Anatomy" or is("pubic") then
			return "hips", false
		elseif heading == "Legs" or is("leg") then
			return "legs", false
		elseif heading == "Shoulders and Back" or heading == "Arms" or is("arm") then
			return "upper", false
		end
		return "body", false
	elseif tab == "Tattoos" then
		if is("head", "neck", "face") then
			return "face", false
		elseif is("hand") then
			return "hands", false
		elseif is("back") then
			return "upper", true
		elseif is("leg") then
			return "legs", false
		end
		return "upper", false
	elseif tab == "Presets" and heading == "Face Preset" then
		return "face", false
	elseif tab == "Character" and is("face", "hair", "head") then
		return "face", false
	end
	return "body", false
end

local function near_angle(a: number, to: number): number
	return to + (a - to + PI) % (2 * PI) - PI
end

local function run_scene(dt: number)
	if not scene.on then
		return
	end
	-- The right stick turns and zooms; with L1 held it moves up and down.
	local make = ui.make
	local rx, ry = pad_axis("RX"), pad_axis("RY")
	local l1 = pad_down("LB")
	if make then
		rx, ry = 0, 0 -- every picture from the same place
	elseif ui.keys == nil then
		local function key(plus: number, minus: number): number
			return (if key_down(plus) then 1 else 0) - (if key_down(minus) then 1 else 0)
		end
		rx += key(0x44, 0x41) -- D, A
		ry += key(0x57, 0x53) -- W, S
		l1 = l1 or key_down(0x10)
	end
	if rx ~= 0 then
		scene.yaw += (if SETTINGS.invert_turn then -rx else rx) * dt * 2.4
	end
	if ry ~= 0 then
		if l1 then
			scene.lift = clamp(scene.lift + ry * dt * 0.6, -0.9, 0.9)
		else
			scene.zoom = clamp(scene.zoom * math.exp(-ry * dt * 1.1), 0.45, 1.9)
		end
	end

	if mouse.turning then
		-- Once across the screen is a full turn.
		scene.yaw += (if SETTINGS.invert_turn then mouse.dx else -mouse.dx) * 2 * PI * SETTINGS.mouse_turn
		scene.lift = clamp(scene.lift + mouse.dy * 1.6, -0.9, 0.9)
	end

	if rx ~= 0 or ry ~= 0 or mouse.turning or ui.shot then
		scene.placed = true
	end
	if make and scene.was == nil then
		scene.was = { shown = scene.shown, turned = scene.turned, yaw = scene.yaw, zoom = scene.zoom, lift = scene.lift }
	elseif make == nil and scene.was then
		local was = scene.was
		scene.shown, scene.turned, scene.yaw, scene.zoom, scene.lift = was.shown, was.turned, was.yaw, was.zoom, was.lift
		scene.was = nil
	end

	local r = chosen()
	local name, behind = if scene.shown ~= "" then scene.shown else "body", scene.turned
	if scene_follows(r) then
		name, behind = shot_for(r)
	end
	if ui.shot then
		name, behind = ui.shot, scene.turned
	end
	if make then
		name, behind = make.shot, false
	end
	if name ~= scene.shown then
		scene.shown = name
		scene.lift = 0
		scene.zoom = 1
	end
	if behind ~= scene.turned then
		scene.turned = behind
		scene.yaw = if behind then PI - 0.35 else 0.35
	end

	if make then
		scene.yaw, scene.zoom, scene.lift = 0.3, 1, 0
	end
	local shot = SHOTS[name]
	local x, y, z = anchor(shot.at)
	if x == nil then
		return -- vi_body has not said yet where the character is
	end
	z += shot.up + scene.lift
	local far = shot.far * scene.zoom
	local n: View = scene.now or { x = x, y = y, z = z, far = far, fov = shot.fov, yaw = scene.yaw, tilt = shot.tilt }
	if scene.now == nil then
		scene.now = n
	else
		local k = 1 - math.exp(-dt * 6)
		n.x += (x - n.x) * k
		n.y += (y - n.y) * k
		n.z += (z - n.z) * k
		n.far += (far - n.far) * k
		n.fov += (shot.fov - n.fov) * k
		n.tilt += (shot.tilt - n.tilt) * k
		n.yaw = near_angle(n.yaw, scene.yaw)
		n.yaw += (scene.yaw - n.yaw) * (1 - math.exp(-dt * 9))
	end

	-- The camera stands in front of the character and looks back. The panel covers the left part of the
	-- screen, so it stands a little to the side: the character is then in the middle of what is left.
	if look.other == nil then
		scene.other = nil
	elseif scene.other == nil and look.larm and look.rarm then
		-- From the left shoulder to the right one, and a quarter turn from there: the way she faces.
		scene.other = math.atan2(look.rarm[2] - look.larm[2], look.rarm[1] - look.larm[1])
	end
	local a = (scene.other or scene.heading) + n.yaw
	local fx, fy = -math.sin(a), math.cos(a)
	local yaw = a + PI
	local sx, sy = math.cos(yaw), math.sin(yaw)
	local covered = clamp(660 * (ui.h / 1080) / ui.w, 0, 0.6)
	local side = covered * n.far * math.tan(math.rad(n.fov) / 2) * (ui.w / ui.h)
	local flat = n.far * math.cos(n.tilt)
	local cx = n.x + fx * flat - sx * side
	local cy = n.y + fy * flat - sy * side
	local cz = n.z + n.far * math.sin(n.tilt)

	-- Not through a wall: one ray to the camera and four to the corners around it. It comes in at once and goes
	-- back out at 2.8 m a second.
	local dx, dy, dz = cx - n.x, cy - n.y, cz - n.z
	local want = math.sqrt(dx * dx + dy * dy + dz * dz)
	if want > 0.01 then
		local k = (want + 0.14) / want
		local ex, ey, ez = n.x + dx * k, n.y + dy * k, n.z + dz * k
		local free = want
		for _, o in { { 0, 0, 0 }, { sx, sy, 0 }, { -sx, -sy, 0 }, { 0, 0, 1 }, { 0, 0, -1 } } do
			local hit = wall_at(scene.ped, n.x, n.y, n.z, ex + o[1] * 0.08, ey + o[2] * 0.08, ez + o[3] * 0.08)
			if hit then
				free = math.min(free, math.max(hit - 0.14, math.min(0.3, want)))
			end
		end
		local reach = scene.reach
		reach = if reach == nil or free <= reach then free else math.min(free, reach + 2.8 * dt)
		scene.reach = reach
		cx, cy, cz = n.x + dx * reach / want, n.y + dy * reach / want, n.z + dz * reach / want
	end

	if scene.cam == nil then
		local ok, cam = call("CAMERA::CREATE_CAMERA_WITH_PARAMS", "u32,v3,v3,f32,b,i32->i32",
			vise.joaat("DEFAULT_SCRIPTED_CAMERA"), cx, cy, cz, -n.tilt, 0, yaw, n.fov, true, 2)
		if not ok or type(cam) ~= "number" or cam <= 0 then
			if not scene.no_cam then
				scene.no_cam = true -- say it once
				log("the camera could not be made: " .. tostring(cam))
			end
			return
		end
		scene.cam = cam
		call("CAMERA::SET_CAM_ACTIVE", "i32,b->", cam, true)
		call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, true, 350, true, false, 0)
	else
		-- The last argument marks the camera as changed by force (bits 4 and 8 of its flags). VISE's own free
		-- camera leaves it off; set on every frame it may well count as a cut, and the picture never settles.
		call("CAMERA::SET_CAM_COORD", "i32,v3,b->", scene.cam, cx, cy, cz, false)
		call("CAMERA::SET_CAM_ROT", "i32,v3,i32,b->", scene.cam, -n.tilt, 0, yaw, 2, false)
		call("CAMERA::SET_CAM_FOV", "i32,f32->", scene.cam, n.fov)
	end

	local strength = LIGHTS[if make then math.max(2, ui.light) else ui.light] or 0
	if strength > 0 then
		-- Just above the camera. It gets weaker with the square of the way, so it is as much stronger further away.
		local k = clamp(n.far / LIGHT_FAR, 0.6, 3)
		call("0xF206D80B2D261FB3", "v3,i32,i32,i32,f32,f32->", cx, cy, cz + 0.15, 255, 244, 232, n.far + 5.3, strength * k * k)
	end
end

-- Where the menu may open ------------------------------------------------------

local skating = false
vise.events.on("skate.state", function(payload: any)
	skating = type(payload) == "table" and payload.on == true
end)

-- nil: fine. Otherwise why not, or "" where nothing needs to be said.
-- PLAYER::IS_PLAYER_CONTROL_ON is no check for this: under that name Leonida has "is this button prompt valid".
local function why_not(): string?
	local ok, me = call("PLAYER::PLAYER_PED_ID", "->h")
	if not ok or not vise.native.handle_valid(me) then
		return "The character is not there yet."
	end
	local ok_dead, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", me)
	if ok_dead and dead == true then
		return "Not while the character is down."
	end
	if Addon.solo and ui.open then
		return nil -- a scene may go black for a moment
	end
	local ok_fade, fade = call("CAMERA::IS_SCREEN_FADED_OUT", "->b")
	if ok_fade and fade == true then
		return "Not while the screen is black."
	end
	if Addon.solo then
		return nil
	elseif skating then
		return "Put the board away first."
	end
	local ok_v, car = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", me, false)
	if ok_v and car == true then
		return "Get out of the vehicle first."
	end
	return nil
end

-- Opening and closing -------------------------------------------------------

local function on_open()
	ui.open = true
	ui.asked = 0
	ui.toast_until = 0
	ui.dialog, ui.pick, ui.keys, ui.make = nil, nil, nil, nil
	ui.tab = tonumber(kv.tab or "") or 0
	ui.focus, ui.scroll, ui.shot, ui.check, ui.want_list = "", 0, nil, 0, ""
	Addon.from_part = nil
	ui.mouse, ui.loose = false, false
	mouse.down, mouse.was, mouse.wheel, mouse.keys, mouse.new_keys = 0, 0, 0, {}, {}
	mouse.turning, mouse.asked, mouse.real, mouse.asked_real = false, nil, false, false
	pad.on, pad.buttons, pad.new, pad.axes = false, 0, 0, {}
	ui.move, ui.free = 1, false
	set_lead_moves(kv.lead or "")
	Outfit.camera, Outfit.asked = false, ""
	fresh_buttons()
	-- The camera waits for the first picture of the menu (see tick).
	ui.drawn, ui.undrawn, ui.draw_error = false, 0, ""
	log((if Outfit.on then "outfits open for " else "open for ") .. (kv.lead or "?"))
	Addon.opened()
end

-- RaceMenu became the wardrobe menu, or the other way round, without closing. The camera, the light, the animation and
-- the pointer go on.
local function on_switch()
	if ui.make then
		pcall(pics_send, "end")
	end
	ui.dialog, ui.pick, ui.keys, ui.make = nil, nil, nil, nil
	ui.tab = tonumber(kv.tab or "") or 0
	ui.focus, ui.scroll, ui.shot, ui.want_list = "", 0, nil, ""
	ui.sel = {}
	Outfit.asked, Fav.place, Addon.at, Addon.part = "", "", nil, nil
	Addon.build()
	fresh_buttons()
	if scene.on then
		scene.placed = true -- it stays where it is
		if not scene.held and not Outfit.on then
			-- The wardrobe has let go of her, and with it of every camera.
			hold_scene()
			face_scene()
			if scene.cam ~= nil then
				call("CAMERA::SET_CAM_ACTIVE", "i32,b->", scene.cam, true)
				call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, false, 0, true, false, 0)
			end
		end
	end
	log(if Outfit.on then "on to the outfits" else "on to RaceMenu")
end

local function on_close()
	if not ui.open then
		return
	end
	ui.open = false
	Fav.place, Addon.part = "", nil
	if ui.make then
		ui.make = nil
		pcall(pics_send, "end")
	end
	ui.dialog, ui.pick, ui.keys = nil, nil, nil
	ui.block_until = vise.time.clock() + 0.5
	pad.on = false
	stop_scene(false)
	log("closed")
	local solo = Addon.solo
	Addon.tell("closed", { lead = Addon.lead, saved = Addon.saved, mod = if solo then solo.mod else nil,
		page = if solo and Addon.at then Addon.at.id else nil })
	Addon.solo = nil
end

-- Something failed: everything goes back to the game, and the log says why.
local function give_up(why: string, told: string)
	log("closed because of an error: " .. string.sub(why, 1, 200))
	pcall(send, "close\tsave")
	on_close()
	say(told)
end

-- Texts longer than one event come in parts.
local parts: { [string]: { n: number, got: { string } } } = {}
local function whole(name: string, p: any): string?
	if type(p) ~= "table" or type(p.t) ~= "string" then
		return nil
	end
	local n, i, of = tonumber(p.n) or 0, tonumber(p.i) or 1, tonumber(p.of) or 1
	if of == 1 then
		return p.t
	end
	local q = parts[name]
	if q == nil or q.n ~= n or i == 1 then
		q = { n = n, got = {} }
		parts[name] = q
	end
	if #q.got ~= i - 1 then
		return nil -- one was lost; the next change brings everything again
	end
	table.insert(q.got, p.t)
	return if i == of then table.concat(q.got) else nil
end

vise.events.on("racemenu.state", function(payload: any)
	local text = whole("state", payload)
	if text == nil then
		return
	end
	local was = Outfit.on
	Addon.read_state(text)
	if ui.open and kv.open == "1" and Outfit.on ~= was then
		on_switch()
	end
	local number, note = string.match(kv.notice or "", "^(%d+) ?(.*)$")
	if kv.open == "1" then
		if not ui.open then
			on_open()
		elseif number ~= ui.notice then
			if ui.make then
				ui.make.step = "stop" -- the body mod does not do it, and says why
			end
			say(note or "")
		end
	else
		if ui.open then
			on_close()
			if number ~= ui.notice then
				say(note or "")
			end
		elseif ui.asked > 0 then
			ui.asked, Addon.solo = 0, nil
			say(note or "")
			log("not opened: " .. (note or ""))
		end
	end
	ui.notice = number or ""
end)

vise.events.on("racemenu.said", function(payload: any)
	if ui.open and type(payload) == "table" and type(payload.t) == "string" then
		say(payload.t)
	end
end)

vise.events.on("racemenu.look", function(payload: any)
	local text = whole("look", payload)
	if text == nil then
		return
	end
	local new: { [string]: { number } } = {}
	for line in string.gmatch(text, "[^\n]+") do
		local f = string.split(line, "\t")
		local x, y, z = tonumber(f[2] or ""), tonumber(f[3] or ""), tonumber(f[4] or "")
		if x and y and z then
			new[f[1]] = { x, y, z }
		end
	end
	look = new
end)

local function new_picker(id: string, name: string): Picker
	return { id = id, name = name, numbers = {}, names = {}, sel = 1, on = 1, start = 1, rest = 0,
		key = "", marks = {}, pics = {}, have = 0, asked = 0, find = "", show = {}, kinds = {}, kind = {}, only = 0, unfit = {}, quiet = false,
		size = {}, tree = false, outfits = false, groups = {}, in_group = {}, way = "", trail = {} }
end

-- Whether pictures can be made of the list. Not of clothes: there are thousands, and each is worn at a touch.
function Fav.pictured(p: Picker): boolean
	return p.key ~= "" and not Outfit.on
end

function Fav.of(p: Picker, i: number): (string, string)
	return if p.key ~= "" then p.key else p.name, if (p.marks[i] or "") ~= "" then p.marks[i] else p.names[i]
end

function Fav.flip_line(p: Picker, i: number)
	local list, name = Fav.of(p, i)
	Fav.flip(list, name, p.names[i])
end

-- Leaves the lines that have every word of the text, and are of the chosen kind; the favourites come first.
local function search_in(p: Picker, text: string)
	p.find, p.show = text, {}
	local starred: { [string]: boolean } = {}
	for _, name in ipairs(Fav.list((Fav.of(p, 1)))) do
		starred[name] = true
	end
	local rest = {}
	local more = p.hair and p.numbers[1] == Addon.MORE
	local words = string.split(string.lower(text), " ")
	-- Without a search the page has the groups and the pieces of the group it is in.
	local tree = p.tree or next(p.groups) ~= nil
	local by_group = tree and text == "" and p.only == 0
	for i, name in ipairs(p.names) do
		if more and i == 1 then
			continue
		elseif tree and (by_group or p.groups[i]) then
			if by_group and p.in_group[i] == p.way then
				table.insert(if p.groups[i] == nil and starred[select(2, Fav.of(p, i))] then p.show else rest, i)
			end
			continue
		end
		local low = string.lower(name .. " " .. (p.kinds[p.kind[i]] or "") .. " " .. (if p.moves then p.moves[i].file or "" else ""))
		if p.moves == nil and (string.find(low, "-", 1, true) or string.find(low, ".", 1, true) or string.find(low, "'", 1, true)) then
			low ..= " " .. string.gsub(low, "[%-%.']", " ") -- "bae luxe" finds Bae-Luxe
		end
		local _, mark = Fav.of(p, i)
		local star = starred[mark] == true
		local all = (p.only == 0 or p.kind[i] == p.only or (star and p.only > #p.kinds)) and not p.unfit[i]
		for _, w in ipairs(words) do
			all = all and string.find(low, w, 1, true) ~= nil
		end
		if all then
			table.insert(if star then p.show else rest, i)
		end
	end
	if by_group and p.models and p.way == "" then
		table.sort(rest, function(a: number, b: number): boolean
			local x, y = string.lower(p.names[a]), string.lower(p.names[b])
			return if x ~= y then x < y else a < b
		end)
	end
	table.move(rest, 1, #rest, #p.show + 1, p.show)
	if more and text == "" and p.only == 0 then
		table.insert(p.show, 1, 1)
	end
	if #p.show > 0 and table.find(p.show, p.sel) == nil then
		p.sel = p.show[1]
	end
	p.rest = 0
	p.quiet = ui.keys ~= nil
	ui.loose = false
end

-- Whether a piece or a ready-made outfit is on, by its number in the game.
function Outfit.worn(mark: string): boolean
	return mark ~= "" and string.find(kv.worn or "", string.sub(mark, 1, 8), 1, true) ~= nil
end

-- Goes to a group of the list. A group that has nothing but one other group in it is passed over.
function Outfit.enter(p: Picker, way: string, from: string?)
	while true do
		local only: string?, n = nil, 0
		for i, inside in ipairs(p.in_group) do
			if inside == way then
				n += 1
				only = p.groups[i]
			end
		end
		if n ~= 1 or only == nil then
			break
		end
		way = only
	end
	p.way = way
	search_in(p, "")
	p.sel = p.show[1] or 1
	for _, i in ipairs(p.show) do
		local group = p.groups[i]
		if group and from and (from == group or string.sub(from, 1, #group + 1) == group .. ">") then
			p.sel = i
			return
		end
	end
	for _, i in ipairs(p.show) do
		if p.tree and p.groups[i] == nil and Outfit.worn(p.marks[i]) then
			p.sel = i
			return
		end
	end
end

-- How much of a piece's name is its model: "Crop Cami" of "Crop Cami, Light Gray".
function Outfit.model(p: Picker, i: number): number
	local name = p.names[i]
	local size = p.size[i] or 0
	return if size > 0 then size else (string.find(name, ", ", 1, true) or #name + 1) - 1
end

-- By model: the groups are the models that she has in more than one colour. Else those of the game's wardrobe.
function Outfit.sort(p: Picker)
	local raw = p.raw or { kinds = p.kinds, kind = table.clone(p.kind), n = #p.names }
	p.raw = raw
	for i = #p.names, raw.n + 1, -1 do -- the lines of the groups before
		p.names[i], p.numbers[i], p.marks[i] = nil :: any, nil :: any, nil :: any
	end
	p.kinds, p.kind, p.groups, p.in_group, p.trail, p.only, p.models = raw.kinds, table.clone(raw.kind), {}, {}, {}, 0, nil
	if not Outfit.by_model or p.hair or p.outfits then
		return
	end
	p.kinds, p.models = {}, {}
	local all: { [string]: { number } }, order = {}, {}
	for i, name in ipairs(p.names) do
		local model = string.gsub(string.sub(name, 1, Outfit.model(p, i)), ">", " ")
		if all[model] == nil then
			all[model] = {}
			table.insert(order, model)
		end
		table.insert(all[model], i)
	end
	for _, model in ipairs(order) do
		if #all[model] > 1 then
			table.insert(p.kinds, model)
			p.models[model] = all[model]
		end
		for _, i in ipairs(all[model]) do
			p.kind[i] = if #all[model] > 1 then #p.kinds else 0
		end
	end
end

-- Of a model: the colour that is worn, if one is.
function Outfit.worn_of(p: Picker, group: string): number?
	if p.raw.worn_was ~= kv.worn then
		local on = {}
		for _, item in ipairs(string.split(kv.worn or "", " ")) do
			on[item] = true
		end
		p.raw.worn_was, p.raw.on = kv.worn, {}
		for i = 1, p.raw.n do
			if on[string.sub(p.marks[i], 1, 8)] and p.in_group[i] then
				p.raw.on[p.in_group[i]] = i
			end
		end
	end
	return p.raw.on[group]
end

-- What a line of the list is called: on the page of a model its colours.
function Outfit.line(p: Picker, i: number): string
	local name = p.names[i]
	if p.models and p.way ~= "" and p.find == "" and p.only == 0 and p.groups[i] == nil then
		local rest = string.gsub(string.sub(name, Outfit.model(p, i) + 1), "^, ", "")
		return if rest ~= "" then rest else name
	end
	return name
end

-- Gives the list a line for each of its groups. vi_body names a group with the way to it: "Denim>Default".
-- The list of hairstyles to add has groups too, but is no tree of the wardrobe.
function Outfit.plant(p: Picker)
	local known: { [string]: boolean } = {}
	Outfit.sort(p)
	local n = #p.names
	p.tree = p.hair == nil
	local used: { [string]: boolean } = {} -- a group that has nothing the player owns is left out, as in the wardrobe
	for i = 1, n do
		p.in_group[i] = p.kinds[p.kind[i]] or ""
		used[p.in_group[i]] = true
	end
	for _, kind in ipairs(p.kinds) do
		local way = ""
		for _, part in ipairs(if used[kind] then string.split(kind, ">") else {}) do
			local inside = way
			way = if way == "" then part else way .. ">" .. part
			if not known[way] then
				known[way] = true
				n += 1
				p.names[n], p.numbers[n], p.marks[n], p.kind[n] = part, 0, "", 0
				p.groups[n], p.in_group[n] = way, inside
			end
		end
	end
	local worn: string? = nil
	for i, mark in ipairs(p.marks) do
		if p.tree and worn == nil and p.groups[i] == nil and Outfit.worn(mark) then
			worn = p.in_group[i]
		end
	end
	Outfit.enter(p, "", worn)
end

vise.events.on("racemenu.list", function(payload: any)
	local text = whole("list", payload)
	if text == nil or text == "" or not ui.open then
		return
	end
	if Addon.want then
		Addon.hair_list(text)
		return
	end
	local id, current, key, kinds = string.match(text, "^([^\t\n]+)\t(%d+)\t?([^\t\n]*)\t?([^\n]*)")
	local r: Row? = chosen()
	if id == nil or id ~= ui.want_list or r == nil or (r.id ~= id and not (Outfit.on and Outfit.asked ~= "")) then
		return
	end
	ui.want_list = ""
	local p = new_picker(id, if Outfit.asked ~= "" then Outfit.asked else r.name)
	Outfit.asked = ""
	p.key = key or ""
	p.kinds = if (kinds or "") ~= "" then string.split(kinds :: string, "|") else {}
	local first, twice = true, {} :: { [string]: number }
	for line in string.gmatch(text, "[^\n]+") do
		if first then
			first = false
		else
			local n, name, kind, item, size = string.match(line, "^(%d+)\t([^\t]*)\t?(%d*)\t?(%x*)\t?(%d*)$")
			if n then
				table.insert(p.size, tonumber(size or "") or 0)
				table.insert(p.kind, tonumber(kind or "") or 0)
				table.insert(p.numbers, tonumber(n) :: number)
				table.insert(p.names, name or "")
				-- A body preset is listed with the places it is used in; its picture does not depend on them.
				local mark = if (item or "") ~= "" then item :: string else name or "" -- clothes by what they are
				if string.find(p.key, "%.PresetCycle$") then
					mark = string.gsub(mark, " %([^()]*%)$", "")
				end
				local times = (twice[mark] or 0) + 1
				twice[mark] = times
				table.insert(p.marks, if times > 1 then mark .. " #" .. times else mark)
				if n == current then
					p.sel = #p.names
				end
			end
		end
	end
	if #p.names > 0 then
		p.on, p.start = p.sel, p.sel
		if Outfit.on and string.sub(id, 1, 1) == "c" then
			p.outfits = r.tab == 0
			Outfit.plant(p)
		else
			search_in(p, "")
		end
		if Fav.pictured(p) then
			p.asked = vise.time.clock() + 0.12
			pics_send("index\t" .. p.key)
		end
		ui.pick = p
		fresh_buttons()
	end
end)

-- What racemenu.asi says about the pictures.
vise.events.on("racemenu.pics", function(payload: any)
	local text = whole("pics", payload)
	if text == nil then
		return
	end
	local p, m = ui.pick, ui.make
	local f = string.split(string.match(text, "^[^\n]*") or "", "\t")
	if f[1] == "index" and p and f[2] == p.key then
		p.pics, p.have, p.asked = {}, 0, 0
		for line in string.gmatch(text, "[^\n]+") do
			local q = string.split(line, "\t")
			if #q == 6 then
				p.pics[q[1]] = { file = "racemenu/previews/" .. q[2], col = tonumber(q[3]) or 0, row = tonumber(q[4]) or 0,
					cols = tonumber(q[5]) or 1, rows = tonumber(q[6]) or 1 }
			end
		end
		for _, mark in ipairs(p.marks) do
			p.have += if p.pics[mark] then 1 else 0
		end
		ui.loose = false
	elseif f[1] == "took" and p and m and f[2] == p.key and f[3] == p.marks[m.list[m.i]] then
		m.reply = f[4] or ""
	elseif f[1] == "ended" and p and p.key ~= "" then
		pics_send("index\t" .. p.key)
	end
end)

-- Pages ---------------------------------------------------------------------

-- A search shows what it finds with every letter.
local function typed(k: Keys, before: string)
	if k.live and k.text ~= before then
		if k.change then
			k.change(k.text)
		else
			send("find\t" .. k.text)
		end
	end
end

local KEYBOARD = {
	{ "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" },
	{ "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P" },
	{ "A", "S", "D", "F", "G", "H", "J", "K", "L", "'" },
	{ "Z", "X", "C", "V", "B", "N", "M", "-", "_", "." },
	{ "Shift", "Space", "Delete", "Done" },
}

local function ask_text(title: string, start: string, live: boolean, done: (string) -> (), back: () -> (), change: ((string) -> ())?, inline: boolean?)
	ui.keys = { title = title, text = start, row = 2, col = 1, shift = not inline, live = live, inline = inline == true, done = done, back = back, change = change }
	fresh_buttons()
end

local function ask(title: string, text: string, options: { Option }, sel: number)
	local function back()
		ui.dialog = nil
	end
	ui.dialog = { title = title, text = text, options = options, sel = sel, back = back }
	fresh_buttons()
end

local function nothing() end

-- Other mods ------------------------------------------------------------------
-- They speak with VISE events: docs/API.md, and scripts/lib/racemenu.luau for scripts that would rather call functions.
-- An event can come while the menu is in the middle of something, so its words are only kept, and shown from the next
-- tick on. Nothing here may raise an error: VISE drops a listener that did.

local KINDS: { [string]: string } = { slider = "n", switch = "t", list = "o", button = "a", bar = "b", text = "i", link = "a", hair = "a" }

function Addon.tell(what: string, payload: { [string]: any })
	local ok, err = pcall(vise.events.emit, "racemenu." .. what, payload)
	if not ok then
		log(what .. " was not sent: " .. string.sub(tostring(err), 1, 120))
	end
end

function Addon.ready(to: any?)
	Addon.tell("ready", { api = Addon.API, engine = kv.engine or "", open = ui.open, to = to })
end

-- Text of another mod: one line, not endless.
function Addon.line(v: any, most: number): string
	if type(v) ~= "string" and type(v) ~= "number" then
		return ""
	end
	return string.sub((string.gsub(tostring(v), "[%c]+", " ")), 1, most)
end

function Addon.is_name(v: any): boolean
	return type(v) == "string" and #v <= 64 and string.match(v, "^[%w_%-%.]+$") ~= nil
end

function Addon.number(v: any): number?
	return if type(v) == "number" and v == v and math.abs(v) < 1e9 then v else nil
end

function Addon.still(r: Row): boolean
	return r.kind == "b" or r.kind == "i"
end

-- What the mod gave, as this row can have it. nil: it cannot.
function Addon.fit(a: any, v: any): any
	if a.kind == "t" then
		return if type(v) == "boolean" then v elseif type(v) == "number" then v ~= 0 else nil
	elseif a.kind == "i" then
		return Addon.line(v, 200)
	elseif a.kind == "o" then
		local n = if type(v) == "string" then table.find(a.options, v) else Addon.number(v)
		return if n then math.clamp(math.floor(n), 1, math.max(1, #a.options)) else nil
	elseif a.kind == "n" or a.kind == "b" then
		local n = Addon.number(v)
		if n == nil then
			return nil
		elseif a.step and a.kind == "n" then
			n = a.min + math.floor((n - a.min) / a.step + 0.5) * a.step
		end
		return clamp(n, a.min, a.max)
	end
	return nil
end

function Addon.shown(a: any): string
	if a.text then
		return a.text
	elseif a.what == "hair" then
		return if #a.options == 1 then "1 style" else #a.options .. " styles"
	elseif a.kind == "t" then
		return if a.value then "On" else "Off"
	elseif a.kind == "o" then
		return a.options[a.value] or ""
	elseif a.kind == "i" then
		return a.value
	elseif a.kind == "n" or a.kind == "b" then
		if a.percent then
			return string.format("%.0f%%", a.value * 100)
		end
		return string.format("%." .. a.decimals .. "f", a.value) .. a.unit
	end
	return ""
end

function Addon.options(v: any): { string }
	local list = if type(v) == "string" then string.split(v, "\n") else v
	local out = {}
	if type(list) == "table" then
		for _, name in ipairs(list :: any) do
			if #out < 3000 then
				table.insert(out, Addon.line(name, 80))
			end
		end
	end
	return out
end

-- A row as the mod described it, or why it is none.
function Addon.row(page: any, p: any): (any, string?)
	if type(p) ~= "table" or not Addon.is_name(p.id) then
		return nil, "it needs an id of letters, digits, _ - and ."
	end
	local kind = KINDS[p.kind]
	if kind == nil then
		return nil, p.id .. ": its kind is slider, switch, list, button, bar, text, link or hair"
	end
	local a: any = {
		id = "@" .. page.mod .. "/" .. p.id, row = p.id, mod = page.mod, page = page, kind = kind, what = p.kind,
		name = Addon.line(p.name or p.id, 60), group = Addon.line(p.group, 40), hint = Addon.line(p.hint, 200),
		words = string.lower(Addon.line(p.words, 200)), ends = nil,
		shot = if SHOTS[p.shot] then p.shot else page.shot, behind = if type(p.behind) == "boolean" then p.behind else page.behind,
		min = Addon.number(p.min) or 0, max = Addon.number(p.max) or 1, step = nil, options = Addon.options(p.options),
		percent = p.percent == true, unit = Addon.line(p.unit, 12), text = nil, off = p.off == true, ask = p.ask == true,
		confirm = p.confirm == true, decimals = 2, calm = p.kind == "list" and p.rest == false,
	}
	if (kind == "n" or kind == "b") and a.max <= a.min then
		return nil, p.id .. ": max must be more than min"
	end
	if p.kind == "link" then
		a.to = Addon.line(p.to, 130)
	elseif p.kind == "hair" then
		a.add, a.options = Addon.line(p.add or "Add more", 40), Addon.styles(a.options)
		a.shot = if SHOTS[p.shot] then p.shot else "face"
	end
	local step = Addon.number(p.step)
	if step and step > 0 then
		a.step = step
	end
	a.decimals = math.clamp(math.floor(Addon.number(p.decimals) or (if step and step % 1 == 0 and a.min % 1 == 0 then 0 else 2)), 0, 5)
	if type(p.low) == "string" and type(p.high) == "string" then
		a.ends = string.gsub(Addon.line(p.low, 20), "|", "/") .. "|" .. string.gsub(Addon.line(p.high, 20), "|", "/")
	end
	a.base = Addon.fit(a, p.base)
	a.value = Addon.fit(a, p.value)
	if a.value == nil then
		a.value = if a.base ~= nil then a.base elseif kind == "t" then false elseif kind == "o" then 1 elseif kind == "i" then "" else a.min
	end
	if p.text ~= nil then
		a.text = Addon.line(p.text, 40)
	end
	local before = Addon.rows[a.id]
	a.was = if ui.open and before and before.kind == kind and before.was ~= before.value then before.was else a.value
	return a, nil
end

function Addon.forget(page: any)
	for _, a in ipairs(page.rows) do
		if Addon.rows[a.id] == a then
			Addon.rows[a.id] = nil
		end
	end
	page.rows = {}
end

-- racemenu.page: a page, or more rows for it.
function Addon.on_page(p: any)
	if type(p) ~= "table" or not Addon.is_name(p.mod) or not Addon.is_name(p.page) then
		log("a page was refused: it needs mod and page, of letters, digits, _ - and .")
		return
	end
	local key = p.mod .. "/" .. p.page
	local page = Addon.pages[key]
	if p.more == true then
		if page == nil then
			log("page " .. key .. ": more rows, but there is no such page")
			return
		end
	else
		local rows_before = if page then page.rows else {}
		page = page or {}
		page.rows = {}
		page.key, page.mod, page.id = key, p.mod, p.page
		page.title = Addon.line(p.title or p.page, 24)
		page.icon = Addon.line(p.icon, 120)
		page.order = Addon.number(p.order) or 100
		page.lead = if p.lead == "Lucia" or p.lead == "Jason" then p.lead else ""
		page.into = string.lower(Addon.line(p.into, 24))
		page.under = if p.under ~= key then Addon.line(p.under, 130) else ""
		page.note = Addon.line(p.note, 200)
		page.shot = if SHOTS[p.shot] then p.shot else "body"
		page.behind = p.behind == true
		page.alone = p.alone == true
		if page.alone then
			page.into, page.lead = "", "" -- there are no pages of the menu's own, and nobody it is open for
		end
		page.menu = Addon.line(p.menu, 24)
		page.sticks = if p.sticks == "camera" then p.sticks else ""
		page.color = if type(p.color) == "string" then string.match(p.color, "^#?(%x%x%x%x%x%x)$") else nil
		page.from = Addon.line(p.from, 64) -- the running copy of the script, where the library sent it
		page.old = {} -- a row that is on the page again stays what it was when the menu opened
		for _, a in ipairs(rows_before) do
			page.old[a.id] = a
		end
		Addon.pages[key] = page
	end
	for i, one in ipairs(if type(p.rows) == "table" then p.rows else {}) do
		local a, why = Addon.row(page, one)
		if a and Addon.rows[a.id] and Addon.rows[a.id] ~= page.old[a.id] then
			a, why = nil, a.row .. ": the mod has a row of that id already"
		elseif a and #page.rows >= 300 then
			a, why = nil, a.row .. ": 300 rows are the most"
		end
		if a then
			Addon.rows[a.id] = a
			page.old[a.id] = nil
			table.insert(page.rows, a)
		else
			log(string.format("page %s, row %d was refused. %s", key, i, why or ""))
		end
	end
	Addon.news = true
end

-- Rows that a page had before it was sent again, and that did not come back.
function Addon.sweep()
	for _, page in pairs(Addon.pages) do
		for id, a: any in pairs(page.old) do
			if Addon.rows[id] == a then
				Addon.rows[id] = nil
			end
		end
		page.old = {}
	end
end

-- racemenu.set: the mod itself changes a row. It is told nothing about it.
function Addon.on_set(p: any)
	local a = if type(p) == "table" then Addon.rows["@" .. tostring(p.mod) .. "/" .. tostring(p.row)] else nil
	if a == nil then
		log("set: there is no row " .. (if type(p) == "table" then Addon.line(p.mod, 64) .. "/" .. Addon.line(p.row, 64) else "?"))
		return
	end
	if p.min ~= nil or p.max ~= nil then
		local lo, hi = Addon.number(p.min) or a.min, Addon.number(p.max) or a.max
		if hi > lo then
			a.min, a.max = lo, hi
		end
	end
	if p.options ~= nil then
		local more = Addon.options(p.options)
		if a.what == "hair" then
			more = Addon.styles(more)
		end
		a.options = if p.more == true then table.move(more, 1, #more, #a.options + 1, a.options) else more
	end
	if p.name ~= nil then
		a.name = Addon.line(p.name, 60)
	end
	if p.hint ~= nil then
		a.hint = Addon.line(p.hint, 200)
	end
	if type(p.off) == "boolean" then
		a.off = p.off
	end
	if p.value ~= nil then
		local v = Addon.fit(a, p.value)
		if v ~= nil then
			if a.was == a.value then -- the player has not changed it, so there is nothing to go back to
				a.was = v
			end
			a.value, a.text = v, nil
		end
	end
	if p.text ~= nil then
		a.text = if p.text == "" then nil else Addon.line(p.text, 40)
	end
	Addon.news = true
end

-- racemenu.remove: a page, or everything of a mod.
function Addon.on_remove(p: any)
	if type(p) ~= "table" then
		return
	end
	for key, page in pairs(table.clone(Addon.pages)) do
		if page.mod == p.mod and (p.page == nil or page.id == p.page) and (p.from == nil or page.from == p.from) then
			Addon.forget(page)
			Addon.pages[key] = nil
		end
	end
	Addon.news = true
end

-- The rows of the page that is up: the engine's, those that other mods put into it, or a page of another mod.
function Addon.merge(): { Row }
	local core, find = Addon.core, string.lower(kv.find or "")
	local pages: { any } = {}
	if not Outfit.on then
		for _, page in pairs(Addon.pages) do
			if (page.lead == "" or page.lead == kv.lead) and Addon.belongs(page) then
				table.insert(pages, page)
			end
		end
	end
	table.sort(pages, function(a: any, b: any): boolean
		return if a.order ~= b.order then a.order < b.order else a.key < b.key
	end)
	if Addon.solo and (Addon.at == nil or Addon.pages[Addon.at.key] == nil) then
		Addon.at = nil
		for _, page in ipairs(pages) do
			Addon.at = Addon.at or (if page.under == "" then page else nil)
		end
	end
	tabs, Addon.tabs = table.clone(core.tabs), {}
	local all: { Row } = if Addon.at and find == "" then {} else table.clone(core.rows)
	local up = tonumber(kv.tab or "") or 0
	local function put(page: any, tab: number, heading: string)
		for _, a in ipairs(page.rows) do
			local r: Row = {
				id = a.id, tab = tab, heading = if a.group ~= "" then a.group else heading, name = a.name, value = Addon.shown(a),
				kind = a.kind, flags = "", at = 0, min = a.min, max = a.max, base = 0, was = 0, ends = a.ends, addon = a,
			}
			if type(a.value) == "number" then
				r.at, r.was = a.value, if type(a.was) == "number" then a.was else a.value
				r.base = if a.base ~= nil then a.base else a.min
			end
			local changed = a.was ~= a.value and not Addon.still(r) and r.kind ~= "a"
			r.flags = (if changed then "c" else "") .. (if a.off then "x" else "") .. (if a.ask then "g" else "") .. (if a.confirm then "q" else "")
			local fits = true
			if find ~= "" then
				local words = string.lower(page.title .. " " .. r.heading .. " " .. r.name .. " ") .. a.words
				for w in string.gmatch(find, "%S+") do
					fits = fits and string.find(words, w, 1, true) ~= nil
				end
			end
			if fits then
				table.insert(all, r)
			end
		end
	end
	local still_there = false
	for _, page in ipairs(pages) do
		if page.under ~= "" then
			if find ~= "" then
				put(page, ui.tab, page.title)
			end
			continue
		end
		local into = 0
		for i, name in ipairs(core.tabs) do
			if page.into ~= "" and string.lower(name) == page.into then
				into = i
			end
		end
		if into > 0 then
			if find ~= "" or (Addon.at == nil and up == into - 1) then
				put(page, into - 1, page.title)
			end
		else
			table.insert(tabs, page.title)
			table.insert(Addon.tabs, page)
			if Addon.at and page.key == Addon.at.key then
				Addon.at = page -- another table where its script was loaded again
				still_there = true
				ui.tab = #tabs - 1
			end
			if find ~= "" or page == Addon.at then
				put(page, #tabs - 1, page.title)
			end
		end
	end
	local sub = Addon.sub()
	if sub then
		for _, page in ipairs(pages) do
			local tab = if page.key == sub.key and page.under ~= "" then Addon.tab_of(page) else nil
			if tab then
				Addon.at, ui.tab, still_there = page, tab, true
				if find == "" then
					put(page, tab, page.title)
				end
			end
		end
	end
	if Addon.at and not still_there then -- the mod took it away
		Addon.at, ui.tab = nil, up
		all = table.clone(core.rows)
	end
	local last, next_one = Addon.last(Addon.undo, core.undo), Addon.last(Addon.redo, core.redo)
	kv.undo = if last and last.a then last.a.name else core.undo
	kv.redo = if next_one and next_one.a then next_one.a.name else core.redo
	return all
end

-- Whether a page is one of the menu that is up: a mod's own menu has only its pages, and RaceMenu none of those.
function Addon.belongs(page: any): boolean
	return if Addon.solo then page.alone and page.mod == Addon.solo.mod else not page.alone
end

-- The mod whose own menu a page belongs to, or that has one, where the page is not named.
function Addon.solo_of(mod: string, key: string): any
	local page = Addon.pages[key]
	if page then
		return if page.alone then { mod = page.mod, page = key } else nil
	end
	for _, one in pairs(Addon.pages) do
		if key == "" and one.alone and one.mod == mod then
			return { mod = mod, page = "" }
		end
	end
	return nil
end

-- What of a mod's own menu goes out of this script. The engine's work is done here, as far as there is any.
function Addon.outside(line: string): boolean
	local f = string.split(line, "\t")
	if f[1] == "find" then
		kv.find = f[2] or ""
		Addon.solo.find = kv.find
		Addon.build()
	end
	return f[1] == "open" or f[1] == "close" or f[1] == "ping" or f[1] == "hello" or f[1] == "sticks"
end

-- The page that is up, where it is one below another.
function Addon.sub(): any
	return if Addon.at and Addon.at.under ~= "" and not Outfit.on then Addon.at else nil
end

-- The page with the tab, for one that is below others.
function Addon.root(page: any): any
	for _ = 1, 8 do
		page = Addon.pages[page.under] or page
	end
	return page
end

-- The tab that a page is on or below: its own, or the engine's page that its rows are on.
function Addon.tab_of(page: any): number?
	local root = Addon.root(page)
	return if root.into ~= "" then Addon.find_tab(root.into) or Addon.find_tab(root.key) else Addon.find_tab(root.key)
end

-- What undo or redo would take next. The engine keeps its own list and says only what is on top of it.
function Addon.last(list: { any }, of_core: string): any
	while #list > 0 and list[#list].a == nil and of_core == "" do
		table.remove(list)
	end
	return list[#list]
end

-- Remembers a change. Those of one row shortly after another, or from one list, are one step.
function Addon.did(id: string, a: any, old: any, group: any)
	local now, last = vise.time.clock(), Addon.undo[#Addon.undo]
	Addon.redo = {}
	if last and last.id == id and ((group ~= nil and last.group == group) or (group == nil and last.group == nil and now - last.time < 1.2)) then
		last.time = now
		if a then
			last.new = a.value
			if last.new == last.old then
				table.remove(Addon.undo)
			end
		end
		return
	end
	table.insert(Addon.undo, { id = id, a = a, old = old, new = if a then a.value else nil, time = now, group = group })
	if #Addon.undo > 200 then
		table.remove(Addon.undo, 1)
	end
end

-- The player, or undo, changes a row, and its mod is told.
function Addon.put(a: any, v: any, how: string, group: any?): boolean
	local to = Addon.fit(a, v)
	if to == nil or (to == a.value and not (a.calm and how == "change")) then
		return false
	end
	local old = a.value
	a.value, a.text = to, nil
	if a.calm then
		a.was = to -- choosing is doing: nothing to undo or to put back
	elseif how == "change" or how == "reset" then
		Addon.did(a.id, a, old, group)
	end
	Addon.news = true
	Addon.tell("changed", { mod = a.mod, page = a.page.id, row = a.row, kind = a.what, value = to, old = old,
		option = if a.kind == "o" then a.options[to] else nil, how = how, lead = kv.lead or "" })
	return true
end

function Addon.open_list(a: any)
	if #a.options == 0 then
		say("There is nothing in this list.")
		return
	end
	local p = new_picker(a.id, a.name)
	for i, name in ipairs(a.options) do
		p.numbers[i], p.names[i], p.marks[i] = i, name, ""
	end
	p.sel, p.on, p.start = a.value, a.value, a.value
	p.put = function(n)
		Addon.put(a, n, "change", p)
	end
	p.calm = a.calm
	search_in(p, "")
	ui.want_list = ""
	ui.pick = p
	fresh_buttons()
end

-- Every command of the menu comes by here. false: it was for another mod, and the engine is not told.
function Addon.take(line: string): boolean
	local f = string.split(line, "\t")
	local verb, id = f[1], f[2] or ""
	if string.sub(id, 1, 1) ~= "@" then
		if verb == "step" or verb == "set" or verb == "pick" or verb == "reset" or (verb == "act" and id ~= "a19") then
			Addon.did(id, nil, nil, nil)
		elseif verb == "undo" or verb == "redo" then
			local from, to = Addon.undo, Addon.redo
			local core = Addon.core.undo
			if verb == "redo" then
				from, to, core = to, from, Addon.core.redo
			end
			local e = Addon.last(from, core)
			if e then
				table.insert(to, table.remove(from))
			end
			if e and e.a then
				-- The mod may have sent its page again since.
				local a = Addon.rows[e.id]
				if a and Addon.put(a, if verb == "undo" then e.old else e.new, verb) then
					say((if verb == "undo" then "Undone: " else "Done again: ") .. a.name)
				end
				Addon.news = true
				return false
			end
		elseif verb == "close" then
			Addon.saved = id ~= "discard"
			if not Addon.saved then
				for _, a in pairs(Addon.rows) do
					if a.kind ~= "a" and a.kind ~= "b" and a.kind ~= "i" then
						Addon.put(a, a.was, "discard")
					end
				end
			end
		end
		return true
	end
	local a = Addon.rows[id]
	if a == nil or verb == "focus" or a.off then
		return false
	elseif verb == "step" then
		local dir, size = tonumber(f[3] or "") or 1, tonumber(f[4] or "") or 1
		if a.kind == "t" then
			Addon.put(a, not a.value, "change")
		elseif a.kind == "o" and #a.options > 0 and not a.calm then
			Addon.put(a, (a.value - 1 + dir) % #a.options + 1, "change")
		elseif a.kind == "n" then
			local one = (a.max - a.min) * (if size == 0 then 0.01 elseif size == 2 then 0.1 else 0.04)
			if a.step then
				one = a.step * (if size == 2 then 5 else 1)
			end
			Addon.put(a, a.value + dir * one, "change")
		end
	elseif verb == "set" then
		Addon.put(a, tonumber(f[3] or ""), "change")
	elseif verb == "reset" and a.base ~= nil then
		Addon.put(a, a.base, "reset")
	elseif verb == "list" and a.kind == "o" then
		Addon.open_list(a)
	elseif verb == "act" and a.what == "link" then
		Addon.go(a.to)
	elseif verb == "act" and a.what == "hair" then
		Addon.hairs(id, false, false)
	elseif verb == "act" then
		Addon.tell("pressed", { mod = a.mod, page = a.page.id, row = a.row, text = f[3] or "", lead = kv.lead or "" })
	end
	return false
end

function Addon.opened()
	Addon.undo, Addon.redo, Addon.at, Addon.saved, Addon.lead = {}, {}, nil, true, kv.lead or ""
	Addon.want, Addon.showing = nil, false
	for _, a in pairs(Addon.rows) do
		a.was = a.value
	end
	local solo = Addon.solo
	if solo then
		Addon.ask, solo.find = nil, nil
	end
	Addon.build()
	if solo and solo.page ~= "" and Addon.at and Addon.at.key ~= solo.page then
		Addon.go(solo.page)
	end
	Addon.tell("opened", { lead = kv.lead or "", engine = kv.engine or "body", outfits = Outfit.on, mod = if solo then solo.mod else nil,
		page = if solo and Addon.at then Addon.at.id else nil })
end

-- The tab of an engine's page, or of "mod/page".
function Addon.find_tab(name: string): number?
	for i, page in ipairs(Addon.tabs) do
		if page.key == name then
			return #Addon.core.tabs + i - 1
		end
	end
	for i, title in ipairs(Addon.core.tabs) do
		if string.lower(title) == string.lower(name) then
			return i - 1
		end
	end
	return nil
end

-- A new page: vi_body shows what is worn again.
function Outfit.forget()
	Outfit.at, Outfit.rest, Outfit.shown, Outfit.quiet = "", 0, "", false
end

-- `id`: the row or line that the player is on, "" for one that has nothing to show.
function Outfit.look(at: string, id: string, dt: number)
	if at ~= Outfit.at then
		Outfit.at, Outfit.rest, Outfit.quiet = at, 0, false
	end
	Outfit.rest += dt
	local show = if Outfit.quiet then "" else id
	if show ~= Outfit.shown and (show == "" or Outfit.rest > 0.15) then
		Outfit.shown = show
		send("try\t" .. show)
	end
end

-- It was chosen, so what is on the character is what is worn.
function Outfit.took()
	Outfit.quiet, Outfit.shown = true, ""
end

-- `sub`: one of the pages below that tab.
local function go_tab(n: number, sub: any?)
	if #tabs == 0 then
		return
	end
	ui.tab = n % #tabs
	ui.shot = nil
	ui.keys = nil
	ui.scroll = 0
	kv.find = ""
	if Addon.solo then
		Addon.solo.find = nil
	end
	Fav.place = ""
	kv.page = ""
	Outfit.forget()
	Addon.at = sub or Addon.tabs[ui.tab + 1 - #Addon.core.tabs]
	Addon.part = nil
	send("tab\t" .. (if Addon.at then kv.tab or "0" else tostring(ui.tab))) -- it ends a search as well
	Addon.build()
end

-- Into a heading of a long page, or out of it.
function Addon.go_part(part: string?)
	Addon.part = part
	ui.scroll, ui.loose, ui.shot = 0, false, nil
	Addon.build()
end

-- To a page of another mod, also one below others.
function Addon.go(key: string)
	local page = Addon.pages[key]
	local tab = if page then Addon.tab_of(page) else nil
	if tab then
		ui.pick, ui.dialog = nil, nil
		local from = Addon.part
		go_tab(tab, if page.under ~= "" then page else nil)
		if page.under ~= "" then
			Addon.from_part = from or Addon.from_part -- where Back leads in the end
		elseif page.into ~= "" then
			Addon.go_part(if page.rows[1] and page.rows[1].group ~= "" then page.rows[1].group else page.title)
		end
	else
		log("open: there is no page " .. key)
	end
end

-- The hairstyles that a mod keeps in a list of its own ----------------------
-- The engine's list of hairstyles is the source of all of it: names, pictures, favourites, and what a style puts on.
-- `Add more` opens the whole list, where a press marks a style or takes the mark off. The engine only shows what the
-- player rests on, and puts the old hair back.
Addon.MORE = -1 -- the number of the line "Add more"

-- "ITEM" or "ITEM:VARIANT", in hex.
function Addon.styles(list: { string }): { string }
	local out = {}
	for _, s in ipairs(list) do
		s = string.upper(s)
		if string.match(s, "^%x%x%x%x%x%x%x%x$") or string.match(s, "^%x%x%x%x%x%x%x%x:%x%x%x%x%x%x%x%x$") then
			table.insert(out, s)
		end
	end
	return out
end

-- The pieces of a style without a hair colour: a mod gets the hairstyle, and the player keeps the colour.
Addon.COLOUR = "83BC550A"
function Addon.uncoloured(pieces: string): string
	local out = {}
	for _, one in ipairs(string.split(pieces, ",")) do
		if string.sub(one, -8) ~= Addon.COLOUR then
			table.insert(out, one)
		end
	end
	return table.concat(out, ",")
end

function Addon.hairs(id: string, adding: boolean, back: boolean)
	Addon.want = { id = id, adding = adding, back = back, time = vise.time.clock() }
	send("list\thair\tpieces")
end

function Addon.hair_list(text: string)
	local want = Addon.want
	Addon.want = nil
	local a = Addon.rows[want.id]
	local id, key, kinds = string.match(text, "^([^\t\n]+)\t%d+\t?([^\t\n]*)\t?([^\n]*)")
	if a == nil or id == nil or not ui.open then
		return
	end
	local p = new_picker(id, if want.adding then a.add else a.name)
	local h = { id = want.id, adding = want.adding, keys = {} :: { string }, pieces = {} :: { string }, has = {} :: { [string]: boolean }, shown = 0,
		same = {} :: { [string]: { string } } } -- the lines left out, by the one that stands for them
	p.key, p.hair, p.on = key or "", h, 0
	if want.adding and (kinds or "") ~= "" then -- whose hair it is: "Female>Player"; an older engine does not say
		p.kinds = string.split(kinds :: string, "|")
	end
	local function line(number: number, name: string, mark: string, style: string, pieces: string, kind: string?)
		table.insert(p.numbers, number)
		table.insert(p.names, name)
		table.insert(p.marks, mark)
		table.insert(p.kind, tonumber(kind or "") or 0)
		table.insert(h.keys, style)
		table.insert(h.pieces, pieces)
	end
	if not want.adding then
		line(Addon.MORE, a.add, "", "", "")
	end
	local own: { [string]: boolean } = {}
	for _, style in ipairs(a.options) do
		own[style] = true
	end
	local twice: { [string]: number } = {}
	local first: { [string]: string } = {} -- by the pieces: the same hair in many colours is one line
	local known = false
	for _, one in ipairs(string.split(text, "\n")) do
		local f = string.split(one, "\t")
		if #f == 6 then
			known = true
			local times = (twice[f[2]] or 0) + 1 -- as in racemenu.list: the pictures are the same
			twice[f[2]] = times
			local style = f[5]
			local pieces = Addon.uncoloured(f[6])
			local has = own[style] or own[string.sub(style, 1, 8)] or false
			local same = if pieces ~= "" then first[pieces] else nil
			if same then
				h.has[same] = h.has[same] or has
				table.insert(h.same[same], style)
			elseif string.sub(style, 1, 8) ~= "00000000" and (want.adding or has) then
				first[pieces], h.same[style], h.has[style] = style, { style }, has
				line(tonumber(f[1]) or 0, f[2], if times > 1 then f[2] .. " #" .. times else f[2], style, pieces, f[3])
			end
		end
	end
	if not known then
		say("This list needs a newer version of the body mod.")
		return
	end
	p.sel = if not want.adding and not want.back and #p.names > 1 then 2 else 1
	p.start = p.sel
	if #p.kinds > 0 then
		Outfit.plant(p)
	else
		search_in(p, "")
	end
	if #p.show == 0 then
		return
	end
	p.asked = vise.time.clock() + 0.12
	pics_send("index\t" .. p.key)
	ui.want_list = ""
	ui.pick = p
	fresh_buttons()
end

-- Into the mod's list, or out of it.
function Addon.hair_flip(p: Picker, i: number)
	local h = p.hair
	local a, style = Addon.rows[h.id], h.keys[i]
	if a == nil then
		return
	end
	local on = not h.has[style]
	h.has[style] = on
	if on then
		table.insert(a.options, style)
	else
		for n = #a.options, 1, -1 do
			for _, one in ipairs(h.same[style] or { style }) do
				if a.options[n] == one or a.options[n] == string.sub(one, 1, 8) then
					table.remove(a.options, n)
					break
				end
			end
		end
	end
	Addon.news = true
	Addon.tell("changed", { mod = a.mod, page = a.page.id, row = a.row, kind = "hair", value = on, how = "change", lead = kv.lead or "",
		style = style, option = p.names[i], pieces = h.pieces[i] })
end

-- Typing for the page that is up: the controller gets a keyboard on the screen, a real keyboard writes into the field.
local function find()
	local p = ui.pick
	if p then
		ask_text("Search: " .. p.name, p.find, true, function()
			p.quiet, p.rest = false, 0
		end, function()
			search_in(p, "")
			p.quiet = false
		end, function(text)
			search_in(p, text)
		end, not ui.pad)
	else
		ask_text("Search", kv.find or "", true, function(text)
			send("find\t" .. text)
		end, function()
			send("find\t")
		end, nil, not ui.pad)
	end
end

local function name_and(title: string, run: (string) -> ())
	ask_text(title, "", false, function(text)
		local name = string.match(text, "^%s*(.-)%s*$") or ""
		if name == "" then
			say("Nothing saved: it needs a name.")
		else
			run(name)
		end
	end, nothing)
end

-- The four bodies a preset can be: the one worn, and the three that Workout Body grows into. Each with the row that does it.
local PLACES = { { "Default", "a15" }, { "Muscular", "a16" }, { "Fat", "a17" }, { "Muscular + Fat", "a18" } }

-- Asks what the open body preset is for, and closes the menu.
local function use_as(none: string)
	local options: { Option } = {}
	local now = string.split(kv.bodies or "", "|")
	if kv.engine == "alone" then -- one body for each of the leads: the one worn
		send("act\t" .. PLACES[1][2] .. "\t")
		send("close\tsave")
		return
	end
	for i, place in ipairs(PLACES) do
		table.insert(options, { label = place[1], now = now[i], run = function()
			send("act\t" .. place[2] .. "\t")
			send("close\tsave")
		end })
	end
	table.insert(options, { label = none, run = function()
		send("close\tsave")
	end })
	ask("Use it as", "On the right is what you have there now.", options, 1)
end

-- A name for a saved outfit. Without one the game's own is taken, "Outfit" and a number.
function Outfit.name(title: string, start: string, run: (string) -> ())
	ask_text(title .. " (empty: Outfit and a number)", start, false, function(text)
		run(string.match(text, "^%s*(.-)%s*$") or "")
	end, nothing)
end

function Outfit.save_new()
	Outfit.name("Name of the outfit", "", function(name)
		send("act\txnew\t" .. name)
	end)
end

function Outfit.sure(label: string, about: string, line: string)
	ask(label, about, { { label = "Yes", run = function()
		send(line)
	end }, { label = "No", run = nothing } }, 2)
end

-- What X does on an outfit: it is worn, and on an empty place what is worn is saved.
function Outfit.press(r: Row)
	if has(r, "e") and has(r, "r") then
		send("act\t" .. r.id .. "\tsave")
	elseif has(r, "e") then
		Outfit.name("Name of the outfit", "", function(name)
			send("act\t" .. r.id .. "\tnew:" .. name)
		end)
	else
		send("act\t" .. r.id .. "\twear")
		Outfit.took()
	end
end

-- The wardrobe's other two buttons: square for the trunk, triangle to delete. Its rows of one outfit cannot be deleted;
-- there it is the button that changes them. nil: the button has nothing to do here.
function Outfit.extra(r: Row?, button: string): (string?, (() -> ())?)
	if r == nil or r.kind ~= "f" or has(r, "k") then
		return nil, nil
	end
	local empty, row = has(r, "e"), has(r, "r")
	local line = "act\t" .. r.id .. "\t"
	if button == "X" and not empty and not row and kv.away ~= "1" then
		return if has(r, "t") then "Remove from trunk" else "Add to trunk", function()
			send(line .. "trunk")
		end
	elseif button == "Y" and row and not empty then
		return "Save worn here", function()
			Outfit.sure("Save over " .. r.name .. "?", "What was saved there is gone then.", line .. "save")
		end
	elseif button == "Y" and not empty and not row then
		return "Delete", function()
			Outfit.sure("Delete " .. r.name .. "?", "The clothes stay yours.", line .. "delete")
		end
	end
	return nil, nil
end

-- Dancing, walking, running: racemenu.asi does it.
function Outfit.set_move(n: number)
	if n ~= ui.move then
		ui.move = n
		vise.events.emit("racemenu.move", { c = move_words(MOVES[n], kv.lead or "") })
	end
end

-- Those to look at come from a text file of each mod (scripts/racemenu/animations): racemenu.asi reads them each time this
-- list opens, and keeps how each one went (tried.tsv), so that the ones that do not play can be told from the others.
Outfit.HOW = { plays = "Plays", shown = "Asked for: look at the face", missing = "Does not play: the game has no such file",
	["not loaded"] = "Does not play: it did not load", ["no start"] = "Does not play: it did not start" }

function Outfit.pick_move(again: boolean?)
	local p = new_picker(MOVE_ROW, "Animation")
	local before: any = ui.pick
	if Outfit.on and before then
		p.from = if before.moves then before.from else before -- back to the clothes that were looked through
	end
	p.sel, p.on, p.start, p.put, p.moves = ui.move, ui.move, ui.move, Outfit.set_move, table.clone(MOVES)
	local known: { [string]: number } = {}
	for i, m in ipairs(MOVES) do
		local group = Outfit.move_group(m)
		if known[group] == nil then
			table.insert(p.kinds, group)
			known[group] = #p.kinds
		end
		p.numbers[i], p.names[i], p.marks[i], p.kind[i] = i, m[1], m.file or "", known[group]
	end
	Outfit.plant(p)
	p.tree = false -- that is only for clothes
	-- It opens where the last one was chosen.
	local to = if ui.move == 1 then "" else p.in_group[ui.move]
	local way = ""
	for _, part in ipairs(if to == "" then {} else string.split(to, ">")) do
		way = if way == "" then part else way .. ">" .. part
		if #way > #p.way then
			table.insert(p.trail, p.way)
			Outfit.enter(p, way)
		end
	end
	if to ~= "" then
		p.sel = ui.move
	end
	ui.want_list = ""
	ui.pick = p
	fresh_buttons()
	if not again then
		vise.events.emit("racemenu.anims.ask", { c = if Outfit.tests_id ~= "" then Outfit.tests_id else "0" })
	end
end

vise.events.on("racemenu.anims", function(payload: any)
	local text = whole("anims", payload)
	if text == nil or not ui.open then
		return
	end
	Outfit.tests_id = string.match(text, "^id\t(%x+)") or ""
	local now = MOVES[ui.move].file
	Outfit.tests = {}
	-- No patterns: there are thousands of lines, and VISE counts every step of a pattern against a script (120000 at a time).
	for _, line in ipairs(string.split(text, "\n")) do
		local f = string.split(line, "\t")
		if #f == 5 then
			local slash = string.find(f[3], "/", 1, true)
			local short = if f[1] == "clip" and slash then string.sub(f[3], slash + 1) else f[3]
			if string.sub(f[4], -3) == " s]" then -- "takes a top off [28.467 s]": how long it is, for the timer
				local from = string.find(f[4], " [", 1, true)
				if from then
					Outfit.clip_long[f[3]] = tonumber(string.sub(f[4], from + 2, -4))
					f[4] = string.sub(f[4], 1, from - 1)
				end
			end
			table.insert(Outfit.tests, { if f[4] ~= "" then short .. " (" .. f[4] .. ")" else short, 0,
				kind = f[1], group = if f[2] ~= "" then "Test>" .. f[2] else "Test", file = f[3] })
			Outfit.tried[f[3]] = if f[5] ~= "-" then f[5] else nil
		end
	end
	log(#Outfit.tests .. " animations to look at")
	set_lead_moves(kv.lead or "")
	if ui.move > #MOVES or MOVES[ui.move].file ~= now then
		local at = 1
		for i, m in ipairs(MOVES) do
			at = if now and m.file == now then i else at
		end
		ui.move = at
	end
	local p = ui.pick
	if p and p.moves then -- it is open: with the new lines, where the player is
		local way, trail, sel, find_text = p.way, p.trail, p.sel, p.find
		Outfit.pick_move(true)
		local q = ui.pick :: Picker
		if table.find(q.in_group, way) then
			q.trail = trail
			Outfit.enter(q, way)
			if p.groups[sel] == nil and table.find(q.show, sel) then
				q.sel = sel
			elseif p.groups[sel] then
				for _, i in ipairs(q.show) do
					q.sel = if q.groups[i] == p.groups[sel] then i else q.sel
				end
			end
		end
		if find_text ~= "" then
			search_in(q, find_text)
		end
	end
end)

-- Where in its clip she is, each picture, as the game has it (0 to 1).
vise.events.on("racemenu.clip", function(payload: any)
	local long = if type(payload) == "table" then Outfit.clip_long[payload.n] else nil
	if long == nil or type(payload.p) ~= "number" then
		return
	end
	local now, was = vise.time.clock(), Outfit.clip
	local c = { n = payload.n, p = payload.p, long = long, at = now, from = 0, told = false }
	if was and was.n == c.n and now - was.at < 0.5 then
		c.from, c.told = was.from, was.told
		if c.p < was.p - 0.5 then -- round once more: is the clock on the wall of the same mind?
			if c.from > 0 and not c.told then
				c.told = true
				log(string.format("timer of %s: once round in %.2f s, %.2f s in the list", c.n, now - c.from, long))
			end
			c.from = now
		end
	end
	Outfit.clip = c
end)

vise.events.on("racemenu.tried", function(payload: any)
	if type(payload) ~= "table" or type(payload.n) ~= "string" or Outfit.HOW[payload.h] == nil then
		return
	end
	for _, m in ipairs(Outfit.tests) do
		if m.file == payload.n then
			log("animation " .. m.file .. ": " .. payload.h)
			Outfit.tried[m.file] = payload.h
			return
		end
	end
end)

-- Everything that the wardrobe does not have, on a button of its own: first what goes with the row or line, then the rest.
function Outfit.options(r: Row?, p: Picker?)
	local options: { Option } = {}
	local title, about = "Options", ""
	local function add(label: string, line: string, now: string?)
		table.insert(options, { label = label, now = now, run = function()
			send(line)
			Outfit.took()
		end })
	end
	local item = if p and string.sub(p.id, 1, 1) == "b" then ""
		elseif p and p.groups[p.sel] == nil then string.sub(p.marks[p.sel] or "", 1, 8)
		elseif p == nil and r and r.kind == "t" and string.sub(r.id, 1, 1) == "w" then string.sub(r.id, 2) else ""
	if p and item ~= "" then
		title = p.names[p.sel]
	elseif p == nil and r then
		title = r.name
	end
	local is_clothes = item ~= "" and (p == nil or string.sub(p.id, 1, 1) == "c")
	local kit = if p == nil and r and string.sub(r.id, 1, 1) == "k" then string.sub(r.id, 2) else ""
	for _, row in ipairs(rows) do
		if p and row.id == p.id and row.tab == 0 then
			is_clothes, kit = false, item -- a list of ready-made outfits
		end
	end
	-- A cheat: what the game does not have in her wardrobe yet goes in for nothing.
	local new = if kit ~= "" then kit elseif is_clothes then item else ""
	if new ~= "" then
		local ok, has = call("VISE::_WARDROBE_HAS_ITEM", "u32,u32->b", 0, tonumber(new, 16))
		if ok and has == false then
			add("Add to her wardrobe", "own\t" .. (if kit ~= "" then "k" else "w") .. new)
		end
	end
	if is_clothes and string.find(kv.worn or "", item, 1, true) == nil then
		add("Add as layer", "layer\tw" .. item)
	end
	if item ~= "" and string.find(kv.shaped or "", item, 1, true) then
		table.insert(options, { label = "Breast shape in this top...", run = function()
			ui.pick = nil
			Outfit.forget()
			ui.tab, ui.scroll = #tabs - 1, 0
			send("page\tp" .. item)
		end })
		if p == nil then
			table.insert(options, { label = "Breast preset for this top...", run = function()
				Outfit.asked = "Preset for " .. title
				ui.want_list = "b" .. item
				send("list\t" .. ui.want_list)
			end })
		end
	end
	if p and string.sub(p.id, 1, 1) == "b" and p.numbers[p.sel] ~= 0 and p.names[p.sel] ~= "As Current Body Preset" and #p.show > 0 then
		local name, line = p.names[p.sel], "act\t" .. p.id .. "\t" .. p.numbers[p.sel] .. " "
		title = name
		local function change(what: string)
			ui.pick = nil
			fresh_buttons()
			send("pick\t" .. p.id .. "\t" .. p.numbers[p.start]) -- it was only looked at
			send(line .. what)
		end
		table.insert(options, { label = "Rename...", run = function()
			ask_text("New name of " .. name, name, false, function(text)
				change("name:" .. text)
			end, nothing)
		end })
		table.insert(options, { label = "Delete...", run = function()
			ask("Delete " .. name .. "?", "What has it already stays as it is.", { { label = "Yes", run = function()
				change("delete")
			end }, { label = "No", run = nothing } }, 2)
		end })
	end
	if p and item ~= "" then
		table.insert(options, { label = if Fav.has(Fav.of(p, p.sel)) then "Remove favourite" else "Favourite", run = function()
			Fav.flip_line(p, p.sel)
		end })
	elseif p == nil and r then
		about = r.value
		if r.kind == "f" and not has(r, "k") and not has(r, "e") then
			local id = "act\t" .. r.id .. "\t"
			if not has(r, "r") then
				table.insert(options, { label = "Save over it...", run = function()
					Outfit.sure("Save over " .. r.name .. "?", "What was saved there is gone then.", id .. "save")
				end })
				table.insert(options, { label = "Rename...", run = function()
					Outfit.name("New name of " .. r.name, "", function(name)
						send(id .. "name:" .. name)
					end)
				end })
			end
			table.insert(options, { label = "Mask of this outfit...", now = if has(r, "m") then "Chosen" else nil, run = function()
				Outfit.asked = "Mask of " .. r.name
				ui.want_list = "m" .. string.sub(r.id, 2)
				send("list\t" .. ui.want_list)
			end })
		end
	end
	if item ~= "" and string.find(kv.styled or "", item, 1, true) then
		add("Next style", "step\tv" .. item .. "\t1")
	end
	if p and p.tree and Fav.next_kind(p) ~= p.only then
		table.insert(options, { label = if p.only == 0 then "Show only favourites" else "Show all of them", run = function()
			p.only = Fav.next_kind(p)
			search_in(p, p.find)
		end })
	end
	table.insert(options, { label = "Sort clothes by", now = if Outfit.by_model then "Model" else "The game's groups", run = function()
		Outfit.by_model = not Outfit.by_model
		pcall(vise.storage.set, "racemenu.by_model", Outfit.by_model)
		if p and p.tree and not p.outfits then
			Outfit.plant(p)
		end
		say(if Outfit.by_model then "Clothes are listed by model. Choose one to see its colours." else "Clothes are listed as in the game's wardrobe.")
	end })
	table.insert(options, { label = "Save what is worn as a new outfit...", run = Outfit.save_new })
	if (kv.undo or "") ~= "" then
		add("Undo", "undo", kv.undo)
	end
	if (kv.redo or "") ~= "" then
		add("Redo", "redo", kv.redo)
	end
	add("Take everything off", "act\txbare\t")
	add("Back to how it was", "act\txback\t")
	local function switch(label: string, key: string, id: string)
		table.insert(options, { label = label, now = if kv[key] == "1" then "On" else "Off", run = function()
			send("step\t" .. id .. "\t1")
			if id == "xall" then
				ui.pick = nil -- its list is another one now
				Outfit.forget()
			end
		end })
	end
	table.insert(options, { label = "Animation...", now = MOVES[ui.move][1], run = Outfit.pick_move })
	switch("Show all clothing", "all", "xall")
	switch("Hide underwear", "hidden", "xunderwear")
	table.insert(options, { label = "What is worn, piece by piece", run = function()
		ui.pick = nil
		go_tab(#tabs - 1)
	end })
	if kv.away ~= "1" then
		add("Open the game's wardrobe", "act\txgame\t")
	end
	ask(title, about, options, 1)
end

local function leave()
	if Outfit.on or Addon.solo then
		send("close\tsave") -- as in the wardrobe: what is worn stays on
		return
	end
	local body, face = kv.body_changed == "1", kv.face_changed == "1"
	-- Open, but not one of the lead's bodies: closing alone does not change how they look.
	local unused = (kv.places or "") == ""
	if not body and not face and not unused and (kv.undo or "") == "" then
		send("close\tsave")
		return
	end
	local options: { Option } = {
		{ label = if body or face then "Save" else "Close", run = function()
			send("close\tsave")
		end },
	}
	if body or unused then
		local alone = kv.engine == "alone"
		local label = if alone then (if body then "Save and wear this body" else "Wear this body")
			elseif body then "Save and use as..." else "Use as..."
		table.insert(options, { label = label, run = function()
			use_as(if body then "Only save it" else "Only close")
		end })
	end
	if body or face then
		table.insert(options, { label = "Save as a new preset", run = function()
			name_and("Name of the new preset", function(name)
				if face then
					send("act\ta5\t" .. name)
				end
				if body then
					send("act\ta1\t" .. name)
					use_as("Only save it")
				else
					send("close\tsave")
				end
			end)
		end })
	end
	table.insert(options, { label = "Undo everything", run = function()
		send("close\tdiscard")
	end })
	table.insert(options, { label = "Go on editing", run = nothing })
	local about = "Undo everything puts back what was there when the menu opened, or at your last save."
	if unused then
		about = if kv.engine == "alone" then string.format("%s is not the body %s wears.", kv.body or "", kv.lead or "")
			else string.format("%s is not one of %s's bodies yet. Use it as one to see it in the game.", kv.body or "", kv.lead or "")
	end
	ask("Done?", about, options, if unused then 2 else 1)
end

local function set_light(n: number)
	ui.light = (n - 1) % #LIGHTS + 1
	vise.storage.set("racemenu.light", ui.light)
	log("light " .. LIGHT_NAMES[ui.light])
end

local function press_row(r: Row)
	if r.kind == "m" then
		Outfit.pick_move()
	elseif Addon.still(r) or (r.addon and has(r, "x")) then
		return
	elseif r.kind == "l" then
		set_light(ui.light + 1)
	elseif r.kind == "f" then
		Outfit.press(r)
	elseif r.part then
		Addon.go_part(r.part)
	elseif r.kind == "p" then
		Outfit.forget()
		ui.scroll = 0
		send("page\t" .. r.id)
	elseif r.id == "xnew" then
		Outfit.save_new()
	elseif r.kind == "o" then
		Outfit.asked = ""
		Outfit.forget()
		ui.want_list = r.id
		send("list\t" .. r.id)
	elseif r.kind == "t" or r.kind == "s" then
		send("step\t" .. r.id .. "\t1\t1")
		Outfit.took()
	elseif r.kind == "a" then
		if has(r, "g") then
			name_and(r.name, function(name)
				send("act\t" .. r.id .. "\t" .. name)
			end)
		elseif has(r, "q") then
			ask(r.name .. "?", if r.value ~= "" then r.value else "", {
				{ label = "Yes", run = function()
					send("act\t" .. r.id .. "\t")
				end },
				{ label = "No", run = nothing },
			}, 2)
		else
			send("act\t" .. r.id .. "\t")
		end
	end
end

-- The clothes off or on again, from any page: to see a body preset while it is chosen or changed.
local function bare_button()
	if hits.bare and (kv.bare or "") ~= "" then
		send(if Outfit.on then "act\txundress\t" else "act\ta19\t")
		Outfit.took()
	end
end

local function step_row(r: Row, dir: number, size: number)
	if r.kind == "m" then
		-- To the next one of the menu's own, or of the same group of those to look at.
		local n = ui.move
		repeat
			n = (n - 1 + dir) % #MOVES + 1
		until MOVES[n].group == MOVES[ui.move].group
		Outfit.set_move(n)
		return
	elseif r.kind == "l" then
		set_light(ui.light + dir)
		return
	end
	send("step\t" .. r.id .. "\t" .. dir .. "\t" .. size)
end

local function list_page(dt: number)
	bare_button()
	local r, at = chosen()
	if pressed("up", 0.085, dt) and #rows > 0 then
		choose_row(if at > 1 then at - 1 elseif hits.up then #rows else 1)
	elseif pressed("down", 0.085, dt) and #rows > 0 then
		choose_row(if at < #rows then at + 1 elseif hits.down then 1 else at)
	end
	if hits.prev then
		go_tab(ui.tab - 1)
		return
	elseif hits.next then
		go_tab(ui.tab + 1)
		return
	end
	if r and r.kind ~= "a" and r.kind ~= "f" and not Addon.still(r) and not (Outfit.on and r.kind == "o") and r.kind ~= "p" and not has(r, "x") then
		for _, side in ipairs({ "left", "right" }) do
			local t = held[side] or 0
			if pressed(side, if r.kind == "n" then 0.06 else 0.26, dt) then
				-- L1 held: small steps. Kept pressed for a while: big ones.
				local size = 1
				if pad_down("LB") or key_down(0x10) then
					size = 0
				elseif t > 1.5 then
					size = 2
				end
				step_row(r, if side == "left" then -1 else 1, size)
			end
		end
	end
	local _, square = Outfit.extra(r, "X")
	local _, triangle = Outfit.extra(r, "Y")
	if Addon.solo and (hits.move or hits.save) then
		-- Not in a mod's own menu: no animation, and no page of presets.
	elseif hits.move then
		Outfit.pick_move()
	elseif hits.star and r and r.part == nil then
		Fav.flip("rows", Fav.row(r), r.name)
	elseif hits.accept and r then
		press_row(r)
	elseif hits.reset and square then
		square()
	elseif hits.undo and triangle then
		triangle()
	elseif hits.reset and r and r.kind == "m" then
		Outfit.set_move(1)
	elseif hits.reset and r and r.kind == "l" then
		set_light(1)
	elseif hits.reset and r and r.kind ~= "a" and r.kind ~= "f" and r.kind ~= "p" and not Addon.still(r) and not (Outfit.on and string.find(r.id, "^b%x")) then
		send("reset\t" .. r.id)
		Outfit.took()
	elseif hits.undo then
		send("undo")
	elseif hits.redo then
		send("redo")
	elseif hits.find then
		find()
	elseif hits.save and Outfit.on then
		Outfit.options(r, nil)
	elseif hits.save then
		go_tab(0)
	elseif hits.back then
		local sub = Addon.sub()
		if (kv.find or "") ~= "" or (kv.page or "") ~= "" then
			go_tab(ui.tab, sub)
		elseif sub then
			local up = Addon.pages[sub.under]
			local over = if up and up.under ~= "" then up else nil
			go_tab(ui.tab, over)
			if over == nil and Addon.from_part then
				Addon.go_part(Addon.from_part)
				Addon.from_part = nil
			end
		elseif Addon.part then
			Addon.go_part(nil)
		else
			leave()
		end
	end
	if Outfit.on and ui.open and ui.dialog == nil then
		local now = chosen()
		local id = if now then now.id else ""
		-- On the page of what is worn, a piece that was taken off stays off.
		local shows = now and ((now.kind == "f" and not has(now, "e")) or (sel_key() == "find" and string.sub(id, 1, 1) == "w"))
		Outfit.look(sel_key() .. id, if shows then id else "", dt)
	end
end

-- Making pictures ------------------------------------------------------------

-- How high the picture is on the screen, in units of the menu, for what the camera shows; it is 5 to 6 wide to high.
local HIGH: { [string]: number } = { face = 640, eyes = 520, mouth = 480, hands = 700 }

local function make_pictures(p: Picker, list: { number })
	local r = chosen()
	if #list == 0 or r == nil then
		return
	end
	if kv.bare == nil or (kv.bare ~= "" and kv.bare ~= "OFF") then
		say("Put the clothes on first.")
		return
	end
	local shot = shot_for(r)
	local high = HIGH[shot] or 900
	if shot == "face" and (p.hair or string.find(string.lower(r.name), "hair", 1, true)) then
		high = 780
	end
	local slow = string.find(p.key, "%.Char") ~= nil or string.find(p.key, "Preset", 1, true) ~= nil
	local wait = clamp(SETTINGS.picture_wait, 0.3, 4)
	ui.make = { list = list, i = 0, t = 0, step = "settle", settle = if ui.move ~= 1 then 2.5 else 1.5, shot = shot, high = high,
		least = 500 * wait, most = (if slow then 1800 else 900) * wait, made = 0, missed = 0, unfit = 0, row = 0, began = vise.time.clock(), reply = "" }
	Outfit.set_move(1)
	log(string.format("making %d pictures of %s", #list, p.key))
	fresh_buttons()
end

local PART = 128 -- two full sheets of racemenu.asi

local function ask_pictures(p: Picker)
	local missing, all = {}, {}
	for _, i in ipairs(p.show) do
		table.insert(all, i)
		if p.pics[p.marks[i]] == nil then
			table.insert(missing, i)
		end
	end
	local function time(n: number): string
		local s = n * 1.3 * clamp(SETTINGS.picture_wait, 0.3, 4)
		return if s < 50 then "under a minute" else string.format("about %d min", math.ceil(s / 60))
	end
	local options: { Option } = {}
	-- Many at once keep the game busy with loading for long, so the first choice is a part of them.
	if #missing > PART * 1.5 then
		local some = table.move(missing, 1, PART, 1, {})
		table.insert(options, { label = string.format("Make the next %d", PART), now = time(PART), run = function()
			make_pictures(p, some)
		end })
	end
	if #missing > 0 then
		table.insert(options, { label = if #missing == #all then string.format("Make all %d", #all) else string.format("Make the %d missing", #missing),
			now = time(#missing), run = function()
				make_pictures(p, missing)
			end })
	end
	if #missing < #all and #all > 1 then
		table.insert(options, { label = string.format("Make all %d again", #all), now = time(#all), run = function()
			make_pictures(p, all)
		end })
	end
	if #p.show > 0 then
		table.insert(options, { label = "Only the chosen one", now = p.names[p.sel], run = function()
			make_pictures(p, { p.sel })
		end })
	end
	table.insert(options, { label = "Not now", run = nothing })
	ask("Pictures", "One after the other is put on and photographed, with the clothes on. Stand in a bright, quiet place. "
		.. "You can stop at any time: what is done stays, and the character is as before.", options, 1)
end

local function make_end(m: Make, why: string)
	ui.make = nil
	send("tried")
	pics_send("end")
	if ui.pick and ui.pick.hair then
		ui.pick.hair.shown = 0
	end
	log(string.format("pictures: %d made, %d missed, %d do not fit, %.0f s%s", m.made, m.missed, m.unfit, vise.time.clock() - m.began, if why ~= "" then ", " .. why else ""))
	if m.step ~= "stop" then
		say(why .. (if why ~= "" then " " else "") .. string.format("%d %s made%s%s.", m.made, if m.made == 1 then "picture" else "pictures",
			if m.missed > 0 then string.format(", %d did not work", m.missed) else "",
			if m.unfit > 0 then string.format(", %d do not fit and are left out", m.unfit) else ""))
	end
	if m.unfit > 0 and ui.pick then
		search_in(ui.pick, ui.pick.find)
	end
	fresh_buttons()
end

local function make_page(p: Picker, m: Make, dt: number)
	m.t += dt
	if m.step == "stop" then
		make_end(m, "")
		return
	elseif hits.back then
		make_end(m, "Stopped.")
		return
	end
	local function on()
		m.step, m.t, m.reply = "on", 0, ""
		send("try\t" .. p.id .. "\t" .. p.numbers[m.list[m.i]])
	end
	local function next_one()
		m.i += 1
		if m.i > #m.list then
			make_end(m, "")
		else
			on()
		end
	end
	local function missed()
		m.missed += 1
		m.row += 1
		if m.row >= 4 then
			make_end(m, "It does not work here, vise.log says more.")
		else
			next_one()
		end
	end
	if m.step == "settle" then
		if m.t >= m.settle then
			next_one()
		end
	elseif m.step == "on" then
		local n, busy = string.match(kv.trying or "", "^(%d+) (%d)")
		local there = m.t > 0.1 and tonumber(n or "") == p.numbers[m.list[m.i]]
		if there and busy == "2" then
			p.unfit[m.list[m.i]] = true
			m.unfit += 1
			next_one()
		elseif there and busy == "0" then
			m.step, m.t = "take", 0
			-- The camera has the character in the middle of what the panel leaves free, see run_scene.
			local covered = clamp(660 * (ui.h / 1080) / ui.w, 0, 0.6)
			local high = m.high / 1080
			local w = high * 5 / 6 * ui.h / ui.w
			pics_send(string.format("take\t%s\t%s\t%.5f\t%.5f\t%.5f\t%.5f\t%d\t%d", p.key, p.marks[m.list[m.i]],
				(1 + covered) / 2 - w / 2, 0.5 - high / 2, w, high, m.least, m.most))
		elseif m.t > 8 then
			log("not put on: " .. p.names[m.list[m.i]])
			missed()
		end
	elseif m.step == "take" then
		if m.reply == "ok" then
			m.made += 1
			m.row = 0
			next_one()
		elseif m.reply == "front" then
			m.step, m.t = "away", 0 -- another window is in front: again in a moment
		elseif m.reply ~= "" or m.t > 12 then
			missed()
		end
	elseif m.step == "away" and m.t > 1 then
		on()
	end
end

local GRID, CELL, CELL_H = 4, 150, 204 -- pictures in a row, and the room for one with its name

-- What the list shows next: everything, one kind after the other, the favourites.
function Fav.next_kind(p: Picker): number
	if p.tree or next(p.groups) then -- its groups are pages
		return if p.only == 0 and #Fav.list((Fav.of(p, 1))) > 0 then #p.kinds + 1 else 0
	end
	local last = #p.kinds + (if #Fav.list((Fav.of(p, 1))) > 0 then 1 else 0)
	return if p.only >= last then 0 else p.only + 1
end

function Fav.kind_name(p: Picker, only: number): string
	return if only == 0 then "All" else p.kinds[only] or "Favourites"
end

local function has_grid(p: Picker): boolean
	return p.have > 0 and p.groups[p.show[1] or 0] == nil
end

function Addon.hair_page(p: Picker)
	local h, i = p.hair, p.sel
	local some = #p.show > 0
	local more = p.numbers[i] == Addon.MORE
	local group = p.groups[i]
	if hits.bare then
		h.shown, Addon.showing = 0, false -- the engine has put the old hair back first
	end
	if hits.accept and some and more then
		Addon.hairs(h.id, true, false)
	elseif hits.accept and some and group then
		table.insert(p.trail, p.way)
		Outfit.enter(p, group)
	elseif hits.accept and some then
		Addon.hair_flip(p, i)
	elseif hits.back and #p.kinds > 0 and (p.find ~= "" or p.only ~= 0) then
		p.only = 0
		Outfit.enter(p, p.way)
	elseif hits.back and p.find ~= "" then
		search_in(p, "")
	elseif hits.back and #p.trail > 0 then
		local from = p.way
		Outfit.enter(p, table.remove(p.trail) :: string, from)
	elseif hits.back and h.adding then
		Addon.hairs(h.id, false, true)
	elseif hits.back then
		ui.pick = nil
		fresh_buttons()
	elseif hits.find then
		find()
	elseif (hits.star or (hits.undo and ui.pad)) and some and not more and group == nil then
		Fav.flip_line(p, i)
	elseif hits.redo and Fav.next_kind(p) ~= p.only then
		p.only = Fav.next_kind(p)
		search_in(p, p.find)
	elseif hits.reset and h.adding and group == nil then
		ask_pictures(p)
	elseif p.rest > 0.3 and some and not p.quiet and h.shown ~= i then
		h.shown = i
		if not more and group == nil then
			Addon.showing = true
			send("show\t" .. p.id .. "\t" .. p.numbers[i])
		elseif Addon.showing then
			Addon.showing = false
			send("tried")
		end
	end
end

local function pick_page(p: Picker, dt: number)
	if Outfit.on and Outfit.turn ~= 0 then
		if not p.tree and p.on ~= p.start then
			send("pick\t" .. p.id .. "\t" .. p.numbers[p.start]) -- it was only looked at
		end
		ui.pick = nil
		fresh_buttons()
		go_tab(ui.tab + Outfit.turn)
		return
	end
	bare_button()
	local n = #p.show
	local before = p.sel
	local at = table.find(p.show, p.sel) or 1
	local grid = has_grid(p)
	local line, page = if grid then GRID else 1, if grid then GRID * 3 else 10
	if pressed("up", if grid then 0.12 else 0.085, dt) then
		at = if at > line then at - line elseif hits.up then n else at
	elseif pressed("down", if grid then 0.12 else 0.085, dt) then
		-- From the last full row to the end of a shorter one, and from there to the start.
		at = if at + line <= n then at + line
			elseif math.ceil(at / line) < math.ceil(n / line) then n
			elseif hits.down then 1 else at
	elseif pressed("prev", 0.2, dt) or (not grid and pressed("left", 0.2, dt)) then
		at -= page
	elseif pressed("next", 0.2, dt) or (not grid and pressed("right", 0.2, dt)) then
		at += page
	elseif grid and pressed("left", 0.1, dt) then
		at -= 1
	elseif grid and pressed("right", 0.1, dt) then
		at += 1
	end
	if n > 0 then
		p.sel = p.show[clamp(at, 1, n)]
	end
	p.rest = if p.sel ~= before then 0 else p.rest + dt
	p.quiet = p.quiet and p.sel == before
	if p.hair then
		Addon.hair_page(p)
		return
	end
	local function put(i: number)
		if p.on ~= i or (p.calm and hits.accept) then
			p.on = i
			if p.put then
				p.put(p.numbers[i])
			else
				send("pick\t" .. p.id .. "\t" .. p.numbers[i])
			end
		end
	end
	local function shut()
		ui.pick = p.from
		fresh_buttons()
	end
	local group = p.groups[p.sel]
	if hits.move and Outfit.on and p.moves == nil then
		Outfit.pick_move()
		return
	elseif hits.save and Outfit.on then
		Outfit.options(nil, p)
		return
	elseif hits.accept and n > 0 and p.tree then
		if group then
			table.insert(p.trail, p.way)
			Outfit.enter(p, group)
		else
			send("wear\t" .. p.id .. "\t" .. p.numbers[p.sel])
			Outfit.took()
		end
	elseif hits.back and p.tree then
		if p.find ~= "" or p.only ~= 0 then
			p.only = 0
			Outfit.enter(p, p.way)
		elseif #p.trail > 0 then
			local from = p.way
			Outfit.enter(p, table.remove(p.trail) :: string, from)
		else
			Outfit.forget()
			send("try\t")
			shut()
			return
		end
	elseif hits.accept and n > 0 and group then
		table.insert(p.trail, p.way)
		Outfit.enter(p, group)
	elseif hits.accept and n > 0 then
		put(p.sel)
		shut()
	elseif hits.back then
		if p.find ~= "" or (p.moves and p.only ~= 0) then
			p.only = 0
			if p.moves then
				Outfit.enter(p, p.way)
			else
				search_in(p, "")
			end
		elseif #p.trail > 0 then
			local from = p.way
			Outfit.enter(p, table.remove(p.trail) :: string, from)
		else
			put(p.start)
			shut()
		end
	elseif hits.find then
		find()
	elseif (hits.star or (hits.undo and ui.pad)) and n > 0 and group == nil then
		Fav.flip_line(p, p.sel)
	elseif hits.redo and Fav.next_kind(p) ~= p.only then
		p.only = Fav.next_kind(p)
		search_in(p, p.find)
	elseif hits.reset and Fav.pictured(p) then
		ask_pictures(p)
	elseif p.tree or p.calm then
		-- Below: what the player rests on is shown, but not worn.
	elseif p.rest > 0.3 and n > 0 and not p.quiet and group == nil then
		put(p.sel) -- resting on a line shows it on the character
	end
	if p.tree then
		-- A model is shown in the first colour of it.
		local i: number? = if p.groups[p.sel] == nil then p.sel
			elseif p.models and Outfit.worn_of(p, p.groups[p.sel]) == nil then p.models[p.groups[p.sel]][1] else nil
		local shows = #p.show > 0 and not p.quiet and i ~= nil and not Outfit.worn(p.marks[i :: number])
		Outfit.look(p.way .. "/" .. p.sel, if shows then p.id .. "\t" .. p.numbers[i :: number] else "", dt)
	end
end

local function dialog_page(d: Dialog, dt: number)
	if pressed("up", 0.2, dt) then
		d.sel = (d.sel - 2) % #d.options + 1
	elseif pressed("down", 0.2, dt) then
		d.sel = d.sel % #d.options + 1
	end
	if hits.accept then
		ui.dialog = nil
		fresh_buttons()
		d.options[d.sel].run()
	elseif hits.back then
		fresh_buttons()
		d.back()
	end
end

local MOST_LETTERS = 32
local function add_letter(k: Keys, c: string)
	if #k.text < MOST_LETTERS then
		k.text ..= if k.shift then string.upper(c) else string.lower(c)
		k.shift = false
	end
end
local function rub_letter(k: Keys)
	k.text = if #k.text > 0 then shorter(k.text) else ""
	k.shift = k.text == "" and not k.inline
end
local function keys_done(k: Keys)
	ui.keys = nil
	fresh_buttons()
	k.done(k.text)
end
-- One of the keys on the screen.
local function type_key(k: Keys, c: string)
	if c == "Shift" then
		k.shift = not k.shift
	elseif c == "Space" then
		if k.text ~= "" then
			add_letter(k, " ")
		end
	elseif c == "Delete" then
		rub_letter(k)
	elseif c == "Done" then
		keys_done(k)
	else
		add_letter(k, c)
	end
end

local function keys_page(k: Keys, dt: number)
	local before = k.text
	local function add(c: string)
		add_letter(k, c)
	end
	local function rub()
		rub_letter(k)
	end
	local function done()
		keys_done(k)
	end
	if k.inline and ui.pad and (hits.left or hits.right or hits.up or hits.down or hits.accept or hits.reset or hits.undo) then
		k.inline = false -- the controller was taken up: it needs the keyboard on the screen
		fresh_buttons()
	end
	local line = KEYBOARD[k.row]
	if k.inline then
		-- Up and down stay with the list; left and right would change a slider.
		for _, side in ipairs({ "left", "right" }) do
			held[side] = if held[side] then -1 else nil
			hits[side] = false
		end
	elseif pressed("left", 0.12, dt) then
		k.col = (k.col - 2) % #line + 1
	elseif pressed("right", 0.12, dt) then
		k.col = k.col % #line + 1
	elseif pressed("up", 0.15, dt) or pressed("down", 0.15, dt) then
		local to = (k.row - 1 + (if held.up then -1 else 1)) % #KEYBOARD + 1
		local part = (k.col - 0.5) / #line
		k.row = to
		k.col = math.floor(part * #KEYBOARD[to]) + 1
	end
	-- A real keyboard types too.
	for vk = 0x30, 0x5A do
		if (vk <= 0x39 or vk >= 0x41) and key_hit(vk) then
			k.shift = k.shift or key_down(0x10)
			add(string.char(vk))
			ui.pad = false
		end
	end
	for n = 0, 9 do
		if key_hit(0x60 + n) then -- the numbers beside the letters
			add(tostring(n))
		end
	end
	if (key_hit(0xBD) or key_hit(0x6D)) and k.text ~= "" then
		add("-")
	end
	if key_hit(0x20) and k.text ~= "" then
		add(" ")
	end
	if pressed("rub", 0.05, dt) then
		rub()
	end
	if pressed("reset", 0.1, dt) then
		rub()
	elseif hits.undo and k.text ~= "" then
		add(" ")
	elseif hits.capitals then
		k.shift = not k.shift
	elseif hits.save or (hits.accept and not ui.pad) then
		done()
		return
	elseif hits.accept then
		type_key(k, KEYBOARD[k.row][k.col])
		if ui.keys == nil then
			return
		end
	elseif hits.back then
		ui.keys = nil
		fresh_buttons()
		k.back()
		return
	end
	typed(k, before)
end

-- The mouse ---------------------------------------------------------------------

-- A place on the screen that can be clicked. The drawing lists them anew each time, what lies on top last.
type Zone = { x: number, y: number, w: number, h: number, click: (() -> ())?, over: (() -> ())?, drag: ((number) -> ())?,
	fall: ((number) -> ())?, -- like drag, with the pointer's height
	pull: Row? } -- a row that can be dragged to another place: it is clicked when the button is let go
local zones: { Zone } = {}
local clip_top, clip_end = 0, 1080 -- where the list that is being drawn can be seen
local dragged: Zone? = nil

local function zone(x: number, y: number, w: number, h: number, click: (() -> ())?, over: (() -> ())?, drag: ((number) -> ())?,
	fall: ((number) -> ())?, pull: Row?)
	local top, foot = math.max(y, clip_top), math.min(y + h, clip_end)
	if foot > top then
		table.insert(zones, { x = x, y = top, w = w, h = foot - top, click = click, over = over, drag = drag, fall = fall, pull = pull })
	end
end

local function under(): Zone?
	if ui.mouse then
		for i = #zones, 1, -1 do
			local z = zones[i]
			if mouse.x >= z.x and mouse.x < z.x + z.w and mouse.y >= z.y and mouse.y < z.y + z.h then
				return z
			end
		end
	end
	return nil
end

local PX, PW = 48, 600 -- the panel's left edge and width
local FIND_Y = 226 -- the search field
local pick_scroll = 0.0

local LIST_Y, LIST_END = 284, 926 -- where the list begins and ends; the outfit menu's begins higher

-- A row on its way to another place. `to`: the line that it would go before, once it has moved.
type Pull = { row: Row, y: number, click: (() -> ())?, to: number? }
local pull: Pull? = nil

local function pull_tick(p: Pull)
	local from, last = 0, 0
	for i, r in ipairs(rows) do
		if has(r, "d") then
			last = i -- they come first
		end
		if r.id == p.row.id then
			from = i
		end
	end
	if from == 0 or covered() or ui.pick then
		pull = nil
	elseif mouse.down == 0 then
		pull = nil
		local to = p.to
		if to == nil then
			if p.click then
				p.click()
			end
		else
			ui.sel[sel_key()] = p.row.id
			local at = if to > from then to - 1 else to
			if at ~= from then
				send("move\t" .. p.row.id .. "\t" .. (at - 1))
			end
		end
	elseif p.to or math.abs(mouse.y - p.y) > 14 then
		ui.loose = true
		if mouse.y < LIST_Y + 30 then
			ui.scroll -= 9
		elseif mouse.y > LIST_END - 30 then
			ui.scroll += 9
		end
		ui.scroll = clamp(ui.scroll, 0, math.max(0, items_h - (LIST_END - LIST_Y)))
		p.to = clamp(math.floor((mouse.y - LIST_Y + ui.scroll) / ROW_H + 0.5) + 1, 1, last + 1)
	end
end

local function mouse_tick()
	local h = 1080
	local w = ui.w / (ui.h / 1080)
	local speed = SETTINGS.mouse_speed
	if ui.mouse then
		mouse.x = if speed == 1 then mouse.px * w else clamp(mouse.x + mouse.dx * w * speed, 0, w)
		mouse.y = if speed == 1 then mouse.py * h else clamp(mouse.y + mouse.dy * h * speed, 0, h)
	end
	local new = bit32.band(mouse.down, bit32.bnot(mouse.was))
	mouse.was = mouse.down
	local z = under()
	local beside = mouse.x > PX + PW + 32 and mouse.y < 1024 and (z == nil or z.click == nil)
	if new ~= 0 then
		ui.mouse, ui.pad = true, false
		local k = ui.keys
		if k and k.inline and mouse.y < 1024 and not (mouse.x < PX + PW and mouse.y >= FIND_Y and mouse.y < FIND_Y + 42) then
			ui.keys = nil -- a click anywhere else ends typing, and does what it does
			k.done(k.text)
		end
		if beside and not covered() and ui.make == nil then
			mouse.turning, Outfit.camera = true, true
		elseif z and bit(new, 1) then
			if z.drag or z.fall then
				dragged = z
			end
			if z.pull then
				pull = { row = z.pull, y = mouse.y, click = z.click, to = nil }
			elseif z.click then
				z.click()
			end
		end
	end
	if pull then
		pull_tick(pull)
	end
	if mouse.down == 0 then
		mouse.turning, dragged = false, nil
	elseif dragged and dragged.drag then
		dragged.drag(clamp((mouse.x - dragged.x) / dragged.w, 0, 1))
	elseif dragged and dragged.fall then
		dragged.fall(mouse.y)
	end
	if z and z.over and (mouse.dx ~= 0 or mouse.dy ~= 0) then
		z.over()
	end
	if mouse.wheel ~= 0 and not covered() and ui.make == nil then
		local notches = mouse.wheel / 120
		if ui.mouse and mouse.x > PX + PW + 32 then
			Outfit.camera, scene.placed = true, true
			scene.zoom = clamp(scene.zoom * math.exp(-notches * 0.12), 0.45, 1.9)
		else
			ui.loose = true
			if ui.pick then
				pick_scroll -= notches * 3 * ROW_H
			else
				ui.scroll -= notches * 3 * ROW_H
			end
		end
	end
end

-- After the camera has used them.
local function mouse_done()
	mouse.dx, mouse.dy, mouse.wheel, mouse.new_keys = 0, 0, 0, {}
	pad.new = 0
end

-- The app on the phone ---------------------------------------------------------

local gameui = vise.gameui :: any
local PHONE_BACK = vise.joaat("INPUT_CELLPHONE_CANCEL")
local app = {
	id = nil :: number?, -- VISE's number of the tile
	icon = nil :: string?,
	wait = 2.0, -- seconds until the next try to add it
	told = false,
	since = nil :: number?, -- the tile was pressed: the phone is being put away
	away = 0.0, -- when the phone was gone, 0 = still out
	back = false,
}

-- The first question to vi_body; the menu opens when it answers.
local function ask_open(from: string, solo: any?)
	Addon.solo = solo
	local why = why_not()
	log(string.format("open pressed (%s): %s", from, why or "asking the engine"))
	if why == nil then
		ui.asked = vise.time.clock()
		send(if solo then "open\talone" else "open")
	else
		Addon.solo = nil
		say(why)
	end
end

local function add_app()
	if app.icon == nil then
		local ok, key = pcall(gameui.picture_load, "racemenu/phone.png", "racemenu_phone")
		if ok and type(key) == "string" then
			app.icon = key
		end
	end
	local ok, id, why = pcall(gameui.phone.app_add, "racemenu", "RaceMenu", app.icon)
	if ok and type(id) == "number" then
		app.id = id
		log("the RaceMenu app is on the phone")
	elseif not app.told then
		app.told = true -- say it once, go on trying
		log("no app on the phone yet: " .. tostring(if ok then why else id))
	end
end

local function phone_tick(dt: number, now: number)
	if app.id == nil then
		app.wait -= dt
		if app.wait <= 0 then
			app.wait = 10
			add_app()
		end
		return
	end
	local ok, taps = pcall(gameui.phone.app_poll, app.id)
	if ok and type(taps) == "number" and taps > 0 and app.since == nil and ui.asked == 0 then
		local why = why_not()
		if why ~= nil then
			log("phone app pressed: " .. why)
			say(why)
			return
		end
		log("phone app pressed: putting the phone away")
		app.since, app.away, app.back = now, 0, false
	end
	local since = app.since
	if since == nil then
		return
	end
	local ok_open, out = pcall(gameui.phone.is_open)
	if ok_open and out == true then
		app.away = 0
		if now - since > 4 then
			app.since = nil
			log("the phone did not go away")
			say("Put the phone away and try again.")
			return
		end
		-- Press, release, press: the phone's own Back.
		app.back = not app.back
		if app.back then
			call("PAD::SET_CONTROL_VALUE_NEXT_FRAME", "i32,u32,f32->b", 0, PHONE_BACK, 1.0)
		end
	elseif app.away == 0 then
		app.away = now
	elseif now - app.away > 0.6 then -- the hand is down again
		app.since = nil
		ask_open("phone")
	end
end

-- Every tick ------------------------------------------------------------------

local said_hello = false

vise.events.on("racemenu.hello", function(payload: any)
	if said_hello then
		Addon.ready(if type(payload) == "table" and type(payload.from) == "string" then payload.from else nil)
	end
end)
for name, run in pairs({ page = Addon.on_page, set = Addon.on_set, remove = Addon.on_remove }) do
	vise.events.on("racemenu." .. name, function(payload: any)
		local ok, err = pcall(run :: any, payload)
		if not ok then
			log(name .. " failed: " .. string.sub(tostring(err), 1, 180))
		end
	end)
end
vise.events.on("racemenu.say", function(payload: any)
	say(if type(payload) == "table" then Addon.line(payload.text, 300) else "")
end)
vise.events.on("racemenu.open", function(payload: any)
	local p = if type(payload) == "table" then payload else {}
	Addon.ask = { open = true, page = Addon.line(p.page, 130), from = Addon.line(p.mod, 64), time = vise.time.clock() }
end)
vise.events.on("racemenu.close", function(payload: any)
	Addon.ask = { open = false, line = if type(payload) == "table" and payload.save == false then "close\tdiscard" else "close\tsave", time = 0 }
end)

function Addon.tick()
	Addon.sweep()
	if Addon.news and ui.open then
		Addon.build()
		if Addon.solo and Addon.at == nil then
			send("close\tsave") -- the mod took its pages away
		end
	end
	if Addon.showing and ui.open and (ui.pick == nil or ui.pick.hair == nil) then
		Addon.showing = false
		send("tried") -- the list was left, whichever way
	end
	if Addon.want and vise.time.clock() - Addon.want.time > 1.5 then
		Addon.want = nil
		say("This list needs a newer version of the body mod.")
	end
	local ask = Addon.ask
	if ask == nil then
		return
	elseif not ask.open then
		Addon.ask = nil
		if ui.open then
			send(ask.line)
		end
	elseif ui.open then
		Addon.ask = nil
		if Addon.solo and ask.page == "" then
			log("open: the menu of " .. Addon.solo.mod .. " is up")
		elseif ask.page ~= "" and not Outfit.on and ui.make == nil then
			local n = Addon.find_tab(ask.page)
			if n then
				ui.pick, ui.dialog = nil, nil
				go_tab(n)
			else
				Addon.go(ask.page)
			end
		end
	elseif not ask.asked and ui.asked == 0 then
		ask.asked = true
		ask_open("mod " .. ask.from, Addon.solo_of(ask.from, ask.page))
	elseif vise.time.clock() - ask.time > 4 then
		Addon.ask = nil
	end
end

local function tick(dt: number)
	if not vise.native.available() then
		return
	end
	local now = vise.time.clock()
	if not said_hello then
		said_hello = true
		ui.light = clamp(tonumber(vise.storage.get("racemenu.light")) or 1, 1, #LIGHTS)
		Outfit.by_model = vise.storage.get("racemenu.by_model") == true
		send("hello")
		Addon.ready()
	end
	Addon.tick()
	if scene.old_cam ~= nil and now > scene.old_until then
		drop_old_cam()
	end

	if not ui.open then
		if now < ui.block_until then
			for _, h in ipairs(BLOCK) do
				call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, false)
			end
		end
		local key = SETTINGS.open_key ~= 0 and vise.input.just_pressed(SETTINGS.open_key)
		if key and ui.asked == 0 then
			ask_open("key")
		end
		phone_tick(dt, now)
		if ui.asked > 0 and now - ui.asked > 3 then
			ui.asked, Addon.solo = 0, nil
			say("RaceMenu gets no answer. Are racemenu.asi and racemenu_core.asi (or vi_body.asi) in plugins?")
			log("no answer to open")
		end
		return
	end

	local free = Addon.solo ~= nil and Addon.at ~= nil and Addon.at.sticks == "camera"
	if free ~= ui.free then
		ui.free = free
		send("sticks\t" .. (if free then "1" else "0"))
	end
	for _, h in ipairs(BLOCK) do
		if not (free and LOOK[h]) then
			call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, false)
		end
	end
	ui.ping += dt
	if ui.ping >= 1 then
		ui.ping = 0
		send("ping")
	end
	-- No menu on the screen: no camera either.
	ui.undrawn += math.min(dt, 0.1)
	if ui.draw_error ~= "" or ui.undrawn > 2 then
		give_up(if ui.draw_error ~= "" then ui.draw_error else "the menu was not drawn for 2 seconds",
			"RaceMenu could not be drawn. vise.log says why.")
		return
	end
	if not ui.drawn then
		return
	end
	if Addon.solo == nil and not scene.on and (Outfit.camera or not Outfit.on or kv.away == "1") then
		start_scene()
	end
	ui.check += dt
	if ui.check >= 0.5 then
		ui.check = 0
		if why_not() ~= nil then
			send("close\tsave")
			on_close()
			return
		end
	end

	mouse_tick()
	read_buttons(dt)
	local typing = ui.keys
	if typing then
		keys_page(typing, dt)
	end
	if typing and not (typing.inline and ui.keys == typing) then
		-- the keyboard had this tick
	elseif ui.dialog then
		dialog_page(ui.dialog, dt)
	elseif ui.pick and ui.make then
		make_page(ui.pick, ui.make, dt)
	elseif ui.pick then
		pick_page(ui.pick, dt)
	else
		list_page(dt)
	end
	if ui.keys == nil and ui.make == nil and Addon.solo == nil then
		if hits.light or hits.shot or math.abs(pad_axis("RX")) > 0.3 or math.abs(pad_axis("RY")) > 0.3
			or key_down(0x41) or key_down(0x44) or key_down(0x57) or key_down(0x53) then
			Outfit.camera = true
		end
		if hits.light then
			set_light(ui.light + 1)
			say("Light: " .. string.lower(LIGHT_NAMES[ui.light]))
		end
		if hits.shot then
			local at = table.find(SHOT_ROUND, scene.shown) or 0
			ui.shot = SHOT_ROUND[at % #SHOT_ROUND + 1]
		end
	end
	local r = chosen()
	local id = if r then r.id else ""
	if id ~= ui.focus then
		ui.focus = id
		send("focus\t" .. id)
	end
	run_scene(dt)
	ask_pointer()
	mouse_done()
end

-- VISE stops a tick or a drawing that fails until the script is loaded again. That would leave the character
-- frozen in front of the menu's camera, so errors are caught here.
vise.on_tick(function(dt: number)
	local ok, err = pcall(tick, dt)
	if ok then
		return
	end
	if ui.open then
		give_up(tostring(err), "RaceMenu ran into an error and closed. vise.log says why.")
	elseif ui.draw_error ~= tostring(err) then
		ui.draw_error = tostring(err) -- say it once
		log("error: " .. string.sub(ui.draw_error, 1, 200))
	end
end)

vise.on_unload(function(reason: string)
	if reason == "shutdown" then
		return
	end
	if app.id ~= nil then
		pcall(gameui.phone.app_remove, app.id)
	end
	if app.icon ~= nil then
		pcall(gameui.picture_release, app.icon)
	end
	if ui.open then
		pcall(send, "close\tsave")
	end
	stop_scene(true)
	drop_old_cam()
end)

-- Drawing ---------------------------------------------------------------------

local g = vise.ui :: any
local U = 1.0 -- pixels per unit; the menu is laid out on a screen 1080 units high
type Ink = { number }
-- The colours of the game's wardrobe.
local WHITE: Ink = { 0.976, 0.976, 0.976 }
local GREY: Ink = { 0.66, 0.66, 0.70 }
local GOLD: Ink = { 1.00, 0.83, 0.39 }
local DARK: Ink = { 0.067, 0.067, 0.075 } -- what is written on white
local Ward = {
	navy = { 0.125, 0.125, 0.173 } :: Ink,
	tab = { 0.208, 0.208, 0.251 } :: Ink,
	line = { 0.42, 0.42, 0.47 } :: Ink,
	text = { 0.88, 0.88, 0.89 } :: Ink,
	amber = { 0.45, 0.23, 0.00 } :: Ink, -- gold, on white
	pick = table.clone(WHITE), -- what is chosen
	ink = table.clone(DARK), -- and what is written on it
	plain = nil :: any,
	painted = nil :: string?,
}

local function rect(x: number, y: number, w: number, h: number, c: Ink, a: number, round: number?)
	g.draw_rect(x * U, y * U, w * U, h * U, c[1], c[2], c[3], a, (round or 0) * U)
end

local function fade(x: number, y: number, w: number, h: number, c: Ink, a0: number, a1: number, down: boolean?)
	if g.draw_rect_gradient(x * U, y * U, w * U, h * U, c[1], c[2], c[3], a0, c[1], c[2], c[3], a1,
		if down then 1 else 0) == false then
		rect(x, y, w, h, c, (a0 + a1) / 2)
	end
end

local function text(x: number, y: number, s: string, px: number, c: Ink, a: number, weight: number?, align: number?)
	g.draw_text_px(x * U, y * U, s, px * U, c[1], c[2], c[3], a, weight or 0, align or 0)
end

local function wide(s: string, px: number, weight: number?): number
	local w = g.measure_text_px(s, px * U, weight or 0)
	return w / U
end

-- The colours, or those of a page that brings its own: `hex` in place of the gold and of the white of what is chosen, and
-- a little of it in the dark behind.
Ward.plain = { gold = table.clone(GOLD), navy = table.clone(Ward.navy), tab = table.clone(Ward.tab), line = table.clone(Ward.line), amber = table.clone(Ward.amber) }
function Ward.paint(hex: string?)
	if hex == Ward.painted then
		return
	end
	Ward.painted = hex
	local n = tonumber(hex or "", 16) or 0
	local c: Ink = { math.floor(n / 65536) / 255, math.floor(n / 256) % 256 / 255, n % 256 / 255 }
	local light = 0.299 * c[1] + 0.587 * c[2] + 0.114 * c[3] > 0.6
	local plain = Ward.plain
	for i = 1, 3 do
		local function mix(a: number, part: number): number
			return a + (c[i] - a) * part
		end
		Ward.pick[i] = if hex then c[i] else WHITE[i]
		Ward.ink[i] = if hex and not light then WHITE[i] else DARK[i]
		GOLD[i] = if hex then mix(1, if light then 1 else 0.6) else plain.gold[i]
		Ward.amber[i] = if hex and not light then mix(1, 0.2) else plain.amber[i]
		Ward.navy[i] = if hex then mix(plain.navy[i], 0.16) * 0.8 else plain.navy[i]
		Ward.tab[i] = if hex then mix(plain.tab[i], 0.22) else plain.tab[i]
		Ward.line[i] = if hex then mix(plain.line[i], 0.3) else plain.line[i]
	end
end

-- The chosen line: white, and thinner towards its end.
function Ward.chosen(x: number, y: number, w: number, h: number)
	local c = Ward.pick
	rect(x, y, w * 0.5, h, c, 1)
	fade(x + w * 0.5, y, w * 0.5, h, c, 1, 0.58)
	g.draw_rect_outline(x * U, y * U, w * U, h * U, c[1], c[2], c[3], 0.5, 0, 1 * U)
end

-- A leaning box, for the tabs.
function Ward.lean(x: number, y: number, w: number, h: number, c: Ink, a: number)
	local to = math.floor((x + w) * U + 0.5) / U -- on whole pixels, or its three parts show
	x = math.floor(x * U + 0.5) / U
	w = to - x
	local d = math.floor(h * 0.13 * U + 0.5) / U
	if g.draw_image("racemenu/lean-left.png", x * U, y * U, d * U, h * U, c[1], c[2], c[3], a) == false then
		rect(x, y, w, h, c, a)
		return
	end
	rect(x + d, y, w - 2 * d, h, c, a)
	g.draw_image("racemenu/lean-right.png", (x + w - d) * U, y * U, d * U, h * U, c[1], c[2], c[3], a)
end

-- The wardrobe's mark for what is worn.
function Ward.diamond(x: number, y: number, dark: boolean)
	local c = if dark then Ward.amber else GOLD
	if g.draw_image("racemenu/diamond.png", x * U, y * U, 12 * U, 12 * U, c[1], c[2], c[3], 1) == false then
		rect(x + 2, y + 2, 8, 8, c, 1, 4)
	end
end

local fitted: { [string]: string } = {}
local fitted_n = 0
-- The text, cut with "..." where it is wider than `room`.
local function fit(s: string, px: number, room: number, weight: number?): string
	local key = string.format("%s|%d|%d|%d", s, px, room, U * 1000)
	local known = fitted[key]
	if known then
		return known
	end
	local out = s
	if wide(s, px, weight) > room then
		while #out > 1 and wide(out .. "...", px, weight) > room do
			out = shorter(out)
		end
		out = string.gsub(out, "%s+$", "") .. "..."
	end
	if fitted_n > 600 then
		fitted, fitted_n = {}, 0
	end
	fitted[key] = out
	fitted_n += 1
	return out
end

local function wrap(s: string, px: number, room: number): { string }
	local lines, line = {}, ""
	for word in string.gmatch(s, "%S+") do
		local more = if line == "" then word else line .. " " .. word
		if wide(more, px) > room and line ~= "" then
			table.insert(lines, line)
			line = word
		else
			line = more
		end
	end
	if line ~= "" then
		table.insert(lines, line)
	end
	return lines
end

-- A button of the controller, or its key. Returns the width it took.
local KEY_NAMES: { [string]: string } = {
	A = "Enter", B = "Esc", X = "R", Y = "Z", RB = "Y", LT = "Q", RT = "E", L3 = "T", R3 = "V", VIEW = "F", MENU = "Tab",
	LB = "Shift", RS = "WASD", LR = "< >", STAR = "G",
}
local function button(name: string, x: number, y: number): number
	local kind = tostring(vise.input.pad_type())
	local ps = kind == "dualsense" or kind == "dualshock"
	local h = 26
	if not ui.pad then
		local s = KEY_NAMES[name] or name
		local w = math.max(h, wide(s, 16, 1) + 14)
		g.draw_rect_outline(x * U, y * U, w * U, h * U, WHITE[1], WHITE[2], WHITE[3], 0.7, 4 * U, 1.5 * U)
		text(x + w / 2, y + 4, s, 16, WHITE, 1, 1, 1)
		return w
	end
	if name == "A" or name == "B" or name == "X" or name == "Y" then
		rect(x, y, h, h, WHITE, 0.95, h / 2)
		local cx, cy, r = x + h / 2, y + h / 2, 6
		if not ps then
			text(cx, y + 3, name, 19, DARK, 1, 2, 1)
			return h
		end
		local function l(x1: number, y1: number, x2: number, y2: number)
			g.draw_line((cx + x1) * U, (cy + y1) * U, (cx + x2) * U, (cy + y2) * U, DARK[1], DARK[2], DARK[3], 1, 2.4 * U)
		end
		if name == "A" then
			l(-r, -r, r, r)
			l(-r, r, r, -r)
		elseif name == "B" then
			g.draw_rect_outline((cx - 7) * U, (cy - 7) * U, 14 * U, 14 * U, DARK[1], DARK[2], DARK[3], 1, 7 * U, 2.4 * U)
		elseif name == "X" then
			g.draw_rect_outline((cx - r) * U, (cy - r) * U, 2 * r * U, 2 * r * U, DARK[1], DARK[2], DARK[3], 1, 0, 2.4 * U)
		else
			l(0, -7, 7, 5)
			l(7, 5, -7, 5)
			l(-7, 5, 0, -7)
		end
		return h
	end
	local s = name
	if name == "LR" then
		-- A cross with its left and right arms lit.
		rect(x + 9, y + 1, 8, 24, WHITE, 0.4, 2)
		rect(x + 1, y + 9, 24, 8, WHITE, 0.95, 2)
		return h
	elseif ps then
		local names: { [string]: string } =
			{ LB = "L1", RB = "R1", LT = "L2", RT = "R2", VIEW = "Create", MENU = "Options", RS = "R" }
		s = names[name] or name
	elseif name == "RS" then
		s = "RS"
	elseif name == "VIEW" then
		s = "View"
	elseif name == "MENU" then
		s = "Menu"
	end
	local round = name == "RS" or name == "L3" or name == "R3"
	local w = if round then h else math.max(34, wide(s, 16, 2) + 14)
	rect(x, y + (if round then 0 else 2), w, if round then h else h - 4, WHITE, 0.95, if round then h / 2 else 5)
	text(x + w / 2, y + (if round then 6 else 4), s, if round then 14 else 16, DARK, 1, 2, 1)
	return w
end


-- The button a hint stands for, by the name it is drawn under.
local HINTS: { [string]: string } = { A = "accept", B = "back", X = "reset", Y = "undo", RB = "redo", LT = "prev", RT = "next",
	L3 = "light", R3 = "shot", VIEW = "find", MENU = "save", N = "bare", M = "move", STAR = "star" }
local function button_zone(name: string, x: number, y: number, w: number, h: number)
	local bind = if y > 200 then HINTS[name] elseif name == "LB" then "prev" elseif name == "RB" then "next" else HINTS[name]
	if bind then
		zone(x, y, w, h, function()
			mouse.asked = bind
		end)
	end
end

local function hints(list: { { string } })
	local sw = ui.w / U
	rect(0, 1024, sw, 56, Ward.navy, if Outfit.on then 1 else 0.94)
	rect(0, 1024, sw, 1, WHITE, 0.2)
	local x = PX
	for _, p in ipairs(list) do
		local from = x
		x += button(p[1], x, 1039) + 8
		if p[3] then
			button_zone(p[1], from, 1026, x - from, 54)
			from = x
			x += button(p[3], x, 1039) + 8
		end
		local hot = ui.mouse and mouse.y > 1026 and mouse.x >= from - 6 and mouse.x < x + wide(p[2], 22) + 6
			and HINTS[p[3] or p[1]] ~= nil
		text(x, 1040, p[2], 22, if hot then GOLD else WHITE, if hot then 1 else 0.9)
		x += wide(p[2], 22)
		button_zone(p[3] or p[1], from - 6, 1026, x - from + 12, 54)
		x += 22
	end
end

local function slider(r: Row, x: number, y: number, w: number, hot: boolean, a: number)
	local span = r.max - r.min
	if span <= 0 then
		return
	end
	local function at(v: number): number
		return x + w * clamp((v - r.min) / span, 0, 1)
	end
	local ink, gold = if hot then Ward.ink else WHITE, if hot then Ward.amber else GOLD
	rect(x, y + 17, w, 3, ink, 0.25 * a, 1.5)
	local from, to = at(r.base), at(r.at)
	rect(math.min(from, to), y + 17, math.abs(to - from), 3, if has(r, "c") then gold else ink, 0.85 * a, 1.5)
	rect(from - 1, y + 12, 2, 13, ink, 0.45 * a) -- where the game has it
	if has(r, "c") then
		rect(at(r.was) - 1, y + 13, 2, 11, gold, 0.6 * a) -- where it was
	end
	local k = if hot then 15 else 11
	rect(to - k / 2, y + 18.5 - k / 2, k, k, if hot then Ward.ink else GREY, a, k / 2)
end

-- The star of a line: gold on a favourite, grey where the pointer or the choice is. A click on it marks the line.
function Fav.draw(x: number, y: number, on: boolean, near: boolean, click: () -> (), dark: boolean?)
	local over = ui.mouse and not covered() and mouse.x >= x - 3 and mouse.x < x + 23 and mouse.y >= y - 5 and mouse.y < y + 25
	if on or near then
		local c = if on then (if dark then Ward.amber else GOLD) elseif dark then Ward.ink else WHITE
		g.draw_image("racemenu/star.png", x * U, y * U, 20 * U, 20 * U, c[1], c[2], c[3], if on then 1 elseif over then 0.8 else 0.3)
	end
	zone(x - 3, y - 5, 26, 30, click)
end

local function draw_row(r: Row, x: number, y: number, w: number, hot: boolean)
	local a = if has(r, "x") then 0.35 else 1
	local function take()
		ui.sel[sel_key()] = r.id
		ui.loose = true -- the list stays where it is under the pointer
	end
	zone(x, y, w, ROW_H, function()
		-- An outfit or a piece is shown by the first click and worn by the second one, as in the lists.
		local first = Outfit.on and not hot and (r.kind == "f" or (r.kind == "t" and string.sub(r.id, 1, 1) == "w" and (kv.find or "") ~= ""))
		take()
		if r.kind ~= "n" and not first then
			press_row(r)
		end
	end, nil, nil, nil, if has(r, "d") then r else nil)
	local near = ui.mouse and mouse.x >= x and mouse.x < x + w and mouse.y >= math.max(y, clip_top)
		and mouse.y < math.min(y + ROW_H, clip_end) and not covered()
	if hot then
		Ward.chosen(x, y, w, ROW_H)
	else
		if near then
			fade(x, y, w, ROW_H, WHITE, 0.10, 0.03)
		end
		fade(x, y + ROW_H - 1, w, 1, WHITE, 0.17, 0.02)
	end
	local ink, soft = if hot then Ward.ink else Ward.text, if hot then Ward.ink else GREY
	local mark = if has(r, "c") then (if hot then Ward.amber else GOLD) else ink
	local tx, ty = x + 30, y + ROW_H / 2 - 13.5
	if r.kind == "b" then
		text(tx, ty, fit(r.name, 24, 254), 24, ink, a)
		rect(x + 292, y + ROW_H / 2 - 4, 196, 8, ink, 0.2 * a, 4)
		local part = if r.max > r.min then clamp((r.at - r.min) / (r.max - r.min), 0, 1) else 0
		if part > 0 then
			rect(x + 292, y + ROW_H / 2 - 4, math.max(8, 196 * part), 8, if hot then Ward.amber else GOLD, 0.95 * a, 4)
		end
		text(x + w - 18, ty + 1, r.value, 22, soft, a, 0, 2)
	elseif r.kind == "n" then
		text(tx, ty, fit(r.name, 24, 254), 24, ink, a)
		-- What the ends are is written below the line, where the name does not say it.
		local ends = string.split(r.ends or "", "|")
		slider(r, x + 292, y + ROW_H / 2 - (if #ends == 2 then 27 else 19.5), 196, hot, a)
		if #ends == 2 then
			text(x + 292, y + ROW_H / 2 + 2, ends[1], 16, soft, a)
			text(x + 292 + 196, y + ROW_H / 2 + 2, ends[2], 16, soft, a, 0, 2)
		end
		if not has(r, "x") and r.max > r.min then
			local last = -1.0
			zone(x + 292, y, 196, ROW_H, take, nil, function(part)
				if part ~= last then
					last = part
					send(string.format("set\t%s\t%.5f", r.id, r.min + (r.max - r.min) * part))
				end
			end)
		end
		text(x + w - 18, ty + 1, r.value, 22, mark, a, 0, 2)
	else
		-- The name and the value share the line; the shorter one leaves its room to the other.
		local plain = r.kind == "a" or r.kind == "i" or r.kind == "f" or r.kind == "p" or (r.kind == "o" and (Outfit.on or (r.addon ~= nil and r.addon.calm)))
		local all = w - 48 - (if plain then 24 else 54)
		local value = if r.kind == "m" then MOVES[ui.move][1] elseif r.kind == "l" then LIGHT_NAMES[ui.light] else r.value
		value = fit(value, 22, math.max(if plain then 210 else 250, all - wide(r.name, 24)))
		local vw = if value == "" then 0 else wide(value, 22)
		text(tx, ty, fit(r.name, 24, math.max(254, all - vw)), 24, ink, a)
		if plain then
			text(x + w - 18, ty + 1, value, 22, if has(r, "c") then mark else soft, a, 0, 2)
			if has(r, "w") then
				Ward.diamond(x + w - 36 - vw, y + ROW_H / 2 - 6, hot)
			end
		else
			text(x + w - 38, ty + 1, value, 22, mark, a, 0, 2)
			if hot or near then
				local left = x + w - 50 - vw
				text(x + w - 18, ty - 1, ">", 24, ink, 0.8, 0, 2)
				text(left, ty - 1, "<", 24, ink, 0.8, 0, 2)
				for _, side in ipairs({ { x + w - 38, 38, 1 }, { left - 26, 32, -1 } }) do
					zone(side[1], y, side[2], ROW_H, function()
						take()
						step_row(r, side[3], if key_down(0x10) then 0 else 1)
					end)
				end
			end
		end
	end
	if r.part then
		return -- it is no row of the page
	end
	Fav.draw(x + 5, y + ROW_H / 2 - 10.5, Fav.has("rows", Fav.row(r)), hot or near, function()
		take()
		Fav.flip("rows", Fav.row(r), r.name)
	end, hot)
end

-- Keeps the chosen line in view; eased.
local function scroll_to(now: number, y: number, h: number, total: number): number
	local room = LIST_END - LIST_Y
	if ui.loose then
		return clamp(now, 0, math.max(0, total - room))
	end
	local want = clamp(now, y + h - room + 60, math.max(0, y - 90))
	want = clamp(want, 0, math.max(0, total - room))
	local d = want - now
	return if math.abs(d) < 0.5 then want else now + d * 0.25
end

-- The bar beside a list: a click brings the list there, and the handle can be pulled.
local function scroll_bar(at: number, total: number, put: (number) -> ())
	local room = LIST_END - LIST_Y
	if total <= room then
		return
	end
	local h = math.max(56, room * room / total)
	local top = LIST_Y + (room - h) * clamp(at / (total - room), 0, 1)
	local x = PX + PW + 8
	local pulled = dragged ~= nil and dragged.fall ~= nil
	local near = pulled or (ui.mouse and not covered() and mouse.x >= PX + PW and mouse.x < PX + PW + 32
		and mouse.y >= LIST_Y and mouse.y < LIST_END)
	rect(x, LIST_Y, 14, room, WHITE, if near then 0.18 else 0.12, 4)
	rect(x, top, 14, h, if pulled then GOLD else WHITE, if near then 0.95 else 0.6, 4)
	zone(PX + PW, LIST_Y, 32, room, function()
		ui.grab = if mouse.y >= top and mouse.y < top + h then mouse.y - top else h / 2
	end, nil, nil, function(y)
		ui.loose = true
		put(clamp((y - ui.grab - LIST_Y) / (room - h), 0, 1) * (total - room))
	end)
end

-- The search field over a list: always there, to be clicked and typed into.
local function find_field(now: string, hint: string)
	local k = ui.keys
	local on = k ~= nil and k.inline
	local y, h = FIND_Y, 42
	local near = ui.mouse and not covered() and mouse.x >= PX and mouse.x < PX + PW and mouse.y >= y and mouse.y < y + h
	rect(PX, y, PW, h, WHITE, if on then 0.14 elseif near then 0.11 else 0.07, 4)
	g.draw_rect_outline(PX * U, y * U, PW * U, h * U, (if on then GOLD else WHITE)[1], (if on then GOLD else WHITE)[2],
		(if on then GOLD else WHITE)[3], if on then 0.9 elseif near then 0.5 else 0.25, 4 * U, 1.5 * U)
	-- A magnifying glass.
	g.draw_rect_outline((PX + 17) * U, (y + 11) * U, 14 * U, 14 * U, GREY[1], GREY[2], GREY[3], 1, 7 * U, 2 * U)
	g.draw_line((PX + 29) * U, (y + 23) * U, (PX + 35) * U, (y + 29) * U, GREY[1], GREY[2], GREY[3], 1, 2.4 * U)
	zone(PX, y, PW, h, function()
		if not on then
			mouse.asked = "find"
		end
	end)
	local tx = PX + 46
	if now ~= "" then
		text(tx, y + 8, now, 24, WHITE, 1)
	elseif not on then
		text(tx, y + 9, hint, 22, GREY, 0.9)
	end
	if on and vise.time.clock() % 1 < 0.6 then
		rect(tx + (if now ~= "" then wide(now, 24) else 0) + 2, y + 8, 2, 26, WHITE, 0.95)
	end
	if now ~= "" then
		local cx, cy = PX + PW - 24, y + h / 2
		local hot = near and mouse.x >= PX + PW - 48
		for _, side in ipairs({ -1, 1 }) do
			g.draw_line((cx - 6) * U, (cy - 6 * side) * U, (cx + 6) * U, (cy + 6 * side) * U, WHITE[1], WHITE[2], WHITE[3], if hot then 1 else 0.6, 2.2 * U)
		end
		zone(PX + PW - 48, y, 48, h, function()
			ui.keys = nil
			if ui.pick then
				search_in(ui.pick, "")
				ui.pick.quiet = false
			else
				send("find\t")
			end
		end)
	elseif not on then
		button("VIEW", PX + PW - (if ui.pad then 72 else 40), y + 8)
	end
end

local function note(): string
	local tab = tabs[ui.tab + 1] or ""
	local r = chosen()
	if r and r.addon and r.addon.hint ~= "" then
		return r.addon.hint
	elseif (kv.find or "") ~= "" then
		return ""
	elseif Addon.at then
		return Addon.at.note
	end
	if tab == "Body" and kv.body_off == "1" then
		return "Jason's body is switched off in the mod's settings, so these do nothing now."
	end
	if tab == "Body" or tab == "Workout" or tab == "Presets" then
		local places = kv.places or ""
		if kv.engine == "alone" then
			return if places == "" then "This preset is not worn yet. Choose Wear This Body in Presets." else ""
		elseif places == "" then
			return "This preset is not in use yet. Use it as one of the four bodies in Presets."
		elseif places ~= "Default" then
			return "You edit your " .. places .. " body. " .. (if kv.workout == "1"
				then "In the game it shows as far as training has come."
				else "Workout Body is off, so the game does not show it.")
		elseif kv.workout == "1" then
			return "You edit your Default body. In the game, training is added on top."
		end
	end
	for _, r in ipairs(rows) do
		if has(r, "x") and r.addon == nil then
			return if kv.skin == "off"
				then "The grey sliders do not work with this version of the runtime."
				else "The grey sliders only work on the character's own head, not on a swapped one."
		end
	end
	if (tab == "Face" or tab == "Mouth") and kv.skin == "waiting" then
		return "The head is still being read. Its sliders start in a moment."
	end
	return ""
end

-- The wardrobe's title and tabs, over the whole width: its page is still there below.
-- The same in both menus: the menu on the left, which leads to the other one, and small at the right end of the tabs who it is.
function Outfit.names(menu: string, who: string, right: number, leads: string?)
	local w = wide(menu, 38, 2)
	local over = leads ~= nil and ui.mouse and not covered() and mouse.x >= PX + 12 and mouse.x < PX + 32 + w
		and mouse.y >= 66 and mouse.y < 108
	text(PX + 22, 64, menu, 38, if over then GOLD else WHITE, 1, 2)
	text(right, 78, string.upper(who), 19, GREY, 1, 1, 2)
	if leads then
		zone(PX + 12, 66, w + 20, 42, function()
			send(leads)
		end)
	end
end

function Outfit.head()
	local y, h = 120, 36
	local x = PX + 10 + button("LB", PX + 10, y + 5) + 12
	button_zone("LB", PX + 4, y - 6, x - PX - 10, h + 12)
	for i, name in ipairs(tabs) do
		local on = i - 1 == ui.tab and (kv.find or "") == ""
		local s = string.upper(name)
		local w = wide(s, 22, 2) + 34
		local over = ui.make == nil and not (on and ui.pick == nil) and ui.mouse and not covered() and mouse.x >= x and mouse.x < x + w
			and mouse.y >= y and mouse.y < y + h
		if on then
			Ward.lean(x, y, w, h, WHITE, 1)
		else
			Ward.lean(x, y, w, h, Ward.line, 0.9)
			Ward.lean(x + 1.2, y + 1, w - 2.4, h - 2, if over then Ward.line else Ward.tab, 1)
		end
		text(x + w / 2, y + 6, s, 22, if on then DARK else WHITE, 1, 2, 1)
		if ui.make == nil then
			zone(x, y - 6, w, h + 12, function()
				ui.pick = nil
				go_tab(i - 1)
			end)
		end
		x += w + 1
	end
	local from = x + 11
	x = from + button("RB", from, y + 5)
	button_zone("RB", from - 6, y - 6, x - from + 12, h + 12)
	-- A click on the menu's name leads to RaceMenu, as RaceMenu's leads here.
	Outfit.names("WARDROBE", kv.lead or "", x - 12, if ui.pick == nil then "racemenu" else nil)
end

-- Below the list: the place in it, and what is going on.
function Outfit.foot(at: number, of: number)
	local s = tostring(at)
	text(PX + 4, 940, s, 24, WHITE, 1)
	text(PX + 4 + wide(s, 24) + 14, 940, "/   " .. of, 24, GREY, 1)
	if (kv.busy or "") ~= "" then
		text(PX + PW - 4, 941, kv.busy .. "...", 21, GOLD, 0.95, 0, 2)
	elseif (kv.order or "") ~= "" and ui.mouse then
		text(PX + PW - 4, 941, "Drag to change the order", 21, GREY, 1, 0, 2)
	end
end

local function panel_head(title: string)
	if Outfit.on then
		Outfit.head()
		return
	end
	local solo = Addon.solo
	local own = if solo and Addon.at then Addon.root(Addon.at).menu else ""
	-- The wardrobe menu is the body mod's.
	Outfit.names(if solo then string.upper(if own ~= "" then own else solo.mod) else "RACEMENU", if solo then "" else kv.lead or "", PX + PW - 22,
		if ui.pick == nil and kv.engine ~= "alone" and solo == nil then "wardrobe" else nil)
	-- Categories
	local n = math.min(#tabs, 17) -- more do not fit: then those around the one that is up
	local skip = clamp(ui.tab - 8, 0, #tabs - n)
	local step = (PW - 88) / math.max(1, n)
	for i = skip + 1, skip + n do
		local name = tabs[i]
		local on = i - 1 == ui.tab and (kv.find or "") == ""
		local s = 26
		local cx = PX + 44 + step * (i - skip - 0.5)
		local over = ui.pick == nil and not on and ui.mouse and not covered() and math.abs(mouse.x - cx) < step / 2
			and mouse.y >= 112 and mouse.y < 164
		Ward.lean(cx - step / 2 - 1, 120, step - 1, 36, if on then Ward.pick else Ward.tab, if on then 1 elseif over then 1 else 0.8)
		local ink, shine = if on then Ward.ink else WHITE, if on or over then 1 else 0.62
		local page = Addon.tabs[i - #Addon.core.tabs]
		local icon = if page then page.icon else "racemenu/" .. string.lower(name) .. ".png"
		local ok = icon ~= "" and g.draw_image(icon, (cx - s / 2) * U, (138 - s / 2) * U, s * U, s * U,
			ink[1], ink[2], ink[3], shine)
		if ok == false then
			local whole_name = wide(name, 18, 1) < step - 20
			text(cx, if whole_name then 128 else 138 - s / 2, if whole_name then name else string.sub(name, 1, 2), if whole_name then 18 else 20, ink, shine, if whole_name then 1 else 2, 1)
		end
		if ui.pick == nil then
			zone(cx - step / 2, 112, step, 52, function()
				go_tab(i - 1)
			end)
			if over then
				text(cx, 166, name, 17, GREY, 1, 1, 1)
			end
		end
	end
	if #tabs > 1 then
		button("LT", PX + 10, 125)
		button("RT", PX + PW - 44, 125)
		button_zone("LT", PX, 112, 44, 52)
		button_zone("RT", PX + PW - 44, 112, 44, 52)
	end
	local t = string.upper(title)
	local tw = wide(t, 28, 1)
	text(PX + PW / 2, 182, t, 28, WHITE, 1, 1, 1)
	fade(PX + 30, 198, PW / 2 - tw / 2 - 50, 1, WHITE, 0, 0.6)
	fade(PX + PW / 2 + tw / 2 + 20, 198, PW / 2 - tw / 2 - 50, 1, WHITE, 0.6, 0)
end

local function bare_hint(): { string }
	local what = if kv.bare == "OFF" then "Clothes off" else "Clothes on"
	return if ui.pad then { "LB", what, "X" } else { "N", what }
end

local function move_hint(): { string }
	return if ui.pad then { "LB", "Animation", "Y" } else { "M", "Animation" }
end

local function draw_list()
	local find_text = kv.find or ""
	panel_head(if find_text ~= "" then "Search" elseif Addon.sub() then Addon.at.title else Addon.part or tabs[ui.tab + 1] or "")
	find_field(if ui.keys and ui.keys.live and ui.pick == nil then ui.keys.text else find_text, "Search everything")
	local r = chosen()
	for _, it in ipairs(items) do
		if it.row and r and it.row.id == r.id then
			ui.scroll = scroll_to(ui.scroll, it.y, it.h, items_h)
		end
	end
	if #rows == 0 then
		text(PX + PW / 2, LIST_Y + 60, if find_text ~= "" then "Nothing found" elseif Outfit.on then "Nothing here yet" else "", 22, GREY, 1, 0, 1)
	end
	g.push_clip_rect(PX * U, LIST_Y * U, PW * U, (LIST_END - LIST_Y) * U)
	clip_top, clip_end = LIST_Y, LIST_END
	for _, it in ipairs(items) do
		local y = LIST_Y + it.y - ui.scroll
		if y + it.h > LIST_Y and y < LIST_END then
			if it.row then
				draw_row(it.row, PX, y, PW, r ~= nil and it.row.id == r.id)
			else
				local s = string.upper(it.heading or "")
				text(PX + 22, y + 22, s, 18, GREY, 1, 1)
				local w = wide(s, 18, 1)
				fade(PX + 36 + w, y + 32, PW - 60 - w, 1, WHITE, 0.3, 0)
			end
		end
	end
	if pull and pull.to then
		local y = mouse.y - ROW_H / 2
		rect(PX + 24, y, PW - 60, ROW_H, Ward.navy, 0.92)
		text(PX + 48, y + ROW_H / 2 - 13.5, fit(pull.row.name, 24, PW - 110), 24, WHITE, 1)
		rect(PX + 8, LIST_Y + (pull.to - 1) * ROW_H - ui.scroll - 2, PW - 16, 4, GOLD, 1, 2)
	end
	g.pop_clip_rect()
	clip_top, clip_end = 0, 1080
	scroll_bar(ui.scroll, items_h, function(to)
		ui.scroll = to
	end)
	local s = if Outfit.on then "" else note()
	if Outfit.on then
		Outfit.foot(select(2, chosen()), #rows)
	end
	if s ~= "" then
		for i, line in ipairs(wrap(s, 21, PW - 44)) do
			text(PX + 22, 938 + (i - 1) * 26, line, 21, GOLD, 0.95)
		end
	end
	if covered() then
		return -- they have their own
	elseif ui.keys then
		hints({ { "A", "Done typing" }, { "B", "Clear the search" } })
		return
	end
	local list = {}
	if r then
		if r.kind == "p" or (Outfit.on and r.kind == "o") then
			table.insert(list, { "A", "Select" })
		elseif r.kind == "o" or r.kind == "m" then
			table.insert(list, { "A", "List" })
			if not (r.addon and r.addon.calm) then
				table.insert(list, { "LR", "Change" })
			end
		elseif r.kind == "n" then
			table.insert(list, { "LR", "Change" })
			table.insert(list, { "LB", "Fine" })
		elseif Addon.still(r) then
			-- it is only read
		elseif r.kind == "f" then
			table.insert(list, { "A", if has(r, "e") then "Save here" else "Wear" })
		elseif r.kind == "t" and string.sub(r.id, 1, 1) == "w" then
			table.insert(list, { "A", if r.value == "On" then "Remove" else "Wear" })
		else
			table.insert(list, { "A", if r.kind == "a" then "Select" else "Change" })
		end
		if Outfit.on then
			local square = Outfit.extra(r, "X")
			if square then
				table.insert(list, { "X", square })
			elseif r.kind == "o" and r.value ~= "" and not string.find(r.id, "^b%x") then
				table.insert(list, { "X", "Take off" })
			end
		elseif r.kind ~= "a" and r.kind ~= "p" and not Addon.still(r) and (r.addon == nil or r.addon.base ~= nil) then
			table.insert(list, { "X", "Reset" })
		end
	end
	local triangle = Outfit.extra(r, "Y")
	if triangle then
		table.insert(list, { "Y", triangle })
	elseif (kv.undo or "") ~= "" then
		table.insert(list, { "Y", "Undo" })
	end
	if Outfit.on then
		if (kv.bare or "") ~= "" then
			table.insert(list, bare_hint())
		end
		table.insert(list, { "MENU", "Options" })
		if not (ui.pick and ui.pick.moves) then
			table.insert(list, move_hint())
		end
		table.insert(list, { "VIEW", "Search" })
		table.insert(list, { "RS", "Camera" })
		table.insert(list, { "L3", "Light" })
		table.insert(list, { "B", if find_text ~= "" or (kv.page or "") ~= "" then "Back" else "Exit" })
		hints(list)
		return
	end
	if (kv.redo or "") ~= "" then
		table.insert(list, { "RB", "Redo" })
	end
	if (kv.bare or "") ~= "" then
		table.insert(list, bare_hint())
	end
	if Addon.solo == nil then
		table.insert(list, move_hint())
	end
	if r and r.part == nil then
		local what = if Fav.has("rows", Fav.row(r)) then "Remove favourite" else "Favourite"
		table.insert(list, if ui.pad then { "LB", what, "A" } else { "STAR", what })
	end
	table.insert(list, { "VIEW", "Search" })
	if Addon.solo == nil then
		table.insert(list, { "MENU", "Presets" })
		table.insert(list, { "RS", "Camera" })
		table.insert(list, { "R3", "View" })
		table.insert(list, { "L3", "Light: " .. string.lower(LIGHT_NAMES[ui.light]) })
	end
	table.insert(list, { "B", if find_text ~= "" or Addon.sub() or Addon.part then "Back" else "Done" })
	hints(list)
end

-- One picture of a sheet: the whole sheet is drawn, and what is beside the picture cut off.
local function draw_pic(q: Pic, x: number, y: number, w: number, h: number)
	local top, foot = math.max(y, clip_top), math.min(y + h, clip_end)
	if foot <= top then
		return
	end
	g.push_clip_rect(x * U, top * U, w * U, (foot - top) * U)
	-- A little larger than its place, so that the edges of its neighbours do not shine in.
	local bw, bh = w * 1.02, h * 1.02
	g.draw_image(q.file, (x - w * 0.01 - q.col * bw) * U, (y - h * 0.01 - q.row * bh) * U, bw * q.cols * U, bh * q.rows * U, 1, 1, 1, 1)
	g.pop_clip_rect()
end

local function draw_make(p: Picker, m: Make)
	panel_head(p.name)
	local y = LIST_Y + 40
	local i = clamp(m.i, 1, #m.list)
	text(PX + PW / 2, y, "Making pictures", 28, WHITE, 1, 2, 1)
	text(PX + PW / 2, y + 48, fit(p.names[m.list[i]], 24, PW - 80), 24, GOLD, 1, 0, 1)
	rect(PX + 60, y + 100, PW - 120, 6, WHITE, 0.15, 3)
	rect(PX + 60, y + 100, (PW - 120) * (i - 1) / #m.list, 6, WHITE, 0.9, 3)
	text(PX + 60, y + 118, string.format("%d / %d", i, #m.list), 20, GREY, 1)
	if i > 3 then
		local left = (vise.time.clock() - m.began - m.settle) / (i - 1) * (#m.list - i + 1)
		text(PX + PW - 60, y + 118, if left < 60 then string.format("%d s left", math.ceil(left)) else string.format("%d min left", math.ceil(left / 60)),
			20, GREY, 1, 0, 2)
	end
	if m.step == "away" then
		text(PX + PW / 2, y + 170, "It goes on when the game is in front.", 20, GREY, 1, 0, 1)
	end
	hints({ { "B", "Stop" } })
end

local pick_shown: Picker? = nil
local function draw_pick(p: Picker)
	local title = if p.only > 0 then Fav.kind_name(p, p.only) elseif p.way ~= "" then string.match(p.way, "[^>]+$") or p.name else p.name
	panel_head(title)
	find_field(p.find, if Outfit.on then "Search in " .. title else "Search in this list")
	if vise.time.clock() < p.asked then
		return -- whether there are pictures is known in a moment
	end
	local grid = has_grid(p)
	local across, high = if grid then GRID else 1, if grid then CELL_H else ROW_H
	local at = table.find(p.show, p.sel) or 1
	local lines = math.ceil(#p.show / across)
	local line = math.ceil(at / across)
	local total = lines * high
	if pick_shown ~= p then
		pick_shown = p
		ui.loose = false
		pick_scroll = clamp((line - (if grid then 2 else 8)) * high, 0, math.max(0, total - (LIST_END - LIST_Y)))
	end
	pick_scroll = scroll_to(pick_scroll, (line - 1) * high, high, total)
	if #p.show == 0 then
		text(PX + PW / 2, LIST_Y + 60, "Nothing found", 22, GREY, 1, 0, 1)
	end
	g.push_clip_rect(PX * U, LIST_Y * U, PW * U, (LIST_END - LIST_Y) * U)
	clip_top, clip_end = LIST_Y, LIST_END
	local first = math.floor(pick_scroll / high) * across + 1
	for n = first, math.min(#p.show, first + (math.ceil((LIST_END - LIST_Y) / high) + 1) * across - 1) do
		local i = p.show[n]
		local y = LIST_Y + (math.ceil(n / across) - 1) * high - pick_scroll
		local x = PX + (n - 1) % across * CELL
		local w = if grid then CELL else PW
		local hot = i == p.sel
		local near = ui.mouse and mouse.x >= x and mouse.x < x + w and mouse.y >= math.max(y, LIST_Y)
			and mouse.y < math.min(y + high, LIST_END) and not covered()
		-- The first click puts it on, the second one takes it.
		zone(x, y, w, high, function()
			ui.loose = true
			p.quiet = false
			if p.groups[i] or p.numbers[i] == Addon.MORE then
				p.sel = i
				mouse.asked = "accept"
			elseif p.sel == i then
				mouse.asked = "accept"
			else
				p.sel, p.rest = i, 1
			end
		end)
		local more = p.numbers[i] == Addon.MORE
		local out = p.hair and not more and not p.hair.adding and not p.hair.has[p.hair.keys[i]] -- taken out just now
		local ink = if not hot then (if out then GREY else Ward.text) elseif grid then WHITE else Ward.ink
		local is_on = if p.models and p.groups[i] then Outfit.worn_of(p, p.groups[i]) ~= nil elseif p.tree then Outfit.worn(p.marks[i]) elseif p.hair then not more and p.groups[i] == nil and p.hair.has[p.hair.keys[i]] else i == p.on
		local star = Fav.has(Fav.of(p, i))
		local function flip()
			Fav.flip_line(p, i)
		end
		if grid then
			local pw, ph = CELL - 12, (CELL - 12) * 6 / 5
			local q = p.pics[p.marks[i]]
			rect(x + 6, y + 6, pw, ph, WHITE, 0.07)
			if q then
				draw_pic(q, x + 6, y + 6, pw, ph)
				if out then
					rect(x + 6, y + 6, pw, ph, DARK, 0.6)
				end
			elseif more then
				text(x + CELL / 2, y + 52, "+", 60, WHITE, 0.9, 0, 1)
			else
				text(x + CELL / 2, y + 74, "No picture", 16, GREY, 0.7, 0, 1)
			end
			if hot or near then
				g.draw_rect_outline((x + 5) * U, (y + 5) * U, (pw + 2) * U, (ph + 2) * U, WHITE[1], WHITE[2], WHITE[3], if hot then 1 else 0.45, 0,
					(if hot then 3 else 2) * U)
			end
			if is_on then
				rect(x + 12, y + 12, 12, 12, DARK, 0.8, 6)
				rect(x + 14, y + 14, 8, 8, GOLD, 1, 4)
			end
			if not more then
				if star or hot or near then
					rect(x + pw - 21, y + 9, 24, 24, DARK, 0.6, 12)
				end
				Fav.draw(x + pw - 19, y + 11, star, hot or near, flip)
			end
			text(x + CELL / 2, y + 10 + ph, fit(p.names[i], 17, CELL - 10, if hot then 1 else 0), 17, ink, 1, if hot then 1 else 0, 1)
		else
			if hot then
				Ward.chosen(x, y, w, ROW_H)
			else
				if near then
					fade(x, y, w, ROW_H, WHITE, 0.10, 0.03)
				end
				fade(x, y + ROW_H - 1, w, 1, WHITE, 0.17, 0.02)
			end
			local of = if p.models and p.groups[i] then #p.models[p.groups[i]] .. " colours" else ""
			text(x + 44, y + ROW_H / 2 - 13.5, fit(Outfit.line(p, i), 24, PW - (if of ~= "" then 200 else 104)), 24, ink, 1)
			if of ~= "" then
				text(x + w - 18, y + ROW_H / 2 - 12.5, of, 22, if hot then Ward.ink else GREY, 1, 0, 2)
			end
			if p.groups[i] == nil and not more then
				Fav.draw(x + w - 38, y + ROW_H / 2 - 10.5, star, hot or near, flip, hot)
			end
			local how = if p.moves and p.groups[i] == nil and p.moves[i].file then Outfit.tried[p.moves[i].file] else nil
			if is_on then
				Ward.diamond(x + 19, y + ROW_H / 2 - 6, hot)
			elseif how then -- green: it plays, red: it does not
				rect(x + 21, y + ROW_H / 2 - 4, 8, 8, if how == "plays" or how == "shown" then Outfit.GOOD else Outfit.BAD, 1, 4)
			end
		end
	end
	g.pop_clip_rect()
	clip_top, clip_end = 0, 1080
	scroll_bar(pick_scroll, total, function(to)
		pick_scroll = to
	end)
	local count = string.format("%d / %d", if #p.show > 0 then at else 0, #p.show)
	if Outfit.on then
		Outfit.foot(if #p.show > 0 then at else 0, #p.show)
	else
		text(PX + PW - 22, 938, count, 20, GREY, 1, 0, 2)
	end
	local move = if p.moves and #p.show > 0 and p.groups[p.sel] == nil then p.moves[p.sel] else nil
	if move and move.file then -- its whole name in the files, on two lines, and how it went
		local file = move.file
		if Outfit.cut_of ~= file then
			Outfit.cut_of, Outfit.cut = file, if wide(file, 16) <= PW - 130 then #file else 0
			for at_end = 1, if Outfit.cut == 0 then #file else 0 do
				if string.find("@/_", string.sub(file, at_end, at_end), 1, true) and wide(string.sub(file, 1, at_end), 16) <= PW - 130 then
					Outfit.cut = at_end
				end
			end
		end
		local cut = Outfit.cut
		text(PX + 22, 934, string.sub(file, 1, cut), 16, GREY, 1)
		text(PX + 22, 953, fit(string.sub(file, cut + 1), 16, PW - 44), 16, GREY, 1)
		local how = Outfit.tried[file]
		text(PX + 22, 974, if how then Outfit.HOW[how] else "Not tried yet", 18, if how == nil then GREY elseif how == "plays" or how == "shown" then Outfit.GOOD else Outfit.BAD, 1)
	elseif grid and #p.show > 0 then
		text(PX + 6, 936, fit(p.names[p.sel], 22, PW - 60 - wide(count, 20), 1), 22, WHITE, 1, 1)
	elseif Fav.pictured(p) and p.have == 0 and p.groups[p.sel] == nil then
		text(PX + 22, 938, "No pictures of these yet.", 20, GOLD, 0.95)
	end
	if covered() then
		return -- they have their own
	elseif ui.keys then
		hints({ { "A", "Done typing" }, { "B", "Clear the search" } })
		return
	end
	if p.tree then
		local group = p.groups[p.sel] ~= nil
		local list = {}
		if #p.show > 0 then
			table.insert(list, { "A", if group then "Select" elseif Outfit.worn(p.marks[p.sel]) and not p.outfits then "Remove" else "Wear" })
			if not group then
				table.insert(list, { if ui.pad then "Y" else "STAR", if Fav.has(Fav.of(p, p.sel)) then "Remove favourite" else "Favourite" })
			end
		end
		if (kv.bare or "") ~= "" then
			table.insert(list, bare_hint())
		end
		table.insert(list, { "MENU", "Options" })
		if not (ui.pick and ui.pick.moves) then
			table.insert(list, move_hint())
		end
		table.insert(list, { "VIEW", "Search" })
		table.insert(list, { "RS", "Camera" })
		table.insert(list, { "B", "Back" })
		hints(list)
		return
	end
	local list = { { "A", if p.calm or (p.moves and p.groups[p.sel]) then "Select" else "Take it" },
		{ "B", if p.find ~= "" then "Show all" elseif #p.trail > 0 then "Back" elseif p.calm then "Back" else "Leave it as it was" }, { "VIEW", "Search" } }
	local more = p.numbers[p.sel] == Addon.MORE or p.groups[p.sel] ~= nil
	if p.hair then
		local own = p.hair.has[p.hair.keys[p.sel]]
		list = { { "B", if p.find ~= "" or (p.only ~= 0 and next(p.groups) ~= nil) then "Show all" else "Back" }, { "VIEW", "Search" } }
		if #p.show > 0 then
			table.insert(list, 1, { "A", if more then "Select" elseif own then "Take out" elseif p.hair.adding then "Add" else "Put back" })
		end
	end
	if Fav.pictured(p) and (p.hair == nil or p.hair.adding) and p.groups[p.sel] == nil then
		table.insert(list, { "X", if p.have == 0 then "Make pictures" else "Pictures" })
	end
	if not Outfit.on then
		table.insert(list, { "LT", if grid then "Page" else "10 lines", "RT" })
	end
	if Outfit.on then
		table.insert(list, { "MENU", "Options" })
		if not (ui.pick and ui.pick.moves) then
			table.insert(list, move_hint())
		end
	end
	if #p.show > 0 and not more then
		table.insert(list, { if ui.pad then "Y" else "STAR", if Fav.has(Fav.of(p, p.sel)) then "Remove favourite" else "Favourite" })
	end
	if Fav.next_kind(p) ~= p.only and not Outfit.on then
		table.insert(list, { "RB", Fav.kind_name(p, Fav.next_kind(p)) })
	end
	if (kv.bare or "") ~= "" then
		table.insert(list, bare_hint())
	end
	if Addon.solo == nil then
		table.insert(list, { "RS", "Camera" })
	end
	hints(list)
end

-- A box in the middle of what the panel leaves free. Returns its left and top edge.
local function box(w: number, h: number): (number, number)
	local sw = ui.w / U
	local x = clamp((PX + PW + sw) / 2 - w / 2, 0, sw - w)
	local y = 540 - h / 2
	rect(x, y, w, h, Ward.navy, 0.98)
	g.draw_rect_outline(x * U, y * U, w * U, h * U, WHITE[1], WHITE[2], WHITE[3], 0.35, 0, 1 * U)
	return x, y
end

local function draw_dialog(d: Dialog)
	local lines = wrap(d.text, 19, 460)
	zones = {}
	local x, y = box(520, 104 + #lines * 26 + #d.options * 44)
	text(x + 260, y + 24, d.title, 28, WHITE, 1, 2, 1)
	for i, line in ipairs(lines) do
		text(x + 260, y + 48 + i * 26, line, 19, GREY, 1, 0, 1)
	end
	for i, o in ipairs(d.options) do
		local oy = y + 78 + #lines * 26 + (i - 1) * 44
		if i == d.sel then
			Ward.chosen(x + 30, oy, 460, 40)
		end
		zone(x + 30, oy, 460, 42, function()
			d.sel = i
			mouse.asked = "accept"
		end, function()
			d.sel = i
		end)
		local ink = if i == d.sel then Ward.ink else Ward.text
		text(x + 46, oy + 7, o.label, 22, ink, 1)
		if o.now then
			text(x + 476, oy + 9, fit(o.now, 19, 250), 19, if i == d.sel then Ward.ink else GREY, 1, 0, 2)
		end
	end
	hints({ { "A", "Select" }, { "B", "Back" } })
end

local function draw_keys(k: Keys)
	zones = {}
	local x, y = box(700, 420)
	text(x + 350, y + 22, k.title, 26, WHITE, 1, 2, 1)
	rect(x + 40, y + 70, 620, 46, WHITE, 0.08, 3)
	local tw = wide(k.text, 24)
	text(x + 56, y + 80, k.text, 24, WHITE, 1)
	if vise.time.clock() % 1 < 0.6 then
		rect(x + 58 + tw, y + 79, 2, 28, WHITE, 0.9)
	end
	for r, line in ipairs(KEYBOARD) do
		local w = 620 / #line
		for c, s in ipairs(line) do
			local kx, ky = x + 40 + (c - 1) * w, y + 136 + (r - 1) * 52
			local hot = r == k.row and c == k.col
			rect(kx + 3, ky, w - 6, 46, WHITE, if hot then 0.95 else 0.09, 3)
			zone(kx, ky, w, 50, function()
				local before = k.text
				type_key(k, s)
				if ui.keys == k then
					typed(k, before)
				end
			end, function()
				k.row, k.col = r, c
			end)
			local label = if #s == 1 and not k.shift then string.lower(s) else s
			local ink = if hot then DARK elseif s == "Shift" and k.shift then GOLD else WHITE
			text(kx + w / 2, ky + 10, label, if #s == 1 then 24 else 20, ink, 1, if hot then 2 else 0, 1)
		end
	end
	if ui.pad then
		hints({ { "A", "Type" }, { "X", "Delete" }, { "Y", "Space" }, { "LB", "Capitals" }, { "MENU", "Done" }, { "B", "Cancel" } })
	else
		hints({ { "A", "Done" }, { "B", "Cancel" } })
	end
end

local function draw_names()
	local x = ui.w / U - PX
	local function line(y: number, what: string, name: string, changed: boolean)
		local s = fit(name, 24, 360) .. (if changed then " *" else "")
		text(x + 1, y + 1, s, 24, DARK, 0.8, 1, 2)
		text(x, y, s, 24, if changed then GOLD else WHITE, 1, 1, 2)
		local w = wide(s, 24, 1) + 12
		text(x - w + 1, y + 4, what, 20, DARK, 0.8, 0, 2)
		text(x - w, y + 3, what, 20, { 0.8, 0.8, 0.78 }, 1, 0, 2)
	end
	line(64, "Body", kv.body or "", kv.body_changed == "1")
	line(94, "Face", kv.face or "", kv.face_changed == "1")
end

local function draw_pointer()
	local x, y = mouse.x, mouse.y
	if g.draw_image("racemenu/pointer.png", x * U, y * U, 30 * U, 30 * U, 1, 1, 1, 1) == false then
		rect(x - 4, y - 4, 9, 9, DARK, 1, 4.5)
		rect(x - 3, y - 3, 7, 7, WHITE, 1, 3.5)
	end
end

-- The timer of a clip, under the character.
function Outfit.timer()
	local c = Outfit.clip
	if c == nil or vise.time.clock() - c.at > 0.3 then
		return
	end
	local x, y = (PX + PW + ui.w / U) / 2, 942
	rect(x - 170, y, 340, 66, Ward.navy, 0.94)
	if c.p < 0 then
		text(x, y + 20, "The game gives no time for this one.", 18, WHITE, 1, 0, 1)
		return
	end
	text(x + 6, y + 8, string.format("%.2f", c.p * c.long), 42, WHITE, 1, 1, 2)
	text(x + 16, y + 22, string.format("/ %.2f s", c.long), 26, GREY, 1)
	rect(x - 170, y + 62, 340 * clamp(c.p, 0, 1), 4, GOLD, 1)
end

local function draw_menu()
	zones = {}
	clip_top, clip_end = 0, 1080
	Ward.paint(if Addon.at and not Outfit.on then Addon.at.color else nil)
	LIST_Y, FIND_Y = if Outfit.on then 240 else 284, if Outfit.on then 178 else 226
	if Outfit.on then
		-- Nothing of the wardrobe's own page may shine through.
		rect(0, 0, ui.w / U, 164, Ward.navy, 1)
		rect(0, 164, PX + PW + 32, 860, Ward.navy, 1)
		fade(PX + PW + 32, 164, 150, 860, Ward.navy, 1, 0)
	else
		fade(0, 0, PX + PW + 20, 1080, Ward.navy, 0.97, 0.9)
	end
	if ui.pick and ui.make then
		draw_make(ui.pick, ui.make) -- nothing else: what lies over the character would be in the picture
		return
	end
	if not Outfit.on then
		fade(PX + PW + 20, 0, 160, 1080, Ward.navy, 0.9, 0)
	end
	if ui.pick then
		draw_pick(ui.pick)
	else
		draw_list()
	end
	if not Outfit.on and Addon.solo == nil then
		draw_names()
	end
	Outfit.timer()
	if ui.keys and not ui.keys.inline then
		draw_keys(ui.keys)
	elseif ui.dialog then
		draw_dialog(ui.dialog)
	end
	if ui.mouse then
		if not mouse.real then
			draw_pointer()
		end
	end
end

local function draw_toast(left: number)
	local a = clamp(left * 2, 0, 1)
	local full = ui.w / U
	local cx = if ui.open then (PX + PW + full) / 2 else full / 2
	local lines = wrap(ui.toast, 21, 620)
	local w = 0
	for _, line in ipairs(lines) do
		w = math.max(w, wide(line, 21))
	end
	local y = if ui.open and Outfit.on then 186 else 150 -- below the wardrobe's tabs
	rect(cx - w / 2 - 24, y, w + 48, 22 + #lines * 28, Ward.navy, 0.94 * a)
	for i, line in ipairs(lines) do
		text(cx, y - 16 + i * 28, line, 21, WHITE, a, 0, 1)
	end
end

vise.ui.on_hud(function()
	local sw, sh = vise.ui.viewport_size()
	if sw <= 0 or sh <= 0 then
		return
	end
	ui.w, ui.h = sw, sh
	U = sh / 1080
	if ui.open and ui.draw_error == "" then
		local ok, err = pcall(draw_menu)
		if ok then
			ui.drawn, ui.undrawn = true, 0
		else
			ui.draw_error = tostring(err) -- the next tick closes the menu
		end
	end
	local left = ui.toast_until - vise.time.clock()
	if left > 0 and ui.make == nil and not pcall(draw_toast, left) then
		ui.toast_until = 0
	end
end)
