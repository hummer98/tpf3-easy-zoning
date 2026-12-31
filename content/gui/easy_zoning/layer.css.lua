-- Easy Zoning: where the window (layer.script.lua) sits. Its class is the
-- first while no layer window shows, the second while one does: that one
-- takes the same place, so the window moves right of it and its text stays
-- readable. Vanilla 40464 layers.css.lua: the layer windows at
-- {30, 0, 0, 80} (top, right, bottom, left) and 420 wide, the HUD filter at
-- {430, 0, 0, 80} and 210 wide; left 510 clears both. Selectors cannot
-- contain "_". As Town Zoning's zoning_layer.css.lua, the place only.
-- Top 64, not the layer windows' 30: at 30 the second button of the
-- top-left column covered the title, and right of the legend the row of
-- icons at the top middle of the screen covered the close button (e2e,
-- 3840x1620 frames, build 40464). That 64 clears both is not yet
-- seen in a frame (docs/e2e.md).
-- The zone window (zone_window.lua) sits right of the window, 10 apart as
-- the window is from the layer windows: 510 = 80 + 420 + 10, 940 = 510 +
-- 420 + 10. Both are 420 wide so these places hold; with the larger text
-- sizes the window is wider and the zone window's lefts move (at the end).
-- The legend's padding of both windows' content: vanilla's 12 of
-- R::LayerLegendWrapper (layers.css.lua 121), on a Component of ours, as
-- the windows wrapped in LayerLegendWrapper did not open [計測, 40464]. A class on
-- a builtin.Component needs "R::Component!": without R:: no rule matched
-- ([計測]; vanilla layers.css.lua 130).

function data()
	-- required here: the file is loaded without the game in the unit tests
	local ssu = require "::/gui/main/stylesheetutil.lua"
	local result = {}
	local a = ssu.makeAdder(result)
	a("Window!hummer-easy-zoning-window", { margin = { 64, 0, 0, 80 }, gravity = { 0, 0 }, size = { 420, -1 } })
	a("Window!hummer-easy-zoning-window-beside-layer", { margin = { 64, 0, 0, 510 }, gravity = { 0, 0 }, size = { 420, -1 } })
	a("Window!hummer-easy-zoning-zone-window", { margin = { 64, 0, 0, 510 }, gravity = { 0, 0 }, size = { 420, -1 } })
	a("Window!hummer-easy-zoning-zone-window-beside-layer", { margin = { 64, 0, 0, 940 }, gravity = { 0, 0 }, size = { 420, -1 } })
	a("R::Component!hummer-easy-zoning-legend", { padding = { 12, 12, 12, 12 } })
	-- the panel. The primary Auto zone across the
	-- window's width less the legend's padding (420 - 2 * 12); the class
	-- names the button, not its look: it is secondary while picking.
	-- Every button and toggle here is 40 high outside, so the rows read as
	-- one set (they were 34 to 40): vanilla's button padding 8
	-- (builtin.css.lua 140-145) around an icon 24 high, the size of
	-- vanilla's row icons (the mission-end rewards list, 24 x
	-- 24). minSize was read to be inside the padding only for the
	-- ToggleButtons of a ToggleButtonGroup
	-- [計測, 40456]); for a Button and a single ToggleButton it is not
	-- measured. The buttons here hold an icon 24 high, so a minSize 24
	-- high gives 40 either way: inside the padding it is 8 + 24 + 8,
	-- outside it the content 8 + 24 + 8 already reaches it. An icon lower
	-- than 24 would give 40 only if minSize is inside
	a("Button!hummer-easy-zoning-auto", { minSize = { 396, 24 } })
	-- the zone window's Replace now and Remove (zone_window.lua) as high as these, 8 below
	-- the row above as the rows here. Their row is a bare horizontal
	-- BoxLayout, so the gap is the margin of its tallest part, the button
	a("Button!hummer-easy-zoning-replace", { minSize = { -1, 24 }, margin = { 8, 0, 0, 0 } })
	a("Button!hummer-easy-zoning-remove", { minSize = { -1, 24 }, margin = { 8, 0, 0, 0 } })
	-- The gaps between the rows: 8, as vanilla's vertical rows' innerSpacing,
	-- 4 under the heading and the size line, which belong to what follows
	-- them. They are only about 2 apart without these. Our box is
	-- a bare BoxLayout, where a class does nothing, but its parts' margins
	-- do (tf3_gui_modding_notes.md, layouts). Each gap is the margin of the
	-- part above it, not below: the hint is vanilla's part and its gap
	-- above differs (4 under the size line, 8 under the draw row), which
	-- one class of ours on it could not tell. Margins are top, right,
	-- bottom, left. The heading: 8 below Auto, 4 above the uses
	a("TextView!hummer-easy-zoning-heading", { margin = { 8, 0, 4, 0 } })
	-- the draw row is a horizontal BoxLayout too, so its parts take the
	-- margins: 8 below the uses, 8 above the hint or the size line
	a("ToggleButtonGroup!hummer-easy-zoning-shapes", { margin = { 8, 0, 8, 0 } })
	-- 4 left of each toggle: the snap and clear toggles touched. The gap of
	-- vanilla's ActionButtonBar (innerSpacing
	-- 4); the right edge stays at the window's
	a("ToggleButton!hummer-easy-zoning-toggle", { minSize = { 24, 24 }, margin = { 8, 0, 8, 4 } })
	-- the size line (shown while picking): 4 above the hint it goes with
	a("TextView!hummer-easy-zoning-size", { margin = { 0, 0, 4, 0 } })
	-- below the hint the gaps are the margins of the parts below it, as
	-- the hint takes no class of ours: a class on makeInfoHint's part kept
	-- the window from opening. The red reason 8 below the hint; the
	-- waiting line 4 below the reason, so the two short state lines read
	-- as one pair (vanilla's paragraph gap 4), or 8 below the hint when no
	-- reason is shown
	-- These lines wrap at the content's width: without textAutoWrap a
	-- TextView keeps one line [計測], and the
	-- reason ran past the window's right edge (e2e [計測, 40464]).
	-- textAutoWrap with a width as vanilla's hint text (content_card.css.lua
	-- 229-240) and its red line (paradox.css.lua 45-48). 396 = 420 less the
	-- legend's padding 2 * 12: the Auto button's minSize, and the right edge
	-- the hint's box reaches (388 plus its padding 4 + 4). The lines have
	-- no padding of their own, so whether size is inside one does not matter
	local stateLineWidth = 420 - 2 * 12
	-- a list, not pairs: the rules stay in the order written
	for _, l in ipairs({ { "why", 8 }, { "waiting", 8 }, { "waiting-after-why", 4 } }) do
		a("TextView!hummer-easy-zoning-" .. l[1], { margin = { l[2], 0, 0, 0 },
			textAutoWrap = true, size = { stateLineWidth, -1 }, maxSize = { stateLineWidth, -1 } })
	end
	-- the hint (vanilla makeInfoHint) to the same right edge: vanilla's box
	-- is 380 wide plus its padding 4 + 4 (content_card.css.lua 230), 8 px
	-- short of the button's 396 [計測, an e2e frame: 12 px at 1.5]. The box
	-- 396 - 8, its text by the same 8 (324 + 8). The rule takes every hint
	-- in our legend, the zone window's too, which stays 420 at every text
	-- size: it holds as that window has no hint
	a("R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp", { size = { 388, -1 }, maxSize = { 388, -1 } })
	a("R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp TextView!info-hint-text!icon", { size = { 332, -1 }, maxSize = { 332, -1 } })
	-- a use's colour beside its word, as game.color draws the zone (the
	-- swatch is a builtin.Component: R:: as the legend's)
	a("R::Component!hummer-easy-zoning-swatch", { minSize = { 4, 18 }, maxSize = { 4, 18 }, margin = { 0, 6, 0, 0 } })
	a("R::Component!hummer-easy-zoning-swatch-r", { backgroundColor = { 0.012, 0.753, 0.235, 1 } })
	a("R::Component!hummer-easy-zoning-swatch-c", { backgroundColor = { 0.176, 0.408, 0.769, 1 } })
	a("R::Component!hummer-easy-zoning-swatch-i", { backgroundColor = { 0.855, 0.647, 0.125, 1 } })
	a("R::Component!hummer-easy-zoning-swatch-n", { backgroundColor = { 0.808, 0.125, 0.161, 1 } })
	-- even widths: the group's own class selects the buttons' minSize
	-- [計測, 40464]; the minSize is inside the
	-- buttons' padding. Four uses in the 396, two shapes left of the toggles;
	-- 24 high as the Auto button above
	a("ToggleButtonGroup!hummer-easy-zoning-uses ToggleButton", { minSize = { 88, 24 } })
	a("ToggleButtonGroup!hummer-easy-zoning-shapes ToggleButton", { minSize = { 80, 24 } })
	-- the single toggles (snap, clear; layer.script.lua toggle). Off: vanilla's BaseMedium ground of
	-- ToggleButton!unchecked kept, with the border of Button!secondary,
	-- AccentDark and its hover and active (default.css.lua 104-119), so an
	-- off toggle reads as a button and not as a gap. On: vanilla's checked
	-- ground and no border, as ToggleButton's own Invisible (builtin.css.lua
	-- 150-157). No :disabled rule: both toggles are always enabled, one that
	-- cannot be pressed is greyed by the class disabled below. The colours
	-- as numbers, as the swatches (color_internal.lua: AccentDark #345373,
	-- its hover #5b80a6, active #46698c, NeutralDark #4d4d4d)
	local none = { 0, 0, 0, 0 }
	a("ToggleButton!hummer-easy-zoning-toggle!unchecked", { borderColor = { 0.2025, 0.32625, 0.45, 1 } })
	a("ToggleButton!hummer-easy-zoning-toggle!unchecked:hover", { borderColor = { 0.3575, 0.50375, 0.65, 1 } })
	a("ToggleButton!hummer-easy-zoning-toggle!unchecked:active", { borderColor = { 0.275, 0.4125, 0.55, 1 } })
	a("ToggleButton!hummer-easy-zoning-toggle!checked", { borderColor = none })
	a("ToggleButton!hummer-easy-zoning-toggle!checked:hover", { borderColor = none })
	a("ToggleButton!hummer-easy-zoning-toggle!checked:active", { borderColor = none })
	-- clear while R, C or I is drawn, snap while auto-placing
	-- (layer.script.lua toggle): enabled for its tooltip, with the class
	-- disabled, grey as vanilla greys a disabled ToggleButton
	-- (builtin.css.lua 243-274: NeutralMedium #808080 ground, NeutralLight #b3b3b3 when checked, the icon NeutralDark;
	-- vanilla sets no border there, ours stays NeutralDark off, none on as
	-- the other states). The same with the pointer on it or
	-- pressing it: it is enabled, so vanilla's and our :hover and :active
	-- match too; written last, so they win if the game ranks rules as
	-- strong by order (as another mod's segmented buttons; whether a rule with more classes
	-- ranks higher is not known)
	local mid, light, dark = { 0.501961, 0.501961, 0.501961, 1 }, { 0.701961, 0.701961, 0.701961, 1 }, { 0.301961, 0.301961, 0.301961, 1 }
	for _, st in ipairs({ "", ":hover", ":active" }) do
		a("ToggleButton!hummer-easy-zoning-toggle!unchecked!disabled" .. st, { borderColor = dark, backgroundColor1 = mid })
		a("ToggleButton!hummer-easy-zoning-toggle!checked!disabled" .. st, { borderColor = none, backgroundColor1 = light })
	end
	a("ToggleButton!hummer-easy-zoning-toggle!disabled > FloatingLayout ImageView", { color = dark })
	-- Wider with the game's larger text sizes (font_scaling.css.lua: body
	-- 14, 17 and 19; the class sits on the root, as vanilla's own
	-- "!font-large Window!map-editor-window"): at large the four English
	-- uses were cut in the 420 (e2e [計測, 40464]). A use's button is 8 + the
	-- swatch 4 + 6 + the row's 4 + the word + 8 = 30 + the word; Commercial,
	-- the widest, is 88.3 at 17 and 98.7 at 19 (Lato, which matches the
	-- frames), so 118.3 and 128.7. Four of 124 and of 132 make the rows'
	-- width, so no button has to give way. Everything as wide as the
	-- window follows it, and the zone window moves right by as much. The
	-- small size keeps the rules above
	for _, f in ipairs({ { "!font-medium ", 124 }, { "!font-large ", 132 } }) do
		local font, use = f[1], f[2]
		local inner = 4 * use
		local wide = inner + 2 * 12
		a(font .. "Window!hummer-easy-zoning-window", { size = { wide, -1 } })
		a(font .. "Window!hummer-easy-zoning-window-beside-layer", { size = { wide, -1 } })
		a(font .. "Window!hummer-easy-zoning-zone-window", { margin = { 64, 0, 0, 80 + wide + 10 } })
		a(font .. "Window!hummer-easy-zoning-zone-window-beside-layer", { margin = { 64, 0, 0, 510 + wide + 10 } })
		a(font .. "Button!hummer-easy-zoning-auto", { minSize = { inner, 24 } })
		a(font .. "ToggleButtonGroup!hummer-easy-zoning-uses ToggleButton", { minSize = { use - 2 * 8, 24 } })
		for _, l in ipairs({ "why", "waiting", "waiting-after-why" }) do
			a(font .. "TextView!hummer-easy-zoning-" .. l, { size = { inner, -1 }, maxSize = { inner, -1 } })
		end
		-- the hint's box and text by the same steps as at small: 8 and 64 under
		a(font .. "R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp",
			{ size = { inner - 8, -1 }, maxSize = { inner - 8, -1 } })
		a(font .. "R::Component!hummer-easy-zoning-legend R::Component!info-hint-comp TextView!info-hint-text!icon",
			{ size = { inner - 64, -1 }, maxSize = { inner - 64, -1 } })
	end
	return result
end
