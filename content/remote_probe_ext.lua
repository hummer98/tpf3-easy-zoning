-- Easy Zoning: commands for the remote probe (hummer_remote_probe), for the
-- automated in-game tests. Only the remote probe requires this file (as
-- hummer_easy_zoning::/remote_probe_ext.lua); loading it makes no globals
-- and does nothing else.
--
--   tf3ctl.py mod hummer_easy_zoning state --read-only
--   tf3ctl.py mod hummer_easy_zoning zone '{"id": 1}' --read-only
--   tf3ctl.py --owner me mod hummer_easy_zoning e2e.add '{"node": 19205, "radius": 120}'
--   tf3ctl.py --owner me mod hummer_easy_zoning e2e.add '{"free": [412, -31], "angle": 0.5, "radius": 300}'
--   tf3ctl.py --owner me mod hummer_easy_zoning ui.click '{"p": [412, -31]}'
--
-- The commands, what they answer, and the e2e steps: docs/e2e.md.
--
-- The probe runs these in the GUI script's Lua state. The zones live in the
-- game script's state, which this state reads (getEntityForGameScript, the
-- GAME_SCRIPT component), so the reads need no window and no command sent
-- first. The e2e.* commands send the same events the window
-- sends, with a seq the game script copies into state.last; the answer is
-- the state.last of that seq. The ui.* commands go to the window (another
-- Lua state) through the GUI save data (e2e_proto.lua): the window runs them
-- through the functions a click runs and answers in a report. Between frames
-- the answer is waited for with an engine command that does nothing (a
-- script event no script takes): its callback is the only later call this
-- state gets.
local game = require "hummer_easy_zoning::/easy_zoning/game.lua"
local zones = require "hummer_easy_zoning::/easy_zoning/zones.lua"
local input = require "hummer_easy_zoning::/easy_zoning/input.lua"
local proto = require "hummer_easy_zoning::/gui/easy_zoning/e2e_proto.lua"
local world = require "hummer_easy_zoning::/easy_zoning/world.lua"
local dialog = require "hummer_easy_zoning::/gui/easy_zoning/migrate_dialog.lua"

local MOD = game.MOD
local TICK_EVENT = "e2e.tick"
-- seconds an e2e.* command waits for the game script's answer at most: the
-- event is taken on the game script's next update, a few frames away
local EVENT_WAIT = 10

-- the game, replaceable for the unit tests
local env = {
	state = function()
		local ok, s = pcall(function()
			local e = api.engine.system.gameScriptSystem.getEntityForGameScript(game.GAME_SCRIPT)
			if type(e) ~= "number" or e < 0 then return nil end
			local gs = api.engine.getComponent(e, api.type.ComponentType.GAME_SCRIPT)
			return gs and gs.state
		end)
		if ok then return s end
		return nil
	end,
	getData = function(key)
		local ok, d = pcall(function() return api.gui.game.getGuiSaveData(key) end)
		if ok then return d end
		return nil
	end,
	setData = function(key, value)
		return pcall(function() api.gui.game.setGuiSaveData(key, value) end)
	end,
	wallTime = function()
		local ok, t = pcall(function() return os.time() end)
		return ok and t or nil
	end,
	eventCmd = function(name, param)
		return api.cmd.makeScriptingSendEventCmd(MOD, MOD, name, param)
	end,
	tickCmd = function()
		return api.cmd.makeScriptingSendEventCmd("", MOD, TICK_EVENT, {})
	end,
	-- the town at a point, read as the window reads it at a click
	-- (getClosestTown in the GUI Lua)
	townAt = function(x, y)
		local ok, t = pcall(function()
			return api.engine.util.town.getClosestTown(api.type.Vec3f.new(x, y, 0))
		end)
		if ok and type(t) == "number" and t >= 0 then return t end
		return nil
	end,
	nodeXY = function(n) return world.nodeXY(n) end,
	-- Town Zoning's or Smart Zoning's state as the migration dialog reads
	-- it: found, state, why
	readSource = function(_, name) return dialog.readScript(name) end,
}

-- Plain Lua tables out of what the engine hands back (the game script's
-- state and the GUI save data come as engine-made tables).
local function plain(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "string" or t == "number" or t == "boolean" then return v end
	if t ~= "table" or depth > 16 then return nil end
	local out = {}
	local ok = pcall(function()
		for k, x in pairs(v) do
			if type(k) == "string" or type(k) == "number" then out[k] = plain(x, depth + 1) end
		end
	end)
	return ok and out or nil
end

-- the game script's state as plain tables, the lists defaulted; or nil
local function readState()
	local s = plain(env.state())
	if type(s) ~= "table" then return nil end
	for _, k in ipairs({ "zones", "traces", "queue" }) do
		if type(s[k]) ~= "table" then s[k] = {} end
	end
	if type(s.stats) ~= "table" then s.stats = {} end
	return s
end

local NO_STATE = "no game script state (is hummer_easy_zoning enabled for this save?)"

local seqBase = nil
local seqN = 0
local function nextSeq()
	if not seqBase then
		-- os.time based, so a seq of a later game is never one already
		-- answered; above the window's own seqs ((os.time % 100000) * 1000)
		seqBase = (env.wallTime() or 0) * 1000
	end
	seqN = seqN + 1
	return seqBase + seqN
end

------------------------------------------------------------------------
-- reads
------------------------------------------------------------------------

local function runState(_, ctx)
	local s = readState()
	if not s then return nil, NO_STATE end
	return { revision = s.revision, t = s.t, clock = s.clock, zones = ctx.array(zones.summary(s)), last = s.last,
		queue = #s.queue, nextId = s.nextId, saveN = s.saveN, diag = s.diag, watch = game.watchView(s), build = s.build,
		waiting = zones.waitCount(s), wait = s.wait, migrated = s.migrated, sent = s.sent,
		sentOnce = s.sentOnce, watchLocal = s.watchLocal, pending = s.pending }
end

local function idOf(args)
	local id = tonumber(type(args) == "table" and args.id or nil)
	if id == nil then return nil, "needs id (state lists the zones)" end
	return id
end

-- one zone whole, with its points numbered as e2e.move and the window use
-- them (input.points: a point shared by two parcels is one point)
local function runZone(args, ctx)
	local id, why = idOf(args)
	if not id then return nil, why end
	local s = readState()
	if not s then return nil, NO_STATE end
	local z = zones.find(s, id)
	if not z then return nil, "no zone " .. tostring(id) end
	return { zone = z, points = ctx.array(input.points(zones.polysOf(z))) }
end

local function runTrace(args)
	local id, why = idOf(args)
	if not id then return nil, why end
	local s = readState()
	if not s then return nil, NO_STATE end
	local t = zones.traceOf(s, id)
	if t == nil then return nil, "no trace of zone " .. tostring(id) .. " (only the newest are kept)" end
	return t
end

local function runStats()
	local s = readState()
	if not s then return nil, NO_STATE end
	return { stats = s.stats, queue = #s.queue, waiting = zones.waitCount(s), edges = s.edges, skip = s.skip,
		t = s.t, clock = s.clock }
end

-- the dump view, also written to the game's log: the log keeps it after the
-- game is gone (a dump of the state at a crash, or for a later look)
local function runDump(_, ctx)
	local s = readState()
	if not s then return nil, NO_STATE end
	local v = game.dumpView(s)
	local line = "[EasyZoning] dump " .. game.encode(v)
	if ctx.log then ctx.log(line) else print(line) end
	v.zones = ctx.array(v.zones)
	return v
end

-- what the migration dialog would offer now, read as it reads it (the
-- dialog itself, shown or not, is in ui's dialog): per source the counts,
-- the zones it would add, and pending / why when a source cannot be read
local function runMigrate(_, ctx)
	local offer, pending, why = dialog.readSources(env.readSource)
	return { offer = offer ~= nil, sources = ctx.array(offer and offer.sources or {}),
		zones = offer and #offer.zones or 0, pending = pending, why = why }
end

-- what the window last wrote (it writes when its view changes)
local function runUi()
	local d = plain(env.getData(proto.REP_KEY))
	if type(d) ~= "table" or d.ui == nil then
		return { written = false, note = "the window has not written its view in this game (open it: ui.open)" }
	end
	return { written = true, wall = d.wall, ui = d.ui }
end

------------------------------------------------------------------------
-- waiting between frames
------------------------------------------------------------------------

-- Calls look() now and after every tick until it returns a value or limit
-- seconds pass; then finish(onTimeout()).
local function waitFor(ctx, limit, look, onTimeout, finish)
	local started = ctx.appTime()
	local inSend = false
	local function check()
		local res, why = look()
		if res ~= nil or why ~= nil then return finish(res, why) end
		if ctx.appTime() - started > limit then return finish(onTimeout()) end
		-- the engine answered within sendCommand: no later frame to wait for
		if inSend then return finish(onTimeout("the engine answered at once")) end
		inSend = true
		local okC, cmd = pcall(env.tickCmd)
		local sent = okC and ctx.sendCommand(cmd, function() check() end)
		inSend = false
		if not sent then return finish(onTimeout("nothing to wait with")) end
	end
	check()
end

local function limitOf(ctx, most)
	return math.min(most, math.max(1, (ctx.timeout or 20) - 2))
end

------------------------------------------------------------------------
-- e2e.*: the window's events, sent here
------------------------------------------------------------------------

local pt = proto.point

-- the event's param out of args, or nil and why
local SHAPES = {
	add = function(a)
		local node, p = tonumber(a.node), pt(a.p)
		local free = a.free
		if node == nil and p == nil and free == nil then
			return nil, "add needs node (a junction id), p [x, y] or free [x, y]"
		end
		-- the town where the window would read it: at p, else at the node
		-- (a node only is no click; its own place stands in for one). With
		-- free only there. free goes out as given: a broken one is for the
		-- game script to refuse, which is what a test asks for
		local at = p
		if free ~= nil then
			at = pt(free)
		elseif not at then
			local ok, xy = pcall(env.nodeXY, node)
			at = ok and type(xy) == "table" and xy or nil
		end
		local town = nil
		if at then
			local ok, t = pcall(env.townAt, at[1], at[2])
			if ok then town = tonumber(t) end
		end
		-- option as given too: make leaves out one that is not 1 to 8
		return { node = node, p = p, free = free, angle = a.angle, radius = tonumber(a.radius), town = town, option = a.option }
	end,
	addN = function(a)
		local p1, p2 = pt(a.p1), pt(a.p2)
		if not p1 or not p2 then return nil, "addN needs p1 and p2 as [x, y]" end
		-- "clear now" only for a true given: left out (or anything else) is off
		return { p1 = p1, p2 = p2, clear = a.clear == true }
	end,
	addDrawn = function(a)
		-- only a list of readable points here: the use, the count and the
		-- shape of the polygon are the game script's checks (game.addDrawn),
		-- so the e2e sees the same refusals the window gets
		if type(a.poly) ~= "table" then return nil, "addDrawn needs use and poly as [[x, y], ...]" end
		-- every key 1..n: a JSON null leaves a hole, where ipairs would stop
		-- and send only the points before it
		local n, keys = 0, 0
		for k in pairs(a.poly) do
			keys = keys + 1
			if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return nil, "addDrawn: poly has a key that is not a point (bad_point)" end
			if k > n then n = k end
		end
		if keys ~= n then return nil, "addDrawn: poly has a hole (bad_point)" end
		local poly = {}
		for i = 1, n do
			poly[i] = pt(a.poly[i])
			if not poly[i] then return nil, "addDrawn: point " .. i .. " is not [x, y] (bad_point)" end
		end
		return { use = a.use, poly = poly, clear = a.clear == true, shape = a.shape }
	end,
	remove = function(a)
		local id = tonumber(a.id)
		if id == nil then return nil, "remove needs id" end
		return { id = id }
	end,
	replace = function(a)
		local id = tonumber(a.id)
		if id == nil then return nil, "replace needs id" end
		return { id = id }
	end,
	setUse = function(a)
		-- the type goes out as given: the refusals are the game script's
		local id = tonumber(a.id)
		if id == nil then return nil, "setUse needs id and use" end
		return { id = id, use = a.use }
	end,
	move = function(a)
		local id, i, p = tonumber(a.id), tonumber(a.i), pt(a.p)
		if id == nil or i == nil or not p then return nil, "move needs id, i (zone lists the points) and p [x, y]" end
		return { id = id, i = i, p = p, snap = a.snap == true }
	end,
	addPoint = function(a)
		local id, i, p = tonumber(a.id), tonumber(a.i), pt(a.p)
		if id == nil or i == nil or not p then return nil, "addPoint needs id, i (the point before) and p [x, y]" end
		return { id = id, i = i, j = tonumber(a.j), p = p, snap = a.snap == true }
	end,
	delPoint = function(a)
		local id, i = tonumber(a.id), tonumber(a.i)
		if id == nil or i == nil then return nil, "delPoint needs id and i" end
		return { id = id, i = i }
	end,
	-- the dialog's answer sent as it sends it (a second one is refused:
	-- already_answered); zones as migrate.offer gives them
	migrate = function(a)
		if a.answer ~= "add" and a.answer ~= "skip" and a.answer ~= "none" then
			return nil, "migrate needs answer: add, skip or none"
		end
		return { answer = a.answer, zones = type(a.zones) == "table" and a.zones or {},
			counts = type(a.counts) == "table" and a.counts or nil }
	end,
	-- no part of the window: how the game script watches (game.setWatch)
	watch = function(a)
		if a.mode ~= nil and a.mode ~= "auto" and a.mode ~= "town" and a.mode ~= "circle" then
			return nil, "watch needs mode: auto, town or circle"
		end
		if a.shift ~= nil and tonumber(a.shift) == nil then return nil, "watch: shift is a number of ms" end
		return { mode = a.mode, shift = tonumber(a.shift) }
	end,
}

local function sendEvent(key, args, ctx)
	local param, why = SHAPES[key](type(args) == "table" and args or {})
	if not param then return nil, why end
	local seq = nextSeq()
	param.seq = seq
	local okE, cmd = pcall(env.eventCmd, game.EVENTS[key], param)
	if not okE then return nil, "could not make the event: " .. tostring(cmd) end
	if not ctx.sendCommand(cmd, function() end) then return nil, "could not send the event" end
	local finish = ctx.defer()
	waitFor(ctx, limitOf(ctx, EVENT_WAIT), function()
		local s = readState()
		local last = s and s.last
		if type(last) ~= "table" or last.seq ~= seq then return nil end
		return { seq = seq, ok = last.ok == true, why = last.why, last = last, revision = s.revision,
			zones = ctx.array(zones.summary(s)) }
	end, function(why)
		return { seq = seq, queued = true, note = (why and why .. "; " or "")
			.. "sent, the game script has not answered yet: read state (last.seq)" }
	end, finish)
end

------------------------------------------------------------------------
-- ui.*: the window's operations, through the mailbox
------------------------------------------------------------------------

local function sendUi(op, args, ctx)
	local a, why = proto.check(op, args)
	if not a then return nil, why end
	local seq = nextSeq()
	local okW, errW = env.setData(proto.REQ_KEY,
		proto.withRequest(plain(env.getData(proto.REQ_KEY)), { seq = seq, op = op, args = a, wall = env.wallTime() },
			env.wallTime() or 0))
	if not okW then return nil, "could not write the request: " .. tostring(errW) end
	local finish = ctx.defer()
	local pickup = limitOf(ctx, proto.PICKUP)
	waitFor(ctx, pickup, function()
		local rep = proto.findReport(plain(env.getData(proto.REP_KEY)), seq)
		if not rep then return nil end
		if rep.ok then return { seq = seq, op = op, result = rep.result } end
		return nil, tostring(rep.error or "refused")
	end, function(why)
		-- nobody took it: taken back, so it does not run later by surprise
		env.setData(proto.REQ_KEY, proto.withoutRequest(plain(env.getData(proto.REQ_KEY)), seq))
		return nil, string.format("no answer from the window in %g s%s: the layer button must be on the screen "
			.. "(a game loaded, the GUI shown)", pickup, why and " (" .. why .. ")" or "")
	end, finish)
end

------------------------------------------------------------------------
-- the command table
------------------------------------------------------------------------

local commands = {
	state = { tag = "reads", run = runState,
		description = "the zones in short (id, kind, junction, radius, uses / N size and corners), revision, last answer" },
	zone = { tag = "reads", run = runZone, description = "{id}: one zone whole and its numbered points" },
	trace = { tag = "reads", run = runTrace, description = "{id}: how the zone was split and assigned (the newest kept)" },
	stats = { tag = "reads", run = runStats, description = "the counts: removals, refusals, blockers, streets queued and waiting to be rebuilt" },
	dump = { tag = "reads", run = runDump, description = "the whole short view, also written to the game's log" },
	ui = { tag = "reads", run = runUi, description = "what the window last wrote: open, mode, size, preview, snap, selected, message, drawn, layer, the migration dialog" },
	migrate = { tag = "reads", run = runMigrate,
		description = "what the migration dialog offers: Town Zoning's and Smart Zoning's zones, counted" },
}
local EVENT_HELP = {
	add = "{node | p | free, angle, radius, option}: an auto zone around a junction, or around the place free itself with its cross turned by angle (radians); the town read at free, at p, else at the node; option 1 to 8 names the parcels of commercial and industrial (the preview's option), left out the buildings choose",
	addN = "{p1, p2, clear}: an N zone between two corners (clear: rebuild its streets now, off when left out)",
	addDrawn = "{use, poly, clear, shape}: a zone drawn by hand (use R, C, I or N; poly [[x, y], ...]; clear for N, off when left out; shape rect or poly)",
	remove = "{id}: remove a zone",
	setUse = "{id, use}: change a zone's type to R, C or I (not of or to a no building zone)",
	replace = "{id}: remove the buildings that do not fit the zone's type, finished ones too (the window's Replace now; not a no building zone)",
	move = "{id, i, p, snap}: move point i",
	addPoint = "{id, i, [j], p, snap}: add a point on the edge after point i",
	delPoint = "{id, i}: delete point i",
	migrate = "{answer, zones, counts}: the migration dialog's answer (add, skip or none)",
	watch = "{mode, shift}: a test's: watch by towns or by circles (auto, town or circle), the towns' looks shift ms late; starts the sums again",
}
for key, help in pairs(EVENT_HELP) do
	commands["e2e." .. key] = { tag = "changes", description = help .. " (the window's event, answered with state.last)",
		run = function(args, ctx) return sendEvent(key, args, ctx) end }
end
-- the probe's own names for two of the window's operations: preview reads, layer.open fires the layer bar's open
commands.preview = { tag = "reads", run = function(args, ctx) return sendUi("preview", args, ctx) end,
	description = "{x, y, r?}: the auto zones' preview the mouse at x, y would show (node or free, center, angle, d, the three zones, ms, read: whether the buildings were read again); changes nothing" }
commands["layer.open"] = { tag = "changes", run = function(args, ctx) return sendUi("layer", args, ctx) end,
	description = "{layer}: open a data layer as its button does (openLayerRidge, stack true); read it back in ui.layer" }
local OWN_NAME = { preview = true, layer = true }
for op in pairs(proto.OPS) do
	if not OWN_NAME[op] then commands["ui." .. op] = { tag = "changes", description = "the window's " .. op .. ", as the mouse or a button does it",
		run = function(args, ctx) return sendUi(op, args, ctx) end } end
end

return {
	api = 1,
	commands = commands,
	-- for the unit tests only
	_test = { env = env, plain = plain, reset = function() seqBase = nil; seqN = 0 end },
}
