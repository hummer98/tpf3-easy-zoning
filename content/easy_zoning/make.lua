-- The three zones of one junction, from the streets and the buildings:
-- split the square, count the buildings,
-- put commercial and industrial on two neighbouring parcels and merge the
-- other two into one residential polygon. Pure Lua.
--
-- The window's preview and the game script's add both call make.build, so
-- what the player sees before the click is what the click makes,
-- unless the streets or buildings change in between.
local split = require "hummer_easy_zoning::/easy_zoning/split.lua"
local assign = require "hummer_easy_zoning::/easy_zoning/assign.lua"

local make = {}

-- the circle read around the centre: the square's circumcircle, so its
-- corners are in it (a circle of R missed them)
function make.readR(R)
	return math.sqrt(2) * R
end

local function sum(a, b)
	a, b = a or {}, b or {}
	return { res = (a.res or 0) + (b.res or 0), com = (a.com or 0) + (b.com or 0),
		ind = (a.ind or 0) + (b.ind or 0) }
end

-- net: split.fromEdges's table; node: the centre's id; R: half the side;
-- buildings: world.readBuildings's list; angle: nil = the longest first
-- street (split.orientation).
-- Returns { ok = true, center, radius, angle, node, parts = { R, C, I },
-- parcels (the 4 split polygons), plan, counts, trace } with
-- parts[k] = { use, poly, count, num, share, rule, tie }, or
-- { ok = false, why, node, ..., parcels when the split worked } with why
-- from split (no_node, not_junction, degenerate, ...), from assign
-- (empty, no_commercial, no_industrial) or "merge_failed".
function make.build(net, node, R, buildings, angle)
	local res = split.split(net, node, R, angle)
	if not res.ok then
		return { ok = false, why = res.why, node = node, radius = R, count = res.count, trace = res.trace }
	end
	local polys = {}
	for k, p in ipairs(res.parcels) do polys[k] = p.poly or p end
	local counts = assign.count(polys, buildings)
	local plan = assign.assign(counts.cap, { mode = "amount" })
	local out = { node = node, center = res.center, radius = res.radius, angle = res.angle,
		parcels = polys, plan = plan, counts = counts, trace = res.trace, lines = res.lines }
	if plan.reason or not plan.pick then
		out.ok, out.why = false, plan.reason or "empty"
		return out
	end
	local a, b = plan.pick.res[1], plan.pick.res[2]
	local resPoly, mwhy = split.mergeParcels(polys[a], polys[b])
	if not resPoly then
		out.ok, out.why, out.mergeWhy = false, "merge_failed", mwhy
		return out
	end
	local function part(use, i)
		local w = plan.why[i] or {}
		return { use = use, poly = polys[i], count = counts.cap[i], num = counts.num[i],
			share = w.share, rule = w.rule, tie = w.tie, parcel = i }
	end
	local wa, wb = plan.why[a] or {}, plan.why[b] or {}
	out.parts = {
		{ use = "R", poly = resPoly, count = sum(counts.cap[a], counts.cap[b]),
			num = sum(counts.num[a], counts.num[b]), rule = wa.rule or wb.rule, parcels = { a, b } },
		part("C", plan.pick.com),
		part("I", plan.pick.ind),
	}
	out.ok = true
	return out
end

return make
