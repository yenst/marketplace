-- Drive the two editors independently of the skin modules. A skin may be
-- disabled while the UI still supplies its layout editor.
local ADDON = "Marketplace"

local function build(eui, daylight, settings)
    local ns = { db = { settings = settings }, Theme = { daylight = daylight }, TITLE = ADDON }
    ns.SettingsPanel = { Refresh = function() end }
    ns.Print = function(message) assert(message:find("/dui unlock", 1, true)) end
    local env = setmetatable({ EllesmereUI = eui }, { __index = _G })
    env._G = env
    setfenv(assert(loadfile("CooldownMover.lua")), env)(ADDON, ns)
    local mover = ns.CooldownMover
    local button = CreateFrame("Button", nil, UIParent)
    button:SetSize(32, 32)
    button.GetCenter = function() return 160, 85 end
    button.GetLeft = function() return 144 end
    button.GetTop = function() return 101 end
    local frame = CreateFrame("Frame", nil, UIParent)
    frame.titleBar = CreateFrame("Frame", nil, frame)
    frame.cooldowns = {}
    mover.Attach(frame)
    mover.Bind(button)
    return mover, button, frame
end

local function drag(handle)
    handle:Fire("OnDragStart")
    handle:Fire("OnDragStop")
end

-- EllesmereUI calls the same save callback for a new position and an undo.
do
    local eui, element, editing = {}
    function eui.MakeUnlockElement(opts) return opts end
    function eui:RegisterUnlockElements(elements, folder)
        assert(self == eui and folder == ADDON and #elements == 1 and not element)
        element = elements[1]
    end
    function eui:RegisterUnlockModeListener(folder, callback)
        assert(self == eui and folder == ADDON and not editing)
        editing = callback
    end
    local settings = { cooldownWindowPos = { "TOPLEFT", "BOTTOMLEFT", 25, 400 }, cooldownIconLocked = true }
    local mover, icon, frame = build(eui, nil, settings)
    local key = element.key
    local w, h = element.getSize(key)
    assert(w == 32 and h == 32 and element.getFrame(key) == icon)
    assert(key == "Marketplace_CooldownIcon" and element.group == ADDON and element.label == "Marketplace cooldowns")
    assert(mover.EditorHint():find("/unlock", 1, true))
    assert(element.noResize and element.noSpecLayout and element.noInitHook and element.ownsPosition)
    local original = element.loadPos(key)
    assert(original.point == "TOPLEFT" and original.relPoint == "BOTTOMLEFT" and original.x == 25)
    editing(true)
    assert(frame.lastAnchor[1] == "BOTTOMLEFT")
    icon.GetCenter = function() return 411, 223 end
    element.onLiveMove(key)
    assert(frame.lastAnchor[1] == "TOPRIGHT" and icon.lastAnchor[4] == 25, "preview keeps the saved point intact")
    element.savePos(key, "CENTER", "CENTER", 161.5, 73.25)
    editing(false, "save")
    assert(icon.lastAnchor[4] == 161.5 and settings.cooldownWindowPos[4] == 73.25)
    drag(frame.titleBar)
    assert(mover.IsLocked() and icon.lastAnchor[4] == 161.5, "native editing preserves the lock")
    mover.SetLocked(false)
    editing(true)
    drag(icon)
    assert(settings.cooldownWindowPos[3] == 161.5, "manual drag cannot take over an active editor")
    element.savePos(key, original.point, original.relPoint, original.x, original.y)
    editing(false, "discard")
    icon:SetPoint("CENTER")
    element.applyPos(key)
    assert(icon.lastAnchor[1] == "TOPLEFT" and icon.lastAnchor[5] == 400)
    element.clearPos(key)
    assert(not element.loadPos(key) and icon.lastAnchor[1] == "TOPRIGHT")
    mover.SetShown(false)
    assert(element.isHidden(key))
    mover.SetShown(true)
    assert(not element.isHidden(key))
end

-- Daylight owns profile spots and scales only the registered icon. Restoring
-- a profile, toggling the tracker or locking it must not write a second spot.
do
    local events, view, api, calls = {}, {}, {}, {}
    local locks = {}
    local anchor, default
    local function expectKey(key) assert(key == "cooldowns") end
    function api.For(name) assert(name == ADDON); return view end
    function api.On(name, fn, owner)
        assert(owner == ADDON and not events[name])
        events[name] = fn
    end
    function api.GetMoverFrame(key)
        if key == "plugin.Marketplace.cooldowns" then return anchor end
    end
    function api.IsUnlocked() return false end
    function api.GetSetting(scope, key)
        assert(scope == "general" and key == "frameLocks")
        return locks
    end
    function view.RegisterMover(icon, key, label, initial)
        expectKey(key)
        assert(not anchor and label == "Marketplace cooldowns" and initial[2] == UIParent)
        anchor, default = icon, initial
        icon.GetScale = function() return 2 end
        icon:SetPoint("CENTER", UIParent, "CENTER", 35, 10)
        return true
    end
    function view.SuspendMover(key, suspended) expectKey(key); calls.suspended = suspended end
    function view.SaveMover(key) expectKey(key); calls.saved = (calls.saved or 0) + 1 end
    function view.ResetMover(key) expectKey(key); calls.reset = true end
    local eui = { MakeUnlockElement = function() error("registered with both editors") end,
        RegisterUnlockElements = function() error("registered with both editors") end }
    local settings = { cooldownIconLocked = true }
    local mover, icon, frame = build(eui, api, settings)
    assert(icon == anchor and icon.lastAnchor[4] == 35 and default[1] == "TOPRIGHT")
    assert(mover.EditorHint():find("/dui unlock", 1, true))
    assert(frame.lastAnchor[1] == "TOPRIGHT", "the scaled center determines which way the list opens")
    events.UnlockChanged(true)
    icon.GetCenter = function() return 41, 58 end
    icon:SetPoint("CENTER", UIParent, "CENTER", -84, -17)
    events.FramePlaced("other")
    assert(frame.lastAnchor[1] == "TOPRIGHT")
    events.FramePlaced("plugin.Marketplace.cooldowns")
    assert(frame.lastAnchor[1] == "BOTTOMLEFT", "a profile move redocks the list")
    events.UnlockChanged(false)
    drag(frame.titleBar)
    assert(mover.IsLocked() and not calls.saved and icon.lastAnchor[4] == -84)
    mover.SetShown(false)
    assert(calls.suspended and not icon.shown)
    mover.SetShown(true)
    assert(not calls.suspended and icon.shown)
    mover.SetLocked(false)
    events.UnlockChanged(true)
    drag(icon)
    locks["plugin.Marketplace.cooldowns"] = true
    events.UnlockChanged(false)
    assert(mover.IsLocked() and not settings.cooldownIconLocked, "Daylight's handle lock is profile-specific")
    drag(frame.titleBar)
    assert(not calls.saved and mover.LockHint():find("/dui unlock", 1, true))
    mover.ToggleLock()
    assert(mover.IsLocked() and not mover.EditorHint(), "a local click cannot override Daylight's handle lock")
    locks = {}
    events.FramePlaced("plugin.Marketplace.cooldowns")
    assert(not mover.IsLocked(), "a new profile restores the manual lock preference")
    assert(not calls.saved and not settings.cooldownWindowPos, "the native editor owns the move")
    drag(frame.titleBar)
    assert(calls.saved == 1 and default[4] == 288 and default[5] == 202)
    assert(icon.lastAnchor[4] == 144 and settings.cooldownWindowPos[2] == "BOTTOMLEFT")
    mover.SetLocked(true)
    mover.ResetPosition()
    assert(calls.reset and default[1] == "TOPRIGHT" and not settings.cooldownWindowPos and mover.IsLocked())
end

-- A disabled plugin or refused mover still leaves ordinary dragging usable.
do
    local settings = {}
    local api = { For = function() return { RegisterMover = function() return false end } end }
    local mover, icon = build(false, api, settings)
    icon:Fire("OnDragStart")
    assert(icon.moving and mover.IsMoving())
    mover.SetLocked(true)
    assert(not icon.moving and not mover.IsMoving() and settings.cooldownWindowPos[3] == 144)
    local position = settings.cooldownWindowPos
    icon:Fire("OnDragStop")
    assert(position == settings.cooldownWindowPos, "a late release cannot overwrite a locked position")
end
