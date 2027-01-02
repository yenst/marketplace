local _, ns = ...

-- Owner-only snapshots on the paced Marketplace guild channel. Timers change
-- independently of recipe hashes, and an item owner may have no recipes at all.
-- K:1:<server stamp>:<part>/<total>:r18560=<readyAt>,i15846=0,...
-- An empty complete snapshot withdraws all timers. Older clients ignore K.
local Sync, Cooldowns = ns.Sync, ns.Cooldowns
local CooldownSync = {}
ns.CooldownSync = CooldownSync

local VERSION = "1"
local PREFIX = "K:" .. VERSION .. ":"
local PART_PLACEHOLDER = "00/00:"
local MAX_PARTS = 16
local MAX_ID = 9999999
local MAX_CLOCK_SKEW = 300
local MAX_DURATION = 30 * 86400
local TAG = "@cooldowns"
CooldownSync.REQUEST = VERSION .. ":?"
local incoming = {}

-- { [craft key] = { id, item?, readyAt } } -> ordered guild message lines.
function CooldownSync.Encode(cooldowns, stamp)
    local entries, lines = {}, {}
    for _, key in ipairs(Sync.SortedKeys(cooldowns)) do
        local cd = cooldowns[key]
        local kind = cd.item and "i" or "r"
        entries[#entries + 1] = kind .. cd.id .. "=" .. cd.readyAt
    end
    local prefix = PREFIX .. stamp .. ":"
    local head = prefix .. PART_PLACEHOLDER
    Sync.Chunk(lines, head, entries, ",")
    if #lines > MAX_PARTS then return {} end
    if #lines == 0 then lines[1] = head end
    for i, line in ipairs(lines) do
        lines[i] = prefix .. i .. "/" .. #lines .. ":" .. line:sub(#head + 1)
    end
    return lines
end

function CooldownSync.Send()
    local char = ns.char
    if not (char and char.cooldowns and Sync.GuildData() and Sync.helloGuild) then return end
    -- Several inventory and spell changes can land in the same server second.
    local stamp = math.max(ns.Now(), (char.cooldownStamp or 0) + 1)
    char.cooldownStamp = stamp
    Sync.CancelTag(TAG)
    for _, line in ipairs(CooldownSync.Encode(char.cooldowns, stamp)) do
        Sync.Send(Sync.PREFIX, line, "GUILD", true, TAG)
    end
end

local function parseEntry(token, stamp, result)
    local kind, id, readyAt = token:match("^([ri])([1-9]%d*)=(%d+)$")
    if not id then return false end
    id, readyAt = tonumber(id), tonumber(readyAt)
    if id > MAX_ID or readyAt > stamp + MAX_DURATION then return false end
    local item = kind == "i"
    local key = Cooldowns.Key(id, item)
    if not key or result[key] then return false end
    result[key] = { id = id, item = item, readyAt = readyAt }
    return true
end

local function decode(snapshot)
    local result = {}
    for i = 1, snapshot.total do
        local part = snapshot.parts[i]
        if part == "" and snapshot.total == 1 then return result end
        for token in (part .. ","):gmatch("([^,]*),") do
            if not parseEntry(token, snapshot.stamp, result) then return end
        end
    end
    return result
end

-- Keep only the newest in-flight snapshot per sender. A lost, duplicate or
-- malformed part must never clear the previous complete set of timers.
local function collect(sender, stamp, index, total, body)
    local snapshot = incoming[sender]
    if not snapshot or stamp > snapshot.stamp then
        snapshot = { stamp = stamp, total = total, parts = {}, count = 0 }
        incoming[sender] = snapshot
    end
    if stamp ~= snapshot.stamp or total ~= snapshot.total or snapshot.parts[index] then return end
    snapshot.parts[index] = body
    snapshot.count = snapshot.count + 1
    if snapshot.count == total then
        incoming[sender] = nil
        return decode(snapshot)
    end
end

-- Sync.OnMessage has already checked the channel, sender and current guild.
-- Only the message sender can replace their own cooldowns.
function CooldownSync.Receive(guild, sender, rest)
    if not guild or #rest + 2 > Sync.MAX_LINE then return end
    local version, stamp, index, total, body = rest:match("^(%d+):(%d+):(%d+)/(%d+):(.*)$")
    if version ~= VERSION then return end
    stamp, index, total = tonumber(stamp), tonumber(index), tonumber(total)
    if total > MAX_PARTS or index < 1 or index > total then return end
    local now = ns.Now()
    if stamp > now + MAX_CLOCK_SKEW or stamp < now - MAX_DURATION then return end
    local guilds = ns.db.guildCooldowns
    local data = guilds[guild] or {}
    -- Forever can add or omit the realm suffix between reports. A newer
    -- withdrawal must replace both spellings of the same full character name.
    local owner = ns.Data.ShortName(sender)
    if data[owner] and data[owner].updated >= stamp then return end
    local timers = collect(owner, stamp, index, total, body)
    if not timers then return end
    data[owner] = { cooldowns = timers, updated = stamp, sender = sender }
    guilds[guild] = data
    if Cooldowns.OnChange then Cooldowns.OnChange() end
end

function CooldownSync.Reset()
    incoming = {}
end
