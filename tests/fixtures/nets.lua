-- Small street networks for the split tests, in the form split.fromEdges
-- takes: nodes[id] = {x, y}; edges = { {id, a, b, mid = {{x, y}...}} }
-- (mid: the bends between node a and node b, in that order). Each fixture
-- is a function so a test can change its copy freely.
local nets = {}

local function polar(deg, r)
	local a = math.rad(deg)
	return { r * math.cos(a), r * math.sin(a) }
end
nets.polar = polar

-- a junction (node 0 at the origin) with straight streets of 400 m at the
-- given angles (degrees); edge i goes to node i
function nets.star(angles, len)
	local nodes, edges = { [0] = { 0, 0 } }, {}
	for i, deg in ipairs(angles) do
		nodes[i] = polar(deg, len or 400)
		edges[#edges + 1] = { id = i, a = 0, b = i }
	end
	return { center = 0, nodes = nodes, edges = edges }
end

function nets.cross() return nets.star({ 0, 90, 180, 270 }) end
function nets.tee() return nets.star({ 0, 90, 180 }) end

-- the east street ends at node 1 (100, 0) after bending north-east
-- through (50, 0) to (100, 50): a dead end inside the circle
function nets.deadEnd()
	local f = nets.star({ 90, 180, 270 })
	f.nodes[4] = { 100, 50 }
	f.edges[#f.edges + 1] = { id = 4, a = 0, b = 4, mid = { { 50, 0 } } }
	return f
end

-- the east street reaches node 10 at (100, 0); from there the streets go
-- at the given angles (degrees) for 400 m
function nets.nextJunction(branches)
	local f = nets.star({ 90, 180, 270 })
	f.nodes[10] = { 100, 0 }
	f.edges[#f.edges + 1] = { id = 10, a = 0, b = 10 }
	for i, deg in ipairs(branches) do
		local p = polar(deg, 400)
		f.nodes[10 + i] = { 100 + p[1], p[2] }
		f.edges[#f.edges + 1] = { id = 10 + i, a = 10, b = 10 + i }
	end
	return f
end

-- the east street is a chain of n short edges (step m each, 3 when left
-- out) inside the circle
function nets.chain(n, step)
	step = step or 3
	local f = nets.star({ 90, 180, 270 })
	local prev = 0
	for i = 1, n do
		local id = 100 + i
		f.nodes[id] = { step * i, 0 }
		f.edges[#f.edges + 1] = { id = id, a = prev, b = id }
		prev = id
	end
	return f
end

-- a ring of 12 nodes through the junction: the ring's circle (radius 60,
-- centre (0, 60)) touches the junction at its bottom, so the east street
-- runs round the ring and comes back to the junction (turns of 30 deg,
-- under the 45 deg limit). The junction also has streets to the south
-- and the south-west.
function nets.ring()
	local nodes, edges = { [0] = { 0, 0 } }, {}
	local prev = 0
	for k = 1, 11 do
		local a = math.rad(-90 + 30 * k)
		nodes[200 + k] = { 60 * math.cos(a), 60 + 60 * math.sin(a) }
		edges[#edges + 1] = { id = 200 + k, a = prev, b = 200 + k }
		prev = 200 + k
	end
	edges[#edges + 1] = { id = 212, a = prev, b = 0 }
	nodes[1] = polar(270, 400)
	nodes[2] = polar(225, 400)
	edges[#edges + 1] = { id = 1, a = 0, b = 1 }
	edges[#edges + 1] = { id = 2, a = 0, b = 2 }
	return { center = 0, nodes = nodes, edges = edges }
end

-- two streets that cross without a node (a bridge): the 0 deg street is
-- straight; the 60 deg one bends at (100, 173.2) and runs south-east under
-- the first (crossing it near (180, 0)) to a dead end at (250, -150)
function nets.crossing()
	local f = nets.star({ 0, 180, 270 })
	f.nodes[5] = { 250, -150 }
	f.edges[#f.edges + 1] = { id = 5, a = 0, b = 5, mid = { { 100, 173.2 } } }
	return f
end

------------------------------------------------------------------------
-- curved streets (the thinning tests)
------------------------------------------------------------------------

-- a point of the cubic Hermite curve at s (0..1): the street as the game
-- has it, worked out here so the tests do not lean on geom.lua
local function onCurve(h, s)
	local s2, s3 = s * s, s * s * s
	local a, b, c, d = 2 * s3 - 3 * s2 + 1, s3 - 2 * s2 + s, 3 * s2 - 2 * s3, s3 - s2
	return { a * h[1][1] + b * h[3][1] + c * h[2][1] + d * h[4][1],
		a * h[1][2] + b * h[3][2] + c * h[2][2] + d * h[4][2] }
end
nets.onCurve = onCurve

local function distSeg(p, a, b)
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local l2 = dx * dx + dy * dy
	local t = l2 > 0 and ((p[1] - a[1]) * dx + (p[2] - a[2]) * dy) / l2 or 0
	t = math.max(0, math.min(1, t))
	local ex, ey = p[1] - a[1] - t * dx, p[2] - a[2] - t * dy
	return math.sqrt(ex * ex + ey * ey)
end
nets.distSeg = distSeg

function nets.distLine(p, pts)
	local best = math.huge
	for i = 2, #pts do best = math.min(best, distSeg(p, pts[i - 1], pts[i])) end
	return best
end

-- the street from node a to node b along the curve h = {p0, p1, t0, t1},
-- as world.readNet gives it: 3 bends and how far the curve strays from
-- them (err, from 64 points a piece). curve = h is for the tests only
function nets.curved(id, a, b, h)
	local pts = {}
	for i = 0, 4 do pts[i + 1] = onCurve(h, i / 4) end
	local err = 0
	for i = 0, 3 do
		for k = 1, 63 do
			err = math.max(err, distSeg(onCurve(h, (i + k / 64) / 4), pts[i + 1], pts[i + 2]))
		end
	end
	return { id = id, a = a, b = b, mid = { pts[2], pts[3], pts[4] }, err = err, curve = h }
end

-- a street out of the centre along a list of points, one node each
-- (ids from `base` + 1 on), added to a net
function nets.addRoad(f, base, pts, err)
	local prev = f.center
	for i, p in ipairs(pts) do
		f.nodes[base + i] = { p[1], p[2] }
		f.edges[#f.edges + 1] = { id = base + i, a = prev, b = base + i, err = err }
		prev = base + i
	end
	return f
end

-- numbers in [0, 1) that are the same on every machine and in both passes
local function random(seed)
	local s = seed * 7919 % 2147483646 + 1
	return function()
		s = s * 16807 % 2147483647
		return s / 2147483647
	end
end
nets.random = random

-- a town: a grid of (2n + 1)^2 junctions, `step` m apart, moved about, some
-- streets missing, the others curved (up to `bend` radians off the straight
-- way at each end). The centre is the middle junction, always with its 4
-- streets
function nets.town(seed, opt)
	opt = opt or {}
	local n, step, bend = opt.n or 4, opt.step or 90, opt.bend or 0.6
	local rnd = random(seed)
	local function r(a) return (rnd() * 2 - 1) * a end
	local function id(i, j) return (i + n) * 1000 + j + n + 1 end
	local f = { center = id(0, 0), nodes = {}, edges = {} }
	for i = -n, n do
		for j = -n, n do f.nodes[id(i, j)] = { i * step + r(step * 0.25), j * step + r(step * 0.25) } end
	end
	local function add(a, b, always)
		local gone = rnd() < (opt.missing or 0.12)
		local p, q = f.nodes[a], f.nodes[b]
		local dx, dy = q[1] - p[1], q[2] - p[2]
		local len, u = math.sqrt(dx * dx + dy * dy), math.atan2(dy, dx)
		local x, y = u + r(bend), u + r(bend)
		if gone and not always then return end
		f.edges[#f.edges + 1] = nets.curved(#f.edges + 1, a, b, { p, q,
			{ len * math.cos(x), len * math.sin(x) }, { len * math.cos(y), len * math.sin(y) } })
	end
	for i = -n, n do
		for j = -n, n do
			if i < n then add(id(i, j), id(i + 1, j), j == 0 and (i == 0 or i == -1)) end
			if j < n then add(id(i, j), id(i, j + 1), i == 0 and (j == 0 or j == -1)) end
		end
	end
	return f
end

-- road A runs east and dips to the south by `depth` between 480 and 520 m;
-- road B comes from the north-east into the dip without touching A. Take
-- the dip's points out of A and the two cross
function nets.dip(depth)
	local f = nets.star({ 180, 270 }, 900)
	nets.addRoad(f, 100, { { 480, 0 }, { 500, -depth }, { 520, 0 }, { 900, 0 } })
	nets.addRoad(f, 200, { { 300, 60 }, { 400, 30 }, { 500, -0.8 * depth }, { 600, 30 }, { 900, 300 } })
	return f
end

-- two short dead ends to the north-east that cross 15 m out, where their
-- lines become one: only a sliver of land lies between the two (cut down
-- from a random town whose parcels no longer merged)
function nets.sliver()
	return { center = 0, nodes = { [0] = { 0, 0 }, [1] = { 35, -5 }, [2] = { -5, -15 }, [3] = { 25, 25 } }, edges = {
		{ id = 1, a = 0, b = 1, mid = { { 10, 10 } } }, { id = 2, a = 0, b = 2 },
		{ id = 3, a = 3, b = 0, mid = { { 20, 15 } } } } }
end

-- 4 roads of `count` short streets each, waving by `amp`: the longest
-- lines there can be
function nets.waves(count, step, amp)
	local f = { center = 0, nodes = { [0] = { 0, 0 } }, edges = {} }
	for k = 0, 3 do
		local co, si = math.cos(k * math.pi / 2), math.sin(k * math.pi / 2)
		local prev = 0
		for i = 1, count do
			local function at(t)
				local u, v = t * step, amp * math.sin(t * step / 60)
				return { u * co - v * si, u * si + v * co }
			end
			local id = (k + 1) * 1000 + i
			local p = at(i)
			f.nodes[id] = p
			f.edges[#f.edges + 1] = { id = id, a = prev, b = id, err = 0.1,
				mid = { at(i - 0.75), at(i - 0.5), at(i - 0.25) } }
			prev = id
		end
	end
	return f
end

return nets
