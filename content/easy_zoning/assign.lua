-- Which use each of the 4 parcels gets (assign):
-- commercial and industrial on two neighbouring parcels, residential on
-- the other two. Pure Lua.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"

local assign = {}

local KEY = { R = "res", C = "com", I = "ind" }

local function num(v)
	return geom.finite(v) and v or 0
end

-- count town buildings into parcels: buildings = { {x, y, use = R|C|I,
-- cap = capacity} }. Both the capacity sum (cap) and the number of
-- buildings (num) are kept: the plan counts capacity, the other is there
-- to compare in e2e. A building is counted in the first parcel that
-- contains it (even-odd test); one exactly on a border may fall in none
-- and is then counted as outside.
function assign.count(polys, buildings)
	local out = { cap = {}, num = {}, outside = 0, skipped = 0 }
	if type(polys) ~= "table" then return out end
	for i = 1, #polys do
		out.cap[i] = { res = 0, com = 0, ind = 0 }
		out.num[i] = { res = 0, com = 0, ind = 0 }
	end
	if type(buildings) ~= "table" then return out end
	for _, b in ipairs(buildings) do
		local key = type(b) == "table" and KEY[b.use]
		if not key or not geom.finite(b.x) or not geom.finite(b.y) then
			out.skipped = out.skipped + 1
		else
			local hit = false
			for i = 1, #polys do
				local poly = type(polys[i]) == "table" and (polys[i].poly or polys[i])
				if geom.pointInPolygon(b.x, b.y, poly) then
					out.cap[i][key] = out.cap[i][key] + num(b.cap)
					out.num[i][key] = out.num[i][key] + 1
					hit = true
					break
				end
			end
			if not hit then out.outside = out.outside + 1 end
		end
	end
	return out
end

-- the 8 ways to put commercial and industrial on two neighbouring
-- parcels of the 4, in the order ties fall back to: from parcel 1, C first
local OPTIONS = {}
for k = 1, 4 do
	local m = k % 4 + 1
	OPTIONS[#OPTIONS + 1] = { com = k, ind = m }
	OPTIONS[#OPTIONS + 1] = { com = m, ind = k }
end
assign.OPTIONS = OPTIONS

-- The number of a way as the caller may have it (an event's parameter, a
-- save): 1 to 8, or nil.
function assign.option(o)
	if type(o) == "number" and OPTIONS[o] then return o end
	return nil
end

local function optionOf(com, ind)
	for k, o in ipairs(OPTIONS) do
		if o.com == com and o.ind == ind then return k end
	end
	return nil
end

-- The way with commercial and industrial each one parcel further, always
-- the same way round, so four turns come back; the centre and the borders
-- stay, only the uses move. nil for no way.
function assign.rotate(o)
	local w = OPTIONS[assign.option(o) or 0]
	return w and optionOf(w.com % 4 + 1, w.ind % 4 + 1) or nil
end

-- The way with commercial and industrial exchanged; the two residential
-- parcels stay.
function assign.swap(o)
	local w = OPTIONS[assign.option(o) or 0]
	return w and optionOf(w.ind, w.com) or nil
end

local function amount(v)
	-- a capacity cannot be below 0; a broken one counts as nothing
	v = num(v)
	return v > 0 and v or 0
end

-- counts = { {res, com, ind} per parcel, 4 parcels counter-clockwise };
-- opts.mode = "amount" (the user's choice, 2026-12-18) or "share" (kept to
-- compare in tests).
-- opts.option = the way the player chose (1 to 8, turned or swapped in the
-- preview); left out, the buildings choose as below.
-- Commercial and industrial go on two neighbouring parcels, residential on
-- the other two, which then merge into one zone. Of
-- the 8 ways the one with the most commercial in its C parcel plus
-- industrial in its I parcel wins; ties: the larger total of the two
-- parcels (all uses), then the order of OPTIONS.
-- Returns { uses = {"R"|"C"|"I"|false...}, why = { {res, com, ind, share,
-- rule, tie} }, mode, reason = nil|empty|no_commercial|no_industrial|
-- not_four, pick = {com, ind, res = {a, b}, score, total, option},
-- scores = {8 numbers} }; of a chosen way pick = {com, ind, res, option,
-- chosen = true} and no rule, tie or scores, which tell why the buildings
-- chose. With a reason every use is false: the user
-- chose to make nothing where a use is missing ("アラート出してつくらない。
-- 意味がないから。", 2026-12-20), so the caller makes no zone.
function assign.assign(counts, opts)
	local mode = (type(opts) == "table" and opts.mode == "share") and "share" or "amount"
	local r = { uses = {}, why = {}, notes = {}, mode = mode }
	if type(counts) ~= "table" then
		r.reason = "empty"
		return r
	end
	local n = #counts
	local v, total = {}, {}
	local all, allCom, allInd = 0, 0, 0
	for i = 1, n do
		local c = type(counts[i]) == "table" and counts[i] or {}
		v[i] = { res = amount(c.res), com = amount(c.com), ind = amount(c.ind) }
		total[i] = v[i].res + v[i].com + v[i].ind
		all = all + total[i]
		allCom, allInd = allCom + v[i].com, allInd + v[i].ind
		local t = total[i]
		r.why[i] = {
			res = v[i].res, com = v[i].com, ind = v[i].ind,
			share = {
				res = t > 0 and v[i].res / t or 0,
				com = t > 0 and v[i].com / t or 0,
				ind = t > 0 and v[i].ind / t or 0,
			},
		}
		r.uses[i] = false
	end
	local reason
	if all <= 0 then reason = "empty"
	elseif n ~= 4 then reason = "not_four"
	elseif allCom <= 0 then reason = "no_commercial"
	elseif allInd <= 0 then reason = "no_industrial"
	end
	if reason then
		for i = 1, n do r.why[i].rule = reason end
		r.reason = reason
		if reason == "no_commercial" then r.notes.no_commercial = true end
		if reason == "no_industrial" then r.notes.no_industrial = true end
		return r
	end

	local chosen = assign.option(type(opts) == "table" and opts.option or nil)
	if chosen then
		local o = OPTIONS[chosen]
		local res = {}
		for i = 1, 4 do
			if i ~= o.com and i ~= o.ind then
				r.uses[i] = "R"
				res[#res + 1] = i
			end
		end
		r.uses[o.com], r.uses[o.ind] = "C", "I"
		r.pick = { com = o.com, ind = o.ind, res = res, option = chosen, chosen = true }
		return r
	end

	local function part(key, i)
		if mode == "share" then return r.why[i].share[key] end
		return v[i][key]
	end
	local best, bestScore, bestTotal, tie
	r.scores = {}
	for k, o in ipairs(OPTIONS) do
		local sc = part("com", o.com) + part("ind", o.ind)
		local tot = total[o.com] + total[o.ind]
		r.scores[k] = sc
		if not best or sc > bestScore + 1e-12 then
			best, bestScore, bestTotal, tie = k, sc, tot, nil
		elseif math.abs(sc - bestScore) <= 1e-12 then
			if tot > bestTotal + 1e-12 then
				best, bestTotal, tie = k, tot, "total"
			elseif math.abs(tot - bestTotal) <= 1e-12 then
				tie = "order"
			elseif not tie then
				tie = "total"
			end
		end
	end
	local o = OPTIONS[best]
	local res = {}
	for i = 1, 4 do
		if i ~= o.com and i ~= o.ind then
			r.uses[i] = "R"
			r.why[i].rule = "pair_residential"
			res[#res + 1] = i
		end
	end
	r.uses[o.com] = "C"
	r.why[o.com].rule, r.why[o.com].tie = "pair_commercial", tie
	r.uses[o.ind] = "I"
	r.why[o.ind].rule, r.why[o.ind].tie = "pair_industrial", tie
	r.pick = { com = o.com, ind = o.ind, res = res, score = bestScore, total = bestTotal, option = best }
	return r
end

return assign
