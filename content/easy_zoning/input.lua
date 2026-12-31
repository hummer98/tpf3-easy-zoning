-- Checks on what the player types or clicks:
-- the radius box, the two corners of an N zone, and the point edits of
-- every zone (grab, move, add, delete, snap). Pure Lua, so the refusals
-- are tested without the game.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"
local split = require "hummer_easy_zoning::/easy_zoning/split.lua"

local input = {}

input.RADIUS_DEFAULT, input.RADIUS_MIN, input.RADIUS_MAX, input.RADIUS_STEP = 300, 100, 2000, 50
input.RECT_MIN = 10

-- the radius in 50 m steps (half up) within 100-2000; anything unreadable
-- gives the default
function input.radius(v)
	if type(v) == "string" then v = tonumber(v) end
	if type(v) ~= "number" or v ~= v then return input.RADIUS_DEFAULT end
	local r = math.floor(v / input.RADIUS_STEP + 0.5) * input.RADIUS_STEP
	if r < input.RADIUS_MIN then r = input.RADIUS_MIN end
	if r > input.RADIUS_MAX then r = input.RADIUS_MAX end
	return r
end

local function field(p, k) return p[k] end

-- one pcall per form: a game vector may throw on p[1] and still have p.x
local function read(p, i, k)
	local ok, v = pcall(field, p, i)
	if ok and v ~= nil then return v end
	ok, v = pcall(field, p, k)
	if ok then return v end
	return nil
end

-- {x, y}, {x =, y =} or a game vector; nil if not readable
local function point(p)
	local t = type(p)
	if t ~= "table" and t ~= "userdata" then return nil end
	local x, y = read(p, 1, "x"), read(p, 2, "y")
	if not geom.finite(x) or not geom.finite(y) then return nil end
	return x, y
end

-- the N zone from two corners: axis-aligned (the user's choice,
-- 2026-12-18: two clicks on a diagonal), whichever corner comes first.
-- Returns { x0, y0, x1, y1, w, h, poly (counter-clockwise) } or nil, why.
-- min: the shortest side, RECT_MIN when left out.
function input.rect(p1, p2, min)
	min = min or input.RECT_MIN
	local ax, ay = point(p1)
	local bx, by = point(p2)
	if not ax or not bx then return nil, "bad_point" end
	local x0, x1 = math.min(ax, bx), math.max(ax, bx)
	local y0, y1 = math.min(ay, by), math.max(ay, by)
	local w, h = x1 - x0, y1 - y0
	if w < min or h < min then return nil, "too_small" end
	return {
		x0 = x0, y0 = y0, x1 = x1, y1 = y1, w = w, h = h,
		poly = { { x0, y0 }, { x1, y0 }, { x1, y1 }, { x0, y1 } },
	}
end

-- A rectangle drawn on the screen is turned by the camera (the user,
-- 2026-12-22: the camera's angle, not the map's axes). angle is the turn
-- of the rectangle's first side from the map's x axis, radians; the
-- controller works it out from the camera (controller.rectAngle).
-- The two sides of the drag p1 -> p2 along the turned axes, du and dv,
-- with the axes u and v; nil when a point or the angle is not readable.
function input.rectSides(p1, p2, angle)
	local ax, ay = point(p1)
	local bx, by = point(p2)
	if not ax or not bx or not geom.finite(angle) then return nil end
	local ux, uy = math.cos(angle), math.sin(angle)
	local dx, dy = bx - ax, by - ay
	return dx * ux + dy * uy, -dx * uy + dy * ux, { ux, uy }, { -uy, ux }
end

-- The rectangle of a drag turned by angle: { poly (counter-clockwise, p1
-- and p2 on it), w, h } or nil, why. min is the shortest side (RECT_MIN
-- when left out). Angle 0, or one not readable, is input.rect: the
-- axis-aligned rectangle as before.
function input.rectAt(p1, p2, angle, min)
	min = min or input.RECT_MIN
	if not geom.finite(angle) or angle == 0 then return input.rect(p1, p2, min) end
	local du, dv, u, v = input.rectSides(p1, p2, angle)
	if not du then return nil, "bad_point" end
	if math.abs(du) < min or math.abs(dv) < min then return nil, "too_small" end
	local ax, ay = point(p1)
	local bx, by = point(p2)
	local poly = { { ax, ay }, { ax + du * u[1], ay + du * u[2] }, { bx, by }, { ax + dv * v[1], ay + dv * v[2] } }
	-- a drag left or down the turned axes goes round the other way
	if du * dv < 0 then poly = { poly[1], poly[4], poly[3], poly[2] } end
	return { poly = poly, w = math.abs(du), h = math.abs(dv) }
end

-- Grabbing the points of a zone (the user's corrections, 2026-12-18: an N
-- zone is drawn by its diagonal once, then every zone, auto or N, is fine
-- tuned by dragging its points one at a time). The grab reach is a screen
-- distance, so it feels the same at every camera height; the GUI turns it
-- into metres by reading the world points under the cursor and under a
-- point GRAB_PX to its right.
input.GRAB_PX = 24
-- metres used when the world under the second screen point cannot be read
-- (off the map, sky)
input.GRAB_FALLBACK_M = 20
-- the same on the screen (input.pickPx): how near the mouse has to come to a
-- point, and what is left of that where the points stand close together
input.SNAP_PX = 36
input.SNAP_MIN_PX = 12
-- points of different parcels closer than this are one point (the parcels
-- of an auto zone share the split lines' points and the centre)
input.SHARE_EPS = 1e-3
-- how far a released point is pulled to a junction or a street (the same
-- reach as Smart Zoning)
input.SNAP_M = 35

-- the grab reach in metres from the two world points the GUI read
function input.grabMetres(a, b)
	local ax, ay = point(a)
	local bx, by = point(b)
	if not ax or not bx then return input.GRAB_FALLBACK_M end
	local d = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
	if d <= 0 then return input.GRAB_FALLBACK_M end
	return d
end

-- The point of poly nearest to p within reach metres: its index and
-- distance, or nil. Ties go to the lower index, so a click picks the same
-- point every time.
function input.pick(poly, p, reach)
	local x, y = point(p)
	if not x or type(poly) ~= "table" or not geom.finite(reach) or reach <= 0 then return nil end
	local best, bestD
	for i = 1, #poly do
		local qx, qy = point(poly[i])
		if qx then
			local d = math.sqrt((qx - x) ^ 2 + (qy - y) ^ 2)
			if d <= reach and (not bestD or d < bestD) then best, bestD = i, d end
		end
	end
	return best, bestD
end

-- The point the mouse at x, y takes on the screen: its index and distance
-- in pixels, or nil. px[i] is the place of point i there, false when it
-- is not seen. A third of the way to the nearest other point is the most a
-- point takes: the edge between two and the inside of a small zone stay
-- free for their own clicks. Ties go to the lower index, as pick.
function input.pickPx(px, x, y)
	if type(px) ~= "table" or not geom.finite(x) or not geom.finite(y) then return nil end
	local function nearest(ax, ay, skip)
		local best, bestD
		for i = 1, #px do
			local qx, qy = point(px[i])
			if qx and i ~= skip then
				local d = math.sqrt((qx - ax) ^ 2 + (qy - ay) ^ 2)
				if not bestD or d < bestD then best, bestD = i, d end
			end
		end
		return best, bestD
	end
	local i, d = nearest(x, y)
	if not i then return nil end
	local _, gap = nearest(px[i][1], px[i][2], i)
	local r = math.max(input.SNAP_MIN_PX, math.min(input.SNAP_PX, (gap or math.huge) / 3))
	if d > r then return nil end
	return i, d
end

-- The points of a zone's polygons (an auto zone's parcels, or { N's poly }),
-- each place once: { { x, y, refs = { { k, j } } } } where refs are the
-- parcel and vertex numbers at that place. The order is the first
-- appearance (parcel 1 vertex 1 first), so the numbers stay the same as
-- long as no two places are merged (move refuses that).
function input.points(polys)
	local out = {}
	if type(polys) ~= "table" then return out end
	for k = 1, #polys do
		local poly = polys[k]
		if type(poly) == "table" then
			for j = 1, #poly do
				local x, y = point(poly[j])
				if x then
					local found
					for _, q in ipairs(out) do
						if math.abs(q[1] - x) <= input.SHARE_EPS and math.abs(q[2] - y) <= input.SHARE_EPS then
							found = q
							break
						end
					end
					if not found then
						found = { x, y, refs = {} }
						out[#out + 1] = found
					end
					found.refs[#found.refs + 1] = { k, j }
				end
			end
		end
	end
	return out
end

-- Edges that are not neighbours touch or cross (ends included: a point
-- dropped on another edge is refused too), or two points are the same.
-- geom.selfIntersects leaves touching out, which split's polygons need.
local function crosses(poly)
	local n = #poly
	for i = 1, n do
		for j = i + 1, n do
			if geom.same(poly[i], poly[j], 1e-6) then return true end
		end
	end
	for i = 1, n do
		for j = i + 2, n do
			if not (i == 1 and j == n) then
				if geom.segCross(poly[i], poly[i % n + 1], poly[j], poly[j % n + 1], true) then return true end
			end
		end
	end
	return false
end

-- why a moved polygon is refused, or nil. A polygon that already touched
-- itself before the move (split may make one) is held to the looser test,
-- so it can still be moved.
local function refusal(old, new)
	local bad
	if crosses(old) then bad = geom.selfIntersects(new) else bad = crosses(new) end
	if bad then return "self_intersect" end
	if math.abs(geom.area(new)) < input.RECT_MIN * input.RECT_MIN then return "too_small" end
	return nil
end

-- A zone drawn by hand: the points as {x, y}, or
-- nil, why. DRAWN_MAX is the bound zones moved from other mods already
-- have (migrate.MAX_POINTS), so a drawn zone is no heavier for the watch
-- and the window than a moved one. Checked in this order: too_few,
-- too_many, bad_point, self_intersect, too_small.
input.DRAWN_MAX = 64

function input.drawnPoly(pts)
	if type(pts) ~= "table" or #pts < 3 then return nil, "too_few" end
	if #pts > input.DRAWN_MAX then return nil, "too_many" end
	local poly = {}
	for i = 1, #pts do
		local x, y = point(pts[i])
		if not x then return nil, "bad_point" end
		poly[i] = { x, y }
	end
	if crosses(poly) then return nil, "self_intersect" end
	if math.abs(geom.area(poly)) < input.RECT_MIN * input.RECT_MIN then return nil, "too_small" end
	return poly
end

-- The draft of a polygon closed by a double click: its second click adds a
-- point on top of the first one's, which crosses would refuse as two
-- points the same, so the last point within reachM of the one before is
-- dropped. A copy; unreadable points are kept for drawnPoly to refuse.
function input.closeDraft(pts, reachM)
	local out = {}
	if type(pts) ~= "table" then return out end
	for i = 1, #pts do out[i] = pts[i] end
	local n = #out
	if n >= 2 and type(reachM) == "number" then
		local ax, ay = point(out[n - 1])
		local bx, by = point(out[n])
		if ax and bx and (ax - bx) ^ 2 + (ay - by) ^ 2 <= reachM * reachM then out[n] = nil end
	end
	return out
end

-- distance from (x, y) to the nearest edge of poly
local function edgeDist(x, y, poly)
	local best = math.huge
	local n = #poly
	for j = 1, n do
		local a, b = poly[j], poly[j % n + 1]
		local dx, dy = b[1] - a[1], b[2] - a[2]
		local len2 = dx * dx + dy * dy
		local t = 0
		if len2 > 0 then t = math.max(0, math.min(1, ((x - a[1]) * dx + (y - a[2]) * dy) / len2)) end
		local d = math.sqrt((a[1] + t * dx - x) ^ 2 + (a[2] + t * dy - y) ^ 2)
		if d < best then best = d end
	end
	return best
end

-- a point or edge middle of a lies inside b, away from b's edges (the
-- parcels of a zone share their edges and points, so a point on b's
-- edge is not inside it)
local function reaches(a, b)
	local n = #a
	for j = 1, n do
		local p, q = a[j], a[j % n + 1]
		local m = { (p[1] + q[1]) / 2, (p[2] + q[2]) / 2 }
		for _, v in ipairs({ p, m }) do
			if edgeDist(v[1], v[2], b) > input.SHARE_EPS and geom.pointInPolygon(v[1], v[2], b) then return true end
		end
	end
	return false
end

-- Two parcels cover some of the same ground: their edges cross (inside
-- both edges; a shared point or a shared piece of edge is not a
-- crossing), or a point or edge middle of one lies inside the other
-- (the reviewer, 2026-12-18: a moved or added point could push one
-- parcel into its neighbour, and both would then claim the same lots).
local function overlaps(a, b)
	local n, m = #a, #b
	for i = 1, n do
		for j = 1, m do
			if geom.segCross(a[i], a[i % n + 1], b[j], b[j % m + 1]) then return true end
		end
	end
	return reaches(a, b) or reaches(b, a)
end

-- the first changed parcel that now overlaps another parcel of the zone,
-- or nil. A pair that already overlapped before the edit (split may give
-- a sliver) is let be, so the zone can still be edited.
local function overlapRefusal(old, new, changed)
	local isChanged = {}
	for _, k in ipairs(changed) do isChanged[k] = true end
	for _, k in ipairs(changed) do
		for m = 1, #new do
			if m ~= k and not (isChanged[m] and m < k) then
				if overlaps(new[k], new[m]) and not overlaps(old[k], old[m]) then return k end
			end
		end
	end
	return nil
end

local function copyPoly(poly)
	local out = {}
	for k = 1, #poly do out[k] = { poly[k][1], poly[k][2] } end
	return out
end

-- The polygon after moving point i to p, as a new table ({x, y} points),
-- or nil, why: "bad_poly" | "bad_index" | "bad_point" | "self_intersect" |
-- "too_small" (under 10 m x 10 m of area). The caller keeps the old
-- polygon when refused, which puts the point back.
function input.movePoint(poly, i, p)
	if not geom.validPoly(poly) then return nil, "bad_poly" end
	i = tonumber(i)
	if not i or i ~= math.floor(i) or i < 1 or i > #poly then return nil, "bad_index" end
	local x, y = point(p)
	if not x then return nil, "bad_point" end
	local out = copyPoly(poly)
	out[i] = { x, y }
	local why = refusal(poly, out)
	if why then return nil, why end
	return out
end

-- "bad_poly"[, parcel] when a polygon is not a polygon
local function checkAll(polys)
	if type(polys) ~= "table" or #polys == 0 then return "bad_poly" end
	for k = 1, #polys do
		if not geom.validPoly(polys[k]) then return "bad_poly", k end
	end
	return nil
end

-- p is on a place of the zone other than skip
local function onPlace(pts, x, y, skip)
	for k, q in ipairs(pts) do
		if k ~= skip and math.abs(q[1] - x) <= input.SHARE_EPS and math.abs(q[2] - y) <= input.SHARE_EPS then return true end
	end
	return false
end

-- Moves place i of input.points(polys) to p in every polygon that has it
-- (the parcels on both sides of a split line move together, so no gap
-- opens). Each changed polygon gets movePoint's checks. Returns the new
-- polygons (all of them, unchanged ones copied) and the changed parcel
-- numbers, or nil, why[, parcel]: why as movePoint's, "on_point" (p is
-- on another place of the zone, which would merge the two) or "overlap"
-- (a changed parcel now covers part of another parcel of the zone).
function input.movePoints(polys, i, p)
	local bad, badK = checkAll(polys)
	if bad then return nil, bad, badK end
	local pts = input.points(polys)
	i = tonumber(i)
	if not i or i ~= math.floor(i) or i < 1 or i > #pts then return nil, "bad_index" end
	local x, y = point(p)
	if not x then return nil, "bad_point" end
	if onPlace(pts, x, y, i) then return nil, "on_point" end
	local out, changed = {}, {}
	for k = 1, #polys do out[k] = copyPoly(polys[k]) end
	for _, r in ipairs(pts[i].refs) do
		local k, j = r[1], r[2]
		out[k][j] = { x, y }
		if changed[#changed] ~= k then changed[#changed + 1] = k end
	end
	for _, k in ipairs(changed) do
		local why = refusal(polys[k], out[k])
		if why then return nil, why, k end
	end
	local k = overlapRefusal(polys, out, changed)
	if k then return nil, "overlap", k end
	return out, changed
end

-- the place numbers (input.points) of every vertex: at[k][j] = place
local function placeMap(pts)
	local at = {}
	for n, q in ipairs(pts) do
		for _, r in ipairs(q.refs) do
			at[r[1]] = at[r[1]] or {}
			at[r[1]][r[2]] = n
		end
	end
	return at
end

-- the place after place i along its first polygon: the edge the e2e
-- command addPoint {id, i, p} means ("between point i and the next")
function input.nextPlace(polys, i)
	if checkAll(polys) then return nil end
	local pts = input.points(polys)
	i = tonumber(i)
	if not i or not pts[i] then return nil end
	local r = pts[i].refs[1]
	local at = placeMap(pts)
	local poly = polys[r[1]]
	return at[r[1]][r[2] % #poly + 1]
end

-- The edge of a zone nearest to p within reach metres: the places a, b
-- at its ends, the distance and the nearest place on it (x, y), or nil.
-- The GUI measures so only where the screen cannot be read
-- (input.pickEdgePx is its own way).
function input.pickEdge(polys, p, reach)
	local x, y = point(p)
	if not x or checkAll(polys) or not geom.finite(reach) or reach <= 0 then return nil end
	local pts = input.points(polys)
	local at = placeMap(pts)
	local bestA, bestB, bestD, bestX, bestY
	for k = 1, #polys do
		local poly = polys[k]
		for j = 1, #poly do
			local j2 = j % #poly + 1
			local dx, dy = poly[j2][1] - poly[j][1], poly[j2][2] - poly[j][2]
			local len2 = dx * dx + dy * dy
			local t = 0
			if len2 > 0 then t = math.max(0, math.min(1, ((x - poly[j][1]) * dx + (y - poly[j][2]) * dy) / len2)) end
			local qx, qy = poly[j][1] + t * dx, poly[j][2] + t * dy
			local d = math.sqrt((qx - x) ^ 2 + (qy - y) ^ 2)
			if d <= reach and (not bestD or d < bestD) then
				bestA, bestB, bestD, bestX, bestY = at[k][j], at[k][j2], d, qx, qy
			end
		end
	end
	return bestA, bestB, bestD, bestX, bestY
end

-- Adds p on the edge between places a and b in every polygon that has
-- that edge (the user, 2026-12-18: points can be added and deleted; an
-- edge shared by two parcels gets the point in both, so no gap opens).
-- b may be nil: the place after a (input.nextPlace). Returns the new
-- polygons and the changed parcel numbers, or nil, why[, parcel]: why =
-- "bad_poly" | "bad_index" | "bad_point" | "bad_edge" (a and b are not
-- the ends of one edge) | "on_point" | "self_intersect" | "too_small" |
-- "overlap".
function input.insertPoint(polys, a, b, p)
	local why, bad = checkAll(polys)
	if why then return nil, why, bad end
	local pts = input.points(polys)
	a = tonumber(a)
	if b == nil and a then b = input.nextPlace(polys, a) end
	b = tonumber(b)
	if not a or not b or not pts[a] or not pts[b] or a == b then return nil, "bad_index" end
	local x, y = point(p)
	if not x then return nil, "bad_point" end
	if onPlace(pts, x, y) then return nil, "on_point" end
	local at = placeMap(pts)
	local out, changed = {}, {}
	for k = 1, #polys do
		local poly = polys[k]
		local n = #poly
		local o = copyPoly(poly)
		-- from the end, so an insert does not move the vertices still to look at
		for j = n, 1, -1 do
			local j2 = j % n + 1
			local u, v = at[k][j], at[k][j2]
			if (u == a and v == b) or (u == b and v == a) then
				table.insert(o, j + 1, { x, y })
				if changed[#changed] ~= k then changed[#changed + 1] = k end
			end
		end
		out[k] = o
	end
	if #changed == 0 then return nil, "bad_edge" end
	for _, k in ipairs(changed) do
		local w = refusal(polys[k], out[k])
		if w then return nil, w, k end
	end
	local k = overlapRefusal(polys, out, changed)
	if k then return nil, "overlap", k end
	return out, changed
end

-- The place number (input.points) of the point input.insertPoint(polys,
-- a, b, p) adds, whatever p is: it goes in after vertex j of the first
-- polygon k with the edge, so it comes after the places seen up to there.
-- The GUI grabs it before the game has snapped p (a snapped point lands
-- elsewhere on the map, not elsewhere in the numbering). b may be nil as
-- in insertPoint. nil when a and b are not the ends of an edge.
function input.insertedPlace(polys, a, b)
	if checkAll(polys) then return nil end
	local pts = input.points(polys)
	a = tonumber(a)
	if b == nil and a then b = input.nextPlace(polys, a) end
	b = tonumber(b)
	if not a or not b or not pts[a] or not pts[b] or a == b then return nil end
	local at = placeMap(pts)
	local seen, count = {}, 0
	for k = 1, #polys do
		local n = #polys[k]
		for j = 1, n do
			local u, v = at[k][j], at[k][j % n + 1]
			if not seen[u] then seen[u], count = true, count + 1 end
			if (u == a and v == b) or (u == b and v == a) then return count + 1 end
		end
	end
	return nil
end

-- Takes place i out of every polygon that has it. Returns the new
-- polygons and the changed parcel numbers, or nil, why[, parcel]: why =
-- "bad_poly" | "bad_index" | "shared_center" (the place is in 3 or more
-- parcels, like an auto zone's centre: taking it out of all of them
-- leaves a hole in the middle, and filling it would mean choosing whose
-- ground it becomes: refused rather than filled) |
-- "too_few" (a polygon would keep under 3 points) | "self_intersect" |
-- "too_small" | "overlap".
function input.deletePoint(polys, i)
	local why, bad = checkAll(polys)
	if why then return nil, why, bad end
	local pts = input.points(polys)
	i = tonumber(i)
	if not i or i ~= math.floor(i) or not pts[i] then return nil, "bad_index" end
	local parcels, nParcels = {}, 0
	for _, r in ipairs(pts[i].refs) do
		if not parcels[r[1]] then parcels[r[1]], nParcels = true, nParcels + 1 end
	end
	if nParcels >= 3 then return nil, "shared_center" end
	local at = placeMap(pts)
	local out, changed = {}, {}
	for k = 1, #polys do
		local o = {}
		for j = 1, #polys[k] do
			if at[k][j] ~= i then o[#o + 1] = { polys[k][j][1], polys[k][j][2] } end
		end
		if #o < #polys[k] then
			if #o < 3 then return nil, "too_few", k end
			changed[#changed + 1] = k
		end
		out[k] = o
	end
	for _, k in ipairs(changed) do
		local w = refusal(polys[k], out[k])
		if w then return nil, w, k end
	end
	local k = overlapRefusal(polys, out, changed)
	if k then return nil, "overlap", k end
	return out, changed
end

-- nearest point to (x, y) on segment a-b and its distance
local function onSegment(x, y, a, b)
	local dx, dy = b[1] - a[1], b[2] - a[2]
	local len2 = dx * dx + dy * dy
	local t = 0
	if len2 > 0 then
		t = ((x - a[1]) * dx + (y - a[2]) * dy) / len2
		if t < 0 then t = 0 elseif t > 1 then t = 1 end
	end
	local qx, qy = a[1] + t * dx, a[2] + t * dy
	return qx, qy, math.sqrt((qx - x) ^ 2 + (qy - y) ^ 2)
end

------------------------------------------------------------------------
-- the edges on the screen
--
-- view is how the caller sees the map: ground(x, y) = the place with the
-- height it is drawn at, depth(place) = how far in front of the camera,
-- pixel(place) = its pixel or nil, w and h = the window's size (nil when
-- not known). An edge follows the ground, so its line on the screen bends
-- with it: it is measured in two steps, a rough one kept while the camera
-- stands (edgePlan) and a fine one near the mouse (pickEdgePx).
------------------------------------------------------------------------

input.EDGE_STATIONS = 16   -- the places an edge is measured at, at most
input.EDGE_BUMP = 0.5      -- the height the ground may rise between two of them, per metre between
input.EDGE_SPARE_PX = 2    -- world2Screen gives whole pixels
local NEAR_M = 1           -- nearer the camera than this a pixel means nothing

-- the edges of a zone, one shared by two parcels once: { a, b, p1, p2 },
-- a and b the place numbers (input.points)
function input.edges(polys)
	if checkAll(polys) then return {} end
	local at = placeMap(input.points(polys))
	local out, seen = {}, {}
	for k, poly in ipairs(polys) do
		for j = 1, #poly do
			local j2 = j % #poly + 1
			local a, b = at[k][j], at[k][j2]
			local key = math.min(a, b) .. "|" .. math.max(a, b)
			if a ~= b and not seen[key] then
				seen[key] = true
				out[#out + 1] = { a = a, b = b, p1 = poly[j], p2 = poly[j2] }
			end
		end
	end
	return out
end

-- the part of a convex polygon where f >= 0; its corners are lists of
-- numbers that change evenly along a side
local function clip(poly, f)
	local out = {}
	for i = 1, #poly do
		local u, v = poly[i], poly[i % #poly + 1]
		local fu, fv = f(u), f(v)
		if fu >= 0 then out[#out + 1] = u end
		if (fu >= 0) ~= (fv >= 0) then
			local s, q = fu / (fu - fv), {}
			for n = 1, #u do q[n] = u[n] + s * (v[n] - u[n]) end
			out[#out + 1] = q
		end
	end
	return out
end

-- the place at t (0..1) along an edge; the ends exactly, so a point added
-- there is told to be on the zone's own
local function along(e, t)
	if t <= 0 then return e.p1[1], e.p1[2] elseif t >= 1 then return e.p2[1], e.p2[2] end
	return e.p1[1] + t * (e.p2[1] - e.p1[1]), e.p1[2] + t * (e.p2[2] - e.p1[2])
end

-- The part t0..t1 of an edge the window can show while its ground lies
-- between zlo and zhi, nil when none. The upright strip between the two
-- heights is cut at the camera and at the window's sides before anything
-- is divided by the depth, so a place behind the camera never counts.
local function lineSpan(e, view, zlo, zhi, t0, t1)
	local strip = {}
	for i, c in ipairs({ { t0, zlo }, { t1, zlo }, { t1, zhi }, { t0, zhi } }) do
		local x, y = along(e, c[1])
		strip[i] = { c[1], x, y, c[2], view.depth({ x, y, c[2] }) }
	end
	strip = clip(strip, function(v) return v[5] - NEAR_M end)
	if view.w and view.h then
		local flat = {}
		for _, v in ipairs(strip) do
			local q = view.pixel({ v[2], v[3], v[4] })
			-- no pixel for a corner: the strip stays as it is
			if not q then flat = nil; break end
			flat[#flat + 1] = { v[1], q[1] * v[5], q[2] * v[5], v[5] }
		end
		if flat then
			strip = clip(flat, function(v) return v[2] end)
			strip = clip(strip, function(v) return v[3] end)
			strip = clip(strip, function(v) return view.w * v[4] - v[2] end)
			strip = clip(strip, function(v) return view.h * v[4] - v[3] end)
		end
	end
	local lo, hi
	for _, v in ipairs(strip) do
		lo = math.min(lo or v[1], v[1])
		hi = math.max(hi or v[1], v[1])
	end
	if not lo or hi <= lo then return nil end
	return lo, hi
end

-- a place on the edge as the screen shows it: { t, x, y, z, px }, px nil
-- when it is behind the camera or has no pixel
local function station(e, t, view)
	local x, y = along(e, t)
	local g = view.ground(x, y)
	local s = { t = t, x = x, y = y, z = g and g[3] }
	if g and geom.finite(g[3]) and view.depth(g) >= NEAR_M then s.px = view.pixel(g) or nil end
	return s
end

-- The rough step: every edge at up to EDGE_STATIONS places of the part
-- the window shows. Good while the camera, the zone and the water stay.
function input.edgePlan(polys, view)
	local plan = {}
	local n = input.EDGE_STATIONS
	for _, e in ipairs(input.edges(polys)) do
		local len = math.sqrt((e.p2[1] - e.p1[1]) ^ 2 + (e.p2[2] - e.p1[2]) ^ 2)
		local t0, t1, list, gap = 0, 1, nil, nil
		-- the heights of the whole edge say which part shows; on that part
		-- the places lie closer and say it better (a long edge zoomed in)
		for _ = 1, 3 do
			gap = len * (t1 - t0) / (n - 1)
			list = {}
			local zlo, zhi
			for i = 0, n - 1 do
				local s = station(e, i == n - 1 and t1 or t0 + (t1 - t0) * i / (n - 1), view)
				list[#list + 1] = s
				if geom.finite(s.z) then
					zlo, zhi = math.min(zlo or s.z, s.z), math.max(zhi or s.z, s.z)
				end
			end
			if not zlo then list = nil; break end
			local spare = gap * input.EDGE_BUMP + 1
			local a, b = lineSpan(e, view, zlo - spare, zhi + spare, t0, t1)
			if not a then list = nil; break end
			-- not much narrower: these places do
			if b - a > 0.8 * (t1 - t0) then break end
			t0, t1 = a, b
			list.stale = true
		end
		if list and list.stale then
			gap = len * (t1 - t0) / (n - 1)
			list = {}
			for i = 0, n - 1 do
				list[i + 1] = station(e, i == n - 1 and t1 or t0 + (t1 - t0) * i / (n - 1), view)
			end
		end
		if list then
			for _, s in ipairs(list) do
				if s.px then
					-- how far the line may be from the straight one between two
					-- places: the pixels a rise of the ground makes here
					local up = { s.x, s.y, s.z + gap * input.EDGE_BUMP }
					local q = view.depth(up) >= NEAR_M and view.pixel(up) or nil
					s.slack = q and math.sqrt((q[1] - s.px[1]) ^ 2 + (q[2] - s.px[2]) ^ 2) + input.EDGE_SPARE_PX
						or math.huge
				end
			end
			plan[#plan + 1] = { edge = e, list = list }
		end
	end
	return plan
end

-- the piece of a list of stations nearest to (x, y): its number, the
-- share along it and the distance; nil without two pixels in a row
local function nearestPiece(list, x, y)
	local at, share, best
	for i = 1, #list - 1 do
		local u, v = list[i].px, list[i + 1].px
		if u and v then
			local qx, qy, d = onSegment(x, y, u, v)
			if not best or d < best then
				local dx, dy = v[1] - u[1], v[2] - u[2]
				local l2 = dx * dx + dy * dy
				at, best = i, d
				share = l2 > 0 and math.max(0, math.min(1, ((qx - u[1]) * dx + (qy - u[2]) * dy) / l2)) or 0
			end
		end
	end
	return at, share, best
end

-- the place of the edge between t0 and t1 nearest to (x, y) on the
-- screen, by reading the ground closer and closer
local function finePlace(e, t0, t1, n, x, y, view)
	for turn = 1, 4 do
		local list = {}
		for i = 0, n do list[i + 1] = station(e, i == n and t1 or t0 + (t1 - t0) * i / n, view) end
		local i, share = nearestPiece(list, x, y)
		if not i then return nil end
		local u, v = list[i], list[i + 1]
		local l = math.sqrt((v.px[1] - u.px[1]) ^ 2 + (v.px[2] - u.px[2]) ^ 2)
		-- short enough to be straight; the first turn alone may have
		-- stepped over a bend
		if turn == 4 or (turn > 1 and l <= 8) then
			local s = station(e, share >= 1 and v.t or u.t + share * (v.t - u.t), view)
			if not s.px then return nil end
			return s, math.sqrt((s.px[1] - x) ^ 2 + (s.px[2] - y) ^ 2)
		end
		t0, t1, n = u.t, v.t, 8
	end
end

-- The fine step: the edge of the plan within limit pixels of the mouse at
-- (x, y): { a, b, p = the nearest place on the edge, px = its pixel, d },
-- or false.
function input.pickEdgePx(plan, x, y, limit, view)
	local near = {}
	for _, line in ipairs(plan) do
		for i = 1, #line.list - 1 do
			local u, v = line.list[i], line.list[i + 1]
			if u.px and v.px then
				local _, _, d = onSegment(x, y, u.px, v.px)
				local least = d - math.max(u.slack, v.slack)
				if least <= limit then
					local l = math.sqrt((v.px[1] - u.px[1]) ^ 2 + (v.px[2] - u.px[2]) ^ 2)
					near[#near + 1] = { edge = line.edge, t0 = u.t, t1 = v.t, least = least, d = d, n = #near,
						steps = math.max(8, math.min(32, math.ceil(l / 8))) }
				end
			end
		end
	end
	-- the likeliest first, so the rest is often left unread
	table.sort(near, function(u, v)
		if u.d ~= v.d then return u.d < v.d end
		return u.n < v.n
	end)
	local best = false
	for _, c in ipairs(near) do
		if not best or c.least < best.d then
			local s, d = finePlace(c.edge, c.t0, c.t1, c.steps, x, y, view)
			if s and d <= limit and (not best or d < best.d) then
				best = { a = c.edge.a, b = c.edge.b, p = { s.x, s.y }, px = s.px, d = d }
			end
		end
	end
	return best
end

-- Where a released point goes with Snap on (the user, 2026-12-18:
-- road / junction snapping that can be switched): the nearest junction
-- (a node with 3 or more streets) within reach, else the nearest point on
-- a street within reach, else p itself. net is split.fromEdges's table.
-- Returns { x, y }, why ("snap_node" | "snap_edge" | "none"), and the node
-- id or the edge id.
function input.snap(p, net, reach)
	local x, y = point(p)
	if not x then return nil, "bad_point" end
	reach = geom.finite(reach) and reach or input.SNAP_M
	if type(net) ~= "table" or reach <= 0 then return { x, y }, "none" end
	local best, bestD, bestId
	for id, n in pairs(net) do
		if type(n) == "table" and type(n.edges) == "table" and #n.edges >= 3 and type(n.pos) == "table" then
			local d = math.sqrt((n.pos[1] - x) ^ 2 + (n.pos[2] - y) ^ 2)
			-- ties go to the lower id (as numbers): pairs has no order
			if d <= reach and (not bestD or d < bestD or (d == bestD and split.idLess(id, bestId))) then
				best, bestD, bestId = { n.pos[1], n.pos[2] }, d, id
			end
		end
	end
	if best then return best, "snap_node", bestId end
	for _, n in pairs(net) do
		if type(n) == "table" and type(n.edges) == "table" then
			for _, e in ipairs(n.edges) do
				local pts = type(e) == "table" and e.pts
				if type(pts) == "table" then
					for k = 1, #pts - 1 do
						local qx, qy, d = onSegment(x, y, pts[k], pts[k + 1])
						-- ties go to the lower edge id, not to pairs' order
						if d <= reach and (not bestD or d < bestD
							or (d == bestD and split.idLess(e.id, bestId))) then
							best, bestD, bestId = { qx, qy }, d, e.id
						end
					end
				end
			end
		end
	end
	if best then return best, "snap_edge", bestId end
	return { x, y }, "none"
end

local QUARTER = math.pi / 2
local TURN_EPS = 1e-9  -- this near a quarter turn is 0 (an axis read as 89.999...)
local SAME_M = 1e-6    -- two distances this near are the same

-- The turn of a cross at p that is no junction (radians, 0 up to a quarter
-- turn): along the nearest street within reach, 0 without one. A bent
-- street counts by the piece nearest p. A cross is the same turned by a
-- quarter, so which way a street was drawn does not matter. Outside a bend
-- the corner is the nearest of both its pieces, over a wide area: the lower
-- edge id takes it, then the smaller turn, so neither pairs' order nor the
-- direction of an edge decides.
function input.crossAngle(p, net, reach)
	local x, y = point(p)
	reach = geom.finite(reach) and reach or input.SNAP_M
	if not x or type(net) ~= "table" then return 0 end
	local near, minD = {}, nil
	for _, n in pairs(net) do
		if type(n) == "table" and type(n.edges) == "table" then
			for _, e in ipairs(n.edges) do
				local pts = type(e) == "table" and type(e.pts) == "table" and e.pts or {}
				for k = 1, #pts - 1 do
					local ax, ay = point(pts[k])
					local bx, by = point(pts[k + 1])
					if ax and bx and (ax ~= bx or ay ~= by) then
						local _, _, d = onSegment(x, y, { ax, ay }, { bx, by })
						if d <= reach then
							local turn = geom.angle(bx - ax, by - ay) % QUARTER
							if QUARTER - turn <= TURN_EPS then turn = 0 end
							near[#near + 1] = { d = d, id = e.id, turn = turn }
							if not minD or d < minD then minD = d end
						end
					end
				end
			end
		end
	end
	local best
	for _, s in ipairs(near) do
		if s.d <= minD + SAME_M and (not best or split.idLess(s.id, best.id)
			or (not split.idLess(best.id, s.id) and s.turn < best.turn)) then
			best = s
		end
	end
	return best and best.turn or 0
end

return input
