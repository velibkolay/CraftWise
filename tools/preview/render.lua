-- Runs one preview in this Lua state (called by preview.py): boots the addon, the fixture, the screen; returns
-- the scene as JSON. cfg = PREVIEW_CONFIG (see preview.py).
return function(cfg)
	local Boot = dofile(cfg.root .. "/tools/preview/boot.lua")
	local saved = {}
	for _, p in ipairs(cfg.saved) do
		saved[#saved + 1] = p
	end
	local ns, stub, Layer = Boot.Load({ root = cfg.root, width = cfg.width, height = cfg.height, measure = cfg.measure,
		metrics = cfg.metrics, saved = saved, iconIDs = cfg.iconIDs })
	local Screens = dofile(cfg.root .. "/tools/preview/screens.lua")
	local ctx = { ns = ns, stub = stub, Layer = Layer, opts = cfg, fixture = {}, itemNames = cfg.itemNames,
		iconIDs = cfg.iconIDs, itemQuality = cfg.itemQuality }
	if cfg.useFixture then
		ctx.fixture = dofile(cfg.fixture)(ctx) or {}
	end
	local screen = Screens[cfg.screen]
	if not screen then
		error("unknown screen " .. tostring(cfg.screen))
	end
	screen.run(ctx)
	return Layer.ToJSON(Layer.Scene())
end
