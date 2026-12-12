-- Isolated guild sessions with a controllable network queue and server clock.
local guild, clock = "Old Guild", 100
local timers, sent = {}, {}
local env = setmetatable({
    GetGuildInfo = function() return guild end,
    IsInGuild = function() return guild ~= nil end,
    UnitName = function() return "Me" end,
    GetNumGuildMembers = function() return 0 end,
    time = function() return clock end,
    C_Timer = {
        After = function(_, callback) timers[#timers + 1] = callback end,
    },
    C_ChatInfo = {
        SendAddonMessage = function(_, line)
            sent[#sent + 1] = line
            return 0
        end,
    },
}, { __index = _G })
local ns = {
    db = { guilds = {}, settings = {} },
    char = { fullName = "Me" },
    Now = env.time,
    Refresh = function() end,
}
setfenv(assert(loadfile("RecipeCodec.lua")), env)("Marketplace", ns)
setfenv(assert(loadfile("Sync.lua")), env)("Marketplace", ns)
local sync = ns.Sync

local function flush()
    while #timers > 0 do
        table.remove(timers, 1)()
    end
end

local function listAlice(hash)
    local list = "L:2:Me:" .. sync.BucketOf("Alice") .. ":0:Alice=" .. hash .. "=100"
    sync.OnMessage(sync.PREFIX, list, "GUILD", "Bob")
end

sync.EnsureHello()
flush()
sync.GuildData().Alice = { professions = {}, hash = "00000001", stamp = 100 }
listAlice("00000002")
assert(#timers > 0, "the winning hash at the same timestamp must be requested")
table.remove(timers, 1)()
assert(sent[2] == "R:2:Alice=00000002", "request follows the hash tie-break")

-- The first request has a delayed retry, and the pump is still busy.
sync.Send(sync.PREFIX, "B:2:00001505:100:Alice", "GUILD", false, "Alice")
guild = "New Guild"
clock = clock + 60
sync.EnsureHello()
flush()
assert(#sent == 3 and sent[3]:match("^H:2:"), "only the new guild hello should leave the queue")

-- Dispatch can race ahead of the guild change event.
sync.Send(sync.PREFIX, "D:2:1234", "GUILD", true)
sync.Send(sync.PREFIX, "R:2:Alice=00000001", "GUILD", true)
guild = "Next Guild"
flush()
assert(#sent == 4, "the pump must check guild membership before sending")
sync.EnsureHello()
flush()
assert(#sent == 5 and sent[5]:match("^H:2:"), "the pump resumes in the next guild")

guild = nil
sync.EnsureHello()
guild = "Next Guild"
sync.EnsureHello()
flush()
assert(#sent == 6 and sent[6]:match("^H:2:"), "rejoining the same guild starts a new session")
