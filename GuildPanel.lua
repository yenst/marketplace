local _, ns = ...

local Theme, W, Data = ns.Theme, ns.W, ns.Data

-- Guild addon roster and in-window Settings view inside the Marketplace window:
-- shows who in the guild runs Marketplace, their profession skills, and flat
-- EllesmereUI-styled controls kept in sync with Blizzard's Settings panel.
local GuildPanel = {}
ns.GuildPanel = GuildPanel

local PAD = 14
local HEADER_TOP = -40
local CONTROLS_TOP = -102
local LIST_TOP = -132
local BOTTOM_PAD = 36
local ROSTER_WIDTH = 456
local COLUMN_GAP = 12
local SETTINGS_LEFT = PAD + ROSTER_WIDTH + COLUMN_GAP
local SETTINGS_INNER_PAD = 12
local LIST_HEADER_HEIGHT = 20
local ROW_HEIGHT = 24
local ROWS = 20
local SEARCH_WIDTH = 208
local ONLINE_WIDTH = 98
local MISSING_WIDTH = 114
local SETTING_ROW_HEIGHT = 22
local SECTION_GAP = 10
local DROPDOWN_WIDTH = 148
local ACTION_WIDTH = 116
local ACTION_GAP = 8
local MENU_ROW_HEIGHT = 20
local MENU_WIDTH = 156
local NAME_ALPHA = { missing = 0.75, missing_offline = 0.55 }
local STATUS_ALPHA = { missing = 0.65, missing_offline = 0.45 }

local root, callbacks
local state = { query = "", onlineOnly = false, showMissing = false, offset = 0 }
local model = { all = {}, filtered = {}, summary = {} }
local refreshers = {}
local sectionHeaders = {}
local activeMenu

-- Helpers -------------------------------------------------------------------

local function settings()
    return ns.db and ns.db.settings or {}
end

local function hoverTexture(parent)
    local tex = parent:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints()
    tex:SetColorTexture(1, 1, 1, 0.05)
    tex:Hide()
    return tex
end

local function setClassIcon(tex, class)
    local coords = class and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[class]
    if coords then
        tex:SetTexture("Interface\\TargetingFrame\\UI-Classes-Circles")
        tex:SetTexCoord(unpack(coords))
        tex:Show()
    else
        tex:Hide()
    end
end

local function classColor(class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    return c and { c.r, c.g, c.b, 1 } or Theme.text
end

local function hideMenus()
    if activeMenu then
        activeMenu:Hide()
        activeMenu = nil
    end
end

function GuildPanel.HideMenus()
    hideMenus()
end

local function syncSettingsPanel()
    if ns.SettingsPanel and ns.SettingsPanel.Refresh then
        ns.SettingsPanel.Refresh()
    end
end

local function buildSortChoices(list)
    local out = {}
    for _, item in ipairs(list or {}) do
        out[#out + 1] = { value = item.id or item.key, label = item.label }
    end
    return out
end

local function paintSectionHeaders()
    for _, fs in ipairs(sectionHeaders) do
        fs:SetTextColor(unpack(Theme.accent))
    end
end

Theme.OnChange(paintSectionHeaders)

-- Header & footer -----------------------------------------------------------

local function buildHeader()
    local tile = W.IconTile(root, 44)
    tile:SetPoint("TOPLEFT", PAD, HEADER_TOP)
    tile.icon:SetTexture(ns.ICON)

    root.headTitle = W.Text(root, 15)
    root.headTitle:SetPoint("TOPLEFT", tile, "TOPRIGHT", 10, -4)
    root.headTitle:SetText("Guild & Settings")

    root.headSummary = W.Text(root, 11, Theme.muted)
    root.headSummary:SetPoint("TOPLEFT", root.headTitle, "BOTTOMLEFT", 0, -4)
    root.headSummary:SetPoint("RIGHT", -PAD, 0)

    local line = W.Line(root)
    line:SetPoint("TOPLEFT", PAD, -92)
    line:SetPoint("TOPRIGHT", -PAD, -92)
end

local function buildFooter()
    root.footer = W.Text(root, 11, Theme.muted)
    root.footer:SetPoint("BOTTOMLEFT", 12, 7)

    root.refresh = W.Button(root, "Refresh", 64, 18, function()
        ns.Sync.RequestLatest()
        if callbacks and callbacks.onSyncUpdate then
            callbacks.onSyncUpdate()
        end
    end)
    root.refresh:SetPoint("BOTTOMRIGHT", -12, 4)
    W.Tooltip(root.refresh, function(tip)
        tip:AddLine("Refresh")
        tip:AddLine("Checks the guild for online Marketplace users and newer recipes.", 1, 1, 1, true)
    end)

    root.syncText = W.Text(root, 11, Theme.muted, "RIGHT")
    root.syncText:SetPoint("RIGHT", root.refresh, "LEFT", -8, 0)
end

-- Left column: Guild addon roster -------------------------------------------

local function buildRosterFilters()
    root.search = W.SearchBox(root, SEARCH_WIDTH, "Search members or skills", function(text)
        state.query, state.offset = text, 0
        GuildPanel.ApplyFilters()
    end)
    root.search:SetPoint("TOPLEFT", PAD, CONTROLS_TOP)
    root.search:HookScript("OnEditFocusGained", hideMenus)

    root.onlineToggle = W.Toggle(root, "Online only", function()
        return state.onlineOnly
    end, function(v)
        state.onlineOnly, state.offset = v, 0
        hideMenus()
        GuildPanel.ApplyFilters()
    end)
    root.onlineToggle:SetWidth(ONLINE_WIDTH)
    root.onlineToggle:SetPoint("LEFT", root.search, "RIGHT", 12, 0)

    root.missingToggle = W.Toggle(root, "Show missing", function()
        return state.showMissing
    end, function(v)
        state.showMissing, state.offset = v, 0
        hideMenus()
        GuildPanel.ApplyFilters()
    end)
    root.missingToggle:SetWidth(MISSING_WIDTH)
    root.missingToggle:SetPoint("LEFT", root.onlineToggle, "RIGHT", 10, 0)
    W.Tooltip(root.missingToggle, function(tip)
        tip:AddLine("Show missing")
        tip:AddLine("Include all guildmates who haven't been seen running Marketplace yet.", 1, 1, 1, true)
    end)
end

local function buildPanelStrip(panel, title)
    local header = CreateFrame("Frame", nil, panel)
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(LIST_HEADER_HEIGHT)
    local bg = header:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, 0.03)
    local line = W.Line(header)
    line:SetPoint("BOTTOMLEFT")
    line:SetPoint("BOTTOMRIGHT")
    if title then
        local lbl = W.Text(header, 11, Theme.muted)
        lbl:SetPoint("LEFT", 10, 0)
        lbl:SetText(title)
    end
    return header
end

local function showMemberTooltip(row)
    local u = row.user
    if not u then
        return
    end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    local c = classColor(u.class)
    GameTooltip:AddLine(u.name, c[1], c[2], c[3])
    if u.status == "you" then
        GameTooltip:AddLine("Your character · Marketplace active", Theme.online[1], Theme.online[2], Theme.online[3])
    elseif u.status == "addon" then
        GameTooltip:AddLine("Online with Marketplace active", Theme.online[1], Theme.online[2], Theme.online[3])
    elseif u.status == "noaddon" then
        GameTooltip:AddLine("Online · synced earlier (addon not heard this session)", 0.8, 0.8, 0.8, true)
    elseif u.status == "missing" then
        GameTooltip:AddLine("Online · Marketplace not detected", 0.65, 0.65, 0.65)
    elseif u.status == "missing_offline" then
        local seen = u.lastOnline and (" · last online " .. Data.Ago(u.lastOnline) .. " ago") or ""
        GameTooltip:AddLine("Offline · Marketplace not detected" .. seen, 0.55, 0.55, 0.55)
    else
        GameTooltip:AddLine("Offline · synced with Marketplace", 0.65, 0.65, 0.65)
    end
    local profs = {}
    for _, p in pairs(u.professions or {}) do
        if p.name and p.name ~= "" then
            profs[#profs + 1] = p
        end
    end
    table.sort(profs, function(a, b) return (a.skill or 0) > (b.skill or 0) end)
    for _, p in ipairs(profs) do
        local sk = Data.FormatSkill(p.skill, p.maxSkill)
        GameTooltip:AddDoubleLine(p.name, sk, 0.9, 0.9, 0.9, 0.7, 0.7, 0.7)
    end
    if u.hasRecipes then
        GameTooltip:AddLine("Click to browse their recipes", Theme.accent[1], Theme.accent[2], Theme.accent[3])
    end
    GameTooltip:Show()
end

local function buildRosterRow(list, index)
    local row = CreateFrame("Button", nil, list)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 3, -LIST_HEADER_HEIGHT - 3 - (index - 1) * ROW_HEIGHT)
    row:SetPoint("TOPRIGHT", -12, -LIST_HEADER_HEIGHT - 3 - (index - 1) * ROW_HEIGHT)
    row.hover = hoverTexture(row)

    row.dot = row:CreateTexture(nil, "ARTWORK")
    row.dot:SetSize(6, 6)
    row.dot:SetPoint("LEFT", 6, 0)

    row.class = row:CreateTexture(nil, "ARTWORK")
    row.class:SetSize(15, 15)
    row.class:SetPoint("LEFT", 16, 0)

    row.name = W.Text(row, 12)
    row.name:SetPoint("LEFT", 36, 0)
    row.name:SetWidth(156)

    row.status = W.Text(row, 11, Theme.muted, "RIGHT")
    row.status:SetWidth(76)
    row.status:SetPoint("RIGHT", -6, 0)

    row.profs = W.Text(row, 11, Theme.muted)
    row.profs:SetPoint("LEFT", 196, 0)
    row.profs:SetPoint("RIGHT", row.status, "LEFT", -8, 0)

    row:SetScript("OnEnter", function(self)
        self.hover:Show()
        showMemberTooltip(self)
    end)
    row:SetScript("OnLeave", function(self)
        self.hover:Hide()
        GameTooltip:Hide()
    end)
    row:SetScript("OnClick", function(self)
        hideMenus()
        if self.user and self.user.hasRecipes and callbacks and callbacks.onSelectMember then
            callbacks.onSelectMember(self.user.key)
        end
    end)
    return row
end

local function buildRosterList()
    local list = W.Panel(root, "inset")
    list:SetPoint("TOPLEFT", PAD, LIST_TOP)
    list:SetPoint("BOTTOMLEFT", PAD, BOTTOM_PAD)
    list:SetWidth(ROSTER_WIDTH)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        local maxOffset = math.max(0, #model.filtered - ROWS)
        state.offset = math.max(0, math.min(maxOffset, state.offset - delta * 3))
        GuildPanel.DrawRoster()
    end)

    local header = buildPanelStrip(list)
    local hMember = W.Text(header, 11, Theme.muted)
    hMember:SetPoint("LEFT", 38, 0)
    hMember:SetText("Member")
    local hProf = W.Text(header, 11, Theme.muted)
    hProf:SetPoint("LEFT", 198, 0)
    hProf:SetText("Professions")
    local hStatus = W.Text(header, 11, Theme.muted, "RIGHT")
    hStatus:SetPoint("RIGHT", -18, 0)
    hStatus:SetText("Status")

    root.rows = {}
    for i = 1, ROWS do
        root.rows[i] = buildRosterRow(list, i)
    end

    root.scroll = W.ScrollBar(list, function(offset)
        state.offset = offset
        GuildPanel.DrawRoster()
    end)
    root.scroll:SetPoint("TOPRIGHT", -3, -LIST_HEADER_HEIGHT - 3)
    root.scroll:SetPoint("BOTTOMRIGHT", -3, 4)

    root.empty = W.Text(list, 12, Theme.muted, "CENTER")
    root.empty:SetPoint("LEFT", 24, 0)
    root.empty:SetPoint("RIGHT", -24, 0)
    root.empty:SetWordWrap(true)
    root.rosterPanel = list
end

-- Right column: Settings ----------------------------------------------------

local function addSection(panel, title, y)
    if y < -LIST_HEADER_HEIGHT - 16 then
        local rule = W.Line(panel)
        rule:SetPoint("TOPLEFT", SETTINGS_INNER_PAD, y)
        rule:SetPoint("TOPRIGHT", -SETTINGS_INNER_PAD, y)
        y = y - SECTION_GAP
    end
    local lbl = W.Text(panel, 11, Theme.accent)
    lbl:SetPoint("TOPLEFT", SETTINGS_INNER_PAD, y)
    lbl:SetText(title)
    sectionHeaders[#sectionHeaders + 1] = lbl
    return y - 18
end

local function addSettingToggle(panel, label, y, get, set, tipBody)
    local toggle = W.Toggle(panel, label, get, function(v)
        hideMenus()
        set(v)
        GuildPanel.RefreshSettings()
        syncSettingsPanel()
    end)
    toggle:SetPoint("TOPLEFT", SETTINGS_INNER_PAD, y)
    toggle:SetPoint("TOPRIGHT", -SETTINGS_INNER_PAD, y)
    if tipBody then
        W.Tooltip(toggle, function(tip)
            tip:AddLine(label)
            tip:AddLine(tipBody, 1, 1, 1, true)
        end)
    end
    refreshers[#refreshers + 1] = function() toggle:Update() end
    return y - SETTING_ROW_HEIGHT, toggle
end

local function buildChoiceMenu(anchor, choices, get, set)
    local menu = W.Panel(root, "popup")
    menu:SetSize(MENU_WIDTH, #choices * MENU_ROW_HEIGHT + 8)
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:EnableMouse(true)
    menu:Hide()
    menu.rows = {}
    for i, c in ipairs(choices) do
        local row = CreateFrame("Button", nil, menu)
        row:SetHeight(MENU_ROW_HEIGHT)
        row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * MENU_ROW_HEIGHT)
        row:SetPoint("TOPRIGHT", -4, -4 - (i - 1) * MENU_ROW_HEIGHT)
        row.hover = hoverTexture(row)
        row.label = W.Text(row, 11)
        row.label:SetPoint("LEFT", 8, 0)
        row.label:SetPoint("RIGHT", -8, 0)
        row.label:SetText(c.label)
        row.value = c.value
        row:SetScript("OnEnter", function(self) self.hover:Show() end)
        row:SetScript("OnLeave", function(self) self.hover:Hide() end)
        row:SetScript("OnClick", function(self)
            set(self.value)
            hideMenus()
            GuildPanel.RefreshSettings()
            syncSettingsPanel()
        end)
        menu.rows[i] = row
    end
    function menu:SyncColors()
        local cur = get()
        for _, row in ipairs(self.rows) do
            row.label:SetTextColor(unpack(row.value == cur and Theme.accent or Theme.text))
        end
    end
    menu:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -2)
    return menu
end

local function addSettingDropdown(panel, label, y, choices, get, set, tipBody)
    local lbl = W.Text(panel, 11, Theme.muted)
    lbl:SetPoint("TOPLEFT", SETTINGS_INNER_PAD, y - 5)
    lbl:SetText(label)

    local menu
    local btn = W.DropdownButton(panel, "", DROPDOWN_WIDTH, function()
        local show = not menu:IsShown()
        hideMenus()
        if show then
            menu:SyncColors()
            menu:Show()
            activeMenu = menu
        end
    end)
    btn:SetPoint("TOPRIGHT", -SETTINGS_INNER_PAD, y)
    menu = buildChoiceMenu(btn, choices, get, set)
    if tipBody then
        W.Tooltip(btn, function(tip)
            tip:AddLine(label)
            tip:AddLine(tipBody, 1, 1, 1, true)
        end)
    end
    local function sync()
        local cur = get()
        for _, c in ipairs(choices) do
            if c.value == cur then
                btn:SetLabel(c.label)
                return
            end
        end
        btn:SetLabel(choices[1] and choices[1].label or "?")
    end
    refreshers[#refreshers + 1] = sync
    sync()
    return y - 30, btn
end

local function buildGeneralSettings(panel, y)
    y = addSection(panel, "General", y)
    y = addSettingToggle(panel, "Show minimap button", y,
        function()
            local m = settings().minimap
            return not (m and m.hide == true)
        end,
        function(v)
            if ns.SetMinimapButton then ns.SetMinimapButton(v) end
        end,
        "Show or hide the Marketplace minimap launcher button.")
    y = addSettingToggle(panel, "Item & pattern tooltips", y,
        function() return settings().tooltips ~= false end,
        function(v) settings().tooltips = v end,
        "Show who in your guild can craft an item or learn a recipe pattern on tooltips.")
    y = addSettingToggle(panel, "Guild window tab", y,
        function() return settings().guildTab ~= false end,
        function(v)
            settings().guildTab = v
            if ns.GuildTab then ns.GuildTab.Update() end
        end,
        "Show the Marketplace side tab on Blizzard's Guild & Communities window.")
    y = addSettingToggle(panel, "Sync debug output", y,
        function() return settings().debug == true end,
        function(v) settings().debug = v end,
        "Print recipe and auction sync activity to chat.")
    return y - 6
end

local function buildAuctionSettings(panel, y)
    y = addSection(panel, "Auction House", y)
    y = addSettingToggle(panel, "Show Auction House tab", y,
        function() return settings().ahTab ~= false end,
        function(v)
            settings().ahTab = v
            if ns.Window then ns.Window.Refresh() end
        end,
        "Show the Auction House prices tab on the right side of the Marketplace window.")
    y = addSettingToggle(panel, "Guild price sync", y,
        function() return settings().ahSync ~= false end,
        function(v)
            settings().ahSync = v
            if not v and ns.AuctionSync then ns.AuctionSync.Reset() end
            if ns.AuctionTab then ns.AuctionTab.DrawSync() end
        end,
        "Master toggle for sharing and receiving auction price scans with your guild.")
    y = addSettingToggle(panel, "Auto-sync in background", y,
        function() return settings().ahAutoSync ~= false end,
        function(v)
            settings().ahAutoSync = v
            if v and ns.AuctionSync then ns.AuctionSync.PassiveCheck(true) end
        end,
        "Passively sync newer auction scans in the background with guildmates without needing the window open.")
    y = addSettingToggle(panel, "Import into Auctionator", y,
        function() return settings().ahImport ~= false end,
        function(v) settings().ahImport = v end,
        "Merge newer guild-synced prices into Auctionator's own database and tooltips.")
    return y - 6
end

local function buildDefaultSettings(panel, y)
    y = addSection(panel, "Defaults", y)
    y = addSettingDropdown(panel, "Recipe sort", y,
        buildSortChoices(Data.SORTS),
        function() return settings().sort or "name" end,
        function(v)
            if ns.Window and ns.Window.SetSort then
                ns.Window.SetSort(v)
            else
                settings().sort = v
            end
        end,
        "Default sort order for recipes in the Professions tab.")
    y = addSettingDropdown(panel, "Auction sort", y,
        buildSortChoices(ns.AH and ns.AH.SORTS),
        function() return settings().ahSort or "price_desc" end,
        function(v)
            if ns.AuctionTab and ns.AuctionTab.SetSort then
                ns.AuctionTab.SetSort(v)
            else
                settings().ahSort = v
            end
        end,
        "Default sort order for items in the Auction House tab.")
    return y - 6
end

local function buildActionSettings(panel, y)
    y = addSection(panel, "Actions", y)
    local resetBtn = W.Button(panel, "Reset Position", ACTION_WIDTH, 22, function()
        hideMenus()
        if ns.Window and ns.Window.ResetPosition then
            ns.Window.ResetPosition()
        end
        ns.Print("Window position reset.")
    end)
    resetBtn:SetPoint("TOPLEFT", SETTINGS_INNER_PAD, y)
    W.Tooltip(resetBtn, function(tip)
        tip:AddLine("Reset Position")
        tip:AddLine("Move the Marketplace window back to the center of the screen.", 1, 1, 1, true)
    end)

    local clearBtn = W.Button(panel, "Clear Names", ACTION_WIDTH, 22, function()
        hideMenus()
        if ns.AuctionTab and ns.AuctionTab.ClearNameCache then
            ns.AuctionTab.ClearNameCache()
        end
        ns.Print("Cleared cached Auction House item names.")
    end)
    clearBtn:SetPoint("LEFT", resetBtn, "RIGHT", ACTION_GAP, 0)
    W.Tooltip(clearBtn, function(tip)
        tip:AddLine("Clear Name Cache")
        tip:AddLine("Clear saved Auction House item names so they reload fresh from the game client.", 1, 1, 1, true)
    end)
    root.resetPosBtn = resetBtn
    root.clearNamesBtn = clearBtn
end

local function buildSettingsColumn()
    local panel = W.Panel(root, "inset")
    panel:SetPoint("TOPLEFT", SETTINGS_LEFT, CONTROLS_TOP)
    panel:SetPoint("BOTTOMRIGHT", -PAD, BOTTOM_PAD)
    buildPanelStrip(panel, "Settings")

    local y = -LIST_HEADER_HEIGHT - 12
    y = buildGeneralSettings(panel, y)
    y = buildAuctionSettings(panel, y)
    y = buildDefaultSettings(panel, y)
    buildActionSettings(panel, y)
    root.settingsPanel = panel
end

-- Drawing -------------------------------------------------------------------

local function formatSummary(guild, s)
    if not guild then
        return "Not in a guild  ·  settings apply account-wide"
    end
    local parts = { guild }
    if (s.onlineTotal or 0) > 0 then
        parts[#parts + 1] = string.format("%d of %d online running Marketplace", s.onlineAddon or 0, s.onlineTotal)
    else
        parts[#parts + 1] = ns.Plural(s.onlineAddon or 0, "member") .. " running Marketplace"
    end
    parts[#parts + 1] = string.format("%d synced", s.syncedTotal or 0)
    return table.concat(parts, "  ·  ")
end

local function drawRow(row, u, now)
    row.user = u
    row:SetShown(u ~= nil)
    if not u then
        return
    end
    local onlineState = u.online
    local activeAddon = u.active
    row.dot:SetShown(u.hasAddon)
    if u.hasAddon then
        row.dot:SetColorTexture(unpack(onlineState and Theme.online or Theme.offline))
        row.dot:SetAlpha(u.status == "noaddon" and 0.45 or 1)
    end

    setClassIcon(row.class, u.class)
    row.class:SetDesaturated(not onlineState or not u.hasAddon)
    row.class:SetAlpha((onlineState and u.hasAddon) and 1 or 0.5)

    row.name:SetText(u.name)
    row.name:SetTextColor(unpack((onlineState and u.hasAddon) and classColor(u.class) or Theme.muted))
    row.name:SetAlpha(NAME_ALPHA[u.status] or 1)

    if u.profText ~= "" then
        row.profs:SetText(u.profText)
        row.profs:SetAlpha(onlineState and 0.9 or 0.65)
    elseif activeAddon then
        row.profs:SetText("No professions scanned")
        row.profs:SetAlpha(0.45)
    else
        row.profs:SetText("")
    end

    local statusText = Data.GuildUserStatusText(u, now)
    if activeAddon then
        row.status:SetText("|T" .. ns.ICON .. ":12:12|t " .. statusText)
        row.status:SetTextColor(unpack(Theme.online))
        row.status:SetAlpha(1)
    elseif u.status == "noaddon" then
        row.status:SetText(statusText)
        row.status:SetTextColor(unpack(Theme.text))
        row.status:SetAlpha(0.8)
    else
        row.status:SetText(statusText)
        row.status:SetTextColor(unpack(Theme.muted))
        row.status:SetAlpha(STATUS_ALPHA[u.status] or 0.85)
    end
end

function GuildPanel.DrawRoster()
    if not root then
        return
    end
    local items = model.filtered
    local maxOffset = math.max(0, #items - ROWS)
    state.offset = math.max(0, math.min(state.offset, maxOffset))
    local now = ns.Now()
    for i, row in ipairs(root.rows) do
        drawRow(row, items[state.offset + i], now)
    end
    root.scroll:Update(state.offset, ROWS, #items)

    if #items == 0 then
        if not IsInGuild() then
            root.empty:SetText("Join a guild to see who is running Marketplace.")
        else
            root.empty:SetText("No guildmates match your filter.")
        end
    else
        root.empty:SetText("")
    end
    local countText = ns.Plural(#items, "member")
    root.footer:SetText("Showing " .. countText .. "  ·  click a crafter to browse their recipes")
end

function GuildPanel.ApplyFilters()
    model.filtered = Data.FilterGuildUsers(model.all, state)
    GuildPanel.DrawRoster()
end

function GuildPanel.RefreshSettings()
    for _, fn in ipairs(refreshers) do
        fn()
    end
end

function GuildPanel.DrawSync()
    if not (root and root.syncText and root.refresh) then
        return
    end
    local phase, got, total = ns.Sync.RefreshState()
    local cooldown = ns.Sync.RefreshCooldown and ns.Sync.RefreshCooldown() or 0
    root.syncText:SetText(Data.RefreshText(phase, got, total))
    root.refresh:SetDisabled(not IsInGuild() or phase == "checking" or phase == "updating" or cooldown > 0)
end

-- Public lifecycle ----------------------------------------------------------

function GuildPanel.Build(parent, opts)
    callbacks = opts
    root = CreateFrame("Frame", nil, parent)
    root:SetAllPoints()
    root:Hide()
    root:HookScript("OnHide", hideMenus)

    buildHeader()
    buildRosterFilters()
    buildRosterList()
    buildSettingsColumn()
    buildFooter()
    return root
end

function GuildPanel.Refresh(ctx)
    if not root then
        return
    end
    local guild = ctx and ctx.guild or (IsInGuild() and GetGuildInfo("player") or nil)
    model.all, model.summary = Data.GuildUsers(ctx or {})
    root.headSummary:SetText(formatSummary(guild, model.summary))
    GuildPanel.ApplyFilters()
    GuildPanel.RefreshSettings()
    GuildPanel.DrawSync()
end
