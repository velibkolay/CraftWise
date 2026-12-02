-- Undercut watch (#427): the decision (own listings, ties, once per undercut), the rounds on the sweep's queue,
-- the pauses, the alert and the page's marks. Nothing here buys, lists or cancels.
local NOW = os.time({ year = 2026, month = 11, day = 28, hour = 18 })
local RACK, SWORD = 5500, 5501

local function Load()
	local ns, stub = LoadAddon()
	stub.clock = NOW
	time = function(t)
		if t then return os.time(t) end
		return stub.clock
	end
	stub.names.player, stub.surnames.player = "Veli", "Tanner"
	stub.items[RACK] = { name = "Tanning Rack", stack = 200 }
	stub.items[SWORD] = { name = "Test Sword", stack = 1 }
	stub.deposit = 100
	AuctionHouseFrame = CreateFrame("Frame", "AuctionHouseFrame")
	local ah = { searches = {}, calls = {} }
	local C = C_AuctionHouse
	C.MakeItemKey = function(id) return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } end
	C.GetItemKeyInfo = function(key) return { isCommodity = key.itemID == RACK } end
	C.SendSearchQuery = function(key) ah.searches[#ah.searches + 1] = key.itemID end
	C.PlaceBid = function() ah.calls[#ah.calls + 1] = "bid" end
	C.StartCommoditiesPurchase = function() ah.calls[#ah.calls + 1] = "start" end
	C.ConfirmCommoditiesPurchase = function() ah.calls[#ah.calls + 1] = "confirm" end
	C.CancelAuction = function() ah.calls[#ah.calls + 1] = "cancel" end
	-- the alert's outside world
	ah.shown, ah.sounds, ah.flashes, ah.chat = {}, {}, 0, {}
	local realPut = ns.AuctionAlert.CardPut
	ns.AuctionAlert.CardPut = function(info)
		local c = realPut(info)
		ah.shown[#ah.shown + 1] = { text = (c.matched and "Matched: " or "Undercut: ") .. info.name, itemID = info.itemID,
			detail = c.matched and ("Matched at your " .. c.yours) or (c.theirs .. ", yours " .. c.yours) }
		return c
	end
	local float = 0
	ns.LootToast.ShowCustom = function() float = float + 1 end -- undercuts no longer float (#432)
	ah.floating = function() return float end
	SOUNDKIT = { ALARM_CLOCK_WARNING_3 = 4321 }
	PlaySound = function(id, channel) ah.sounds[#ah.sounds + 1] = { id = id, channel = channel } end
	FlashClientIcon = function() ah.flashes = ah.flashes + 1 end
	ns.Print = function(text) ah.chat[#ah.chat + 1] = text end
	ah.restore = function() end
	stub.Fire("PLAYER_LOGIN")
	stub.Fire("PLAYER_ENTERING_WORLD", true, false)
	stub.zone, stub.subzone = "Orgrimmar", ""
	stub.Fire("AUCTION_HOUSE_SHOW")
	return ns, stub, ah
end

local nextID = 900
local function Post(stub, itemID, q, unit, item)
	local loc = { itemID = itemID, link = ("|cffffffff|Hitem:%d::::::::20:::::::::|h[%s]|h|r"):format(itemID, stub.items[itemID].name) }
	if item then C_AuctionHouse.PostItem(loc, 3, q, nil, unit) else C_AuctionHouse.PostCommodity(loc, 3, q, unit) end
	nextID = nextID + 1
	stub.Fire("AUCTION_HOUSE_AUCTION_CREATED", nextID)
	return nextID
end

-- Commodity rows { unit, qty, own, numOwn }.
local function RackRows(stub, rows)
	local list = {}
	for i, r in ipairs(rows) do
		list[i] = { itemID = RACK, quantity = r[2] or 1, unitPrice = r[1], auctionID = 700 + i, owners = {},
			containsOwnerItem = r.own or false, numOwnerItems = r.numOwn }
	end
	stub.commodity[RACK] = { rows = list, total = 99 }
end

-- One round: advance the clock past the next check, tick, answer what was asked and let the queue move on.
local function Round(stub, ah, answer)
	stub.now = stub.now + 200
	local before = #ah.searches
	stub.Tick()
	for _ = 1, 10 do
		for i = before + 1, #ah.searches do
			answer(ah.searches[i])
		end
		before = #ah.searches
		stub.RunTimers()
		if #ah.searches == before then break end
	end
end

------------------------------------------------------------------------------------------ the decision

it("Competitor: only a lower price counts; a tie, a higher one, nothing and my own row do not", function()
	local W = (LoadAddon()).Auctions.Watch
	eq(W.Competitor({ { unit = 1999, qty = 3 } }, 1999), nil, "a tie is judged by Tie (#455)")
	eq(W.Competitor({ { unit = 1998, qty = 1 }, { unit = 1999, qty = 5 } }, 1999), 1998)
	eq(W.Competitor({ { unit = 2000, qty = 4 } }, 1999), nil, "dearer than mine")
	eq(W.Competitor({}, 1999), nil)
	eq(W.Competitor({ { unit = 1990, qty = 20, own = true } }, 1999), nil, "my own listing, however cheap")
	eq(W.Competitor({ { unit = 1990, qty = 20, own = true, numOwn = 20 } }, 1999), nil, "all of the row is mine")
	eq(W.Competitor({ { unit = 1990, qty = 25, own = true, numOwn = 20 } }, 1999), 1990, "5 of the row are somebody else's")
end)

it("Tie (#455): the others' units and auctionIDs at exactly my price, my own units left out", function()
	local W = (LoadAddon()).Auctions.Watch
	local t = W.Tie({ { unit = 1999, qty = 3, id = 7 }, { unit = 1999, qty = 25, own = true, numOwn = 20, id = 8 },
		{ unit = 1999, qty = 9, own = true, id = 9 }, { unit = 1998, qty = 2, id = 10 }, { unit = 2000, qty = 2, id = 11 } }, 1999)
	eq(t.qty, 8); eq(t.ids[7], true); eq(t.ids[8], true); eq(t.ids[9], nil, "a row of mine with no count is left out"); eq(t.ids[10], nil)
end)

it("TieIsNew (#455): the first sight is the baseline; only a new auctionID or more units is new; a re-post starts over", function()
	local W = (LoadAddon()).Auctions.Watch
	local tie = function(qty, ...) local ids = {}; for _, id in ipairs({ ... }) do ids[id] = true end; return { qty = qty, ids = ids } end
	local new, base = W.TieIsNew(nil, tie(3, 1, 2), 1999, 100, false)
	eq(new, false, "already there when the watch first saw my listing")
	new, base = W.TieIsNew(base, tie(3, 1, 2), 1999, 100, false); eq(new, false)
	new, base = W.TieIsNew(base, tie(4, 1, 2, 5), 1999, 100, false); eq(new, true, "a new auctionID")
	new, base = W.TieIsNew(base, tie(4, 1, 2, 5), 1999, 100, false); eq(new, true, "and it stays new while it is there")
	new, base = W.TieIsNew(base, tie(3, 1, 2), 1999, 200, false); eq(new, false, "a re-post resets the baseline")
	new, base = W.TieIsNew(base, tie(3, 1, 2), 1980, 200, false); eq(new, false, "so does a price change")
	-- commodities: units
	new, base = W.TieIsNew(nil, tie(10), 1999, 100, true); eq(new, false)
	new, base = W.TieIsNew(base, tie(10), 1999, 100, true); eq(new, false)
	new, base = W.TieIsNew(base, tie(4), 1999, 100, true); eq(new, false, "units went down")
	new, base = W.TieIsNew(base, tie(10), 1999, 100, true); eq(new, true, "one seller left, another came: more than the lowest seen")
end)

it("Judge: one alert per new undercut, again when it gets cheaper or after a re-post, never for a better price", function()
	local W = (LoadAddon()).Auctions.Watch
	local st, alert = W.Judge(nil, 1998, 1999, 100)
	eq(alert, true); eq(st.price, 1998)
	st, alert = W.Judge(st, 1998, 1999, 100); eq(alert, false, "the same undercut again")
	st, alert = W.Judge(st, 1999, 1999, 100); eq(alert, false, "the competitor went up to a tie: nothing new")
	st, alert = W.Judge(st, 1990, 1999, 100); eq(alert, true, "cheaper still")
	st, alert = W.Judge(st, 1990, 1999, 200); eq(alert, true, "I re-posted and I am still behind")
	st, alert = W.Judge(st, 1990, 1980, 200); eq(alert, true, "my price changed")
	st, alert = W.Judge(st, nil, 1980, 200); eq(st, nil); eq(alert, false, "no competitor: nothing kept")
	st, alert = W.Judge(st, 1980, 1980, 200); eq(alert, true, "a new competitor after none is a new undercut")
end)

------------------------------------------------------------------------------------------ rounds

it("round: only active listings of this house are searched, each item once, own listings are ignored", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999); Post(stub, RACK, 5, 2100); Post(stub, SWORD, 1, 9000, true)
	ns.Auctions.Watch.SetEnabled(true)
	RackRows(stub, { { 1999, 10, own = true }, { 2500, 4 } }) -- the cheapest is mine
	stub.itemSearch[SWORD] = { rows = { { itemKey = { itemID = SWORD }, auctionID = 1, quantity = 1, buyoutAmount = 9500 } } }
	local function answer(id)
		if id == RACK then stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", RACK)
		else stub.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = id }) end
	end
	Round(stub, ah, answer)
	eq(#ah.searches, 2, "one search per distinct item")
	eq(#ah.shown, 0, "my own listing and a dearer one are no undercut")
	eq(ns.Auctions.Watch.Undercut(RACK), nil)
	eq(#ah.calls, 0, "nothing bought, listed or cancelled")
	ah.restore()
end)

it("round: an undercut alerts once with the line, the sound on Master, the taskbar flash and a chat line", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	ns.Auctions.Watch.SetEnabled(true)
	RackRows(stub, { { 1998, 3 } })
	local function answer(id) stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end
	Round(stub, ah, answer)
	eq(#ah.shown, 1); eq(ah.shown[1].text, "Undercut: Tanning Rack"); eq(ah.shown[1].copper, nil, "no figure that reads as a profit")
	eq(ah.shown[1].detail, "19s 98c, yours 19s 99c"); eq(ah.shown[1].itemID, RACK)
	eq(#ah.sounds, 1); eq(ah.sounds[1].id, 4321); eq(ah.sounds[1].channel, "Master")
	eq(ah.flashes, 1)
	assert(ah.chat[#ah.chat]:find("Undercut: Tanning Rack", 1, true), tostring(ah.chat[#ah.chat]))
	eq(ns.Auctions.Watch.Undercut(RACK).price, 1998)
	-- the next rounds with the same undercut stay silent
	Round(stub, ah, answer); Round(stub, ah, answer)
	eq(#ah.shown, 1); eq(#ah.sounds, 1); eq(ah.flashes, 1)
	-- cheaper still alerts again
	RackRows(stub, { { 1990, 3 } })
	Round(stub, ah, answer)
	eq(#ah.shown, 2); eq(ah.shown[2].detail, "19s 90c, yours 19s 99c")
	-- the competitor is gone: the mark goes, and a new one later alerts
	RackRows(stub, { { 2500, 3 } })
	Round(stub, ah, answer)
	eq(ns.Auctions.Watch.Undercut(RACK), nil)
	RackRows(stub, { { 1990, 3 } })
	Round(stub, ah, answer)
	eq(#ah.shown, 3)
	ah.restore()
end)

it("round: the sound has its own setting, the line comes with the watch", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	ns.db.settings.undercutSound = false
	ns.Auctions.Watch.SetEnabled(true)
	RackRows(stub, { { 1500, 3 } })
	Round(stub, ah, function(id) stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end)
	eq(#ah.shown, 1); eq(#ah.sounds, 0, "sound off"); eq(ah.flashes, 1)
	ah.restore()
end)

it("round: a re-post alerts again while the competitor stays ahead", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	ns.Auctions.Watch.SetEnabled(true)
	RackRows(stub, { { 1998, 3 } })
	local function answer(id) stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end
	Round(stub, ah, answer)
	eq(#ah.shown, 1)
	stub.clock = stub.clock + 60
	stub.now = stub.now + 60
	Post(stub, RACK, 5, 1999) -- the player posts again
	Round(stub, ah, answer)
	eq(#ah.shown, 2, "after a re-post the same undercut alerts again")
	ah.restore()
end)

it("round (#449): I undercut myself with a post the records lack: no alert", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 2046) -- recorded: only the old 20s 46c listing
	ns.Auctions.Watch.SetEnabled(true)
	RackRows(stub, { { 1998, 32, own = true, numOwn = 32 }, { 2046, 5, own = true, numOwn = 5 } })
	Round(stub, ah, function(id) stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end)
	eq(#ah.shown, 0, "the cheaper row is mine"); eq(#ah.chat, 0)
	eq(ns.Auctions.Watch.Undercut(RACK), nil)
	ah.restore()
end)

it("round (#449, #455): my new low price ties another seller that was there: no alert; a newer seller there is a match", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 2046)
	ns.Auctions.Watch.SetEnabled(true)
	RackRows(stub, { { 1998, 32, own = true, numOwn = 32 }, { 1998, 34 }, { 2046, 5, own = true, numOwn = 5 } })
	local function answer(id) stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end
	Round(stub, ah, answer)
	eq(#ah.shown, 0, "I matched what was there"); eq(ns.Auctions.Watch.Undercut(RACK), nil); eq(#ah.chat, 0)
	RackRows(stub, { { 1998, 32, own = true, numOwn = 32 }, { 1998, 40 }, { 2046, 5, own = true, numOwn = 5 } })
	Round(stub, ah, answer)
	eq(#ah.shown, 1, "6 more units at my price"); eq(ah.shown[1].detail, "Matched at your 19s 98c")
	eq(ns.Auctions.Watch.Undercut(RACK).mine, 1998)
	eq(ah.chat[#ah.chat], "Matched: Tanning Rack at your 19s 98c")
	Round(stub, ah, answer)
	eq(#ah.shown, 1, "once")
	ah.restore()
end)

it("round (#455): a tie that was there at the post gives no alert; a new one alerts as matched (commodity)", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	ns.Auctions.Watch.SetEnabled(true)
	local function answer(id) stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end
	RackRows(stub, { { 1999, 3 }, { 1999, 5, own = true, numOwn = 5 } })
	Round(stub, ah, answer); Round(stub, ah, answer)
	eq(#ah.shown, 0, "the tie was there before"); eq(#ah.chat, 0); eq(ah.flashes, 0); eq(#ah.sounds, 0)
	eq(ns.Auctions.Watch.Undercut(RACK), nil); eq(#ns.AuctionAlert.cards, 0)
	RackRows(stub, { { 1999, 3 }, { 1999, 4 }, { 1999, 5, own = true, numOwn = 5 } }) -- a second seller there now
	Round(stub, ah, answer)
	eq(#ah.shown, 1); eq(ah.shown[1].detail, "Matched at your 19s 99c")
	eq(ah.chat[#ah.chat], "Matched: Tanning Rack at your 19s 99c")
	eq(ns.AuctionAlert.cards[1].matched, true)
	eq(ns.Auctions.Watch.Undercut(RACK).price, 1999)
	-- a lower price on top of it is an undercut with its own line
	RackRows(stub, { { 1998, 2 }, { 1999, 3 }, { 1999, 4 }, { 1999, 5, own = true, numOwn = 5 } })
	Round(stub, ah, answer)
	eq(#ah.shown, 2); eq(ah.shown[2].detail, "19s 98c, yours 19s 99c")
	assert(ah.chat[#ah.chat]:find("Undercut: Tanning Rack 19s 98c (yours 19s 99c)", 1, true), ah.chat[#ah.chat])
	ah.restore()
end)

it("round (#455): items: a new auctionID at my price is a match, the old ones are not; a re-post resets the baseline", function()
	local ns, stub, ah = Load()
	Post(stub, SWORD, 1, 9000, true)
	ns.Auctions.Watch.SetEnabled(true)
	local function row(id, price, own) return { itemKey = { itemID = SWORD }, auctionID = id, quantity = 1, buyoutAmount = price,
		containsOwnerItem = own or false, numOwnerItems = own and 1 or nil } end
	local function answer(id) stub.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = id }) end
	stub.itemSearch[SWORD] = { rows = { row(1, 9000), row(2, 9000, true), row(3, 9500) } }
	Round(stub, ah, answer); Round(stub, ah, answer)
	eq(#ah.shown, 0, "auction 1 was there before my post")
	stub.itemSearch[SWORD] = { rows = { row(1, 9000), row(2, 9000, true), row(4, 9000), row(3, 9500) } }
	Round(stub, ah, answer)
	eq(#ah.shown, 1); eq(ah.shown[1].detail, "Matched at your 90s"); eq(ah.chat[#ah.chat], "Matched: Test Sword at your 90s")
	-- I re-post: what is at my price now is the new baseline
	stub.clock = stub.clock + 60; stub.now = stub.now + 60
	Post(stub, SWORD, 1, 9000, true)
	stub.itemSearch[SWORD] = { rows = { row(1, 9000), row(4, 9000), row(2, 9000, true), row(5, 9000, true), row(3, 9500) } }
	Round(stub, ah, answer)
	eq(#ah.shown, 1, "the match is part of the new baseline")
	ah.restore()
end)

it("round (#449): an item row of mine without numOwnerItems is never a competitor, and lowers my price", function()
	local ns, stub, ah = Load()
	Post(stub, SWORD, 1, 9500, true) -- recorded at 9500
	ns.Auctions.Watch.SetEnabled(true)
	stub.itemSearch[SWORD] = { rows = {
		{ itemKey = { itemID = SWORD }, auctionID = 1, quantity = 1, buyoutAmount = 9000, containsOwnerItem = true },
		{ itemKey = { itemID = SWORD }, auctionID = 2, quantity = 1, buyoutAmount = 9200 } } }
	local function answer(id) stub.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = id }) end
	Round(stub, ah, answer)
	eq(#ah.shown, 0, "my row is the cheapest, the stranger's 9200 is dearer than my real 9000")
	eq(ns.Auctions.Watch.Undercut(SWORD), nil)
	ah.restore()
end)

------------------------------------------------------------------------------------------ pauses

it("pause: no round while a purchase is out or a post is going, nor in the seconds after the Buy panel was used", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	local W = ns.Auctions.Watch
	W.SetEnabled(true)
	stub.now = stub.now + 200
	ns.AHBuy.state.phase = "confirm"
	stub.Tick(); eq(#ah.searches, 0, "a purchase is waiting")
	eq(W.Paused(false), "buying")
	ns.AHBuy.state.phase = "idle"
	ns.AHBuy.Pick({ kind = "basket", itemID = RACK, need = 1 })
	ns.AHBuy.state.phase = "idle"
	stub.Tick(); eq(#ah.searches, 0, "the panel was just used")
	stub.now = stub.now + 20
	-- a post the player started and the client has not confirmed
	local loc = { itemID = RACK, link = "x" }
	C_AuctionHouse.PostCommodity(loc, 3, 5, 1999)
	eq(W.Paused(false), "posting")
	stub.Tick(); eq(#ah.searches, 0, "posting")
	stub.Fire("AUCTION_HOUSE_POST_ERROR")
	stub.now = stub.now + 20
	eq(W.Paused(false), nil)
	stub.Tick(); eq(#ah.searches, 1, "it goes on once nothing is going")
	ah.restore()
end)

it("pause: a price refresh of ours is not interrupted; the watch's own run gives way to the player's refresh and buy", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	local W = ns.Auctions.Watch
	W.SetEnabled(true)
	local ok = ns.Market.SweepStart({ SWORD })
	eq(ok, true)
	stub.now = stub.now + 200
	eq(W.Paused(false), "refresh")
	ns.Market.SweepStop()
	-- the watch's run is on; the player starts their own refresh: theirs wins
	stub.Tick()
	eq(ns.Market.SweepQuiet(), true)
	local started = ns.AHBuy.SweepStart({ SWORD })
	eq(started, true); eq(ns.Market.SweepQuiet(), false)
	ns.Market.SweepStop()
	-- and a buy press stops a quiet run
	stub.now = stub.now + 200
	stub.Tick()
	eq(ns.Market.SweepQuiet(), true)
	ns.AHBuy.Click()
	eq(ns.Market.SweepQuiet(), false)
	ah.restore()
end)

it("pause: closing the window stops the timer and the run; nothing runs with the switch off", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	local W = ns.Auctions.Watch
	stub.now = stub.now + 200
	stub.Tick(); eq(#ah.searches, 0, "off by default")
	W.SetEnabled(true)
	stub.now = stub.now + 200
	stub.Tick(); eq(#ah.searches, 1)
	stub.Fire("AUCTION_HOUSE_CLOSED")
	eq(ns.Market.SweepRunning(), false)
	stub.now = stub.now + 200
	stub.Tick(); eq(#ah.searches, 1, "closed")
	ah.restore()
end)

------------------------------------------------------------------------------------------ the key, the status, the page

it("key: 'check my auctions now' runs one round at once, even with the timer off, and never twice for one press", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	RackRows(stub, { { 1998, 3 } })
	eq(_G.BINDING_NAME_CRAFTWISE_AH_CHECK, "AH: check my auctions now")
	eq(CraftWise_AHCheckKey("down"), true); eq(#ah.searches, 1)
	eq(CraftWise_AHCheckKey("down"), false, "held")
	stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", RACK)
	eq(#ah.shown, 1, "same alerting")
	stub.RunTimers()
	CraftWise_AHCheckKey("up")
	ns.AHBuy.state.phase = "buying"
	eq(CraftWise_AHCheckKey("down"), false, "not during a purchase")
	CraftWise_AHCheckKey("up")
	local xml = io.open("CraftWise/Bindings.xml", "rb"):read("*a")
	assert(xml:find('<Binding name="CRAFTWISE_AH_CHECK" category="ADDONS" runOnUp="true">%s*CraftWise_AHCheckKey%(keystate%)'))
	ah.restore()
end)

it("status: the page note counts down, says when it is paused and when the client gave no answer", function()
	local ns, stub, ah = Load()
	Post(stub, RACK, 5, 1999)
	local W = ns.Auctions.Watch
	eq(W.Status(), nil, "off")
	W.SetEnabled(true)
	stub.now = stub.now + W.POST_GRACE + 1 -- the post above is over
	local text, state = W.Status()
	eq(state, "waiting"); assert(text:find("^next check in %d+ s$"), text)
	ns.AHBuy.state.phase = "confirm"
	text, state = W.Status(); eq(state, "paused"); eq(text, "paused: you buy")
	ns.AHBuy.state.phase = "idle"
	-- a round nobody answers: the timeout ends it with no answer
	stub.now = stub.now + 200
	stub.Tick()
	stub.RunTimers() -- the item's timeout
	text, state = W.Status(); eq(state, "silent"); eq(text, "no answer: use the check key")
	stub.Fire("AUCTION_HOUSE_CLOSED")
	text, state = W.Status(); eq(state, "closed")
	ah.restore()
end)

it("page: the listed rows at or above the competitor's price say so, with his price; a cheaper row of mine does not", function()
	local ns, stub, ah = Load()
	local M = ns.Main
	Post(stub, RACK, 5, 1999)
	Post(stub, RACK, 5, 1500)
	Post(stub, SWORD, 1, 9000, true)
	local W = ns.Auctions.Watch
	W.SetEnabled(true)
	RackRows(stub, { { 1600, 3 } })
	local function answer(id)
		if id == RACK then stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) else stub.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = id }) end
	end
	stub.itemSearch[SWORD] = { rows = {} }
	Round(stub, ah, answer)
	eq(W.Undercut(RACK), nil, "1600 is above my lowest price 1500: my priority holds")
	RackRows(stub, { { 1400, 3 } })
	Round(stub, ah, answer)
	eq(W.Undercut(RACK).price, 1400); eq(W.Undercut(RACK).mine, 1500)
	local P = M.Page("auctions").P
	local rows = P.Rows(ns.Auctions.List(), stub.clock)
	local marked, plain = 0, 0
	for _, r in ipairs(rows) do
		if r.itemID == RACK then
			eq(r.undercut, 1400); eq(r.statusColor, "danger")
			eq(r.statusText, "Undercut 14s")
			marked = marked + 1
		else
			eq(r.undercut, nil); eq(r.statusText, "Listed"); plain = plain + 1
		end
	end
	eq(marked, 2); eq(plain, 1)
	eq(P.NextInterval(45), 60); eq(P.NextInterval(120), 10)
	ah.restore()
end)

it("source: the watch buys, lists, cancels and confirms nothing", function()
	local f = assert(io.open("CraftWise/Auctions.lua", "rb")); local text = f:read("*a"); f:close()
	local from = text:find("Undercut watch (#427)", 1, true)
	local to = text:find("-- Events and hooks", from, true)
	local part = text:sub(from, to)
	for _, name in ipairs({ "PlaceBid", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "CancelAuction", "PostItem", "PostCommodity" }) do
		assert(not part:find(name, 1, true), "the watch names " .. name)
	end
end)

it("plain money: at most two units, no markup", function()
	local P = (LoadAddon()).AuctionAlert.Plain
	eq(P(123456), "12g 34s"); eq(P(1230000), "123g"); eq(P(1999), "19s 99c"); eq(P(5), "5c"); eq(P(0), "0c")
	eq(P(120005), "12g 5c", "a zero unit is skipped")
end)

it("PlainPair: a 1 copper undercut is written in full so the two figures differ", function()
	local P = (LoadAddon()).AuctionAlert.PlainPair
	local a, b = P(123450, 123451)
	assert(a ~= b and a:find("50c", 1, true), a .. " / " .. b)
	a, b = P(123000, 123400); eq(a, "12g 30s"); eq(b, "12g 34s")
end)

------------------------------------------------------------------------------------------ cards (#432)

local function Undercut(ns, itemID, price, mine)
	ns.AuctionAlert.OnUndercut({ itemID = itemID, price = price, mine = mine })
end

it("cards: one card per item, updated in place, newest first; the alert side stays", function()
	local ns, stub, ah = Load()
	local A = ns.AuctionAlert
	Undercut(ns, RACK, 1998, 1999); Undercut(ns, SWORD, 8000, 9000)
	eq(#A.cards, 2); eq(A.cards[1].itemID, SWORD, "newest on top")
	Undercut(ns, RACK, 1990, 1999)
	eq(#A.cards, 2, "the same item is not a second card"); eq(A.cards[2].itemID, RACK, "it keeps its place"); eq(A.cards[2].price, 1990)
	eq(ah.floating(), 0, "nothing goes through the floating loot toast")
	eq(#ah.sounds, 3); eq(ah.flashes, 3)
	eq(A.cards[2].theirs .. "|" .. A.cards[2].yours, "19s 90c|19s 99c")
end)

it("cards: the frame shows the text, the close X and a right-click drop it, a left-click opens Sell > Auctions", function()
	local ns, stub, ah = Load()
	local A = ns.AuctionAlert
	local opened = 0
	ns.OpenAuctionsPage = function() opened = opened + 1 end
	Undercut(ns, RACK, 1998, 1999)
	Undercut(ns, SWORD, 8000, 9000)
	local top, second = A.CardFrame(1), A.CardFrame(2)
	eq(top.itemID, SWORD); eq(top.name.text, "Test Sword", "the name alone")
	eq((top.detail.text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")), "80s, yours 90s"); assert(top.detail.text:find("|cff", 1, true), "the competitor price is coloured")
	eq(top.close.width >= 22, true, "a hit box bigger than the glyph")
	eq(top:IsShown(), true); eq(A.CardFrame(3) == nil or not A.CardFrame(3):IsShown(), true)
	top.scripts.OnClick(top, "LeftButton"); eq(opened, 1); eq(#A.cards, 2, "a left-click only opens the page")
	top.close.scripts.OnClick(top.close); eq(#A.cards, 1, "the X closes it")
	eq(A.CardFrame(1).itemID, RACK)
	A.CardFrame(1).scripts.OnClick(A.CardFrame(1), "RightButton"); eq(#A.cards, 0, "a right-click closes it")
	eq(A.CardFrame(1):IsShown(), false)
	Undercut(ns, RACK, 1998, 1999)
	eq(#A.cards, 1, "it comes back when somebody undercuts again")
	ah.restore()
end)

it("cards: the watch drops a card when the undercut is gone, when the item is no longer listed and when the watch goes off", function()
	local ns, stub, ah = Load()
	local A = ns.AuctionAlert
	Post(stub, RACK, 5, 1999)
	ns.Auctions.Watch.SetEnabled(true)
	local function answer(id) stub.Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end
	RackRows(stub, { { 1998, 3 } })
	Round(stub, ah, answer)
	eq(#A.cards, 1)
	RackRows(stub, { { 1995, 3 } }) -- cheaper still
	Round(stub, ah, answer)
	eq(#A.cards, 1); eq(A.cards[1].price, 1995)
	RackRows(stub, { { 2500, 3 } })
	Round(stub, ah, answer)
	eq(#A.cards, 0, "the competitor is gone")
	RackRows(stub, { { 1998, 3 } })
	Round(stub, ah, answer)
	eq(#A.cards, 1)
	-- the player cancelled the listing: the next round has nothing of that item to watch
	for _, rec in ipairs(ns.Auctions.List()) do rec.st = "cancelled" end
	Post(stub, SWORD, 1, 9000, true)
	stub.itemSearch[SWORD] = { rows = {} }
	Round(stub, ah, function(id)
		if id == RACK then answer(id) else stub.Fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = id }) end
	end)
	eq(#A.cards, 0, "no longer listed")
	Undercut(ns, SWORD, 100, 200)
	ns.Auctions.Watch.SetEnabled(false)
	eq(#A.cards, 0, "switching the watch off clears the cards")
	ah.restore()
end)

it("cards: at most five are drawn, the rest is a +N more line, and the test card is a normal card", function()
	local ns, stub, ah = Load()
	local A = ns.AuctionAlert
	for i = 1, 7 do
		stub.items[6000 + i] = { name = "Item " .. i }
		Undercut(ns, 6000 + i, 100, 200)
	end
	eq(#A.cards, 7, "all are kept, five are drawn"); eq(A.CARDS_MAX, 5)
	eq(A.CardFrame(5):IsShown(), true); eq(A.CardFrame(6), nil, "no sixth card is built")
	A.CardDrop(6007); A.CardDrop(6006); A.CardDrop(6005)
	eq(#A.cards, 4)
	A.TestCard()
	eq(A.cards[1].itemID, -1); eq(A.cards[1].theirs, "12g 30s"); eq(A.cards[1].yours, "12g 34s")
	A.SetCardsLocked(false); eq(A.CardsLocked(), false)
	A.SetCardsLocked(true); eq(A.CardsLocked(), true)
	A.ResetPosition(); eq(ns.db.settings.undercutPos, nil)
	ah.restore()
end)

it("interval: 10 s is the shortest, the chip walks 10 15 20 30 45 60 90 120, and a round never overlaps the last", function()
	local ns, stub, ah = Load()
	local W = ns.Auctions.Watch
	eq(W.MIN_INTERVAL, 10)
	W.SetInterval(3); eq(W.Interval(), 10); W.SetInterval(500); eq(W.Interval(), 120)
	local P = ns.Main.Page("auctions").P
	local seen, v = {}, 10
	for _ = 1, 8 do seen[#seen + 1] = v; v = P.NextInterval(v) end
	eq(table.concat(seen, " "), "10 15 20 30 45 60 90 120"); eq(v, 10)
	Post(stub, RACK, 5, 1999)
	W.SetEnabled(true); W.SetInterval(10)
	stub.now = stub.now + 200
	stub.Tick(); eq(#ah.searches, 1)
	stub.now = stub.now + 200 -- long past the interval, but the round has not been answered yet
	stub.Tick(); stub.Tick(); eq(#ah.searches, 1, "no second round while one runs")
	ah.restore()
end)

it("cards: the default place is the top right, left of the minimap", function()
	local ns = Load()
	local d = ns.AuctionAlert.DEFAULT_POS
	eq(d.point, "TOPRIGHT"); eq(d.relPoint, "TOPRIGHT"); eq(d.x, -250); eq(d.y, -30)
end)
