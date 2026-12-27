-- A copy of content/easy_zoning/split.lua at commit 8e8979f, before the
-- lines were thinned. The thinning tests split the same nets with both and
-- compare. Do not edit it: it stands for what the version before did.
-- Split the square round a junction into 4 parcels along the streets
-- (a square of half side R, turned to the longest first street). Pure Lua:
-- the game script reads the street network into the table below and calls
-- split.split; the unit tests feed the same table from fixtures.
--
-- net[nodeId] = { pos = {x, y}, edges = { {id =, to =, pts = {{x, y}...}} } }
-- pts run from this node to node `to` (both ends included). Node and edge
-- ids may be numbers or the game's userdata; they are only used as keys
-- and compared.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"

local split = {}

split.DEFAULT_RADIUS = 300
-- streets per line at most: a ring never ends otherwise. 256 so a line of
-- short town streets still reaches the side of the largest square (2000 m
-- from the centre, up to 2828 m along a diagonal: 11 m a street); a line
-- that hits it is cut straight to the side (why = "limit" in the trace)
split.MAX_EDGES = 256
split.MAX_TURN = math.rad(45)    -- sharper than this at a junction is a break
split.ARC_SEGMENTS = 16
split.MAX_ROUNDS = 16            -- rounds of cutting crossing lines

local finite = geom.finite
local TAU = geom.TAU

local function validPt(p)
	return type(p) == "table" and finite(p[1]) and finite(p[2])
end

-- ids are numbers or userdata: numbers by value, the rest by their text,
-- so the same input always gives the same choice
local function idLess(a, b)
	local ta, tb = type(a), type(b)
	if ta == "number" and tb == "number" then return a < b end
	if ta == "number" then return true end
	if tb == "number" then return false end
	return tostring(a) < tostring(b)
end
split.idLess = idLess

-- the network from a node table and an edge list: nodes[id] = {x, y};
-- edges = { {id, a, b, mid = {{x, y}...}} } (mid: the bends from a to b)
function split.fromEdges(nodes, edges)
	local net = {}
	if type(nodes) ~= "table" then return net end
	for id, p in pairs(nodes) do
		if validPt(p) then net[id] = { pos = { p[1], p[2] }, edges = {} } end
	end
	if type(edges) ~= "table" then return net end
	for _, e in ipairs(edges) do
		-- the id is needed: tracing tells the edge it came by from the rest by id
		if type(e) == "table" and e.id ~= nil and e.a ~= nil and e.b ~= nil and e.a ~= e.b
			and net[e.a] and net[e.b] then
			local pts = { net[e.a].pos }
			local ok = true
			if type(e.mid) == "table" then
				for _, m in ipairs(e.mid) do
					if not validPt(m) then ok = false break end
					pts[#pts + 1] = { m[1], m[2] }
				end
			end
			if ok then
				pts[#pts + 1] = net[e.b].pos
				local rev = {}
				for i = #pts, 1, -1 do rev[#rev + 1] = pts[i] end
				local ea, eb = net[e.a].edges, net[e.b].edges
				ea[#ea + 1] = { id = e.id, to = e.b, pts = pts }
				eb[#eb + 1] = { id = e.id, to = e.a, pts = rev }
			end
		end
	end
	return net
end

-- the direction a polyline leaves its first point (the first piece that is
-- not of zero length), or nil
local function startAngle(pts)
	local p = pts[1]
	for i = 2, #pts do
		local q = pts[i]
		if math.abs(q[1] - p[1]) + math.abs(q[2] - p[2]) > 1e-9 then
			return geom.angle(q[1] - p[1], q[2] - p[2])
		end
	end
end

-- the direction of a polyline's last piece, or nil
local function endAngle(pts)
	local q = pts[#pts]
	for i = #pts - 1, 1, -1 do
		local p = pts[i]
		if math.abs(q[1] - p[1]) + math.abs(q[2] - p[2]) > 1e-9 then
			return geom.angle(q[1] - p[1], q[2] - p[2])
		end
	end
end

-- the usable streets out of a node: tables with at least 2 good points
local function streets(node)
	local out = {}
	if type(node) ~= "table" or type(node.edges) ~= "table" then return out end
	for _, e in ipairs(node.edges) do
		if type(e) == "table" and type(e.pts) == "table" and #e.pts >= 2 then
			local ok = true
			for i = 1, #e.pts do
				if not validPt(e.pts[i]) then ok = false break end
			end
			local a = ok and startAngle(e.pts)
			if a then out[#out + 1] = { id = e.id, to = e.to, pts = e.pts, angle = a } end
		end
	end
	return out
end

-- sum of (gap - 90 deg)^2 over the 4 gaps between the angles in order
local function crossScore(list)
	local a = {}
	for i = 1, #list do a[i] = list[i].angle end
	table.sort(a)
	local s = 0
	for i = 1, #a do
		local gap = (i < #a) and (a[i + 1] - a[i]) or (a[1] + TAU - a[i])
		local d = gap - math.pi / 2
		s = s + d * d
	end
	return s
end

local function sortedIds(list)
	local ids = {}
	for i = 1, #list do ids[i] = list[i].id end
	table.sort(ids, idLess)
	return ids
end

local function idsLess(a, b)
	for i = 1, math.min(#a, #b) do
		if idLess(a[i], b[i]) then return true end
		if idLess(b[i], a[i]) then return false end
	end
	return #a < #b
end

-- 5 streets or more: the 4 nearest a cross; ties by the smaller ids
local function choose4(list)
	local best, bestScore, bestIds
	local n = #list
	for a = 1, n - 3 do
		for b = a + 1, n - 2 do
			for c = b + 1, n - 1 do
				for d = c + 1, n do
					local pick = { list[a], list[b], list[c], list[d] }
					local s = crossScore(pick)
					local ids = sortedIds(pick)
					-- float noise must not break a real tie (80/100 deg give
					-- the same score only up to rounding)
					if not best or s < bestScore - 1e-9
						or (math.abs(s - bestScore) <= 1e-9 and idsLess(ids, bestIds)) then
						best, bestScore, bestIds = pick, s, ids
					end
				end
			end
		end
	end
	return best, bestScore
end

-- add the points of pts (from index `from`) to line, stopping where it
-- leaves the square; true if it left
local function extend(line, pts, from, c, R, ang)
	for i = from, #pts do
		local p, q = line.pts[#line.pts], pts[i]
		local t = geom.squareExit(p, q, c, R, ang)
		if t then
			line.pts[#line.pts + 1] = { p[1] + t * (q[1] - p[1]), p[2] + t * (q[2] - p[2]) }
			return true
		end
		line.pts[#line.pts + 1] = q
	end
	return false
end

local function straightCut(line, c, R, ang)
	local a = endAngle(line.pts) or line.angle
	local last = line.pts[#line.pts]
	local p = geom.rayToSquare(last, a, c, R, ang)
	if not geom.same(p, last) then line.pts[#line.pts + 1] = p end
	line.why = "straight_cut"
end

-- follow one street from the centre until it leaves the square or breaks
local function trace(net, centerId, c, R, ang, first, k, log)
	local line = { pts = { c }, edges = { first.id }, nodes = {}, angle = first.angle }
	local seen = { [centerId] = true }
	if extend(line, first.pts, 2, c, R, ang) then
		line.why = "follow"
		return line
	end
	local cur, arrived = first.to, first.id
	while true do
		local node = net[cur]
		if type(node) ~= "table" then
			log[#log + 1] = { line = k, node = cur, why = "missing_node" }
			straightCut(line, c, R, ang)
			return line
		end
		seen[cur] = true
		line.nodes[#line.nodes + 1] = { id = cur, pt = #line.pts, edge = #line.edges }
		local out = {}
		for _, e in ipairs(streets(node)) do
			if e.id ~= arrived then out[#out + 1] = e end
		end
		if #out == 0 then
			log[#log + 1] = { line = k, node = cur, why = "dead_end" }
			straightCut(line, c, R, ang)
			return line
		end
		if #line.edges >= split.MAX_EDGES then
			log[#log + 1] = { line = k, node = cur, why = "limit" }
			straightCut(line, c, R, ang)
			return line
		end
		local inA = endAngle(line.pts) or line.angle
		local best, bestD
		for _, e in ipairs(out) do
			local d = geom.angDiff(inA, e.angle)
			if not best or d < bestD - 1e-12 or (math.abs(d - bestD) <= 1e-12 and idLess(e.id, best.id)) then
				best, bestD = e, d
			end
		end
		if bestD > split.MAX_TURN + 1e-9 then
			log[#log + 1] = { line = k, node = cur, why = "too_sharp", turn = math.deg(bestD) }
			straightCut(line, c, R, ang)
			return line
		end
		-- stop before going round to a node already passed (the plan's
		-- "the same node twice"): entering it would make the line touch
		-- itself and the parcel loop round it
		if best.to == nil or seen[best.to] then
			log[#log + 1] = { line = k, node = cur, edge = best.id, why = "revisit" }
			straightCut(line, c, R, ang)
			return line
		end
		log[#log + 1] = { line = k, node = cur, edge = best.id, why = "pick", turn = math.deg(bestD) }
		line.edges[#line.edges + 1] = best.id
		if extend(line, best.pts, 2, c, R, ang) then
			line.why = "follow"
			return line
		end
		cur, arrived = best.to, best.id
	end
end

local function isVertex(pts, p)
	for i = 1, #pts do
		if geom.same(pts[i], p) then return true end
	end
	return false
end

-- the first place where line a meets line b (in order along a), at a point
-- that is not already a point of both (those are the centre and the shared
-- tails, where the lines touch by construction)
local function firstMeet(a, b)
	for i = 1, #a - 1 do
		local bestT, bestJ, bestX
		for j = 1, #b - 1 do
			local t, u = geom.segCross(a[i], a[i + 1], b[j], b[j + 1], true)
			if t then
				local x = { a[i][1] + t * (a[i + 1][1] - a[i][1]), a[i][2] + t * (a[i + 1][2] - a[i][2]) }
				if not (isVertex(a, x) and isVertex(b, x)) and (not bestT or t < bestT) then
					bestT, bestJ, bestX = t, j, x
				end
			end
		end
		if bestT then return i, bestJ, bestX end
	end
end

-- true if two polylines cross or touch anywhere but at shared points
function split.linesCross(a, b)
	return firstMeet(a, b) ~= nil
end

-- cut a line after segment i at x and run on outward to the square
-- (why stays "circle": the name is read in traces and the probe)
local function cutAt(line, i, x, tail)
	local pts = {}
	for k = 1, i do pts[k] = line.pts[k] end
	if not geom.same(pts[#pts], x) then pts[#pts + 1] = x end
	if not geom.same(pts[#pts], tail) then pts[#pts + 1] = tail end
	line.pts = pts
	line.why = "circle"
	line.nodes = {}
end

local function rayLine(line, c, R, ang)
	line.pts = { c, geom.rayToSquare(c, line.angle, c, R, ang) }
	line.why = "ray"
	line.nodes = {}
end

-- a later line that reaches a node of an earlier one takes the earlier
-- line's way on from there, so the two share a tail instead of crossing
-- or running side by side
local function merge(lines, log)
	for j = 2, #lines do
		local lj = lines[j]
		local done = false
		for _, nj in ipairs(lj.nodes) do
			for i = 1, j - 1 do
				for _, ni in ipairs(lines[i].nodes) do
					if ni.id == nj.id then
						local li = lines[i]
						local pts, edges = {}, {}
						for k = 1, nj.pt do pts[k] = lj.pts[k] end
						for k = ni.pt + 1, #li.pts do pts[#pts + 1] = li.pts[k] end
						for k = 1, nj.edge do edges[k] = lj.edges[k] end
						for k = ni.edge + 1, #li.edges do edges[#edges + 1] = li.edges[k] end
						lj.pts, lj.edges, lj.why = pts, edges, "merge"
						lj.nodes = {}
						log[#log + 1] = { line = j, node = nj.id, with = i, why = "merge" }
						done = true
						break
					end
				end
				if done then break end
			end
			if done then break end
		end
	end
end

-- cut crossing lines at the crossing, both running on to the square along
-- the same ray from the centre: what is past the crossing is dropped
local function resolveCrossings(lines, c, R, ang, log)
	for _ = 1, split.MAX_ROUNDS do
		local found = false
		for i = 1, #lines - 1 do
			for j = i + 1, #lines do
				local si, sj, x = firstMeet(lines[i].pts, lines[j].pts)
				if si then
					local d = geom.dist(c, x)
					local a = d > 1e-6 and geom.angle(x[1] - c[1], x[2] - c[2]) or lines[i].angle
					local tail = geom.rayToSquare(x, a, c, R, ang)
					cutAt(lines[i], si, x, tail)
					cutAt(lines[j], sj, x, tail)
					log[#log + 1] = { line = i, with = j, at = { x[1], x[2] }, why = "circle" }
					found = true
					break
				end
			end
			if found then break end
		end
		if not found then return true end
	end
	-- still crossing: the lines involved become plain rays from the centre
	for i = 1, #lines - 1 do
		for j = i + 1, #lines do
			if firstMeet(lines[i].pts, lines[j].pts) then
				if lines[i].why ~= "ray" then rayLine(lines[i], c, R, ang) end
				if lines[j].why ~= "ray" then rayLine(lines[j], c, R, ang) end
				log[#log + 1] = { line = i, with = j, why = "ray" }
			end
		end
	end
	return false
end

local function pushPt(poly, p)
	local last = poly[#poly]
	if not last or not geom.same(last, p) then poly[#poly + 1] = { p[1], p[2] } end
end

-- the parcel between line a and the next line b counter-clockwise, closed
-- along the square's corners (a square loses nothing to chords, unlike
-- the circle's arc did, so the parts sum to (2R)^2 exactly)
local function parcel(a, b, c, R, ang)
	local pa, pb = a.pts, b.pts
	-- shared tail (after a crossing or a merge): close at its start
	local s = 0
	while s < #pa - 1 and s < #pb - 1 and geom.same(pa[#pa - s], pb[#pb - s]) do s = s + 1 end
	local poly = {}
	if s >= 1 then
		for k = 1, #pa - s + 1 do pushPt(poly, pa[k]) end
		for k = #pb - s, 2, -1 do pushPt(poly, pb[k]) end
	else
		for k = 1, #pa do pushPt(poly, pa[k]) end
		for _, q in ipairs(geom.squareCorners(c, R, ang, pa[#pa], pb[#pb])) do pushPt(poly, q) end
		for k = #pb, 2, -1 do pushPt(poly, pb[k]) end
	end
	if #poly > 1 and geom.same(poly[1], poly[#poly]) then poly[#poly] = nil end
	return poly
end

local function buildParcels(lines, c, R, ang)
	local parcels = {}
	for k = 1, #lines do
		parcels[k] = { poly = parcel(lines[k], lines[k % #lines + 1], c, R, ang), lines = { k, k % #lines + 1 } }
	end
	return parcels
end

local function simple(poly)
	if #poly < 3 or geom.selfIntersects(poly) then return false end
	if geom.area(poly) <= 0 then return false end
	for i = 1, #poly do
		for j = i + 1, #poly do
			if geom.same(poly[i], poly[j]) then return false end
		end
	end
	return true
end

-- every parcel a simple counter-clockwise polygon, and together exactly
-- the square
local function parcelsOk(parcels, R)
	local sum = 0
	for _, p in ipairs(parcels) do
		if not simple(p.poly) then return false end
		sum = sum + geom.area(p.poly)
	end
	local full = 4 * R * R
	return math.abs(sum - full) <= 1e-6 * full
end

-- the square's turn: the street out of the centre whose first edge is the
-- longest (ties: the smaller edge id). The first edge, not the street
-- followed on: that is what the player can point at, and tracing on would
-- disagree with the lines split follows. Returns the
-- angle (0 with no usable street), the edge id and its length.
function split.orientation(net, centerId)
	local node = type(net) == "table" and centerId ~= nil and net[centerId] or nil
	local best, bestLen
	for _, e in ipairs(streets(node)) do
		local len = 0
		for i = 2, #e.pts do len = len + geom.dist(e.pts[i - 1], e.pts[i]) end
		if not best or len > bestLen + 1e-9 or (math.abs(len - bestLen) <= 1e-9 and idLess(e.id, best.id)) then
			best, bestLen = e, len
		end
	end
	if not best then return 0, nil, 0 end
	return best.angle, best.id, bestLen
end

-- the position of each point of a in b (nil where b has no such point)
local function common(a, b)
	local at = {}
	for i = 1, #a do
		for j = 1, #b do
			if geom.same(a[i], b[j]) then at[i] = j break end
		end
	end
	return at
end

local function straightThrough(p, q, r)
	local ax, ay = q[1] - p[1], q[2] - p[2]
	local bx, by = r[1] - q[1], r[2] - q[2]
	local la, lb = math.sqrt(ax * ax + ay * ay), math.sqrt(bx * bx + by * by)
	if la <= 1e-9 or lb <= 1e-9 then return true end
	return math.abs(ax * by - ay * bx) <= 1e-9 * la * lb and ax * bx + ay * by > 0
end

-- split.mergeParcels(a, b) -> poly | nil, why
-- Join two neighbouring parcels (counter-clockwise polygons, or parcels
-- {poly =}) into one polygon by taking out the line they share: the run of
-- points a has in order and b has the other way round (from the centre
-- out to the square, or only to the start of a shared tail, where the
-- parcel closed). The two ends of the run stay unless the boundary runs
-- straight through them. why: bad_input (not a polygon), no_shared_line
-- (no point in common), not_adjacent (only one, like the centre between
-- two opposite parcels), merge_failed (the result crosses itself, or its
-- area is not the sum).
function split.mergeParcels(a, b)
	a = type(a) == "table" and (a.poly or a) or nil
	b = type(b) == "table" and (b.poly or b) or nil
	if not geom.validPoly(a) or not geom.validPoly(b) then return nil, "bad_input" end
	local na, nb = #a, #b
	local at = common(a, b)
	local shared = 0
	for i = 1, na do if at[i] then shared = shared + 1 end end
	if shared == 0 then return nil, "no_shared_line" end
	if shared == 1 then return nil, "not_adjacent" end
	-- every point shared may still be fine (a triangle cut off by a
	-- crossing keeps only its edge along the other line); the same
	-- polygon twice is not
	if shared >= na and shared >= nb then return nil, "merge_failed" end
	-- the longest run along a whose places in b step backwards by one
	local bestI, bestM = nil, 0
	for i = 1, na do
		local prev = (i - 2) % na + 1
		local startsRun = at[i] and not (at[prev] and (at[prev] - 2) % nb + 1 == at[i])
		if startsRun then
			local m, k = 1, i
			while m < na do
				local nx = k % na + 1
				if at[nx] and (at[k] - 2) % nb + 1 == at[nx] then
					m, k = m + 1, nx
				else
					break
				end
			end
			if m > bestM then bestI, bestM = i, m end
		end
	end
	if not bestI or bestM < 2 then return nil, "not_adjacent" end
	local iLast = (bestI + bestM - 2) % na + 1
	local j1, jm = at[bestI], at[iLast]
	local out = { a[bestI] }
	local j = j1 % nb + 1
	while j ~= jm do
		out[#out + 1] = b[j]
		j = j % nb + 1
	end
	out[#out + 1] = a[iLast]
	local i = iLast % na + 1
	while i ~= bestI do
		out[#out + 1] = a[i]
		i = i % na + 1
	end
	-- the run's two ends: drop them where the outline goes straight on
	-- (the outer end usually sits on a side of the square)
	local n = #out
	-- out holds a's run start, b's own points, a's run end, a's own points
	local ends = { [1] = true, [2 + nb - bestM] = true }
	local poly = {}
	for k = 1, n do
		local keep = true
		if ends[k] and n - 1 >= 3 then
			keep = not straightThrough(out[(k - 2) % n + 1], out[k], out[k % n + 1])
		end
		if keep then poly[#poly + 1] = { out[k][1], out[k][2] } end
	end
	if not simple(poly) then return nil, "merge_failed" end
	local want = geom.area(a) + geom.area(b)
	if want <= 0 or math.abs(geom.area(poly) - want) > 1e-6 * want then return nil, "merge_failed" end
	return poly
end

-- split.split(net, centerId, R, angle) ->
--   { ok = true, center = {x, y}, radius, angle, lines = {...}, parcels = {...}, trace = {...} }
-- The area is the square of half-side R turned by angle (radians; nil =
-- split.orientation, the longest first street).
--   or { ok = false, why = "bad_input|bad_radius|no_node|not_junction|degenerate" }
-- lines[k] = { pts, why = follow|extend_t|straight_cut|merge|circle|ray,
--              edges = {edge ids followed}, angle = start angle }, in the
-- order of their start angle from east counter-clockwise; parcels[k] lies
-- between lines[k] and lines[k + 1].
function split.split(net, centerId, R, angle)
	if type(net) ~= "table" then return { ok = false, why = "bad_input" } end
	if R == nil then R = split.DEFAULT_RADIUS end
	if not finite(R) or R <= 0 then return { ok = false, why = "bad_radius" } end
	local node = centerId ~= nil and net[centerId] or nil
	if type(node) ~= "table" or not validPt(node.pos) then return { ok = false, why = "no_node" } end
	local c = { node.pos[1], node.pos[2] }
	local out = streets(node)
	if #out <= 2 then return { ok = false, why = "not_junction", count = #out } end
	local ang = angle
	if ang == nil then ang = split.orientation(net, centerId) end
	if not finite(ang) then return { ok = false, why = "bad_input" } end

	local log = {}
	local starts
	local extendAngle
	if #out == 3 then
		-- the straightest pair goes on through; the third street's
		-- opposite is extended from the centre
		local bestK, bestD
		for k = 1, 3 do
			local p, q = out[k % 3 + 1], out[(k + 1) % 3 + 1]
			local d = math.abs(math.pi - geom.angDiff(p.angle, q.angle))
			if not bestK or d < bestD - 1e-12 then bestK, bestD = k, d end
		end
		starts = out
		extendAngle = (out[bestK].angle + math.pi) % TAU
		log[#log + 1] = { why = "extend_t", stem = out[bestK].id, angle = math.deg(extendAngle) }
	elseif #out == 4 then
		starts = out
	else
		local score
		starts, score = choose4(out)
		local ids = sortedIds(starts)
		log[#log + 1] = { why = "choose4", edges = ids, score = score, of = #out }
	end

	local lines = {}
	local order = {}
	for _, e in ipairs(starts) do order[#order + 1] = e end
	if extendAngle then order[#order + 1] = { angle = extendAngle, extension = true } end
	table.sort(order, function(a, b)
		if a.angle ~= b.angle then return a.angle < b.angle end
		return a.extension == nil and b.extension ~= nil
	end)
	for k, e in ipairs(order) do
		if e.extension then
			lines[k] = { pts = { c, geom.rayToSquare(c, e.angle, c, R, ang) }, edges = {}, nodes = {},
				angle = e.angle, why = "extend_t" }
		else
			lines[k] = trace(net, centerId, c, R, ang, e, k, log)
		end
	end

	merge(lines, log)
	resolveCrossings(lines, c, R, ang, log)
	local parcels = buildParcels(lines, c, R, ang)
	if not parcelsOk(parcels, R) then
		-- the last resort: plain rays never cross. They can still coincide
		-- (two streets leaving at the same angle), so check once more
		for _, l in ipairs(lines) do rayLine(l, c, R, ang) end
		log[#log + 1] = { why = "fallback_rays" }
		parcels = buildParcels(lines, c, R, ang)
		if not parcelsOk(parcels, R) then return { ok = false, why = "degenerate", trace = log } end
	end
	for _, l in ipairs(lines) do l.nodes = nil end
	return { ok = true, center = c, radius = R, angle = ang, lines = lines, parcels = parcels, trace = log }
end

return split
