-- A fresh, unskinned login where the standalone tracker opens before the
-- browser. Drive registered events and frame scripts with a controllable clock.
local ns, frames, timers, messages, chat = {}, {}, {}, {}, {}
local now, uptime = 1800000000, 100
local guild, danOnline, inCombat = "Crafters", true, false
local toolCount, start, duration = 1, 80, 110
local shift, told, inserted = false, nil, nil
local env = setmetatable({
    Auctionator = false, CommunitiesFrame = false, DaylightUI = false, EllesmereUI = false,
    Settings = false, UISpecialFrames = {}, SlashCmdList = {}, C_Container = {},
    time = function() return now end, GetServerTime = function() return now end,
    GetTime = function() return uptime end, InCombatLockdown = function() return inCombat end,
    IsShiftKeyDown = function() return shift end,
    UnitGUID = function() return "Player-1" end, UnitName = function() return "Ivy" end,
    GetUnitName = function() return "Ivy Grey-Mirage" end,
    GetGuildInfo = function() return guild end, IsInGuild = function() return guild ~= nil end,
    GetNumGuildMembers = function() return 2 end,
    GetGuildRosterInfo = function(i)
        if i == 1 then return "Dan Red-Mirage", "", 0, 60, "", "", "", "", danOnline, 0, "PALADIN" end
        return "Eve Blue-Mirage", "", 0, 60, "", "", "", "", false, 0, "MAGE"
    end,
    C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end },
    C_ChatInfo = {
        RegisterAddonMessagePrefix = function() return true end,
        SendAddonMessage = function(_, text) messages[#messages + 1] = text return 0 end,
    },
    ChatFrameUtil = {
        SendTell = function(name) told = name end,
        GetActiveWindow = function() return { Insert = function(_, text) inserted = text end } end,
    },
    DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) chat[#chat + 1] = text end },
    IsPlayerSpell = function(id) return id == 18560 end,
    C_Spell = { GetSpellCooldown = function(id)
        if id == 18560 then return { startTime = start, duration = duration } end
    end },
    C_Item = {
        GetItemCount = function(id) if id == 15846 then return toolCount end return 0 end,
        GetItemIconByID = function() return 134400 end,
    },
    C_TradeSkillUI = {
        GetRecipeInfo = function(id)
            if id == 18560 then return { name = "Mooncloth", learned = true, recipeID = id } end
        end,
    },
    MarketplaceDB = { settings = {
        cooldownWindowOpen = true, cooldownWindowPos = { "TOPLEFT", "BOTTOMLEFT", 25, 400 },
        cooldownIconLocked = true,
        mailHelper = false, ahSync = false,
    } },
}, { __index = _G })
env._G = env
env.C_Container.GetItemCooldown = function() return 0, 0 end
env.CreateFrame = function(kind, name, parent, template)
    local f = CreateFrame(kind, nil, parent, template)
    frames[#frames + 1] = f
    if name then env[name] = f end
    return f
end
for line in io.lines("Marketplace.toc") do
    line = line:gsub("\r$", "")
    if line:match("%.lua$") then setfenv(assert(loadfile(line)), env)("Marketplace", ns) end
end

local events
for _, f in ipairs(frames) do
    if rawget(f, "events") and f.events.PLAYER_LOGIN then events = f end
end
local function fire(event, ...)
    assert(events.events[event], "no registered handler for " .. event)
    events:Fire("OnEvent", event, ...)
end
local function flush()
    while #timers > 0 do table.remove(timers, 1)() end
end
local function report(who, body)
    fire("CHAT_MSG_ADDON", "Marketplace", "K:1:" .. now .. ":1/1:" .. body, "GUILD", who)
end
local function find(view, key, name)
    for _, row in ipairs(view.rows) do
        if row.shown and row.entry.key == key and row.entry.crafter.name == name then return row end
    end
    error("missing " .. name .. "'s " .. key)
end
local function search(box, text)
    box:SetText(text)
    box:Fire("OnTextChanged")
    flush()
end

fire("ADDON_LOADED", "Marketplace")
fire("PLAYER_LOGIN")
fire("PLAYER_ENTERING_WORLD")
flush()
local tracker = env.MarketplaceCooldownWindow
local pop = tracker.cooldowns
local icon = ns.CooldownIcon.Button()
local settings = ns.db.settings
assert(tracker.shown and not rawget(env, "MarketplaceWindow"), "restore without building the recipe browser")
assert(icon.lastAnchor[4] == 25 and icon.lastAnchor[5] == 400, "old window position restores the icon")
assert(tracker.lastAnchor[2] == icon and icon.shown and icon.selected, "the list hangs from the icon")
assert(icon.clicks[1] == "LeftButtonUp" and icon.clicks[2] == "RightButtonUp")
assert(ns.CooldownMover.IsLocked(), "login restores the position lock")
do
    local pos = settings.cooldownWindowPos
    for _, handle in ipairs({ icon, tracker.titleBar }) do
        handle:Fire("OnDragStart")
        assert(not ns.CooldownMover.IsMoving(), "a locked drag cannot start on either handle")
        handle:Fire("OnDragStop")
        assert(settings.cooldownWindowPos == pos)
    end
end
assert(icon.count.text == "1" and not icon.badge.shown and not icon.ring.top.shown)
assert(tracker.layoutHeight == 181, "the panel fits two rows without trailing empty space")
assert(pop.summary.text == "1/2 ready")
assert(find(pop, "r18560", "Ivy Grey").timer.text == "1m 30s")
assert(find(pop, "i15846", "Ivy Grey").timer.text == "Ready")
assert(messages[1]:match("^H:2:") and messages[2]:match("^K:1:"))
report("Dan Red-Mirage", "r18560=0")
report("Eve Blue", "r17560=" .. (now + 5))
flush()
assert(pop.summary.text == "2/4 ready")
assert(icon.icon.texture == ns.ICON and find(pop, "transmute", "Eve Blue").icon.texture == 134459,
    "the beaver is distinct from the shared transmute craft")
assert(icon.count.text == "2" and not icon.badge.shown, "ordinary guild ready timers only increase the count")
local peer = find(pop, "r18560", "Dan Red")
peer:Fire("OnEnter")
peer:Fire("OnLeave")
peer:Fire("OnClick", "LeftButton")
flush()
assert(told == "Dan Red" and inserted:find("Henchant:18560"), "click opens a prefilled whisper")
peer.starBtn:Fire("OnEnter")
peer.starBtn:Fire("OnLeave")
peer.starBtn:Fire("OnClick")
assert(ns.db.cooldownFavorites.r18560 and not ns.db.favorites[18560] and not ns.db.ahFavorites[18560])
assert(icon.badge.shown and icon.ring.top.shown, "pinning a ready guild cooldown lights the star")
do
    local lines = {}
    env.GameTooltip = CreateFrame("Frame")
    env.GameTooltip.SetOwner = function(_, owner) assert(owner == icon) end
    env.GameTooltip.AddLine = function(_, text) lines[#lines + 1] = text end
    icon:Fire("OnEnter")
    assert(lines[1]:find("2/4 ready") and lines[3]:find("Mooncloth") and lines[3]:find("Dan Red"))
    assert(lines[#lines]:find("unlock"))
    icon:Fire("OnClick", "RightButton")
    assert(not settings.cooldownIconLocked and lines[#lines]:find("to lock"))
    assert(tracker.shown and icon.badge.shown and icon.count.text == "2")
    pop.lock:Fire("OnClick")
    assert(settings.cooldownIconLocked and tracker.shown)
    icon:Fire("OnLeave")
    env.GameTooltip = nil
end
assert(pop.rows[1].entry.name == "Favorites" and pop.rows[1].entry.count == 2)
assert(pop.rows[2].entry.crafter.name == "Dan Red" and pop.rows[3].entry.crafter.name == "Ivy Grey")
pop.mine:Fire("OnClick")
assert(pop.summary.text == "1/2 ready", "standalone personal filter")
pop.mine:Fire("OnClick")
pop.online:Fire("OnClick")
assert(pop.summary.text == "2/3 ready")
pop.online:Fire("OnClick")
search(pop.search, "eve")
assert(pop.summary.text == "0/1 ready")
assert(icon.count.text == "2" and icon.badge.shown, "local search cannot suppress the alert")
assert(tracker.layoutHeight == 147 and icon.layoutHeight == 32)
assert(pop.rows[1].owner.text:find("Offline"))
local sent, frameCount = #messages, #frames
local oldGather = ns.BrowserData.Gather
ns.BrowserData.Gather = function() error("tracker ticks must not rebuild the recipe catalog") end
now, uptime = now + 2, uptime + 2
tracker:Fire("OnUpdate", 2)
assert(pop.rows[1].timer.text == "3s")
now, uptime = now + 3, uptime + 3
tracker:Fire("OnUpdate", 3)
assert(pop.summary.text == "1/1 ready" and pop.rows[1].timer.text == "Ready")
assert(icon.count.text == "3" and icon.badge.shown)
assert(#messages == sent and #frames == frameCount, "countdowns allocate no frames and send no messages")
ns.BrowserData.Gather = oldGather
search(pop.search, "")
local beforeFold = icon.lastAnchor
pop.fold:Fire("OnClick")
assert(not settings.cooldownWindowOpen and not tracker.shown and icon.shown and not icon.selected)
report("Dan Red", "")
flush()
assert(icon.count.text == "2" and not icon.badge.shown, "a withdrawal clears the folded alert")
icon:Fire("OnClick")
assert(tracker.shown and icon.lastAnchor == beforeFold and pop.summary.text == "2/3 ready")
assert(settings.cooldownIconLocked, "the lock survives collapsing and reopening")
pop.lock:Fire("OnClick")
assert(not settings.cooldownIconLocked, "the footer unlocks both drag handles")
assert(pop.rows[1].entry.count == 1 and pop.list.shown)
now = now + 1
report("Dan Red", "r18560=0")
flush()
assert(pop.rows[1].entry.count == 2)

env.SlashCmdList.MARKETPLACE("")
local win = env.MarketplaceWindow
local inline = win.cooldowns
assert(win.shown and inline.rows[1].entry.count == 2, "same pinned section on All professions")
assert(inline.model == pop.model, "matching filters only sort the cooldowns once")
inline.rows[1]:Fire("OnClick", "LeftButton")
assert(inline.model ~= pop.model, "a different group selection has a separate model")
assert(inline.rows[1].entry.collapsed and not pop.rows[1].entry.collapsed, "separate group state")
search(win.search, "Mooncloth")
assert(inline.rows[2].entry.key == "r18560" and inline.summary.text == "1/2 ready")
assert(pop.summary.text == "3/4 ready", "standalone ignores recipe filters")
inline.rows[2]:Fire("OnClick", "RightButton")
assert(not ns.db.cooldownFavorites.r18560 and not pop.rows[1].entry.header)
assert(not icon.badge.shown, "unpinning the last match immediately clears the alert")
search(win.search, "")
find(inline, "transmute", "Eve Blue").starBtn:Fire("OnClick")
assert(pop.rows[2].entry.key == "transmute" and pop.rows[2].entry.favorite)
find(pop, "transmute", "Eve Blue"):Fire("OnClick", "RightButton")
assert(not ns.db.cooldownFavorites.transmute)
local mine = find(inline, "r18560", "Ivy Grey")
mine:Fire("OnClick", "LeftButton")
assert(win.selName.text:find("Mooncloth"), "local recipe details")
shift = true
mine:Fire("OnClick", "LeftButton")
shift = false
assert(chat[#chat]:find("Mooncloth") and chat[#chat]:find("Ivy Grey"))
inline.popOut:Fire("OnClick")
assert(not tracker.shown and not settings.cooldownWindowOpen)
inline.popOut:Fire("OnClick")
assert(tracker.shown and settings.cooldownWindowOpen)
win.close:Fire("OnClick")
assert(not win.shown and tracker.shown and icon.shown, "closing the browser leaves the tracker open")
danOnline = false
fire("GUILD_ROSTER_UPDATE")
flush()
assert(find(pop, "r18560", "Dan Red").owner.text:find("Offline"), "roster status refreshes independently")

local oldTop = icon.lastAnchor[5]
icon.GetLeft = function() return 20.25 end
icon.GetTop = function() return 500.8 end
icon.GetCenter = function() return 36, 485 end
tracker.titleBar:Fire("OnDragStart")
assert(icon.moving == true, "the title bar drags the same beaver")
tracker.titleBar:Fire("OnDragStop")
assert(settings.cooldownWindowPos[3] == 20 and settings.cooldownWindowPos[4] == 501)
assert(icon.lastAnchor[5] ~= oldTop and not settings.windowPos)
assert(tracker.lastAnchor[1] == "TOPLEFT" and tracker.lastAnchor[3] == "TOPRIGHT")
icon:Fire("OnClick")
icon.GetLeft = function() return 445.75 end
icon.GetTop = function() return 60 end
icon.GetCenter = function() return 462, 44 end
icon:Fire("OnDragStart")
assert(icon.moving == true, "the folded button is draggable after unlocking")
icon:Fire("OnDragStop")
assert(settings.cooldownWindowPos[3] == 446 and not tracker.shown)
icon:Fire("OnClick")
assert(tracker.lastAnchor[1] == "BOTTOMRIGHT" and tracker.lastAnchor[3] == "BOTTOMLEFT",
    "a low icon on the right opens up and left")
assert(icon.lastAnchor[4] == 446 and icon.lastAnchor[5] == 60, "expanding never moves the icon")
ns.Window.ResetPosition()
assert(not settings.cooldownWindowPos and icon.lastAnchor[1] == "TOPRIGHT")

inCombat, duration, start = true, 600, uptime
icon:Fire("OnDragStart")
icon:Fire("OnDragStop")
assert(not settings.cooldownWindowPos, "a drag in combat cannot disturb the anchor")
fire("SPELL_UPDATE_COOLDOWN")
fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 18560)
flush()
assert(ns.char.cooldowns.r18560.readyAt < now + 600, "combat defers the timer read")
inCombat, toolCount = false, 0
fire("PLAYER_REGEN_ENABLED")
fire("BAG_UPDATE_DELAYED")
fire("BAG_UPDATE_COOLDOWN")
flush()
assert(ns.char.cooldowns.r18560.readyAt == now + 600 and not ns.char.cooldowns.i15846)
assert(find(pop, "r18560", "Ivy Grey").timer.text == "10m 0s")
local t = env.C_TradeSkillUI
t.IsTradeSkillReady = function() return true end
t.GetBaseProfessionInfo = function() return { professionID = 197, professionName = "Tailoring" } end
t.GetAllRecipeIDs = function() return { 18560, 555 } end
t.GetRecipeInfo = function(id)
    if id == 555 then return { learned = true, name = "Long Craft" } end
    return { learned = true, name = "Mooncloth" }
end
local left = 0
t.GetRecipeCooldown = function(id) if id == 555 then return left end end
fire("TRADE_SKILL_SHOW")
flush()
assert(not ns.char.cooldowns.r555)
left = 300
fire("UNIT_SPELLCAST_SUCCEEDED", "target", "cast", 555)
flush()
assert(not ns.char.cooldowns.r555, "other players' casts are ignored")
fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 555)
flush()
assert(find(pop, "r555", "Ivy Grey").timer.text == "5m 0s")
t.IsTradeSkillLinked = function() return true end
left = 900
fire("TRADE_SKILL_LIST_UPDATE")
flush()
assert(ns.char.cooldowns.r555.readyAt == now + 300, "a linked profession never updates our timers")

for id = 1, 12 do report("Peer " .. id, "i17716=0") end
flush()
assert(pop.scroll.shown and tracker.layoutHeight == 385, "large lists stop growing at eight rows")
pop.list:Fire("OnMouseWheel", -1)
assert(pop.offset == 3)
search(pop.search, "unmatched text")
assert(pop.empty.shown and pop.offset == 0 and not pop.rows[1].shown)
search(pop.search, "")
guild = "Different Guild"
fire("PLAYER_GUILD_UPDATE")
flush()
assert(pop.summary.text == "0/2 ready" and not pop.scroll.shown, "guild switch hides previous timers")
env.SlashCmdList.MARKETPLACE("cooldowns")
assert(not tracker.shown and not settings.cooldownWindowOpen and icon.shown)
assert(icon.count.text == "" and not icon.badge.shown)
do
    local alt = { fullName = "Iris Grey", guild = "Crafters", class = "MAGE",
        cooldowns = { r18560 = { id = 18560, readyAt = now + 3 } } }
    ns.db.chars.ALT = alt
    ns.CooldownPanel.Refresh()
    local original = ns.Cooldowns.Describe
    ns.Cooldowns.Describe = function() error("folded icon should not scan recipes") end
    local messageCount, frameCountBefore = #messages, #frames
    now, uptime = now + 3, uptime + 3
    icon:Fire("OnUpdate", 3)
    assert(icon.count.text == "1" and icon.badge.shown and icon.ring.top.shown)
    assert(not tracker.shown and not win.shown, "an alt becoming ready does not open either window")
    assert(#messages == messageCount and #frames == frameCountBefore)
    ns.Cooldowns.Describe = original
    icon:Fire("OnClick")
    assert(find(pop, "r18560", "Iris Grey").owner.text:find("Alt"))
    pop.online:Fire("OnClick")
    assert(icon.badge.shown and pop.summary.text == "0/2 ready", "online filter cannot suppress the alt badge")
    tracker.close:Fire("OnClick")
    alt.cooldowns.r18560.readyAt = now + 3600
    ns.Cooldowns.OnChange()
    flush()
    assert(not icon.badge.shown and not icon.ring.top.shown and icon.count.text == "")
end
ns.CooldownPanel.SetIconEnabled(false)
assert(not icon.shown)
env.SlashCmdList.MARKETPLACE("cd")
assert(tracker.shown and icon.shown and not win.shown, "slash command still works with the persistent icon disabled")
tracker:Hide()
assert(not icon.shown and not settings.cooldownWindowOpen, "Escape hides the folded icon when disabled")
ns.CooldownPanel.SetIconEnabled(true)
assert(icon.shown and not tracker.shown and icon == ns.CooldownIcon.Button(), "reuses the existing button")
