-- The watch over the town buildings, town by town: which buildings go is
-- found from when they were begun, not from catching them being built, so
-- the cost follows the buildings of the towns that have zones and not the
-- number of zones, and a building finished before it was looked at goes
-- too. Pure Lua: every game call goes through `w` (world.lua, or a stand-in
-- in the unit tests).
--
-- Everything remembered is in the saved state `s`: the game runs update in
-- many Lua states in turn, and what a module variable holds is not there on
-- the next update.
--   s.towns   tostring(town) -> { seen, phase, next }: game time in ms of the
--             last look, of the town's turn within CYCLE (nil: not known)
--             and of the next look
--   s.pending key -> { e, built, x, y, use, go, was, seen, sends, tries,
--             next, since }: buildings to be removed, or to be read again
--             (zones.sendKey is the key); x, y, use: as last read; go: the id
--             of the zone that lets it be removed though finished, good only
--             while that zone is there and has the building in it; was, seen:
--             of one not read yet, the zones as they were when it was put
--             here and whether it was being built then; next and since in s
--   s.fresh   ids of the zones to be looked at once as a whole
--   s.watchRun { mode, why, retry }: "town" or "circle" now, and why circle
--   s.watchMode "town" | "circle": chosen by the test event, nil otherwise;
--             s.watchShift ms the looks are put off the turn by it
--   s.watchSum, s.townStat: read-outs (game.watchView)
-- and on a zone
--   since     game time in ms from which its rule holds for a finished
--             building: when it was made or its shape changed
--   towns     tostring(town) -> true: towns with a building in or near it
--   recollect true while its towns are to be taken new, not added to
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"
local judge = require "hummer_easy_zoning::/easy_zoning/judge.lua"
local zones = require "hummer_easy_zoning::/easy_zoning/zones.lua"

local patrol = {}

-- ms between two turns of one town: the starts of a town's buildings share
-- one remainder modulo this [measured in one save, build 40464: 11,000
-- buildings of 10 towns, none off]. Only the time of the look hangs on it:
-- a start off the turn is found on the next look all the same.
patrol.CYCLE = 24000
-- ms after a town's turn its buildings are looked at
patrol.LAG = 1500
-- ms before the last look from which starts are looked at again: a building
-- begun in the step of that look may not have been in the list yet
patrol.BACK = 2000
-- seconds between two takings of the towns' list of buildings: taking it
-- costs whatever is read of it after [2.6 ms measured in the GUI, 11,000
-- buildings], so all the towns whose turn has gone by share one
patrol.TOWN_EVERY = 6
-- seconds between two zones whose towns are collected again: one zone at a
-- time whatever their number, so more zones make the round longer and not
-- the game slower
patrol.COLLECT_EVERY = 5
-- metres around a zone in which a town counts as the zone's: it is there
-- before its first building in the zone, more often than not
patrol.COLLECT_MARGIN = 200
-- seconds in which the zones just touched are gone through, and the least
-- of them in one update. Under the shortest scaffold seen (6.8 s), as only
-- what is still being built can be told from what was there before.
patrol.FRESH_IN = 5
patrol.FRESH_MIN = 2
-- seconds before a building sent, refused or unreadable that often is tried
-- again only every SLOW_AFTER: not given up, as a removal that never comes
-- would have to be made by hand
patrol.SENDS_FAST = 5
patrol.TRIES_FAST = 30
patrol.SLOW_AFTER = 120
-- buildings of the list read in one second at most
patrol.PENDING_READS = 50
-- buildings not read yet that keep the zones as they were, and the zones
-- they keep in all: a bound on the save for a game in which none can be read
patrol.WAS_MAX = 20
patrol.WAS_ZONES = 200
-- seconds the circles are used before the towns are tried again
patrol.RETRY = 60

------------------------------------------------------------------------
-- small things
------------------------------------------------------------------------

local function timer(w)
	local t0 = w.micros and w.micros()
	return function()
		local t1 = t0 and w.micros()
		if type(t0) == "number" and type(t1) == "number" then return (t1 - t0) / 1000 end
		return nil
	end
end

-- adds ms to one part of the watch's sums (s.watchSum, game.watchView)
function patrol.addMs(s, part, ms)
	if type(s.watchSum) ~= "table" then s.watchSum = { from = s.t } end
	local r = s.watchSum[part]
	if type(r) ~= "table" then r = { n = 0, ms = 0, max = 0 }; s.watchSum[part] = r end
	r.n = r.n + 1
	if ms then
		r.ms = r.ms + ms
		if ms > r.max then r.max = ms end
	end
end

local function sortedKeys(map)
	local out = {}
	for k in pairs(map) do out[#out + 1] = k end
	table.sort(out)
	return out
end

local function tables(s)
	for _, k in ipairs({ "towns", "pending", "fresh", "watchRun" }) do
		if type(s[k]) ~= "table" then s[k] = {} end
	end
end

-- "town" or "circle": how the last update watched
function patrol.mode(s)
	return type(s.watchRun) == "table" and s.watchRun.mode or nil
end

-- how many buildings wait, how many of them are tried slowly
function patrol.counts(s)
	local out = { pending = 0, slow = 0 }
	for _, it in pairs(type(s.pending) == "table" and s.pending or {}) do
		out.pending = out.pending + 1
		if type(it) == "table" and ((tonumber(it.sends) or 0) >= patrol.SENDS_FAST
			or (tonumber(it.tries) or 0) >= patrol.TRIES_FAST) then
			out.slow = out.slow + 1
		end
	end
	return out
end

------------------------------------------------------------------------
-- the list of buildings to remove
------------------------------------------------------------------------

-- the zones of list whose box meets one of boxes, with what a building is
-- judged by, as they are now (their polygons are replaced by an edit, not
-- changed)
local function asTheyAre(list, boxes)
	local out = {}
	for _, z in ipairs(list) do
		local b = zones.boxOfZone(z)
		for _, q in ipairs(boxes) do
			if zones.boxesMeet(b, q) then
				local c = { id = z.id, kind = z.kind, clear = z.clear, since = z.since, poly = z.poly }
				if type(z.parcels) == "table" then
					c.parcels = {}
					for k, p in ipairs(z.parcels) do c.parcels[k] = { use = p.use, poly = p.poly } end
				end
				out[#out + 1] = c
				break
			end
		end
	end
	return out
end

-- puts a building on the list once. b: as read, nil when it could not be;
-- go: the id of the zone that lets it be removed (nil: not known yet).
-- Returns its entry.
local function put(s, e, built, b, go)
	local key = zones.sendKey(e, built)
	local it = s.pending[key]
	if type(it) ~= "table" then
		it = { e = e, built = built, sends = 0, tries = 0, next = s.t, since = s.t }
		s.pending[key] = it
	end
	if b then it.x, it.y, it.use = b.x, b.y, b.use end
	if it.go == nil and go ~= nil then it.go, it.was, it.seen = go, nil, nil end
	return it
end

-- one that could not be read, with the zones to judge it by once it can be:
-- by then their times have moved on. take() gives those zones, asked only
-- while there is room for them. seen: it was being built.
local function putUnread(s, e, built, take, seen)
	local it = put(s, e, built)
	if it.go ~= nil or it.was ~= nil then return end
	local n, kept = 0, 0
	for _, o in pairs(s.pending) do
		if type(o) == "table" and type(o.was) == "table" then n, kept = n + 1, kept + #o.was end
	end
	if n >= patrol.WAS_MAX or kept >= patrol.WAS_ZONES then return end
	local was = take()
	if kept + #was <= patrol.WAS_ZONES then it.was, it.seen = was, seen end
end

-- one building read: on the list when the zones of list (s.zones when left
-- out) say it goes, or when that cannot be told yet
local function consider(s, b, list)
	local act, _, at = zones.verdict(s, b, nil, list)
	if act ~= nil then put(s, b.entity, b.built, b, at.holder) end
end

-- whether the zone id is there and has the building in it
local function holds(s, id, b)
	local z = id ~= nil and zones.find(s, id)
	if not z then return false end
	local at = judge.locate({ z }, b.x, b.y)
	return at.inN or at.zoneId ~= nil
end

-- One of the list, just read (b): what the zones say of it now, as
-- zones.verdict. Its go is made right first: of one read for the first time
-- it is found among the zones as they were, less those that are gone or off
-- the building since; one whose zone is gone or off it is judged anew.
local function settle(s, it, b)
	it.x, it.y, it.use = b.x, b.y, b.use
	local list = it.was
	it.was = nil
	while type(list) == "table" and it.go == nil do
		local act, _, at = zones.verdict(s, b, it.seen, list)
		if act == nil then break end
		if holds(s, at.holder, b) then
			it.go = at.holder
		else
			local rest = {}
			for _, z in ipairs(list) do if z.id ~= at.holder then rest[#rest + 1] = z end end
			list = rest
		end
	end
	it.seen = nil
	if not holds(s, it.go, b) then it.go = nil end
	local act, why, at = zones.verdict(s, b, it.go ~= nil)
	if act ~= nil and it.go == nil then it.go = at.holder end
	return act, why, at
end

-- The whole list judged again, due or not. For when a zone was added,
-- changed or removed, before the times of the others move on: after that a
-- building whose zone is gone could not be told from one begun before the
-- zone that has it now.
local function recheck(s, w, now)
	for key, it in pairs(s.pending) do
		if type(it) ~= "table" or type(it.e) ~= "number" then
			s.pending[key] = nil
		else
			local b = w.readBuilding(it.e, now)
			if b and b.built == it.built then
				if settle(s, it, b) == nil then s.pending[key] = nil end
			elseif b == nil and it.x ~= nil then
				-- by what was read before; whether it is being built is not
				-- known, so without a zone that lets it go it waits for that
				b = { x = it.x, y = it.y, use = it.use, built = it.built }
				if zones.verdict(s, b, true) == nil then
					s.pending[key] = nil
				else
					settle(s, it, b)
				end
			end
		end
	end
end

-- The list's buildings that are due: read again and judged again each time,
-- as a zone may have gone, moved or been drawn over since. Sends at most
-- env.max; env.send(b, why, at) makes one removal and says whether it was
-- sent. Returns how many were tried.
local function drain(s, w, now, env)
	local due = {}
	for key, it in pairs(s.pending) do
		if type(it) ~= "table" or type(it.e) ~= "number" then
			s.pending[key] = nil
		elseif (tonumber(it.next) or 0) <= s.t then
			due[#due + 1] = key
		end
	end
	table.sort(due, function(a, b)
		local x, y = s.pending[a], s.pending[b]
		local nx, ny = tonumber(x.next) or 0, tonumber(y.next) or 0
		if nx ~= ny then return nx < ny end
		return tostring(a) < tostring(b)
	end)
	local n, reads = 0, 0
	for _, key in ipairs(due) do
		if n >= env.max or reads >= patrol.PENDING_READS then break end
		local it = s.pending[key]
		reads = reads + 1
		local function again()
			it.tries = (tonumber(it.tries) or 0) + 1
			it.next = s.t + (it.tries >= patrol.TRIES_FAST and patrol.SLOW_AFTER or 1)
		end
		local built, why = w.builtAt(it.e)
		if why == "unreadable" or (built == nil and why == nil and it.built ~= nil) then
			again()
		elseif why == "gone" or built ~= it.built then
			-- removed, or another building by now: that one is found by its
			-- own start
			s.pending[key] = nil
		else
			local b = w.readBuilding(it.e, now)
			local act, reason, at
			if b then act, reason, at = settle(s, it, b) end
			if b == nil then
				again()
			elseif act == "unknown" then
				again()
			elseif act ~= "remove" then
				s.pending[key] = nil
			else
				local sentAt = type(s.sent) == "table" and s.sent[key]
				if type(sentAt) == "number" and s.t - sentAt < env.resend then
					-- sent by the circles, or by a list from before
					it.next = sentAt + env.resend
				else
					n = n + 1
					if env.send(b, reason, at) then
						it.sends = (tonumber(it.sends) or 0) + 1
						it.next = s.t + (it.sends >= patrol.SENDS_FAST and patrol.SLOW_AFTER or env.resend)
					else
						again()
					end
				end
			end
		end
	end
	return n
end

-- "Replace now" (game.replace): the buildings in the zone z that no zone
-- there allows, finished ones too, are put on the list once, let go by z;
-- drain removes them as any other. Returns { count, kept, unread }, or nil
-- when the circle could not be listed. count: those to go, already listed
-- ones too; kept: the finished ones the player preserves, asked only of
-- those not going already; unread: no use known in the zone, or not
-- readable at all in its circle (without a place, in or out is not known).
-- What goes for a no-building zone's sake is left to that zone.
function patrol.replace(s, w, z, now)
	tables(s)
	local c = zones.circleOfZone(z, 0)
	if not c then return nil end
	local list, ok = w.inCircle(c.x, c.y, c.r, "TOWN_BUILDING")
	if not ok then return nil end
	local out = { count = 0, kept = 0, unread = 0 }
	for _, e in ipairs(list) do
		local b = w.readBuilding(e, now)
		if b == nil then
			out.unread = out.unread + 1
		elseif holds(s, z.id, b) then
			local act, why = zones.verdict(s, b, true)
			if act == "unknown" then
				out.unread = out.unread + 1
			elseif act == "remove" and why == "wrong_use" then
				local it = s.pending[zones.sendKey(e, b.built)]
				local going = type(it) == "table" and it.go ~= nil
				if not going and b.site ~= true and w.blocked(e) then
					out.kept = out.kept + 1
				else
					put(s, e, b.built, b, z.id)
					out.count = out.count + 1
				end
			end
		end
	end
	return out
end

-- how many buildings on the list each zone lets go, by zone id
function patrol.waiting(s)
	local by, out = {}, {}
	for _, it in pairs(type(s.pending) == "table" and s.pending or {}) do
		local id = type(it) == "table" and it.go
		if id then by[id] = (by[id] or 0) + 1 end
	end
	for id, n in pairs(by) do out[#out + 1] = { zone = id, n = n } end
	table.sort(out, function(a, b) return tostring(a.zone) < tostring(b.zone) end)
	return out
end

------------------------------------------------------------------------
-- the zones: their time, their towns
------------------------------------------------------------------------

local function isIn(list, id)
	for _, v in ipairs(list) do if v == id then return true end end
	return false
end

local function pushFresh(s, z)
	s.freshBy = s.t + patrol.FRESH_IN
	if not isIn(s.fresh, z.id) then s.fresh[#s.fresh + 1] = z.id end
end

-- the zone's rule for finished buildings starts now (nil when the time
-- cannot be read: the next update that can gives it one); new: its towns
-- are taken new
local function stamp(s, z, now, new)
	z.since = now
	if new then z.recollect = true end
	pushFresh(s, z)
end

-- a zone without a time (a save from before there was one, or made while
-- the time could not be read): all get the same
local function stampAll(s, now)
	for _, z in ipairs(s.zones) do
		if not geom.finite(z.since) then stamp(s, z, now, true) end
		if type(z.towns) ~= "table" then z.towns = {} end
	end
end

-- The buildings begun since targets' times in their circles, finished ones
-- too, that the zones of list say go: on the list before the times move on
-- or another zone covers them, after which nothing would tell them from
-- the buildings that were there before.
local function saveLate(s, w, targets, list, now)
	if type(now) ~= "number" or not (w.scanBuilt and w.inCircle) then return end
	local from = nil
	for _, z in ipairs(targets) do
		if geom.finite(z.since) and (from == nil or z.since < from) then from = z.since end
	end
	if from == nil then return end
	local stop = timer(w)
	local seen, was = {}, nil
	local function take()
		if not was then
			local boxes = {}
			for _, o in ipairs(targets) do boxes[#boxes + 1] = zones.boxOfZone(o) end
			was = asTheyAre(list, boxes)
		end
		return was
	end
	for _, z in ipairs(targets) do
		local c = zones.circleOfZone(z, 0)
		local ids = {}
		for _, e in ipairs(c and w.inCircle(c.x, c.y, c.r, "TOWN_BUILDING") or {}) do
			if not seen[e] then seen[e] = true; ids[#ids + 1] = e end
		end
		if #ids > 0 then
			for _, h in ipairs(w.scanBuilt(ids, from, now).hits) do
				local b = w.readBuilding(h[1], now)
				if b then consider(s, b, list) else putUnread(s, h[1], h[2], take) end
			end
		end
	end
	patrol.addMs(s, "late", stop())
end

-- the zones other than z whose box meets one of boxes
local function overlapping(list, z, boxes)
	local out = {}
	for _, o in ipairs(list) do
		if o ~= z then
			local b = zones.boxOfZone(o)
			for _, q in ipairs(boxes) do
				if zones.boxesMeet(b, q) then out[#out + 1] = o; break end
			end
		end
	end
	return out
end

-- Before zone z takes the polygons polys, or goes (polys nil): what is late
-- is saved with the zones as they are, and what is on the list beside them
-- is taken off, or it would pass for z's when z is moved over it. Returns
-- the other zones it meets, for patrol.changed.
function patrol.changing(s, w, z, polys, now)
	tables(s)
	recheck(s, w, now)
	local boxes = { zones.boxOfZone(z) }
	if polys then boxes[#boxes + 1] = zones.boxOfPolys(polys) end
	local others = overlapping(s.zones, z, boxes)
	local targets = { z }
	for _, o in ipairs(others) do targets[#targets + 1] = o end
	saveLate(s, w, targets, s.zones, now)
	return others
end

-- After it: the list is judged again, then z (nil when it is gone) and the
-- others it met hold from now on, so a building that was right under the
-- shape before is not taken for one begun against them; what is being built
-- is looked at once.
function patrol.changed(s, w, z, others, now)
	tables(s)
	recheck(s, w, now)
	if z then stamp(s, z, now, true) end
	for _, o in ipairs(others) do stamp(s, o, now) end
end

-- After zones were added behind the first count: they hold from now on, and
-- what is late under a zone they cover is saved, judged without them.
function patrol.added(s, w, count, now)
	tables(s)
	local before, boxes = {}, {}
	for i, z in ipairs(s.zones) do
		if i <= count then
			before[i] = z
		else
			stamp(s, z, now, true)
			z.towns = {}
			boxes[#boxes + 1] = zones.boxOfZone(z)
		end
	end
	local covered = overlapping(before, nil, boxes)
	if #covered > 0 then saveLate(s, w, covered, before, now) end
	recheck(s, w, now)
end

-- the towns with a building in or near z. Returns why it failed, if so.
local function collectTowns(s, w, z, now)
	local c = zones.circleOfZone(z, patrol.COLLECT_MARGIN)
	if not c then z.recollect = nil; return nil end
	local set, n, known = w.townsIn(c.x, c.y, c.r)
	if type(set) ~= "table" then return "no_town" end
	if n > 0 and known == 0 then return "no_town" end
	if z.recollect or type(z.towns) ~= "table" then
		z.towns, z.recollect = {}, nil
	end
	-- only added to otherwise: a town may have no building there for a while
	local late = false
	for k in pairs(set) do
		local t = s.towns[k]
		if not z.towns[k] and type(t) == "table" and geom.finite(t.seen) and geom.finite(z.since) and z.since < t.seen then
			late = true
		end
		z.towns[k] = true
	end
	-- a town looked at for another zone so far: what was begun in this one
	-- before that look is looked for here, once, as the town's next looks do
	-- not go back to it (the zone only: the whole town is far more to read)
	if late then saveLate(s, w, { z }, s.zones, now) end
	return nil
end

-- the zones touched lately, a share each update: what is being built in
-- them, and their towns
local function lookFresh(s, w, dt, now)
	if #s.fresh == 0 then return nil end
	local left = math.max((tonumber(s.freshBy) or 0) - s.t, dt)
	local n = math.max(patrol.FRESH_MIN, math.ceil(#s.fresh * dt / left))
	while n > 0 and #s.fresh > 0 do
		local z = zones.find(s, s.fresh[1])
		local c = z and zones.circleOfZone(z, 0)
		if c then
			n = n - 1
			local why = collectTowns(s, w, z, now)
			-- stays first in the queue for when the towns can be read
			if why then return why end
			local list, _, info = w.readSites(c.x, c.y, c.r, now)
			for _, b in ipairs(list) do consider(s, b) end
			for _, e in ipairs(type(info) == "table" and info.unread or {}) do
				local built, gone = w.builtAt(e)
				if gone == nil then
					putUnread(s, e, built, function() return asTheyAre(s.zones, { zones.boxOfZone(z) }) end, true)
				end
			end
		end
		table.remove(s.fresh, 1)
	end
	return nil
end

-- one zone's towns collected again, the next one each time
local function collectNext(s, w, now)
	if s.t < (tonumber(s.nextCollect) or 0) then return nil end
	s.nextCollect = s.t + patrol.COLLECT_EVERY
	local after = tonumber(s.collected) or 0
	local z = nil
	for _, o in ipairs(s.zones) do
		if (tonumber(o.id) or 0) > after then z = o; break end
	end
	z = z or s.zones[1]
	s.collected = z.id
	return collectTowns(s, w, z, now)
end

------------------------------------------------------------------------
-- the towns
------------------------------------------------------------------------

-- the next look after now: LAG after the town's turn (shift: the test
-- event's, to put the looks off the turn)
local function nextLook(s, t, now)
	if type(t.phase) ~= "number" then return now + patrol.CYCLE end
	local wait = (t.phase + patrol.LAG + (tonumber(s.watchShift) or 0) - now) % patrol.CYCLE
	if wait <= 0 then wait = patrol.CYCLE end
	return now + wait
end

-- s.towns made the zones' towns; the time from which a town not looked at
-- yet is read: that of its oldest zone
local function syncTowns(s, now)
	local from = {}
	for _, z in ipairs(s.zones) do
		for k in pairs(type(z.towns) == "table" and z.towns or {}) do
			local since = geom.finite(z.since) and z.since or now
			if from[k] == nil or since < from[k] then from[k] = since end
		end
	end
	for k, t in pairs(s.towns) do
		if from[k] == nil or type(t) ~= "table" then s.towns[k] = nil end
	end
	for k in pairs(from) do
		local t = s.towns[k]
		if t == nil then t = {}; s.towns[k] = t end
		-- a time ahead is not this game's
		if not geom.finite(t.seen) or t.seen > now then t.seen = nil end
		if not geom.finite(t.next) or t.next > now + 2 * patrol.CYCLE then t.next = now end
	end
	return from
end

-- the towns whose turn has gone by, all with one taking of the list
local function lookTowns(s, w, now, stat)
	if s.t < (tonumber(s.nextTowns) or 0) then return nil end
	s.nextTowns = s.t + patrol.TOWN_EVERY
	local from = syncTowns(s, now)
	local due = {}
	for _, k in ipairs(sortedKeys(s.towns)) do
		if s.towns[k].next <= now then due[#due + 1] = k end
	end
	if #due == 0 then return nil end
	local stop = timer(w)
	local map, count = w.townMap()
	patrol.addMs(s, "map", stop())
	if type(map) ~= "table" or count == 0 then return "no_map" end
	stop = timer(w)
	local failed = nil
	for _, k in ipairs(due) do
		local t = s.towns[k]
		local r = { n = 0, read = 0, hits = {} }
		if map[k] ~= nil then
			r = w.scanBuilt(map[k], t.seen and t.seen - patrol.BACK or from[k], now)
		end
		if r.n == nil or (r.n > 0 and r.read == 0) then
			-- its seen and next stay: read from there when it can be again
			failed = "no_built"
		else
			for _, h in ipairs(r.hits) do
				if s.pending[zones.sendKey(h[1], h[2])] == nil then
					local b = w.readBuilding(h[1], now)
					-- not read: no zone's time has moved since, so it can be
					-- judged by them as they are when it is read
					if b then consider(s, b) else put(s, h[1], h[2]) end
				end
			end
			if r.newest then t.phase = r.newest % patrol.CYCLE end
			t.seen, t.next = now, nextLook(s, t, now)
			stat.towns, stat.buildings = stat.towns + 1, stat.buildings + r.n
			stat.begun = stat.begun + #r.hits
		end
	end
	local ms = stop()
	stat.t, stat.ms = s.t, ms
	patrol.addMs(s, "towns", ms)
	return failed
end

-- puts every town's next look where its turn (and the shift) has it
function patrol.reschedule(s, now)
	if type(s.towns) ~= "table" or type(now) ~= "number" then return end
	for _, t in pairs(s.towns) do
		if type(t) == "table" then t.next = nextLook(s, t, now) end
	end
end

------------------------------------------------------------------------
-- one update
------------------------------------------------------------------------

-- why the towns cannot be used now, or nil when they were
local function byTowns(s, w, dt, now)
	if type(now) ~= "number" then return "no_time" end
	if not (w.townMap and w.scanBuilt and w.townsIn and w.builtAt and w.readBuilding) then return "no_map" end
	if patrol.mode(s) ~= "town" then
		-- not all the zones that came meanwhile in one update
		s.freshBy = s.t + patrol.FRESH_IN
		s.watchRun = { mode = "town" }
	end
	local stop = timer(w)
	local had = #s.fresh
	local why = lookFresh(s, w, dt, now)
	if had > 0 then patrol.addMs(s, "fresh", stop()) end
	if why then return why end
	local due = s.t >= (tonumber(s.nextCollect) or 0)
	stop = timer(w)
	why = collectNext(s, w, now)
	if due then patrol.addMs(s, "collect", stop()) end
	if why then return why end
	local stat = { towns = 0, buildings = 0, begun = 0 }
	why = lookTowns(s, w, now, stat)
	if stat.t then s.townStat = stat end
	return why
end

local function tick(s, dt, w, now, env)
	tables(s)
	if type(now) == "number" then stampAll(s, now) end
	local run = s.watchRun
	local circle = s.watchMode == "circle"
	local why = circle and "chosen" or nil
	if not circle and run.mode == "circle" and s.watchMode ~= "town" and s.t < (tonumber(run.retry) or 0) then
		circle, why = true, run.why
	end
	if not circle then
		why = byTowns(s, w, dt, now)
		if why and s.watchMode ~= "town" then
			circle = true
			s.watchRun = { mode = "circle", why = why, retry = s.t + patrol.RETRY }
		elseif why then
			s.watchRun.why = why
		elseif s.townStat and s.townStat.t == s.t then
			-- chosen for a test, and read again: no longer true
			s.watchRun.why = nil
		end
	elseif run.mode ~= "circle" or run.why ~= why then
		-- chosen: no retry, so the towns are back as soon as it is taken off
		s.watchRun = { mode = "circle", why = why }
	end
	if s.t < (tonumber(s.nextWatch) or 0) then return 0 end
	s.nextWatch = s.t + env.interval
	local stop = timer(w)
	local n = drain(s, w, now, env)
	patrol.addMs(s, "list", stop())
	if circle then n = n + env.circles(env.max - n) end
	return n
end

-- The watch of one update with dt > 0 and at least one zone. env: max
-- (removals a second), interval (seconds between two sendings), resend
-- (seconds before one is sent again), send(b, why, at), circles(max) (the
-- watch zone by zone, as it was before, used while the game time or the
-- towns cannot be read). Returns how many removals were tried.
function patrol.tick(s, dt, w, now, env)
	local stop = timer(w)
	local n = tick(s, dt, w, now, env)
	patrol.addMs(s, "watch", stop())
	return n
end

-- no zone left: nothing remembered is of use
function patrol.clear(s)
	local had = false
	for _, k in ipairs({ "towns", "pending", "fresh" }) do
		if type(s[k]) ~= "table" or next(s[k]) ~= nil then s[k] = {}; had = true end
	end
	return had
end

return patrol
