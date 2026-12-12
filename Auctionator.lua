local _, ns = ...

-- Optional Auctionator integration through its public API (Auctionator.API.v1)
-- plus direct database reading/importing for the in-addon Auction House tab and
-- guild price sync. Works without Auctionator when guild-shared prices exist.
local AH = {}
ns.AH = AH

local CALLER = "Marketplace"
local DAY_SECONDS = 86400
local DEFAULT_SCAN_DAY_0 = 1577826000 -- Jan 1, 2020 UTC (Auctionator's default epoch)
local SCAN_DEBOUNCE = 2
local READ_BATCH = 200
local MERGE_BATCH = 400
local SANITIZE_BATCH = 400
local REPAIR_BATCH = 400
local IMPORT_BATCH = 40
local SLICE_BUDGET_MS = 1.5
local BG_SLICE_DELAY = 0.02
local COMBAT_RETRY_WAIT = 1
local SCAN_COUNT_CAP = 100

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

AH.DayFromTime = dayFromTime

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
    local t = type(key)
    if t == "number" then
        return (key > 0 and key == math.floor(key)) and key or nil
    end
    if t ~= "string" or #key == 0 then
        return nil
    end
    local b = key:byte(1)
    if b < 48 or b > 57 or key:find("%D") then
        return nil
    end
    local id = tonumber(key)
    return (id and id > 0) and id or nil
end

-- Parses an Auctionator DB key into (itemID, isExact). Supports plain item IDs
-- ("2592") as well as gear/random-enchant keys ("g:1234:55", "gr:1234:55:12").
-- Battle pet keys ("p:...") and metadata ("__dbversion") return nil.
local function parseDatabaseKey(key)
    local exact = parseNumericItemID(key)
    if exact then
        return exact, true
    end
    if type(key) ~= "string" or key:byte(1) ~= 103 then -- 'g'
        return nil, false
    end
    local gearDigits = key:match("^gr?:(%d+):")
    local id = gearDigits and tonumber(gearDigits)
    if id and id > 0 then
        return id, false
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

local function maxTableDay(hist, best)
    if type(hist) ~= "table" then
        return best
    end
    for day in pairs(hist) do
        local n = type(day) == "number" and day or tonumber(day)
        if n and (not best or n > best) then
            best = n
        end
    end
    return best
end

local function entryMaxDay(entry)
    if type(entry) ~= "table" then
        return nil
    end
    local best = maxTableDay(entry.h, nil)
    return maxTableDay(entry.l, best)
end

-- Merges one Auctionator DB entry into the output maps. Exact numeric keys
-- always win over gear-variant keys; among variants, the lowest price wins.
local function mergeDatabaseEntry(prices, days, exactSet, id, isExact, price, day)
    local isNew = prices[id] == nil
    if isExact then
        exactSet[id] = true
        prices[id] = price
        days[id] = day
        return isNew
    end
    if exactSet[id] then
        return false
    end
    if isNew or price < prices[id] then
        prices[id] = price
        days[id] = day
    elseif price == prices[id] and day and (not days[id] or day > days[id]) then
        days[id] = day
    end
    return isNew
end

local snapshotVersion = 1
local cachedRead = nil
local cachedBest = nil
local activeRead = nil
local activeBest = nil
local importGen = 0

local function currentLocalAt()
    local store = AH.Store(false)
    return (store and store.localScannedAt) or 0
end

local function validReadCache(db)
    if not cachedRead then
        return nil
    end
    if cachedRead.db ~= db or cachedRead.realm ~= AH.RealmKey() or cachedRead.version ~= snapshotVersion then
        return nil
    end
    if cachedRead.localAt ~= currentLocalAt() then
        return nil
    end
    return cachedRead.result
end

local function validBestCache(db)
    if not cachedBest then
        return nil
    end
    local store = AH.Store(false)
    local saved = savedSnapshot()
    local savedPrices = saved and saved.prices or nil
    local localAt = (store and store.localScannedAt) or 0
    local savedAt = (saved and saved.scannedAt) or 0
    if cachedBest.db ~= db or cachedBest.store ~= store or cachedBest.savedPrices ~= savedPrices then
        return nil
    end
    if cachedBest.realm ~= AH.RealmKey() or cachedBest.version ~= snapshotVersion or cachedBest.today ~= dayFromTime(ns.Now()) then
        return nil
    end
    if cachedBest.localAt ~= localAt or cachedBest.savedAt ~= savedAt then
        return nil
    end
    return cachedBest.result
end

-- Monotonic counter incremented whenever local scans or guild imports change
-- price data, so caches and the Auction House tab skip redundant rebuilds.
function AH.Version()
    return snapshotVersion
end

function AH.MarkDirty()
    snapshotVersion = snapshotVersion + 1
    cachedRead = nil
    cachedBest = nil
    activeRead = nil
    activeBest = nil
end

-- Only a completed scan or a dated guild transfer advances the sync clock.
-- A single-item search can advance the database's most recent day.
function AH.KnownStamp()
    local saved = savedSnapshot()
    local savedAt = saved and saved.days and saved.scannedAt or 0
    return math.max(currentLocalAt(), savedAt)
end

-- True when BestSnapshot can be served without reading Auctionator's DB.
function AH.HasCachedSnapshot()
    local db = databaseTable()
    if not db then
        return true
    end
    return validBestCache(db) ~= nil or validReadCache(db) ~= nil
end

local function newReadState()
    return { prices = {}, days = {}, exactSet = {}, count = 0, latestDay = nil, cursor = nil }
end

local function processDatabaseEntry(st, key, entry)
    local id, isExact = parseDatabaseKey(key)
    if not id then
        return
    end
    if not isExact and st.exactSet[id] then
        return
    end
    local price = entryPrice(entry)
    if not price then
        return
    end
    local d = entryMaxDay(entry)
    if mergeDatabaseEntry(st.prices, st.days, st.exactSet, id, isExact, price, d) then
        st.count = st.count + 1
    end
    if d and (not st.latestDay or d > st.latestDay) then
        st.latestDay = d
    end
end

local function finalizeRead(st, db, version, realm)
    local localAt = currentLocalAt()
    local dayAt = st.latestDay and math.min(ns.Now(), timeFromDay(st.latestDay)) or 0
    local result = {
        prices = st.prices,
        days = st.days,
        scannedAt = math.max(localAt, dayAt),
        count = st.count,
    }
    if version == snapshotVersion and db == databaseTable() and realm == AH.RealmKey() then
        cachedRead = {
            db = db,
            realm = realm,
            version = version,
            localAt = localAt,
            result = result,
        }
    end
    return result
end

-- Reads every item price from Auctionator's in-memory database (plain IDs and
-- gear-variant keys). Returns { prices = { [id] = copper },
-- days = { [id] = scanDay }, scannedAt = epoch, count = n } or nil.
function AH.ReadDatabase()
    local db = databaseTable()
    if not db then
        return nil
    end
    local hit = validReadCache(db)
    if hit then
        return hit
    end
    local st = newReadState()
    for key, entry in pairs(db) do
        processDatabaseEntry(st, key, entry)
    end
    return finalizeRead(st, db, snapshotVersion, AH.RealmKey())
end

local function restartReadJob(job)
    if activeRead == job then
        activeRead = nil
    end
    local cbs = job.callbacks
    job.callbacks = {}
    for _, cb in ipairs(cbs) do
        AH.ReadDatabaseAsync(cb, true)
    end
end

local function finishReadJob(job)
    if activeRead == job then
        activeRead = nil
    end
    local result = finalizeRead(job.state, job.db, job.version, job.realm)
    local cbs = job.callbacks
    job.callbacks = {}
    for _, cb in ipairs(cbs) do
        cb(result)
    end
end

-- Time-sliced Auctionator DB reader: spreads large 50k+ databases across frames
-- (<= SLICE_BUDGET_MS per frame) and coalesces concurrent callers.
function AH.ReadDatabaseAsync(callback, deferFirst)
    local db = databaseTable()
    if not db then
        callback(nil)
        return
    end
    local hit = validReadCache(db)
    if hit then
        callback(hit)
        return
    end
    if not (C_Timer and C_Timer.After) then
        callback(AH.ReadDatabase())
        return
    end
    local realm = AH.RealmKey()
    if activeRead and activeRead.db == db and activeRead.version == snapshotVersion and activeRead.realm == realm then
        if not deferFirst then
            activeRead.background = false
        end
        activeRead.callbacks[#activeRead.callbacks + 1] = callback
        return
    end
    local job = {
        db = db,
        version = snapshotVersion,
        realm = realm,
        background = deferFirst == true,
        state = newReadState(),
        callbacks = { callback },
    }
    activeRead = job

    local function step()
        if job.version ~= snapshotVersion or job.db ~= databaseTable() or job.realm ~= AH.RealmKey() then
            restartReadJob(job)
            return
        end
        if job.background and InCombatLockdown and InCombatLockdown() then
            C_Timer.After(COMBAT_RETRY_WAIT, step)
            return
        end
        local st = job.state
        -- Guard against Auctionator deleting a key between frames (invalid next cursor).
        if st.cursor ~= nil and db[st.cursor] == nil then
            st = newReadState()
            job.state = st
        end
        local startMs = debugprofilestop and debugprofilestop() or nil
        local done = 0
        while done < READ_BATCH do
            local key, entry = next(db, st.cursor)
            st.cursor = key
            if key == nil then
                finishReadJob(job)
                return
            end
            processDatabaseEntry(st, key, entry)
            done = done + 1
            if startMs and done % 20 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                break
            end
        end
        C_Timer.After(job.background and BG_SLICE_DELAY or 0, step)
    end

    if deferFirst then
        C_Timer.After(BG_SLICE_DELAY, step)
    else
        step()
    end
end

-- Merges received prices into Auctionator's internal database without
-- overwriting entries from a strictly newer local scan.
-- Returns importedCount, skippedCount.
local importing = false
local ignoreUpdatesUntil = 0
local repairedDB = nil
local activeRepair = nil

-- Auctionator stores history day keys as strings (e.g. "2517") and sorts them
-- directly in GetPriceHistory. Earlier Marketplace builds wrote numeric day
-- keys during historical imports, which breaks table.sort with mixed types.
local function repairDayTable(tbl, merge)
    if type(tbl) ~= "table" then
        return false
    end
    local numKeys
    for k in pairs(tbl) do
        if type(k) == "number" then
            numKeys = numKeys or {}
            numKeys[#numKeys + 1] = k
        end
    end
    if not numKeys then
        return false
    end
    for _, k in ipairs(numKeys) do
        local v = tbl[k]
        tbl[k] = nil
        local sk = tostring(k)
        local cur = tbl[sk]
        if cur == nil then
            tbl[sk] = v
        elseif type(cur) == "number" and type(v) == "number" then
            tbl[sk] = merge(cur, v)
        end
    end
    return true
end

local function repairEntry(entry)
    if type(entry) ~= "table" then
        return false
    end
    local fixedL = repairDayTable(entry.l, math.min)
    local fixedH = repairDayTable(entry.h, math.max)
    local fixedA = repairDayTable(entry.a, math.max)
    return fixedL or fixedH or fixedA
end

-- Normalizes any numeric history day keys in Auctionator's active realm DB to
-- string keys so Auctionator's GetPriceHistory sort never sees mixed key types.
-- Returns the number of entries repaired.
function AH.RepairDatabase()
    local db = databaseTable()
    if not db then
        return 0
    end
    local repaired = 0
    for _, entry in pairs(db) do
        if repairEntry(entry) then
            repaired = repaired + 1
        end
    end
    repairedDB = db
    return repaired
end

local function finishRepairJob(job)
    if activeRepair == job then
        activeRepair = nil
    end
    repairedDB = job.db
    local cbs = job.callbacks
    job.callbacks = {}
    for _, cb in ipairs(cbs) do
        cb(job.repaired)
    end
end

-- Time-sliced variant of AH.RepairDatabase: runs once per active DB table
-- across frames (<= SLICE_BUDGET_MS per frame), pausing while in combat.
function AH.RepairDatabaseAsync(onDone)
    local db = databaseTable()
    if not db or repairedDB == db then
        if onDone then onDone(0) end
        return
    end
    if not (C_Timer and C_Timer.After) then
        local repaired = AH.RepairDatabase()
        if onDone then onDone(repaired) end
        return
    end
    if activeRepair and activeRepair.db == db then
        if onDone then
            activeRepair.callbacks[#activeRepair.callbacks + 1] = onDone
        end
        return
    end
    local job = {
        db = db,
        cursor = nil,
        repaired = 0,
        callbacks = onDone and { onDone } or {},
    }
    activeRepair = job

    local function step()
        if InCombatLockdown and InCombatLockdown() then
            C_Timer.After(COMBAT_RETRY_WAIT, step)
            return
        end
        if job.cursor ~= nil and db[job.cursor] == nil then
            job.cursor = nil
        end
        local startMs = debugprofilestop and debugprofilestop() or nil
        local done = 0
        while done < REPAIR_BATCH do
            local key, entry = next(db, job.cursor)
            job.cursor = key
            if key == nil then
                finishRepairJob(job)
                return
            end
            if repairEntry(entry) then
                job.repaired = job.repaired + 1
            end
            done = done + 1
            if startMs and done % 40 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                break
            end
        end
        C_Timer.After(0, step)
    end

    step()
end

local function writeAuctionatorEntry(db, dbObj, key, price, importDay, todayDay)
    if importDay == todayDay and dbObj and type(dbObj.SetPrice) == "function" then
        local ok = pcall(dbObj.SetPrice, dbObj, key, price)
        if ok then
            repairEntry(db[key])
            return true
        end
    end
    local dayKey = tostring(importDay)
    local entry = type(db[key]) == "table" and db[key] or { m = price, h = {}, l = {}, a = {} }
    repairEntry(entry)
    entry.m = price
    entry.l = type(entry.l) == "table" and entry.l or {}
    entry.h = type(entry.h) == "table" and entry.h or {}
    entry.a = type(entry.a) == "table" and entry.a or {}
    entry.l[dayKey] = entry.l[dayKey] and math.min(entry.l[dayKey], price) or price
    entry.h[dayKey] = entry.h[dayKey] and math.max(entry.h[dayKey], price) or price
    db[key] = entry
    return true
end

local function importOneEntry(db, dbObj, id, price, importDay, todayDay, days)
    if type(id) ~= "number" or type(price) ~= "number" or price <= 0 then
        return 0, 0
    end
    local key = tostring(id)
    local existingDay = entryMaxDay(db[key])
    if days then
        importDay = days[id]
    end
    -- Day precision cannot establish which of two same-day observations won.
    if not importDay or importDay > todayDay or (existingDay and existingDay >= importDay) then
        return 0, 1
    end
    if writeAuctionatorEntry(db, dbObj, key, price, importDay, todayDay) then
        return 1, 0
    end
    return 0, 0
end

local function finishImportSlice()
    importing = false
    if GetTime then
        ignoreUpdatesUntil = GetTime() + 1
    end
end

-- prices[id] is copper, days[id] is optional observation history.
-- Returns imported and skipped item counts.
function AH.ImportToAuctionator(prices, scannedAt, days)
    local db = databaseTable()
    if not db or type(prices) ~= "table" then
        return 0, 0
    end
    local dbObj = auctionatorDBObject()
    local importDay = dayFromTime(scannedAt)
    local todayDay = dayFromTime(ns.Now())
    local imported, skipped = 0, 0

    importing = true
    local ok = pcall(function()
        for id, price in pairs(prices) do
            local imp, skp = importOneEntry(db, dbObj, id, price, importDay, todayDay, days)
            imported = imported + imp
            skipped = skipped + skp
        end
    end)
    finishImportSlice()
    if not ok then
        return 0, 0
    end
    return imported, skipped
end

-- Time-sliced Auctionator DB import so large guild syncs never freeze the UI
-- or trigger script timeouts, pausing automatically while in combat.
function AH.ImportToAuctionatorAsync(prices, scannedAt, onDone, days, cancelled)
    local db = databaseTable()
    if not db or type(prices) ~= "table" then
        if onDone then onDone(0, 0) end
        return
    end
    if not (C_Timer and C_Timer.After) then
        local imported, skipped = AH.ImportToAuctionator(prices, scannedAt, days)
        if onDone then onDone(imported, skipped) end
        return
    end
    importGen = importGen + 1
    local myGen = importGen
    local dbObj = auctionatorDBObject()
    local importDay = dayFromTime(scannedAt)
    local todayDay = dayFromTime(ns.Now())
    local imported, skipped, cursor = 0, 0, nil

    local function runSlice()
        todayDay = AH.TodayDay()
        local startMs = debugprofilestop and debugprofilestop() or nil
        local done = 0
        while done < IMPORT_BATCH do
            local id, price = next(prices, cursor)
            cursor = id
            if id == nil then
                return true
            end
            local imp, skp = importOneEntry(db, dbObj, id, price, importDay, todayDay, days)
            imported = imported + imp
            skipped = skipped + skp
            done = done + 1
            if startMs and done % 10 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                return false
            end
        end
        return false
    end

    local function step()
        if myGen ~= importGen or (cancelled and cancelled()) then
            if imported > 0 then AH.MarkDirty() end
            return
        end
        if db ~= databaseTable() or (ns.db and ns.db.settings and ns.db.settings.ahImport == false) then
            AH.MarkDirty()
            if onDone then onDone(imported, skipped) end
            return
        end
        if InCombatLockdown and InCombatLockdown() then
            C_Timer.After(COMBAT_RETRY_WAIT, step)
            return
        end
        importing = true
        local ok, finished = pcall(runSlice)
        finishImportSlice()
        if not ok then
            if onDone then onDone(0, 0) end
            return
        end
        if finished then
            AH.MarkDirty()
            if onDone then onDone(imported, skipped) end
            return
        end
        C_Timer.After(BG_SLICE_DELAY, step)
    end

    step()
end

local function storeSnapshot(clean, count, scannedAt, by, days)
    local store = AH.Store(true)
    if store then
        store.prices = clean
        store.days = days
        store.scannedAt = scannedAt
        store.by = by
        store.count = count
    end
end

local function shouldImportToAuctionator()
    return not (ns.db and ns.db.settings and ns.db.settings.ahImport == false)
end

local function newSnapshot(stamp, days)
    return {
        prices = {}, days = {}, count = 0, previous = savedSnapshot(),
        dates = days, uniformDay = dayFromTime(stamp), today = AH.TodayDay(),
    }
end

-- A newer guild scan can contain an older observation for a particular item.
-- Preserve the latest known day even for users who do not run Auctionator.
local function addObservation(snapshot, key, price)
    local id = parseNumericItemID(key)
    if not id or type(price) ~= "number" or price <= 0 then return end
    local day = snapshot.uniformDay
    if snapshot.dates then day = snapshot.dates[key] end
    if day and (day < 0 or day > snapshot.today or day ~= math.floor(day)) then day = nil end
    local old = snapshot.previous
    local oldDay = old and old.days and old.days[id]
    if oldDay and old.prices[id] and (not day or oldDay > day) then
        day, price = oldDay, old.prices[id]
    end
    if not snapshot.prices[id] then snapshot.count = snapshot.count + 1 end
    snapshot.prices[id] = math.floor(price + 0.5)
    snapshot.days[id] = day
end

-- days[itemID] is the Auctionator day of that price, missing for unknown dates.
-- Omitting the entire map means a single, uniformly dated scan.
-- Saves a received guild snapshot into MarketplaceDB and imports newer entries
-- into Auctionator's database when available.
-- Returns count, importedToAuctionator.
function AH.ImportSnapshot(prices, scannedAt, by, days)
    if type(prices) ~= "table" then
        return 0, 0
    end
    local stamp = scannedAt or ns.Now()
    local snapshot = newSnapshot(stamp, days)
    for id, price in pairs(prices) do
        addObservation(snapshot, id, price)
    end
    local clean, cleanDays, count = snapshot.prices, snapshot.days, snapshot.count
    if count == 0 then
        return 0, 0
    end
    storeSnapshot(clean, count, stamp, by, cleanDays)
    local imported = 0
    if shouldImportToAuctionator() then
        imported = AH.ImportToAuctionator(clean, stamp, cleanDays)
    end
    AH.MarkDirty()
    return count, imported
end

-- Time-sliced variant of AH.ImportSnapshot for incoming guild transfers.
-- Calls onDone(count, importedToAuctionator) once both storage and import finish.
function AH.ImportSnapshotAsync(prices, scannedAt, by, onDone, days, cancelled)
    if type(prices) ~= "table" then
        if onDone then onDone(0, 0) end
        return
    end
    if not (C_Timer and C_Timer.After) then
        local count, imported = AH.ImportSnapshot(prices, scannedAt, by, days)
        if onDone then onDone(count, imported) end
        return
    end
    local stamp = scannedAt or ns.Now()
    local snapshot, cursor = newSnapshot(stamp, days), nil

    local function finishClean()
        local clean, cleanDays, count = snapshot.prices, snapshot.days, snapshot.count
        if count == 0 then
            if onDone then onDone(0, 0) end
            return
        end
        storeSnapshot(clean, count, stamp, by, cleanDays)
        AH.MarkDirty()
        if shouldImportToAuctionator() then
            AH.ImportToAuctionatorAsync(clean, stamp, function(imported)
                if onDone then onDone(count, imported) end
            end, cleanDays, cancelled)
        elseif onDone then
            onDone(count, 0)
        end
    end

    local function sanitizeStep()
        if cancelled and cancelled() then return end
        if InCombatLockdown and InCombatLockdown() then
            C_Timer.After(COMBAT_RETRY_WAIT, sanitizeStep)
            return
        end
        local startMs = debugprofilestop and debugprofilestop() or nil
        local done = 0
        while done < SANITIZE_BATCH do
            local id, price = next(prices, cursor)
            cursor = id
            if id == nil then
                finishClean()
                return
            end
            addObservation(snapshot, id, price)
            done = done + 1
            if startMs and done % 40 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                break
            end
        end
        C_Timer.After(BG_SLICE_DELAY, sanitizeStep)
    end

    sanitizeStep()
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

local function finalizeBestSnapshot(db, store, saved, localDB, prices, ages, count, today, version, realm)
    local localAt = currentLocalAt()
    local savedAt = saved and (saved.scannedAt or 0) or 0
    local preferGuild = saved and saved.days and savedAt > localAt
    local bestAt = AH.KnownStamp()
    local bestBy = store and store.localBy
    if preferGuild then bestBy = saved.by end
    local source = count == 0 and "none" or (preferGuild and "guild" or "local")
    local snap = {
        prices = prices,
        ages = ages,
        today = today,
        scannedAt = bestAt,
        by = bestBy,
        source = source,
        count = count,
        hasLocal = localDB ~= nil and localDB.count > 0,
        hasGuild = saved ~= nil,
    }
    if version == snapshotVersion and db == databaseTable() and realm == AH.RealmKey() then
        cachedBest = {
            db = db,
            store = store,
            savedPrices = saved and saved.prices or nil,
            realm = realm,
            version = version,
            today = today,
            localAt = (store and store.localScannedAt) or 0,
            savedAt = savedAt,
            result = snap,
        }
    end
    return snap
end

-- Older saved snapshots have no per-item dates. Keep them available as a
-- fallback, without assigning their aggregate scan time to individual items.
local function mergeSavedEntry(prices, ages, saved, id, price, today)
    local day = saved.days and saved.days[id]
    local age = day and math.max(0, today - day)
    local isNew = prices[id] == nil
    if not isNew and (not age or (ages[id] and ages[id] <= age)) then
        return 0
    end
    prices[id] = price
    ages[id] = age
    return isNew and 1 or 0
end

local function mergeBestFromLocal(localDB, saved, today, db, store, version, realm)
    local prices, ages, count = {}, {}, 0
    if localDB then
        for id, price in pairs(localDB.prices) do
            prices[id] = price
            local d = localDB.days[id]
            ages[id] = d and math.max(0, today - d) or nil
            count = count + 1
        end
    end
    if saved then
        for id, price in pairs(saved.prices) do
            count = count + mergeSavedEntry(prices, ages, saved, id, price, today)
        end
    end
    return finalizeBestSnapshot(db, store, saved, localDB, prices, ages, count, today, version, realm)
end

-- Best combined snapshot across local Auctionator DB and guild-shared storage.
-- Returns { prices, ages, scannedAt, by, source, count, hasLocal, hasGuild }.
--   ages[itemID] = integer days ago (0 = today), or nil if unknown.
function AH.BestSnapshot()
    local db = databaseTable()
    local hit = validBestCache(db)
    if hit then
        return hit
    end
    local localDB = AH.ReadDatabase()
    local saved = savedSnapshot()
    local today = dayFromTime(ns.Now())
    local store = AH.Store(false)
    return mergeBestFromLocal(localDB, saved, today, db, store, snapshotVersion, AH.RealmKey())
end

local function mergeBestAsync(localDB, db, version, realm, job, callback)
    local saved = savedSnapshot()
    local today = dayFromTime(ns.Now())
    local store = AH.Store(false)
    local prices, ages, count = {}, {}, 0
    local phase = localDB and "local" or (saved and "saved" or "done")
    local cursor = nil

    local function stepOne()
        if phase == "local" then
            local id, price = next(localDB.prices, cursor)
            cursor = id
            if id == nil then
                phase = saved and "saved" or "done"
                return false
            end
            prices[id] = price
            local d = localDB.days[id]
            ages[id] = d and math.max(0, today - d) or nil
            count = count + 1
            return false
        end
        if phase == "saved" then
            local id, price = next(saved.prices, cursor)
            cursor = id
            if id == nil then
                phase = "done"
                return false
            end
            count = count + mergeSavedEntry(prices, ages, saved, id, price, today)
            return false
        end
        return true
    end

    local function step()
        if job.background and InCombatLockdown and InCombatLockdown() then
            C_Timer.After(COMBAT_RETRY_WAIT, step)
            return
        end
        local startMs = debugprofilestop and debugprofilestop() or nil
        local done = 0
        while done < MERGE_BATCH do
            if stepOne() then
                callback(finalizeBestSnapshot(db, store, saved, localDB, prices, ages, count, today, version, realm))
                return
            end
            done = done + 1
            if startMs and done % 40 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                break
            end
        end
        C_Timer.After(job.background and BG_SLICE_DELAY or 0, step)
    end

    step()
end

-- Time-sliced variant of AH.BestSnapshot: returns immediately when cached, or
-- reads Auctionator's DB and merges guild prices across frames, coalescing
-- concurrent callers onto a single job.
function AH.BestSnapshotAsync(callback, deferFirst)
    local db = databaseTable()
    local hit = validBestCache(db)
    if hit then
        if deferFirst and C_Timer and C_Timer.After then
            C_Timer.After(0, function() callback(hit) end)
        else
            callback(hit)
        end
        return
    end
    if not (C_Timer and C_Timer.After) then
        callback(AH.BestSnapshot())
        return
    end
    local version, realm, today = snapshotVersion, AH.RealmKey(), dayFromTime(ns.Now())
    if activeBest and activeBest.db == db and activeBest.version == version
        and activeBest.realm == realm and activeBest.today == today then
        if not deferFirst then
            activeBest.background = false
        end
        activeBest.callbacks[#activeBest.callbacks + 1] = callback
        return
    end
    local job = {
        db = db,
        version = version,
        realm = realm,
        today = today,
        background = deferFirst == true,
        callbacks = { callback },
    }
    activeBest = job
    local function deliver(snap)
        if activeBest == job then
            activeBest = nil
        end
        local cbs = job.callbacks
        job.callbacks = {}
        for _, cb in ipairs(cbs) do
            cb(snap)
        end
    end
    AH.ReadDatabaseAsync(function(localDB)
        local freshHit = validBestCache(databaseTable())
        if freshHit then
            deliver(freshHit)
            return
        end
        mergeBestAsync(localDB, databaseTable(), version, realm, job, deliver)
    end, deferFirst)
end

-- Hooks Auctionator's scan pipeline so scans record an exact timestamp and
-- refresh the UI. Safe to call repeatedly when Auctionator initializes late.
local scanCallback
local hookedDB, hookedAPI, hookedBus
local processCount, setPriceCount, dbUpdateFired = 0, 0, false
local burstScheduled, burstDeadline = false, nil

local function countEntries(tbl, limit)
    local n = 0
    for _ in pairs(tbl) do
        n = n + 1
        if limit and n >= limit then
            break
        end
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
    burstDeadline = nil
    local n = math.max(processCount, setPriceCount)
    local hadUpdate = dbUpdateFired
    processCount, setPriceCount, dbUpdateFired = 0, 0, false
    if not forceFull and n == 0 and not hadUpdate then
        return
    end
    -- Searches and shopping lists can also update many prices at once.
    local isFull = forceFull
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

-- A full scan can issue tens of thousands of SetPrice callbacks in one frame.
local function checkScanBurst()
    if burstDeadline and GetTime then
        local remaining = burstDeadline - GetTime()
        if remaining > 0 then
            C_Timer.After(remaining, checkScanBurst)
            return
        end
    end
    burstScheduled = false
    finishScanBurst(false)
end

local function scheduleScanBurst()
    if not (C_Timer and C_Timer.After) then
        finishScanBurst(false)
        return
    end
    if GetTime then
        burstDeadline = GetTime() + SCAN_DEBOUNCE
    end
    if not burstScheduled then
        burstScheduled = true
        C_Timer.After(SCAN_DEBOUNCE, checkScanBurst)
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
            processCount = processCount + (type(priceInfo) == "table" and countEntries(priceInfo, SCAN_COUNT_CAP) or 1)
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
    return saved.prices[itemID], saved.days and saved.days[itemID]
end

local function useGuildPrice(itemID, localPrice, guildPrice, guildDay)
    if not guildPrice then return false end
    if not localPrice then return true end
    if not guildDay then return false end
    local localAge = call("GetAuctionAgeByItemID", itemID)
    if localAge then
        return guildDay > AH.TodayDay() - localAge
    end
    return guildDay > dayFromTime(currentLocalAt())
end

-- Last auction house price in copper (ignoring vendor prices, so crafted
-- items and limited-supply patterns reflect the auction house). Uses guild
-- snapshot prices when newer than local or when Auctionator isn't installed.
function AH.AuctionPrice(itemID)
    if not itemID then
        return nil
    end
    local localPrice = call("GetAuctionPriceByItemID", itemID)
    local guildPrice, guildDay = savedPriceFor(itemID)
    if useGuildPrice(itemID, localPrice, guildPrice, guildDay) then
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
    local guildPrice, guildDay = savedPriceFor(itemID)
    if guildPrice and guildDay and (not localAge or useGuildPrice(itemID, true, guildPrice, guildDay)) then
        return math.max(0, AH.TodayDay() - guildDay)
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
