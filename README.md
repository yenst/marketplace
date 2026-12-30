# Marketplace

Find who can craft it. A profession browser for WoW Forever.

- **Guild:** everyone in your guild who runs Marketplace shares their recipes. Search across every profession or pick one, filter by member, and see who can craft a recipe, online first. Recipes are passed on between guildmates, so you also see crafters who haven't been online at the same time as you.
- **Every recipe:** each profession also lists the recipes nobody in your guild has (under "Not in your guild", by required skill), and every recipe shows where to learn it: trainer and cost, vendor zones, quests, drops, reputation.
- **Favorites:** right-click a recipe (or use the star in its details) to pin it at the top of the list.
- **Auctionator (optional):** reagent prices, what the mats cost, what you're short, shopping lists, an in-window **Auction House** tab (`/mkt ah`) to browse scanned prices on the go, and a **Check Guild** button to sync newer full scans across the guild (and into Auctionator).

Slash command: `/marketplace` (or `/mkt`).

Marketplace follows DaylightUI’s font, colors and window skins when enabled. It also supports EllesmereUI and has a standalone dark theme. If both UI addons are active, DaylightUI takes precedence.

## Guild price sync

Both players need a version of Marketplace that supports auction protocol 2. Recipe sharing still works with older clients. After updating, complete an Auctionator scan to make a new snapshot available to your guild.

Each shared price carries the day Auctionator observed it. Local prices win ties on the same day. Older saved prices with no date remain available as a fallback in Marketplace and are skipped during Auctionator import. Disabling **Guild Price Sync** stops pending work. Prices already written remain in place.

## Status

Released on [CurseForge](https://www.curseforge.com/projects/1823257) (project 1823257). Reports welcome in the issues.

## Credits

The recipe list and sources (`RecipeDB.lua`) are generated from [WhatsTraining](https://www.curseforge.com/wow/addons/whatstraining)'s Forever data, MIT licensed (`licenses/WhatsTraining-LICENSE.txt`). Regenerate with `luajit tools/import-whatstraining.lua <path to WhatsTraining> > RecipeDB.lua`.

## Development

- `tools/install.sh` links this repo into the WoW Forever install as `Interface/AddOns/Marketplace`, so edits show up after a `/reload`.
- `lua5.1 tests/run.lua` and `lua5.1 tests/smoke.lua` run the tests (luajit works too).
- Pushing a `v*` tag runs the release workflow (CurseForge + GitHub). It needs a `## X-Curse-Project-ID` line in the `.toc` and the `CF_API_KEY` secret first.
