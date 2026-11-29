-- Sample data for the UI preview (#441): the recipes, reagents, skill requirements, thresholds, vendor and sell
-- prices are the client's own, from CraftWise's bundled data (Data/Recipes.lua, Thresholds.lua, Sources.lua,
-- Vendor.lua), the item names of web/public/data/itemnames.json and the item qualities of ItemSparse
-- (ctx.itemQuality). What the client does not say is made up by a fixed rule so every render is the same: AH
-- prices, units sold a day, the auctions and the bags. The character is learned in a recipe only when its
-- required skill is at most SKILL. No real player, character or guild names.
--
-- The fixture is a function: Fixture(ctx) with ctx = { ns, stub, Layer, itemNames } run after the addon
-- loaded. Screens may ask for more with ctx.fixture.* (see screens.lua).
local NOW = 1795000000 -- 2026-11-18 11:06 UTC
local DAY = 86400
local HORDE = "H"
local PROF = 165 -- Leatherworking, a skill line the bundled data knows
local SKILL, MAXSKILL = 140, 150

local function Fixture(ctx)
	local ns, stub = ctx.ns, ctx.stub
	local names = ctx.itemNames or {}
	local out = { now = NOW, profession = PROF }
	stub.clock = NOW
	time = function(t)
		if t then return os.time(t) end
		return NOW
	end
	stub.names.player, stub.surnames.player = "Sampler", "Example"
	stub.money = 1234567
	stub.class = "WARRIOR"
	stub.level = 34
	stub.EnableAuctionator()

	-- Known recipes: Leatherworking recipes with a name, named reagents and an icon (when the runner knows the
	-- icons), whose required skill the character has. The requirement is the client's (ns.RequiredSkills, else the
	-- skill of the item that teaches it); a recipe without one counts as known from its yellow threshold.
	local icons = ctx.iconIDs or {}
	local useIcons = next(icons) ~= nil
	local ids = {}
	for id, r in pairs(ns.RecipeData) do
		if r.skillLine == PROF and r.output and r.output.itemID and names[tostring(r.output.itemID)] and ns.Thresholds[id] then
			local ok = not useIcons or icons[r.output.itemID] ~= nil
			for _, rg in ipairs(r.reagents) do
				ok = ok and names[tostring(rg.itemID)] ~= nil
			end
			local thr = ns.Thresholds[id]
			local req = ns.RequiredSkills[id] or (ns.SourceData[id] and ns.SourceData[id].skill)
			if ok and thr[1] >= 30 and (req and req <= SKILL or not req and thr[1] <= SKILL) then
				ids[#ids + 1] = id
			end
		end
	end
	table.sort(ids)
	local picked = {}
	local step = math.max(1, #ids / 17)
	local i = 1
	while math.floor(i) <= #ids and #picked < 17 do
		picked[#picked + 1] = ids[math.floor(i)]
		i = i + step
	end

	local function sellOf(id) return ns.ItemSellPrices[id] or 0 end
	local function hash(id) return ((id * 2654435761) % 4294967296) / 4294967296 end
	-- AH price of a reagent: what a vendor charges when one sells it; else the client's sell price times a
	-- hashed factor of 3 to 12.
	local function price(id)
		if ns.VendorPrices[id] then return ns.VendorPrices[id] end
		return math.max(20, math.floor(math.max(sellOf(id), 5) * (3 + 9 * hash(id))))
	end

	local recipes = {}
	local seen = {}
	for n, id in ipairs(picked) do
		local r = ns.RecipeData[id]
		local o = r.output.itemID
		local reagents = {}
		for _, rg in ipairs(r.reagents) do
			reagents[#reagents + 1] = { rg.itemID, rg.quantity }
			stub.items[rg.itemID] = stub.items[rg.itemID] or { name = names[tostring(rg.itemID)], sellPrice = ns.ItemSellPrices[rg.itemID],
				quality = (ctx.itemQuality or {})[rg.itemID] }
			seen[rg.itemID] = true
		end
		stub.items[o] = { name = names[tostring(o)], quality = (ctx.itemQuality or {})[o] or 1, sellPrice = ns.ItemSellPrices[o] }
		local learned = true
		local thr = ns.Thresholds[id]
		local diff = SKILL < thr[1] and 0 or (SKILL < (thr[1] + thr[2]) / 2) and 1 or (SKILL < thr[2]) and 2 or 3
		recipes[id] = { info = { name = names[tostring(o)], learned = learned, relativeDifficulty = learned and diff or nil },
			schematic = stub.Schematic(reagents, o, math.max(1, math.floor(r.output.quantity or 1))) }
		out.recipes = out.recipes or {}
		out.recipes[#out.recipes + 1] = id
	end
	stub.profession = { id = PROF, name = "Leatherworking", skill = SKILL, max = MAXSKILL, recipes = recipes }
	stub.Fire("TRADE_SKILL_SHOW")
	ns.db.settings.includeUnlearned = false

	-- Prices: reagents by the rule, products at a margin that cycles from a loss to a good profit.
	local factors = { 2.1, 1.55, 1.2, 0.9, 1.8, 1.35, 2.6, 1.1, 1.7, 0.8, 1.45, 3.0 }
	local db = CraftWiseMarketDB
	db.houses[HORDE] = db.houses[HORDE] or { realm = "Example", kind = "faction", faction = "Horde", label = "Horde AH", cut = { samples = 0 } }
	db.scans[HORDE] = { { t = NOW - 2400, kind = "full", items = 900, source = "ui" } }
	local function seed(itemID, typ, qty, goneRate, shortHistory)
		local today = math.floor(NOW / DAY)
		local days = {}
		for d = 0, (shortHistory and 0 or 6) do
			local v = math.max(1, math.floor(typ * (1 + (((itemID + d * 7) % 9) - 4) / 40)))
			days[today - d] = { lo = math.floor(v * 0.9), typ = v, hi = math.floor(v * 1.15), n = 3,
				gone = goneRate and math.max(0, goneRate + ((itemID + d * 5) % 7) - 3) or nil }
		end
		db.items[itemID] = db.items[itemID] or {}
		db.items[itemID][HORDE] = { raw = { { t = NOW - 2400, total = qty or 60, tiers = { typ, qty or 60 } } }, days = days,
			last = { t = NOW - 2400, min = typ, qty = qty or 60 } }
		stub.ah[itemID] = typ
		stub.ahAge[itemID] = 0
	end
	for id in pairs(seen) do
		seed(id, price(id), 400)
	end
	for n, id in ipairs(picked) do
		local r = ns.RecipeData[id]
		local cost = 0
		for _, rg in ipairs(r.reagents) do
			cost = cost + price(rg.itemID) * rg.quantity
		end
		local ahPrice = math.max(math.floor(cost * factors[(n - 1) % #factors + 1]) + 80, sellOf(r.output.itemID))
		-- units gone a day: a fixed rule per item; every fifth product has one day of history only (the page shows its dash)
		local rate = 2 + (r.output.itemID * 7) % 23
		seed(r.output.itemID, ahPrice, 6 + (n * 7) % 40, rate, n % 5 == 0)
	end
	ns.db.vendor = ns.db.vendor or {}
	-- A character that has sold at the house has measured its cut: 5 %, the same as the confirmed faction cut.
	db.houses[HORDE].cut = { samples = 14, rate = 0.05 }
	stub.Fire("PLAYER_LOGIN")
	stub.Fire("PLAYER_ENTERING_WORLD", true, false)

	-- Products and reagents the screens show.
	out.products = {}
	for n, id in ipairs(picked) do
		if true then out.products[#out.products + 1] = ns.RecipeData[id].output.itemID end
	end
	local reagentIDs = {}
	for id in pairs(seen) do reagentIDs[#reagentIDs + 1] = id end
	table.sort(reagentIDs)
	out.reagents = reagentIDs

	-- Auctions: a few sold, listed and returning (the Sell > Auctions page).
	local list = ns.Auctions.List()
	local function add(rec)
		rec.id = #list + 1
		rec.h = HORDE
		rec.unit = math.floor((stub.ah[rec.i] or 100) * (0.96 + 0.02 * (rec.id % 4))) -- listed near the AH price
		rec.dep = math.max(1, math.floor(rec.unit * rec.q * 0.015))
		list[#list + 1] = rec
	end
	local p = out.products
	local function nm(id) return stub.items[id] and stub.items[id].name end
	add({ i = p[1], n = nm(p[1]), q = 1, unit = 0, dep = 640, st = "sold", soldT = NOW - 1500 })
	add({ i = p[2], n = nm(p[2]), q = 1, unit = 0, dep = 640, st = "sold", soldT = NOW - 900 })
	add({ i = p[3], n = nm(p[3]), q = 2, unit = 0, dep = 320, st = "active", exp = NOW + 11 * 3600 })
	add({ i = p[4], n = nm(p[4]), q = 1, unit = 0, dep = 640, st = "active", exp = NOW + 5 * 3600 })
	add({ i = p[5], n = nm(p[5]), q = 1, unit = 0, dep = 320, st = "active", exp = NOW + 22 * 3600 })
	add({ i = p[6], n = nm(p[6]), q = 1, unit = 0, dep = 320, st = "expired", expT = NOW - 600 })

	out.sold = list[1] -- the first sold auction: the sale alert shows this one

	-- The owned list the client gave when the character last looked at its auctions.
	stub.owned = {}
	for _, rec in ipairs(list) do
		if rec.st == "active" then
			stub.owned[#stub.owned + 1] = { auctionID = rec.id, itemKey = { itemID = rec.i }, quantity = rec.q, buyoutAmount = rec.unit * rec.q,
				status = 0, timeLeftSeconds = rec.exp - NOW }
		end
	end
	stub.ownedFull = true
	stub.Fire("OWNED_AUCTIONS_UPDATED")

	-- Bags: some products, reagents and a grey item.
	local slots = {}
	local function put(id, count, quality, bound) slots[#slots + 1] = { itemID = id, stackCount = count, quality = quality or (stub.items[id] and stub.items[id].quality) or 1, isBound = bound } end
	put(p[7], 1); put(p[8], 1, nil, true); put(reagentIDs[1], 18); put(reagentIDs[2], 20); put(reagentIDs[3], 7); put(p[9], 2)
	put(reagentIDs[4], 12); put(p[10], 1); put(reagentIDs[5], 5)
	stub.items[2589] = { name = "Linen Cloth", sellPrice = ns.ItemSellPrices[2589] }
	put(2589, 31, 1)
	stub.items[2592] = { name = names["2592"], sellPrice = ns.ItemSellPrices[2592] }
	put(2592, 14, 1)
	stub.bags[0] = slots
	-- A second bag holds the reagents of the known recipes (three crafts' worth), so the best craft is makeable.
	local held, second = {}, {}
	for n, id in ipairs(picked) do
		if true then
			for _, rg in ipairs(ns.RecipeData[id].reagents) do
				held[rg.itemID] = math.max(held[rg.itemID] or 0, rg.quantity * 3)
			end
		end
	end
	local heldIDs = {}
	for id in pairs(held) do heldIDs[#heldIDs + 1] = id end
	table.sort(heldIDs)
	for _, id in ipairs(heldIDs) do
		local left = held[id]
		while left > 0 do
			local n = math.min(left, 20)
			second[#second + 1] = { itemID = id, stackCount = n, quality = 1 }
			left = left - n
		end
	end
	stub.bags[1] = second
	for _, sl in ipairs(second) do stub.counts[sl.itemID] = (stub.counts[sl.itemID] or 0) + sl.stackCount end
	for _, s in ipairs(slots) do stub.counts[s.itemID] = (stub.counts[s.itemID] or 0) + s.stackCount end
	stub.ah[2589] = 55; stub.ah[2592] = 140
	stub.Fire("BAG_UPDATE")
	stub.Fire("PLAYER_ENTERING_WORLD", true, false)
	if ns.Notify then ns.Notify("PRICES_CHANGED") end
	return out
end

return Fixture
