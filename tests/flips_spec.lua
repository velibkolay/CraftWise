-- The AH → vendor flips are gone (#475): no flip check, toast, basket lines or Auctionator list, and what earlier versions
-- saved for them is cleared once. The history of what past flips earned stays (flip_profit_spec.lua).
local NOW = 1794000000
local HORDE = "H"
local CLOTH, SILK, JUNKY, FREE = 100, 200, 300, 400

local function Load(opts)
	local ns, stub = LoadAddon(opts)
	stub.clock = NOW
	time = function() return stub.clock end
	stub.items[CLOTH] = { name = "Linen Cloth", sellPrice = 100 }
	stub.items[SILK] = { name = "Silk Cloth", sellPrice = 1000 }
	stub.items[JUNKY] = { name = "Odd Thing" } -- sellPrice unknown
	stub.items[FREE] = { name = "Worthless Thing", sellPrice = 0 }
	return ns, stub, ns.Main
end

-- o.tiers = { p1, q1, ... } ascending, o.total; o.t = when seen; o.off = a later full scan found none;
-- o.lastT = `last.t` when a browse updated only the price later; o.packed = store it as the saved string.
local function Seed(ns, itemID, o)
	local db = CraftWiseMarketDB
	local t = o.t or NOW
	local entry = { raw = { { t = t, total = o.total or 0, listings = 1, tiers = o.tiers } }, days = {},
		last = { t = o.lastT or t, min = o.tiers[1], qty = o.total, listings = 1, off = o.off } }
	db.items[itemID] = db.items[itemID] or {}
	db.items[itemID][HORDE] = o.packed and ns.Market.EncodeEntry(entry) or entry
	db.houses[HORDE] = db.houses[HORDE] or { realm = "PvP", kind = "faction", faction = "Horde", label = "Horde AH" }
	db.scans[HORDE] = { { t = NOW, kind = "scan", items = 1, source = "ui" } }
end

----------------------------------------------------------------------------------------------- Market

it("Market.FreshBelow: this scan's listings at the house only; stale, off, newer-price-only, no tiers are skipped", function()
	local ns = Load()
	Seed(ns, CLOTH, { tiers = { 40, 5 }, total = 5 })
	Seed(ns, SILK, { tiers = { 500, 2 }, total = 2, packed = true })
	Seed(ns, JUNKY, { tiers = { 5, 1 }, total = 1, t = NOW - 3600 }) -- stale
	Seed(ns, FREE, { tiers = { 5, 1 }, total = 1, off = NOW + 5 }) -- a later scan didn't list it
	Seed(ns, 500, { tiers = { 5, 1 }, total = 1, lastT = NOW + 600 }) -- a browse updated only the price later
	Seed(ns, 501, { tiers = { 5000, 1 }, total = 1 }) -- above the limit
	CraftWiseMarketDB.items[502] = { [HORDE] = ns.Market.EncodeEntry({ last = { t = NOW, min = 5, qty = 1, listings = 1 }, raw = {}, days = {} }) }
	CraftWiseMarketDB.items[CLOTH]["A"] = CraftWiseMarketDB.items[CLOTH][HORDE] -- another house: never read
	local rows = ns.Market.FreshBelow(HORDE, NOW + 10, 1800, function(id) return id == 501 and 100 or 1100 end)
	table.sort(rows, function(a, b) return a.itemID < b.itemID end)
	local ids = {}
	for _, r in ipairs(rows) do ids[#ids + 1] = r.itemID end
	eq(table.concat(ids, ","), "100,200", "last-only records have no tiers: not read")
	eq(rows[1].tiers[1], 40); eq(rows[2].tiers[1], 500); eq(rows[2].total, 2)
	eq(#ns.Market.FreshBelow("N:BootyBay", NOW, 1800, function() return 1100 end), 0, "no data at that house")
end)

----------------------------------------------------------------------------------------------- no flips

local function Scan(ns, stub)
	stub.clock = stub.clock + 10
	ns.Notify("FULL_PRICES"); ns.Notify("FULL_PRICES")
	stub.RunTimers()
end

it("Loops: items listed below the vendor price give no toast, no basket line and no flip section", function()
	local ns, stub, M = Load()
	Seed(ns, CLOTH, { tiers = { 40, 5, 90, 10 }, total = 15 }) -- far below the vendor price (100)
	Scan(ns, stub)
	eq(#ns.LootToast.Lines(), 0)
	eq(ns.Basket.Flips, nil); eq(ns.Basket.SetFlips, nil); eq(ns.Loops.FlipCheck, nil); eq(ns.Loops.RunFlips, nil)
	local plan = ns.Basket.Plan()
	eq(plan.flips, nil)
	eq(#M.BasketPage.Rows(plan), 0)
	eq(M.BasketPage.Hero(plan).name, M.DASH, "an empty basket: no flip hero")
	eq(ns.db.flips, nil); eq(ns.db.flipNotice, nil)
end)

it("Make > Basket and the AH lines ignore a flips section an older version saved", function()
	local ns, stub, M = Load({ savedDB = { flips = { t = NOW, items = { { itemID = CLOTH, units = 15, atLeast = false, profit = 400,
		price = 40, sell = 100, maxUnit = 99 } } }, flipNotice = { [CLOTH] = { profit = 400 } } } })
	local plan = ns.Basket.Plan()
	eq(#M.BasketPage.Rows(plan), 0, "no flip rows")
	eq(#ns.AHBuy.Lines(), 0, "no flip lines at the AH")
	eq(ns.db.flips, nil, "and the saved section is dropped")
end)

it("Cleanup: the saved leftovers of the craft list and the flips are cleared once; everything else stays", function()
	local saved = {
		flips = { t = NOW, items = {} }, flipNotice = { [CLOTH] = { profit = 1 } }, flipDismissed = { [CLOTH] = 1 },
		flipRecent = { [CLOTH] = { held0 = 0, t = NOW } },
		flipMarked = { [CLOTH] = true }, flipNoMark = { [SILK] = true }, junk = { [CLOTH] = true },
		snipe = { { itemID = SILK, max = 500 } }, snipeNotice = { [SILK] = { price = 400 } }, loopNotice = { [7] = { profit = 5 } },
		settings = { flipAlert = false, flipAlertMin = 300, flipEachMin = 50, flipJunk = false, flipList = false,
			craftListPos = { point = "TOPLEFT", relPoint = "BOTTOMLEFT", x = 1, y = 2 }, snipeAlert = false, loopAlertMin = 7,
			ahPanel = { closed = true, sections = { flips = false, snipes = true } } },
	}
	local ns = Load({ savedDB = saved })
	local db = ns.db
	for _, k in ipairs({ "flips", "flipNotice", "flipDismissed", "flipRecent" }) do eq(db[k], nil, k) end
	for _, k in ipairs({ "flipAlert", "flipAlertMin", "flipEachMin", "flipJunk", "flipList", "craftListPos" }) do eq(db.settings[k], nil, k) end
	-- what is not theirs is untouched: the junk marks of items already bought, the snipe list, the other settings
	eq(db.flipMarked[CLOTH], true); eq(db.flipNoMark[SILK], true); eq(db.junk[CLOTH], true)
	eq(db.snipe[1].max, 500); eq(db.snipeNotice[SILK].price, 400); eq(db.loopNotice[7].profit, 5)
	eq(db.settings.snipeAlert, false); eq(db.settings.loopAlertMin, 7); eq(db.settings.ahPanel.closed, true)
	-- the AH panel's "Flips" section is the "Basket" section now, and keeps its open/closed choice
	eq(db.settings.ahPanel.sections.flips, nil); eq(db.settings.ahPanel.sections.basket, false); eq(db.settings.ahPanel.sections.snipes, true)
	-- the defaults of a new install do not carry them
	local fresh = Load()
	for _, k in ipairs({ "flipAlert", "flipAlertMin", "flipJunk", "flipList", "craftListPos" }) do eq(fresh.db.settings[k], nil, k) end
end)

----------------------------------------------------------------------------------------------- the Auctionator list

-- An Auctionator with its shopping lists: lists[name] = { search strings }. manager = true adds the list manager
-- (GetIndexForName, Delete); without it only API v1 is there.
local function Auctionator_(stub, lists, manager)
	stub.EnableAuctionator()
	local calls = {}
	Auctionator.API.v1.ConvertToSearchString = function(_, term) return term.searchString end
	Auctionator.API.v1.CreateShoppingList = function(caller, name, strings)
		calls[#calls + 1] = { "create", name, #strings }
		lists[name] = strings
	end
	if manager then
		Auctionator.Shopping = { ListManager = {
			GetIndexForName = function(_, name) return lists[name] and 1 or nil end,
			Delete = function(_, name) calls[#calls + 1] = { "delete", name }; lists[name] = nil end,
		} }
	end
	return calls
end

local function Lists()
	return { ["CraftWise vendor flips"] = { "Linen Cloth" }, ["CraftWise basket"] = { "Silk Cloth" }, ["My list"] = { "Thing" } }
end

it("Auctionator list: the old \"CraftWise vendor flips\" list is deleted once; no other list is touched", function()
	local lists = Lists()
	local ns, stub = Load({ savedDB = { flipListMade = true } })
	local calls = Auctionator_(stub, lists, true)
	stub.Fire("PLAYER_LOGIN")
	eq(lists["CraftWise vendor flips"], nil)
	eq(lists["CraftWise basket"][1], "Silk Cloth"); eq(lists["My list"][1], "Thing")
	eq(#calls, 1); eq(calls[1][1], "delete"); eq(ns.db.flipListMade, nil, "done: it is not tried again")
	stub.Fire("PLAYER_LOGIN")
	eq(#calls, 1, "once")
end)

it("Auctionator list: without the list manager the list is emptied through API v1, only that one", function()
	local lists = Lists()
	local ns, stub = Load({ savedDB = { flipListMade = true } })
	local calls = Auctionator_(stub, lists, false)
	stub.Fire("PLAYER_LOGIN")
	eq(#calls, 1); eq(calls[1][1], "create"); eq(calls[1][2], "CraftWise vendor flips"); eq(calls[1][3], 0)
	eq(#lists["CraftWise vendor flips"], 0); eq(lists["CraftWise basket"][1], "Silk Cloth"); eq(lists["My list"][1], "Thing")
	eq(ns.db.flipListMade, nil)
end)

it("Auctionator list: a list the player already deleted is not made again", function()
	local lists = Lists(); lists["CraftWise vendor flips"] = nil
	local ns, stub = Load({ savedDB = { flipListMade = true } })
	local calls = Auctionator_(stub, lists, true)
	stub.Fire("PLAYER_LOGIN")
	eq(#calls, 0); eq(ns.db.flipListMade, nil)
end)

it("Auctionator list: never made by us (no flipListMade): Auctionator's lists are not touched, even one of that name", function()
	local lists = Lists()
	local ns, stub = Load({ savedDB = {} })
	local calls = Auctionator_(stub, lists, true)
	stub.Fire("PLAYER_LOGIN")
	eq(#calls, 0); eq(lists["CraftWise vendor flips"][1], "Linen Cloth")
end)

it("Auctionator list: Auctionator absent at login keeps the mark; the next session with Auctionator removes the list", function()
	local ns, stub = Load({ savedDB = { flipListMade = true } })
	stub.Fire("PLAYER_LOGIN") -- no Auctionator: no error
	eq(ns.db.flipListMade, true)
	local lists = Lists()
	local ns2, stub2 = Load({ savedDB = ns.db })
	local calls = Auctionator_(stub2, lists, true)
	stub2.Fire("PLAYER_LOGIN")
	eq(lists["CraftWise vendor flips"], nil); eq(ns2.db.flipListMade, nil); eq(#calls, 1)
end)

it("Auctionator list: a failing Delete falls back to emptying the list", function()
	local lists = Lists()
	local ns, stub = Load({ savedDB = { flipListMade = true } })
	local calls = Auctionator_(stub, lists, true)
	Auctionator.Shopping.ListManager.Delete = function() error("boom") end
	stub.Fire("PLAYER_LOGIN")
	eq(#lists["CraftWise vendor flips"], 0); eq(lists["My list"][1], "Thing"); eq(ns.db.flipListMade, nil)
end)

