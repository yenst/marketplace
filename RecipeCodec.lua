local _, ns = ...

-- Recipe wire encoding, guild digests, and the shared integer and hash primitives.
local Sync = {}
ns.Sync = Sync

Sync.PREFIX = "Marketplace"
Sync.VERSION = "2"
Sync.BUCKETS = 16
Sync.MAX_LINE = 250

-- Codec ---------------------------------------------------------------------

local function sortedKeys(t)
    local keys = {}
    for k in pairs(t or {}) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    return keys
end

Sync.SortedKeys = sortedKeys

-- Names travel inside ':'/';'/'='/',' separated lines.
local function clean(text)
    return (tostring(text or ""):gsub("[:;=,]", " "))
end

local strByte = string.byte

Sync.DJB2_INIT = 5381

-- Advances a running djb2 hash over text; start with Sync.DJB2_INIT.
function Sync.Djb2Step(h, text)
    for i = 1, #text do
        h = (h * 33 + strByte(text, i)) % 4294967296
    end
    return h
end

-- 8 hex digit fingerprint of a string.
function Sync.Djb2(text)
    return string.format("%08x", Sync.Djb2Step(Sync.DJB2_INIT, text))
end

-- Fingerprint of what's shared: professions, max skill, recipe and category
-- IDs. The current skill is left out, so levelling alone doesn't resend a
-- copy; it travels along with the next real change.
function Sync.Hash(professions)
    local parts = {}
    for _, id in ipairs(sortedKeys(professions)) do
        local p = professions[id]
        parts[#parts + 1] = id .. "/" .. (p.maxSkill or 0)
        for _, recipe in ipairs(sortedKeys(p.recipes)) do
            parts[#parts + 1] = tostring(recipe)
        end
        parts[#parts + 1] = "c"
        for _, cat in ipairs(sortedKeys(p.categories)) do
            parts[#parts + 1] = tostring(cat)
        end
    end
    return Sync.Djb2(table.concat(parts, ","))
end

-- Whether copy a (hash, stamp) beats copy b: newer stamp, ties by hash so
-- every client picks the same one.
function Sync.Newer(a, b)
    if a.stamp ~= b.stamp then
        return a.stamp > b.stamp
    end
    return a.hash > b.hash
end

-- Only professions with something to craft are shared (not Fishing etc.).
function Sync.Shareable(professions)
    local out = {}
    for id, p in pairs(professions or {}) do
        if next(p.recipes or {}) then
            out[id] = p
        end
    end
    return out
end

-- Latest scan time in a set of professions: the stamp of copies saved
-- before stamps were sent.
function Sync.Stamp(professions)
    local stamp = 0
    for _, p in pairs(professions or {}) do
        stamp = math.max(stamp, p.scannedAt or 0)
    end
    return stamp
end

-- Appends "<head><item><sep><item>…" lines, each at most MAX_LINE bytes.
function Sync.Chunk(lines, head, items, sep)
    local line, count = head, 0
    for _, item in ipairs(items) do
        if count > 0 and #line + #sep + #item > Sync.MAX_LINE then
            lines[#lines + 1] = line
            line, count = head, 0
        end
        line = line .. (count > 0 and sep or "") .. item
        count = count + 1
    end
    if count > 0 then
        lines[#lines + 1] = line
    end
end

-- Numbers as 5 bits per character, low bits first; characters 32-63 of the
-- alphabet mean "more follows".
local ALPHA = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
local DIGIT = {}
for i = 1, #ALPHA do
    DIGIT[ALPHA:sub(i, i)] = i - 1
end

function Sync.PackInt(n)
    local out = {}
    repeat
        local d = n % 32
        n = (n - d) / 32
        local v = d + (n > 0 and 32 or 0)
        out[#out + 1] = ALPHA:sub(v + 1, v + 1)
    until n == 0
    return table.concat(out)
end

-- Returns the number at pos and the position after it, or nil.
function Sync.UnpackInt(text, pos)
    local n, mul = 0, 1
    while true do
        local v = DIGIT[text:sub(pos, pos)]
        if not v then
            return nil
        end
        pos = pos + 1
        n = n + (v % 32) * mul
        if v < 32 then
            return n, pos
        end
        mul = mul * 32
    end
end

local GROUP = 16 -- recipes per packed group: small, so lines fill up

-- One profession's recipes as packed groups: category, count, ID deltas.
local function packRecipes(recipes)
    local byCat = {}
    for id, cat in pairs(recipes) do
        byCat[cat] = byCat[cat] or {}
        table.insert(byCat[cat], id)
    end
    local groups = {}
    for _, cat in ipairs(sortedKeys(byCat)) do
        local ids = byCat[cat]
        table.sort(ids)
        for first = 1, #ids, GROUP do
            local last = math.min(first + GROUP - 1, #ids)
            local out, prev = { Sync.PackInt(cat), Sync.PackInt(last - first + 1) }, 0
            for i = first, last do
                out[#out + 1] = Sync.PackInt(ids[i] - prev)
                prev = ids[i]
            end
            groups[#groups + 1] = table.concat(out)
        end
    end
    return groups
end

local function unpackRecipes(text, into)
    local pos = 1
    while pos <= #text do
        local cat, count
        cat, pos = Sync.UnpackInt(text, pos)
        if not cat then return end
        count, pos = Sync.UnpackInt(text, pos)
        if not count then return end
        local prev = 0
        for _ = 1, count do
            local delta
            delta, pos = Sync.UnpackInt(text, pos)
            if not delta then return end
            prev = prev + delta
            into[prev] = cat
        end
    end
end

-- owner: set when relaying someone else's recipes.
function Sync.Encode(professions, owner, stamp)
    local hash = Sync.Hash(professions)
    stamp = stamp or Sync.Stamp(professions)
    local lines = { string.format("B:%s:%s:%d:%s", Sync.VERSION, hash, stamp, owner or "") }
    for _, id in ipairs(sortedKeys(professions)) do
        local p = professions[id]
        lines[#lines + 1] = string.format("P:%d:%d:%d:%s", id, p.skill or 0, p.maxSkill or 0, clean(p.name):sub(1, 60))
        local cats = {}
        for _, cat in ipairs(sortedKeys(p.categories)) do
            local c = p.categories[cat]
            cats[#cats + 1] = cat .. "=" .. (c.parent or 0) .. "=" .. clean(c.name):sub(1, 60)
        end
        Sync.Chunk(lines, "C:" .. id .. ":", cats, ";")
        Sync.Chunk(lines, "I:" .. id .. ":", packRecipes(p.recipes or {}), "")
    end
    lines[#lines + 1] = "E:" .. hash
    return lines, hash
end

-- Parses a copy's first line: hash, stamp, owner (nil: the sender's own).
function Sync.ParseBegin(line)
    local version, hash, stamp, owner = line:match("^B:(%d+):(%x+):(%d+):(.*)$")
    if version ~= Sync.VERSION then
        return nil
    end
    return hash, tonumber(stamp), owner ~= "" and owner or nil
end

local function decodeProfession(pending, rest)
    local id, skill, maxSkill, name = rest:match("^(%d+):(%d+):(%d+):(.*)$")
    if not id then
        return
    end
    pending.professions[tonumber(id)] = {
        id = tonumber(id), name = name, skill = tonumber(skill), maxSkill = tonumber(maxSkill),
        scannedAt = pending.stamp, recipes = {}, categories = {},
    }
end

local function decodeProfessionChunk(pending, kind, rest)
    local id, list = rest:match("^(%d+):(.*)$")
    local p = id and pending.professions[tonumber(id)]
    if not p then
        return
    end
    if kind == "C" then
        for cat, parent, name in list:gmatch("(%d+)=(%d+)=([^;]*)") do
            p.categories[tonumber(cat)] = { name = name, parent = tonumber(parent) }
        end
    else
        unpackRecipes(list, p.recipes)
    end
end

-- Collects one sender's B…E lines. Feed returns (professions, hash, owner,
-- stamp) once a complete, matching copy has arrived (owner only for a
-- relayed copy); nil otherwise.
function Sync.NewDecoder()
    local pending
    local decoder = {}
    function decoder.Feed(line)
        local kind, rest = line:match("^(%u):(.*)$")
        if kind == "B" then
            local hash, stamp, owner = Sync.ParseBegin(line)
            pending = hash and { hash = hash, stamp = stamp, owner = owner, professions = {} } or nil
        elseif not pending then
            return nil
        elseif kind == "P" then
            decodeProfession(pending, rest)
        elseif kind == "C" or kind == "I" then
            decodeProfessionChunk(pending, kind, rest)
        elseif kind == "E" then
            local done = pending
            pending = nil
            if done and rest == done.hash and Sync.Hash(done.professions) == done.hash then
                return done.professions, done.hash, done.owner, done.stamp
            end
        end
        return nil
    end
    return decoder
end

-- Digests -------------------------------------------------------------------

-- Bucket 0-15 an owner falls in.
function Sync.BucketOf(owner)
    return tonumber(Sync.Djb2(owner):sub(-4), 16) % Sync.BUCKETS
end

-- state = { [owner] = { hash, stamp } } -> 64 hex digits, 4 per bucket.
function Sync.Digest(state)
    local buckets = {}
    for b = 0, Sync.BUCKETS - 1 do
        buckets[b] = {}
    end
    for _, owner in ipairs(sortedKeys(state)) do
        local list = buckets[Sync.BucketOf(owner)]
        list[#list + 1] = owner .. "=" .. state[owner].hash
    end
    local out = {}
    for b = 0, Sync.BUCKETS - 1 do
        out[#out + 1] = #buckets[b] > 0 and Sync.Djb2(table.concat(buckets[b], ",")):sub(1, 4) or "0000"
    end
    return table.concat(out)
end

-- Buckets (0-based) where two digests differ.
function Sync.DiffBuckets(a, b)
    local out = {}
    for i = 0, Sync.BUCKETS - 1 do
        if a:sub(i * 4 + 1, i * 4 + 4) ~= b:sub(i * 4 + 1, i * 4 + 4) then
            out[#out + 1] = i
        end
    end
    return out
end

-- What to do about a bucket list someone posted, against what we hold:
-- wanted = owners whose listed copy is newer or unknown to us;
-- offer = owners where we hold something newer, or that the list lacks.
-- skip(owner) leaves out ourselves and people who left.
function Sync.Compare(list, state, bucket, skip)
    local wanted, offer = {}, {}
    for _, owner in ipairs(sortedKeys(list)) do
        local e, mine = list[owner], state[owner]
        if not (skip and skip(owner)) then
            if not mine or (mine.hash ~= e.hash and Sync.Newer(e, mine)) then
                wanted[#wanted + 1] = owner
            elseif mine.hash ~= e.hash then
                offer[#offer + 1] = owner
            end
        end
    end
    for _, owner in ipairs(sortedKeys(state)) do
        if not list[owner] and Sync.BucketOf(owner) == bucket and not (skip and skip(owner)) then
            offer[#offer + 1] = owner
        end
    end
    return wanted, offer
end
