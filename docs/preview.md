# UI preview (#441)

Renders CraftWise's own frames to a PNG, outside the game, so a layout bug (overflowing text, a wrong anchor,
a clipped row, a card that runs off the edge) shows up before the merge instead of after an install.
**The in-game check in `docs/ingame-checks.md` stays the final word**; this catches the layout bugs first.

```
tools/preview/run <screen> [--data <SavedVariables.lua>] [--out file.png] [--scale 2]
```

`tools/preview/run.cmd` does the same from cmd or PowerShell (`python tools/preview/preview.py ...` works
everywhere). First time: `pip install lupa pillow`. You also need Chrome or Edge (found by path, or set
`CRAFTWISE_PREVIEW_BROWSER`); nothing else is installed and no service is used.

## Screens

| screen | what it opens (always through the addon's own code) |
| --- | --- |
| `make` | Make › Craft, the profit list of the sample profession |
| `level` | Make › Level up |
| `plan`, `plan-open` | Make › Plan, the skill plan to 175 (sample prices on the AH); `plan-open` opens the first step that needs a learn |
| `bags` | Sell › Bags |
| `auctions` | Sell › Auctions (sold, listed, returning) |
| `settings` | Settings (the gear) |
| `disenchant`, `disenchant-weapons` | Sell › Disenchant, armour and weapons (invented prices and samples) |
| `settings-disenchant` | Settings › Disenchant (the margin stepper) |
| `tooltip` | an item tooltip with the CraftWise section (`ns.AddTooltipLines`) |
| `level-tooltip` | Make › Level up with the mouse over the lowest-chance formula recipe (13 own crafts seeded, Working Overtime 3/5 stubbed) |
| `make-tooltip` | Make › Craft with the mouse over the first recipe (the addon's recipe tooltip) |
| `sale` | the sale alert toast (`ns.AuctionAlert.OnSale`) |
| `basket` | Make › Basket with three crafts of the sample profession in it |
| `settings-buying` | Settings › Buying at the AH |
| `ah-panel` | the CraftWise panel beside the auction house (a plain stand-in for the AH window): basket lines and the snipe list |

More screens are a function in `tools/preview/screens.lua`: `{ help, run = function(ctx) end }` where
`ctx.ns` is the addon, `ctx.stub` the stubbed client and `ctx.fixture` what the sample data made.

Options: `--width/--height` (main window size in UI units, clamped like a drag would be), `--canvas WxH`
(UIParent, default 1920x1080), `--scale 2` (twice the pixels), `--full` (the whole canvas, not cropped to what
is drawn), `--margin`, `--bg #rrggbb|transparent`, `--keep` (leaves `<out>_page/` with `index.html` and
`scene.json`, which lists every drawn region with its absolute rectangle: handy to check a number).

## Item icons

Icons are resolved at render time and never committed: the item ID's icon file ID comes from the client's `Item`
table on wago.tools (the build `tools/gen_thresholds.py` pins), the file ID's name from the community listfile
(wowdev/wow-listfile, streamed once, only the asked-for rows kept) and the image from Blizzard's render CDN
(`render.worldofwarcraft.com/us/icons/56/<name>.jpg`). Everything is cached in `tools/preview/.cache/` (ignored
by git); the first render downloads, later ones do not. An icon that cannot be resolved stays the plain grey box.
`--offline` uses the cache only; `--no-icons` never touches the network. Not Wowhead, not zamimg.

`--whole-rows` grows the main window until its list ends on a whole row (for README renders; not a real size).

## Data

Without `--data` the screens use `tools/preview/fixtures/sample.lua`: invented but plausible. It takes real
recipes, reagents, skill thresholds and item names from the bundled data (`CraftWise/Data/`,
`web/public/data/itemnames.json`), prices them by a fixed rule and invents a few auctions and bag items, so
every render is the same. It has no player, character or guild names.

`--data <file>` loads a real SavedVariables file instead (`CraftWise.lua` holds `CraftWiseDB` and
`CraftWiseMarketDB`; add a second `--data` for a character's `CraftWiseCharDB` file; `--fixture` also runs the
sample's client setup on top). It is only read. **Real files carry your character and other players' names:
do not put a render of them in a PR, an issue or the README without checking it.**

## How it works

`tools/preview/layer.lua` sits on top of `tests/wowstub.lua` (nothing in the stub changes for other specs) and
records what frames need: size, every `SetPoint` form, `SetAllPoints`, strata and level, textures (file,
texcoords, vertex colour, colour texture, gradient, alpha), font strings (font, size, flags, text, colour,
justify, wrap width), shown state, scroll offsets, slider thumbs and the Blizzard tooltip's lines. It works out
every region's absolute rectangle like the client (anchor chains, the last `SetPoint` of a point wins, two
anchors give a size, scale, scroll frames and scroll boxes clip), sorts by strata, frame level, creation order
and draw layer, and hands the visible regions to `tools/preview/preview.py`, which:

- converts `CraftWise/Media/*.tga` to PNG (tinted and cropped by texcoords like the client does),
- loads the bundled Atkinson fonts with `@font-face`,
- draws absolutely positioned divs (text is broken into lines by the layout, not by the browser),
- screenshots the page with headless Chrome or Edge.

`tests/preview_spec.lua` checks the layout half (rectangles, draw order, clipping, wrapping) without a browser.

## Where it differs from the game

Say so in the PR when a difference matters for the change.

- **Text measuring.** Widths come from Pillow's `getlength` on the bundled fonts at the font's size rounded
  to whole pixels; the client lays glyphs out with its own rasteriser, hinting and kerning, so a line can be a
  pixel or two wider or narrower, and a wrap or a `...` can land one word away from where it does in game.
  The line height is the font's ascent plus descent (`getmetrics`); the client's may differ by a pixel.
  Text drawn in a Blizzard font (a font string without one of our font objects) uses the Atkinson Regular
  stand-in and the run says so.
- **Pixels.** One UI unit is one pixel (UI scale 1 on a 1920x1080 UIParent). The client snaps to physical
  pixels at the player's UI scale; one unit rules and borders can look thinner or thicker there.
- **Blizzard art is not ours to ship, so it is a plain stand-in.** Item icons, atlases and any `Interface\...`
  texture other than `WHITE8x8` are flat grey boxes unless the icon resolves (see Item icons); the coin icons in money text are plain gold, silver and
  copper dots; `GameTooltip` is a dark box with a grey border and the recorded lines (our `Style.ShowTip`
  tooltip is the addon's own and is drawn as is). Nothing pretends to be Blizzard's look.
- **Nothing moves.** Tweens run on `OnUpdate`, which the stub does not tick, so animated things (the nokta's
  hop, panels sliding in, fade-ins) show their starting state; `C_Timer.After` runs at once. A screen that needs
  a later state advances it itself (the `sale` screen steps the clock past the toast's fade-in).
- **No mouse.** Hover, pressed and focus states are not drawn unless a screen calls the handler (`make-tooltip`
  calls `OnEnter`). Lists are at their top; scroll bars (Blizzard's `MinimalScrollBar`) are not drawn.
- **Frame levels.** A frame's level defaults to its parent's plus one; `SetFrameLevel` on a parent does not shift
  children that set their own, and `SetToplevel` raising on click is not modelled.
- **Not modelled:** masks (`SetMask`), blend modes, rotation, font shadows, `SetBackdrop` (the addon uses
  none), the minimap button and the other game frames the addon hooks.
- **Data.** Sample prices and recipes are invented; they show layout, not what to craft.
