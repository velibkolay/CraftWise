-- Leveling view (issue #15): which known recipe levels a profession for the least money.
--
-- For every learned recipe at your current skill:
--   chance p      chance that one craft gives a skill point (see Chance below)
--   cost C        reagents at the Level view's cost basis (#47): cheapest of vendor and AH, or paid
--                 cost; an intermediate a known recipe makes costs min(buy, craft)
--   sale S        what the crafted item brings: AH price (profit house and basis, #26) after that
--                 house's cut when the AH rule says the AH is worth it (and the item isn't
--                 soulbound), otherwise the vendor price. No AH sale where the cut is unverified.
--   net           C - S per craft (negative = the craft makes money)
--   crafts/point  1 / p
--   per point     net / p = expected money spent (or earned, when negative) per skill point
-- Ranking (Leveling.Better, #364, changed by Veli 2026-12-24, #472): recipes that earn money or cost nothing
-- (net <= 0) first, among themselves as in #364: the highest chance (whole percent), then the most earned per
-- craft. Money is never multiplied by crafts per point there: net / p grows as the chance falls, so a
-- near-grey recipe needing 8 crafts per point would beat an orange one that gives a point on every craft.
-- Then the recipes that cost money: the lowest cost per point (net / p) first, then the higher chance.
-- A recipe with a spell cooldown (Mooncloth: one craft in days) can't level anything, so its row, with a figure,
-- ranks after every row without a cooldown (and before rows without a figure); among themselves the order
-- above applies. "Per point" stays as a figure. Nothing is guessed: a recipe without a chance or without reagent
-- prices is listed last with the reason.
local _, ns = ...

local Leveling = {}
ns.Leveling = Leveling

Leveling.MIN_CRAFTS = 5 -- recorded crafts needed before a rate counts
Leveling.BINS = 4 -- stages between the yellow and the grey threshold

-- Position between the yellow (f = 1) and the grey threshold (f -> 0), in BINS stages.
-- Stage 1 = closest to yellow (best chance), stage BINS = closest to grey.
function Leveling.Stage(skill, yellow, grey)
	if not (skill and yellow and grey) or grey <= yellow or skill < yellow or skill >= grey then
		return nil
	end
	local f = (grey - skill) / (grey - yellow) -- (0, 1]
	local stage = Leveling.BINS - math.ceil(f * Leveling.BINS) + 1
	return math.max(1, math.min(Leveling.BINS, stage))
end

-- Recorded crafts pooled three ways: per recipe and stage, per stage (all recipes of the same
-- profession), per client colour (yellow 1 / green 2) of the same profession for recipes without
-- thresholds. Pools never mix professions (#44): a Cooking craft says nothing about the chance of a
-- Leatherworking one. A recipe whose profession is unknown joins only its own per-recipe pool.
local function Pools()
	local byRecipeStage, byStage, byColor = {}, {}, {}
	local function add(t, key, n, ups)
		local e = t[key] or { n = 0, ups = 0 }
		t[key] = e
		e.n, e.ups = e.n + n, e.ups + ups
	end
	for recipeID, bySkill in pairs(ns.db and ns.db.skillups or {}) do
		local yellow, grey = ns.RecipeThresholds(recipeID)
		local line = ns.RecipeLine(recipeID)
		for skill, e in pairs(bySkill) do
			-- At 75/150/225/300 an old craft may have been made at the rank cap, where no point is possible
			-- (#472): only the crafts recorded with the cap checked (e.c) count there. Nothing is deleted.
			local n, ups = e.n, e.ups
			if ns.CapSkill(skill) then
				n, ups = e.c and e.c.n or 0, e.c and e.c.ups or 0
			end
			if n > 0 then
				local stage = Leveling.Stage(skill, yellow, grey)
				if stage then
					add(byRecipeStage, recipeID .. ":" .. stage, n, ups)
					if line then
						add(byStage, line .. ":" .. stage, n, ups)
					end
				end
				if line and (e.d == 1 or e.d == 2) then
					add(byColor, line .. ":" .. e.d, n, ups)
				end
			end
		end
	end
	return { recipeStage = byRecipeStage, stage = byStage, color = byColor }
end
Leveling.Pools = Pools

-- Pools for many lookups in a row (the profession window asks once per visible recipe).
local cached
function Leveling.CachedPools()
	cached = cached or Pools()
	return cached
end
ns.Listen("SKILLUPS_CHANGED", function()
	cached = nil
end)
ns.Listen("RECIPES_CHANGED", function()
	cached = nil -- which profession a recipe belongs to may have changed
end)

-- Chance of a skill point from one craft, and where it comes from.
-- Returns p (0..1 or nil), info = { kind, n, ups, stage }
--   orange: below the recipe's yellow threshold (or client says orange) -> always a point
--   grey:   at or above the grey threshold (or client says grey) -> never
--   color:  all your crafts of the same profession at the same client colour (recipes without thresholds)
--   formula: with thresholds, always (grey - skill) / (grey - yellow) (SkillUp Forever's approach; Veli
--            2026-12-24, #472, replacing the 2026-10-05 choice that own crafts replace it: it matches 1,973
--            recorded crafts). info.n/ups (this recipe) are the own crafts
--            at that stage, for display only.
function Leveling.Formula(skill, yellow, grey)
	if not (skill and yellow and grey) or grey <= yellow or skill < yellow or skill >= grey then
		return nil
	end
	return (grey - skill) / (grey - yellow)
end

function Leveling.Chance(recipeID, difficulty, skill, pools)
	pools = pools or Pools()
	local yellow, grey = ns.RecipeThresholds(recipeID)
	local line = ns.RecipeLine(recipeID)
	if yellow and skill then
		if skill >= grey then
			return 0, { kind = "grey" }
		elseif skill < yellow then
			return 1, { kind = "orange" }
		end
		-- The formula decides (#472); your own crafts at this stage ride along for display only.
		local stage = Leveling.Stage(skill, yellow, grey)
		local own = pools.recipeStage[recipeID .. ":" .. stage]
		local all = line and pools.stage[line .. ":" .. stage]
		return Leveling.Formula(skill, yellow, grey), { kind = "formula", stage = stage,
			skill = skill, yellow = yellow, grey = grey,
			n = own and own.n or 0, ups = own and own.ups or 0 }
	end
	if difficulty == 0 then
		return 1, { kind = "orange" }
	elseif difficulty == 3 then
		return 0, { kind = "grey" }
	elseif difficulty == 1 or difficulty == 2 then
		local c = line and pools.color[line .. ":" .. difficulty]
		if c and c.n >= Leveling.MIN_CRAFTS then
			return c.ups / c.n, { kind = "color", n = c.n, ups = c.ups, color = difficulty }
		end
		return nil, { kind = "nodata", n = c and c.n or 0 }
	end
	return nil, { kind = "nodata", n = 0 }
end

-- Chance with Working Overtime at rank 1..5: the base chance + 4% of itself per rank, at most 100%. The rank
-- is 4% in the client data; the server's x1.2 at rank 5 rests on one player's log (cjber/skillup-forever#741),
-- so this is shown as an estimate in tooltips only, never in the figure, the ranking or the plans.
function Leveling.WithOvertime(p, rank)
	if not p or not rank or rank < 1 then
		return nil
	end
	return math.min(1, p * (1 + 0.04 * rank))
end

-- "With Working Overtime 3/5: about 45% (estimate, not in the figures)", or nil when the rank is unreadable, 0
-- or the rounded figure would equal the base one.
function Leveling.OvertimeText(p)
	local rank = ns.WorkingOvertimeRank and ns.WorkingOvertimeRank()
	local with = Leveling.WithOvertime(p, rank)
	if with then
		local shown = math.floor(with * 100 + 0.5)
		if shown == math.floor(p * 100 + 0.5) then
			return nil -- nothing to add: a 100% recipe gets no line
		end
		return ("With Working Overtime %d/5: about %d%% (estimate, not in the figures)"):format(rank, shown)
	end
end

local function Soulbound(itemID)
	local getInfo = C_Item and C_Item.GetItemInfo
	return getInfo and select(14, getInfo(itemID)) == 1 or false -- bindType 1 = bind on pickup
end

-- What one craft's output brings, by the same rule as the Bags view.
-- Returns copper (nil when unknown), source "auction" | "vendor" | "none", details
function Leveling.Sale(output)
	if not output then
		return 0, "none", {}
	end
	local q = output.quantity or 1
	local each = ns.GetVendorSellPrice(output.itemID)
	local vendor = each and each > 0 and math.floor(each * q) or nil
	local quote = not Soulbound(output.itemID) and ns.AuctionQuote(output.itemID) or nil
	local ah = quote and quote.copper
	local cut, cutInfo = nil, nil
	if quote then
		cut, cutInfo = ns.AuctionCut(quote)
	end
	local ahNet = ah and cut and math.floor(ah * (1 - cut) * q) or nil
	local details = { vendor = vendor, ahNet = ahNet, ahGross = ah and math.floor(ah * q) or nil, cut = cut,
		label = quote and quote.label, cutUnverified = ah and not cut or nil,
		cutText = cutInfo and cutInfo.text, cutDiffers = cutInfo and cutInfo.differs }
	if ahNet and (not vendor or ns.AuctionWorthIt(ahNet, vendor)) then
		return ahNet, "auction", details
	elseif vendor then
		return vendor, "vendor", details
	end
	return nil, "unknown", details
end

-- The Level up order (#364, changed 2026-12-24 by Veli, #472): true when row a ranks before row b.
--   1. rows with a "per point" figure before rows without one
--   2. rows without a spell cooldown before rows with one (the plan leaves those out too)
--   3. rows that earn or cost nothing (net <= 0) before rows that cost money
--   4. earning rows: higher chance first (whole percent, as the Chance column shows it), then the most
--      earned per craft
--   5. costing rows: lowest net / chance (cost per point) first, then the higher chance
--   6. name
local function Percent(p)
	return math.floor((p or 0) * 100 + 0.5)
end

function Leveling.Better(a, b)
	local pa, pb = a.perPoint, b.perPoint
	if (pa == nil) ~= (pb == nil) then
		return pa ~= nil
	end
	if pa ~= nil then
		local cda = a.cooldown and a.cooldown.kind == "spell" or false
		local cdb = b.cooldown and b.cooldown.kind == "spell" or false
		if cda ~= cdb then
			return cdb
		end
		local ea, eb = (a.net or 0) <= 0, (b.net or 0) <= 0
		if ea ~= eb then
			return ea
		end
		local ca, cb = Percent(a.chance), Percent(b.chance)
		if ea then
			if ca ~= cb then
				return ca > cb
			end
			if a.net ~= b.net then
				return a.net < b.net
			end
		else
			if pa ~= pb then
				return pa < pb
			end
			if ca ~= cb then
				return ca > cb
			end
		end
	end
	return tostring(a.name or "") < tostring(b.name or "")
end

-- Current skill: the client's live value, else what the profession window showed last.
function ns.ProfessionSkill(professionID)
	local live = ns.LiveSkill and ns.LiveSkill(professionID)
	local prof = ns.charDB and ns.charDB.professions[professionID]
	return live or (prof and prof.skill)
end

function ns.LevelingRows(professionID)
	local prof = ns.charDB and ns.charDB.professions[professionID]
	if not prof then
		return {}, nil
	end
	local skill = ns.ProfessionSkill(professionID)
	local pools = Pools()
	local rows = {}
	for _, r in ipairs(ns.BuildRows(professionID, false, "level")) do
		local recipe = prof.recipes[r.recipeID] or {}
		local p, info = Leveling.Chance(r.recipeID, recipe.difficulty, skill, pools)
		if info.kind ~= "grey" then
			local output = recipe.output
			if not output and r.outputItemID then
				output = select(2, ns.RecipeFallback(r.recipeID))
			end
			local sale, saleSource, saleDetails = Leveling.Sale(not r.noItemOutput and output or nil)
			r.chance, r.chanceInfo = p, info
			r.saleValue, r.saleSource, r.saleDetails = sale, saleSource, saleDetails
			r.thresholdYellow, r.thresholdGrey = ns.RecipeThresholds(r.recipeID)
			if r.costComplete then
				r.net = r.cost - (sale or 0)
				if p and p > 0 then
					r.craftsPerPoint = 1 / p
					r.perPoint = r.net / p
				end
			end
			rows[#rows + 1] = r
		end
	end
	return rows, skill
end

----------------------------------------------------------------------------------------------------
-- Skill plan (#25, extended by Veli 2026-12-08): the cheapest way from your skill to a target skill with the
-- recipes you know and, when asked, the ones you can learn or buy on the way. Greedy per skill point, as the
-- advisor's prototype (level_path.py): at each skill the recipe with the lowest
--   net / chance + learn fee / FEE_POINTS      when the craft costs money (net = reagents - what it brings back > 0)
--   net + learn fee / FEE_POINTS               when it earns (net <= 0): not divided by the chance, or a
--                                              near-grey recipe would win on earnings per point (#364's trap)
-- gives the next point (#472: cheap points before fast ones). Chance = Leveling.Chance at that skill: orange 1, grey 0, else the formula. Chances under PMIN are used only when nothing else gives a
-- point (long grinds next to grey cost time and flood the AH).
-- Prices: reagents at a bulk price one cheap listing cannot set (Plan.Robust, Veli's rule of 2026-12-06), else the
-- vendor when cheaper; intermediates a known recipe makes cost min(buy, craft). A craft sells at the AH (after the
-- cut, when the AH rule says the AH is worth it) for SALE_DAYS of TSM's region sales, the rest at the vendor;
-- without sales data at the vendor. Your bags, bank and mail are taken off the shopping list step by step.
-- Never planned, listed with the reason instead: recipes that need a reputation or Merchant's Favor you lack, the
-- other faction, a drop or a quest, recipes with a cooldown, recipes with an unpriced reagent and the ones you skip.
-- Learn data: what CraftWise recorded at trainers and vendors wins over What's Training?'s tables
-- (ns.RecipeLearn, Data/RecipeVendors.lua), which are labelled "not seen in game".
----------------------------------------------------------------------------------------------------
local Plan = {}
ns.SkillPlan = Plan

Plan.PMIN = 0.10 -- a chance under this only when no recipe has a better one (#472)
Plan.FEE_POINTS = 6 -- a learn fee counts as spread over this many points
Plan.SALE_DAYS = 1.5 -- the AH takes this many days of region sales of one item, the rest goes to the vendor
Plan.SALE_RATE = 0.25 -- TSM region sale rate below this: no AH sale counted
Plan.OUTLIER = 0.75 -- a quote under this share of the reference price is one cheap listing
Plan.MAX_SKILL = 300
Plan.MAX_DEPTH = 3 -- intermediates expanded on the shopping list, at most this deep

local function Median(list)
	table.sort(list)
	local n = #list
	if n == 0 then
		return nil
	elseif n % 2 == 1 then
		return list[(n + 1) / 2]
	end
	return (list[n / 2] + list[n / 2 + 1]) / 2
end

-- One unit at auction where one cheap listing does not set the price. ref = the median of TSM's market and recent
-- values and CraftWise's own typical (the median of 3 days); the quote (ns.AuctionQuote) is dropped when it is under
-- OUTLIER x ref. buy = the higher of the quote and ref (bulk mats are bought up the listings), sell = the lower.
-- { buy, sell, quote, ref, outlier, label } or nil without any price.
function Plan.Robust(itemID)
	local quote = ns.AuctionQuote(itemID)
	local refs = {}
	for _, source in ipairs({ "DBMarket", "DBRecent" }) do
		local v = ns.TSM and ns.TSM.Value(itemID, source)
		if v then
			refs[#refs + 1] = v
		end
	end
	if quote and quote.basis == "typical" then
		refs[#refs + 1] = quote.copper
	end
	local ref = Median(refs)
	local q = quote and quote.copper
	local outlier = (q and ref and q < Plan.OUTLIER * ref) or nil
	if outlier then
		q = nil
	end
	local a, b = q or ref, ref or q
	if not a then
		return nil
	end
	return { buy = math.floor(math.max(a, b) + 0.5), sell = math.floor(math.min(a, b) + 0.5), quote = quote, ref = ref,
		outlier = outlier, label = quote and quote.label or ns.TSM_LABEL }
end

-- One unit of a reagent to buy: the vendor when it is no dearer, else the robust AH price.
function Plan.BulkBuy(itemID)
	local vendor = ns.GetVendorBuyPrice(itemID)
	local r = Plan.Robust(itemID)
	if vendor and (not r or vendor <= r.buy) then
		return { copper = vendor, source = "vendor", label = "vendor" }
	elseif r then
		return { copper = r.buy, source = "auction", label = r.label, outlier = r.outlier }
	end
	return nil
end

-- Price functions for ns.BuildRows and Profit: the Level up view's, with the bulk buy price.
function Plan.Prices()
	local prices = ns.ReagentPrices("level", "ah")
	local memo = {}
	prices.buy = function(itemID)
		local v = memo[itemID]
		if v == nil then
			v = Plan.BulkBuy(itemID) or false
			memo[itemID] = v
		end
		return v or nil
	end
	return prices
end

-- What one craft brings back: { vendor (copper per craft), ah (after the cut, nil when the AH is no option), cap
-- (crafts the AH takes), why (no AH: "bop" | "noprice" | "cut" | "rule"; no cap: "nodemand" | "rate"), perDay }.
function Plan.Sale(itemID, quantity)
	if not itemID then
		return { vendor = 0, cap = 0, none = true }
	end
	local q = quantity or 1
	local each = ns.GetVendorSellPrice(itemID)
	local out = { vendor = each and each > 0 and math.floor(each * q) or 0, cap = 0 }
	if Soulbound(itemID) then
		out.why = "bop"
		return out
	end
	local r = Plan.Robust(itemID)
	local cut = r and r.quote and ns.AuctionCut(r.quote)
	if not (r and cut) then
		out.why = r and "cut" or "noprice"
		return out
	end
	local ahNet = math.floor(r.sell * (1 - cut) * q)
	if out.vendor > 0 and not ns.AuctionWorthIt(ahNet, out.vendor) then
		out.why = "rule"
		return out
	end
	out.ah, out.outlier = ahNet, r.outlier
	local d = ns.TSM and ns.TSM.Demand(itemID)
	if d and d.perDay and (d.rate or 0) >= Plan.SALE_RATE then
		out.cap, out.perDay = math.floor(d.perDay * Plan.SALE_DAYS / q), d.perDay
	else
		out.why = d and "rate" or "nodemand"
	end
	return out
end

----------------------------------------------------------------------------------------------------
-- What the character can learn now
----------------------------------------------------------------------------------------------------

local function Faction()
	local f = UnitFactionGroup and UnitFactionGroup("player")
	return f == "Horde" and "H" or f == "Alliance" and "A" or nil
end

-- Your standing with a faction (reaction 1..8), nil when the client has none.
local function Standing(factionID)
	local R = C_Reputation
	if not (R and R.GetFactionDataByID) then
		return nil
	end
	local ok, f = pcall(R.GetFactionDataByID, factionID)
	local reaction = ok and type(f) == "table" and f.reaction
	return type(reaction) == "number" and reaction or nil
end

function Plan.StandingName(n)
	return (ns.Merchant and ns.Merchant.StandingLabel(n)) or ("standing " .. tostring(n))
end

function Plan.FactionName(id)
	return ns.RecipeLearnFactions and ns.RecipeLearnFactions[id] or ("faction " .. tostring(id))
end

-- The client facts the plan reads, in one place (specs pass their own).
function Plan.Env()
	local balance = ns.Crates and ns.Crates.Balance and ns.Crates.Balance()
	local counter = ns.Holdings and ns.Holdings.Counter and ns.Holdings.Counter()
	return { faction = Faction(), standing = Standing, favor = balance and balance.balance or 0,
		count = counter or function()
			return 0
		end, prices = Plan.Prices() }
end

local function Learn(recipeID)
	return ns.RecipeLearn and ns.RecipeLearn[recipeID] or {}
end

-- The skill an unlearned recipe needs: seen at a trainer, else the recipe item (client data), else What's Training?.
function Plan.Required(recipeID, row)
	local seen = ns.db and ns.db.trainer[recipeID]
	if seen and seen.required and seen.required > 0 then
		return seen.required
	end
	return (row and row.required) or Learn(recipeID).skill
end

local function TeachItem(recipeID)
	local v = ns.RecipeVendors and ns.RecipeVendors[recipeID]
	local s = ns.SourceData and ns.SourceData[recipeID]
	return (v and v.item) or (s and s.item)
end

-- The first vendor of your side that sells it: text, seen. otherOnly = it is sold, but by the other side only.
local function OwnVendor(recipeID)
	local other = false
	for _, w in ipairs(ns.RecipeWhere(recipeID)) do
		if w.kind == "vendor" then
			if w.own then
				return (w.text:gsub("^Vendor: ", ""):gsub(" %- .*$", "")), w.origin == "seen", w.label
			end
			other = true
		end
	end
	local entry = ns.RecipeVendors and ns.RecipeVendors[recipeID]
	return nil, nil, nil, other or (entry and entry[1] ~= nil) or false
end

-- What a vendor asks for the teaching item: recorded at a vendor (Sources, the merchant recorder), else its list
-- price (client ItemSparse BuyPrice). copper, label; nil when neither knows.
local function VendorPrice(recipeID)
	local cost, source = ns.LearnCost(recipeID)
	if source == "vendor" then
		return cost, "seen by you"
	end
	local item = TeachItem(recipeID)
	if item and ns.Merchant and ns.Merchant.Sellers then
		for _, s in ipairs(ns.Merchant.Sellers(item)) do
			if s.unit then
				return math.floor(s.unit + 0.5), "seen by you"
			end
		end
	end
	local price = Learn(recipeID).price
	if price then
		return price, "list price (client data)"
	end
	return nil
end

local KIND_ORDER = { trainer = 1, vendor = 2, auction = 3 }

-- How an unlearned recipe is learned now: { kind = "trainer" | "vendor" | "auction", cost (copper, nil when no
-- source knows it), favor, where, label, seen, bop } or nil, { kind, text } when you cannot learn it now.
function Plan.Route(recipeID, env)
	local learn = Learn(recipeID)
	local L = ns.L
	if learn.faction and env.faction and learn.faction ~= env.faction then
		return nil, { kind = "faction", text = learn.faction == "A" and L["Alliance only"] or L["Horde only"] }
	end
	if learn.rep then
		local met, name = false, nil
		for i = 1, #learn.rep - 1, 2 do
			local id, need = learn.rep[i], learn.rep[i + 1]
			local have = env.standing(id)
			if have and have >= need then
				met = true
				break
			end
			if have or not name then -- name the faction you have a standing with, else the first
				name = (L["needs %s with %s"]):format(Plan.StandingName(need), Plan.FactionName(id))
			end
		end
		if not met then
			return nil, { kind = "rep", text = name }
		end
	end
	if learn.favor and (env.favor or 0) < learn.favor then
		return nil, { kind = "favor", text = (L["needs %d Merchant's Favor, you have %d"]):format(learn.favor, env.favor or 0) }
	end
	local routes = {}
	local seen = ns.db and ns.db.trainer[recipeID]
	if seen then
		routes[#routes + 1] = { kind = "trainer", cost = seen.fee or 0, seen = true, label = "seen by you",
			where = seen.npc and (seen.npc .. (seen.zone and (", " .. seen.zone) or "")) or nil }
	elseif learn.how and learn.how:find("t", 1, true) then
		routes[#routes + 1] = { kind = "trainer", cost = learn.fee, label = ns.WT_LABEL }
	end
	local vendor, vendorSeen, vendorLabel, otherOnly = OwnVendor(recipeID)
	if vendor then
		local cost, costLabel = VendorPrice(recipeID)
		routes[#routes + 1] = { kind = "vendor", cost = cost, where = vendor, seen = vendorSeen, label = vendorLabel,
			costLabel = costLabel, favor = learn.favor, bop = learn.bop }
	end
	local item = TeachItem(recipeID)
	if item and not learn.bop then
		local quote = ns.AuctionQuote(item) -- one pattern: the cheapest listing is what you pay
		if quote then
			routes[#routes + 1] = { kind = "auction", cost = quote.copper, label = quote.label }
		end
	end
	table.sort(routes, function(a, b)
		if (a.cost == nil) ~= (b.cost == nil) then
			return a.cost ~= nil
		end
		if a.cost and a.cost ~= b.cost then
			return a.cost < b.cost
		end
		return KIND_ORDER[a.kind] < KIND_ORDER[b.kind]
	end)
	if routes[1] then
		return routes[1]
	end
	local how = learn.how or ""
	if otherOnly or how:find("v", 1, true) then
		return nil, { kind = "faction", text = L["sold by the other faction only"] }
	elseif how:find("d", 1, true) then
		return nil, { kind = "drop", text = L["drop only, none on the AH"] }
	elseif how:find("q", 1, true) then
		return nil, { kind = "quest", text = L["quest reward"] }
	end
	return nil, { kind = "source", text = L["no known source"] }
end

----------------------------------------------------------------------------------------------------
-- Options and the plan
----------------------------------------------------------------------------------------------------

-- Saved per character and profession: { learnable (default on), target, learnCap (nil = the target), skip = { [id] } }
function Plan.Options(professionID)
	local char = ns.charDB
	char.planner = type(char.planner) == "table" and char.planner or {}
	local o = char.planner[professionID]
	if type(o) ~= "table" then
		o = {}
		char.planner[professionID] = o
	end
	o.skip = type(o.skip) == "table" and o.skip or {}
	if o.learnable == nil then
		o.learnable = true
	end
	return o
end

-- The numbers one plan uses: from (your skill), target (saved, else your skill cap), learnCap, maxSkill.
function Plan.Resolve(professionID, o)
	local prof = ns.charDB and ns.charDB.professions[professionID] or {}
	local from = ns.ProfessionSkill(professionID) or prof.skill or 1
	local maxSkill = prof.maxSkill
	local target = math.max(from, math.min(o.target or maxSkill or Plan.MAX_SKILL, Plan.MAX_SKILL))
	local cap = math.min(o.learnCap or target, Plan.MAX_SKILL)
	return { from = from, target = target, learnCap = cap, maxSkill = maxSkill, learnable = o.learnable,
		skip = o.skip or {} }
end

local function PriceNames(missing)
	local names = {}
	for i, id in ipairs(missing or {}) do
		if i > 2 then
			names[#names + 1] = "..."
			break
		end
		local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
		names[#names + 1] = type(name) == "string" and name or ("item " .. id)
	end
	return table.concat(names, ", ")
end

-- The recipes the plan may use (cands) and the ones it may not, with the reason (blocked). Only recipes that can
-- matter between `from` and `target` are looked at: not grey at `from`, learnable below `target` and up to the
-- learn cap. info counts what was left out silently: no thresholds, above the learn cap.
function Plan.Candidates(professionID, opts, env)
	local L = ns.L
	local rows = ns.BuildRows(professionID, opts.learnable, "level", nil, env.prices)
	local cands, blocked, info = {}, {}, { noThresholds = 0, aboveCap = 0 }
	for _, r in ipairs(rows) do
		local id = r.recipeID
		local yellow, grey = ns.RecipeThresholds(id)
		local known = r.status == "known"
		if not yellow then
			info.noThresholds = info.noThresholds + 1
		elseif grey > opts.from and (known or opts.learnable) then
			local required = known and 0 or Plan.Required(id, r)
			local c = { recipeID = id, name = r.name, icon = r.icon, known = known, required = required, yellow = yellow,
				grey = grey, cost = r.cost, lines = r.reagents, outputItemID = r.outputItemID,
				outputQuantity = r.outputQuantity or 1, noItemOutput = r.noItemOutput }
			local relevant, why = true, nil
			if not known and not required and yellow >= opts.target then
				relevant = false -- learn skill unknown, and orange up to the target: it can't matter here
			elseif not known and required and required >= opts.target then
				relevant = false
			elseif not known and required and required > opts.learnCap then
				relevant = false
				info.aboveCap = info.aboveCap + 1
			end
			if relevant then
				if opts.skip[id] then
					why = { kind = "skip", text = L["skipped by you"] }
				elseif r.cooldown and r.cooldown.kind == "spell" then
					why = { kind = "cooldown", text = L["has a cooldown"] }
				elseif not known and not required then
					why = { kind = "skill", text = L["learn level unknown"] }
				elseif not known then
					c.route, why = Plan.Route(id, env)
				end
				if not why and not r.costComplete then
					why = { kind = "price", text = (L["no price for %s"]):format(PriceNames(r.missing)) }
				end
				if why then
					c.blocked = why
					blocked[#blocked + 1] = c
				else
					c.sale = Plan.Sale(not r.noItemOutput and r.outputItemID or nil, c.outputQuantity)
					cands[#cands + 1] = c
				end
			end
		end
	end
	table.sort(blocked, function(a, b)
		if (a.required or 0) ~= (b.required or 0) then
			return (a.required or 0) < (b.required or 0)
		end
		return tostring(a.name) < tostring(b.name)
	end)
	return cands, blocked, info
end

-- The shopping list of `crafts` crafts of a candidate: one line per reagent (need, have = held and taken off
-- `have`, buy, unit, source); a reagent cheaper to make than to buy is made (make = count) from the lines under it
-- (depth + 1).
local function Shop(out, itemID, need, depth, env, have, via)
	if have[itemID] == nil then
		have[itemID] = env.count(itemID) or 0
	end
	local held = math.min(have[itemID], need)
	have[itemID] = have[itemID] - held
	local rest = need - held
	local unit = ns.Profit.UnitCost(itemID, env.prices)
	local line = { itemID = itemID, need = need, have = held, buy = rest, depth = depth, via = via,
		unit = unit and unit.copper, source = unit and unit.source }
	out[#out + 1] = line
	if rest > 0 and unit and unit.crafted and unit.recipe and depth < Plan.MAX_DEPTH then
		local outQ = unit.recipe.output and unit.recipe.output.quantity or 1
		local times = math.ceil(rest / outQ)
		line.make, line.buy, line.unit = rest, 0, unit.buyUnit
		for _, rg in ipairs(unit.recipe.reagents or {}) do
			Shop(out, rg.itemID, rg.quantity * times, depth + 1, env, have, itemID)
		end
	elseif unit and unit.crafted then -- made deeper than MAX_DEPTH: bought instead
		line.unit, line.source = unit.buyUnit, unit.buySource
	end
	return out
end

-- Better pick at one skill: lower score, then the higher chance, then the name.
local function Beats(score, p, c, best)
	if not best then
		return true
	end
	if math.abs(score - best.score) > 1e-6 then
		return score < best.score
	end
	if p ~= best.p then
		return p > best.p
	end
	return tostring(c.name) < tostring(best.c.name)
end

-- The plan: { from, target, reached, stop (skill where no recipe gives a point), steps, blocked, info, totals }.
-- A step: { recipeID, name, icon, from, to (skill after it), crafts (whole), chanceLow, chanceHigh,
--   cost (reagents per craft), sale = { ah, vendor, ahCrafts }, mats (crafts x cost), back (what the crafts bring),
--   net (mats - back), learn (route when the step needs the recipe learned first, else nil), shop (lines), cash }.
function Plan.Build(professionID, opts, env)
	env = env or Plan.Env()
	local cands, blocked, info = Plan.Candidates(professionID, opts, env)
	local pools = Leveling.Pools()
	local made, got, points = {}, {}, {}
	local s, stop = opts.from, nil
	while s < opts.target do
		local best
		for pass = 1, 2 do
			for _, c in ipairs(cands) do
				if c.required <= s and s < c.grey then
					local p, cinfo = Leveling.Chance(c.recipeID, nil, s, pools)
					if p and p > 0 and (pass == 2 or p >= Plan.PMIN) then
						local sale = (c.sale.ah and (made[c] or 0) < c.sale.cap) and c.sale.ah or c.sale.vendor
						local fee = (c.known or got[c]) and 0 or (c.route.cost or 0)
						local net = c.cost - sale
						local score = (net > 0 and net / p or net) + fee / Plan.FEE_POINTS
						if Beats(score, p, c, best) then
							best = { c = c, p = p, kind = cinfo and cinfo.kind, score = score }
						end
					end
				end
			end
			if best then
				break
			end
		end
		if not best then
			stop = s
			break
		end
		made[best.c] = (made[best.c] or 0) + 1 / best.p
		points[#points + 1] = { skill = s, c = best.c, p = best.p, kind = best.kind, first = not got[best.c] }
		got[best.c] = true
		s = s + 1
	end
	-- consecutive points of one recipe make a step
	local steps = {}
	for _, pt in ipairs(points) do
		local last = steps[#steps]
		if last and last.c == pt.c then
			last.to, last.sum = pt.skill + 1, last.sum + 1 / pt.p
			last.chanceLow, last.chanceHigh = math.min(last.chanceLow, pt.p), math.max(last.chanceHigh, pt.p)
		else
			steps[#steps + 1] = { c = pt.c, from = pt.skill, to = pt.skill + 1, sum = 1 / pt.p, chanceLow = pt.p,
				chanceHigh = pt.p, first = pt.first }
		end
	end
	local have, sold = {}, {}
	local totals = { mats = 0, back = 0, learn = 0, favor = 0, cash = 0, crafts = 0, learnUnknown = 0, learns = 0 }
	for _, st in ipairs(steps) do
		local c = st.c
		st.recipeID, st.name, st.icon, st.known = c.recipeID, c.name, c.icon, c.known
		st.outputItemID, st.yellow, st.grey = c.outputItemID, c.yellow, c.grey
		st.crafts = math.ceil(st.sum - 1e-6)
		st.cost = c.cost
		local ahCrafts = c.sale.ah and math.max(0, math.min(st.crafts, c.sale.cap - (sold[c] or 0))) or 0
		sold[c] = (sold[c] or 0) + ahCrafts
		st.sale = { ah = c.sale.ah, vendor = c.sale.vendor, ahCrafts = ahCrafts, why = c.sale.why, cap = c.sale.cap }
		st.mats = c.cost * st.crafts
		st.back = ahCrafts * (c.sale.ah or 0) + (st.crafts - ahCrafts) * c.sale.vendor
		st.net = st.mats - st.back
		if st.first and not c.known then
			st.learn = c.route
			totals.learns = totals.learns + 1
			if c.route.cost then
				totals.learn = totals.learn + c.route.cost
			else
				totals.learnUnknown = totals.learnUnknown + 1
			end
			totals.favor = totals.favor + (c.route.favor or 0)
		end
		st.shop, st.cash = {}, 0
		for _, line in ipairs(c.lines or {}) do
			Shop(st.shop, line.itemID, line.quantity * st.crafts, 0, env, have, nil)
		end
		for _, line in ipairs(st.shop) do
			if line.buy > 0 and line.unit then
				line.total = line.buy * line.unit
				st.cash = st.cash + line.total
			end
		end
		totals.mats, totals.back = totals.mats + st.mats, totals.back + st.back
		totals.cash, totals.crafts = totals.cash + st.cash, totals.crafts + st.crafts
		st.c, st.sum, st.first = nil, nil, nil
	end
	totals.net = totals.mats - totals.back + totals.learn
	return { from = opts.from, target = opts.target, reached = s, stop = stop, steps = steps, blocked = blocked,
		info = info, totals = totals, learnCap = opts.learnCap, learnable = opts.learnable, maxSkill = opts.maxSkill,
		candidates = #cands }
end
