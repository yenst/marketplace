local _, ns = ...

-- Optional Auctionator integration through its public API (Auctionator.API.v1)
-- plus direct database reading/importing for the in-addon Auction House tab and
-- guild price sync. Works without Auctionator when guild-shared prices exist.
local AH = {}
ns.AH = AH

local CALLER = "Marketplace"
local DAY_SECONDS = 86400
local DEFAULT_SCAN_DAY_0 = 1577826000 -- Jan 1, 2020 UTC (Auctionator's default epoch)
local FULL_SCAN_MIN_ITEMS = 20
local SCAN_DEBOUNCE = 2

AH.SORTS = {
    { id = "price_desc", label = "Price: High to Low", buttonLabel = "Sort: Price (high)" },
    { id = "price_asc", label = "Price: Low to High", buttonLabel = "Sort: Price (low)" },
    { id = "name", label = "Name", buttonLabel = "Sort: Name" },
    { id = "age", label = "Age: Newest", buttonLabel = "Sort: Age" },
}

local SORT_BY_ID = {}
for _, info in ipairs(AH.SORTS) do
    SORT_BY_ID[info.id] = info
end

function AH.SortInfo(id)
    return SORT_BY_ID[id]
end

-- Public Auctionator API wrappers -------------------------------------------

local function api()
    local a = _G.Auctionator
    return type(a) == "table" and type(a.API) == "table" and type(a.API.v1) == "table" and a.API.v1 or nil
end

local function call(name, ...)
    local v1 = api()
    if not v1 or type(v1[name]) ~= "function" then
        return nil
    end
    local ok, result = pcall(v1[name], CALLER, ...)
    if ok then
        return result
    end
    return nil
end

function AH.HasAuctionator()
    return api() ~= nil
end

-- Realm-scoped SavedVariables bucket for shared AH snapshots and scan stamps.
function AH.RealmKey()
    local realm = GetRealmName and GetRealmName()
    if realm and realm ~= "" then
        return realm
    end
    if ns.char and ns.char.realm and ns.char.realm ~= "" then
        return ns.char.realm
    end
    return "default"
end

function AH.Store(create)
    if not ns.db then
        return nil
    end
    if not ns.db.ah then
        if not create then
            return nil
        end
        ns.db.ah = {}
    end
    local key = AH.RealmKey()
    if not ns.db.ah[key] and create then
        ns.db.ah[key] = {}
    end
    return ns.db.ah[key]
end

local function savedSnapshot()
    local store = AH.Store(false)
    if store and type(store.prices) == "table" and next(store.prices) ~= nil then
        return store
    end
    return nil
end

function AH.Available()
    return api() ~= nil or savedSnapshot() ~= nil
end

-- Internal Auctionator DB helpers -------------------------------------------

local function scanDay0()
    local a = _G.Auctionator
    local c = type(a) == "table" and type(a.Constants) == "table" and a.Constants
    if c and type(c.SCAN_DAY_0) == "number" then
        return c.SCAN_DAY_0
    end
    return DEFAULT_SCAN_DAY_0
end

local function dayFromTime(ts)
    return math.floor(((ts or ns.Now()) - scanDay0()) / DAY_SECONDS)
end

local function timeFromDay(day)
    return scanDay0() + day * DAY_SECONDS
end

function AH.TodayDay()
    return dayFromTime(ns.Now())
end

local function auctionatorDBObject()
    local a = _G.Auctionator
    if type(a) == "table" and type(a.Database) == "table" then
        return a.Database
    end
    return nil
end

-- Resolves Auctionator's active realm price table, falling back to the global
-- SavedVariable table if Database.db isn't exposed directly.
local function databaseTable()
    local dbObj = auctionatorDBObject()
    if dbObj and type(dbObj.db) == "table" then
        return dbObj.db
    end
    local saved = _G.AUCTIONATOR_PRICE_DATABASE
    if type(saved) ~= "table" then
        return nil
    end
    local a = _G.Auctionator
    local vars = type(a) == "table" and type(a.Variables) == "table" and a.Variables
    if vars and type(vars.GetConnectedRealmRoot) == "function" then
        local ok, root = pcall(vars.GetConnectedRealmRoot)
        if ok and root and type(saved[root]) == "table" then
            return saved[root]
        end
    end
    local realm = AH.RealmKey()
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    local candidates = {
        faction and (realm .. "_" .. faction) or nil,
        faction and (realm .. " " .. faction) or nil,
        realm,
    }
    for _, key in ipairs(candidates) do
        if type(saved[key]) == "table" then
            return saved[key]
        end
    end
    return nil
end

local function parseNumericItemID(key)
    if type(key) == "number" and key > 0 and key == math.floor(key) then
        return key
    end
    if type(key) == "string" then
        local digits = key:match("^(%d+)$")
        if digits then
            local id = tonumber(digits)
            if id and id > 0 then
                return id
            end
        end
    end
    return nil
end

-- Parses an Auctionator DB key into (itemID, isExact). Supports plain item IDs
-- ("2592") as well as gear/random-enchant keys ("g:1234:55", "gr:1234:55:12").
-- Battle pet keys ("p:...") and metadata ("__dbversion") return nil.
local function parseDatabaseKey(key)
    local exact = parseNumericItemID(key)
    if exact then
        return exact, true
    end
    if type(key) == "string" then
        local gearDigits = key:match("^gr?:(%d+):")
        if gearDigits then
            local id = tonumber(gearDigits)
            if id and id > 0 then
                return id, false
            end
        end
    end
    return nil, false
end

local function entryPrice(entry)
    if type(entry) == "table" and type(entry.m) == "number" and entry.m > 0 then
        return math.floor(entry.m + 0.5)
    end
    if type(entry) == "number" and entry > 0 then
        return math.floor(entry + 0.5)
    end
    return nil
end

local function entryMaxDay(entry)
    if type(entry) ~= "table" then
        return nil
    end
    local best
    for _, field in ipairs({ "l", "h" }) do
        local hist = entry[field]
        if type(hist) == "table" then
            for day in pairs(hist) do
                local n = tonumber(day)
                if n and (not best or n > best) then
                    best = n
                end
            end
        end
    end
    return best
end

-- Merges one Auctionator DB entry into the output maps. Exact numeric keys
-- always win over gear-variant keys; among variants, the lowest price wins.
local function mergeDatabaseEntry(prices, days, exactSet, id, isExact, price, day)
    local isNew = prices[id] == nil
    if isExact then
        exactSet[id] = true
        prices[id] = price
        if day then
            days[id] = day
        end
        return isNew
    end
    if exactSet[id] then
        return false
    end
    if isNew or price < prices[id] then
        prices[id] = price
    end
    if day and (not days[id] or day > days[id]) then
        days[id] = day
    end
    return isNew
end

-- Reads every item price from Auctionator's in-memory database (plain IDs and
-- gear-variant keys). Returns { prices = { [id] = copper },
-- days = { [id] = scanDay }, scannedAt = epoch, count = n } or nil.
function AH.ReadDatabase()
    local db = databaseTable()
    if not db then
        return nil
    end
    local prices, days, exactSet = {}, {}, {}
    local count, latestDay = 0, nil
    for key, entry in pairs(db) do
        local id, isExact = parseDatabaseKey(key)
        local price = id and entryPrice(entry)
        if id and price then
            local d = entryMaxDay(entry)
            if mergeDatabaseEntry(prices, days, exactSet, id, isExact, price, d) then
                count = count + 1
            end
            if d and (not latestDay or d > latestDay) then
                latestDay = d
            end
        end
    end
    local store = AH.Store(false)
    local localAt = (store and store.localScannedAt) or 0
    local dayAt = latestDay and math.min(ns.Now(), timeFromDay(latestDay)) or 0
    local scannedAt = math.max(localAt, dayAt)
    return {
        prices = prices,
        days = days,
        scannedAt = scannedAt,
        count = count,
    }
end

-- Merges received prices into Auctionator's internal database without
-- overwriting entries from a strictly newer local scan.
-- Returns importedCount, skippedCount.
local importing = false
local ignoreUpdatesUntil = 0

local function writeAuctionatorEntry(db, dbObj, key, price, importDay, todayDay)
    if importDay == todayDay and dbObj and type(dbObj.SetPrice) == "function" then
        local ok = pcall(dbObj.SetPrice, dbObj, key, price)
        if ok then
            return true
        end
    end
    local entry = type(db[key]) == "table" and db[key] or { m = price, h = {}, l = {}, a = {} }
    entry.m = price
    entry.l = type(entry.l) == "table" and entry.l or {}
    entry.h = type(entry.h) == "table" and entry.h or {}
    entry.a = type(entry.a) == "table" and entry.a or {}
    entry.l[importDay] = entry.l[importDay] and math.min(entry.l[importDay], price) or price
    entry.h[importDay] = entry.h[importDay] and math.max(entry.h[importDay], price) or price
    db[key] = entry
    return true
end

function AH.ImportToAuctionator(prices, scannedAt)
    local db = databaseTable()
    if not db or type(prices) ~= "table" then
        return 0, 0
    end
    local dbObj = auctionatorDBObject()
    local importDay = dayFromTime(scannedAt)
    local todayDay = dayFromTime(ns.Now())
    local store = AH.Store(false)
    local localAt = (store and store.localScannedAt) or 0
    local imported, skipped = 0, 0

    importing = true
    local ok = pcall(function()
        for id, price in pairs(prices) do
            if type(id) == "number" and type(price) == "number" and price > 0 then
                local key = tostring(id)
                local existingDay = entryMaxDay(db[key])
                local localNewer = existingDay and (existingDay > importDay or (existingDay == importDay and localAt > scannedAt))
                if localNewer then
                    skipped = skipped + 1
                elseif writeAuctionatorEntry(db, dbObj, key, price, importDay, todayDay) then
                    imported = imported + 1
                end
            end
        end
    end)
    importing = false
    if GetTime then
        ignoreUpdatesUntil = GetTime() + 1
    end
    if not ok then
        return 0, 0
    end
    return imported, skipped
end

local snapshotVersion = 1

-- Monotonic counter incremented whenever local scans or guild imports change
-- price data, so the Auction House tab skips full rebuilds on unrelated refreshes.
function AH.Version()
    return snapshotVersion
end

function AH.MarkDirty()
    snapshotVersion = snapshotVersion + 1
end

-- Saves a received guild snapshot into MarketplaceDB and imports newer entries
-- into Auctionator's database when available.
-- Returns count, importedToAuctionator.
function AH.ImportSnapshot(prices, scannedAt, by)
    if type(prices) ~= "table" then
        return 0, 0
    end
    local clean, count = {}, 0
    for id, price in pairs(prices) do
        local numID = parseNumericItemID(id)
        if numID and type(price) == "number" and price > 0 then
            clean[numID] = math.floor(price + 0.5)
            count = count + 1
        end
    end
    if count == 0 then
        return 0, 0
    end
    local store = AH.Store(true)
    if store then
        store.prices = clean
        store.scannedAt = scannedAt or ns.Now()
        store.by = by
        store.count = count
    end
    local imported = 0
    if not (ns.db and ns.db.settings and ns.db.settings.ahImport == false) then
        imported = AH.ImportToAuctionator(clean, scannedAt or ns.Now())
    end
    AH.MarkDirty()
    return count, imported
end

-- Records the timestamp of a local Auctionator scan.
function AH.RecordLocalScan(at, by)
    local store = AH.Store(true)
    if not store then
        return
    end
    store.localScannedAt = at or ns.Now()
    if by and by ~= "" then
        store.localBy = by
    end
    AH.MarkDirty()
end

-- Best combined snapshot across local Auctionator DB and guild-shared storage.
-- Returns { prices, ages, scannedAt, by, source, count, hasLocal, hasGuild }.
--   ages[itemID] = integer days ago (0 = today), or nil if unknown.
function AH.BestSnapshot()
    local localDB = AH.ReadDatabase()
    local saved = savedSnapshot()
    local today = dayFromTime(ns.Now())
    local store = AH.Store(false)

    local localAt = (localDB and localDB.count > 0) and localDB.scannedAt or 0
    local savedAt = saved and (saved.scannedAt or 0) or 0
    local savedDay = savedAt > 0 and dayFromTime(savedAt) or nil
    local savedAge = savedDay and math.max(0, today - savedDay) or nil

    local prices, ages = {}, {}
    if localDB then
        for id, price in pairs(localDB.prices) do
            prices[id] = price
            local d = localDB.days[id]
            ages[id] = d and math.max(0, today - d) or nil
        end
    end
    if saved then
        for id, price in pairs(saved.prices) do
            local existingDay = localDB and localDB.days[id]
            local useSaved = (prices[id] == nil)
                or (savedAt > localAt and (not existingDay or not savedDay or existingDay <= savedDay))
            if useSaved then
                prices[id] = price
                ages[id] = savedAge
            end
        end
    end

    local count = 0
    for _ in pairs(prices) do
        count = count + 1
    end
    local preferGuild = savedAt > localAt and saved ~= nil
    local bestAt = preferGuild and savedAt or localAt
    local bestBy = preferGuild and saved.by or (store and store.localBy)
    local source = count == 0 and "none" or (preferGuild and "guild" or "local")
    return {
        prices = prices,
        ages = ages,
        scannedAt = bestAt,
        by = bestBy,
        source = source,
        count = count,
        hasLocal = localDB ~= nil and localDB.count > 0,
        hasGuild = saved ~= nil,
    }
end

-- Hooks Auctionator's scan pipeline so scans record an exact timestamp and
-- refresh the UI. Safe to call repeatedly when Auctionator initializes late.
local scanCallback
local hookedDB, hookedAPI, hookedBus
local processCount, setPriceCount, dbUpdateFired = 0, 0, false
local burstGen = 0

local function countEntries(tbl)
    local n = 0
    for _ in pairs(tbl) do
        n = n + 1
    end
    return n
end

local function isImportNoise()
    if importing then
        return true
    end
    return GetTime ~= nil and GetTime() < ignoreUpdatesUntil
end

local function finishScanBurst(forceFull)
    burstGen = burstGen + 1
    local n = math.max(processCount, setPriceCount)
    local hadUpdate = dbUpdateFired
    processCount, setPriceCount, dbUpdateFired = 0, 0, false
    if not forceFull and n == 0 and not hadUpdate then
        return
    end
    local store = AH.Store(false)
    local hadLocal = store and (store.localScannedAt or 0) > 0
    local uncountedFull = hadUpdate and n == 0 and hookedDB == nil
    local isFull = forceFull or n >= FULL_SCAN_MIN_ITEMS or uncountedFull or (not hadLocal and (n > 0 or hadUpdate))
    if isFull then
        local me = (ns.char and (ns.char.rosterName or ns.char.name)) or (UnitName and UnitName("player"))
        AH.RecordLocalScan(ns.Now(), me)
    else
        AH.MarkDirty()
    end
    if scanCallback then
        scanCallback(n, isFull)
    end
end

local function scheduleScanBurst()
    burstGen = burstGen + 1
    local gen = burstGen
    if C_Timer and C_Timer.After then
        C_Timer.After(SCAN_DEBOUNCE, function()
            if gen == burstGen then
                finishScanBurst(false)
            end
        end)
    else
        finishScanBurst(false)
    end
end

local function hookDatabaseMethods(dbObj)
    if not (dbObj and hooksecurefunc) or hookedDB == dbObj then
        return false
    end
    local attached = false
    if type(dbObj.ProcessScan) == "function" then
        attached = true
        hooksecurefunc(dbObj, "ProcessScan", function(_, priceInfo)
            if importing then
                return
            end
            processCount = processCount + (type(priceInfo) == "table" and countEntries(priceInfo) or 1)
            scheduleScanBurst()
        end)
    end
    if type(dbObj.SetPrice) == "function" then
        attached = true
        hooksecurefunc(dbObj, "SetPrice", function()
            if importing then
                return
            end
            setPriceCount = setPriceCount + 1
            scheduleScanBurst()
        end)
    end
    if attached then
        hookedDB = dbObj
    end
    return attached
end

local function collectScanEvents(a)
    local list, set = {}, {}
    for _, key in ipairs({ "FullScan", "IncrementalScan", "ReplicateScan" }) do
        local mod = type(a) == "table" and type(a[key]) == "table" and a[key]
        local ev = mod and type(mod.Events) == "table" and mod.Events.ScanComplete
        if ev and not set[ev] then
            set[ev] = true
            list[#list + 1] = ev
        end
    end
    return list, set
end

local function hookScanEventBus()
    local a = _G.Auctionator
    local bus = type(a) == "table" and type(a.EventBus) == "table" and a.EventBus
    if not (bus and type(bus.Register) == "function") or hookedBus == bus then
        return false
    end
    local events, eventSet = collectScanEvents(a)
    if #events == 0 then
        return false
    end
    local listener = {
        ReceiveEvent = function(_, eventName)
            if eventSet[eventName] and not importing then
                finishScanBurst(true)
            end
        end,
    }
    if pcall(bus.Register, bus, listener, events) then
        hookedBus = bus
        return true
    end
    return false
end

local function hookDBUpdateAPI()
    local v1 = api()
    if not (v1 and type(v1.RegisterForDBUpdate) == "function") or hookedAPI == v1 then
        return false
    end
    local ok = pcall(v1.RegisterForDBUpdate, CALLER, function()
        if isImportNoise() then
            return
        end
        dbUpdateFired = true
        scheduleScanBurst()
    end)
    if ok then
        hookedAPI = v1
        return true
    end
    return false
end

function AH.HookScans(onScan)
    if onScan then
        scanCallback = onScan
    end
    local didDB = hookDatabaseMethods(auctionatorDBObject())
    local didBus = hookScanEventBus()
    local didAPI = hookDBUpdateAPI()
    return didDB or didBus or didAPI or hookedDB ~= nil or hookedAPI ~= nil
end

-- Price lookup helpers ------------------------------------------------------

local function savedPriceFor(itemID)
    local saved = savedSnapshot()
    if not saved then
        return nil, 0
    end
    return saved.prices[itemID], saved.scannedAt or 0
end

local function localScanStamp()
    local store = AH.Store(false)
    return (store and store.localScannedAt) or 0
end

local function useGuildPrice(itemID, localPrice, guildPrice, guildAt)
    if not guildPrice then
        return false
    end
    if not localPrice then
        return true
    end
    if guildAt <= localScanStamp() then
        return false
    end
    local localAge = call("GetAuctionAgeByItemID", itemID)
    if localAge and guildAt > 0 then
        local guildAge = math.max(0, dayFromTime(ns.Now()) - dayFromTime(guildAt))
        if localAge < guildAge then
            return false
        end
    end
    return true
end

-- Last auction house price in copper (ignoring vendor prices, so crafted
-- items and limited-supply patterns reflect the auction house). Uses guild
-- snapshot prices when newer than local or when Auctionator isn't installed.
function AH.AuctionPrice(itemID)
    if not itemID then
        return nil
    end
    local localPrice = call("GetAuctionPriceByItemID", itemID)
    local guildPrice, guildAt = savedPriceFor(itemID)
    if useGuildPrice(itemID, localPrice, guildPrice, guildAt) then
        return guildPrice
    end
    return localPrice
end

-- Vendor price from Auctionator if known.
function AH.VendorPrice(itemID)
    if not itemID then
        return nil
    end
    return call("GetVendorPriceByItemID", itemID)
end

-- Unit price in copper for a reagent: cheapest of the latest auction price
-- and vendor price, so cheap vendor mats (thread, flux, vials) stay at vendor
-- price while items cheaper on the AH (e.g. Black Lotus) use the AH price.
function AH.Price(itemID)
    if not itemID then
        return nil
    end
    local auction = AH.AuctionPrice(itemID)
    local vendor = AH.VendorPrice(itemID)
    local hasAuction = auction and auction > 0
    local hasVendor = vendor and vendor > 0
    if hasAuction and hasVendor then
        return math.min(auction, vendor)
    end
    if hasAuction then
        return auction
    end
    if hasVendor then
        return vendor
    end
    return nil
end

-- Craft yield (average count and display label, e.g. "x3" or "1-3") from a
-- catalog entry's `n` field or a scanned schematic's quantityMin/quantityMax.
function AH.CraftYield(n, meta)
    local lo, hi
    if type(n) == "number" and n > 1 then
        lo, hi = n, n
    elseif type(n) == "string" then
        local a, b = n:match("^(%d+)%-(%d+)$")
        if a and b then
            lo, hi = tonumber(a), tonumber(b)
        end
    elseif meta and meta.qtyMin and meta.qtyMin > 0 then
        lo = meta.qtyMin
        hi = meta.qtyMax and meta.qtyMax >= lo and meta.qtyMax or lo
    end
    if not lo or (lo == 1 and (not hi or hi == 1)) then
        return 1, nil
    end
    if hi and hi ~= lo then
        return (lo + hi) / 2, lo .. "-" .. hi
    end
    return lo, "x" .. lo
end

-- Days since the item was last seen at the auction house (nil if > 21 days
-- or never).
function AH.Age(itemID)
    if not itemID then
        return nil
    end
    local localAge = call("GetAuctionAgeByItemID", itemID)
    local guildPrice, guildAt = savedPriceFor(itemID)
    if guildPrice and guildAt > 0 and (not localAge or useGuildPrice(itemID, true, guildPrice, guildAt)) then
        return math.max(0, dayFromTime(ns.Now()) - dayFromTime(guildAt))
    end
    return localAge
end

-- Pure cost breakdown for a recipe's reagents.
--   reagents = { { itemID, need }, ... }
--   priceOf(itemID) -> copper per unit or nil, countOf(itemID) -> how many you have
-- Returns { lines = { [i] = { cost, missing, missingCost } }, total, missingTotal,
--           unknown = number of reagents without a price,
--           missingUnknown = number of missing reagents without a price,
--           missing = { { itemID, count } } }
function AH.Costs(reagents, priceOf, countOf)
    local out = { lines = {}, total = 0, missingTotal = 0, unknown = 0, missingUnknown = 0, missing = {} }
    for i, r in ipairs(reagents or {}) do
        local id, need = r[1], r[2]
        local unit = priceOf(id)
        local short = math.max(0, need - (countOf(id) or 0))
        local line = { missing = short }
        if unit then
            line.cost = unit * need
            line.missingCost = unit * short
            out.total = out.total + line.cost
            out.missingTotal = out.missingTotal + line.missingCost
        else
            out.unknown = out.unknown + 1
            if short > 0 then
                out.missingUnknown = out.missingUnknown + 1
            end
        end
        if short > 0 then
            out.missing[#out.missing + 1] = { id, short }
        end
        out.lines[i] = line
    end
    return out
end

-- Creates (or replaces) the Auctionator shopping list "Marketplace: <recipe>"
-- with exact searches for the missing reagents. When the auction house is
-- open, it searches them straight away too. Returns the list name, or nil.
--   missing = { { itemID, count } }, nameOf(itemID) -> item name or nil
function AH.ShoppingList(recipeName, missing, nameOf)
    local v1 = api()
    if not v1 or #missing == 0 then
        return nil
    end
    local strings, names = {}, {}
    for _, m in ipairs(missing) do
        local name = nameOf(m[1])
        if name then
            names[#names + 1] = name
            strings[#strings + 1] = call("ConvertToSearchString", { searchString = name, isExact = true, quantity = m[2] })
                or ('"' .. name .. '"')
        end
    end
    if #strings == 0 then
        return nil
    end
    local listName = "Marketplace: " .. recipeName
    call("CreateShoppingList", listName, strings)
    local ahFrame = AuctionHouseFrame or AuctionFrame -- retail-style or classic auction house
    if ahFrame and ahFrame:IsShown() then
        call("MultiSearchExact", names)
    end
    return listName
end

-- Copper with coin icons, rounded to silver above 1g so it stays short.
function AH.Money(copper)
    if not copper then
        return ""
    end
    if copper >= 10000 then
        copper = math.floor(copper / 100 + 0.5) * 100
    end
    return ns.Coins(copper)
end

-- Browser model & formatting ------------------------------------------------

-- Human-readable time since a scan timestamp.
function AH.FormatScanAge(scannedAt, nowTime)
    if not scannedAt or scannedAt <= 0 then
        return "never"
    end
    local delta = math.max(0, (nowTime or ns.Now()) - scannedAt)
    if delta < 60 then
        return "just now"
    elseif delta < 3600 then
        return math.floor(delta / 60) .. "m ago"
    elseif delta < DAY_SECONDS then
        return math.floor(delta / 3600) .. "h ago"
    end
    return math.floor(delta / DAY_SECONDS) .. "d ago"
end

function AH.FormatItemAge(days)
    if not days then
        return ""
    end
    if days <= 0 then
        return "Today"
    end
    return days .. "d ago"
end

local function lowerName(entry)
    if entry.nameLower ~= nil then
        return entry.nameLower
    end
    return entry.name and entry.name:lower() or ""
end

local function matchesQuery(entry, needle, checkID)
    if needle == "" then
        return true
    end
    local lowered = lowerName(entry)
    if lowered ~= "" and lowered:find(needle, 1, true) then
        return true
    end
    return checkID and tostring(entry.id):find(needle, 1, true) ~= nil or false
end

-- Filters and sorts AH browser entries.
--   entries = { { id, price, age, classID, name, nameLower, craftable }, ... }
--   opts    = { query, classID, craftableOnly, sort }
function AH.FilterItems(entries, opts)
    opts = opts or {}
    local needle = (opts.query or ""):match("^%s*(.-)%s*$"):lower()
    local checkID = needle ~= "" and needle:find("%d") ~= nil
    local wantClass = opts.classID
    local craftOnly = opts.craftableOnly == true
    local out = {}
    for _, e in ipairs(entries or {}) do
        local classOk = wantClass == nil or wantClass == "all" or e.classID == wantClass
        local craftOk = not craftOnly or e.craftable == true
        if classOk and craftOk and matchesQuery(e, needle, checkID) then
            out[#out + 1] = e
        end
    end
    local sortMode = opts.sort or "price_desc"
    table.sort(out, function(a, b)
        if sortMode == "price_asc" then
            if a.price ~= b.price then return a.price < b.price end
        elseif sortMode == "name" then
            local na, nb = lowerName(a), lowerName(b)
            if na ~= nb then return na < nb end
        elseif sortMode == "age" then
            local aa, ab = a.age or 9999, b.age or 9999
            if aa ~= ab then return aa < ab end
            if a.price ~= b.price then return a.price > b.price end
        else
            if a.price ~= b.price then return a.price > b.price end
        end
        return a.id < b.id
    end)
    return out
end
