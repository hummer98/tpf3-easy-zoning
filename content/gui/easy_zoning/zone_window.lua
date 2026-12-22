-- The zone window: opened beside the Easy Zoning
-- window while a zone is selected, with the zone's type and "Remove".
--
-- It opens under its own key with the window api's addWindow and closes
-- with removeWindow (as the migration dialog), so other mods' windows stay
-- up [ソース]. Which zone it
-- shows, and when it opens and closes, is layer.script.lua's
-- syncZoneWindow: this file only draws the params it is given.
local zoneWindow = {}

-- the window's id and its key in the window container (one at a time)
zoneWindow.KEY = "hummer_easy_zoning.zone.window"
-- its place (layer.css.lua): right of the Easy Zoning window, which sits
-- right of the layer window while one shows
zoneWindow.CLASS = "hummer-easy-zoning-zone-window"
zoneWindow.CLASS_BESIDE = zoneWindow.CLASS .. "-beside-layer"

-- the type's picture, by its text key (controller.USE): Town Zoning's
-- town building categories and its no-build grass; the delete button's
-- trash bin as vanilla's entity windows (entity_window_util.tl 426)
zoneWindow.TYPE_ICON = {
	EZ_USE_R = "::/gui/construction/menu/menu_categories/category_town_buildings_res.tga",
	EZ_USE_C = "::/gui/construction/menu/menu_categories/category_town_buildings_com.tga",
	EZ_USE_I = "::/gui/construction/menu/menu_categories/category_town_buildings_ind.tga",
	EZ_USE_N = "::/gui/construction/menu/filter_categories/grass.tga",
}
zoneWindow.DELETE_ICON = "::/gui/entity_window/icons/symbol_trash_bin.tga"

-- The recipe, from the game's react, builtin and gui_react_util (the
-- spacer). params: title,
-- typeText, type (its key, for the picture), cls, removeText and onDelete
-- (the caller's way out, run by the click), onClose (the ✕) and onBack
-- (Esc while the window has focus). Remove is made here, not by the caller: react makes a part only while a recipe's
-- function runs (react.lua 301 asserts it [ソース, 40464]), and the
-- caller opens the window from clicks, timers and the probe.
function zoneWindow.build(react, builtin, gui_react_util)
	local H, V = builtin.type.Orientation.Horizontal, builtin.type.Orientation.Vertical
	local function text(t) return builtin.TextView{ meta = { class = "font-scale-body" }, text = t } end
	local function icon(path, class)
		return builtin.ImageView{ meta = class and { class = class } or nil, path = path,
			scaling = builtin.type.ImageViewScaling.AutoFit }
	end
	local function row(children) return builtin.BoxLayout{ orientation = H, children = children } end
	local Body = react.RegisterRecipe("HummerEasyZoningZoneBody", function(params)
		-- its own Esc: the Easy Zoning window's does not reach a window
		-- that has the focus [推測]
		react.useInputAction("IA_MENU_BACK", react.iaHandler(function() params.onBack() end))
		-- no picture for a type without one (a nil would end the row's list)
		local pic = zoneWindow.TYPE_ICON[params.type]
		local typeRow = pic and { icon(pic), text(params.typeText) } or { text(params.typeText) }
		-- the legend's padding as the Easy Zoning window's (layer.css.lua),
		-- not LayerLegendWrapper: wrapped in it, the window did not open
		-- ([計測, 40464])
		return builtin.BoxLayout{ children = { builtin.Component{
			meta = { class = "hummer-easy-zoning-legend" },
			layout = builtin.BoxLayout{
				orientation = V,
				children = {
					row(typeRow),
					-- bottom right, secondary with a red trash bin, as Town
					-- Zoning's "Delete zone"
					row({
						gui_react_util.makeHorizontalSpacer(),
						builtin.Button{
							-- 40 high as the Easy Zoning window's buttons, 8 below the type row (layer.css.lua)
							meta = { class = "secondary, hummer-easy-zoning-remove" },
							onClick = function() params.onDelete() end,
							-- in a Component, as Town Zoning's actionButton
							-- (zoning_layer.script.lua 366): its trash bin shows red
							content = builtin.Component{ layout = row({
								icon(zoneWindow.DELETE_ICON, "negative"), text(params.removeText) }) },
						},
					}),
				},
			},
		} } }
	end)
	-- a wrapper of builtin.Window, as vanilla's windows given to addWindow
	-- are. Made with RegisterRecipe, TF3 crashed in addWindow
	-- (NodeStorage.cpp:51); as a wrapper it did not [計測, e2e]
	return react.RegisterWrapperRecipe("HummerEasyZoningZoneWindow", builtin.Window, function(params)
		return builtin.Window{
			meta = { class = params.cls },
			title = params.title,
			closable = true,
			id = zoneWindow.KEY,
			onClose = function() params.onClose() end,
			content = Body(params),
		}
	end)
end

return zoneWindow
