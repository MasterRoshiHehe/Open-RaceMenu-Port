--!strict
-- Outfit menu for Leonida 0.1.1: opens RaceMenu's outfit pages in place of the wardrobe's own menu, and keeps the outfits
-- where the game keeps them.
--
-- vi_body.asi knows the clothes and puts them on, racemenu.luau draws the pages; both are needed. This script does what
-- only the game's own functions can: it saves, names, clears and marks the ten saved outfits, in the game's own slots, so
-- that its wardrobe, its trunk and its saves have them too.
--
-- Hold L1 (or Shift) while the wardrobe opens for the other menu, once: the game's own, or this one where it does not come
-- by itself. "Open the Game's Wardrobe" in the menu leads there as well.
--
-- Change a setting and save the file: VISE reloads the script at once.

local SETTINGS = {
	-- Open in place of the wardrobe. false: only with L1 or Shift held.
	in_place_of_wardrobe = true,
	-- Also outdoors, where the wardrobe is the trunk of a car. The game shows only the outfits in the trunk there.
	at_the_trunk = false,
}

local VERSION = "0.1.1"
local WEARS = 0xEBB951C3 -- the slot of what is worn when it is no saved outfit
local LASTING = 0x9D26590D -- the slot of what the character comes back to when that is no saved outfit
-- The ten saved outfits. Only these and LASTING may be what a character comes back to.
local SAVED = {
	[0x880274E1] = true, [0x9C0B9D3B] = true, [0x9DC7A0B3] = true, [0xB8A05664] = true, [0xCA6379EA] = true,
	[0xE251A9C6] = true, [0xFD375F91] = true, [0xFEFD631D] = true, [0x563E915A] = true, [0x6D89BEDC] = true,
}
-- Workout Wear, Swimwear, Bathrobe, Underwear, Nightwear: worn for a while. A character who should come back to one of
-- these is dressed again and again, twice a second.
local FOR_A_WHILE = { [0x41E5E6B6] = true, [0x44A72B72] = true, [0xE2C176D8] = true, [0x89DB5AEC] = true, [0x1116FCCB] = true }
local LEADS = { [0xD058819F] = "Lucia", [0x072B3FF4] = "Jason" }

local OutfitMenu = {}
-- Tests replace these.
OutfitMenu.hooks = {
	native = nil :: any, -- function(name, signature, ...) -> value; nil: the game
	send = nil :: any, -- function(line)
	log = nil :: any,
	held = nil :: any, -- function() -> boolean
}

local function log(text: string)
	if OutfitMenu.hooks.log then
		OutfitMenu.hooks.log(text)
	else
		vise.log("outfit_menu: " .. text)
	end
end

local function send(line: string)
	if OutfitMenu.hooks.send then
		OutfitMenu.hooks.send(line)
	else
		vise.events.emit("racemenu.cmd", { c = line })
	end
end

local function call(name: string, sig: string, ...: any): any
	local ok, v = pcall(OutfitMenu.hooks.native or vise.native.call :: any, name, sig, ...)
	if ok then
		return v
	end
	log(name .. " failed: " .. string.sub(tostring(v), 1, 150))
	return nil
end

local function is_valid(h: any): boolean
	if OutfitMenu.hooks.native then
		return h ~= nil
	end
	local ok, v = pcall(vise.native.handle_valid, h)
	return ok and v == true
end

-- The player's ped and which of the two leads it is.
local function player(): (any, number?)
	local ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if not is_valid(ped) then
		return nil, nil
	end
	local who = call("PLAYER::_GET_PLAYER_CHARACTER_HASH", "i32->u32", 0)
	return ped, if type(who) == "number" and LEADS[who] then who else nil
end

-- The jobs. Each gives nil when it is done, or why not ----------------------------

local function new_list(): number?
	local c = call("MISC::_REQUEST_OUTFIT_COLLECTION", "->i32")
	return if type(c) == "number" and c % 65536 ~= 65535 then c else nil
end

-- What the ped wears goes into the slot, by the engine's own copy.
local function copy_worn(ped: any, who: number, slot: number): string?
	local c = new_list()
	if c == nil then
		return "the game has no free outfit list right now"
	end
	local done = call("MISC::_COPY_PED_OUTFIT_TO_COLLECTION", "h,i32->b", ped, c) == true
		and call("MISC::_COPY_OUTFIT_COLLECTION_TO_PERSCHAR_OUTFIT", "u32,i32,u32->b", who, c, slot) == true
	call("MISC::_RELEASE_OUTFIT_COLLECTION", "i32->", c)
	return if done then nil else "the game did not take the outfit"
end

local function name(who: number, slot: number, label: number, number: number)
	call("PERSCHAR::_SET_SAVED_PERSCHAR_OUTFIT_SOURCE", "u32,u32,i32->", who, slot, number)
	call("PERSCHAR::_SET_SAVED_PERSCHAR_OUTFIT_TYPE", "u32,u32,u32->", who, slot, label)
end

-- 0: what is worn, 1: what the character comes back to.
local function set_active(who: number, slot: number, which: number)
	call("PERSCHAR::_SET_ACTIVE_PERSCHAR_OUTFIT_HASH", "u32,u32,i32->", who, slot, which)
end

local function wears_unsaved(ped: any, who: number): string?
	local why = copy_worn(ped, who, WEARS)
	if why == nil then
		set_active(who, WEARS, 0)
	end
	return why
end

-- What is worn is the outfit in this slot.
local function wears(ped: any, who: number, slot: number): string?
	if not SAVED[slot] then
		return wears_unsaved(ped, who)
	end
	set_active(who, slot, 1)
	set_active(who, slot, 0)
	return nil
end

-- Version 0.1.0 could leave a character coming back to an outfit that is worn for a while, and the save keeps that. As the
-- game does it for a look of its own: what is worn now is what the character comes back to. Not at the first sight of it:
-- just after loading a character may not have everything on yet.
local seen = 0
local function mend(ped: any, who: number)
	local slot = call("PERSCHAR::_GET_ACTIVE_PERSCHAR_OUTFIT_HASH", "u32,u32->u32", who, 1)
	seen = if FOR_A_WHILE[slot] then seen + 1 else 0
	if seen < 5 then
		return
	end
	seen = 0
	local why = copy_worn(ped, who, LASTING)
	if why == nil then
		set_active(who, LASTING, 1)
		set_active(who, LASTING, 0)
	end
	log(string.format("%s came back to %08x again and again: %s", LEADS[who], slot, why or "ended"))
end

local function hex(s: string?): number
	return tonumber(s or "", 16) or 0
end

type Job = (ped: any, who: number, a: { string }) -> string?
local LATER = "later" -- a job that goes on in the next tick
local giving = { key = "", missed = 0, list = {} :: { any } }
local checks: { any } = {} -- pieces to look at once more, a moment after they were added
local slots_told = false
-- For the log: in which slots the game keeps what is owned.
local function tell_slots()
	if slots_told then
		return
	end
	slots_told = true
	local n, seen, parts = call("VISE::_WARDROBE_ITEM_COUNT", "u32->u32", 0), {} :: { [number]: number }, {} :: { string }
	for i = 0, (tonumber(n) or 0) - 1 do
		local item = call("VISE::_WARDROBE_GET_ITEM", "u32,u32->u32", 0, i)
		local slot = if item then call("VISE::_WARDROBE_SLOT_OF", "u64->u32", item) else nil
		if type(slot) == "number" then
			seen[slot] = (seen[slot] or 0) + 1
		end
	end
	for slot, count in seen do
		table.insert(parts, string.format("%08x x%d", slot, count))
	end
	for i = 1, #parts, 12 do
		log("owned slots: " .. table.concat(parts, ", ", i, math.min(i + 11, #parts)))
	end
end

local JOBS: { [string]: Job } = {
	-- slot, label, number
	save = function(ped, who, a)
		local slot = hex(a[1])
		local why = copy_worn(ped, who, slot)
		if why == nil then
			if hex(a[2]) ~= 0 then
				name(who, slot, hex(a[2]), tonumber(a[3] or "") or 0)
			end
			why = wears(ped, who, slot)
		end
		return why
	end,
	name = function(_, who, a)
		name(who, hex(a[1]), hex(a[2]), tonumber(a[3] or "") or 0)
		return nil
	end,
	-- As the wardrobe's own Delete: an empty list takes the place of the old one.
	clear = function(_, who, a)
		local slot = hex(a[1])
		local old = call("PERSCHAR::_GET_HANDLE_OF_PERSCHAR_OUTFIT", "u32,u32->i32", who, slot)
		if type(old) ~= "number" then
			return "the game does not know this outfit"
		end
		local new = new_list()
		if new == nil then
			return "the game has no free outfit list right now"
		end
		if old ~= -1 then
			call("MISC::_RELEASE_OUTFIT_COLLECTION", "i32->", old) -- the game too does this before it puts the new one in
		end
		if call("PERSCHAR::_SET_HANDLE_OF_PERSCHAR_OUTFIT", "u32,i32,u32->b", who, new, slot) ~= true then
			return "the game did not clear it"
		end
		name(who, slot, 0, 0)
		return nil
	end,
	active = function(ped, who, a)
		return wears(ped, who, hex(a[1]))
	end,
	-- The game's own wardrobe gets the pieces, free. a: the ready-made outfit (or 0), then the pieces.
	-- _WARDROBE_ADD_ITEM is the native for the game's own clothes (_WARDROBE_GRANT only takes items a mod added). It takes
	-- 6 new ones a tick, so a long outfit goes on in the next tick.
	own = function(_, _, a)
		local key = table.concat(a, " ")
		if giving.key ~= key then
			giving.key, giving.missed, giving.list = key, 0, {}
			for h in string.gmatch(a[2] or "", "%x+") do
				table.insert(giving.list, { id = hex(h), piece = true })
			end
			table.insert(giving.list, { id = hex(a[1]), piece = false }) -- the outfit's own entry; without one it is listed by its pieces
		end
		tell_slots()
		local new = 0
		while new < 6 and #giving.list > 0 do
			local next_ = table.remove(giving.list, 1) :: any
			local id = next_.id
			if id ~= 0 and call("VISE::_WARDROBE_HAS_ITEM", "u32,u32->b", 0, id) ~= true then
				new += 1
				local slot = call("VISE::_WARDROBE_SLOT_OF", "u64->u32", id)
				if type(slot) ~= "number" then
					slot = 0 -- the game's "no slot"
				end
				local before = call("VISE::_WARDROBE_ITEM_COUNT", "u32->u32", 0)
				local added = call("VISE::_WARDROBE_ADD_ITEM", "u32,u32,u32->b", 0, id, slot)
				log(string.format("add %08x: slot_of %08x, answer %s, %s owned before", id, slot, tostring(added), tostring(before)))
				table.insert(checks, { id = id, wait = 2 })
				if added ~= true then
					log(string.format("the game did not take %08x", id))
					if next_.piece then
						giving.missed += 1
					end
				end
			end
		end
		if #giving.list > 0 then
			return LATER
		end
		giving.key = ""
		return if giving.missed == 0 then nil else string.format("the game did not take %d of the pieces", giving.missed)
	end,
	current = function(ped, who, _)
		return wears_unsaved(ped, who)
	end,
}

-- What vi_body says ---------------------------------------------------------------

local now = { open = false, outfit = false, wardrobe = false, job = "" }
local visited = false -- this wardrobe has had its menu
local told = "" -- the open menu, once it knows which outfit is active
local done_id, done_answer = "", ""

function OutfitMenu.on_state(payload: any)
	-- Everything needed stands at the top, so the first part of a long state is enough.
	if type(payload) ~= "table" or type(payload.t) ~= "string" or (tonumber(payload.i) or 1) ~= 1 then
		return
	end
	local kv: { [string]: string } = {}
	for line in string.gmatch(payload.t, "[^\n]+") do
		local k, v = string.match(line, "^([^\t]*)\t([^\t]*)")
		if k == "r" then
			break
		elseif k then
			kv[k] = v or ""
		end
	end
	now.open = kv.open == "1"
	now.outfit = kv.mode == "outfit"
	now.wardrobe = kv.wardrobe == "1"
	now.job = kv.job or ""
	if not now.open and not now.outfit then
		told = ""
		if not now.wardrobe then
			visited = false
		elseif visited and (kv.notice or "") ~= "" then
			local note = string.match(kv.notice, "^%d+ (.+)$")
			if note and note ~= OutfitMenu.note then
				OutfitMenu.note = note
				log("vi_body: " .. note)
			end
		end
	end
end
OutfitMenu.note = "" :: string

local function run_job()
	local id, verb, rest = string.match(now.job, "^(%S+) (%S+) ?(.*)$")
	if id == nil then
		return
	end
	if id ~= done_id then
		local ped, who = player()
		local why: string? = "only Lucia and Jason have saved outfits"
		if who ~= nil then
			local job = JOBS[verb]
			if job then
				local ok, v = pcall(job, ped, who, string.split(rest or "", " "))
				if ok and v == LATER then
					return -- not done yet: again next tick
				end
				why = if ok then v else tostring(v)
			else
				why = "outfit_menu.luau is older than vi_body.asi"
			end
		end
		log(string.format("%s %s: %s", verb, rest or "", why or "done"))
		done_id, done_answer = id :: string, if why == nil then "1" else "0 " .. string.sub(why, 1, 150)
	end
	send("done\t" .. id .. "\t" .. done_answer)
	now.job = "" -- the next state brings it again if the answer was lost
end

local function is_held(): boolean
	if OutfitMenu.hooks.held then
		return OutfitMenu.hooks.held()
	end
	return vise.input.pad_is_down("LB") or vise.input.is_key_down(0x10)
end

local MEND_EVERY = 2
local till_mend = MEND_EVERY

function OutfitMenu.tick(dt: number?)
	till_mend -= dt or 0
	if till_mend <= 0 then
		till_mend = MEND_EVERY
		local ped, who = player()
		if who ~= nil then
			mend(ped, who)
		end
	end
	for i = #checks, 1, -1 do
		local c = checks[i]
		c.wait -= dt or 0
		if c.wait <= 0 then
			table.remove(checks, i)
			log(string.format("later %08x: owned %s, %s owned in all", c.id, tostring(call("VISE::_WARDROBE_HAS_ITEM", "u32,u32->b", 0, c.id)), tostring(call("VISE::_WARDROBE_ITEM_COUNT", "u32->u32", 0))))
		end
	end
	if now.job ~= "" then
		run_job()
	end
	if now.open and now.outfit and told == "" then
		local _, who = player()
		if who ~= nil then
			told = "yes"
			local slot = call("PERSCHAR::_GET_ACTIVE_PERSCHAR_OUTFIT_HASH", "u32,u32->u32", who, 0)
			if type(slot) == "number" then
				send(string.format("active\t%08x", slot))
			end
		end
	end
	if now.wardrobe and not now.open and not visited then
		visited = true
		local open, why = SETTINGS.in_place_of_wardrobe, "switched off"
		if open and not SETTINGS.at_the_trunk then
			local ped = player()
			local inside = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", ped)
			if type(inside) == "number" and call("INTERIOR::IS_VALID_INTERIOR", "i32->b", inside) == false then
				open, why = false, "outdoors, at a trunk"
			end
		end
		if is_held() then
			open, why = not open, "L1 or Shift is held"
		end
		if open then
			log("the wardrobe is open: asking for the outfit menu")
			send("open\toutfit")
		else
			log("the game's own wardrobe stays: " .. why)
		end
	end
end

if not OutfitMenu.hooks.native and vise and vise.events and vise.on_tick then
	vise.events.on("racemenu.state", function(payload: any)
		OutfitMenu.on_state(payload)
	end)
	vise.on_tick(function(dt: number)
		if not vise.native.available() then
			return
		end
		-- VISE drops a tick that fails until the script is loaded again.
		local ok, err = pcall(OutfitMenu.tick, dt)
		if not ok then
			now.job, visited = "", true
			log("error: " .. string.sub(tostring(err), 1, 200))
		end
	end)
	-- After a reload of the script: the state once more.
	send("hello")
	log("version " .. VERSION .. " loaded")
end
