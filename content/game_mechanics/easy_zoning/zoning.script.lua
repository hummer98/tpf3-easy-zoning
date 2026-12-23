-- The two entry points of the game script (zoning.gs.lua). They only load
-- and save the state; what happens is in easy_zoning/game.lua, and every
-- game call in easy_zoning/world.lua.
--
-- The modules are loaded on first use and guarded: a missing file or a
-- changed interface leaves the zones as they are (and logs once) instead of
-- raising an error on every frame.
local P = "hummer_easy_zoning::/easy_zoning/"

local mods = nil
local function loadMods()
	if mods ~= nil then return mods or nil end
	local ok, res = pcall(function()
		return {
			game = require(P .. "game.lua"),
			world = require(P .. "world.lua"),
			zones = require(P .. "zones.lua"),
			patrol = require(P .. "patrol.lua"),
		}
	end)
	if ok then
		mods = res
	else
		mods = false
		print("[EasyZoning] the modules did not load: " .. tostring(res))
	end
	return mods or nil
end

-- Diagnostic counts for the probe (docs/e2e.md, state.diag): what the
-- entry points were called with and how the cache went, so an e2e can tell
-- apart why t does not move on (no update with dt > 0, current() reading
-- the state again every frame, an error caught). They live in this Lua
-- state only (a load starts them again) and a copy goes into s.diag at
-- every save, where the probe reads it without sending anything first.
-- Nothing here decides what the script does.
-- The game may run this script in more than one Lua state, each with its
-- own counts (and its own cache below): s.diag is the copy of the state
-- that saved last, and id (this table's address) tells which one.
local diag = {
	updPos = 0, updZero = 0, updNeg = 0, updNaN = 0, updNonNum = 0,
	curSame = 0, curHit = 0, curReread = 0, rereadRun = 0, rereadRunMax = 0,
	events = 0, eventsOwn = 0, errors = 0, ticks = 0, saves = 0,
}
diag.id = tostring(diag)

-- a value the save can hold: a finite number, a string, a boolean; else
-- its tostring (NaN and inf may not survive the save)
local function savable(v)
	local t = type(v)
	if t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return tostring(v) end
		return v
	end
	if t == "string" or t == "boolean" or t == "nil" then return v end
	return tostring(v)
end

local function countDt(dt)
	if type(dt) ~= "number" then
		diag.updNonNum = diag.updNonNum + 1
		diag.nonNumType = type(dt)
	elseif dt > 0 then
		diag.updPos = diag.updPos + 1
		diag.dtLastPos = savable(dt)
	elseif dt == 0 then
		diag.updZero = diag.updZero + 1
	elseif dt < 0 then
		diag.updNeg = diag.updNeg + 1
	else
		diag.updNaN = diag.updNaN + 1
	end
	local v = type(dt) == "number" and savable(dt) or "type:" .. type(dt)
	if diag.dtFirst == nil then diag.dtFirst = v end
	diag.dtLast = v
end

local function diagCopy()
	local out = {}
	for k, v in pairs(diag) do out[k] = v end
	return out
end

-- an error inside is logged once per message, not on every frame
local logged = {}
local function guarded(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		local msg = tostring(err)
		diag.errors = diag.errors + 1
		diag.lastError = msg:sub(1, 300)
		if not logged[msg] then
			logged[msg] = true
			print("[EasyZoning] error: " .. msg)
		end
	end
	return ok
end

-- Registers for the events of game.EVENTS. The subscriptions go into the
-- save, so a save begun before an event was added lacks its name, and the
-- event never comes. The names registered cannot be read here (only whether
-- there are any), and what a second subscribeToEvent of one name does is
-- not known: so all are taken off and each is put on once. The list put on
-- is kept in the state (s.subscribed), where every Lua state sees it, so
-- this is done once per list, not on every update or load.
-- Guarded by itself: a call that raises leaves the rest of the update to
-- run, and the next update tries again.
local function subscribe(m, state, s)
	guarded(function()
		local names = {}
		for _, name in pairs(m.game.EVENTS) do names[#names + 1] = name end
		table.sort(names)
		local list = table.concat(names, ",")
		if s.subscribed == list and state:hasEventSubscriptions() then return end
		s.subscribed = nil
		local ok, err = pcall(function() state:subscribeToNoEvents() end)
		-- not taken off: a name still there would be put on a second time
		if not ok and state:hasEventSubscriptions() then error(err, 0) end
		for _, name in ipairs(names) do state:subscribeToEvent(name) end
		s.subscribed = list
	end)
end

-- The state as last loaded or saved. In the game (build 40464) get gave
-- the same table on every update, but what was written to it without a
-- set was back to the saved values by the next update ([計測, 40464]:
-- 13 ticks in one Lua state, each right after it with clock.dtSum 0.2), so
-- every update saves it (see update). A get that
-- gives a copy instead is known by saveN, a counter that every save bumps:
-- an integer comes back as it went, where t (a float) may not (revision,
-- an integer too, is checked with it).
-- A state that is not the one saved last (another game loaded) is read again.
local cur, savedN, savedRev = nil, nil, nil
local function current(m, state)
	local raw = state:get()
	if cur ~= nil and raw == cur then
		diag.curSame = diag.curSame + 1
		diag.rereadRun = 0
		return cur
	end
	if cur ~= nil and type(raw) == "table"
		and savedN ~= nil and raw.saveN == savedN and raw.revision == savedRev then
		diag.curHit = diag.curHit + 1
		diag.rereadRun = 0
		return cur
	end
	diag.curReread = diag.curReread + 1
	diag.rereadRun = diag.rereadRun + 1
	if diag.rereadRun > diag.rereadRunMax then diag.rereadRunMax = diag.rereadRun end
	local tab = type(raw) == "table"
	diag.rereadRawType = type(raw)
	diag.rereadRawSaveN = tab and savable(raw.saveN) or nil
	diag.rereadRawRev = tab and savable(raw.revision) or nil
	diag.rereadRawT = tab and savable(raw.t) or nil
	-- another version is not loaded but replaced by a new state (zones.load)
	diag.rereadRawVersion = tab and savable(raw.version) or nil
	diag.rereadSavedN, diag.rereadSavedRev = savedN, savedRev
	cur = m.zones.load(raw)
	return cur
end

-- the time of a save is known only after it, so it goes into the sums of
-- the watch (game.watchView) with this Lua state's next one
local saveMs = nil

local function save(m, state, s)
	if saveMs then m.patrol.addMs(s, "save", saveMs); saveMs = nil end
	s.saveN = (type(s.saveN) == "number" and s.saveN or 0) + 1
	diag.saves = diag.saves + 1
	s.diag = diagCopy()
	local t0 = m.world.micros()
	state:set(s)
	local t1 = t0 and m.world.micros()
	if t1 then saveMs = (t1 - t0) / 1000 end
	savedN, savedRev = s.saveN, s.revision
end

local function update(_userParams, state, dt)
	countDt(dt)
	local m = loadMods()
	if not m then return end
	guarded(function()
		local s = current(m, state)
		subscribe(m, state, s)
		-- what changed beyond the clocks (its return) no longer decides
		-- the save: see below
		-- the removals sent are in s (s.sent), not here: the next update
		-- may run in another Lua state (game.watch)
		m.game.update(s, dt, m.world)
		-- game.update ticks exactly when dt > 0; counted once it returned
		if type(dt) == "number" and dt > 0 then
			diag.ticks = diag.ticks + 1
			diag.tickT = savable(s.t)
			diag.tickDtSum = savable(type(s.clock) == "table" and s.clock.dtSum or nil)
		end
		-- A tick moves the clocks (t, clock, nextWatch, nextSweep) on, and
		-- what is not set is taken back before the next update, so every
		-- tick is saved, not only one that changed more than the clocks.
		-- Saved while paused too, as the towns script does.
		save(m, state, s)
	end)
end

local function handleEvent(_userParams, state, _src, _id, name, param)
	diag.events = diag.events + 1
	-- the engine's own events come too: this mod's are counted apart
	if type(name) == "string" and name:sub(1, 19) == "hummer_easy_zoning." then
		diag.eventsOwn = diag.eventsOwn + 1
	end
	local m = loadMods()
	if not m then return end
	guarded(function()
		local s = current(m, state)
		if m.game.handle(s, name, param, m.world, print) ~= nil then save(m, state, s) end
	end)
end

function data()
	return {
		update = update,
		handleEvent = handleEvent,
	}
end
