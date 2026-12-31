-- Easy Zoning: the button next to the game's layer buttons
-- (layer_button.res.lua) and the window it opens.
--
-- In the window, one row as Town Zoning's: under "Add zone" the two adds
-- as one group of icon buttons, then snap and clear as icon toggles:
--   * "Junction": the zones follow the mouse, snapped to the
--     nearest junction, or around the mouse itself where none is near
--     (pick); a click sets the centre, the mouse sets the size (size), a
--     second click adds the three zones. Right-click or Esc cancels. In
--     size, Ctrl turns the three zones by 90 degrees and Shift exchanges
--     commercial and industrial; a note beside the mouse says so.
--   * "No building": two clicks, the diagonal of an axis-aligned rectangle.
--   * A click on a zone selects it (edit): its points are drawn; a press on
--     one grabs it, a double-click on an edge adds a point, a right-click on
--     a point deletes it, a right-click elsewhere or Esc leaves it.
--   * While a zone is selected, the zone window (zone_window.lua) shows
--     beside the window: the zone's type, as three buttons that change it
--     (a no-building zone's is only named), and "Remove" (with a trash
--     bin). Its ✕, Esc or a right-click off a point leaves the zone.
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
	-- the keys that turn and swap in size, as vanilla's builder reads them
	-- for its own modes (construction_react_util.tl 1925, 2375 [ソース,
	-- 40464]): Ctrl and Shift unless the player set others
	local ROTATE_KEY, SWAP_KEY = "IA_SECONDARY_MODE", "IA_PRECISION_MODE"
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
	local MARK = 0.45
	-- the mark of the point a press would take, against the others
	local LIT = 1.6
	-- the marks are drawn again when the camera came this much nearer to one
	-- or went this much farther: they are squares on the map, not the screen
	local RESCALE = 1.25
	-- white: the edit points when no zone is read
	local MARK_COLOR = { 1, 1, 1, 0.8 }
	-- the uses as the panel's group lists them
	local USE_ORDER = { "R", "C", "I", "N" }
	local EDIT_KEY = game.DRAW_PREFIX .. "edit"
	-- seconds between two reads of the game script's state
	local READ_EVERY = 0.25
	-- the edge's mark is drawn again when it moved this many pixels
	local EDGE_STEP_PX = 2
	-- steps after the zone window opened in which an onClose of the one
	-- before is taken for a late one (about half a second)
	local CLOSE_STEPS = 30

	local H = builtin.type.Orientation.Horizontal
	local V = builtin.type.Orientation.Vertical

	-- the window's state, one table (a Lua function has only so many upvalues)
	local S = {
		ctl = nil,
		open = false,
		revision = nil,  -- the game script's revision last read
		seqN = 0,
		press = nil,     -- { x, y, button, spent } of the last press; spent: a double's own that closed a polygon or missed an edge
		doubleAt = nil,  -- { x, y, step } of such a double when it came with no press open
		cornerAt = nil,  -- { x, y } of the last left click when it closed a polygon on its first corner
		clickTaken = false, -- the last left release was the tool's click: take its Clicked
		shown = nil,     -- what the last panel build put on its buttons (probe's buttons)
		mouse = nil,     -- { x, y } of the last mouse event
		marks = {},      -- keys of the edit marks drawn
		marked = {},     -- the same keys as a set
		markH = nil,     -- the half size of the point marks last drawn
		spots = {},      -- the points as last drawn: { x, y, z, depth, half }, depth nil when it was not read, half the side drawn
		lit = nil,       -- the number of the point drawn lit
		edge = nil,      -- the place on the edge last marked: { p, ok }, ok false when no point can be added there (not drawn)
		plans = {},      -- by zone id: the edges as measured on the screen, and what they were measured with (E.plan)
		-- the zone being edited that the last click left, for that click's own
		-- double: { id, mode, selected (as the click left them), armed (the
		-- next press came) }
		lost = nil,
		water = nil,     -- the height of the water, read when the window opens
		waterErr = false, -- a water that could not be read was logged
		aim = nil,       -- how the mouse was last measured against the points (the probe's aim)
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
		-- the two keys of size: whether they can be read here (nil before
		-- the first reading; false: no note is shown), their names as the
		-- player has them, the error logged; tip: the note's text while it
		-- shows
		keys = { ok = nil, rotate = "Ctrl", swap = "Shift", logged = nil, tip = nil },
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
			err = nil, logged = nil, deleted = nil,
			-- how often it was opened (not switched to another zone), and the step of the last time
			gen = 0, openedAt = nil },
	}
	-- the edges under the mouse, one table for the same reason
	local E = {}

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
	-- by others]; that it gives a town's too was not known when this was
	-- written. nil when it cannot be read: the texts go without it.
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

	local function finite(v)
		return type(v) == "number" and v == v and math.abs(v) < math.huge
	end

	-- the height of the water's surface (one for the whole map), nil when it
	-- cannot be read. Logged then: points under water are off the mouse
	-- again, and nothing else tells why. Once, not at every opening
	local function readWater()
		local ok, z = pcall(function()
			return api.engine.getComponent(api.engine.util.getWorld(), api.type.ComponentType.TERRAIN).waterLevel
		end)
		if ok and finite(z) then return z end
		if not S.waterErr then
			S.waterErr = true
			log("could not read the water's height: " .. tostring(z))
		end
		return nil
	end

	-- the point on the map under a screen pixel; getTerrainPosition does not
	-- follow the mouse while a button is held, so this is used throughout.
	-- Over water it is the surface's: the zones and marks are drawn there,
	-- and the sea bed the trace finds lies beyond it for a tilted camera (84 px
	-- off at 20 m deep, measured on build 40464)
	local function world(x, y)
		local ok, p = pcall(function()
			local near = api.gui.camera.screen2World(api.type.Vec3f.new(x, y, 0))
			local far = api.gui.camera.screen2World(api.type.Vec3f.new(x, y, 1))
			local q = api.gui.camera.traceToTerrain(near, far, 0, 60)
			if q and S.water and finite(q.z) and q.z < S.water then
				local t = (S.water - near.z) / (far.z - near.z)
				if finite(t) and t >= 0 and t <= 1 then
					return { x = near.x + t * (far.x - near.x), y = near.y + t * (far.y - near.y) }
				end
			end
			return q
		end)
		if ok and p then return { p.x, p.y } end
		return nil
	end

	-- the camera: its place, the way it looks (a unit vector) and the
	-- window's size (nil when not read); nil when it cannot be read
	local function readCamera()
		local ok, cam = pcall(function()
			local e, c = api.gui.camera.getEye(), api.gui.camera.getCenter()
			local dx, dy, dz = c.x - e.x, c.y - e.y, c.z - e.z
			local l = math.sqrt(dx * dx + dy * dy + dz * dz)
			if not finite(l) or l <= 0 then return nil end
			return { x = e.x, y = e.y, z = e.z, dx = dx / l, dy = dy / l, dz = dz / l }
		end)
		if not ok or not cam then return nil end
		pcall(function()
			local s = api.gui.camera.getSize()
			if finite(s.x) and finite(s.y) and s.x > 0 and s.y > 0 then cam.w, cam.h = s.x, s.y end
		end)
		return cam
	end

	-- how far in front of the camera a place is, along its look; the metres
	-- a pixel covers there grow with it
	local function depthOf(cam, p)
		return (p[1] - cam.x) * cam.dx + (p[2] - cam.y) * cam.dy + (p[3] - cam.z) * cam.dz
	end

	-- a point of a zone with the height it is drawn at: the ground or the
	-- water over it. Raises when the ground cannot be read
	local function grounded(p)
		local z = api.engine.terrain.getHeightAt(api.type.Vec2f.new(p[1], p[2]))
		if S.water and finite(z) and z < S.water then z = S.water end
		return { p[1], p[2], z }
	end

	-- the pixel of a place with its height, nil when it has none. Raises
	-- without the game's world2Screen
	local function pixel(p)
		local q = api.gui.camera.world2Screen(api.type.Vec3f.new(p[1], p[2], p[3]))
		if q and finite(q.x) and finite(q.y) then return { q.x, q.y } end
		return nil
	end

	-- The point of pts the mouse at x, y takes, measured
	-- on the screen: as far up and down as sideways, whatever the camera's
	-- tilt (a reach in metres shrinks to a few pixels up and down). Returns its
	-- number or false, its distance and its pixel; nil when the screen places
	-- cannot be read: the caller measures in metres then, as before.
	local function aimPts(pts, x, y, cam)
		local out, hit, d, at = {}, nil, nil, nil
		local ok = cam ~= nil and pcall(function()
			for i, p in ipairs(pts) do
				local g = grounded(p)
				local q = false
				-- a place behind the camera comes out mirrored on the screen
				if finite(g[3]) and depthOf(cam, g) > 0 then q = pixel(g) or false end
				if q and cam.w and (q[1] < 0 or q[2] < 0 or q[1] > cam.w or q[2] > cam.h) then q = false end
				out[i] = q
			end
			hit, d = input.pickPx(out, x, y)
			hit = hit or false
			at = hit and out[hit] or nil
		end)
		if not ok then hit, d, at = nil, nil, nil end
		return hit, d, at
	end

	-- the same for the zone being edited, kept for the probe's aim
	local function aimAt(x, y, cam)
		local hit, d, at = aimPts(controller.points(S.ctl), x, y, cam)
		S.aim = { hover = hit or nil, at = at, fallback = hit == nil }
		return hit, d, at
	end

	-- the reach in metres of px pixels at this pixel (to its right): a
	-- point's handle (HANDLE_PX) or an edge's (EDGE_PX)
	local function reach(x, y, px)
		return input.grabMetres(world(x, y), world(x + (px or controller.HANDLE_PX), y))
	end

	-- the camera and the map as input.edgePlan and input.pickEdgePx ask them
	function E.view(cam)
		return {
			ground = function(x, y) return grounded({ x, y }) end,
			depth = function(g) return depthOf(cam, g) end,
			pixel = pixel, w = cam.w, h = cam.h,
		}
	end

	-- The rough step for zone id, kept while the camera, the zone and the
	-- water stay: a Moved then reads the ground near the mouse only
	function E.plan(cam, view, id, polys)
		local key = { cam.x, cam.y, cam.z, cam.dx, cam.dy, cam.dz, cam.w or 0, cam.h or 0,
			controller.zone(S.ctl, id), S.revision or 0, S.water or false }
		local old = S.plans[id]
		if old then
			local same = true
			for i = 1, #key do same = same and old.key[i] == key[i] end
			if same then return old.plan end
		end
		local plan = input.edgePlan(polys, view)
		S.plans[id] = { key = key, plan = plan }
		return plan
	end

	-- The edge of zone id within limit pixels of the mouse at x, y, p the
	-- mouse's place on the map: { a, b, p = the nearest place on it, px, d in
	-- pixels, near = within EDGE_PX, by }, or false. In metres, as before,
	-- when the screen places cannot be read (by = "metres", scale = pixels
	-- a metre). Off the terrain there is none: no point could go there.
	function E.at(x, y, p, cam, id, limit)
		if not p then return false end
		local polys = controller.polys(S.ctl, id)
		if cam then
			local ok, e = pcall(function()
				local view = E.view(cam)
				return input.pickEdgePx(E.plan(cam, view, id, polys), x, y, limit, view)
			end)
			if ok then
				if not e then return false end
				e.by, e.near = "screen", e.d <= controller.EDGE_PX
				return e
			end
		end
		local r = reach(x, y, limit)
		local a, b, d, qx, qy = input.pickEdge(polys, p, r)
		if not a then return false end
		return { a = a, b = b, p = { qx, qy }, d = d * limit / r, by = "metres", scale = limit / r,
			near = d <= reach(x, y, controller.EDGE_PX) }
	end

	-- whether the zone left by the last click may still come back: anything
	-- else that moved the mode or the selection since ends it
	function E.checkLost()
		local l, c = S.lost, S.ctl
		if l and (l.mode ~= c.mode or l.selected ~= c.selected or not controller.zone(c, l.id)) then S.lost = nil end
		return S.lost
	end

	local function unmark(key)
		pcall(function() api.gui.mission.removeZone(key) end)
	end

	local function clearMarks()
		for _, key in ipairs(S.marks) do unmark(key) end
		S.marks, S.marked, S.draftDrawn, S.markSig = {}, {}, false, nil
		S.lit, S.spots, S.edge = nil, {}, nil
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
	-- on the same junction at the same size draws nothing; off the
	-- junctions the centre and its angle move with the mouse)
	local function markSig(c)
		local at = c.pickAt
		local mid = at and at.center or {}
		return table.concat({ tostring(c.mode), tostring(c.size), tostring(c.made),
			tostring(at and at.node), tostring(mid[1]), tostring(mid[2]), tostring(at and at.angle), tostring(c.use), tostring(c.shape),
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

	-- The half side of the mark at p and p's spot (S.spots). By the metres a
	-- pixel covers at p itself: one size for all, taken at the mouse, drew
	-- the far points of a large zone too small to see. The middle and
	-- a place beside it are read, level and across the look; h when they cannot be.
	local function markHalf(p, cam, h)
		if not cam then return h, {} end
		local ok, half, spot = pcall(function()
			local g = grounded(p)
			local depth = depthOf(cam, g)
			if not (finite(depth) and depth > 0) then return h, { g[1], g[2], g[3] } end
			local l = math.sqrt(cam.dx * cam.dx + cam.dy * cam.dy)
			local ux, uy = 1, 0
			if l > 1e-6 then ux, uy = cam.dy / l, -cam.dx / l end
			local step = depth * 0.05
			local a, b = pixel(g), pixel({ g[1] + ux * step, g[2] + uy * step, g[3] })
			local n = a and b and math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2) or 0
			if n <= 0 then return h, {} end
			return step / n * input.GRAB_PX * MARK, { g[1], g[2], g[3], depth }
		end)
		if not ok then return h, {} end
		return half, spot
	end

	-- whether the camera moved so far to or from a point since the marks
	-- were drawn that their size on the screen is off
	local function rescaled(cam)
		if not cam then return false end
		for _, s in pairs(S.spots) do
			local now = s[3] and depthOf(cam, s) or 0
			-- a point behind the camera is not seen; one that was, is now
			if now > 0 and (not s[4] or now > s[4] * RESCALE or now * RESCALE < s[4]) then return true end
		end
		return false
	end

	-- the point a press would take, to draw lit; none in a drag
	local function litPoint(c)
		local h = c.hover
		if c.mode ~= "edit" or c.drag or not h or h.kind ~= "point" or h.id ~= c.selected then return nil end
		return h.i
	end

	-- the mark of point i at p, drawn (again) lit or not
	local function pointMark(i, p, cam)
		-- white points read as no use: they take the selected zone's
		local col = controller.markColor(S.ctl) or MARK_COLOR
		local half, spot = markHalf(p, cam, S.markH)
		S.spots[i] = spot
		if i == S.lit then
			half, col = half * LIT, { col[1], col[2], col[3], 1 }
		end
		spot.half = half
		local key = EDIT_KEY .. "_p" .. i
		if S.marked[key] then unmark(key) end
		mark(key, square(p, half), col)
	end

	-- the mark of the dragged point, at the mouse's place for it
	local function grabMark(cam)
		local c, key = S.ctl, EDIT_KEY .. "_g"
		if S.marked[key] then unmark(key) end
		mark(key, square(c.drag.p, (markHalf(c.drag.p, cam, S.markH))), controller.markColor(c) or MARK_COLOR)
	end

	-- whether p, the mouse's place on the map, is on the mark of point i as
	-- it is drawn: what is seen is what a right-click deletes
	local function onMark(i, p)
		local at = controller.points(S.ctl)[i]
		if not p or not at then return false end
		-- the dragged point has no mark of its own
		local half = S.spots[i] and S.spots[i].half or (markHalf(at, readCamera(), S.markH))
		return half ~= nil and math.abs(p[1] - at[1]) <= half and math.abs(p[2] - at[2]) <= half
	end

	-- lights the point the mouse came to and puts the last one back: only
	-- these two are set, and only when it changes (a Moved comes all the time)
	local function light(cam)
		local want = litPoint(S.ctl)
		if not S.open or want == S.lit then return end
		local old = S.lit
		S.lit = want
		local pts = controller.points(S.ctl)
		if old and pts[old] then pointMark(old, pts[old], cam) end
		if want and pts[want] then pointMark(want, pts[want], cam) end
	end

	-- takes the edge's mark off the map
	function E.unmark()
		local key = EDIT_KEY .. "_e"
		if not S.marked[key] then return end
		unmark(key)
		S.marked[key] = nil
		for i = #S.marks, 1, -1 do
			if S.marks[i] == key then table.remove(S.marks, i) end
		end
	end

	-- The mark on the edge under the mouse, where a double-click adds the
	-- point; none where the game would refuse it. As big as a lit corner:
	-- both say what a click there takes. Only it is set, and only when it
	-- moved far enough to see (a Moved comes all the time)
	function E.mark(cam)
		local c, last = S.ctl, S.edge
		local h = c.hover
		if not (S.open and c.mode == "edit" and not c.drag and h and h.kind == "edge" and h.id == c.selected and h.p) then
			S.edge = nil
			return E.unmark()
		end
		local ok = input.insertPoint(controller.polys(c, h.id), h.i, h.j, h.p) ~= nil
		if last and last.ok == ok then
			local still, d = pcall(function()
				-- where the mark drawn is now: the camera may have moved
				local a = h.px and pixel(grounded(last.p))
				if a then return math.sqrt((a[1] - h.px[1]) ^ 2 + (a[2] - h.px[2]) ^ 2) end
				return math.sqrt((last.p[1] - h.p[1]) ^ 2 + (last.p[2] - h.p[2]) ^ 2) * (h.scale or math.huge)
			end)
			if still and d < EDGE_STEP_PX then return end
		end
		S.edge = { p = { h.p[1], h.p[2] }, ok = ok }
		if not ok then return E.unmark() end
		local col, key = controller.markColor(c) or MARK_COLOR, EDIT_KEY .. "_e"
		if S.marked[key] then unmark(key) end
		mark(key, square(h.p, (markHalf(h.p, cam, S.markH)) * LIT), { col[1], col[2], col[3], 1 })
	end

	-- The marks of the mode: the points of the zone being edited and the
	-- shape while a point is dragged, the first corner of an N zone and the
	-- rectangle to the mouse, the auto zones while picking and
	-- sizing. The zones themselves are drawZones.
	local function drawMarks()
		clearMarks()
		E.checkLost()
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
			local cam = readCamera()
			S.lit = litPoint(c)
			-- one mark for the dragged point: the grabbed one with the drag's
			-- shape, its own while the zone's old shape shows
			local held = draft and controller.heldPoint(c)
			for i, p in ipairs(controller.points(c)) do
				if i ~= held then pointMark(i, p, cam) end
			end
			if draft then grabMark(cam) else E.mark(cam) end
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
		grabMark(readCamera())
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
		S.lost = nil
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

	-- The place on the map of the dragged point with the mouse at x, y; nil
	-- when it does not move: off the terrain, or the mouse is not out of a
	-- click's reach of its press yet (a click with a shaking hand moves
	-- nothing). The point keeps the distance on the screen it was pressed at,
	-- added here only: the shape drawn, the checks and what is sent all
	-- follow from this place.
	local function dragTo(x, y)
		local d = S.ctl.drag
		local g = d.px
		-- the probe's drag has no press on the screen
		if not g then return world(x, y) end
		if not d.out then
			if near({ x = x, y = y }, g) then return nil end
			d.out = true
		end
		local w = world(x + g.dx, y + g.dy)
		-- a point added by metres: its distance from the mouse on the map
		if w and g.off then w = { w[1] + g.off[1], w[2] + g.off[2] } end
		return w
	end

	-- edit: what the mouse at x, y is over, p its place on the map
	local function hoverAt(x, y, p, cam)
		local hit = aimAt(x, y, cam)
		-- the metres only when the screen could not measure a point; the
		-- edge only when no point is hit
		local grab = hit == nil and reach(x, y, controller.HANDLE_PX) or nil
		local edge = not hit and E.at(x, y, p, cam, S.ctl.selected, controller.EDGE_PX)
		controller.move(S.ctl, p, grab, nil, hit, edge)
	end

	-- A double-click while a zone is edited, or on what its first click
	-- left (S.lost). In the order a player means it: a corner of the zone
	-- selected (nothing is added), its edge (a point), then the zone the
	-- first click left, when this place is within MISS_PX of it: a click a
	-- little off must not lose the zone the player works on. Between
	-- EDGE_PX and MISS_PX nothing is added: no mark showed there. Returns
	-- consumed, event, and whether the second click is spent (its release
	-- would select what is under it).
	function E.double(evt, p)
		local c, x, y = S.ctl, evt.x, evt.y
		local lost = E.checkLost()
		-- one double uses it up, whichever way it goes
		S.lost = nil
		local cam = readCamera()
		-- metres for a corner when the screen could not measure
		local function corner(id)
			local pts = input.points(controller.polys(c, id))
			local hit = aimPts(pts, x, y, cam)
			if hit == nil and p then hit = input.pick(pts, p, reach(x, y, controller.HANDLE_PX)) end
			return hit or false
		end
		local function add(e)
			local was = c.drag
			local used, ev = controller.double(c, p, nil, S.press ~= nil, false, e)
			if c.drag and c.drag ~= was then
				-- held at its place on the edge: the mouse is up to EDGE_PX off,
				-- and the point must not jump there
				c.drag.px = { x = x, y = y, dx = e.px and e.px[1] - x or 0, dy = e.px and e.px[2] - y or 0,
					off = not e.px and { e.p[1] - p[1], e.p[2] - p[2] } or nil }
				-- no press open: when its own is told after it, in this step,
				-- that press keeps the point (see Pressed)
				if not S.press then c.drag.px.step = S.step end
				c.hover = nil
				return used, ev, false
			end
			-- refused: the release must not take the selection
			return used, ev, true
		end
		local e = false
		if c.mode == "edit" then
			local hit = corner(c.selected)
			if hit then return controller.double(c, p, nil, false, hit) end
			e = E.at(x, y, p, cam, c.selected, controller.MISS_PX)
			if e and e.near then return add(e) end
		end
		if lost then
			local hit = corner(lost.id)
			local back = not hit and E.at(x, y, p, cam, lost.id, controller.MISS_PX)
			if hit or back then
				-- a corner of the other zone the second press took goes with it
				controller.select(c, lost.id)
				if back and back.near then return add(back) end
				return true, nil, true
			end
		end
		if e then
			-- a corner taken by the second press is still in the hand: its release ends that drag
			return true, nil, c.drag == nil
		end
		return false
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
			-- the zone the click before left: its double comes at this press or not at all
			if evt.button == 0 and S.lost then S.lost.armed = true end
			if evt.button == 2 then
				S.lost = nil
				-- handled on Clicked; claiming it keeps the game's "back" off
				return c.mode ~= "idle"
			end
			if evt.button ~= 0 then return false end
			-- the same for a double that added a point: its own press holds
			-- that point, not the corner whose reach it is in. Taken once
			local own = c.drag and c.drag.px
			if own and own.step then
				local step = own.step
				own.step = nil
				if step == S.step and near(evt, own) then return true end
			end
			-- the press of a double that missed an edge takes no corner
			if S.press.spent and (c.mode == "edit" or c.mode == "idle") then
				return controller.PASS_PRESS == false
			end
			local p = world(evt.x, evt.y)
			local hit, at
			if c.mode == "edit" then
				local _
				hit, _, at = aimAt(evt.x, evt.y, readCamera())
			end
			-- left to the game unless controller.PASS_PRESS is false (controller.press);
			-- off the terrain too, so false claims it as the build before did
			if not p and not hit then
				-- a rectangle still held from a lost release goes with it
				if c.mode == "draw" then controller.press(c, nil) end
				return controller.PASS_PRESS == false and c.mode ~= "idle" and c.mode ~= "edit"
			end
			-- a press on a point keeps the camera from panning while dragging
			local took = controller.press(c, p, reach(evt.x, evt.y, controller.HANDLE_PX), nil, hit)
			if took and c.drag then
				c.drag.px = { x = evt.x, y = evt.y, dx = at and at[1] - evt.x or 0, dy = at and at[2] - evt.y or 0 }
			end
			return handled(took)
		elseif evt.type == Type.Moved then
			if c.drag then
				local p = dragTo(evt.x, evt.y)
				if p then controller.move(c, p) end
				if rescaled(readCamera()) then
					drawMarks()
				elseif p then
					drawDrag()
				end
				return true
			end
			local p = world(evt.x, evt.y)
			if controller.holding(c) then
				controller.move(c, p, reach(evt.x, evt.y, controller.CLOSE_PX))
				drawMarks()
				return true
			end
			local cam = c.mode == "edit" and readCamera() or nil
			if c.mode == "draw" then
				-- off the terrain too: the draft's area to the mouse goes
				controller.move(c, p, reach(evt.x, evt.y, controller.CLOSE_PX))
			elseif c.mode == "edit" then
				hoverAt(evt.x, evt.y, p, cam)
			elseif p then
				controller.move(c, p)
			end
			-- the window's text (size, refusal) follows the same signature
			if markSig(c) ~= S.markSig then
				drawMarks()
				redraw()
			elseif c.mode == "draw" then
				-- the area to the mouse moves on every Moved
				drawMarks()
			elseif rescaled(cam) then
				drawMarks()
			else
				light(cam)
				if c.mode == "edit" then E.mark(cam) end
			end
			return false
		elseif evt.type == Type.Released then
			local press = S.press
			S.press = nil
			if evt.button ~= 0 then return false end
			S.cornerAt = nil
			-- the second click ends and no double came: the zone stays left
			if S.lost and S.lost.armed then S.lost = nil end
			-- the release of the double that missed an edge selects nothing,
			-- and of the one that closed a polygon: no corner of
			-- the next one. Known by its press, not by the steps since the
			-- close: a button is held for as long as the player likes (e2e:
			-- a double-click 60 ms apart was too slow for one step), and the
			-- next press is a new one. Released away from its press it ends a
			-- drag of the map: the game's, as any other drag's
			if press and press.spent then
				S.clickTaken = near(evt, press)
				return S.clickTaken
			end
			local p
			if c.drag then p = dragTo(evt.x, evt.y) else p = world(evt.x, evt.y) end
			local took = false
			if c.drag or controller.holding(c) then
				-- a dragged point is not where it was lit: the next Moved lights
				-- again. One only pressed is still under the mouse
				local still = c.drag and c.drag.px and not c.drag.out
				if c.drag then c.hover = nil end
				-- a rectangle ends where it is released, however far it was dragged
				local used, ev = controller.click(c, p)
				if still and c.mode == "edit" then
					hoverAt(evt.x, evt.y, world(evt.x, evt.y), readCamera())
				end
				took = handled(used, ev)
			elseif press and press.button == 0 and near(evt, press) then
				-- the reaches let a click on the selected zone's point or edge keep it
				-- in draw the reach closes a polygon on its first point
				local hit, edge
				local before = c.mode == "edit" and c.selected or nil
				if before then
					local cam = readCamera()
					hit = aimAt(evt.x, evt.y, cam)
					edge = not hit and E.at(evt.x, evt.y, p, cam, before, controller.EDGE_PX)
				end
				local grab = (c.mode == "edit" and reach(evt.x, evt.y, controller.HANDLE_PX))
					or (c.mode == "draw" and reach(evt.x, evt.y, controller.CLOSE_PX)) or nil
				local drawing = hasPoly(c)
				local used, ev = controller.click(c, p, grab, nil, hit, edge)
				if before and (c.mode ~= "edit" or c.selected ~= before) then
					S.lost = { id = before, mode = c.mode, selected = c.selected }
				end
				took = handled(used, ev)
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
			S.lost = nil
			local p = world(evt.x, evt.y)
			local hit
			if c.mode == "edit" then hit = aimAt(evt.x, evt.y, readCamera()) end
			-- a delete wants the mark itself, not the reach a grab has. In a drag
			-- nothing is lit: off the point's place a right-click calls the drag off
			local far = hit and not onMark(hit, p)
			if far and c.drag then far, hit = false, false end
			local took, ev = controller.right(c, p, reach(evt.x, evt.y, controller.HANDLE_PX), S.step, hit, far)
			if not far then c.hover = nil end
			return handled(took, ev)
		elseif evt.type == Type.DoubleClicked and evt.button == 0 then
			local p = world(evt.x, evt.y)
			-- S.press still open: the double came on its second press, before
			-- that click's release, so no point of the double's own is drawn yet
			local drawing = hasPoly(c)
			local used, ev, spent
			if c.mode == "edit" or E.checkLost() then
				used, ev, spent = E.double(evt, p)
			else
				used, ev = controller.double(c, p, reach(evt.x, evt.y, controller.CLOSE_PX), S.press ~= nil)
			end
			local took = handled(used, ev)
			-- this double closed the polygon, or its first click did on the
			-- first corner: its second click is spent. Any other double without
			-- a draft (two quick clicks apart, a point just taken back) is a
			-- click that draws. The release is still to come when the double
			-- came on the press [計測, 40464], whichever of the two was told
			-- first (not known)
			if spent or (drawing and c.draft == nil)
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
			S.lost = nil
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
	-- [計測, 40456] and Button [計測, 40460]), and the tooltip says why.
	-- It can still be pressed: the caller's onClick must refuse the press
	-- itself (controller.setSnap and setClear do), and the panel built
	-- again gives the same value, which wins over the button's own state (builtin.lua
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
	-- S.zw.open is false then. gen: the opening it was made for (nil: the
	-- one shown). A double-click may close the window and open it again at
	-- once (E.double): the onClose of the first, told late, must not let the
	-- zone go again. Only for CLOSE_STEPS, as the game may keep the first
	-- onClose for good, and then it is the player's ✕
	local function zoneCloseShown(gen)
		if not S.zw.open then return end
		if gen and gen ~= S.zw.gen and S.step - (S.zw.openedAt or 0) <= CLOSE_STEPS then return end
		S.lost = nil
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
		S.lost = nil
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

	-- the type buttons the same way: a click made for the zone before
	-- changes the zone shown, never one no longer seen. A no-building
	-- zone has none
	local function zoneUseShown(use)
		if S.zw.params and S.zw.params.setUse then S.zw.params.setUse(use) end
	end

	-- "Replace now" the same way
	local function zoneReplaceShown()
		if S.zw.params and S.zw.params.replace then S.zw.params.replace() end
	end

	-- the types a zone can be changed to: not to or from no building,
	-- which has no parcels to give a use (zones.setUse)
	local function usesFor(typeKey)
		if typeKey == "EZ_USE_N" then return nil end
		local out = {}
		for _, u in ipairs(USE_ORDER) do
			if u ~= "N" then out[#out + 1] = { use = u, key = "EZ_USE_" .. u, text = T("EZ_USE_" .. u) } end
		end
		return out
	end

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
		local resultKey, resultVals = controller.replacedText(c, id)
		local result = resultKey and controller.fill(T(resultKey), resultVals) or nil
		-- the same zone, type, place and line (or a failure for them): nothing,
		-- so a refresh does not open it again or log again
		local sig = tostring(id) .. "|" .. typeKey .. "|" .. cls .. "|" .. (result or "")
		if sig == S.zw.sig then return end
		S.zw.sig = sig
		S.zw.serial = S.zw.serial + 1
		local serial = S.zw.serial
		local was = S.zw.open
		if not was then S.zw.gen, S.zw.openedAt = S.zw.gen + 1, S.step end
		local gen = S.zw.gen
		local function remove()
			local ev = controller.remove(S.ctl, id)
			local sent = send(ev)
			S.zw.deleted = ev and { name = ev.name, param = ev.param, sent = sent == true } or nil
		end
		local uses = usesFor(typeKey)
		-- the selection stays: the answer's refresh changes the window's
		-- type and the map's color, the zone still being edited
		local function setUse(use)
			clicked(function()
				local ev = controller.setUse(S.ctl, id, use)
				local sent = send(ev)
				S.zw.used = ev and { name = ev.name, param = ev.param, sent = sent == true } or nil
			end)()
		end
		-- the selection stays, for the answer's line in this window
		local function replace()
			clicked(function()
				local ev = controller.replace(S.ctl, id)
				local sent = send(ev)
				S.zw.replaced = ev and { name = ev.name, param = ev.param, sent = sent == true } or nil
			end)()
		end
		local params = {
			title = controller.fill(T("EZ_ZONE_TITLE"), { id = id }),
			typeText = T(typeKey), type = typeKey, cls = cls, serial = serial, zone = id,
			-- the window makes its button (a part is made only in a recipe's
			-- function); its click and the probe's ui.zoneDelete run this
			removeText = T("EZ_REMOVE"),
			delete = clicked(remove), onDelete = zoneDeleteShown,
			uses = uses, setUse = uses and setUse or nil, onUse = zoneUseShown,
			-- for the zones with a use to replace by, as the type buttons
			replaceText = uses and T("EZ_REPLACE") or nil, replaceTip = uses and T("EZ_REPLACE_TIP") or nil,
			replace = uses and replace or nil, onReplace = zoneReplaceShown, result = uses and result or nil,
			onClose = function() zoneCloseShown(gen) end,
			onBack = zoneBack,
		}
		-- another zone, or another place: addWindow alone, also while one is
		-- shown, as the same recipe and key replace its params in place and
		-- bring it to the front [ソース, builtin.lua
		-- 967-1003]; no remove and add on the same key in one go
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
			serial = S.zw.serial, cls = S.zw.cls, err = S.zw.err,
			-- whether its type buttons show (not for no building)
			canSetUse = S.zw.open == true and S.zw.params ~= nil and S.zw.params.uses ~= nil,
			-- whether "Replace now" shows, and the line of its answer
			canReplace = S.zw.open == true and S.zw.params ~= nil and S.zw.params.replace ~= nil,
			result = S.zw.open == true and S.zw.params ~= nil and S.zw.params.result or nil }
	end

	-- Reads one modifier key: true, false, or nil in a game without the call.
	-- type() of inputAction's functions is "table", not "function" [計測,
	-- 40460], so only nil is asked and the call itself decides.
	local function keyDown(id)
		local ok, r = pcall(function()
			local f = api.gui.inputAction.modifierOnlyActionIsActive
			if f == nil then return nil end
			return f(id)
		end)
		if ok and type(r) == "boolean" then return r end
		if not ok and S.keys.logged == nil then
			S.keys.logged = tostring(r)
			log("could not read the keys: " .. S.keys.logged)
		end
		return nil
	end

	-- the key as the player has it set, else the name it has at first: what
	-- comes back for a gamepad or an unset key was not seen, so anything
	-- that is not a short line is left out
	local function keyName(id, first)
		local ok, r = pcall(function()
			local f = api.util.getKeyName
			if f == nil then return nil end
			return f(id)
		end)
		if ok and type(r) == "string" and #r <= 24 and r:find("%S") and not r:find("%c") then return r end
		return first
	end

	-- One reading of the two keys, only in size (onStep below). True when
	-- something shown changed.
	local function readKeys()
		local c, k = S.ctl, S.keys
		-- the step was queued: the size may be gone by now
		if not S.open or c.mode ~= "size" then return false end
		local changed = false
		-- once a size: the keys can be set anew between two
		if c.held == nil then
			local a, b = keyName(ROTATE_KEY, "Ctrl"), keyName(SWAP_KEY, "Shift")
			changed = a ~= k.rotate or b ~= k.swap
			k.rotate, k.swap = a, b
		end
		local rotate, swap = keyDown(ROTATE_KEY), keyDown(SWAP_KEY)
		local ok = rotate ~= nil and swap ~= nil
		if ok ~= k.ok then k.ok, changed = ok, true end
		-- one that cannot be read is not pressed, and its note would lie: both off
		if not ok then rotate, swap = false, false end
		if controller.keys(c, rotate, swap) then
			drawMarks()
			changed = true
		end
		return changed
	end

	-- the note's text, nil when there is none to show
	local function keyTipText()
		local k = S.keys
		if not k.ok or not controller.tip(S.ctl) then return nil end
		return controller.fill(T("EZ_TIP_ROTATE"), { key = k.rotate }) .. "\n"
			.. controller.fill(T("EZ_TIP_SWAP"), { key = k.swap })
	end

	-- The note beside the mouse, registered once. The tooltip's box is drawn
	-- by selectors naming vanilla's own recipes; under one of ours only this
	-- class brings it (Cursor Altitude Tooltip's, seen in the game). It lets
	-- the mouse through: the clicks under it are the tool's.
	local KeyTip = react.RegisterRecipe("HummerEasyZoningKeyTip", function(param)
		react.setMouseTransparent(true)
		return builtin.BoxLayout{ children = {
			builtin.TextView{
				meta = { class = "font-scale-tooltip, default-tooltip-configuration", mouseTransparent = true },
				text = param.text,
			},
		} }
	end)

	local Panel = react.RegisterRecipe("HummerEasyZoningPanel", function(params)
		local rev = react.useState(0)
		local payload = params.payload
		S.bump = function() rev:set(rev:old() + 1) end
		local c = S.ctl

		S.keys.tip = payload and payload.setActionFn and keyTipText() or nil
		if payload and payload.setActionFn then
			local tip = S.keys.tip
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
				if tip then children[#children + 1] = builtin.ActionTooltip{ recipe = KeyTip, param = { text = tip } } end
				return builtin.ActionDescriptor{
					tool = TOOL,
					terrainCirclePolicy = "Never",
					onBack = function() back(params.onClose) end,
					children = children,
				}
			end, "HummerEasyZoningAction/" .. tostring(S.lay.version)
				-- the action is made anew only under another key
				.. (tip and "/tip/" .. S.keys.rotate .. "/" .. S.keys.swap or ""))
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
				S.water = readWater()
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
			S.water, S.aim, S.lost, S.plans = nil, nil, nil, {}
			S.keys.tip = nil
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
			-- the keys, read only while they mean something
			if c.mode == "size" then
				react.enqueueJoin(function()
					local ok, changed = pcall(readKeys)
					if not ok then
						if S.keys.logged ~= tostring(changed) then
							S.keys.logged = tostring(changed)
							log("the keys raised: " .. S.keys.logged)
						end
					elseif changed then redraw() end
				end, "HummerEasyZoning:keys")
			end
		end)

		react.onStepTimer(function()
			react.enqueueJoin(function()
				local ok, changed = pcall(refresh, false)
				if ok and changed then
					-- the points may have new numbers: the lit one is read again
					local h = c.hover
					if c.mode == "edit" and h and h.kind == "point" and S.mouse then
						local hit = aimAt(S.mouse[1], S.mouse[2], readCamera())
						c.hover = hit and { kind = "point", id = c.selected, i = hit } or nil
					elseif c.mode == "edit" and h and h.kind == "edge" and not c.drag and S.mouse then
						-- the edge may be gone or elsewhere
						local x, y = S.mouse[1], S.mouse[2]
						hoverAt(x, y, world(x, y), readCamera())
					end
					drawMarks()
					redraw()
				end
				-- the selected zone gone in the read: its window too
				if ok then syncZoneWindow() end
				-- a held button sends no Moved events at times: follow the mouse
				if ok and (c.drag or controller.holding(c)) and S.mouse then
					local p
					if c.drag then p = dragTo(S.mouse[1], S.mouse[2]) else p = world(S.mouse[1], S.mouse[2]) end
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
		-- an R, C or I zone drawn clears nothing. Snap not while
		-- auto-placing: it always takes a junction near the mouse. While
		-- one cannot be pressed its tooltip says why
		local snapOn = controller.snapAllowed(c)
		shown.snapTip = snapOn and "EZ_SNAP" or "EZ_SNAP_ONLY_POINTS"
		local clearOn = controller.clearAllowed(c)
		shown.clearTip = clearOn and "EZ_CLEAR" or "EZ_CLEAR_ONLY_N"
		add(row({
			shapeGroup(c, shown),
			gui_react_util.makeHorizontalSpacer(),
			toggle(T(shown.snapTip), ICONS.snap, c.snap, function() controller.setSnap(c) end,
				snapOn),
			toggle(T(shown.clearTip), ICONS.clear, c.clear, function() controller.setClear(c) end,
				clearOn),
		}))
		if picking(c) then
			add(text(controller.fill(T("EZ_SIZE"), { r = c.size }), "font-scale-body, hummer-easy-zoning-size"))
		end
		add(content_card.makeInfoHint(controller.fill(T(controller.hintKey(c)),
			{ rotate = S.keys.rotate, swap = S.keys.swap }), true))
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
		-- the note of the two keys: whether it shows, its text, the keys'
		-- names and whether they can be read (nil before the first size)
		keyTip = function()
			local k = S.keys
			return { shown = k.tip ~= nil, text = k.tip, rotate = k.rotate, swap = k.swap, readable = k.ok, err = k.logged }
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
		-- what the mouse was last measured with: the water's height, the point
		-- it takes and that point's pixel, the mouse's own pixel, and whether
		-- the screen places could not be read (fallback: metres). edge: the
		-- edge it takes, ok when a point can be added there; mark: the place
		-- marked on it; lost: the zone the last click left, kept for that
		-- click's own double. As kept, no camera call: the probe asks at any time
		aim = function()
			if not S.open then return nil end
			local a = S.aim or {}
			local h, e = S.ctl.hover, S.edge
			local over = h and h.kind == "edge" and h.p and { a = h.i, b = h.j, p = { h.p[1], h.p[2] },
				px = h.px and { h.px[1], h.px[2] } or nil, d = h.d, by = h.by, ok = e ~= nil and e.ok == true } or nil
			return { water = S.water, hover = a.hover, at = a.at, mouse = S.mouse, fallback = a.fallback,
				edge = over, mark = e and e.ok and { e.p[1], e.p[2] } or nil, lost = S.lost and S.lost.id or nil }
		end,
		-- a mouse event by its pixel, through the handler the game calls: what
		-- it returned (true: kept from the game), nil while the window is closed
		mouse = function(name, x, y, button)
			if not S.open then return nil end
			local ok, r = pcall(function()
				return onMouse({ type = api.gui.mouse.Event.Type[name], x = x, y = y, button = button or 0 })
			end)
			if not ok then log("ui.mouse raised: " .. tostring(r)); return nil end
			return r == true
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
		-- a type button of the zone window; false for a zone without them
		zoneUse = function(use)
			S.zw.used = nil
			if not (S.zw.params and S.zw.params.uses) then return false end
			S.zw.params.onUse(use)
			return S.zw.used
		end,
		-- its "Replace now"; false for a zone without it
		zoneReplace = function()
			S.zw.replaced = nil
			if not (S.zw.params and S.zw.params.replace) then return false end
			S.zw.params.onReplace()
			return S.zw.replaced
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
		react.onMount(function() S.open, S.lost, S.plans, S.keys.tip = false, nil, {}, nil end)
		-- nor the zone window: the load took it, and a selection of the game
		-- before would match the same id, type and place, so sync would see
		-- nothing to do and leave no window while reading it open (an
		-- onClose of the old one while none shows does nothing: S.zw.open)
		react.onMount(function()
			if S.ctl.mode == "edit" then controller.deselect(S.ctl) end
			S.zw.open, S.zw.zone, S.zw.type, S.zw.cls, S.zw.sig, S.zw.params = false, nil, nil, nil, nil, nil
			S.zw.err, S.zw.logged, S.zw.deleted, S.zw.used, S.zw.replaced = nil, nil, nil, nil, nil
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
