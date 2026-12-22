-- Tram checks for rebuilding a street with the N blocker: the copied lanes must keep their tram, and the rebuild must
-- stay one piece. Pure Lua; the game script reads laneConfigs and the
-- TransportMode numbers and passes them in.
local lanes = {}

-- transportModes is keyed by the TransportMode number (0-15) with bools;
-- a number other than 0 also counts as on, in case a build gives ints
local function on(v)
	return v == true or (type(v) == "number" and v ~= 0)
end

local function laneHasTram(lane, tramModes)
	local tm = lane.transportModes
	if tm == nil then return false end
	for _, m in ipairs(tramModes) do
		if on(tm[m]) then return true end
	end
	return false
end

-- true if any lane carries one of tramModes. Lanes the game hands over may
-- be userdata that cannot be read: those count as no tram (pcall). The
-- list itself may be a game array, so it is walked by index inside pcall.
function lanes.hasTram(laneConfigs, tramModes)
	local t = type(laneConfigs)
	if (t ~= "table" and t ~= "userdata") or type(tramModes) ~= "table" then return false end
	local i = 1
	while true do
		local okGet, lane = pcall(function() return laneConfigs[i] end)
		if not okGet or lane == nil then return false end
		local ok, has = pcall(laneHasTram, lane, tramModes)
		if ok and has then return true end
		i = i + 1
		if i > 64 then return false end
	end
end

-- before sending a rebuilt street: ok, why
--   false, "split"     the rebuild is not one piece (always refused: the
--                      edge ids and the tram would not carry over)
--   true,  "no_tram"   no tram before: nothing to keep
--   true,  "kept"      the tram is still there
--   false, "tram_lost" the copy lost the tram
function lanes.check(oldLanes, newLanes, nSegs, tramModes)
	if nSegs ~= 1 then return false, "split" end
	if not lanes.hasTram(oldLanes, tramModes) then return true, "no_tram" end
	if lanes.hasTram(newLanes, tramModes) then return true, "kept" end
	return false, "tram_lost"
end

return lanes
