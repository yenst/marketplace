local _, ns = ...

-- Track the active character's learned crafts and carried tools. Store absolute
-- server times so a cooldown keeps counting down across logouts and on peers.
local Cooldowns = {}
ns.Cooldowns = Cooldowns

local SCAN_DELAY = 1.5
local MIN_DURATION = 60
local WRAP_SECONDS = 2 ^ 32 / 1000
local DEDICATED_STUDY = 1225469
local SHARED = {
    [17187] = true, [1317279] = true, [22430] = true, [25146] = true,
    [17559] = true, [17560] = true, [17561] = true, [17562] = true,
    [17563] = true, [17564] = true, [17565] = true, [17566] = true,
}

Cooldowns.TRANSMUTE = "transmute"
Cooldowns.SPELLS = {
    [11479] = { name = "Transmute: Iron to Gold", icon = 133217 },
    [11480] = { name = "Transmute: Mithril to Truesilver", icon = 133222 },
    [18560] = { name = "Mooncloth", icon = 132895 },
    [DEDICATED_STUDY] = { name = "Dedicated Study" },
}
Cooldowns.ITEMS = { [15846] = "Salt Shaker", [17716] = "SnowMaster 9000" }

-- A cooldown record for a spell or a tool need not have an enchant link.
function Cooldowns.IsRecipe(cd)
    return not cd.item and cd.id ~= DEDICATED_STUDY
end

-- The key stays stable when a crafter learns another shared transmute.
function Cooldowns.Key(id, item)
    if item then
        if Cooldowns.ITEMS[id] then return "i" .. id end
        return nil
    end
    if SHARED[id] then return Cooldowns.TRANSMUTE end
    return "r" .. id
end

local function secret(value)
    return issecretvalue and issecretvalue(value)
end

local function remaining(start, duration)
    if secret(start) or secret(duration) or type(duration) ~= "number" then return end
    if duration == 0 then return 0 end
    -- Ignore the global cooldown. Forever sometimes wraps a negative start
    -- (the craft happened before login) as an unsigned millisecond counter.
    if duration < MIN_DURATION or type(start) ~= "number" or not GetTime then return end
    local uptime = GetTime()
    if start - uptime > WRAP_SECONDS / 2 then
        start = start - WRAP_SECONDS
    end
    return math.max(0, start + duration - uptime)
end

local function spellRemaining(id)
    if C_Spell and C_Spell.GetSpellCooldown then
        local cd = C_Spell.GetSpellCooldown(id)
        if not secret(cd) and cd then
            return remaining(cd.startTime, cd.duration)
        end
    elseif GetSpellCooldown then
        return remaining(GetSpellCooldown(id))
    end
end

-- Merge all readings before storing. Some shared spells report zero while
-- another has the real timer. Keep a learned ID for looking up the recipe.
local function observe(scan, id, left, prof, item)
    if type(left) ~= "number" then return end
    local key = Cooldowns.Key(id, item)
    local readyAt = 0
    if left > 0 then readyAt = scan.now + math.ceil(left) end
    local prior = scan.found[key]
    if prior then
        prior.readyAt = math.max(prior.readyAt, readyAt)
        prior.id = math.min(prior.id, id)
        prior.prof = prof or prior.prof
        return
    end
    scan.found[key] = { id = id, item = item, prof = prof, readyAt = readyAt }
end

local function readSpell(scan, id, knows)
    local learned = knows(id)
    local key = Cooldowns.Key(id)
    if secret(learned) then
        scan.uncertain[key] = true
        return
    end
    if learned then
        scan.learned[key] = true
        observe(scan, id, spellRemaining(id))
    end
end

local function readSpells(scan)
    local knows = IsPlayerSpell or IsSpellKnown
    if not knows then return end
    for id in pairs(SHARED) do readSpell(scan, id, knows) end
    for id in pairs(Cooldowns.SPELLS) do readSpell(scan, id, knows) end
    for _, old in pairs(scan.saved) do
        if not old.item and not SHARED[old.id] and not Cooldowns.SPELLS[old.id] then
            readSpell(scan, old.id, knows)
        end
    end
end

local function readRecipe(scan, id, left, prof)
    if secret(left) or (left ~= nil and type(left) ~= "number") then return end
    left = left or 0
    local tracked = SHARED[id] or Cooldowns.SPELLS[id] or scan.saved[Cooldowns.Key(id)]
    if tracked or left > MIN_DURATION then
        observe(scan, id, left, prof)
    end
end

local function readRecipes(scan, profession)
    local get = C_TradeSkillUI and C_TradeSkillUI.GetRecipeCooldown
    if not profession or not get then return end
    for id in pairs(profession.recipes) do
        readRecipe(scan, id, get(id), profession.id)
    end
end

-- A successful craft need not trigger another list update. Recheck just the
-- learned recipe that was cast once its timer has had a chance to start.
local function readCasts(scan, casts)
    if not casts or not next(casts) then return end
    local trade = C_TradeSkillUI
    local base = ns.Scanner.ActiveProfession(trade)
    for id, prof in pairs(casts) do
        local left = spellRemaining(id)
        if left and left > 0 then observe(scan, id, left, prof) end
        if base and base.professionID == prof and trade.GetRecipeCooldown then
            readRecipe(scan, id, trade.GetRecipeCooldown(id), prof)
        end
    end
end

local function readTool(scan, id, count, get)
    if secret(count) or type(count) ~= "number" then return end
    if count > 0 then
        observe(scan, id, remaining(get(id)), nil, true)
    elseif scan.verify and count == 0 then
        -- Bags can look empty before the delayed login verification.
        scan.removed[Cooldowns.Key(id, true)] = true
    end
end

local function readItems(scan)
    local count = C_Item and C_Item.GetItemCount or GetItemCount
    local get = (C_Container and C_Container.GetItemCooldown)
        or (C_Item and C_Item.GetItemCooldown) or GetItemCooldown
    if not (count and get) then return end
    for id in pairs(Cooldowns.ITEMS) do
        readTool(scan, id, count(id), get)
    end
end

local function learnedIn(profession, old)
    if not SHARED[old.id] then return profession.recipes[old.id] ~= nil end
    for id in pairs(SHARED) do
        if profession.recipes[id] then return true end
    end
    return false
end

-- A window scan is authoritative for just that profession. A quiet scan can
-- establish that the profession itself went away once the spellbook settled.
local function dropped(scan, char, key, old)
    if old.item then return scan.removed[key] end
    if scan.learned[key] or scan.uncertain[key] then return false end
    if old.prof then
        if scan.profession and scan.profession.id == old.prof then
            return not learnedIn(scan.profession, old)
        end
        return scan.verify and char.professions and not char.professions[old.prof]
    end
    return scan.verify and (IsPlayerSpell or IsSpellKnown) ~= nil
end

local function changedReading(old, entry, now)
    if not old then return true end
    entry.prof = entry.prof or old.prof
    -- At login a running cooldown can temporarily read as ready. Allow for
    -- rounding between the fractional uptime and the whole-second clock.
    if entry.readyAt == 0 and old.readyAt > now then
        entry.readyAt = old.readyAt
    end
    if math.abs(entry.readyAt - old.readyAt) <= 1 then
        entry.readyAt = old.readyAt
    end
    return old.readyAt ~= entry.readyAt or old.id ~= entry.id or old.prof ~= entry.prof
end

-- Scan(char, profession?, verify?, casts?) updates char.cooldowns and returns
-- whether it changed. Each value is { id, item?, prof?, readyAt }. profession
-- is Scanner.Collect's learned, local result, never a linked or guild window.
-- casts = { [learned recipe ID] = profession ID } since the last spell check.
function Cooldowns.Scan(char, profession, verify, casts)
    if not char or (InCombatLockdown and InCombatLockdown()) then return false end
    local scan = {
        saved = char.cooldowns or {}, now = ns.Now(), profession = profession,
        verify = verify, found = {}, learned = {}, uncertain = {}, removed = {},
    }
    readSpells(scan)
    readRecipes(scan, profession)
    readCasts(scan, casts)
    readItems(scan)
    local changed = false
    for key, old in pairs(scan.saved) do
        if not scan.found[key] and dropped(scan, char, key, old) then
            scan.saved[key], changed = nil, true
        end
    end
    for key, entry in pairs(scan.found) do
        if changedReading(scan.saved[key], entry, scan.now) then
            scan.saved[key], changed = entry, true
        end
    end
    if changed then char.cooldowns = scan.saved end
    return changed
end

local pending, verifyPending, professionPending = false, false, false
local casts = {}

-- Pass a completed Scanner.Collect profession, or nil for a spell/bag check.
-- Only verified checks can withdraw spells and tools missing after login.
function Cooldowns.Update(profession, verify)
    if InCombatLockdown and InCombatLockdown() then
        professionPending = professionPending or profession ~= nil
        verifyPending = verifyPending or verify == true
        return
    end
    local changed = Cooldowns.Scan(ns.char, profession, verify, casts)
    if not profession then casts = {} end
    if not changed then return end
    ns.CooldownSync.Send()
    if Cooldowns.OnChange then Cooldowns.OnChange() end
end

-- The spell and bag events often fire together. Only the profession scanner
-- walks the full recipe list, and only when its data is ready.
function Cooldowns.Queue(verify)
    verifyPending = verifyPending or verify == true
    if pending or not ns.char or (InCombatLockdown and InCombatLockdown()) then return end
    pending = true
    C_Timer.After(SCAN_DELAY, function()
        local check = verifyPending
        pending, verifyPending = false, false
        Cooldowns.Update(nil, check)
    end)
end

function Cooldowns.Cast(id)
    if secret(id) or not id or not ns.char then return end
    for prof, p in pairs(ns.char.professions or {}) do
        if p.recipes and p.recipes[id] then
            casts[id] = prof
            break
        end
    end
    Cooldowns.Queue()
end

function Cooldowns.Resume()
    if professionPending then
        professionPending = false
        ns.Scanner.Queue()
    end
    Cooldowns.Queue()
end
