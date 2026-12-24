# CraftWise features

The short version is in the [README](../README.md). This page lists what is in the addon, by the sections of its window. Type `/craftwise` to open it; the gear opens the settings, where every option lives.

## Prices

- Reagents are priced at the AH or the vendor, whichever is cheaper. The AH price is the typical price at your auction house, with Auctionator's price as a labelled fallback when CraftWise has none (Auctionator cannot tell houses apart).
- A recipe sells for the AH price after the 5% cut, or the vendor price when that is higher.
- A missing price is never counted as 0. The row shows `?` instead of a made-up profit.
- Prices are recorded per auction house, with a short history. Your own full scan is a click away in the AH panel, with a 15 minute cooldown. Prices you saw at a merchant in game win over bundled data.
- Optional TSM data: if TSM is installed, CraftWise reads its region demand (sold a day, sale rate) and uses its prices as a fallback. It only calls TSM's public API and stores nothing of it. There is a switch in the settings.

## Make

- **Craft**: the profit of every recipe in a profession, known or not, with cost, sale price, return, profit per day and profit now. The best craft right now sits on top. Chips: unlearned, hide unpriced, vendor check, disenchant check.
- **Learn**: recipes you don't know yet, where to get them, what they cost and how many crafts it takes to pay off.
- **Level up**: which known recipes level the profession for the least money. The cost per skill-up is (reagents minus sale) divided by the skill-up chance. Orange is 100%, grey is 0%, yellow and green come from the formula (grey minus skill) / (grey minus yellow), as SkillUp Forever does; your own crafts at that stage show beside it in the tooltip, and with Working Overtime spent the tooltip adds an estimate.
- **Basket**: the crafts you want to do and what to buy for them, from the AH and from vendors. With Auctionator it builds a shopping list.
- **Crafted**: the craft log, per character, recipe and day (90 days, then folded). It also feeds the recipe tooltip.
- **Train**: the class spells your trainer can teach, recorded from your own visits to it.

## Sell

- **Bags**: vendor or AH value of everything you carry and which recipes use it. Click an item, or middle-click it in your bags, to mark it Keep, Junk or Normal. "Sort bags" orders the real bags, and at a vendor "Sell junk" sells everything marked in one click.
- **Auctions**: what you sold, what is listed and what is on its way back.
- **Flips**: what AH to vendor flips actually earned, for today, 7 days, 30 days or all time.
- **Ledger**: what you bought and sold, at the AH and at vendors. Only transactions made in game.

## Gather, Look up and Music

- **Gather**: a farm tracker (time, loot, gold an hour, per zone), a fishing log that compares spots, and the Waylaid Crates page.
- **Items**: prices, where to buy and where it is used, for any item you search or watch.
- **Upgrades**: items from your known recipes that beat what you wear (higher item level, or the same level with more armour). Right-click to dismiss one.
- **Music**: a song per profession that plays while you cast. Put `.mp3` or `.ogg` files in `Interface/AddOns/CraftWise_Music/Songs/`, restart the game and add the file by name on the Music page. To resume where a song stopped, split it first with `tools/music_split.py` (needs ffmpeg). That folder is yours, so updates never delete your songs.

## On screen

- **Item tooltips**: a CraftWise section with the mark, vendor and AH advice, "used in" and your skill-ups. Each line, and the whole section, can be switched in the settings.
- **Sale alert**: one line on screen, with an optional sound, when one of your auctions sells.
- **Undercut cards**: a small card for each item you were undercut on. It stays until you close it or the undercut is gone.
- **Loot toast**: what you just looted, one line per item or coin amount, faded out after a few seconds.

## Website and companion

[wow.velikopter.com](https://wow.velikopter.com) shows the prices and recipes players upload. The [companion app](companion.md) uploads your saved prices and writes the merged ones back through the `CraftWise_Sync` add-on. The live link between two accounts is off since the 20 Nov realm change; the sync runs through the companion.

## Bundled data

`Data/Recipes.lua`, `Vendor.lua`, `Thresholds.lua` and `Sources.lua` are generated from the WoW: Forever client's own tables (via wago.tools), by the scripts in `tools/`. They hold recipe reagents and outputs, sell prices, vendor buy prices (the list of vendor-sold reagents is from LibPeriodicTable, LGPL-2.1), the yellow and grey skill-up thresholds, and for recipes taught by an item, that item and the skill it needs. Orange and green thresholds are not bundled.

`Data/RecipeVendors.lua` lists which vendors sell a recipe, from What's Training? (MIT). Every line says "source: What's Training?, not seen in game" until CraftWise's own merchant recorder has seen that vendor sell it. `Data/DisenchantGuide.lua` is the Classic disenchant table from Disenchantry (MIT), used only where there are no measured samples and always labelled as a guide.

What is not bundled: required skills and sources for recipes the client tables do not cover, and trainer fees. Those are only recorded first-hand, when you open a trainer or a merchant.

Slash commands: `/craftwise debug` prints what is cached, `/craftwise market <itemID or link>` prints the prices recorded per auction house, and `/craftwise snapshot` saves a character snapshot (see [snapshot.md](snapshot.md)).
