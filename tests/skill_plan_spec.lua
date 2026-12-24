-- Skill plan (#25): the greedy path to a target skill over known and learnable recipes, blocked recipes with the
-- reason, robust bulk prices, and the shopping list per step with what you hold taken off.
local CLOTH, THREAD, BOLT = 2589, 2320, 2996
local SHIRT, BAG, CLOAK, FAV, ROBE, CD, DROP, ALLY = 9001, 9002, 9003, 9004, 9005, 9006, 9007, 9008

local function setup(opts)
	opts = opts or {}
	local ns, stub = LoadAddon({ auctionator = true })
	for id, name in pairs({ [CLOTH] = "Linen Cloth", [THREAD] = "Coarse Thread", [BOLT] = "Bolt of Linen Cloth",
		[SHIRT] = "Linen Shirt", [BAG] = "Linen Bag", [CLOAK] = "Linen Cloak", [FAV] = "Favor Gloves",
		[ROBE] = "Rep Robe", [CD] = "Moon Bolt", [DROP] = "Dropped Hat", [ALLY] = "Alliance Vest" }) do
		stub.items[id] = { name = name, sellPrice = 5 }
	end
	stub.items[BAG].sellPrice = 40
	local function known(name, reagents, out, d)
		return { info = { name = name, learned = true, relativeDifficulty = d }, schematic = stub.Schematic(reagents, out) }
	end
	stub.profession = { id = 197, name = "Tailoring", skill = 40, max = 75, recipes = {
		[2963] = known("Bolt of Linen Cloth", { { CLOTH, 2 } }, BOLT, 1),
		[2393] = known("Linen Shirt", { { BOLT, 1 }, { THREAD, 1 } }, SHIRT, 1),
		[6001] = known("Moon Bolt", { { CLOTH, 1 } }, CD, 0),
	} }
	ns.Thresholds = {
		[2963] = { 25, 50 }, -- known bolt: yellow 25, grey 50
		[2393] = { 35, 55 }, -- known shirt
		[6001] = { 60, 90 }, -- cooldown: orange, but never a step
		[3755] = { 50, 75 }, -- Linen Bag: trainer, learn at 45, orange until 50
		[3756] = { 45, 70 }, -- Linen Cloak: rep it lacks
		[3757] = { 45, 70 }, -- Favor Gloves: Merchant's Favor it lacks
		[3758] = { 45, 70 }, -- Alliance Vest: the other faction
		[3759] = { 45, 70 }, -- Dropped Hat: drop only
		[3760] = { 80, 100 }, -- Rep Robe: learn skill 80, above the target
	}
	local function data(reagents, out)
		local r = {}
		for i, rg in ipairs(reagents) do
			r[i] = { itemID = rg[1], quantity = rg[2] }
		end
		return { skillLine = 197, reagents = r, output = { itemID = out, quantity = 1 } }
	end
	ns.RecipeData = {
		[2963] = data({ { CLOTH, 2 } }, BOLT), [2393] = data({ { BOLT, 1 }, { THREAD, 1 } }, SHIRT),
		[6001] = data({ { CLOTH, 1 } }, CD), [3755] = data({ { BOLT, 3 }, { THREAD, 3 } }, BAG),
		[3756] = data({ { BOLT, 2 } }, CLOAK), [3757] = data({ { BOLT, 2 } }, FAV), [3758] = data({ { BOLT, 2 } }, ALLY),
		[3759] = data({ { BOLT, 2 } }, DROP), [3760] = data({ { BOLT, 2 } }, ROBE),
	}
	ns.RecipeCooldowns = { [6001] = 86400000 }
	ns.RecipeLearn = {
		[3755] = { skill = 45, fee = 300, how = "t" },
		[3756] = { skill = 45, how = "v", rep = { 2586, 5, 2587, 5 }, bop = true, price = 2000 },
		[3757] = { skill = 45, how = "v", favor = 60, bop = true, price = 1500 },
		[3758] = { skill = 45, how = "t", fee = 100, faction = "A" },
		[3759] = { skill = 45, how = "d" },
		[3760] = { skill = 80, how = "t", fee = 900 },
	}
	ns.RecipeVendors = { [3756] = { item = 7001, { 248196, 17, "H" }, { 256729, 44, "A" } }, [3757] = { item = 7002, { 248202, 17 } },
		[3758] = { item = 7003, { 256735, 44, "A" } } }
	ns.RecipeVendorAreas = { [17] = "The Barrens", [44] = "Redridge Mountains" }
	ns.RecipeLearnFactions = { [2586] = "Azeroth Commerce Authority", [2587] = "Durotar Supply and Logistics" }
	stub.Fire("TRADE_SKILL_SHOW")
	stub.Fire("SKILL_LINES_CHANGED")
	ns.db.vendor[CLOTH] = 10 -- 10c a cloth at a vendor (keeps the maths readable)
	ns.db.vendor[THREAD] = 5
	ns.db.skillups = {}
	local held = opts.held or {}
	local env = { faction = "H", favor = opts.favor or 30, prices = ns.SkillPlan.Prices(),
		standing = function(id)
			return id == 2587 and (opts.standing or 4) or nil -- Friendly is 5
		end,
		count = function(id)
			return held[id] or 0
		end }
	return ns, stub, env
end

local function opts(ns, o)
	local base = { from = 40, target = 60, learnCap = 60, learnable = true, skip = {} }
	for k, v in pairs(o or {}) do
		base[k] = v
	end
	return base
end

local function byID(list)
	local t = {}
	for _, c in ipairs(list) do
		t[c.recipeID] = c
	end
	return t
end

it("skill plan: blocks what you cannot learn now, with the reason, and never plans it", function()
	local ns, _, env = setup()
	local cands, blocked = ns.SkillPlan.Candidates(197, opts(ns), env)
	local b = byID(blocked)
	eq(b[3756].blocked.kind, "rep")
	eq(b[3756].blocked.text, "needs Friendly with Durotar Supply and Logistics") -- the faction you have a standing with
	eq(b[3757].blocked.kind, "favor")
	eq(b[3757].blocked.text, "needs 60 Merchant's Favor, you have 30")
	eq(b[3758].blocked.kind, "faction")
	eq(b[3759].blocked.kind, "drop")
	eq(b[6001].blocked.kind, "cooldown") -- Mooncloth-like: a cooldown recipe is never a step
	eq(b[3760], nil) -- learn skill 80 is past the target: not looked at
	local c = byID(cands)
	eq(c[3755].route.kind, "trainer"); eq(c[3755].route.cost, 300); eq(c[3755].route.label, ns.WT_LABEL)
	eq(c[2393].known, true); eq(c[2393].required, 0)
	eq(c[3756], nil); eq(c[6001], nil)
end)

it("skill plan: a reputation or Favor you have unblocks the recipe", function()
	local ns, _, env = setup({ standing = 5, favor = 80 })
	local cands = byID((ns.SkillPlan.Candidates(197, opts(ns), env)))
	eq(cands[3756].route.kind, "vendor"); eq(cands[3756].route.bop, true)
	eq(cands[3756].route.where, "NPC 248196 (The Barrens)") -- your side's vendor, not the Alliance one
	eq(cands[3756].route.cost, 2000); eq(cands[3756].route.costLabel, "list price (client data)")
	eq(cands[3757].route.favor, 60)
end)

it("skill plan: turning learnable off plans with known recipes only", function()
	local ns, _, env = setup()
	local cands, blocked = ns.SkillPlan.Candidates(197, opts(ns, { learnable = false }), env)
	local c = byID(cands)
	eq(c[3755], nil); eq(c[2393] ~= nil, true)
	eq(byID(blocked)[3756], nil) -- unlearned recipes are not even listed as blocked
end)

it("skill plan: the learn cap leaves out recipes learned above it", function()
	local ns, _, env = setup()
	local cands, _, info = ns.SkillPlan.Candidates(197, opts(ns, { learnCap = 44 }), env)
	eq(byID(cands)[3755], nil)
	eq(info.aboveCap >= 1, true)
end)

it("skill plan: greedy steps to the target, a trainer recipe learned on the way, crafts from the chance", function()
	local ns, _, env = setup()
	local plan = ns.SkillPlan.Build(197, opts(ns), env)
	eq(plan.reached, 60)
	eq(plan.stop, nil)
	-- every point from 40 to 59 is in exactly one step, in order
	local s = 40
	for _, st in ipairs(plan.steps) do
		eq(st.from, s, "steps are contiguous")
		s = st.to
		eq(st.crafts >= st.to - st.from, true, "at least one craft per point")
	end
	eq(s, 60)
	-- the Linen Bag (orange from 45 to 49, trainer 3s) is learned once, on its first step
	local learned = 0
	for _, st in ipairs(plan.steps) do
		if st.learn then
			learned = learned + 1
			eq(st.recipeID, 3755); eq(st.learn.kind, "trainer")
		end
	end
	eq(learned, 1)
	eq(plan.totals.learn, 300)
	eq(plan.totals.net, plan.totals.mats - plan.totals.back + plan.totals.learn)
end)

it("skill plan: no step uses a recipe before its learn skill or once it is grey", function()
	local ns, _, env = setup()
	local plan = ns.SkillPlan.Build(197, opts(ns), env)
	for _, st in ipairs(plan.steps) do
		if st.recipeID == 3755 then
			eq(st.from >= 45, true)
		end
		eq(st.to <= st.grey, true)
	end
end)

it("skill plan: stops where no recipe gives a point and says where", function()
	local ns, _, env = setup()
	local plan = ns.SkillPlan.Build(197, opts(ns, { learnable = false, target = 70 }), env)
	eq(plan.stop, 55) -- the shirt (grey 55) is the last known recipe that gives skill
	eq(plan.reached, 55)
end)

it("skill plan: the shopping list takes bags, bank and mail off, once across the steps", function()
	local ns, _, env = setup({ held = { [THREAD] = 4, [BOLT] = 2 } })
	local plan = ns.SkillPlan.Build(197, opts(ns, { learnable = false, target = 50 }), env)
	local threadHave, threadNeed, boltHave = 0, 0, 0
	for _, st in ipairs(plan.steps) do
		for _, line in ipairs(st.shop) do
			if line.itemID == THREAD then
				threadHave, threadNeed = threadHave + line.have, threadNeed + line.need
				eq(line.buy, line.need - line.have)
			elseif line.itemID == BOLT and line.depth == 0 then
				boltHave = boltHave + line.have
			end
		end
	end
	eq(threadHave, math.min(4, threadNeed)) -- held thread is used once, not per step
	eq(boltHave <= 2, true)
end)

it("skill plan: a reagent cheaper to make than to buy is made from its own mats on the list", function()
	local ns, stub, env = setup()
	stub.ah[BOLT] = 500 -- 5s a bolt at the AH, 20c to make from two cloth
	env.prices = ns.SkillPlan.Prices()
	local plan = ns.SkillPlan.Build(197, opts(ns, { learnable = false, target = 50 }), env)
	local made, cloth = false, false
	for _, st in ipairs(plan.steps) do
		for _, line in ipairs(st.shop) do
			if line.itemID == BOLT and line.make then
				made = true
			elseif line.itemID == CLOTH and line.via == BOLT then
				cloth = true; eq(line.depth, 1)
			end
		end
	end
	eq(made, true); eq(cloth, true)
end)

it("skill plan: one cheap listing does not set a bulk price", function()
	local ns = setup()
	local quote = { copper = 10, basis = "current", label = "current lowest" }
	ns.AuctionQuote = function()
		return quote
	end
	ns.TSM.Value = function(_, source)
		return source == "DBMarket" and 100 or source == "DBRecent" and 120 or nil
	end
	local r = ns.SkillPlan.Robust(1)
	eq(r.outlier, true); eq(r.buy, 110); eq(r.sell, 110) -- the median of 100 and 120
	quote.copper = 90 -- above 75% of 110: a real price; bulk buys pay the higher, a sale counts the lower
	r = ns.SkillPlan.Robust(1)
	eq(r.outlier, nil); eq(r.buy, 110); eq(r.sell, 90)
	ns.TSM.Value = function()
		return nil
	end
	r = ns.SkillPlan.Robust(1) -- nothing to check it against: the quote as it is
	eq(r.buy, 90); eq(r.sell, 90)
end)

it("skill plan: a craft sells at the AH for 1.5 days of region sales, the rest at the vendor", function()
	local ns, stub = setup()
	stub.items[SHIRT].sellPrice = 10
	ns.AuctionQuote = function(id)
		return id == SHIRT and { copper = 1000, basis = "typical", label = "typical", source = "auctionator" } or nil
	end
	ns.TSM.Value = function()
		return nil
	end
	ns.TSM.Demand = function()
		return { perDay = 4, rate = 0.5 }
	end
	local sale = ns.SkillPlan.Sale(SHIRT, 1)
	eq(sale.ah, 950); eq(sale.cap, 6); eq(sale.vendor, 10)
	ns.TSM.Demand = function()
		return nil
	end
	sale = ns.SkillPlan.Sale(SHIRT, 1)
	eq(sale.cap, 0); eq(sale.why, "nodemand")
end)

it("skill plan: options are kept per character and profession, the target defaults to the skill cap", function()
	local ns = setup()
	local o = ns.SkillPlan.Options(197)
	eq(o.learnable, true)
	local r = ns.SkillPlan.Resolve(197, o)
	eq(r.from, 40); eq(r.target, 75); eq(r.learnCap, 75)
	o.target, o.learnCap = 250, 230
	r = ns.SkillPlan.Resolve(197, o)
	eq(r.target, 250); eq(r.learnCap, 230)
	o.target = 20 -- below your skill: nothing to plan
	eq(ns.SkillPlan.Resolve(197, o).target, 40)
	eq(ns.charDB.planner[197], o)
end)

it("trainer records keep who teaches the recipe and where", function()
	local ns, stub = setup()
	stub.names.npc = "Josef Gregorian"
	stub.zone = "Undercity"
	ns.db.trainer[3755] = { fee = 300, required = 45, npc = "Josef Gregorian", zone = "Undercity" }
	local route = ns.SkillPlan.Route(3755, { faction = "H", standing = function() end, favor = 0 })
	eq(route.where, "Josef Gregorian, Undercity"); eq(route.seen, true)
end)

it("plan page: docked, the opened step keeps Item, Buy and Total inside the card; the window keeps all columns", function()
	local ns = setup()
	local P, M = ns.Main.PlanPage, ns.Main
	local w = M.OpenInnerWidth({ metrics = M.DOCKED_METRICS })
	local col, nameW = P.ShopColumns(w)
	eq(col.need, nil); eq(col.each, nil)
	eq(col.total <= w, true, "Total ends inside the card")
	eq(nameW > 0 and nameW < col.buy - 30, true, "the name leaves room for Buy")
	local wide = P.ShopColumns(M.OpenInnerWidth({ metrics = M.WINDOW_METRICS }))
	eq(wide.need, P.SHOP_COLUMNS.need); eq(wide.total, P.SHOP_COLUMNS.total)
	eq(wide.total <= M.OpenInnerWidth({ metrics = M.WINDOW_METRICS }), true)
end)

it("plan page: the hero shows the gold to spend, then the signed parts of Net", function()
	local ns = setup()
	local stats = ns.Main.PlanPage.HeroStats({ cash = 1500, learn = 300, mats = 2000, back = 900, learnUnknown = 0 })
	eq(#stats, ns.Main.PlanPage.HERO_STATS)
	eq(stats[1][2], ns.FormatCoins(1800))
	eq(stats[2][2], (ns.Main.Make.Signed(-2000))); eq(stats[4][2], (ns.Main.Make.Signed(900)))
end)

it("plan page: docked, the list title is short and the note moves to the hero", function()
	local ns = setup()
	local M = ns.Main
	local model = M.PlanPage.Model({ professionID = 197, metrics = M.DOCKED_METRICS })
	eq(model.listTitle:find(" to ") == nil, true); eq(model.listNote, nil)
	local window = M.PlanPage.Model({ professionID = 197, metrics = M.WINDOW_METRICS })
	eq(window.listTitle:find(" to ") ~= nil, true); eq(window.listNote ~= nil, true)
end)

it("plan page: no learn fee shows a dash, an unknown one a question mark", function()
	local ns = setup()
	local P = ns.Main.PlanPage
	eq(P.HeroStats({ cash = 100, learn = 0, mats = 100, back = 0, learnUnknown = 0 })[3][2], ns.Main.DASH)
	eq(P.HeroStats({ cash = 100, learn = 0, mats = 100, back = 0, learnUnknown = 1 })[3][2], "?")
	eq(P.HeroStats({ cash = 100, learn = 300, mats = 100, back = 0, learnUnknown = 2 })[3][2], (ns.Main.Make.Signed(-300)) .. "?")
end)

-- #472: cheap points before fast ones. Candidates are given directly: skill 100, one point.
local function pick(ns, env, defs)
	local cands = {}
	ns.Thresholds = ns.Thresholds or {}
	for i, d in ipairs(defs) do
		local id = 8000 + i
		ns.Thresholds[id] = { d.yellow, d.grey }
		cands[#cands + 1] = { recipeID = id, name = d.name, required = 0, yellow = d.yellow, grey = d.grey, cost = d.cost,
			sale = { vendor = d.sale or 0, cap = 0 }, known = d.fee == nil, route = { cost = d.fee }, lines = {} }
	end
	ns.SkillPlan.Candidates = function() return cands, {}, {} end
	local plan = ns.SkillPlan.Build(197, { from = 100, target = 101, learnable = true, skip = {} }, env)
	return plan
end

it("skill plan: a cheap 30% recipe beats an expensive orange one that needs a bought pattern (#472)", function()
	local ns, _, env = setup()
	local plan = pick(ns, env, {
		{ name = "Orange", yellow = 120, grey = 150, cost = 500, fee = 6000 }, -- p 1, 500 + 1000 per point
		{ name = "Cheap30", yellow = 85, grey = 105 + 0, cost = 40 }, -- p = 5 / 20 = 25%: 160 per point
	})
	eq(plan.steps[1].name, "Cheap30")
end)

it("skill plan: a recipe under 10% is the last resort only (#472)", function()
	local ns, _, env = setup()
	local plan = pick(ns, env, {
		{ name = "Near grey", yellow = 80, grey = 102, cost = 1 }, -- p = 2 / 22 = 9%
		{ name = "Half", yellow = 80, grey = 120, cost = 100 }, -- p = 50%
	})
	eq(plan.steps[1].name, "Half", "the 9% one is cheaper per point but under PMIN")
	plan = pick(ns, env, { { name = "Near grey", yellow = 80, grey = 102, cost = 1 } })
	eq(plan.steps[1].name, "Near grey", "used when nothing else gives a point")
	eq(plan.reached, 101)
end)

it("skill plan: among earning recipes a near-grey one does not beat an orange one that earns more (#472)", function()
	local ns, _, env = setup()
	local plan = pick(ns, env, {
		{ name = "Near grey", yellow = 80, grey = 106, cost = 10, sale = 100 }, -- p 23%, earns 90: the old score -390 would win
		{ name = "Orange", yellow = 120, grey = 150, cost = 10, sale = 120 }, -- p 1, earns 110
		{ name = "Orange small", yellow = 120, grey = 150, cost = 10, sale = 25 }, -- earns 15
	})
	eq(plan.steps[1].name, "Orange")
end)
