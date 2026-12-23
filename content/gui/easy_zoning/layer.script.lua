-- Easy Zoning: the button next to the game's layer buttons
-- (layer_button.res.lua) and the window it opens.
--
-- In the window, one row as Town Zoning's: under "Add zone" the two adds
-- as one group of icon buttons, then snap and clear as icon toggles:
--   * "Junction": the zones follow the mouse, snapped to the
--     nearest junction (pick); a click sets the centre, the mouse sets the
--     size (size), a second click adds the three zones. Right-click or Esc
--     cancels.
--   * "No building": two clicks, the diagonal of an axis-aligned rectangle.
--   * A click on a zone selects it (edit): its points are drawn; a press on
--     one grabs it, a double-click on an edge adds a point, a right-click on
--     a point deletes it, a right-click elsewhere or Esc leaves it.
--   * While a zone is selected, the zone window (zone_window.lua) shows
--     beside the window: the zone's type and "Remove" (with a trash bin). Its ✕, Esc or a
--     right-click off a point leaves the zone.
--   * Snap on (default) pulls a released point to a junction or a street.
--   * While the window is open the zones are drawn on the map, the towns
--     data layer is open beside it and the layer buttons do not close it
--; while a layer window shows, the window sits
--     right of it (layer.css.lua).
-- What a click means is controller.lua and what the layers do on close is
-- layers.lua (pure, unit tested); this file turns the mouse into world
-- points, sends the events and draws. The e2e bridge (e2e_bridge.lua)
-- drives the same controller, hosted by the button, which is mounted for
-- the whole game.
--
-- Everything that needs the game (ug_require, api) is inside build(), run
-- from data(): the unit tests load this file without the game.
local module = nil

local function build()
	local react = ug_require "::/gui/main/react.lua"
	local builtin = ug_require "::/gui/main/builtin.lua"
	local tool_react_util = ug_require "::/gui/main/tool_react_util.tl"
	local main_mod_button_area = ug_require "::/gui/main/main_mod_button_area.tl"
	local game_react_globals = ug_require "::/gui/main/game_react_globals.tl"
	local gui_react_util = ug_require "::/gui/main/gui_react_util.tl"
	-- as Town Zoning's window: the (i) hint
	local content_card = ug_require "::/gui/main/content_card.tl"
	local controller = require "hummer_easy_zoning::/gui/easy_zoning/controller.lua"
	local layers = require "hummer_easy_zoning::/gui/easy_zoning/layers.lua"
	local bridge = require "hummer_easy_zoning::/gui/easy_zoning/e2e_bridge.lua"
	local dialog = require "hummer_easy_zoning::/gui/easy_zoning/migrate_dialog.lua"
	local zone_window = require "hummer_easy_zoning::/gui/easy_zoning/zone_window.lua"
	local input = require "hummer_easy_zoning::/easy_zoning/input.lua"
	local game = require "hummer_easy_zoning::/easy_zoning/game.lua"
	local gameWorld = require "hummer_easy_zoning::/easy_zoning/world.lua"
	local zones = require "hummer_easy_zoning::/easy_zoning/zones.lua"

	local WINDOW_ID = "hummer_easy_zoning.window"
	local TOOL = "hummer_easy_zoning"
	local ICON = "::/gui/construction/menu/menu_categories/category_town.tga"
	-- the window's buttons, the game's own pictures (as Town Zoning's): the
	-- construction menu's junction and grass (Town Zoning's no-build), the
	-- street builder's snapping and the bulldozer. Named without "@2x", as
	-- vanilla names the files that exist only as "@2x" [ソース, gui.zip].
	-- cancel: the window's own cross, 24 px as the junction (48x48 @2x;
	-- vanilla's mod manager uses it, mod_manager_react_util.tl 2805), for
	-- Cancel while picking: the junction there read as "pick again"
	local ICONS = {
		pick = "::/gui/construction/menu/filter_categories/intersection.tga",
		cancel = "::/gui/builtin/window/icons/symbol_close.tga",
		snap = "::/gui/construction/street_builder/snapping.tga",
		clear = "::/gui/construction/build_control/symbol_bulldozer.tga",
	}
	local ACTIVE_EVENT = "hummer_easy_zoning.active"
	-- the layer bar's events (gui/layers/layers_button_ridge.tl): assist
	-- mode, the layer's colours, open and close
	local ASSIST_EVENT = "constructionMenuActive"
	local CONFIG_EVENT = "preferredLayerConfig"
	local OPEN_EVENT = "openLayerRidge"
	local CLOSE_EVENT = "closeLayerRidge"
	-- the window's place (layer.css.lua): right of the layer window while
	-- one shows, else where that window is
	local CLASS_EVENT = "hummer_easy_zoning.windowClass"
	local CLASS = "hummer-easy-zoning-window"
	local CLASS_BESIDE = "hummer-easy-zoning-window-beside-layer"
	-- steps between two looks at the layers (Town Zoning's LAYER_CHECK_STEPS)
	local LAYER_EVERY = 5
	-- pixels the mouse may move between press and release for a click
	local CLICK_SLOP = 6
	-- the edit marks: a square of this many grab reaches per point
	local MARK = 0.3
	-- white: the edit points when no zone is read
	local MARK_COLOR = { 1, 1, 1, 0.8 }
	-- the uses as the panel's group lists them
	local USE_ORDER = { "R", "C", "I", "N" }
	local EDIT_KEY = game.DRAW_PREFIX .. "edit"
	-- seconds between two reads of the game script's state
	local READ_EVERY = 0.25

	local H = builtin.type.Orientation.Horizontal
	local V = builtin.type.Orientation.Vertical

	-- the window's state, one table (a Lua function has only so many upvalues)
	local S = {
		ctl = nil,
		open = false,
		revision = nil,  -- the game script's revision last read
		seqN = 0,
		press = nil,     -- { x, y, button, spent } of the last press; spent: a double's own that closed a polygon
		doubleAt = nil,  -- { x, y, step } of such a double when it came with no press open
		cornerAt = nil,  -- { x, y } of the last left click when it closed a polygon on its first corner
		clickTaken = false, -- the last left release was the tool's click: take its Clicked
		shown = nil,     -- what the last panel build put on its buttons (probe's buttons)
		mouse = nil,     -- { x, y } of the last mouse event
		marks = {},      -- keys of the edit marks drawn
		marked = {},     -- the same keys as a set
		markH = nil,     -- the half size of the point marks last drawn
		draftDrawn = false, -- the last full draw showed a drag's draft
		markSig = nil,   -- what the preview marks last drawn showed (drawn again when it moves)
		bump = nil,      -- redraws the panel (set while it is mounted)
		readAt = nil,
		waiting = 0,     -- the streets waiting to be rebuilt (the state's wait)
		dialogErr = nil, -- the migration dialog's last error logged
		g = {},          -- game.overlay's record of the zones drawn
		dragKeys = {},   -- the zone keys drawn in a drag's shape (a set), put back when it ends
		selKeys = {},    -- the zone keys drawn in the selected look (a set), put back when it leaves
		drawn = 0,       -- the zone keys on the map
		step = 0,        -- the panel's steps (the right-click and back fold)
		clock = nil,     -- api.type.Clock, made once
		-- the layer bar: assist sent, the layer
		-- before the window opened, the button opened, what closing did,
		-- the layer last read, the colours and their version; the layer read
		-- just before the push (which pops the layer tool) and the
		-- window class last told
		lay = { assist = false, before = nil, opened = nil, restored = nil, now = nil, config = nil, version = 0,
			pendingBefore = nil, cls = nil },
		-- the zone window: shown, its zone, type and
		-- class, the serial of the last one opened (the probe's
		-- ui.zoneStaleClose names a window by it), what it was opened for (sig: nothing is done
		-- while that stays), its params, the last error and the one logged
		zw = { open = false, zone = nil, type = nil, cls = nil, serial = 0, sig = nil, params = nil,
			err = nil, logged = nil, deleted = nil },
	}

	local function T(key)
		if type(_) == "function" then return _(key) end
		return key
	end

	local function log(msg) print("[EasyZoning] " .. tostring(msg)) end

	-- microseconds from one Clock (api.type.Clock.new():getTime(), the GUI's
	-- timer; os.clock is the process's CPU time on Linux), nil without one
	local function micros()
		if S.clock == nil then
			local ok, c = pcall(function() return api.type.Clock.new() end)
			S.clock = ok and c or false
		end
		if not S.clock then return nil end
		local ok, t = pcall(function() return S.clock:getTime() end)
		if ok and type(t) == "number" then return t end
		return nil
	end

	-- the preview reads the streets and the buildings from the GUI with the
	-- game script's readers
	S.ctl = controller.new({
		readNet = gameWorld.readNet,
		readBuildings = gameWorld.readBuildings,
		nearestNode = gameWorld.nearestNode,
		gameTime = gameWorld.gameTime,
		clock = micros,
		-- the camera's angle a rectangle turns with (controller.rectAngle;
		-- .w is the angle).
		-- The controller's call pcalls it: no camera reads as axis-aligned
		cameraAngle = function() return api.gui.camera.getCameraData().w end,
		log = log,
	})

	-- The town at a world point: the town whose area holds it (the area is
	-- the nearest town's, getClosestTown; callable from the GUI Lua
	-- [【計測】]). nil when it cannot be read.
	S.ctl.townAt = function(p)
		local ok, t = pcall(function()
			return api.engine.util.town.getClosestTown(api.type.Vec3f.new(p[1], p[2], 0))
		end)
		if ok and type(t) == "number" and t >= 0 then return t end
		return nil
	end

	-- A town's name for the list and the refusal, read when drawn (a town
	-- can be renamed). getEntityName read a name in the GUI Lua [【計測】
	-- by others]; on a town it is the plan's guess,
	-- read in e2e 9. nil when it cannot be read: the texts go without it.
	local function nameOf(town)
		local ok, n = pcall(function() return api.engine.util.getEntityName(town) end)
		if ok and type(n) == "string" and n ~= "" then return n end
		return nil
	end

	------------------------------------------------------------------------
	-- the game
	------------------------------------------------------------------------

	-- The game script's state as plain tables, or nil. The GUI reads the
	-- component's state as Town Zoning does; bridge.plain copies it out of
	-- whatever the engine hands back.
	local function readState()
		local ok, s = pcall(function()
			local e = api.engine.system.gameScriptSystem.getEntityForGameScript(game.GAME_SCRIPT)
			if type(e) ~= "number" or e < 0 then return nil end
			local gs = api.engine.getComponent(e, api.type.ComponentType.GAME_SCRIPT)
			return gs and gs.state
		end)
		if not ok or s == nil then return nil end
		return s
	end

	local function field(s, k)
		local ok, v = pcall(function() return s[k] end)
		if ok then return v end
		return nil
	end

	-- Sends one event to the game script; seq comes back in state.last, so a
	-- refusal (which leaves the revision) is still seen. Returns true and the
	-- seq (the migration dialog keeps it for the probe).
	local function send(ev)
		if not ev then return false end
		S.seqN = S.seqN + 1
		local seq = (os.time() % 100000) * 1000 + S.seqN % 1000
		local param = {}
		for k, v in pairs(ev.param or {}) do param[k] = v end
		param.seq = seq
		local ok, e = pcall(function()
			api.cmd.sendCommand(api.cmd.makeScriptingSendEventCmd(game.MOD, game.MOD, ev.name, param))
		end)
		if not ok then
			log("could not send " .. tostring(ev.name) .. ": " .. tostring(e))
			return false
		end
		controller.wait(S.ctl, seq)
		return true, seq
	end

	local function redraw()
		if S.bump then pcall(S.bump) end
	end

	-- The zones on the map, only while the window is open (the game script no longer draws them). game.overlay
	-- skips a revision it drew already; closing forgets it, so an opening
	-- draws all again.
	local showSelected -- below: the selected zone's look, set again after a draw
	local function drawZones()
		local before = S.g.drawn
		local ok, g, n = pcall(game.overlay, { zones = S.ctl.zones, revision = S.revision }, S.g, gameWorld, S.open)
		if ok then
			S.g, S.drawn = g, n or 0
			-- a draw (or a close) set every key again: no drag shape, and no
			-- selected look, is left
			if not S.open or g.drawn == nil or g.drawn ~= before then S.dragKeys, S.selKeys = {}, {} end
			if showSelected then showSelected() end
		else
			log("could not draw the zones: " .. tostring(g))
		end
	end

	-- reads the zones when the revision moved, and the answer to the last
	-- event sent; true when the window shows something else now
	local function refresh(force)
		local s = readState()
		if s == nil then return false end
		local changed = false
		local rev = field(s, "revision")
		if force or rev ~= S.revision then
			S.revision = rev
			controller.setZones(S.ctl, bridge.plain(field(s, "zones")) or {})
			if S.open then drawZones() end
			changed = true
		end
		-- the waiting count moves without the revision (a rebuild taken
		-- from the list): the state's count as it is, not counted again
		local waiting = 0
		local w = field(s, "wait")
		-- the keys only: copying every item four times a second is waste
		if not pcall(function() for _ in pairs(w) do waiting = waiting + 1 end end) then waiting = 0 end
		if waiting ~= S.waiting then
			S.waiting = waiting
			changed = true
		end
		if S.ctl.waitSeq ~= nil and controller.receive(S.ctl, bridge.plain(field(s, "last"))) then
			changed = true
		end
		return changed
	end

	------------------------------------------------------------------------
	-- the layers (as Town Zoning's zoning_layer.script.lua)
	------------------------------------------------------------------------

	local function isVisible(id)
		local ok, v = pcall(api.gui.byId.isVisibleRecursive, id)
		return ok and v == true
	end

	local function collect(ids)
		return api.gui.contextHelper.collectSubjectStates(ids)
	end

	local function readLayer()
		return layers.read(isVisible, collect)
	end

	local function fire(name, param)
		local ok, e = pcall(react.fireEvent, nil, name, param)
		if not ok then log("could not fire " .. name .. ": " .. tostring(e)) end
		return ok
	end

	-- the layer bar in ConstructionMenuAssist while on: its buttons open a
	-- layer window beside the window instead of pushing their tool, which
	-- closed it (layers_button_ridge.tl 190-231, 272-282)
	local function setAssist(on)
		if S.lay.assist == on then return end
		S.lay.assist = on
		fire(ASSIST_EVENT, { active = on })
	end

	local function openLayer(id)
		return fire(OPEN_EVENT, { layer = id, stack = true })
	end

	-- the towns layer, the first time assist goes on in this opening: the
	-- layer open before is read first, closing goes back to it
	local function openTowns()
		if S.lay.opened ~= nil then return end
		-- by now the push has closed that layer: the one read before it
		if S.lay.pendingBefore ~= nil then
			S.lay.before = S.lay.pendingBefore
			S.lay.pendingBefore = nil
		else
			S.lay.before = readLayer()
		end
		S.lay.opened = layers.TOWNS_BUTTON
		openLayer(layers.TOWNS_BUTTON)
	end

	-- the window's class for a layer read: beside any layer window (the
	-- HUD filter's tag is not read, it is unknown, and left 510 clears it too)
	local function classOf(now)
		if now == nil or now == "none" then return CLASS end
		return CLASS_BESIDE
	end

	-- Town Zoning's updateDataLayers: assist while the window is visible;
	-- the construction menu's own while it is visible (switching it off
	-- would break the construction menu), then neither assist nor towns
	local function updateLayers()
		if isVisible(layers.CONSTRUCTION_ID) then
			S.lay.assist = false
		else
			local vis = isVisible(WINDOW_ID)
			setAssist(vis)
			if vis then openTowns() end
		end
		-- collapsing the bar closes the layer window without a config
		-- event: the colours are shown only while a layer is open
		local now = readLayer()
		if now ~= S.lay.now then
			S.lay.now = now
			S.lay.version = S.lay.version + 1
			redraw()
		end
		-- against the class told, not now: the probe's ui read sets now
		local cls = classOf(now)
		if cls ~= S.lay.cls then
			S.lay.cls = cls
			fire(CLASS_EVENT, cls)
		end
	end

	-- the window closes: assist off (it collapses the bar and the layer
	-- opened beside), then back to the layer open before (layers.lua)
	local function closeLayers()
		S.lay.pendingBefore = nil
		local now = readLayer()
		S.lay.now = now
		if S.lay.assist and not isVisible(layers.CONSTRUCTION_ID) then
			fire(ASSIST_EVENT, { active = false })
		end
		S.lay.assist = false
		S.lay.config = nil
		if S.lay.opened == nil then
			S.lay.restored = "skip"
			return
		end
		local action = layers.restoreAction(S.lay.before, now)
		local id = layers.openId(action)
		if action == "close" then
			fire(CLOSE_EVENT, nil)
		elseif id then
			openLayer(id)
		elseif action == "keep" then
			-- the collapse closed the towns layer: open it again
			openLayer(layers.TOWNS_BUTTON)
		elseif layers.BUTTON[now] then
			-- the player's own layer, closed by the collapse as well
			action = "reopen:" .. layers.BUTTON[now]
			openLayer(layers.BUTTON[now])
		end
		S.lay.restored = action or "none"
		S.lay.opened = nil
	end

	-- what the probe's ui command shows of the layers
	local function layerView()
		local l = S.lay
		return { assist = l.assist == true, assistKind = l.assist and "ConstructionMenuAssist" or "StandaloneTool",
			before = l.before, opened = l.opened, restored = l.restored, now = l.now }
	end

	------------------------------------------------------------------------
	-- the mouse
	------------------------------------------------------------------------

	-- the terrain point under a screen pixel; getTerrainPosition does not
	-- follow the mouse while a button is held, so this is used throughout
	local function world(x, y)
		local ok, p = pcall(function()
			local near = api.gui.camera.screen2World(api.type.Vec3f.new(x, y, 0))
			local far = api.gui.camera.screen2World(api.type.Vec3f.new(x, y, 1))
			return api.gui.camera.traceToTerrain(near, far, 0, 60)
		end)
		if ok and p then return { p.x, p.y } end
		return nil
	end

	-- the reach in metres of px pixels at this pixel (to its right): a
	-- point's handle (HANDLE_PX) or an edge's (EDGE_PX)
	local function reach(x, y, px)
		return input.grabMetres(world(x, y), world(x + (px or controller.HANDLE_PX), y))
	end

	local function unmark(key)
		pcall(function() api.gui.mission.removeZone(key) end)
	end

	local function clearMarks()
		for _, key in ipairs(S.marks) do unmark(key) end
		S.marks, S.marked, S.draftDrawn, S.markSig = {}, {}, false, nil
	end

	local function mark(key, poly, color)
		-- setZone with no points took TF3 down, pcall or not; 1 or 2
		-- were not tried and draw no area, so fewer than 3 is not sent
		if type(poly) ~= "table" or #poly < 3 then return end
		local ok = pcall(function()
			local pts = {}
			for _, p in ipairs(poly) do pts[#pts + 1] = api.type.Vec2f.new(p[1], p[2]) end
			api.gui.mission.setZone(key, pts, true, api.type.Vec4f.new(color[1], color[2], color[3], color[4]), false, false)
		end)
		if ok and not S.marked[key] then
			S.marked[key] = true
			S.marks[#S.marks + 1] = key
		end
	end

	local function square(p, h)
		return { { p[1] - h, p[2] - h }, { p[1] + h, p[2] - h }, { p[1] + h, p[2] + h }, { p[1] - h, p[2] + h } }
	end

	-- what the preview marks show: drawn again only when it moves (a Moved
	-- on the same junction at the same size draws nothing)
	local function markSig(c)
		local at = c.pickAt
		return table.concat({ tostring(c.mode), tostring(c.size), tostring(c.made),
			tostring(at and at.node), tostring(c.use), tostring(c.shape),
			tostring(c.draft and (c.draft.pts and #c.draft.pts or "r")) }, "|")
	end

	-- A drag's shape is drawn as the zone itself, in its colours, under the
	-- zone's own keys (game.dragShapes): a white shape over the coloured
	-- one hid which use the zone has (the user's test play, 2026-12-21).
	-- only: the parcels to draw again, or all of the zone.
	local function drawDragZones(draft, only)
		local z = controller.zone(S.ctl, S.ctl.selected)
		for _, sh in ipairs(game.dragShapes(z, draft, only)) do
			if gameWorld.setZone(sh.key, sh.poly, sh.color) then
				S.dragKeys[sh.key] = true
				-- the drag's shape replaced the selected look under this key
				S.selKeys[sh.key] = nil
			end
		end
	end

	-- The selected zone in a drag's look (game.dragShapes with its own
	-- polys): its colours at DRAG_ALPHA, the others at ALPHA (the user:
	-- 「操作中、という点でドラッグと選択中は同じ色でいいのでは」). By key, as
	-- the drag: nothing lies over the overlay. Empty when nothing is
	-- selected, out of edit mode or closed.
	local function selShapes()
		local want = {}
		if not (S.open and S.ctl.mode == "edit") then return want end
		local z = controller.zone(S.ctl, S.ctl.selected)
		if not z then return want end
		for _, sh in ipairs(game.dragShapes(z, zones.polysOf(z))) do want[sh.key] = sh end
		return want
	end

	-- the keys set to the overlay's own look; a key it no longer draws goes
	local function overlayLook(keys)
		if next(keys) == nil then return end
		if S.open then
			for _, sh in ipairs(game.shapes({ zones = S.ctl.zones })) do
				if keys[sh.key] then
					gameWorld.setZone(sh.key, sh.poly, sh.color)
					keys[sh.key] = nil
				end
			end
		end
		for key in pairs(keys) do gameWorld.removeZone(key) end
	end

	-- Sets only the keys whose look changes: a Moved draws marks again,
	-- and setting every key of the zone each time would redo the overlay.
	-- A key a drag holds is left to the drag (undrag puts it back).
	function showSelected()
		local want = selShapes()
		local back = {}
		for key in pairs(S.selKeys) do
			if not want[key] then
				S.selKeys[key] = nil
				if not S.dragKeys[key] then back[key] = true end
			end
		end
		overlayLook(back)
		for key, sh in pairs(want) do
			if not S.dragKeys[key] and not S.selKeys[key] then
				if gameWorld.setZone(key, sh.poly, sh.color) then S.selKeys[key] = true end
			end
		end
	end

	-- the zone keys a drag drew put back as the overlay draws them (the
	-- drag ended, was refused or the selection moved); only those keys,
	-- not the whole overlay
	local function undrag()
		if next(S.dragKeys) == nil then return end
		local keep = S.dragKeys
		S.dragKeys = {}
		if not S.open then return end
		-- a key of the zone still selected goes back to the selected look,
		-- not the overlay's (one set, not two)
		for key, sh in pairs(selShapes()) do
			if keep[key] then
				if gameWorld.setZone(key, sh.poly, sh.color) then S.selKeys[key] = true end
				keep[key] = nil
			end
		end
		-- a key the state no longer draws goes (not reached today: a zone
		-- goes only with a new revision, whose overlay draw empties dragKeys first)
		overlayLook(keep)
	end

	-- The marks of the mode: the points of the zone being edited and the
	-- shape while a point is dragged, the first corner of an N zone and the
	-- rectangle to the mouse, the zones of the junction while picking and
	-- sizing. The zones themselves are drawZones.
	local function drawMarks()
		clearMarks()
		S.draftMarks = nil
		if not S.open then return end
		local c = S.ctl
		local m = S.mouse
		local h = (m and reach(m[1], m[2], input.GRAB_PX) or input.GRAB_FALLBACK_M) * MARK
		S.markH = h
		S.markSig = markSig(c)
		local draft = c.mode == "edit" and controller.draft(c)
		-- a refused shape (or no drag) shows the zone's own
		if not draft then undrag() end
		if c.mode == "edit" then
			if draft then
				drawDragZones(draft)
				S.draftDrawn = true
			end
			-- white points read as no use: they take the selected zone's
			local col = controller.markColor(c) or MARK_COLOR
			for i, p in ipairs(controller.points(c)) do mark(EDIT_KEY .. "_p" .. i, square(p, h), col) end
			if c.drag then mark(EDIT_KEY .. "_g", square(c.drag.p, h), col) end
		elseif c.mode == "draw" then
			-- the draft in its use's colour: the area under the points, the
			-- first point doubled when a click there closes the polygon
			local dm = controller.draftMarks(c)
			local drawn = { points = 0, area = 0, line = 0 }
			if dm then
				local col = dm.color
				-- counted first: setZone with no points crashed TF3
				if dm.area and #dm.area >= 3 then
					mark(EDIT_KEY .. "_r", dm.area, { col[1], col[2], col[3], 0.5 })
					drawn.area = 1
				end
				for i, p in ipairs(dm.points) do
					local side = (i == 1 and dm.big) and 2 * h or h
					mark(EDIT_KEY .. "_p" .. i, square(p, side), { col[1], col[2], col[3], 0.95 })
				end
				drawn.points = #dm.points
				-- one point: a band from it to the mouse, as wide as its mark,
				-- so the first edge shows before a second click (no area yet)
				if dm.line then
					mark(EDIT_KEY .. "_l", controller.band(dm.line[1], dm.line[2], h), { col[1], col[2], col[3], 0.95 })
					drawn.line = 1
				end
			end
			S.draftMarks = drawn
		elseif c.mode == "pick" or c.mode == "size" then
			for _, sh in ipairs(controller.shapes(c)) do mark(EDIT_KEY .. "_pv_" .. sh.key, sh.poly, sh.color) end
		end
		-- after the drag's keys: a selection moved or gone shows here
		showSelected()
	end

	-- A Moved of a drag sets again only what moves: the parcels holding the
	-- dragged point (controller.draft names them) and the grabbed square.
	-- The other marks stay as the last full draw left them; redrawing all
	-- on every Moved removed and set each mark of the zone. Not a throttle
	-- on api.util.getApplicationTime: called off the GUI main thread it
	-- takes the process down past pcall (TF3 knowledge gui.md, execution
	-- model), and which thread runs a mouse handler is not known.
	local function drawDrag()
		local c = S.ctl
		if not (S.open and c.mode == "edit" and c.drag and S.draftDrawn and S.markH) then return drawMarks() end
		local draft, changed = controller.draft(c)
		-- a refused shape shows the old one: the full draw handles that
		if not draft or type(changed) ~= "table" then return drawMarks() end
		drawDragZones(draft, changed)
		local key = EDIT_KEY .. "_g"
		unmark(key)
		mark(key, square(c.drag.p, S.markH), controller.markColor(c) or MARK_COLOR)
	end

	-- the window api the zone window and the migration dialog open in:
	-- game_react_globals' getDefaultWindowApi, else the default window
	-- container's
	local function windowApi()
		if type(game_react_globals.getDefaultWindowApi) == "function" then
			local ok, w = pcall(game_react_globals.getDefaultWindowApi)
			if ok and w then return w end
		end
		return game_react_globals.getDefaultWindowContainer():get():getApi()
	end

	-- the zone window follows the controller's state (set below, after
	-- clicked(), which runs its Remove). It is called at the ways out that
	-- every change of the state passes, not in each
	-- controller function
	local syncZoneWindow
	-- the same, for the mouse's way out: it runs on every press and click
	-- (not on a move, which returns before handled()), so with the
	-- window open on the same selection it does not look the zone up; a
	-- zone's type or the window's place change in a refresh or a class
	-- event, which sync in full
	local function syncZoneWindowMoved()
		local c = S.ctl
		if S.zw.seenOpen == S.open and S.zw.seenMode == c.mode and S.zw.seenSel == c.selected then return end
		syncZoneWindow()
	end

	-- the result of a controller handler: send its event, show the change
	local function handled(consumed, ev)
		if ev then send(ev) end
		drawMarks()
		redraw()
		syncZoneWindowMoved()
		return consumed == true
	end

	-- the game's "back" (Esc, onBack): a step back, or the window closes
	local function back(onClose)
		if controller.back(S.ctl, S.step) then
			drawMarks()
			redraw()
			syncZoneWindow()
		else
			onClose()
		end
	end

	-- the mouse event within a click's reach of at ({ x, y })
	local function near(evt, at)
		return math.abs(evt.x - at.x) <= CLICK_SLOP and math.abs(evt.y - at.y) <= CLICK_SLOP
	end

	local function hasPoly(c)
		return c.mode == "draw" and c.draft ~= nil and c.draft.kind == "poly"
	end

	local function onMouse(evt)
		local Type = api.gui.mouse.Event.Type
		local c = S.ctl
		S.mouse = { evt.x, evt.y }
		if evt.type == Type.Pressed then
			-- the press of a double told before it, in the same step and
			-- place: the double's own, not a new one (see DoubleClicked)
			local d = S.doubleAt
			S.doubleAt = nil
			S.press = { x = evt.x, y = evt.y, button = evt.button,
				spent = d ~= nil and evt.button == 0 and d.step == S.step and near(evt, d) }
			S.clickTaken = false
			if evt.button == 2 then
				-- handled on Clicked; claiming it keeps the game's "back" off
				return c.mode ~= "idle"
			end
			if evt.button ~= 0 then return false end
			local p = world(evt.x, evt.y)
			-- left to the game unless controller.PASS_PRESS is false (controller.press);
			-- off the terrain too, so false claims it as the build before did
			if not p then
				-- a rectangle still held from a lost release goes with it
				if c.mode == "draw" then controller.press(c, nil) end
				return controller.PASS_PRESS == false and c.mode ~= "idle" and c.mode ~= "edit"
			end
			-- a press on a point keeps the camera from panning while dragging
			return handled(controller.press(c, p, reach(evt.x, evt.y, controller.HANDLE_PX)))
		elseif evt.type == Type.Moved then
			local p = world(evt.x, evt.y)
			if c.drag or controller.holding(c) then
				if c.drag then
					if p then controller.move(c, p) end
					drawDrag()
				else
					controller.move(c, p, reach(evt.x, evt.y, controller.CLOSE_PX))
					drawMarks()
				end
				return true
			end
			if c.mode == "draw" then
				-- off the terrain too: the draft's area to the mouse goes
				controller.move(c, p, reach(evt.x, evt.y, controller.CLOSE_PX))
			elseif p then
				local grab = c.mode == "edit" and reach(evt.x, evt.y, controller.HANDLE_PX) or nil
				local edge = c.mode == "edit" and reach(evt.x, evt.y, controller.EDGE_PX) or nil
				controller.move(c, p, grab, edge)
			end
			-- the window's text (size, refusal) follows the same signature
			if markSig(c) ~= S.markSig then
				drawMarks()
				redraw()
			elseif c.mode == "draw" then
				-- the area to the mouse moves on every Moved
				drawMarks()
			end
			return false
		elseif evt.type == Type.Released then
			local press = S.press
			S.press = nil
			if evt.button ~= 0 then return false end
			S.cornerAt = nil
			-- the release of the double that closed a polygon: no corner of
			-- the next one. Known by its press, not by the steps since the
			-- close: a button is held for as long as the player likes (e2e:
			-- a double-click 60 ms apart was too slow for one step), and the
			-- next press is a new one. Released away from its press it ends a
			-- drag of the map: the game's, as any other drag's
			if press and press.spent then
				S.clickTaken = near(evt, press)
				return S.clickTaken
			end
			local p = world(evt.x, evt.y)
			local took = false
			if c.drag or controller.holding(c) then
				-- a rectangle ends where it is released, however far it was dragged
				took = handled(controller.click(c, p))
			elseif press and press.button == 0 and near(evt, press) then
				-- the reaches let a click on the selected zone's point or edge keep it
				-- in draw the reach closes a polygon on its first point
				local grab = (c.mode == "edit" and reach(evt.x, evt.y, controller.HANDLE_PX))
					or (c.mode == "draw" and reach(evt.x, evt.y, controller.CLOSE_PX)) or nil
				local edge = c.mode == "edit" and reach(evt.x, evt.y, controller.EDGE_PX) or nil
				local drawing = hasPoly(c)
				took = handled(controller.click(c, p, grab, edge))
				if drawing and c.draft == nil then S.cornerAt = { x = evt.x, y = evt.y } end
			end
			-- the press went to the game (PASS_PRESS), so its Clicked may select a
			-- tree or a building under the click; a click the tool took keeps it
			S.clickTaken = took
			return took
		elseif evt.type == Type.Clicked and evt.button == 0 then
			local took = S.clickTaken == true
			S.clickTaken = false
			return took
		elseif evt.type == Type.Clicked and evt.button == 2 then
			-- right-clicks are taken on Clicked, not Released: we read that they come as
			-- Pressed + Clicked without Released, and that a double-click comes after its
			-- first click's Released [guess, 【推測】; the order is not measured]
			local p = world(evt.x, evt.y)
			return handled(controller.right(c, p, reach(evt.x, evt.y, controller.HANDLE_PX), S.step))
		elseif evt.type == Type.DoubleClicked and evt.button == 0 then
			local p = world(evt.x, evt.y)
			local px = c.mode == "draw" and controller.CLOSE_PX or controller.EDGE_PX
			-- S.press still open: the double came on its second press, before
			-- that click's release, so no point of the double's own is drawn yet
			local drawing = hasPoly(c)
			local took = handled(controller.double(c, p, reach(evt.x, evt.y, px), S.press ~= nil))
			-- this double closed the polygon, or its first click did on the
			-- first corner: its second click is spent. Any other double without
			-- a draft (two quick clicks apart, a point just taken back) is a
			-- click that draws. The release is still to come when the double
			-- came on the press [計測, 40464], whichever of the two was told
			-- first (not known)
			if (drawing and c.draft == nil)
				or (c.mode == "draw" and c.shape == "poly" and S.cornerAt and near(evt, S.cornerAt)) then
				if S.press then
					S.press.spent = true
				else
					S.doubleAt = { x = evt.x, y = evt.y, step = S.step }
				end
			end
			return took
		end
		return false
	end

	------------------------------------------------------------------------
	-- the window
	------------------------------------------------------------------------

	local function text(t, class)
		return builtin.TextView{ meta = { class = class or "font-scale-body" }, text = t }
	end

	local function row(children)
		return builtin.BoxLayout{ orientation = H, children = children }
	end

	-- a button's click: the change shown, and the zone window following it
	local function clicked(onClick)
		return function()
			local ok, e = pcall(onClick)
			if not ok then log("a button raised: " .. tostring(e)) end
			drawMarks()
			redraw()
			syncZoneWindow()
		end
	end

	local function icon(path)
		return builtin.ImageView{ path = path, scaling = builtin.type.ImageViewScaling.AutoFit }
	end

	-- the uses as one group (Town Zoning's zone types), each with its
	-- colour's swatch: the one drawn is selected, none otherwise. Pressing
	-- the selected one again deselects it (-1): back to idle
	local function useGroup(c, shown)
		local buttons, selected = {}, -1
		for i, u in ipairs(USE_ORDER) do
			buttons[i] = { content = row({
				builtin.Component{ meta = { class = "hummer-easy-zoning-swatch, hummer-easy-zoning-swatch-" .. u:lower() } },
				text(T("EZ_USE_" .. u)),
			}) }
			shown.uses[i] = "EZ_USE_" .. u
			if c.mode == "draw" and c.use == u then selected = i end
		end
		return builtin.ToggleButtonGroup{
			meta = { class = "hummer-easy-zoning-uses" },
			buttons = buttons,
			selected = selected,
			deselectAllowed = true,
			onValueChange = function(index)
				clicked(function() controller.setMode(c, USE_ORDER[index] or "idle") end)()
			end,
		}
	end

	-- rectangle or polygon: always one of them, words only
	local function shapeGroup(c, shown)
		local keys = { "EZ_SHAPE_RECT", "EZ_SHAPE_POLY" }
		local selected = c.shape == "poly" and 2 or 1
		shown.shapes, shown.shapeSel = keys, selected == 2 and "poly" or "rect"
		return builtin.ToggleButtonGroup{
			meta = { class = "hummer-easy-zoning-shapes" },
			buttons = { { content = text(T(keys[1])) }, { content = text(T(keys[2])) } },
			selected = selected,
			deselectAllowed = false,
			onValueChange = function(index)
				-- a -1 (deselect) is not allowed here; ignored if it comes
				if index ~= 1 and index ~= 2 then return end
				clicked(function() controller.setShape(c, index == 2 and "poly" or "rect") end)()
			end,
		}
	end

	local function picking(c) return c.mode == "pick" or c.mode == "size" end

	-- an on/off as a picture only, named by its tooltip: on is the
	-- selected look, so no ": on" text, which did not fit the width.
	-- The tooltip on the picture, as Town Zoning's layer button has it
	-- (zoning_layer.script.lua 1386); whether a ToggleButton's own meta
	-- shows one is not known. The meta given when the picture is made, as
	-- there: set on the part after it was made, the window did not open
	-- ([計測, 40464]; a part is a node id once made, react.lua 350)
	-- enabled goes in meta: ToggleButtonParam has no enabled and the
	-- vanilla makeIconToggleButton puts it in meta (builtin.d.tl 886,
	-- button_react_util.tl 66 [ソース, 40464]); on the top level it did nothing.
	-- The class gives a single toggle its border off
	-- (layer.css.lua); the groups' ToggleButtons stay vanilla's.
	-- One that cannot be pressed (pressable false here) stays enabled with
	-- the class disabled, grey by layer.css.lua: a disabled button shows no
	-- tooltip, one greyed by the class does (ToggleButton
	-- [計測, 40456] and Button [計測, 40460]), and the tooltip
	-- says why. It can still be pressed:
	-- the caller's onClick must refuse the press itself (clear's
	-- controller.setClear does), and the panel built again gives the
	-- same value, which wins over the button's own state (builtin.lua
	-- ToggleButton [ソース, 40464]), so it is not shown checked
	local function toggle(name, path, on, onClick, pressable)
		return builtin.ToggleButton{
			meta = { enabled = true, class = "hummer-easy-zoning-toggle" .. (pressable == false and ", disabled" or "") },
			value = on and 1 or 0,
			content = builtin.ImageView{ meta = { tooltip = name }, path = path,
				scaling = builtin.type.ImageViewScaling.AutoFit },
			onValueChange = clicked(onClick),
		}
	end

	------------------------------------------------------------------------
	-- the zone window
	------------------------------------------------------------------------

	local ZoneWindow = zone_window.build(react, builtin, gui_react_util)

	-- right of the Easy Zoning window, wherever that is (its class told)
	local function zoneClass()
		if (S.lay.cls or classOf(S.lay.now)) == CLASS_BESIDE then return zone_window.CLASS_BESIDE end
		return zone_window.CLASS
	end

	-- an error is kept for the probe and logged once while it repeats
	local function zoneFailed(what, e)
		local msg = "could not " .. what .. " the zone window: " .. tostring(e)
		S.zw.err = msg
		if msg ~= S.zw.logged then
			S.zw.logged = msg
			log(msg)
		end
	end

	local function closeZoneWindow()
		local was = S.zw.open
		S.zw.open, S.zw.zone, S.zw.type, S.zw.sig, S.zw.params = false, nil, nil, nil, nil
		if not was then return end
		local ok, e = pcall(function() windowApi().removeWindow(ZoneWindow, zone_window.KEY) end)
		if not ok then zoneFailed("close", e) end
	end

	-- the ✕, by the state shown, not by the window it was made for: the
	-- game may keep the Window and its first onClose across an addWindow
	-- that replaces the params (not recorded [推測]). No window is switched
	-- away while one shows (addWindow alone), so what is left to guard is
	-- an onClose twice [計測] or after our removeWindow:
	-- S.zw.open is false then
	local function zoneCloseShown()
		if not S.zw.open then return end
		-- another selection (or none): the window follows the state
		if S.ctl.selected == S.zw.zone then
			controller.deselect(S.ctl)
			drawMarks()
			redraw()
		end
		syncZoneWindow()
	end

	-- the probe's ui.zoneStaleClose: an onClose that names the window it
	-- was opened as (serial), refused when that is not the one shown
	local function closeFor(serial)
		return function()
			if not (S.zw.open and S.zw.serial == serial) then return end
			zoneCloseShown()
		end
	end

	-- Esc in the zone window: through controller.back, as the Easy Zoning
	-- window's Esc, so one Esc that reaches both is one step back (the fold)
	local function zoneBack()
		controller.back(S.ctl, S.step)
		drawMarks()
		redraw()
		syncZoneWindow()
	end

	-- the window's Remove runs the one of the params shown when pressed:
	-- addWindow replaces the params in place, and whether the game's kept
	-- Button takes the new onClick is not recorded [推測], so one made for
	-- an earlier zone removes the zone shown. The ✕ is the same
	-- (zoneCloseShown)
	local function zoneDeleteShown() if S.zw.params then S.zw.params.delete() end end

	syncZoneWindow = function()
		local c = S.ctl
		local z = S.open and c.mode == "edit" and c.selected ~= nil and controller.zone(c, c.selected) or nil
		local typeKey = z and (controller.zoneInfo(z) or "EZ_USE_R")
		-- seen once the zone is looked up: a lookup that raised is tried
		-- again on the next click (syncZoneWindowMoved)
		S.zw.seenOpen, S.zw.seenMode, S.zw.seenSel = S.open, c.mode, c.selected
		if not z then return closeZoneWindow() end
		local id = z.id
		local cls = zoneClass()
		-- the same zone, type and place (or a failure for them): nothing,
		-- so a refresh does not open it again or log again
		local sig = tostring(id) .. "|" .. typeKey .. "|" .. cls
		if sig == S.zw.sig then return end
		S.zw.sig = sig
		S.zw.serial = S.zw.serial + 1
		local serial = S.zw.serial
		local function remove()
			local ev = controller.remove(S.ctl, id)
			local sent = send(ev)
			S.zw.deleted = ev and { name = ev.name, param = ev.param, sent = sent == true } or nil
		end
		local params = {
			title = controller.fill(T("EZ_ZONE_TITLE"), { id = id }),
			typeText = T(typeKey), type = typeKey, cls = cls, serial = serial, zone = id,
			-- the window makes its button (a part is made only in a recipe's
			-- function); its click and the probe's ui.zoneDelete run this
			removeText = T("EZ_REMOVE"),
			delete = clicked(remove), onDelete = zoneDeleteShown,
			onClose = zoneCloseShown,
			onBack = zoneBack,
		}
		-- another zone, or another place: addWindow alone, also while one is
		-- shown, as the same recipe and key replace its params in place and
		-- bring it to the front [ソース, builtin.lua
		-- 967-1003]; no remove and add on the same key in one go
		local was = S.zw.open
		local ok, e = pcall(function() windowApi().addWindow(ZoneWindow, zone_window.KEY, params) end)
		if ok then
			S.zw.open, S.zw.zone, S.zw.type, S.zw.cls, S.zw.params, S.zw.err = true, id, typeKey, cls, params, nil
		else
			-- the selection stays: the points can still be edited. A window
			-- left with the zone before goes, so none shows the wrong zone
			if was then pcall(function() windowApi().removeWindow(ZoneWindow, zone_window.KEY) end) end
			S.zw.open, S.zw.zone, S.zw.type, S.zw.params = false, nil, nil, nil
			zoneFailed("open", e)
		end
	end

	-- the zone window as the probe reads it
	local function zoneWindowView()
		return { open = S.zw.open == true, id = zone_window.KEY, zone = S.zw.zone, type = S.zw.type,
			serial = S.zw.serial, cls = S.zw.cls, err = S.zw.err }
	end

	local Panel = react.RegisterRecipe("HummerEasyZoningPanel", function(params)
		local rev = react.useState(0)
		local payload = params.payload
		S.bump = function() rev:set(rev:old() + 1) end
		local c = S.ctl

		if payload and payload.setActionFn then
			payload.setActionFn(function()
				local children = {
					builtin.Selector{
						onProcessMouseEvent = function(evt)
							local ok, r = pcall(onMouse, evt)
							if not ok then log("the mouse handler raised: " .. tostring(r)); return false end
							return r
						end,
						onHover = function() end,
						onSelect = function() return false end,
						filter = function() return false end,
					},
				}
				-- the open layer's colours, as the construction menu shows
				-- them (Town Zoning's LayerConfig child)
				local config = S.lay.now and S.lay.now ~= "none" and S.lay.config or nil
				if config then children[#children + 1] = builtin.LayerConfig{ config = config } end
				return builtin.ActionDescriptor{
					tool = TOOL,
					terrainCirclePolicy = "Never",
					onBack = function() back(params.onClose) end,
					children = children,
				}
			end, "HummerEasyZoningAction/" .. tostring(S.lay.version))
		end

		-- Esc steps back first, as a right-click does; the window closes only
		-- from idle
		react.useInputAction("IA_MENU_BACK", react.iaHandler(function() back(params.onClose) end))

		react.onEvent(CONFIG_EVENT, function(_, param)
			S.lay.config = param and param.config or nil
			S.lay.version = S.lay.version + 1
			redraw()
		end)

		react.onMount(function()
			S.open = true
			-- pendingBefore stays: it was read before this opening's push
			S.lay.before, S.lay.opened, S.lay.restored, S.lay.config = nil, nil, nil, nil
			-- the first layer read tells the new window its class
			S.lay.cls = nil
			-- a refusal that came before the close shows again (an answer
			-- that came while closed is read by the refresh below)
			controller.reopen(c)
			react.fireEvent(nil, ACTIVE_EVENT, true)
			-- the GUI calls go through enqueueJoin, as the reads do: a timer's
			-- callback runs on a worker, where api.gui calls were restricted
			react.enqueueJoin(function()
				local ok, e = pcall(function()
					refresh(true)
					drawZones()
					updateLayers()
				end)
				if not ok then log("could not open: " .. tostring(e)) end
				redraw()
				-- a zone still selected shows its window now, not at the next timer
				syncZoneWindow()
			end, "HummerEasyZoning:open")
		end)

		react.onUnmount(function()
			S.open = false
			S.bump = nil
			S.lay.pendingBefore = nil
			-- keeps the game's refusal: no notice shows it elsewhere
			controller.close(c)
			clearMarks()
			drawZones()
			-- closes the zone window (S.open is false)
			syncZoneWindow()
			local ok, e = pcall(closeLayers)
			if not ok then log("could not close the layers: " .. tostring(e)) end
			react.fireEvent(nil, ACTIVE_EVENT, false)
		end)

		react.onStep(function()
			S.step = S.step + 1
			if S.step % LAYER_EVERY == 0 then
				react.enqueueJoin(function()
					local ok, e = pcall(updateLayers)
					if not ok then log("could not read the layers: " .. tostring(e)) end
				end, "HummerEasyZoning:layers")
			end
			-- a big size waits for the mouse to stand still (controller.settle);
			-- nothing is queued while no size waits
			if c.pending then
				react.enqueueJoin(function()
					local ok, built = pcall(controller.settle, c)
					if not ok then log("could not build the preview: " .. tostring(built))
					elseif built then drawMarks(); redraw() end
				end, "HummerEasyZoning:settle")
			end
		end)

		react.onStepTimer(function()
			react.enqueueJoin(function()
				local ok, changed = pcall(refresh, false)
				if ok and changed then drawMarks(); redraw() end
				-- the selected zone gone in the read: its window too
				if ok then syncZoneWindow() end
				-- a held button sends no Moved events at times: follow the mouse
				if ok and (c.drag or controller.holding(c)) and S.mouse then
					local p = world(S.mouse[1], S.mouse[2])
					if c.drag then
						if p and controller.move(c, p) then drawDrag() end
					elseif p and controller.move(c, p, reach(S.mouse[1], S.mouse[2], controller.CLOSE_PX)) then
						drawMarks()
					end
				end
			end, "HummerEasyZoning:read")
		end, READ_EVERY)

		local children = {}
		local function add(x) children[#children + 1] = x end
		-- what this build puts on the buttons, for the probe's buttons: read
		-- from the build, so a key lost here shows there (docs/e2e.md)
		local shown = { auto = true, uses = {} }
		S.shown = shown
		-- the Auto zone on top as the primary action; Cancel while picking,
		-- secondary then (outline, as vanilla's): cancelling is not the
		-- window's main action, and the filled look said it was
		local cancel = picking(c)
		shown.autoText = cancel and "EZ_AUTO_CANCEL" or "EZ_ADD_AUTO"
		add(builtin.Button{ meta = { class = (cancel and "secondary" or "primary") .. ", hummer-easy-zoning-auto" },
			content = row({ icon(cancel and ICONS.cancel or ICONS.pick), text(T(shown.autoText)) }),
			onClick = clicked(function() controller.setMode(c, "pick") end) })
		-- the classes of the heading and the size line give their gaps (layer.css.lua)
		add(text(T("EZ_ADD"), "font-scale-body, hummer-easy-zoning-heading"))
		add(useGroup(c, shown))
		-- one row in the window's width (layer.css.lua). Clear only for N:
		-- an R, C or I zone drawn clears nothing;
		-- while it cannot be pressed its tooltip says why
		local clearOn = controller.clearAllowed(c)
		shown.clearTip = clearOn and "EZ_CLEAR" or "EZ_CLEAR_ONLY_N"
		add(row({
			shapeGroup(c, shown),
			gui_react_util.makeHorizontalSpacer(),
			toggle(T("EZ_SNAP"), ICONS.snap, c.snap, function() controller.setSnap(c) end),
			toggle(T(shown.clearTip), ICONS.clear, c.clear, function() controller.setClear(c) end,
				clearOn),
		}))
		if picking(c) then
			add(text(controller.fill(T("EZ_SIZE"), { r = c.size }), "font-scale-body, hummer-easy-zoning-size"))
		end
		add(content_card.makeInfoHint(T(controller.hintKey(c)), true))
		local why, whyVals = controller.message(c, nameOf)
		-- the gaps below the hint are on these lines, not on the hint: a
		-- class on makeInfoHint's part kept the window from opening
		-- (layer.css.lua). The waiting line sits closer under a reason, the
		-- two read as one pair of state lines
		if why then add(text(controller.fill(T(why), whyVals), "font-scale-body, negative, hummer-easy-zoning-why")) end
		-- shown only while some wait
		if S.waiting > 0 then
			add(text(controller.fill(T("EZ_WAITING"), { n = S.waiting }),
				"font-scale-annotation, hummer-easy-zoning-waiting" .. (why and "-after-why" or "")))
		end
		-- the legend's padding, as the layer windows' and Town Zoning's: the
		-- hint no longer starts left of the buttons. Not LayerLegendWrapper:
		-- wrapped in it the window did not open ([計測, 40464]). Its 12
		-- on a Component of our class (layer.css.lua): a BoxLayout takes no
		-- padding, and a recipe's root must be a layout
		return builtin.BoxLayout{ children = {
			builtin.Component{ meta = { class = "hummer-easy-zoning-legend" },
				layout = builtin.BoxLayout{ orientation = V, children = children } },
		} }
	end)

	local Window = react.RegisterWrapperRecipe("HummerEasyZoningWindow", builtin.Window, function(params)
		-- from the layer last read when it mounts, then as updateLayers tells
		local cls = react.useState(classOf(S.lay.now))
		react.onEvent(CLASS_EVENT, function(_, c)
			cls:set(c)
			-- the zone window moves with it
			syncZoneWindow()
		end)
		return builtin.Window{
			meta = { class = cls:old() },
			title = T("EZ_TITLE"),
			tool = TOOL,
			closable = true,
			id = WINDOW_ID,
			onClose = function() params.onClose() end,
			content = Panel({ payload = params.payload, onClose = params.onClose }),
		}
	end)

	local Tool = tool_react_util.registerToolWithWindow("HummerEasyZoningTool", WINDOW_ID, Window)

	local function openWindow()
		-- open already: a push would clear the stack and the towns layer
		if S.open then return end
		local ts = game_react_globals.getDefaultToolStackApi()
		if not ts then return end
		-- the push clears the stack, which pops the layer tool and closes its
		-- window: the layer open before is read here. A second push
		-- before the window mounts would read the layer the first one
		-- dropped, so a value kept already stays
		if S.lay.pendingBefore == nil then
			S.lay.pendingBefore = readLayer()
		end
		ts.push(Tool, nil, { gameCtx = {
			windowContainer = game_react_globals.getDefaultWindowContainer(),
			toolStack = game_react_globals.getDefaultToolStack(),
			rendererComponent = game_react_globals.getDefaultRendererComponent(),
		} })
	end

	local function closeWindow()
		-- a close before the mount has no unmount to drop the layer read
		-- for that push: the next opening would take it for its own
		S.lay.pendingBefore = nil
		local ts = game_react_globals.getDefaultToolStackApi()
		if ts then ts.pop(Tool, nil) end
	end

	-- the e2e bridge's window: the probe's ui ops run the controller the
	-- mouse runs; open and close go through the tool stack as the button
	bridge.attach({
		ctl = S.ctl,
		open = openWindow,
		close = closeWindow,
		isOpen = function() return S.open end,
		send = send,
		nameOf = nameOf,
		T = T,
		waiting = function() return S.waiting end,
		drawn = function() return S.open and S.drawn or 0 end,
		-- the zone keys drawn in a drag's shape now (0 when none)
		dragging = function()
			local n = 0
			if S.open then for _ in pairs(S.dragKeys) do n = n + 1 end end
			return n
		end,
		layer = function()
			-- the layer open now, read for the probe (not only every 5 steps)
			local ok, now = pcall(readLayer)
			if ok then S.lay.now = now end
			return layerView()
		end,
		-- the panel's buttons as drawn now
		-- written by the last build of the panel; none built yet: auto false
		buttons = function() return S.shown or { auto = false } end,
		-- the zone keys drawn in the selected look now (0 when none)
		selectedDrawn = function()
			local n = 0
			if S.open then for _ in pairs(S.selKeys) do n = n + 1 end end
			return n
		end,
		-- what the last drawMarks drew of the draft: its points, its area
		-- and the line from one point to the mouse
		draftMarks = function() return S.draftMarks or { points = 0, area = 0, line = 0 } end,
		-- the probe's layer.open: a layer button's open, without the button
		openLayer = openLayer,
		refresh = function()
			pcall(refresh, false)
			drawMarks()
			redraw()
			syncZoneWindow()
		end,
		-- the zone window: its state, and its ✕, Esc and Remove as the
		-- player presses them
		zoneWindow = zoneWindowView,
		zoneClose = function() if S.zw.params then S.zw.params.onClose() end end,
		zoneBack = function(both)
			zoneBack()
			-- the same Esc at the Easy Zoning window, in the same step
			if both then back(closeWindow) end
		end,
		zoneDelete = function()
			S.zw.deleted = nil
			if S.zw.params then S.zw.params.onDelete() end
			return S.zw.deleted
		end,
		-- a ✕ of the window opened as serial, come late (for the zone shown)
		zoneStale = function(serial) closeFor(serial)() end,
	})

	-- The migration dialog. Its own state only:
	-- nil while the game script's state cannot be read or is not this mod's
	-- yet (no version: the first update has not run), so the dialog waits.
	local function readOwn()
		local s = readState()
		if s == nil or type(field(s, "version")) ~= "number" then return nil end
		local m = field(s, "migrated")
		return { migrated = (m ~= nil) and (bridge.plain(m) or true) or nil }
	end

	dialog.attach({ send = send, T = T, windowApi = windowApi, readOwn = readOwn, log = log })

	local m = {}
	m.LayerButton = react.RegisterPluginRecipe(main_mod_button_area.MainModButtonAreaExtension, "HummerEasyZoningButton", function()
		local active = react.useState(0)
		react.onEvent(ACTIVE_EVENT, function(_, on) active:set(on and 1 or 0) end)
		-- the button is mounted for the whole game: the bridge polls here so
		-- the probe can open the window
		bridge.host(react)
		-- the migration dialog looks here too (the window may never open);
		-- a mount is a new game or a load: it may ask again there
		react.onMount(dialog._reset)
		-- the refusal kept over a close is the game's before; not shown in
		-- the one loaded
		react.onMount(function() controller.forget(S.ctl) end)
		-- nor the layer read before a push in the game before
		react.onMount(function() S.lay.pendingBefore = nil end)
		-- a load whose window unmount did not run leaves the window open in
		-- S: openWindow's guard would then refuse every click
		react.onMount(function() S.open = false end)
		-- nor the zone window: the load took it, and a selection of the game
		-- before would match the same id, type and place, so sync would see
		-- nothing to do and leave no window while reading it open (an
		-- onClose of the old one while none shows does nothing: S.zw.open)
		react.onMount(function()
			if S.ctl.mode == "edit" then controller.deselect(S.ctl) end
			S.zw.open, S.zw.zone, S.zw.type, S.zw.cls, S.zw.sig, S.zw.params = false, nil, nil, nil, nil, nil
			S.zw.err, S.zw.logged, S.zw.deleted = nil, nil, nil
			S.zw.seenOpen, S.zw.seenMode, S.zw.seenSel = nil, nil, nil
		end)
		react.onStepTimer(function()
			react.enqueueJoin(function()
				local ok, e = pcall(dialog.step)
				-- one line per new error, not one per look
				if not ok and S.dialogErr ~= tostring(e) then
					S.dialogErr = tostring(e)
					log("the migrate dialog raised: " .. S.dialogErr)
				end
			end, "EasyZoningMigrate:step")
		end, dialog.POLL)
		return builtin.BoxLayout{ orientation = H, children = {
			builtin.ToggleButton{
				meta = { id = "hummer_easy_zoning.button" },
				content = builtin.ImageView{ meta = { class = "layers-icon", tooltip = T("EZ_TITLE") }, path = ICON },
				value = active:old(),
				onValueChange = function(v)
					if v == 1 then openWindow() else closeWindow() end
				end,
			},
		} }
	end)
	return m
end

-- The engine loads *.script.lua resources by calling data().
function data()
	if not module then
		local ok, result = pcall(build)
		if not ok then
			pcall(print, "[EasyZoning] error could not start the window: " .. tostring(result))
			return {}
		end
		module = result
	end
	return { LayerButton = module.LayerButton }
end
