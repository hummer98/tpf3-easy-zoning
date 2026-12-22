-- The Easy Zoning button in the row of the game's layer buttons; it opens
-- the window (layer.script.lua). Town Zoning puts its button in the same
-- extension point.
function data()
	return {
		type = "react-plugin ::MainModButtonAreaExtension",
		data = {
			filePath = "hummer_easy_zoning::/gui/easy_zoning/layer.script@LayerButton",
			order = 100,
		},
	}
end
