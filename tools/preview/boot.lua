-- Boots CraftWise headless for the UI preview (#441): the stubbed client from tests/wowstub.lua with the
-- preview layer on top, the addon files in CraftWise.toc order, then ADDON_LOADED. The spec loads through
-- tests/run.lua's LoadAddon instead (opts.layer); this is the same sequence for a fresh process.
local Boot = {}

function Boot.TocFiles(root)
	local files = {}
	for line in io.lines(root .. "/CraftWise/CraftWise.toc") do
		if not line:match("^%s*#") and line:match("%S") then
			files[#files + 1] = root .. "/CraftWise/" .. line:gsub("\\", "/"):gsub("%s+$", "")
		end
	end
	return files
end

-- opts: root, width, height, measure, metrics, saved = { paths of SavedVariables files }
function Boot.Load(opts)
	local root = opts.root or "."
	package.path = root .. "/tests/?.lua;" .. package.path
	local stub = require("wowstub")
	local Layer = dofile(root .. "/tools/preview/layer.lua")
	Layer.Install(stub, opts)
	for _, path in ipairs(opts.saved or {}) do
		local chunk, err = loadfile(path)
		if not chunk then
			error("cannot read " .. path .. ": " .. tostring(err))
		end
		chunk()
	end
	local ns = {}
	for _, path in ipairs(Boot.TocFiles(root)) do
		assert(loadfile(path))("CraftWise", ns)
	end
	stub.Fire("ADDON_LOADED", "CraftWise")
	return ns, stub, Layer
end

return Boot
