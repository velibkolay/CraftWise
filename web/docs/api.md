# wow.velikopter.com API (#95)

The Worker in `web/` serves the public price API, takes uploads from the companion app (#94) and
serves the private API behind Cloudflare Access. Money is copper, times are Unix seconds, `day` is
`floor(t / 86400)` (UTC days, the same day number as `CraftWise/Market.lua`). JSON everywhere.

Errors are `{ "error": "<code>", "message": "<text>" }` with the HTTP status:

| Status | `error` | When |
|---|---|---|
| 400 | `bad_json`, `bad_shape`, `bad_query` | `bad_shape` names the field: `items["2589"]["<house>"].last.min: expected a non-negative integer` |
| 401 | `unauthorized` | bearer token missing, malformed, unknown or revoked |
| 403 | `forbidden`, `access_denied`, `bad_origin` | token lacks the scope; no valid Access login; cross-site change on `/api/me/*` |
| 404 | `not_found` | |
| 405 / 415 | `method_not_allowed` / `unsupported_media_type` | uploads need `POST` and `Content-Type: application/json` |
| 413 | `too_large` | body over the limit: split it |
| 429 | `rate_limited`, `write_budget` | wait `Retry-After` seconds |
| 503 | `access_not_configured`, `access_keys` | `ACCESS_AUD` not set; Access keys unreachable |

## Uploads (companion app)

`Authorization: Bearer cw_...` with a token created on the private page (`/me`, see "Private API").
A token has the scopes `public` (`POST /api/upload`, `GET /api/sync/market`) and/or `private` (`POST /api/private/upload`, `GET /api/sync/characters`, `GET /api/sync/watch`).
Only the token's SHA-256 is stored.

Rules for the companion:
- **Body at most 500,000 bytes**, 2,000 item/house entries and 5,000 item IDs in `names` +
  `itemInfo`. Split larger uploads into several requests (by items); each request is stored on its
  own (one D1 transaction). `houses` goes into every request.
- **Scope size (#232).** The addon records history (`raw`, `days`) for every reagent and output of the
  bundled recipes of every profession, about 2,700 items (about 1,400 before), at each house it scans.
  The limits above are unchanged: the companion's delta batches stay under 500,000 bytes and 2,000
  entries, so a first upload after the update is a few more requests (the 1,300 added items come with
  their `raw` points and up to 30 `days`), then the usual delta. Per added scope item and house an
  upload that changes it writes about 4 rows (see "What a row costs" below: price 1, point 1, daily
  aggregate 2), so about 5,000 more rows on a day with a scan at one house (an estimate from that cost table, not measured on D1); the budget default is 1,000,000.
- **Re-sending is safe.** Every write is idempotent: the same body again changes nothing. A failed
  request can simply be retried.
- **Send what changed.** Keep the last uploaded packed string per item and house (the entry strings in
  `CraftWiseMarketDB.items` change whenever the addon records something) and send only entries whose
  string changed since the last successful upload. Unchanged entries cost upload time and CPU.
- **429:** wait `Retry-After` seconds. `rate_limited`: at most 30 requests a minute per token.
  `write_budget`: today's D1 write budget is used up, or above 80% of it a request carries item
  info, names, sell prices or class names (see "Budget"); resume after 00:00 UTC.
- **Prices before item info.** Above 80% of the budget a request with item info or class names is
  refused as a whole, prices in it too. Send scans and prices first and `names`, `itemInfo`,
  `classNames` and `subclassNames` in requests of their own after them, so a refusal holds back
  only those.
- **413:** split the body and retry.
- Never upload `CraftWiseMarketDB.auctionator` (#90: Auctionator mixes houses; the site shows no
  prices of unknown houses).
- Leave out what the addon doesn't have (or send `null`). Nothing is filled in on the server.

### `POST /api/upload`: public market data

The body is a subset of `CraftWiseMarketDB` as the companion's Go readers (#93,
`companion/savedvars.MarketDB` with the decoded `market.Entry` values) marshal it to JSON, plus `v`:
`houses`, `connected`, `scans`, `items`, `names`, `itemInfo`, `classNames`, `subclassNames`. Other fields (`cut`, `auctionator`, `ledger`, ...)
are ignored on this endpoint.

```json
{
  "v": 1,
  "houses": {
    "H": { "kind": "faction", "faction": "Horde", "label": "Horde AH" },
    "N:BootyBay": { "kind": "neutral", "label": "Booty Bay" }
  },
  "scans": {
    "H": [ { "t": 1794400000, "kind": "full", "items": 1480, "lastOnly": 8520, "source": "auctionator" } ]
  },
  "names": { "2589": "Linen Cloth" },
  "itemInfo": { "2589": { "q": 1, "i": 132889, "c": 7, "s": 5, "t": 1794400000, "p": 13 } },
  "classNames": { "7": "Trade Goods" },
  "subclassNames": { "7": { "5": "Cloth", "9": "Herb" } },
  "items": {
    "2589": {
      "H": {
        "last": { "t": 1794400000, "min": 95, "qty": 400, "listings": 6 },
        "raw": [ { "t": 1794400000, "total": 400, "listings": 6, "m": 120, "tiers": [ { "price": 95, "qty": 10 }, { "price": 100, "qty": 40 } ] } ],
        "days": { "20768": { "lo": 90, "typ": 100, "hi": 140, "qtyMax": 500, "listMax": 7, "n": 4, "gone": 20 } }
      }
    },
    "15210:1017": {
      "CAMWOW EU4 Realm 8 PvP|N:BootyBay": { "last": { "t": 1794399400, "min": 25000, "qty": 1 } }
    }
  }
}
```

| Field | Source in the SavedVariables | Rules |
|---|---|---|
| `v` | | `1` |
| `houses` | `CraftWiseMarketDB.houses`: `realm`, `kind`, `faction`, `label` | Every house used in `scans` or `items` must be listed. Key `H`, `A` or `N:<Name>` (no realm, #382: the game hides the realm name from addons, and connected realms share their auction houses); an older companion may still send `<realm>\|H`, `<realm>\|A` or `<realm>\|N:<Name>` with a `realm` that must match the key, stored as before and read as the same house; faction houses carry `faction` (`H` = Horde, `A` = Alliance), neutral houses none. At most 20. |
| `connected` | `CraftWiseMarketDB.connected` (#366): `{ "<realm>": { "<other realm>": firstSeen } }` | Optional, an older companion only (#382: the addon records no pairs any more, nothing reads the table). The realm pairs a linked character of the player answered from, so the two realms share an auction house; the addon records them both ways, nothing else (no guessed or outside lists). Realm names 1 to 64 characters without `\|`, never a realm with itself, `firstSeen` a time as in `scans` (`t`). At most 20 realms and 20 other realms per realm; one invalid value refuses the request. A pair is stored once with the earliest time, whichever side sent it; sending a stored pair again writes nothing. The companion sends it in every request, like `houses`. |
| `scans` | `CraftWiseMarketDB.scans`: per house `t`, `kind`, `items`, `lastOnly`, `source` | `t` and `kind` (lower-case letters: `full`, `search`, `gear`) required. At most 200. Optional; drives "last scanned" per house. |
| `names` | `CraftWiseMarketDB.names` | Optional. Names as the client gave them. |
| `itemInfo` | `CraftWiseMarketDB.itemInfo` decoded (#92): `q` quality, `i` icon file ID, `c` class, `s` subclass, `t`, `p` vendor sell price per unit (#120, format 2; `0` = vendors don't buy it) | Optional. `t` is checked, not stored. `p` is missing in format 1 strings (older addon) and for items the client hasn't loaded yet. |
| `classNames` | `CraftWiseMarketDB.classNames` (#120): `{ "<classID>": name }`, the client's own (localized) names | Optional. IDs 0 to 65535, names 1 to 64 characters, no control characters. |
| `subclassNames` | `CraftWiseMarketDB.subclassNames` (#120): `{ "<classID>": { "<subclassID>": name } }` | Optional, as `classNames`; together at most 1,000 names per request. |
| `items[<item key>][<house key>]` | `CraftWiseMarketDB.items` decoded (`Market.lua` `DecodeEntry`) | Item key `"<itemID>"` or `"<itemID>:<suffixID>"`. At most 2,000 item/house entries per request. |
| … `.last` | `t`, `min`, `qty`, `listings`, `off` | `t`, `min`, `qty` required; `listings` (browse results have none) and `off` optional. |
| … `.raw[]` | `t`, `total`, `listings`, `m`, `tiers: [{ price, qty }]` | Scope items only. `t`, `total` required; at most 8 tiers, prices rising; at most 500 points. |
| … `.days` | `{ "<day>": { lo, typ, hi, qtyMax, listMax, n, gone } }` | Scope items only. At most 400 days. |

`names` and `itemInfo` together at most 5,000 item IDs per request. A field left out keeps the value
stored before; only items whose info changed are written (a sell price arriving for a known item is
such a change). A class or subclass name is written only when it differs from the stored one. An entry needs at least one of `last`,
`raw`, `days`. Times must lie between 2020-09-13 and now + 1 day.

How it is stored (schema: `web/migrations/`):
- `items`: one row per item: name, quality, icon, class, subclass and `sell_price` (#120,
  `0003_names_sell_price.sql`); `item_words` its search words. `item_classes` / `item_subclasses`: the
  client's class and subclass names, one row each.
- `prices`: one row per item and house: the latest `last` (an older one never replaces a newer one)
  and the cheapest tiers of the latest raw point.
- Random-suffix variants (`"<itemID>:<suffixID>"`) without raw points (#118, `0002_variants.sql`):
  packed per item, `variants` (one row per item and house, the latest `last` of every variant) and
  `variant_days` (one row per item, house and day, the `src` 0 day of every variant). A variant
  stays in `prices` / `daily` when its record has raw points or its stored `prices` row has a depth
  (a scope item). The read API merges both, so this is invisible to readers: per variant the newer
  `t` is current, a CraftWise aggregate wins a day, two `last` days are combined.
- `points`: the raw points, kept 30 days.
- `daily`: one row per item, house and day, kept forever. Scope items: CraftWise's own aggregate
  (`src` 1). Items outside the scope: built from `last` (`src` 0): lowest and highest minimum seen
  that day, most units and listings; no typical, no counts. A CraftWise aggregate always replaces a
  `src` 0 row, never the other way round, and replaces an older aggregate only when it covers at
  least as many points (`n`).

Response: `{ "ok": true, "received": { "houses", "scans", "items" (item IDs with names or info), "classNames" (class and subclass names), "prices" (item/house entries), "points", "days" }, "itemsChanged", "rowsWritten" }`.

The companion keeps what it sent (state file) and sends a class or subclass name only when it is new
or changed, and an item's name and info only when one of them changed (the read time `t` alone is no
change), so after the first upload names and sell prices cost no writes.

### `GET /api/sync/market`: the merged market for a second machine (#238)

For the companion of a second PC or Mac (#237): everything the uploads of **every** machine stored,
in the shape of the `POST /api/upload` body above, so the companion turns it into `Market.lua`'s
packed entry strings with the same `market.Encode` it uses elsewhere. Both machines scan the same
house; the site is where their scans meet, so a price recorded on one machine shows on the other.

`Authorization: Bearer cw_...`, scope **`public`** (the market data is public anyway; the token the
companion uploads with works). Not behind Cloudflare Access. `GET` only.

| Query | Meaning |
|---|---|
| `since` | Unix seconds, default `0` (everything). Entries whose stored data changed at or after it. |
| `cursor` | The `next` of the previous page, with the same `since`. Omit on the first request. |
| `limit` | Entries per page: price rows and packed-variant rows, default 200, at most 500. A page is also cut when its estimated size passes about 400 KB, so a page can hold fewer. |

Response: `v`, `houses` (every house, on every page), `names` and `itemInfo` (of the items on the
page), `items[<item key>][<house key>] = { last, raw, days }`, and on the **first page** (no
`cursor`) `scans` (the newest 200), `classNames` and `subclassNames`; plus

- `next`: the `cursor` of the next page, `null` on the last one.
- `until`: what to send as `since` the next time (the server's clock minus 60 s, so a write that was
  still running during this download comes back next time; re-sent entries are harmless). Take it
  from the last page.

Walk: `GET ?since=S`, then `GET ?since=S&cursor=<next>` until `next` is `null`, then store `until`.
The first download is `since=0`: a few dozen requests for a house with ~2,700 scope items and its
last-only entries (the 30 requests a minute per token apply: `429 rate_limited`, wait `Retry-After`).

What an entry holds:
- `last`: the newest observation of the house, whichever machine made it (an older upload never
  replaces a newer one), `off` as stored.
- `raw`: the stored points of the last 48 h (`RAW_SECONDS` in `Market.lua`) of every machine, tiers
  as stored (`[{ price, qty }]`).
- `days`: CraftWise's day aggregates (`src` 1) of the last 30 days (`KEEP_DAYS`), `{ "<day>": {...} }`.
  Days built here from `last` (`src` 0) are never sent: the addon builds those itself.
- Items outside the scope: `last` only, as the addon keeps them. Random-suffix variants
  (`"<itemID>:<suffixID>"`) are separate entries, `last` only unless they are scope items.
- An entry that changed is sent whole, not only the changed part. Nothing is computed or filled in.

What counts as a change (`prices.updated`, `0005_sync.sql`): a newer `last` or a changed `off`, a new
raw point (also an old one a machine uploads late, such as the first sync of a machine's history), a
new or changed CraftWise day aggregate, a changed variant. An upload that changes nothing changes
nothing here. Item info alone (a new sell price) comes with the item's next changed entry; the first
download has every item that has a price.

Same day, two machines: each records that day's aggregate (`lo`, `typ`, `hi`, `n`, ...) from its own
scans. The site keeps **one** aggregate per item, house and day: the one that covers more points
(`n`), on an equal `n` the later upload. The other machine's scans of that day still show in `raw`
(48 h) and in `last`, but its aggregate is not blended in: it can't be rebuilt without guessing
(`typ` and `gone` follow the addon's own rules). So every day either machine recorded is there,
from the machine that scanned that day most. Tests: `web/test/sync.test.ts`.

Cost: reads only; the token's rate-limit row is the one write per request (not counted in `usage`).
A delta reads the changed price rows through the index `prices_updated` plus their points and days,
and the packed variants table whole (one row per item and house).

### `GET /api/sync/watch`: the watch list changes (#244)

The watch list of the other machine and of the site's favourites for the companion, to put into
`CraftWiseSync.watch` and `.watchGone` (`docs/companion.md`; the addon merges them at login with the same rule).
`Authorization: Bearer cw_...`, scope **`private`**. Not behind Cloudflare Access. `GET` only.
`Cache-Control: private, no-store`.

| Query | Meaning |
|---|---|
| `since` | Unix seconds, default `0` (everything). The items whose row changed (`watch.updated`, the database clock) at or after it. |

```json
{ "v": 1, "watch": [ { "i": 2589, "t": 1794399000 }, { "i": 4306, "t": 1794399100, "d": true } ], "until": 1794400200 }
```

`watch`: one entry per changed item in the shape of the upload (`t` = when the item was watched or unwatched,
`d: true` = unwatched, a tombstone), in the order the rows changed. The receiver merges them with the rule above,
so repeating or reordering answers is harmless. `until`: what to send as `since` the next time (server clock minus
60 s, so a change that was still being written comes back next time). There is no paging: the table holds one row
per item the player ever watched (at most a few thousand). The 30 requests a minute per token apply. Reads only.
Tests: `web/test/watch.test.ts`.

### `GET /api/sync/characters`: the other machine's characters (#242)

The second half of the two-machine sync (#237): the private character data of **every** machine, for the
companion of the other one to put into `CraftWiseSync.chars` (`docs/companion.md`, shown by #243). What a
companion uploaded with `POST /api/private/upload`, as stored: the characters list, the latest documents, the
newest ledger entries and craft days.

`Authorization: Bearer cw_...`, scope **`private`** (this is private data, unlike the market download).
Not behind Cloudflare Access. `GET` only. `Cache-Control: private, no-store`.

| Query | Meaning |
|---|---|
| `since` | Unix seconds, default `0` (everything). Characters whose stored data changed (`uploaded`, below) at or after it. |
| `cursor` | The `next` of the previous page, with the same `since`. Omit on the first request. |
| `limit` | Characters per page, default 5, at most 20. A page is also cut when its documents pass about 3 MB, so a page can hold fewer (at least one). |
| `notMachine` | A machine name: leaves out the characters that machine uploaded (the companion sends its own name; at most 64 characters). |
| `ledgerSince` | Unix seconds: the ledger entries to send, default 30 days back, never more than 90 days back. |

Response:

```json
{
  "v": 1,
  "characters": {
    "CAMWOW EU4 Realm 8 PvP-Mage Alt": {
      "machine": "Mac",
      "uploaded": 1794400100,
      "info": { "realm": "CAMWOW EU4 Realm 8 PvP", "name": "Mage", "faction": "Horde", "race": "Orc", "class": "Mage", "level": 12, "t": 1794400000 },
      "snapshot": { "t": 1794400000, "data": { "v": 1 } },
      "auctions": { "t": 1794400050, "data": { "active": [], "sold": [] } },
      "fishing": { "t": 1794400040, "data": { "days": 90, "catches": 12 } },
      "ledger": [ { "t": 1794399000, "k": "ahbuy", "i": 2589, "q": 20, "m": 2000, "w": "CAMWOW EU4 Realm 8 PvP|H", "n": "Linen Cloth" } ],
      "crafted": [ { "r": 2575, "d": 20261114, "n": 3, "i": 3, "p": 150, "k": 3, "a": 12.5 } ]
    }
  },
  "next": null,
  "until": 1794400200
}
```

- `machine`: who uploaded the character: the companion's machine name (header `X-CraftWise-Machine` of the
  private upload, 1 to 64 characters), else the name of the token it uploaded with. `null` for a character last
  uploaded before this endpoint existed (`0007_character_machine.sql`); the next upload from its machine sets it.
- `uploaded`: server time of the last change of the character's stored data (a newer snapshot, auctions or
  fishing document, a new ledger entry, a new or changed craft day; the database triggers of
  `0007_character_machine.sql` set it, so re-sending the same data changes nothing). A character uploaded before
  the migration has its snapshot time.
- `info`: the characters list row (from `snapshot.char`); `snapshot`, `auctions`, `fishing`: the stored documents
  with their time `t`, exactly as uploaded (missing = never uploaded).
- `ledger`: the entries of the last 30 days (`ledgerSince`), at most 2,000 newest, oldest first, in the upload's
  field names (`t`, `k`, `i`, `q`, `m`, `w`, `n`). `crafted`: the craft log days of the last 30 days, in the
  upload's field names (`r`, `d`, `n`, `i`, `p`, `k`, `a`). Older ledger and craft days stay on the site (`/me`).
- A character always comes whole; the receiver replaces what it had.
- `until`: what to send as `since` the next time (server clock minus 60 s, so an upload that was still running
  during this download comes back next time; a repeated character is harmless). Take it from the last page.

Walk: `GET ?since=S`, then `GET ?since=S&cursor=<next>` until `next` is `null`, then store `until`. The cursor
holds the last character's key (base64url), so a character that changes during the walk is read again by the next
download. The 30 requests a minute per token apply (`429 rate_limited`).

Cost: reads only (the token's rate-limit row is the one write per request). The body is built from the stored
document texts without parsing them. Tests: `web/test/syncchars.test.ts`.

### `POST /api/private/upload`: private data

```json
{
  "v": 1,
  "snapshots": { "CAMWOW EU4 Realm 8 PvP-Velikopter Tanner": { "t": 1794400000, "data": { "v": 1, "t": 1794400000, "char": { "name": "Velikopter" } } } },
  "auctions":  { "CAMWOW EU4 Realm 8 PvP-Velikopter Tanner": { "t": 1794400000, "data": { "active": [], "sold": [] } } },
  "fishing":   { "CAMWOW EU4 Realm 8 PvP-Velikopter Tanner": { "t": 1794400000, "data": { "days": 90, "catches": 12 } } },
  "ledger": [ { "t": 1794399000, "c": "CAMWOW EU4 Realm 8 PvP-Velikopter Tanner", "k": "ahbuy", "i": 2589, "q": 20, "m": 2000, "w": "CAMWOW EU4 Realm 8 PvP|H", "n": "Linen Cloth" } ],
  "watch": [ { "i": 2589, "t": 1794399000 }, { "i": 4306, "t": 1794399100, "d": true } ]
}
```

| Field | Source | Rules |
|---|---|---|
| `snapshots[<char key>]` | `CraftWiseDB.snapshots[<char key>]` (`docs/snapshot.md`) as `data`, its `t` as `t` | |
| `auctions[<char key>]` | `CraftWiseMarketDB.auctions.chars[<char key>]` as `data`; `t` = when the companion read the file | |
| `fishing[<char key>]` | the fishing summary (`snapshot.fishing` and `snapshot.fishingZones`) as `data` | |
| `ledger[]` | `CraftWiseMarketDB.ledger.entries[]` as they are (`t`, `c`, `k`, `i`, `q`, `m`, `w`, `n`, `l`) | `t`, `c`, `k` required. At most 5,000 per request. The link `l` is checked, not stored. |
| `crafted[]` | `CraftWiseDB.crafted` (#205, #266: `chars[<char key>][<recipe spell ID>].days[<YYYYMMDD>]`) as one row per character, recipe and day: `{ "c": char key, "r": recipe spell ID, "d": day as YYYYMMDD, "n": crafts, "i": items, "p": profit, "k": priced crafts, "a": active seconds }` | `c`, `r`, `d`, `n` required (`n` 1 or more, `d` a local day 2020..2100). `i`, `p`, `k`, `a` only when the addon recorded them (it stores a day as the list `{ crafts, items, profit, known, active }` and starts it at `{ 0, 0, 0, 0 }`, so the companion treats a 0 in items, profit or known as not recorded; older days have no profit or time): `p` is the estimate recorded at craft time in copper, may be negative, an integer; `k` at most `n`; `a` 0 to 86,400. At most 5,000 per request. The undated `before` seed and the folded `earlier` totals are not sent. |
| `watch[]` | the **changes** of the addon's item watch list (#165, #244: `CraftWiseDB.watch` `{ [itemID] = Unix time it was watched }` and its tombstones `CraftWiseDB.watchGone` `{ [itemID] = Unix time it was unwatched }`) as `{ "i": itemID, "t": time }`, with `"d": true` for an unwatch | Merged per item with the stored list (below), **never a replacement** of it: absent, `null` or `[]` = no changes. `i` an item ID of 1 or more, `t` a time (as everywhere), `d` `true` or `false` (default `false`), at most 1,000 per request, a repeated `i` counts once (the newest change, a tie to "watched"). |

- Character key `"<realm>-<name> <surname>"` (or `"<realm>-<name>"`, #77). At most 50 per section.
- `auctions[<char key>].data` may carry `trimmed` (#372): the number of the oldest finished records the
  companion left out of `list` to keep the document under 400,000 bytes. Absent = the list is whole.
  The server stores it as sent and does not read it.
- Each document (`data`, an object) at most 450,000 bytes as JSON. A document replaces the stored
  one only when its `t` is newer. The characters list takes name, realm, faction, race, class and
  level from `snapshot.char`.
- Ledger entries are stored once: identical entries (same second, character, kind, item, quantity,
  money and place) are numbered in list order, so both of two identical vendor sales are kept and
  sending the log again adds nothing. Kept forever.

Craft log (#266): the companion sends the days whose row changed since it last sent them (a hash per
character, recipe and day in its state file), as `crafted[]`. The Worker stores them in `crafted`
(`0006_crafted.sql`, primary key character + recipe + day, no other index), kept forever: the addon folds days
older than 90 into undated totals, the site keeps every day it received. A row is written only when its `n`
is larger than the stored one (a day's craft count only grows), so re-sending a day, or an older copy of the
file, writes nothing; a new day or more crafts write one row. `GET /api/me/crafted` reads them (Private API).
Both machines (#237) send their own characters' logs the same way. The page `/me/crafted` (`site/crafted.ts`,
`site/lib/craftedlog.ts`) shows crafts and estimated profit per recipe for today, the last 7 days (today and the
six before) and in total, the active time and the profit per active hour, with the same wording as the addon:
the profit is the estimate recorded at craft time, not money received. A period without a recorded profit or
time shows a dash; a `*` marks a profit that misses crafts without a price.

Watch list (#165, two-way since #244): one list for the site's owner (like the characters and the ledger), stored
in `watch` (one row per item: `added`, `removed`, `updated`; `0004_watch.sql`, `0008_watch_merge.sql`). Every
change comes from one of three places, the addon of a machine (through the companion), the other machine, or the
site's favourites, and they are **merged per item**, so adding on the PC, removing on the Mac and adding on the
site converge whatever the order they arrive in:

- the item's state is the time of its newest change and whether that change was a watch or an unwatch (a
  tombstone: `removed` is kept, otherwise the machine that didn't see the removal would add the item back);
- the newest change wins; on the **same second "watched" wins** (an item is never lost to a tie);
- a change that doesn't win writes nothing, so re-sending costs no writes (the upsert's `WHERE`).

The companion sends only the changes that win over what it last sent (`watchSent` in its state file: per item the
time of the state the site has, negative for unwatched, also filled from what it downloaded, so a change that came
from the site isn't sent back), newest first, at most 1,000 to a request. An older companion that still sends its
whole list (no `d`) only adds items now; it can no longer remove any. The site's own change (`POST /api/me/watch`,
below) uses the server's clock, and one second after the item's last change when that is later, so a click always
wins over what was there. `GET /api/sync/watch` gives the merged list back to the companion of every machine.

The machine (#242): the header `X-CraftWise-Machine` (the companion's `machine` setting, 1 to 64 characters; else
the token's name is used) is stored in `characters.machine` for every character the upload carries, and
`characters.uploaded` (the time of the last real change) is set by database triggers, so re-sending writes
nothing. `GET /api/sync/characters` gives both to the other machine (above). One more row is written per
character and change (at most one a second).

Response: `{ "ok": true, "received": { "snapshots", "auctions", "fishing", "ledger", "crafted", "watch" }, "rowsWritten" }`.

## Public read API

`GET` only, `Cache-Control: public, max-age=60`. House keys in URLs are URL-encoded.

| Endpoint | Returns |
|---|---|
| `/api/houses` | `{ houses: [{ key, realm, realms, keys, kind, faction, label, lastScan, lastFullScan, lastFullScanItems }] }`, faction houses first. Connected realms are one house (#366), see below |
| `/api/scans?limit=20&house=<key>` | `{ scans: [{ house, label, t, kind, items, lastOnly, source }] }`, newest first (limit 1..100, kept 90 days) |
| `/api/items?q=<text or item ID>&limit=20` | `{ query, items: [{ id, name, quality, icon, class, subclass, className, subclassName, sellPrice, prices: [{ house, label, suffix, t, min, qty, listings, off, listed }] }] }`. Every word of `q` matches the start of a word of the name (`lot` finds Purple Lotus); "of", "the" and the like are ignored; at least 2 letters. |
| `/api/items/<id>?days=90&hours=48` | `{ id, item, markets: [...] }`, one market per house (and random suffix), see below; `item` as in `/api/items` without `prices` |
| `/api/movers?house=<key>&limit=10` | `{ house, label, computedAt, up: [...], down: [...] }`, see below |
| `/api/categories?house=<key>` | `{ house, label, lastScan, computedAt, categories: [{ class, subclass, className, subclassName, items }] }`: items priced at the house (no random suffix) per item class and subclass; `class` and `subclass` are `null` for items without item info yet |
| `/api/browse?house=<key>&class=<id>[&subclass=<id>]`, `...&q=<text>`, `...&ids=<id>,<id>` | `{ house, label, lastScan, today, more, items: [...] }`, the site's item list (#97), see below |

### One house per slot (#382, was connected realms #366)

The game stopped telling addons the realm name on 20 Nov 2026, and the connected realms of a group share their
auction houses (the Horde AH of Realms 4, 6 and 8 showed the same lowest price on all 327 items compared). A
house is `H`, `A` or `N:<Zone>`. Rows uploaded before have `<realm>|H` and the like. The read API treats every
row of one slot as one house, whatever the realm; the stored rows stay per house key (nothing is migrated, no
D1 migration was added). The `connected` table of #366 is no longer read:

- A faction house joins the faction house of the same faction (Horde with Horde; **opposite factions never
  merge**) and a neutral house joins the neutral house of the same zone (`N:Gadgetzan` with `N:Gadgetzan`). A
  faction house never joins a neutral one.
- A group is one entry of `/api/houses`: `key` is the realm-less member when there is one, else the member key
  that sorts first; `keys` all member keys, `realms` the realm names of the old rows (empty for new ones),
  `label` e.g. `Horde AH`, `lastScan` the newest of its members.
- `house=<key>` in every endpoint takes any key of a group. `/api/scans?house=` lists the scans of all members
  (each with its own `house` key).
- Per item and suffix the newest `last` wins and the newest depth stays. Daily rows merge as Market.lua merges
  entries: a CraftWise aggregate beats a day built from `last`, of two aggregates the one with more points (`n`)
  wins, two `last` days combine (lowest `lo`, highest `hi`, most units and listings). Raw points are the union by time.
  The top movers use the merged days and prices.
- `GET /api/sync/market` is not grouped: it sends house keys as uploaded; the companion maps them to realm-less ones and merges them, newest entry wins (#382).

A market of `/api/items/<id>`:

```json
{
  "house": "CAMWOW EU4 Realm 8 PvP|H", "label": "Horde AH", "kind": "faction", "lastScan": 1794400000, "suffix": 0,
  "current": { "t": 1794400000, "min": 150, "qty": 300, "listings": 4, "off": null, "listed": true },
  "depth": { "t": 1794400000, "total": 300, "tiers": [{ "price": 150, "qty": 20 }, { "price": 160, "qty": 280 }] },
  "typical": { "status": "ok", "price": 100, "days": 5 },
  "days": [{ "day": 20764, "src": "craftwise", "lo": 95, "typ": 100, "hi": 120, "qtyMax": 100, "listMax": 5, "n": 2, "gone": null }],
  "raw": [{ "t": 1794400000, "total": 300, "listings": 4, "m": null, "tiers": [{ "price": 150, "qty": 20 }] }]
}
```

- `current`: the latest observation; `listed` false when a later full scan didn't list the item or
  the latest raw point had no units (`Market.lua` `M.Current`).
- `depth`: cheapest tiers of the latest raw point (scope items only, else `null`).
- `typical`: as `Market.lua` `M.Typical`: median of the daily typical of the last 3 days, rounded
  down; `too_little_history` below 2 such days, `no_data` without any data. Items outside the scope
  have no daily typical, so their typical is always `too_little_history`.
- `days`: the last `days` days (7..3650), `src` `craftwise` (the addon's aggregate) or `last` (built
  from observations, see above). `raw`: points of the last `hours` hours (0..720).

Top movers (`up` / `down`, at most 25 each, `limit` 1..25): items of one house whose current lowest
price is furthest above / below their typical price, as
`{ item, suffix, name, quality, icon, t, min, qty, listings, typical, typicalDays, change }` with
`change = (min - typical) / typical`. Only items with a typical price (at least 2 of the last 3 days
of CraftWise history) and a listed price seen in the last 2 days. `qty` and `listings` come with
every price: a jump at a thin market is no trend. Cached in D1 until the house's next scan or the
next UTC day.

`/api/browse` takes exactly one of `class` (an item class ID, or `none` for items without info; optionally
`subclass`), `q` (as `/api/items`, at most 50 items) or `ids` (at most 100 item IDs, the site's favourites: the browser's own plus, behind Access, the watch list from `/api/me/watch`, #165, #244; with that list the site's star writes to it through `POST /api/me/watch`). Each
item: `{ id, name, quality, icon, class, subclass, className, subclassName, sellPrice, current, depth, typical, days }` with `current`, `depth` (#466) and `typical` as on
`/api/items/<id>` (house of the request, suffix 0; `current` `null` when the house has no price) and `days` the
daily rows of the last 9 days (`{ day, src, lo, typ, hi, qtyMax }`), enough for a 24 h and a 7 day change and a
7 day sparkline. At most 500 items (`more: true` beyond). The class index behind `/api/categories` and
`class=` reads one row per priced item and its info, so it is cached in D1 like the top movers (until the house's
next scan or the next UTC day); a browse then reads about 10 rows per item.

Names and sell prices (#120): `className` / `subclassName` are the client's own names as the addon
recorded them (`C_Item.GetItemClassInfo` / `GetItemSubClassInfo`), `null` where none was uploaded yet (the site
then shows Blizzard's enum identifier from `site/lib/enums.ts`, or "Subclass N"). `sellPrice` is what a vendor pays
for one unit (`C_Item.GetItemInfo`'s sellPrice), `0` when vendors don't buy the item, `null` when not known yet. The
names are read on every request (a few dozen rows), not cached with the class index.

### Recipe data and crafting profit (#143)

`GET /data/recipes.json` is a static asset (no Worker, no D1): the addon's bundled recipe data, written by
`tools/gen_site_recipes.lua` from `CraftWise/Data/Recipes.lua`, `Sources.lua` and `Vendor.lua` (format in the tool's
header; each file's source and licence header is carried in `sources`). The list page loads it when a list holds
recipe items (item class 9, or an item `teach` knows) and the item page always; both then price the products and
reagents through `/api/browse?ids=` (100 IDs per request, at most three at a time, each item fetched once per page
view). The maths is `site/lib/recipes.ts` (tested in `test/recipes.test.ts`):

- Reagent: per unit the Horde AH's typical price, else its lowest listing while listed, or the bundled vendor buy
  price when that is cheaper (or the only one).
- Product: one unit on the Horde AH (typical, else lowest) after the 5% cut, or what a vendor pays when that is
  more (`sellPrice`, else the bundled sell price), times the output quantity (mean yield), rounded down. Without a
  Horde AH price the product has no value ("no AH price", sorted with the unknowns), even when a vendor buys it: the
  breakdown shows the vendor price only as a floor ("a vendor pays X: at worst a loss of Y").
- Thin market: a price from the lowest listing (no typical price yet) shows the units and listings behind it in the
  breakdown; when the product's price rests on 1 or 2 listings or fewer than 5 units the profit carries a "thin"
  marker. The maths is the same.
- Profit per craft = product - reagents; unknown when any reagent or the product has no price (nothing is filled
  in); none for spells that make no item (enchants). Pays back = the recipe's AH price (typical, else lowest) /
  profit, rounded up, only when the profit is positive.
- Recipe items missing from `Sources.lua` (no usable required skill in the client, see its header) show "no data".

#### Crafts view and vendor check (#185)

`/crafts` (static page `public/crafts/index.html`, script `site/crafts.ts`, logic `site/lib/crafts.ts`) lists every
spell of `recipes.json` that makes an item, with the product, profession, reagent cost, AH sale, vendor sale, profit
and vendor profit. Same definitions as the addon (`vendorCheck` in `site/lib/recipes.ts`):

- Product name (#271): the item's name from the AH scans; when the item was never scanned, the recipe's own name from
  `recipes.json` `names` (the client's spell name, shown in italics with a tooltip). No name at all stays "Item <id>".
- Vendor sale = the product's vendor sell price (`sellPrice` from the API, else the bundled `sell`) x output
  quantity, rounded down; no price (vendors don't buy it, or not known) gives no value.
- Vendor profit = vendor sale - reagent cost (each reagent where it is cheaper, AH or vendor). Needs no AH price for
  the product; unknown when a reagent has no price.
- Loop: every reagent has a bundled vendor buy price and vendor sale - cost at vendor prices > 0. Needs no AH price.

Filters: profession, product name, "Profit when sold to a vendor" (vendor profit > 0), "Loops only" and, when
`/api/me/characters` answers (Access login), "Known recipes": the recipe spell IDs in `professions[].known` of the
characters' snapshots (docs/snapshot.md), and "My professions": every recipe of the skill lines in `professions[].line`,
learned or not (`mine=1` still reads as `known=1`). A craft the characters know shows `known` in the Pays back
column; one they don't shows a dimmed name and an "unlearned" tag, but only where a snapshot lists that profession's
recipes (`cached` not false), otherwise nothing is assumed. Only the prices of the filtered crafts are fetched (`/api/browse?ids=`).
Profit % = profit / reagents cost, Vendor profit % = vendor profit / reagents cost; null when the cost is unknown or 0
or the profit is unknown (sorted last in both directions; ties by absolute profit, then name).
URL: `?prof=<skill line>&q=&vendor=1&loops=1&known=1&myprof=1&sort=&dir=&p=` (`sort` also takes `pct`, `vpct`, `recipe`,
`payback`).

Recipe cost and payback (#263), the same idea as the addon's recipe payback (#219: "Recipe cost", "paid back"):

- **Recipe** = what learning the craft costs, from the cheapest first-hand source, with the source shown:
  `known` (a character's snapshot lists the spell: cost 0, needs the Access login), the recipe item's bundled vendor
  buy price (`vendor`), or its Horde AH price (`AH`: typical, else lowest, as everywhere). The cheaper of vendor and AH
  wins. The recipe item is the one `teach` maps to the spell. No recipe item, or neither a vendor nor an AH price:
  `unknown`. Trainer fees are recorded by the addon (`Trainer.lua`) but no upload or bundled file carries them, so a
  trainer recipe is `unknown`; nothing is guessed.
- **Pays back after** = ceil(recipe cost / profit per craft) crafts (the recipe list's `paysBack`), at least 1. The
  profit is the vendor profit when "Profit when sold to a vendor" is ticked, else the AH profit (the header tooltip and
  the footer text say which). `known` shows `known` (0 crafts), a craft that makes no profit with that basis shows
  `never`, an unknown cost or profit shows a dash. Both columns sort; unknowns last in both directions, `never` after
  every number.
- Only the recipe items of the filtered crafts are fetched (`/api/browse?ids=`), the same requests as the prices.

A Recipe list of 158 items needs about 300 more item IDs, so 3 to 4 browse requests (about 10 rows read per item).

## Private API (`/api/me/*`, Cloudflare Access)

Behind the Access app for `/me*` and `/api/me/*`. The Worker also checks the Access token
(`Cf-Access-Jwt-Assertion`: RS256 signature against
`https://velikopter.cloudflareaccess.com/cdn-cgi/access/certs`, issuer, audience `ACCESS_AUD`,
expiry), so the private data stays closed if the Access app is missing or misconfigured. `POST` and
`DELETE` need an `Origin` header of the site itself. `Cache-Control: private, no-store`.

| Endpoint | |
|---|---|
| `GET /api/me` | `{ email }` of the Access login |
| `GET /api/me/characters` | `{ characters: [{ key, realm, name, surname, faction, race, class, level, snapshotT, auctionsT, fishingT }] }` |
| `GET /api/me/characters/<char key>` | `{ key, snapshot, auctions, fishing }`, each `{ t, data }` or `null` |
| `GET /api/me/watch` | `{ watch: [{ item, added }] }`, the watch list (#165, #244), newest first (`added` = when it was watched). Unwatched items (tombstones) are left out. Empty before the first upload or when nothing is watched. |
| `POST /api/me/watch` | body `{ "item": 2589, "on": true }` → `{ item, on, rowsWritten }`: the site's favourite star (#244) watches or unwatches the item now, merged like every other change (a login with an e-mail and the site's `Origin`; one row written, none when the item is in that state already). |
| `GET /api/me/ledger?char=<key>&since=<t>&limit=500` | `{ entries: [{ char, t, kind, item, qty, money, place, name }] }`, newest first (limit 1..5000) |
| `GET /api/me/crafted` | `?char=<key>&since=<YYYYMMDD>`: the craft log (#266), `{ rows: [[char, recipe, day, n, items, profit, known, active], ...], more }`, oldest day first (then character, recipe), at most 30000 rows (`more` = ask again with `since` of the last day). `null` = not recorded |
| `GET /api/me/usage` | `{ day, rowsWritten, uploads, budget, softBudget, dbBytes }`: today's D1 writes against the budget (`WRITE_BUDGET`) and its soft limit (80%), and the database size |
| `GET /api/me/tokens` | `{ tokens: [{ id, prefix, name, scopes, created, createdBy, lastUsed, revoked }] }` |
| `POST /api/me/tokens` | body `{ "name": "Companion PC", "scopes": ["public", "private"] }` (scopes default to both) → `201 { id, token, prefix, name, scopes, created }`. The token is shown only here. At most 20 active tokens. |
| `DELETE /api/me/tokens/<id>` | revokes it at once |

`GET /me` (also `/me/` and `/me/index.html`) serves the private page (#98, `public/me/index.html` with
`site/me.ts`) after the same check, with the pages' security headers and `Cache-Control: private, no-store`;
`/me/<page>` (also with `/` or `/index.html`) serves `public/me/<page>/index.html` the same way when that
page exists, e.g. `/me/crates` (#129, Waylaid crates and Merchant's Favor, `site/crates.ts`) and `/me/fishing`
(#128, where to fish, `site/fishing.ts`); other paths under `/me/` answer 404. The pages hold no data: they
read everything above from `/api/me/*` and item names, qualities and prices from `/api/browse?ids=`.

The fishing page works in the browser (`site/lib/fishing.ts`, tested in `test/fishing.test.ts`) from the
character's fishing document and the Horde AH's prices; the Worker only serves both:
- Values a catch again from the snapshot's item lists (docs/snapshot.md "Item lists"): per item the Horde AH's
  typical price, else its lowest listing while listed, after the 5% cut, unless the vendor price in the list is
  more (as `ns.GetSellValue`); containers by the contents value in the list; an item without a Horde AH price
  today at the value the snapshot used. Without item lists (older addon or companion) it shows the snapshot's
  figures.
- Measured per hour = own timed catches per hour in that row (`timed`, `minutes`) x the value per catch now,
  only from `fishingZones.ownMin` timed catches on (default 50); below that "too few timed".
- Expected per hour (#136, the default ranking) = the value per catch now x the character's catch rate: timed
  catches per hour over the whole log from `fishing.waters` (an older upload without it: the spots, when
  `moreSpots` is missing), per water type from `ownMin` timed catches on, else the overall rate. A zone takes
  the water mix of its own catches (`compare[].waters`, else open water when the log has no catch of unknown
  water), mixed by time per catch (n / Σ nᵢ / rateᵢ); a zone without own catches takes the overall rate. Below
  `ownMin` timed catches overall there is no rate and the ranking falls back to value per catch.
- Own catches against the reference (`fishingZones.compare`): each item's share of own catches (hits / n) with
  its 95% Wilson interval, the reference's share (count / loots), the difference, marked when the reference's
  share lies outside the interval; value per catch from both, priced the same way. Own data is the primary
  number from `ownMin` catches on (or without a reference), the reference otherwise; the other is shown as
  comparison. Fewer than `ownMin` catches is a small sample: marked, and ranked after the others.

## Budget (free plans) and retention

Limits that shape the design: Workers Free 10 ms CPU per request; D1 Free 100,000 rows written and
5 million rows read per day (every index entry counts as a row), 500 MB per database, 50 queries
per request (a batch counts as one), 100 bound parameters per statement. The design still fits
Free, although the account is on Workers Paid since 2026-11-12 (#145).

**Write budget (#145).** The Worker var `WRITE_BUDGET` (`wrangler.jsonc` `vars`) caps the rows
CraftWise writes a day; a missing or invalid value (not a whole number from 1 to 1,000,000) means
1,000,000. `GET /api/me/usage` reports it.

| Plan | D1 writes | `WRITE_BUDGET` |
|---|---|---|
| Workers Paid (current) | no daily limit; 50 million rows a month included, then $1 per million | `1000000` (default): effectively no limit, at most 30 million a month, so it never costs extra |
| Workers Free | 100,000 rows a day for the whole Cloudflare **account**, shared by every D1 database on it: Hivemind uses D1 on the same account | `30000`, leaving 70,000 for the others |

On Free, when the account reaches 100,000, every D1 database on it (Hivemind's too) refuses writes
until 00:00 UTC; on 2026-11-12 CraftWise's old fixed cap of 90,000 did exactly that.

Two levels, both `429 write_budget` with `Retry-After` until 00:00 UTC:
- **Soft limit, 80% of the budget:** a public upload that would write item info, names, sell prices
  or search words (only items whose stored values change count; unchanged ones write nothing and pass)
  or that carries class names is refused when today's rows plus its estimate would pass 80%. Price
  data (scans, prices, points, daily rows) and all private data (snapshots, auctions, fishing,
  ledger) still go through. This spreads big one-time uploads (#120's ~18,000 sell prices) over days.
- **Hard limit, the budget:** every upload is refused when the request could take the day over it.

- Bulk writes bind the rows as one JSON text and expand them in SQLite (`json_each`), so an upload
  is a few statements in one batch whatever its size, and the Worker's CPU time is parsing,
  checking and re-serializing the body.
- Price tables are `WITHOUT ROWID`; `prices` has one secondary index, `prices_updated` (#238, for the
  download of the merged market: one more row written per changed price row, +5,000 rows on the
  5,000-item test upload), the others none (one upsert = one row written). Houses
  are integer IDs. Upserts carry a `WHERE` that skips rows that would not change (D1 counts an
  updated row even when its values stay the same, measured locally), so re-sending costs nothing.
- Random-suffix variants are packed per item (see "How it is stored"): a full browse is mostly gear
  with a random suffix (the first real upload: 16,465 of 21,117 entries, over 1,333 items), and
  packing them turns one `prices` and one `daily` row per variant into about one of each per item.
  The merge runs in SQLite (`json_each`), the Worker only groups the variants of a request.
- **CPU** (`npm run bench`, Node on the dev container, 101 runs): a 475 KB body of scope items
  (7 days, 7 raw points of 8 tiers each) 4 to 6 ms median, 6 to 9 ms at the 90th percentile; 2,000
  entries with `last` only (324 KB) 4.5 to 5 ms median, 7 to 8 ms at the 90th; 2,000 random-suffix
  variants (183 KB) 4.5 to 5.5 ms median. Hence the 500 KB body limit. A cold isolate (first
  request after a deploy or idle time) is slower.
- **Rows written** (#118), measured on Veli's first real upload (a dry-run dump of the companion:
  21,117 entries at one house, 4,652 without a suffix of which 155 scope items, 16,465 random-suffix
  variants of 1,333 items; uploaded locally, D1's `meta.rows_written` per statement; the later rows
  replay the same entries with newer times, a third of them with a new price):

  | Upload | Requests | Before #118 | Now |
  |---|---|---|---|
  | First upload (5,651 item infos, 14,463 search words, prices, history) | 14 | 63,451 | 33,212 |
  | A /reload while browsing: 1,000 entries, a third changed | 2 to 11 | 1,321 to 1,427 | 523 to 1,372 |
  | A second full browse the same day | 11 | 27,490 | 8,520 |
  | The next day's first full browse | 11 | 42,251 | 12,014 |
  | Private: snapshot, auctions, fishing, the ledger | 1 | 823 | 823 |

  So a day with a full browse, a second one and half a dozen reloads in between takes about
  24,000 to 29,000 rows (before: about 78,000). The first upload of a fresh install is the largest
  (item info and search words are written once). `test/budget.test.ts` checks the same shape with
  invented data (5,000 items, 500 of them scope items, plus 15,000 variants of 1,250 items):
  42,131 / 11,295 / 15,055 rows for the first upload, a second browse and the next day's (before
  #118: 69,611 / 31,275 / 42,525). With the `prices_updated` index of #238 (+1 row per changed price row):
  47,141 / 16,305 / 20,045.

  Class names and sell prices (#120, `test/names-budget.test.ts`, invented data: 18,000 items already
  stored with names and info, 18 classes with 10 subclasses each, 11 requests as the companion splits
  them): the first upload after the update writes **18,209 rows** (one `items` row per item for its sell
  price, 198 name rows, 11 rate-limit rows), once; the same upload again 11 (the rate-limit rows only).
  On a fresh install the sell price comes with the item's first info and costs nothing extra (57,570
  rows without, 57,768 with, the difference being the 198 names). After that a sell price costs a write
  only when the client reports a new one, a name only when it changes (another client language).

  What a row costs: an insert or an update of a `prices`, `points`, `variants` or `variant_days`
  row and of a `daily` row built from `last` 1 (no secondary index); a CraftWise daily aggregate 2
  (the row and `daily_typ`, which the top movers need); an item 1 plus one per search word (2.6
  words per item on average); a ledger entry 2 (the row and `ledger_by_char`); a craft log day 1 (the row, no index; 0 when it is sent again unchanged); a house 2 (`key` is
  unique); a class or subclass name 1. The two indexes stay: without them the top movers and the ledger page would read every
  row of a house's history or of the ledger. Uploads stop with `429 write_budget` when the next
  request could take the day over the budget (`WRITE_BUDGET`, see above; an upper bound per request:
  every upserted row is counted twice, a packed row too, so a variant never counts more than the
  companion's estimate of 4 rows per `last`-only entry). The cron job, token checks and the movers
  cache write outside the check, so on Free leave room below the account's 100,000.
- **Retention (decision):** raw points 30 days (as the issue proposed; they cost a write each to add
  and to delete), scan log 90 days, daily rows, prices, items and private data forever. Measured
  growth: about 0.43 MB per 10,000 items per house and day, so about 155 MB a year for one house
  scanned daily, 310 MB for two. With random-suffix variants (`test/budget.test.ts`, 20,000 entries)
  about 0.56 MB per house and day, about 200 MB a year for one house browsed daily.
  `GET /api/me/usage` shows the database size; when it passes 400 MB, thin out the `src` 0 daily
  rows older than a year (items outside the scope, where only the minimum is known):

  ```sql
  DELETE FROM daily WHERE src = 0 AND day < (strftime('%s', 'now') / 86400) - 365;
  DELETE FROM variant_days WHERE day < (strftime('%s', 'now') / 86400) - 365;
  ```

- **Reads:** a search reads the matching words plus 1 row per item and house (and variant), plus its
  classes' names; an
  item page about 100 rows per house (plus one `variant_days` row per day with variants); top movers about 10 rows per item with history, once per scan and day; the
  category index 2 rows per priced item, once per scan and day, plus the names of its classes (a few dozen
  rows) per request; a browse about 10 rows per item listed, plus its classes' names.
- Daily cron (03:17 UTC) deletes expired raw points, scans, usage and cache rows.

## Development

```sh
cd web
npm ci            # npm 11 (Node 24); npm 10.9 fails to resolve vitest 4's peer dependencies
npm test          # vitest in the Workers runtime (Miniflare), D1 migrations applied per test file
npm run typecheck
npm run bench     # CPU time of an upload
npm run db:migrate:local && npm run dev   # local Worker with a local D1 on http://localhost:8787
```

Local private API: put `ACCESS_AUD=...` in `web/.dev.vars` (ignored by git); requests need a real
Access token, so the tests cover it with a test signing key.
