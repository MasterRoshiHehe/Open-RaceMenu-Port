--!strict
-- RaceMenu for other mods: pages and rows of your own in the menu. docs/API.md explains all of it.
--
--	local RaceMenu = require("racemenu")
--	local page = RaceMenu.page({ mod = "my_mod", page = "main", title = "My Mod" })
--	page:slider("speed", { name = "Speed", min = 0, max = 2, step = 0.1, base = 1 }, function(value)
--		speed = value
--	end)
--	page:show()
--
-- It works in whatever order the scripts load, and does nothing where RaceMenu is not installed. This file is a copy: do
-- not change it, other mods use it as well.

local RaceMenu = {
	VERSION = 1, -- of the events it speaks
	ready = false, -- RaceMenu has answered
	engine = "", -- "alone", or "body" with the body mod; known once the menu was open
	opened = false,
	lead = "", -- "Lucia" or "Jason", the last one the menu was open for
}

export type Change = { how: string, old: any, option: string?, lead: string, page: string, row: string }
export type Style = {
	key: string, -- "ITEM:VARIANT" in hex: what `only` takes
	name: string,
	item: number,
	variant: number,
	pieces: { { item: number, variant: number, slot: number } }, -- the hair, and the flowers or bands that belong to it
}
export type Row = {
	id: string,
	value: any,
	set: (self: Row, value: any, text: string?) -> (),
	update: (self: Row, change: { [string]: any }) -> (),
}
export type Page = {
	key: string,
	group: (self: Page, name: string) -> (),
	slider: (self: Page, id: string, about: { [string]: any }, changed: ((number, Change) -> ())?) -> Row,
	switch: (self: Page, id: string, about: { [string]: any }, changed: ((boolean, Change) -> ())?) -> Row,
	list: (self: Page, id: string, about: { [string]: any }, changed: ((number, Change) -> ())?) -> Row,
	button: (self: Page, id: string, about: { [string]: any }, pressed: ((string) -> ())?) -> Row,
	bar: (self: Page, id: string, about: { [string]: any }) -> Row,
	text: (self: Page, id: string, about: { [string]: any }) -> Row,
	link: (self: Page, id: string, about: { [string]: any }) -> Row,
	hair: (self: Page, id: string, about: { [string]: any }, changed: ((Style, boolean, any) -> ())?) -> Row,
	row: (self: Page, id: string) -> Row?,
	clear: (self: Page) -> (),
	show: (self: Page) -> (),
	remove: (self: Page) -> (),
	open: (self: Page) -> (),
}

local pages: { any } = {}
local rows: { [string]: any } = {} -- by "mod/row"
local listeners: { [string]: { (any) -> () } } = { ready = {}, opened = {}, closed = {} }
local me = tostring(RaceMenu) -- so that an answer to this script does not make every other one send its pages again

local function log(text: string)
	vise.log("racemenu library: " .. string.sub(text, 1, 220))
end

local function emit(name: string, payload: { [string]: any })
	local ok, err = pcall(vise.events.emit :: any, "racemenu." .. name, payload)
	if not ok then
		log(name .. ": " .. tostring(err))
	end
end

-- An error in a mod's own function would take this library's ears away with it.
local function run(what: string, f: any, ...: any)
	if f then
		local ok, err = pcall(f, ...)
		if not ok then
			log(what .. ": " .. tostring(err))
		end
	end
end

-- An event of a script holds 4 KB in one string, 32 KB in all, and 512 values.
local MOST_TEXT, MOST_VALUES = 3500, 400

local function pieces(options: { any }): { string }
	local out, part = {}, ""
	for _, name in ipairs(options) do
		local s = string.gsub(tostring(name), "%c", " ")
		if #part + #s > MOST_TEXT then
			table.insert(out, part)
			part = s
		else
			part = if part == "" then s else part .. "\n" .. s
		end
	end
	table.insert(out, part)
	return out
end

local function send_options(row: any, list: { any })
	for i, part in ipairs(pieces(list) :: { string }) do
		emit("set", { mod = row.page.about.mod, row = row.id, options = part, more = i > 1 })
	end
	emit("set", { mod = row.page.about.mod, row = row.id, value = row.value, text = row.about.text })
end

local function send_page(page: any)
	local about: { [string]: any } = { api = RaceMenu.VERSION, from = me }
	for k, v in pairs(page.about) do
		about[k] = v
	end
	local list, values, size, later = {}, 0, 0, {}
	local function flush()
		about.rows = list
		emit("page", about)
		about = { mod = page.about.mod, page = page.about.page, more = true }
		list, values, size = {}, 0, 0
	end
	for _, row in ipairs(page.rows) do
		local one: { [string]: any } = { id = row.id, kind = row.kind, value = row.value }
		local n, bytes = 4, 80
		for k, v in pairs(row.about) do
			if k == "options" then
				local parts = pieces(v)
				if #parts > 1 then
					table.insert(later, row)
				else
					one.options = parts[1]
				end
			else
				one[k] = v
			end
		end
		for k, v in pairs(one) do
			n += 1
			bytes += #k + 8 + (if type(v) == "string" then #v * 1.1 else 12)
		end
		if #list > 0 and (values + n > MOST_VALUES or size + bytes > 12000) then
			flush()
		end
		table.insert(list, one)
		values += n
		size += bytes
	end
	flush()
	for _, row in ipairs(later) do
		send_options(row, row.about.options)
	end
end

local RowOf = {}
RowOf.__index = RowOf

-- Sets the row yourself. Your function is not called for it. `text` stands for the value in the menu until the next change.
function RowOf.set(self: any, value: any, text: string?)
	if value ~= nil then
		self.value = value
	end
	self.about.text = text
	if self.page.shown and RaceMenu.ready then
		emit("set", { mod = self.page.about.mod, row = self.id, value = value, text = text or "" })
	end
end

-- Changes what the row is like: name, hint, off, min, max, options, value.
function RowOf.update(self: any, change: { [string]: any })
	if change.only then
		change = table.clone(change)
		change.options, change.only = table.clone(change.only), nil
	end
	for k, v in pairs(change) do
		if k == "value" then
			self.value = v
		else
			self.about[k] = v
		end
	end
	if self.page.shown and RaceMenu.ready then
		local say: { [string]: any } = { mod = self.page.about.mod, row = self.id }
		for k, v in pairs(change) do
			if k ~= "options" then
				say[k] = v
			end
		end
		if change.options then
			send_options(self, change.options)
		end
		emit("set", say)
	end
end

local PageOf = {}
PageOf.__index = PageOf

local function add(page: any, kind: string, id: string, about: { [string]: any }?, f: any): any
	local key = page.about.mod .. "/" .. id
	assert(rows[key] == nil, "this mod has a row '" .. id .. "' already: ids are per mod, not per page")
	local own: { [string]: any } = {}
	for k, v in pairs(about or {}) do
		own[k] = v
	end
	if own.group == nil then
		own.group = page.heading
	end
	local value = own.value
	own.value, own.id, own.kind = nil, nil, nil
	if type(own.to) == "table" then
		own.to = own.to.key
	end
	if kind == "hair" then
		own.options, own.only = table.clone(own.only or {}), nil
	end
	if value == nil then
		value = if own.base ~= nil then own.base elseif kind == "switch" then false elseif kind == "list" then 1
			elseif kind == "text" then "" else own.min or 0
	end
	if kind == "list" and type(value) == "string" then
		value = table.find(own.options or {}, value) or 1
	end
	local row = setmetatable({ id = id, kind = kind, about = own, value = value, page = page, run = f }, RowOf)
	rows[key] = row
	table.insert(page.rows, row)
	return row
end

for _, kind in ipairs({ "slider", "switch", "list", "button", "bar", "text", "link", "hair" }) do
	(PageOf :: any)[kind] = function(self: any, id: string, about: { [string]: any }?, f: any)
		return add(self, kind, id, about, f)
	end
end

-- The heading for the rows after it.
function PageOf.group(self: any, name: string)
	self.heading = name
end

function PageOf.row(self: any, id: string): any
	local row = rows[self.about.mod .. "/" .. id]
	return if row and row.page == self then row else nil
end

-- Takes every row away, to add others and `show` the page again.
function PageOf.clear(self: any)
	for _, row in ipairs(self.rows) do
		rows[self.about.mod .. "/" .. row.id] = nil
	end
	self.rows, self.heading = {}, nil
end

-- Puts the page into the menu, as it is now. Call it after the last row, and again after rows were added or cleared.
function PageOf.show(self: any)
	if not self.shown then
		self.shown = true
		table.insert(pages, self)
	end
	if RaceMenu.ready then
		send_page(self)
	end -- otherwise when RaceMenu says that it is there
end

function PageOf.remove(self: any)
	local at = table.find(pages, self)
	if at then
		table.remove(pages, at)
		emit("remove", { mod = self.about.mod, page = self.about.page })
	end
	self.shown = false
end

-- Opens the menu on this page.
function PageOf.open(self: any)
	emit("open", { mod = self.about.mod, page = self.key })
end

-- about: mod, page, title; and if you like icon, order, lead, into, under, note, shot, behind.
function RaceMenu.page(about: { [string]: any }): Page
	for _, k in ipairs({ "mod", "page" }) do
		assert(type(about[k]) == "string" and string.match(about[k], "^[%w_%-%.]+$") and #about[k] <= 64,
			"RaceMenu.page needs " .. k .. ": letters, digits, _ - and .")
	end
	local own = {}
	for k, v in pairs(about) do
		own[k] = v
	end
	own.rows, own.more = nil, nil
	if type(own.under) == "table" then
		own.under = own.under.key
	end
	return setmetatable({ about = own, key = about.mod .. "/" .. about.page, rows = {}, shown = false, heading = nil }, PageOf) :: any
end

-- "opened" and "closed" of the menu: a table with lead; opened also has engine and outfits, closed has saved.
function RaceMenu.on(what: string, f: (any) -> ())
	assert(listeners[what], "RaceMenu.on knows ready, opened and closed")
	table.insert(listeners[what], f)
end

-- Opens the menu, on one of its own pages ("Hair") or on "mod/page". Without a name where it was last.
function RaceMenu.open(page: string?, mod: string?)
	emit("open", { page = page or "", mod = mod or "" })
end

function RaceMenu.close(save: boolean?)
	emit("close", { save = save ~= false })
end

-- A line on the screen, as the menu's own.
function RaceMenu.say(text: string)
	emit("say", { text = text })
end

vise.events.on("racemenu.ready", function(p: any)
	if type(p) ~= "table" or (p.to ~= nil and p.to ~= me) then
		return
	end
	RaceMenu.ready = true
	RaceMenu.opened = p.open == true
	if type(p.engine) == "string" and p.engine ~= "" then
		RaceMenu.engine = p.engine
	end
	for _, page in ipairs(table.clone(pages)) do
		send_page(page)
	end
	for _, f in ipairs(listeners.ready) do
		run("ready", f, p)
	end
end)

local function hex(s: string?): number
	return tonumber(s or "", 16) or 0
end

-- A style was put into a list of hairstyles, or taken out.
local function hair_changed(row: any, p: any)
	local key = tostring(p.style)
	local list = row.about.options
	if p.value then
		table.insert(list, key)
	else
		for i = #list, 1, -1 do
			local one = string.upper(tostring(list[i]))
			if one == key or one == string.sub(key, 1, 8) then
				table.remove(list, i)
			end
		end
	end
	local style: any = { key = key, name = p.option, item = hex(string.sub(key, 1, 8)), variant = hex(string.sub(key, 10)), pieces = {} }
	for item, variant, slot in string.gmatch(p.pieces or "", "(%x+):(%x+):(%x+)") do
		table.insert(style.pieces, { item = hex(item), variant = hex(variant), slot = hex(slot) })
	end
	run(row.page.key .. ", " .. row.id, row.run, style, p.value, p)
end

vise.events.on("racemenu.changed", function(p: any)
	local row = if type(p) == "table" then rows[tostring(p.mod) .. "/" .. tostring(p.row)] else nil
	if row and row.kind == "hair" then
		hair_changed(row, p)
	elseif row then
		row.value, row.about.text = p.value, nil
		run(row.page.key .. ", " .. row.id, row.run, p.value, p)
	end
end)

vise.events.on("racemenu.pressed", function(p: any)
	local row = if type(p) == "table" then rows[tostring(p.mod) .. "/" .. tostring(p.row)] else nil
	if row then
		run(row.page.key .. ", " .. row.id, row.run, p.text or "")
	end
end)

for _, what in ipairs({ "opened", "closed" }) do
	vise.events.on("racemenu." .. what, function(p: any)
		if type(p) ~= "table" then
			return
		end
		RaceMenu.opened = what == "opened"
		RaceMenu.lead = p.lead or RaceMenu.lead
		RaceMenu.engine = p.engine or RaceMenu.engine
		for _, f in ipairs(listeners[what]) do
			run(what, f, p)
		end
	end)
end

vise.on_unload(function(reason: string)
	if reason == "shutdown" then
		return
	end
	-- After a reload the new version has sent its pages already. Those are not ours any more, and stay.
	for _, page in ipairs(pages) do
		emit("remove", { mod = page.about.mod, page = page.about.page, from = me })
	end
end)

emit("hello", { from = me }) -- an answer comes at once if RaceMenu is running, or later when it starts

return RaceMenu
