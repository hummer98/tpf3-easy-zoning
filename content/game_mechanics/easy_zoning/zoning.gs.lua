-- Easy Zoning's game script: the zones live in its state (the save), the
-- window and the probe change them with script events. The window draws
-- them on the ground while it is open (no guiUpdate).
-- The code is zoning.script.lua; the logic is easy_zoning/game.lua.
-- Never rename or move this file: a save names its scripts by their
-- resource names, and the GUI finds the state by this one
-- (game.GAME_SCRIPT, "hummer_easy_zoning::/game_mechanics/easy_zoning/zoning.gs").
function data()
	return {
		updateScript = { fileName = "zoning.script@update" },
		handleEventScript = { fileName = "zoning.script@handleEvent" },
	}
end
