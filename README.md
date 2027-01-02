# Marketplace

Find who can craft it. A profession browser for WoW Forever.

- **Guild:** everyone in your guild who runs Marketplace shares their recipes. Search across every profession or pick one, filter by member, and see who can craft a recipe, online first. Recipes are passed on between guildmates, so you also see crafters who haven't been online at the same time as you.
- **Every recipe:** each profession also lists the recipes nobody in your guild has (under "Not in your guild", by required skill), and every recipe shows where to learn it: trainer and cost, vendor zones, quests, drops, reputation.
- **Favorites:** right-click a recipe (or use the star in its details) to pin it at the top of the list.
- **Guild cooldowns** on **All professions** show who is ready to craft. A draggable icon keeps the ready count on screen when the browser is closed.
- **Auctionator (optional):** reagent prices, what the mats cost, what you're short, shopping lists, an in-window **Auction House** tab (`/mkt ah`) to browse scanned prices on the go, and a **Check Guild** button to sync newer full scans across the guild (and into Auctionator).

Slash command: `/marketplace` (or `/mkt`).

Marketplace follows DaylightUI’s font, colors and window skins when enabled. It also supports EllesmereUI and has a standalone dark theme. If both UI addons are active, DaylightUI takes precedence.

## Guild cooldowns

Open a profession to scan learned recipes. Marketplace also checks known spells and carried tools without a profession window. It tracks Mooncloth, Dedicated Study, Salt Shaker, SnowMaster 9000 and transmutes. Arcanite and the other shared transmutes use one timer per crafter. Iron to Gold and Mithril to Truesilver have separate timers. Other learned recipes appear when Marketplace observes a long cooldown.

- Star a craft or right-click its row to pin **all crafters** for that craft under **Favorites** in both views. Recipe and Auction House stars stay separate.
- Click an online guildmate to start a whisper. Click your own craft to see its Marketplace recipe when available. Shift-click any row to print its timer locally.
- The **beaver icon** appears at login. Its green number counts all ready timers. A gold star and border appear if an alt or a favorited craft is ready. Hover for names, with your alts first. Search and filters affect the list only.
- Click the icon, **Pop out**, `/mkt cd` or `/mkt cooldowns` to toggle the list. Drag the icon or the list's title bar to move both. **Collapse**, the close button and Escape fold the list back to the same icon. Marketplace remembers its position and whether the list was open.
- **Right-click the beaver** or check **Lock icon** in the list to prevent accidental drags on both handles. Left-click and hover still work. The lock persists across logins and can also be changed in either settings panel.
- In **EllesmereUI**, type `/unlock`, move **Marketplace cooldowns** and save. In **DaylightUI**, use `/dui unlock`, move the same handle and finish with `/dui lock`. You can make these deliberate edits while the Marketplace lock is on. DaylightUI saves placements per profile. If you also lock the handle in DaylightUI, unlock it there first.
- **Hide** gives the main recipe list its full width back. To hide the icon while folded, turn off **Keep cooldown icon** in **Guild & Settings** or **Keep Cooldown Icon** in `/mkt settings`. **Reset Position** restores the icon's default location and resets its DaylightUI mover, including its scale, when supported.

Guildmates need a version with cooldown support. Each character sends its own craft IDs and ready times to the current guild at login, when timers change and when asked. **Refresh** requests fresh reports. The floating tracker also shows your saved alts outside the guild. Their timers stay local. Offline timers count down from the last report and can be out of date. Hover to see when a guildmate last reported. Reports disappear after a week or when a longer running timer ends, whichever comes later.

## Guild price sync

Both players need a version of Marketplace that supports auction protocol 2. Recipe sharing still works with older clients. After updating, complete an Auctionator scan to make a new snapshot available to your guild.

Each shared price carries the day Auctionator observed it. Local prices win ties on the same day. Older saved prices with no date remain available as a fallback in Marketplace and are skipped during Auctionator import. Disabling **Guild Price Sync** stops pending work. Prices already written remain in place.

## Status

Released on [CurseForge](https://www.curseforge.com/projects/1823257) (project 1823257). Reports welcome in the issues.

## Credits

The Forever spell cooldown handling follows the behavior of Profession Cooldown Tracker Forever by ampelmaennchen ([MIT license](licenses/ProfessionCooldownTrackerForever-LICENSE.txt)).

The recipe list and sources (`RecipeDB.lua`) are generated from [WhatsTraining](https://www.curseforge.com/wow/addons/whatstraining)'s Forever data, MIT licensed (`licenses/WhatsTraining-LICENSE.txt`). Regenerate with `luajit tools/import-whatstraining.lua <path to WhatsTraining> > RecipeDB.lua`.

## Development

- `tools/install.sh` links this repo into the WoW Forever install as `Interface/AddOns/Marketplace`, so edits show up after a `/reload`.
- `lua5.1 tests/run.lua` and `lua5.1 tests/smoke.lua` run the tests (luajit works too).
- Pushing a `v*` tag runs the release workflow (CurseForge + GitHub). It needs a `## X-Curse-Project-ID` line in the `.toc` and the `CF_API_KEY` secret first.
