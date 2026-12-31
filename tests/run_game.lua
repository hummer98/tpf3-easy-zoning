-- Offline checks of the game-facing files of Easy Zoning against stubs:
--   luajit tests/run_game.lua
-- The engine is not here, so this only proves that the files load, that
-- world.lua turns the (made-up) components into the plain tables the rest
-- reads, that the game script's three entry points run an add, a draw and
-- a street rebuild through them, and that the content keeps out of what
-- the game's Lua does not have. What the engine answers is for the e2e.

local root = (arg and arg[0] or "tests/run_game.lua"):match("^(.*)/tests/[^/]*$") or "."
-- The game runs PUC Lua 5.2, not LuaJIT: table.maxn is not there
-- [計測]. Taken away so the content cannot
-- lean on it.
table.maxn = nil

local loaders = package.loaders or package.searchers
table.insert(loaders, 2, function(name)
	local rel = name:match("^hummer_easy_zoning::/(.*)$")
	if rel then return assert(loadfile(root .. "/content/" .. rel)) end
end)
package.path = root .. "/tests/?.lua;" .. package.path

local failures, passes = 0, 0
local function test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passes = passes + 1
		print("PASS " .. name)
	else
		failures = failures + 1
		print("FAIL " .. name .. "\n     " .. tostring(err))
	end
end
local function eq(a, b, msg)
	if a ~= b then error((msg or "values differ") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2) end
end
local function truthy(v, msg)
	if not v then error(msg or "expected a true value", 2) end
end

local nets = require("fixtures.nets")

------------------------------------------------------------------------
-- the api stub: a made-up map of components
------------------------------------------------------------------------

local CT = {
	BASE_EDGE = 1, BASE_EDGE_STREET = 2, BASE_NODE = 3, TOWN_BUILDING = 4,
	PERSON_CAPACITY = 5, BOUNDING_VOLUME = 6, GAME_TIME = 7, GAME_SCRIPT = 8,
}
local TRAM = { TRAM = 5, ELECTRIC_TRAM = 6, TRAM_TRACK = 14, ELECTRIC_TRAM_TRACK = 15 }

local map -- entity -> { [CT] = component, pos = {x, y} }
local sentCmds, zonesSet, zonesRemoved, nextSegments
local WORLD = 1

local function v3(x, y) return { x = x, y = y, z = 0 } end

local function resetMap()
	map = { [WORLD] = { [CT.GAME_TIME] = { gameTime = 100000 } } }
	sentCmds, zonesSet, zonesRemoved = {}, {}, {}
	nextSegments = nil
end

-- the cross of the unit tests: node 0 at (0, 0), streets of 400 m to
-- nodes 1..4; node ids 1000 + i, edge ids 2000 + i
local function addCross(laneConfigs)
	local f = nets.cross()
	for id, p in pairs(f.nodes) do
		map[1000 + id] = { [CT.BASE_NODE] = { position = v3(p[1], p[2]) }, pos = p }
	end
	for _, e in ipairs(f.edges) do
		local a, b = f.nodes[e.a], f.nodes[e.b]
		local tx, ty = b[1] - a[1], b[2] - a[2]
		map[2000 + e.id] = {
			[CT.BASE_EDGE] = { node0 = 1000 + e.a, node1 = 1000 + e.b, tangent0 = v3(tx, ty), tangent1 = v3(tx, ty),
				edgeDecorations = {}, objects = {}, laneConfigs = laneConfigs or {} },
			[CT.BASE_EDGE_STREET] = {},
			pos = { (a[1] + b[1]) / 2, (a[2] + b[2]) / 2 },
		}
	end
end

-- a town building with its person capacity entity
local function addBuilding(id, x, y, landUse, cap, built)
	map[id + 1] = { [CT.PERSON_CAPACITY] = { type = landUse, capacity = cap } }
	map[id] = {
		[CT.TOWN_BUILDING] = { personCapacity = id + 1, construction = -1, town = 77, timeBuilt = built },
		[CT.BOUNDING_VOLUME] = { bbox = { min = v3(x - 5, y - 5), max = v3(x + 5, y + 5) } },
		pos = { x, y },
	}
end

api = {
	type = {
		ComponentType = CT,
		enum = { TransportMode = TRAM, LandUseType = { RESIDENTIAL = 0, COMMERCIAL = 1, INDUSTRIAL = 2 } },
		Vec2f = { new = function(x, y) return { x = x, y = y } end },
		Vec4f = { new = function(a, b, c, d) return { a, b, c, d } end },
		Context = { new = function() return { context = true } end },
	},
	engine = {
		getComponent = function(e, ct)
			if ct == nil then error("no such component type") end
			return map[e] and map[e][ct] or nil
		end,
		entityExists = function(e) return map[e] ~= nil end,
		util = {
			getWorld = function() return WORLD end,
			octree = {
				-- an edge is found when its straight line comes within r (the
				-- game finds it by its bounds, not by its middle: a read of a
				-- small circle on a junction must see the streets leaving it)
				findEntitiesInCircle = function(c, r, ct)
					local out = {}
					local function near(m)
						local ed = m[CT.BASE_EDGE]
						local a, b = ed and map[ed.node0] and map[ed.node0].pos, ed and map[ed.node1] and map[ed.node1].pos
						if not (a and b) then return (m.pos[1] - c.x) ^ 2 + (m.pos[2] - c.y) ^ 2 <= r * r end
						local dx, dy = b[1] - a[1], b[2] - a[2]
						local l2 = dx * dx + dy * dy
						local t = l2 > 0 and math.max(0, math.min(1, ((c.x - a[1]) * dx + (c.y - a[2]) * dy) / l2)) or 0
						local px, py = a[1] + t * dx, a[2] + t * dy
						return (px - c.x) ^ 2 + (py - c.y) ^ 2 <= r * r
					end
					for e, m in pairs(map) do
						if m[ct] and m.pos and near(m) then
							out[#out + 1] = e
						end
					end
					return out
				end,
			},
			proposal = {
				createProposalRemove = function(target) return { remove = target } end,
				replaceSegment = function(e)
					local old = map[e][CT.BASE_EDGE]
					local segs = nextSegments and nextSegments(old) or
						{ { comp = { laneConfigs = old.laneConfigs, edgeDecorations = { { 9, true } } } } }
					return { proposal = { addedSegments = segs } }
				end,
			},
		},
		system = {
			streetConnectorSystem = { getConstructionEntityForNode = function() return -1 end },
			streetSystem = { getNode2TrackEdgeMap = function() return {} end },
			transportVehicleSystem = { getVehicles = function() return {} end },
		},
	},
	cmd = {
		makeWorldBuildProposalCmd = function(p, ctx, a, b, c) return { p = p, ctx = ctx, flags = { a, b, c } } end,
		sendCommand = function(cmd) sentCmds[#sentCmds + 1] = cmd end,
	},
	res = {
		edgeDecorationRep = {
			find = function(path)
				if path == "hummer_easy_zoning::/infrastructure/edge_addons/easy_zoning_blocker.edge" then return 42 end
				return -1
			end,
		},
	},
	gui = {
		mission = {
			setZone = function(key, pts, fill, color) zonesSet[key] = { pts = pts, color = color } end,
			removeZone = function(key) zonesRemoved[#zonesRemoved + 1] = key; zonesSet[key] = nil end,
		},
	},
}
_ = function(s) return s end

local P = "hummer_easy_zoning::/easy_zoning/"
local world = require(P .. "world.lua")
local split = require(P .. "split.lua")

------------------------------------------------------------------------
-- world.lua on the stub
------------------------------------------------------------------------

test("world: the net in a circle, with bends; the nearest junction", function()
	resetMap(); addCross()
	local net, n = world.readNet(0, 0, 300)
	eq(n, 4)
	eq(#net[1000].edges, 4)
	eq(net[1001].pos[1], 400)
	local id, d = world.nearestNode(net, 20, 10)
	eq(id, 1000); truthy(d < 30)
	-- an end node closer to the point loses to the junction within reach
	eq((world.nearestNode(net, 30, 0, 500)), 1000)
	eq(world.nearestNode(net, 5000, 0), nil)
	eq(world.nearestNode(nil, 0, 0), nil)
	eq(world.nearestNode(net, 0 / 0, 0), nil)
	eq(#world.bends({ a = { 0, 0 }, b = { 1, 0 } }), 0, "no tangents, no bends")
end)

-- T11: the error of a street's bends goes from readNet
-- through fromEdges to the thinning; lost on the way, it would show as a
-- tolerance of 6 m and nothing else
test("thin T11: the error readNet measures reaches the thinning", function()
	local function eastTol(tangents)
		resetMap(); addCross()
		if tangents then map[2001][CT.BASE_EDGE].tangent0, map[2001][CT.BASE_EDGE].tangent1 = tangents[1], tangents[2] end
		local net = world.readNet(0, 0, 300)
		for _, e in ipairs(net[1000].edges) do
			if e.id == 2001 then truthy(type(e.err) == "number", "the edge out of the centre has its error") end
		end
		for _, e in ipairs(net[1001].edges) do truthy(type(e.err) == "number", "and the edge back") end
		local r = split.split(net, 1000, 350)
		truthy(r.ok, r.why)
		for _, t in ipairs(r.trace) do
			if t.why == "thin" then
				for k, l in ipairs(r.lines) do if l.edges[1] == 2001 then return t.lines[k].tol, #l.pts end end
			end
		end
	end
	eq(eastTol(), 6, "a straight street")
	-- 400 m that leave and arrive 25 degrees off the straight way
	local a = math.rad(25)
	local tol = eastTol({ v3(400 * math.cos(a), 400 * math.sin(a)), v3(400 * math.cos(a), -400 * math.sin(a)) })
	truthy(tol < 6 and tol > 0, "a curved street: " .. tostring(tol))
	-- far too curved: every point stays
	a = math.rad(80)
	local t0, n = eastTol({ v3(900 * math.cos(a), 900 * math.sin(a)), v3(900 * math.cos(a), -900 * math.sin(a)) })
	eq(t0, 0); eq(n, 5)
	-- no tangents: no bends and no error to tell
	local mid, err = world.bends({ a = { 0, 0 }, b = { 1, 0 } })
	eq(#mid, 0); eq(err, nil)
end)

test("world: a long street passing close to a snapped point is in the net read for it", function()
	resetMap(); addCross()
	local game = require(P .. "game.lua")
	local input = require(P .. "input.lua")
	-- 20 m beside the east street, its middle 150 m off, no junction in reach
	local net = world.readNet(350, 20, game.SNAP_NET_R)
	local p, why, id = input.snap({ 350, 20 }, net, input.SNAP_M)
	eq(why, "snap_edge"); eq(id, 2001); eq(p[1], 350); eq(p[2], 0)
end)

test("world: town buildings with use, capacity, centre and site", function()
	resetMap()
	addBuilding(500, 100, 50, 0, 40, 99000)  -- built 1 s ago: still a site
	addBuilding(510, 120, 50, 2, 10, 1000)   -- old
	map[520] = { [CT.TOWN_BUILDING] = { personCapacity = -1 }, pos = { 0, 0 } } -- no box
	local list = world.readBuildings(0, 0, 300, world.gameTime())
	eq(#list, 2)
	table.sort(list, function(a, b) return a.entity < b.entity end)
	eq(list[1].use, "R"); eq(list[1].cap, 40); eq(list[1].x, 100); eq(list[1].site, true); eq(list[1].town, 77)
	eq(list[2].use, "I"); eq(list[2].site, false)
	-- timeBuilt, which names the building besides its id
	eq(list[1].built, 99000); eq(list[2].built, 1000)
	map[530] = { [CT.TOWN_BUILDING] = { personCapacity = -1, timeBuilt = "x" }, pos = { 10, 10 } }
	map[530][CT.BOUNDING_VOLUME] = { bbox = { min = v3(0, 0), max = v3(20, 20) } }
	local odd = world.readBuilding(530, world.gameTime())
	truthy(odd ~= nil); eq(odd.built, nil, "not a number: none")
	eq(world.readBuilding(999, 0), nil)
	eq(world.gameTime(), 100000)
end)

-- counts getComponent by component type name while fn runs
local function countReads(fn)
	local names = {}
	for k, v in pairs(CT) do names[v] = k end
	local counts = {}
	local get = api.engine.getComponent
	api.engine.getComponent = function(e, ct)
		local k = names[ct] or tostring(ct)
		counts[k] = (counts[k] or 0) + 1
		return get(e, ct)
	end
	local ok, a, b = pcall(fn)
	api.engine.getComponent = get
	if not ok then error(a, 0) end
	return counts, a, b
end

local function siteScene()
	resetMap()
	addBuilding(500, 100, 50, 0, 40, 99000)  -- built 1 s ago: a site
	addBuilding(510, 120, 50, 2, 10, 1000)   -- old
	addBuilding(530, 140, 50, 1, 10, 2000)   -- old
	map[520] = { [CT.TOWN_BUILDING] = { personCapacity = -1, timeBuilt = 99500 }, pos = { 0, 0 } } -- no box
end

test("world: the watch's read takes the sites only; finished buildings read only TOWN_BUILDING", function()
	siteScene()
	local now = world.gameTime()
	local all = world.readBuildings(0, 0, 300, now)
	local counts, list, n = countReads(function() return world.readSites(0, 0, 300, now) end)
	eq(n, 4, "all four looked at")
	eq(#list, 1); eq(list[1].entity, 500); eq(list[1].site, true); eq(list[1].use, "R"); eq(list[1].cap, 40)
	-- the same as the full read's sites
	local want = {}
	for _, b in ipairs(all) do if b.site then want[#want + 1] = b.entity end end
	eq(#want, 1); eq(want[1], 500)
	-- 4 TOWN_BUILDING for the site test, then the site (500) and the boxless
	-- site (520, dropped) read whole: capacity and box only for those two
	eq(counts.TOWN_BUILDING, 4 + 2)
	eq(counts.PERSON_CAPACITY, 1, "only the site's capacity")
	eq(counts.BOUNDING_VOLUME, 2, "only the sites' boxes (520 has none)")
	-- the finished ones alone: nothing but TOWN_BUILDING
	resetMap()
	addBuilding(510, 120, 50, 2, 10, 1000)
	addBuilding(530, 140, 50, 1, 10, 2000)
	counts, list, n = countReads(function() return world.readSites(0, 0, 300, world.gameTime()) end)
	eq(#list, 0); eq(n, 2)
	eq(counts.TOWN_BUILDING, 2); eq(counts.PERSON_CAPACITY, nil); eq(counts.BOUNDING_VOLUME, nil)
	-- no game time: no site, nothing read but the circle
	siteScene()
	counts, list, n = countReads(function() return world.readSites(0, 0, 300, nil) end)
	eq(#list, 0); eq(n, 4); eq(next(counts), nil)
	-- an empty circle
	list, n = world.readSites(5000, 5000, 10, 100000)
	eq(#list, 0); eq(n, 0)
end)

-- The watch's read before it listed SCAFFOLD, kept as the reference: every
-- town building in the circle listed, and those with SCAFFOLD read whole
local function sitesByTownBuilding(x, y, r, now)
	local out = {}
	for _, e in ipairs(world.inCircle(x, y, r, "TOWN_BUILDING")) do
		if world.comp(e, "SCAFFOLD") ~= nil then
			local b = world.readBuilding(e, now)
			if b and b.site then out[#out + 1] = b end
		end
	end
	return out
end

local function idList(list)
	local out = {}
	for _, b in ipairs(list) do out[#out + 1] = b.entity end
	table.sort(out)
	return table.concat(out, ",")
end

-- under the thin N zone (50, 0)-(200, 20): a site whose timeBuilt is old
-- (the scaffold tells it, not the age), two finished (one built 1 s ago),
-- a site far off, a site in the zone's circle but outside the zone, a
-- scaffold on an entity that is no town building, and a site with no box
local function scaffoldScene()
	resetMap()
	CT.SCAFFOLD = 9
	addBuilding(500, 100, 10, 0, 40, 1000); map[500][CT.SCAFFOLD] = {}
	addBuilding(510, 120, 10, 2, 10, 99000)
	addBuilding(520, 140, 10, 1, 10, 1000)
	addBuilding(530, 2000, 2000, 1, 10, 1000); map[530][CT.SCAFFOLD] = {}
	addBuilding(540, 125, 60, 0, 10, 1000); map[540][CT.SCAFFOLD] = {}
	map[550] = { [CT.SCAFFOLD] = {}, pos = { 110, 12 } }
	map[560] = { [CT.TOWN_BUILDING] = { personCapacity = -1 }, [CT.SCAFFOLD] = {}, pos = { 130, 8 } }
end

-- runs fn with the circle listings recorded by component type name
local function countLists(fn)
	local names = {}
	for k, v in pairs(CT) do names[v] = k end
	local lists = {}
	local find = api.engine.util.octree.findEntitiesInCircle
	api.engine.util.octree.findEntitiesInCircle = function(c, r, ct)
		local k = names[ct] or tostring(ct)
		lists[k] = (lists[k] or 0) + 1
		return find(c, r, ct)
	end
	local ok, a, b, c = pcall(fn)
	api.engine.util.octree.findEntitiesInCircle = find
	if not ok then error(a, 0) end
	return lists, a, b, c
end

test("world: with SCAFFOLD the watch's read lists the scaffolds only, the same sites as listing every town building", function()
	local zones = require(P .. "zones.lua")
	local input = require(P .. "input.lua")
	local ok, err = pcall(function()
		scaffoldScene()
		local s = zones.newState()
		local z = zones.addN(s, input.rect({ 50, 0 }, { 200, 20 }))
		local c = zones.circleOfZone(z, 0)
		truthy((125 - c.x) ^ 2 + (60 - c.y) ^ 2 <= c.r * c.r, "540 is in the circle")
		local now = world.gameTime()
		local want = sitesByTownBuilding(c.x, c.y, c.r, now)
		eq(idList(want), "500,540", "the reference")
		local lists, list, n = countLists(function() return world.readSites(c.x, c.y, c.r, now) end)
		eq(idList(list), idList(want), "the same set")
		eq(lists.SCAFFOLD, 1); eq(lists.TOWN_BUILDING, nil, "the town buildings are not listed")
		eq(n, 4, "the four scaffolds in the circle (500, 540, 550, 560)")
		for _, b in ipairs(list) do eq(b.site, true); eq(b.use, "R") end
		-- the finished ones are not even read
		local counts = countReads(function() return world.readSites(c.x, c.y, c.r, now) end)
		eq(counts.TOWN_BUILDING, 4, "one per scaffold: 550 has none and is dropped")
		eq(counts.PERSON_CAPACITY, 2, "only the two sites' capacity")
		-- whether the build has SCAFFOLD is asked once per read, not once
		-- per site: every other look at the name is a component read or
		-- the listing
		local ctOld, looks = api.type.ComponentType, 0
		api.type.ComponentType = setmetatable({}, { __index = function(_, k)
			if k == "SCAFFOLD" then looks = looks + 1 end
			return ctOld[k]
		end })
		local okR, errR = pcall(function()
			counts = countReads(function() return world.readSites(c.x, c.y, c.r, now) end)
		end)
		api.type.ComponentType = ctOld
		if not okR then error(errR, 0) end
		eq(looks, 2 + counts.SCAFFOLD, "the type asked once, the listing once")
		-- the GUI's read of every town building too: once, and no listing
		looks = 0
		api.type.ComponentType = setmetatable({}, { __index = function(_, k)
			if k == "SCAFFOLD" then looks = looks + 1 end
			return ctOld[k]
		end })
		okR, errR = pcall(function()
			counts = countReads(function() return world.readBuildings(c.x, c.y, c.r, now) end)
		end)
		api.type.ComponentType = ctOld
		if not okR then error(errR, 0) end
		eq(looks, 1 + counts.SCAFFOLD, "the type asked once for all the buildings")
	end)
	CT.SCAFFOLD = nil
	if not ok then error(err, 0) end
end)

-- a site and three finished buildings under the zone (50, 0)-(200, 100)
local function fourScene()
	resetMap()
	addBuilding(500, 100, 50, 0, 40, 99000)  -- a site
	addBuilding(510, 120, 50, 2, 10, 1000)   -- finished
	addBuilding(530, 140, 50, 1, 10, 2000)   -- finished
	addBuilding(540, 160, 50, 1, 10, 3000)   -- finished
end

-- game.watch over the real world.lua, with a clock and a logger of its own
local function watchWorld(getTime)
	local t = 0
	getTime = getTime or function() t = t + 100; return t end
	api.type.Clock = { new = function() return { getTime = getTime } end }
	package.loaded[P .. "world.lua"] = nil
	local w2 = require(P .. "world.lua")
	-- the clock is made on the first call, while the stub has one
	truthy(w2.micros())
	api.type.Clock = nil
	package.loaded[P .. "world.lua"] = world
	local logs = {}
	w2.log = function(m) logs[#logs + 1] = m end
	w2.removeBuilding = function() return true end
	return w2, logs
end

-- A rebuild told by its age only (no SCAFFOLD, the stable game): one
-- finished building under zone X, rebuilt (timeBuilt set to now) after
-- watch k, the watches 1.2 s of game time apart (updates every 0.2 s).
-- opt.stopper: a zone in another group with more sites than WATCH_MAX, so
-- watches stop early and X waits; opt.regroup: a zone before X removed
-- after watch r, so the next round puts X in a later group. Returns the
-- age at which the rebuild was found as a site, or nil if it never was.
local REBUILD_STEP = 1200
local function rebuildFound(opt, k, r)
	local game = require(P .. "game.lua")
	local zones = require(P .. "zones.lua")
	local input = require(P .. "input.lua")
	local w2 = watchWorld()
	resetMap()
	addBuilding(700, 100, 50, 0, 10, 1000)
	if opt.stopper then
		for i = 0, 11 do addBuilding(800 + 2 * i, 1000 + 3 * i, 1000, 0, 40, 1e12) end
	end
	local s = zones.newState()
	local d = zones.addN(s, input.rect({ 4950, 4950 }, { 5050, 5050 }))
	zones.addN(s, input.rect({ 950, 950 }, { 1100, 1050 }))
	zones.addN(s, input.rect({ 2950, 2950 }, { 3050, 3050 }))
	zones.addN(s, input.rect({ 50, 0 }, { 200, 100 }))
	local now, rebuilt = world.gameTime(), nil
	for i = 1, k + 60 do
		s.t, now = s.t + REBUILD_STEP / 1000, now + REBUILD_STEP
		game.watch(s, w2, now)
		if rebuilt and s.sent["700@" .. rebuilt] then return now - rebuilt end
		if rebuilt and now - rebuilt >= world.NEW_BUILDING_AGE then return nil end
		if opt.regroup and i == r then zones.remove(s, d.id) end
		if i == k then rebuilt = now; map[700][CT.TOWN_BUILDING].timeBuilt = now end
	end
	return nil
end

test("game: a rebuild told by its age is found under NEW_BUILDING_AGE, with stops and a new round", function()
	local game = require(P .. "game.lua")
	truthy(CT.SCAFFOLD == nil, "the age path")
	for _, opt in ipairs({ {}, { stopper = true }, { regroup = true }, { stopper = true, regroup = true } }) do
		local worst = 0
		for k = 1, 6 * game.WATCH_CYCLE do
			for r = 1, opt.regroup and 12 or 1 do
				local age = rebuildFound(opt, k, r)
				if age == nil then worst = math.huge elseif age > worst then worst = age end
			end
		end
		truthy(worst < world.NEW_BUILDING_AGE, "found in time, worst " .. tostring(worst) .. " ms")
	end
end)

test("game: a watch stopped by WATCH_MAX leaves no site behind", function()
	local game = require(P .. "game.lua")
	local zones = require(P .. "zones.lua")
	local input = require(P .. "input.lua")
	local w2 = watchWorld()
	resetMap()
	-- zone 1: WATCH_MAX + 1 sites and three finished; zone 4 (the same
	-- group): one site and one finished; zones 2 and 3 over empty land
	local now = world.gameTime()
	for i = 0, game.WATCH_MAX do addBuilding(500 + 2 * i, 60 + 10 * i, 50, 0, 40, now - 1000) end
	for i = 0, 2 do addBuilding(600 + 2 * i, 60 + 10 * i, 30, 0, 10, 1000) end
	addBuilding(700, 3100, 50, 0, 40, now - 1000)
	addBuilding(710, 3120, 50, 0, 10, 1000)
	local s = zones.newState()
	zones.addN(s, input.rect({ 50, 0 }, { 200, 100 }))
	zones.addN(s, input.rect({ 4950, 4950 }, { 5050, 5050 }))
	zones.addN(s, input.rect({ 5950, 5950 }, { 6050, 6050 }))
	zones.addN(s, input.rect({ 3050, 0 }, { 3200, 100 }))
	game.watch(s, w2, now)
	eq(s.watchStat.sent, game.WATCH_MAX); eq(s.watchStat.zones, 0, "stopped in zone 1")
	-- the next watch: the rest of zone 1, then zone 4
	s.t = s.t + 1
	game.watch(s, w2, now)
	eq(s.watchStat.sent, 2, "the last site of zone 1 and zone 4's")
	eq(s.watchStat.zones, 2)
	for i = 0, game.WATCH_MAX do truthy(s.sent[(500 + 2 * i) .. "@" .. (now - 1000)], "site " .. i .. " of zone 1") end
	truthy(s.sent["700@" .. (now - 1000)], "zone 4's site")
	eq(s.stats.removed, game.WATCH_MAX + 2)
end)

test("game: with SCAFFOLD the watch removes the same buildings as with every town building listed", function()
	local game = require(P .. "game.lua")
	local zones = require(P .. "zones.lua")
	local input = require(P .. "input.lua")
	local ok, err = pcall(function()
		local function run(ref)
			scaffoldScene()
			local w2 = watchWorld()
			local removed = {}
			w2.removeBuilding = function(b) removed[#removed + 1] = { entity = b.entity }; return true end
			if ref then
				w2.readSites = function(x, y, r, now)
					local l = sitesByTownBuilding(x, y, r, now)
					return l, #world.inCircle(x, y, r, "TOWN_BUILDING"), {}
				end
			end
			local s = zones.newState()
			zones.addN(s, input.rect({ 50, 0 }, { 200, 20 }))
			game.watch(s, w2, world.gameTime())
			return removed, s
		end
		local got, s = run(false)
		local want, sRef = run(true)
		eq(idList(got), idList(want)); eq(idList(got), "500", "the site in the zone only")
		eq(s.stats.removed, sRef.stats.removed)
		eq(s.watchStat.sites, 2, "500 and 540 (outside the zone, kept)")
		eq(s.watchStat.buildings, 4, "the scaffolds listed, not the town buildings")
		eq(sRef.watchStat.buildings, 5, "500, 510, 520, 540, 560")
	end)
	CT.SCAFFOLD = nil
	if not ok then error(err, 0) end
end)

test("world: without SCAFFOLD (stable) the read lists the town buildings and tells a site by its age", function()
	siteScene()
	truthy(api.type.ComponentType.SCAFFOLD == nil)
	local lists, list, n = countLists(function() return world.readSites(0, 0, 300, world.gameTime()) end)
	eq(lists.TOWN_BUILDING, 1); eq(lists.SCAFFOLD, nil)
	eq(n, 4); eq(idList(list), "500", "built 1 s ago")
	-- a ComponentType that raises on a name it lacks: still the age path
	local ctOld = api.type.ComponentType
	api.type.ComponentType = setmetatable({}, { __index = function(_, k)
		if k == "SCAFFOLD" then error("no SCAFFOLD") end
		return ctOld[k]
	end })
	local ok, err = pcall(function()
		local l2, n2 = world.readSites(0, 0, 300, world.gameTime())
		eq(n2, 4); eq(idList(l2), "500")
	end)
	api.type.ComponentType = ctOld
	if not ok then error(err, 0) end
end)

test("world: the preserved mark is read guarded; a build without the field, or no building, is not preserved", function()
	siteScene()
	local e = 500
	local tb = map[e][CT.TOWN_BUILDING]
	eq(world.blocked(e), false, "no such field")
	for _, c in ipairs({ { true, true }, { false, false }, { 1, false } }) do
		tb.blockedDevelopment = c[1]
		eq(world.blocked(e), c[2])
	end
	-- a usertype may raise on a name it lacks
	map[e][CT.TOWN_BUILDING] = setmetatable({}, { __index = function(_, k) error("no field " .. k) end })
	eq(world.blocked(e), false)
	map[e][CT.TOWN_BUILDING] = tb
	eq(world.blocked(999999), false); eq(world.blocked(nil), false)
end)

test("world: with SCAFFOLD but its listing failing, the read falls back to the town buildings", function()
	local ok, err = pcall(function()
		scaffoldScene()
		local find = api.engine.util.octree.findEntitiesInCircle
		local fails = 0
		api.engine.util.octree.findEntitiesInCircle = function(c, r, ct)
			if ct == CT.SCAFFOLD then fails = fails + 1; error("no octree for it") end
			return find(c, r, ct)
		end
		local ok2, err2 = pcall(function()
			local list, n = world.readSites(125, 10, 80, world.gameTime())
			eq(fails, 1)
			eq(n, 5, "the town buildings in the circle: 500, 510, 520, 540, 560")
			eq(idList(list), "500,540", "told by SCAFFOLD, not by age (510 is 1 s old)")
		end)
		api.engine.util.octree.findEntitiesInCircle = find
		if not ok2 then error(err2, 0) end
	end)
	CT.SCAFFOLD = nil
	if not ok then error(err, 0) end
end)

-- the towns' map of the stub, from the buildings on it
local function townSystem(map2)
	api.engine.system.townBuildingSystem = { getTown2BuildingMap = map2 or function()
		local m = {}
		for e, c in pairs(map) do
			local tb = c[CT.TOWN_BUILDING]
			if tb then m[tb.town or -1] = m[tb.town or -1] or {}; table.insert(m[tb.town or -1], e) end
		end
		return m
	end }
end

test("world: the towns' buildings, when they were begun, the towns in a circle; the reads of one component only", function()
	resetMap()
	eq(world.townMap(), nil, "no such system: nil, not an error")
	townSystem()
	addBuilding(500, 100, 50, 0, 40, 99000)
	addBuilding(510, 120, 50, 2, 10, 0)
	addBuilding(520, 900, 50, 1, 10, 70000); map[520][CT.TOWN_BUILDING].town = 78
	addBuilding(530, 140, 50, 1, 10, 98000)
	addBuilding(540, 150, 50, 1, 10, "x")
	addBuilding(550, 160, 50, 1, 10, 999999)
	local m, n = world.townMap()
	eq(n, 2); truthy(m["77"] and m["78"])
	local counts, r = countReads(function() return world.scanBuilt(m["77"], 98000, 100000) end)
	eq(r.n, 5); eq(r.read, 4, "0 is a time read, a text is not"); eq(r.newest, 99000, "not one ahead of now")
	eq(#r.hits, 3); eq(r.hits[1][1], 530, "the earliest first"); eq(r.hits[2][1], 500)
	eq(counts.TOWN_BUILDING, 5)
	for k in pairs(counts) do eq(k, "TOWN_BUILDING") end
	r = world.scanBuilt({ 510 }, 98000, 100000)
	eq(r.newest, nil, "a 0 tells no turn"); eq(r.read, 1)
	eq(world.scanBuilt({}, 0, 1).n, 0)
	eq(world.scanBuilt(nil, 0, 1).n, nil, "a list that cannot be gone through is not an empty town")
	local set, count, known = world.townsIn(100, 50, 100)
	truthy(set["77"] and not set["78"]); eq(count, 5); eq(known, 5)
	for _, c in pairs(map) do if c[CT.TOWN_BUILDING] then c[CT.TOWN_BUILDING].town = nil end end
	set, count, known = world.townsIn(100, 50, 100)
	eq(next(set), nil); eq(count, 5); eq(known, 0)
	eq(world.builtAt(500), 99000); eq(world.builtAt(540), nil)
	eq(select(2, world.builtAt(12345)), "gone"); eq(select(2, world.builtAt(501)), "gone", "no town building")
	-- one building whose read raises: the others are read all the same
	local get = api.engine.getComponent
	api.engine.getComponent = function(e, ct)
		if e == 510 then error("bad entity") end
		return get(e, ct)
	end
	local ok, err = pcall(function()
		r = world.scanBuilt({ 500, 510, 530 }, 0, 100000)
		eq(r.n, 3); eq(r.read, 2); eq(#r.hits, 2)
		eq(select(2, world.builtAt(510)), "unreadable")
	end)
	api.engine.getComponent = get
	-- the circle cannot be listed: nil, not "no town"
	local find = api.engine.util.octree.findEntitiesInCircle
	api.engine.util.octree.findEntitiesInCircle = function() error("no") end
	eq(world.townsIn(100, 50, 100), nil)
	api.engine.util.octree.findEntitiesInCircle = find
	api.engine.system.townBuildingSystem = nil
	if not ok then error(err, 0) end
end)

test("world: the watch's read names the sites it could not read", function()
	siteScene()
	local _, _, info = world.readSites(0, 0, 300, world.gameTime())
	eq(#info.unread, 1); eq(info.unread[1], 520, "a site with no box")
end)

test("game: listMs and readMs time the listing and the reads, together within ms", function()
	local game = require(P .. "game.lua")
	local zones = require(P .. "zones.lua")
	local input = require(P .. "input.lua")
	-- a clock that moves only where the work is: 1000 us per listing,
	-- 10 us per component read, 500 us per removal (outside both)
	local us, lists, reads = 0, 0, 0
	local w2 = watchWorld(function() return us end)
	fourScene()
	local find, get = api.engine.util.octree.findEntitiesInCircle, api.engine.getComponent
	api.engine.util.octree.findEntitiesInCircle = function(...)
		us, lists = us + 1000, lists + 1
		return find(...)
	end
	api.engine.getComponent = function(...)
		us, reads = us + 10, reads + 1
		return get(...)
	end
	w2.removeBuilding = function() us = us + 500; return true end
	addBuilding(720, 3100, 50, 0, 10, 1000)
	local s = zones.newState()
	zones.addN(s, input.rect({ 50, 0 }, { 200, 100 }))
	zones.addN(s, input.rect({ 3050, 0 }, { 3200, 100 }))
	local ok, err = pcall(function()
		-- zone 1 (a site removed), zone 2, zone 1 again
		for look = 1, 3 do
			local now = world.gameTime()
			lists, reads = 0, 0
			s.t = s.t + 1
			game.watch(s, w2, now)
			local st = s.watchStat
			truthy(lists > 0 and reads > 0, "work done")
			truthy(math.abs(st.listMs - lists) < 1e-9, "list: " .. tostring(st.listMs))
			truthy(math.abs(st.readMs - reads * 0.01) < 1e-9, "read: " .. tostring(st.readMs))
			truthy(st.listMs + st.readMs <= st.ms + 1e-9, "within ms")
			if look == 1 then truthy(st.ms > st.listMs + st.readMs, "the removal outside both") end
		end
	end)
	api.engine.util.octree.findEntitiesInCircle, api.engine.getComponent = find, get
	if not ok then error(err, 0) end
end)

test("game: the slow log names the list and read times", function()
	local game = require(P .. "game.lua")
	local zones = require(P .. "zones.lua")
	local input = require(P .. "input.lua")
	local w2, logs = watchWorld()
	fourScene()
	local s = zones.newState()
	zones.addN(s, input.rect({ 50, 0 }, { 200, 100 }))
	-- a clock that makes every watch slow
	local t = 0
	w2.micros = function() t = t + 30000; return t end
	game.watch(s, w2, world.gameTime())
	-- the removal's own line, then the slow one
	eq(#logs, 2)
	truthy(logs[1]:find("^%[EasyZoning%] removal sent: entity %d+ at %(") and logs[1]:find("state ", 1, true), logs[1])
	table.remove(logs, 1)
	truthy(logs[1]:find("^%[EasyZoning%] watch slow: [%d.]+ ms, 1 zones of 1, 4 buildings, 1 sites, 1 sent"), logs[1])
	truthy(logs[1]:find("list [%d.]+ ms, read [%d.]+ ms$"), logs[1])
end)

test("world: micros reads api.type.Clock in microseconds; nil without it", function()
	local t = 5000
	api.type.Clock = { new = function() return { getTime = function() t = t + 250; return t end } end }
	package.loaded[P .. "world.lua"] = nil
	local w2 = require(P .. "world.lua")
	eq(w2.micros(), 5250); eq(w2.micros(), 5500)
	api.type.Clock = nil
	package.loaded[P .. "world.lua"] = nil
	w2 = require(P .. "world.lua")
	eq(w2.micros(), nil)
	package.loaded[P .. "world.lua"] = world
end)

test("world: the clock reads GAME_TIME; nil when it cannot", function()
	resetMap()
	map[WORLD][CT.GAME_TIME] = { gameTime = 123000, gameTime0 = 122800, updateCount = 615 }
	local c = world.clock()
	eq(c.gameTime, 123000); eq(c.gameTime0, 122800); eq(c.updateCount, 615)
	-- fields that are not numbers are left out, a game time that is not one is no clock
	map[WORLD][CT.GAME_TIME] = { gameTime = 5, gameTime0 = "x" }
	c = world.clock(); eq(c.gameTime, 5); eq(c.gameTime0, nil); eq(c.updateCount, nil)
	map[WORLD][CT.GAME_TIME] = { gameTime = 0 / 0 }
	eq(world.clock(), nil); eq(world.gameTime(), nil)
	map[WORLD][CT.GAME_TIME] = nil
	eq(world.clock(), nil); eq(world.gameTime(), nil, "nil, not 0: 0 would make every building new")
	-- with no game time, no building is taken for a site
	addBuilding(500, 100, 50, 0, 40, 99000)
	eq(world.readBuilding(500, world.gameTime()).site, false)
end)

test("world: removal and rebuild are sent; tram lanes kept or refused", function()
	resetMap()
	local tramLanes = { { transportModes = { [5] = true } } }
	addCross(tramLanes)
	eq(world.blockerId(), 42)
	addBuilding(500, 100, 50, 0, 40, 99000)
	truthy(world.removeBuilding(world.readBuilding(500, 0)))
	eq(sentCmds[1].p.remove, 500); eq(sentCmds[1].flags[1], false)
	-- the rebuild copies the old lanes (the template dropped the tram)
	nextSegments = function() return { { comp = { laneConfigs = {}, edgeDecorations = { { 9, true }, { 42, false } } } } } end
	local ok, why = world.rebuildStreet(2001, true, false, 42, world.tramModes())
	eq(ok, true); eq(why, "sent")
	local seg = sentCmds[2].p.proposal.addedSegments[1].comp
	eq(seg.laneConfigs, tramLanes)
	eq(#seg.edgeDecorations, 2); eq(seg.edgeDecorations[1][1], 9); eq(seg.edgeDecorations[2][1], 42)
	eq(seg.edgeDecorations[2][2], true)
	-- two pieces: refused
	nextSegments = function() return { { comp = { laneConfigs = {} } }, { comp = { laneConfigs = {} } } } end
	eq(select(2, world.rebuildStreet(2001, true, false, 42, world.tramModes())), "split")
	-- the copy does not take: refused
	local stuck = setmetatable({}, { __index = function(_, k) if k == "laneConfigs" then return {} end end,
		__newindex = function() end })
	nextSegments = function() return { { comp = stuck } } end
	eq(select(2, world.rebuildStreet(2001, true, false, 42, world.tramModes())), "tram_lost")
	eq(#sentCmds, 2, "nothing more sent")
	-- an edge that is gone
	eq(select(2, world.rebuildStreet(9999, true, false, 42, {})), "gone")
	eq(world.readStreet(9999, 42), nil)
end)

test("world: readStreet sees its own blocker and others; the stub does not crash on bad input", function()
	resetMap(); addCross()
	map[2001][CT.BASE_EDGE].edgeDecorations = { { 42, true }, { 7, false } }
	local st = world.readStreet(2001, 42)
	eq(st.hasL, true); eq(st.hasR, false); eq(st.others, 1); eq(st.busy, false)
	eq(st.n0, 1000); eq(st.a[1], 0); eq(st.b[1], 400)
	eq(world.exists(nil), false); eq(world.exists(-3), false)
	eq(world.nodeXY(123456), nil)
	eq(world.comp(1, "NO_SUCH_TYPE"), nil)
	truthy(world.setZone("k", { { 0, 0 }, { 1, 0 }, { 1, 1 } }, { 1, 0, 0, 0.35 }))
	eq(zonesSet.k.color[4], 0.35)
	world.removeZone("k"); eq(zonesSet.k, nil)
	eq(#world.tramModes(), 4)
end)


test("world: busy reads the track map it is given; a set it cannot read is unreadable, not busy", function()
	resetMap(); addCross()
	local reads = 0
	local realMap = api.engine.system.streetSystem.getNode2TrackEdgeMap
	api.engine.system.streetSystem.getNode2TrackEdgeMap = function() reads = reads + 1; return {} end
	local tracks = world.trackMap()
	eq(reads, 1)
	local st = world.readStreet(2001, 42, tracks)
	eq(reads, 1, "the map passed in is used"); eq(st.busy, false); eq(st.unreadable, nil)
	-- a node with tracks, as a table and as a userdata with a length
	local withLen = newproxy(true); getmetatable(withLen).__len = function() return 2 end
	eq(world.busy(world.readEdge(2001), { [1000] = { 7 } }), true)
	eq(world.busy(world.readEdge(2001), { [1000] = withLen }), true)
	-- a userdata next() and # do not take: unreadable
	local opaque = newproxy(true)
	getmetatable(opaque).__len = function() error("no length") end
	eq(world.busy(world.readEdge(2001), { [1000] = opaque }), nil)
	st = world.readStreet(2001, 42, { [1000] = opaque })
	eq(st.busy, false); eq(st.unreadable, true)
	eq(world.nonEmpty(nil), false); eq(world.nonEmpty({}), false); eq(world.nonEmpty({ 1 }), true)
	eq(world.nonEmpty(opaque), nil)
	-- the map cannot be read at all: unreadable
	api.engine.system.streetSystem.getNode2TrackEdgeMap = function() error("gone") end
	eq(world.trackMap(), nil)
	eq(world.readStreet(2001, 42, nil).unreadable, true)
	api.engine.system.streetSystem.getNode2TrackEdgeMap = realMap
end)
------------------------------------------------------------------------
-- the game script's entry points
------------------------------------------------------------------------

-- the state object the engine passes (state:get / set and subscriptions)
local function newState()
	local st = { v = nil, subs = {} }
	function st:get() return self.v end
	function st:set(v) self.v = v end
	function st:hasEventSubscriptions() return #self.subs > 0 end
	function st:subscribeToNoEvents() self.subs = {} end
	function st:subscribeToEvent(name) self.subs[#self.subs + 1] = name end
	return st
end

-- loads a content file, recording the globals it creates
local function loadContent(rel)
	local created = {}
	local env = setmetatable({}, {
		__index = _G,
		__newindex = function(t, k, v) created[#created + 1] = k; rawset(t, k, v) end,
	})
	local chunk = assert(loadfile(root .. "/content/" .. rel))
	setfenv(chunk, env)
	local ret = chunk()
	return env, created, ret
end

test("script: subscribes, adds, rebuilds and logs a dump; no guiUpdate (the window draws)", function()
	resetMap(); addCross()
	local env, created = loadContent("game_mechanics/easy_zoning/zoning.script.lua")
	eq(#created, 1); eq(created[1], "data")
	local fns = env.data()
	local gs = loadContent("game_mechanics/easy_zoning/zoning.gs.lua").data()
	eq(gs.updateScript.fileName, "zoning.script@update")
	-- the zones are drawn by the window only while it is open
	eq(gs.guiUpdateScript, nil); eq(fns.guiUpdate, nil)
	local state = newState()
	fns.update(nil, state, 0)
	eq(#state.subs, 12); truthy(state.v)
	-- one town building in each quadrant: R, C, I, R by capacity
	addBuilding(500, 100, 100, 0, 40, 1000)
	addBuilding(510, -100, 100, 1, 30, 1000)
	addBuilding(520, -100, -100, 2, 20, 1000)
	addBuilding(530, 100, -100, 0, 10, 1000)
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.add", { node = 1000, radius = 300, seq = 1 })
	eq(state.v.last.ok, true); eq(state.v.last.seq, 1)
	local before = #state.v.zones
	eq(before, 3, "R, C and I")
	-- an N zone off the auto group, beside the east street: its left side
	-- faces the zone
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.addN", { p1 = { 330, 10 }, p2 = { 390, 80 }, clear = true })
	eq(state.v.last.kind, "N")
	eq(#state.v.zones, before + 1)
	local n = #sentCmds
	-- the look puts it on the waiting list; the rebuild goes from there on
	-- the next update (rebuilds go only from the list)
	fns.update(nil, state, 1)
	eq(#sentCmds, n, "only listed on the first update"); eq(next(state.v.wait) ~= nil, true, "the street waits")
	fns.update(nil, state, 1)
	truthy(#sentCmds > n, "a rebuild was sent")
	eq(state.v.stats.rebuilt, 1)
	-- a building being built in the N zone is removed. The watch takes one
	-- of WATCH_CYCLE groups of the four zones per look, so the N zone's turn
	-- comes within that many looks, not on the first one
	local game = require("hummer_easy_zoning::/easy_zoning/game.lua")
	addBuilding(600, 360, 40, 1, 10, 100000)
	n = #sentCmds
	for _ = 1, game.WATCH_CYCLE do
		state.v.nextWatch = 0
		fns.update(nil, state, 1)
		if state.v.stats.removed > 0 then break end
	end
	eq(state.v.stats.removed, 1)
	-- an unknown event leaves the state; bad param does not raise
	local rev = state.v.revision
	fns.handleEvent(nil, state, "", 0, "other", {})
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.move", nil)
	eq(state.v.revision, rev)
	-- the dump goes to print as one line
	local printed = {}
	local realPrint = print
	env.print = function(l) printed[#printed + 1] = l end
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.e2e.dump", {})
	env.print = nil
	print = realPrint
	eq(#printed, 1); truthy(printed[1]:find("^%[EasyZoning%] dump"))
end)

-- the names of game.EVENTS, sorted, as one string
local function eventNames()
	local names = {}
	for _, name in pairs(require(P .. "game.lua").EVENTS) do names[#names + 1] = name end
	table.sort(names)
	return names
end
local function sortedSubs(state)
	local out = {}
	for i, name in ipairs(state.subs) do out[i] = name end
	table.sort(out)
	return table.concat(out, ",")
end
-- counts the calls that change the subscriptions
local function countSubCalls(state)
	local calls = { n = 0 }
	for _, k in ipairs({ "subscribeToNoEvents", "subscribeToEvent" }) do
		local real = state[k]
		state[k] = function(...) calls.n = calls.n + 1; return real(...) end
	end
	return calls
end

test("script: the subscriptions end as EVENTS, each once, from an old set, a full one or none; then no call", function()
	local names = eventNames()
	local want = table.concat(names, ",")
	-- a save from before the last event was added: all but one
	local old = {}
	for _, name in ipairs(names) do
		if name ~= "hummer_easy_zoning.addDrawn" then old[#old + 1] = name end
	end
	eq(#old, #names - 1)
	local full = {}
	for i, name in ipairs(names) do full[i] = name end
	for tag, subs in pairs({ old = old, full = full, none = {} }) do
		resetMap(); addCross()
		local a = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
		local b = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
		local state = newState()
		state.subs = subs
		local calls = countSubCalls(state)
		a.update(nil, state, 0)
		eq(sortedSubs(state), want, tag)
		truthy(calls.n > 0, tag .. ": registered")
		-- done once: not again, neither here nor in another Lua state
		calls.n = 0
		a.update(nil, state, 1); b.update(nil, state, 1); b.update(nil, state, 0)
		eq(calls.n, 0, tag .. ": nothing called again")
		-- an event does not register either
		b.handleEvent(nil, state, "", 0, "hummer_easy_zoning.remove", { id = 99 })
		eq(calls.n, 0, tag)
	end
	-- the mark says done, the engine has none: registered again
	resetMap(); addCross()
	local fns = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = newState()
	fns.update(nil, state, 0)
	state.subs = {}
	fns.update(nil, state, 0)
	eq(sortedSubs(state), want, "none left in the engine")
end)

test("script: a registration that raises leaves the watch and the save of that update alone and is tried again", function()
	for _, bad in ipairs({ "subscribeToNoEvents", "subscribeToEvent" }) do
		resetMap(); addCross()
		local env = loadContent("game_mechanics/easy_zoning/zoning.script.lua")
		local fns = env.data()
		env.print = function() end
		local state = newState()
		state.subs = { "hummer_easy_zoning.add" }
		local real = state[bad]
		state[bad] = function() error("not now") end
		fns.update(nil, state, 0)
		fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.addN", { p1 = { 330, 10 }, p2 = { 390, 80 } })
		addBuilding(600, 360, 40, 1, 10, 100000)
		local saveN = state.v.saveN
		fns.update(nil, state, 1)
		eq(state.v.stats.removed, 1, bad .. ": the watch went on")
		eq(state.v.saveN, saveN + 1, bad .. ": saved")
		truthy(state.v.diag.errors > 0, bad .. ": counted")
		-- works again: the next update registers
		state[bad] = real
		fns.update(nil, state, 1)
		eq(sortedSubs(state), table.concat(eventNames(), ","), bad)
	end
	-- no way to clear and nothing registered: registered straight away
	resetMap(); addCross()
	local fns = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = newState()
	state.subscribeToNoEvents = nil
	fns.update(nil, state, 0)
	eq(sortedSubs(state), table.concat(eventNames(), ","))
end)

-- get and set copy the table: the cache must know the copy by saveN
local function copyState()
	local function copy(v)
		if type(v) ~= "table" then return v end
		local out = {}
		for k, x in pairs(v) do out[k] = copy(x) end
		return out
	end
	local st = newState()
	st.sets = 0
	function st:get() return copy(self.v) end
	function st:set(v) self.sets = self.sets + 1; self.v = copy(v) end
	return st
end

test("script: the state is saved on every update, and the clock goes on with it", function()
	resetMap(); addCross()
	local fns = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = copyState()
	fns.update(nil, state, 0)
	eq(state.sets, 1, "saved while paused, as the towns script does")
	-- nothing else to do: each frame is saved all the same, for the clocks
	-- (in the game what is not set is taken back by the next update)
	-- the game time moves 1 s a frame, as dt does
	for _ = 1, 20 do
		local g = map[WORLD][CT.GAME_TIME]
		g.gameTime = g.gameTime + 1000
		fns.update(nil, state, 1)
	end
	eq(state.sets, 21, "an idle frame is saved")
	eq(state.v.t, 120, "the clock saved: gameTime 120000 ms")
	-- an event saves, with the clock the frames moved on
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.add", { node = 1000, radius = 300, seq = 1 })
	eq(state.sets, 22); eq(state.v.t, 120, "the clock kept between the frames: gameTime 120000 ms")
	eq(state.v.clock.src, "gameTime"); eq(state.v.clock.dtSum, 20)
	-- an N zone beside the east street: the rebuild on the next frame is saved
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.addN", { p1 = { 100, 10 }, p2 = { 300, 80 }, clear = true })
	local sets = state.sets
	fns.update(nil, state, 1)
	eq(state.sets, sets + 1, "the waiting list is saved"); eq(next(state.v.wait) ~= nil, true)
	fns.update(nil, state, 1)
	eq(state.sets, sets + 2, "the rebuild is saved"); eq(state.v.stats.rebuilt, 1)
	-- another game's state (a load): read again, not the cached one
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	local other = zones.newState()
	other.t = 500
	state.v = other
	fns.update(nil, state, 0)
	eq(state.v.t, 500); eq(#state.v.zones, 0)
end)

-- get gives t back a little off (a float conversion): the cache must still
-- know the state as its own, or every frame reads the old t again
test("script: a state read back with t a little off is still the cached one; the dt clock goes on", function()
	resetMap(); addCross()
	map[WORLD][CT.GAME_TIME] = nil -- the dt path: s.t is the sum of dt
	local fns = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = copyState()
	local get = state.get
	function state:get()
		local v = get(self)
		if type(v) == "table" and type(v.t) == "number" then v.t = v.t + 1e-7 end
		return v
	end
	fns.update(nil, state, 0)
	for _ = 1, 20 do fns.update(nil, state, 1) end
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.add", { node = 1000, radius = 300, seq = 1 })
	truthy(math.abs(state.v.t - 20) < 1e-3, "the dt clock went on: " .. tostring(state.v.t))
	eq(state.v.clock.dtSum, 20)
	truthy(type(state.v.saveN) == "number", "the save counter is saved")
end)

test("script: an error inside is logged once, not raised", function()
	local env = loadContent("game_mechanics/easy_zoning/zoning.script.lua")
	local fns = env.data()
	local printed = {}
	env.print = function(l) printed[#printed + 1] = l end
	local bad = { get = function() error("boom") end }
	fns.update(nil, bad, 1)
	fns.update(nil, bad, 1)
	eq(#printed, 1); truthy(printed[1]:find("boom"))
end)

-- the diagnostic counts (s.diag): what the e2e reads to tell apart why t
-- stays 0 (no dt > 0, the cache missing, an error); not used by the logic
test("script: diag counts dt by kind, the cache, events, errors and ticks, and is saved in s.diag", function()
	resetMap(); addCross()
	local env = loadContent("game_mechanics/easy_zoning/zoning.script.lua")
	local fns = env.data()
	env.print = function() end
	local state = newState()
	fns.update(nil, state, 0)
	for _ = 1, 3 do
		local g = map[WORLD][CT.GAME_TIME]
		g.gameTime = g.gameTime + 1000
		fns.update(nil, state, 0.5)
	end
	fns.update(nil, state, -1)
	fns.update(nil, state, "x")
	fns.handleEvent(nil, state, "", 0, "other", {})
	fns.update(nil, state, 0)
	local d = state.v.diag
	truthy(type(d) == "table", "s.diag written on save")
	eq(d.updPos, 3); eq(d.updZero, 2); eq(d.updNeg, 1); eq(d.updNonNum, 1); eq(d.nonNumType, "string")
	eq(d.dtLastPos, 0.5); eq(d.dtFirst, 0); eq(d.dtLast, 0)
	eq(d.ticks, 3); eq(d.tickT, 103); eq(d.tickDtSum, 1.5)
	eq(d.events, 1); eq(d.errors, 0); eq(d.lastError, nil)
	-- one table: every get is the table set, so the first read loads and the rest are the same
	eq(d.curReread, 1); eq(d.curHit, 0); eq(d.curSame, 7); eq(d.rereadRunMax, 1); eq(d.rereadRun, 0)
	eq(d.rereadRawType, "nil"); eq(d.saves, 7)
	-- a copy, not the counts themselves: a later save does not change it
	fns.update(nil, state, 0)
	eq(d.updZero, 2); eq(state.v.diag.updZero, 3)
	-- the diag does not decide anything: t and the clock as without it
	eq(state.v.t, 103); eq(state.v.clock.src, "gameTime")
	-- a NaN dt is counted apart, its value written as a string
	fns.update(nil, state, 0 / 0)
	eq(state.v.diag.updNaN, 1); eq(type(state.v.diag.dtLast), "string")
	-- an error caught by guarded is counted and its message kept
	local fail = true
	local get = state.get
	function state:get()
		if fail then fail = false; error("boom") end
		return get(self)
	end
	fns.update(nil, state, 1)
	fns.update(nil, state, 0)
	eq(state.v.diag.errors, 1); truthy(state.v.diag.lastError:find("boom"))
end)

-- the game runs the game script in more than one Lua state, each with its
-- own module variables: s.diag is the copy of the state that saved last,
-- and its id tells which one
test("script: diag is per Lua state: two loads count apart and their ids differ", function()
	resetMap(); addCross()
	local a = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local b = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = newState()
	a.update(nil, state, 0)
	local idA = state.v.diag.id
	truthy(type(idA) == "string" and idA ~= "", "an id")
	b.update(nil, state, 1)
	b.update(nil, state, 1)
	b.handleEvent(nil, state, "", 0, "OnCargoLoaded", {})
	b.handleEvent(nil, state, "", 0, "hummer_easy_zoning.remove", { id = 99 })
	b.update(nil, state, 0)
	local d = state.v.diag
	truthy(d.id ~= idA, "another id")
	eq(d.updPos, 2); eq(d.updZero, 1); eq(d.events, 2); eq(d.eventsOwn, 1)
	-- b found a state it did not load: its first read is a reread
	eq(d.curReread, 1); eq(d.rereadRawType, "table"); eq(d.rereadRawVersion, state.v.version)
	a.update(nil, state, 0)
	eq(state.v.diag.id, idA); eq(state.v.diag.updPos, 0); eq(state.v.diag.updZero, 2)
end)

-- the game runs update in many Lua states in turn (build 40464), each with
-- its own module variables: a removal one state sent must not be sent again
-- by the next within RESEND_AFTER, so the record is in the saved state
test("script: a removal sent by one Lua state is not sent again by another within RESEND_AFTER", function()
	resetMap(); addCross()
	local game = require("hummer_easy_zoning::/easy_zoning/game.lua")
	local a = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local b = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = copyState()
	local g = map[WORLD][CT.GAME_TIME]
	a.update(nil, state, 0)
	-- an N zone that clears, off the streets' sides, and a building being
	-- built in it (its age is under NEW_BUILDING_AGE all along)
	a.handleEvent(nil, state, "", 0, "hummer_easy_zoning.addN", { p1 = { 330, 10 }, p2 = { 390, 80 }, clear = true })
	addBuilding(600, 360, 40, 1, 10, g.gameTime + game.RESEND_AFTER * 1000)
	local function tick(fns)
		g.gameTime = g.gameTime + 1000
		fns.update(nil, state, 1)
	end
	tick(a)
	eq(state.v.stats.removed, 1, "state A sends the removal")
	-- the building is still there: one second later state B looks
	for i = 1, game.RESEND_AFTER - 1 do
		tick(i % 2 == 1 and b or a)
		eq(state.v.stats.removed, 1, "not sent again " .. i .. " s later")
	end
	tick(b)
	eq(state.v.stats.removed, 2, "sent again RESEND_AFTER s later")
end)

-- the whole way with world.lua: a wrong use finished before the town's look
-- goes, by whichever Lua state updates then, and what stood before stays
test("script: town by town through world.lua, with and without SCAFFOLD, two Lua states in turn", function()
	for _, scaffold in ipairs({ false, true }) do
		resetMap(); addCross(); townSystem()
		CT.SCAFFOLD = scaffold and 9 or nil
		local ok, err = pcall(function()
			local a = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
			local b = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
			local state = copyState()
			local g, k = map[WORLD][CT.GAME_TIME], 0
			local function run(sec)
				for _ = 1, sec * 5 do
					g.gameTime = g.gameTime + 200
					k = k + 1;
					(k % 2 == 0 and a or b).update(nil, state, 0.2)
				end
			end
			addBuilding(500, 100, 100, 0, 40, 48000)
			addBuilding(510, 110, 100, 1, 40, 60000)
			a.update(nil, state, 0)
			a.handleEvent(nil, state, "", 0, "hummer_easy_zoning.addDrawn",
				{ use = "R", poly = { { 50, 50 }, { 250, 50 }, { 250, 250 }, { 50, 250 } } })
			run(10)
			eq(state.v.watchRun.mode, "town"); eq(state.v.watchRun.why, nil)
			-- begun and finished between two looks: no scaffold, its age (told
			-- without SCAFFOLD) past NEW_BUILDING_AGE when it is looked at
			addBuilding(520, 120, 100, 1, 40, g.gameTime)
			local n = #sentCmds
			for _ = 1, 40 do
				run(1)
				if #sentCmds > n then break end
			end
			eq(#sentCmds, n + 1); eq(sentCmds[n + 1].p.remove, 520)
			map[520] = nil
			run(60)
			eq(#sentCmds, n + 1, "nothing else goes"); eq(state.v.stats.removed, 1)
			eq(state.v.diag.errors, 0, tostring(state.v.diag.lastError))
			eq(next(state.v.pending), nil)
		end)
		CT.SCAFFOLD, api.engine.system.townBuildingSystem = nil, nil
		if not ok then error(err, 0) end
	end
end)

test("script: the time of the saves is in the watch's sums, whichever Lua state saved", function()
	resetMap(); addCross()
	local us = 0
	api.type.Clock = { new = function() return { getTime = function() us = us + 500; return us end } end }
	package.loaded[P .. "world.lua"] = nil
	local ok, err = pcall(function()
		local a = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
		local b = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
		local state = copyState()
		for i = 1, 10 do (i % 2 == 0 and a or b).update(nil, state, 0) end
		-- a save is timed after it is made: each Lua state's last one is
		-- added by its next
		local r = state.v.watchSum.save
		eq(r.n, 8); eq(r.ms, 4); eq(r.max, 0.5)
	end)
	api.type.Clock = nil
	package.loaded[P .. "world.lua"] = world
	if not ok then error(err, 0) end
end)

test("script: diag with a copying get counts the hits on saveN, not rereads", function()
	resetMap(); addCross()
	local fns = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = copyState()
	fns.update(nil, state, 0)
	for _ = 1, 4 do fns.update(nil, state, 1) end
	fns.update(nil, state, 0)
	local d = state.v.diag
	eq(d.curReread, 1); eq(d.curHit, 5); eq(d.curSame, 0); eq(d.ticks, 4)
end)

-- a get that gives the set before the last one: current() misses on every
-- other frame and reads the older state again. The diag must show it
-- (rereads counted, the run of them, the saveN read and expected). Since
-- every update saves, the reread state is only one frame old and t,
-- read from gameTime, is saved as it is; the dt sum loses the frames read
-- again (not the game's case: the e2e of 2026-12-18 saw get give the same
-- table, see the test below)
test("script: diag with a get one set behind: the rereads are counted and t still moves on", function()
	resetMap(); addCross()
	local fns = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = copyState()
	local function copy(x)
		if type(x) ~= "table" then return x end
		local out = {}
		for k, y in pairs(x) do out[k] = copy(y) end
		return out
	end
	-- a game loaded from a save: its saveN is not 1, so a fresh state's
	-- saveN cannot meet it by chance
	local loaded = require("hummer_easy_zoning::/easy_zoning/zones.lua").newState()
	loaded.saveN = 5
	state.v, state.last = copy(loaded), copy(loaded)
	-- get gives the value set before the last one (the loaded one at first)
	function state:get() return copy(self.v) end
	function state:set(v)
		self.sets = self.sets + 1
		self.v = self.last
		self.last = copy(v)
	end
	fns.update(nil, state, 0)
	for _ = 1, 5 do
		local g = map[WORLD][CT.GAME_TIME]
		g.gameTime = g.gameTime + 1000
		fns.update(nil, state, 1)
	end
	fns.update(nil, state, 0)
	local d = state.last.diag
	eq(d.updPos, 5); eq(d.ticks, 5)
	eq(d.curReread, 4, "every other update reads again"); eq(d.curHit, 3); eq(d.curSame, 0)
	eq(d.rereadRunMax, 2, "the first two in a row"); eq(d.rereadRun, 0)
	-- the last reread saw a saveN other than the one saved last
	eq(d.rereadRawType, "table"); eq(d.rereadRawSaveN, 7); eq(d.rereadSavedN, 8)
	eq(d.rereadRawRev, 0); eq(d.rereadSavedRev, 0); eq(d.rereadRawT, 103)
	eq(d.tickT, 105); eq(d.saves, 7)
	eq(state.last.t, 105, "t moves on: every update saved")
	eq(state.last.clock.dtSum, 3, "the dt sum loses the frames read again")
end)

-- the state as the game keeps it ([計測, build 40464]): get
-- gives the same table every time, but filled again from the last set, so
-- a change that was not set is gone by the next update (13 ticks in one
-- Lua state, each right after it with clock.dtSum 0.2)
local function revertingState()
	local function copy(v)
		if type(v) ~= "table" then return v end
		local out = {}
		for k, x in pairs(v) do out[k] = copy(x) end
		return out
	end
	local st = newState()
	st.sets = 0
	function st:get()
		if self.saved == nil then return nil end
		self.tbl = self.tbl or {}
		for k in pairs(self.tbl) do self.tbl[k] = nil end
		for k, x in pairs(copy(self.saved)) do self.tbl[k] = x end
		return self.tbl
	end
	function st:set(v) self.sets = self.sets + 1; self.saved = copy(v) end
	return st
end

-- the clocks moved on by a tick must be saved by that tick, or the
-- next get takes them back and the pause saves t 0
test("script: with a get that drops what was not set, every tick is saved and t, dtSum, nextWatch move on", function()
	resetMap(); addCross()
	local game = require("hummer_easy_zoning::/easy_zoning/game.lua")
	local fns = loadContent("game_mechanics/easy_zoning/zoning.script.lua").data()
	local state = revertingState()
	-- a game loaded from a save, as in the e2e: the state read then is the
	-- table get gives from there on
	state.saved = require("hummer_easy_zoning::/easy_zoning/zones.lua").newState()
	state.saved.saveN = 8
	fns.update(nil, state, 0)
	fns.handleEvent(nil, state, "", 0, "hummer_easy_zoning.addN", { p1 = { 100, 10 }, p2 = { 300, 80 }, seq = 1 })
	eq(#state.saved.zones, 1)
	local sets = state.sets
	for _ = 1, 5 do
		local g = map[WORLD][CT.GAME_TIME]
		g.gameTime = g.gameTime + 1000
		fns.update(nil, state, 1)
	end
	local tickSets = state.sets - sets
	fns.update(nil, state, 0)
	local v = state.saved
	eq(v.t, 105, "t saved: gameTime 105000 ms")
	eq(v.clock.src, "gameTime"); eq(v.clock.dtSum, 5)
	eq(v.nextWatch, 105 + game.WATCH_INTERVAL)
	truthy(type(v.nextSweep) == "number", "nextSweep saved")
	-- the same table every time, as measured: the cache is not what failed
	eq(tickSets, 5, "every tick saved")
	eq(v.diag.curReread, 1); eq(v.diag.curHit, 0); eq(v.diag.curSame, 7); eq(v.diag.ticks, 5)
end)

------------------------------------------------------------------------
-- the window (gui/easy_zoning/layer.script.lua) on a made-up react
------------------------------------------------------------------------

test("layer: without the game's GUI modules data() logs and gives an empty table", function()
	local env = loadContent("gui/easy_zoning/layer.script.lua")
	local printed = {}
	env.print = function(l) printed[#printed + 1] = l end
	local d = env.data()
	eq(type(d), "table"); eq(d.LayerButton, nil)
	eq(#printed, 1); truthy(printed[1]:find("could not start"))
end)

-- a react whose recipes are their functions and whose hooks record what
-- they were given; builtin parts are tables tagged with their name
local function fakeReact()
	local R = { timers = {}, mounts = {}, unmounts = {}, events = {}, fired = {}, inputs = {}, steps = {} }
	local function state(v)
		local s = { v = v }
		function s:old() return self.v end
		function s:set(x) self.v = x end
		return s
	end
	-- the game's react makes a part only while a recipe's function runs
	-- (react.lua 301 asserts callingRecipeCtx, builtin.lua 29 [ソース,
	-- 40464]); R.rendering counts the recipe functions running, and a part
	-- made with none errors, so a part made in a timer, a click or the
	-- probe's bridge fails here as it does in the game
	R.rendering = 0
	local function asRecipe(f)
		local function done(ok, ...)
			R.rendering = R.rendering - 1
			if not ok then error((...), 0) end
			return ...
		end
		return function(...)
			R.rendering = R.rendering + 1
			return done(pcall(f, ...))
		end
	end
	R.asRecipe = asRecipe
	-- R.recipes[recipe]: how each recipe was registered (name, how, base),
	-- so a test can see which kind of recipe addWindow was given (a
	-- RegisterRecipe Window in addWindow crashed TF3, a wrapper did not)
	R.recipes = {}
	local function registered(r, name, how, base)
		R.recipes[r] = { name = name, how = how, base = base }
		return r
	end
	local react = {
		RegisterRecipe = function(name, f) return registered(asRecipe(f), name, "recipe") end,
		RegisterWrapperRecipe = function(name, base, f) return registered(asRecipe(f), name, "wrapper", base) end,
		RegisterPluginRecipe = function(ext, name, f) R.ext = ext; return registered(asRecipe(f), name, "plugin") end,
		-- R.sticky (a table) keeps the states over renders in call order, as
		-- the game's react keeps a mounted recipe's; G.render starts the count
		useState = function(v)
			if not R.sticky then return state(v) end
			R.stickyN = (R.stickyN or 0) + 1
			R.sticky[R.stickyN] = R.sticky[R.stickyN] or state(v)
			return R.sticky[R.stickyN]
		end,
		useInputAction = function(name, h) R.inputs[name] = h end,
		iaHandler = function(f) return f end,
		onMount = function(f) R.mounts[#R.mounts + 1] = f end,
		onUnmount = function(f) R.unmounts[#R.unmounts + 1] = f end,
		onStepTimer = function(f, dt) R.timers[#R.timers + 1] = f end,
		onStep = function(f) R.steps[#R.steps + 1] = f end,
		enqueueJoin = function(f) f() end,
		onEvent = function(name, f) R.events[name] = f end,
		fireEvent = function(_, name, v) R.fired[#R.fired + 1] = { name, v } end,
		-- of the part being made, so only in a recipe (react.lua's own check)
		setMouseTransparent = function(v)
			if R.rendering == 0 then error("setMouseTransparent outside a recipe's function", 2) end
			R.transparent = v
		end,
	}
	-- a ToggleButton as vanilla's (builtin.lua 748-767 [ソース, 40464]):
	-- it shows `value or` its own state (0 is true in Lua, so a value given
	-- wins), and a press sends onValueChange the other value, then keeps
	-- that as its own state. The game keeps the state per mounted part;
	-- here per picture, as the panel is built again and the parts are new
	R.toggleOwn = {}
	local function toggleState(t)
		local key = (t.content and t.content.path) or "?"
		function t.shown()
			local v = t.value
			if v == nil then v = R.toggleOwn[key] or 0 end
			return v
		end
		function t.press()
			local nv = t.shown() == 1 and 0 or 1
			if t.onValueChange then t.onValueChange(nv) end
			R.toggleOwn[key] = nv
		end
	end
	-- one function per part, so builtin.Window == builtin.Window (a base
	-- given to RegisterWrapperRecipe can be compared)
	local parts = {}
	local builtin = setmetatable({ type = { Orientation = { Horizontal = "H", Vertical = "V" },
		ImageViewScaling = { AutoFit = "AUTOFIT" } } }, {
		__index = function(_, k)
			parts[k] = parts[k] or function(t)
				if R.rendering == 0 then error("builtin." .. k .. " made outside a recipe's function", 2) end
				t.kind = k
				if k == "ToggleButton" then toggleState(t) end
				-- R.frozen: the part as the game hands it back, a node id
				-- (react.lua 350/375 [ソース, 40464]),
				-- here a table that raises on a field set after it is made:
				-- 69da422's tooltip set so stopped the window opening.
				-- The proxy is empty to pairs / next: walk parts unfrozen
				if R.frozen then
					return setmetatable({}, { __index = t, __newindex = function(_, f)
						error("." .. tostring(f) .. " set on a made " .. k, 2)
					end })
				end
				return t
			end
			return parts[k]
		end,
	})
	R.builtin = builtin
	R.toolStack = { pushed = 0, popped = 0 }
	-- addWindow / removeWindow recorded; open[key] is the window shown
	-- (live[key]: the windows of that key shown, as builtin.lua's
	-- addWindow keeps them: the same recipe and key replace the params in
	-- place, another recipe is one more window)
	R.wapi = { added = {}, removed = {}, open = {}, live = {} }
	R.wapi.addWindow = function(r, key, params)
		if R.wapiFail then error("addWindow failed") end
		R.wapi.added[#R.wapi.added + 1] = { key = key, params = params, recipe = R.recipes[r] }
		local was = R.wapi.open[key]
		if not (was and was.r == r) then R.wapi.live[key] = (R.wapi.live[key] or 0) + 1 end
		R.wapi.open[key] = { r = r, params = params }
	end
	R.wapi.removeWindow = function(r, key)
		R.wapi.removed[#R.wapi.removed + 1] = key
		R.wapi.open[key] = nil
		R.wapi.live[key] = 0
	end
	local mods = {
		["::/gui/main/react.lua"] = react,
		["::/gui/main/builtin.lua"] = builtin,
		["::/gui/main/tool_react_util.tl"] = { registerToolWithWindow = function(_, _, w) R.window = w; return "TOOL" end },
		["::/gui/main/main_mod_button_area.tl"] = { MainModButtonAreaExtension = "EXT" },
		["::/gui/main/game_react_globals.tl"] = {
			getDefaultToolStackApi = function()
				return {
					push = function(t)
						R.toolStack.pushed = R.toolStack.pushed + 1; R.toolStack.tool = t
						if R.onPush then R.onPush() end
					end,
					pop = function() R.toolStack.popped = R.toolStack.popped + 1 end,
				}
			end,
			getDefaultWindowContainer = function() return 1 end,
			-- the window api the zone window opens in: R.noWapi none, R.wapiFail
			-- an addWindow that raises
			getDefaultWindowApi = function()
				if R.noWapi then return nil end
				return R.wapi
			end,
			getDefaultToolStack = function() return 2 end,
			getDefaultRendererComponent = function() return 3 end,
		},
		["::/gui/main/gui_react_util.tl"] = { makeHorizontalSpacer = function() return { kind = "spacer" } end },
		-- the legend's wrapper raises: a window wrapped in it did not open
		-- ([計測, 40464]); the (i) hint (content_card.tl
		-- 488) as a tagged table
		["::/gui/layers/layer_react_util.tl"] = {
			LayerLegendWrapper = function() error("LayerLegendWrapper used: a window wrapped in it does not open", 2) end,
		},
		["::/gui/main/content_card.tl"] = {
			makeInfoHint = function(t, withIcon)
				return { kind = "InfoHint", icon = withIcon, layout = { kind = "BoxLayout",
					children = { { kind = "TextView", text = t } } } }
			end,
		},
	}
	return R, function(path) return assert(mods[path], path) end
end

-- the first TextView text under a part (a button's label)
local function firstText(t)
	if type(t) ~= "table" then return nil end
	if t.kind == "TextView" then return t.text end
	for _, c in ipairs(t.children or {}) do
		local x = firstText(c)
		if x then return x end
	end
	return firstText(t.content) or firstText(t.layout)
end

-- every TextView text and every Button under a tree. A ToggleButton is a
-- button named by its tooltip; each of a ToggleButtonGroup's buttons is
-- one, named by its text, whose onClick does what builtin.lua 825's
-- click does: the selected one again gives -1 when deselectAllowed
local function collect(t, out)
	out = out or { texts = {}, buttons = {} }
	if type(t) ~= "table" then return out end
	if t.kind == "TextView" then out.texts[#out.texts + 1] = t.text end
	if t.kind == "Button" then
		out.buttons[#out.buttons + 1] = t
		t.label = firstText(t.content)
	end
	if t.kind == "ToggleButton" then
		out.buttons[#out.buttons + 1] = t
		t.label = (t.meta and t.meta.tooltip) or (t.content and t.content.meta and t.content.meta.tooltip)
		t.onClick = function() t.press() end
	end
	if t.kind == "ToggleButtonGroup" then
		for i, b in ipairs(t.buttons) do
			out.buttons[#out.buttons + 1] = {
				kind = "GroupButton", group = t, index = i, label = firstText(b.content),
				onClick = function()
					if t.selected == i and t.deselectAllowed then
						t.onValueChange(-1, 0)
					else
						t.onValueChange(i, 1)
					end
				end,
			}
			collect(b.content, out)
		end
	end
	for _, c in ipairs(t.children or {}) do collect(c, out) end
	if t.content then collect(t.content, out) end
	if t.layout then collect(t.layout, out) end
	return out
end
local function buttonOf(tree, label)
	for _, b in ipairs(collect(tree).buttons) do if b.label == label then return b end end
	error("no button " .. label)
end
local function hasText(tree, pat)
	for _, s in ipairs(collect(tree).texts) do if tostring(s):find(pat) then return true end end
	return false
end

-- The window's game and GUI readers, made up, for the layer tests: the
-- cross with a building of each use around node 1000, so a junction zone
-- is made there; town 7 everywhere unless G.noTown; the ids visible in
-- G.visible and the layer tags open in G.subj (isVisibleRecursive,
-- collectSubjectStates); a clock that moves on; the GUI save data in
-- G.saved (the e2e mailbox). One pixel is one metre, the terrain at z 0.
local LAYER_PROTO = "hummer_easy_zoning::/gui/easy_zoning/e2e_proto.lua"
local PV = "hummer_easy_zoning_edit_pv_"
local ZONE_WINDOW = "hummer_easy_zoning.zone.window"
local function layerSetup()
	resetMap(); addCross()
	addBuilding(500, 100, 100, 0, 40, 1000)
	addBuilding(510, -100, 100, 1, 30, 1000)
	addBuilding(520, -100, -100, 2, 20, 1000)
	addBuilding(530, 100, -100, 0, 10, 1000)
	local G = { visible = {}, subj = {}, saved = {}, townName = "Oakham", printed = {}, seq = 0, closed = 0 }
	api.engine.util.town = { getClosestTown = function(v) G.townAsked = v; return G.noTown and -1 or 7 end }
	api.engine.util.getEntityName = function(e) return e == 7 and G.townName or nil end
	api.engine.system.gameScriptSystem = {
		getEntityForGameScript = function(name)
			if name == "hummer_easy_zoning::/game_mechanics/easy_zoning/zoning.gs" then return 900 end
			return -1
		end,
	}
	map[900] = { [CT.GAME_SCRIPT] = setmetatable({}, { __index = function(_, k) if k == "state" then return G.gs end end }) }
	api.cmd.makeScriptingSendEventCmd = function(src, mod, name, param) return { event = name, param = param } end
	api.type.Vec3f = { new = function(x, y, z) return { x = x, y = y, z = z } end }
	local t = 0
	api.type.Clock = { new = function() return { getTime = function() t = t + 1000; return t end } end }
	api.gui.camera = {
		screen2World = function(v) return v end,
		traceToTerrain = function(near) return { x = near.x, y = near.y, z = 0 } end,
		-- the camera's angle (radians) the rectangle turns with:
		-- G.camW, nil by default (axis-aligned); G.camErr makes it raise
		getCameraData = function()
			if G.camErr then error("no camera data") end
			return { w = G.camW }
		end,
	}
	api.gui.mouse = { Event = { Type = { Pressed = 1, Released = 2, Moved = 3, Clicked = 4, DoubleClicked = 5 } } }
	api.gui.game = {
		getGuiSaveData = function(k) return G.saved[k] end,
		setGuiSaveData = function(k, v) G.saved[k] = v end,
	}
	api.gui.byId = { isVisibleRecursive = function(id) return G.visible[id] == true end }
	api.gui.contextHelper = { collectSubjectStates = function() return G.subj end }
	-- a water far below the ground: one that cannot be read is logged
	CT.TERRAIN = 9
	map[WORLD] = map[WORLD] or {}
	map[WORLD][CT.TERRAIN] = { waterLevel = -1000 }
	local R, ug = fakeReact()
	G.R = R
	local env = loadContent("gui/easy_zoning/layer.script.lua")
	env.ug_require = ug
	env.print = function(l) G.printed[#G.printed + 1] = l end
	-- one text with a field, to see the size the window shows
	env._ = function(k)
		if k == "EZ_SIZE" then return "{r} m" end
		if k == "EZ_ZONE_TITLE" then return "Zone {id}" end
		if G.words and G.words[k] then return G.words[k] end
		return k
	end
	-- the game's push clears the stack first, which pops the layer tool:
	-- the layer window goes
	R.onPush = function() G.visible["menu.layers.window"] = nil; G.subj = {} end
	G.d = env.data()
	eq(#G.printed, 0, G.printed[1])
	G.tree = G.d.LayerButton()
	-- the button's mounts (a new game or a load)
	G.buttonMounts = { unpack(R.mounts) }
	-- the GUI modules the script requires, to change one in a test
	G.ug = ug
	-- the action fn is run by the game as a part of the tool's tree, as
	-- vanilla's (layer_pollution.tl 202) make their parts in it
	G.payload = { setActionFn = function(f, key) G.action, G.actionKey = R.asRecipe(f), key end }
	-- the window as the tool stack would render it
	function G.render()
		R.stickyN = 0
		local w = R.window({ payload = G.payload, onClose = function() G.closed = G.closed + 1 end })
		eq(w.kind, "Window"); eq(w.title, "EZ_TITLE")
		G.w = w
		return w.content
	end
	-- the panel's steps (each render registers its onStep again: the last)
	function G.step(n) for _ = 1, n or 1 do R.steps[#R.steps]() end end
	-- what was fired under name, in order (a nil param as false, so the
	-- close of the ridge, which has none, is counted)
	function G.fired(name)
		local out = {}
		for _, f in ipairs(R.fired) do
			if f[1] == name then
				if f[2] == nil then out[#out + 1] = false else out[#out + 1] = f[2] end
			end
		end
		return out
	end
	-- the zone window shown (the fake window api's), nil when none
	function G.zw() return R.wapi.open[ZONE_WINDOW] end
	-- its recipe run on its params, as the window container would; its
	-- IA_MENU_BACK is kept in G.zwBack, the panel's left in R.inputs
	function G.zwRender()
		local e = assert(G.zw(), "no zone window")
		local keep = R.inputs.IA_MENU_BACK
		local w = e.r(e.params)
		G.zwBack = R.inputs.IA_MENU_BACK
		R.inputs.IA_MENU_BACK = keep
		return w
	end
	-- the ui view as the bridge writes it, nothing run before it (G.ask's
	-- ops go through the bridge's refresh, a sync of its own): a request
	-- the check refuses still writes the view
	function G.peek()
		local proto = require(LAYER_PROTO)
		G.ask("peek")
		return G.saved[proto.REP_KEY].ui
	end
	-- one request through the e2e mailbox, as the probe writes it: its report
	function G.ask(op, args)
		local proto = require(LAYER_PROTO)
		G.seq = G.seq + 1
		G.saved[proto.REQ_KEY] = { { seq = G.seq, op = op, args = args or {}, wall = os.time() } }
		require("hummer_easy_zoning::/gui/easy_zoning/e2e_bridge.lua").poll()
		return assert(proto.findReport(G.saved[proto.REP_KEY], G.seq), "no report for " .. op)
	end
	return G
end

local function layerTeardown()
	api.gui.camera, api.gui.mouse, api.gui.game, api.engine.system.gameScriptSystem = nil, nil, nil, nil
	api.gui.byId, api.gui.contextHelper, api.type.Clock = nil, nil, nil
	api.gui.inputAction = nil
	if api.util then api.util.getKeyName = nil end
	api.engine.util.town, api.engine.util.getEntityName = nil, nil
	map[900] = nil
	CT.TERRAIN, api.engine.terrain = nil, nil
end

-- the window open with its keys: G.down = { ctrl =, shift = } as the game
-- would read them, G.reads counts the readings. ask runs an op and draws
-- the window again; tip is the note among the action's parts, its recipe run
local function keyScene()
	local G = layerSetup()
	G.down, G.reads, G.keyNames = {}, 0, {}
	G.words = { EZ_TIP_ROTATE = "{key}: rot", EZ_TIP_SWAP = "{key}: swp", EZ_HINT_SIZE = "size {rotate} {swap}" }
	api.gui.inputAction = { modifierOnlyActionIsActive = function(id)
		G.reads = G.reads + 1
		if G.keyErr then error("no such reading") end
		if id == "IA_SECONDARY_MODE" then return G.down.ctrl == true end
		if id == "IA_PRECISION_MODE" then return G.down.shift == true end
		error("another key: " .. tostring(id))
	end }
	api.util = api.util or {}
	api.util.getKeyName = function(id) return G.keyNames[id] end
	G.tree.children[1].onValueChange(1)
	G.render()
	for _, f in ipairs(G.R.mounts) do f() end
	function G.op(op, args)
		local rep = G.ask(op, args)
		eq(rep.error, nil, op)
		G.panel = G.render()
		return rep
	end
	-- steps with the keys as given, then the window drawn again
	function G.keys(ctrl, shift, n)
		G.down = { ctrl = ctrl, shift = shift }
		G.step(n or 1)
		G.panel = G.render()
	end
	function G.size(r)
		G.op("pick", { x = 0, y = 0 }); G.op("size", { x = r or 150, y = 0 })
	end
	function G.tip()
		local found
		for _, k in ipairs(G.action().children) do
			if k.kind == "ActionTooltip" then eq(found, nil, "one note"); found = k end
		end
		if not found then return nil end
		G.R.transparent = nil
		local box = found.recipe(found.param)
		eq(G.R.transparent, true, "the mouse goes through")
		eq(box.children[1].meta.mouseTransparent, true)
		eq(box.children[1].meta.class, "font-scale-tooltip, default-tooltip-configuration")
		return box.children[1].text, found.recipe
	end
	-- the preview zones on the map, one string
	function G.map()
		local out = {}
		for k, z in pairs(zonesSet) do
			if k:sub(1, #PV) == PV and k:sub(#PV + 1, #PV + 1) == "z" then
				out[#out + 1] = k .. require("hummer_easy_zoning::/easy_zoning/game.lua").encode({ z.pts, z.color })
			end
		end
		table.sort(out)
		return table.concat(out, "|")
	end
	return G
end

test("layer keys: Ctrl turns and Shift swaps what the map shows, once per press; what is sent is what was shown", function()
	local G = keyScene()
	G.size()
	G.keys(false, false)
	local first = G.map(); truthy(#first > 0)
	G.keys(true, false)
	local turned = G.map(); truthy(turned ~= first, "drawn again on the step")
	G.keys(true, false, 30)
	eq(G.map(), turned, "held: once")
	G.keys(false, false); G.keys(false, true)
	local swapped = G.map(); truthy(swapped ~= turned and swapped ~= first)
	G.keys(false, false); G.keys(false, true)
	eq(G.map(), turned, "swapped back")
	G.keys(false, false)
	for _ = 1, 3 do G.keys(true, false); G.keys(false, false) end
	eq(G.map(), first, "four turns come back")
	G.keys(true, false); G.keys(false, false)
	local option = G.peek().option; truthy(option)
	G.op("confirm")
	local ev = sentCmds[#sentCmds]
	eq(ev.event, "hummer_easy_zoning.add"); eq(ev.param.option, option)
	-- the next one starts from the buildings' way again
	G.size(); G.keys(false, false)
	eq(G.map(), first); eq(G.peek().option, nil)
	layerTeardown()
end)

test("layer keys: none read outside size; a key held on the way in counts only after it is let go; cancel forgets", function()
	local G = keyScene()
	G.keys(true, true, 12); eq(G.reads, 0, "idle")
	G.op("pick", { x = 0, y = 0 }); G.keys(true, true, 12); eq(G.reads, 0, "pick")
	G.op("size", { x = 150, y = 0 })
	local first = G.map()
	G.keys(true, true, 5); truthy(G.reads > 0); eq(G.map(), first, "held on the way in")
	G.keys(false, true); G.keys(true, true); truthy(G.map() ~= first, "let go and pressed")
	G.op("cancel")
	local n = G.reads
	G.keys(false, false, 12); eq(G.reads, n, "read after cancel")
	G.size(); G.keys(false, false)
	eq(G.map(), first); eq(G.peek().option, nil)
	G.op("confirm")
	eq(sentCmds[#sentCmds].param.option, nil, "no key: nothing named")
	n = G.reads
	G.keys(true, true, 12); eq(G.reads, n, "read after the confirm")
	layerTeardown()
end)

test("layer keys: a key's change draws the window again by itself, without the mouse; a step without one does not", function()
	local G = keyScene()
	-- the panel's rev kept over the renders, its sets counted
	local sets = 0
	G.R.sticky = {}
	G.render()
	-- the window's class is kept beside it, a text
	local rev
	for _, st in pairs(G.R.sticky) do
		if type(st:old()) == "number" then eq(rev, nil, "one number"); rev = st end
	end
	local set = rev.set
	rev.set = function(self, v) sets = sets + 1; return set(self, v) end
	G.size(); G.keys(false, false)
	for _, key in ipairs({ "ctrl", "shift" }) do
		sets = 0
		G.down = {}; G.step(5); eq(sets, 0, key .. ": nothing changed")
		G.down = { [key] = true }; G.step(1); eq(sets, 1, key .. " pressed")
		G.step(5); eq(sets, 1, key .. " held")
	end
	layerTeardown()
end)

test("layer keys: outside size a step queues no reading of the keys", function()
	local G = keyScene()
	local react = G.ug("::/gui/main/react.lua")
	local join, queued = react.enqueueJoin, 0
	local ok, err = pcall(function()
		react.enqueueJoin = function(f, key)
			if key == "HummerEasyZoning:keys" then queued = queued + 1 end
			return join(f, key)
		end
		local function steps(what, want)
			queued = 0; G.keys(true, false, 12); eq(queued, want, what)
		end
		steps("idle", 0)
		G.op("pick", { x = 0, y = 0 }); steps("pick", 0)
		G.op("size", { x = 150, y = 0 }); steps("size", 12)
		G.op("cancel"); steps("cancel", 0)
		G.size(); G.op("confirm"); steps("confirm", 0)
	end)
	react.enqueueJoin = join
	layerTeardown()
	if not ok then error(err, 0) end
end)

test("layer keys: the note stands beside the mouse only in size, and is gone after confirm, cancel and close", function()
	local G = keyScene()
	eq(G.tip(), nil); G.op("pick", { x = 0, y = 0 }); eq(G.tip(), nil, "pick")
	local plainKey = G.actionKey
	G.op("size", { x = 150, y = 0 })
	eq(G.tip(), nil, "not before the keys were read once")
	G.keys(false, false)
	local text, recipe = G.tip()
	eq(text, "Ctrl: rot\nShift: swp"); truthy(G.actionKey ~= plainKey, "the action is made again")
	truthy(hasText(G.panel, "^size Ctrl Shift$"), "the hint names them")
	eq(G.R.recipes[recipe].how, "recipe")
	local t = G.peek().keyTip
	eq(t.shown, true); eq(t.text, text); eq(t.readable, true)
	-- made again: the same recipe, so the note keeps its place
	G.keys(true, false); eq(select(2, G.tip()), recipe)
	G.op("confirm"); eq(G.tip(), nil, "confirm"); eq(G.actionKey, plainKey); eq(G.peek().keyTip.shown, false)
	G.size(); G.keys(false, false); truthy(G.tip())
	G.op("cancel"); eq(G.tip(), nil, "cancel")
	G.size(); G.keys(false, false); truthy(G.tip())
	for _, f in ipairs(G.R.unmounts) do f() end
	eq(G.peek().keyTip.shown, false, "close")
	layerTeardown()
end)

test("layer keys: the note shows over homes that do not merge and Ctrl leads out; none where a use is missing", function()
	local G = keyScene()
	local split = require("hummer_easy_zoning::/easy_zoning/split.lua")
	local real = split.mergeParcels
	local ok, err = pcall(function()
		split.mergeParcels = function() return nil, "gap" end
		G.size(); G.keys(false, false)
		eq(G.peek().why, "merge_failed"); truthy(G.tip(), "the way out is shown")
		-- the first way tried after it merges
		split.mergeParcels = real
		G.keys(true, false)
		eq(G.peek().why, nil); truthy(#G.map() > 0); truthy(G.tip())
		G.op("cancel"); G.op("cancel")
		-- no building at all there
		G.op("pick", { x = 3000, y = 3000 }); G.op("size", { x = 3100, y = 3000 })
		G.keys(false, false)
		eq(G.peek().mode, "size"); eq(G.peek().why, "empty"); eq(G.tip(), nil)
		G.keys(true, true); eq(G.peek().option, nil); eq(G.tip(), nil)
	end)
	split.mergeParcels = real
	layerTeardown()
	if not ok then error(err, 0) end
end)

test("layer keys: a game without the reading, or one that errors or answers no boolean, has no note and no error; one line is logged", function()
	for _, how in ipairs({ "no table", "no function", "raises", "a number" }) do
		local G = keyScene()
		if how == "no table" then api.gui.inputAction = nil
		elseif how == "no function" then api.gui.inputAction = {}
		elseif how == "raises" then G.keyErr = true
		else api.gui.inputAction = { modifierOnlyActionIsActive = function() return 1 end } end
		G.size()
		local first = G.map(); truthy(#first > 0)
		G.keys(true, true); G.keys(false, false); G.keys(true, true, 20)
		eq(G.map(), first, how); eq(G.tip(), nil, how); eq(G.peek().keyTip.readable, false, how)
		eq(G.peek().option, nil, how)
		truthy(#G.printed <= 1, how .. ": " .. #G.printed .. " lines")
		G.op("confirm"); eq(sentCmds[#sentCmds].event, "hummer_easy_zoning.add"); eq(sentCmds[#sentCmds].param.option, nil)
		layerTeardown()
	end
end)

test("layer keys: one key that cannot be read turns the other off too: no change, no note", function()
	for _, bad in ipairs({ "IA_SECONDARY_MODE", "IA_PRECISION_MODE" }) do
		local G = keyScene()
		local read = api.gui.inputAction.modifierOnlyActionIsActive
		api.gui.inputAction.modifierOnlyActionIsActive = function(id)
			if id == bad then return nil end
			return read(id)
		end
		G.size(); G.keys(false, false)
		local first = G.map(); truthy(#first > 0)
		for _ = 1, 2 do
			G.keys(true, true); eq(G.map(), first, bad); G.keys(false, false)
		end
		eq(G.map(), first, bad); eq(G.tip(), nil, bad)
		eq(G.peek().keyTip.readable, false, bad); eq(G.peek().option, nil, bad)
		layerTeardown()
	end
end)

test("layer keys: the names are the player's own, read once a size; one that is no short line gives Ctrl and Shift", function()
	local G = keyScene()
	G.keyNames = { IA_SECONDARY_MODE = "Alt", IA_PRECISION_MODE = "Q" }
	G.size(); G.keys(false, false)
	eq(G.tip(), "Alt: rot\nQ: swp"); truthy(hasText(G.panel, "^size Alt Q$"))
	local key = G.actionKey
	for _, bad in ipairs({ "", "  ", "a\nb", ("x"):rep(25), 7, {} }) do
		G.keyNames = { IA_SECONDARY_MODE = bad, IA_PRECISION_MODE = bad }
		G.op("cancel"); G.size(); G.keys(false, false)
		eq(G.tip(), "Ctrl: rot\nShift: swp", tostring(bad)); truthy(G.actionKey ~= key)
	end
	api.util.getKeyName = nil
	G.op("cancel"); G.size(); G.keys(false, false)
	eq(G.tip(), "Ctrl: rot\nShift: swp")
	eq(#G.printed, 0, G.printed[1])
	layerTeardown()
end)

test("layer keys: the probe's rotate and swap do what the keys do, refused outside size", function()
	local G = keyScene()
	for _, op in ipairs({ "rotate", "swap" }) do
		local rep = G.ask(op); eq(rep.ok, false, op .. " refused while idle")
	end
	G.size(); G.keys(false, false)
	G.keys(true, false); local turned = G.map(); G.keys(false, false)
	G.keys(false, true); local both = G.map(); G.keys(false, false)
	G.op("cancel"); G.size(); G.keys(false, false)
	G.op("rotate"); eq(G.map(), turned)
	G.op("swap"); eq(G.map(), both)
	eq(G.peek().preview.chosen, true)
	layerTeardown()
end)

test("layer: the button opens the window; the junction tool, N, rows, a zone selected on the map", function()
	local G = layerSetup()
	local R = G.R
	eq(R.ext, "EXT")
	local toggle = G.tree.children[1]
	eq(toggle.kind, "ToggleButton"); eq(toggle.value, 0)
	eq(#R.timers, 2, "the bridge and the migration dialog look from the button")
	toggle.onValueChange(1)
	eq(R.toolStack.pushed, 1); eq(R.toolStack.tool, "TOOL")

	local panel = G.render()
	for _, f in ipairs(R.mounts) do f() end
	local active = G.fired("hummer_easy_zoning.active")
	eq(active[#active], true, "the button lights up")
	truthy(hasText(panel, "EZ_HINT_IDLE")); eq(hasText(panel, "EZ_NO_ZONES"), false, "no zone list")
	eq(hasText(panel, " m$"), false, "the size only in the junction tool")
	for _, b in ipairs(collect(panel).buttons) do
		truthy(b.label ~= "EZ_EDIT" and b.label ~= "+" and b.label ~= "-", "an old button: " .. tostring(b.label))
	end

	-- "Add at a junction": the zones follow the mouse, snapped to node 1000
	buttonOf(panel, "EZ_ADD_AUTO").onClick()
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_PICK")); truthy(hasText(panel, "^300 m$"))
	-- the size line: its class gives the 4 above the hint (layer.css.lua)
	do
		local sized
		-- a part of the padded box (the root's Component, its layout)
		for _, t in ipairs(panel.children[1].layout.children) do if t.text == "300 m" then sized = t end end
		truthy(sized, "the size line in the box")
		eq(sized.meta.class, "font-scale-body, hummer-easy-zoning-size", "the size line's gap")
	end
	local sel = G.action().children[1]
	local T = api.gui.mouse.Event.Type
	local function click(x, y)
		sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = x, y = y })
		local took = sel.onProcessMouseEvent({ type = T.Released, button = 0, x = x, y = y })
		sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = x, y = y })
		return took
	end
	eq(sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 3, y = 4 }), false, "a Moved is the game's")
	eq(G.ask("view").result.ui.why, nil, "a made preview has no refusal")
	for k = 1, 3 do truthy(zonesSet[PV .. "z" .. k], "the preview's zone " .. k) end
	eq(zonesSet[PV .. "grey"], nil, "made: no grey square")
	-- a Moved on the same junction at the same size draws nothing again
	local setN = 0
	local setZone = api.gui.mission.setZone
	api.gui.mission.setZone = function(key, ...) setN = setN + 1; return setZone(key, ...) end
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 5, y = 2 })
	eq(setN, 0, "same junction, same size: no redraw")
	api.gui.mission.setZone = setZone
	local n = #sentCmds
	-- the press is left to the game, so a drag still moves the camera; a
	-- release far from the press is that drag, not a click
	eq(sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 3, y = 4 }), false, "the camera keeps the press")
	eq(sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 30, y = 4 }), false)
	eq(sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 30, y = 4 }), false)
	eq(sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 30, y = 4 }), false, "a Clicked the tool did not take is the game's")
	eq(#sentCmds, n, "a camera drag sends nothing")
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_PICK"), "still picking a junction")
	-- PASS_PRESS false (the build before): the press is claimed, no click yet
	local ctl = require("hummer_easy_zoning::/gui/easy_zoning/controller.lua")
	ctl.PASS_PRESS = false
	local claimed = sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 3, y = 4 })
	ctl.PASS_PRESS = true
	eq(claimed, true, "PASS_PRESS false claims the press")
	eq(#sentCmds, n, "a press alone sends nothing")
	-- off the terrain (no point): PASS_PRESS false still claims it, as the build before did
	local trace = api.gui.camera.traceToTerrain
	api.gui.camera.traceToTerrain = function() return nil end
	ctl.PASS_PRESS = false
	claimed = sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 3, y = 4 })
	ctl.PASS_PRESS = true
	local passed = sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 3, y = 4 })
	api.gui.camera.traceToTerrain = trace
	eq(claimed, true, "PASS_PRESS false claims a press off the terrain")
	eq(passed, false, "PASS_PRESS true leaves it to the game")
	-- the click on the junction sets the centre: the tool's click, and the
	-- game's Clicked that follows is taken too (no tree or building
	-- selected under it); nothing is sent yet
	eq(sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 3, y = 4 }), false)
	truthy(sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 4, y = 4 }), "a click is the tool's")
	eq(sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 4, y = 4 }), true, "its Clicked is taken")
	eq(sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 4, y = 4 }), false, "only once")
	eq(#sentCmds, n, "the centre set, nothing sent")
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_SIZE"))
	-- the mouse sets R: 250 m away is R 250; the second click adds
	eq(sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 250, y = 0 }), false)
	panel = G.render(); truthy(hasText(panel, "^250 m$"), "the size follows the mouse")
	truthy(zonesSet[PV .. "z1"], "the zones at the new size")
	truthy(click(250, 0), "the second click is the tool's")
	eq(#sentCmds, n + 1)
	local ev = sentCmds[#sentCmds]
	eq(ev.event, "hummer_easy_zoning.add"); eq(ev.param.node, 1000); eq(ev.param.radius, 250)
	truthy(ev.param.seq)
	eq(ev.param.town, 7, "the junction's town"); eq(G.townAsked.x, 0); eq(G.townAsked.y, 0); eq(G.townAsked.z, 0)
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_IDLE"), "back to idle")
	for k in pairs(zonesSet) do truthy(not k:find("_pv_"), "a preview mark left: " .. k) end
	-- the game refuses: the revision stays, the answer comes by seq; the
	-- text with the town's name, without it when the name cannot be read
	G.gs = { revision = 1, zones = {}, last = { ok = false, why = "town_has_zone", town = 7, seq = ev.param.seq } }
	R.timers[#R.timers]()
	panel = G.render(); truthy(hasText(panel, "^EZ_WHY_TOWN_HAS_ZONE$"))
	-- the reason's and the waiting line's classes give their gaps
	-- (layer.css.lua): the reason 8 below the hint, the waiting line 4
	-- below the reason, as one pair of short state lines
	do
		local function line(p, want)
			-- a part of the padded box (the root's Component, its layout)
			for _, t in ipairs(p.children[1].layout.children) do if t.kind == "TextView" and t.text == want then return t end end
		end
		local why = line(panel, "EZ_WHY_TOWN_HAS_ZONE")
		truthy(why, "the reason in the box")
		eq(why.meta.class, "font-scale-body, negative, hummer-easy-zoning-why", "grows with the text size, the gap")
		eq(line(panel, "EZ_WAITING"), nil, "none waiting yet")
		G.gs.wait = { ["1-2"] = { key = "1-2" } }
		R.timers[#R.timers]()
		panel = G.render()
		truthy(hasText(panel, "^EZ_WHY_TOWN_HAS_ZONE$"), "the reason kept")
		local w = line(panel, "EZ_WAITING")
		truthy(w, "the waiting line in the box")
		eq(w.meta.class, "font-scale-annotation, hummer-easy-zoning-waiting-after-why", "4 below the reason")
		G.gs.wait = nil
		R.timers[#R.timers]()
		panel = G.render(); eq(hasText(panel, "EZ_WAITING"), false)
	end
	G.townName = nil
	panel = G.render(); truthy(hasText(panel, "EZ_WHY_TOWN_HAS_ZONE_ANON"))
	G.townName = "Oakham"
	-- a junction off every town adds a townless zone
	G.noTown = true
	buttonOf(panel, "EZ_ADD_AUTO").onClick()
	sel = G.action().children[1]
	n = #sentCmds
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 3, y = 4 })
	click(3, 4)
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 300, y = 0 })
	click(300, 0)
	eq(#sentCmds, n + 1); eq(sentCmds[#sentCmds].param.town, nil, "townless"); eq(sentCmds[#sentCmds].param.radius, 300)
	G.noTown = false
	-- town 7 has its zone now: the junction is refused as the mouse
	-- reaches it, no preview is made, and a click does not size it
	G.gs = { revision = 2, zones = { { id = 5, kind = "auto", node = 1000, radius = 300, town = 7,
		parcels = { { use = "R", poly = { { -300, -300 }, { -250, -300 }, { -250, -250 }, { -300, -250 } } } } } },
		last = { ok = true, seq = sentCmds[#sentCmds].param.seq } }
	R.timers[#R.timers]()
	buttonOf(G.render(), "EZ_ADD_AUTO").onClick()
	sel = G.action().children[1]
	n = #sentCmds
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 3, y = 4 })
	panel = G.render(); truthy(hasText(panel, "^EZ_WHY_TOWN_HAS_ZONE$"), "refused at once")
	eq(zonesSet[PV .. "z1"], nil, "a taken town is not built")
	truthy(click(3, 4))
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_PICK"), "not sized"); eq(#sentCmds, n, "nothing sent")
	-- a right-click leaves the junction tool
	sel.onProcessMouseEvent({ type = T.Pressed, button = 2, x = 3, y = 4 })
	truthy(sel.onProcessMouseEvent({ type = T.Clicked, button = 2, x = 3, y = 4 }))
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_IDLE"))

	-- the clear toggle beside Add N goes with the N zone
	eq(buttonOf(panel, "EZ_CLEAR").value, 0)
	buttonOf(panel, "EZ_CLEAR").onClick()
	panel = G.render(); eq(buttonOf(panel, "EZ_CLEAR").value, 1)
	buttonOf(panel, "EZ_USE_N").onClick()
	sel = G.action().children[1]
	-- a rectangle is one drag: press, move, release
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 700, y = 700 })
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 700, y = 700 })
	sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 700, y = 700 })
	eq(sentCmds[#sentCmds].event, "hummer_easy_zoning.addDrawn"); eq(sentCmds[#sentCmds].param.clear, true)
	eq(sentCmds[#sentCmds].param.use, "N"); eq(sentCmds[#sentCmds].param.shape, "rect")
	panel = G.render(); eq(buttonOf(panel, "EZ_CLEAR").value, 1) -- the toggle stays until turned off
	buttonOf(panel, "EZ_CLEAR").onClick()
	panel = G.render(); eq(buttonOf(panel, "EZ_CLEAR").value, 0)
	-- the use pressed again: back to idle
	buttonOf(panel, "EZ_USE_N").onClick()
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_IDLE"))
	ev = sentCmds[#sentCmds]
	-- no rows: two zones, no list, no Remove; the waiting count from
	-- the state's list, shown only while some wait
	G.gs = { revision = 9, zones = {
		{ id = 5, kind = "auto", node = 1000, radius = 300, town = 7,
			parcels = { { use = "R", poly = { { -300, -300 }, { -250, -300 }, { -250, -250 }, { -300, -250 } } } } },
		{ id = 6, kind = "N", clear = true, poly = { { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } } } },
		wait = { ["1-2"] = { key = "1-2" }, ["3-4"] = { key = "3-4" } },
		last = { ok = true, seq = ev.param.seq } }
	R.timers[#R.timers]()
	panel = G.render()
	eq(hasText(panel, "EZ_ROW"), false, "no row text"); eq(hasText(panel, "EZ_ZONES"), false, "no list title")
	eq(pcall(buttonOf, panel, "EZ_REMOVE"), false, "no Remove in the panel")
	truthy(hasText(panel, "EZ_WAITING"))
	-- no reason above it: the waiting line 8 below the hint (layer.css.lua)
	do
		local w
		for _, t in ipairs(panel.children[1].layout.children) do if t.text == "EZ_WAITING" then w = t end end
		truthy(w, "the waiting line in the box"); eq(hasText(panel, "EZ_WHY_"), false, "no reason")
		eq(w.meta.class, "font-scale-annotation, hummer-easy-zoning-waiting", "8 below the hint")
	end
	G.gs.wait = {}
	R.timers[#R.timers]()
	panel = G.render(); eq(hasText(panel, "EZ_WAITING"), false, "none waiting: no line")
	G.gs.wait = 5
	R.timers[#R.timers]()
	panel = G.render(); eq(hasText(panel, "EZ_WAITING"), false, "an unreadable list counts none")

	-- one N zone: a click off it is the map's, a click on it selects it
	G.gs = { revision = 2, zones = { { id = 1, kind = "N", poly = { { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } } } },
		last = { ok = true, seq = ev.param.seq } }
	R.timers[#R.timers]()
	panel = G.render(); eq(hasText(panel, "EZ_ROW"), false)
	sel = G.action().children[1]
	eq(click(500, 500), false, "off every zone: the map's")
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_IDLE"))
	eq(G.zw(), nil, "no zone window before a zone is selected")
	truthy(click(50, 30), "on the zone: the tool's")
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_EDIT"))
	-- the zone window beside it: the zone and its type
	truthy(G.zw(), "the zone window opens"); eq(G.zw().params.zone, 1); eq(G.zw().params.type, "EZ_USE_N")
	truthy(zonesSet["hummer_easy_zoning_edit_p1"], "the points are marked")
	-- the points in the selected zone's colour (N red, the selected alpha),
	-- not white (playtest 2026-12-21)
	local markGame = require(P .. "game.lua")
	local function isN(m, msg)
		truthy(m, msg)
		local N = markGame.COLORS.N
		eq(m.color[1], N[1], msg); eq(m.color[2], N[2], msg); eq(m.color[3], N[3], msg)
		eq(m.color[4], markGame.DRAG_ALPHA, msg)
	end
	isN(zonesSet["hummer_easy_zoning_edit_p1"], "a point in the zone's colour")
	-- a drag of the corner (100, 60) to (110, 70) sends move
	n = #sentCmds
	truthy(sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 101, y = 61 }), "a press on a point is claimed")
	-- a Moved of the drag sets again only the moving marks (the parcel
	-- holding the point and the grabbed square), not the other points
	local removedN = #zonesRemoved
	setN = 0
	api.gui.mission.setZone = function(key, ...) setN = setN + 1; return setZone(key, ...) end
	-- (108, 68): out of the click's reach of the press, within it nothing moves
	truthy(sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 108, y = 68 }))
	truthy(sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 110, y = 70 }))
	eq(setN, 4, "two marks a move")
	for k = removedN + 1, #zonesRemoved do
		truthy(not zonesRemoved[k]:find("_p%d+$"), "a point mark redrawn: " .. zonesRemoved[k])
	end
	truthy(zonesSet["hummer_easy_zoning_edit_p1"], "the points stay")
	-- the grabbed square of the Moved path (drawDrag), in the same colour
	isN(zonesSet["hummer_easy_zoning_edit_g"], "the grabbed square in the zone's colour")
	-- the drag's shape is the zone itself in its colour (N red, the
	-- selected alpha), not a white shape over it (playtest 2026-12-21)
	eq(zonesSet["hummer_easy_zoning_edit_d1"], nil, "no white draft over the zone")
	local d1 = zonesSet["hummer_easy_zoning_1"]
	truthy(d1, "the draft is drawn as the zone")
	local hasNew = false
	for _, q in ipairs(d1.pts) do if q.x == 110 and q.y == 70 then hasNew = true end end
	truthy(hasNew, "the draft follows the mouse")
	local game = require(P .. "game.lua")
	local N = game.COLORS.N
	eq(d1.color[1], N[1]); eq(d1.color[2], N[2]); eq(d1.color[3], N[3]); eq(d1.color[4], game.DRAG_ALPHA)
	api.gui.mission.setZone = setZone
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 110, y = 70 })
	eq(#sentCmds, n + 1); eq(sentCmds[n + 1].event, "hummer_easy_zoning.move")
	-- the drop puts the zone's own shape back (the game's answer redraws it)
	d1 = zonesSet["hummer_easy_zoning_1"]
	truthy(d1, "the zone is still drawn")
	-- still selected: the selected look, which is the drag's alpha
	eq(d1.color[4], game.DRAG_ALPHA, "back to the selected zone's look")
	for _, q in ipairs(d1.pts) do truthy(not (q.x == 110 and q.y == 70), "the old shape until the answer") end
	eq(sentCmds[n + 1].param.p[1], 110); eq(sentCmds[n + 1].param.snap, true)
	-- a right-click on a point of the rectangle sends delPoint
	n = #sentCmds
	truthy(sel.onProcessMouseEvent({ type = T.Pressed, button = 2, x = 0, y = 0 }))
	sel.onProcessMouseEvent({ type = T.Clicked, button = 2, x = 0, y = 0 })
	eq(#sentCmds, n + 1); eq(sentCmds[n + 1].event, "hummer_easy_zoning.delPoint")
	-- the zone is a triangle now: one point fewer is refused before sending
	G.gs = { revision = 3, zones = { { id = 1, kind = "N", poly = { { 0, 60 }, { 100, 0 }, { 100, 60 } } } },
		last = { ok = true, seq = sentCmds[n + 1].param.seq } }
	R.timers[#R.timers]()
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_EDIT"), "still editing the same zone")
	n = #sentCmds
	sel.onProcessMouseEvent({ type = T.Pressed, button = 2, x = 0, y = 60 })
	truthy(sel.onProcessMouseEvent({ type = T.Clicked, button = 2, x = 0, y = 60 }))
	eq(#sentCmds, n)
	panel = G.render(); truthy(hasText(panel, "EZ_WHY_TOO_FEW"))
	-- an Esc in the step of the right-click is that press's back: folded
	R.inputs.IA_MENU_BACK()
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_EDIT"), "the same press's back is folded")
	-- a later Esc leaves edit, the next one (a step later) closes
	G.step(2)
	R.inputs.IA_MENU_BACK()
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_IDLE")); eq(G.closed, 0)
	eq(G.zw(), nil, "leaving edit closes the zone window")
	G.step(2)
	R.inputs.IA_MENU_BACK(); eq(G.closed, 1)
	-- idle: the mouse is the game's
	eq(sel.onProcessMouseEvent({ type = T.Pressed, button = 2, x = 0, y = 0 }), false)
	-- Remove is the zone window's now, not the panel's
	eq(pcall(buttonOf, panel, "EZ_REMOVE"), false, "no Remove in the panel")
	-- closing clears the marks and puts the button out
	R.unmounts[#R.unmounts]()
	active = G.fired("hummer_easy_zoning.active")
	eq(active[#active], false)
	for k in pairs(zonesSet) do
		truthy(not k:find("^hummer_easy_zoning_edit"), "a mark left: " .. k)
	end
	-- a broken mouse event is logged, not raised
	eq(sel.onProcessMouseEvent(nil), false)
	truthy(G.printed[#G.printed]:find("mouse handler raised"))
	layerTeardown()
end)

-- the layer bar in ConstructionMenuAssist while the
-- window is visible, the towns layer opened beside it once, the open
-- layer's colours under the tool, the layer before back on close; none of
-- it while the construction menu is visible. The probe's preview and
-- layer.open through the mailbox (10.6), and the zones drawn only while
-- the window is open.
test("layer: the layer bar while the window is open; the probe's preview and layer.open; none under the construction menu", function()
	local G = layerSetup()
	local R = G.R
	local ASSIST, OPEN, CLOSE = "constructionMenuActive", "openLayerRidge", "closeLayerRidge"
	local WIN, TOWNS = "hummer_easy_zoning.window", "menu.layers.towns"
	G.gs = { revision = 1, zones = { { id = 1, kind = "N", poly = { { 400, 400 }, { 500, 400 }, { 500, 460 }, { 400, 460 } } } },
		last = {} }
	-- the probe's preview works with the window closed and changes nothing
	local r = G.ask("preview", { x = 3, y = 4 })
	eq(r.ok, true, r.error)
	local pv = r.result.preview
	eq(pv.node, 1000); eq(pv.radius, 300, "the default size"); eq(#pv.parts, 3); eq(pv.why, nil)
	eq(pv.center[1], 0); eq(pv.center[2], 0)
	truthy(type(pv.parts[1].use) == "string" and #pv.parts[1].poly >= 3, "the parts as plain polygons")
	eq(r.result.ui, nil, "a read: no view in the result")
	r = G.ask("preview", { x = 3, y = 4, r = 250 })
	eq(r.result.preview.radius, 250)
	r = G.ask("preview", {})
	eq(r.ok, false); truthy(r.error:find("preview needs x and y"))
	eq(G.saved[require(LAYER_PROTO).REP_KEY].ui.mode, "idle", "the window's state left alone")
	eq(G.saved[require(LAYER_PROTO).REP_KEY].ui.preview, nil)

	-- the window mounts before it is visible: no assist, no layer yet;
	-- the zones are drawn
	G.render()
	R.mounts[#R.mounts]()
	eq(#G.fired(ASSIST), 0, "not visible: no assist"); eq(#G.fired(OPEN), 0)
	truthy(zonesSet["hummer_easy_zoning_1"], "the zone drawn on open")
	eq(G.ask("view").result.ui.drawn, 1)
	-- visible, no layer open: assist on and the towns layer, looked at
	-- every 5 steps and sent once
	G.visible[WIN] = true
	G.step(4); eq(#G.fired(ASSIST), 0, "not before the 5th step")
	G.step(1)
	local a = G.fired(ASSIST)
	eq(#a, 1); eq(a[1].active, true)
	local o = G.fired(OPEN)
	eq(#o, 1); eq(o[1].layer, "menu.layers.townsButton"); eq(o[1].stack, true)
	G.step(10)
	eq(#G.fired(ASSIST), 1, "assist sent once"); eq(#G.fired(OPEN), 1, "the towns layer opened once")
	-- the towns layer window shows: the probe reads it
	G.visible["menu.layers.window"] = true
	G.subj = { [TOWNS] = true }
	local lay = G.ask("view").result.ui.layer
	eq(lay.assist, true); eq(lay.assistKind, "ConstructionMenuAssist")
	eq(lay.before, "none"); eq(lay.opened, "menu.layers.townsButton"); eq(lay.now, TOWNS)
	-- its colours: a LayerConfig under the tool, a new action key
	G.step(5)
	G.render()
	eq(#G.action().children, 1, "no colours yet")
	local key = G.actionKey
	R.events.preferredLayerConfig(nil, { config = { cfg = 1 } })
	G.render()
	local kids = G.action().children
	eq(#kids, 2); eq(kids[2].kind, "LayerConfig"); eq(kids[2].config.cfg, 1)
	truthy(G.actionKey ~= key, "the action is made again")
	-- the bar collapsed (no layer window): the colours go
	G.visible["menu.layers.window"] = nil
	G.step(5)
	G.render()
	eq(#G.action().children, 1, "no layer: no colours")
	G.visible["menu.layers.window"] = true
	G.step(5)
	-- the probe's layer.open fires the ridge's open; a missing id is refused
	r = G.ask("layer", { layer = "menu.layers.noiseButton" })
	eq(r.ok, true, r.error); eq(r.result.fired, true)
	o = G.fired(OPEN)
	eq(o[#o].layer, "menu.layers.noiseButton"); eq(o[#o].stack, true)
	r = G.ask("layer", {})
	eq(r.ok, false); truthy(r.error:find("needs layer"))
	-- closing with the towns layer open: assist off, the bar closed (none
	-- was open before), the zones off the map, the button out
	R.unmounts[#R.unmounts]()
	a = G.fired(ASSIST)
	eq(#a, 2); eq(a[2].active, false)
	eq(#G.fired(CLOSE), 1)
	local act = G.fired("hummer_easy_zoning.active")
	eq(act[#act], false)
	eq(zonesSet["hummer_easy_zoning_1"], nil, "the zone off the map on close")
	local v = G.ask("view").result.ui
	eq(v.drawn, 0); eq(v.layer.restored, "close"); eq(v.layer.assist, false); eq(v.layer.assistKind, "StandaloneTool")

	-- opened again over the construction menu: neither assist nor towns,
	-- and closing leaves the layers alone
	G.visible["menu.construction.react"] = true
	G.render()
	R.mounts[#R.mounts]()
	G.step(10)
	eq(#G.fired(ASSIST), 2, "no assist under the construction menu")
	eq(#G.fired(OPEN), 2, "no towns layer under the construction menu")
	eq(G.ask("view").result.ui.layer.assist, false)
	R.unmounts[#R.unmounts]()
	eq(#G.fired(ASSIST), 2, "no assist off either"); eq(#G.fired(CLOSE), 1)
	eq(G.ask("view").result.ui.layer.restored, "skip")
	layerTeardown()
end)

------------------------------------------------------------------------
-- what the game's Lua does not have
------------------------------------------------------------------------

local FORBIDDEN = { "rawget", "rawequal", "collectgarbage", "dofile", "loadfile", "debug%.sethook",
	"table%.maxn", "os%.clock" }

local function contentFiles()
	local p = io.popen("cd '" .. root .. "/content' && find . -name '*.lua' | sort")
	local out = {}
	for l in p:lines() do out[#out + 1] = l:sub(3) end
	p:close()
	return out
end

-- review: before the layers are first read (now nil) a colour event is
-- not shown, as no layer is known to be open
test("layer: no LayerConfig before the layer open is read", function()
	local G = layerSetup()
	local R = G.R
	G.gs = { revision = 1, zones = {}, last = {} }
	G.render()
	R.events.preferredLayerConfig(nil, { config = { cfg = 1 } })
	G.render()
	eq(#G.action().children, 1, "now nil: no colours")
	-- read on open (the towns layer shows; the open clears the colours):
	-- the next colour event is shown
	G.visible["menu.layers.window"] = true
	G.subj = { ["menu.layers.towns"] = true }
	R.mounts[#R.mounts]()
	R.events.preferredLayerConfig(nil, { config = { cfg = 2 } })
	G.render()
	local kids = G.action().children
	eq(#kids, 2); eq(kids[2].kind, "LayerConfig"); eq(kids[2].config.cfg, 2)
	layerTeardown()
end)

-- the layers back on the window's close (review): each
-- restore branch fires what it says and the probe reads it
test("layer: closing goes back to the layer before, keeps towns, reopens the player's own layer", function()
	local G = layerSetup()
	local R = G.R
	local OPEN, CLOSE = "openLayerRidge", "closeLayerRidge"
	local LW = "menu.layers.window"
	G.gs = { revision = 1, zones = {}, last = {} }
	G.visible["hummer_easy_zoning.window"] = true
	-- open the window with the layer window showing tag (nil: no layer),
	-- then show now before closing; the last open fired and restored
	local function cycle(tag, now)
		G.visible[LW] = tag ~= nil or nil
		G.subj = tag and tag ~= "?" and { [tag] = true } or {}
		G.render()
		R.mounts[#R.mounts]()
		G.step(5)
		local opens, closes = #G.fired(OPEN), #G.fired(CLOSE)
		G.visible[LW] = now ~= nil or nil
		G.subj = now and { [now] = true } or {}
		R.unmounts[#R.unmounts]()
		local o = G.fired(OPEN)
		local lay = G.ask("view").result.ui.layer
		return lay, #o > opens and o[#o].layer or nil, #G.fired(CLOSE) - closes
	end
	-- noise before, towns at close: noise again
	local lay, opened, closed = cycle("menu.layers.noise", "menu.layers.towns")
	eq(lay.before, "menu.layers.noise"); eq(lay.restored, "open:menu.layers.noiseButton")
	eq(opened, "menu.layers.noiseButton"); eq(closed, 0)
	-- towns before: towns again (the collapse closed it)
	lay, opened, closed = cycle("menu.layers.towns", "menu.layers.towns")
	eq(lay.before, "menu.layers.towns"); eq(lay.restored, "keep"); eq(opened, "menu.layers.townsButton"); eq(closed, 0)
	-- a layer window with no tag read: unknown, the towns layer kept
	lay, opened = cycle("?", "menu.layers.towns")
	eq(lay.before, "unknown"); eq(lay.restored, "keep"); eq(opened, "menu.layers.townsButton")
	-- the player changed to traffic while open: that one again, not noise
	lay, opened, closed = cycle("menu.layers.noise", "menu.layers.traffic")
	eq(lay.restored, "reopen:menu.layers.trafficButton"); eq(opened, "menu.layers.trafficButton"); eq(closed, 0)
	-- the player closed the layers while open: left closed, nothing fired
	lay, opened, closed = cycle(nil, nil)
	eq(lay.before, "none"); eq(lay.restored, "none"); eq(opened, nil); eq(closed, 0)
	lay, opened, closed = cycle("menu.layers.noise", nil)
	eq(lay.restored, "none"); eq(opened, nil); eq(closed, 0)
	layerTeardown()
end)

-- the tool stack's push pops
-- the layer tool before the window mounts, so the layer open before is
-- read ahead of the push; an open while open pushes nothing
test("layer: before is the layer open ahead of the push that drops it; an open while open pushes nothing", function()
	local G = layerSetup()
	local R = G.R
	local OPEN, CLOSE = "openLayerRidge", "closeLayerRidge"
	local LW, WIN, TOWNS = "menu.layers.window", "hummer_easy_zoning.window", "menu.layers.towns"
	G.gs = { revision = 1, zones = {}, last = {} }
	-- the probe opens the window with tag showing (nil: no layer); it
	-- mounts, shows, opens the towns layer some steps later; the probe
	-- opens it once more, then closes it with the towns layer showing
	local function cycle(tag)
		G.visible[LW] = tag ~= nil or nil
		G.subj = tag and { [tag] = true } or {}
		local pushed = R.toolStack.pushed
		local r = G.ask("open")
		eq(r.ok, true, r.error); eq(r.result.already, nil)
		eq(R.toolStack.pushed, pushed + 1)
		eq(G.visible[LW], nil, "the push dropped the layer")
		G.render()
		R.mounts[#R.mounts]()
		G.visible[WIN] = true
		G.step(5)
		G.visible[LW] = true
		G.subj = { [TOWNS] = true }
		r = G.ask("open")
		eq(r.ok, true, r.error); eq(r.result.already, true, "already open")
		eq(R.toolStack.pushed, pushed + 1, "no second push while open")
		local opens, closes = #G.fired(OPEN), #G.fired(CLOSE)
		G.ask("close")
		R.unmounts[#R.unmounts]()
		G.visible[WIN] = nil
		local o = G.fired(OPEN)
		return G.ask("view").result.ui.layer, #o > opens and o[#o].layer or nil, #G.fired(CLOSE) - closes
	end
	local lay, opened, closed = cycle("menu.layers.noise")
	eq(lay.before, "menu.layers.noise"); eq(lay.restored, "open:menu.layers.noiseButton")
	eq(opened, "menu.layers.noiseButton"); eq(closed, 0)
	lay, opened, closed = cycle(TOWNS)
	eq(lay.before, TOWNS); eq(lay.restored, "keep"); eq(opened, "menu.layers.townsButton"); eq(closed, 0)
	lay, opened, closed = cycle(nil)
	eq(lay.before, "none"); eq(lay.restored, "close"); eq(opened, nil); eq(closed, 1)
	layerTeardown()
end)

-- the button's own way in: a second click before the window mounts keeps
-- the layer read before the first push; a click while open pushes nothing
test("layer: clicks before the mount keep the first layer read; a click while open does not push", function()
	local G = layerSetup()
	local R = G.R
	local LW, WIN, TOWNS = "menu.layers.window", "hummer_easy_zoning.window", "menu.layers.towns"
	G.gs = { revision = 1, zones = {}, last = {} }
	local toggle = G.tree.children[1]
	G.visible[LW] = true
	G.subj = { ["menu.layers.noise"] = true }
	toggle.onValueChange(1)
	eq(G.visible[LW], nil, "the push dropped the layer")
	toggle.onValueChange(1)
	eq(R.toolStack.pushed, 2, "not open yet: pushed again")
	G.render()
	R.mounts[#R.mounts]()
	G.visible[WIN] = true
	G.step(5)
	eq(G.ask("view").result.ui.layer.before, "menu.layers.noise", "the layer before the first push")
	G.visible[LW] = true
	G.subj = { [TOWNS] = true }
	toggle.onValueChange(1)
	eq(R.toolStack.pushed, 2, "open: no push")
	eq(G.visible[LW], true, "the towns layer stays")
	R.unmounts[#R.unmounts]()
	layerTeardown()
end)

-- the value kept from before the push is the first
-- towns open's only; a close without that open and a load drop it
test("layer: the layer kept from before the push goes with a close without the towns open, and with a load", function()
	local G = layerSetup()
	local R = G.R
	local LW, WIN, TOWNS, CM = "menu.layers.window", "hummer_easy_zoning.window", "menu.layers.towns", "menu.construction.react"
	G.gs = { revision = 1, zones = {}, last = {} }
	-- the window mounted and shown without the probe's push, tag showing
	local function mountWith(tag)
		G.visible[LW] = true
		G.subj = { [tag] = true }
		G.render()
		R.mounts[#R.mounts]()
		G.visible[WIN] = true
		G.step(5)
		return G.ask("view").result.ui.layer
	end
	-- (a) opened over the construction menu: no towns open, closed: kept
	-- noise goes, the next opening reads the layer itself
	G.visible[LW] = true
	G.subj = { ["menu.layers.noise"] = true }
	G.visible[CM] = true
	G.ask("open")
	G.render()
	R.mounts[#R.mounts]()
	G.visible[WIN] = true
	G.step(10)
	R.unmounts[#R.unmounts]()
	G.visible[WIN], G.visible[CM] = nil, nil
	eq(G.ask("view").result.ui.layer.restored, "skip")
	eq(mountWith(TOWNS).before, TOWNS, "(a) nothing kept over the close")
	R.unmounts[#R.unmounts]()
	G.visible[WIN] = nil
	-- (b) the towns open comes some steps after the mount, the layer
	-- already gone: the kept one is used
	G.visible[LW] = true
	G.subj = { ["menu.layers.traffic"] = true }
	G.ask("open")
	G.render()
	R.mounts[#R.mounts]()
	G.step(10)
	eq(G.ask("view").result.ui.layer.before, nil, "not shown yet: no towns open")
	G.visible[WIN] = true
	G.step(5)
	eq(G.ask("view").result.ui.layer.before, "menu.layers.traffic", "(b) the late open uses the kept layer")
	R.unmounts[#R.unmounts]()
	G.visible[WIN] = nil
	-- (c) a load between the push and the mount: the button mounts again
	G.visible[LW] = true
	G.subj = { ["menu.layers.noise"] = true }
	G.ask("open")
	for _, f in ipairs(G.buttonMounts) do f() end
	eq(mountWith(TOWNS).before, TOWNS, "(c) nothing kept over a load")
	R.unmounts[#R.unmounts]()
	layerTeardown()
end)

-- a load whose unmount did not run leaves the window's open flag on: the
-- open guard would then refuse every click, so the button's mount drops it
test("layer: a load without the window's unmount does not keep the window from opening", function()
	local G = layerSetup()
	local R = G.R
	local WIN = "hummer_easy_zoning.window"
	G.gs = { revision = 1, zones = {}, last = {} }
	local toggle = G.tree.children[1]
	toggle.onValueChange(1)
	G.render()
	R.mounts[#R.mounts]()
	G.visible[WIN] = true
	G.step(5)
	eq(G.ask("view").result.ui.open, true)
	-- the load: the button mounts again, the window's unmount never came
	G.visible[WIN] = nil
	for _, f in ipairs(G.buttonMounts) do f() end
	toggle.onValueChange(1)
	eq(R.toolStack.pushed, 2, "the click after the load pushes")
	layerTeardown()
end)

-- a click that closes before the window mounts (a pop, no unmount) drops
-- the layer read for that push: the next opening reads its own
test("layer: a close before the mount drops the layer kept from before the push", function()
	local G = layerSetup()
	local R = G.R
	local LW, WIN, TOWNS = "menu.layers.window", "hummer_easy_zoning.window", "menu.layers.towns"
	G.gs = { revision = 1, zones = {}, last = {} }
	local toggle = G.tree.children[1]
	G.visible[LW] = true
	G.subj = { ["menu.layers.noise"] = true }
	toggle.onValueChange(1)
	toggle.onValueChange(0)
	eq(R.toolStack.popped, 1)
	G.visible[LW] = true
	G.subj = { [TOWNS] = true }
	toggle.onValueChange(1)
	eq(R.toolStack.pushed, 2)
	G.render()
	R.mounts[#R.mounts]()
	G.visible[WIN] = true
	G.step(5)
	eq(G.ask("view").result.ui.layer.before, TOWNS, "the layer before the second push")
	R.unmounts[#R.unmounts]()
	layerTeardown()
end)

-- no tool stack: nothing is pushed, so nothing is read ahead of a push;
-- a value kept then would stand in for the next opening's own read
test("layer: without a tool stack the open keeps no layer read", function()
	local G = layerSetup()
	local R = G.R
	local LW, WIN, TOWNS = "menu.layers.window", "hummer_easy_zoning.window", "menu.layers.towns"
	G.gs = { revision = 1, zones = {}, last = {} }
	local toggle = G.tree.children[1]
	local globals = G.ug("::/gui/main/game_react_globals.tl")
	local getTs = globals.getDefaultToolStackApi
	globals.getDefaultToolStackApi = function() return nil end
	G.visible[LW] = true
	G.subj = { ["menu.layers.noise"] = true }
	toggle.onValueChange(1)
	eq(R.toolStack.pushed, 0)
	globals.getDefaultToolStackApi = getTs
	G.visible[LW] = true
	G.subj = { [TOWNS] = true }
	toggle.onValueChange(1)
	G.render()
	R.mounts[#R.mounts]()
	G.visible[WIN] = true
	G.step(5)
	eq(G.ask("view").result.ui.layer.before, TOWNS, "the layer before the push, not the one with no tool stack")
	R.unmounts[#R.unmounts]()
	layerTeardown()
end)

-- the window's class follows
-- whether a layer window shows (layer.css.lua puts it right of that)
test("layer: the window is beside the layer window while one shows, at the default place otherwise", function()
	local G = layerSetup()
	local R = G.R
	R.sticky = {}
	local CLS = "hummer_easy_zoning.windowClass"
	local DEF, BESIDE = "hummer-easy-zoning-window", "hummer-easy-zoning-window-beside-layer"
	local LW, WIN = "menu.layers.window", "hummer_easy_zoning.window"
	G.gs = { revision = 1, zones = {}, last = {} }
	-- no layer read yet: the default place
	G.render()
	eq(G.w.meta.class, DEF)
	R.mounts[#R.mounts]()
	local f = G.fired(CLS)
	eq(f[#f], DEF, "the first read tells the window")
	R.events[CLS](nil, f[#f])
	-- the towns layer opened beside: the window moves right of it
	G.visible[WIN] = true
	G.step(5)
	G.visible[LW] = true
	G.subj = { ["menu.layers.towns"] = true }
	G.step(5)
	f = G.fired(CLS)
	eq(f[#f], BESIDE)
	R.events[CLS](nil, f[#f])
	G.render()
	eq(G.w.meta.class, BESIDE)
	-- a layer window with no tag read (the HUD filter, say): still beside,
	-- nothing told again
	local n = #G.fired(CLS)
	G.subj = {}
	G.step(5)
	eq(#G.fired(CLS), n, "unknown is beside too")
	-- the layer window closed: back to the default place
	G.visible[LW] = nil
	G.step(5)
	f = G.fired(CLS)
	eq(#f, n + 1); eq(f[#f], DEF)
	R.events[CLS](nil, f[#f])
	G.render()
	eq(G.w.meta.class, DEF)
	-- the probe's ui read sets the layer read before the steps do: the
	-- window is told all the same
	G.visible[LW] = true
	G.subj = { ["menu.layers.noise"] = true }
	eq(G.ask("view").result.ui.layer.now, "menu.layers.noise")
	G.step(5)
	f = G.fired(CLS)
	eq(f[#f], BESIDE, "told after the ui read")
	-- closed beside, opened again with a layer showing: beside from the
	-- first render (a new mount, new states)
	R.unmounts[#R.unmounts]()
	R.sticky = {}
	G.render()
	eq(G.w.meta.class, BESIDE)
	-- the new mount's first read tells the window again, though the class
	-- last told is the same
	n = #G.fired(CLS)
	R.mounts[#R.mounts]()
	G.step(5)
	f = G.fired(CLS)
	eq(#f, n + 1, "told again on a new opening"); eq(f[#f], BESIDE)
	-- the text, colours and order are the window's own (only meta changes)
	eq(G.w.title, "EZ_TITLE"); eq(G.w.id, WIN)
	layerTeardown()
end)

-- the zone window opened beside the Easy Zoning
-- window. The scene: the window open, three zones (5 auto commercial, 6 N,
-- 7 auto industrial), the mouse through the tool as the game sends it.
local CTL = "hummer_easy_zoning::/gui/easy_zoning/controller.lua"
-- prep(G), optional: runs before the window opens (tiltCamera)
local function zoneScene(prep)
	local G = layerSetup()
	if prep then prep(G) end
	local R = G.R
	G.tree.children[1].onValueChange(1)
	G.render()
	for _, f in ipairs(R.mounts) do f() end
	G.gs = { revision = 1, last = {}, zones = {
		{ id = 5, kind = "auto", node = 1000, radius = 300, town = 7,
			parcels = { { use = "C", poly = { { -300, -300 }, { -250, -300 }, { -250, -250 }, { -300, -250 } } } } },
		{ id = 6, kind = "N", poly = { { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } } },
		{ id = 7, kind = "auto", node = 1000, radius = 300,
			parcels = { { use = "I", poly = { { 300, 300 }, { 400, 300 }, { 400, 400 }, { 300, 400 } } } } },
	} }
	R.timers[#R.timers]()
	G.render()
	local T = api.gui.mouse.Event.Type
	local function sel() return G.action().children[1] end
	function G.click(x, y)
		sel().onProcessMouseEvent({ type = T.Pressed, button = 0, x = x, y = y })
		local took = sel().onProcessMouseEvent({ type = T.Released, button = 0, x = x, y = y })
		sel().onProcessMouseEvent({ type = T.Clicked, button = 0, x = x, y = y })
		return took
	end
	function G.right(x, y)
		sel().onProcessMouseEvent({ type = T.Pressed, button = 2, x = x, y = y })
		return sel().onProcessMouseEvent({ type = T.Clicked, button = 2, x = x, y = y })
	end
	function G.double(x, y)
		local took = sel().onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = x, y = y })
		sel().onProcessMouseEvent({ type = T.Released, button = 0, x = x, y = y })
		return took
	end
	-- the zone window as the state wants it: open with the selected zone
	-- exactly while a zone is being edited, one window at most
	function G.agree(what)
		local v = G.peek()
		local want = v.mode == "edit" and v.selected ~= nil
		truthy(type(v.zoneWindow) == "table", what .. ": zoneWindow read")
		eq(v.zoneWindow.open, want, what .. ": zoneWindow.open")
		eq(G.zw() ~= nil, want, what .. ": the window shown")
		truthy((R.wapi.live[ZONE_WINDOW] or 0) <= 1, what .. ": one window at most")
		if want then
			eq(v.zoneWindow.zone, v.selected, what .. ": the zone shown")
			eq(G.zw().params.zone, v.selected, what .. ": the params' zone")
		end
		return v
	end
	return G
end

-- a mark set with exactly the four corners of the rectangle x0,y0-x1,y1
-- (the fake setZone takes any list, an empty one too)
local function rectIs(r, x0, y0, x1, y1)
	truthy(r, "the rectangle is drawn")
	eq(#r.pts, 4, "four corners")
	local want = { [x0 .. "," .. y0] = 1, [x1 .. "," .. y0] = 1, [x1 .. "," .. y1] = 1, [x0 .. "," .. y1] = 1 }
	for _, q in ipairs(r.pts) do
		local k = q.x .. "," .. q.y
		truthy(want[k], "not a corner: " .. k)
		want[k] = nil
	end
	eq(next(want), nil, "a corner missing")
end

-- a polygon or rectangle as sent, in rectIs's shape
local function sentPts(poly)
	local out = {}
	for i, q in ipairs(poly) do out[i] = { x = q[1], y = q[2] } end
	return { pts = out }
end

-- the rectangle to the mouse reached setZone with no
-- points and TF3 went down. Now a rectangle is
-- one drag; its area follows the mouse with its four corners.
test("layer: a rectangle's drag draws it to the mouse with its four corners", function()
	local G = zoneScene()
	local T = api.gui.mouse.Event.Type
	local R_KEY = "hummer_easy_zoning_edit_r"
	buttonOf(G.render(), "EZ_USE_N").onClick()
	local sel = G.action().children[1]
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
	eq(G.peek().draft.held, true)
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 520, y = 530 })
	rectIs(zonesSet[R_KEY], 500, 500, 520, 530)
	layerTeardown()
end)

-- the press is taken (no camera pan), every Moved of the drag too,
-- and the release sends one addDrawn; its Clicked is taken as well
test("layer: a rectangle's press, moves and release are taken and send one addDrawn", function()
	local G = zoneScene()
	local T = api.gui.mouse.Event.Type
	buttonOf(G.render(), "EZ_USE_R").onClick()
	local sel = G.action().children[1]
	local sent = #sentCmds
	eq(sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 }), true, "the press is taken")
	for k = 1, 3 do
		eq(sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 500 + 40 * k, y = 530 }), true, "Moved " .. k)
	end
	eq(sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 620, y = 530 }), true, "the release")
	eq(sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 620, y = 530 }), true, "its Clicked")
	eq(#sentCmds, sent + 1)
	local ev = sentCmds[#sentCmds]
	eq(ev.event, "hummer_easy_zoning.addDrawn"); eq(ev.param.use, "R"); eq(ev.param.shape, "rect")
	eq(#ev.param.poly, 4)
	local v = G.peek()
	eq(v.mode, "draw"); eq(v.draft, nil)
	eq(zonesSet["hummer_easy_zoning_edit_r"], nil, "no draft drawn after the release")
	layerTeardown()
end)

-- a held button sends no Moved at times; the step timer follows the
-- mouse to the draft as it does a point's drag. The release off the
-- terrain keeps the last corner the timer reached.
test("layer: a held rectangle follows the mouse on the step timer without a Moved", function()
	local G = zoneScene()
	local R = G.R
	local T = api.gui.mouse.Event.Type
	buttonOf(G.render(), "EZ_USE_R").onClick()
	local sel = G.action().children[1]
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
	-- an event the layer does not handle: only the mouse's place is kept
	sel.onProcessMouseEvent({ type = 99, button = 0, x = 560, y = 540 })
	R.timers[#R.timers](); R.timers[#R.timers]()
	local d = G.peek().draft
	eq(d.pts[2][1], 560); eq(d.pts[2][2], 540)
	rectIs(zonesSet["hummer_easy_zoning_edit_r"], 500, 500, 560, 540)
	local trace = api.gui.camera.traceToTerrain
	api.gui.camera.traceToTerrain = function() return nil end
	local sent = #sentCmds
	local ok, err = pcall(sel.onProcessMouseEvent, { type = T.Released, button = 0, x = 900, y = 900 })
	api.gui.camera.traceToTerrain = trace
	if not ok then error(err, 0) end
	eq(#sentCmds, sent + 1)
	local ev = sentCmds[#sentCmds]
	eq(ev.event, "hummer_easy_zoning.addDrawn")
	rectIs(sentPts(ev.param.poly), 500, 500, 560, 540)
	layerTeardown()
end)

-- off the terrain. (1) a press there starts nothing and goes to the
-- game; (2) a drag leaving the terrain stops at its last point; (3) a
-- release lost (a second press with none between) drops the first draft
test("layer: a rectangle off the terrain: no draft, the last point kept, a lost release dropped", function()
	local G = zoneScene()
	local T = api.gui.mouse.Event.Type
	buttonOf(G.render(), "EZ_USE_R").onClick()
	local sel = G.action().children[1]
	local trace = api.gui.camera.traceToTerrain
	local function off() api.gui.camera.traceToTerrain = function() return nil end end
	local function on() api.gui.camera.traceToTerrain = trace end
	-- (1)
	off()
	local ok, took = pcall(sel.onProcessMouseEvent, { type = T.Pressed, button = 0, x = 500, y = 500 })
	on()
	if not ok then error(took, 0) end
	eq(took, false, "(1) the press goes to the game"); eq(G.peek().draft, nil, "(1) no draft")
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 500, y = 500 })
	sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 500, y = 500 })
	-- (2)
	local sent = #sentCmds
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 560, y = 540 })
	off()
	local r = { pcall(sel.onProcessMouseEvent, { type = T.Moved, button = 0, x = 900, y = 900 }) }
	if r[1] then r = { pcall(sel.onProcessMouseEvent, { type = T.Released, button = 0, x = 900, y = 900 }) } end
	on()
	if not r[1] then error(r[2], 0) end
	eq(r[2], true, "(2) the release is taken")
	eq(#sentCmds, sent + 1, "(2) one addDrawn")
	rectIs(sentPts(sentCmds[#sentCmds].param.poly), 500, 500, 560, 540)
	sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 900, y = 900 })
	-- (3)
	sent = #sentCmds
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 540, y = 540 })
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 600, y = 600 })
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 650, y = 640 })
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 650, y = 640 })
	sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 650, y = 640 })
	eq(#sentCmds, sent + 1, "(3) only the second press's rectangle")
	rectIs(sentPts(sentCmds[#sentCmds].param.poly), 600, 600, 650, 640)
	layerTeardown()
end)

-- a polygon's press goes to the game (the camera may pan); a press
-- moved past CLICK_SLOP before its release adds no point
test("layer: a polygon's press goes to the game; a moved press adds no point", function()
	local G = zoneScene()
	local T = api.gui.mouse.Event.Type
	buttonOf(G.render(), "EZ_USE_C").onClick()
	buttonOf(G.render(), "EZ_SHAPE_POLY").onClick()
	local v = G.peek(); eq(v.use, "C"); eq(v.shape, "poly")
	local sel = G.action().children[1]
	eq(sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 }), false)
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 510, y = 500 })
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 510, y = 500 })
	sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 510, y = 500 })
	eq(G.peek().draft, nil, "no point")
	-- a click in place adds one
	truthy(G.click(500, 500)); eq(G.peek().draft.n, 1)
	layerTeardown()
end)

-- a polygon of use and corners clicked in order, through the layer
local function polyScene(use, pts)
	local G = zoneScene()
	buttonOf(G.render(), "EZ_USE_" .. use).onClick()
	buttonOf(G.render(), "EZ_SHAPE_POLY").onClick()
	for _, q in ipairs(pts or {}) do G.click(q[1], q[2]) end
	return G
end
local TRI = { { 500, 500 }, { 600, 500 }, { 600, 600 } }

-- the double's order (a): its second click (press, release, click)
-- then the DoubleClicked. The same point clicked again is not added; the
-- double closes three corners. With two it does nothing.
test("layer: a double-click after its second click closes three corners", function()
	local G = polyScene("C", { TRI[1], TRI[2] })
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	local sent = #sentCmds
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 600, y = 500 })
	eq(#sentCmds, sent, "two corners: nothing"); eq(G.peek().draft.n, 2)
	G.click(600, 600)
	G.click(600, 600)
	eq(G.peek().draft.n, 3, "the same point is not added")
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 600, y = 600 })
	eq(#sentCmds, sent + 1)
	local ev = sentCmds[#sentCmds]
	eq(ev.event, "hummer_easy_zoning.addDrawn"); eq(ev.param.shape, "poly"); eq(#ev.param.poly, 3)
	eq(ev.param.use, "C")
	eq(G.peek().draft, nil)
	layerTeardown()
end)

-- order (b), the game's [計測, 40464]: press, DoubleClicked, release, click; the
-- release after the close starts no new polygon
test("layer: a double-click before its release closes, and the release starts no polygon", function()
	local G = polyScene("C", TRI)
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	local sent = #sentCmds
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 600, y = 600 })
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 600, y = 600 })
	eq(#sentCmds, sent + 1); eq(#sentCmds[#sentCmds].param.poly, 3)
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 600, y = 600 })
	sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 600, y = 600 })
	eq(G.peek().draft, nil, "no new draft")
	eq(#sentCmds, sent + 1)
	-- the next click starts the next one
	G.click(700, 700); eq(G.peek().draft.n, 1)
	layerTeardown()
end)

-- review of d688220: in order (b) the last point is the first click's, a
-- real corner, even near the one before; the layer says so (S.press open)
test("layer: a double before its release keeps a near last corner (review)", function()
	local G = polyScene("C", { TRI[1], TRI[2], TRI[3], { 595, 603 } })
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	eq(G.peek().draft.n, 4)
	local sent = #sentCmds
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 595, y = 603 })
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 595, y = 603 })
	eq(#sentCmds, sent + 1); eq(#sentCmds[#sentCmds].param.poly, 4, "four corners")
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 595, y = 603 })
	sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = 595, y = 603 })
	layerTeardown()
end)

-- a close by the first corner, then the double of the same press
test("layer: a DoubleClicked after a close by the first corner adds nothing", function()
	local G = polyScene("I", TRI)
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	local sent = #sentCmds
	G.click(502, 502)
	eq(#sentCmds, sent + 1, "the first corner closes"); eq(#sentCmds[#sentCmds].param.poly, 3)
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 502, y = 502 })
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 502, y = 502 })
	eq(#sentCmds, sent + 1); eq(G.peek().draft, nil)
	layerTeardown()
end)

-- e2e: a real double-click 60 ms apart closes on its second press, and
-- its release comes steps later; that release started the next polygon
test("layer: the release of the double that closed starts no polygon however late, the next press does", function()
	for _, held in ipairs({ 0, 1, 2, 5, 300 }) do
		-- the order of the second press and its DoubleClicked is not known
		for _, pressFirst in ipairs({ true, false }) do
			local what = held .. " steps, " .. (pressFirst and "press first" or "double first")
			local G = polyScene("C", TRI)
			local T = api.gui.mouse.Event.Type
			local sel = G.action().children[1]
			local sent = #sentCmds
			local function left(t) return sel.onProcessMouseEvent({ type = t, button = 0, x = 600, y = 600 }) end
			G.step(3)
			left(pressFirst and T.Pressed or T.DoubleClicked)
			left(pressFirst and T.DoubleClicked or T.Pressed)
			eq(#sentCmds, sent + 1, what); eq(#sentCmds[#sentCmds].param.poly, 3, what)
			if held > 0 then G.step(held) end
			eq(left(T.Released), true, what .. ": the release is the tool's")
			eq(left(T.Clicked), true, what .. ": its Clicked too")
			eq(G.peek().draft, nil, what .. ": no new draft")
			-- at once, in the same place: a click of its own
			G.click(600, 600)
			eq(G.peek().draft.n, 1, what .. ": the next press draws")
			eq(#sentCmds, sent + 1, what)
			layerTeardown()
		end
	end
end)

test("layer: a lost release of the double that closed does not take the next click", function()
	local G = polyScene("C", TRI)
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 600, y = 600 })
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 600, y = 600 })
	eq(G.peek().draft, nil)
	G.click(700, 700); eq(G.peek().draft.n, 1, "the next press draws at once")
	layerTeardown()
end)

-- a double-click on the first corner: its first click closes, and its
-- second press has no draft to close, but its release is no corner either
test("layer: a double-click on the first corner leaves no point, however late its release", function()
	local G = polyScene("I", TRI)
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	local sent = #sentCmds
	G.click(502, 502)
	eq(#sentCmds, sent + 1, "the first click closes")
	G.step(4)
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 502, y = 502 })
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 502, y = 502 })
	G.step(4)
	eq(sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 502, y = 502 }), true)
	eq(G.peek().draft, nil); eq(#sentCmds, sent + 1)
	-- a close by the first corner takes no click that is not a double's
	G.click(700, 700); eq(G.peek().draft.n, 1)
	layerTeardown()
end)

-- only the closing double's release is spent: a double that closed nothing,
-- away from the close or after a point taken back, is a click as any
test("layer: a double away from the close, or after a point taken back, draws its point", function()
	for _, pressFirst in ipairs({ true, false }) do
		for _, by in ipairs({ "corner", "double", "taken back" }) do
			local what = by .. (pressFirst and ", press first" or ", double first")
			local G = polyScene("C", by == "taken back" and { { 700, 700 } } or TRI)
			local T = api.gui.mouse.Event.Type
			local sel = G.action().children[1]
			local function left(t, x, y) return sel.onProcessMouseEvent({ type = t, button = 0, x = x, y = y }) end
			local sent = #sentCmds
			if by == "corner" then
				G.click(502, 502)
			elseif by == "double" then
				left(T.Pressed, 600, 600); left(T.DoubleClicked, 600, 600)
				left(T.Released, 600, 600); left(T.Clicked, 600, 600)
			else
				G.right(700, 700)
			end
			eq(G.peek().draft, nil, what); eq(G.peek().mode, "draw", what)
			eq(#sentCmds, sent + (by == "taken back" and 0 or 1), what)
			G.step(3)
			left(pressFirst and T.Pressed or T.DoubleClicked, 700, 700)
			left(pressFirst and T.DoubleClicked or T.Pressed, 700, 700)
			left(T.Released, 700, 700); left(T.Clicked, 700, 700)
			truthy(G.peek().draft, what .. ": the click is not swallowed")
			eq(G.peek().draft.n, 1, what)
			layerTeardown()
		end
	end
end)

-- the closing double's button held and the map dragged: its release is a
-- drag's, the game's as any other, and still no corner
test("layer: the closing double's release after a drag is left to the game and adds no point", function()
	local G = polyScene("C", TRI)
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	local sent = #sentCmds
	local function left(t, x) return sel.onProcessMouseEvent({ type = t, button = 0, x = x, y = 600 }) end
	left(T.Pressed, 600); left(T.DoubleClicked, 600)
	eq(#sentCmds, sent + 1)
	G.step(3)
	left(T.Moved, 640)
	eq(left(T.Released, 640), false, "the drag's release")
	eq(left(T.Clicked, 640), false, "and a Clicked after it")
	eq(G.peek().draft, nil); eq(#sentCmds, sent + 1)
	layerTeardown()
end)

-- too few corners: the double closes nothing and its release is as before
test("layer: a double with two corners keeps the draft, and its release adds none", function()
	local G = polyScene("C", { TRI[1], TRI[2] })
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 600, y = 500 })
	sel.onProcessMouseEvent({ type = T.DoubleClicked, button = 0, x = 600, y = 500 })
	G.step(4)
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 600, y = 500 })
	eq(G.peek().draft.n, 2)
	G.click(600, 600); eq(G.peek().draft.n, 3)
	layerTeardown()
end)

-- the draft's area reaches setZone only with three points or
-- more (fewer took TF3 down); the squares are as many as the points
test("layer: the draft's area sets a zone only with three points, the squares one per point", function()
	local G = polyScene("C")
	local T = api.gui.mouse.Event.Type
	local R_KEY = "hummer_easy_zoning_edit_r"
	local game = require(P .. "game.lua")
	local calls = {}
	local setZone = api.gui.mission.setZone
	api.gui.mission.setZone = function(key, pts, ...)
		if key == R_KEY then calls[#calls + 1] = #pts end
		return setZone(key, pts, ...)
	end
	local trace = api.gui.camera.traceToTerrain
	local ok, err = pcall(function()
		local sel = G.action().children[1]
		local function moved(x, y) sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = x, y = y }) end
		local function squares()
			local n = 0
			while zonesSet["hummer_easy_zoning_edit_p" .. (n + 1)] do n = n + 1 end
			return n
		end
		moved(550, 550); eq(#calls, 0, "0 points"); eq(squares(), 0)
		G.click(500, 500); moved(550, 550); eq(#calls, 0, "1 point"); eq(squares(), 1)
		G.click(600, 500)
		calls = {}
		api.gui.camera.traceToTerrain = function() return nil end
		moved(900, 900)
		api.gui.camera.traceToTerrain = trace
		eq(#calls, 0, "2 points, the mouse off the terrain"); eq(zonesSet[R_KEY], nil)
		eq(squares(), 2)
		moved(550, 600)
		truthy(#calls >= 1, "2 points and the mouse: drawn")
		for _, n in ipairs(calls) do truthy(n >= 3, "a call with " .. n .. " points") end
		eq(#zonesSet[R_KEY].pts, 3)
		-- the squares in the use's colour, not white
		local col, want = zonesSet["hummer_easy_zoning_edit_p1"].color, game.color("C")
		for k = 1, 3 do truthy(math.abs(col[k] - want[k]) < 1e-6, "colour " .. k) end
		truthy(math.abs(col[4] - 0.95) < 1e-6)
		-- the mouse off the terrain again: the area goes, the squares stay
		api.gui.camera.traceToTerrain = function() return nil end
		moved(900, 900)
		api.gui.camera.traceToTerrain = trace
		eq(zonesSet[R_KEY], nil, "the area removed"); eq(squares(), 2)
		-- a rectangle of 0.5 m: no area
		buttonOf(G.render(), "EZ_SHAPE_RECT").onClick()
		calls = {}
		sel = G.action().children[1]
		sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
		moved(500.5, 500.3)
		eq(#calls, 0, "a 0.5 m rectangle")
		sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 500.5, y = 500.3 })
		eq(G.ask("view").result.ui.why, nil, "a click in place: no refusal")
	end)
	api.gui.camera.traceToTerrain = trace
	api.gui.mission.setZone = setZone
	if not ok then error(err, 0) end
	layerTeardown()
end)

-- with one polygon point nothing joined it to the mouse; a line does
-- now, a band in the use's colour as wide as the point's mark. Not with
-- the mouse on the point, off the terrain, or from two points on (the
-- area shows then); never fewer than 3 points to setZone
test("layer: one polygon point draws a line to the mouse, a band as wide as its mark", function()
	local G = polyScene("C")
	local game = require(P .. "game.lua")
	local T = api.gui.mouse.Event.Type
	local L_KEY = "hummer_easy_zoning_edit_l"
	local sizes = {}
	local setZone = api.gui.mission.setZone
	api.gui.mission.setZone = function(key, pts, ...)
		sizes[#sizes + 1] = #pts
		return setZone(key, pts, ...)
	end
	local trace = api.gui.camera.traceToTerrain
	local ok, err = pcall(function()
		local sel = G.action().children[1]
		local function moved(x, y) sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = x, y = y }) end
		local function line() return G.peek().draftMarks.line end
		moved(550, 550); eq(zonesSet[L_KEY], nil, "0 points"); eq(line(), 0)
		G.click(500, 500); moved(560, 500)
		local l = zonesSet[L_KEY]
		truthy(l, "1 point: the line drawn"); eq(#l.pts, 4); eq(line(), 1)
		local col, want = l.color, game.color("C")
		for k = 1, 3 do truthy(math.abs(col[k] - want[k]) < 1e-6, "colour " .. k) end
		truthy(math.abs(col[4] - 0.95) < 1e-6)
		-- as wide as the point's mark: its half size each side of the line,
		-- from the point to the mouse
		local sq = zonesSet["hummer_easy_zoning_edit_p1"].pts
		local h = (sq[2].x - sq[1].x) / 2
		truthy(h > 0)
		for _, q in ipairs(l.pts) do
			truthy(math.abs(math.abs(q.y - 500) - h) < 1e-6, "half the mark off the line")
			truthy(math.abs(q.x - 500) < 1e-6 or math.abs(q.x - 560) < 1e-6, "from the point to the mouse")
		end
		-- the line follows the mouse
		moved(500, 580)
		local seen = false
		for _, q in ipairs(zonesSet[L_KEY].pts) do if math.abs(q.y - 580) < 1e-6 then seen = true end end
		truthy(seen, "to the mouse's new place")
		-- the mouse on the point (under CLICK_M): no line
		moved(500.5, 500); eq(zonesSet[L_KEY], nil, "on the point"); eq(line(), 0)
		-- off the terrain: no line
		moved(560, 500); truthy(zonesSet[L_KEY])
		api.gui.camera.traceToTerrain = function() return nil end
		moved(900, 900)
		api.gui.camera.traceToTerrain = trace
		eq(zonesSet[L_KEY], nil, "off the terrain"); eq(line(), 0)
		-- two points: the area, no line (as before)
		G.click(600, 500); moved(550, 600)
		eq(zonesSet[L_KEY], nil, "two points"); eq(line(), 0)
		truthy(zonesSet["hummer_easy_zoning_edit_r"], "the area as before")
		for _, n in ipairs(sizes) do truthy(n >= 3, "a setZone with " .. n .. " points") end
		-- a rectangle draws no line
		buttonOf(G.render(), "EZ_SHAPE_RECT").onClick()
		sel = G.action().children[1]
		sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
		moved(560, 540)
		eq(zonesSet[L_KEY], nil, "a rectangle"); eq(line(), 0)
	end)
	api.gui.camera.traceToTerrain = trace
	api.gui.mission.setZone = setZone
	if not ok then error(err, 0) end
	layerTeardown()
end)

-- the selected zone is drawn as a drag draws it (the user: 「操作中、
-- という点でドラッグと選択中は同じ色でいいのでは」): its colours at
-- DRAG_ALPHA under its own keys. The others stay at ALPHA; a switch or a
-- deselect puts the old one back; a redraw keeps the look; a zone gone
-- leaves no key; the probe reads the count (selectedDrawn)
test("layer: the selected zone is drawn in the drag's look; a switch, a deselect, a redraw and a removal keep it right", function()
	local G = zoneScene()
	local R = G.R
	local game = require(P .. "game.lua")
	local K5, K6, K7 = game.DRAW_PREFIX .. "5_1", game.DRAW_PREFIX .. "6", game.DRAW_PREFIX .. "7_1"
	local function alpha(k) return zonesSet[k].color[4] end
	local function nSel() return G.peek().selectedDrawn end
	eq(alpha(K5), game.ALPHA); eq(alpha(K6), game.ALPHA); eq(alpha(K7), game.ALPHA)
	eq(nSel(), 0, "nothing selected")
	truthy(G.click(50, 30)); eq(G.peek().selected, 6)
	eq(alpha(K6), game.DRAG_ALPHA, "the selected zone")
	local N = game.COLORS.N
	for k = 1, 3 do eq(zonesSet[K6].color[k], N[k], "its own colour " .. k) end
	rectIs(zonesSet[K6], 0, 0, 100, 60)
	eq(alpha(K5), game.ALPHA); eq(alpha(K7), game.ALPHA)
	eq(nSel(), 1)
	-- a switch: 6 back, 7 in the look
	truthy(G.click(350, 350)); eq(G.peek().selected, 7)
	eq(alpha(K6), game.ALPHA, "switched away: back"); rectIs(zonesSet[K6], 0, 0, 100, 60)
	eq(alpha(K7), game.DRAG_ALPHA); eq(nSel(), 1)
	-- a new revision: the overlay draws all at ALPHA, the selection's look again
	G.gs.revision = 2
	R.timers[#R.timers]()
	eq(alpha(K7), game.DRAG_ALPHA, "after a redraw"); eq(alpha(K6), game.ALPHA); eq(nSel(), 1)
	-- a deselect (a right-click off the zone)
	G.right(-900, 900); eq(G.peek().selected, nil)
	eq(alpha(K7), game.ALPHA, "deselected: back"); rectIs(zonesSet[K7], 300, 300, 400, 400)
	eq(nSel(), 0)
	-- the selected zone removed by the state: no key of it left
	truthy(G.click(350, 350)); eq(alpha(K7), game.DRAG_ALPHA)
	G.gs = { revision = 3, last = {}, zones = { G.gs.zones[1], G.gs.zones[2] } }
	R.timers[#R.timers]()
	for k in pairs(zonesSet) do truthy(not k:find("^" .. game.DRAW_PREFIX .. "7"), "left: " .. k) end
	eq(nSel(), 0)
	eq(alpha(K6), game.ALPHA)
	-- a close with a zone selected: nothing on the map
	truthy(G.click(50, 30)); eq(alpha(K6), game.DRAG_ALPHA)
	R.unmounts[#R.unmounts]()
	for k in pairs(zonesSet) do truthy(not k:find("^" .. game.DRAW_PREFIX), "left on the map: " .. k) end
	eq(G.peek().selectedDrawn, 0)
	layerTeardown()
end)

-- a rectangle is straight on the screen: turned by the camera's angle
-- read at the press (getCameraData().w), kept while the camera turns in
-- the drag. A camera that cannot be read: axis-aligned, as before
test("layer: a rectangle's drag turns with the camera's angle at the press, kept through the drag", function()
	local G = zoneScene()
	local T = api.gui.mouse.Event.Type
	local input = require(P .. "input.lua")
	local controller = require("hummer_easy_zoning::/gui/easy_zoning/controller.lua")
	local R_KEY = "hummer_easy_zoning_edit_r"
	buttonOf(G.render(), "EZ_USE_N").onClick()
	local sel = G.action().children[1]
	local function same(got, want, what)
		eq(#got, #want, what .. ": corners")
		for _, q in ipairs(want) do
			local found = false
			for _, r in ipairs(got) do
				local x, y = r.x or r[1], r.y or r[2]
				if math.abs(x - q[1]) < 1e-6 and math.abs(y - q[2]) < 1e-6 then found = true end
			end
			truthy(found, what .. ": corner " .. q[1] .. "," .. q[2])
		end
	end
	local W = math.pi / 6
	local angle = controller.rectAngle(W)
	G.camW = W
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
	truthy(math.abs(G.peek().draft.angle - angle) < 1e-9, "the angle read at the press")
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 560, y = 600 })
	same(zonesSet[R_KEY].pts, input.rectAt({ 500, 500 }, { 560, 600 }, angle).poly, "the draft")
	-- not on the map's axes
	local xs = {}
	for _, q in ipairs(zonesSet[R_KEY].pts) do xs[string.format("%.3f", q.x)] = true end
	local n = 0
	for _ in pairs(xs) do n = n + 1 end
	eq(n, 4, "four x's: turned")
	-- the camera turns mid-drag: the rectangle keeps the press's angle
	G.camW = 1.2
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 580, y = 620 })
	same(zonesSet[R_KEY].pts, input.rectAt({ 500, 500 }, { 580, 620 }, angle).poly, "after the camera turned")
	local sent = #sentCmds
	sel.onProcessMouseEvent({ type = T.Released, button = 0, x = 580, y = 620 })
	eq(#sentCmds, sent + 1)
	local ev = sentCmds[#sentCmds]
	eq(ev.event, "hummer_easy_zoning.addDrawn"); eq(ev.param.shape, "rect")
	same(ev.param.poly, input.rectAt({ 500, 500 }, { 580, 620 }, angle).poly, "sent")
	-- a camera that raises: axis-aligned
	G.camErr = true
	sel = G.action().children[1]
	sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 500 })
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 520, y = 530 })
	rectIs(zonesSet[R_KEY], 500, 500, 520, 530)
	G.camErr = nil
	layerTeardown()
end)

-- three corners and the mouse near the first: a click closes, so the
-- first square is drawn twice as large
test("layer: the first corner is drawn twice as large while a click closes", function()
	local G = polyScene("R", TRI)
	local T = api.gui.mouse.Event.Type
	local sel = G.action().children[1]
	local function side(i)
		local s = zonesSet["hummer_easy_zoning_edit_p" .. i].pts
		return s[2].x - s[1].x
	end
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 505, y = 505 })
	eq(G.peek().draft.closable, true)
	truthy(math.abs(side(1) - 2 * side(2)) < 1e-6, "twice: " .. side(1) .. " " .. side(2))
	sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 550, y = 560 })
	eq(G.peek().draft.closable, false)
	truthy(math.abs(side(1) - side(2)) < 1e-6, "the same")
	layerTeardown()
end)

-- the draft in its use's colour (Smart Zoning's), drawn again in the
-- new one when the use changes under it
test("layer: the draft is drawn in its use's colour, and again in a new use's", function()
	local game = require(P .. "game.lua")
	local function colourIs(key, use, what)
		local col, want = zonesSet[key].color, game.color(use)
		for k = 1, 3 do truthy(math.abs(col[k] - want[k]) < 1e-6, what .. " " .. key .. " " .. k) end
	end
	for _, use in ipairs({ "R", "C", "I", "N" }) do
		local G = polyScene(use, TRI)
		-- the mouse api is the scene's (layerSetup)
		local T = api.gui.mouse.Event.Type
		G.action().children[1].onProcessMouseEvent({ type = T.Moved, button = 0, x = 550, y = 560 })
		colourIs("hummer_easy_zoning_edit_r", use, use)
		colourIs("hummer_easy_zoning_edit_p1", use, use)
		local u = G.ask("view").result.ui
		eq(u.draftMarks.points, 3); eq(u.draftMarks.area, 1)
		layerTeardown()
	end
	local G = polyScene("R", { TRI[1], TRI[2] })
	buttonOf(G.render(), "EZ_USE_C").onClick()
	local v = G.peek(); eq(v.use, "C"); eq(v.draft.n, 2)
	colourIs("hummer_easy_zoning_edit_p1", "C", "after the change")
	layerTeardown()
end)

-- playtest 2026-12-21: "a click to add a point is hard to hit on the
-- line, and a white line does not say which zone it is". A click just
-- outside the edge keeps the zone (the first half of the double); a drag
-- is drawn in the zone's colour and put back when it ends.
test("layer: a click on the edge's reach keeps the zone, the double adds; a drag is drawn in the zone's colour (playtest)", function()
	local G = zoneScene()
	local R = G.R
	local game = require(P .. "game.lua")
	local T = api.gui.mouse.Event.Type
	local function sel() return G.action().children[1] end
	truthy(G.click(50, 30)); eq(G.peek().selected, 6)
	-- 4 m outside the edge y = 0 (the edge's reach is 10 m in the fake)
	truthy(G.click(50, -4), "the tool's click")
	local v = G.peek(); eq(v.mode, "edit"); eq(v.selected, 6, "kept on the edge's reach")
	local n = #sentCmds
	truthy(G.double(50, -4))
	eq(sentCmds[n + 1].event, "hummer_easy_zoning.addPoint"); eq(sentCmds[n + 1].param.id, 6)
	-- past the reach: left, as before
	G.click(50, -40); eq(G.peek().selected, nil)

	-- zone 7 (auto, industrial): a drag of the corner (400, 400)
	truthy(G.click(350, 350)); eq(G.peek().selected, 7)
	local KEY = game.DRAW_PREFIX .. "7_1"
	local I = game.COLORS.I
	-- selected: drawn as a drag draws it already
	eq(zonesSet[KEY].color[4], game.DRAG_ALPHA)
	local function at(key, x, y)
		for _, q in ipairs(zonesSet[key].pts) do if q.x == x and q.y == y then return true end end
		return false
	end
	local function white()
		for k, z in pairs(zonesSet) do
			if z.color[1] == 1 and z.color[2] == 1 and z.color[3] == 1 and not k:find("_p%d+$") and not k:find("_g$") then
				return k
			end
		end
	end
	truthy(sel().onProcessMouseEvent({ type = T.Pressed, button = 0, x = 400, y = 400 }))
	sel().onProcessMouseEvent({ type = T.Moved, button = 0, x = 410, y = 405 })
	sel().onProcessMouseEvent({ type = T.Moved, button = 0, x = 420, y = 420 })
	local function dragged(what)
		local z = zonesSet[KEY]
		truthy(z, what .. ": drawn")
		eq(z.color[1], I[1], what); eq(z.color[2], I[2], what); eq(z.color[3], I[3], what)
		eq(z.color[4], game.DRAG_ALPHA, what .. ": the drag's alpha")
		truthy(at(KEY, 420, 420), what .. ": at the mouse")
		eq(white(), nil, what .. ": no white shape")
	end
	dragged("the drag")
	-- a refresh with a new revision mid-drag: the overlay draws the old
	-- shape, then the drag's is drawn again over it (no white, no double)
	G.gs.revision = 2
	R.timers[#R.timers]()
	dragged("after a refresh")
	local keys = 0
	for k in pairs(zonesSet) do if k:find("^" .. game.DRAW_PREFIX .. "7") then keys = keys + 1 end end
	eq(keys, 1, "one shape for the one parcel")
	-- a shape crossing itself is refused: the zone's own shape shows
	sel().onProcessMouseEvent({ type = T.Moved, button = 0, x = 350, y = 200 })
	eq(zonesSet[KEY].color[4], game.DRAG_ALPHA, "refused: the zone's own shape, selected")
	truthy(not at(KEY, 350, 200)); truthy(at(KEY, 400, 400))
	sel().onProcessMouseEvent({ type = T.Moved, button = 0, x = 420, y = 420 })
	dragged("valid again")
	-- Esc mid-drag: the zone's own shape back, nothing sent
	n = #sentCmds
	G.render()
	R.inputs.IA_MENU_BACK()
	eq(#sentCmds, n, "Esc sends nothing")
	-- Esc leaves the selection too: the overlay's own alpha
	eq(G.peek().selected, nil, "Esc deselects"); eq(zonesSet[KEY].color[4], game.ALPHA, "Esc: the zone's own alpha"); eq(G.peek().selectedDrawn, 0)
	truthy(not at(KEY, 420, 420)); truthy(at(KEY, 400, 400), "Esc: the old shape")
	eq(white(), nil)
	eq(G.peek().dragging, 0, "the probe reads no drag")
	layerTeardown()
end)

test("layer: a drag of one parcel keeps the zone's other parcels in the drag's colour; the probe reads it; a close mid-drag leaves nothing", function()
	local G = zoneScene()
	local R = G.R
	local game = require(P .. "game.lua")
	local T = api.gui.mouse.Event.Type
	local function sel() return G.action().children[1] end
	-- zone 7 with two parcels sharing the edge x = 400
	G.gs = { revision = 2, last = {}, zones = { G.gs.zones[1], G.gs.zones[2],
		{ id = 7, kind = "auto", node = 1000, radius = 300, parcels = {
			{ use = "I", poly = { { 300, 300 }, { 400, 300 }, { 400, 400 }, { 300, 400 } } },
			{ use = "C", poly = { { 400, 300 }, { 500, 300 }, { 500, 400 }, { 400, 400 } } } } } } }
	R.timers[#R.timers]()
	local K1, K2 = game.DRAW_PREFIX .. "7_1", game.DRAW_PREFIX .. "7_2"
	truthy(G.click(350, 350)); eq(G.peek().selected, 7)
	truthy(sel().onProcessMouseEvent({ type = T.Pressed, button = 0, x = 500, y = 400 }))
	sel().onProcessMouseEvent({ type = T.Moved, button = 0, x = 510, y = 410 })
	sel().onProcessMouseEvent({ type = T.Moved, button = 0, x = 520, y = 420 })
	eq(zonesSet[K1].color[4], game.DRAG_ALPHA, "the parcel not moved: the drag's colour too")
	eq(zonesSet[K1].color[1], game.COLORS.I[1])
	eq(zonesSet[K2].color[4], game.DRAG_ALPHA); eq(zonesSet[K2].color[1], game.COLORS.C[1])
	local moved = false
	for _, q in ipairs(zonesSet[K2].pts) do if q.x == 520 and q.y == 420 then moved = true end end
	truthy(moved, "the moved parcel follows the mouse")
	local v = G.peek()
	eq(v.dragging, 2, "the probe reads both keys in the drag's shape"); eq(v.drawn, 4)
	-- a close mid-drag (the window's unmount): the zones and marks off the
	-- map, no drag key left
	R.unmounts[#R.unmounts]()
	for k in pairs(zonesSet) do truthy(not k:find("^" .. game.DRAW_PREFIX), "left on the map: " .. k) end
	eq(G.peek().dragging, 0)
	layerTeardown()
end)

test("layer: the probe's ui.click with edge keeps the selected zone on its edge, as the mouse; without, as before", function()
	local G = zoneScene()
	truthy(G.click(50, 30)); eq(G.peek().selected, 6)
	local r = G.ask("click", { p = { 50, -4 }, edge = 10 })
	truthy(r.ok, r.error); eq(r.result.ui.selected, 6, "edge given: kept")
	r = G.ask("click", { p = { 50, -4 } })
	truthy(r.ok, r.error); eq(r.result.ui.selected, nil, "no edge: left, as before")
	layerTeardown()
end)

test("layer: the zone window follows the selection on every path", function()
	local G = zoneScene()
	local R = G.R
	local v = G.agree("opened, nothing selected")
	eq(v.zoneWindow.open, false); eq(v.zoneWindow.id, ZONE_WINDOW)
	-- (a) idle: a click on zone 6 selects it and opens the window
	truthy(G.click(50, 30))
	v = G.agree("(a)")
	eq(v.selected, 6); eq(v.zoneWindow.type, "EZ_USE_N")
	local serial6 = v.zoneWindow.serial
	truthy(type(serial6) == "number", "a serial")
	local old = G.zw().params.onClose
	-- the same zone again, and a refresh with the same zones: no new window
	local added = #R.wapi.added
	G.click(50, 30)
	R.timers[#R.timers]()
	G.ask("view")
	eq(#R.wapi.added, added, "unchanged: no addWindow")
	-- (b) edit: a click on zone 7 switches; still one window
	truthy(G.click(350, 350))
	v = G.agree("(b)")
	eq(v.selected, 7); eq(v.zoneWindow.type, "EZ_USE_I"); eq(R.wapi.live[ZONE_WINDOW], 1)
	truthy(v.zoneWindow.serial > serial6, "a new serial")
	-- the onClose made when 6 opened, called after the switch: no window
	-- was switched away (addWindow replaces in place), so it is the ✕ of
	-- the window shown and leaves 7
	old()
	v = G.agree("the first onClose after the switch")
	eq(v.selected, nil); eq(v.zoneWindow.open, false)
	truthy(G.click(350, 350))
	eq(G.agree("7 again").selected, 7)
	-- (c) edit: a click off every zone closes it
	G.click(200, -400)
	v = G.agree("(c)"); eq(v.zoneWindow.open, false)
	-- (d) a panel button into another mode closes it
	G.click(-275, -275)
	v = G.agree("zone 5"); eq(v.zoneWindow.type, "EZ_USE_C")
	buttonOf(G.render(), "EZ_USE_N").onClick()
	v = G.agree("(d)"); eq(v.mode, "draw"); eq(v.zoneWindow.open, false)
	buttonOf(G.render(), "EZ_USE_N").onClick()
	eq(G.peek().mode, "idle", "the same use again: idle")
	G.ask("deselect")
	-- (e) a double on an edge adds a point, a right on a point deletes it:
	-- the window stays on the same zone, not opened again
	G.click(50, 30)
	added = #R.wapi.added
	local n = #sentCmds
	truthy(G.double(50, 0))
	v = G.agree("(e) double"); eq(v.selected, 6)
	eq(sentCmds[n + 1].event, "hummer_easy_zoning.addPoint")
	G.step(2)
	truthy(G.right(100, 60))
	v = G.agree("(e) right on a point"); eq(v.selected, 6)
	eq(sentCmds[#sentCmds].event, "hummer_easy_zoning.delPoint")
	eq(#R.wapi.added, added, "(e): not opened again")
	-- (f) the probe's select and click: the same
	local r = G.ask("select", { id = 7 })
	truthy(r.ok, r.error); eq(r.result.ui.zoneWindow.zone, 7)
	G.agree("(f) select")
	r = G.ask("click", { p = { 50, 30 } })
	truthy(r.ok, r.error); eq(r.result.ui.zoneWindow.zone, 6)
	G.agree("(f) click")
	-- a select of a zone that is not there leaves edit: the window goes too
	r = G.ask("select", { id = 99 })
	eq(r.ok, false); eq(r.error, "no zone 99")
	v = G.agree("(f) no zone"); eq(v.zoneWindow.open, false)
	-- (g) the zone gone in a refresh: closed
	G.click(50, 30)
	G.agree("(g) before")
	G.gs = { revision = 2, last = {}, zones = { G.gs.zones[1], G.gs.zones[3] } }
	R.timers[#R.timers]()
	v = G.agree("(g)"); eq(v.selected, nil); eq(v.zoneWindow.open, false)
	layerTeardown()
end)

-- the zone window made with RegisterRecipe crashed TF3 in
-- addWindow (NodeStorage.cpp:51); made with RegisterWrapperRecipe
-- on builtin.Window it did not, as vanilla's windows for addWindow
test("layer: the zone window given to addWindow is a wrapper of builtin.Window", function()
	local G = zoneScene()
	local R = G.R
	local added = #R.wapi.added
	truthy(G.click(50, 30))
	G.agree("opened")
	-- the switch to another zone: addWindow again, the same recipe
	truthy(G.click(350, 350))
	G.agree("switched")
	local seen = 0
	for i = added + 1, #R.wapi.added do
		local a = R.wapi.added[i]
		if a.key == ZONE_WINDOW then
			seen = seen + 1
			local how = a.recipe or {}
			eq(how.how, "wrapper", "addWindow " .. i .. ": registered with RegisterWrapperRecipe")
			eq(how.name, "HummerEasyZoningZoneWindow", "addWindow " .. i .. ": the recipe's name")
			truthy(how.base == R.builtin.Window, "addWindow " .. i .. ": the base is builtin.Window")
		end
	end
	truthy(seen >= 2, "the zone window's addWindow at open and switch")
	layerTeardown()
end)

-- found in review: a load runs the button's mount again but not always
-- the window's unmount; the zone window the load took is not read open,
-- and the same zone selected again opens it again
test("layer: a load without the window's unmount leaves no zone window read open", function()
	local G = zoneScene()
	local R = G.R
	truthy(G.click(50, 30))
	local v = G.agree("before the load")
	eq(v.zoneWindow.open, true)
	local serial = v.zoneWindow.serial
	local old = G.zw().params.onClose
	-- the load: the game's windows go, the button mounts again
	R.wapi.live[ZONE_WINDOW] = nil
	for _, f in ipairs(G.buttonMounts) do f() end
	local p = G.peek()
	eq(p.zoneWindow.open, false, "not read open after the load")
	eq(p.mode, "idle", "the old game's selection left")
	-- the old window's ✕, late, while none shows: nothing
	local added0 = #R.wapi.added
	old()
	p = G.peek()
	eq(p.zoneWindow.open, false); eq(p.mode, "idle"); eq(#R.wapi.added, added0, "not opened")
	-- the window opened again, the same zone clicked: a new window
	G.tree.children[1].onValueChange(1)
	G.render()
	R.mounts[#R.mounts]()
	R.timers[#R.timers]()
	G.render()
	local added = #R.wapi.added
	truthy(G.click(50, 30))
	v = G.agree("after the load")
	eq(v.zoneWindow.open, true)
	eq(#R.wapi.added, added + 1, "addWindow again")
	truthy(v.zoneWindow.serial > serial, "a new serial")
	layerTeardown()
end)

-- the ✕ follows the state shown, not the closure made when the window
-- opened: the game may keep the Window and its first onClose across an
-- addWindow that replaces the params (not recorded [推測])
test("layer: after a switch the first onClose still closes the window shown", function()
	local G = zoneScene()
	local R = G.R
	truthy(G.click(50, 30))
	G.agree("6")
	local first = G.zw().params.onClose
	truthy(G.click(350, 350))
	truthy(G.click(-275, -275))
	eq(G.agree("5").zoneWindow.zone, 5)
	first()
	local v = G.agree("the first onClose")
	eq(v.selected, nil); eq(v.mode, "idle"); eq(v.zoneWindow.open, false)
	eq(G.zw(), nil); eq(R.wapi.live[ZONE_WINDOW], 0)
	layerTeardown()
end)

-- onClose twice (it ran twice once [計測]): one ✕
test("layer: an onClose that comes twice is one ✕", function()
	local G = zoneScene()
	local R = G.R
	truthy(G.click(50, 30))
	G.agree("6")
	local onClose = G.zw().params.onClose
	local added, removed = #R.wapi.added, #R.wapi.removed
	onClose()
	onClose()
	local v = G.agree("twice")
	eq(v.selected, nil); eq(v.zoneWindow.open, false)
	eq(#R.wapi.removed, removed + 1, "one removeWindow"); eq(#R.wapi.added, added, "not opened again")
	-- and after its own removeWindow (a click off every zone), nothing
	truthy(G.click(350, 350))
	onClose = G.zw().params.onClose
	G.click(200, -400)
	eq(G.agree("off").zoneWindow.open, false)
	added = #R.wapi.added
	onClose()
	v = G.agree("onClose after removeWindow")
	eq(v.zoneWindow.open, false); eq(#R.wapi.added, added)
	layerTeardown()
end)

-- found in a second review. The game's react makes a part only inside a
-- recipe's function (the fake errors as react.lua 301 asserts): the zone
-- window opens from a mouse event, so its Remove is made in its recipe
test("layer: the fake react refuses a part made outside a recipe's function", function()
	local G = zoneScene()
	local R = G.R
	eq(R.rendering, 0)
	local ok, e = pcall(function() return G.d.LayerButton end)
	truthy(ok)
	local builtin = G.ug("::/gui/main/builtin.lua")
	ok, e = pcall(builtin.Button, { content = "x" })
	eq(ok, false); truthy(tostring(e):find("outside a recipe"), tostring(e))
	layerTeardown()
end)

test("layer: the zone window opened from the mouse makes its Remove in its recipe", function()
	local G = zoneScene()
	local R = G.R
	truthy(G.click(50, 30))
	eq(#G.printed, 0, G.printed[1])
	local v = G.agree("opened from the mouse")
	eq(v.zoneWindow.err, nil)
	local p = G.zw().params
	eq(p.removeButton, nil, "no part in the params")
	eq(p.removeText, "EZ_REMOVE")
	local b = buttonOf(G.zwRender(), "EZ_REMOVE")
	eq(b.meta.class, "secondary, hummer-easy-zoning-remove")
	layerTeardown()
end)

-- a switch while the window shows: addWindow alone, which replaces the
-- params of the same recipe and key in place (builtin.lua 967-1003)
test("layer: a switch of zone while the window shows is one addWindow, no removeWindow", function()
	local G = zoneScene()
	local R = G.R
	truthy(G.click(50, 30))
	G.agree("6")
	local added, removed = #R.wapi.added, #R.wapi.removed
	truthy(G.click(350, 350))
	local v = G.agree("7")
	eq(v.zoneWindow.zone, 7)
	eq(#R.wapi.added, added + 1, "one addWindow")
	eq(#R.wapi.removed, removed, "no removeWindow")
	eq(R.wapi.live[ZONE_WINDOW], 1)
	-- an addWindow that raises while one shows: the old one goes too
	R.wapiFail = true
	G.click(-275, -275)
	v = G.peek()
	eq(v.selected, 5); eq(v.zoneWindow.open, false); eq(G.zw(), nil, "no window left on zone 7")
	truthy(v.zoneWindow.err)
	R.wapiFail = nil
	layerTeardown()
end)

-- the game may keep the window's parts across an addWindow that replaces
-- the params (whether a kept Button takes the new onClick is not recorded
-- [推測]): a Remove made for one zone removes the zone shown. The ✕ keeps
-- its serial (a late onClose leaves the selection: the tests above)
test("layer: a Remove made before a switch removes the zone shown", function()
	local G = zoneScene()
	truthy(G.click(50, 30))
	G.agree("6")
	local kept = buttonOf(G.zwRender(), "EZ_REMOVE")
	truthy(G.click(350, 350))
	eq(G.agree("7").zoneWindow.zone, 7)
	local n = #sentCmds
	kept.onClick()
	eq(#sentCmds, n + 1); eq(sentCmds[n + 1].param.id, 7, "the zone shown is removed, not 6")
	eq(G.zw(), nil, "closed")
	-- with no window, a kept Remove does nothing
	kept.onClick()
	eq(#sentCmds, n + 1, "nothing sent")
	layerTeardown()
end)

-- the ✕ of the window shown while the selection moved on without a sync:
-- the selection stays and the window follows it
test("layer: the shown window's ✕ with another selection keeps it and syncs the window", function()
	local G = zoneScene()
	local ctl = require(CTL)
	local zone, c = ctl.zone, nil
	ctl.zone = function(cc, ...) c = cc; return zone(cc, ...) end
	truthy(G.click(50, 30))
	ctl.zone = zone
	G.agree("6")
	truthy(c, "the controller seen")
	c.selected = 5
	G.zw().params.onClose()
	local v = G.agree("after the ✕")
	eq(v.selected, 5); eq(v.zoneWindow.zone, 5); eq(v.zoneWindow.type, "EZ_USE_C")
	layerTeardown()
end)

-- the mouse's way out runs on every press and click: the same selection
-- does not look the zone up; a refresh still shows a changed type
test("layer: mouse clicks on the same selection do not look the zone up; a refresh shows a new type", function()
	local G = zoneScene()
	local R = G.R
	local ctl = require(CTL)
	-- zoneInfo is the sync's alone (the controller looks zones up on its own
	-- for a drag)
	local info, calls = ctl.zoneInfo, 0
	ctl.zoneInfo = function(...) calls = calls + 1; return info(...) end
	truthy(G.click(-275, -275))
	eq(G.agree("5").zoneWindow.type, "EZ_USE_C")
	calls = 0
	-- presses and clicks pass handled() (a move does not: onMouse's Moved
	-- returns before it); the same zone clicked again keeps the selection
	for _ = 1, 3 do truthy(G.click(-275, -275)) end
	eq(G.peek().selected, 5)
	eq(calls, 0, "no sync on clicks that keep the selection")
	-- the zone's points moved in the game and its use read again
	local z5 = G.gs.zones[1]
	z5.parcels = { { use = "I", poly = { { -310, -300 }, { -250, -300 }, { -250, -240 }, { -310, -240 } } } }
	G.gs = { revision = 2, last = {}, zones = G.gs.zones }
	R.timers[#R.timers]()
	truthy(calls > 0, "the refresh syncs in full")
	ctl.zoneInfo = info
	local v = G.agree("after the refresh")
	eq(v.zoneWindow.zone, 5); eq(v.zoneWindow.type, "EZ_USE_I")
	layerTeardown()
end)

-- a sync that raises before it opens records nothing: the next click on
-- the same zone tries again, not the next refresh
test("layer: a sync that raised is tried again on the next click", function()
	local G = zoneScene()
	local ctl = require(CTL)
	local info, fail = ctl.zoneInfo, true
	ctl.zoneInfo = function(...) if fail then error("zoneInfo raised") end return info(...) end
	pcall(G.click, -275, -275)
	eq(G.zw(), nil, "not opened")
	fail = false
	truthy(G.click(-275, -275))
	ctl.zoneInfo = info
	local v = G.agree("the click after")
	eq(v.selected, 5); eq(v.zoneWindow.open, true); eq(v.zoneWindow.zone, 5)
	layerTeardown()
end)

test("layer: the zone window's Remove sends remove and closes it", function()
	local G = zoneScene()
	local R = G.R
	G.click(50, 30)
	local n = #sentCmds
	buttonOf(G.zwRender(), "EZ_REMOVE").onClick()
	eq(#sentCmds, n + 1); eq(sentCmds[n + 1].event, "hummer_easy_zoning.remove"); eq(sentCmds[n + 1].param.id, 6)
	eq(G.zw(), nil, "closed"); eq(R.wapi.live[ZONE_WINDOW], 0)
	eq(R.wapi.removed[#R.wapi.removed], ZONE_WINDOW, "removeWindow with its key")
	local v = G.agree("removed"); eq(v.mode, "idle"); eq(v.selected, nil)
	-- the probe's zoneDelete is the same button
	G.click(350, 350)
	local r = G.ask("zoneDelete")
	truthy(r.ok, r.error); eq(r.result.event, "hummer_easy_zoning.remove"); eq(r.result.param.id, 7)
	eq(r.result.ui.zoneWindow.open, false); eq(G.zw(), nil)
	-- with no zone window the zone window's commands are refused
	for _, op in ipairs({ "zoneClose", "zoneBack", "zoneDelete", "zoneUse", "zoneReplace" }) do
		r = G.ask(op, op == "zoneUse" and { use = "R" } or nil)
		eq(r.ok, false, op); eq(r.error, "no zone window", op)
	end
	r = G.ask("zoneStaleClose", { serial = 1 })
	eq(r.ok, false); eq(r.error, "no zone window")
	layerTeardown()
end)

test("layer: every way out leaves edit and closes the zone window; one Esc is one", function()
	local G = zoneScene()
	local R = G.R
	local ctl = require(CTL)
	local function open6(what)
		G.step(2)
		G.click(50, 30)
		G.step(2)
		local v = G.agree(what .. ": open")
		eq(v.selected, 6, what)
	end
	local function shut(what)
		local v = G.agree(what)
		eq(v.mode, "idle", what); eq(v.zoneWindow.open, false, what); eq(G.zw(), nil, what)
		eq(G.closed, 0, what .. ": the Easy Zoning window stays")
	end
	open6("deselect"); G.ask("deselect"); shut("deselect")
	open6("EZ back"); G.render(); R.inputs.IA_MENU_BACK(); shut("EZ back")
	open6("zone Esc"); G.zwRender(); G.zwBack(); shut("zone Esc")
	open6("right off a point"); truthy(G.right(200, -400)); shut("right off a point")
	-- the ✕ twice: one deselect, no error
	open6("close")
	local onClose = G.zw().params.onClose
	local deselect, calls = ctl.deselect, 0
	ctl.deselect = function(...) calls = calls + 1; return deselect(...) end
	onClose(); onClose()
	ctl.deselect = deselect
	eq(calls, 1, "one deselect"); shut("close")
	-- a late onClose of an old serial does nothing
	open6("stale")
	local serial = G.zw().params.serial
	G.click(350, 350)
	local r = G.ask("zoneStaleClose", { serial = serial })
	truthy(r.ok, r.error)
	local v = G.agree("stale"); eq(v.selected, 7); eq(v.zoneWindow.open, true)
	-- the probe's zoneClose and zoneBack
	open6("zoneClose"); r = G.ask("zoneClose"); truthy(r.ok, r.error); shut("zoneClose")
	open6("zoneBack"); r = G.ask("zoneBack", { both = false }); truthy(r.ok, r.error); shut("zoneBack")
	open6("zoneBack both"); r = G.ask("zoneBack", { both = true }); truthy(r.ok, r.error); shut("zoneBack both")
	-- one Esc reaching both windows in the same step, either order: folded
	open6("zone, then EZ"); G.render(); G.zwRender()
	G.zwBack(); R.inputs.IA_MENU_BACK(); shut("zone, then EZ")
	open6("EZ, then zone"); G.render(); G.zwRender()
	local zb = G.zwBack
	R.inputs.IA_MENU_BACK(); zb(); shut("EZ, then zone")
	-- the next Esc, a step on, closes the Easy Zoning window
	G.step(2)
	R.inputs.IA_MENU_BACK()
	eq(G.closed, 1, "the next Esc closes the Easy Zoning window")
	-- the window's unmount closes the zone window
	G.click(50, 30)
	truthy(G.zw(), "open before the unmount")
	R.unmounts[#R.unmounts]()
	eq(G.zw(), nil, "closed with the window"); eq(R.wapi.removed[#R.wapi.removed], ZONE_WINDOW)
	eq(G.peek().zoneWindow.open, false)
	layerTeardown()
end)

test("layer: the zone window shows the title, the type and Remove only", function()
	local G = zoneScene()
	G.click(50, 30)
	local w = G.zwRender()
	eq(w.kind, "Window"); eq(w.id, ZONE_WINDOW); eq(w.closable, true); eq(w.title, "Zone 6")
	eq(w.meta.class, "hummer-easy-zoning-zone-window")
	truthy(type(w.onClose) == "function", "the ✕ has its onClose")
	local got = collect(w)
	eq(#got.buttons, 1, "one button"); eq(got.buttons[1].label, "EZ_REMOVE")
	local texts = {}
	for _, t in ipairs(got.texts) do texts[#texts + 1] = tostring(t) end
	table.sort(texts)
	eq(table.concat(texts, "|"), "EZ_REMOVE|EZ_USE_N", "the type and the button's label only")
	truthy(type(G.zwBack) == "function", "its own Esc")
	-- the panel has no list and no Remove, with the zones there
	local panel = G.render()
	eq(hasText(panel, "EZ_ZONES"), false); eq(hasText(panel, "EZ_ROW"), false)
	eq(pcall(buttonOf, panel, "EZ_REMOVE"), false)
	layerTeardown()
end)

-- every part of a kind under a tree (children, content, a layout, a
-- group's buttons), in order
-- the panel's padding (layer.css.lua): the recipe's root a BoxLayout, the
-- padded Component in it, its layout the box of the parts; that box
local function paddedBox(root)
	eq(root.kind, "BoxLayout", "the root a layout, no LayerLegendWrapper")
	eq(#root.children, 1)
	local pad = root.children[1]
	eq(pad.kind, "Component"); eq(pad.meta.class, "hummer-easy-zoning-legend", "the legend's padding")
	eq(pad.layout.kind, "BoxLayout"); eq(pad.layout.orientation, "V")
	return pad.layout
end

local function partsOf(t, kind, out)
	out = out or {}
	if type(t) ~= "table" then return out end
	if t.kind == kind then out[#out + 1] = t end
	for _, c in ipairs(t.children or {}) do partsOf(c, kind, out) end
	for _, b in ipairs(t.kind == "ToggleButtonGroup" and t.buttons or {}) do partsOf(b.content, kind, out) end
	partsOf(t.content, kind, out); partsOf(t.layout, kind, out)
	return out
end

-- split a meta.class on vanilla's ", " separator; a part holding a blank
-- means the classes were joined the wrong way
local function classList(cls)
	if type(cls) ~= "string" then return tostring(cls) end
	local parts = {}
	for part in (cls .. ", "):gmatch("(.-), ") do
		if part:find(" ", 1, true) then return "blank-joined: " .. cls end
		parts[#parts + 1] = part
	end
	return table.concat(parts, "|")
end

-- the primary Auto zone button on top, the
-- heading, the four uses with their colour swatch, then the shapes'
-- segmented pair with snap and clear on one row (the toggles fit the 420 width)
test("layer: the window has the primary Auto zone, the four uses with swatches, the shapes with snap and clear", function()
	local G = layerSetup()
	local R = G.R
	G.tree.children[1].onValueChange(1)
	local panel = G.render()
	for _, f in ipairs(R.mounts) do f() end
	panel = G.render()
	local box = paddedBox(panel)
	-- the primary button: an icon and a word, not a toggle
	local auto = box.children[1]
	-- vanilla joins classes with ", " (town_react_util.tl:1214); a blank-separated
	-- string is one unknown class to the engine, so compare the whole list
	eq(auto.kind, "Button"); eq(classList(auto.meta and auto.meta.class), "primary|hummer-easy-zoning-auto", "class primary")
	local pics = partsOf(auto.content, "ImageView")
	eq(#pics, 1); eq(pics[1].path, "::/gui/construction/menu/filter_categories/intersection.tga")
	eq(firstText(auto.content), "EZ_ADD_AUTO")
	eq(box.children[2].kind, "TextView"); eq(box.children[2].text, "EZ_ADD", "the heading")
	-- its class gives the gaps above and below it (layer.css.lua)
	eq(classList(box.children[2].meta.class), "font-scale-body|hummer-easy-zoning-heading", "the heading's gaps")
	-- the uses: a swatch and a word each; none selected while idle
	local uses = box.children[3]
	eq(uses.kind, "ToggleButtonGroup"); eq(#uses.buttons, 4); eq(uses.deselectAllowed, true)
	eq(uses.selected, -1, "idle: none")
	-- the group's class selects its buttons' sizes (layer.css.lua)
	eq(uses.meta and uses.meta.class, "hummer-easy-zoning-uses", "the uses' class")
	for i, u in ipairs({ "R", "C", "I", "N" }) do
		local sw = partsOf(uses.buttons[i].content, "Component")
		eq(#sw, 1); eq(classList(sw[1].meta.class), "hummer-easy-zoning-swatch|hummer-easy-zoning-swatch-" .. u:lower(), "swatch " .. u)
		local words = partsOf(uses.buttons[i].content, "TextView")
		eq(#words, 1); eq(words[1].text, "EZ_USE_" .. u)
	end
	local line = box.children[4]
	eq(line.kind, "BoxLayout"); eq(line.orientation, "H", "one row")
	local kinds = {}
	for i, c in ipairs(line.children) do kinds[i] = c.kind end
	eq(table.concat(kinds, ","), "ToggleButtonGroup,spacer,ToggleButton,ToggleButton")
	local shapes = line.children[1]
	eq(shapes.meta and shapes.meta.class, "hummer-easy-zoning-shapes", "the shapes' class: sizes and margins")
	eq(#shapes.buttons, 2); eq(shapes.deselectAllowed, false); eq(shapes.selected, 1, "a rectangle at first")
	eq(firstText(shapes.buttons[1].content), "EZ_SHAPE_RECT"); eq(firstText(shapes.buttons[2].content), "EZ_SHAPE_POLY")
	eq(#partsOf(shapes, "ImageView"), 0, "words only")
	-- the toggles: a picture only, named by the tooltip, no on/off text
	local snap, clear = line.children[3], line.children[4]
	eq(snap.content.meta.tooltip, "EZ_SNAP"); eq(clear.content.meta.tooltip, "EZ_CLEAR")
	eq(snap.content.kind, "ImageView"); eq(snap.content.path, "::/gui/construction/street_builder/snapping.tga")
	eq(clear.content.kind, "ImageView"); eq(clear.content.path, "::/gui/construction/build_control/symbol_bulldozer.tga")
	eq(#partsOf(snap, "TextView") + #partsOf(clear, "TextView"), 0, "no text in the toggles")
	-- enabled lives in meta (builtin.d.tl ToggleButtonParam has no enabled;
	-- button_react_util.tl makeIconToggleButton puts it in meta)
	eq(clear.enabled, nil, "enabled not on the top level"); eq(clear.meta.enabled, true, "idle: clear enabled")
	-- the single toggles' look: their own class, not on the
	-- groups' ToggleButtons (layer.css.lua)
	eq(classList(snap.meta.class), "hummer-easy-zoning-toggle"); eq(classList(clear.meta.class), "hummer-easy-zoning-toggle")
	eq(shapes.buttons[1].meta and shapes.buttons[1].meta.class, nil, "the group's buttons keep vanilla's look")
	eq(G.ask("view").result.ui.buttons.clearTip, "EZ_CLEAR", "idle: what clear does")
	local snapOn = snap.value
	-- the hint with its (i), below the row
	local hints = partsOf(panel, "InfoHint")
	eq(#hints, 1); eq(hints[1].icon, true); truthy(hasText(hints[1], "^EZ_HINT_IDLE$"))
	-- the primary pressed: Cancel while picking; pressed again: idle
	buttonOf(panel, "EZ_ADD_AUTO").onClick()
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_PICK"))
	eq(firstText(paddedBox(panel).children[1].content), "EZ_AUTO_CANCEL")
	eq(G.ask("view").result.ui.buttons.autoText, "EZ_AUTO_CANCEL")
	-- Cancel is not the main action (as vanilla's): secondary, a cross
	auto = paddedBox(panel).children[1]
	eq(classList(auto.meta.class), "secondary|hummer-easy-zoning-auto", "pick: secondary")
	pics = partsOf(auto.content, "ImageView")
	eq(#pics, 1); eq(pics[1].path, "::/gui/builtin/window/icons/symbol_close.tga", "pick: the cross")
	buttonOf(panel, "EZ_AUTO_CANCEL").onClick()
	panel = G.render(); truthy(hasText(panel, "EZ_HINT_IDLE"))
	eq(firstText(paddedBox(panel).children[1].content), "EZ_ADD_AUTO")
	auto = paddedBox(panel).children[1]
	eq(classList(auto.meta.class), "primary|hummer-easy-zoning-auto", "idle again: primary")
	eq(partsOf(auto.content, "ImageView")[1].path, "::/gui/construction/menu/filter_categories/intersection.tga", "idle again: the pick icon")
	-- a use: selected, its hint; clear only for N
	buttonOf(panel, "EZ_USE_R").onClick()
	panel = G.render(); box = paddedBox(panel)
	eq(box.children[3].selected, 1); truthy(hasText(panel, "EZ_HINT_RECT"))
	-- a toggle that cannot be pressed says why. Enabled
	-- for its tooltip ([計測]: a disabled button shows none,
	-- one enabled with the class disabled shows it), grey by the class
	local clr = box.children[4].children[4]
	eq(clr.meta.enabled, true, "R: enabled, for the tooltip")
	eq(clr.content.meta.tooltip, "EZ_CLEAR_ONLY_N", "R: why clear is off")
	eq(classList(clr.meta.class), "hummer-easy-zoning-toggle|disabled", "R: grey by the class")
	eq(G.ask("view").result.ui.buttons.clearTip, "EZ_CLEAR_ONLY_N")
	-- snap can be pressed while R is drawn: not grey
	eq(classList(box.children[4].children[3].meta.class), "hummer-easy-zoning-toggle", "R: snap not grey")
	-- pressed (the fake ToggleButton presses as vanilla's): nothing
	-- changes, and the panel built again sends value 0, which wins over
	-- the button's own state, so it does not show checked
	eq(clr.value, 0); eq(clr.shown(), 0)
	buttonOf(panel, "EZ_CLEAR_ONLY_N").onClick()
	eq(G.peek().clear, false, "R: a press keeps clear off")
	panel = G.render(); box = paddedBox(panel)
	eq(box.children[4].children[4].value, 0, "R: drawn unchecked again")
	eq(box.children[4].children[4].shown(), 0, "R: shown unchecked though its own state is on")
	eq(box.children[4].children[4].meta.enabled, true)
	buttonOf(panel, "EZ_USE_N").onClick()
	panel = G.render(); box = paddedBox(panel)
	eq(box.children[3].selected, 4); eq(box.children[4].children[4].meta.enabled, true, "N: clear enabled")
	eq(classList(box.children[4].children[4].meta.class), "hummer-easy-zoning-toggle", "N: not grey")
	eq(box.children[4].children[4].content.meta.tooltip, "EZ_CLEAR", "N: what clear does again")
	eq(G.ask("view").result.ui.buttons.clearTip, "EZ_CLEAR")
	-- clear on in N, then R: it stays on, shown checked and grey, and a
	-- press keeps it on and checked
	buttonOf(panel, "EZ_CLEAR").onClick()
	eq(G.peek().clear, true, "N: clear on")
	panel = G.render()
	buttonOf(panel, "EZ_USE_R").onClick()
	panel = G.render(); box = paddedBox(panel)
	clr = box.children[4].children[4]
	eq(G.peek().clear, true, "R: clear kept on")
	eq(clr.value, 1, "R: shown checked"); eq(clr.shown(), 1)
	eq(classList(clr.meta.class), "hummer-easy-zoning-toggle|disabled", "R: on and grey")
	eq(clr.meta.enabled, true)
	buttonOf(panel, "EZ_CLEAR_ONLY_N").onClick()
	eq(G.peek().clear, true, "R: a press keeps clear on")
	panel = G.render(); box = paddedBox(panel)
	eq(box.children[4].children[4].value, 1, "R: drawn checked again")
	eq(box.children[4].children[4].shown(), 1)
	-- back to N, clear off again as before
	buttonOf(panel, "EZ_USE_N").onClick()
	panel = G.render()
	buttonOf(panel, "EZ_CLEAR").onClick()
	eq(G.peek().clear, false, "N: clear off again")
	panel = G.render(); box = paddedBox(panel)
	eq(box.children[4].children[4].value, 0)
	buttonOf(panel, "EZ_SHAPE_POLY").onClick()
	panel = G.render(); box = paddedBox(panel)
	eq(box.children[4].children[1].selected, 2); truthy(hasText(panel, "EZ_HINT_POLY"))
	eq(G.peek().shape, "poly")
	-- the same use again: idle
	buttonOf(panel, "EZ_USE_N").onClick()
	panel = G.render(); eq(paddedBox(panel).children[3].selected, -1); truthy(hasText(panel, "EZ_HINT_IDLE"))
	-- the e2e read of the buttons
	local b = G.ask("view").result.ui.buttons
	eq(b.auto, true); eq(b.autoText, "EZ_ADD_AUTO")
	eq(table.concat(b.uses, ","), "EZ_USE_R,EZ_USE_C,EZ_USE_I,EZ_USE_N")
	eq(table.concat(b.shapes, ","), "EZ_SHAPE_RECT,EZ_SHAPE_POLY"); eq(b.shapeSel, "poly")
	-- review of d688220: buttons is what the panel built, not the mode
	-- worked out again; a mode not yet built shows only after the build
	G.ask("mode", { mode = "pick" })
	eq(G.ask("view").result.ui.buttons.autoText, "EZ_ADD_AUTO", "read from the last build")
	panel = G.render()
	eq(G.ask("view").result.ui.buttons.autoText, "EZ_AUTO_CANCEL")
	G.ask("mode", { mode = "idle" }); panel = G.render()
	-- the snap toggle's value follows the controller
	buttonOf(panel, "EZ_SNAP").onClick()
	panel = G.render(); eq(buttonOf(panel, "EZ_SNAP").value, 1 - snapOn)
	buttonOf(panel, "EZ_SNAP").onClick()
	panel = G.render(); eq(buttonOf(panel, "EZ_SNAP").value, snapOn)
	layerTeardown()
end)

-- snap while the auto placing goes on, as clear while R, C or I is drawn:
-- grey by the class, enabled for the tooltip that says why
test("layer: snap is grey with its reason while picking and sizing, and a press keeps it", function()
	local G = layerSetup()
	G.tree.children[1].onValueChange(1)
	G.render()
	for _, f in ipairs(G.R.mounts) do f() end
	local function snapNow()
		local t = paddedBox(G.render()).children[4].children[3]
		return t, G.ask("view").result.ui.buttons.snapTip
	end
	local function usable(what)
		local t, tip = snapNow()
		eq(classList(t.meta.class), "hummer-easy-zoning-toggle", what .. ": not grey"); eq(t.meta.enabled, true)
		eq(t.content.meta.tooltip, "EZ_SNAP", what); eq(tip, "EZ_SNAP", what)
	end
	for _, on in ipairs({ true, false }) do
		if G.peek().snap ~= on then buttonOf(G.render(), "EZ_SNAP").onClick() end
		eq(G.peek().snap, on)
		usable("idle")
		for _, mode in ipairs({ "pick", "size" }) do
			local r = G.ask(mode, { p = mode == "pick" and { 5, 5 } or { 250, 0 } })
			eq(r.ok, true, r.error)
			eq(G.peek().mode, mode)
			local t, tip = snapNow()
			eq(classList(t.meta.class), "hummer-easy-zoning-toggle|disabled", mode .. ": grey by the class")
			eq(t.meta.enabled, true, mode .. ": enabled, for the tooltip")
			eq(t.content.meta.tooltip, "EZ_SNAP_ONLY_POINTS", mode); eq(tip, "EZ_SNAP_ONLY_POINTS", mode)
			eq(t.value, on and 1 or 0, mode .. ": shown as it was set")
			buttonOf(G.render(), "EZ_SNAP_ONLY_POINTS").onClick()
			eq(G.peek().snap, on, mode .. ": a press keeps it")
			eq(snapNow().value, on and 1 or 0, mode .. ": drawn as before")
			-- clear is not used up by it
			eq(classList(paddedBox(G.render()).children[4].children[4].meta.class), "hummer-easy-zoning-toggle", mode .. ": clear not grey")
		end
		G.ask("cancel")
		usable("idle again"); eq(G.peek().snap, on, "comes back as it was")
	end
	for _, u in ipairs({ "R", "C", "I", "N" }) do
		G.ask("mode", { mode = u }); usable(u)
	end
	layerTeardown()
end)

-- the zone window's type buttons: the one pressed in the tree
local function useShown(tree)
	local g = buttonOf(tree, "EZ_USE_R").group
	return ({ "R", "C", "I" })[g.selected]
end

test("layer: a type button of the zone window sends setUse; the answer changes the window and the map, both stay", function()
	local G = zoneScene()
	local R = G.R
	G.click(-275, -275)
	local w = G.zwRender()
	eq(useShown(w), "C")
	local n, serial = #sentCmds, G.peek().zoneWindow.serial
	-- the type it has: nothing to send
	buttonOf(w, "EZ_USE_C").onClick(); eq(#sentCmds, n)
	buttonOf(w, "EZ_USE_I").onClick()
	eq(#sentCmds, n + 1); eq(sentCmds[n + 1].event, "hummer_easy_zoning.setUse")
	eq(sentCmds[n + 1].param.id, 5); eq(sentCmds[n + 1].param.use, "I")
	-- before the answer: the type it still has, the window and the selection
	eq(useShown(G.zwRender()), "C")
	local v = G.agree("asked"); eq(v.selected, 5); eq(v.mode, "edit"); eq(v.zoneWindow.type, "EZ_USE_C")
	local function color()
		local c = zonesSet["hummer_easy_zoning_5_1"].color
		return table.concat({ c[1], c[2], c[3], c[4] }, ",")
	end
	local before = color()
	-- the answer
	local zones = {}
	for i, z in ipairs(G.gs.zones) do zones[i] = z end
	zones[1] = { id = 5, kind = "auto", node = 1000, radius = 300, town = 7,
		parcels = { { use = "I", poly = G.gs.zones[1].parcels[1].poly } } }
	G.gs = { revision = 2, last = { seq = sentCmds[n + 1].param.seq }, zones = zones }
	R.timers[#R.timers]()
	eq(useShown(G.zwRender()), "I")
	v = G.agree("answered")
	eq(v.selected, 5); eq(v.mode, "edit"); eq(v.zoneWindow.open, true); eq(v.zoneWindow.type, "EZ_USE_I")
	truthy(v.zoneWindow.serial > serial); eq(R.wapi.live[ZONE_WINDOW], 1, "one window")
	truthy(color() ~= before, "the map's color")
	layerTeardown()
end)

test("layer: a type button pressed right after another zone was selected changes the zone shown, and a no-building zone has none", function()
	local G = zoneScene()
	G.click(-275, -275)
	local old = G.zwRender()
	G.click(350, 350)
	local n = #sentCmds
	-- the game may keep the first window's buttons
	buttonOf(old, "EZ_USE_R").onClick()
	eq(#sentCmds, n + 1); eq(sentCmds[n + 1].param.id, 7); eq(sentCmds[n + 1].param.use, "R")
	-- to the no-building zone: the type is named, no button, and an old
	-- button does nothing
	G.click(50, 30)
	local w = G.zwRender()
	eq(#partsOf(w.content, "ToggleButtonGroup"), 0); truthy(hasText(w, "^EZ_USE_N$"))
	n = #sentCmds
	buttonOf(old, "EZ_USE_R").onClick(); eq(#sentCmds, n)
	local v = G.agree("N"); eq(v.selected, 6); eq(v.zoneWindow.canSetUse, false)
	local r = G.ask("zoneUse", { use = "R" })
	eq(r.ok, false); eq(r.error, "this zone's type cannot be changed"); eq(#sentCmds, n)
	-- and after it closed
	G.ask("zoneClose")
	buttonOf(old, "EZ_USE_R").onClick(); eq(#sentCmds, n)
	layerTeardown()
end)

test("layer: Replace now sends the zone shown, and the window shows its answer in one line until another action", function()
	local G = zoneScene()
	local R = G.R
	local function answer(last)
		last.seq = sentCmds[#sentCmds].param.seq
		G.gs = { revision = 1, last = last, zones = G.gs.zones }
		R.timers[#R.timers]()
	end
	G.click(-275, -275)
	local tree = G.zwRender()
	local old = buttonOf(tree, "EZ_REPLACE")
	truthy(old); eq(old.meta.tooltip, "EZ_REPLACE_TIP"); eq(hasText(tree, "^EZ_REPLACED"), false)
	local n = #sentCmds
	old.onClick()
	eq(#sentCmds, n + 1)
	eq(sentCmds[#sentCmds].event, "hummer_easy_zoning.replace"); eq(sentCmds[#sentCmds].param.id, 5)
	answer({ ok = true, op = "replace", id = 5, count = 12, kept = 0, unread = 0 })
	truthy(hasText(G.zwRender(), "^EZ_REPLACED$")); eq(G.agree("answered").selected, 5)
	-- 0 buildings: a line too, also when it takes the place of another
	buttonOf(G.zwRender(), "EZ_REPLACE").onClick()
	answer({ ok = true, op = "replace", id = 5, count = 0, kept = 0, unread = 0 })
	truthy(hasText(G.zwRender(), "^EZ_REPLACED_NONE$")); eq(hasText(G.zwRender(), "^EZ_REPLACED$"), false)
	-- a refusal: no line here, the reason in the Easy Zoning window
	buttonOf(G.zwRender(), "EZ_REPLACE").onClick()
	answer({ ok = false, why = "unreadable" })
	eq(hasText(G.zwRender(), "^EZ_REPLACED"), false); truthy(hasText(G.render(), "EZ_WHY_OTHER"))
	-- another zone: its own window has no line, and a button drawn for the
	-- zone before acts on the zone shown
	buttonOf(G.zwRender(), "EZ_REPLACE").onClick()
	answer({ ok = true, op = "replace", id = 5, count = 3, kept = 0, unread = 0 })
	truthy(hasText(G.zwRender(), "^EZ_REPLACED$"))
	G.click(350, 350)
	eq(hasText(G.zwRender(), "^EZ_REPLACED"), false)
	old.onClick()
	eq(sentCmds[#sentCmds].param.id, 7)
	-- the answer comes after the selection went on: not shown for the other
	G.click(-275, -275)
	answer({ ok = true, op = "replace", id = 7, count = 3, kept = 0, unread = 0 })
	eq(hasText(G.zwRender(), "^EZ_REPLACED"), false)
	-- a no-building zone has no such button, and an old one does nothing there
	G.click(50, 30)
	eq(hasText(G.zwRender(), "^EZ_REPLACE$"), false)
	n = #sentCmds
	old.onClick(); eq(#sentCmds, n)
	local r = G.ask("zoneReplace")
	eq(r.ok, false); eq(r.error, "this zone has no Replace now")
	layerTeardown()
end)

test("layer: the probe's zoneReplace is the button, and the view tells the line shown", function()
	local G = zoneScene()
	G.click(-275, -275)
	local r = G.ask("zoneReplace")
	truthy(r.ok, r.error); eq(r.result.event, "hummer_easy_zoning.replace"); eq(r.result.param.id, 5)
	eq(r.result.sent, true); eq(r.result.ui.zoneWindow.canReplace, true); eq(r.result.ui.zoneWindow.result, nil)
	G.gs = { revision = 1, last = { seq = sentCmds[#sentCmds].param.seq, ok = true, op = "replace", id = 5, count = 2, kept = 1, unread = 0 },
		zones = G.gs.zones }
	G.R.timers[#G.R.timers]()
	local v = G.peek()
	eq(v.zoneWindow.result, "EZ_REPLACED"); eq(v.replaced.count, 2); eq(v.replaced.kept, 1)
	layerTeardown()
end)

test("layer: after a refusal, and with another change sent before the answer, the type buttons show the type the zone has", function()
	local G = zoneScene()
	local R = G.R
	G.click(-275, -275)
	-- the probe's zoneUse is the same button
	local r = G.ask("zoneUse", { use = "R" })
	truthy(r.ok, r.error); eq(r.result.event, "hummer_easy_zoning.setUse"); eq(r.result.param.id, 5)
	eq(r.result.param.use, "R"); eq(r.result.sent, true); eq(r.result.ui.zoneWindow.canSetUse, true)
	local seq = r.result.param.seq
	-- refused: the zones as they were
	G.gs = { revision = 1, last = { seq = seq, error = "bad_use" }, zones = G.gs.zones }
	R.timers[#R.timers]()
	eq(useShown(G.zwRender()), "C"); eq(G.agree("refused").selected, 5)
	-- a change, then another before its answer: the second is sent, also
	-- when it names the type read last, and the zones read decide
	local n = #sentCmds
	buttonOf(G.zwRender(), "EZ_USE_I").onClick()
	buttonOf(G.zwRender(), "EZ_USE_C").onClick()
	eq(#sentCmds, n + 2); eq(sentCmds[n + 2].param.use, "C")
	eq(useShown(G.zwRender()), "C")
	-- only the first is through
	local zones = { { id = 5, kind = "auto", node = 1000, radius = 300, town = 7,
		parcels = { { use = "I", poly = G.gs.zones[1].parcels[1].poly } } }, G.gs.zones[2], G.gs.zones[3] }
	G.gs = { revision = 2, last = { seq = sentCmds[n + 1].param.seq }, zones = zones }
	R.timers[#R.timers]()
	eq(useShown(G.zwRender()), "I", "the type it has now")
	eq(G.agree("two").selected, 5)
	layerTeardown()
end)

test("layer: the zone window has its type's picture and Town Zoning's secondary delete with a red trash bin, bottom right", function()
	local G = zoneScene()
	G.click(50, 30)
	local w = G.zwRender()
	local box = paddedBox(w.content)
	-- the type: its picture, then its name
	local typeRow = box.children[1]
	eq(typeRow.children[1].kind, "ImageView")
	eq(typeRow.children[1].path, "::/gui/construction/menu/filter_categories/grass.tga")
	eq(typeRow.children[2].text, "EZ_USE_N")
	-- the delete: last, after a spacer, secondary, with the trash bin in
	-- the negative class and its word
	local last = box.children[#box.children]
	eq(last.children[1].kind, "spacer"); eq(last.children[2].kind, "Button")
	local del = last.children[2]
	eq(classList(del.meta.class), "secondary|hummer-easy-zoning-remove", "40 high as the panel's (layer.css.lua)"); eq(del.content.kind, "Component", "as Town Zoning's")
	local pics = partsOf(del, "ImageView")
	eq(#pics, 1); eq(pics[1].meta.class, "negative"); eq(pics[1].path, "::/gui/entity_window/icons/symbol_trash_bin.tga")
	eq(partsOf(del, "TextView")[1].text, "EZ_REMOVE")
	-- a commercial zone: its town building category
	truthy(G.click(-275, -275))
	w = G.zwRender()
	box = paddedBox(w.content)
	local uses = box.children[1]
	eq(uses.kind, "ToggleButtonGroup", "its type is one of three buttons")
	eq(uses.meta.class, "hummer-easy-zoning-uses", "as the Easy Zoning window's type buttons")
	eq(#uses.buttons, 3); eq(uses.selected, 2); eq(uses.deselectAllowed, false)
	for i, u in ipairs({ "r", "c", "i" }) do
		local b = uses.buttons[i].content
		eq(b.children[1].meta.class, "hummer-easy-zoning-swatch, hummer-easy-zoning-swatch-" .. u)
		eq(b.children[2].text, "EZ_USE_" .. u:upper())
	end
	local pics = partsOf(w.content, "ImageView")
	eq(#pics, 2, "Replace now's bulldozer and the trash bin are the only pictures")
	truthy(pics[1].path:find("symbol_bulldozer.tga", 1, true)); truthy(pics[2].path:find("symbol_trash_bin.tga", 1, true))
	-- a picture only where the type is a line of text: the others are buttons
	local zw = require("hummer_easy_zoning::/gui/easy_zoning/zone_window.lua")
	for _, k in pairs(require(CTL).USE) do eq(zw.TYPE_ICON[k] ~= nil, k == "EZ_USE_N", k) end
	layerTeardown()
end)

-- [計測, 40464]: a tooltip set on an ImageView after it was made, and
-- a window wrapped in LayerLegendWrapper, did not open. Here parts refuse
-- a field set after they are made (R.frozen) and the wrapper raises; both
-- windows draw through, every mode of the panel and every zone type
test("layer: both windows draw with parts that refuse a field set after they are made", function()
	local G = zoneScene()
	local R = G.R
	R.frozen = true
	local ok, e = pcall(G.render)
	eq(ok, true, tostring(e))
	-- the toggles' tooltips given when made, read through the frozen part
	local function snapOf(panel)
		local pad = panel.children[1]
		local line = pad.layout.children[4]
		return line.children[3], line.children[4]
	end
	local snap, clear = snapOf(G.render())
	eq(snap.content.meta.tooltip, "EZ_SNAP"); eq(clear.content.meta.tooltip, "EZ_CLEAR")
	eq(snap.content.kind, "ImageView")
	-- the zone window, by a click on a zone, of two types
	R.frozen = false
	truthy(G.click(50, 30))
	R.frozen = true
	ok, e = pcall(G.zwRender)
	eq(ok, true, tostring(e))
	R.frozen = false
	truthy(G.click(-275, -275))
	R.frozen = true
	ok, e = pcall(G.zwRender); eq(ok, true, tostring(e))
	-- the panel in its other modes
	R.frozen = false
	local panel = G.render()
	buttonOf(panel, "EZ_ADD_AUTO").onClick()
	R.frozen = true
	ok, e = pcall(G.render); eq(ok, true, tostring(e))
	R.frozen = false
	buttonOf(G.render(), "EZ_USE_N").onClick()
	R.frozen = true
	ok, e = pcall(G.render); eq(ok, true, tostring(e))
	-- the guard itself: a field set on a made part raises
	R.rendering = R.rendering + 1
	local made = R.builtin.ImageView{ path = "x" }
	R.rendering = R.rendering - 1
	ok, e = pcall(function() made.meta = { tooltip = "t" } end)
	eq(ok, false); truthy(tostring(e):find(".meta set on a made ImageView", 1, true), tostring(e))
	R.frozen = false
	layerTeardown()
end)

test("layer: neither window's code uses LayerLegendWrapper", function()
	for _, f in ipairs({ "gui/easy_zoning/layer.script.lua", "gui/easy_zoning/zone_window.lua" }) do
		local h = assert(io.open(root .. "/content/" .. f))
		local src = h:read("*a"); h:close()
		-- code only: a comment may name it
		local code = src:gsub("%-%-[^\n]*", "")
		eq(code:find("LayerLegendWrapper", 1, true), nil, f)
	end
end)

test("layer: the zone window's class follows the Easy Zoning window's", function()
	local G = zoneScene()
	local R = G.R
	local CLS = "hummer_easy_zoning.windowClass"
	local DEF, BESIDE = "hummer-easy-zoning-zone-window", "hummer-easy-zoning-zone-window-beside-layer"
	G.visible["hummer_easy_zoning.window"] = true
	G.step(5)
	G.click(50, 30)
	eq(G.peek().zoneWindow.cls, DEF); eq(G.zw().params.cls, DEF)
	-- the towns layer opened: the zone window moves right of both
	G.visible["menu.layers.window"] = true
	G.subj = { ["menu.layers.towns"] = true }
	G.step(5)
	local f = G.fired(CLS)
	eq(f[#f], "hummer-easy-zoning-window-beside-layer")
	R.events[CLS](nil, f[#f])
	eq(G.peek().zoneWindow.cls, BESIDE); eq(G.zw().params.cls, BESIDE)
	eq(G.zwRender().meta.class, BESIDE)
	eq(R.wapi.live[ZONE_WINDOW], 1, "still one window")
	eq(G.peek().zoneWindow.zone, 6)
	-- closed again: back to the default place
	G.visible["menu.layers.window"] = nil
	G.step(5)
	f = G.fired(CLS)
	R.events[CLS](nil, f[#f])
	eq(G.zw().params.cls, DEF)
	layerTeardown()
end)

test("layer: no window api, or an addWindow that raises: no window, the error read, the zone still edited", function()
	for _, how in ipairs({ "noWapi", "wapiFail" }) do
		local G = zoneScene()
		local R = G.R
		R[how] = true
		truthy(G.click(50, 30), how)
		local v = G.peek()
		eq(v.mode, "edit", how); eq(v.selected, 6, how)
		eq(v.zoneWindow.open, false, how); truthy(type(v.zoneWindow.err) == "string", how .. ": err")
		eq(G.zw(), nil, how)
		-- the points can still be edited
		local n = #sentCmds
		G.step(2)
		truthy(G.right(100, 60), how)
		eq(sentCmds[n + 1].event, "hummer_easy_zoning.delPoint", how)
		-- the failure logged once, not on every refresh
		local logged = 0
		for _, l in ipairs(G.printed) do if tostring(l):find("zone window") then logged = logged + 1 end end
		R.timers[#R.timers](); R.timers[#R.timers]()
		local again = 0
		for _, l in ipairs(G.printed) do if tostring(l):find("zone window") then again = again + 1 end end
		eq(again, logged, how .. ": not logged again")
		truthy(logged >= 1, how .. ": logged")
		layerTeardown()
	end
end)

-- the panel's rules. The swatches in the
-- zones' own colours (game.COLORS), the primary across the window less
-- the padding, the two groups' buttons of even widths; no "_" in a selector
test("css: the swatches in the zone colours, the primary's width, the groups' even buttons", function()
	local game = require(P .. "game.lua")
	local env = loadContent("gui/easy_zoning/layer.css.lua")
	-- the order kept too: vanilla's makeAdder lists the rules as written
	-- (stylesheetutil.lua add, table.insert), and of two rules as strong
	-- the later one is the one seen
	local order = {}
	env.require = function() return { makeAdder = function(res) return function(sel, st) res[sel] = st; order[#order + 1] = sel end end } end
	local d = env.data()
	local at = {}
	for i, sel in ipairs(order) do at[sel] = i end
	for sel in pairs(d) do eq(sel:find("_", 1, true), nil, "no _ in " .. sel) end
	for _, u in ipairs({ "R", "C", "I", "N" }) do
		local st = d["R::Component!hummer-easy-zoning-swatch-" .. u:lower()]
		truthy(st, "swatch " .. u)
		for k = 1, 3 do eq(st.backgroundColor[k], game.COLORS[u][k], u .. " " .. k) end
		eq(st.backgroundColor[4], 1)
	end
	local sw = d["R::Component!hummer-easy-zoning-swatch"]
	eq(table.concat(sw.minSize, ","), "4,18"); eq(table.concat(sw.maxSize, ","), "4,18")
	eq(d["Button!hummer-easy-zoning-auto"].minSize[1], 420 - 2 * 12)
	-- the hint's right edge on the primary's: vanilla's 380 box
	-- (content_card.css.lua 230) widened to 396 less its own padding 4 + 4,
	-- the text by the same 8 (324 + 8); only inside the legend
	local hint = d["R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp"]
	truthy(hint, "the hint's box")
	eq(table.concat(hint.size, ","), (420 - 2 * 12 - 8) .. ",-1"); eq(table.concat(hint.maxSize, ","), "388,-1")
	local ht = d["R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp TextView!info-hint-text!icon"]
	truthy(ht, "the hint's text")
	eq(table.concat(ht.size, ","), "332,-1"); eq(table.concat(ht.maxSize, ","), "332,-1")
	truthy(d["ToggleButtonGroup!hummer-easy-zoning-uses ToggleButton"].minSize[1] > 0)
	truthy(d["ToggleButtonGroup!hummer-easy-zoning-shapes ToggleButton"].minSize[1] > 0)
	-- the single toggles: off, vanilla's BaseMedium ground
	-- with the secondary's AccentDark border (default.css.lua 104-119, its
	-- hover and active); on, the checked ground with no border
	local T = "ToggleButton!hummer-easy-zoning-toggle"
	local none = { 0, 0, 0, 0 }
	for sel, want in pairs({
		["!unchecked"] = { 0.2025, 0.32625, 0.45, 1 },          -- AccentDark
		["!unchecked:hover"] = { 0.3575, 0.50375, 0.65, 1 },    -- its hover
		["!unchecked:active"] = { 0.275, 0.4125, 0.55, 1 },     -- its active
		["!checked"] = none, ["!checked:hover"] = none, ["!checked:active"] = none,
	}) do
		local st = d[T .. sel]
		truthy(st, "the toggle's rule " .. sel)
		for k = 1, 4 do truthy(math.abs(st.borderColor[k] - want[k]) < 1e-4, sel .. " " .. k) end
		for k in pairs(st) do eq(k, "borderColor", "only the border: " .. sel) end
	end
	-- no :disabled rule: the toggles are always enabled (greyed by the
	-- class disabled below), so one would never match
	eq(d[T .. "!unchecked:disabled"], nil); eq(d[T .. "!checked:disabled"], nil)
	-- clear while R, C or I is drawn: enabled (for its tooltip) with the
	-- class disabled, grey as vanilla greys a disabled ToggleButton
	-- (builtin.css.lua 243-274: NeutralMedium ground, NeutralLight when
	-- checked, the icon NeutralDark; vanilla sets no border, ours stays
	-- NeutralDark off). The same
	-- with the pointer on it or pressing it: it is enabled, so vanilla's
	-- and our :hover and :active match too; these are written after them
	local grey = { 0.301961, 0.301961, 0.301961, 1 }  -- NeutralDark #4d4d4d
	local mid = { 0.501961, 0.501961, 0.501961, 1 }   -- NeutralMedium #808080
	local light = { 0.701961, 0.701961, 0.701961, 1 } -- NeutralLight #b3b3b3
	local function near(got, want, what)
		truthy(got, what)
		for k = 1, 4 do truthy(math.abs(got[k] - want[k]) < 1e-4, what .. " " .. k) end
	end
	for _, st in ipairs({ "", ":hover", ":active" }) do
		local u = d[T .. "!unchecked!disabled" .. st]
		truthy(u, "unchecked!disabled" .. st)
		near(u.borderColor, grey, "unchecked!disabled" .. st .. " border")
		near(u.backgroundColor1, mid, "unchecked!disabled" .. st .. " ground")
		local c = d[T .. "!checked!disabled" .. st]
		truthy(c, "checked!disabled" .. st)
		near(c.borderColor, none, "checked!disabled" .. st .. " border")
		near(c.backgroundColor1, light, "checked!disabled" .. st .. " ground")
		for _, other in ipairs({ "!unchecked", "!unchecked:hover", "!unchecked:active", "!checked", "!checked:hover", "!checked:active" }) do
			truthy(at[T .. "!unchecked!disabled" .. st] > at[T .. other], "unchecked!disabled" .. st .. " after " .. other)
			truthy(at[T .. "!checked!disabled" .. st] > at[T .. other], "checked!disabled" .. st .. " after " .. other)
		end
	end
	near(d[T .. "!disabled > FloatingLayout ImageView"].color, grey, "the icon")
end)

-- the heights and gaps (the user: "ボタン高さがバラバラなので統一して
-- ください。縦のマージンも。"): every button and toggle 40 high outside,
-- vanilla's padding 8 (builtin.css.lua 140-145) around its row icon 24,
-- so the minSize, inside the padding, is 24 high. The rows 8 apart as
-- vanilla's vertical rows' innerSpacing; the heading and the size line 4
-- from what they head. Our vertical box is a bare BoxLayout (no class
-- takes there), so the gaps are margins of its parts: each below the
-- part above, as the hint is vanilla's and takes no class of ours
test("css: every button 40 high, the rows 8 apart, the heading and the size line 4", function()
	local env = loadContent("gui/easy_zoning/layer.css.lua")
	env.require = function() return { makeAdder = function(res) return function(sel, st) res[sel] = st end end } end
	local d = env.data()
	local function is(sel, key, want)
		truthy(d[sel], "a rule " .. sel)
		eq(table.concat(d[sel][key] or {}, ","), want, sel .. " " .. key)
	end
	is("Button!hummer-easy-zoning-auto", "minSize", "396,24")
	is("ToggleButtonGroup!hummer-easy-zoning-uses ToggleButton", "minSize", "88,24")
	is("ToggleButtonGroup!hummer-easy-zoning-shapes ToggleButton", "minSize", "80,24")
	is("ToggleButton!hummer-easy-zoning-toggle", "minSize", "24,24")
	-- the zone window's Remove as the panel's buttons
	is("Button!hummer-easy-zoning-remove", "minSize", "-1,24")
	-- Auto 8 above the heading, the heading 4 above the uses
	is("TextView!hummer-easy-zoning-heading", "margin", "8,0,4,0")
	eq(d["ToggleButtonGroup!hummer-easy-zoning-uses"], nil, "the uses' gaps are the heading's and the draw row's")
	-- the draw row (a bare horizontal BoxLayout): its parts 8 below the
	-- uses and 8 above the hint or the size line
	is("ToggleButtonGroup!hummer-easy-zoning-shapes", "margin", "8,0,8,0")
	is("ToggleButton!hummer-easy-zoning-toggle", "margin", "8,0,8,4")
	-- the size line 4 above the hint
	is("TextView!hummer-easy-zoning-size", "margin", "0,0,4,0")
	-- below the hint, on the parts below it (the hint takes no class of
	-- ours): the reason 8 below the hint, the waiting line 4 below the
	-- reason (a pair of state lines, vanilla's paragraph gap 4), or 8
	-- below the hint when no reason is shown
	is("TextView!hummer-easy-zoning-why", "margin", "8,0,0,0")
	is("TextView!hummer-easy-zoning-waiting-after-why", "margin", "4,0,0,0")
	is("TextView!hummer-easy-zoning-waiting", "margin", "8,0,0,0")
	-- the state lines wrap inside the legend's padding (e2e: the red
	-- reason ran on one line past the window's right edge): textAutoWrap
	-- and a width, as vanilla's hint text (content_card.css.lua 229-240)
	-- and its red line (paradox.css.lua 45-48). 396 = 420 - 2 * 12, the
	-- Auto button's minSize and the hint's box with its padding 388 + 8
	for _, cl in ipairs({ "why", "waiting", "waiting-after-why" }) do
		local sel = "TextView!hummer-easy-zoning-" .. cl
		eq(d[sel] and d[sel].textAutoWrap, true, sel .. " wraps")
		is(sel, "size", "396,-1"); is(sel, "maxSize", "396,-1")
		eq(d[sel].size[1], d["Button!hummer-easy-zoning-auto"].minSize[1], sel .. " as wide as Auto")
		eq(d[sel].size[1], d["R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp"].size[1] + 8,
			sel .. " to the hint's right edge")
	end
	-- the zone window: its Remove row 8 below the type row
	is("Button!hummer-easy-zoning-remove", "margin", "8,0,0,0")
	is("Button!hummer-easy-zoning-replace", "minSize", "-1,24"); is("Button!hummer-easy-zoning-replace", "margin", "8,0,0,0")
	-- the hint gets no margin of ours: the gap above it is the part's above
	for sel, st in pairs(d) do
		if sel:find("info-hint", 1, true) then eq(st.margin, nil, "no margin on " .. sel) end
	end
end)

-- e2e: with the large text size the English words of the four uses were cut.
-- Every use's button has room for its word, the four fill the row, and what
-- was as wide as the window still is; the small size has no rule of its own
test("css: with the larger text sizes the window widens so the four uses' words fit", function()
	local env = loadContent("gui/easy_zoning/layer.css.lua")
	local d, at, n = {}, {}, 0
	env.require = function() return { makeAdder = function() return function(sel, st) n = n + 1; d[sel] = st; at[sel] = n end end } end
	env.data()
	-- the widest word, Commercial: Lato's advance width, 5.2 em
	-- (Japanese 建設禁止 is 4 em)
	local EM = 72.7 / 14
	local function rule(font, sel)
		local st = d[font .. sel]
		truthy(st, font .. sel)
		truthy(at[font .. sel] > at[sel], font .. sel .. " after the small one")
		return st
	end
	for font, px in pairs({ ["!font-medium "] = 17, ["!font-large "] = 19 }) do
		local use = rule(font, "ToggleButtonGroup!hummer-easy-zoning-uses ToggleButton").minSize
		eq(use[2], 24, "as high as at small")
		local outer = use[1] + 2 * 8
		local need = 8 + 4 + 6 + 4 + EM * px + 8
		truthy(outer >= need + 2, font .. "a use " .. outer .. " for " .. need)
		local wide = rule(font, "Window!hummer-easy-zoning-window").size[1]
		local inner = wide - 2 * 12
		eq(4 * outer, inner, font .. "the four fill the row")
		eq(rule(font, "Window!hummer-easy-zoning-window-beside-layer").size[1], wide)
		eq(rule(font, "Window!hummer-easy-zoning-zone-window").margin[4], 80 + wide + 10)
		eq(rule(font, "Window!hummer-easy-zoning-zone-window-beside-layer").margin[4], 510 + wide + 10)
		eq(rule(font, "Window!hummer-easy-zoning-zone-window").margin[1], 64)
		eq(rule(font, "Window!hummer-easy-zoning-zone-window-beside-layer").margin[1], 64)
		eq(table.concat(rule(font, "Button!hummer-easy-zoning-auto").minSize, ","), inner .. ",24")
		for _, l in ipairs({ "why", "waiting", "waiting-after-why" }) do
			local st = rule(font, "TextView!hummer-easy-zoning-" .. l)
			eq(st.size[1], inner); eq(st.maxSize[1], inner)
		end
		local hint = "R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp"
		eq(rule(font, hint).size[1], inner - 8); eq(d[font .. hint].maxSize[1], inner - 8)
		local ht = hint .. " TextView!info-hint-text!icon"
		eq(rule(font, ht).size[1], inner - 64); eq(d[font .. ht].maxSize[1], inner - 64)
	end
	for sel in pairs(d) do
		eq(sel:find("!font-small", 1, true), nil, "small keeps the plain rules")
		eq(sel:find("_", 1, true), nil, "no _ in " .. sel)
	end
end)

-- the places layer.css.lua gives the windows' classes; only
-- margin, gravity and size (vanilla 40464 layers.css.lua: the layer
-- windows at {30, 0, 0, 80}, 420 wide). The zone window is right of the
-- Easy Zoning window: 510 = 80 + 420 + 10, 940 = 510 + 420 + 10
-- (as Town Zoning places its two)
test("css: the windows at the layer window's place or right of it; the zone window right of them", function()
	local env, created = loadContent("gui/easy_zoning/layer.css.lua")
	eq(#created, 1); eq(created[1], "data")
	env.require = function(p)
		eq(p, "::/gui/main/stylesheetutil.lua")
		return { makeAdder = function(res) return function(sel, st) res[sel] = st end end }
	end
	local d = env.data()
	-- the panel's own rules (the next test) are not places
	for sel in pairs(d) do
		-- the larger text sizes have a test of their own
		if sel:find("!font-", 1, true) or sel:find("easy-zoning-auto", 1, true) or sel:find("info-hint", 1, true) or sel:find("swatch", 1, true) or sel:find("ToggleButtonGroup", 1, true) or sel:find("easy-zoning-toggle", 1, true) or sel:find("easy-zoning-heading", 1, true) or sel:find("easy-zoning-size", 1, true) or sel:find("easy-zoning-remove", 1, true) or sel:find("easy-zoning-replace", 1, true) or sel:find("easy-zoning-why", 1, true) or sel:find("easy-zoning-waiting", 1, true) then d[sel] = nil end
	end
	local n = 0
	for _ in pairs(d) do n = n + 1 end
	eq(n, 5, "four windows and the legend's padding")
	-- vanilla's R::LayerLegendWrapper padding (layers.css.lua 121), on the
	-- Component both windows' content is in (not the wrapper)
	local pad = d["R::Component!hummer-easy-zoning-legend"]
	eq(table.concat(pad.padding, ","), "12,12,12,12")
	for k in pairs(pad) do eq(k, "padding") end
	d["R::Component!hummer-easy-zoning-legend"] = nil
	local def, beside = d["Window!hummer-easy-zoning-window"], d["Window!hummer-easy-zoning-window-beside-layer"]
	local zw, zwb = d["Window!hummer-easy-zoning-zone-window"], d["Window!hummer-easy-zoning-zone-window-beside-layer"]
	truthy(def and beside and zw and zwb)
	eq(table.concat(def.margin, ","), "64,0,0,80"); eq(table.concat(beside.margin, ","), "64,0,0,510")
	eq(table.concat(zw.margin, ","), "64,0,0,510"); eq(table.concat(zwb.margin, ","), "64,0,0,940")
	for sel, st in pairs(d) do
		eq(table.concat(st.gravity, ","), "0,0", sel)
		eq(table.concat(st.size, ","), "420,-1", sel)
		for k in pairs(st) do
			truthy(k == "margin" or k == "gravity" or k == "size", "only margin, gravity and size: " .. k)
		end
	end
end)

-- the game sends no notice of a refusal, so the window keeps it over a close: one
-- that comes while it is closed, or before the close, shows when it opens
-- again; a mode button, the next confirm and a load drop it.
test("layer: a refusal that comes while closed, or before the close, shows when the window opens again", function()
	local G = layerSetup()
	local R = G.R
	local T = api.gui.mouse.Event.Type
	G.gs = { revision = 1, zones = {}, last = {} }
	local function open()
		G.render()
		R.mounts[#R.mounts]()
		return G.render()
	end
	local function close() R.unmounts[#R.unmounts]() end
	-- "Add at a junction" on node 1000 at 300 m: the seq sent
	local function confirm()
		buttonOf(G.render(), "EZ_ADD_AUTO").onClick()
		local sel = G.action().children[1]
		local function click(x, y)
			sel.onProcessMouseEvent({ type = T.Pressed, button = 0, x = x, y = y })
			sel.onProcessMouseEvent({ type = T.Released, button = 0, x = x, y = y })
			sel.onProcessMouseEvent({ type = T.Clicked, button = 0, x = x, y = y })
		end
		local n = #sentCmds
		sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 3, y = 4 })
		click(3, 4)
		sel.onProcessMouseEvent({ type = T.Moved, button = 0, x = 300, y = 0 })
		click(300, 0)
		eq(#sentCmds, n + 1, "the add is sent")
		eq(sentCmds[#sentCmds].event, "hummer_easy_zoning.add")
		return sentCmds[#sentCmds].param.seq
	end
	local function refused(seq) return { revision = 1, zones = {}, last = { ok = false, why = "town_has_zone", town = 7, seq = seq } } end
	local WHY = "^EZ_WHY_TOWN_HAS_ZONE$"

	-- (a) confirm, close before the answer, the refusal comes: shown on opening
	open()
	local seq = confirm()
	close()
	G.gs = refused(seq)
	local panel = open()
	truthy(hasText(panel, WHY), "an answer that came while closed shows on opening")
	eq(G.ask("view").result.ui.why, "town_has_zone")
	-- (b) read open, then closed: shown again, more than once
	close(); panel = open(); truthy(hasText(panel, WHY), "again after a close")
	close(); panel = open(); truthy(hasText(panel, WHY), "and again")
	-- a mode button moves past it: a close does not bring it back
	buttonOf(panel, "EZ_ADD_AUTO").onClick()
	buttonOf(G.render(), "EZ_AUTO_CANCEL").onClick()
	panel = G.render(); eq(hasText(panel, "EZ_WHY_"), false, "moved past")
	close(); panel = open(); eq(hasText(panel, "EZ_WHY_"), false, "not back after the player moved past")

	-- (b) through the timer: the answer read while open, then a close
	seq = confirm()
	G.gs = refused(seq)
	R.timers[#R.timers]()
	panel = G.render(); truthy(hasText(panel, WHY), "the answer read open")
	close(); panel = open(); truthy(hasText(panel, WHY), "kept over the close")
	-- the next confirm drops it, before its own answer comes
	seq = confirm()
	close(); panel = open(); eq(hasText(panel, "EZ_WHY_"), false, "an old reason is not shown for a new try")
	-- a success shows nothing, open or closed
	close()
	G.gs = { revision = 2, zones = {}, last = { ok = true, seq = seq } }
	panel = open(); eq(hasText(panel, "EZ_WHY_"), false, "a success: no text")

	-- a load (the button mounted again) forgets a kept refusal and the wait
	seq = confirm()
	close()
	local m = #R.mounts
	G.d.LayerButton()
	for i = m + 1, #R.mounts do R.mounts[i]() end
	G.gs = refused(seq)
	panel = open(); eq(hasText(panel, "EZ_WHY_"), false, "a load: the game before's answer is not taken")
	close()
	layerTeardown()
end)

test("layer: the migration dialog opens in the default window api and sends the answer", function()
	resetMap(); addCross()
	local R, ug = fakeReact()
	local added, removed = {}, 0
	local wapi = {
		addWindow = function(r, key, params) added[#added + 1] = { r = r, key = key, params = params } end,
		removeWindow = function() removed = removed + 1 end,
	}
	local base = ug
	local globals = base("::/gui/main/game_react_globals.tl")
	globals.getDefaultWindowApi = function() return wapi end
	ug = function(path)
		if path == "::/gui/menu/dialog_react_util.tl" then return { DialogWindow = "DW" } end
		return base(path)
	end
	local zonesMod = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	local own = zonesMod.newState()
	local tz = { version = 2, zones = { { id = 1, code = "R", points = { { 0, 0 }, { 10, 0 }, { 10, 10 } } } } }
	api.engine.system.gameScriptSystem = {
		getEntityForGameScript = function(name)
			if name == "hummer_easy_zoning::/game_mechanics/easy_zoning/zoning.gs" then return 900 end
			if name == "stombor_zoning::/game_mechanics/stombor_zoning/zoning.gs" then return 901 end
			error("no script " .. name)
		end,
	}
	map[900] = { [CT.GAME_SCRIPT] = { state = own } }
	map[901] = { [CT.GAME_SCRIPT] = { state = tz } }
	api.cmd.makeScriptingSendEventCmd = function(src, mod, name, param) return { event = name, param = param } end
	local env = loadContent("gui/easy_zoning/layer.script.lua")
	env.ug_require = ug
	-- the dialog module reads base's recipe through the global ug_require
	local oldUg = rawget(_G, "ug_require")
	ug_require = ug
	local printed = {}
	env.print = function(l) printed[#printed + 1] = l end
	local d = env.data()
	d.LayerButton()
	for _, f in ipairs(R.mounts) do f() end
	local step = R.timers[2]
	step()
	eq(#added, 1, printed[1]); eq(added[1].r, "DW"); eq(added[1].key, "hummer_easy_zoning.migrate")
	eq(added[1].params.closeOnPressOutside, false); eq(added[1].params.onBackChoiceIndex, nil)
	truthy(added[1].params.displayText:find("EZ_MIG_LINE", 1, true) or added[1].params.displayText:find("Town Zoning"),
		added[1].params.displayText)
	-- a button: onClose, then onClick
	local n = #sentCmds
	added[1].params.onClose()
	added[1].params.choices[1].onClick()
	added[1].params.choices[1].onClick()
	eq(#sentCmds, n + 1, "one answer")
	eq(sentCmds[#sentCmds].event, "hummer_easy_zoning.migrate"); eq(sentCmds[#sentCmds].param.answer, "add")
	eq(#sentCmds[#sentCmds].param.zones, 1)
	eq(removed, 2, "one before the open, one on close")
	step(); eq(#added, 1, "once per session")
	-- the game script has answered: a new mount looks again and is done
	own.migrated = { answer = "add" }
	for _, f in ipairs(R.mounts) do f() end
	step(); eq(#added, 1)
	-- no window api at all: logged, nothing raised
	own.migrated = nil
	globals.getDefaultWindowApi = nil
	for _, f in ipairs(R.mounts) do f() end
	step(); step()
	eq(#added, 1)
	local logged = 0
	for _, l in ipairs(printed) do if l:find("migrate") then logged = logged + 1 end end
	eq(logged, 1, "one line, not one per look: " .. table.concat(printed, " | "))
	ug_require = oldUg
end)

------------------------------------------------------------------------
-- the probe's commands (remote_probe_ext.lua)
------------------------------------------------------------------------

-- a probe ctx: sendCommand calls back on the next "frame" (tick()), the
-- clock moves 0.5 s a frame
local function fakeCtx()
	local c = { timeout = 20, t = 0, sent = {}, later = {}, logs = {} }
	c.array = function(t) return t end
	c.appTime = function() return c.t end
	c.log = function(m) c.logs[#c.logs + 1] = m end
	c.defer = function()
		c.deferred = true
		return function(res, why) c.res, c.why, c.done = res, why, true end
	end
	c.sendCommand = function(cmd, cb)
		c.sent[#c.sent + 1] = cmd
		if cb then c.later[#c.later + 1] = cb end
		return true
	end
	c.tick = function(before)
		c.t = c.t + 0.5
		if before then before() end
		local cbs = c.later
		c.later = {}
		for _, cb in ipairs(cbs) do cb() end
	end
	return c
end

local function loadExt()
	local _, created, ext = loadContent("remote_probe_ext.lua")
	eq(#created, 0, "no global")
	ext._test.reset()
	local store, gstate = {}, nil
	local E = ext._test.env
	E.state = function() return gstate end
	E.getData = function(k) return store[k] end
	E.setData = function(k, v) store[k] = v; return true end
	E.wallTime = function() return 1000 end
	E.eventCmd = function(name, param) return { event = name, param = param } end
	E.tickCmd = function() return { tick = true } end
	return ext, store, function(s) gstate = s end
end

test("probe ext: reads with no state, a zone, its points, stats, dump, ui", function()
	local ext, store, setState = loadExt()
	local C = ext.commands
	eq(ext.api, 1)
	for name, c in pairs(C) do
		truthy(type(c.run) == "function" and type(c.description) == "string", name)
		eq(c.tag, (name:find("^e2e%.") or name:find("^ui%.") or name == "layer.open") and "changes" or "reads", name)
	end
	truthy(C["ui.click"] and C["ui.drag"] and C["e2e.delPoint"], "one command per op")
	truthy(C.preview and C["layer.open"] and not C["ui.preview"] and not C["ui.layer"], "own names")
	local ctx = fakeCtx()
	local r, why = C.state.run({}, ctx)
	eq(r, nil); truthy(why:find("no game script state"))
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	local s = zones.newState()
	zones.addN(s, require("hummer_easy_zoning::/easy_zoning/input.lua").rect({ 0, 0 }, { 40, 30 }))
	setState(s)
	r = C.state.run({}, ctx)
	eq(#r.zones, 1); eq(r.zones[1].kind, "N"); eq(r.zones[1].w, 40); eq(r.zones[1].h, 30)
	r = C.zone.run({ id = r.zones[1].id }, ctx)
	eq(r.zone.kind, "N"); eq(#r.points, 4)
	r, why = C.zone.run({}, ctx); eq(r, nil); truthy(why:find("needs id"))
	r, why = C.zone.run({ id = 99 }, ctx); eq(r, nil); truthy(why:find("no zone 99"))
	r, why = C.trace.run({ id = 99 }, ctx); eq(r, nil); truthy(why:find("no trace"))
	-- the clock record, to compare gameTime with the dt sum in the e2e
	s.clock = { src = "gameTime", gameTime = 61000, gameTime0 = 60800, updateCount = 305, dtSum = 61 }
	r = C.state.run({}, ctx); eq(r.clock.gameTime, 61000); eq(r.clock.dtSum, 61); eq(r.clock.updateCount, 305)
	r = C.stats.run({}, ctx); eq(r.queue, 0); truthy(type(r.stats) == "table"); eq(r.clock.src, "gameTime")
	r = C.dump.run({}, ctx)
	eq(r.revision, s.revision); eq(#r.zones, 1); eq(r.clock.gameTime0, 60800)
	truthy(ctx.logs[1]:find("^%[EasyZoning%] dump "), "dump in the log")
	r = C.ui.run({}, ctx); eq(r.written, false)
	store["hummer_easy_zoning.e2e.rep"] = { ui = { open = true, mode = "auto" }, wall = 999 }
	r = C.ui.run({}, ctx); eq(r.written, true); eq(r.ui.mode, "auto")
	eq(ctx.deferred, nil, "reads answer at once")
	-- the diag counts, in state and in the dump
	eq(C.state.run({}, ctx).diag, nil, "no diag before the first save")
	s.diag = { updPos = 4, updZero = 2, curReread = 3, rereadRawSaveN = 7, rereadSavedN = 8, lastError = "x" }
	r = C.state.run({}, ctx)
	eq(r.diag.updPos, 4); eq(r.diag.curReread, 3); eq(r.diag.rereadSavedN, 8); eq(r.diag.lastError, "x")
	r = C.dump.run({}, ctx); eq(r.diag.updZero, 2)
	-- the watch's read-out, in state and in the dump
	s.watchStat = { t = 12, ms = 1.5, msMax = 3, zones = 2, of = 5, buildings = 40, sites = 1, sent = 1, left = 2, maxFrom = 0,
		listMs = 0.5, readMs = 0.75 }
	r = C.state.run({}, ctx)
	eq(r.watch.ms, 1.5); eq(r.watch.buildings, 40); eq(r.watch.of, 5); eq(r.watch.left, 2); eq(r.watch.maxFrom, 0)
	eq(r.watch.listMs, 0.5); eq(r.watch.readMs, 0.75); eq(r.watch.sites, 1)
	r = C.dump.run({}, ctx); eq(r.watch.zones, 2); eq(r.watch.readMs, 0.75)
	-- the last auto zone's cost, in state and in the dump
	eq(C.state.run({}, ctx).build, nil, "no build before the first auto zone")
	s.build = { t = 12, radius = 2000, readR = 2828.4, edges = 180, buildings = 900, ok = true, ms = 310,
		netMs = 120, buildingsMs = 90, makeMs = 100 }
	r = C.state.run({}, ctx)
	eq(r.build.radius, 2000); eq(r.build.edges, 180); eq(r.build.buildings, 900); eq(r.build.ms, 310)
	eq(r.build.makeMs, 100)
	r = C.dump.run({}, ctx); eq(r.build.netMs, 120); eq(r.build.ok, true)
	-- the removals sent and the second sends: s.sent, sentOnce and each Lua
	-- state's own counts (watchLocal) in state, the counts in stats, how
	-- many are remembered and watchLocal in the dump
	s.sent = { ["101"] = 11 }; s.sentOnce = { ["101"] = { t = 11, x = 1, y = 2 }, ["99"] = { t = 2, x = 3, y = 4, built = 5 } }
	s.watchLocal = { a1 = { sent = 2, again = 1, t = 11 } }
	s.stats.sends = { sent = 3, held = 5, again = 1 }
	r = C.state.run({}, ctx)
	eq(r.sent["101"], 11); eq(r.sentOnce["99"].t, 2); eq(r.sentOnce["99"].built, 5); eq(r.watchLocal.a1.again, 1)
	r = C.stats.run({}, ctx); eq(r.stats.sends.sent, 3); eq(r.stats.sends.held, 5); eq(r.stats.sends.again, 1)
	r = C.dump.run({}, ctx); eq(r.sent, 1); eq(r.sentOnce, 2); eq(r.watchLocal.a1.sent, 2)
	-- not tables (a save gone wrong): the dump counts none
	s.sent = "x"; s.sentOnce = nil
	r = C.dump.run({}, ctx); eq(r.sent, 0); eq(r.sentOnce, 0)
end)

test("probe ext: e2e.* sends the event with seq and answers with state.last", function()
	local ext, _, setState = loadExt()
	local C = ext.commands
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	local s = zones.newState()
	setState(s)
	-- bad arguments: nothing sent
	local ctx = fakeCtx()
	local r, why = C["e2e.add"].run({}, ctx)
	eq(r, nil); truthy(why:find("node")); eq(#ctx.sent, 0)
	r, why = C["e2e.move"].run({ id = 1, p = { 1, 2 } }, ctx)
	eq(r, nil); truthy(why:find("needs id, i")); eq(#ctx.sent, 0)
	-- answered after two frames
	C["e2e.addN"].run({ p1 = { 0, 0 }, p2 = { 40, 30 } }, ctx)
	eq(ctx.sent[1].event, "hummer_easy_zoning.addN")
	local seq = ctx.sent[1].param.seq
	eq(seq, 1000 * 1000 + 1)
	eq(ctx.sent[2].tick, true, "waits with the tick")
	ctx.tick()
	eq(ctx.done, nil, "not yet")
	ctx.tick(function()
		zones.addN(s, require("hummer_easy_zoning::/easy_zoning/input.lua").rect({ 0, 0 }, { 40, 30 }))
		s.last.seq = seq
	end)
	eq(ctx.done, true); eq(ctx.res.ok, true); eq(ctx.res.seq, seq); eq(#ctx.res.zones, 1)
	-- a refusal is an answer too, not an error
	ctx = fakeCtx()
	C["e2e.delPoint"].run({ id = 1, i = 1 }, ctx)
	eq(ctx.sent[1].param.i, 1); eq(ctx.sent[1].param.seq, seq + 1)
	ctx.tick(function() s.last = { ok = false, why = "too_few", seq = seq + 1 } end)
	eq(ctx.res.ok, false); eq(ctx.res.why, "too_few")
	-- the snap flag only when given as true; addPoint keeps j
	ctx = fakeCtx()
	C["e2e.addPoint"].run({ id = 1, i = 2, j = 3, p = { 5, 6 }, snap = "yes" }, ctx)
	eq(ctx.sent[1].param.snap, false); eq(ctx.sent[1].param.j, 3)
	-- no answer within the limit: queued, not an error
	for _ = 1, 40 do if not ctx.done then ctx.tick() end end
	eq(ctx.done, true); eq(ctx.res.queued, true); truthy(ctx.res.note:find("last.seq"))
	truthy(ctx.t <= 11, "gave up within EVENT_WAIT")
end)

test("probe ext: ui.* through the mailbox: report, refusal, nobody there", function()
	local ext, store = loadExt()
	local C = ext.commands
	local proto = require("hummer_easy_zoning::/gui/easy_zoning/e2e_proto.lua")
	local REQ, REP = proto.REQ_KEY, proto.REP_KEY
	local ctx = fakeCtx()
	local r, why = C["ui.click"].run({}, ctx)
	eq(r, nil); truthy(why:find("needs p")); eq(store[REQ], nil, "nothing written")
	-- the window takes it on the next frame
	C["ui.click"].run({ p = { 412, -31 } }, ctx)
	local req = store[REQ][1]
	eq(req.op, "click"); eq(req.args.p[1], 412); eq(req.wall, 1000)
	ctx.tick(function()
		store[REP] = { reports = { { seq = req.seq, op = "click", ok = true, result = { mode = "auto" } } }, done = req.seq }
	end)
	eq(ctx.done, true); eq(ctx.res.result.mode, "auto"); eq(ctx.res.seq, req.seq)
	-- a refusal from the window is an error answer
	ctx = fakeCtx()
	C["ui.select"].run({ id = 7 }, ctx)
	local req2 = store[REQ][#store[REQ]]
	eq(req2.op, "select")
	ctx.tick(function()
		store[REP] = { reports = { { seq = req2.seq, op = "select", ok = false, error = "no zone 7" } } }
	end)
	eq(ctx.res, nil); eq(ctx.why, "no zone 7")
	-- nobody takes it: the request is taken back
	ctx = fakeCtx()
	C["ui.open"].run({}, ctx)
	local req3 = store[REQ][#store[REQ]]
	for _ = 1, 40 do if not ctx.done then ctx.tick() end end
	eq(ctx.res, nil); truthy(ctx.why:find("no answer from the window"))
	for _, q in ipairs(store[REQ]) do truthy(q.seq ~= req3.seq, "taken back") end
end)

test("probe ext: e2e.add sends option as given; e2e.setUse sends id and use, a wrong use too; ui.rotate, ui.swap and ui.zoneUse are there", function()
	local ext, _, setState = loadExt()
	local C = ext.commands
	setState(require("hummer_easy_zoning::/easy_zoning/zones.lua").newState())
	local function sent(cmd, args)
		local ctx = fakeCtx()
		C[cmd].run(args, ctx)
		return ctx.sent[1]
	end
	eq(sent("e2e.add", { free = { 1, 2 }, option = 5 }).param.option, 5)
	eq(sent("e2e.add", { free = { 1, 2 }, option = "x" }).param.option, "x", "for the game script to leave out")
	eq(sent("e2e.add", { free = { 1, 2 } }).param.option, nil)
	for _, use in ipairs({ "C", "N", "?" }) do
		local ev = sent("e2e.setUse", { id = 3, use = use })
		eq(ev.event, "hummer_easy_zoning.setUse"); eq(ev.param.id, 3); eq(ev.param.use, use)
	end
	eq(sent("e2e.setUse", { use = "C" }), nil, "no id: nothing sent")
	for _, k in ipairs({ "e2e.setUse", "e2e.replace", "ui.rotate", "ui.swap", "ui.zoneUse", "ui.zoneReplace" }) do eq(C[k].tag, "changes", k) end
end)

test("F8 probe ext: e2e.add sends free and its angle as given; the town is the one at free, never p's or the node's", function()
	local ext, _, setState = loadExt()
	local add = ext.commands["e2e.add"]
	local E = ext._test.env
	setState(require("hummer_easy_zoning::/easy_zoning/zones.lua").newState())
	local asked = {}
	E.townAt = function(x, y) asked[#asked + 1] = { x, y }; return x == 10 and 7 or 8 end
	E.nodeXY = function() return { 50, 60 } end
	local function sent(args)
		local ctx = fakeCtx()
		add.run(args, ctx)
		truthy(ctx.sent[1], "sent"); eq(ctx.sent[1].event, "hummer_easy_zoning.add")
		return ctx.sent[1].param
	end
	local q = sent({ free = { 10, 20 }, angle = 0.5, radius = 400 })
	eq(q.free[1], 10); eq(q.free[2], 20); eq(q.angle, 0.5); eq(q.radius, 400); eq(q.town, 7)
	eq(#asked, 1); eq(asked[1][2], 20)
	q = sent({ free = { 10, 20 }, p = { 30, 30 }, node = 1000 })
	eq(q.town, 7); eq(#asked, 2, "free alone is asked")
	-- a broken free goes out as it is, for the game script to refuse
	for _, bad in ipairs({ "x", 3, false, {}, { 1 }, { 0 / 0, 1 } }) do
		q = sent({ free = bad, p = { 30, 30 } })
		eq(q.free, bad); eq(q.town, nil)
	end
	eq(#asked, 2, "no place, no town asked")
	local ctx = fakeCtx()
	add.run({ angle = 0.5 }, ctx); eq(#ctx.sent, 0, "neither node, p nor free")
end)

test("probe ext: e2e.add reads the town at p, else at the node; addN carries clear; waiting in state and stats", function()
	local ext, _, setState = loadExt()
	local C = ext.commands
	local E = ext._test.env
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	local s = zones.newState()
	setState(s)
	local asked = {}
	E.townAt = function(x, y) asked[#asked + 1] = { x, y }; return x > 0 and 7 or nil end
	E.nodeXY = function(n) return n == 1000 and { 50, 60 } or nil end
	local ctx = fakeCtx()
	C["e2e.add"].run({ p = { 10, 20 }, radius = 300 }, ctx)
	eq(ctx.sent[1].param.town, 7); eq(asked[1][1], 10); eq(asked[1][2], 20)
	ctx = fakeCtx()
	C["e2e.add"].run({ node = 1000 }, ctx)
	eq(ctx.sent[1].param.town, 7, "at the node's place"); eq(asked[2][1], 50); eq(asked[2][2], 60)
	-- a node without a place, a point off every town, readers that raise: townless
	ctx = fakeCtx()
	C["e2e.add"].run({ node = 4242 }, ctx)
	eq(ctx.sent[1].param.town, nil); eq(#asked, 2, "no place, nothing asked")
	ctx = fakeCtx()
	C["e2e.add"].run({ p = { -10, 20 } }, ctx)
	eq(ctx.sent[1].param.town, nil)
	E.townAt = function() error("no api") end
	E.nodeXY = function() error("no api") end
	ctx = fakeCtx()
	C["e2e.add"].run({ node = 1000 }, ctx)
	eq(ctx.sent[1].event, "hummer_easy_zoning.add", "still sent"); eq(ctx.sent[1].param.town, nil)
	ctx = fakeCtx()
	C["e2e.add"].run({ p = { 10, 20 } }, ctx)
	eq(ctx.sent[1].param.town, nil)
	-- clear only for a true given
	for _, case in ipairs({ { true, true }, { false, false }, { nil, false }, { "yes", false } }) do
		ctx = fakeCtx()
		C["e2e.addN"].run({ p1 = { 0, 0 }, p2 = { 40, 30 }, clear = case[1] }, ctx)
		eq(ctx.sent[1].param.clear, case[2], tostring(case[1]))
	end
	-- the waiting list, its count in state and stats
	eq(C.state.run({}, ctx).waiting, 0); eq(C.stats.run({}, ctx).waiting, 0)
	s.wait = { ["1-2"] = { key = "1-2", next = 10 }, ["3-4"] = { key = "3-4", next = 20 } }
	local r = C.state.run({}, ctx)
	eq(r.waiting, 2); eq(r.wait["1-2"].next, 10)
	eq(C.stats.run({}, ctx).waiting, 2)
end)

test("probe ext: e2e.addDrawn sends use, poly, clear (true only) and shape; bad args send nothing", function()
	local ext, _, setState = loadExt()
	local C = ext.commands
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	setState(zones.newState())
	truthy(C["e2e.addDrawn"], "listed with the other events")
	truthy(C["e2e.addDrawn"].description:find("use"), "described")
	local ctx = fakeCtx()
	C["e2e.addDrawn"].run({ use = "N", poly = { { 0, 0 }, { 40, 0 }, { 40, 30 } }, clear = true, shape = "poly" }, ctx)
	eq(ctx.sent[1].event, "hummer_easy_zoning.addDrawn")
	local param = ctx.sent[1].param
	eq(param.use, "N"); eq(#param.poly, 3); eq(param.poly[2][1], 40); eq(param.poly[3][2], 30)
	eq(param.clear, true); eq(param.shape, "poly"); truthy(param.seq)
	for _, case in ipairs({ { false, false }, { nil, false }, { "yes", false } }) do
		ctx = fakeCtx()
		C["e2e.addDrawn"].run({ use = "R", poly = { { 0, 0 }, { 40, 0 }, { 40, 30 } }, clear = case[1] }, ctx)
		eq(ctx.sent[1].param.clear, case[2], tostring(case[1])); eq(ctx.sent[1].param.shape, nil)
	end
	-- the game script checks use and the polygon; the probe only needs a list of points
	for _, a in ipairs({ {}, { use = "R" }, { use = "R", poly = "x" }, { use = "R", poly = { { 0, 0 }, "p" } },
		{ use = "R", poly = { { 0, 0 }, { 1 / 0, 1 } } } }) do
		ctx = fakeCtx()
		local r, why = C["e2e.addDrawn"].run(a, ctx)
		eq(r, nil); truthy(type(why) == "string" and why:find("addDrawn")); eq(#ctx.sent, 0)
	end
	-- a hole (a JSON null in the list) is a bad point, not the end of the
	-- list: ipairs would stop there and send the points before it
	for _, poly in ipairs({ { { 0, 0 }, nil, { 40, 30 }, { 0, 30 } }, { [1] = { 0, 0 }, [2] = { 40, 0 }, [4] = { 0, 30 } },
		{ { 0, 0 }, { 40, 0 }, { 40, 30 }, x = { 1, 1 } } }) do
		ctx = fakeCtx()
		local r, why = C["e2e.addDrawn"].run({ use = "R", poly = poly }, ctx)
		eq(r, nil, "a hole"); truthy(type(why) == "string" and why:find("bad_point"), tostring(why)); eq(#ctx.sent, 0)
	end
end)

test("probe ext: an engine answering inside sendCommand ends the wait", function()
	local ext, _, setState = loadExt()
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	setState(zones.newState())
	local ctx = fakeCtx()
	ctx.sendCommand = function(cmd, cb) if cb then cb() end; return true end
	ext.commands["e2e.remove"].run({ id = 1 }, ctx)
	eq(ctx.done, true); eq(ctx.res.queued, true); truthy(ctx.res.note:find("at once"))
end)

test("probe ext: migrate reads the offer; state has migrated; e2e.migrate sends the answer", function()
	local ext, _, setState = loadExt()
	local C = ext.commands
	local E = ext._test.env
	E.readSource = function(mod)
		if mod == "tz" then
			return true, { version = 2, zones = { { id = 1, code = "R", points = { { 0, 0 }, { 10, 0 }, { 10, 10 } } },
				{ id = 2, code = "R", points = { { 0, 0 } } } } }
		end
		return false, nil, "no_mod"
	end
	local ctx = fakeCtx()
	local r = C.migrate.run({}, ctx)
	eq(r.offer, true); eq(#r.sources, 1); eq(r.sources[1].found, 2); eq(r.sources[1].lost, 1)
	eq(r.zones, 1); eq(r.pending, false); eq(r.why.sz, "no_mod")
	E.readSource = function(mod) if mod == "sz" then error("boom") end return false end
	r = C.migrate.run({}, ctx)
	eq(r.offer, false); eq(r.pending, true); eq(r.why.sz, "read_error")
	eq(C.migrate.tag, "reads"); eq(C["e2e.migrate"].tag, "changes"); truthy(C["ui.migrate"], "ui.migrate")
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	local s = zones.newState()
	setState(s)
	eq(C.state.run({}, ctx).migrated, nil)
	s.migrated = { answer = "skip", ids = {} }
	eq(C.state.run({}, ctx).migrated.answer, "skip")
	-- the sends are read in an e2e (a removal sent twice, or not forgotten)
	eq(next(C.state.run({}, ctx).sent), nil)
	s.sent["101@-"] = 12.5
	eq(C.state.run({}, ctx).sent["101@-"], 12.5)
	local why
	r, why = C["e2e.migrate"].run({ answer = "maybe" }, ctx)
	eq(r, nil); truthy(why:find("add, skip or none"))
	ctx = fakeCtx()
	C["e2e.migrate"].run({ answer = "add", zones = { { kind = "N", poly = { { 0, 0 }, { 1, 0 }, { 1, 1 } } } } }, ctx)
	eq(ctx.sent[1].event, "hummer_easy_zoning.migrate"); eq(ctx.sent[1].param.answer, "add")
	eq(#ctx.sent[1].param.zones, 1)
	-- the dialog's ui.migrate needs answer add or skip (the window side)
	ctx = fakeCtx()
	r, why = C["ui.migrate"].run({ answer = "none" }, ctx)
	eq(r, nil); truthy(why:find("add or skip"), why)
end)

test("probe ext: state shows the watch; e2e.watch sends the way, the shift, or both", function()
	local ext, _, setState = loadExt()
	local C = ext.commands
	local zones = require("hummer_easy_zoning::/easy_zoning/zones.lua")
	local s = zones.newState()
	s.pending = { ["5@7"] = { e = 5, built = 7, sends = 9 } }
	s.towns = { ["77"] = { phase = 800, seen = 1, next = 2 } }
	setState(s)
	local v = C.state.run({}, fakeCtx()).watch
	eq(v.pending, 1); eq(v.slow, 1); eq(v.towns[1].town, "77"); eq(v.chosen, "auto")
	eq(C.state.run({}, fakeCtx()).pending["5@7"].e, 5)
	local ctx = fakeCtx()
	C["e2e.watch"].run({ mode = "circle" }, ctx)
	eq(ctx.sent[1].event, "hummer_easy_zoning.e2e.watch"); eq(ctx.sent[1].param.mode, "circle"); eq(ctx.sent[1].param.shift, nil)
	ctx = fakeCtx()
	C["e2e.watch"].run({ shift = 12000 }, ctx)
	eq(ctx.sent[1].param.shift, 12000)
	ctx = fakeCtx()
	local r, why = C["e2e.watch"].run({ mode = "fast" }, ctx)
	eq(r, nil); truthy(why:find("auto, town or circle"), why); eq(#ctx.sent, 0)
	eq(C["e2e.watch"].tag, "changes"); eq(C.state.tag, "reads")
end)

------------------------------------------------------------------------
-- grabbing a point on the screen, with a tilted camera over deep water,
-- where the points could not be grabbed at the place they are drawn
------------------------------------------------------------------------

-- A perspective camera south of zone 6 looking down at it, the ground 20 m
-- under a water at 0 as the measured save had it. The camera of layerSetup
-- looks straight down with a pixel a metre: there the sea bed and the
-- surface are one place, and the defect does not show.
local function tiltCamera(G)
	local W, H, F = 2560, 1440, 4000
	G.ground, G.water = -20, 0
	G.eye, G.center = { 50, -600, 500 }, { 50, 30, 0 }
	local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
	local function axes()
		local e, c = G.eye, G.center
		local f = { c[1] - e[1], c[2] - e[2], c[3] - e[3] }
		local l = math.sqrt(dot(f, f))
		f = { f[1] / l, f[2] / l, f[3] / l }
		local rl = math.sqrt(f[1] ^ 2 + f[2] ^ 2)
		local r = { f[2] / rl, -f[1] / rl, 0 }
		local u = { r[2] * f[3], -r[1] * f[3], r[1] * f[2] - r[2] * f[1] }
		return f, r, u
	end
	local function vec(t) return { x = t[1], y = t[2], z = t[3] } end
	-- a point behind the camera comes out mirrored, as the division gives it
	function G.project(x, y, z)
		local f, r, u = axes()
		local d = { x - G.eye[1], y - G.eye[2], z - G.eye[3] }
		local k = F / dot(d, f)
		return math.floor(W / 2 + k * dot(d, r) + 0.5), math.floor(H / 2 - k * dot(d, u) + 0.5)
	end
	-- the pixel a mark at x, y is seen at: on the water or the ground
	function G.px(x, y) return G.project(x, y, math.max(G.ground, G.water)) end
	local cam = api.gui.camera
	cam.world2Screen = function(v)
		local x, y = G.project(v.x, v.y, v.z)
		return { x = x, y = y }
	end
	cam.screen2World = function(v)
		local f, r, u = axes()
		local a, b = (v.x - W / 2) / F, (H / 2 - v.y) / F
		local t = v.z == 0 and 1 or 100000
		local o = {}
		for k = 1, 3 do o[k] = G.eye[k] + t * (f[k] + a * r[k] + b * u[k]) end
		return vec(o)
	end
	cam.traceToTerrain = function(n, far)
		if G.noTerrain then return nil end
		local t = (G.ground - n.z) / (far.z - n.z)
		if not (t >= 0 and t <= 1) then return nil end
		return { x = n.x + t * (far.x - n.x), y = n.y + t * (far.y - n.y), z = G.ground }
	end
	cam.getEye = function() return vec(G.eye) end
	cam.getCenter = function() return vec(G.center) end
	cam.getSize = function() return { x = W, y = H } end
	map[WORLD][CT.TERRAIN].waterLevel = G.water
	api.engine.terrain = { getHeightAt = function() return G.ground end }
end

-- zone 6 of zoneScene selected under that camera; its points on the
-- screen are 500 px apart sideways and about 190 up and down
local EDIT = "hummer_easy_zoning_edit"
local function tiltScene(prep)
	local G = zoneScene(function(G)
		tiltCamera(G)
		if prep then prep(G) end
	end)
	local T = api.gui.mouse.Event.Type
	function G.ev(kind, x, y, button)
		return G.action().children[1].onProcessMouseEvent({ type = T[kind], button = button or 0, x = x, y = y })
	end
	function G.at(x, y, dx, dy)
		local a, b = G.px(x, y)
		return a + (dx or 0), b + (dy or 0)
	end
	-- the point under the mouse as the window has it, nil when none
	function G.lit()
		local h = G.peek().hover
		return h and h.kind == "point" and h.i or nil
	end
	-- the middle and the half side of a mark on the map, nil when not drawn
	function G.sq(name)
		local z = zonesSet[EDIT .. name]
		if not z then return nil end
		return (z.pts[1].x + z.pts[3].x) / 2, (z.pts[1].y + z.pts[3].y) / 2, (z.pts[3].x - z.pts[1].x) / 2
	end
	-- setZone calls made by f
	function G.sets(f)
		local set, n = api.gui.mission.setZone, 0
		api.gui.mission.setZone = function(...)
			n = n + 1
			return set(...)
		end
		f()
		api.gui.mission.setZone = set
		return n
	end
	G.ask("select", { id = 6 })
	eq(G.peek().selected, 6, "zone 6 is selected")
	return G
end

-- the prep of a scene on land, above the water
local function onLand(G)
	G.ground = 0
	map[WORLD][CT.TERRAIN].waterLevel = -30
end

local function closeTo(a, b, tol, msg)
	truthy(type(a) == "number" and math.abs(a - b) <= tol, (msg or "not close") .. ": " .. tostring(a) .. " / " .. b)
end

test("grab T1/T9: over water the mouse is on the surface; land and an unread water as before", function()
	-- the first point of a drawn polygon is the world point under the mouse
	local function under(prep)
		local G = tiltScene(prep)
		G.ask("mode", { mode = "R", shape = "poly" })
		G.ev("Pressed", G.project(60, -150, 0)); G.ev("Released", G.project(60, -150, 0))
		local d = G.peek().draft
		layerTeardown()
		return d.pts[1][1], d.pts[1][2]
	end
	local x, y = under()
	closeTo(x, 60, 0.5); closeTo(y, -150, 0.5, "on the water's surface")
	-- the ground above the water: the ground's own point
	local G
	x, y = under(function(g) G = g; g.ground = 0; map[WORLD][CT.TERRAIN].waterLevel = -30 end)
	closeTo(x, 60, 0.5); closeTo(y, -150, 0.5, "on land")
	-- the water not readable: the sea bed, beyond the surface's point
	x, y = under(function() CT.TERRAIN = nil end)
	truthy(y > -140, "the sea bed as before: " .. y)
	truthy(G, "the scene ran")
end)

test("grab T2/T9: a point is taken within 36 px on the screen, the same up, down and sideways", function()
	local G = tiltScene()
	for i, p in ipairs({ { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } }) do
		for _, o in ipairs({ { 0, 0 }, { 36, 0 }, { -36, 0 }, { 0, 36 }, { 0, -36 } }) do
			G.ev("Moved", G.at(p[1], p[2], o[1], o[2]))
			eq(G.lit(), i, "point " .. i .. " at " .. o[1] .. "," .. o[2])
		end
		for _, o in ipairs({ { 37, 0 }, { -37, 0 }, { 0, 37 }, { 0, -37 } }) do
			G.ev("Moved", G.at(p[1], p[2], o[1], o[2]))
			eq(G.lit(), nil, "point " .. i .. " at " .. o[1] .. "," .. o[2])
		end
	end
	-- the sky behind a point near the horizon has no ground: still taken
	G.noTerrain = true
	G.ev("Moved", G.at(100, 60, 5, -5))
	eq(G.lit(), 3)
	G.ev("Moved", G.at(100, 60, 60, -60))
	eq(G.lit(), nil, "no point stays lit off the ground")
	layerTeardown()
end)

test("grab T3/T10: points behind the camera, unread or outside the window are not taken", function()
	local G = tiltScene()
	-- in the middle of the zone, looking north: the points 1 and 2 are
	-- behind and come out mirrored on the screen
	G.eye, G.center = { 50, 30, 20 }, { 50, 60, 0 }
	local mx, my = G.px(0, 0)
	G.ev("Moved", mx, my)
	eq(G.lit(), nil, "the mirror of a point behind")
	G.eye, G.center = { 50, -600, 500 }, { 50, 30, 0 }
	local w2s = api.gui.camera.world2Screen
	for _, bad in ipairs({ function() return nil end, function() return { x = 0 / 0, y = 0 / 0 } end }) do
		api.gui.camera.world2Screen = bad
		G.ev("Moved", G.at(100, 60))
		eq(G.lit(), nil)
	end
	api.gui.camera.world2Screen = w2s
	-- the window ends just left of the point
	local px, py = G.px(100, 60)
	api.gui.camera.getSize = function() return { x = px - 1, y = 1440 } end
	G.ev("Moved", px - 5, py)
	eq(G.lit(), nil, "a point outside the window")
	eq(#G.printed, 0, G.printed[1])
	layerTeardown()
end)

test("grab T10: with the whole zone behind the camera no mirror inside the window is taken", function()
	local G = tiltScene(onLand)
	G.eye, G.center = { 50, 300, 50 }, { 50, 400, 68.5 }
	for i, p in ipairs({ { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } }) do
		local x, y = G.px(p[1], p[2])
		truthy(x > 0 and x < 2560 and y > 0 and y < 1440, "the scene: mirror " .. i .. " at " .. x .. "," .. y)
		G.ev("Moved", x, y)
		eq(G.lit(), nil, "the mirror of point " .. i)
		eq(G.peek().aim.fallback, false, "measured on the screen")
		G.ev("Pressed", x, y)
		eq(G.peek().drag, nil, "nor taken by a press")
	end
	layerTeardown()
end)

test("grab M5: a water that cannot be read is logged once, however often the window opens", function()
	local function lines(G)
		local n = 0
		for _, l in ipairs(G.printed) do if l:find("water") then n = n + 1 end end
		return n
	end
	local function openAgain(G)
		for _, f in ipairs(G.R.unmounts) do f() end
		G.R.unmounts, G.R.mounts = {}, {}
		G.render()
		for _, f in ipairs(G.R.mounts) do f() end
	end
	for _, how in ipairs({ "type", "component", "level" }) do
		local G = tiltScene(function()
			if how == "type" then CT.TERRAIN = nil
			elseif how == "component" then map[WORLD][CT.TERRAIN] = nil
			else map[WORLD][CT.TERRAIN].waterLevel = nil end
		end)
		eq(lines(G), 1, how)
		openAgain(G); openAgain(G)
		eq(lines(G), 1, how .. ": not again")
		layerTeardown()
	end
	local G = tiltScene()
	openAgain(G)
	eq(lines(G), 0, "a water that was read")
	layerTeardown()
end)

test("grab T4: the lit point is the one a press takes, on every pixel around it", function()
	local G = tiltScene()
	local lit, none = 0, 0
	for dx = -45, 45, 15 do
		for dy = -45, 45, 15 do
			local x, y = G.at(100, 60, dx, dy)
			G.ev("Moved", x, y)
			local i = G.lit()
			G.ev("Pressed", x, y)
			local d = G.peek().drag
			eq(d and d.i, i, "at " .. dx .. "," .. dy)
			if i then
				lit = lit + 1
				G.ev("Released", x, y)
			else
				-- no release: a click off the zone would leave it
				none = none + 1
			end
		end
	end
	truthy(lit > 0 and none > 0, "both were met")
	eq(#sentCmds, 0, "no press alone moved a point")
	layerTeardown()
end)

test("grab T5/T14: a press moves nothing; a drag keeps the offset; out and back is still a drag", function()
	local G = tiltScene()
	local x, y = G.at(100, 60, 20, -15)
	truthy(G.ev("Pressed", x, y), "taken")
	local gx, gy = G.sq("_g")
	eq(gx, 100); eq(gy, 60, "the point does not jump to the mouse")
	-- the hand shakes 6 px and the timer looks at the held mouse
	eq(G.sets(function()
		G.ev("Moved", x + 6, y - 6)
		G.R.timers[#G.R.timers]()
	end), 0, "nothing drawn inside the slop")
	G.ev("Released", x + 5, y)
	eq(#sentCmds, 0, "no event")
	eq(G.peek().drag, nil); eq(G.peek().selected, 6)
	-- a drag: the point goes by what the mouse went, not to the mouse
	G.ev("Pressed", x, y)
	local tx, ty = G.at(120, 80, 20, -15)
	G.ev("Moved", tx, ty)
	gx, gy = G.sq("_g")
	closeTo(gx, 120, 0.5); closeTo(gy, 80, 0.5)
	-- the timer's look at the held mouse is the same place
	G.R.timers[#G.R.timers]()
	local hx, hy = G.sq("_g")
	eq(hx, gx); eq(hy, gy)
	G.ev("Released", tx, ty)
	eq(#sentCmds, 1); eq(sentCmds[1].event, "hummer_easy_zoning.move"); eq(sentCmds[1].param.i, 3)
	eq(sentCmds[1].param.p[1], gx); eq(sentCmds[1].param.p[2], gy, "sent as drawn")
	-- out of the slop and back to the pressed pixel
	G.ev("Pressed", x, y)
	G.ev("Moved", x + 30, y)
	G.ev("Moved", x, y)
	G.ev("Released", x, y)
	eq(#sentCmds, 2, "still a drag")
	closeTo(sentCmds[2].param.p[1], 100, 0.5); closeTo(sentCmds[2].param.p[2], 60, 0.5)
	layerTeardown()
end)

-- a right-click at a pixel, the mouse there before it
local function rightAt(G, x, y)
	G.step(20)
	G.ev("Moved", x, y)
	G.ev("Pressed", x, y, 2)
	return G.ev("Clicked", x, y, 2)
end

test("grab T6/T12: a right-click deletes on the lit square; beside it, while lit, it does nothing", function()
	local G = tiltScene()
	G.ev("Moved", G.at(100, 60))
	local _, _, half = G.sq("_p3")
	-- on the square as it is seen: its sides and corners
	local n = 0
	for _, o in ipairs({ { 0, 0 }, { 0.9, 0 }, { -0.9, 0 }, { 0, 0.9 }, { 0, -0.9 }, { 0.9, 0.9 }, { -0.9, -0.9 } }) do
		eq(rightAt(G, G.at(100 + o[1] * half, 60 + o[2] * half)), true)
		n = n + 1
		eq(#sentCmds, n, "deleted at " .. o[1] .. "," .. o[2])
		eq(sentCmds[n].event, "hummer_easy_zoning.delPoint"); eq(sentCmds[n].param.i, 3)
	end
	local function nothing(x, y, what)
		eq(rightAt(G, x, y), true, "the click is the tool's")
		eq(#sentCmds, n, "nothing deleted at " .. what)
		eq(G.lit(), 3, "still lit at " .. what)
		eq(G.peek().selected, 6, "still selected at " .. what)
	end
	for _, o in ipairs({ { 1.2, 0 }, { -1.2, 0 }, { 0, 1.2 }, { 0, -1.2 }, { 1.2, 1.2 } }) do
		local x, y = G.at(100 + o[1] * half, 60 + o[2] * half)
		nothing(x, y, "square " .. o[1] .. "," .. o[2])
	end
	for _, o in ipairs({ { 36, 0 }, { 0, -36 } }) do
		local x, y = G.at(100, 60, o[1], o[2])
		nothing(x, y, "px " .. o[1] .. "," .. o[2])
	end
	rightAt(G, G.at(100, 60, 60, 0))
	eq(#sentCmds, n); eq(G.peek().selected, nil, "off every point it leaves the zone, as before")
	layerTeardown()
end)

test("grab M3: with the points taken by metres a right-click deletes within 12 px, as before", function()
	local G = tiltScene(function(G)
		onLand(G)
		api.gui.camera.world2Screen = nil
	end)
	rightAt(G, G.at(100, 60, 10, 0))
	eq(#sentCmds, 1); eq(sentCmds[1].event, "hummer_easy_zoning.delPoint"); eq(sentCmds[1].param.i, 3)
	rightAt(G, G.at(100, 60, 20, 0))
	eq(#sentCmds, 1); eq(G.peek().selected, nil)
	layerTeardown()
end)

test("grab M7: a right-click in a drag calls it off and sends nothing, near the point's place or far", function()
	for _, o in ipairs({ { 25, 0 }, { 0, -25 }, { 150, -90 } }) do
		local G = tiltScene()
		local x, y = G.at(100, 60)
		local tx, ty = x + o[1], y + o[2]
		G.ev("Pressed", x, y)
		G.ev("Moved", tx, ty)
		truthy(G.peek().drag, "the scene"); truthy(G.sq("_g"), "the scene")
		G.step(20)
		G.ev("Pressed", tx, ty, 2)
		eq(G.ev("Clicked", tx, ty, 2), true)
		local what = " at " .. o[1] .. "," .. o[2]
		eq(G.peek().drag, nil, "called off" .. what); eq(G.sq("_g"), nil, "no grabbed mark" .. what)
		-- the left button is still to come up
		G.ev("Released", tx, ty); G.ev("Clicked", tx, ty)
		eq(#sentCmds, 0, "nothing sent" .. what)
		layerTeardown()
	end
end)

test("grab T7: the lit mark is larger and drawn once; it goes with the drag, the zone and the tool", function()
	local G = tiltScene()
	local function half(i) return select(3, G.sq("_p" .. i)) end
	local h3, h1 = half(3), half(1)
	eq(G.sets(function() G.ev("Moved", G.at(100, 60, 3, 3)) end), 1, "the lit mark alone")
	truthy(half(3) > h3 * 1.4, "larger: " .. half(3) .. " / " .. h3)
	eq(half(1), h1)
	eq(G.sets(function()
		for k = 1, 10 do G.ev("Moved", G.at(100, 60, k, -k)) end
	end), 0, "nothing on the same point")
	eq(G.sets(function() G.ev("Moved", G.at(0, 0)) end), 2, "the old one back, the new one lit")
	eq(half(3), h3); truthy(half(1) > h1 * 1.4)
	-- a full draw while lit keeps it lit
	G.gs = { revision = 2, last = {}, zones = G.gs.zones }
	G.R.timers[#G.R.timers]()
	truthy(half(1) > h1 * 1.4, "lit after a full draw")
	eq(G.sets(function() G.ev("Moved", G.at(50, 30)) end), 1)
	eq(half(1), h1)
	-- a press: no lit mark while it lasts; let go without a move the mouse
	-- is still on the point, lit at once
	G.ev("Moved", G.at(100, 60))
	G.ev("Pressed", G.at(100, 60))
	closeTo(select(3, G.sq("_g")), h3, 0.01)
	G.ev("Released", G.at(100, 60, 4, 0))
	truthy(half(3) > h3 * 1.4, "lit after a press alone")
	eq(G.lit(), 3)
	-- a drag: the point is not where it was lit
	G.ev("Pressed", G.at(100, 60))
	G.ev("Moved", G.at(110, 70))
	G.ev("Released", G.at(110, 70))
	eq(half(3), h3); eq(G.lit(), nil)
	-- also when it ends where the old place would still be lit
	G.ev("Pressed", G.at(100, 60))
	G.ev("Moved", G.at(100, 60, 20, 0))
	G.ev("Released", G.at(100, 60, 20, 0))
	eq(half(3), h3); eq(G.lit(), nil, "a short drag")
	-- another zone selected: its points are not lit
	G.ev("Moved", G.at(100, 60))
	G.ask("select", { id = 5 })
	local n = 0
	for key, z in pairs(zonesSet) do
		if key:find(EDIT .. "_p%d") then
			n = n + 1
			truthy((z.pts[3].x - z.pts[1].x) / 2 < h3 * 1.4, "a lit mark left: " .. key)
		end
	end
	eq(n, 4)
	for _, f in ipairs(G.R.unmounts) do f() end
	for key in pairs(zonesSet) do truthy(not key:find(EDIT), "left on the map: " .. key) end
	layerTeardown()
end)

test("grab: a point's number is read again when the game's answer renumbers the lit zone", function()
	local G = tiltScene()
	G.ev("Moved", G.at(100, 60))
	eq(G.lit(), 3)
	local zs = G.gs.zones
	zs[2] = { id = 6, kind = "N", poly = { { 0, 0 }, { 100, 60 }, { 0, 60 } } }
	G.gs = { revision = 2, last = {}, zones = zs }
	G.R.timers[#G.R.timers]()
	eq(G.lit(), 2)
	layerTeardown()
end)

test("grab T8: the marks keep their size on the screen; a zoom draws them again once", function()
	local G = tiltScene()
	local function onScreen(name)
		local x, y, h = G.sq(name)
		local a = G.project(x - h, y, 0)
		local b = G.project(x + h, y, 0)
		return b - a
	end
	-- 24 px * 0.45 each way
	for i = 1, 4 do closeTo(onScreen("_p" .. i), 21.6, 1.5, "point " .. i) end
	G.ev("Moved", G.at(50, 30))
	local function zoom(k)
		for j = 1, 3 do G.eye[j] = G.center[j] + (G.eye[j] - G.center[j]) * k end
	end
	zoom(0.9)
	eq(G.sets(function() G.ev("Moved", G.at(50, 30)) end), 0, "a small zoom draws nothing")
	zoom(0.5)
	truthy(G.sets(function() G.ev("Moved", G.at(50, 30)) end) >= 4, "drawn again")
	for i = 1, 4 do closeTo(onScreen("_p" .. i), 21.6, 1.5, "zoomed, point " .. i) end
	eq(G.sets(function() G.ev("Moved", G.at(50, 31)) end), 0, "once")
	zoom(3)
	truthy(G.sets(function() G.ev("Moved", G.at(50, 30)) end) >= 4, "out too")
	-- and while a point is dragged
	G.ev("Pressed", G.at(100, 60))
	G.ev("Moved", G.at(110, 70))
	zoom(0.5)
	G.ev("Moved", G.at(110, 70))
	closeTo(onScreen("_p1"), 21.6, 1.5, "zoomed in a drag")
	closeTo(onScreen("_g"), 21.6, 1.5, "the grabbed one")
	layerTeardown()
end)

test("grab T11: points 40 px apart leave the edge between them free", function()
	local G = tiltScene()
	-- 8 m sideways is about 40 px; the height is as many pixels
	local w, h = 8, 13
	local zs = G.gs.zones
	zs[2] = { id = 6, kind = "N", poly = { { 50, 30 }, { 50 + w, 30 }, { 50 + w, 30 + h }, { 50, 30 + h } } }
	G.gs = { revision = 2, last = {}, zones = zs }
	G.R.timers[#G.R.timers]()
	local ax = G.px(50, 30)
	local bx = G.px(50 + w, 30)
	closeTo(bx - ax, 40, 2, "the scene")
	G.ev("Moved", G.at(50 + w / 2, 30))
	eq(G.peek().hover.kind, "edge", "the middle of an edge")
	G.ev("Moved", G.at(50, 30, -12, 0))
	eq(G.lit(), 1, "12 px are always a point's")
	G.ev("Moved", G.at(50, 30, -15, 0))
	eq(G.lit(), nil, "but not 36 here")
	G.ev("Moved", G.at(50 + w / 2, 30 + h / 2))
	-- 20 px from the edges beside it: an edge's too (24 px), and the zone stays selected
	eq(G.peek().hover.kind, "edge")
	G.click(G.at(50 + w / 2, 30 + h / 2))
	eq(G.peek().selected, 6); eq(#sentCmds, 0)
	layerTeardown()
end)

test("grab T13: a double-click on an edge near a point adds one point and moves none, told in either order", function()
	-- what is sent by the double and the button's release, as text
	local function sent(metres, order, drag)
		local G = tiltScene()
		-- along the edge from point 1: outside that point's 36 px, where a
		-- double-click adds one
		local x, y = G.at(metres, 0)
		G.ev("Moved", x, y)
		eq(G.lit(), nil, "the scene")
		G.ev("Pressed", x, y); G.ev("Released", x, y); G.ev("Clicked", x, y)
		for k, kind in ipairs(order) do
			-- a press told before its double is on no corner: the game's too
			eq(G.ev(kind, x, y), k == 2 or kind == "DoubleClicked", kind .. " is the tool's")
		end
		local tx, ty = x + 4, y
		if drag then tx, ty = G.at(20, -30) end
		G.ev("Moved", tx, ty); G.ev("Released", tx, ty); G.ev("Clicked", tx, ty)
		eq(sentCmds[1].event, "hummer_easy_zoning.addPoint")
		closeTo(sentCmds[1].param.p[1], metres, 0.5)
		eq(#sentCmds, drag and 2 or 1)
		if drag then
			local m = sentCmds[2]
			eq(m.event, "hummer_easy_zoning.move"); eq(m.param.i, 2, "the new point"); eq(m.param.rev, 1)
			closeTo(m.param.p[1], 20, 0.5); closeTo(m.param.p[2], -30, 0.5)
		end
		eq(G.peek().drag, nil)
		local out = {}
		for i, s in ipairs(sentCmds) do
			out[i] = ("%s i=%s rev=%s %.3f,%.3f"):format(s.event, tostring(s.param.i), tostring(s.param.rev), s.param.p[1], s.param.p[2])
		end
		-- the next press is one of its own: another corner, at once
		G.ev("Pressed", G.at(100, 60))
		eq(G.peek().drag.i, 3, "a new press takes its corner")
		layerTeardown()
		return table.concat(out, "; ")
	end
	for _, metres in ipairs({ 10, 12 }) do
		for _, drag in ipairs({ false, true }) do
			local a = sent(metres, { "Pressed", "DoubleClicked" }, drag)
			eq(sent(metres, { "DoubleClicked", "Pressed" }, drag), a, "the same in either order")
		end
	end
end)

test("grab M2: only the double's own press keeps its point; any other takes the corner it is on", function()
	-- how many steps later and where the press after the double comes
	for _, w in ipairs({ { 0, 100, 60, 3 }, { 3, 3, 0, 1 }, { 3, 100, 60, 3 } }) do
		local G = tiltScene()
		local x, y = G.at(10, 0)
		G.ev("Pressed", x, y); G.ev("Released", x, y); G.ev("Clicked", x, y)
		G.ev("DoubleClicked", x, y)
		eq(G.peek().drag.i, 2, "the scene")
		G.step(w[1])
		G.ev("Pressed", G.at(w[2], w[3]))
		eq(G.peek().drag.i, w[4], w[1] .. " steps later at " .. w[2] .. "," .. w[3])
		layerTeardown()
	end
	-- kept once: a second press in the same step is a new one
	local G = tiltScene()
	local x, y = G.at(10, 0)
	G.ev("DoubleClicked", x, y)
	G.ev("Pressed", x, y)
	eq(G.peek().drag.i, 2)
	G.ev("Pressed", G.at(3, 0))
	eq(G.peek().drag.i, 1)
	layerTeardown()
end)

test("grab T15: without world2Screen the points are taken by metres, as before", function()
	for _, how in ipairs({ "world2Screen", "getEye", "raises" }) do
		local G = tiltScene(function(G)
			-- on land: the old reading is right there
			G.ground = 0
			map[WORLD][CT.TERRAIN].waterLevel = -30
			if how == "raises" then
				api.gui.camera.world2Screen = function() error("no") end
			else
				api.gui.camera[how] = nil
			end
		end)
		G.ev("Moved", G.at(100, 60, 10, 0))
		eq(G.lit(), 3, how)
		eq(G.peek().aim.fallback, true, how)
		G.ev("Moved", G.at(100, 60, 20, 0))
		eq(G.lit(), nil, how .. ": 12 px, not 36")
		G.ev("Pressed", G.at(100, 60, 2, 0))
		G.ev("Moved", G.at(120, 80)); G.ev("Released", G.at(120, 80))
		eq(#sentCmds, 1); closeTo(sentCmds[1].param.p[1], 120, 0.5)
		eq(#G.printed, 0, G.printed[1])
		layerTeardown()
	end
end)

test("grab K: the probe's ui shows what the mouse was measured with", function()
	local G = tiltScene()
	local x, y = G.at(100, 60, 7, 5)
	G.ev("Moved", x, y)
	local a = G.peek().aim
	eq(a.water, 0); eq(a.fallback, false); eq(a.hover, 3)
	eq(a.mouse[1], x); eq(a.mouse[2], y)
	eq(a.at[1], x - 7); eq(a.at[2], y - 5)
	G.ev("Moved", G.at(50, 30))
	a = G.peek().aim
	eq(a.hover, nil); eq(a.at, nil); eq(a.fallback, false)
	layerTeardown()
end)

-- which of the point marks 1..n are on the map, e.g. "1 2 4"
local function pointMarks()
	local out = {}
	for i = 1, 9 do if zonesSet[EDIT .. "_p" .. i] then out[#out + 1] = i end end
	return table.concat(out, " ")
end

test("grab T16: a dragged point leaves no mark where it was; the others stay and all come back", function()
	-- on land, where the mouse and the marks agree without the water's fix
	local G = tiltScene(function(G)
		G.ground = 0
		map[WORLD][CT.TERRAIN].waterLevel = -30
	end)
	eq(pointMarks(), "1 2 3 4")
	-- (d) pressed only: one mark, where the point is
	G.ev("Pressed", G.at(100, 60, 5, 5))
	eq(pointMarks(), "1 2 4")
	local x, y = G.sq("_g")
	eq(x, 100); eq(y, 60)
	-- (a, b) the first draw and the light one after it
	for k = 1, 3 do
		G.ev("Moved", G.at(100 + 10 * k, 60 + 5 * k, 5, 5))
		eq(pointMarks(), "1 2 4", "move " .. k)
		closeTo(G.sq("_g"), 100 + 10 * k, 0.5)
	end
	-- (c) a shape that is refused (the point over the far edge): the old
	-- shape is shown with its point, and a good one drops it again
	G.ev("Moved", G.at(-40, 30, 5, 5))
	eq(pointMarks(), "1 2 3 4", "refused")
	G.ev("Moved", G.at(110, 70, 5, 5))
	eq(pointMarks(), "1 2 4", "good again")
	-- (c) let go
	G.ev("Released", G.at(110, 70, 5, 5))
	eq(pointMarks(), "1 2 3 4", "let go"); eq(G.sq("_g"), nil)
	-- (c) called off: Esc leaves the zone, selected again it has them all
	G.ev("Pressed", G.at(100, 60)); G.ev("Moved", G.at(110, 70))
	eq(pointMarks(), "1 2 4")
	G.step(20)
	G.R.inputs.IA_MENU_BACK()
	eq(pointMarks(), ""); eq(G.sq("_g"), nil)
	G.ask("select", { id = 6 })
	eq(pointMarks(), "1 2 3 4")
	-- an added point is not in the zone yet: no other point's mark goes
	G.ev("DoubleClicked", G.at(50, 0))
	eq(pointMarks(), "1 2 3 4"); truthy(G.sq("_g"), "the new point")
	local zs = G.gs.zones
	zs[2] = { id = 6, kind = "N", rev = 1, poly = { { 0, 0 }, { 50, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } } }
	G.gs = { revision = 2, last = {}, zones = zs }
	G.R.timers[#G.R.timers]()
	eq(pointMarks(), "1 3 4 5", "in the zone now, and held")
	layerTeardown()
end)

test("content: no function the game's Lua lacks", function()
	local files = contentFiles()
	truthy(#files >= 10)
	for _, f in ipairs(files) do
		local h = assert(io.open(root .. "/content/" .. f))
		local src = h:read("*a"); h:close()
		for line in src:gmatch("[^\n]+") do
			local code = line:gsub("%-%-.*$", "")
			for _, word in ipairs(FORBIDDEN) do
				if code:find("%f[%w_.]" .. word .. "%f[^%w_]") then error(f .. ": " .. word .. " in: " .. line) end
			end
		end
	end
end)

test("content: loading a file creates no global but data", function()
	for _, f in ipairs(contentFiles()) do
		local _, created = loadContent(f)
		for _, k in ipairs(created) do
			if k ~= "data" then error(f .. " creates the global " .. tostring(k)) end
		end
	end
end)

------------------------------------------------------------------------
-- edges by the screen: the edge under the mouse, its mark, the
-- double-click that adds a point on it, and the one that misses it
------------------------------------------------------------------------

-- the scene of tiltScene on land, zone 6 in the shape poly when given
local function edgeScene(poly, prep)
	local G = tiltScene(prep or onLand)
	-- the zones as the game script has them next; read at once
	G.rev = 1
	function G.zones(zs)
		G.rev = G.rev + 1
		G.gs = { revision = G.rev, last = {}, zones = zs }
		G.R.timers[#G.R.timers]()
	end
	function G.with(z)
		local zs = {}
		for i, o in ipairs(G.gs.zones) do zs[i] = o.id == z.id and z or o end
		if z.id ~= 5 and z.id ~= 6 and z.id ~= 7 then zs[#zs + 1] = z end
		G.zones(zs)
	end
	if poly then G.with({ id = 6, kind = "N", poly = poly }) end
	function G.kind()
		local h = G.peek().hover
		return h and h.kind or nil
	end
	-- one click, all three events
	function G.first(x, y) G.ev("Pressed", x, y); G.ev("Released", x, y); G.ev("Clicked", x, y) end
	-- the second click of a double: "PD" the press told first, "DP" the double
	function G.second(x, y, order, keep)
		local took
		for k in (order or "PD"):gmatch(".") do
			local r = G.ev(k == "P" and "Pressed" or "DoubleClicked", x, y)
			if k == "D" then took = r end
		end
		if not keep then G.ev("Released", x, y); G.ev("Clicked", x, y) end
		return took
	end
	function G.twice(x, y, order) G.first(x, y); return G.second(x, y, order) end
	function G.mark() return G.sq("_e") end
	return G
end

local function names()
	local out = {}
	for i, s in ipairs(sentCmds) do out[i] = s.event:gsub("^hummer_easy_zoning%.", "") end
	return table.concat(out, ",")
end

-- eye over the scene, along the slope as tiltCamera has it, and from the side
local CAMERAS = {
	above = { { 50, 29, 800 }, { 50, 30, 0 } },
	tilted = { { 50, -600, 500 }, { 50, 30, 0 } },
	flat = { { 50, -760, 190 }, { 50, 30, 0 } },
	side = { { 650, -200, 500 }, { 50, 30, 0 } },
}

test("edge L1: an edge is taken within 24 px on the screen, whichever way the camera looks", function()
	for name, cam in pairs(CAMERAS) do
		local G = edgeScene()
		G.eye, G.center = cam[1], cam[2]
		local q = { { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } }
		for i = 1, 4 do
			local a, b = q[i], q[i % 4 + 1]
			local ax, ay = G.px(a[1], a[2])
			local bx, by = G.px(b[1], b[2])
			local l = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
			local nx, ny = (by - ay) / l, -(bx - ax) / l
			local mx, my = (ax + bx) / 2, (ay + by) / 2
			for _, s in ipairs({ 1, -1 }) do
				local what = name .. " edge " .. i .. " side " .. s
				G.ev("Moved", mx + s * 22.8 * nx, my + s * 22.8 * ny)
				eq(G.kind(), "edge", what .. " at 23")
				G.ev("Moved", mx + s * 25.2 * nx, my + s * 25.2 * ny)
				truthy(G.kind() ~= "edge", what .. " at 25")
			end
		end
		layerTeardown()
	end
end)

test("edge L2: a corner comes first: it lights, a double-click there adds nothing", function()
	for _, order in ipairs({ "PD", "DP" }) do
		local G = edgeScene()
		local x, y = G.at(0, 0, 20, 0)
		G.ev("Moved", x, y)
		eq(G.lit(), 1); eq(G.mark(), nil, "no edge mark beside a lit corner")
		G.twice(x, y, order)
		eq(names(), "", "nothing sent"); eq(G.peek().selected, 6)
		layerTeardown()
	end
end)

test("edge L2: from the second press on a corner the drag stays, however far the double's place is", function()
	local G = edgeScene()
	local x, y = G.at(0, 0, -20, 20)
	G.first(x, y)
	G.ev("Pressed", x, y)
	eq(G.peek().drag.i, 1, "the scene")
	-- 28 px from both edges and 40 from the corner by now
	local x2, y2 = G.at(0, 0, -28, 28)
	eq(G.ev("DoubleClicked", x2, y2), true)
	eq(G.peek().drag and G.peek().drag.i, 1, "still dragged")
	G.ev("Moved", x2 + 100, y2); G.ev("Released", x2 + 100, y2)
	eq(names(), "move"); eq(sentCmds[1].param.i, 1)
	layerTeardown()
end)

test("edge L2: where the point would be refused there is no mark, and the selection stays", function()
	-- a shape that crosses itself takes no point
	local G = edgeScene({ { 0, 0 }, { 100, 0 }, { 0, 60 }, { 100, 60 } })
	local x, y = G.at(50, 0, 0, 5)
	G.ev("Moved", x, y)
	eq(G.kind(), "edge", "the scene"); eq(G.mark(), nil, "no mark")
	G.twice(x, y)
	eq(names(), ""); eq(G.peek().selected, 6); eq(G.peek().drag, nil)
	layerTeardown()
end)

test("edge L3: long edges over hills, over water and with an end off the window are where they are drawn", function()
	local long = { { -900, 0 }, { 900, 0 }, { 900, 60 }, { -900, 60 } }
	local hill = function(x) return 25 * math.sin(x / 70) end
	for _, how in ipairs({ "hills", "water", "near" }) do
		local G = edgeScene(long, function(G)
			if how == "water" then return end
			onLand(G)
		end)
		local z = function() return 0 end
		if how == "hills" then
			z = hill
			api.engine.terrain.getHeightAt = function(v) return hill(v.x) end
		elseif how == "near" then
			-- only a part of the edge fits the window
			G.eye, G.center = { 50, -60, 50 }, { 50, 0, 0 }
		end
		local n = 0
		for wx = -150, 250, how == "near" and 7 or 23 do
			local x, y = G.project(wx, 0, z(wx))
			if x > 10 and x < 2550 and y > 10 and y < 1430 then
				n = n + 1
				G.ev("Moved", x, y)
				eq(G.kind(), "edge", how .. " at " .. wx)
				local mx, my = G.mark()
				truthy(mx, how .. ": marked at " .. wx)
				local px, py = G.project(mx, my, z(mx))
				closeTo(px, x, 4, how .. " x"); closeTo(py, y, 4, how .. " y")
			end
		end
		truthy(n >= 3, "seen: " .. n)
		layerTeardown()
	end
end)

test("edge L3: the mirror image of an edge behind the camera is not taken", function()
	-- looking level: the ground behind comes out above the horizon
	local G = edgeScene({ { 30, -500 }, { 30, -3000 }, { 50, -3000 }, { 50, -500 } })
	G.eye, G.center = { 50, -100, 20 }, { 50, -50, 20 }
	api.gui.camera.traceToTerrain = function() return { x = 50, y = 900, z = 0 } end
	local x, y = G.project(30, -1500, 0)
	truthy(x > 0 and x < 2560 and y > 0 and y < 1440, "the image is in the window")
	G.ev("Moved", x, y)
	eq(G.kind(), nil)
	layerTeardown()
end)

test("edge L4: without the screen places the edges are taken by metres, and nothing raises", function()
	for _, how in ipairs({ "missing", "raises", "getEye" }) do
		local G = edgeScene(nil, function(G)
			onLand(G)
			local cam = api.gui.camera
			if how == "missing" then cam.world2Screen = nil
			elseif how == "raises" then cam.world2Screen = function() error("no") end
			else cam.getEye = nil end
		end)
		local before = #G.printed
		local x, y = G.at(50, 0)
		G.ev("Moved", x, y)
		eq(G.kind(), "edge", how)
		local mx, my = G.mark()
		closeTo(mx, 50, 1, how); closeTo(my, 0, 0.5, how)
		G.twice(x, y)
		eq(names(), "addPoint", how); closeTo(sentCmds[1].param.p[2], 0, 0.01)
		eq(#G.printed, before, how .. ": nothing logged")
		layerTeardown()
	end
end)

test("edge L5: one mark follows the mouse along the edge, and only it is drawn", function()
	local G = edgeScene()
	eq(G.mark(), nil)
	for _, wx in ipairs({ 30, 40, 55, 70 }) do
		local x, y = G.at(wx, 0, 0, 12)
		local n = G.sets(function() G.ev("Moved", x, y) end)
		truthy(n <= 1, "only the edge's mark: " .. n)
		local mx, my, half = G.mark()
		closeTo(mx, wx, 0.6); closeTo(my, 0, 0.01, "on the edge")
		local _, _, corner = G.sq("_p1")
		closeTo(half, corner * 1.5, corner * 0.4, "a lit corner's size")
	end
	-- a pixel along it: nothing to see, nothing drawn
	local x, y = G.at(70, 0, 1, 12)
	eq(G.sets(function() G.ev("Moved", x, y) end), 0, "a pixel")
	eq(G.sets(function() G.ev("Moved", x + 5, y) end), 1, "six")
	-- a full redraw keeps it
	G.ask("snap", { on = true })
	truthy(G.mark(), "after a full redraw")
	-- fewer than three points are never sent
	for k, z in pairs(zonesSet) do truthy(#z.pts >= 3, k) end
	layerTeardown()
end)

test("edge L5: the mark goes off the edge, on a corner, in a drag, with the selection and the window", function()
	local outs = {
		off = function(G) G.ev("Moved", G.at(50, 0, 0, 60)) end,
		corner = function(G) G.ev("Moved", G.at(0, 0, 3, 0)) end,
		drag = function(G) G.ev("Pressed", G.at(0, 0)); G.ev("Moved", G.at(0, 0, 60, 60)) end,
		right = function(G) G.right(G.at(50, 0, 0, 300)) end,
		deselect = function(G) G.ask("deselect") end,
		other = function(G) G.ask("select", { id = 7 }) end,
		draw = function(G) G.ask("mode", { mode = "R", shape = "poly" }) end,
		gone = function(G) G.zones({ G.gs.zones[1] }) end,
		close = function(G) for _, f in ipairs(G.R.unmounts) do f() end end,
	}
	for what, f in pairs(outs) do
		local G = edgeScene()
		G.ev("Moved", G.at(50, 0, 0, 5))
		truthy(G.mark(), "the scene")
		f(G)
		eq(G.mark(), nil, what)
		layerTeardown()
	end
end)

test("edge L6: a double-click within 24 px adds a point on the edge where the mark is, Snap on or off", function()
	for _, snap in ipairs({ true, false }) do
		for _, dy in ipairs({ 0, 22, -22 }) do
			for _, order in ipairs({ "PD", "DP" }) do
				local G = edgeScene()
				G.ask("snap", { on = snap })
				local x, y = G.at(37, 0, 0, dy)
				G.ev("Moved", x, y)
				local mx, my = G.mark()
				eq(G.twice(x, y, order), true)
				eq(names(), "addPoint")
				local p = sentCmds[1].param
				eq(p.id, 6); eq(p.i, 1); eq(p.j, 2); eq(p.snap, false, "never to a road beside it")
				closeTo(p.p[2], 0, 1e-6, "on the edge")
				local ax, ay = G.px(p.p[1], p.p[2])
				local bx, by = G.px(mx, my)
				truthy(math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2) <= 2, "where the mark was")
				eq(G.peek().selected, 6)
				layerTeardown()
			end
		end
	end
end)

test("edge L7: the added point is held where it is, moves with the mouse and is sent once", function()
	for _, order in ipairs({ "PD", "DP" }) do
		for _, snap in ipairs({ true, false }) do
			local G = edgeScene()
			G.ask("snap", { on = snap })
			local x, y = G.at(50, 0, 0, 20)
			G.first(x, y); G.second(x, y, order, true)
			eq(names(), "addPoint")
			eq(G.peek().drag.i, 2, "held")
			-- a shaking hand moves nothing
			G.ev("Moved", x + 2, y + 1)
			closeTo(G.peek().drag.p[2], 0, 1e-6, "no jump to the mouse")
			G.ev("Moved", x + 50, y - 40)
			local d = G.peek().drag
			local px, py = G.px(d.p[1], d.p[2])
			closeTo(px, x + 50, 2); closeTo(py, y - 20 - 40, 2, "20 px above the mouse")
			G.ev("Released", x + 50, y - 40); G.ev("Clicked", x + 50, y - 40)
			eq(names(), "addPoint,move")
			local m = sentCmds[2].param
			eq(m.i, 2); eq(m.rev, 1); eq(m.snap, snap)
			local qx, qy = G.px(m.p[1], m.p[2])
			closeTo(qx, x + 50, 2); closeTo(qy, y - 60, 2)
			eq(G.peek().drag, nil)
			layerTeardown()
			-- released where it was: no move
			G = edgeScene()
			G.first(x, y); G.second(x, y, order)
			eq(names(), "addPoint"); eq(G.peek().drag, nil)
			layerTeardown()
		end
	end
end)

test("edge L7: by metres too the added point keeps the distance it was taken at", function()
	local G = edgeScene(nil, function(G) onLand(G); api.gui.camera.world2Screen = nil end)
	local x, y = G.at(50, 0, 0, 5)
	G.first(x, y); G.second(x, y, "PD", true)
	eq(names(), "addPoint")
	local off = select(2, G.at(50, 0)) - y
	G.ev("Moved", x + 50, y)
	local d = G.peek().drag
	closeTo(d.p[2], 0, 0.3, "still beside the mouse " .. off)
	layerTeardown()
end)

-- a zone under everything near zone 6
local UNDER = { id = 8, kind = "N", poly = { { -100, -60 }, { 200, -60 }, { 200, 160 }, { -100, 160 } } }

test("edge L8: a double-click 24 to 48 px off keeps the zone and adds nothing, on bare ground or on another zone", function()
	for _, under in ipairs({ false, true }) do
		for _, dy in ipairs({ 27, 45 }) do
			for _, order in ipairs({ "PD", "DP" }) do
				local G = edgeScene()
				if under then G.with(UNDER) end
				local x, y = G.at(50, 0, 0, dy)
				G.first(x, y)
				eq(G.peek().selected, under and 8 or nil, "the first click is as before")
				eq(G.second(x, y, order), true)
				eq(G.peek().selected, 6, "back"); eq(G.peek().mode, "edit")
				eq(names(), ""); eq(G.peek().drag, nil)
				layerTeardown()
			end
		end
		local G = edgeScene()
		if under then G.with(UNDER) end
		local x, y = G.at(50, 0, 0, 60)
		G.twice(x, y)
		eq(G.peek().selected, under and 8 or nil, "60 px: as before"); eq(names(), "")
		layerTeardown()
	end
end)

test("edge L8: a double-click brings the zone back up to 48 px from its edge, not beyond", function()
	for _, order in ipairs({ "PD", "DP" }) do
		-- seen from above a pixel down is a pixel off the edge
		for _, w in ipairs({ { 47, 6 }, { 50, nil } }) do
			local G = edgeScene()
			G.eye, G.center = CAMERAS.above[1], CAMERAS.above[2]
			local x, y = G.at(50, 0, 0, w[1])
			G.first(x, y)
			eq(G.peek().selected, nil, "let go by the first click")
			G.second(x, y, order)
			eq(G.peek().selected, w[2], w[1] .. " px"); eq(names(), "")
			layerTeardown()
		end
	end
end)

test("edge L8a/L8b: the two clicks on either side of 24 px", function()
	for _, order in ipairs({ "PD", "DP" }) do
		for _, under in ipairs({ false, true }) do
			-- 23, then 26: the zone stays, nothing is added
			local G = edgeScene()
			if under then G.with(UNDER) end
			G.first(G.at(50, 0, 0, 23))
			local x, y = G.at(50, 0, 0, 26)
			G.second(x, y, order)
			eq(G.peek().selected, 6); eq(names(), ""); eq(G.peek().drag, nil)
			layerTeardown()
			-- 26, then 23: the zone comes back with one point more
			G = edgeScene()
			if under then G.with(UNDER) end
			G.first(G.at(50, 0, 0, 26))
			x, y = G.at(50, 0, 0, 23)
			G.second(x, y, order)
			eq(G.peek().selected, 6); eq(names(), "addPoint"); eq(sentCmds[1].param.id, 6)
			closeTo(sentCmds[1].param.p[2], 0, 1e-6)
			layerTeardown()
		end
	end
end)

test("edge L8c: on the edge or a corner of the zone the first click took, that zone wins", function()
	for _, order in ipairs({ "PD", "DP" }) do
		-- 3 m below zone 6 there is room for about 10 px
		local below = { id = 8, kind = "N", poly = { { 0, -60 }, { 100, -60 }, { 100, -3 }, { 0, -3 } } }
		local G = edgeScene()
		G.with(below)
		local x, y = G.at(50, 0, 0, 30)
		G.first(x, y)
		eq(G.peek().selected, 8, "the scene")
		G.second(x, y, order)
		eq(G.peek().selected, 8); eq(names(), "addPoint"); eq(sentCmds[1].param.id, 8)
		closeTo(sentCmds[1].param.p[2], -3, 1e-6)
		layerTeardown()
		G = edgeScene()
		G.with({ id = 8, kind = "N", poly = { { 40, -60 }, { 100, -60 }, { 100, -3 }, { 40, -3 } } })
		x, y = G.at(40, -3, 10, 20)
		G.first(x, y)
		eq(G.peek().selected, 8, "the scene")
		G.second(x, y, order)
		eq(G.peek().selected, 8, "a corner"); eq(names(), ""); eq(G.peek().drag, nil)
		layerTeardown()
	end
end)

test("edge L8d: a corner the second press took does not stay in the hand when the double goes back", function()
	local G = edgeScene()
	G.with({ id = 8, kind = "N", poly = { { 40, -60 }, { 160, -60 }, { 160, -3 }, { 40, -3 } } })
	local x, y = G.at(40, -3, 25, 25)
	G.first(x, y)
	eq(G.peek().selected, 8, "the scene")
	G.ev("Pressed", x, y)
	truthy(G.peek().drag, "its corner is taken")
	G.ev("DoubleClicked", x + 4, y + 4)
	eq(G.peek().selected, 6); eq(G.peek().drag, nil)
	G.ev("Moved", x + 60, y + 60); G.ev("Released", x + 60, y + 60)
	eq(names(), "", "no move")
	layerTeardown()
end)

test("edge L8e: the zone left by a click comes back only by that click's own double", function()
	local outs = {
		right = function(G) G.right(G.at(50, 0, 0, 400)) end,
		mode = function(G) G.ask("mode", { mode = "R", shape = "poly" }); G.ask("mode", { mode = "idle" }); end,
		drawing = function(G) G.ask("mode", { mode = "R", shape = "poly" }) end,
		select = function(G) G.ask("select", { id = 7 }) end,
		esc = function(G) G.ask("select", { id = 7 }); G.ask("zoneBack") end,
		gone = function(G) G.zones({ G.gs.zones[1], G.gs.zones[3] }) end,
		another = function(G) G.first(G.at(50, 0, 0, 400)) end,
		twice = function(G) G.second(G.at(50, 0, 0, 400)) end,
		reopened = function(G)
			for _, f in ipairs(G.R.unmounts) do f() end
			for _, f in ipairs(G.R.mounts) do f() end
		end,
	}
	for what, f in pairs(outs) do
		local G = edgeScene()
		local x, y = G.at(50, 0, 0, 30)
		G.first(x, y)
		eq(G.peek().selected, nil, "the scene")
		f(G)
		G.ev("DoubleClicked", x, y)
		truthy(G.peek().selected ~= 6, what .. ": not back")
		for _, s in ipairs(sentCmds) do truthy(s.event ~= "hummer_easy_zoning.addPoint", what .. ": nothing added") end
		layerTeardown()
	end
	-- used once, on whichever way the double went
	local G = edgeScene()
	local x, y = G.at(50, 0, 0, 30)
	G.twice(x, y)
	eq(G.peek().selected, 6)
	G.ask("deselect")
	G.ev("DoubleClicked", x, y)
	eq(G.peek().selected, nil, "spent")
	layerTeardown()
end)

test("edge L8f: the zone window's close told late does not let the zone go again", function()
	for _, late in ipairs({ true, false }) do
		local G = edgeScene()
		local old = G.zw().params.onClose
		local x, y = G.at(50, 0, 0, 30)
		G.first(x, y)
		eq(G.peek().zoneWindow.open, false, "closed by the first click")
		G.second(x, y)
		eq(G.peek().selected, 6); eq(G.peek().zoneWindow.open, true)
		if late then
			G.step(3); old()
			eq(G.peek().selected, 6, "the close of the window before")
			-- the player's own ✕
			G.zw().params.onClose()
			eq(G.peek().selected, nil)
		else
			-- the game may keep the first onClose for good: it works again
			G.step(60); old()
			eq(G.peek().selected, nil, "not refused for good")
		end
		layerTeardown()
	end
end)

test("edge L9: the first click's Clicked may come after the second press", function()
	-- { where the first click is, the second, what is sent }
	for _, w in ipairs({ { 10, 10, "addPoint" }, { 30, 30, "" }, { 23, 26, "" }, { 26, 23, "addPoint" } }) do
		local G = edgeScene()
		local x, y = G.at(50, 0, 0, w[1])
		local x2, y2 = G.at(50, 0, 0, w[2])
		G.ev("Pressed", x, y); G.ev("Released", x, y)
		G.ev("Pressed", x2, y2); G.ev("Clicked", x, y)
		G.ev("DoubleClicked", x2, y2); G.ev("Released", x2, y2); G.ev("Clicked", x2, y2)
		eq(names(), w[3], w[1] .. " then " .. w[2]); eq(G.peek().selected, 6); eq(G.peek().drag, nil)
		-- and the next click is one of its own
		G.first(G.at(50, 0, 0, 300))
		eq(G.peek().selected, nil, "the next click lets it go")
		layerTeardown()
	end
end)

test("edge L10: an edge of an auto zone's parcels takes one point, a shared one too", function()
	for _, m in ipairs({ { 50, 0, 30, 10 }, { 100, 30, 10, 0 } }) do
		local G = edgeScene()
		G.with({ id = 6, kind = "auto", node = 1000, radius = 300, parcels = {
			{ use = "R", poly = { { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } } },
			{ use = "C", poly = { { 100, 0 }, { 200, 0 }, { 200, 60 }, { 100, 60 } } } } })
		eq(G.peek().selected, 6)
		local x, y = G.at(m[1], m[2], 8, 8)
		G.ev("Moved", x, y)
		truthy(G.mark(), "marked")
		G.twice(x, y)
		eq(names(), "addPoint")
		local p = sentCmds[1].param
		if m[1] == 50 then closeTo(p.p[2], 0, 1e-6) else closeTo(p.p[1], 100, 1e-6) end
		layerTeardown()
	end
end)

test("edge: after the camera moves an edge is taken where it is drawn now, not where it was", function()
	local G = edgeScene()
	G.eye, G.center = CAMERAS.above[1], CAMERAS.above[2]
	local x, y = G.at(50, 0)
	G.ev("Moved", x, y)
	eq(G.kind(), "edge", "the scene")
	G.eye, G.center = { 150, 29, 800 }, { 150, 30, 0 }
	local x2, y2 = G.at(50, 0)
	truthy(math.abs(x2 - x) > 300, "the edge is elsewhere on the screen")
	G.ev("Moved", x2, y2)
	eq(G.kind(), "edge", "the new place"); truthy(G.mark(), "marked")
	G.ev("Moved", x, y)
	truthy(G.kind() ~= "edge", "the old place"); eq(G.mark(), nil)
	layerTeardown()
end)

test("edge: after the zone changes its new edge takes the point, the old one is gone", function()
	local G = edgeScene()
	G.eye, G.center = CAMERAS.above[1], CAMERAS.above[2]
	local x, y = G.at(50, 0)
	G.ev("Moved", x, y)
	eq(G.kind(), "edge", "the scene")
	-- the edge at y = 0 goes 40 m down
	G.with({ id = 6, kind = "N", poly = { { 0, -40 }, { 100, -40 }, { 100, 60 }, { 0, 60 } } })
	eq(G.peek().selected, 6)
	G.ev("Moved", x, y)
	truthy(G.kind() ~= "edge", "the old edge"); eq(G.mark(), nil)
	G.twice(G.at(50, -40))
	eq(names(), "addPoint")
	local p = sentCmds[1] and sentCmds[1].param or {}
	eq(p.id, 6); eq(p.i, 1); eq(p.j, 2); closeTo(p.p[2], -40, 1e-6)
	layerTeardown()
end)

test("edge: off the terrain no edge is taken", function()
	local G = edgeScene()
	G.noTerrain = true
	G.ev("Moved", G.at(50, 0, 0, 5))
	eq(G.kind(), nil); eq(G.mark(), nil)
	layerTeardown()
end)

test("edge: ui.mouse runs the mouse's own way, ui.aim reads the edge, its mark and the zone let go", function()
	local G = edgeScene()
	local x, y = G.at(50, 0, 0, 10)
	eq(G.ask("mouse", { type = "Moved", x = x, y = y }).result.consumed, false)
	local a = G.peek().aim
	eq(a.edge.a, 1); eq(a.edge.b, 2); eq(a.edge.by, "screen"); closeTo(a.edge.d, 10, 1)
	closeTo(a.edge.p[2], 0, 1e-6); eq(a.edge.ok, true)
	truthy(a.mark, "the mark is told")
	x, y = G.at(50, 0, 0, 30)
	for _, k in ipairs({ "Pressed", "Released", "Clicked" }) do G.ask("mouse", { type = k, x = x, y = y }) end
	eq(G.peek().aim.lost, 6); eq(G.peek().selected, nil)
	G.ask("mouse", { type = "Pressed", x = x, y = y })
	eq(G.ask("mouse", { type = "DoubleClicked", x = x, y = y }).result.consumed, true)
	eq(G.peek().selected, 6); eq(G.peek().aim.lost, nil)
	layerTeardown()
end)

test("layer: off the junctions, from one taken town to the next along either axis: the text is drawn again", function()
	-- a taken town has no preview, so only the centre tells the two places
	-- apart, and the reason names the town
	local G = layerSetup()
	local R = G.R
	api.engine.util.town.getClosestTown = function(v) return (v.x > 450 or v.y > 450) and 8 or 7 end
	api.engine.util.getEntityName = function(e) return e == 7 and "Oakham" or e == 8 and "Ashby" or nil end
	G.gs = { revision = 1, zones = { { id = 5, kind = "auto", town = 7, parcels = {} }, { id = 6, kind = "auto", town = 8, parcels = {} } } }
	R.sticky = {}
	local panel = G.render()
	for _, f in ipairs(R.mounts) do f() end
	R.timers[#R.timers]()
	buttonOf(panel, "EZ_ADD_AUTO").onClick()
	G.render()
	local sel = G.action().children[1]
	-- the count S.bump moves on: the render's one state that is a number
	local rev
	for _, st in ipairs(R.sticky) do
		if type(st.v) == "number" then eq(rev, nil, "one count"); rev = st end
	end
	local function drawn() return rev.v end
	local function moved(x, y)
		local n = drawn()
		sel.onProcessMouseEvent({ type = api.gui.mouse.Event.Type.Moved, button = 0, x = x, y = y })
		return drawn() - n
	end
	local function town()
		local ui = G.ask("view").result.ui
		eq(ui.why, "town_has_zone")
		return ui.whyTown
	end
	eq(moved(400, 400), 1, "the first place"); eq(town(), 7)
	eq(moved(400, 400), 0, "the same place: nothing drawn")
	eq(moved(500, 400), 1, "along x"); eq(town(), 8)
	eq(moved(400, 400), 1, "back"); eq(town(), 7)
	eq(moved(400, 500), 1, "along y"); eq(town(), 8)
	layerTeardown()
end)

print(string.format("\n%d passed, %d failed", passes, failures))
if failures > 0 then os.exit(1) end
