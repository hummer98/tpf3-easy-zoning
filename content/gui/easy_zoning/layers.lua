-- The game's data layers as the window sees them,
-- without game API: which layer is open, and what to do with the layers
-- when the window closes. The layer script reads the GUI and fires the
-- ridge's events; this part is unit tested.
--
-- The tags are the layer windows' meta tags and the ids the ridge's
-- buttons, in the ridge's order [source, build 40461:
-- gui/layers/layers_button_ridge.tl 367-477 (ids), layer_*.tl (tags)].
-- The HUD filter is left out: it is not a data layer the window opens or
-- goes back to.
local layers = {}

layers.WINDOW_ID = "menu.layers.window"
layers.CONSTRUCTION_ID = "menu.construction.react"
layers.TOWNS_TAG = "menu.layers.towns"
layers.TOWNS_BUTTON = "menu.layers.townsButton"

-- { tag, button id } in the ridge's order
layers.LIST = {
	{ "menu.layers.terrain", "menu.layers.terrainButton" },
	{ "menu.layers.towns", "menu.layers.townsButton" },
	{ "menu.layers.speed", "menu.layers.speedButton" },
	{ "menu.layers.traffic", "menu.layers.trafficButton" },
	{ "menu.layers.mobility", "menu.layers.mobilityButton" },
	{ "menu.layers.public_transport", "menu.layers.publicTransportButton" },
	{ "menu.layers.cargo", "menu.layers.cargoFlowButton" },
	{ "menu.layers.cargo_ontime", "menu.layers.cargoButton" },
	{ "menu.layers.noise", "menu.layers.noiseButton" },
	{ "menu.layers.pollution", "menu.layers.pollutionButton" },
}

layers.TAGS = {}
layers.BUTTON = {}
for i, e in ipairs(layers.LIST) do
	layers.TAGS[i] = e[1]
	layers.BUTTON[e[1]] = e[2]
end

-- The layer open now: "none" (no layer window), a tag, or "unknown" (the
-- window is visible and no tag answers). isVisible(id) -> bool and
-- collect(ids) -> { [id] = state } are the game's readers
-- (api.gui.byId.isVisibleRecursive, api.gui.contextHelper.
-- collectSubjectStates); a reader that raises or answers nothing gives
-- "unknown", never "none": "none" closes the ridge when the window closes.
function layers.read(isVisible, collect)
	if type(isVisible) ~= "function" then return "unknown" end
	local ok, vis = pcall(isVisible, layers.WINDOW_ID)
	if not ok then return "unknown" end
	if vis ~= true then return "none" end
	if type(collect) ~= "function" then return "unknown" end
	local ok2, states = pcall(collect, layers.TAGS)
	if not ok2 or type(states) ~= "table" then return "unknown" end
	-- collectSubjectStates leaves out what is not visible (the context
	-- helper tests its entries against nil, context_helper_react.tl 836)
	for _, tag in ipairs(layers.TAGS) do
		local okv, v = pcall(function() return states[tag] end)
		if okv and v ~= nil and v ~= false then return tag end
	end
	return "unknown"
end

-- What closing the window does with the layers:
--   nil         now is not the towns layer the window opened: the player
--               chose it, leave it
--   "close"     no layer was open before: close the ridge
--   "open:<id>" another layer was open: open its button again
--   "keep"      what was open before is not known, or it was the towns
--               layer: leave the towns layer open
-- now "unknown" (or nil) does not count as a choice: the before decides.
function layers.restoreAction(before, now)
	if type(now) == "string" and now ~= "unknown" and now ~= layers.TOWNS_TAG then return nil end
	if before == "none" then return "close" end
	local id = type(before) == "string" and layers.BUTTON[before] or nil
	if id and before ~= layers.TOWNS_TAG then return "open:" .. id end
	return "keep"
end

-- the button id of an "open:<id>" action, nil for any other
function layers.openId(action)
	if type(action) ~= "string" then return nil end
	return action:match("^open:(.+)$")
end

return layers
