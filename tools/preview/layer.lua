-- UI preview layer (#441): sits on top of tests/wowstub.lua, records what CraftWise's frames need to be drawn
-- (sizes, every SetPoint form, strata and level, textures, font strings, scroll state, tooltips) and works out
-- every region's absolute rectangle the way the client does. Nothing here is loaded in the game; nothing under
-- CraftWise/ changes. Pure Lua 5.1: tests run it without a browser.
--
--   Layer.Install(stub, opts)   after require("wowstub"), before the addon loads
--   Layer.Scene()               the visible regions in draw order, as plain data (Layer.ToJSON for a file)
--
-- opts: width, height (UIParent, default 1920 x 1080), measure(fontPath, size, text) -> pixels and
-- metrics(fontPath, size) -> ascent, descent (the runner gives Pillow's, which read the bundled fonts; the
-- fallback is a rough guess and says so in the scene's notes).
local Layer = {}

local STRATA = { BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6, FULLSCREEN_DIALOG = 7, TOOLTIP = 8 }
local DRAW = { BACKGROUND = 1, BORDER = 2, ARTWORK = 3, OVERLAY = 4, HIGHLIGHT = 5 }
Layer.STRATA, Layer.DRAW = STRATA, DRAW

local S -- the stub
local meta
local frames, regions -- creation order
local version, cache = 0, {}
local measureFn, metricsFn
local W, H = 1920, 1080
local seq = 0
local MEDIA = "interface\\addons\\craftwise\\media\\"
Layer.notes = {}

local function touch()
	version = version + 1
	cache = {}
end

local function note(s)
	Layer.notes[s] = true
end

----------------------------------------------------------------------------------------------------
-- Text: tokens, colours, wrapping
----------------------------------------------------------------------------------------------------

local function hexColor(h)
	return { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255 }
end

local fallbackWarned
local widthCache = {}
local function Measure(font, size, text)
	if text == "" then
		return 0
	end
	local key = font .. "|" .. size .. "|" .. text
	local w = widthCache[key]
	if not w then
		if measureFn then
			w = measureFn(font, size, text)
		else
			if not fallbackWarned then
				fallbackWarned = true
				note("text widths are guessed (no font measuring in this run)")
			end
			w = #text * size * 0.52
		end
		widthCache[key] = w
	end
	return w
end

local function Metrics(font, size)
	if metricsFn then
		local a, d = metricsFn(font, size)
		return a, d
	end
	return size * 0.95, size * 0.25
end

-- Tokens of a string: { kind = "word" | "space" | "nl" | "tex", text, color, w, ... }. Colour escapes
-- (|cAARRGGBB ... |r), links (|H...|h[text]|h keeps the text), |n, || and inline textures (|Tfile:h:w:...|t).
local function Tokens(text, font, size, base)
	local out, color, i, n = {}, base, 1, #text
	local buf = {}
	local function flush()
		if #buf > 0 then
			local s = table.concat(buf)
			buf = {}
			for space, word in s:gmatch("(%s*)(%S*)") do
				if space ~= "" then
					out[#out + 1] = { kind = "space", text = space, color = color }
				end
				if word ~= "" then
					out[#out + 1] = { kind = "word", text = word, color = color }
				end
			end
		end
	end
	while i <= n do
		local c = text:sub(i, i)
		if c == "|" then
			local nx = text:sub(i + 1, i + 1)
			if nx == "c" and text:sub(i + 2, i + 9):match("^%x%x%x%x%x%x%x%x$") then
				flush()
				color = hexColor(text:sub(i + 4, i + 9))
				i = i + 10
			elseif nx == "r" then
				flush()
				color = base
				i = i + 2
			elseif nx == "n" then
				flush()
				out[#out + 1] = { kind = "nl" }
				i = i + 2
			elseif nx == "|" then
				buf[#buf + 1] = "|"
				i = i + 2
			elseif nx == "H" then
				local e = text:find("|h", i + 2, true)
				i = e and (e + 2) or (i + 2)
			elseif nx == "h" then
				i = i + 2
			elseif nx == "T" or nx == "A" then
				local e = text:find("|t", i + 2, true) or text:find("|a", i + 2, true)
				if e then
					flush()
					local spec = text:sub(i + 2, e - 1)
					local file, h, w, rest = spec:match("^([^:]*):?(%-?%d*):?(%-?%d*):?(.*)$")
					local hh = tonumber(h) or 0
					if hh == 0 then
						hh = size
					end
					local ww = tonumber(w)
					if not ww or ww == 0 then
						ww = hh
					end
					-- |T file:height:width:xoff:yoff:texW:texH:l:r:t:b:r:g:b |t
					local f = {}
					for v in (rest or ""):gmatch("[^:]+") do
						f[#f + 1] = tonumber(v)
					end
					local tint
					if #f >= 11 then
						tint = { f[9] / 255, f[10] / 255, f[11] / 255 }
					end
					out[#out + 1] = { kind = "tex", file = file, w = ww, h = hh, color = color, tint = tint,
						crop = (#f >= 7) and { f[3], f[4], f[5], f[6], f[1], f[2] } or nil }
					i = e + 2
				else
					buf[#buf + 1] = c
					i = i + 1
				end
			else
				buf[#buf + 1] = c
				i = i + 1
			end
		else
			buf[#buf + 1] = c
			i = i + 1
		end
	end
	flush()
	for _, t in ipairs(out) do
		if t.kind == "word" or t.kind == "space" then
			t.w = Measure(font, size, t.text)
		end
	end
	return out
end

-- Lays tokens out in lines no wider than `limit` (nil: no limit). Returns lines = { { segs, w }, ... }.
local function Wrap(tokens, limit, wrap)
	local lines, cur, curW = {}, {}, 0
	local function push()
		-- trailing spaces do not count
		while #cur > 0 and cur[#cur].kind == "space" do
			curW = curW - cur[#cur].w
			cur[#cur] = nil
		end
		lines[#lines + 1] = { segs = cur, w = curW }
		cur, curW = {}, 0
	end
	local i = 1
	while i <= #tokens do
		local t = tokens[i]
		if t.kind == "nl" then
			push()
		elseif t.kind == "space" then
			if #cur > 0 then
				cur[#cur + 1] = t
				curW = curW + t.w
			end
		else
			local w = t.w
			if limit and wrap and #cur > 0 and curW + w > limit + 0.01 then
				push()
			end
			cur[#cur + 1] = t
			curW = curW + w
		end
		i = i + 1
	end
	if #cur > 0 or #lines == 0 then
		push()
	end
	return lines
end

----------------------------------------------------------------------------------------------------
-- Recording: wrap the stub's frame methods
----------------------------------------------------------------------------------------------------

local function newWidget()
	return setmetatable({ events = {}, scripts = {} }, meta)
end

local function strataOf(f)
	local g = 0
	while f and g < 64 do
		if f.strata then
			return f.strata
		end
		f = f.parent
		g = g + 1
	end
	return "MEDIUM"
end

local function levelOf(f)
	if f.level then
		return f.level
	end
	if f == _G.UIParent or not f.parent then
		return f == _G.UIParent and 0 or 1
	end
	return levelOf(f.parent) + 1
end

local function ownerFrame(r)
	local f = r
	local g = 0
	while f and not f.isFrame and g < 8 do
		f = f.parent
		g = g + 1
	end
	return f
end

local function scaleOf(f)
	local s, g = 1, 0
	local owner = ownerFrame(f)
	while owner and g < 64 do
		s = s * (owner.scale or 1)
		owner = owner.parent and ownerFrame(owner.parent) or nil
		g = g + 1
	end
	return s
end

local function fontOf(r)
	local spec = r.fontSpec
	if not spec and r.fontObject then
		spec = r.fontObject.fontSpec or r.fontObject.font
	end
	if spec then
		return spec[1] or "", tonumber(spec[2]) or 12, spec[3] or ""
	end
	note("a font string without a font object was drawn in the stand-in font")
	return "Fonts\\FRIZQT__.TTF", 12, ""
end

local function textColorOf(r)
	local c = r.textColor
	if not c and r.fontObject and r.fontObject.textColor then
		c = r.fontObject.textColor
	end
	c = c or { 1, 1, 1, 1 }
	return { c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1 }
end

function Layer.Install(stub, opts)
	opts = opts or {}
	S = stub
	W, H = opts.width or 1920, opts.height or 1080
	measureFn, metricsFn = opts.measure, opts.metrics
	version, cache, widthCache, seq = 0, {}, {}, 0
	frames, regions = {}, {}
	Layer.notes = {}
	fallbackWarned = nil
	Layer.opts = opts

	local probe = CreateFrame("Frame")
	meta = getmetatable(probe)
	table.remove(S.frames) -- the probe is not part of the scene
	local M = meta
	local orig = {}
	for _, k in ipairs({ "SetPoint", "ClearAllPoints", "SetAllPoints", "SetSize", "SetWidth", "SetHeight", "SetText",
		"SetFont", "SetFontObject", "SetTexture", "SetColorTexture", "Show", "Hide", "SetAlpha", "SetVertexColor" }) do
		orig[k] = M[k]
	end

	local function mark(self, region)
		seq = seq + 1
		self.seq = seq
		return self
	end

	-- Frames
	-- Client API the stub leaves out and the frames ask for: an icon file ID (drawn as a stand-in square).
	-- opts.iconIDs: item ID -> icon file ID from a verified table (the runner reads wago's Item table); an item
	-- it does not know gets the question mark's file ID, which draws as the plain box.
	local iconIDs = opts.iconIDs or {}
	C_Item.GetItemIconByID = function(id) return iconIDs[id] or 134400 end
	local origCreate = CreateFrame
	function CreateFrame(frameType, name, parent, template, id)
		local f = origCreate(frameType, name, parent, template)
		mark(f)
		f.isFrame = true
		if type(parent) == "string" then
			f.parent = _G[parent]
		end
		if id then
			f.id = id
		end
		frames[#frames + 1] = f
		return f
	end
	UIParent.isFrame = true
	UIParent.seq = 0
	UIParent.width, UIParent.height = W, H
	UIParent.strata = "MEDIUM"
	UIParent.level = 0
	UIParent.points = nil

	function M.CreateTexture(self, name, layer, template, sublevel)
		local t = mark(newWidget())
		t.isTexture, t.parent, t.layer, t.sublevel = true, self, layer or "ARTWORK", sublevel or 0
		if name then
			_G[name] = t
		end
		regions[#regions + 1] = t
		return t
	end
	function M.CreateFontString(self, name, layer, template)
		local t = mark(newWidget())
		t.isFontString, t.parent, t.layer, t.sublevel = true, self, layer or "OVERLAY", 0
		t.justifyH, t.justifyV, t.wordWrap = "CENTER", "MIDDLE", true
		if name then
			_G[name] = t
		end
		regions[#regions + 1] = t
		return t
	end
	function M.CreateLine(self, name, layer)
		local t = mark(newWidget())
		t.isLine, t.parent, t.layer, t.sublevel = true, self, layer or "ARTWORK", 0
		regions[#regions + 1] = t
		return t
	end
	function M.CreateMaskTexture(self)
		local t = newWidget()
		t.isMask, t.parent = true, self
		return t
	end

	-- A plain setter that stores one field and invalidates.
	local function setter(name, field)
		M[name] = function(self, v)
			self[field] = v
			touch()
		end
	end
	setter("SetFrameStrata", "strata")
	setter("SetFrameLevel", "level")
	setter("SetScale", "scale")
	setter("SetJustifyH", "justifyH")
	setter("SetJustifyV", "justifyV")
	setter("SetWordWrap", "wordWrap")
	setter("SetMaxLines", "maxLines")
	setter("SetClipsChildren", "clips")
	setter("SetHorizontalScroll", "hscroll")
	setter("SetVerticalScroll", "vscroll")
	setter("SetSpacing", "spacing")
	setter("SetBlendMode", "blendMode")
	setter("SetRotation", "rotation")
	setter("SetAtlas", "atlas")
	setter("SetHorizTile", "tileH")
	-- Sliders: the thumb texture rides the value
	function M.SetMinMaxValues(self, lo, hi)
		self.minV, self.maxV = lo, hi
		touch()
	end
	function M.GetMinMaxValues(self)
		return self.minV or 0, self.maxV or 1
	end
	function M.SetValue(self, v)
		self.value = v
		touch()
	end
	function M.GetValue(self)
		return self.value or self.minV or 0
	end
	function M.SetThumbTexture(self, tex)
		self.thumb = tex
		if type(tex) == "table" then
			tex.thumbOf = self
		end
		touch()
	end
	function M.SetParent(self, p)
		self.parent = p
		touch()
	end
	function M.GetFrameStrata(self)
		return strataOf(self)
	end
	function M.GetFrameLevel(self)
		return levelOf(self)
	end
	function M.GetScale(self)
		return self.scale or 1
	end
	function M.GetEffectiveScale(self)
		return scaleOf(self)
	end
	function M.GetVerticalScroll(self)
		return self.vscroll or 0
	end
	function M.GetHorizontalScroll(self)
		return self.hscroll or 0
	end
	function M.SetScrollChild(self, child)
		self.scrollChild = child
		if child then
			child.scrollParent = self
			child.parent = self
		end
		touch()
	end
	function M.GetScrollChild(self)
		return self.scrollChild
	end
	function M.GetVerticalScrollRange(self)
		local sc = self.scrollChild
		local r = sc and Layer.Rect(sc)
		local me = Layer.Rect(self)
		if r and me then
			return math.max(0, (r.h - me.h) / scaleOf(self))
		end
		return 0
	end
	function M.GetHorizontalScrollRange()
		return 0
	end
	M.UpdateScrollChildRect = function() end

	-- Anchors (the stub keeps the raw argument lists; sizes and the SetAllPoints forms are recorded)
	function M.SetPoint(self, ...)
		orig.SetPoint(self, ...)
		touch()
	end
	function M.ClearAllPoints(self)
		orig.ClearAllPoints(self)
		touch()
	end
	function M.SetAllPoints(self, rel)
		orig.SetAllPoints(self, rel == nil and self.parent or rel)
		touch()
	end
	function M.SetSize(self, w, h)
		orig.SetSize(self, w, h)
		touch()
	end
	function M.SetWidth(self, w)
		orig.SetWidth(self, w)
		touch()
	end
	function M.SetHeight(self, h)
		orig.SetHeight(self, h)
		touch()
	end
	function M.SetStartPoint(self, point, rel, x, y)
		self.startPoint = { point, rel, x or 0, y or 0 }
		touch()
	end
	function M.SetEndPoint(self, point, rel, x, y)
		self.endPoint = { point, rel, x or 0, y or 0 }
		touch()
	end
	function M.SetThickness(self, n)
		self.thickness = n
	end

	-- Textures
	function M.SetTexture(self, t, ...)
		self.texture = t
		self.colorTexture = nil
		self.atlas = nil
		touch()
	end
	function M.SetColorTexture(self, r, g, b, a)
		self.colorTexture = { r, g, b, a or 1 }
		self.texture = nil
		touch()
	end
	function M.SetTexCoord(self, ...)
		local a = { ... }
		if #a == 4 then
			a = { a[1], a[3], a[2], a[3], a[1], a[4], a[2], a[4] } -- ULx ULy ... from l r t b
			local l, r, t, b = ...
			a = { l, t, l, b, r, t, r, b }
		end
		self.texCoord = a
	end
	local function colorOf(c, ...)
		if type(c) == "table" then
			return { c.r or c[1] or 1, c.g or c[2] or 1, c.b or c[3] or 1, c.a or c[4] or 1 }
		end
		return nil
	end
	function M.SetGradient(self, orientation, minColor, maxColor)
		self.gradient = { orientation = orientation, colorOf(minColor), colorOf(maxColor) }
	end
	function M.SetGradientAlpha(self, orientation, r1, g1, b1, a1, r2, g2, b2, a2)
		self.gradient = { orientation = orientation, { r1, g1, b1, a1 }, { r2, g2, b2, a2 } }
	end
	function M.SetMask(self, m)
		self.mask = m
	end

	-- Text
	function M.SetText(self, t)
		self.text = t
		if self.isFrame then
			self.cwText = t -- a frame's own text (button, edit box): `text` may be a field of the addon's own
		end
		touch()
	end
	function M.SetFormattedText(self, fmt, ...)
		self.text = tostring(fmt):format(...)
		touch()
	end
	function M.SetFont(self, path, size, flags)
		self.font = { path, size, flags }
		self.fontSpec = { path, size, flags }
		self.fontObject = nil
		touch()
	end
	function M.SetFontObject(self, obj)
		self.fontObject = obj
		self.fontSpec = nil
		touch()
	end
	function M.GetFont(self)
		local p, s, f = fontOf(self)
		return p, s, f
	end
	function M.SetTextColor(self, r, g, b, a)
		self.textColor = { r, g, b, a }
	end
	function M.SetTextInsets(self, l, r, t, b)
		self.insets = { l or 0, r or 0, t or 0, b or 0 }
	end
	function M.SetShadowColor(self, ...) self.shadow = { ... } end

	function M.Show(self)
		orig.Show(self)
		touch()
	end
	function M.Hide(self)
		orig.Hide(self)
		touch()
	end

	-- Sizes, as the client reports them once the layout is resolved.
	function M.GetWidth(self)
		local r = Layer.Rect(self)
		if r then
			return r.w / scaleOf(self)
		end
		return self.width or 0
	end
	function M.GetHeight(self)
		local r = Layer.Rect(self)
		if r then
			return r.h / scaleOf(self)
		end
		return self.height or 0
	end
	function M.GetSize(self)
		return M.GetWidth(self), M.GetHeight(self)
	end
	function M.GetLeft(self)
		local r = Layer.Rect(self)
		return r and r.l / scaleOf(self) or nil
	end
	function M.GetRight(self)
		local r = Layer.Rect(self)
		return r and (r.l + r.w) / scaleOf(self) or nil
	end
	function M.GetTop(self)
		local r = Layer.Rect(self)
		return r and (H - r.t) / scaleOf(self) or nil
	end
	function M.GetBottom(self)
		local r = Layer.Rect(self)
		return r and (H - r.t - r.h) / scaleOf(self) or nil
	end
	function M.GetCenter(self)
		local r = Layer.Rect(self)
		if not r then
			return nil
		end
		local s = scaleOf(self)
		return (r.l + r.w / 2) / s, (H - r.t - r.h / 2) / s
	end
	function M.GetRect(self)
		local r = Layer.Rect(self)
		if not r then
			return nil
		end
		local s = scaleOf(self)
		return r.l / s, (H - r.t - r.h) / s, r.w / s, r.h / s
	end

	-- Text metrics. GetStringWidth is the widest laid out line; GetUnboundedStringWidth ignores the width.
	function M.GetStringWidth(self)
		local lay = Layer.TextLayout(self)
		return lay and lay.w or 0
	end
	function M.GetUnboundedStringWidth(self)
		local lay = Layer.TextLayout(self, true)
		return lay and lay.w or 0
	end
	function M.GetStringHeight(self)
		local lay = Layer.TextLayout(self)
		return lay and lay.h or 0
	end
	function M.GetNumLines(self)
		local lay = Layer.TextLayout(self)
		return lay and #lay.lines or 0
	end
	function M.GetWrappedWidth(self)
		return M.GetStringWidth(self)
	end
	function M.IsTruncated(self)
		local lay = Layer.TextLayout(self)
		return lay and lay.truncated or false
	end

	-- The Blizzard tooltip: records its lines; Layer.DrawTooltip puts it in the scene.
	local tip = newWidget()
	tip.isTooltip, tip.lines = true, {}
	function tip.ClearLines(self) self.lines = {} end
	function tip.SetOwner(self, owner, anchor, x, y)
		self.lines = {}
		self.owner, self.anchor, self.ox, self.oy = owner, anchor, x or 0, y or 0
	end
	function tip.GetOwner(self) return self.owner end
	function tip.AddLine(self, text, r, g, b, wrap)
		self.lines[#self.lines + 1] = { left = text, color = { r or 1, g or 0.82, b or 0, 1 }, wrap = wrap }
	end
	function tip.AddDoubleLine(self, l, rr, lr, lg, lb, r2, g2, b2)
		self.lines[#self.lines + 1] = { left = l, right = rr, color = { lr or 1, lg or 0.82, lb or 0, 1 },
			rcolor = { r2 or 1, g2 or 0.82, b2 or 0, 1 } }
	end
	function tip.SetText(self, text, r, g, b)
		self.lines = { { left = text, color = { r or 1, g or 1, b or 1, 1 } } }
	end
	function tip.SetItemByID(self, id)
		local item = S.items[id]
		local q = item and item.quality or 1
		local qc = ({ [0] = { 0.62, 0.62, 0.62 }, { 1, 1, 1 }, { 0.12, 0.84, 0.18 }, { 0, 0.44, 0.87 }, { 0.64, 0.21, 0.93 } })[q] or { 1, 1, 1 }
		self.lines = { { left = item and item.name or ("item " .. tostring(id)), color = { qc[1], qc[2], qc[3], 1 } } }
		if item and item.sellPrice then
			local c = item.sellPrice
			local g, sv, cp = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
			local function coin(n, kind) return ("%d|TInterface\\MoneyFrame\\UI-%sIcon:0:0:2:0|t"):format(n, kind) end
			local parts = {}
			if g > 0 then parts[#parts + 1] = coin(g, "Gold") end
			if sv > 0 or g > 0 and cp > 0 then parts[#parts + 1] = coin(sv, "Silver") end
			if cp > 0 or #parts == 0 then parts[#parts + 1] = coin(cp, "Copper") end
			self.lines[#self.lines + 1] = { left = "Sell Price: " .. table.concat(parts, " "), color = { 1, 1, 1, 1 } }
		end
	end
	function tip.Show(self) self.shown = true end
	function tip.Hide(self) self.shown = false end
	function tip.IsShown(self) return self.shown == true end
	function tip.NumLines(self) return #self.lines end
	function tip.SetPadding() end
	function tip.GetName() return "GameTooltip" end
	rawset(_G, "GameTooltip", tip)
	Layer.tooltip = tip

	touch()
end

----------------------------------------------------------------------------------------------------
-- Layout
----------------------------------------------------------------------------------------------------

local function relOf(r, rel)
	if type(rel) == "string" then
		rel = _G[rel]
	end
	if rel == nil or rel == true then
		rel = r.parent
		if r.scrollParent then
			rel = r.scrollParent
		end
	end
	return rel or _G.UIParent
end

-- Points of a region, the last SetPoint of each point name winning (as the client does).
local function PointList(r)
	local out, byName = {}, {}
	for _, p in ipairs(r.points or {}) do
		local point, rel, relPoint, x, y = p[1], p[2], p[3], p[4], p[5]
		-- SetPoint(point), (point, x, y), (point, rel, x, y)? the client takes: point [, rel [, relPoint]] [, x, y]
		if type(rel) == "number" then
			relPoint, x, y, rel = point, rel, relPoint, nil
		elseif type(relPoint) == "number" then
			x, y, relPoint = relPoint, x, nil
		end
		local entry = { point = point, rel = rel, relPoint = relPoint or point, x = tonumber(x) or 0, y = tonumber(y) or 0 }
		if byName[point] then
			out[byName[point]] = entry
		else
			out[#out + 1] = entry
			byName[point] = #out
		end
	end
	return out
end

local function anchorX(point)
	if point:find("LEFT") then return "lo" elseif point:find("RIGHT") then return "hi" end
	return "mid"
end
local function anchorY(point)
	if point:find("TOP") then return "lo" elseif point:find("BOTTOM") then return "hi" end
	return "mid"
end
local function fracX(point) local k = anchorX(point) return k == "lo" and 0 or k == "hi" and 1 or 0.5 end
local function fracY(point) local k = anchorY(point) return k == "lo" and 0 or k == "hi" and 1 or 0.5 end

local Rect

-- Text of a font string laid out at a wrap width: { lines, lh, w, h, truncated, font, size }.
local textCache = {}
local textVersion = -1
function Layer.TextLayout(r, unbounded)
	if textVersion ~= version then
		textCache, textVersion = {}, version
	end
	local key = r
	local c = textCache[key]
	if c and not unbounded and c.limitKnown then
		return c
	end
	local font, size, flags = fontOf(r)
	local base = textColorOf(r)
	local text = r.text
	if text == nil or text == "" then
		return { lines = {}, lh = 0, w = 0, h = 0 }
	end
	text = tostring(text)
	local asc, desc = Metrics(font, size)
	local lh = math.floor(asc + desc + 0.5) + (r.spacing or 0)
	local tokens = Tokens(text, font, size, base)
	-- the width the text may use: an explicit width or two horizontal anchors
	local limit
	if not unbounded then
		limit = Layer.WidthConstraint(r)
	end
	local lines = Wrap(tokens, limit, r.wordWrap ~= false)
	local w = 0
	for _, ln in ipairs(lines) do
		w = math.max(w, ln.w)
	end
	local truncated
	local maxLines = r.maxLines
	if r.wordWrap == false then
		maxLines = 1
	end
	if maxLines and maxLines > 0 and #lines > maxLines then
		while #lines > maxLines do
			table.remove(lines)
		end
		truncated = true
	end
	if limit and not unbounded then
		for _, ln in ipairs(lines) do
			if ln.w > limit + 0.5 then
				-- the client cuts the line and ends it with "..."
				local dots = Measure(font, size, "...")
				local room = limit - dots
				local used, kept = 0, {}
				for _, seg in ipairs(ln.segs) do
					if seg.kind == "tex" or used + seg.w <= room then
						kept[#kept + 1] = seg
						used = used + seg.w
					elseif seg.kind == "word" then
						local t = seg.text
						while #t > 0 and used + Measure(font, size, t) > room do
							-- drop the last whole UTF-8 character (a "·" is two bytes: cutting one leaves invalid text)
							local cut = #t
							while cut > 1 and t:byte(cut) >= 128 and t:byte(cut) < 192 do cut = cut - 1 end
							t = t:sub(1, cut - 1)
						end
						if #t > 0 then
							kept[#kept + 1] = { kind = "word", text = t, color = seg.color, w = Measure(font, size, t) }
							used = used + Measure(font, size, t)
						end
						break
					else
						break
					end
				end
				kept[#kept + 1] = { kind = "word", text = "...", color = ln.segs[#ln.segs].color, w = dots }
				ln.segs, ln.w = kept, used + dots
				truncated = true
			end
		end
		w = 0
		for _, ln in ipairs(lines) do
			w = math.max(w, ln.w)
		end
	end
	local lay = { lines = lines, lh = lh, w = w, h = #lines * lh, truncated = truncated, font = font, size = size,
		flags = flags, limitKnown = true }
	if not unbounded then
		textCache[key] = lay
	end
	return lay
end

-- Horizontal size a font string's anchors or SetWidth fix, in screen units; nil when neither does.
function Layer.WidthConstraint(r)
	local s = scaleOf(r)
	local pts = PointList(r)
	local lo, hi
	for _, p in ipairs(pts) do
		local rel = relOf(r, p.rel)
		local rr = rel and Rect(rel)
		if rr then
			local x = rr.l + fracX(p.relPoint) * rr.w + p.x * s
			local k = anchorX(p.point)
			if k == "lo" then lo = x elseif k == "hi" then hi = x end
		end
	end
	if lo and hi then
		return (hi - lo) / s
	end
	if r.width and r.width > 0 then
		return r.width
	end
	return nil
end

local computing = {}
local function compute(r)
	local s = scaleOf(r)
	if r == _G.UIParent then
		return { l = 0, t = 0, w = W, h = H }
	end
	-- a scroll child sits at its scroll frame's top left, moved by the scroll offsets
	if r.scrollParent then
		local sp = Rect(r.scrollParent)
		if not sp then
			return nil
		end
		local w = r.width or 0
		if w == 0 then
			w = sp.w / s
		end
		return { l = sp.l - (r.scrollParent.hscroll or 0) * s, t = sp.t - (r.scrollParent.vscroll or 0) * s, w = w * s,
			h = (r.height or 0) * s }
	end
	if r.thumbOf then
		local sl = Rect(r.thumbOf)
		if not sl then
			return nil
		end
		local lo, hi = r.thumbOf.minV or 0, r.thumbOf.maxV or 1
		local frac = hi > lo and math.min(1, math.max(0, ((r.thumbOf.value or lo) - lo) / (hi - lo))) or 0
		local tw, th = (r.width or 0) * s, (r.height or 0) * s
		return { l = sl.l + frac * (sl.w - tw), t = sl.t + (sl.h - th) / 2, w = tw, h = th }
	end
	-- the rows of a ScrollBox: stacked from its top, each as high as its extent
	local box = r.parent
	if box and box.frames and r.cwType and not (r.points and #r.points > 0) then
		local br = Rect(box)
		if not br then
			return nil
		end
		local y = 0
		for _, fr in ipairs(box.frames) do
			local h = fr.extent or fr.height or 0
			if fr == r then
				return { l = br.l, t = br.t + y * s, w = br.w, h = h * s }
			end
			y = y + h
		end
		return nil
	end
	local pts = PointList(r)
	if #pts == 0 then
		return nil
	end
	local loX, hiX, midX, loY, hiY, midY
	for _, p in ipairs(pts) do
		local rel = relOf(r, p.rel)
		local rr = rel and Rect(rel)
		if not rr then
			return nil
		end
		local x = rr.l + fracX(p.relPoint) * rr.w + p.x * s
		local y = rr.t + fracY(p.relPoint) * rr.h - p.y * s
		local kx, ky = anchorX(p.point), anchorY(p.point)
		if kx == "lo" then loX = x elseif kx == "hi" then hiX = x else midX = x end
		if ky == "lo" then loY = y elseif ky == "hi" then hiY = y else midY = y end
	end
	local w, h
	if loX and hiX then
		w = hiX - loX
	elseif r.width and r.width > 0 then
		w = r.width * s
	end
	local lay
	if r.isFontString then
		if not w then
			lay = Layer.TextLayout(r, true)
			w = lay.w * s
		end
	end
	if loY and hiY then
		h = hiY - loY
	elseif r.height and r.height > 0 then
		h = r.height * s
	end
	if not h then
		if r.isFontString then
			lay = Layer.TextLayout(r)
			h = lay.h * s
		else
			h = 0
		end
	end
	w = w or 0
	local l = loX or (hiX and hiX - w) or (midX and midX - w / 2) or 0
	local t = loY or (hiY and hiY - h) or (midY and midY - h / 2) or 0
	return { l = l, t = t, w = w, h = h }
end

function Rect(r)
	if not r then
		return nil
	end
	local c = cache[r]
	if c ~= nil then
		return c or nil
	end
	if computing[r] then
		return nil
	end
	computing[r] = true
	local ok, res = pcall(compute, r)
	computing[r] = nil
	if not ok then
		error(res, 0)
	end
	cache[r] = res or false
	return res
end
Layer.Rect = Rect

----------------------------------------------------------------------------------------------------
-- The scene
----------------------------------------------------------------------------------------------------

local function visible(r)
	local f, g = r, 0
	while f and g < 64 do
		if f.shown == false then
			return false
		end
		if f == _G.UIParent then
			return true
		end
		f = f.parent
		g = g + 1
	end
	return false -- no path to UIParent
end

local function alphaOf(r)
	local a, f, g = 1, r, 0
	while f and g < 64 do
		a = a * (f.alpha or 1)
		f = f.parent
		g = g + 1
	end
	return a
end

local function inter(a, b)
	if not a then return b end
	if not b then return a end
	local l, t = math.max(a.l, b.l), math.max(a.t, b.t)
	local r, bt = math.min(a.l + a.w, b.l + b.w), math.min(a.t + a.h, b.t + b.h)
	return { l = l, t = t, w = math.max(0, r - l), h = math.max(0, bt - t) }
end

-- The clip of a region: the rectangles of the scroll frames and clipping frames above it.
local function clipOf(r)
	local clip
	local f, g = r.isFrame and r or r.parent, 0
	while f and g < 64 do
		if f.clips or f.frameType == "ScrollFrame" or f.frames ~= nil or f.template == "WowScrollBoxList" then
			clip = inter(clip, Rect(f))
		end
		f = f.parent
		g = g + 1
	end
	return clip
end

local function sortKey(r)
	local f = ownerFrame(r)
	return STRATA[strataOf(f)] or 3, levelOf(f), f and f.seq or 0, DRAW[r.layer or "ARTWORK"] or 3, r.sublevel or 0, r.seq or 0
end

local function lessKey(a, b)
	for i = 1, 6 do
		if a[i] ~= b[i] then
			return a[i] < b[i]
		end
	end
	return false
end

local function rgba(c)
	return { c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1 }
end

local function pointOf(p)
	local rel = relOf({ parent = nil }, p[2])
	local rr = Rect(rel)
	if not rr then return nil end
	return rr.l + fracX(p[1]) * rr.w + p[3] * 1, rr.t + fracY(p[1]) * rr.h - p[4] * 1
end

local function itemFor(r)
	if not visible(r) then
		return nil
	end
	local rect = Rect(r)
	if not rect then
		return nil
	end
	local alpha = alphaOf(r)
	if alpha <= 0 then
		return nil
	end
	local clip = clipOf(r)
	if r.isLine then
		if not (r.startPoint and r.endPoint) then
			return nil
		end
		local x1, y1 = pointOf(r.startPoint)
		local x2, y2 = pointOf(r.endPoint)
		if not (x1 and x2) then return nil end
		local c = r.vertexColor or r.colorTexture or { 1, 1, 1, 1 }
		return { kind = "line", x1 = x1, y1 = y1, x2 = x2, y2 = y2, thickness = r.thickness or 1, color = rgba(c), alpha = alpha, clip = clip }
	end
	if r.isTexture then
		if rect.w <= 0 or rect.h <= 0 then
			return nil
		end
		local item = { kind = "tex", x = rect.l, y = rect.t, w = rect.w, h = rect.h, alpha = alpha, clip = clip }
		if r.colorTexture then
			item.fill = rgba(r.colorTexture)
		elseif r.gradient then
			item.gradient = r.gradient
		elseif r.texture then
			item.file = tostring(r.texture)
			item.tint = r.vertexColor and rgba(r.vertexColor) or nil
			item.texCoord = r.texCoord
			item.desaturated = r.desaturated or nil
			if r.rotation then item.rotation = r.rotation end
		elseif r.atlas then
			item.atlas = r.atlas
		else
			return nil -- nothing to draw
		end
		if r.gradient and r.vertexColor then item.tint = rgba(r.vertexColor) end
		if r.texture and r.vertexColor and not item.tint then item.tint = rgba(r.vertexColor) end
		return item
	end
	if r.isFontString then
		local lay = Layer.TextLayout(r)
		if #lay.lines == 0 then
			return nil
		end
		local s = scaleOf(r)
		local c = textColorOf(r)
		local lines = {}
		for i, ln in ipairs(lay.lines) do
			local segs = {}
			for _, sg in ipairs(ln.segs) do
				if sg.kind == "tex" then
					segs[#segs + 1] = { tex = sg.file, w = sg.w, h = sg.h, tint = sg.tint, crop = sg.crop }
				else
					local col = sg.color or c
					segs[#segs + 1] = { t = sg.text, c = { col[1], col[2], col[3] } }
				end
			end
			lines[i] = { segs = segs, w = ln.w }
		end
		return { kind = "text", x = rect.l, y = rect.t, w = rect.w, h = rect.h, alpha = alpha * (c[4] or 1), clip = clip,
			lines = lines, lh = lay.lh, font = lay.font, size = lay.size, flags = lay.flags, scale = s,
			justifyH = r.justifyH or "CENTER", justifyV = r.justifyV or "MIDDLE", text = tostring(r.text) }
	end
end

-- Frames that draw their own text (edit boxes, buttons with SetText): a font string they would own.
local function ownText(f)
	local text = f.cwText
	if (f.frameType == "EditBox" or f.frameType == "Button") and type(text) == "string" and text ~= "" and not f.cwOwnText then
		local fs = newWidget()
		fs.isFontString, fs.parent, fs.layer, fs.sublevel, fs.seq = true, f, "OVERLAY", 9, f.seq + 0.5
		fs.justifyH = f.frameType == "EditBox" and "LEFT" or "CENTER"
		fs.justifyV, fs.wordWrap = "MIDDLE", false
		fs.text, fs.fontSpec, fs.fontObject, fs.textColor = text, f.fontSpec, f.fontObject, f.textColor
		local ins = f.insets or { 0, 0, 0, 0 }
		fs.points = { { "TOPLEFT", f, "TOPLEFT", ins[1], -ins[3] }, { "BOTTOMRIGHT", f, "BOTTOMRIGHT", -ins[2], ins[4] } }
		if f.frameType == "EditBox" then
			fs.points[1][4] = ins[1] + 4
		end
		f.cwOwnText = fs
		return fs
	end
end

-- Everything visible, in draw order. `bounds` = the union of what is drawn.
function Layer.Scene(opts)
	opts = opts or {}
	local list = {}
	local function add(r)
		local item = itemFor(r)
		if item then
			list[#list + 1] = { key = { sortKey(r) }, item = item, region = r }
		end
	end
	for _, r in ipairs(regions) do
		add(r)
	end
	for _, f in ipairs(frames) do
		f.cwOwnText = nil
		local fs = ownText(f)
		if fs then
			add(fs)
		end
	end
	-- the Blizzard tooltip stand-in
	local tipItems = Layer.TooltipItems and Layer.TooltipItems() or nil
	table.sort(list, function(a, b)
		if lessKey(a.key, b.key) then return true end
		if lessKey(b.key, a.key) then return false end
		return false
	end)
	local items = {}
	local l, t, r, b = math.huge, math.huge, -math.huge, -math.huge
	local function grow(item)
		local x1, y1, x2, y2
		if item.kind == "line" then
			x1, y1, x2, y2 = math.min(item.x1, item.x2), math.min(item.y1, item.y2), math.max(item.x1, item.x2), math.max(item.y1, item.y2)
		else
			x1, y1, x2, y2 = item.x, item.y, item.x + item.w, item.y + item.h
		end
		if item.clip then
			x1, y1 = math.max(x1, item.clip.l), math.max(y1, item.clip.t)
			x2, y2 = math.min(x2, item.clip.l + item.clip.w), math.min(y2, item.clip.t + item.clip.h)
		end
		if x2 > x1 and y2 > y1 then
			l, t, r, b = math.min(l, x1), math.min(t, y1), math.max(r, x2), math.max(b, y2)
			return true
		end
		return false
	end
	for _, e in ipairs(list) do
		if grow(e.item) then
			items[#items + 1] = e.item
		end
	end
	for _, it in ipairs(tipItems or {}) do
		if grow(it) then
			items[#items + 1] = it
		end
	end
	local notes = {}
	for k in pairs(Layer.notes) do
		notes[#notes + 1] = k
	end
	table.sort(notes)
	return { canvas = { w = W, h = H }, bounds = (r > l) and { l = l, t = t, w = r - l, h = b - t } or nil, items = items, notes = notes }
end

-- The rectangle of a frame or region by name, for specs and the runner: { l, t, w, h } in screen units.
function Layer.RectOf(r)
	return Rect(r)
end

----------------------------------------------------------------------------------------------------
-- The Blizzard tooltip: a plain stand-in (dark box, thin border, the recorded lines)
----------------------------------------------------------------------------------------------------

local TIP_FONT = "Interface\\AddOns\\CraftWise\\Media\\Fonts\\AtkinsonHyperlegibleNext-Regular.ttf"
local TIP_FONT_BOLD = "Interface\\AddOns\\CraftWise\\Media\\Fonts\\AtkinsonHyperlegibleNext-Bold.ttf"
function Layer.TooltipItems()
	local tip = Layer.tooltip
	if not (tip and tip.shown and #tip.lines > 0) then
		return nil
	end
	note("GameTooltip is a plain stand-in (dark box, grey border), not Blizzard's art")
	local size, padX, padY, gap = 12, 10, 8, 20
	local asc, desc = Metrics(TIP_FONT, size)
	local lh = math.floor(asc + desc + 0.5)
	local maxW = 320
	local rows, w = {}, 0
	for i, ln in ipairs(tip.lines) do
		local font = i == 1 and TIP_FONT_BOLD or TIP_FONT
		local base = ln.color or { 1, 1, 1, 1 }
		local left = Wrap(Tokens(tostring(ln.left or ""), font, size, base), ln.right and nil or maxW, true)
		local right = ln.right and Wrap(Tokens(tostring(ln.right), font, size, ln.rcolor or { 1, 1, 1, 1 }), nil, false) or nil
		local rw = 0
		for _, x in ipairs(left) do rw = math.max(rw, x.w) end
		if right then rw = rw + gap + right[1].w end
		w = math.max(w, rw)
		rows[#rows + 1] = { left = left, right = right, font = font }
	end
	local n = 0
	for _, row in ipairs(rows) do n = n + #row.left end
	local boxW, boxH = w + 2 * padX, n * lh + 2 * padY
	-- placed beside its owner (ANCHOR_RIGHT) or at the screen's lower right
	local x, y = W - boxW - 40, H - boxH - 120
	local owner = tip.owner and tip.owner ~= _G.UIParent and tip.anchor ~= "ANCHOR_NONE" and Rect(tip.owner)
	if not owner then
		x, y = 200, 200 -- no owner to hang on: well inside the screen, so a crop is even
	else
		local a = tip.anchor or "ANCHOR_RIGHT"
		if a == "ANCHOR_LEFT" then x, y = owner.l - boxW, owner.t
		elseif a == "ANCHOR_BOTTOM" or a == "ANCHOR_BOTTOMRIGHT" then x, y = owner.l, owner.t + owner.h
		elseif a == "ANCHOR_TOP" or a == "ANCHOR_TOPRIGHT" then x, y = owner.l, owner.t - boxH
		else x, y = owner.l + owner.w, owner.t end
		x, y = x + (tip.ox or 0), y - (tip.oy or 0)
		x = math.max(4, math.min(x, W - boxW - 4))
		y = math.max(4, math.min(y, H - boxH - 4))
	end
	local items = {
		{ kind = "tex", x = x, y = y, w = boxW, h = boxH, fill = { 0.04, 0.04, 0.06, 0.92 }, alpha = 1 },
		{ kind = "tex", x = x, y = y, w = boxW, h = 1, fill = { 0.55, 0.55, 0.6, 1 }, alpha = 1 },
		{ kind = "tex", x = x, y = y + boxH - 1, w = boxW, h = 1, fill = { 0.55, 0.55, 0.6, 1 }, alpha = 1 },
		{ kind = "tex", x = x, y = y, w = 1, h = boxH, fill = { 0.55, 0.55, 0.6, 1 }, alpha = 1 },
		{ kind = "tex", x = x + boxW - 1, y = y, w = 1, h = boxH, fill = { 0.55, 0.55, 0.6, 1 }, alpha = 1 },
	}
	local cy = y + padY
	local function lineItem(ln, lx, lw, just, font)
		local segs = {}
		for _, sg in ipairs(ln.segs) do
			if sg.kind == "tex" then
				segs[#segs + 1] = { tex = sg.file, w = sg.w, h = sg.h, tint = sg.tint, crop = sg.crop }
			else
				segs[#segs + 1] = { t = sg.text, c = { sg.color[1], sg.color[2], sg.color[3] } }
			end
		end
		return { kind = "text", x = lx, y = cy, w = lw, h = lh, alpha = 1, lines = { { segs = segs, w = ln.w } }, lh = lh,
			font = font, size = size, flags = "", scale = 1, justifyH = just, justifyV = "TOP", text = "" }
	end
	for _, row in ipairs(rows) do
		for i, ln in ipairs(row.left) do
			items[#items + 1] = lineItem(ln, x + padX, boxW - 2 * padX, "LEFT", row.font)
			if row.right and i == 1 then
				items[#items + 1] = lineItem(row.right[1], x + padX, boxW - 2 * padX, "RIGHT", row.font)
			end
			cy = cy + lh
		end
	end
	return items
end

----------------------------------------------------------------------------------------------------
-- JSON (the scene goes to the page builder)
----------------------------------------------------------------------------------------------------

local function esc(s)
	return (s:gsub('[%c"\\]', function(c)
		local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
		return map[c] or ("\\u%04x"):format(c:byte())
	end))
end

function Layer.ToJSON(v)
	local t = type(v)
	if t == "nil" then return "null"
	elseif t == "boolean" then return tostring(v)
	elseif t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return "null" end
		return (("%.4f"):format(v):gsub("0+$", ""):gsub("%.$", ""))
	elseif t == "string" then return '"' .. esc(v) .. '"'
	elseif t == "table" then
		if #v > 0 or next(v) == nil then
			local out = {}
			for i = 1, #v do out[i] = Layer.ToJSON(v[i]) end
			return "[" .. table.concat(out, ",") .. "]"
		end
		local keys = {}
		for k in pairs(v) do
			if type(k) == "string" or type(k) == "number" then keys[#keys + 1] = k end
		end
		table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
		local out = {}
		for _, k in ipairs(keys) do
			out[#out + 1] = '"' .. esc(tostring(k)) .. '":' .. Layer.ToJSON(v[k])
		end
		return "{" .. table.concat(out, ",") .. "}"
	end
	return "null"
end

return Layer
