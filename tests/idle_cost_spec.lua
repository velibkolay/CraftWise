-- Idle cost (#459): nothing of CraftWise runs every frame while it has no work. A driver starts from the event
-- that creates work and stops (timer not re-armed, script cleared) when the work is done.
local function Load()
	local ns, stub = LoadAddon()
	ns.Link.ENABLED = true
	stub.names.player, stub.surnames.player = "Velikopter", "Tanner"
	stub.Fire("PLAYER_LOGIN")
	return ns, stub
end

local function Live(stub)
	local n = 0
	for _, t in ipairs(stub.timers) do if not t.cancelled then n = n + 1 end end
	return n
end

it("Link: idle, the pump waits IDLE_SECONDS on a timer, no frame script, and re-arms itself", function()
	local ns, stub = Load()
	local Link = ns.Link
	eq(Link.TimerDelay(), Link.IDLE_SECONDS, "woken at login: the slow idle timer")
	stub.RunTimers() -- the login delay timer and the pump timer fire
	eq(Link.TimerDelay(), Link.IDLE_SECONDS, "idle again after a pump with nothing to do")
	eq(Live(stub), 1, "one live timer, nothing else")
end)

it("Link: work brings the timer forward to BUSY_SECONDS; when it is done the pump goes back to idle", function()
	local ns, stub = Load()
	local Link = ns.Link
	stub.RunTimers()
	eq(Link.TimerDelay(), Link.IDLE_SECONDS)
	Link.Add("Kitchenchant") -- a peer: a hello is queued, which wakes the pump
	eq(Link.TimerDelay() <= Link.BUSY_SECONDS, true, "queued work: the busy interval")
	for _ = 1, 20 do
		if Link.QueueLength() == 0 then break end
		stub.now = stub.now + 1
		stub.RunTimers()
	end
	eq(Link.QueueLength(), 0, "the queue was sent")
	stub.RunTimers()
	eq(Link.TimerDelay(), Link.IDLE_SECONDS, "no work left: idle interval")
end)

it("Farm tracker: the per-frame script only checks the fade every FADE_POLL seconds", function()
	local ns, stub = LoadAddon()
	local FF = ns.FarmFrame
	local calls = 0
	local orig = FF.FadeEnabled
	FF.FadeEnabled = function() calls = calls + 1; return false end
	stub.Fire("PLAYER_LOGIN")
	FF.Show()
	local f = CraftWiseFarmFrame
	local up = f:GetScript("OnUpdate")
	calls = 0
	for _ = 1, 30 do up(f, 0.016) end -- 0.48 s of frames
	assert(calls <= 5, "fade polled " .. calls .. " times in 30 frames")
	FF.FadeEnabled = orig
end)

it("Auctions page: the watch countdown ticker runs only while its slot shows", function()
	local ns, stub = LoadAddon()
	stub.Fire("PLAYER_LOGIN")
	local page = ns.Main.pages.auctions
	assert(page and page.Tools, "Sell > Auctions registers a Tools function")
	local P = page
	local slot = CreateFrame("Frame")
	slot:Hide()
	P.Tools(slot)
	eq(slot.tick, nil, "hidden slot: no ticker")
	slot.hooks.OnShow[1]()
	assert(slot.tick, "shown: ticker")
	slot.hooks.OnHide[1]()
	eq(slot.tick, nil, "hidden again: ticker cancelled")
end)

it("Perf: raw drivers report to the recorder while recording (the Link pump)", function()
	local ns, stub = Load()
	stub.RunTimers()
	ns.Perf.Start()
	stub.RunTimers()
	local text = table.concat(ns.Perf.Stop(), "\n")
	assert(text:find("Link.lua pump", 1, true), text)
end)

it("Core: UNIT_SPELLCAST_* events are registered for the player only, every other event plainly", function()
	local ns = LoadAddon()
	local f = ns.eventFrame
	local n = 0
	for event in pairs(f.events) do
		if event:find("^UNIT_SPELLCAST_") then
			n = n + 1
			assert(f.unitEvents and f.unitEvents[event], event .. " not a unit event")
			eq(f.unitEvents[event][1], "player", event)
		else
			assert(not (f.unitEvents and f.unitEvents[event]), event .. " should be a plain event")
		end
	end
	assert(n == 7, "spellcast events registered: " .. n)
	assert(f.events.BAG_UPDATE_DELAYED, "plain events stay")
end)
