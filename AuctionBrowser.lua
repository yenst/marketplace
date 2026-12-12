local _, ns = ...

-- Pure sorting, search, favorite ordering and date formatting for the AH tab.
local AH = ns.AH
local DAY_SECONDS = 86400

AH.SORTS = {
    { id = "price_desc", label = "Price: High to Low", buttonLabel = "Sort: Price (high)" },
    { id = "price_asc", label = "Price: Low to High", buttonLabel = "Sort: Price (low)" },
    { id = "name", label = "Name", buttonLabel = "Sort: Name" },
    { id = "age", label = "Age: Newest", buttonLabel = "Sort: Age" },
}

local SORT_BY_ID = {}
for _, info in ipairs(AH.SORTS) do
    SORT_BY_ID[info.id] = info
end

function AH.SortInfo(id)
    return SORT_BY_ID[id]
end

-- Browser model & formatting ------------------------------------------------

-- Human-readable time since a scan timestamp.
function AH.FormatScanAge(scannedAt, nowTime)
    if not scannedAt or scannedAt <= 0 then
        return "never"
    end
    local delta = math.max(0, (nowTime or ns.Now()) - scannedAt)
    if delta < 60 then
        return "just now"
    elseif delta < 3600 then
        return math.floor(delta / 60) .. "m ago"
    elseif delta < DAY_SECONDS then
        return math.floor(delta / 3600) .. "h ago"
    end
    return math.floor(delta / DAY_SECONDS) .. "d ago"
end

function AH.FormatItemAge(days)
    if not days then
        return ""
    end
    if days <= 0 then
        return "Today"
    end
    return days .. "d ago"
end

local function lowerName(entry)
    if entry.nameLower ~= nil then
        return entry.nameLower
    end
    return entry.name and entry.name:lower() or ""
end

local function matchesQuery(entry, needle, checkID)
    if needle == "" then
        return true
    end
    local lowered = lowerName(entry)
    if lowered ~= "" and lowered:find(needle, 1, true) then
        return true
    end
    return checkID and tostring(entry.id):find(needle, 1, true) ~= nil or false
end

-- Return a filtered copy preserving input order so search can reuse a sorted list.
-- entries = { { id, price, age, classID, name, nameLower, craftable }, ... }
-- opts = { query, classID, craftableOnly }
function AH.MatchingItems(entries, opts)
    opts = opts or {}
    local needle = (opts.query or ""):match("^%s*(.-)%s*$"):lower()
    local checkID = needle ~= "" and needle:find("%d") ~= nil
    local wantClass = opts.classID
    local craftOnly = opts.craftableOnly == true
    local out = {}
    for _, e in ipairs(entries or {}) do
        local classOk = wantClass == nil or wantClass == "all" or e.classID == wantClass
        local craftOk = not craftOnly or e.craftable == true
        if classOk and craftOk and matchesQuery(e, needle, checkID) then
            out[#out + 1] = e
        end
    end
    return out
end

local function nameBefore(a, b)
    local na, nb = lowerName(a), lowerName(b)
    if na ~= nb then return na < nb end
    return a.id < b.id
end

-- Merge changed = { [id] = entry } back into a name-sorted list. Only
-- newly resolved names need sorting when a batch of item data arrives.
function AH.MergeItemNames(entries, changed)
    local batch, out = {}, {}
    for _, entry in pairs(changed) do
        batch[#batch + 1] = entry
    end
    table.sort(batch, nameBefore)
    local i = 1
    for _, entry in ipairs(entries) do
        if not changed[entry.id] then
            while batch[i] and nameBefore(batch[i], entry) do
                out[#out + 1] = batch[i]
                i = i + 1
            end
            out[#out + 1] = entry
        end
    end
    for j = i, #batch do
        out[#out + 1] = batch[j]
    end
    return out
end

-- Keep each group's sort order so toggling a favorite never re-sorts the database.
-- favorites = { [itemID] = true }. Reuses entries when there are no favorites.
function AH.PinFavorites(entries, favorites)
    if not favorites or not next(favorites) then return entries end
    local out = {}
    for _, entry in ipairs(entries) do
        if favorites[entry.id] then out[#out + 1] = entry end
    end
    for _, entry in ipairs(entries) do
        if not favorites[entry.id] then out[#out + 1] = entry end
    end
    return out
end

-- Same inputs as MatchingItems plus opts.sort and opts.favorites. Returns a new sorted list.
function AH.FilterItems(entries, opts)
    local out = AH.MatchingItems(entries, opts)
    local sortMode = opts and opts.sort or "price_desc"
    if sortMode == "name" then
        table.sort(out, nameBefore)
        return AH.PinFavorites(out, opts.favorites)
    end
    table.sort(out, function(a, b)
        if sortMode == "price_asc" then
            if a.price ~= b.price then return a.price < b.price end
        elseif sortMode == "age" then
            local aa, ab = a.age or 9999, b.age or 9999
            if aa ~= ab then return aa < ab end
            if a.price ~= b.price then return a.price > b.price end
        else
            if a.price ~= b.price then return a.price > b.price end
        end
        return a.id < b.id
    end)
    return AH.PinFavorites(out, opts and opts.favorites)
end
