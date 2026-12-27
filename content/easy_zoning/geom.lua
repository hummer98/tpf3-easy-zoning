-- Plane geometry for the zones. Pure Lua: no game API, so the unit tests
-- run it as is. Points are arrays {x, y} (the game's positions are turned
-- into these where they are read, so this file never meets a userdata).
local geom = {}

local atan2 = math.atan2 or math.atan
local TAU = 2 * math.pi
geom.TAU = TAU
geom.EPS = 1e-9

local function finite(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end
geom.finite = finite

-- the angle of a direction, in [0, 2 pi)
function geom.angle(dx, dy)
	local a = atan2(dy, dx)
	if a < 0 then a = a + TAU end
	if a >= TAU then a = a - TAU end
	return a
end

-- the smaller difference between two angles, in [0, pi]
function geom.angDiff(a, b)
	local d = (b - a) % TAU
	if d > math.pi then d = TAU - d end
	return d
end

-- how far to turn counter-clockwise from a to reach b, in [0, 2 pi)
function geom.ccw(a, b)
	return (b - a) % TAU
end

function geom.dist(p, q)
	local dx, dy = q[1] - p[1], q[2] - p[2]
	return math.sqrt(dx * dx + dy * dy)
end

function geom.same(p, q, eps)
	return math.abs(p[1] - q[1]) <= (eps or 1e-6) and math.abs(p[2] - q[2]) <= (eps or 1e-6)
end

-- how far the point (x, y) is from the segment a-b
local function segDist(x, y, ax, ay, bx, by)
	local dx, dy = bx - ax, by - ay
	local len2 = dx * dx + dy * dy
	local t = 0
	if len2 > 0 then t = ((x - ax) * dx + (y - ay) * dy) / len2 end
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	local ex, ey = x - ax - t * dx, y - ay - t * dy
	return math.sqrt(ex * ex + ey * ey)
end

function geom.segDist(p, a, b)
	return segDist(p[1], p[2], a[1], a[2], b[1], b[2])
end

-- where segments p1-p2 and q1-q2 meet, as the fractions t (on p) and u
-- (on q). Without `inclusive` only a crossing inside both segments counts
-- (touching at an end does not), which is what "a polygon crosses itself"
-- needs; with it, the ends count too. Parallel segments never meet here:
-- an overlap along one line is a shared piece, not a crossing.
function geom.segCross(p1, p2, q1, q2, inclusive)
	local rx, ry = p2[1] - p1[1], p2[2] - p1[2]
	local sx, sy = q2[1] - q1[1], q2[2] - q1[2]
	local den = rx * sy - ry * sx
	local scale = (math.abs(rx) + math.abs(ry)) * (math.abs(sx) + math.abs(sy))
	if scale == 0 or math.abs(den) <= 1e-12 * scale then return nil end
	local qx, qy = q1[1] - p1[1], q1[2] - p1[2]
	local t = (qx * sy - qy * sx) / den
	local u = (qx * ry - qy * rx) / den
	local e = 1e-9
	if inclusive then
		if t < -e or t > 1 + e or u < -e or u > 1 + e then return nil end
	else
		if t <= e or t >= 1 - e or u <= e or u >= 1 - e then return nil end
	end
	return t, u
end

-- the fraction t on segment p-q where it leaves the circle (centre c,
-- radius R), or nil if q is still inside
function geom.circleExit(p, q, c, R)
	local fx, fy = p[1] - c[1], p[2] - c[2]
	local dx, dy = q[1] - p[1], q[2] - p[2]
	local qx, qy = q[1] - c[1], q[2] - c[2]
	if qx * qx + qy * qy <= R * R then return nil end
	local a = dx * dx + dy * dy
	if a == 0 then return nil end
	local b = 2 * (fx * dx + fy * dy)
	local cc = fx * fx + fy * fy - R * R
	local disc = b * b - 4 * a * cc
	if disc < 0 then return nil end
	local t = (-b + math.sqrt(disc)) / (2 * a)
	if t < 0 then t = 0 end
	if t > 1 then t = 1 end
	return t
end

-- the point where a ray from p (inside the circle) at angle ang meets it
function geom.rayToCircle(p, ang, c, R)
	local dx, dy = math.cos(ang), math.sin(ang)
	local fx, fy = p[1] - c[1], p[2] - c[2]
	local b = fx * dx + fy * dy
	local cc = fx * fx + fy * fy - R * R
	local disc = b * b - cc
	if disc < 0 then disc = 0 end
	local s = -b + math.sqrt(disc)
	if s < 0 then s = 0 end
	return { p[1] + s * dx, p[2] + s * dy }
end

-- The auto zone's square: centre c, half side R, turned by ang (radians).
-- Worked in the square's own frame, where it is |u| <= R and |v| <= R,
-- so a turned square costs the same as an axis-aligned one.
local function toLocal(p, c, ang)
	local co, si = math.cos(ang or 0), math.sin(ang or 0)
	local dx, dy = p[1] - c[1], p[2] - c[2]
	return dx * co + dy * si, -dx * si + dy * co
end
local function toWorld(u, v, c, ang)
	local co, si = math.cos(ang or 0), math.sin(ang or 0)
	return { c[1] + u * co - v * si, c[2] + u * si + v * co }
end

-- the slab test along one axis: the range of s where p + s d stays inside
local function slab(pu, du, R, lo, hi)
	if math.abs(du) <= 1e-15 then
		if pu < -R or pu > R then return 1, 0 end -- never inside
		return lo, hi
	end
	local s1, s2 = (-R - pu) / du, (R - pu) / du
	if s1 > s2 then s1, s2 = s2, s1 end
	return math.max(lo, s1), math.min(hi, s2)
end

function geom.insideSquare(p, c, R, ang, eps)
	local u, v = toLocal(p, c, ang)
	local e = eps or 1e-9
	return math.abs(u) <= R + e and math.abs(v) <= R + e
end

-- the fraction t on segment p-q where it leaves the square, or nil if q is
-- still inside (or the segment misses the square): the same contract as
-- circleExit, so split can swap one for the other
function geom.squareExit(p, q, c, R, ang)
	if geom.insideSquare(q, c, R, ang, 0) then return nil end
	local pu, pv = toLocal(p, c, ang)
	local qu, qv = toLocal(q, c, ang)
	local du, dv = qu - pu, qv - pv
	if du == 0 and dv == 0 then return nil end
	local lo, hi = slab(pu, du, R, -math.huge, math.huge)
	lo, hi = slab(pv, dv, R, lo, hi)
	if lo > hi then return nil end
	local t = hi
	if t < 0 then t = 0 end
	if t > 1 then t = 1 end
	return t
end

-- the point where a ray from p at angle a leaves the square (p itself
-- when p is already outside behind the ray)
function geom.rayToSquare(p, a, c, R, ang)
	local pu, pv = toLocal(p, c, ang)
	local du, dv = math.cos(a - (ang or 0)), math.sin(a - (ang or 0))
	local lo, hi = slab(pu, du, R, -math.huge, math.huge)
	lo, hi = slab(pv, dv, R, lo, hi)
	local s = hi
	if lo > hi or s < 0 then s = 0 end
	return toWorld(pu + s * du, pv + s * dv, c, ang)
end

-- the square's corners strictly between boundary points a and b, going
-- counter-clockwise round c from a to b (the square is star-shaped from
-- its centre, so the angle from c orders its boundary)
function geom.squareCorners(c, R, ang, a, b)
	local a0 = geom.angle(a[1] - c[1], a[2] - c[2])
	local turn = geom.ccw(a0, geom.angle(b[1] - c[1], b[2] - c[2]))
	local list = {}
	for k = 0, 3 do
		local ca = (ang or 0) + math.pi / 4 + k * math.pi / 2
		local off = geom.ccw(a0, ca)
		if off > 1e-9 and off < turn - 1e-9 then
			local u = (k == 0 or k == 3) and R or -R
			local v = (k == 0 or k == 1) and R or -R
			list[#list + 1] = { off = off, pt = toWorld(u, v, c, ang) }
		end
	end
	table.sort(list, function(x, y) return x.off < y.off end)
	local out = {}
	for i = 1, #list do out[i] = list[i].pt end
	return out
end

-- n + 1 points on the circle from angle a0, turning theta counter-clockwise
function geom.arc(c, R, a0, theta, n)
	local pts = {}
	for i = 0, n do
		local a = a0 + theta * i / n
		pts[#pts + 1] = { c[1] + R * math.cos(a), c[2] + R * math.sin(a) }
	end
	return pts
end

-- a cubic Hermite curve from p0 to p1 with tangents t0, t1 (the shape of a
-- game edge: node0/node1 and tangent0/tangent1), as n + 1 points
function geom.hermite(p0, p1, t0, t1, n)
	local pts = {}
	for i = 0, n do
		local s = i / n
		local s2, s3 = s * s, s * s * s
		local h00 = 2 * s3 - 3 * s2 + 1
		local h10 = s3 - 2 * s2 + s
		local h01 = -2 * s3 + 3 * s2
		local h11 = s3 - s2
		pts[#pts + 1] = {
			h00 * p0[1] + h10 * t0[1] + h01 * p1[1] + h11 * t1[1],
			h00 * p0[2] + h10 * t0[2] + h01 * p1[2] + h11 * t1[2],
		}
	end
	return pts
end

-- how far that curve strays from the n chords geom.hermite(..., n) gives:
-- the largest distance of a few points of each piece from its chord. An
-- arc's formula would not do, streets bend both ways too. Numbers only, no
-- tables: this runs for every street round the mouse.
local ERR_STEPS = 6
function geom.hermiteErr(p0, p1, t0, t1, n)
	local x0, x1, y0, y1 = p0[1], t0[1], p0[2], t0[2]
	local x2, x3 = 3 * (p1[1] - x0) - 2 * x1 - t1[1], 2 * (x0 - p1[1]) + x1 + t1[1]
	local y2, y3 = 3 * (p1[2] - y0) - 2 * y1 - t1[2], 2 * (y0 - p1[2]) + y1 + t1[2]
	local worst = 0
	local ax, ay = x0, y0
	for i = 1, n do
		local s = i / n
		local bx, by = ((x3 * s + x2) * s + x1) * s + x0, ((y3 * s + y2) * s + y1) * s + y0
		for k = 1, ERR_STEPS - 1 do
			s = (i - 1 + k / ERR_STEPS) / n
			local d = segDist(((x3 * s + x2) * s + x1) * s + x0, ((y3 * s + y2) * s + y1) * s + y0, ax, ay, bx, by)
			if d > worst then worst = d end
		end
		ax, ay = bx, by
	end
	return worst
end

local function validPoly(poly)
	if type(poly) ~= "table" or #poly < 3 then return false end
	for i = 1, #poly do
		local p = poly[i]
		if type(p) ~= "table" or not finite(p[1]) or not finite(p[2]) then return false end
	end
	return true
end
geom.validPoly = validPoly

-- even-odd rule, the same shape as Town Zoning's pointInPolygon
function geom.pointInPolygon(x, y, poly)
	if not validPoly(poly) or not finite(x) or not finite(y) then return false end
	local inside = false
	local n = #poly
	local j = n
	for i = 1, n do
		local xi, yi = poly[i][1], poly[i][2]
		local xj, yj = poly[j][1], poly[j][2]
		if (yi > y) ~= (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi then
			inside = not inside
		end
		j = i
	end
	return inside
end

-- signed area (counter-clockwise is positive); 0 for anything not a polygon
function geom.area(poly)
	if not validPoly(poly) then return 0 end
	local s, n = 0, #poly
	for i = 1, n do
		local p, q = poly[i], poly[i % n + 1]
		s = s + p[1] * q[2] - q[1] * p[2]
	end
	return s / 2
end

-- true if two edges that are not neighbours cross inside both
function geom.selfIntersects(poly)
	if not validPoly(poly) then return false end
	local n = #poly
	for i = 1, n do
		local a1, a2 = poly[i], poly[i % n + 1]
		for j = i + 2, n do
			if not (i == 1 and j == n) then
				if geom.segCross(a1, a2, poly[j], poly[j % n + 1]) then return true end
			end
		end
	end
	return false
end

return geom
