<p align="center">
  <img src="docs/img/logo.svg" width="96" alt="CraftWise">
</p>

<h1 align="center">CraftWise</h1>

<p align="center">
  Crafting profit for every recipe you know or can learn.<br>
  An addon for WoW: Forever.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-E8B94B" alt="GPL-3.0"></a>
  <img src="https://img.shields.io/badge/interface-16001-0A6F68" alt="interface 16001">
</p>

<p align="center">
  <img src="docs/img/profit.png" width="830" alt="The CraftWise window on Make, Craft: the best craft right now and a list of leatherworking recipes with cost, sale price, return and profit per recipe.">
</p>

## What it does

- Shows the profit of every recipe in a profession, including the ones you have not learned yet. A missing price shows `?`, never a made-up profit.
- Works out the cheapest way to level a profession.
- Adds vendor or auction house advice and "used in" lines to item tooltips.
- Marks bag items as Keep, Junk or Normal, and sells all junk at a vendor in one click.
- Tracks your auctions, warns you when you are undercut and when something sells.
- Can read TSM data for region demand if you have TSM installed.
- Has a website and a companion app that share your prices (see below).

The full list is in [docs/features.md](docs/features.md). Type `/craftwise` in game to open the window.

<p align="center">
  <img src="docs/img/tooltip.png" width="550" alt="An item tooltip with the CraftWise section: AH and vendor sell price, the price per auction house, the current cheapest listing and where to buy and sell.">
</p>

## Install

1. Copy the `CraftWise` folder into `World of Warcraft/_forever_/Interface/AddOns/`.
2. Restart the game. A new add-on folder is only found at startup; later updates without new files only need `/reload`.
3. Optional: install [Auctionator](https://www.curseforge.com/wow/addons/auctionator) and do one full scan at the auction house for AH prices.

## Website

[wow.velikopter.com](https://wow.velikopter.com) shows prices and recipes from the auction data players upload. It runs on Cloudflare and its code is in `web/`.

## Companion app

A small Windows and macOS app that uploads your saved prices to the website and brings the merged prices back into the game. It only reads your SavedVariables and writes one small add-on, `CraftWise_Sync`. See [docs/companion.md](docs/companion.md).

## Data and credits

Recipe, vendor and skill-up data come from the client's own tables, with the generators adapted from [skillup-forever](https://github.com/cjber/skillup-forever) (GPL-3.0). The list of vendor-sold reagents is from LibPeriodicTable (LGPL-2.1), recipe vendor lists from What's Training? (MIT), and the disenchant guide from Disenchantry (MIT). LibDeflate (zlib) is bundled for price sync. The addon and the site use the Atkinson Hyperlegible fonts (OFL), and the site's vendor locations are Polestar data. Prices you see at a merchant in game always win over bundled data.

## Development

Work is tracked in [GitHub issues](https://github.com/velibkolay/CraftWise/issues). [AGENTS.md](AGENTS.md) explains the layout and the rules. Tests run headless with `lua5.1 tests/run.lua`; what they cannot reach is listed in [docs/ingame-checks.md](docs/ingame-checks.md).

## License

GPL-3.0, see [LICENSE](LICENSE).
