local _, ns = ...

-- Native Blizzard Settings panel (Options -> AddOns -> Marketplace), styled
-- after MDTHelper's canvas layout. Exposes all Marketplace and Auctionator
-- sync toggles, default sort orders, and quick actions.
local SettingsPanel = {}
ns.SettingsPanel = SettingsPanel

local PANEL_WIDTH = 440
local PANEL_HEIGHT = 440
local LEFT_PAD = 16
local COL_OFFSET = 220
local ROW_GAP = -4

local optionsFrame
local categoryID
local refreshers = {}

local function settings()
    return ns.db and ns.db.settings or {}
end

local function attachTooltip(widget, title, body)
    if not body then
        return
    end
    widget:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 1, 1, 1)
        GameTooltip:AddLine(body, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- Widget builders -----------------------------------------------------------

local lastWidget

local function makeSection(title, topGap)
    local lbl = optionsFrame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    lbl:SetPoint("TOPLEFT", lastWidget, "BOTTOMLEFT", 0, topGap or -14)
    lbl:SetText(title)
    lastWidget = lbl
    return lbl
end

local function wireCheckbox(cb, label, getFunc, setFunc, tooltip)
    local text = cb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    text:SetPoint("LEFT", cb, "RIGHT", 4, 1)
    text:SetText(label)

    local function sync()
        cb:SetChecked(getFunc() == true)
    end
    cb:SetScript("OnShow", sync)
    cb:SetScript("OnClick", function(self)
        setFunc(self:GetChecked() == true)
        SettingsPanel.Refresh()
    end)
    attachTooltip(cb, label, tooltip)
    refreshers[#refreshers + 1] = sync
    sync()
end

local function makeCheckbox(label, getFunc, setFunc, tooltip)
    local cb = CreateFrame("CheckButton", nil, optionsFrame, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", lastWidget, "BOTTOMLEFT", 0, ROW_GAP)
    wireCheckbox(cb, label, getFunc, setFunc, tooltip)
    lastWidget = cb
    return cb
end

local function makeCheckboxPair(lbl1, get1, set1, tip1, lbl2, get2, set2, tip2)
    local cb1 = makeCheckbox(lbl1, get1, set1, tip1)
    local cb2 = CreateFrame("CheckButton", nil, optionsFrame, "UICheckButtonTemplate")
    cb2:SetPoint("LEFT", cb1, "LEFT", COL_OFFSET, 0)
    wireCheckbox(cb2, lbl2, get2, set2, tip2)
    return cb1, cb2
end

local function makeDropdown(label, choices, getFunc, setFunc, tooltip)
    local container = CreateFrame("Frame", nil, optionsFrame)
    container:SetSize(360, 26)
    container:SetPoint("TOPLEFT", lastWidget, "BOTTOMLEFT", 2, -6)

    local lbl = container:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    lbl:SetPoint("LEFT", 0, 0)
    lbl:SetText(label .. ":")

    local btn = CreateFrame("Button", nil, container, "BackdropTemplate")
    btn:SetSize(160, 20)
    btn:SetPoint("LEFT", lbl, "RIGHT", 8, 0)
    btn:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
    btn:SetBackdropColor(0.1, 0.1, 0.1, 0.8)
    btn:SetBackdropBorderColor(0.4, 0.4, 0.4, 1)

    local btnText = btn:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    btnText:SetPoint("CENTER")

    local function sync()
        local cur = getFunc()
        for _, c in ipairs(choices) do
            if c.value == cur then
                btnText:SetText(c.label)
                return
            end
        end
        btnText:SetText(choices[1] and choices[1].label or "?")
    end

    btn:SetScript("OnClick", function()
        local cur = getFunc()
        for i, c in ipairs(choices) do
            if c.value == cur then
                local nextChoice = choices[(i % #choices) + 1]
                setFunc(nextChoice.value)
                sync()
                return
            end
        end
        if choices[1] then
            setFunc(choices[1].value)
            sync()
        end
    end)
    btn:SetScript("OnShow", sync)
    attachTooltip(btn, label, tooltip)
    refreshers[#refreshers + 1] = sync
    sync()

    lastWidget = container
    return container
end

local function makeActionButton(label, width, anchor, onClick, tooltip)
    local btn = CreateFrame("Button", nil, optionsFrame, "UIPanelButtonTemplate")
    btn:SetSize(width, 24)
    if anchor then
        btn:SetPoint("LEFT", anchor, "RIGHT", 8, 0)
    else
        btn:SetPoint("TOPLEFT", lastWidget, "BOTTOMLEFT", 0, -10)
        lastWidget = btn
    end
    btn:SetText(label)
    btn:SetScript("OnClick", onClick)
    attachTooltip(btn, label, tooltip)
    return btn
end

-- Panel construction --------------------------------------------------------

local function buildChoices(list)
    local out = {}
    for _, item in ipairs(list or {}) do
        out[#out + 1] = { value = item.id, label = item.label }
    end
    return out
end

local function buildPanel()
    optionsFrame = CreateFrame("Frame")
    optionsFrame:SetSize(PANEL_WIDTH, PANEL_HEIGHT)
    optionsFrame.name = ns.TITLE
    optionsFrame:Hide()

    local header = optionsFrame:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", LEFT_PAD, -16)
    header:SetText(ns.TITLE)

    local subtitle = optionsFrame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -4)
    subtitle:SetText("Browse guild professions, recipes, and shared Auctionator prices.")
    lastWidget = subtitle

    -- General ---------------------------------------------------------------
    makeSection("General", -14)

    makeCheckboxPair(
        "Show Minimap Button",
        function()
            local m = settings().minimap
            return not (m and m.hide == true)
        end,
        function(v)
            if ns.SetMinimapButton then
                ns.SetMinimapButton(v)
            end
        end,
        "Show or hide the Marketplace minimap launcher button.",
        "Item & Pattern Tooltips",
        function() return settings().tooltips ~= false end,
        function(v) settings().tooltips = v end,
        "Show who in your guild can craft an item or learn a recipe pattern on tooltips.")

    makeCheckboxPair(
        "Show Guild Window Tab",
        function() return settings().guildTab ~= false end,
        function(v)
            settings().guildTab = v
            if ns.GuildTab then
                ns.GuildTab.Update()
            end
        end,
        "Show the Marketplace side tab on Blizzard's Guild & Communities window.",
        "Sync Debug Output",
        function() return settings().debug == true end,
        function(v) settings().debug = v end,
        "Print recipe and Auctionator guild sync activity to chat.")

    makeDropdown(
        "Default Recipe Sort",
        buildChoices(ns.Data and ns.Data.SORTS),
        function() return settings().sort or "name" end,
        function(v)
            if ns.Window and ns.Window.SetSort then
                ns.Window.SetSort(v)
            else
                settings().sort = v
            end
        end,
        "How recipes are sorted in the Professions tab (click to cycle).")

    -- Auctionator & Price Sync ----------------------------------------------
    makeSection("Auctionator & Guild Price Sync", -16)

    makeCheckboxPair(
        "Show Auction House Tab",
        function() return settings().ahTab ~= false end,
        function(v)
            settings().ahTab = v
            if ns.Window then
                ns.Window.Refresh()
            end
        end,
        "Show the Auction House prices tab on the right side of the Marketplace window.",
        "Guild Auctionator Sync",
        function() return settings().ahSync ~= false end,
        function(v)
            settings().ahSync = v
            if not v and ns.AuctionSync then
                ns.AuctionSync.Reset()
            end
            if ns.AuctionTab then
                ns.AuctionTab.DrawSync()
            end
        end,
        "Master toggle for sharing and receiving Auctionator price scans with your guild.")

    makeCheckboxPair(
        "Auto-Sync in Background",
        function() return settings().ahAutoSync ~= false end,
        function(v)
            settings().ahAutoSync = v
            if v and ns.AuctionSync then
                ns.AuctionSync.PassiveCheck(true)
            end
        end,
        "Passively sync newer full Auctionator scans in the background with other guild Auctionator users (at login, periodically, and after scans) without needing the window open.",
        "Import into Auctionator",
        function() return settings().ahImport ~= false end,
        function(v) settings().ahImport = v end,
        "Merge newer guild-synced prices into Auctionator's own database and tooltips. When unchecked, prices are only used inside Marketplace.")

    makeDropdown(
        "Default Auction Sort",
        buildChoices(ns.AH and ns.AH.SORTS),
        function() return settings().ahSort or "price_desc" end,
        function(v)
            if ns.AuctionTab and ns.AuctionTab.SetSort then
                ns.AuctionTab.SetSort(v)
            else
                settings().ahSort = v
            end
        end,
        "How items are sorted in the Auction House tab (click to cycle).")

    -- Actions ---------------------------------------------------------------
    makeSection("Actions", -16)

    local openBtn = makeActionButton("Open Marketplace", 136, nil, function()
        if ns.Window then
            ns.Window.Show()
        end
    end, "Open the Marketplace browser window.")

    local resetBtn = makeActionButton("Reset Position", 122, openBtn, function()
        if ns.Window and ns.Window.ResetPosition then
            ns.Window.ResetPosition()
        end
        ns.Print("Window position reset.")
    end, "Move the Marketplace window back to the center of the screen.")

    makeActionButton("Clear Name Cache", 136, resetBtn, function()
        if ns.AuctionTab and ns.AuctionTab.ClearNameCache then
            ns.AuctionTab.ClearNameCache()
        end
        ns.Print("Cleared cached Auction House item names.")
    end, "Clear Marketplace's saved item name cache so names reload fresh from the game client.")

    optionsFrame.OnCommit = function() end
    optionsFrame.OnDefault = function() end
    optionsFrame.OnRefresh = function() SettingsPanel.Refresh() end
end

local function registerPanel()
    if _G.Settings and type(_G.Settings.RegisterCanvasLayoutCategory) == "function" then
        local ok, cat = pcall(_G.Settings.RegisterCanvasLayoutCategory, optionsFrame, ns.TITLE)
        if ok and cat then
            pcall(_G.Settings.RegisterAddOnCategory, cat)
            categoryID = cat.GetID and cat:GetID() or nil
        end
    elseif type(_G.InterfaceOptions_AddCategory) == "function" then
        pcall(_G.InterfaceOptions_AddCategory, optionsFrame)
    end
end

function SettingsPanel.Init()
    if optionsFrame then
        return
    end
    buildPanel()
    registerPanel()
end

function SettingsPanel.Refresh()
    for _, fn in ipairs(refreshers) do
        fn()
    end
end

function SettingsPanel.Open()
    if not optionsFrame then
        SettingsPanel.Init()
    end
    SettingsPanel.Refresh()
    if categoryID and _G.Settings and type(_G.Settings.OpenToCategory) == "function" then
        _G.Settings.OpenToCategory(categoryID)
    elseif type(_G.InterfaceOptionsFrame_OpenToCategory) == "function" then
        _G.InterfaceOptionsFrame_OpenToCategory(optionsFrame)
    else
        ns.Print("Open Game Menu -> Options -> AddOns -> Marketplace to change settings.")
    end
end

function SettingsPanel.Frame()
    return optionsFrame
end

function SettingsPanel.CategoryID()
    return categoryID
end
