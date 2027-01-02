-- Plain-Lua tests for Marketplace's non-UI modules. Run from the repo root:
--   lua5.1 tests/run.lua
date, time = os.date, os.time

local ns = {}
for _, file in ipairs({ "Init", "Scanner", "RecipeCodec", "Sync", "Data", "Catalog", "Cooldowns",
        "CooldownSync", "CooldownData", "Auctionator", "AuctionBrowser", "AuctionCodec", "AuctionSync" }) do
    assert(loadfile(file .. ".lua"))("Marketplace", ns)
end

local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. ": " .. tostring(err))
    end
end
local function eq(actual, expected, label)
    if actual ~= expected then
        error((label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

test("Plural", function()
    eq(ns.Plural(1, "recipe"), "1 recipe")
    eq(ns.Plural(3, "recipe"), "3 recipes")
end)

test("Cooldown countdowns change units at the boundary and never go negative", function()
    local format = ns.Cooldowns.TimeText
    eq(format(-10), "Ready")
    eq(format(0), "Ready")
    eq(format(0.5), "1s")
    eq(format(59), "59s")
    eq(format(61), "1m 1s")
    eq(format(3600), "1h 0m")
    eq(format(90000), "1d 1h")
end)

assert(loadfile("tests/cooldowns.lua"))(test, eq)

-- A fake C_TradeSkillUI shaped like Forever's (from /mkt probe trade).
local function fakeTradeSkill(overrides)
    local recipes = {
        [1230171] = { name = "Sharpening Wheel", categoryID = 2489, learned = true, icon = 135243 },
        [1263073] = { name = "Master Forge", categoryID = 2489, learned = false, icon = 4374708 },
        [460460] = { name = "Sulfuron Hammer", categoryID = 0, learned = true, icon = 136192 },
        [999] = { name = "Recraft Gear", categoryID = 2489, learned = true, isRecraft = true },
    }
    local T = {
        IsTradeSkillReady = function() return true end,
        IsTradeSkillLinked = function() return false end,
        IsTradeSkillGuild = function() return false end,
        IsNPCCrafting = function() return false end,
        GetBaseProfessionInfo = function()
            return { professionID = 164, professionName = "Blacksmithing", skillLevel = 215, maxSkillLevel = 300 }
        end,
        GetAllRecipeIDs = function() return { 1230171, 1263073, 460460, 999 } end,
        GetRecipeInfo = function(id)
            local r = recipes[id]
            r.recipeID = id
            return r
        end,
        GetCategoryInfo = function(id)
            if id == 2489 then return { name = "Camping", parentCategoryID = 2425 } end
            if id == 2425 then return { name = "Tools", parentCategoryID = 0 } end
        end,
        GetRecipeSchematic = function(id)
            return {
                outputItemID = id + 1,
                reagentSlotSchematics = {
                    { required = true, quantityRequired = 2, reagents = { { itemID = 2840 } } },
                    { required = false, quantityRequired = 1, reagents = { { itemID = 7777 } } },
                },
            }
        end,
    }
    for k, v in pairs(overrides or {}) do T[k] = v end
    return T
end

test("Scanner.Collect keeps learned recipes and their categories", function()
    local prof, meta = ns.Scanner.Collect(fakeTradeSkill())
    eq(prof.id, 164, "profession id")
    eq(prof.name, "Blacksmithing")
    eq(prof.skill, 215)
    eq(prof.recipes[1230171], 2489, "learned recipe with its category")
    eq(prof.recipes[460460], 0, "uncategorised learned recipe")
    eq(prof.recipes[1263073], nil, "unlearned recipe isn't craftable")
    eq(prof.recipes[999], nil, "recrafts are skipped")
    eq(ns.Scanner.Count(prof), 2)
    eq(prof.categories[2489].name, "Camping")
    eq(prof.categories[2425].name, "Tools", "parent category is kept for headers")
    eq(meta[1263073].name, "Master Forge", "unlearned recipes still go into the cache")
    eq(meta[1230171].item, 1230172, "output item")
    eq(#meta[1230171].reagents, 1, "only required reagents")
    eq(meta[1230171].reagents[1][1], 2840)
    eq(meta[1230171].reagents[1][2], 2)
end)

test("Scanner.Collect ignores linked, guild and NPC windows", function()
    eq(ns.Scanner.Collect(fakeTradeSkill({ IsTradeSkillLinked = function() return true end })), nil, "linked")
    eq(ns.Scanner.Collect(fakeTradeSkill({ IsTradeSkillGuild = function() return true end })), nil, "guild")
    eq(ns.Scanner.Collect(fakeTradeSkill({ IsNPCCrafting = function() return true end })), nil, "npc")
    eq(ns.Scanner.Collect(fakeTradeSkill({ IsTradeSkillReady = function() return false end })), nil, "not ready")
    eq(ns.Scanner.Collect(nil), nil, "no API")
end)

test("Scanner.Store saves per profession and fills the session cache", function()
    ns.Scanner.Cache = {}
    local char = {}
    local prof, meta = ns.Scanner.Collect(fakeTradeSkill())
    ns.Scanner.Store(char, prof, meta, 1000)
    eq(char.professions[164].scannedAt, 1000)
    eq(ns.Scanner.Cache[1263073].prof, 164)
    eq(ns.Scanner.Store(char, nil, nil, 1), nil, "nothing to store")
end)

-- A big profession: 120 long recipe IDs, names with separators in them.
local function bigProfessions()
    local recipes, categories = {}, {}
    for i = 1, 120 do
        recipes[1260000 + i] = 2400 + (i % 7)
    end
    for c = 2400, 2406 do
        categories[c] = { name = "Cat: " .. c .. "; part=2", parent = 2425 }
    end
    return {
        [164] = { id = 164, name = "Blacksmithing", skill = 215, maxSkill = 300, scannedAt = 1795251763, recipes = recipes, categories = categories },
        [129] = { id = 129, name = "First Aid", skill = 180, maxSkill = 225, scannedAt = 1795251763, recipes = { [3275] = 0 }, categories = {} },
    }
end

test("Sync.Encode lines fit an addon message", function()
    local lines = ns.Sync.Encode(bigProfessions())
    assert(#lines > 5, "split into several lines")
    for _, line in ipairs(lines) do
        assert(#line <= 250, "line too long: " .. #line)
    end
end)

test("Sync round trip keeps professions, recipes and categories", function()
    local original = bigProfessions()
    local lines, hash = ns.Sync.Encode(original)
    local decoder = ns.Sync.NewDecoder()
    local got, gotHash
    for _, line in ipairs(lines) do
        got, gotHash = decoder.Feed(line)
    end
    assert(got, "transfer completes")
    eq(gotHash, hash)
    eq(ns.Sync.Hash(got), hash, "same fingerprint after decoding")
    eq(got[164].skill, 215)
    eq(got[164].name, "Blacksmithing")
    eq(got[164].recipes[1260001], 2401)
    eq(got[164].categories[2401].name, "Cat  2401  part 2", "separators in names are blanked")
    eq(got[164].categories[2401].parent, 2425)
    eq(got[129].recipes[3275], 0)
end)

test("Sync decoder drops incomplete or mismatched transfers", function()
    local lines = ns.Sync.Encode(bigProfessions())
    local decoder = ns.Sync.NewDecoder()
    for i, line in ipairs(lines) do
        if i ~= 3 then -- a lost line
            eq(decoder.Feed(line), nil, "nothing until a complete transfer")
        end
    end
    eq(decoder.Feed("E:deadbeef"), nil, "end without a begin")
    eq(ns.Sync.NewDecoder().Feed("B:1:abcd"), nil, "other protocol versions are ignored")
end)

test("Sync.Hash changes with recipes, categories and max skill, not skill", function()
    local a = bigProfessions()
    local h = ns.Sync.Hash(a)
    a[129].skill = 181
    eq(ns.Sync.Hash(a), h, "levelling alone doesn't change it")
    a[129].maxSkill = 300
    assert(ns.Sync.Hash(a) ~= h, "max skill")
    a[129].maxSkill = 225
    eq(ns.Sync.Hash(a), h, "back to the same")
    a[129].recipes[3276] = 0
    assert(ns.Sync.Hash(a) ~= h, "new recipe")
    a[129].recipes[3276] = nil
    a[129].categories[5] = { name = "x" }
    assert(ns.Sync.Hash(a) ~= h, "category")
end)

test("Sync.Newer: newer stamp wins, ties by hash", function()
    assert(ns.Sync.Newer({ hash = "aaaa", stamp = 2 }, { hash = "ffff", stamp = 1 }))
    assert(ns.Sync.Newer({ hash = "ffff", stamp = 1 }, { hash = "aaaa", stamp = 1 }))
    assert(not ns.Sync.Newer({ hash = "aaaa", stamp = 1 }, { hash = "ffff", stamp = 1 }))
end)

test("Scanner.DropUnlearned forgets professions only when the client agrees", function()
    local char = { professions = { [164] = {}, [185] = {} } }
    ns.Scanner.DropUnlearned(char, { [999] = true })
    assert(char.professions[164] and char.professions[185], "no overlap: IDs differ, keep everything")
    assert(ns.Scanner.DropUnlearned(char, { [164] = true }), "Cooking unlearned")
    assert(char.professions[164] and not char.professions[185], "Cooking unlearned")
    -- Dropping the last crafting profession in favour of a known gathering profession.
    assert(ns.Scanner.DropUnlearned(char, { [182] = true }), "switched to Herbalism")
    eq(char.professions[164], nil, "Blacksmithing dropped")
end)

test("Scanner requires a complete spellbook before dropping professions", function()
    local oldProfs, oldInfo = GetProfessions, GetProfessionInfo
    GetProfessions = function() return 1, 2 end
    GetProfessionInfo = function(index)
        if index == 1 then return "Cooking", 0, 40, 75, 0, 0, 185 end
    end
    local partial = ns.Scanner.ProfessionInfos()
    GetProfessions = function() return nil, nil end
    local empty = ns.Scanner.ProfessionInfos()
    GetProfessions, GetProfessionInfo = oldProfs, oldInfo
    eq(partial, nil, "unresolved skill line invalidates the snapshot")
    local char = { professions = { [164] = {} } }
    assert(not ns.Scanner.DropUnlearned(char, partial, true))
    assert(not ns.Scanner.DropUnlearned(char, empty))
    assert(char.professions[164], "transient empty result keeps the profession")
    assert(ns.Scanner.DropUnlearned(char, empty, true))
    eq(next(char.professions), nil, "confirmed removal of the final profession")
end)

test("Scanner.SyncSkills updates levels without scanning recipes", function()
    local char = { professions = { [164] = { id = 164, skill = 40, maxSkill = 75, recipes = { [1] = 0 } } } }
    local catalog = { [164] = {}, [185] = {} }
    local changed, needsFull = ns.Scanner.SyncSkills(char, { [164] = { skill = 41, maxSkill = 75 } }, catalog)
    assert(changed and not needsFull, "skill bumped without full scan")
    eq(char.professions[164].skill, 41)
    changed, needsFull = ns.Scanner.SyncSkills(char, { [164] = { skill = 41, maxSkill = 75 } }, catalog)
    assert(not changed and not needsFull, "no change")
    changed, needsFull = ns.Scanner.SyncSkills(char, { [164] = { skill = 41, maxSkill = 75 }, [185] = { skill = 1, maxSkill = 75 } }, catalog)
    assert(needsFull, "newly learned catalog profession triggers full scan")
end)

test("Sync.Shareable leaves out professions without recipes", function()
    local s = ns.Sync.Shareable({ [356] = { recipes = {} }, [185] = { recipes = { [1] = 0 } } })
    eq(s[356], nil, "fishing")
    assert(s[185], "cooking")
end)

test("Sync relayed copies carry their owner and stamp", function()
    local lines, hash = ns.Sync.Encode(bigProfessions(), "Eve Moon-Mirage", 1800000000)
    eq(lines[1], "B:2:" .. hash .. ":1800000000:Eve Moon-Mirage")
    local decoder, got, gotHash, owner, stamp = ns.Sync.NewDecoder()
    for _, line in ipairs(lines) do
        got, gotHash, owner, stamp = decoder.Feed(line)
    end
    assert(got and got[164], "transfer completes")
    eq(gotHash, hash)
    eq(owner, "Eve Moon-Mirage")
    eq(stamp, 1800000000)
    local _, _, direct = ns.Sync.ParseBegin("B:2:abcd:5:")
    eq(direct, nil, "own copies have no owner")
    eq(ns.Sync.Stamp(bigProfessions()), 1795251763)
end)

test("Sync packs numbers 5 bits per character", function()
    for _, n in ipairs({ 0, 1, 31, 32, 1023, 1024, 18238, 1260001, 4294967295 }) do
        local packed = ns.Sync.PackInt(n)
        local got, pos = ns.Sync.UnpackInt(packed .. "x", 1)
        eq(got, n, "round trip " .. n)
        eq(pos, #packed + 1)
    end
    eq(#ns.Sync.PackInt(31), 1)
    eq(#ns.Sync.PackInt(1023), 2)
end)

test("Sync copies are compact", function()
    -- 240 recipes spread evenly over 12 categories (worst case for the
    -- deltas): 8 lines, against 14 before packing.
    local recipes, n = {}, 0
    for id = 2000, 30000, 117 do
        n = n + 1
        recipes[id] = 100 + n % 12
    end
    local cats = {}
    for c = 100, 111 do cats[c] = { name = "Category " .. c, parent = 0 } end
    local lines = ns.Sync.Encode({ [164] = { name = "Blacksmithing", skill = 300, maxSkill = 300, recipes = recipes, categories = cats } })
    assert(n >= 230, "enough recipes")
    assert(#lines <= 8, "lines: " .. #lines)
end)

test("Sync digests: buckets that differ", function()
    local a = { Ann = { hash = "aaaa", stamp = 1 }, Bob = { hash = "bbbb", stamp = 1 } }
    local b = { Ann = { hash = "aaaa", stamp = 1 }, Bob = { hash = "b2b2", stamp = 2 } }
    local da, db = ns.Sync.Digest(a), ns.Sync.Digest(b)
    eq(#da, 64)
    eq(ns.Sync.Digest({ Bob = a.Bob, Ann = a.Ann }), da, "order doesn't matter")
    local diff = ns.Sync.DiffBuckets(da, db)
    eq(#diff, 1)
    eq(diff[1], ns.Sync.BucketOf("Bob"))
    eq(#ns.Sync.DiffBuckets(da, da), 0)
end)

test("Sync.Compare: newer or unknown copies are wanted, ours are offered", function()
    local function bucketMates(n)
        -- owners that land in the same bucket as "Ann"
        local out, b = {}, ns.Sync.BucketOf("Ann")
        local i = 0
        while #out < n do
            i = i + 1
            if ns.Sync.BucketOf("P" .. i) == b then out[#out + 1] = "P" .. i end
        end
        return out, b
    end
    local p, bucket = bucketMates(5)
    local mine = {
        [p[1]] = { hash = "aaaa", stamp = 100 }, -- same as listed
        [p[2]] = { hash = "bbbb", stamp = 100 }, -- listed is newer
        [p[3]] = { hash = "cccc", stamp = 100 }, -- ours is newer
        [p[4]] = { hash = "dddd", stamp = 100 }, -- not listed
    }
    local list = {
        [p[1]] = { hash = "aaaa", stamp = 100 },
        [p[2]] = { hash = "b2b2", stamp = 200 },
        [p[3]] = { hash = "c0c0", stamp = 50 },
        [p[5]] = { hash = "eeee", stamp = 10 },  -- unknown to us
        Me = { hash = "ffff", stamp = 999 },
    }
    local wanted, offer = ns.Sync.Compare(list, mine, bucket, function(o) return o == "Me" end)
    table.sort(wanted); table.sort(offer)
    eq(table.concat(wanted, ","), table.concat({ p[2], p[5] }, ","))
    local expect = { p[3], p[4] }; table.sort(expect)
    eq(table.concat(offer, ","), table.concat(expect, ","))
end)

-- Data: a guild with me (Billy), my offline alt, Dan (addon running),
-- Fenna (online, no addon this session) and Kael (offline).
local function bs(recipes) return { name = "Blacksmithing", recipes = recipes, categories = { [10] = { name = "Weapons" }, [11] = { name = "Armor" } } } end
local function ctx()
    return {
        own = {
            { name = "Billy Joel", class = "PALADIN", current = true, professions = { [164] = bs({ [1] = 10, [2] = 11 }) } },
            { name = "Billy Alt", class = "MAGE", professions = { [185] = { name = "Cooking", recipes = { [7] = 0 } } } },
        },
        guildData = {
            ["Dan Pal"] = { updated = 100, professions = { [164] = bs({ [1] = 10 }) } },
            ["Fenna Frost-Mirage"] = { updated = 100, professions = { [164] = bs({ [3] = 11 }) } },
            ["Kael Sun"] = { updated = 100, professions = { [164] = bs({ [1] = 10, [3] = 11 }) } },
            ["Billy Joel"] = { updated = 1, professions = { [164] = bs({ [9] = 10 }) } },
        },
        roster = {
            ["Dan Pal"] = { online = true, class = "PALADIN" },
            ["Fenna Frost"] = { online = true, class = "MAGE" },
            ["Kael Sun"] = { online = false, class = "WARRIOR", lastOnline = 2 * 86400 },
        },
        seen = { ["Dan Pal"] = 5 },
    }
end
test("Data.Crafters: someone who logged off isn't online, even if seen", function()
    local c = ctx()
    c.seen["Kael Sun"] = 5
    for _, crafter in ipairs(ns.Data.Crafters(c)) do
        if crafter.name == "Kael Sun" then eq(crafter.state, "offline") end
        if crafter.name == "Dan Pal" then eq(crafter.state, "addon") end
    end
end)

test("Data.Crafters: same first name never merges partial own alts or hides ambiguous guildmates", function()
    local c = {
        own = {
            { key = "Player-1-A", name = "Allonsj", class = "PALADIN", partial = true, current = true,
              professions = { [164] = { name = "Blacksmithing", skill = 100, recipes = { [1] = 10 } } } },
            { key = "Player-1-B", name = "Allonsj", class = "MAGE", partial = true,
              professions = { [164] = { name = "Blacksmithing", skill = 250, recipes = { [1] = 10, [2] = 10 } } } },
        },
        guildData = {
            ["Allonsj Alpha"] = { updated = 100, professions = { [164] = { name = "Blacksmithing", skill = 150, recipes = { [1] = 10 } } } },
            ["Allonsj Beta"] = { updated = 100, professions = { [164] = { name = "Blacksmithing", skill = 300, recipes = { [1] = 10 } } } },
            ["Allonsj Gamma"] = { updated = 100, professions = { [164] = { name = "Blacksmithing", skill = 250, recipes = { [1] = 10 } } } },
        },
        roster = {
            ["Allonsj Alpha"] = { online = true, class = "PALADIN" },
            ["Allonsj Beta"] = { online = true, class = "PALADIN" },
            ["Allonsj Gamma"] = { online = false, class = "MAGE" },
        },
    }
    local crafters = ns.Data.Crafters(c)
    local byKey = {}
    for _, cr in ipairs(crafters) do byKey[cr.key] = cr end
    assert(byKey["Player-1-A"] and byKey["Player-1-B"], "both partial same-first-name own alts kept with distinct keys")
    eq(byKey["Player-1-A"].professions[164].skill, 100)
    eq(byKey["Player-1-B"].professions[164].skill, 250)
    assert(byKey["Allonsj Alpha"] and byKey["Allonsj Beta"], "ambiguous same-first-name/same-class guildmates are not hidden")
    eq(byKey["Allonsj Gamma"], nil, "unambiguous single class match is suppressed as own partial character")
    local recipes = ns.Data.Index(crafters)
    local members = ns.Data.Members(recipes, 164)
    eq(#members, 4, "all 4 distinct crafters appear in Members with their own skills")
end)

local META = { [1] = { name = "Arcanite Reaper", reagents = { { 500, 12 } } }, [2] = { name = "Lionheart Helm" }, [3] = { name = "Imperial Plate" }, [7] = { name = "Chili" } }
local function metaOf(id) return META[id] end
local function itemName(id) return id == 500 and "Arcanite Bar" or nil end

test("Data.Crafters merges own characters, synced guildmates and roster state", function()
    local list = ns.Data.Crafters(ctx())
    local by = {}
    for _, c in ipairs(list) do by[c.name] = c end
    eq(by["Billy Joel"].state, "you")
    eq(by["Billy Joel"].professions[164].recipes[9], nil, "own scan wins over a stale synced copy of ourselves")
    eq(by["Billy Alt"].state, "offline", "own alt not in the roster as online")
    eq(by["Dan Pal"].state, "addon")
    eq(by["Fenna Frost"].state, "noaddon", "realm suffix stripped, online in roster")
    eq(by["Fenna Frost"].class, "MAGE")
    eq(by["Kael Sun"].state, "offline")
end)

test("Data.Index lists crafters per recipe, online first", function()
    local recipes, profs = ns.Data.Index(ns.Data.Crafters(ctx()))
    local reaper = recipes[1]
    eq(#reaper.crafters, 3)
    eq(reaper.crafters[1].name, "Billy Joel", "you first")
    eq(reaper.crafters[2].name, "Dan Pal", "then addon running")
    eq(reaper.crafters[3].name, "Kael Sun", "then offline")
    eq(reaper.catName, "Weapons")
    eq(recipes[7].catName, "Other", "category 0")
    assert(profs[164] and profs[185], "both professions indexed")
end)

test("Data.Index upgrades Other category when a later crafter has the real one", function()
    local crafters = {
        { key = "Alice", name = "Alice", state = "addon", professions = { [164] = { name = "Blacksmithing", recipes = { [100] = 0 }, categories = {} } } },
        { key = "Bob", name = "Bob", state = "addon", professions = { [164] = { name = "Blacksmithing", recipes = { [100] = 10 }, categories = { [10] = { name = "Weapons" } } } } },
    }
    local recipes = ns.Data.Index(crafters)
    eq(recipes[100].cat, 10)
    eq(recipes[100].catName, "Weapons")
end)

test("Data.List groups by category, filters and collapses", function()
    local recipes = ns.Data.Index(ns.Data.Crafters(ctx()))
    local items, count = ns.Data.List(recipes, { prof = 164, query = "" }, metaOf, itemName)
    eq(count, 3)
    eq(items[1].header and items[1].label, "Weapons", "categories in the game's order (by ID), not alphabetical")
    eq(items[2].name, "Arcanite Reaper")
    eq(items[3].label, "Armor")
    eq(items[4].name, "Imperial Plate")
    eq(items[5].name, "Lionheart Helm")
    eq(ns.Data.CrafterText(items[2]), "", "no text: the green dot shows someone is online")

    items = ns.Data.List(recipes, { prof = "all", query = "" }, metaOf, itemName)
    eq(items[1].label, "Blacksmithing", "All groups by profession")

    items, count = ns.Data.List(recipes, { prof = "all", query = " bar " }, metaOf, itemName)
    eq(count, 1, "search trims whitespace and matches reagent names")
    eq(items[2].name, "Arcanite Reaper")
    items, count = ns.Data.List(recipes, { prof = "all", query = "kael" }, metaOf, itemName)
    eq(count, 2, "search matches crafter names")

    items = ns.Data.List(recipes, { prof = 164, query = "", collapsed = { Weapons = true } }, metaOf, itemName)
    eq(items[1].collapsed, true)
    eq(items[2].label, "Armor", "collapsed group hides its rows")

    items, count = ns.Data.List(recipes, { prof = 185, query = "", onlineOnly = true }, metaOf, itemName)
    eq(count, 0, "only an offline alt has Chili")
end)

test("Data.Tabs lists every crafting profession, shared or not", function()
    local _, profs = ns.Data.Index(ns.Data.Crafters(ctx()))
    local game = { { id = 171, name = "Alchemy" }, { id = 164, name = "Blacksmithing" }, { id = 182, name = "Herbalism" }, { id = 186, name = "Mining" } }
    local list, byId = ns.Data.Tabs(game, profs)
    local names = {}
    for _, p in ipairs(list) do names[#names + 1] = p.name end
    eq(table.concat(names, ","), "Alchemy,Blacksmithing,Cooking,Mining", "sorted, gathering left out, shared Cooking added")
    eq(next(byId[171].crafters), nil, "nobody has Alchemy")
    list = ns.Data.Tabs({ { id = 171, name = "Alchemy" }, { id = 2485, name = "Alchemy" } }, {})
    eq(#list, 1, "same profession under two skill lines shows once")
    assert(byId[164].crafters["Dan Pal"], "Blacksmithing keeps its crafters")
end)

test("AH.Costs totals reagents and what you're missing", function()
    local prices = { [1] = 500, [2] = 10000 } -- 5s and 1g; item 3 has no price
    local have = { [1] = 20, [2] = 1, [3] = 0 }
    local c = ns.AH.Costs({ { 1, 16 }, { 2, 6 }, { 3, 4 } }, function(id) return prices[id] end, function(id) return have[id] end)
    eq(c.total, 16 * 500 + 6 * 10000)
    eq(c.missingTotal, 5 * 10000, "only the 5 Gold Bars you lack")
    eq(c.unknown, 1)
    eq(c.missingUnknown, 1, "unpriced reagent is also missing")
    eq(#c.missing, 2, "short on items 2 and 3")
    eq(c.missing[1][1], 2)
    eq(c.missing[1][2], 5)
    eq(c.lines[1].missing, 0)
    eq(c.lines[3].cost, nil, "no price, no cost")
end)

test("AH.Price uses cheapest of AH/vendor, prefers fresher local scan, and AH.CraftYield parses yields", function()
    local prev, prevDB, prevRealm, prevNow = _G.Auctionator, ns.db, _G.GetRealmName, ns.Now
    local fakeNow = 1795260000
    ns.Now = function() return fakeNow end
    _G.GetRealmName = function() return "PriceRealm" end
    ns.db = { ah = {
        PriceRealm = {
            -- Yesterday's guild scan for item 52 (Black Lotus) was 45g; today's local scan is 30g.
            prices = { [52] = 450000 },
            scannedAt = fakeNow - 86400,
            by = "Dan",
        },
    } }
    _G.Auctionator = { API = { v1 = {
        GetVendorPriceByItemID = function(_, id)
            if id == 50 then return 100 end      -- cheap vendor mat (1s)
            if id == 51 then return 500000 end   -- vendor-priced item (50g) cheaper on AH
            if id == 52 then return 600000 end   -- Black Lotus style: vendor 60g, local AH 30g today
            if id == 53 then return 0 end        -- zero vendor price ignored
            return nil
        end,
        GetAuctionPriceByItemID = function(_, id)
            if id == 50 then return 50000 end    -- overpriced on AH (5g)
            if id == 51 then return 200000 end   -- cheaper on AH (20g)
            if id == 52 then return 300000 end   -- fresher local AH (30g)
            if id == 53 then return 1200 end
            return nil
        end,
        GetAuctionAgeByItemID = function(_, id)
            if id == 52 then return 0 end        -- scanned today locally
            return nil
        end,
    } } }
    eq(ns.AH.Price(50), 100, "reagent price uses cheaper vendor mat over overpriced AH")
    eq(ns.AH.Price(51), 200000, "reagent price uses lower AH price over higher vendor price")
    eq(ns.AH.AuctionPrice(50), 50000, "auction price ignores vendor")
    eq(ns.AH.AuctionPrice(52), 300000, "today's local scan beats yesterday's guild snapshot even without localScannedAt")
    eq(ns.AH.Price(52), 300000, "craft cost uses latest local AH price when lower than vendor")
    eq(ns.AH.Age(52), 0, "age reflects fresher local scan")
    eq(ns.AH.Price(53), 1200, "zero vendor price does not override AH price")
    _G.Auctionator, ns.db, _G.GetRealmName, ns.Now = prev, prevDB, prevRealm, prevNow
    local y, label = ns.AH.CraftYield(nil, nil)
    eq(y, 1); eq(label, nil)
    y, label = ns.AH.CraftYield(3, nil)
    eq(y, 3); eq(label, "x3")
    y, label = ns.AH.CraftYield("1-3", nil)
    eq(y, 2); eq(label, "1-3")
    y, label = ns.AH.CraftYield(nil, { qtyMin = 2, qtyMax = 4 })
    eq(y, 3); eq(label, "2-4")
end)

test("AH without Auctionator does nothing", function()
    eq(ns.AH.Available(), false)
    eq(ns.AH.Price(123), nil)
    eq(ns.AH.ShoppingList("X", { { 1, 2 } }, function() return "Bar" end), nil)
    local plain = function(text) return (text:gsub("|TInterface\\MoneyFrame\\UI%-(%a)%a+Icon:[^|]*|t", function(c) return c:lower() end)) end
    eq(plain(ns.AH.Money(123456)), "12g 35s", "rounded to silver above 1g")
    eq(plain(ns.Coins(250)), "2s 50c")
    eq(plain(ns.Coins(0)), "0c")
    eq(plain(ns.Coins(10005)), "1g", "no copper next to gold")
    assert(ns.Coins(10000):find("UI-GoldIcon", 1, true), "gold coin texture")
end)

test("Data.StatusText", function()
    eq(ns.Data.StatusText({ state = "you" }), "You")
    eq(ns.Data.StatusText({ state = "addon" }), "", "online: the dot says it")
    eq(ns.Data.StatusText({ state = "offline", lastOnline = 2 * 86400 }), "Seen 2d ago")
    eq(ns.Data.StatusText({ state = "offline", updated = 1000 }, 1000 + 5 * 3600), "Seen 5h ago")
    eq(ns.Data.StatusText({ state = "offline", mine = true }), "Your character")
end)

test("Data.List favorites", function()
    local c = { name = "Dan", state = "addon" }
    local recipes = {
        [1] = { id = 1, prof = 164, profName = "Blacksmithing", cat = 10, catName = "Weapons", crafters = { c } },
        [2] = { id = 2, prof = 164, profName = "Blacksmithing", cat = 11, catName = "Armor", crafters = { c } },
        [3] = { id = 3, prof = 185, profName = "Cooking", cat = 3, catName = "Fish", crafters = { c } },
    }
    local meta = function(id) return { name = "R" .. id } end
    local items = ns.Data.List(recipes, { prof = 164, query = "", favorites = { [2] = true } }, meta, function() end)
    eq(items[1].label, "Favorites", "favorites first in a profession")
    assert(items[1].favorites, "header marked")
    eq(items[2].recipe.id, 2)
    eq(items[3].label, "Weapons", "then the categories")
    eq(#items, 4, "favourite not repeated in its category")
    items = ns.Data.List(recipes, { prof = "all", query = "", favorites = { [3] = true } }, meta, function() end)
    eq(items[1].label, "Favorites", "favorites first under All too")
    eq(items[3].label, "Blacksmithing")
end)


test("Data.List sorts by skill, online crafters and total crafters", function()
    local on1 = { key = "Ann", name = "Ann", state = "addon" }
    local on2 = { key = "Bob", name = "Bob", state = "you" }
    local off1 = { key = "Cal", name = "Cal", state = "offline" }
    local off2 = { key = "Dan", name = "Dan", state = "offline" }
    local recipes = {
        [1] = { id = 1, prof = 164, profName = "Blacksmithing", cat = 10, catName = "Weapons", skill = 200, crafters = { off1, off2 } },
        [2] = { id = 2, prof = 164, profName = "Blacksmithing", cat = 10, catName = "Weapons", skill = 50, crafters = { on1 } },
        [3] = { id = 3, prof = 164, profName = "Blacksmithing", cat = 10, catName = "Weapons", skill = 300, crafters = { on1, on2, off1 } },
        [4] = { id = 4, prof = 164, profName = "Blacksmithing", cat = 10, catName = "Weapons", skill = nil, crafters = { on1, off1 } },
        [5] = { id = 5, prof = 164, profName = "Blacksmithing", cat = 0, catName = "Other", skill = 10, crafters = {} },
        [6] = { id = 6, prof = 164, profName = "Blacksmithing", cat = 0, catName = "Other", skill = 250, crafters = {} },
    }
    local names = { [1] = "Bronze Axe", [2] = "Copper Dagger", [3] = "Arcanite Blade", [4] = "Custom Sword", [5] = "Low Plan", [6] = "High Plan" }
    local meta = function(id) return { name = names[id] } end
    local function weaponOrder(sort)
        local items = ns.Data.List(recipes, { prof = 164, sort = sort }, meta, function() end)
        local out = {}
        for _, item in ipairs(items) do
            if not item.header and item.total > 0 then
                out[#out + 1] = item.recipe.id
            end
        end
        return table.concat(out, ",")
    end
    eq(weaponOrder("name"), "3,1,2,4", "alphabetical by name")
    eq(weaponOrder("skill_asc"), "2,1,3,4", "lowest skill first, unknown skill last")
    eq(weaponOrder("skill_desc"), "3,1,2,4", "highest skill first, unknown skill last")
    eq(weaponOrder("online"), "3,4,2,1", "most online first, tie by total crafters")
    eq(weaponOrder("crafters"), "3,4,1,2", "most crafters first, tie by online crafters")

    -- Not in your guild respects explicit skill_desc sort too.
    local items = ns.Data.List(recipes, { prof = 164, sort = "skill_desc" }, meta, function() end)
    eq(items[#items - 2].label, ns.Data.NOBODY)
    eq(items[#items - 1].recipe.id, 6, "highest unlearned skill first")
    eq(items[#items].recipe.id, 5)

    -- Right-hand row text shows required skill number, plus crafter count when sorting by crafters/online.
    eq(ns.Data.CrafterText({ total = 2, skill = 200 }, "name"), "200")
    eq(ns.Data.CrafterText({ total = 2, skill = nil }, "name"), "")
    eq(ns.Data.CrafterText({ total = 2, skill = 200 }, "skill_asc"), "200")
    eq(ns.Data.CrafterText({ total = 2, skill = nil }, "skill_desc"), "")
    eq(ns.Data.CrafterText({ total = 1, skill = 200 }, "crafters"), "1 crafter · 200")
    eq(ns.Data.CrafterText({ total = 1, skill = nil }, "crafters"), "1 crafter")
    eq(ns.Data.CrafterText({ total = 3, skill = 200 }, "online"), "3 crafters · 200")
    eq(ns.Data.CrafterText({ total = 0, skill = 50 }, "crafters"), "50")
    eq(ns.Data.CrafterText({ total = 0, skill = nil }, "name"), "")
    assert(ns.Data.SortInfo("skill_desc") and not ns.Data.SortInfo("bogus"))
end)

test("Data.Index adds catalog recipes nobody has", function()
    local catalog = { [185] = { [7] = { s = 1, src = "t" }, [8] = { s = 50, src = "v" } }, [356] = { [9] = { s = 1 } } }
    local recipes = ns.Data.Index(ns.Data.Crafters(ctx()), catalog, { [185] = "Cooking" })
    eq(#recipes[7].crafters, 1, "the alt's Chili keeps its crafter")
    eq(recipes[7].skill, 1)
    eq(#recipes[8].crafters, 0, "nobody has recipe 8")
    eq(recipes[8].profName, "Cooking")
    eq(recipes[9], nil, "gathering professions are left out")
    local items = ns.Data.List(recipes, { prof = 185 }, metaOf, itemName)
    eq(items[#items - 1].label, ns.Data.NOBODY, "nobody's recipes come last")
    eq(ns.Data.CrafterText(items[#items]), "50")
    -- Collapsed "Not in your guild" skips meta lookups while keeping exact count.
    local metaCalls = 0
    local collapsedItems, collapsedCount = ns.Data.List(recipes, { prof = 185, collapsed = { [ns.Data.NOBODY] = true } }, function(id)
        if id == 8 then metaCalls = metaCalls + 1 end
        return metaOf(id)
    end, itemName)
    eq(metaCalls, 0, "collapsed unlearned recipes don't call metaOf")
    eq(collapsedCount, 2, "total count still includes collapsed group")
    eq(collapsedItems[#collapsedItems].count, 1, "collapsed header shows exact count")
    local all = ns.Data.List(recipes, { prof = "all" }, metaOf, itemName)
    for _, item in ipairs(all) do
        assert(item.label ~= ns.Data.NOBODY, "not in All professions unless searching")
    end
end)

test("Scanner.QuietScan finds learned recipes without the window", function()
    local T = {
        GetRecipeInfo = function(id) return { learned = id == 2660 or id == 2663, categoryID = id == 2660 and 50 or 0 } end,
        GetCategoryInfo = function(id) return id == 50 and { name = "Materials", parentCategoryID = 0 } or nil end,
    }
    local catalog = { [164] = { [2660] = {}, [2663] = {}, [16745] = {} }, [999] = { [1] = {} } }
    local char = { professions = { [164] = { id = 164, recipes = { [12260] = 7 }, categories = { [7] = { name = "Armor" } } } } }
    local infos = { [164] = { name = "Blacksmithing", skill = 40, maxSkill = 75 }, [333] = { name = "Enchanting", skill = 1, maxSkill = 75 } }
    assert(ns.Scanner.QuietScan(char, infos, T, catalog, 123), "changed")
    local p = char.professions[164]
    eq(p.recipes[2660], 50); eq(p.recipes[2663], 0); eq(p.recipes[16745], nil)
    eq(p.recipes[12260], 7, "window-scanned recipes are kept")
    eq(p.categories[50].name, "Materials")
    eq(p.skill, 40); eq(p.scannedAt, 123)
    eq(char.professions[333], nil, "no catalog: nothing to look up")
    assert(not ns.Scanner.QuietScan(char, infos, T, catalog, 124), "second run: nothing new")
end)

test("Member filter: one guildmate's patterns", function()
    local recipes = ns.Data.Index(ns.Data.Crafters(ctx()))
    local items = ns.Data.List(recipes, { prof = 164, member = "Fenna Frost" }, metaOf, itemName)
    local names = {}
    for _, item in ipairs(items) do
        if not item.header then names[#names + 1] = item.name end
    end
    eq(table.concat(names, ","), "Imperial Plate", "only Fenna's recipe")
    local known, total = ns.Data.Coverage(recipes, 164, "Kael Sun")
    eq(known, 2); eq(total, 3)
    local members = ns.Data.Members(recipes, 164)
    local list = {}
    for _, m in ipairs(members) do list[#list + 1] = m.name .. "=" .. m.count end
    eq(table.concat(list, ","), "Billy Joel=2,Dan Pal=1,Fenna Frost=1,Kael Sun=2")
end)

test("Pattern tooltip people: who knows it, who could learn it", function()
    local index = ns.Data.PatternIndex({ [164] = { [3] = { s = 200, t = 777 }, [4] = { s = 1 } } })
    eq(index[777].recipe, 3); eq(index[777].prof, 164); eq(index[777].skill, 200)
    local crafters = ns.Data.Crafters(ctx())
    for _, c in ipairs(crafters) do
        if c.professions[164] then c.professions[164].skill = ({ ["Billy Joel"] = 250, ["Dan Pal"] = 150, ["Fenna Frost"] = 300, ["Kael Sun"] = 220 })[c.name] end
    end
    local recipes = ns.Data.Index(crafters)
    local known, canLearn, tooLow = ns.Data.PatternPeople(recipes[3], crafters, 164, 200)
    local function list(l) local out = {} for _, p in ipairs(l) do out[#out + 1] = p.name .. "=" .. tostring(p.skill) end return table.concat(out, ",") end
    eq(list(known), "Fenna Frost=300,Kael Sun=220")
    eq(list(canLearn), "Billy Joel=250")
    eq(list(tooLow), "Dan Pal=150", "Dan's 150 is too low for now")
    known, canLearn = ns.Data.PatternPeople(nil, crafters, 164, 200)
    eq(#known, 0)
end)

test("Crafted item tooltip: who can make it, online first", function()
    local index = ns.Data.CraftedIndex({ [164] = { [3] = { s = 200, c = 900 }, [1] = { s = 1, c = 900 }, [4] = { s = 1 } } })
    eq(table.concat(index[900], ","), "1,3")
    eq(index[901], nil)
    local crafters = ns.Data.Crafters(ctx())
    for _, c in ipairs(crafters) do
        if c.professions[164] then c.professions[164].skill = 100 end
    end
    local recipes = ns.Data.Index(crafters)
    local out = {}
    for _, p in ipairs(ns.Data.Makers(index[900], recipes)) do
        out[#out + 1] = p.name .. (p.offline and "-" or "+") .. tostring(p.skill)
    end
    eq(table.concat(out, ","), "Billy Joel+100,Dan Pal+100,Fenna Frost+100,Kael Sun-100", "each crafter once, offline last")
    eq(#ns.Data.Makers({ 4 }, recipes), 0)
    eq(#ns.Data.Makers(nil, recipes), 0)
end)

test("Data.RefreshText", function()
    eq(ns.Data.RefreshText(nil), "")
    eq(ns.Data.RefreshText("current", 0, 0), "Up to date")
    eq(ns.Data.RefreshText("updating", 1, 3), "Updating: 1 of 3")
    eq(ns.Data.RefreshText("updated", 1, 1), "Updated 1 guildmate")
    eq(ns.Data.RefreshText("partial", 2, 5), "Updated 2 of 5; the rest will follow")
end)

test("Data.Coverage counts patterns the guild knows", function()
    local recipes = {
        [1] = { prof = 164, crafters = { {} } },
        [2] = { prof = 164, crafters = {} },
        [3] = { prof = 185, crafters = { {} } },
    }
    local known, total = ns.Data.Coverage(recipes, 164)
    eq(known, 1); eq(total, 2)
    known, total = ns.Data.Coverage(recipes, "all")
    eq(known, 2); eq(total, 3)
end)

test("Data.Sources says where to learn a recipe", function()
    local lookup = {
        zone = function(a) return ({ [1519] = "Stormwind City", [1637] = "Orgrimmar", [440] = "Tanaris" })[a] end,
        quest = function(id) return id == 7 and "A Fishy Peril" or nil end,
        factionName = function(id) return id == 529 and "Argent Dawn" or nil end,
        standing = function(n) return ({ [6] = "Honored" })[n] end,
        money = function(c) return c .. "c" end,
        favor = function(n) return n .. " favor" end,
    }
    local lines = ns.Data.Sources({ src = "tv", cost = 500, mf = 30, v = { { 1519, "A" }, { 1637, "H" }, { 440 } }, rep = { 529, 6 } }, "Alliance", lookup)
    eq(lines[1].label, "Trainer"); eq(lines[1].text, "500c")
    eq(lines[2].label, "Vendor"); eq(lines[2].text, "Sold in Stormwind City, Tanaris · 30 favor", "own faction's vendors only")
    eq(lines[3].text, "Needs Honored with Argent Dawn")
    lines = ns.Data.Sources({ src = "q", q = { { 7, 440, "H", 40 } } }, "Alliance", lookup)
    eq(lines[1].text, "A quest for the other faction")
    lines = ns.Data.Sources({ src = "qd", q = { { 7, 440, nil, 40 } }, side = "H" }, "Alliance", lookup)
    eq(lines[1].text, "Horde only")
    eq(lines[2].text, "A Fishy Peril in Tanaris")
    eq(lines[3].label, "Drop")
    eq(ns.Data.Sources({}, "Alliance", lookup)[1].text, "Unknown")
end)

test("RecipeDB loads and covers the crafting professions", function()
    local db = {}
    assert(loadfile("RecipeDB.lua"))("Marketplace", db)
    for _, prof in ipairs({ 171, 164, 185, 333, 202, 129, 165, 197, 186 }) do
        assert(db.RecipeDB[prof] and next(db.RecipeDB[prof]), "profession " .. prof)
    end
    eq(db.RecipeDB[185][18238].c, 6887, "Spotted Yellowtail")
end)

test("AH.ReadDatabase parses numeric and gear keys while skipping metadata/pets", function()
    local prevA, prevDB, prevRealm = _G.Auctionator, ns.db, _G.GetRealmName
    _G.GetRealmName = function() return "TestRealm" end
    ns.db = { ah = {} }
    local day0 = 1577826000
    _G.Auctionator = {
        Constants = { SCAN_DAY_0 = day0 },
        Database = {
            db = {
                __dbversion = 7,
                ["2592"] = { m = 1500, l = { [100] = 1500 }, h = { [100] = 2000 } },
                ["7068"] = { m = 42000, l = { [102] = 42000 } },
                ["g:7068:55"] = { m = 11111, l = { [103] = 11111 } }, -- exact key 7068 wins
                ["g:1234:55"] = { m = 99999, l = { [104] = 99999 } },
                ["gr:1234:55:12"] = { m = 55000, l = { [105] = 55000 } }, -- lowest variant wins
                ["p:212"] = { m = 77777, l = { [106] = 77777 } }, -- battle pet skipped
                ["bad"] = { m = 500 },
            },
        },
    }
    local read = ns.AH.ReadDatabase()
    eq(read.count, 3, "numeric IDs plus gear keys, excluding pets and metadata")
    eq(read.prices[2592], 1500)
    eq(read.prices[7068], 42000, "exact key beats gear variant")
    eq(read.prices[1234], 55000, "gear variant takes lowest price")
    eq(read.days[1234], 105, "gear variant takes latest day")
    eq(read.scannedAt, day0 + 105 * 86400, "scan timestamp derived from latest day")

    ns.AH.RecordLocalScan(day0 + 105 * 86400 + 3600, "Tester")
    local read2 = ns.AH.ReadDatabase()
    eq(read2.scannedAt, day0 + 105 * 86400 + 3600, "exact local scan stamp beats day floor")

    _G.Auctionator, ns.db, _G.GetRealmName = prevA, prevDB, prevRealm
end)

test("AH.ImportSnapshot saves to MarketplaceDB and merges into Auctionator safely", function()
    local prevA, prevDB, prevRealm = _G.Auctionator, ns.db, _G.GetRealmName
    _G.GetRealmName = function() return "TestRealm" end
    ns.db = { ah = {} }
    local day0 = 1577826000
    local todayDay = math.floor((time() - day0) / 86400)
    local setPriceCalls = {}
    local rawDB = {
        ["100"] = { m = 5000, l = { [tostring(todayDay + 1)] = 5000 }, h = { [tostring(todayDay + 1)] = 5000 } }, -- strictly newer local day
        ["200"] = { m = 1000, l = { [tostring(todayDay - 2)] = 1000 }, h = { [tostring(todayDay - 2)] = 1000 } }, -- older local day
    }
    _G.Auctionator = {
        Constants = { SCAN_DAY_0 = day0 },
        API = { v1 = { GetAuctionPriceByItemID = function(_, id) return rawDB[tostring(id)] and rawDB[tostring(id)].m end } },
        Database = {
            db = rawDB,
            SetPrice = function(self, key, price)
                setPriceCalls[key] = price
                self.db[key] = { m = price, l = { [tostring(todayDay)] = price }, h = { [tostring(todayDay)] = price } }
            end,
        },
    }
    local nowTs = time()
    local count, imported = ns.AH.ImportSnapshot({ [100] = 2000, [200] = 3500, [300] = 8000 }, nowTs, "Alice")
    eq(count, 3, "all 3 saved to MarketplaceDB")
    eq(imported, 2, "newer local item 100 skipped; 200 & 300 imported")
    eq(rawDB["100"].m, 5000, "item 100 kept newer local price")
    eq(setPriceCalls["200"], 3500, "item 200 imported via SetPrice")
    eq(setPriceCalls["300"], 8000, "item 300 added via SetPrice")

    -- Historical (yesterday) import writes directly with yesterday's string day key
    -- instead of SetPrice, matching Auctionator's key type so GetPriceHistory can sort.
    setPriceCalls = {}
    local yesterdayTs = nowTs - 86400
    local yesterdayKey = tostring(todayDay - 1)
    rawDB["400"] = { m = 900, l = { [tostring(todayDay - 5)] = 900 }, h = { [tostring(todayDay - 5)] = 900 }, a = {} }
    local yCount, yImported = ns.AH.ImportSnapshot({ [400] = 1234 }, yesterdayTs, "Bob")
    eq(yCount, 1); eq(yImported, 1)
    eq(setPriceCalls["400"], nil, "historical import does not stamp today via SetPrice")
    eq(rawDB["400"].m, 1234)
    eq(rawDB["400"].l[yesterdayKey], 1234, "historical day stored under string key")
    eq(rawDB["400"].h[yesterdayKey], 1234, "historical high stored under string key")
    eq(rawDB["400"].l[todayDay - 1], nil, "no numeric day key written to l")
    eq(rawDB["400"].h[todayDay - 1], nil, "no numeric day key written to h")
    local days = {}
    for k in pairs(rawDB["400"].h) do days[#days + 1] = k end
    table.sort(days, function(a, b) return a > b end)
    eq(#days, 2, "Auctionator GetPriceHistory sort succeeds across local and imported days")

    -- Without Auctionator loaded, guild snapshot still powers AH.Available and AH.AuctionPrice.
    _G.Auctionator = nil
    eq(ns.AH.HasAuctionator(), false)
    eq(ns.AH.Available(), true, "guild snapshot makes prices available without Auctionator")
    eq(ns.AH.AuctionPrice(400), 1234)

    _G.Auctionator, ns.db, _G.GetRealmName = prevA, prevDB, prevRealm
end)

test("AH.FilterItems filters and sorts by query, category, craftable, and sort mode", function()
    local entries = {
        { id = 2592, name = "Wool Cloth", price = 1500, age = 1, classID = 7, craftable = false },
        { id = 6887, name = "Spotted Yellowtail", price = 4200, age = 0, classID = 0, craftable = true },
        { id = 2840, name = "Copper Bar", price = 800, age = 3, classID = 7, craftable = true },
    }
    local byPriceDesc = ns.AH.FilterItems(entries, { sort = "price_desc" })
    eq(byPriceDesc[1].id, 6887); eq(byPriceDesc[3].id, 2840)

    local byPriceAsc = ns.AH.FilterItems(entries, { sort = "price_asc" })
    eq(byPriceAsc[1].id, 2840); eq(byPriceAsc[3].id, 6887)

    local byName = ns.AH.FilterItems(entries, { sort = "name" })
    eq(byName[1].id, 2840); eq(byName[2].id, 6887); eq(byName[3].id, 2592)

    local byAge = ns.AH.FilterItems(entries, { sort = "age" })
    eq(byAge[1].id, 6887); eq(byAge[3].id, 2840)

    local tradeOnly = ns.AH.FilterItems(entries, { classID = 7, craftableOnly = true })
    eq(#tradeOnly, 1); eq(tradeOnly[1].id, 2840)

    local byID = ns.AH.FilterItems(entries, { query = "2592" })
    eq(#byID, 1); eq(byID[1].id, 2592)

    -- Favorited items stay pinned to the top across every sort mode, sorted
    -- among themselves by the active sort order.
    local favs = { [2840] = true, [2592] = true }
    local favPriceDesc = ns.AH.FilterItems(entries, { sort = "price_desc", favorites = favs })
    eq(favPriceDesc[1].id, 2592, "higher-priced favorite first")
    eq(favPriceDesc[2].id, 2840, "second favorite pinned above non-favorite 6887")
    eq(favPriceDesc[3].id, 6887, "non-favorite follows pinned items")

    local favPriceAsc = ns.AH.FilterItems(entries, { sort = "price_asc", favorites = favs })
    eq(favPriceAsc[1].id, 2840, "lower-priced favorite first under price_asc")
    eq(favPriceAsc[2].id, 2592)
    eq(favPriceAsc[3].id, 6887)

    local favByName = ns.AH.FilterItems(entries, { sort = "name", favorites = { [2592] = true } })
    eq(favByName[1].id, 2592, "Wool Cloth pinned above Copper Bar when favorited")
    eq(favByName[2].id, 2840)

    local favByAge = ns.AH.FilterItems(entries, { sort = "age", favorites = { [2840] = true } })
    eq(favByAge[1].id, 2840, "oldest item still pinned to top when favorited")
    eq(favByAge[2].id, 6887)

    -- Precomputed nameLower avoids per-compare :lower() allocations.
    local precomputed = {
        { id = 1, name = "Zebra", nameLower = "zebra", price = 100 },
        { id = 2, name = "Apple", nameLower = "apple", price = 200 },
    }
    local sortedPre = ns.AH.FilterItems(precomputed, { sort = "name", query = "app" })
    eq(#sortedPre, 1); eq(sortedPre[1].id, 2)

    local v0 = ns.AH.Version()
    ns.AH.MarkDirty()
    assert(ns.AH.Version() > v0, "MarkDirty increments AH.Version()")

    eq(ns.AH.FormatScanAge(1000, 1030), "just now")
    eq(ns.AH.FormatScanAge(1000, 1000 + 720), "12m ago")
    eq(ns.AH.FormatScanAge(1000, 1000 + 7200), "2h ago")
    eq(ns.AH.FormatScanAge(1000, 1000 + 172800), "2d ago")
    eq(ns.AH.FormatItemAge(0), "Today")
    eq(ns.AH.FormatItemAge(3), "3d ago")
end)

test("AuctionSync encodes and decodes a multi-chunk full scan faithfully", function()
    local prices = {}
    for i = 1, 400 do
        prices[1000 + i * 7] = (i * 137) + (i % 5) * 10000
    end
    local lines, hash, count, totalSeq = ns.AuctionSync.Encode(prices, 1795251763, "Alice")
    eq(count, 400)
    assert(totalSeq >= 5, "packed into multiple chunks, got " .. totalSeq)
    for _, line in ipairs(lines) do
        assert(#line <= 250, "line exceeds 250 bytes: " .. #line)
    end

    local v, stamp, n, h, who = lines[1]:match("^S:(%d+):(%d+):(%d+):(%x+):(.*)$")
    eq(v, "2"); eq(tonumber(stamp), 1795251763); eq(tonumber(n), 400); eq(h, hash); eq(who, "Alice")

    local dec = ns.AuctionSync.NewDecoder(tonumber(stamp), tonumber(n), h, who)
    for i = 2, #lines - 1 do
        local _, chHash, seq, body = lines[i]:match("^D:(%d+):(%x+):(%d+):(.*)$")
        eq(chHash, hash)
        assert(ns.AuctionSync.DecodeChunk(dec, tonumber(seq), body), "chunk " .. seq)
    end
    local _, endHash, endSeq = lines[#lines]:match("^E:(%d+):(%x+):(%d+)$")
    eq(endHash, hash)
    local out, err = ns.AuctionSync.FinishDecode(dec, tonumber(endSeq))
    assert(out, "decode failed: " .. tostring(err))
    for id, price in pairs(prices) do
        eq(out[id], price, "price for " .. id)
    end

    -- Missing chunk is rejected cleanly.
    local badDec = ns.AuctionSync.NewDecoder(tonumber(stamp), tonumber(n), h, who)
    local _, _, seq2, body2 = lines[3]:match("^D:(%d+):(%x+):(%d+):(.*)$")
    eq(ns.AuctionSync.DecodeChunk(badDec, tonumber(seq2), body2), false, "out-of-order chunk rejected")
    local badOut, badErr = ns.AuctionSync.FinishDecode(badDec, totalSeq)
    eq(badOut, nil); eq(badErr, "corrupt")
end)

test("Settings flags gate Auctionator import, guild AH sync, and passive sync", function()
    local prevA, prevDB, prevRealm, prevGuild = _G.Auctionator, ns.db, _G.GetRealmName, _G.IsInGuild
    _G.GetRealmName = function() return "TestRealm" end
    _G.IsInGuild = function() return true end
    local rawDB = {}
    _G.Auctionator = {
        Constants = { SCAN_DAY_0 = 1577826000 },
        API = { v1 = { GetAuctionPriceByItemID = function(_, id) return rawDB[tostring(id)] and rawDB[tostring(id)].m end } },
        Database = { db = rawDB },
    }
    ns.db = { ah = {}, settings = { ahImport = false, ahSync = true, ahAutoSync = true } }
    local count, imported = ns.AH.ImportSnapshot({ [999] = 4321 }, time(), "Alice")
    eq(count, 1, "still saved to MarketplaceDB")
    eq(imported, 0, "ahImport=false skips modifying Auctionator DB")
    eq(rawDB["999"], nil, "Auctionator DB untouched when ahImport=false")

    ns.db.settings.ahSync = false
    local ok, reason = ns.AuctionSync.RequestNewer()
    eq(ok, false); eq(reason, "disabled", "ahSync=false blocks manual check")

    ns.db.settings.ahSync = true
    ns.db.settings.ahAutoSync = false
    local pOk, pReason = ns.AuctionSync.PassiveCheck(true)
    eq(pOk, false); eq(pReason, "disabled", "ahAutoSync=false blocks passive check")

    ns.db.settings.ahAutoSync = true
    _G.Auctionator = nil
    local noAO, noAReason = ns.AuctionSync.PassiveCheck(true)
    eq(noAO, false); eq(noAReason, "disabled", "passive sync only runs when Auctionator is installed")

    _G.Auctionator, ns.db, _G.GetRealmName, _G.IsInGuild = prevA, prevDB, prevRealm, prevGuild
end)

test("Data.List auto-expands collapsed headers on search and merges duplicate profession IDs", function()
    local crafters = {
        {
            key = "Alice", name = "Alice", state = "addon",
            professions = {
                -- Secondary Forever skill-line ID sharing the canonical name "Blacksmithing".
                [2477] = {
                    id = 2477, name = "Blacksmithing", skill = 200, maxSkill = 300,
                    recipes = { [501] = 10 },
                    categories = { [10] = { name = "Weapons", parent = 0 } },
                },
            },
        },
    }
    local catalog = { [164] = { [502] = { s = 150, src = "t" } } }
    local recipes = ns.Data.Index(crafters, catalog, { [164] = "Blacksmithing" })
    eq(recipes[501].prof, 164, "secondary skill-line ID merges into canonical Blacksmithing tab")

    local meta = { [501] = { name = "Iron Sword" }, [502] = { name = "Steel Axe" } }
    local metaOf = function(id) return meta[id] end
    local collapsed = { Weapons = true, [ns.Data.NOBODY] = true }

    -- Without a query, collapsed groups stay collapsed.
    local browsed = ns.Data.List(recipes, { prof = 164, query = "", collapsed = collapsed }, metaOf, function() end)
    eq(#browsed, 2, "only the two collapsed headers are emitted")
    eq(browsed[1].collapsed, true)
    eq(browsed[2].collapsed, true)

    -- With a query, matching recipes expand out of collapsed groups (including Not in your guild).
    local found = ns.Data.List(recipes, { prof = 164, query = "axe", collapsed = collapsed }, metaOf, function() end)
    eq(#found, 2, "header + matching recipe expanded")
    eq(found[1].collapsed, false)
    eq(found[2].name, "Steel Axe")

    -- Empty or missing meta.name is flagged unresolved rather than rendering blank.
    local unresolved = ns.Data.List(recipes, { prof = 164, query = "", collapsed = {} }, function() return { name = "" } end, function() end)
    eq(unresolved[2].name, "Recipe 501")
    eq(unresolved[2].unresolved, true)
end)

test("AH.HookScans attaches late, tracks ProcessScan/SetPrice/ScanComplete/RegisterForDBUpdate", function()
    local prevA, prevDB, prevRealm, prevHook, prevTimer, prevNow, prevChar =
        _G.Auctionator, ns.db, _G.GetRealmName, _G.hooksecurefunc, _G.C_Timer, ns.Now, ns.char
    local fakeNow = 1795260000
    ns.Now = function() return fakeNow end
    ns.char = { name = "Alice", rosterName = "Alice" }
    _G.GetRealmName = function() return "HookRealm" end
    ns.db = { ah = {} }
    _G.hooksecurefunc = function(tbl, name, fn)
        local orig = tbl[name]
        tbl[name] = function(...)
            orig(...)
            fn(...)
        end
    end
    local pending = {}
    _G.C_Timer = { After = function(_, fn) pending[#pending + 1] = fn end }
    local function flushTimers()
        local batch = pending
        pending = {}
        for _, fn in ipairs(batch) do fn() end
    end

    -- No Auctionator yet: HookScans records callback and returns false.
    _G.Auctionator = nil
    local calls = {}
    eq(ns.AH.HookScans(function(n, isFull) calls[#calls + 1] = { n = n, full = isFull } end), false)

    -- Auctionator initializes later with ProcessScan, SetPrice, and IncrementalScan.Events.ScanComplete.
    local listeners = {}
    local rawDB = {}
    local dbObj = {
        db = rawDB,
        ProcessScan = function() end,
        SetPrice = function(self, key, price) self.db[key] = { m = price } end,
    }
    _G.Auctionator = {
        Database = dbObj,
        IncrementalScan = { Events = { ScanComplete = "INC_SCAN_COMPLETE" } },
        EventBus = {
            Register = function(_, listener, events)
                for _, ev in ipairs(events) do listeners[ev] = listener end
            end,
        },
    }
    eq(ns.AH.HookScans(), true, "late retry attaches hooks cleanly")

    -- A first update and even a large burst of individual writes are not
    -- evidence that a full scan completed.
    dbObj:SetPrice("1", 250)
    flushTimers()
    eq(calls[1].full, false, "first SetPrice is partial")
    for i = 1, 50000 do dbObj:SetPrice("2", i) end
    eq(#pending, 1, "one timer per burst")
    flushTimers()
    eq(calls[2].full, false, "large SetPrice burst remains partial")
    eq(ns.AH.Store(false), nil, "partial updates cannot advance the scan stamp")
    calls = {}

    -- ProcessScan followed by ScanComplete records timestamp once and cancels stale debounce timer.
    local scanBatch = {}
    for i = 1, 25 do scanBatch[tostring(i)] = { { price = 100 } } end
    dbObj:ProcessScan(scanBatch)
    listeners["INC_SCAN_COMPLETE"]:ReceiveEvent("INC_SCAN_COMPLETE")
    flushTimers()
    eq(#calls, 1, "ScanComplete cancels pending debounce so callback fires once")
    eq(calls[1].n, 25)
    eq(calls[1].full, true)
    eq(ns.db.ah["HookRealm"].localScannedAt, fakeNow)
    eq(ns.db.ah["HookRealm"].localBy, "Alice")

    -- Single SetPrice update fires callback (isFull=false) and bumps version without overwriting scan stamp.
    fakeNow = fakeNow + 600
    local vBefore = ns.AH.Version()
    dbObj:SetPrice("100", 555)
    flushTimers()
    eq(#calls, 2)
    eq(calls[2].full, false)
    assert(ns.AH.Version() > vBefore, "SetPrice bumps AH.Version()")
    eq(ns.db.ah["HookRealm"].localScannedAt, fakeNow - 600, "single SetPrice keeps previous full scan stamp")

    -- RegisterForDBUpdate fallback works even when Auctionator.Database is absent.
    local dbUpdateCb
    _G.Auctionator = {
        API = { v1 = { RegisterForDBUpdate = function(_, cb) dbUpdateCb = cb end } },
    }
    -- Note: hookedDB is still the previous dbObj from above, so pass a fresh nil-DB call
    -- only verifies RegisterForDBUpdate attaches and fires callback when invoked.
    eq(ns.AH.HookScans(), true)
    assert(dbUpdateCb ~= nil, "RegisterForDBUpdate callback registered")
    dbUpdateCb()
    flushTimers()
    eq(#calls, 3, "RegisterForDBUpdate triggers scan callback")

    _G.Auctionator, ns.db, _G.GetRealmName, _G.hooksecurefunc, _G.C_Timer, ns.Now, ns.char =
        prevA, prevDB, prevRealm, prevHook, prevTimer, prevNow, prevChar
end)

test("Sync.Djb2Step matches Sync.Djb2 across arbitrary chunk boundaries", function()
    local text = "100=2500,200=4500,300=99999,12640=500000"
    local h = ns.Sync.DJB2_INIT
    h = ns.Sync.Djb2Step(h, text:sub(1, 12))
    h = ns.Sync.Djb2Step(h, text:sub(13, 25))
    h = ns.Sync.Djb2Step(h, text:sub(26))
    eq(string.format("%08x", h), ns.Sync.Djb2(text), "streaming djb2 matches single-pass")
end)

test("AH caches ReadDatabase/BestSnapshot, slices async reads/imports, and tracks KnownStamp in O(1)", function()
    local prevA, prevDB, prevRealm, prevTimer = _G.Auctionator, ns.db, _G.GetRealmName, _G.C_Timer
    _G.GetRealmName = function() return "SliceRealm" end
    ns.db = { ah = {}, settings = { ahImport = true } }
    local day0 = 1577826000
    local todayDay = math.floor((time() - day0) / 86400)
    local raw = {}
    for i = 1, 1500 do
        raw[tostring(i)] = { m = 100 + i, h = { [tostring(todayDay - 1)] = 100 + i } }
    end
    _G.Auctionator = { Constants = { SCAN_DAY_0 = day0 }, Database = { db = raw } }
    ns.AH.MarkDirty()

    -- KnownStamp is O(1) and does not populate the DB cache.
    eq(ns.AH.HasCachedSnapshot(), false)
    eq(ns.AH.KnownStamp(), 0)
    eq(ns.AH.HasCachedSnapshot(), false, "KnownStamp does not read Auctionator DB")

    -- Async read slices 1500 entries across multiple frames and coalesces concurrent callers.
    local queue = {}
    _G.C_Timer = { After = function(_, fn) queue[#queue + 1] = fn end }
    local snapA, snapB
    ns.AH.BestSnapshotAsync(function(s) snapA = s end, true)
    ns.AH.BestSnapshotAsync(function(s) snapB = s end, true)
    assert(snapA == nil and #queue == 1, "deferred async read coalesces callers onto one job")
    local steps = 0
    while #queue > 0 do
        local fn = table.remove(queue, 1)
        fn()
        steps = steps + 1
    end
    assert(steps >= 3, "1500-entry DB split across multiple frames, got " .. steps)
    eq(snapA.count, 1500)
    eq(snapB.count, 1500)
    eq(ns.AH.HasCachedSnapshot(), true)
    eq(ns.AH.KnownStamp(), 0, "an item history date alone cannot establish full scan completion")
    assert(ns.AH.BestSnapshot() == snapA, "subsequent BestSnapshot returns cached table")

    -- MarkDirty invalidates cache; deleting the active cursor key mid-read restarts cleanly.
    ns.AH.MarkDirty()
    local snapC
    ns.AH.ReadDatabaseAsync(function(r) snapC = r end, true)
    local firstStep = table.remove(queue, 1)
    firstStep()
    local cur
    for _ = 1, 200 do
        cur = next(raw, cur)
    end
    raw[cur] = nil -- invalidates the exact cursor key held by the in-flight reader
    while #queue > 0 do
        table.remove(queue, 1)()
    end
    eq(snapC.count, 1499, "mid-read cursor deletion restarts cleanly")

    -- ImportSnapshotAsync slices >250 items across frames and imports all into Auctionator.
    local incomingPrices = {}
    for i = 1, 600 do
        incomingPrices[20000 + i] = 5000 + i
    end
    local gotCount, gotImported
    ns.AH.ImportSnapshotAsync(incomingPrices, time(), "Alice", function(c, imp)
        gotCount, gotImported = c, imp
    end)
    assert(gotImported == nil and #queue > 0, "600-item import splits across frames")
    local impSteps = 0
    while #queue > 0 do
        table.remove(queue, 1)()
        impSteps = impSteps + 1
    end
    assert(impSteps >= 2, "import ran in multiple slices")
    eq(gotCount, 600)
    eq(gotImported, 600)
    eq(raw["20600"].m, 5600)

    _G.Auctionator, ns.db, _G.GetRealmName, _G.C_Timer = prevA, prevDB, prevRealm, prevTimer
    ns.AH.MarkDirty()
end)

test("AuctionSync guards combat, skips sync DB reads in CHAT_MSG_ADDON, and suppresses losing offers", function()
    local prevA, prevDB, prevRealm, prevGuild, prevTimer, prevCombat, prevSend, prevSelf =
        _G.Auctionator, ns.db, _G.GetRealmName, _G.IsInGuild, _G.C_Timer, _G.InCombatLockdown, ns.Sync.Send, ns.Sync.selfName
    _G.GetRealmName = function() return "CombatRealm" end
    _G.IsInGuild = function() return true end
    ns.db = { ah = {}, settings = { ahSync = true, ahAutoSync = true, ahImport = true } }
    ns.Sync.selfName = "Me-CombatRealm"
    local sent = {}
    ns.Sync.Send = function(_, text) sent[#sent + 1] = text end
    local queue = {}
    _G.C_Timer = { After = function(_, fn) queue[#queue + 1] = fn end }
    local raw = { ["2592"] = { m = 1500, h = { [2500] = 1500 } } }
    _G.Auctionator = { Constants = { SCAN_DAY_0 = 1577826000 }, API = { v1 = {} }, Database = { db = raw } }
    ns.AH.MarkDirty()
    ns.AuctionSync.Reset()

    ns.AH.RecordLocalScan(time(), "Me")
    -- In combat: Q and passive S do nothing and never read Auctionator DB.
    _G.InCombatLockdown = function() return true end
    ns.AuctionSync.OnMessage("MktAH", "Q:2:100", "GUILD", "Eve-CombatRealm")
    ns.AuctionSync.OnMessage("MktAH", "S:2:" .. (time() + 100) .. ":1:deadbeef:Dan", "GUILD", "Dan-CombatRealm")
    eq(#queue, 0, "combat Q and passive S queue no background work")
    eq(#sent, 0, "combat Q sends no offer")
    eq(ns.AH.HasCachedSnapshot(), false, "combat Q/S never read Auctionator DB")

    -- Out of combat: Q defers DB work off CHAT_MSG_ADDON, and a newer rival O aborts our offer.
    _G.InCombatLockdown = function() return false end
    ns.db.settings.ahAutoSync = false -- isolate rival offer suppression from passive auto-pull
    ns.AuctionSync.OnMessage("MktAH", "Q:2:100", "GUILD", "Eve-CombatRealm")
    eq(ns.AH.HasCachedSnapshot(), false, "Q does not read DB synchronously inside CHAT_MSG_ADDON")
    eq(#queue, 2, "Q defers snapshot read and schedules a slow-response notice")
    ns.AuctionSync.OnMessage("MktAH", "O:2:" .. (time() + 500) .. ":10:abcdef01", "GUILD", "Rival-CombatRealm")
    while #queue > 0 do
        table.remove(queue, 1)()
    end
    eq(#sent, 0, "newer rival offer arriving during async prep suppresses our offer")

    _G.Auctionator, ns.db, _G.GetRealmName, _G.IsInGuild, _G.C_Timer, _G.InCombatLockdown, ns.Sync.Send, ns.Sync.selfName =
        prevA, prevDB, prevRealm, prevGuild, prevTimer, prevCombat, prevSend, prevSelf
    ns.AuctionSync.Reset()
    ns.AH.MarkDirty()
end)

test("AH.RepairDatabase and RepairDatabaseAsync normalize numeric Auctionator history day keys", function()
    local prevA, prevTimer, prevCombat = _G.Auctionator, _G.C_Timer, _G.InCombatLockdown
    local rawDB = {
        __dbversion = 7,
        -- Mixed string + numeric keys (the exact condition that crashes Auctionator's GetPriceHistory).
        ["100"] = { m = 2000, l = { ["2517"] = 1800, [2528] = 2000 }, h = { ["2517"] = 2200, [2528] = 2000 }, a = { [2528] = 4 } },
        -- Overlapping numeric + string key on the same day merges min for l and max for h/a.
        ["200"] = { m = 1500, l = { ["2528"] = 1600, [2528] = 1400 }, h = { ["2528"] = 1600, [2528] = 1900 }, a = { ["2528"] = 2, [2528] = 5 } },
        -- Clean entry untouched.
        ["300"] = { m = 500, l = { ["2520"] = 500 }, h = { ["2520"] = 500 }, a = { ["2520"] = 1 } },
    }
    _G.Auctionator = { Database = { db = rawDB } }

    local repaired = ns.AH.RepairDatabase()
    eq(repaired, 2, "repaired both corrupted entries")
    eq(rawDB["100"].l[2528], nil, "numeric key removed from l")
    eq(rawDB["100"].h[2528], nil, "numeric key removed from h")
    eq(rawDB["100"].a[2528], nil, "numeric key removed from a")
    eq(rawDB["100"].l["2528"], 2000, "moved l value to string key")
    eq(rawDB["100"].h["2528"], 2000, "moved h value to string key")
    eq(rawDB["100"].a["2528"], 4, "moved a value to string key")
    eq(rawDB["200"].l["2528"], 1400, "merged l keeps lower price")
    eq(rawDB["200"].h["2528"], 1900, "merged h keeps higher price")
    eq(rawDB["200"].a["2528"], 5, "merged a keeps higher count")

    local days = {}
    for k in pairs(rawDB["100"].h) do days[#days + 1] = k end
    table.sort(days, function(a, b) return a > b end)
    eq(days[1], "2528"); eq(days[2], "2517")

    -- Async repair time-slices large DBs, pauses in combat, and runs only once per DB table.
    local bigDB = {}
    for i = 1, 500 do
        bigDB[tostring(i)] = { m = 100, l = { [2528] = 100 }, h = { [2528] = 100 } }
    end
    _G.Auctionator = { Database = { db = bigDB } }
    local queue = {}
    _G.C_Timer = { After = function(_, fn) queue[#queue + 1] = fn end }
    _G.InCombatLockdown = function() return true end

    local asyncCount
    ns.AH.RepairDatabaseAsync(function(n) asyncCount = n end)
    eq(asyncCount, nil, "paused while in combat")
    eq(#queue, 1, "scheduled combat retry")

    _G.InCombatLockdown = function() return false end
    local steps = 0
    while #queue > 0 do
        steps = steps + 1
        table.remove(queue, 1)()
    end
    assert(steps >= 2, "large DB repaired across multiple frames")
    eq(asyncCount, 500, "all 500 entries repaired asynchronously")
    eq(bigDB["500"].h["2528"], 100); eq(bigDB["500"].h[2528], nil)

    local secondCount
    ns.AH.RepairDatabaseAsync(function(n) secondCount = n end)
    eq(secondCount, 0, "already-repaired DB is skipped on subsequent calls")
    eq(#queue, 0, "no extra timers queued for already-repaired DB")

    _G.Auctionator, _G.C_Timer, _G.InCombatLockdown = prevA, prevTimer, prevCombat
end)

test("Data.FormatSkill and Data.ProfessionSkillsText format skills without recipe counts", function()
    eq(ns.Data.FormatSkill(215, 300), "215/300")
    eq(ns.Data.FormatSkill(150, 0), "150")
    eq(ns.Data.FormatSkill(0, 300), "")
    eq(ns.Data.FormatSkill(nil, nil), "")
    local text = ns.Data.ProfessionSkillsText({
        [185] = { name = "Cooking", skill = 225, maxSkill = 300, recipes = { [1] = 1, [2] = 1 } },
        [164] = { name = "Blacksmithing", skill = 300, maxSkill = 300, recipes = { [3] = 1 } },
    })
    eq(text, "Blacksmithing 300, Cooking 225")
end)

test("Data.Members exposes maxSkill alongside skill", function()
    local c = ctx()
    c.own[1].professions[164].skill = 215
    c.own[1].professions[164].maxSkill = 300
    local crafters = ns.Data.Crafters(c)
    local recipes = ns.Data.Index(crafters)
    local members = ns.Data.Members(recipes, 164)
    local billy
    for _, m in ipairs(members) do if m.name == "Billy Joel" then billy = m end end
    eq(billy.skill, 215)
    eq(billy.maxSkill, 300)
end)

test("Data.GuildUsers classifies active addon users, synced, offline, and missing online members", function()
    local c = ctx()
    c.seen["Newbie-Mirage"] = 999 -- active addon user with 0 professions scanned
    c.roster["Newbie"] = { online = true, class = "MAGE" }
    c.roster["NoAddonGuy"] = { online = true, class = "ROGUE" }
    c.roster["OfflineNoAddon"] = { online = false, class = "PRIEST", lastOnline = 7200 }

    local users, summary = ns.Data.GuildUsers(c)
    local byName = {}
    for _, u in ipairs(users) do byName[u.name] = u end

    eq(byName["Billy Joel"].status, "you")
    eq(byName["Billy Joel"].active, true)
    eq(byName["Dan Pal"].status, "addon")
    eq(byName["Dan Pal"].active, true)
    eq(byName["Newbie"].status, "addon", "seen addon user included even with 0 professions")
    eq(byName["Newbie"].hasRecipes, false)
    eq(byName["Fenna Frost"].status, "noaddon")
    eq(byName["Fenna Frost"].hasAddon, true)
    eq(byName["Kael Sun"].status, "offline")
    eq(byName["NoAddonGuy"].status, "missing")
    eq(byName["NoAddonGuy"].hasAddon, false)
    eq(byName["OfflineNoAddon"].status, "missing_offline", "offline guildmates without Marketplace included for Show missing")
    eq(byName["OfflineNoAddon"].hasAddon, false)
    eq(byName["OfflineNoAddon"].online, false)

    eq(summary.onlineAddon, 3, "Billy Joel + Dan Pal + Newbie")
    eq(summary.syncedTotal, 6, "2 own + Dan + Newbie + Fenna + Kael")
    eq(summary.onlineTotal, 5, "Billy + Dan + Newbie + Fenna + NoAddonGuy")

    local addonOnly = ns.Data.FilterGuildUsers(users, { showMissing = false })
    eq(#addonOnly, 6, "missing users hidden by default")
    local allWithMissing = ns.Data.FilterGuildUsers(users, { showMissing = true })
    eq(#allWithMissing, 8, "all 8 guildmates shown when showMissing is enabled (including offline without addon)")
    local onlineWithMissing = ns.Data.FilterGuildUsers(users, { onlineOnly = true, showMissing = true })
    eq(#onlineWithMissing, 5, "all 5 online guildmates shown when showMissing + onlineOnly")
    local searched = ns.Data.FilterGuildUsers(users, { query = "newb" })
    eq(#searched, 1); eq(searched[1].name, "Newbie")

    -- Duplicate short names (e.g. "Dan Pal" empty + "Dan Pal-Mirage" populated) deterministically prefer populated/newer.
    c.guildData["Dan Pal-Mirage"] = { professions = { [185] = { name = "Cooking", skill = 250, recipes = { [7] = 1 } } }, updated = 500 }
    c.guildData["Dan Pal"] = { professions = {}, updated = 100 }
    local deduped = ns.Data.GuildUsers(c)
    local danEntry
    for _, u in ipairs(deduped) do if u.name == "Dan Pal" then danEntry = u end end
    eq(danEntry.profText, "Cooking 250")
    eq(danEntry.profSlots[3].skill, 250, "roster entries carry their profession columns")
end)

test("Data.ProfessionSlots puts the two highest primaries first, then fixed secondary columns", function()
    local slots = ns.Data.ProfessionSlots({
        [129] = { name = "First Aid", skill = 300 },
        [197] = { name = "Tailoring", skill = 255 },
        [164] = { name = "Blacksmithing", skill = 300 },
        [186] = { name = "Mining", skill = 40 },
        [356] = { name = "Fishing" },
    })
    eq(#slots, 5)
    eq(slots[1].id, 164); eq(slots[1].skill, 300)
    eq(slots[2].id, 197); eq(slots[2].skill, 255)
    eq(slots[3], false, "no Cooking")
    eq(slots[4].id, 129)
    eq(slots[5].id, 356); eq(slots[5].skill, 0)

    local empty = ns.Data.ProfessionSlots()
    eq(#empty, 5)
    for _, slot in ipairs(empty) do eq(slot, false) end
end)

test("Data.GuildUsers suppresses Forever First Last duplicate for partial own character", function()
    local users, summary = ns.Data.GuildUsers({
        own = {
            { key = "Player-1-A", name = "Billy", class = "WARRIOR", current = true, partial = true, professions = {} },
        },
        guildData = {},
        seen = {},
        roster = {
            ["Billy Joel"] = { online = true, class = "WARRIOR" },
            ["Billy Idol"] = { online = true, class = "MAGE" },
            ["Jane Doe"] = { online = false, class = "PRIEST", lastOnline = 3600 },
        },
        trustRoster = true,
    })
    local byName = {}
    for _, u in ipairs(users) do byName[u.name] = u end
    assert(byName["Billy"] and byName["Billy"].status == "you", "partial own character present as you")
    eq(byName["Billy Joel"], nil, "unambiguous First Last match on roster is not duplicated as missing")
    assert(byName["Billy Idol"] and byName["Billy Idol"].status == "missing", "different-class guildmate sharing first name is kept")
    assert(byName["Jane Doe"] and byName["Jane Doe"].status == "missing_offline", "offline guildmate without addon kept")
    eq(summary.onlineAddon, 1)
    eq(summary.onlineTotal, 2, "Billy + Billy Idol (no double count for Billy Joel)")
end)

test("Data.MailBody formats friendly notes for ready and leveling guildmates", function()
    eq(ns.Data.MailBody("Alchemy", 285, 285, true), "You have 285 alchemy and don't have this pattern yet, enjoy!")
    eq(ns.Data.MailBody("Alchemy", 285, 0, true), "You have alchemy and don't have this pattern yet, enjoy!")
    eq(ns.Data.MailBody("Alchemy", 285, 210, false), "For when you get 285 alchemy, here's a pattern for you!")
    eq(ns.Data.MailBody("First Aid", 0, 0, false), "For when you level first aid, here's a pattern for you!")
end)

test("Data.MailSuggestions matches tradeable bag patterns to guildmates and excludes self/bound/known", function()
    local catalog = {
        [171] = {
            [17553] = { s = 285, t = 13480 },       -- Elixir of Mongoose (tradeable)
            [17554] = { s = 300, t = 13481, b = 1 }, -- BoP catalog pattern
            [17555] = { s = 290, t = 13482 },       -- only too-low guildies
        },
    }
    local patternIndex = ns.Data.PatternIndex(catalog)
    eq(patternIndex[13481].bound, true, "PatternIndex flags BoP recipes")
    eq(patternIndex[13480].bound, nil)

    local crafters = {
        -- Current character can learn it, but must never be suggested as a mail recipient.
        { key = "Me", name = "Me", state = "you", mine = true, professions = {
            [171] = { id = 171, name = "Alchemy", skill = 300, recipes = {} },
        } },
        -- Already knows 17553.
        { key = "Known", name = "Known", state = "addon", professions = {
            [171] = { id = 171, name = "Alchemy", skill = 300, recipes = { [17553] = 1 } },
        } },
        -- Can learn 17553 (online).
        { key = "Dan", name = "Dan", class = "MAGE", state = "addon", professions = {
            [171] = { id = 171, name = "Alchemy", skill = 285, recipes = {} },
        } },
        -- Can learn 17553 (offline, stored under a secondary Forever skill-line ID).
        { key = "Alice", name = "Alice", class = "PRIEST", state = "offline", professions = {
            [2485] = { id = 2485, name = "Alchemy", skill = 288, recipes = {} },
        } },
        -- Needs higher skill for both 17553 and 17555.
        { key = "Eve", name = "Eve", class = "DRUID", state = "offline", professions = {
            [171] = { id = 171, name = "Alchemy", skill = 210, recipes = {} },
        } },
        { key = "Zed", name = "Zed", class = "WARLOCK", state = "addon", professions = {
            [171] = { id = 171, name = "Alchemy", skill = 260, recipes = {} },
        } },
    }
    local recipes = ns.Data.Index(crafters, catalog, { [171] = "Alchemy" })
    local bags = {
        { itemID = 99999, bag = 0, slot = 1, count = 1, name = "Hearthstone" },
        { itemID = 13480, bag = 0, slot = 2, count = 1, name = "Recipe: Elixir of Mongoose", quality = 2 },
        { itemID = 13480, bag = 0, slot = 3, count = 1, name = "Recipe: Elixir of Mongoose", quality = 2 }, -- duplicate copy
        { itemID = 13481, bag = 0, slot = 4, count = 1, name = "Recipe: BoP Flask", quality = 3 },          -- BoP in catalog
        { itemID = 13482, bag = 0, slot = 5, count = 1, name = "Recipe: Soulbound Copy", bound = true },   -- bound in bag
        { itemID = 13482, bag = 0, slot = 6, count = 1, name = "Recipe: High Skill Potion", quality = 2 }, -- tooLow only
    }

    local suggestions = ns.Data.MailSuggestions(bags, recipes, crafters, patternIndex)
    eq(#suggestions, 2, "only the two tradeable patterns with needy guildmates")
    eq(suggestions[1].itemID, 13480, "pattern with ready recipients comes first")
    eq(suggestions[1].count, 2, "duplicate bag copies collapsed with count")
    eq(suggestions[1].canLearnCount, 2)
    eq(suggestions[1].knownCount, 1)

    local names = {}
    for _, r in ipairs(suggestions[1].recipients) do
        names[#names + 1] = r.name .. ":" .. (r.canLearn and "ok" or "low")
    end
    eq(table.concat(names, ","), "Dan:ok,Alice:ok,Zed:low,Eve:low",
        "canLearn online-first, then tooLow highest-skill-first; self and known excluded")
    eq(suggestions[1].recipients[1].body, "You have 285 alchemy and don't have this pattern yet, enjoy!")
    eq(suggestions[1].recipients[3].body, "For when you get 285 alchemy, here's a pattern for you!")

    -- Second recipe only has too-low recipients (Alice 288, Dan 285, Zed 260, Eve 210; Known 300 can learn!).
    eq(suggestions[2].itemID, 13482)

    -- MailRows flattens and respects collapsed state.
    local rows = ns.Data.MailRows(suggestions, {})
    eq(rows[1].header, true)
    eq(rows[2].recipient.name, "Dan")
    local collapsedRows = ns.Data.MailRows(suggestions, { [13480] = true })
    eq(collapsedRows[1].header, true)
    eq(collapsedRows[1].collapsed, true)
    eq(collapsedRows[2].header, true, "collapsed recipe hides its recipient rows")
end)

assert(loadfile("tests/auction_sync.lua"))(test, eq)

print(passed .. " passed, " .. failed .. " failed")
if failed > 0 then
    os.exit(1)
end
