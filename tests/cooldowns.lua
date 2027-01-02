-- Isolated Forever clients with independently controlled server and uptime clocks.
local test, eq = ...
local NOW, WRAP = 1800000000, 2 ^ 32 / 1000

local function client()
    local state = { now = NOW, uptime = 200, guild = "Test Guild", queue = {}, sent = {}, spells = {} }
    local env = setmetatable({
        time = function() return state.now end,
        GetServerTime = function() return state.now end,
        GetTime = function() return state.uptime end,
        IsInGuild = function() return state.guild ~= nil end,
        GetGuildInfo = function() return state.guild end,
        UnitName = function() return "Tester" end,
        InCombatLockdown = function() return state.combat end,
        issecretvalue = function(value) return value == "secret" end,
        IsPlayerSpell = function(id) return state.spells[id] ~= nil end,
        C_Spell = { GetSpellCooldown = function(id) return state.spells[id] end },
        C_Timer = { After = function(_, fn) state.queue[#state.queue + 1] = fn end },
        C_ChatInfo = { SendAddonMessage = function(prefix, line, channel)
            state.sent[#state.sent + 1] = { prefix = prefix, line = line, channel = channel }
            return 0
        end },
    }, { __index = _G })
    env._G = env
    local ns = {
        db = { guilds = {}, guildCooldowns = {}, settings = {} },
        char = { fullName = "Tester Joel", professions = {} },
    }
    for _, file in ipairs({ "Init", "Scanner", "RecipeCodec", "Sync", "Data", "Catalog",
            "Cooldowns", "CooldownSync", "CooldownData", "BrowserData" }) do
        setfenv(assert(loadfile(file .. ".lua")), env)("Marketplace", ns)
    end
    ns.db.chars = { SELF = ns.char }
    ns.Sync.selfName = ns.char.fullName
    return ns, state, env
end

local function flush(state)
    while #state.queue > 0 do table.remove(state.queue, 1)() end
end

local function receive(ns, line, sender, channel)
    ns.Sync.OnMessage(ns.Sync.PREFIX, line, channel or "GUILD", sender or "Dan-Realm")
end

local function packet(stamp, body)
    return "K:1:" .. stamp .. ":1/1:" .. body
end

local function reports(state)
    local list = {}
    for _, msg in ipairs(state.sent) do
        if msg.line:match("^K:1:%d") then list[#list + 1] = msg.line end
    end
    return list
end

test("Known spells need no window and shared transmutes retain the longest reading", function()
    local ns, state = client()
    local ready = { startTime = 0, duration = 0 }
    state.spells = {
        [17187] = ready, [17559] = { startTime = 100, duration = 1200 },
        [1317279] = { startTime = 180, duration = 300 },
        [11479] = ready, [11480] = ready, [1225469] = ready,
        [18560] = { startTime = WRAP - 100, duration = 900 },
    }
    assert(ns.Cooldowns.Scan(ns.char))
    local timers = ns.char.cooldowns
    eq(timers.transmute.readyAt, NOW + 1100)
    eq(timers.transmute.id, 17187)
    eq(timers.r18560.readyAt, NOW + 600, "wrapped uptime on relog")
    eq(timers.r11479.readyAt, 0)
    eq(timers.r11480.readyAt, 0)
    eq(timers.r1225469.readyAt, 0)
    eq(#ns.Sync.SortedKeys(timers), 5, "one shared, two independent, Mooncloth and study")
    eq(ns.Cooldowns.Scan(ns.char), false, "same timers")
    state.spells = { [17559] = ready }
    ns.Cooldowns.Scan(ns.char, nil, true)
    eq(timers.transmute.id, 17559, "only show a learned transmute")
    eq(timers.transmute.readyAt, NOW + 1100, "zero did not clear the running timer")
    eq(timers.r18560, nil, "verified unlearned")
end)

test("Secret, combat, global and transient zero spell readings never erase a saved timer", function()
    local ns, state, env = client()
    state.spells[18560] = { startTime = 100, duration = 180 }
    state.spells[11479] = { startTime = 199, duration = 1.5 }
    state.combat = true
    eq(ns.Cooldowns.Scan(ns.char), false)
    eq(ns.char.cooldowns, nil)
    state.combat = false
    ns.Cooldowns.Scan(ns.char)
    eq(ns.char.cooldowns.r11479, nil, "short global cooldown")
    for _, value in ipairs({ "secret", { startTime = "secret", duration = 0 },
        { startTime = 300, duration = "secret" }, { startTime = 0, duration = 0 } }) do
        state.spells[18560] = value
        eq(ns.Cooldowns.Scan(ns.char, nil, true), false)
        eq(ns.char.cooldowns.r18560.readyAt, NOW + 80)
    end
    state.now = NOW + 81
    ns.Cooldowns.Scan(ns.char)
    eq(ns.char.cooldowns.r18560.readyAt, 0)
    env.C_Spell = nil
    env.IsPlayerSpell = nil
    eq(ns.Cooldowns.Scan(ns.char, nil, true), false, "missing APIs cannot establish a withdrawal")
end)

test("Only a local learned long cooldown is discovered and retained after expiry", function()
    local ns, state, env = client()
    local reads = {}
    local left = { [555] = 90, [556] = 30, [557] = 3600, [558] = "secret", [17560] = 500 }
    local t = {
        IsTradeSkillReady = function() return true end,
        GetBaseProfessionInfo = function() return { professionID = 171, professionName = "Alchemy" } end,
        GetAllRecipeIDs = function() return { 555, 556, 557, 558, 11480, 17560, 17559 } end,
        GetRecipeInfo = function(id) return { learned = id ~= 557, name = "Spell " .. id } end,
        GetRecipeCooldown = function(id) reads[id] = true return left[id] end,
    }
    env.C_TradeSkillUI = t
    state.spells[17559] = { startTime = 100, duration = 300 }
    local p, meta = ns.Scanner.Collect(t)
    ns.Scanner.Store(ns.char, p, meta, NOW)
    ns.Cooldowns.Scan(ns.char, p)
    local cds = ns.char.cooldowns
    eq(cds.r555.readyAt, NOW + 90)
    eq(cds.r556, nil)
    eq(reads[557], nil)
    eq(cds.r558, nil)
    eq(cds.transmute.id, 17559)
    eq(cds.transmute.readyAt, NOW + 500, "window and spell readings agree on the maximum")
    eq(cds.r11480.readyAt, 0, "known recipe stays listed when ready")
    state.now = NOW + 100
    left[555] = nil
    ns.Cooldowns.Scan(ns.char, p)
    eq(cds.r555.readyAt, 0)
    state.spells[555] = { startTime = 100, duration = 130 }
    ns.Cooldowns.Scan(ns.char)
    eq(cds.r555.readyAt, state.now + 30, "recheck discovered spell without a window")
    state.spells = {}
    ns.char.professions = {}
    ns.Cooldowns.Scan(ns.char, nil, true)
    eq(next(cds), nil, "dropped the profession")
end)

test("Carried items use item cooldowns including legacy fallbacks", function()
    local ns, state, env = client()
    local count, duration = 1, 1200
    env.C_Item = { GetItemCount = function(id) if id == 15846 then return count end return 0 end }
    env.C_Container = { GetItemCooldown = function() return 100, duration end }
    ns.Cooldowns.Scan(ns.char)
    eq(ns.char.cooldowns.i15846.readyAt, NOW + 1100)
    eq(ns.char.cooldowns.i17716, nil)
    duration = "secret"
    eq(ns.Cooldowns.Scan(ns.char), false)
    count = 0
    eq(ns.Cooldowns.Scan(ns.char), false, "bags still empty immediately after login")
    count = 1
    duration = 0
    eq(ns.Cooldowns.Scan(ns.char), false, "login zero")
    count = 0
    ns.Cooldowns.Scan(ns.char, nil, true)
    eq(next(ns.char.cooldowns), nil)
    env.C_Item, env.C_Container = nil, nil
    env.GetItemCount = function(id) if id == 17716 then return 1 end return 0 end
    env.GetItemCooldown = function() return 0, 0 end
    ns.Cooldowns.Scan(ns.char)
    eq(ns.char.cooldowns.i17716.readyAt, 0)
end)

test("Burst events read spells once, skip combat and resume on regen", function()
    local ns, state, env = client()
    local reads = 0
    state.spells[18560] = { startTime = 100, duration = 500 }
    env.C_Spell.GetSpellCooldown = function(id) reads = reads + 1 return state.spells[id] end
    for _ = 1, 10 do ns.Cooldowns.Queue() end
    eq(#state.queue, 1)
    state.combat = true
    flush(state)
    eq(reads, 0)
    state.combat = false
    ns.Cooldowns.Resume()
    flush(state)
    eq(reads, 1)
    eq(ns.char.cooldowns.r18560.readyAt, NOW + 400)
end)

test("A cast discovers one new long cooldown without re-reading every recipe", function()
    local ns, state, env = client()
    ns.char.professions[164] = { recipes = { [555] = 0, [556] = 0, [777] = 0 } }
    local reads = {}
    env.C_TradeSkillUI = {
        IsTradeSkillReady = function() return true end,
        GetBaseProfessionInfo = function() return { professionID = 164 } end,
        GetAllRecipeIDs = function() error("unexpected full scan") end,
        GetRecipeCooldown = function(id)
            reads[id] = true
            return 7200
        end,
    }
    ns.Cooldowns.Cast(555)
    ns.Cooldowns.Cast(888)
    ns.Cooldowns.Cast("secret")
    flush(state)
    eq(ns.char.cooldowns.r555.readyAt, NOW + 7200)
    eq(reads[556], nil)
    eq(reads[888], nil)
    env.C_TradeSkillUI.IsTradeSkillLinked = function() return true end
    state.spells[556] = { startTime = 150, duration = 3600 }
    ns.Cooldowns.Cast(556)
    ns.Cooldowns.Cast(777)
    flush(state)
    eq(ns.char.cooldowns.r556.readyAt, NOW + 3550, "spell remains available after the window changed")
    eq(reads[556], nil, "linked window ignored")
    eq(ns.char.cooldowns.r777, nil)
end)

test("Guild login, coalesced presence and refresh send only the active character", function()
    local ns, state = client()
    ns.db.chars.OTHER = { fullName = "Other Person", guild = state.guild,
        cooldowns = { i17716 = { id = 17716, item = true, readyAt = 0 } } }
    state.spells[18560] = { startTime = 0, duration = 0 }
    ns.Cooldowns.Update()
    eq(#state.sent, 0, "wait for the login hello")
    ns.Sync.EnsureHello()
    flush(state)
    eq(#reports(state), 1)
    eq(reports(state)[1], packet(NOW, "r18560=0"))
    for _, msg in ipairs(state.sent) do
        eq(msg.prefix, "Marketplace")
        eq(msg.channel, "GUILD")
    end
    state.sent = {}
    ns.Cooldowns.Update()
    flush(state)
    eq(#state.sent, 0, "no heartbeat for unchanged timers")
    local hello = "H:2:1234abcd:beef:" .. ns.Sync.Digest({})
    receive(ns, hello, "Dan")
    receive(ns, hello, "Eve")
    flush(state)
    eq(#reports(state), 1, "two simultaneous hellos get one report")
    state.sent = {}
    assert(ns.Sync.RequestLatest())
    flush(state)
    local query = state.sent[2].line
    eq(query, "K:1:?")
    receive(ns, query, "Dan")
    receive(ns, query, "Eve")
    flush(state)
    eq(#reports(state), 1, "answer concurrent refreshes once")
    state.spells = {}
    ns.Cooldowns.Update(nil, true)
    flush(state)
    eq(reports(state)[2], packet(NOW + 3, ""), "empty withdrawal, newer even in the same second")
end)

test("Only direct guild snapshots replace a timer, including withdrawals across realm aliases", function()
    local ns, state = client()
    local line = packet(NOW, "i15846=0")
    receive(ns, line, "Dan-Realm", "WHISPER")
    receive(ns, line, "Tester Joel")
    ns.Sync.OnMessage("MktAH", line, "GUILD", "Dan-Realm")
    eq(next(ns.db.guildCooldowns), nil)
    receive(ns, line)
    local guild = ns.db.guildCooldowns[state.guild]
    local first = guild.Dan
    eq(first.cooldowns.i15846.readyAt, 0)
    eq(first.sender, "Dan-Realm")
    eq(ns.Sync.GuildData()["Dan-Realm"], nil, "no synthetic recipe owner")
    for _, bad in ipairs({
        packet(NOW - 1, ""), packet(NOW, ""), packet(NOW + 301, ""),
        packet(NOW + 1, "i123=0"), packet(NOW + 1, "r18560=99999999999"),
        packet(NOW + 1, "r17559=0,r17187=0"), packet(NOW + 1, "r18560=0,"),
        packet(NOW + 1, "r18560=0:Other"), packet(NOW + 1, "r18560=0,other"),
        packet(NOW + 1, "r0=0"), packet(NOW + 1, "r18560=0," .. ("1"):rep(250)),
        "K:2:" .. (NOW + 1) .. ":1/1:", "K:1:" .. (NOW + 1) .. ":0/1:",
    }) do
        receive(ns, bad, "Dan")
        eq(guild.Dan, first, "rejected " .. bad)
    end
    receive(ns, packet(NOW + 2, ""), "Dan")
    eq(next(guild.Dan.cooldowns), nil)
    receive(ns, line)
    eq(next(guild.Dan.cooldowns), nil, "old suffix cannot resurrect a timer")
end)

test("Multi-part snapshots are atomic, order independent and safe during a recipe transfer", function()
    local ns, state = client()
    local cds = {}
    for id = 1200001, 1200050 do cds["r" .. id] = { id = id, readyAt = NOW + id } end
    local lines = ns.CooldownSync.Encode(cds, NOW)
    assert(#lines > 2)
    receive(ns, packet(NOW - 1, "i15846=0"))
    local guild = ns.db.guildCooldowns[state.guild]
    local original = guild.Dan
    local recipes = { [171] = { name = "Alchemy", recipes = { [17187] = 1 } } }
    local copy = ns.Sync.Encode(recipes)
    receive(ns, copy[1])
    for i = #lines, 2, -1 do
        assert(#lines[i] <= 250)
        receive(ns, lines[i])
        receive(ns, lines[i])
        eq(guild.Dan, original, "incomplete snapshot")
    end
    receive(ns, lines[1])
    eq(#ns.Sync.SortedKeys(guild.Dan.cooldowns), 50)
    for k, cd in pairs(cds) do eq(guild.Dan.cooldowns[k].readyAt, cd.readyAt) end
    for i = 2, #copy do receive(ns, copy[i]) end
    eq(ns.Sync.GuildData()["Dan-Realm"].professions[171].recipes[17187], 1)
    eq(guild.Dan.cooldowns.i15846, nil, "previous complete snapshot was replaced")
    eq(#ns.Sync.SortedKeys(guild.Dan.cooldowns), 50, "recipe copy cannot overwrite cooldowns")
end)

test("Guild switches clear queued reports and incomplete snapshots", function()
    local ns, state = client()
    ns.char.cooldowns = { r18560 = { id = 18560, readyAt = 0 } }
    ns.Sync.EnsureHello()
    receive(ns, "K:1:" .. NOW .. ":1/2:r18560=0")
    receive(ns, "K:1:?")
    state.guild = "Next Guild"
    flush(state)
    eq(#reports(state), 0, "no queued report or response sent to the new guild")
    receive(ns, "K:1:" .. NOW .. ":2/2:i15846=0")
    eq(ns.db.guildCooldowns[state.guild], nil)
    ns.Sync.EnsureHello()
    flush(state)
    eq(#reports(state), 1)
    receive(ns, packet(NOW + 1, "i17716=0"))
    local ctx = ns.BrowserData.GuildContext()
    assert(ctx.guildCooldowns.Dan.cooldowns.i17716)
    state.guild = nil
    ns.Sync.EnsureHello()
    ctx = ns.BrowserData.GuildContext()
    eq(next(ctx.guildCooldowns), nil, "leave discards the old guild view")
end)

test("Guild pins group the same craft across crafters and respect filters and expiry", function()
    local ns, state = client()
    ns.char.cooldowns = { r18560 = { id = 18560, readyAt = NOW + 240 } }
    ns.db.chars.ALT = { guild = state.guild, fullName = "My Alt",
        cooldowns = { r18560 = { id = 18560, readyAt = 0 } } }
    ns.db.chars.UNRELATED = { guild = "Other Guild", fullName = "Other Character",
        cooldowns = { r11479 = { id = 11479, readyAt = 0 } } }
    receive(ns, packet(NOW, "i15846=0,r18560=" .. (NOW + 90)))
    receive(ns, packet(NOW, "r17559=0"), "Eve")
    local ctx = ns.BrowserData.GuildContext()
    ctx.roster = { Dan = { online = true }, Eve = { online = false } }
    ctx.trustRoster = true
    local favorites = { r18560 = true }
    local function list(filter, at)
        return ns.Cooldowns.List(ctx, filter, favorites, at or NOW)
    end
    local model = list({})
    eq(model.total, 5)
    eq(model.ready, 3)
    eq(model.nextChange, NOW + 90)
    eq(model.rows[1].name, "Favorites")
    eq(model.rows[1].count, 3)
    eq(model.rows[2].crafter.name, "My Alt")
    eq(model.rows[3].crafter.name, "Dan")
    eq(model.rows[4].crafter.name, "Tester Joel")
    eq(model.rows[5].name, "Other cooldowns")
    eq(model.rows[6].key, "i15846", "online-ready before offline-ready")
    eq(model.rows[7].key, "transmute")
    eq(list({}, NOW + 90).ready, 4)
    eq(list({ member = "Dan" }).total, 2)
    eq(list({ onlineOnly = true }).total, 3)
    eq(list({ mine = true }).total, 2)
    eq(list({ query = " arcanite " }).total, 1)
    eq(list({ query = "my alt" }).total, 1)
    local collapsed = { Favorites = true }
    eq(#list({ collapsed = collapsed }).rows, 4)
    eq(#list({ collapsed = collapsed, query = " Moon " }).rows, 4, "search reveals folded pins")
    assert(collapsed.Favorites, "stored collapse choice survives the search")
    eq(list({}, NOW + 8 * 86400).total, 2, "old peer reports expire but own characters remain")
end)

test("Only ready alts and cooldown favorites light the notification, once per timer", function()
    local ns, state = client()
    ns.char.cooldowns = { r18560 = { id = 18560, readyAt = 0 } }
    ns.db.chars.ALT = { guild = state.guild, fullName = "My Alt",
        cooldowns = { transmute = { id = 17187, readyAt = NOW + 2 } } }
    receive(ns, packet(NOW, "i15846=0,r11479=" .. (NOW + 4)))
    local ctx = ns.BrowserData.GuildContext()
    local pins = { r11479 = true }
    local function summary(at)
        return ns.Cooldowns.List(ctx, { summaryOnly = true, includeAlts = true }, pins, at)
    end
    local full = ns.Cooldowns.List(ctx, { collapsed = { Favorites = true } }, pins, NOW + 4)
    eq(full.alertCount, 2, "folded sections still alert")
    ns.Cooldowns.Describe = function() error("folded count looked up a recipe or item") end
    local s = summary(NOW)
    eq(s.total, 4)
    eq(s.ready, 2)
    eq(s.alertCount, 0, "ordinary guild and current-character crafts are count only")
    eq(s.nextChange, NOW + 2)
    eq(#s.rows, 0)
    s = summary(NOW + 2)
    eq(s.alertCount, 1)
    eq(s.alerts[1].crafter.name, "My Alt")
    eq(s.nextChange, NOW + 4)
    pins.transmute = true
    eq(summary(NOW + 2).alertCount, 1, "an alt favorite has only one notification")
    s = summary(NOW + 4)
    eq(s.alertCount, full.alertCount)
    eq(s.ready, full.ready)
    eq(summary(NOW + 7 * 86400).alertCount, 1, "expired reports cannot keep an alert lit")
    pins.r18560 = true
    eq(summary(NOW).alertCount, 1, "a favorite on the current character counts")
end)

test("Personal tracker includes local alts across guilds without exposing them to the roster", function()
    local ns, state = client()
    ns.char.realm = "Here"
    ns.db.chars.ALT = { guild = "Other", fullName = "Dan", realm = "There",
        cooldowns = { r18560 = { id = 18560, readyAt = 0 } } }
    ns.db.chars.SOLO = { fullName = "Solo", cooldowns = { i15846 = { id = 15846, item = true, readyAt = 0 } } }
    receive(ns, packet(NOW, "r18560=0"))
    local ctx = ns.BrowserData.GuildContext()
    eq(#ctx.own, 1)
    eq(ns.Cooldowns.List(ctx, {}, {}, NOW).total, 1, "unrelated alts stay out of All professions")
    local all = ns.Cooldowns.List(ctx, { includeAlts = true }, {}, NOW)
    eq(all.total, 3, "the current guild's Dan remains distinct")
    eq(all.alertCount, 2)
    local mine = ns.Cooldowns.List(ctx, { includeAlts = true, mine = true }, {}, NOW)
    eq(mine.total, 2)
    eq(mine.rows[1].crafter.name, "Dan-There")
    state.guild = nil
    local solo = ns.Cooldowns.List(ns.BrowserData.GuildContext(), { includeAlts = true }, {}, NOW)
    eq(solo.total, 2, "leaving the guild retains only the local timers")
    eq(solo.alertCount, 2)
end)

test("A large number of ready favorites keeps the tooltip preview bounded", function()
    local ns = client()
    local ctx = { guildCooldowns = {} }
    for i = 1, 150 do
        ctx.guildCooldowns["Crafter " .. i] = { updated = NOW, cooldowns = { r18560 = { id = 18560, readyAt = 0 } } }
    end
    local model = ns.Cooldowns.List(ctx, { summaryOnly = true }, { r18560 = true }, NOW)
    eq(model.alertCount, 150)
    eq(#model.alerts, 5)
    ctx.own = { { name = "Zoe", cooldowns = { transmute = { id = 17187, readyAt = 0 } } } }
    model = ns.Cooldowns.List(ctx, { summaryOnly = true }, { r18560 = true }, NOW)
    eq(model.alertCount, 151)
    eq(#model.alerts, 5)
    eq(ns.Cooldowns.OwnerText(model.alerts[1].crafter), "Zoe · Alt", "alts get the first tooltip slots")
end)

test("Direct timer reports from namesakes survive partial names and roster changes", function()
    local ns = client()
    local data = { r18560 = { id = 18560, readyAt = 0 } }
    local ctx = {
        own = { { name = "Billy", partial = true, class = "MAGE", key = "Player-1" } },
        roster = { ["Billy Joel"] = { class = "MAGE" }, ["Billy Smith"] = { class = "MAGE" } },
        guildCooldowns = { ["Billy Smith"] = { cooldowns = data }, Gone = { cooldowns = data } },
        trustRoster = true,
    }
    local list = ns.Cooldowns.List(ctx, {}, {}, NOW)
    eq(list.total, 1)
    eq(list.rows[1].crafter.name, "Billy Smith")
    ctx.own[1].name, ctx.own[1].partial, ctx.own[1].cooldowns = "Billy Smith", false, data
    list = ns.Cooldowns.List(ctx, {}, {}, NOW)
    eq(list.total, 1)
    assert(list.rows[1].crafter.mine, "own full identity supersedes a cached report")
end)
