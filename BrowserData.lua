local _, ns = ...

-- Game lookups shared by the recipe browser, guild panel and tooltip model.
local Data = ns.Data
local BrowserData = {}
ns.BrowserData = BrowserData

-- The classic crafting professions, named the way the client names them.
-- (GetAllProfessionTradeSkillLines on Forever returns several skill lines per
-- profession plus gathering ones, so it isn't used for the tabs.)
function BrowserData.Professions()
    local T = C_TradeSkillUI
    local list = {}
    for _, p in ipairs(Data.KNOWN_PROFESSIONS) do
        local info = T and T.GetProfessionInfoBySkillLineID and T.GetProfessionInfoBySkillLineID(p.id)
        local name = info and info.professionName
        list[#list + 1] = { id = p.id, name = (name and name ~= "") and name or p.name }
    end
    return list
end

local function rosterLastOnline(index)
    if not GetGuildRosterLastOnline then
        return nil
    end
    local years, months, days, hours = GetGuildRosterLastOnline(index)
    if not years then
        return nil
    end
    return (((years * 365 + months * 30 + days) * 24) + hours) * 3600
end

-- Roster by short name: { online, class, lastOnline (seconds ago) }.
local function readRoster()
    local roster, size = {}, 0
    if not IsInGuild() or not GetNumGuildMembers then
        return roster, 0
    end
    local myGuid = UnitGUID and UnitGUID("player")
    for i = 1, GetNumGuildMembers() do
        local name, _, _, _, _, _, _, _, isOnline, _, classFile, _, _, _, _, _, guid = GetGuildRosterInfo(i)
        if name then
            size = size + 1
            local short = Data.ShortName(name)
            if myGuid and guid and guid == myGuid and ns.char and not ns.char.rosterName then
                ns.char.rosterName = short
            end
            local ago = not isOnline and rosterLastOnline(i) or nil
            roster[short] = { online = isOnline, class = classFile, lastOnline = ago }
        end
    end
    return roster, size
end

-- Personal timers can outlive a guild change. Keep these alts out of the
-- guild index and away from the current roster's same-named characters.
local function otherAlt(key, char)
    local name = ns.Data.ShortName(char.fullName or char.rosterName or char.name)
    local realm = char.realm
    if realm and realm ~= "" and ns.char and realm ~= ns.char.realm then
        name = name .. "-" .. realm
    end
    return {
        key = key, name = name, class = char.class, state = "offline",
        mine = true, cooldowns = char.cooldowns,
    }
end

-- Returns the current guild, roster, own characters and sender-indexed data
-- for Data.Crafters. otherAlts contains local timer owners outside the guild,
-- used only by the standalone tracker and its icon.
function BrowserData.GuildContext()
    local guild = IsInGuild() and GetGuildInfo and GetGuildInfo("player")
    if guild == "" then guild = nil end
    local roster, size = readRoster()
    local own, otherAlts = {}, {}
    for k, c in pairs(ns.db.chars) do
        if c == ns.char or (guild and c.guild == guild) then
            local full = c.fullName or c.rosterName
            own[#own + 1] = {
                key = not full and k or nil, name = full or c.name, class = c.class,
                professions = c.professions, cooldowns = c.cooldowns, current = c == ns.char, partial = not full,
            }
        elseif c.cooldowns and next(c.cooldowns) then
            otherAlts[#otherAlts + 1] = otherAlt(k, c)
        end
    end
    return {
        guild = guild,
        own = own,
        otherAlts = otherAlts,
        guildData = guild and ns.db.guilds[guild] or {},
        guildCooldowns = guild and ns.db.guildCooldowns[guild] or {},
        roster = roster,
        seen = ns.Sync.seen,
        trustRoster = ns.Sync.Members() ~= nil,
    }, size
end

-- Rebuilds the given window model's guild context, crafters and recipe index.
function BrowserData.Gather(model)
    local guildCtx, size = BrowserData.GuildContext()
    local crafters = Data.Crafters(guildCtx)
    model.guildCtx, model.crafters, model.rosterSize = guildCtx, crafters, size
    local names = {}
    for _, p in ipairs(BrowserData.Professions()) do
        names[p.id] = p.name
    end
    model.recipes, model.professions = Data.Index(crafters, ns.RecipeDB, names)
    model.builtAt = GetTime and GetTime() or time()
end

-- Where a recipe is learned: game lookups for Data.Sources.
local MERCHANTS_FAVOR = 3402
local STANDINGS = { "Hated", "Hostile", "Unfriendly", "Neutral", "Friendly", "Honored", "Revered", "Exalted" }
BrowserData.SourceLookup = {
    zone = function(area)
        return C_Map and C_Map.GetAreaInfo and C_Map.GetAreaInfo(area)
    end,
    quest = function(id)
        local title = C_QuestLog and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(id)
        if not title and C_QuestLog and C_QuestLog.RequestLoadQuestByID then
            C_QuestLog.RequestLoadQuestByID(id)
        end
        return title
    end,
    factionName = function(id)
        if C_Reputation and C_Reputation.GetFactionDataByID then
            local data = C_Reputation.GetFactionDataByID(id)
            if data and data.name then
                return data.name
            end
        end
        return GetFactionInfoByID and (GetFactionInfoByID(id))
    end,
    standing = function(n)
        return _G["FACTION_STANDING_LABEL" .. n] or STANDINGS[n] or ("Standing " .. n)
    end,
    money = function(copper)
        return ns.Coins(copper)
    end,
    favor = function(n)
        local info = C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo and C_CurrencyInfo.GetCurrencyInfo(MERCHANTS_FAVOR)
        local icon = info and info.iconFileID and ("|T" .. info.iconFileID .. ":12:12|t ") or ""
        return n .. " " .. icon .. (info and info.name or "Merchant's Favor")
    end,
}
