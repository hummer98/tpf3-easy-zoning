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

return nets
