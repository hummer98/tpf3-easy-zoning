-- The window's tool state, without game API:
-- what a click, a drag, a double-click or a right-click means in each mode,
-- the preview of the three auto zones, the checks made before anything
-- is sent, and the events to send. The layer script turns the mouse into
-- world points and sends the events; the e2e bridge drives the same
-- functions, so the GUI path of e2e is the path the player's clicks take.
--
-- Modes: "idle", "pick" (the centre under the mouse: a junction near it,
-- else the place itself), "size"
-- (the centre is set, the mouse sets the size), "draw" (a zone of one use
-- drawn by hand: c.use R/C/I/N, c.shape "rect" or "poly", the points so far
-- in c.draft), "edit" (the points of one zone,
-- chosen by a click on it).
-- Every handler returns consumed (true when the click is the tool's and
-- must not reach the map) and, when something is to be sent, an event
-- { name, param }.
local input = require "hummer_easy_zoning::/easy_zoning/input.lua"
local zones = require "hummer_easy_zoning::/easy_zoning/zones.lua"
local game = require "hummer_easy_zoning::/easy_zoning/game.lua"
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"
local make = require "hummer_easy_zoning::/easy_zoning/make.lua"
local assign = require "hummer_easy_zoning::/easy_zoning/assign.lua"
local world = require "hummer_easy_zoning::/easy_zoning/world.lua"

local controller = {}

-- the refusals the window explains; any other why shows EZ_WHY_OTHER.
-- The keys are strings.json's (every language is there).
controller.WHY = {
	not_junction = "EZ_WHY_NOT_JUNCTION",
	no_node = "EZ_WHY_NO_NODE",
	missing_node = "EZ_WHY_NO_NODE",
	bad_radius = "EZ_WHY_BAD_RADIUS",
	degenerate = "EZ_WHY_DEGENERATE",
	bad_point = "EZ_WHY_BAD_POINT",
	too_small = "EZ_WHY_TOO_SMALL",
	on_point = "EZ_WHY_ON_POINT",
	self_intersect = "EZ_WHY_SELF_INTERSECT",
	too_few = "EZ_WHY_TOO_FEW",
	bad_edge = "EZ_WHY_BAD_EDGE",
	no_zone = "EZ_WHY_NO_ZONE",
	overlap = "EZ_WHY_OVERLAP",
	stale = "EZ_WHY_STALE",
	town_has_zone = "EZ_WHY_TOWN_HAS_ZONE",
	no_commercial = "EZ_WHY_NO_COMMERCIAL",
	no_industrial = "EZ_WHY_NO_INDUSTRIAL",
	empty = "EZ_WHY_EMPTY",
	merge_failed = "EZ_WHY_MERGE_FAILED",
	too_many = "EZ_WHY_TOO_MANY",
	bad_use = "EZ_WHY_BAD_USE",
}
-- town_has_zone when the town's name cannot be read: the same text without
-- the name (the refusal texts)
controller.WHY_TOWN_ANON = "EZ_WHY_TOWN_HAS_ZONE_ANON"
controller.WHY_OTHER = "EZ_WHY_OTHER"

-- the refusals of a pick's build that another size may take away: a click
-- there still sets the centre. Any other holds at every size
local SIZABLE = { no_commercial = true, no_industrial = true, empty = true, degenerate = true, merge_failed = true }

-- the hint under the buttons in each mode
controller.HINT = {
	idle = "EZ_HINT_IDLE",
	pick = "EZ_HINT_PICK",
	size = "EZ_HINT_SIZE",
	rect = "EZ_HINT_RECT", -- draw, by the shape: the hint says how that shape is drawn
	poly = "EZ_HINT_POLY",
	edit = "EZ_HINT_EDIT",
}

-- The hit reach on screen. The layer script measures the points and the
-- edges on the screen; HANDLE_PX and, when the screen cannot be read,
-- EDGE_PX are turned into metres at the mouse (input.grabMetres).
-- EDGE_PX: Smart Zoning's 10 was too narrow to double-click on (the user,
-- 2026-12-27); 24 is the points' own reach.
controller.HANDLE_PX = 12
controller.EDGE_PX = 24
-- A double-click up to here from an edge missed it by a little: it adds
-- nothing, but the zone it was meant for stays selected (twice EDGE_PX)
controller.MISS_PX = 48
-- a preview build slower than this is logged
controller.SLOW_MS = 50
-- the read on each mouse move: just enough to find a junction, or the
-- street to turn with, in SNAP_M
controller.SMALL_R = input.SNAP_M + 15
-- the read when the centre needs one: the circumcircle of a
-- square of FIRST_SIZE, so every size up to it reuses the read. A larger
-- size reads again once, out to the largest square (BIG_R): the circle of
-- 2000 m is 6.25 times the area of the 800 m one, too much to read for
-- every junction the mouse passes when most zones are smaller
controller.FIRST_SIZE = 800
controller.FIRST_R = make.readR(controller.FIRST_SIZE)
controller.BIG_R = make.readR(input.RADIUS_MAX)
-- above SETTLE_R a size change waits: the preview is built again only once
-- the size has not moved for SETTLE_S seconds (2000 m took 180 ms a build,
-- too slow for every 50 m step of a drag). Up to it every step builds
controller.SETTLE_R = 800
controller.SETTLE_S = 0.2
-- the preview of a square that makes nothing (no_commercial, ...)
controller.GREY = { 0.6, 0.6, 0.6, 0.3 }
-- a right-click and the game's "back" for one press come within this many
-- steps of each other (Smart Zoning folds them the same way)
controller.CANCEL_STEPS = 1
-- the uses a zone is drawn with, the panel's four buttons
controller.USES = { R = true, C = true, I = true, N = true }
-- the reach of a polygon's first point on screen; the
-- layer turns it into metres and passes it as the click's reach. CLOSE_M
-- stands in when no reach comes (a probe op without one)
controller.CLOSE_PX = 14
controller.CLOSE_M = 3
-- a rectangle under this on both sides is a plain click, not a refusal
controller.CLICK_M = 1

-- The rectangle is straight on the screen (the user, 2026-12-22: by the
-- camera's angle, not the map's axes). getCameraData's .w is the camera's
-- angle in radians; which way it
-- turns and where 0 points are not known [【推測】], so the turn of
-- the rectangle from the map's x axis is SIGN * w + OFFSET, set here
-- only. A rectangle is the same turned by 90 degrees, so OFFSET matters
-- only off multiples of pi / 2, and a flip of 180 degrees on zooming
-- out (same heading) does not.
controller.RECT_ANGLE_SIGN = 1
controller.RECT_ANGLE_OFFSET = 0

-- the rectangle's turn for a camera angle; anything not a finite number
-- (no camera, a reader that failed) is 0, the axis-aligned rectangle
function controller.rectAngle(w)
	if not geom.finite(w) then return 0 end
	return controller.RECT_ANGLE_SIGN * w + controller.RECT_ANGLE_OFFSET
end

-- read: the game's readers, all optional (the unit tests pass fakes):
-- { readNet, readBuildings, nearestNode, clock (microseconds), log,
-- gameTime, cameraAngle (the camera's angle, radians) }. Each call is
-- guarded: a reader that raises gives no preview.
function controller.new(read)
	return {
		mode = "idle",
		size = input.RADIUS_DEFAULT, -- R, half the square's side
		snap = true,    -- on at first, like Smart Zoning
		clear = false,  -- "clear now" for the next N zone (off at first)
		townAt = nil,   -- function(p) -> the town entity at p (the layer script's getClosestTown), or nil
		whyTown = nil,  -- the town of the last town_has_zone refusal
		selected = nil, -- the zone id being edited
		use = nil,      -- draw: the use being drawn (R, C, I, N)
		shape = "rect", -- draw: "rect" or "poly"; kept over the modes, not in the save (12.1)
		draft = nil,    -- draw: { kind = rect, p1, p2, held, angle } or { kind = poly, pts }
		mouse = nil,    -- draw: the mouse on the terrain, nil off it (the draft's area)
		closeReach = nil, -- draw: the last close reach the mouse came with (closable)
		drag = nil,     -- { i, from = {x, y}, p = {x, y}, rev }
		why = nil,      -- the last refusal (local or the game's)
		zones = {},     -- the game script's zones (state.zones)
		sent = 0,
		read = type(read) == "table" and read or {},
		pickAt = nil,   -- the snapped junction and its big read: { node, center, town, taken, net, buildings, readR, edges },
		                -- or a place off the junctions: { free = true, center, angle, town, taken, buildings, readR, read }
		around = nil,   -- the buildings read off the junctions, kept while the mouse moves: { center, r, buildings }
		made = nil,     -- make.build's result for pickAt and size
		preview = nil,  -- what the probe reads
		rebuilt = 0,    -- previews built
		madeSize = nil, -- the size made was built for
		option = nil,   -- size: the way the player turned or swapped to (assign.OPTIONS), nil = the buildings choose
		held = nil,     -- size: the keys as last read: { rotate, swap }
		pending = nil,  -- size: the clock (microseconds) of a size change not built yet
		hover = nil,    -- { kind = point | edge | zone, id, i }
		cancelAt = nil, -- the step of the last cancel (the right/back fold)
		waitSeq = nil,  -- the seq of the event whose answer is awaited
		kept = nil,     -- { why, town }: the game's last refusal, kept over a close
		replaced = nil, -- { id, count, kept, unread }: the answer to "Replace now", until the next action
	}
end

local function event(c, name, param)
	c.sent = c.sent + 1
	c.replaced = nil
	return { name = name, param = param }
end

local function refuse(c, why)
	-- the window's own reason takes the place of a kept one from the game
	c.why, c.kept = why or "other", nil
	return true, nil
end

-- a reader of c.read under pcall; nil when it is missing or raises
local function call(c, name, ...)
	local f = c.read[name]
	if name == "nearestNode" and type(f) ~= "function" then f = world.nearestNode end
	if type(f) ~= "function" then return nil end
	local ok, a, b = pcall(f, ...)
	if not ok then return nil end
	return a, b
end


-- the message key for a refusal, nil without one
function controller.whyKey(why)
	if why == nil then return nil end
	return controller.WHY[why] or controller.WHY_OTHER
end

-- the zones from the game script's state (its zones list); anything else
-- leaves none, so a missing state shows an empty list rather than an error
function controller.setZones(c, list)
	c.zones = type(list) == "table" and list or {}
	if c.selected ~= nil and not controller.zone(c, c.selected) then
		-- the zone went away (removed by the probe or another window)
		c.selected, c.drag, c.replaced = nil, nil, nil
		if c.mode == "edit" then c.mode = "idle" end
	end
end

function controller.zone(c, id)
	for _, z in ipairs(c.zones) do
		if z.id == id then return z end
	end
	return nil
end

-- the zone's rev the point numbers are taken from: sent with each point
-- edit, so the game refuses one made on an older shape ("stale")
local function revOf(c)
	local z = controller.zone(c, c.selected)
	return z and tonumber(z.rev) or 0
end

-- whether the snap toggle can be changed now: not while auto-placing (pick
-- and size), which always takes a junction near the mouse. As with clear below,
-- the toggle stays enabled there for its tooltip, so the guard is here
function controller.snapAllowed(c)
	return c.mode ~= "pick" and c.mode ~= "size"
end

-- Refused (left as it is) while snapAllowed is false
function controller.setSnap(c, on)
	if not controller.snapAllowed(c) then return c.snap end
	if on == nil then on = not c.snap end
	c.snap = on == true
	return c.snap
end

-- whether the clear toggle can be changed now: not while R, C or I is
-- drawn, as those zones clear nothing. The toggle
-- stays enabled there for its tooltip, so the guard is here, not in the
-- button (the bridge's ui.clear checks it too, only to answer why)
function controller.clearAllowed(c)
	return not (c.mode == "draw" and c.use ~= "N")
end

-- the "clear now" toggle beside "Add N": taken by the next N zone only
-- (a zone keeps what it was made with; to change it, remove and add again).
-- Refused (left as it is) while clearAllowed is false
function controller.setClear(c, on)
	if not controller.clearAllowed(c) then return c.clear end
	if on == nil then on = not c.clear end
	c.clear = on == true
	return c.clear
end

-- The town entity at p, or nil. The window reads it (the game script does
-- not read towns); anything but an entity id (-1
-- for none, an error, no reader) leaves the zone townless.
local function townOf(c, q)
	if type(c.townAt) ~= "function" then return nil end
	local ok, t = pcall(c.townAt, q)
	t = ok and tonumber(t) or nil
	if t == nil or t < 0 or t ~= math.floor(t) or t == math.huge then return nil end
	return t
end

local function clearPick(c)
	c.pickAt, c.made, c.preview, c.size = nil, nil, nil, input.RADIUS_DEFAULT
	c.madeSize, c.pending, c.around = nil, nil, nil
	-- every way out of size comes here, so a chosen way is one centre's only
	c.option, c.held = nil, nil
end

-- a mode button: "pick" (the auto zones), a use R/C/I/N (draw that
-- use) or "idle"; pressing the active one again goes back to idle. Another
-- use while drawing keeps the draft in the new color
function controller.setMode(c, mode)
	if controller.USES[mode] then
		if c.mode == "draw" then
			if c.use == mode then mode = "idle"
			else
				c.use, c.why, c.kept = mode, nil, nil
				return c.mode
			end
		end
	elseif mode == "pick" then
		if c.mode == "pick" or c.mode == "size" then mode = "idle" end
	else
		mode = "idle"
	end
	c.use = controller.USES[mode] and mode or nil
	if c.use then mode = "draw" end
	c.mode, c.drag, c.selected, c.why, c.hover = mode, nil, nil, nil, nil
	c.draft, c.mouse = nil, nil
	-- a mode button moves past the game's refusal: it is not brought back
	-- by a later close and reopen (close keeps it over its own cancel)
	c.kept, c.replaced = nil, nil
	clearPick(c)
	return c.mode
end

function controller.cancel(c)
	return controller.setMode(c, "idle")
end

-- the shape of what is drawn: "rect" or "poly", anything else changes
-- nothing; a change drops the draft, whose points mean another shape
function controller.setShape(c, shape)
	if (shape == "rect" or shape == "poly") and shape ~= c.shape then
		c.shape, c.draft, c.why = shape, nil, nil
	end
	return c.shape
end

-- a rectangle's press is held: the layer keeps the mouse's moves coming
-- to the draft (and off the camera) until the release
function controller.holding(c)
	return type(c) == "table" and type(c.draft) == "table" and c.draft.held == true
end

-- selects a zone for editing (a click on it, or the probe's ui.select)
function controller.select(c, id)
	c.drag, c.why, c.hover, c.kept, c.replaced = nil, nil, nil, nil, nil
	c.use, c.draft, c.mouse = nil, nil, nil
	clearPick(c)
	if not controller.zone(c, id) then
		c.mode, c.selected, c.why = "idle", nil, "no_zone"
		return c.mode
	end
	c.mode, c.selected = "edit", id
	return c.mode
end

function controller.deselect(c)
	return controller.setMode(c, "idle")
end

-- the zone window's "Remove" (and the probe's ui.remove)
function controller.remove(c, id)
	if not controller.zone(c, id) then
		c.why = "no_zone"
		return nil
	end
	if c.selected == id then controller.setMode(c, "idle") end
	c.why = nil
	return event(c, game.EVENTS.remove, { id = id })
end

-- the parcels of zone id, empty when it is gone
function controller.polys(c, id)
	return zones.polysOf(controller.zone(c, id))
end

-- the points of the zone being edited (input.points' places)
function controller.points(c)
	if c.mode ~= "edit" then return {} end
	return input.points(zones.polysOf(controller.zone(c, c.selected)))
end

-- The zone drawn on top at p: the newest (largest id) whose polygon holds
-- it, as Smart Zoning's topZoneAt. For the click and the colours only: which
-- buildings may stay where zones overlap does not go by it (judge.locate).
function controller.zoneAt(c, p)
	local q = game.pointOf(p)
	if not q then return nil end
	local best
	for _, z in ipairs(c.zones) do
		local id = tonumber(z.id)
		if id and (best == nil or id > tonumber(best.id)) then
			for _, poly in ipairs(zones.polysOf(z)) do
				if geom.validPoly(poly) and geom.pointInPolygon(q[1], q[2], poly) then
					best = z
					break
				end
			end
		end
	end
	return best
end

------------------------------------------------------------------------
-- the preview of the auto zones (pick and size)
------------------------------------------------------------------------

local function usesOf(made)
	local uses = {}
	if made.ok and made.plan and made.plan.pick then
		local pk = made.plan.pick
		uses[pk.res[1]], uses[pk.res[2]], uses[pk.com], uses[pk.ind] = "R", "R", "C", "I"
	end
	return uses
end

-- makes the three zones around the centre at the current size from
-- the big read, timed with the clock (microseconds) when there is one
local function rebuild(c, t0)
	c.pending = nil
	local at = c.pickAt
	if not at or at.taken then return end
	local ok, made
	if at.free then
		ok, made = pcall(make.buildAt, at.center, at.angle, c.size, at.buildings, c.option)
	else
		ok, made = pcall(make.build, at.net, at.node, c.size, at.buildings, nil, c.option)
	end
	-- the angle of a free place is known before the build: the grey square
	-- turns with it
	if not ok or type(made) ~= "table" then made = { ok = false, why = "other", node = at.node, angle = at.angle } end
	c.made, c.madeSize = made, c.size
	c.rebuilt = c.rebuilt + 1
	local ms
	if t0 then
		local t1 = call(c, "clock")
		if type(t1) == "number" then ms = (t1 - t0) / 1000 end
	end
	local polys, uses = {}, usesOf(made)
	local pick = made.plan and made.plan.pick or nil
	for k, part in ipairs(made.parts or {}) do polys[k] = #(part.poly or {}) end
	c.preview = { node = at.node, free = at.free, center = at.center, read = at.read,
		d = c.preview and c.preview.d or nil, radius = c.size,
		angle = made.angle, n = #(made.parcels or {}), uses = uses, polys = polys, ms = ms,
		readR = at.readR, edges = at.edges, buildings = #(at.buildings or {}),
		option = pick and pick.option, chosen = c.option ~= nil,
		rebuilt = c.rebuilt, why = (not made.ok) and (made.why or "other") or nil }
	c.why = c.preview.why
	if ms and ms > controller.SLOW_MS then call(c, "log", string.format("preview slow %.1f", ms)) end
end

-- the buildings a free place needs at the current size, into at: those
-- read before while their circle still holds the square's. The centre
-- follows the mouse, so a read on every move would be too much. Else read
-- again here, the first size's circle when it is enough. at.read tells
-- the probe which it was
local function coverFree(c, at)
	local need, had = make.readR(c.size), c.around
	at.read = not had or geom.dist(at.center, had.center) + need > had.r + 1e-6
	if at.read then
		local r = need <= controller.FIRST_R + 1e-6 and controller.FIRST_R or controller.BIG_R
		local buildings = call(c, "readBuildings", at.center[1], at.center[2], r, (call(c, "gameTime")))
		had = { center = at.center, r = r, buildings = buildings or {} }
		-- a read that failed is not kept: the next move asks again
		c.around = buildings and had or nil
	end
	at.buildings, at.readR = had.buildings, had.r
end

-- the streets and buildings in r around the junction of at, into at;
-- the counts go to the preview (the probe reads how big the read was)
local function readAround(c, at, r)
	local net, edges = call(c, "readNet", at.center[1], at.center[2], r)
	local now = call(c, "gameTime")
	local buildings = call(c, "readBuildings", at.center[1], at.center[2], r, now)
	at.net, at.buildings, at.readR = net or {}, buildings or {}, r
	at.edges = tonumber(edges)
end

-- pick: the junction (three streets or more) within SNAP_M of q from a
-- small read; when it is not the one before, the big read and the build.
-- Without one q itself is the centre, not pulled onto a street, and the
-- cross turns with the nearest street. Only without a net (no reader) is
-- there no centre; an empty net is a place without streets
local function pickMove(c, q)
	local net = call(c, "readNet", q[1], q[2], controller.SMALL_R)
	local node, d = call(c, "nearestNode", net, q[1], q[2], input.SNAP_M)
	if type(net) ~= "table" then
		c.pickAt, c.made = nil, nil
		c.preview = { why = (c.read.readNet and "no_node") or "no_reader", rebuilt = c.rebuilt }
		c.why, c.whyTown = "no_node", nil
		return
	end
	local was = c.pickAt
	local at
	if node ~= nil and net[node] and #(net[node].edges or {}) >= 3 then
		if was and was.node == node then
			if c.preview then c.preview.d = d end
			return
		end
		at = { node = node, center = { net[node].pos[1], net[node].pos[2] } }
	else
		if was and was.free and was.center[1] == q[1] and was.center[2] == q[2] then return end
		at, d = { free = true, center = { q[1], q[2] }, angle = input.crossAngle(q, net) }, 0
	end
	local center = at.center
	local town = townOf(c, center)
	-- the town check comes before the big read: a taken town shows its
	-- refusal at once and is never sized
	if town ~= nil and zones.townTaken({ zones = c.zones }, town) then
		at.town, at.taken = town, true
		c.pickAt, c.made = at, nil
		c.preview = { node = at.node, free = at.free, center = center, angle = at.angle, d = d,
			why = "town_has_zone", rebuilt = c.rebuilt }
		c.why, c.whyTown = "town_has_zone", town
		return
	end
	local t0 = call(c, "clock")
	if type(t0) ~= "number" then t0 = nil end
	at.town = town
	c.pickAt = at
	if at.free then coverFree(c, at) else readAround(c, at, controller.FIRST_R) end
	c.preview = { d = d }
	c.whyTown = nil
	rebuild(c, t0)
end

-- the square of the size needs more than was read: read out to BIG_R
-- (off the junctions as coverFree says)
local function cover(c)
	local at = c.pickAt
	if at and at.free then
		if not at.taken then coverFree(c, at) end
	elseif at and not at.taken and make.readR(c.size) > (at.readR or 0) + 1e-6 then
		readAround(c, at, controller.BIG_R)
	end
end

-- builds the current size now: the read it needs, then the zones
local function flush(c)
	local t0 = call(c, "clock")
	cover(c)
	rebuild(c, type(t0) == "number" and t0 or nil)
end

-- size: R from the distance to the centre; built again only when R moved.
-- Above SETTLE_R the build waits for controller.settle (the old preview
-- stays on the map meanwhile); now builds at once (the confirming click),
-- as does a missing clock, so nothing waits on a time never read
local function sizeMove(c, q, now)
	local at = c.pickAt
	if not at then return end
	local d = geom.dist(at.center, q)
	local R = input.radius(d)
	if c.preview then c.preview.d = d end
	if R ~= c.size or not c.made then
		c.size = R
		if not now and c.made and R == c.madeSize then
			-- back to the size on the map: nothing to build
			c.pending = nil
			if c.preview then c.preview.pending = nil end
			return
		end
		if not now and c.made and R > controller.SETTLE_R then
			local t = call(c, "clock")
			if type(t) == "number" then
				c.pending = t
				if c.preview then c.preview.pending = true end
				return
			end
		end
		flush(c)
	elseif now and c.pending then
		flush(c)
	end
end

-- Called on the layer's steps while a size waits: builds it once the size
-- has stood still for SETTLE_S. True when it built (the layer redraws).
-- Out of size, or on a taken junction, the wait is dropped
function controller.settle(c)
	if not c.pending then return false end
	local at = c.pickAt
	if c.mode ~= "size" or not at or at.taken then
		c.pending = nil
		if c.preview then c.preview.pending = nil end
		return false
	end
	local t = call(c, "clock")
	if type(t) == "number" and t - c.pending < controller.SETTLE_S * 1e6 then return false end
	flush(c)
	return true
end

-- Whether the preview has a way to turn: size only, with zones made, or
-- with the one refusal another way may cure (the homes that do not merge).
-- A missing use is missing whichever way they lie.
local function turnable(c)
	local at, m = c.pickAt, c.made
	return c.mode == "size" and at ~= nil and not at.taken and type(m) == "table"
		and (m.ok or m.why == "merge_failed") and m.plan ~= nil and m.plan.pick ~= nil
end

-- the note of the keys beside the mouse: shown exactly where they work
function controller.tip(c)
	return type(c) == "table" and turnable(c)
end

local TURNS = { rotate = assign.rotate, swap = assign.swap }

-- Turns the preview by a quarter ("rotate") or exchanges commercial and
-- industrial ("swap"), starting from the way on the map; the choice then
-- holds over other sizes. Ways that do not merge are passed over (four
-- turns come back, so three are tried after the first); none that works
-- leaves everything as it was. The streets and buildings read stay.
-- True when the preview was built (the layer redraws).
function controller.turn(c, how)
	local step = TURNS[how]
	if not step or type(c) ~= "table" or c.mode ~= "size" or not c.pickAt or c.pickAt.taken then return false end
	-- a waiting size first: the way turned must be the one of this size
	local built = c.pending ~= nil
	if built then flush(c) end
	if not turnable(c) then return built end
	local before = { made = c.made, preview = c.preview, why = c.why, option = c.option }
	local from = c.made.plan.pick.option
	local o = step(from)
	while o do
		c.option = o
		rebuild(c)
		if c.made.ok then return true end
		o = step(o)
		if o == from then break end
	end
	c.made, c.preview, c.why, c.option = before.made, before.preview, before.why, before.option
	return built
end

-- The two keys as they are now (true = down; anything else, such as a key
-- that could not be read, is up), read on the layer's steps in size. Only a
-- change from up to down turns, so a held key turns once; the first reading
-- after the centre is set is only noted, so a key held on the way in does
-- not count before it is let go. True when the preview was built.
function controller.keys(c, rotate, swap)
	if type(c) ~= "table" or c.mode ~= "size" then return false end
	local was = c.held
	local now = { rotate = rotate == true, swap = swap == true }
	c.held = now
	if not was then return false end
	local built = false
	for _, how in ipairs({ "rotate", "swap" }) do
		if now[how] and not was[how] and controller.turn(c, how) then built = true end
	end
	return built
end

-- the preview's shapes: { { key, poly, color } } for the layer script.
-- An ok build shows the three zones in their colours; one that makes
-- nothing shows the grey square, so the player sees the size refused.
function controller.shapes(c)
	local out = {}
	if (c.mode ~= "pick" and c.mode ~= "size") or not c.pickAt or not c.made then return out end
	local m = c.made
	if m.ok then
		for k, part in ipairs(m.parts or {}) do
			local col = game.color(part.use)
			if col and geom.validPoly(part.poly) then out[#out + 1] = { key = "z" .. k, poly = part.poly, color = col } end
		end
		return out
	end
	local cx, cy = c.pickAt.center[1], c.pickAt.center[2]
	-- the size m was built for: a size still waiting is not known refused
	local R, a = c.madeSize or c.size, tonumber(m.angle) or 0
	local ca, sa = math.cos(a), math.sin(a)
	local sq = {}
	for _, s in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }) do
		local x, y = s[1] * R, s[2] * R
		sq[#sq + 1] = { cx + x * ca - y * sa, cy + x * sa + y * ca }
	end
	out[1] = { key = "grey", poly = sq, color = controller.GREY }
	return out
end

-- The probe's preview {x, y, r?}: the preview the mouse at p would show,
-- built on a controller of its own so the window's state is left alone.
function controller.previewAt(c, p, r)
	local q = game.pointOf(p)
	if not q then return { why = "bad_point" } end
	local t = controller.new(c.read)
	t.zones, t.townAt, t.mode = c.zones, c.townAt, "pick"
	pickMove(t, q)
	if r ~= nil and t.pickAt and not t.pickAt.taken then
		t.size = input.radius(r)
		local t0, read = call(t, "clock"), t.pickAt.read
		cover(t)
		-- a read of the pick above counts: the probe asked once
		t.pickAt.read = read or t.pickAt.read
		rebuild(t, type(t0) == "number" and t0 or nil)
	end
	local out = t.preview or {}
	out.made = t.made
	out.center = t.pickAt and t.pickAt.center or nil
	return out
end

------------------------------------------------------------------------
-- the mouse (p in world metres; reach and edgeReach in metres from
-- input.grabMetres of HANDLE_PX and EDGE_PX)
------------------------------------------------------------------------

-- Whether a left press in the pick, size and N modes is left to the game.
-- true: a drag from it can still move the camera, and the layer script
-- takes the release as a click when the mouse stayed in place. That the
-- Released still comes to the MOD after the press was left to the game is
-- not measured [guess, 【推測】]. What is known is Smart Zoning's design:
-- only a press on a point is claimed.
controller.PASS_PRESS = true

-- ---- draw ----

local function dist(a, b)
	return math.sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2)
end

-- two clicks of a double land on the same pixel: the second is no point
local SAME_M = 0.01

local function closeReachOf(c, reach)
	return (geom.finite(reach) and reach > 0 and reach) or c.closeReach or controller.CLOSE_M
end

-- whether a click (or the mouse) at q would close the polygon
local function closesAt(c, q, reach)
	local d = c.draft
	return type(d) == "table" and d.kind == "poly" and type(d.pts) == "table" and #d.pts >= 3
		and type(q) == "table" and type(d.pts[1]) == "table"
		and dist(q, d.pts[1]) <= closeReachOf(c, reach)
end

local function drawnEvent(c, poly, shape)
	return event(c, game.EVENTS.addDrawn, {
		use = c.use, poly = poly, shape = shape,
		-- clear is N's alone: the other uses are drawn over what stands (12.3.1)
		clear = c.use == "N" and c.clear == true,
	})
end

-- close the polygon: the game gets it when input.drawnPoly takes it; a
-- refusal keeps the draft, so the player can take points back
local function closePoly(c, pts)
	local poly, why = input.drawnPoly(pts)
	if not poly then return refuse(c, why) end
	c.draft, c.why = nil, nil
	return true, drawnEvent(c, poly, "poly")
end

local function polyClick(c, q, reach)
	if closesAt(c, q, reach) then return closePoly(c, c.draft.pts) end
	local pts = c.draft and c.draft.pts or {}
	if c.snap then
		q = input.snap(q, call(c, "readNet", q[1], q[2], controller.SMALL_R), input.SNAP_M) or q
	end
	-- the double's second click, the first point again outside the close
	-- reach, or a snap onto any corner already drawn (the same point twice
	-- is a zero-length edge the game refuses): no point (the
	-- probe side refuses the same point as self_intersect, 12.3.3). A snap
	-- onto the first corner does not close either: only a click within
	-- CLOSE_PX or a double does
	-- added: whether this click made the last point, so a double after it
	-- drops only a point its own second click made (controller.double)
	if #pts > 0 then
		local again = false
		for i = 1, #pts do
			if dist(q, pts[i]) < SAME_M then again = true; break end
		end
		if again then
			c.draft.added = false
			return true, nil
		end
	end
	if #pts >= input.DRAWN_MAX then
		c.draft.added = false
		return refuse(c, "too_many")
	end
	pts[#pts + 1] = { q[1], q[2] }
	c.draft = { kind = "poly", pts = pts, added = true }
	c.why = nil
	return true, nil
end

local function rectRelease(c, q)
	local d = c.draft
	if not (d and d.kind == "rect") then return true, nil end
	q = q or d.p2
	c.draft = nil
	local angle = d.angle or 0
	local du, dv = input.rectSides(d.p1, q, angle)
	if du and math.abs(du) < controller.CLICK_M and math.abs(dv) < controller.CLICK_M then
		-- a press and release in place: a click, not a thin rectangle
		c.why = nil
		return true, nil
	end
	local rect, why = input.rectAt(d.p1, q, angle)
	if not rect then return refuse(c, why) end
	c.why = nil
	return true, drawnEvent(c, rect.poly, "rect")
end

-- one point back (right-click, Esc): a polygon of one point or a held
-- rectangle goes; without a draft the mode goes back to idle (12.3.4)
local function drawBack(c)
	local d = c.draft
	if not d then
		controller.setMode(c, "idle")
		return
	end
	if d.kind == "poly" and #d.pts > 1 then
		d.pts[#d.pts] = nil
		d.added = false
	else
		c.draft = nil
	end
	c.why = nil
end

-- the number of the point the mouse is on: hit as measured on the screen
-- (false: none), or without it the one within reach metres of q
local function pointAt(pts, q, reach, hit)
	if hit ~= nil then return hit and pts[hit] and hit or nil end
	return q and reach and input.pick(pts, q, reach) or nil
end

-- the edge of polys within reach metres of q, as the layer's screen
-- measuring gives it, or nil
local function edgeAt(polys, q, reach)
	local a, b, _, x, y = input.pickEdge(polys, q, reach)
	return a and { a = a, b = b, p = { x, y } } or nil
end

-- A left press. In edit mode a press on a point starts a drag (claimed);
-- every other press goes to the map unless PASS_PRESS is false. In draw
-- a press on the terrain starts a rectangle (claimed: the drag is the
-- rectangle's); a polygon's press is not taken (the camera can still drag).
-- camera: the camera's angle (the probe's); left out, the reader's. Read
-- once at the press: the rectangle does not turn while it is dragged.
-- hit: the point under the mouse as the layer measured it on the screen,
-- false when there is none; left out (the probe, or a camera that cannot be
-- read), the point within reach metres of p. The same in move, click and
-- right, so the point that lights is the one a press takes.
-- edge, in move, click and double: the edge under the mouse the same way:
-- { a, b, p = the nearest place on it, ... } | false | left out (metres).
function controller.press(c, p, reach, camera, hit)
	if c.mode == "draw" and c.shape == "rect" then
		local q = game.pointOf(p)
		if q then
			if camera == nil then camera = call(c, "cameraAngle") end
			c.draft = { kind = "rect", p1 = q, p2 = { q[1], q[2] }, held = true,
				angle = controller.rectAngle(camera) }
			c.mouse, c.why = q, nil
			return true
		end
		-- off the terrain: a rectangle still held from a lost release goes
		c.draft = nil
	end
	if c.mode == "edit" then
		local z = controller.zone(c, c.selected)
		if not z then return false end
		local pts = input.points(zones.polysOf(z))
		local i = pointAt(pts, game.pointOf(p), reach, hit)
		if not i then return false end
		-- the point stays where it is till the mouse moves: a press beside
		-- it must not pull it there
		c.drag = { i = i, from = { pts[i][1], pts[i][2] }, p = { pts[i][1], pts[i][2] }, rev = revOf(c) }
		return true
	end
	return c.mode ~= "idle" and controller.PASS_PRESS == false
end

-- The mouse moved. A drag follows it (consumed); pick and size update the
-- preview, edit and idle the hover; none of those is consumed.
function controller.move(c, p, reach, edgeReach, hit, edge)
	local q = game.pointOf(p)
	if c.mode == "draw" then
		-- the draft's area follows the mouse; off the terrain it has none
		c.mouse = q
		if geom.finite(reach) and reach > 0 then c.closeReach = reach end
		if controller.holding(c) then
			if q then c.draft.p2 = q end
			return true
		end
		return false
	end
	if not q then
		-- off the terrain a point can still be near on the screen
		if c.mode == "edit" and not c.drag and hit ~= nil then
			c.hover = hit and { kind = "point", id = c.selected, i = hit } or nil
		end
		return false
	end
	if c.drag then
		c.drag.p = q
		return true
	end
	if c.mode == "pick" then
		pickMove(c, q)
	elseif c.mode == "size" then
		sizeMove(c, q)
	elseif c.mode == "edit" then
		local polys = zones.polysOf(controller.zone(c, c.selected))
		local i = pointAt(input.points(polys), q, reach, hit)
		if i then
			c.hover = { kind = "point", id = c.selected, i = i }
		else
			local e = edge
			if e == nil and edgeReach then e = edgeAt(polys, q, edgeReach) end
			local z = not e and controller.zoneAt(c, q)
			c.hover = (e and { kind = "edge", id = c.selected, i = e.a, j = e.b, p = e.p, px = e.px,
				d = e.d, by = e.by, scale = e.scale })
				or (z and { kind = "zone", id = z.id }) or nil
		end
	elseif c.mode == "idle" then
		local z = controller.zoneAt(c, q)
		c.hover = z and { kind = "zone", id = z.id } or nil
	end
	return false
end

-- The polygons shown while dragging, or nil and why when the drop would
-- be refused (the overlay shows the old shape then). With Snap on the
-- game may pull the point elsewhere, so this is only a preview.
function controller.draft(c)
	local d = c.drag
	if not d then return nil end
	local polys = zones.polysOf(controller.zone(c, c.selected))
	-- a point added by a double-click is in the zone only once the game's
	-- answer is read (the zone's rev reaches the drag's): till then d.i
	-- numbers a point the shape does not have yet, so the draft is the add
	-- itself at the mouse (the drag's shape is drawn as the zone now)
	if d.fresh and d.a and revOf(c) < (tonumber(d.rev) or 0) then
		-- the game refused the add (its answer read, a reason shown): the
		-- point will not come, so the zone's own shape shows, as before
		if c.waitSeq == nil and c.why ~= nil then return nil end
		return input.insertPoint(polys, d.a, d.b, d.p)
	end
	return input.movePoints(polys, d.i, d.p)
end

-- The point whose own mark is not drawn while its zone shows the drag's
-- shape: the grabbed mark stands for it, and one left where the point was
-- looked like a point still there. nil without a drag, and while an added
-- point is not in the zone yet: d.i is another point's number till then.
function controller.heldPoint(c)
	local d = c.drag
	if not d or (d.fresh and revOf(c) < (tonumber(d.rev) or 0)) then return nil end
	return d.i
end

-- A left click (press and release in one place, or the release of a
-- drag). reach and edgeReach (metres, optional) are the handle and edge
-- reaches at the mouse; in draw reach is the reach of the polygon's first
-- point (CLOSE_PX in metres). The release of a double that closed a
-- polygon does not come here (layer: the press is spent). Returns
-- consumed, event.
function controller.click(c, p, reach, edgeReach, hit, edge)
	local q = game.pointOf(p)
	if c.mode == "draw" then
		if c.shape == "rect" then return rectRelease(c, q) end
		-- off the terrain a polygon's click adds nothing (and is no refusal)
		if not q then return true, nil end
		return polyClick(c, q, reach)
	end
	if c.mode == "edit" then
		local d = c.drag
		if d then
			c.drag = nil
			if q then d.p = q end
			-- d.out (the layer's): the mouse did drag it, and back again
			if not d.out and d.p[1] == d.from[1] and d.p[2] == d.from[2] then return true end
			-- with Snap off the game would refuse the same way: say it now
			if not c.snap and not d.fresh then
				local out, why = input.movePoints(zones.polysOf(controller.zone(c, c.selected)), d.i, d.p)
				if not out then return refuse(c, why) end
			end
			c.why = nil
			return true, event(c, game.EVENTS.move, { id = c.selected, i = d.i, p = d.p, snap = c.snap,
				rev = d.rev or revOf(c) })
		end
		-- a click on the selected zone's point or edge keeps it selected:
		-- it is the first half of a double-click that adds a point, and the
		-- edge's reach lies half outside the polygon (or over a newer zone),
		-- where the click below would leave the zone before the
		-- DoubleClicked comes (Smart Zoning keeps it the same way, 1707)
		local polys = q and zones.polysOf(controller.zone(c, c.selected)) or {}
		if hit or (q and (pointAt(input.points(polys), q, reach, hit)
			or edge or (edge == nil and edgeReach and edgeAt(polys, q, edgeReach)))) then
			return true
		end
		-- a click selects the zone under it again, or leaves edit off any
		-- zone; either way the click is the tool's
		local z = q and controller.zoneAt(c, q)
		if z then
			if z.id ~= c.selected then controller.select(c, z.id) end
		else
			controller.deselect(c)
		end
		return true
	end
	if c.mode == "idle" then
		-- a click on a zone selects it; off every zone it is the map's
		local z = q and controller.zoneAt(c, q)
		if not z then return false end
		controller.select(c, z.id)
		return true
	end
	if not q then return refuse(c, "bad_point") end
	if c.mode == "pick" then
		pickMove(c, q)
		local at, m = c.pickAt, c.made
		-- only a town without auto zones takes a centre; in another the
		-- picking goes on, its reason shown, so the player clicks again
		if not at or at.taken or not m then return true end
		if not m.ok and not SIZABLE[m.why] then return true end
		c.mode = "size"
		return true
	end
	if c.mode == "size" then
		-- a waiting size is built first: m.ok must be the size sent
		sizeMove(c, q, true)
		local at, m = c.pickAt, c.made
		if not at or not m or not m.ok then
			-- nothing is sent: another size may make the zones
			return true
		end
		local param = { node = at.node, radius = c.size, town = at.town }
		if at.free then param.free, param.angle = { at.center[1], at.center[2] }, at.angle end
		-- only a chosen way: left out, the game script lets the buildings choose
		param.option = c.option
		local ev = event(c, game.EVENTS.add, param)
		controller.setMode(c, "idle")
		return true, ev
	end
	return false
end

-- A left double-click in edit mode: a point on the nearest edge, at the
-- place of the edge nearest to the mouse, where the layer shows its mark.
-- Snap does not move it there: a street up to 35 m off would take it off
-- both the edge and the mark. The new point stays grabbed so a held button
-- drags it (Smart Zoning's DoubleClicked), and that drag does snap. The
-- drag's rev is the one the add makes. On a point it adds nothing and
-- leaves the point's own drag. reach is the edge's and grab the point's in
-- metres (grab left out: reach). In draw it
-- closes the polygon: a last point within reach of the one before is the
-- double's own and goes (input.closeDraft), but only when the double's
-- second click made it. early: the double came before its second click's
-- release (layer: the press still open), so the last point is the first
-- click's, a real corner. Fewer than three send nothing.
function controller.double(c, p, reach, early, hit, edge, grab)
	if c.mode == "draw" then
		local d = c.draft
		if not (d and d.kind == "poly") then return true, nil end
		if d.added and not early then
			-- the drop is kept on a refusal too: the double's point is no corner
			d.pts = input.closeDraft(d.pts, closeReachOf(c, reach))
			d.added = false
		end
		if #d.pts < 3 then return true, nil end
		return closePoly(c, d.pts)
	end
	if c.mode ~= "edit" then return false end
	local q = game.pointOf(p)
	local polys = zones.polysOf(controller.zone(c, c.selected))
	if hit or (q and pointAt(input.points(polys), q, grab or reach, hit)) then return true end
	if not q then return false end
	local e = edge
	if e == nil then e = edgeAt(polys, q, reach) end
	if not e then return false end
	c.drag = nil
	local a, b, at = e.a, e.b, { e.p[1], e.p[2] }
	-- the game would refuse the same way: say it now
	local out, why = input.insertPoint(polys, a, b, at)
	if not out then return refuse(c, why) end
	-- the grabbed point's number is its place among the new polygons'
	-- shared points, as zones.edit numbers them; it depends on the edge
	-- alone (with two parcels or more the edge's ends say nothing about it)
	local i = input.insertedPlace(polys, a, b)
	if not i then return false end
	c.why = nil
	local rev = revOf(c)
	c.drag = { i = i, from = { at[1], at[2] }, p = at, rev = rev + 1, fresh = true, a = a, b = b }
	return true, event(c, game.EVENTS.addPoint, { id = c.selected, i = a, j = b, p = at, snap = false,
		rev = rev })
end

-- whether a cancel at step now is the same press as the one before (a
-- right-click and the game's "back" come for one press)
local function folded(c, now)
	if now == nil or c.cancelAt == nil then return false end
	return math.abs(now - c.cancelAt) <= controller.CANCEL_STEPS
end

-- The game's "back" (Esc, or the back the right button also sends) at
-- step now. Returns true when taken; false in idle: the window closes.
function controller.back(c, now)
	if folded(c, now) then return true end
	if c.mode == "idle" then return false end
	c.cancelAt = now
	if c.mode == "draw" then
		drawBack(c)
		return true
	end
	controller.setMode(c, "idle")
	return true
end

-- A right click at step now: in edit mode it deletes the point under it,
-- or leaves edit off a point; draw takes one point back (the back of the
-- same press, before or after it, takes none: H6b); pick and size go to
-- idle.
-- far: a point is lit but the mouse is not on its mark. A delete
-- wants the mark itself, and leaving the zone from beside a lit point would
-- surprise as much: nothing happens.
function controller.right(c, p, reach, now, hit, far)
	if c.mode == "draw" then
		if folded(c, now) then return true end
		c.cancelAt = now
		drawBack(c)
		return true
	end
	if c.mode == "pick" or c.mode == "size" then
		controller.setMode(c, "idle")
		c.cancelAt = now
		return true
	end
	if c.mode ~= "edit" then return false end
	local q = game.pointOf(p)
	local polys = zones.polysOf(controller.zone(c, c.selected))
	local i = pointAt(input.points(polys), q, reach, hit)
	-- the back of the same press must not undo what this did
	c.cancelAt = now
	if far then return true end
	if not i then
		controller.deselect(c)
		return true
	end
	c.drag = nil
	local out, why = input.deletePoint(polys, i)
	if not out then return refuse(c, why) end
	c.why = nil
	return true, event(c, game.EVENTS.delPoint, { id = c.selected, i = i, rev = revOf(c) })
end

-- the game's answer to an event (state.last): a refusal is shown
function controller.answer(c, last)
	if type(last) ~= "table" then return end
	if last.ok == false then c.why = last.why or "other" else c.why = nil end
	c.whyTown = c.why == "town_has_zone" and tonumber(last.town) or nil
end

-- An event was sent with seq: its answer is awaited, and the refusal kept
-- from the one before goes (the next confirm
-- drops it, so an old reason is never shown for a new try).
function controller.wait(c, seq)
	c.waitSeq, c.kept = seq, nil
end

-- The game script's state.last, read open or closed. Taken only when it
-- answers the event awaited (another seq, or none, is someone else's
-- answer or an older one); a refusal is kept as well, so a close does not
-- lose it. True when taken.
function controller.receive(c, last)
	if c.waitSeq == nil or type(last) ~= "table" or last.seq ~= c.waitSeq then return false end
	c.waitSeq = nil
	controller.answer(c, last)
	c.kept = c.why and { why = c.why, town = c.whyTown } or nil
	-- only for the zone still shown: the selection may have gone on
	if last.ok == true and last.op == "replace" and last.id ~= nil and last.id == c.selected then
		c.replaced = { id = last.id, count = tonumber(last.count) or 0,
			kept = tonumber(last.kept) or 0, unread = tonumber(last.unread) or 0 }
	end
	return true
end

-- The window closes: as a cancel, but the game's refusal still shown stays
-- kept for the next opening. The game sends no notice, so the window is the only place the reason can show. A
-- refusal the player already moved past (the text gone) is not brought
-- back. The awaited seq stays: an answer arriving while closed is taken
-- then. GUI only: nothing of it goes into the game's state or the save.
function controller.close(c)
	local k = c.kept
	if k and (c.why ~= k.why or c.whyTown ~= k.town) then k = nil end
	controller.cancel(c)
	c.kept = k
	return c.mode
end

-- The window opens again: the kept refusal is shown where it was.
function controller.reopen(c)
	if c.kept then c.why, c.whyTown = c.kept.why, c.kept.town end
end

-- A new game or a load: the controller is the GUI script's and may live
-- on, but a refusal, or an awaited seq, from the game before means
-- nothing in this one.
function controller.forget(c)
	c.waitSeq, c.kept, c.replaced = nil, nil, nil
end

-- the name of a town through nameOf (the layer script's reader), or nil
-- when there is no town, no reader, or no name
local function nameOfTown(town, nameOf)
	if town == nil or type(nameOf) ~= "function" then return nil end
	local ok, n = pcall(nameOf, town)
	if not ok or type(n) ~= "string" or n == "" then return nil end
	return n
end

-- The refusal shown: the strings.json key and the values for its {name}
-- fields, or nil without one. town_has_zone carries the town's name; when
-- the name cannot be read, the text without it.
function controller.message(c, nameOf)
	local key = controller.whyKey(c.why)
	if key == nil then return nil end
	if c.why == "town_has_zone" then
		local name = nameOfTown(c.whyTown, nameOf)
		if not name then return controller.WHY_TOWN_ANON, {} end
		return key, { town = name }
	end
	return key, {}
end

-- The type of a zone chosen in its window: the event, nil when there is
-- nothing to send (no such zone, an N zone, a type it cannot take, the type
-- it has). The selection stays, so the same window shows the answer.
function controller.setUse(c, id, use)
	local z = controller.zone(c, id)
	if not z then
		c.why = "no_zone"
		return nil
	end
	if z.kind ~= "auto" or type(use) ~= "string" or not controller.USE[use] then
		c.why = "bad_use"
		return nil
	end
	local same = true
	for _, p in ipairs(type(z.parcels) == "table" and z.parcels or {}) do
		if type(p) == "table" and p.use ~= use then same = false end
	end
	-- while an answer is awaited the zones here may be older than the last
	-- choice, so the game script says whether it is the same
	if same and c.waitSeq == nil then return nil end
	c.why = nil
	return event(c, game.EVENTS.setUse, { id = id, use = use })
end

-- "Replace now" for a zone: the event, nil when there is nothing to send
-- (no such zone, an N zone, which has no use to replace by). The selection
-- stays, so the same window shows the answer.
function controller.replace(c, id)
	local z = controller.zone(c, id)
	if not z then
		c.why = "no_zone"
		return nil
	end
	if z.kind ~= "auto" then
		c.why = "bad_use"
		return nil
	end
	c.why = nil
	return event(c, game.EVENTS.replace, { id = id })
end

-- What the zone's window says of its last "Replace now": text key and
-- values, nil when there is no answer to show for it. 0 buildings has a line
-- too, as nothing on the map would tell the press was taken; the buildings
-- that could not be read are told only then.
function controller.replacedText(c, id)
	local r = c.replaced
	if not r or r.id ~= id then return nil end
	if r.count > 0 then return "EZ_REPLACED", { n = r.count } end
	if r.unread > 0 then return "EZ_REPLACED_UNREAD", { n = r.unread } end
	-- neither line says "none unsuited": some may stay for Historic
	-- Preservation, an overlapping zone or a no-building zone
	if r.kept > 0 then return "EZ_REPLACED_KEPT", {} end
	return "EZ_REPLACED_NONE", {}
end

-- the use names the zone window shows
controller.USE = { R = "EZ_USE_R", C = "EZ_USE_C", I = "EZ_USE_I" }

-- The type key the zone window shows for z: an auto
-- zone's first parcel's use, residential when it cannot be read (as the
-- zone list read it before); a moved zone is read the
-- same way, as its parcels carry the use the source mod gave; an N zone is
-- "No building". nil for anything that is not a zone, so a broken entry
-- in the state shows no window rather than raising in the GUI.
local function useOf(z)
	if type(z) ~= "table" or type(z.kind) ~= "string" then return nil end
	if z.kind == "N" then return "N" end
	local p1 = type(z.parcels) == "table" and z.parcels[1] or nil
	return type(p1) == "table" and controller.USE[p1.use] and p1.use or "R"
end

controller.useOf = useOf

function controller.zoneInfo(z)
	local use = useOf(z)
	if use == "N" then return "EZ_USE_N" end
	return use and controller.USE[use]
end

-- The colour of the edit points: the selected zone's, read as the zone
-- window reads its type, at DRAG_ALPHA, so the points show which zone
-- they move (white ones read as no use; the user's test play, 2026-12-21).
-- nil when no zone can be read (a broken state is not raised in the GUI).
function controller.markColor(c)
	if type(c) ~= "table" or type(c.zones) ~= "table" then return nil end
	local ok, z = pcall(controller.zone, c, c.selected)
	local use = ok and useOf(z) or nil
	return use and game.color(use, game.DRAG_ALPHA) or nil
end

-- "{name}" fields of a translated text filled from vals; a field without a
-- value stays as written, so a missing value shows rather than vanishes
function controller.fill(text, vals)
	if type(text) ~= "string" then return "" end
	return (text:gsub("{(%w+)}", function(k)
		local v = type(vals) == "table" and vals[k] or nil
		if v == nil then return nil end
		return tostring(v)
	end))
end

-- a plain copy of the preview for the probe (no polygons, only their sizes)
local function plainPreview(pv)
	if type(pv) ~= "table" then return nil end
	local out = {}
	for _, k in ipairs({ "node", "d", "radius", "angle", "n", "ms", "rebuilt", "why",
		"readR", "edges", "buildings", "pending", "free", "read", "option", "chosen" }) do out[k] = pv[k] end
	if type(pv.center) == "table" then out.center = { pv.center[1], pv.center[2] } end
	if type(pv.uses) == "table" then
		out.uses = {}
		for i = 1, 4 do out.uses[i] = pv.uses[i] or "-" end
	end
	if type(pv.polys) == "table" then
		out.polys = {}
		for k, v in ipairs(pv.polys) do out.polys[k] = v end
	end
	return out
end
controller.plainPreview = plainPreview

local function copyPts(list)
	local out = {}
	for i, q in ipairs(list) do
		if type(q) == "table" and geom.finite(q[1]) and geom.finite(q[2]) then out[#out + 1] = { q[1], q[2] } end
		if i > input.DRAWN_MAX + 1 then break end
	end
	return out
end

-- the draft's points as drawn: a rectangle's two corners, a polygon's list
local function draftPts(d)
	if type(d) ~= "table" then return {} end
	if d.kind == "rect" then return copyPts({ d.p1, d.p2 }) end
	return copyPts(type(d.pts) == "table" and d.pts or {})
end

-- The draft as the layer draws it: points (squares in
-- the use's color), area (the polygon filled, or nil), line (the first
-- point and the mouse, or nil), big (the first point drawn twice as large:
-- a click there closes), color. A polygon's area needs three corners
-- counting the mouse on the terrain; a rectangle under CLICK_M on both
-- sides has none. nil without a draft.
function controller.draftMarks(c)
	if type(c) ~= "table" or c.mode ~= "draw" or type(c.draft) ~= "table" then return nil end
	local d = c.draft
	local pts = draftPts(d)
	local m = { points = pts, big = false, color = game.color(c.use, 1) }
	if d.kind == "rect" then
		local a, b = pts[1], pts[2]
		-- both sides: a rectangle flat on one side is four points on a line,
		-- and setZone would get it on every move
		if a and b then
			local r = input.rectAt(a, b, d.angle or 0, controller.CLICK_M)
			m.area = r and r.poly or nil
		end
		return m
	end
	local mouse = type(c.mouse) == "table" and geom.finite(c.mouse[1]) and geom.finite(c.mouse[2]) and c.mouse or nil
	-- one point shows no side yet: a line to the mouse shows where the next
	-- goes (the user's test play, 2026-12-22)
	if #pts == 1 and mouse and dist(pts[1], mouse) >= controller.CLICK_M then
		m.line = { { pts[1][1], pts[1][2] }, { mouse[1], mouse[2] } }
	end
	if #pts + (mouse and 1 or 0) >= 3 then
		local area = copyPts(pts)
		if mouse then area[#area + 1] = { mouse[1], mouse[2] } end
		-- a polygon with about no area (the mouse on the line or on the last
		-- point) is the same flat shape: the points alone show it
		if math.abs(geom.area(area)) >= controller.CLICK_M * controller.CLICK_M then m.area = area end
	end
	m.big = closesAt(c, mouse, nil)
	return m
end

-- A line from a to b as a band of four points, half wide either side:
-- setZone draws areas only. nil under CLICK_M long, without a width or
-- with a point not readable (fewer than 3 points must not reach setZone)
function controller.band(a, b, half)
	if type(a) ~= "table" or type(b) ~= "table" or not geom.finite(half) or half <= 0 then return nil end
	if not (geom.finite(a[1]) and geom.finite(a[2]) and geom.finite(b[1]) and geom.finite(b[2])) then return nil end
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local len = math.sqrt(dx * dx + dy * dy)
	if len < controller.CLICK_M then return nil end
	local nx, ny = -dy / len * half, dx / len * half
	return { { a[1] - nx, a[2] - ny }, { b[1] - nx, b[2] - ny }, { b[1] + nx, b[2] + ny }, { a[1] + nx, a[2] + ny } }
end

-- the hint's key: draw has one per shape
function controller.hintKey(c)
	if type(c) ~= "table" then return controller.HINT.idle end
	if c.mode == "draw" then return controller.HINT[c.shape] or controller.HINT.rect end
	return controller.HINT[c.mode] or controller.HINT.idle
end

-- a plain view for the e2e bridge's report
function controller.view(c)
	if type(c) ~= "table" then return nil end
	local d, draft = c.draft, nil
	if type(d) == "table" then
		local pts = draftPts(d)
		draft = { kind = d.kind, n = #pts, held = d.held == true, pts = pts, angle = d.angle,
			closable = closesAt(c, type(c.mouse) == "table" and c.mouse or nil, nil) == true }
	end
	return {
		mode = c.mode, size = c.size, snap = c.snap, clear = c.clear, selected = c.selected,
		use = c.use, shape = c.shape, draft = draft,
		drag = c.drag and { i = c.drag.i, p = c.drag.p } or nil,
		why = c.why, whyTown = c.whyTown, kept = c.kept and c.kept.why or nil, zones = type(c.zones) == "table" and #c.zones or 0, sent = c.sent,
		replaced = c.replaced and { id = c.replaced.id, count = c.replaced.count, kept = c.replaced.kept, unread = c.replaced.unread } or nil,
		preview = plainPreview(c.preview), rebuilt = c.rebuilt, option = c.option, tip = controller.tip(c),
		hover = c.hover and { kind = c.hover.kind, id = c.hover.id, i = c.hover.i } or nil,
	}
end

return controller
