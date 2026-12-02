-- Disenchant values (#190): what disenchanting an item is expected to give, from the best source there is,
-- always labelled with which one:
--   1. measured: the item's own samples in Disenchantry's records (DisenchantryDB.disenchantSamples,
--      account wide, recorded on Forever only; read only, never written). A key is
--      "<version>:<build>:<itemID>:<quality>:<baseItemLevel>:<classID>:<normal|salvager>" and holds
--      { count, materials = { [materialID] = { total, hits, min, max } } }. Only samples of the running
--      client version and build count. "salvager" samples (Arcane Salvager buff 1283701 raises yields) are
--      kept apart: normal ones are used unless the buff is active.
--   2. pooled: no samples of the item itself: the samples of every item of the same quality, class
--      (armour/weapon) and item-level bracket of the guide's rows, with their sum of disenchants.
--   3. guide: the Classic baseline table (Data/DisenchantGuide.lua, from Disenchantry's Classic rows),
--      "Classic table (guide)". Disenchantry's Forever estimates (guess=true) are not used.
-- Measured and pooled values below Settings' minimum number of disenchants are marked "few samples".
-- Expected value = sum over materials of (expected quantity per disenchant x price); an unknown price or an
-- unverified AH cut gives no value (never understated). Pure parts take plain data (Resolve, Measured,
-- Pooled, Guide, Aggregate); ns.DisenchantValue wires them to the client and the prices.
local _, ns = ...

local D = {}
ns.Disenchant = D

D.DEFAULT_MIN_SAMPLES = 10
D.SALVAGER_AURA = 1283701
D.GUIDE_LABEL = "Classic table (guide)"

function D.MinSamples()
	local n = ns.db and tonumber(ns.db.settings.disenchantMinSamples)
	return n and math.max(1, math.floor(n)) or D.DEFAULT_MIN_SAMPLES
end

----------------------------------------------------------------------------------------------------
-- Disenchantry's records
----------------------------------------------------------------------------------------------------

-- The sample table, nil when Disenchantry has none (not installed, not loaded, nothing recorded yet).
function D.Samples()
	local db = DisenchantryDB
	local samples = type(db) == "table" and db.disenchantSamples
	return type(samples) == "table" and samples or nil
end

-- "1.60.1:70938:" of the running client; samples of other builds are not read.
function D.Prefix()
	local version, build = "", ""
	if GetBuildInfo then
		version, build = GetBuildInfo()
	end
	return tostring(version or "") .. ":" .. tostring(build or "") .. ":"
end

function D.SalvagerActive()
	if C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
		local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, D.SALVAGER_AURA)
		return ok and type(aura) == "table"
	end
	return false
end

-- A record key of this build: itemID, quality, level, classID, mode; nil for others.
function D.ParseKey(key, prefix)
	if type(key) ~= "string" or key:sub(1, #prefix) ~= prefix then
		return nil
	end
	local id, quality, level, class, mode = key:sub(#prefix + 1):match("^(%d+):(%d+):(%d+):(%d+):(%a+)$")
	if not id then
		return nil
	end
	return tonumber(id), tonumber(quality), tonumber(level), tonumber(class), mode
end

-- A record that is readable: counts and materials consistent, as Disenchantry itself checks them.
local function Valid(sample)
	if type(sample) ~= "table" or type(sample.count) ~= "number" or sample.count < 1 or type(sample.materials) ~= "table" then
		return false
	end
	for id, m in pairs(sample.materials) do
		if not (type(id) == "number" and type(m) == "table" and type(m.hits) == "number" and m.hits > 0
			and m.hits <= sample.count and type(m.total) == "number" and m.total > 0) then
			return false
		end
	end
	return true
end

-- Adds the records for which keep(itemID, quality, level, class) is true up: { n, mats = { { itemID, chance
-- (0..1), quantity (expected per disenchant), perHit (mean quantity when it drops), min, max } } by itemID }
-- or nil without a record.
function D.Aggregate(samples, prefix, mode, keep)
	local n, sums = 0, {}
	for key, sample in pairs(samples or {}) do
		local id, quality, level, class, m = D.ParseKey(key, prefix)
		if id and m == mode and Valid(sample) and keep(id, quality, level, class) then
			n = n + sample.count
			for mat, d in pairs(sample.materials) do
				local s = sums[mat] or { total = 0, hits = 0, min = d.min or d.total, max = d.max or d.total }
				s.total, s.hits = s.total + d.total, s.hits + d.hits
				s.min, s.max = math.min(s.min, d.min or s.min), math.max(s.max, d.max or s.max)
				sums[mat] = s
			end
		end
	end
	if n == 0 then
		return nil
	end
	local mats = {}
	for mat, s in pairs(sums) do
		mats[#mats + 1] = { itemID = mat, chance = s.hits / n, quantity = s.total / n, perHit = s.total / s.hits, min = s.min, max = s.max }
	end
	table.sort(mats, function(a, b) return a.itemID < b.itemID end)
	return { n = n, mats = mats }
end

-- item = { itemID, quality, level, classID }
function D.Measured(samples, prefix, mode, item)
	return D.Aggregate(samples, prefix, mode, function(id, quality, level, class)
		return id == item.itemID and quality == item.quality and level == item.level and class == item.classID
	end)
end

function D.Pooled(samples, prefix, mode, item, lo, hi)
	return D.Aggregate(samples, prefix, mode, function(_, quality, level, class)
		return quality == item.quality and class == item.classID and level >= lo and level <= hi
	end)
end

----------------------------------------------------------------------------------------------------
-- The guide (Classic table)
----------------------------------------------------------------------------------------------------

local function RowFor(rows, level)
	for _, row in ipairs(rows or {}) do
		if level >= row[1] and level <= row[2] then
			return row
		end
	end
end

-- Materials of the guide for the item, and the item-level bracket of its row: { mats, lo, hi } or nil.
-- mats are shaped like the measured ones (chance 0..1, quantity per disenchant, perHit).
function D.Guide(guide, item)
	if not guide or not item.level or item.level <= 0 then
		return nil
	end
	local mats = {}
	local function add(id, chance, minQ, maxQ)
		local per = (minQ + maxQ) / 2 -- a range has no probabilities of its own: its middle
		mats[#mats + 1] = { itemID = id, chance = chance, quantity = chance * per, perHit = per, min = minQ, max = maxQ }
	end
	local row
	if item.quality == 2 then
		row = RowFor(guide.uncommon, item.level)
		if not row then
			return nil
		end
		local weapon = item.classID == 2
		local dust, essence = row[weapon and 8 or 6], row[weapon and 9 or 7]
		add(row[3], dust / 100, row[10], row[11])
		add(row[4], essence / 100, row[12], row[13])
		if row[5] then
			add(row[5], (100 - dust - essence) / 100, 1, 1)
		end
	elseif item.quality == 3 then
		row = RowFor(guide.rare, item.level)
		if not row then
			return nil
		end
		if row[4] then
			add(row[3], 0.995, 1, 1)
			add(row[4], 0.005, 1, 1)
		else
			add(row[3], 1, 1, 1)
		end
	elseif item.quality == 4 then
		row = RowFor(guide.epic, item.level)
		if not row then
			return nil
		end
		add(row[3], 1, row[4], row[5])
	else
		return nil
	end
	return { mats = mats, lo = row[1], hi = row[2] }
end

----------------------------------------------------------------------------------------------------
-- Which source answers
----------------------------------------------------------------------------------------------------

function D.Excluded(itemID)
	local guide = ns.DisenchantGuide
	return guide and guide.excluded and guide.excluded[itemID] or false
end

-- Uncommon to epic armour or weapon that isn't an enchanter wand, with the data to look it up.
function D.Can(itemID, quality, classID)
	if not (quality == 2 or quality == 3 or quality == 4) or not (classID == 2 or classID == 4) then
		return false
	end
	return not D.Excluded(itemID)
end

-- item = { itemID, quality, level, classID }; env = { samples, prefix, mode, minSamples, guide }.
-- Returns { source = "measured"|"pooled"|"guide", n, mats, few, label, lo, hi } or nil.
function D.Resolve(item, env)
	if not (item and D.Can(item.itemID, item.quality, item.classID)) then
		return nil
	end
	local min = env.minSamples or D.DEFAULT_MIN_SAMPLES
	local guide = D.Guide(env.guide, item)
	local m = env.samples and D.Measured(env.samples, env.prefix, env.mode, item)
	if m then
		return { source = "measured", n = m.n, mats = m.mats, few = m.n < min,
			label = ("measured, %d %s"):format(m.n, m.n == 1 and "disenchant" or "disenchants") }
	end
	if env.samples and guide then
		local p = D.Pooled(env.samples, env.prefix, env.mode, item, guide.lo, guide.hi)
		if p then
			return { source = "pooled", n = p.n, mats = p.mats, few = p.n < min, lo = guide.lo, hi = guide.hi,
				label = ("pooled, %d %s of items of the same quality and type, item level %d-%d"):format(p.n,
					p.n == 1 and "disenchant" or "disenchants", guide.lo, guide.hi) }
		end
	end
	if guide then
		return { source = "guide", n = 0, mats = guide.mats, few = false, lo = guide.lo, hi = guide.hi, label = D.GUIDE_LABEL }
	end
	return nil
end

-- Short word for captions: "14 samples", "few samples", "pooled 85", "guide".
function D.ShortLabel(r)
	if not r then
		return nil
	end
	if r.source == "guide" then
		return "guide"
	end
	if r.few then
		return "few samples"
	end
	return r.source == "pooled" and ("pooled " .. r.n) or (r.n .. " samples")
end

----------------------------------------------------------------------------------------------------
-- Wiring: the client and the prices
----------------------------------------------------------------------------------------------------

local function ItemFacts(itemID, quality)
	local info = C_Item and C_Item.GetItemInfo
	if not info then
		return nil
	end
	local _, _, q, level, _, _, _, _, _, _, _, classID = info(itemID)
	if not (level and classID) then
		return nil -- not in the client's cache yet
	end
	return { itemID = itemID, quality = quality or q, level = level, classID = classID }
end
D.ItemFacts = ItemFacts

function D.Env()
	return { samples = D.Samples(), prefix = D.Prefix(), mode = D.SalvagerActive() and "salvager" or "normal",
		minSamples = D.MinSamples(), guide = ns.DisenchantGuide }
end

-- The source for an item (see Resolve), or nil.
function D.Source(itemID, quality)
	local facts = ItemFacts(itemID, quality)
	if not facts then
		return nil
	end
	return D.Resolve(facts, D.Env())
end

-- One material's value in copper when sold: the AH at the profit house after its measured cut, else what a
-- vendor pays; nil without a price or when the cut is unverified (that would understate it).
local function MaterialValue(id, details, seen)
	local sale = ns.AuctionSale(id, 1)
	if sale then
		if not sale.cut then
			return nil
		end
		details.cutDiffers = details.cutDiffers or sale.cutDiffers
		for kind, text in pairs({ labels = sale.label, cutTexts = sale.cutText }) do
			if text and not seen[kind .. text] then
				seen[kind .. text] = true
				table.insert(details[kind], text)
			end
		end
		return sale.quote.copper * (1 - sale.cut), "auction"
	end
	local vendor = ns.GetVendorSellPrice(id)
	if vendor and vendor > 0 then
		return vendor, "vendor"
	end
	return nil
end

-- Expected value of one item of itemID (see the file header) and the details { labels, cutTexts, cutDiffers,
-- source, sourceLabel, samples, few, materials = { { itemID, chance, quantity, perHit, unit, from } } };
-- nil when there is no source or a material has no price.
function ns.DisenchantValue(itemID, quality)
	local result
	if ns.DisenchantData and ns.DisenchantData.Lookup then -- a verified table, when one exists (#11)
		local facts = ItemFacts(itemID, quality)
		local rows = facts and ns.DisenchantData.Lookup(quality, facts.level)
		if rows then
			local mats = {}
			for i, r in ipairs(rows) do
				mats[i] = { itemID = r.itemID, chance = r.chance, quantity = r.chance * r.quantity, perHit = r.quantity }
			end
			result = { source = "table", n = 0, mats = mats, few = false, label = "verified table" }
		end
	end
	result = result or D.Source(itemID, quality)
	if not result then
		return nil
	end
	local total, details, seen = 0, { labels = {}, cutTexts = {}, materials = {} }, {}
	for _, m in ipairs(result.mats) do
		local unit, from = MaterialValue(m.itemID, details, seen)
		if not unit then
			return nil -- a material without a price or a cut would understate the value
		end
		total = total + unit * m.quantity
		details.materials[#details.materials + 1] = { itemID = m.itemID, chance = m.chance, quantity = m.quantity,
			perHit = m.perHit, min = m.min, max = m.max, unit = unit, from = from }
	end
	details.source, details.sourceLabel, details.samples, details.few = result.source, result.label, result.n, result.few
	return total, details
end

-- Make › Craft: what the product of a row would be worth disenchanted, and the profit over its reagents.
-- Sets r.deValue (per craft: expected value of one item x the output quantity), r.deDetails, r.deProfit
-- (nil without a complete reagent cost), r.deShort. Rows whose product can't be disenchanted get none.
function D.RowValue(r)
	r.deValue, r.deDetails, r.deProfit, r.deShort = nil, nil, nil, nil
	local id = r.outputItemID
	if not id then
		return r
	end
	local facts = ItemFacts(id)
	if not (facts and D.Can(id, facts.quality, facts.classID)) then
		return r
	end
	local value, details = ns.DisenchantValue(id, facts.quality)
	if not value then
		return r
	end
	r.deValue = value * (r.outputQuantity or 1)
	r.deDetails = details
	r.deShort = D.ShortLabel({ source = details.source, few = details.few, n = details.samples })
	if r.costComplete then
		r.deProfit = r.deValue - r.cost
	end
	return r
end

----------------------------------------------------------------------------------------------------
-- Bands (#453): what an uncommon item of an item-level band is worth, for the Disenchant page
----------------------------------------------------------------------------------------------------
-- A band is one row of the guide's uncommon table (an item-level range), per class (armour 4, weapon 2).
-- The normal value comes from pooled samples of the band when there are any, else the guide. The Salvager
-- value comes from measured salvager samples of the band ONLY: no model of the buff's bonus exists that is
-- verified (#453), so with too few samples there is no value, just the count. Prices are net: after the
-- profit house's AH cut, like everywhere else.

D.ENCHANTING = 333 -- the Enchanting skill line (Recipes.lua icons)
-- The skill a disenchant needs per band: ItemDisenchantLoot.SkillRequired is 0 in every one of its 54 rows for
-- build 1.60.1.70938 (wago.tools/db2/ItemDisenchantLoot, read 2026-12-01). The spell itself is Enchanting's.
D.SKILL_REQUIRED = 0
D.VOLATILE_SPREAD = 3 -- best outcome at least this many times the worst: marked volatile (a display threshold)
D.DEFAULT_MARGIN_PCT = 15 -- percent of the average value kept back from the max buy
D.MARGIN_PCT_STEPS = { 0, 5, 10, 15, 20, 25, 30, 40, 50 }

function D.MarginPct()
	local n = ns.db and tonumber(ns.db.settings.disenchantMarginPct)
	return n and math.min(90, math.max(0, math.floor(n))) or D.DEFAULT_MARGIN_PCT
end

-- The bands of a class ("armour" | "weapon"): { { lo, hi, classID } } in the guide's order.
function D.Bands(guide, kind)
	local out = {}
	for _, row in ipairs(guide and guide.uncommon or {}) do
		out[#out + 1] = { lo = row[1], hi = row[2], classID = kind == "weapon" and 2 or 4 }
	end
	return out
end

local function Plural(n)
	return n == 1 and "disenchant" or "disenchants"
end

-- The materials of a band: { source, n, mats, few, label } or nil. mode "normal": pooled samples, else the
-- guide. mode "salvager": pooled salvager samples only (nil without any).
function D.BandSource(band, env, mode)
	local item = { itemID = 0, quality = 2, level = band.lo, classID = band.classID }
	local p = env.samples and D.Pooled(env.samples, env.prefix, mode, item, band.lo, band.hi)
	local min = env.minSamples or D.DEFAULT_MIN_SAMPLES
	if p then
		return { source = "pooled", n = p.n, mats = p.mats, few = p.n < min,
			label = ("pooled, %d %s of uncommon items, item level %d-%d"):format(p.n, Plural(p.n), band.lo, band.hi) }
	end
	if mode == "normal" then
		local g = D.Guide(env.guide, item)
		if g then
			return { source = "guide", n = 0, mats = g.mats, few = false, label = D.GUIDE_LABEL }
		end
	end
	return nil
end

-- Expected, worst and best value of one disenchant, in whole copper, from materials and net unit prices.
-- unit(itemID) -> copper after the cut, or nil (no price). Worst = the lowest single outcome (one of the
-- materials at its smallest quantity), best = the highest. Returns { avg, worst, best } or { missing = ids }.
function D.Outcomes(mats, unit)
	local avg, worst, best, missing = 0, nil, 0, {}
	for _, m in ipairs(mats) do
		local u = unit(m.itemID)
		if not u then
			missing[#missing + 1] = m.itemID
		else
			avg = avg + u * m.quantity
			if m.chance > 0 then
				local lo, hi = math.floor(u * (m.min or m.perHit)), math.floor(u * (m.max or m.perHit))
				worst = worst and math.min(worst, lo) or lo
				best = math.max(best, hi)
			end
		end
	end
	if #missing > 0 then
		return { missing = missing }
	end
	return { avg = math.floor(avg), worst = worst or 0, best = best }
end

function D.Volatile(o)
	return o.worst <= 0 or o.best >= o.worst * D.VOLATILE_SPREAD
end

-- The most to pay for the item: the average after the cut less pct percent of it; nil when nothing is left.
function D.MaxBuy(avg, pct)
	local v = math.floor(avg * (100 - pct) / 100)
	return v > 0 and v or nil
end

-- One band's row: { lo, hi, normal = source, value = outcomes | nil, missing, salvager = source | nil,
-- salvagerValue, maxBuy, volatile, few }. unit as in Outcomes; pct = the margin in percent.
function D.BandRow(band, env, unit, pct)
	local row = { lo = band.lo, hi = band.hi, classID = band.classID }
	row.normal = D.BandSource(band, env, "normal")
	if row.normal then
		local o = D.Outcomes(row.normal.mats, unit)
		if o.missing then
			row.missing = o.missing
		else
			row.value = o
			row.maxBuy = D.MaxBuy(o.avg, pct)
			row.volatile = D.Volatile(o) or row.normal.few
		end
	end
	-- the Salvager: measured samples of the band, enough of them, else only the count
	local s = D.BandSource(band, env, "salvager")
	row.salvagerN = s and s.n or 0
	if s and not s.few then
		row.salvager = s
		local o = D.Outcomes(s.mats, unit)
		if o.missing then
			row.salvagerMissing = o.missing
		else
			row.salvagerValue = o
		end
	end
	return row
end

-- Enchanting skill of the running character: skill, max, or nil when the profession isn't learned.
function D.EnchantingSkill()
	if not (GetProfessions and GetProfessionInfo) then
		return nil
	end
	local list = { GetProfessions() }
	for i = 1, 6 do
		if list[i] then
			local ok, _, _, skill, max, _, _, line = pcall(GetProfessionInfo, list[i])
			if ok and line == D.ENCHANTING and type(skill) == "number" then
				return skill, max
			end
		end
	end
end

-- Whether the spellbook holds a disenchant spell (the client's own answer), nil when it can't be asked.
function D.KnowsDisenchant()
	if C_SpellBook and C_SpellBook.ContainsAnyDisenchantSpell then
		local ok, v = pcall(C_SpellBook.ContainsAnyDisenchantSpell)
		if ok and type(v) == "boolean" then
			return v
		end
	end
	return nil
end

-- Net copper per unit of a material at the profit house (after the cut), else the vendor price: the same
-- rule as ns.DisenchantValue. Second result when nil: "cut" (price but unverified cut) or "price".
function D.UnitNet(id, details)
	local v = MaterialValue(id, details or { labels = {}, cutTexts = {} }, {})
	if v then
		return v
	end
	local sale = ns.AuctionSale(id, 1)
	return nil, (sale and not sale.cut) and "cut" or "price"
end
