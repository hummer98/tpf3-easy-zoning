-- Whether one town building goes. Pure Lua; the
-- same table shape as Smart Zoning's decide. Removed is a building still
-- being built, or one begun after the zone was made (finished or not): what
-- stood there before stays, so a grown town is not torn down unless the
-- player presses "Replace now" in a zone's window (patrol.replace).
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"

local judge = {}

local USE = { R = true, C = true, I = true }

-- The sets of uses locate gives as allowed, made once and shared, as it is
-- asked for every building of a look: only to be read. By which of R (1),
-- C (2) and I (4) are in it.
local ALLOWED = {}
for n = 1, 7 do
	ALLOWED[n] = { R = n % 2 >= 1 or nil, C = n % 4 >= 2 or nil, I = n >= 4 or nil }
end
local ANY = { any = true }

-- zoneUse: the parcel's use (nil outside a zone or in an empty parcel);
-- buildingUse: R/C/I of the building; site: being built; inN: inside an N
-- zone; nClear: that N zone clears at once (its streets get the blocker);
-- late: begun after the zone's rule held (zones.verdict tells it from
-- timeBuilt), so it may go though it is finished; allowed (optional): the
-- uses that may stay there though they are not zoneUse, as judge.locate
-- gives them (any = true: all).
-- Returns "remove", why ("N" | "wrong_use") or nil.
function judge.decide(zoneUse, buildingUse, site, inN, nClear, late, allowed)
	if site ~= true and late ~= true then return nil end
	-- THE ONE PLACE that decides whether an N zone without "clear now"
	-- (nClear false, the default) still cancels the buildings that start in
	-- it. It does: the user chose this (decision A, 2026-12-18, "the same as
	-- Town Zoning / Smart Zoning"); "do not remove" meant finished
	-- buildings and the street rebuild ("N の 2 つの
	-- 動き").
	if inN == true then return "remove", "N" end
	if USE[zoneUse] and USE[buildingUse] and zoneUse ~= buildingUse
		and not (allowed and (allowed.any or allowed[buildingUse])) then
		return "remove", "wrong_use"
	end
	return nil
end

-- where a point lies: { inN, nId, nClear, use, zoneId, parcel, allowed, since, holder }. N zones win over
-- the auto zones (inN). Where auto zones overlap, each one's use may stay
-- (allowed: use -> true, nil in no auto zone), as a player cannot change the
-- order they were drawn in; a parcel without a use, over or under
-- the others, lets all stay (allowed.any). use, zoneId and parcel are the
-- newest zone's (last in the list). since: the time (ms) the rule that
-- decides holds from for finished buildings, nil when it has none; among N
-- zones the earliest, as each of them cancels alike, among auto zones the
-- newest zone's. holder: the id of the zone that time is of.
function judge.locate(zones, x, y)
	local at = { inN = false }
	local nSince, zSince, nHolder
	local r, c, i, any = 0, 0, 0, false
	if type(zones) ~= "table" then return at end
	for _, z in ipairs(zones) do
		if type(z) == "table" then
			if z.kind == "N" then
				if geom.pointInPolygon(x, y, z.poly) then
					if not at.inN then at.inN, at.nId, at.nClear = true, z.id, z.clear == true end
					if geom.finite(z.since) and (nSince == nil or z.since < nSince) then nSince, nHolder = z.since, z.id end
				end
			elseif z.kind == "auto" and type(z.parcels) == "table" then
				for k, p in ipairs(z.parcels) do
					if type(p) == "table" and geom.pointInPolygon(x, y, p.poly) then
						at.zoneId, at.parcel = z.id, k
						zSince = geom.finite(z.since) and z.since or nil
						local use = p.use
						if use == "R" then r = 1 elseif use == "C" then c = 2 elseif use == "I" then i = 4
						else use, any = nil, true end
						at.use = use
						break
					end
				end
			end
		end
	end
	if any then at.allowed = ANY else at.allowed = ALLOWED[r + c + i] end
	if at.inN then
		at.since, at.holder = nSince, nHolder or at.nId
	else
		at.since, at.holder = zSince, at.zoneId
	end
	return at
end

return judge
