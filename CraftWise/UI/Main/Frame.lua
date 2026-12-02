-- Main window: CraftWiseMainFrame, the window layout, refresh and opening (#153; spec "Main window shell").
-- One frame, strata MEDIUM, toplevel, clamped to the screen, in UISpecialFrames while "Close with Escape"
-- is on. Header: gold key block (W icon, "CraftWise"), five section tabs, AH status, gear, dock, close;
-- sub bar with the sub-pages (the nokta before the active one) and the page's tools; then the page:
-- stale card, hero card, list bar, list, footer - or one of the states. Built on first open.
-- The docked layouts (#161, Docked.lua) register with docked = true: their metrics feed the same
-- arrangement (m.docked picks the docked body: tabs on their own row, page tools in the list header, a
-- stacked hero card, two-line rows), and Arrange(frame, metrics) moves what differs in the header.
local _, ns = ...
local M = ns.Main
local Style, L = ns.Style, ns.L
local C = Style.C

local FRAME_NAME = "CraftWiseMainFrame"
local STATUS_POLL = 0.25 -- seconds between AH status checks while the window shows

-- Window layout (spec table, "Window layout" column; board "Window layout").
M.WINDOW_METRICS = {
	width = 880, height = 600, baseWidth = 880, baseHeight = 600, point = { "CENTER", "CENTER", 0, 40 }, cut = 22,
	header = 56, keyIcon = 30, keyX = 14, tabsX = 212, tabGap = 24, rightPad = 30, buttonGap = 6, statusGap = 8,
	subBar = 46, pad = 22, subGap = 18, noSubBarTop = 16,
	heroHeight = 76, heroPadX = 16, heroPadY = 12, heroCut = 14, heroLeft = 240, heroRight = 170, heroGap = 24,
	noticeGap = 10, listBar = 40, listGap = 12, listHeader = 24, rowHeight = 36, footer = 24,
	tabRow = 0, heroAfter = 0, openLeft = 56, openRight = 22,
}

-- Height above the sub bar: the header, plus the docked layout's row of section tabs.
function M.Chrome(m)
	return m.header + (m.tabRow or 0)
end

local f -- the frame

----------------------------------------------------------------------------------------------------
-- Header
----------------------------------------------------------------------------------------------------

local function IconButton(parent, texture, size, tip)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(24, 24)
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetAllPoints(b)
	Style.Fill(b.bg, C.text)
	b.bg:Hide()
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetTexture(texture)
	b.icon:SetSize(size, size)
	b.icon:SetPoint("CENTER", b, "CENTER", 0, 0)
	b.icon:SetVertexColor(C.text[1], C.text[2], C.text[3], 1)
	-- On: filled C.text with a dark icon (the gear while Settings shows; board "Settings").
	function b:SetOn(on)
		self.bg:SetShown(on and true or false)
		local c = on and Style.INK or C.text
		self.icon:SetVertexColor(c[1], c[2], c[3], 1)
	end
	b:SetScript("OnEnter", function(self)
		Style.ShowTip(self, self.cwTip or tip)
	end)
	b:SetScript("OnLeave", function(self)
		Style.HideTip(self)
	end)
	return b
end

local function BuildHeader()
	local head = CreateFrame("Frame", nil, f)
	f.head = head
	head:EnableMouse(true)
	head:RegisterForDrag("LeftButton")
	head:SetScript("OnDragStart", function()
		if f.movable and not M.UI().locked then
			f:StartMoving()
		end
	end)
	head:SetScript("OnDragStop", function()
		f:StopMovingOrSizing()
		if f.movable then
			local point, _, relativePoint, x, y = f:GetPoint(1)
			if point then
				M.UI().pos = { point, relativePoint, x, y }
			end
		end
	end)
	head.art = Style.HeaderArt(head)
	head.key = Style.KeyIcon(head, 30)
	head.brand = Style.Text(head, "Brand", Style.INK)
	head.brand:SetText("CraftWise")

	head.tabs = {}
	for i, section in ipairs(M.SECTIONS) do
		local tab = CreateFrame("Button", nil, head)
		tab.key = section.key
		tab.label = Style.Text(tab, "Section", "text3")
		tab.label:SetText(section.label)
		tab.label:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, -20)
		tab.bar = tab:CreateTexture(nil, "ARTWORK")
		Style.Fill(tab.bar, C.text)
		tab.bar:SetHeight(3)
		tab.bar:SetPoint("TOPLEFT", tab.label, "BOTTOMLEFT", 0, -6)
		tab.bar:SetPoint("TOPRIGHT", tab.label, "BOTTOMRIGHT", 0, -6)
		tab:SetScript("OnClick", function()
			M.SelectSection(section.key)
		end)
		head.tabs[i] = tab
	end

	head.close = IconButton(head, Style.Media.close, 11, L["Close"])
	head.close:SetScript("OnClick", function()
		f:Hide()
	end)
	head.dock = IconButton(head, Style.Media.dock, 14, L["Dock to screen edge"])
	head.dock:SetScript("OnClick", function()
		M.ToggleDock()
	end)
	head.gear = IconButton(head, Style.Media.gear, 14, L["Settings"])
	-- The docked layout's hairline under its row of section tabs.
	f.tabRule = Style.Rule(f, "H", C.rule)
	f.tabRule:Hide()
	head.gear:SetScript("OnClick", function()
		M.ToggleSettings()
	end)
	-- AH status: "Horde AH · 2 h ago"; stale in C.danger bold; while scanning orange with its nokta.
	head.status = Style.Text(head, "Caption", "text3")
	head.status:SetJustifyH("RIGHT")
	-- Hover: the scan summary per house (M.ScanSummary; was Records › Market's summary line).
	head.statusHit = CreateFrame("Frame", nil, head)
	head.statusHit:EnableMouse(true)
	head.statusHit:SetPoint("TOPLEFT", head.status, "TOPLEFT", -4, 6)
	head.statusHit:SetPoint("BOTTOMRIGHT", head.status, "BOTTOMRIGHT", 4, -6)
	head.statusHit:SetScript("OnEnter", function(self)
		M.ShowScanSummary(self)
	end)
	head.statusHit:SetScript("OnLeave", function(self)
		Style.HideTip(self)
	end)
	head.statusHit:Hide()
	head.live = Style.Nokta(head, C.live)
	head.live:Hide()
	-- "Scan AH" (#6): shown while an auction house is open; a click asks for the whole list.
	head.scan = Style.LineButton(head, L["Scan AH"], nil, 26)
	head.scan:SetScript("OnClick", function()
		if ns.Market and ns.Market.RequestScan then
			ns.Market.RequestScan()
		end
		M.Refresh()
	end)
	head.scan:HookScript("OnEnter", function(self)
		local model = M.ScanButton()
		if model.show then
			Style.ShowTip(self, unpack(model.tip))
		end
	end)
	head.scan:HookScript("OnLeave", function(self)
		Style.HideTip(self)
	end)
	head.scan:Hide()
	-- After a timeout (#291): ask again without waiting out the 15 minutes.
	head.retry = Style.LineButton(head, L["Try again anyway"], nil, 26)
	head.retry:SetScript("OnClick", function()
		if ns.Market and ns.Market.RequestScan then
			ns.Market.RequestScan(true)
		end
		M.Refresh()
	end)
	head.retry:HookScript("OnEnter", function(self)
		local model = M.ScanButton()
		if model.retry then
			Style.ShowTip(self, unpack(model.retry.tip))
		end
	end)
	head.retry:HookScript("OnLeave", function(self)
		Style.HideTip(self)
	end)
	head.retry:Hide()

	-- Scanning: a 2 unit orange progress line under the header.
	f.progress = CreateFrame("Frame", nil, f)
	f.progress:SetHeight(2)
	f.progress.track = f.progress:CreateTexture(nil, "ARTWORK")
	f.progress.track:SetAllPoints(f.progress)
	Style.Fill(f.progress.track, C.rule)
	f.progress.fill = f.progress:CreateTexture(nil, "ARTWORK", nil, 1)
	Style.Fill(f.progress.fill, C.live)
	f.progress.fill:SetPoint("TOPLEFT", f.progress, "TOPLEFT", 0, 0)
	f.progress.fill:SetPoint("BOTTOMLEFT", f.progress, "BOTTOMLEFT", 0, 0)
	f.progress:Hide()
end

-- Header arrangement of the window layout: key block, tabs from x 198 (gap 24), buttons 30 from the edge.
local function ArrangeHeader(m)
	local head = f.head
	head.scanPlaced = nil -- the status is anchored to the gear again: the scan button places itself anew
	head:ClearAllPoints()
	head:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
	head:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
	head:SetHeight(m.header)
	head.key:SetSize(m.keyIcon, m.keyIcon)
	head.key:ClearAllPoints()
	head.key:SetPoint("LEFT", head, "LEFT", m.keyX, 0)
	head.brand:ClearAllPoints()
	head.brand:SetPoint("LEFT", head.key, "RIGHT", 10, 0)
	head.brand:SetTextColor(Style.INK[1], Style.INK[2], Style.INK[3], 1)
	local x = m.tabsX
	for _, tab in ipairs(head.tabs) do
		local w = math.floor((tab.label:GetStringWidth() or 0) + 0.5)
		tab:ClearAllPoints()
		tab:SetPoint("TOPLEFT", head, "TOPLEFT", x, 0)
		tab:SetSize(w, m.header)
		tab.label:ClearAllPoints()
		tab.label:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, -20)
		x = x + w + m.tabGap
	end
	f.tabRule:Hide()
	for _, b in ipairs({ head.close, head.dock, head.gear }) do
		b:SetSize(24, 24)
	end
	head.dock.icon:SetTexture(Style.Media.dock)
	head.dock.cwTip = L["Dock to screen edge"]
	head.close:ClearAllPoints()
	head.close:SetPoint("RIGHT", head, "RIGHT", -m.rightPad, 0)
	head.dock:ClearAllPoints()
	head.dock:SetPoint("RIGHT", head.close, "LEFT", -m.buttonGap, 0)
	local dockShown = M.CanDock()
	head.dock:SetShown(dockShown)
	head.gear:ClearAllPoints()
	head.gear:SetPoint("RIGHT", dockShown and head.dock or head.close, "LEFT", -m.buttonGap, 0)
	head.status:ClearAllPoints()
	head.status:SetPoint("RIGHT", head.gear, "LEFT", -(m.buttonGap + m.statusGap), 0)
	head.status:SetJustifyH("RIGHT")
	head.status:SetWidth(0)
	f.progress:ClearAllPoints()
	f.progress:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, 0)
	f.progress:SetPoint("TOPRIGHT", head, "BOTTOMRIGHT", 0, 0)
end

-- The inverse tooltip of the AH status: the scan summary per house.
function M.ShowScanSummary(owner)
	local title, lines = M.ScanSummary()
	return Style.ShowTip(owner, title, unpack(lines))
end

-- The AH status in the header; returns its kind ("scanning" | "stale" | "ok" | "none") or nil when hidden.
local function UpdateStatus(page)
	local head = f.head
	if not (page and page.prices) then
		head.status:Hide()
		head.statusHit:Hide()
		head.live:Hide()
		f.progress:Hide()
		return nil
	end
	local status = M.PriceStatus()
	local text, kind = M.StatusText(status)
	head.status:SetText(text or "")
	head.status:SetShown(text ~= nil)
	head.statusHit:SetShown(text ~= nil)
	local stale = kind == "stale"
	head.status:SetFontObject(Style.Fonts[(stale or kind == "scanning" or kind == "done") and "Label" or "Caption"])
	local c = stale and C.danger or kind == "done" and C.text or C.text3
	head.status:SetTextColor(c[1], c[2], c[3], 1)
	if kind == "scanning" then
		head.live:ClearAllPoints()
		head.live:SetPoint("RIGHT", head.status, "LEFT", -6, 0)
		head.live:SetSize(8, 8)
		head.live:Show()
		local p = status.scanning
		local width = M.Layout().metrics.width or 880
		local fraction = status.own and status.own.fraction or (p and p.total > 0 and p.done / p.total) or 0
		f.progress.fill:SetWidth(math.max(width * fraction, 0.01))
		f.progress:Show()
	else
		head.live:Hide()
		f.progress:Hide()
	end
	return kind, status
end

-- The scan button's text, state and place (#6; the model is M.ScanButton). In the window layout it sits left
-- of the AH status, which follows it; docked, in the header's bottom right corner under the buttons.
local function UpdateScanButton()
	local head, layout = f.head, M.Layout()
	local m = layout.metrics
	local model = M.ScanButton()
	local btn = head.scan
	local key = model.show and ((m.docked and "docked" or "window") .. (model.retry and "+retry" or "")) or "hidden"
	if head.scanPlaced ~= key then
		local was = head.scanPlaced
		head.retry:SetShown(model.show and model.retry ~= nil)
		if key == "hidden" then
			btn:Hide()
			if was and was ~= "hidden" then
				ArrangeHeader(m) -- the status is anchored to the gear again
				if layout.Arrange then
					layout.Arrange(f, m)
				end
			end
		else
			btn:ClearAllPoints()
			if m.docked then
				btn:SetHeight(20)
				btn:SetPoint("BOTTOMRIGHT", head, "BOTTOMRIGHT", -m.rightPad, 2)
				head.status:SetWidth(math.max(m.width - m.titleX - m.rightPad - 3 * m.buttonSize - 2 * m.buttonGap - 6 - 120, 60))
				head.retry:SetHeight(20)
				head.retry:ClearAllPoints()
				head.retry:SetPoint("RIGHT", btn, "LEFT", -6, 0)
			else
				btn:SetHeight(26)
				btn:SetPoint("RIGHT", head.gear, "LEFT", -(m.buttonGap + m.statusGap), 0)
				head.retry:SetHeight(26)
				head.retry:ClearAllPoints()
				head.retry:SetPoint("RIGHT", btn, "LEFT", -6, 0)
				head.status:ClearAllPoints()
				head.status:SetPoint("RIGHT", model.retry and head.retry or btn, "LEFT", -(m.buttonGap + m.statusGap), 0)
			end
			btn:Show()
		end
		head.scanPlaced = key
	end
	if model.show then
		if btn.cwText ~= model.label then
			btn.cwText = model.label
			btn:SetLabel(model.label)
		end
		btn:SetEnabled(model.enabled)
		btn:SetAlpha(model.enabled and 1 or 0.6)
	end
end

-- The bar above the auction house window (#285, #297): what the scan is doing, as a line, a bar and a hint, for
-- someone who looks at the auctions and not at the CraftWise window. Parented to UIParent and anchored to the
-- TOP of Blizzard's AuctionHouseFrame, in the free space above it: the tabs (and the extra ones other addons
-- add) hang below the frame, so nothing clickable is under it. It takes no mouse input at all, so even where the
-- screen edge pushes it over the frame, clicks go through. A finished or failed scan's line stays M.AH_BAR_LINGER
-- seconds (the header keeps it longer), and Settings > Look can switch the bar off (ui.ahBar).
M.AH_BAR_LINGER = 6
local ahBar
local AH_BAR_POLL = 0.25

local function BuildAHBar()
	local bar = CreateFrame("Frame", nil, UIParent)
	bar:SetFrameStrata("DIALOG")
	bar:EnableMouse(false) -- never in the way of another frame's clicks (#297)
	bar:SetClampedToScreen(true)
	bar:SetHeight(50)
	bar.sheet = Style.Sheet(bar, C.card, C.cardFlap, 10, false)
	bar.text = Style.Text(bar, "Label", "text")
	bar.text:SetPoint("TOPLEFT", bar, "TOPLEFT", 14, -9)
	bar.text:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -14, -9)
	bar.text:SetJustifyH("LEFT")
	bar.text:SetWordWrap(false)
	bar.track = bar:CreateTexture(nil, "ARTWORK")
	Style.Fill(bar.track, C.rule)
	bar.track:SetHeight(4)
	bar.track:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 14, 20)
	bar.track:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", -14, 20)
	bar.fill = bar:CreateTexture(nil, "ARTWORK", nil, 1)
	Style.Fill(bar.fill, C.live)
	bar.fill:SetHeight(4)
	bar.fill:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 14, 20)
	bar.hint = Style.Text(bar, "Caption", "text2")
	bar.hint:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 14, 5)
	bar.hint:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", -14, 5)
	bar.hint:SetJustifyH("LEFT")
	bar.hint:SetWordWrap(false)
	local elapsed = 0
	bar:SetScript("OnUpdate", ns.Timed("Main: AH bar poll", function(self, dt)
		elapsed = elapsed + (dt or 0)
		if elapsed >= AH_BAR_POLL then
			elapsed = 0
			M.UpdateAHBar()
		end
	end))
	return bar
end

function M.AHBar()
	return ahBar
end

function M.UpdateAHBar()
	local host = _G.AuctionHouseFrame
	local model = host and host.IsShown and host:IsShown() and M.UI().ahBar ~= false and M.ScanModel() or nil
	if model and model.kind ~= "scanning" and time() - (model.finishedAt or time()) > M.AH_BAR_LINGER then
		model = nil -- done or failed: the line goes after a few seconds, the header keeps it
	end
	if not model then
		if ahBar then
			ahBar:Hide()
		end
		return nil
	end
	if not ahBar then
		ahBar = BuildAHBar()
	end
	if ahBar.host ~= host then
		ahBar.host = host
		ahBar:ClearAllPoints()
		ahBar:SetPoint("BOTTOMLEFT", host, "TOPLEFT", 0, 4)
		ahBar:SetPoint("BOTTOMRIGHT", host, "TOPRIGHT", 0, 4)
	end
	local failed, done = model.kind == "failed", model.kind == "done"
	ahBar.text:SetText(model.text)
	local c = failed and C.danger or C.text
	ahBar.text:SetTextColor(c[1], c[2], c[3], 1)
	local hint = model.hint or ""
	if model.eta then
		hint = hint .. "  ·  " .. (L["≈ %s left"]):format(M.Clock(model.eta))
	end
	ahBar.hint:SetText(hint)
	local fc = done and C.text or C.live
	ahBar.fill:SetVertexColor(fc[1], fc[2], fc[3], 1)
	ahBar.track:SetShown(model.fraction ~= nil)
	ahBar.fill:SetShown(model.fraction ~= nil)
	if model.fraction then
		local width = (ahBar:GetWidth() or host:GetWidth() or 640) - 28
		ahBar.fill:SetWidth(math.max(width * model.fraction, 0.01))
	end
	ahBar:Show()
	return model
end

----------------------------------------------------------------------------------------------------
-- Sub bar
----------------------------------------------------------------------------------------------------

local function BuildSubBar()
	local bar = CreateFrame("Frame", nil, f)
	f.sub = bar
	bar.rule = Style.Rule(bar, "H", C.rule)
	bar.rule:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
	bar.rule:SetPoint("TOPRIGHT", bar, "TOPRIGHT", 0, 0)
	bar.buttons = {}
	bar.nokta = Style.Nokta(bar)
	bar.nokta:Hide()
	bar.tools = CreateFrame("Frame", nil, bar) -- page tools, right aligned
end

local function SubButton(i)
	local bar = f.sub
	local b = bar.buttons[i]
	if not b then
		b = CreateFrame("Button", nil, bar)
		b.label = Style.Text(b, "Section", "text3")
		b:SetScript("OnClick", function(self)
			M.ShowPage(self.key)
		end)
		bar.buttons[i] = b
	end
	return b
end

-- The sub-pages of the section; the nokta hops (160 ms) when the active one changes.
local function UpdateSubBar(section, page, m)
	local bar = f.sub
	local pages = section ~= M.SETTINGS and M.SectionPages(section) or {}
	local shown = #pages > 1
	bar:SetShown(shown)
	if not shown then
		bar.nokta:Hide()
		return false
	end
	bar:ClearAllPoints()
	bar:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -M.Chrome(m))
	bar:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, -M.Chrome(m))
	bar:SetHeight(m.subBar)
	bar.rule:SetShown(not m.docked) -- docked: the tab row's hairline is right above it
	local x = m.pad
	for i, p in ipairs(pages) do
		local b = SubButton(i)
		b.key = p.key
		b.label:SetText(p.label)
		local active = p == page
		local c = active and C.text or C.text3
		b.label:SetTextColor(c[1], c[2], c[3], 1)
		local lead = active and 18 or 0 -- nokta (11) + gap 7
		local w = math.floor((b.label:GetStringWidth() or 0) + 0.5) + lead
		b:ClearAllPoints()
		b:SetPoint("LEFT", bar, "LEFT", x, 0)
		b:SetSize(w, m.subBar)
		b.label:ClearAllPoints()
		b.label:SetPoint("LEFT", b, "LEFT", lead, 0)
		if active then
			bar.nokta:MoveTo(b, "LEFT", 5.5, 0, f.lastSub == p.key)
			f.lastSub = p.key
		end
		b:Show()
		x = x + w + m.subGap
	end
	for i = #pages + 1, #bar.buttons do
		bar.buttons[i]:Hide()
	end
	bar.tools:ClearAllPoints()
	bar.tools:SetPoint("RIGHT", bar, "RIGHT", -m.pad, 0)
	bar.tools:SetSize(m.width / 2, m.subBar)
	return true
end

----------------------------------------------------------------------------------------------------
-- Page slots: each page builds its tools once into its own frames, shown only while it is current.
----------------------------------------------------------------------------------------------------

local slots = {} -- [page key] = { tools, listTools, footerTools, list, dlist, hero, dhero, body }
local listShown = {} -- [page key] = "list" | "dlist": the layout its list was drawn in last

local function Slots(page)
	local s = slots[page.key]
	if not s then
		s = {}
		slots[page.key] = s
	end
	return s
end

local function Slot(page, name, parent, builder, ctx)
	local s = Slots(page)
	if not s[name] and page[builder] then
		local frame = CreateFrame("Frame", nil, parent)
		frame:SetAllPoints(parent)
		s[name] = frame
		local ok, err = M.Call(page[builder], frame, ctx)
		if not ok then
			error(err, 0)
		end
	end
	return s[name]
end

-- For the specs: a page's slots and list.
function M.SlotsOf(key)
	return slots[key]
end

-- The page's list in the layout shown now (each layout has its own list: their rows draw differently).
function M.ListOf(key)
	local s = slots[key]
	if not s then
		return nil
	end
	local layout = M.Layout()
	return layout and layout.docked and s.dlist or s.list
end

local function HideOtherSlots(page)
	for key, s in pairs(slots) do
		if key ~= page.key then
			for _, frame in pairs(s) do
				frame:Hide()
			end
		end
	end
end

----------------------------------------------------------------------------------------------------
-- Body: stale card, hero card, list bar, list, footer; the panel for the states; custom bodies.
----------------------------------------------------------------------------------------------------

local function BuildBody()
	f.body = CreateFrame("Frame", nil, f)
	f.notice = M.StaleCard(f.body)

	local hero = CreateFrame("Frame", nil, f.body)
	f.hero = hero
	hero.sheet = Style.Sheet(hero, C.card, C.cardFlap, 14, false)
	hero.label = Style.Text(hero, "Label", "text3")
	hero.name = Style.Text(hero, "Hero", "text")
	hero.name:SetWordWrap(false)
	hero.sub = Style.Text(hero, "Caption", "text2")
	hero.sub:SetWordWrap(false)
	hero.figure = Style.Text(hero, "FigureL", "text")
	hero.figure:SetJustifyH("RIGHT")
	hero.figureLabel = Style.Text(hero, "Label", "text3") -- above the figure ("Pays off after")
	hero.figureLabel:SetJustifyH("RIGHT")
	hero.figureUnit = Style.Text(hero, "Small", "text2") -- after the figure ("crafts")
	hero.figureUnit:SetJustifyH("RIGHT")
	hero.middle = CreateFrame("Frame", nil, hero) -- the page's rails go here
	-- model.hero.tip = { title, line, ... }: a tooltip over the whole card (set in PlaceHero).
	hero:EnableMouse(true)
	hero:SetScript("OnEnter", function(self)
		if self.cwTip then
			Style.ShowTip(self, unpack(self.cwTip))
		end
	end)
	hero:SetScript("OnLeave", function(self)
		Style.HideTip(self)
	end)
	hero:Hide()

	-- Docked: the page's sub bar tools move into the list header, a row of their own (spec).
	f.toolsRow = CreateFrame("Frame", nil, f.body)
	f.toolsRow:Hide()

	local lb = CreateFrame("Frame", nil, f.body)
	f.listBar = lb
	lb.title = Style.Text(lb, "BodyBold", "text")
	lb.note = Style.Text(lb, "Caption", "text3")
	lb.tools = CreateFrame("Frame", nil, lb)
	lb:Hide()

	local foot = CreateFrame("Frame", nil, f)
	f.foot = foot
	foot.rule = Style.Rule(foot, "H", C.rule)
	foot.rule:SetPoint("TOPLEFT", foot, "TOPLEFT", 0, 0)
	foot.rule:SetPoint("TOPRIGHT", foot, "TOPRIGHT", 0, 0)
	foot.left = Style.Text(foot, "Caption", "text3")
	foot.left:SetJustifyH("LEFT")
	foot.left:SetWordWrap(false)
	foot.right = Style.Text(foot, "Caption", "text3")
	foot.right:SetJustifyH("RIGHT")
	foot.tools = CreateFrame("Frame", nil, foot)

	f.panel = M.Panel(f.body)
	f.panel:SetAllPoints(f.body)
end

-- Docked hero card, stacked (spec: label, name and figure on one line, the rail under; board "Docked
-- layout"): label (figure label right on its line), name left and figure right, the page's middle (its
-- rails, h.middle tall), the sub-line under it. hero.bare: the page draws the whole area (h.height).
local function PlaceDockedHero(h, m, drawn)
	local hero = f.hero
	local px, py = m.heroPadX, m.heroPadY
	local inner = m.width - 2 * m.pad - 2 * px
	hero.sheet:SetFlap(Style.Color(h.flap or "cardFlap"))
	hero.sheet:SetShown(not h.bare)
	local texts = { hero.label, hero.name, hero.sub, hero.figure, hero.figureLabel, hero.figureUnit }
	for _, t in ipairs(texts) do
		t:SetShown(not h.bare)
	end
	hero.middle:ClearAllPoints()
	if h.bare then
		hero.middle:SetPoint("TOPLEFT", hero, "TOPLEFT", 0, 0)
		hero.middle:SetPoint("BOTTOMRIGHT", hero, "BOTTOMRIGHT", 0, 0)
		return h.height or m.heroHeight
	end
	hero.label:ClearAllPoints()
	hero.label:SetPoint("TOPLEFT", hero, "TOPLEFT", px, -py)
	hero.label:SetText(h.label or "")
	local lc = Style.Color(h.labelColor or "text3")
	hero.label:SetTextColor(lc[1], lc[2], lc[3], 1)
	hero.figureLabel:ClearAllPoints()
	hero.figureLabel:SetPoint("TOPRIGHT", hero, "TOPRIGHT", -px, -py)
	hero.figureLabel:SetText(h.figureLabel or "")
	hero.figureLabel:SetShown((h.figureLabel or "") ~= "")
	local y = py + 14
	local hasName, hasFigure = (h.name or "") ~= "", (h.figure or "") ~= ""
	hero.name:SetShown(hasName)
	hero.figure:SetShown(hasFigure)
	hero.figureUnit:SetShown(hasFigure and (h.figureUnit or "") ~= "")
	if hasName or hasFigure then
		hero.figureUnit:ClearAllPoints()
		hero.figureUnit:SetText(h.figureUnit or "")
		hero.figure:ClearAllPoints()
		if (h.figureUnit or "") ~= "" then
			hero.figureUnit:SetPoint("TOPRIGHT", hero, "TOPRIGHT", -px, -(y + 9))
			hero.figure:SetPoint("TOPRIGHT", hero.figureUnit, "TOPLEFT", -4, 9)
		else
			hero.figure:SetPoint("TOPRIGHT", hero, "TOPRIGHT", -px, -y)
		end
		hero.figure:SetWidth(0)
		hero.figure:SetText(h.figure or "")
		local fc = Style.Color(h.figureColor or "text")
		hero.figure:SetTextColor(fc[1], fc[2], fc[3], 1)
		hero.name:ClearAllPoints()
		hero.name:SetPoint("TOPLEFT", hero, "TOPLEFT", px, -(y + 2))
		hero.name:SetWidth(hasFigure and math.max(inner - (h.figureWidth or 130), 80) or inner)
		hero.name:SetFontObject(Style.Fonts[h.nameFont or "Hero"])
		hero.name:SetText(h.name or "")
		local nc = Style.Color(h.nameColor or "text")
		hero.name:SetTextColor(nc[1], nc[2], nc[3], 1)
		y = y + 28
	end
	if drawn then
		local mh = h.middle or m.heroMiddle
		hero.middle:SetPoint("TOPLEFT", hero, "TOPLEFT", px, -(y + 4))
		hero.middle:SetPoint("TOPRIGHT", hero, "TOPRIGHT", -px, -(y + 4))
		hero.middle:SetHeight(mh)
		y = y + 4 + mh
	end
	local hasSub = (h.sub or "") ~= ""
	hero.sub:SetShown(hasSub)
	if hasSub then
		hero.sub:ClearAllPoints()
		hero.sub:SetPoint("TOPLEFT", hero, "TOPLEFT", px, -(y + 6))
		hero.sub:SetWidth(inner)
		hero.sub:SetText(h.sub)
		y = y + 6 + 12
	end
	return y + py
end

local function PlaceHero(model, m, drawn)
	local hero = f.hero
	local h = model.hero
	hero:SetShown(h ~= nil)
	hero.cwTip = h and h.tip or nil
	if not h then
		return 0
	end
	if m.docked then
		return PlaceDockedHero(h, m, drawn)
	end
	for _, t in ipairs({ hero.label, hero.name, hero.sub, hero.figure }) do
		t:Show()
	end
	local px, py = m.heroPadX, m.heroPadY
	hero.sheet:SetFlap(Style.Color(h.flap or "cardFlap")) -- the dog-ear carries a state (Farm: orange running)
	hero.label:ClearAllPoints()
	hero.label:SetPoint("TOPLEFT", hero, "TOPLEFT", px, -py)
	hero.label:SetText(h.label or "")
	local lc = Style.Color(h.labelColor or "text3")
	hero.label:SetTextColor(lc[1], lc[2], lc[3], 1)
	hero.name:ClearAllPoints()
	hero.name:SetPoint("TOPLEFT", hero.label, "BOTTOMLEFT", 0, -1)
	hero.name:SetWidth(m.heroLeft)
	hero.name:SetFontObject(Style.Fonts[h.nameFont or "Hero"])
	hero.name:SetText(h.name or "")
	local nc = Style.Color(h.nameColor or "text")
	hero.name:SetTextColor(nc[1], nc[2], nc[3], 1)
	hero.sub:ClearAllPoints()
	hero.sub:SetPoint("TOPLEFT", hero.name, "BOTTOMLEFT", 0, -1)
	hero.sub:SetWidth(m.heroLeft)
	hero.sub:SetText(h.sub or "")
	-- The figure, optionally with a label above it and a unit after it (boards "Learn", "Level up").
	local hasLabel, hasUnit = (h.figureLabel or "") ~= "", (h.figureUnit or "") ~= ""
	local dy = hasLabel and -6 or 0
	hero.figureUnit:ClearAllPoints()
	hero.figureUnit:SetText(h.figureUnit or "")
	hero.figureUnit:SetShown(hasUnit)
	hero.figure:ClearAllPoints()
	if hasUnit then
		hero.figureUnit:SetPoint("RIGHT", hero, "RIGHT", -px, dy - 3)
		hero.figure:SetPoint("RIGHT", hero.figureUnit, "LEFT", -4, 3)
	else
		hero.figure:SetPoint("RIGHT", hero, "RIGHT", -px, dy)
	end
	hero.figure:SetWidth(m.heroRight)
	hero.figure:SetText(h.figure or "")
	local fc = Style.Color(h.figureColor or "text")
	hero.figure:SetTextColor(fc[1], fc[2], fc[3], 1)
	hero.figureLabel:ClearAllPoints()
	hero.figureLabel:SetPoint("BOTTOMRIGHT", hero, "RIGHT", -px, 8)
	hero.figureLabel:SetText(h.figureLabel or "")
	hero.figureLabel:SetShown(hasLabel)
	-- h.full: the page draws the figures itself, over the whole card inside its padding (label still
	-- the shell's). h.bare: no card at all; the page draws its own cards in the slot (Auctions).
	hero.sheet:SetShown(not h.bare)
	hero.middle:ClearAllPoints()
	if h.bare then
		hero.middle:SetPoint("TOPLEFT", hero, "TOPLEFT", 0, 0)
		hero.middle:SetPoint("BOTTOMRIGHT", hero, "BOTTOMRIGHT", 0, 0)
	elseif h.full then
		hero.middle:SetPoint("TOPLEFT", hero, "TOPLEFT", px, -py)
		hero.middle:SetPoint("BOTTOMRIGHT", hero, "BOTTOMRIGHT", -px, py)
	else
		hero.middle:SetPoint("TOPLEFT", hero, "TOPLEFT", px + m.heroLeft + m.heroGap, -py)
		hero.middle:SetPoint("BOTTOMRIGHT", hero, "BOTTOMRIGHT", -(px + m.heroRight + m.heroGap), py)
	end
	return h.height or m.heroHeight
end

-- Draws a list page under the sub bar; top = y offset where the page starts.
local function DrawListPage(page, ctx, m, top, status, tools)
	local ok, model = M.Call(page.Model, ctx)
	if not ok then
		error(model, 0)
	end
	model = model or {}
	local y = top
	-- Stale: the card above the hero card.
	local stale = page.prices and status and status.stale and not status.scanning
	f.notice:SetShown(stale and true or false)
	if stale then
		f.notice:SetStatus(status)
		f.notice:ClearAllPoints()
		f.notice:SetPoint("TOPLEFT", f.body, "TOPLEFT", m.pad, -y)
		f.notice:SetPoint("TOPRIGHT", f.body, "TOPRIGHT", -m.pad, -y)
		y = y + M.STALE_CARD_HEIGHT + m.noticeGap
	end
	-- The page's hero drawing: docked, DockedHero when the page has one (else Hero, which then reads
	-- ctx.metrics); each layout has its own frame in the middle (s.hero, s.dhero).
	local drawHero = m.docked and (page.DockedHero or page.Hero) or page.Hero
	local heroHeight = PlaceHero(model, m, drawHero ~= nil)
	local s = Slots(page)
	local heroKey, otherKey = m.docked and "dhero" or "hero", m.docked and "hero" or "dhero"
	if s[otherKey] then
		s[otherKey]:Hide()
	end
	if heroHeight > 0 then
		f.hero:ClearAllPoints()
		f.hero:SetPoint("TOPLEFT", f.body, "TOPLEFT", m.pad, -y)
		f.hero:SetPoint("TOPRIGHT", f.body, "TOPRIGHT", -m.pad, -y)
		f.hero:SetHeight(heroHeight)
		f.hero.middle:SetShown(drawHero ~= nil)
		-- The page's own frame in the middle, hidden while another page shows (like its tools).
		local heroSlot
		if drawHero then
			if not s[heroKey] then
				s[heroKey] = CreateFrame("Frame", nil, f.hero.middle)
				s[heroKey]:SetAllPoints(f.hero.middle)
			end
			heroSlot = s[heroKey]
			heroSlot:Show()
		end
		local okHero, err = M.Call(drawHero, f.hero, model.hero, ctx, heroSlot)
		if not okHero then
			error(err, 0)
		end
		y = y + heroHeight + (m.heroAfter or 0)
	elseif s[heroKey] then
		s[heroKey]:Hide()
	end
	-- Docked: the page's tools (from the sub bar) in a row of their own above the list bar.
	f.toolsRow:Hide()
	if m.docked and tools then
		f.toolsRow:ClearAllPoints()
		f.toolsRow:SetPoint("TOPLEFT", f.body, "TOPLEFT", m.pad, -y)
		f.toolsRow:SetPoint("TOPRIGHT", f.body, "TOPRIGHT", -m.pad, -y)
		f.toolsRow:SetHeight(m.toolsRow)
		f.toolsRow:Show()
		y = y + m.toolsRow
	end
	-- List bar: "11 recipes" + note, the page's chips on the right (board "Window layout").
	local lb = f.listBar
	local listTools = Slot(page, "listTools", lb.tools, "ListTools", ctx)
	if model.listTitle or listTools then
		lb:ClearAllPoints()
		lb:SetPoint("TOPLEFT", f.body, "TOPLEFT", 0, -y)
		lb:SetPoint("TOPRIGHT", f.body, "TOPRIGHT", 0, -y)
		lb:SetHeight(m.listBar)
		lb.title:ClearAllPoints()
		lb.note:ClearAllPoints()
		lb.title:SetText(model.listTitle or "")
		lb.note:SetText(model.listNote or "")
		if m.docked then
			-- Docked list header, two lines like the rows: the title over its note, the chips right.
			local toolsW = listTools and (page.dockedListToolsWidth or 190) or 0
			local w = m.width - 2 * m.pad - toolsW - (listTools and 8 or 0)
			lb.title:SetPoint("TOPLEFT", lb, "TOPLEFT", m.pad, -3)
			lb.title:SetWidth(w)
			lb.title:SetWordWrap(false)
			lb.note:SetPoint("TOPLEFT", lb.title, "BOTTOMLEFT", 0, -2)
			lb.note:SetWidth(w)
			lb.note:SetWordWrap(false)
		else
			lb.title:SetPoint("LEFT", lb, "LEFT", m.pad, 0)
			lb.title:SetWidth(0)
			lb.note:SetPoint("LEFT", lb.title, "RIGHT", 8, 0)
			lb.note:SetWidth(0)
		end
		lb.tools:ClearAllPoints()
		lb.tools:SetPoint("RIGHT", lb, "RIGHT", -m.pad, 0)
		lb.tools:SetSize(m.docked and (m.width - 2 * m.pad) or m.width / 2, m.listBar)
		if listTools then
			listTools:Show()
			M.Call(page.UpdateListTools, listTools, ctx)
		end
		lb:Show()
		y = y + m.listBar
	else
		lb:Hide()
		y = y + m.listGap
	end
	-- The list itself: one per layout (s.list, s.dlist); the opened row follows a swap.
	local listKey, otherList = m.docked and "dlist" or "list", m.docked and "list" or "dlist"
	if not s[listKey] then
		s[listKey] = M.List(f.body, page, m.docked)
	end
	local list = s[listKey]
	if s[otherList] then
		s[otherList]:Hide()
		if listShown[page.key] ~= listKey then
			list.openKey = s[otherList].openKey
		end
	end
	listShown[page.key] = listKey
	list.onError = function(err)
		M.ShowError(page, err)
	end
	list:ClearAllPoints()
	list:SetPoint("TOPLEFT", f.body, "TOPLEFT", 0, -y)
	list:SetPoint("BOTTOMRIGHT", f.body, "BOTTOMRIGHT", 0, 0)
	local columns = page.columns
	if type(columns) == "function" then
		local okCols, cols = M.Call(columns, ctx)
		if not okCols then
			error(cols, 0)
		end
		columns = cols
	end
	list:SetRows(M.SortRows(page, model.rows or {}), ctx, columns or {}, m, model.empty)
	list:Show()
	-- Footer.
	f.foot.left:SetText(model.footer or "")
	f.foot.right:SetText(model.footerRight or "")
	if m.docked then
		-- one line in 344: the right part keeps its words, the left gets what is left
		local right = math.min((f.foot.right:GetStringWidth() or 0), 160)
		f.foot.right:SetWidth((model.footerRight or "") ~= "" and right or 0)
		f.foot.left:SetWidth(m.width - 2 * m.pad - (right > 0 and right + 12 or 0)
			- (Slots(page).footerTools and 110 or 0))
	else
		f.foot.left:SetWidth(0)
		f.foot.right:SetWidth(0)
	end
	return true
end

local function HideBody()
	f.notice:Hide()
	f.hero:Hide()
	f.listBar:Hide()
	f.toolsRow:Hide()
	f.panel:Hide()
	for _, s in pairs(slots) do
		for _, key in ipairs({ "list", "dlist", "body" }) do
			if s[key] then
				s[key]:Hide()
			end
		end
	end
end

-- The Error state over the page's body (a model, hero, tools or row that raised).
function M.ShowError(page, err)
	if not f then
		return
	end
	HideBody()
	f.foot.left:SetText("")
	f.foot.right:SetText("")
	f.panel:Set(M.ErrorSpec(page, err))
	f.lastError = err
end

-- What a state shows (First run, No prices).
local function StateSpec(state, page, ctx)
	local copy = M.StateCopy(state, ctx)
	local spec = { title = copy.title, body = copy.body, icon = state == "firstRun" }
	if state == "noPrices" then
		spec.buttons = { { label = copy.button, onClick = function()
			M.state.vendorOnly[page.key] = true
			M.Refresh()
		end } }
	end
	return spec
end

local function DrawPage(page, ctx, m, top, status, hasSub)
	HideBody()
	f.lastError = nil
	local tools = hasSub and Slot(page, "tools", f.sub.tools, "Tools", ctx) or nil
	if tools then
		-- Docked list pages: the tools sit in the list header (DrawListPage places the row).
		tools:ClearAllPoints()
		tools:SetAllPoints(m.docked and page.kind == "list" and f.toolsRow or f.sub.tools)
		tools:Show()
		M.Call(page.UpdateTools, tools, ctx)
	end
	f.body:ClearAllPoints()
	f.body:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -top)
	f.body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, page.footerHeight or m.footer)
	local footShown = page.kind == "list"
	f.foot:SetShown(footShown)
	if not footShown then
		f.body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
	end
	f.foot:ClearAllPoints()
	f.foot:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0)
	f.foot:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
	f.foot:SetHeight(page.footerHeight or m.footer)
	f.foot.left:SetWordWrap(false)
	f.foot.left:ClearAllPoints()
	f.foot.left:SetPoint("LEFT", f.foot, "LEFT", m.pad, 0)
	f.foot.right:ClearAllPoints()
	f.foot.tools:ClearAllPoints()
	f.foot.tools:SetPoint("RIGHT", f.foot, "RIGHT", -m.pad, 0)
	f.foot.tools:SetSize(m.width / 2, page.footerHeight or m.footer)
	local footTools = Slot(page, "footerTools", f.foot.tools, "FooterTools", ctx)
	if footTools then
		footTools:Show()
		M.Call(page.UpdateFooterTools, footTools, ctx)
		f.foot.right:SetPoint("RIGHT", f.foot.tools, "LEFT", -12, 0)
	else
		f.foot.right:SetPoint("RIGHT", f.foot, "RIGHT", -m.pad, 0)
	end
	local state = M.BlockingState(page, ctx)
	f.panel:Fit(m)
	f.panel:ClearAllPoints()
	f.panel:SetAllPoints(f.body)
	if state then
		f.foot:Hide()
		f.body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
		if m.docked and tools and page.kind == "list" then
			-- docked: the page's tools stay reachable over the state (First run: pick another profession)
			f.toolsRow:ClearAllPoints()
			f.toolsRow:SetPoint("TOPLEFT", f.body, "TOPLEFT", m.pad, 0)
			f.toolsRow:SetPoint("TOPRIGHT", f.body, "TOPRIGHT", -m.pad, 0)
			f.toolsRow:SetHeight(m.toolsRow)
			f.toolsRow:Show()
			f.panel:ClearAllPoints()
			f.panel:SetPoint("TOPLEFT", f.body, "TOPLEFT", 0, -m.toolsRow)
			f.panel:SetPoint("BOTTOMRIGHT", f.body, "BOTTOMRIGHT", 0, 0)
		end
		f.panel:Set(StateSpec(state, page, ctx))
		return state
	end
	if page.kind == "custom" then
		local s = Slots(page)
		if not s.body then
			s.body = CreateFrame("Frame", nil, f.body)
			s.body:SetAllPoints(f.body)
			local ok, err = M.Call(page.Build, s.body, ctx)
			if not ok then
				error(err, 0)
			end
		end
		s.body:Show()
		local ok, err = M.Call(page.Refresh, s.body, ctx)
		if not ok then
			error(err, 0)
		end
		return "custom"
	end
	DrawListPage(page, ctx, m, 0, status, tools)
	return "list"
end

----------------------------------------------------------------------------------------------------
-- Refresh
----------------------------------------------------------------------------------------------------

-- What the window shows now, for the specs: { section, page, state, layout }.
M.shown = {}

local function RefreshNow()
	if not (f and f:IsShown() and ns.db) then
		return
	end
	local layout = M.Layout()
	local m = layout.metrics
	local section, page = M.CurrentSection(), M.CurrentPage()
	for _, tab in ipairs(f.head.tabs) do
		local active = tab.key == section
		local c = active and C.text or C.text3
		tab.label:SetTextColor(c[1], c[2], c[3], 1)
		tab.bar:SetShown(active)
	end
	f.head.gear:SetOn(section == M.SETTINGS)
	f.head.dock:SetShown(M.CanDock())
	UpdateScanButton()
	M.shown = { section = section, page = page and page.key, layout = layout.key }
	if not page then
		HideBody()
		f.sub:Hide()
		f.foot:Hide()
		f.head.status:Hide()
		f.head.statusHit:Hide()
		return
	end
	local kind, status = UpdateStatus(page)
	f.statusKind = kind
	local hasSub = UpdateSubBar(section, page, m)
	local top = M.Chrome(m) + (hasSub and m.subBar or m.noSubBarTop)
	local ctx = M.Context(page)
	HideOtherSlots(page)
	local ok, res = pcall(DrawPage, page, ctx, m, top, status, hasSub)
	if not ok then
		M.ShowError(page, res)
		M.shown.state = "error"
	else
		M.shown.state = res
		if f.lastError then
			M.shown.state = "error"
		end
	end
	if M.WakeSkeletons then
		M.WakeSkeletons()
	end
end

-- Prices asked while the page draws are kept for this one refresh (ns.BeginRender, #451).
function M.Refresh()
	ns.BeginRender()
	local ok, err = pcall(RefreshNow)
	ns.EndRender()
	if not ok then
		error(err, 0)
	end
end

----------------------------------------------------------------------------------------------------
-- Layout
----------------------------------------------------------------------------------------------------

local function ApplyWindow(frame, m)
	frame:SetSize(m.width, m.height)
	frame:ClearAllPoints()
	local pos = M.UI().pos
	if type(pos) == "table" and pos[1] then
		frame:SetPoint(pos[1], UIParent, pos[2] or pos[1], pos[3] or 0, pos[4] or 0)
	else
		frame:SetPoint(m.point[1], UIParent, m.point[2], m.point[3], m.point[4])
	end
	frame.movable = true
	frame:SetMovable(true)
	-- Drag the bottom right corner to resize (#280): never smaller than the layout's own size, never
	-- bigger than the screen.
	local minW, minH, maxW, maxH = M.SizeBounds(m, M.UI().scale)
	frame:SetResizable(true)
	frame:SetResizeBounds(minW, minH, maxW, maxH)
	frame.sizable = true
	frame.grip:Show()
	frame.edge:Hide()
	frame.cwDockSide = nil -- docking again slides in (Docked.lua)
	frame.sheet:SetCut(m.cut)
	Style.HeaderArtSet(frame.head.art, false, m.header)
end

M.RegisterLayout("window", { label = L["Window"], docked = false, metrics = M.WINDOW_METRICS, Apply = ApplyWindow })

----------------------------------------------------------------------------------------------------
-- Resize (#280)
----------------------------------------------------------------------------------------------------

-- While a corner or an edge is dragged the pages are drawn again at most this often (and no oftener than
-- four times what the last redraw cost), and once when it is let go: never per pixel.
M.REFLOW_EVERY = 0.1

local sizing -- { kind = "window" | "edge", w, h, dirty, elapsed, cost } while a drag is on

local function Reflow()
	local layout = M.Layout()
	ArrangeHeader(layout.metrics)
	if layout.Arrange then
		layout.Arrange(f, layout.metrics)
	end
	M.Refresh()
end

-- Draws the pages at the size the drag has reached; save = remember it as the layout's size.
local function ReflowSizing(save)
	local s = sizing
	local t0 = debugprofilestop()
	M.SetSize(s.w, s.h, save)
	Reflow()
	s.cost = (debugprofilestop() - t0) / 1000
	s.elapsed, s.dirty = 0, false
end

function M.Sizing()
	return sizing ~= nil
end

-- The corner grip was pressed: the client sizes the frame, OnSizeChanged tells where it is.
function M.BeginSizing()
	if not (f and f.sizable and not sizing) then
		return false
	end
	sizing = { kind = "window", elapsed = 0, cost = 0 }
	f:StartSizing("BOTTOMRIGHT")
	return true
end

-- The docked sheet's inner edge was pressed: OnUpdate follows the cursor (the layout says how wide).
function M.BeginEdgeSizing()
	local layout = M.Layout()
	if not (f and layout.docked and layout.DragWidth and not sizing) then
		return false
	end
	sizing = { kind = "edge", elapsed = 0, cost = 0 }
	return true
end

-- The size the client reports while the corner is dragged.
function M.OnSized(w, h)
	if sizing and sizing.kind == "window" and w and h then
		sizing.w, sizing.h, sizing.dirty = w, h, true
	end
end

-- Called every frame by the frame's OnUpdate while a drag is on.
local function SizingStep(dt)
	local s = sizing
	s.elapsed = s.elapsed + (dt or 0)
	if s.kind == "edge" then
		local w = M.Layout().DragWidth(f, M.Layout().metrics)
		if w and w ~= s.w then
			s.w, s.dirty = w, true
			f:SetWidth(select(1, M.ClampSize(M.Layout().metrics, w, nil, M.UI().scale)))
		end
	end
	if s.dirty and s.elapsed >= math.max(M.REFLOW_EVERY, s.cost * 4) then
		ReflowSizing(false)
	end
end

-- The mouse was let go: the last size is kept for this layout, the pages drawn at it, the place saved.
function M.EndSizing()
	local s = sizing
	if not s then
		return false
	end
	if s.kind == "window" then
		f:StopMovingOrSizing()
	end
	if s.w then
		ReflowSizing(true)
		local layout = M.Layout()
		if s.kind == "window" then
			f:SetSize(layout.metrics.width, layout.metrics.height)
			local point, _, relativePoint, x, y = f:GetPoint(1)
			if point then
				M.UI().pos = { point, relativePoint, x, y } -- the client re-anchors a frame it sizes
			end
		else
			f:SetWidth(layout.metrics.width)
		end
	end
	sizing = nil
	return s.w ~= nil
end

-- Ctrl + mouse wheel over the title bar: the Scale setting, one step per notch.
local function WheelScale(delta)
	local Set = M.Settings
	if not (Set and Set.SetScale and IsControlKeyDown and IsControlKeyDown()) then
		return false
	end
	Set.SetScale((tonumber(M.UI().scale) or 1) + (delta or 0) * (Set.SCALE_STEP or 0.05))
	return true
end
M.WheelScale = WheelScale

local function BuildResizeHandles()
	f.grip = Style.ResizeGrip(f)
	f.grip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -2, 2)
	f.grip:SetFrameLevel(f:GetFrameLevel() + 50)
	f.grip:SetScript("OnMouseDown", function(_, button)
		if button == "LeftButton" then
			M.BeginSizing()
		end
	end)
	f.grip:SetScript("OnMouseUp", function()
		M.EndSizing()
	end)
	f.grip.cwTip = L["Drag to resize"]
	f.edge = Style.ResizeEdge(f, 10)
	f.edge.cwTip = L["Drag to resize"]
	f.edge:SetFrameLevel(f:GetFrameLevel() + 50)
	f.edge:SetScript("OnMouseDown", function(_, button)
		if button == "LeftButton" then
			M.BeginEdgeSizing()
		end
	end)
	f.edge:SetScript("OnMouseUp", function()
		M.EndSizing()
	end)
	f.edge:Hide()
	f:SetScript("OnSizeChanged", function(_, w, h)
		M.OnSized(w, h)
	end)
	f.head:EnableMouseWheel(true)
	f.head:SetScript("OnMouseWheel", function(_, delta)
		WheelScale(delta)
	end)
end

-- Puts the current layout on the frame (the dock button swaps in place, no reload).
function M.ApplyLayout()
	if not f then
		return
	end
	local layout = M.Layout()
	local m = layout.metrics
	f:SetScale(tonumber(M.UI().scale) or 1)
	Style.SnapRules()
	f.movable = false
	f:SetMovable(false)
	f.sizable = false
	f:SetResizable(false)
	M.ApplySize() -- the size this layout was dragged to (#280), clamped to the screen at this scale
	layout.Apply(f, m)
	ArrangeHeader(m)
	if layout.Arrange then
		layout.Arrange(f, m)
	end
	M.Refresh()
end

-- Close with Escape: the frame's name in UISpecialFrames while the setting is on.
function M.ApplyEscape()
	local listed
	for i = #UISpecialFrames, 1, -1 do
		if UISpecialFrames[i] == FRAME_NAME then
			if M.UI().escape and not listed then
				listed = true
			else
				table.remove(UISpecialFrames, i)
			end
		end
	end
	if M.UI().escape and not listed then
		table.insert(UISpecialFrames, FRAME_NAME)
	end
end

----------------------------------------------------------------------------------------------------
-- Building and opening
----------------------------------------------------------------------------------------------------

local function Build()
	f = CreateFrame("Frame", FRAME_NAME, UIParent)
	M.frame = f
	f.cwWindow = "main" -- sheets, cards and header planes under it follow db.settings.alpha.main (#162)
	f:SetFrameStrata("MEDIUM")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:EnableMouse(true)
	f.sheet = Style.Sheet(f, C.sheet, C.flap, 22, true)
	BuildHeader()
	BuildSubBar()
	BuildBody()
	BuildResizeHandles()
	f:SetScript("OnShow", function()
		local layout = M.Layout()
		if layout.OnShow then
			layout.OnShow(f, layout.metrics) -- docked: slides in from its edge
		end
		M.Refresh()
	end)
	local elapsed = 0
	f:SetScript("OnUpdate", ns.Timed("Main: window tick", function(_, dt)
		if sizing then
			SizingStep(dt)
		end
		elapsed = elapsed + (dt or 0)
		if elapsed < STATUS_POLL then
			return
		end
		elapsed = 0
		UpdateScanButton() -- the countdown and the waiting seconds tick here
		local page = M.CurrentPage()
		if not (page and page.prices) then
			return
		end
		local before = f.statusKind
		local kind = UpdateStatus(page)
		f.statusKind = kind
		if kind ~= before then
			M.Refresh() -- scan started or ended, prices went stale: the page follows
		end
	end))
	f:Hide()
	M.ApplyEscape()
	M.ApplyLayout()
end

function M.Frame()
	return f
end

-- Opens the window (on a page when given); the specs and the binding use these.
function M.Open(pageKey)
	if not ns.db then
		return false
	end
	if not f then
		Build()
	end
	if pageKey then
		M.ShowPage(pageKey)
	end
	if not f:IsShown() then
		f:Show()
	else
		M.Refresh()
	end
	return true
end

function M.Toggle()
	if f and f:IsShown() then
		f:Hide()
		return false
	end
	return M.Open()
end

-- Hooks other files call: the minimap button and the addon compartment (UI/MinimapButton.lua), and
-- the key binding.
ns.ToggleMainWindow = M.Toggle
ns.OpenMainWindow = M.Open

_G.BINDING_NAME_CRAFTWISE_MAIN = "Toggle CraftWise"
function CraftWise_MainToggle()
	M.Toggle()
end

ns.Listen("RECIPES_CHANGED", M.Refresh)
ns.Listen("PROFESSIONS_CHANGED", M.Refresh)
ns.Listen("PRICES_CHANGED", M.Refresh)
ns.Listen("AH_STATE_CHANGED", function()
	M.UpdateAHBar()
	M.Refresh()
end)
-- The own scan (#6): a failure says why in the chat (the click may have been minutes ago), a finished one
-- what it brought; the header follows each state.
ns.Listen("OWN_SCAN_CHANGED", function(state)
	local market = ns.Market
	local s = market and market.OwnScan and market.OwnScan()
	if state == "failed" and s then
		ns.Print(M.ScanFailText(s.error, s.detail))
	elseif state == "done" and s and s.last then
		ns.Print((L["Scan finished: %s rows, %s items priced."]):format(M.Thousands(s.last.rows),
			M.Thousands((s.last.items or 0) + (s.last.lastOnly or 0))))
	end
	M.UpdateAHBar()
	M.Refresh()
end)
