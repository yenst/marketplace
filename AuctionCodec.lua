local _, ns = ...

-- Version 2 includes each price's observation day in both the payload and hash.
-- A zero day code means unknown, otherwise it is the Auctionator day plus one.
local AuctionSync = { VERSION = "2" }
ns.AuctionSync = AuctionSync

local MAX_LINE = 250
local MAX_PRICE = 99999999999
local COLLECT_BATCH = 500
local HASH_BATCH = 250
local ENCODE_BATCH = 150
local SLICE_BUDGET_MS = 1.5
local BG_SLICE_DELAY = 0.02

local function cleanField(text)
    return (tostring(text or ""):gsub("[:;=,]", " "))
end

local function isValidPriceEntry(id, price)
    return type(id) == "number" and id > 0 and id == math.floor(id)
        and type(price) == "number" and price > 0 and price <= MAX_PRICE
end

local function sortedIDs(prices)
    local ids = {}
    for id, price in pairs(prices or {}) do
        if isValidPriceEntry(id, price) then
            ids[#ids + 1] = id
        end
    end
    table.sort(ids)
    return ids
end

local function dayCode(snap, id)
    local day
    if snap.days then
        day = snap.days[id]
    elseif snap.ages then
        local age = snap.ages[id]
        if age and snap.today then day = snap.today - age end
    else
        day = snap.uniformDay
    end
    if not day or day < 0 or day ~= math.floor(day) then return 0 end
    return day + 1
end

local function priceText(id, price, code)
    return id .. "=" .. math.floor(price + 0.5) .. "@" .. code
end

local function hashSortedIDs(snap, ids)
    local h = ns.Sync.DJB2_INIT
    local parts, first = {}, true
    for i = 1, #ids do
        local id = ids[i]
        parts[#parts + 1] = priceText(id, snap.prices[id], dayCode(snap, id))
        if #parts >= HASH_BATCH or i == #ids then
            local chunk = table.concat(parts, ",")
            if not first then
                chunk = "," .. chunk
            end
            h = ns.Sync.Djb2Step(h, chunk)
            first = false
            parts = {}
        end
    end
    return string.format("%08x", h)
end

-- Codec ---------------------------------------------------------------------

-- Deterministic 8-hex fingerprint of a price map { [itemID] = copper }.
function AuctionSync.Hash(prices, days)
    return hashSortedIDs({ prices = prices, days = days }, sortedIDs(prices))
end

local function newEncodeState(stamp, count, hash, scanner)
    return {
        lines = {
            string.format("S:%s:%d:%d:%s:%s", AuctionSync.VERSION, math.floor(stamp or 0), count, hash, cleanField(scanner or "")),
        },
        hash = hash,
        prevID = 0,
        seq = 1,
        line = string.format("D:%s:%s:%d:", AuctionSync.VERSION, hash, 1),
        inLine = 0,
    }
end

local function packOneID(st, id, snap)
    local pair = ns.Sync.PackInt(id - st.prevID) .. ns.Sync.PackInt(math.floor(snap.prices[id] + 0.5))
        .. ns.Sync.PackInt(dayCode(snap, id))
    if st.inLine > 0 and #st.line + #pair > MAX_LINE then
        st.lines[#st.lines + 1] = st.line
        st.seq = st.seq + 1
        st.line = string.format("D:%s:%s:%d:", AuctionSync.VERSION, st.hash, st.seq)
        st.inLine = 0
    end
    st.line = st.line .. pair
    st.inLine = st.inLine + 1
    st.prevID = id
end

local function finishEncodeState(st)
    if st.inLine > 0 then
        st.lines[#st.lines + 1] = st.line
    else
        st.seq = 0
    end
    st.lines[#st.lines + 1] = string.format("E:%s:%s:%d", AuctionSync.VERSION, st.hash, st.seq)
    return st.lines, st.seq
end

-- Encodes a price snapshot into addon-message lines <= MAX_LINE bytes.
-- Returns lines, hash, count, totalSeq.
function AuctionSync.Encode(prices, stamp, scanner, days)
    local snap = { prices = prices, days = days, uniformDay = math.min(ns.AH.TodayDay(), ns.AH.DayFromTime(stamp)) }
    local ids = sortedIDs(prices)
    local count = #ids
    local hash = hashSortedIDs(snap, ids)
    local st = newEncodeState(stamp, count, hash, scanner)
    for _, id in ipairs(ids) do
        packOneID(st, id, snap)
    end
    local lines, seq = finishEncodeState(st)
    return lines, hash, count, seq
end

-- Time-sliced collect -> sort -> djb2 hash across frames with small budgets
-- and inter-slice breathing room so background sync never drops FPS.
-- Calls onDone(hash, sortedIDs) unless isCancelled() returns true.
local function hashAsync(snap, onDone, isCancelled)
    local prices = snap.prices
    if not (C_Timer and C_Timer.After) then
        local ids = sortedIDs(prices)
        if not (isCancelled and isCancelled()) then
            onDone(hashSortedIDs(snap, ids), ids)
        end
        return
    end
    local ids, cursor = {}, nil
    local h, idx, first = ns.Sync.DJB2_INIT, 1, true

    local function hashStep()
        if isCancelled and isCancelled() then
            return
        end
        local startMs = debugprofilestop and debugprofilestop() or nil
        local parts, done = {}, 0
        while idx <= #ids and done < HASH_BATCH do
            local id = ids[idx]
            parts[#parts + 1] = priceText(id, snap.prices[id], dayCode(snap, id))
            idx = idx + 1
            done = done + 1
            if startMs and done % 25 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                break
            end
        end
        if #parts > 0 then
            local chunk = table.concat(parts, ",")
            if not first then
                chunk = "," .. chunk
            end
            h = ns.Sync.Djb2Step(h, chunk)
            first = false
        end
        if idx > #ids then
            onDone(string.format("%08x", h), ids)
            return
        end
        C_Timer.After(BG_SLICE_DELAY, hashStep)
    end

    local function sortStep()
        if isCancelled and isCancelled() then
            return
        end
        table.sort(ids)
        C_Timer.After(BG_SLICE_DELAY, hashStep)
    end

    local function collectStep()
        if isCancelled and isCancelled() then
            return
        end
        local startMs = debugprofilestop and debugprofilestop() or nil
        local done = 0
        while done < COLLECT_BATCH do
            local id, price = next(prices, cursor)
            cursor = id
            if id == nil then
                if #ids > HASH_BATCH then
                    -- Run table.sort on its own tick so collect + sort never stack in one frame.
                    C_Timer.After(BG_SLICE_DELAY, sortStep)
                else
                    table.sort(ids)
                    hashStep()
                end
                return
            end
            if isValidPriceEntry(id, price) then
                ids[#ids + 1] = id
            end
            done = done + 1
            if startMs and done % 50 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                break
            end
        end
        C_Timer.After(BG_SLICE_DELAY, collectStep)
    end

    collectStep()
end

-- BestSnapshot results remain immutable until the next DB version or day.
-- Use weak snapshot keys to avoid re-sorting the same database per query.
local fingerprint = setmetatable({}, { __mode = "k" })
function AuctionSync.FingerprintAsync(snap, onDone, isCancelled)
    local hit = fingerprint[snap]
    if hit then
        onDone(hit.hash, hit.ids)
        return
    end
    hashAsync(snap, function(hash, ids)
        fingerprint[snap] = { hash = hash, ids = ids }
        onDone(hash, ids)
    end, isCancelled)
end

-- Encodes a BestSnapshot result, optionally with prepared ids and hash.
-- Calls onDone(lines, hash, count, totalSeq) unless cancelled.
function AuctionSync.EncodeAsync(snap, scanner, onDone, isCancelled, deferFirst)
    local function packAll(hash, ids)
        if isCancelled and isCancelled() then
            return
        end
        local st = newEncodeState(snap.scannedAt, #ids, hash, scanner)
        local idx = 1
        local function packStep()
            if isCancelled and isCancelled() then
                return
            end
            local startMs = debugprofilestop and debugprofilestop() or nil
            local done = 0
            local sliced = C_Timer and C_Timer.After
            while idx <= #ids and (not sliced or done < ENCODE_BATCH) do
                local id = ids[idx]
                packOneID(st, id, snap)
                idx = idx + 1
                done = done + 1
                if sliced and startMs and done % 25 == 0 and (debugprofilestop() - startMs) >= SLICE_BUDGET_MS then
                    break
                end
            end
            if idx > #ids then
                local lines, seq = finishEncodeState(st)
                onDone(lines, hash, #ids, seq)
                return
            end
            if C_Timer and C_Timer.After then
                C_Timer.After(BG_SLICE_DELAY, packStep)
            end
        end
        if deferFirst and C_Timer and C_Timer.After then
            C_Timer.After(BG_SLICE_DELAY, packStep)
        else
            packStep()
        end
    end

    if snap.ids and snap.hash then
        packAll(snap.hash, snap.ids)
        return
    end
    local function beginHash()
        AuctionSync.FingerprintAsync(snap, packAll, isCancelled)
    end
    if deferFirst and C_Timer and C_Timer.After then
        C_Timer.After(BG_SLICE_DELAY, beginHash)
    else
        beginHash()
    end
end

-- Stateful streaming decoder for incoming snapshot lines.
-- Computes the djb2 hash incrementally as strictly ascending chunks arrive, so
-- FinishDecode validates the transfer in O(1) without re-sorting or hashing.
function AuctionSync.NewDecoder(stamp, count, hash, scanner)
    return {
        stamp = stamp,
        maxDayCode = math.max(0, ns.AH.TodayDay() + 1),
        count = count,
        hash = hash,
        scanner = scanner,
        prices = {},
        days = {},
        prevID = 0,
        expectedSeq = 1,
        got = 0,
        hashState = ns.Sync.DJB2_INIT,
        failed = false,
    }
end

function AuctionSync.DecodeChunk(dec, seq, body)
    if dec.failed or seq ~= dec.expectedSeq then
        dec.failed = true
        return false
    end
    dec.expectedSeq = seq + 1
    local parts = {}
    local pos, len = 1, #body
    while pos <= len do
        local delta, nextPos = ns.Sync.UnpackInt(body, pos)
        if not delta or delta <= 0 then
            dec.failed = true
            return false
        end
        local price, afterPrice = ns.Sync.UnpackInt(body, nextPos)
        if not price or price <= 0 or price > MAX_PRICE then
            dec.failed = true
            return false
        end
        local code, afterDay = ns.Sync.UnpackInt(body, afterPrice)
        if not code or code > dec.maxDayCode then
            dec.failed = true
            return false
        end
        dec.prevID = dec.prevID + delta
        if code > 0 then dec.days[dec.prevID] = code - 1 end
        dec.prices[dec.prevID] = price
        dec.got = dec.got + 1
        if dec.got > dec.count then
            dec.failed = true
            return false
        end
        parts[#parts + 1] = priceText(dec.prevID, price, code)
        pos = afterDay
    end
    if #parts > 0 then
        local chunkText = table.concat(parts, ",")
        if dec.got > #parts then
            chunkText = "," .. chunkText
        end
        dec.hashState = ns.Sync.Djb2Step(dec.hashState, chunkText)
    end
    return true
end

function AuctionSync.FinishDecode(dec, totalSeq)
    if dec.failed then
        return nil, "corrupt"
    end
    if dec.expectedSeq - 1 ~= totalSeq then
        return nil, "missing chunks"
    end
    if dec.got ~= dec.count then
        return nil, "count mismatch"
    end
    if string.format("%08x", dec.hashState) ~= dec.hash then
        return nil, "hash mismatch"
    end
    return dec.prices
end
