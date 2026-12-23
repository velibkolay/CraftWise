-- Price history per auction house (issue #26, phase 1): recorder, storage, house detection, pruning.
-- Only prices this account saw in game. Phase 2 reads it for profit (Prices.lua) and the tooltips.
--
-- Why CraftWise records by itself: Auctionator keeps one bucket per realm, so a Booty Bay scan
-- overwrites the prices of the faction house (evidence on #26).
--
-- CraftWiseMarketDB (account-wide, its own SavedVariables so market size never touches CraftWiseDB):
--   v, houses[houseKey], scans[houseKey] (last 30), cutSamples, prunedAt, scope = { items, skillLines }
--   ownScan = { requested, list, house, last }: the account-wide state of our own full scan (#6): when it was
--   last asked for, when any full list last arrived (the server's limit is the account's, whoever scans), and
--   what the last finished one cost; see the Own scan section
--   syncScans[houseKey] (last 30) and sync = { written, machine, at, ... }: what the other machine's file
--   (CraftWise_Sync, #241) added; see the Sync section
--   connected[realm][otherRealm] = firstSeenTime (#366): realms a linked character answered from (Link.lua), both
--   directions; the only evidence the site and the companion group connected realms by
--   items[itemKey][houseKey] = entry, where itemKey is the itemID or "itemID:suffixID"
--   entry = {
--     last = { t, min, qty, listings, off },            latest observation (browse has no listings);
--                                                        off: a later full scan didn't list it (#90)
--     raw  = { { t, total, listings, tiers, m }, ... }, 48 h; tiers = { p1, q1, ... } first 8 prices
--     days = { [dayNumber] = { lo, typ, hi, qtyMax, listMax, n, gone } },  30 days
--   }
-- raw.m: median unit price of the point's cheapest 15%, from all rows. Only on points whose stored
-- tiers don't hold all their units, because that median can lie beyond the 8th tier (Veli, #26).
--
-- On disk an entry is one compact string (see Encode): as plain tables the expected load is about
-- 30 MB, as strings under 5 MB (measured on #26, tested in market_spec). Entries become tables when
-- first used and strings again on prune and logout, so a saved file can hold both.
--
-- Every item of a full scan or a browse list is stored (#90): items in the scope get the history
-- above, items outside it only `last` (on disk "t,min,qty,listings[,off]||", no raw, no days).
--
-- auctionator = { source, house = "unknown", label, items = { [itemID] = "t,copper,age" } } (#90):
-- Auctionator's price for items CraftWise has no price for at the profit house, read through its
-- public API. Auctionator mixes houses (evidence on #26), so it is kept apart and never read back
-- into items[]. t = when CraftWise read it, age = days since Auctionator saw it (its API).
-- names = { [itemID] = name } for the items above, from the client, so the saved file can be read
-- without the game (#90). Not part of any record; rebuilt from the client's cache at logout.
-- itemInfo = { [itemID] = "q,i,c,s,t,p" } for the same items (#92): quality, icon file ID, class and
-- subclass ID as the client returns them, t = when read, p = what a vendor pays for one unit
-- (C_Item.GetItemInfo's sellPrice, #120; 0 = vendors don't buy it); base 36, an unknown field empty.
-- The name stays in names (one name store). Read again after INFO_REFRESH; dropped with the records.
-- Format 2 (itemInfoV = 2, #120); a format 1 string "q,i,c,s,t" has no p and is read again soon.
-- classNames = { [classID] = name }, subclassNames = { [classID] = { [subclassID] = name } } (#120): the
-- client's own (localized) names of the item classes and subclasses in itemInfo, read once a session.
--
-- Never stored: seller names, bids, per-auction rows beyond the tiers.
local _, ns = ...

local M = {}
ns.Market = M

local MAX_TIERS = 8
local RAW_SECONDS = 48 * 3600
local DAY_SECONDS = 86400
local KEEP_DAYS = 30
local TYPICAL_DAYS = 3 -- the typical price is the median of the last 3 days (#394)
local WINDOW_DAYS = 7 -- the low/high range, units gone and the day series keep a week
local MIN_HISTORY_DAYS = 2
local CHEAPEST_SHARE = 0.15
local DEDUPE_SECONDS = 60 -- the same result set fires several events; identical data later is a new point
local SCANS_KEPT = 30
local ROWS_PER_FRAME = 500 -- Auctionator's full scan reads 250 rows with a link lookup per step
-- Decoding, updating and packing an entry costs 0.2 ms (expected) to 0.5 ms (full) on Lua 5.1.
-- An entry with `last` only is a short string written or checked without decoding: it counts as
-- 1/LIGHT_SHARE of a full entry in a frame's budget (#90).
local COMMIT_PER_FRAME = 40
local PRUNE_PER_FRAME = 20
local LIGHT_SHARE = 25
-- Time, not counts, decides how much a frame does during a full scan (#6): a frame of the scan stops after
-- this many milliseconds of work (checked every SLICE_CHECK steps), the unit budgets above stay as a cap.
M.SLICE_MS = 6
local SLICE_CHECK = 4
local AUCTIONATOR_PER_FRAME = 200
local AUCTIONATOR_REFRESH = 3600 -- an unchanged Auctionator price is written again at most hourly
local AUCTIONATOR_LOGIN_DELAY = 5 -- Auctionator sets up its price database during login
local PRUNE_ALL_SECONDS = 3600 -- packed entries are revisited this often; entries in use on every prune
local SEARCH_SETTLE_SECONDS = 0.3
-- Item data for the rows whose link the client couldn't give yet (#286), loaded in batches while the list is
-- kept: at most LOAD_WINDOW requests wait for an answer at a time, the rows are looked at again item by item
-- as the data arrives, every LOAD_TICK seconds. Nobody has measured how fast Forever answers, so the limits are
-- placeholders: the scan gives up when nothing new arrived for LOAD_STALL_SECONDS, or after LOAD_MAX_SECONDS.
M.LOAD_WINDOW = 300
M.LOAD_TICK = 0.2
M.LOAD_STALL_SECONDS = 20
M.LOAD_MAX_SECONDS = 180
local LOAD_REREQUEST_SECONDS = 10 -- an item still missing after this long is asked for again
local LOAD_LINK_TRIES = 3 -- an item the client has but whose link is still nil is given up after this many looks
local INFO_PER_FRAME = 500 -- item info (#92): items checked per frame
local INFO_LOAD_BATCH = 100 -- load requests per batch, as the sell prices of #83
local INFO_LOAD_SECONDS = 0.2
local INFO_REFRESH = 30 * 86400 -- stored item info is read from the client again after this

M.TOO_LITTLE_HISTORY = "too little history"
M.NO_DATA = "no price data"

-- Neutral goblin houses by zone or subzone text. Auctioneers only stand in these towns, so the parent
-- zone is enough when the subzone is a building name. Text is English, so other client languages
-- record nothing rather than file a neutral house under the faction house. Map IDs would avoid that
-- but can't be verified outside the game; see docs/ingame-checks.md.
local NEUTRAL_ZONES = {
	["Booty Bay"] = "BootyBay",
	["Stranglethorn Vale"] = "BootyBay",
	["The Cape of Stranglethorn"] = "BootyBay",
	["Gadgetzan"] = "Gadgetzan",
	["Tanaris"] = "Gadgetzan",
	["Everlook"] = "Everlook",
	["Winterspring"] = "Everlook",
}
local NEUTRAL_LABELS = { BootyBay = "Booty Bay", Gadgetzan = "Gadgetzan", Everlook = "Everlook" }

local db -- CraftWiseMarketDB, set on DB_READY

local function DayNumber(t)
	return math.floor(t / DAY_SECONDS)
end

----------------------------------------------------------------------------------------------------
-- Maths (pure)
----------------------------------------------------------------------------------------------------

-- Quantity-weighted median of the cheapest 15% of `total` units: the price of the unit at 7.5%.
-- tiers = { p1, q1, ... } ascending. nil when the tiers don't reach that far.
function M.CheapestMedian(tiers, total)
	local target = (total or 0) * CHEAPEST_SHARE / 2
	if target <= 0 then
		return nil
	end
	local seen = 0
	for i = 1, #tiers, 2 do
		seen = seen + tiers[i + 1]
		if seen >= target then
			return tiers[i]
		end
	end
	return nil
end

local function StoredUnits(tiers)
	local units = 0
	for i = 2, #tiers, 2 do
		units = units + tiers[i]
	end
	return units
end

-- rows: [unit price] = quantity. Builds what a raw point stores.
function M.BuildObservation(prices, listings, reportedTotal)
	local sorted = {}
	for price in pairs(prices) do
		sorted[#sorted + 1] = price
	end
	table.sort(sorted)
	local all, seen = {}, 0
	for _, price in ipairs(sorted) do
		all[#all + 1] = price
		all[#all + 1] = prices[price]
		seen = seen + prices[price]
	end
	local total = math.max(reportedTotal or 0, seen)
	local tiers = {}
	for i = 1, math.min(#all, MAX_TIERS * 2) do
		tiers[i] = all[i]
	end
	local m
	if StoredUnits(tiers) < total then
		m = M.CheapestMedian(all, total)
	end
	return { tiers = tiers, total = total, listings = listings, m = m }
end

local function WeightedMedian(values)
	table.sort(values, function(a, b)
		return a.value < b.value
	end)
	local weight, seen = 0, 0
	for _, v in ipairs(values) do
		weight = weight + v.weight
	end
	for _, v in ipairs(values) do
		seen = seen + v.weight
		if seen >= weight / 2 then
			return v.value
		end
	end
end

-- typ of one day: quantity-weighted median of the cheapest 15% of the units in its observations.
-- From the pooled tiers when they reach far enough; a point cut off at 8 tiers can hide cheaper units
-- only above its last stored price. Otherwise from each point's own median (m), weighted by its units.
function M.DayTypical(points)
	local pooled, total, ceiling = {}, 0, nil
	for _, p in ipairs(points) do
		total = total + p.total
		for i = 1, #p.tiers, 2 do
			pooled[#pooled + 1] = { price = p.tiers[i], qty = p.tiers[i + 1] }
		end
		if StoredUnits(p.tiers) < p.total then
			local top = p.tiers[#p.tiers - 1]
			if top and (not ceiling or top < ceiling) then
				ceiling = top
			end
		end
	end
	if total <= 0 then
		return nil
	end
	table.sort(pooled, function(a, b)
		return a.price < b.price
	end)
	local target, seen = total * CHEAPEST_SHARE / 2, 0
	for _, tier in ipairs(pooled) do
		seen = seen + tier.qty
		if seen >= target then
			if not ceiling or tier.price <= ceiling then
				return tier.price
			end
			break
		end
	end
	local values = {}
	for _, p in ipairs(points) do
		local value = p.m or M.CheapestMedian(p.tiers, p.total)
		if value and p.total > 0 then
			values[#values + 1] = { value = value, weight = p.total }
		end
	end
	return WeightedMedian(values)
end

-- Median of the `typ` values in the last 3 days (TYPICAL_DAYS), rounded down, and how many days there were.
local function MedianOfDays(days, today)
	local list = {}
	for day = today - TYPICAL_DAYS + 1, today do
		local d = days[day]
		if d and d.typ then
			list[#list + 1] = d.typ
		end
	end
	local n = #list
	if n == 0 then
		return nil, 0
	end
	table.sort(list)
	if n % 2 == 1 then
		return list[(n + 1) / 2], n
	end
	return math.floor((list[n / 2] + list[n / 2 + 1]) / 2), n
end

-- Units listed in `prev` at prices up to `limit` that are missing from `cur`. They sold or expired, so
-- the UI calls them "disappeared", never sales. Prices beyond cur's stored tiers are unknown, not gone.
function M.GoneUnits(prev, cur, limit)
	if not limit then
		return 0
	end
	local cover = math.huge
	if StoredUnits(cur.tiers) < cur.total then
		cover = cur.tiers[#cur.tiers - 1] or 0
	end
	local now = {}
	for i = 1, #cur.tiers, 2 do
		now[cur.tiers[i]] = cur.tiers[i + 1]
	end
	local gone = 0
	for i = 1, #prev.tiers, 2 do
		local price, qty = prev.tiers[i], prev.tiers[i + 1]
		if price <= limit and price <= cover then
			gone = gone + math.max(0, qty - (now[price] or 0))
		end
	end
	return gone
end

local function SameMarket(a, b)
	if a.total ~= b.total or #a.tiers ~= #b.tiers then
		return false
	end
	for i = 1, #a.tiers do
		if a.tiers[i] ~= b.tiers[i] then
			return false
		end
	end
	return true
end

-- Adds one observation to an entry. false when it repeats the point just stored.
function M.ApplyObservation(entry, obs, now)
	local prev = entry.raw[#entry.raw]
	if prev and now - prev.t < DEDUPE_SECONDS and SameMarket(prev, obs) then
		return false
	end
	if prev then
		local limit = MedianOfDays(entry.days, DayNumber(now))
			or prev.m
			or M.CheapestMedian(prev.tiers, prev.total)
		local gone = M.GoneUnits(prev, obs, limit)
		if gone > 0 then
			local day = DayNumber(now)
			entry.days[day] = entry.days[day] or {}
			entry.days[day].gone = (entry.days[day].gone or 0) + gone
		end
	end
	entry.raw[#entry.raw + 1] = { t = now, total = obs.total, listings = obs.listings, tiers = obs.tiers, m = obs.m }
	if obs.tiers[1] then
		entry.last = { t = now, min = obs.tiers[1], qty = obs.total, listings = obs.listings }
	end
	return true
end

-- Raw points into daily aggregates, then retention. Returns false when nothing is left to keep.
-- A day whose oldest points were already dropped keeps the aggregate it got before that (n tells).
function M.AggregateEntry(entry, now)
	local byDay = {}
	for _, point in ipairs(entry.raw) do
		local day = DayNumber(point.t)
		byDay[day] = byDay[day] or {}
		table.insert(byDay[day], point)
	end
	for day, points in pairs(byDay) do
		local d = entry.days[day] or {}
		if (d.n or 0) <= #points then
			local lo, hi, qtyMax, listMax
			for _, p in ipairs(points) do
				for i = 1, #p.tiers, 2 do
					local price = p.tiers[i]
					lo = (not lo or price < lo) and price or lo
					hi = (not hi or price > hi) and price or hi
				end
				qtyMax = math.max(qtyMax or 0, p.total)
				listMax = math.max(listMax or 0, p.listings or 0)
			end
			d.lo, d.hi, d.qtyMax, d.listMax, d.n = lo, hi, qtyMax, listMax, #points
			d.typ = M.DayTypical(points)
			entry.days[day] = d
		end
	end

	local kept, cutoff = {}, now - RAW_SECONDS
	for _, point in ipairs(entry.raw) do
		if point.t >= cutoff then
			kept[#kept + 1] = point
		end
	end
	entry.raw = kept

	local oldest = DayNumber(now) - KEEP_DAYS
	for day in pairs(entry.days) do
		if day < oldest then
			entry.days[day] = nil
		end
	end
	local recent = entry.last and now - entry.last.t <= KEEP_DAYS * DAY_SECONDS
	return recent or #entry.raw > 0 or next(entry.days) ~= nil
end

----------------------------------------------------------------------------------------------------
-- Compact storage (pure): "last|raw|days", numbers in base 36, deltas where neighbours are close.
--   last = t,min,qty,listings
--   raw  = points joined by ";", point = dt,total,listings,m,dp1,q1,dp2,q2...
--   days = days joined by ";", day = dDay,lo,dTyp,dHi,qtyMax,listMax,n,gone
-- Empty field = nil. Deltas are zigzag coded, so a clock step back can't produce a negative number.
----------------------------------------------------------------------------------------------------

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"

local function Base36(n)
	if not n then
		return ""
	end
	n = math.floor(n)
	if n <= 0 then
		return "0"
	end
	local out = ""
	while n > 0 do
		local r = n % 36
		out = DIGITS:sub(r + 1, r + 1) .. out
		n = (n - r) / 36
	end
	return out
end

local function Zig(n)
	return n >= 0 and n * 2 or -n * 2 - 1
end

local function Unzig(z)
	return z % 2 == 0 and z / 2 or -(z + 1) / 2
end

local function Num(s)
	if not s or s == "" then
		return nil
	end
	return tonumber(s, 36)
end

local function Split(s, sep)
	local out, pos = {}, 1
	while true do
		local at = s:find(sep, pos, true)
		if not at then
			out[#out + 1] = s:sub(pos)
			return out
		end
		out[#out + 1] = s:sub(pos, at - 1)
		pos = at + 1
	end
end

function M.EncodeEntry(entry)
	local last = ""
	if entry.last then
		local l = entry.last
		last = Base36(l.t) .. "," .. Base36(l.min) .. "," .. Base36(l.qty) .. "," .. Base36(l.listings)
		if l.off then
			last = last .. "," .. Base36(l.off)
		end
	end

	local points, prevT = {}, 0
	for _, p in ipairs(entry.raw or {}) do
		local f = { Base36(Zig(p.t - prevT)), Base36(p.total), Base36(p.listings), Base36(p.m) }
		prevT = p.t
		local prevPrice = 0
		for i = 1, #p.tiers, 2 do
			f[#f + 1] = Base36(Zig(p.tiers[i] - prevPrice))
			f[#f + 1] = Base36(p.tiers[i + 1])
			prevPrice = p.tiers[i]
		end
		points[#points + 1] = table.concat(f, ",")
	end

	local dayNumbers = {}
	for day in pairs(entry.days or {}) do
		dayNumbers[#dayNumbers + 1] = day
	end
	table.sort(dayNumbers)
	local days, prevDay = {}, 0
	for _, day in ipairs(dayNumbers) do
		local d = entry.days[day]
		local lo = d.lo or 0
		days[#days + 1] = table.concat({
			Base36(Zig(day - prevDay)),
			Base36(d.lo),
			d.typ and Base36(Zig(d.typ - lo)) or "",
			d.hi and Base36(Zig(d.hi - lo)) or "",
			Base36(d.qtyMax),
			Base36(d.listMax),
			Base36(d.n),
			(d.gone or 0) > 0 and Base36(d.gone) or "",
		}, ",")
		prevDay = day
	end
	return last .. "|" .. table.concat(points, ";") .. "|" .. table.concat(days, ";")
end

function M.DecodeEntry(s)
	local parts = Split(s, "|")
	local entry = { raw = {}, days = {} }
	if parts[1] ~= "" then
		local f = Split(parts[1], ",")
		entry.last = { t = Num(f[1]), min = Num(f[2]), qty = Num(f[3]), listings = Num(f[4]), off = Num(f[5]) }
	end
	if parts[2] ~= "" then
		local prevT = 0
		for _, text in ipairs(Split(parts[2], ";")) do
			local f = Split(text, ",")
			prevT = prevT + Unzig(Num(f[1]))
			local tiers, prevPrice = {}, 0
			for i = 5, #f, 2 do
				prevPrice = prevPrice + Unzig(Num(f[i]))
				tiers[#tiers + 1] = prevPrice
				tiers[#tiers + 1] = Num(f[i + 1])
			end
			entry.raw[#entry.raw + 1] = { t = prevT, total = Num(f[2]), listings = Num(f[3]), m = Num(f[4]), tiers = tiers }
		end
	end
	if parts[3] ~= "" then
		local prevDay = 0
		for _, text in ipairs(Split(parts[3], ";")) do
			local f = Split(text, ",")
			prevDay = prevDay + Unzig(Num(f[1]))
			local lo = Num(f[2])
			local typ, hi = Num(f[3]), Num(f[4])
			entry.days[prevDay] = {
				lo = lo,
				typ = typ and ((lo or 0) + Unzig(typ)) or nil,
				hi = hi and ((lo or 0) + Unzig(hi)) or nil,
				qtyMax = Num(f[5]),
				listMax = Num(f[6]),
				n = Num(f[7]),
				gone = Num(f[8]),
			}
		end
	end
	return entry
end

-- Index of the recorded keys (#202): { items = db.items it was built from, byItem = { [itemID] = { key, ... } } }.
-- Reading the keys of an item or the recorded item IDs never walks CraftWiseMarketDB. It is built in slices
-- (BuildIndexStep, a few hundred keys per call, so no frame pays for all of them) and, once built, kept up
-- to date key by key (KeyAdded, KeyRemoved in GetEntry, StoreLast and DropEntry). indexVersion, scopeVersion
-- and namesVersion change with the keys, the scope and the stored names: callers key their caches on them.
M.indexBuilds = 0 -- how often the index was built, for the specs
local index -- complete
local building -- { items, byItem, cursor } while BuildIndexStep is part way
local indexVersion, scopeVersion, namesVersion, syncVersion = 0, 0, 0, 0

local function ItemIDOfKey(itemKey)
	return type(itemKey) == "number" and itemKey or tonumber(tostring(itemKey):match("^%d+"))
end

-- The plain itemID first, then its suffix variants by key.
local function SortKeys(itemID, keys)
	table.sort(keys, function(a, b)
		if (a == itemID) ~= (b == itemID) then
			return a == itemID
		end
		return tostring(a) < tostring(b)
	end)
end

local function KeyAdded(itemKey)
	indexVersion = indexVersion + 1
	building = nil -- a table that grew can't be walked on from where it stopped
	local itemID = index and ItemIDOfKey(itemKey)
	if itemID then
		local keys = index.byItem[itemID]
		if keys then
			keys[#keys + 1] = itemKey
			SortKeys(itemID, keys)
		else
			index.byItem[itemID] = { itemKey }
		end
	end
end

local function KeyRemoved(itemKey)
	indexVersion = indexVersion + 1
	building = nil
	local itemID = index and ItemIDOfKey(itemKey)
	local keys = itemID and index.byItem[itemID]
	if keys then
		for i, key in ipairs(keys) do
			if key == itemKey then
				table.remove(keys, i)
				break
			end
		end
		if keys[1] == nil then
			index.byItem[itemID] = nil
		end
	end
end

-- The saved data was replaced: nothing built from the old one is valid.
local function DropIndex()
	index, building = nil, nil
	indexVersion = indexVersion + 1
end

local function SetName(itemID, name)
	db.names[itemID] = name
	namesVersion = namesVersion + 1
end

local function GetEntry(itemKey, houseKey, create)
	local perItem = db.items[itemKey]
	if not perItem then
		if not create then
			return nil
		end
		perItem = {}
		db.items[itemKey] = perItem
		KeyAdded(itemKey)
	end
	local entry = perItem[houseKey]
	if type(entry) == "string" then
		entry = M.DecodeEntry(entry)
		perItem[houseKey] = entry
	elseif not entry and create then
		entry = { raw = {}, days = {} }
		perItem[houseKey] = entry
	end
	return entry
end

-- An entry with `last` and no history (#90): no raw points, no days. Packed it ends in "||".
local function IsLastOnly(entry)
	if type(entry) == "string" then
		return entry:sub(-2) == "||"
	end
	return type(entry) == "table" and entry.raw[1] == nil and next(entry.days) == nil
end
M.IsLastOnly = IsLastOnly

-- `last` of a packed last-only entry, without building the whole entry.
local function PackedLast(s)
	local f = Split(s:sub(1, -3), ",")
	if not Num(f[1]) then
		return nil
	end
	return { t = Num(f[1]), min = Num(f[2]), qty = Num(f[3]), listings = Num(f[4]), off = Num(f[5]) }
end

-- Stores `last` for an item at a house. A last-only entry is written as its packed string directly;
-- an entry with history keeps it and gets the new `last`.
local function StoreLast(itemKey, houseKey, last)
	local perItem = db.items[itemKey]
	if not perItem then
		perItem = {}
		db.items[itemKey] = perItem
		KeyAdded(itemKey)
	end
	local entry = perItem[houseKey]
	if entry == nil or (type(entry) == "string" and IsLastOnly(entry)) then
		perItem[houseKey] = M.EncodeEntry({ last = last })
	else
		GetEntry(itemKey, houseKey).last = last
	end
end

----------------------------------------------------------------------------------------------------
-- Keys, house detection
----------------------------------------------------------------------------------------------------

function M.ItemKey(itemID, suffix)
	if suffix and suffix ~= 0 then
		return itemID .. ":" .. suffix
	end
	return itemID
end

-- The field after the four gem slots in item:id:enchant:gem1:gem2:gem3:gem4:suffix.
local function SuffixFromLink(link)
	local suffix = link and link:match("item:%d+:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:([^:|]*)")
	return tonumber(suffix)
end

-- House keys carry no realm (#382): since the 20 Nov 2026 client update the realm name is hidden from addons,
-- and the connected realms of one group share their auction houses anyway (the Horde AH of Realms 4, 6 and 8
-- is one house: the same lowest price on 327 items, issue #382). A house is "H" (Horde AH), "A" (Alliance AH)
-- or "N:<Zone>" (a neutral AH). Keys saved before that, "<realm>|H", "<realm>|A", "<realm>|N:<Zone>", are
-- read as the same house: M.HouseKeyOf, and M.MigrateHouseKeys moves the data once.
function M.HouseKeyOf(key)
	if type(key) ~= "string" then
		return nil
	end
	if key == "H" or key == "A" or key:match("^N:%w+$") then
		return key
	end
	local rest = key:match("^.+|(H)$") or key:match("^.+|(A)$") or key:match("^.+|(N:%w+)$")
	return rest
end

-- The record of a house made from its key (never from a file's text).
local function HouseRecord(key)
	local zone = key:match("^N:(%w+)$")
	if zone then
		return { kind = "neutral", label = NEUTRAL_LABELS[zone] or zone, cut = { samples = 0 } }
	elseif key == "H" then
		return { kind = "faction", faction = "Horde", label = "Horde AH" }
	elseif key == "A" then
		return { kind = "faction", faction = "Alliance", label = "Alliance AH" }
	end
end

-- House the player is standing at: key and its record, or nil when it can't be told.
function M.DetectHouse()
	local faction = UnitFactionGroup("player")
	local locale = GetLocale()
	if faction ~= "Horde" and faction ~= "Alliance" then
		return nil
	end
	if locale ~= "enUS" and locale ~= "enGB" then
		return nil
	end
	local zone, subzone = GetRealZoneText(), GetSubZoneText()
	if (not zone or zone == "") and (not subzone or subzone == "") then
		return nil
	end
	local neutral = NEUTRAL_ZONES[subzone] or NEUTRAL_ZONES[zone]
	local key = neutral and "N:" .. neutral or faction:sub(1, 1)
	return key, HouseRecord(key)
end

----------------------------------------------------------------------------------------------------
-- Scope (decision 4, widened by #232): reagents and products of the bundled recipes of every profession
-- (ns.ProfessionSkillLines, gathering included: the data decides, not the professions a character of this
-- account knows), the known and learnable recipes of the character's own professions, the recipes a
-- trainer showed, plus every item the player interacted with. Only scope items keep a history; the rest
-- of a full scan or browse list keeps `last` only (#90). The scope only grows. Buying and selling at
-- a merchant and posting on the AH all pass through the bags.
-- #67 adds the recipe items (recipe, pattern, plans, formula, schematic) of those professions:
--   1. the item that teaches a bundled recipe of a scope profession (ns.SourceData, client DB2),
--   2. recipe items recorded in game for such a recipe (CraftWiseDB.sources, #37),
--   3. any AH row whose item the client files as a recipe of a scope profession (item class Recipe,
--      subclass = the profession). This also takes profession books (Expert Cookbook and the like)
--      when the client files them under the profession; the "Book" subclass names no profession and
--      stays out. Bundled data has no profession-book IDs (no DB2 table in the generators lists them).
----------------------------------------------------------------------------------------------------

local function AddToScope(itemID)
	if db and itemID and not db.scope.items[itemID] then
		db.scope.items[itemID] = true
		scopeVersion = scopeVersion + 1
	end
end

function M.InScope(itemID)
	return db ~= nil and db.scope.items[itemID] == true
end

local function AddRecipeItems(reagents, output)
	for _, reagent in ipairs(reagents or {}) do
		AddToScope(reagent.itemID)
	end
	if output then
		AddToScope(output.itemID)
	end
end

-- Profession names (ns.ProfessionSkillLines) by the client's Enum.ItemRecipeSubclass field name.
-- Book, Jewelcrafting and Inscription name no profession CraftWise has a skill line for.
local RECIPE_SUBCLASS_PROFESSION = {
	Leatherworking = "Leatherworking",
	Tailoring = "Tailoring",
	Engineering = "Engineering",
	Blacksmithing = "Blacksmithing",
	Cooking = "Cooking",
	Alchemy = "Alchemy",
	FirstAid = "First Aid",
	Enchanting = "Enchanting",
	Fishing = "Fishing",
}

-- [subclassID] = skill line, from the client's enum; nil until both the enum and the bundled names exist.
local function RecipeSubclassLines()
	local enum = Enum and Enum.ItemRecipeSubclass
	if not (enum and ns.ProfessionSkillLines) then
		return nil
	end
	local out = {}
	for field, name in pairs(RECIPE_SUBCLASS_PROFESSION) do
		local subclass, line = enum[field], ns.ProfessionSkillLines[name]
		if subclass and line then
			out[subclass] = line
		end
	end
	return out
end

local function RecipeClass()
	return Enum and Enum.ItemClass and Enum.ItemClass.Recipe or 9
end

-- The skill line of the profession the client files this recipe item under, or nil.
local subclassLines
function M.RecipeItemLine(itemID)
	if not (itemID and C_Item and C_Item.GetItemInfoInstant) then
		return nil
	end
	local _, _, _, _, _, classID, subclassID = C_Item.GetItemInfoInstant(itemID)
	if classID == nil or classID ~= RecipeClass() then
		return nil
	end
	subclassLines = subclassLines or RecipeSubclassLines()
	return subclassLines and subclassLines[subclassID]
end

-- AH rows of items outside the scope are checked once per session: a full scan reads every row.
local checked = {}
local function InScopeOrRecipe(itemID)
	if M.InScope(itemID) then
		return true
	end
	if not db or itemID == nil or checked[itemID] then
		return false
	end
	checked[itemID] = true
	local line = M.RecipeItemLine(itemID)
	if line and db.scope.skillLines[line] then
		AddToScope(itemID)
		return true
	end
	return false
end
M.InScopeOrRecipe = InScopeOrRecipe

function M.RefreshScope()
	if not db then
		return
	end
	local lines = db.scope.skillLines
	for professionID, prof in pairs(ns.charDB and ns.charDB.professions or {}) do
		lines[ns.SkillLineOf(professionID)] = true
		for _, recipe in pairs(prof.recipes or {}) do
			AddRecipeItems(recipe.reagents, recipe.output)
		end
	end
	-- Every profession of the bundled data, known by a character of this account or not (#232): the
	-- history of an alt's future profession has to exist before the alt does.
	for _, line in pairs(ns.ProfessionSkillLines or {}) do
		lines[line] = true
	end
	local recipes = ns.RecipeData or {}
	for _, data in pairs(recipes) do
		if lines[data.skillLine] then
			AddRecipeItems(data.reagents, data.output)
		end
	end
	-- Every recipe a trainer showed (#83): its output and reagents, also for recipes the bundled data
	-- lacks, so their prices are recorded before the recipe is learned.
	for _, rec in pairs(ns.db and ns.db.trainer or {}) do
		AddRecipeItems(rec.reagents, rec.output)
	end
	-- Recipe items (#67): bundled, then recorded in game.
	for recipeID, source in pairs(ns.SourceData or {}) do
		local data = recipes[recipeID]
		if source.item and data and lines[data.skillLine] then
			AddToScope(source.item)
		end
	end
	for itemID, rec in pairs(ns.db and ns.db.sources or {}) do
		local data = rec.recipe and recipes[rec.recipe]
		if data and lines[data.skillLine] then
			AddToScope(itemID)
		end
	end
	-- Waylaid crates and their bundle items (#466): the crates page prices buying many of them, which needs the
	-- price levels only scope items keep. Crates are recorded when their tooltip is read (Crates.lua).
	for itemID, rec in pairs(ns.db and ns.db.crates or {}) do
		AddToScope(itemID)
		for _, f in ipairs(rec.fill or {}) do
			AddToScope(f.id)
		end
	end
	checked = {} -- a new profession can take items a previous check left out
	if ns.PersistSellPrices then
		ns.PersistSellPrices(db.scope.items) -- vendor floor for uncached items later (#83)
	end
end

local function ScanContainer(bag)
	for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
		local info = C_Container.GetContainerItemInfo(bag, slot)
		if info then
			AddToScope(info.itemID)
		end
	end
end

local function ScanBags()
	if not db then
		return
	end
	for bag = 0, ns.LAST_BAG do
		ScanContainer(bag)
	end
end

-- Container IDs come from the client: bank layouts differ between clients.
local function ScanBank()
	if not (db and Enum and Enum.BagIndex) then
		return
	end
	for _, bag in pairs(Enum.BagIndex) do
		ScanContainer(bag)
	end
end

-- Text and guid may be secret values on 12.x clients (not NeverSecret in the docs), and comparing a
-- secret raises an error. The pcall makes that a skipped line; the item still reaches the bags.
local function OnLoot(_, text, _, _, _, _, _, _, _, _, _, _, guid)
	pcall(function()
		if guid == UnitGUID("player") then
			AddToScope(tonumber(text:match("item:(%d+)")))
		end
	end)
end

----------------------------------------------------------------------------------------------------
-- Recording
----------------------------------------------------------------------------------------------------

local currentHouse -- key while the AH is open, nil when closed or unknown
local job -- running full scan
local lastScan -- { count, t } of the last list read to the end
local pending = {} -- search results waiting to settle
local settleTimer

-- items: entries recorded with history (the scope); lastOnly: entries outside it that got `last`.
local function LogScan(houseKey, kind, items, source, lastOnly)
	local list = db.scans[houseKey] or {}
	db.scans[houseKey] = list
	list[#list + 1] = { t = time(), kind = kind, items = items, source = source,
		lastOnly = lastOnly and lastOnly > 0 and lastOnly or nil }
	while #list > SCANS_KEPT do
		table.remove(list, 1)
	end
end

-- Runs step(i) for i = 1..count, up to `budget` per frame. A step costs 1 unless it returns a number.
-- With `slice` ({ n, total, worst } in ms, filled in) a frame also stops after M.SLICE_MS of work, so a heavy
-- step can't make a frame longer than that by much (#6); the numbers are what the in-game check reads.
local function Chunked(count, budget, step, done, isCancelled, slice)
	local index = 1
	local function run()
		if isCancelled and isCancelled() then
			return
		end
		local spent = 0
		local started = slice and debugprofilestop()
		local steps = 0
		while index <= count and spent < budget do
			local cost = step(index)
			spent = spent + (type(cost) == "number" and cost or 1)
			index = index + 1
			steps = steps + 1
			if started and steps % SLICE_CHECK == 0 and debugprofilestop() - started >= M.SLICE_MS then
				break
			end
		end
		if slice then
			local took = debugprofilestop() - started
			slice.n = (slice.n or 0) + 1
			slice.total = (slice.total or 0) + took
			slice.worst = math.max(slice.worst or 0, took)
		end
		if index > count then
			done()
		else
			C_Timer.After(0, run)
		end
	end
	run()
end

local function AddRow(prices, price, quantity)
	prices[price] = (prices[price] or 0) + quantity
end

-- Rows the client handed over in a non-price order can't be trusted while the list is incomplete:
-- its cheapest rows may not be among them.
local function ReadRows(count, getRow)
	local prices, listings, previous, ascending = {}, 0, nil, true
	for index = 1, count do
		local price, quantity = getRow(index)
		if price and price > 0 and quantity and quantity > 0 then
			AddRow(prices, price, quantity)
			listings = listings + 1
			if previous and price < previous then
				ascending = false
			end
			previous = price
		end
	end
	return prices, listings, ascending
end

local function RecordSearch(itemKey, prices, listings, ascending, reportedTotal, hasFull)
	if listings == 0 or (not hasFull and not ascending) then
		return -- an empty search proves nothing: the client sometimes returns none when there are some
	end
	local obs = M.BuildObservation(prices, listings, reportedTotal)
	if M.ApplyObservation(GetEntry(itemKey, currentHouse, true), obs, time()) then
		LogScan(currentHouse, "search", 1, "ui")
	end
end

local function ReadCommoditySearch(itemID)
	local prices, listings, ascending = ReadRows(C_AuctionHouse.GetNumCommoditySearchResults(itemID), function(index)
		local row = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, index)
		if row then
			return row.unitPrice, row.quantity
		end
	end)
	RecordSearch(M.ItemKey(itemID), prices, listings, ascending,
		C_AuctionHouse.GetCommoditySearchResultsQuantity(itemID), C_AuctionHouse.HasFullCommoditySearchResults(itemID))
end

-- buyoutAmount is treated as the unit price, as Auctionator does for stacks; see docs/ingame-checks.md.
local function ReadItemSearch(itemKeyInfo)
	local prices, listings, ascending = ReadRows(C_AuctionHouse.GetNumItemSearchResults(itemKeyInfo), function(index)
		local row = C_AuctionHouse.GetItemSearchResultInfo(itemKeyInfo, index)
		if row then
			return row.buyoutAmount, row.quantity
		end
	end)
	RecordSearch(M.ItemKey(itemKeyInfo.itemID, itemKeyInfo.itemSuffix), prices, listings, ascending,
		C_AuctionHouse.GetItemSearchResultsQuantity(itemKeyInfo), C_AuctionHouse.HasFullItemSearchResults(itemKeyInfo))
end

local function FlushSearches()
	local list = pending
	pending = {}
	settleTimer = nil
	if not currentHouse then
		return
	end
	for _, read in pairs(list) do
		read()
	end
	if next(list) then
		ns.Notify("PRICES_CHANGED")
	end
end

-- Searching for an item is interacting with it, so it joins the scope. One search fires several
-- events while its rows arrive, so reading waits until they settle.
local function QueueSearch(key, itemID, read)
	if not (db and currentHouse and itemID) then
		return
	end
	AddToScope(itemID)
	pending[key] = read
	if not settleTimer then
		settleTimer = C_Timer.NewTimer(SEARCH_SETTLE_SECONDS, FlushSearches)
	end
end

local function OnCommoditySearch(_, itemID)
	QueueSearch("c" .. tostring(itemID), itemID, function()
		ReadCommoditySearch(itemID)
	end)
end

local function OnItemSearch(_, itemKeyInfo)
	if type(itemKeyInfo) ~= "table" then
		return
	end
	local itemID = itemKeyInfo.itemID
	QueueSearch("i" .. tostring(M.ItemKey(itemID, itemKeyInfo.itemSuffix)), itemID, function()
		ReadItemSearch(itemKeyInfo)
	end)
end

-- Browse rows have no tiers, only the lowest price and total, so they update `last` and nothing else,
-- for every item in the list (#90), in the scope or not.
local function RecordBrowse(results)
	if not (db and currentHouse and results) then
		return
	end
	local now, recorded, lastOnly = time(), 0, 0
	for _, row in ipairs(results) do
		local key = row.itemKey
		local itemID = key and key.itemID
		if itemID and (row.totalQuantity or 0) > 0 and (row.minPrice or 0) > 0 then
			local inScope = InScopeOrRecipe(itemID)
			local entry = GetEntry(M.ItemKey(itemID, key.itemSuffix), currentHouse, true)
			local last = entry.last
			local repeated = last and now - last.t < DEDUPE_SECONDS and last.min == row.minPrice and last.qty == row.totalQuantity
			if not repeated then
				entry.last = { t = now, min = row.minPrice, qty = row.totalQuantity }
				if inScope then
					recorded = recorded + 1
				else
					lastOnly = lastOnly + 1
				end
			end
		end
	end
	if recorded + lastOnly > 0 then
		LogScan(currentHouse, "search", recorded, "ui", lastOnly)
	end
end

-- Gear found by the Upgrades view's AH search (#50, decision 1): items outside the scope get their
-- browse price as `last` only, no history (no raw points, no days). Since #90 RecordBrowse stores
-- them as well from the same browse event, so this only stores what that missed. Returns how many
-- were stored.
function M.RecordGear(results)
	if not (db and currentHouse and results) then
		return 0
	end
	local now, recorded = time(), 0
	for _, row in ipairs(results) do
		local key = row.itemKey
		local itemID = key and key.itemID
		if itemID and not M.InScope(itemID) and (row.totalQuantity or 0) > 0 and (row.minPrice or 0) > 0 then
			local entry = GetEntry(M.ItemKey(itemID, key.itemSuffix), currentHouse, true)
			local last = entry.last
			if not (last and now - last.t < DEDUPE_SECONDS and last.min == row.minPrice and last.qty == row.totalQuantity) then
				entry.last = { t = now, min = row.minPrice, qty = row.totalQuantity }
				recorded = recorded + 1
			end
		end
	end
	if recorded > 0 then
		LogScan(currentHouse, "gear", recorded, "upgrades")
	end
	return recorded
end

-- The house the open auction house belongs to, nil when closed or not known.
function M.CurrentHouse()
	return currentHouse
end

-- The full scan being recorded (main window "Scanning" state, #153): { house, label, done, total, phase }.
-- phase "read": done = rows read so far of total = rows in the list. phase "store" (#285): done = items
-- stored of total = items to store (rows are collected per item first, so the two differ). nil when no scan
-- runs.
function M.ScanProgress()
	local scan = job
	if not scan or scan.aborted then
		return nil
	end
	if scan.phase == "load" then
		local total = scan.loadTotal or 0
		return { house = scan.house, label = M.HouseLabel(scan.house), done = math.min((scan.loadDone or 0) + (scan.loadGivenUp or 0), total),
			total = total, phase = "load", rows = scan.count }
	end
	if scan.phase == "commit" then
		local total = scan.toStore or scan.count
		return { house = scan.house, label = M.HouseLabel(scan.house), done = math.min(scan.stored or 0, total),
			total = total, phase = "store", rows = scan.count }
	end
	return { house = scan.house, label = M.HouseLabel(scan.house), done = math.min(scan.read or 0, scan.count),
		total = scan.count, phase = "read", rows = scan.count }
end

-- When anything (full scan, search, browse) was last recorded at a house; nil when nothing was (#153).
function M.LastRecorded(houseKey)
	local list = db and houseKey and db.scans[houseKey]
	local last = list and list[#list]
	return last and last.t or nil
end

local function OnBrowseUpdated()
	if db and currentHouse then
		RecordBrowse(C_AuctionHouse.GetBrowseResults())
	end
end

local function OnBrowseAdded(_, results)
	RecordBrowse(results)
end

----------------------------------------------------------------------------------------------------
-- Own scan (#6, step 1 of #253): a click asks the server for the whole list (C_AuctionHouse.
-- ReplicateItems) and the reader below does the rest, marking the scan source = "own". States:
--   ready       the click waits until C_AuctionHouse.IsThrottledMessageSystemReady() (other addons query when
--               the house opens, #291); nothing has been sent, so no cooldown is used
--   requested   the request is being sent (momentary)
--   waiting     the request is out, no list yet (timeout: M.OWN_WAIT_SECONDS)
--   reading     the list is being read (OnReplicateList, a time budget per frame)
--   loading     item data for the rows whose link wasn't there is loaded in batches (#286), then those rows
--               are read again; skipped when every link was there
--   storing     every row was read, the entries are being stored (CommitScan)
--   done | failed (own.error: "timeout", "closed", "changed", "error")
-- Nothing here is sent without a click. What the server does is not assumed: the 15 minutes are the
-- limit #6 and Auctionator state, not verified on Forever; the cooldown starts at the click and any full
-- list that arrives (whoever asked for it) restarts it, because the limit is the account's. The unknowns
-- (row count, time to the list, early-request behaviour, stutter, disconnects) are in docs/ingame-checks.md,
-- and db.ownScan.last keeps what each scan cost so they can be read from the saved file.
----------------------------------------------------------------------------------------------------

M.OWN_COOLDOWN = 15 * 60 -- seconds between full scans, per account (#6)
M.OWN_WAIT_SECONDS = 120 -- how long we wait for a list before saying none came: a placeholder until measured
M.OWN_READY_SECONDS = 30 -- how long the click waits for the client's request throttle to be ready (#291): a placeholder

local own = { state = "idle" } -- this session's own scan; saved: db.ownScan
local ownTimer, readyPoll

local OWN_ACTIVE = { ready = true, requested = true, waiting = true, reading = true, loading = true, storing = true }

local function SetOwn(state, fields)
	own.state = state
	for k, v in pairs(fields or {}) do
		own[k] = v
	end
	ns.Notify("OWN_SCAN_CHANGED", state)
end

local function CancelOwnTimer()
	if ownTimer then
		ownTimer:Cancel()
		ownTimer = nil
	end
end

local function CancelReadyPoll()
	if readyPoll then
		readyPoll:Cancel()
		readyPoll = nil
	end
end

-- What the request's throttle events were (#291), for the saved file: which of the client's throttle events fired
-- between our call and the end, whether the system was ready at the click and how long the click waited for it.
local function SaveRequest(outcome)
	local ev = own.events or {}
	db.ownScan.lastRequest = {
		t = own.requestedAt or own.clickedAt, house = own.house, outcome = outcome,
		readyAtClick = own.readyAtClick, readyWait = own.readyWait,
		sent = ev.sent or 0, queued = ev.queued or 0, dropped = ev.dropped or 0, response = ev.response or 0,
	}
end

local function OwnFail(reason, detail)
	if not OWN_ACTIVE[own.state] then
		return
	end
	CancelOwnTimer()
	CancelReadyPoll()
	SaveRequest(reason)
	SetOwn("failed", { error = reason, detail = detail, finishedAt = time() })
end

-- Seconds until the next own scan may be asked for: 0 when it may. Counted from the later of our last
-- request and the last full list that arrived at all (account-wide, saved).
function M.ScanCooldown(now)
	local s = db and db.ownScan
	local from = s and math.max(tonumber(s.requested) or 0, tonumber(s.list) or 0) or 0
	if from <= 0 then
		return 0
	end
	now = now or time()
	return math.max(0, math.min(M.OWN_COOLDOWN, from + M.OWN_COOLDOWN - now))
end

-- Why a scan can't be asked for now (nil when it can): "nodata", "unsupported", "closed" (no auction house
-- open), "busy" (one is running), "cooldown".
function M.ScanBlock(now, force)
	if not db then
		return "nodata"
	end
	if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
		return "unsupported"
	end
	if not currentHouse then
		return "closed"
	end
	if OWN_ACTIVE[own.state] or job then
		return "busy"
	end
	if M.ScanCooldown(now) > 0 and not (force and own.state == "failed" and own.error == "timeout") then
		return "cooldown" -- a timed out request may be tried again anyway (force, #291)
	end
	return nil
end

-- The own scan as the window shows it: { state, house, requestedAt, elapsed, error, detail, cooldown, block,
-- last = what the last finished one cost }.
function M.OwnScan(now)
	now = now or time()
	return {
		state = own.state, house = own.house, requestedAt = own.requestedAt, listAt = own.listAt, phaseAt = own.phaseAt,
		rows = own.rows, timeout = M.OWN_WAIT_SECONDS, readyTimeout = M.OWN_READY_SECONDS, queued = own.queued,
		events = own.events,
		elapsed = (own.requestedAt or own.clickedAt) and OWN_ACTIVE[own.state]
			and math.max(0, now - (own.requestedAt or own.clickedAt)) or nil,
		error = own.error, detail = own.detail, finishedAt = own.finishedAt,
		retryable = own.state == "failed" and own.error == "timeout" or nil,
		cooldown = M.ScanCooldown(now), block = M.ScanBlock(now),
		last = db and db.ownScan and db.ownScan.last or nil,
	}
end

-- The client's request throttle (#291): other addons query the auction house the moment it opens, and the game
-- sends or queues or drops what it is given. Four events say what happened to a message, none says which message.
-- So: the click waits until the system is ready (nothing is sent, no cooldown used); after our call the events
-- are counted. A "dropped" before anything was "sent" is taken as ours: the request counts as not made (no
-- cooldown, an immediate retry); one after "sent" belongs to somebody else. "queued" shows as such, "sent"
-- restarts the timeout (the time in the game's queue isn't the server's). Which events really fire for
-- ReplicateItems on Forever is unknown: they are recorded in ownScan.lastRequest and ownScan.last.
local function ThrottleReady()
	return not C_AuctionHouse.IsThrottledMessageSystemReady or C_AuctionHouse.IsThrottledMessageSystemReady()
end

local function StartWaitTimer(token)
	CancelOwnTimer()
	ownTimer = C_Timer.NewTimer(M.OWN_WAIT_SECONDS, function()
		if own.token == token and own.state == "waiting" then
			ownTimer = nil
			local ev = own.events or {}
			OwnFail("timeout", { sent = ev.sent, queued = ev.queued, dropped = ev.dropped, response = ev.response })
		end
	end)
end

-- Sends the request now (the throttle is ready, or the click found it so).
local function SendRequest()
	CancelReadyPoll()
	CancelOwnTimer()
	local now = time()
	local token = own.token
	local before = db.ownScan.requested
	own.before, own.events, own.queued = before, { sent = 0, queued = 0, dropped = 0, response = 0 }, false
	own.readyWait = math.max(0, now - (own.clickedAt or now))
	db.ownScan.requested, db.ownScan.house = now, currentHouse -- before the call: a crash still counts as asked
	SetOwn("requested", { house = currentHouse, requestedAt = now })
	local ok, err = pcall(C_AuctionHouse.ReplicateItems)
	if not ok then
		db.ownScan.requested = before -- nothing was sent: no cooldown for it
		OwnFail("error", tostring(err))
		return false, "error"
	end
	SetOwn("waiting")
	StartWaitTimer(token)
	return true
end

local function PollReady(token)
	readyPoll = nil
	if own.token ~= token or own.state ~= "ready" then
		return
	end
	if ThrottleReady() then
		SendRequest()
	else
		readyPoll = C_Timer.NewTimer(0.5, function()
			PollReady(token)
		end)
	end
end

-- AUCTION_HOUSE_THROTTLED_SYSTEM_READY while the click waits.
function M.SendWhenReady()
	if own.state == "ready" then
		return SendRequest()
	end
end

-- The click. Returns true (the request is out, or waiting for the throttle), or false and the reason (see
-- ScanBlock, or "error" when the client refused).
function M.RequestScan(force)
	local block = M.ScanBlock(nil, force)
	if block then
		return false, block
	end
	local now = time()
	local token = (own.token or 0) + 1
	own = { state = "idle", token = token, clickedAt = now, house = currentHouse, readyAtClick = ThrottleReady() }
	if own.readyAtClick then
		return SendRequest()
	end
	SetOwn("ready", { house = currentHouse })
	readyPoll = C_Timer.NewTimer(0.5, function()
		PollReady(token)
	end)
	ownTimer = C_Timer.NewTimer(M.OWN_READY_SECONDS, function()
		if own.token == token and own.state == "ready" then
			ownTimer = nil
			OwnFail("notready") -- nothing was sent: the cooldown is untouched
		end
	end)
	return true
end

-- A throttle event while the request is out (#291).
local function OnThrottleEvent(kind)
	if own.state ~= "waiting" or not own.events then
		return
	end
	own.events[kind] = (own.events[kind] or 0) + 1
	if kind == "queued" then
		SetOwn("waiting", { queued = true })
	elseif kind == "sent" then
		if own.queued then
			SetOwn("waiting", { queued = false })
		end
		StartWaitTimer(own.token) -- the wait for the server starts when the game sent it
	elseif kind == "dropped" and own.events.sent == 0 then
		db.ownScan.requested = own.before -- the server never got it: the cooldown isn't used
		OwnFail("dropped")
	end
end

----------------------------------------------------------------------------------------------------
-- Refreshing the prices of a list of items (#388): one search per item, started by one click
----------------------------------------------------------------------------------------------------
-- Like Auctionator's shopping list: the click on the craft run's "Refresh prices" searches the items one after the
-- other, each search sent when the answer to the one before has been read (our own recorder takes it after
-- SEARCH_SETTLE_SECONDS) and the client's request throttle is ready. They are plain item and commodity searches
-- (C_AuctionHouse.SendSearchQuery) recorded like any search; the whole list is never asked for (no replicate), so the
-- 15 minute cooldown of our own scan is untouched. A second click stops it. Nothing is bought, listed or confirmed.
-- Whether the client takes the chained searches without a click or key for each is checked in game
-- (docs/ingame-checks.md); if it does not, the items time out and the end says how many got no answer.
-- Started and stopped through AHBuy.SweepStart / SweepStop, which keep it apart from a purchase.
M.SWEEP_SETTLE = 0.5 -- seconds after an answer before the next search: the recorder reads a search 0.3 s after its last event
M.SWEEP_TIMEOUT = 10 -- seconds without an answer before the item is skipped (a placeholder until measured in game)
M.SWEEP_WAIT = 0.5 -- seconds between two looks at the client's throttle
M.SWEEP_WAIT_MAX = 40 -- looks before the run gives up (20 s)

local sweep = { running = false, items = {}, i = 0, done = 0, missed = 0, waits = 0, waiting = nil, timer = nil }
M.sweep = sweep

local function SweepCancelTimer()
	if sweep.timer then
		sweep.timer:Cancel()
		sweep.timer = nil
	end
end

function M.SweepRunning()
	return sweep.running
end

-- "Refreshing 3 of 12: Linen Cloth", nil when no run is going.
function M.SweepText()
	if not sweep.running then
		return nil
	end
	local at = math.max(1, sweep.i)
	local id = sweep.items[at]
	local name = id and C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
	return ("Refreshing %d of %d: %s"):format(at, #sweep.items, name or "...")
end

local function SweepFinish(text)
	SweepCancelTimer()
	local done, total, missed = sweep.done, #sweep.items, sweep.missed
	local opts = sweep.opts
	sweep.running, sweep.waiting, sweep.opts = false, nil, nil
	text = text or ("Refreshed %d of %d items%s"):format(done, total, missed > 0 and (", %d got no answer"):format(missed) or "")
	ns.Notify("SWEEP_DONE", done, total, missed, text, opts and opts.quiet or nil)
	if opts and opts.onDone then
		opts.onDone(done, total, missed, text)
	end
end

-- A run the undercut watch started (#427): it says nothing on the Buy panel (quiet) and gives way to anything the player starts.
function M.SweepQuiet()
	return sweep.running and sweep.opts and sweep.opts.quiet or false
end

function M.SweepStopQuiet()
	if M.SweepQuiet() then
		return M.SweepStop("Refresh stopped")
	end
	return false
end

function M.SweepStop(text)
	if sweep.running then
		SweepFinish(text or "Refresh stopped")
		return true
	end
	return false
end

local SweepSend

local function SweepAdvance()
	sweep.timer = nil
	if not sweep.running then
		return
	end
	if sweep.i >= #sweep.items then
		SweepFinish()
		return
	end
	SweepSend()
end

local function SweepSorts(isCommodity)
	local O = Enum and Enum.AuctionHouseSortOrder or {}
	if isCommodity == false then
		return { { sortOrder = O.Buyout, reverseSort = false }, { sortOrder = O.Bid, reverseSort = false } }
	end
	return { { sortOrder = O.Price, reverseSort = false }, { sortOrder = O.Name, reverseSort = false } }
end

function SweepSend()
	sweep.timer = nil
	if not sweep.running then
		return
	end
	if not currentHouse then
		SweepFinish("The auction house closed: refresh stopped")
		return
	end
	if not ThrottleReady() then
		sweep.waits = sweep.waits + 1
		if sweep.waits > M.SWEEP_WAIT_MAX then
			SweepFinish("The auction house stayed busy: refresh stopped")
			return
		end
		sweep.timer = C_Timer.NewTimer(M.SWEEP_WAIT, SweepSend)
		return
	end
	sweep.waits = 0
	sweep.i = sweep.i + 1
	local itemID = sweep.items[sweep.i]
	local key = C_AuctionHouse.MakeItemKey(itemID)
	local info = C_AuctionHouse.GetItemKeyInfo and C_AuctionHouse.GetItemKeyInfo(key)
	sweep.waiting = itemID
	C_AuctionHouse.SendSearchQuery(key, SweepSorts(info and info.isCommodity or nil), false)
	sweep.timer = C_Timer.NewTimer(M.SWEEP_TIMEOUT, function()
		sweep.timer = nil
		if sweep.running and sweep.waiting == itemID then
			sweep.missed, sweep.waiting = sweep.missed + 1, nil
			SweepAdvance()
		end
	end)
	if not (sweep.opts and sweep.opts.quiet) then
		ns.Notify("SWEEP_STEP")
	end
end

-- Starts the run on a click: items = item IDs, searched in that order (duplicates once). Returns true, or false and why.
-- opts (#427, the undercut watch rides on this queue): quiet = no panel text, onAnswer(itemID, isCommodity) when an answer
-- arrives, onDone(done, total, missed, text) when the run ends. A quiet run is stopped by a run the player starts.
function M.SweepStart(items, opts)
	if sweep.running and M.SweepQuiet() and not (opts and opts.quiet) then
		M.SweepStop("Refresh stopped")
	end
	if sweep.running then
		return false, "A refresh is already running"
	end
	if not (db and currentHouse) then
		return false, "Open the auction house first"
	end
	local seen, list = {}, {}
	for _, id in ipairs(items or {}) do
		if id and not seen[id] then
			seen[id] = true
			list[#list + 1] = id
		end
	end
	if #list == 0 then
		return false, "Nothing to refresh: build a plan first"
	end
	sweep.running, sweep.items, sweep.i, sweep.done, sweep.missed, sweep.waits, sweep.waiting = true, list, 0, 0, 0, 0, nil
	sweep.opts = opts
	SweepSend()
	return true
end

-- The answer to the search in flight: the recorder reads it after its own settle time, the next search follows after ours.
local function SweepAnswered(itemID, isCommodity)
	if not (sweep.running and sweep.waiting and (itemID == nil or itemID == sweep.waiting)) then
		return
	end
	SweepCancelTimer()
	local asked, opts = sweep.waiting, sweep.opts
	sweep.waiting, sweep.done = nil, sweep.done + 1
	sweep.timer = C_Timer.NewTimer(M.SWEEP_SETTLE, SweepAdvance)
	if not (opts and opts.quiet) then
		ns.Notify("SWEEP_STEP")
	end
	if opts and opts.onAnswer then
		opts.onAnswer(asked, isCommodity)
	end
end
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", function(_, itemID)
	SweepAnswered(itemID, true)
end)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(_, itemKey)
	SweepAnswered(itemKey and itemKey.itemID, false)
end)
ns.On("AUCTION_HOUSE_SHOW_ERROR", function()
	if sweep.running and sweep.waiting then
		SweepCancelTimer()
		sweep.missed, sweep.waiting = sweep.missed + 1, nil
		sweep.timer = C_Timer.NewTimer(M.SWEEP_SETTLE, SweepAdvance)
	end
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
	M.SweepStop("The auction house closed: refresh stopped")
end)

----------------------------------------------------------------------------------------------------
-- Full scan. Reads the replicate list over several frames, collects in memory, and only stores once
-- every row was read: the list isn't reliable after the AH closes (Auctionator treats that as a
-- failed scan), and a partial list would count most of the market as disappeared.
----------------------------------------------------------------------------------------------------

local function CanHaveSuffix(itemID)
	local classID = select(6, C_Item.GetItemInfoInstant(itemID))
	return classID == nil or classID == 2 or classID == 4 -- unknown, weapon, armor
end

-- Every row is read (#90). Items in the scope collect their price levels for a raw point; the rest
-- only what `last` holds (lowest unit price, units, listings).
local function CollectRow(scan, index)
	local name, texture, count, quality, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID, hasAllInfo =
		C_AuctionHouse.GetReplicateItemInfo(index)
	if not ((count or 0) > 0 and (buyout or 0) > 0 and itemID) then
		return true
	end
	-- Auctionator's comment: the list sometimes holds rows with no item data. It skips them too.
	if not C_Item.DoesItemExistByID(itemID) then
		return true
	end
	local inScope = scan.scope[itemID]
	if inScope == nil then
		inScope = InScopeOrRecipe(itemID) -- once per item and scan, so all its rows go the same way
		scan.scope[itemID] = inScope
	end
	if type(name) == "string" and name ~= "" then
		scan.names[itemID] = name
	end
	-- Quality and icon of the row, for items the client cache doesn't hold yet (#92). The docs mark
	-- qualityID as never nil, so it is only taken from rows the client says are complete.
	if hasAllInfo and type(quality) == "number" and not scan.info[itemID] then
		scan.info[itemID] = { q = quality, i = type(texture) == "number" and texture or nil }
	end
	local suffix
	if CanHaveSuffix(itemID) then
		local link = C_AuctionHouse.GetReplicateItemLink(index)
		if not link then
			return false, itemID -- the load phase asks for the item's data, once per item (#286)
		end
		suffix = SuffixFromLink(link)
	end
	local key = M.ItemKey(itemID, suffix)
	local unit = math.max(1, math.floor(buyout / count + 0.5))
	if not inScope then
		local light = scan.light[key]
		if not light then
			scan.light[key] = { min = unit, qty = count, listings = 1 }
		else
			light.min = math.min(light.min, unit)
			light.qty = light.qty + count
			light.listings = light.listings + 1
		end
		return true
	end
	local rows = scan.rows[key]
	if not rows then
		rows = { prices = {}, listings = 0 }
		scan.rows[key] = rows
	end
	AddRow(rows.prices, unit, count)
	rows.listings = rows.listings + 1
	return true
end

local function FinishScan(scan)
	if job == scan then
		job = nil
	end
	lastScan = { count = scan.count, t = scan.t }
	LogScan(scan.house, "full", scan.recorded, scan.source, scan.lastOnly)
	if scan.own then
		-- What it cost, for the in-game checks (#6): rows, seconds from the click to the list, milliseconds and
		-- frames of reading and storing, and the longest frame of each.
		local function Slice(sl)
			sl = sl or {}
			return math.floor((sl.total or 0) + 0.5), sl.n or 0, math.floor((sl.worst or 0) * 10 + 0.5) / 10
		end
		local readMs, readFrames, readWorst = Slice(scan.readSlice)
		local storeMs, storeFrames, storeWorst = Slice(scan.commitSlice)
		local unread = 0
		for _ in pairs(scan.unread) do
			unread = unread + 1
		end
		local loadMs, loadFrames, loadWorst = Slice(scan.loadSlice)
		local by = scan.unreadBy or {}
		local last = {
			t = scan.t, house = scan.house, rows = scan.count, items = scan.recorded, lastOnly = scan.lastOnly,
			late = scan.late, unread = unread, waited = scan.waited, readMs = readMs, readFrames = readFrames, readWorstMs = readWorst,
			storeMs = storeMs, storeFrames = storeFrames, storeWorstMs = storeWorst,
			-- item data for rows without a link (#286): items that needed it, how many arrived, how long it took
			-- (seconds, and our own time in the slices), and why the others stayed unread
			needed = scan.loadTotal or 0, loaded = scan.loadDone or 0, loadSeconds = scan.loadSeconds or 0,
			loadMs = loadMs, loadFrames = loadFrames, loadWorstMs = loadWorst, stalled = scan.loadStalled or nil,
			unreadFailed = by.failed or 0, unreadTimeout = by.timeout or 0, unreadNoLink = by.nolink or 0,
			unreadWeapon = by.weapon or 0, unreadArmor = by.armor or 0, unreadOther = by.other or 0,
		}
		if own.token == scan.ownToken then
			SaveRequest("list")
			local req = db.ownScan.lastRequest
			last.readyAtClick, last.readyWait = req.readyAtClick, req.readyWait
			last.thrSent, last.thrQueued, last.thrDropped, last.thrResponse = req.sent, req.queued, req.dropped, req.response
		end
		db.ownScan.last = last
		if own.token == scan.ownToken then
			CancelOwnTimer()
			SetOwn("done", { finishedAt = time(), result = last })
		end
	end
	for itemID, name in pairs(scan.names) do
		SetName(itemID, name)
	end
	M.FillItemInfo(scan.info)
	ns.Notify("PRICES_CHANGED")
	ns.Notify("FULL_PRICES") -- a full scan is stored: the vendor/flip/snipe check may run (Loops.lua, #345)
	if not currentHouse then
		M.Prune()
	end
end

-- An item with no row in a finished scan is really off the market, which a search can't show.
-- Only for items whose rows were all read.
-- Items outside the scope have no raw point to say so: their `last` gets `off` = the scan's time.
-- Steps return their cost: an entry with history 1 unit, a last-only one 1/LIGHT_SHARE (#90).
local function CommitScan(scan)
	scan.phase = "commit"
	scan.commitSlice = {}
	scan.stored = 0
	if scan.own and own.token == scan.ownToken and (own.state == "reading" or own.state == "loading") then
		SetOwn("storing", { phaseAt = time() })
	end
	local keys, seen = {}, {}
	for key in pairs(scan.rows) do
		keys[#keys + 1] = key
		seen[key] = true
	end
	for key in pairs(scan.light) do
		if not seen[key] then
			keys[#keys + 1] = key
			seen[key] = true
		end
	end
	for key, perItem in pairs(db.items) do
		if not seen[key] and perItem[scan.house] then
			keys[#keys + 1] = key
		end
	end
	scan.toStore = #keys
	Chunked(#keys, COMMIT_PER_FRAME * LIGHT_SHARE, function(i)
		scan.stored = i -- the header and the AH bar show items stored of items to store
		local key = keys[i]
		if scan.unread[ItemIDOfKey(key)] then
			return 1
		end
		local rows, light = scan.rows[key], scan.light[key]
		if rows then
			local obs = M.BuildObservation(rows.prices, rows.listings)
			if M.ApplyObservation(GetEntry(key, scan.house, true), obs, scan.t) then
				scan.recorded = scan.recorded + 1
			end
			return LIGHT_SHARE
		elseif light then
			StoreLast(key, scan.house, { t = scan.t, min = light.min, qty = light.qty, listings = light.listings })
			scan.lastOnly = scan.lastOnly + 1
			return 1
		end
		local perItem = db.items[key]
		local stored = perItem and perItem[scan.house]
		if stored == nil then
			return 1 -- pruned meanwhile
		elseif IsLastOnly(stored) then
			local last = type(stored) == "string" and PackedLast(stored) or stored.last
			if last and last.t < scan.t and not (last.off and last.off >= last.t) then
				last.off = scan.t
				if type(stored) == "string" then
					perItem[scan.house] = M.EncodeEntry({ last = last })
				end
			end
			return 1
		end
		local entry = GetEntry(key, scan.house)
		local prev = entry and entry.raw[#entry.raw]
		if prev and prev.total > 0 then
			M.ApplyObservation(entry, { tiers = {}, total = 0, listings = 0 }, scan.t)
		end
		return LIGHT_SHARE
	end, function()
		FinishScan(scan)
	end, nil, scan.commitSlice)
end

-- The list must stay what it was while it is read; a change means the rows moved under us.
local function ReadStopped(scan)
	if not scan.aborted and C_AuctionHouse.GetNumReplicateItems() ~= scan.count then
		scan.aborted = true
		if job == scan then
			job = nil
		end
		if scan.own and own.token == scan.ownToken then
			OwnFail("changed")
		end
	end
	return scan.aborted
end

-- Gives up the rows of an item for good: it stays unread (nothing is stored for it, and it isn't marked as
-- gone either) and the reason is counted by category for the saved scan summary (#286).
local function GiveUp(scan, itemID, reason)
	scan.unread[itemID] = true
	scan.loadGivenUp = (scan.loadGivenUp or 0) + 1
	local by = scan.unreadBy
	by[reason] = (by[reason] or 0) + 1
	local classID = select(6, C_Item.GetItemInfoInstant(itemID))
	local kind = classID == 2 and "weapon" or classID == 4 and "armor" or "other"
	by[kind] = (by[kind] or 0) + 1
end

-- Loads the item data of the rows that had no link (#286), then reads those rows again, item by item.
-- Before, every such row was tried again every half second for 5 s, which gave up on thousands of items on a
-- big realm (3,901 of 5,000 on Realm 8) and re-read every one of their rows each time. Now:
--   * the distinct items are asked for in a window of M.LOAD_WINDOW outstanding requests, an item again after
--     LOAD_REREQUEST_SECONDS;
--   * each tick (M.LOAD_TICK) looks at the items still pending in a time-budgeted pass: one whose data is cached
--     has its rows read now, one the client said doesn't exist is given up ("failed"), one whose data is cached
--     but whose link is still nil is given up after LOAD_LINK_TRIES looks ("nolink");
--   * it ends when none is pending, when nothing new arrived for M.LOAD_STALL_SECONDS, or after M.LOAD_MAX_SECONDS
--     ("timeout"); what is given up stays unread, and the list must stay the one that was read (ReadStopped).
local function LoadMissing(scan)
	scan.phase = "load"
	local pending, list = {}, {}
	for itemID in pairs(scan.missing) do
		pending[itemID] = true
		list[#list + 1] = itemID
	end
	table.sort(list)
	scan.pending, scan.failedLoad, scan.sent, scan.tries = pending, {}, {}, {}
	scan.loadTotal, scan.loadDone, scan.loadGivenUp = #list, 0, 0
	scan.loadSlice = {}
	local startedAt = GetTime()
	local lastNew, ticks = startedAt, 0
	local maxTicks = math.ceil(M.LOAD_MAX_SECONDS / M.LOAD_TICK)
	if scan.own and own.token == scan.ownToken then
		SetOwn("loading", { phaseAt = time() })
	end

	local function Finish()
		scan.loadSeconds = math.floor((GetTime() - startedAt) * 10 + 0.5) / 10
		scan.pending = nil
		CommitScan(scan)
	end

	local function Tick()
		if ReadStopped(scan) then
			return
		end
		ticks = ticks + 1
		local now = GetTime()
		local still = {}
		Chunked(#list, ROWS_PER_FRAME, function(i)
			local itemID = list[i]
			if not pending[itemID] then
				return 1
			end
			if scan.failedLoad[itemID] then
				pending[itemID] = nil
				GiveUp(scan, itemID, "failed")
				return 1
			end
			if C_Item.IsItemDataCachedByID and C_Item.IsItemDataCachedByID(itemID) then
				local rows, done = scan.missing[itemID], true
				for _, index in ipairs(rows) do
					if not CollectRow(scan, index) then
						done = false
						break
					end
				end
				if done then
					pending[itemID] = nil
					scan.missing[itemID] = nil
					scan.loadDone = scan.loadDone + 1
					lastNew = now
				else
					scan.tries[itemID] = (scan.tries[itemID] or 0) + 1
					if scan.tries[itemID] >= LOAD_LINK_TRIES then
						pending[itemID] = nil
						GiveUp(scan, itemID, "nolink")
					else
						still[#still + 1] = itemID
					end
				end
				return 1
			end
			still[#still + 1] = itemID
			return 1
		end, function()
			-- ask for more: up to the window of requests that wait for an answer
			local outstanding = 0
			for _, itemID in ipairs(still) do
				local sentAt = scan.sent[itemID]
				if sentAt and now - sentAt < LOAD_REREQUEST_SECONDS then
					outstanding = outstanding + 1
				end
			end
			for _, itemID in ipairs(still) do
				if outstanding >= M.LOAD_WINDOW then
					break
				end
				local sentAt = scan.sent[itemID]
				if not sentAt or now - sentAt >= LOAD_REREQUEST_SECONDS then
					scan.sent[itemID] = now
					ns.RequestItemData(itemID, "Market.lua scan load", true)
					outstanding = outstanding + 1
				end
			end
			if #still == 0 then
				return Finish()
			end
			local stalled = now - lastNew >= M.LOAD_STALL_SECONDS
			if stalled or now - startedAt >= M.LOAD_MAX_SECONDS or ticks >= maxTicks then
				scan.loadStalled = true
				for _, itemID in ipairs(still) do
					pending[itemID] = nil
					GiveUp(scan, itemID, "timeout")
				end
				return Finish()
			end
			C_Timer.After(M.LOAD_TICK, Tick)
		end, function()
			return ReadStopped(scan)
		end, scan.loadSlice)
	end
	Tick()
end

local function OnReplicateList()
	if not (db and currentHouse) then
		return
	end
	local count = C_AuctionHouse.GetNumReplicateItems()
	if not count or count <= 0 then
		return
	end
	if job and (job.phase == "commit" or job.count == count) then
		return -- the event again for the list already being handled
	end
	if lastScan and lastScan.count == count and time() - lastScan.t < DEDUPE_SECONDS then
		return
	end
	-- Any full list restarts the cooldown: the server's limit is the account's, whoever asked (#6).
	db.ownScan.list = time()
	if job then
		job.aborted = true
		if job.own and own.token == job.ownToken then
			OwnFail("changed")
		end
	end
	-- Ours: the request we are waiting for, or one that timed out and whose list comes late (a slow connection, a
	-- busy server) while the house is still open and inside the cooldown window of that request (#291).
	local late = own.state == "failed" and own.error == "timeout" and own.house == currentHouse
		and own.requestedAt ~= nil and time() - own.requestedAt < M.OWN_COOLDOWN
	local mine = (own.state == "waiting" and own.house == currentHouse) or late
	local scan = {
		phase = "read",
		house = currentHouse,
		count = count,
		t = time(),
		rows = {},
		light = {},
		scope = {},
		names = {},
		info = {},
		missing = {}, -- [itemID] = { row indices } whose link wasn't there yet (#286)
		unread = {},
		unreadBy = {},
		recorded = 0,
		lastOnly = 0,
		source = mine and "own" or ns.HasAuctionator() and "auctionator" or "ui",
		readSlice = {},
		own = mine or nil,
		late = late or nil,
		ownToken = mine and own.token or nil,
		waited = mine and math.max(0, time() - (own.requestedAt or time())) or nil,
	}
	job = scan
	if mine then
		CancelOwnTimer()
		own.error, own.detail, own.finishedAt = nil, nil, nil
		SetOwn("reading", { listAt = time(), phaseAt = time(), rows = count })
	end
	Chunked(count, ROWS_PER_FRAME, function(i)
		local index = i - 1 -- the list is 0-based, as Auctionator reads it
		scan.read = i
		local ok, missingID = CollectRow(scan, index)
		if not ok then
			local rows = scan.missing[missingID]
			if not rows then
				rows = {}
				scan.missing[missingID] = rows
			end
			rows[#rows + 1] = index
		end
	end, function()
		if next(scan.missing) then
			LoadMissing(scan)
		else
			CommitScan(scan)
		end
	end, function()
		return ReadStopped(scan)
	end, scan.readSlice)
end

----------------------------------------------------------------------------------------------------
-- Pruning and saving
----------------------------------------------------------------------------------------------------

local pruning = false

-- Aggregates, applies retention and packs entries again, a few per frame. Entries left packed since
-- the last prune have nothing new, so several AH visits in an hour only cost what they recorded.
-- Packed last-only entries (#90) are only checked for age, without decoding: 1/LIGHT_SHARE of the cost.
-- The full pass also drops Auctionator prices and names nothing refers to any more.
local function DropEntry(itemKey, houseKey)
	local perItem = db.items[itemKey]
	perItem[houseKey] = nil
	if next(perItem) == nil then
		db.items[itemKey] = nil
		KeyRemoved(itemKey)
	end
end

local function PruneExtras(now)
	local exported = db.auctionator.items
	for itemID, packed in pairs(exported) do
		local t = Num(Split(packed, ",")[1])
		if not t or now - t > KEEP_DAYS * DAY_SECONDS then
			exported[itemID] = nil
		end
	end
	local used = {}
	for key in pairs(db.items) do
		used[type(key) == "number" and key or ItemIDOfKey(key) or key] = true
	end
	for itemID in pairs(db.names) do
		if not (used[itemID] or exported[itemID]) then
			db.names[itemID] = nil
			namesVersion = namesVersion + 1
		end
	end
	for itemID in pairs(db.itemInfo) do
		if not (used[itemID] or exported[itemID]) then
			db.itemInfo[itemID] = nil
		end
	end
end

function M.Prune()
	if not db or pruning then
		return
	end
	pruning = true
	local now = time()
	local all = now - (db.prunedAt or 0) >= PRUNE_ALL_SECONDS
	local list = {}
	for itemKey, perItem in pairs(db.items) do
		for houseKey, entry in pairs(perItem) do
			if all or type(entry) == "table" then
				list[#list + 1] = { itemKey, houseKey }
			end
		end
	end
	if all then
		db.prunedAt = now
	end
	Chunked(#list, PRUNE_PER_FRAME * LIGHT_SHARE, function(i)
		local itemKey, houseKey = list[i][1], list[i][2]
		local perItem = db.items[itemKey]
		local stored = perItem and perItem[houseKey]
		if type(stored) == "string" and IsLastOnly(stored) then
			local last = PackedLast(stored)
			if not (last and now - last.t <= KEEP_DAYS * DAY_SECONDS) then
				DropEntry(itemKey, houseKey)
			end
			return 1
		end
		local entry = stored and GetEntry(itemKey, houseKey)
		if entry then
			if M.AggregateEntry(entry, now) then
				perItem[houseKey] = M.EncodeEntry(entry)
			else
				DropEntry(itemKey, houseKey)
			end
		end
		return LIGHT_SHARE
	end, function()
		if all then
			PruneExtras(now)
		end
		pruning = false
	end)
end

-- Entries still in use go to disk as strings. An error here must not lose the save: a table left
-- as it is loads fine.
local function PackAll()
	if not db then
		return
	end
	for _, perItem in pairs(db.items) do
		for houseKey, entry in pairs(perItem) do
			if type(entry) == "table" then
				local ok, packed = pcall(M.EncodeEntry, entry)
				if ok then
					perItem[houseKey] = packed
				end
			end
		end
	end
end

----------------------------------------------------------------------------------------------------
-- Auctionator fallback export (#90). Auctionator keeps one bucket per realm and mixes the houses
-- (evidence on #26), so its price is stored apart, labelled "house unknown", and never read back
-- into the per-house data or the profit numbers (those read Auctionator live, Prices.lua).
----------------------------------------------------------------------------------------------------

M.AUCTIONATOR_HOUSE = "unknown"

-- Stores Auctionator's price for an item CraftWise has no price for. Returns true when written. An
-- unchanged price is written again at most hourly, so a tooltip shown often costs a string compare.
function M.ExportAuctionator(itemID, copper, age)
	if not (db and type(itemID) == "number" and type(copper) == "number" and copper > 0) then
		return false
	end
	age = type(age) == "number" and math.floor(age) or nil
	local now, items = time(), db.auctionator.items
	local old = items[itemID]
	if old then
		local f = Split(old, ",")
		if Num(f[2]) == math.floor(copper) and Num(f[3]) == age and now - (Num(f[1]) or 0) < AUCTIONATOR_REFRESH then
			return false
		end
	end
	items[itemID] = Base36(now) .. "," .. Base36(copper) .. "," .. Base36(age)
	return true
end

-- { t (read by CraftWise), copper, age (days, Auctionator's), label, house = "unknown" } or nil.
function M.AuctionatorExport(itemID)
	local packed = db and db.auctionator.items[itemID]
	if not packed then
		return nil
	end
	local f = Split(packed, ",")
	return { t = Num(f[1]), copper = Num(f[2]), age = Num(f[3]), label = db.auctionator.label, house = M.AUCTIONATOR_HOUSE }
end

-- Read only (#157): whether CraftWise has read any Auctionator price (an export exists).
function M.HasAuctionatorExports()
	return db ~= nil and next(db.auctionator.items) ~= nil
end

-- Read only (#157): up to `limit` item IDs of the market scope (no order).
function M.ScopeItemIDs(limit)
	local out = {}
	if not db then
		return out
	end
	for itemID in pairs(db.scope.items) do
		if type(itemID) == "number" then
			out[#out + 1] = itemID
			if limit and #out >= limit then
				break
			end
		end
	end
	return out
end

-- Every scope item with no record at the profit house gets Auctionator's price, a few per frame.
-- Items looked up elsewhere (ns.AuctionQuote) are exported when they fall back to Auctionator.
local exporting = false
function M.ExportAuctionatorScope()
	if not db or exporting or not (ns.HasAuctionator and ns.HasAuctionator()) then
		return
	end
	local house = ns.ProfitHouse and ns.ProfitHouse()
	local list = {}
	for itemID in pairs(db.scope.items) do
		local perItem = db.items[itemID]
		if type(itemID) == "number" and not (house and perItem and perItem[house]) then
			list[#list + 1] = itemID
		end
	end
	exporting = true
	Chunked(#list, AUCTIONATOR_PER_FRAME, function(i)
		local copper, age = ns.GetAuctionPrice(list[i])
		if copper then
			M.ExportAuctionator(list[i], copper, age)
		end
	end, function()
		exporting = false
	end)
end

----------------------------------------------------------------------------------------------------
-- Names, item info and the snapshot. The saved file holds item IDs; names (#90) and item info (#92:
-- quality, icon, class, subclass) come from the client, so the file (and the price site of #100) can
-- show items without the game or a third-party database.
----------------------------------------------------------------------------------------------------

local function InfoNum(v)
	return type(v) == "number" and v or nil
end

M.ITEM_INFO_FORMAT = 2

-- "q,i,c,s,t,p" in base 36; an unknown field stays empty. Negative numbers aren't expected from the
-- client; one would be stored as unknown rather than as a wrong 0.
function M.EncodeItemInfo(info, t)
	local function field(v)
		v = InfoNum(v)
		return v and v >= 0 and Base36(v) or ""
	end
	return table.concat({ field(info.q), field(info.i), field(info.c), field(info.s), field(t), field(info.p) }, ",")
end

-- { n, q, i, c, s, t, p } for an item, nil when nothing is stored. n comes from names; any field the
-- client didn't give is nil (p also in a format 1 string).
function M.ItemInfo(itemID)
	local packed = db and db.itemInfo[itemID]
	if type(packed) ~= "string" then
		return nil
	end
	local f = Split(packed, ",")
	return { n = db.names[itemID], q = Num(f[1]), i = Num(f[2]), c = Num(f[3]), s = Num(f[4]), t = Num(f[5]), p = Num(f[6]) }
end

-- When the info was read, and whether it has everything the client gives once the item is loaded
-- (the sell price comes only from a loaded item; a format 1 string has none).
local function InfoTime(packed)
	return type(packed) == "string" and Num(packed:match("^[^,]*,[^,]*,[^,]*,[^,]*,([^,]*)")) or nil
end
local function InfoComplete(packed)
	return type(packed) == "string" and packed:match("^[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,[^,]+$") ~= nil
end

-- The client's names of an item class and subclass (#120), read once a session and kept as the client
-- gives them (localized), so the site can show "Trade Goods" / "Herb" instead of enum identifiers.
local classNamesRead = {}
local function RecordClassNames(classID, subclassID)
	if classID == nil or not C_Item then
		return
	end
	local function valid(name)
		return type(name) == "string" and name ~= "" and name or nil
	end
	if not classNamesRead[classID] and C_Item.GetItemClassInfo then
		classNamesRead[classID] = true
		local name = valid(C_Item.GetItemClassInfo(classID))
		if name then
			db.classNames[classID] = name
		end
	end
	local key = classID .. ":" .. tostring(subclassID)
	if subclassID ~= nil and not classNamesRead[key] and C_Item.GetItemSubClassInfo then
		classNamesRead[key] = true
		local name = valid((C_Item.GetItemSubClassInfo(classID, subclassID)))
		if name then
			db.subclassNames[classID] = db.subclassNames[classID] or {}
			db.subclassNames[classID][subclassID] = name
		end
	end
end

-- What the client says about an item now: its name (nil when not cached) and { q, i, c, s, p }, nil
-- while the quality is unknown. hint = { q, i } from a complete full-scan row, used when the cache
-- doesn't have the item yet. Class, subclass and icon come from GetItemInfoInstant, which the client
-- answers without loading the item. The sell price comes from GetItemInfo of a loaded item, else from
-- what the client returned earlier (CraftWiseDB.sellPrices, #83); never from the bundled table.
local function ClientItemInfo(itemID, hint)
	local name, quality, texture, classID, subclassID, sellPrice
	if C_Item and C_Item.GetItemInfo then
		local r = { C_Item.GetItemInfo(itemID) }
		name, quality, texture, sellPrice, classID, subclassID = r[1], r[3], r[10], r[11], r[12], r[13]
	end
	local icon, iClass, iSubclass
	if C_Item and C_Item.GetItemInfoInstant then
		local _, _, _, _, ic, c, sc = C_Item.GetItemInfoInstant(itemID)
		icon, iClass, iSubclass = ic, c, sc
	end
	quality = InfoNum(quality) or (hint and InfoNum(hint.q))
	if type(name) ~= "string" or name == "" then
		name = nil
	end
	if quality == nil then
		return name, nil
	end
	local saved = ns.db and ns.db.sellPrices and ns.db.sellPrices[itemID]
	return name, {
		q = quality,
		i = InfoNum(icon) or InfoNum(texture) or (hint and InfoNum(hint.i)),
		c = InfoNum(iClass) or InfoNum(classID),
		s = InfoNum(iSubclass) or InfoNum(subclassID),
		p = InfoNum(sellPrice) or InfoNum(saved),
	}
end

-- Writes what the client knows now. Returns true when the info is complete (with the sell price); an
-- item known only from a full-scan row is stored without it and loaded for the rest.
local function StoreItemInfo(itemID, hint, now)
	local name, info = ClientItemInfo(itemID, hint)
	if name and db.names[itemID] == nil then
		SetName(itemID, name)
	end
	if not info then
		return false
	end
	db.itemInfo[itemID] = M.EncodeItemInfo(info, now or time())
	RecordClassNames(info.c, info.s)
	return info.p ~= nil
end

-- Every item ID with a price: per-house records (suffix variants count once) and Auctionator exports.
local function PricedItemIDs()
	local list, seen = {}, {}
	local function add(itemID)
		if type(itemID) == "number" and not seen[itemID] then
			seen[itemID] = true
			list[#list + 1] = itemID
		end
	end
	for key in pairs(db.items) do
		add(type(key) == "number" and key or ItemIDOfKey(key))
	end
	for itemID in pairs(db.auctionator.items) do
		add(itemID)
	end
	return list
end

-- infoWaiting: requested, stored when GET_ITEM_INFO_RECEIVED names it. infoQueue / inInfoQueue: not
-- requested yet. An item whose load never answers is requested again by the next pass.
local infoWaiting, infoQueue, inInfoQueue, infoQueued = {}, {}, {}, false

-- Load requests a batch at a time, as for the sell prices (#83), so thousands of items never flood
-- the client.
local function RunInfoQueue()
	infoQueued = false
	local n = 0
	while n < INFO_LOAD_BATCH and #infoQueue > 0 do
		local itemID = table.remove(infoQueue)
		inInfoQueue[itemID] = nil
		if db and not StoreItemInfo(itemID) then
			infoWaiting[itemID] = true
			ns.RequestItemData(itemID, "Market.lua info queue")
			n = n + 1
		end
	end
	if #infoQueue > 0 then
		infoQueued = true
		C_Timer.After(INFO_LOAD_SECONDS, RunInfoQueue)
	end
end

function M.OnItemInfoReceived(itemID, success)
	if job and job.pending and job.pending[itemID] and success == false then
		job.failedLoad[itemID] = true -- no such item: the load phase gives its rows up (#286)
	end
	if not (db and itemID and infoWaiting[itemID]) then
		return
	end
	infoWaiting[itemID] = nil
	if success ~= false then
		StoreItemInfo(itemID)
	end
end

-- Fills item info for every priced item that has none or whose info is older than INFO_REFRESH: from
-- the client cache (or the full-scan row in hints[itemID]) a few hundred per frame, and requests the
-- rest in batches. Runs after a full scan, on AH close and after login.
local filling, fillAgain = false, nil
function M.FillItemInfo(hints)
	if not db then
		return
	end
	if filling then
		fillAgain = fillAgain or {}
		for itemID, hint in pairs(hints or {}) do
			fillAgain[itemID] = hint
		end
		return
	end
	filling = true
	hints = hints or {}
	local list = PricedItemIDs()
	local now = time()
	Chunked(#list, INFO_PER_FRAME, function(i)
		local itemID = list[i]
		local packed = db.itemInfo[itemID]
		local t = InfoTime(packed)
		if t and now - t < INFO_REFRESH and InfoComplete(packed) then
			return
		end
		if not StoreItemInfo(itemID, hints[itemID], now) and not inInfoQueue[itemID] then
			inInfoQueue[itemID] = true
			infoQueue[#infoQueue + 1] = itemID
		end
	end, function()
		filling = false
		if not infoQueued and #infoQueue > 0 then
			RunInfoQueue()
		end
		if fillAgain then
			local again = fillAgain
			fillAgain = nil
			M.FillItemInfo(again)
		end
	end)
end

-- Names and item info of every item with a record that the client has cached now. Runs at logout,
-- so it only reads the cache and requests nothing.
local function FillNames()
	if not (db and C_Item) then
		return
	end
	local getName = C_Item.GetItemNameByID
	local now = time()
	for _, itemID in ipairs(PricedItemIDs()) do
		if db.names[itemID] == nil and getName then
			local name = getName(itemID)
			if type(name) == "string" and name ~= "" then
				SetName(itemID, name)
			end
		end
		if not InfoComplete(db.itemInfo[itemID]) then
			StoreItemInfo(itemID, nil, now)
		end
	end
end
M.FillNames = FillNames

-- What the character snapshot says about the market data: per house, the last full scan and how
-- many items have a price (with history or `last` only). The prices are in CraftWiseMarketDB.
function M.SnapshotSummary()
	if not db then
		return nil, "market data not loaded"
	end
	local houses = {}
	for houseKey, house in pairs(db.houses) do
		local h = { label = house.label, kind = house.kind, items = 0, withHistory = 0 }
		local list = db.scans[houseKey] or {}
		h.lastRecorded = list[#list] and list[#list].t or nil
		h.lastSynced, h.lastSyncedMachine = M.LastSynced(houseKey)
		for i = #list, 1, -1 do
			if list[i].kind == "full" then
				h.lastFullScan, h.lastFullScanSource = list[i].t, list[i].source
				h.lastFullScanItems, h.lastFullScanLastOnly = list[i].items, list[i].lastOnly or 0
				break
			end
		end
		houses[houseKey] = h
	end
	for _, perItem in pairs(db.items) do
		for houseKey, entry in pairs(perItem) do
			local h = houses[houseKey]
			if h then
				h.items = h.items + 1
				if not IsLastOnly(entry) then
					h.withHistory = h.withHistory + 1
				end
			end
		end
	end
	local exported, named, described = 0, 0, 0
	for _ in pairs(db.auctionator.items) do
		exported = exported + 1
	end
	for _ in pairs(db.names) do
		named = named + 1
	end
	for _ in pairs(db.itemInfo) do
		described = described + 1
	end
	return { where = "CraftWiseMarketDB", houses = houses, names = named, itemInfo = described,
		auctionator = { label = db.auctionator.label, house = M.AUCTIONATOR_HOUSE, items = exported } }
end

----------------------------------------------------------------------------------------------------
-- Read API for later phases
----------------------------------------------------------------------------------------------------

-- { status = "ok", price, days } / { status = M.TOO_LITTLE_HISTORY, days } / { status = M.NO_DATA }
function M.Typical(itemKey, house)
	local entry = db and GetEntry(itemKey, house)
	if not entry or not (entry.last or next(entry.days) or entry.raw[1]) then
		return { status = M.NO_DATA, days = 0 }
	end
	local price, days = MedianOfDays(entry.days, DayNumber(time()))
	if days < MIN_HISTORY_DAYS then
		return { status = M.TOO_LITTLE_HISTORY, days = days }
	end
	return { status = "ok", price = price, days = days }
end

-- Latest observation { t, min, qty, listings, listed }, nil when never seen. listed is false when a
-- later full scan found none of it: a raw point with no units, or `off` on a last-only entry (#90).
function M.Current(itemKey, house)
	local entry = db and GetEntry(itemKey, house)
	if not (entry and entry.last) then
		return nil
	end
	local l, latest = entry.last, entry.raw[#entry.raw]
	local absent = (latest and latest.total == 0 and latest.t >= l.t) or (l.off and l.off >= l.t)
	return { t = l.t, min = l.min, qty = l.qty, listings = l.listings, listed = not absent }
end

-- Start (unix time) of the newest day the typical has a price for, nil without history (#376): an
-- observation older than that adds nothing to the typical.
function M.NewestDayStart(itemKey, house)
	local entry = db and GetEntry(itemKey, house)
	local newest
	for day in pairs(entry and entry.days or {}) do
		if not newest or day > newest then
			newest = day
		end
	end
	return newest and newest * DAY_SECONDS or nil
end

-- Cheapest n price tiers of the latest observation with depth: { t, total, { price, qty }, ... }.
function M.Depth(itemKey, house, n)
	local entry = db and GetEntry(itemKey, house)
	local point = entry and entry.raw[#entry.raw]
	if not point then
		return nil
	end
	local depth = { t = point.t, total = point.total }
	for i = 1, math.min(#point.tiers, (n or MAX_TIERS) * 2), 2 do
		depth[#depth + 1] = { price = point.tiers[i], qty = point.tiers[i + 1] }
	end
	return depth
end

-- Items whose latest observation at a house is fresh, listed, and priced below `limitOf(itemID)` (#312).
-- Read only. Plain item keys only (no suffix variants), items with tiers only (last-only records have none).
-- maxAge: seconds since the observation; limitOf returns copper or nil (nil/0 = skip the item, nothing is
-- guessed). Returns { { itemID, t, total, tiers = { p1, q1, ... } } }, the tiers as stored (first 8 prices).
-- `off` (a later full scan didn't list it) and a `last` newer than the tiers (a browse updated only the
-- price) both skip the item: its tiers aren't what is listed now.
function M.FreshBelow(houseKey, now, maxAge, limitOf)
	local out = {}
	if not (db and houseKey) then
		return out
	end
	for itemID in pairs(M.RecordedItemIDs()) do
		local perItem = db.items[itemID]
		local stored = perItem and perItem[houseKey]
		if stored ~= nil then
			local head
			if type(stored) == "string" then
				local f = Split(stored:match("^[^|]*"), ",")
				head = { t = Num(f[1]), min = Num(f[2]), off = Num(f[5]) }
			else
				head = stored.last
			end
			if head and head.t and head.min and now - head.t <= maxAge and not (head.off and head.off >= head.t) then
				local limit = limitOf(itemID)
				if limit and limit > 0 and head.min < limit then
					local entry = GetEntry(itemID, houseKey)
					local point = entry and entry.raw[#entry.raw]
					if point and point.total > 0 and point.tiers[1] and now - point.t <= maxAge
						and entry.last and entry.last.t <= point.t + 60 then
						out[#out + 1] = { itemID = itemID, t = point.t, total = point.total, tiers = point.tiers }
					end
				end
			end
		end
	end
	return out
end

-- Houses with data for an item, faction house first, then by name: { { key, label, kind }, ... }.
function M.Houses(itemKey)
	local out = {}
	for houseKey in pairs(db and db.items[itemKey] or {}) do
		local house = db.houses[houseKey] or {}
		out[#out + 1] = { key = houseKey, label = house.label or houseKey, kind = house.kind }
	end
	table.sort(out, function(a, b)
		if (a.kind == "faction") ~= (b.kind == "faction") then
			return a.kind == "faction"
		end
		return a.label < b.label
	end)
	return out
end

-- Is there a record of this item key at this house (#350)? A table read, nothing decoded.
function M.RecordedAt(itemKey, houseKey)
	local perItem = db and db.items[itemKey]
	return perItem ~= nil and perItem[houseKey] ~= nil
end

-- Changes whenever anything is recorded at any house (a scan, search or browse; a sync merge also moves
-- M.DataVersion()). DataVersion() only moves with keys, so a second house's prices for a key already known
-- don't show in it: caches of per-house prices (#350) key on both. Walks the houses, never the items.
function M.HouseStamp()
	if not db then
		return "0"
	end
	local n, sum = 0, 0
	for _, list in pairs(db.scans) do
		n = n + #list
		local last = list[#list]
		sum = sum + (last and last.t or 0)
	end
	return n .. ":" .. sum
end

-- Units that disappeared at prices up to the typical, last 7 days. Sold or expired, never "sold".
function M.Disappeared(itemKey, house)
	local entry = db and GetEntry(itemKey, house)
	local units, today = 0, DayNumber(time())
	for day = today - WINDOW_DAYS + 1, today do
		local d = entry and entry.days[day]
		units = units + (d and d.gone or 0)
	end
	return units
end

-- Units seen leaving an item's market at one house in the last WINDOW_DAYS days, and the days that had observations
-- (#388, the demand of the craft run): { units, days }. "Observed drops" only: a cancel or an expiry looks the same, and
-- a drop is only seen between two observations, so 0 units can also mean too few scans. Read only.
function M.DropRate(itemKey, house, now)
	if not (db and GetEntry(itemKey, house)) then
		return nil
	end
	now = now or time()
	local days = 0
	for _, d in ipairs(M.DaySeries(itemKey, house, WINDOW_DAYS, now)) do
		if d.typ ~= nil then
			days = days + 1
		end
	end
	return { units = M.Disappeared(itemKey, house), days = days }
end

-- Look up › Items (#157). Read only.

-- One slice of building the index: walks up to maxKeys more keys of the saved data (all of them without
-- maxKeys). Returns true once the index is complete. A key added or removed in between starts it over.
function M.BuildIndexStep(maxKeys)
	if not db then
		return true
	end
	if index and index.items == db.items then
		return true
	end
	if not building or building.items ~= db.items then
		building = { items = db.items, byItem = {} }
	end
	local b = building
	local key = b.cursor
	for _ = 1, maxKeys or math.huge do
		local ok, nextKey = pcall(next, b.items, key)
		if not ok then
			building = nil -- the cursor key is gone: start over
			return false
		end
		key = nextKey
		if key == nil then
			for itemID, keys in pairs(b.byItem) do
				if keys[2] then
					SortKeys(itemID, keys)
				end
			end
			index, building = { items = b.items, byItem = b.byItem }, nil
			M.indexBuilds = M.indexBuilds + 1
			return true
		end
		local itemID = ItemIDOfKey(key)
		if itemID then
			local keys = b.byItem[itemID]
			if keys then
				keys[#keys + 1] = key
			else
				b.byItem[itemID] = { key }
			end
		end
	end
	b.cursor = key
	return false
end

-- Is the index complete? Callers that must not pay for building it check this and wait for it.
function M.IndexReady()
	return db ~= nil and index ~= nil and index.items == db.items
end

-- The index, built on the spot when it isn't there yet (the page builds it in slices before it asks).
local function Index()
	while not M.IndexReady() do
		M.BuildIndexStep()
	end
	return index
end

-- Changes whenever a key is added or removed, the scope grows, a stored name changes or a sync merge
-- (#241) changed prices: caches built
-- from RecordedItemIDs, InScope or StoredName stay valid while this stays equal.
function M.DataVersion()
	return indexVersion .. "." .. scopeVersion .. "." .. namesVersion .. "." .. syncVersion
end

-- The item keys recorded for an item: the plain itemID first, then its suffix variants by key. A new
-- table, so a caller may keep or change it. noBuild: nil while the index isn't built, instead of building it.
function M.ItemKeys(itemID, noBuild)
	if noBuild and not M.IndexReady() then
		return nil
	end
	local keys = db and Index().byItem[itemID]
	local out = {}
	for i, key in ipairs(keys or {}) do
		out[i] = key
	end
	return out
end

-- Every itemID with a record at any house, as the keys of a table (the value is the item's key list). One
-- table shared by all callers and changed as keys come and go: iterate it, never change it, and don't
-- keep it across frames while Market.DataVersion() moves.
function M.RecordedItemIDs()
	return db and Index().byItem or {}
end

-- The stored name of a recorded item (CraftWiseMarketDB.names), nil when none.
function M.StoredName(itemID)
	return db and db.names[itemID] or nil
end

-- Is the record at this house `last` only (an item outside the market scope, #90)? nil without a record.
function M.IsLastOnlyAt(itemKey, house)
	local perItem = db and db.items[itemKey]
	local entry = perItem and perItem[house]
	if entry == nil then
		return nil
	end
	return IsLastOnly(entry)
end

-- The last n days (oldest first, today last) at one house: { { day, typ, lo }, ... }; typ and lo nil on
-- days without data. Raw points not aggregated yet count for their day as AggregateEntry would count them.
function M.DaySeries(itemKey, house, n, now)
	n = n or WINDOW_DAYS
	local today = DayNumber(now or time())
	local entry = db and GetEntry(itemKey, house)
	local rawByDay = {}
	for _, point in ipairs(entry and entry.raw or {}) do
		local day = DayNumber(point.t)
		rawByDay[day] = rawByDay[day] or {}
		table.insert(rawByDay[day], point)
	end
	local out = {}
	for day = today - n + 1, today do
		local d = entry and entry.days[day]
		local points = rawByDay[day]
		local typ, lo = d and d.typ, d and d.lo
		if points and (not d or (d.n or 0) <= #points) then
			typ = M.DayTypical(points)
			lo = nil
			for _, p in ipairs(points) do
				local first = p.tiers[1]
				if first and (not lo or first < lo) then
					lo = first
				end
			end
		end
		out[#out + 1] = { day = day, typ = typ, lo = lo }
	end
	return out
end

----------------------------------------------------------------------------------------------------
-- Display (phase 2): price per basis and house, depth figures, thin-market flag, best house.
-- Veli's rule on #26: a cheap price at a thin house doesn't mean the item sells there or that enough
-- is there to buy, so every price comes with its depth.
----------------------------------------------------------------------------------------------------

M.NEAR_MIN_SHARE = 0.10 -- "units within +10% of min"
M.THIN_SHARE = 0.10 -- thin when the cheapest tier holds less than this share of those units
M.MIN_HISTORY_DAYS = MIN_HISTORY_DAYS
M.CHOICES = { "faction", "BootyBay", "Gadgetzan", "Everlook" } -- the profit house setting

-- Lowest and highest price seen in the last 7 days: daily aggregates plus raw points and the latest
-- browse price not aggregated yet. The high end is the dearest stored tier (phase 1's `hi`), not
-- the dearest minimum. nil when nothing was seen.
function M.Range(itemKey, house)
	local entry = db and GetEntry(itemKey, house)
	if not entry then
		return nil
	end
	local first = DayNumber(time()) - WINDOW_DAYS + 1
	local lo, hi
	local function see(price)
		if price then
			lo = (not lo or price < lo) and price or lo
			hi = (not hi or price > hi) and price or hi
		end
	end
	for day, d in pairs(entry.days) do
		if day >= first then
			see(d.lo)
			see(d.hi)
		end
	end
	for _, point in ipairs(entry.raw) do
		if DayNumber(point.t) >= first then
			for i = 1, #point.tiers, 2 do
				see(point.tiers[i])
			end
		end
	end
	if entry.last and DayNumber(entry.last.t) >= first then
		see(entry.last.min)
	end
	return lo, hi
end

-- Units listed at up to min + 10% in a depth list (pure). The second value is true when the stored
-- tiers end inside that range while more units exist: the real count is at least the first value.
function M.NearMin(depth)
	local first = depth and depth[1]
	if not first then
		return nil
	end
	local limit = first.price * (1 + M.NEAR_MIN_SHARE)
	local units, stored = 0, 0
	for _, tier in ipairs(depth) do
		stored = stored + tier.qty
		if tier.price <= limit then
			units = units + tier.qty
		end
	end
	return units, depth[#depth].price <= limit and (depth.total or stored) > stored
end

-- Thin market (spec on #26), the one definition every view uses (pure): the cheapest tier holds less
-- than one stack, or less than 10% of the units within +10% of min. `stack` is the item's stack size,
-- nil when the client hasn't said (then only the share test runs). Returns thin, reason
-- ("stack" | "share"). A partial +10% count is a lower bound, so a share verdict from it still holds.
function M.IsThin(depth, stack)
	local first = depth and depth[1]
	if not first then
		return false
	end
	if stack and first.qty < stack then
		return true, "stack"
	end
	if first.qty < M.NearMin(depth) * M.THIN_SHARE then
		return true, "share"
	end
	return false
end

-- Cheapest way to buy `need` units from a depth list (pure): { cost, unit (average, rounded up),
-- top (dearest tier used), need }, or nil when the stored tiers don't hold that many.
function M.FillBatch(depth, need)
	need = math.max(1, need or 1)
	local left, cost = need, 0
	for _, tier in ipairs(depth or {}) do
		local take = math.min(left, tier.qty)
		cost = cost + take * tier.price
		left = left - take
		if left == 0 then
			return { cost = cost, unit = math.ceil(cost / need), top = tier.price, need = need }
		end
	end
	return nil
end

-- "3 @ 2s50 · 25 @ 10s" for the cheapest n tiers (pure; money formats copper).
function M.DepthText(depth, n, money)
	local parts = {}
	for i = 1, math.min(n or #depth, #depth) do
		parts[i] = ("%d @ %s"):format(depth[i].qty, money(depth[i].price))
	end
	return table.concat(parts, " · ")
end

function M.StackSize(itemKey)
	local itemID = ItemIDOfKey(itemKey)
	local size = itemID and C_Item.GetItemMaxStackSizeByID and C_Item.GetItemMaxStackSizeByID(itemID)
	return type(size) == "number" and size > 0 and size or nil
end

-- What a listings count means: commodities (stackable) list one row per price level (in-game check
-- on PR #32), other items one row per auction. nil when the stack size isn't known yet.
function M.ListingsLabel(itemKey)
	local stack = M.StackSize(itemKey)
	if not stack then
		return nil
	end
	return stack > 1 and "price levels" or "listings"
end

-- The house a profit setting means for this character: key and label, nil when the faction
-- can't be read. choice: "faction" (own faction house) | "BootyBay" | "Gadgetzan" | "Everlook".
function M.HouseFor(choice)
	if NEUTRAL_LABELS[choice] then
		return "N:" .. choice, NEUTRAL_LABELS[choice], "neutral"
	end
	local faction = UnitFactionGroup("player")
	if faction ~= "Horde" and faction ~= "Alliance" then
		return nil
	end
	return faction:sub(1, 1), faction .. " AH", "faction"
end

function M.HouseLabel(houseKey)
	local house = db and db.houses[houseKey]
	return house and house.label or tostring(houseKey)
end

-- Has anything been recorded at this house (any scan, search or browse)?
function M.HasData(houseKey)
	return db ~= nil and db.scans[houseKey] ~= nil and db.scans[houseKey][1] ~= nil
end

function M.HasAnyData()
	if not db then
		return false
	end
	for _, list in pairs(db.scans) do
		if list[1] then
			return true
		end
	end
	return false
end

-- The cut measured at a house from own sales (phase 3), nil until then. Never assumed (decision 6).
function M.MeasuredCut(houseKey)
	local house = db and db.houses[houseKey]
	local cut = house and house.cut
	if cut and (cut.samples or 0) > 0 and cut.rate then
		return cut.rate, cut.samples
	end
	return nil
end

-- The price at one house by basis ("typical" | "current"): { copper, basis, fallback, days, t }.
-- Typical with too little history falls back to the current lowest, marked by `fallback`. The current
-- lowest only counts while the item is listed. nil, why (M.NO_DATA | M.TOO_LITTLE_HISTORY | "not listed").
function M.Quote(itemKey, house, basis)
	local current = M.Current(itemKey, house)
	local listed = current and current.listed and current.min
	if basis ~= "current" then
		local typical = M.Typical(itemKey, house)
		if typical.status == "ok" then
			return { copper = typical.price, basis = "typical", days = typical.days, t = current and current.t }
		end
		if listed then
			return { copper = current.min, basis = "current", fallback = M.TOO_LITTLE_HISTORY, days = typical.days, t = current.t }
		end
		return nil, current and "not listed" or typical.status
	end
	if listed then
		return { copper = current.min, basis = "current", t = current.t }
	end
	return nil, current and "not listed" or M.NO_DATA
end

-- Houses this character can use for an item: its own faction house and the neutral houses, faction house
-- first. Records of the other faction's house (alts) are left out.
function M.UsableHouses(itemKey)
	local own = M.HouseFor("faction")
	local out = {}
	for _, house in ipairs(M.Houses(itemKey)) do
		if house.key == own or house.key:sub(1, 2) == "N:" then
			out[#out + 1] = house
		end
	end
	return out
end

-- Everything the tooltip shows for one house.
function M.Snapshot(itemKey, house)
	local s = { key = house, label = M.HouseLabel(house), stack = M.StackSize(itemKey) }
	s.typical = M.Typical(itemKey, house)
	s.current = M.Current(itemKey, house)
	local depth = M.Depth(itemKey, house)
	if depth and depth[1] then
		s.depth = depth
		s.near, s.nearPartial = M.NearMin(depth)
		s.thin, s.thinWhy = M.IsThin(depth, s.stack)
	end
	s.lo, s.hi = M.Range(itemKey, house)
	return s
end

-- Where to buy: the house where `need` units (one craft batch) cost least, from its cheapest tiers.
-- need 1 (no recipe context) uses each house's latest lowest price. Returns
-- { key, label, cost, unit, top, need, atPrice, qty }, or nil plus the cheapest house that can't fill
-- the batch. atPrice: units at that lowest price when the latest tiers show it; qty: units listed.
function M.BestToBuy(itemKey, need)
	need = math.max(1, need or 1)
	local best, cheapest
	for _, house in ipairs(M.UsableHouses(itemKey)) do
		local current = M.Current(itemKey, house.key)
		if current and current.listed and current.min then
			local fill
			if need == 1 then
				local depth = M.Depth(itemKey, house.key)
				local first = depth and depth[1]
				fill = { cost = current.min, unit = current.min, top = current.min, need = 1,
					atPrice = first and first.price == current.min and first.qty or nil, qty = current.qty }
			else
				fill = M.FillBatch(M.Depth(itemKey, house.key), need)
			end
			if fill and (not best or fill.cost < best.cost) then
				fill.key, fill.label = house.key, house.label
				best = fill
			end
			if not cheapest or current.min < cheapest.unit then
				cheapest = { key = house.key, label = house.label, unit = current.min, qty = current.qty }
			end
		end
	end
	if best then
		return best
	end
	return nil, cheapest
end

-- Where to sell: the highest net after a measured cut. Houses whose cut isn't measured can't be
-- netted; when no house has one, the highest gross price wins and is marked cutUnverified.
-- Returns { key, label, gross, net, cut, basis, fallback, qty (units listed there now),
-- cutUnverified, unverifiedLeft } or nil.
function M.BestToSell(itemKey, basis)
	local known, unknown = nil, nil
	local unverified = 0
	for _, house in ipairs(M.UsableHouses(itemKey)) do
		local quote = M.Quote(itemKey, house.key, basis)
		if quote then
			local cut = M.MeasuredCut(house.key)
			local current = M.Current(itemKey, house.key)
			local pick = { key = house.key, label = house.label, gross = quote.copper, basis = quote.basis,
				fallback = quote.fallback, qty = current and current.listed and current.qty or 0 }
			if cut then
				pick.cut, pick.net = cut, math.floor(quote.copper * (1 - cut))
				if not known or pick.net > known.net then
					known = pick
				end
			else
				unverified = unverified + 1
				if not unknown or pick.gross > unknown.gross then
					unknown = pick
				end
			end
		end
	end
	if known then
		known.unverifiedLeft = unverified -- houses not compared because their cut is unknown
		return known
	end
	if unknown then
		unknown.cutUnverified = true
	end
	return unknown
end

----------------------------------------------------------------------------------------------------
-- /craftwise market <itemID or link>
----------------------------------------------------------------------------------------------------

function M.FormatAge(seconds)
	if seconds < 3600 then
		return ("%dm"):format(math.floor(seconds / 60))
	elseif seconds < 2 * DAY_SECONDS then
		return ("%dh"):format(math.floor(seconds / 3600))
	end
	return ("%dd"):format(math.floor(seconds / DAY_SECONDS))
end

local function PrintHouse(itemKey, house)
	local now = time()
	local current = M.Current(itemKey, house.key)
	if current then
		ns.Print(("%s: last %s, %d units%s, seen %s ago%s"):format(house.label, ns.FormatMoney(current.min), current.qty,
			current.listings and (", %d %s"):format(current.listings, M.ListingsLabel(itemKey) or "listings") or "", M.FormatAge(now - current.t),
			current.listed and "" or ", none in the latest full scan"))
	else
		ns.Print(house.label .. ": " .. M.NO_DATA)
	end
	local depth = M.Depth(itemKey, house.key, MAX_TIERS)
	if depth and depth[1] then
		local parts = {}
		for _, tier in ipairs(depth) do
			parts[#parts + 1] = ("%d @ %s"):format(tier.qty, ns.FormatMoney(tier.price))
		end
		ns.Print("  cheapest: " .. table.concat(parts, " · "))
	end
	local entry = GetEntry(itemKey, house.key)
	if entry and IsLastOnly(entry) and not M.InScope(ItemIDOfKey(itemKey)) then
		ns.Print("  history: none (outside the market scope, latest price only)")
		return
	end
	local typical = M.Typical(itemKey, house.key)
	if typical.status == "ok" then
		ns.Print(("  typical: %s (%d days)"):format(ns.FormatMoney(typical.price), typical.days))
	elseif typical.status == M.TOO_LITTLE_HISTORY then
		ns.Print(("  typical: %s (%d of %d days)"):format(M.TOO_LITTLE_HISTORY, typical.days, MIN_HISTORY_DAYS))
	end
	local gone = M.Disappeared(itemKey, house.key)
	if gone > 0 then
		ns.Print(("  disappeared in 7 days: %d units (sold or expired)"):format(gone))
	end
end

function M.Slash(arg)
	arg = arg or ""
	local itemID = tonumber(arg:match("item:(%d+)") or arg:match("^%s*(%d+)%s*$"))
	if not itemID then
		ns.Print("usage: /craftwise market <itemID or item link>")
		return
	end
	local keys = {}
	local linked = arg:match("item:") and M.ItemKey(itemID, SuffixFromLink(arg))
	if linked and db.items[linked] then
		keys[1] = linked
	else
		for key in pairs(db.items) do
			if ItemIDOfKey(key) == itemID then
				keys[#keys + 1] = key
			end
		end
		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)
	end
	-- The item's link or name (#59); a suffix variant adds its key.
	ns.WithItemNames({ itemID }, function()
		local item = ns.ItemChatText(itemID, { name = db.names[itemID] })
		local exported = M.AuctionatorExport(itemID)
		local function printExport()
			if exported then
				ns.Print(("%s: %s, read %s ago%s"):format(db.auctionator.label, ns.FormatMoney(exported.copper),
					M.FormatAge(time() - exported.t), exported.age and (", Auctionator saw it %d days ago"):format(exported.age) or ""))
			end
		end
		if not keys[1] then
			ns.Print(("%s: %s%s"):format(item, M.NO_DATA, M.InScope(itemID) and "" or " (not a recorded item)"))
			printExport()
			return
		end
		for _, key in ipairs(keys) do
			local header = item
			if key ~= itemID then
				header = ns.ItemInfoNow(itemID) and ("%s (item %s)"):format(item, tostring(key)) or ("item " .. tostring(key))
			end
			ns.Print(header .. ":")
			for _, house in ipairs(M.Houses(key)) do
				PrintHouse(key, house)
			end
		end
		printExport()
	end)
end

----------------------------------------------------------------------------------------------------
-- Sync (#241, part of #237): the market the companion downloaded from the other machine.
-- The companion writes a data addon, CraftWise_Sync (never SavedVariables), that sets one global:
--   CraftWiseSync = { v = 1, written = <unix>, machine = "<name>",
--     market = { houses, scans, names, itemInfo, classNames, subclassNames,
--                items = { [itemKey] = { [houseKey] = "<packed entry string>" } } } }
-- Entries are the packed strings of EncodeEntry. The file is read at PLAYER_LOGIN (a /reload too) and merged
-- into CraftWiseMarketDB while the loading screen is up, never in world (StartSync). It only ever adds:
--   last   the newer `t` wins (own on a tie);
--   raw    union by `t` (the same `t` is the same point), then the usual 48 h;
--   days   union; the same day on both machines keeps the aggregate with more points (n), own on a tie,
--          the same rule as the site's download (#238);
--   items outside the scope keep `last` only, as everywhere (#90);
--   houses, names, item info, class names: filled in or, for item info, the newer read wins.
-- Anything malformed is skipped, never an error. The same `written` again is skipped; running it again
-- changes nothing. Scans of the other machine are kept apart (db.syncScans): they are not own scans, so
-- "last scanned" never claims this machine scanned, and the companion doesn't send them back (no echo).
----------------------------------------------------------------------------------------------------

M.SYNC_VERSION = 1
-- The merge runs while the loading screen is up, never in world (Veli's decision on #241 after the stutter):
-- synchronously at PLAYER_LOGIN, which a /reload fires too. It may take SYNC_LOGIN_MS; what is left after that
-- (only a file with tens of thousands of entries we have never seen) is merged at PLAYER_LOGOUT, before the
-- saved file is written. Entries that equal ours cost a few string reads (Unchanged), so it is mostly this.
M.SYNC_LOGIN_MS = 2000
M.SYNC_CHECK = 8 -- entries handled between two looks at the clock
local MIN_TIME = 1600000000 -- 2020-09-13, as the site's upload checks
local syncJob
local syncStatus = { state = "none" }

local function IsCount(v)
	return type(v) == "number" and v >= 0 and v < 2 ^ 40 and v == math.floor(v)
end

local function SaneTime(t, now)
	return IsCount(t) and t >= MIN_TIME and t <= now + DAY_SECONDS
end

local function SaneLast(last, now)
	return type(last) == "table" and SaneTime(last.t, now) and IsCount(last.min) and IsCount(last.qty)
		and (last.listings == nil or IsCount(last.listings)) and (last.off == nil or IsCount(last.off))
end

-- A decoded entry from outside, with what is malformed taken out. nil when nothing usable is left.
local function SaneEntry(e, now)
	if type(e) ~= "table" or type(e.raw) ~= "table" or type(e.days) ~= "table" then
		return nil
	end
	if e.last and not SaneLast(e.last, now) then
		e.last = nil
	end
	local raw = {}
	for _, p in ipairs(e.raw) do
		local ok = SaneTime(p.t, now) and IsCount(p.total) and (p.listings == nil or IsCount(p.listings))
			and (p.m == nil or IsCount(p.m)) and #p.tiers <= MAX_TIERS * 2 and #p.tiers % 2 == 0
		local prev = 0
		for i = 1, ok and #p.tiers or 0, 2 do
			ok = ok and IsCount(p.tiers[i]) and p.tiers[i] >= prev and IsCount(p.tiers[i + 1])
			prev = p.tiers[i] or prev
		end
		if ok then
			raw[#raw + 1] = p
		end
	end
	e.raw = raw
	local firstDay, lastDay = DayNumber(MIN_TIME), DayNumber(now) + 1
	for day, d in pairs(e.days) do
		local ok = type(day) == "number" and day >= firstDay and day <= lastDay and type(d) == "table"
		for _, field in ipairs({ "lo", "qtyMax", "listMax", "n", "gone" }) do
			ok = ok and (d[field] == nil or IsCount(d[field]))
		end
		ok = ok and (d.typ == nil or type(d.typ) == "number") and (d.hi == nil or type(d.hi) == "number")
		if not ok then
			e.days[day] = nil
		end
	end
	if e.last or e.raw[1] or next(e.days) then
		return e
	end
	return nil
end

local function CopyDay(d)
	return { lo = d.lo, typ = d.typ, hi = d.hi, qtyMax = d.qtyMax, listMax = d.listMax, n = d.n, gone = d.gone }
end

-- Merges the decoded entry `theirs` into `mine` (changed in place). true when `mine` changed.
-- Points and days older than the retention are not taken in; AggregateEntry afterwards applies it to the rest.
function M.MergeEntry(mine, theirs, now)
	local changed = false
	local a, b = mine.last, theirs.last
	if b and (not a or b.t > a.t) then
		mine.last = { t = b.t, min = b.min, qty = b.qty, listings = b.listings, off = b.off }
		changed = true
	end
	local have, added = {}, false
	for _, p in ipairs(mine.raw) do
		have[p.t] = true
	end
	for _, p in ipairs(theirs.raw) do
		if p.t >= now - RAW_SECONDS and not have[p.t] then
			have[p.t] = true
			mine.raw[#mine.raw + 1] = p
			added = true
		end
	end
	if added then
		table.sort(mine.raw, function(x, y)
			return x.t < y.t
		end)
		changed = true
	end
	local oldest = DayNumber(now) - KEEP_DAYS
	for day, d in pairs(theirs.days) do
		local own = mine.days[day]
		if day >= oldest and (not own or (d.n or 0) > (own.n or 0)) then
			mine.days[day] = CopyDay(d)
			changed = true
		end
	end
	return changed
end

-- An entry text split at its two "|": last, raw, days. nil for a text that has no two.
local function Parts(s)
	local a = s:find("|", 1, true)
	local b = a and s:find("|", a + 1, true)
	if not b then
		return nil
	end
	return s:sub(1, a - 1), s:sub(a + 1, b - 1), s:sub(b + 1)
end

-- Would merging the packed entry `theirs` into the packed entry `mine` change nothing? Answered from the
-- text, without building the points and days (decoding an entry costs about 20 KB of garbage and 0.3 ms;
-- a file of 40,000 entries that mostly equal ours was the stutter of #241). It asks exactly what
-- MergeEntry would change: a newer `last`, a raw point of the last 48 h that we don't have, a day that we
-- don't have or that has fewer points here. Anything it can't read is "not sure" (false): the full merge,
-- which checks the entry, then decides.
local function Unchanged(mine, theirs, now, inScope)
	local ml, mr, md = Parts(mine)
	local tl, tr, td = Parts(theirs)
	if not (ml and tl) then
		return false
	end
	local tT = Num(tl:match("^([^,]*)"))
	local mT = Num(ml:match("^([^,]*)"))
	if tT and not (mT and mT >= tT) then
		return false
	end
	if not inScope then
		return true -- outside the scope only `last` is taken
	end
	if tr ~= "" then
		local have, prev = {}, 0
		for point in mr:gmatch("[^;]+") do
			local z = Num(point:match("^([^,]*)"))
			if not z then
				return false
			end
			prev = prev + Unzig(z)
			have[prev] = true
		end
		local cutoff, prevT = now - RAW_SECONDS, 0
		for point in tr:gmatch("[^;]+") do
			local z = Num(point:match("^([^,]*)"))
			if not z then
				return false
			end
			prevT = prevT + Unzig(z)
			if prevT >= cutoff and not have[prevT] then
				return false
			end
		end
	end
	if td ~= "" then
		local mineN, day = {}, 0
		for text in md:gmatch("[^;]+") do
			local z, n = text:match("^([^,]*),[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,([^,]*)")
			z = Num(z)
			if not z then
				return false
			end
			day = day + Unzig(z)
			mineN[day] = Num(n) or 0
		end
		local oldest = DayNumber(now) - KEEP_DAYS
		day = 0
		for text in td:gmatch("[^;]+") do
			local z, n = text:match("^([^,]*),[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,([^,]*)")
			z = Num(z)
			if not z then
				return false
			end
			day = day + Unzig(z)
			if day >= oldest and (mineN[day] == nil or (Num(n) or 0) > mineN[day]) then
				return false
			end
		end
	end
	return true
end

-- t of the `last` of a stored entry (packed or decoded) without decoding it.
local function StoredLastT(stored)
	if type(stored) == "string" then
		return Num(stored:match("^([^,|]*)"))
	end
	return stored.last and stored.last.t or nil
end

local function PutEntry(itemKey, houseKey, value)
	local perItem = db.items[itemKey]
	if not perItem then
		perItem = {}
		db.items[itemKey] = perItem
		KeyAdded(itemKey)
	end
	perItem[houseKey] = value
end

local function ValidItemKey(key)
	if type(key) == "string" and key:match("^%d+$") then
		key = tonumber(key)
	end
	if type(key) == "number" then
		return key >= 1 and key == math.floor(key) and key < 2 ^ 31 and key or nil
	end
	return type(key) == "string" and key:match("^%d+:%-?%d+$") and key or nil
end

local function ValidID(id)
	id = tonumber(id)
	return id and id >= 1 and id == math.floor(id) and id < 2 ^ 31 and id or nil
end

-- One entry of one item at one house.
local function MergeStored(job, itemKey, houseKey, packed)
	local perItem = db.items[itemKey]
	local mine = perItem and perItem[houseKey]
	if mine == packed then
		job.same = job.same + 1
		return
	end
	local now = job.now
	local theirs
	if IsLastOnly(packed) then
		local mineT = mine ~= nil and StoredLastT(mine)
		local theirT = StoredLastT(packed)
		if mineT and theirT and mineT >= theirT then
			job.skipped = job.skipped + 1
			return -- own or already merged: nothing newer, and nothing built to find out
		end
		local ok, last = pcall(PackedLast, packed)
		if not (ok and SaneLast(last, now)) then
			job.bad = job.bad + 1
			return
		end
		if mine == nil or (type(mine) == "string" and IsLastOnly(mine)) then
			PutEntry(itemKey, houseKey, M.EncodeEntry({ last = last }))
			job.changed = job.changed + 1
			return
		end
		theirs = { last = last, raw = {}, days = {} }
	else
		if type(mine) == "string" and Unchanged(mine, packed, now, db.scope.items[ItemIDOfKey(itemKey)] == true) then
			job.skipped = job.skipped + 1
			return
		end
		local ok, decoded = pcall(M.DecodeEntry, packed)
		theirs = ok and SaneEntry(decoded, now) or nil
		if not theirs then
			job.bad = job.bad + 1
			return
		end
		if not db.scope.items[ItemIDOfKey(itemKey)] then -- outside the scope: `last` only
			if not theirs.last then
				return
			end
			theirs = { last = theirs.last, raw = {}, days = {} }
		end
	end
	job.decoded = job.decoded + 1
	local entry
	if type(mine) == "table" then
		entry = mine
	elseif mine ~= nil then
		local ok, decoded = pcall(M.DecodeEntry, mine)
		if not ok then
			job.bad = job.bad + 1
			return
		end
		entry = decoded
	else
		entry = { raw = {}, days = {} }
	end
	if not M.MergeEntry(entry, theirs, now) then
		return
	end
	if not M.AggregateEntry(entry, now) and mine == nil then
		return
	end
	job.changed = job.changed + 1
	if type(mine) ~= "table" then -- an entry in use stays a table, as it was changed in place
		PutEntry(itemKey, houseKey, M.EncodeEntry(entry))
	end
end

local function MergeItem(job, key, perHouse)
	local itemKey = ValidItemKey(key)
	if not itemKey or type(perHouse) ~= "table" then
		job.bad = job.bad + 1
		return
	end
	for fileKey, packed in pairs(perHouse) do
		job.entries = job.entries + 1
		local houseKey = M.HouseKeyOf(fileKey) -- #382: a key with a realm is the realm-less house
		if type(packed) == "string" and houseKey and db.houses[houseKey] then
			local before = job.changed
			local ok = pcall(MergeStored, job, itemKey, houseKey, packed)
			if not ok then
				job.bad = job.bad + 1
			end
			job.priced = (job.priced or 0) + job.changed - before
		else
			job.bad = job.bad + 1
		end
	end
end

-- Houses are made from their key, not from the file's text: "H", "A" or "N:<Name>" (a file written before
-- #382 may still carry "<realm>|H" and the like; the realm is dropped).
local function MergeHouse(job, key, _)
	local house = M.HouseKeyOf(key)
	if not house then
		job.bad = job.bad + 1
		return
	end
	if db.houses[house] then
		return
	end
	db.houses[house] = HouseRecord(house)
	job.changed = job.changed + 1
end

local function MergeName(job, id, name)
	id = ValidID(id)
	if not id or type(name) ~= "string" or name == "" or #name > 128 then
		job.bad = job.bad + 1
	elseif db.names[id] == nil then -- the client's own name (localized) wins
		SetName(id, name)
		job.changed = job.changed + 1
	end
end

local function MergeInfo(job, id, packed)
	id = ValidID(id)
	if not id or type(packed) ~= "string"
		or not (packed:match("^%w*,%w*,%w*,%w*,%w*$") or packed:match("^%w*,%w*,%w*,%w*,%w*,%w*$")) then
		job.bad = job.bad + 1
		return
	end
	local own = db.itemInfo[id]
	local take = type(own) ~= "string"
	if not take and own ~= packed then
		if InfoComplete(own) ~= InfoComplete(packed) then
			take = InfoComplete(packed)
		else
			take = (InfoTime(packed) or 0) > (InfoTime(own) or 0)
		end
	end
	if take then
		db.itemInfo[id] = packed
		job.changed = job.changed + 1
	end
end

local function ValidName(name)
	return type(name) == "string" and name ~= "" and #name <= 64
end

local function MergeClassName(job, id, name)
	id = tonumber(id)
	if not (id and id >= 0 and id <= 65535 and ValidName(name)) then
		job.bad = job.bad + 1
	elseif db.classNames[id] == nil then
		db.classNames[id] = name
		job.changed = job.changed + 1
	end
end

local function MergeSubclassNames(job, classID, names)
	classID = tonumber(classID)
	if not (classID and classID >= 0 and classID <= 65535 and type(names) == "table") then
		job.bad = job.bad + 1
		return
	end
	for subID, name in pairs(names) do
		subID = tonumber(subID)
		if not (subID and subID >= 0 and subID <= 65535 and ValidName(name)) then
			job.bad = job.bad + 1
		else
			db.subclassNames[classID] = db.subclassNames[classID] or {}
			if db.subclassNames[classID][subID] == nil then
				db.subclassNames[classID][subID] = name
				job.changed = job.changed + 1
			end
		end
	end
end

local SCAN_KINDS = { full = true, search = true, gear = true }

local function HasScan(list, t, kind)
	for _, s in ipairs(list or {}) do
		if s.t == t and s.kind == kind then
			return true
		end
	end
	return false
end

-- Scans of the other machine, merged by t and kept apart from the own ones (db.syncScans), last 30.
-- An own scan that comes back (the site holds both machines' scans) is the same t and kind: not added.
local function MergeScans(job, fileKey, scans)
	local houseKey = M.HouseKeyOf(fileKey)
	if not (houseKey and db.houses[houseKey] and type(scans) == "table") then
		job.bad = job.bad + 1
		return
	end
	local list = db.syncScans[houseKey] or {}
	local added = false
	for _, s in ipairs(scans) do
		if type(s) == "table" and SaneTime(s.t, job.now) and SCAN_KINDS[s.kind] then
			if not (HasScan(db.scans[houseKey], s.t, s.kind) or HasScan(list, s.t, s.kind)) then
				list[#list + 1] = { t = s.t, kind = s.kind, items = IsCount(s.items) and s.items or nil,
					lastOnly = IsCount(s.lastOnly) and s.lastOnly or nil,
					source = type(s.source) == "string" and #s.source <= 32 and s.source or nil,
					machine = type(s.machine) == "string" and #s.machine <= 64 and s.machine or nil }
				added = true
			end
		else
			job.bad = job.bad + 1
		end
	end
	if added then
		table.sort(list, function(x, y)
			return x.t < y.t
		end)
		while #list > SCANS_KEPT do
			table.remove(list, 1)
		end
		db.syncScans[houseKey] = list
		job.changed = job.changed + 1
	end
end

-- Houses first (entries need them), then the entries, then the small tables.
local SYNC_STAGES = {
	{ "houses", MergeHouse }, { "items", MergeItem }, { "names", MergeName }, { "itemInfo", MergeInfo },
	{ "classNames", MergeClassName }, { "subclassNames", MergeSubclassNames }, { "scans", MergeScans },
}

local function FinishSync(job)
	syncJob = nil
	-- What it cost, kept in the saved file: same = identical text, skipped = nothing to take (read from the text),
	-- decoded = entries that had to be built; ms of work, atLogout = not finished in the loading screen (#241).
	db.sync = { written = job.written, machine = job.machine, at = time(), entries = job.entries,
		changed = job.changed, bad = job.bad, same = job.same, skipped = job.skipped, decoded = job.decoded,
		ms = math.floor(job.ms + 0.5), atLogout = job.late or nil }
	syncStatus = { state = "done", written = job.written, machine = job.machine, entries = job.entries,
		changed = job.changed, bad = job.bad, same = job.same, skipped = job.skipped, decoded = job.decoded,
		ms = db.sync.ms, atLogout = job.late }
	if job.changed > 0 then
		syncVersion = syncVersion + 1
		ns.Notify("PRICES_CHANGED", "sync")
		ns.Notify("FULL_PRICES") -- a sync brings a full price set (#345)
	end
end

-- One step: the next key of the current stage. false when every stage is done.
local function SyncStep(job)
	local stage = SYNC_STAGES[job.stage]
	if not stage then
		return false
	end
	local source = job.source[stage[1]]
	if type(source) ~= "table" then
		job.stage, job.key = job.stage + 1, nil
		return true
	end
	local ok, key, value = pcall(next, source, job.key)
	if not ok or key == nil then
		job.stage, job.key = job.stage + 1, nil
		return true
	end
	job.key = key
	local done = pcall(stage[2], job, key, value)
	if not done then
		job.bad = job.bad + 1
	end
	source[key] = nil -- the file's strings go as they are merged (clearing a field during next is allowed)
	return true
end

-- Merges until the file is done or `budgetMs` of this call are used (no budget: all of it). true when done.
local function RunSync(job, budgetMs)
	local started, n = debugprofilestop(), 0
	while SyncStep(job) do
		n = n + 1
		if budgetMs and n % M.SYNC_CHECK == 0 and debugprofilestop() - started >= budgetMs then
			job.ms = job.ms + (debugprofilestop() - started)
			return false
		end
	end
	job.ms = job.ms + (debugprofilestop() - started)
	FinishSync(job)
	return true
end

-- Reads CraftWiseSync (set by the CraftWise_Sync addon when it is installed) and merges it, at login.
-- Returns the state: "none" (no file or nothing usable), "unsupported" (another format version),
-- "unchanged" (this `written` was merged before), "done", or "partial" (the loading screen's time was used up:
-- the rest is merged at logout).
function M.StartSync()
	if not db or syncJob then
		return syncJob and "partial" or syncStatus.state
	end
	local file = _G.CraftWiseSync
	local market = type(file) == "table" and file.market
	if type(market) ~= "table" then
		syncStatus = { state = "none" }
		return "none"
	end
	if file.v ~= M.SYNC_VERSION then
		file.market = nil
		syncStatus = { state = "unsupported", v = file.v }
		return "unsupported"
	end
	local written = file.written
	if not IsCount(written) then
		file.market = nil
		syncStatus = { state = "none" }
		return "none"
	end
	if db.sync and db.sync.written == written then
		file.market = nil -- the strings are not needed again: let go of them
		syncStatus = { state = "unchanged", written = written, machine = db.sync.machine }
		return "unchanged"
	end
	file.market = nil -- the job holds it until it is merged
	local job = { source = market, stage = 1, now = time(), written = written,
		machine = type(file.machine) == "string" and #file.machine <= 64 and file.machine or nil,
		entries = 0, changed = 0, bad = 0, same = 0, skipped = 0, decoded = 0, ms = 0 }
	syncJob = job
	syncStatus = { state = "partial", written = written }
	if RunSync(job, M.SYNC_LOGIN_MS) then
		return "done"
	end
	job.late = true -- the saved file says it was finished at logout
	syncStatus.entries, syncStatus.changed, syncStatus.bad = job.entries, job.changed, job.bad
	return "partial"
end

-- At logout: what the loading screen's budget left (only with a very large first file). Runs before PackAll.
local function FinishSyncAtLogout()
	local job = syncJob
	if job then
		RunSync(job)
	end
end

-- Is a merge waiting to be finished at logout?
function M.SyncBusy()
	return syncJob ~= nil
end

-- { state, written, machine, entries, changed, bad } of the last read; for the specs and /craftwise debug.
function M.SyncStatus()
	return syncStatus
end

-- Is the companion's data add-on usable for this character (#423)? "loaded", "disabled" (it is in the AddOns
-- list but not loaded for this character: the file is never read), "missing" (not installed) or "unknown"
-- (the client gave no answer). Never enables anything: that is the player's choice in the AddOns list.
M.SYNC_ADDON = "CraftWise_Sync"
function M.SyncAddonState()
	local A = C_AddOns
	if not (A and A.DoesAddOnExist and A.IsAddOnLoaded) then
		return "unknown"
	end
	local okExists, exists = pcall(A.DoesAddOnExist, M.SYNC_ADDON)
	if not okExists then
		return "unknown"
	end
	if not exists then
		return "missing"
	end
	local okLoaded, loaded = pcall(A.IsAddOnLoaded, M.SYNC_ADDON)
	return okLoaded and loaded and "loaded" or "disabled"
end

-- At login: one chat line when CraftWise_Sync is installed but not loaded (#423), once per character until the
-- state changes (the last state warned about is kept in the character's saved data), not on every /reload.
function M.WarnSyncOff()
	local state = M.SyncAddonState()
	local char = ns.charDB
	if state ~= "disabled" then
		if char and state ~= "unknown" then
			char.syncWarned = nil -- loaded or removed: warn again if it goes off later
		end
		return false
	end
	if char and char.syncWarned == state then
		return false
	end
	if char then
		char.syncWarned = state
	end
	local notice = ns.Main and ns.Main.SyncNotice and ns.Main.SyncNotice()
	if notice then
		ns.Print(notice)
	end
	return notice ~= nil
end

-- When the companion's file was last merged into this saved data (db.sync.at, else its `written`); nil if never.
function M.SyncMergedAt()
	local sync = db and db.sync
	return sync and (sync.at or sync.written) or nil
end

-- When the other machine's last scan at a house happened and under which name, nil without one.
-- Never an own scan: LastRecorded is the own one.
function M.LastSynced(houseKey)
	local list = db and houseKey and db.syncScans[houseKey]
	local last = list and list[#list]
	return last and last.t or nil, last and last.machine or nil
end

----------------------------------------------------------------------------------------------------
-- Live sync between own characters (#356, Link.lua). The transport is Link.lua; the data side is here and
-- reuses the merge of the companion's file (#241): a batch the other character sent has the same shape as
-- CraftWiseSync.market, so MergeStored decides everything (newer `last` wins, raw points by `t`, days with
-- more points win, outside the scope `last` only) and a merged entry decodes like a recorded one.
----------------------------------------------------------------------------------------------------

-- When the own full scan at a house last finished; nil when there was none. Scans of the other character
-- (db.syncScans) never count.
function M.LastFullScan(houseKey)
	local list = db and houseKey and db.scans[houseKey]
	for i = #(list or {}), 1, -1 do
		if list[i].kind == "full" then
			return list[i].t
		end
	end
	return nil
end

-- Two realms proved connected (#366): a listed character of `other` answered a whisper from `mine`. Stored
-- both ways with the first time seen; nothing else is ever put here (no guesses, no lists from outside).
-- Returns true when a pair was new.
M.CONNECTED_MAX = 20 -- per realm; the site takes at most this many too
function M.RecordConnected(mine, other, t)
	if not db or type(mine) ~= "string" or type(other) ~= "string" or mine == other then
		return false
	end
	if mine == "" or other == "" or #mine > 64 or #other > 64 or mine:find("|", 1, true) or other:find("|", 1, true) then
		return false
	end
	t = tonumber(t) or time()
	local isNew = false
	for _, pair in ipairs({ { mine, other }, { other, mine } }) do
		local list = db.connected[pair[1]]
		if not list then
			list = {}
			db.connected[pair[1]] = list
		end
		if not list[pair[2]] then
			local n = 0
			for _ in pairs(list) do
				n = n + 1
			end
			if n < M.CONNECTED_MAX then
				list[pair[2]] = t
				isNew = true
			end
		end
	end
	return isNew
end

-- The realm pairs recorded: realm -> { otherRealm = firstSeen } (read only).
function M.Connected()
	return db and db.connected or {}
end

-- The houses recorded, house key -> house record (read only).
function M.HouseKeys()
	return db and db.houses or {}
end

-- Where a price of `t` at a house came from, when a character of another account scanned it: the name that
-- sent the scan (db.syncScans[house].machine). An entry's `last.t` is the scan's start, the scan is logged at
-- its end, so a scan logged within SYNC_SCAN_SPAN after `t` is the one. nil when an own scan fits as well
-- (can't tell) or none does.
M.SYNC_SCAN_SPAN = 7200
function M.SyncedVia(houseKey, t)
	local list = db and houseKey and t and db.syncScans[houseKey]
	if not list or #list == 0 then
		return nil
	end
	local function near(scans)
		for i = #(scans or {}), 1, -1 do
			local s = scans[i]
			if s.t >= t and s.t - t <= M.SYNC_SCAN_SPAN then
				return s
			end
		end
	end
	if near(db.scans[houseKey]) then
		return nil
	end
	local s = near(list)
	return s and s.machine or nil
end

-- t of the `last` of a packed entry (the text of one record); nil when it has none.
function M.EntryTime(packed)
	return type(packed) == "string" and StoredLastT(packed) or nil
end

-- The part of an entry the other side lacks: `last`, the raw points after `since` and the days from the day
-- of `since`. Without `since` (or for a last-only entry) the entry as it is. Decodes the same as an entry.
local function DeltaPacked(stored, since)
	if since <= 0 or IsLastOnly(stored) then
		return type(stored) == "string" and stored or M.EncodeEntry(stored)
	end
	local e = type(stored) == "string" and M.DecodeEntry(stored) or stored
	local out = { last = e.last, raw = {}, days = {} }
	for _, p in ipairs(e.raw) do
		if p.t > since then
			out.raw[#out.raw + 1] = p
		end
	end
	local first = DayNumber(since)
	for day, d in pairs(e.days) do
		if day >= first then
			out.days[day] = d
		end
	end
	return M.EncodeEntry(out)
end

local function Escape(text)
	return (text:gsub("[%%~\t]", function(c)
		return ("%%%02X"):format(c:byte())
	end))
end

function M.UnescapeText(text)
	return (text:gsub("%%(%x%x)", function(h)
		return string.char(tonumber(h, 16))
	end))
end

-- Starts a delta: everything recorded at the houses (realm-less keys, #382; `realm` is unused) with a `last` newer than the
-- house's `since` (house -> t; none: everything). Read it with M.DeltaNext. The scans are the own ones only
-- (db.scans), so what a character sent comes back to none.
function M.DeltaStart(since, realm)
	local state = { since = since or {}, realm = realm, keys = {}, at = 0, seenInfo = {}, scans = {} }
	if not db then
		return state
	end
	for houseKey, list in pairs(db.scans) do
		for _, s in ipairs(list) do
			if s.t > (state.since[houseKey] or 0) then
				state.scans[#state.scans + 1] = { houseKey, s }
			end
		end
	end
	for key in pairs(db.items) do
		state.keys[#state.keys + 1] = key
	end
	return state
end

-- Up to `maxEntries` entries of the delta as record texts (tab-separated fields, see Link.lua):
--   s <house> <t> <kind> <items> <lastOnly>   an own scan
--   e <house> <itemKey> <packed>              one entry
--   f <itemID> <packed info>                  item info of an item sent
--   n <itemID> <escaped name>                 its name
-- Returns the list and whether the delta is finished.
function M.DeltaNext(state, maxEntries)
	local out = {}
	for _, pair in ipairs(state.scans) do
		local s = pair[2]
		out[#out + 1] = ("s\t%s\t%d\t%s\t%d\t%d"):format(pair[1], s.t, s.kind, s.items or 0, s.lastOnly or 0)
	end
	state.scans = {}
	local taken = 0
	while state.at < #state.keys and taken < maxEntries do
		state.at = state.at + 1
		local key = state.keys[state.at]
		local perItem = db.items[key]
		local sent = false
		for houseKey, stored in pairs(perItem or {}) do
			local t = StoredLastT(stored)
			local since = state.since[houseKey] or 0
			if t and t > since then
				local ok, packed = pcall(DeltaPacked, stored, since)
				if ok then
					out[#out + 1] = ("e\t%s\t%s\t%s"):format(houseKey, tostring(key), packed)
					sent = true
				end
			end
		end
		taken = taken + 1
		local itemID = ItemIDOfKey(key)
		if sent and not state.seenInfo[itemID] then
			state.seenInfo[itemID] = true
			local info, name = db.itemInfo[itemID], db.names[itemID]
			if type(info) == "string" then
				out[#out + 1] = ("f\t%d\t%s"):format(itemID, info)
			end
			if type(name) == "string" and name ~= "" then
				out[#out + 1] = ("n\t%d\t%s"):format(itemID, Escape(name))
			end
		end
	end
	return out, state.at >= #state.keys
end

-- Merges what another character of the player sent (`source` has the shape of CraftWiseSync.market: houses,
-- items, names, itemInfo, scans) at once; a batch is a few dozen entries. `machine` is the sender's name,
-- kept on its scans. Returns { entries, priced (entries that changed), changed, bad }.
function M.MergeIncoming(source, machine)
	if not db then
		return { entries = 0, priced = 0, changed = 0, bad = 0 }
	end
	for _, list in pairs(source.scans or {}) do
		for _, s in ipairs(list) do
			s.machine = machine
		end
	end
	local job = { source = source, stage = 1, now = time(), entries = 0, changed = 0, bad = 0, same = 0, skipped = 0,
		decoded = 0, ms = 0, priced = 0 }
	while SyncStep(job) do
	end
	if job.changed > 0 then
		syncVersion = syncVersion + 1
		ns.Notify("PRICES_CHANGED", "sync")
	end
	return job
end

----------------------------------------------------------------------------------------------------
-- House keys without a realm (#382): data saved under "<realm>|H" and the like moves to "H", "A", "N:<Zone>".
-- Connected realms share a house, so several old keys can land on one: per item the entry with the newer
-- `last` wins; scans are merged by time (30 kept); a house record keeps the cut samples of the richer one.
-- Runs once at load (db.houseKeysV = 2). The old keys are gone afterwards; the companion and the site read
-- old keys the same way.
----------------------------------------------------------------------------------------------------

M.HOUSE_KEYS_VERSION = 2

local function MergeScanLists(into, from)
	local seen = {}
	for _, s in ipairs(into) do
		seen[s.t .. ":" .. tostring(s.kind)] = true
	end
	for _, s in ipairs(from) do
		if not seen[s.t .. ":" .. tostring(s.kind)] then
			into[#into + 1] = s
		end
	end
	table.sort(into, function(a, b)
		return (a.t or 0) < (b.t or 0)
	end)
	while #into > SCANS_KEPT do
		table.remove(into, 1)
	end
end

local function KeysOf(t)
	local keys = {}
	for key in pairs(t) do
		keys[#keys + 1] = key
	end
	return keys
end

function M.MigrateHouseKeys()
	if not db or db.houseKeysV == M.HOUSE_KEYS_VERSION then
		return false
	end
	for _, field in ipairs({ "scans", "syncScans" }) do
		local store = db[field]
		for _, key in ipairs(KeysOf(store)) do
			local house, list = M.HouseKeyOf(key), store[key]
			if house and house ~= key then
				store[key] = nil
				store[house] = store[house] or {}
				MergeScanLists(store[house], list)
			end
		end
	end
	for _, key in ipairs(KeysOf(db.houses)) do
		local record = db.houses[key]
		local house = M.HouseKeyOf(key)
		if house and house ~= key then
			db.houses[key] = nil
			local mine = db.houses[house] or HouseRecord(house)
			local theirs = type(record) == "table" and record.cut
			if theirs and (not mine.cut or (theirs.samples or 0) > (mine.cut.samples or 0)) then
				mine.cut = theirs
			end
			db.houses[house] = mine
		elseif house and type(record) == "table" then
			record.realm = nil
		end
	end
	for _, perItem in pairs(db.items) do
		local moved
		for key in pairs(perItem) do
			local house = M.HouseKeyOf(key)
			if house and house ~= key then
				moved = moved or {}
				moved[#moved + 1] = key
			end
		end
		for _, key in ipairs(moved or {}) do
			local house = M.HouseKeyOf(key)
			local stored = perItem[key]
			perItem[key] = nil
			local mine = perItem[house]
			if mine == nil or (StoredLastT(stored) or 0) > (StoredLastT(mine) or 0) then
				perItem[house] = stored
			end
		end
	end
	if db.ownScan and db.ownScan.house then
		db.ownScan.house = M.HouseKeyOf(db.ownScan.house) or db.ownScan.house
	end
	local auctions = type(db.auctions) == "table" and db.auctions.chars
	for _, c in pairs(auctions or {}) do
		c.ownedHouse = M.HouseKeyOf(c.ownedHouse) or c.ownedHouse
		for _, a in ipairs(c.list or {}) do
			a.h = M.HouseKeyOf(a.h) or a.h
		end
	end
	db.houseKeysV = M.HOUSE_KEYS_VERSION
	return true
end

----------------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------------

ns.Listen("DB_READY", function()
	CraftWiseMarketDB = CraftWiseMarketDB or {}
	db = CraftWiseMarketDB
	DropIndex()
	db.v = db.v or 1
	db.houses = db.houses or {}
	db.scans = db.scans or {}
	db.syncScans = db.syncScans or {}
	db.connected = type(db.connected) == "table" and db.connected or {}
	db.ownScan = type(db.ownScan) == "table" and db.ownScan or {}
	db.items = db.items or {}
	db.cutSamples = db.cutSamples or {}
	db.scope = db.scope or {}
	db.scope.items = db.scope.items or {}
	db.scope.skillLines = db.scope.skillLines or {}
	db.names = db.names or {}
	db.itemInfo = db.itemInfo or {}
	db.itemInfoV = M.ITEM_INFO_FORMAT
	db.classNames = db.classNames or {}
	db.subclassNames = db.subclassNames or {}
	db.auctionator = db.auctionator or {}
	db.auctionator.source = "auctionator"
	db.auctionator.house = M.AUCTIONATOR_HOUSE
	db.auctionator.label = ns.AUCTIONATOR_LABEL or "Auctionator (house unknown)"
	db.auctionator.items = db.auctionator.items or {}
	pcall(M.MigrateHouseKeys)
end)

ns.Listen("RECIPES_CHANGED", M.RefreshScope)

ns.On("PLAYER_LOGIN", function()
	M.RefreshScope()
	-- The loading screen is up: merge the other machine's file now, not in world (#241).
	pcall(ns.Timed("Market: sync merge (login)", M.StartSync))
	M.WarnSyncOff()
	ScanBags()
	M.Prune()
	C_Timer.NewTimer(AUCTIONATOR_LOGIN_DELAY, M.ExportAuctionatorScope)
	C_Timer.NewTimer(AUCTIONATOR_LOGIN_DELAY, function()
		M.FillItemInfo()
	end)
end)
-- Names first, as a normal handler; packing last (#105): handlers loaded after Market read prices at
-- logout (the snapshot values fishing catches), and a read unpacks the entry it touches.
ns.On("PLAYER_LOGOUT", function()
	pcall(ns.Timed("Market: sync merge (logout)", FinishSyncAtLogout))
	pcall(FillNames)
end)
ns.OnLast("PLAYER_LOGOUT", PackAll)
ns.On("BAG_UPDATE_DELAYED", ScanBags)
ns.On("BANKFRAME_OPENED", ScanBank)
ns.On("PLAYERBANKSLOTS_CHANGED", ScanBank)
ns.On("CHAT_MSG_LOOT", OnLoot)

ns.On("AUCTION_HOUSE_SHOW", function()
	if not db then
		return
	end
	local houseKey, house = M.DetectHouse()
	currentHouse = houseKey
	if houseKey then
		db.houses[houseKey] = db.houses[houseKey] or house
	end
	ns.Notify("AH_STATE_CHANGED", true)
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
	if not db then
		return
	end
	if settleTimer then
		settleTimer:Cancel()
	end
	FlushSearches()
	currentHouse = nil
	if own.state == "ready" or own.state == "requested" or own.state == "waiting" or own.state == "reading"
		or own.state == "loading" then
		OwnFail("closed") -- a scan being stored goes on: the rows were all read
	end
	ns.Notify("AH_STATE_CHANGED", false)
	if job and (job.phase == "read" or job.phase == "load") then
		job.aborted = true
		job = nil
	end
	if not job then -- a scan still being stored prunes when it finishes
		M.Prune()
	end
	M.ExportAuctionatorScope() -- Auctionator's own scans during the visit changed its prices
	M.FillItemInfo() -- items a search or browse list added
end)
ns.On("GET_ITEM_INFO_RECEIVED", function(_, itemID, success)
	M.OnItemInfoReceived(itemID, success)
end)
ns.On("ITEM_DATA_LOAD_RESULT", function(_, itemID, success)
	if job and job.pending and job.pending[itemID] and success == false then
		job.failedLoad[itemID] = true
	end
end)

ns.On("REPLICATE_ITEM_LIST_UPDATE", OnReplicateList)
ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", function() OnThrottleEvent("sent") end)
ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED", function() OnThrottleEvent("queued") end)
ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", function() OnThrottleEvent("dropped") end)
ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", function() OnThrottleEvent("response") end)
ns.On("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", function()
	if own.state == "ready" then
		M.SendWhenReady()
	end
end)
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", OnCommoditySearch)
ns.On("COMMODITY_SEARCH_RESULTS_ADDED", OnCommoditySearch)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", OnItemSearch)
ns.On("ITEM_SEARCH_RESULTS_ADDED", OnItemSearch)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", OnBrowseUpdated)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnBrowseAdded)
