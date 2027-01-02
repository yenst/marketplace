local _, ns = ...

-- One row per crafter and cooldown. Both views use the same favorite keys,
-- presentation order and ready counts, with independent filters and scrolling.
local Cooldowns, Data = ns.Cooldowns, ns.Data
local MINUTE, HOUR, DAY = 60, 3600, 86400
local REPORT_LIFETIME = 7 * DAY
local UNKNOWN_ICON = 134400
local TRANSMUTE_ICON = 134459
local OTHER = "Other cooldowns"

function Cooldowns.TimeText(seconds)
    if seconds <= 0 then return "Ready" end
    seconds = math.ceil(seconds)
    if seconds >= DAY then
        return string.format("%dd %dh", math.floor(seconds / DAY), math.floor(seconds / HOUR) % 24)
    end
    if seconds >= HOUR then
        return string.format("%dh %dm", math.floor(seconds / HOUR), math.floor(seconds / MINUTE) % 60)
    end
    if seconds >= MINUTE then
        return string.format("%dm %ds", math.floor(seconds / MINUTE), seconds % 60)
    end
    return seconds .. "s"
end

-- Guild messages carry IDs only. Resolve names in the local client, including
-- non-recipe spells and tools that have no entry in the recipe catalog.
local function describe(key, cd)
    if key == Cooldowns.TRANSMUTE then
        return { name = "Shared transmute", icon = TRANSMUTE_ICON, keywords = "alchemy arcanite" }
    end
    local id = cd.id
    if cd.item then
        local icon = C_Item and C_Item.GetItemIconByID or GetItemIcon
        local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
        if name == "" then name = nil end
        return { name = name or Cooldowns.ITEMS[id], icon = icon and icon(id) or UNKNOWN_ICON }
    end
    local known = Cooldowns.SPELLS[id] or {}
    local meta = Cooldowns.IsRecipe(cd) and ns.Scanner.Meta(id) or {}
    local name = meta.name or (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id))
    if name == "" then name = nil end
    local icon = known.icon or meta.icon or (C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(id))
    return { name = name or known.name or ("Recipe " .. id), icon = icon or UNKNOWN_ICON }
end

local function matches(crafter, info, query)
    return query == "" or crafter.name:lower():find(query, 1, true)
        or info.name:lower():find(query, 1, true)
        or (info.keywords and info.keywords:find(query, 1, true))
end

local function addTimer(result, crafter, key, cd)
    local now = result.now
    -- Do not keep showing "Ready" forever for a member who stopped sharing.
    -- A reported running timer stays visible until at least its end.
    if crafter.updated then
        local expires = math.max(crafter.updated + REPORT_LIFETIME, cd.readyAt)
        if expires <= now then return end
        result.nextChange = math.min(result.nextChange, expires)
    end
    local info = result.labels[key] or describe(key, cd)
    result.labels[key] = info
    if not matches(crafter, info, result.query) then return end
    local favorite = result.favorites[key] == true
    local group = favorite and result.pinned or result.other
    local left = math.max(0, cd.readyAt - now)
    group[#group + 1] = {
        key = key, cd = cd, crafter = crafter, name = info.name, icon = info.icon,
        left = left, favorite = favorite,
    }
    result.total = result.total + 1
    if left == 0 then
        result.ready = result.ready + 1
    else
        result.nextChange = math.min(result.nextChange, cd.readyAt)
    end
end

local function addCrafter(result, crafter, filter)
    if filter.member and filter.member ~= crafter.key then return end
    if filter.onlineOnly and not Data.IsOnline(crafter.state) then return end
    if filter.mine and not crafter.mine then return end
    for key, cd in pairs(crafter.cooldowns) do
        addTimer(result, crafter, key, cd)
    end
end

local function before(a, b)
    if a.left ~= b.left then return a.left < b.left end
    local first, second = a.crafter, b.crafter
    if first.state ~= second.state then
        return Data.STATE_ORDER[first.state] < Data.STATE_ORDER[second.state]
    end
    if a.name ~= b.name then return a.name < b.name end
    if first.name ~= second.name then return first.name < second.name end
    if first.key ~= second.key then return first.key < second.key end
    return a.key < b.key
end

local function appendGroup(rows, group, title, collapsed)
    if #group == 0 then return end
    if title then
        local closed = collapsed and collapsed[title]
        rows[#rows + 1] = { header = true, name = title, count = #group, collapsed = closed }
        if closed then return end
    end
    table.sort(group, before)
    for _, row in ipairs(group) do rows[#rows + 1] = row end
end

-- ctx = BrowserData.GuildContext(), filter = { query?, member?, onlineOnly?,
-- mine?, collapsed? }, favorites = { [craft key] = true }. Returns { rows,
-- ready, total, nextChange } with the next absolute time requiring a re-sort.
function Cooldowns.List(ctx, filter, favorites, now)
    local result = {
        now = now, query = (filter.query or ""):lower():match("^%s*(.-)%s*$"), favorites = favorites,
        pinned = {}, other = {}, labels = {}, ready = 0, total = 0, nextChange = math.huge,
    }
    for _, crafter in ipairs(Data.Crafters(ctx, "cooldowns")) do
        addCrafter(result, crafter, filter)
    end
    local rows = {}
    local collapsed
    if result.query == "" then collapsed = filter.collapsed end
    appendGroup(rows, result.pinned, Data.FAVORITES, collapsed)
    local title
    if #result.pinned > 0 then title = OTHER end
    appendGroup(rows, result.other, title, collapsed)
    return { rows = rows, ready = result.ready, total = result.total, nextChange = result.nextChange }
end
