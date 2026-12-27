-- Vendor loop alert (#186): after prices change, look for crafts that earn when sold to a vendor
-- (the #185 vendor check, ns.BuildRows rows: vendorProfit, vendorLoop) and tell the player once.
--   * A find = vendor profit above the minimum (Settings; default anything above 0) with the reagents at
--     today's prices; a loop = every reagent can be bought from a vendor. Known recipes, plus unlearned ones
--     when Make › Craft's Unlearned setting is on. An unknown price is never a find.
--   * One toast per check, for finds that are new or clearly better since the last notice: not announced
--     before, a loop that was not one before, or a profit at least 50 % above the announced one. What was
--     announced is kept in db.loopNotice; a find that goes away is forgotten, so it counts as new if it
--     comes back.
--   * Triggers (#345): FULL_PRICES only, which Market.lua sends when a full scan has been stored (FinishScan,
--     the ReplicateItems path) or a sync/import changed prices; debounced so a run of them gives one check.
--     Single-item searches (the sell frame, the AH panel's line searches, a browse), a merchant being seen and
--     every other PRICES_CHANGED do not run it. A click on "Check now" (Settings > Vendor loops) runs it at
--     once (Loops.CheckNow). The check only reads prices and recipes.
--   * Click on the toast: Make › Craft with the Vendor check chip on (and the best find's profession).
-- Pure parts (Finds, Fresh, Summary) take plain data so the specs can feed them.
--
-- Snipes (#315, part 2): the same check for the snipe list (Snipe.lua). Items on it whose cheapest listings at the
-- profit house, in our own fresh data, are at or below his max price (equal counts) go into the same toast
-- ("3 snipes under your max"); a click opens the AH panel when the auction house is open. What was announced is
-- kept in db.snipeNotice: an item is announced again only when it is new or its cheapest price fell. Nothing is
-- bought or searched by the toast.
local _, ns = ...

local Loops = {}
ns.Loops = Loops

Loops.DEBOUNCE = 4 -- seconds after the last price change before the check runs
Loops.BETTER = 1.5 -- announced again when the profit is at least this times the announced one

local function Settings()
	return ns.db and ns.db.settings or {}
end

function Loops.Enabled()
	return Settings().loopAlert ~= false
end

function Loops.MinProfit()
	return tonumber(Settings().loopAlertMin) or 0
end

Loops.SNIPE_FRESH = 30 * 60 -- seconds: an observation older than this is not "this scan" (#315)

function Loops.SnipeEnabled()
	return Settings().snipeAlert ~= false
end

-- The buying panel's figures (#328). Pure: they read nothing.
-- A basket line: `need` units at one known unit price (the market price CraftWise has). No price, no figure.
-- The mark is "about": one price for every unit, the listing's depth is not looked at.
function Loops.BasketLine(need, unit)
	if not (need and need > 0 and unit and unit > 0) then
		return nil
	end
	return { cost = need * unit, mark = "~" }
end

-- The snipes at the profit house right now, in list order. Read only.
function Loops.SnipeCheck()
	local house = ns.ProfitHouse and ns.ProfitHouse()
	if not (house and ns.Snipe and ns.Market and ns.Market.FreshBelow and #ns.Snipe.Entries() > 0) then
		return {}
	end
	return ns.Snipe.Finds(ns.Market.FreshBelow(house, time(), Loops.SNIPE_FRESH, ns.Snipe.LimitOf))
end

-- Snipes worth a notice against `notice` ([itemID] = { price } announced before): new, or cheaper than announced.
-- Returns them and the notice to keep (what is not listed cheap any more is forgotten).
function Loops.SnipeFresh(finds, notice)
	local fresh, keep = {}, {}
	for _, f in ipairs(finds) do
		local old = notice and notice[f.itemID]
		if not old or f.price < (old.price or 0) then
			fresh[#fresh + 1] = f
			keep[f.itemID] = { price = f.price }
		else
			keep[f.itemID] = old
		end
	end
	return fresh, keep
end

-- "3 snipes under your max"; nil without any.
function Loops.SnipeSummary(fresh)
	if #fresh == 0 then
		return nil
	end
	return ("%d %s under your max"):format(#fresh, #fresh == 1 and "snipe" or "snipes")
end

-- rows: ns.BuildRows rows. Returns the finds, best first: { recipeID, professionID, name, profit, loop,
-- outputItemID }. Rows of unlearned recipes only with includeUnlearned.
function Loops.Finds(rows, opts)
	opts = opts or {}
	local min = opts.min or 0
	local out = {}
	for _, r in ipairs(rows or {}) do
		if (r.status == "known" or opts.includeUnlearned) and r.vendorProfit and r.vendorProfit > min then
			out[#out + 1] = { recipeID = r.recipeID, professionID = opts.professionID, name = r.name,
				profit = r.vendorProfit, loop = r.vendorLoop and true or false, outputItemID = r.outputItemID,
				pct = r.costComplete and ns.Profit.Percent(r.vendorProfit, r.cost) or nil }
		end
	end
	return out
end

function Loops.Sort(finds)
	table.sort(finds, ns.Profit.ByPercent(true)) -- best return per gold first (#197)
	return finds
end

-- The finds worth a notice against `notice` ([recipeID] = { profit, loop } announced before), and the
-- notice to keep: every current find as it is now, nothing of what went away.
function Loops.Fresh(finds, notice)
	local fresh, keep = {}, {}
	for _, f in ipairs(finds) do
		local old = notice and notice[f.recipeID]
		if not old or (f.loop and not old.loop) or f.profit >= (old.profit or 0) * Loops.BETTER then
			fresh[#fresh + 1] = f
			keep[f.recipeID] = { profit = f.profit, loop = f.loop }
		else
			keep[f.recipeID] = old
		end
	end
	return fresh, keep
end

-- "2 vendor loops · 3 vendor profits": the counts of fresh finds (loops, then the rest); nil without any.
function Loops.Summary(fresh)
	local loops, profits = 0, 0
	for _, f in ipairs(fresh) do
		if f.loop then
			loops = loops + 1
		else
			profits = profits + 1
		end
	end
	local parts = {}
	if loops > 0 then
		parts[#parts + 1] = ("%d vendor %s"):format(loops, loops == 1 and "loop" or "loops")
	end
	if profits > 0 then
		parts[#parts + 1] = ("%d vendor %s"):format(profits, profits == 1 and "profit" or "profits")
	end
	if #parts == 0 then
		return nil
	end
	return table.concat(parts, " · ")
end

-- (ordered by profit %, rows without one last)
-- Every profession of this character: the finds, best first.
function Loops.Check()
	local all = {}
	local settings = Settings()
	for professionID in pairs(ns.LiveProfessions()) do
		local rows = ns.BuildRows(professionID, settings.includeUnlearned, "profit")
		for _, f in ipairs(Loops.Finds(rows, { includeUnlearned = settings.includeUnlearned, min = Loops.MinProfit(),
			professionID = professionID })) do
			all[#all + 1] = f
		end
	end
	return Loops.Sort(all)
end

-- Opens Make › Craft with the Vendor check chip on, on the profession of the find.
function Loops.Open(find)
	Settings().vendorCheck = true
	if find and find.professionID and ns.Main and ns.Main.UI then
		ns.Main.UI().profession = find.professionID
	end
	if ns.Main and ns.Main.Open then
		ns.Main.Open("craft")
	end
end

-- Checks the snipe list; returns the fresh finds (new or cheaper than announced).
function Loops.RunSnipes()
	if not (ns.db and Loops.SnipeEnabled()) then
		return {}
	end
	local ok, finds = pcall(Loops.SnipeCheck)
	if not ok then
		return {}
	end
	local fresh, keep = Loops.SnipeFresh(finds, ns.db.snipeNotice)
	ns.db.snipeNotice = keep
	return fresh
end

-- Runs the checks and shows one toast for what is fresh. Returns the fresh crafts and the fresh snipes.
function Loops.Run()
	if not ns.db then
		return {}, {}
	end
	local fresh, snipes = {}, Loops.RunSnipes()
	if Loops.Enabled() then
		local ok, finds = pcall(Loops.Check)
		if ok then
			local keep
			fresh, keep = Loops.Fresh(finds, ns.db.loopNotice)
			ns.db.loopNotice = keep
		end
	end
	local parts = {}
	for _, t in ipairs({ Loops.Summary(fresh) or false, Loops.SnipeSummary(snipes) or false }) do
		if t then
			parts[#parts + 1] = t
		end
	end
	local text = #parts > 0 and table.concat(parts, " · ") or nil
	if text and ns.LootToast and ns.LootToast.ShowCustom then
		local best, snipe = fresh[1], snipes[1]
		local itemID = best and best.outputItemID or snipe and snipe.itemID
		local detail = best and best.name
		if not detail then
			local name = ns.Basket and ns.Basket.ItemName(snipe.itemID) or tostring(snipe.itemID)
			detail = (snipe.atLeast and "%s, %d or more" or "%s ×%d"):format(name, snipe.units)
		end
		ns.LootToast.ShowCustom({
			key = "loops", icon = itemID and C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemID) or nil,
			itemID = not best and snipe.itemID or nil, text = text, detail = detail,
			copper = best and best.profit or nil,
			sourceText = not best and "Snipe list" or nil, duration = 10,
			onClick = function()
				if not best then
					-- Only snipes: the list is in the AH panel, next to the open auction house.
					if not (ns.AHPanel and ns.AHPanel.Show and ns.AHPanel.Show()) then
						ns.Print("Open the auction house: the snipe list is in CraftWise's panel next to it.")
					end
				elseif IsShiftKeyDown and IsShiftKeyDown() and ns.Basket then
					-- Shift-click puts the best find into the basket (one craft) and opens Make › Basket.
					ns.Basket.Add(best.recipeID, best.professionID, 1)
					if ns.Main and ns.Main.Open then
						ns.Main.Open("basket")
					end
				else
					Loops.Open(best)
				end
			end,
		})
	end
	return fresh, snipes
end

local pending = false
local function Schedule()
	if pending or not (ns.db and (Loops.Enabled() or Loops.SnipeEnabled())) then
		return
	end
	pending = true
	C_Timer.NewTimer(Loops.DEBOUNCE, ns.Timed("Loops.lua check", function()
		pending = false
		Loops.Run()
	end))
end
Loops.Schedule = Schedule

-- Only a stored full scan or a sync brings a full price set (#345); PRICES_CHANGED, which every single-item
-- search sends too, does not start the check any more.
ns.Listen("FULL_PRICES", Schedule)

-- The button: the same check now, whatever the debounce says. Says what it found, as a toast shows only what is new.
function Loops.CheckNow()
	if not ns.db then
		return 0
	end
	local fresh, snipes = Loops.Run()
	local n = #fresh + #snipes
	ns.Print(n > 0 and ("Check done: %d new."):format(n) or "Check done: nothing new.")
	return n
end
Loops.CheckNow = ns.Timed("Loops.lua check now", Loops.CheckNow)
