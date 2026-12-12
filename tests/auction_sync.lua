-- Guild price transfers with isolated SavedVariables and simulated timer deadlines.
local test, eq = ...
local NOW = 1795260000

local function client()
    local ns = { db = { ah = {}, settings = {} }, char = { name = "Me" } }
    local raw, queue, sent = {}, {}, {}
    local elapsed = 0
    local env = setmetatable({
        time = function() return NOW end,
        GetTime = function() return elapsed end,
        GetRealmName = function() return "Test" end,
        IsInGuild = function() return true end,
        Auctionator = { API = { v1 = {} }, Database = { db = raw } },
        C_Timer = { After = function(delay, fn)
            queue[#queue + 1] = { at = elapsed + delay, fn = fn }
        end },
    }, { __index = _G })
    env._G = env
    for _, file in ipairs({ "Init", "RecipeCodec", "Sync", "Auctionator", "AuctionCodec", "AuctionSync" }) do
        setfenv(assert(loadfile(file .. ".lua")), env)("Marketplace", ns)
    end
    ns.Sync.selfName = "Me"
    ns.Sync.Send = function(_, line)
        sent[#sent + 1] = { at = elapsed, line = line }
    end
    local function flush(untilTime)
        while #queue > 0 do
            table.sort(queue, function(a, b) return a.at < b.at end)
            if untilTime and queue[1].at > untilTime then break end
            local job = table.remove(queue, 1)
            elapsed = job.at
            job.fn()
        end
        if untilTime then elapsed = math.max(elapsed, untilTime) end
    end
    local function receive(line, who)
        ns.AuctionSync.OnMessage("MktAH", line, "GUILD", who or "Alice")
    end
    return ns, raw, receive, flush, sent
end

test("Dated prices survive a relay and never displace later observations", function()
    local ns, raw, receive, flush, sent = client()
    local today = ns.AH.TodayDay()
    raw["2"] = { m = 700, h = { [tostring(today - 1)] = 700 } }
    raw["3"] = { m = 500, l = { [tostring(today)] = 500 } }
    local prices = { [1] = 100, [2] = 200, [3] = 300, [4] = 400 }
    local days = { [1] = today - 21, [2] = today - 2, [3] = today }
    local lines, hash = ns.AuctionSync.Encode(prices, NOW, "Alice", days)
    eq(ns.AuctionSync.Hash(prices, days), hash)
    days[1] = today
    assert(ns.AuctionSync.Hash(prices, days) ~= hash, "changing a date invalidates the hash")
    for _, line in ipairs(lines) do receive(line) end
    flush()
    eq(raw["1"].l[tostring(today - 21)], 100)
    eq(raw["2"].m, 700)
    eq(raw["3"].m, 500, "preserve same-day local observation")
    eq(raw["4"], nil, "unknown days stay out of Auctionator")
    eq(ns.AH.Age(1), 21)
    local snap = ns.AH.BestSnapshot()
    eq(snap.ages[1], 21)
    eq(snap.prices[2], 700)
    eq(snap.ages[4], nil)
    receive("Q:2:0")
    flush()
    local offer = sent[#sent].line
    local offeredHash = assert(offer:match("^O:2:%d+:4:(%x+)$"))
    receive("G:2:Me:" .. NOW .. ":" .. offeredHash)
    flush()
    local peer, _, deliver, drain = client()
    for _, message in ipairs(sent) do
        if message.line:match("^[SDE]:") then deliver(message.line) end
    end
    drain()
    eq(peer.AH.Age(1), 21, "relaying a snapshot retains historical dates")
    eq(peer.AH.Age(4), nil)
end)

test("Legacy snapshots and isolated price updates cannot claim a full scan", function()
    local ns, raw, receive, flush, sent = client()
    local day = ns.AH.TodayDay()
    raw["1"] = { m = 450, l = { [tostring(day)] = 450 } }
    ns.db.ah.Test = { prices = { [1] = 100, [2] = 200 }, scannedAt = NOW }
    local snap = ns.AH.BestSnapshot()
    eq(snap.prices[1], 450)
    eq(snap.ages[2], nil, "legacy dates remain unknown")
    eq(ns.AH.KnownStamp(), 0)
    receive("Q:2:0")
    receive("S:1:" .. NOW .. ":1:12345678:Alice")
    flush()
    eq(#sent, 0)
    eq(ns.AuctionSync.State(), nil)
    ns.db.settings.ahImport = false
    ns.AH.ImportSnapshot({ [2] = 300 }, NOW - 60, "Alice", { [2] = day - 1 })
    ns.AH.ImportSnapshot({ [2] = 100 }, NOW, "Bob", { [2] = day - 10 })
    eq(ns.AH.AuctionPrice(2), 300, "a newer snapshot can contain an older price")
    eq(ns.AH.Age(2), 1)
end)

test("Manual request wins over a previously scheduled background pull", function()
    local ns, _, receive, flush, sent = client()
    receive("O:2:" .. NOW .. ":1:12345678")
    assert(ns.AuctionSync.RequestNewer())
    flush(ns.AuctionSync.OFFER_WAIT - 0.1)
    eq(ns.AuctionSync.State(), "asking")
    eq(#sent, 1)
    eq(sent[1].line, "Q:2:0")
end)

test("Older broadcasts cannot interrupt reception or resume after cancellation", function()
    local ns, raw, receive, flush = client()
    local prices = {}
    for id = 1, 401 do prices[id] = 500 + id end
    local lines = ns.AuctionSync.Encode(prices, NOW, "Alice")
    local older = ns.AuctionSync.Encode({ [1] = 1 }, NOW - 600, "Bob")
    receive(lines[1])
    receive(older[1], "Bob")
    eq(select(4, ns.AuctionSync.State()), "Alice")
    for i = 2, #lines do receive(lines[i]) end
    eq(ns.AuctionSync.State(), "importing")
    receive(older[1], "Bob")
    eq(ns.AuctionSync.State(), "importing")
    ns.db.settings.ahSync = false
    ns.AuctionSync.Reset()
    flush()
    eq(ns.AH.Store(false), nil, "cancel before storage")
    eq(next(raw), nil)
    ns.db.settings.ahSync = true
    local small = {}
    for id = 1, 100 do small[id] = 100 end
    for _, line in ipairs(ns.AuctionSync.Encode(small, NOW, "Alice")) do receive(line) end
    assert(next(raw), "first import slice ran")
    ns.AuctionSync.Reset()
    flush()
    local count = 0
    for _ in pairs(raw) do count = count + 1 end
    assert(count < 100, "cancel stops the remaining database writes")
end)

test("A stalled transfer expires relative to its last chunk", function()
    local ns, _, receive, flush = client()
    local lines = ns.AuctionSync.Encode({ [1] = 100 }, NOW, "Alice")
    receive(lines[1])
    flush(ns.AuctionSync.TRANSFER_STALL - 1)
    receive(lines[2])
    flush(ns.AuctionSync.TRANSFER_STALL)
    eq(ns.AuctionSync.State(), "receiving", "the prior deadline is superseded")
    flush(2 * ns.AuctionSync.TRANSFER_STALL)
    eq(ns.AuctionSync.State(), "failed")
    receive(lines[1])
    receive(lines[2])
    receive(lines[3])
    flush()
    eq(ns.AuctionSync.State(), "updated")
end)

test("A large cold scan signals progress and reuses the cached fingerprint", function()
    local ns, raw, receive, flush, sent = client()
    local today = ns.AH.TodayDay()
    local history = { [tostring(today)] = 1 }
    for i = 1, 50000 do raw[tostring(i)] = { m = i, l = history } end
    ns.AH.RecordLocalScan(NOW, "Me")
    receive("Q:2:0")
    flush()
    eq(sent[1].line, "P:2:0")
    assert(sent[1].at < ns.AuctionSync.OFFER_WAIT)
    local offer = sent[#sent]
    assert(offer.at > ns.AuctionSync.OFFER_WAIT and offer.line:match("^O:2:%d+:50000:"))
    local cached
    ns.AuctionSync.FingerprintAsync(ns.AH.BestSnapshot(), function(hash) cached = hash end)
    eq(cached, offer.line:match("(%x+)$"), "cached fingerprint needs no timers")
    local peer, _, deliver, advance, requests = client()
    peer.db.settings.ahAutoSync = false
    assert(peer.AuctionSync.RequestNewer())
    deliver(sent[1].line)
    -- Only run the initial wait, before the delayed offer arrives.
    advance(offer.at)
    eq(peer.AuctionSync.State(), "asking")
    deliver(offer.line)
    eq(peer.AuctionSync.State(), "waiting")
    assert(requests[#requests].line:match("^G:2:Alice:"))
    deliver("S:2:" .. NOW .. ":1:deadbeef:Bob", "Bob")
    eq(peer.AuctionSync.State(), "waiting", "manual request stays pinned")
    local first = #sent + 1
    receive(requests[#requests].line:gsub("Alice", "Me"), "Bob")
    flush()
    assert(sent[first].at - offer.at < ns.AuctionSync.TRANSFER_STALL)
    peer.db.settings.ahImport = false
    for i = first, #sent do
        assert(#sent[i].line <= 250)
        deliver(sent[i].line)
    end
    eq(peer.AuctionSync.State(), "importing")
    advance()
    eq(peer.AuctionSync.State(), "updated")
    eq(peer.AH.Store(false).count, 50000)
    eq(peer.AH.Store(false).prices[50000], 50000)
end)
