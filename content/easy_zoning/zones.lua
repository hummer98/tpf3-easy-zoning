-- The game script's state and the decisions made on it. Pure Lua: what the engine says comes in as plain
-- tables (world.lua reads it), so everything here is unit tested.
--
-- The state goes into the save. Maps are keyed by strings (the zone id as
-- a string, the node pair as "a-b"), lists are plain arrays.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"
local judge = require "hummer_easy_zoning::/easy_zoning/judge.lua"
local input = require "hummer_easy_zoning::/easy_zoning/input.lua"

local zones = {}

zones.VERSION = 1
-- the save keeps the tracing of the newest groups only (the state is in
-- the save, the trace is for reading what went wrong with a fresh zone).
-- One entry per group of 3 zones: the trace is a large table, and an entry
-- per zone held it three times wherever the state is copied (the probe's
-- plain() copies each reference whole) [【推測】 the same for the saved state]
zones.TRACE_KEEP = 20
-- metres around an N zone searched for streets whose plots reach into it
zones.AREA_MARGIN = 150
-- points on each street side tested against the N zones: fractions along
-- the street and distances from its centre line (town plots reach about
-- 30 m from the centre line, up to 4 parcels deep)
zones.SIDE_FRACTIONS = { 0.1, 0.3, 0.5, 0.7, 0.9 }
zones.SIDE_DISTANCES = { 10, 22, 34 }
-- a street that cannot be rebuilt now (a vehicle on it) is tried again
-- later, this many times
zones.MAX_TRIES = 3
-- a street with a vehicle on it waits in s.wait and is read again this many
-- seconds later (the user's "polling", 2026-12-18: fixed, as simple as can
-- be; longer than the sweep, so a street with much traffic is not read on
-- every update), without a limit
zones.WAIT_DELAY = 10
-- sends that came back with an error before a waiting street leaves the
-- list: a pause, not a stop (the sweep puts it back while an N zone wants
-- it), so a street the engine refuses is not sent every 10 s
zones.WAIT_MAX_FAILS = 3

local USES = { "R", "C", "I" }
local USE_KEY = { R = "res", C = "com", I = "ind" }

function zones.newState()
	return {
		version = zones.VERSION,
		nextId = 1,
		nextGroup = 1, -- the three zones made at one junction share a group number
		revision = 0, -- bumped on every change the map shows: the window redraws on it
		t = 0,       -- game time in s (GAME_TIME's gameTime / 1000; the sum of dt while it cannot be read)
		clock = { dtSum = 0 }, -- the last read: { src, gameTime, gameTime0, updateCount, dtSum } (game.tick)
		zones = {},  -- auto: { id, kind = "auto", node, town, group, center, radius, angle, parcels = { one }, ... } (a save from before may have 4 parcels and lines); N: { id, kind = "N", poly (4 points), clear }; moved ones carry src (zones.addMigrated)
		traces = {}, -- { { ids, group, trace } }, the newest TRACE_KEEP groups (a save from before: { id, trace })
		stats = {
			removed = 0,
			removedByUse = { R = 0, C = 0, I = 0 },
			removedByWhy = {},  -- "N" | "wrong_use" -> n
			removedByZone = {}, -- tostring(zone id) -> { [parcel index or "N"] = n }
			refused = {},       -- why an add was refused -> n
			rebuilt = 0,
			tramSkipped = 0,
			skipped = {},       -- why a street was left as it is -> n
			sentByKey = {},     -- edgeKey -> rebuilds sent for that street (e2e 12 reads it per street)
			townless = 0,       -- auto zones made without a town (no limit put on them)
			waitDropped = 0,    -- waiting streets dropped when taken: gone, or the id now names other nodes
			sends = { sent = 0, held = 0, again = 0 }, -- the watch's removals: sent, held back by s.sent, sent to a building sent before (game.watch)
		},
		edges = {}, -- edgeKey -> { n0, n1, e, left, right, t } (pending: rebuilt, new id not read yet; misses): streets carrying the blocker
		areas = {}, -- { { x, y, r } }: where the streets are to be looked at again
		queue = {}, -- { { e, n0, n1, at } }: streets to look at, oldest first
		skip = {},  -- edgeKey -> why: streets left alone for good
		skipAt = {}, -- edgeKey -> { ax, ay, bx, by }: the ends of a skipped street, so an N zone's removal can forget it
		tries = {}, -- edgeKey -> times a busy street (construction, track) was put off
		wait = {},  -- edgeKey -> { e, n0, n1, a, b, why = "add" | "remove", tries, fails, next, since }: streets to rebuild (zones.waitPut)
		sent = {},  -- zones.sendKey -> s.t: removals sent and not built yet, forgotten after RESEND_AFTER s
		sentOnce = {}, -- zones.sendKey -> { t, x, y, built } of its last removal, forgotten after SENT_REMEMBER s: tells a second send (stats.sends.again)
		watchLocal = {}, -- mark of a Lua state -> { sent, again, t }: that state's own count of its sends (game.mine), the newest WATCH_LOCAL_KEEP states
		towns = {}, -- the watch town by town: what these three hold is told in patrol.lua
		pending = {},
		fresh = {},
		last = nil, -- the result of the last event (read by the probe and the window)
		nextWatch = 0,
	}
end

local function fill(s, k, v)
	if type(s[k]) ~= "table" then s[k] = v end
end

-- a state from the save: missing parts are filled, another version starts
-- over (a new game is the target)
function zones.load(s)
	if type(s) ~= "table" or s.version ~= zones.VERSION then return zones.newState() end
	local fresh = zones.newState()
	for _, k in ipairs({ "zones", "traces", "stats", "edges", "areas", "queue", "skip", "skipAt", "tries", "wait", "clock", "sent", "sentOnce", "watchLocal",
		"towns", "pending", "fresh" }) do
		fill(s, k, fresh[k])
	end
	for k, v in pairs(fresh.stats) do
		if s.stats[k] == nil then s.stats[k] = v end
	end
	-- an N zone from before "clear now" was chosen per zone: off, the default
	for _, z in ipairs(s.zones) do
		if type(z) == "table" and z.kind == "N" and z.clear ~= true then z.clear = false end
	end
	-- the sends of a save from before the keys named the start too: dropped,
	-- as such a key may be another building's by now
	for _, k in ipairs({ "sent", "sentOnce" }) do
		for key in pairs(s[k]) do
			if type(key) ~= "string" or not key:find("@", 1, true) then s[k][key] = nil end
		end
	end
	if type(s.watchRun) ~= "table" then s.watchRun = nil end
	if type(s.watchSum) ~= "table" then s.watchSum = nil end
	if type(s.townStat) ~= "table" then s.townStat = nil end
	if s.watchMode ~= "town" and s.watchMode ~= "circle" then s.watchMode = nil end
	if type(s.nextId) ~= "number" then s.nextId = 1 end
	if type(s.nextGroup) ~= "number" then s.nextGroup = 1 end
	if type(s.revision) ~= "number" then s.revision = 0 end
	if type(s.t) ~= "number" then s.t = 0 end
	if type(s.nextWatch) ~= "number" then s.nextWatch = 0 end
	-- the watch's read-out and round (game.watch): dropped when not the
	-- shape it writes, the watch starts a new round
	if type(s.watchStat) ~= "table" then s.watchStat = nil end
	-- the last auto zone's cost (game.addAuto): only a table is kept
	if type(s.build) ~= "table" then s.build = nil end
	if type(s.watchTop) ~= "number" then s.watchTop = nil end
	local okRound = type(s.watchRound) == "table"
	if okRound then
		for _, g in ipairs(s.watchRound) do
			if type(g) ~= "table" then okRound = false; break end
		end
	end
	if not okRound then s.watchRound = nil end
	return s
end

function zones.bump(s)
	s.revision = (s.revision or 0) + 1
end

local function count(map, k)
	map[k] = (map[k] or 0) + 1
end
zones.count = count

function zones.refuse(s, why, extra)
	count(s.stats.refused, why)
	s.last = { ok = false, why = why, t = s.t }
	if type(extra) == "table" then
		for k, v in pairs(extra) do s.last[k] = v end
	end
	return s.last
end

local function newId(s)
	local id = s.nextId
	s.nextId = id + 1
	return id
end

local function pt(p) return { p[1], p[2] } end

local function copyPts(pts)
	local out = {}
	if type(pts) == "table" then
		for i = 1, #pts do out[i] = pt(pts[i]) end
	end
	return out
end

-- The three auto zones of one junction: residential,
-- commercial, industrial, each one parcel of its own, made together from
-- make.build's answer (ok = true). info: { town } (the town entity the
-- window read at the click, nil when it could not; kept as made). They
-- share a group number and the split's trace; they share edges only, so
-- moving one's corner leaves a gap or an overlap (no shared points).
-- All or none: a part without a polygon or use makes none. Returns the
-- zones, or nil and why.
function zones.addAutoGroup(s, made, info)
	info = type(info) == "table" and info or {}
	if type(made) ~= "table" or made.ok ~= true or type(made.parts) ~= "table" or #made.parts ~= 3
		or type(made.center) ~= "table" then
		return nil, "bad_input"
	end
	for _, p in ipairs(made.parts) do
		if type(p) ~= "table" or not USE_KEY[p.use] or not geom.validPoly(p.poly) then return nil, "bad_input" end
	end
	if type(s.nextGroup) ~= "number" then s.nextGroup = 1 end
	local group = s.nextGroup
	s.nextGroup = group + 1
	local plan = made.plan
	local out, ids = {}, {}
	-- one entry for the group, all three ids on it: removing one zone keeps
	-- the trace readable from the other two
	s.traces[#s.traces + 1] = { ids = ids, group = group, trace = made.trace }
	for k, p in ipairs(made.parts) do
		local id = newId(s)
		local z = {
			id = id, kind = "auto", node = made.node, town = info.town, group = group,
			center = pt(made.center), radius = made.radius, angle = made.angle,
			parcels = { {
				poly = copyPts(p.poly), use = p.use, count = p.count, num = p.num,
				share = p.share, rule = p.rule, tie = p.tie,
			} },
			mode = plan and plan.mode, outside = made.counts and made.counts.outside,
		}
		s.zones[#s.zones + 1] = z
		out[k], ids[k] = z, id
	end
	while #s.traces > zones.TRACE_KEEP do table.remove(s.traces, 1) end
	s.last = { ok = true, id = ids[1], ids = { ids[1], ids[2], ids[3] }, group = group, kind = "auto", node = made.node,
		town = info.town, t = s.t }
	zones.bump(s)
	return out
end

-- the bounding box of a polygon: { x0, y0, x1, y1, w, h }
function zones.bounds(poly)
	if not geom.validPoly(poly) then return nil end
	local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
	for _, p in ipairs(poly) do
		x0, x1 = math.min(x0, p[1]), math.max(x1, p[1])
		y0, y1 = math.min(y0, p[2]), math.max(y1, p[2])
	end
	return { x0 = x0, y0 = y0, x1 = x1, y1 = y1, w = x1 - x0, h = y1 - y0 }
end

-- the circle around an N zone's polygon: r = half the diagonal of its box
-- (+ margin, for the circle in which streets may face it)
function zones.circleOf(poly, margin)
	local b = zones.bounds(poly)
	if not b then return nil end
	return { x = (b.x0 + b.x1) / 2, y = (b.y0 + b.y1) / 2,
		r = math.sqrt(b.w * b.w + b.h * b.h) / 2 + (margin or 0) }
end

function zones.nArea(poly)
	return zones.circleOf(poly, zones.AREA_MARGIN)
end

-- An N zone from input.rect's answer. Its streets are looked at again.
-- After this the zone is its points (zones.edit), no longer a rectangle.
-- clear ("clear now", chosen once when it is made; false when left out):
-- the streets facing it get the blocker, so the plots along them go. Off,
-- the zone only cancels the buildings being built in it (the user's
-- decision 1, 2026-12-18).
function zones.addN(s, rect, clear)
	local id = newId(s)
	local z = { id = id, kind = "N", poly = copyPts(rect.poly), clear = clear == true }
	s.zones[#s.zones + 1] = z
	s.areas[#s.areas + 1] = zones.nArea(z.poly)
	s.last = { ok = true, id = id, kind = "N", clear = z.clear, t = s.t }
	zones.bump(s)
	return z
end

-- A zone drawn by hand: poly checked by
-- input.drawnPoly, use R/C/I/N checked by the caller (game.addDrawn).
-- R/C/I is an auto zone of one parcel with no junction, circle or town,
-- like a moved one, so it never takes the town's one auto zone
-- (zones.townTaken skips it). N is an N zone of the drawn polygon. shape
-- ("rect" | "poly", the tool it was drawn with) is kept as hand, for the
-- window's list and the e2e; only rect and poly are kept.
local HAND = { rect = true, poly = true }

function zones.addDrawn(s, use, poly, clear, shape)
	local hand = HAND[shape] and shape or nil
	local z
	if use == "N" then
		z = zones.addN(s, { poly = poly }, clear == true)
		z.hand = hand
	else
		z = { id = newId(s), kind = "auto", parcels = { { poly = copyPts(poly), use = use } }, hand = hand }
		s.zones[#s.zones + 1] = z
		s.last = { ok = true, id = z.id, kind = "auto", t = s.t }
		zones.bump(s)
	end
	s.last.n, s.last.hand = #poly, hand
	return z
end

-- A zone moved from Town Zoning or Smart Zoning:
-- z = { kind = "auto" | "N", poly, use (auto), src = { mod, id } },
-- checked by the caller (game.migrate). An auto zone is one parcel with no
-- junction, circle, split lines or town: it is not "the town's auto zone"
-- (so the town can still get one; zones.townTaken skips it).
-- An N zone only cancels buildings (clear off: TZ and SZ had no "clear
-- now" of this mod's kind). Does not bump: the caller adds a batch.
function zones.addMigrated(s, z)
	local id = newId(s)
	local out
	if z.kind == "N" then
		out = { id = id, kind = "N", poly = copyPts(z.poly), clear = false, src = z.src }
		s.areas[#s.areas + 1] = zones.nArea(out.poly)
	else
		out = { id = id, kind = "auto", parcels = { { poly = copyPts(z.poly), use = z.use } }, src = z.src }
	end
	s.zones[#s.zones + 1] = out
	return out
end

-- the polygons a zone's points live on: an auto zone's parcels, or the
-- one polygon of an N zone
function zones.polysOf(z)
	if type(z) ~= "table" then return {} end
	if z.kind == "N" then return { z.poly } end
	local out = {}
	for k, p in ipairs(z.parcels or {}) do out[k] = p.poly end
	return out
end

-- the circle around all of a zone's points (+ margin)
function zones.circleOfZone(z, margin)
	local all = {}
	for _, poly in ipairs(zones.polysOf(z)) do
		if type(poly) == "table" then
			for _, p in ipairs(poly) do all[#all + 1] = p end
		end
	end
	if #all < 3 then return nil end
	return zones.circleOf(all, margin)
end

-- the bounding box of a list of polygons, nil when none can be read
function zones.boxOfPolys(polys)
	local all = {}
	for _, poly in ipairs(polys) do
		local b = zones.bounds(poly)
		if b then all[#all + 1] = { b.x0, b.y0 }; all[#all + 1] = { b.x1, b.y1 } end
	end
	if #all == 0 then return nil end
	-- zones.bounds wants three points
	all[#all + 1] = all[1]
	return zones.bounds(all)
end

function zones.boxOfZone(z)
	return zones.boxOfPolys(zones.polysOf(z))
end

-- whether two boxes have a point in common (an edge counts)
function zones.boxesMeet(a, b)
	return a ~= nil and b ~= nil and a.x0 <= b.x1 and b.x0 <= a.x1 and a.y0 <= b.y1 and b.y0 <= a.y1
end

local EDIT_OPS = { move = true, addPoint = true, delPoint = true }

-- One point edit of a zone (the user, 2026-12-18: every zone is fine
-- tuned by its points after it is made; points can be added and deleted;
-- Snap pulls a released point to a junction or a street).
--   op "move": a = { i, p, snap }; "addPoint": a = { i, j (optional), p,
--   snap } (on the edge from point i to j, j = the next point when nil);
--   "delPoint": a = { i }. a.rev (optional): the zone's rev the point
--   numbers were taken from; another rev is refused as "stale", as the
--   numbers may name other points by now (the probe's e2e.* events leave
--   it out and are not checked).
--   net: split.fromEdges's table around p (read by the game script), used
--   when a.snap is true.
-- The point numbers are input.points' places. Uses stay as they were made
-- (no new assignment); the caller counts the buildings again. A refused
-- edit leaves the zone as it was, which puts the point back. The streets
-- around the old and the new shape of an N zone are looked at again.
-- before(z, polys) (optional) is called with the new polygons once the edit
-- is sure to be made, while the zone still has the old ones.
-- Returns s.last.
function zones.edit(s, id, op, a, net, before)
	a = type(a) == "table" and a or {}
	local z = zones.find(s, id)
	if not EDIT_OPS[op] then return zones.refuse(s, "bad_op", { id = id, op = op }) end
	if not z then return zones.refuse(s, "no_zone", { id = id, op = op }) end
	if a.rev ~= nil and tonumber(a.rev) ~= (z.rev or 0) then
		return zones.refuse(s, "stale", { id = z.id, op = op, i = a.i, rev = z.rev or 0 })
	end
	local polys = zones.polysOf(z)
	local p, snapWhy, snapId = a.p, nil, nil
	if op ~= "delPoint" then
		if a.snap == true then
			p, snapWhy, snapId = input.snap(a.p, net, input.SNAP_M)
		else
			snapWhy = "none"
		end
	end
	local out, why, parcel -- on success: the polygons, the changed parcel numbers
	if op == "move" then
		out, why, parcel = input.movePoints(polys, a.i, p)
	elseif op == "addPoint" then
		out, why, parcel = input.insertPoint(polys, a.i, a.j, p)
	else
		out, why, parcel = input.deletePoint(polys, a.i)
	end
	if not out then
		return zones.refuse(s, why, { id = z.id, op = op, i = a.i, parcel = parcel, snap = snapWhy })
	end
	if before then before(z, out) end
	if z.kind == "N" then
		-- streets along the old shape may lose their blocker; the waiting
		-- ones of both shapes are decided again (the skips stay)
		local before = zones.nArea(z.poly)
		s.areas[#s.areas + 1] = before
		zones.waitDrop(s, before)
		z.poly = out[1]
		local after = zones.nArea(z.poly)
		s.areas[#s.areas + 1] = after
		zones.waitDrop(s, after)
	else
		for k, poly in ipairs(out) do z.parcels[k].poly = poly end
		-- the split lines and the circle no longer describe the shape
		z.edited = (z.edited or 0) + 1
	end
	-- the point numbers the window holds are old now
	z.rev = (z.rev or 0) + 1
	local at = p and type(p) == "table" and { p[1] or p.x, p[2] or p.y } or nil
	s.last = { ok = true, id = z.id, kind = z.kind, op = op, i = tonumber(a.i), p = at,
		snap = snapWhy, snapId = snapId, changed = why, rev = z.rev, t = s.t }
	zones.bump(s)
	return s.last
end

-- the buildings counted again in an edited auto zone's parcels
-- (assign.count's answer); the uses stay
function zones.recount(z, counts)
	if type(z) ~= "table" or z.kind ~= "auto" or type(counts) ~= "table" then return end
	z.outside = counts.outside
	for k, p in ipairs(z.parcels or {}) do
		p.count = counts.cap and counts.cap[k] or nil
		p.num = counts.num and counts.num[k] or nil
	end
end

function zones.find(s, id)
	id = tonumber(id)
	for i, z in ipairs(s.zones) do
		if z.id == id then return z, i end
	end
	return nil
end

-- Whether zone id can take the type use: the zone (and "same" when every
-- parcel has it already), or nil and why. A no building zone is another
-- kind (its streets are held), so neither it nor "N" is a type here.
function zones.canSetUse(s, id, use)
	local z = zones.find(s, id)
	if not z then return nil, "no_zone" end
	if z.kind ~= "auto" or type(use) ~= "string" or not USE_KEY[use] then return nil, "bad_use" end
	local n, same = 0, true
	for _, p in ipairs(type(z.parcels) == "table" and z.parcels or {}) do
		if type(p) == "table" then
			n = n + 1
			if p.use ~= use then same = false end
		end
	end
	if n == 0 then return nil, "no_zone" end
	return z, same and "same" or nil
end

-- Gives every parcel of z the type use (an old zone has four, and the
-- window shows one type for them). The reasons the buildings gave for the
-- old type go; useSet keeps that it was changed by hand. rev stays: it
-- counts the points, and an edit already on its way must not be refused.
function zones.setUse(s, z, use)
	for _, p in ipairs(z.parcels) do
		if type(p) == "table" then p.use, p.rule, p.tie = use, nil, nil end
	end
	z.useSet = true
	s.last = { ok = true, id = z.id, use = use, t = s.t }
	zones.bump(s)
	return s.last
end

-- Removes a zone. An N zone's streets are looked at again, so the blocker
-- comes off where no other N zone wants it. Removed buildings stay removed.
function zones.remove(s, id)
	local z, i = zones.find(s, id)
	if not z then return zones.refuse(s, "no_zone", { id = id }) end
	table.remove(s.zones, i)
	for k = #s.traces, 1, -1 do
		local t = s.traces[k]
		if type(t) == "table" and t.id == z.id then table.remove(s.traces, k)
		elseif type(t) == "table" and type(t.ids) == "table" then
			for j = #t.ids, 1, -1 do
				if t.ids[j] == z.id then table.remove(t.ids, j) end
			end
			if #t.ids == 0 then table.remove(s.traces, k) end
		end
	end
	if z.kind == "N" then
		local c = zones.nArea(z.poly)
		s.areas[#s.areas + 1] = c
		zones.forgetSkips(s, c)
		zones.waitDrop(s, c)
	end
	s.last = { ok = true, id = z.id, kind = z.kind, removed = true, t = s.t }
	zones.bump(s)
	return s.last
end

-- the trace of a zone: its group's entry, or one of the old shape (one
-- entry per zone, a save from before)
function zones.traceOf(s, id)
	id = tonumber(id)
	for _, t in ipairs(s.traces) do
		if type(t) == "table" then
			if t.id == id then return t.trace end
			if type(t.ids) == "table" then
				for _, i in ipairs(t.ids) do
					if i == id then return t.trace end
				end
			end
		end
	end
	return nil
end

-- whether a point is in an N zone with "clear now": only those want the
-- blocker on their streets (an N zone without it leaves the streets as
-- they are)
local function inClearN(s, x, y)
	for _, z in ipairs(s.zones) do
		if z.kind == "N" and z.clear == true and geom.pointInPolygon(x, y, z.poly) then return true end
	end
	return false
end

-- Whether a street side faces an N zone with "clear now": some of its plot
-- area lies in one. a, b: the ends {x, y} from node0 to node1; "left" is left looking
-- from node0 to node1 (the side of PARCEL.left and of the decoration's
-- boolean). Returns wantLeft, wantRight.
function zones.sides(s, a, b)
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local len = math.sqrt(dx * dx + dy * dy)
	if len < 0.01 then return false, false end
	local nx, ny = -dy / len, dx / len
	local want = { false, false }
	for side = 1, 2 do
		local sx, sy = side == 1 and nx or -nx, side == 1 and ny or -ny
		for _, f in ipairs(zones.SIDE_FRACTIONS) do
			for _, d in ipairs(zones.SIDE_DISTANCES) do
				if not want[side] and inClearN(s, a[1] + f * dx + d * sx, a[2] + f * dy + d * sy) then
					want[side] = true
				end
			end
		end
	end
	return want[1], want[2]
end

-- "n0-n1", the lower node first; nil when a node is not a number (userdata
-- from an engine change, nil): no record can follow such a street, so it
-- is left this time only (streetDecision's "unreadable").
function zones.edgeKey(n0, n1)
	local a, b = tonumber(n0), tonumber(n1)
	if not (a and b) then return nil end
	if a > b then a, b = b, a end
	return string.format("%d-%d", a, b)
end

-- A street left alone for good (busy too long, its tram lanes would not
-- copy, the rebuild splits it). st: the street (its ends are kept).
function zones.setSkip(s, key, why, st)
	s.skip[key] = why
	local a, b = type(st) == "table" and st.a, type(st) == "table" and st.b
	if type(a) == "table" and type(b) == "table" and geom.finite(a[1]) and geom.finite(a[2])
		and geom.finite(b[1]) and geom.finite(b[2]) then
		s.skipAt[key] = { a[1], a[2], b[1], b[2] }
	end
end

-- the distance squared from (x, y) to the segment p-q
local function segDist2(x, y, px, py, qx, qy)
	local dx, dy = qx - px, qy - py
	local len2 = dx * dx + dy * dy
	local f = 0
	if len2 > 0 then f = math.max(0, math.min(1, ((x - px) * dx + (y - py) * dy) / len2)) end
	local ex, ey = px + f * dx - x, py + f * dy - y
	return ex * ex + ey * ey
end

-- Forgets the skips in a circle (an N zone removed): the street was left
-- while that zone wanted the blocker; without the zone it is to be looked
-- at again, or a blocker put on before stays for good. A street is in the
-- circle when some part of it is, as the sweep's inCircle finds it (a long
-- street's middle may lie outside). A save from before keeps the middle
-- point only ({ x, y }).
function zones.forgetSkips(s, c)
	if not (c and geom.finite(c.x) and geom.finite(c.y) and geom.finite(c.r)) then return end
	for key, at in pairs(s.skipAt) do
		local d2
		if type(at) ~= "table" then
			d2 = nil
		elseif geom.finite(at[3]) and geom.finite(at[4]) then
			d2 = segDist2(c.x, c.y, at[1], at[2], at[3], at[4])
		elseif geom.finite(at[1]) and geom.finite(at[2]) then
			d2 = segDist2(c.x, c.y, at[1], at[2], at[1], at[2])
		end
		if d2 and d2 <= c.r * c.r then
			s.skip[key], s.skipAt[key], s.tries[key] = nil, nil, nil
		end
	end
end

-- the way a rebuild goes: "add" while one side still wants the blocker,
-- "remove" when it only comes off (the waiting list and the probe read it)
function zones.direction(wantL, wantR)
	return (wantL or wantR) and "add" or "remove"
end

-- What to do with one street, from what world.readStreet saw:
-- st = { e, n0, n1, a, b, hasL, hasR, others, objects, street, busy,
-- busyWhy, unreadable }.
-- Returns "keep" | "rebuild" | "wait" | "later" | "skip", why, wantL, wantR.
-- rebuild's why is the direction; "wait" (why "vehicles"): a vehicle is on
-- it, the only busy that goes by waiting, so it waits in s.wait without a
-- limit; the other busy (construction, track: busyWhy, or none given) is
-- put off MAX_TRIES times and then left for good, as before.
function zones.streetDecision(s, st)
	if type(st) ~= "table" or not st.street then return "skip", "not_street" end
	local key = zones.edgeKey(st.n0, st.n1)
	if key == nil then return "skip", "unreadable" end
	local wantL, wantR = zones.sides(s, st.a, st.b)
	if wantL == (st.hasL == true) and wantR == (st.hasR == true) then return "keep", nil, wantL, wantR end
	if s.skip[key] then return "skip", s.skip[key], wantL, wantR end
	-- a stop or another decoration on the street: leave it (the removal of
	-- buildings being built still works there)
	if (st.others or 0) > 0 then return "skip", "decorated", wantL, wantR end
	if (st.objects or 0) > 0 then return "skip", "objects", wantL, wantR end
	-- the busy test could not be read: left this time only, as it may be
	-- readable on the next sweep (not put off, not left for good)
	if st.unreadable then return "skip", "unreadable", wantL, wantR end
	if st.busy then
		if st.busyWhy == "vehicles" then return "wait", "vehicles", wantL, wantR end
		if (s.tries[key] or 0) >= zones.MAX_TRIES then return "skip", "busy", wantL, wantR end
		return "later", "busy", wantL, wantR
	end
	return "rebuild", zones.direction(wantL, wantR), wantL, wantR
end

local function finitePt(p)
	return type(p) == "table" and geom.finite(p[1]) and geom.finite(p[2])
end

-- A street onto the waiting list (rebuilds go only from there). One item
-- per street: when it is there already nothing changes. Its tries for the
-- other busy are forgotten. why: the direction when it was put (read by
-- the probe only: the way it is rebuilt is decided again when taken).
-- Returns whether it was put.
function zones.waitPut(s, st, why)
	local key = type(st) == "table" and zones.edgeKey(st.n0, st.n1)
	if not key then return false end
	if s.wait[key] then return false end
	s.wait[key] = {
		e = st.e, n0 = st.n0, n1 = st.n1,
		a = finitePt(st.a) and pt(st.a) or nil, b = finitePt(st.b) and pt(st.b) or nil,
		why = why, tries = 0, fails = 0, next = s.t, since = s.t,
	}
	s.tries[key] = nil
	return true
end

-- the waiting street due by now that waited longest (the key breaks a tie,
-- so the order does not hang on pairs): key, item; nil when none is due.
-- It stays on the list: the caller takes it off or moves its next.
function zones.waitTake(s)
	local bestKey, best
	for key, it in pairs(s.wait) do
		if type(it) == "table" and (tonumber(it.next) or 0) <= s.t then
			local since = tonumber(it.since) or 0
			if best == nil or since < (tonumber(best.since) or 0)
				-- tostring: a saved state with a number key must not make
				-- the compare raise inside every update
				or (since == (tonumber(best.since) or 0) and tostring(key) < tostring(bestKey)) then
				bestKey, best = key, it
			end
		end
	end
	return bestKey, best
end

function zones.waitCount(s)
	local n = 0
	for _ in pairs(type(s.wait) == "table" and s.wait or {}) do n = n + 1 end
	return n
end

-- whether a street queued to be looked at is due by now
function zones.queueDue(s)
	for _, q in ipairs(s.queue) do
		if (q.at or 0) <= s.t then return true end
	end
	return false
end

-- Drops the waiting streets in a circle (an N zone removed or edited), and
-- their tries: they are decided again when the sweep reads them. Only so
-- the window's count is right at once: a street dropped late is decided
-- again when taken all the same. An item whose ends cannot be read stays.
function zones.waitDrop(s, c)
	if not (c and geom.finite(c.x) and geom.finite(c.y) and geom.finite(c.r)) then return end
	for key, it in pairs(s.wait) do
		if type(it) == "table" and finitePt(it.a) and finitePt(it.b)
			and segDist2(c.x, c.y, it.a[1], it.a[2], it.b[1], it.b[2]) <= c.r * c.r then
			s.wait[key], s.tries[key] = nil, nil
		end
	end
end

-- the auto zone already made for a town (one per town, the user's
-- decision 3, 2026-12-18); N zones do not count
function zones.townTaken(s, town)
	if town == nil then return nil end
	for _, z in ipairs(s.zones) do
		if z.kind == "auto" and z.town ~= nil and z.town == town then return z end
	end
	return nil
end

-- the ids on the queue now, as a set. For one sweep only: kept longer (in
-- the module or the state) it would go wrong with the next change of the
-- queue, and each Lua state would have its own.
function zones.queuedIds(s)
	local ids = {}
	for _, q in ipairs(s.queue) do
		if q.e ~= nil then ids[q.e] = true end
	end
	return ids
end

-- a street put on the queue once (by its id; the node pair is the key the
-- state keeps, as a rebuild changes the id). queued (optional): the ids on
-- the queue as zones.queuedIds gave them, kept up here; with it the queue is
-- not looked through, which for thousands of streets put on at once is
-- millions of compares.
function zones.enqueue(s, e, at, queued)
	if queued then
		if queued[e] then return false end
		queued[e] = true
	else
		for _, q in ipairs(s.queue) do
			if q.e == e then return false end
		end
	end
	s.queue[#s.queue + 1] = { e = e, at = at or s.t }
	return true
end

-- the first queued street due by now, taken off the queue
function zones.dequeue(s)
	for i, q in ipairs(s.queue) do
		if (q.at or 0) <= s.t then
			table.remove(s.queue, i)
			return q.e
		end
	end
	return nil
end

-- What names a building in the records of the sends and in the watch's
-- list: its entity id and when it was begun, as an id is given again after
-- a removal and kept by a rebuild ("-": the start could not be read).
function zones.sendKey(e, built)
	return tostring(e) .. "@" .. (geom.finite(built) and string.format("%.0f", built) or "-")
end

-- One town building: b = { x, y, use, site, built }. Returns "remove", why
-- ("N" | "wrong_use"), where (judge.locate's); or "unknown", nil, where:
-- its use cannot be read and would decide; or nil: it stays, as right or as
-- neither being built nor begun since the zone's rule holds. go (optional):
-- it was seen to be so before, which stays true after its scaffold is gone.
-- list: the zones to judge by (s.zones when left out).
function zones.verdict(s, b, go, list)
	if type(b) ~= "table" or not geom.finite(b.x) or not geom.finite(b.y) then return nil end
	local at = judge.locate(list or s.zones, b.x, b.y)
	if not at.inN and at.zoneId == nil then return nil end
	local late = go == true or (geom.finite(b.built) and at.since ~= nil and b.built >= at.since)
	local verdict, why = judge.decide(at.use, b.use, b.site, at.inN, at.nClear, late, at.allowed)
	if verdict == "remove" then return "remove", why, at end
	if (b.site == true or late) and at.use ~= nil and not at.allowed.any and not USE_KEY[b.use] then return "unknown", nil, at end
	return nil
end

-- One town building: should it go? Returns why and where, or nil.
function zones.toRemove(s, b)
	local verdict, why, at = zones.verdict(s, b)
	if verdict ~= "remove" then return nil end
	return why, at
end

-- counts one removal sent
function zones.removed(s, b, why, at)
	local st = s.stats
	st.removed = st.removed + 1
	if USE_KEY[b.use] then st.removedByUse[b.use] = (st.removedByUse[b.use] or 0) + 1 end
	count(st.removedByWhy, why)
	local zid = at.inN and at.nId or at.zoneId
	if zid ~= nil then
		local k = tostring(zid)
		st.removedByZone[k] = st.removedByZone[k] or {}
		count(st.removedByZone[k], at.inN and "N" or tostring(at.parcel))
	end
end

-- a short view for the probe and the window list: one row per zone
function zones.summary(s)
	local out = {}
	for _, z in ipairs(s.zones) do
		local row = { id = z.id, kind = z.kind, hand = z.hand }
		if z.kind == "auto" then
			row.node, row.radius, row.center, row.town = z.node, z.radius, z.center, z.town
			row.group, row.angle = z.group, z.angle
			row.src = z.src -- a moved zone only (the window names its source)
			row.useSet = z.useSet -- the type was changed by hand in the zone's window
			row.uses = {}
			for i, p in ipairs(z.parcels or {}) do row.uses[i] = p.use or "-" end
		else
			local b = zones.bounds(z.poly)
			if b then row.w, row.h = b.w, b.h end
			row.poly, row.clear = z.poly, z.clear == true
		end
		out[#out + 1] = row
	end
	return out
end

zones.USES = USES
return zones
