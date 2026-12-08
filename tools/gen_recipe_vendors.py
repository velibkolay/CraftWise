#!/usr/bin/env python3
"""Generate CraftWise/Data/RecipeVendors.lua: which vendors sell a recipe, from What's Training?'s Forever tables (#302),
and how each recipe is learned for the Skill Planner (#25): learn skill, trainer fee, sources, faction, reputation,
Merchant's Favor and bind on pickup from the same tables, the teaching item's list price from the client's ItemSparse.

The vendor lists come from the installed What's Training? add-on (MIT License, Copyright (c) 2019, author Sveng),
its Crafting/Recipes/Camelot/<Profession>.lua files; they are read at generation time, never at run time (its
recipe tables live in its private add-on namespace and WT_API has no recipe functions). Zone names come from this
build's DB2 AreaTable via wago.tools, the same pinned client as the other Data/ files. NPC names, coordinates and
prices are in neither What's Training?'s tables nor the client's DB2 (the Creature table has no names), so there are
none here: only CraftWise's own merchant recorder knows them, and an unseen vendor shows as "NPC <id>".

Usage: python3 tools/gen_recipe_vendors.py <path to the What's Training? add-on folder> [--refresh | --offline]
  e.g. python3 tools/gen_recipe_vendors.py "C:/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns/WhatsTraining"
Run it after gen_recipes.py (it keeps only recipes that exist in Recipes.lua). Downloads are cached in tools/.cache/.
"""

import argparse
import json
import re
import sys
import urllib.error
from pathlib import Path

from gen_thresholds import BUILD, DATA, PRODUCT, ROOT, SOURCE_DATE, db2, write_lua

OUTPUT = DATA / "RecipeVendors.lua"
MIT = (
    "Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated\n"
    "documentation files (the \"Software\"), to deal in the Software without restriction, including without limitation\n"
    "the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to\n"
    "permit persons to whom the Software is furnished to do so, subject to the following conditions: The above copyright\n"
    "notice and this permission notice shall be included in all copies or substantial portions of the Software. THE\n"
    "SOFTWARE IS PROVIDED \"AS IS\", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE\n"
    "WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS\n"
    "OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR\n"
    "OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE."
)
FACTION = {"Alliance": "A", "Horde": "H"}
ENTRY = re.compile(r"^\s*\{ spell = (\d+),")
# How a recipe is learned (#25): What's Training?'s source words -> the letters of `how`.
HOW = {"trainer": "t", "vendor": "v", "drop": "d", "quest": "q", "world_object": "o", "crafted": "c"}
VENDOR = re.compile(r"\{ npc = (\d+), area = (\d+)(?:, faction = \"(\w+)\")?[^}]*\}")


def block(line, key):
    """The text inside `key = { ... }` of one recipe line (balanced braces), or ''."""
    start = line.find(key + " = {")
    if start < 0:
        return ""
    depth, i = 0, line.index("{", start)
    first = i
    while i < len(line):
        depth += {"{": 1, "}": -1}.get(line[i], 0)
        if depth == 0:
            return line[first + 1 : i]
        i += 1
    return ""


def read_tables(addon):
    """{spell: (teach item, [(npc, area, faction letter or None)])} from the Camelot recipe files."""
    folder = addon / "Crafting" / "Recipes" / "Camelot"
    if not folder.is_dir():
        raise ValueError(f"{folder} not found: pass the What's Training? add-on folder")
    found = {}
    for path in sorted(folder.glob("*.lua")):
        for line in path.read_text(encoding="utf-8").splitlines():
            match = ENTRY.match(line)
            teach = re.search(r"\bteach = (\d+)", line)
            vendors = block(line, "vendors")
            if not (match and teach and vendors):
                continue
            seen, listed = set(), []
            for npc, area, faction in VENDOR.findall(vendors):
                key = (int(npc), int(area), FACTION.get(faction))
                if key not in seen:
                    seen.add(key)
                    listed.append(key)
            if listed:
                found[int(match[1])] = (int(teach[1]), listed)
    return found


def int_field(line, key):
    match = re.search(r"\b" + key + r" = (\d+)", line)
    return int(match[1]) if match else None


def read_learn(addon):
    """{spell: {skill, fee, how, faction, rep, favor, bop, teach}} from the Camelot recipe files (#25)."""
    folder = addon / "Crafting" / "Recipes" / "Camelot"
    found = {}
    for path in sorted(folder.glob("*.lua")):
        for line in path.read_text(encoding="utf-8").splitlines():
            match = ENTRY.match(line)
            skill = int_field(line, "skill")
            if not match or skill is None or "creates = " not in line and "teach = " not in line:
                continue
            words = re.findall(r'"(\w+)"', block(line, "source"))
            how = "".join(sorted({HOW[w] for w in words if w in HOW}, key="tvdqoc".index))
            entry = {"skill": skill, "how": how}
            if "t" in how and int_field(line, "cost") is not None:
                entry["fee"] = int_field(line, "cost")
            head = line.split("vendors = {", 1)[0].split("quests = {", 1)[0]
            faction = re.search(r'\bfaction = "(\w+)"', head)
            if faction:
                entry["faction"] = FACTION.get(faction[1])
            rep = block(line, "reputation")
            if rep:
                nums = [int(n) for n in re.findall(r"(?<![\w.])(\d+)(?![\w])", rep)]
                entry["rep"] = nums[: len(nums) // 2 * 2]
            favor = int_field(line, "merchantFavor")
            if favor:
                entry["favor"] = favor
            if re.search(r"\bbound = true", line):
                entry["bop"] = True
            teach = int_field(line, "teach")
            if teach:
                entry["teach"] = teach
            found[int(match[1])] = entry
    return found


def version(addon):
    match = re.search(r"^## Version: (\S+)", (addon / "WhatsTraining.toc").read_text(encoding="utf-8"), re.M)
    return match[1] if match else "unknown"


def recipe_data_ids():
    text = (DATA / "Recipes.lua").read_text(encoding="utf-8")
    table = text.split("ns.RecipeData = {", 1)[-1].split("\n}", 1)[0]
    return {int(m) for m in re.findall(r"^\t\[(\d+)\] = ", table, re.M)}


def lua_learn(entry):
    parts = [f"skill = {entry['skill']}"]
    if "fee" in entry:
        parts.append(f"fee = {entry['fee']}")
    if entry["how"]:
        parts.append(f'how = "{entry["how"]}"')
    if entry.get("faction"):
        parts.append(f'faction = "{entry["faction"]}"')
    if entry.get("rep"):
        parts.append("rep = { " + ", ".join(str(n) for n in entry["rep"]) + " }")
    if entry.get("favor"):
        parts.append(f"favor = {entry['favor']}")
    if entry.get("bop"):
        parts.append("bop = true")
    if entry.get("price"):
        parts.append(f"price = {entry['price']}")
    return "{ " + ", ".join(parts) + " }"


def render(found, areas, wt_version, learn=None, factions=None):
    lines = [
        "-- Generated by tools/gen_recipe_vendors.py; do not edit.",
        "-- Which vendors sell a recipe (issue #302), from What's Training? " + wt_version + " by Sveng (MIT License,",
        "-- Copyright (c) 2019), Crafting/Recipes/Camelot/*.lua: recipe spell -> teaching item and vendors (NPC ID, area ID,",
        "-- faction). Zone names: wago.tools AreaTable, " + f"{PRODUCT} {BUILD}, {SOURCE_DATE}.",
        "-- NOT verified in game: CraftWise labels every entry \"source: What's Training?, not seen in game\" until its own",
        "-- merchant recorder has seen that NPC sell the item (then the recorded vendor wins). No coordinates, no prices.",
        "--",
    ]
    lines += ["-- " + part for part in MIT.splitlines()]
    lines += [
        "---@type string, table",
        "local _, ns = ...",
        "",
        "-- [recipeSpellID] = { item = teaching item ID, { npcID, areaID, \"A\" | \"H\" | nil }, ... }",
        "-- stylua: ignore",
        "ns.RecipeVendors = {",
    ]
    for spell in sorted(found):
        item, vendors = found[spell]
        parts = ", ".join(
            "{ %d, %d%s }" % (npc, area, f', "{faction}"' if faction else "") for npc, area, faction in vendors
        )
        lines.append(f"\t[{spell}] = {{ item = {item}, {parts} }},")
    lines.append("}")
    lines.append("")
    lines.append("-- [areaID] = zone name, for the areas above that the client names")
    lines.append("ns.RecipeVendorAreas = {")
    for key in sorted(areas):
        lines.append("	[%d] = %s," % (key, json.dumps(areas[key])))
    lines.append("}")
    if learn:
        lines += [
            "",
            "-- How each recipe is learned, for the Skill Planner (#25), from the same What's Training? tables. NOT verified in",
            "-- game: a trainer fee or skill CraftWise recorded at a trainer wins. skill = learn skill; fee = trainer fee",
            "-- (copper); how = t trainer, v vendor, d drop, q quest, o world object, c crafted; faction = the one side that can",
            "-- learn it; rep = { factionID, standing, ... } (any one pair met is enough: each side has its own faction); favor =",
            "-- Merchant's Favor it costs; bop = the teaching item binds on pickup; price = the teaching item's list price",
            "-- (copper, client ItemSparse BuyPrice, " + f"{PRODUCT} {BUILD}" + ") when a vendor sells it.",
            "-- [recipeSpellID] = { skill, fee, how, faction, rep, favor, bop, price }",
            "-- stylua: ignore",
            "ns.RecipeLearn = {",
        ]
        for spell in sorted(learn):
            lines.append(f"\t[{spell}] = {lua_learn(learn[spell])},")
        lines.append("}")
        lines.append("")
        lines.append("-- [factionID] = name (client DB2 Faction), for the reputation requirements above")
        lines.append("ns.RecipeLearnFactions = {")
        for key in sorted(factions or {}):
            lines.append("	[%d] = %s," % (key, json.dumps(factions[key])))
        lines.append("}")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("addon", type=Path, help="the What's Training? add-on folder")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--refresh", action="store_true", help="redownload the pinned sources")
    mode.add_argument("--offline", action="store_true", help="use cached sources only")
    args = parser.parse_args()
    options = {"refresh": args.refresh, "offline": args.offline}
    found = {spell: v for spell, v in read_tables(args.addon).items() if spell in recipe_data_ids()}
    if not found:
        raise ValueError("No vendor-sold recipes found; leaving existing generated output untouched")
    wanted_areas = {area for _, vendors in found.values() for _, area, _ in vendors}
    areas = {
        int(row["ID"]): row["AreaName_lang"]
        for row in db2("AreaTable", ("ID", "AreaName_lang"), **options)
        if int(row["ID"]) in wanted_areas and row["AreaName_lang"]
    }
    known = recipe_data_ids()
    learn = {spell: v for spell, v in read_learn(args.addon).items() if spell in known}
    teach = {v["teach"] for v in learn.values() if "teach" in v and "v" in v["how"]}
    prices = {}
    for row in db2("ItemSparse", ("ID", "BuyPrice", "VendorStackCount"), **options):
        item = int(row["ID"])
        if item in teach and int(row["BuyPrice"] or 0) > 0:
            prices[item] = int(row["BuyPrice"]) // max(1, int(row["VendorStackCount"] or 1))
    for v in learn.values():
        if v.get("teach") in prices:
            v["price"] = prices[v["teach"]]
    wanted_factions = {n for v in learn.values() for n in (v.get("rep") or [])[0::2]}
    factions = {
        int(row["ID"]): row["Name_lang"]
        for row in db2("Faction", ("ID", "Name_lang"), **options)
        if int(row["ID"]) in wanted_factions and row["Name_lang"]
    }
    write_lua(OUTPUT, render(found, areas, version(args.addon), learn, factions))
    print(f"Wrote {OUTPUT.relative_to(ROOT)}: {len(found)} vendor recipes, {len(areas)}/{len(wanted_areas)} area names, "
          f"{len(learn)} learn entries, {len(prices)} list prices, {len(factions)}/{len(wanted_factions)} factions")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, urllib.error.URLError) as error:
        sys.exit(f"error: {error}")
