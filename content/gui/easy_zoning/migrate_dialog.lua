-- The migration dialog: once per game, when Easy
-- Zoning first runs in it, offer to add the zones of Town Zoning (TZ) and
-- Smart Zoning (SZ) as this mod's zones. Only this GUI side reads the
-- source mods' state and the game script alone changes zones, on the
-- event hummer_easy_zoning.migrate, so each side has one job. The source mods' zones are not touched.
--
-- The dialog is base's DialogWindow (gui/menu/dialog_react_util.tl), opened
-- under its own key with the window api's addWindow / removeWindow (as Bus
-- Hub Planner's replace_dialog.lua), so base's and other mods' dialogs of
-- the same recipe stay up. Base calls onClose first and the choice's
-- onClick after it on a button, onClose alone on Esc [ソース, 40464
-- dialog_react_util.tl 17-35]: onClose closes the window, onClick answers.
--
-- The game is only in the functions attach takes (replaceable in tests).
local migrate = require "hummer_easy_zoning::/easy_zoning/migrate.lua"
local game = require "hummer_easy_zoning::/easy_zoning/game.lua"

local dialog = {}

-- the dialog's key in the window container (one at a time)
dialog.KEY = "hummer_easy_zoning.migrate"
-- seconds between two looks (react.onStepTimer); the dialog waits for the
-- game script's state after a load, which takes a few frames
dialog.POLL = 0.5
-- the source mods' game scripts (getEntityForGameScript names) [計測,
-- 2026-12-18/19, build 40464, a read-only eval in the GUI Lua]
dialog.SCRIPTS = {
	tz = "stombor_zoning::/game_mechanics/stombor_zoning/zoning.gs",
	sz = "smart_zoning::/game_mechanics/smart_zoning/smart_zoning.gs",
}

-- plain tables out of what the engine hands back (the GAME_SCRIPT state
-- comes as an engine-made table). Another mod's state may hold anything:
-- a table met again on the way down is dropped, so a cycle ends at once
-- instead of copying the same table until the depth runs out.
local function plain(v, depth, path)
	depth = depth or 0
	local t = type(v)
	if t == "string" or t == "number" or t == "boolean" then return v end
	if t ~= "table" or depth > 16 then return nil end
	path = path or {}
	if path[v] then return nil end
	path[v] = true
	local out = {}
	local ok = pcall(function()
		for k, x in pairs(v) do
			if type(k) == "string" or type(k) == "number" then out[k] = plain(x, depth + 1, path) end
		end
	end)
	path[v] = nil
	return ok and out or nil
end
dialog.plain = plain

-- One game script's state: found (its entity is there) and the state as
-- plain tables, or nil and why ("no_state", "read_error"). An unknown name
-- raises in getEntityForGameScript (the mod is not in this game), -1 is
-- the same: not found.
function dialog.readScript(name)
	local okE, e = pcall(function() return api.engine.system.gameScriptSystem.getEntityForGameScript(name) end)
	if not okE or type(e) ~= "number" or e < 0 then return false, nil, "no_mod" end
	local okS, s = pcall(function()
		local gs = api.engine.getComponent(e, api.type.ComponentType.GAME_SCRIPT)
		return gs and gs.state
	end)
	if not okS then return true, nil, "read_error" end
	if s == nil then return true, nil, "no_state" end
	local p = plain(s)
	if p == nil then return true, nil, "read_error" end
	return true, p
end

-- What the sources hold: the offer (migrate.offer), pending (a source mod
-- is in the game but its state cannot be read yet: right after a load it
-- may come later; answering now would write "none" over zones the player
-- has) and why per source that gave no state ({ tz = "no_mod" }).
-- read(mod) -> found, state, why (dialog.readScript on the mod's name).
function dialog.readSources(read)
	local states, why, pending = {}, {}, false
	for mod, name in pairs(dialog.SCRIPTS) do
		local ok, found, state, w = pcall(read, mod, name)
		if not ok then
			why[mod] = "read_error"
			pending = true
		elseif found and state == nil then
			why[mod] = w or "no_state"
			pending = true
		elseif not found then
			why[mod] = w or "no_mod"
		else
			states[mod] = state
		end
	end
	return migrate.offer(states.tz, states.sz), pending, why
end

-- What to do at a look: "wait" (look again),
-- "none" (nothing to add: write the mark only), "show" (open the dialog),
-- "done" (answered in this game, or acted on in this session). own: this
-- mod's game script state as plain tables, or nil while it cannot be read.
-- Any migrated but nil counts as answered, a broken value too (a dialog
-- every load is worse than none).
function dialog.shouldOffer(own, offer, offered, pending)
	if offered then return "done" end
	if own == nil then return "wait" end
	if type(own) == "table" and own.migrated ~= nil then return "done" end
	if pending then return "wait" end
	if offer == nil then return "none" end
	return "show"
end

-- the functions of the game (attach): send(ev) -> ok, seq; T(key);
-- windowApi() -> the window api; readOwn() -> own state or nil;
-- readSource(mod, name) -> found, state, why; recipe() -> DialogWindow;
-- log(msg)
local E = nil
-- the session's dialog as the probe sees it (dialog.view)
local D = nil
-- the dialog shown: { closed, done, api, recipe }
local current = nil
-- the error messages logged already (one line each, not one per look)
local logged = {}
-- An answer sent and the looks left until it is forgotten. _reset keeps
-- it: a mount again in the same game, before the game script's mark is in
-- the state, must not ask again. Forgotten once the mark is read, or after
-- ANSWER_LOOKS looks without it (another game loaded meanwhile asks then).
local answered = nil
dialog.ANSWER_LOOKS = 60

function dialog._reset()
	D = { offered = false, decision = nil, open = false }
	current = nil
end
dialog._reset()

local function log(msg)
	if logged[msg] then return end
	logged[msg] = true
	if E and type(E.log) == "function" then pcall(E.log, msg) end
end

-- base's DialogWindow, read when a dialog opens (not when this loads)
local function defaultRecipe()
	local ok, d = pcall(ug_require, "::/gui/menu/dialog_react_util.tl")
	if ok and type(d) == "table" and d.DialogWindow then return d.DialogWindow end
	return nil
end

function dialog.attach(e)
	E = e
	-- new wiring (the layer script loads once per game): nothing is on its way
	answered = nil
end

-- the counts the event carries (kept in the state's migrated)
local function countsOf(offer)
	local out = {}
	for _, src in ipairs(offer and offer.sources or {}) do
		out[src.mod] = { found = src.found, moved = src.moved, lost = src.lost, why = src.why }
	end
	return out
end

local function sendAnswer(answer)
	local param = { answer = answer }
	if answer ~= "none" then param.counts = countsOf(D.offer) end
	if answer == "add" then param.zones = D.offer and D.offer.zones or {} end
	local ok, sent, seq = pcall(E.send, { name = game.EVENTS.migrate, param = param })
	D.sent = { answer = answer, seq = ok and seq or nil, ok = ok and sent == true }
	if not ok or sent ~= true then log("could not send the migrate answer: " .. tostring(sent)) end
	if D.sent.ok then answered = dialog.ANSWER_LOOKS end
	return D.sent.ok
end

-- A choice of the dialog (its onClick, and ui.migrate): answers once. Does
-- not close the window: base has called onClose already on a button.
local function choose(me, answer)
	if me.done then return false end
	me.done = true
	D.decision = "show"
	D.closedBy = "button"
	D.open = false
	return sendAnswer(answer)
end

local function closeWindow(me)
	if me.closed then return end
	me.closed = true
	D.open = false
	if current == me then current = nil end
	pcall(me.api.removeWindow, me.recipe, dialog.KEY)
end

local function open()
	local text, lines = migrate.text(D.offer, E.T)
	D.text, D.lines = text, lines
	local okA, w = pcall(E.windowApi)
	if not okA or type(w) ~= "table" and type(w) ~= "userdata" then
		log("no window api for the migrate dialog: " .. tostring(w))
		return false
	end
	local r = (type(E.recipe) == "function" and E.recipe or defaultRecipe)()
	if not r then
		log("dialog_react_util not loaded: the migrate dialog is not shown")
		return false
	end
	local me = { api = w, recipe = r }
	local T = E.T
	local function tr(key)
		local ok, t = pcall(T, key)
		return ok and type(t) == "string" and t ~= "" and t or key
	end
	local ok, err = pcall(function()
		pcall(w.removeWindow, r, dialog.KEY)
		w.addWindow(r, dialog.KEY, {
			x = 0.5, y = 0.5,
			windowTitle = tr("EZ_MIG_TITLE"),
			displayText = text,
			-- Esc, and the first half of a button press: closes. On Esc no
			-- answer is written (the next load asks again); a button's
			-- onClick, after this, overwrites "esc".
			onClose = function()
				if me.closed then return end
				if D.closedBy == nil then D.closedBy = "esc" end
				closeWindow(me)
			end,
			choices = {
				{ text = tr("EZ_MIG_ADD"), onClick = function() choose(me, "add") end },
				{ text = tr("EZ_MIG_SKIP"), isSecondary = true, onClick = function() choose(me, "skip") end },
			},
			-- a click outside does not close it: the question is asked once
			closeOnPressOutside = false,
		})
	end)
	if not ok then
		log("the migrate dialog was not shown: " .. tostring(err))
		return false
	end
	current = me
	D.open = true
	return true
end

-- One look (on the main thread, from the button recipe's timer). Acts at
-- most once per session: "none" sends the mark, "show" opens the dialog.
function dialog.step()
	if not E or D.offered or D.decision == "done" then return D.decision end
	local okO, own = pcall(E.readOwn)
	if not okO then own = nil end
	if answered then
		-- an answer is on its way: wait for the mark rather than ask again
		if type(own) == "table" and own.migrated ~= nil then
			answered = nil
		else
			answered = answered - 1
			if answered > 0 then
				D.decision = "wait"
				return "wait"
			end
			answered = nil
		end
	end
	local offer, pending, why = nil, false, nil
	if type(own) == "table" and own.migrated == nil then
		offer, pending, why = dialog.readSources(E.readSource or function(_, name) return dialog.readScript(name) end)
	end
	D.why = why
	local d = dialog.shouldOffer(own, offer, D.offered, pending)
	D.decision = d
	if d == "none" then
		D.offered = true
		sendAnswer("none")
	elseif d == "show" then
		D.offered = true
		D.offer = offer
		open()
	end
	return d
end

-- The probe's ui.migrate: the button's onClick, then the window closed as
-- base closes it. nil and why when no dialog is up.
function dialog.answer(answer)
	local me = current
	if not me or me.closed or me.done then return nil, "no migrate dialog" end
	if answer ~= "add" and answer ~= "skip" then return nil, "answer must be add or skip" end
	local sent = choose(me, answer)
	closeWindow(me)
	return { answer = answer, sent = sent }
end

-- the probe's ui view: { offered, decision, open, closedBy, text, lines,
-- sent, why }
function dialog.view()
	return { offered = D.offered, decision = D.decision, open = D.open, closedBy = D.closedBy, text = D.text,
		lines = D.lines, sent = D.sent, why = D.why }
end

return dialog
