local _, ns = ...

-- On-demand guild sync for full Auctionator price snapshots over hidden addon
-- messages on GUILD (prefix "MktAH", separate from recipe sync's "Marketplace"
-- so older clients ignore it cleanly).
--
-- Wire protocol (version 1):
--   Q:1:<myStamp>                        "anyone have AH data newer than this?"
--   O:1:<stamp>:<count>:<hash>           "I have a newer scan" (jittered; newer wins)
--   G:1:<to>:<stamp>:<hash>              "please send that scan to the guild"
--   S:1:<stamp>:<count>:<hash>:<scanner> start of snapshot stream
--   D:1:<hash>:<seq>:<packed>            delta-packed (idDelta, price) via Sync.PackInt
--   E:1:<hash>:<totalSeq>                end of stream (verified by count + hash)
--
-- Everything travels on GUILD, so any other online guildmate who is behind
-- also receives the snapshot passively when one person clicks Check Guild.
local AuctionSync = {}
ns.AuctionSync = AuctionSync

AuctionSync.PREFIX = "MktAH"
AuctionSync.VERSION = "1"
AuctionSync.REQUEST_GAP = 30
AuctionSync.OFFER_WAIT = 4
AuctionSync.TRANSFER_STALL = 15
AuctionSync.PASSIVE_INTERVAL = 900  -- 15 minutes between passive checks
AuctionSync.PASSIVE_MIN_DELTA = 300 -- ignore passive offers <5 min newer than ours
AuctionSync.SCAN_ANNOUNCE_DELAY = 10

local MAX_LINE = 250
local MAX_ITEMS = 50000
local MAX_PRICE = 99999999999
local SEND_TAG = "@ah_send"
local CLOCK_SKEW = 3600

local function cleanField(text)
    return (tostring(text or ""):gsub("[:;=,]", " "))
end

local function shortName(name)
    if ns.Data and ns.Data.ShortName then
        return ns.Data.ShortName(name)
    end
    return (tostring(name or ""):gsub("%-[^%-]*$", ""))
end

local function sortedIDs(prices)
    local ids = {}
    for id, price in pairs(prices or {}) do
        if type(id) == "number" and id > 0 and id == math.floor(id)
            and type(price) == "number" and price > 0 and price <= MAX_PRICE then
            ids[#ids + 1] = id
        end
    end
    table.sort(ids)
    return ids
end

-- Codec ---------------------------------------------------------------------

-- Deterministic 8-hex fingerprint of a price map { [itemID] = copper }.
function AuctionSync.Hash(prices)
    local ids = sortedIDs(prices)
    local parts = {}
    for i, id in ipairs(ids) do
        parts[i] = id .. "=" .. math.floor(prices[id] + 0.5)
    end
    return ns.Sync.Djb2(table.concat(parts, ","))
end

-- Encodes a price snapshot into addon-message lines <= MAX_LINE bytes.
-- Returns lines, hash, count, totalSeq.
function AuctionSync.Encode(prices, stamp, scanner)
    local ids = sortedIDs(prices)
    local count = #ids
    local hash = AuctionSync.Hash(prices)
    local lines = {
        string.format("S:%s:%d:%d:%s:%s", AuctionSync.VERSION, math.floor(stamp or 0), count, hash, cleanField(scanner or "")),
    }
    local prevID, seq = 0, 1
    local head = string.format("D:%s:%s:%d:", AuctionSync.VERSION, hash, seq)
    local line = head
    local inLine = 0

    for _, id in ipairs(ids) do
        local price = math.floor(prices[id] + 0.5)
        local pair = ns.Sync.PackInt(id - prevID) .. ns.Sync.PackInt(price)
        if inLine > 0 and #line + #pair > MAX_LINE then
            lines[#lines + 1] = line
            seq = seq + 1
            head = string.format("D:%s:%s:%d:", AuctionSync.VERSION, hash, seq)
            line = head
            inLine = 0
        end
        line = line .. pair
        inLine = inLine + 1
        prevID = id
    end
    if inLine > 0 then
        lines[#lines + 1] = line
    else
        seq = 0
    end
    lines[#lines + 1] = string.format("E:%s:%s:%d", AuctionSync.VERSION, hash, seq)
    return lines, hash, count, seq
end

-- Stateful streaming decoder for incoming snapshot lines.
function AuctionSync.NewDecoder(stamp, count, hash, scanner)
    return {
        stamp = stamp,
        count = count,
        hash = hash,
        scanner = scanner,
        prices = {},
        prevID = 0,
        expectedSeq = 1,
        got = 0,
        failed = false,
    }
end

function AuctionSync.DecodeChunk(dec, seq, body)
    if dec.failed or seq ~= dec.expectedSeq then
        dec.failed = true
        return false
    end
    dec.expectedSeq = seq + 1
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
        dec.prevID = dec.prevID + delta
        dec.prices[dec.prevID] = price
        dec.got = dec.got + 1
        if dec.got > dec.count then
            dec.failed = true
            return false
        end
        pos = afterPrice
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
    if AuctionSync.Hash(dec.prices) ~= dec.hash then
        return nil, "hash mismatch"
    end
    return dec.prices
end

-- Session state -------------------------------------------------------------

local status = nil       -- { phase, at, done, got, total, from, imported, stamp, offers, gen, passive }
local sendStatus = nil   -- { hash, sent, total } while streaming our scan out
local pendingOffer = nil -- { token, stamp, count, hash }
local pendingPull = nil  -- { token, hash } jittered auto-pull for an unsolicited offer
local prepared = nil     -- { scannedAt, count, hash, prices, by } cached for an active offer
local incoming = nil     -- { sender, decoder }
local lastPassiveAt = -math.huge
local announceToken = nil
local genCounter = 0

local function debug(msg)
    if ns.db and ns.db.settings and ns.db.settings.debug then
        ns.Print("|cff8c949fah sync:|r " .. msg)
    end
end

local function syncEnabled()
    return not (ns.db and ns.db.settings and ns.db.settings.ahSync == false)
end

local function passiveEnabled()
    return syncEnabled()
        and not (ns.db and ns.db.settings and ns.db.settings.ahAutoSync == false)
        and ns.AH ~= nil and ns.AH.HasAuctionator ~= nil and ns.AH.HasAuctionator()
end

local function inCombat()
    return InCombatLockdown ~= nil and InCombatLockdown() == true
end

local function nextGen()
    genCounter = genCounter + 1
    return genCounter
end

local function notify()
    if AuctionSync.OnState then
        AuctionSync.OnState()
    end
end

local function sendControl(text)
    ns.Sync.Send(AuctionSync.PREFIX, text, "GUILD", true)
end

local function currentStamp()
    local snap = ns.AH and ns.AH.BestSnapshot and ns.AH.BestSnapshot()
    return (snap and snap.scannedAt) or 0
end

local function myDisplayName()
    if ns.Sync.selfName then
        return shortName(ns.Sync.selfName)
    end
    if ns.char then
        return shortName(ns.char.rosterName or ns.char.fullName or ns.char.name)
    end
    return UnitName and UnitName("player") or "Guildmate"
end

local function offerBeats(aStamp, aCount, aHash, bStamp, bCount, bHash)
    if aStamp ~= bStamp then
        return aStamp > bStamp
    end
    if aCount ~= bCount then
        return aCount > bCount
    end
    return (aHash or "") > (bHash or "")
end

local function scheduleCooldownClear(s)
    local left = (s.at or time()) + AuctionSync.REQUEST_GAP - time()
    if left > 0 and C_Timer and C_Timer.After then
        C_Timer.After(left, function()
            if status == s then
                notify()
            end
        end)
    end
end

local function finishStatus(s, phase)
    s.phase = phase
    s.done = time()
    notify()
    scheduleCooldownClear(s)
end

local function armStallTimer(s)
    local gen = nextGen()
    s.gen = gen
    if not (C_Timer and C_Timer.After) then
        return
    end
    C_Timer.After(AuctionSync.TRANSFER_STALL, function()
        if status == s and s.gen == gen and not s.done then
            incoming = nil
            finishStatus(s, "failed")
        end
    end)
end

-- Outgoing streaming --------------------------------------------------------

local function startSending(snap, expectedHash)
    if not snap or snap.count == 0 then
        return
    end
    local lines, hash = AuctionSync.Encode(snap.prices, snap.scannedAt, snap.by or myDisplayName())
    if expectedHash and hash ~= expectedHash then
        return
    end
    if sendStatus and sendStatus.hash == hash then
        return
    end
    ns.Sync.CancelTag(SEND_TAG)
    local s = { hash = hash, sent = 0, total = #lines }
    sendStatus = s
    notify()
    for i, line in ipairs(lines) do
        local isLast = i == #lines
        ns.Sync.Send(AuctionSync.PREFIX, line, "GUILD", false, SEND_TAG, function()
            if sendStatus ~= s then
                return
            end
            s.sent = i
            if isLast then
                sendStatus = nil
            end
            notify()
        end)
    end
end

-- Message handlers ----------------------------------------------------------

local handlers = {}

local function scheduleOffer(peerStamp)
    local snap = ns.AH and ns.AH.BestSnapshot and ns.AH.BestSnapshot()
    if not snap or snap.count == 0 or (snap.scannedAt or 0) <= peerStamp then
        return
    end
    local hash = AuctionSync.Hash(snap.prices)
    prepared = {
        scannedAt = snap.scannedAt,
        count = snap.count,
        hash = hash,
        prices = snap.prices,
        by = snap.by or myDisplayName(),
    }
    local token = {}
    pendingOffer = { token = token, stamp = snap.scannedAt, count = snap.count, hash = hash }
    -- Shorter wait when our scan is fresher; jitter prevents simultaneous replies.
    local wait = 0.4 + math.random() * 1.8
    local function post()
        if pendingOffer and pendingOffer.token == token then
            pendingOffer = nil
            sendControl(string.format("O:%s:%d:%d:%s", AuctionSync.VERSION, snap.scannedAt, snap.count, hash))
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(wait, post)
    else
        post()
    end
end

local function scheduleAutoPull(sender, stamp, count, hash)
    if not passiveEnabled() or inCombat() or incoming or sendStatus then
        return
    end
    if status and not status.done then
        return
    end
    if stamp < currentStamp() + AuctionSync.PASSIVE_MIN_DELTA then
        return
    end
    if pendingPull and pendingPull.hash == hash then
        return
    end
    local token = {}
    pendingPull = { token = token, hash = hash }
    local wait = 1.5 + math.random() * 3.0
    local function pull()
        if not (pendingPull and pendingPull.token == token) then
            return
        end
        pendingPull = nil
        if not passiveEnabled() or inCombat() or incoming or sendStatus then
            return
        end
        if stamp < currentStamp() + AuctionSync.PASSIVE_MIN_DELTA then
            return
        end
        local s = {
            at = time(),
            phase = "waiting",
            from = shortName(sender),
            total = count,
            wantHash = hash,
            passive = true,
            gen = nextGen(),
        }
        status = s
        lastPassiveAt = time()
        debug("auto-pulling newer scan from " .. s.from)
        sendControl(string.format("G:%s:%s:%d:%s", AuctionSync.VERSION, sender, stamp, hash))
        armStallTimer(s)
        notify()
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(wait, pull)
    else
        pull()
    end
end

function handlers.Q(sender, rest)
    if ns.Sync.IsMe(sender) then
        return
    end
    local version, stampStr = rest:match("^(%d+):(%d+)$")
    local peerStamp = tonumber(stampStr)
    if version ~= AuctionSync.VERSION or not peerStamp then
        return
    end
    lastPassiveAt = time()
    scheduleOffer(peerStamp)
end

function handlers.O(sender, rest)
    local version, stampStr, countStr, hash = rest:match("^(%d+):(%d+):(%d+):(%x+)$")
    local stamp, count = tonumber(stampStr), tonumber(countStr)
    if version ~= AuctionSync.VERSION or not stamp or not count or count <= 0 or count > MAX_ITEMS then
        return
    end
    if ns.Sync.IsMe(sender) then
        return
    end
    if pendingOffer then
        if not offerBeats(pendingOffer.stamp, pendingOffer.count, pendingOffer.hash, stamp, count, hash) then
            pendingOffer = nil
        end
    end
    if status and status.phase == "asking" then
        local minDelta = status.passive and AuctionSync.PASSIVE_MIN_DELTA or 1
        if stamp >= (status.stamp or 0) + minDelta then
            status.offers[#status.offers + 1] = {
                sender = sender,
                stamp = stamp,
                count = count,
                hash = hash,
            }
        end
        return
    end
    -- Unsolicited offer (e.g. a guildmate just finished a full AH scan).
    scheduleAutoPull(sender, stamp, count, hash)
end

function handlers.G(sender, rest)
    local version, to, stampStr, hash = rest:match("^(%d+):([^:]+):(%d+):(%x+)$")
    local stamp = tonumber(stampStr)
    if version ~= AuctionSync.VERSION or not stamp then
        return
    end
    -- Another guildmate already asked for this scan; drop our pending auto-pull.
    if pendingPull and pendingPull.hash == hash then
        pendingPull = nil
    end
    lastPassiveAt = time()
    if not ns.Sync.IsMe(to) then
        return
    end
    pendingOffer = nil
    if prepared and prepared.hash == hash then
        debug("streaming prepared scan (" .. prepared.count .. " items)")
        startSending(prepared, hash)
        return
    end
    local snap = ns.AH and ns.AH.BestSnapshot and ns.AH.BestSnapshot()
    if snap and snap.count > 0 and snap.scannedAt >= stamp then
        debug("streaming scan (" .. snap.count .. " items)")
        startSending(snap, hash)
    end
end

function handlers.S(sender, rest)
    if ns.Sync.IsMe(sender) then
        return
    end
    local version, stampStr, countStr, hash, scanner = rest:match("^(%d+):(%d+):(%d+):(%x+):(.*)$")
    local stamp, count = tonumber(stampStr), tonumber(countStr)
    if version ~= AuctionSync.VERSION or not stamp or not count or count <= 0 or count > MAX_ITEMS then
        return
    end
    if pendingPull and pendingPull.hash == hash then
        pendingPull = nil
    end
    lastPassiveAt = time()
    local wantByRequest = status and (status.phase == "waiting" or status.phase == "asking") and status.wantHash == hash
    if not wantByRequest then
        if not passiveEnabled() or stamp <= currentStamp() then
            return
        end
    end
    local who = (scanner and scanner ~= "") and scanner or shortName(sender)
    local dec = AuctionSync.NewDecoder(stamp, count, hash, who)
    local s = status and not status.done and status or { at = time() }
    s.phase = "receiving"
    s.from = who
    s.got = 0
    s.total = count
    s.wantHash = hash
    status = s
    incoming = { sender = sender, decoder = dec }
    debug(string.format("receiving %d prices from %s", count, who))
    armStallTimer(s)
    notify()
end

function handlers.D(sender, rest)
    if not incoming or incoming.sender ~= sender then
        return
    end
    local version, hash, seqStr, body = rest:match("^(%d+):(%x+):(%d+):(.*)$")
    local seq = tonumber(seqStr)
    if version ~= AuctionSync.VERSION or hash ~= incoming.decoder.hash or not seq then
        return
    end
    if not AuctionSync.DecodeChunk(incoming.decoder, seq, body) then
        incoming = nil
        if status and not status.done then
            finishStatus(status, "failed")
        end
        return
    end
    if status and not status.done then
        status.got = incoming.decoder.got
        armStallTimer(status)
        notify()
    end
end

function handlers.E(sender, rest)
    if not incoming or incoming.sender ~= sender then
        return
    end
    local version, hash, seqStr = rest:match("^(%d+):(%x+):(%d+)$")
    local totalSeq = tonumber(seqStr)
    if version ~= AuctionSync.VERSION or hash ~= incoming.decoder.hash or not totalSeq then
        return
    end
    local dec = incoming.decoder
    incoming = nil
    local prices = AuctionSync.FinishDecode(dec, totalSeq)
    if not prices then
        if status and not status.done then
            finishStatus(status, "failed")
        end
        return
    end
    local nowTime = ns.Now()
    local safeStamp = math.min(dec.stamp, nowTime + CLOCK_SKEW)
    if safeStamp > nowTime then
        safeStamp = nowTime
    end
    local count, imported = ns.AH.ImportSnapshot(prices, safeStamp, dec.scanner)
    lastPassiveAt = time()
    local s = status and not status.done and status or { at = time() }
    s.from = dec.scanner
    s.got = count
    s.total = count
    s.imported = imported
    status = s
    debug(string.format("updated %d prices from %s (%d into Auctionator)", count, dec.scanner or "guild", imported))
    finishStatus(s, "updated")
    ns.Refresh()
end

function AuctionSync.OnMessage(prefix, text, channel, sender)
    if prefix ~= AuctionSync.PREFIX or channel ~= "GUILD" or type(text) ~= "string" then
        return
    end
    if not syncEnabled() then
        return
    end
    local kind, rest = text:match("^(%a):(.+)$")
    if kind and handlers[kind] then
        handlers[kind](sender, rest)
    end
end

-- Public API ----------------------------------------------------------------

local function pickBestOffer(s)
    if status ~= s or s.phase ~= "asking" or s.done then
        return
    end
    local best
    for _, o in ipairs(s.offers) do
        if not best or offerBeats(o.stamp, o.count, o.hash, best.stamp, best.count, best.hash) then
            best = o
        end
    end
    if not best then
        local online = ns.Sync.PeersOnline and ns.Sync.PeersOnline() or 0
        finishStatus(s, online > 0 and "current" or "alone")
        return
    end
    s.phase = "waiting"
    s.from = shortName(best.sender)
    s.total = best.count
    s.wantHash = best.hash
    debug("requesting scan from " .. s.from)
    sendControl(string.format("G:%s:%s:%d:%s", AuctionSync.VERSION, best.sender, best.stamp, best.hash))
    armStallTimer(s)
    notify()
end

local function startQuery(passive)
    local s = {
        at = time(),
        phase = "asking",
        stamp = currentStamp(),
        offers = {},
        passive = passive == true,
        gen = nextGen(),
    }
    status = s
    lastPassiveAt = time()
    sendControl(string.format("Q:%s:%d", AuctionSync.VERSION, s.stamp))
    notify()
    local gen = s.gen
    if C_Timer and C_Timer.After then
        C_Timer.After(AuctionSync.OFFER_WAIT, function()
            if status == s and s.gen == gen then
                pickBestOffer(s)
            end
        end)
    else
        pickBestOffer(s)
    end
    return true
end

-- Asks the guild if anyone has a more recent Auctionator scan.
-- Returns true, or false and reason ("disabled", "guild", or "wait").
function AuctionSync.RequestNewer()
    if not syncEnabled() then
        return false, "disabled"
    end
    if not (IsInGuild and IsInGuild()) or not ns.db then
        return false, "guild"
    end
    if AuctionSync.Cooldown() > 0 then
        return false, "wait"
    end
    debug("manual check for newer AH prices")
    return startQuery(false)
end

-- Passive background check for Auctionator users (at login and periodically).
-- Skips if disabled, without Auctionator, in combat, busy, or recently synced.
function AuctionSync.PassiveCheck(immediate)
    if not passiveEnabled() or not (IsInGuild and IsInGuild()) or not ns.db then
        return false, "disabled"
    end
    if inCombat() or AuctionSync.Cooldown() > 0 then
        return false, "busy"
    end
    if time() - lastPassiveAt < AuctionSync.PASSIVE_INTERVAL then
        return false, "recent"
    end
    if immediate ~= true and C_Timer and C_Timer.After then
        C_Timer.After(math.random() * 45, function() AuctionSync.PassiveCheck(true) end)
        return true
    end
    debug("passive check for newer AH prices")
    return startQuery(true)
end

-- Called when a local full Auctionator scan finishes: announces an offer so
-- online guild Auctionator users with older data can pull it in the background.
function AuctionSync.AnnounceScan(immediate)
    if not passiveEnabled() or not (IsInGuild and IsInGuild()) or not ns.db then
        return false
    end
    local token = {}
    announceToken = token
    local function post()
        if announceToken ~= token then
            return
        end
        announceToken = nil
        if not passiveEnabled() or not (IsInGuild and IsInGuild()) or inCombat() then
            return
        end
        local snap = ns.AH and ns.AH.BestSnapshot and ns.AH.BestSnapshot()
        if not snap or snap.count == 0 or (snap.scannedAt or 0) <= 0 then
            return
        end
        local hash = AuctionSync.Hash(snap.prices)
        prepared = {
            scannedAt = snap.scannedAt,
            count = snap.count,
            hash = hash,
            prices = snap.prices,
            by = snap.by or myDisplayName(),
        }
        lastPassiveAt = time()
        debug(string.format("announcing local scan (%d items)", snap.count))
        sendControl(string.format("O:%s:%d:%d:%s", AuctionSync.VERSION, snap.scannedAt, snap.count, hash))
    end
    if immediate ~= true and C_Timer and C_Timer.After then
        C_Timer.After(AuctionSync.SCAN_ANNOUNCE_DELAY, post)
    else
        post()
    end
    return true
end

function AuctionSync.Cooldown()
    if sendStatus then
        return AuctionSync.REQUEST_GAP
    end
    if not status then
        return 0
    end
    if not status.done then
        return AuctionSync.REQUEST_GAP
    end
    if status.passive then
        return 0
    end
    return math.max(0, (status.at or 0) + AuctionSync.REQUEST_GAP - time())
end

function AuctionSync.State()
    if sendStatus then
        return "sending", sendStatus.sent, sendStatus.total, nil, 0
    end
    if status then
        return status.phase, status.got or 0, status.total or 0, status.from, status.imported or 0
    end
    return nil
end

function AuctionSync.StatusText()
    local phase, got, total, from, imported = AuctionSync.State()
    if phase == "asking" then
        return "Asking guild for newer prices…"
    elseif phase == "waiting" then
        return "Requesting scan from " .. (from or "guildmate") .. "…"
    elseif phase == "receiving" then
        return total > 0 and string.format("Receiving: %d / %d items", got, total) or "Receiving prices…"
    elseif phase == "sending" then
        return total > 0 and string.format("Sharing scan: %d / %d", got, total) or "Sharing scan…"
    elseif phase == "current" then
        return "Up to date"
    elseif phase == "alone" then
        return "Nobody else with Marketplace is online"
    elseif phase == "updated" then
        local who = from and (" from " .. from) or ""
        local extra = imported > 0 and " (+ Auctionator)" or ""
        return string.format("Updated %s%s%s", ns.Plural(got, "price"), who, extra)
    elseif phase == "failed" then
        return "Transfer interrupted; try again"
    end
    return ""
end

function AuctionSync.Reset()
    status, sendStatus, pendingOffer, pendingPull, prepared, incoming = nil, nil, nil, nil, nil, nil
    announceToken = nil
    lastPassiveAt = -math.huge
    ns.Sync.CancelTag(SEND_TAG)
end

function AuctionSync.Init()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        C_ChatInfo.RegisterAddonMessagePrefix(AuctionSync.PREFIX)
    end
    if C_Timer and C_Timer.NewTicker then
        C_Timer.NewTicker(AuctionSync.PASSIVE_INTERVAL, function()
            AuctionSync.PassiveCheck()
        end)
    end
end
