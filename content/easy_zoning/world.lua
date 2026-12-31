-- Every call into the game's API, in one place (the game script reads the
-- network and the buildings and sends the proposals here only). Each call is guarded with pcall: a missing or
-- changed interface makes the feature do nothing instead of stopping the
-- script. What comes back is plain Lua tables, so the rest is unit tested.
--
-- Loaded in the game script's state (zoning.script.lua) and in the
-- window's (layer.script.lua): the window reads the network and the
-- buildings for its preview and draws with the functions at the bottom.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"
local split = require "hummer_easy_zoning::/easy_zoning/split.lua"
local lanes = require "hummer_easy_zoning::/easy_zoning/lanes.lua"

local world = {}

world.BLOCKER = "hummer_easy_zoning::/infrastructure/edge_addons/easy_zoning_blocker.edge"
-- ms of game time a town building counts as being built when the build has
-- no SCAFFOLD component (Town Zoning's NEW_BUILDING_AGE). Build 40464 has
-- it, though its type files do not list it: SCAFFOLD is on the town
-- building's entity itself and starts at its timeBuilt [【計測】
-- 2026-12-20], so there world.site reads SCAFFOLD and this age is not used.
-- TownBuilding.timeBuilt is on the gameTime scale [【ソース】 build 40464:
-- town_building.tl 54 passes it to getCalendarDate, which takes a gameTime
-- (blimp_util.tl 110 passes gameTime.gameTime); industry_spawn_util.tl 30
-- compares Construction.timeBuilt with gameTimeMs]
world.NEW_BUILDING_AGE = 15000
-- the TransportMode numbers of the tram lanes, used when the enum cannot
-- be read [【計測】 no date; the values of tests/run.lua's TRAM_MODES]
world.TRAM_FALLBACK = { 5, 6, 14, 15 }
-- points on a street's curve (the bends between its two nodes)
world.CURVE_STEPS = 4
-- metres from a clicked point to the junction it means
world.NODE_REACH = 50

local function call(fn, ...)
	local ok, a, b, c = pcall(fn, ...)
	if ok then return a, b, c end
	return nil
end
world.call = call

local function comp(e, name)
	return call(function()
		return api.engine.getComponent(e, api.type.ComponentType[name])
	end)
end
world.comp = comp

function world.exists(e)
	if type(e) ~= "number" or e <= 0 then return false end
	return call(function() return api.engine.entityExists(e) end) == true
end

-- GAME_TIME of the world entity: { gameTime, gameTime0, updateCount }, the
-- fields that are numbers; nil when gameTime cannot be read. gameTime is in
-- ms [【ソース】 build 40464: industries.script.tl 241-243 takes
-- gameTime.gameTime as gameTimeMs and turns dt (s) into ms with * 1000].
-- The vanilla towns script measures time by it too and uses dt only to see
-- a pause (towns.script.tl 134-149). That the GUI state can read
-- getComponent(world, GAME_TIME) too is a guess [【推測】 not recorded].
-- If it cannot, the GUI's readBuildings get no "now", which only world.site
-- uses, and only without SCAFFOLD (its NEW_BUILDING_AGE fallback: no
-- building counts as new there).
function world.clock()
	local c = call(function()
		local g = api.engine.getComponent(api.engine.util.getWorld(), api.type.ComponentType.GAME_TIME)
		if g == nil then return nil end
		return { gameTime = g.gameTime, gameTime0 = g.gameTime0, updateCount = g.updateCount }
	end)
	if type(c) ~= "table" or not geom.finite(c.gameTime) then return nil end
	for _, k in ipairs({ "gameTime0", "updateCount" }) do
		if not geom.finite(c[k]) then c[k] = nil end
	end
	return c
end

-- the game time in ms, nil if unreadable (not 0: with 0 every building
-- would count as new and be taken for one being built)
function world.gameTime()
	local c = world.clock()
	return c and c.gameTime
end

-- the numbers of the four tram modes (Smart Zoning's hasTram reads the
-- same four names)
function world.tramModes()
	local out = call(function()
		local tm = api.type.enum.TransportMode
		local list = {}
		for _, k in ipairs({ "TRAM", "ELECTRIC_TRAM", "TRAM_TRACK", "ELECTRIC_TRAM_TRACK" }) do
			if type(tm[k]) == "number" then list[#list + 1] = tm[k] end
		end
		return list
	end)
	if type(out) ~= "table" or #out == 0 then return world.TRAM_FALLBACK end
	return out
end

local function vec(v)
	if v == nil then return nil end
	local x, y, z = call(function() return v.x, v.y, v.z end)
	if not geom.finite(x) or not geom.finite(y) then return nil end
	return { x, y, z or 0 }
end

function world.nodeXY(n)
	local bn = comp(n, "BASE_NODE")
	return bn and vec(call(function() return bn.position end)) or nil
end

-- the entities of a component type in a circle, as a plain list
function world.inCircle(x, y, r, name)
	local out = {}
	-- the second value tells a failed listing from an empty circle
	local ok = call(function()
		local found = api.engine.util.octree.findEntitiesInCircle(api.type.Vec2f.new(x, y), r,
			api.type.ComponentType[name])
		for _, e in pairs(found or {}) do
			if type(e) == "number" then out[#out + 1] = e end
		end
		return true
	end) == true
	table.sort(out)
	return out, ok
end

-- one street edge as plain values, or nil (not a street, gone, unreadable)
--   { e, n0, n1, a, b (node positions {x, y, z}), t0, t1 (tangents),
--     street = true, decos = { {id, left} }, objects = n }
function world.readEdge(e)
	local be = comp(e, "BASE_EDGE")
	if be == nil then return nil end
	if comp(e, "BASE_EDGE_STREET") == nil then return nil end
	local st = call(function()
		local r = { e = e, n0 = be.node0, n1 = be.node1, street = true, decos = {}, objects = 0 }
		r.t0, r.t1 = vec(be.tangent0), vec(be.tangent1)
		for _, d in pairs(be.edgeDecorations or {}) do
			r.decos[#r.decos + 1] = { d[1], d[2] == true }
		end
		for _ in pairs(be.objects or {}) do r.objects = r.objects + 1 end
		return r
	end)
	if st == nil then return nil end
	st.a, st.b = world.nodeXY(st.n0), world.nodeXY(st.n1)
	if not st.a or not st.b then return nil end
	return st
end

-- the bends of a street from its two nodes and tangents (the game edge is
-- a cubic Hermite curve), and how far the curve strays from the line
-- through them (nil without tangents): split leaves out points by it
function world.bends(st)
	if not st.t0 or not st.t1 then return {} end
	local pts = geom.hermite(st.a, st.b, st.t0, st.t1, world.CURVE_STEPS)
	local mid = {}
	for i = 2, #pts - 1 do mid[#mid + 1] = pts[i] end
	return mid, geom.hermiteErr(st.a, st.b, st.t0, st.t1, world.CURVE_STEPS)
end

-- The street network in a circle as split.fromEdges's table. Only streets
-- (not tracks); a street reaching out of the circle comes with both nodes.
function world.readNet(x, y, r)
	local nodes, edges = {}, {}
	for _, e in ipairs(world.inCircle(x, y, r, "BASE_EDGE")) do
		local st = world.readEdge(e)
		if st then
			nodes[st.n0] = { st.a[1], st.a[2] }
			nodes[st.n1] = { st.b[1], st.b[2] }
			local mid, err = world.bends(st)
			edges[#edges + 1] = { id = e, a = st.n0, b = st.n1, mid = mid, err = err }
		end
	end
	return split.fromEdges(nodes, edges), #edges
end

-- The node of a net nearest to (x, y) within reach, preferring junctions
-- (3 or more streets): a click lands beside the junction, not on it.
-- Returns id, distance or nil. Pure on the net table.
function world.nearestNode(net, x, y, reach)
	reach = reach or world.NODE_REACH
	local best, bestD, bestJ = nil, math.huge, false
	if type(net) ~= "table" or not geom.finite(x) or not geom.finite(y) then return nil end
	local ids = {}
	for id in pairs(net) do ids[#ids + 1] = id end
	table.sort(ids, split.idLess)
	for _, id in ipairs(ids) do
		local n = net[id]
		local d = geom.dist(n.pos, { x, y })
		local j = #(n.edges or {}) >= 3
		if d <= reach and ((j and not bestJ) or (j == bestJ and d < bestD)) then
			best, bestD, bestJ = id, d, j
		end
	end
	if best == nil then return nil end
	return best, bestD
end

local function landUse(pc)
	return call(function()
		local enum = api.type.enum.LandUseType
		if pc.type == enum.RESIDENTIAL then return "R" end
		if pc.type == enum.COMMERCIAL then return "C" end
		if pc.type == enum.INDUSTRIAL then return "I" end
		return nil
	end)
end

-- whether a town building is still being built: the SCAFFOLD component
-- where the build has it, else built within NEW_BUILDING_AGE of game time
local function scaffoldType()
	return call(function() return api.type.ComponentType.SCAFFOLD ~= nil end) == true
end

-- hasScaffold: what scaffoldType() said, when the caller has asked already
function world.site(entity, tb, now, hasScaffold)
	if hasScaffold == nil then hasScaffold = scaffoldType() end
	if hasScaffold then return comp(entity, "SCAFFOLD") ~= nil end
	local built = call(function() return tb.timeBuilt end)
	if type(now) ~= "number" then return false end
	return type(built) == "number" and built > now - world.NEW_BUILDING_AGE
end

-- one town building as { entity, x, y, use, cap, site, built, construction,
-- town }; built is its timeBuilt (nil when not a number), which tells two
-- buildings apart that were given the same id. hasScaffold as world.site
function world.readBuilding(entity, now, hasScaffold)
	local tb = comp(entity, "TOWN_BUILDING")
	if tb == nil then return nil end
	local b = { entity = entity }
	b.construction, b.town = call(function() return tb.construction, tb.town end)
	local pcE = call(function() return tb.personCapacity end)
	local pc = world.exists(pcE) and comp(pcE, "PERSON_CAPACITY") or nil
	if pc then
		b.use = landUse(pc)
		b.cap = call(function() return pc.capacity end)
	end
	-- the centre of the bounding box (Town Zoning's buildingCentre)
	local bv = comp(entity, "BOUNDING_VOLUME")
	if bv == nil and world.exists(b.construction) then bv = comp(b.construction, "BOUNDING_VOLUME") end
	if bv then
		b.x, b.y = call(function()
			return (bv.bbox.min.x + bv.bbox.max.x) / 2, (bv.bbox.min.y + bv.bbox.max.y) / 2
		end)
	end
	if not geom.finite(b.x) or not geom.finite(b.y) then return nil end
	local built = call(function() return tb.timeBuilt end)
	if geom.finite(built) then b.built = built end
	b.site = world.site(entity, tb, now, hasScaffold)
	return b
end

-- Whether the player marked the building to stay ("Historic Preservation"
-- in vanilla's building window). Asked only when "Replace now" is pressed,
-- so not a field of readBuilding; false where a build has no such field.
function world.blocked(entity)
	local tb = comp(entity, "TOWN_BUILDING")
	return tb ~= nil and call(function() return tb.blockedDevelopment end) == true
end

function world.readBuildings(x, y, r, now)
	local out = {}
	local hasScaffold = scaffoldType()
	for _, e in ipairs(world.inCircle(x, y, r, "TOWN_BUILDING")) do
		out[#out + 1] = world.readBuilding(e, now, hasScaffold)
	end
	return out
end

-- The watch's read: only the town buildings being built in the circle,
-- read whole, and how many entities the circle listed. Where the build has
-- SCAFFOLD the circle lists the scaffolds only, so a zone's finished
-- buildings (most of it) are not even listed: the octree's SCAFFOLD list
-- held the same set as the town buildings with SCAFFOLD, and no entity had
-- SCAFFOLD without TOWN_BUILDING [【計測】 2026-12-20, build 40464, 8
-- times]. readBuilding drops one that is no town building all the same.
-- Without SCAFFOLD (a build whose ComponentType has no such entry), or
-- when its listing fails (then this read would see no site at all), every
-- town building is listed and its site told as world.site does.
-- The third value: { listUs, readUs, unread } (the circle's listing and the
-- reads after it, nil without a clock; the entities of the sites that could
-- not be read whole).
function world.readSites(x, y, r, now)
	local out, info = {}, { unread = {} }
	local t0 = world.micros()
	local hasScaffold = scaffoldType()
	local list, byScaffold
	if hasScaffold then list, byScaffold = world.inCircle(x, y, r, "SCAFFOLD") end
	if not byScaffold then list = world.inCircle(x, y, r, "TOWN_BUILDING") end
	local t1 = t0 and world.micros()
	for _, e in ipairs(list) do
		local site = byScaffold
		if not byScaffold then
			-- only the one component that tells a site, not the capacity
			-- and the bounding box, for the finished ones
			if hasScaffold then
				site = comp(e, "SCAFFOLD") ~= nil
			elseif type(now) == "number" then
				local tb = comp(e, "TOWN_BUILDING")
				site = tb ~= nil and world.site(e, tb, now, false)
			end
		end
		if site then
			local b = world.readBuilding(e, now, hasScaffold)
			if b and b.site then out[#out + 1] = b end
			if b == nil then info.unread[#info.unread + 1] = e end
		end
	end
	local t2 = t1 and world.micros()
	if t1 then info.listUs = t1 - t0 end
	if t2 then info.readUs = t2 - t1 end
	return out, #list, info
end

-- The town buildings of every town: { [tostring(town)] = the engine's list,
-- as it comes }, how many towns; nil when it cannot be read. The lists are
-- for scanBuilt within the same update only.
function world.townMap()
	local out, n = {}, 0
	local ok = call(function()
		for town, list in pairs(api.engine.system.townBuildingSystem.getTown2BuildingMap()) do
			out[tostring(town)] = list
			n = n + 1
		end
		return true
	end)
	if not ok then return nil end
	return out, n
end

-- Runs fn(e, tb) for the TownBuilding of every entity of list (plain or the
-- engine's) that has one; how many entities there were. One pcall around
-- them all, as it is run over every building of a town; when one of them
-- raises, all again with a pcall each.
local function eachTownBuilding(list, fn)
	local get, name, n
	local ok = pcall(function()
		get, name, n = api.engine.getComponent, api.type.ComponentType.TOWN_BUILDING, 0
		for _, e in pairs(list) do
			n = n + 1
			local tb = get(e, name)
			if tb ~= nil then fn(e, tb) end
		end
	end)
	if ok then return n, true end
	return nil, false
end

-- how many there were, nil when the list itself cannot be gone through
local function eachGuarded(list, fn)
	local n = 0
	local ok = call(function()
		for _, e in pairs(list) do
			n = n + 1
			call(function()
				local tb = comp(e, "TOWN_BUILDING")
				if tb ~= nil then fn(e, tb) end
			end)
		end
		return true
	end)
	return ok and n or nil
end

-- When the town buildings of list were begun: { n (entities, nil when the
-- list cannot be gone through), read (those
-- whose timeBuilt is a number, 0 too), newest (the latest above 0 and not
-- after now), hits = { { entity, timeBuilt } } (begun at from or later, the
-- earliest first) }. Reads nothing but timeBuilt.
function world.scanBuilt(list, from, now)
	local out
	local function one(e, tb)
		local t = tb.timeBuilt
		if not geom.finite(t) then return end
		out.read = out.read + 1
		if t > 0 and (now == nil or t <= now) and (out.newest == nil or t > out.newest) then out.newest = t end
		if t >= from then out.hits[#out.hits + 1] = { e, t } end
	end
	out = { read = 0, hits = {} }
	local n, ok = eachTownBuilding(list, one)
	if not ok then
		out = { read = 0, hits = {} }
		n = eachGuarded(list, one)
	end
	out.n = n
	table.sort(out.hits, function(a, b)
		if a[2] ~= b[2] then return a[2] < b[2] end
		return a[1] < b[1]
	end)
	return out
end

-- The towns with a building in the circle: { [tostring(town)] = true }, the
-- buildings there, how many of them named a town; nil when the circle
-- cannot be listed.
function world.townsIn(x, y, r)
	local list, ok = world.inCircle(x, y, r, "TOWN_BUILDING")
	if not ok then return nil end
	local set, known
	local function one(_, tb)
		local t = tb.town
		if type(t) == "number" and t >= 0 then
			set[tostring(t)] = true
			known = known + 1
		end
	end
	set, known = {}, 0
	local _, all = eachTownBuilding(list, one)
	if not all then
		set, known = {}, 0
		eachGuarded(list, one)
	end
	return set, #list, known
end

-- a town building's timeBuilt (nil when it is not a number), and why there
-- is none to read: "gone" (no such building now) or "unreadable" (the read
-- raised: it may work the next time)
function world.builtAt(e)
	local ok, tb = pcall(function()
		if not api.engine.entityExists(e) then return nil end
		return api.engine.getComponent(e, api.type.ComponentType.TOWN_BUILDING)
	end)
	if not ok then return nil, "unreadable" end
	if tb == nil then return nil, "gone" end
	local built = call(function() return tb.timeBuilt end)
	if not geom.finite(built) then built = nil end
	return built
end

-- microseconds from api.type.Clock, for timing the watch (os.clock is
-- the process's CPU time on Linux); nil when there is no clock
local clock
function world.micros()
	if clock == nil then clock = call(function() return api.type.Clock.new() end) or false end
	if not clock then return nil end
	local t = call(function() return clock:getTime() end)
	if geom.finite(t) then return t end
	return nil
end

function world.log(msg)
	print(msg)
end

local function build(proposal, context)
	-- false, false, false: errors checked by the game (it refuses an unsafe
	-- change rather than forcing it), not player initiated (Town Zoning's
	-- build; the 4th argument is playerInitiated). Game scripts cannot pass
	-- a callback, so the result is read on a later update.
	api.cmd.sendCommand(api.cmd.makeWorldBuildProposalCmd(proposal, context, false, false, false))
end

-- sends the removal of a town building (its construction, when it has one)
function world.removeBuilding(b)
	return call(function()
		local target = world.exists(b.construction) and b.construction or b.entity
		local context = api.type.Context.new()
		local p = api.engine.util.proposal.createProposalRemove(target, context)
		if p == nil then return false end
		build(p, context)
		return true
	end) == true
end

-- Whether a value from the engine holds anything: true | false, nil when
-- it cannot be told. A C++ container may refuse next() (pairs) and still
-- give a length, or refuse both.
function world.nonEmpty(v)
	if v == nil then return false end
	local ok, any = pcall(function()
		for _ in pairs(v) do return true end
		return false
	end)
	if ok then return any end
	ok, any = pcall(function() return #v > 0 end)
	if ok then return any end
	return nil
end

-- node -> its track edges, read once per update and passed to busy (the
-- map covers the whole world: reading it per street costs every street)
function world.trackMap()
	return call(function() return api.engine.system.streetSystem.getNode2TrackEdgeMap() end)
end

-- Whether a street cannot be rebuilt safely now (Town Zoning's and Smart
-- Zoning's streetBusy): an end node belongs to a construction or has
-- tracks, or a vehicle is on it. tracks: world.trackMap's answer (read
-- here when not given). Returns true, why ("construction" | "track" |
-- "vehicles": only the vehicles go away by waiting)
-- | false; nil when it cannot be read: the caller leaves the street
-- this time, without counting it as busy.
function world.busy(st, tracks)
	if tracks == nil then tracks = world.trackMap() end
	-- false: the caller's read failed (not read again for every street)
	if not tracks then return nil end
	local ok, busy, why = pcall(function()
		local connectors = api.engine.system.streetConnectorSystem
		for _, n in ipairs({ st.n0, st.n1 }) do
			local c = connectors.getConstructionEntityForNode(n)
			if c and c >= 0 then return true, "construction" end
			local any = world.nonEmpty(tracks[n])
			if any == nil then return nil end
			if any then return true, "track" end
		end
		local v = world.nonEmpty(api.engine.system.transportVehicleSystem.getVehicles({ st.e, st.n0, st.n1 }, false))
		if v then return true, "vehicles" end
		return v
	end)
	if not ok then return nil end
	return busy, why
end

-- a street as zones.streetDecision reads it: { e, n0, n1, a, b, hasL,
-- hasR, others, objects, street, busy, busyWhy, unreadable }. tracks: as for busy.
function world.readStreet(e, bid, tracks)
	local st = world.readEdge(e)
	if st == nil then return nil end
	st.hasL, st.hasR, st.others = false, false, 0
	for _, d in ipairs(st.decos) do
		if d[1] == bid then
			if d[2] then st.hasL = true else st.hasR = true end
		else
			st.others = st.others + 1
		end
	end
	local busy, why = world.busy(st, tracks)
	st.busy = busy == true
	if st.busy then st.busyWhy = why end
	if busy == nil then st.unreadable = true end
	return st
end

-- The street rebuilt with the blocker on the wanted sides, keeping its
-- lanes (Smart Zoning's setDecoration: replaceSegment rebuilds from the
-- template, which drops tram tracks added by the player, so the old
-- laneConfigs are copied in and checked with lanes.check before sending).
-- Returns ok, why ("sent" | lanes.check's refusal | "no_proposal" | "error").
function world.rebuildStreet(e, wantL, wantR, bid, tramModes)
	local ok, sent, why = pcall(function()
		local old = api.engine.getComponent(e, api.type.ComponentType.BASE_EDGE)
		if old == nil then return false, "gone" end
		local p = api.engine.util.proposal.replaceSegment(e)
		if p == nil then return false, "no_proposal" end
		local sp = p.proposal
		local segs = sp.addedSegments
		local n = 0
		for _ in pairs(segs or {}) do n = n + 1 end
		local tram = lanes.hasTram(old.laneConfigs, tramModes)
		if tram and n == 1 then
			for _, seg in pairs(segs) do
				local c = seg.comp
				pcall(function() c.laneConfigs = old.laneConfigs end)
				seg.comp = c
			end
		end
		local newLanes
		for _, seg in pairs(segs) do newLanes = seg.comp.laneConfigs end
		local okL, whyL = lanes.check(old.laneConfigs, newLanes, n, tramModes)
		if not okL then return false, whyL end
		for _, seg in pairs(segs) do
			local c = seg.comp
			local list = {}
			for _, d in pairs(c.edgeDecorations or {}) do
				if d[1] ~= bid then list[#list + 1] = { d[1], d[2] } end
			end
			if wantL then list[#list + 1] = { bid, true } end
			if wantR then list[#list + 1] = { bid, false } end
			c.edgeDecorations = list
			seg.comp = c
		end
		sp.addedSegments = segs
		p.proposal = sp
		build(p, nil)
		return true, "sent"
	end)
	if not ok then return false, "error", sent end
	return sent, why
end

-- the blocker's decoration id (a resource id, the same in every Lua
-- state), -1 if it is not loaded
local blockerCache = nil
function world.blockerId()
	if blockerCache ~= nil then return blockerCache end
	local id = call(function()
		local found = api.res.edgeDecorationRep.find(world.BLOCKER)
		if found ~= nil and found >= 0 then return found end
		for k, path in pairs(api.res.edgeDecorationRep.getAll()) do
			if path == world.BLOCKER then return k end
		end
		return -1
	end)
	blockerCache = type(id) == "number" and id or -1
	return blockerCache
end

-- drawing on the ground (api.gui.mission; GUI state only)
function world.setZone(key, poly, color)
	return call(function()
		local pts = {}
		for _, p in ipairs(poly) do pts[#pts + 1] = api.type.Vec2f.new(p[1], p[2]) end
		api.gui.mission.setZone(key, pts, true,
			api.type.Vec4f.new(color[1], color[2], color[3], color[4]), false, false)
		return true
	end) == true
end

function world.removeZone(key)
	call(function() api.gui.mission.removeZone(key) end)
end

return world
