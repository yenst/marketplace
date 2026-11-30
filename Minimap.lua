local _, ns = ...

local Minimap = {}
ns.Minimap = Minimap

-- Minimap button through LibDataBroker + LibDBIcon (embedded by the
-- packager, or from another addon). Without them there's no button; the
-- slash command and the guild window tab still open Marketplace.
function Minimap.Init()
    local LibStub = _G.LibStub
    local ldb = LibStub and LibStub("LibDataBroker-1.1", true)
    local icon = LibStub and LibStub("LibDBIcon-1.0", true)
    if not (ldb and icon) then
        return
    end
    local launcher = ldb:NewDataObject("Marketplace", {
        type = "launcher",
        text = "Marketplace",
        icon = ns.ICON,
        OnClick = function() ns.Window.Toggle() end,
        OnTooltipShow = function(tooltip)
            tooltip:AddLine("Marketplace", 1, 1, 1)
            tooltip:AddLine("Click to see who in the guild can craft what.", 0.7, 0.7, 0.7)
        end,
    })
    local settings = ns.db.settings
    if not settings.minimap then
        settings.minimap = { hide = settings.minimapButton == false }
    end
    settings.minimapButton = nil
    icon:Register("Marketplace", launcher, settings.minimap)
    ns.minimapIcon = icon
end

function ns.SetMinimapButton(show)
    local settings = ns.db and ns.db.settings
    if not settings then
        return false
    end
    settings.minimap = settings.minimap or {}
    settings.minimap.hide = not show
    local icon = ns.minimapIcon
    if icon then
        if settings.minimap.hide then
            icon:Hide("Marketplace")
        else
            icon:Show("Marketplace")
        end
    end
    return icon ~= nil
end

-- /mkt minimap
function ns.ToggleMinimapButton()
    local icon, settings = ns.minimapIcon, ns.db.settings
    if not icon then
        ns.Print("The minimap button needs LibDBIcon, which isn't loaded.")
        return
    end
    local show = settings.minimap and settings.minimap.hide == true
    ns.SetMinimapButton(show)
    if ns.SettingsPanel then
        ns.SettingsPanel.Refresh()
    end
    ns.Print("Minimap button " .. (show and "shown" or "hidden") .. ".")
end
