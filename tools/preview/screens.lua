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
		M.SetSize(ctx.opts.windowWidth or m.width, ctx.opts.windowHeight or m.height, false)
		M.ApplyLayout()
	end
	M.Refresh()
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
		local id = ctx.fixture.products and ctx.fixture.products[1]
		assert(id, "no item for the alert (the fixture gives one)")
		ns.db.settings.saleToast = true
		local rec = { i = id, n = ns.Auctions.NameOf and ns.Auctions.NameOf({ i = id }), q = 1, unit = 61000, dep = 640, st = "sold",
			soldT = ctx.fixture.now, h = "H" }
		assert(ns.AuctionAlert.OnSale("sold", rec), "no alert was shown")
		ctx.stub.now = ctx.stub.now + 1 -- past the fade-in, inside the time it stays
		ns.LootToast.Render(GetTime())
	end,
}

return Screens
