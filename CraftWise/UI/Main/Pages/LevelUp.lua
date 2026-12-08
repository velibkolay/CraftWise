-- Main window, Make › Level up (#154; spec in #150 "Make", board "Make › Level up"): which known recipe
-- gets the next skill point for the least money. Rows from ns.LevelingRows (grey recipes are left out;
-- the footer says so). Columns: Recipe, Chance (60 unit bar + percent; white when measured, grey with "~"
-- for the community formula), Cost, Sale, Net/craft, Per skill-up. Sort (ns.Leveling.Better, #364): fewest
-- crafts per point (highest chance) first, then the net per craft (most earned, else least spent); the
-- Per skill-up header sorts by that order (again to reverse it). Hero = the first row with its chance and per skill-up figure
-- (ns.HeroCards.BestSkillUp). Money that earns shows "+", money it costs "−" in C.danger.
local _, ns = ...
local M = ns.Main
local MK = M.Make
local Style, L = ns.Style, ns.L
local C = Style.C

local CHANCE_BAR = 60
local CHANCE_COLUMN = 3

local LevelPage = {}
M.LevelPage = LevelPage

local COLUMNS = {
	{ key = "icon", icon = true, width = 22 },
	MK.Column("name", L["Recipe"], 200, "LEFT", "Body", true),
	{ key = "chance", label = L["Chance"], width = 130, sort = true, text = function() return "" end,
		tip = function(r) return r.view and r.view.tips.chance end },
	MK.Column("cost", L["Cost"], 80, "RIGHT", "Figure", true),
	MK.Column("saleValue", L["Sale"], 80, "RIGHT", "Figure", true),
	MK.Column("netEarn", L["Net/craft"], 84, "RIGHT", "Figure", true),
	MK.Column("now", L["Now"], 78, "RIGHT", "Figure"), -- #376: Net/craft at the current lowest prices; hidden when the profit prices are
	MK.Column("perSkill", L["Per skill-up"], nil, "RIGHT", "FigureBold", true),
}
LevelPage.COLUMNS = COLUMNS

-- The columns on show: without Now while the profit prices are the current lowest anyway (#376).
function LevelPage.Columns()
	if ns.NowDiffers() then
		return COLUMNS
	end
	local out = {}
	for _, col in ipairs(COLUMNS) do
		if col.key ~= "now" then
			out[#out + 1] = col
		end
	end
	return out
end

local function IndexOf(columns, key)
	for i, col in ipairs(columns) do
		if col.key == key then
			return i
		end
	end
end

-- "measured · 12 of your crafts", "estimate · community formula", "orange · every craft".
function LevelPage.ChanceNote(info)
	info = info or {}
	if info.kind == "orange" then
		return L["orange · every craft gives a point"]
	elseif info.kind == "formula" then
		return L["estimate · community formula"]
	elseif info.n then
		return (L["measured · %d of your crafts"]):format(info.n)
	end
	return nil
end

function LevelPage.View(r, ctx)
	local view = MK.NewView(r, r.outputItemID)
	local c, k, t = view.cells, view.colors, view.tips
	local info = r.chanceInfo or {}
	view.chanceText, view.chanceColor = MK.ChanceText(r.chance, info.kind)
	if not view.chanceText then
		view.chanceText, view.chanceColor = L["no data"], "text3"
		t.chance = { L["No chance yet"], (L["Not enough crafts recorded yet (%d, need %d), and no yellow/grey thresholds for an estimate."])
			:format(info.n or 0, ns.Leveling.MIN_CRAFTS) }
	end
	if r.costComplete then
		c.cost, k.cost = ns.FormatCoins(r.cost), "text"
	elseif (r.cost or 0) > 0 then
		c.cost, k.cost = ns.FormatCoins(r.cost) .. Style.Hex("danger") .. " +?|r", "text"
		t.cost = MK.WhyNoPrice(r, ctx)
	else
		c.cost, k.cost = M.NoPriceText(), "text3"
		t.cost = MK.WhyNoPrice(r, ctx)
	end
	if r.saleSource == "none" then
		c.saleValue, k.saleValue = L["no item"], "text3"
	elseif r.saleValue then
		c.saleValue, k.saleValue = ns.FormatCoins(r.saleValue) .. (r.saleSource == "auction" and MK.StaleAge(ctx) or ""), "text"
	else
		c.saleValue, k.saleValue = M.NoPriceText(), "text3"
		t.saleValue = { L["No sale price"], L["Counted as 0: no AH price at the profit house and no vendor price."] }
	end
	r.netEarn = r.net and -r.net or nil
	r.perSkill = r.perPoint and -r.perPoint or nil
	c.netEarn, k.netEarn = MK.Signed(r.netEarn)
	if not r.net then
		t.netEarn = MK.WhyNoPrice(r, ctx)
	end
	r.now = MK.Now(r, "level")
	if r.now then
		c.now, k.now, t.now = MK.NowCell(r.now, r, r.netEarn)
	end
	c.perSkill, k.perSkill = MK.Signed(r.perSkill)
	if not r.perPoint then
		t.perSkill = not r.net and MK.WhyNoPrice(r, ctx) or t.chance
	end
	view.rail = r.perSkill and { value = r.perSkill, zeroAt = 0.18 } or nil
	view.result, view.resultColor = c.perSkill, k.perSkill
	view.sub = view.chanceText
	if r.now and r.now.net then
		view.sub = view.sub .. " · " .. L["now"] .. " " .. (MK.Signed(r.now.net)) -- docked: no Now column (#376)
	end
	view.missing = r.net == nil
	return MK.Attach(r, view)
end

-- The chance cell: a 60 unit bar (white measured, grey estimate) and the percent after it.
local function DrawChance(b, r, ctx)
	local pos = MK.ColumnAt(LevelPage.Columns(), CHANCE_COLUMN, ctx)
	if not b.cwChance then
		local track = b:CreateTexture(nil, "ARTWORK")
		Style.Fill(track, C.rule)
		local fill = b:CreateTexture(nil, "ARTWORK", nil, 1)
		fill:SetTexture(Style.WHITE)
		local text = Style.Text(b, "Figure", "text")
		b.cwChance = { track = track, fill = fill, text = text }
	end
	local ch = b.cwChance
	ch.track:ClearAllPoints()
	ch.track:SetPoint("LEFT", b, "LEFT", pos.x, 0)
	ch.track:SetSize(CHANCE_BAR, 6)
	local p = r.chance or 0
	ch.fill:ClearAllPoints()
	ch.fill:SetPoint("LEFT", ch.track, "LEFT", 0, 0)
	ch.fill:SetSize(math.max(CHANCE_BAR * math.min(p, 1), 0.01), 6)
	local estimate = r.chanceInfo and r.chanceInfo.kind == "formula"
	local fc = estimate and C.text3 or C.text
	ch.fill:SetVertexColor(fc[1], fc[2], fc[3], 1)
	ch.fill:SetShown(p > 0)
	ch.text:ClearAllPoints()
	ch.text:SetPoint("LEFT", b, "LEFT", pos.x + CHANCE_BAR + 8, 0)
	ch.text:SetText(r.view.chanceText)
	local tc = Style.Color(r.view.chanceColor)
	ch.text:SetTextColor(tc[1], tc[2], tc[3], 1)
end

local SORT_NOTES = {
	perSkill = L["fewest crafts per point first, then net per craft"],
	name = L["by name"], chance = L["by chance"], cost = L["by cost"], saleValue = L["by sale"], netEarn = L["by net per craft"],
}

-- The list's own order: the Per skill-up column uses the Level up ranking (reversed when clicked
-- again, rows without a figure stay last), every other column the plain one.
function LevelPage.SortRows(rows, key, desc)
	if key == "perSkill" then
		local Better = ns.Leveling.Better
		table.sort(rows, function(a, b)
			if desc or (a.perPoint == nil) ~= (b.perPoint == nil) then
				return Better(a, b)
			end
			return Better(b, a)
		end)
		return rows
	end
	table.sort(rows, ns.Profit.Comparator(key, desc))
	return rows
end

function LevelPage.Hero(rows)
	local h, why = ns.HeroCards.BestSkillUp(rows)
	local label = L["Best skill-up right now"]
	if not h then
		return MK.NoHero(label, why)
	end
	local row
	for _, r in ipairs(rows) do
		if r.recipeID == h.recipeID then
			row = r
		end
	end
	local parts = { MK.ColorWord(h.color) }
	if h.net and h.net <= 0 then
		parts[#parts + 1] = (L["earns %s per craft after selling it"]):format("+" .. ns.FormatCoins(-h.net))
	elseif h.net then
		parts[#parts + 1] = (L["costs %s per craft"]):format(ns.FormatCoins(h.net))
	end
	local figure, color = MK.Signed(-h.perPoint)
	return {
		label = label, name = h.name, nameColor = "text", sub = table.concat(parts, " · "),
		figureLabel = L["Per skill-up"], figure = figure, figureColor = color,
		data = h, chanceNote = LevelPage.ChanceNote(row and row.chanceInfo),
		middle = 42, -- docked: the chance, its bar and how it was found
	}
end

-- The middle: "Skill-up chance" and the percent, an 8 unit bar, how the chance was found.
local function DrawHero(slot, hero)
	local frame = slot
	if not frame then
		return
	end
	if not frame.cw then
		frame.cw = true
		frame.label = Style.Text(frame, "Label", "text3")
		frame.label:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -2)
		frame.label:SetText(L["Skill-up chance"])
		frame.pct = Style.Text(frame, "Figure", "text")
		frame.pct:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
		frame.track = frame:CreateTexture(nil, "ARTWORK")
		Style.Fill(frame.track, C.rule)
		frame.track:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -17)
		frame.track:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -17)
		frame.track:SetHeight(8)
		frame.fill = frame:CreateTexture(nil, "ARTWORK", nil, 1)
		frame.fill:SetTexture(Style.WHITE)
		frame.fill:SetPoint("TOPLEFT", frame.track, "TOPLEFT", 0, 0)
		frame.note = Style.Text(frame, "Caption", "text3")
		frame.note:SetPoint("TOPLEFT", frame.track, "BOTTOMLEFT", 0, -4)
	end
	local h = hero and hero.data
	for _, region in ipairs({ frame.label, frame.pct, frame.track, frame.fill, frame.note }) do
		region:SetShown(h ~= nil)
	end
	if not h then
		return
	end
	local text, color = MK.ChanceText(h.chance, h.chanceKind)
	frame.pct:SetText(text or "")
	local tc = Style.Color(color or "text")
	frame.pct:SetTextColor(tc[1], tc[2], tc[3], 1)
	local width = frame.barWidth or 300
	frame.fill:SetSize(math.max(width * math.min(h.chance or 0, 1), 0.01), 8)
	local fc = h.chanceEstimate and C.text3 or C.text
	frame.fill:SetVertexColor(fc[1], fc[2], fc[3], 1)
	frame.note:SetText(hero.chanceNote or "")
end

function LevelPage.Model(ctx)
	local rows = MK.LevelRows(ctx.professionID)
	local values = {}
	for i, r in ipairs(rows) do
		LevelPage.View(r, ctx)
		values[i] = r.perSkill
	end
	ctx.railMax = Style.SharedScale(values)
	local crafts = ns.CraftsRecorded and ns.CraftsRecorded() or 0
	return {
		rows = rows,
		hero = LevelPage.Hero(rows),
		listTitle = L["Known recipes that still give skill"],
		-- docked: the sale note of the list header (no room right of the title) joins the note
		listNote = MK.SortNote(M.Page("level"), SORT_NOTES)
			.. (M.IsDocked(ctx) and (" · " .. L["Sale: AH after cut when it passes your AH rule, else vendor"]) or ""),
		empty = L["No known recipe at your skill gives skill-ups. Learn new ones on the Learn page."],
		footer = L["Chance: your own crafts at this colour; ~ marks the community formula while you have too few. Grey recipes are left out."],
		footerRight = MK.BasisNote("level", rows) .. " · " .. (L["%d crafts recorded"]):format(crafts),
	}
end

M.RegisterPage({
	key = "level", section = "make", label = L["Level up"], order = 3, title = L["Level up"],
	profession = true, prices = true,
	events = { "SKILLUPS_CHANGED", "BAGS_CHANGED", "LEDGER_CHANGED" },
	columns = LevelPage.Columns,
	columnsAll = COLUMNS,
	sort = { key = "perSkill", desc = true },
	SortRows = LevelPage.SortRows,
	Model = LevelPage.Model,
	Hero = function(_, hero, ctx, slot)
		local m = ctx.metrics or M.WINDOW_METRICS
		if slot then
			slot.barWidth = (m.width or 880) - 2 * m.pad - 2 * m.heroPadX - m.heroLeft - m.heroRight - 2 * m.heroGap
		end
		DrawHero(slot, hero)
	end,
	Tools = MK.BuildTools,
	UpdateTools = MK.UpdateTools,
	ListTools = function(slot)
		slot.note = Style.Text(slot, "Caption", "text3")
		slot.note:SetPoint("RIGHT", slot, "RIGHT", 0, 0)
		slot.note:SetJustifyH("RIGHT")
		slot.note:SetText(L["Sale: AH after cut when it passes your AH rule, else vendor"])
	end,
	UpdateListTools = function(slot, ctx)
		slot.note:SetShown(not M.IsDocked(ctx))
	end,
	dockedListToolsWidth = 0,
	InitRow = function(b, r, ctx)
		DrawChance(b, r, ctx)
		local columns = LevelPage.Columns()
		local per = IndexOf(columns, "perSkill")
		MK.DrawSkeleton(b, per, MK.ColumnAt(columns, per, ctx), r.net == nil, ctx)
	end,
	Open = function(content, r, ctx)
		MK.DrawOpen(content, r, nil, ctx)
	end,
	OpenHeight = function(r, ctx)
		return MK.OpenHeight(r, nil, ctx)
	end,
	RowTooltip = function(owner, r, ctx)
		MK.ShowLevelTooltip(owner, r, ctx and ctx.professionID and ns.ProfessionSkill(ctx.professionID))
	end,
})

----------------------------------------------------------------------------------------------------
-- Make › Plan (#25, Veli 2026-12-08): the Skill plan (ns.SkillPlan, Leveling.lua) as ordered steps from your skill
-- to a target. List bar: "Plan to" (target skill), "Learn up to" (the highest learn skill a new recipe may need) and
-- the Learnable chip (recipes you can learn at a trainer or buy, else known ones only); saved per character and
-- profession. A step row: Recipe, Skill (from-to), Chance, Crafts, Learn first (cost and where, only on the step that
-- first needs it), Buy (mats to buy after bags, bank and mail) and Net (mats at bulk price - what the crafts bring
-- back). Open: where to learn it, how the sale was counted, the shopping list (need, have, buy, each, total; a
-- reagent made from its own mats with those under it), Skip and Add to basket. After the steps, "Not in the plan":
-- recipes you cannot use now with the reason (reputation, Merchant's Favor, other faction, drop, cooldown, skipped).
----------------------------------------------------------------------------------------------------
local Plan = ns.SkillPlan
local PlanPage = {}
M.PlanPage = PlanPage

PlanPage.LINE = 15 -- a text line of the opened row
PlanPage.SHOP_LINE = 16
PlanPage.SHOP_COLUMNS = { item = 0, need = 250, have = 300, buy = 350, each = 410, total = 490 } -- right edges after item
PlanPage.SHOP_WIDTH = 560 -- narrower than this (docked): only Item, Buy and Total
PlanPage.SHOP_NARROW = { buy = -90, total = 0 } -- right edges, from the card's width

-- The shopping columns for a card of width w: { key = right edge } plus the item name's width.
function PlanPage.ShopColumns(w)
	if not w or w >= PlanPage.SHOP_WIDTH then
		local col = PlanPage.SHOP_COLUMNS
		return { need = col.need, have = col.have, buy = col.buy, each = col.each, total = col.total }, col.need - 50
	end
	local n = PlanPage.SHOP_NARROW
	return { buy = w + n.buy, total = w + n.total }, w + n.buy - 40
end

local PLAN_COLUMNS = {
	{ key = "icon", icon = true, width = 22 },
	MK.Column("name", L["Recipe"], 190, "LEFT", "Body"),
	MK.Column("skill", L["Skill"], 70, "RIGHT", "Figure"),
	MK.Column("chance", L["Chance"], 64, "RIGHT", "Figure"),
	MK.Column("crafts", L["Crafts"], 52, "RIGHT", "Figure"),
	MK.Column("learn", L["Learn first"], nil, "LEFT", "Small"),
	MK.Column("buy", L["Buy mats"], 80, "RIGHT", "Figure"),
	MK.Column("net", L["Net"], 80, "RIGHT", "FigureBold"),
}
PLAN_COLUMNS[3].fontOf = function(r)
	return r.blocked and "Small" or "Figure"
end
PlanPage.COLUMNS = PLAN_COLUMNS
PlanPage.LEARN_COLUMN = 6
PlanPage.BLOCKED_EXTRA = 160 -- a blocked row's reason also takes the empty Buy mats and Net cells

local function Range(a, b)
	return a == b and tostring(a) or (a .. "-" .. b)
end

-- "55-100%" (lowest to highest chance of the step), "~" when the community formula gave one.
function PlanPage.ChanceText(st)
	local lo, hi = math.floor(st.chanceLow * 100 + 0.5), math.floor(st.chanceHigh * 100 + 0.5)
	return (st.estimate and "~" or "") .. Range(lo, hi) .. "%"
end

local KIND_WORDS = { trainer = L["Trainer"], vendor = L["Vendor"], auction = L["AH"] }

-- "Trainer · 1g 50s", "Vendor · 2g · BoP", "AH · 80s": the learn cell. Cost unknown: "price unknown".
function PlanPage.LearnText(route)
	if not route then
		return nil
	end
	local parts = { KIND_WORDS[route.kind] or route.kind }
	parts[#parts + 1] = route.cost and ns.FormatCoins(route.cost) or L["price unknown"]
	if route.favor then
		parts[#parts + 1] = Style.Hex("skill.orange") .. (L["%d Favor"]):format(route.favor) .. "|r"
	end
	if route.bop then
		parts[#parts + 1] = Style.Hex("skill.orange") .. L["BoP"] .. "|r"
	end
	return table.concat(parts, " · ")
end

-- "Learn at Josef Gregorian, Undercity: 1g 50s [seen by you]": the first line of an opened step.
function PlanPage.WhereLine(route)
	local where = route.where or KIND_WORDS[route.kind] or route.kind
	local cost = route.cost and ns.FormatCoins(route.cost) or L["price unknown"]
	if route.favor then
		cost = cost .. " + " .. (L["%d Merchant's Favor"]):format(route.favor)
	end
	local text = (L["Learn first at %s: %s"]):format(where, cost)
	if route.kind == "trainer" and not route.where then
		text = (L["Learn first at a trainer: %s"]):format(cost)
	end
	if route.bop then
		text = text .. " · " .. L["binds on pickup: buy it in person"]
	end
	local label = route.costLabel and route.costLabel ~= route.label and (route.label and (route.label .. ", ") or "") .. route.costLabel
		or route.label
	return text, label
end

-- How the crafts of a step were counted as sold.
function PlanPage.SaleLine(st)
	local s = st.sale
	local n = st.crafts
	if not s.ah and s.vendor == 0 then
		return L["Sells for nothing: counted as 0"]
	end
	if s.ah and st.sale.ahCrafts > 0 then
		local rest = n - s.ahCrafts
		local text = (L["Sells %d at the AH for %s each (1.5 days of region sales)"]):format(s.ahCrafts, ns.FormatCoins(s.ah))
		if rest > 0 then
			text = text .. ", " .. (L["%d at a vendor for %s"]):format(rest, ns.FormatCoins(s.vendor))
		end
		return text
	end
	local why = ({ bop = L["binds on pickup"], noprice = L["no AH price"], cut = L["AH cut unverified"],
		rule = L["the AH does not pay enough over a vendor"], nodemand = L["no TSM sales data"],
		rate = L["sells too rarely at the AH"] })[s.why or ""] or L["the AH takes no more"]
	return (L["Sells at a vendor for %s each (%s)"]):format(ns.FormatCoins(s.vendor), why)
end

function PlanPage.View(st, ctx)
	local view = MK.NewView(st, st.outputItemID)
	local c, k, t = view.cells, view.colors, view.tips
	view.nameColor = "text"
	if st.blocked then
		view.nameColor = "text3"
		c.skill, k.skill = st.required and (L["learn"] .. " " .. st.required) or "", "text3"
		c.learn, k.learn = st.blocked.text, st.blocked.kind == "skip" and "text3" or "text2"
		view.sub = st.blocked.text
		return MK.Attach(st, view)
	end
	c.skill, k.skill = Range(st.from, st.to), "text"
	t.skill = { L["Skill"], (L["From %d to %d. Yellow at %d, grey at %d."]):format(st.from, st.to, st.yellow, st.grey) }
	c.chance, k.chance = PlanPage.ChanceText(st), st.estimate and "text2" or "text"
	if st.estimate then
		t.chance = { L["Chance"], L["~ marks the community formula: you have too few crafts of this recipe at this colour."] }
	end
	c.crafts, k.crafts = tostring(st.crafts), "text"
	if st.learn then
		c.learn, k.learn = PlanPage.LearnText(st.learn), "text"
		local line, label = PlanPage.WhereLine(st.learn)
		t.learn = { L["Learn first"], line, label }
	else
		c.learn, k.learn = L["known"], "text3"
	end
	c.buy, k.buy = st.cash > 0 and ns.FormatCoins(st.cash) or L["in bags"], st.cash > 0 and "text" or "text3"
	t.buy = { L["Buy mats"], L["The mats of this step at bulk prices, minus what your bags, bank and mail hold (used once, step by step)."] }
	c.net, k.net = MK.Signed(-st.net)
	t.net = { L["Net"], L["Mats at bulk price minus what the crafts bring back. The learn fee is not in it."] }
	view.result, view.resultColor = c.net, k.net
	view.sub = Range(st.from, st.to) .. " · " .. (L["%d crafts"]):format(st.crafts)
		.. (st.cash > 0 and (" · " .. L["buy"] .. " " .. ns.FormatCoins(st.cash)) or "")
		.. (st.learn and (" · " .. PlanPage.LearnText(st.learn)) or "")
	return MK.Attach(st, view)
end

-- The rows: the steps in order, then a group row and the blocked recipes.
function PlanPage.Rows(plan, ctx)
	local rows = {}
	for i, st in ipairs(plan.steps) do
		PlanPage.View(st, ctx)
		st.key, st.order = "step:" .. i, i -- after the view: a recipe can come back in a later step
		rows[#rows + 1] = st
	end
	if #plan.blocked > 0 then
		rows[#rows + 1] = { group = true, key = "group:blocked", order = #rows + 1, title = L["Not in the plan"],
			note = (L["%d recipes you cannot use now"]):format(#plan.blocked) }
		for i, b in ipairs(plan.blocked) do
			PlanPage.View(b, ctx)
			b.key, b.order = "blocked:" .. b.recipeID, #plan.steps + 1 + i
			rows[#rows + 1] = b
		end
	end
	return rows
end

function PlanPage.Hero(plan, ctx)
	local label = (L["Plan to %d"]):format(plan.target)
	if plan.from >= plan.target then
		return MK.NoHero(label, (L["you are at %d already. Set a higher target with Plan to"]):format(plan.from))
	end
	if #plan.steps == 0 then
		return MK.NoHero(label, plan.learnable and L["no recipe gives a point at your skill"]
			or L["no known recipe gives a point at your skill. Turn on Learnable"])
	end
	local tot = plan.totals
	-- one short warning in place of the learn count: the sub line has room for about 50 characters
	local sub = { (L["%d steps"]):format(#plan.steps), (L["%d crafts"]):format(tot.crafts) }
	if plan.stop then
		sub[#sub + 1] = Style.Hex("danger") .. (L["stops at %d"]):format(plan.stop) .. "|r"
	elseif plan.maxSkill and plan.target > plan.maxSkill then
		sub[#sub + 1] = Style.Hex("skill.orange") .. (L["your cap is %d"]):format(plan.maxSkill) .. "|r"
	elseif tot.learns > 0 then
		sub[#sub + 1] = (L["learn %d recipes"]):format(tot.learns)
	end
	local figure, color = MK.Signed(-tot.net)
	return {
		label = label, name = (L["%d to %d"]):format(plan.from, plan.reached), nameColor = "text",
		sub = table.concat(sub, " · "), figureLabel = L["Net"], figure = figure, figureColor = color,
		data = tot, middle = 42,
	}
end

-- The middle: the gold to spend (mats to buy plus learn fees), then the three signed parts of Net (mats at
-- their value, bags included; learn fees; what selling brings back).
PlanPage.HERO_STATS = 4
function PlanPage.HeroStats(t)
	local unknown = t.learnUnknown > 0 and "?" or "" -- a learn fee we do not know: the sum is a floor
	local fees = t.learn > 0 and (MK.Signed(-t.learn)) or (t.learnUnknown > 0 and "" or M.DASH)
	return {
		{ L["Gold to spend"], ns.FormatCoins(t.cash + t.learn) .. unknown },
		{ L["Mats"], (MK.Signed(-t.mats)) },
		{ L["Learn fees"], fees .. unknown },
		{ L["Sales bring"], (MK.Signed(t.back)) },
	}
end

local function DrawPlanHero(_, hero, _, slot)
	if not slot then
		return
	end
	if not slot.cw then
		slot.cw = {}
		for i = 1, PlanPage.HERO_STATS do
			local label = Style.Text(slot, "Label", "text3")
			local value = Style.Text(slot, "Figure", "text")
			value:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -3)
			slot.cw[i] = { label = label, value = value }
		end
	end
	local step = math.floor((slot:GetWidth() or 0) / PlanPage.HERO_STATS)
	step = step > 0 and step or 86
	for i, s in ipairs(slot.cw) do
		s.label:ClearAllPoints()
		s.label:SetPoint("TOPLEFT", slot, "TOPLEFT", (i - 1) * step, -2)
	end
	local t = hero and hero.data
	local stats = t and PlanPage.HeroStats(t) or {}
	for i, s in ipairs(slot.cw) do
		s.label:SetShown(stats[i] ~= nil)
		s.value:SetShown(stats[i] ~= nil)
		if stats[i] then
			s.label:SetText(stats[i][1])
			s.value:SetText(stats[i][2])
		end
	end
end

function PlanPage.Build(professionID)
	local o = Plan.Options(professionID)
	local opts = Plan.Resolve(professionID, o)
	return Plan.Build(professionID, opts), o
end

-- Next to the list title: why the plan stops early, else the skill cap to train past, else which recipes it uses.
function PlanPage.ListNote(plan)
	if plan.stop then
		return Style.Hex("danger") .. (L["no recipe gives a point at %d"]):format(plan.stop) .. "|r"
	elseif plan.maxSkill and plan.target > plan.maxSkill then
		return Style.Hex("skill.orange") .. (L["skill cap %d: train the next rank"]):format(plan.maxSkill) .. "|r"
	end
	return plan.learnable and L["known and learnable recipes"] or L["known recipes only"]
end

function PlanPage.Model(ctx)
	local id = ctx.professionID
	if not id or ns.IsGathering(id) then
		return { rows = {}, empty = L["Pick a crafting profession: gathering skill comes from gathering."] }
	end
	local plan = PlanPage.Build(id)
	PlanPage.current = plan
	local docked = M.IsDocked(ctx)
	local rows = PlanPage.Rows(plan, ctx)
	local info = plan.info
	local right = { (L["%d recipes looked at"]):format(plan.candidates) }
	if info.aboveCap > 0 then
		right[#right + 1] = (L["%d above Learn up to"]):format(info.aboveCap)
	end
	if info.noThresholds > 0 then
		right[#right + 1] = (L["%d without skill-up data"]):format(info.noThresholds)
	end
	return {
		rows = rows,
		hero = PlanPage.Hero(plan, ctx),
		listTitle = docked and (L["%d steps"]):format(#plan.steps) or (L["%d steps to %d"]):format(#plan.steps, plan.reached),
		listNote = not docked and PlanPage.ListNote(plan) or nil,
		empty = L["Nothing to plan: no recipe gives a point between your skill and the target."],
		footer = L["Each point: the lowest (mats - sale) / chance, plus 1/6 of the learn fee. Mats you have count at AH value."],
		footerRight = table.concat(right, " · "),
	}
end

-- "Plan to [250]" and "Learn up to [250]": a 3 digit box, applied on Enter or when it loses focus.
local function SkillBox(slot, label, tip, apply)
	local text = Style.Text(slot, "Small", "text2")
	text:SetText(label)
	local box = CreateFrame("EditBox", nil, slot)
	box:SetSize(44, 22)
	box:SetAutoFocus(false)
	box:SetNumeric(true)
	box:SetMaxLetters(3)
	box:SetFontObject(Style.Fonts.Small)
	box:SetJustifyH("CENTER")
	box.border = Style.Border(box, C.ruleStrong)
	box:SetScript("OnEditFocusGained", function(self)
		self:HighlightText()
	end)
	box:SetScript("OnEnterPressed", function(self)
		self:ClearFocus()
	end)
	box:SetScript("OnEscapePressed", function(self)
		self.cwEscaped = true
		self:ClearFocus()
	end)
	box:SetScript("OnEditFocusLost", function(self)
		local escaped = self.cwEscaped
		self.cwEscaped = nil
		local n = not escaped and tonumber(self:GetText())
		if n and n >= 1 and n <= Plan.MAX_SKILL and n ~= self.cwValue then
			apply(math.floor(n))
			M.Refresh()
		else
			self:SetText(tostring(self.cwValue or ""))
		end
	end)
	box:SetScript("OnEnter", function(self)
		Style.ShowTip(self, label, tip)
	end)
	box:SetScript("OnLeave", function(self)
		Style.HideTip(self)
	end)
	text:SetPoint("RIGHT", box, "LEFT", -6, 0)
	return box, text
end

function PlanPage.ListTools(slot)
	local function opts()
		local id = M.Profession()
		return id and Plan.Options(id) or {}
	end
	slot.learnable = Style.Chip(slot, L["Learnable"])
	slot.learnable:SetScript("OnClick", function(self)
		local o = opts()
		o.learnable = not o.learnable
		self:SetOn(o.learnable)
		M.Refresh()
	end)
	slot.learnable:HookScript("OnEnter", function(self)
		Style.ShowTip(self, L["Learnable"], L["Also plan with recipes you can learn at a trainer or buy from a vendor or the AH. Off: only the recipes you know."])
	end)
	slot.learnable:HookScript("OnLeave", function(self)
		Style.HideTip(self)
	end)
	slot.cap, slot.capText = SkillBox(slot, L["Learn up to"], L["New recipes only up to this learn skill (your next trainer rank, say). Empty it to use the target."], function(n)
		opts().learnCap = n
	end)
	slot.target, slot.targetText = SkillBox(slot, L["Plan to"], L["The skill the plan ends at. It starts at your skill now."], function(n)
		local o = opts()
		o.target = n
	end)
	slot.learnable:SetPoint("RIGHT", slot, "RIGHT", 0, 0)
	slot.cap:SetPoint("RIGHT", slot.learnable, "LEFT", -14, 0)
	slot.target:SetPoint("RIGHT", slot.capText, "LEFT", -14, 0)
end

function PlanPage.UpdateListTools(slot, ctx)
	local id = ctx and ctx.professionID
	if not id then
		return
	end
	local o = Plan.Options(id)
	local r = Plan.Resolve(id, o)
	local docked = M.IsDocked(ctx)
	slot.targetText:SetText(docked and L["To"] or L["Plan to"])
	slot.capText:SetText(docked and L["Learn to"] or L["Learn up to"])
	slot.learnable:SetOn(o.learnable and true or false)
	for _, pair in ipairs({ { slot.target, r.target }, { slot.cap, r.learnCap } }) do
		local box, value = pair[1], pair[2]
		box.cwValue = value
		if not (box.HasFocus and box:HasFocus()) then
			box:SetText(tostring(value))
		end
	end
	slot.cap:SetAlpha(o.learnable and 1 or 0.5)
	slot.capText:SetAlpha(o.learnable and 1 or 0.5)
end

-- Group row parts (the Bags look): title, note, the 2 unit rule.
local function GroupParts(b)
	if b.cwPlanGroup then
		return b.cwPlanGroup
	end
	local g = {}
	g.title = Style.Text(b, "BodyBold", "text")
	g.title:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 22, 8)
	g.note = Style.Text(b, "Small", "text3")
	g.note:SetPoint("BOTTOMLEFT", g.title, "BOTTOMRIGHT", 8, 1)
	g.rule = b:CreateTexture(nil, "ARTWORK")
	Style.Fill(g.rule, C.text)
	g.rule:SetHeight(2)
	g.rule:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 0, 0)
	g.rule:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, 0)
	b.cwPlanGroup = g
	return g
end

function PlanPage.InitRow(b, data)
	local isGroup = data.group and true or false
	if isGroup or b.cwPlanGroup then
		local g = GroupParts(b)
		for _, part in pairs(g) do
			part:SetShown(isGroup)
		end
	end
	if b.hair then
		b.hair:SetShown(not isGroup)
	end
	for _, set in ipairs({ b.cells or {}, b.icons or {}, b.hits or {} }) do
		for _, region in pairs(set) do
			if isGroup then
				region:Hide()
			end
		end
	end
	if isGroup then
		b.cwPlanGroup.title:SetText(data.title)
		b.cwPlanGroup.note:SetText(data.note or "")
	else
		if b.icons and b.icons[1] then
			b.icons[1]:SetDesaturated(data.blocked and true or false)
			b.icons[1]:SetAlpha(data.blocked and 0.5 or 1)
		end
		local learn = b.cells and b.cells[PlanPage.LEARN_COLUMN]
		if data.blocked and learn then -- List re-sets the width on every init: this never adds up
			learn:SetWidth(learn:GetWidth() + PlanPage.BLOCKED_EXTRA)
		end
	end
end

function PlanPage.DockedRow(data)
	if data.group then
		return { group = { title = data.title, note = data.note, right = "" } }
	end
	return nil -- the row's view
end

-- The opened step: where to learn it, how it sells, the shopping list and the buttons.
function PlanPage.OpenLines(st)
	local lines = {}
	if st.blocked then
		lines[#lines + 1] = { text = (L["Not planned: %s."]):format(st.blocked.text), color = "text2" }
		return lines
	end
	if st.learn then
		local text, label = PlanPage.WhereLine(st.learn)
		lines[#lines + 1] = { text = text, label = label, color = "text" }
	end
	lines[#lines + 1] = { text = PlanPage.SaleLine(st), color = "text2" }
	return lines
end

function PlanPage.OpenHeight(st)
	if st.group then
		return 0
	end
	local n = #PlanPage.OpenLines(st)
	local shop = st.shop and #st.shop > 0 and (PlanPage.SHOP_LINE * (#st.shop + 1) + 6) or 0
	return n * PlanPage.LINE + 6 + shop + MK.BUTTON_HEIGHT + 8
end

local function ShopText(pool, content, font, color, text, x, y, right)
	local fs = pool:Text(font, color, text)
	if right then
		fs:SetJustifyH("RIGHT")
		fs:SetPoint("TOPRIGHT", content, "TOPLEFT", x, -y)
	else
		fs:SetPoint("TOPLEFT", content, "TOPLEFT", x, -y)
	end
	return fs
end

function PlanPage.Open(content, st, ctx)
	local pool = M.Pool(content)
	pool:Reset()
	if st.group then
		return
	end
	local y = 0
	local w = M.OpenInnerWidth(ctx)
	for _, line in ipairs(PlanPage.OpenLines(st)) do
		local fs = ShopText(pool, content, "Small", line.color, line.text .. (line.label and (" " .. Style.Hex("text3") .. "[" .. line.label .. "]|r") or ""), 0, y)
		fs:SetWidth(w) -- one line; the row's tooltip has the whole text
		fs:SetWordWrap(false)
		y = y + PlanPage.LINE
	end
	y = y + 6
	local col, nameW = PlanPage.ShopColumns(w)
	if st.shop and #st.shop > 0 then
		local heading = ShopText(pool, content, "Caption", "text3", col.need and L["Shopping (bags, bank and mail taken off)"] or L["Shopping"], 0, y)
		heading:SetWidth(nameW)
		heading:SetWordWrap(false)
		for key, label in pairs({ need = L["Need"], have = L["Have"], buy = L["Buy"], each = L["Each"], total = L["Total"] }) do
			if col[key] then
				ShopText(pool, content, "Caption", "text3", label, col[key], y, true)
			end
		end
		y = y + PlanPage.SHOP_LINE
		for _, line in ipairs(st.shop) do
			local name = MK.ItemName(line.itemID)
			local fs = ShopText(pool, content, "Small", line.depth > 0 and "text2" or "text", name, 14 * line.depth, y)
			fs:SetWidth(nameW - 14 * line.depth)
			fs:SetWordWrap(false)
			if col.need then
				ShopText(pool, content, "Figure", "text2", tostring(line.need), col.need, y, true)
				ShopText(pool, content, "Figure", line.have > 0 and "text" or "text3", tostring(line.have), col.have, y, true)
			end
			if line.make then
				ShopText(pool, content, "Small", "text2", (L["make %d"]):format(line.make), col.buy, y, true)
			else
				ShopText(pool, content, "Figure", line.buy > 0 and "text" or "text3", tostring(line.buy), col.buy, y, true)
			end
			if col.each and line.unit and not line.make then
				ShopText(pool, content, "Figure", "text2", ns.FormatCoins(line.unit), col.each, y, true)
			end
			if line.total then
				ShopText(pool, content, "Figure", "text", ns.FormatCoins(line.total), col.total, y, true)
			elseif line.buy > 0 and not line.make then
				ShopText(pool, content, "Small", "text3", M.NoPriceText(), col.total, y, true)
			end
			local hit = pool:Hit({ itemID = line.itemID })
			hit:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
			hit:SetSize(nameW, PlanPage.SHOP_LINE)
			y = y + PlanPage.SHOP_LINE
		end
		y = y + 6
	end
	local id, prof = st.recipeID, ctx and ctx.professionID
	local skipped = prof and Plan.Options(prof).skip[id]
	local skip = pool:Button(skipped and L["Use it again"] or L["Skip this recipe"], function()
		local o = Plan.Options(prof)
		o.skip[id] = not o.skip[id] or nil
		M.Refresh()
	end, { L["Skip this recipe"], L["Plans without it (too far to travel, say). It stays under Not in the plan, where you can use it again."] }, MK.BUTTON_HEIGHT)
	skip:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
	skip:SetShown(prof ~= nil and (not st.blocked or skipped) and true or false)
	local add = pool:Button((L["Add %d to basket"]):format(st.crafts or 0), function()
		ns.Basket.Add(id, prof, st.crafts)
	end, { L["Add to basket"], L["Puts these crafts in Make > Basket, which lists the mats to buy at the AH."] }, MK.BUTTON_HEIGHT)
	add:SetPoint("LEFT", skip, "RIGHT", MK.BUTTON_GAP, 0)
	add:SetShown(st.known and not st.blocked and (st.crafts or 0) > 0 and true or false)
end

function PlanPage.RowTooltip(owner, st)
	if st.group then
		return
	end
	local lines = PlanPage.OpenLines(st)
	local body = {}
	for _, line in ipairs(lines) do
		body[#body + 1] = line.text
	end
	Style.ShowTip(owner, st.name or "", unpack(body))
end

M.RegisterPage({
	key = "plan", section = "make", label = L["Plan"], order = 3.5, title = L["Skill plan"],
	profession = true, prices = true,
	events = { "SKILLUPS_CHANGED", "BAGS_CHANGED", "RECIPES_CHANGED", "LEDGER_CHANGED" },
	columns = PLAN_COLUMNS,
	sort = { key = "order", desc = false },
	SortRows = function(rows)
		table.sort(rows, function(a, b)
			return a.order < b.order
		end)
		return rows
	end,
	Model = PlanPage.Model,
	Hero = DrawPlanHero,
	Tools = MK.BuildTools,
	UpdateTools = MK.UpdateTools,
	ListTools = PlanPage.ListTools,
	UpdateListTools = PlanPage.UpdateListTools,
	dockedListToolsWidth = 270,
	InitRow = PlanPage.InitRow,
	DockedRow = PlanPage.DockedRow,
	Open = PlanPage.Open,
	OpenHeight = PlanPage.OpenHeight,
	RowTooltip = PlanPage.RowTooltip,
})
