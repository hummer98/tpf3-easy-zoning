-- The window's side of the e2e mailbox (e2e_proto.lua): runs the probe's
-- requests through the same controller functions the mouse calls, and
-- writes the reports and the window's state into the GUI save data, where
-- the probe's commands (remote_probe_ext.lua) read them. The shape of Bus
-- Hub Planner's e2e_bridge, cut down to what this window has.
--
-- The game API is only in env (replaceable in the unit tests) and in the
-- ui the layer script attaches (open, close, send, refresh).
local proto = require "hummer_easy_zoning::/gui/easy_zoning/e2e_proto.lua"
local controller = require "hummer_easy_zoning::/gui/easy_zoning/controller.lua"
local game = require "hummer_easy_zoning::/easy_zoning/game.lua"
local dialog = require "hummer_easy_zoning::/gui/easy_zoning/migrate_dialog.lua"

local bridge = {}

-- seconds between two polls (react.onStepTimer)
bridge.POLL = 0.25

bridge.env = {
	getData = function(key)
		local ok, d = pcall(function() return api.gui.game.getGuiSaveData(key) end)
		if ok then return d end
		return nil
	end,
	setData = function(key, value)
		return pcall(function() api.gui.game.setGuiSaveData(key, value) end)
	end,
	wallTime = function()
		local ok, t = pcall(function() return os.time() end)
		return ok and t or nil
	end,
	log = function(msg) print("[EasyZoning] " .. tostring(msg)) end,
}

-- the window: { ctl, open(), close(), isOpen(), send(event) -> ok, refresh(),
-- and optional: nameOf(town) -> name, T(key) -> text, waiting() -> count,
-- drawn() -> keys on the map, layer() -> the layer bar's state,
-- aim() -> what the mouse was last measured with,
-- keyTip() -> the note of size's two keys (shown, text, readable),
-- zoneWindow() -> the zone window's state, and the zone window's ways:
-- zoneClose() (its ✕), zoneBack(both) (its Esc), zoneDelete() (its
-- Remove) -> the event sent or nil, zoneUse(use) (its type buttons) -> the
-- same, or false for a zone without them, zoneReplace() (its Replace now)
-- -> as zoneUse, zoneStale(serial) (an older ✕),
-- mouse(type, x, y, button) -> what the window's own mouse handler returned }
local ui = nil
-- the last state written (game.encode), so an unchanged window writes nothing
local lastWritten = nil
-- the error messages logged already (one line each, not one per poll)
local logged = {}

function bridge.attach(u)
	ui = u
	lastWritten = nil
end

-- plain tables out of what the GUI save data hands back
local function plain(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "string" or t == "number" or t == "boolean" then return v end
	if t ~= "table" or depth > 12 then return nil end
	local out = {}
	local ok = pcall(function()
		for k, x in pairs(v) do
			if type(k) == "string" or type(k) == "number" then out[k] = plain(x, depth + 1) end
		end
	end)
	return ok and out or nil
end
bridge.plain = plain

-- the window's state as the probe's ui command shows it
function bridge.view(u)
	local v = controller.view(u.ctl)
	v.open = u.isOpen() == true
	-- the refusal as the window shows it: its key, the values filled in
	-- (a town's name) and, with the translation at hand, the text itself
	local key, vals = controller.message(u.ctl, u.nameOf)
	v.message, v.messageVals = key, vals
	if key and type(u.T) == "function" then
		local ok, t = pcall(u.T, key)
		if ok then v.text = controller.fill(t, vals) end
	end
	-- the keys drawn on the map and the layer bar's state (the layer
	-- script's)
	-- and the zone window
	for _, k in ipairs({ "drawn", "dragging", "layer", "zoneWindow", "buttons", "draftMarks", "selectedDrawn", "aim", "keyTip" }) do
		if type(u[k]) == "function" then
			local ok, x = pcall(u[k])
			if ok then v[k] = plain(x) end
		end
	end
	-- the migration dialog (decision, open, text, the answer sent)
	v.dialog = dialog.view()
	-- the "waiting to be rebuilt" count the window shows (the state's own)
	if type(u.waiting) == "function" then
		local ok, n = pcall(u.waiting)
		if ok then v.waiting = tonumber(n) end
	end
	return v
end

-- Runs one checked request (op, a from proto.check) on the window.
-- Returns the result, or nil and why.
function bridge.apply(u, op, a)
	local c = u.ctl
	local already = nil
	if op == "open" then
		-- a push while open would close the towns layer the window opened
		if u.isOpen() then already = true else u.open() end
	elseif op == "close" then
		u.close()
	elseif op == "view" then
		-- nothing: the report carries the view
	elseif op == "migrate" then
		-- the dialog stands without the window: a button of it, then closed
		local r, why = dialog.answer(a.answer)
		if not r then return nil, why end
	elseif op == "preview" then
		-- read only: a controller of its own, the window's state left alone
		local pv = controller.previewAt(c, a.p, a.r)
		local out = controller.plainPreview(pv) or {}
		out.parts = {}
		local m = type(pv.made) == "table" and pv.made or {}
		for k, part in ipairs(m.parts or {}) do
			out.parts[k] = { use = part.use, poly = plain(part.poly) }
		end
		return { op = op, preview = out }
	elseif op == "layer" then
		-- a layer button's open without the button
		if type(u.openLayer) ~= "function" then return nil, "no layer opener" end
		local res = { op = op, fired = u.openLayer(a.layer) == true }
		res.ui = bridge.view(u)
		return res
	else
		-- the player can only click with the window open (its tool is the
		-- one on the stack then)
		if not u.isOpen() then return nil, "the window is not open (send open first)" end
		-- the zone window's own ways: only while it shows, as the player
		-- can press them only then
		if op == "zoneClose" or op == "zoneBack" or op == "zoneDelete" or op == "zoneUse"
			or op == "zoneReplace" or op == "zoneStaleClose" then
			local zw = type(u.zoneWindow) == "function" and u.zoneWindow() or nil
			if type(zw) ~= "table" or zw.open ~= true then return nil, "no zone window" end
		end
	end
	local consumed, ev, deleted
	if op == "mode" then
		-- the panel's modes only: a name the panel
		-- has no button for is an error, not a silent idle
		if a.mode ~= "idle" and a.mode ~= "pick" and not controller.USES[a.mode] then
			return nil, "bad mode " .. tostring(a.mode)
		end
		if a.shape ~= nil and a.shape ~= "rect" and a.shape ~= "poly" then
			return nil, "bad shape " .. tostring(a.shape)
		end
		controller.setMode(c, a.mode)
		if a.shape ~= nil then controller.setShape(c, a.shape) end
	elseif op == "shape" then
		if a.shape ~= "rect" and a.shape ~= "poly" then return nil, "bad shape " .. tostring(a.shape) end
		controller.setShape(c, a.shape)
	elseif op == "snap" then
		-- as the button: no change while auto-placing
		if not controller.snapAllowed(c) then return nil, "snap not while auto-placing (pick or size)" end
		controller.setSnap(c, a.on)
	elseif op == "clear" then
		-- as the button: no change while R, C or I is drawn
		if not controller.clearAllowed(c) then return nil, "clear only while not drawing R, C or I" end
		controller.setClear(c, a.on)
	elseif op == "select" then
		controller.select(c, a.id)
		if c.mode ~= "edit" then
			-- the refused select left edit: the zone window follows first
			if u.refresh then u.refresh() end
			return nil, "no zone " .. tostring(a.id)
		end
	elseif op == "deselect" then
		controller.deselect(c)
	elseif op == "pick" then
		-- the button, then the mouse at p: the preview the player would see
		if c.mode ~= "pick" then controller.setMode(c, "pick") end
		controller.move(c, a.p)
	elseif op == "size" then
		-- the click that sets the centre, then the mouse at p
		if c.mode == "pick" then controller.click(c, c.pickAt and c.pickAt.center or a.p) end
		if c.mode ~= "size" then return nil, "no centre picked (" .. tostring(c.why) .. ")" end
		controller.move(c, a.p)
	elseif op == "rotate" or op == "swap" then
		-- what the key does, without the key
		if c.mode ~= "size" then return nil, "not sizing (send pick and size first)" end
		consumed = controller.turn(c, op)
	elseif op == "confirm" then
		-- size's click where the mouse is (the size stays as set)
		if c.mode ~= "size" or not c.pickAt then return nil, "not sizing (send pick and size first)" end
		local at, R = c.pickAt.center, c.size
		consumed, ev = controller.click(c, { at[1] + R, at[2] })
	elseif op == "cancel" then
		consumed = controller.back(c, nil)
	elseif op == "remove" then
		ev = controller.remove(c, a.id)
	elseif op == "click" then
		controller.press(c, a.p, a.reach)
		-- edge given: the reaches the mouse's click has (the selected
		-- zone's point or edge keeps it); without, the click as before
		-- in draw the reach is the polygon's close reach (metres)
		if a.edge or c.mode == "draw" then
			consumed, ev = controller.click(c, a.p, a.reach, a.edge)
		else
			consumed, ev = controller.click(c, a.p)
		end
	elseif op == "press" then
		consumed = controller.press(c, a.p, a.reach)
	elseif op == "move" then
		consumed = controller.move(c, a.p, a.reach, a.reach)
	elseif op == "release" then
		consumed, ev = controller.click(c, a.p)
	elseif op == "drag" then
		consumed = controller.press(c, a.from, a.reach, a.angle)
		controller.move(c, a.to)
		-- hold: the button stays down, so the probe can read the held
		-- rectangle; a release op ends it
		if not a.hold then consumed, ev = controller.click(c, a.to) end
	elseif op == "double" then
		consumed, ev = controller.double(c, a.p, a.reach)
	elseif op == "right" then
		consumed, ev = controller.right(c, a.p, a.reach)
	elseif op == "zoneClose" then
		u.zoneClose()
	elseif op == "zoneBack" then
		u.zoneBack(a.both == true)
	elseif op == "zoneDelete" then
		-- the button's own click sends it: reported below, not sent again
		deleted = u.zoneDelete()
	elseif op == "zoneUse" then
		-- through the button's click, so a refusal is the player's too
		deleted = u.zoneUse(a.use)
		if deleted == false then return nil, "this zone's type cannot be changed" end
	elseif op == "zoneReplace" then
		deleted = u.zoneReplace()
		if deleted == false then return nil, "this zone has no Replace now" end
	elseif op == "zoneStaleClose" then
		u.zoneStale(a.serial)
	elseif op == "mouse" then
		-- by its pixel, through the handler: it sends its own event
		consumed = u.mouse(a.type, a.x, a.y, a.button)
	end
	local res = { op = op, consumed = consumed == true, already = already }
	if ev then
		res.event, res.param = ev.name, ev.param
		res.sent = u.send(ev) == true
	elseif type(deleted) == "table" then
		res.event, res.param, res.sent = deleted.name, deleted.param, deleted.sent == true
	end
	if u.refresh then u.refresh() end
	res.ui = bridge.view(u)
	return res
end

-- Takes the requests the window has not answered, runs them, and writes
-- the reports with the window's state; with no request, writes the
-- window's state only when it changed (the probe's ui command reads it
-- with no changing command first).
function bridge.poll()
	if not ui then return end
	local env = bridge.env
	local now = env.wallTime()
	if type(now) ~= "number" then return end
	local rep = plain(env.getData(proto.REP_KEY))
	if type(rep) ~= "table" then rep = {} end
	local todo = proto.pending(plain(env.getData(proto.REQ_KEY)), rep, now)
	local reports = rep.reports
	local high = tonumber(rep.done)
	for _, r in ipairs(todo) do
		if high == nil or r.seq > high then high = r.seq end
		local a, err = proto.check(r.op, r.args)
		local res = nil
		if a then
			local ok, out, why = pcall(bridge.apply, ui, r.op, a)
			if ok then res, err = out, why else err = "the window raised: " .. tostring(out) end
		end
		reports = proto.addReport(reports, { seq = r.seq, op = r.op, ok = res ~= nil, error = err, result = res,
			wall = now })
	end
	-- a window that raises here writes nothing (the probe's wait runs out
	-- and says so); the host logs the error once
	local view = bridge.view(ui)
	local text = game.encode(view)
	if #todo == 0 and text == lastWritten then return end
	local ok, e = env.setData(proto.REP_KEY, { v = proto.VERSION, reports = reports or {}, done = high, ui = view,
		wall = now })
	if ok then
		lastWritten = text
	elseif not logged[tostring(e)] then
		logged[tostring(e)] = true
		env.log("could not write the e2e report: " .. tostring(e))
	end
end

-- Called in a recipe's body: polls while the recipe is mounted.
function bridge.host(react)
	react.onStepTimer(function()
		react.enqueueJoin(function()
			local ok, e = pcall(bridge.poll)
			if not ok and not logged[tostring(e)] then
				logged[tostring(e)] = true
				bridge.env.log("the e2e poll raised: " .. tostring(e))
			end
		end, "EasyZoningE2E:poll")
	end, bridge.POLL)
end

return bridge
