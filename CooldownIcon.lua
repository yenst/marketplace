local _, ns = ...

-- A fixed-size anchor for the personal tracker. Only the list joins the
-- client's Escape stack, so closing other windows leaves the icon in place.
local W, Theme, Cooldowns = ns.W, ns.Theme, ns.Cooldowns
local Mover = ns.CooldownMover
local Icon = {}
ns.CooldownIcon = Icon

local SIZE = 32
local BADGE_SIZE, COUNT_SIZE = 16, 14
local MAX_COUNT = 99
local ALERT_COLOR = { 1, 0.79, 0.23 }
local SUMMARY = { includeAlts = true, summaryOnly = true }
local CHECK_SECONDS = 1
local button, window, model

-- Readiness -----------------------------------------------------------------

local function alertLine(alert)
    local name = Cooldowns.Describe(alert.key, alert.cd).name
    return name .. "  –  " .. Cooldowns.OwnerText(alert.crafter)
end

local function tooltip()
    if not model or Mover.IsMoving() then return end
    GameTooltip:SetOwner(button, "ANCHOR_TOP")
    GameTooltip:ClearLines()
    GameTooltip:AddLine(string.format("Guild cooldowns · %d/%d ready", model.ready, model.total))
    if model.alertCount > 0 then
        GameTooltip:AddLine("Ready on alts or favorites", unpack(ALERT_COLOR))
        for _, entry in ipairs(model.alerts) do
            GameTooltip:AddLine(alertLine(entry), 1, 1, 1)
        end
        local more = model.alertCount - #model.alerts
        if more > 0 then GameTooltip:AddLine("+" .. more .. " more") end
    elseif model.total == 0 then
        GameTooltip:AddLine("Open a profession to scan cooldowns.", 1, 1, 1)
    end
    local action = "Click to toggle the list."
    if not Mover.IsLocked() then action = action .. " Drag to move." end
    GameTooltip:AddLine(action, 0.7, 0.7, 0.7)
    GameTooltip:AddLine(Mover.LockHint(), 0.7, 0.7, 0.7)
    local editor = Mover.EditorHint()
    if editor then GameTooltip:AddLine(editor, 0.7, 0.7, 0.7) end
    GameTooltip:Show()
end

function Icon.Visible()
    return button and button:IsShown()
end

-- Reuse an unfiltered Cooldowns.List result if a visible view has one.
-- Searches, folded groups and online-only filters never suppress an alert.
function Icon.Refresh(context, unfiltered)
    if not Icon.Visible() then return end
    model = unfiltered or Cooldowns.List(context, SUMMARY, ns.db.cooldownFavorites, ns.Now())
    local count = ""
    if model.ready > MAX_COUNT then
        count = MAX_COUNT .. "+"
    elseif model.ready > 0 then
        count = tostring(model.ready)
    end
    button.count:SetText(count)
    button.count:SetTextColor(unpack(Theme.online))
    button.badge:SetShown(model.alertCount > 0)
    button.ring:SetShown(model.alertCount > 0)
    if button.hover and GameTooltip:IsOwned(button) then tooltip() end
end

local function tick(self, dt)
    if not model or model.nextChange == math.huge then return end
    self.elapsed = self.elapsed + dt
    if self.elapsed < CHECK_SECONDS then return end
    self.elapsed = 0
    if ns.Now() >= model.nextChange then ns.CooldownPanel.Refresh() end
end

local function click(_, mouseButton)
    if mouseButton == "RightButton" then
        Mover.ToggleLock()
        if button.hover then tooltip() end
        return
    end
    GameTooltip:Hide()
    ns.CooldownPanel.Toggle()
end

local function build()
    button = W.IconButton(UIParent, SIZE, ns.ICON, "CD", nil, click)
    -- The beaver is already cut out, unlike game icons with a baked-in edge.
    button.icon:SetTexCoord(0, 1, 0, 1)
    button.icon:ClearAllPoints()
    button.icon:SetPoint("TOPLEFT", 1, -1)
    button.icon:SetPoint("BOTTOMRIGHT", -1, 1)
    button:SetFrameStrata("HIGH")
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:HookScript("OnEnter", tooltip)
    button.elapsed = 0
    button:HookScript("OnUpdate", tick)

    -- Keep art on a child so skin restyling never strips the count or badge.
    local overlay = CreateFrame("Frame", nil, button)
    overlay:SetAllPoints()
    overlay:SetFrameLevel((button:GetFrameLevel() or 0) + 4)
    button.ring = W.Border(overlay, ALERT_COLOR, "ARTWORK")
    button.badge = overlay:CreateTexture(nil, "OVERLAY")
    button.badge:SetSize(BADGE_SIZE, BADGE_SIZE)
    button.badge:SetPoint("TOPLEFT", -3, 3)
    W.SetStar(button.badge, true)
    button.count = W.Text(overlay, COUNT_SIZE, Theme.online, "RIGHT")
    W.SetFont(button.count, COUNT_SIZE, "OUTLINE")
    button.count:SetPoint("BOTTOMRIGHT", 1, -1)
    Mover.Bind(button)
end

function Icon.Attach(frame)
    window = frame
    Mover.Attach(frame)
end

function Icon.UpdateVisibility()
    local open = window and window:IsShown()
    if not open and ns.db.settings.cooldownIcon == false then
        if button then Mover.SetShown(false) end
        model = nil
        return
    end
    if not button then build() end
    Mover.SetShown(true)
    button:SetSelected(open == true)
    if open then Mover.Dock() end
end

function Icon.Button()
    return button
end
