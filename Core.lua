local ADDON, ns = ...

-- Addon lifecycle: SavedVariables init, login/guild/tradeskill event wiring,
-- and /marketplace (/mkt) slash commands.
local DEFAULT_SETTINGS = {
    tooltips = true,
    guildTab = true,
    mailHelper = true,
    cooldownIcon = true,
    cooldownIconLocked = false,
    ahTab = true,
    ahSync = true,
    ahAutoSync = true,
    ahImport = true,
    debug = false,
}

local function initDB()
    MarketplaceDB = MarketplaceDB or {}
    local db = MarketplaceDB
    db.version = 1
    db.settings = db.settings or {}
    for key, value in pairs(DEFAULT_SETTINGS) do
        if db.settings[key] == nil then
            db.settings[key] = value
        end
    end
    -- Your own characters' recipes, by GUID or legacy "Name-Realm".
    db.chars = db.chars or {}
    -- What guildmates shared, by guild name, then "Name-Realm".
    db.guilds = db.guilds or {}
    -- Favourite recipes (account-wide): { [recipeID] = true }.
    db.favorites = db.favorites or {}
    -- Favourite auction items (account-wide): { [itemID] = true }.
    db.ahFavorites = db.ahFavorites or {}
    -- Cooldown pins are independent of recipes and auction items.
    db.cooldownFavorites = db.cooldownFavorites or {}
    db.guildCooldowns = db.guildCooldowns or {}
    -- Guild-shared and local Auctionator scan metadata, by realm.
    db.ah = db.ah or {}
    -- Cached item names/qualities for instant Auction House search across logins.
    db.itemNames = db.itemNames or {}
    db.recipes = nil -- recipe metadata is now session-only; clear old saved cache
    db.public = nil  -- public listings were dropped; clear what an earlier build saved
    ns.db = db
end

-- GetRealmName() can come back empty at login (seen on WoW Forever, see
-- planTo60). Fall back to the realm this character (or name) was last seen on.
local function realmFor(name, guid)
    local realm = GetRealmName()
    if realm and realm ~= "" then
        return realm
    end
    local existing = guid and guid ~= "" and ns.db.chars[guid]
    if existing and existing.realm and existing.realm ~= "" then
        return existing.realm
    end
    if guid and guid ~= "" then
        return "" -- A different GUID sharing our first name may be on another realm.
    end
    local best
    for _, c in pairs(ns.db.chars) do
        if c.name == name and c.realm and c.realm ~= "" and (not best or (c.lastSeen or 0) > (best.lastSeen or 0)) then
            best = c
        end
    end
    return best and best.realm or ""
end

local function loadCharacter()
    local name = UnitName("player")
    local guid = UnitGUID and UnitGUID("player")
    local hasGuid = guid and guid ~= ""
    -- GetUnitName includes the Forever surname even before there is a roster.
    local full = GetUnitName and ns.Data.ShortName(GetUnitName("player", true))
    if not hasGuid and full and full ~= "" then name = full end
    local realm = realmFor(name, guid)
    -- Key by GUID when available: on WoW Forever UnitName("player") returns
    -- only the first name, so two characters with the same first name would
    -- otherwise share one saved entry and broadcast each other's skills.
    local key = hasGuid and guid or (name .. "-" .. realm)
    local c = ns.db.chars[key] or { professions = {} }
    ns.db.chars[key] = c
    c.guid = hasGuid and guid or nil
    c.name, c.realm = name, realm
    if full and full:find(" ", 1, true) then c.rosterName = full end
    c.class = select(2, UnitClass("player"))
    c.lastSeen = time()
    ns.char = c
end

local function copyCategories(categories, cat, dest)
    local cid = cat
    while cid and cid ~= 0 and categories and categories[cid] and not dest[cid] do
        dest[cid] = categories[cid]
        cid = categories[cid].parent
    end
end

-- Filters a legacy profession record against the current character's live
-- professions and learned recipes so a same-first-name alt's skills/recipes
-- can never leak during pre-GUID migration.
local function verifiedProfession(p, cur)
    if not cur or (p.skill or 0) > (cur.skill or 0) or (p.maxSkill or 0) > (cur.maxSkill or 0) then
        return nil
    end
    local getInfo = C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo
    local recipes, cats = {}, {}
    for recipeID, cat in pairs(p.recipes or {}) do
        local r = getInfo and getInfo(recipeID)
        if not r or r.learned == nil then
            return nil, true -- Retry after the client can verify every legacy recipe.
        end
        if r.learned then
            recipes[recipeID] = cat
            copyCategories(p.categories, cat, cats)
        end
    end
    if not next(recipes) then
        return nil
    end
    return {
        id = p.id, name = p.name or cur.name,
        skill = cur.skill, maxSkill = cur.maxSkill,
        scannedAt = p.scannedAt, recipes = recipes, categories = cats,
    }
end

local function mergeVerifiedProfession(char, id, verified)
    local existing = char.professions[id]
    if not existing then
        char.professions[id] = verified
        return
    end
    for recipeID, cat in pairs(verified.recipes) do
        if not existing.recipes[recipeID] then
            existing.recipes[recipeID] = cat
        end
    end
    existing.categories = existing.categories or {}
    for cid, catInfo in pairs(verified.categories) do
        if not existing.categories[cid] then
            existing.categories[cid] = catInfo
        end
    end
end

local function isLegacyMatch(old, c, shortFull)
    if old.guid or old.class ~= c.class or old.name ~= c.name then
        return false
    end
    if old.realm and old.realm ~= "" and old.realm ~= c.realm then
        return false
    end
    local known = old.fullName or old.rosterName
    return not known or ns.Data.ShortName(known) == shortFull
end

local function adoptVerified(old, c, infos)
    local knownName = old.fullName or old.rosterName
    local verified = {}
    for id, p in pairs(old.professions or {}) do
        local profession, unresolved = verifiedProfession(p, infos[id])
        if unresolved then
            return false
        end
        -- Without a surname, even one unmatched recipe may belong to another alt.
        if not knownName and (not profession or ns.Scanner.Count(profession) ~= ns.Scanner.Count(p)) then
            return false
        end
        verified[id] = profession
    end
    if not knownName and not next(verified) then
        return false
    end
    for id, profession in pairs(verified) do
        mergeVerifiedProfession(c, id, profession)
    end
    if knownName and old.shareStamp and (not c.shareStamp or old.shareStamp > c.shareStamp) then
        c.shareStamp = old.shareStamp
    end
    return true
end

-- Migrate pre-GUID entries only once the spellbook can verify their recipes.
function ns.AdoptLegacy(fullName)
    local c = ns.char
    if not (c and c.guid) then
        return
    end
    local shortFull = ns.Data.ShortName(fullName)
    local infos
    for k, old in pairs(ns.db.chars) do
        if k ~= c.guid and isLegacyMatch(old, c, shortFull) then
            infos = infos or ns.Scanner.ProfessionInfos()
            if not infos or not next(infos) then
                return
            end
            if adoptVerified(old, c, infos) then
                ns.db.chars[k] = nil
            end
        end
    end
end

-- Once the realm is known, updates a character saved with a blank realm at
-- login (and moves "Name-" to "Name-Realm" when not keyed by GUID).
local function fixRealm()
    local c = ns.char
    if not c or (c.realm and c.realm ~= "") then
        return
    end
    local realm = GetRealmName()
    if not realm or realm == "" then
        return
    end
    if c.guid then
        c.realm = realm
        return
    end
    local strayKey, key = c.name .. "-", c.name .. "-" .. realm
    local target = ns.db.chars[key]
    if target then
        target.professions = target.professions or {}
        for id, p in pairs(c.professions or {}) do
            local old = target.professions[id]
            if not old or (old.scannedAt or 0) <= (p.scannedAt or 0) then
                target.professions[id] = p
            end
        end
        target.class, target.lastSeen = c.class, c.lastSeen
        if c.cooldowns then
            target.cooldowns = c.cooldowns
        end
    else
        target = c
        ns.db.chars[key] = c
    end
    target.realm = realm
    if ns.db.chars[strayKey] == c then
        ns.db.chars[strayKey] = nil
    end
    ns.char = target
end

-- "Blacksmithing 215/300 (84 recipes), Cooking 120/150 (31 recipes)"
local function professionSummary(c)
    local parts = {}
    for _, p in pairs(c.professions or {}) do
        parts[#parts + 1] = string.format("%s %d/%d (%s)", p.name or "?", p.skill or 0, p.maxSkill or 0, ns.Plural(ns.Scanner.Count(p), "recipe"))
    end
    table.sort(parts)
    return #parts > 0 and table.concat(parts, ", ") or "none yet; open a profession window to scan it"
end

-- Events ------------------------------------------------------------------

local events = CreateFrame("Frame")
local handlers = {}
local helloReady = false -- the login hello's wait is over

function handlers.ADDON_LOADED(name)
    if name == ADDON then
        initDB()
        ns.Sync.Init()
        if ns.AuctionSync then ns.AuctionSync.Init() end
        events:UnregisterEvent("ADDON_LOADED")
    end
end

-- Which guild this character is in, so its alts' recipes show in that guild.
-- Don't wipe a saved guild name while IsInGuild() is true and GetGuildInfo()
-- hasn't populated yet right after login.
local function noteGuild()
    if not ns.char then
        return
    end
    if not IsInGuild() then
        ns.char.guild = nil
    else
        local guild = GetGuildInfo("player")
        if guild and guild ~= "" then
            ns.char.guild = guild
        end
    end
end

-- Learn our full roster name right away by matching our GUID on the guild
-- roster (so the UI shows our full name even before the login hello echoes).
local function noteRosterSelf()
    local c = ns.char
    if not (c and c.guid and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo) then
        return
    end
    for i = 1, GetNumGuildMembers() do
        local name, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, guid = GetGuildRosterInfo(i)
        if name and guid and guid == c.guid then
            local short = ns.Data.ShortName(name)
            c.rosterName = short
            ns.AdoptLegacy(short)
            return
        end
    end
end

local function attachAuctionator(onScan)
    if not ns.AH then
        return
    end
    if ns.AH.HookScans then
        ns.AH.HookScans(onScan)
    end
    if ns.AH.RepairDatabaseAsync then
        ns.AH.RepairDatabaseAsync()
    end
end

function handlers.PLAYER_LOGIN()
    loadCharacter()
    fixRealm()
    noteGuild()
    noteRosterSelf()
    ns.Theme.Load()
    ns.Cooldowns.Queue()
    -- Let the optional skins finish their PLAYER_LOGIN callbacks first.
    C_Timer.After(0, ns.CooldownPanel.Restore)
    attachAuctionator(function(_, isFull)
        ns.Refresh()
        if isFull and ns.AuctionSync then
            ns.AuctionSync.AnnounceScan()
        end
    end)
    if ns.Minimap then ns.Minimap.Init() end
    if ns.GuildTab then ns.GuildTab.Init() end
    if ns.Mail then ns.Mail.Init() end
    if ns.SettingsPanel then ns.SettingsPanel.Init() end
    C_Timer.After(5, fixRealm)
    ns.Sync.RequestRoster()
    -- Give the guild roster and realm name a moment before saying hello.
    C_Timer.After(10, function()
        noteGuild()
        noteRosterSelf()
        if not IsInGuild() then
            ns.AdoptLegacy(nil)
        end
        -- Update professions/skills before sending the login hello so our
        -- digest and any immediate sync never advertise stale data.
        local changed = ns.Scanner.QuietRun(true)
        ns.Cooldowns.Update(nil, true)
        if changed then
            if ns.db.settings.debug then
                ns.Print("updated professions without the profession window")
            end
            ns.Refresh()
        end
        helloReady = true
        ns.Sync.EnsureHello()
        if changed then
            ns.Sync.Announce()
        end
        -- Passive background AH sync for Auctionator users after recipe hello settles.
        C_Timer.After(15, function()
            if ns.AuctionSync then
                ns.AuctionSync.PassiveCheck()
            end
        end)
    end)
end

function handlers.CHAT_MSG_ADDON(prefix, text, channel, sender)
    ns.Sync.OnMessage(prefix, text, channel, sender)
    if ns.AuctionSync then
        ns.AuctionSync.OnMessage(prefix, text, channel, sender)
    end
end

function handlers.PLAYER_ENTERING_WORLD()
    fixRealm()
    ns.Cooldowns.Queue()
    attachAuctionator()
end

function handlers.AUCTION_HOUSE_SHOW()
    attachAuctionator()
end

function handlers.PLAYER_GUILD_UPDATE()
    noteGuild()
    noteRosterSelf()
    if ns.GuildTab then ns.GuildTab.Update() end
    if ns.Mail then ns.Mail.Update() end
    if helloReady then
        ns.Sync.EnsureHello() -- joined a guild mid-session
    end
    ns.Refresh()
end

local rosterPending = false
function handlers.GUILD_ROSTER_UPDATE()
    noteGuild()
    noteRosterSelf()
    if helloReady then
        ns.Sync.EnsureHello()
    end
    if not rosterPending then
        rosterPending = true
        C_Timer.After(0.5, function()
            rosterPending = false
            ns.Window.Refresh()
        end)
    end
end

-- Quest titles (recipe sources) load on demand.
function handlers.TRACKED_RECIPE_UPDATE()
    ns.Window.TrackingChanged()
end

function handlers.QUEST_DATA_LOAD_RESULT()
    ns.Window.ItemDataArrived()
end

function handlers.GET_ITEM_INFO_RECEIVED(itemID, success)
    ns.Window.ItemDataArrived(itemID, success)
    if ns.Mail then ns.Mail.OnItemData() end
end

-- C_Item.RequestLoadItemDataByID notifies via ITEM_DATA_LOAD_RESULT rather
-- than GET_ITEM_INFO_RECEIVED.
function handlers.ITEM_DATA_LOAD_RESULT(itemID, success)
    ns.Window.ItemDataArrived(itemID, success)
    if ns.Mail then ns.Mail.OnItemData() end
end

function handlers.MAIL_SHOW()
    if ns.Mail then ns.Mail.OnMailShow() end
end

function handlers.MAIL_CLOSED()
    if ns.Mail then ns.Mail.OnMailClosed() end
end

function handlers.MAIL_SEND_SUCCESS()
    if ns.Mail then ns.Mail.OnMailSent() end
end

function handlers.MAIL_SEND_INFO_UPDATE()
    if ns.Mail then ns.Mail.OnMailChanged() end
end

function handlers.BAG_UPDATE_DELAYED()
    ns.Cooldowns.Queue(helloReady)
    if ns.Mail then ns.Mail.OnBagUpdate() end
end

function handlers.SPELLS_CHANGED()
    ns.Cooldowns.Queue(helloReady)
end

function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, _, spellID)
    if unit == "player" then ns.Cooldowns.Cast(spellID) end
end

function handlers.SPELL_UPDATE_COOLDOWN()
    ns.Cooldowns.Queue()
end
handlers.BAG_UPDATE_COOLDOWN = handlers.SPELL_UPDATE_COOLDOWN
handlers.PLAYER_REGEN_ENABLED = ns.Cooldowns.Resume

-- A recipe learned: scan catalog for newly learned recipes without the window.
-- A skill change alone only checks skill/maxSkill (unless a new profession appeared).
function handlers.NEW_RECIPE_LEARNED()
    ns.Cooldowns.Queue()
    if helloReady then
        ns.Scanner.QuietQueue(2, false)
    end
end

function handlers.SKILL_LINES_CHANGED()
    if helloReady then
        ns.Scanner.QuietQueue(2, true)
    end
end

handlers.TRADE_SKILL_SHOW = function() ns.Scanner.Queue() end
handlers.TRADE_SKILL_LIST_UPDATE = handlers.TRADE_SKILL_SHOW
handlers.TRADE_SKILL_DATA_SOURCE_CHANGED = handlers.TRADE_SKILL_SHOW

for event in pairs(handlers) do
    if event == "UNIT_SPELLCAST_SUCCEEDED" and events.RegisterUnitEvent then
        pcall(events.RegisterUnitEvent, events, event, "player")
    else
        pcall(events.RegisterEvent, events, event) -- some events don't exist on every client
    end
end
events:SetScript("OnEvent", function(_, event, ...)
    handlers[event](...)
end)

-- Slash command -------------------------------------------------------------

local HELP = {
    "/marketplace (or /mkt) - open the browser",
    "/mkt ah - open the Auction House prices tab",
    "/mkt cooldowns (or /mkt cd) - expand or fold the cooldown list beside its icon",
    "/mkt settings - open Marketplace settings",
    "/mkt status - what Marketplace knows about this character's professions",
    "/mkt guild - guildmates' professions received so far",
    "/mkt tooltips - show / hide guild crafters on item and pattern tooltips",
    "/mkt minimap - show / hide the minimap button",
    "/mkt debug - show / hide guild sync activity in chat",
    "/mkt probe - check which profession and messaging APIs this client has",
    "/mkt probe trade - with a profession window open, save its recipe data for development",
    "/mkt probe ah - save Auctionator API/database structure for development",
}

local COMMANDS = {
    [""] = function() ns.Window.Toggle() end,
    ah = function() ns.Window.ShowAuctions() end,
    cooldowns = function() ns.CooldownPanel.Toggle() end,
    cd = function() ns.CooldownPanel.Toggle() end,
    settings = function() if ns.SettingsPanel then ns.SettingsPanel.Open() end end,
    options = function() if ns.SettingsPanel then ns.SettingsPanel.Open() end end,
    status = function() ns.Print("Professions: " .. professionSummary(ns.char)) end,
    guild = function()
        for _, line in ipairs(ns.Sync.Report()) do
            ns.Print(line)
        end
    end,
    tooltips = function()
        ns.db.settings.tooltips = not ns.db.settings.tooltips
        if ns.SettingsPanel then ns.SettingsPanel.Refresh() end
        ns.Print("Item tooltips " .. (ns.db.settings.tooltips and "on" or "off") .. ".")
    end,
    minimap = function() ns.ToggleMinimapButton() end,
    debug = function()
        ns.db.settings.debug = not ns.db.settings.debug
        if ns.SettingsPanel then ns.SettingsPanel.Refresh() end
        ns.Print("Sync debug output " .. (ns.db.settings.debug and "on" or "off") .. ".")
    end,
    probe = function(args)
        if args == "trade" then
            ns.Probe.Trade()
        elseif args == "resolve" then
            ns.Probe.Resolve()
        elseif args == "ah" then
            ns.Probe.AH()
        else
            ns.Probe.Run()
        end
    end,
}

SLASH_MARKETPLACE1, SLASH_MARKETPLACE2 = "/marketplace", "/mkt"
SlashCmdList.MARKETPLACE = function(input)
    local command, args = input:match("^%s*(%S*)%s*(.-)%s*$")
    local handler = COMMANDS[command:lower()]
    if handler then
        handler(args)
    else
        for _, line in ipairs(HELP) do
            ns.Print(line)
        end
    end
end
