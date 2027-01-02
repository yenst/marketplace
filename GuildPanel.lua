local _, ns = ...

local Theme, W, Data = ns.Theme, ns.W, ns.Data

-- Guild addon roster and in-window Settings view inside the Marketplace window:
-- shows who in the guild runs Marketplace, their profession skills, and flat
-- EllesmereUI-styled controls kept in sync with Blizzard's Settings panel.
local GuildPanel = {}
ns.GuildPanel = GuildPanel

local PAD = 14
local HEADER_TOP = -40
local CONTROLS_TOP = -68
local LIST_TOP = -98
local BOTTOM_PAD = W.BROWSER_CONTENT_BOTTOM
local ROSTER_WIDTH = 456
local COLUMN_GAP = 12
local SETTINGS_LEFT = PAD + ROSTER_WIDTH + COLUMN_GAP
local SETTINGS_INNER_PAD = 12
local LIST_INSET = 3
local ROW_HEIGHT = 24
local ROWS = 22
local DOT_SIZE = 6
local NAME_LEFT = 20
local NAME_WIDTH = 160
local PROFS_LEFT = NAME_LEFT + NAME_WIDTH + 8
local PROF_SLOT_WIDTH = 46
local PROF_ICON_SIZE = 14
local PRIMARY_SLOTS = 2
local SECONDARY_GAP = 12
local UNKNOWN_PROF_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
local NO_ADDON_ALPHA = 0.6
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
local NO_GUILD_TITLE = "Not in a guild"
-- Tooltip explanation of each Data.GuildUsers status; the row itself only
-- shows a dot (green while Marketplace is active).
local STATUS_DETAIL = {
    you = "Your character",
    addon = "Online with Marketplace",
    noaddon = "Online, Marketplace not heard this session",
    offline = "Offline, synced earlier",
    missing = "Online, no Marketplace",
    missing_offline = "Offline, no Marketplace",
}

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
    root.headTitle = W.Text(root, 15)
    root.headTitle:SetPoint("TOPLEFT", PAD, HEADER_TOP)

    root.headSummary = W.Text(root, 11, Theme.muted)
    root.headSummary:SetPoint("BOTTOMLEFT", root.headTitle, "BOTTOMRIGHT", 10, 1)
end

local function buildFooter()
    root.footer, root.refresh, root.syncText = W.RefreshFooter(root, function()
        ns.Sync.RequestLatest()
        if callbacks and callbacks.onSyncUpdate then
            callbacks.onSyncUpdate()
        end
    end, "Checks the guild for online Marketplace users and newer recipes.")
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

local function statusDetail(u)
    local detail = STATUS_DETAIL[u.status]
    if not u.online and u.lastOnline then
        return detail .. ", last online " .. Data.Ago(u.lastOnline) .. " ago"
    end
    return detail
end

local function addProfessionLines(tip, professions)
    local profs = {}
    for _, p in pairs(professions) do
        if p.name and p.name ~= "" then
            profs[#profs + 1] = p
        end
    end
    table.sort(profs, function(a, b) return (a.skill or 0) > (b.skill or 0) end)
    for _, p in ipairs(profs) do
        tip:AddDoubleLine(p.name, Data.FormatSkill(p.skill, p.maxSkill), 0.9, 0.9, 0.9, 0.7, 0.7, 0.7)
    end
end

local function showMemberTooltip(row)
    local u = row.user
    if not u then
        return
    end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    local name = classColor(u.class)
    local status = u.active and Theme.online or Theme.muted
    GameTooltip:AddLine(u.name, name[1], name[2], name[3])
    GameTooltip:AddLine(statusDetail(u), status[1], status[2], status[3], true)
    if u.updated then
        local age = Data.Ago(math.max(0, ns.Now() - u.updated))
        GameTooltip:AddLine("Recipes synced " .. age .. " ago", Theme.muted[1], Theme.muted[2], Theme.muted[3])
    end
    addProfessionLines(GameTooltip, u.professions)
    if u.hasRecipes then
        GameTooltip:AddLine("Click to browse their recipes", Theme.accent[1], Theme.accent[2], Theme.accent[3])
    end
    GameTooltip:Show()
end

-- One "[icon] skill" column of a roster row; the secondary professions sit
-- slightly apart from the two primary ones.
local function buildProfSlot(row, index)
    local left = PROFS_LEFT + (index - 1) * PROF_SLOT_WIDTH
    if index > PRIMARY_SLOTS then
        left = left + SECONDARY_GAP
    end
    local slot = {}
    slot.icon = row:CreateTexture(nil, "ARTWORK")
    slot.icon:SetSize(PROF_ICON_SIZE, PROF_ICON_SIZE)
    slot.icon:SetPoint("LEFT", left, 0)
    slot.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    slot.skill = W.Text(row, 11, Theme.muted)
    slot.skill:SetPoint("LEFT", slot.icon, "RIGHT", 4, 0)
    return slot
end

local function buildRosterRow(list, index)
    local row = CreateFrame("Button", nil, list)
    row:SetHeight(ROW_HEIGHT)
    local top = -LIST_INSET - (index - 1) * ROW_HEIGHT
    row:SetPoint("TOPLEFT", LIST_INSET, top)
    row:SetPoint("TOPRIGHT", -12, top)
    row.hover = hoverTexture(row)
    local divider = W.Line(row)
    divider:SetPoint("BOTTOMLEFT")
    divider:SetPoint("BOTTOMRIGHT")

    row.dot = row:CreateTexture(nil, "ARTWORK")
    row.dot:SetSize(DOT_SIZE, DOT_SIZE)
    row.dot:SetPoint("LEFT", 6, 0)

    row.name = W.Text(row, 12)
    row.name:SetPoint("LEFT", NAME_LEFT, 0)
    row.name:SetWidth(NAME_WIDTH)

    row.slots = {}
    for i = 1, #Data.ProfessionSlots() do
        row.slots[i] = buildProfSlot(row, i)
    end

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

    root.rows = {}
    for i = 1, ROWS do
        root.rows[i] = buildRosterRow(list, i)
    end

    root.scroll = W.ScrollBar(list, function(offset)
        state.offset = offset
        GuildPanel.DrawRoster()
    end)
    root.scroll:SetPoint("TOPRIGHT", -LIST_INSET, -LIST_INSET)
    root.scroll:SetPoint("BOTTOMRIGHT", -LIST_INSET, LIST_INSET)

    root.empty = W.Text(list, 12, Theme.muted, "CENTER")
    root.empty:SetPoint("LEFT", 24, 0)
    root.empty:SetPoint("RIGHT", -24, 0)
    root.empty:SetWordWrap(true)
    root.rosterPanel = list
end

-- Right column: Settings ----------------------------------------------------

local function addSection(panel, title, y)
    local followsSection = #sectionHeaders > 0
    if followsSection then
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
    y = addSettingToggle(panel, "Mail recipe button", y,
        function() return settings().mailHelper ~= false end,
        function(v)
            settings().mailHelper = v
            if ns.Mail then ns.Mail.Update() end
        end,
        "Show the opt-in Marketplace button on the mailbox to suggest guildmates who can learn recipes in your bags.")
    y = addSettingToggle(panel, "Keep cooldown icon", y,
        function() return settings().cooldownIcon ~= false end,
        ns.CooldownPanel.SetIconEnabled,
        "Keep the beaver on screen when the list is closed. A gold star marks ready alts and favorites.")
    y = addSettingToggle(panel, "Lock cooldown icon", y,
        ns.CooldownMover.IsLocked, ns.CooldownMover.SetLocked,
        "Prevent dragging the beaver and title bar. You can still reposition it in your UI's Unlock Mode.")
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
        tip:AddLine("Reset the Marketplace window and cooldown icon to their default positions.", 1, 1, 1, true)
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

    local y = -SETTINGS_INNER_PAD
    y = buildGeneralSettings(panel, y)
    y = buildAuctionSettings(panel, y)
    y = buildDefaultSettings(panel, y)
    buildActionSettings(panel, y)
    root.settingsPanel = panel
end

-- Drawing -------------------------------------------------------------------

local function formatSummary(s)
    local synced = string.format("%d synced", s.syncedTotal)
    if s.onlineTotal == 0 then
        return ns.Plural(s.onlineAddon, "member") .. " with Marketplace  ·  " .. synced
    end
    return string.format("%d of %d online with Marketplace  ·  %s", s.onlineAddon, s.onlineTotal, synced)
end

local function drawHeader(guild, summary)
    root.headTitle:SetText(guild or NO_GUILD_TITLE)
    root.headSummary:SetText(guild and formatSummary(summary) or "")
end

local function drawProfSlot(slot, prof)
    slot.icon:SetShown(prof ~= false)
    if not prof then
        slot.skill:SetText("")
        return
    end
    slot.icon:SetTexture(W.ProfessionTexture(prof.id) or UNKNOWN_PROF_ICON)
    slot.skill:SetText(prof.skill > 0 and tostring(prof.skill) or "")
end

-- The dot is green while Marketplace is active, the name is class-coloured
-- while online; members without the addon are dimmed as a whole.
local function drawRow(row, u)
    row.user = u
    row:SetShown(u ~= nil)
    if not u then
        return
    end
    row:SetAlpha(u.hasAddon and 1 or NO_ADDON_ALPHA)
    row.dot:SetColorTexture(unpack(u.active and Theme.online or Theme.offline))
    row.name:SetText(u.name)
    row.name:SetTextColor(unpack(u.online and classColor(u.class) or Theme.muted))
    for i, slot in ipairs(row.slots) do
        drawProfSlot(slot, u.profSlots[i])
    end
end

function GuildPanel.DrawRoster()
    if not root then
        return
    end
    local items = model.filtered
    local maxOffset = math.max(0, #items - ROWS)
    state.offset = math.max(0, math.min(state.offset, maxOffset))
    for i, row in ipairs(root.rows) do
        drawRow(row, items[state.offset + i])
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
    root.footer:SetText(ns.Plural(#items, "member"))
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
    drawHeader(guild, model.summary)
    GuildPanel.ApplyFilters()
    GuildPanel.RefreshSettings()
    GuildPanel.DrawSync()
end
