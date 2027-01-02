local ADDON, ns = ...

-- Both drag handles and the active UI's layout editor move the same beaver.
-- The list can grow or fold without changing the editable area.
local Mover = {}
ns.CooldownMover = Mover

local LABEL = ns.TITLE .. " cooldowns"
local EUI_KEY = ADDON .. "_CooldownIcon"
local DAYLIGHT_KEY = "cooldowns"
local DAYLIGHT_HANDLE = "plugin." .. ADDON .. "." .. DAYLIGHT_KEY
local DAYLIGHT_LOCK_HINT = "Unlock this handle in DaylightUI with /dui unlock."
local DEFAULT = { "TOPRIGHT", "TOPRIGHT", -60, -140 }
local GAP = 4
local button, window, daylight
local dragging, editing = false, false
local daylightDefault = {}
local daylightLocked = false
local editorHint, dockPoint

-- Placement -----------------------------------------------------------------

-- Marketplace stores offsets in UIParent units. Daylight can scale just the
-- icon, so the button's local coordinates may differ from the list's.
local function scale()
    return button:GetScale() or 1
end

function Mover.Dock()
    if not window or not window:IsShown() then return end
    local x, y = button:GetCenter()
    local ratio = scale()
    local vertical = "TOP"
    if y and y * ratio < UIParent:GetHeight() / 2 then vertical = "BOTTOM" end
    local left = x and x * ratio < UIParent:GetWidth() / 2
    local point = vertical .. (left and "LEFT" or "RIGHT")
    -- Ellesmere calls onLiveMove every frame during a drag. Existing anchors
    -- already follow the button until the list needs to switch sides.
    if point == dockPoint then return end
    dockPoint = point
    window:ClearAllPoints()
    window:SetPoint(point, button, vertical .. (left and "RIGHT" or "LEFT"), left and GAP or -GAP, 0)
end

local function position()
    local pos = ns.db.settings.cooldownWindowPos
    if type(pos) == "table" and pos[1] and pos[2] and pos[3] and pos[4] then return pos end
    return DEFAULT
end

local function place()
    local pos, ratio = position(), scale()
    -- This live SetPoint list is Daylight's fallback until the player places
    -- the mover in a profile. Never put its UIParent reference in SavedVariables.
    daylightDefault[1], daylightDefault[2], daylightDefault[3] = pos[1], UIParent, pos[2]
    daylightDefault[4], daylightDefault[5] = pos[3], pos[4]
    button:ClearAllPoints()
    button:SetPoint(pos[1], UIParent, pos[2], pos[3] / ratio, pos[4] / ratio)
    Mover.Dock()
end

-- Manual movement -----------------------------------------------------------

function Mover.IsLocked()
    return daylightLocked or ns.db.settings.cooldownIconLocked == true
end

function Mover.LockHint()
    if daylightLocked then return DAYLIGHT_LOCK_HINT end
    if Mover.IsLocked() then return "Right-click to unlock the position." end
    return "Right-click to lock the position."
end

function Mover.EditorHint()
    if not daylightLocked then return editorHint end
end

function Mover.IsMoving()
    return dragging or editing
end

local function startDrag()
    if Mover.IsLocked() or Mover.IsMoving() then return end
    if InCombatLockdown and InCombatLockdown() then return end
    GameTooltip:Hide()
    dragging = true
    button:StartMoving()
end

local function stopDrag()
    if not dragging then return end
    dragging = false
    button:StopMovingOrSizing()
    button:SetUserPlaced(false)
    local x, y, ratio = button:GetLeft(), button:GetTop(), scale()
    if x and y then
        ns.db.settings.cooldownWindowPos = {
            "TOPLEFT", "BOTTOMLEFT", math.floor(x * ratio + 0.5), math.floor(y * ratio + 0.5),
        }
    end
    place()
    if daylight and daylight.SaveMover then daylight.SaveMover(DAYLIGHT_KEY) end
end

local function refreshLock()
    if window and window.cooldowns.lock then window.cooldowns.lock:Update() end
end

function Mover.SetLocked(locked)
    if locked then stopDrag() end
    ns.db.settings.cooldownIconLocked = locked
    if not locked and daylightLocked then ns.Print(DAYLIGHT_LOCK_HINT) end
    refreshLock()
end

function Mover.ToggleLock()
    Mover.SetLocked(not Mover.IsLocked())
    ns.SettingsPanel.Refresh()
end

function Mover.ResetPosition()
    stopDrag()
    ns.db.settings.cooldownWindowPos = nil
    if button then place() end
    if daylight and daylight.ResetMover then daylight.ResetMover(DAYLIGHT_KEY) end
end

-- Native editors ------------------------------------------------------------

-- A Daylight handle may also be locked inside its own profile. Read that
-- setting without writing through it or carrying it over to another profile.
local function syncDaylightLock()
    if not daylight then return end
    local locks = ns.Theme.daylight.GetSetting("general", "frameLocks")
    local locked = type(locks) == "table" and locks[DAYLIGHT_HANDLE] == true
    if locked == daylightLocked then return end
    daylightLocked = locked
    refreshLock()
    ns.SettingsPanel.Refresh()
end

-- Entering Unlock Mode is an explicit edit, even with manual dragging locked.
-- The editor commits or rolls back its own changes before leaving the session.
local function editMode(active)
    editing = active == true
    if editing then
        stopDrag()
        return
    end
    syncDaylightLock()
    Mover.Dock()
end

local function registerDaylight(api)
    local me = api.For(ADDON)
    if not me or not me.RegisterMover then return end
    if not me.RegisterMover(button, DAYLIGHT_KEY, LABEL, daylightDefault) then return end
    daylight = me
    editorHint = "Move with /dui unlock in DaylightUI."
    api.On("UnlockChanged", editMode, ADDON)
    if api.IsUnlocked then editing = api.IsUnlocked() end
    syncDaylightLock()
    Mover.Dock()
    if api.GetMoverFrame then
        api.On("FramePlaced", function(key)
            if api.GetMoverFrame(key) ~= button then return end
            syncDaylightLock()
            Mover.Dock()
        end, ADDON)
    end
end

local function loadPosition()
    local pos = position()
    if pos == DEFAULT then return nil end
    return { point = pos[1], relPoint = pos[2], x = pos[3], y = pos[4] }
end

local function savePosition(_, point, relPoint, x, y)
    -- Undo passes the original point pair, which need not be CENTER/CENTER.
    ns.db.settings.cooldownWindowPos = { point, relPoint, x, y }
    place()
end

local function registerEllesmere(eui)
    if type(eui) ~= "table" or not eui.RegisterUnlockElements or not eui.MakeUnlockElement then return end
    local element = eui.MakeUnlockElement({
        key = EUI_KEY, label = LABEL, group = ns.TITLE, order = 1,
        getFrame = function() return button end,
        getSize = function() return button:GetSize() end,
        isHidden = function() return not button:IsShown() end,
        noResize = true, noSpecLayout = true, noInitHook = true, ownsPosition = true,
        savePos = savePosition, loadPos = loadPosition,
        clearPos = Mover.ResetPosition, applyPos = place, onLiveMove = Mover.Dock,
    })
    eui:RegisterUnlockElements({ element }, ADDON)
    editorHint = "Move with /unlock in EllesmereUI."
    if eui.RegisterUnlockModeListener then eui:RegisterUnlockModeListener(ADDON, editMode) end
end

-- Register once per icon, after the optional skins and saved settings are ready.
function Mover.Bind(anchor)
    button = anchor
    button:SetMovable(true)
    button:SetClampedToScreen(true)
    button:RegisterForDrag("LeftButton")
    button:SetScript("OnDragStart", startDrag)
    button:SetScript("OnDragStop", stopDrag)
    button:HookScript("OnHide", stopDrag)
    place()
    if ns.Theme.daylight then
        registerDaylight(ns.Theme.daylight)
    else
        registerEllesmere(_G.EllesmereUI)
    end
end

function Mover.Attach(frame)
    window, dockPoint = frame, nil
    frame.titleBar:SetScript("OnDragStart", startDrag)
    frame.titleBar:SetScript("OnDragStop", stopDrag)
    frame:HookScript("OnHide", stopDrag)
end

function Mover.SetShown(shown)
    if button:IsShown() == shown then return end
    button:SetShown(shown)
    -- Daylight shows handles even for hidden frames unless suspended.
    if daylight and daylight.SuspendMover then daylight.SuspendMover(DAYLIGHT_KEY, not shown) end
end
