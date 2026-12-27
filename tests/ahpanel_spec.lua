-- The CraftWise panel next to the auction house (#328): the snipe list and the basket's AH lines, what a basket line
-- costs at the market price. The flips are gone (#475). Display only: nothing here searches or buys.
local NOW = 1794000000
local HORDE = "H"
local CLOTH, SILK, SWORD, GEM = 100, 200, 300, 400

local function Setup()
	local ns, stub = LoadAddon()
	stub.clock = NOW
	time = function() return stub.clock end
	stub.items[CLOTH] = { name = "Linen Cloth", sellPrice = 100 }
	stub.items[SILK] = { name = "Silk Cloth", sellPrice = 1000 }
	stub.items[SWORD] = { name = "Test Sword", sellPrice = 0 }
	stub.items[GEM] = { name = "Test Gem", sellPrice = 0 }
	AuctionHouseFrame = CreateFrame("Frame", "AuctionHouseFrame")
	stub.Fire("AUCTION_HOUSE_SHOW")
	return ns, stub
end

local function Seed(ns, itemID, tiers, total)
	local db = CraftWiseMarketDB
	local entry = { raw = { { t = NOW, total = total, listings = 1, tiers = tiers } }, days = {},
		last = { t = NOW, min = tiers[1], qty = total, listings = 1 } }
	db.items[itemID] = db.items[itemID] or {}
	db.items[itemID][HORDE] = entry
	db.houses[HORDE] = db.houses[HORDE] or { realm = "PvP", kind = "faction", faction = "Horde", label = "Horde AH" }
end

----------------------------------------------------------------------------------------------- maths

it("BasketLine: the quantity at the market price, marked as one price for all; without a price no figure", function()
	local ns = LoadAddon()
	local b = ns.Loops.BasketLine(3, 700)
	eq(b.cost, 2100); eq(b.mark, "~")
	eq(ns.Loops.BasketLine(3, nil), nil); eq(ns.Loops.BasketLine(3, 0), nil); eq(ns.Loops.BasketLine(0, 700), nil)
end)

----------------------------------------------------------------------------------------------- the panel

it("Panel (#402): at most 8 rows of a group are drawn, the rest is counted", function()
	local ns = Setup()
	local auction = {}
	for i = 1, 11 do
		auction[i] = { itemID = 5000 + i, quantity = 5 }
	end
	ns.AHBuy.Lines = function() return ns.Snipe.Merge((function()
		local out = {}
		for i, l in ipairs(auction) do out[i] = { kind = "basket", itemID = l.itemID, need = l.quantity } end
		return out
	end)()) end
	ns.Notify("PRICES_CHANGED")
	local P = ns.AHPanel
	assert(P.panel.basketMore:IsShown(), "a +N more line")
	assert(P.panel.basketMore:GetText():find("+3 more", 1, true), P.panel.basketMore:GetText())
	eq(P.panel.basketHead.label:GetText(), "- Basket (11)")
end)

it("Panel model: a basket line without a market price shows no figure; with one it shows the cost marked as one price", function()
	local ns = Setup()
	local list = { { kind = "basket", itemID = SWORD, need = 3 } }
	local row = ns.AHPanel.Model(list).groups.basket[1]
	eq(row.figures, nil); eq(ns.AHPanel.RowDetail(row), "no market price")
	ns.AuctionQuote = function(id) return id == SWORD and { copper = 700 } or nil end
	row = ns.AHPanel.Model(list).groups.basket[1]
	eq(row.figures.cost, 2100)
	assert(ns.AHPanel.RowDetail(row):find("about " .. ns.FormatMoney(2100, true), 1, true), ns.AHPanel.RowDetail(row))
	eq(ns.AHPanel.Model(list).totals, nil)
end)

it("Panel model: snipes, then the basket; a snipe line shows its max and its limit; no flip group, summary or heading (#475)", function()
	local ns = Setup()
	Seed(ns, CLOTH, { 40, 5 }, 5) -- below the vendor price: once a flip
	ns.db.flips = { t = NOW, items = { { itemID = CLOTH, units = 5, atLeast = false, profit = 300, price = 40, sell = 100, maxUnit = 99, t = NOW } } }
	ns.Snipe.Set(GEM, 700, 4)
	local list = ns.AHBuy.Lines({ split = { auction = { { itemID = SWORD, quantity = 3 } } } })
	eq(#list, 2); eq(list[1].snipe, true); eq(list[2].kind, "basket")
	local m = ns.AHPanel.Model(list)
	eq(#m.groups.snipe, 1); eq(#m.groups.basket, 1); eq(m.groups.flip, nil)
	eq(ns.AHPanel.GROUPS, nil); eq(ns.AHPanel.SummaryText, nil); eq(ns.AHPanel.GroupHeading, nil); eq(ns.AHPanel.FlipHeading, nil)
	local detail = ns.AHPanel.RowDetail(m.groups.snipe[1])
	assert(detail:find("max " .. ns.FormatMoney(700, true), 1, true) and detail:find("up to 4", 1, true), detail)
	eq(ns.AHPanel.RowRight(m.groups.snipe[1]), "max " .. ns.FormatMoney(700, true))
	ns.Notify("SNIPE_CHANGED")
	eq(CraftWiseAHPanel.summary, nil); eq(CraftWiseAHPanel.flipHead, nil)
end)

it("Listed now: a result row shows units x price = the row total", function()
	local ns = Setup()
	local text = ns.AHPanel.ResultText({ qty = 12, unit = 340 }, true)
	assert(text:find("12 × " .. ns.FormatMoney(340, true) .. " = " .. ns.FormatMoney(4080, true), 1, true), text)
end)

----------------------------------------------------------------------------------------------- names and status

it("Names: an item the client hasn't cached never shows its ID; it is requested once and the row redraws when the name arrives", function()
	local ns, stub = Setup()
	local ID = 5964
	ns.Snipe.Set(ID, 700, 4)
	ns.Notify("SNIPE_CHANGED")
	local panel = CraftWiseAHPanel
	local function Texts()
		local out = {}
		for _, fr in ipairs(stub.frames) do
			if fr.line and fr.text and fr.text.text then out[#out + 1] = fr.text.text end
		end
		return out
	end
	local before = Texts()
	eq(#before, 1)
	assert(not before[1]:find("5964", 1, true) and not before[1]:find("item ", 1, true), before[1])
	assert(before[1]:find(ns.AHPanel.PLACEHOLDER, 1, true), before[1])
	local asked = 0
	for _, id in ipairs(stub.loadRequests) do if id == ID then asked = asked + 1 end end
	assert(asked >= 1, "the name was requested")
	ns.Notify("SNIPE_CHANGED")
	local again = 0
	for _, id in ipairs(stub.loadRequests) do if id == ID then again = again + 1 end end
	eq(again, asked, "drawing again doesn't ask again (the shared throttle)")
	-- the name arrives
	stub.items[ID] = { name = "Barbaric Shoulders", sellPrice = 0 }
	stub.Fire("ITEM_DATA_LOAD_RESULT", ID, true)
	local after = Texts()
	assert(after[1]:find("Barbaric Shoulders", 1, true), after[1])
end)

it("Status line: no line picked says so; a searched item with nothing listed says why; a message wins", function()
	local ns = Setup()
	local P = ns.AHPanel
	eq(P.StatusText({ target = nil }, nil, "Pick a line"), "Click a line to search it first")
	eq(P.StatusText({ target = { itemID = 1 } }, nil, "Nothing is listed"), "Nothing is listed")
	eq(P.StatusText({ target = { itemID = 1 } }, nil, "Searching..."), "Searching...")
	eq(P.StatusText({ target = { itemID = 1 }, message = "Wait: the auction house is busy" }, nil, "x"), "Wait: the auction house is busy")
	eq(P.StatusText({ target = { itemID = 1 } }, { units = 3 }, "x"), nil, "a plan: the Buy button says the rest")
end)

it("Buy button: its text is what AHBuy.Describe says, and it looks disabled when it is off", function()
	local ns, stub = Setup()
	ns.Snipe.Set(CLOTH, 99, 5)
	ns.Notify("SNIPE_CHANGED")
	local buy = CraftWiseAHPanel.buy
	eq(buy.enabled, false)
	eq(buy.face.alpha, 0.4, "a disabled button fades")
	eq(buy.label.text, "Pick a line", "the label is what Describe returns for no plan")
	eq(CraftWiseAHPanel.status.text, "Click a line to search it first")
end)
