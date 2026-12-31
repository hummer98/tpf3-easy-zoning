-- The mailbox between the probe's commands (remote_probe_ext.lua, run in
-- the GUI script's Lua state) and the window (e2e_bridge.lua, in the react
-- recipe's state). The two states share no Lua tables, only the GUI save
-- data, so a request is written there and the window answers in a report
-- (the shape of Bus Hub Planner's e2e_proto). Pure Lua: the clock and the
-- save data come in as arguments.
local input = require "hummer_easy_zoning::/easy_zoning/input.lua"

local proto = {}

proto.VERSION = 1
proto.REQ_KEY = "hummer_easy_zoning.e2e.req"
proto.REP_KEY = "hummer_easy_zoning.e2e.rep"
-- reports kept in REP_KEY (the newest); the probe reads its own by seq
proto.KEPT = 10
-- seconds (os.time) after which a request nobody took is dropped: a request
-- left in a save must not run when the save is loaded days later
proto.STALE_WALL = 30
-- seconds the probe waits for the window to take a request
proto.PICKUP = 5

-- the window's operations; each is the controller function a click calls
-- (controller.lua), so the e2e takes the player's path
proto.OPS = {
	open = true, close = true, view = true,
	mode = true, shape = true, snap = true, clear = true,
	click = true, press = true, move = true, release = true, drag = true,
	double = true, right = true, remove = true,
	-- the auto zones without the mouse: pick makes
	-- the preview at p, size sets R from p, confirm is size's click
	pick = true, size = true, confirm = true, cancel = true,
	rotate = true, swap = true,
	select = true, deselect = true,
	-- read and layer commands of the probe's own (preview, layer.open),
	-- run in the window's state; both work with the window closed
	preview = true, layer = true,
	-- the migration dialog's buttons (migrate_dialog.lua): open without
	-- the window, as the dialog is
	migrate = true,
	-- the zone window's ✕, Esc (both: the same Esc reached the Easy Zoning
	-- window too), Remove, and a ✕ of a window opened before it, late;
	-- taken only while the zone window is open
	zoneClose = true, zoneBack = true, zoneDelete = true, zoneStaleClose = true,
	-- its type buttons: use is R, C or I
	zoneUse = true,
	-- its Replace now
	zoneReplace = true,
	-- a mouse event by its pixel, measured on the screen as the player's own is
	mouse = true,
}
local MOUSE = { Moved = true, Pressed = true, Released = true, Clicked = true, DoubleClicked = true }

local function point(p)
	if type(p) ~= "table" then return nil end
	local x, y = tonumber(p[1] or p.x), tonumber(p[2] or p.y)
	if x == nil or y == nil or x ~= x or y ~= y or math.abs(x) == math.huge or math.abs(y) == math.huge then
		return nil
	end
	return { x, y }
end
proto.point = point

-- The arguments of op, checked, as plain values; or nil and why. Run on
-- the probe's side before anything is written, so a typo is answered at
-- once instead of after PICKUP seconds.
local MODES = { pick = true, R = true, C = true, I = true, N = true, idle = true }
local SHAPES = { rect = true, poly = true }

function proto.check(op, args)
	if not proto.OPS[op] then return nil, "unknown operation " .. tostring(op) end
	if args ~= nil and type(args) ~= "table" then return nil, "args must be an object" end
	args = args or {}
	local a = {}
	if op == "mode" then
		-- the panel's buttons: Auto zone (pick), the four
		-- zone types, or none; shape, when given, is the shape switch's
		-- choice made with it (left out, the panel's stays)
		if not MODES[args.mode] then return nil, "bad mode" end
		a.mode = args.mode
		if args.shape ~= nil then
			if not SHAPES[args.shape] then return nil, "bad shape" end
			a.shape = args.shape
		end
	elseif op == "shape" then
		if not SHAPES[args.shape] then return nil, "bad shape" end
		a.shape = args.shape
	elseif op == "snap" or op == "clear" then
		if args.on ~= nil and type(args.on) ~= "boolean" then return nil, "on must be true or false" end
		a.on = args.on
	elseif op == "select" or op == "remove" then
		local id = tonumber(args.id)
		if id == nil then return nil, op .. " needs id" end
		a.id = id
	elseif op == "preview" then
		-- {x, y} or {p}; r is the size to build at, left out for the
		-- default as the pick shows it
		a.p = point(args.p) or point({ args.x, args.y })
		if not a.p then return nil, "preview needs x and y (world metres)" end
		if args.r ~= nil then
			local r = tonumber(args.r)
			if r == nil or r ~= r then return nil, "r must be a number (metres)" end
			a.r = r
		end
	elseif op == "layer" then
		if type(args.layer) ~= "string" or args.layer == "" then
			return nil, "layer.open needs layer, a layer button's id (menu.layers.noiseButton)"
		end
		a.layer = args.layer
	elseif op == "migrate" then
		if args.answer ~= "add" and args.answer ~= "skip" then return nil, "answer must be add or skip" end
		a.answer = args.answer
	elseif op == "zoneBack" then
		if args.both ~= nil and type(args.both) ~= "boolean" then return nil, "both must be true or false" end
		a.both = args.both
	elseif op == "zoneStaleClose" then
		local serial = tonumber(args.serial)
		if serial == nil then return nil, "zoneStaleClose needs serial" end
		a.serial = serial
	elseif op == "zoneUse" then
		if args.use ~= "R" and args.use ~= "C" and args.use ~= "I" then return nil, "zoneUse needs use: R, C or I" end
		a.use = args.use
	elseif op == "mouse" then
		if not MOUSE[args.type] then return nil, "mouse needs type: Moved, Pressed, Released, Clicked or DoubleClicked" end
		local at = point({ args.x, args.y })
		if not at then return nil, "mouse needs x and y (screen pixels)" end
		local button = args.button == nil and 0 or tonumber(args.button)
		if button ~= 0 and button ~= 1 and button ~= 2 then return nil, "button is 0 (left), 1 or 2 (right)" end
		a.type, a.x, a.y, a.button = args.type, at[1], at[2], button
	elseif op == "drag" then
		a.from, a.to = point(args.from), point(args.to)
		if not a.from or not a.to then return nil, "drag needs from and to as [x, y]" end
		-- hold: press and move only, so the e2e can read the rectangle
		-- being drawn before the release
		if args.hold ~= nil and type(args.hold) ~= "boolean" then return nil, "hold must be true or false" end
		if args.hold then a.hold = true end
		-- angle: the camera's angle (radians, getCameraData's w) the
		-- rectangle's press takes in place of the camera's own
		if args.angle ~= nil then
			if type(args.angle) ~= "number" or args.angle ~= args.angle or args.angle == math.huge
				or args.angle == -math.huge then return nil, "angle must be a number (radians)" end
			a.angle = args.angle
		end
	elseif op ~= "open" and op ~= "close" and op ~= "view" and op ~= "confirm" and op ~= "cancel"
		and op ~= "rotate" and op ~= "swap"
		and op ~= "deselect" and op ~= "zoneClose" and op ~= "zoneDelete"
		and op ~= "zoneReplace" then
		-- p as [x, y], or x and y (ui.pick {x, y})
		a.p = point(args.p) or point({ args.x, args.y })
		if not a.p then return nil, op .. " needs p as [x, y] or x and y (world metres)" end
	end
	if op == "press" or op == "click" or op == "double" or op == "right" or op == "drag" or op == "move" then
		-- the reach the mouse would have; the window computes it from the
		-- zoom (input.grabMetres), the probe has no zoom to give. A click
		-- presses first, as the mouse does, so it needs one too.
		local r = tonumber(args.reach)
		a.reach = (r and r > 0) and r or input.GRAB_FALLBACK_M
	end
	if op == "click" then
		-- the edge's reach (m): given, the click keeps the selected zone on
		-- its point or edge as the mouse's does; left out, the click as before
		local e = tonumber(args.edge)
		a.edge = (e and e > 0) and e or nil
	end
	return a
end

-- The request list with one more, the stale ones dropped.
function proto.withRequest(list, req, now)
	local out = {}
	for _, r in ipairs(type(list) == "table" and list or {}) do
		if type(r) == "table" and now - (tonumber(r.wall) or 0) <= proto.STALE_WALL then out[#out + 1] = r end
	end
	out[#out + 1] = req
	return out
end

-- The request list without seq (the probe gave up on it).
function proto.withoutRequest(list, seq)
	local out = {}
	for _, r in ipairs(type(list) == "table" and list or {}) do
		if type(r) == "table" and r.seq ~= seq then out[#out + 1] = r end
	end
	return out
end

-- The requests the window has not answered, oldest first (by seq), the
-- stale ones left out. rep.done is the highest seq answered: the reports
-- keep only KEPT, and a request whose report fell out must not run again.
function proto.pending(list, rep, now)
	local high = type(rep) == "table" and tonumber(rep.done) or nil
	local done = {}
	for _, r in ipairs(type(rep) == "table" and type(rep.reports) == "table" and rep.reports or {}) do
		if type(r) == "table" and r.seq ~= nil then done[r.seq] = true end
	end
	local out = {}
	for _, r in ipairs(type(list) == "table" and list or {}) do
		if type(r) == "table" and tonumber(r.seq) and not done[r.seq] and not (high and r.seq <= high)
			and now - (tonumber(r.wall) or 0) <= proto.STALE_WALL then
			out[#out + 1] = r
		end
	end
	table.sort(out, function(a, b) return a.seq < b.seq end)
	return out
end

-- The report list with one more, the newest KEPT kept.
function proto.addReport(reports, report)
	local out = {}
	for _, r in ipairs(type(reports) == "table" and reports or {}) do out[#out + 1] = r end
	out[#out + 1] = report
	while #out > proto.KEPT do table.remove(out, 1) end
	return out
end

-- The report of seq in REP_KEY's value, or nil.
function proto.findReport(rep, seq)
	if type(rep) ~= "table" or type(rep.reports) ~= "table" then return nil end
	for _, r in ipairs(rep.reports) do
		if type(r) == "table" and r.seq == seq then return r end
	end
	return nil
end

return proto
