-- What the game script does: the events
-- of the window and of the probe, the removal of town buildings of the
-- wrong use (found town by town in patrol.lua, or zone by zone here while
-- that cannot be used), the queue of streets that get
-- the blocker beside an N zone, and the drawing of the zones on the ground.
--
-- Every game call goes through `w` (world.lua, or a stand-in in the unit
-- tests), so this file is plain Lua on the state table and runs offline.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"
local assign = require "hummer_easy_zoning::/easy_zoning/assign.lua"
local make = require "hummer_easy_zoning::/easy_zoning/make.lua"
local input = require "hummer_easy_zoning::/easy_zoning/input.lua"
local zones = require "hummer_easy_zoning::/easy_zoning/zones.lua"
local migrate = require "hummer_easy_zoning::/easy_zoning/migrate.lua"
local patrol = require "hummer_easy_zoning::/easy_zoning/patrol.lua"

local game = {}

game.MOD = "hummer_easy_zoning"
-- The game script's name as getEntityForGameScript wants it: the mod id,
-- the path under content without ".lua" (Town Zoning's GAME_SCRIPT has this
-- shape; not measured for this mod). The only place it is written.
game.GAME_SCRIPT = "hummer_easy_zoning::/game_mechanics/easy_zoning/zoning.gs"

game.EVENTS = {
	add = "hummer_easy_zoning.add",
	addN = "hummer_easy_zoning.addN",
	addDrawn = "hummer_easy_zoning.addDrawn",
	move = "hummer_easy_zoning.move",
	addPoint = "hummer_easy_zoning.addPoint",
	delPoint = "hummer_easy_zoning.delPoint",
	remove = "hummer_easy_zoning.remove",
	setUse = "hummer_easy_zoning.setUse",
	replace = "hummer_easy_zoning.replace",
	dump = "hummer_easy_zoning.e2e.dump",
	migrate = "hummer_easy_zoning.migrate",
	watch = "hummer_easy_zoning.e2e.watch",
}

-- zones taken from one migrate event at most (a bound on
-- what a param may make) and the points one moved polygon may have: the
-- values live in migrate.lua, which the dialog counts with
game.MIGRATE_MAX = migrate.MAX_ZONES
game.MIGRATE_POINTS = migrate.MAX_POINTS

-- seconds of simulation between two sendings of removals, and between two
-- looks zone by zone
game.WATCH_INTERVAL = 1
-- removals sent per look at most: a big zone over a growing town would
-- otherwise send dozens of proposals in one frame
game.WATCH_MAX = 4
-- a removal sent is not sent again for this long (the building is still
-- there until the proposal is built)
game.RESEND_AFTER = 10
-- a building sent is remembered in s.sentOnce this long, longer than
-- RESEND_AFTER, so a second send to it shows in stats.sends.again (a
-- proposal that did not take). s.sent, sentOnce and stats.sends are in the
-- one saved state, so a state taken back to an old copy takes all three
-- back and again stays as it was: game.mine keeps the same record out of
-- the state, for that case
game.SENT_REMEMBER = 60
-- metres between the centres of two reads of one building: an entity id is
-- given again after a removal, so a record names its building by the
-- place (and timeBuilt) too, not by the id alone
game.SAME_PLACE = 1
-- Lua states whose own counts (game.mine) are kept in s.watchLocal, the
-- newest: the game runs update in many Lua states (22 seen), and a new
-- game or a load starts new ones
game.WATCH_LOCAL_KEEP = 32
-- lines "removal sent" one Lua state writes in a WATCH_LOG_EVERY stretch at
-- most: the sends a measurement reads are a few, but a zone over a growing
-- town, or a removal that does not take (sent again every RESEND_AFTER),
-- could write one a second for as long as it lasts. The rest are counted,
-- and the next line written says how many were left out
game.SEND_LOG_MAX = 20
-- every zone is looked into at least once in this many watches: a watch
-- takes one of WATCH_CYCLE groups of zones in turn, so a save with many
-- zones does not read all their buildings every second. A zone's group is
-- its place in the list modulo WATCH_CYCLE, so zones made one after another
-- (often the big ones of one town) fall in different watches. With
-- WATCH_INTERVAL 1 a site waits WATCH_CYCLE watches at most (up to
-- 2 * WATCH_CYCLE - 1 once, when zones were removed or added and the next
-- round puts the others in new groups), about that many seconds of
-- simulation; when updates come further apart than a
-- second the watches do too, and the wait grows with them. That is still
-- well inside world.NEW_BUILDING_AGE (15 s) where a site is told by its
-- age, and inside the shortest scaffold seen where it is told by SCAFFOLD
-- (7.6 s, TF3 knowledge town), so no site grows up unseen; a fixed number
-- of zones per watch would let a large save go past that.
-- A watch stopped by WATCH_MAX ends early and takes the rest of its group
-- first next time, so while one zone keeps sending removals the others
-- wait (as the first zones took the sends before the watch went round).
game.WATCH_CYCLE = 3
-- a watch slower than this (ms) is logged, at most once in WATCH_LOG_EVERY
-- seconds of simulation
game.WATCH_SLOW_MS = 20
game.WATCH_LOG_EVERY = 60
-- seconds between two passes over the N zones' streets: a town lays new
-- streets beside a zone, which need the blocker too
game.SWEEP_INTERVAL = 5
-- streets read per update, and rebuilt per update (a rebuild is a proposal
-- the game builds on a later frame; one at a time keeps that frame light)
game.READ_PER_UPDATE = 25
game.REBUILD_PER_UPDATE = 1
-- seconds a busy street waits before it is looked at again
game.LATER_DELAY = 5
-- metres past a rebuilt street's half length in the circle that finds its
-- new id (the ends move little in a rebuild)
game.REBUILT_MARGIN = 10
-- a long street (metres): a snapped point can be within reach of a street
-- whose ends and middle are far off, and what the octree matches an edge
-- by is not known (by its place, as the test stub does, is the worst case)
game.STREET_M = 250
-- the net is read this many metres around a point being snapped: the
-- reach plus a long street, so such a street is in it
game.SNAP_NET_R = input.SNAP_M + game.STREET_M

-- the zone colours on the ground; 0.35 was hard
-- to see (test play 2026-12-21), so 0.6
game.ALPHA = 0.6
game.COLORS = {
	R = { 0.012, 0.753, 0.235 },
	C = { 0.176, 0.408, 0.769 },
	I = { 0.855, 0.647, 0.125 },
	N = { 0.808, 0.125, 0.161 },
}
game.DRAW_PREFIX = "hummer_easy_zoning_"
-- a zone whose point is being dragged, as Smart Zoning draws its selected
-- zone (drawZone, alpha 0.8), here opaque (0.8 was hard to see, test play
-- 2026-12-21): darker than the others, in its own colours
game.DRAG_ALPHA = 1.0

function game.color(use, alpha)
	local c = game.COLORS[use]
	if not c then return nil end
	return { c[1], c[2], c[3], alpha or game.ALPHA }
end

local function num(v)
	if type(v) == "string" then v = tonumber(v) end
	return geom.finite(v) and v or nil
end

-- {x, y} from {x, y}, {x = , y = } or nil
local function pointOf(p)
	if type(p) ~= "table" then return nil end
	local x, y = num(p[1] or p.x), num(p[2] or p.y)
	if not x or not y then return nil end
	return { x, y }
end
game.pointOf = pointOf

------------------------------------------------------------------------
-- events
------------------------------------------------------------------------

-- What one auto zone cost (state and dump, "build"; s.last.build too):
-- the radius, the circle read, the streets and buildings it held, and the
-- time of the reads and of make.build (split and the count). The largest
-- square (2000 m) reads a circle of 2828 m, 6.25 times the area of 800 m,
-- so an e2e reads the time here instead of guessing it. Without a clock
-- (w.micros nil) the counts are kept and the times left out.
local function buildStat(s, R, readR, edges, nBuildings, made, t0, t1, t2, t3)
	local function ms(a, b)
		if type(a) == "number" and type(b) == "number" then return (b - a) / 1000 end
		return nil
	end
	return { t = s.t, radius = R, readR = readR, edges = tonumber(edges), buildings = nBuildings,
		ok = made.ok == true, why = made.why, ms = ms(t0, t3),
		netMs = ms(t0, t1), buildingsMs = ms(t1, t2), makeMs = ms(t2, t3) }
end

-- a build slower than this (ms) is logged; one build is one click, so no
-- rate limit. 200 ms is a stutter a player notices [guess]; the e2e reads
-- the measured value from "build".
game.BUILD_SLOW_MS = 200

local function logSlowBuild(w, b)
	if not (b.ms and b.ms >= game.BUILD_SLOW_MS and w.log) then return end
	local function f(v) return v and string.format("%.1f", v) or "-" end
	w.log(string.format("[EasyZoning] build slow: %.1f ms (net %s, buildings %s, make %s), R %d, read %d m"
		.. ", %s edges, %d buildings",
		b.ms, f(b.netMs), f(b.buildingsMs), f(b.makeMs), b.radius, math.floor(b.readR + 0.5),
		b.edges and tostring(b.edges) or "-", b.buildings))
end

-- The three auto zones around a junction, or around any other place.
-- param: { node | p = {x, y} | free = {x, y}, angle, radius, town, option }.
-- option: which parcels take commercial and industrial (assign.OPTIONS), only
-- when the player turned or swapped the preview. free: the
-- centre is that very place, divided by a straight cross turned by angle
-- (radians, 0 when it is no number); no street is read, the window looked at
-- them for the angle. It goes before node and p, and a broken one is refused
-- rather than left out: the zones would come up around another centre.
-- With p only, the junction is the one nearest p (a click lands beside it;
-- the probe's e2e.add sends p). The streets and buildings are read in the square's circumcircle
-- (make.readR), counted once, here; the uses do not change later. town:
-- the town entity the window read at the click with getClosestTown (the
-- game script does not read it); one town, one
-- set, refused before the net is read. Without a town (not read, -1) the
-- zones are made all the same and counted. Where a use is missing nothing
-- is made (no_commercial, no_industrial, empty: the user, 2026-12-20).
function game.addAuto(s, param, w)
	local town = num(param.town)
	if town == -1 then town = nil end
	if town then
		local taken = zones.townTaken(s, town)
		if taken then return zones.refuse(s, "town_has_zone", { town = town, id = taken.id }) end
	end
	local R = input.radius(param.radius)
	local free = param.free ~= nil
	local node = not free and num(param.node) or nil
	local at
	if free then at = pointOf(param.free) else at = node and w.nodeXY(node) or pointOf(param.p) end
	if not at then return zones.refuse(s, node and "no_node" or "bad_point", { node = node }) end
	if not node and not free then
		-- the junction nearest the point, then the big read around it
		node = w.nearestNode(w.readNet(at[1], at[2], game.SNAP_NET_R), at[1], at[2])
		if not node then return zones.refuse(s, "no_node", { p = at }) end
		at = w.nodeXY(node) or at
	end
	local readR = make.readR(R)
	local clock = w.micros
	local t0 = clock and clock()
	local net, edges
	if not free then net, edges = w.readNet(at[1], at[2], readR) end
	if type(net) ~= "table" then net = {} end
	local t1 = t0 and clock()
	local c = node and net[node] and net[node].pos or at
	local buildings = w.readBuildings(c[1], c[2], readR, w.gameTime())
	if type(buildings) ~= "table" then buildings = {} end
	local t2 = t0 and clock()
	local made
	if free then
		made = make.buildAt(at, num(param.angle) or 0, R, buildings, param.option)
	else
		made = make.build(net, node, R, buildings, nil, param.option)
	end
	local t3 = t0 and clock()
	local build = buildStat(s, R, readR, edges, #buildings, made, t0, t1, t2, t3)
	s.build = build
	logSlowBuild(w, build)
	if not made.ok then
		return zones.refuse(s, made.why, { node = node, town = town, count = made.count, radius = R, build = build })
	end
	local out, why = zones.addAutoGroup(s, made, { town = town })
	if not out then return zones.refuse(s, why, { node = node, town = town, build = build }) end
	if not town then s.stats.townless = (s.stats.townless or 0) + 1 end
	s.last.build = build
	return s.last
end

function game.addN(s, param)
	local rect, why = input.rect(param.p1, param.p2)
	if not rect then return zones.refuse(s, why) end
	zones.addN(s, rect, param.clear == true)
	return s.last
end

-- a zone drawn by hand: { use, poly, clear, shape }.
-- The use is looked at first, so a wrong type is named as such whatever
-- the points are.
local DRAWN_USES = { R = true, C = true, I = true, N = true }

function game.addDrawn(s, param)
	if not DRAWN_USES[param.use] then return zones.refuse(s, "bad_use") end
	local poly, why = input.drawnPoly(param.poly)
	if not poly then return zones.refuse(s, why) end
	zones.addDrawn(s, param.use, poly, param.clear == true, param.shape)
	return s.last
end

local MIGRATE_ANSWERS = { add = true, skip = true, none = true }
local MIGRATE_USES = { R = true, C = true, I = true }
local MIGRATE_SRC = { tz = true, sz = true }

-- one zone of a migrate event as zones.addMigrated takes it, or nil (the
-- event comes from another Lua state: anything may be in it)
local function migratedZone(z)
	if type(z) ~= "table" or (z.kind ~= "auto" and z.kind ~= "N") then return nil end
	if type(z.poly) ~= "table" then return nil end
	local n = #z.poly
	if n < 3 or n > game.MIGRATE_POINTS then return nil end
	local poly = {}
	for i = 1, n do
		local p = pointOf(z.poly[i])
		if not p then return nil end
		poly[i] = p
	end
	local out = { kind = z.kind, poly = poly }
	if z.kind == "auto" then
		if not MIGRATE_USES[z.use] then return nil end
		out.use = z.use
	end
	if type(z.src) == "table" and MIGRATE_SRC[z.src.mod] then
		-- the id is only shown in the zone list: a number or a string, never a table
		local id = num(z.src.id) or (type(z.src.id) == "string" and z.src.id:sub(1, 40)) or nil
		out.src = { mod = z.src.mod, id = id }
	end
	return out
end

-- the dialog's counts as the state keeps them: numbers only, per source
-- (the save takes what is in the state; the event may carry anything)
local function migrateCounts(c)
	local out = {}
	if type(c) ~= "table" then return out end
	for mod in pairs(MIGRATE_SRC) do
		local r = c[mod]
		if type(r) == "table" then
			local row = { found = num(r.found), moved = num(r.moved), lost = num(r.lost), why = {} }
			if type(r.why) == "table" then
				for k, v in pairs(r.why) do
					if type(k) == "string" and num(v) then row.why[k] = num(v) end
				end
			end
			out[mod] = row
		end
	end
	return out
end

-- The answer of the migration dialog.
-- param: { seq, answer = "add" | "skip" | "none", zones (add), counts }.
-- Answered once per game: s.migrated set (any value, a broken one too)
-- refuses the next, so a double click or a second window cannot add the
-- zones twice. The source mods' zones are not touched.
function game.migrate(s, param)
	if s.migrated ~= nil then return zones.refuse(s, "already_answered", { op = "migrate" }) end
	local answer = param.answer
	if not MIGRATE_ANSWERS[answer] or (answer == "add" and type(param.zones) ~= "table") then
		return zones.refuse(s, "bad_param", { op = "migrate" })
	end
	local ids, refused = {}, 0
	if answer == "add" then
		for i, z in ipairs(param.zones) do
			local mz = i <= game.MIGRATE_MAX and migratedZone(z) or nil
			if mz then
				ids[#ids + 1] = zones.addMigrated(s, mz).id
			else
				refused = refused + 1
			end
		end
	end
	s.migrated = { answer = answer, at = s.t, ids = ids, refused = refused,
		counts = answer ~= "none" and migrateCounts(param.counts) or {} }
	s.last = { ok = true, op = "migrate", answer = answer, moved = #ids, refused = refused, t = s.t }
	zones.bump(s)
	return s.last
end

-- one point edit; the net around the point is read only with Snap on
function game.edit(s, op, param, w)
	local p = pointOf(param.p)
	local net
	if param.snap == true and p then net = w.readNet(p[1], p[2], game.SNAP_NET_R) end
	local now, others = w.gameTime(), {}
	local last = zones.edit(s, param.id, op,
		{ i = param.i, j = param.j, p = p or param.p, snap = param.snap == true, rev = param.rev }, net,
		function(z, polys) others = patrol.changing(s, w, z, polys, now) end)
	if last.ok then
		patrol.changed(s, w, zones.find(s, param.id), others, now)
		local z = zones.find(s, param.id)
		if z and z.kind == "auto" then
			-- the buildings counted again in the new shapes (the uses stay)
			local c = zones.circleOfZone(z, 0)
			if c then
				zones.recount(z, assign.count(zones.polysOf(z), w.readBuildings(c.x, c.y, c.r, now)))
			end
		end
	end
	return last
end

function game.remove(s, param, w)
	local z = zones.find(s, param.id)
	if not z then return zones.remove(s, param.id) end
	local now = w.gameTime()
	local others = patrol.changing(s, w, z, nil, now)
	local last = zones.remove(s, param.id)
	patrol.changed(s, w, nil, others, now)
	return last
end

-- The type of a zone changed in its window. param: { id, use = "R" | "C" | "I" }.
-- The patrol is told as for a moved point with the shape unchanged: the
-- zone holds from now on under its new type, so what was finished before
-- stays, and so does what an overlapped zone let be; what is being built
-- is judged by the new type at once.
function game.setUse(s, param, w)
	local z, why = zones.canSetUse(s, param.id, param.use)
	if not z then return zones.refuse(s, why, { id = param.id }) end
	if why == "same" then
		s.last = { ok = true, id = z.id, use = param.use, same = true, t = s.t }
		return s.last
	end
	local now = w.gameTime()
	local others = patrol.changing(s, w, z, zones.polysOf(z), now)
	local last = zones.setUse(s, z, param.use)
	patrol.changed(s, w, z, others, now)
	return last
end

-- "Replace now" in a zone's window. param: { id }. The buildings that do
-- not fit the zone's type go, finished ones too (patrol.replace): this once,
-- the zone itself is not changed. A no-building zone has its own way
-- (its "clear now").
function game.replace(s, param, w)
	local z = zones.find(s, param.id)
	local why = nil
	if not z or (z.kind == "auto" and not zones.circleOfZone(z, 0)) then
		why = "no_zone"
	elseif z.kind ~= "auto" then
		why = "bad_use"
	end
	local n = not why and patrol.replace(s, w, z, w.gameTime()) or nil
	if not n then return zones.refuse(s, why or "unreadable", { op = "replace", id = tonumber(param.id) }) end
	s.last = { ok = true, op = "replace", id = z.id, count = n.count, kept = n.kept, unread = n.unread, t = s.t }
	return s.last
end

-- a one-line, plain view of a value for the log (keys sorted, depth 6)
function game.encode(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return "null" end
		if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
		return string.format("%.2f", v)
	end
	if t == "boolean" then return tostring(v) end
	if t == "string" then return string.format("%q", v) end
	if t ~= "table" then return "null" end
	if depth > 6 then return "\"...\"" end
	local n = #v
	local keys = {}
	for k in pairs(v) do
		if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then keys[#keys + 1] = k end
	end
	local parts = {}
	if #keys == 0 then
		for i = 1, n do parts[i] = game.encode(v[i], depth + 1) end
		return "[" .. table.concat(parts, ",") .. "]"
	end
	for i = 1, n do keys[#keys + 1] = i end
	table.sort(keys, function(a, b)
		if type(a) == type(b) then return a < b end
		return type(a) == "number"
	end)
	for _, k in ipairs(keys) do
		parts[#parts + 1] = string.format("%q", tostring(k)) .. ":" .. game.encode(v[k], depth + 1)
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

local function countKeys(v)
	local n = 0
	if type(v) == "table" then
		for _ in pairs(v) do n = n + 1 end
	end
	return n
end

-- For the tests only (no part of the window sends it): the way the watch
-- goes, and the towns' looks put off their turn, to see that a building
-- found late is found all the same. param: { mode = "auto" | "town" |
-- "circle", shift = ms }, what is left out stays. The sums start again, so
-- a measurement reads its own stretch.
local WATCH_MODES = { auto = true, town = true, circle = true }

function game.setWatch(s, param, w)
	local shift = num(param.shift)
	if (param.mode ~= nil and not WATCH_MODES[param.mode]) or (param.shift ~= nil and not shift) then
		return zones.refuse(s, "bad_param", { op = "watch" })
	end
	if param.mode ~= nil then s.watchMode = param.mode ~= "auto" and param.mode or nil end
	if shift then
		s.watchShift = shift ~= 0 and shift or nil
		patrol.reschedule(s, w.gameTime())
	end
	s.watchSum = nil
	s.last = { ok = true, op = "watch", mode = s.watchMode or "auto", shift = s.watchShift or 0, t = s.t }
	return s.last
end

-- The watch as the probe reads it (state and dump; docs/e2e.md): the last
-- watch zone by zone (s.watchStat's fields, its t tells when), and
--   mode "town" | "circle" (nil before the first update), why (why not by
--   towns), chosen ("auto" or what the test event set), shift
--   last { t, ms, towns, buildings, begun }: the last look at the towns
--   towns { { town, phase, seen, next } } (ms of game time)
--   pending, slow, fresh: buildings waiting, those tried slowly, zones to
--   be looked at
--   waiting { { zone, n } }: of pending, those each zone lets go
--   sums part -> { n, ms, max } over seconds; perSecond: ms of the whole
--   watch a second of game time
function game.watchView(s)
	local v = {}
	for k, x in pairs(type(s.watchStat) == "table" and s.watchStat or {}) do v[k] = x end
	local run = type(s.watchRun) == "table" and s.watchRun or {}
	v.mode, v.why, v.retry = run.mode, run.why, run.retry
	v.chosen, v.shift = s.watchMode or "auto", s.watchShift or 0
	v.last = s.townStat
	v.towns = {}
	for k, t in pairs(type(s.towns) == "table" and s.towns or {}) do
		if type(t) == "table" then
			v.towns[#v.towns + 1] = { town = k, phase = t.phase, seen = t.seen, next = t.next }
		end
	end
	table.sort(v.towns, function(a, b) return tostring(a.town) < tostring(b.town) end)
	local c = patrol.counts(s)
	v.pending, v.slow = c.pending, c.slow
	v.waiting = patrol.waiting(s)
	v.fresh = type(s.fresh) == "table" and #s.fresh or 0
	local sums = type(s.watchSum) == "table" and s.watchSum or nil
	if sums then
		v.sums = {}
		for k, r in pairs(sums) do if type(r) == "table" then v.sums[k] = r end end
		v.seconds = (tonumber(s.t) or 0) - (tonumber(sums.from) or 0)
		if v.seconds > 0 and type(sums.watch) == "table" then v.perSecond = sums.watch.ms / v.seconds end
	end
	return v
end

-- what the probe's dump writes: the zones in short, the counts, the queue;
-- of s.sent and sentOnce only how many buildings they hold
function game.dumpView(s)
	return { revision = s.revision, t = s.t, clock = s.clock, zones = zones.summary(s), stats = s.stats,
		queue = #s.queue, waiting = zones.waitCount(s), wait = s.wait, edges = s.edges, skip = s.skip,
		last = s.last, saveN = s.saveN, diag = s.diag, watch = game.watchView(s), build = s.build,
		sent = countKeys(s.sent), sentOnce = countKeys(s.sentOnce), watchLocal = s.watchLocal }
end

-- Runs one event on the state. Returns s.last when the state changed (the
-- caller saves it), nil for an unknown event or bad param.
function game.handle(s, name, param, w, log)
	if type(param) ~= "table" then param = {} end
	local E = game.EVENTS
	local last
	local areasBefore, zonesBefore = #s.areas, #s.zones
	if name == E.add then
		last = game.addAuto(s, param, w)
	elseif name == E.addN then
		last = game.addN(s, param)
	elseif name == E.addDrawn then
		last = game.addDrawn(s, param)
	elseif name == E.move then
		last = game.edit(s, "move", param, w)
	elseif name == E.addPoint then
		last = game.edit(s, "addPoint", param, w)
	elseif name == E.delPoint then
		last = game.edit(s, "delPoint", param, w)
	elseif name == E.remove then
		last = game.remove(s, param, w)
	elseif name == E.setUse then
		last = game.setUse(s, param, w)
	elseif name == E.replace then
		last = game.replace(s, param, w)
	elseif name == E.migrate then
		last = game.migrate(s, param)
	elseif name == E.watch then
		last = game.setWatch(s, param, w)
	elseif name == E.dump then
		if log then log("[EasyZoning] dump " .. game.encode(game.dumpView(s))) end
		s.dumps = (s.dumps or 0) + 1
		s.last = { ok = true, op = "dump", dumps = s.dumps, seq = param.seq, t = s.t }
		return s.last
	else
		return nil
	end
	if #s.zones > zonesBefore then patrol.added(s, w, zonesBefore, w.gameTime()) end
	-- the probe matches its command to the answer by seq
	if param.seq ~= nil then last.seq = param.seq end
	-- an N zone added, edited or removed leaves its place in s.areas: its
	-- streets are looked at on the next update. Other events wait for the
	-- regular sweep, so a run of edits does not sweep on every frame.
	if #s.areas > areasBefore then s.nextSweep = 0 end
	return last
end

------------------------------------------------------------------------
-- update: the watch and the streets
------------------------------------------------------------------------

local function zoneNum(z)
	return tonumber(z.id) or 0
end

-- A round: the zones split into WATCH_CYCLE groups by place in the list
-- (place modulo WATCH_CYCLE), as ids, one group per watch. The ids are
-- fixed when the round starts, so a zone removed meanwhile is skipped
-- and the others keep their group; a zone added meanwhile (id above
-- s.watchTop) joins the next watch. Kept on the state, saved with it.
local function newRound(s)
	local C = math.max(1, game.WATCH_CYCLE)
	local groups = {}
	for g = 1, C do groups[g] = {} end
	local top = tonumber(s.watchTop) or 0
	for i, z in ipairs(s.zones) do
		local g = groups[(i - 1) % C + 1]
		g[#g + 1] = zoneNum(z)
		if zoneNum(z) > top then top = zoneNum(z) end
	end
	local round = {}
	for _, g in ipairs(groups) do
		if #g > 0 then round[#round + 1] = g end
	end
	s.watchRound, s.watchTop = round, top
end

-- the zones for this watch: the round's first group still there, and the
-- zones added since the round started. No zone twice in one watch.
local function watchTurn(s)
	local byId = {}
	for _, z in ipairs(s.zones) do byId[zoneNum(z)] = z end
	local added = {}
	-- a round, and in it a group with a zone left (at most two rounds:
	-- a new one has a zone in every group and takes in every zone, so
	-- nothing is "added" to it)
	for _ = 1, 2 do
		if type(s.watchRound) ~= "table" or #s.watchRound == 0 then
			newRound(s)
		end
		local top = tonumber(s.watchTop) or 0
		added = {}
		for _, z in ipairs(s.zones) do
			if zoneNum(z) > top then added[#added + 1] = z end
		end
		-- many zones added at once (a migration brings up to 500): put them
		-- in groups with the others, so one watch does not read them all
		if #added > math.ceil(#s.zones / math.max(1, game.WATCH_CYCLE)) then
			newRound(s)
			added = {}
		end
		while #s.watchRound > 0 do
			local out, seen = {}, {}
			for _, id in ipairs(s.watchRound[1]) do
				local z = byId[tonumber(id)]
				if z and not seen[z] then seen[z] = true; out[#out + 1] = z end
			end
			if #out > 0 or #added > 0 then
				for _, z in ipairs(added) do
					if not seen[z] then seen[z] = true; out[#out + 1] = z end
				end
				return out
			end
			table.remove(s.watchRound, 1)
		end
	end
	return added
end

-- the zones of this watch not looked into to the end go back to the head
-- of the round; a finished watch takes its group off
local function watchDone(s, turn, looked)
	local top = tonumber(s.watchTop) or 0
	for _, z in ipairs(turn) do
		if zoneNum(z) > top then top = zoneNum(z) end
	end
	s.watchTop = top
	if type(s.watchRound) ~= "table" then s.watchRound = {} end
	if looked >= #turn then
		if #s.watchRound > 0 then table.remove(s.watchRound, 1) end
		return
	end
	local rest = {}
	for k = looked + 1, #turn do rest[#rest + 1] = zoneNum(turn[k]) end
	s.watchRound[1] = rest
end

-- what readSites' third value adds up to over one watch
local INFO_KEYS = { "listUs", "readUs" }
local function addInfo(sum, info)
	if type(info) ~= "table" then return end
	for _, k in ipairs(INFO_KEYS) do
		local v = tonumber(info[k])
		if v then sum[k] = (sum[k] or 0) + v end
	end
end

-- The sends this Lua state made itself, in the module and not in the saved
-- state: { mark, seen = { [zones.sendKey] = { t, x, y, built } },
-- sent, again, unlogged, unloggedAll, logFrom, logged }. A state taken back to an old copy loses its s.sent,
-- sentOnce and stats.sends together; this table keeps them, so a send again
-- to the same building within SENT_REMEMBER is counted in again here. The
-- mark is the table's address, as diag.id in zoning.script.lua: every Lua
-- state of the game is in one process, so two live ones never share it.
-- Tests put another in game.mine to act as another Lua state.
function game.newMine()
	local m = { seen = {}, sent = 0, again = 0, unlogged = 0, unloggedAll = 0, logged = 0 }
	m.mark = (tostring(m):gsub("^table: ", ""))
	return m
end
game.mine = game.newMine()

-- the record of one send to b: what names the building besides its id
local function sendRecord(b, t)
	return { t = t, x = b.x, y = b.y, built = b.built }
end

-- whether a record is of b: the same place, and the same timeBuilt when
-- both have one (an id given again to a building on the same lot)
local function sameBuilding(r, b)
	if type(r) ~= "table" or type(r.x) ~= "number" or type(r.y) ~= "number"
		or type(b.x) ~= "number" or type(b.y) ~= "number" then
		return false
	end
	if math.abs(r.x - b.x) > game.SAME_PLACE or math.abs(r.y - b.y) > game.SAME_PLACE then return false end
	if type(r.built) == "number" and type(b.built) == "number" and r.built ~= b.built then return false end
	return true
end

-- forgets the records older than SENT_REMEMBER (and ones from a time ahead
-- of s.t by as much: a record from another game in this Lua state)
local function forgetOld(map, t)
	for k, r in pairs(map) do
		if type(r) ~= "table" or type(r.t) ~= "number" or math.abs(t - r.t) >= game.SENT_REMEMBER then
			map[k] = nil
		end
	end
end

-- this Lua state's counts into the state, for the probe (state, dump):
-- written on a send, so a state taken back gets them again on the next one
local function noteMine(s, mine)
	if type(s.watchLocal) ~= "table" then s.watchLocal = {} end
	local wl = s.watchLocal
	wl[mine.mark] = { sent = mine.sent, again = mine.again, unlogged = mine.unloggedAll, t = s.t }
	local n, oldK, oldT = 0, nil, math.huge
	for k, r in pairs(wl) do
		n = n + 1
		local at = type(r) == "table" and type(r.t) == "number" and r.t or -math.huge
		-- never the writer: on a tie of t pairs() could pick it
		if k ~= mine.mark and at < oldT then oldK, oldT = k, at end
	end
	if n > game.WATCH_LOCAL_KEEP and oldK ~= nil then wl[oldK] = nil end
end

-- the line of one send, within SEND_LOG_MAX a stretch (a time behind the
-- stretch, another game's, starts a new one)
local function logSend(w, s, mine, k, b, now, again)
	if not w.log then return end
	if type(mine.logFrom) ~= "number" or s.t - mine.logFrom >= game.WATCH_LOG_EVERY or s.t < mine.logFrom then
		mine.logFrom, mine.logged = s.t, 0
	end
	if mine.logged >= game.SEND_LOG_MAX then
		mine.unlogged = mine.unlogged + 1
		mine.unloggedAll = mine.unloggedAll + 1
		return
	end
	mine.logged = mine.logged + 1
	w.log(string.format("[EasyZoning] removal sent: entity %s at (%.1f, %.1f), t %.1f, game %s ms, state %s%s%s",
		k, b.x or 0, b.y or 0, s.t, type(now) == "number" and string.format("%.0f", now) or "-",
		mine.mark, again and string.format(", again in this state (%d)", mine.again) or "",
		mine.unlogged > 0 and string.format(", %d sends before not logged", mine.unlogged) or ""))
	mine.unlogged = 0
end

-- the records of the sends made whole and the old ones forgotten, so they
-- do not grow with every removed building (one gone since is forgotten the
-- same way). Returns stats.sends.
local function readySends(s)
	if type(s.sent) ~= "table" then s.sent = {} end
	if type(s.sentOnce) ~= "table" then s.sentOnce = {} end
	local sends = s.stats.sends
	if type(sends) ~= "table" then sends = {}; s.stats.sends = sends end
	for _, k in ipairs({ "sent", "held", "again" }) do
		if type(sends[k]) ~= "number" then sends[k] = 0 end
	end
	for k, at in pairs(s.sent) do
		if type(at) ~= "number" or s.t - at >= game.RESEND_AFTER then s.sent[k] = nil end
	end
	forgetOld(s.sentOnce, s.t)
	forgetOld(game.mine.seen, s.t)
	return sends
end

-- Sends one removal and records it; whether it was sent.
-- The removals sent are kept in s.sent (zones.sendKey -> s.t), in the
-- saved state: the game runs update in many Lua states in turn, and a
-- record in one state's module variables let the next state send the same
-- removal again a second later (and count it again in stats.removed).
-- stats.sends counts the sends, the looks s.sent held one back and the
-- second sends to one building: read-only, for the e2e to see whether the
-- same building gets the removal again. game.mine counts the same out of
-- the state, and each send is logged (up to SEND_LOG_MAX a stretch): the
-- log line is the record of the removal itself, the one thing left when
-- another Lua state sent the same building from an old copy of the state,
-- which neither the state nor this Lua state can see.
local function sendRemoval(s, w, now, sends, b, why, at)
	if not w.removeBuilding(b) then return false end
	local mine, once = game.mine, s.sentOnce
	local k = zones.sendKey(b.entity, b.built)
	s.sent[k] = s.t
	if sameBuilding(once[k], b) then sends.again = sends.again + 1 end
	once[k] = sendRecord(b, s.t)
	sends.sent = sends.sent + 1
	local again = sameBuilding(mine.seen[k], b)
	mine.seen[k] = sendRecord(b, s.t)
	mine.sent = mine.sent + 1
	if again then mine.again = mine.again + 1 end
	logSend(w, s, mine, tostring(b.entity), b, now, again)
	noteMine(s, mine)
	zones.removed(s, b, why, at)
	return true
end

-- The watch zone by zone: removes the buildings being built where a zone
-- says they do not belong. In use while the towns cannot be (patrol.tick);
-- it sees what is being built only, and its cost grows with the zones.
-- max: removals sent at most (WATCH_MAX when left out).
function game.watch(s, w, now, max)
	if now == nil then now = w.gameTime() end
	max = max or game.WATCH_MAX
	local sends = readySends(s)
	local sent = s.sent
	local t0 = w.micros and w.micros()
	local n, looked, read, sites = 0, 0, 0, 0
	local sum = {}
	local turn = #s.zones > 0 and watchTurn(s) or {}
	for _, z in ipairs(turn) do
		-- WATCH_MAX reached: this zone is taken first on the next watch
		if n >= max then break end
		local c = zones.circleOfZone(z, 0)
		local stopped = false
		if c then
			local list, count, info = w.readSites(c.x, c.y, c.r, now)
			read = read + (tonumber(count) or 0)
			addInfo(sum, info)
			sites = sites + #list
			for _, b in ipairs(list) do
				if n >= max then stopped = true; break end
				local k = zones.sendKey(b.entity, b.built)
				if b.site and sent[k] and s.t - sent[k] < game.RESEND_AFTER then
					sends.held = sends.held + 1
				elseif b.site then
					local why, at = zones.toRemove(s, b)
					if why and sendRemoval(s, w, now, sends, b, why, at) then
						n = n + 1
					end
				end
			end
		end
		if stopped then break end
		looked = looked + 1
	end
	if #turn > 0 then watchDone(s, turn, looked) end
	-- the read-out for the probe (state and dump): kept on the state,
	-- which the script saves every update anyway
	local t1 = t0 and w.micros()
	local ms = (type(t0) == "number" and type(t1) == "number") and (t1 - t0) / 1000 or nil
	local old = s.watchStat or {}
	local st = { t = s.t, ms = ms, msMax = old.msMax, maxFrom = old.maxFrom, zones = looked, of = #s.zones,
		buildings = read, sites = sites, sent = n, left = type(s.watchRound) == "table" and #s.watchRound or 0,
		loggedAt = old.loggedAt,
		-- where the time went (listing the circles, reading what they held)
		listMs = sum.listUs and sum.listUs / 1000, readMs = sum.readUs and sum.readUs / 1000 }
	-- msMax is the slowest watch of the last WATCH_LOG_EVERY seconds, so an
	-- e2e reads the max after a fix, not one from before it
	if type(st.maxFrom) ~= "number" or s.t - st.maxFrom >= game.WATCH_LOG_EVERY or s.t < st.maxFrom then
		st.msMax, st.maxFrom = nil, s.t
	end
	if ms and (st.msMax == nil or ms > st.msMax) then st.msMax = ms end
	if ms and ms >= game.WATCH_SLOW_MS and w.log
		and (st.loggedAt == nil or s.t - st.loggedAt >= game.WATCH_LOG_EVERY) then
		st.loggedAt = s.t
		w.log(string.format("[EasyZoning] watch slow: %.1f ms, %d zones of %d, %d buildings, %d sites, %d sent"
			.. ", list %s ms, read %s ms",
			ms, looked, #s.zones, read, sites, n, st.listMs and string.format("%.1f", st.listMs) or "-",
			st.readMs and string.format("%.1f", st.readMs) or "-"))
	end
	s.watchStat = st
	patrol.addMs(s, "circles", ms)
	return n
end

-- counts a skipped street once per street and reason
local function noteSkip(s, key, why)
	s.noted = s.noted or {}
	if s.noted[key] == why then return end
	s.noted[key] = why
	zones.count(s.stats.skipped, why)
end

-- the edges near the N zones (and where N zones were) go on the queue.
-- Returns whether the saved state changed (areas used, streets queued).
function game.sweep(s, w)
	local circles = {}
	for _, a in ipairs(s.areas) do circles[#circles + 1] = a end
	local changed = #circles > 0
	s.areas = {}
	-- a rebuilt street whose new id no keep has read: its place is looked at
	-- again, and after MAX_TRIES sweeps the record goes (the new street may
	-- have other nodes, or none may be built); the reason stays per street
	-- (s.noted) and in stats.skipped.pending_lost
	local lost = {}
	for key, rec in pairs(s.edges) do
		if type(rec) == "table" and rec.pending then
			rec.misses = (tonumber(rec.misses) or 0) + 1
			if rec.misses > zones.MAX_TRIES then
				lost[#lost + 1] = key
			elseif type(rec.area) == "table" and rec.misses > 1 then
				circles[#circles + 1] = rec.area
			end
		end
	end
	table.sort(lost)
	for _, key in ipairs(lost) do
		local rec = s.edges[key]
		s.edges[key] = nil
		noteSkip(s, key, "pending_lost")
		-- its own circle is read once again: a blocker being
		-- taken off has no N zone's circle over it, and one being put may
		-- have lost its clear N before the proposal was built
		if type(rec.area) == "table" then
			s.areas[#s.areas + 1] = rec.area
		end
		changed = true
	end
	-- only when the queue is empty: the current N zones with "clear now"
	-- again, for the streets a town has laid since. A cut N never wants a
	-- blocker, so its streets would only be read for nothing; a blocker to
	-- take off after an N goes or moves comes from the circle zones.remove
	-- and zones.edit put in s.areas.
	if #s.queue == 0 then
		for _, z in ipairs(s.zones) do
			if z.kind == "N" and z.clear == true then circles[#circles + 1] = zones.nArea(z.poly) end
		end
	end
	local queued = #circles > 0 and zones.queuedIds(s) or nil
	for _, c in ipairs(circles) do
		if c and geom.finite(c.x) and geom.finite(c.y) and geom.finite(c.r) then
			for _, e in ipairs(w.inCircle(c.x, c.y, c.r, "BASE_EDGE")) do
				if zones.enqueue(s, e, s.t, queued) then changed = true end
			end
		end
	end
	return changed
end

-- the circle that finds a street again from its ends (a rebuild moves
-- them little): the middle, half the length + REBUILT_MARGIN; nil when the
-- ends cannot be read
local function streetArea(a, b)
	if type(a) == "table" and type(b) == "table" and geom.finite(a[1]) and geom.finite(a[2])
		and geom.finite(b[1]) and geom.finite(b[2]) then
		local dx, dy = b[1] - a[1], b[2] - a[2]
		return { x = (a[1] + b[1]) / 2, y = (a[2] + b[2]) / 2,
			r = math.sqrt(dx * dx + dy * dy) / 2 + game.REBUILT_MARGIN }
	end
	return nil
end
game.streetArea = streetArea

-- the street read is the one a rebuild was sent for and the proposal is
-- not built yet (the old id still reads): not decided, not sent again
local function sentNotBuilt(s, key, e)
	local rec = s.edges[key]
	return type(rec) == "table" and rec.pending == true and rec.was ~= nil and rec.was == e
end

local function keepEdges(s, key, st, e, wantL, wantR)
	if wantL or wantR then
		-- always the id and sides seen now: a rebuild gives the street a
		-- new id, and the record is what the probe reads
		local old = s.edges[key]
		s.edges[key] = { n0 = st.n0, n1 = st.n1, e = e, left = wantL, right = wantR,
			t = old and old.t or s.t }
	else
		s.edges[key] = nil
	end
	s.tries[key] = nil
end

-- sends one rebuild. Returns ok, res (rebuildStreet's).
local function rebuild(s, key, st, e, wantL, wantR, w, ctx)
	ctx.rebuilt = ctx.rebuilt + 1
	local sent = s.stats.sentByKey
	if type(sent) ~= "table" then sent = {}; s.stats.sentByKey = sent end
	sent[key] = (sent[key] or 0) + 1
	local ok, res = w.rebuildStreet(e, wantL, wantR, ctx.bid, ctx.tramModes)
	if ok then
		s.stats.rebuilt = s.stats.rebuilt + 1
		s.tries[key] = nil
		-- the street's place on the next sweep, so the new id is read even
		-- when the N zones' own sweep waits for a busy queue
		local area = streetArea(st.a, st.b)
		if area then s.areas[#s.areas + 1] = area end
		-- the proposal is built on a later frame under a new id, unknown
		-- here: the record waits for the keep that reads it (game.sweep
		-- drops it when that never comes). Also when the blocker only comes
		-- off (left and right false): the record says the street was sent,
		-- so it is not sent again before it is built.
		s.edges[key] = { n0 = st.n0, n1 = st.n1, e = nil, was = e, pending = true,
			left = wantL, right = wantR, t = s.t, area = area, misses = 0 }
	elseif res == "tram_lost" then
		zones.setSkip(s, key, "tram_lost", st)
		s.stats.tramSkipped = s.stats.tramSkipped + 1
	elseif res == "split" then
		zones.setSkip(s, key, "split", st)
	end
	return ok, res
end

-- One street from the queue: keep, put it on the waiting list (rebuilds go
-- only from there), try later or leave. A street on the waiting list or
-- sent and not built yet is left as it is.
function game.street(s, e, w, ctx)
	local st = w.readStreet(e, ctx.bid, ctx.tracks)
	if st == nil then return "gone" end
	local key = zones.edgeKey(st.n0, st.n1)
	if key ~= nil then
		-- decided when it is taken from the list (next, tries, why stay)
		if s.wait[key] then return "waiting" end
		if sentNotBuilt(s, key, e) then return "sent" end
	end
	local verdict, why, wantL, wantR = zones.streetDecision(s, st)
	if key == nil then
		-- nodes that are not numbers: no record can follow it (streetDecision)
		noteSkip(s, "?", why or "unreadable")
		return "skip"
	end
	if verdict == "keep" then
		keepEdges(s, key, st, e, wantL, wantR)
		return "keep"
	end
	if verdict == "later" then
		s.tries[key] = (s.tries[key] or 0) + 1
		zones.enqueue(s, e, s.t + game.LATER_DELAY)
		return "later"
	end
	if verdict == "skip" then
		if why == "busy" then zones.setSkip(s, key, "busy", st) end
		noteSkip(s, key, why)
		-- a blocker to come off whose busy test could not be read: the
		-- timed sweep reads only clear N, so no sweep may bring it back;
		-- the waiting list tries it again without a limit
		if why == "unreadable" and (wantL ~= nil or wantR ~= nil)
			and zones.direction(wantL, wantR) == "remove" then
			zones.waitPut(s, st, "remove")
		end
		return "skip"
	end
	-- rebuild, or a vehicle on it
	zones.waitPut(s, st, zones.direction(wantL, wantR))
	return "wait"
end

-- One street taken from the waiting list (the
-- table of where it goes): read again, its nodes matched, decided again.
-- The caller takes it only while a rebuild is left in this update.
function game.waitItem(s, key, it, w, ctx)
	local function drop() s.wait[key] = nil end
	-- the direction read now (nil before the street is decided): an item
	-- put as add turns into a remove when its clear N goes meanwhile
	local dir
	-- a street that only loses its blocker: its circle once more when it
	-- leaves the list unsent, as no N zone's sweep may cover it any more
	-- (the timed sweep reads only the N zones with clear now)
	local function reread()
		if it.why == "remove" or dir == "remove" then
			local area = streetArea(it.a, it.b)
			if area then s.areas[#s.areas + 1] = area end
		end
	end
	local st = w.readStreet(it.e, ctx.bid, ctx.tracks)
	-- gone, or the id names another street now (ids are used again); its
	-- place is read again from the ends saved on the item
	if st == nil or zones.edgeKey(st.n0, st.n1) ~= key then
		drop()
		s.stats.waitDropped = (s.stats.waitDropped or 0) + 1
		reread()
		return "dropped"
	end
	if sentNotBuilt(s, key, it.e) then
		drop()
		return "sent"
	end
	local verdict, why, wantL, wantR = zones.streetDecision(s, st)
	if wantL ~= nil or wantR ~= nil then dir = zones.direction(wantL, wantR) end
	if verdict == "keep" then
		drop()
		keepEdges(s, key, st, it.e, wantL, wantR)
		return "keep"
	end
	if verdict == "wait" then
		it.tries = (tonumber(it.tries) or 0) + 1
		it.next = s.t + zones.WAIT_DELAY
		return "wait"
	end
	if verdict == "later" then
		-- construction, track: waiting does not change them; back on the
		-- queue's way (put off MAX_TRIES times, then left for good)
		drop()
		s.tries[key] = (s.tries[key] or 0) + 1
		zones.enqueue(s, it.e, s.t + game.LATER_DELAY)
		return "later"
	end
	if verdict == "skip" then
		if why == "unreadable" then
			-- may read on the next try: stays, without a limit (the queue
			-- would only bring it back on the next sweep)
			it.next = s.t + zones.WAIT_DELAY
			noteSkip(s, key, why)
			return "unreadable"
		end
		drop()
		if why == "busy" then zones.setSkip(s, key, "busy", st) end
		noteSkip(s, key, why)
		reread()
		return "skip"
	end
	-- rebuild
	local ok, res = rebuild(s, key, st, it.e, wantL, wantR, w, ctx)
	if ok then
		drop()
		return "rebuilt"
	end
	if res == "tram_lost" or res == "split" then
		drop()
		noteSkip(s, key, res)
		return "refused"
	end
	it.fails = (tonumber(it.fails) or 0) + 1
	it.next = s.t + zones.WAIT_DELAY
	if it.fails >= zones.WAIT_MAX_FAILS then
		-- not left for good (no s.skip): the sweep brings it back while an
		-- N zone wants it, after a pause
		drop()
		noteSkip(s, key, res or "error")
		reread()
	end
	return "refused"
end

-- Moves s.t on: the game time in s, as the vanilla towns script measures
-- time by GAME_TIME's gameTime and uses dt only to see a pause; the sum of
-- dt only while gameTime cannot be read. Never back (a read gone wrong must
-- not hold the watch and the queue). s.clock keeps what was read, for the
-- probe to compare gameTime with the dt sum (docs/e2e.md 7a).
-- Returns the clock read (nil when unreadable).
function game.tick(s, dt, w)
	local c = w.clock and w.clock() or nil
	if type(c) ~= "table" or not geom.finite(c.gameTime) then c = nil end
	local rec = type(s.clock) == "table" and s.clock or {}
	rec.dtSum = (tonumber(rec.dtSum) or 0) + dt
	if c then
		s.t = math.max(s.t, c.gameTime / 1000)
		rec.src, rec.gameTime, rec.gameTime0, rec.updateCount = "gameTime", c.gameTime, c.gameTime0, c.updateCount
	else
		s.t = s.t + dt
		rec.src, rec.gameTime, rec.gameTime0, rec.updateCount = "dt", nil, nil, nil
	end
	s.clock = rec
	return c
end

-- One update of the game script. dt: simulated seconds, used only to see a
-- pause and when gameTime cannot be read (game.tick). The removals sent
-- are in s.sent (sendRemoval). Returns whether anything beyond the
-- clocks (t, clock, nextWatch, nextSweep) changed. The game script saves
-- after every update all the same: in the game what is not set is taken
-- back before the next update, the clocks too (B1, docs/e2e.md).
function game.update(s, dt, w)
	if type(dt) ~= "number" or dt <= 0 then return false end
	local changed = false
	local c = game.tick(s, dt, w)
	if #s.zones > 0 then
		local now = c and c.gameTime
		local sends = readySends(s)
		local n = patrol.tick(s, dt, w, now, { max = game.WATCH_MAX, interval = game.WATCH_INTERVAL,
			resend = game.RESEND_AFTER,
			send = function(b, why, at) return sendRemoval(s, w, now, sends, b, why, at) end,
			circles = function(max) return game.watch(s, w, now, max) end })
		if n > 0 then changed = true end
	else
		-- no zone left: the watch does not run, so it would never forget the
		-- old sends and they would stay in the save; with no zone none is due
		if type(s.sent) ~= "table" or next(s.sent) ~= nil then s.sent = {}; changed = true end
		if type(s.sentOnce) ~= "table" or next(s.sentOnce) ~= nil then s.sentOnce = {}; changed = true end
		if next(game.mine.seen) ~= nil then game.mine.seen = {} end
		if patrol.clear(s) then changed = true end
	end
	if s.t >= (s.nextSweep or 0) then
		s.nextSweep = s.t + game.SWEEP_INTERVAL
		if game.sweep(s, w) then changed = true end
	end
	-- only when something is due: a list of streets that all wait for later
	-- does not build the track map on every update
	local waitDue = zones.waitTake(s) ~= nil
	if waitDue or zones.queueDue(s) then
		local bid = w.blockerId()
		if bid < 0 then
			-- the blocker is not loaded: nothing can be put on the streets.
			-- The waiting list stays for when it is (removing a blocker needs
			-- it too), its due items a WAIT_DELAY later.
			s.queue = {}
			for _, it in pairs(s.wait) do
				if type(it) == "table" and (tonumber(it.next) or 0) <= s.t then it.next = s.t + zones.WAIT_DELAY end
			end
			noteSkip(s, "*", "no_blocker")
			changed = true
		else
			-- the track map once for all the streets of this update
			local ctx = { bid = bid, rebuilt = 0, tramModes = w.tramModes(),
				tracks = w.trackMap and w.trackMap() or false }
			local reads = 0
			-- the waiting list first, while a rebuild is left: taken on, the
			-- same items would come back and use up the reads
			while reads < game.READ_PER_UPDATE and ctx.rebuilt < game.REBUILD_PER_UPDATE do
				local key, it = zones.waitTake(s)
				if key == nil then break end
				reads = reads + 1
				changed = true
				game.waitItem(s, key, it, w, ctx)
			end
			while reads < game.READ_PER_UPDATE do
				local e = zones.dequeue(s)
				if e == nil then break end
				reads = reads + 1
				changed = true
				game.street(s, e, w, ctx)
			end
		end
	end
	return changed
end

------------------------------------------------------------------------
-- drawing (the window, while it is open)
------------------------------------------------------------------------

-- the shapes to draw: { key, poly, color } for every parcel with a use and
-- every N zone
function game.shapes(s)
	local out = {}
	for _, z in ipairs(s.zones or {}) do
		if z.kind == "N" then
			out[#out + 1] = { key = game.DRAW_PREFIX .. z.id, poly = z.poly, color = game.color("N") }
		elseif z.kind == "auto" then
			for k, p in ipairs(z.parcels or {}) do
				local c = game.color(p.use)
				if c and geom.validPoly(p.poly) then
					out[#out + 1] = { key = game.DRAW_PREFIX .. z.id .. "_" .. k, poly = p.poly, color = c }
				end
			end
		end
	end
	return out
end

-- The shapes of zone z with polys (zones.polysOf numbering) in place of
-- its own, while a point is dragged: under game.shapes' keys, so they
-- replace the zone's own shapes rather than lie over them in another
-- colour, in the zone's colours at DRAG_ALPHA (Smart Zoning draws the
-- dragged zone so, drawZone(z, true, drag.pts)). Only the parcels that
-- game.shapes draws, so a key the overlay does not know is never set;
-- only (a list of parcel numbers, optional) limits them further.
function game.dragShapes(z, polys, only)
	local out = {}
	if type(z) ~= "table" or type(polys) ~= "table" then return out end
	local want
	if type(only) == "table" then
		want = {}
		for _, k in ipairs(only) do want[k] = true end
	end
	local function add(key, own, poly, color)
		if color and geom.validPoly(own) and geom.validPoly(poly) then
			out[#out + 1] = { key = key, poly = poly, color = color }
		end
	end
	if z.kind == "N" then
		if not want or want[1] then add(game.DRAW_PREFIX .. z.id, z.poly, polys[1], game.color("N", game.DRAG_ALPHA)) end
	elseif z.kind == "auto" then
		for k, p in ipairs(z.parcels or {}) do
			if not want or want[k] then
				add(game.DRAW_PREFIX .. z.id .. "_" .. k, p.poly, polys[k], game.color(p.use, game.DRAG_ALPHA))
			end
		end
	end
	return out
end

-- The zones on the map while the window is open (the colours are the window's, so the map is clean while the player
-- builds). Called by the layer script, in the GUI state; g is its own
-- { drawn = revision, keys }. Open: draws when the revision moved (or on
-- opening). Closed: removes every key it drew. Returns g, keys drawn.
function game.overlay(s, g, w, open)
	g = type(g) == "table" and g or {}
	local keys = g.keys or {}
	if not open or type(s) ~= "table" then
		for _, key in ipairs(keys) do w.removeZone(key) end
		g.keys, g.drawn = {}, nil
		return g, 0
	end
	if g.drawn ~= nil and g.drawn == s.revision then return g, #keys end
	for _, key in ipairs(keys) do w.removeZone(key) end
	keys = {}
	for _, sh in ipairs(game.shapes(s)) do
		if w.setZone(sh.key, sh.poly, sh.color) then keys[#keys + 1] = sh.key end
	end
	g.keys, g.drawn = keys, s.revision
	return g, #keys
end

return game
