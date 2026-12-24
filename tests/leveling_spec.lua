local Make = dofile("tests/make_helpers.lua")
local function setup()
	local ns, stub = LoadAddon({ auctionator = true })
	stub.items[2318] = { name = "Light Leather" }
	stub.items[5001] = { name = "Murloc Scale Belt", sellPrice = 30 }
	stub.items[5002] = { name = "Fine Leather Belt", sellPrice = 10 }
	stub.items[5003] = { name = "Bound Thing", sellPrice = 5, bindType = 1 }
	stub.items[5004] = { name = "Old Gloves", sellPrice = 5 }
	stub.ah[5001] = 100
	stub.ah[5003] = 1000 -- soulbound: can't be sold on the AH
	local function r(name, n, out, d)
		return { info = { name = name, learned = true, relativeDifficulty = d }, schematic = stub.Schematic({ { 2318, n } }, out) }
	end
	stub.profession = { id = 165, name = "Leatherworking", skill = 100, max = 150, recipes = {
		[6702] = r("Murloc Scale Belt", 2, 5001, 1), -- yellow 95 / grey 125: 1st quarter at 100
		[3763] = r("Fine Leather Belt", 4, 5002, 2), -- yellow 85 / grey 115: 3rd quarter at 100
		[3756] = r("Old Gloves", 1, 5004, 3), -- grey 100: hidden
		[99999] = r("Bound Thing", 1, 5003, 0), -- no thresholds, client says orange
	} }
	ns.Thresholds = { [6702] = { 95, 125 }, [3763] = { 85, 115 }, [3756] = { 70, 100 }, [3759] = { 80, 110 } }
	-- profession of each recipe (3759 is a Leatherworking recipe you have not cached)
	ns.RecipeData = { [6702] = { skillLine = 165 }, [3763] = { skillLine = 165 }, [3756] = { skillLine = 165 }, [3759] = { skillLine = 165 }, [99998] = { skillLine = 165 } }
	stub.Fire("TRADE_SKILL_SHOW")
	stub.Fire("SKILL_LINES_CHANGED")
	ns.db.vendor[2318] = 10
	ns.db.skillups = {
		[6702] = { [96] = { n = 4, ups = 4, d = 1 }, [97] = { n = 2, ups = 1, d = 1 } },
		[3759] = { [95] = { n = 6, ups = 3, d = 2 } }, -- yellow 80 / grey 110: 3rd quarter at 95
	}
	return ns, stub
end

local function byID(rows)
	local t = {}
	for _, r in ipairs(rows) do t[r.recipeID] = r end
	return t
end

it("places a skill between the yellow and grey threshold in quarters", function()
	local ns = setup()
	local S = ns.Leveling.Stage
	eq(S(95, 95, 125), 1); eq(S(100, 95, 125), 1); eq(S(105, 95, 125), 2); eq(S(110, 95, 125), 3)
	eq(S(100, 85, 115), 3); eq(S(114, 85, 115), 4)
	eq(S(94, 95, 125), nil); eq(S(125, 95, 125), nil)
end)

it("the chance (#472): orange always, grey never, else the formula; own crafts only ride along", function()
	local ns = setup()
	local p, info = ns.Leveling.Chance(6702, 1, 100)
	eq(info.kind, "formula"); eq(info.n, 6); eq(info.ups, 5); eq(p, (125 - 100) / (125 - 95)) -- 5 of 6 own crafts do not replace it
	p, info = ns.Leveling.Chance(3763, 2, 100)
	eq(info.kind, "formula"); eq(info.n, 0); eq(p, 0.5)
	p, info = ns.Leveling.Chance(3763, 2, 84)
	eq(info.kind, "orange"); eq(p, 1)
	p, info = ns.Leveling.Chance(3756, 3, 100)
	eq(info.kind, "grey"); eq(p, 0)
	p, info = ns.Leveling.Chance(99999, 0, 100)
	eq(info.kind, "orange"); eq(p, 1)
	p, info = ns.Leveling.Chance(3763, 2, 110) -- 4th quarter: nothing recorded there -> formula estimate
	eq(info.kind, "formula"); eq(p, (115 - 110) / (115 - 85))
	p, info = ns.Leveling.Chance(99997, nil, 100) -- no thresholds, no colour: nothing to go on
	eq(p, nil); eq(info.kind, "nodata")
	p, info = ns.Leveling.Chance(99998, 1, 100) -- no thresholds, 6 yellow crafts recorded
	eq(info.kind, "color"); eq(p, 5 / 6)
	p, info = ns.Leveling.Chance(99998, 2, 100) -- 6 green crafts: 3 points
	eq(info.kind, "color"); eq(p, 0.5)
end)

it("ranks known recipes by money per skill-up: (reagents - sale) / chance", function()
	local ns = setup()
	local rows, skill = ns.LevelingRows(165)
	eq(skill, 100)
	local t = byID(rows)
	eq(t[3756], nil) -- grey: no points
	-- Murloc: 2 leather = 20c; AH 100 - 5% = 95 (beats vendor 30 by the AH rule); net -75; 5/6 chance
	eq(t[6702].cost, 20); eq(t[6702].saleValue, 95); eq(t[6702].saleSource, "auction")
	eq(t[6702].net, -75); eq(t[6702].perPoint, -90)
	-- Fine Leather Belt: 40c, vendor 10, net 30, 50% -> 60 per point, 2 crafts per point
	eq(t[3763].saleSource, "vendor"); eq(t[3763].perPoint, 60); eq(t[3763].craftsPerPoint, 2)
	-- soulbound output: AH ignored, vendor 5; orange
	eq(t[99999].saleSource, "vendor"); eq(t[99999].perPoint, 5)
end)

it("Make › Level up: sorted best first, chance bars, the maths in the tooltip", function()
	local ns, stub = setup()
	local list = Make.Open(ns, "level", 165)
	eq(Make.Names(ns, "level"), "Murloc Scale Belt,Bound Thing,Fine Leather Belt") -- earning first (83%), then the costing ones (#472)
	for _, f in ipairs(Make.Frames(ns, "level")) do
		f.scripts.OnEnter(f)
		f.scripts.OnLeave(f)
	end
	local murloc = Make.Frame(ns, "level", 6702)
	eq(murloc.cwChance.text.text, "83%", "formula figure, white")
	eq(murloc.cwChance.track.width, 60)
	assert(math.abs(murloc.cwChance.fill.width - 60 * 5 / 6) < 1e-6)
	local r = murloc.elementData.row
	eq(r.view.cells.perSkill, "+" .. ns.FormatCoins(90), "earns: +")
	eq(r.view.cells.netEarn, "+" .. ns.FormatCoins(75))
	local fine = Make.Frame(ns, "level", 3763).elementData.row
	eq(fine.view.cells.perSkill, "−60c"); eq(fine.view.colors.perSkill, "danger")
	-- hero: the first row (the belt: earns 90c per point, #472)
	local f = ns.Main.Frame()
	eq(f.hero.label.text, "Best skill-up right now"); eq(f.hero.name.text, "Murloc Scale Belt")
	eq(f.hero.figureLabel.text, "Per skill-up"); eq(f.hero.figure.text, "+" .. ns.FormatCoins(90))
	eq(ns.Main.SlotsOf("level").hero.pct.text, "83%")
	eq(ns.Main.SlotsOf("level").hero.note.text, "yellow at 95, grey at 125")
	-- a measured hero that earns: the belt alone
	local h = ns.Main.LevelPage.Hero({ r })
	eq(h.name, "Murloc Scale Belt"); eq(h.figure, "+" .. ns.FormatCoins(90))
	eq(h.chanceNote, "yellow at 95, grey at 125")
	-- sort by every column without errors
	for _, h in ipairs(list.headers) do
		if h.col and h.col.sort then h.scripts.OnClick(h) end
	end
	ns.Main.ResetSort("level")
	-- nothing recorded: yellow/green rows fall back to the formula estimate, tooltips still render
	ns.db.skillups = {}
	ns.Main.Refresh()
	local estimates = 0
	for _, fr in ipairs(Make.Frames(ns, "level")) do
		fr.scripts.OnEnter(fr)
		local row = fr.elementData.row
		if row.chanceInfo and row.chanceInfo.kind == "formula" then
			estimates = estimates + 1
			assert(not fr.cwChance.text.text:find("~", 1, true), "no ~ on the formula (#472)")
			eq(row.view.chanceColor, "text")
		end
	end
	eq(estimates, 2)
	eq(f.foot.left.text, "Chance: 100% until the recipe turns yellow, then it falls to 0% at grey. Grey recipes are left out.")
end)

it("shows the chance next to each recipe in the game's profession window", function()
	local ns, stub = setup()
	local callbacks, events = {}, {}
	local function row(info)
		local b = CreateFrame("Button")
		b.Label = CreateFrame("Frame"); b.Label.GetWidth = function() return 300 end
		b.Label.SetWidth = function(self, w) self.width = w end
		b.GetWidth = function() return 280 end
		b.SkillUps = CreateFrame("Frame"); b.SkillUps.GetWidth = function() return 26 end
		b.Count = CreateFrame("Frame"); b.Count:Hide()
		local node = { GetData = function() return { recipeInfo = info } end }
		b.GetElementData = function() return node end
		return b, node
	end
	local murloc, murlocNode = row({ recipeID = 6702, learned = true, relativeDifficulty = 1, name = "Murloc Scale Belt" })
	local gloves, glovesNode = row({ recipeID = 3756, learned = true, relativeDifficulty = 3, name = "Old Gloves" })
	local scroll = {
		RegisterCallback = function(_, event, fn, owner) callbacks[#callbacks + 1] = { fn = fn, owner = owner } end,
		ForEachFrame = function(_, fn) fn(murloc, murlocNode); fn(gloves, glovesNode) end,
	}
	ScrollBoxListMixin = { Event = { OnInitializedFrame = "OnInitializedFrame" } }
	ScrollUtil = { AddInitializedFrameCallback = function(box, fn, owner) box:RegisterCallback("x", fn, owner) end }
	EventRegistry = { RegisterCallback = function(_, name, fn, owner) events[name] = function(...) fn(owner, ...) end end }
	ProfessionsFrame = { CraftingPage = { RecipeList = { ScrollBox = scroll } } }
	C_TradeSkillUI.GetBaseProfessionInfo = function() return { professionID = 165, professionName = "Leatherworking", skillLevel = 100 } end
	stub.Fire("ADDON_LOADED", "Blizzard_Professions")
	eq(ns.RecipeChanceLabels[murloc].text, "|cffECEDEA83%|r") -- own crafts 5/6
	eq(ns.RecipeChanceLabels[gloves], nil) -- grey: nothing
	-- a row initialised later (scrolling) gets it too
	local fine, fineNode = row({ recipeID = 3763, learned = true, relativeDifficulty = 2, name = "Fine Leather Belt" })
	callbacks[1].fn(callbacks[1].owner, fine, fineNode)
	eq(ns.RecipeChanceLabels[fine].text, "|cffECEDEA50%|r") -- all crafts at this stage 3/6
	-- no records: formula estimate with ~
	ns.db.skillups = {}
	ns.Notify("SKILLUPS_CHANGED")
	eq(ns.RecipeChanceLabels[murloc].text, "|cffECEDEA83%|r") -- (125 - 100) / (125 - 95)
	-- hover adds the source line
	local lines = {}
	GameTooltip.AddDoubleLine = function(_, l, r) lines[#lines + 1] = l .. "=" .. r end
	events["Professions.RecipeListOnEnter"](murloc, murlocNode:GetData())
	assert(table.concat(lines, ";"):find("skill%-up chance=.*83%%"), table.concat(lines, ";"))
end)

-- Issue #44: the stage and colour pools are per profession.
it("pools crafts per profession: Cooking crafts don't change a Leatherworking chance", function()
	local ns = setup()
	ns.RecipeData[5555], ns.RecipeData[5556] = { skillLine = 185 }, { skillLine = 185 }
	ns.Thresholds[5555] = { 85, 115 } -- same stage as Fine Leather Belt at 100
	ns.Thresholds[5556] = { 85, 115 }
	ns.db.skillups[5555] = { [100] = { n = 40, ups = 40, d = 2 } } -- 100% in Cooking at the same stage
	ns.db.skillups[5556] = { [100] = { n = 40, ups = 40, d = 2 } }
	ns.Notify("SKILLUPS_CHANGED")
	local p, info = ns.Leveling.Chance(3763, 2, 100, ns.Leveling.Pools())
	eq(info.kind, "formula"); eq(info.n, 0); eq(p, 0.5) -- Leatherworking only: 3 of 6 shown, Cooking left out
	local pc, infoC = ns.Leveling.Chance(5555, 2, 100, ns.Leveling.Pools())
	eq(infoC.kind, "formula"); eq(infoC.n, 40); eq(pc, 0.5) -- the formula; Cooking's own 40 of 40 only shown
	-- colour pool is per profession too
	ns.db.skillups[99998] = { [100] = { n = 6, ups = 3, d = 2 } }
	ns.RecipeData[99998] = { skillLine = 185 }
	ns.RecipeData[99997] = { skillLine = 165 }
	local _, infoL = ns.Leveling.Chance(99997, 2, 100, ns.Leveling.Pools())
	eq(infoL.kind, "color"); eq(infoL.n, 6) -- Leatherworking's 6 green crafts, not 12 with Cooking's
	local pk, infoK = ns.Leveling.Chance(99996, 2, 100, ns.Leveling.Pools())
	eq(infoK.kind, "nodata") -- profession unknown: no pooling at all
end)

-- Issue #364: per skill-up = net / chance rewards a low chance for recipes that earn. Veli's decision:
-- fewest crafts per point first, net per craft second, money never multiplied by 1 / chance. His Cooking
-- at 225 (scan 2026-11-19, basis typical): Tasty Lion Steak (12%, earns ~1.96s, -15.7s per point) ranked
-- first, Monster Omelet (orange, earns ~0.79s on every craft, -0.79s per point) fifth. Chances of the
-- three middle rows are illustrative; their per point figures are the measured ones.
local function cookingRows()
	local function row(id, name, chance, net)
		return { recipeID = id, name = name, chance = chance, net = net, perPoint = net / chance, craftsPerPoint = 1 / chance,
			cost = 100, saleValue = 100 - net, chanceInfo = { kind = chance == 1 and "orange" or "formula" } }
	end
	return {
		row(1, "Tasty Lion Steak", 0.125, -196), -- -1568 per point
		row(2, "Heavy Kodo Stew", 0.5, -120), -- -240
		row(3, "Barbecued Buzzard Wing", 0.6, -78), -- -130
		row(4, "Hot Wolf Ribs", 0.75, -64), -- -85
		row(5, "Monster Omelet", 1, -79), -- -79
		row(6, "Cooked Glossy Mightfish", 1, 30), -- costs money
		row(7, "Spiced Chili Crab", 0.5, 20), -- costs more per point
		{ recipeID = 8, name = "No Price", chance = 1, chanceInfo = { kind = "orange" } },
	}
end

local function names(rows)
	local t = {}
	for _, r in ipairs(rows) do t[#t + 1] = r.name end
	return table.concat(t, ",")
end

it("ranks earning recipes first by chance: orange above a near-grey recipe that earns more per point (#364)", function()
	local ns = setup()
	local rows = cookingRows()
	table.sort(rows, ns.Leveling.Better)
	eq(rows[1].name, "Monster Omelet")
	-- earning recipes first by chance (#364), then the costing ones by cost per point (#472)
	eq(names(rows), "Monster Omelet,Hot Wolf Ribs,Barbecued Buzzard Wing,Heavy Kodo Stew,Tasty Lion Steak,"
		.. "Cooked Glossy Mightfish,Spiced Chili Crab,No Price")
	local hero = ns.HeroCards.BestSkillUp(cookingRows())
	eq(hero.name, "Monster Omelet"); eq(hero.earns, true); eq(hero.perPoint, -79)
end)

it("breaks a chance tie by net per craft, compared in whole percent (#364)", function()
	local ns = setup()
	local rows = {
		{ name = "A", chance = 1, net = -10, perPoint = -10 },
		{ name = "B", chance = 0.998, net = -50, perPoint = -50 / 0.998 }, -- shows 100% too
		{ name = "C", chance = 0.9, net = -500, perPoint = -500 / 0.9 },
	}
	table.sort(rows, ns.Leveling.Better)
	eq(names(rows), "B,A,C")
end)

it("sorts the Level up list by the ranking, reversed on a second click, rows without a figure last (#364)", function()
	local ns = setup()
	local P = ns.Main.LevelPage
	local rows = P.SortRows(cookingRows(), "perSkill", true)
	eq(names(rows), "Monster Omelet,Hot Wolf Ribs,Barbecued Buzzard Wing,Heavy Kodo Stew,Tasty Lion Steak,"
		.. "Cooked Glossy Mightfish,Spiced Chili Crab,No Price")
	rows = P.SortRows(cookingRows(), "perSkill", false)
	eq(names(rows), "Spiced Chili Crab,Cooked Glossy Mightfish,Tasty Lion Steak,Heavy Kodo Stew,Barbecued Buzzard Wing,"
		.. "Hot Wolf Ribs,Monster Omelet,No Price")
	rows = P.SortRows(cookingRows(), "chance", false)
	eq(rows[1].name, "Tasty Lion Steak")
end)

-- #472: the formula decides; own crafts and the cap
it("Runecloth Shoulders at 296: the formula gives 30%, 2 of 13 own crafts are only shown", function()
	local ns = setup()
	ns.Thresholds[7001] = { 275, 305 } -- (305 - 296) / 30 = 30%
	ns.RecipeData[7001] = { skillLine = 165 }
	ns.db.skillups[7001] = { [296] = { n = 13, ups = 2, d = 1 } }
	ns.Notify("SKILLUPS_CHANGED")
	local p, info = ns.Leveling.Chance(7001, 1, 296, ns.Leveling.Pools())
	eq(info.kind, "formula"); assert(math.abs(p - 0.3) < 1e-9, p)
	eq(info.n, 13); eq(info.ups, 2)
end)

it("pools skip saved entries at 75/150/225/300 unless the cap was checked; totals stay", function()
	local ns = setup()
	ns.Thresholds[7002] = { 200, 260 }
	ns.RecipeData[7002] = { skillLine = 165 }
	ns.db.skillups[7002] = {
		[225] = { n = 331, ups = 0, d = 1 }, -- saved before the check: may be at the cap
		[226] = { n = 10, ups = 6, d = 1 },
	}
	local pools = ns.Leveling.Pools()
	local stage225, stage230 = ns.Leveling.Stage(225, 200, 260), ns.Leveling.Stage(226, 200, 260)
	eq(stage225, stage230)
	local pool = pools.recipeStage["7002:" .. stage230]
	eq(pool.n, 10); eq(pool.ups, 6, "the 225 entry is left out")
	eq(select(1, ns.SkillUpStats(7002)), 341, "SkillUpStats still counts everything")
	eq(ns.db.skillups[7002][225].n, 331, "nothing deleted")
	-- recorded after the change, the cap checked: counts
	ns.db.skillups[7002][225].c = { n = 4, ups = 3 }
	pool = ns.Leveling.Pools().recipeStage["7002:" .. stage230]
	eq(pool.n, 14); eq(pool.ups, 9)
end)

it("colour pool for recipes without thresholds is unchanged", function()
	local ns = setup()
	local p, info = ns.Leveling.Chance(99998, 1, 100)
	eq(info.kind, "color"); eq(p, 5 / 6)
end)

it("Working Overtime in the tooltip text only: unreadable, 0 and 5 ranks; the figure stays the base chance", function()
	local ns = setup()
	local L = ns.Leveling
	C_Traits = nil
	eq(L.OvertimeText(0.5), nil, "unreadable")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { currentRank = 0 } end }
	eq(L.OvertimeText(0.5), nil, "nothing spent")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { currentRank = 5 } end }
	eq(L.OvertimeText(0.3), "With Working Overtime 5/5: about 36% (estimate, not in the figures)")
	eq(L.OvertimeText(0.95), "With Working Overtime 5/5: about 100% (estimate, not in the figures)", "capped at 100%")
	eq(L.OvertimeText(1), nil, "a 100% recipe: the rounded figure would not change, so no line")
	eq(L.OvertimeText(0.98), "With Working Overtime 5/5: about 100% (estimate, not in the figures)", "98% to 100% is a change")
	local p = L.Chance(6702, 1, 100, L.Pools())
	eq(p, (125 - 100) / (125 - 95), "the chance itself ignores the rank")
	-- ranking and plans read Leveling.Chance only
	local rows = ns.LevelingRows(165)
	for _, r in ipairs(rows) do
		if r.recipeID == 6702 then eq(r.chance, p) end
	end
	C_Traits = nil
end)

it("a costing recipe ranks by cost per point: a 30% recipe at 2g a craft beats an orange one at 14g (#472)", function()
	local ns = setup()
	local G = 10000
	local cheap = { name = "Cheap30", chance = 0.3, net = 2 * G, perPoint = 2 * G / 0.3 } -- 6.7g a point
	local orange = { name = "Orange14", chance = 1, net = 14 * G, perPoint = 14 * G }
	local earner = { name = "Earner", chance = 0.2, net = -5, perPoint = -25 }
	local free = { name = "Free", chance = 0.1, net = 0, perPoint = 0 }
	local rows = { orange, cheap, free, earner }
	table.sort(rows, ns.Leveling.Better)
	eq(names(rows), "Earner,Free,Cheap30,Orange14", "net <= 0 first (higher chance first), then by cost per point")
	rows = { cheap, { name = "Same", chance = 0.5, net = G, perPoint = 2 * G / 0.3 } }
	table.sort(rows, ns.Leveling.Better)
	eq(rows[1].name, "Same", "equal cost per point: the higher chance")
end)

it("a spell-cooldown recipe ranks after every row without one, before rows without a figure; the hero skips it (#472)", function()
	local ns = setup()
	local G = 10000
	local cd = { recipeID = 1, name = "Mooncloth", chance = 0.13, net = -36 * G, perPoint = -36 * G / 0.13, cooldown = { kind = "spell" } }
	local costing = { recipeID = 2, name = "Costs", chance = 0.5, net = 100, perPoint = 200 }
	local item = { recipeID = 3, name = "Mooncloth Bag", chance = 0.4, net = -50, perPoint = -125, cooldown = { kind = "item" } }
	local nofig = { recipeID = 4, name = "No Price", chance = 1 }
	local rows = { cd, nofig, costing, item }
	table.sort(rows, ns.Leveling.Better)
	eq(names(rows), "Mooncloth Bag,Costs,Mooncloth,No Price")
	eq(ns.HeroCards.BestSkillUp({ cd, costing }).name, "Costs")
	eq(ns.HeroCards.BestSkillUp({ cd, nofig }).name, "Mooncloth", "the hero when it is the only priced row")
end)
