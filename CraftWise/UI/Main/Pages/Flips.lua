-- Main window, Sell › Flips (#330): what the AH -> vendor flips actually earned. Stats on top (the hero: profit
-- of the chosen period, flips and units, what the units cost at the AH and what the vendors paid, the average
-- per flip, the best items), the history under it, newest first, one row per flip. Period chips: Today, 7
-- days, 30 days, All. Sources: Flips.lua (F.Stats, F.History); this file only draws them. Row data is kept
-- apart from the drawing. New design choices here are provisional (the page reuses the Ledger page's look).
-- The same file also holds Sell › Disenchant (#453, at the end): another AH-buying page of the section, kept
-- here so no new file (a TOC change) was needed; its maths is ns.Disenchant's band functions, drawn by DE below.
local _, ns = ...
local M = ns.Main
local S = M.Sell
local Style, L = ns.Style, ns.L

local P = {}

P.HISTORY_ROWS = 500
P.BEST_SHOWN = 3
P.PERIODS = {
	{ key = "today", label = L["Today"] },
	{ key = "d7", label = L["7 days"] },
	{ key = "d30", label = L["30 days"] },
	{ key = "all", label = L["All"] },
}
local PERIOD_LABEL = {}
for _, p in ipairs(P.PERIODS) do
	PERIOD_LABEL[p.key] = p.label
end

function P.Period()
	local v = ns.db.settings.flipsPeriod
	return PERIOD_LABEL[v] and v or "d7"
end

function P.SetPeriod(key)
	ns.db.settings.flipsPeriod = key
	M.Refresh()
end

----------------------------------------------------------------------------------------------------
-- Rows (data)
----------------------------------------------------------------------------------------------------

-- "03 Nov 14:20" for a flip, "03 Nov" for a folded day.
function P.WhenText(h)
	return h.day and date("%d %b", h.t) or date("%d %b %H:%M", h.t)
end

-- History rows of a period, newest first: { key, itemID, name, quality, when, units, cost, got, profit, note }.
function P.Rows(period, now)
	local since = ns.Flips.Since(period, now or time())
	local rows, ids = {}, {}
	for i, h in ipairs(ns.Flips.History(P.HISTORY_ROWS)) do
		if not since or h.t >= since then
			local name, quality = S.ItemName(h.itemID, { name = h.name, link = h.link })
			local note
			if h.notFlip then
				note = L["Not a flip: left out of the totals. Click the row to count it again."]
			elseif h.day then
				note = (L["%d flips that day"]):format(h.flips)
			elseif h.skip > 0 then
				note = (L["%d more units had no logged AH cost: left out"]):format(h.skip)
			end
			if not h.day and not h.notFlip then
				note = (note and note .. " " or "") .. L["Click the row if you bought it to use, not to flip."]
			end
			rows[#rows + 1] = { key = i, itemID = h.itemID, name = name, quality = quality, when = P.WhenText(h),
				units = h.units, cost = h.cost, got = h.got, profit = h.profit, note = note, ref = h.row,
				notFlip = h.notFlip }
			if not (h.name or h.link) then
				ids[#ids + 1] = h.itemID
			end
		end
	end
	return rows, ids
end

-- The hero: { label, profit, caption, spent, got, avg }.
function P.HeroData(stats)
	local best = {}
	for i = 1, math.min(#stats.best, P.BEST_SHOWN) do
		local b = stats.best[i]
		best[#best + 1] = ("%s %s"):format(S.ItemName(b.itemID, { name = b.name, link = b.link }), S.Signed(b.profit))
	end
	local caption = S.Count(stats.flips, L["flip"], L["flips"]) .. " · " .. S.Count(stats.units, L["unit"], L["units"])
	if #best > 0 then
		caption = caption .. " · " .. L["best"] .. ": " .. table.concat(best, ", ")
	end
	return { label = PERIOD_LABEL[stats.window], profit = stats.profit, caption = caption, spent = stats.spent,
		got = stats.got, avg = stats.avg, flips = stats.flips }
end

P.DOCKED_HERO_MIDDLE = 28 + 14 + 6 + 3 * 16

function P.Model()
	local period = P.Period()
	local stats = ns.Flips.Stats(period)
	local rows, ids = P.Rows(period)
	S.LoadNames(ids)
	local hero = P.HeroData(stats)
	hero.full, hero.height, hero.middle = true, 80, P.DOCKED_HERO_MIDDLE
	return { rows = rows, hero = hero,
		footer = L["Profit = what the vendor paid minus what the same units cost at the AH. Units without a logged AH cost are left out. Items you equipped and rows you marked \"not a flip\" are not counted."],
		empty = L["No flip recorded in this period. A flip is units bought at the AH and sold to a vendor."] }
end

----------------------------------------------------------------------------------------------------
-- Drawing
----------------------------------------------------------------------------------------------------

local function ProfitColor(v, r)
	if r and r.notFlip then
		return "text3"
	end
	return v and v < 0 and "danger" or "text"
end

-- #384: a click on a flip row marks it "not a flip" (bought to use), a second click counts it again.
function P.OnClick(row)
	if row and row.ref then
		ns.Flips.SetNotFlip(row.ref, not row.notFlip)
	end
end

local function Grey(r, normal)
	return r.notFlip and "text3" or normal
end

P.COLUMNS = {
	{ key = "when", label = L["When"], width = 100, font = "Small", color = function(r) return Grey(r, "text2") end },
	{ key = "icon", icon = true, width = 22 },
	{ key = "name", label = L["Item"], color = function(r) return r.notFlip and "text3" or S.QualityColor(r.quality) end,
		tip = function(r) if r.note then return { r.name, r.note } end end },
	{ key = "units", label = L["Units"], width = 60, align = "RIGHT", font = "Figure", color = function(r) return Grey(r, "text") end, text = function(r) return tostring(r.units) end },
	{ key = "cost", label = L["AH cost"], width = 100, align = "RIGHT", font = "Figure", color = function(r) return Grey(r, "text2") end,
		text = function(r) return S.Coins(r.cost) end },
	{ key = "got", label = L["Vendor paid"], width = 100, align = "RIGHT", font = "Figure", color = function(r) return Grey(r, "text") end,
		text = function(r) return S.Coins(r.got) end },
	{ key = "profit", label = L["Profit"], width = 100, align = "RIGHT", font = "FigureBold",
		color = function(r) return ProfitColor(r.profit, r) end,
		text = function(r) return r.notFlip and L["not a flip"] or S.Signed(r.profit) end },
}

function P.Columns()
	return P.COLUMNS
end

function P.Hero(card, hero, ctx, slot)
	if not slot.change then
		slot.change = S.Stat(slot, true)
		slot.change.label:Hide()
		slot.change:SetPoint("TOPLEFT", slot, "TOPLEFT", 0, 0)
		slot.change:SetSize(360, 56)
		slot.parts = {}
		for i = 1, 3 do
			slot.parts[i] = S.Stat(slot)
			slot.parts[i]:SetSize(110, 40)
		end
		slot.parts[3]:SetPoint("TOPRIGHT", slot, "TOPRIGHT", 0, -14)
		slot.parts[2]:SetPoint("TOPRIGHT", slot.parts[3], "TOPLEFT", -20, 0)
		slot.parts[1]:SetPoint("TOPRIGHT", slot.parts[2], "TOPLEFT", -20, 0)
	end
	slot.change:Set(nil, S.Signed(hero.profit), hero.caption)
	slot.parts[1]:Set(L["AH cost"], S.Coins(hero.spent))
	slot.parts[2]:Set(L["Vendor paid"], S.Coins(hero.got))
	slot.parts[3]:Set(L["Average per flip"], S.Signed(hero.avg))
end

function P.DockedRow(data)
	return {
		icon = data.itemID and C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(data.itemID) or nil,
		name = data.name, nameColor = data.notFlip and "text3" or S.QualityColor(data.quality),
		note = data.when .. " · " .. data.units .. "×",
		result = data.notFlip and L["not a flip"] or S.Signed(data.profit), resultColor = ProfitColor(data.profit, data),
		sub = L["AH cost"] .. " " .. (S.Coins(data.cost) or M.DASH) .. "  " .. L["Vendor paid"] .. " " .. (S.Coins(data.got) or M.DASH),
		tip = data.note and { data.name, data.note } or nil,
	}
end

function P.DockedHero(card, hero, ctx, slot)
	if not slot.change then
		slot.change = Style.Text(slot, "FigureL", "text")
		slot.change:SetPoint("TOPLEFT", slot, "TOPLEFT", 0, 0)
		slot.caption = Style.Text(slot, "Caption", "text3")
		slot.caption:SetPoint("TOPLEFT", slot, "TOPLEFT", 0, -28)
	end
	slot.change:SetText(S.Signed(hero.profit) or M.DASH)
	local c = Style.Color(ProfitColor(hero.profit))
	slot.change:SetTextColor(c[1], c[2], c[3], 1)
	slot.caption:SetText(hero.caption or "")
	M.Docked.StatLines(slot, {
		{ label = L["AH cost"], value = S.Coins(hero.spent) },
		{ label = L["Vendor paid"], value = S.Coins(hero.got) },
		{ label = L["Average per flip"], value = S.Signed(hero.avg) },
	}, 48)
end

function P.Tools(slot)
	slot.chips = {}
	local right
	for i = #P.PERIODS, 1, -1 do
		local p = P.PERIODS[i]
		local chip = Style.Chip(slot, p.label)
		chip.key = p.key
		chip:SetScript("OnClick", function()
			P.SetPeriod(p.key)
		end)
		if right then
			chip:SetPoint("RIGHT", right, "LEFT", -8, 0)
		else
			chip:SetPoint("RIGHT", slot, "RIGHT", 0, 0)
		end
		right = chip
		slot.chips[p.key] = chip
	end
end

function P.UpdateTools(slot)
	local period = P.Period()
	for key, chip in pairs(slot.chips) do
		chip:SetOn(key == period)
	end
end

M.RegisterPage({
	key = "flips", section = "sell", label = L["Flips"], order = 4, events = { "FLIPS_CHANGED", "LEDGER_CHANGED" },
	columns = P.Columns, Model = P.Model, Hero = P.Hero, OnClick = P.OnClick,
	DockedRow = P.DockedRow, DockedHero = P.DockedHero,
	Tools = P.Tools, UpdateTools = P.UpdateTools,
	P = P,
})

----------------------------------------------------------------------------------------------------
-- Sell › Disenchant (#453, phase 1): what uncommon gear is worth to disenchant, per item-level band, and the
-- most to pay for it. One table with a switch: armour | weapons. Values are after the AH cut, the average
-- next to the worst single outcome. The Salvager column is measured salvager samples only (no model of the
-- buff exists that is verified); until a band has enough of them it says so, with the count.
----------------------------------------------------------------------------------------------------

local D = ns.Disenchant
local DE = {}
M.DisenchantPage = DE

DE.KINDS = {
	{ key = "armour", label = L["Armour"], title = L["Uncommon armour"] },
	{ key = "weapon", label = L["Weapons"], title = L["Uncommon weapons"] },
}
local KIND_BY_KEY = {}
for _, k in ipairs(DE.KINDS) do
	KIND_BY_KEY[k.key] = k
end

function DE.Kind()
	local v = ns.db.settings.disenchantKind
	return KIND_BY_KEY[v] and v or "armour"
end

function DE.SetKind(key)
	ns.db.settings.disenchantKind = key
	M.Refresh()
end

local function Names(ids)
	local out = {}
	for i, id in ipairs(ids) do
		out[i] = (S.ItemName(id))
	end
	return table.concat(out, ", ")
end

-- "85 measured" (pooled samples of the band) / "Classic guide" / "3 measured · few samples".
function DE.SourceText(src)
	if not src then
		return nil
	end
	if src.source == "guide" then
		return L["Classic guide"]
	end
	local t = (L["%d measured"]):format(src.n)
	return src.few and (t .. " · " .. L["few samples"]) or t
end

-- Rows of a kind, in the guide's order: the band maths (ns.Disenchant.BandRow) plus the texts.
function DE.Rows(kind, env, margin)
	local cache, why = {}, {}
	local function unit(id)
		if cache[id] == nil then
			local v, reason = D.UnitNet(id)
			cache[id], why[id] = v or false, reason
		end
		return cache[id] or nil
	end
	local rows, ids = {}, {}
	for i, band in ipairs(D.Bands(env.guide, kind)) do
		local r = D.BandRow(band, env, unit, margin)
		r.key = i
		r.name = band.lo == band.hi and tostring(band.lo) or ("%d-%d"):format(band.lo, band.hi)
		r.why = why
		r.sourceText = DE.SourceText(r.normal)
		for _, id in ipairs(r.missing or {}) do
			ids[#ids + 1] = id
		end
		for _, m in ipairs(r.normal and r.normal.mats or {}) do
			ids[#ids + 1] = m.itemID
		end
		rows[#rows + 1] = r
	end
	return rows, ids
end

local function Missing(r, list)
	local cut, price = {}, {}
	for _, id in ipairs(list) do
		table.insert(r.why[id] == "cut" and cut or price, id)
	end
	local tip = {}
	if #price > 0 then
		tip[#tip + 1] = (L["No price for: %s."]):format(Names(price))
	end
	if #cut > 0 then
		tip[#tip + 1] = (L["The AH cut is unverified for: %s."]):format(Names(cut))
	end
	return tip
end

-- Cell texts, colours and tooltips of a row (r.view = { cells, colors, tips }).
function DE.View(r)
	local c, k, t = {}, {}, {}
	if r.value then
		c.avg, k.avg = S.Coins(r.value.avg), "text"
		c.worst, k.worst = S.Coins(r.value.worst), "text2"
		t.worst = { L["Worst case"], (L["The lowest single disenchant: %s. The best one: %s."]):format(S.Coins(r.value.worst), S.Coins(r.value.best)) }
		if r.maxBuy then
			c.maxBuy, k.maxBuy = S.Coins(r.maxBuy), "text"
		else
			c.maxBuy, k.maxBuy = M.DASH, "text3"
			t.maxBuy = { L["Nothing to pay"], L["The value after the cut is not above the margin."] }
		end
	else
		local why = r.normal and Missing(r, r.missing or {}) or { L["No source for this band."] }
		c.avg, k.avg = L["no price"], "text3"
		c.worst, k.worst, c.maxBuy, k.maxBuy = M.DASH, "text3", M.DASH, "text3"
		t.avg = { L["No value for this band"], unpack(why) }
	end
	if r.salvagerValue then
		c.salvager, k.salvager = S.Coins(r.salvagerValue.avg), "text"
		t.salvager = { L["With the Arcane Salvager"], (L["Measured: %d disenchants. Worst %s, best %s."]):format(r.salvager.n,
			S.Coins(r.salvagerValue.worst), S.Coins(r.salvagerValue.best)) }
	elseif r.salvagerMissing then
		c.salvager, k.salvager = L["no price"], "text3"
		t.salvager = { L["With the Arcane Salvager"], unpack(Missing(r, r.salvagerMissing)) }
	else
		-- no samples: a dash; some, but too few: the progress, "4 of 10" (the rule is in the footer)
		c.salvager, k.salvager = r.salvagerN > 0 and (L["%d of %d"]):format(r.salvagerN, D.MinSamples()) or M.DASH, "text3"
		t.salvager = { L["No Salvager data yet"], L["Only your own measured disenchants with the buff count. No bonus is assumed."] }
	end
	c.source, k.source = r.sourceText or M.DASH, r.normal and r.normal.few and "skill.orange" or "text2"
	if r.normal then
		t.source = { L["Source"], r.normal.label }
	end
	if r.volatile then
		c.mark, k.mark = "!", "skill.orange"
		local lines = {}
		if r.normal and r.normal.few then
			lines[#lines + 1] = L["Few samples: the average may be off."]
		end
		if r.value and D.Volatile(r.value) then
			lines[#lines + 1] = (L["Outcomes are far apart: %s to %s."]):format(S.Coins(r.value.worst), S.Coins(r.value.best))
		end
		t.mark = { L["Volatile"], unpack(lines) }
	end
	r.view = { cells = c, colors = k, tips = t }
	return r
end

function DE.SkillNote()
	local skill, max = D.EnchantingSkill()
	local parts = {}
	if skill then
		parts[1] = (L["Enchanting %d/%d"]):format(skill, max or skill)
	elseif D.KnowsDisenchant() == false then
		parts[1] = L["Enchanting not learned"]
	end
	-- the client's table says 0 for every band, but the spell's own check is not seen in game yet
	parts[#parts + 1] = L["Skill per band: not checked in game yet"]
	return table.concat(parts, " · ")
end

function DE.Model()
	local kind = DE.Kind()
	local rows, ids = DE.Rows(kind, D.Env(), D.Margin())
	S.LoadNames(ids)
	for _, r in ipairs(rows) do
		DE.View(r)
	end
	return { rows = rows, listTitle = KIND_BY_KEY[kind].title, listNote = DE.SkillNote(),
		footer = (L["After the AH cut, typical prices. Max buy = average less %s. ! = best outcome 3x the worst, or few samples. Salvager: your own disenchants with the buff, a value from %d per band."]):format(S.Coins(D.Margin()) or "0", D.MinSamples()),
		empty = L["No bands to show."] }
end

local function Col(key, label, width, font, align)
	return {
		key = key, label = label, width = width, font = font or "Figure", align = align or "RIGHT",
		-- "no price" is words, not a figure: Small, so it doesn't take the figures' monospace spacing
		fontOf = function(r) if r.view.cells[key] == L["no price"] then return "Small" end end,
		text = function(r) return r.view.cells[key] or "" end,
		color = function(r) return r.view.colors[key] or "text" end,
		tip = function(r) return r.view.tips[key] end,
	}
end

DE.COLUMNS = {
	{ key = "name", label = L["Item level"], width = 90, font = "Body", color = function() return "text" end,
		text = function(r) return r.name end },
	Col("avg", L["Average"], 96),
	Col("worst", L["Worst"], 96),
	Col("salvager", L["With Salvager"], 100),
	Col("maxBuy", L["Max buy"], 96, "FigureBold"),
	Col("mark", "", 24, "FigureBold", "CENTER"),
	Col("source", L["Source"], nil, "Small", "LEFT"),
}

function DE.DockedRow(r)
	local c = r.view.cells
	return { icon = false, name = (L["Item level %s"]):format(r.name), nameColor = "text",
		result = r.maxBuy and (L["max"] .. " " .. c.maxBuy) or M.DASH, resultColor = r.maxBuy and "text" or "text3",
		note = (c.source or "") .. (r.volatile and "  !" or ""), -- the warning goes with it
		sub = L["Average"] .. " " .. (c.avg or M.DASH) .. "  " .. L["Worst"] .. " " .. (c.worst or M.DASH),
		tip = r.view.tips.worst }
end

function DE.Tools(slot)
	slot.chips = {}
	local right
	for i = #DE.KINDS, 1, -1 do
		local k = DE.KINDS[i]
		local chip = Style.Chip(slot, k.label)
		chip:SetScript("OnClick", function()
			DE.SetKind(k.key)
		end)
		if right then
			chip:SetPoint("RIGHT", right, "LEFT", -8, 0)
		else
			chip:SetPoint("RIGHT", slot, "RIGHT", 0, 0)
		end
		right = chip
		slot.chips[k.key] = chip
	end
end

function DE.UpdateTools(slot)
	local kind = DE.Kind()
	for key, chip in pairs(slot.chips) do
		chip:SetOn(key == kind)
	end
end

M.RegisterPage({
	key = "disenchant", section = "sell", label = L["Disenchant"], order = 5, prices = true,
	events = { "PRICES_CHANGED", "BAGS_CHANGED" },
	columns = DE.COLUMNS, Model = DE.Model, DockedRow = DE.DockedRow,
	Tools = DE.Tools, UpdateTools = DE.UpdateTools,
	P = DE,
})
