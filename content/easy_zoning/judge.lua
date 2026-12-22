-- Whether one town building goes. Pure Lua; the
-- same table shape as Smart Zoning's decide: only a building still being
-- built is removed, so a grown town is never torn down.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"

local judge = {}

local USE = { R = true, C = true, I = true }

-- zoneUse: the parcel's use (nil outside a zone or in an empty parcel);
-- buildingUse: R/C/I of the building; site: being built; inN: inside an N
-- zone; nClear: that N zone clears at once (its streets get the blocker).
-- Returns "remove", why ("N" | "wrong_use") or nil.
function judge.decide(zoneUse, buildingUse, site, inN, nClear)
	if site ~= true then return nil end
	-- THE ONE PLACE that decides whether an N zone without "clear now"
	-- (nClear false, the default) still cancels the buildings that start in
	-- it. It does: the user chose this (decision A, 2026-12-18, "the same as
	-- Town Zoning / Smart Zoning"); "do not remove" meant finished
	-- buildings and the street rebuild ("N の 2 つの
	-- 動き").
	if inN == true then return "remove", "N" end
	if USE[zoneUse] and USE[buildingUse] and zoneUse ~= buildingUse then
		return "remove", "wrong_use"
	end
	return nil
end

-- where a point lies: { inN, nId, nClear, use, zoneId, parcel }. N zones win over
-- the auto zones (inN); where auto zones overlap, the newest (last in the
-- list) decides, as it was drawn on top.
function judge.locate(zones, x, y)
	local at = { inN = false }
	if type(zones) ~= "table" then return at end
	for _, z in ipairs(zones) do
		if type(z) == "table" then
			if z.kind == "N" then
				if not at.inN and geom.pointInPolygon(x, y, z.poly) then
					at.inN, at.nId, at.nClear = true, z.id, z.clear == true
				end
			elseif z.kind == "auto" and type(z.parcels) == "table" then
				for k, p in ipairs(z.parcels) do
					if type(p) == "table" and geom.pointInPolygon(x, y, p.poly) then
						at.zoneId, at.parcel = z.id, k
						at.use = USE[p.use] and p.use or nil
						break
					end
				end
			end
		end
	end
	return at
end

return judge
