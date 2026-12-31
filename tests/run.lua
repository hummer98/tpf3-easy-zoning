-- Offline tests for Easy Zoning. Run from anywhere:
--   luajit tests/run.lua
-- Only the modules without game API are loaded here
-- (content/easy_zoning/*.lua). The numbers in the test names are the unit
-- test acceptance conditions of the design.

local root = (arg and arg[0] or "tests/run.lua"):match("^(.*)/tests/[^/]*$") or "."

-- The game's GUI Lua ("Lua 5.2") has a table.unpack that ignores i and j
-- and gives the whole table, and no global unpack (measured
-- 2026-12-08). run.lua runs everything a second time with
-- EZ_GAME_UNPACK=1, which puts that unpack here, so the content cannot
-- lean on the range; the tests' own unpack is the real one.
local realUnpack = table.unpack or unpack
if os.getenv("EZ_GAME_UNPACK") == "1" then
	table.unpack = function(t) return realUnpack(t) end
	unpack = nil
end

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
local function near(a, b, eps, msg)
	if type(a) ~= "number" or math.abs(a - b) > (eps or 1e-9) then
		error((msg or "not near") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2)
	end
end
local function truthy(v, msg)
	if not v then error(msg or "expected a true value", 2) end
end

local P = "hummer_easy_zoning::/easy_zoning/"
local geom = require(P .. "geom.lua")
local split = require(P .. "split.lua")
local assign = require(P .. "assign.lua")
local judge = require(P .. "judge.lua")
local lanes = require(P .. "lanes.lua")
local migrate = require(P .. "migrate.lua")
local input = require(P .. "input.lua")
local nets = require("fixtures.nets")

-- a userdata like the game's vectors and entity handles
local function userdata() return newproxy(true) end

local function deg(rad) return rad * 180 / math.pi end
-- every fixture should split without the last-resort rays: a test that
-- only checks the area would pass even if the real lines were dropped
local function runSplit(f, R)
	local r = split.split(split.fromEdges(f.nodes, f.edges), f.center, R or 300)
	for _, t in ipairs(r.trace or {}) do
		if t.why == "fallback_rays" then error("fell back to plain rays", 2) end
	end
	return r
end
local function lineBy(r, why)
	for _, l in ipairs(r.lines) do if l.why == why then return l end end
end
local function lastPt(l) return l.pts[#l.pts] end
local function areaSum(r)
	local s = 0
	for _, p in ipairs(r.parcels) do s = s + geom.area(p.poly) end
	return s
end
-- the point lies on the side of the split's square (half side R, turned
-- by r.angle about r.center)
local function onSquare(p, r, eps)
	local co, si = math.cos(r.angle), math.sin(r.angle)
	local dx, dy = p[1] - r.center[1], p[2] - r.center[2]
	local u, v = dx * co + dy * si, -dx * si + dy * co
	near(math.max(math.abs(u), math.abs(v)), r.radius, eps or 1e-6, "on the square's side")
end
local function parcelsSimple(r)
	for i, p in ipairs(r.parcels) do
		if geom.selfIntersects(p.poly) then error("parcel " .. i .. " intersects itself", 2) end
		if geom.area(p.poly) < -1e-6 then error("parcel " .. i .. " runs clockwise", 2) end
	end
end

------------------------------------------------------------------------
-- geom
------------------------------------------------------------------------

test("geom: angles, differences, counter-clockwise gaps", function()
	near(deg(geom.angle(1, 0)), 0)
	near(deg(geom.angle(0, -1)), 270)
	near(deg(geom.angDiff(math.rad(350), math.rad(10))), 20, 1e-9)
	near(deg(geom.ccw(math.rad(350), math.rad(10))), 20, 1e-9)
	near(deg(geom.ccw(math.rad(10), math.rad(350))), 340, 1e-9)
end)

test("geom: point in polygon, area, self-intersection", function()
	local sq = { { 0, 0 }, { 10, 0 }, { 10, 10 }, { 0, 10 } }
	truthy(geom.pointInPolygon(5, 5, sq))
	truthy(not geom.pointInPolygon(15, 5, sq))
	near(geom.area(sq), 100)
	truthy(not geom.selfIntersects(sq))
	truthy(geom.selfIntersects({ { 0, 0 }, { 10, 10 }, { 10, 0 }, { 0, 10 } }), "a bow tie")
	-- nil, empty, junk: no error
	truthy(not geom.pointInPolygon(0, 0, nil))
	eq(geom.area({}), 0)
	truthy(not geom.selfIntersects(nil))
end)

test("geom: segment crossing, leaving the circle, ray to the circle", function()
	local t, u = geom.segCross({ 0, 0 }, { 10, 0 }, { 5, -5 }, { 5, 5 })
	near(t, 0.5); near(u, 0.5)
	eq(geom.segCross({ 0, 0 }, { 10, 0 }, { 0, 1 }, { 10, 1 }), nil, "parallel")
	near(geom.circleExit({ 0, 0 }, { 20, 0 }, { 0, 0 }, 10), 0.5)
	local p = geom.rayToCircle({ 0, 0 }, math.rad(90), { 0, 0 }, 10)
	near(p[1], 0, 1e-9); near(p[2], 10, 1e-9)
end)

test("geom: Hermite curve meets its ends", function()
	local pts = geom.hermite({ 0, 0 }, { 100, 0 }, { 0, 100 }, { 0, -100 }, 8)
	eq(#pts, 9)
	near(pts[1][1], 0); near(pts[9][1], 100); near(pts[9][2], 0)
	truthy(pts[5][2] > 0, "bulges to the tangents' side")
end)

------------------------------------------------------------------------
-- split (1-7)
------------------------------------------------------------------------

test("split: a cross gives 4 lines and 4 parcels covering the square", function()
	local r = runSplit(nets.cross(), 300)
	truthy(r.ok, r.why)
	eq(#r.lines, 4); eq(#r.parcels, 4)
	local full = 4 * 300 * 300
	near(areaSum(r), full, full * 1e-9, "sum of the areas = (2R)^2")
	for i, l in ipairs(r.lines) do
		eq(l.why, "follow", "line " .. i)
		onSquare(lastPt(l), r)
		near(deg(l.angle), (i - 1) * 90, 1e-6, "lines in angle order")
	end
	parcelsSimple(r)
	-- a point in each quadrant lies in the parcel between the lines
	truthy(geom.pointInPolygon(100, 100, r.parcels[1].poly))
	truthy(geom.pointInPolygon(-100, 100, r.parcels[2].poly))
	truthy(geom.pointInPolygon(-100, -100, r.parcels[3].poly))
	truthy(geom.pointInPolygon(100, -100, r.parcels[4].poly))
end)

test("split: a T gives 3 followed lines and 1 extension opposite the stem", function()
	local r = runSplit(nets.tee(), 300)
	truthy(r.ok, r.why)
	eq(#r.lines, 4); eq(#r.parcels, 4)
	local ext = lineBy(r, "extend_t")
	truthy(ext, "an extend_t line")
	local p = lastPt(ext)
	near(deg(geom.angle(p[1], p[2])), 270, 1, "opposite the 90 deg stem +-1 deg")
	local n = 0
	for _, l in ipairs(r.lines) do if l.why == "follow" then n = n + 1 end end
	eq(n, 3)
	near(areaSum(r), 360000, 360000 * 1e-9)
	parcelsSimple(r)
end)

test("split: a skewed T extends opposite the street off the straightest pair", function()
	local r = runSplit(nets.star({ 10, 100, 185 }), 300)
	truthy(r.ok, r.why)
	local p = lastPt(lineBy(r, "extend_t"))
	near(deg(geom.angle(p[1], p[2])), 280, 1)
end)

test("split: 5 streets: the 4 nearest a cross (tie by the smaller edge ids)", function()
	-- {0,80,180,270} and {0,100,180,270} are equally near a cross; ids
	-- 1,2,4,5 come before 1,3,4,5
	local r = runSplit(nets.star({ 0, 80, 100, 180, 270 }), 300)
	truthy(r.ok, r.why)
	local got = {}
	for _, l in ipairs(r.lines) do got[#got + 1] = tostring(l.edges[1]) end
	eq(table.concat(got, ","), "1,2,4,5")
	-- the order of the input does not change the choice
	local f = nets.star({ 0, 80, 100, 180, 270 })
	f.edges = { f.edges[5], f.edges[3], f.edges[1], f.edges[4], f.edges[2] }
	r = runSplit(f, 300)
	got = {}
	for _, l in ipairs(r.lines) do got[#got + 1] = tostring(l.edges[1]) end
	eq(table.concat(got, ","), "1,2,4,5")
end)

test("split: 6 streets: the exact cross is chosen", function()
	local r = runSplit(nets.star({ 0, 45, 90, 180, 200, 270 }), 300)
	truthy(r.ok, r.why)
	local got = {}
	for _, l in ipairs(r.lines) do got[#got + 1] = tostring(l.edges[1]) end
	eq(table.concat(got, ","), "1,3,4,6")
	parcelsSimple(r)
end)

test("split: a dead end goes on straight along its last direction to the square", function()
	local r = runSplit(nets.deadEnd(), 300)
	truthy(r.ok, r.why)
	local l = lineBy(r, "straight_cut")
	truthy(l, "a straight_cut line")
	local p = lastPt(l)
	onSquare(p, r)
	-- the last street piece runs from (50, 0) to (100, 50): 45 deg
	near(deg(geom.angle(p[1] - 100, p[2] - 50)), 45, 1e-6)
	local seen = false
	for _, t in ipairs(r.trace) do if t.why == "dead_end" then seen = true end end
	truthy(seen, "the trace says dead_end")
	parcelsSimple(r)
end)

test("split: only branches over 45 deg at the next junction: cut there", function()
	local r = runSplit(nets.nextJunction({ 90, 270 }), 300)
	truthy(r.ok, r.why)
	local l = r.lines[1]
	eq(l.why, "straight_cut")
	near(lastPt(l)[1], 300, 1e-6); near(lastPt(l)[2], 0, 1e-6)
	local seen = false
	for _, t in ipairs(r.trace) do if t.why == "too_sharp" then seen = true end end
	truthy(seen)
end)

test("split: the branch nearest straight on is followed", function()
	local r = runSplit(nets.nextJunction({ 30, 90, 300 }), 300)
	truthy(r.ok, r.why)
	local l = r.lines[1]
	eq(l.why, "follow")
	eq(l.edges[2], 11, "the 30 deg branch (300 deg is 60 off)")
	onSquare(lastPt(l), r)
	-- 45 deg exactly is still followed
	r = runSplit(nets.nextJunction({ 45, 90 }), 300)
	eq(r.lines[1].why, "follow")
end)

test("split: a ring stops at the node seen twice; parcels stay simple", function()
	local r = runSplit(nets.ring(), 300)
	truthy(r.ok, r.why)
	local seen = false
	for _, t in ipairs(r.trace) do if t.why == "revisit" then seen = true end end
	truthy(seen, "the trace says revisit")
	for _, l in ipairs(r.lines) do onSquare(lastPt(l), r) end
	parcelsSimple(r)
end)

test("split: a line stops after MAX_EDGES edges", function()
	-- R 1000: the 3 m chain stays inside the square past the limit
	local M = split.MAX_EDGES
	eq(M, 256)
	local r = runSplit(nets.chain(M + 6), 1000)
	truthy(r.ok, r.why)
	local l = r.lines[1]
	eq(#l.edges, M)
	eq(l.why, "straight_cut")
	local seen = false
	for _, t in ipairs(r.trace) do if t.why == "limit" then seen = true end end
	truthy(seen)
	-- one under: not cut by the limit (the chain's dead end cuts it)
	r = runSplit(nets.chain(M - 1), 1000)
	eq(#r.lines[1].edges, M - 1)
	for _, t in ipairs(r.trace) do truthy(t.why ~= "limit", "under the limit") end
	-- one over: cut at the limit
	r = runSplit(nets.chain(M + 1), 1000)
	eq(#r.lines[1].edges, M)
end)

test("split: at the largest radius a line of 12 m streets runs to the side, not to the limit", function()
	-- 2000 m from the centre to the east side: 167 streets of 12 m reach
	-- it, and 200 run past it
	local r = runSplit(nets.chain(200, 12), input.RADIUS_MAX)
	truthy(r.ok, r.why)
	local l = r.lines[1]
	eq(l.why, "follow", "the line leaves the square by its streets")
	truthy(#l.edges < split.MAX_EDGES)
	for _, t in ipairs(r.trace) do truthy(t.why ~= "limit", "no limit at 2000 m") end
	near(lastPt(l)[1], input.RADIUS_MAX, 1e-6)
	parcelsSimple(r)
end)

test("split: two crossing lines: the parcels do not cross themselves", function()
	local r = runSplit(nets.crossing(), 300)
	truthy(r.ok, r.why)
	eq(#r.parcels, 4)
	parcelsSimple(r)
	local full = 360000
	near(areaSum(r), full, full * 1e-9)
	-- no two lines cross any more
	for i = 1, 4 do
		for j = i + 1, 4 do
			truthy(not split.linesCross(r.lines[i].pts, r.lines[j].pts), "lines " .. i .. " and " .. j)
		end
	end
	truthy(lineBy(r, "circle"), "a line cut at the crossing")
end)

test("split: refusals: nil, empty, isolated, 2 streets, userdata, bad radius", function()
	eq(split.split(nil, 0, 300).why, "bad_input")
	eq(split.split(userdata(), 0, 300).why, "bad_input")
	eq(split.split({}, 0, 300).why, "no_node")
	eq(split.split({ [0] = { pos = { 0, 0 } } }, 0, 300).why, "not_junction")
	eq(split.split({ [0] = { pos = { 0, 0 }, edges = {} } }, 0, 300).why, "not_junction")
	eq(runSplit(nets.star({ 0, 180 })).why, "not_junction")
	eq(runSplit(nets.star({ 0, 90, 180 }), nil).ok, true, "the default radius")
	eq(split.split(split.fromEdges(nets.cross().nodes, nets.cross().edges), 0, -5).why, "bad_radius")
	eq(split.split(split.fromEdges(nets.cross().nodes, nets.cross().edges), 0, 0 / 0).why, "bad_radius")
	eq(split.split(split.fromEdges(nets.cross().nodes, nets.cross().edges), nil, 300).why, "no_node")
	eq(split.split(split.fromEdges(nets.cross().nodes, nets.cross().edges), 0, 300).ok, true)
	-- junk edges are not streets
	eq(split.split({ [0] = { pos = { 0, 0 }, edges = { "x", { id = 1 }, { id = 2, pts = { { 0, 0 } } } } } }, 0, 300).why,
		"not_junction")
	-- refusals carry no lines
	eq(split.split(nil, 0, 300).lines, nil)
	-- fromEdges tolerates junk
	local net = split.fromEdges(nil, nil)
	eq(next(net), nil)
	net = split.fromEdges({ [1] = { 0, 0 } }, { { id = 1, a = 1, b = 99 }, "junk" })
	eq(#net[1].edges, 0, "an edge to a missing node is left out")
end)

test("split: two streets at the same angle: refused, not empty parcels", function()
	local f = nets.star({ 0, 0, 90, 180 })
	local r = split.split(split.fromEdges(f.nodes, f.edges), f.center, 300)
	eq(r.ok, false)
	eq(r.why, "degenerate")
	-- an edge without an id is dropped (tracing compares ids)
	local net = split.fromEdges({ [0] = { 0, 0 }, [1] = { 10, 0 } }, { { a = 0, b = 1 } })
	eq(#net[0].edges, 0)
end)

test("split: userdata ids for nodes and edges", function()
	local a, b, c, d, e = userdata(), userdata(), userdata(), userdata(), userdata()
	local nodes = { [a] = { 0, 0 }, [b] = { 400, 0 }, [c] = { 0, 400 }, [d] = { -400, 0 }, [e] = { 0, -400 } }
	local edges = {
		{ id = userdata(), a = a, b = b }, { id = userdata(), a = a, b = c },
		{ id = userdata(), a = a, b = d }, { id = userdata(), a = a, b = e },
	}
	local r = split.split(split.fromEdges(nodes, edges), a, 300)
	truthy(r.ok, r.why)
	eq(#r.parcels, 4)
end)

------------------------------------------------------------------------
-- the auto zone's square, its turn, merging two parcels
------------------------------------------------------------------------

test("geom.squareExit and rayToSquare: 4 sides, a corner, turned, outside, zero length", function()
	local c, R = { 0, 0 }, 100
	-- from the centre out through each side (axis-aligned)
	near(geom.squareExit(c, { 200, 0 }, c, R, 0), 0.5)
	near(geom.squareExit(c, { 0, 200 }, c, R, 0), 0.5)
	near(geom.squareExit(c, { -200, 0 }, c, R, 0), 0.5)
	near(geom.squareExit(c, { 0, -400 }, c, R, 0), 0.25)
	-- still inside: nil, like circleExit
	eq(geom.squareExit(c, { 50, 50 }, c, R, 0), nil)
	-- exactly through a corner
	near(geom.squareExit(c, { 200, 200 }, c, R, 0), 0.5)
	local p = geom.rayToSquare(c, math.rad(45), c, R, 0)
	near(p[1], 100, 1e-9); near(p[2], 100, 1e-9)
	-- turned by pi/4: the ray at 0 now meets a corner at R*sqrt(2)
	p = geom.rayToSquare(c, 0, c, R, math.pi / 4)
	near(p[1], 100 * math.sqrt(2), 1e-9); near(p[2], 0, 1e-9)
	near(geom.squareExit(c, { 300, 0 }, c, R, math.pi / 4), 100 * math.sqrt(2) / 300, 1e-12)
	-- a negative turn is the same square as its turn by a quarter
	local a = geom.rayToSquare(c, math.rad(10), c, R, math.rad(-30))
	local b = geom.rayToSquare(c, math.rad(10), c, R, math.rad(60))
	near(a[1], b[1], 1e-9); near(a[2], b[2], 1e-9)
	-- not from the centre: from (50, 0) going west leaves at x = -100
	p = geom.rayToSquare({ 50, 0 }, math.pi, c, R, 0)
	near(p[1], -100, 1e-9); near(p[2], 0, 1e-9)
	-- a segment that starts outside and runs through: where it leaves
	near(geom.squareExit({ -200, 0 }, { 200, 0 }, c, R, 0), 0.75)
	-- a segment that misses the square: nil
	eq(geom.squareExit({ -200, 150 }, { 200, 150 }, c, R, 0), nil)
	-- a ray from outside pointing away: the point itself
	p = geom.rayToSquare({ 200, 0 }, 0, c, R, 0)
	near(p[1], 200); near(p[2], 0)
	-- zero length, both outside and inside: no error
	eq(geom.squareExit({ 200, 0 }, { 200, 0 }, c, R, 0), nil)
	eq(geom.squareExit(c, c, c, R, 0), nil)
	-- insideSquare and the corners between two side points
	truthy(geom.insideSquare({ 99, -99 }, c, R, 0))
	truthy(not geom.insideSquare({ 101, 0 }, c, R, 0))
	local cs = geom.squareCorners(c, R, 0, { 100, 0 }, { 0, -100 })
	eq(#cs, 3, "east to south counter-clockwise passes 3 corners")
	near(cs[1][1], 100, 1e-9); near(cs[1][2], 100, 1e-9)
	near(cs[3][1], -100, 1e-9); near(cs[3][2], -100, 1e-9)
	eq(#geom.squareCorners(c, R, 0, { 100, 0 }, { 0, 100 }), 1)
end)

test("split: the square: a cross, (2R)^2, outer ends on the sides, turned with the angle", function()
	local f = nets.cross()
	local net = split.fromEdges(f.nodes, f.edges)
	for _, deg in ipairs({ 0, 30 }) do
		local r = split.split(net, f.center, 300, math.rad(deg))
		truthy(r.ok, r.why)
		eq(#r.parcels, 4)
		near(r.angle, math.rad(deg), 1e-12)
		near(areaSum(r), 360000, 360000 * 1e-9)
		for _, l in ipairs(r.lines) do onSquare(lastPt(l), r) end
		parcelsSimple(r)
		-- every point of every parcel lies in the square, and its corners
		-- are points of the parcels
		local corners = 0
		for _, pc in ipairs(r.parcels) do
			for _, q in ipairs(pc.poly) do
				truthy(geom.insideSquare(q, r.center, 300, r.angle, 1e-6), "inside the square")
				local u = q[1] * math.cos(r.angle) + q[2] * math.sin(r.angle)
				local v = -q[1] * math.sin(r.angle) + q[2] * math.cos(r.angle)
				if math.abs(math.abs(u) - 300) < 1e-6 and math.abs(math.abs(v) - 300) < 1e-6 then corners = corners + 1 end
			end
		end
		eq(corners, 4, "the 4 corners at " .. deg .. " deg")
	end
	-- turned by 30 deg: the corner of the axis square at (300, 300) is out,
	-- the turned one at 75 deg (R sqrt 2 from the centre) is in
	local r = split.split(net, f.center, 300, math.rad(30))
	local inAny = false
	for _, pc in ipairs(r.parcels) do
		if geom.pointInPolygon(290, 290, pc.poly) then inAny = true end
	end
	truthy(not inAny, "(290, 290) is outside the turned square")
	local q = nets.polar(75, 300 * math.sqrt(2) - 5)
	inAny = false
	for _, pc in ipairs(r.parcels) do
		if geom.pointInPolygon(q[1], q[2], pc.poly) then inAny = true end
	end
	truthy(inAny, "just inside the turned corner")
	-- no angle: split.orientation's
	r = split.split(net, f.center, 300)
	near(r.angle, 0, 1e-12)
	-- a bad angle is bad input
	eq(split.split(net, f.center, 300, 0 / 0).why, "bad_input")
end)

test("split.orientation: the longest first edge; a tie to the smaller id; 1 edge; zero length", function()
	-- the 90 deg street is longest
	local f = nets.star({ 0, 90, 180, 270 })
	f.nodes[2] = nets.polar(90, 600)
	local net = split.fromEdges(f.nodes, f.edges)
	local a, id, len = split.orientation(net, f.center)
	near(deg(a), 90, 1e-9); eq(id, 2); near(len, 600, 1e-9)
	eq(split.split(net, f.center, 300).angle, a, "split takes it")
	-- only the first edge counts, with its bends: a short first edge that
	-- runs on far does not win
	f = nets.nextJunction({ 0 })
	net = split.fromEdges(f.nodes, f.edges)
	a, id = split.orientation(net, f.center)
	eq(id, 1, "the 400 m streets beat the 100 m first edge; 1 is the smallest")
	near(deg(a), 90, 1e-9)
	-- a tie: the smaller id, whatever the order of the edges
	f = nets.star({ 0, 90, 180, 270 })
	f.edges = { f.edges[3], f.edges[4], f.edges[2], f.edges[1] }
	a, id = split.orientation(split.fromEdges(f.nodes, f.edges), f.center)
	eq(id, 1); near(deg(a), 0, 1e-9)
	-- a bend makes the first edge longer
	f = nets.star({ 0, 90, 180, 270 })
	f.edges[3].mid = { { -200, 100 } }
	a, id = split.orientation(split.fromEdges(f.nodes, f.edges), f.center)
	eq(id, 3)
	-- 1 edge; an edge of zero length is not a street
	f = nets.star({ 45 })
	a, id = split.orientation(split.fromEdges(f.nodes, f.edges), f.center)
	near(deg(a), 45, 1e-9); eq(id, 1)
	net = { [0] = { pos = { 0, 0 }, edges = { { id = 7, to = 1, pts = { { 0, 0 }, { 0, 0 } } } } } }
	a, id, len = split.orientation(net, 0)
	eq(a, 0); eq(id, nil); eq(len, 0)
	-- nil, empty, userdata: 0
	eq(split.orientation(nil, 0), 0)
	eq(split.orientation({}, 0), 0)
	eq(split.orientation(userdata(), 0), 0)
	eq(split.orientation(net, nil), 0)
end)

-- the points of q that are in p (the shared line's inner points must go)
local function hasPt(poly, p)
	for _, q in ipairs(poly) do if geom.same(q, p) then return true end end
	return false
end
local function mergeOk(a, b)
	local m, why = split.mergeParcels(a, b)
	truthy(m, "merged: " .. tostring(why))
	truthy(not geom.selfIntersects(m), "the merge crosses itself")
	near(geom.area(m), geom.area(a.poly or a) + geom.area(b.poly or b), 1e-6 * (geom.area(a.poly or a) + geom.area(b.poly or b)))
	return m
end

-- two streets out of the centre that meet again at node 9 and go on as one
local function mergingNet()
	local nodes = {
		[0] = { 0, 0 }, [1] = { -400, 0 }, [2] = { 0, -400 },
		[7] = { 50, 100 }, [8] = { 100, 50 }, [9] = { 150, 150 }, [10] = { 400, 300 },
	}
	local edges = {
		{ id = 1, a = 0, b = 1 }, { id = 2, a = 0, b = 2 },
		{ id = 7, a = 0, b = 7 }, { id = 8, a = 0, b = 8 },
		{ id = 17, a = 7, b = 9 }, { id = 18, a = 8, b = 9 }, { id = 19, a = 9, b = 10 },
	}
	return { center = 0, nodes = nodes, edges = edges }
end

test("split.mergeParcels: neighbours become one polygon without the line between", function()
	-- a cross: parcels 1 and 2 share the 90 deg line; the merge is the
	-- north half, the centre and the line's end dropped as straight
	local r = runSplit(nets.cross(), 300)
	local m = mergeOk(r.parcels[1], r.parcels[2])
	near(geom.area(m), 180000, 1e-3)
	truthy(not hasPt(m, { 0, 300 }), "the shared line's end on the side is gone")
	eq(#m, 4, "a rectangle")
	-- the same the other way round, and a turned square
	mergeOk(r.parcels[2], r.parcels[1])
	r = split.split(split.fromEdges(nets.cross().nodes, nets.cross().edges), 0, 300, math.rad(30))
	mergeOk(r.parcels[4], r.parcels[1])
	-- a line that bends along the street: its bend points go too
	r = runSplit(nets.nextJunction({ 30, 90, 300 }), 300)
	local bent = r.lines[1]
	truthy(#bent.pts >= 3, "the first line bends")
	m = mergeOk(r.parcels[4], r.parcels[1])
	for k = 2, #bent.pts - 1 do truthy(not hasPt(m, bent.pts[k]), "bend " .. k .. " is gone") end
	-- a shared tail after a merge of two streets
	local f = mergingNet()
	r = runSplit(f, 300)
	truthy(r.ok, r.why)
	truthy(lineBy(r, "merge"), "a merge line")
	for k = 1, #r.parcels do
		local k2 = k % #r.parcels + 1
		local mm = mergeOk(r.parcels[k], r.parcels[k2])
		truthy(not hasPt(mm, { 50, 100 }) or not hasPt(mm, { 100, 50 }), "one street's inner node is gone")
	end
	-- a shared tail after a crossing
	r = runSplit(nets.crossing(), 300)
	truthy(lineBy(r, "circle"))
	for k = 1, #r.parcels do mergeOk(r.parcels[k], r.parcels[k % #r.parcels + 1]) end
end)

test("split.mergeParcels: not neighbours, nothing shared, empty, 2 points: nil and why", function()
	local r = runSplit(nets.cross(), 300)
	local m, why = split.mergeParcels(r.parcels[1], r.parcels[3])
	eq(m, nil); eq(why, "not_adjacent", "only the centre in common")
	m, why = split.mergeParcels({ { 0, 0 }, { 1, 0 }, { 0, 1 } }, { { 5, 5 }, { 6, 5 }, { 5, 6 } })
	eq(m, nil); eq(why, "no_shared_line")
	eq(select(2, split.mergeParcels({}, r.parcels[1])), "bad_input")
	eq(select(2, split.mergeParcels(r.parcels[1], { poly = {} })), "bad_input")
	eq(select(2, split.mergeParcels({ { 0, 0 }, { 1, 0 } }, r.parcels[1])), "bad_input")
	eq(select(2, split.mergeParcels(nil, nil)), "bad_input")
	eq(select(2, split.mergeParcels(userdata(), r.parcels[1])), "bad_input")
	-- the same parcel twice: everything shared, no polygon left
	eq(select(2, split.mergeParcels(r.parcels[1], r.parcels[1])), "merge_failed")
	-- two triangles sharing an edge the same way round (one runs
	-- clockwise): not a line taken out, a polygon that does not add up
	m, why = split.mergeParcels({ { 0, 0 }, { 1, 0 }, { 0, 1 } }, { { 0, 0 }, { 1, 0 }, { 1, 1 } })
	eq(m, nil)
end)

test("split: a T and a 5-street junction: 4 parcels; the T's halves merge over extend_t", function()
	local r = runSplit(nets.tee(), 300)
	truthy(r.ok, r.why)
	eq(#r.parcels, 4)
	-- the parcels on each side of the extend_t line
	local ext
	for k, l in ipairs(r.lines) do if l.why == "extend_t" then ext = k end end
	truthy(ext)
	local before = (ext - 2) % 4 + 1
	local m = mergeOk(r.parcels[before], r.parcels[ext])
	eq(#m, 4, "the south half is one rectangle")
	near(geom.area(m), 180000, 1e-3)
	r = runSplit(nets.star({ 0, 80, 100, 180, 270 }), 300)
	truthy(r.ok, r.why)
	eq(#r.parcels, 4)
	for k = 1, 4 do mergeOk(r.parcels[k], r.parcels[k % 4 + 1]) end
end)

------------------------------------------------------------------------
-- thinner lines (T1-T9; T11 is in run_game.lua)
------------------------------------------------------------------------

local before = require("fixtures.split_0_1_3")

-- the thinning's record in the trace: the tolerance used and, for each
-- line, the points before and after
local function thinLog(r)
	for _, t in ipairs(r.trace or {}) do if t.why == "thin" then return t end end
end
local function hasWhy(r, why)
	for _, t in ipairs(r.trace or {}) do if t.why == why then return true end end
	return false
end
local function inner(l) return #l.pts - 2 end
local function samePts(a, b)
	if #a ~= #b then return false end
	for i = 1, #a do if not geom.same(a[i], b[i]) then return false end end
	return true
end
-- the points of a line from p on, or nil
local function from(l, p)
	for i, q in ipairs(l.pts) do
		if geom.same(p, q) then
			local out = {}
			for k = i, #l.pts do out[#out + 1] = l.pts[k] end
			return out
		end
	end
end

-- the parcels fill the square with no gap: simple, (2R)^2 together, and
-- every edge that is not on the square's side is some other parcel's edge
-- the other way round (so the points on a border are the same)
local function parcelsFit(r)
	parcelsSimple(r)
	near(areaSum(r), 4 * r.radius ^ 2, 4e-6 * r.radius ^ 2, "sum of the areas")
	local co, si = math.cos(r.angle), math.sin(r.angle)
	local function sides(p)
		local dx, dy = p[1] - r.center[1], p[2] - r.center[2]
		local u, v = dx * co + dy * si, -dx * si + dy * co
		local e = r.radius - 1e-5
		return { u >= e, u <= -e, v >= e, v <= -e }
	end
	local function key(p, q) return string.format("%.6f,%.6f>%.6f,%.6f", p[1] + 0, p[2] + 0, q[1] + 0, q[2] + 0) end
	local has = {}
	for _, p in ipairs(r.parcels) do
		for i = 1, #p.poly do has[key(p.poly[i], p.poly[i % #p.poly + 1])] = true end
	end
	for k, p in ipairs(r.parcels) do
		for i = 1, #p.poly do
			local a, b = p.poly[i], p.poly[i % #p.poly + 1]
			local sa, sb, onSide = sides(a), sides(b), false
			for s = 1, 4 do onSide = onSide or (sa[s] and sb[s]) end
			if not onSide and not has[key(b, a)] then
				error("parcel " .. k .. ": no neighbour along " .. key(a, b), 2)
			end
		end
	end
end

-- what must hold on any net, new against before: T4, T5, T8 and T6's
-- "the same square, the same streets, the same cuts". Returns both.
local function thinAgainstBefore(f, R)
	local net = split.fromEdges(f.nodes, f.edges)
	local o = before.split(net, f.center, R)
	local r = split.split(net, f.center, R)
	eq(r.ok, o.ok, "ok as before")
	if not o.ok then return r, o end
	eq(r.angle, o.angle, "the square's turn")
	eq(hasWhy(r, "fallback_rays"), hasWhy(o, "fallback_rays"), "fallback as before")
	parcelsFit(r)
	for k, l in ipairs(r.lines) do
		local lo = o.lines[k]
		eq(table.concat(l.edges, ","), table.concat(lo.edges, ","), "line " .. k .. " follows the same streets")
		eq(l.why, lo.why)
		eq(l.angle, lo.angle)
		truthy(#l.pts <= #lo.pts, "line " .. k .. " has no more points than before")
		truthy(geom.same(l.pts[1], lo.pts[1]) and geom.same(lastPt(l), lastPt(lo)), "the same ends")
		if l.why == "straight_cut" then
			truthy(geom.same(l.pts[#l.pts - 1], lo.pts[#lo.pts - 1]), "line " .. k .. ": the cut starts where it did")
		end
	end
	for k = 1, #r.parcels do
		local k2 = k % #r.parcels + 1
		if before.mergeParcels(o.parcels[k], o.parcels[k2]) then mergeOk(r.parcels[k], r.parcels[k2]) end
	end
	return r, o
end

local function parcelAt(r, x, y)
	for k, p in ipairs(r.parcels) do if geom.pointInPolygon(x, y, p.poly) then return k end end
end

-- the true way a line takes: the streets' curves in small steps
local function trueWay(f, l)
	local byId = {}
	for _, e in ipairs(f.edges) do byId[e.id] = e end
	local way, cur = {}, f.center
	for _, id in ipairs(l.edges) do
		local e = byId[id]
		local h = e.curve or { f.nodes[e.a], f.nodes[e.b] }
		for i = 0, 64 do
			local s = e.a == cur and i / 64 or 1 - i / 64
			way[#way + 1] = e.curve and nets.onCurve(h, s)
				or { h[1][1] + s * (h[2][1] - h[1][1]), h[1][2] + s * (h[2][2] - h[1][2]) }
		end
		cur = e.a == cur and e.b or e.a
	end
	return way
end

test("thin T1: a straight street with junctions on the way has no points between", function()
	-- 11 junctions every 25 m to the east, each with a side street
	local f = nets.chain(11, 25)
	for i = 1, 11 do
		f.nodes[500 + i] = { 25 * i, 60 }
		f.edges[#f.edges + 1] = { id = 500 + i, a = 100 + i, b = 500 + i }
	end
	f.nodes[600] = { 400, 0 }
	f.edges[#f.edges + 1] = { id = 600, a = 111, b = 600 }
	local r, o = thinAgainstBefore(f, 300)
	eq(#o.lines[1].pts, 13, "before: every junction")
	for k, l in ipairs(r.lines) do eq(inner(l), 0, "line " .. k) end
	-- two streets that become one, which goes on straight for 400 m
	f = { center = 0, nodes = { [0] = { 0, 0 }, [1] = { 50, 100 }, [2] = { 100, 50 }, [3] = { 150, 150 },
		[90] = { -500, 0 }, [91] = { 0, -500 } }, edges = { { id = 1, a = 0, b = 1 }, { id = 2, a = 0, b = 2 },
		{ id = 3, a = 1, b = 3 }, { id = 4, a = 2, b = 3 }, { id = 90, a = 0, b = 90 }, { id = 91, a = 0, b = 91 } } }
	local prev = 3
	for i = 1, 14 do
		f.nodes[10 + i] = { 150 + 20 * i, 150 + 20 * i }
		f.nodes[30 + i] = { 150 + 20 * i + 40, 150 + 20 * i - 40 }
		f.edges[#f.edges + 1] = { id = 10 + i, a = prev, b = 10 + i }
		f.edges[#f.edges + 1] = { id = 30 + i, a = 10 + i, b = 30 + i }
		prev = 10 + i
	end
	r, o = thinAgainstBefore(f, 400)
	truthy(lineBy(r, "merge"), "the two merge")
	local n, tails = 0, {}
	for _, l in ipairs(r.lines) do
		local t = from(l, { 150, 150 })
		if t then n = n + 1; tails[n] = t; eq(#t, 2, "nothing between the merge and the end") end
	end
	eq(n, 2, "two lines go through the merge")
	truthy(samePts(tails[1], tails[2]), "the same points on both")
	truthy(#from(lineBy(o, "merge"), { 150, 150 }) > 10, "before: every junction")
end)

-- an arc of radius 100 m that turns 90 degrees left, a node every 22 m,
-- after `lead` m straight and with `after` m straight behind it
local function rightAngle(lead, after, phase)
	local pts, len = {}, lead + 50 * math.pi + after
	local s = phase
	while s < len + 22 do
		local a = math.max(0, math.min(math.pi / 2, (s - lead) / 100))
		local x, y = math.min(s, lead) + 100 * math.sin(a), 100 * (1 - math.cos(a))
		y = y + math.max(0, s - lead - 50 * math.pi)
		pts[#pts + 1] = { x, y }
		s = s + 22
	end
	return pts
end

test("thin T2: a right-angle curve of 100 m: 2 points, 3 with straight streets on both sides", function()
	for _, err in ipairs({ false, 0.63 }) do
		for phase = 2, 22, 4 do
			for _, case in ipairs({ { 0, 0, 100, 2 }, { 100, 110, 205, 3 } }) do
				local f = nets.star({ 180, 270 }, 900)
				-- the third street, away from the curve
				f.nodes[3] = nets.polar(225, 900)
				f.edges[#f.edges + 1] = { id = 3, a = 0, b = 3 }
				local pts = rightAngle(case[1], case[2], phase)
				nets.addRoad(f, 100, pts, err or nil)
				local net = split.fromEdges(f.nodes, f.edges)
				local r = split.split(net, 0, case[3], 0)
				local o = before.split(net, 0, case[3], 0)
				local curve, was
				for k, l in ipairs(r.lines) do if l.edges[1] == 101 then curve, was = l, o.lines[k] end end
				eq(curve.why, "follow")
				truthy(#was.pts >= 6, "before: a point every 22 m")
				truthy(inner(curve) <= case[4], string.format("lead %d phase %d err %s: %d points", case[1], phase,
					tostring(err), inner(curve)))
				for _, p in ipairs(was.pts) do truthy(nets.distLine(p, curve.pts) <= 6 + 1e-6, "within 6 m") end
				parcelsFit(r)
			end
		end
	end
end)

test("thin T3: the line stays within 7 m of the street's true curve where the bends come within 7 m of it", function()
	local checked, dropped, worst, big = 0, 0, 0, 0
	local function check(h, name)
		-- turn the curve so its start runs east, with 3 streets away from it
		local f = nets.star({ 150, 200, 270 }, 900)
		f.nodes[50] = h[2]
		local e = nets.curved(50, 0, 50, h)
		f.edges[#f.edges + 1] = e
		if e.err > 7 then return end
		-- the error as the mod measures it, not the test's
		local measured = geom.hermiteErr(h[1], h[2], h[3], h[4], 4)
		near(measured, e.err, 0.05, name .. ": the error measured")
		e.err = measured
		local net = split.fromEdges(f.nodes, f.edges)
		local r = split.split(net, 0, 400, 0)
		local l
		for _, x in ipairs(r.lines) do if x.edges[1] == 50 then l = x end end
		if not l or l.why ~= "straight_cut" then return end
		checked = checked + 1
		if e.err > 2 then big = big + 1 end
		dropped = dropped + (5 + 1 - #l.pts)
		for i = 0, 256 do
			local d = nets.distLine(nets.onCurve(h, i / 256), l.pts)
			worst = math.max(worst, d)
			truthy(d <= 7.05, string.format("%s: %.3f m off (e %.2f)", name, d, e.err))
		end
	end
	-- arcs: the game's tangents are as long as the arc
	for _, R in ipairs({ 30, 50, 80, 100, 150, 200, 300, 500 }) do
		for len = 20, 160, 20 do
			local a = len / R
			if a <= math.pi / 2 + 1e-9 then
				check({ { 0, 0 }, { R * math.sin(a), R * (1 - math.cos(a)) }, { len, 0 },
					{ len * math.cos(a), len * math.sin(a) } }, "arc R " .. R .. " " .. len .. " m")
			end
		end
	end
	local arcs = checked
	truthy(arcs >= 30, "arcs: " .. arcs)
	-- S curves: both ends run the same way, off the straight line
	for len = 80, 400, 40 do
		for turn = 20, 85, 5 do
			for _, stretch in ipairs({ 1, 1.5, 2 }) do
				local a, t = math.rad(turn), len * stretch
				check({ { 0, 0 }, { len * math.cos(a), -len * math.sin(a) }, { t, 0 }, { t, 0 } },
					string.format("S %d m %d deg x%.1f", len, turn, stretch))
			end
		end
	end
	truthy(big >= 20, "S curves with an error of 2 to 7 m: " .. big)
	truthy(dropped > 0, "points were dropped")
	print(string.format("     T3: %d curves (%d arcs, %d with e > 2 m), %d points dropped, worst %.3f m",
		checked, arcs, big, dropped, worst))
end)

test("thin T4-T6, T8: the fixtures: whole parcels, same streets, no more points", function()
	local list = {
		{ "cross", nets.cross() }, { "tee", nets.tee() }, { "dead end", nets.deadEnd() },
		{ "five", nets.star({ 0, 80, 100, 180, 270 }) }, { "six", nets.star({ 0, 50, 100, 180, 230, 300 }) },
		{ "next", nets.nextJunction({ 30, 90, 300 }) }, { "limit", nets.chain(300, 2) }, { "ring", nets.ring() },
		{ "crossing", nets.crossing() }, { "merging", mergingNet() }, { "dip", nets.dip(5) },
	}
	for _, it in ipairs(list) do
		for _, R in ipairs({ 100, 300, 2000 }) do
			local ok, err = pcall(thinAgainstBefore, it[2], R)
			if not ok then error(it[1] .. " R " .. R .. ": " .. tostring(err)) end
		end
	end
end)

test("thin T4-T6, T8: random towns: whole parcels, same streets, the same use 7 m off the streets", function()
	local nPts, wasPts, seen, uses, whys = 0, 0, 0, 0, {}
	local lower = 0
	for seed = 1, 240 do
		-- every third town keeps its curves within 7 m of the bends' line;
		-- the rest may hold any
		local f = nets.town(seed, { bend = ({ 0.4, 0.7, 1.1 })[seed % 3 + 1], missing = ({ 0.1, 0.3 })[seed % 2 + 1] })
		local R = ({ 100, 180, 300, 450 })[seed % 4 + 1]
		local ok, r, o = pcall(thinAgainstBefore, f, R)
		if not ok then error("town " .. seed .. ": " .. tostring(r)) end
		if r.ok then
			local small, ways = true, {}
			local errs = {}
			for _, e in ipairs(f.edges) do errs[e.id] = e.err end
			for k, l in ipairs(r.lines) do
				nPts, wasPts = nPts + #l.pts, wasPts + #o.lines[k].pts
				whys[l.why] = (whys[l.why] or 0) + 1
				for _, id in ipairs(l.edges) do small = small and errs[id] <= 7 end
				if #l.edges > 0 then ways[#ways + 1] = trueWay(f, l) end
			end
			local t = thinLog(r)
			if t and t.tol < 6 then lower = lower + 1 end
			if small then
				seen = seen + 1
				local rnd = nets.random(seed + 5000)
				local function same(x, y)
					if not geom.insideSquare({ x, y }, r.center, R - 0.01, r.angle) then return end
					for _, w in ipairs(ways) do if nets.distLine({ x, y }, w) < 7 then return end end
					uses = uses + 1
					eq(parcelAt(r, x, y), parcelAt(o, x, y), string.format("town %d: the parcel at %.1f, %.1f", seed, x, y))
				end
				for _ = 1, 40 do
					same(r.center[1] + (rnd() * 2 - 1) * R * 1.4, r.center[2] + (rnd() * 2 - 1) * R * 1.4)
				end
				-- close to the lines, where a difference would show, the
				-- cuts past a dead end first of all
				for _, l in ipairs(o.lines) do
					for i = 2, #l.pts do
						local a, b = l.pts[i - 1], l.pts[i]
						local len = geom.dist(a, b)
						for _ = 1, (i == #l.pts and l.why ~= "follow") and 12 or 1 do
							local s, off = rnd(), (rnd() < 0.5 and -1 or 1) * (0.05 + rnd() * 10)
							same(a[1] + s * (b[1] - a[1]) - off * (b[2] - a[2]) / len,
								a[2] + s * (b[2] - a[2]) + off * (b[1] - a[1]) / len)
						end
					end
				end
			end
		end
	end
	truthy(whys.merge and whys.circle and whys.straight_cut and whys.follow, "every kind of line is there")
	truthy(seen >= 60, "towns compared for the use: " .. seen)
	truthy(uses >= 5000, "points compared: " .. uses)
	truthy(nPts < wasPts * 0.6, "fewer points: " .. nPts .. " of " .. wasPts)
	print(string.format("     random towns: %d -> %d points, %d towns and %d points compared for the use, %d lowered; "
		.. "follow %d merge %d circle %d straight_cut %d", wasPts, nPts, seen, uses, lower, whys.follow, whys.merge,
		whys.circle, whys.straight_cut))
end)

test("thin T6: where thinner lines would lie on each other, the tolerance goes down: what merged still merges", function()
	local f = nets.sliver()
	for _, R in ipairs({ 100, 200, 300, 2000 }) do
		local r, o = thinAgainstBefore(f, R)
		-- the two lines cross 15 m out and go on as one: a small parcel
		-- between them, which 6 m would leave without any area
		for k = 1, 4 do truthy(before.mergeParcels(o.parcels[k], o.parcels[k % 4 + 1]), "before: " .. k .. " merges") end
		local least = math.huge
		for k = 1, 4 do least = math.min(least, geom.area(r.parcels[k].poly)) end
		truthy(least > 1 and least < 100, "R " .. R .. ": the smallest parcel has " .. least .. " m2")
		eq(thinLog(r).tol, 1.5, "R " .. R)
	end
end)

test("thin T7: where thinner lines would cross, the tolerance goes down, to the points as they were at last", function()
	for _, case in ipairs({ { 5, 3 }, { 2.5, 1.5 }, { 1.2, 0 } }) do
		local f = nets.dip(case[1])
		local r, o = thinAgainstBefore(f, 700)
		eq(thinLog(r).tol, case[2], "dip of " .. case[1] .. " m")
		for i = 1, 3 do
			for j = i + 1, 4 do truthy(not split.linesCross(r.lines[i].pts, r.lines[j].pts), "no crossing") end
		end
		if case[2] == 0 then
			for k, l in ipairs(r.lines) do truthy(samePts(l.pts, o.lines[k].pts), "line " .. k .. " as before") end
		end
	end
end)

test("thin: the trace tells the tolerance and the points before and after; no points without a known error", function()
	local f = nets.chain(20, 10)
	local r = split.split(split.fromEdges(f.nodes, f.edges), 0, 300)
	local t = thinLog(r)
	eq(t.tol, 6)
	eq(#t.lines, 4)
	eq(t.lines[1].before, 22); eq(t.lines[1].after, #r.lines[1].pts); eq(t.lines[1].tol, 6)
	eq(t.lines[2].before, 2); eq(t.lines[2].after, 2)
	-- a street that strays 4 m from its bends leaves 3 m for the points;
	-- one that strays 7 m or more, or by what is no distance, none
	for _, case in ipairs({ { 0.5, 6 }, { 4, 3 }, { 9, 0 }, { 0 / 0, 0 }, { -1, 0 }, { math.huge, 0 }, { "x", 0 } }) do
		f = nets.star({ 90, 180, 270 })
		-- the bend is 3.3 m off the straight way to the side
		nets.addRoad(f, 100, { { 200, 5 }, { 400, 0 } }, case[1])
		r = split.split(split.fromEdges(f.nodes, f.edges), 0, 300, 0)
		eq(thinLog(r).lines[1].tol, case[2], "err " .. tostring(case[1]))
		eq(inner(r.lines[1]), case[2] == 6 and 0 or 1, "err " .. tostring(case[1]))
	end
	-- a point of two streets takes the smaller of the two, whichever comes
	-- first: 3 m here, where 6 m would leave the junction out
	for _, case in ipairs({ { 0, 4 }, { 4, 0 }, { nil, 4 }, { 4, nil } }) do
		f = nets.star({ 90, 180, 270 })
		nets.addRoad(f, 100, { { 200, 5 } }, case[1])
		f.nodes[102] = { 400, 0 }
		f.edges[#f.edges + 1] = { id = 102, a = 101, b = 102, err = case[2] }
		r = split.split(split.fromEdges(f.nodes, f.edges), 0, 300, 0)
		eq(inner(r.lines[1]), 1, "err " .. tostring(case[1]) .. " then " .. tostring(case[2]))
	end
end)

test("thin: of several points in one place the smallest allowance counts", function()
	-- a street with an error of 4 m (3 m allowed) ends at the junction q,
	-- one without (6 m allowed) goes on; each has a bend less than 1e-6 m
	-- from q. Those two are not the same point, but q is the same as both.
	-- q lies a hair over 3 m off the straight way, the first bend a hair
	-- under: only q's own allowance can keep the line from going straight
	local u, w = { math.cos(math.rad(30)), math.sin(math.rad(30)) }, { 1, 0 }
	local q
	local function off(p) return nets.distSeg(p, { 0, 0 }, { 300, q[2] }) end
	local function bend(way, d) return { q[1] + way[1] * d, q[2] + way[2] * d } end
	local lo, hi = 1, 10
	for _ = 1, 100 do
		local d = (lo + hi) / 2
		q = { u[1] * d, u[2] * d }
		if off(q) > 3 + 2e-7 then hi = d else lo = d end
	end
	local a, b = bend(u, -9e-7), bend(w, 9e-7)
	truthy(geom.same(a, q) and geom.same(q, b) and not geom.same(a, b), "q is the same as both bends")
	truthy(off(q) > 3 + 1e-7 and off(a) < 3 - 1e-7, "3 m lies between the first bend and q")
	local f = nets.star({ 90, 180, 270 })
	f.nodes[101], f.nodes[102] = q, { 400, q[2] }
	f.edges[#f.edges + 1] = { id = 101, a = 0, b = 101, mid = { a }, err = 4 }
	f.edges[#f.edges + 1] = { id = 102, a = 101, b = 102, mid = { b }, err = 0 }
	local r = split.split(split.fromEdges(f.nodes, f.edges), 0, 300, 0)
	eq(r.lines[1].edges[2], 102, "the line goes on past q")
	truthy(inner(r.lines[1]) >= 1, "a point stays at q")
end)

test("thin: a street that is straight at first and bends later: the error is that of the later part", function()
	-- y = k (s - 1/8)^3: no bend in the first of the 4 pieces, the most in
	-- the last
	for _, k in ipairs({ 60, 120, -120 }) do
		local h = { { 0, 0 }, { 200, k * (0.875 ^ 3 + 0.125 ^ 3) }, { 200, 3 * k * 0.125 ^ 2 }, { 200, 3 * k * 0.875 ^ 2 } }
		local e = nets.curved(1, 0, 1, h)
		local first = 0
		for i = 1, 63 do first = math.max(first, nets.distSeg(nets.onCurve(h, i / 256), h[1], e.mid[1])) end
		truthy(first < 0.1 and e.err > 1, string.format("k %d: %.2f m in the first piece, %.2f m in all", k, first, e.err))
		near(geom.hermiteErr(h[1], h[2], h[3], h[4], 4), e.err, 0.05, "k " .. k)
		-- the same street the other way round
		near(geom.hermiteErr(h[2], h[1], { -h[4][1], -h[4][2] }, { -h[3][1], -h[3][2] }, 4), e.err, 0.05, "back, k " .. k)
	end
end)

test("thin T9: the time on the largest square stays within 1.2 times (or 5 ms) of before", function()
	local town = nets.town(7, { n = 22, step = 90, bend = 0.3, missing = 0 })
	for _, it in ipairs({ { "town", town }, { "waves", nets.waves(240, 11.5, 12) } }) do
		local net = split.fromEdges(it[2].nodes, it[2].edges)
		local function once(s)
			-- not to pay for what the other one left behind
			collectgarbage()
			local t = os.clock()
			s.split(net, it[2].center, 2000)
			return (os.clock() - t) * 1000
		end
		-- the machine's other work slows both down, but not evenly: the two
		-- take turns and the best of each counts. Without the JIT: what it
		-- compiles differs by chance, and the same code, old or new, then
		-- takes 1.3 times as long, often for the rest of the process. One
		-- bad try may still be chance; slower code is over it every time
		local old, new, said
		if jit then jit.flush() jit.off() end
		local ok, err = pcall(function()
			for _ = 1, 4 do
				old, new = math.huge, math.huge
				for _ = 1, 4 do old, new = math.min(old, once(before)), math.min(new, once(split)) end
				said = (said and said .. "; " or "") .. string.format("%.2f ms -> %.2f ms", old, new)
				if new <= old * 1.2 or new <= old + 5 then break end
			end
		end)
		if jit then jit.on() end
		if not ok then error(err, 0) end
		local n = 0
		for _, l in ipairs(thinLog(split.split(net, it[2].center, 2000)).lines) do n = n + l.before end
		print(string.format("     T9 %s: %s, %d points before", it[1], said, n))
		truthy(new <= old * 1.2 or new <= old + 5, it[1] .. ", over every time: " .. said)
	end
end)

------------------------------------------------------------------------
-- assign (8)
------------------------------------------------------------------------

local function uses(r)
	local out = {}
	for i = 1, #r.uses do out[i] = r.uses[i] or "-" end
	return table.concat(out)
end
local function c(res, com, ind) return { res = res, com = com, ind = ind } end

test("assign: C and I on two neighbouring parcels, residential on the other two", function()
	eq(#assign.OPTIONS, 8)
	for _, o in ipairs(assign.OPTIONS) do
		truthy(o.ind == o.com % 4 + 1 or o.com == o.ind % 4 + 1, "neighbours")
	end
	-- commercial mostly in 1, industrial mostly in 2: C=1, I=2
	local r = assign.assign({ c(10, 200, 0), c(10, 5, 300), c(100, 1, 1), c(300, 2, 0) })
	eq(uses(r), "CIRR")
	eq(r.pick.com, 1)
	eq(r.pick.ind, 2)
	eq(r.pick.res[1], 3)
	eq(r.pick.res[2], 4)
	eq(r.pick.score, 500)
	eq(r.why[1].rule, "pair_commercial")
	eq(r.why[2].rule, "pair_industrial")
	eq(r.why[3].rule, "pair_residential")
	eq(#r.scores, 8)
	-- the order of the use does not matter: industrial in 4, commercial in 1
	eq(uses(assign.assign({ c(10, 200, 0), c(10, 0, 0), c(100, 0, 0), c(10, 0, 300) })), "CRRI")
	-- diagonal: commercial in 1, industrial in 3; parcel 2 has more
	-- industrial than 4 has commercial, so C=1 and I=2 beats C=4 and I=3
	r = assign.assign({ c(0, 100, 0), c(0, 0, 30), c(0, 0, 100), c(0, 20, 0) })
	eq(uses(r), "CIRR")
	eq(r.pick.score, 130)
	-- and the other way: parcel 2 is a better commercial than 4 is industrial
	r = assign.assign({ c(0, 100, 0), c(0, 60, 0), c(0, 0, 100), c(0, 0, 10) })
	eq(uses(r), "RCIR")
	eq(r.pick.score, 160)
	-- the residential parcels are always two neighbours
	for _, k in ipairs({ { 1, 2 }, { 2, 3 }, { 3, 4 }, { 4, 1 } }) do
		local cs = { c(1, 0, 0), c(1, 0, 0), c(1, 0, 0), c(1, 0, 0) }
		cs[k[1]].com, cs[k[2]].ind = 50, 50
		local rr = assign.assign(cs)
		eq(rr.uses[k[1]], "C")
		eq(rr.uses[k[2]], "I")
		local a1, a2 = rr.pick.res[1], rr.pick.res[2]
		truthy(a2 == a1 % 4 + 1 or a1 == a2 % 4 + 1, "residential neighbours")
	end
end)

test("assign: ties: the larger total of the two parcels, then the order", function()
	-- (C1,I2) and (C3,I2) both score 100+50; parcel 3 has more in all, so C=3
	local r = assign.assign({ c(0, 100, 0), c(0, 0, 50), c(500, 100, 0), c(0, 0, 0) })
	eq(uses(r), "RICR")
	eq(r.why[3].tie, "total")
	-- the same totals too: the first in OPTIONS (from parcel 1, C first)
	r = assign.assign({ c(0, 100, 0), c(0, 0, 50), c(0, 100, 0), c(0, 0, 0) })
	eq(uses(r), "CIRR")
	eq(r.why[1].tie, "order")
	local again = assign.assign({ c(0, 100, 0), c(0, 0, 50), c(0, 100, 0), c(0, 0, 0) })
	eq(uses(again), uses(r))
	-- no tie: no tie note
	r = assign.assign({ c(0, 100, 0), c(0, 0, 50), c(0, 0, 0), c(0, 0, 0) })
	eq(r.why[1].tie, nil)
end)

test("assign: a use missing makes nothing: no_commercial, no_industrial, empty", function()
	local r = assign.assign({ c(100, 0, 5), c(50, 0, 50), c(20, 0, 0), c(300, 0, 0) })
	eq(r.reason, "no_commercial")
	eq(uses(r), "----")
	eq(r.pick, nil)
	eq(r.why[1].rule, "no_commercial")
	r = assign.assign({ c(100, 5, 0), c(50, 50, 0), c(20, 0, 0), c(300, 0, 0) })
	eq(r.reason, "no_industrial")
	eq(uses(r), "----")
	r = assign.assign({ c(0, 0, 0), c(0, 0, 0), c(0, 0, 0), c(0, 0, 0) })
	eq(r.reason, "empty")
	eq(uses(r), "----")
	-- both missing but houses there: commercial is checked first
	eq(assign.assign({ c(10, 0, 0), c(0, 0, 0), c(0, 0, 0), c(0, 0, 0) }).reason, "no_commercial")
end)

test("assign: nil, empty, negative, NaN and odd counts do not fail", function()
	eq(assign.assign(nil).reason, "empty")
	eq(assign.assign({}).reason, "empty")
	eq(assign.assign({ "junk", c(0, 0, 0) }).reason, "empty")
	local nan = 0 / 0
	local r = assign.assign({ c(nan, -5, nil), c(nil, nil, nil), c(-1, nan, -3), {} })
	eq(r.reason, "empty")
	eq(r.why[1].com, 0)
	eq(r.why[1].res, 0)
	-- negatives count as nothing, the rest still picks
	r = assign.assign({ c(0, 100, -50), c(0, -900, 40), c(nan, 0, 0), c(0, 0, 0) })
	eq(uses(r), "CIRR")
	-- a parcel count other than 4 cannot form the pairs
	r = assign.assign({ c(0, 10, 10), c(0, 10, 10), c(0, 10, 10) })
	eq(r.reason, "not_four")
	eq(uses(r), "---")
	r = assign.assign({ c(1, 1, 1), c(1, 1, 1), c(1, 1, 1), c(1, 1, 1) }, "junk")
	eq(r.mode, "amount")
	truthy(r.pick)
end)

test("assign: share mode compares shares, not amounts", function()
	-- amount: parcel 1 (300 commercial) wins; share: parcel 2 is 2/3 commercial
	local counts = { c(900, 300, 0), c(50, 100, 0), c(10, 0, 50), c(0, 0, 0) }
	local r = assign.assign(counts)
	eq(r.mode, "amount")
	eq(r.uses[1], "C")
	r = assign.assign(counts, { mode = "share" })
	eq(r.mode, "share")
	eq(r.uses[2], "C")
	eq(r.uses[3], "I")
end)

-- 19: the way the player chose (turned or swapped in the preview)
test("assign: four turns and two swaps come back; commercial and industrial stay neighbours; the swap leaves the houses", function()
	for o = 1, 8 do
		local way = assign.OPTIONS[o]
		local seen, k = {}, o
		for _ = 1, 4 do
			k = assign.rotate(k)
			truthy(k and not seen[k], "turn of " .. o)
			seen[k] = true
			local w = assign.OPTIONS[k]
			eq((w.com - w.ind) % 4 == 1 or (w.ind - w.com) % 4 == 1, true, "neighbours, turned from " .. o)
			eq((w.ind - w.com) % 4, (way.ind - way.com) % 4, "a turn does not mirror")
		end
		eq(k, o)
		-- one turn is one parcel on
		eq(assign.OPTIONS[assign.rotate(o)].com, way.com % 4 + 1)
		local s = assign.swap(o)
		eq(assign.OPTIONS[s].com, way.ind); eq(assign.OPTIONS[s].ind, way.com)
		eq(assign.swap(s), o)
	end
	for _, bad in ipairs({ 0, 9, 1.5, "1", 0 / 0, {}, false }) do
		eq(assign.rotate(bad), nil); eq(assign.swap(bad), nil); eq(assign.option(bad), nil)
	end
	eq(assign.rotate(nil), nil); eq(assign.swap(nil), nil)
end)

test("assign: a chosen way is taken against the buildings, without their reasons; a refusal and no such number are as before", function()
	local counts = { c(10, 0, 0), c(0, 30, 0), c(0, 0, 20), c(5, 0, 0) }
	local auto = assign.assign(counts, { mode = "amount" })
	eq(auto.pick.chosen, nil); truthy(auto.why[1].rule)
	for o = 1, 8 do
		local r = assign.assign(counts, { mode = "amount", option = o })
		local w = assign.OPTIONS[o]
		eq(r.reason, nil); eq(r.uses[w.com], "C"); eq(r.uses[w.ind], "I")
		eq(r.uses[r.pick.res[1]], "R"); eq(r.uses[r.pick.res[2]], "R")
		eq(r.pick.option, o); eq(r.pick.chosen, true); eq(r.pick.score, nil); eq(r.scores, nil)
		for i = 1, 4 do eq(r.why[i].rule, nil); eq(r.why[i].tie, nil); eq(r.why[i].res, counts[i].res); truthy(r.why[i].share) end
	end
	for _, bad in ipairs({ 0, 9, "3", 2.5, {} }) do
		local r = assign.assign(counts, { mode = "amount", option = bad })
		eq(r.pick.option, auto.pick.option); eq(r.pick.chosen, nil); eq(r.pick.score, auto.pick.score)
	end
	eq(assign.assign({ c(1, 0, 0), c(1, 1, 0), c(0, 0, 0), c(0, 0, 0) }, { option = 3 }).reason, "no_industrial")
	eq(assign.assign({ c(0, 0, 0), c(0, 0, 0), c(0, 0, 0), c(0, 0, 0) }, { option = 3 }).reason, "empty")
end)

test("assign: count buildings into parcels by capacity and by number", function()
	local polys = {
		{ { 0, 0 }, { 10, 0 }, { 10, 10 }, { 0, 10 } },
		{ { 0, 0 }, { 0, 10 }, { -10, 10 }, { -10, 0 } },
	}
	local b = {
		{ x = 5, y = 5, use = "C", cap = 40 },
		{ x = 6, y = 5, use = "R", cap = 10 },
		{ x = -5, y = 5, use = "I", cap = 7 },
		{ x = 50, y = 50, use = "C", cap = 99 }, -- outside
		{ x = 5, y = 5, use = "X", cap = 1 },   -- not a land use
		{ x = 0 / 0, y = 5, use = "R", cap = 1 },
		"junk",
		{ x = 2, y = 2, use = "R" },            -- no capacity: counts 0
	}
	local k = assign.count(polys, b)
	eq(k.cap[1].com, 40); eq(k.cap[1].res, 10); eq(k.cap[2].ind, 7)
	eq(k.num[1].com, 1); eq(k.num[1].res, 2); eq(k.num[2].ind, 1)
	eq(k.outside, 1)
	eq(k.skipped, 3)
	k = assign.count(nil, nil)
	eq(#k.cap, 0)
end)

------------------------------------------------------------------------
-- 8b input checks
------------------------------------------------------------------------

test("input: the radius is rounded to 50 m steps within 100-2000", function()
	eq(input.RADIUS_MIN, 100); eq(input.RADIUS_MAX, 2000); eq(input.RADIUS_STEP, 50); eq(input.RADIUS_DEFAULT, 300)
	eq(input.radius(300), 300)
	eq(input.radius(324), 300)
	eq(input.radius(325), 350)
	eq(input.radius(90), 100)
	eq(input.radius(-40), 100)
	eq(input.radius(1000), 1000)
	eq(input.radius(799), 800)
	eq(input.radius(1975), 2000)
	eq(input.radius(1974), 1950)
	eq(input.radius(2001), 2000)
	eq(input.radius(99999), 2000)
	eq(input.radius(nil), 300)
	eq(input.radius("abc"), 300)
	eq(input.radius("450"), 450)
	eq(input.radius(0 / 0), 300)
	eq(input.radius(1 / 0), 2000)
	eq(input.radius(userdata()), 300)
end)

test("input: two corners give an axis-aligned rectangle; under 10 m refused", function()
	local r = input.rect({ 100, 50 }, { 20, 200 })
	truthy(r, "a rectangle")
	eq(r.x0, 20); eq(r.y0, 50); eq(r.x1, 100); eq(r.y1, 200)
	local r2 = input.rect({ 20, 200 }, { 100, 50 })
	eq(r2.x0, 20); eq(r2.y1, 200)
	eq(#r.poly, 4)
	near(geom.area(r.poly), 80 * 150, 1e-9, "counter-clockwise")
	local ok, why = input.rect({ 0, 0 }, { 9.9, 100 })
	eq(ok, nil); eq(why, "too_small")
	ok, why = input.rect({ 0, 0 }, { 100, 9 })
	eq(why, "too_small")
	truthy(input.rect({ 0, 0 }, { 10, 10 }), "10 m exactly is fine")
	ok, why = input.rect(nil, { 1, 1 })
	eq(why, "bad_point")
	ok, why = input.rect({ 0, 0 }, { 0 / 0, 50 })
	eq(why, "bad_point")
	ok, why = input.rect({ 0, 0 }, userdata())
	eq(why, "bad_point")
	-- {x=, y=} points too (the GUI's world positions)
	truthy(input.rect({ x = 0, y = 0 }, { x = 30, y = 40 }))
	-- a game-vector-like userdata that throws on [1] but has .x/.y
	local function vec(x, y)
		local u = newproxy(true)
		getmetatable(u).__index = function(_, k)
			if k == "x" then return x elseif k == "y" then return y end
			error("no field " .. tostring(k))
		end
		return u
	end
	local q = input.rect(vec(0, 0), vec(30, 40))
	truthy(q, "vector userdata read by .x/.y")
	eq(q.w, 30); eq(q.h, 40)
end)

------------------------------------------------------------------------
-- judge (9)
------------------------------------------------------------------------

test("judge: every combination of zone use x building use x site x N x clear", function()
	local zoneUses = { "R", "C", "I", false }
	local bUses = { "R", "C", "I", false }
	local n = 0
	for _, z in ipairs(zoneUses) do
		for _, b in ipairs(bUses) do
			for _, site in ipairs({ true, false }) do
				for _, inN in ipairs({ true, false }) do
					for _, nClear in ipairs({ true, false, "nil" }) do
						local zu, bu = z or nil, b or nil
						local nc = nClear ~= "nil" and nClear or nil
						local want
						-- 13 (2026-12-18): an N zone without "clear now" cancels
						-- buildings being built all the same (judge.decide's one
						-- place; the user's decision A, 2026-12-18)
						if site and inN then
							want = "N"
						elseif site and zu and bu and zu ~= bu then
							want = "wrong_use"
						end
						local act, why = judge.decide(zu, bu, site, inN, nc)
						local tag = tostring(zu) .. "/" .. tostring(bu) .. "/" .. tostring(site) .. "/"
							.. tostring(inN) .. "/" .. tostring(nc)
						eq(act, want and "remove" or nil, tag)
						eq(why, want, tag)
						n = n + 1
					end
				end
			end
		end
	end
	eq(n, 192)
	-- junk does not remove
	eq(judge.decide("X", "R", true, false), nil)
	eq(judge.decide(nil, nil, nil, nil), nil)
end)

test("judge: locate a building: N first, the newest auto zone's use and id, outside", function()
	local sq = function(x0, y0, s) return { { x0, y0 }, { x0 + s, y0 }, { x0 + s, y0 + s }, { x0, y0 + s } } end
	local zones = {
		{ id = 1, kind = "auto", parcels = { { poly = sq(0, 0, 100), use = "R" }, { poly = sq(100, 0, 100), use = "C" } } },
		{ id = 2, kind = "auto", parcels = { { poly = sq(50, 0, 100), use = "I" } } },
		{ id = 3, kind = "N", poly = input.rect({ 0, 0 }, { 20, 20 }).poly },
		"junk",
		{ id = 4, kind = "auto", parcels = { { poly = sq(500, 0, 10) } } }, -- no use (empty)
	}
	local at = judge.locate(zones, 10, 10)
	eq(at.inN, true); eq(at.use, "R"); eq(at.nId, 3); eq(at.nClear, false, "an N without clear")
	zones[3].clear = true
	eq(judge.locate(zones, 10, 10).nClear, true)
	zones[3].clear = nil
	at = judge.locate(zones, 60, 10)
	eq(at.use, "I", "zone 2 is newer"); eq(at.zoneId, 2); eq(at.inN, false)
	at = judge.locate(zones, 30, 10)
	eq(at.use, "R")
	at = judge.locate(zones, 505, 5)
	eq(at.use, nil); eq(at.zoneId, 4)
	at = judge.locate(zones, 5000, 5)
	eq(at.use, nil); eq(at.inN, false); eq(at.zoneId, nil)
	at = judge.locate(nil, 0, 0)
	eq(at.inN, false)
	-- the whole path: a building site of the wrong use in zone 1
	at = judge.locate(zones, 30, 10)
	eq(judge.decide(at.use, "C", true, at.inN), "remove")
end)

------------------------------------------------------------------------
-- lanes (10)
------------------------------------------------------------------------

-- TransportMode keys as measured (0-based; CAR 2, BUS 3, TRUCK 4, TRAM 5,
-- ELECTRIC_TRAM 6; the track modes after them)
local TRAM_MODES = { 5, 6, 14, 15 }
local function lane(modes)
	local t = {}
	for i = 0, 15 do t[i] = false end
	for _, m in ipairs(modes) do t[m] = true end
	return { transportModes = t }
end
local street = { lane({ 0 }), lane({ 2, 3, 4 }), lane({ 2, 3, 4 }), lane({ 0 }) }
local tramStreet = { lane({ 0 }), lane({ 2, 3, 4, 5 }), lane({ 2, 3, 4, 5 }), lane({ 0 }) }

test("lanes: tram or not", function()
	eq(lanes.hasTram(street, TRAM_MODES), false)
	eq(lanes.hasTram(tramStreet, TRAM_MODES), true)
	eq(lanes.hasTram({ lane({ 15 }) }, TRAM_MODES), true, "electric tram track")
	eq(lanes.hasTram(nil, TRAM_MODES), false)
	eq(lanes.hasTram(tramStreet, nil), false)
	eq(lanes.hasTram({ "junk", { transportModes = userdata() } }, TRAM_MODES), false)
	eq(lanes.hasTram({ { transportModes = { [5] = 1 } } }, TRAM_MODES), true, "1 counts as on")
	eq(lanes.hasTram({ { transportModes = { [5] = 0 } } }, TRAM_MODES), false, "0 counts as off")
end)

test("lanes: check the rebuilt street before sending", function()
	local ok, why = lanes.check(street, street, 1, TRAM_MODES)
	eq(ok, true); eq(why, "no_tram")
	ok, why = lanes.check(tramStreet, tramStreet, 1, TRAM_MODES)
	eq(ok, true); eq(why, "kept")
	ok, why = lanes.check(tramStreet, street, 1, TRAM_MODES)
	eq(ok, false); eq(why, "tram_lost")
	ok, why = lanes.check(tramStreet, tramStreet, 2, TRAM_MODES)
	eq(ok, false); eq(why, "split")
	ok, why = lanes.check(street, street, 2, TRAM_MODES)
	eq(ok, false); eq(why, "split")
	ok, why = lanes.check(street, street, 0, TRAM_MODES)
	eq(ok, false); eq(why, "split")
	ok, why = lanes.check(nil, nil, nil, nil)
	eq(ok, false)
end)

------------------------------------------------------------------------
-- migrate (11)
------------------------------------------------------------------------

test("migrate: Town Zoning zones", function()
	local tz = { version = 2, nextId = 9, zones = {
		{ id = 1, code = "R", points = { { 0, 0 }, { 10, 0 }, { 10, 10 } }, replace = true, exclusive = false },
		{ id = 2, code = "N", points = { { 0, 0 }, { 10, 0 }, { 10, 10 }, { 0, 10 } } },
		{ id = 3, code = "C", points = { { 0, 0 }, { 10, 0 } } },
		{ id = 4, code = "I", points = { { 0, 0 }, { "x", 0 }, { 10, 10 } } },
		{ id = 5, code = "Q", points = { { 0, 0 }, { 10, 0 }, { 10, 10 } } },
		{ id = 6, code = "I", points = "junk" },
		"junk",
		{ id = 7, code = "C", points = { { 0, 0 }, { 10, 0 }, { 10, 10 } }, exclusive = true },
	} }
	local m = migrate.fromTZ(tz)
	eq(#m.zones, 3)
	eq(m.zones[1].kind, "auto"); eq(m.zones[1].parcels[1].use, "R")
	eq(m.zones[1].src.mod, "tz"); eq(m.zones[1].src.id, 1)
	eq(m.zones[2].kind, "N"); eq(#m.zones[2].poly, 4)
	eq(m.zones[3].src.id, 7)
	truthy(m.zones[1].lost.replace, "replace is not kept")
	truthy(m.zones[3].lost.exclusive)
	local why = {}
	for _, s in ipairs(m.skipped) do why[tostring(s.id)] = s.why end
	eq(why["3"], "too_few_points"); eq(why["4"], "bad_points"); eq(why["5"], "bad_code")
	eq(why["6"], "bad_points"); eq(why["nil"], "bad_zone")
	eq(#m.skipped, 5)
	-- the counts
	eq(m.moved, 3)
end)

test("migrate: Smart Zoning zones (packed points, strip and P not moved)", function()
	local sz = { v = 2, zones = {
		{ id = 1, kind = "poly", p = "0.0,0.0;10.0,0.0;10.0,10.0;", code = "C", lvl = 0, rep = false },
		{ id = 2, kind = "poly", p = "-5.5,1.0;5.0,-1.0;3.0,4.0;0.0,9.0;", code = "N" },
		{ id = 3, kind = "strip", p = "0,0;100,0;", w = 32, code = "R" },
		{ id = 4, kind = "poly", p = "0,0;10,0;10,10;", code = "P" },
		{ id = 5, kind = "poly", p = "0,0;10,0;", code = "R" },
		{ id = 6, kind = "poly", p = "0,0;ab,0;10,10;", code = "R" },
		{ id = 7, kind = "poly", p = "0,0;10,0;10,10;", code = "I", lvl = 2, rep = true },
		{ id = 8, kind = "poly", p = nil, code = "I" },
	} }
	local m = migrate.fromSZ(sz)
	eq(m.moved, 3)
	eq(m.zones[1].parcels[1].use, "C")
	near(m.zones[2].poly[1][1], -5.5)
	eq(m.zones[2].kind, "N")
	eq(m.zones[3].src.id, 7)
	truthy(m.zones[3].lost.lvl); truthy(m.zones[3].lost.rep)
	eq(m.zones[1].lost, nil, "lvl 0 and rep false lose nothing")
	local why = {}
	for _, s in ipairs(m.skipped) do why[s.id] = s.why end
	eq(why[3], "strip"); eq(why[4], "protect"); eq(why[5], "too_few_points"); eq(why[6], "bad_points")
	eq(why[8], "bad_points")
end)

test("migrate: nil, empty, other versions", function()
	eq(migrate.fromTZ(nil).moved, 0)
	eq(migrate.fromTZ(nil).why, "no_state")
	eq(migrate.fromSZ({}).moved, 0)
	eq(migrate.fromSZ(userdata()).why, "no_state")
	local m = migrate.fromTZ({ version = 3, zones = {} })
	eq(m.version, 3)
	eq(m.moved, 0)
end)

------------------------------------------------------------------------
-- 13 point edits (grab, move, add, delete, snap) and the state
------------------------------------------------------------------------

local zones = require(P .. "zones.lua")

-- four quadrant parcels around (0, 0), like an auto zone: the centre is in
-- all four, the axis points in two each
local function quads()
	return {
		{ { 0, 0 }, { 100, 0 }, { 100, 100 }, { 0, 100 } },
		{ { 0, 0 }, { 0, 100 }, { -100, 100 }, { -100, 0 } },
		{ { 0, 0 }, { -100, 0 }, { -100, -100 }, { 0, -100 } },
		{ { 0, 0 }, { 0, -100 }, { 100, -100 }, { 100, 0 } },
	}
end
local function square(x, y, w)
	return { { x, y }, { x + w, y }, { x + w, y + w }, { x, y + w } }
end
local function has(poly, x, y)
	for _, p in ipairs(poly) do
		if math.abs(p[1] - x) < 1e-9 and math.abs(p[2] - y) < 1e-9 then return true end
	end
	return false
end
-- a junction at (0, 0) with 3 streets, and a lone street from (200, 200)
-- to (300, 200) whose ends have one street each
local function snapNet()
	return split.fromEdges(
		{ [1] = { 0, 0 }, [2] = { 100, 0 }, [3] = { 0, 100 }, [4] = { -100, 0 }, [5] = { 200, 200 }, [6] = { 300, 200 } },
		{ { id = 11, a = 1, b = 2 }, { id = 12, a = 1, b = 3 }, { id = 13, a = 1, b = 4 }, { id = 14, a = 5, b = 6 } })
end

test("input: grabMetres turns 24 px into metres; unreadable points give 20 m", function()
	eq(input.GRAB_PX, 24)
	near(input.grabMetres({ 0, 0 }, { 30, 40 }), 50)
	near(input.grabMetres({ x = 1, y = 1 }, { x = 4, y = 5 }), 5)
	eq(input.grabMetres(nil, { 1, 1 }), input.GRAB_FALLBACK_M)
	eq(input.grabMetres({ 1, 1 }, userdata()), input.GRAB_FALLBACK_M)
	eq(input.grabMetres({ 1, 1 }, { 1, 1 }), input.GRAB_FALLBACK_M, "zero distance")
	eq(input.grabMetres({}, {}), input.GRAB_FALLBACK_M)
end)

-- a camera over a ground of any shape, as input.edgePlan's view: eye and
-- the place it looks at, a window of W x H, the focal length in pixels
local function edgeView(eye, center, height, W, H, F)
	local function norm(v)
		local l = math.sqrt(v[1] ^ 2 + v[2] ^ 2 + v[3] ^ 2)
		return { v[1] / l, v[2] / l, v[3] / l }
	end
	local function dot(u, v) return u[1] * v[1] + u[2] * v[2] + u[3] * v[3] end
	local look = norm({ center[1] - eye[1], center[2] - eye[2], center[3] - eye[3] })
	local right = norm({ look[2], -look[1], 0 })
	local up = { right[2] * look[3] - right[3] * look[2], right[3] * look[1] - right[1] * look[3],
		right[1] * look[2] - right[2] * look[1] }
	local reads = 0
	local view = { w = W, h = H }
	function view.ground(x, y) reads = reads + 1; return { x, y, height(x, y) } end
	function view.depth(p) return dot({ p[1] - eye[1], p[2] - eye[2], p[3] - eye[3] }, look) end
	-- mirrored behind the camera, as the game may give it
	function view.pixel(p)
		local v = { p[1] - eye[1], p[2] - eye[2], p[3] - eye[3] }
		local w = dot(v, look)
		return { math.floor(W / 2 + F * dot(v, right) / w + 0.5), math.floor(H / 2 - F * dot(v, up) / w + 0.5) }
	end
	return view, function() return reads end
end

-- the least distance from (x, y) to the edge p1-p2 as drawn, by brute force
local function drawnDist(view, p1, p2, x, y)
	local best = math.huge
	for i = 0, 40000 do
		local t = i / 40000
		local g = view.ground(p1[1] + t * (p2[1] - p1[1]), p1[2] + t * (p2[2] - p1[2]))
		if view.depth(g) >= 1 then
			local q = view.pixel(g)
			if q[1] >= 0 and q[2] >= 0 and q[1] <= view.w and q[2] <= view.h then
				best = math.min(best, math.sqrt((q[1] - x) ^ 2 + (q[2] - y) ^ 2))
			end
		end
	end
	return best
end

test("input: pickEdge gives the nearest place on the edge", function()
	local a, b, d, x, y = input.pickEdge({ { { 0, 0 }, { 100, 0 }, { 100, 60 }, { 0, 60 } } }, { 40, -5 }, 10)
	eq(a, 1); eq(b, 2); eq(d, 5); eq(x, 40); eq(y, 0)
end)

test("input: edges gives a shared edge once", function()
	local two = { { { 0, 0 }, { 50, 0 }, { 50, 60 }, { 0, 60 } }, { { 50, 0 }, { 100, 0 }, { 100, 60 }, { 50, 60 } } }
	eq(#input.edges(two), 7)
	eq(#input.edges({}), 0)
end)

test("input: pickEdgePx measures the edge as drawn, over hills and zoomed in", function()
	local function hills(x, y) return 20 * math.sin(x / 45) + 12 * math.cos(y / 30) end
	local zone = { { { -900, 0 }, { 900, 0 }, { 900, 500 }, { -900, 500 } } }
	local cams = {
		{ "far", { 0, -1500, 1500 }, { 0, 200, 0 } },
		{ "near", { 200, -60, 90 }, { 210, 5, 0 } },
		{ "along", { -1000, -15, 60 }, { -600, 10, 0 } },
	}
	for _, c in ipairs(cams) do
		local view = edgeView(c[2], c[3], hills, 2560, 1440, 2200)
		local plan = input.edgePlan(zone, view)
		local shown = 0
		for i = 0, 300 do
			local x = -900 + 6 * i
			local g = view.ground(x, 0)
			local q = view.depth(g) >= 1 and view.pixel(g)
			if q and q[1] > 40 and q[2] > 40 and q[1] < 2520 and q[2] < 1400 then
				shown = shown + 1
				local hit = input.pickEdgePx(plan, q[1], q[2], 24, view)
				if not hit then error(c[1] .. ": no hit on the line at x = " .. x) end
				if hit.d > 4 then error(c[1] .. ": the place is " .. hit.d .. " px off at x = " .. x) end
			end
		end
		truthy(shown > 5, c[1] .. ": places in the window: " .. shown)
	end
end)

test("input: pickEdgePx's limit is the drawn distance, both limits", function()
	local function hills(x) return 15 * math.sin(x / 40) end
	local view = edgeView({ 0, -300, 300 }, { 0, 20, 0 }, hills, 2560, 1440, 2200)
	local p1, p2 = { -400, 0 }, { 400, 0 }
	local plan = input.edgePlan({ { p1, p2, { 400, 3000 }, { -400, 3000 } } }, view)
	for i = 1, 24 do
		local at = view.pixel(view.ground(-80 + 7 * i, 0))
		local x, y = at[1] + 3 * (i % 5), at[2] + 14 + i * 2
		local true_ = drawnDist(view, p1, p2, x, y)
		for _, limit in ipairs({ 24, 48 }) do
			local hit = input.pickEdgePx(plan, x, y, limit, view)
			if true_ < limit - 1 then
				truthy(hit, "hit at " .. true_ .. " of " .. limit)
				truthy(math.abs(hit.d - true_) < 1.5, "distance " .. tostring(hit.d) .. " for " .. true_)
			elseif true_ > limit + 1 then eq(hit, false, "no hit at " .. true_ .. " of " .. limit) end
		end
	end
end)

test("input: an edge behind the camera is never hit, a cut one where it shows", function()
	local flat = function() return 0 end
	-- the camera stands over the edge: a part lies behind it
	local view = edgeView({ 0, 0, 40 }, { 60, 5, 0 }, flat, 2560, 1440, 2200)
	local plan = input.edgePlan({ { { -500, 0 }, { 500, 0 }, { 500, 400 }, { -500, 400 } } }, view)
	for _, line in ipairs(plan) do
		for _, s in ipairs(line.list) do truthy(view.depth(view.ground(s.x, s.y)) >= 1, "before the camera") end
	end
	local on = view.pixel({ 60, 0, 0 })
	truthy(input.pickEdgePx(plan, on[1], on[2], 24, view), "the part that shows")
	-- all behind
	eq(#input.edgePlan({ { { -500, -50 }, { -400, -50 }, { -400, 50 }, { -500, 50 } } }, view), 0)
end)

test("input: the kept plan leaves few heights to read for a Moved", function()
	local zone = {}
	for i = 0, 23 do zone[#zone + 1] = { 400 * math.cos(i * math.pi / 12), 400 * math.sin(i * math.pi / 12) } end
	local view, reads = edgeView({ 0, -900, 900 }, { 0, 0, 0 }, function(x) return 8 * math.sin(x / 50) end, 2560, 1440, 2200)
	local plan = input.edgePlan({ zone }, view)
	truthy(reads() <= 24 * 16 * 2, "the plan's reads: " .. reads())
	local was = reads()
	eq(input.pickEdgePx(plan, 1280, 720, 24, view), false)
	eq(reads() - was, 0, "nothing near: nothing read")
	local mid = { (zone[1][1] + zone[2][1]) / 2, (zone[1][2] + zone[2][2]) / 2 }
	local q = view.pixel(view.ground(mid[1], mid[2]))
	was = reads()
	truthy(input.pickEdgePx(plan, q[1], q[2], 24, view))
	truthy(reads() - was <= 200, "on the line: " .. (reads() - was))
end)

test("input: pickPx takes the nearest point within 36 px, less where the points stand close", function()
	eq(input.pickPx({ { 0, 0 } }, 36, 0), 1, "a lone point")
	eq(input.pickPx({ { 0, 0 } }, 0, 37), nil)
	local far = { { 0, 0 }, { 200, 0 }, { 200, 200 } }
	local i, d = input.pickPx(far, 200, 30)
	eq(i, 2); near(d, 30)
	-- 40 px apart: 13.3 px each, the middle of the edge is free
	local close = { { 0, 0 }, { 40, 0 }, { 400, 0 } }
	eq(input.pickPx(close, 13, 0), 1); eq(input.pickPx(close, 14, 0), nil)
	eq(input.pickPx(close, 27, 0), 2); eq(input.pickPx(close, 20, 0), nil)
	-- never under 12 px, the nearer one there, the lower index on a tie
	local tight = { { 0, 0 }, { 10, 0 } }
	eq(input.pickPx(tight, -12, 0), 1); eq(input.pickPx(tight, -13, 0), nil)
	eq(input.pickPx(tight, 6, 0), 2); eq(input.pickPx(tight, 5, 0), 1, "tie")
	-- the points without a place on the screen take nothing, nor do they
	-- narrow the others
	eq(input.pickPx({ false, { 0 / 0, 0 }, { 5, 0 }, false }, 30, 0), 3)
	eq(input.pickPx({}, 0, 0), nil); eq(input.pickPx(nil, 0, 0), nil)
	eq(input.pickPx({ false }, 0, 0), nil)
	eq(input.pickPx(far, 0 / 0, 0), nil); eq(input.pickPx(far, nil, 0), nil)
end)

test("input: pick takes the nearest point in reach, the lower index on a tie", function()
	local poly = square(0, 0, 100)
	eq(input.pick(poly, { 3, 4 }, 10), 1)
	local i, d = input.pick(poly, { 97, 1 }, 10)
	eq(i, 2); near(d, math.sqrt(10))
	eq(input.pick(poly, { 50, 50 }, 10), nil, "out of reach")
	eq(input.pick({ { 0, 0 }, { 10, 0 }, { 0, 0 } }, { 0, 0 }, 5), 1, "tie")
	eq(input.pick(poly, nil, 10), nil)
	eq(input.pick(poly, userdata(), 10), nil)
	eq(input.pick(nil, { 0, 0 }, 10), nil)
	eq(input.pick({}, { 0, 0 }, 10), nil)
	eq(input.pick(poly, { 0, 0 }, 0), nil, "no reach")
	eq(input.pick(poly, { 0, 0 }, 0 / 0), nil)
	eq(input.pick(poly, { x = 99, y = 99 }, 5), 3)
end)

test("input: movePoint moves one corner; self-crossing, touching and tiny shapes refused", function()
	local poly = square(0, 0, 100)
	local out = input.movePoint(poly, 3, { 150, 120 })
	truthy(out)
	eq(out[3][1], 150); eq(poly[3][1], 100, "the old polygon is untouched")
	eq(select(2, input.movePoint(poly, 3, { -50, 50 })), "self_intersect")
	eq(select(2, input.movePoint(poly, 2, { 0, 50 })), "self_intersect", "on another edge")
	eq(select(2, input.movePoint(poly, 2, { 0, 100 })), "self_intersect", "on another point")
	eq(select(2, input.movePoint(square(0, 0, 10), 3, { 5, 5 })), "too_small")
	truthy(input.movePoint(square(0, 0, 10), 3, { 10, 10 }), "exactly 10 x 10")
	eq(select(2, input.movePoint(poly, 0, { 1, 1 })), "bad_index")
	eq(select(2, input.movePoint(poly, 5, { 1, 1 })), "bad_index")
	eq(select(2, input.movePoint(poly, 1.5, { 1, 1 })), "bad_index")
	eq(select(2, input.movePoint(poly, 1, nil)), "bad_point")
	eq(select(2, input.movePoint(poly, 1, userdata())), "bad_point")
	eq(select(2, input.movePoint(nil, 1, { 1, 1 })), "bad_poly")
	eq(select(2, input.movePoint({}, 1, { 1, 1 })), "bad_poly")
	truthy(input.movePoint(poly, "2", { x = 120, y = -10 }), "string index and {x, y}")
end)

test("input: points lists each place once with every parcel that has it", function()
	local pts = input.points(quads())
	eq(#pts, 9)
	eq(#pts[1].refs, 4, "the centre is in all four parcels")
	eq(pts[2][1], 100); eq(#pts[2].refs, 2, "a split line point is in two")
	eq(#pts[3].refs, 1)
	eq(#input.points(nil), 0)
	eq(#input.points({}), 0)
	eq(#input.points({ { userdata(), { 1, 2 } } }), 1, "unreadable points left out")
	eq(#input.points({ square(0, 0, 10) }), 4, "an N zone: its corners")
end)

test("input: movePoints moves a shared point in every parcel that has it", function()
	local polys = quads()
	local out, changed = input.movePoints(polys, 2, { 110, 5 })
	truthy(out)
	eq(#changed, 2); eq(changed[1], 1); eq(changed[2], 4)
	truthy(has(out[1], 110, 5) and has(out[4], 110, 5), "both sides")
	truthy(not has(out[2], 110, 5))
	truthy(has(polys[1], 100, 0), "the old polygons are untouched")
	local c = input.movePoints(polys, 1, { 10, -10 })
	truthy(c and has(c[1], 10, -10) and has(c[2], 10, -10) and has(c[3], 10, -10) and has(c[4], 10, -10), "the centre in all four")
	local no, why, k = input.movePoints(polys, 1, { 150, 50 })
	eq(no, nil); eq(why, "self_intersect"); truthy(k, "the parcel that failed")
	eq(select(2, input.movePoints(polys, 2, { 100, 100 })), "on_point", "two places would merge")
	eq(select(2, input.movePoints(polys, 10, { 1, 1 })), "bad_index")
	eq(select(2, input.movePoints(polys, nil, { 1, 1 })), "bad_index")
	eq(select(2, input.movePoints(polys, 2, nil)), "bad_point")
	eq(select(2, input.movePoints(nil, 1, { 1, 1 })), "bad_poly")
	eq(select(2, input.movePoints({}, 1, { 1, 1 })), "bad_poly")
	eq(select(2, input.movePoints({ square(0, 0, 10) }, 3, { 5, 5 })), "too_small")
	-- a polygon that already touched itself (split may make one) can still be moved
	local touching = { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 50, 0 }, { 0, 100 } }
	truthy(input.movePoints({ touching }, 3, { 100, 120 }), "the looser test for a touching polygon")
end)

test("input: insertPoint adds on a shared edge in both parcels; nextPlace and pickEdge", function()
	local polys = quads()
	eq(input.nextPlace(polys, 1), 2)
	eq(input.nextPlace(polys, 99), nil)
	eq(input.nextPlace(nil, 1), nil)
	local out, changed = input.insertPoint(polys, 1, 2, { 50, -1 })
	truthy(out)
	eq(#changed, 2)
	eq(#out[1], 5); eq(#out[4], 5); eq(#out[2], 4)
	eq(out[1][2][1], 50, "between the ends in parcel 1")
	eq(out[4][5][1], 50, "and in parcel 4, whose edge runs the other way")
	local o2 = input.insertPoint(polys, 1, nil, { 50, 1 })
	truthy(o2 and #o2[1] == 5 and #o2[4] == 5, "the next point when j is nil")
	local o3 = input.insertPoint(polys, 2, 3, { 120, 50 })
	truthy(o3 and #o3[1] == 5 and #o3[4] == 4, "an outer edge: one parcel")
	eq(select(2, input.insertPoint(polys, 1, 3, { 50, 50 })), "bad_edge")
	eq(select(2, input.insertPoint(polys, 1, 1, { 50, 50 })), "bad_index")
	eq(select(2, input.insertPoint(polys, 1, 2, { 100, 100 })), "on_point")
	eq(select(2, input.insertPoint(polys, 1, 2, { 50, 150 })), "self_intersect")
	eq(select(2, input.insertPoint(polys, 1, 2, userdata())), "bad_point")
	eq(select(2, input.insertPoint(nil, 1, 2, { 1, 1 })), "bad_poly")
	local a, b, d = input.pickEdge(polys, { 50, 3 }, 5)
	eq(math.min(a, b), 1); eq(math.max(a, b), 2); near(d, 3)
	eq(input.pickEdge(polys, { 50, 50 }, 5), nil)
	eq(input.pickEdge(polys, nil, 5), nil)
	eq(input.pickEdge({}, { 0, 0 }, 5), nil)
end)

test("input: insertedPlace is the number insertPoint's new point gets, whatever the point", function()
	-- the number depends on the edge only, so the GUI can take it before
	-- the game snaps the point (review: a snapped double-click)
	local polys = quads()
	for _, e in ipairs({ { 1, 2, { 50, -1 } }, { 2, 1, { 50, 1 } }, { 2, 3, { 120, 50 } }, { 1, nil, { 50, 1 } } }) do
		local i = input.insertedPlace(polys, e[1], e[2])
		local out = assert(input.insertPoint(polys, e[1], e[2], e[3]))
		local pt = input.points(out)[i]
		eq(pt[1], e[3][1], "edge " .. e[1] .. "-" .. tostring(e[2])); eq(pt[2], e[3][2])
	end
	-- two parcels side by side: the second parcel's edges too
	local two = { square(0, 0, 100), square(100, 0, 100) }
	local pts = input.points(two)
	for a = 1, #pts do
		local b = input.nextPlace(two, a)
		local i = input.insertedPlace(two, a, b)
		local q = { (pts[a][1] + pts[b][1]) / 2, (pts[a][2] + pts[b][2]) / 2 }
		local out = input.insertPoint(two, a, b, q)
		if out then eq(input.points(out)[i][1], q[1], "place " .. a); eq(input.points(out)[i][2], q[2]) end
	end
	eq(input.insertedPlace(polys, 1, 3), nil, "not an edge")
	eq(input.insertedPlace(polys, 1, 1), nil)
	eq(input.insertedPlace(polys, 99, 1), nil)
	eq(input.insertedPlace(polys, "x", 1), nil)
	eq(input.insertedPlace(nil, 1, 2), nil)
	eq(input.insertedPlace({}, 1, 2), nil)
	eq(input.insertedPlace({ userdata() }, 1, 2), nil)
end)

test("input: deletePoint takes a place out of every parcel; under 3 points refused", function()
	local polys = quads()
	-- the centre is in all 4 parcels: taking it out would leave a hole
	local no, why = input.deletePoint(polys, 1)
	eq(no, nil); eq(why, "shared_center")
	local o2, c2 = input.deletePoint(polys, 2)
	truthy(o2); eq(#c2, 2); eq(#o2[1], 3); eq(#o2[4], 3); eq(#o2[2], 4)
	eq(select(2, input.deletePoint(o2, 2)), "too_few", "parcel 1 has 3 points left")
	eq(select(2, input.deletePoint({ { { 0, 0 }, { 10, 0 }, { 0, 10 } } }, 1)), "too_few")
	-- the remaining 3 points of a thin shape fall under 10 m x 10 m
	eq(select(2, input.deletePoint({ { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 1, 1 } } }, 3)), "too_small")
	eq(select(2, input.deletePoint(polys, 0)), "bad_index")
	eq(select(2, input.deletePoint(polys, "x")), "bad_index")
	eq(select(2, input.deletePoint(nil, 1)), "bad_poly")
end)

test("input: a parcel pushed into another parcel of the zone is refused (overlap)", function()
	-- two parcels apart: A = places 1-4, B = places 5-8
	local apart = { square(0, 0, 100), square(200, 0, 100) }
	local no, why, k = input.movePoints(apart, 3, { 250, 50 })
	eq(no, nil); eq(why, "overlap"); eq(k, 1)
	eq(select(2, input.insertPoint(apart, 2, 3, { 250, 50 })), "overlap", "an added point inside B")
	truthy(input.movePoints(apart, 3, { 150, 50 }), "short of B")
	-- A grows round B without any edge crossing: B's points are inside A
	local strip = { { { 0, 0 }, { 400, 0 }, { 400, 10 }, { 0, 10 } }, square(200, 50, 20) }
	eq(select(2, input.movePoints(strip, 3, { 400, 200 })), "overlap", "B swallowed")
	-- a chord across B from two points on B's edges: only the edge middle is inside
	local side = { { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 0, 100 } }, { { 100, 0 }, { 200, 0 }, { 200, 100 }, { 100, 100 } } }
	truthy(input.movePoints(side, 1, { -10, -10 }), "a neighbour that only shares an edge")
	-- deleting a point of A (shared with nobody) whose neighbours are on B
	local notch = { { { 0, 0 }, { 100, 0 }, { 150, 50 }, { 100, 100 }, { 0, 100 } },
		{ { 100, 0 }, { 200, 0 }, { 200, 100 }, { 100, 100 }, { 150, 50 } } }
	truthy(input.deletePoint(notch, 3), "the shared bend goes out of both: no overlap")
	-- the quads: moving shared points keeps the parcels apart
	truthy(input.movePoints(quads(), 2, { 110, 5 }))
	truthy(input.movePoints(quads(), 1, { -30, 20 }), "the centre")
	-- a pair that overlapped before the edit (split may give a sliver) can still be edited
	local before = { square(0, 0, 100), square(90, 0, 100) }
	truthy(input.movePoints(before, 4, { -10, 110 }), "an old overlap is let be")
end)

test("input: snap ties go to the lower id as numbers, for junctions and streets", function()
	local three = { {}, {}, {} }
	-- junctions 9 and 10, 10 m either side: 9 (as text "10" < "9")
	local net = { [10] = { pos = { 10, 0 }, edges = three }, [9] = { pos = { -10, 0 }, edges = three } }
	local _, why, id = input.snap({ 0, 0 }, net)
	eq(why, "snap_node"); eq(id, 9)
	-- streets 10 and 9, 10 m either side, each listed under its own node
	-- and in either order: 9
	for _, first in ipairs({ 9, 10 }) do
		local a = { id = first, pts = { { -50, first == 9 and 10 or -10 }, { 50, first == 9 and 10 or -10 } } }
		local other = first == 9 and 10 or 9
		local b = { id = other, pts = { { -50, other == 9 and 10 or -10 }, { 50, other == 9 and 10 or -10 } } }
		local n = { [1] = { pos = { 500, 500 }, edges = { a } }, [2] = { pos = { 600, 500 }, edges = { b } } }
		_, why, id = input.snap({ 0, 0 }, n)
		eq(why, "snap_edge"); eq(id, 9, "first " .. first)
		n = { [1] = { pos = { 500, 500 }, edges = { b } }, [2] = { pos = { 600, 500 }, edges = { a } } }
		_, why, id = input.snap({ 0, 0 }, n)
		eq(id, 9, "swapped, first " .. first)
	end
end)

test("input: snap goes to a junction in 35 m, else onto a street, else stays", function()
	local net = snapNet()
	eq(input.SNAP_M, 35)
	local p, why, id = input.snap({ 20, 10 }, net)
	eq(why, "snap_node"); eq(id, 1); eq(p[1], 0); eq(p[2], 0)
	p, why, id = input.snap({ 250, 210 }, net)
	eq(why, "snap_edge"); eq(id, 14); near(p[1], 250); near(p[2], 200)
	p, why = input.snap({ 310, 190 }, net)
	eq(why, "snap_edge", "a street end with one street is no junction"); near(p[1], 300); near(p[2], 200)
	p, why = input.snap({ 60, 20 }, net)
	eq(why, "snap_edge", "the junction is 63 m away"); near(p[1], 60); near(p[2], 0)
	p, why = input.snap({ 500, 500 }, net)
	eq(why, "none"); eq(p[1], 500)
	p, why = input.snap({ 20, 10 }, nil)
	eq(why, "none"); eq(p[1], 20)
	p, why = input.snap({ 20, 10 }, {})
	eq(why, "none")
	eq(select(2, input.snap(nil, net)), "bad_point")
	eq(select(2, input.snap(userdata(), net)), "bad_point")
	p, why = input.snap({ x = 5, y = 5 }, net, 1)
	eq(why, "none", "a reach of 1 m")
	p, why = input.snap({ 20, 10 }, { [1] = { pos = { 0, 0 }, edges = { userdata(), 2, {} } } })
	eq(why, "snap_node", "odd edge entries do not break it")
end)

-- make.build's answer for the junction at the origin of quads(): the
-- residential part is quads 1 and 2 joined (the north half), commercial
-- quad 3, industrial quad 4
local function made3()
	local q = quads()
	return { ok = true, node = 7, center = { 0, 0 }, radius = 100, angle = 0, trace = { "t" },
		plan = { mode = "amount" }, counts = { outside = 0 },
		parts = {
			{ use = "R", poly = { { 0, 0 }, { 100, 0 }, { 100, 100 }, { -100, 100 }, { -100, 0 } },
				count = 3, num = 2, parcels = { 1, 2 } },
			{ use = "C", poly = q[3], count = 4, num = 1, parcel = 3 },
			{ use = "I", poly = q[4], count = 5, num = 1, parcel = 4 },
		} }
end

test("zones: newState and load; another version starts over", function()
	local s = zones.newState()
	eq(s.version, zones.VERSION); eq(#s.zones, 0); eq(s.stats.removed, 0)
	truthy(zones.load(nil).zones)
	eq(zones.load({ version = 999, zones = { 1 } }).zones[1], nil)
	local old = { version = zones.VERSION, zones = { { id = 3 } }, stats = { removed = 2 } }
	local l = zones.load(old)
	eq(l.zones[1].id, 3); eq(l.stats.removed, 2); eq(l.stats.rebuilt, 0); truthy(l.edges)
	eq(l.nextId, 1)
	eq(zones.load(userdata()).version, zones.VERSION)
end)

test("zones.addAutoGroup: 3 zones of one parcel, one group, ids R C I, one trace; all or none", function()
	local s = zones.newState()
	local out = zones.addAutoGroup(s, made3(), { town = 55 })
	eq(#out, 3); eq(#s.zones, 3)
	for k, use in ipairs({ "R", "C", "I" }) do
		local z = s.zones[k]
		eq(z.id, k); eq(z.kind, "auto"); eq(z.node, 7); eq(z.town, 55); eq(z.group, 1); eq(z.angle, 0)
		eq(#z.parcels, 1); eq(z.parcels[1].use, use)
		eq(zones.traceOf(s, z.id)[1], "t")
	end
	eq(#s.zones[1].parcels[1].poly, 5); eq(s.zones[3].parcels[1].count, 5)
	eq(s.last.ok, true); eq(s.last.id, 1); eq(#s.last.ids, 3); eq(s.last.ids[3], 3); eq(s.last.group, 1)
	eq(s.revision, 1, "one bump for the three")
	-- the polygons are copies: the made table can change after
	local m = made3()
	zones.addAutoGroup(s, m, {})
	m.parts[2].poly[2][1] = 999
	eq(s.zones[5].parcels[1].poly[2][1], -100); eq(s.zones[5].group, 2); eq(s.zones[5].town, nil)
	-- all or none
	local n, rev = #s.zones, s.revision
	local bad = made3(); bad.parts[3].poly = { { 0, 0 }, { 1, 1 } }
	eq(select(2, zones.addAutoGroup(s, bad, {})), "bad_input")
	bad = made3(); bad.parts[2].use = "X"
	eq(select(2, zones.addAutoGroup(s, bad, {})), "bad_input")
	bad = made3(); bad.parts[3] = nil
	eq(select(2, zones.addAutoGroup(s, bad, {})), "bad_input")
	bad = made3(); bad.ok = false
	eq(select(2, zones.addAutoGroup(s, bad, {})), "bad_input")
	eq(select(2, zones.addAutoGroup(s, nil, nil)), "bad_input")
	eq(select(2, zones.addAutoGroup(s, userdata(), {})), "bad_input")
	eq(select(2, zones.addAutoGroup(s, { ok = true, parts = {} }, {})), "bad_input")
	eq(#s.zones, n); eq(s.revision, rev); eq(s.nextGroup, 3, "a refused group takes no number")
	-- one trace entry per group, found from each of its 3 ids: the trace is
	-- stored once, not once per zone
	eq(#s.traces, 2, "two groups, two entries")
	eq(#s.traces[1].ids, 3); eq(s.traces[1].group, 1)
	-- traces cut to TRACE_KEEP groups, the oldest kept group whole
	for _ = 1, zones.TRACE_KEEP do zones.addAutoGroup(s, made3(), {}) end
	eq(#s.traces, zones.TRACE_KEEP)
	local oldest = #s.zones - 3 * zones.TRACE_KEEP + 1
	eq(zones.traceOf(s, oldest - 1), nil)
	for k = 0, 2 do truthy(zones.traceOf(s, oldest + k), "the oldest group whole") end
	eq(zones.traceOf(s, 1), nil); eq(zones.traceOf(s, #s.zones)[1], "t")
	-- removing a zone drops its id only; the last one drops the entry
	local last = s.traces[#s.traces]
	local a, b, c = last.ids[1], last.ids[2], last.ids[3]
	zones.remove(s, a)
	eq(zones.traceOf(s, a), nil); eq(zones.traceOf(s, b)[1], "t"); eq(#last.ids, 2)
	zones.remove(s, b); zones.remove(s, c)
	eq(zones.traceOf(s, c), nil); eq(#s.traces, zones.TRACE_KEEP - 1, "the empty entry goes")
	-- an entry of the old shape (one id each, from a save before) is still
	-- read and removed
	s.traces[#s.traces + 1] = { id = oldest, trace = { "old" } }
	table.insert(s.traces, 1, { id = oldest + 1, trace = { "old" } })
	eq(zones.traceOf(s, oldest + 1)[1], "old")
	zones.remove(s, oldest + 1)
	eq(s.traces[1].id, nil, "the old-shape entry of the removed zone went")
	-- a bad entry is passed over
	s.traces[#s.traces + 1] = "x"
	s.traces[#s.traces + 1] = { ids = "y" }
	eq(zones.traceOf(s, 99999), nil)
	zones.remove(s, oldest + 2)
	-- a saved state from before the groups starts its numbers at 1
	local l = zones.load({ version = zones.VERSION, zones = {} })
	eq(l.nextGroup, 1)
end)

test("zones: a point of one zone moves alone; the neighbour of the group keeps its corner", function()
	local s = zones.newState()
	zones.addAutoGroup(s, made3(), {})
	local r, c = s.zones[1], s.zones[2]
	-- R's point 5 is (-100, 0), a corner R shares with C (C's point 2)
	local res = zones.edit(s, r.id, "move", { i = 5, p = { -110, 5 }, snap = false })
	eq(res.ok, true); eq(res.op, "move"); eq(res.snap, "none")
	truthy(has(r.parcels[1].poly, -110, 5))
	truthy(has(c.parcels[1].poly, -100, 0), "C does not move")
	eq(r.parcels[1].use, "R"); eq(r.edited, 1); eq(c.edited, nil)
	eq(#s.areas, 0, "an auto zone puts no street area")
	-- the centre is in all three; moving it in one leaves the other two
	res = zones.edit(s, c.id, "move", { i = 1, p = { -5, -5 } })
	eq(res.ok, true)
	truthy(has(r.parcels[1].poly, 0, 0) and has(s.zones[3].parcels[1].poly, 0, 0))
	-- a self-crossing move is refused and leaves the shape
	local rev = s.revision
	res = zones.edit(s, s.zones[3].id, "move", { i = 2, p = { 50, 50 } })
	eq(res.ok, false); eq(res.why, "self_intersect"); eq(s.revision, rev)
	truthy(has(s.zones[3].parcels[1].poly, 0, -100))
	local w = zones.circleOfZone(s.zones[1], 0)
	truthy(w.r > 100, "watched from the points: the moved point reaches past the radius")
end)

test("zones: snap on a one-parcel zone pulls to the junction or the street", function()
	local s = zones.newState()
	zones.addAutoGroup(s, made3(), {})
	local z = s.zones[2]
	zones.edit(s, z.id, "move", { i = 1, p = { -10, -10 } })
	local r = zones.edit(s, z.id, "move", { i = 1, p = { -15, -20 }, snap = true }, snapNet())
	eq(r.ok, true); eq(r.snap, "snap_node"); eq(r.snapId, 1); eq(r.p[1], 0); eq(r.p[2], 0)
	truthy(has(z.parcels[1].poly, 0, 0))
	r = zones.edit(s, z.id, "move", { i = 2, p = { -100, 30 }, snap = true }, snapNet())
	eq(r.snap, "snap_edge"); eq(r.p[2], 0)
	r = zones.edit(s, z.id, "move", { i = 2, p = { -100, 30 }, snap = true }, nil)
	eq(r.snap, "none", "no net read")
end)

test("zones: addPoint and delPoint on a one-parcel zone and an N zone", function()
	local s = zones.newState()
	zones.addAutoGroup(s, made3(), {})
	local z, c = s.zones[1], s.zones[2]
	local r = zones.edit(s, z.id, "addPoint", { i = 5, j = 1, p = { -50, 2 } })
	eq(r.ok, true); eq(#z.parcels[1].poly, 6); eq(#c.parcels[1].poly, 4, "the neighbour gets no point")
	-- the centre is in one parcel of this zone only now: it can go
	r = zones.edit(s, z.id, "delPoint", { i = 1 })
	eq(r.ok, true); eq(#z.parcels[1].poly, 5); eq(r.p, nil)
	r = zones.edit(s, c.id, "delPoint", { i = 1 })
	eq(r.ok, true); eq(#c.parcels[1].poly, 3)
	r = zones.edit(s, c.id, "delPoint", { i = 1 })
	eq(r.ok, false); eq(r.why, "too_few"); eq(#c.parcels[1].poly, 3)
	local n = zones.addN(s, input.rect({ 0, 0 }, { 50, 50 }))
	local areas = #s.areas
	r = zones.edit(s, n.id, "addPoint", { i = 4, p = { -10, 25 } })
	eq(r.ok, true); eq(#n.poly, 5); eq(#s.areas, areas + 2, "old and new shape looked at")
	r = zones.edit(s, n.id, "delPoint", { i = 5 })
	eq(r.ok, true); eq(#n.poly, 4)
	eq(zones.edit(s, 999, "move", { i = 1, p = { 0, 0 } }).why, "no_zone")
	eq(zones.edit(s, n.id, "rotate", {}).why, "bad_op")
	eq(zones.edit(s, n.id, "move", nil).why, "bad_index")
	eq(zones.edit(s, nil, "move", {}).why, "no_zone")
end)

test("zones: recount puts the new counts in the one parcel; the use stays", function()
	local s = zones.newState()
	zones.addAutoGroup(s, made3(), {})
	local z = s.zones[2]
	zones.recount(z, { cap = { 9 }, num = { 2 }, outside = 3 })
	eq(z.parcels[1].count, 9); eq(z.parcels[1].num, 2); eq(z.outside, 3); eq(z.parcels[1].use, "C")
	zones.recount(z, { cap = {} })
	eq(z.parcels[1].count, nil)
	zones.recount(nil, {}); zones.recount(z, nil)
	local sum = zones.summary(s)
	eq(sum[2].group, 1); eq(sum[2].angle, 0)
end)

test("zones: an N zone moved by a corner; the streets of both shapes looked at", function()
	local s = zones.newState()
	local n = zones.addN(s, input.rect({ 0, 0 }, { 50, 50 }))
	eq(#s.areas, 1)
	local r = zones.edit(s, n.id, "move", { i = 3, p = { 80, 70 } })
	eq(r.ok, true); eq(n.poly[3][1], 80); eq(#s.areas, 3)
	eq(zones.edit(s, n.id, "move", { i = 3, p = { -20, 25 } }).why, "self_intersect")
	eq(n.poly[3][1], 80)
	local sum = zones.summary(s)
	eq(sum[1].kind, "N"); eq(sum[1].w, 80)
end)

test("zones: remove; sides and streetDecision; toRemove", function()
	local s = zones.newState()
	local n = zones.addN(s, input.rect({ 0, 10 }, { 100, 60 }), true)
	-- a street along y = 0 from x 0 to 100: the left side (y > 0) faces N
	local l, r = zones.sides(s, { 0, 0 }, { 100, 0 })
	eq(l, true); eq(r, false)
	eq(select(1, zones.sides(s, { 0, 0 }, { 0, 0 })), false)
	local st = { e = 5, n0 = 9, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	eq(zones.streetDecision(s, st), "rebuild")
	st.hasL = true
	eq(zones.streetDecision(s, st), "keep")
	st.hasL = false; st.busy = true
	eq(zones.streetDecision(s, st), "later")
	s.tries[zones.edgeKey(9, 2)] = zones.MAX_TRIES
	eq(select(2, zones.streetDecision(s, st)), "busy")
	eq(zones.streetDecision(s, nil), "skip")
	eq(zones.edgeKey(9, 2), "2-9")
	-- nodes that are not numbers give no key (no record can be kept for
	-- them): the street is left this time only, as unreadable
	local u1, u2 = userdata(), userdata()
	eq(zones.edgeKey(u1, u2), nil, "no key for userdata")
	eq(zones.edgeKey(nil, 1), nil, "nil is not node 0")
	eq(zones.edgeKey("7", 3), "3-7", "a number in text is a number")
	local ust = { e = 6, n0 = u1, n1 = u2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	eq(zones.streetDecision(s, ust), "skip"); eq(select(2, zones.streetDecision(s, ust)), "unreadable")
	ust.hasL = true
	eq(select(2, zones.streetDecision(s, ust)), "unreadable", "not kept either: no record without a key")
	eq(select(1, zones.toRemove(s, { x = 50, y = 30, use = "R", site = true })), "N")
	eq(zones.toRemove(s, { x = 50, y = 30, use = "R", site = false }), nil)
	eq(zones.toRemove(s, { x = 0 / 0, y = 0 }), nil)
	eq(zones.toRemove(s, nil), nil)
	local why, at = zones.toRemove(s, { x = 50, y = 30, use = "C", site = true })
	zones.removed(s, { use = "C" }, why, at)
	eq(s.stats.removed, 1); eq(s.stats.removedByUse.C, 1); eq(s.stats.removedByZone[tostring(n.id)].N, 1)
	eq(zones.remove(s, n.id).removed, true)
	eq(#s.zones, 0)
	eq(zones.remove(s, n.id).why, "no_zone")
end)

test("zones: the queue hands out each street once, when due", function()
	local s = zones.newState()
	truthy(zones.enqueue(s, 7, 0)); truthy(not zones.enqueue(s, 7, 0))
	zones.enqueue(s, 8, 10)
	eq(zones.dequeue(s), 7); eq(zones.dequeue(s), nil, "8 is not due")
	s.t = 10
	eq(zones.dequeue(s), 8)
end)

------------------------------------------------------------------------
-- 14: the game script's logic (game.lua) on a stand-in world
------------------------------------------------------------------------

local game = require(P .. "game.lua")
local world = require(P .. "world.lua")

-- a world without the game: the net of a fixture, a list of buildings and
-- streets; records what would have been sent
local function fakeWorld(f)
	f = f or nets.cross()
	-- one building of each use in three quarters of the cross (and houses
	-- in the fourth), so an add makes its three zones
	local w = { buildings = {
			{ entity = 1, x = 150, y = 150, use = "R", cap = 40 },
			{ entity = 2, x = -150, y = 150, use = "C", cap = 30 },
			{ entity = 3, x = -150, y = -150, use = "I", cap = 20 },
			{ entity = 4, x = 150, y = -150, use = "R", cap = 10 } },
		streets = {}, removed = {}, rebuilt = {}, drawn = {}, time = 0,
		edgesInCircle = {}, reads = 0, bid = 42, netR = {}, buildR = {} }
	local net = split.fromEdges(f.nodes, f.edges)
	w.nodeXY = function(n)
		local p = f.nodes[n]
		return p and { p[1], p[2], 0 } or nil
	end
	-- the radii asked for are kept (the big read is sqrt(2) R)
	w.readNet = function(_, _, r) w.netR[#w.netR + 1] = r; return net, #f.edges end
	w.nearestNode = world.nearestNode
	w.readBuildings = function(_, _, r)
		w.reads = w.reads + 1; w.buildR[#w.buildR + 1] = r
		return w.buildings
	end
	-- the watch's read: the buildings being built in the circle, and how
	-- many were looked at (all of them in it); the circles are recorded
	w.siteCircles = {}
	w.readSites = function(x, y, r)
		w.siteCircles[#w.siteCircles + 1] = { x, y, r }
		local out, n = {}, 0
		for _, b in ipairs(w.buildings) do
			if (b.x - x) ^ 2 + (b.y - y) ^ 2 <= r * r then
				n = n + 1
				if b.site then out[#out + 1] = b end
			end
		end
		return out, n
	end
	w.gameTime = function() return w.time end
	w.removeBuilding = function(b) w.removed[#w.removed + 1] = b.entity; return true end
	w.inCircle = function() return w.edgesInCircle end
	w.readStreet = function(e) return w.streets[e] end
	w.rebuildStreet = function(e, l, r)
		w.rebuilt[#w.rebuilt + 1] = { e, l, r }
		if w.rebuildAnswer then return false, w.rebuildAnswer end
		return true, "sent"
	end
	w.blockerId = function() return w.bid end
	w.tramModes = function() return { 5 } end
	w.setZone = function(k, p, c) w.drawn[k] = { p, c }; return true end
	w.removeZone = function(k) w.drawn[k] = nil end
	return w
end
local E = game.EVENTS

-- the uses of the zones of a group, in id order: "RCI"
local function usesOf(s, ids)
	local out = {}
	for _, id in ipairs(ids or {}) do
		local z = zones.find(s, id)
		out[#out + 1] = z and z.parcels[1].use or "-"
	end
	return table.concat(out)
end

test("game.addAuto: by node and radius, three zones; seq comes back; R kept in range", function()
	local s, w = zones.newState(), fakeWorld()
	local last = game.handle(s, E.add, { node = 0, radius = 300, seq = 7 }, w)
	eq(last.ok, true); eq(last.kind, "auto"); eq(last.seq, 7); eq(last.node, 0)
	eq(#s.zones, 3); eq(usesOf(s, last.ids), "RCI"); eq(last.group, 1)
	for _, z in ipairs(s.zones) do eq(#z.parcels, 1); eq(z.radius, 300); eq(z.group, 1) end
	-- C and I where their buildings are, R over the other two quarters
	truthy(geom.pointInPolygon(-150, 150, s.zones[2].parcels[1].poly), "C")
	truthy(geom.pointInPolygon(-150, -150, s.zones[3].parcels[1].poly), "I")
	truthy(geom.pointInPolygon(150, 150, s.zones[1].parcels[1].poly)
		and geom.pointInPolygon(150, -150, s.zones[1].parcels[1].poly), "R is one polygon over two quarters")
	eq(s.zones[1].parcels[1].count.res, 50, "R counts both quarters")
	eq(s.revision, 1)
	-- a radius out of range is pulled in, not refused
	game.handle(s, E.add, { node = "0", radius = 99999 }, w)
	eq(s.zones[4].radius, input.RADIUS_MAX)
end)

test("game.addAuto: by a point (e2e.add) takes the nearest junction; refusals", function()
	local s, w = zones.newState(), fakeWorld()
	local last = game.handle(s, E.add, { p = { 20, -15 } }, w)
	eq(last.ok, true); eq(last.node, 0); eq(#s.zones, 3); eq(s.zones[1].radius, input.RADIUS_DEFAULT)
	eq(w.netR[1], game.SNAP_NET_R, "the small read finds the junction")
	eq(game.handle(s, E.add, { node = 999 }, w).why, "no_node")
	eq(game.handle(s, E.add, { p = { 5000, 5000 } }, w).why, "no_node")
	eq(game.handle(s, E.add, { p = { 0 / 0, 1 } }, w).why, "bad_point")
	eq(game.handle(s, E.add, {}, w).why, "bad_point")
	eq(game.handle(s, E.add, userdata(), w).why, "bad_point")
	-- an end of a street is no junction
	eq(game.handle(s, E.add, { node = 1 }, w).why, "not_junction")
	eq(s.stats.refused.no_node, 2); eq(#s.zones, 3)
end)

test("game.addAuto: a use missing or no building makes nothing; why in last, counted once", function()
	for _, c in ipairs({
		{ "no_commercial", function(b) return b.use ~= "C" end },
		{ "no_industrial", function(b) return b.use ~= "I" end },
		{ "empty", function() return false end },
	}) do
		local s, w = zones.newState(), fakeWorld()
		local keep = {}
		for _, b in ipairs(w.buildings) do if c[2](b) then keep[#keep + 1] = b end end
		w.buildings = keep
		local last = game.handle(s, E.add, { node = 0, radius = 300, town = 5 }, w)
		eq(last.ok, false, c[1]); eq(last.why, c[1]); eq(last.node, 0); eq(last.town, 5)
		eq(#s.zones, 0, c[1]); eq(s.stats.refused[c[1]], 1, c[1]); eq(s.revision, 0)
		eq(s.nextId, 1, "no id taken")
	end
	-- buildings nil from the world: empty, not an error
	local s, w = zones.newState(), fakeWorld()
	w.readBuildings = function() return nil end
	eq(game.handle(s, E.add, { node = 0 }, w).why, "empty")
	-- a net read that fails: no junction
	w = fakeWorld(); w.readNet = function() return nil end
	eq(game.handle(s, E.add, { node = 0 }, w).why, "no_node")
end)

test("game.addAuto: merge_failed makes no zone", function()
	local make = require(P .. "make.lua")
	local s, w = zones.newState(), fakeWorld()
	local real = split.mergeParcels
	split.mergeParcels = function() return nil, "not_neighbours" end
	local ok, err = pcall(function()
		local last = game.handle(s, E.add, { node = 0 }, w)
		eq(last.ok, false); eq(last.why, "merge_failed"); eq(#s.zones, 0)
		eq(s.stats.refused.merge_failed, 1)
		local m = make.build(w.readNet(0, 0, 500), 0, 300, w.buildings)
		eq(m.mergeWhy, "not_neighbours"); eq(#m.parcels, 4, "the split is kept to read")
	end)
	split.mergeParcels = real
	if not ok then error(err, 0) end
end)

test("make: a chosen way gives those three zones at a junction and off one; left out the same as ever", function()
	local make = require(P .. "make.lua")
	local w = fakeWorld()
	local net = w.readNet(0, 0, 500)
	local function at(o) return make.build(net, 0, 300, w.buildings, nil, o) end
	local function free(o) return make.buildAt({ 0, 0 }, 0.3, 300, w.buildings, o) end
	for name, f in pairs({ junction = at, free = free }) do
		local auto = f(nil)
		eq(auto.ok, true, name); eq(auto.plan.pick.chosen, nil, name)
		eq(game.encode(f(99).parts), game.encode(auto.parts), name .. ": no such way is none")
		truthy(auto.parts[2].rule, name)
		for o = 1, 8 do
			local m = f(o)
			local way = assign.OPTIONS[o]
			eq(m.ok, true, name .. o); eq(#m.parts, 3); eq(m.plan.pick.option, o)
			eq(m.parts[1].use .. m.parts[2].use .. m.parts[3].use, "RCI")
			eq(game.encode(m.parts[2].poly), game.encode(m.parcels[way.com]), name .. o)
			eq(game.encode(m.parts[3].poly), game.encode(m.parcels[way.ind]), name .. o)
			-- the borders are the split's, the numbers what stands there
			eq(game.encode(m.parcels), game.encode(auto.parcels))
			eq(m.parts[2].count.com, m.counts.cap[way.com].com); truthy(m.parts[2].share)
			eq(m.parts[2].rule, nil); eq(m.parts[3].tie, nil)
		end
	end
	eq(make.build(net, 1, 300, w.buildings, nil, 3).why, "not_junction")
	eq(make.build(net, 0, 300, {}, nil, 3).why, "empty")
end)

test("game.addAuto: option makes the way chosen in the preview, at a junction and off one; a broken one is none", function()
	local make = require(P .. "make.lua")
	local function polys(s)
		local out = {}
		for _, z in ipairs(s.zones) do out[#out + 1] = { z.parcels[1].use, z.parcels[1].poly } end
		return game.encode(out)
	end
	local function made(m)
		local out = {}
		for _, p in ipairs(m.parts) do out[#out + 1] = { p.use, p.poly } end
		return game.encode(out)
	end
	for o = 1, 8 do
		local s, w = zones.newState(), fakeWorld()
		eq(game.handle(s, E.add, { node = 0, radius = 300, option = o }, w).ok, true)
		eq(polys(s), made(make.build(w.readNet(0, 0, 500), 0, 300, w.buildings, nil, o)))
		s = zones.newState()
		eq(game.handle(s, E.add, { free = { 0, 0 }, angle = 0.3, radius = 300, option = o }, w).ok, true)
		eq(polys(s), made(make.buildAt({ 0, 0 }, 0.3, 300, w.buildings, o)))
	end
	local plain = zones.newState()
	game.handle(plain, E.add, { node = 0, radius = 300 }, fakeWorld())
	for _, bad in ipairs({ 0, 9, "x", { 1 }, 0 / 0, userdata() }) do
		local s = zones.newState()
		eq(game.handle(s, E.add, { node = 0, radius = 300, option = bad }, fakeWorld()).ok, true)
		eq(polys(s), polys(plain))
	end
end)

test("game.addAuto: the cost of one auto zone is kept in build and in last (radius, read, counts, times)", function()
	local make = require(P .. "make.lua")
	local s, w = zones.newState(), fakeWorld()
	-- microseconds, as api.type.Clock gives them: before the net, after
	-- it, after the buildings, after make.build
	local us = { 1000, 41000, 66000, 76500 }
	w.micros = function() return table.remove(us, 1) end
	local logs = {}
	w.log = function(m) logs[#logs + 1] = m end
	local last = game.handle(s, E.add, { node = 0, radius = 2000 }, w)
	eq(last.ok, true)
	local b = s.build
	eq(last.build, b)
	eq(b.radius, 2000); near(b.readR, make.readR(2000)); near(b.readR, 2828.43, 0.01)
	near(w.netR[1], b.readR); near(w.buildR[1], b.readR)
	eq(b.edges, 4, "the cross has 4 streets"); eq(b.buildings, 4); eq(b.ok, true); eq(b.why, nil)
	near(b.ms, 75.5); near(b.netMs, 40); near(b.buildingsMs, 25); near(b.makeMs, 10.5)
	eq(#logs, 0, "75 ms is under BUILD_SLOW_MS")
	-- slow: logged once with the counts
	us = { 0, 150000, 250000, 300000 }
	game.handle(s, E.add, { node = 0, radius = 900 }, w)
	near(s.build.ms, 300); eq(#logs, 1); truthy(logs[1]:find("build slow: 300.0 ms", 1, true))
	truthy(logs[1]:find("R 900", 1, true)); truthy(logs[1]:find("4 edges, 4 buildings", 1, true))
	-- dump and state show it
	eq(game.dumpView(s).build, s.build)
end)

test("game.addAuto: build is kept on a refusal too; no clock, no times; a net read with no count", function()
	local s, w = zones.newState(), fakeWorld()
	w.buildings = {}
	local last = game.handle(s, E.add, { node = 0, radius = 500 }, w)
	eq(last.ok, false); eq(last.why, "empty")
	eq(last.build, s.build); eq(s.build.ok, false); eq(s.build.why, "empty"); eq(s.build.buildings, 0)
	eq(s.build.ms, nil, "no clock: no time"); eq(s.build.netMs, nil); eq(s.build.edges, 4)
	-- a clock that gives nothing
	w = fakeWorld(); w.micros = function() return nil end
	game.handle(s, E.add, { node = 0, radius = 500 }, w)
	eq(s.build.ok, true); eq(s.build.ms, nil)
	-- a world whose readNet gives no count, and buildings nil
	w = fakeWorld(); local rn = w.readNet
	w.readNet = function(...) return (rn(...)) end
	w.readBuildings = function() return nil end
	game.handle(s, E.add, { node = 0, radius = 500 }, w)
	eq(s.build.edges, nil); eq(s.build.buildings, 0); eq(s.build.why, "empty")
	-- a town that already has its zones is refused before the read: build
	-- is left as it was
	local before = s.build
	s.zones[1].town = 7
	eq(game.handle(s, E.add, { node = 0, radius = 500, town = 7 }, w).why, "town_has_zone")
	eq(s.build, before)
	-- loading a state drops a build that is not a table
	local s2 = zones.newState(); s2.build = "x"; zones.load(s2); eq(s2.build, nil)
	s2.build = { ms = 1 }; zones.load(s2); eq(s2.build.ms, 1)
end)

test("game.addAuto: a T junction and a 5-street junction make three zones", function()
	for _, f in ipairs({ nets.tee(), nets.star({ 0, 72, 144, 216, 288 }) }) do
		local s, w = zones.newState(), fakeWorld(f)
		-- one of each use, whatever the quarters are: try the corners
		local last = game.handle(s, E.add, { node = 0, radius = 300 }, w)
		eq(last.ok, true, last.why); eq(#s.zones, 3); eq(usesOf(s, last.ids), "RCI")
		local made = require(P .. "make.lua").build(w.readNet(0, 0, 500), 0, 300, w.buildings)
		eq(#made.parcels, 4)
		eq(#s.zones[1].parcels[1].poly >= 4, true)
	end
end)

test("game.addAuto: the big reads are sqrt(2) R around the junction", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.add, { node = 0, radius = 500 }, w)
	eq(#w.netR, 1, "by node: no small read")
	near(w.netR[1], math.sqrt(2) * 500); near(w.buildR[1], math.sqrt(2) * 500)
	local make = require(P .. "make.lua")
	near(make.readR(800), 1131.37, 0.01)
end)

test("town: one group per town; any of its zones left holds the town; N any number", function()
	local s, w = zones.newState(), fakeWorld()
	local last = game.handle(s, E.add, { node = 0, town = 17 }, w)
	eq(last.ok, true); eq(last.town, 17)
	for _, z in ipairs(s.zones) do eq(z.town, 17) end
	last = game.handle(s, E.add, { node = 0, town = 17 }, w)
	eq(last.ok, false); eq(last.why, "town_has_zone"); eq(last.town, 17)
	eq(s.stats.refused.town_has_zone, 1); eq(#s.zones, 3)
	eq(game.handle(s, E.add, { node = 0, town = "17" }, w).why, "town_has_zone", "a number in text")
	-- 2 of the 3 removed: the third still holds the town
	game.handle(s, E.remove, { id = 1 }, w)
	game.handle(s, E.remove, { id = 3 }, w)
	last = game.handle(s, E.add, { node = 0, town = 17 }, w)
	eq(last.why, "town_has_zone"); eq(last.id, 2)
	-- an edit keeps the town
	game.handle(s, E.move, { id = 2, i = 1, p = { -5, 5 } }, w)
	eq(zones.find(s, 2).town, 17)
	-- all 3 removed: the town can have a new group
	game.handle(s, E.remove, { id = 2 }, w)
	last = game.handle(s, E.add, { node = 0, town = 17 }, w)
	eq(last.ok, true); eq(#s.zones, 3); eq(last.group, 2)
	-- another town
	eq(game.handle(s, E.add, { node = 0, town = 18 }, w).ok, true)
	-- N zones: any number, not counted
	eq(game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, town = 17 }, w).ok, true)
	eq(game.handle(s, E.addN, { p1 = { 0, 100 }, p2 = { 100, 160 } }, w).ok, true)
	eq(zones.townTaken(s, 99), nil); eq(zones.townTaken(s, nil), nil)
	-- no town (nil, -1, a table): made, counted once per group
	for i, t in ipairs({ "none", -1, { 1 }, userdata() }) do
		local p = { node = 0 }
		if t ~= "none" then p.town = t end
		last = game.handle(s, E.add, p, w)
		eq(last.ok, true, tostring(t)); eq(s.zones[#s.zones].town, nil, tostring(t)); eq(s.stats.townless, i)
	end
	local sum = zones.summary(s)
	eq(sum[1].town, 17)
end)

test("game: addN, edits with recount, remove; unknown events and bad params", function()
	local s, w = zones.newState(), fakeWorld()
	eq(game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 5, 5 } }, w).why, "too_small")
	local last = game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, seq = "a" }, w)
	eq(last.ok, true); eq(last.kind, "N"); eq(last.seq, "a"); eq(#s.areas, 1)
	local nid = last.id
	last = game.handle(s, E.move, { id = nid, i = 1, p = { -10, 5 }, snap = false }, w)
	eq(last.ok, true); eq(last.op, "move"); eq(#s.areas, 3, "old and new shape")
	eq(game.handle(s, E.delPoint, { id = nid, i = 1 }, w).ok, true, "4 points to 3")
	eq(game.handle(s, E.delPoint, { id = nid, i = 1 }, w).why, "too_few")
	-- an auto zone edited: its buildings are read again, its one parcel recounted
	game.handle(s, E.add, { node = 0 }, w)
	local aid = s.last.id
	local reads = w.reads
	last = game.handle(s, E.addPoint, { id = aid, i = 1, j = 2, p = { 150, -3 } }, w)
	eq(last.ok, true); eq(w.reads, reads + 1)
	eq(zones.find(s, aid).parcels[1].count.res, 40, "the new edge leaves the house at (150, -150) out: counted again")
	eq(game.handle(s, E.remove, { id = nid }, w).removed, true)
	eq(game.handle(s, E.remove, { id = nid }, w).why, "no_zone")
	eq(game.handle(s, "other.event", {}, w), nil)
	eq(game.handle(s, E.remove, nil, w).why, "no_zone")
	eq(game.handle(s, E.move, userdata(), w).why, "no_zone")
	eq(game.handle(s, E.move, { id = aid, i = 1, p = { 1, 1 }, snap = true }, w).snap ~= nil, true)
end)

-- VM instructions fn runs, in thousands (the JIT off, or its compiled code
-- would not be counted): the work done, without a clock
local function thousandInstructions(fn)
	local n = 0
	jit.off(); jit.flush()
	debug.sethook(function() n = n + 1 end, "", 1000)
	local ok, err = pcall(fn)
	debug.sethook()
	jit.on()
	if not ok then error(err, 0) end
	return n
end

test("game: a sweep queues the streets in time with their number, in the same order, due times and once each", function()
	-- three clear N zones whose circles hold the same streets: each street
	-- comes three times, the queue takes it once
	local function sweepOf(count)
		local s, w = zones.newState(), fakeWorld()
		for k = 0, 2 do zones.addN(s, input.rect({ 300 * k, 0 }, { 300 * k + 100, 100 }), true) end
		for e = 1, count do w.edgesInCircle[e] = 100000 - e end
		return s, w
	end
	local work = {}
	for _, count in ipairs({ 1000, 5000 }) do
		local s, w = sweepOf(count)
		work[#work + 1] = thousandInstructions(function() game.sweep(s, w) end)
		eq(#s.queue, count)
	end
	truthy(work[2] <= work[1] * 7, "5 times the streets: " .. work[1] .. " and " .. work[2] .. " thousand instructions")
	-- the queue is what the one by one way makes: what waits already keeps
	-- its place and its due time
	local s, w = sweepOf(50)
	s.t = 20
	s.queue = { { e = 99990, at = 25 }, { e = 7, at = 3 }, { e = 99999, at = 0 } }
	local want = zones.newState()
	want.t, want.queue = 20, { { e = 99990, at = 25 }, { e = 7, at = 3 }, { e = 99999, at = 0 } }
	for _ = 1, 3 do for _, e in ipairs(w.edgesInCircle) do zones.enqueue(want, e, 20) end end
	eq(game.sweep(s, w), true)
	eq(#s.queue, #want.queue)
	for i, q in ipairs(want.queue) do eq(s.queue[i].e, q.e, "place " .. i); eq(s.queue[i].at, q.at, "due " .. i) end
	-- and nothing of the look-up stays in the state
	for k, q in pairs(s.queue) do
		eq(type(k), "number")
		for f in pairs(q) do truthy(f == "e" or f == "at", "a field more: " .. tostring(f)) end
	end
	eq(zones.dequeue(s), 7, "the first one due")
	eq(zones.dequeue(s), 99999)
	-- taken off, then found by a sweep again: queued again
	truthy(zones.enqueue(s, 99999, 20))
end)

test("game: the watch removes buildings being built, a few at a time, once", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	for i = 1, 6 do
		w.buildings[i] = { entity = 100 + i, x = 20 * i, y = 50, use = "R", site = true }
	end
	w.buildings[7] = { entity = 200, x = 50, y = 60, use = "R", site = false }
	w.buildings[8] = { entity = 201, x = 500, y = 500, use = "R", site = true }
	eq(game.watch(s, w), game.WATCH_MAX)
	eq(#w.removed, game.WATCH_MAX); eq(s.stats.removed, game.WATCH_MAX); eq(s.stats.removedByWhy.N, game.WATCH_MAX)
	-- the same buildings are still there (proposals not built yet): not again
	eq(game.watch(s, w), 2)
	eq(game.watch(s, w), 0)
	s.t = s.t + game.RESEND_AFTER
	eq(game.watch(s, w), game.WATCH_MAX, "sent again after a while")
	local n = 0
	for _ in pairs(s.sent) do n = n + 1 end
	eq(n, game.WATCH_MAX, "old sends forgotten")
	-- through update: dt nil or 0 does nothing
	eq(game.update(s, nil, w), false); eq(game.update(s, 0, w), false); eq(game.update(s, -1, w), false)
end)

test("game: the clocks follow GAME_TIME's gameTime (ms), the dt sum only when it cannot be read", function()
	local s, w = zones.newState(), fakeWorld()
	local clock = { gameTime = 50000, gameTime0 = 49800, updateCount = 7 }
	w.clock = function() return clock end
	game.update(s, 0.2, w)
	eq(s.t, 50, "s.t is gameTime in s, not the dt sum")
	eq(s.clock.src, "gameTime"); eq(s.clock.gameTime, 50000); eq(s.clock.gameTime0, 49800)
	eq(s.clock.updateCount, 7); near(s.clock.dtSum, 0.2, 1e-9)
	-- dt that does not match the game time does not move s.t
	clock = { gameTime = 53000, updateCount = 8 }
	game.update(s, 7, w)
	eq(s.t, 53); near(s.clock.dtSum, 7.2, 1e-9); eq(s.clock.gameTime0, nil)
	-- a game time going back (a read gone wrong) never turns the clocks back
	clock = { gameTime = 1000 }
	game.update(s, 1, w)
	eq(s.t, 53, "monotonic")
	-- unreadable: the dt sum goes on from where s.t is
	clock = nil
	game.update(s, 0.5, w)
	eq(s.t, 53.5); eq(s.clock.src, "dt"); eq(s.clock.gameTime, nil); near(s.clock.dtSum, 8.7, 1e-9)
	-- readable again: back on gameTime
	clock = { gameTime = 60000 }
	game.update(s, 1, w)
	eq(s.t, 60); eq(s.clock.src, "gameTime")
	-- a world without the clock (or a non-number game time): the dt sum
	local s2, w2 = zones.newState(), fakeWorld()
	game.update(s2, 1, w2); game.update(s2, 0.5, w2)
	eq(s2.t, 1.5); eq(s2.clock.src, "dt")
	w2.clock = function() return { gameTime = "x" } end
	game.update(s2, 1, w2)
	eq(s2.t, 2.5); eq(s2.clock.src, "dt")
	-- paused (dt 0 or nil): nothing moves
	game.update(s2, 0, w2); eq(s2.t, 2.5); near(s2.clock.dtSum, 2.5, 1e-9)
	-- a state saved without the clock record loads with one
	local old = zones.newState(); old.clock = nil
	eq(type(zones.load(old).clock), "table")
end)

test("game: the watch and its resend use the game time of the same read", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	local nows = {}
	w.readSites = function(_, _, _, now) nows[#nows + 1] = now; return w.buildings, #w.buildings end
	w.time = -1 -- w.gameTime() must not be asked when the clock was read
	local gt = 100000
	w.clock = function() return { gameTime = gt } end
	game.update(s, 1, w)
	eq(nows[#nows], 100000, "the building age is compared with gameTime (ms)")
	eq(#w.removed, 1); eq(s.sent["101@-"], 100)
	-- the building is still there: not sent again until RESEND_AFTER s of game time
	gt = gt + (game.RESEND_AFTER - 1) * 1000
	game.update(s, 100, w) -- a dt far off: the game time decides
	eq(#w.removed, 1, "not again within RESEND_AFTER of gameTime")
	gt = gt + 1000
	game.update(s, 0.01, w)
	eq(#w.removed, 2, "sent again after RESEND_AFTER s of gameTime")
	-- unreadable clock: no age, so nothing counts as being built
	eq(world.site(1, { timeBuilt = 5 }, nil), false)
	eq(world.site(1, { timeBuilt = 99000 }, 100000), true)
	eq(world.site(1, { timeBuilt = 80000 }, 100000), false)
end)

-- The watch as it was before it went round the zones (5e8b072): every
-- zone on every look, every building read whole. The tests below hold the
-- new watch to the same removals.
local function oldWatch(s, w, sent, now)
	local n = 0
	for e, at in pairs(sent) do
		if s.t - at >= game.RESEND_AFTER then sent[e] = nil end
	end
	for _, z in ipairs(s.zones) do
		local c = zones.circleOfZone(z, 0)
		for _, b in ipairs(c and w.readBuildings(c.x, c.y, c.r, now) or {}) do
			if n >= game.WATCH_MAX then return n end
			if b.site and not (sent[b.entity] and s.t - sent[b.entity] < game.RESEND_AFTER) then
				local why, at = zones.toRemove(s, b)
				if why and w.removeBuilding(b) then
					sent[b.entity] = s.t
					zones.removed(s, b, why, at)
					n = n + 1
				end
			end
		end
	end
	return n
end

-- thirteen zones (four N, three auto groups of R C I: overlapping, one far
-- off) and buildings of every kind in and between them
local function watchScene(w)
	local s = zones.newState()
	for i = 0, 3 do game.handle(s, E.addN, { p1 = { 1000 * i, 0 }, p2 = { 1000 * i + 200, 200 } }, w) end
	for _, o in ipairs({ { 0, 1000 }, { 150, 1050 }, { 5000, 5000 } }) do
		local made = made3()
		made.center = { o[1], o[2] }
		for _, p in ipairs(made.parts) do
			for _, q in ipairs(p.poly) do q[1], q[2] = q[1] + o[1], q[2] + o[2] end
		end
		zones.addAutoGroup(s, made, {})
	end
	local id, uses = 1000, { "R", "C", "I" }
	for zx = 0, 3 do
		for k = 1, 9 do
			id = id + 1
			w.buildings[#w.buildings + 1] = { entity = id, x = 1000 * zx + 20 * k, y = 30 + 10 * k,
				use = uses[k % 3 + 1], site = k % 2 == 0 }
		end
	end
	-- the far group leaves out the last spot: the old watch sends at most
	-- WATCH_MAX * RESEND_AFTER (40) before the first sends may go again, so
	-- with more sites to remove than that it never reaches the last zone and
	-- the not-built run below would hold the new watch to the old one's
	-- starving, not to its removals
	local spots = { { 50, 50 }, { -50, 50 }, { -50, -50 }, { 50, -50 }, { 10, 20 }, { -30, -70 } }
	for g, o in ipairs({ { 0, 1000 }, { 150, 1050 }, { 5000, 5000 } }) do
		for k, d in ipairs(spots) do
			if g == 3 and k == #spots then break end
			for _, u in ipairs(uses) do
				id = id + 1
				w.buildings[#w.buildings + 1] = { entity = id, x = o[1] + d[1], y = o[2] + d[2], use = u,
					site = (id % 3) ~= 0 }
			end
		end
	end
	-- between the zones: never removed
	w.buildings[#w.buildings + 1] = { entity = 9001, x = 600, y = 600, use = "R", site = true }
	return s
end

local function removedList(w, s)
	local list = {}
	for _, e in ipairs(w.removed) do list[#list + 1] = e end
	table.sort(list)
	return table.concat(list, ",") .. " | N=" .. tostring(s.stats.removedByWhy.N) ..
		" wrong=" .. tostring(s.stats.removedByWhy.wrong_use) .. " total=" .. s.stats.removed
end

-- the old read: every building in the circle, read whole
local function readAll(w)
	return function(x, y, r)
		local out = {}
		for _, b in ipairs(w.buildings) do
			if (b.x - x) ^ 2 + (b.y - y) ^ 2 <= r * r then out[#out + 1] = b end
		end
		return out
	end
end

-- the game builds the removal: the building is gone before the next look
local function removeGoes(w)
	w.removeBuilding = function(b)
		w.removed[#w.removed + 1] = b.entity
		for k, o in ipairs(w.buildings) do
			if o == b then table.remove(w.buildings, k); break end
		end
		return true
	end
end

local function distinct(list)
	local seen, out = {}, {}
	for _, e in ipairs(list) do
		if not seen[e] then seen[e] = true; out[#out + 1] = e end
	end
	table.sort(out)
	return table.concat(out, ",")
end

-- one look a second, as long as the old watch takes to send everything
local function runBoth(goes)
	local wOld, wNew = fakeWorld(), fakeWorld()
	wOld.readBuildings = readAll(wOld)
	if goes then removeGoes(wOld); removeGoes(wNew) end
	local sOld, sNew = watchScene(wOld), watchScene(wNew)
	eq(#sNew.zones, 13)
	local sentOld = {}
	for _ = 1, 60 do
		oldWatch(sOld, wOld, sentOld, 0)
		game.watch(sNew, wNew, 0)
		sOld.t, sNew.t = sOld.t + 1, sNew.t + 1
	end
	return wOld, sOld, wNew, sNew
end

test("game: the watch going round the zones removes the same buildings for the same reasons", function()
	-- the removals are built: every site sent once, the same counts
	local wOld, sOld, wNew, sNew = runBoth(true)
	truthy(#wOld.removed > game.WATCH_MAX * 3, "the scene needs several looks: " .. #wOld.removed)
	eq(removedList(wNew, sNew), removedList(wOld, sOld))
	for k, v in pairs(sOld.stats.removedByZone) do
		for p, m in pairs(v) do eq(sNew.stats.removedByZone[k][p], m, "zone " .. k .. " parcel " .. p) end
	end
	for k, m in pairs(sOld.stats.removedByUse) do eq(sNew.stats.removedByUse[k], m, "use " .. k) end
	for _, e in ipairs(wNew.removed) do truthy(e ~= 9001, "a site between the zones stays") end
	-- the buildings left are the same (between the zones, right use, not sites)
	eq(distinct((function() local o = {} for _, b in ipairs(wNew.buildings) do o[#o + 1] = b.entity end return o end)()),
		distinct((function() local o = {} for _, b in ipairs(wOld.buildings) do o[#o + 1] = b.entity end return o end)()))
	-- the removals are not built (the building stays): sent again after
	-- RESEND_AFTER as before, the same buildings
	wOld, sOld, wNew, sNew = runBoth(false)
	eq(distinct(wNew.removed), distinct(wOld.removed))
	local times = {}
	for _, e in ipairs(wNew.removed) do times[e] = (times[e] or 0) + 1 end
	for e, k in pairs(times) do truthy(k >= 2, "sent again after RESEND_AFTER: " .. e) end
	-- never more than WATCH_MAX in one look
	local w = fakeWorld()
	local s = watchScene(w)
	for _ = 1, 10 do truthy(game.watch(s, w, 0) <= game.WATCH_MAX); s.t = s.t + 1 end
end)

-- an N zone of 100 m at x = 1000 * its id (the ids go on from nextId)
local function addZoneAtId(s, w)
	local x = 1000 * s.nextId
	game.handle(s, E.addN, { p1 = { x, 0 }, p2 = { x + 100, 100 } }, w)
end

-- runs one watch; the zone ids it looked into (none twice), and when each
-- zone was last looked into
local function tracker(s, w)
	local tr = { look = 0, last = {} }
	function tr.step()
		w.siteCircles = {}
		local n = game.watch(s, w, 0)
		tr.look = tr.look + 1
		local ids = {}
		for _, c in ipairs(w.siteCircles) do
			local id = math.floor(c[1] / 1000)
			truthy(not tr.last[id] or tr.last[id] < tr.look, "zone " .. id .. " twice in one watch")
			tr.last[id] = tr.look
			ids[#ids + 1] = id
		end
		return ids, n
	end
	-- every zone there was looked into within the last k watches
	function tr.within(k, msg)
		for _, z in ipairs(s.zones) do
			truthy(tr.last[z.id] and tr.look - tr.last[z.id] < k,
				(msg or "") .. " zone " .. z.id .. " last at " .. tostring(tr.last[z.id]) .. ", now " .. tr.look)
		end
	end
	return tr
end

test("game: the watch takes the zones in WATCH_CYCLE groups by place; 0 zones; zones removed and added", function()
	local C = game.WATCH_CYCLE
	eq(C, 3, "the groups below are written for 3")
	local w = fakeWorld()
	local s = zones.newState()
	-- no zone: nothing read, nothing breaks
	eq(game.watch(s, w, 0), 0); eq(#w.siteCircles, 0)
	eq(s.watchStat.zones, 0); eq(s.watchStat.of, 0); eq(s.watchStat.buildings, 0)
	for _ = 1, 7 do addZoneAtId(s, w) end
	local tr = tracker(s, w)
	-- place modulo 3: {1, 4, 7}, {2, 5}, {3, 6}, then again
	eq(table.concat(tr.step(), ","), "1,4,7"); eq(s.watchStat.zones, 3); eq(s.watchStat.of, 7)
	eq(table.concat(tr.step(), ","), "2,5")
	eq(table.concat(tr.step(), ","), "3,6")
	tr.within(C, "one round:")
	eq(table.concat(tr.step(), ","), "1,4,7")
	for _ = 1, 6 do tr.step(); tr.within(C, "rounds:") end
	-- one zone: looked into on every watch
	local s1 = zones.newState()
	addZoneAtId(s1, w)
	local t1 = tracker(s1, w)
	for _ = 1, 3 do eq(#t1.step(), 1) end
	-- zones removed in the middle of a round: never looked into again, the
	-- others still within 2 * WATCH_CYCLE - 1 watches (the places move when
	-- the next round starts), and within WATCH_CYCLE once rounds go on
	s = zones.newState()
	for _ = 1, 9 do addZoneAtId(s, w) end
	tr = tracker(s, w)
	eq(table.concat(tr.step(), ","), "1,4,7")
	zones.remove(s, 5); zones.remove(s, 6); zones.remove(s, 1)
	eq(#s.zones, 6)
	eq(table.concat(tr.step(), ","), "2,8")
	eq(table.concat(tr.step(), ","), "3,9")
	for _ = 1, 2 * C do
		for _, id in ipairs(tr.step()) do truthy(id ~= 1 and id ~= 5 and id ~= 6, "a removed zone looked into") end
		tr.within(2 * C - 1, "after the removal:")
	end
	for _ = 1, C do tr.step(); tr.within(C, "rounds after the removal:") end
	-- a zone added in the middle of a round: looked into on the next watch
	tr.step()
	addZoneAtId(s, w)
	local newId = s.zones[#s.zones].id
	local ids = tr.step()
	eq(ids[#ids], newId, "the added zone joins the next watch")
	for _ = 1, 2 * C do tr.step(); tr.within(2 * C - 1, "after the addition:") end
	-- all removed: back to nothing, no error
	while #s.zones > 0 do zones.remove(s, s.zones[1].id) end
	eq(game.watch(s, w, 0), 0)
	-- added again (ids go on from nextId): looked into from the first watch
	addZoneAtId(s, w)
	eq(#tr.step(), 1)
	eq(#tr.step(), 1)
	-- a watch stopped by WATCH_MAX takes the rest of its group first next time
	s = zones.newState()
	w = fakeWorld()
	for _ = 1, 6 do addZoneAtId(s, w) end
	for k = 1, game.WATCH_MAX + 2 do
		w.buildings[#w.buildings + 1] = { entity = 100 + k, x = 1000 + 10 * k, y = 50, use = "R", site = true }
	end
	tr = tracker(s, w)
	local _, n = tr.step()
	eq(n, game.WATCH_MAX); eq(s.watchStat.zones, 0, "zone 1 not finished")
	-- the sites sent are held in s.sent: the next watch sends the rest
	ids, n = tr.step()
	eq(n, 2); eq(table.concat(ids, ","), "1,4", "the stopped group first")
	eq(table.concat(tr.step(), ","), "2,5")
	eq(table.concat(tr.step(), ","), "3,6")
end)

test("game: zones made one after another fall in different watches", function()
	local w = fakeWorld()
	local s = zones.newState()
	-- six big zones made in a row (as the N zones of one town), then three small
	for id = 1, 9 do
		addZoneAtId(s, w)
		for k = 1, (id <= 6 and 50 or 1) do
			w.buildings[#w.buildings + 1] = { entity = 10000 * id + k, x = 1000 * id + 1 + k % 90,
				y = 1 + math.floor(k / 90), use = "R", site = false }
		end
	end
	local tr = tracker(s, w)
	for _ = 1, 2 * game.WATCH_CYCLE do
		local ids = tr.step()
		local big = 0
		for _, id in ipairs(ids) do if id <= 6 then big = big + 1 end end
		eq(big, 6 / game.WATCH_CYCLE, "big zones in one watch")
		eq(s.watchStat.buildings, 2 * 50 + 1)
	end
end)

test("game: many zones added at once go into the groups, not all into one watch", function()
	local C = game.WATCH_CYCLE
	local w = fakeWorld()
	local s = zones.newState()
	for _ = 1, 30 do addZoneAtId(s, w) end
	local tr = tracker(s, w)
	tr.step()
	-- a migration-like burst of 60
	for _ = 1, 60 do addZoneAtId(s, w) end
	for k = 1, 3 * C do
		local ids = tr.step()
		truthy(#ids <= math.ceil(90 / C), "zones in one watch: " .. #ids)
		if k >= C then tr.within(C, "after the burst:") end
	end
	-- a single zone added still joins the next watch on top of its group
	addZoneAtId(s, w)
	local id = s.zones[#s.zones].id
	local ids = tr.step()
	eq(ids[#ids], id)
end)

test("game: a building that stays a site longer than WATCH_CYCLE watches is removed as before", function()
	local C = game.WATCH_CYCLE
	local wOld, wNew = fakeWorld(), fakeWorld()
	wOld.readBuildings = readAll(wOld)
	removeGoes(wOld); removeGoes(wNew)
	local sOld, sNew = watchScene(wOld), watchScene(wNew)
	-- each building a site for a few watches, started over a long stretch so
	-- WATCH_MAX does not hold the watch up
	local span = {}
	for _, b in ipairs(wOld.buildings) do
		span[b.entity] = { from = (b.entity * 7) % 120, len = b.entity % (2 * C + 2) + 1 }
	end
	local function setSites(w, look)
		for _, b in ipairs(w.buildings) do
			local sp = span[b.entity]
			b.site = look >= sp.from and look < sp.from + sp.len
		end
	end
	local sentOld = {}
	for look = 0, 140 do
		setSites(wOld, look); setSites(wNew, look)
		oldWatch(sOld, wOld, sentOld, 0)
		game.watch(sNew, wNew, 0)
		sOld.t, sNew.t = sOld.t + 1, sNew.t + 1
	end
	local function longOnes(list)
		local out = {}
		for _, e in ipairs(list) do if span[e].len > C then out[#out + 1] = e end end
		return distinct(out)
	end
	truthy(#wOld.removed > 20, "the scene removes enough: " .. #wOld.removed)
	local long = longOnes(wOld.removed)
	truthy(#long > 0)
	eq(longOnes(wNew.removed), long)
	-- and nothing the old watch left
	local old = {}
	for _, e in ipairs(wOld.removed) do old[e] = true end
	for _, e in ipairs(wNew.removed) do truthy(old[e], "removed only by the new watch: " .. e) end
end)

test("game: the watch's read-out: time, buildings, zones; a slow look logged now and then", function()
	local w = fakeWorld()
	local s = zones.newState()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings = { { entity = 1, x = 50, y = 50, use = "R", site = true },
		{ entity = 2, x = 60, y = 50, use = "R", site = false }, { entity = 3, x = 70, y = 50, use = "C", site = false } }
	-- microseconds, as api.type.Clock gives them
	local us = { 1000, 6000 }
	w.micros = function() return table.remove(us, 1) end
	-- only the slow lines: the send lines are tested in 14
	local logs = {}
	w.log = function(m) if not m:find("removal sent", 1, true) then logs[#logs + 1] = m end end
	game.watch(s, w, 0)
	local st = s.watchStat
	eq(st.ms, 5); eq(st.msMax, 5); eq(st.buildings, 3); eq(st.sites, 1); eq(st.zones, 1); eq(st.of, 1)
	eq(st.sent, 1); eq(st.t, s.t)
	eq(#logs, 0, "under WATCH_SLOW_MS: no log")
	us = { 0, (game.WATCH_SLOW_MS + 5) * 1000 }
	s.t = 1
	game.watch(s, w, 0)
	eq(s.watchStat.ms, game.WATCH_SLOW_MS + 5)
	eq(s.watchStat.msMax, game.WATCH_SLOW_MS + 5)
	eq(#logs, 1); truthy(logs[1]:find("watch slow", 1, true), logs[1])
	-- slow again soon: not logged again until WATCH_LOG_EVERY has gone by
	us = { 0, 30000 }; s.t = 2
	game.watch(s, w, 0)
	eq(#logs, 1); eq(s.watchStat.msMax, 30)
	us = { 0, 30000 }; s.t = 2 + game.WATCH_LOG_EVERY
	game.watch(s, w, 0)
	eq(#logs, 2)
	-- msMax is the max of a stretch of WATCH_LOG_EVERY: a fast watch in the
	-- same stretch keeps it, the next stretch starts over
	us = { 0, 2000 }; s.t = s.t + 1
	game.watch(s, w, 0)
	eq(s.watchStat.ms, 2); eq(s.watchStat.msMax, 30, "the max of the stretch")
	us = { 0, 2000 }; s.t = s.t + game.WATCH_LOG_EVERY
	game.watch(s, w, 0)
	eq(s.watchStat.msMax, 2, "a new stretch")
	-- no clock (or nil readings): no time, no log, the counts all the same
	w.micros = nil
	s.t = 1000
	game.watch(s, w, 0)
	eq(s.watchStat.ms, nil); eq(s.watchStat.msMax, nil); eq(s.watchStat.buildings, 3); eq(#logs, 2)
	w.micros = function() return nil end
	game.watch(s, w, 0)
	eq(s.watchStat.ms, nil)
	-- the dump carries it for the probe
	local dv = game.dumpView(s).watch
	for k, v in pairs(s.watchStat) do eq(dv[k], v, k) end
	-- a save with a read-out or round not of the shape written: dropped
	local saved = zones.newState()
	saved.watchStat, saved.watchRound, saved.watchTop = "x", { 1, 2 }, "y"
	local l = zones.load(saved)
	eq(l.watchStat, nil); eq(l.watchRound, nil); eq(l.watchTop, nil)
	saved = zones.newState()
	saved.watchStat, saved.watchRound, saved.watchTop = { t = 1 }, { { 1, 4 }, { 2 } }, 4
	l = zones.load(saved)
	eq(l.watchStat.t, 1); eq(#l.watchRound, 2); eq(l.watchTop, 4)
end)

-- the game runs update in many Lua states in turn (build 40464): what one
-- state sent must hold back the others, so the record is in the saved state
test("game: a removal sent is not sent again by another Lua state within RESEND_AFTER", function()
	local w = fakeWorld()
	local s = zones.newState()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	-- each Lua state loads the modules apart and reads the saved state
	local function freshGame()
		local saved = {}
		for k in pairs(package.loaded) do
			if k:find("^hummer_easy_zoning::") then saved[k] = package.loaded[k]; package.loaded[k] = nil end
		end
		local g = require("hummer_easy_zoning::/easy_zoning/game.lua")
		local z = require("hummer_easy_zoning::/easy_zoning/zones.lua")
		for k, v in pairs(saved) do package.loaded[k] = v end
		return g, z
	end
	local gA, zA = freshGame()
	local gB, zB = freshGame()
	truthy(gA ~= gB and gA ~= game, "two module copies")
	local function copy(v)
		if type(v) ~= "table" then return v end
		local out = {}
		for k, x in pairs(v) do out[k] = copy(x) end
		return out
	end
	local saved = copy(s)
	local gt = 100000
	w.clock = function() return { gameTime = gt } end
	-- state A sends the removal and saves
	local sa = zA.load(copy(saved))
	gA.update(sa, 1, w)
	eq(#w.removed, 1); eq(sa.stats.removed, 1)
	saved = copy(sa)
	-- a second later state B looks: the building is still there, not sent again
	gt = gt + 1000
	local sb = zB.load(copy(saved))
	sb.nextWatch = 0
	gB.update(sb, 1, w)
	eq(#w.removed, 1, "state B does not send it again"); eq(sb.stats.removed, 1, "nor counts it again")
	saved = copy(sb)
	-- RESEND_AFTER s after the send: sent again, by whichever state looks
	gt = 100000 + game.RESEND_AFTER * 1000
	sa = zA.load(copy(saved))
	sa.nextWatch = 0
	gA.update(sa, 1, w)
	eq(#w.removed, 2, "sent again after RESEND_AFTER"); eq(sa.stats.removed, 2)
end)

test("game: s.sent missing, empty, bad or old: the watch goes on and forgets the old", function()
	local w = fakeWorld()
	local s = zones.newState()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	-- a save from before s.sent: load fills it, the watch sends
	local old = zones.newState(); old.sent = nil
	eq(type(zones.load(old).sent), "table")
	s.sent = nil
	eq(game.watch(s, w), 1, "no s.sent: sent"); eq(type(s.sent), "table"); eq(s.sent["101@-"], s.t)
	-- empty: sent
	s.sent = {}
	eq(game.watch(s, w), 1, "an empty s.sent: sent")
	-- not a table (a save gone wrong): made again
	s.sent = "x"
	eq(game.watch(s, w), 1); eq(type(s.sent), "table")
	-- a building gone since its send: its entry goes after RESEND_AFTER,
	-- and an entry that is not a time goes at once
	w.buildings = {}
	s.sent = { ["101@-"] = s.t, ["102@-"] = s.t - 1, bad = "y" }
	eq(game.watch(s, w), 0)
	eq(s.sent.bad, nil, "a value that is not a time is dropped")
	eq(s.sent["101@-"], s.t, "kept within RESEND_AFTER")
	s.t = s.t + game.RESEND_AFTER - 1
	game.watch(s, w)
	eq(s.sent["102@-"], nil, "gone at RESEND_AFTER"); truthy(s.sent["101@-"], "still kept")
	s.t = s.t + 1
	game.watch(s, w)
	eq(next(s.sent), nil, "the gone building forgotten")
end)

-- with no zone the watch does not run, so it never forgot the old sends:
-- they stayed in the saved state for good
test("game: the sends are forgotten once the last zone is removed", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	game.update(s, 1, w)
	eq(#w.removed, 1); eq(s.sent["101@-"], s.t, "sent through update")
	game.handle(s, E.remove, { id = s.zones[1].id }, w)
	eq(#s.zones, 0)
	game.update(s, 0.2, w)
	eq(type(s.sent), "table"); eq(next(s.sent), nil, "no zone: s.sent empty")
	-- not a table (a save gone wrong) with no zone: an empty table
	s.sent = "x"
	game.update(s, 0.2, w)
	eq(type(s.sent), "table"); eq(next(s.sent), nil)
	-- a zone again: the watch sends again, and keeps it while the zone is there
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	s.nextWatch = 0
	game.update(s, 0.2, w)
	eq(#w.removed, 2); truthy(s.sent["101@-"], "kept while a zone is there")
end)

-- a deep copy of a state: the engine may hand an update an older copy of
-- the saved state, with s.sent, sentOnce and stats.sends all as they were
local function copyOf(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, x in pairs(v) do out[k] = copyOf(x) end
	return out
end
-- fn run as another Lua state: its own game.mine, the old one back after
local function asOtherState(fn)
	local was = game.mine
	game.mine = game.newMine()
	local ok, err = pcall(fn)
	game.mine = was
	if not ok then error(err, 0) end
end
local function logTo(w)
	local lines = {}
	w.log = function(m) lines[#lines + 1] = m end
	return lines
end
local function found(line, part) return type(line) == "string" and line:find(part, 1, true) ~= nil end

test("game: stats.sends counts the sends, the ones held by s.sent and a second send to one building", function()
	game.mine = game.newMine()
	local s, w = zones.newState(), fakeWorld()
	local lines = logTo(w)
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	local c = s.stats.sends
	eq(c.sent, 0); eq(c.held, 0); eq(c.again, 0)
	eq(game.watch(s, w), 1)
	eq(c.sent, 1); eq(c.held, 0); eq(c.again, 0, "a first send is not again")
	eq(s.sentOnce["101@-"].t, s.t); eq(s.sentOnce["101@-"].x, 20); eq(s.sentOnce["101@-"].y, 50)
	-- one line per removal, with this Lua state's mark
	eq(#lines, 1)
	truthy(found(lines[1], "[EasyZoning] removal sent: entity 101") and found(lines[1], game.mine.mark))
	truthy(not found(lines[1], "again"))
	-- the building is still there a second later: held, not sent
	s.t = s.t + 1
	eq(game.watch(s, w), 0)
	eq(c.sent, 1); eq(c.held, 1, "held by s.sent"); eq(c.again, 0)
	s.t = s.t + 1
	game.watch(s, w)
	eq(c.held, 2, "held on every look within RESEND_AFTER")
	eq(#lines, 1, "a held send is not logged")
	-- still there after RESEND_AFTER: sent again, and that is a second send
	s.t = s.t - 2 + game.RESEND_AFTER
	eq(game.watch(s, w), 1)
	eq(c.sent, 2); eq(c.held, 2); eq(c.again, 1, "the same building sent twice")
	eq(#w.removed, 2); eq(s.stats.removed, 2)
	eq(game.mine.sent, 2); eq(game.mine.again, 1, "this Lua state's own count too")
	truthy(found(lines[2], "again"))
	-- another building: a first send again
	w.buildings[2] = { entity = 102, x = 30, y = 60, use = "R", site = true }
	s.t = s.t + 1
	game.watch(s, w)
	eq(c.sent, 3); eq(c.again, 1); eq(c.held, 3, "101 held, 102 sent")
	-- a send the engine refused is not counted
	w.removeBuilding = function() return false end
	w.buildings = { { entity = 103, x = 40, y = 70, use = "R", site = true } }
	game.watch(s, w)
	eq(c.sent, 3); eq(c.again, 1); eq(s.sentOnce["103@-"], nil, "removeBuilding false: not sent, not remembered")
	eq(#lines, 3, "refused: not logged"); eq(game.mine.sent, 3)
	-- a site the zone keeps (an N zone keeps nothing, so: not a site) is not held
	w.buildings = { { entity = 101, x = 20, y = 50, use = "R" } }
	s.t = s.t + 1
	game.watch(s, w)
	eq(c.held, 3, "not a site: not held")
end)

test("game: a state taken back to an old copy takes stats.sends back; this Lua state's own count sees the second send", function()
	game.mine = game.newMine()
	local s, w = zones.newState(), fakeWorld()
	local lines = logTo(w)
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	s.t = 5
	local old = copyOf(s)
	eq(game.watch(s, w), 1)
	-- the next update is handed the copy from before the send: s.sent,
	-- sentOnce and the counts are all as they were
	s = old
	s.t = 6
	eq(game.watch(s, w), 1, "the send not in s.sent: sent again within RESEND_AFTER")
	eq(s.stats.sends.again, 0, "the counts taken back too: again shows nothing")
	eq(s.stats.sends.sent, 1)
	-- the module's table is not in the state, so it kept the first send
	eq(game.mine.sent, 2); eq(game.mine.again, 1)
	eq(#lines, 2); truthy(found(lines[2], "entity 101") and found(lines[2], "again"))
	-- written into the state on the send, after the copy was taken: the probe reads it
	local m = s.watchLocal[game.mine.mark]
	eq(m.sent, 2); eq(m.again, 1); eq(m.t, 6)
	eq(game.dumpView(s).watchLocal[game.mine.mark].again, 1)
end)

test("game: a send from another Lua state: held by the shared s.sent; with an old copy only the log tells the two states", function()
	game.mine = game.newMine()
	local s, w = zones.newState(), fakeWorld()
	local lines = logTo(w)
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	s.t = 5
	local old = copyOf(s)
	eq(game.watch(s, w), 1)
	local markA = game.mine.mark
	asOtherState(function()
		truthy(game.mine.mark ~= markA, "each Lua state its own mark")
		-- the state shared: this state sees the first one's send and holds it
		s.t = 6
		eq(game.watch(s, w), 0); eq(s.stats.sends.held, 1); eq(game.mine.sent, 0)
		-- handed a copy from before the first send: sent again, and neither
		-- the state nor this Lua state's own count can see it
		old.t = 6
		eq(game.watch(old, w), 1)
		eq(old.stats.sends.again, 0); eq(game.mine.again, 0); eq(game.mine.sent, 1)
		-- the log can: the same entity from two marks
		eq(#lines, 2)
		truthy(found(lines[1], "entity 101") and found(lines[1], markA))
		truthy(found(lines[2], "entity 101") and found(lines[2], game.mine.mark))
		truthy(not found(lines[2], "again"))
		eq(old.watchLocal[game.mine.mark].sent, 1); eq(old.watchLocal[markA], nil, "the first state's row was not in the copy")
	end)
	eq(s.watchLocal[markA].sent, 1)
end)

test("game: an entity id given again to another building is no second send", function()
	game.mine = game.newMine()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, built = 1000, use = "R", site = true }
	local c = s.stats.sends
	game.watch(s, w)
	-- removed; within SENT_REMEMBER the id comes back on a building elsewhere
	w.buildings[1] = { entity = 101, x = 120, y = 150, built = 9000, use = "R", site = true }
	s.t = s.t + game.RESEND_AFTER
	eq(game.watch(s, w), 1)
	eq(c.sent, 2); eq(c.again, 0, "another place: another building"); eq(game.mine.again, 0)
	eq(s.sentOnce["101@9000"].x, 120); eq(s.sentOnce["101@9000"].built, 9000)
	-- the same lot built again (another timeBuilt): no second send either
	w.buildings[1] = { entity = 101, x = 120, y = 150, built = 20000, use = "R", site = true }
	s.t = s.t + game.RESEND_AFTER
	game.watch(s, w)
	eq(c.again, 0, "another timeBuilt"); eq(game.mine.again, 0)
	-- the same building (place and timeBuilt) still there: a second send
	s.t = s.t + game.RESEND_AFTER
	game.watch(s, w)
	eq(c.again, 1); eq(game.mine.again, 1)
	-- without a timeBuilt the place alone tells it
	w.buildings[1] = { entity = 102, x = 30, y = 60, use = "R", site = true }
	s.t = s.t + 1
	game.watch(s, w)
	w.buildings[1] = { entity = 102, x = 30.5, y = 60, use = "R", site = true }
	s.t = s.t + game.RESEND_AFTER
	game.watch(s, w)
	eq(c.again, 2, "the same place"); eq(game.mine.again, 2)
	-- SENT_REMEMBER is longer than the 3 resends above, so the records were there
	truthy(game.SENT_REMEMBER > 3 * game.RESEND_AFTER)
end)

test("game: sentOnce and this Lua state's own record forget after SENT_REMEMBER", function()
	game.mine = game.newMine()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	truthy(game.SENT_REMEMBER > game.RESEND_AFTER, "remembered longer than s.sent")
	game.watch(s, w)
	-- the building gone: sentOnce keeps it until SENT_REMEMBER, then forgets
	w.buildings = {}
	local at = s.sentOnce["101@-"].t
	s.t = at + game.SENT_REMEMBER - 1
	game.watch(s, w)
	eq(s.sentOnce["101@-"].t, at, "kept within SENT_REMEMBER")
	truthy(game.mine.seen["101@-"])
	s.t = at + game.SENT_REMEMBER
	game.watch(s, w)
	eq(s.sentOnce["101@-"], nil, "forgotten at SENT_REMEMBER")
	eq(game.mine.seen["101@-"], nil, "the module's record too")
	-- a building that comes back after that is a first send again
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	game.watch(s, w)
	eq(s.stats.sends.sent, 2); eq(s.stats.sends.again, 0); eq(game.mine.again, 0)
end)

test("game: sentOnce, watchLocal and stats.sends missing, bad or from an old save: filled, the watch goes on", function()
	game.mine = game.newMine()
	local w = fakeWorld()
	-- a save from before: load fills them
	local old = zones.newState(); old.sentOnce = nil; old.stats.sends = nil; old.watchLocal = nil
	local l = zones.load(old)
	eq(type(l.sentOnce), "table"); eq(type(l.watchLocal), "table")
	eq(l.stats.sends.sent, 0); eq(l.stats.sends.held, 0); eq(l.stats.sends.again, 0)
	local s = zones.newState()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	-- not tables (a save gone wrong): made again
	s.sentOnce = "x"; s.stats.sends = 5; s.watchLocal = "y"
	eq(game.watch(s, w), 1)
	eq(type(s.sentOnce), "table"); eq(s.stats.sends.sent, 1); eq(s.stats.sends.again, 0)
	eq(s.watchLocal[game.mine.mark].sent, 1)
	-- a counter that is not a number starts again from 0
	s.stats.sends = { sent = "y" }
	s.t = s.t + game.RESEND_AFTER
	eq(game.watch(s, w), 1)
	eq(s.stats.sends.sent, 1); eq(s.stats.sends.again, 1); eq(s.stats.sends.held, 0)
	-- an entry that is not a record (a bad one, or a time from before the
	-- records) goes at once
	s.sentOnce.bad = "z"; s.sentOnce["7@-"] = s.t
	game.watch(s, w)
	eq(s.sentOnce.bad, nil); eq(s.sentOnce["7@-"], nil)
end)

test("game: watchLocal keeps WATCH_LOCAL_KEEP Lua states, the newest", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	local was, alive = game.mine, {}
	for k = 1, game.WATCH_LOCAL_KEEP + 3 do
		-- kept alive, as a Lua state keeps its module: a table gone could
		-- give its address (the mark) to the next
		game.mine = game.newMine(); alive[k] = game.mine
		w.buildings = { { entity = 1000 + k, x = 20, y = 50, use = "R", site = true } }
		s.t = k
		game.watch(s, w)
	end
	local mark = game.mine.mark
	game.mine = was
	local n, oldest = 0, math.huge
	for _, m in pairs(s.watchLocal) do n = n + 1; oldest = math.min(oldest, m.t) end
	eq(n, game.WATCH_LOCAL_KEEP); eq(oldest, 4); eq(s.watchLocal[mark].sent, 1)
	-- all at one t: the state that writes is never the one dropped
	s.watchLocal = {}
	for k = 1, game.WATCH_LOCAL_KEEP do s.watchLocal["m" .. k] = { sent = 1, again = 0, t = 9 } end
	local mine = game.newMine()
	game.mine = mine
	w.buildings = { { entity = 1999, x = 20, y = 50, use = "R", site = true } }
	s.t = 9
	local okK, errK = pcall(game.watch, s, w)
	game.mine = was
	if not okK then error(errK, 0) end
	n = 0
	for _ in pairs(s.watchLocal) do n = n + 1 end
	eq(n, game.WATCH_LOCAL_KEEP); eq(s.watchLocal[mine.mark].sent, 1, "the writer kept")
end)

test("game: the send lines: at most SEND_LOG_MAX per WATCH_LOG_EVERY in a Lua state, the rest counted", function()
	local was, keep = game.mine, game.SEND_LOG_MAX
	truthy(game.SEND_LOG_MAX >= game.WATCH_MAX, "one full watch is logged whole")
	game.mine = game.newMine()
	game.SEND_LOG_MAX = 2
	local ok, err = pcall(function()
		local s, w = zones.newState(), fakeWorld()
		local lines = logTo(w)
		game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
		w.buildings = { { entity = 201, x = 20, y = 50, use = "R", site = true },
			{ entity = 202, x = 30, y = 50, use = "R", site = true },
			{ entity = 203, x = 40, y = 50, use = "R", site = true } }
		s.t = 5
		eq(game.watch(s, w), 3)
		eq(#lines, 2, "two lines, the third send counted")
		eq(game.mine.unlogged, 1); eq(game.mine.sent, 3)
		eq(s.watchLocal[game.mine.mark].unlogged, 1)
		-- still in the stretch: not logged
		w.buildings = { { entity = 204, x = 50, y = 50, use = "R", site = true } }
		s.t = 6
		game.watch(s, w)
		eq(#lines, 2); eq(game.mine.unlogged, 2)
		-- the next stretch: logged again, with what was left out before
		w.buildings = { { entity = 205, x = 60, y = 50, use = "R", site = true } }
		s.t = 5 + game.WATCH_LOG_EVERY
		game.watch(s, w)
		eq(#lines, 3)
		truthy(found(lines[3], "entity 205") and found(lines[3], "2 sends before not logged"), lines[3])
		eq(game.mine.unlogged, 0)
		eq(s.watchLocal[game.mine.mark].unlogged, 2, "the count stays in the probe's copy")
		-- a time from another game (behind): a new stretch, not none
		w.buildings = { { entity = 206, x = 70, y = 50, use = "R", site = true } }
		s.t = 1
		game.watch(s, w)
		eq(#lines, 4)
	end)
	game.mine, game.SEND_LOG_MAX = was, keep
	if not ok then error(err, 0) end
end)

test("game: sentOnce is emptied with s.sent once the last zone is removed", function()
	game.mine = game.newMine()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	game.update(s, 1, w)
	truthy(s.sentOnce["101@-"])
	game.handle(s, E.remove, { id = s.zones[1].id }, w)
	game.update(s, 0.2, w)
	eq(next(s.sentOnce), nil, "no zone: sentOnce empty")
	eq(next(game.mine.seen), nil, "and this Lua state's own record")
	eq(s.stats.sends.sent, 1, "the counters stay")
	eq(s.watchLocal[game.mine.mark].sent, 1, "this Lua state's counts stay")
	s.sentOnce = "x"
	game.update(s, 0.2, w)
	eq(type(s.sentOnce), "table"); eq(next(s.sentOnce), nil)
	-- a zone again: the same building is a first send, not again
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	s.nextWatch = 0
	game.update(s, 0.2, w)
	eq(s.stats.sends.sent, 2); eq(s.stats.sends.again, 0); eq(game.mine.again, 0)
end)

------------------------------------------------------------------------
-- 14b: the watch town by town (patrol.lua)
------------------------------------------------------------------------

local patrol = require(P .. "patrol.lua")

-- A world with towns and a game time, for the watch town by town. A
-- building is { entity, x, y, use, built (ms), town, scaffold (ms it has
-- one) }; whether it is a site follows from w.now. w.n counts the reads.
-- A removal takes the building away at once, unless it is stuck or the
-- engine refuses it (refuse).
local T0 = 100000
local function townWorld()
	local w = fakeWorld()
	w.buildings, w.now = {}, T0
	w.n = { map = 0, scans = 0, scanned = 0, reads = 0, circles = 0, listed = 0 }
	w.scanLog, w.sends, w.circleLog = {}, {}, {}
	local function byId(e)
		for _, b in ipairs(w.buildings) do if b.entity == e then return b end end
		return nil
	end
	w.byId = byId
	local nextE = 1000
	function w.add(x, y, use, built, opt)
		opt = opt or {}
		nextE = nextE + 1
		local b = { entity = opt.entity or nextE, x = x, y = y, use = use, built = built or w.now,
			town = opt.town or 7, scaffold = opt.scaffold or 10000 }
		w.buildings[#w.buildings + 1] = b
		return b
	end
	function w.gone(b)
		for k, o in ipairs(w.buildings) do if o == b then table.remove(w.buildings, k); return end end
	end
	local function site(b) return w.now < b.built + b.scaffold end
	local function near(b, x, y, r) return (b.x - x) ^ 2 + (b.y - y) ^ 2 <= r * r end
	w.clock = function() return { gameTime = w.now } end
	w.gameTime = function() local c = w.clock(); return c and c.gameTime end
	w.townMap = function()
		w.n.map = w.n.map + 1
		local m, n = {}, 0
		for _, b in ipairs(w.buildings) do
			local k = tostring(b.town)
			if not m[k] then m[k] = {}; n = n + 1 end
			m[k][#m[k] + 1] = b.entity
		end
		return m, n
	end
	w.scanBuilt = function(list, from)
		w.n.scans = w.n.scans + 1
		local out = { n = 0, read = 0, hits = {} }
		for _, e in ipairs(list) do
			local b = byId(e)
			out.n, w.n.scanned = out.n + 1, w.n.scanned + 1
			w.scanLog[#w.scanLog + 1] = { town = b.town, at = w.now }
			if not w.noBuilt then
				out.read = out.read + 1
				if b.built > 0 and b.built <= (w.now or 0) and (not out.newest or b.built > out.newest) then out.newest = b.built end
				if b.built >= from then out.hits[#out.hits + 1] = { b.entity, b.built } end
			end
		end
		return out
	end
	w.townsIn = function(x, y, r)
		w.n.circles = w.n.circles + 1
		w.circleLog[#w.circleLog + 1] = w.now
		local set, n = {}, 0
		for _, b in ipairs(w.buildings) do
			if near(b, x, y, r) then n = n + 1; set[tostring(b.town)] = true end
		end
		w.n.listed = w.n.listed + n
		return set, n, n
	end
	w.inCircle = function(x, y, r, name)
		if name ~= "TOWN_BUILDING" then return w.edgesInCircle, true end
		local out = {}
		for _, b in ipairs(w.buildings) do if near(b, x, y, r) then out[#out + 1] = b.entity end end
		return out, true
	end
	w.builtAt = function(e)
		local b = byId(e)
		if not b then return nil, "gone" end
		return b.built
	end
	w.readBuilding = function(e)
		w.n.reads = w.n.reads + 1
		local b = byId(e)
		if not b or b.unreadable then return nil end
		return { entity = e, x = b.x, y = b.y, use = b.use, built = b.built, town = b.town, site = site(b) }
	end
	w.readSites = function(x, y, r)
		w.n.circles = w.n.circles + 1
		w.siteCircles[#w.siteCircles + 1] = w.now
		local out, unread = {}, {}
		for _, b in ipairs(w.buildings) do
			if near(b, x, y, r) and site(b) then
				local v = w.readBuilding(b.entity)
				if v then out[#out + 1] = v else unread[#unread + 1] = b.entity end
			end
		end
		return out, #out + #unread, { unread = unread }
	end
	-- the vanilla window's "Historic Preservation" mark
	w.n.blocked = 0
	w.blocked = function(e)
		w.n.blocked = w.n.blocked + 1
		local b = byId(e)
		return b ~= nil and b.blocked == true
	end
	w.removeBuilding = function(b)
		if w.refuse then return false end
		w.sends[#w.sends + 1] = { e = b.entity, at = w.now, built = b.built }
		local o = byId(b.entity)
		if o and not o.stuck then w.gone(o) end
		return true
	end
	-- runs sec seconds of updates; each (optional) before every update
	function w.run(s, sec, each, step)
		step = step or 0.2
		for _ = 1, math.floor(sec / step + 0.5) do
			if w.now then w.now = w.now + step * 1000 end
			if each then s = each(s) or s end
			game.update(s, step, w)
		end
		return s
	end
	function w.sentIds()
		local ids = {}
		for _, r in ipairs(w.sends) do ids[#ids + 1] = r.e end
		table.sort(ids)
		return table.concat(ids, ",")
	end
	return w
end

local function box(x0, y0, x1, y1) return { { x0, y0 }, { x1, y0 }, { x1, y1 }, { x0, y1 } } end
local function drawn(s, w, use, x0, y0, x1, y1)
	local last = game.handle(s, E.addDrawn, { use = use, poly = box(x0, y0, x1, y1) }, w)
	eq(last.ok, true, last.why)
	return zones.find(s, last.id)
end

test("patrol: a town is looked at once after its turn, its buildings not read between; the map once in 6 s for any number of towns", function()
	for _, count in ipairs({ 1, 40 }) do
		local s, w = zones.newState(), townWorld()
		drawn(s, w, "R", 0, 0, 2000, 200)
		for t = 1, count do w.add(40 * t, 50, "R", 48000 + 600 * (t - 1), { town = t }) end
		w.run(s, 60)
		w.scanLog, w.n.map = {}, 0
		local from = w.now
		w.run(s, 240)
		truthy(w.n.map <= 240 / patrol.TOWN_EVERY + 1, count .. " towns: the map taken " .. w.n.map)
		local per = {}
		for _, r in ipairs(w.scanLog) do
			per[r.town] = (per[r.town] or 0) + 1
			local after = (r.at - 48000 - 600 * (r.town - 1)) % patrol.CYCLE
			truthy(after >= 1000 and after <= 1000 + patrol.LAG + patrol.TOWN_EVERY * 1000,
				"town " .. r.town .. " looked at " .. after .. " ms after its turn")
		end
		for t = 1, count do eq(per[t], 10, "town " .. t .. " from " .. from) end
	end
end)

test("patrol: a wrong use begun after the zone goes though finished before the look; from before it stays", function()
	local s, w = zones.newState(), townWorld()
	local old = w.add(50, 50, "C", 90000, { scaffold = 0 })
	w.add(60, 50, "R", 48000)
	local outside = w.add(400, 50, "C", 91000, { scaffold = 0 })
	local z = drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 10)
	local late = w.add(70, 50, "C", w.now, { scaffold = 200 })
	local right = w.add(80, 50, "R", w.now, { scaffold = 200 })
	w.run(s, 40)
	eq(w.sentIds(), tostring(late.entity))
	eq(s.stats.removedByWhy.wrong_use, 1)
	-- a point moved over a building that was there: it stays
	local r = game.handle(s, E.move, { id = z.id, i = 3, p = { 500, 200 } }, w)
	eq(r.ok, true)
	game.handle(s, E.move, { id = z.id, i = 2, p = { 500, 0 } }, w)
	w.run(s, 60)
	eq(#w.sends, 1, "the ones from before stay")
	truthy(w.byId(old.entity) and w.byId(outside.entity) and w.byId(right.entity))
	-- an N zone the same way
	drawn(s, w, "N", 0, 0, 200, 200)
	w.run(s, 60)
	eq(#w.sends, 1, "nothing finished before the N zone goes")
	local n = w.add(90, 50, "R", w.now, { scaffold = 0 })
	w.run(s, 40)
	eq(w.sends[2].e, n.entity); eq(#w.sends, 2)
	-- a zone drawn over one finished since the town's last look: from before
	-- the zone all the same
	local f = w.add(90, 350, "C", w.now, { scaffold = 200 })
	w.run(s, 1)
	drawn(s, w, "R", 0, 300, 200, 400)
	w.run(s, 60)
	eq(#w.sends, 2); truthy(w.byId(f.entity))
end)

test("patrol: a building right in the upper zone stays when that zone is removed or moved off", function()
	-- changed long after the town's look at the building, and before it
	for _, c in ipairs({ { "remove", 60 }, { "move", 60 }, { "remove", 1 }, { "move", 1 } }) do
		local way = c[1]
		local s, w = zones.newState(), townWorld()
		w.add(60, 150, "R", 48000)
		drawn(s, w, "R", 0, 0, 200, 200)
		w.run(s, 1)
		local upper = drawn(s, w, "C", 0, 0, 100, 100)
		w.run(s, 5)
		local b = w.add(80, 80, "C", w.now, { scaffold = 300 })
		w.run(s, c[2])
		if way == "remove" then
			game.handle(s, E.remove, { id = upper.id }, w)
		else
			game.handle(s, E.move, { id = upper.id, i = 3, p = { 60, 60 } }, w)
		end
		w.run(s, 100)
		eq(#w.sends, 0, way); truthy(w.byId(b.entity))
		-- one begun there now is wrong
		local c = w.add(85, 85, "C", w.now, { scaffold = 0 })
		w.run(s, 40)
		eq(w.sentIds(), tostring(c.entity), way)
	end
end)

test("patrol: a rebuild under the same id is found, and an id given again after a removal", function()
	local s, w = zones.newState(), townWorld()
	local b = w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 30)
	b.use, b.built, b.scaffold = "C", w.now, 300
	w.run(s, 30)
	eq(#w.sends, 1); eq(w.sends[1].e, b.entity)
	-- the same id within RESEND_AFTER of the send, another building
	w.add(70, 50, "I", w.now, { entity = b.entity, scaffold = 300 })
	w.run(s, 32)
	eq(#w.sends, 2); eq(w.sends[2].e, b.entity)
	eq(s.stats.sends.again, 0, "not a second send to one building")
	eq(next(s.pending), nil, "the list is empty again")
	-- rebuilt while a removal of it does not take: one entry, the new one's
	b = w.add(80, 50, "C", w.now, { scaffold = 300 }); b.stuck = true
	w.run(s, 40)
	eq(patrol.counts(s).pending, 1)
	b.built = w.now
	w.run(s, 60)
	eq(patrol.counts(s).pending, 1); truthy(s.pending[zones.sendKey(b.entity, b.built)])
end)

test("patrol: a start off the town's turn is found on the next look; the turn is learned again; timeBuilt 0 teaches nothing", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 0)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 30)
	eq(s.towns["7"].phase, nil, "only a 0: not known")
	truthy(s.towns["7"].seen)
	for _, off in ipairs({ 3000, 11000, 17400, 22000 }) do
		while w.now % patrol.CYCLE ~= off do w.run(s, 0.2) end
		local b = w.add(60, 50, "C", w.now, { scaffold = 0 })
		local good = w.add(40, 50, "R", w.now, { scaffold = 0 })
		w.run(s, 31)
		eq(w.sends[#w.sends].e, b.entity, "off by " .. off)
		eq(s.towns["7"].phase, off, "learned from the newest start")
		truthy(w.byId(good.entity))
	end
	eq(#w.sends, 4)
end)

test("patrol: at most WATCH_MAX a second; the rest, the unreadable and the refused go later; a removal that does not take slows down", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 400, 400)
	w.run(s, 10)
	for k = 1, 11 do w.add(10 * k, 100, "C", w.now, { scaffold = 0 }) end
	local hidden = w.add(10, 120, "C", w.now, { scaffold = 0 }); hidden.unreadable = true
	local noUse = w.add(20, 120, nil, w.now, { scaffold = 0 })
	w.run(s, 35)
	eq(#w.sends, 11)
	for _, r in ipairs(w.sends) do
		local n = 0
		for _, q in ipairs(w.sends) do
			if q.at >= r.at and q.at < r.at + 1000 then n = n + 1 end
		end
		truthy(n <= game.WATCH_MAX, n .. " sends in the second from " .. r.at)
	end
	eq(patrol.counts(s).pending, 2, "the unreadable ones wait")
	hidden.unreadable, noUse.use = nil, "I"
	w.run(s, patrol.SLOW_AFTER + 1)
	eq(#w.sends, 13)
	-- refused by the engine for a while
	w.refuse = true
	w.add(30, 130, "C", w.now, { scaffold = 0 })
	w.run(s, 35)
	eq(#w.sends, 13)
	w.refuse = nil
	w.run(s, patrol.SLOW_AFTER + 1)
	eq(#w.sends, 14)
	-- one that stays whatever is sent
	w.sends = {}
	w.add(40, 130, "C", w.now, { scaffold = 0 }).stuck = true
	w.run(s, 500)
	local n = #w.sends
	truthy(n >= 7 and n <= 9, "sends to it: " .. n)
	for k = 2, n do
		local gap = (w.sends[k].at - w.sends[k - 1].at) / 1000
		local want = k <= patrol.SENDS_FAST and game.RESEND_AFTER or patrol.SLOW_AFTER
		truthy(math.abs(gap - want) <= 1.3, "gap " .. k .. ": " .. gap)
	end
	eq(patrol.counts(s).pending, 1, "never given up"); eq(patrol.counts(s).slow, 1)
end)

test("patrol: what has become right while it waits is not sent: the zone gone, moved, another over it", function()
	for _, way in ipairs({ "remove", "move", "over", "none" }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		local z = drawn(s, w, "R", 0, 0, 400, 400)
		w.run(s, 10)
		for k = 1, 12 do w.add(200 + 10 * k, 300, "C", w.now, { scaffold = 0 }) end
		while #w.sends == 0 do w.run(s, 0.2) end
		eq(#w.sends, game.WATCH_MAX)
		if way == "remove" then
			game.handle(s, E.remove, { id = z.id }, w)
		elseif way == "move" then
			game.handle(s, E.move, { id = z.id, i = 3, p = { 400, 100 } }, w)
			game.handle(s, E.move, { id = z.id, i = 4, p = { 0, 100 } }, w)
		elseif way == "over" then
			drawn(s, w, "C", 150, 250, 400, 400)
		end
		w.run(s, 60)
		eq(#w.sends, way == "none" and 12 or game.WATCH_MAX, way)
		eq(patrol.counts(s).pending, 0, way)
	end
end)

-- 19: the type of a zone changed after it was made
local function shapeOf(z)
	return game.encode({ z.kind, z.group, z.town, z.node, z.rev, z.radius, z.angle, zones.polysOf(z) })
end

test("game.setUse: the six changes, the shape and the rest the same, the buildings' reasons gone, a second change taken", function()
	for _, from in ipairs({ "R", "C", "I" }) do
		for _, to in ipairs({ "R", "C", "I" }) do
			local s, w = zones.newState(), townWorld()
			local z = drawn(s, w, from, 0, 0, 200, 200)
			z.parcels[1].rule, z.parcels[1].tie, z.group, z.town = "count", true, 4, 7
			local shape, rev, n = shapeOf(z), s.revision, #s.zones
			local last = game.handle(s, E.setUse, { id = z.id, use = to }, w)
			eq(last.ok, true); eq(last.id, z.id); eq(last.use, to)
			eq(z.parcels[1].use, to); eq(shapeOf(z), shape); eq(#s.zones, n)
			eq(last.same, from == to and true or nil)
			eq(s.revision, rev + (from == to and 0 or 1), "drawn again only for a change")
			eq(z.useSet, from ~= to and true or nil)
			eq(zones.summary(s)[1].useSet, z.useSet); eq(zones.summary(s)[1].uses[1], to)
			eq(z.parcels[1].rule, from == to and "count" or nil); eq(z.parcels[1].tie, from == to and true or nil)
			eq(game.encode(game.shapes(s)[1].color), game.encode(game.color(to)))
		end
	end
	-- twice in a row, and with an edit that was on its way
	local s, w = zones.newState(), townWorld()
	local z = drawn(s, w, "R", 0, 0, 200, 200)
	local rev = z.rev
	eq(game.handle(s, E.setUse, { id = z.id, use = "C" }, w).ok, true)
	eq(game.handle(s, E.setUse, { id = z.id, use = "I" }, w).ok, true)
	eq(game.handle(s, E.move, { id = z.id, i = 3, p = { 210, 210 }, rev = rev }, w).ok, true)
	eq(z.parcels[1].use, "I"); eq(z.useSet, true)
end)

test("game.setUse: an old zone of four parcels takes the type in all; only one that has it everywhere is left", function()
	local s, w = zones.newState(), townWorld()
	local z = drawn(s, w, "R", 0, 0, 200, 200)
	z.parcels = {}
	for k, u in ipairs({ "R", "C", "R", "I" }) do
		z.parcels[k] = { use = u, rule = "count", poly = box(k * 300, 0, k * 300 + 200, 200) }
	end
	local shape = shapeOf(z)
	eq(game.handle(s, E.setUse, { id = z.id, use = "R" }, w).same, nil)
	for k = 1, 4 do eq(z.parcels[k].use, "R"); eq(z.parcels[k].rule, nil) end
	eq(shapeOf(z), shape)
	eq(game.handle(s, E.setUse, { id = z.id, use = "R" }, w).same, true)
end)

test("game.setUse: refused with nothing changed: no such zone, a no building zone, N, a use not known, a broken zone", function()
	local s, w = zones.newState(), townWorld()
	local z = drawn(s, w, "R", 0, 0, 200, 200)
	local n = drawn(s, w, "N", 500, 0, 700, 200)
	local before, rev = game.encode(s.zones), s.revision
	for _, p in ipairs({
		{ { id = 99, use = "C" }, "no_zone" }, { { use = "C" }, "no_zone" }, { { id = {}, use = "C" }, "no_zone" },
		{ { id = n.id, use = "C" }, "bad_use" }, { { id = z.id, use = "N" }, "bad_use" },
		{ { id = z.id, use = "X" }, "bad_use" }, { { id = z.id }, "bad_use" }, { { id = z.id, use = userdata() }, "bad_use" },
	}) do
		local last = game.handle(s, E.setUse, p[1], w)
		eq(last.ok, false); eq(last.why, p[2])
		eq(game.encode(s.zones), before); eq(s.revision, rev)
	end
	z.parcels = nil
	eq(game.handle(s, E.setUse, { id = z.id, use = "C" }, w).why, "no_zone")
end)

test("patrol: a changed type leaves what was finished before, also under an overlapping zone; sites and new ones go by the new type", function()
	for _, again in ipairs({ false, true }) do
		for _, saved in ipairs({ false, true }) do
			local s, w = zones.newState(), townWorld()
			local old = w.add(50, 50, "R", 48000)
			-- of a third type, so that no building here is right for its sake
			local below = drawn(s, w, "I", 0, 0, 400, 400)
			local z = drawn(s, w, "R", 0, 0, 200, 200)
			w.run(s, 10)
			-- right under the type of its time, finished since
			local done = w.add(60, 50, "R", w.now, { scaffold = 200 })
			w.run(s, 30)
			eq(#w.sends, 0)
			local siteR = w.add(70, 50, "R", w.now, { scaffold = 200000 })
			local siteC = w.add(80, 50, "C", w.now, { scaffold = 200000 })
			game.handle(s, E.setUse, { id = z.id, use = "C" }, w)
			if saved then s = zones.load(s) end
			w.run(s, 40)
			eq(w.sentIds(), tostring(siteR.entity), "the site of the old type goes, that of the new stays")
			local lateR = w.add(90, 50, "R", w.now, { scaffold = 0 })
			local lateC = w.add(100, 50, "C", w.now, { scaffold = 0 })
			w.run(s, 40)
			eq(#w.sends, 2); eq(w.sends[2].e, lateR.entity)
			truthy(w.byId(old.entity) and w.byId(done.entity) and w.byId(siteC.entity) and w.byId(lateC.entity))
			if again then
				-- back: what was right as commercial and is finished stays
				w.gone(siteC)
				game.handle(s, E.setUse, { id = z.id, use = "R" }, w)
				if saved then s = zones.load(s) end
				w.run(s, 60)
				eq(#w.sends, 2); truthy(w.byId(lateC.entity))
				-- and the zone below, taken alone, does not hold it either
				game.handle(s, E.remove, { id = z.id }, w)
				w.run(s, 60)
				eq(#w.sends, 2); truthy(w.byId(lateC.entity))
			end
			eq(#below.parcels, 1)
		end
	end
end)

test("patrol: a wrong one that waited to go is right after the change and stays", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local z = drawn(s, w, "R", 0, 0, 400, 400)
	w.run(s, 10)
	for k = 1, 12 do w.add(200 + 10 * k, 300, "C", w.now, { scaffold = 0 }) end
	while #w.sends == 0 do w.run(s, 0.2) end
	eq(#w.sends, game.WATCH_MAX)
	game.handle(s, E.setUse, { id = z.id, use = "C" }, w)
	w.run(s, 60)
	eq(#w.sends, game.WATCH_MAX); eq(patrol.counts(s).pending, 0)
end)

test("patrol: a wrong one finished before any look at it goes, though the type changes first", function()
	for _, since in ipairs({ 0, 0.2, 1, 3 }) do
		local s, w = zones.newState(), townWorld()
		local old = w.add(50, 50, "R", 48000)
		local z = drawn(s, w, "R", 0, 0, 400, 400)
		w.run(s, 10)
		-- finished at once; neither type allows it
		local wrong = w.add(200, 300, "C", w.now, { scaffold = 0 })
		if since > 0 then w.run(s, since) end
		eq(#w.sends, 0, since .. " s: not seen yet")
		truthy(game.handle(s, E.setUse, { id = z.id, use = "I" }, w).ok)
		w.run(s, 60)
		eq(w.sentIds(), tostring(wrong.entity), since .. " s after it was finished")
		truthy(w.byId(old.entity))
	end
end)

------------------------------------------------------------------------
-- 20: "Replace now" (game.replace, patrol.replace)
------------------------------------------------------------------------

-- runs until n buildings were sent, half a minute at most
local function runUntil(s, w, n)
	for _ = 1, 150 do
		if #w.sends >= n then return end
		w.run(s, 0.2)
	end
	error("not sent: " .. n, 2)
end

-- a state as the game saves it: plain values only, copied
local function savedCopy(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, x in pairs(v) do out[k] = savedCopy(x) end
	return out
end

-- what the press must not touch: everything but the answer and its counts
local function sameBut(a, b, skip)
	for k, v in pairs(a) do if not skip[k] then eq(game.encode({ v }), game.encode({ b[k] }), "state." .. k) end end
	for k in pairs(b) do if not skip[k] then truthy(a[k] ~= nil, "a new state." .. k) end end
end

test("replace: the finished wrong ones of the pressed zone go, and only they (G1)", function()
	for _, pair in ipairs({ { "R", "C" }, { "R", "I" }, { "C", "R" }, { "C", "I" }, { "I", "R" }, { "I", "C" } }) do
		local from, to = pair[1], pair[2]
		local s, w = zones.newState(), townWorld()
		local wrong = { w.add(50, 50, from, 48000), w.add(150, 60, from, 48000) }
		local right = w.add(100, 100, to, 48000)
		-- in the circle around the zone, not in the zone
		local corner = w.add(205, 100, from, 48000)
		local other = w.add(1050, 50, to, 48000)
		local z = drawn(s, w, from, 0, 0, 200, 200)
		drawn(s, w, from, 1000, 0, 1200, 200)
		truthy(game.handle(s, E.setUse, { id = z.id, use = to }, w).ok)
		w.run(s, 60)
		eq(#w.sends, 0, "not pressed: all stay (G2)")
		local rev, revision = z.rev, s.revision
		local last = game.handle(s, E.replace, { id = z.id, seq = 9 }, w)
		eq(last.ok, true); eq(last.op, "replace"); eq(last.id, z.id); eq(last.seq, 9)
		eq(last.count, 2); eq(last.kept, 0); eq(last.unread, 0)
		eq(s.last, last); eq(z.rev, rev); eq(s.revision, revision)
		w.run(s, 60)
		eq(w.sentIds(), wrong[1].entity .. "," .. wrong[2].entity, from .. " to " .. to)
		truthy(w.byId(right.entity) and w.byId(corner.entity) and w.byId(other.entity))
		eq(patrol.counts(s).pending, 0)
	end
end)

test("replace: the wrong ones of the zone next door, in the circle around the pressed one, are neither taken nor counted (G1)", function()
	local s, w = zones.newState(), townWorld()
	local own = w.add(50, 50, "R", 48000)
	-- no type allows these: only the zone they stand in keeps them out
	local next1 = w.add(210, 100, "R", 48000)
	local next2 = w.add(220, 100, "R", 48000); next2.blocked = true
	local next3 = w.add(230, 100, nil, 48000)
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	drawn(s, w, "I", 200, 0, 400, 200)
	local last = game.handle(s, E.replace, { id = z.id }, w)
	eq(last.count, 1); eq(last.kept, 0); eq(last.unread, 0)
	eq(patrol.counts(s).pending, 1)
	w.run(s, 30)
	eq(w.sentIds(), tostring(own.entity))
	for _, b in ipairs({ next1, next2, next3 }) do truthy(w.byId(b.entity)) end
end)

test("replace: where two zones overlap, what either allows stays; pressed in the older or the newer (G3)", function()
	for _, press in ipairs({ "older", "newer" }) do
		local s, w = zones.newState(), townWorld()
		local r = w.add(150, 50, "R", 48000)
		local c = w.add(160, 50, "C", 48000)
		local i = w.add(170, 50, "I", 48000)
		local a = drawn(s, w, "R", 0, 0, 200, 200)
		local b = drawn(s, w, "C", 100, 0, 300, 200)
		eq(game.handle(s, E.replace, { id = (press == "older" and a or b).id }, w).count, 1, press)
		w.run(s, 30)
		eq(w.sentIds(), tostring(i.entity), press)
		truthy(w.byId(r.entity) and w.byId(c.entity))
	end
end)

test("replace: a finished one under a no-building zone is not taken (G3)", function()
	local s, w = zones.newState(), townWorld()
	local under = w.add(150, 50, "R", 48000)
	local free = w.add(50, 50, "R", 48000)
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	eq(game.handle(s, E.addDrawn, { use = "N", poly = box(100, 0, 300, 200) }, w).ok, true)
	local last = game.handle(s, E.replace, { id = z.id }, w)
	eq(last.count, 1); eq(last.kept, 0); eq(last.unread, 0)
	w.run(s, 30)
	eq(w.sentIds(), tostring(free.entity))
	truthy(w.byId(under.entity))
end)

test("replace: preserved, unreadable and unknown ones are not taken but counted (G3b)", function()
	local s, w = zones.newState(), townWorld()
	local kept = w.add(50, 50, "R", 48000); kept.blocked = true
	local fits = w.add(60, 50, "C", 48000); fits.blocked = true
	local unknown = w.add(70, 50, nil, 48000)
	local outside = w.add(210, 100, nil, 48000)
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	w.run(s, 10)
	local unread = w.add(80, 50, "R", 48000); unread.unreadable = true
	local site = w.add(90, 50, "R", w.now); site.blocked = true
	local last = game.handle(s, E.replace, { id = z.id }, w)
	eq(last.count, 1, "the site"); eq(last.kept, 1); eq(last.unread, 2)
	w.run(s, 60)
	eq(w.sentIds(), tostring(site.entity))
	for _, b in ipairs({ kept, fits, unknown, outside, unread }) do truthy(w.byId(b.entity)) end
end)

test("replace: the press alone looks at the preserved mark; one given later does not hold (G3b, G9)", function()
	local s, w = zones.newState(), townWorld()
	local list = {}
	for k = 1, 10 do list[k] = w.add(10 * k, 50, "R", 48000) end
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	w.add(150, 150, "R", w.now)
	w.run(s, 60)
	eq(w.n.blocked, 0, "not asked while nobody presses")
	eq(game.handle(s, E.replace, { id = z.id }, w).count, 10)
	for _, b in ipairs(list) do b.blocked = true end
	-- still going, so still counted
	local again = game.handle(s, E.replace, { id = z.id }, w)
	eq(again.count, 10); eq(again.kept, 0)
	local asked = w.n.blocked
	w.run(s, 30)
	eq(w.n.blocked, asked)
	eq(#w.sends, 11)
end)

test("replace: pressed, then a no-building zone on top and the type back: those on the list still go (G3b)", function()
	local s, w = zones.newState(), townWorld()
	local b = w.add(50, 50, "R", 48000)
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	eq(game.handle(s, E.replace, { id = z.id }, w).count, 1)
	eq(game.handle(s, E.addDrawn, { use = "N", poly = box(0, 0, 100, 100) }, w).ok, true)
	eq(game.handle(s, E.setUse, { id = z.id, use = "R" }, w).ok, true)
	w.run(s, 30)
	eq(w.sentIds(), tostring(b.entity))
end)

test("replace: pressed in both overlapping zones, the first removed: the rest stay until pressed again (G3b)", function()
	local s, w = zones.newState(), townWorld()
	for k = 1, 10 do w.add(100 + 5 * k, 50, "I", 48000) end
	local a = drawn(s, w, "R", 0, 0, 200, 200)
	local b = drawn(s, w, "C", 100, 0, 300, 200)
	game.handle(s, E.replace, { id = a.id }, w)
	eq(game.handle(s, E.replace, { id = b.id }, w).count, 10)
	eq(patrol.counts(s).pending, 10)
	runUntil(s, w, 1)
	local n = #w.sends
	game.handle(s, E.remove, { id = a.id }, w)
	w.run(s, 30)
	eq(#w.sends, n)
	eq(game.handle(s, E.replace, { id = b.id }, w).count, 10 - n)
	w.run(s, 30)
	eq(#w.sends, 10)
end)

test("replace: the type back, a point moved off or the zone removed let the rest stay; another wrong type goes on (G4)", function()
	for _, way in ipairs({ "back", "move", "remove", "other" }) do
		local s, w = zones.newState(), townWorld()
		for k = 1, 12 do w.add(150 + 2 * k, 190, "R", 48000) end
		local z = drawn(s, w, "C", 0, 0, 200, 200)
		eq(game.handle(s, E.replace, { id = z.id }, w).count, 12)
		runUntil(s, w, 1)
		local n = #w.sends
		truthy(n < 12)
		local last
		if way == "back" then last = game.handle(s, E.setUse, { id = z.id, use = "R" }, w)
		elseif way == "other" then last = game.handle(s, E.setUse, { id = z.id, use = "I" }, w)
		elseif way == "move" then last = game.handle(s, E.move, { id = z.id, i = 3, p = { 120, 120 } }, w)
		else last = game.handle(s, E.remove, { id = z.id }, w) end
		eq(last.ok, true, way)
		w.run(s, 60)
		eq(#w.sends, way == "other" and 12 or n, way)
		eq(patrol.counts(s).pending, 0, way)
	end
end)

test("replace: nothing goes while the time stands; then four a second at most, 300 all go, twice pressed is once listed (G5)", function()
	local s, w = zones.newState(), townWorld()
	for k = 0, 299 do w.add(5 + 9 * (k % 20), 5 + 9 * math.floor(k / 20), "R", 48000) end
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	w.run(s, 10)
	eq(game.handle(s, E.replace, { id = z.id }, w).count, 300)
	eq(game.handle(s, E.replace, { id = z.id }, w).count, 300)
	eq(patrol.counts(s).pending, 300)
	for _ = 1, 50 do game.update(s, 0, w) end
	eq(#w.sends, 0)
	w.run(s, 100)
	eq(#w.sends, 300); eq(patrol.counts(s).pending, 0)
	local per = {}
	for _, r in ipairs(w.sends) do
		local k = math.floor((r.at - T0) / 1000 + 0.5)
		per[k] = (per[k] or 0) + 1
	end
	for k, n in pairs(per) do truthy(n <= game.WATCH_MAX, n .. " at second " .. k) end
end)

test("replace: saved and loaded part way it goes on, with no new key in the save (G6)", function()
	local s, w = zones.newState(), townWorld()
	for k = 1, 12 do w.add(10 * k, 50, "R", 48000) end
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	-- an entry of the patrol's own, to compare the form with
	local late = w.add(150, 150, "R", w.now)
	w.run(s, 0.4)
	local before = savedCopy(s)
	game.handle(s, E.replace, { id = z.id }, w)
	sameBut(before, s, { last = true, pending = true })
	local known = { e = true, built = true, x = true, y = true, use = true, go = true, was = true, seen = true,
		sends = true, tries = true, next = true, since = true }
	for _, it in pairs(s.pending) do for k in pairs(it) do truthy(known[k], "pending." .. k) end end
	runUntil(s, w, 3)
	s = zones.load(savedCopy(s))
	w.run(s, 60)
	eq(#w.sends, 13); eq(patrol.counts(s).pending, 0)
	truthy(not w.byId(late.entity))
	-- a state from before the button, with and without buildings waiting
	for _, waiting in ipairs({ false, true }) do
		local o, v = zones.newState(), townWorld()
		drawn(o, v, "R", 0, 0, 200, 200)
		if waiting then
			v.add(50, 50, "C", v.now); v.refuse = true
			v.run(o, 3)
			truthy(patrol.counts(o).pending > 0)
		end
		local old = savedCopy(o)
		local l = zones.load(savedCopy(o))
		eq(l.version, old.version)
		eq(game.encode(l.zones), game.encode(old.zones)); eq(game.encode(l.pending), game.encode(old.pending))
	end
end)

test("replace: a no-building zone, a missing id, a broken param or list are refused and change nothing (G7, G8)", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	w.add(450, 50, "R", 48000)
	local z = drawn(s, w, "C", 0, 0, 200, 200)
	local n = game.handle(s, E.addDrawn, { use = "N", poly = box(400, 0, 600, 200) }, w)
	local before = savedCopy(s)
	local skip = { last = true, stats = true }
	for _, c in ipairs({ { { id = n.id }, "bad_use" }, { { id = 99 }, "no_zone" }, { {}, "no_zone" }, { { id = {} }, "no_zone" },
		{ { id = "x" }, "no_zone" }, { false, "no_zone" }, { { id = z.id }, "unreadable" } }) do
		if c[2] == "unreadable" then w.inCircle = function() return {}, false end end
		local last = game.handle(s, E.replace, c[1], w)
		eq(last.ok, false); eq(last.why, c[2])
		sameBut(before, s, skip)
	end
	local v = savedCopy(s)
	zones.find(v, z.id).parcels = {}
	eq(game.handle(v, E.replace, { id = z.id }, w).why, "no_zone")
end)

test("replace: the read-out tells how many wait by zone, and the last answer (20.2 12)", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000); w.add(60, 50, "R", 48000)
	w.add(1050, 50, "R", 48000)
	local a = drawn(s, w, "C", 0, 0, 200, 200)
	local b = drawn(s, w, "C", 1000, 0, 1200, 200)
	eq(#game.watchView(s).waiting, 0)
	game.handle(s, E.replace, { id = b.id }, w)
	game.handle(s, E.replace, { id = a.id }, w)
	local v = game.dumpView(s)
	eq(game.encode(v.watch.waiting), game.encode({ { zone = a.id, n = 2 }, { zone = b.id, n = 1 } }))
	eq(v.last.op, "replace"); eq(v.last.count, 2)
end)

test("patrol: sites there when a zone is drawn, moved or migrated go, also begun before the last look", function()
	for _, way in ipairs({ "draw", "move", "migrate", "old" }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		w.add(5050, 50, "R", 48000)
		drawn(s, w, "R", 5000, 0, 5200, 200)
		w.run(s, 30)
		-- a site that a look has passed already: begun well before the zone
		local b = w.add(60, 50, "C", w.now - 8000, { scaffold = 14000 })
		local fine = w.add(70, 50, "C", w.now - 20000, { scaffold = 0 })
		if way == "draw" then
			drawn(s, w, "R", 0, 0, 200, 200)
		elseif way == "move" then
			local z = drawn(s, w, "R", 0, 0, 55, 200)
			w.run(s, 0.2)
			eq(#w.sends, 0)
			game.handle(s, E.move, { id = z.id, i = 2, p = { 100, 0 } }, w)
			game.handle(s, E.move, { id = z.id, i = 3, p = { 100, 200 } }, w)
		elseif way == "migrate" then
			game.handle(s, E.migrate, { answer = "add", zones = { { kind = "auto", use = "R", poly = box(0, 0, 200, 200) } } }, w)
		else
			-- a save of the version before: no time on the zones, the old keys
			local z = drawn(s, w, "R", 0, 0, 200, 200)
			for _, q in ipairs(s.zones) do q.since, q.towns, q.recollect = nil, nil, nil end
			s.towns, s.pending, s.fresh, s.nextTowns, s.nextCollect = nil, nil, nil, nil, nil
			s.sent = { [tostring(b.entity)] = s.t }
			s.sentOnce = { [tostring(b.entity)] = { t = s.t, x = 60, y = 50 } }
			s = zones.load(copyOf(s))
			eq(next(s.sent), nil, "the old keys dropped"); eq(next(s.sentOnce), nil)
			w.run(s, 0.2)
			truthy(s.zones[1].since == s.zones[2].since and s.zones[1].since == w.now, "one time for all")
			truthy(z)
		end
		w.run(s, 3)
		eq(w.sentIds(), tostring(b.entity), way)
		w.run(s, 60)
		eq(#w.sends, 1, way); truthy(w.byId(fine.entity), way)
	end
end)

test("patrol: 500 migrated zones are gone through within 6 s, not in one update", function()
	local s, w = zones.newState(), townWorld()
	local list, sites = {}, {}
	for k = 0, 499 do
		local x, y = 300 * (k % 25), 300 * math.floor(k / 25)
		list[#list + 1] = { kind = "auto", use = "R", poly = box(x, y, x + 100, y + 100) }
		if k % 50 == 0 then sites[#sites + 1] = w.add(x + 50, y + 50, "C", w.now - 1000, { scaffold = 30000 }) end
	end
	w.run(s, 1)
	game.handle(s, E.migrate, { answer = "add", zones = list }, w)
	eq(#s.zones, 500)
	local most = 0
	for _ = 1, 30 do
		local before = w.n.circles
		w.run(s, 0.2)
		most = math.max(most, w.n.circles - before)
	end
	eq(#s.fresh, 0, "all looked at in 6 s")
	truthy(most <= 2 * 25, "circles in one update: " .. most)
	w.run(s, 5)
	eq(#w.sends, #sites)
end)

test("patrol: a town no zone has is not read; one that grows into a zone is found and cleared; a removed zone lets it go", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000, { town = 7 })
	for k = 1, 30 do w.add(5000 + k, 5000, "R", 48000, { town = 8 }) end
	drawn(s, w, "R", 0, 0, 200, 200)
	local z = drawn(s, w, "R", 3000, 0, 3200, 200)
	w.run(s, 60)
	for _, r in ipairs(w.scanLog) do eq(r.town, 7) end
	eq(s.towns["8"], nil)
	-- town 8 reaches the second zone
	local b = w.add(3050, 50, "C", w.now, { town = 8, scaffold = 500 })
	local good = w.add(3060, 50, "R", w.now, { town = 8, scaffold = 500 })
	w.run(s, 5 * 2 + 7)
	eq(w.sentIds(), tostring(b.entity)); truthy(w.byId(good.entity))
	truthy(s.towns["8"])
	-- its only building in the zone gone: the town stays with the zone
	w.gone(good)
	w.run(s, 60)
	truthy(s.towns["8"], "gone only by an edit or a removal")
	game.handle(s, E.remove, { id = z.id }, w)
	w.run(s, 7)
	eq(s.towns["8"], nil); truthy(s.towns["7"])
	w.scanLog = {}
	w.run(s, 30)
	for _, r in ipairs(w.scanLog) do eq(r.town, 7) end
end)

test("patrol: the save, other Lua states in turn, a pause and another game: no error, no second send, nothing old removed", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local old = w.add(55, 50, "C", 90000, { scaffold = 0 })
	drawn(s, w, "R", 0, 0, 200, 200)
	local mines, k = {}, 0
	local was = game.mine
	for i = 1, 5 do mines[i] = game.newMine() end
	local function turn(st)
		k = k + 1
		game.mine = mines[k % 5 + 1]
		return zones.load(copyOf(st))
	end
	local ok, err = pcall(function()
		s = w.run(s, 10, turn)
		for i = 1, 6 do w.add(60 + i, 50, "C", w.now, { scaffold = 300 }).stuck = i == 1 end
		s = w.run(s, 29, turn)
		local per = {}
		for i, r in ipairs(w.sends) do
			if per[r.e] then truthy(r.at - per[r.e] >= game.RESEND_AFTER * 1000 - 1, "send " .. i .. " too soon") end
			per[r.e] = r.at
		end
		local n = 0
		for _ in pairs(per) do n = n + 1 end
		eq(n, 6); truthy(w.byId(old.entity))
		-- paused: nothing read, nothing sent, whatever is drawn
		drawn(s, w, "I", 300, 300, 400, 400)
		local reads, sends = w.n.circles + w.n.scans + w.n.map, #w.sends
		for _ = 1, 50 do s = turn(s); game.update(s, 0, w) end
		eq(w.n.circles + w.n.scans + w.n.map, reads); eq(#w.sends, sends)
		-- another game in the same Lua states, its time behind this one's
		local s2, w2 = zones.newState(), townWorld()
		w2.now = 30000
		w2.add(50, 50, "R", 24000)
		drawn(s2, w2, "R", 0, 0, 200, 200)
		w2.run(s2, 5)
		local c = w2.add(60, 50, "C", w2.now, { scaffold = 300 })
		s2 = w2.run(s2, 31, turn)
		eq(w2.sentIds(), tostring(c.entity))
	end)
	game.mine = was
	if not ok then error(err, 0) end
end)

test("patrol: broken parts of a saved state are put right on load or in use", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 10)
	s.towns, s.pending, s.fresh = "x", 5, false
	s.nextTowns, s.nextCollect, s.watchMode, s.watchRun = "a", {}, "nonsense", 3
	s.zones[1].since, s.zones[1].towns = "y", 9
	s = zones.load(copyOf(s))
	w.run(s, 10)
	local b = w.add(60, 50, "C", w.now, { scaffold = 0 })
	w.run(s, 40)
	eq(w.sentIds(), tostring(b.entity))
	-- a list item, a town and a queue entry that are not what is written
	s.pending = { a = 1, b = { e = "q" } }; s.towns["7"] = 4; s.fresh = { "z", 99 }
	w.run(s, 40)
	eq(next(s.pending), nil)
	-- a time ahead of the game's does not stop the looks
	s.towns["7"].seen, s.towns["7"].next = w.now + 1e9, w.now + 1e9
	b = w.add(60, 50, "C", w.now, { scaffold = 0 })
	w.run(s, 40)
	eq(#w.sends, 2)
end)

test("patrol: back to the circles while the time, the map or every timeBuilt cannot be read, and to the towns again, nothing missed", function()
	local breaks = {
		no_time = function(w, on) if on then w.realClock = w.clock; w.clock = function() return nil end else w.clock = w.realClock end end,
		no_map = function(w, on) if on then w.realMap = w.townMap; w.townMap = function() return nil end else w.townMap = w.realMap end end,
		empty_map = function(w, on) if on then w.realMap = w.townMap; w.townMap = function() return {}, 0 end else w.townMap = w.realMap end end,
		no_built = function(w, on) w.noBuilt = on end,
	}
	for why, set in pairs(breaks) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		drawn(s, w, "R", 0, 0, 200, 200)
		w.run(s, 30)
		eq(patrol.mode(s), "town", why)
		set(w, true)
		-- finished before the look that fails
		local first = w.add(65, 50, "C", w.now, { scaffold = 0 })
		w.run(s, 26)
		eq(patrol.mode(s), "circle", why)
		eq(s.watchRun.why, why == "empty_map" and "no_map" or why)
		-- the circles see a site, as before
		local site = w.add(60, 50, "C", w.now, { scaffold = 9000 })
		w.run(s, 4)
		eq(w.sentIds(), tostring(site.entity), why)
		-- and miss one that is finished between two looks
		local quick = w.add(70, 50, "C", w.now + 200, { scaffold = 0 })
		w.run(s, 10)
		eq(#w.sends, 1, why)
		set(w, false)
		w.run(s, patrol.RETRY + 31)
		eq(patrol.mode(s), "town", why)
		eq(#w.sends, 3, why); truthy(not w.byId(first.entity) and not w.byId(quick.entity), why)
		-- a 0 is a time read: no reason to leave the towns
		for _, b in ipairs(w.buildings) do b.built = 0 end
		w.run(s, 60)
		eq(patrol.mode(s), "town", why)
	end
	-- a town of a building that cannot be read: the circles too
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	w.townsIn = function() return {}, 3, 0 end
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 5)
	eq(patrol.mode(s), "circle"); eq(s.watchRun.why, "no_town")
	-- a world without the reads of the towns
	s, w = zones.newState(), townWorld()
	w.townMap = nil
	drawn(s, w, "R", 0, 0, 200, 200)
	w.add(60, 50, "C", w.now, { scaffold = 9000 })
	w.run(s, 3)
	eq(patrol.mode(s), "circle"); eq(#w.sends, 1)
end)

test("patrol: three times the zones over the same towns read no more a second", function()
	local got = {}
	for _, layers in ipairs({ 1, 3 }) do
		local s, w = zones.newState(), townWorld()
		for k = 0, 29 do
			for t = 1, 4 do w.add(300 * k + 10 * t, 50, "R", 48000 + 800 * t, { town = t }) end
		end
		for _ = 1, layers do
			for k = 0, 29 do drawn(s, w, "R", 300 * k, 0, 300 * k + 100, 100) end
		end
		w.run(s, 60)
		w.n = { map = 0, scans = 0, scanned = 0, reads = 0, circles = 0, listed = 0 }
		w.run(s, 5 * 90)
		got[#got + 1] = w.n
	end
	for k, v in pairs(got[1]) do eq(got[2][k], v, k) end
	truthy(got[1].scans > 0 and got[1].circles > 0)
end)

test("patrol: a finished wrong use in a town not yet known to the zone goes when the zone is edited or another over it goes", function()
	for _, way in ipairs({ "move", "remove", "add" }) do
		local s, w = zones.newState(), townWorld()
		local z = drawn(s, w, "R", 3000, 0, 3200, 200)
		local upper = way == "remove" and drawn(s, w, "R", 3100, 100, 3300, 300) or nil
		w.run(s, 30)
		-- the town grows in and the building is finished before the zone's
		-- towns are collected again
		s.nextCollect = s.t + 1000
		local b = w.add(3050, 50, "C", w.now, { scaffold = 200 })
		local good = w.add(3060, 50, "R", w.now, { scaffold = 200 })
		w.run(s, 1)
		eq(#w.sends, 0)
		if way == "move" then
			game.handle(s, E.move, { id = z.id, i = 3, p = { 3210, 200 } }, w)
		elseif way == "remove" then
			game.handle(s, E.remove, { id = upper.id }, w)
		else
			-- a newer zone of the same use on top: the building is from before it
			drawn(s, w, "R", 3000, 0, 3100, 100)
		end
		eq(#w.sends, 0, way .. ": never sent from an event")
		w.run(s, 40)
		eq(w.sentIds(), tostring(b.entity), way); truthy(w.byId(good.entity))
	end
end)

test("patrol: a site finished before any look goes though a zone over it is edited right after", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	local upper = drawn(s, w, "R", 100, 100, 300, 300)
	w.run(s, 30)
	while w.now % patrol.CYCLE ~= 9000 do w.run(s, 0.2) end
	local b = w.add(150, 150, "C", w.now, { scaffold = 7000 })
	w.run(s, 7.2)
	eq(#w.sends, 0, "no look yet")
	game.handle(s, E.move, { id = upper.id, i = 1, p = { 90, 90 } }, w)
	w.run(s, 3)
	eq(w.sentIds(), tostring(b.entity))
end)

test("patrol: a zone removed and drawn again does not take what was finished before the new one", function()
	-- all while paused: an N zone, a building finished in it, the N zone
	-- gone, a zone of another use (or an N zone) on the same place
	for _, use in ipairs({ "R", "N" }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		w.run(s, 1)
		local n = drawn(s, w, "N", 0, 0, 200, 200)
		w.run(s, 6)
		local b = w.add(60, 50, "C", w.now, { scaffold = 200 })
		w.run(s, 0.4)
		eq(#w.sends, 0, "no look yet")
		game.handle(s, E.remove, { id = n.id }, w)
		drawn(s, w, use, 0, 0, 200, 200)
		w.run(s, 100)
		eq(#w.sends, 0, use); truthy(w.byId(b.entity))
		eq(next(s.pending), nil)
	end
	-- one whose removal does not take, tried only every two minutes by now
	for _, way in ipairs({ "remove", "move" }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		local z = drawn(s, w, "R", 0, 0, 200, 200)
		w.run(s, 6)
		local b = w.add(150, 150, "C", w.now, { scaffold = 0 }); b.stuck = true
		w.run(s, 100)
		eq(patrol.counts(s).slow, 1)
		b.stuck = nil
		local sent = #w.sends
		if way == "remove" then
			game.handle(s, E.remove, { id = z.id }, w)
		else
			game.handle(s, E.move, { id = z.id, i = 3, p = { 100, 100 } }, w)
		end
		eq(patrol.counts(s).pending, 0, way .. ": off the list at once, not when it is due")
		w.run(s, 1)
		drawn(s, w, "R", 120, 120, 200, 200)
		w.run(s, 200)
		eq(#w.sends, sent, way); truthy(w.byId(b.entity))
	end
end)

test("patrol: when the zone that let a building go is gone, the next one under it decides by its time before", function()
	-- lower, building, upper: the lower one's time is before the building;
	-- building between the two: lower gone, the upper came after it
	for _, c in ipairs({ { "upper", true }, { "lower", false } }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		local lower = drawn(s, w, "R", 0, 0, 200, 200)
		w.run(s, 6)
		local upper = c[1] == "upper" and drawn(s, w, "I", 0, 0, 200, 200) or nil
		w.run(s, 6)
		local b = w.add(60, 60, "C", w.now, { scaffold = 0 })
		w.run(s, 1)
		eq(#w.sends, 0)
		if not upper then upper = drawn(s, w, "I", 0, 0, 200, 200) end
		eq(patrol.counts(s).pending, c[1] == "lower" and 1 or 0)
		game.handle(s, E.remove, { id = c[1] == "upper" and upper.id or lower.id }, w)
		eq(patrol.counts(s).pending, c[2] and 1 or 0, c[1])
		w.run(s, 100)
		eq(w.sentIds(), c[2] and tostring(b.entity) or "", c[1])
	end
	-- the one that let it go moved off it, not gone
	do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		local lower = drawn(s, w, "R", 0, 0, 200, 200)
		w.run(s, 6)
		local b = w.add(150, 150, "C", w.now, { scaffold = 0 })
		w.run(s, 1)
		drawn(s, w, "I", 0, 0, 200, 200)
		eq(patrol.counts(s).pending, 1)
		game.handle(s, E.move, { id = lower.id, i = 3, p = { 100, 100 } }, w)
		eq(patrol.counts(s).pending, 0)
		w.run(s, 100)
		eq(#w.sends, 0); truthy(w.byId(b.entity))
	end
	-- still being built when its zone goes: any zone there may take it
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local lower = drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 6)
	local b = w.add(60, 60, "C", w.now, { scaffold = 9000 })
	w.run(s, 1)
	drawn(s, w, "I", 0, 0, 200, 200)
	game.handle(s, E.remove, { id = lower.id }, w)
	w.run(s, 2)
	eq(w.sentIds(), tostring(b.entity))
end)

test("patrol: a building that cannot be read while its zone is edited is judged by the zones as they were", function()
	-- way, what stands there, goes. "right": right in the upper zone that
	-- goes; "outside": beside the zone until it is moved over it
	for _, c in ipairs({ { "move", true }, { "remove", true }, { "add", true }, { "gone", false },
		{ "right", false }, { "outside", false } }) do
		local way = c[1]
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		local z = drawn(s, w, "R", 0, 0, 200, 200)
		local upper = (way == "remove" or way == "right") and drawn(s, w, way == "right" and "C" or "R", 100, 100, 300, 300) or nil
		w.run(s, 6)
		local x = way == "outside" and 205 or 150
		local b = w.add(x, way == "outside" and 100 or 150, "C", w.now, { scaffold = 0 }); b.unreadable = true
		w.run(s, 1)
		if way == "move" then
			game.handle(s, E.move, { id = z.id, i = 3, p = { 210, 210 } }, w)
		elseif way == "outside" then
			for i, p in ipairs({ { 0, 0 }, { 260, 0 }, { 260, 200 } }) do
				if i > 1 then game.handle(s, E.move, { id = z.id, i = i, p = p }, w) end
			end
		elseif upper then
			game.handle(s, E.remove, { id = upper.id }, w)
		elseif way == "add" then
			drawn(s, w, "R", 100, 100, 300, 300)
		else
			game.handle(s, E.remove, { id = z.id }, w)
			drawn(s, w, "R", 0, 0, 200, 200)
		end
		w.run(s, 5)
		eq(#w.sends, 0, way)
		s = zones.load(copyOf(s))
		b.unreadable = nil
		w.run(s, 100)
		eq(w.sentIds(), c[2] and tostring(b.entity) or "", way)
		eq(next(s.pending), nil, way)
	end
	-- known to go already, unreadable while its zone goes: not another
	-- zone's either
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local z = drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 6)
	local b = w.add(60, 60, "C", w.now, { scaffold = 0 }); b.stuck = true
	w.run(s, 40)
	local sent = #w.sends
	b.unreadable = true
	drawn(s, w, "I", 0, 0, 200, 200)
	game.handle(s, E.remove, { id = z.id }, w)
	b.unreadable, b.stuck = nil, nil
	w.run(s, 200)
	eq(#w.sends, sent); eq(next(s.pending), nil)
	-- but the one's under it, whose time was before the building too
	s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	local upper = drawn(s, w, "I", 0, 0, 200, 200)
	w.run(s, 6)
	b = w.add(60, 60, "C", w.now, { scaffold = 0 }); b.stuck = true
	w.run(s, 40)
	sent = #w.sends
	truthy(sent > 0)
	b.unreadable = true
	game.handle(s, E.remove, { id = upper.id }, w)
	b.unreadable, b.stuck = nil, nil
	w.run(s, 200)
	eq(#w.sends, sent + 1); eq(next(s.pending), nil)
end)

test("judge.locate: the time is the newest auto zone's, among N zones the earliest one's", function()
	local function auto(id, since) return { id = id, kind = "auto", since = since, parcels = { { use = "R", poly = box(0, 0, 100, 100) } } } end
	local function n(id, since) return { id = id, kind = "N", since = since, poly = box(0, 0, 100, 100) } end
	local at = judge.locate({ auto(1, 1000), auto(2, 5000) }, 50, 50)
	eq(at.since, 5000); eq(at.holder, 2)
	at = judge.locate({ auto(1, 5000), auto(2, nil) }, 50, 50)
	eq(at.since, nil, "not the one's under it"); eq(at.holder, 2)
	for _, list in ipairs({ { n(3, 1000), n(4, 5000) }, { n(4, 5000), n(3, 1000) }, { n(5, nil), n(3, 1000), auto(1, 10) } }) do
		at = judge.locate(list, 50, 50)
		eq(at.since, 1000); eq(at.holder, 3)
	end
	at = judge.locate({ n(5, nil) }, 50, 50)
	eq(at.since, nil); eq(at.holder, 5)
end)

test("patrol: a right building stays when a zone of another use is drawn over it later", function()
	-- before the town's look at the building, and long after it
	for _, c in ipairs({ { "C", 1 }, { "N", 1 }, { "C", 60 }, { "N", 60 } }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		drawn(s, w, "R", 0, 0, 200, 200)
		w.run(s, 6)
		local b = w.add(60, 60, "R", w.now, { scaffold = 200 })
		w.run(s, c[2])
		drawn(s, w, c[1], 0, 0, 200, 200)
		w.run(s, 100)
		eq(#w.sends, 0, c[1]); truthy(w.byId(b.entity))
	end
end)

test("patrol: a switch between the circles and the towns sends nothing twice within RESEND_AFTER, and no more than WATCH_MAX a second", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 400, 400)
	w.run(s, 30)
	local function check(what)
		for i, r in ipairs(w.sends) do
			local n = 0
			for j, q in ipairs(w.sends) do
				if q.at >= r.at and q.at < r.at + 1000 then n = n + 1 end
				if j > i and q.e == r.e then
					truthy(q.at - r.at >= game.RESEND_AFTER * 1000 - 1, what .. ": " .. r.e .. " again after " .. (q.at - r.at))
				end
			end
			truthy(n <= game.WATCH_MAX, what .. ": " .. n .. " in a second")
		end
	end
	-- sent by the circles, then found by the towns' look
	game.handle(s, E.watch, { mode = "circle" }, w)
	w.run(s, 26)
	w.add(60, 60, "C", w.now, { scaffold = 30000 }).stuck = true
	w.run(s, 2)
	eq(#w.sends, 1)
	game.handle(s, E.watch, { mode = "auto" }, w)
	w.run(s, 7)
	eq(patrol.counts(s).pending, 1, "on the list within the ten seconds")
	w.run(s, 20)
	truthy(#w.sends >= 2)
	check("to the towns")
	-- some on the list, others seen by the circles, in the same second
	w.sends = {}
	for k = 1, 3 do w.add(100 + 10 * k, 60, "C", w.now, { scaffold = 0 }) end
	w.refuse = true
	w.run(s, 26)
	eq(patrol.counts(s).pending, 4)
	w.refuse = nil
	for k = 1, 9 do w.add(100 + 10 * k, 160, "C", w.now, { scaffold = 30000 }) end
	game.handle(s, E.watch, { mode = "circle" }, w)
	w.run(s, 12)
	truthy(#w.sends >= 12)
	check("to the circles")
end)

test("patrol: a town new to a zone is read from the oldest of its zones' times, also when another zone had it looked at already", function()
	for _, way in ipairs({ "together", "after" }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		drawn(s, w, "R", 0, 0, 200, 200)
		local far = drawn(s, w, "R", 3000, 0, 3200, 200)
		w.run(s, 10)
		s.nextCollect = s.t + 1000
		local b = w.add(3050, 50, "C", w.now, { town = 8, scaffold = 0 })
		w.add(4050, 50, "R", w.now, { town = 8, scaffold = 0 })
		w.run(s, 20)
		drawn(s, w, "R", 4000, 0, 4200, 200)
		if way == "together" then far.towns["8"] = true else w.run(s, 40); eq(#w.sends, 0) end
		s.nextCollect = 0
		w.run(s, 50)
		eq(w.sentIds(), tostring(b.entity), way)
	end
end)

test("patrol: a building begun in the step of a look and not yet in its list is found on the next", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 30)
	local map, hidden = w.townMap, nil
	w.townMap = function()
		if not hidden then
			local m, n = map()
			hidden = w.add(60, 60, "C", w.now - 100, { scaffold = 0 })
			return m, n
		end
		return map()
	end
	w.run(s, 60)
	eq(w.sentIds(), tostring(hidden.entity))
end)

test("patrol: one put on the list unread is let go by its zone when that is known later", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local z = drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 6)
	local b = w.add(60, 60, "C", w.now, { scaffold = 0 }); b.unreadable = true
	w.run(s, 31)
	local key = zones.sendKey(b.entity, b.built)
	truthy(s.pending[key]); eq(s.pending[key].go, nil)
	b.unreadable = nil
	-- a newer zone of the same use over it, before it is read again
	drawn(s, w, "R", 0, 0, 200, 200)
	eq(s.pending[key].go, z.id)
	w.run(s, 5)
	eq(w.sentIds(), tostring(b.entity))
end)

test("patrol: the zones that came during the circles are gone through in shares, not at once, when the towns are back", function()
	local s, w = zones.newState(), townWorld()
	local list = {}
	for k = 0, 199 do
		local x, y = 300 * (k % 20), 300 * math.floor(k / 20)
		list[#list + 1] = { kind = "auto", use = "R", poly = box(x, y, x + 100, y + 100) }
	end
	game.handle(s, E.watch, { mode = "circle" }, w)
	game.handle(s, E.migrate, { answer = "add", zones = list }, w)
	w.run(s, 20)
	eq(#s.fresh, 200)
	game.handle(s, E.watch, { mode = "auto" }, w)
	for _ = 1, 30 do
		local before = w.n.circles
		w.run(s, 0.2)
		truthy(w.n.circles - before <= 2 * 10 + 1, "circles in one update: " .. w.n.circles - before)
	end
	eq(#s.fresh, 0)
end)

test("patrol: a site that cannot be read when its zone is drawn goes once it can be, though finished by then", function()
	for _, use in ipairs({ "C", "R" }) do
		local s, w = zones.newState(), townWorld()
		w.add(50, 50, "R", 48000)
		w.run(s, 30)
		local b = w.add(60, 60, use, w.now - 5000, { scaffold = 7000 }); b.unreadable = true
		drawn(s, w, "R", 0, 0, 200, 200)
		w.run(s, 5)
		eq(patrol.counts(s).pending, 1); eq(#w.sends, 0)
		b.unreadable = nil
		w.run(s, 60)
		eq(w.sentIds(), use == "C" and tostring(b.entity) or ""); eq(next(s.pending), nil)
	end
end)

test("patrol: of a long list no more than PENDING_READS are read a second, few keep the zones as they were", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local z = drawn(s, w, "R", 0, 0, 400, 400)
	w.run(s, 6)
	for k = 1, 160 do w.add(k, 100, "C", w.now, { scaffold = 0 }).unreadable = true end
	w.run(s, 0.2)
	game.handle(s, E.move, { id = z.id, i = 3, p = { 410, 410 } }, w)
	eq(patrol.counts(s).pending, 160)
	local was = 0
	for _, it in pairs(s.pending) do if it.was then was = was + 1 end end
	eq(was, patrol.WAS_MAX)
	w.run(s, 1)
	for _ = 1, 10 do
		local before = w.n.reads
		w.run(s, 1)
		local n = w.n.reads - before
		-- the towns' look reads what is new to it only
		truthy(n > 0 and n <= 50, "read in a second: " .. n)
	end
end)

test("patrol: a town 150 m beside a zone is the zone's before its first building in it", function()
	local s, w = zones.newState(), townWorld()
	w.add(-150, 100, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 6)
	truthy(s.towns["7"])
	s.nextCollect = s.t + 1000
	local b = w.add(60, 60, "C", w.now, { scaffold = 0 })
	w.run(s, 31)
	eq(w.sentIds(), tostring(b.entity))
end)

test("patrol: what a new zone over it makes right is off the list at once, and stays off when that zone goes", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 6)
	local b = w.add(60, 60, "C", w.now, { scaffold = 0 }); b.stuck = true
	w.run(s, 100)
	eq(patrol.counts(s).slow, 1)
	local sent = #w.sends
	local upper = drawn(s, w, "C", 0, 0, 100, 100)
	eq(patrol.counts(s).pending, 0)
	game.handle(s, E.remove, { id = upper.id }, w)
	w.run(s, 200)
	eq(#w.sends, sent)
end)

test("patrol: one on the list unread beside a zone is not taken for the zone's when a point is moved over it", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local z = drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 6)
	local b = w.add(205, 50, "C", w.now, { scaffold = 0 }); b.unreadable = true
	w.run(s, 31)
	eq(patrol.counts(s).pending, 1)
	b.unreadable = nil
	game.handle(s, E.move, { id = z.id, i = 2, p = { 260, 0 } }, w)
	eq(patrol.counts(s).pending, 0)
	w.run(s, 100)
	eq(#w.sends, 0); truthy(w.byId(b.entity))
end)

test("patrol: a town that joins a zone late is not read whole, only what is in the zone", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	drawn(s, w, "R", 3000, 0, 3200, 200)
	w.run(s, 10)
	s.nextCollect = s.t + 1000
	local b = w.add(3050, 50, "C", w.now, { town = 8, scaffold = 0 })
	for k = 1, 300 do w.add(5000 + k, 50, "R", w.now, { town = 8, scaffold = 0 }) end
	w.run(s, 20)
	drawn(s, w, "R", 4990, 0, 5400, 200)
	w.run(s, 40)
	eq(#w.sends, 0)
	s.nextCollect = 0
	local most = 0
	for _ = 1, 250 do
		local before = w.n.reads
		w.run(s, 0.2)
		most = math.max(most, w.n.reads - before)
	end
	eq(w.sentIds(), tostring(b.entity))
	truthy(most <= 5, "buildings read in one update: " .. most)
end)

test("patrol: the zones kept for the unread ones have a bound, and none are taken once it is reached", function()
	local s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	local z
	for _ = 1, 60 do z = drawn(s, w, "R", 0, 0, 400, 400) end
	w.run(s, 10)
	for k = 1, 10 do w.add(10 * k, 100, "C", w.now, { scaffold = 0 }).unreadable = true end
	w.run(s, 0.2)
	game.handle(s, E.move, { id = z.id, i = 3, p = { 410, 410 } }, w)
	local kept, items = 0, 0
	for _, it in pairs(s.pending) do
		if it.was then items = items + 1; kept = kept + #it.was end
	end
	eq(patrol.counts(s).pending, 10)
	eq(items, 3); eq(kept, 180)
	-- more zones than the bound at one place: none
	s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	for _ = 1, 201 do z = drawn(s, w, "R", 0, 0, 400, 400) end
	w.run(s, 10)
	local b = w.add(60, 60, "C", w.now, { scaffold = 0 }); b.unreadable = true
	game.handle(s, E.move, { id = z.id, i = 3, p = { 410, 410 } }, w)
	eq(patrol.counts(s).pending, 1); eq(s.pending[zones.sendKey(b.entity, b.built)].was, nil)
	-- twenty kept already: the unread sites of new zones take none
	s, w = zones.newState(), townWorld()
	w.add(50, 50, "R", 48000)
	z = drawn(s, w, "R", 0, 0, 400, 400)
	w.run(s, 6)
	for k = 1, 20 do w.add(10 * k, 100, "C", w.now, { scaffold = 0 }).unreadable = true end
	w.run(s, 0.2)
	game.handle(s, E.move, { id = z.id, i = 3, p = { 410, 410 } }, w)
	for k = 1, 30 do w.add(1000 + 10 * k, 100, "C", w.now, { scaffold = 30000 }).unreadable = true end
	drawn(s, w, "R", 1000, 0, 1400, 400)
	local real, calls = zones.boxOfZone, 0
	zones.boxOfZone = function(q) calls = calls + 1; return real(q) end
	local ok, err = pcall(w.run, s, 5)
	zones.boxOfZone = real
	if not ok then error(err, 0) end
	eq(patrol.counts(s).pending, 50); eq(calls, 0)
end)

test("patrol: the test event chooses the way, shifts the turn and starts the sums again; the read-out", function()
	local s, w = zones.newState(), townWorld()
	local us = 0
	w.micros = function() us = us + 100; return us end
	w.add(50, 50, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 30)
	local v = game.watchView(s)
	eq(v.mode, "town"); eq(v.why, nil); eq(v.chosen, "auto"); eq(v.pending, 0); eq(v.fresh, 0)
	eq(#v.towns, 1); eq(v.towns[1].town, "7"); eq(v.towns[1].phase, 0); truthy(v.towns[1].seen); truthy(v.towns[1].next)
	eq(v.last.towns, 1); eq(v.last.buildings, 1); truthy(v.last.ms > 0)
	for _, k in ipairs({ "watch", "towns", "map", "collect", "fresh", "list" }) do
		local r = v.sums[k]
		truthy(r and r.n > 0 and r.ms > 0 and r.max > 0, k)
	end
	truthy(math.abs(v.seconds - 30) < 0.3); truthy(math.abs(v.perSecond - v.sums.watch.ms / v.seconds) < 1e-9)
	-- the circles
	local last = game.handle(s, E.watch, { mode = "circle", seq = 5 }, w)
	eq(last.ok, true); eq(last.op, "watch"); eq(last.mode, "circle"); eq(last.seq, 5)
	eq(s.watchSum, nil, "the sums start again")
	local maps, revision = w.n.map, s.revision
	w.run(s, 30)
	v = game.watchView(s)
	eq(v.mode, "circle"); eq(v.why, "chosen"); eq(v.chosen, "circle"); eq(w.n.map, maps)
	eq(v.sums.towns, nil); truthy(v.sums.circles.n >= 29); eq(v.zones, 1); eq(v.of, 1)
	eq(s.revision, revision, "nothing on the map changes")
	-- one finished meanwhile is missed by the circles, found by the towns
	local b = w.add(60, 50, "C", w.now, { scaffold = 0 })
	w.run(s, 10)
	eq(#w.sends, 0)
	game.handle(s, E.watch, { mode = "auto" }, w)
	eq(s.watchMode, nil)
	w.run(s, 31)
	eq(patrol.mode(s), "town"); eq(w.sentIds(), tostring(b.entity))
	-- the looks put 12 s off the turn: still found
	last = game.handle(s, E.watch, { shift = 12000 }, w)
	eq(last.shift, 12000); eq(last.mode, "auto")
	w.scanLog = {}
	w.run(s, 48)
	eq(#w.scanLog, 2)
	for _, r in ipairs(w.scanLog) do
		local off = r.at % patrol.CYCLE
		truthy(off >= 12000 + patrol.LAG and off <= 12000 + patrol.LAG + 6200, "looked at " .. off)
	end
	b = w.add(60, 50, "C", w.now, { scaffold = 0 })
	w.run(s, 32)
	eq(#w.sends, 2)
	-- kept through a save; "town" alone never goes to the circles
	game.handle(s, E.watch, { mode = "town", shift = 0 }, w)
	s = zones.load(copyOf(s))
	eq(s.watchMode, "town")
	w.townMap = function() return nil end
	w.siteCircles = {}
	w.run(s, 40)
	eq(patrol.mode(s), "town"); eq(s.watchRun.why, "no_map"); eq(#w.siteCircles, 0)
	-- refused: the way stays
	eq(game.handle(s, E.watch, { mode = "x" }, w).why, "bad_param"); eq(s.watchMode, "town")
	eq(game.handle(s, E.watch, { shift = "y" }, w).why, "bad_param")
	eq(game.dumpView(s).watch.chosen, "town")
	-- a state with nothing of it yet, and a broken one
	eq(game.watchView(zones.newState()).pending, 0)
	eq(game.watchView({ towns = 3, pending = "x", watchSum = 1, watchRun = 2, watchStat = 5 }).pending, 0)
end)

test("game: only a change of an N zone brings the sweep forward", function()
	local s, w = zones.newState(), fakeWorld()
	s.nextSweep = 99
	-- a refused N, an unknown point edit and a dump: the sweep waits
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 0, 0 } }, w)
	game.handle(s, E.move, { id = 42, i = 1, p = { 0, 0 } }, w)
	game.handle(s, E.dump, {}, w)
	eq(s.nextSweep, 99)
	-- an N zone: at once
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 } }, w)
	eq(s.nextSweep, 0)
	-- its point moved: at once again; its removal too
	s.nextSweep = 99
	game.handle(s, E.move, { id = s.zones[1].id, i = 1, p = { -5, 5 } }, w)
	eq(s.last.ok, true); eq(s.nextSweep, 0)
	s.nextSweep = 99
	game.handle(s, E.remove, { id = s.zones[1].id }, w)
	eq(s.nextSweep, 0)
end)

test("game: streets beside an N zone get the blocker through the waiting list, one rebuild per update", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	-- street 5 along y = 0 (its left faces N), 6 too, 7 far away
	w.streets[5] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	w.streets[6] = { e = 6, n0 = 3, n1 = 4, a = { 0, 0 }, b = { 100, 0 }, street = true }
	w.streets[7] = { e = 7, n0 = 8, n1 = 9, a = { 900, 0 }, b = { 1000, 0 }, street = true }
	w.edgesInCircle = { 5, 6, 7, 8 }
	game.update(s, 1, w)
	eq(#w.rebuilt, 0, "the look queue does not rebuild")
	eq(zones.waitCount(s), 2); eq(s.wait["1-2"].why, "add"); eq(s.wait["1-2"].next, s.t)
	game.update(s, 1, w)
	eq(#w.rebuilt, 1); eq(w.rebuilt[1][1], 5); eq(w.rebuilt[1][2], true); eq(w.rebuilt[1][3], false)
	eq(s.stats.rebuilt, 1); truthy(s.edges["1-2"]); eq(s.stats.sentByKey["1-2"], 1)
	eq(zones.waitCount(s), 1, "6 waits for the next update")
	game.update(s, 1, w)
	eq(#w.rebuilt, 2); eq(zones.waitCount(s), 0)
	-- built under a new id with the blocker on: kept
	w.streets[5] = nil
	w.streets[50] = { e = 50, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true, hasL = true }
	zones.enqueue(s, 50, s.t)
	game.update(s, 1, w)
	eq(#w.rebuilt, 2); eq(s.edges["1-2"].e, 50)
	-- the zone goes: the blocker comes off, and the record says it was sent
	w.edgesInCircle = { 50 }
	game.handle(s, E.remove, { id = s.zones[1].id }, w)
	game.update(s, 1, w)
	eq(s.wait["1-2"].why, "remove")
	game.update(s, 1, w)
	eq(w.rebuilt[3][1], 50); eq(w.rebuilt[3][2], false)
	local rec = s.edges["1-2"]
	eq(rec.pending, true); eq(rec.was, 50); eq(rec.left, false); eq(rec.right, false)
	eq(rec.n0, 1); eq(rec.n1, 2); eq(rec.t, s.t)
end)

test("game: after a rebuild the edge record follows the new id and sides", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	w.edgesInCircle = { 5 }
	game.update(s, 1, w); game.update(s, 1, w)
	eq(#w.rebuilt, 1)
	-- the old id is gone once the proposal is built: not kept as current
	truthy(s.edges["1-2"]); eq(s.edges["1-2"].e, nil); eq(s.edges["1-2"].pending, true)
	eq(s.edges["1-2"].was, 5)
	truthy(#s.areas >= 1, "the street's place is looked at again")
	-- the game built it under a new id, with the blocker on the left
	w.streets[5] = nil
	w.streets[50] = { e = 50, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true, hasL = true }
	w.edgesInCircle = { 50 }
	s.t = s.t + game.SWEEP_INTERVAL
	game.update(s, 1, w)
	eq(#w.rebuilt, 1, "kept, not rebuilt again")
	eq(s.edges["1-2"].e, 50); eq(s.edges["1-2"].pending, nil)
	eq(s.edges["1-2"].left, true); eq(s.edges["1-2"].right, false)
	-- a record from an earlier keep is brought up to date, not left as it was
	s.edges["1-2"] = { n0 = 1, n1 = 2, e = 7, left = false, right = true, t = 1 }
	zones.enqueue(s, 50, s.t)
	game.update(s, 1, w)
	eq(s.edges["1-2"].e, 50); eq(s.edges["1-2"].left, true); eq(s.edges["1-2"].right, false)
	eq(s.edges["1-2"].t, 1, "the time it first got the blocker stays")
end)

test("game: a pending record whose new street is never read goes after MAX_TRIES sweeps", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	w.edgesInCircle = { 5 }
	game.update(s, 1, w); game.update(s, 1, w)
	eq(s.edges["1-2"].pending, true)
	-- the game built it with another node pair: the key "1-2" is never read again
	w.streets[5] = nil
	w.streets[50] = { e = 50, n0 = 1, n1 = 3, a = { 0, 0 }, b = { 100, 0 }, street = true, hasL = true }
	w.edgesInCircle = { 50 }
	for i = 1, zones.MAX_TRIES do
		truthy(s.edges["1-2"] and s.edges["1-2"].pending, "still waiting before sweep " .. i)
		s.nextSweep = 0
		game.update(s, 1, w)
	end
	s.nextSweep = 0
	game.update(s, 1, w)
	eq(s.edges["1-2"], nil, "the record is dropped")
	eq(s.stats.skipped.pending_lost, 1); eq(s.noted["1-2"], "pending_lost", "the reason stays per street")
	truthy(s.edges["1-3"] and s.edges["1-3"].e == 50, "the street read is kept under its own key")
	-- a record the keep reads in time is not dropped
	local s2, w2 = zones.newState(), fakeWorld()
	game.handle(s2, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w2)
	w2.streets[5] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	w2.edgesInCircle = { 5 }
	game.update(s2, 1, w2); game.update(s2, 1, w2)
	w2.streets[5] = nil
	w2.streets[50] = { e = 50, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true, hasL = true }
	w2.edgesInCircle = { 50 }
	for _ = 1, zones.MAX_TRIES + 2 do s2.nextSweep = 0; game.update(s2, 1, w2) end
	eq(s2.edges["1-2"].e, 50); eq(s2.edges["1-2"].pending, nil); eq(s2.stats.skipped.pending_lost, nil)
end)

test("game: busy streets later, tram streets left once, no blocker loaded", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true, busy = true,
		busyWhy = "construction" }
	w.edgesInCircle = { 5 }
	game.update(s, 1, w)
	eq(#w.rebuilt, 0); eq(s.tries["1-2"], 1); eq(s.queue[1].at, s.t + game.LATER_DELAY)
	w.streets[5].busy = false
	w.rebuildAnswer = "tram_lost"
	s.t = s.t + game.LATER_DELAY
	game.update(s, 0.5, w); game.update(s, 0.5, w)
	eq(s.skip["1-2"], "tram_lost"); eq(s.stats.tramSkipped, 1); eq(s.stats.skipped.tram_lost, 1)
	eq(s.wait["1-2"], nil)
	-- looked at again on the next sweep: left, counted once
	s.nextSweep = 0
	game.update(s, 1, w)
	eq(#w.rebuilt, 1); eq(s.stats.skipped.tram_lost, 1)
	-- a gone street is dropped
	w.streets[5] = nil; zones.enqueue(s, 5, s.t)
	game.update(s, 1, w)
	eq(#s.queue, 0)
	local s2, w2 = zones.newState(), fakeWorld()
	w2.bid = -1; w2.edgesInCircle = { 5 }
	game.handle(s2, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w2)
	game.update(s2, 1, w2); s2.nextSweep = 0; game.update(s2, 1, w2)
	eq(#s2.queue, 0); eq(s2.stats.skipped.no_blocker, 1)
end)

test("game: the track map is read once per update, unreadable streets are left, not put off", function()
	local s, w = zones.newState(), fakeWorld()
	local maps, passed = 0, {}
	local tracks = { tag = "tracks" }
	w.trackMap = function() maps = maps + 1; return tracks end
	local read = w.readStreet
	w.readStreet = function(e, bid, t) passed[#passed + 1] = t; return read(e, bid, t) end
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	for e = 5, 7 do
		w.streets[e] = { e = e, n0 = e * 10, n1 = e * 10 + 1, a = { 0, 0 }, b = { 100, 0 }, street = true,
			hasL = true }
	end
	w.edgesInCircle = { 5, 6, 7 }
	game.update(s, 1, w)
	eq(maps, 1, "one read for three streets"); eq(#passed, 3)
	for _, t in ipairs(passed) do eq(t, tracks) end
	-- a street whose busy test could not be read: left this time, not
	-- counted as busy (no tries, no skip for good)
	w.streets[8] = { e = 8, n0 = 80, n1 = 81, a = { 0, 0 }, b = { 100, 0 }, street = true, unreadable = true }
	zones.enqueue(s, 8, s.t)
	game.update(s, 1, w)
	eq(#w.rebuilt, 0); eq(s.tries["80-81"], nil); eq(s.skip["80-81"], nil)
	eq(s.stats.skipped.unreadable, 1)
	eq(select(2, zones.streetDecision(s, w.streets[8])), "unreadable")
	-- nodes that are not numbers: left this time, nothing kept under a key
	w.streets[9] = { e = 9, n0 = userdata(), n1 = 91, a = { 0, 0 }, b = { 100, 0 }, street = true }
	zones.enqueue(s, 9, s.t)
	game.update(s, 1, w)
	eq(#w.rebuilt, 0); eq(s.stats.skipped.unreadable, 2)
	for k in pairs(s.edges) do truthy(type(k) == "string" and not k:find("^%?"), k) end
	for k in pairs(s.tries) do truthy(not k:find("^%?"), k) end
	for k in pairs(s.skip) do truthy(not k:find("^%?"), k) end
end)

test("game: removing an N zone forgets the streets left for it", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	-- a far street left for another N zone keeps its skip
	game.handle(s, E.addN, { p1 = { 5000, 10 }, p2 = { 5100, 60 }, clear = true }, w)
	w.streets[9] = { e = 9, n0 = 3, n1 = 4, a = { 5000, 0 }, b = { 5100, 0 }, street = true }
	w.edgesInCircle = { 5, 9 }
	w.rebuildAnswer = "tram_lost"
	for _ = 1, 3 do game.update(s, 1, w) end
	eq(s.skip["1-2"], "tram_lost"); eq(s.skip["3-4"], "tram_lost")
	s.tries["1-2"] = 2
	game.handle(s, E.remove, { id = s.zones[1].id }, w)
	eq(s.skip["1-2"], nil); eq(s.tries["1-2"], nil); eq(s.skip["3-4"], "tram_lost")
	-- a new N zone there: the street is tried again (the tram lanes copy now)
	w.rebuildAnswer = nil
	w.edgesInCircle = { 5 }
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	local before = #w.rebuilt
	game.update(s, 1, w); game.update(s, 1, w)
	eq(#w.rebuilt, before + 1); eq(w.rebuilt[#w.rebuilt][1], 5)
	-- the same for a busy skip, by the zones module alone
	s.skip["1-2"] = "busy"; s.skipAt["1-2"] = { 50, 0 }
	zones.remove(s, s.zones[#s.zones].id)
	eq(s.skip["1-2"], nil); eq(s.skipAt["1-2"], nil)
	-- a long street whose middle is outside the circle but which runs through
	-- it is forgotten too, as the sweep's inCircle finds it; one beside is kept
	s.skip = {}; s.skipAt = {}
	zones.setSkip(s, "1-2", "busy", { a = { -5, 0 }, b = { 1000, 0 } })
	zones.setSkip(s, "3-4", "busy", { a = { 0, 50 }, b = { 100, 50 } })
	zones.setSkip(s, "5-6", "busy", { a = { 0, 0 }, b = { 0, 0 } })
	zones.forgetSkips(s, { x = 0, y = 0, r = 10 })
	eq(s.skip["1-2"], nil, "runs through"); eq(s.skip["3-4"], "busy", "beside"); eq(s.skip["5-6"], nil, "a point in it")
	-- the middle point of a save from before is still read
	s.skip["7-8"] = "busy"; s.skipAt["7-8"] = { 3, 4 }
	s.skip["9-10"] = "busy"; s.skipAt["9-10"] = { 30, 40 }
	zones.forgetSkips(s, { x = 0, y = 0, r = 10 })
	eq(s.skip["7-8"], nil); eq(s.skip["9-10"], "busy")
	-- a state saved without skipAt loads with one
	local old = zones.newState(); old.skipAt = nil
	eq(type(zones.load(old).skipAt), "table")
end)

------------------------------------------------------------------------
-- overlapping zones: every use of the zones there may stay (judge.locate's
-- allowed), whatever the order they were drawn in; N wins
------------------------------------------------------------------------

-- the rule before (0.1.4), copied: of overlapping auto zones the last in
-- the list decided alone. The tests below compare with it, so that the
-- change removes nothing it would have left.
local function lastZoneVerdict(list, b, go)
	local isUse = { R = true, C = true, I = true }
	local inN, use, zoneId, nSince, zSince = false, nil, nil, nil, nil
	for _, z in ipairs(list) do
		if z.kind == "N" then
			if geom.pointInPolygon(b.x, b.y, z.poly) then
				inN = true
				if z.since and (nSince == nil or z.since < nSince) then nSince = z.since end
			end
		else
			for _, p in ipairs(z.parcels) do
				if geom.pointInPolygon(b.x, b.y, p.poly) then
					zoneId, zSince, use = z.id, z.since, isUse[p.use] and p.use or nil
					break
				end
			end
		end
	end
	if not inN and zoneId == nil then return nil end
	local since = zSince
	if inN then since = nSince end
	local late = go == true or (b.built ~= nil and since ~= nil and b.built >= since)
	if not (b.site == true or late) then return nil end
	if inN then return "remove", "N" end
	if use and isUse[b.use] and use ~= b.use then return "remove", "wrong_use" end
	if use and not isUse[b.use] then return "unknown" end
	return nil
end

-- the uses of the auto zones a point lies in, as a set; any: one of them
-- has a parcel without a use there. Not by judge.locate, which is tested.
local function usesAt(list, x, y)
	local set, any, inN = {}, false, false
	for _, z in ipairs(list) do
		if z.kind == "N" then
			inN = inN or geom.pointInPolygon(x, y, z.poly)
		else
			for _, p in ipairs(z.parcels) do
				if geom.pointInPolygon(x, y, p.poly) then
					if p.use then set[p.use] = true else any = true end
					break
				end
			end
		end
	end
	return set, any, inN
end

-- one zone over the whole test square: "R" "C" "I" "N", "-" a parcel
-- without a use, "." an R zone that lies elsewhere
local function layer(id, kind, since)
	local poly = kind == "." and box(500, 0, 600, 100) or box(0, 0, 100, 100)
	if kind == "N" then return { id = id, kind = "N", poly = poly, since = since } end
	local use = kind
	if kind == "-" then use = nil elseif kind == "." then use = "R" end
	return { id = id, kind = "auto", parcels = { { poly = poly, use = use } }, since = since }
end
-- the zones named by the letters, the first drawn first, all of time 1000
local function stack(letters)
	local list = {}
	for k = 1, #letters do list[k] = layer(k, letters:sub(k, k), 1000) end
	return list
end
-- being built, and finished but begun after the zones' time
local GOING = { { site = true, built = 500 }, { site = false, built = 2000 } }

-- what goes of an R, a C and an I in the overlap: "I" or "" and so on
local function goes(letters, wantWhy)
	local out
	for _, g in ipairs(GOING) do
		local got = ""
		for _, use in ipairs({ "R", "C", "I" }) do
			local b = { x = 50, y = 50, use = use, site = g.site, built = g.built }
			local act, why = zones.verdict({ zones = stack(letters) }, b)
			if act == "remove" then got = got .. use; eq(why, wantWhy or "wrong_use", letters) end
			truthy(act == nil or act == "remove", letters)
		end
		if out then eq(got, out, letters .. ": finished as being built") end
		out = got
	end
	return out
end

test("overlap: where R and C zones overlap both stay and an I goes, in either order (O1, O2)", function()
	eq(goes("RC"), "I"); eq(goes("CR"), "I")
	eq(goes("CI"), "R"); eq(goes("IC"), "R")
	eq(goes("R"), "CI", "a zone alone as before")
	eq(goes("RR"), "CI", "two of one use as one")
	-- what stood there before the zones stays, right or not
	for _, use in ipairs({ "R", "C", "I" }) do
		eq(zones.verdict({ zones = stack("RC") }, { x = 50, y = 50, use = use, site = false, built = 500 }), nil)
	end
	-- the parts beside the overlap: each zone's own use only
	local list = { layer(1, "R", 1000), layer(2, "C", 1000) }
	list[2].parcels[1].poly = box(50, 0, 150, 100)
	local function act(x, use) return (zones.verdict({ zones = list }, { x = x, y = 50, use = use, site = true })) end
	eq(act(25, "C"), "remove"); eq(act(25, "R"), nil)
	eq(act(75, "C"), nil); eq(act(75, "R"), nil); eq(act(75, "I"), "remove")
	eq(act(125, "R"), "remove"); eq(act(125, "C"), nil)
end)

test("overlap: three zones of R, C and I take nothing, in any order (O2)", function()
	for _, l in ipairs({ "RCI", "RIC", "CRI", "CIR", "IRC", "ICR" }) do eq(goes(l), "", l) end
	for _, l in ipairs({ "RRC", "RCR", "CRR" }) do eq(goes(l), "I", l) end
end)

test("overlap: an N zone takes all, over the others or under them (O3)", function()
	for _, l in ipairs({ "NRC", "RNC", "RCN", "NRCI", "RCIN", "N-", "-N" }) do eq(goes(l, "N"), "RCI", l) end
end)

test("overlap: a parcel without a use lets all stay, over or under, and none is unknown there (O4, O5)", function()
	for _, l in ipairs({ "-", "R-", "-R", "RC-", "-RC", "R-C" }) do
		eq(goes(l), "", l)
		for _, g in ipairs(GOING) do
			eq(zones.verdict({ zones = stack(l) }, { x = 50, y = 50, site = g.site, built = g.built }), nil, l)
		end
	end
	-- a building whose use cannot be read, where the uses are known
	for _, l in ipairs({ "R", "RC", "CR", "RCI" }) do
		for _, g in ipairs(GOING) do
			eq(zones.verdict({ zones = stack(l) }, { x = 50, y = 50, site = g.site, built = g.built }), "unknown", l)
		end
		eq(zones.verdict({ zones = stack(l) }, { x = 50, y = 50, site = false, built = 500 }), nil, l .. ": from before")
	end
	eq(zones.verdict({ zones = stack("RN") }, { x = 50, y = 50, site = true }), "remove", "in N the use does not matter")
end)

test("overlap: judge.locate names the newest zone as before and the uses allowed; judge.decide with and without them", function()
	local at = judge.locate(stack("RC"), 50, 50)
	eq(at.use, "C"); eq(at.zoneId, 2); eq(at.parcel, 1); eq(at.holder, 2)
	eq(at.allowed.R, true); eq(at.allowed.C, true); eq(at.allowed.I, nil); eq(at.allowed.any, nil)
	eq(judge.locate(stack("R-"), 50, 50).allowed.any, true)
	eq(judge.locate(stack("-R"), 50, 50).allowed.any, true)
	eq(judge.locate(stack("N."), 50, 50).allowed, nil, "in no auto zone")
	-- the first parcel hit is the zone's one there
	local z = layer(1, "R", 1000)
	z.parcels[2] = { poly = box(0, 0, 100, 100), use = "I" }
	at = judge.locate({ z }, 50, 50)
	eq(at.allowed.R, true); eq(at.allowed.I, nil)
	eq(judge.decide("R", "C", true, false), "remove", "left out: the zone's use only")
	eq(judge.decide("R", "C", true, false, nil, nil, { R = true, C = true }), nil)
	eq(judge.decide("R", "I", true, false, nil, nil, { R = true, C = true }), "remove")
	eq(judge.decide("R", "I", true, false, nil, nil, { any = true }), nil)
	eq(judge.decide("R", "R", true, true, nil, nil, { any = true }), "remove", "N first")
end)

test("overlap: one verdict never removes what the rule before left; the difference is only what another zone there allows (O6)", function()
	local kinds = {}
	for _, k in ipairs({ "R", "C", "I", "N" }) do
		for _, since in ipairs({ 1000, 3000 }) do kinds[#kinds + 1] = { k, since } end
	end
	kinds[#kinds + 1] = { "R" } -- no time known
	kinds[#kinds + 1] = { "-", 1000 }
	kinds[#kinds + 1] = { ".", 1000 }
	local bs = {}
	for _, use in ipairs({ "R", "C", "I", false }) do
		for _, t in ipairs({ { true, 2000 }, { false, 500 }, { false, 2000 }, { false, 4000 }, { false, nil }, { false, 500, true } }) do
			bs[#bs + 1] = { b = { x = 50, y = 50, use = use or nil, site = t[1], built = t[2] }, go = t[3] }
		end
	end
	local n, kept, removed = 0, 0, 0
	local function check(list)
		local set, any, inN = usesAt(list, 50, 50)
		local s = { zones = list }
		for _, c in ipairs(bs) do
			local act, why = zones.verdict(s, c.b, c.go)
			local old, oldWhy = lastZoneVerdict(list, c.b, c.go)
			n = n + 1
			if act == "remove" then removed = removed + 1 end
			if act ~= old or why ~= oldWhy then
				kept = kept + 1
				if act ~= nil or inN or not (any or set[c.b.use or ""]) then
					local names = {}
					for k, z in ipairs(list) do names[k] = z.kind == "N" and "N" or tostring(z.parcels[1].use) end
					error(table.concat(names, "/") .. " building " .. tostring(c.b.use) .. ": " .. tostring(act) .. ", before " .. tostring(old))
				end
			end
		end
	end
	for _, a in ipairs(kinds) do
		check({ layer(1, a[1], a[2]) })
		for _, b in ipairs(kinds) do
			check({ layer(1, a[1], a[2]), layer(2, b[1], b[2]) })
			for _, c in ipairs(kinds) do
				check({ layer(1, a[1], a[2]), layer(2, b[1], b[2]), layer(3, c[1], c[2]) })
			end
		end
	end
	eq(n, (11 + 121 + 1331) * 24)
	truthy(kept > 1000 and removed > 1000, kept .. " kept now, " .. removed .. " removed")
end)

test("overlap: zones added, moved and removed while buildings begin: each removal sent is one of the rule before, none a zone there allows (O6)", function()
	local seed = 20261227
	local function rnd(n) seed = (seed * 48271) % 2147483647; return seed % n + 1 end
	local verdict = zones.verdict
	local sent, overlapped, wouldGo = 0, 0, 0
	local goOf = {} -- what the last verdict of each building was asked with
	zones.verdict = function(s, b, go, list)
		local act, why, at = verdict(s, b, go, list)
		if act == "remove" and list == nil and b.entity then goOf[b.entity] = go end
		if list == nil and act == nil and lastZoneVerdict(s.zones, b, go) == "remove" then wouldGo = wouldGo + 1 end
		return act, why, at
	end
	local ok, err = pcall(function()
		for run = 1, 16 do
			local s, w = zones.newState(), townWorld()
			w.add(50, 50, "R", 48000)
			if run % 4 == 0 then game.handle(s, E.watch, { mode = "circle" }, w) end
			local remove = w.removeBuilding
			w.removeBuilding = function(b)
				local set, any, inN = usesAt(s.zones, b.x, b.y)
				local what = "run " .. run .. ": " .. b.use .. " at " .. b.x .. "," .. b.y
				eq(lastZoneVerdict(s.zones, b, goOf[b.entity]), "remove", what)
				truthy(inN or not (any or set[b.use]), what .. ": a zone there allows it")
				sent = sent + 1
				if not inN and next(set, (next(set))) then overlapped = overlapped + 1 end
				return remove(b)
			end
			for _ = 1, 24 do
				local op = rnd(10)
				if op <= 4 then
					for _ = 1, 4 do
						local b = w.add(rnd(300), rnd(300), ({ "R", "C", "I" })[rnd(3)], w.now, { scaffold = ({ 0, 200, 7000, 30000 })[rnd(4)] })
						b.stuck = rnd(8) == 1
						b.unreadable = rnd(8) == 1
					end
				elseif op <= 7 or #s.zones == 0 then
					local x, y = 50 * rnd(4) - 50, 50 * rnd(4) - 50
					game.handle(s, E.addDrawn, { use = ({ "R", "C", "I", "R", "C", "N" })[rnd(6)],
						poly = box(x, y, x + 100 + 50 * rnd(3), y + 100 + 50 * rnd(3)) }, w)
				elseif op == 8 then
					game.handle(s, E.remove, { id = s.zones[rnd(#s.zones)].id }, w)
				else
					local z = s.zones[rnd(#s.zones)]
					local p = zones.polysOf(z)[1][3]
					game.handle(s, E.move, { id = z.id, i = 3, p = { p[1] + 50 * (rnd(5) - 3), p[2] } }, w)
				end
				w.run(s, ({ 0.4, 1, 5, 12, 30 })[rnd(5)], function()
					for _, b in ipairs(w.buildings) do if b.unreadable and w.now > b.built + 8000 then b.unreadable = nil end end
				end, 0.4)
			end
		end
	end)
	zones.verdict = verdict
	if not ok then error(err, 0) end
	-- the runs reach what they are for
	truthy(sent > 100 and overlapped > 10 and wouldGo > 10,
		sent .. " sent, " .. overlapped .. " in an overlap, " .. wouldGo .. " kept that went before")
end)

test("overlap: finished R and C stay when either zone goes or is moved, an I begun before goes (O7)", function()
	-- right after they are finished (no look yet), and after the looks
	for _, wait in ipairs({ 1, 60 }) do
		for _, op in ipairs({ "none", "C goes", "R goes", "C moved" }) do
			local tag = op .. " after " .. wait .. " s"
			local s, w = zones.newState(), townWorld()
			w.add(20, 20, "R", 48000)
			local r = drawn(s, w, "R", 0, 0, 200, 200)
			w.run(s, 2)
			local c = drawn(s, w, "C", 100, 0, 300, 200)
			w.run(s, 30)
			while w.now % patrol.CYCLE ~= 9000 do w.run(s, 0.2) end
			local br = w.add(150, 50, "R", w.now, { scaffold = 500 })
			local bc = w.add(150, 60, "C", w.now, { scaffold = 500 })
			local bi = w.add(150, 70, "I", w.now, { scaffold = 500 })
			w.run(s, wait)
			if wait == 1 then eq(#w.sends, 0, tag .. ": no look yet") end
			if op == "C goes" then
				game.handle(s, E.remove, { id = c.id }, w)
			elseif op == "R goes" then
				game.handle(s, E.remove, { id = r.id }, w)
			elseif op == "C moved" then
				eq(game.handle(s, E.move, { id = c.id, i = 3, p = { 310, 210 } }, w).ok, true)
			end
			w.run(s, 100)
			eq(w.sentIds(), tostring(bi.entity), tag)
			truthy(w.byId(br.entity) and w.byId(bc.entity), tag)
			eq(next(s.pending), nil, tag)
		end
	end
end)

test("overlap: a C waiting to go in an R zone is off the list when a C zone comes over it (O8)", function()
	local s, w = zones.newState(), townWorld()
	w.add(20, 20, "R", 48000)
	drawn(s, w, "R", 0, 0, 200, 200)
	w.run(s, 6)
	local b = w.add(150, 50, "C", w.now, { scaffold = 0 }); b.stuck = true
	w.run(s, 40)
	eq(patrol.counts(s).pending, 1)
	local sent = #w.sends
	truthy(sent > 0)
	drawn(s, w, "C", 100, 0, 300, 200)
	eq(patrol.counts(s).pending, 0)
	w.run(s, 100)
	eq(#w.sends, sent)
end)

test("overlap: the same after a load, with zones moved from the other mods and by the circles (O10)", function()
	for _, way in ipairs({ "load", "migrated", "circle" }) do
		local s, w = zones.newState(), townWorld()
		w.add(20, 20, "R", 48000)
		if way == "circle" then game.handle(s, E.watch, { mode = "circle" }, w) end
		if way == "migrated" then
			game.handle(s, E.migrate, { answer = "add", zones = {
				{ kind = "auto", use = "R", poly = box(0, 0, 200, 200), src = "tz" },
				{ kind = "auto", use = "C", poly = box(100, 0, 300, 200), src = "sz" } } }, w)
			eq(#s.zones, 2)
		else
			drawn(s, w, "R", 0, 0, 200, 200)
			drawn(s, w, "C", 100, 0, 300, 200)
		end
		if way == "load" then s = zones.load(copyOf(s)) end
		w.run(s, 6)
		local ids = {}
		for k, scaffold in ipairs({ 200, 30000 }) do
			w.add(150, 50 * k, "R", w.now, { scaffold = scaffold })
			w.add(150, 50 * k + 10, "C", w.now, { scaffold = scaffold })
			-- the circles see only what is being built
			local bi = w.add(150, 50 * k + 20, "I", w.now, { scaffold = scaffold })
			if way ~= "circle" or scaffold == 30000 then ids[#ids + 1] = bi.entity end
		end
		w.run(s, 60)
		eq(w.sentIds(), table.concat(ids, ","), way)
	end
end)

------------------------------------------------------------------------
-- 2026-12-18: N's two behaviours, the waiting list, one zone per town
-- (unit tests 13 to 16)
------------------------------------------------------------------------

test("N clear: only N zones with clear want the blocker; addN defaults to false", function()
	local s = zones.newState()
	local off = zones.addN(s, input.rect({ 0, 10 }, { 100, 60 }))
	eq(off.clear, false, "clear left out is false"); eq(s.last.clear, false)
	eq(zones.addN(s, input.rect({ 0, 500 }, { 100, 560 }), "yes").clear, false, "only true is true")
	local st = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
	-- faces only an N without clear, no blocker: kept
	eq(zones.streetDecision(s, st), "keep")
	-- faces only an N without clear, blocker on the left: comes off
	st.hasL = true
	local v, why = zones.streetDecision(s, st)
	eq(v, "rebuild"); eq(why, "remove")
	-- an N with clear on the right side (y < 0): only that side wants it
	st.hasL = false
	zones.addN(s, input.rect({ 0, -60 }, { 100, -10 }), true)
	local l, r = zones.sides(s, st.a, st.b)
	eq(l, false); eq(r, true)
	v, why = zones.streetDecision(s, st)
	eq(v, "rebuild"); eq(why, "add")
	-- the summary rows say which
	local sum = zones.summary(s)
	eq(sum[1].clear, false); eq(sum[3].clear, true)
	-- the game event passes clear
	local s2, w2 = zones.newState(), fakeWorld()
	eq(game.handle(s2, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 } }, w2).clear, false)
	eq(game.handle(s2, E.addN, { p1 = { 0, 100 }, p2 = { 100, 160 }, clear = true }, w2).clear, true)
	eq(game.handle(s2, E.addN, { p1 = { 0, 200 }, p2 = { 100, 260 }, clear = 1 }, w2).clear, false)
end)

test("N clear: a building being built in an N without clear is cancelled by the watch", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 0 }, p2 = { 200, 200 } }, w)
	w.buildings[1] = { entity = 101, x = 20, y = 50, use = "R", site = true }
	game.watch(s, w)
	eq(w.removed[1], 101); eq(s.stats.removedByWhy.N, 1)
end)

test("world.busy: the reason with true", function()
	local saved = api
	local construction, vehicles = -1, {}
	api = { engine = { system = {
		streetConnectorSystem = { getConstructionEntityForNode = function() return construction end },
		transportVehicleSystem = { getVehicles = function() return vehicles end },
	} } }
	local st = { e = 5, n0 = 1, n1 = 2 }
	local ok, err = pcall(function()
		eq(world.busy(st, {}), false)
		vehicles = { 77 }
		eq(select(2, world.busy(st, {})), "vehicles")
		eq(world.busy(st, { [1] = { 9 } }), true); eq(select(2, world.busy(st, { [1] = { 9 } })), "track")
		construction = 3
		eq(select(2, world.busy(st, {})), "construction")
		eq(world.busy(st, false), nil, "no track map: unreadable")
	end)
	api = saved
	if not ok then error(err, 0) end
end)

-- a world whose readStreet calls are counted
local function countingWorld()
	local w = fakeWorld()
	w.readCalls = {}
	w.maps = 0
	local read = w.readStreet
	w.readStreet = function(e, bid, t) w.readCalls[#w.readCalls + 1] = e; return read(e, bid, t) end
	w.trackMap = function() w.maps = w.maps + 1; return {} end
	return w
end

local function street(e, n0, n1, x0, x1, extra)
	local st = { e = e, n0 = n0, n1 = n1, a = { x0 or 0, 0 }, b = { x1 or 100, 0 }, street = true }
	for k, v in pairs(extra or {}) do st[k] = v end
	return st
end

test("wait: vehicles wait without a limit; construction and track go the old way", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	local st = street(5, 1, 2, 0, 100, { busy = true, busyWhy = "vehicles" })
	eq(zones.streetDecision(s, st), "wait"); eq(select(2, zones.streetDecision(s, st)), "vehicles")
	-- tries left by an earlier busy are forgotten on the list
	s.t = 3; s.tries["1-2"] = 2
	eq(zones.waitPut(s, st, "add"), true)
	eq(zones.waitPut(s, st, "add"), false, "one item per street")
	local it = s.wait["1-2"]
	eq(it.tries, 0); eq(it.fails, 0); eq(it.next, 3); eq(it.since, 3); eq(it.why, "add")
	eq(it.e, 5); eq(it.n0, 1); eq(it.n1, 2); eq(it.a[1], 0); eq(it.b[1], 100)
	eq(s.tries["1-2"], nil)
	-- taken over and over: tries grows, next a WAIT_DELAY later, never left
	w.streets[5] = st
	for i = 1, 10 do
		game.update(s, zones.WAIT_DELAY, w)
		eq(s.wait["1-2"].tries, i); eq(s.wait["1-2"].next, s.t + zones.WAIT_DELAY)
	end
	eq(#w.rebuilt, 0); eq(s.skip["1-2"], nil)
	-- the vehicle leaves: rebuilt from the list
	st.busy = false; st.busyWhy = nil
	game.update(s, zones.WAIT_DELAY, w)
	eq(#w.rebuilt, 1); eq(s.wait["1-2"], nil)
	-- construction and track: not on the list, put off MAX_TRIES times, then left
	for _, why in ipairs({ "construction", "track" }) do
		local s2, w2 = zones.newState(), fakeWorld()
		game.handle(s2, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w2)
		w2.streets[5] = street(5, 1, 2, 0, 100, { busy = true, busyWhy = why })
		w2.edgesInCircle = { 5 }
		for _ = 1, zones.MAX_TRIES + 1 do
			game.update(s2, game.LATER_DELAY, w2)
		end
		eq(s2.wait["1-2"], nil, why); eq(s2.skip["1-2"], "busy", why); eq(#w2.rebuilt, 0, why)
	end
end)

test("wait: the look queue never rebuilds and leaves a waiting street as it is", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = street(5, 1, 2, 0, 100)
	w.edgesInCircle = { 5 }
	game.update(s, 1, w)
	eq(#w.rebuilt, 0); local it = s.wait["1-2"]; truthy(it)
	-- read again from the look queue while waiting: nothing changes
	it.next = s.t + 100; it.tries = 4; it.why = "add"
	w.streets[5].hasL = false; w.streets[5].busy = true; w.streets[5].busyWhy = "vehicles"
	zones.enqueue(s, 5, s.t)
	game.update(s, 1, w)
	eq(s.wait["1-2"].next, it.next); eq(s.wait["1-2"].tries, 4); eq(s.wait["1-2"].why, "add")
	eq(#w.rebuilt, 0)
	-- taken when the zone has gone meanwhile: keep, not rebuilt, off the list
	zones.remove(s, s.zones[1].id)
	s.wait["1-2"] = it; it.next = s.t
	w.streets[5].busy = false
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil); eq(#w.rebuilt, 0)
end)

test("wait: one rebuild per update; 3 waiting are read at most 3 times and the look queue goes on", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	s.nextSweep = 1e9
	for i = 1, 3 do
		w.streets[i] = street(i, i * 10, i * 10 + 1)
		zones.waitPut(s, w.streets[i], "add")
	end
	w.streets[9] = street(9, 90, 91, 0, 100, { hasL = true })
	zones.enqueue(s, 9, s.t)
	game.update(s, 1, w)
	eq(#w.rebuilt, 1)
	local fromWait, look = 0, 0
	for _, e in ipairs(w.readCalls) do
		if e == 9 then look = look + 1 else fromWait = fromWait + 1 end
	end
	truthy(fromWait <= 3, "read from the list " .. fromWait); eq(look, 1, "the look queue is read too")
	-- the two left: next and tries as they were
	for key, it in pairs(s.wait) do eq(it.next, s.t - 1, key); eq(it.tries, 0, key) end
	eq(zones.waitCount(s), 2)
	game.update(s, 1, w); game.update(s, 1, w)
	eq(#w.rebuilt, 3); eq(zones.waitCount(s), 0)
end)

test("wait: update runs for the list alone, keeps it without a blocker, idles when nothing is due", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	s.nextSweep = 1e9
	w.streets[1] = street(1, 10, 11); w.streets[2] = street(2, 20, 21)
	zones.waitPut(s, w.streets[1], "add"); zones.waitPut(s, w.streets[2], "add")
	eq(#s.queue, 0)
	game.update(s, 1, w); game.update(s, 1, w)
	eq(#w.rebuilt, 2); eq(zones.waitCount(s), 0)
	-- no blocker: the look queue empties, the list stays, a WAIT_DELAY later
	local s2, w2 = zones.newState(), countingWorld()
	game.handle(s2, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w2)
	s2.nextSweep = 1e9
	w2.streets[1] = street(1, 10, 11); w2.streets[2] = street(2, 20, 21)
	zones.waitPut(s2, w2.streets[1], "add"); zones.waitPut(s2, w2.streets[2], "add")
	zones.enqueue(s2, 7, s2.t)
	w2.bid = -1
	game.update(s2, 1, w2)
	eq(#s2.queue, 0); eq(s2.stats.skipped.no_blocker, 1); eq(zones.waitCount(s2), 2)
	for _, it in pairs(s2.wait) do eq(it.next, s2.t + zones.WAIT_DELAY) end
	-- not due: nothing is read, no track map either
	local maps, reads = w2.maps, #w2.readCalls
	game.update(s2, 1, w2)
	eq(w2.maps, maps); eq(#w2.readCalls, reads); eq(s2.stats.skipped.no_blocker, 1, "not counted again")
	-- the blocker is back: both done once due
	w2.bid = 42
	game.update(s2, zones.WAIT_DELAY, w2); game.update(s2, 1, w2)
	eq(#w2.rebuilt, 2); eq(zones.waitCount(s2), 0)
end)

test("wait: an id used again or gone is dropped, not rebuilt", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	s.nextSweep = 1e9
	zones.waitPut(s, street(5, 1, 2), "add")
	w.streets[5] = street(5, 1, 3) -- another street under the same id
	game.update(s, 1, w)
	eq(#w.rebuilt, 0); eq(s.wait["1-2"], nil); eq(s.stats.waitDropped, 1)
	zones.waitPut(s, street(6, 3, 4), "add")
	game.update(s, 1, w)
	eq(#w.rebuilt, 0); eq(s.wait["3-4"], nil); eq(s.stats.waitDropped, 2)
	-- the nodes the other way round are the same street
	zones.waitPut(s, street(7, 8, 7), "add")
	w.streets[7] = street(7, 7, 8)
	game.update(s, 1, w)
	eq(#w.rebuilt, 1); eq(s.stats.waitDropped, 2)
end)

test("wait: a street sent is not sent again until built; where each result goes", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	s.nextSweep = 1e9
	w.streets[5] = street(5, 1, 2)
	zones.waitPut(s, w.streets[5], "add")
	game.update(s, 1, w)
	eq(#w.rebuilt, 1); eq(s.edges["1-2"].pending, true); eq(s.edges["1-2"].was, 5)
	-- the old id still reads: not from the look queue ...
	zones.enqueue(s, 5, s.t)
	game.update(s, 1, w)
	eq(#w.rebuilt, 1); eq(s.wait["1-2"], nil)
	-- ... nor from the list (the pending row: dropped, not sent)
	s.wait["1-2"] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, why = "add", tries = 0, fails = 0,
		next = s.t, since = s.t }
	game.update(s, 1, w)
	eq(#w.rebuilt, 1); eq(s.wait["1-2"], nil)
	-- built under a new id: the keep ends the pending
	w.streets[5] = nil
	w.streets[50] = street(50, 1, 2, 0, 100, { hasL = true })
	zones.enqueue(s, 50, s.t)
	game.update(s, 1, w)
	eq(s.edges["1-2"].pending, nil); eq(s.edges["1-2"].e, 50)
	-- taking the blocker off leaves a pending too, and it works the same
	zones.remove(s, s.zones[1].id)
	zones.waitPut(s, w.streets[50], "remove")
	game.update(s, 1, w)
	eq(#w.rebuilt, 2); eq(w.rebuilt[2][2], false)
	local rec = s.edges["1-2"]
	eq(rec.pending, true); eq(rec.was, 50); eq(rec.left, false); eq(rec.right, false)
	eq(rec.n0, 1); eq(rec.n1, 2); eq(rec.t, s.t); eq(rec.e, nil); eq(rec.misses, 0)
	zones.enqueue(s, 50, s.t)
	game.update(s, 1, w)
	eq(#w.rebuilt, 2, "the remove is not sent twice"); eq(s.wait["1-2"], nil)
	w.streets[50] = nil
	w.streets[60] = street(60, 1, 2)
	zones.enqueue(s, 60, s.t)
	game.update(s, 1, w)
	eq(s.edges["1-2"], nil, "built without the blocker: no record")

	-- the table, row by row (one fresh state per row)
	local function row(extra, answer)
		local s3, w3 = zones.newState(), countingWorld()
		game.handle(s3, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w3)
		s3.nextSweep = 1e9
		w3.streets[5] = street(5, 1, 2, 0, 100, extra)
		zones.waitPut(s3, street(5, 1, 2), "add")
		w3.rebuildAnswer = answer
		game.update(s3, 1, w3)
		return s3, w3
	end
	local s3 = row(nil, "tram_lost")
	eq(s3.wait["1-2"], nil); eq(s3.skip["1-2"], "tram_lost"); eq(s3.stats.tramSkipped, 1)
	s3 = row(nil, "split")
	eq(s3.wait["1-2"], nil); eq(s3.skip["1-2"], "split"); eq(s3.stats.tramSkipped, 0)
	-- an error: stays, fails 1, 2, then off at 3 (no s.skip)
	local w3
	s3, w3 = row(nil, "error")
	eq(s3.wait["1-2"].fails, 1); eq(s3.wait["1-2"].next, s3.t + zones.WAIT_DELAY); eq(s3.wait["1-2"].tries, 0)
	game.update(s3, zones.WAIT_DELAY, w3)
	eq(s3.wait["1-2"].fails, 2)
	game.update(s3, zones.WAIT_DELAY, w3)
	eq(s3.wait["1-2"], nil); eq(s3.skip["1-2"], nil); eq(s3.stats.skipped.error, 1)
	eq(s3.stats.sentByKey["1-2"], 3)
	-- unreadable: stays, next a WAIT_DELAY later, tries and fails as they were
	s3 = row({ unreadable = true })
	eq(s3.wait["1-2"].next, s3.t + zones.WAIT_DELAY); eq(s3.wait["1-2"].tries, 0); eq(s3.wait["1-2"].fails, 0)
	eq(s3.stats.skipped.unreadable, 1)
	-- the other skips: off the list, counted
	s3 = row({ objects = 1 })
	eq(s3.wait["1-2"], nil); eq(s3.stats.skipped.objects, 1)
	s3 = row({ others = 1 })
	eq(s3.wait["1-2"], nil); eq(s3.stats.skipped.decorated, 1)
	s3 = row({ street = false })
	eq(s3.wait["1-2"], nil); eq(s3.stats.skipped.not_street, 1)
	-- construction: back on the look queue, put off
	s3 = row({ busy = true, busyWhy = "construction" })
	eq(s3.wait["1-2"], nil); eq(s3.tries["1-2"], 1); eq(s3.queue[1].at, s3.t + game.LATER_DELAY)
	-- vehicles: stays, tries 1
	s3 = row({ busy = true, busyWhy = "vehicles" })
	eq(s3.wait["1-2"].tries, 1); eq(s3.wait["1-2"].next, s3.t + zones.WAIT_DELAY)
	-- keep: off, the record as a keep makes it
	s3 = row({ hasL = true })
	eq(s3.wait["1-2"], nil); eq(s3.edges["1-2"].e, 5); eq(s3.edges["1-2"].left, true)
end)

test("wait: a remove item whose busy cannot be read stays and is rebuilt when it can", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = street(5, 1, 2, 0, 100, { hasL = true })
	w.edgesInCircle = { 5 }
	game.update(s, 1, w)
	eq(s.edges["1-2"].left, true)
	-- a vehicle on it when the zone goes: on the list as a remove
	w.streets[5].busy = true; w.streets[5].busyWhy = "vehicles"
	game.handle(s, E.remove, { id = s.zones[1].id }, w)
	game.update(s, 1, w)
	eq(s.wait["1-2"].why, "remove")
	-- the street cannot be read when taken: stays
	w.streets[5].busy = false; w.streets[5].busyWhy = nil
	w.streets[5].unreadable = true
	game.update(s, zones.WAIT_DELAY, w)
	truthy(s.wait["1-2"])
	eq(s.wait["1-2"].next, s.t + zones.WAIT_DELAY); eq(#w.rebuilt, 0)
	w.streets[5].unreadable = nil
	game.update(s, zones.WAIT_DELAY, w)
	eq(#w.rebuilt, 1); eq(w.rebuilt[1][2], false); eq(s.wait["1-2"], nil)
end)

test("wait: a remove item that leaves unsent puts its circle once; an add item does not (a lost pending does, either way)", function()
	local function circles(s, x)
		local n = 0
		for _, a in ipairs(s.areas) do if a.x == x then n = n + 1 end end
		return n
	end
	-- errors up to WAIT_MAX_FAILS
	local s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	w.streets[5] = street(5, 1, 2, 1000, 1100, { hasL = true })
	zones.waitPut(s, w.streets[5], "remove")
	w.rebuildAnswer = "error"
	for _ = 1, zones.WAIT_MAX_FAILS do
		s.areas = {}
		game.update(s, zones.WAIT_DELAY, w)
	end
	eq(s.wait["1-2"], nil); eq(circles(s, 1050), 1)
	near(s.areas[1].r, 50 + game.REBUILT_MARGIN, 1e-9)
	-- objects
	s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	w.streets[5] = street(5, 1, 2, 1000, 1100, { hasL = true, objects = 2 })
	zones.waitPut(s, w.streets[5], "remove")
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil); eq(circles(s, 1050), 1)
	-- an add item: nothing put
	s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	game.handle(s, E.addN, { p1 = { 1000, 10 }, p2 = { 1100, 60 }, clear = true }, w)
	s.areas = {}
	w.streets[5] = street(5, 1, 2, 1000, 1100, { objects = 2 })
	zones.waitPut(s, w.streets[5], "add")
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil); eq(circles(s, 1050), 0)
	-- a remove pending lost
	s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	w.streets[5] = street(5, 1, 2, 1000, 1100, { hasL = true })
	zones.waitPut(s, w.streets[5], "remove")
	game.update(s, 1, w)
	eq(s.edges["1-2"].pending, true)
	w.streets[5] = nil
	w.edgesInCircle = {}
	for _ = 1, zones.MAX_TRIES + 1 do
		s.areas = {}
		s.nextSweep = 0
		game.update(s, 1, w)
		if s.edges["1-2"] == nil then break end
	end
	eq(s.edges["1-2"], nil); eq(s.stats.skipped.pending_lost, 1); eq(circles(s, 1050), 1)
	-- an add pending lost: its circle is put once too (a clear N removed before the proposal was built)
	s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 1000, 10 }, p2 = { 1100, 60 }, clear = true }, w)
	s.nextSweep = 1e9
	w.streets[5] = street(5, 1, 2, 1000, 1100)
	zones.waitPut(s, w.streets[5], "add")
	game.update(s, 1, w)
	eq(s.edges["1-2"].pending, true)
	w.streets[5] = nil
	w.edgesInCircle = {}
	for _ = 1, zones.MAX_TRIES + 1 do
		s.areas = {}
		s.nextSweep = 0
		game.update(s, 1, w)
		if s.edges["1-2"] == nil then break end
	end
	-- its circle is read once as well: the clear N may have gone before the
	-- proposal was built, and nothing else would read the street again
	eq(s.edges["1-2"], nil); eq(circles(s, 1050), 1)
end)

test("sweep: the timed sweep reads only the N zones with clear now", function()
	-- a cut N: its streets never change, the timed sweep reads none of them
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 } }, w)
	s.areas = {}
	w.streets[5] = street(5, 1, 2, 0, 100)
	w.edgesInCircle = { 5 }
	for _ = 1, 3 do
		s.nextSweep = 0
		game.update(s, 1, w)
	end
	eq(#w.readCalls, 0); eq(w.maps, 0); eq(#s.queue, 0)
	-- the same with clear now: read
	s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	s.areas = {}
	w.streets[5] = street(5, 1, 2, 0, 100)
	w.edgesInCircle = { 5 }
	s.nextSweep = 0
	game.update(s, 1, w)
	truthy(#w.readCalls > 0)
	-- removing a cut N still puts its circle (the zones.remove way)
	s, w = zones.newState(), countingWorld()
	local n = zones.addN(s, input.rect({ 0, 10 }, { 100, 60 }), false)
	s.areas = {}
	zones.remove(s, n.id)
	eq(#s.areas, 1)
end)

test("wait: a remove item dropped (another id, gone) puts its circle; an add item does not", function()
	local function circles(s, x)
		local n = 0
		for _, a in ipairs(s.areas) do if a.x == x then n = n + 1 end end
		return n
	end
	-- the id names another street now
	local s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	zones.waitPut(s, street(5, 1, 2, 1000, 1100, { hasL = true }), "remove")
	w.streets[5] = street(5, 7, 8, 3000, 3100)
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil); eq(s.stats.waitDropped, 1); eq(circles(s, 1050), 1)
	-- gone
	s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	zones.waitPut(s, street(5, 1, 2, 1000, 1100, { hasL = true }), "remove")
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil); eq(circles(s, 1050), 1)
	-- without usable ends: dropped, nothing put, no error
	s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	s.wait["1-2"] = { e = 5, n0 = 1, n1 = 2, why = "remove", tries = 0, fails = 0, next = 0, since = 0 }
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil); eq(#s.areas, 0)
	-- an add item: nothing put
	s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	zones.waitPut(s, street(5, 1, 2, 1000, 1100), "add")
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil); eq(circles(s, 1050), 0)
end)

test("wait: put as add, now a remove that leaves unsent: its circle is put", function()
	-- a safety net: zones.remove and zones.edit drop the items in the N's
	-- circle first (waitDrop), so this is an item that way missed (its ends
	-- outside that circle). The blocker is now to come off, and the street
	-- is left (objects on it)
	local s, w = zones.newState(), countingWorld()
	s.nextSweep = 1e9
	w.streets[5] = street(5, 1, 2, 1000, 1100, { hasL = true, objects = 2 })
	zones.waitPut(s, w.streets[5], "add")
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil)
	local n = 0
	for _, a in ipairs(s.areas) do if a.x == 1050 then n = n + 1 end end
	eq(n, 1)
end)

test("queue: a blocker to come off whose busy test is unreadable waits on the list", function()
	-- a clear N over a cut N: the clear N goes, the street is read once
	-- from its circle and cannot be read then; the timed sweep reads only
	-- clear N, so only the waiting list can bring it back
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 } }, w)
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	local nid = s.last.id
	local st = street(5, 1, 2, 0, 100, { hasL = true, unreadable = true })
	w.streets[5] = st
	w.edgesInCircle = { 5 }
	eq(game.handle(s, E.remove, { id = nid }, w).removed, true)
	game.update(s, 1, w)
	truthy(s.wait["1-2"]); eq(s.wait["1-2"].why, "remove")
	eq(#w.rebuilt, 0)
	-- readable again: the blocker comes off from the list
	st.unreadable = nil
	for _ = 1, 3 do
		game.update(s, zones.WAIT_DELAY, w)
		if #w.rebuilt > 0 then break end
	end
	eq(#w.rebuilt, 1); eq(w.rebuilt[1][1], 5); eq(w.rebuilt[1][2], false)
	-- an unreadable street that wants a blocker: not put (the clear N's
	-- sweep reads it again)
	s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = street(5, 1, 2, 0, 100, { unreadable = true })
	w.edgesInCircle = { 5 }
	s.nextSweep = 0
	game.update(s, 1, w)
	eq(s.wait["1-2"], nil)
	eq(s.stats.skipped.unreadable, 1)
end)

test("wait: removing or editing an N drops the items in its circle and their tries", function()
	local s = zones.newState()
	local n = zones.addN(s, input.rect({ 0, 10 }, { 100, 60 }), true)
	zones.waitPut(s, street(5, 1, 2, 0, 100), "add")
	zones.waitPut(s, street(6, 3, 4, 5000, 5100), "add")
	s.tries["1-2"] = 2; s.tries["3-4"] = 1
	-- ends that cannot be read: stays, no error
	s.wait["7-8"] = { e = 7, n0 = 7, n1 = 8, a = nil, b = userdata(), why = "add", next = 0, since = 0 }
	s.wait["9-10"] = { e = 9, n0 = 9, n1 = 10, why = "add" } -- an old item without a and b
	zones.remove(s, n.id)
	eq(s.wait["1-2"], nil); eq(s.tries["1-2"], nil)
	truthy(s.wait["3-4"]); eq(s.tries["3-4"], 1)
	truthy(s.wait["7-8"]); truthy(s.wait["9-10"])
	-- edit: both the shape before and after
	local n2 = zones.addN(s, input.rect({ 0, 10 }, { 100, 60 }), true)
	zones.waitPut(s, street(11, 11, 12, 0, 100), "add")
	zones.waitPut(s, street(13, 13, 14, 600, 700), "add")
	zones.edit(s, n2.id, "move", { i = 3, p = { 650, 70 } })
	eq(s.wait["11-12"], nil); eq(s.wait["13-14"], nil); truthy(s.wait["3-4"])
	-- nil circle, junk: nothing happens
	zones.waitDrop(s, nil); zones.waitDrop(s, { x = 0 / 0, y = 0, r = 1 })
	truthy(s.wait["3-4"])
end)

test("wait: after an N goes the blocker comes off through the list; a stray item stays harmless", function()
	local s, w = zones.newState(), countingWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 }, clear = true }, w)
	w.streets[5] = street(5, 1, 2, 0, 100, { hasL = true })
	w.edgesInCircle = { 5 }
	game.update(s, 1, w)
	game.handle(s, E.remove, { id = s.zones[1].id }, w)
	game.update(s, 1, w)
	eq(s.wait["1-2"].why, "remove")
	-- an item missed by the drop (ends far outside): taken, a keep, not rebuilt
	local s2, w2 = zones.newState(), countingWorld()
	s2.nextSweep = 1e9
	w2.streets[8] = street(8, 8, 9, 5000, 5100)
	zones.waitPut(s2, w2.streets[8], "add")
	game.update(s2, 1, w2)
	eq(#w2.rebuilt, 0); eq(s2.wait["8-9"], nil)
end)

test("town: an old state loads with clear, wait and the new counts", function()
	local old = zones.newState()
	old.wait = nil
	old.stats.sentByKey = nil; old.stats.townless = nil; old.stats.waitDropped = nil
	old.zones = { { id = 1, kind = "N", poly = input.rect({ 0, 10 }, { 100, 60 }).poly },
		{ id = 2, kind = "N", poly = input.rect({ 0, 100 }, { 100, 160 }).poly, clear = true } }
	local s = zones.load(old)
	eq(type(s.wait), "table"); eq(zones.waitCount(s), 0)
	eq(s.zones[1].clear, false); eq(s.zones[2].clear, true)
	eq(type(s.stats.sentByKey), "table"); eq(s.stats.townless, 0); eq(s.stats.waitDropped, 0)
	-- an item saved without a and b: waitDrop does not fall over, the item stays
	s.wait["1-2"] = { e = 5, n0 = 1, n1 = 2, why = "add", tries = 0, fails = 0, next = 0, since = 0 }
	zones.waitDrop(s, { x = 0, y = 0, r = 1000 })
	truthy(s.wait["1-2"])
end)

test("wait: a saved number key ties with a string key without raising", function()
	local s = zones.newState()
	s.t = 10
	s.wait["3-4"] = { e = 1, n0 = 3, n1 = 4, tries = 0, fails = 0, next = 0, since = 5 }
	s.wait[7] = { e = 2, n0 = 7, n1 = 8, tries = 0, fails = 0, next = 0, since = 5 }
	local key = zones.waitTake(s)
	eq(key, "3-4")
end)

test("game.overlay: drawn while open; closed removes every key; a change while closed draws nothing", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.add, { node = 0, radius = 300 }, w)
	game.handle(s, E.addN, { p1 = { 1000, 0 }, p2 = { 1100, 100 } }, w)
	local nId = s.zones[#s.zones].id
	local want = #game.shapes(s)
	truthy(want >= 4, "three zones' parcels and the N zone")
	local g, n = game.overlay(s, nil, w, true)
	eq(n, want); eq(g.drawn, s.revision)
	local nKey = game.DRAW_PREFIX .. nId
	truthy(w.drawn[nKey]); eq(w.drawn[nKey][2][1], game.COLORS.N[1]); eq(w.drawn[nKey][2][4], game.ALPHA)
	-- the same revision draws nothing again
	local sets = 0
	local set = w.setZone
	w.setZone = function(...) sets = sets + 1; return set(...) end
	g, n = game.overlay(s, g, w, true)
	eq(n, want); eq(sets, 0)
	-- closed: nothing of ours on the map
	g, n = game.overlay(s, g, w, false)
	eq(n, 0); eq(next(w.drawn), nil); eq(#g.keys, 0)
	-- a change while closed draws nothing
	game.handle(s, E.remove, { id = nId }, w)
	g, n = game.overlay(s, g, w, false)
	eq(n, 0); eq(sets, 0); eq(next(w.drawn), nil)
	-- opened again: the zones as they are now
	g, n = game.overlay(s, g, w, true)
	eq(n, want - 1); eq(w.drawn[nKey], nil)
	-- no state: removed as when closed
	g, n = game.overlay(nil, g, w, true)
	eq(n, 0); eq(next(w.drawn), nil)
	eq(game.color("X"), nil)
end)

test("game: dump writes one line; encode handles nan, nesting and cycles", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addN, { p1 = { 0, 10 }, p2 = { 100, 60 } }, w)
	local lines = {}
	local last = game.handle(s, E.dump, { seq = 3 }, w, function(l) lines[#lines + 1] = l end)
	eq(#lines, 1); truthy(lines[1]:find("^%[EasyZoning%] dump {")); truthy(not lines[1]:find("\n"))
	eq(last.op, "dump"); eq(last.seq, 3)
	eq(game.encode({ 1, 2.5, 0 / 0 }), "[1,2.50,null]")
	eq(game.encode({ b = true, a = "x" }), '{"a":"x","b":true}')
	local cyc = {}; cyc.self = cyc
	truthy(game.encode(cyc):find('"..."', 1, true))
	eq(game.encode(userdata()), "null")
	eq(game.handle(s, E.dump, {}, w), s.last, "no log function: no line, no error")
end)

------------------------------------------------------------------------
-- 15: the window's controller (content/gui/easy_zoning/controller.lua)
------------------------------------------------------------------------

local ctl = require("hummer_easy_zoning::/gui/easy_zoning/controller.lua")

-- the controller's readers on a stand-in world (the layer script passes
-- the game's)
local function readersOf(w, extra)
	local r = { readNet = w.readNet, readBuildings = w.readBuildings, nearestNode = world.nearestNode,
		gameTime = w.gameTime }
	for k, v in pairs(extra or {}) do r[k] = v end
	return r
end

-- a controller with the zones of a state that has one auto group (ids
-- 1-3, junction 0) and one N zone (its id the fourth return)
local function ctlWithZones()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.add, { node = 0, radius = 300 }, w)
	game.handle(s, E.addN, { p1 = { 1000, 1000 }, p2 = { 1100, 1050 } }, w)
	local c = ctl.new(readersOf(w))
	ctl.setZones(c, s.zones)
	return c, s, w, s.zones[#s.zones].id
end

-- pick at p, then the click that sets the centre: size mode
local function toSize(c, p)
	if c.mode ~= "pick" then ctl.setMode(c, "pick") end
	ctl.move(c, p)
	ctl.click(c, p)
	return c.mode
end

test("controller: new, snap toggle, nil zones; no readers or raising readers give no preview", function()
	local c = ctl.new()
	eq(c.mode, "idle"); eq(c.size, 300); eq(c.snap, true)
	eq(ctl.setSnap(c), false); eq(ctl.setSnap(c), true); eq(ctl.setSnap(c, false), false)
	ctl.setZones(c, nil); eq(#c.zones, 0)
	ctl.setZones(c, userdata()); eq(#c.zones, 0)
	eq(ctl.click(c, { 1, 2 }), false, "idle off every zone: the click goes to the map")
	eq(ctl.press(c, { 1, 2 }, 20), false)
	eq(ctl.right(c, { 1, 2 }, 20, 1), false)
	eq(ctl.double(c, { 1, 2 }, 20), false)
	eq(ctl.back(c, 1), false, "idle: the back closes the window")
	-- no readers: pick finds nothing and says so
	eq(ctl.setMode(c, "pick"), "pick")
	eq(ctl.move(c, { 0, 0 }), false)
	eq(c.made, nil); eq(c.why, "no_node"); eq(c.preview.why, "no_reader"); eq(#ctl.shapes(c), 0)
	-- readers that raise: no preview, no error
	local bad = ctl.new({ readNet = function() error("gone") end, readBuildings = function() error("gone") end,
		nearestNode = function() error("gone") end, clock = function() error("gone") end })
	ctl.setMode(bad, "pick")
	eq(ctl.move(bad, { 0, 0 }), false); eq(bad.made, nil); eq(bad.why, "no_node")
	eq(ctl.move(bad, userdata()), false)
	-- a bad point in pick is refused
	local used, ev = ctl.click(c, { "x", nil })
	eq(used, true); eq(ev, nil); eq(c.why, "bad_point"); eq(c.mode, "pick")
	eq(ctl.whyKey(c.why), "EZ_WHY_BAD_POINT")
	eq(ctl.whyKey("strange"), ctl.WHY_OTHER); eq(ctl.whyKey(nil), nil)
	eq(ctl.whyKey("overlap"), "EZ_WHY_OVERLAP"); eq(ctl.whyKey("stale"), "EZ_WHY_STALE")
	eq(ctl.whyKey("no_commercial"), "EZ_WHY_NO_COMMERCIAL"); eq(ctl.whyKey("merge_failed"), "EZ_WHY_MERGE_FAILED")
end)

test("controller: PASS_PRESS: the press is the camera's by default; false claims it in pick, size and N", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "pick")
	eq(ctl.press(c, { 5, 5 }, 20), false, "the press is the camera's")
	ctl.PASS_PRESS = false
	local ok, err = pcall(function()
		eq(ctl.press(c, { 5, 5 }, 20), true, "claimed with PASS_PRESS false")
		eq(toSize(c, { 1, 1 }), "size"); eq(ctl.press(c, { 5, 5 }, 20), true)
		-- a polygon's press is never a draft's, so only PASS_PRESS claims it
		local n = ctl.new(); ctl.setMode(n, "N"); ctl.setShape(n, "poly")
		eq(n.mode, "draw"); eq(ctl.press(n, { 5, 5 }, 20), true)
		eq(n.draft, nil, "the press starts no polygon")
		eq(ctl.press(ctl.new(), { 5, 5 }, 20), false, "idle never claims")
	end)
	ctl.PASS_PRESS = true
	if not ok then error(err, 0) end
	eq(ctl.press(c, { 5, 5 }, 20), false, "back to the default")
end)

test("controller pick: a small read per move; the big read and a build only when the junction changes", function()
	local w = fakeWorld()
	local c = ctl.new(readersOf(w))
	eq(ctl.setMode(c, "pick"), "pick")
	ctl.move(c, { 10, 5 })
	eq(c.rebuilt, 1); eq(c.pickAt.node, 0); eq(c.made.ok, true)
	eq(#w.netR, 2); eq(w.netR[1], ctl.SMALL_R); near(w.netR[2], ctl.FIRST_R); near(ctl.FIRST_R, 1131.37, 0.01)
	eq(#w.buildR, 1); near(w.buildR[1], ctl.FIRST_R)
	near(ctl.BIG_R, 2828.43, 0.01)
	near(c.preview.readR, ctl.FIRST_R); eq(c.preview.edges, 4); eq(c.preview.buildings, 4)
	eq(ctl.SMALL_R, input.SNAP_M + 15)
	near(c.preview.d, math.sqrt(125)); eq(c.preview.radius, 300); eq(c.preview.node, 0)
	eq(c.preview.why, nil, "a made preview has no refusal"); eq(c.why, nil)
	-- the same junction: only the distance changes
	ctl.move(c, { 20, 5 })
	eq(c.rebuilt, 1, "same junction: not built again"); eq(#w.netR, 3); eq(w.netR[3], ctl.SMALL_R); eq(#w.buildR, 1)
	near(c.preview.d, math.sqrt(425))
	-- the three zones in their colours
	local sh = ctl.shapes(c)
	eq(#sh, #c.made.parts); eq(sh[1].key, "z1")
	for _, x in ipairs(sh) do truthy(x.color and #x.poly >= 3, x.key) end
	-- out of SNAP_M: the place itself is the centre
	ctl.move(c, { 100, 100 })
	eq(c.why, nil); eq(c.rebuilt, 2); eq(c.pickAt.free, true); eq(c.preview.node, nil)
	-- back on the junction: built again
	ctl.move(c, { 5, 5 }); eq(c.rebuilt, 3)
	-- the preview the probe reads: plain, the uses of the four parcels
	local v = ctl.view(c)
	eq(v.preview.node, 0); eq(#v.preview.uses, 4); eq(v.rebuilt, 3)
	local n = { R = 0, C = 0, I = 0 }
	for _, u in ipairs(v.preview.uses) do n[u] = (n[u] or 0) + 1 end
	eq(n.R, 2); eq(n.C, 1); eq(n.I, 1)
end)

test("controller pick: a town that has a zone is refused before the big read and never sized", function()
	local s, w = zones.newState(), fakeWorld()
	eq(game.handle(s, E.add, { node = 0, radius = 300, town = 17 }, w).ok, true)
	w.netR, w.buildR = {}, {}
	local c = ctl.new(readersOf(w)); ctl.setZones(c, s.zones)
	local asked
	c.townAt = function(p) asked = p; return 17 end
	ctl.setMode(c, "pick"); ctl.move(c, { 3, 3 })
	eq(asked[1], 0, "the town at the junction"); eq(asked[2], 0)
	eq(c.why, "town_has_zone"); eq(c.whyTown, 17); eq(c.made, nil); eq(c.rebuilt, 0)
	eq(#w.netR, 1, "only the small read"); eq(#w.buildR, 0)
	eq(#ctl.shapes(c), 0)
	eq((ctl.message(c, function() return "Oakham" end)), "EZ_WHY_TOWN_HAS_ZONE")
	local used, ev = ctl.click(c, { 3, 3 })
	eq(used, true); eq(ev, nil); eq(c.mode, "pick", "not sized")
	-- another town is free
	c.townAt = function() return 18 end
	ctl.setMode(c, "idle")
	eq(toSize(c, { 3, 3 }), "size"); eq(c.made.ok, true); eq(c.whyTown, nil)
end)

-- a cross at the origin whose east street runs on through node 10 (two
-- streets meet) to its end, node 1
local function crossAndBend()
	local f = nets.cross()
	f.nodes[10] = { 200, 0 }
	f.edges[1] = { id = 1, a = 0, b = 10 }
	f.edges[#f.edges + 1] = { id = 11, a = 10, b = 1 }
	return f
end

-- where fewer than three streets meet, the place clicked is the centre,
-- not the street's point near it
test("controller pick: a click on a street's bend or end sets the centre there; the next junction is sized and sent once", function()
	local c = ctl.new(readersOf(fakeWorld(crossAndBend())))
	for i, p in ipairs({ { 205, 5 }, { 395, 5 } }) do
		ctl.setMode(c, "pick"); ctl.move(c, p)
		eq(c.pickAt.node, nil, "not the street's point"); eq(c.pickAt.center[1], p[1]); eq(c.pickAt.center[2], p[2])
		local used, ev = ctl.click(c, p)
		eq(used, true, "the click is the tool's"); eq(ev, nil); eq(c.sent, 0); eq(c.mode, "size")
		ctl.back(c, 100 * i); eq(c.mode, "idle")
	end
	ctl.setMode(c, "pick")
	ctl.move(c, { 5, 5 }); eq(c.why, nil)
	local used, ev = ctl.click(c, { 5, 5 })
	eq(used, true); eq(ev, nil); eq(c.mode, "size"); eq(c.pickAt.node, 0)
	used, ev = ctl.click(c, { 300, 0 })
	eq(ev.name, E.add); eq(ev.param.node, 0); eq(ev.param.radius, 300)
	eq(c.sent, 1); eq(c.mode, "idle")
end)

test("controller pick: right and Esc leave at once after a click that set nothing", function()
	local c = ctl.new(readersOf(fakeWorld(crossAndBend())))
	-- a town that has its zones takes no centre
	c.townAt = function() return 17 end
	ctl.setZones(c, { { id = 1, kind = "auto", town = 17 } })
	for _, leave in ipairs({ function() return ctl.right(c, { 205, 5 }, 20, 1) end, function() return ctl.back(c, 100) end }) do
		eq(toSize(c, { 205, 5 }), "pick")
		eq(leave(), true); eq(c.mode, "idle"); eq(c.pickAt, nil); eq(c.why, nil)
	end
	eq(c.sent, 0)
end)

-- a reason another size may take away goes on to size, as before; one that
-- holds at every size does not
test("controller pick: which refusals of the first build still set the centre", function()
	local make = require(P .. "make.lua")
	local build = make.build
	local function tried(fn)
		make.build = fn
		local c = ctl.new(readersOf(fakeWorld()))
		local ok, mode = pcall(toSize, c, { 1, 1 })
		make.build = build
		truthy(ok, tostring(mode))
		eq(c.sent, 0)
		return mode, c.why
	end
	for why, want in pairs({ no_commercial = "size", no_industrial = "size", empty = "size", degenerate = "size",
			merge_failed = "size", not_junction = "pick", no_node = "pick", bad_input = "pick", other = "pick" }) do
		local mode, got = tried(function(_, node) return { ok = false, why = why, node = node } end)
		eq(mode, want, why); eq(got, why)
	end
	local mode, why = tried(function() error("a build that raises") end)
	eq(mode, "pick", "a build that raises"); eq(why, "other")
	eq((tried(build)), "size", "a made preview")
	-- the same from the buildings of a real build
	for use, want in pairs({ C = "no_commercial", I = "no_industrial" }) do
		local w = fakeWorld()
		for i = #w.buildings, 1, -1 do
			if w.buildings[i].use == use then table.remove(w.buildings, i) end
		end
		local c = ctl.new(readersOf(w))
		eq(toSize(c, { 1, 1 }), "size", want); eq(c.why, want)
	end
end)

test("controller previewAt: the probe's preview on a controller of its own", function()
	local w = fakeWorld()
	local c = ctl.new(readersOf(w))
	local pv = ctl.previewAt(c, { 2, 2 }, 340)
	eq(pv.node, 0); eq(pv.radius, 350); truthy(pv.made); eq(pv.center[1], 0); eq(pv.center[2], 0)
	eq(pv.made.ok, true); eq(pv.why, nil, "made: no why")
	eq(c.mode, "idle"); eq(c.rebuilt, 0); eq(c.preview, nil, "the window's state is left alone")
	eq(ctl.previewAt(c, { "x" }).why, "bad_point")
	pv = ctl.previewAt(c, { 500, 500 })
	eq(pv.free, true); eq(pv.center[1], 500); eq(pv.node, nil, "off the junctions: the place itself")
	eq(ctl.previewAt(c, { 2, 2 }).radius, 300, "without r: the default size")
end)

test("controller: a preview slower than SLOW_MS is logged once with its time", function()
	local function run(times)
		local i, lines = 0, {}
		local c = ctl.new(readersOf(fakeWorld(), {
			clock = function() i = i + 1; return times[i] end,
			log = function(l) lines[#lines + 1] = l end }))
		ctl.setMode(c, "pick"); ctl.move(c, { 1, 1 })
		return c, lines
	end
	local c, lines = run({ 0, 52000 })
	eq(c.preview.ms, 52); eq(#lines, 1); eq(lines[1], "preview slow 52.0")
	c, lines = run({ 0, 10000 })
	eq(c.preview.ms, 10); eq(#lines, 0, "under SLOW_MS: no line")
	c, lines = run({})
	eq(c.preview.ms, nil); eq(#lines, 0, "no clock: no time")
	eq(ctl.SLOW_MS, 50)
end)

test("controller size: R from the distance in steps of 50 within 100..2000; built only when R moves", function()
	local w = fakeWorld()
	local c = ctl.new(readersOf(w))
	eq(toSize(c, { 2, 0 }), "size"); eq(c.size, 300)
	local n, reads = c.rebuilt, #w.netR
	ctl.move(c, { 0, 0 }); eq(c.size, 100); eq(c.rebuilt, n + 1)
	ctl.move(c, { 800, 0 }); eq(c.size, 800); eq(c.rebuilt, n + 2)
	ctl.move(c, { 0, 810 }); eq(c.size, 800); eq(c.rebuilt, n + 2, "same R: not built again")
	ctl.move(c, { 324, 0 }); eq(c.size, 300)
	ctl.move(c, { 326, 0 }); eq(c.size, 350); eq(c.rebuilt, n + 4)
	near(c.preview.d, 326); eq(c.preview.radius, 350)
	eq(#w.buildR, 1, "the first read is kept for every size up to 800"); eq(#w.netR, reads, "no read while sizing")
	eq(ctl.view(c).size, 350)
	-- past 800 one more read, out to the largest square; then none again
	ctl.move(c, { 850, 0 }); eq(c.size, 850)
	eq(#w.buildR, 2); near(w.buildR[2], ctl.BIG_R); eq(#w.netR, reads + 1); near(w.netR[#w.netR], ctl.BIG_R)
	near(c.preview.readR, ctl.BIG_R)
	ctl.move(c, { 5000, 0 }); eq(c.size, 2000, "held at the largest")
	ctl.move(c, { 300, 0 }); eq(c.size, 300)
	ctl.move(c, { 1500, 0 }); eq(c.size, 1500)
	eq(#w.buildR, 2, "the big read is kept for every size after"); eq(#w.netR, reads + 1)
	-- leaving size resets it
	ctl.cancel(c); eq(c.size, 300); eq(c.pickAt, nil)
end)

test("controller size: a new junction starts from the first read again", function()
	local w = fakeWorld()
	local c = ctl.new(readersOf(w))
	eq(toSize(c, { 2, 0 }), "size")
	ctl.move(c, { 1200, 0 }); eq(c.size, 1200); near(c.pickAt.readR, ctl.BIG_R)
	ctl.cancel(c)
	eq(toSize(c, { 2, 0 }), "size"); near(c.pickAt.readR, ctl.FIRST_R)
end)

-- a controller with a clock the test moves (microseconds, as the layer's)
local function settleCtl(w)
	local clk = { t = 0 }
	local c = ctl.new(readersOf(w or fakeWorld(), { clock = function() return clk.t end }))
	return c, clk
end

test("controller settle: up to SETTLE_R every R builds at once; past it the build waits SETTLE_S, then once", function()
	eq(ctl.SETTLE_R, 800); eq(ctl.SETTLE_S, 0.2)
	local w = fakeWorld()
	local c, clk = settleCtl(w)
	eq(toSize(c, { 2, 0 }), "size")
	local n = c.rebuilt
	ctl.move(c, { 500, 0 }); eq(c.size, 500); eq(c.rebuilt, n + 1); eq(c.pending, nil)
	ctl.move(c, { 800, 0 }); eq(c.size, 800); eq(c.rebuilt, n + 2, "800 itself is at once"); eq(c.pending, nil)
	eq(ctl.settle(c), false, "nothing waits"); eq(c.rebuilt, n + 2)
	-- past 800: the size follows the mouse, the preview stays as built
	clk.t = 1000
	ctl.move(c, { 1000, 0 }); eq(c.size, 1000); eq(c.rebuilt, n + 2); eq(c.pending, 1000)
	eq(c.preview.radius, 800); eq(c.preview.pending, true); eq(#w.buildR, 1, "no big read while waiting")
	clk.t = 50000
	ctl.move(c, { 1500, 0 }); clk.t = 100000
	ctl.move(c, { 2000, 0 }); eq(c.size, 2000); eq(c.rebuilt, n + 2); eq(c.pending, 100000)
	eq(ctl.view(c).preview.pending, true); eq(ctl.view(c).preview.radius, 800)
	-- not yet SETTLE_S since the last change
	clk.t = 100000 + 199999
	eq(ctl.settle(c), false); eq(c.rebuilt, n + 2)
	clk.t = 100000 + 200000
	eq(ctl.settle(c), true); eq(c.rebuilt, n + 3); eq(c.pending, nil)
	eq(c.preview.radius, 2000); eq(c.preview.pending, nil); near(c.preview.readR, ctl.BIG_R)
	eq(#w.buildR, 2, "the big read once, with the build")
	clk.t = 900000
	eq(ctl.settle(c), false, "built: nothing more"); eq(ctl.settle(c), false); eq(c.rebuilt, n + 3)
	-- the same R again builds nothing, waits for nothing
	ctl.move(c, { 0, 2010 }); eq(c.rebuilt, n + 3); eq(c.pending, nil)
end)

test("controller settle: crossing 800 builds at once below it; back to the size on the map drops the wait", function()
	local c, clk = settleCtl()
	eq(toSize(c, { 2, 0 }), "size")
	local n = c.rebuilt
	clk.t = 10
	ctl.move(c, { 1200, 0 }); eq(c.rebuilt, n); eq(c.pending, 10)
	-- down to 700: built at once, the wait gone
	ctl.move(c, { 700, 0 }); eq(c.size, 700); eq(c.rebuilt, n + 1); eq(c.pending, nil)
	eq(c.preview.radius, 700); eq(c.preview.pending, nil)
	clk.t = 10 ^ 7
	eq(ctl.settle(c), false); eq(c.rebuilt, n + 1)
	-- up again past 800 waits; settle builds it
	ctl.move(c, { 900, 0 }); eq(c.rebuilt, n + 1); eq(c.pending, 10 ^ 7)
	clk.t = 10 ^ 7 + 300000
	eq(ctl.settle(c), true); eq(c.rebuilt, n + 2); eq(c.preview.radius, 900)
	-- to 1100 and back to 900 before the wait is up: the map shows 900 already
	ctl.move(c, { 1100, 0 }); eq(c.pending, 10 ^ 7 + 300000); eq(c.preview.pending, true)
	ctl.move(c, { 900, 0 }); eq(c.size, 900); eq(c.pending, nil); eq(c.preview.pending, nil); eq(c.rebuilt, n + 2)
	clk.t = 10 ^ 8
	eq(ctl.settle(c), false); eq(c.rebuilt, n + 2)
	-- 700 built, out to 1100 and back to 700 before the wait is up: nothing to build
	ctl.move(c, { 700, 0 }); eq(c.rebuilt, n + 3)
	ctl.move(c, { 1100, 0 }); eq(c.pending, 10 ^ 8)
	ctl.move(c, { 700, 0 }); eq(c.pending, nil); eq(c.preview.pending, nil); eq(c.rebuilt, n + 3)
end)

test("controller settle: the confirming click builds a waiting size first; the add carries it", function()
	local w = fakeWorld()
	local c, clk = settleCtl(w)
	c.townAt = function() return 17 end
	eq(toSize(c, { 2, 0 }), "size")
	local n = c.rebuilt
	clk.t = 5
	ctl.move(c, { 1500, 0 }); eq(c.rebuilt, n); eq(c.pending, 5)
	-- the click comes at once (no settle in between)
	local used, ev = ctl.click(c, { 1500, 0 })
	eq(used, true); eq(c.rebuilt, n + 1, "built before the check"); eq(c.pending, nil)
	truthy(ev, "the build at 1500 is ok: sent"); eq(ev.name, E.add); eq(ev.param.radius, 1500)
	eq(c.mode, "idle")
	-- a click at the size already built and nothing waiting builds nothing more
	eq(toSize(c, { 2, 0 }), "size")
	local m = c.rebuilt
	ctl.move(c, { 300, 0 })
	used, ev = ctl.click(c, { 300, 0 })
	eq(c.rebuilt, m, "300 is built, not waiting"); eq(ev.param.radius, 300)
end)

test("controller settle: a waiting size that makes nothing is refused on the click with its own build", function()
	local w = fakeWorld()
	local c, clk = settleCtl(w)
	eq(toSize(c, { 2, 0 }), "size")
	eq(c.made.ok, true)
	clk.t = 1
	ctl.move(c, { 1500, 0 }); eq(c.pending, 1)
	-- the town loses its commercial buildings before the click: the old ok
	-- build must not be the one checked
	w.buildings = { { entity = 1, x = 150, y = 150, use = "R", cap = 40 }, { entity = 3, x = -150, y = -150, use = "I", cap = 20 } }
	c.pickAt.readR = 0 -- the next build reads again
	local used, ev = ctl.click(c, { 1500, 0 })
	eq(used, true); eq(ev, nil); eq(c.made.ok, false); eq(c.why, "no_commercial"); eq(c.mode, "size"); eq(c.sent, 0)
end)

test("controller settle: no clock builds at once; nil or taken pickAt and leaving size drop the wait", function()
	-- no clock: nothing waits on a time never read
	local c = ctl.new(readersOf(fakeWorld()))
	eq(toSize(c, { 2, 0 }), "size")
	local n = c.rebuilt
	ctl.move(c, { 1500, 0 }); eq(c.rebuilt, n + 1); eq(c.pending, nil); eq(c.preview.radius, 1500)
	-- a clock that raises or gives no number: the same
	local bad = ctl.new(readersOf(fakeWorld(), { clock = function() error("gone") end }))
	eq(toSize(bad, { 2, 0 }), "size")
	n = bad.rebuilt
	ctl.move(bad, { 1500, 0 }); eq(bad.rebuilt, n + 1); eq(bad.pending, nil)
	local str = ctl.new(readersOf(fakeWorld(), { clock = function() return "x" end }))
	eq(toSize(str, { 2, 0 }), "size")
	n = str.rebuilt
	ctl.move(str, { 1500, 0 }); eq(str.rebuilt, n + 1); eq(str.pending, nil)
	-- the clock gone after the wait began: settle builds at once
	local d, dclk = settleCtl()
	eq(toSize(d, { 2, 0 }), "size")
	n = d.rebuilt
	ctl.move(d, { 1500, 0 }); eq(d.pending, 0)
	d.read.clock = nil
	eq(ctl.settle(d), true); eq(d.rebuilt, n + 1); eq(d.pending, nil)
	-- leaving size (cancel): pickAt nil, the wait dropped, nothing built
	local e, eclk = settleCtl()
	eq(toSize(e, { 2, 0 }), "size")
	ctl.move(e, { 1500, 0 }); eq(e.pending, 0)
	ctl.cancel(e); eq(e.pending, nil); eq(e.pickAt, nil); eq(e.madeSize, nil)
	n = e.rebuilt
	eclk.t = 10 ^ 7
	eq(ctl.settle(e), false); eq(e.rebuilt, n)
	-- a wait left on a taken junction or another mode is dropped, not built
	local f, fclk = settleCtl()
	eq(toSize(f, { 2, 0 }), "size")
	ctl.move(f, { 1500, 0 }); eq(f.pending, 0)
	f.pickAt.taken = true
	n = f.rebuilt
	fclk.t = 10 ^ 7
	eq(ctl.settle(f), false); eq(f.pending, nil); eq(f.rebuilt, n); eq(f.preview.pending, nil)
	local g, gclk = settleCtl()
	eq(toSize(g, { 2, 0 }), "size")
	ctl.move(g, { 1500, 0 })
	g.mode = "pick"
	gclk.t = 10 ^ 7
	eq(ctl.settle(g), false); eq(g.pending, nil)
	local h = settleCtl()
	eq(toSize(h, { 2, 0 }), "size")
	ctl.move(h, { 1500, 0 })
	h.pickAt = nil
	eq(ctl.settle(h), false); eq(h.pending, nil)
	-- a fresh controller: nothing waits
	eq(ctl.settle(ctl.new()), false)
end)

test("controller settle: while waiting the grey square keeps the size it was built for", function()
	local w = fakeWorld()
	w.buildings = { { entity = 1, x = 150, y = 150, use = "R", cap = 40 }, { entity = 3, x = -150, y = -150, use = "I", cap = 20 } }
	local c, clk = settleCtl(w)
	eq(toSize(c, { 1, 1 }), "size"); eq(c.made.ok, false)
	ctl.move(c, { 700, 0 }); eq(c.size, 700)
	clk.t = 1
	ctl.move(c, { 1500, 0 }); eq(c.size, 1500); eq(c.pending, 1)
	local sh = ctl.shapes(c)
	eq(#sh, 1); eq(sh[1].key, "grey")
	for _, q in ipairs(sh[1].poly) do near(math.sqrt(q[1] ^ 2 + q[2] ^ 2), math.sqrt(2) * 700, 1e-6) end
	clk.t = 300001
	eq(ctl.settle(c), true)
	for _, q in ipairs(ctl.shapes(c)[1].poly) do near(math.sqrt(q[1] ^ 2 + q[2] ^ 2), math.sqrt(2) * 1500, 1e-6) end
end)

test("controller previewAt: immediate past SETTLE_R, even with a clock; plainPreview has the read and pending", function()
	local w = fakeWorld()
	local c = settleCtl(w)
	local pv = ctl.previewAt(c, { 2, 0 }, 2000)
	eq(pv.radius, 2000); eq(pv.pending, nil); near(pv.readR, ctl.BIG_R)
	local plain = ctl.plainPreview(pv)
	eq(plain.radius, 2000); near(plain.readR, ctl.BIG_R); eq(plain.edges, pv.edges); eq(plain.buildings, 4)
	eq(plain.pending, nil); eq(plain.made, nil, "no polygons in the plain copy")
	eq(ctl.plainPreview({ radius = 900, pending = true, readR = 1131, edges = 4, buildings = 2 }).pending, true)
	eq(ctl.plainPreview(nil), nil); eq(ctl.plainPreview(userdata()), nil); eq(ctl.plainPreview("x"), nil)
	local empty = ctl.plainPreview({})
	eq(empty.readR, nil); eq(empty.pending, nil); eq(empty.uses, nil)
end)

test("layer.script.lua: the step asks controller.settle only while a size waits, in a join, and redraws when built", function()
	local fh = assert(io.open(root .. "/content/gui/easy_zoning/layer.script.lua"))
	local script = fh:read("*a"); fh:close()
	local i = script:find("if c.pending then", 1, true)
	truthy(i, "the step checks the wait first")
	local j = script:find("pcall(controller.settle, c)", i, true)
	truthy(j and j - i < 200, "settle in the join under the check")
	truthy(script:find("elseif built then drawMarks(); redraw() end", j, true))
	-- in the onStep, not the timer (0.25 s would round the wait up)
	local step = script:find("react.onStep(function()", 1, true)
	local timer = script:find("react.onStepTimer(function()", step, true)
	truthy(step < i and i < timer)
end)

test("controller previewAt: r past 800 reads out to the largest square; the window's own read is left alone", function()
	local w = fakeWorld()
	local c = ctl.new(readersOf(w))
	local pv = ctl.previewAt(c, { 2, 0 }, 1500)
	eq(pv.radius, 1500); near(pv.readR, ctl.BIG_R); eq(pv.buildings, 4)
	near(w.buildR[1], ctl.FIRST_R); near(w.buildR[2], ctl.BIG_R)
	pv = ctl.previewAt(c, { 2, 0 }, 500)
	eq(pv.radius, 500); near(pv.readR, ctl.FIRST_R)
	eq(c.pickAt, nil)
end)

test("controller size: a size that makes nothing shows the grey square and sends nothing", function()
	local w = fakeWorld()
	w.buildings = { { entity = 1, x = 150, y = 150, use = "R", cap = 40 }, { entity = 3, x = -150, y = -150, use = "I", cap = 20 } }
	local c = ctl.new(readersOf(w))
	eq(toSize(c, { 1, 1 }), "size")
	eq(c.made.ok, false); eq(c.why, "no_commercial"); eq(c.preview.why, "no_commercial")
	eq(ctl.whyKey(c.why), "EZ_WHY_NO_COMMERCIAL")
	local sh = ctl.shapes(c)
	eq(#sh, 1); eq(sh[1].key, "grey"); eq(sh[1].color, ctl.GREY); eq(#sh[1].poly, 4)
	-- the square of side 2R around the centre (turned by the build's angle)
	for _, q in ipairs(sh[1].poly) do near(math.sqrt(q[1] ^ 2 + q[2] ^ 2), math.sqrt(2) * 300, 1e-6) end
	local used, ev = ctl.click(c, { 300, 0 })
	eq(used, true); eq(ev, nil); eq(c.mode, "size", "another size may make the zones"); eq(c.sent, 0)
end)

-- 19: Ctrl turns the preview, Shift swaps commercial and industrial
local function partsOf(m)
	local out = {}
	for _, p in ipairs(m.parts) do out[#out + 1] = { p.use, p.poly } end
	return game.encode(out)
end

test("controller size: a turn and a swap change the preview, stay over sizes, and the zones made are the preview's (junction and free)", function()
	for _, centre in ipairs({ { 0, 0 }, { 100, 100 } }) do
		local s, w = zones.newState(), fakeWorld()
		local c = ctl.new(readersOf(w))
		eq(toSize(c, centre), "size")
		ctl.move(c, { centre[1] + 300, centre[2] })
		eq(c.made.ok, true, c.why); eq(c.option, nil); eq(c.preview.chosen, false)
		local first = c.made.plan.pick.option
		eq(c.preview.option, first)
		local reads, before, made = #w.netR + #w.buildR, partsOf(c.made), c.made
		eq(ctl.turn(c, "rotate"), true)
		eq(c.option, assign.rotate(first)); eq(c.preview.option, c.option); eq(c.preview.chosen, true)
		truthy(c.made ~= made and partsOf(c.made) ~= before, "another preview to draw")
		eq(ctl.turn(c, "swap"), true)
		local want = assign.swap(assign.rotate(first))
		eq(c.option, want)
		eq(#w.netR + #w.buildR, reads, "streets and buildings are not read again")
		-- another size keeps the way
		ctl.move(c, { centre[1] + 400, centre[2] })
		eq(c.size, 400); eq(c.made.plan.pick.option, want); eq(ctl.view(c).preview.option, want)
		eq(ctl.view(c).option, want); eq(ctl.view(c).preview.chosen, true)
		local shown = partsOf(c.made)
		local used, ev = ctl.click(c, { centre[1] + 400, centre[2] })
		eq(used, true); eq(ev.name, E.add); eq(ev.param.option, want)
		eq(game.handle(s, ev.name, ev.param, w).ok, true)
		local out = {}
		for _, z in ipairs(s.zones) do out[#out + 1] = { z.parcels[1].use, z.parcels[1].poly } end
		eq(game.encode(out), shown)
		-- the next one is the buildings' again
		eq(c.option, nil)
		toSize(c, centre); ctl.move(c, { centre[1] + 300, centre[2] })
		eq(c.preview.option, first); eq(c.preview.chosen, false)
	end
end)

test("controller size: no key pressed sends no option; cancel, back, another mode and a selection forget the way", function()
	local c = ctlWithZones()
	c.zones = {}
	toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
	local _, ev = ctl.click(c, { 300, 0 })
	eq(ev.param.option, nil)
	for name, leave in pairs({ cancel = ctl.cancel, close = ctl.close,
		other = function(x) ctl.setMode(x, "R") end, select = function(x) ctl.select(x, 1) end,
		right = function(x) ctl.right(x, { 300, 0 }, 20, 1) end }) do
		ctl.setMode(c, "idle")
		toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
		eq(ctl.turn(c, "rotate"), true, name); truthy(c.option, name)
		leave(c)
		eq(c.option, nil, name); eq(ctl.turn(c, "rotate"), false, name); eq(ctl.tip(c), false, name)
	end
end)

test("controller size: a waiting size is built with the turn; four turns come back", function()
	local t = 0
	local w = fakeWorld()
	local c = ctl.new(readersOf(w, { clock = function() return t end }))
	toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
	ctl.move(c, { 1200, 0 })
	truthy(c.pending)
	eq(ctl.turn(c, "rotate"), true)
	eq(c.pending, nil); eq(c.madeSize, 1200); eq(c.made.plan.pick.chosen, true)
	eq(ctl.settle(c), false)
	local at = c.option
	for _ = 1, 4 do eq(ctl.turn(c, "rotate"), true) end
	eq(c.option, at)
	eq(ctl.turn(c, "mirror"), false); eq(ctl.turn(c, nil), false); eq(c.option, at)
	eq(ctl.turn(nil, "rotate"), false); eq(ctl.keys(nil, true, true), false); eq(ctl.tip(nil), false)
end)

test("controller keys: a held key counts once, one held on the way into size not before it is let go, none outside size", function()
	local c = ctl.new(readersOf(fakeWorld()))
	eq(ctl.keys(c, true, true), false, "idle")
	ctl.setMode(c, "pick"); ctl.move(c, { 0, 0 })
	eq(ctl.keys(c, true, false), false, "pick")
	toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
	local first = c.preview.option
	eq(ctl.keys(c, true, false), false, "held since before"); eq(ctl.keys(c, true, false), false)
	eq(c.option, nil)
	eq(ctl.keys(c, false, false), false)
	eq(ctl.keys(c, true, false), true); eq(ctl.keys(c, true, false), false); eq(ctl.keys(c, true, false), false)
	eq(c.option, assign.rotate(first))
	eq(ctl.keys(c, true, true), true, "Shift while Ctrl is held"); eq(c.option, assign.swap(assign.rotate(first)))
	eq(ctl.keys(c, false, true), false)
	-- a key that cannot be read is not pressed
	eq(ctl.keys(c, nil, nil), false); eq(ctl.keys(c, 1, "x"), false)
	eq(ctl.keys(c, true, false), true)
	-- the next centre starts afresh: still held, it does not turn
	ctl.click(c, { 300, 0 })
	toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
	eq(ctl.keys(c, true, false), false); eq(c.option, nil)
end)

test("controller size: where nothing is made for want of a use the keys do nothing and no tip shows", function()
	local w = fakeWorld()
	w.buildings = { { entity = 1, x = 150, y = 150, use = "R", cap = 40 } }
	local c = ctl.new(readersOf(w))
	toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
	eq(c.mode, "size"); eq(c.why, "no_commercial")
	local made = c.made
	eq(ctl.keys(c, false, false), false); eq(ctl.keys(c, true, true), false)
	eq(ctl.turn(c, "rotate"), false); eq(c.made, made); eq(c.option, nil); eq(ctl.tip(c), false)
end)

test("controller size: a way whose homes do not merge is passed over; from one Ctrl goes on, Shift stays; none leaves it as it was", function()
	local real = split.mergeParcels
	local ok, err = pcall(function()
		local w = fakeWorld()
		local c = ctl.new(readersOf(w))
		toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
		eq(ctl.tip(c), true)
		local first = c.preview.option
		local parcels = c.made.parcels
		-- the ways not in good cannot merge: told by the pair of homes
		local good
		local function key(a, b)
			local x, y = game.encode(a), game.encode(b)
			return x < y and x .. y or y .. x
		end
		split.mergeParcels = function(a, b)
			for o in pairs(good) do
				local way, res = assign.OPTIONS[o], {}
				for i = 1, 4 do if i ~= way.com and i ~= way.ind then res[#res + 1] = parcels[i] end end
				if key(res[1], res[2]) == key(a, b) then return real(a, b) end
			end
			return nil, "gap"
		end
		local two = assign.rotate(assign.rotate(first))
		good = { [first] = true, [two] = true }
		eq(ctl.turn(c, "rotate"), true); eq(c.option, two); eq(c.made.ok, true)
		-- none but the present one
		good = { [two] = true }
		local made, pv = c.made, c.preview
		eq(ctl.turn(c, "rotate"), false)
		eq(c.option, two); eq(c.made, made); eq(c.preview, pv); eq(c.why, nil)
		-- the buildings' own way does not merge
		good = { [two] = true }
		ctl.cancel(c); toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
		eq(c.why, "merge_failed"); eq(ctl.tip(c), true, "the way out is shown"); eq(c.preview.option, first)
		made = c.made
		eq(ctl.turn(c, "swap"), false); eq(c.option, nil); eq(c.made, made); eq(c.why, "merge_failed")
		eq(ctl.turn(c, "rotate"), true); eq(c.option, two); eq(c.why, nil); eq(c.made.ok, true)
		-- no way at all: as before
		ctl.cancel(c); good = {}
		toSize(c, { 0, 0 }); ctl.move(c, { 300, 0 })
		made = c.made
		eq(ctl.turn(c, "rotate"), false); eq(c.option, nil); eq(c.made, made); eq(c.why, "merge_failed")
		eq(c.preview.why, "merge_failed"); eq(c.madeSize, 300)
	end)
	split.mergeParcels = real
	if not ok then error(err, 0) end
end)

test("controller.setUse: one event for the zone given, the selection kept; the type it has, an N zone and no zone send none", function()
	local c, s, w, nId = ctlWithZones()
	ctl.select(c, 1)
	local z = ctl.zone(c, 1)
	local from = ctl.useOf(z)
	local to = from == "C" and "I" or "C"
	local ev = ctl.setUse(c, 1, to)
	eq(ev.name, E.setUse); eq(ev.param.id, 1); eq(ev.param.use, to); eq(ev.param.rev, nil)
	eq(c.selected, 1); eq(c.mode, "edit"); eq(ctl.useOf(z), from, "the answer changes it, not the click")
	eq(ctl.setUse(c, 1, from), nil)
	-- while an answer is awaited the zones may be older than the last click
	ctl.wait(c, 5)
	eq(ctl.setUse(c, 1, from).param.use, from)
	ctl.receive(c, { seq = 5, ok = true })
	eq(game.handle(s, ev.name, ev.param, w).ok, true)
	ctl.setZones(c, s.zones)
	eq(ctl.zoneInfo(ctl.zone(c, 1)), ctl.USE[to]); eq(c.selected, 1)
	for _, p in ipairs({ { nId, "C", "bad_use" }, { 1, "N", "bad_use" }, { 1, nil, "bad_use" }, { 99, "C", "no_zone" } }) do
		eq(ctl.setUse(c, p[1], p[2]), nil); eq(c.why, p[3])
	end
	eq(ctl.useOf(ctl.zone(c, nId)), "N"); eq(ctl.useOf(nil), nil)
end)

test("controller.replace: one event for the zone given; an N zone and no zone send none", function()
	local c, _, _, nId = ctlWithZones()
	ctl.select(c, 1)
	local n = c.sent
	local ev = ctl.replace(c, 1)
	eq(ev.name, E.replace); eq(ev.param.id, 1); eq(c.sent, n + 1); eq(c.selected, 1)
	eq(ctl.replace(c, nId), nil); eq(c.why, "bad_use")
	eq(ctl.replace(c, 99), nil); eq(c.why, "no_zone"); eq(c.sent, n + 1)
end)

test("controller.replacedText: the answer for the zone pressed, also with 0 buildings, gone with the next action", function()
	local c, s, w, nId = ctlWithZones()
	local function press(last)
		ctl.select(c, 1)
		ctl.wait(c, 7); last.seq = 7
		return ctl.receive(c, last)
	end
	local function done(count, kept, unread, id)
		return { ok = true, op = "replace", id = id or 1, count = count, kept = kept, unread = unread }
	end
	for _, t in ipairs({ { done(12, 0, 0), "EZ_REPLACED", 12 }, { done(2, 1, 3), "EZ_REPLACED", 2 },
			{ done(0, 0, 0), "EZ_REPLACED_NONE" }, { done(0, 2, 0), "EZ_REPLACED_KEPT" },
			{ done(0, 1, 3), "EZ_REPLACED_UNREAD", 3 } }) do
		eq(press(t[1]), true)
		local key, vals = ctl.replacedText(c, 1)
		eq(key, t[2]); eq(vals.n, t[3])
		eq(ctl.replacedText(c, 2), nil, "of the zone pressed alone")
	end
	-- another operation's answer, a refusal, and another zone's answer give none
	press({ ok = true, op = "setUse", id = 1 }); eq(ctl.replacedText(c, 1), nil)
	press({ ok = false, why = "unreadable" }); eq(ctl.replacedText(c, 1), nil)
	eq(c.why, "unreadable"); eq(ctl.whyKey(c.why), "EZ_WHY_OTHER")
	press(done(4, 0, 0, 2)); eq(ctl.replacedText(c, 1), nil); eq(ctl.replacedText(c, 2), nil)
	-- an older answer is not taken
	ctl.select(c, 1); ctl.wait(c, 9)
	local old = done(4, 0, 0); old.seq = 7
	ctl.receive(c, old); eq(ctl.replacedText(c, 1), nil)
	-- gone with the next event sent, another selection, none, and a load
	press(done(3, 0, 0)); ctl.replace(c, 1); eq(ctl.replacedText(c, 1), nil)
	press(done(3, 0, 0)); ctl.select(c, nId); ctl.select(c, 1); eq(ctl.replacedText(c, 1), nil)
	press(done(3, 0, 0)); ctl.deselect(c); ctl.select(c, 1); eq(ctl.replacedText(c, 1), nil)
	press(done(3, 0, 0)); ctl.forget(c); eq(ctl.replacedText(c, 1), nil)
	press(done(3, 0, 0)); ctl.setZones(c, {}); ctl.setZones(c, s.zones); eq(ctl.replacedText(c, 1), nil)
end)

test("controller: the size click sends add once and leaves; right and back cancel; one press cancels once", function()
	local w = fakeWorld()
	local c = ctl.new(readersOf(w))
	c.townAt = function() return 17 end
	ctl.setMode(c, "pick")
	-- the click that sets the centre: consumed, nothing sent
	local used, ev = ctl.click(c, { 200, 200 })
	eq(used, true); eq(ev, nil); eq(c.mode, "size"); eq(c.sent, 0)
	ctl.back(c, 100); ctl.setMode(c, "pick")
	ctl.move(c, { 1, 1 }); ctl.click(c, { 1, 1 }); eq(c.mode, "size")
	local made = c.made
	used, ev = ctl.click(c, { 300, 0 })
	eq(used, true); eq(ev.name, E.add); eq(ev.param.node, 0); eq(ev.param.radius, 300); eq(ev.param.town, 17)
	eq(c.mode, "idle"); eq(c.sent, 1); eq(c.size, 300); eq(#ctl.shapes(c), 0)
	-- the GUI side: the game makes the zones the preview showed
	local s = zones.newState()
	local last = game.handle(s, ev.name, ev.param, w)
	eq(last.ok, true); eq(#s.zones, 3); eq(s.zones[1].town, 17)
	for k, part in ipairs(made.parts) do
		local z = zones.find(s, last.ids[k])
		eq(z.parcels[1].use, part.use, "use of " .. k)
		eq(#z.parcels[1].poly, #part.poly)
		for i, q in ipairs(part.poly) do
			near(z.parcels[1].poly[i][1], q[1]); near(z.parcels[1].poly[i][2], q[2])
		end
	end
	-- right and back from pick and size
	ctl.setMode(c, "pick"); eq(ctl.right(c, { 0, 0 }, 20, 10), true); eq(c.mode, "idle")
	eq(toSize(c, { 1, 1 }), "size"); eq(ctl.right(c, { 0, 0 }, 20, 20), true); eq(c.mode, "idle")
	eq(toSize(c, { 1, 1 }), "size"); eq(ctl.back(c, 30), true); eq(c.mode, "idle")
	ctl.setMode(c, "pick"); eq(ctl.back(c, 40), true); eq(c.mode, "idle")
	-- the same button again leaves pick and size
	eq(toSize(c, { 1, 1 }), "size"); eq(ctl.setMode(c, "pick"), "idle")
	-- a right-click and the back of the same press: one cancel, and the
	-- back does not close the window
	eq(toSize(c, { 1, 1 }), "size")
	eq(ctl.right(c, { 0, 0 }, 20, 50), true); eq(c.mode, "idle")
	eq(ctl.back(c, 50), true, "the same press: taken, the window stays")
	eq(ctl.back(c, 50 + ctl.CANCEL_STEPS), true)
	eq(ctl.back(c, 50 + ctl.CANCEL_STEPS + 1), false, "a later back in idle closes")
	-- a polygon: one press takes one point only
	ctl.setMode(c, "N"); ctl.setShape(c, "poly")
	ctl.click(c, { 0, 0 }); ctl.click(c, { 50, 0 }); eq(#c.draft.pts, 2)
	ctl.right(c, { 0, 0 }, 20, 60); eq(ctl.back(c, 60), true); eq(#c.draft.pts, 1)
end)

test("controller: a click on a zone edits it, the newest on top; off zones the map's; Esc, right and close leave", function()
	local c, s, w, nId = ctlWithZones()
	eq(ctl.click(c, { 5000, 5000 }), false, "idle off every zone: the map's"); eq(c.mode, "idle")
	eq(ctl.click(c, { 1050, 1020 }), true); eq(c.mode, "edit"); eq(c.selected, nId)
	-- an auto zone is selected by its parcel
	eq(ctl.zoneAt(c, { -150, 150 }).parcels[1].use, "C")
	-- a newer zone over it is the one on top
	local over = { id = 99, kind = "N", poly = { { 1040, 1010 }, { 1060, 1010 }, { 1060, 1030 }, { 1040, 1030 } } }
	local list = {}
	for _, z in ipairs(s.zones) do list[#list + 1] = z end
	list[#list + 1] = over
	ctl.setZones(c, list)
	eq(ctl.click(c, { 1050, 1020 }), true, "in edit a click on another zone selects it"); eq(c.selected, 99)
	eq(ctl.click(c, { 5000, 5000 }), true, "in edit off every zone: deselected, consumed")
	eq(c.mode, "idle"); eq(c.selected, nil)
	ctl.click(c, { 1050, 1020 }); eq(c.selected, 99)
	ctl.setZones(c, s.zones); eq(c.mode, "idle", "the zone went away")
	-- Esc, a right-click off a point and closing leave edit
	ctl.click(c, { 1050, 1020 }); eq(ctl.back(c, 1), true); eq(c.mode, "idle")
	ctl.click(c, { 1050, 1020 }); eq(ctl.right(c, { 1050, 1020 }, 5, 10), true); eq(c.mode, "idle")
	ctl.click(c, { 1050, 1020 }); ctl.cancel(c); eq(c.mode, "idle"); eq(c.selected, nil)
	-- consumed: a press on a point and its drag; other presses and moves not
	ctl.click(c, { 1050, 1020 })
	eq(ctl.press(c, { 1050, 1020 }, 5), false, "inside the zone, off its points: the map's")
	eq(ctl.move(c, { 1050, 1020 }, 5, 5), false); eq(c.hover.kind, "zone"); eq(c.hover.id, nId)
	ctl.move(c, { 1000.5, 1000.5 }, 5, 5); eq(c.hover.kind, "point"); eq(c.hover.i, 1)
	ctl.move(c, { 1050, 1001 }, 5, 5); eq(c.hover.kind, "edge")
	eq(ctl.press(c, { 1001, 1001 }, 20), true)
	eq(ctl.move(c, { 1010, 1010 }), true, "a drag")
	local used, ev = ctl.click(c, { 1010, 1010 })
	eq(used, true); eq(ev.name, E.move); eq(ev.param.id, nId)
	eq(ctl.view(c).hover.kind, "edge")
end)

-- playtest 2026-12-21: the first click of a double-click on an edge fell
-- half outside the polygon (the edge's reach is both sides) and left the
-- zone, so the DoubleClicked found no zone being edited. Smart Zoning
-- keeps the selection on its point or edge (1707).
test("controller: a click on the selected zone's edge or point keeps it; the double then adds (playtest)", function()
	local c, s, w, nId = ctlWithZones()
	-- N corners: (1000,1000) (1100,1000) (1100,1050) (1000,1050)
	ctl.select(c, nId)
	-- (a) 4 m outside the bottom edge, within the edge reach: kept, and the
	-- double that follows adds a point
	eq(ctl.click(c, { 1050, 996 }, 12, 10), true, "the click is the tool's")
	eq(c.mode, "edit"); eq(c.selected, nId)
	local used, ev = ctl.double(c, { 1050, 996 }, 10)
	eq(used, true); eq(ev.name, E.addPoint); eq(ev.param.id, nId)
	ctl.click(c, { 1050, 996 }) -- the release of the grabbed point
	-- a point's reach keeps it too (outside the polygon, off the edges' reach)
	ctl.select(c, nId)
	eq(ctl.click(c, { 991, 991 }, 15, 1), true); eq(c.selected, nId)
	-- (b) beyond the reach and off every zone: left as before
	eq(ctl.click(c, { 1050, 985 }, 12, 10), true); eq(c.mode, "idle"); eq(c.selected, nil)
	-- no reaches given: as before, outside the polygon leaves
	ctl.select(c, nId)
	ctl.click(c, { 1050, 996 }); eq(c.mode, "idle")
	-- (c) a newer zone over the edge: the selected zone's edge wins within
	-- its reach; further in, the newer zone is selected as before
	local over = { id = 99, kind = "N", poly = { { 1040, 990 }, { 1060, 990 }, { 1060, 1030 }, { 1040, 1030 } } }
	local list = {}
	for _, z in ipairs(s.zones) do list[#list + 1] = z end
	list[#list + 1] = over
	ctl.setZones(c, list)
	ctl.select(c, nId)
	eq(ctl.click(c, { 1050, 1003 }, 12, 10), true); eq(c.selected, nId, "the edge's reach over zone 99")
	used, ev = ctl.double(c, { 1050, 1003 }, 10)
	eq(ev.name, E.addPoint); eq(ev.param.id, nId)
	ctl.click(c, { 1050, 1003 })
	eq(ctl.click(c, { 1050, 1020 }, 12, 10), true); eq(c.selected, 99, "past the reach: the newer zone")
	-- (d) a click while dragging is the drop, as before
	ctl.select(c, nId)
	eq(ctl.press(c, { 1001, 1001 }, 20), true)
	used, ev = ctl.click(c, { 1010, 1010 }, 12, 10)
	eq(ev.name, E.move)
end)

-- the drag's shape is drawn as the zone now (playtest 2026-12-21): a point
-- just added is not in the zone until the game's answer is read, so the
-- draft must be the add, not a move of the point that has its number now
test("controller: the draft of a point just added is the add until the zone's rev reaches the drag's", function()
	local c, s, w, nId = ctlWithZones()
	ctl.setSnap(c, false)
	ctl.select(c, nId)
	local used, ev = ctl.double(c, { 1050, 1002 }, 20)
	eq(ev.name, E.addPoint)
	ctl.move(c, { 1050, 990 })
	local draft = ctl.draft(c)
	eq(#draft[1], 5, "the new point is in the draft")
	local had = {}
	for _, p in ipairs(draft[1]) do had[p[1] .. "," .. p[2]] = true end
	truthy(had["1050,990"], "at the mouse"); truthy(had["1100,1000"], "the old corners stay")
	-- the game's answer read: the point is the zone's, moved by its number
	eq(game.handle(s, ev.name, ev.param, w).ok, true)
	ctl.setZones(c, s.zones)
	draft = ctl.draft(c)
	eq(#draft[1], 5, "not added twice")
	had = {}
	for _, p in ipairs(draft[1]) do had[p[1] .. "," .. p[2]] = true end
	truthy(had["1050,990"]); truthy(had["1100,1000"])
	-- a drag of a point that was there: a move, as before
	ctl.click(c, { 1050, 990 })
	ctl.press(c, { 1100, 1000 }, 5)
	ctl.move(c, { 1110, 990 })
	draft = ctl.draft(c)
	eq(#draft[1], 5)
end)

test("controller: an add the game refused: the draft is the zone's own shape, not the point that will not come", function()
	local c, s, w, nId = ctlWithZones()
	ctl.select(c, nId)
	local used, ev = ctl.double(c, { 1050, 1002 }, 20)
	eq(ev.name, E.addPoint)
	ctl.move(c, { 1050, 990 })
	eq(#ctl.draft(c)[1], 5, "awaiting the answer: the add")
	ctl.wait(c, 101)
	eq(#ctl.draft(c)[1], 5, "still awaiting")
	eq(ctl.receive(c, { ok = false, why = "stale", seq = 101 }), true)
	eq(ctl.draft(c), nil, "refused: no draft, the zone's own shape shows")
end)

test("game.dragShapes: the zone's keys and colours at DRAG_ALPHA, only the parcels asked, none it does not draw", function()
	local P0 = game.DRAW_PREFIX
	local z = { id = 7, kind = "auto", parcels = {
		{ poly = square(0, 0, 100), use = "R" }, { poly = square(100, 0, 100), use = "C" },
		{ poly = square(200, 0, 100), use = "nothing" } } }
	local moved = { square(0, 0, 90), square(100, 0, 90), square(200, 0, 90) }
	local out = game.dragShapes(z, moved)
	eq(#out, 2, "a parcel with no colour is not drawn by game.shapes either")
	eq(out[1].key, P0 .. "7_1"); eq(out[2].key, P0 .. "7_2")
	eq(out[1].poly, moved[1])
	eq(out[1].color[1], game.COLORS.R[1]); eq(out[1].color[4], game.DRAG_ALPHA)
	eq(out[2].color[3], game.COLORS.C[3])
	truthy(game.DRAG_ALPHA > game.ALPHA, "darker than the zones not dragged")
	-- the keys are game.shapes' keys: they replace the zone's own shapes
	local own = {}
	for _, sh in ipairs(game.shapes({ zones = { z } })) do own[sh.key] = true end
	for _, sh in ipairs(out) do truthy(own[sh.key], sh.key) end
	out = game.dragShapes(z, moved, { 2 })
	eq(#out, 1); eq(out[1].key, P0 .. "7_2")
	eq(#game.dragShapes(z, moved, {}), 0)
	-- a bad draft polygon is skipped; N is one key in red
	eq(#game.dragShapes(z, { { { 0, 0 } }, moved[2] }), 1)
	local n = { id = 8, kind = "N", poly = square(0, 0, 50) }
	out = game.dragShapes(n, { square(0, 0, 60) })
	eq(#out, 1); eq(out[1].key, P0 .. "8"); eq(out[1].color[1], game.COLORS.N[1])
	-- nil and empty
	eq(#game.dragShapes(nil, moved), 0); eq(#game.dragShapes(z, nil), 0); eq(#game.dragShapes({ id = 9, kind = "auto" }, {}), 0)
end)

test("controller: edit drags a point and sends move with snap; a click on a point without moving sends nothing", function()
	local c, s, w, nId = ctlWithZones()
	eq(ctl.select(c, nId), "edit")
	local pts = ctl.points(c)
	eq(#pts, 4)
	eq(ctl.press(c, { 1008, 1006 }, 20), true)
	eq(c.drag.i, 1)
	eq(ctl.move(c, { 990, 980 }), true)
	truthy(ctl.draft(c), "the draft moves")
	local used, ev = ctl.click(c, { 990, 980 })
	eq(used, true); eq(ev.name, E.move); eq(ev.param.id, nId); eq(ev.param.i, 1)
	eq(ev.param.p[1], 990); eq(ev.param.snap, true); eq(c.drag, nil)
	eq(game.handle(s, ev.name, ev.param, w).ok, true)
	ctl.press(c, { 1100, 1000 }, 20)
	used, ev = ctl.click(c, { 1100, 1000 })
	eq(used, true); eq(ev, nil)
end)

test("controller: the point measured on the screen is the one all ways take; false is none; far deletes nothing", function()
	local c, s, w, nId = ctlWithZones()
	ctl.select(c, nId)
	local at, off = { 1000, 1000 }, { 1300, 1300 }
	-- the number wins over the metres, on or off the terrain
	ctl.move(c, at, 20, 20, 3); eq(c.hover.i, 3)
	ctl.move(c, nil, nil, nil, 2); eq(c.hover.i, 2)
	ctl.move(c, nil, nil, nil, false); eq(c.hover, nil)
	eq(ctl.press(c, off, nil, nil, 3), true); eq(c.drag.i, 3)
	-- held where it is, not at the mouse
	eq(c.drag.p[1], 1100); eq(c.drag.p[2], 1050)
	-- released without a move: nothing is sent; out and back it is
	local used, ev = ctl.click(c, nil); eq(used, true); eq(ev, nil)
	ctl.press(c, off, nil, nil, 3); c.drag.out = true
	used, ev = ctl.click(c, nil); eq(ev.name, E.move); eq(ev.param.p[1], 1100)
	-- false: no point, whatever the metres say; a number the zone does not
	-- have is none either
	eq(ctl.press(c, at, 20, nil, false), false); eq(ctl.press(c, at, 20, nil, 9), false)
	-- a click beside a lit point keeps the zone
	ctl.click(c, off, nil, nil, 1); eq(c.selected, nId); eq(c.mode, "edit")
	-- the right-click: far keeps all, on the mark it deletes, off any it leaves
	used, ev = ctl.right(c, at, 20, 1, 1, true)
	eq(used, true); eq(ev, nil); eq(c.selected, nId)
	used, ev = ctl.right(c, off, 20, 2, 2); eq(ev.name, E.delPoint); eq(ev.param.i, 2)
	used, ev = ctl.right(c, at, 20, 3, false); eq(ev, nil); eq(c.mode, "idle")
end)

test("controller: heldPoint is the dragged point, none while an added one is not in the zone yet", function()
	local c, s, w, nId = ctlWithZones()
	ctl.setSnap(c, false); ctl.select(c, nId)
	eq(ctl.heldPoint(c), nil)
	ctl.press(c, { 1000, 1000 }, 20); eq(ctl.heldPoint(c), 1)
	ctl.click(c, { 1000, 1000 }); eq(ctl.heldPoint(c), nil)
	ctl.double(c, { 1050, 1002 }, 20)
	c.drag.rev = 5
	eq(ctl.heldPoint(c), nil, "2 is the old corner's number")
end)

test("controller: with Snap off a crossing drop is refused before sending", function()
	local c, s, w, nId = ctlWithZones()
	ctl.setSnap(c, false)
	ctl.select(c, nId)
	-- N corners: (1000,1000) (1100,1000) (1100,1050) (1000,1050); drag the
	-- first past the opposite edge so the polygon crosses itself
	eq(ctl.press(c, { 1001, 1001 }, 20), true)
	eq(c.drag.i, 1)
	ctl.move(c, { 1050, 1100 })
	local out, why = ctl.draft(c)
	eq(out, nil); eq(why, "self_intersect")
	local used, ev = ctl.click(c, { 1050, 1100 })
	eq(used, true); eq(ev, nil); eq(c.why, "self_intersect")
	-- a good move goes out with snap = false
	ctl.press(c, { 1000, 1000 }, 20)
	used, ev = ctl.click(c, { 990, 990 })
	eq(ev.name, E.move); eq(ev.param.snap, false)
end)

test("controller: double-click adds on an edge, right-click deletes; refusals", function()
	local c, s, w, nId = ctlWithZones()
	ctl.setSnap(c, false)
	ctl.select(c, nId)
	local used, ev = ctl.double(c, { 1050, 1002 }, 20)
	eq(used, true); eq(ev.name, E.addPoint); eq(ev.param.id, nId)
	eq(ev.param.i, 1); eq(ev.param.j, 2)
	-- the new point stays grabbed: a held button drags it
	eq(c.drag.i, 2); eq(c.drag.fresh, true)
	local last = game.handle(s, ev.name, ev.param, w)
	eq(last.ok, true); eq(#zones.find(s, nId).poly, 5)
	ctl.setZones(c, s.zones)
	used = ctl.click(c, { 1050, 1002 }); eq(used, true)
	-- delete the new point again
	used, ev = ctl.right(c, { 1050, 1001 }, 20, 1)
	eq(ev.name, E.delPoint); eq(ev.param.i, 2)
	last = game.handle(s, ev.name, ev.param, w)
	eq(last.ok, true); eq(#zones.find(s, nId).poly, 4)
	ctl.setZones(c, s.zones)
	-- a 4-point N keeps at least 3: one delete passes, the next refused
	used, ev = ctl.right(c, { 1000, 1000 }, 20, 3)
	game.handle(s, ev.name, ev.param, w); ctl.setZones(c, s.zones)
	used, ev = ctl.right(c, { 1100, 1000 }, 20, 5)
	eq(used, true); eq(ev, nil); eq(c.why, "too_few"); eq(c.mode, "edit")
	-- a double-click off every edge is not the tool's
	eq(ctl.double(c, { 5000, 5000 }, 20), false)
end)

test("controller: a double-click on a later parcel grabs the new point by its shared number (review)", function()
	-- two parcels sharing an edge: the points are numbered across both
	-- with the shared ones once, so the edge's ends do not give the new
	-- point's number
	local z = { id = 7, kind = "auto", rev = 0, parcels = {
		{ poly = square(0, 0, 100), use = "R" }, { poly = square(100, 0, 100), use = "C" } } }
	local c = ctl.new()
	ctl.setZones(c, { z })
	ctl.setSnap(c, false)
	ctl.select(c, 7)
	for _, at in ipairs({ { 200, 50 }, { 150, 100 }, { 50, 0 }, { 0, 50 } }) do
		c.drag = nil
		local used, ev = ctl.double(c, at, 5)
		eq(used, true)
		local out = input.insertPoint(zones.polysOf(z), ev.param.i, ev.param.j, ev.param.p)
		local pt = input.points(out)[c.drag.i]
		eq(pt[1], at[1], "grabbed x at " .. at[1] .. "," .. at[2]); eq(pt[2], at[2])
	end
end)

test("controller: with Snap on a double-click still adds on the edge, and grabs that point", function()
	-- a point that went to a road near the edge was not where the mark said:
	-- the add is on the edge whatever Snap says; only a drag snaps
	local z = { id = 7, kind = "auto", rev = 0, parcels = {
		{ poly = square(0, 0, 100), use = "R" }, { poly = square(100, 0, 100), use = "C" } } }
	local c = ctl.new()
	ctl.setZones(c, { z })
	ctl.setSnap(c, true)
	ctl.select(c, 7)
	-- { where the mouse is, where on the edge the point goes }
	for _, m in ipairs({ { { 203, 50 }, { 200, 50 } }, { { 150, 104 }, { 150, 100 } }, { { 50, -2 }, { 50, 0 } },
		{ { -3, 50 }, { 0, 50 } }, { { 102, 50 }, { 100, 50 } } }) do
		c.drag = nil
		local at = m[2]
		local used, ev = ctl.double(c, m[1], 5)
		eq(used, true); eq(ev.param.snap, false)
		eq(ev.param.p[1], at[1]); eq(ev.param.p[2], at[2])
		local out = assert(input.insertPoint(zones.polysOf(z), ev.param.i, ev.param.j, ev.param.p))
		local pt = input.points(out)[c.drag.i]
		eq(pt[1], at[1], "grabbed x at " .. at[1] .. "," .. at[2]); eq(pt[2], at[2])
	end
end)

test("controller: the edge the layer measured on the screen is the one used, false is none, a point comes first", function()
	local c, s, w, nId = ctlWithZones()
	ctl.setSnap(c, false)
	ctl.select(c, nId)
	local e = { a = 1, b = 2, p = { 1040, 1000 }, px = { 7, 8 }, d = 3, by = "screen" }
	-- the mouse is 30 m off in metres; the screen says it is on the edge
	ctl.move(c, { 1040, 970 }, false, nil, false, e)
	eq(c.hover.kind, "edge"); eq(c.hover.id, nId); eq(c.hover.p[1], 1040); eq(c.hover.px[1], 7)
	-- measured, and no edge there: metres do not step in
	ctl.move(c, { 1050, 1001 }, false, nil, false, false)
	truthy(not c.hover or c.hover.kind ~= "edge", "no edge although 1 m away")
	eq(ctl.double(c, { 1050, 1001 }, 20, nil, false, false), false)
	eq(c.drag, nil)
	-- a point under the mouse: nothing is added, the press's drag stays
	ctl.press(c, { 1000, 1000 }, 20)
	local was = c.drag
	truthy(was, "the point is grabbed")
	local used, ev = ctl.double(c, { 1001, 1000 }, 20, nil, 1, e)
	eq(used, true); eq(ev, nil); eq(c.drag, was)
	c.drag = nil
	used, ev = ctl.double(c, { 1040, 970 }, 20, nil, false, e)
	eq(used, true); eq(ev.name, E.addPoint); eq(ev.param.p[1], 1040); eq(ev.param.p[2], 1000)
end)

test("controller: an edit made on an old view of the zone is refused as stale", function()
	local c, s, w, nId = ctlWithZones()
	ctl.setSnap(c, false)
	ctl.select(c, nId)
	-- the window sends the zone's revision with each point edit
	ctl.press(c, { 1000, 1000 }, 20)
	local _, ev = ctl.click(c, { 990, 990 })
	eq(ev.param.rev, 0)
	local z = zones.find(s, nId)
	local before = #z.poly
	-- another edit lands first (the probe, a second click): rev 1
	local _, add = ctl.double(c, { 1050, 1002 }, 20)
	eq(add.param.rev, 0)
	eq(game.handle(s, add.name, add.param, w).ok, true)
	eq(z.rev, 1); eq(#z.poly, before + 1)
	-- the move picked its point on the old shape: point 1 may be another now
	local first = { z.poly[1][1], z.poly[1][2] }
	local last = game.handle(s, ev.name, ev.param, w)
	eq(last.ok, false); eq(last.why, "stale"); eq(last.id, nId)
	eq(z.poly[1][1], first[1]); eq(z.rev, 1)
	eq(ctl.whyKey(last.why), "EZ_WHY_STALE")
	-- a drag keeps the revision it was grabbed on, though the list moves on
	c.drag = nil
	ctl.setZones(c, s.zones)
	ctl.press(c, { 1000, 1000 }, 20)
	z.rev = 5; ctl.setZones(c, s.zones)
	_, ev = ctl.click(c, { 990, 990 })
	eq(ev.param.rev, 1)
	-- a delete with a stale revision, and one without (the probe's own
	-- e2e.* events): only the stale one is refused
	eq(game.handle(s, E.delPoint, { id = nId, i = 1, rev = 3 }, w).why, "stale")
	eq(game.handle(s, E.delPoint, { id = nId, i = 1 }, w).ok, true)
	eq(z.rev, 6)
end)

test("controller: remove, select of a missing zone, a zone gone while editing; the game's answers", function()
	local c, s, w, nId = ctlWithZones()
	local ev = ctl.remove(c, nId)
	eq(ev.name, E.remove); eq(ev.param.id, nId)
	eq(ctl.remove(c, 99), nil); eq(c.why, "no_zone")
	eq(ctl.select(c, 99), "idle"); eq(c.why, "no_zone")
	ctl.select(c, nId); eq(ctl.select(c, nId), "edit", "selecting again keeps it")
	ctl.remove(c, nId); eq(c.mode, "idle", "removing the selected zone leaves edit")
	ctl.select(c, nId)
	ctl.setZones(c, { c.zones[1] })
	eq(c.mode, "idle"); eq(c.selected, nil)
	ctl.answer(c, { ok = false, why = "not_junction" }); eq(c.why, "not_junction")
	ctl.answer(c, { ok = true }); eq(c.why, nil)
	ctl.answer(c, nil); eq(c.why, nil)
	local v = ctl.view(c)
	eq(v.mode, "idle"); eq(v.zones, 1); truthy(v.sent >= 1)
end)

-- the draw mode in the controller
local function polyClicks(c, pts, reach)
	local used, ev
	for _, p in ipairs(pts) do used, ev = ctl.click(c, p, reach) end
	return used, ev
end
local SQUARE = { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 0, 100 } }

test("controller: a use draws; pick is the auto zone; back without a draft leaves; no n1/n2", function()
	local c = ctl.new(readersOf(fakeWorld()))
	eq(ctl.setMode(c, "R"), "draw"); eq(c.use, "R"); eq(c.shape, "rect")
	eq(ctl.setMode(c, "N"), "draw"); eq(c.use, "N", "another use keeps drawing")
	eq(ctl.setMode(c, "N"), "idle", "the same use again leaves"); eq(c.use, nil)
	eq(ctl.setMode(c, "pick"), "pick"); eq(c.use, nil)
	eq(ctl.setMode(c, "pick"), "idle")
	for _, m in ipairs({ "n", "n1", "n2", "X", 5 }) do eq(ctl.setMode(c, m), "idle", tostring(m)) end
	ctl.setMode(c, "C"); eq(ctl.back(c, 10), true); eq(c.mode, "idle"); eq(c.use, nil)
	-- a polygon of three points: back takes one, the mode stays
	ctl.setMode(c, "C"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 0 }, { 100, 100 } })
	eq(ctl.back(c, 20), true); eq(c.mode, "draw"); eq(#c.draft.pts, 2)
	eq(ctl.HINT.n1, nil); eq(ctl.HINT.n2, nil)
end)

test("controller: a rectangle is press, drag and release", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R")
	eq(ctl.press(c, { 10, 20 }, 5), true, "the draft's press is the controller's")
	eq(ctl.holding(c), true)
	eq(ctl.move(c, nil), true, "off the terrain: the corner stays")
	eq(ctl.move(c, { 40, 50 }), true); eq(c.draft.p2[1], 40)
	local used, ev = ctl.click(c, { 40, 50 })
	eq(used, true); eq(ev.name, E.addDrawn); eq(ev.param.use, "R"); eq(ev.param.shape, "rect")
	eq(#ev.param.poly, 4)
	local xs, ys = {}, {}
	for _, q in ipairs(ev.param.poly) do xs[q[1]] = true; ys[q[2]] = true end
	truthy(xs[10] and xs[40] and ys[20] and ys[50], "the axis rectangle of the corners")
	eq(c.mode, "draw"); eq(c.draft, nil); eq(ctl.holding(c), false); eq(c.selected, nil)
	-- a release off the terrain takes the last corner
	ctl.press(c, { 0, 0 }); ctl.move(c, { 30, 30 })
	used, ev = ctl.click(c, nil); eq(ev.name, E.addDrawn)
	-- a press off the terrain starts nothing and drops a held draft
	ctl.press(c, { 0, 0 }); eq(ctl.press(c, nil), false); eq(c.draft, nil)
	-- a new press while one is held starts again from it
	ctl.press(c, { 0, 0 }); ctl.press(c, { 500, 500 }); eq(c.draft.p1[1], 500)
end)

test("controller: a thin rectangle is refused, a tiny one is a plain click", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "I")
	local function rect(p2)
		ctl.press(c, { 0, 0 }); ctl.move(c, p2)
		local _, ev = ctl.click(c, p2)
		return ev
	end
	eq(rect({ 9.9, 50 }), nil); eq(c.why, "too_small"); eq(c.draft, nil)
	local before = c.sent
	truthy(rect({ 10, 50 })); eq(c.sent, before + 1); eq(c.why, nil)
	eq(rect({ 0.5, 0.5 }), nil); eq(c.why, nil, "a click is not a refusal"); eq(c.draft, nil)
end)

test("controller: a polygon closes on its first point; drawing never selects a zone", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "C"); eq(ctl.setShape(c, "poly"), "poly")
	local used, ev = polyClicks(c, SQUARE, 5)
	eq(ev, nil); eq(#c.draft.pts, 4)
	used, ev = ctl.click(c, { 2, 1 }, 5)
	eq(used, true); eq(ev.name, E.addDrawn); eq(ev.param.shape, "poly"); eq(#ev.param.poly, 4)
	eq(ev.param.use, "C"); eq(c.draft, nil); eq(c.mode, "draw")
	-- two points do not close: the first again is no third point
	polyClicks(c, { { 0, 0 }, { 100, 0 }, { 0, 0 } }, 5)
	eq(#c.draft.pts, 2)
	-- off the terrain a click does nothing
	eq(ctl.click(c, nil, 5), true); eq(#c.draft.pts, 2)
	-- inside a zone a click is a point, not a selection
	local z, s, w, nId = ctlWithZones()
	ctl.setMode(z, "R"); ctl.setShape(z, "poly")
	ctl.click(z, { 1050, 1020 }); eq(z.selected, nil); eq(z.mode, "draw"); eq(#z.draft.pts, 1)
end)

test("controller: a double-click closes; the click after it draws", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	-- the double's own clicks land on the last point: one point, then close
	polyClicks(c, { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 0, 100 }, { 0, 100 } }, 5)
	eq(#c.draft.pts, 4, "the second click on the same point adds none")
	local used, ev = ctl.double(c, { 0, 100 }, 5)
	eq(used, true); eq(ev.name, E.addDrawn); eq(#ev.param.poly, 4); eq(c.draft, nil)
	-- the double's own release does not come here (the layer drops it, tests/run_game.lua)
	eq(ctl.click(c, { 0, 100 }, 5), true); eq(#c.draft.pts, 1, "a new click draws at once")
end)

test("controller: a double-click with the last point near the one before drops it", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 0, 100 }, { 1, 101 } }, 5)
	eq(#c.draft.pts, 5)
	local _, ev = ctl.double(c, { 1, 101 }, 5)
	eq(#ev.param.poly, 4)
end)

test("controller: a double-click with too few points or no draft sends nothing", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	local used, ev = ctl.double(c, { 0, 0 }, 5)
	eq(ev, nil); eq(c.draft, nil); eq(c.mode, "draw")
	polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5)
	used, ev = ctl.double(c, { 100, 0 }, 5)
	eq(ev, nil); eq(#c.draft.pts, 2); eq(c.sent, 0)
end)

-- review of d688220: closeDraft dropped the last point whenever it lay
-- within reach of the one before, also when that point was a real corner
-- (the double's second click refused by SAME_M or too_many, or not come yet)
test("controller: a double-click keeps a real last corner near the one before", function()
	local NEAR = { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 0, 100 }, { -3, 99 } }
	local function drawn()
		local c = ctl.new(readersOf(fakeWorld()))
		ctl.setMode(c, "R"); ctl.setShape(c, "poly")
		polyClicks(c, NEAR, 5)
		return c
	end
	-- the second click on the same pixel adds none: five corners stay
	local c = drawn()
	ctl.click(c, { -3, 99 }, 5); eq(#c.draft.pts, 5)
	local _, ev = ctl.double(c, { -3, 99 }, 5)
	eq(#ev.param.poly, 5, "SAME_M refused the second click")
	-- the double before its second click (early): five corners stay
	c = drawn()
	_, ev = ctl.double(c, { -3, 99 }, 5, true)
	eq(#ev.param.poly, 5, "the second click has not come")
	-- the second click moved a little and added a point: that one goes
	c = drawn()
	ctl.click(c, { -3.5, 99.5 }, 5); eq(#c.draft.pts, 6)
	_, ev = ctl.double(c, { -3.5, 99.5 }, 5)
	eq(#ev.param.poly, 5, "the double's own point goes")
	-- a right-click after the double's point: the last is a real corner again
	c = drawn()
	ctl.click(c, { -3.5, 99.5 }, 5); ctl.right(c, { 0, 0 }, 5, 10); eq(#c.draft.pts, 5)
	_, ev = ctl.double(c, { -3, 99 }, 5)
	eq(#ev.param.poly, 5, "after a pop nothing more goes")
	-- 64 points: the second click refused as too_many keeps the 64th
	c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "N"); ctl.setShape(c, "poly")
	local ring = {}
	for i = 0, 62 do
		local a = 2 * math.pi * i / 64
		ring[#ring + 1] = { 1000 * math.cos(a), 1000 * math.sin(a) }
	end
	local last = ring[63]
	ring[64] = { last[1] + 2, last[2] + 2 }
	polyClicks(c, ring, 5); eq(#c.draft.pts, 64)
	ctl.click(c, { last[1] + 2.5, last[2] + 2.5 }, 5); eq(c.why, "too_many")
	_, ev = ctl.double(c, { last[1] + 2.5, last[2] + 2.5 }, 5)
	eq(#ev.param.poly, 64, "too_many refused the second click")
end)

-- review of d688220: a refused double-close kept the double's own point
test("controller: a refused double-close drops the double's own point", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "C"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 100 }, { 100, 0 }, { 0, 100 }, { 0.5, 100.5 } }, 5)
	eq(#c.draft.pts, 5)
	local _, ev = ctl.double(c, { 0.5, 100.5 }, 5)
	eq(ev, nil); eq(c.why, "self_intersect"); eq(#c.draft.pts, 4, "the double's point went")
end)

test("controller: 64 points at most; right and Esc take one back", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "N"); ctl.setShape(c, "poly")
	local ring = {}
	for i = 0, 63 do
		local a = 2 * math.pi * i / 64
		ring[#ring + 1] = { 1000 * math.cos(a), 1000 * math.sin(a) }
	end
	polyClicks(c, ring, 5)
	eq(#c.draft.pts, 64)
	ctl.click(c, { 0, 0 }, 5); eq(c.why, "too_many"); eq(#c.draft.pts, 64)
	ctl.move(c, { 1001, 0 }, 5); eq(ctl.view(c).draft.closable, true, "still closable")
	eq(ctl.right(c, { 0, 0 }, 5, 10), true); eq(#c.draft.pts, 63)
	-- one point: right drops the draft, the mode stays; then right leaves
	ctl.setMode(c, "idle"); ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	ctl.click(c, { 0, 0 }, 5)
	ctl.right(c, { 0, 0 }, 5, 20); eq(c.draft, nil); eq(c.mode, "draw")
	ctl.right(c, { 0, 0 }, 5, 30); eq(c.mode, "idle")
	-- Esc alone takes one
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 0 }, { 100, 100 } }, 5)
	eq(ctl.back(c, 40), true); eq(#c.draft.pts, 2)
	-- a held rectangle: right drops it
	ctl.setShape(c, "rect"); ctl.press(c, { 0, 0 }); ctl.right(c, { 0, 0 }, 5, 50)
	eq(c.draft, nil); eq(c.mode, "draw")
end)

test("controller: right and the back of the same press take one point", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	local five = { { 0, 0 }, { 100, 0 }, { 200, 50 }, { 100, 100 }, { 0, 100 } }
	polyClicks(c, five, 5)
	ctl.right(c, { 0, 0 }, 5, 10); ctl.back(c, 10); eq(#c.draft.pts, 4)
	ctl.back(c, 20); ctl.right(c, { 0, 0 }, 5, 20); eq(#c.draft.pts, 3, "back first, then right")
	ctl.right(c, { 0, 0 }, 5, 30); ctl.back(c, 40); eq(#c.draft.pts, 1, "far apart: two")
end)

test("controller: a crossing polygon is refused and kept", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "C"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 100 }, { 100, 0 }, { 0, 100 } }, 5)
	local _, ev = ctl.click(c, { 0, 0 }, 5)
	eq(ev, nil); eq(c.why, "self_intersect"); eq(#c.draft.pts, 4); eq(c.sent, 0)
end)

test("controller: a new shape drops the draft; a new use keeps it in its color", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5)
	eq(ctl.setShape(c, "rect"), "rect"); eq(c.draft, nil); eq(c.mode, "draw")
	eq(ctl.setShape(c, "oval"), "rect", "only rect and poly")
	ctl.setShape(c, "poly"); polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5)
	ctl.setMode(c, "C"); eq(#c.draft.pts, 2); eq(c.use, "C")
	local _, ev = polyClicks(c, { { 100, 100 }, { 0, 0 } }, 5)
	eq(ev.param.use, "C")
	-- other modes drop it
	polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5); ctl.setMode(c, "pick"); eq(c.draft, nil)
end)

test("controller: the view carries the draw state; nil and an empty draft do not raise", function()
	local c = ctl.new(readersOf(fakeWorld()))
	local v = ctl.view(c)
	eq(v.mode, "idle"); eq(v.use, nil); eq(v.draft, nil); eq(v.p1, nil); eq(v.shape, "rect")
	ctl.setMode(c, "I"); ctl.press(c, { 0, 0 }); ctl.move(c, { 30, 40 })
	v = ctl.view(c)
	eq(v.mode, "draw"); eq(v.use, "I"); eq(v.draft.kind, "rect"); eq(v.draft.held, true)
	eq(v.draft.pts[1][1], 0); eq(v.draft.pts[2][2], 40)
	ctl.click(c, { 30, 40 })
	ctl.setShape(c, "poly"); polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5)
	v = ctl.view(c)
	eq(v.shape, "poly"); eq(v.draft.kind, "poly"); eq(v.draft.n, 2); eq(v.draft.pts[2][1], 100)
	eq(v.draft.held, false)
	c.draft = {}
	eq(pcall(ctl.view, c), true)
	eq(pcall(ctl.view, nil), true)
	eq(pcall(ctl.draftMarks, nil), true); eq(pcall(ctl.draftMarks, c), true)
end)

test("controller: the draft's marks; an area once there are three corners with the mouse", function()
	local c = ctl.new(readersOf(fakeWorld()))
	eq(ctl.draftMarks(c), nil, "no draft, no marks")
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5)
	ctl.move(c, nil)
	local m = ctl.draftMarks(c)
	eq(#m.points, 2); eq(m.area, nil, "two points and the mouse off the terrain")
	ctl.move(c, { 100, 100 }, 5)
	m = ctl.draftMarks(c); truthy(m.area); eq(#m.area, 3); eq(m.big, false)
	ctl.click(c, { 100, 100 }, 5); ctl.move(c, { 1, 1 }, 5)
	m = ctl.draftMarks(c); eq(m.big, true, "closable: the first point is large")
	ctl.setShape(c, "rect"); ctl.press(c, { 0, 0 }); ctl.move(c, { 0.5, 0.5 })
	eq(ctl.draftMarks(c).area, nil, "under a metre: no area")
	ctl.move(c, { 30, 20 }); eq(#ctl.draftMarks(c).area, 4)
	-- one side 0 and the other 5 m: a flat four points is no area to draw
	ctl.move(c, { 0, 5 }); eq(ctl.draftMarks(c).area, nil, "one side 0: no area")
	ctl.move(c, { 5, 0.5 }); eq(ctl.draftMarks(c).area, nil, "one side under a metre: no area")
	-- a polygon whose area is about 0 (the mouse on the line, or on the last point)
	ctl.setShape(c, "poly"); polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5)
	ctl.move(c, { 50, 0.001 }, 5); eq(ctl.draftMarks(c).area, nil, "a flat triangle: no area")
	ctl.move(c, { 100, 0 }, 5); eq(ctl.draftMarks(c).area, nil, "the mouse on the last point: no area")
	ctl.move(c, { 50, 50 }, 5); eq(#ctl.draftMarks(c).area, 3)
end)

-- after the first point of a polygon nothing
-- showed where the next side goes; a line from it to the mouse does
test("controller: one polygon point and the mouse give a line; none under a metre, off the terrain or with two points", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "C"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 } }, 5)
	ctl.move(c, { 50, 0 }, 5)
	local m = ctl.draftMarks(c)
	truthy(m.line, "a line to the mouse")
	eq(m.line[1][1], 0); eq(m.line[1][2], 0); eq(m.line[2][1], 50); eq(m.line[2][2], 0)
	eq(m.area, nil)
	ctl.move(c, { 0.5, 0.5 }, 5); eq(ctl.draftMarks(c).line, nil, "under CLICK_M: no line")
	ctl.move(c, nil); eq(ctl.draftMarks(c).line, nil, "the mouse off the terrain")
	c.mouse = { 0 / 0, 3 }; eq(ctl.draftMarks(c).line, nil, "a NaN mouse")
	ctl.click(c, { 100, 0 }, 5); ctl.move(c, { 100, 100 }, 5)
	m = ctl.draftMarks(c); eq(m.line, nil, "two points: the area shows the sides"); eq(#m.area, 3)
	ctl.setShape(c, "rect"); ctl.press(c, { 0, 0 }); ctl.move(c, { 30, 20 })
	eq(ctl.draftMarks(c).line, nil, "a rectangle has no line")
end)

test("controller.band: a line as four points, as wide as asked; nil when short or unreadable", function()
	local b = ctl.band({ 0, 0 }, { 100, 0 }, 2)
	eq(#b, 4)
	near(math.abs(geom.area(b)), 100 * 4, 1e-9, "100 m long, 4 m wide")
	for _, q in ipairs(b) do near(math.abs(q[2]), 2, 1e-9, "2 m off the line") end
	b = ctl.band({ 0, 0 }, { 30, 40 }, 1)
	near(math.abs(geom.area(b)), 50 * 2, 1e-9, "a slanted line keeps its width")
	eq(ctl.band({ 0, 0 }, { 0.5, 0 }, 2), nil, "under CLICK_M")
	eq(ctl.band(nil, { 1, 1 }, 2), nil)
	eq(ctl.band({ 0, 0 }, { 0 / 0, 1 }, 2), nil)
	eq(ctl.band({ 0, 0 }, { 50, 0 }, 0), nil, "no width")
	eq(ctl.band({ 0, 0 }, { 50, 0 }, 0 / 0), nil)
end)

-- a rectangle is straight on the screen, turned
-- by the camera's angle at the press (the user, 2026-12-22)
test("input.rectAt: the turned rectangle has p1 and p2 as corners, its sides along the angle, counter-clockwise", function()
	local t = math.pi / 6
	local u, v = { math.cos(t), math.sin(t) }, { -math.sin(t), math.cos(t) }
	local function at(du, dv) return { 100 + du * u[1] + dv * v[1], 50 + du * u[2] + dv * v[2] } end
	for _, s in ipairs({ { 40, 30 }, { -40, 30 }, { 40, -30 }, { -40, -30 } }) do
		local p2 = at(s[1], s[2])
		local r = input.rectAt({ 100, 50 }, p2, t)
		truthy(r, "drag " .. s[1] .. "," .. s[2])
		eq(#r.poly, 4); near(r.w, 40, 1e-9); near(r.h, 30, 1e-9)
		near(geom.area(r.poly), 1200, 1e-6, "counter-clockwise " .. s[1] .. "," .. s[2])
		local has1, has2 = false, false
		for _, q in ipairs(r.poly) do
			if math.abs(q[1] - 100) < 1e-9 and math.abs(q[2] - 50) < 1e-9 then has1 = true end
			if math.abs(q[1] - p2[1]) < 1e-9 and math.abs(q[2] - p2[2]) < 1e-9 then has2 = true end
		end
		truthy(has1 and has2, "p1 and p2 are corners")
		-- each side along u or v
		for i = 1, 4 do
			local a, b = r.poly[i], r.poly[i % 4 + 1]
			local dx, dy = b[1] - a[1], b[2] - a[2]
			local alongU = math.abs(dx * v[1] + dy * v[2]) < 1e-9
			local alongV = math.abs(dx * u[1] + dy * u[2]) < 1e-9
			truthy(alongU or alongV, "side " .. i .. " along the turned axes")
		end
	end
	-- the bounding box is big, a turned side is short: too small
	local ok, why = input.rectAt({ 100, 50 }, at(5, 100), t)
	eq(ok, nil); eq(why, "too_small")
	ok, why = input.rectAt({ 100, 50 }, at(5, 100), t, 1); truthy(ok, "min 1 m (the draft's)")
	ok, why = input.rectAt(nil, { 1, 1 }, t); eq(why, "bad_point")
	ok, why = input.rectAt({ 0, 0 }, { 0 / 0, 1 }, t); eq(why, "bad_point")
	-- angle 0 or unreadable: input.rect, the axis-aligned rectangle
	for _, a in ipairs({ 0, 0 / 0, math.huge }) do
		local r = input.rectAt({ 100, 50 }, { 20, 200 }, a)
		eq(r.x0, 20); eq(r.y1, 200); eq(r.w, 80); eq(r.h, 150)
	end
	eq(select(2, input.rectAt({ 0, 0 }, { 9, 100 }, 0)), "too_small")
	local du, dv = input.rectSides({ 0, 0 }, { 3, 4 }, 0); eq(du, 3); eq(dv, 4)
	eq(input.rectSides({ 0, 0 }, { 3, 4 }, 0 / 0), nil)
	-- input.rect takes the same min
	truthy(input.rect({ 0, 0 }, { 2, 2 }, 1)); eq(input.rect({ 0, 0 }, { 2, 2 }), nil)
end)

test("controller.rectAngle: the camera's angle in one place; anything unreadable is 0 (axis-aligned)", function()
	for _, w in ipairs({ 0, 0.3, -1.2, 7 }) do
		near(ctl.rectAngle(w), ctl.RECT_ANGLE_SIGN * w + ctl.RECT_ANGLE_OFFSET, 1e-12)
	end
	for _, w in ipairs({ nil, 0 / 0, math.huge, -math.huge, "0.3", {}, userdata() }) do
		eq(ctl.rectAngle(w), 0, tostring(w))
	end
end)

test("controller: the rectangle takes the camera's angle at the press and keeps it over the drag", function()
	local camW = math.pi / 6
	local c = ctl.new(readersOf(fakeWorld(), { cameraAngle = function() return camW end }))
	ctl.setMode(c, "R")
	ctl.press(c, { 0, 0 })
	local a = ctl.rectAngle(math.pi / 6)
	near(c.draft.angle, a, 1e-12)
	near(ctl.view(c).draft.angle, a, 1e-12, "the probe reads the angle")
	camW = 1.0 -- the camera turns while the button is held
	local u, v = { math.cos(a), math.sin(a) }, { -math.sin(a), math.cos(a) }
	local p2 = { 40 * u[1] + 30 * v[1], 40 * u[2] + 30 * v[2] }
	ctl.move(c, p2)
	near(c.draft.angle, a, 1e-12, "not read again on a move")
	local want = input.rectAt({ 0, 0 }, p2, a).poly
	local area = ctl.draftMarks(c).area
	eq(#area, 4)
	for i = 1, 4 do near(area[i][1], want[i][1], 1e-9); near(area[i][2], want[i][2], 1e-9) end
	local _, ev = ctl.click(c, p2)
	truthy(ev, "the release sends the zone")
	eq(#ev.param.poly, 4)
	for i = 1, 4 do near(ev.param.poly[i][1], want[i][1], 1e-9); near(ev.param.poly[i][2], want[i][2], 1e-9) end
	-- turned 5 m by 30 m: too small on the turned side, though its box is 30 by 28
	ctl.press(c, { 0, 0 }); ctl.move(c, { 5 * u[1] + 30 * v[1], 5 * u[2] + 30 * v[2] })
	near(c.draft.angle, ctl.rectAngle(1.0), 1e-12, "the next press reads the camera again")
	a = c.draft.angle; u, v = { math.cos(a), math.sin(a) }, { -math.sin(a), math.cos(a) }
	local q = { 5 * u[1] + 30 * v[1], 5 * u[2] + 30 * v[2] }
	ctl.move(c, q); eq(select(2, ctl.click(c, q)), nil); eq(c.why, "too_small")
	-- a press and release in place on the turned axes is a click
	ctl.press(c, { 0, 0 }); local s = { 0.5 * u[1] + 0.5 * v[1], 0.5 * u[2] + 0.5 * v[2] }
	ctl.move(c, s); eq(select(2, ctl.click(c, s)), nil); eq(c.why, nil, "a click")
	-- the angle given with the press (the probe's) wins over the reader
	ctl.press(c, { 0, 0 }, nil, 0.4); near(c.draft.angle, ctl.rectAngle(0.4), 1e-12)
end)

test("controller: without a camera, or a reader that raises or gives NaN, the rectangle is axis-aligned", function()
	for _, f in ipairs({ false, function() error("no camera") end, function() return 0 / 0 end }) do
		local c = ctl.new(readersOf(fakeWorld(), f and { cameraAngle = f } or nil))
		ctl.setMode(c, "I"); ctl.press(c, { 0, 0 })
		eq(c.draft.angle, 0)
		ctl.move(c, { 30, 20 })
		local _, ev = ctl.click(c, { 30, 20 })
		local r = input.rect({ 0, 0 }, { 30, 20 })
		for i = 1, 4 do eq(ev.param.poly[i][1], r.poly[i][1]); eq(ev.param.poly[i][2], r.poly[i][2]) end
	end
end)

test("controller: a snap onto any drawn corner adds no point and does not close", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	eq(c.snap, true)
	local snap = input.snap
	local to
	input.snap = function(q) return to end
	local ok, err = pcall(function()
		to = nil
		polyClicks(c, { { 0, 0 }, { 100, 0 }, { 100, 100 }, { 0, 100 } }, 5)
		eq(#c.draft.pts, 4)
		-- the snap lands on corner 2 (neither first nor last): the same point twice
		-- would make a zero-length edge and a self-touching polygon
		to = { 100, 0 }
		local taken, ev = ctl.click(c, { 60, 40 }, 5)
		eq(taken, true); eq(ev, nil); eq(#c.draft.pts, 4, "no point for a middle corner")
		eq(c.draft.added, false)
		-- onto the first corner too: no point and no close; only a click
		-- within CLOSE_PX or a double closes (line 969)
		to = { 0, 0 }
		taken, ev = ctl.click(c, { 40, 40 }, 5)
		eq(taken, true); eq(ev, nil); eq(#c.draft.pts, 4, "no point for the first corner")
		eq(c.draft.added, false)
		-- with two points, the first corner again adds nothing (too few to close)
		c.draft = nil
		to = nil; polyClicks(c, { { 0, 0 }, { 100, 0 } }, 5)
		to = { 0, 0 }
		taken, ev = ctl.click(c, { 40, 40 }, 5)
		eq(ev, nil); eq(#c.draft.pts, 2)
	end)
	input.snap = snap
	if not ok then error(err, 0) end
end)

test("controller: closable within the reach of the first point", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.setMode(c, "R"); ctl.setShape(c, "poly")
	polyClicks(c, { { 0, 0 }, { 100, 0 }, { 100, 100 } }, 5)
	ctl.move(c, { 3, 3 }, 5); eq(ctl.view(c).draft.closable, true)
	ctl.move(c, { 30, 30 }, 5); eq(ctl.view(c).draft.closable, false)
	ctl.click(c, { 4, 0 }, 5)
	eq(c.draft, nil, "a click within the reach closes")
end)

test("controller: fill", function()
	eq(ctl.fill("N {id}: {w} x {h} m", { id = 3, w = 120, h = 81 }), "N 3: 120 x 81 m")
	-- a field without a value stays as written
	eq(ctl.fill("{id} {zz}", { id = 1 }), "1 {zz}")
	eq(ctl.fill("{id}", nil), "{id}")
	eq(ctl.fill(nil, {}), "")
	eq(ctl.fill("", {}), "")
end)

-- the clear toggle stays enabled while R, C or I is drawn, for its
-- tooltip (a disabled button shows none [計測]), so pressing it
-- there must change nothing: the guard is in setClear, the one way in
test("controller: clear cannot be changed while R, C or I is drawn; idle and N can", function()
	local c = ctl.new(readersOf(fakeWorld()))
	eq(ctl.clearAllowed(c), true, "idle")
	for _, u in ipairs({ "R", "C", "I" }) do
		ctl.setMode(c, u)
		eq(ctl.clearAllowed(c), false, u)
		eq(ctl.setClear(c), false, u .. ": a press keeps it off"); eq(c.clear, false)
		eq(ctl.setClear(c, true), false, u .. ": on refused"); eq(c.clear, false)
		ctl.setMode(c, "idle")
	end
	-- on before R stays on through R (and is not used: only N clears),
	-- and R cannot turn it off either
	ctl.setClear(c, true); ctl.setMode(c, "R")
	eq(ctl.setClear(c), true, "R: a press keeps it on"); eq(ctl.setClear(c, false), true); eq(c.clear, true)
	ctl.setMode(c, "N"); eq(ctl.clearAllowed(c), true, "N")
	eq(ctl.setClear(c), false, "N: a press turns it off"); eq(ctl.setClear(c), true)
	ctl.setMode(c, "pick"); eq(ctl.clearAllowed(c), true, "pick"); eq(ctl.setClear(c, false), false)
end)

-- picking and sizing always take the junction itself, whatever snap says:
-- the toggle is grey there but enabled for its tooltip, as clear's
test("controller: snap cannot be changed while auto-placing; it comes back as it was", function()
	local c = ctl.new(readersOf(fakeWorld()))
	for _, on in ipairs({ true, false }) do
		ctl.setSnap(c, on)
		ctl.setMode(c, "pick")
		for _, mode in ipairs({ "pick", "size" }) do
			if mode == "size" then toSize(c, { 1, 1 }) end
			eq(c.mode, mode); eq(ctl.snapAllowed(c), false, mode)
			eq(ctl.setSnap(c), on, mode .. ": a press changes nothing")
			eq(ctl.setSnap(c, not on), on, mode .. ": nor does a value"); eq(c.snap, on)
		end
		ctl.cancel(c)
		eq(c.mode, "idle"); eq(ctl.snapAllowed(c), true); eq(c.snap, on, "as before the picking")
	end
	-- after an add as well
	toSize(c, { 1, 1 }); ctl.click(c, { 300, 0 })
	eq(c.sent, 1); eq(c.mode, "idle"); eq(c.snap, false)
	-- drawing and editing use it: a press changes it
	for _, u in ipairs({ "R", "C", "I", "N" }) do
		ctl.setMode(c, u); eq(ctl.snapAllowed(c), true, u)
		eq(ctl.setSnap(c), true, u); eq(ctl.setSnap(c), false, u)
	end
	local e, _, _, nId = ctlWithZones()
	ctl.select(e, nId); eq(e.mode, "edit")
	eq(ctl.snapAllowed(e), true, "edit"); eq(ctl.setSnap(e), false); eq(ctl.setSnap(e), true)
end)

test("controller: clear now goes with the next N zone; the town at the junction goes with add", function()
	local c = ctl.new(readersOf(fakeWorld()))
	eq(c.clear, false, "off at first")
	eq(ctl.setClear(c), true); eq(ctl.setClear(c), false)
	eq(ctl.setClear(c, true), true); eq(ctl.setClear(c, "yes"), false, "only true turns it on")
	-- a drawn N carries the toggle as it is at the release
	ctl.setClear(c, true)
	ctl.setMode(c, "N"); ctl.press(c, { 0, 0 }); ctl.move(c, { 200, 100 })
	local _, ev = ctl.click(c, { 200, 100 })
	eq(ev.name, E.addDrawn); eq(ev.param.clear, true)
	ctl.setClear(c, false)
	ctl.press(c, { 0, 0 }); ctl.move(c, { 200, 100 })
	_, ev = ctl.click(c, { 200, 100 })
	eq(ev.param.clear, false)
	-- only N clears: the other uses are drawn over what stands
	ctl.setClear(c, true); ctl.setMode(c, "R")
	ctl.press(c, { 0, 0 }); _, ev = ctl.click(c, { 200, 100 })
	eq(ev.param.use, "R"); eq(ev.param.clear, false)
	ctl.setMode(c, "idle"); ctl.setClear(c, false)
	-- the town at the junction; anything but an entity id is no town
	local function add()
		toSize(c, { 5, 6 })
		local _, e = ctl.click(c, { 300, 0 })
		return e
	end
	local asked
	c.townAt = function(p) asked = p; return 17 end
	ev = add()
	eq(ev.name, E.add); eq(ev.param.town, 17); eq(asked[1], 0); eq(asked[2], 0)
	for _, bad in ipairs({ -1, 2.5, "x", math.huge, 0 / 0, false }) do
		c.townAt = function() return bad end
		ev = add()
		eq(ev.param.town, nil, "no town for " .. tostring(bad))
	end
	c.townAt = function() error("no api") end
	ev = add()
	eq(ev.name, E.add, "a reader that raises still adds"); eq(ev.param.town, nil)
	c.townAt = nil
	ev = add()
	eq(ev.param.town, nil)
	eq(ctl.view(c).clear, false)
end)

test("controller: a town that has a zone: the message names it, or not when the name is unreadable", function()
	local c = ctl.new()
	eq(ctl.message(c), nil, "no refusal")
	ctl.answer(c, { ok = false, why = "town_has_zone", town = 17, id = 1 })
	eq(c.why, "town_has_zone"); eq(c.whyTown, 17); eq(ctl.view(c).whyTown, 17)
	local key, vals = ctl.message(c, function(t) return t == 17 and "Oakham" or nil end)
	eq(key, "EZ_WHY_TOWN_HAS_ZONE"); eq(vals.town, "Oakham")
	for _, nameOf in ipairs({ false, function() return "" end, function() return 5 end, function() error("gone") end }) do
		key, vals = ctl.message(c, nameOf or nil)
		eq(key, ctl.WHY_TOWN_ANON); eq(next(vals), nil)
	end
	-- a refusal without a town number
	ctl.answer(c, { ok = false, why = "town_has_zone" })
	eq(c.whyTown, nil)
	eq(ctl.message(c, function() return "Oakham" end), ctl.WHY_TOWN_ANON)
	-- another refusal clears the town; a success clears both
	ctl.answer(c, { ok = false, why = "overlap", town = 17 })
	eq(c.whyTown, nil)
	key, vals = ctl.message(c, function() return "Oakham" end)
	eq(key, "EZ_WHY_OVERLAP"); eq(next(vals), nil)
	ctl.answer(c, { ok = true })
	eq(c.whyTown, nil); eq(ctl.message(c), nil)
end)

-- a confirm, then the window closed before or
-- after the game's answer. The window is the only place the reason shows
-- (no game notice), so a close keeps it.
local function confirmAdd(c, seq)
	toSize(c, { 5, 6 })
	local _, ev = ctl.click(c, { 300, 0 })
	eq(ev.name, E.add)
	ctl.wait(c, seq) -- what the layer script's send does
	return ev
end
local REFUSED = function(seq) return { ok = false, why = "town_has_zone", town = 17, seq = seq } end
local NAME = function(t) return t == 17 and "Oakham" or nil end

test("controller: an answer that comes while the window is closed shows on reopening", function()
	local c = ctl.new(readersOf(fakeWorld()))
	confirmAdd(c, 101)
	eq(c.mode, "idle"); eq(c.waitSeq, 101); eq(c.why, nil)
	ctl.close(c)
	eq(c.waitSeq, 101, "a close keeps the awaited seq")
	-- the answer reaches state.last while closed, but in play the layer
	-- script calls receive only from the panel's refresh, which runs while
	-- open: on reopening, reopen first and then refresh(true) -> receive
	-- (layer.script.lua onMount). The e2e bridge's refresh can read it while
	-- closed: the next test.
	ctl.reopen(c)
	eq(c.why, nil, "nothing kept yet: the answer is not read before the refresh")
	eq(ctl.receive(c, REFUSED(101)), true)
	eq(c.why, "town_has_zone"); eq(c.whyTown, 17)
	local key, vals = ctl.message(c, NAME)
	eq(key, "EZ_WHY_TOWN_HAS_ZONE"); eq(vals.town, "Oakham")
	eq(ctl.view(c).kept, "town_has_zone")
end)

test("controller: an answer read while closed (the e2e bridge's refresh after close or view) shows on reopening", function()
	local c = ctl.new(readersOf(fakeWorld()))
	confirmAdd(c, 103)
	ctl.close(c)
	eq(ctl.receive(c, REFUSED(103)), true)
	eq(c.waitSeq, nil)
	ctl.reopen(c)
	eq(c.why, "town_has_zone"); eq(c.whyTown, 17)
	eq(ctl.view(c).kept, "town_has_zone")
end)

test("controller: an answer that came before the close shows again on reopening, more than once", function()
	local c = ctl.new(readersOf(fakeWorld()))
	confirmAdd(c, 102)
	eq(ctl.receive(c, REFUSED(102)), true)
	eq(c.why, "town_has_zone")
	ctl.close(c)
	eq(c.why, nil, "closed: shown nowhere (as before)"); eq(c.mode, "idle")
	ctl.reopen(c)
	eq(c.why, "town_has_zone"); eq(c.whyTown, 17)
	eq((ctl.message(c, NAME)), "EZ_WHY_TOWN_HAS_ZONE")
	-- closing again without doing anything keeps it again
	ctl.close(c); ctl.reopen(c)
	eq(c.why, "town_has_zone")
	-- a refusal of the window's own shown over it (not the game's): the
	-- game's is not brought back, nor the window's own
	c.why, c.whyTown = "not_junction", nil
	ctl.close(c); ctl.reopen(c)
	eq(c.why, nil); eq(c.kept, nil)
end)

test("layer.script.lua: send, the refresh, open and close go through wait, receive, reopen and close", function()
	local fh = assert(io.open(root .. "/content/gui/easy_zoning/layer.script.lua"))
	local script = fh:read("*a"); fh:close()
	for _, k in ipairs({ "controller.wait(S.ctl, seq)", "controller.receive(S.ctl,", "controller.reopen(c)", "controller.close(c)" }) do
		truthy(script:find(k, 1, true), "layer.script.lua: " .. k)
	end
	-- the awaited seq is the controller's only: no second copy to drift
	eq(script:find("S.waitSeq", 1, true), nil)
	-- reopen comes before the opening's refresh (an answer while closed wins)
	truthy(script:find("controller.reopen(c)", 1, true) < script:find("refresh(true)", 1, true))
end)

test("controller: a success shows nothing after a close, as before", function()
	for _, before in ipairs({ true, false }) do
		local c = ctl.new(readersOf(fakeWorld()))
		confirmAdd(c, 103)
		if before then eq(ctl.receive(c, { ok = true, id = 4, seq = 103 }), true) end
		ctl.close(c)
		if not before then eq(ctl.receive(c, { ok = true, id = 4, seq = 103 }), true) end
		ctl.reopen(c)
		eq(c.why, nil); eq(c.kept, nil); eq(ctl.message(c), nil)
		eq(c.mode, "idle")
	end
end)

test("controller: the next confirm drops the kept refusal; a moved-past one is not brought back", function()
	local c = ctl.new(readersOf(fakeWorld()))
	confirmAdd(c, 104)
	ctl.receive(c, REFUSED(104))
	ctl.close(c); ctl.reopen(c)
	eq(c.why, "town_has_zone")
	-- the next confirm: the old reason goes, and its answer is a new one
	confirmAdd(c, 105)
	eq(c.kept, nil); eq(c.why, nil)
	ctl.close(c); ctl.reopen(c)
	eq(c.why, nil, "no old reason while the new answer is awaited")
	eq(ctl.receive(c, REFUSED(104)), false, "the old seq's answer is not taken")
	eq(c.why, nil); eq(c.waitSeq, 105)
	eq(ctl.receive(c, { ok = false, why = "overlap", seq = 105 }), true)
	eq(c.why, "overlap"); eq(c.whyTown, nil)
	-- the player moved on (pressed a mode button: the text went), then
	-- closed: the reason is not shown again
	ctl.setMode(c, "pick"); eq(c.why, nil)
	ctl.close(c); ctl.reopen(c)
	eq(c.why, nil); eq(c.kept, nil)
end)

test("controller: the window's own same text after the player moved past does not bring the game's back", function()
	local c = ctl.new(readersOf(fakeWorld()))
	confirmAdd(c, 106)
	ctl.receive(c, REFUSED(106))
	-- a mode button, then the window's own town_has_zone for the same town
	-- (a taken junction under the mouse): the game's is gone already
	ctl.setMode(c, "pick"); eq(c.kept, nil)
	c.why, c.whyTown = "town_has_zone", 17
	ctl.close(c); ctl.reopen(c)
	eq(c.why, nil, "not the game's old refusal")
	-- selecting a zone moves past it too
	confirmAdd(c, 107)
	ctl.receive(c, REFUSED(107))
	ctl.select(c, 999); eq(c.kept, nil)
	-- the same reason for another town is another text: not kept
	confirmAdd(c, 108)
	ctl.receive(c, REFUSED(108))
	c.whyTown = 18
	ctl.close(c); ctl.reopen(c)
	eq(c.why, nil); eq(c.kept, nil)
end)

test("controller: forget (a load) drops the kept refusal and the awaited seq", function()
	local c = ctl.new(readersOf(fakeWorld()))
	ctl.forget(c); eq(c.kept, nil); eq(c.waitSeq, nil)
	confirmAdd(c, 109)
	ctl.receive(c, REFUSED(109))
	ctl.close(c)
	ctl.forget(c)
	ctl.reopen(c)
	eq(c.why, nil); eq(c.kept, nil)
	confirmAdd(c, 110)
	ctl.close(c); ctl.forget(c)
	eq(ctl.receive(c, REFUSED(110)), false, "the game before's answer is not taken")
	ctl.reopen(c); eq(c.why, nil)
end)

test("controller: edge cases: nil, an empty answer, another seq, no wait, nil seq", function()
	local c = ctl.new(readersOf(fakeWorld()))
	-- nothing awaited: nothing taken
	eq(ctl.receive(c, REFUSED(1)), false); eq(c.why, nil)
	eq(ctl.receive(c, REFUSED(nil)), false, "no wait and no seq")
	ctl.reopen(c); eq(c.why, nil, "reopen with nothing kept")
	ctl.close(c); eq(c.kept, nil)
	confirmAdd(c, 106)
	for _, bad in ipairs({ false, "x", 5 }) do eq(ctl.receive(c, bad), false) end
	eq(ctl.receive(c, nil), false)
	eq(ctl.receive(c, {}), false, "an empty answer has no seq")
	eq(ctl.receive(c, REFUSED(107)), false, "another seq")
	eq(ctl.receive(c, REFUSED("106")), false, "a seq of another type")
	eq(c.waitSeq, 106); eq(c.why, nil); eq(c.kept, nil)
	-- a refusal without why is "other", kept as well
	eq(ctl.receive(c, { ok = false, seq = 106 }), true)
	eq(c.why, "other"); eq(c.kept.why, "other")
	ctl.close(c); ctl.reopen(c)
	eq(c.why, "other"); eq(ctl.message(c), ctl.WHY_OTHER)
	-- taken once: the same answer read again is not taken again
	eq(ctl.receive(c, { ok = false, seq = 106 }), false)
	-- a wait without a seq (nil) awaits nothing
	ctl.wait(c, nil)
	eq(c.kept, nil); eq(ctl.receive(c, REFUSED(nil)), false)
end)

test("controller: the kept refusal is the GUI's only: not in the event, not in the game's state", function()
	local c, s, w = ctlWithZones()
	confirmAdd(c, 108)
	ctl.receive(c, REFUSED(108))
	ctl.close(c)
	local ev = confirmAdd(c, 109)
	for k in pairs(ev.param) do
		truthy(k ~= "kept" and k ~= "why" and k ~= "waitSeq", "the add carries no kept answer: " .. tostring(k))
	end
	-- the game handles the add as ever; its state has no field of the window
	local last = game.handle(s, ev.name, ev.param, w)
	eq(type(last), "table")
	for _, k in ipairs({ "kept", "waitSeq", "why" }) do eq(s[k], nil, "state." .. k) end
	-- a fresh controller (a load builds the window again) keeps nothing
	local c2 = ctl.new(readersOf(w))
	eq(c2.kept, nil); eq(c2.waitSeq, nil)
	ctl.reopen(c2); eq(c2.why, nil)
end)

test("controller.zoneInfo: the type key of the zone window", function()
	eq(ctl.zoneInfo({ id = 1, kind = "auto", node = 5, radius = 300, parcels = { { use = "R" } } }), "EZ_USE_R")
	eq(ctl.zoneInfo({ id = 1, kind = "auto", parcels = { { use = "C" }, { use = "R" } } }), "EZ_USE_C", "the first parcel")
	eq(ctl.zoneInfo({ id = 1, kind = "auto", parcels = { { use = "I" } } }), "EZ_USE_I")
	eq(ctl.zoneInfo({ id = 1, kind = "auto" }), "EZ_USE_R", "no parcels: residential")
	eq(ctl.zoneInfo({ id = 1, kind = "auto", parcels = {} }), "EZ_USE_R", "empty parcels: residential")
	eq(ctl.zoneInfo({ id = 1, kind = "auto", parcels = { { use = "X" } } }), "EZ_USE_R", "an unknown use")
	eq(ctl.zoneInfo({ id = 1, kind = "auto", parcels = { userdata() } }), "EZ_USE_R")
	eq(ctl.zoneInfo({ id = 2, kind = "N", poly = square(0, 0, 10), clear = true }), "EZ_USE_N")
	eq(ctl.zoneInfo({ id = 2, kind = "N" }), "EZ_USE_N", "an N zone without a polygon")
	eq(ctl.zoneInfo(nil), nil); eq(ctl.zoneInfo({}), nil, "no kind"); eq(ctl.zoneInfo(5), nil)
	eq(ctl.zoneInfo(userdata()), nil); eq(ctl.zoneInfo("N"), nil)
	eq(ctl.USE.R, "EZ_USE_R"); eq(ctl.USE.C, "EZ_USE_C"); eq(ctl.USE.I, "EZ_USE_I")
end)

test("controller.markColor: the edit points in the selected zone's colour", function()
	local function colorOf(zone)
		local c = ctl.new()
		ctl.setZones(c, { zone })
		c.selected = zone.id
		return ctl.markColor(c)
	end
	local function same(got, use, msg)
		local want = game.color(use, game.DRAG_ALPHA)
		eq(type(got), "table", msg)
		for k = 1, 4 do eq(got[k], want[k], (msg or use) .. " [" .. k .. "]") end
	end
	same(colorOf({ id = 1, kind = "auto", parcels = { { use = "R" } } }), "R")
	same(colorOf({ id = 1, kind = "auto", parcels = { { use = "C" }, { use = "R" } } }), "C", "the first parcel")
	same(colorOf({ id = 1, kind = "auto", parcels = { { use = "I" } } }), "I")
	same(colorOf({ id = 2, kind = "N", poly = square(0, 0, 10) }), "N")
	-- read as the zone window reads it: residential when the use is not read
	same(colorOf({ id = 1, kind = "auto" }), "R", "no parcels")
	same(colorOf({ id = 1, kind = "auto", parcels = {} }), "R", "empty parcels")
	same(colorOf({ id = 1, kind = "auto", parcels = { userdata() } }), "R", "a userdata parcel")
	same(colorOf({ id = 1, kind = "auto", parcels = { { use = "X" } } }), "R", "an unknown use")
	-- no zone to read: nil, the layer keeps its white
	eq(colorOf({ id = 1 }), nil, "no kind")
	local c = ctl.new()
	eq(ctl.markColor(c), nil, "nothing selected")
	c.selected = 9; eq(ctl.markColor(c), nil, "an unknown id")
	c.zones = { userdata() }; eq(ctl.markColor(c), nil, "a userdata in the zones")
	c.zones = 5; eq(ctl.markColor(c), nil, "zones not a table")
	eq(ctl.markColor(nil), nil); eq(ctl.markColor(userdata()), nil)
	-- a fresh table each time, so the layer cannot change the palette
	local a = colorOf({ id = 1, kind = "auto", parcels = { { use = "R" } } })
	a[1] = 0
	same(colorOf({ id = 1, kind = "auto", parcels = { { use = "R" } } }), "R", "palette kept")
end)

test("controller: select from idle goes to edit; an unknown id stays idle with no_zone", function()
	local c = ctl.new()
	ctl.setZones(c, { { id = 3, kind = "auto", parcels = { { use = "C" } } }, { id = 4, kind = "N", poly = square(0, 0, 10) } })
	eq(c.mode, "idle")
	eq(ctl.select(c, 3), "edit"); eq(c.selected, 3)
	eq(ctl.select(c, 4), "edit"); eq(c.selected, 4, "another zone switches")
	ctl.deselect(c); eq(c.mode, "idle"); eq(c.selected, nil)
	eq(ctl.select(c, 99), "idle"); eq(c.selected, nil); eq(c.why, "no_zone")
	eq(ctl.select(c, nil), "idle"); eq(c.why, "no_zone")
end)

test("controller: remove of the selected zone sends remove and leaves edit; another zone keeps it", function()
	local c = ctl.new()
	ctl.setZones(c, { { id = 3, kind = "auto", parcels = { { use = "C" } } }, { id = 4, kind = "N", poly = square(0, 0, 10) } })
	ctl.select(c, 3)
	local ev = ctl.remove(c, 4)
	eq(ev.name, game.EVENTS.remove); eq(ev.param.id, 4)
	eq(c.mode, "edit"); eq(c.selected, 3, "an unselected zone's remove keeps the selection")
	ev = ctl.remove(c, 3)
	eq(ev.name, game.EVENTS.remove); eq(ev.param.id, 3)
	eq(c.mode, "idle"); eq(c.selected, nil)
end)

-- strings.json as text, for the checks of its keys
local function stringsText()
	local fh = assert(io.open(root .. "/strings.json"))
	local text = fh:read("*a"); fh:close()
	return text
end
-- the game's languages, each with a block in strings.json (their keys and
-- fields against English: tests/test_i18n.py)
local LANGUAGES = 13
-- the ja block alone: other languages follow it
local function jaBlock(text)
	return (assert(text:match('\n\t"ja": (%b{})')))
end

test("strings: every key the window shows is in every language, with its fields; no 足す or 置く", function()
	local text = stringsText()
	local keys = { ctl.WHY_OTHER, ctl.WHY_TOWN_ANON, "EZ_CLEAR", "EZ_CLEAR_ONLY_N", "EZ_ZONE_TITLE", "EZ_USE_N",
		"EZ_WAITING", "EZ_SIZE", "EZ_ADD", "EZ_ADD_AUTO", "EZ_SNAP", "EZ_SNAP_ONLY_POINTS", "EZ_REMOVE",
		"EZ_REPLACE", "EZ_REPLACE_TIP", "EZ_REPLACED", "EZ_REPLACED_NONE", "EZ_REPLACED_KEPT", "EZ_REPLACED_UNREAD",
		"EZ_AUTO_CANCEL", "EZ_SHAPE_RECT", "EZ_SHAPE_POLY", "EZ_USE_R", "EZ_USE_C", "EZ_USE_I" }
	for _, t in ipairs({ ctl.WHY, ctl.HINT, ctl.USE }) do
		for _, k in pairs(t) do keys[#keys + 1] = k end
	end
	for _, k in ipairs(keys) do
		local _, n = text:gsub('"' .. k .. '"', "")
		eq(n, LANGUAGES, k .. " in every language")
	end
	for _, f in ipairs({ { "EZ_WHY_TOWN_HAS_ZONE", "{town}" }, { "EZ_WAITING", "{n}" }, { "EZ_SIZE", "{r}" },
			{ "EZ_ZONE_TITLE", "{id}" },
			{ "EZ_REPLACED", "{n}" }, { "EZ_REPLACED_UNREAD", "{n}" } }) do
		local _, n = text:gsub('"' .. f[1] .. '": "[^"]*' .. f[2]:gsub("[{}]", "%%%0"), "")
		eq(n, LANGUAGES, f[1] .. " has " .. f[2] .. " in every language")
	end
	-- the clear toggle's two tooltips: what it does, and why
	-- it cannot be pressed while R, C or I is drawn. The removal runs only
	-- in an update with time running (dt 0 while paused does nothing,
	-- measured 2026-12-22), so the text says so and no longer says "now"
	for _, f in ipairs({ { "EZ_CLEAR", "Remove the lots in the zone, finished buildings included (rebuilds the streets along it). Works only while time is running" },
			{ "EZ_CLEAR", "区域の中の区画を、建ち終わった建物ごと消す（面する道路を作り直す）。時間が進んでいる間だけ動きます" },
			{ "EZ_CLEAR_ONLY_N", "Only for a No building zone" },
			{ "EZ_CLEAR_ONLY_N", "建設禁止の区域を描くときだけ選べます" },
			-- and snap's, while the auto placing goes on
			{ "EZ_SNAP_ONLY_POINTS", "Only for clicking points and dragging points" },
			{ "EZ_SNAP_ONLY_POINTS", "ポイントで描くときと、点をドラッグするときだけ有効になります" } }) do
		truthy(text:find('"' .. f[1] .. '": "' .. f[2] .. '"', 1, true), f[1] .. ": " .. f[2])
	end
	-- the icon toggles show on and off by their look, as Town Zoning's: no
	-- ": on" / ": 入" texts are left
	for _, k in ipairs({ "EZ_SNAP_ON", "EZ_SNAP_OFF", "EZ_CLEAR_ON", "EZ_CLEAR_OFF" }) do
		eq(text:find('"' .. k .. '"', 1, true), nil, k)
	end
	for _, w in ipairs({ ": on", ": off", ": 入", ": 切" }) do
		eq(text:find(w, 1, true), nil, w)
	end
	-- the UI words of the project: no 足す or 置く in the texts (配置 of
	-- 自動配置 is a noun, not 置く, and would match 置か in 自動配置か;
	-- 置き換える is a word of its own, the button's name)
	local plain = text:gsub("配置", ""):gsub("置き換え", "")
	for _, w in ipairs({ "足す", "足し", "足さ", "置く", "置き", "置い", "置か", "置け" }) do
		eq(plain:find(w, 1, true), nil, w)
	end
end)

test("removed: the radius buttons, Edit and the auto mode are gone from the controller and the texts", function()
	eq(ctl.edit, nil); eq(ctl.stepRadius, nil); eq(ctl.setRadius, nil)
	local c = ctl.new()
	eq(ctl.setMode(c, "auto"), "idle", "no auto mode"); eq(ctl.setMode(c, "edit"), "idle", "edit is select's")
	eq(c.radius, nil)
	local text = stringsText()
	for _, k in ipairs({ "EZ_RADIUS", "EZ_SHARED_CENTER", "EZ_WHY_SHARED_CENTER", "EZ_EDIT", "EZ_EDIT_DONE",
			"EZ_HINT_AUTO", "EZ_ROW_AUTO", "EZ_ROW_AUTO_TOWN" }) do
		eq(text:find('"' .. k .. '"', 1, true), nil, k)
	end
	eq(ctl.WHY.shared_center, nil)
	-- nor in the window: no radius buttons, no Edit, no stepRadius
	local fh = assert(io.open(root .. "/content/gui/easy_zoning/layer.script.lua"))
	local script = fh:read("*a"); fh:close()
	for _, k in ipairs({ "EZ_EDIT\"", "EZ_RADIUS", "stepRadius", "setZoneCircle", "EZ_HINT_AUTO" }) do
		eq(script:find(k, 1, true), nil, "layer.script.lua: " .. k)
	end
end)

test("removed: the zone list's keys are gone from the texts and controller.row from the controller", function()
	eq(ctl.row, nil)
	local text = stringsText()
	for _, k in ipairs({ "EZ_ZONES", "EZ_NO_ZONES", "EZ_ROW_N", "EZ_ROW_N_CLEAR", "EZ_ROW_AUTO_USE",
			"EZ_ROW_AUTO_USE_TOWN", "EZ_ROW_MIGRATED_TZ", "EZ_ROW_MIGRATED_SZ" }) do
		eq(text:find('"' .. k .. '"', 1, true), nil, k)
	end
	-- the keys added, in both languages, word for word
	truthy(text:find('"EZ_ZONE_TITLE": "Zone {id}"', 1, true), "en title")
	truthy(text:find('"EZ_ZONE_TITLE": "区域 {id}"', 1, true), "ja title")
	truthy(text:find('"EZ_USE_N": "No building"', 1, true), "en N")
	truthy(text:find('"EZ_USE_N": "建設禁止"', 1, true), "ja N")
	local fh = assert(io.open(root .. "/content/gui/easy_zoning/layer.script.lua"))
	local script = fh:read("*a"); fh:close()
	for _, k in ipairs({ "zoneRows", "EZ_ZONES", "EZ_NO_ZONES", "EZ_ROW_", "controller.row(" }) do
		eq(script:find(k, 1, true), nil, "layer.script.lua: " .. k)
	end
end)

------------------------------------------------------------------------
-- the data layers (layers.lua)
------------------------------------------------------------------------

local layers = require("hummer_easy_zoning::/gui/easy_zoning/layers.lua")

test("layers.read: none, a tag, unknown; readers that raise or answer nothing are unknown", function()
	eq(#layers.LIST, 10); eq(layers.BUTTON[layers.TOWNS_TAG], layers.TOWNS_BUTTON)
	local seen = {}
	for i, e in ipairs(layers.LIST) do
		eq(layers.TAGS[i], e[1]); truthy(e[2]:find("Button$"), e[2])
		truthy(not seen[e[1]] and not seen[e[2]], "twice: " .. e[1]); seen[e[1]], seen[e[2]] = true, true
	end
	local function vis(on) return function(id) eq(id, layers.WINDOW_ID); return on end end
	eq(layers.read(vis(false), function() error("not asked") end), "none")
	eq(layers.read(vis(true), function() return { ["menu.layers.noise"] = true } end), "menu.layers.noise")
	-- the first in the ridge's order when two answer; false and nil do not
	eq(layers.read(vis(true), function() return { ["menu.layers.noise"] = {}, [layers.TOWNS_TAG] = 1 } end), layers.TOWNS_TAG)
	eq(layers.read(vis(true), function() return { [layers.TOWNS_TAG] = false } end), "unknown")
	eq(layers.read(vis(true), function() return {} end), "unknown")
	eq(layers.read(vis(true), function() return nil end), "unknown")
	eq(layers.read(vis(true), function() error("boom") end), "unknown")
	eq(layers.read(vis(true), nil), "unknown")
	eq(layers.read(function() error("boom") end, nil), "unknown", "never none when the reader raises")
	eq(layers.read(nil, nil), "unknown")
	eq(layers.read(vis(nil), nil), "none", "not visible")
	-- a userdata-like state that raises on index is skipped, not raised
	local bad = setmetatable({}, { __index = function() error("no field") end })
	eq(layers.read(vis(true), function() return bad end), "unknown")
end)

test("layers.restoreAction: the 10 pairs of before and now; openId", function()
	local T, N = layers.TOWNS_TAG, "menu.layers.noise"
	local cases = {
		-- now not the towns layer (another, or none: the player closed it)
		-- is the player's: left alone
		{ "none", "none", nil }, { "none", N, nil }, { N, "none", nil }, { N, N, nil },
		{ "none", T, "close" }, { "none", "unknown", "close" },
		{ N, T, "open:menu.layers.noiseButton" }, { N, "unknown", "open:menu.layers.noiseButton" },
		{ T, T, "keep" }, { "unknown", T, "keep" },
	}
	for _, k in ipairs(cases) do
		eq(layers.restoreAction(k[1], k[2]), k[3], tostring(k[1]) .. " / " .. tostring(k[2]))
	end
	eq(layers.restoreAction("unknown", nil), "keep", "now not read")
	eq(layers.restoreAction(nil, T), "keep", "before not read")
	eq(layers.restoreAction("menu.layers.made_up", T), "keep", "a tag not in the list")
	eq(layers.openId("open:menu.layers.noiseButton"), "menu.layers.noiseButton")
	eq(layers.openId("close"), nil); eq(layers.openId("keep"), nil); eq(layers.openId(nil), nil); eq(layers.openId(3), nil)
end)

------------------------------------------------------------------------
-- 16: the e2e mailbox (e2e_proto.lua) and the window's side (e2e_bridge.lua)
------------------------------------------------------------------------

local proto = require("hummer_easy_zoning::/gui/easy_zoning/e2e_proto.lua")
local bridge = require("hummer_easy_zoning::/gui/easy_zoning/e2e_bridge.lua")

test("proto: check takes the ops, fills reach, refuses typos and bad points", function()
	-- the probe's own: preview {x, y, r?} or {p}, layer {layer}
	local pa = proto.check("preview", { x = 3, y = 4 })
	eq(pa.p[1], 3); eq(pa.p[2], 4); eq(pa.r, nil)
	eq(proto.check("preview", { p = { 5, 6 }, r = "250" }).r, 250)
	eq(select(2, proto.check("preview", {})), "preview needs x and y (world metres)")
	eq(select(2, proto.check("preview", { x = 1, y = 2, r = "big" })), "r must be a number (metres)")
	eq(proto.check("preview", { x = 1, y = 2, r = 0 / 0 }), nil, "NaN r")
	eq(proto.check("preview", { x = "a", y = 2 }), nil)
	eq(proto.check("layer", { layer = "menu.layers.noiseButton" }).layer, "menu.layers.noiseButton")
	eq(proto.check("layer", {}), nil); eq(proto.check("layer", { layer = "" }), nil); eq(proto.check("layer", { layer = 3 }), nil)
	eq(proto.check("open").reach, nil)
	-- the proto side: the modes the panel's buttons give, an old "n" refused
	for _, m in ipairs({ "pick", "R", "C", "I", "N", "idle" }) do
		eq(proto.check("mode", { mode = m }).mode, m, m)
	end
	for _, m in ipairs({ "n", "X", "auto", "draw", 3 }) do
		local a, why = proto.check("mode", { mode = m })
		eq(a, nil, tostring(m)); eq(why, "bad mode", tostring(m))
	end
	eq(proto.check("mode", {}), nil, "no mode")
	local am = proto.check("mode", { mode = "N", shape = "poly" })
	eq(am.mode, "N"); eq(am.shape, "poly")
	eq(proto.check("mode", { mode = "R" }).shape, nil, "shape left out: the panel's stays")
	eq(select(2, proto.check("mode", { mode = "R", shape = "circle" })), "bad shape")
	eq(proto.check("shape", { shape = "rect" }).shape, "rect")
	eq(proto.check("shape", { shape = "poly" }).shape, "poly")
	eq(select(2, proto.check("shape", { shape = "lasso" })), "bad shape")
	eq(select(2, proto.check("shape", {})), "bad shape")
	-- drag with hold: press and move only (the rect held)
	eq(proto.check("drag", { from = { 0, 0 }, to = { 30, 30 }, hold = true }).hold, true)
	eq(proto.check("drag", { from = { 0, 0 }, to = { 30, 30 } }).hold, nil)
	eq(proto.check("drag", { from = { 0, 0 }, to = { 30, 30 }, hold = "yes" }), nil)
	-- angle: the camera's angle the press reads, given by the probe
	eq(proto.check("drag", { from = { 0, 0 }, to = { 30, 30 }, angle = 0.5 }).angle, 0.5)
	eq(proto.check("drag", { from = { 0, 0 }, to = { 30, 30 } }).angle, nil)
	eq(proto.check("drag", { from = { 0, 0 }, to = { 30, 30 }, angle = "x" }), nil)
	eq(proto.check("drag", { from = { 0, 0 }, to = { 30, 30 }, angle = 0 / 0 }), nil)
	eq(proto.check("radius", { step = 1 }), nil, "no radius op: the mouse sets the size")
	eq(proto.check("edit", { id = 3 }), nil, "no edit op: select")
	eq(proto.check("snap", {}).on, nil)
	eq(proto.check("snap", { on = "yes" }), nil)
	eq(proto.check("clear", {}).on, nil); eq(proto.check("clear", { on = true }).on, true)
	eq(proto.check("clear", { on = 1 }), nil)
	eq(proto.check("select", { id = "3" }).id, 3); eq(proto.check("select", {}), nil)
	eq(proto.check("remove", {}), nil)
	for _, op in ipairs({ "confirm", "cancel", "deselect" }) do truthy(proto.check(op), op .. " needs no point") end
	for _, op in ipairs({ "pick", "size" }) do
		eq(proto.check(op, {}), nil, op .. " needs p")
		eq(proto.check(op, { p = { x = 3, y = 4 } }).p[2], 4)
		eq(proto.check(op, { p = { 3, 4 } }).reach, nil, op .. " is no press")
	end
	local a = proto.check("press", { p = { x = 1, y = 2 } })
	eq(a.p[1], 1); eq(a.p[2], 2); eq(a.reach, input.GRAB_FALLBACK_M)
	eq(proto.check("click", { p = { 1, 2 } }).reach, input.GRAB_FALLBACK_M, "a click presses too")
	eq(proto.check("double", { p = { 1, 2 }, reach = 5 }).reach, 5)
	eq(proto.check("click", { p = { 0 / 0, 2 } }), nil, "nan")
	eq(proto.check("click", { p = { math.huge, 2 } }), nil)
	eq(proto.check("click", {}), nil)
	eq(proto.check("pick", { x = 7, y = -8 }).p[2], -8, "pick takes x and y")
	eq(proto.check("size", { p = { 1, 2 }, x = 9, y = 9 }).p[1], 1, "p wins over x, y")
	eq(select(2, proto.check("pick", { x = 7 })), "pick needs p as [x, y] or x and y (world metres)")
	eq(proto.check("drag", { from = { 0, 0 } }), nil)
	eq(proto.check("fly", {}), nil)
	eq(proto.check("open", 5), nil)
	-- the zone window's: zoneBack's both is optional,
	-- zoneStaleClose needs the serial
	eq(proto.check("zoneUse", { use = "C" }).use, "C")
	for _, u in ipairs({ "N", "", 1 }) do eq((proto.check("zoneUse", { use = u })), nil) end
	eq((proto.check("zoneUse", {})), nil)
	truthy(proto.check("zoneClose")); truthy(proto.check("zoneDelete")); truthy(proto.check("zoneReplace")); eq(proto.check("zoneClose").p, nil)
	eq(proto.check("zoneBack").both, nil); eq(proto.check("zoneBack", { both = true }).both, true)
	eq(proto.check("zoneBack", { both = false }).both, false); eq(proto.check("zoneBack", { both = 1 }), nil)
	eq(proto.check("zoneStaleClose", { serial = "2" }).serial, 2)
	eq(select(2, proto.check("zoneStaleClose", {})), "zoneStaleClose needs serial")
	eq(proto.check("zoneStaleClose", { serial = "x" }), nil)
	eq(proto.check("click", { p = userdata() }), nil)
end)

test("proto: requests age out, reports are kept to KEPT, pending skips the answered", function()
	local list = proto.withRequest(nil, { seq = 1, op = "open", wall = 100 }, 100)
	list = proto.withRequest(list, { seq = 2, op = "view", wall = 100 }, 120)
	eq(#list, 2)
	list = proto.withRequest(list, { seq = 3, op = "view", wall = 200 }, 200)
	eq(#list, 1, "the old ones dropped"); eq(list[1].seq, 3)
	eq(#proto.withoutRequest(list, 3), 0)
	local two = { { seq = 5, wall = 10 }, { seq = 4, wall = 10 }, "junk", { wall = 10 } }
	local rep = { reports = { { seq = 5 } } }
	local p = proto.pending(two, rep, 20)
	eq(#p, 1); eq(p[1].seq, 4)
	eq(#proto.pending(two, nil, 100), 0, "stale")
	eq(#proto.pending(nil, nil, 0), 0)
	local reports = nil
	for i = 1, proto.KEPT + 3 do reports = proto.addReport(reports, { seq = i }) end
	eq(#reports, proto.KEPT); eq(reports[1].seq, 4)
	eq(proto.findReport({ reports = reports }, 13).seq, 13)
	eq(proto.findReport({ reports = reports }, 1), nil)
	eq(proto.findReport(nil, 1), nil)
end)

-- a window on a stand-in save data: what it sends and what it writes
local function fakeWindow()
	local data, sent = {}, {}
	local c, s, w, nId = ctlWithZones()
	local u = { ctl = c, opened = false, nId = nId }
	function u.open() u.opened = true end
	function u.close() u.opened = false end
	function u.isOpen() return u.opened end
	function u.send(ev) sent[#sent + 1] = ev; return true end
	u.refreshes = 0
	function u.refresh() u.refreshes = u.refreshes + 1 end
	local clock = 1000
	bridge.env = {
		getData = function(k) return data[k] end,
		setData = function(k, v) data[k] = v; return true end,
		wallTime = function() return clock end,
		log = function() end,
	}
	bridge.attach(u)
	local seq = 0
	local function ask(op, args)
		seq = seq + 1
		data[proto.REQ_KEY] = proto.withRequest(data[proto.REQ_KEY], { seq = seq, op = op, args = args, wall = clock }, clock)
		bridge.poll()
		return proto.findReport(data[proto.REP_KEY], seq)
	end
	return u, ask, data, sent, function(t) clock = t end
end

test("bridge: open, then pick, size, confirm and cancel through the controller", function()
	local u, ask, data, sent = fakeWindow()
	local r = ask("pick", { p = { 5, 5 } })
	eq(r.ok, false); truthy(r.error:find("not open"))
	r = ask("open")
	eq(r.ok, true); eq(r.result.ui.open, true); eq(r.result.ui.size, 300)
	r = ask("pick", { p = { 5, 5 } })
	eq(r.result.ui.mode, "pick"); eq(r.result.ui.preview.node, 0); eq(r.result.ui.preview.radius, 300)
	eq(#r.result.ui.preview.uses, 4); eq(r.result.ui.rebuilt, 1)
	r = ask("pick", { p = { 6, 5 } }); eq(r.result.ui.rebuilt, 1, "the same junction")
	r = ask("size", { p = { 250, 0 } })
	eq(r.result.ui.mode, "size"); eq(r.result.ui.size, 250); eq(r.result.ui.preview.radius, 250)
	r = ask("confirm")
	eq(r.result.event, E.add); eq(r.result.param.node, 0); eq(r.result.param.radius, 250)
	eq(r.result.sent, true); eq(r.result.ui.mode, "idle"); eq(#sent, 1)
	-- size and confirm without a centre picked
	r = ask("size", { p = { 1, 1 } }); eq(r.ok, false); truthy(r.error:find("no centre"))
	r = ask("confirm"); eq(r.ok, false); truthy(r.error:find("not sizing"))
	-- off the junctions: the place is the centre, and the report says so
	r = ask("pick", { p = { 500, 500 } }).result.ui.preview
	eq(r.free, true); eq(r.center[1], 500); eq(r.angle, 0); eq(r.read, true)
	r = ask("size", { p = { 750, 500 } }); eq(r.ok, true); eq(r.result.ui.size, 250)
	ask("cancel")
	-- cancel: back from pick; in idle not taken (the window would close)
	ask("pick", { p = { 5, 5 } })
	r = ask("cancel"); eq(r.result.consumed, true); eq(r.result.ui.mode, "idle")
	r = ask("cancel"); eq(r.result.consumed, false)
	eq(#sent, 1)
end)

test("bridge: size is refused without a centre and pick goes on", function()
	local u, ask, data, sent = fakeWindow()
	ask("open")
	-- a town that has its zones takes no centre
	u.ctl.townAt = function() return 17 end
	ctl.setZones(u.ctl, { { id = 1, kind = "auto", town = 17 } })
	local r = ask("pick", { p = { 398, 2 } }); eq(r.result.ui.why, "town_has_zone")
	r = ask("size", { p = { 600, 0 } })
	eq(r.ok, false); truthy(r.error:find("no centre picked (town_has_zone)", 1, true)); eq(u.ctl.mode, "pick")
	r = ask("confirm"); eq(r.ok, false); eq(#sent, 0)
	u.ctl.townAt = function() return 18 end
	ask("cancel"); ask("pick", { p = { 5, 5 } })
	r = ask("size", { p = { 250, 0 } }); eq(r.ok, true); eq(r.result.ui.mode, "size")
end)

test("bridge: snap is refused with a reason while auto-placing", function()
	local u, ask, data, sent = fakeWindow()
	ask("open")
	eq(ask("snap", { on = false }).result.ui.snap, false, "idle")
	ask("pick", { p = { 5, 5 } })
	local r = ask("snap", { on = true })
	eq(r.ok, false); truthy(r.error:find("snap not while auto-placing", 1, true)); eq(u.ctl.snap, false)
	ask("size", { p = { 250, 0 } })
	r = ask("snap"); eq(r.ok, false); eq(u.ctl.snap, false); eq(u.ctl.mode, "size")
	ask("cancel")
	eq(ask("snap", { on = true }).result.ui.snap, true, "idle again")
end)

-- an open while open is not pushed again (the
-- push would drop the layer the window opened); the report says so
test("bridge: open while open does not open again and says already", function()
	local u, ask = fakeWindow()
	local opens = 0
	local open = u.open
	u.open = function() opens = opens + 1; open() end
	local r = ask("open")
	eq(r.ok, true); eq(r.result.already, nil); eq(opens, 1)
	r = ask("open")
	eq(r.ok, true); eq(r.result.already, true); eq(opens, 1, "no second open")
	eq(r.result.ui.open, true)
	ask("close")
	r = ask("open")
	eq(r.result.already, nil); eq(opens, 2)
end)

test("bridge: N, select, the point ops, deselect and remove through the controller", function()
	local u, ask, data, sent = fakeWindow()
	local nId = u.nId
	ask("open")
	ask("mode", { mode = "N" })
	local r = ask("drag", { from = { 2000, 2000 }, to = { 2060, 2070 } })
	eq(r.result.event, E.addDrawn); eq(#r.result.param.poly, 4)
	r = ask("select", { id = 99 }); eq(r.ok, false); truthy(r.error:find("no zone"))
	r = ask("select", { id = nId }); eq(r.result.ui.mode, "edit"); eq(r.result.ui.selected, nId)
	-- a click near a point grabs it (the reach a press needs) and drops it
	-- where the mouse is, as press and release in one place do
	r = ask("click", { p = { 1001, 1001 } })
	eq(r.result.consumed, true); eq(r.result.event, E.move)
	eq(r.result.param.p[1], 1001); eq(r.result.param.i, 1)
	r = ask("drag", { from = { 1000, 1000 }, to = { 990, 980 } })
	eq(r.result.event, E.move); eq(r.result.param.p[1], 990)
	r = ask("double", { p = { 1050, 1001 } }); eq(r.result.event, E.addPoint)
	r = ask("right", { p = { 1100, 1050 } }); eq(r.result.event, E.delPoint)
	r = ask("snap", { on = false }); eq(r.result.ui.snap, false)
	r = ask("view"); eq(r.result.ui.selected, nId)
	r = ask("deselect"); eq(r.result.ui.mode, "idle"); eq(r.result.ui.selected, nil)
	r = ask("remove", { id = nId }); eq(r.result.event, E.remove)
	r = ask("fly", {}); eq(r.ok, false)
	truthy(u.refreshes > 0)
	ask("select", { id = nId })
	eq(data[proto.REP_KEY].ui.mode, "edit")
	ask("close"); eq(data[proto.REP_KEY].ui.open, false)
end)

test("bridge: the mode op takes the panel's modes and the shape; drag can hold", function()
	local u, ask, data, sent = fakeWindow()
	ask("open")
	local r = ask("mode", { mode = "n" }); eq(r.ok, false); eq(u.ctl.mode, "idle")
	r = ask("mode", { mode = "X" }); eq(r.ok, false)
	r = ask("mode", { mode = "N", shape = "poly" })
	eq(r.ok, true); eq(r.result.ui.mode, "draw"); eq(r.result.ui.use, "N"); eq(r.result.ui.shape, "poly")
	r = ask("shape", { shape = "rect" }); eq(r.result.ui.shape, "rect")
	eq(ask("shape", { shape = "oval" }).ok, false)
	r = ask("drag", { from = { 0, 0 }, to = { 50, 40 }, hold = true })
	eq(r.result.ui.draft.held, true); eq(r.result.ui.draft.pts[2][1], 50); eq(#sent, 0)
	r = ask("release", { p = { 50, 40 } }); eq(r.result.event, E.addDrawn)
	r = ask("mode", { mode = "pick" }); eq(r.result.ui.mode, "pick")
	bridge.attach(nil)
end)

test("bridge: each request runs once; the view is written only when it changes; no window, no write", function()
	local u, ask, data, sent, setClock = fakeWindow()
	ask("open")
	ask("mode", { mode = "N" })
	ask("drag", { from = { 2000, 2000 }, to = { 2300, 2200 } })
	eq(#sent, 1)
	bridge.poll(); bridge.poll()
	eq(#sent, 1, "an answered request is not run again")
	local writes = 0
	local set = bridge.env.setData
	bridge.env.setData = function(k, v) writes = writes + 1; return set(k, v) end
	bridge.poll()
	eq(writes, 0, "nothing changed")
	ctl.setMode(u.ctl, "pick")
	bridge.poll()
	eq(writes, 1); eq(data[proto.REP_KEY].ui.mode, "pick")
	-- a request older than STALE_WALL is not run
	data[proto.REQ_KEY] = { { seq = 99, op = "close", wall = 1000 } }
	setClock(1000 + proto.STALE_WALL + 1)
	bridge.poll()
	eq(proto.findReport(data[proto.REP_KEY], 99), nil); eq(u.opened, true)
	-- the window raising is reported, not raised
	u.isOpen = function() error("gone") end
	data[proto.REQ_KEY] = { { seq = 100, op = "view", wall = 1031 } }
	eq(pcall(bridge.poll), false, "the view itself raised (host logs it)")
	eq(proto.findReport(data[proto.REP_KEY], 100), nil, "nothing written")
	-- a request whose report fell out of KEPT is not run again (rep.done)
	eq(#proto.pending({ { seq = 3, wall = 1 } }, { done = 5, reports = {} }, 1), 0)
	bridge.attach(nil)
	bridge.poll()
	-- plain copies only plain values
	local cyc = { a = 1 }; cyc.self = cyc
	local p = bridge.plain({ f = function() end, n = 1, s = "x", t = { true }, cyc = cyc })
	eq(p.f, nil); eq(p.n, 1); eq(p.t[1], true); eq(p.cyc.a, 1)
	eq(bridge.plain(userdata()), nil)
end)

test("bridge: host polls through the react timer and join", function()
	local u, ask, data = fakeWindow()
	local react = { timers = {}, joins = 0 }
	function react.onStepTimer(fn, secs) react.timers[#react.timers + 1] = { fn, secs } end
	function react.enqueueJoin(fn, name) react.joins = react.joins + 1; fn() end
	bridge.host(react)
	eq(#react.timers, 1); eq(react.timers[1][2], bridge.POLL)
	data[proto.REQ_KEY] = { { seq = 7, op = "open", wall = 1000 } }
	react.timers[1][1]()
	eq(react.joins, 1); eq(proto.findReport(data[proto.REP_KEY], 7).ok, true)
	bridge.attach(nil)
end)

test("bridge: the view carries the keys drawn and the layer bar from the window's readers", function()
	local u, ask = fakeWindow()
	ask("open")
	local r = ask("view")
	eq(r.result.ui.drawn, nil); eq(r.result.ui.layer, nil)
	u.drawn = function() return { n = 4, keys = { "a", "b" } } end
	u.layer = function() return { towns = false, assist = false, assistKind = "StandaloneTool" } end
	r = ask("view")
	eq(r.result.ui.drawn.n, 4); eq(r.result.ui.drawn.keys[2], "b")
	eq(r.result.ui.layer.towns, false); eq(r.result.ui.layer.assistKind, "StandaloneTool")
	u.drawn = function() error("gone") end
	r = ask("view")
	eq(r.ok, true); eq(r.result.ui.drawn, nil, "a reader that raises leaves the field out")
	bridge.attach(nil)
end)

test("bridge: the clear toggle; the view carries the refusal's text and the waiting count", function()
	local u, ask = fakeWindow()
	ask("open")
	local r = ask("clear", { on = true }); eq(r.result.ui.clear, true)
	r = ask("clear"); eq(r.result.ui.clear, false, "toggles")
	ask("clear", { on = true })
	ask("mode", { mode = "N" })
	r = ask("drag", { from = { 500, 500 }, to = { 700, 600 } })
	eq(r.result.event, E.addDrawn); eq(r.result.param.clear, true)
	eq(ask("clear", { on = "x" }).ok, false)
	-- while R is drawn the press is refused and the toggle kept
	ask("mode", { mode = "R" })
	r = ask("clear", { on = false }); eq(r.ok, false, "R: refused")
	eq(ask("view").result.ui.clear, true, "R: kept")
	ask("mode", { mode = "N" })
	-- the refusal as shown, without and with the window's readers
	ctl.answer(u.ctl, { ok = false, why = "town_has_zone", town = 17 })
	r = ask("view")
	eq(r.result.ui.message, ctl.WHY_TOWN_ANON); eq(r.result.ui.text, nil); eq(r.result.ui.waiting, nil)
	u.nameOf = function() return "Oakham" end
	u.T = function(k) return k == "EZ_WHY_TOWN_HAS_ZONE" and "{town} already has a zone." or k end
	u.waiting = function() return 3 end
	r = ask("view")
	eq(r.result.ui.message, "EZ_WHY_TOWN_HAS_ZONE"); eq(r.result.ui.messageVals.town, "Oakham")
	eq(r.result.ui.text, "Oakham already has a zone."); eq(r.result.ui.waiting, 3)
	-- readers that raise leave the fields out, not the view
	u.T = function() error("no T") end
	u.waiting = function() error("no state") end
	r = ask("view")
	eq(r.ok, true); eq(r.result.ui.text, nil); eq(r.result.ui.waiting, nil)
	bridge.attach(nil)
end)

test("bridge: ui.confirm, ui.close, the answer, ui.open: the refusal's text is in the view again", function()
	local u, ask = fakeWindow()
	-- the layer script's wiring: send awaits the seq, refresh reads
	-- state.last, open and close go through reopen and close
	local seqN, last = 500, nil
	function u.send(ev) seqN = seqN + 1; ctl.wait(u.ctl, seqN); return true end
	function u.refresh() if last then ctl.receive(u.ctl, last) end end
	function u.open() u.opened = true; ctl.reopen(u.ctl); u.refresh() end
	function u.close() u.opened = false; ctl.close(u.ctl) end
	u.nameOf = NAME
	u.T = function(k) return k == "EZ_WHY_TOWN_HAS_ZONE" and "{town} already has a zone." or k end
	ask("open")
	-- closed before the answer
	ask("pick", { p = { 5, 5 } }); ask("size", { p = { 300, 0 } })
	local r = ask("confirm"); eq(r.result.sent, true)
	ask("close")
	last = REFUSED(seqN)
	r = ask("open")
	eq(r.result.ui.message, "EZ_WHY_TOWN_HAS_ZONE"); eq(r.result.ui.text, "Oakham already has a zone.")
	eq(r.result.ui.kept, "town_has_zone")
	-- closed after the answer
	last = nil
	ask("pick", { p = { 5, 5 } }); ask("size", { p = { 300, 0 } })
	ask("confirm")
	last = REFUSED(seqN)
	r = ask("view"); eq(r.result.ui.message, "EZ_WHY_TOWN_HAS_ZONE")
	r = ask("close"); eq(r.result.ui.message, nil, "closed: the text is not shown")
	r = ask("open"); eq(r.result.ui.text, "Oakham already has a zone.")
	-- the next confirm: no old reason, the new answer is a success
	ask("pick", { p = { 5, 5 } }); ask("size", { p = { 300, 0 } })
	ask("confirm")
	r = ask("view"); eq(r.result.ui.message, nil); eq(r.result.ui.kept, nil)
	ask("close")
	last = { ok = true, id = 9, seq = seqN }
	r = ask("open"); eq(r.result.ui.message, nil); eq(r.result.ui.kept, nil)
	bridge.attach(nil)
end)

------------------------------------------------------------------------
-- M: the migration dialog
------------------------------------------------------------------------

local dialog = require("hummer_easy_zoning::/gui/easy_zoning/migrate_dialog.lua")

local function tzState()
	return { version = 2, zones = {
		{ id = 1, code = "R", points = { { 0, 0 }, { 10, 0 }, { 10, 10 } } },
		{ id = 2, code = "N", points = square(500, 500, 40) },
		{ id = 3, code = "C", points = { { 0, 0 } } },
	} }
end
local function szState()
	return { v = 2, zones = {
		{ id = 1, kind = "poly", p = "100,0;110,0;110,10;", code = "I" },
		{ id = 2, kind = "strip", p = "0,0;100,0;", w = 32, code = "R" },
	} }
end
-- the strings.json texts the dialog uses (ja)
local JA = {
	EZ_MIG_LINE = "{mod} の区域が {n} 件あります。",
	EZ_MIG_LOST = "うち {k} 件（帯・歴史保存など）は移せません。",
	EZ_MIG_ASK = "Easy Zoning の区域として追加しますか？",
	EZ_MIG_NOTE = "追加のあとは {mods} を外してください。",
	EZ_MIG_MODS2 = "{a} と {b}",
}
local function readStrings()
	local f = assert(io.open(root .. "/strings.json", "r"))
	local txt = f:read("*a")
	f:close()
	return txt
end

test("offer: both sources, TZ's zones first", function()
	local o = migrate.offer(tzState(), szState())
	eq(#o.sources, 2)
	eq(o.sources[1].mod, "tz"); eq(o.sources[1].name, "Town Zoning")
	eq(o.sources[1].found, 3); eq(o.sources[1].moved, 2); eq(o.sources[1].lost, 1)
	eq(o.sources[1].why.too_few_points, 1)
	eq(o.sources[2].mod, "sz"); eq(o.sources[2].found, 2); eq(o.sources[2].moved, 1)
	eq(o.sources[2].lost, 1); eq(o.sources[2].why.strip, 1)
	eq(#o.zones, 3)
	eq(o.zones[1].src.mod, "tz"); eq(o.zones[1].kind, "auto"); eq(o.zones[1].use, "R")
	eq(#o.zones[1].poly, 3)
	eq(o.zones[2].kind, "N"); eq(o.zones[2].use, nil)
	eq(o.zones[3].src.mod, "sz"); eq(o.zones[3].use, "I")
end)

test("offer: one source, none to move, nothing", function()
	local o = migrate.offer(nil, szState())
	eq(#o.sources, 1); eq(o.sources[1].mod, "sz")
	o = migrate.offer(tzState(), { v = 2, zones = {} })
	eq(#o.sources, 1, "a source with no zone has no row"); eq(o.sources[1].mod, "tz")
	eq(migrate.offer({ version = 2, zones = {} }, { v = 2, zones = {} }), nil)
	eq(migrate.offer(nil, nil), nil)
	-- zones there but none can be moved: nothing to offer
	eq(migrate.offer(nil, { v = 2, zones = { { id = 1, kind = "strip", p = "0,0;1,0;", code = "R" } } }), nil)
end)

test("offer: broken states do not stop it", function()
	eq(migrate.offer({}, {}), nil)
	eq(migrate.offer({ zones = "junk" }, { zones = 7 }), nil)
	eq(migrate.offer(userdata(), userdata()), nil)
	local f = function() end
	local o = migrate.offer({ version = 99, zones = { f, userdata(), tzState().zones[1] } },
		{ v = "x", zones = { { kind = "poly", p = f, code = "R" } } })
	eq(o.sources[1].found, 3); eq(o.sources[1].moved, 1); eq(o.sources[1].why.bad_zone, 2)
	eq(o.sources[2].moved, 0); eq(o.sources[2].lost, 1)
	-- points that hold themselves (a cycle)
	local pts = {}
	pts[1] = pts; pts[2] = pts; pts[3] = pts
	o = migrate.offer({ version = 2, zones = { { id = 1, code = "R", points = pts } } }, nil)
	eq(o, nil)
	local cyc = { version = 2 }
	cyc.zones = { cyc }
	eq(migrate.offer(cyc, nil), nil)
end)

test("text: the goal's sentence, two lines, the lost line, missing keys", function()
	local T = function(k) return JA[k] end
	local one = migrate.offer({ version = 2, zones = { tzState().zones[1] } }, nil)
	local text, lines = migrate.text(one, T)
	eq(text, "Town Zoning の区域が 1 件あります。\nEasy Zoning の区域として追加しますか？\n追加のあとは Town Zoning を外してください。")
	eq(#lines, 1); eq(lines[1].mod, "tz"); eq(lines[1].n, 1); eq(lines[1].k, 0)
	text, lines = migrate.text(migrate.offer(tzState(), szState()), T)
	eq(#lines, 2); eq(lines[2].mod, "sz"); eq(lines[2].k, 1)
	eq(text, "Town Zoning の区域が 3 件あります。\nうち 1 件（帯・歴史保存など）は移せません。\n"
		.. "Smart Zoning の区域が 2 件あります。\nうち 1 件（帯・歴史保存など）は移せません。\n"
		.. "Easy Zoning の区域として追加しますか？\n追加のあとは Town Zoning と Smart Zoning を外してください。")
	-- no translation: the keys show, nothing raises
	text = migrate.text(one, function() return nil end)
	truthy(text:find("EZ_MIG_LINE", 1, true) and text:find("EZ_MIG_NOTE", 1, true), text)
	text = migrate.text(one, function() error("no T") end)
	truthy(text:find("EZ_MIG_ASK", 1, true), text)
	eq(migrate.text(one, nil):find("EZ_MIG_ASK", 1, true) ~= nil, true)
	local t, l = migrate.text(nil, T)
	eq(t, nil); eq(#l, 0)
	-- the ja and en texts are in strings.json
	local s = readStrings()
	for k, v in pairs(JA) do truthy(s:find('"' .. k .. '"%s*:%s*"' .. v:gsub("[%(%)%.%?%-%+%*%[%]%^%$%%]", "%%%0") .. '"'), k) end
	for _, k in ipairs({ "EZ_MIG_TITLE", "EZ_MIG_ADD", "EZ_MIG_SKIP" }) do
		local n = 0
		for _ in s:gmatch('"' .. k .. '"') do n = n + 1 end
		eq(n, LANGUAGES, k .. " in every language")
	end
end)

test("controller.zoneInfo: a moved zone shows its parcels' type like any other", function()
	eq(ctl.zoneInfo({ id = 4, kind = "auto", src = { mod = "tz", id = 9 }, parcels = { { use = "C" } } }), "EZ_USE_C")
	eq(ctl.zoneInfo({ id = 5, kind = "auto", src = { mod = "sz" }, parcels = { { use = "I" } } }), "EZ_USE_I")
	eq(ctl.zoneInfo({ id = 4, kind = "auto", src = { mod = "tz", id = 9 }, parcels = {} }), "EZ_USE_R")
	eq(ctl.zoneInfo({ id = 6, kind = "auto", src = { mod = "zz" } }), "EZ_USE_R")
	eq(ctl.zoneInfo({ id = 7, kind = "auto", src = "tz" }), "EZ_USE_R")
	-- an N zone moved is still an N zone
	eq(ctl.zoneInfo({ id = 8, kind = "N", poly = square(0, 0, 10), src = { mod = "tz" } }), "EZ_USE_N")
end)

local function migrateParam()
	local o = migrate.offer(tzState(), szState())
	return { answer = "add", zones = o.zones, counts = { tz = { found = 3, moved = 2, lost = 1, why = { too_few_points = 1 } } } }
end

test("offer: a zone longer than game.migrate takes is lost, not offered (review)", function()
	eq(migrate.MAX_POINTS, game.MIGRATE_POINTS, "the dialog counts what the game takes")
	local long = {}
	for i = 1, game.MIGRATE_POINTS + 1 do
		local a = 2 * math.pi * i / (game.MIGRATE_POINTS + 1)
		long[i] = { 100 * math.cos(a), 100 * math.sin(a) }
	end
	local o = migrate.offer({ version = 2, zones = {
		{ id = 1, code = "R", points = long },
		{ id = 2, code = "C", points = { { 0, 0 }, { 10, 0 }, { 10, 10 } } },
	} }, nil)
	eq(o.sources[1].found, 2); eq(o.sources[1].moved, 1); eq(o.sources[1].lost, 1)
	eq(o.sources[1].why.too_many_points, 1); eq(#o.zones, 1)
	-- exactly the limit still moves
	long[#long] = nil
	o = migrate.offer({ version = 2, zones = { { id = 1, code = "R", points = long } } }, nil)
	eq(o.sources[1].moved, 1)
end)

test("game.migrate: src.id is kept only as a number or a short string (review)", function()
	local tri = { { 0, 0 }, { 10, 0 }, { 10, 10 } }
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.migrate, { answer = "add", zones = {
		{ kind = "auto", poly = tri, use = "R", src = { mod = "tz", id = { evil = true } } },
		{ kind = "auto", poly = tri, use = "R", src = { mod = "sz", id = "7" } },
		{ kind = "auto", poly = tri, use = "R", src = { mod = "sz", id = "z" .. ("x"):rep(100) } },
	} }, w)
	eq(#s.zones, 3)
	eq(s.zones[1].src.mod, "tz"); eq(s.zones[1].src.id, nil)
	eq(s.zones[2].src.id, 7)
	eq(#s.zones[3].src.id, 40)
end)

test("game.migrate add: zones in order, src, no town, migrated", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.add, { node = 0, radius = 300 }, w)
	local rev, areas = s.revision, #s.areas
	local last = game.handle(s, E.migrate, (function() local p = migrateParam(); p.seq = 5; return p end)(), w)
	eq(last.ok, true); eq(last.op, "migrate"); eq(last.moved, 3); eq(last.refused, 0); eq(last.seq, 5)
	eq(#s.zones, 6, "3 of the add, 3 moved")
	eq(s.zones[4].id, 4); eq(s.zones[5].id, 5); eq(s.zones[6].id, 6)
	eq(s.zones[4].kind, "auto"); eq(s.zones[4].src.mod, "tz"); eq(s.zones[4].src.id, 1)
	eq(s.zones[4].town, nil); eq(s.zones[4].node, nil); eq(#s.zones[4].parcels, 1)
	eq(s.zones[4].parcels[1].use, "R")
	eq(s.zones[5].kind, "N"); eq(s.zones[5].clear, false); eq(#s.areas, areas + 1)
	eq(s.zones[6].src.mod, "sz"); eq(s.zones[6].parcels[1].use, "I")
	eq(s.revision, rev + 1)
	eq(s.migrated.answer, "add"); eq(#s.migrated.ids, 3); eq(s.migrated.ids[1], 4)
	eq(s.migrated.counts.tz.found, 3); eq(s.migrated.counts.tz.why.too_few_points, 1)
	eq(s.migrated.counts.sz, nil)
	-- the points are copies, not the event's tables
	truthy(s.zones[4].parcels[1].poly[1] ~= migrateParam().zones[1].poly[1])
end)

test("game.migrate skip and none: no zone, the mark stays", function()
	for _, a in ipairs({ "skip", "none" }) do
		local s, w = zones.newState(), fakeWorld()
		local last = game.handle(s, E.migrate, { answer = a, zones = migrateParam().zones }, w)
		eq(last.ok, true); eq(#s.zones, 0); eq(s.migrated.answer, a); eq(#s.migrated.ids, 0)
		last = game.handle(s, E.migrate, migrateParam(), w)
		eq(last.ok, false); eq(last.why, "already_answered"); eq(#s.zones, 0)
	end
end)

test("game.migrate: a second answer is refused and changes nothing", function()
	for _, pair in ipairs({ { "add", "add" }, { "add", "skip" }, { "skip", "add" } }) do
		local s, w = zones.newState(), fakeWorld()
		local p = migrateParam(); p.answer = pair[1]
		game.handle(s, E.migrate, p, w)
		local n, m, rev = #s.zones, s.migrated, s.revision
		p = migrateParam(); p.answer = pair[2]
		local last = game.handle(s, E.migrate, p, w)
		eq(last.why, "already_answered"); eq(#s.zones, n); eq(s.migrated, m); eq(s.migrated.answer, pair[1])
		eq(s.revision, rev)
	end
end)

test("game.migrate: bad params refused, bad zones counted", function()
	local s, w = zones.newState(), fakeWorld()
	eq(game.handle(s, E.migrate, nil, w).why, "bad_param")
	eq(game.handle(s, E.migrate, {}, w).why, "bad_param")
	eq(game.handle(s, E.migrate, { answer = "yes" }, w).why, "bad_param")
	eq(game.handle(s, E.migrate, { answer = "add", zones = "junk" }, w).why, "bad_param")
	eq(s.migrated, nil, "a bad param is no answer")
	local tri = { { 0, 0 }, { 10, 0 }, { 10, 10 } }
	local big = {}
	for i = 1, game.MIGRATE_POINTS + 1 do big[i] = { math.cos(i), math.sin(i) } end
	local zs = {
		{ kind = "auto", poly = { { 0, 0 }, { 1, 1 } }, use = "R" },
		{ kind = "auto", poly = { { 0, 0 }, { 0 / 0, 1 }, { 2, 2 } }, use = "R" },
		{ kind = "auto", poly = tri, use = "X" },
		{ kind = "Q", poly = tri },
		{ kind = "N", poly = big },
		"junk",
		{ kind = "auto", poly = tri, use = "C", src = { mod = "zz", id = 1 } },
		{ kind = "N", poly = tri },
	}
	local last = game.handle(s, E.migrate, { answer = "add", zones = zs, counts = "junk" }, w)
	eq(last.ok, true); eq(last.moved, 2); eq(last.refused, 6)
	eq(s.zones[1].src, nil, "an unknown source is not kept")
	eq(s.migrated.refused, 6); eq(next(s.migrated.counts), nil)
	-- past MIGRATE_MAX: the rest counted as refused
	s = zones.newState()
	local many = {}
	for i = 1, game.MIGRATE_MAX + 3 do many[i] = { kind = "auto", poly = tri, use = "R" } end
	last = game.handle(s, E.migrate, { answer = "add", zones = many }, w)
	eq(last.moved, game.MIGRATE_MAX); eq(last.refused, 3)
end)

test("load: an old state has no migrated; a broken one counts as answered", function()
	local s = zones.newState()
	s = zones.load(s)
	eq(s.migrated, nil)
	s.migrated = "junk"
	s = zones.load(s)
	eq(s.migrated, "junk")
	local last = game.handle(s, E.migrate, migrateParam(), fakeWorld())
	eq(last.why, "already_answered"); eq(#s.zones, 0)
	eq(dialog.shouldOffer({ migrated = "junk" }, nil, false, false), "done")
end)

test("townTaken: a moved zone does not take the town", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.migrate, migrateParam(), w)
	eq(zones.townTaken(s, 17), nil)
	eq(game.handle(s, E.add, { node = 0, town = 17 }, w).ok, true)
	eq(game.handle(s, E.add, { node = 0, town = 17 }, w).why, "town_has_zone")
end)

test("a moved auto zone: circle, summary, watch, remove", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.migrate, migrateParam(), w)
	local z = s.zones[1]
	local c = zones.circleOfZone(z, 0)
	truthy(c, "a circle")
	for _, p in ipairs(z.parcels[1].poly) do
		truthy((p[1] - c.x) ^ 2 + (p[2] - c.y) ^ 2 <= c.r * c.r + 1e-6, "the circle covers the points")
	end
	local rows = zones.summary(s)
	eq(#rows, 3); eq(rows[1].src.mod, "tz"); eq(rows[1].node, nil); eq(rows[1].uses[1], "R")
	for _, z2 in ipairs(s.zones) do truthy(zones.circleOfZone(z2, 0), "every moved zone has a circle") end
	eq(zones.remove(s, z.id).ok, true); eq(#s.zones, 2)
	eq(zones.remove(s, s.zones[1].id).ok, true, "a moved N zone too")
end)

test("a moved zone's point edits; an N zone of 6 points", function()
	local s, w = zones.newState(), fakeWorld()
	local hex = {}
	for i = 1, 6 do hex[i] = { 1000 + 50 * math.cos(i * math.pi / 3), 50 * math.sin(i * math.pi / 3) } end
	game.handle(s, E.migrate, { answer = "add", zones = {
		{ kind = "auto", poly = square(0, 0, 100), use = "C", src = { mod = "sz", id = 3 } },
		{ kind = "N", poly = hex, src = { mod = "tz", id = 4 } } } }, w)
	local a, n = s.zones[1], s.zones[2]
	eq(#n.poly, 6)
	eq(zones.edit(s, a.id, "move", { i = 1, p = { -10, -10 } }).ok, true)
	eq(a.parcels[1].poly[1][1], -10)
	eq(zones.edit(s, a.id, "addPoint", { i = 1, p = { 50, -5 } }).ok, true)
	eq(#a.parcels[1].poly, 5)
	eq(zones.edit(s, a.id, "delPoint", { i = 2 }).ok, true)
	eq(#a.parcels[1].poly, 4)
	eq(zones.edit(s, n.id, "move", { i = 1, p = { 1060, 0 } }).ok, true)
	eq(zones.edit(s, n.id, "addPoint", { i = 1, p = { 1050, 30 } }).ok, true)
	eq(#n.poly, 7)
	eq(zones.edit(s, n.id, "delPoint", { i = 3 }).ok, true)
	eq(#n.poly, 6)
	truthy(zones.nArea(n.poly), "an area")
	eq(n.src.id, 4, "the source stays")
end)

test("judge.locate: a later auto zone over a moved one is the one named; N first", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.migrate, { answer = "add", zones = {
		{ kind = "auto", poly = square(50, 50, 100), use = "I" },
		{ kind = "N", poly = square(-150, -150, 100) } } }, w)
	local at = judge.locate(s.zones, 100, 100)
	eq(at.zoneId, 1); eq(at.use, "I")
	game.handle(s, E.add, { node = 0, radius = 300 }, w)
	at = judge.locate(s.zones, 100, 100)
	eq(at.zoneId, 3)
	at = judge.locate(s.zones, -100, -100)
	eq(at.inN, true); eq(at.nId, 2)
end)

test("shouldOffer and readSources", function()
	local offer = migrate.offer(tzState(), nil)
	eq(dialog.shouldOffer(nil, offer, false, false), "wait")
	eq(dialog.shouldOffer({ migrated = { answer = "add" } }, offer, false, false), "done")
	eq(dialog.shouldOffer({ migrated = true }, offer, false, false), "done")
	eq(dialog.shouldOffer({ migrated = 0 }, nil, false, false), "done")
	eq(dialog.shouldOffer({}, nil, false, false), "none")
	eq(dialog.shouldOffer({}, offer, false, false), "show")
	eq(dialog.shouldOffer({}, offer, true, false), "done", "offered: nothing more")
	eq(dialog.shouldOffer(nil, offer, true, false), "done")
	-- a source mod there whose state cannot be read yet: wait
	eq(dialog.shouldOffer({}, nil, false, true), "wait")
	eq(dialog.shouldOffer({}, offer, false, true), "wait")
	-- readSources
	local o, pending, why = dialog.readSources(function(mod)
		if mod == "tz" then return true, tzState() end
		return false, nil, "no_mod"
	end)
	eq(pending, false); eq(#o.sources, 1); eq(why.sz, "no_mod")
	o, pending, why = dialog.readSources(function(mod)
		if mod == "tz" then return true, nil, "no_state" end
		return true, szState()
	end)
	eq(pending, true, "TZ there, its state nil"); eq(why.tz, "no_state"); eq(o.sources[1].mod, "sz")
	o, pending, why = dialog.readSources(function(mod)
		if mod == "sz" then error("boom") end
		return false
	end)
	eq(pending, true); eq(why.sz, "read_error"); eq(why.tz, "no_mod"); eq(o, nil)
	o, pending = dialog.readSources(function() return false end)
	eq(o, nil); eq(pending, false)
	-- plain: a cycle ends
	local t = { a = 1 }
	t.self = t
	local p = dialog.plain(t)
	eq(p.a, 1); eq(p.self, nil)
end)

test("e2e_proto.check migrate", function()
	local a = proto.check("migrate", { answer = "add" })
	eq(a.answer, "add")
	eq(proto.check("migrate", { answer = "skip" }).answer, "skip")
	local r, why = proto.check("migrate", { answer = "none" })
	eq(r, nil); truthy(why:find("add or skip"))
	r = proto.check("migrate", {})
	eq(r, nil)
	r = proto.check("migrate", nil)
	eq(r, nil)
end)

-- the dialog with stand-in game functions: what it opens, sends, closes
local function fakeDialog(opt)
	opt = opt or {}
	local f = { sent = {}, added = {}, removed = 0, logs = {}, seq = 0 }
	f.api = {
		addWindow = function(r, key, params)
			if opt.addRaises then error("no window") end
			f.added[#f.added + 1] = { r = r, key = key, params = params }
		end,
		removeWindow = function(r, key) f.removed = f.removed + 1 end,
	}
	f.own = opt.own == nil and {} or opt.own
	dialog._reset()
	-- kept so a test can attach the same wiring again (another game loaded)
	f.env = {
		send = function(ev) f.seq = f.seq + 1; f.sent[#f.sent + 1] = ev; return true, f.seq end,
		T = function(k) return JA[k] end,
		windowApi = opt.windowApi or function() return f.api end,
		readOwn = function() return f.own end,
		readSource = opt.readSource or function(mod)
			if mod == "tz" then return true, tzState() end
			return false, nil, "no_mod"
		end,
		recipe = function() return "DialogWindow" end,
		log = function(m) f.logs[#f.logs + 1] = m end,
	}
	dialog.attach(f.env)
	-- the open removes once before it adds (a dialog left from before)
	f.params = function() return f.added[#f.added] and f.added[#f.added].params end
	return f
end

test("dialog: params, Esc, a button, a double press", function()
	local f = fakeDialog()
	eq(dialog.step(), "show")
	eq(#f.added, 1); eq(f.added[1].key, dialog.KEY); eq(f.added[1].r, "DialogWindow")
	local pr = f.params()
	eq(pr.onBackChoiceIndex, nil); eq(pr.closeOnPressOutside, false)
	eq(#pr.choices, 2); eq(pr.choices[2].isSecondary, true)
	truthy(pr.displayText:find("Town Zoning の区域が 3 件", 1, true), pr.displayText)
	eq(dialog.view().open, true); eq(dialog.view().lines[1].mod, "tz")
	local before = f.removed
	-- Esc: onClose alone, twice; one removeWindow, nothing sent
	pr.onClose(); pr.onClose()
	eq(f.removed, before + 1); eq(#f.sent, 0)
	eq(dialog.view().closedBy, "esc"); eq(dialog.view().open, false)
	eq(dialog.step(), "show", "one dialog per session")
	eq(#f.added, 1)
	-- a button: onClose, then onClick; a second press sends nothing
	f = fakeDialog()
	dialog.step()
	pr = f.params()
	before = f.removed
	pr.onClose(); pr.choices[1].onClick()
	pr.onClose(); pr.choices[1].onClick(); pr.choices[2].onClick()
	eq(#f.sent, 1); eq(f.removed, before + 1)
	eq(f.sent[1].name, E.migrate); eq(f.sent[1].param.answer, "add"); eq(#f.sent[1].param.zones, 2)
	eq(f.sent[1].param.counts.tz.found, 3)
	eq(dialog.view().closedBy, "button"); eq(dialog.view().sent.ok, true); eq(dialog.view().sent.seq, 1)
	-- the probe's ui.migrate: answers and closes as base does
	f = fakeDialog()
	dialog.step()
	eq(dialog.answer("maybe"), nil)
	local r = dialog.answer("skip")
	eq(r.answer, "skip"); eq(r.sent, true); eq(f.sent[1].param.zones, nil); eq(f.removed, 2)
	local again, why = dialog.answer("add")
	eq(again, nil); truthy(why:find("no migrate dialog"))
	eq(#f.sent, 1)
end)

test("dialog: a mount again before the mark is in the state does not ask again", function()
	local f = fakeDialog()
	eq(dialog.step(), "show")
	f.params().onClose(); f.params().choices[1].onClick()
	eq(#f.sent, 1)
	-- the button recipe mounts again in the same game; the mark is not read yet
	dialog._reset()
	eq(dialog.step(), "wait"); eq(#f.added, 1); eq(#f.sent, 1)
	-- the mark arrives: done, and it stays done after another mount
	f.own = { migrated = { answer = "add" } }
	eq(dialog.step(), "done")
	dialog._reset()
	eq(dialog.step(), "done"); eq(#f.added, 1)
	-- the mark never comes (another game loaded): asked again after ANSWER_LOOKS looks
	f = fakeDialog()
	dialog.step(); f.params().onClose(); f.params().choices[2].onClick()
	dialog._reset()
	for _ = 1, dialog.ANSWER_LOOKS - 1 do eq(dialog.step(), "wait") end
	eq(dialog.step(), "show"); eq(#f.added, 2)
	-- Esc only (no answer): a mount again asks again at once, as before
	f = fakeDialog()
	dialog.step(); f.params().onClose()
	dialog._reset()
	eq(dialog.step(), "show"); eq(#f.added, 2); eq(#f.sent, 0)
end)

test("dialog: another game loaded after an answer asks again at once", function()
	local f = fakeDialog()
	eq(dialog.step(), "show")
	f.params().onClose(); f.params().choices[1].onClick()
	eq(#f.sent, 1)
	-- the layer script loads again (attach), then the recipe mounts (_reset):
	-- the answer was for the other game, so no ANSWER_LOOKS wait
	dialog.attach(f.env)
	dialog._reset()
	eq(dialog.step(), "show"); eq(#f.added, 2); eq(#f.sent, 1)
end)

test("offer: zones over game.migrate's bound are lost, not offered", function()
	eq(migrate.MAX_ZONES, game.MIGRATE_MAX, "one value")
	local zs = {}
	for i = 1, migrate.MAX_ZONES + 1 do
		zs[i] = { id = i, code = "R", points = { { i, 0 }, { i + 1, 0 }, { i + 1, 1 } } }
	end
	local o = migrate.offer({ version = 2, zones = zs }, nil)
	eq(#o.zones, migrate.MAX_ZONES); eq(o.sources[1].moved, migrate.MAX_ZONES); eq(o.sources[1].lost, 1)
	eq(o.sources[1].why.too_many_zones, 1)
	-- across both sources: TZ fills the bound, SZ's zone is lost
	zs[#zs] = nil
	o = migrate.offer({ version = 2, zones = zs }, szState())
	eq(#o.zones, migrate.MAX_ZONES); eq(o.sources[2].moved, 0); eq(o.sources[2].lost, 2)
	eq(o.sources[2].why.too_many_zones, 1); eq(o.sources[2].why.strip, 1)
end)

test("readPoints stops at the first point over the bound", function()
	-- a bad 66th point: read to the end it would say bad_points; the bound comes first
	local pts = {}
	for i = 1, migrate.MAX_POINTS + 1 do pts[i] = { i, i * i } end
	pts[#pts + 1] = "not a point"
	local o = migrate.offer({ version = 2, zones = { { id = 1, code = "R", points = pts } } }, nil)
	eq(o, nil, "nothing to move")
	local r = migrate.fromTZ({ version = 2, zones = { { id = 1, code = "R", points = pts } } })
	eq(r.skipped[1].why, "too_many_points")
end)

test("dialog: wait, none, done and a window that cannot be had", function()
	-- own state not readable yet: wait, nothing sent
	local f = fakeDialog({ own = false })
	f.own = nil
	eq(dialog.step(), "wait"); eq(#f.sent, 0); eq(#f.added, 0)
	-- already answered
	f = fakeDialog({ own = { migrated = { answer = "skip" } } })
	eq(dialog.step(), "done"); eq(#f.sent, 0)
	-- nothing to offer: the mark only, once
	f = fakeDialog({ readSource = function() return false end })
	eq(dialog.step(), "none"); eq(#f.sent, 1); eq(f.sent[1].param.answer, "none")
	eq(f.sent[1].param.zones, nil); eq(f.sent[1].param.counts, nil)
	dialog.step(); eq(#f.sent, 1)
	-- a source there but no state: wait
	f = fakeDialog({ readSource = function(mod) if mod == "sz" then return true, nil end return false end })
	eq(dialog.step(), "wait"); eq(#f.sent, 0)
	-- no window api: nil, raising, an addWindow that raises; nothing crashes
	for _, o in ipairs({ { windowApi = function() return nil end }, { windowApi = function() error("no container") end },
		{ addRaises = true } }) do
		f = fakeDialog(o)
		eq(dialog.step(), "show"); eq(dialog.view().open, false); truthy(#f.logs >= 0)
		eq(dialog.answer("add"), nil)
	end
	-- not attached
	dialog.attach(nil); dialog._reset()
	eq(dialog.step(), nil)
end)

test("bridge: ui.migrate with no dialog up is refused", function()
	dialog.attach(nil); dialog._reset()
	local u, ask = fakeWindow()
	local r = ask("migrate", { answer = "add" })
	eq(r.ok, false); truthy(r.error:find("no migrate dialog"), r.error)
	r = ask("view")
	eq(r.result.ui.dialog.offered, false)
	bridge.attach(nil)
end)

-- summary wording (2026-12-20)
test("summary: says the player clicks, not that it zones by itself", function()
	-- the same reason as the rename: "automatic" reads as zoning with no player action
	local h = assert(io.open(root .. "/_metadata/modinfo.json", "rb"))
	local s = h:read("*a")
	h:close()
	local summary = s:match('"summary"%s*:%s*"(.-)",?\n')
	truthy(summary, "modinfo.json has a summary")
	truthy(not summary:lower():find("automatic", 1, true), "summary has no 'automatic'")
	truthy(not summary:find("自動", 1, true), "summary has no 自動")
	truthy(summary:find("Click a place", 1, true), "summary says to click a place")
	truthy(summary:find("町の中をクリック", 1, true), "summary says 町の中をクリック")
	-- counted in bytes: stricter than mod.io's 250 characters
	truthy(#summary <= 250, "summary fits in 250 bytes (mod.io allows 250 characters)")
end)

------------------------------------------------------------------------
-- rename (2026-12-20): the old MOD (its old name) stays in local/mods for
-- the saves that have it, so both can be on in one game. No path, event,
-- script, GUI id or string key may keep the old name, or the two would
-- take each other's. The names are built from pieces so that this file
-- does not match itself.
------------------------------------------------------------------------

test("rename: no file keeps the old MOD's names", function()
	-- looked for in the lower-cased line, so other spellings are caught too
	local old = { "auto" .. "_zoning", "auto" .. " zoning", "auto" .. "zoning", "auto" .. "-zoning" }
	-- the old string keys, case kept (a lower-case az_ is not a key)
	local oldKey = "%f[%w_]A" .. "Z_"
	-- lines that may keep them, and why
	-- the design notes (not in the public files), named in pieces
	local PLAN = "docs/pla" .. "n.md"
	-- the change notes that were the README until 0.1.0 (not public either)
	local HISTORY = "docs/history.md"
	local allowed = {
		-- the user's own words, quoted as they were said
		{ file = HISTORY, text = "Auto" .. " Zoningが初回起動" },
		-- a dated fact about a test save made with the old MOD in it
		{ file = PLAN, text = "probe-scene-a09-smartzone-1（SZ の区域 5 件。Auto" .. " Zoning は台帳どおり" },
		-- how to load those saves after the rename: it has to name the old modId
		{ file = PLAN, text = "改名（2026-12-20、README の変更の記録）のあと: このセーブ" },
	}
	local p = assert(io.popen("cd '" .. root .. "' && git ls-files"))
	local files = {}
	for f in p:lines() do files[#files + 1] = f end
	p:close()
	truthy(#files > 10, "git ls-files lists the files")
	local bad = {}
	for _, f in ipairs(files) do
		local h = io.open(root .. "/" .. f, "rb")
		if h then
			local n, inRename = 0, false
			for line in h:lines() do
				n = n + 1
				-- the change notes' record of the rename names the old MOD on purpose
				if f == HISTORY and line:match("^#+ ") then
					inRename = line:find("2026%-12%-20 改名", 1) ~= nil
				end
				local ok = inRename
				for _, a in ipairs(allowed) do
					if f == a.file and line:find(a.text, 1, true) then ok = true end
				end
				if not ok then
					local low = line:lower()
					for _, pat in ipairs(old) do
						if low:find(pat, 1, true) then bad[#bad + 1] = f .. ":" .. n .. ": " .. pat; break end
					end
					if line:find(oldKey) then bad[#bad + 1] = f .. ":" .. n .. ": " .. oldKey end
				end
			end
			h:close()
		end
	end
	eq(#bad, 0, table.concat(bad, "\n"))
end)

------------------------------------------------------------------------
-- 12: zones drawn by hand
------------------------------------------------------------------------

local function square(x, y, a)
	return { { x, y }, { x + a, y }, { x + a, y + a }, { x, y + a } }
end

test("input.drawnPoly and game.addDrawn: every refusal, nothing made, no error", function()
	local ok3 = square(0, 0, 50)
	local bow = { { 0, 0 }, { 50, 50 }, { 50, 0 }, { 0, 50 } }
	local many = {}
	for i = 1, migrate.MAX_POINTS + 1 do
		local a = 2 * math.pi * i / (migrate.MAX_POINTS + 1)
		many[i] = { 500 * math.cos(a), 500 * math.sin(a) }
	end
	eq(input.DRAWN_MAX, migrate.MAX_POINTS, "the moved zones' bound")
	local cases = {
		{ { use = nil, poly = ok3 }, "bad_use" },
		{ { use = "X", poly = ok3 }, "bad_use" },
		{ { use = 3, poly = ok3 }, "bad_use" },
		{ { use = "X", poly = nil }, "bad_use", "the use is looked at first" },
		{ { use = "R", poly = nil }, "too_few" },
		{ { use = "R", poly = {} }, "too_few" },
		{ { use = "R", poly = "abc" }, "too_few" },
		{ { use = "R", poly = { { 0, 0 }, { 50, 0 } } }, "too_few" },
		{ { use = "C", poly = many }, "too_many" },
		{ { use = "R", poly = { { 0, 0 }, { 50, 0 }, { 0 / 0, 50 } } }, "bad_point" },
		{ { use = "R", poly = { { 0, 0 }, { 50, 0 }, { math.huge, 50 } } }, "bad_point" },
		{ { use = "R", poly = { { 0, 0 }, { 50, 0 }, userdata() } }, "bad_point" },
		{ { use = "R", poly = { { 0, 0 }, { 50, 0 }, "p" } }, "bad_point" },
		{ { use = "R", poly = { { 0, 0 }, { 50, 0 }, { "a", 50 } } }, "bad_point" },
		{ { use = "I", poly = bow }, "self_intersect" },
		{ { use = "N", poly = bow }, "self_intersect" },
		{ { use = "R", poly = square(0, 0, 5) }, "too_small" },
		{ { use = "N", poly = square(0, 0, 5), clear = true }, "too_small" },
	}
	for i, c in ipairs(cases) do
		local s, w = zones.newState(), fakeWorld()
		local param = c[1]
		param.seq = i
		local last = game.handle(s, E.addDrawn, param, w)
		eq(last.ok, false, c[2] .. " " .. i); eq(last.why, c[2], (c[3] or "") .. " " .. i)
		eq(last.seq, i); eq(s.last.ok, false)
		eq(#s.zones, 0, "no zone " .. i); eq(#s.areas, 0, "no area " .. i)
		eq(s.stats.refused[c[2]], 1)
	end
	-- a nil or a userdata param: refused, not an error
	local s, w = zones.newState(), fakeWorld()
	eq(game.handle(s, E.addDrawn, nil, w).why, "bad_use")
	eq(game.handle(s, E.addDrawn, userdata(), w).why, "bad_use")
	-- input.drawnPoly alone: a copy of the points as {x, y}
	local poly = input.drawnPoly({ { x = 0, y = 0 }, { 50, 0 }, { 50, 50 } })
	eq(#poly, 3); eq(poly[1][1], 0); eq(poly[1][2], 0)
	eq(select(2, input.drawnPoly(many)), "too_many")
	local first = {}
	for i = 1, input.DRAWN_MAX do first[i] = many[i] end
	eq(#input.drawnPoly(first), input.DRAWN_MAX, "64 points pass")
	-- two points the same: crosses refuses it (a double click left one)
	eq(select(2, input.drawnPoly({ { 0, 0 }, { 50, 0 }, { 50, 50 }, { 50, 50 } })), "self_intersect")
end)

test("input.closeDraft: a double click's second point is dropped, other points stay", function()
	-- the second click of a double click lands within reach of the first
	local pts = input.closeDraft({ { 0, 0 }, { 50, 0 }, { 50, 50 }, { 50.5, 50.2 } }, 3)
	eq(#pts, 3); eq(pts[3][1], 50)
	-- far enough: kept
	eq(#input.closeDraft({ { 0, 0 }, { 50, 0 }, { 50, 50 }, { 40, 50 } }, 3), 4)
	-- a copy, not the list itself
	local src = { { 0, 0 }, { 50, 0 }, { 50, 50 } }
	truthy(input.closeDraft(src, 3) ~= src)
	-- nil, empty, one point, unreadable points and reach: no error
	eq(#input.closeDraft(nil, 3), 0); eq(#input.closeDraft({}, 3), 0)
	eq(#input.closeDraft({ { 1, 1 } }, 3), 1)
	eq(#input.closeDraft({ { 0, 0 }, userdata() }, 3), 2, "unreadable last point left for drawnPoly to refuse")
	eq(#input.closeDraft({ { 0, 0 }, { 1, 0 } }, nil), 2, "no reach: nothing dropped")
end)

test("game.addDrawn: R rect and C polygon are auto zones of one parcel, no town, no area", function()
	local s, w = zones.newState(), fakeWorld()
	local rect = input.rect({ 0, 0 }, { 40, 30 }).poly
	local last = game.handle(s, E.addDrawn, { use = "R", poly = rect, shape = "rect", seq = 7 }, w)
	eq(last.ok, true); eq(last.n, 4); eq(last.seq, 7); eq(last.kind, "auto"); eq(last.hand, "rect")
	local z = zones.find(s, last.id)
	eq(z.kind, "auto"); eq(#z.parcels, 1); eq(z.parcels[1].use, "R"); eq(#z.parcels[1].poly, 4)
	eq(z.town, nil); eq(z.node, nil); eq(z.radius, nil); eq(z.hand, "rect")
	truthy(z.parcels[1].poly ~= rect, "copied")
	local penta = { { 0, 100 }, { 60, 100 }, { 80, 150 }, { 30, 190 }, { -20, 150 } }
	last = game.handle(s, E.addDrawn, { use = "C", poly = penta, shape = "poly" }, w)
	eq(last.ok, true); eq(last.n, 5)
	z = zones.find(s, last.id)
	eq(z.parcels[1].use, "C"); eq(z.hand, "poly"); eq(#z.parcels[1].poly, 5)
	eq(#s.areas, 0, "R/C/I leave no area")
	eq(s.stats.townless, 0, "a hand zone is not a townless auto zone")
	-- shape anything else: kept out of the zone (the GUI sends rect or poly)
	last = game.handle(s, E.addDrawn, { use = "I", poly = square(300, 300, 40), shape = { 1 } }, w)
	eq(last.ok, true); eq(zones.find(s, last.id).hand, nil)
	local sum = zones.summary(s)
	eq(sum[1].hand, "rect"); eq(sum[2].hand, "poly"); eq(sum[3].hand, nil)
	eq(sum[1].uses[1], "R"); eq(sum[1].town, nil)
	-- the revision moves, so the window draws it
	truthy(s.revision >= 3)
	-- an auto zone from a junction has no hand
	game.handle(s, E.add, { node = 0, town = 17 }, w)
	eq(zones.summary(s)[4].hand, nil)
end)

test("game.addDrawn N: kind N, poly as drawn, clear as given, an area either way; clear only rebuilds", function()
	for _, clear in ipairs({ false, true }) do
		local s, w = zones.newState(), fakeWorld()
		local poly = { { 0, 10 }, { 100, 10 }, { 100, 60 }, { 50, 80 }, { 0, 60 } }
		local last = game.handle(s, E.addDrawn, { use = "N", poly = poly, clear = clear, shape = "poly" }, w)
		eq(last.ok, true, tostring(clear)); eq(last.kind, "N"); eq(last.n, 5); eq(last.clear, clear)
		local z = zones.find(s, last.id)
		eq(z.kind, "N"); eq(#z.poly, 5); eq(z.poly[4][1], 50); eq(z.poly[4][2], 80)
		eq(z.clear, clear); eq(z.hand, "poly")
		eq(#s.areas, 1, "the watch's circle, clear or not")
		eq(s.nextSweep, 0)
		-- a street beside it: rebuilt only with clear on
		w.streets[5] = { e = 5, n0 = 1, n1 = 2, a = { 0, 0 }, b = { 100, 0 }, street = true }
		w.edgesInCircle = { 5 }
		game.update(s, 1, w); game.update(s, 1, w)
		eq(#w.rebuilt, clear and 1 or 0, "rebuilt with clear " .. tostring(clear))
		local sum = zones.summary(s)
		eq(sum[1].hand, "poly"); eq(sum[1].clear, clear)
	end
	-- clear anything but true is off
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addDrawn, { use = "N", poly = square(0, 0, 50), clear = "yes" }, w)
	eq(s.zones[1].clear, false)
end)

test("one auto zone per town: hand zones do not take the town, nor are they refused by it", function()
	local s, w = zones.newState(), fakeWorld()
	eq(game.handle(s, E.add, { node = 0, town = 17 }, w).ok, true)
	-- a hand R inside town 17 (the param's town is not read)
	local last = game.handle(s, E.addDrawn, { use = "R", poly = square(20, 20, 50), town = 17 }, w)
	eq(last.ok, true); eq(zones.find(s, last.id).town, nil)
	eq(game.handle(s, E.add, { node = 0, town = 17 }, w).why, "town_has_zone")
	-- only hand zones in the town: the auto zone is made
	s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addDrawn, { use = "C", poly = square(20, 20, 50) }, w)
	game.handle(s, E.addDrawn, { use = "N", poly = square(-100, -100, 50) }, w)
	eq(zones.townTaken(s, 17), nil)
	eq(game.handle(s, E.add, { node = 0, town = 17 }, w).ok, true)
end)

test("the watch on hand zones: a house being built in a hand C is removed, a built one stays; N too", function()
	local s, w = zones.newState(), fakeWorld()
	game.handle(s, E.addDrawn, { use = "C", poly = square(1000, 0, 200), shape = "rect" }, w)
	game.handle(s, E.addDrawn, { use = "N", poly = { { 3000, 0 }, { 3200, 0 }, { 3100, 200 } }, shape = "poly" }, w)
	w.buildings = {
		{ entity = 501, x = 1050, y = 50, use = "R", site = true },
		{ entity = 502, x = 1150, y = 150, use = "R", site = false },
		{ entity = 503, x = 1100, y = 100, use = "C", site = true },
		{ entity = 504, x = 3100, y = 50, use = "C", site = true },
	}
	for _ = 1, game.WATCH_CYCLE do game.watch(s, w, 0) end
	table.sort(w.removed)
	eq(#w.removed, 2); eq(w.removed[1], 501); eq(w.removed[2], 504)
	eq(s.stats.removedByWhy.wrong_use, 1); eq(s.stats.removedByWhy.N, 1)
end)

test("hand zones are edited as auto zones: move, addPoint, delPoint (recounted), too_few at 3", function()
	local s, w = zones.newState(), fakeWorld()
	local id = game.handle(s, E.addDrawn, { use = "R", poly = square(100, 100, 100), shape = "poly" }, w).id
	local reads = w.reads
	eq(game.handle(s, E.move, { id = id, i = 1, p = { 90, 90 } }, w).ok, true)
	eq(w.reads, reads + 1, "recounted")
	local z = zones.find(s, id)
	eq(z.parcels[1].poly[1][1], 90); eq(z.hand, "poly")
	truthy(z.parcels[1].count, "counted")
	eq(game.handle(s, E.addPoint, { id = id, i = 1, j = 2, p = { 150, 95 } }, w).ok, true)
	eq(#zones.find(s, id).parcels[1].poly, 5)
	eq(game.handle(s, E.delPoint, { id = id, i = 1 }, w).ok, true)
	eq(game.handle(s, E.delPoint, { id = id, i = 1 }, w).ok, true)
	eq(#zones.find(s, id).parcels[1].poly, 3)
	eq(game.handle(s, E.delPoint, { id = id, i = 1 }, w).why, "too_few")
	-- a hand N too
	local nid = game.handle(s, E.addDrawn, { use = "N", poly = square(500, 500, 100) }, w).id
	eq(game.handle(s, E.move, { id = nid, i = 1, p = { 490, 490 } }, w).ok, true)
	eq(zones.find(s, nid).poly[1][1], 490)
end)

test("an old save (zones without hand) loads as it was; VERSION stays 1", function()
	eq(zones.VERSION, 1)
	local old = { version = 1, zones = {
		{ id = 1, kind = "auto", parcels = { { poly = square(0, 0, 50), use = "R" } }, town = 3, node = 0, radius = 300 },
		{ id = 2, kind = "N", poly = square(100, 0, 50), clear = true } }, stats = {} }
	local s = zones.load(old)
	eq(#s.zones, 2); eq(s.zones[1].hand, nil); eq(s.zones[2].clear, true)
	local sum = zones.summary(s)
	eq(sum[1].hand, nil); eq(sum[2].hand, nil); eq(sum[1].town, 3)
	-- saved and loaded again with a hand zone: kept
	local w = fakeWorld()
	game.handle(s, E.addDrawn, { use = "I", poly = square(300, 0, 50), shape = "rect" }, w)
	s = zones.load(s)
	eq(s.zones[3].hand, "rect"); eq(s.version, 1)
end)

-- the picking hints broke inside a word (「くださ／い。」). Every
-- ja hint breaks where "\n" stands, between words; each line within 17
-- characters, what the hint's 332 px holds at the large font (19
-- px), so the engine's own wrap never cuts one. All the hints, so
-- one e2e sees them all. en wraps at the blanks
test("strings: every ja hint breaks at given places, each line within 17 characters", function()
	local fh = assert(io.open(root .. "/strings.json"))
	local text = fh:read("*a"); fh:close()
	local want = {
		EZ_HINT_PICK = "クリックして、\\n中心を決めてください。\\n交差点の近くでは、\\n交差点が中心になります。",
		EZ_HINT_SIZE = "カーソルで大きさを決め、\\nクリックで追加、右クリックで取消。\\n{rotate}で 90 度回転、\\n{swap}で商業と工業を入れ替え。",
		EZ_HINT_IDLE = "自動配置か区域の種類を選ぶか、\\n区域をクリックして\\n編集してください。",
		EZ_HINT_RECT = "地図の上でドラッグして\\n四角形を描いてください。",
		EZ_HINT_POLY = "角を順にクリックし、\\n最初の角をもう一度クリックするか\\nダブルクリックで閉じてください。\\n右クリックで 1 つ戻ります。",
		EZ_HINT_EDIT = "点をドラッグして移動。\\n辺をダブルクリックで点を追加、\\n点を右クリックで削除。\\nほかの所を右クリックで完了。",
	}
	for k, v in pairs(want) do
		truthy(text:find('"' .. k .. '": "' .. v .. '"', 1, true), k)
	end
	-- every EZ_HINT_* of the ja block, not only the ones listed: a new hint
	-- must come with its breaks
	local ja = jaBlock(text)
	local seen = 0
	for k, v in ja:gmatch('"(EZ_HINT_[%u_]+)": "(.-)"') do
		seen = seen + 1
		-- the size hint's keys, as they are named at first
		v = v:gsub("{rotate}", "Ctrl"):gsub("{swap}", "Shift")
		local n = 0
		for line in (v .. "\\n"):gmatch("(.-)\\n") do
			n = n + 1
			local chars = select(2, line:gsub("[^\128-\191]", ""))
			truthy(chars > 0 and chars <= 17, k .. " line " .. n .. ": " .. chars)
		end
		truthy(n >= 2, k .. " has a break")
	end
	eq(seen, 6, "the six hints")
	-- en wraps at the blanks, not inside a word
	truthy(text:find('"EZ_HINT_PICK": "Click to set the center.\\nNear a junction, it snaps to the junction."', 1, true))
	truthy(text:find('"EZ_HINT_SIZE": "Move the cursor to set the size, then click to add the zones. {rotate}: rotate 90°. {swap}: swap commercial and industrial. Right-click to cancel."', 1, true))
end)

-- the ja TextView wraps by character, so the town_has_zone reason
-- broke inside its 2nd sentence and the next line began with 「は、」.
-- The break stands at the sentence end and the 2nd line stays short, so
-- the engine's own wrap never cuts it, also at the large font. The
-- {town} line is left free: a town name has no length we can bound. en
-- wraps at the blanks, so it keeps the one sentence pair
test("strings: the ja town_has_zone reason breaks once at the sentence end, 2nd line within 20 characters", function()
	local fh = assert(io.open(root .. "/strings.json"))
	local text = fh:read("*a"); fh:close()
	local ja = jaBlock(text)
	local want = {
		EZ_WHY_TOWN_HAS_ZONE = "この町（{town}）にはもう区域があります。\\n作り直すには、先に削除してください。",
		EZ_WHY_TOWN_HAS_ZONE_ANON = "この町にはもう区域があります。\\n作り直すには、先に削除してください。",
	}
	local function chars(s) return select(2, s:gsub("[^\128-\191]", "")) end
	for k, v in pairs(want) do
		truthy(ja:find('"' .. k .. '": "' .. v .. '"', 1, true), k)
		local got = ja:match('"' .. k .. '": "(.-)"')
		local lines = {}
		for line in (got .. "\\n"):gmatch("(.-)\\n") do lines[#lines + 1] = line end
		eq(#lines, 2, k .. " has one break")
		truthy(chars(lines[2]) > 0 and chars(lines[2]) <= 20, k .. " line 2: " .. chars(lines[2]))
		if not got:find("{town}", 1, true) then
			truthy(chars(lines[1]) > 0 and chars(lines[1]) <= 20, k .. " line 1: " .. chars(lines[1]))
		end
	end
	truthy(text:find('"EZ_WHY_TOWN_HAS_ZONE": "{town} already has a zone. Delete it first to make a new one."', 1, true))
	truthy(text:find('"EZ_WHY_TOWN_HAS_ZONE_ANON": "This town already has a zone. Delete it first to make a new one."', 1, true))
end)

test("strings (part): the draw mode's keys in en and ja, Auto zone, no 置く/足す (above)", function()
	local fh = assert(io.open(root .. "/strings.json"))
	local text = fh:read("*a"); fh:close()
	local want = {
		EZ_ADD_AUTO = { "Auto zone", "自動配置" },
		EZ_AUTO_CANCEL = { "Cancel", "取り消し" },
		EZ_SHAPE_RECT = { "Drag", "ドラッグで指定" },
		EZ_SHAPE_POLY = { "Click points", "ポイントで指定" },
		EZ_HINT_RECT = { "Drag on the map to draw a rectangle.", "地図の上でドラッグして\\n四角形を描いてください。" },
		EZ_HINT_POLY = { "Click the corners in order. Click the first corner again or double-click to close. Right-click undoes the last corner.",
			"角を順にクリックし、\\n最初の角をもう一度クリックするか\\nダブルクリックで閉じてください。\\n右クリックで 1 つ戻ります。" },
		EZ_WHY_TOO_MANY = { "A zone can have up to 64 points.", "区域の点は 64 個までです。" },
		EZ_WHY_BAD_USE = { "Unknown zone type.", "区域の種類が分かりません。" },
		EZ_HINT_IDLE = { "Choose Auto zone or a zone type, or click a zone to edit it.",
			"自動配置か区域の種類を選ぶか、\\n区域をクリックして\\n編集してください。" },
	}
	for k, v in pairs(want) do
		for _, s in ipairs(v) do
			truthy(text:find('"' .. k .. '": "' .. s .. '"', 1, true), k .. " = " .. s)
		end
	end
	-- gone with the N tool (12.3.6): EZ_USE_N says the same as EZ_ADD_N did
	for _, k in ipairs({ "EZ_ADD_N", "EZ_HINT_N1", "EZ_HINT_N2" }) do
		eq(text:find('"' .. k .. '"', 1, true), nil, k .. " removed")
	end
	-- the number in EZ_WHY_TOO_MANY is the bound game.addDrawn uses
	eq(input.DRAWN_MAX, 64)
end)

------------------------------------------------------------------------
-- 18: a centre that is not a junction: the cross, its angle, the add
------------------------------------------------------------------------
do
	local make = require(P .. "make.lua")
	local Q = math.pi / 2

	-- a net of streets given as point lists; the nodes are named by place,
	-- so two streets that share an end share its node. order: the edges
	-- the other way round, both in the list and along each street
	local function netOf(streets, reversed)
		local nodes, edges = {}, {}
		local function node(p)
			local id = p[1] .. ":" .. p[2]
			nodes[id] = { p[1], p[2] }
			return id
		end
		for i, s in ipairs(streets) do
			local pts = {}
			for k, p in ipairs(s) do pts[reversed and #s + 1 - k or k] = p end
			local mid = {}
			for k = 2, #pts - 1 do mid[#mid + 1] = pts[k] end
			local e = { id = i, a = node(pts[1]), b = node(pts[#pts]), mid = mid }
			if reversed then table.insert(edges, 1, e) else edges[#edges + 1] = e end
		end
		return split.fromEdges(nodes, edges)
	end
	local function bothWays(streets, p, want, msg)
		near(input.crossAngle(p, netOf(streets)), want, 1e-9, msg)
		near(input.crossAngle(p, netOf(streets, true)), want, 1e-9, (msg or "") .. " (reversed)")
	end

	test("F3 input.crossAngle: along the nearest street, the same for either way along it and a quarter turn", function()
		for _, d in ipairs({ 0, 10, 45, 80, 89.9 }) do
			local a = d * math.pi / 180
			local co, si = math.cos(a), math.sin(a)
			local p = { 100 - 10 * si, 50 + 10 * co }
			local along = { { 100 - 80 * co, 50 - 80 * si }, { 100 + 80 * co, 50 + 80 * si } }
			local across = { { 100 + 80 * si, 50 - 80 * co }, { 100 - 80 * si, 50 + 80 * co } }
			bothWays({ along }, p, a, "along " .. d)
			bothWays({ across }, p, a, "a quarter turn " .. d)
		end
		-- on the axes: never a hair under 90 degrees
		for _, s in ipairs({ { { -80, 0 }, { 80, 0 } }, { { 0, -80 }, { 0, 80 } } }) do
			eq(input.crossAngle({ 5, 5 }, netOf({ s })), 0)
			eq(input.crossAngle({ 5, 5 }, netOf({ s }, true)), 0)
		end
		bothWays({ { { -80, 0 }, { 80, -1e-12 } } }, { 5, 5 }, 0, "a hair under the axis")
	end)

	test("F3 input.crossAngle: a bent street by its nearest piece; the outside of a bend is settled", function()
		local bent = { { 0, 0 }, { 100, 0 }, { 180, 60 } }
		local a2 = math.atan2(60, 80)
		bothWays({ bent }, { 40, 10 }, 0, "the first piece")
		bothWays({ bent }, { 140, 40 }, a2, "the second piece")
		-- outside the bend the corner is the nearest of both pieces: one
		-- edge takes the smaller turn, two edges the lower id
		bothWays({ bent }, { 103, -10 }, 0, "outside, one edge")
		local e1, e2 = { { 0, 0 }, { 100, 0 } }, { { 100, 0 }, { 180, 60 } }
		bothWays({ e1, e2 }, { 103, -10 }, 0, "outside, edge 1 along the axis")
		bothWays({ e2, e1 }, { 103, -10 }, a2, "outside, edge 1 the slanted one")
	end)

	test("F3 input.crossAngle: outside a bend the smaller turn, whatever the ids of the nodes and the edge", function()
		-- one edge is seen from both its ends, its pieces the other way
		-- round. Which end comes first is up to pairs, so every pair of
		-- ids is used both ways: one of the two starts at the slanted piece
		local ids = { { 1, 2 }, { 7, 100003 }, { 0, -5 }, { "a", "b" }, { "0:0", "180:60" }, { 3, "3" } }
		for _, bend in ipairs({
			{ pts = { { 0, 0 }, { 100, 0 }, { 180, 60 } }, p = { 103, -10 }, want = 0 },
			{ pts = { { -80, 60 }, { 0, 0 }, { 100, 0 } }, p = { -3, -10 }, want = 0 },
			-- neither piece on an axis: 10 and 40 degrees
			{ pts = { { -100 * math.cos(Q / 9), -100 * math.sin(Q / 9) }, { 0, 0 },
				{ 100 * math.cos(4 * Q / 9), 100 * math.sin(4 * Q / 9) } }, p = { 4, -10 }, want = Q / 9 } }) do
			for i, pair in ipairs(ids) do
				for _, ab in ipairs({ pair, { pair[2], pair[1] } }) do
					for _, id in ipairs({ 1, 40, "e" }) do
						local net = split.fromEdges({ [ab[1]] = bend.pts[1], [ab[2]] = bend.pts[3] },
							{ { id = id, a = ab[1], b = ab[2], mid = { bend.pts[2] } } })
						near(input.crossAngle(bend.p, net), bend.want, 1e-9,
							"ids " .. i .. ": " .. tostring(ab[1]) .. ", " .. tostring(ab[2]) .. ", edge " .. tostring(id))
					end
				end
			end
		end
	end)

	test("F3 input.crossAngle: a street past the reach, no street, a broken net: 0", function()
		local s = { { -80, -80 }, { 80, 80 } }
		local off = 35 / math.sqrt(2)
		near(input.crossAngle({ off - 0.1, -off + 0.1 }, netOf({ s })), Q / 2)
		eq(input.crossAngle({ off + 0.1, -off - 0.1 }, netOf({ s })), 0, "past 35 m")
		for _, net in ipairs({ {}, 3, "x", { a = 1 }, { a = { edges = { { id = 1, pts = { 1, { 0 }, { 0, 0 / 0 } } } } } }, userdata() }) do
			eq(input.crossAngle({ 0, 0 }, net), 0)
		end
		eq(input.crossAngle({ 0, 0 }, nil), 0)
		eq(input.crossAngle(nil, netOf({ s })), 0); eq(input.crossAngle({ "x" }, netOf({ s })), 0)
		-- a piece of no length has no way of its own
		eq(input.crossAngle({ 0, 0 }, netOf({ { { 0, 0 }, { 0, 0 } } })), 0)
	end)

	test("F4 split.cross: four parcels, apart, together the whole square", function()
		for _, R in ipairs({ 100, 2000 }) do
			for _, a in ipairs({ 0, 0.3, Q / 2, 1.2, Q - 1e-7 }) do
				local r = split.cross({ 40, -70 }, R, a)
				eq(r.ok, true); eq(r.radius, R); eq(r.angle, a); eq(r.center[1], 40); eq(r.center[2], -70)
				eq(#r.lines, 4); eq(#r.parcels, 4)
				parcelsSimple(r)
				near(areaSum(r), 4 * R * R, R * R * 1e-9, "the whole square")
				for k, l in ipairs(r.lines) do
					eq(l.why, "straight"); eq(#l.edges, 0); eq(l.nodes, nil); eq(#l.pts, 2)
					onSquare(lastPt(l), r)
					near(geom.angDiff(l.angle, a + (k - 1) * Q), 0, 1e-9)
				end
				-- a point well inside each quarter is in one parcel only
				for k = 0, 3 do
					local t, n = a + Q / 2 + k * Q, 0
					local x, y = 40 + R * math.cos(t), -70 + R * math.sin(t)
					for _, p in ipairs(r.parcels) do
						near(geom.area(p.poly), R * R, R * R * 1e-9)
						if geom.pointInPolygon(x, y, p.poly) then n = n + 1 end
					end
					eq(n, 1)
				end
			end
		end
		eq(split.cross({ 0, 0 }).radius, split.DEFAULT_RADIUS); eq(split.cross({ 0, 0 }).angle, 0)
	end)

	test("F4 split.cross: a broken centre, size or angle gives its reason", function()
		for _, c in ipairs({ 3, "x", {}, { 1 }, { 1, 0 / 0 }, { "a", "b" }, userdata() }) do
			local r = split.cross(c, 300, 0); eq(r.ok, false); eq(r.why, "bad_input")
		end
		eq(split.cross(nil, 300, 0).why, "bad_input")
		for _, R in ipairs({ 0, -5, 0 / 0, 1 / 0, "x", userdata() }) do
			local r = split.cross({ 0, 0 }, R, 0); eq(r.ok, false); eq(r.why, "bad_radius")
		end
		eq(split.cross({ 0, 0 }, 300, "x").why, "bad_input"); eq(split.cross({ 0, 0 }, 300, 0 / 0).why, "bad_input")
	end)

	local function samePoly(a, b)
		eq(#a, #b)
		for i = 1, #a do eq(a[i][1], b[i][1]); eq(a[i][2], b[i][2]) end
	end

	test("F5 make.buildAt: R on two neighbouring parcels; the refusals name the angle", function()
		local w = fakeWorld()
		local m = make.buildAt({ 10, 20 }, 0.4, 300, w.buildings)
		eq(m.ok, true); eq(m.node, nil); eq(m.radius, 300); eq(m.angle, 0.4); eq(m.center[1], 10); eq(m.center[2], 20)
		eq(#m.parts, 3); eq(m.parts[1].use, "R"); eq(m.parts[2].use, "C"); eq(m.parts[3].use, "I")
		local a, b = m.parts[1].parcels[1], m.parts[1].parcels[2]
		truthy(math.abs(a - b) == 1 or math.abs(a - b) == 3, "neighbours")
		near(math.abs(geom.area(m.parts[1].poly)), 2 * 300 * 300, 1e-3)
		m = make.buildAt({ 10, 20 }, 0.4, 300, {})
		eq(m.ok, false); eq(m.why, "empty"); eq(m.angle, 0.4); eq(m.radius, 300)
		eq(make.buildAt(nil, 0, 300, {}).why, "bad_input"); eq(make.buildAt({ 0, 0 }, 0, -1, {}).why, "bad_radius")
	end)

	test("F5 game.addAuto free: the polygons of make.buildAt, no street read; the zones hold no node", function()
		local s, w = zones.newState(), fakeWorld()
		local want = make.buildAt({ 12, -7 }, 0.3, 400, w.buildings)
		local last = game.handle(s, E.add, { free = { 12, -7 }, angle = 0.3, radius = 400, town = 5, seq = 9 }, w)
		eq(last.ok, true); eq(last.seq, 9); eq(last.node, nil); eq(#w.netR, 0, "no street read")
		eq(#w.buildR, 1); near(w.buildR[1], make.readR(400))
		eq(usesOf(s, last.ids), "RCI")
		for i, z in ipairs(s.zones) do
			eq(z.node, nil); eq(z.town, 5); near(z.angle, 0.3); eq(z.radius, 400)
			eq(z.center[1], 12); eq(z.center[2], -7)
			samePoly(z.parcels[1].poly, want.parts[i].poly)
		end
		-- the town has its set now, wherever the next centre is
		eq(game.handle(s, E.add, { free = { 900, 0 }, radius = 300, town = 5 }, w).why, "town_has_zone")
		eq(game.handle(s, E.add, { free = { 900, 0 }, radius = 300, town = 6 }, w).why, "empty")
		eq(#s.zones, 3)
	end)

	test("F8 game.addAuto free: before node and p, broken is bad_point, an angle that is no number is 0", function()
		local w = fakeWorld()
		local s = zones.newState()
		local last = game.handle(s, E.add, { free = { 12, -7 }, node = 0, p = { 0, 0 }, radius = 300 }, w)
		eq(last.ok, true); eq(s.zones[1].node, nil); eq(s.zones[1].center[1], 12); eq(s.zones[1].angle, 0)
		eq(s.stats.townless, 1)
		for _, bad in ipairs({ 3, "x", {}, { 1 }, { 0 / 0, 1 }, false, userdata() }) do
			local st = zones.newState()
			eq(game.handle(st, E.add, { free = bad, node = 0, p = { 0, 0 }, radius = 300 }, w).why, "bad_point", tostring(bad))
			eq(#st.zones, 0)
		end
		for _, a in ipairs({ "x", {}, 0 / 0, 1 / 0, true, userdata() }) do
			local st = zones.newState()
			eq(game.handle(st, E.add, { free = { 0, 0 }, angle = a, radius = 300 }, w).ok, true)
			eq(st.zones[1].angle, 0, tostring(a))
		end
		-- node and p alone as before
		local st = zones.newState()
		eq(game.handle(st, E.add, { node = 0, radius = 300 }, w).node, 0)
		st = zones.newState()
		eq(game.handle(st, E.add, { p = { 9, 9 }, radius = 300 }, w).node, 0)
	end)

	test("F9 zones without a node: kept over a save, listed, edited, removed", function()
		local s, w = zones.newState(), fakeWorld()
		eq(game.handle(s, E.add, { free = { 12, -7 }, angle = 0.3, radius = 300, town = 5 }, w).ok, true)
		local poly = s.zones[1].parcels[1].poly
		local t = zones.load(copyOf(s))
		eq(#t.zones, 3); samePoly(t.zones[1].parcels[1].poly, poly); eq(t.zones[1].node, nil)
		eq(#zones.summary(t), 3)
		local c = ctl.new(readersOf(w)); ctl.setZones(c, t.zones)
		truthy(ctl.select(c, t.zones[1].id)); truthy(ctl.zoneInfo(t.zones[1]))
		eq(#ctl.points(c), #poly)
		eq(type(zones.traceOf(t, t.zones[1].id)), "table")
		local z = t.zones[1]
		local p = z.parcels[1].poly[1]
		local last = game.handle(t, E.move, { id = z.id, i = 1, p = { p[1] + 3, p[2] + 2 }, rev = z.rev }, w)
		eq(last.ok, true, tostring(last.why))
		eq(game.handle(t, E.remove, { id = z.id }, w).ok, true); eq(#t.zones, 2)
	end)

	-- a world whose building read is the circle asked for, with where it
	-- was asked; grid: a building every 50 m, the uses by the quarter
	local function circleWorld(f, grid)
		local w = fakeWorld(f)
		if grid then
			w.buildings = {}
			for x = -3000, 3000, 50 do
				for y = -400, 400, 50 do
					w.buildings[#w.buildings + 1] = { entity = #w.buildings + 1, x = x + 7, y = y + 3, cap = 5,
						use = ({ "R", "C", "I", "R" })[(math.floor(x / 100) + math.floor(y / 100)) % 4 + 1] }
				end
			end
		end
		w.asked = {}
		w.readBuildings = function(x, y, r)
			w.asked[#w.asked + 1] = { x, y, r }
			local out = {}
			for _, b in ipairs(w.buildings) do
				if (b.x - x) ^ 2 + (b.y - y) ^ 2 <= r * r then out[#out + 1] = b end
			end
			return out
		end
		return w
	end

	test("F1 controller pick: on a street, a bend, an end and off the streets: a preview, the size, one add", function()
		for _, x in ipairs({
			{ p = { 100, 8 }, name = "along a street" }, { p = { 205, 5 }, name = "a bend" },
			{ p = { 395, 5 }, name = "an end" }, { p = { 100, 100 }, name = "off the streets" } }) do
			local w = circleWorld(crossAndBend(), true)
			local c = ctl.new(readersOf(w))
			c.townAt = function(p) return p[1] == x.p[1] and p[2] == x.p[2] and 18 or 3 end
			ctl.setMode(c, "pick"); ctl.move(c, x.p)
			eq(c.made and c.made.ok, true, x.name); eq(c.why, nil, x.name); eq(#ctl.shapes(c), 3, x.name)
			-- F3: the centre is the mouse's own place, not pulled onto the street
			eq(c.pickAt.node, nil, x.name); eq(c.pickAt.center[1], x.p[1]); eq(c.pickAt.center[2], x.p[2])
			local built = c.rebuilt
			local used, ev = ctl.click(c, x.p)
			eq(used, true); eq(ev, nil); eq(c.mode, "size", x.name); eq(c.sent, 0)
			eq(c.rebuilt, built, "the click where the mouse is builds nothing again")
			ctl.move(c, { x.p[1] + 400, x.p[2] }); eq(c.size, 400)
			eq(c.pickAt.center[1], x.p[1], "the centre stays while sizing")
			used, ev = ctl.click(c, { x.p[1] + 400, x.p[2] })
			eq(ev.name, E.add); eq(ev.param.node, nil); eq(ev.param.p, nil)
			eq(ev.param.free[1], x.p[1]); eq(ev.param.free[2], x.p[2]); eq(type(ev.param.angle), "number")
			eq(ev.param.radius, 400); eq(ev.param.town, 18, "the town at the centre")
			eq(c.sent, 1); eq(c.mode, "idle"); eq(c.pickAt, nil)
		end
	end)

	test("F2 controller pick: a junction within 35 m is the centre as before, even with a bend nearer", function()
		local f = nets.cross()
		f.nodes[10] = { 30, 0 }
		f.edges[1] = { id = 1, a = 0, b = 10 }
		f.edges[#f.edges + 1] = { id = 11, a = 10, b = 1 }
		local w = fakeWorld(f)
		local c = ctl.new(readersOf(w))
		ctl.setMode(c, "pick"); ctl.move(c, { 28, 4 })
		eq(c.pickAt.node, 0); eq(c.pickAt.free, nil); eq(c.preview.free, nil); eq(c.preview.node, 0)
		local want = make.build(split.fromEdges(f.nodes, f.edges), 0, 300, w.buildings)
		eq(#c.made.parts, #want.parts)
		for k, part in ipairs(want.parts) do samePoly(c.made.parts[k].poly, part.poly) end
		ctl.click(c, { 28, 4 })
		local _, ev = ctl.click(c, { 300, 0 })
		eq(ev.param.node, 0); eq(ev.param.free, nil); eq(ev.param.angle, nil); eq(ev.param.radius, 300)
		-- past 35 m: the place itself
		ctl.setMode(c, "pick"); ctl.move(c, { 0, 35.5 }); eq(c.pickAt.free, true)
		ctl.move(c, { 0, 34.5 }); eq(c.pickAt.node, 0)
	end)

	test("F3 F5 controller: turned with the street; the zones of the game script are the preview's", function()
		-- one street at 30 degrees, no junction on it
		local a = math.pi / 6
		local f = { nodes = { [1] = { -500 * math.cos(a), -500 * math.sin(a) }, [2] = { 500 * math.cos(a), 500 * math.sin(a) } },
			edges = { { id = 1, a = 1, b = 2 } } }
		for _, x in ipairs({ { p = { 10, 5 }, angle = a }, { p = { 0, 200 }, angle = 0 } }) do
			local s, w = zones.newState(), circleWorld(f, true)
			local c = ctl.new(readersOf(w))
			ctl.setMode(c, "pick"); ctl.move(c, x.p)
			near(c.pickAt.angle, x.angle, 1e-9); near(c.preview.angle, x.angle, 1e-9)
			ctl.click(c, x.p); ctl.move(c, { x.p[1], x.p[2] + 500 })
			near(c.preview.angle, x.angle, 1e-9, "the angle stays while sizing")
			local parts = c.made.parts
			local _, ev = ctl.click(c, { x.p[1], x.p[2] + 500 })
			eq(game.handle(s, ev.name, ev.param, w).ok, true)
			eq(#s.zones, #parts)
			for i, z in ipairs(s.zones) do samePoly(z.parcels[1].poly, parts[i].poly) end
		end
	end)

	test("F6 controller pick: the buildings read is kept while it holds the circle, then read again once", function()
		local w = circleWorld(crossAndBend(), true)
		local c = ctl.new(readersOf(w))
		-- the zones are those of a read of its own at every place
		local function sound(msg)
			local at = c.pickAt
			local own = {}
			for _, b in ipairs(w.buildings) do
				if (b.x - at.center[1]) ^ 2 + (b.y - at.center[2]) ^ 2 <= 2 * c.size * c.size then own[#own + 1] = b end
			end
			local want = make.buildAt(at.center, at.angle, c.size, own)
			eq(c.made.ok, want.ok, msg)
			for q = 1, 4 do
				for _, u in ipairs({ "res", "com", "ind" }) do eq(c.made.counts.cap[q][u], want.counts.cap[q][u], msg) end
			end
		end
		ctl.setMode(c, "pick"); ctl.move(c, { 100, 100 })
		eq(#w.asked, 1); near(w.asked[1][3], ctl.FIRST_R); eq(w.asked[1][1], 100); eq(c.preview.read, true); sound("first")
		local n = c.rebuilt
		ctl.move(c, { 100, 100 }); eq(c.rebuilt, n, "the same place: not built again")
		ctl.move(c, { 101, 100 }); eq(c.rebuilt, n + 1); eq(#w.asked, 1); eq(c.preview.read, false)
		-- over a junction (its own read) and back: still the first read
		ctl.move(c, { 3, 3 }); eq(c.pickAt.node, 0); eq(#w.asked, 2)
		ctl.move(c, { 150, 150 }); eq(c.pickAt.free, true); eq(#w.asked, 2, "kept over a junction"); eq(c.preview.read, false)
		sound("after a junction")
		-- FIRST_R less the circle of 300 m: 707 m of way
		ctl.move(c, { 806, 100 }); eq(#w.asked, 2); sound("at the rim")
		ctl.move(c, { 809, 100 }); eq(#w.asked, 3); near(w.asked[3][3], ctl.FIRST_R); eq(w.asked[3][1], 809)
		eq(c.preview.read, true); sound("past the rim")
		ctl.move(c, { 900, 100 }); eq(#w.asked, 3)
		-- sizing from 91 m off the read's centre: 750 m still needs one
		-- more read of the first size, 850 m the large one
		ctl.click(c, { 900, 100 }); eq(c.mode, "size"); eq(#w.asked, 3)
		ctl.move(c, { 1600, 100 }); eq(c.size, 700); eq(#w.asked, 3); sound("700")
		ctl.move(c, { 1650, 100 }); eq(c.size, 750); eq(#w.asked, 4); near(w.asked[4][3], ctl.FIRST_R); eq(w.asked[4][1], 900)
		sound("750")
		ctl.move(c, { 1700, 100 }); eq(c.size, 800); eq(#w.asked, 4); sound("800")
		ctl.move(c, { 1750, 100 }); eq(c.size, 850); eq(#w.asked, 5); near(w.asked[5][3], ctl.BIG_R); sound("850")
		ctl.move(c, { 2900, 100 }); eq(c.size, 2000); eq(#w.asked, 5, "the largest square needs no more"); sound("2000")
		-- a new pick reads again
		ctl.cancel(c); ctl.setMode(c, "pick"); ctl.move(c, { 900, 100 })
		eq(#w.asked, 6); near(w.asked[6][3], ctl.FIRST_R)
	end)

	test("F6 controller pick: a building read that failed is not kept, the next move reads again", function()
		for _, x in ipairs({ { name = "nil", fail = function() return nil end },
			{ name = "an error", fail = function() error("gone") end } }) do
			local w = circleWorld(crossAndBend(), true)
			local good, asked, failing = w.readBuildings, 0, true
			w.readBuildings = function(...)
				asked = asked + 1
				if failing then return x.fail() end
				return good(...)
			end
			local c = ctl.new(readersOf(w))
			ctl.setMode(c, "pick"); ctl.move(c, { 100, 100 })
			eq(asked, 1, x.name); eq(c.made.ok, false, x.name); eq(c.why, "empty", x.name)
			-- well inside the circle that failed
			failing = false
			ctl.move(c, { 101, 100 })
			eq(asked, 2, x.name .. ": read again"); eq(c.preview.read, true, x.name)
			eq(c.made.ok, true, x.name); eq(c.why, nil, x.name)
			-- the good read is kept as ever
			ctl.move(c, { 102, 100 })
			eq(asked, 2, x.name .. ": kept"); eq(c.preview.read, false, x.name); eq(c.made.ok, true, x.name)
		end
	end)

	test("F6 controller pick: a move along one axis only builds the preview again, at the new place", function()
		local c = ctl.new(readersOf(circleWorld(crossAndBend(), true)))
		ctl.setMode(c, "pick"); ctl.move(c, { 100, 100 })
		for _, q in ipairs({ { 100, 120 }, { 100, 80 }, { 120, 80 }, { 90, 80 } }) do
			local n, name = c.rebuilt, q[1] .. ", " .. q[2]
			ctl.move(c, q)
			eq(c.pickAt.free, true, name); eq(c.rebuilt, n + 1, name)
			eq(c.pickAt.center[1], q[1], name); eq(c.pickAt.center[2], q[2], name)
			eq(c.preview.center[1], q[1], name); eq(c.preview.center[2], q[2], name)
			-- what is drawn moved too: its box is the square around q
			local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
			for _, sh in ipairs(ctl.shapes(c)) do
				for _, p in ipairs(sh.poly) do
					x0, x1 = math.min(x0, p[1]), math.max(x1, p[1])
					y0, y1 = math.min(y0, p[2]), math.max(y1, p[2])
				end
			end
			near((x0 + x1) / 2, q[1], 0.5, name); near((y0 + y1) / 2, q[2], 0.5, name)
		end
	end)

	test("F7 controller pick off a junction: zones that failed with an error: the grey square, turned with the street", function()
		local w = circleWorld()
		w.readNet = function() return netOf({ { { -400, -400 }, { 400, 400 } } }) end
		local c = ctl.new(readersOf(w))
		local buildAt, asked = make.buildAt, 0
		make.buildAt = function() asked = asked + 1; error("gone") end
		local ok, err = pcall(function() ctl.setMode(c, "pick"); ctl.move(c, { 60, 62 }) end)
		make.buildAt = buildAt
		truthy(ok, err); eq(asked, 1)
		eq(c.made.ok, false); eq(c.why, "other"); near(c.preview.angle, math.pi / 4)
		local sh = ctl.shapes(c)
		eq(#sh, 1); eq(sh[1].key, "grey")
		-- a square on the axes would have its first corner at -240, -238
		near(sh[1].poly[1][1], 60, 1e-6); near(sh[1].poly[1][2], 62 - 300 * math.sqrt(2), 1e-6)
	end)

	test("F7 controller pick off a junction: no shops, a taken town, no street reader, right and Esc", function()
		-- no shops: the reason and the grey square, turned with the street
		local w = circleWorld()
		table.remove(w.buildings, 2)
		w.readNet = function() return netOf({ { { -400, -400 }, { 400, 400 } } }) end
		local c = ctl.new(readersOf(w))
		ctl.setMode(c, "pick"); ctl.move(c, { 60, 62 })
		eq(c.why, "no_commercial"); near(c.preview.angle, math.pi / 4)
		local sh = ctl.shapes(c)
		eq(#sh, 1); eq(sh[1].key, "grey"); near(sh[1].poly[1][1], 60, 1e-6); near(sh[1].poly[1][2], 62 - 300 * math.sqrt(2), 1e-6)
		ctl.click(c, { 60, 62 }); eq(c.mode, "size", "another size may take the reason away")
		local used, ev = ctl.click(c, { 360, 62 })
		eq(used, true); eq(ev, nil); eq(c.sent, 0); eq(c.mode, "size")
		-- a town that has its zones: before the buildings are read
		w = circleWorld()
		c = ctl.new(readersOf(w)); c.townAt = function() return 17 end
		ctl.setZones(c, { { id = 1, kind = "auto", town = 17 } })
		eq(toSize(c, { 100, 100 }), "pick"); eq(c.why, "town_has_zone"); eq(c.whyTown, 17)
		eq(#w.asked, 0); eq(#ctl.shapes(c), 0); eq(c.preview.free, true); eq(c.preview.why, "town_has_zone")
		-- right and Esc leave at once
		for _, leave in ipairs({ function() return ctl.right(c, { 100, 100 }, 20, 1) end, function() return ctl.back(c, 100) end }) do
			if c.mode ~= "pick" then ctl.setMode(c, "pick") end
			ctl.move(c, { 100, 100 })
			eq(leave(), true); eq(c.mode, "idle"); eq(c.pickAt, nil); eq(c.why, nil)
		end
		-- an empty net is a place without streets; no net at all is not
		w = circleWorld(); w.readNet = function() return {} end
		c = ctl.new(readersOf(w))
		eq(toSize(c, { 1, 1 }), "size"); eq(c.pickAt.free, true); eq(c.pickAt.angle, 0)
		for _, r in ipairs({ function() return nil end, function() return 3 end, function() error("gone") end }) do
			w.readNet = r
			c = ctl.new(readersOf(w))
			eq(toSize(c, { 1, 1 }), "pick"); eq(c.why, "no_node"); eq(c.preview.why, "no_node"); eq(c.made, nil)
		end
	end)

	test("F10 controller: free, centre, angle and read in the probe's preview, also of a refused one", function()
		local w = circleWorld()
		w.readNet = function() return netOf({ { { -400, -400 }, { 400, 400 } } }) end
		local c = ctl.new(readersOf(w))
		local pv = ctl.plainPreview(ctl.previewAt(c, { 10, 12 }, 400))
		eq(pv.free, true); eq(pv.node, nil); eq(pv.center[1], 10); eq(pv.center[2], 12)
		near(pv.angle, math.pi / 4); eq(pv.radius, 400); eq(pv.read, true); eq(pv.d, 0); eq(pv.why, nil)
		eq(c.preview, nil, "the window's state is left alone")
		ctl.setMode(c, "pick"); ctl.move(c, { 10, 12 }); ctl.move(c, { 11, 12 })
		local v = ctl.view(c).preview
		eq(v.free, true); eq(v.center[1], 11); eq(v.read, false)
		v.center[1] = 99; eq(c.pickAt.center[1], 11, "a copy")
		w.buildings = {}
		pv = ctl.plainPreview(ctl.previewAt(c, { 10, 12 }))
		eq(pv.why, "empty"); near(pv.angle, math.pi / 4); eq(pv.free, true); eq(pv.center[2], 12)
		-- a junction: its centre too, not free
		pv = ctl.plainPreview(ctl.previewAt(ctl.new(readersOf(fakeWorld())), { 3, 3 }))
		eq(pv.free, nil); eq(pv.node, 0); eq(pv.center[1], 0)
	end)
end

------------------------------------------------------------------------
-- 12: the unpack pass runs this file again (below)
------------------------------------------------------------------------

test("the content does not use table.unpack's range (this pass: " ..
	(os.getenv("EZ_GAME_UNPACK") == "1" and "game unpack" or "real unpack") .. ")", function()
	if os.getenv("EZ_GAME_UNPACK") == "1" then
		eq(#{ table.unpack({ 1, 2, 3 }, 2, 2) }, 3, "the game's unpack is in place")
	end
end)

print(string.format("\n%d passed, %d failed", passes, failures))

-- the second pass, with the game's table.unpack (above)
local gameUnpack = true
if os.getenv("EZ_GAME_UNPACK") ~= "1" then
	print("\n== again with the game's table.unpack (no range) ==")
	io.stdout:flush()
	gameUnpack = os.execute("EZ_GAME_UNPACK=1 luajit '" .. root .. "/tests/run.lua'")
end
local function passed(code) return code == 0 or code == true end
if failures > 0 or not passed(gameUnpack) then os.exit(1) end
