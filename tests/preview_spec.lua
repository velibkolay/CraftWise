-- UI preview (#441, tools/preview): the recording layer works out absolute rectangles the way the client does,
-- and the screens open through the addon's own code. No browser here: this is the layout half. Text widths
-- are the layer's fallback guess (the runner measures with the bundled fonts), so only sizes that do not depend
-- on text are checked to the pixel.
local Layer = dofile("tools/preview/layer.lua")
local Screens = dofile("tools/preview/screens.lua")
local Fixture = dofile("tools/preview/fixtures/sample.lua")

local function Load(opts)
	local ns, stub = LoadAddon({ data = true, layer = function(s) Layer.Install(s, { width = 1920, height = 1080 }) end })
	return ns, stub
end

local function rect(r)
	local x = Layer.RectOf(r)
	assert(x, "region has no rectangle")
	return x
end

-- Names for every item of the bundled recipes, as the fixture's real runs read them from itemnames.json.
local function Names(ns)
	local names = {}
	for _, r in pairs(ns.RecipeData) do
		if r.output and r.output.itemID then names[tostring(r.output.itemID)] = "Output " .. r.output.itemID end
		for _, rg in ipairs(r.reagents) do names[tostring(rg.itemID)] = "Reagent " .. rg.itemID end
	end
	return names
end

it("preview layer: every SetPoint form, SetAllPoints, size from two anchors, scale", function()
	Load()
	local a = CreateFrame("Frame", nil, UIParent)
	a:SetSize(200, 100)
	a:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
	local r = rect(a)
	eq(r.l, 860); eq(r.t, 490); eq(r.w, 200); eq(r.h, 100)
	-- offsets: x to the right, y up (screen y runs down)
	local b = CreateFrame("Frame", nil, a)
	b:SetSize(50, 20)
	b:SetPoint("TOPLEFT", a, "TOPLEFT", 10, -5)
	r = rect(b)
	eq(r.l, 870); eq(r.t, 495)
	-- other point on the other region: BOTTOMRIGHT of b to TOPRIGHT of a (growing out of the right edge)
	local c = CreateFrame("Frame", nil, a)
	c:SetSize(30, 30)
	c:SetPoint("BOTTOMLEFT", a, "TOPRIGHT", 4, 2)
	r = rect(c)
	eq(r.l, 1064); eq(r.t, 490 - 2 - 30)
	-- short forms: (point), (point, x, y), (point, rel, x, y)
	local d = CreateFrame("Frame", nil, a)
	d:SetSize(10, 10)
	d:SetPoint("TOPLEFT")
	eq(rect(d).l, 860); eq(rect(d).t, 490)
	d:ClearAllPoints()
	d:SetPoint("BOTTOMRIGHT", -3, 4)
	eq(rect(d).l, 1060 - 3 - 10); eq(rect(d).t, 590 - 4 - 10)
	-- two anchors give the size, SetAllPoints fills the parent
	local e = CreateFrame("Frame", nil, a)
	e:SetPoint("TOPLEFT", a, "TOPLEFT", 8, -8)
	e:SetPoint("BOTTOMRIGHT", a, "BOTTOMRIGHT", -8, 8)
	r = rect(e)
	eq(r.w, 184); eq(r.h, 84)
	local tex = e:CreateTexture()
	tex:SetAllPoints(e)
	r = rect(tex)
	eq(r.l, 868); eq(r.w, 184)
	eq(e:GetWidth(), 184, "GetWidth is the resolved size")
	-- a scaled frame: sizes and offsets are in its own units
	local s = CreateFrame("Frame", nil, UIParent)
	s:SetSize(100, 100)
	s:SetScale(2)
	s:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 10, -10)
	r = rect(s)
	eq(r.w, 200); eq(r.l, 20); eq(r.t, 20)
end)

it("preview layer: a later SetPoint of the same point replaces the earlier; a dependency loop is refused", function()
	Load()
	local a = CreateFrame("Frame", nil, UIParent)
	a:SetSize(10, 10)
	a:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 5, -5)
	a:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 50, -60)
	eq(rect(a).l, 50); eq(rect(a).t, 60)
	local b = CreateFrame("Frame", nil, UIParent)
	b:SetPoint("TOPLEFT", a, "BOTTOMLEFT", 0, 0)
	assert(not pcall(a.SetPoint, a, "TOPLEFT", b, "TOPLEFT", 0, 0), "anchoring a to what hangs on it must fail")
end)

it("preview layer: strata, level and creation order decide the draw order; hidden parents hide children", function()
	Load()
	local low = CreateFrame("Frame", nil, UIParent)
	low:SetFrameStrata("LOW")
	low:SetSize(10, 10)
	low:SetPoint("CENTER")
	local lowTex = low:CreateTexture()
	lowTex:SetColorTexture(1, 0, 0, 1)
	lowTex:SetAllPoints(low)
	local high = CreateFrame("Frame", nil, UIParent)
	high:SetFrameStrata("HIGH")
	high:SetSize(10, 10)
	high:SetPoint("CENTER")
	local highTex = high:CreateTexture()
	highTex:SetColorTexture(0, 1, 0, 1)
	highTex:SetAllPoints(high)
	-- created after, but in a lower strata: still drawn first
	local items = Layer.Scene().items
	eq(#items, 2)
	eq(items[1].fill[1], 1, "the LOW red square first"); eq(items[2].fill[2], 1, "the HIGH green square on top")
	-- layers inside a frame
	local f = CreateFrame("Frame", nil, UIParent)
	f:SetSize(20, 20)
	f:SetPoint("TOPLEFT")
	local over = f:CreateTexture(nil, "OVERLAY")
	over:SetColorTexture(0, 0, 1, 1)
	over:SetAllPoints(f)
	local back = f:CreateTexture(nil, "BACKGROUND")
	back:SetColorTexture(1, 1, 0, 1)
	back:SetAllPoints(f)
	local seen = {}
	for _, it in ipairs(Layer.Scene().items) do
		if it.x == 0 then seen[#seen + 1] = it.fill[3] end
	end
	eq(seen[1], 0, "BACKGROUND yellow first"); eq(seen[2], 1, "OVERLAY blue after")
	f:Hide()
	eq(#Layer.Scene().items, 2, "a hidden frame draws nothing")
end)

it("preview layer: a scroll frame clips its child and moves it by the scroll offset", function()
	Load()
	local sf = CreateFrame("ScrollFrame", nil, UIParent)
	sf:SetSize(100, 50)
	sf:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 100, -100)
	local child = CreateFrame("Frame", nil, sf)
	child:SetSize(100, 300)
	sf:SetScrollChild(child)
	local t = child:CreateTexture()
	t:SetColorTexture(1, 1, 1, 1)
	t:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -120)
	t:SetSize(100, 40)
	local r = rect(t)
	eq(r.t, 220, "scrolled to the top: 120 below the window's top")
	eq(#Layer.Scene().items, 0, "220..260 is below the window (100..150): clipped away")
	sf:SetVerticalScroll(100)
	r = rect(t)
	eq(r.t, 120, "the child moved up by the scroll")
	local items = Layer.Scene().items
	eq(#items, 1); eq(items[1].clip.h, 50); eq(items[1].clip.l, 100)
end)

it("preview layer: font strings wrap at their width, justify, truncate with ... and report their size", function()
	Load()
	local f = CreateFrame("Frame", nil, UIParent)
	f:SetSize(300, 200)
	f:SetPoint("TOPLEFT")
	local fs = f:CreateFontString(nil, "OVERLAY")
	local font = CreateFont("PreviewSpecFont")
	font:SetFont("Interface\\AddOns\\CraftWise\\Media\\Fonts\\AtkinsonHyperlegibleNext-Regular.ttf", 10, "")
	fs:SetFontObject(font)
	fs:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
	fs:SetWidth(100)
	fs:SetText("one two three four five six seven eight nine ten eleven twelve")
	local lay = Layer.TextLayout(fs)
	assert(#lay.lines > 1, "wrapped at 100 units")
	for _, ln in ipairs(lay.lines) do assert(ln.w <= 100.5, "no line wider than the width") end
	eq(fs:GetStringHeight(), #lay.lines * lay.lh)
	eq(rect(fs).h, #lay.lines * lay.lh, "no height set: the lines decide")
	fs:SetWordWrap(false)
	local one = Layer.TextLayout(fs)
	eq(#one.lines, 1); eq(one.truncated, true)
	assert(one.lines[1].segs[#one.lines[1].segs].text == "...", "cut text ends in ...")
	fs:SetWordWrap(true)
	-- colour codes and line breaks
	fs:SetWidth(0)
	fs:SetText("|cffFF0000red|r plain|nsecond")
	lay = Layer.TextLayout(fs)
	eq(#lay.lines, 2); eq(lay.lines[1].segs[1].color[1], 1); eq(lay.lines[1].segs[1].text, "red")
	-- no width: the text's own width, anchored at its point
	eq(rect(fs).w, lay.w)
end)

it("preview: the main window opens through the addon's code; its frame and list land where the layout says", function()
	local ns, stub = Load()
	local ctx = { ns = ns, stub = stub, Layer = Layer, opts = {}, itemNames = Names(ns) }
	ctx.fixture = Fixture(ctx)
	Screens.make.run(ctx)
	local M = ns.Main
	local f = M.Frame()
	local r = rect(f)
	eq(r.w, 880); eq(r.h, 600)
	eq(r.l, (1920 - 880) / 2, "CENTER, 0 / 40: centred across"); eq(r.t, (1080 - 600) / 2 - 40, "40 units up")
	-- the list's rows sit inside the list's box, the scroll box clips the rest
	local list = M.ListOf("craft")
	local box = rect(list.box)
	assert(box.h > 0 and box.w > 0, "the list box has a size")
	local rows = list.box.frames
	assert(#rows >= 10, "the sample's recipes are rows")
	local first = rect(rows[1])
	eq(first.l, box.l); eq(first.w, box.w)
	assert(first.t >= box.t - 0.01 and first.t < box.t + box.h, "the first row starts in the box")
	local scene = Layer.Scene()
	assert(scene.bounds and scene.bounds.w > 800, "the window is in the scene")
	eq(scene.bounds.l, r.l, "the window's left edge is the leftmost thing drawn")
end)

it("preview: the other screens open without errors and draw something", function()
	local ns, stub = Load()
	local ctx = { ns = ns, stub = stub, Layer = Layer, opts = {}, itemNames = Names(ns) }
	ctx.fixture = Fixture(ctx)
	for _, key in ipairs({ "make", "level", "bags", "auctions", "settings", "tooltip", "sale" }) do
		Screens[key].run(ctx)
		local scene = Layer.Scene()
		assert(#scene.items > 10, key .. " drew only " .. #scene.items .. " items")
	end
	local json = Layer.ToJSON(Layer.Scene())
	assert(json:sub(1, 1) == "{" and json:find('"items":%['), "the scene is JSON")
end)
