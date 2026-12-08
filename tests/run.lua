-- Usage (repo root): lua5.1 tests/run.lua
-- Each spec gets a fresh client stub and a freshly loaded addon.
package.path = "./tests/?.lua;" .. package.path

local TOC = "CraftWise/CraftWise.toc"

local function tocFiles()
	local files = {}
	for line in io.lines(TOC) do
		if not line:match("^%s*#") and line:match("%S") then
			table.insert(files, "CraftWise/" .. line:gsub("\\", "/"):gsub("%s+$", ""))
		end
	end
	return files
end

-- Fresh globals per spec: clear everything the stub or addon defines.
local baseline
local function resetGlobals()
	for k in pairs(_G) do
		if not baseline[k] then _G[k] = nil end
	end
	package.loaded.wowstub = nil
end

function LoadAddon(opts)
	resetGlobals()
	local stub = require("wowstub")
	if opts and opts.layer then opts.layer(stub) end -- the UI preview's recording layer (tools/preview, #441)
	if opts and opts.auctionator then stub.EnableAuctionator() end
	local ns = {}
	for _, path in ipairs(tocFiles()) do
		-- Bundled data is large; specs opt in with { data = true } and otherwise set tiny tables.
		if opts and opts.data or not path:match("/Data/") then
		local chunk = assert(loadfile(path))
		chunk("CraftWise", ns)
		end
	end
	if opts and opts.savedDB then CraftWiseDB = opts.savedDB end
	if opts and opts.savedMarket then CraftWiseMarketDB = opts.savedMarket end
	stub.Fire("ADDON_LOADED", "CraftWise")
	return ns, stub
end

local passed, failed = 0, 0
function it(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passed = passed + 1
		print("  ok   " .. name)
	else
		failed = failed + 1
		print("  FAIL " .. name .. "\n       " .. tostring(err))
	end
end
function eq(actual, expected, msg)
	if actual ~= expected then
		error((msg or "values differ") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
	end
end

baseline = {}
for k in pairs(_G) do baseline[k] = true end

local specs = { "profit_spec", "prices_spec", "recipes_spec", "trainer_spec", "class_spells_spec", "sources_spec", "loot_spec", "bag_full_spec", "loot_toast_spec", "loot_feed_spec", "farm_spec", "money_spec", "ui_spec", "data_spec", "bags_spec", "crafts_spec", "craftlog_spec", "sell_vendor_spec", "upgrades_spec", "upgrade_search_spec", "music_spec", "video_spec", "bagsort_spec", "junk_spec", "usedin_spec", "tooltip_spec", "leveling_spec", "skill_plan_spec", "market_spec", "market_all_spec", "market_sync_spec", "market_sync_perf_spec", "link_spec", "item_info_spec", "market_display_spec", "house_values_spec", "disenchant_spec", "disenchant_page_spec", "sell_tag_spec", "balance_spec", "ledger_spec", "cost_basis_spec", "snapshot_spec", "merchant_spec", "merchant_buy_spec", "trade_fill_spec", "crates_spec", "fishing_spec", "fishing_tables_spec", "fishing_zones_spec", "charkey_spec", "auctions_spec", "hero_cards_spec", "companion_fixtures_spec", "site_recipes_spec", "crate_favor_guide_spec", "ui_homes_spec", "style_spec", "main_shell_spec", "make_pages_spec", "flips_spec", "ahbuy_spec", "snipe_spec", "ahpanel_spec", "craft_run_spec", "cooldown_spec", "craft_list_spec", "sell_pages_spec", "gather_spec", "lookup_items_spec", "lookup_houses_spec", "lookup_perf_spec", "item_watch_spec", "settings_page_spec", "docked_spec", "main_resize_spec", "own_scan_spec", "own_scan_progress_spec", "own_scan_load_spec", "own_scan_throttle_spec", "alpha_spec", "blizzard_marks_spec", "expired_warn_spec", "flip_profit_spec", "minimap_menu_spec", "minimap_style_spec", "flight_times_spec", "unit_tooltip_spec", "dressing_room_spec", "interface_extras_spec", "perf_spec", "idle_cost_spec", "api_audit_spec", "bindings_spec", "synced_chars_spec", "undercut_spec", "tsm_spec", "preview_spec" }
for _, spec in ipairs(specs) do
	print(spec)
	dofile("tests/" .. spec .. ".lua")
end
print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
