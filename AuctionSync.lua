local _, ns = ...

-- On-demand guild sync for full Auctionator price snapshots over hidden addon
-- messages on GUILD (prefix "MktAH", separate from recipe sync's "Marketplace"
-- so older clients ignore it cleanly).
--
-- Wire protocol (version 2):
--   Q:2:<myStamp>                        "anyone have AH data newer than this?"
--   P:2:<queryStamp>                     still preparing a large snapshot
--   O:2:<stamp>:<count>:<hash>           "I have a newer scan" (jittered; newer wins)
--   G:2:<to>:<stamp>:<hash>              "please send that scan to the guild"
--   S:2:<stamp>:<count>:<hash>:<scanner> start of snapshot stream
--   D:2:<hash>:<seq>:<packed>            delta-packed (idDelta, price, dayCode) via Sync.PackInt
--   E:2:<hash>:<totalSeq>                end of stream (verified by count + hash)
--
-- Everything travels on GUILD, so any other online guildmate who is behind
-- also receives the snapshot passively when one person clicks Refresh.
local AuctionSync = ns.AuctionSync

AuctionSync.PREFIX = "MktAH"
AuctionSync.REQUEST_GAP = 30
AuctionSync.OFFER_WAIT = 4
AuctionSync.TRANSFER_STALL = 15
AuctionSync.PASSIVE_INTERVAL = 900  -- 15 minutes between passive checks
AuctionSync.PASSIVE_MIN_DELTA = 300 -- ignore passive offers <5 min newer than ours
AuctionSync.SCAN_ANNOUNCE_DELAY = 10

local MAX_ITEMS = 50000
local PREPARING_DELAY = 2
local PREPARING_WAIT = 60
local SEND_TAG = "@ah_send"
local CONTROL_TAG = "@ah_control"
local COMBAT_RETRY_WAIT = 1

local function shortName(name)
    if ns.Data and ns.Data.ShortName then
        return ns.Data.ShortName(name)
    end
    return (tostring(name or ""):gsub("%-[^%-]*$", ""))
end

-- Session state -------------------------------------------------------------

local status = nil       -- { phase, at, done, got, total, from, imported, stamp, offers, deadline, passive }
local sendStatus = nil   -- { hash, sent, total } while streaming our scan out
local pendingOffer = nil -- { stamp, count, hash, rival }
local pendingPull = nil  -- { token, stamp, count, hash } jittered auto-pull for an unsolicited offer
local prepared = nil     -- { scannedAt, count, hash, prices, ids, by } cached for an active offer
local incoming = nil     -- { sender, decoder }
local lastPassiveAt = -math.huge
local announceToken = nil
local sessionGen = 0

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

local function notify()
    if AuctionSync.OnState then
        AuctionSync.OnState()
    end
end

local function sendControl(text)
    ns.Sync.Send(AuctionSync.PREFIX, text, "GUILD", true, CONTROL_TAG)
end

local function currentStamp()
    if ns.AH and ns.AH.KnownStamp then
        return ns.AH.KnownStamp()
    end
    return 0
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

local function bestSnapshotAsync(callback, deferFirst)
    if ns.AH and ns.AH.BestSnapshotAsync then
        ns.AH.BestSnapshotAsync(callback, deferFirst)
        return
    end
    callback(ns.AH and ns.AH.BestSnapshot and ns.AH.BestSnapshot() or nil)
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

-- A large transfer may have thousands of chunks. Move its deadline on each
-- arrival and keep only one timer alive for the entire transfer.
local function armStallTimer(s)
    if not (C_Timer and C_Timer.After) then return end
    local active = s.deadline ~= nil
    local clock = GetTime or time
    s.deadline = clock() + AuctionSync.TRANSFER_STALL
    if active then return end
    local scheduled = s.deadline

    local function check()
        if status ~= s or s.done or not s.deadline then return end
        local remaining = s.deadline - math.max(scheduled, clock())
        if remaining > 0 then
            scheduled = s.deadline
            C_Timer.After(remaining, check)
            return
        end
        incoming = nil
        finishStatus(s, "failed")
    end
    C_Timer.After(AuctionSync.TRANSFER_STALL, check)
end

-- Outgoing streaming --------------------------------------------------------

local function streamEncodedLines(s, lines)
    s.total = #lines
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

local function startSending(snap, expectedHash, deferFirst)
    if not snap or snap.count == 0 then
        return
    end
    if sendStatus then
        return
    end
    local mySession = sessionGen
    ns.Sync.CancelTag(SEND_TAG)
    local s = { hash = expectedHash, sent = 0, total = 0 }
    sendStatus = s
    notify()

    local function cancelled()
        if mySession ~= sessionGen or sendStatus ~= s then
            return true
        end
        if inCombat() then
            sendStatus = nil
            notify()
            return true
        end
        return false
    end

    AuctionSync.EncodeAsync(snap, snap.by or myDisplayName(), function(lines, hash)
        if mySession ~= sessionGen or sendStatus ~= s then
            return
        end
        if expectedHash and hash ~= expectedHash then
            sendStatus = nil
            notify()
            return
        end
        s.hash = hash
        streamEncodedLines(s, lines)
    end, cancelled, deferFirst)
end

-- Message handlers ----------------------------------------------------------

local handlers = {}

local function rivalBeatsStamp(rival, stamp, count)
    if not rival then
        return false
    end
    if rival.stamp ~= stamp then
        return rival.stamp > stamp
    end
    return rival.count > count
end

local function recordPendingRival(offer, stamp, count, hash)
    if offer.stamp then
        if not offerBeats(offer.stamp, offer.count, offer.hash, stamp, count, hash) then
            pendingOffer = nil
        end
        return
    end
    local r = offer.rival
    if not r or offerBeats(stamp, count, hash, r.stamp, r.count, r.hash) then
        offer.rival = { stamp = stamp, count = count, hash = hash }
    end
end

local function prepare(snap, hash, ids)
    prepared = {
        scannedAt = snap.scannedAt,
        count = #ids,
        hash = hash,
        prices = snap.prices,
        today = snap.today,
        ages = snap.ages,
        ids = ids,
        by = snap.by or myDisplayName(),
    }
end

local function scheduleOffer(peerStamp)
    if inCombat() then
        return
    end
    if currentStamp() <= peerStamp then
        return
    end
    local mySession = sessionGen
    local offer = {}
    pendingOffer = offer

    local function stillValid()
        return mySession == sessionGen and pendingOffer == offer and not inCombat()
    end

    if C_Timer and C_Timer.After then
        C_Timer.After(PREPARING_DELAY, function()
            if stillValid() and not offer.rival then
                sendControl("P:" .. AuctionSync.VERSION .. ":" .. peerStamp)
            end
        end)
    end

    local function onHashReady(snap, hash, ids)
        if not stillValid() then
            return
        end
        local r = offer.rival
        if r and not offerBeats(snap.scannedAt, snap.count, hash, r.stamp, r.count, r.hash) then
            pendingOffer = nil
            return
        end
        if #ids == 0 or #ids > MAX_ITEMS then
            pendingOffer = nil
            return
        end
        prepare(snap, hash, ids)
        offer.stamp, offer.count, offer.hash = snap.scannedAt, #ids, hash
        local wait = 0.4 + math.random() * 1.8
        local function post()
            if stillValid() then
                pendingOffer = nil
                sendControl(string.format("O:%s:%d:%d:%s", AuctionSync.VERSION, snap.scannedAt, #ids, hash))
            end
        end
        if C_Timer and C_Timer.After then
            C_Timer.After(wait, post)
        else
            post()
        end
    end

    bestSnapshotAsync(function(snap)
        if not stillValid() then
            return
        end
        if not snap or snap.count == 0 or (snap.scannedAt or 0) <= peerStamp or rivalBeatsStamp(offer.rival, snap.scannedAt, snap.count) then
            pendingOffer = nil
            return
        end
        AuctionSync.FingerprintAsync(snap, function(hash, ids)
            onHashReady(snap, hash, ids)
        end, function()
            return not stillValid()
        end)
    end, true)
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
    if pendingPull and not offerBeats(stamp, count, hash, pendingPull.stamp, pendingPull.count, pendingPull.hash) then
        return
    end
    local mySession = sessionGen
    local token = {}
    pendingPull = { token = token, hash = hash, stamp = stamp, count = count }
    local wait = 1.5 + math.random() * 3.0
    local function pull()
        if mySession ~= sessionGen or not (pendingPull and pendingPull.token == token) then
            return
        end
        pendingPull = nil
        if status and not status.done then return end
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
            wantSender = sender,
            wantStamp = stamp,
            passive = true,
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
    if ns.Sync.IsMe(sender) or inCombat() then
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

function handlers.P(sender, rest)
    if not status or status.phase ~= "asking" or ns.Sync.IsMe(sender) then return end
    local version, stamp = rest:match("^(%d+):(%d+)$")
    if version == AuctionSync.VERSION and tonumber(stamp) == status.stamp then
        status.preparing = true
    end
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
        recordPendingRival(pendingOffer, stamp, count, hash)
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
            if status.extended then
                status.choose()
            end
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
    if not ns.Sync.IsMe(to) or inCombat() then
        return
    end
    pendingOffer = nil
    if prepared and prepared.hash == hash and prepared.scannedAt == stamp then
        debug("streaming prepared scan (" .. prepared.count .. " items)")
        startSending(prepared, hash, true)
        return
    end
    local mySession = sessionGen
    bestSnapshotAsync(function(snap)
        if mySession ~= sessionGen or inCombat() then
            return
        end
        if snap and snap.count > 0 and snap.scannedAt >= stamp then
            debug("streaming scan (" .. snap.count .. " items)")
            startSending(snap, hash, false)
        end
    end, true)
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
    -- Pin the selected transfer until completion or timeout. Other guild
    -- broadcasts must not replace the decoder or interrupt a pending import.
    if status and not status.done then
        if status.phase ~= "waiting" or status.wantHash ~= hash or status.wantSender ~= sender
            or status.wantStamp ~= stamp or status.total ~= count then
            return
        end
    elseif not passiveEnabled() or inCombat() or stamp <= currentStamp() then
        return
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

local function importDecodedSnapshot(prices, safeStamp, scanner, s, mySession, days)
    local realm = ns.AH.RealmKey()
    local function cancelled()
        if mySession ~= sessionGen or status ~= s then return true end
        if not syncEnabled() or realm ~= ns.AH.RealmKey() then
            AuctionSync.Reset()
            notify()
            return true
        end
        return false
    end
    local function finishImport(count, imported)
        if mySession ~= sessionGen then
            return
        end
        lastPassiveAt = time()
        s.from = scanner
        s.got = count
        s.total = count
        s.imported = imported
        status = s
        debug(string.format("updated %d prices from %s (%d into Auctionator)", count, scanner or "guild", imported))
        finishStatus(s, "updated")
        ns.Refresh()
    end

    local function runImport()
        if cancelled() then
            return
        end
        if inCombat() and C_Timer and C_Timer.After then
            C_Timer.After(COMBAT_RETRY_WAIT, runImport)
            return
        end
        if safeStamp < currentStamp() then
            finishStatus(s, "current")
            return
        end
        if ns.AH.ImportSnapshotAsync then
            ns.AH.ImportSnapshotAsync(prices, safeStamp, scanner, finishImport, days, cancelled)
        else
            finishImport(ns.AH.ImportSnapshot(prices, safeStamp, scanner, days))
        end
    end

    runImport()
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
    local safeStamp = math.min(dec.stamp, nowTime)
    lastPassiveAt = time()
    local s = status and not status.done and status or { at = time() }
    s.deadline = nil
    s.phase = "importing"
    s.from = dec.scanner
    status = s
    notify()
    importDecodedSnapshot(prices, safeStamp, dec.scanner, s, sessionGen, dec.days)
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
    if not best and s.preparing and not s.extended and C_Timer and C_Timer.After then
        s.extended = true
        C_Timer.After(PREPARING_WAIT, s.choose)
        return
    end
    if not best and s.extended then
        finishStatus(s, "failed")
        return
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
    s.wantSender = best.sender
    s.wantStamp = best.stamp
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
    }
    s.choose = function() pickBestOffer(s) end
    pendingPull = nil
    status = s
    lastPassiveAt = time()
    notify()

    sendControl(string.format("Q:%s:%d", AuctionSync.VERSION, s.stamp))
    if C_Timer and C_Timer.After then
        C_Timer.After(AuctionSync.OFFER_WAIT, s.choose)
    else
        s.choose()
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
    local mySession = sessionGen
    local token = {}
    announceToken = token
    local function canPost()
        return mySession == sessionGen and announceToken == token
            and passiveEnabled() and (IsInGuild and IsInGuild()) and not inCombat()
    end
    local function post()
        if not canPost() then
            return
        end
        bestSnapshotAsync(function(snap)
            if not canPost() or not snap or snap.count == 0 or (snap.scannedAt or 0) <= 0 then
                return
            end
            AuctionSync.FingerprintAsync(snap, function(hash, ids)
                if not canPost() then
                    return
                end
                announceToken = nil
                if #ids == 0 or #ids > MAX_ITEMS then return end
                prepare(snap, hash, ids)
                lastPassiveAt = time()
                debug(string.format("announcing local scan (%d items)", snap.count))
                sendControl(string.format("O:%s:%d:%d:%s", AuctionSync.VERSION, snap.scannedAt, #ids, hash))
            end, function()
                return not canPost()
            end)
        end, true)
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
    local phase, got, total, from = AuctionSync.State()
    if phase == "asking" then
        return "Asking guild for newer prices…"
    elseif phase == "waiting" then
        return "Requesting scan from " .. (from or "guildmate") .. "…"
    elseif phase == "receiving" then
        return total > 0 and string.format("Receiving: %d / %d items", got, total) or "Receiving prices…"
    elseif phase == "importing" then
        return "Importing prices…"
    elseif phase == "sending" then
        return total > 0 and string.format("Sharing scan: %d / %d", got, total) or "Sharing scan…"
    elseif phase == "current" then
        return "Up to date"
    elseif phase == "alone" then
        return "Nobody else with Marketplace is online"
    elseif phase == "updated" then
        local who = from and (" from " .. from) or ""
        return string.format("Updated %s%s", ns.Plural(got, "price"), who)
    elseif phase == "failed" then
        return "Transfer interrupted; try again"
    end
    return ""
end

function AuctionSync.Reset()
    sessionGen = sessionGen + 1
    status, sendStatus, pendingOffer, pendingPull, prepared, incoming = nil, nil, nil, nil, nil, nil
    announceToken = nil
    lastPassiveAt = -math.huge
    ns.Sync.CancelTag(SEND_TAG)
    ns.Sync.CancelTag(CONTROL_TAG)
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
