-- The street-side decoration an N zone puts on the streets beside it:
-- with preventParcels a town lays no building
-- parcels on that side. It is invisible, costs nothing and has no
-- modifiers, so the street is otherwise the same. Only the game script
-- adds it (world.BLOCKER is this file's path).
function data()
return {
	-- years 1-2: never offered in the street decoration menu
	availability = {
		yearFrom = 1,
		yearTo = 2,
	},
	cost = {
		price = 0,
		priceScale = 0,
	},
	maintenance = {
		runningCosts = 0,
	},
	desc = {
		-- the base game's barrier icon: the decoration is never in a menu,
		-- so it needs no icon of its own
		icon = "::/infrastructure/edge_addons/barrier_a.tga",
		previewIcon = "::/infrastructure/edge_addons/barrier_a_preview.tga",
		name = _("EZ_BLOCKER_NAME"),
		description = _("EZ_BLOCKER_DESC"),
	},
	categoryList = {
		categories = {
			"hummer_easy_zoning_blocker",
		},
	},
	order = 0,
	repModel = "easy_zoning_blocker.mdl",
	length = 10.0,
	stretch = true,
	verticalAlignment = "Vertical",
	offset = 0.0,
	snapMode = "Side",
	skipSameInParallelStrip = false,
	-- off rail tracks, as the base game's side decorations; whether a
	-- street with tram tracks counts as "track" is not known (e2e 6 reads it)
	incompatibleTags = { "track" },
	modifiers = {},
	preventParcels = true,
}
end
