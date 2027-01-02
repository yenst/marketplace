local _, ns = ...

-- Shared controls for the bundled flat look and optional DaylightUI or
-- EllesmereUI skins. Preserve icons and selection marks across repaints.
local Theme = ns.Theme
local W = {}
ns.W = W

W.FLAT = "Interface\\Buttons\\WHITE8X8"
W.TITLE_BAR_HEIGHT = 25
W.FOOTER_BAR_HEIGHT = 26

local REFRESH_WIDTH, REFRESH_HEIGHT = 76, 22
local FOOTER_PAD_X, FOOTER_PAD_Y = 14, 6
local STATUS_GAP = 12
W.REFRESH_FOOTER_HEIGHT = REFRESH_HEIGHT + 2 * FOOTER_PAD_Y
W.BROWSER_CONTENT_BOTTOM = W.REFRESH_FOOTER_HEIGHT + FOOTER_PAD_Y

local ICON_CROP = 0.07
local CLOSE_ATLAS = "uitools-icon-close"
W.ICON_PATH = "Interface\\AddOns\\Marketplace\\Media\\Icons\\"
local SCROLL_TRACK_WIDTH = 6
local SCROLL_THUMB_WIDTH = 4
local SCROLL_MIN_THUMB = 18

local trackedFonts = setmetatable({}, { __mode = "k" })
local trackedAccents = {}

-- Helpers -------------------------------------------------------------------

local function hasAtlas(name)
    return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(name) ~= nil
end

local function disablePixelSnap(tex)
    if tex.SetSnapToPixelGrid then
        tex:SetSnapToPixelGrid(false)
        tex:SetTexelSnappingBias(0)
    end
end

-- Exact physical 1px size in the frame's coordinate space so borders never
-- double up or disappear at fractional UI scales.
function W.PixelSize(frame)
    local _, ph = GetPhysicalScreenSize and GetPhysicalScreenSize()
    local perfect = (ph and ph > 0) and (768 / ph) or 1
    local es = (frame and frame.GetEffectiveScale and frame:GetEffectiveScale())
        or (UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale())
        or 1
    if type(es) ~= "number" or es <= 0 then
        es = 1
    end
    return perfect / es
end

local function makeBorderStrip(parent, layer, sublevel, r, g, b, a)
    local tex = parent:CreateTexture(nil, layer, nil, sublevel)
    tex:SetColorTexture(r, g, b, a)
    disablePixelSnap(tex)
    return tex
end

-- Crisp 1-physical-pixel 4-strip border; insets vertical strips by 1px top and
-- bottom so semi-transparent corners never double-blend.
function W.Border(frame, color, layer, sublevel)
    local c = color or Theme.border
    local r, g, b, a = c[1], c[2], c[3], c[4] or 1
    layer = layer or "BORDER"
    sublevel = sublevel or 0

    local top = makeBorderStrip(frame, layer, sublevel, r, g, b, a)
    local bottom = makeBorderStrip(frame, layer, sublevel, r, g, b, a)
    local left = makeBorderStrip(frame, layer, sublevel, r, g, b, a)
    local right = makeBorderStrip(frame, layer, sublevel, r, g, b, a)

    local lastPx
    local function snap()
        local px = W.PixelSize(frame)
        if px == lastPx then
            return
        end
        lastPx = px
        top:ClearAllPoints()
        top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        top:SetHeight(px)

        bottom:ClearAllPoints()
        bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        bottom:SetHeight(px)

        left:ClearAllPoints()
        left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -px)
        left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, px)
        left:SetWidth(px)

        right:ClearAllPoints()
        right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -px)
        right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, px)
        right:SetWidth(px)
    end

    snap()
    if frame.HookScript then
        frame:HookScript("OnShow", snap)
        frame:HookScript("OnSizeChanged", snap)
    end

    local border = { top = top, bottom = bottom, left = left, right = right }
    function border:SetColor(nr, ng, nb, na)
        if type(nr) == "table" then
            nr, ng, nb, na = nr[1], nr[2], nr[3], nr[4]
        end
        na = na or 1
        top:SetColorTexture(nr, ng, nb, na)
        bottom:SetColorTexture(nr, ng, nb, na)
        left:SetColorTexture(nr, ng, nb, na)
        right:SetColorTexture(nr, ng, nb, na)
    end
    function border:SetShown(shown)
        top:SetShown(shown)
        bottom:SetShown(shown)
        left:SetShown(shown)
        right:SetShown(shown)
    end
    return border
end

-- Updates a frame's border color whether it was created by EUI's PP.CreateBorder
-- or our standalone W.Border.
local function setBorderColor(target, r, g, b, a)
    if type(r) == "table" then
        r, g, b, a = r[1], r[2], r[3], r[4]
    end
    a = a or 1
    if type(target.border) == "table" and target.border.SetColor then
        target.border:SetColor(r, g, b, a)
        return
    end
    local eui = not Theme.daylight and _G.EllesmereUI
    local pp = eui and (eui.PanelPP or eui.PP)
    if pp and pp.SetBorderColor then
        pp.SetBorderColor(target, r, g, b, a)
    end
end

local function makeSolid(parent, layer, color, sublevel)
    local tex = parent:CreateTexture(nil, layer, nil, sublevel)
    tex:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
    tex:SetAllPoints()
    return tex
end

local function makeCloseGlyph(parent, size, restAlpha)
    local glyph = parent:CreateTexture(nil, "OVERLAY")
    if Theme.skin and hasAtlas(CLOSE_ATLAS) then
        glyph:SetAtlas(CLOSE_ATLAS, false)
    else
        glyph:SetTexture(W.ICON_PATH .. "close.tga")
    end
    glyph:SetSize(size, size)
    glyph:SetPoint("CENTER")
    glyph:SetVertexColor(1, 1, 1, restAlpha)
    return glyph
end

local function applyTextFont(fs, size, explicitFlags)
    local flags = explicitFlags ~= nil and explicitFlags or (Theme.fontFlags or "")
    local useShadow = (flags == "" or Theme.daylight ~= nil) and Theme.fontShadow ~= false
    local eui = not Theme.daylight and _G.EllesmereUI
    if eui and type(eui.PrimeFontShadow) == "function" then
        pcall(eui.PrimeFontShadow, fs, useShadow)
    end
    fs:SetFont(Theme.font, size, flags)
    if not fs:GetFont() then
        fs:SetFont(STANDARD_TEXT_FONT, size, flags)
    end
    if fs.SetShadowOffset then
        if useShadow then
            fs:SetShadowOffset(1, -1)
            if fs.SetShadowColor then
                fs:SetShadowColor(0, 0, 0, 0.85)
            end
        else
            fs:SetShadowOffset(0, 0)
        end
    end
end

Theme.OnChange(function()
    for fs, info in pairs(trackedFonts) do
        applyTextFont(fs, info.size, info.flags)
    end
    for i = 1, #trackedAccents do
        pcall(trackedAccents[i])
    end
end)

-- Typography & lines --------------------------------------------------------

-- Falls back to the game font if the theme font path doesn't load.
function W.SetFont(fontString, size, flags)
    trackedFonts[fontString] = { size = size, flags = flags }
    applyTextFont(fontString, size, flags)
end

function W.Text(parent, size, color, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    W.SetFont(fs, size or 12)
    fs:SetTextColor(unpack(color or Theme.text))
    fs:SetJustifyH(justify or "LEFT")
    fs:SetWordWrap(false)
    return fs
end

-- The client's icon for a profession skill line, nil where it has none.
function W.ProfessionTexture(id)
    local T = C_TradeSkillUI
    return T and T.GetTradeSkillTexture and T.GetTradeSkillTexture(id)
end

function W.Line(parent, color)
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(unpack(color or Theme.hairline))
    line:SetHeight(W.PixelSize(parent))
    disablePixelSnap(line)
    return line
end

function W.Tooltip(frame, build)
    frame:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        build(GameTooltip)
        GameTooltip:Show()
    end)
    frame:HookScript("OnLeave", function()
        GameTooltip:Hide()
    end)
end

-- Panels & icon tiles -------------------------------------------------------

local PANEL_STYLES = {
    inset = { bg = "inset", border = "border", eui = { inset = true } },
    raised = { bg = "bgRaised", border = "border", eui = {} },
    shade = { bg = "barBg", border = "border", eui = { shade = true } },
    popup = { bg = "popup", border = "borderControl" },
    input = { bg = "input", border = "border" },
}

-- Flat dark panel with a crisp 1px border. Accepts a semantic style name
-- ("inset", "raised", "shade", "popup", "input") or an RGBA table. Skinning
-- lives on an inner child frame so EUI's global Restrip pass can never fade
-- textures the caller creates on the panel itself.
function W.Panel(parent, styleOrBg, borderColor)
    local frame = CreateFrame("Frame", nil, parent)
    local bgFrame = CreateFrame("Frame", nil, frame)
    bgFrame:SetAllPoints()
    if frame.GetFrameLevel and bgFrame.SetFrameLevel then
        bgFrame:SetFrameLevel(frame:GetFrameLevel() or 0)
    end
    frame.bgFrame = bgFrame

    local spec = type(styleOrBg) == "string" and PANEL_STYLES[styleOrBg] or nil
    local S = Theme.skin
    if S and spec and spec.eui and not borderColor then
        S.Panel(bgFrame, spec.eui)
    else
        local fill = (spec and Theme[spec.bg])
            or (type(styleOrBg) == "table" and styleOrBg)
            or Theme.bgRaised
        local edge = borderColor or (spec and Theme[spec.border]) or Theme.border
        bgFrame.bg = makeSolid(bgFrame, "BACKGROUND", fill, -6)
        bgFrame.border = W.Border(bgFrame, edge, "BORDER", -7)
    end

    function frame:SetBorderColor(r, g, b, a)
        setBorderColor(bgFrame, r, g, b, a)
    end
    return frame
end

-- Square cropped icon slot with an optional item-rarity 1px pixel border.
function W.IconTile(parent, size)
    local tile = W.Panel(parent, "input")
    tile:SetSize(size, size)
    tile.icon = tile:CreateTexture(nil, "ARTWORK")
    tile.icon:SetPoint("TOPLEFT", 1, -1)
    tile.icon:SetPoint("BOTTOMRIGHT", -1, 1)
    tile.icon:SetTexCoord(ICON_CROP, 1 - ICON_CROP, ICON_CROP, 1 - ICON_CROP)
    function tile:SetQuality(quality)
        local r, g, b = Theme.QualityBorderColor(quality)
        if r then
            self:SetBorderColor(r, g, b, 1)
        else
            self:SetBorderColor(Theme.border)
        end
    end
    return tile
end

-- Buttons & dropdowns -------------------------------------------------------

-- Prefer the auction house atlas, with the reputation star on older clients.
function W.SetStar(tex, on, offAlpha)
    if hasAtlas("auctionhouse-icon-favorite") then
        tex:SetAtlas(on and "auctionhouse-icon-favorite" or "auctionhouse-icon-favorite-off")
        tex:SetDesaturated(false)
        tex:SetAlpha(on and 1 or (offAlpha or 0.5))
    else
        tex:SetTexture("Interface\\Common\\ReputationStar")
        tex:SetTexCoord(0, 0.5, 0, 0.5)
        tex:SetDesaturated(not on)
        tex:SetAlpha(on and 1 or (offAlpha or 0.35))
    end
end

local function paintButton(button)
    local S = Theme.skin
    if S and button._skinned then
        button.text:SetTextColor(unpack(button.selected and Theme.accent or Theme.text))
        if button.selBar then
            button.selBar:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 0.9)
            button.selBar:SetShown(button.selected)
        end
        return
    end
    local lit = button.selected or button.hover
    button.bg:SetColorTexture(unpack(button.selected and Theme.bgHover or Theme.bgRaised))
    button.border:SetColor(unpack(lit and (button.selected and Theme.accent or Theme.muted) or Theme.borderControl))
    button.text:SetTextColor(unpack(button.selected and Theme.accent or Theme.text))
end

-- Flat button. Optional opts.icon places a small icon inside a child frame on
-- the left (safe from EUI's Restrip pass).
function W.Button(parent, label, width, height, onClick, opts)
    local button = CreateFrame("Button", nil, parent)
    button.disabled, button.selected, button.hover = false, false, false
    button:SetSize(width, height or 22)

    local S = Theme.skin
    if S then
        S.Button(button)
        button._skinned = true
        -- Selection underline sits on a child frame so EUI's Restrip ignores it.
        local overlay = CreateFrame("Frame", nil, button)
        overlay:SetAllPoints()
        if button.GetFrameLevel and overlay.SetFrameLevel then
            overlay:SetFrameLevel((button:GetFrameLevel() or 0) + 3)
        end
        button.selBar = overlay:CreateTexture(nil, "OVERLAY")
        button.selBar:SetPoint("BOTTOMLEFT", 2, 1)
        button.selBar:SetPoint("BOTTOMRIGHT", -2, 1)
        button.selBar:SetHeight(2)
        button.selBar:Hide()
    else
        button.bg = makeSolid(button, "BACKGROUND", Theme.bgRaised)
        button.border = W.Border(button, Theme.borderControl, "BORDER")
        button.hoverTex = makeSolid(button, "HIGHLIGHT", Theme.hoverWash)
    end

    button.text = W.Text(button, 12, Theme.text, "CENTER")
    if opts and opts.icon then
        local holder = CreateFrame("Frame", nil, button)
        holder:SetAllPoints()
        if button.GetFrameLevel and holder.SetFrameLevel then
            holder:SetFrameLevel((button:GetFrameLevel() or 0) + 3)
        end
        local iconSize = opts.iconSize or 14
        local icon = holder:CreateTexture(nil, "ARTWORK")
        icon:SetSize(iconSize, iconSize)
        icon:SetPoint("LEFT", 8, 0)
        icon:SetTexture(opts.icon)
        button.icon = icon
        button.text:SetPoint("LEFT", iconSize + 12, 0)
        button.text:SetPoint("RIGHT", -8, 0)
    else
        button.text:SetPoint("CENTER")
    end
    button.text:SetText(label)

    button:HookScript("OnEnter", function(self)
        self.hover = true
        paintButton(self)
    end)
    button:HookScript("OnLeave", function(self)
        self.hover = false
        paintButton(self)
    end)
    button:SetScript("OnClick", function(self, ...)
        if not self.disabled then
            onClick(self, ...)
        end
    end)
    function button:SetDisabled(disabled)
        self.disabled = disabled
        self:SetAlpha(disabled and 0.4 or 1)
    end
    function button:SetSelected(selected)
        self.selected = selected
        paintButton(self)
    end
    function button:SetLabel(text)
        self.text:SetText(text)
    end
    trackedAccents[#trackedAccents + 1] = function()
        paintButton(button)
    end
    paintButton(button)
    return button
end

-- All three browser tabs share a baseline. Each tab owns its sync state.
function W.RefreshFooter(parent, onClick, help)
    local line = W.Line(parent)
    line:SetPoint("BOTTOMLEFT", 0, W.REFRESH_FOOTER_HEIGHT)
    line:SetPoint("BOTTOMRIGHT", 0, W.REFRESH_FOOTER_HEIGHT)

    local summary = W.Text(parent, 11, Theme.muted)
    summary:SetPoint("LEFT", parent, "BOTTOMLEFT", FOOTER_PAD_X, W.REFRESH_FOOTER_HEIGHT / 2)

    local button = W.Button(parent, "Refresh", REFRESH_WIDTH, REFRESH_HEIGHT, onClick)
    button:SetPoint("BOTTOMRIGHT", -FOOTER_PAD_X, FOOTER_PAD_Y)
    W.Tooltip(button, function(tip)
        tip:AddLine("Refresh")
        tip:AddLine(help, 1, 1, 1, true)
    end)

    local status = W.Text(parent, 11, Theme.muted, "RIGHT")
    status:SetPoint("RIGHT", button, "LEFT", -STATUS_GAP, 0)
    return summary, button, status
end

-- Flat dropdown trigger with the active skin's arrow.
function W.DropdownButton(parent, label, width, onClick)
    local button = CreateFrame("Button", nil, parent)
    button.disabled = false
    button:SetSize(width, 24)

    button.text = W.Text(button, 12, Theme.text, "LEFT")
    button.text:SetPoint("LEFT", 10, 0)
    button.text:SetPoint("RIGHT", -22, 0)
    button.text:SetText(label)

    local S = Theme.skin
    if S and S.Dropdown then
        -- Daylight detects label-less controls as centered, icon-only arrows.
        if Theme.daylight then button.Text = button.text end
        S.Dropdown(button)
    else
        button.bg = makeSolid(button, "BACKGROUND", Theme.bgRaised)
        button.border = W.Border(button, Theme.borderControl, "BORDER")
        button.hoverTex = makeSolid(button, "HIGHLIGHT", Theme.hoverWash)
        local arrow = button:CreateTexture(nil, "OVERLAY")
        arrow:SetTexture(W.ICON_PATH .. "expand.tga")
        arrow:SetVertexColor(1, 1, 1, 0.75)
        arrow:SetSize(12, 12)
        arrow:SetPoint("RIGHT", -6, 0)
        button.arrow = arrow
    end

    button:SetScript("OnClick", function(self, ...)
        if not self.disabled then
            onClick(self, ...)
        end
    end)
    function button:SetDisabled(disabled)
        self.disabled = disabled
        self:SetAlpha(disabled and 0.4 or 1)
    end
    function button:SetLabel(text)
        self.text:SetText(text)
    end
    return button
end

-- Square button showing a game texture instead of a word; the word and an
-- explanation go in its tooltip. Unselected icons are dimmed so a selected
-- one stands out. tooltip = function(button) -> title, description.
function W.IconButton(parent, size, texture, fallback, tooltip, onClick)
    local button = CreateFrame("Button", nil, parent)
    button.disabled, button.selected, button.hover = false, false, false
    button:SetSize(size, size)

    -- Create icon before S.Button so keepKeys = {"icon"} protects it from Restrip.
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetPoint("TOPLEFT", 3, -3)
    button.icon:SetPoint("BOTTOMRIGHT", -3, 3)
    button.icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)

    local S = Theme.skin
    if S then
        S.Button(button, { "icon" })
        button._skinned = true
    else
        button.bg = makeSolid(button, "BACKGROUND", Theme.bgRaised)
        button.border = W.Border(button, Theme.borderControl, "BORDER")
        button.hoverTex = makeSolid(button, "HIGHLIGHT", Theme.hoverWash)
    end

    -- Selection chrome on a child frame so Restrip never touches it.
    local chrome = CreateFrame("Frame", nil, button)
    chrome:SetAllPoints()
    if button.GetFrameLevel and chrome.SetFrameLevel then
        chrome:SetFrameLevel((button:GetFrameLevel() or 0) + 3)
    end
    local selBar = chrome:CreateTexture(nil, "OVERLAY")
    selBar:SetPoint("TOPLEFT", 1, -2)
    selBar:SetPoint("BOTTOMLEFT", 1, 2)
    selBar:SetWidth(2)
    selBar:Hide()
    local selWash = chrome:CreateTexture(nil, "BACKGROUND")
    selWash:SetAllPoints()
    selWash:Hide()

    button.label = W.Text(button, 10, Theme.text, "CENTER")
    button.label:SetPoint("CENTER")

    local function paint(self)
        local lit = self.hover or self.selected
        self.icon:SetAlpha(lit and 1 or 0.65)
        selBar:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 1)
        selBar:SetShown(self.selected)
        selWash:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 0.10)
        selWash:SetShown(self.selected)
        if not self._skinned and self.border then
            self.border:SetColor(unpack(self.selected and Theme.accent or (self.hover and Theme.muted or Theme.borderControl)))
        end
    end

    function button:SetIcon(path, text)
        local ok = self.icon:SetTexture(path)
        local missing = ok == false
        self.icon:SetShown(not missing)
        self.label:SetText(missing and (text or fallback) or "")
    end
    function button:SetSelected(selected)
        self.selected = selected
        paint(self)
    end
    function button:SetDisabled(disabled)
        self.disabled = disabled
        self:SetAlpha(disabled and 0.4 or 1)
    end
    button:HookScript("OnEnter", function(self)
        self.hover = true
        paint(self)
        if not tooltip then
            return
        end
        local title, text = tooltip(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(title, 1, 1, 1)
        if text then
            GameTooltip:AddLine(text, 0.7, 0.7, 0.7, true)
        end
        GameTooltip:Show()
    end)
    button:HookScript("OnLeave", function(self)
        self.hover = false
        paint(self)
        GameTooltip:Hide()
    end)
    button:SetScript("OnClick", function(self, ...)
        if not self.disabled then
            onClick(self, ...)
        end
    end)
    trackedAccents[#trackedAccents + 1] = function()
        paint(button)
    end
    button:SetIcon(texture)
    paint(button)
    return button
end

-- Scrollbar & toggle --------------------------------------------------------

-- Slim trackless scrollbar matching EllesmereUI's 4px translucent thumb;
-- auto-hides when everything fits. onScroll(offset) receives an integer in
-- [0, total - visible].
function W.ScrollBar(parent, onScroll)
    local track = CreateFrame("Frame", nil, parent)
    track:SetWidth(SCROLL_TRACK_WIDTH)
    track:EnableMouse(true)

    local thumb = CreateFrame("Button", nil, track)
    thumb:SetWidth(SCROLL_TRACK_WIDTH)
    thumb:SetPoint("TOP")
    local tex = thumb:CreateTexture(nil, "ARTWORK")
    tex:SetPoint("TOP")
    tex:SetPoint("BOTTOM")
    tex:SetWidth(SCROLL_THUMB_WIDTH)

    local curOffset, curVisible, curTotal = 0, 1, 0
    local dragging, hover = false, false

    local function paint()
        if dragging then
            tex:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 0.85)
        elseif hover then
            tex:SetColorTexture(1, 1, 1, 0.55)
        else
            tex:SetColorTexture(1, 1, 1, 0.28)
        end
    end

    local function setFromCursor()
        local maxOffset = math.max(0, curTotal - curVisible)
        local trackH = track:GetHeight() or 0
        local thumbH = thumb:GetHeight() or 0
        local range = trackH - thumbH
        if maxOffset == 0 or range <= 0 or not GetCursorPosition then
            return
        end
        local top = track:GetTop()
        local scale = track:GetEffectiveScale() or 1
        if not top or scale == 0 then
            return
        end
        local _, cy = GetCursorPosition()
        local y = top - (cy / scale) - thumbH / 2
        local frac = math.max(0, math.min(1, y / range))
        local nextOffset = math.floor(frac * maxOffset + 0.5)
        if nextOffset ~= curOffset then
            curOffset = nextOffset
            onScroll(nextOffset)
        end
    end

    thumb:SetScript("OnEnter", function() hover = true; paint() end)
    thumb:SetScript("OnLeave", function() hover = false; paint() end)
    thumb:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then
            dragging = true
            paint()
            track:SetScript("OnUpdate", setFromCursor)
        end
    end)
    thumb:SetScript("OnMouseUp", function()
        dragging = false
        track:SetScript("OnUpdate", nil)
        paint()
    end)
    track:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then
            setFromCursor()
        end
    end)

    function track:Update(offset, visible, total)
        curOffset, curVisible, curTotal = offset or 0, visible or 1, total or 0
        if curTotal <= curVisible then
            self:Hide()
            return
        end
        self:Show()
        local trackH = self:GetHeight() or 0
        if trackH <= 0 then
            return
        end
        local thumbH = math.max(SCROLL_MIN_THUMB, math.floor(trackH * (curVisible / curTotal) + 0.5))
        local maxOffset = curTotal - curVisible
        local travel = math.max(0, trackH - thumbH)
        local y = math.floor((math.max(0, math.min(curOffset, maxOffset)) / maxOffset) * travel + 0.5)
        thumb:SetHeight(thumbH)
        thumb:ClearAllPoints()
        thumb:SetPoint("TOP", self, "TOP", 0, -y)
    end

    paint()
    track:Hide()
    return track
end

-- Flat checkbox matching EllesmereUI.CreateFlatCheckboxArt: 14x14 near-black
-- box, 1px subtle border, accent inner mark, and white hover wash.
function W.Toggle(parent, label, get, set)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(220, 20)

    local box = CreateFrame("Frame", nil, button)
    box:SetSize(14, 14)
    box:SetPoint("LEFT")
    makeSolid(box, "BACKGROUND", Theme.input)
    local border = W.Border(box, Theme.borderControl, "BORDER")
    local wash = makeSolid(box, "ARTWORK", { 1, 1, 1, 0.10 })
    wash:Hide()
    local check = box:CreateTexture(nil, "OVERLAY")
    check:SetPoint("TOPLEFT", 3, -3)
    check:SetPoint("BOTTOMRIGHT", -3, 3)

    local text = W.Text(button, 12)
    text:SetPoint("LEFT", box, "RIGHT", 8, 0)
    text:SetText(label)

    function button:Update()
        check:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 1)
        check:SetShown(get())
    end
    button:SetScript("OnClick", function(self)
        set(not get())
        self:Update()
    end)
    button:SetScript("OnEnter", function()
        wash:Show()
        border:SetColor(Theme.accent)
    end)
    button:SetScript("OnLeave", function()
        wash:Hide()
        border:SetColor(Theme.borderControl)
    end)
    trackedAccents[#trackedAccents + 1] = function()
        button:Update()
    end
    button:Update()
    return button
end

-- Window & search box -------------------------------------------------------

local function buildCloseButton(bar, frame)
    local close = CreateFrame("Button", nil, bar)
    close:SetSize(22, 22)
    close:SetPoint("RIGHT", -2, 0)
    if bar.GetFrameLevel and close.SetFrameLevel then
        close:SetFrameLevel((bar:GetFrameLevel() or 0) + 1)
    end
    local S = Theme.skin
    if S and S.CloseButton then
        S.CloseButton(close)
    else
        local glyph = makeCloseGlyph(close, 12, 0.72)
        close:SetScript("OnEnter", function()
            glyph:SetVertexColor(1, 1, 1, 1)
        end)
        close:SetScript("OnLeave", function()
            glyph:SetVertexColor(1, 1, 1, 0.72)
        end)
    end
    close:SetScript("OnClick", function() frame:Hide() end)
    return close
end

-- The mail popup keeps its compact text-only footer.
function W.Window(globalName, width, height, title, onMove, footerHeight)
    footerHeight = footerHeight or W.FOOTER_BAR_HEIGHT
    local frame = CreateFrame("Frame", globalName, UIParent)
    frame:SetSize(width, height)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:Hide()
    tinsert(UISpecialFrames, globalName)

    local S = Theme.skin
    if S and S.Shell then
        S.Shell(frame, { bottomBar = footerHeight })
    else
        makeSolid(frame, "BACKGROUND", Theme.bg, -8)
        local topStrip = frame:CreateTexture(nil, "BACKGROUND", nil, -5)
        topStrip:SetColorTexture(unpack(Theme.barBg))
        topStrip:SetPoint("TOPLEFT")
        topStrip:SetPoint("TOPRIGHT")
        topStrip:SetHeight(W.TITLE_BAR_HEIGHT)
        local botStrip = frame:CreateTexture(nil, "BACKGROUND", nil, -5)
        botStrip:SetColorTexture(unpack(Theme.barBg))
        botStrip:SetPoint("BOTTOMLEFT")
        botStrip:SetPoint("BOTTOMRIGHT")
        botStrip:SetHeight(footerHeight)
        frame.border = W.Border(frame, Theme.border, "OVERLAY", 6)
    end

    local bar = CreateFrame("Frame", nil, frame)
    frame.titleBar = bar
    bar:SetPoint("TOPLEFT")
    bar:SetPoint("TOPRIGHT")
    bar:SetHeight(W.TITLE_BAR_HEIGHT)
    -- Sit cleanly above EUI's AtlasBorder overlay (+6).
    if frame.GetFrameLevel and bar.SetFrameLevel then
        bar:SetFrameLevel((frame:GetFrameLevel() or 0) + 10)
    end
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function() frame:StartMoving() end)
    bar:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        if onMove then
            local point, _, relPoint, x, y = frame:GetPoint()
            if point and x and y then
                onMove(point, relPoint or point, x, y)
            end
        end
    end)

    local topRule = W.Line(bar, Theme.hairline)
    topRule:SetPoint("BOTTOMLEFT")
    topRule:SetPoint("BOTTOMRIGHT")

    local logo = bar:CreateTexture(nil, "ARTWORK")
    logo:SetTexture(ns.ICON)
    logo:SetSize(16, 16)
    logo:SetPoint("LEFT", 8, 0)

    frame.title = W.Text(bar, 13)
    frame.title:SetPoint("LEFT", logo, "RIGHT", 6, 0)
    local function paintTitle()
        local suffix = title and (Theme.Hex(Theme.muted) .. "  ·  " .. title .. "|r") or ""
        frame.title:SetText(Theme.Hex(Theme.accent) .. ns.TITLE .. "|r" .. suffix)
    end
    paintTitle()
    trackedAccents[#trackedAccents + 1] = paintTitle

    frame.subtitle = W.Text(bar, 11, Theme.muted, "RIGHT")
    frame.subtitle:SetPoint("RIGHT", -30, 0)
    frame.close = buildCloseButton(bar, frame)
    return frame
end

-- One-line text box with a muted placeholder and clear button; onChange(text)
-- on every edit. Escape or Enter drops focus.
function W.SearchBox(parent, width, placeholder, onChange)
    local box = CreateFrame("EditBox", nil, parent)
    -- Daylight caches the current font height, which starts at zero on bare
    -- edit boxes. The search field should only take focus on a click.
    box:SetAutoFocus(false)
    W.SetFont(box, 12)
    box:SetSize(width, 24)
    -- Daylight measures the inset when it draws the focus border.
    box:SetTextInsets(8, 22, 0, 0)
    local S = Theme.skin
    if S and S.EditBox then
        S.EditBox(box)
        -- The kit now reapplies the scaled font on every Daylight style change.
        if Theme.daylight then trackedFonts[box] = nil end
    else
        makeSolid(box, "BACKGROUND", Theme.input)
        box.border = W.Border(box, Theme.border, "BORDER")
    end
    box:SetTextColor(unpack(Theme.text))

    local hint = W.Text(box, 12, Theme.muted)
    hint:SetPoint("LEFT", 8, 0)
    hint:SetText(placeholder)

    local clear = CreateFrame("Button", nil, box)
    clear:SetSize(16, 16)
    clear:SetPoint("RIGHT", -4, 0)
    local glyph = makeCloseGlyph(clear, 10, 0.55)
    clear.text = glyph
    clear:Hide()
    clear:SetScript("OnEnter", function()
        glyph:SetVertexColor(1, 1, 1, 1)
    end)
    clear:SetScript("OnLeave", function()
        glyph:SetVertexColor(1, 1, 1, 0.55)
    end)
    clear:SetScript("OnClick", function()
        box:SetText("")
        box:ClearFocus()
    end)
    box.clear = clear

    box:SetScript("OnTextChanged", function(self)
        local text = self:GetText() or ""
        hint:SetShown(text == "")
        clear:SetShown(text ~= "")
        onChange(text)
    end)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    box:HookScript("OnEditFocusGained", function(self) setBorderColor(self, Theme.accent) end)
    box:HookScript("OnEditFocusLost", function(self) setBorderColor(self, Theme.border) end)
    return box
end
