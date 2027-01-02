-- Loads the whole addon against a mocked WoW API and clicks through it, to
-- catch nil errors and typos without the game. Run from the repo root:
--   lua5.1 tests/smoke.lua
date, time = os.date, os.time
unpack = unpack or table.unpack

-- Mock frames: any unknown method is a no-op returning nil.
local Frame = {}
local function newFrame(kind)
    return setmetatable({ scripts = {}, shown = true, text = "", kind = kind }, Frame)
end
local returns = {
    GetWidth = 500, GetHeight = 300, GetVerticalScroll = 0, GetVerticalScrollRange = 100,
    NumLines = 0,
}
Frame.__index = function(_, key)
    if returns[key] ~= nil then
        return function() return returns[key] end
    end
    return rawget(Frame, key) or function() end
end
function Frame:SetFont(font, height) self.font, self.fontHeight = font, height end
function Frame:GetFont()
    return rawget(self, "font") or "Fonts\\FRIZQT__.TTF", rawget(self, "fontHeight") or 0
end
function Frame:SetAutoFocus(enabled) self.autoFocus = enabled end
function Frame:SetSize(width, height) self.layoutWidth, self.layoutHeight = width, height end
function Frame:GetSize() return self.layoutWidth, self.layoutHeight end
function Frame:RegisterForClicks(...) self.clicks = { ... } end
function Frame:StartMoving() self.moving = true end
function Frame:StopMovingOrSizing() self.moving = false end
function Frame:SetHeight(height) self.layoutHeight = height end
function Frame:SetPoint(...) self.lastAnchor = { ... } end
function Frame:SetScript(name, fn) self.scripts[name] = fn end
function Frame:HookScript(name, fn)
    local old = self.scripts[name]
    self.scripts[name] = function(...)
        if old then old(...) end
        fn(...)
    end
end
function Frame:Fire(name, ...) if self.scripts[name] then self.scripts[name](self, ...) end end
function Frame:Show() self.shown = true; self:Fire("OnShow") end
function Frame:Hide()
    if not self.shown then return end
    self.shown = false
    self:Fire("OnHide")
end
function Frame:SetShown(v) if v then self:Show() else self:Hide() end end
function Frame:IsShown() return self.shown end
function Frame:SetTexture(path) self.texture = path end
function Frame:SetChecked(checked) self.checked = checked end
function Frame:GetChecked() return self.checked end
function Frame:SetText(t) self.text = t end
function Frame:GetText() return self.text end
function Frame:GetPoint() return "CENTER", nil, "CENTER", 0, 0 end
function Frame:CreateTexture() return newFrame("Texture") end
function Frame:CreateFontString()
    self.lastText = newFrame("FontString")
    return self.lastText
end
function Frame:RegisterEvent(e) local ev = rawget(self, "events") or {}; rawset(self, "events", ev); ev[e] = true end
function Frame:RegisterUnitEvent(e, unit)
    assert(unit == "player", "only subscribe to the player's casts")
    self:RegisterEvent(e)
end
function Frame:UnregisterEvent(e) local ev = rawget(self, "events"); if ev then ev[e] = nil end end
function Frame:GetItem() return "Wolf Pelt", "|cffffffff|Hitem:750::::::::30:::::|h[Wolf Pelt]|h|r" end
function Frame:AddLine(text) rawset(self, "lastLine", text) end

local allFrames = {}
function CreateFrame(kind, name, parent)
    local f = newFrame(kind)
    rawset(f, "parent", parent)
    allFrames[#allFrames + 1] = f
    if name then _G[name] = f end
    return f
end
UIParent, WorldFrame = newFrame("Frame"), newFrame("Frame")
GameTooltip = newFrame("GameTooltip")
local chat = {}
DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg)
    msg = msg:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t ", "")
    chat[#chat + 1] = msg
    print("[chat] " .. msg)
end }
UISpecialFrames, SlashCmdList = {}, {}
STANDARD_TEXT_FONT = "Fonts\\FRIZQT__.TTF"
tinsert, wipe = table.insert, function(t) for k in pairs(t) do t[k] = nil end return t end
C_AddOns = { IsAddOnLoaded = function() return false end }
C_Timer = { After = function(_, fn) fn() end }
local openedSettingsCat
Settings = {
    RegisterCanvasLayoutCategory = function(panel, name) return { panel = panel, name = name, GetID = function() return 42 end } end,
    RegisterAddOnCategory = function() end,
    OpenToCategory = function(id) openedSettingsCat = id end,
}
C_ChatInfo = { RegisterAddonMessagePrefix = function() return true end, SendAddonMessage = function() return 0 end }
IsInGuild = function() return false end
UnitName = function() return "Tester" end
GetRealmName = function() return "Mirage" end

local ns = {}
for line in io.lines("Marketplace.toc") do
    line = line:gsub("\r$", "") -- release packages ship a Windows manifest
    if line:match("%.lua$") then
        assert(loadfile(line))("Marketplace", ns)
    end
end
local eventFrame
for _, f in ipairs(allFrames) do
    if rawget(f, "events") and f.events.PLAYER_LOGIN then eventFrame = f end
end
local function fire(event, ...) eventFrame.scripts.OnEvent(eventFrame, event, ...) end

UnitClass = function() return "Warrior", "WARRIOR", 1 end
-- A character saved under a blank realm (Forever sometimes reports "" at
-- login) moves to the real realm once it's known.
MarketplaceDB = { chars = { ["Tester-"] = { name = "Tester", realm = "", professions = { [185] = { id = 185, name = "Cooking", skill = 13, maxSkill = 75, scannedAt = 5, recipes = {} } } } } }
local realRealm = GetRealmName
GetRealmName = function() return "" end
fire("ADDON_LOADED", "Marketplace")
fire("PLAYER_LOGIN")
assert(MarketplaceDB.chars["Tester-"], "blank realm: stays under Tester- for now")
GetRealmName = realRealm
fire("PLAYER_ENTERING_WORLD")
assert(not MarketplaceDB.chars["Tester-"], "stray entry removed once the realm is known")
assert(MarketplaceDB.chars["Tester-Mirage"].professions[185], "its scans moved to Tester-Mirage")
assert(MarketplaceDB and MarketplaceDB.chars and MarketplaceDB.guilds, "saved data initialised")

UnitClass = function() return "Warrior", "WARRIOR", 1 end
SlashCmdList.MARKETPLACE("status")

SlashCmdList.MARKETPLACE("")
assert(_G.MarketplaceWindow and _G.MarketplaceWindow.shown, "slash command opens the window")
SlashCmdList.MARKETPLACE("")
assert(not _G.MarketplaceWindow.shown, "slash command toggles the window closed")
SlashCmdList.MARKETPLACE("help")
assert(#chat > 0, "unknown command prints help")

GetBuildInfo = function() return "1.60.1", "69893", "Nov 2026", 16001 end
IsInGuild = function() return true end
local sent = {}
C_ChatInfo = {
    RegisterAddonMessagePrefix = function() return true end,
    SendAddonMessage = function(_, msg, kind) sent[#sent + 1] = kind; return 0 end,
}
JoinTemporaryChannel, LeaveChannelByName = function() end, function() end
GetChannelName = function() return 5 end
SlashCmdList.MARKETPLACE("probe")
assert(sent[1] == "GUILD" and sent[2] == "CHANNEL", "probe sends over guild and channel")

date = os.date
C_TradeSkillUI = {
    GetAllRecipeIDs = function() return { 2665, 3115 } end,
    GetRecipeInfo = function(id) return { recipeID = id, name = "Recipe " .. id, categoryID = 7, learned = true } end,
    GetCategoryInfo = function() return { name = "Weapons" } end,
}
SlashCmdList.MARKETPLACE("probe trade")
assert(MarketplaceDB.probe and MarketplaceDB.probe.recipeCount == 2, "trade probe saves recipes")
assert(MarketplaceDB.probe.recipes[1].category[1].name == "Weapons", "trade probe saves categories")

-- Opening a profession window scans it.
C_TradeSkillUI.IsTradeSkillReady = function() return true end
C_TradeSkillUI.GetBaseProfessionInfo = function()
    return { professionID = 164, professionName = "Blacksmithing", skillLevel = 215, maxSkillLevel = 300 }
end
fire("TRADE_SKILL_SHOW")
local me = MarketplaceDB.chars["Tester-Mirage"]
assert(me and me.professions[164], "profession window gets scanned")
assert(ns.Scanner.Cache[2665].name == "Recipe 2665", "session recipe cache filled")
assert(MarketplaceDB.recipes == nil, "recipe metadata is not saved to SavedVariables")
SlashCmdList.MARKETPLACE("status")
assert(chat[#chat]:find("Blacksmithing 215/300 %(2 recipes%)"), "status lists the scan")

C_Spell = { GetSpellInfo = function(id) return { name = "Spell " .. id } end }
SlashCmdList.MARKETPLACE("probe resolve")
assert(MarketplaceDB.probeResolve and #MarketplaceDB.probeResolve.results > 0, "resolve probe records results")

-- Guild sync between us (Tester) and Dan, who also runs Marketplace.
GetNormalizedRealmName = function() return "Mirage" end
GetGuildInfo = function() return "Test Guild" end
local out = {}
C_ChatInfo.SendAddonMessage = function(prefix, text, channel, target)
    out[#out + 1] = { prefix = prefix, text = text, channel = channel, target = target }
    return 0
end
local function addon(text, channel, sender) fire("CHAT_MSG_ADDON", "Marketplace", text, channel, sender) end

-- Timers run when the test says so (flush), so waits can be raced.
local timers = {}
C_Timer.After = function(_, fn) timers[#timers + 1] = fn end
local function flush()
    while #timers > 0 do
        local fn = table.remove(timers, 1)
        fn()
    end
end
local function sent(pattern)
    for _, m in ipairs(out) do
        if m.text:find(pattern) then return m end
    end
end

ns.Sync.Announce(true)
flush()
assert(#out == 1 and out[1].channel == "GUILD" and out[1].text:find("^H:2:%x+:%x+:" .. ("%x"):rep(64) .. "$"), "login hello with digest")
local hello = out[1].text
-- Forever: messages come from "Tester Joel" though UnitName says "Tester".
-- Our own hello echoes back from the guild and teaches us that name.
MarketplaceDB.guilds["Test Guild"] = { ["Tester Joel"] = { hash = "x", professions = {} } }
addon(hello, "GUILD", "Tester Joel")
assert(ns.Sync.selfName == "Tester Joel", "own name learned from the echo")
assert(MarketplaceDB.guilds["Test Guild"]["Tester Joel"] == nil, "a stored copy of ourselves is dropped")
-- The scan earlier waited for our name; now our copy goes out.
out = {}
flush()
assert(sent("^B:2:%x+:%d+:$"), "our copy, once our name is known")
out = {}
addon("R:2:Tester Joel=" .. ns.Sync.MyHash(), "GUILD", "Tester Joel")
addon("H:2:abcd1234:abcdef:" .. ("0"):rep(64), "WHISPER", "Dan-Mirage")
flush()
assert(#out == 0, "our own messages and whispers are ignored")

-- Dan broadcasts his recipes.
local dan = { [185] = { id = 185, name = "Cooking", skill = 150, maxSkill = 150, recipes = { [18238] = 2489 }, categories = { [2489] = { name = "Fish", parent = 0 } } } }
local danLines, danHash = ns.Sync.Encode(dan, nil, 1000)
for _, line in ipairs(danLines) do addon(line, "GUILD", "Dan-Mirage") end
local stored = MarketplaceDB.guilds["Test Guild"]["Dan-Mirage"]
assert(stored and stored.hash == danHash and stored.stamp == 1000 and stored.professions[185].recipes[18238], "Dan's recipes are stored")
assert(ns.Sync.seen["Dan-Mirage"], "Dan counts as running the addon")
addon("S:2:185=140", "GUILD", "Dan-Mirage")
assert(MarketplaceDB.guilds["Test Guild"]["Dan-Mirage"].professions[185].skill == 140, "skill update")
assert(MarketplaceDB.guilds["Test Guild"]["Dan-Mirage"].hash == danHash, "hash unchanged")
addon("S:2:185=150", "GUILD", "Dan-Mirage")

local myHash = ns.Sync.MyHash()
local function digestOf(state) return ns.Sync.Digest(state) end
local bothKnown = { ["Dan-Mirage"] = { hash = danHash }, ["Tester Joel"] = { hash = myHash } }

-- Dan logs in knowing only himself: we say we're here and list the buckets
-- that differ (the one we're in).
out = {}
addon("H:2:" .. danHash .. ":aaaaaa:" .. digestOf({ ["Dan-Mirage"] = { hash = danHash } }), "GUILD", "Dan-Mirage")
flush()
assert(sent("^A:2:" .. myHash .. "$"), "presence reply")
local myBucket = ns.Sync.BucketOf("Tester Joel")
assert(sent("^L:2:Dan%-Mirage:" .. myBucket .. ":0:.*Tester Joel=" .. myHash .. "=%d+"), "our bucket listed for Dan")

-- noteGuild preserves saved guild when IsInGuild() is true but GetGuildInfo()
-- hasn't populated yet right after login.
me.guild = "Test Guild"
local oldGetGuild = GetGuildInfo
GetGuildInfo = function() return nil end
fire("PLAYER_GUILD_UPDATE")
assert(me.guild == "Test Guild", "saved guild not wiped while GetGuildInfo is nil")
GetGuildInfo = oldGetGuild
fire("PLAYER_GUILD_UPDATE")
assert(me.guild == "Test Guild", "saved guild kept")

-- Simultaneous login hellos coalesce into one presence reply.
out = {}
addon("H:2:" .. danHash .. ":aaaaaa:" .. digestOf(bothKnown), "GUILD", "Dan-Mirage")
addon("H:2:" .. danHash .. ":bbbbbb:" .. digestOf(bothKnown), "GUILD", "Gus-Mirage")
flush()
local presenceCount = 0
for _, m in ipairs(out) do if m.text:find("^A:2:") then presenceCount = presenceCount + 1 end end
assert(presenceCount == 1, "simultaneous hellos coalesce into one A reply, got " .. presenceCount)

-- Up to date: just the presence line.
out = {}
addon("H:2:" .. danHash .. ":aaaaaa:" .. digestOf(bothKnown), "GUILD", "Dan-Mirage")
flush()
assert(#out == 1 and out[1].text:find("^A:2:"), "same digest: nothing but presence")

-- Someone else lists our bucket first: we stay quiet.
out = {}
addon("H:2:" .. danHash .. ":aaaaaa:" .. digestOf({ ["Dan-Mirage"] = { hash = danHash } }), "GUILD", "Dan-Mirage")
addon("L:2:Dan-Mirage:" .. myBucket .. ":0:Tester Joel=" .. myHash .. "=1", "GUILD", "Gus-Mirage")
flush()
assert(not sent("^L:"), "someone else listed it")

-- Dan asks for our copy: one broadcast on GUILD.
out = {}
addon("R:2:Tester Joel=" .. myHash, "GUILD", "Dan-Mirage")
flush()
local decoder, got = ns.Sync.NewDecoder()
for _, m in ipairs(out) do
    assert(m.channel == "GUILD", "copies go to the guild")
    got = decoder.Feed(m.text) or got
end
assert(got and got[164], "Dan gets our Blacksmithing")

-- A list that lacks us: we send ours.
out = {}
addon("L:2:Ivy-Mirage:" .. myBucket .. ":0:", "GUILD", "Gus-Mirage")
flush()
assert(sent("^B:2:" .. myHash .. ":%d+:$"), "missing from a list: we send our copy")

-- Gus lists Eve (offline); we don't have her: ask, and take Gus's copy.
local eve = { [197] = { id = 197, name = "Tailoring", skill = 75, maxSkill = 150, recipes = { [2330] = 0 }, categories = {} } }
local eveLines, eveHash = ns.Sync.Encode(eve, "Eve-Mirage", 50)
local eveBucket = ns.Sync.BucketOf("Eve-Mirage")
out = {}
addon("L:2:Ivy-Mirage:" .. eveBucket .. ":0:Eve-Mirage=" .. eveHash .. "=50", "GUILD", "Gus-Mirage")
flush()
assert(sent("^R:2:Eve%-Mirage=" .. eveHash .. "$"), "ask the guild for Eve's copy")
for _, line in ipairs(eveLines) do addon(line, "GUILD", "Gus-Mirage") end
local eveStored = MarketplaceDB.guilds["Test Guild"]["Eve-Mirage"]
assert(eveStored and eveStored.via == "Gus-Mirage" and eveStored.professions[197].recipes[2330], "Eve's recipes stored via Gus")

-- Someone else asks first: we don't ask too.
out = {}
addon("L:2:Ivy-Mirage:" .. ns.Sync.BucketOf("Kim-Mirage") .. ":0:Kim-Mirage=1234abcd=5", "GUILD", "Gus-Mirage")
addon("R:2:Kim-Mirage=1234abcd", "GUILD", "Lou-Mirage")
flush()
assert(not sent("^R:"), "Lou already asked for Kim")

-- Retry timer doesn't re-request an older hash if a newer copy already arrived.
do
    local neo1 = { [197] = { id = 197, name = "Tailoring", skill = 50, maxSkill = 75, recipes = { [2330] = 0 }, categories = {} } }
    local neo2 = { [197] = { id = 197, name = "Tailoring", skill = 60, maxSkill = 75, recipes = { [2330] = 0, [2385] = 0 }, categories = {} } }
    local _, neo1Hash = ns.Sync.Encode(neo1, "Neo-Mirage", 10)
    local neo2Lines, neo2Hash = ns.Sync.Encode(neo2, "Neo-Mirage", 20)
    out = {}
    addon("L:2:Ivy-Mirage:" .. ns.Sync.BucketOf("Neo-Mirage") .. ":0:Neo-Mirage=" .. neo1Hash .. "=10", "GUILD", "Gus-Mirage")
    table.remove(timers, 1)() -- flushAsks runs and queues the retry timer
    for _, line in ipairs(neo2Lines) do addon(line, "GUILD", "Gus-Mirage") end
    out = {}
    flush() -- retry timer fires
    assert(not sent("^R:.*Neo%-Mirage=" .. neo1Hash), "newer copy arrived: don't retry obsolete hash")
    MarketplaceDB.guilds["Test Guild"]["Neo-Mirage"] = nil
end

-- Older relayed copies are ignored; an old copy of us makes us send ours.
local oldEve = { [197] = { id = 197, name = "Tailoring", skill = 1, maxSkill = 75, recipes = { [2329] = 0 }, categories = {} } }
for _, line in ipairs((ns.Sync.Encode(oldEve, "Eve-Mirage", 10))) do addon(line, "GUILD", "Fenna-Mirage") end
assert(MarketplaceDB.guilds["Test Guild"]["Eve-Mirage"].hash == eveHash, "older copy ignored")
out = {}
for _, line in ipairs((ns.Sync.Encode(oldEve, "Tester Joel", 10))) do addon(line, "GUILD", "Fenna-Mirage") end
flush()
assert(not MarketplaceDB.guilds["Test Guild"]["Tester Joel"], "no relayed copy of ourselves")
assert(sent("^B:2:" .. myHash .. ":%d+:$"), "a stale copy of us going round: we send ours")
for _, line in ipairs((ns.Sync.Encode(oldEve, "Mo-Mirage", time() + 3 * 86400))) do addon(line, "GUILD", "Fenna-Mirage") end
assert(not MarketplaceDB.guilds["Test Guild"]["Mo-Mirage"], "copies stamped in the future are ignored")

-- A list lacking Eve: we'd relay her, but Kim starts first, so we don't.
out = {}
addon("L:2:Hana-Mirage:" .. eveBucket .. ":0:", "GUILD", "Gus-Mirage")
addon(eveLines[1], "GUILD", "Kim-Mirage")
flush()
assert(not sent("Eve%-Mirage"), "Kim's sending Eve: we drop ours")
-- Nobody else does: we relay her.
out = {}
addon("L:2:Hana-Mirage:" .. eveBucket .. ":0:", "GUILD", "Gus-Mirage")
flush()
local relayDecoder, relayed, relayOwner = ns.Sync.NewDecoder()
for _, m in ipairs(out) do
    local p, _, o = relayDecoder.Feed(m.text)
    if p then relayed, relayOwner = p, o end
end
assert(relayed and relayed[197] and relayOwner == "Eve-Mirage", "we relay Eve's recipes")
out = {}
addon("R:2:Eve-Mirage=" .. eveHash, "GUILD", "Hana-Mirage")
flush()
assert(sent("^B:2:" .. eveHash .. ":50:Eve%-Mirage$"), "asked for Eve: we relay her")

-- A copy already queued (but not started) is dropped when someone else
-- starts the same one first.
local throttle = true
local realSend = C_ChatInfo.SendAddonMessage
C_ChatInfo.SendAddonMessage = function(prefix, text, channel, target)
    if throttle then return 3 end
    return realSend(prefix, text, channel, target)
end
out = {}
addon("L:2:Hana-Mirage:" .. eveBucket .. ":0:", "GUILD", "Gus-Mirage")
table.remove(timers, 1)() -- our wait runs out: Eve's copy is queued, throttled
addon(eveLines[1], "GUILD", "Kim-Mirage")
throttle = false
flush()
assert(not sent("Eve%-Mirage"), "queued copy dropped when Kim started first")
C_ChatInfo.SendAddonMessage = realSend

-- Someone with nothing left to share: an empty copy replaces theirs.
local pia = { [197] = { id = 197, name = "Tailoring", skill = 5, maxSkill = 75, recipes = { [2387] = 0 }, categories = {} } }
for _, line in ipairs((ns.Sync.Encode(pia, nil, 100))) do addon(line, "GUILD", "Pia-Mirage") end
assert(next(MarketplaceDB.guilds["Test Guild"]["Pia-Mirage"].professions), "Pia's recipes")
for _, line in ipairs((ns.Sync.Encode({}, nil, 200))) do addon(line, "GUILD", "Pia-Mirage") end
assert(not next(MarketplaceDB.guilds["Test Guild"]["Pia-Mirage"].professions), "Pia dropped her profession")
flush()

-- A new scan: one broadcast; nothing again until it changes.
out = {}
ns.Sync.Announce()
flush()
assert(#out == 0, "unchanged since our last copy: nothing sent")
me.professions[164].recipes[9999] = 7
ns.Sync.Announce()
ns.Sync.Announce()
flush()
local copies = 0
for _, m in ipairs(out) do if m.text:find("^B:") then copies = copies + 1 end end
assert(copies == 1, "changed recipes: one copy to the guild")
me.professions[164].recipes[9999] = nil
myHash = ns.Sync.MyHash()
ns.Sync.Announce() -- the recipe went again: a copy
flush()
-- Levelling alone: a one-line skill update, not a copy.
out = {}
me.professions[164].skill = 216
ns.Sync.Announce()
flush()
assert(#out == 1 and out[1].text == "S:2:164=216", "skill update: " .. tostring(out[1] and out[1].text))
out = {}
ns.Sync.Announce()
flush()
assert(#out == 0, "no repeat when nothing moved")

-- Periodic check: Dan's digest matched ours a moment ago, so none is due;
-- 20 minutes later one is, until someone's digest matches again.
out = {}
ns.Sync.Check()
assert(#out == 0, "a digest matched ours recently: no check")
local realTime = time
time = function() return realTime() + 1200 end
ns.Sync.Check({ ticker = true }) -- NewTicker passes ticker object: must still wait!
assert(#out == 0, "ticker arg doesn't bypass the random check delay")
flush() -- after a random wait
assert(sent("^D:2:%x+$"), "periodic digest check")
out = {}
local full = { ["Dan-Mirage"] = { hash = danHash }, ["Tester Joel"] = { hash = myHash }, ["Eve-Mirage"] = { hash = eveHash }, ["Pia-Mirage"] = { hash = ns.Sync.Hash({}) } }
addon("D:2:" .. digestOf(full), "GUILD", "Dan-Mirage")
flush()
ns.Sync.Check()
flush()
assert(#out == 0, "someone's digest matched ours: no check needed")
time = realTime

-- Refresh button: our digest goes out; nobody lists anything, so we're up
-- to date. Straight after, another refresh isn't sent.
out = {}
assert(ns.Sync.RefreshState() == nil, "no refresh yet")
assert(ns.Sync.RequestLatest(), "refresh starts")
assert(sent("^D:2:%x+$") and ns.Sync.RefreshState() == "checking", "refresh posts our digest")
flush()
assert(ns.Sync.RefreshState() == "current", "silence: up to date, got " .. tostring(ns.Sync.RefreshState()))
assert(ns.Sync.RefreshCooldown() > 0, "cooldown active right after refresh")
local again, why = ns.Sync.RequestLatest()
assert(not again and why == "wait", "no second refresh straight away")
-- Later: Gus lists a newer copy of Zed for us. We ask for it, and only it.
time = function() return realTime() + 60 end
assert(ns.Sync.RefreshCooldown() == 0, "cooldown expired after gap")
out = {}
assert(ns.Sync.RequestLatest(), "refresh again after the gap")
local zed = { [197] = { id = 197, name = "Tailoring", skill = 9, maxSkill = 75, recipes = { [2385] = 0 }, categories = {} } }
local zedLines, zedHash = ns.Sync.Encode(zed, "Zed-Mirage", 77)
addon("L:2:Tester Joel:" .. ns.Sync.BucketOf("Zed-Mirage") .. ":0:Zed-Mirage=" .. zedHash .. "=77,Eve-Mirage=" .. eveHash .. "=50", "GUILD", "Gus-Mirage")
local phase, got, total = ns.Sync.RefreshState()
assert(phase == "updating" and got == 0 and total == 1, "one copy to come (Eve's we have): " .. tostring(phase) .. " " .. tostring(total))
for _, line in ipairs(zedLines) do addon(line, "GUILD", "Gus-Mirage") end
flush()
assert(not sent("^R:.*Eve"), "Eve's copy isn't asked for again")
phase, got, total = ns.Sync.RefreshState()
assert(phase == "updated" and got == 1 and total == 1, "refresh done: " .. tostring(phase))
assert(MarketplaceDB.guilds["Test Guild"]["Zed-Mirage"].hash == zedHash, "Zed stored")
MarketplaceDB.guilds["Test Guild"]["Zed-Mirage"] = nil
time = realTime

-- Right after login the roster only lists who's online. Eve (offline)
-- isn't on it yet, but that doesn't mean she left: she's still relayed.
-- Once the roster has kept its size for a minute it's believed.
local oldNum, oldInfo = GetNumGuildMembers, GetGuildRosterInfo
local rows = { "Tester Joel", "Gus-Mirage" }
GetNumGuildMembers = function() return #rows end
GetGuildRosterInfo = function(i) return rows[i], nil, nil, nil, nil, nil, nil, nil, true end
out = {}
addon("L:2:Hana-Mirage:" .. eveBucket .. ":0:", "GUILD", "Gus-Mirage")
flush()
assert(sent("^B:2:" .. eveHash .. ":50:Eve%-Mirage$"), "roster still filling in: Eve is relayed")
time = function() return realTime() + 61 end
out = {}
addon("L:2:Hana-Mirage:" .. eveBucket .. ":0:", "GUILD", "Gus-Mirage")
flush()
assert(not sent("Eve%-Mirage"), "settled roster without Eve: she left, no relay")
GetNumGuildMembers = function() return #rows + 3 end -- the game says there are more than it lists
out = {}
addon("L:2:Hana-Mirage:" .. eveBucket .. ":0:", "GUILD", "Gus-Mirage")
flush()
assert(sent("^B:2:" .. eveHash .. ":50:Eve%-Mirage$"), "rows missing from the roster: nobody counts as left")
GetNumGuildMembers, GetGuildRosterInfo = oldNum, oldInfo
time = realTime
C_Timer.After = function(_, fn) fn() end

SlashCmdList.MARKETPLACE("guild")
assert(chat[#chat - 1]:find("Dan%-Mirage: Cooking 150 %(1%) · addon running"), "/mkt guild lists Dan")
assert(chat[#chat]:find("Eve%-Mirage: Tailoring 75 %(1%) · not seen this session · via Gus%-Mirage"), "and Eve, relayed by Gus")
SlashCmdList.MARKETPLACE("debug")
assert(MarketplaceDB.settings.debug, "debug on")
addon("H:2:" .. danHash .. ":aaaaaa:" .. digestOf(full), "GUILD", "Dan-Mirage")
local shown
for i = #chat - 3, #chat do if chat[i] and chat[i]:find("hello from Dan%-Mirage") then shown = true end end
assert(shown, "debug shows sync activity")
SlashCmdList.MARKETPLACE("debug")

out = {}
addon(hello, "GUILD", "Tester Joel")
assert(#out == 0, "our own guild echo is ignored")

-- The browser window with us and Dan in the guild.
GetNumGuildMembers = function() return 3 end
GetGuildRosterInfo = function(i)
    if i == 1 then return "Dan-Mirage", "", 0, 60, "Paladin", "", "", "", true, 0, "PALADIN" end
    if i == 3 then return "Eve-Mirage", "", 0, 40, "Mage", "", "", "", false, 0, "MAGE" end
    return "Tester Joel-Mirage", "", 0, 60, "Warrior", "", "", "", true, 0, "WARRIOR"
end
C_GuildInfo = { GuildRoster = function() end }
RAID_CLASS_COLORS = { PALADIN = { r = 0.96, g = 0.55, b = 0.73 }, WARRIOR = { r = 0.78, g = 0.61, b = 0.43 } }
C_Item = {
    GetItemNameByID = function(id) return "Item " .. id end,
    GetItemIconByID = function() return 134400 end,
    GetItemQualityByID = function() return 3 end,
    GetItemCount = function() return 1 end,
}
C_TradeSkillUI.GetRecipeLink = function(id) return "|cffffd000|Henchant:" .. id .. "|h[Recipe]|h|r" end
C_TradeSkillUI.GetTradeSkillTexture = function() return 136241 end
local told, inserted
ChatFrame_SendTell = function(name) told = name end
ChatEdit_GetActiveWindow = function() return { Insert = function(_, text) inserted = text end } end
ns.Scanner.Cache[18238] = { name = "Spotted Yellowtail", item = 13927, reagents = { { 13754, 1 } } }

CLASS_ICON_TCOORDS = { PALADIN = { 0.5, 0.75, 0.5, 0.75 }, WARRIOR = { 0, 0.25, 0, 0.25 } }
local win = _G.MarketplaceWindow
SlashCmdList.MARKETPLACE("")
assert(win.shown, "window opens")
do
    local function checkFooter(tab, button)
        local corner, x, y = unpack(button.lastAnchor)
        assert(button.layoutWidth >= 76 and button.layoutHeight >= 22, "Refresh has room around the label")
        assert(corner == "BOTTOMRIGHT" and x == -14, "Refresh aligns with the content edge")
        assert(y >= 6 and button.layoutHeight + 2 * y == ns.W.REFRESH_FOOTER_HEIGHT, "Refresh is centered vertically")
        local side, relative, edge, gap, dy = unpack(tab.syncText.lastAnchor)
        assert(side == "RIGHT" and relative == button and edge == "LEFT" and gap <= -12 and dy == 0,
            "The status leaves space to the left of Refresh")
    end
    checkFooter(win, win.refresh)
    checkFooter(win.ah, win.ah.syncButton)
    checkFooter(win.guild, win.guild.refresh)
    assert(win.layoutWidth == 760 and win.layoutHeight == 680, "The browser footprint stays fixed")
    local tracker = win.cooldowns
    assert(tracker.header.shown and tracker.list.shown and tracker.empty.shown)
    local icon = ns.CooldownIcon.Button()
    assert(tracker.summary.text == "0/0 ready" and not MarketplaceCooldownWindow, "no automatic pop-out")
    assert(icon.shown and icon.parent == UIParent and icon.layoutWidth == 32 and icon.layoutHeight == 32)
    assert(icon.count.text == "" and not icon.badge.shown, "the icon alone appears at login")
    assert(icon.icon.texture == ns.ICON, "the cooldown launcher uses the Marketplace beaver")
    ns.CooldownPanel.SetIconEnabled(false)
    assert(not icon.shown and not MarketplaceDB.settings.cooldownIcon)
    ns.CooldownPanel.SetIconEnabled(true)
    assert(icon.shown and not MarketplaceCooldownWindow, "re-enable without building the list")
    local right = win.list.lastAnchor[2]
    assert(right < -tracker.list.layoutWidth, "recipe list leaves room for guild cooldowns")
    tracker.toggle:Fire("OnClick")
    assert(not tracker.list.shown and win.list.lastAnchor[2] == -14, "hide restores full recipe width")
    tracker.toggle:Fire("OnClick")
    assert(tracker.list.shown and win.list.lastAnchor[2] == right)
end
local function visibleRows()
    local list = {}
    for _, row in ipairs(win.rows) do
        if row.shown and row.item then list[#list + 1] = row.item end
    end
    return list
end
local rows = visibleRows()
assert(#rows >= 4, "headers and recipes listed")
assert(rows[1].header and rows[1].label == "Blacksmithing", "All groups by profession, alphabetical")
local tabsShown = 0
for _, tab in ipairs(win.tabs) do if tab.shown then tabsShown = tabsShown + 1 end end
assert(tabsShown == 10, "tabs: All plus the 9 crafting professions (got " .. tabsShown .. ")")
for _, tab in ipairs(win.tabs) do if tab.title == "Alchemy" then tab.scripts.OnClick(tab) end end
assert(not win.cooldowns.header.shown and not win.cooldowns.list.shown, "profession tabs retain the wide recipe list")
assert(win.headTitle.text == "Alchemy" and win.barText.text:find("^0 of %d+ patterns unlocked$"), "header: " .. win.barText.text)
-- Nobody has Alchemy: its whole catalog sits under a collapsed group.
rows = visibleRows()
assert(#rows == 1 and rows[1].header and rows[1].label == "Not in your guild" and rows[1].collapsed and rows[1].count > 100,
    "recipes nobody has, collapsed")
C_Map = { GetAreaInfo = function(area) return "Zone " .. area end }
UnitFactionGroup = function() return "Alliance" end
win.rows[1].scripts.OnClick(win.rows[1])
rows = visibleRows()
assert(not rows[1].collapsed and rows[2].total == 0 and rows[2].skill <= rows[3].skill, "expanded, lowest skill first")
assert(win.rows[1].count.text == "", "group headers don't clutter the skill column")
assert(win.rows[2].count.text == tostring(rows[2].skill), "bare skill number under Skill column")
win.rows[2].scripts.OnClick(win.rows[2])
assert(win.nobody.shown, "nobody knows it")
assert(win.sourceText.text ~= "", "where to learn it")
assert(win.sourceSkill.text == "Skill " .. rows[2].skill, "required skill")
win.rows[1].scripts.OnClick(win.rows[1]) -- collapse it again

-- Cooking tab: Dan's Spotted Yellowtail under its category.
for _, tab in ipairs(win.tabs) do if tab.title == "Cooking" then tab.scripts.OnClick(tab) end end
rows = visibleRows()
assert(rows[1].header and rows[1].label == "Fish", "Cooking groups by category")
assert(rows[2].name == "Spotted Yellowtail", "Dan's recipe listed")
assert(win.selName.text:find("Spotted Yellowtail"), "first recipe selected and shown")
assert(win.reagents[1].shown and win.reagents[1].count.text == "1/1", "reagent with have/need")
assert(win.crafters[1].name.text:find("^Dan") and win.crafters[1].name.text:find("%(150%)"), "Dan listed with his Cooking level: " .. win.crafters[1].name.text)
assert(not win.nobody.shown, "has crafters")
assert(win.crafters[1].class.shown, "class icon next to Dan")
assert(win.sourceText.text:find("VendorGossipIcon") and win.sourceText.text:find("Sold in Zone 440"), "sold in Tanaris: " .. win.sourceText.text)
win.crafters[1].whisper.scripts.OnClick(win.crafters[1].whisper)
assert(told == "Dan" and inserted:find("Henchant:18238"), "whisper opens a tell with the recipe link")
-- Newer clients: the chat functions live in ChatFrameUtil, and the game may
-- have no link for a recipe of a profession we don't have.
do
    local oldTell, oldActive, oldLink = ChatFrame_SendTell, ChatEdit_GetActiveWindow, C_TradeSkillUI.GetRecipeLink
    ChatFrame_SendTell, ChatEdit_GetActiveWindow, C_TradeSkillUI.GetRecipeLink = nil, nil, function() return nil end
    told, inserted = nil, nil
    local oldAfter = C_Timer.After
    local box = { setText = 1, GetAttribute = function(_, k) return k == "chatType" and "WHISPER" or nil end, Insert = function(_, text) inserted = text end }
    ChatFrameUtil = {
        SendTell = function(name) told = name end,
        GetActiveWindow = function() return box end,
    }
    -- The game fills the edit box in a frame later: nothing goes in before.
    local waits = {}
    C_Timer.After = function(_, fn) waits[#waits + 1] = fn end
    win.crafters[1].whisper.scripts.OnClick(win.crafters[1].whisper)
    table.remove(waits, 1)()
    assert(inserted == nil and #waits == 1, "waits while the game still has to set the text")
    box.setText = 0
    table.remove(waits, 1)()
    assert(told == "Dan" and inserted and inserted:find("Henchant:18238|h[Cooking: Spotted Yellowtail]", 1, true),
        "whisper through ChatFrameUtil with a built link: " .. tostring(inserted))
    -- If the active chat box switched away from WHISPER, don't paste into guild chat.
    inserted = nil
    box.GetAttribute = function(_, k) return k == "chatType" and "GUILD" or nil end
    win.crafters[1].whisper.scripts.OnClick(win.crafters[1].whisper)
    table.remove(waits, 1)()
    assert(inserted == nil, "doesn't insert whisper text into guild chat")
    C_Timer.After = oldAfter
    ChatFrameUtil = nil
    ChatFrame_SendTell, ChatEdit_GetActiveWindow, C_TradeSkillUI.GetRecipeLink = oldTell, oldActive, oldLink
end

-- Auctionator: reagent prices, mats total, sell price, shopping list.
local lists = {}
Auctionator = { API = { v1 = {
    GetVendorPriceByItemID = function(_, id) return id == 13939 and 16000 or nil end,
    GetAuctionPriceByItemID = function(_, id) return id == 13754 and 2500 or (id == 13927 and 40000 or (id == 13939 and 90000 or nil)) end,
    GetAuctionAgeByItemID = function() return 2 end,
    ConvertToSearchString = function(_, term) return '"' .. term.searchString .. '";;;;;;;;;;;;;;;' .. (term.quantity or "") end,
    CreateShoppingList = function(_, name, strings) lists[name] = strings end,
} } }
C_Item.GetItemCount = function() return 0 end
win.crafters[1].whisper.scripts.OnClick(win.crafters[1].whisper) -- any redraw
for _, tab in ipairs(win.tabs) do if tab.title == "Cooking" then tab.scripts.OnClick(tab) end end
-- Money shows with coin icons; spell them as letters for the asserts.
local function plain(text) return (tostring(text):gsub("|TInterface\\MoneyFrame\\UI%-(%a)%a+Icon:[^|]*|t", function(c) return c:lower() end)) end
assert(win.reagents[1].price.shown and plain(win.reagents[1].price.text) == "25s", "reagent price: " .. tostring(win.reagents[1].price.text))
assert(plain(win.stats.mats.value.text) == "25s", "mats tile: " .. tostring(win.stats.mats.value.text))
assert(plain(win.stats.short.value.text):find("25s"), "short tile: " .. tostring(win.stats.short.value.text))
assert(plain(win.stats.sells.value.text) == "4g" and win.stats.sells.label.text == "Sells for · 2d ago", "sells tile")
assert(win.stats.sells.tipText:find("Profit over the mats: 3g 75s") or plain(win.stats.sells.tipText):find("Profit over the mats: 3g 75s"), "profit in tooltip: " .. plain(win.stats.sells.tipText))
assert(plain(win.sourceText.text):find("Pattern on the auction house: 9g"), "pattern uses AH price, not vendor price: " .. plain(win.sourceText.text))
assert(win.shop.shown, "shopping list button when something's missing")
win.shop.scripts.OnClick(win.shop)
assert(lists["Marketplace: Spotted Yellowtail"] and lists["Marketplace: Spotted Yellowtail"][1]:find('^"Item 13754"'), "shopping list created")
C_Item.GetItemCount = function() return 1 end

-- Collapse the header, then search across everything.
win.rows[1].scripts.OnClick(win.rows[1])
rows = visibleRows()
assert(#rows == 2 and rows[1].collapsed and rows[2].label == "Not in your guild", "header collapses")
win.rows[1].scripts.OnClick(win.rows[1])
for _, tab in ipairs(win.tabs) do if tab.title == "All professions" then tab.scripts.OnClick(tab) end end
win.search:SetText("yellowtail")
win.search.scripts.OnTextChanged(win.search)
rows = visibleRows()
assert(#rows == 2 and rows[2].name == "Spotted Yellowtail", "search narrows the list")
assert(win.search.clear.shown, "search clear button shown while query is non-empty")
-- Empty search hides detail and source panes (no stale "Where to learn it").
win.search:SetText("zzzz_no_such_recipe")
win.search.scripts.OnTextChanged(win.search)
assert(not win.detail.shown and not win.right.shown and not win.source.shown, "empty search hides detail and source")
win.search.clear.scripts.OnClick(win.search.clear)
win.search.scripts.OnTextChanged(win.search)
assert(not win.search.clear.shown and win.detail.shown, "clear button resets search")
assert(win.footer.text:find("Data from 3 of 3 guild members"), "footer coverage includes own character: " .. tostring(win.footer.text))

-- Favourites: right-click a recipe, it moves under "Favorites" at the top.
for _, tab in ipairs(win.tabs) do if tab.title == "Cooking" then tab.scripts.OnClick(tab) end end
rows = visibleRows()
win.rows[2].scripts.OnClick(win.rows[2], "RightButton")
assert(MarketplaceDB.favorites[18238], "favourite saved")
rows = visibleRows()
assert(rows[1].header and rows[1].label == "Favorites" and rows[2].name == "Spotted Yellowtail", "favourites listed first")
win.favorite.scripts.OnClick(win.favorite)
assert(not MarketplaceDB.favorites[18238], "star in the details removes it again")
assert(visibleRows()[1].label == "Fish", "back in its category")

-- Member filter: pick Dan from the dropdown, then clear it again.
win.member.scripts.OnClick(win.member)
assert(win.memberMenu.shown and win.memberMenu.rows[1].label.text == "All members", "member menu")
local danRow
for _, row in ipairs(win.memberMenu.rows) do if row.shown and row.label.text:find("^Dan") then danRow = row end end
assert(danRow and danRow.label.text == "Dan" and danRow.skill.text == "150/150",
    "Dan in the menu with clean name and skill instead of recipe count: " .. tostring(danRow and danRow.label.text) .. " / " .. tostring(danRow and danRow.skill and danRow.skill.text))
assert(danRow.class.shown and not win.memberMenu.rows[1].class.shown, "class icons in the member menu, none for All members")
danRow.scripts.OnClick(danRow)
assert(not win.memberMenu.shown and win.member.text.text == "Dan", "filtered to Dan")
assert(win.barText.text:find("^Dan knows 1 of %d+ patterns$"), "header: " .. win.barText.text)
for _, item in ipairs(visibleRows()) do
    assert(item.header or item.recipe.id == 18238, "only Dan's patterns")
end
win.member.scripts.OnClick(win.member)
win.memberMenu.rows[1].scripts.OnClick(win.memberMenu.rows[1])
assert(win.member.text.text == "All members", "filter cleared")
-- Clicking a crafter's name in the details filters to them too.
win.crafters[1].pick.scripts.OnClick(win.crafters[1].pick)
assert(win.member.text.text == "Dan", "crafter name filters")
win.member.scripts.OnClick(win.member)
win.memberMenu.rows[1].scripts.OnClick(win.memberMenu.rows[1])

-- Sort dropdown: sort by skill high-to-low, crafters, then back to name.
assert(win.sort and win.sort.text.text == "Sort: Name", "default sort button label")
win.sort.scripts.OnClick(win.sort)
assert(win.sortMenu.shown and not win.memberMenu.shown, "sort menu opens")
local function pickSort(key)
    win.sort.scripts.OnClick(win.sort)
    for _, row in ipairs(win.sortMenu.rows) do
        if row.key == key then
            row.scripts.OnClick(row)
            return
        end
    end
    error("missing sort option: " .. key)
end
win.sortMenu:Hide()
pickSort("skill_desc")
assert(not win.sortMenu.shown and win.sort.text.text == "Sort: Skill high-low", "sort label updates")
assert(MarketplaceDB.settings.sort == "skill_desc", "sort choice saved")
assert(win.rows[2].count.text == tostring(visibleRows()[2].skill), "skill number shown on known rows")
-- Expanding Alchemy (unlearned) under skill_desc lists highest skill first.
for _, tab in ipairs(win.tabs) do if tab.title == "Alchemy" then tab.scripts.OnClick(tab) end end
win.rows[1].scripts.OnClick(win.rows[1])
rows = visibleRows()
assert(rows[2].skill >= rows[3].skill, "unlearned recipes respect skill_desc")
win.rows[1].scripts.OnClick(win.rows[1])
for _, tab in ipairs(win.tabs) do if tab.title == "Cooking" then tab.scripts.OnClick(tab) end end
pickSort("crafters")
local cookSkill = visibleRows()[2].skill
assert(win.sort.text.text == "Sort: Crafters" and win.rows[2].count.text == "1 crafter · " .. cookSkill, "crafters sort shows count and skill")
-- Clicking column headers toggles Skill sort and resets to Recipe (Name).
win.colSkill.scripts.OnClick(win.colSkill)
assert(win.sort.text.text == "Sort: Skill low-high", "Skill column header sorts low-high")
win.colSkill.scripts.OnClick(win.colSkill)
assert(win.sort.text.text == "Sort: Skill high-low", "clicking Skill header again toggles high-low")
win.colRecipe.scripts.OnClick(win.colRecipe)
assert(win.sort.text.text == "Sort: Name" and win.rows[2].count.text == tostring(cookSkill), "Recipe header sorts by name and keeps skill number")

-- Track recipe, through the profession API.
local tracked = {}
C_TradeSkillUI.IsRecipeTracked = function(id) return tracked[id] or false end
C_TradeSkillUI.SetRecipeTracked = function(id, on) tracked[id] = on end
for _, tab in ipairs(win.tabs) do if tab.title == "Cooking" then tab.scripts.OnClick(tab) end end
assert(win.track.shown, "track recipe checkbox")
win.track.scripts.OnClick(win.track)
assert(tracked[18238] == true, "tracked Spotted Yellowtail")
win.track.scripts.OnClick(win.track)
assert(tracked[18238] == false, "untracked")

-- Modified clicks: the crafted item (shift links, ctrl previews), its
-- reagents, and the recipe pattern.
local clicked, dressed = {}, {}
local modifier = "CHATLINK"
IsModifiedClick = function(kind) return kind == modifier end
C_Item.GetItemInfo = function(id) return "Item " .. id, "|cffffffff|Hitem:" .. id .. "::::::::|h[Item " .. id .. "]|h|r" end
ChatEdit_InsertLink = function(link) clicked[#clicked + 1] = link return true end
DressUpItemLink = function(link) dressed[#dressed + 1] = link end
win.selTile.scripts.OnMouseUp(win.selTile)
win.reagents[1].scripts.OnMouseUp(win.reagents[1])
win.source.scripts.OnMouseUp(win.source)
assert(clicked[1]:find("|Hitem:13927:") and clicked[2]:find("|Hitem:13754:") and clicked[3]:find("|Hitem:13939:"),
    "item, reagent and pattern linked: " .. table.concat(clicked, " "))
modifier = "DRESSUP"
win.selTile.scripts.OnMouseUp(win.selTile)
assert(dressed[1] and dressed[1]:find("|Hitem:13927:"), "ctrl-click previews the item")
-- Not loaded yet: the link goes in once the item has loaded, never as "item:123".
modifier = "CHATLINK"
C_Item.GetItemInfo = function() return nil end
local waiting
Item = { CreateFromItemID = function(_, id)
    return { ContinueOnItemLoad = function(_, fn) waiting = fn end,
             GetItemLink = function() return "|cffffffff|Hitem:" .. id .. "::::::::|h[Item " .. id .. "]|h|r" end }
end }
clicked = {}
win.selTile.scripts.OnMouseUp(win.selTile)
assert(#clicked == 0 and waiting, "waits for the item")
waiting()
assert(clicked[1] and clicked[1]:find("|Hitem:13927:"), "then links the real item")
Item, IsModifiedClick = nil, nil

-- Pattern tooltips: the Spotted Yellowtail recipe item says Dan knows it.
local tipLines = {}
local tip = { AddLine = function(_, text) tipLines[#tipLines + 1] = text end, Show = function() end }
ns.AddPatternLines(tip, 13939)
local tipText = table.concat(tipLines, "\n")
assert(tipText:find("Known by: .*Dan.*%(150%)"), "pattern tooltip: " .. tipText)
tipLines = {}
ns.AddPatternLines(tip, 13927) -- a fish nobody in the guild can cook
assert(#tipLines == 0, "nothing on items nobody can craft")
-- Crafted items: Dan cooks Spotted Yellowtail; offline crafters are grey.
tipLines = {}
ns.AddPatternLines(tip, 6887)
tipText = table.concat(tipLines, "\n")
assert(tipText:find("Crafted by: .*Dan.*%(150%)") and not tipText:find("Known by"), "crafted item tooltip: " .. tipText)
-- Eve (offline) knows Tailoring recipe 2330 (creates item 2587, Gray Woolen Shirt? check RecipeDB).
local eveCraft = ns.RecipeDB[197] and ns.RecipeDB[197][2330] and ns.RecipeDB[197][2330].c
if eveCraft then
    tipLines = {}
    ns.AddPatternLines(tip, eveCraft)
    local eveTip = table.concat(tipLines, "\n")
    local mutedHex = ns.Theme.Hex(ns.Theme.muted)
    assert(eveTip:find(mutedHex .. "Eve|r", 1, true), "offline crafter rendered grey: " .. eveTip)
end
-- /mkt tooltips toggles tooltip lines off and back on.
SlashCmdList.MARKETPLACE("tooltips")
assert(MarketplaceDB.settings.tooltips == false, "tooltips disabled")
tipLines = {}
ns.AddPatternLines(tip, 6887)
assert(#tipLines == 0, "no tooltip lines when disabled")
SlashCmdList.MARKETPLACE("tooltips")
assert(MarketplaceDB.settings.tooltips == true, "tooltips re-enabled")

-- Switching guilds mid-session clears old Sync.seen state.
GetGuildInfo = function() return "Other Guild" end
ns.Sync.EnsureHello()
assert(next(ns.Sync.seen) == nil, "guild switch resets Sync.seen")
GetGuildInfo = function() return "Test Guild" end

-- Same first name on WoW Forever: characters are keyed by UnitGUID("player"),
-- so two alts sharing a first name ("Allonsj Alpha" and "Allonsj Beta") never
-- share one saved entry or broadcast each other's skills/recipes.
do
    local oldUnitName, oldUnitGUID, oldUnitClass = UnitName, UnitGUID, UnitClass
    local oldGetProfs, oldGetProfInfo = GetProfessions, GetProfessionInfo
    local oldTrade = C_TradeSkillUI
    local oldAfter = C_Timer.After
    local oldNum, oldInfo = GetNumGuildMembers, GetGuildRosterInfo

    UnitName = function() return "Allonsj" end
    UnitClass = function() return "Paladin", "PALADIN", 2 end
    GetProfessions = function() return 1 end
    GetProfessionInfo = function() return "Blacksmithing", 0, 215, 300, 0, 0, 164 end
    C_TradeSkillUI = {
        GetRecipeInfo = function(id)
            return { recipeID = id, name = "R" .. id, categoryID = 7, learned = id == 2665 }
        end,
        GetCategoryInfo = function() return { name = "Weapons", parentCategoryID = 0 } end,
    }
    MarketplaceDB.chars["Allonsj-Mirage"] = {
        name = "Allonsj", realm = "Mirage", class = "PALADIN", fullName = "Allonsj Alpha",
        guild = "Test Guild", shareStamp = 500,
        professions = {
            [164] = {
                id = 164, name = "Blacksmithing", skill = 215, maxSkill = 300, scannedAt = 500,
                recipes = { [2665] = 7, [99999] = 7 },
                categories = { [7] = { name = "Weapons", parent = 0 } },
            },
        },
    }

    -- Log in as Allonsj Beta (different GUID, same first name, 0 professions).
    UnitGUID = function() return "Player-1-BETA" end
    UnitClass = function() return "Mage", "MAGE", 8 end
    GetProfessions = function() return nil end
    GetNumGuildMembers = function() return 2 end
    GetGuildRosterInfo = function(i)
        if i == 1 then return "Allonsj Alpha-Mirage", "", 0, 60, "Paladin", "", "", "", false, 0, "PALADIN", 0, 0, false, false, 0, "Player-1-ALPHA" end
        return "Allonsj Beta-Mirage", "", 0, 10, "Mage", "", "", "", true, 0, "MAGE", 0, 0, false, false, 0, "Player-1-BETA"
    end
    ns.Sync.selfName = nil
    ns.Sync.helloGuild = nil
    C_Timer.After = function(_, fn) fn() end
    fire("PLAYER_LOGIN")
    local beta = MarketplaceDB.chars["Player-1-BETA"]
    assert(beta and beta.rosterName == "Allonsj Beta", "Beta learns full roster name via GUID")
    assert(next(beta.professions) == nil, "Beta does NOT inherit Alpha's professions from legacy Allonsj-Mirage")
    assert(MarketplaceDB.chars["Allonsj-Mirage"], "legacy entry for Alpha left intact when Beta logs in")

    -- If the guild still holds a stale/poisoned copy of Allonsj Beta, Beta
    -- reconciles by sending an empty copy with a higher stamp to clear it.
    ns.Sync.LearnSelf("Allonsj Beta")
    out = {}
    local betaBucket = ns.Sync.BucketOf("Allonsj Beta")
    local staleStamp = time() + 50
    addon("L:2:Allonsj Beta:" .. betaBucket .. ":0:Allonsj Beta=deadbeef=" .. staleStamp, "GUILD", "Dan-Mirage")
    assert(sent("^B:2:" .. ns.Sync.Hash({}) .. ":" .. (staleStamp + 1) .. ":$"), "Beta clears poisoned guild copy with empty broadcast")

    -- Boundary check: a prefix-matching name ("Al") must not steal "Allonsj"'s hello echo.
    UnitName = function() return "Al" end
    ns.Sync.selfName = nil
    addon("H:2:deadbeef:" .. ns.Sync.code .. ":" .. ("0"):rep(64), "GUILD", "Allonsj Beta")
    assert(ns.Sync.selfName == nil, "hello echo requires word/realm boundary after first name")
    UnitName = function() return "Allonsj" end

    local legacy = MarketplaceDB.chars["Allonsj-Mirage"]
    MarketplaceDB.chars["Allonsj-"] = {
        name = "Allonsj", realm = "", class = "PALADIN",
        professions = legacy.professions,
    }
    MarketplaceDB.chars["Allonsj-Elsewhere"] = {
        name = "Allonsj", realm = "Elsewhere", class = "PALADIN",
        fullName = "Allonsj Alpha-Elsewhere", shareStamp = 99999,
        professions = legacy.professions,
    }

    -- Now log in as Allonsj Alpha (GUID Player-1-ALPHA, PALADIN, Blacksmithing 215):
    -- migrates legacy Allonsj-Mirage safely, dropping unlearned recipes.
    UnitGUID = function() return "Player-1-ALPHA" end
    UnitClass = function() return "Paladin", "PALADIN", 2 end
    ns.Sync.selfName = nil
    ns.Sync.helloGuild = nil
    fire("PLAYER_LOGIN")
    local alpha = MarketplaceDB.chars["Player-1-ALPHA"]
    assert(MarketplaceDB.chars["Allonsj-Mirage"] == legacy, "empty spellbook defers migration")
    GetProfessions = function() return 1 end
    local recipeInfo = C_TradeSkillUI.GetRecipeInfo
    C_TradeSkillUI.GetRecipeInfo = function() return nil end
    fire("GUILD_ROSTER_UPDATE")
    assert(MarketplaceDB.chars["Allonsj-Mirage"] == legacy, "unresolved recipes defer migration")
    assert(not next(alpha.professions), "unknown recipes are not inherited")
    C_TradeSkillUI.GetRecipeInfo = recipeInfo
    fire("GUILD_ROSTER_UPDATE")
    assert(MarketplaceDB.chars["Allonsj-Elsewhere"], "same full name on another realm stays separate")
    assert(MarketplaceDB.chars["Allonsj-"], "partial name with conflicting recipes stays separate")
    MarketplaceDB.chars["Allonsj-"] = nil
    MarketplaceDB.chars["Allonsj-Elsewhere"] = nil
    assert(alpha and alpha.professions[164], "Alpha migrates its verified Blacksmithing profession")
    assert(alpha.professions[164].recipes[2665] == 7, "learned recipe kept")
    assert(alpha.professions[164].recipes[99999] == nil, "unlearned recipe dropped during legacy migration")
    assert(MarketplaceDB.chars["Allonsj-Mirage"] == nil, "legacy Allonsj-Mirage cleaned up after migration")
    assert(MarketplaceDB.chars["Player-1-BETA"] and next(MarketplaceDB.chars["Player-1-BETA"].professions) == nil,
        "Beta remains completely separate from Alpha")

    local reads = 0
    GetProfessions = function()
        reads = reads + 1
        if reads > 1 then return 1 end
    end
    fire("SKILL_LINES_CHANGED")
    assert(alpha.professions[164], "a transient empty spellbook is retried")
    GetProfessions = function() return nil end
    fire("SKILL_LINES_CHANGED")
    assert(not next(alpha.professions), "a second empty read withdraws the last profession")

    MarketplaceDB.chars["Player-1-ALPHA"] = nil
    MarketplaceDB.chars["Player-1-BETA"] = nil
    UnitName, UnitGUID, UnitClass = oldUnitName, oldUnitGUID, oldUnitClass
    GetProfessions, GetProfessionInfo = oldGetProfs, oldGetProfInfo
    C_TradeSkillUI = oldTrade
    C_Timer.After = oldAfter
    GetNumGuildMembers, GetGuildRosterInfo = oldNum, oldInfo
    ns.char = MarketplaceDB.chars["Tester-Mirage"]
    ns.Sync.selfName = "Tester Joel"
end

-- The Guild & Communities window (loaded on demand) gets a Marketplace tab.
CommunitiesFrame = CreateFrame("Frame", "CommunitiesFrame")
CommunitiesFrame.GuildInfoTab = CreateFrame("CheckButton")
local guildTabFrame
for _, f in ipairs(allFrames) do
    if rawget(f, "events") and f.events.ADDON_LOADED and f ~= eventFrame then
        guildTabFrame = f
        f.scripts.OnEvent(f, "ADDON_LOADED", "Blizzard_Communities")
    end
end
assert(ns.guildTab and ns.guildTab.shown, "guild window tab")
assert(guildTabFrame and not guildTabFrame.events.ADDON_LOADED, "GuildTab unregisters ADDON_LOADED once created")
win:Hide()
ns.guildTab.scripts.OnClick(ns.guildTab)
assert(win.shown, "the tab opens Marketplace")

-- Auction House tab & guild-wide Auctionator scan sync.
do
    local day0 = 1577826000
    local todayDay = math.floor((time() - day0) / 86400)
    local ahDB = {
        ["2592"] = { m = 1500, l = { [tostring(todayDay - 2)] = 1500 }, h = { [tostring(todayDay - 2)] = 1500 } },
        ["6887"] = { m = 4000, l = { [tostring(todayDay - 2)] = 4000, [todayDay - 1] = 3900 }, h = { [tostring(todayDay - 2)] = 4000, [todayDay - 1] = 3900 } },
    }
    Auctionator = {
        Constants = { SCAN_DAY_0 = day0 },
        API = { v1 = {
            GetAuctionPriceByItemID = function(_, id) return ahDB[tostring(id)] and ahDB[tostring(id)].m end,
            GetVendorPriceByItemID = function(_, id) return id == 2592 and 100 or nil end,
            GetAuctionAgeByItemID = function() return 2 end,
            ConvertToSearchString = function(_, q) return '"' .. q.searchString .. '"' end,
            CreateShoppingList = function() end,
        } },
        Database = {
            db = ahDB,
            SetPrice = function(self, key, price)
                self.db[key] = { m = price, l = { [tostring(todayDay)] = price }, h = { [tostring(todayDay)] = price } }
            end,
            ProcessScan = function() end,
        },
    }
    -- Opening the Auction House repairs any legacy numeric day keys in Auctionator's DB.
    eventFrame.scripts.OnEvent(eventFrame, "AUCTION_HOUSE_SHOW")
    assert(ahDB["6887"].h[todayDay - 1] == nil and ahDB["6887"].h[tostring(todayDay - 1)] == 3900,
        "AUCTION_HOUSE_SHOW repairs numeric Auctionator history day keys")
    GetItemInfoInstant = function(id)
        if id == 6887 then return id, "Consumable", "Food", "", 133899, 0, 5 end
        return id, "Trade Goods", "Cloth", "", 132911, 7, 5
    end
    GetItemClassInfo = function(cid) return cid == 0 and "Consumable" or "Trade Goods" end
    C_Item = {
        GetItemNameByID = function(id) return ({ [2592] = "Wool Cloth", [6887] = "Spotted Yellowtail", [7068] = "Elemental Fire" })[id] end,
        GetItemQualityByID = function() return 1 end,
        GetItemInfoInstant = GetItemInfoInstant,
        GetItemClassInfo = GetItemClassInfo,
    }

    -- Probe inspects Auctionator internals cleanly.
    SlashCmdList.MARKETPLACE("probe ah")
    assert(MarketplaceDB.probeAH and MarketplaceDB.probeAH.parsedCount == 2, "probe ah reads Auctionator DB")

    -- Clicking the Auction House side tab switches views.
    win:Show()
    assert(win.ahTab and win.ah, "Auction House side tab and panel exist")
    win.ahTab.scripts.OnClick(win.ahTab)
    assert(win.ah.shown and not win.browse.shown, "AH tab shows Auction House view and hides Professions view")
    assert(win.ah.rows[1].shown and win.ah.rows[1].entry.id == 6887, "highest price item sorted first")

    -- /mkt ah opens straight to the Auction House tab.
    win:Hide()
    SlashCmdList.MARKETPLACE("ah")
    assert(win.shown and win.ah.shown, "/mkt ah opens Auction House tab")

    -- Jumping to a craftable item's recipe switches back to Professions view.
    win.ah.rows[1].scripts.OnClick(win.ah.rows[1])
    assert(win.ah.viewRecipe.shown, "craftable item shows View Recipe button")
    win.ah.viewRecipe.scripts.OnClick(win.ah.viewRecipe)
    assert(win.browse.shown and not win.ah.shown, "View Recipe switches back to Professions view")

    -- Switch back to AH tab and ask the guild for a newer Auctionator scan.
    win.ahTab.scripts.OnClick(win.ahTab)
    out = {}
    timers = {}
    C_Timer.After = function(_, fn) timers[#timers + 1] = fn end
    local function ahSent(pattern)
        for _, m in ipairs(out) do
            if m.prefix == "MktAH" and m.text:find(pattern) then return m.text end
        end
    end

    win.ah.syncButton.scripts.OnClick(win.ah.syncButton)
    assert(ahSent("^Q:2:"), "Check Guild broadcasts AH query over MktAH")

    -- Dan offers a newer scan (from right now) with 3 items; Tester requests it.
    local newerStamp = time()
    local danPrices = { [2592] = 2200, [6887] = 5500, [7068] = 65000 }
    local danLines, danHash, danCount = ns.AuctionSync.Encode(danPrices, newerStamp, "Dan")
    fire("CHAT_MSG_ADDON", "MktAH", string.format("O:2:%d:%d:%s", newerStamp, danCount, danHash), "GUILD", "Dan-Mirage")
    -- Stop before the transfer timeout. A full drain also fires the timer
    -- intended for a missing response, turning this into a passive import.
    while #timers > 0 and not ahSent("^G:2:") do
        table.remove(timers, 1)()
    end
    assert(ahSent("^G:2:Dan%-Mirage:" .. newerStamp .. ":" .. danHash), "Tester requests newer scan from Dan")

    -- Dan streams S / D / E over GUILD -> Tester imports into MarketplaceDB AND Auctionator.
    for _, line in ipairs(danLines) do
        fire("CHAT_MSG_ADDON", "MktAH", line, "GUILD", "Dan-Mirage")
    end
    flush()
    assert(MarketplaceDB.ah["Mirage"] and MarketplaceDB.ah["Mirage"].prices[7068] == 65000, "guild scan saved to MarketplaceDB")
    assert(ahDB["7068"] and ahDB["7068"].m == 65000, "guild scan merged into Auctionator DB")
    assert(ahDB["2592"].m == 2200, "existing Auctionator item updated to newer guild price")
    assert(win.ah.rows[1].entry.id == 7068, "AH browser refreshed with the new highest-priced item")
    assert(win.ah.syncText.text == "Updated 3 prices from Dan", "sync status reports imported count and sender cleanly: " .. tostring(win.ah.syncText.text))
    assert(win.ah.syncButton.text.text == "Refresh", "AH bottom-right button is labeled Refresh")
    assert(not win.ah.footer.text:lower():find("auctionator"), "AH footer avoids redundant Auctionator wording: " .. tostring(win.ah.footer.text))
    assert(win.ah.headSummary.text:find("Updated just now by Dan"), "AH header shows fresh scan age: " .. tostring(win.ah.headSummary.text))

    -- Relative "Updated ..." time text updates both on periodic OnUpdate ticks and on Refresh/reopen.
    local origNow = ns.Now
    ns.Now = function() return newerStamp + 180 end
    win.ah:Fire("OnUpdate", 20)
    assert(win.ah.headSummary.text:find("Updated 3m ago by Dan"), "OnUpdate advances relative scan age: " .. tostring(win.ah.headSummary.text))
    ns.Now = function() return newerStamp + 7200 end
    win:Hide()
    win:Show()
    assert(win.ah.headSummary.text:find("Updated 2h ago by Dan"), "reopening window refreshes relative scan age: " .. tostring(win.ah.headSummary.text))

    -- Local Auctionator scan hook (late-attached) updates scan timestamp and header text.
    hooksecurefunc = function(tbl, name, fn)
        local orig = tbl[name]
        tbl[name] = function(...) orig(...); fn(...) end
    end
    local scanListener
    Auctionator.FullScan = { Events = { ScanComplete = "FULL_SCAN_COMPLETE" } }
    Auctionator.EventBus = { Register = function(_, listener) scanListener = listener end }
    assert(ns.AH.HookScans(), "late HookScans attaches once Auctionator is available")
    local scanItems = {}
    for i = 1, 20 do scanItems[tostring(9000 + i)] = { { price = 1000 } } end
    timers = {}
    Auctionator.Database:ProcessScan(scanItems)
    scanListener:ReceiveEvent("FULL_SCAN_COMPLETE")
    flush()
    assert(win.ah.headSummary.text:find("Updated just now by Tester"), "local scan updates header timestamp and scanner: " .. tostring(win.ah.headSummary.text))
    ns.Now = origNow
    -- Clear localScannedAt so subsequent guild-sync assertions see Dan's snapshot as newest.
    MarketplaceDB.ah["Mirage"].localScannedAt = nil
    MarketplaceDB.ah["Mirage"].localBy = nil
    ns.AH.MarkDirty()
    ns.Window.Refresh()
    flush()

    -- Reverse direction: Eve asks for newer AH data -> Tester offers and streams it on request.
    out = {}
    timers = {}
    fire("CHAT_MSG_ADDON", "MktAH", "Q:2:100", "GUILD", "Eve-Mirage")
    flush()
    assert(ahSent("^O:2:" .. newerStamp .. ":3:" .. danHash), "Tester offers its newer scan to Eve")
    out = {}
    fire("CHAT_MSG_ADDON", "MktAH", string.format("G:2:%s:%d:%s", ns.Sync.selfName, newerStamp, danHash), "GUILD", "Eve-Mirage")
    flush()
    assert(ahSent("^S:2:" .. newerStamp .. ":3:" .. danHash), "Tester streams start line")
    assert(ahSent("^D:2:" .. danHash .. ":1:"), "Tester streams packed data chunk")
    assert(ahSent("^E:2:" .. danHash .. ":1$"), "Tester streams end line")

    -- Lazy item-name loading via ITEM_DATA_LOAD_RESULT updates rows in O(1) and caches names.
    ahDB["g:12640:60"] = { m = 90000, l = { [todayDay] = 90000 }, h = { [todayDay] = 90000 } }
    ns.AH.MarkDirty()
    local loadedHelm = false
    local requestedIDs = {}
    C_Item.RequestLoadItemDataByID = function(id) requestedIDs[id] = true end
    local origName = C_Item.GetItemNameByID
    C_Item.GetItemNameByID = function(id)
        if id == 12640 then return loadedHelm and "Lionheart Helm" or nil end
        return origName(id)
    end
    timers = {}
    win.ahTab.scripts.OnClick(win.ahTab)
    assert(win.ah.rows[1].entry.id == 12640, "gear-key item appears in AH list")
    assert(win.ah.rows[1].name.text:find("Item #12640"), "uncached item starts as Item # placeholder")
    assert(requestedIDs[12640], "background loader requested uncached item")
    loadedHelm = true
    fire("ITEM_DATA_LOAD_RESULT", 12640, true)
    flush()
    assert(win.ah.rows[1].name.text:find("Lionheart Helm"), "ITEM_DATA_LOAD_RESULT resolves placeholder to item name")
    assert(MarketplaceDB.itemNames[12640] == "1:Lionheart Helm", "resolved item name cached for future logins")

    -- Unrelated refreshes (e.g. GUILD_ROSTER_UPDATE) skip full DB rebuild when version is unchanged.
    local readCount = 0
    local origRead = ns.AH.ReadDatabase
    ns.AH.ReadDatabase = function() readCount = readCount + 1; return origRead() end
    ns.Window.Refresh()
    assert(readCount == 0, "AH tab skips full DB rebuild when snapshot version hasn't changed")
    ns.AH.ReadDatabase = origRead

    -- Time-sliced build handles >400 items across frames without dropping entries,
    -- and closing the window mid-build still lets it finish cleanly.
    for i = 1, 500 do
        ahDB[tostring(50000 + i)] = { m = 1000 + i, l = { [todayDay] = 1000 + i }, h = { [todayDay] = 1000 + i } }
    end
    ns.AH.MarkDirty()
    timers = {}
    ns.Window.Refresh()
    assert(win.ah.headSummary.text:find("Indexing "), "large DB builds incrementally across frames")
    win.close.scripts.OnClick(win.close)
    assert(not win.shown, "close button hides the window even while indexing")
    flush()
    win:Show()
    assert(win.ah.headSummary.text:find("504 items"), "time-sliced build completes even after closing window: " .. tostring(win.ah.headSummary.text))

    -- Passive background sync works for Auctionator users while the window is closed:
    -- an unsolicited offer (>5 min newer) triggers auto-pull and imports in the background.
    win:Hide()
    ns.AuctionSync.Reset()
    out = {}
    timers = {}
    local bgStamp = time() + 600
    local bgPrices = { [2592] = 3333, [7068] = 77777 }
    local bgLines, bgHash, bgCount = ns.AuctionSync.Encode(bgPrices, bgStamp, "Dan")
    fire("CHAT_MSG_ADDON", "MktAH", string.format("O:2:%d:%d:%s", bgStamp, bgCount, bgHash), "GUILD", "Dan-Mirage")
    while #timers > 0 and not ahSent("^G:2:") do
        table.remove(timers, 1)()
    end
    assert(ahSent("^G:2:Dan%-Mirage:" .. bgStamp .. ":" .. bgHash), "passive Auctionator user auto-pulls newer unsolicited offer while window is closed")
    for _, line in ipairs(bgLines) do
        fire("CHAT_MSG_ADDON", "MktAH", line, "GUILD", "Dan-Mirage")
    end
    flush()
    assert(not win.shown, "passive background sync does not pop the window open")
    assert(MarketplaceDB.ah["Mirage"].prices[7068] == 77777, "passive background sync saves newer prices")

    -- Incoming MktAH Q and passive S never read Auctionator DB synchronously in CHAT_MSG_ADDON,
    -- and are ignored completely while in combat.
    ns.AuctionSync.Reset()
    ns.AH.MarkDirty()
    out = {}
    timers = {}
    local origInCombat = InCombatLockdown
    InCombatLockdown = function() return true end
    fire("CHAT_MSG_ADDON", "MktAH", "Q:2:100", "GUILD", "Eve-Mirage")
    fire("CHAT_MSG_ADDON", "MktAH", string.format("S:2:%d:2:%s:Dan", bgStamp + 100, bgHash), "GUILD", "Dan-Mirage")
    assert(not ns.AH.HasCachedSnapshot() and #timers == 0, "combat MktAH Q/S do zero DB work")
    InCombatLockdown = function() return false end
    fire("CHAT_MSG_ADDON", "MktAH", string.format("S:2:%d:2:%s:Dan", ns.AH.KnownStamp() - 10, bgHash), "GUILD", "Dan-Mirage")
    assert(not ns.AH.HasCachedSnapshot(), "passive S checks KnownStamp in O(1) without reading DB")
    InCombatLockdown = origInCombat

    -- Blizzard Settings panel registered at login and /mkt settings opens it.
    assert(ns.SettingsPanel.Frame() ~= nil, "Settings panel builds canvas frame")
    assert(ns.SettingsPanel.CategoryID() == 42, "Settings panel registers with Blizzard Settings")
    SlashCmdList.MARKETPLACE("settings")
    assert(openedSettingsCat == 42, "/mkt settings opens Blizzard Settings category")

    MarketplaceDB.settings.ahTab = false
    win:Show()
    assert(not win.ahTab.shown and win.browse.shown, "disabling ahTab hides AH tab and switches back to Professions")
    assert(win.guildTab.shown, "Guild & Settings side tab stays visible when AH tab is hidden")
    MarketplaceDB.settings.ahTab = true
    ns.Window.Refresh()
    assert(win.ahTab.shown, "re-enabling ahTab shows AH tab again")

    -- Guild & Settings tab (button under AH): shows active Marketplace users,
    -- online/missing filters, click-to-browse crafter, and in-window settings.
    assert(win.guildTab and win.guild, "Guild & Settings tab built under AH")
    win.guildTab.scripts.OnClick(win.guildTab)
    assert(win.guild.shown and not win.browse.shown and not win.ah.shown, "clicking Guild & Settings tab switches view")
    do
        local function control(label)
            for _, f in ipairs(allFrames) do
                if rawget(f, "lastText") and f.lastText.text == label then return f end
            end
            error("missing " .. label)
        end
        local native = control("Keep Cooldown Icon")
        local guild = control("Keep cooldown icon")
        assert(native:GetChecked() and ns.CooldownIcon.Visible())
        native:SetChecked(false)
        native:Fire("OnClick")
        assert(not ns.CooldownIcon.Visible() and not MarketplaceDB.settings.cooldownIcon)
        guild:Fire("OnClick")
        assert(native:GetChecked() and ns.CooldownIcon.Visible(), "icon settings stay in sync")
        local lock = control("Lock Cooldown Icon")
        local guildLock = control("Lock cooldown icon")
        local icon = ns.CooldownIcon.Button()
        assert(not lock:GetChecked() and not ns.CooldownMover.IsLocked())
        guildLock:Fire("OnClick")
        assert(lock:GetChecked() and MarketplaceDB.settings.cooldownIconLocked)
        icon:Fire("OnClick", "RightButton")
        assert(not lock:GetChecked() and not MarketplaceCooldownWindow, "right-click syncs without expanding")
        lock:SetChecked(true)
        lock:Fire("OnClick")
        assert(ns.CooldownMover.IsLocked(), "the native setting updates the live icon")
        guildLock:Fire("OnClick")
        assert(not lock:GetChecked() and not ns.CooldownMover.IsLocked())
    end
    assert(win.guild.headSummary.text:find("online with Marketplace"), "Guild header summary: " .. tostring(win.guild.headSummary.text))
    assert(win.guild.headTitle.text ~= "" and win.guild.footer.text:find("^%d+ members?$"),
        "Guild header names the guild and footer only counts members: " .. tostring(win.guild.footer.text))
    local foundDan
    for _, row in ipairs(win.guild.rows) do
        if row.shown and row.name.text == "Dan" then foundDan = row end
    end
    local cooking = foundDan and foundDan.slots[3]
    assert(cooking and cooking.icon.shown and cooking.skill.text == "150" and not foundDan.slots[1].icon.shown,
        "Dan listed with a Cooking 150 icon column and empty primary columns")
    -- Hovering a roster row builds its tooltip cleanly without errors.
    foundDan.scripts.OnEnter(foundDan)
    foundDan.scripts.OnLeave(foundDan)
    -- Search filter and online/missing toggles in Guild panel.
    win.guild.search:SetText("cook")
    win.guild.search.scripts.OnTextChanged(win.guild.search)
    assert(win.guild.rows[1].shown, "Guild panel search matches profession name")
    win.guild.search:SetText("")
    win.guild.search.scripts.OnTextChanged(win.guild.search)
    win.guild.missingToggle.scripts.OnClick(win.guild.missingToggle)
    win.guild.onlineToggle.scripts.OnClick(win.guild.onlineToggle)
    assert(win.guild.rows[1].shown, "filtered online roster still shows active members")
    win.guild.onlineToggle.scripts.OnClick(win.guild.onlineToggle)
    win.guild.missingToggle.scripts.OnClick(win.guild.missingToggle)
    -- Actions and Refresh button inside Guild panel run cleanly.
    win.guild.refresh.scripts.OnClick(win.guild.refresh)
    win.guild.resetPosBtn.scripts.OnClick(win.guild.resetPosBtn)
    win.guild.clearNamesBtn.scripts.OnClick(win.guild.clearNamesBtn)
    -- Clicking a crafter jumps back to Professions filtered to them.
    foundDan.scripts.OnClick(foundDan)
    assert(win.browse.shown and not win.guild.shown and win.member.text.text == "Dan",
        "clicking a crafter in Guild panel jumps to their recipes")
    -- Reset member filter back to All members.
    win.member.scripts.OnClick(win.member)
    win.memberMenu.rows[1].scripts.OnClick(win.memberMenu.rows[1])

    -- Auction House item favorites: pin via row star, right-click, or detail star.
    win.ahTab:Fire("OnClick")
    flush()
    assert(win.ah.shown and win.ah.rows[1].shown and win.ah.rows[2].shown, "AH tab lists items for favorite test")
    local firstID = win.ah.rows[1].entry.id
    local secondID = win.ah.rows[2].entry.id
    assert(firstID ~= secondID, "at least two distinct AH items present")
    assert(not win.ah.rows[1].favSep.shown, "no pinned separator before favoriting")

    -- Click the second row's star button -> pins it to row 1 with separator below it.
    win.ah.rows[2].starBtn:Fire("OnClick")
    assert(MarketplaceDB.ahFavorites[secondID] == true, "clicking row star persists item in ahFavorites")
    assert(win.ah.rows[1].entry.id == secondID, "favorited AH item is pinned to the top")
    assert(win.ah.rows[1].star.shown, "favorited row shows star icon")
    assert(win.ah.rows[1].favSep.shown, "separator divides pinned favorites from the rest of the list")

    -- Select pinned item and unfavorite via the detail panel's star button.
    win.ah.rows[1]:Fire("OnClick", "LeftButton")
    win.ah.favorite:Fire("OnEnter"); win.ah.favorite:Fire("OnLeave")
    win.ah.favorite:Fire("OnClick")
    assert(not MarketplaceDB.ahFavorites[secondID], "detail star removes item from ahFavorites")
    assert(win.ah.rows[1].entry.id == firstID, "unfavorited item returns to its normal sorted position")

    -- Right-clicking a row also toggles favorite.
    win.ah.rows[2]:Fire("OnClick", "RightButton")
    assert(MarketplaceDB.ahFavorites[secondID] == true, "right-clicking AH row pins item")
    assert(win.ah.rows[1].entry.id == secondID, "right-clicked item pins to top")
    win.ah.rows[1]:Fire("OnClick", "RightButton")
    assert(not MarketplaceDB.ahFavorites[secondID], "right-clicking pinned row unpins item")

    MarketplaceDB.settings.guildTab = false
    ns.GuildTab.Update()
    flush()
    assert(not ns.guildTab.shown, "disabling guildTab hides Guild window tab")
    MarketplaceDB.settings.guildTab = true
    ns.GuildTab.Update()
    flush()
    assert(ns.guildTab.shown, "re-enabling guildTab restores Guild window tab")

    local standaloneDrop = ns.W.DropdownButton(UIParent, "Pick", 120, function() end)
    assert(standaloneDrop.arrow.texture == ns.W.ICON_PATH .. "expand.tga", "Standalone dropdown icon")

    -- EllesmereUI Skinning API integration: registering, live looks updates, and
    -- delegating widgets to the facade S.
    local skinCalls = {}
    local looksCb
    local accentR, accentG, accentB = 0.86, 0.65, 0.50
    local mockSkin = {
        apiVersion = 4,
        Shell = function(f, opts) skinCalls.Shell = (skinCalls.Shell or 0) + 1; assert(opts and opts.bottomBar == ns.W.FOOTER_BAR_HEIGHT) end,
        Panel = function(f, opts) skinCalls.Panel = (skinCalls.Panel or 0) + 1 end,
        Button = function(b, keep) skinCalls.Button = (skinCalls.Button or 0) + 1; if keep then skinCalls.ButtonKeep = keep end end,
        Dropdown = function(d) skinCalls.Dropdown = (skinCalls.Dropdown or 0) + 1 end,
        EditBox = function(e) skinCalls.EditBox = (skinCalls.EditBox or 0) + 1 end,
        CloseButton = function(c) skinCalls.CloseButton = (skinCalls.CloseButton or 0) + 1 end,
        GetAccentColor = function() return accentR, accentG, accentB end,
        GetPanelColor = function() return 0.08, 0.08, 0.08, 0.92 end,
        GetFont = function() return "Fonts\\CUSTOM.TTF", "OUTLINE" end,
        OnLooksChanged = function(fn) looksCb = fn end,
    }
    _G.EllesmereUI = {
        RegisterSkin = function(name, fn)
            assert(name == "Marketplace", "registers skin under addon folder name")
            fn(mockSkin)
        end,
    }
    ns.Theme.Load()
    assert(ns.Theme.skin == mockSkin, "Theme.skin set by EllesmereUI.RegisterSkin")
    assert(ns.Theme.accent[1] == accentR and ns.Theme.font == "Fonts\\CUSTOM.TTF" and ns.Theme.fontFlags == "OUTLINE",
        "Theme reads accent and font from skin facade")

    local testWin = ns.W.Window("MarketplaceSkinTestWindow", 300, 200, "Test")
    local testPanel = ns.W.Panel(testWin, "inset")
    local testBtn = ns.W.Button(testPanel, "Go", 80, 22, function() end, { icon = "Interface\\Icons\\INV_Misc_Bag_10" })
    local testDrop = ns.W.DropdownButton(testPanel, "Pick", 120, function() end)
    local testIconBtn = ns.W.IconButton(testPanel, 32, "Interface\\Icons\\INV_Misc_Bag_10", "B", nil, function() end)
    local testSearch = ns.W.SearchBox(testPanel, 120, "Find", function() end)
    local testTile = ns.W.IconTile(testPanel, 36)
    testTile:SetQuality(4)
    testTile:SetQuality(1)
    assert(skinCalls.Shell == 1 and skinCalls.CloseButton == 1, "W.Window delegates Shell and CloseButton to EUI")
    assert(skinCalls.Panel == 1, "W.Panel delegates inset panel to EUI")
    assert(skinCalls.Button == 2 and skinCalls.ButtonKeep and skinCalls.ButtonKeep[1] == "icon",
        "W.Button and W.IconButton delegate to EUI with icon keepKeys")
    assert(skinCalls.Dropdown == 1 and skinCalls.EditBox == 1, "W.DropdownButton and W.SearchBox delegate to EUI")

    SlashCmdList.MARKETPLACE("cd")
    local tracker = MarketplaceCooldownWindow
    assert(tracker and tracker.shown and tracker.parent == UIParent, "independent window from /mkt cd")
    assert(skinCalls.Shell == 2 and skinCalls.CloseButton == 2 and skinCalls.Panel == 2,
        "Ellesmere skins the standalone tracker shell, close and list")
    assert(skinCalls.Button == 3 and skinCalls.EditBox == 2)
    assert(tracker.cooldowns.rows[1].label:GetFont() == "Fonts\\CUSTOM.TTF")

    -- Live accent change propagates through OnLooksChanged.
    accentR, accentG, accentB = 0.05, 0.82, 0.62
    looksCb()
    assert(ns.Theme.accent[2] == 0.82, "OnLooksChanged updates Theme.accent live")
    assert(testWin.title.text:find("0dd19e", 1, true), "window title accent updates live")
    assert(tracker.title.text:find("0dd19e", 1, true), "tracker follows live Ellesmere accent")
    assert(ns.CooldownIcon.Button().count:GetFont() == "Fonts\\CUSTOM.TTF")
    tracker.close:Fire("OnClick")
    assert(not tracker.shown and not MarketplaceDB.settings.cooldownWindowOpen)
    assert(ns.CooldownIcon.Visible(), "close leaves the icon on screen")
    do
        local skinUI = setmetatable({}, { __index = ns })
        assert(loadfile("CooldownMover.lua"))("Marketplace", skinUI)
        assert(loadfile("CooldownIcon.lua"))("Marketplace", skinUI)
        skinUI.CooldownIcon.UpdateVisibility()
        local anchor = skinUI.CooldownIcon.Button()
        assert(skinCalls.Button == 4 and skinCalls.ButtonKeep[1] == "icon" and anchor.icon.texture == ns.ICON,
            "Ellesmere skins the icon while preserving the beaver")
        anchor:Hide()
    end
    assert(testBtn and testDrop and testIconBtn and testSearch and testTile, "skinned test widgets created")

    -- Opt-in Mail Recipe Suggestions: button on MailFrame, popup on click,
    -- switches to Send Mail tab, safely attaches via PickupContainerItem +
    -- ClickSendMailItemButton, and prefills recipient/subject/body.
    _G.MailFrame = CreateFrame("Frame", "MailFrame", UIParent)
    _G.InboxFrame = CreateFrame("Frame", "InboxFrame", MailFrame)
    _G.SendMailFrame = CreateFrame("Frame", "SendMailFrame", MailFrame)
    SendMailFrame:Hide()
    _G.MailFrameTab2 = CreateFrame("Button", "MailFrameTab2", MailFrame)
    _G.SendMailNameEditBox = CreateFrame("EditBox", "SendMailNameEditBox", SendMailFrame)
    _G.SendMailSubjectEditBox = CreateFrame("EditBox", "SendMailSubjectEditBox", SendMailFrame)
    _G.SendMailBodyEditBox = CreateFrame("EditBox", "SendMailBodyEditBox", SendMailFrame)

    local tabClicked, canSendCalls, clearSendCalls, pickupCalls, attachCalls = 0, 0, 0, 0, 0
    local cursorItem, attachedLink
    _G.MailFrameTab_OnClick = function(_, tab)
        tabClicked = tab
        if tab == 2 then
            InboxFrame:Hide()
            SendMailFrame:Show()
        end
    end
    _G.SendMailFrame_CanSend = function() canSendCalls = canSendCalls + 1 end
    _G.ClearSendMail = function()
        clearSendCalls = clearSendCalls + 1
        attachedLink = nil
    end
    _G.ClearCursor = function() cursorItem = nil end
    _G.GetSendMailItem = function(i) return i == 1 and attachedLink and "Recipe: Pattern" or nil end
    _G.GetSendMailItemLink = function(i) return i == 1 and attachedLink or nil end
    _G.ClickSendMailItemButton = function()
        attachCalls = attachCalls + 1
        if cursorItem then
            attachedLink = cursorItem.hyperlink
            cursorItem = nil
        end
    end

    -- Find a real tradeable Alchemy pattern in RecipeDB (skill > 100, non-BoP).
    local sampleItemID, sampleRecipeID, sampleSkill
    for recipeID, entry in pairs(ns.RecipeDB[171]) do
        if entry.t and not entry.b and (entry.s or 0) >= 200 then
            sampleItemID, sampleRecipeID, sampleSkill = entry.t, recipeID, entry.s
            break
        end
    end
    assert(sampleItemID, "found a tradeable high-skill Alchemy pattern in RecipeDB")

    -- Give Dan enough Alchemy skill to learn it and Eve too little skill.
    local gname = GetGuildInfo("player")
    MarketplaceDB.guilds[gname]["Dan-Mirage"].professions[171] = {
        id = 171, name = "Alchemy", skill = sampleSkill, maxSkill = 300, recipes = {},
    }
    MarketplaceDB.guilds[gname]["Eve-Mirage"].professions[171] = {
        id = 171, name = "Alchemy", skill = 50, maxSkill = 150, recipes = {},
    }
    ns.Window.Refresh()

    local bagSlots = {
        [1] = {
            itemID = sampleItemID, stackCount = 1, quality = 2, isBound = false,
            itemName = "Recipe: Guild Elixir", iconFileID = 134939,
            hyperlink = "|cff1eff00|Hitem:" .. sampleItemID .. "::::::::60:::::|h[Recipe: Guild Elixir]|h|r",
        },
        [2] = {
            itemID = sampleItemID, stackCount = 1, quality = 2, isBound = true,
            itemName = "Recipe: Soulbound Copy", iconFileID = 134939,
        },
    }
    _G.C_Container = {
        GetContainerNumSlots = function(bag) return bag == 0 and 2 or 0 end,
        GetContainerItemInfo = function(bag, slot) return bag == 0 and bagSlots[slot] or nil end,
        PickupContainerItem = function(bag, slot)
            pickupCalls = pickupCalls + 1
            cursorItem = bag == 0 and bagSlots[slot] or nil
        end,
    }

    fire("MAIL_SHOW")
    local mailBtn = ns.Mail.Button()
    assert(mailBtn and mailBtn.shown, "MAIL_SHOW displays the opt-in Marketplace button on MailFrame")
    assert(mailBtn.text.text:find("(1)", 1, true), "launcher button displays recipe count badge")
    assert(not (ns.Mail.Popup() and ns.Mail.Popup().shown), "popup stays closed until user clicks the button")

    -- Clicking the button opens the popup with header + Dan (can learn) + Eve (needs skill).
    mailBtn:Fire("OnClick")
    local mailPop = ns.Mail.Popup()
    assert(mailPop and mailPop.shown, "clicking launcher opens Mail Recipes popup")
    assert(mailPop.rows[1].shown and mailPop.rows[1].item.header, "row 1 is the recipe header")
    assert(mailPop.rows[2].shown and mailPop.rows[2].item.recipient.name == "Dan", "row 2 is Dan (can learn)")
    assert(mailPop.rows[3].shown and mailPop.rows[3].item.recipient.name == "Eve", "row 3 is Eve (needs skill)")

    -- Hover tooltips on header and recipient rows don't error.
    mailPop.rows[1]:Fire("OnEnter"); mailPop.rows[1]:Fire("OnLeave")
    mailPop.rows[2]:Fire("OnEnter"); mailPop.rows[2]:Fire("OnLeave")

    -- Click Dan: switches to Send Mail tab, attaches recipe, prefills ready-to-learn body.
    mailPop.rows[2]:Fire("OnClick")
    assert(tabClicked == 2 and SendMailFrame.shown, "clicking a recipient switches to Send Mail tab")
    assert(pickupCalls == 1 and attachCalls == 1 and attachedLink ~= nil, "attaches bag recipe safely via PickupContainerItem")
    assert(SendMailNameEditBox.text == "Dan", "prefills recipient name")
    assert(SendMailSubjectEditBox.text == "Recipe: Guild Elixir", "prefills subject with pattern name")
    assert(SendMailBodyEditBox.text == ("You have " .. sampleSkill .. " alchemy and don't have this pattern yet, enjoy!"),
        "prefills ready-to-learn explanation in mail body")
    assert(canSendCalls >= 1, "notifies SendMailFrame_CanSend")

    -- Click Eve while same recipe is already attached: reuses attachment, updates body for leveling.
    mailPop.rows[3]:Fire("OnClick")
    assert(pickupCalls == 1 and attachCalls == 1 and clearSendCalls == 0, "keeps existing attachment when switching recipients for same recipe")
    assert(SendMailNameEditBox.text == "Eve", "switches recipient to Eve")
    assert(SendMailBodyEditBox.text == ("For when you get " .. sampleSkill .. " alchemy, here's a pattern for you!"),
        "prefills leveling explanation in mail body")

    -- Clicking recipe header collapses and re-expands recipients.
    mailPop.rows[1]:Fire("OnClick")
    assert(not mailPop.rows[2].shown, "clicking recipe header collapses recipient rows")
    mailPop.rows[1]:Fire("OnClick")
    assert(mailPop.rows[2].shown, "clicking recipe header again expands recipient rows")

    -- Sending clears item from bag -> MAIL_SEND_SUCCESS refreshes popup to empty state.
    bagSlots[1] = nil
    attachedLink = nil
    fire("MAIL_SEND_SUCCESS")
    assert(not mailBtn.text.text:find("(", 1, true), "badge clears once no recipes remain in bags")
    assert(mailPop.empty.shown, "empty state shown once bag recipes are sent")

    -- Closing mailbox closes popup; mailHelper setting hides/restores launcher.
    fire("MAIL_CLOSED")
    assert(not mailPop.shown, "MAIL_CLOSED hides Mail Recipes popup")
    MarketplaceDB.settings.mailHelper = false
    ns.Mail.Update()
    assert(not mailBtn.shown, "disabling mailHelper hides Mail Recipe button")
    MarketplaceDB.settings.mailHelper = true
    ns.Mail.Update()
    assert(mailBtn.shown, "re-enabling mailHelper restores Mail Recipe button")
end

assert(loadfile("tests/auction_ui.lua"))(ns)
assert(loadfile("tests/sync_regression.lua"))(ns)
-- Load a separate UI with both optional addons present. Daylight can register
-- its skin before or after this addon, but must never double-dress a control.
do
    local addon = "Marketplace"
    local oldEUI, oldDUI = _G.EllesmereUI, _G.DaylightUI
    local events, calls, view = {}, {}, {}
    local accent, font = 0.6, "DaylightFont"
    local skin
    function view.RegisterSkin(name, fn)
        assert(name == addon and skin == nil)
        skin = fn
        return true
    end
    _G.DaylightUI = { API = {
        major = 1,
        For = function(name) assert(name == addon); return view end,
        On = function(key, fn, name)
            assert(name == addon and not events[key], "Duplicate Daylight listener")
            events[key] = fn
        end,
        Font = function() return font end,
        Accent = function() return accent, 0.7, 0.8 end,
        GetSetting = function(scope, key)
            assert(scope == "general")
            if key == "textOutline" then return "OUTLINE" end
            return false
        end,
        Colors = function() return { TEXT = {0.91, 0.9, 0.89}, LABEL = {0.75, 0.65, 0.55} } end,
        CardColors = function() return { card = {0.10, 0.11, 0.12}, line = {1, 1, 1, 0.07} } end,
        Skin = function(frame, opts)
            assert(opts.window)
            calls[frame] = (calls[frame] or 0) + 1
        end,
    } }
    _G.EllesmereUI = { RegisterSkin = function() error("Two skins registered") end }
    local ui = setmetatable({}, { __index = ns })
    assert(loadfile("Theme.lua"))(addon, ui)
    assert(loadfile("Widgets.lua"))(addon, ui)
    events.Login()
    ui.Theme.Load()
    assert(ui.Theme.font == font and ui.Theme.fontFlags == "OUTLINE" and not ui.Theme.fontShadow)
    assert(ui.Theme.accent[1] == accent and ui.Theme.text[4] == 1 and ui.Theme.muted[3] == 0.55)
    assert(ui.Theme.bgRaised[3] == 0.12 and ui.Theme.hairline[4] == 0.07)
    assert(ui.Theme.skin == nil, "Do not style controls before the Daylight skin is enabled")
    skin({
        Button = function(_, host)
            assert(host == nil, "Ellesmere icon keys leaked to Daylight")
            calls.buttons = (calls.buttons or 0) + 1
        end,
        Inset = function() calls.inset = true end,
        Panel = function() calls.panel = true end,
        Close = function() calls.close = true end,
        Dropdown = function(control) calls.label = control.Text:GetText() end,
        EditBox = function(edit)
            local _, height = edit:GetFont()
            assert(height > 0, "Daylight cannot skin an edit box with zero font height")
            edit:SetFont("DaylightScaled", height * 1.2)
            assert(edit.autoFocus == false, "Search must wait for a click before accepting input")
            edit:HookScript("OnEditFocusGained", function() calls.focus = true end)
        end,
        Check = function() calls.check = true end,
    })
    local win = ui.W.Window(addon .. "DaylightTest", 300, 180, "Test")
    local area = ui.W.Panel(win, "inset")
    ui.W.Panel(area, "raised")
    local button = ui.W.Button(area, "Go", 75, 22, function() calls.clicked = true end)
    button:Fire("OnClick")
    assert(calls.clicked and calls.close and calls.inset and calls.panel)
    assert(calls[win] == 1)
    win:Fire("OnSizeChanged")
    assert(calls[win] == 2, "Window shell follows resizing")
    ui.W.DropdownButton(area, "Pick", 90, function() end)
    assert(calls.label == "Pick", "Daylight sees a text dropdown")
    ui.W.IconButton(area, 24, "bag", "B", nil, function() end)
    local box = ui.W.SearchBox(area, 120, "Find", function() end)
    box:Fire("OnEditFocusGained")
    assert(calls.buttons == 2 and calls.focus)
    local oldTracker = MarketplaceCooldownWindow
    ui.Cooldowns = setmetatable({}, { __index = ns.Cooldowns })
    ui.db = { settings = { cooldownWindowOpen = true, cooldownCompact = true }, cooldownFavorites = {} }
    ui.BrowserData = { GuildContext = function() return {} end }
    assert(loadfile("CooldownMover.lua"))(addon, ui)
    assert(loadfile("CooldownIcon.lua"))(addon, ui)
    assert(loadfile("CooldownPanel.lua"))(addon, ui)
    ui.CooldownPanel.Restore()
    local icon = ui.CooldownIcon.Button()
    assert(icon.shown and calls.buttons == 3 and MarketplaceCooldownWindow == oldTracker,
        "Daylight skins the saved compact tracker as just an icon")
    assert(ui.db.settings.cooldownCompact == nil and not ui.db.settings.cooldownWindowOpen)
    icon:Fire("OnClick")
    local tracker = MarketplaceCooldownWindow
    assert(calls[tracker] == 1 and tracker.shown and tracker.lastAnchor[2] == icon,
        "Daylight skins the expanded list at the icon")
    assert(tracker.cooldowns.list.shown and tracker.cooldowns.search:GetFont() == "DaylightScaled")
    tracker:Fire("OnSizeChanged")
    assert(calls[tracker] == 2 and calls.buttons == 4, "Daylight skins the tracker on resize and its controls")
    font, accent = "SecondFont", 0.25
    events.StyleChanged()
    assert(tracker.cooldowns.rows[1].label:GetFont() == font and tracker.title.text:find("|cff40b3cc", 1, true))
    assert(tracker.cooldowns.search:GetFont() == "DaylightScaled", "tracker keeps Daylight's scaled search font")
    assert(icon.count:GetFont() == font and icon.icon.texture == ui.ICON, "restyling preserves beaver and count")
    tracker.close:Fire("OnClick")
    assert(icon.shown and not tracker.shown)
    _G.MarketplaceCooldownWindow = oldTracker
    assert(box:GetFont() == "DaylightScaled", "Daylight retains the scaled edit font on repaint")
    assert(ui.Theme.font == font and win.title:GetText():find("|cff40b3cc", 1, true))
    _G.DaylightUI.API.major = 2
    _G.EllesmereUI = nil
    local fallback = {}
    assert(loadfile("Theme.lua"))(addon, fallback)
    fallback.Theme.Load()
    assert(not fallback.Theme.daylight and not fallback.Theme.skin, "Unsupported API keeps standalone UI")
    _G.EllesmereUI, _G.DaylightUI = oldEUI, oldDUI
end

assert(loadfile("tests/cooldown_ui.lua"))()
assert(loadfile("tests/cooldown_movers.lua"))()
print("smoke test passed")
