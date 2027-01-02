# Changelog

## 0.1.27

- The cooldown tracker now folds into a draggable beaver icon that stays on screen. Click it or use `/mkt cd` to toggle the list. Turn off **Keep cooldown icon** in settings to hide it while folded.
- A green number counts all ready timers. A gold star appears when an alt or a favorite craft is ready, even if your filters hide it. Hover to see who's ready.
- Move **Marketplace cooldowns** in EllesmereUI (`/unlock`) or DaylightUI (`/dui unlock`). Right-click the beaver or check **Lock icon** to prevent accidental drags. Marketplace remembers the lock across logins.
- The floating tracker includes saved alts outside your current guild. Their timers stay on your account.

## 0.1.26

- On **All professions**, check **Guild cooldowns** to see who can craft now and when each cooldown ends. Open a profession to scan your learned recipes.
- Star a craft or right-click it to pin all its crafters in both cooldown lists. Recipe and Auction House favorites stay separate.
- Use **Pop out**, `/mkt cd` or `/mkt cooldowns` to open the movable tracker. Search by craft or crafter, filter by **Online only** or **My characters**, or collapse it to the ready count. The tracker supports DaylightUI, EllesmereUI and the default Marketplace theme.
- Marketplace automatically shares your character’s craft IDs and ready times with your guild. Guildmates need **0.1.26 or later** to share cooldowns. Offline timers use the last report. Recipe sharing still works with older versions.

## 0.1.25

- Marketplace now follows DaylightUI’s font, colors and window controls. Search fields wait for a click before taking keyboard focus.
- The Refresh button has more space around it in the Professions, Auction House and Guild footers. The window size and Mail view stay the same.

## 0.1.24

- Dropdowns, recipe category arrows, window close buttons and the search clear button now use bundled icons without EllesmereUI.

## 0.1.23

**Guild auction prices require both players to update to 0.1.23 or later.** Complete a full Auctionator scan after updating to share fresh prices. Recipe sharing still works with older versions.

- Guild changes clear queued recipe messages and retries. Recipe refresh now handles conflicting copies with identical timestamps consistently.
- Character migration waits for recipe verification and checks realm and class. Unlearning the final profession withdraws its recipes after a second spellbook check.
- Shared prices retain the day each item was observed, so older prices no longer appear fresh when guildmates relay a scan.
- Large scans get extra preparation time. Active transfers are protected from competing broadcasts, and turning off guild price sync cancels pending imports.
- Auction searches reuse sorted results, keep favorites pinned and pick up item names that load while another tab is open.
- Manual packaging stops on smoke-test failures.

## 0.1.22

- Opt-in Mail Recipe Suggestions:
  - Added a compact Marketplace button above the mailbox (with a match count badge, and toggleable in Settings under **Mail recipe button** / **Show Mail Recipe Button**) that opens a clean EllesmereUI-styled popup listing tradeable recipe patterns in your bags and guildmates who don't know them yet.
  - Clicking a guildmate switches to the Send Mail tab, safely attaches the pattern, and prefills the recipient, subject, and a friendly note tailored to whether they can learn it now or once they reach the required skill.
- Auction House favorites:
  - Star items in the Auction House tab (via the row star, right-click, or the detail panel star) to pin them to the top of the list across all sort modes, separated from the rest of the list by a subtle hairline.

## 0.1.21

- Cleaner, info-first **Guild & Settings** roster:
  - Professions now show as icon + skill columns: the two highest primary professions, then fixed Cooking, First Aid, and Fishing columns that line up down the list.
  - One status dot per member (green while Marketplace is active) replaces the class icon, status column, and repeated online indicators; names are class-coloured while online and members without the addon are dimmed.
  - Hovering a member shows their sync status, last online, when their recipes were synced, and every profession with skill and max skill.
  - Replaced the large header with a single line (guild name plus online/synced counts), removed the column header strips, added row dividers, and fit 22 members per page instead of 20.

## 0.1.20

- WoW Forever `"First Last"` name handling & Guild roster polish:
  - Extended partial first-name deduplication in the Guild & Settings roster across synced data, session-seen peers, and the guild roster so your own character never appears duplicated as `"No addon"` before its full name is learned.
  - Widened member name columns in the Guild & Settings roster and the Professions member dropdown to fit longer two-word Forever names cleanly alongside skill levels.
  - **Show missing** now includes all guildmates without Marketplace (online first, then offline), while **Online only** filters both Marketplace and non-Marketplace members cleanly.

## 0.1.19

- Added an in-window **Guild & Settings** tab (beaver icon under the Auction House tab on the right edge of the window):
  - **Guild Addon Roster:** shows who in the guild is running Marketplace right now (including active members with no professions scanned yet), previously synced guildmates, and optionally online guildmates without the addon, with search, `Online only`, and `Show missing` filters and click-to-browse crafter filtering.
  - **In-window Settings:** clean EllesmereUI-styled controls for all General, Auction House sync, default sort, and quick action settings, kept in sync with Blizzard's Options → AddOns → Marketplace panel.
- Member filter dropdown: removed recipe counts and replaced them with right-aligned profession skill levels (`skill/maxSkill`) alongside clean member names.
- Fixed the Default Recipe Sort dropdown in Blizzard's Settings panel (`Data.SORTS` key lookup).

## 0.1.18

- Fixed Auctionator `attempt to compare string with number` error in `Database/Mixin.lua` (`GetPriceHistory`) when selecting items on the Selling tab:
  - Historical guild snapshot imports now write Auctionator history day keys as strings (`tostring(day)`) instead of numbers, matching Auctionator's own database format.
  - Added an automatic, time-sliced startup/AH-open repair pass that converts any previously written numeric day keys in Auctionator's `l`/`h`/`a` history tables back to string keys (merging min/max values if both exist).

## 0.1.17

- UI polish & EllesmereUI Skinning API integration:
  - Registered with `EllesmereUI.RegisterSkin("Marketplace", ...)` and `OnLooksChanged` so the window backdrop, borders, buttons, dropdowns, inputs, close button, accent color, and UI font match your live EllesmereUI theme automatically (and can be toggled per addon under **Blizzard Skins+ → Window Skins → Third-Party Addons**).
  - Replaced `BackdropTemplate` with crisp 1-physical-pixel 4-strip borders and neutral dark surfaces across standalone and skinned modes, added item-rarity borders on selected recipe, reagent, and Auction House detail tiles, upgraded dropdown arrows and close glyphs, and switched to slim 4px trackless scrollbars.

## 0.1.16

- Fixed `script ran too long` crashes on large Auctionator databases during guild AH sync (`CHAT_MSG_ADDON`):
  - Cached Auctionator DB reads and snapshots, optimized key/history parsing, and added an `O(1)` timestamp check so incoming guild sync messages no longer rescan the full database.
  - Time-sliced all Auctionator DB reads, snapshot merges, hashing, encoding, and Auctionator imports into tiny `~1.5ms` slices with inter-slice breathing room (`20ms` in the background) so background sync never hitches or drops FPS.
  - Computed incoming transfer hashes incrementally per chunk (`O(1)` verification on completion) and paused/skipped background AH sync work while in combat.

## 0.1.15

- Auction House timestamps & scan updates: fixed the "Updated …" age text freezing over time by refreshing it live while open and on reopen/tab switch, handling day rollovers (`Today` → `1d ago`), and hardening scan hooks (late attach on `PLAYER_ENTERING_WORLD`/`AUCTION_HOUSE_SHOW`, `IncrementalScan`/`ReplicateScan` completion events, `SetPrice`, and `RegisterForDBUpdate`).
- Auction House bottom bar & copy: renamed **Check Guild** to **Refresh** to match the Professions tab, simplified the bottom bar and status text, and removed redundant Auctionator wording across tooltips, empty states, and settings.
- Craft reagent pricing: craft cost calculations now use the cheaper of the latest Auction House price and vendor price (so items cheaper on the AH, like Black Lotus, use the AH price while cheap vendor mats stay at vendor price) and prefer a strictly fresher local scan over an older guild snapshot.

## 0.1.14

- Passive background Auctionator sync: Auctionator users now automatically sync newer full scans with each other in the background (after login, every 15 minutes, and after local full scans) without needing the window open.
- In-game Settings panel (**Options → AddOns → Marketplace**, or `/mkt settings`): toggle minimap button, tooltips, Guild window tab, Auction House tab, guild AH sync, background auto-sync, Auctionator DB import, default recipe/AH sort orders, sync debug output, and quick reset actions.
- Window close & background indexing: raised the title bar and close button above child views and stopped closing the window from aborting in-progress Auction House indexing or background sync.
- Profession list fixes: refreshed unresolved recipe names automatically once loaded (not only when searching), ignored empty cached recipe names, merged secondary Forever skill-line IDs with the same profession name into their canonical tab, showed recipe counts on collapsed headers, and auto-expanded collapsed groups while searching.

## 0.1.13

- Auction House tab (`/mkt ah` or the right-edge Auction House icon): browse scanned Auctionator prices on the go with search (name or item ID), category and craftable filters, sorting (price, name, age), direct recipe links, and Auctionator shopping lists.
- Guild Auctionator sync: click **Check Guild** to ask online guildmates for a more recent full Auctionator scan. Newer scans stream over the guild channel, save to Marketplace (so guildmates without Auctionator still get prices), and merge into Auctionator's own price database without overwriting newer local entries.
- Performance: version-gated DB caching, time-sliced indexing across frames, `O(1)` item-load updates, persistent item-name caching, and combat-aware background name warming.

## 0.1.12

- New icon: low-poly beaver mascot for the addon list, window header, minimap button, chat messages, and tooltips. The market stall icon stays on the guild window tab and the All professions tab.

## 0.1.11

- Sorting: added a Sort dropdown to the filter bar (Name, Skill low-to-high, Skill high-to-low, Online first, and Most crafters), remembered between sessions.
- Recipe list: added clickable `Recipe` and `Skill` column headers, moved required skill numbers into the right column (instead of repeating "Skill" or showing recipe counts on every category header), and placed the online green dot in front of recipe names at a consistent indent.

## 0.1.10

- Fixed characters sharing the same first name on WoW Forever inheriting and syncing each other's professions and skill levels: saved characters are now keyed by `UnitGUID("player")` instead of first name, with verified migration of pre-existing entries.
- Guild sync now clears stale copies of characters with no professions when reconciling bucket lists, and scans professions before sending the login hello.
- Avoided first-name collisions in `Data.Crafters` when own characters lack a full name or multiple guildmates share the same first name.

## 0.1.9

- Internal cleanup and refactoring across the browser window, recipe data model, scanner, sync decoder, and UI helpers for improved readability and maintainability (no functional changes).

## 0.1.8

- Window: remembers its position between sessions, adds scrollbars to the recipe list and member dropdown, adds a clear button to the search box, closes the member dropdown when clicking outside, and clears the details pane when no recipes match.
- Tooltips: offline crafters now appear grey as intended, forbidden tooltips are skipped safely, and `/mkt tooltips` toggles Marketplace tooltip lines on or off.
- Auctionator: crafted item and pattern prices now use auction house prices rather than vendor values, multi-output recipes account for craft yield, and missing reagents without a price are flagged.
- Sync & scanning: fixed random jitter on the 15-minute sync check, coalesced login presence replies, reset session state when switching guilds, disabled Refresh while on cooldown, sped up skill-level updates, handled dropping your last crafting profession, and kept recipe metadata session-only instead of saving it to disk.
- Fixes: verified whisper chat mode before inserting tell text, preserved your character's guild name at login, trimmed search whitespace, and initialized the minimap button and guild tab after loading the theme.

## 0.1.7

- The Track recipe checkbox sat on top of the "Mats cost" tile: it's now in the recipe header, under the favorite star.

## 0.1.6

- The whisper button opened a tell without the recipe link in it: fixed. It now starts the message with "Hi! Could you craft [recipe] for me?".

## 0.1.5

- Out of beta.
- Profession tabs no longer show a tooltip on mouseover.

## 0.1.4-beta

- Logging in while a guildmate was already online only passed on your own recipes, not the ones you hold of others: fixed. The guild roster is still filling in right after login, and guildmates missing from it were taken to have left the guild.

## 0.1.3-beta

- Item tooltips (bags, vendors, auction house, links) show who in your guild can craft the item: online crafters first in their class colour, offline ones grey, with their profession level.
- Refresh button at the bottom of the window: compares with the guild right away instead of waiting for the 15-minute check. Only recipes newer than the ones you have are fetched, and the line next to it says how it went ("Up to date", "Updated 3 guildmates", …).

## 0.1.2-beta

- Track recipe checkbox in the recipe details, like the profession window's: its reagents go to your objective tracker.
- Pattern tooltips (bags, vendors, auction house, links) show who in your guild knows the recipe, who has the skill to learn it, and who has the profession but needs more skill.

## 0.1.1-beta

- Profession level next to player names, e.g. "Billy Joel (215)"; levels sync with a one-line update as you skill up.
- Class icons next to player names.
- Icons instead of words where the game uses them: recipe sources (trainer, vendor, quest, drop…), the faction crest and the whisper button; online crafters no longer say "Online" under their name.
- Member filter: pick a guildmate from the dropdown next to the search (or click a crafter's name) to see only their patterns.
- Shift-clicking an item that hadn't loaded yet put "item:1234" in chat instead of the link: fixed.
- Your professions are shared at login and when you learn a recipe, without opening the profession windows first. (Opening a window still adds its category grouping.)

## 0.1.0-beta

- Guild browser laid out like the profession window: profession tabs, categories in game order, reagents, crafters online first, whisper with the recipe link.
- Guild sync over hidden addon messages.
- Recipes are relayed between guildmates: everyone keeps what they received and passes it on, so crafters don't need to be online to be found.
- Sync protocol 2: everything on the guild channel; login sends a one-line fingerprint and only differences are exchanged; recipes packed several times smaller; updates bundled (30s after a change, at most every 2 minutes); a check every 15 minutes repairs anything missed.
- Auctionator integration: reagent prices, mats cost, sell price, shopping lists.
- Money shown with gold, silver and copper coin icons.
- New icon: a faceted blue market stall with a gold sparkle.
- Favorite recipes, listed at the top.
- Marketplace tab on the Guild & Communities window, and a minimap button (`/mkt minimap`).
- Shift-click the crafted item, a reagent or the recipe pattern to link it; ctrl-click to preview it.
- Every recipe of every profession, including ones nobody in the guild has, with where to learn it (trainer, vendor zones, quests, drops, reputation). Data from WhatsTraining (MIT).
