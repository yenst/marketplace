local _, ns = ...

-- Catalog lookups, recipe source text and item tooltip models.
local Data = ns.Data

-- Where to learn a recipe ------------------------------------------------------

-- Catalog entries by recipe ID: { [recipeID] = { entry, prof } }.
function Data.CatalogIndex(catalog)
    local index = {}
    for profID, entries in pairs(catalog or {}) do
        for recipeID, entry in pairs(entries) do
            index[recipeID] = { entry = entry, prof = profID }
        end
    end
    return index
end

local FACTION_CODE = { Alliance = "A", Horde = "H" }

-- Zone names for a list of { area, faction } (or quest { id, area, faction })
-- usable by the player's faction, without repeats.
local function zones(locations, faction, areaIndex, lookup)
    local out, seen = {}, {}
    for _, loc in ipairs(locations or {}) do
        local side = loc[areaIndex + 1]
        if not side or side == faction then
            local name = lookup.zone(loc[areaIndex])
            if name and name ~= "" and not seen[name] then
                seen[name] = true
                out[#out + 1] = name
            end
        end
    end
    return out
end

local function vendorSourceText(entry, side, lookup)
    local where = zones(entry.v, side, 1, lookup)
    local text
    if #where > 0 then
        text = "Sold in " .. table.concat(where, ", ")
    elseif entry.v then
        text = "Sold by the other faction"
    else
        text = "Sold by a vendor"
    end
    if entry.mf then
        text = text .. " · " .. lookup.favor(entry.mf)
    end
    return text
end

local function questSourceText(entry, side, lookup)
    local parts = {}
    for _, quest in ipairs(entry.q or {}) do
        if not quest[3] or quest[3] == side then
            local title = lookup.quest(quest[1]) or "A quest"
            local zone = quest[2] and quest[2] > 0 and lookup.zone(quest[2])
            parts[#parts + 1] = zone and zone ~= "" and (title .. " in " .. zone) or title
        end
    end
    return #parts > 0 and table.concat(parts, "; ") or "A quest for the other faction"
end

-- Lines saying where a recipe is learned, from its catalog entry.
--   faction = "Alliance" | "Horde"
--   lookup = { zone(areaID), quest(questID), factionName(id), standing(n),
--              money(copper), favor(n) } -> text or nil
-- Returns { { label, text } } (label: "Trainer", "Vendor", …).
function Data.Sources(entry, faction, lookup)
    if not entry then
        return {}
    end
    local side = FACTION_CODE[faction]
    local lines = {}
    local function add(label, text)
        lines[#lines + 1] = { label = label, text = text or "" }
    end
    if entry.side and entry.side ~= side then
        add("Faction", (entry.side == "A" and "Alliance" or "Horde") .. " only")
    end
    local src = entry.src or ""
    if src:find("a", 1, true) then add("Known", "Every crafter starts with it") end
    if src:find("t", 1, true) then add("Trainer", entry.cost and lookup.money(entry.cost) or "") end
    if src:find("v", 1, true) then add("Vendor", vendorSourceText(entry, side, lookup)) end
    if src:find("q", 1, true) then add("Quest", questSourceText(entry, side, lookup)) end
    if src:find("d", 1, true) then add("Drop", "Dropped by monsters") end
    if src:find("c", 1, true) then add("Crafted", "Made by another profession") end
    if src:find("w", 1, true) then add("World", "Found in the world") end
    for i = 1, #(entry.rep or {}), 2 do
        local name = lookup.factionName(entry.rep[i])
        if name then
            add("Reputation", "Needs " .. lookup.standing(entry.rep[i + 1]) .. " with " .. name)
        end
    end
    if #lines == 0 then
        add("Source", "Unknown")
    end
    return lines
end

-- Pattern tooltips ---------------------------------------------------------------

-- Recipe items (patterns, plans, …) to the recipe they teach:
-- { [itemID] = { recipe = recipeID, prof, skill, bound } }.
function Data.PatternIndex(catalog)
    local index = {}
    for profID, entries in pairs(catalog or {}) do
        for recipeID, entry in pairs(entries) do
            if entry.t and not index[entry.t] then
                index[entry.t] = { recipe = recipeID, prof = profID, skill = entry.s or 0, bound = entry.b == 1 or nil }
            end
        end
    end
    return index
end

-- Who knows a recipe, who has the profession at the skill it needs but
-- hasn't learned it, and who has the profession below that skill: three
-- lists of { name, skill, class, state }, by name (the last by skill, highest
-- first).
--   recipe = Data.Index entry (or nil), crafters = Data.Crafters list
function Data.PatternPeople(recipe, crafters, prof, skill)
    local known, canLearn, tooLow, knows = {}, {}, {}, {}
    for _, c in ipairs(recipe and recipe.crafters or {}) do
        knows[c.key] = true
        local p = c.professions and c.professions[prof]
        known[#known + 1] = { name = c.name, skill = p and p.skill, class = c.class, state = c.state }
    end
    for _, c in ipairs(crafters or {}) do
        local p = c.professions and c.professions[prof]
        if p and not knows[c.key] then
            local person = { name = c.name, skill = p.skill, class = c.class, state = c.state }
            if (p.skill or 0) >= (skill or 0) then
                canLearn[#canLearn + 1] = person
            else
                tooLow[#tooLow + 1] = person
            end
        end
    end
    local byName = function(a, b) return a.name < b.name end
    table.sort(known, byName)
    table.sort(canLearn, byName)
    table.sort(tooLow, function(a, b)
        if (a.skill or 0) ~= (b.skill or 0) then
            return (a.skill or 0) > (b.skill or 0)
        end
        return a.name < b.name
    end)
    return known, canLearn, tooLow
end

-- Crafted item tooltips ----------------------------------------------------------

-- Items to the recipes that make them: { [itemID] = { recipeID, ... } }.
function Data.CraftedIndex(catalog)
    local index = {}
    for _, entries in pairs(catalog or {}) do
        for recipeID, entry in pairs(entries) do
            if entry.c then
                index[entry.c] = index[entry.c] or {}
                table.insert(index[entry.c], recipeID)
            end
        end
    end
    for _, list in pairs(index) do
        table.sort(list)
    end
    return index
end

-- Everyone who knows one of the recipes, online first, then by name:
-- { { name, skill, class, state, offline } }.
--   recipeIDs = a Data.CraftedIndex entry, recipes = Data.Index recipes
function Data.Makers(recipeIDs, recipes)
    local list, seen = {}, {}
    for _, id in ipairs(recipeIDs or {}) do
        local r = recipes[id]
        for _, c in ipairs(r and r.crafters or {}) do
            if not seen[c.key] then
                seen[c.key] = true
                local p = c.professions and c.professions[r.prof]
                list[#list + 1] = { name = c.name, skill = p and p.skill, class = c.class, state = c.state, offline = not Data.IsOnline(c.state) }
            end
        end
    end
    table.sort(list, function(a, b)
        if a.offline ~= b.offline then
            return b.offline
        end
        return a.name < b.name
    end)
    return list
end
