-- Sell › Disenchant (#453, phase 1): the band maths (worst case, Salvager from measured samples only, max buy
-- with the margin) and the page's rows. Invented data only.
local PREFIX = "1.60.1:70938:"
local DUST, ESSENCE, SHARD = 10940, 10939, 10978
local SWORD, MACE = 5001, 5002

local function Key(itemID, quality, level, class, mode)
	return ("%s%d:%d:%d:%d:%s"):format(PREFIX, itemID, quality, level, class, mode or "normal")
end

local function Mat(total, hits, min, max)
	return { total = total, hits = hits, min = min, max = max }
end

local function Load()
	local ns, stub = LoadAddon({ auctionator = true })
	GetBuildInfo = function() return "1.60.1", "70938" end
	assert(loadfile("CraftWise/Data/DisenchantGuide.lua"))("CraftWise", ns)
	stub.ah[DUST], stub.ah[ESSENCE], stub.ah[SHARD] = 100, 400, 2000
	return ns, stub
end

-- Band 16-20, armour: dust 75 % (2-3), essence 20 % (1-2), shard 5 % (1) from the guide.
local function Band16(ns)
	return { lo = 16, hi = 20, classID = 4 }, { samples = nil, prefix = PREFIX, minSamples = 10, guide = ns.DisenchantGuide }
end

local function Unit(prices)
	return function(id) return prices[id] end
end

it("bands: one per guide row, armour or weapon class", function()
	local ns = Load()
	local D = ns.Disenchant
	local a, w = D.Bands(ns.DisenchantGuide, "armour"), D.Bands(ns.DisenchantGuide, "weapon")
	eq(#a, #ns.DisenchantGuide.uncommon); eq(a[1].lo, 5); eq(a[1].hi, 15); eq(a[1].classID, 4); eq(w[1].classID, 2)
end)

it("outcomes: the average, the lowest single outcome and the best one, in whole copper", function()
	local ns = Load()
	local D = ns.Disenchant
	local band, env = Band16(ns)
	local src = D.BandSource(band, env, "normal")
	eq(src.source, "guide")
	local o = D.Outcomes(src.mats, Unit({ [DUST] = 95, [ESSENCE] = 380, [SHARD] = 1900 }))
	eq(o.avg, math.floor(0.75 * 2.5 * 95 + 0.2 * 1.5 * 380 + 0.05 * 1900))
	eq(o.worst, 2 * 95, "dust at its smallest (2) is the lowest single outcome")
	eq(o.best, 1900, "the shard")
	eq(D.Volatile(o), true, "1900 is 10x the worst")
	-- a dearer dust than essence: the worst is the essence
	o = D.Outcomes(src.mats, Unit({ [DUST] = 500, [ESSENCE] = 40, [SHARD] = 100 }))
	eq(o.worst, 40)
	-- a material without a price: no value, the ids listed
	o = D.Outcomes(src.mats, Unit({ [DUST] = 95, [SHARD] = 1900 }))
	eq(o.avg, nil); eq(#o.missing, 1); eq(o.missing[1], ESSENCE)
end)

it("max buy: the average less a percentage, rounded down; nothing when nothing is left", function()
	local ns = Load()
	local D = ns.Disenchant
	eq(D.MaxBuy(10000, 15), 8500)
	eq(D.MaxBuy(10000, 0), 10000, "0% keeps the whole average")
	eq(D.MaxBuy(999, 15), 849, "rounded down")
	eq(D.MaxBuy(0, 15), nil)
	eq(D.MaxBuy(10000, 100), nil)
	eq(D.MarginPct(), 15, "default 15%")
	ns.db.settings.disenchantMarginPct = 30
	eq(D.MarginPct(), 30)
	ns.db.settings.disenchantMarginPct = 200
	eq(D.MarginPct(), 90, "clamped")
	ns.db.settings.disenchantMarginPct = -5
	eq(D.MarginPct(), 0)
	ns.db.settings.disenchantMarginPct = 12.7
	eq(D.MarginPct(), 12, "whole percent")
	eq(ns.db.settings.disenchantMargin, nil, "the old flat margin key is gone")
end)

it("Salvager: measured salvager samples of the band only; too few is no value, just the count", function()
	local ns = Load()
	local D = ns.Disenchant
	local band, env = Band16(ns)
	local unit = Unit({ [DUST] = 95, [ESSENCE] = 380, [SHARD] = 1900 })
	local r = D.BandRow(band, env, unit, 15)
	eq(r.salvager, nil); eq(r.salvagerValue, nil); eq(r.salvagerN, 0, "no data: no value, never a modelled bonus")
	-- 4 salvager disenchants of the band: below the minimum of 10
	env.samples = { [Key(MACE, 2, 18, 4, "salvager")] = { count = 4, materials = { [DUST] = Mat(16, 4, 4, 4) } },
		[Key(MACE, 2, 18, 4)] = { count = 50, materials = { [DUST] = Mat(100, 50, 2, 2) } } }
	r = D.BandRow(band, env, unit, 15)
	eq(r.salvagerN, 4); eq(r.salvagerValue, nil)
	eq(r.normal.source, "pooled", "the normal records answer the normal column"); eq(r.normal.n, 50)
	-- 12 of them: the measured value, apart from the normal one
	env.samples[Key(MACE, 2, 18, 4, "salvager")] = { count = 12, materials = { [DUST] = Mat(60, 12, 4, 6) } }
	r = D.BandRow(band, env, unit, 15)
	eq(r.salvagerN, 12); eq(r.salvager.source, "pooled")
	eq(r.salvagerValue.avg, 5 * 95); eq(r.salvagerValue.worst, 4 * 95); eq(r.salvagerValue.best, 6 * 95)
	-- another class's or level's records don't count
	env.samples = { [Key(MACE, 2, 18, 2, "salvager")] = { count = 40, materials = { [DUST] = Mat(40, 40, 1, 1) } },
		[Key(MACE, 2, 30, 4, "salvager")] = { count = 40, materials = { [DUST] = Mat(40, 40, 1, 1) } } }
	eq(D.BandRow(band, env, unit, 15).salvagerN, 0)
end)

it("band row: guide source, max buy, volatility; few pooled samples marked", function()
	local ns = Load()
	local D = ns.Disenchant
	local band, env = Band16(ns)
	local unit = Unit({ [DUST] = 95, [ESSENCE] = 380, [SHARD] = 1900 })
	local r = D.BandRow(band, env, unit, 15)
	eq(r.normal.source, "guide"); eq(r.value.avg, math.floor(0.75 * 2.5 * 95 + 0.2 * 1.5 * 380 + 0.05 * 1900))
	eq(r.maxBuy, math.floor(r.value.avg * 0.85)); eq(r.volatile, true)
	-- three pooled disenchants of dust, 2 each: tight, but few
	env.samples = { [Key(MACE, 2, 18, 4)] = { count = 3, materials = { [DUST] = Mat(6, 3, 2, 2) } } }
	r = D.BandRow(band, env, unit, 15)
	eq(r.normal.source, "pooled"); eq(r.normal.few, true); eq(r.value.avg, 190); eq(r.volatile, true)
	eq(r.maxBuy, 161)
	-- the same with enough
	env.samples[Key(MACE, 2, 18, 4)] = { count = 30, materials = { [DUST] = Mat(60, 30, 2, 2) } }
	r = D.BandRow(band, env, unit, 15)
	eq(r.normal.few, false); eq(r.volatile, false)
	-- a missing price: the row stays, with the ids
	r = D.BandRow(band, env, Unit({}), 15)
	eq(r.value, nil); eq(r.missing[1], DUST); eq(r.maxBuy, nil)
end)

it("unit price: after the AH cut; a material without a price says why", function()
	local ns, stub = Load()
	local D = ns.Disenchant
	eq(D.UnitNet(DUST), 95)
	stub.ah[DUST] = nil
	local v, why = D.UnitNet(DUST)
	eq(v, nil); eq(why, "price")
end)

it("skill: the client's table needs none; Enchanting skill from the professions, the spellbook's answer", function()
	local ns, stub = Load()
	local D = ns.Disenchant
	eq(D.SKILL_REQUIRED, 0)
	eq(D.EnchantingSkill(), nil)
	GetProfessions = function() return nil, 3 end
	GetProfessionInfo = function(i) return "Enchanting", 0, 75, 150, 0, 0, 333 end
	local skill, max = D.EnchantingSkill()
	eq(skill, 75); eq(max, 150)
	eq(D.KnowsDisenchant(), nil)
	C_SpellBook.ContainsAnyDisenchantSpell = function() return false end
	eq(D.KnowsDisenchant(), false)
end)

it("page: rows per band for armour and weapons, texts for the cells, the missing price named", function()
	local ns, stub = Load()
	stub.Fire("PLAYER_LOGIN")
	local M = ns.Main
	local DE = M.DisenchantPage
	eq(DE.Kind(), "armour")
	local rows = DE.Rows("armour", ns.Disenchant.Env(), 15)
	eq(#rows, #ns.DisenchantGuide.uncommon)
	local r = DE.View(rows[2])
	eq(r.name, "16-20")
	assert(r.view.cells.avg and r.view.cells.avg ~= "no price", "average shown")
	eq(r.view.cells.source, "Classic guide")
	eq(r.view.cells.salvager, M.DASH, "no samples: a dash")
	eq(r.view.colors.salvager, "text3")
eq(r.view.cells.mark, "!", "the shard makes the outcomes far apart")
	-- no price for the shard: the row is still there
	stub.ah[SHARD] = nil
	rows = DE.Rows("armour", ns.Disenchant.Env(), 15)
	r = DE.View(rows[2])
	eq(r.view.cells.avg, "no price"); eq(r.view.cells.maxBuy, M.DASH)
	assert(r.view.tips.avg[2]:find("No price for", 1, true), r.view.tips.avg[2])
	-- the switch
	DE.SetKind("weapon")
	eq(DE.Kind(), "weapon")
	eq(DE.Rows("weapon", ns.Disenchant.Env(), 15)[2].classID, 2)
	local model = DE.Model()
	eq(model.listTitle, "Uncommon weapons")
	assert(model.listNote:find("not checked in game yet", 1, true) and not model.listNote:find("No skill needed", 1, true), model.listNote)
	assert(model.footer:find("! = best outcome", 1, true), model.footer)
	-- some salvager samples, too few: the progress only
	local env = ns.Disenchant.Env()
	env.samples = { [Key(MACE, 2, 18, 4, "salvager")] = { count = 4, materials = { [DUST] = Mat(16, 4, 4, 4) } } }
	local row = DE.View(DE.Rows("armour", env, 0)[2])
	eq(row.view.cells.salvager, "4 of 10")
end)

it("docked: a row reads band, max buy, source and the average and worst", function()
	local ns, stub = Load()
	stub.Fire("PLAYER_LOGIN")
	local DE = ns.Main.DisenchantPage
	local r = DE.View(DE.Rows("armour", ns.Disenchant.Env(), 0)[2])
	local v = DE.DockedRow(r)
	eq(v.name, "Item level 16-20"); eq(v.icon, false)
	assert(v.result:find("max ", 1, true), v.result)
	assert(v.sub:find("Average", 1, true) and v.sub:find("Worst", 1, true), v.sub)
	assert(v.note:find("Classic guide", 1, true) and v.note:find("!", 1, true), v.note)
end)
