-- Turn the zones of Town Zoning (TZ) and Smart Zoning (SZ) into this
-- mod's zones (the migration dialog shows
-- offer's counts and sends offer's zones). Pure Lua. Only the shape of
-- their saved state is used: TZ
-- {version, zones = {{id, code, points = {{x, y}...}, replace, exclusive}}},
-- SZ {v, zones = {{id, kind = poly|strip, p = "x,y;...", w, code, lvl, rep}}}.
local geom = require "hummer_easy_zoning::/easy_zoning/geom.lua"

local migrate = {}

local USE = { R = true, C = true, I = true }
-- The bounds of what one migrate event may carry, kept here only
-- (game.MIGRATE_POINTS and game.MIGRATE_MAX are these): the points of one
-- zone (TZ draws 4 to 16) and the zones of one event (TZ had 30 in the
-- largest save measured). What is over counts as lost in the offer, so the
-- dialog's count is what moves.
migrate.MAX_POINTS = 64
migrate.MAX_ZONES = 500

local function result(version)
	return { zones = {}, skipped = {}, moved = 0, version = version }
end

local function readPoints(points)
	if type(points) ~= "table" then return nil, "bad_points" end
	local poly = {}
	for _, p in ipairs(points) do
		-- stop at the first point over: a huge list is not walked to the end
		if #poly >= migrate.MAX_POINTS then return nil, "too_many_points" end
		if type(p) ~= "table" then return nil, "bad_points" end
		local x, y = p[1] or p.x, p[2] or p.y
		if not geom.finite(x) or not geom.finite(y) then return nil, "bad_points" end
		poly[#poly + 1] = { x, y }
	end
	if #poly < 3 then return nil, "too_few_points" end
	return poly
end

-- SZ keeps the points as "x,y;x,y;"
local function unpackPoints(p)
	if type(p) ~= "string" then return nil, "bad_points" end
	local pts = {}
	for piece in p:gmatch("[^;]+") do
		local xs, ys = piece:match("^%s*([^,]+),([^,]+)%s*$")
		local x, y = tonumber(xs), tonumber(ys)
		if not geom.finite(x) or not geom.finite(y) then return nil, "bad_points" end
		pts[#pts + 1] = { x, y }
	end
	return readPoints(pts)
end

-- N stays an N zone; R/C/I become an auto zone of one parcel with that
-- use (the old zone has no junction or radius to split again)
local function zoneOf(code, poly, src)
	if code == "N" then return { kind = "N", poly = poly, src = src } end
	return { kind = "auto", parcels = { { poly = poly, use = code } }, src = src }
end

local function add(m, z, lost)
	if next(lost) then z.lost = lost end
	m.zones[#m.zones + 1] = z
	m.moved = m.moved + 1
end

local function skip(m, id, why)
	m.skipped[#m.skipped + 1] = { id = id, why = why }
end

function migrate.fromTZ(state)
	if type(state) ~= "table" then
		local m = result(nil)
		m.why = "no_state"
		return m
	end
	local m = result(state.version)
	if type(state.zones) ~= "table" then return m end
	for _, z in ipairs(state.zones) do
		if type(z) ~= "table" then
			skip(m, nil, "bad_zone")
		elseif not (USE[z.code] or z.code == "N") then
			skip(m, z.id, "bad_code")
		else
			local poly, why = readPoints(z.points)
			if not poly then
				skip(m, z.id, why)
			else
				-- replace/exclusive have no match here: noted as lost
				local lost = {}
				if z.replace then lost.replace = true end
				if z.exclusive then lost.exclusive = true end
				add(m, zoneOf(z.code, poly, { mod = "tz", id = z.id }), lost)
			end
		end
	end
	return m
end

function migrate.fromSZ(state)
	if type(state) ~= "table" then
		local m = result(nil)
		m.why = "no_state"
		return m
	end
	local m = result(state.v)
	if type(state.zones) ~= "table" then return m end
	for _, z in ipairs(state.zones) do
		if type(z) ~= "table" then
			skip(m, nil, "bad_zone")
		elseif z.kind == "strip" then
			-- a line with a width: not a zone shape of this mod (counted only)
			skip(m, z.id, "strip")
		elseif z.code == "P" then
			skip(m, z.id, "protect")
		elseif not (USE[z.code] or z.code == "N") then
			skip(m, z.id, "bad_code")
		else
			local poly, why = unpackPoints(z.p)
			if not poly then
				skip(m, z.id, why)
			else
				local lost = {}
				if type(z.lvl) == "number" and z.lvl ~= 0 then lost.lvl = z.lvl end
				if z.rep then lost.rep = true end
				add(m, zoneOf(z.code, poly, { mod = "sz", id = z.id }), lost)
			end
		end
	end
	return m
end

-- the sources in the order the dialog lists them and the zones are added
-- (where two overlap both uses may stay, judge.locate, so the order only
-- says which is drawn on top)
migrate.SOURCES = {
	{ mod = "tz", name = "Town Zoning", read = migrate.fromTZ },
	{ mod = "sz", name = "Smart Zoning", read = migrate.fromSZ },
}

-- the number of zones a state lists (anything in the list counts, a broken
-- entry too: the dialog says how many the player had)
local function found(state)
	if type(state) ~= "table" or type(state.zones) ~= "table" then return 0 end
	local n = 0
	for _ in ipairs(state.zones) do n = n + 1 end
	return n
end

-- one zone as the migrate event carries it: { kind, poly, use (auto),
-- src }; the lost notes stay out (the dialog counts them, the event need
-- not carry them)
local function eventZone(z)
	if z.kind == "N" then return { kind = "N", poly = z.poly, src = z.src } end
	local p = z.parcels[1]
	return { kind = "auto", poly = p.poly, use = p.use, src = z.src }
end

-- What the dialog offers: { sources = { { mod, name, found, moved, lost,
-- why = { [why] = n } } }, zones = { the event's zones, TZ's first } }, or
-- nil when there is nothing to add (no source has a zone that can be
-- moved: the dialog would ask to add nothing). A source with no zone at
-- all has no row. lost = found - moved: strips, protections and broken
-- zones alike (the dialog says "strips, Historic Preservation and the like").
function migrate.offer(tzState, szState)
	local states = { tz = tzState, sz = szState }
	local out = { sources = {}, zones = {} }
	local moved = 0
	for _, src in ipairs(migrate.SOURCES) do
		local state = states[src.mod]
		local n = found(state)
		if n > 0 then
			local m = src.read(state)
			local why = {}
			for _, sk in ipairs(m.skipped) do why[sk.why] = (why[sk.why] or 0) + 1 end
			-- the event takes MAX_ZONES at most (game.migrate refuses the
			-- rest): the zones over are lost here, TZ's first as they are added
			local took = 0
			for _, z in ipairs(m.zones) do
				if #out.zones >= migrate.MAX_ZONES then
					why.too_many_zones = (why.too_many_zones or 0) + 1
				else
					out.zones[#out.zones + 1] = eventZone(z)
					took = took + 1
				end
			end
			out.sources[#out.sources + 1] = { mod = src.mod, name = src.name, found = n, moved = took,
				lost = n - took, why = why }
			moved = moved + took
		end
	end
	if moved == 0 then return nil end
	return out
end

-- the translated text of key through T, or the key itself (a missing
-- translation shows its key rather than nothing)
local function tr(T, key)
	if type(T) ~= "function" then return key end
	local ok, t = pcall(T, key)
	if ok and type(t) == "string" and t ~= "" then return t end
	return key
end

local function fill(text, vals)
	return (text:gsub("{(%w+)}", function(k)
		local v = vals[k]
		if v == nil then return nil end
		return tostring(v)
	end))
end

-- The dialog's text out of an offer, with T(key) -> the translation:
-- per source one line (EZ_MIG_LINE, then EZ_MIG_LOST on its own line when
-- some cannot be moved), then EZ_MIG_ASK and EZ_MIG_NOTE, joined by line
-- breaks. One source with nothing lost reads as the text the dialog was
-- designed with. Returns the text and the lines as { { mod, n, k } } (the
-- probe's ui view).
function migrate.text(offer, T)
	if type(offer) ~= "table" or type(offer.sources) ~= "table" then return nil, {} end
	local parts, lines, names = {}, {}, {}
	for _, src in ipairs(offer.sources) do
		parts[#parts + 1] = fill(tr(T, "EZ_MIG_LINE"), { mod = src.name, n = src.found })
		if (src.lost or 0) > 0 then parts[#parts + 1] = fill(tr(T, "EZ_MIG_LOST"), { k = src.lost }) end
		lines[#lines + 1] = { mod = src.mod, n = src.found, k = src.lost }
		names[#names + 1] = src.name
	end
	local mods = names[1] or ""
	if #names == 2 then mods = fill(tr(T, "EZ_MIG_MODS2"), { a = names[1], b = names[2] }) end
	parts[#parts + 1] = tr(T, "EZ_MIG_ASK")
	parts[#parts + 1] = fill(tr(T, "EZ_MIG_NOTE"), { mods = mods })
	return table.concat(parts, "\n"), lines
end

return migrate
