local function setup()
	local ns, stub = LoadAddon()
	stub.profession = { id = 165, name = "Leatherworking", skill = 50, max = 75, recipes = {
		[2149] = { info = { name = "Handstitched Leather Boots", learned = true, relativeDifficulty = 1 }, schematic = stub.Schematic({ { 2318, 2 } }, 2302) },
	} }
	stub.Fire("TRADE_SKILL_SHOW")
	stub.Fire("SKILL_LINES_CHANGED") -- first sighting: skill 50
	return ns, stub
end

it("counts a craft followed by a skill update as a skill-up at the skill it was made", function()
	local ns, stub = setup()
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	stub.profession.skill = 51
	stub.Fire("SKILL_LINES_CHANGED")
	local n, ups = ns.SkillUpStats(2149, 50)
	eq(n, 1); eq(ups, 1)
	eq(ns.db.skillups[2149][50].d, 1)
end)

it("counts a craft without a skill update as no skill-up once it settles", function()
	local ns, stub = setup()
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	eq((ns.SkillUpStats(2149, 50)), 0) -- still waiting
	stub.now = stub.now + 3
	ns.SettleCrafts()
	local n, ups = ns.SkillUpStats(2149, 50)
	eq(n, 1); eq(ups, 0)
end)

it("pairs a skill update that arrives before the craft event", function()
	local ns, stub = setup()
	stub.profession.skill = 51
	stub.Fire("SKILL_LINES_CHANGED")
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	local n, ups = ns.SkillUpStats(2149, 50)
	eq(n, 1); eq(ups, 1)
end)

it("ignores other units, unknown spells and secret spell ids", function()
	local ns, stub = setup()
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "target", "guid", 2149)
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 12345)
	issecretvalue = function() return true end
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	issecretvalue = nil
	stub.now = stub.now + 3
	ns.SettleCrafts()
	eq(ns.CraftsRecorded(), 0)
end)

it("adds up recorded crafts over all skills and reads bundled thresholds", function()
	local ns, stub = setup()
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	stub.profession.skill = 51
	stub.Fire("SKILL_LINES_CHANGED")
	stub.now = stub.now + 5
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	stub.now = stub.now + 3
	ns.SettleCrafts()
	local n, ups = ns.SkillUpStats(2149)
	eq(n, 2); eq(ups, 1)
	eq(ns.CraftsRecorded(), 2)
	ns.Thresholds = { [2149] = { 40, 70 } }
	local y, g = ns.RecipeThresholds(2149)
	eq(y, 40); eq(g, 70)
end)

-- #472: crafts at the profession cap are not stored in skillups (the craft log still counts them)
it("a craft at the rank cap is not recorded as a skill-up, but is in the craft log", function()
	local ns, stub = setup()
	stub.profession.skill, stub.profession.max = 75, 75
	stub.Fire("SKILL_LINES_CHANGED")
	stub.now = stub.now + 10 -- the jump 50 -> 75 is old news: no craft pairs with it
	stub.names.player, stub.realm = "Velikopter", "TestRealm"
	local now = os.time({ year = 2026, month = 11, day = 15, hour = 12 })
	time = function() return now end
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	stub.now = stub.now + 3
	ns.SettleCrafts()
	eq(ns.CraftsRecorded(), 0, "not stored at the cap")
	eq(ns.db.skillups[2149], nil)
	local counts = ns.CraftLog.Counts(2149, now)
	eq(counts.total, 1, "the craft log still counts it")
end)

it("the cap is decided from the values at craft time: raising the cap afterwards changes nothing", function()
	local ns, stub = setup()
	stub.profession.skill, stub.profession.max = 75, 75
	stub.Fire("SKILL_LINES_CHANGED")
	stub.now = stub.now + 10
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	stub.profession.max = 150 -- trained the next rank before the craft settled
	stub.now = stub.now + 3
	ns.SettleCrafts()
	eq(ns.CraftsRecorded(), 0)
end)

it("an unknown or secret cap keeps today's behaviour (the craft is stored)", function()
	local ns, stub = setup()
	stub.profession.skill, stub.profession.max = 75, nil
	stub.Fire("SKILL_LINES_CHANGED")
	stub.now = stub.now + 10
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	stub.now = stub.now + 3
	ns.SettleCrafts()
	eq(ns.CraftsRecorded(), 1)
	eq(ns.db.skillups[2149][75].c, nil, "no cap check: not marked as checked")
end)

it("a craft below the cap is stored with the talent rank, and 75/150/225/300 entries mark the cap as checked", function()
	local ns, stub = setup()
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { currentRank = 3 } end }
	stub.profession.skill, stub.profession.max = 75, 150
	stub.Fire("SKILL_LINES_CHANGED")
	stub.now = stub.now + 10
	stub.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2149)
	stub.profession.skill = 76
	stub.Fire("SKILL_LINES_CHANGED")
	local e = ns.db.skillups[2149][75]
	eq(e.n, 1); eq(e.ups, 1) -- n, ups, d keep their meaning
	eq(e.c.n, 1); eq(e.c.ups, 1)
	eq(e.wo[3].n, 1); eq(e.wo[3].ups, 1)
	eq(ns.SkillUpStats(2149, 75), 1)
end)

it("Working Overtime rank: nil when unreadable, 0 when nothing is spent, up to 5", function()
	local ns = setup()
	C_Traits = nil
	eq(ns.WorkingOvertimeRank(), nil, "no API")
	C_Traits = { GetConfigIDByTreeID = function() return nil end, GetNodeInfo = function() return { currentRank = 2 } end }
	eq(ns.WorkingOvertimeRank(), nil, "no config")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return nil end }
	eq(ns.WorkingOvertimeRank(), nil, "no node")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() error("boom") end }
	eq(ns.WorkingOvertimeRank(), nil, "API error")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { currentRank = "x" } end }
	eq(ns.WorkingOvertimeRank(), nil, "odd value")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { currentRank = 0 } end }
	eq(ns.WorkingOvertimeRank(), 0)
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { activeRank = 2, currentRank = 4 } end }
	eq(ns.WorkingOvertimeRank(), 2, "activeRank first")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { activeRank = "x", currentRank = 4 } end }
	eq(ns.WorkingOvertimeRank(), 4, "an odd activeRank falls back to currentRank")
	C_Traits = { GetConfigIDByTreeID = function() return 7 end, GetNodeInfo = function() return { currentRank = 5 } end }
	eq(ns.WorkingOvertimeRank(), 5)
	issecretvalue = function() return true end
	eq(ns.WorkingOvertimeRank(), nil, "secret")
	issecretvalue = nil
	C_Traits = nil
end)
