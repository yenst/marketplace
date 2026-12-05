local _, ns = ...

-- Neutral dark surfaces, crisp pixel-perfect borders, and live EllesmereUI
-- integration via EllesmereUI.RegisterSkin. Works standalone with the same
-- clean EUI-inspired defaults when EllesmereUI is not loaded or skinning is
-- turned off.
local Theme = {
    -- Window chrome & surfaces (aligned with EllesmereUI's window engine).
    bg = { 0.067, 0.067, 0.067, 0.97 },
    barBg = { 0, 0, 0, 0.50 },
    bgRaised = { 0.08, 0.08, 0.08, 0.92 },
    bgHover = { 0.13, 0.13, 0.13, 0.96 },
    inset = { 0.04, 0.04, 0.04, 0.85 },
    popup = { 0.05, 0.05, 0.05, 0.97 },
    input = { 0.02, 0.02, 0.02, 1 },
    border = { 0.20, 0.20, 0.20, 1 },
    borderControl = { 0.25, 0.25, 0.25, 1 },
    borderDark = { 0, 0, 0, 1 },
    hairline = { 1, 1, 1, 0.08 },
    hoverWash = { 1, 1, 1, 0.06 },
    text = { 0.95, 0.95, 0.95, 1 },
    muted = { 1, 1, 1, 0.55 },
    accent = { 0.55, 0.49, 0.96, 1 },
    bad = { 1, 0.36, 0.36, 1 },
    online = { 0.30, 0.80, 0.45, 1 },
    offline = { 0.40, 0.42, 0.46, 1 },
    font = STANDARD_TEXT_FONT,
    fontFlags = "",
    fontShadow = true,
    skin = nil,
}
ns.Theme = Theme

local listeners = {}
local skinRegistered = false

local function readColor(c)
    if type(c) ~= "table" then
        return nil
    end
    local r, g, b = c.r or c[1], c.g or c[2], c.b or c[3]
    if type(r) == "number" and type(g) == "number" and type(b) == "number" then
        return r, g, b
    end
end

local function notifyListeners()
    for i = 1, #listeners do
        pcall(listeners[i])
    end
end

-- Pulls live accent, panel fill, and font tokens from an active EUI skin facade.
local function syncFromSkin(S)
    if type(S) ~= "table" then
        return
    end
    if type(S.GetAccentColor) == "function" then
        local ok, r, g, b = pcall(S.GetAccentColor)
        if ok and type(r) == "number" then
            Theme.accent = { r, g, b, 1 }
        end
    end
    if type(S.GetPanelColor) == "function" then
        local ok, r, g, b, a = pcall(S.GetPanelColor)
        if ok and type(r) == "number" then
            Theme.bgRaised = { r, g, b, a or 0.92 }
        end
    end
    if type(S.GetFont) == "function" then
        local ok, path, flags = pcall(S.GetFont)
        if ok and type(path) == "string" and path ~= "" then
            Theme.font = path
            Theme.fontFlags = type(flags) == "string" and flags or ""
            Theme.fontShadow = Theme.fontFlags == ""
        end
    end
end

-- Pulls accent and font directly from EllesmereUI core when loaded without
-- EllesmereUIBlizzardSkin (or when third-party skinning is turned off).
local function syncFromCore()
    local eui = _G.EllesmereUI
    local loaded = C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("EllesmereUI")
    if not (loaded and type(eui) == "table") then
        return
    end
    local r, g, b = readColor(eui.ELLESMERE_GREEN)
    if r then
        Theme.accent = { r, g, b, 1 }
    end
    if type(eui.GetFontPath) == "function" then
        local ok, path = pcall(eui.GetFontPath, "blizzardSkin")
        if not (ok and type(path) == "string" and path ~= "") then
            ok, path = pcall(eui.GetFontPath, "Marketplace")
        end
        if ok and type(path) == "string" and path ~= "" then
            Theme.font = path
        end
    end
    if type(eui.GetFontOutlineFlag) == "function" then
        local ok, flags = pcall(eui.GetFontOutlineFlag, "blizzardSkin")
        if ok and type(flags) == "string" then
            Theme.fontFlags = flags
            Theme.fontShadow = flags == ""
        end
    end
end

local function onSkinReady(S)
    Theme.skin = S
    syncFromSkin(S)
    if type(S.OnLooksChanged) == "function" then
        S.OnLooksChanged(function()
            syncFromSkin(S)
            notifyListeners()
        end)
    end
    notifyListeners()
end

-- Register a callback that runs whenever live theme tokens or skin state change.
function Theme.OnChange(fn)
    if type(fn) == "function" then
        listeners[#listeners + 1] = fn
    end
end

function Theme.RegisterSkin()
    if skinRegistered then
        return
    end
    local eui = _G.EllesmereUI
    if type(eui) == "table" and type(eui.RegisterSkin) == "function" then
        skinRegistered = true
        eui.RegisterSkin("Marketplace", onSkinReady)
    end
end

function Theme.Load()
    Theme.RegisterSkin()
    if Theme.skin then
        syncFromSkin(Theme.skin)
    else
        syncFromCore()
    end
    notifyListeners()
end

-- Queue third-party skin registration at file load so EllesmereUIBlizzardSkin's
-- PLAYER_LOGIN pass picks Marketplace up before any windows are built.
Theme.RegisterSkin()

function Theme.Hex(color)
    return string.format("|cff%02x%02x%02x",
        math.floor(color[1] * 255 + 0.5),
        math.floor(color[2] * 255 + 0.5),
        math.floor(color[3] * 255 + 0.5))
end

local QUALITY_FALLBACK = {
    [0] = { 0.62, 0.62, 0.62, "ff9d9d9d" },
    [1] = { 1.00, 1.00, 1.00, "ffffffff" },
    [2] = { 0.12, 1.00, 0.00, "ff1eff00" },
    [3] = { 0.00, 0.44, 0.87, "ff0070dd" },
    [4] = { 0.64, 0.21, 0.93, "ffa335ee" },
    [5] = { 1.00, 0.50, 0.00, "ffff8000" },
}

function Theme.QualityHex(quality)
    local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality or 1]
    if c and c.hex then
        return c.hex
    end
    local fb = QUALITY_FALLBACK[quality or 1] or QUALITY_FALLBACK[1]
    return "|c" .. fb[4]
end

-- Returns r, g, b for uncommon+ item quality, or nil for common/poor (matching
-- EllesmereUI's item slot border convention: neutral border for common items).
function Theme.QualityBorderColor(quality)
    if not quality or quality < 2 then
        return nil
    end
    local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    if c and type(c.r) == "number" then
        return c.r, c.g, c.b
    end
    local fb = QUALITY_FALLBACK[quality]
    if fb then
        return fb[1], fb[2], fb[3]
    end
    return nil
end
