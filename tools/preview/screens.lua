-- The screens the UI preview can open (#441). Each one goes through the addon's own code (the main window's
-- Open, the pages' models, the tooltip and alert code), never by drawing frames by hand. A screen is
-- { help, run = function(ctx) }: ctx = { ns, stub, Layer, fixture (what the sample fixture returned, or {}), opts }.
local Screens = {}

-- Opens the main window on a page, at the size the options ask for.
local function open(ctx, page, setup)
	local M = ctx.ns.Main
	if setup then
		setup(M)
	end
	assert(M.Open(page), "the main window did not open (no saved data loaded?)")
	if ctx.opts.windowWidth or ctx.opts.windowHeight then
		local m = M.Layout().metrics
		M.SetSize(ctx.opts.windowWidth or m.width, ctx.opts.windowHeight or m.height, true)
		M.ApplyLayout()
	end
	M.Refresh()
	if ctx.opts.wholeRows then
		-- grow the window until the list ends on a whole row (a README render, not a real size)
		local list = M.ListOf(page)
		local box = list and ctx.Layer.RectOf(list.box)
		if box then
			local used = 0
			for _, fr in ipairs(list.box.frames) do
				local e = fr.extent or fr.height or 0
				if e <= 0 or used + e > box.h + 0.01 then
					local m = M.Layout().metrics
					local add = e > 0 and (e - (box.h - used)) or 0
					if add > 0.5 then
						M.SetSize(m.width, m.height + math.ceil(add), true)
						M.ApplyLayout()
						M.Refresh()
					end
					break
				end
				used = used + e
			end
		end
	end
	return M
end
Screens.open = open

Screens.make = {
	help = "Make > Craft: the profit list of the sample profession",
	run = function(ctx)
		open(ctx, "craft", function(M)
			M.UI().profession = ctx.fixture.profession or M.UI().profession
		end)
	end,
}

Screens.level = {
	help = "Make > Level up: the cheapest way to the next skill points",
	run = function(ctx)
		open(ctx, "level", function(M)
			M.UI().profession = ctx.fixture.profession or M.UI().profession
		end)
	end,
}

Screens.bags = {
	help = "Sell > Bags: what to do with each item in the bags",
	run = function(ctx)
		open(ctx, "bags")
	end,
}

Screens.auctions = {
	help = "Sell > Auctions: sold, listed and returning auctions",
	run = function(ctx)
		open(ctx, "auctions")
	end,
}

Screens.settings = {
	help = "Settings (the gear)",
	run = function(ctx)
		open(ctx, "settings")
	end,
}

-- Make > Basket (#475): three crafts of the sample profession in the basket, no flip section, no panel beside the profession window.
Screens.basket = {
	help = "Make > Basket: the crafts in the basket and what to buy (no flip lines, #475)",
	run = function(ctx)
		local ns, f = ctx.ns, ctx.fixture
		for i = 1, 3 do
			ns.Basket.Add(f.recipes[i], f.profession, 2 + i)
		end
		open(ctx, "basket")
	end,
}

-- Settings > Buying at the AH (#475): no "Auctionator list" row; the group "AH to vendor flips" is not in the list at the left.
Screens["settings-buying"] = {
	help = "Settings > Buying at the AH (no flip group, no Auctionator list row, #475)",
	run = function(ctx)
		open(ctx, "settings", function(M)
			M.UI().settingsGroup = "ahbuy"
		end)
	end,
}

-- The CraftWise panel beside the auction house (#475): the Craft run section, the basket's AH lines under "Basket" and the
-- snipe list. The auction house window is a plain stand-in frame.
Screens["ah-panel"] = {
	help = "The panel beside the auction house: basket AH lines and the snipe list (no Flips section, #475)",
	run = function(ctx)
		local ns, stub, f = ctx.ns, ctx.stub, ctx.fixture
		for i = 1, 3 do
			ns.Basket.Add(f.recipes[i], f.profession, 2 + i)
		end
		ns.Snipe.Set(f.reagents[1], 90, 20)
		ns.Snipe.Set(f.reagents[2], 400, nil)
		AuctionHouseFrame = CreateFrame("Frame", "AuctionHouseFrame", UIParent)
		AuctionHouseFrame:SetSize(800, 560)
		AuctionHouseFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 40, -60)
		stub.Fire("AUCTION_HOUSE_SHOW")
		ns.AHPanel.SetClosed(false)
		ns.AHPanel.SetSection("basket", true)
		ns.AHPanel.SetSection("snipes", true)
	end,
}

-- The recipe tooltip of the first row of Make > Craft (the mouse over it): the addon's own MakeTooltips code
-- writing to GameTooltip, which the layer draws as a plain stand-in box beside the row.
Screens["make-tooltip"] = {
	help = "Make > Craft with the mouse over the first recipe (its tooltip)",
	run = function(ctx)
		local M = open(ctx, "craft", function(M)
			M.UI().profession = ctx.fixture.profession or M.UI().profession
		end)
		local row = M.ListOf("craft").box.frames[1]
		assert(row and row.scripts.OnEnter, "no row to hover")
		row.scripts.OnEnter(row)
		GameTooltip:Show()
	end,
}

-- The Level up tooltip of the first row that uses the formula (#472): the chance maths, the own crafts at that
-- stage and, with Working Overtime spent (rank 3 here, a stand-in for the client's talent tree), its estimate line.
Screens["level-tooltip"] = {
	help = "Make > Level up with the mouse over the first formula recipe (its tooltip; Working Overtime 3/5)",
	run = function(ctx)
		C_Traits = { GetConfigIDByTreeID = function() return 1 end, GetNodeInfo = function() return { currentRank = 3 } end }
		local M = open(ctx, "level", function(M)
			M.UI().profession = ctx.fixture.profession or M.UI().profession
		end)
		-- the formula row with the lowest chance, given 13 own crafts at this stage (2 points) to show beside it
		local function lowest()
			local best
			for _, row in ipairs(M.ListOf("level").box.frames) do
				local r = row.elementData and row.elementData.row
				if r and r.chanceInfo and r.chanceInfo.kind == "formula" and (not best or r.chance < best.r.chance) then
					best = { row = row, r = r }
				end
			end
			return best
		end
		local pick = assert(lowest(), "no formula row to hover")
		local ns = ctx.ns
		local skill = ns.ProfessionSkill(ctx.fixture.profession or M.UI().profession)
		ns.db.skillups = ns.db.skillups or {}
		ns.db.skillups[pick.r.recipeID] = { [skill] = { n = 13, ups = 2, d = 2 } }
		ns.Notify("SKILLUPS_CHANGED")
		ns.Main.Refresh()
		local target = lowest().row
		assert(target and target.scripts.OnEnter, "no formula row to hover")
		target.scripts.OnEnter(target)
		GameTooltip:Show()
	end,
}

-- One item tooltip with the CraftWise section: the item's own lines are Blizzard's (a stand-in here), the
-- section is ns.AddTooltipLines, the addon's code.
Screens.tooltip = {
	help = "An item tooltip with the CraftWise section",
	run = function(ctx)
		local ns, Layer = ctx.ns, ctx.Layer
		local id = ctx.fixture.products and ctx.fixture.products[1] or tonumber(ctx.opts.item)
		assert(id, "no item for the tooltip (the fixture gives one)")
		local tip = GameTooltip
		tip:SetOwner(UIParent, "ANCHOR_NONE")
		tip:SetItemByID(id)
		assert(ns.AddTooltipLines(tip, id), "CraftWise adds nothing to this item's tooltip")
		tip:Show()
	end,
}

-- The sale alert: ns.AuctionAlert.OnSale, the loot toast the addon puts up when an auction sells.
Screens.sale = {
	help = "The sale alert toast",
	run = function(ctx)
		local ns = ctx.ns
		local rec = ctx.fixture.sold
		assert(rec, "no sold auction for the alert (the fixture gives one)")
		ns.db.settings.saleToast = true
		assert(ns.AuctionAlert.OnSale("sold", rec), "no alert was shown")
		ctx.stub.now = ctx.stub.now + 1 -- past the fade-in, inside the time it stays
		ns.LootToast.Render(GetTime())
	end,
}

-- Sell > Disenchant (#453): the band table. The materials' prices and the samples are invented here (a preview
-- of the layout, not data): prices through the stub's Auctionator, a few pooled records, salvager records in
-- two bands (enough in one, too few in the other) and a missing price in one.
local function disenchant(ctx, kind, layout)
	do
		local ns, stub = ctx.ns, ctx.stub
		local G = ns.DisenchantGuide
		local names = ctx.itemNames or {}
		local price, n = { 10940, 10938, 10939, 10998, 11083, 11082, 11134, 11137, 11135, 11174, 11176, 11175, 16202, 16204, 16203 }, 0
		for _, id in ipairs(price) do
			n = n + 1
			stub.items[id] = stub.items[id] or { name = names[tostring(id)] or ("Material " .. id) }
			stub.ah[id], stub.ahAge[id] = 2500 + n * 900, 0
		end
		for _, row in ipairs(G.uncommon) do
			for _, id in ipairs({ row[3], row[4], row[5] }) do
				stub.items[id] = stub.items[id] or { name = names[tostring(id)] or ("Material " .. id) }
				stub.ah[id] = stub.ah[id] or (9000 + id % 7 * 4000)
				stub.ahAge[id] = 0
			end
		end
		stub.ah[G.uncommon[9][4]] = nil -- band 51-55: an essence without a price
		local prefix = ns.Disenchant.Prefix()
		local function key(id, level, class, mode) return ("%s%d:2:%d:%d:%s"):format(prefix, id, level, class, mode or "normal") end
		local function mat(total, hits, min, max) return { total = total, hits = hits, min = min, max = max } end
		DisenchantryDB = { disenchantSamples = {
			[key(7001, 24, 4)] = { count = 64, materials = { [10940] = mat(250, 48, 4, 6), [10998] = mat(14, 10, 1, 2) } },
			[key(7002, 27, 4)] = { count = 6, materials = { [11083] = mat(9, 5, 1, 2), [11082] = mat(1, 1, 1, 1) } },
			[key(7003, 33, 4, "salvager")] = { count = 31, materials = { [11083] = mat(110, 22, 2, 8), [11134] = mat(16, 8, 1, 3) } },
			[key(7004, 18, 4, "salvager")] = { count = 4, materials = { [10940] = mat(14, 3, 3, 5) } },
		} }
		open(ctx, "disenchant", function(M)
			ns.db.settings.disenchantKind = kind
			if layout then
				M.SetLayout(layout)
			end
		end)
	end
end

Screens.disenchant = { help = "Sell > Disenchant: value per item-level band (invented prices and samples)",
	run = function(ctx) disenchant(ctx, "armour") end }
Screens["disenchant-weapons"] = { help = "Sell > Disenchant, weapons", run = function(ctx) disenchant(ctx, "weapon") end }
Screens["settings-disenchant"] = { help = "Settings > Disenchant (the margin stepper)",
	run = function(ctx)
		ctx.ns.Main.UI().settingsGroup = "disenchant"
		open(ctx, "settings")
	end }
Screens["disenchant-docked"] = { help = "Sell > Disenchant in the docked layout (dockLeft)",
	run = function(ctx) disenchant(ctx, "armour", "dockLeft") end }

-- Make > Plan (#25): the skill plan of the sample profession from its skill to --target (default 175), learnable
-- recipes on. Every reagent and product of the profession gets an AH price by the sample's rule (vendor price, else
-- its sell price times a hashed 3 to 12), so recipes the character does not know can be planned too; one recipe is
-- skipped and the reputation/Favor ones stay blocked, so "Not in the plan" shows.
local function plan(ctx, openFirst)
	local ns, stub = ctx.ns, ctx.stub
	local prof = ctx.fixture.profession or 165
	local line = ns.SkillLineOf(prof)
	local function hash(id) return ((id * 2654435761) % 4294967296) / 4294967296 end
	local function price(id)
		if ns.VendorPrices and ns.VendorPrices[id] then return ns.VendorPrices[id] end
		return math.max(20, math.floor(math.max(ns.ItemSellPrices[id] or 0, 5) * (3 + 9 * hash(id))))
	end
	local names = ctx.itemNames or {}
	for id, r in pairs(ns.RecipeData) do
		if r.skillLine == line and r.reagents then
			for _, rg in ipairs(r.reagents) do
				stub.ah[rg.itemID] = stub.ah[rg.itemID] or price(rg.itemID)
				stub.items[rg.itemID] = stub.items[rg.itemID] or { name = names[tostring(rg.itemID)], sellPrice = ns.ItemSellPrices[rg.itemID] }
			end
			local o = r.output and r.output.itemID
			if o then
				stub.items[o] = stub.items[o] or { name = names[tostring(o)], sellPrice = ns.ItemSellPrices[o], quality = 2 }
				stub.ah[o] = stub.ah[o] or math.floor(price(o) * 1.4)
			end
		end
	end
	local o = ns.SkillPlan.Options(prof)
	o.target = tonumber(ctx.opts.target) or 175
	local M = open(ctx, "plan", function(M)
		M.UI().profession = prof
	end)
	if openFirst then
		local list = M.ListOf("plan")
		for _, row in ipairs(list.rows or {}) do
			if row.learn then
				list:Toggle(row)
				break
			end
		end
	end
	return M
end

Screens.plan = { help = "Make > Plan: the skill plan to --target (default 175), learnable recipes on",
	run = function(ctx) plan(ctx) end }
Screens["plan-open"] = { help = "Make > Plan with the first step that learns a recipe opened (where, sale, shopping)",
	run = function(ctx) plan(ctx, true) end }

return Screens
