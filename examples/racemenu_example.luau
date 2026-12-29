--!strict
-- An example for docs/API.md: a page of its own in RaceMenu, with one row of every kind, and one row on the menu's Body
-- page. Copy it into your scripts folder to see it. It changes nothing in the game: the rows only write to the log.

local RaceMenu = require("racemenu")

-- What the player chose is kept in this script's own storage.
local function kept(key: string, otherwise: any): any
	local v = vise.storage.get("example." .. key)
	return if v == nil then otherwise else v
end

local function keep(key: string, value: any)
	vise.storage.set("example." .. key, value)
	vise.log("racemenu example: " .. key .. " is " .. tostring(value))
end

local page = RaceMenu.page({
	mod = "racemenu_example", page = "main", title = "Example",
	note = "An example for people who make mods. Nothing on this page does anything.",
})

page:group("Things to change")
page:slider("speed", { name = "Speed", min = 0, max = 3, step = 0.1, base = 1, value = kept("speed", 1), unit = "x", decimals = 1 }, function(value)
	keep("speed", value)
end)
page:slider("strength", { name = "Strength", percent = true, base = 0.5, value = kept("strength", 0.5), low = "weak", high = "strong" }, function(value)
	keep("strength", value)
end)
page:switch("on", { name = "Switched on", value = kept("on", false), hint = "This line is the row's hint." }, function(value)
	keep("on", value)
	local strength = page:row("strength")
	if strength then
		strength:update({ off = not value })
	end
end)
page:list("style", { name = "Style", options = { "Straight", "Wavy", "Curly" }, value = kept("style", 1), shot = "face" }, function(value, change)
	keep("style", value)
	RaceMenu.say("You are on " .. tostring(change.option) .. ".")
end)

page:group("Things to read and press")
local level = page:bar("level", { name = "Level", min = 0, max = 10, value = kept("level", 3), decimals = 0, unit = " of 10" })
page:text("about", { name = "Made by", value = "the RaceMenu example" })
page:button("train", { name = "One level up" }, function()
	level:set((level.value + 1) % 11)
	keep("level", level.value)
end)
page:button("name", { name = "Write a name", ask = true }, function(text)
	keep("name", text)
end)
page:button("reset", { name = "Back to level 0", confirm = true }, function()
	level:set(0)
	keep("level", 0)
end)
page:show()

-- Rows on one of the menu's own pages.
local body = RaceMenu.page({ mod = "racemenu_example", page = "body", title = "From the example", into = "Body", shot = "legs" })
body:switch("extra", { name = "A row on the Body page", value = kept("extra", false) }, function(value)
	keep("extra", value)
end)
body:show()

RaceMenu.on("opened", function(menu)
	vise.log("racemenu example: the menu is open for " .. menu.lead)
end)
RaceMenu.on("closed", function(menu)
	vise.log("racemenu example: closed, " .. (if menu.saved then "saved" else "everything undone"))
end)
