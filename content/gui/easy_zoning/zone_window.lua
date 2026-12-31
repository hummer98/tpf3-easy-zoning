-- The zone window: opened beside the Easy Zoning
-- window while a zone is selected, with the zone's type (three buttons
-- that change it; a no-building zone's is only named), "Replace now" (not
-- for no building) with what it answered, and "Remove".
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
-- no-build grass, the others being buttons (uses below); the delete
-- button's trash bin as vanilla's entity windows (entity_window_util.tl 426)
zoneWindow.TYPE_ICON = {
	EZ_USE_N = "::/gui/construction/menu/filter_categories/grass.tga",
}
zoneWindow.DELETE_ICON = "::/gui/entity_window/icons/symbol_trash_bin.tga"
-- vanilla's bulldozer, not a second trash bin: the zone stays
zoneWindow.REPLACE_ICON = "::/gui/construction/build_control/symbol_bulldozer.tga"

-- The recipe, from the game's react, builtin and gui_react_util (the
-- spacer). params: title,
-- typeText, type (its key, for the picture), uses ({ use, key, text } for each
-- type it can be changed to, nil for a zone whose type stays) and onUse(use),
-- replaceText, replaceTip and onReplace() ("Replace now"; replaceText nil
-- for a zone without it), result (the line of its answer, or nil),
-- cls, removeText and onDelete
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
	-- the types to change to, the zone's own pressed: the Easy Zoning
	-- window's type buttons (the same class). selected is always given, as
	-- builtin's group then shows it over the one it kept from a click
	-- [ソース, builtin.lua 825, 40464]: a change the game script refuses
	-- leaves the button of the type the zone has
	local function useGroup(params)
		local buttons, selected = {}, -1
		for i, u in ipairs(params.uses) do
			if u.key == params.type then selected = i end
			buttons[i] = { content = row({
				builtin.Component{ meta = {
					class = "hummer-easy-zoning-swatch, hummer-easy-zoning-swatch-" .. u.use:lower() } },
				text(u.text),
			}) }
		end
		return builtin.ToggleButtonGroup{
			meta = { class = "hummer-easy-zoning-uses" },
			buttons = buttons,
			selected = selected,
			-- a zone always has a type
			deselectAllowed = false,
			onValueChange = function(index)
				local u = params.uses[index]
				if u then params.onUse(u.use) end
			end,
		}
	end
	local Body = react.RegisterRecipe("HummerEasyZoningZoneBody", function(params)
		-- its own Esc: the Easy Zoning window's does not reach a window
		-- that has the focus [推測]
		react.useInputAction("IA_MENU_BACK", react.iaHandler(function() params.onBack() end))
		local typeRow
		if params.uses then
			typeRow = useGroup(params)
		else
			-- no picture for a type without one (a nil would end the row's list)
			local pic = zoneWindow.TYPE_ICON[params.type]
			typeRow = row(pic and { icon(pic), text(params.typeText) } or { text(params.typeText) })
		end
		local children = { typeRow }
		if params.replaceText then
			-- by the types and at the left, away from Remove: the one acts on
			-- the buildings, the other on the zone
			children[#children + 1] = row({
				builtin.Button{
					meta = { class = "secondary, hummer-easy-zoning-replace", tooltip = params.replaceTip },
					onClick = function() params.onReplace() end,
					content = builtin.Component{ layout = row({
						icon(zoneWindow.REPLACE_ICON), text(params.replaceText) }) },
				},
				gui_react_util.makeHorizontalSpacer(),
			})
			if params.result then children[#children + 1] = text(params.result) end
		end
		-- bottom right, secondary with a red trash bin, as Town
		-- Zoning's "Delete zone"
		children[#children + 1] = row({
			gui_react_util.makeHorizontalSpacer(),
			builtin.Button{
				-- 40 high as the Easy Zoning window's buttons, 8 below the row above (layer.css.lua)
				meta = { class = "secondary, hummer-easy-zoning-remove" },
				onClick = function() params.onDelete() end,
				-- in a Component, as Town Zoning's actionButton
				-- (zoning_layer.script.lua 366): its trash bin shows red
				content = builtin.Component{ layout = row({
					icon(zoneWindow.DELETE_ICON, "negative"), text(params.removeText) }) },
			},
		})
		-- the legend's padding as the Easy Zoning window's (layer.css.lua),
		-- not LayerLegendWrapper: wrapped in it, the window did not open
		-- ([計測, 40464])
		return builtin.BoxLayout{ children = { builtin.Component{
			meta = { class = "hummer-easy-zoning-legend" },
			layout = builtin.BoxLayout{
				orientation = V,
				children = children,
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
