local _, ns = ...

-- A shared scrolling list for All professions and the movable cooldown window.
-- Countdown ticks update visible text only, never the recipe index or network.
local W, Theme, Data, Cooldowns = ns.W, ns.Theme, ns.Data, ns.Cooldowns
local Panel = {}
ns.CooldownPanel = Panel

Panel.WIDTH = 318
local ROW_HEIGHT, INSET = 34, 4
local ICON_SIZE, STAR_SIZE = 24, 16
local SCROLL_GAP, SCROLL_STEP = 12, 3
local LABEL_X, TIMER_WIDTH = 56, 68
local HEADER_HEIGHT, BUTTON_HEIGHT = 42, 22
local TOGGLE_WIDTH, POP_OUT_WIDTH = 56, 74
local TITLE = "Guild cooldowns"
local WINDOW_WIDTH, WINDOW_ROWS = 356, 8
local PAD, SEARCH_HEIGHT, SEARCH_WIDTH = 10, 24, 210
local TOP = W.TITLE_BAR_HEIGHT + SEARCH_HEIGHT + 2 * PAD
local COMPACT_HEIGHT = W.TITLE_BAR_HEIGHT + W.FOOTER_BAR_HEIGHT
local WINDOW_HEIGHT = TOP + ROW_HEIGHT * WINDOW_ROWS + 2 * INSET + PAD + W.FOOTER_BAR_HEIGHT
local DEFAULT_X, DEFAULT_Y = -60, -140
local REFRESH_DELAY = 0.15
local TICK_SECONDS = 1
local RECENT_REPORT = 60
local inline, detached

-- Row actions ---------------------------------------------------------------

local function revealFavorites(view)
    if not view then return end
    view.offset = 0
    view.filter.collapsed[Data.FAVORITES] = nil
end

local function toggleFavorite(key)
    local favorites = ns.db.cooldownFavorites
    favorites[key] = not favorites[key] or nil
    revealFavorites(inline)
    revealFavorites(detached)
    Panel.Refresh()
end

local function clickRow(row, button)
    local entry = row.entry
    if not entry then return end
    if entry.header then
        local collapsed = row.view.filter.collapsed
        collapsed[entry.name] = not collapsed[entry.name] or nil
        Panel.Refresh()
    elseif button == "RightButton" then
        toggleFavorite(entry.key)
    else
        ns.Window.UseCooldown(entry)
    end
end

local function rowTooltip(row)
    local e = row.entry
    if not e or e.header then return end
    local c, now = e.crafter, ns.Now()
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(e.name, 1, 1, 1)
    GameTooltip:AddLine(c.name .. " · " .. Cooldowns.TimeText(e.cd.readyAt - now))
    if e.key == Cooldowns.TRANSMUTE then
        GameTooltip:AddLine("Arcanite and other transmutes share this timer.", 0.8, 0.8, 0.8, true)
    end
    if c.updated then
        local age = now - c.updated
        local when = age < RECENT_REPORT and "just now" or (Data.Ago(age) .. " ago")
        GameTooltip:AddLine("Last reported " .. when, 0.7, 0.7, 0.7)
    end
    local whisper = not c.mine and Data.IsOnline(c.state)
    if whisper then
        GameTooltip:AddLine("Click to whisper " .. c.name .. ".")
    elseif Cooldowns.IsRecipe(e.cd) then
        GameTooltip:AddLine("Click to view the recipe if available.")
    else
        GameTooltip:AddLine("Click to print the timer in chat.")
    end
    if whisper or Cooldowns.IsRecipe(e.cd) then
        GameTooltip:AddLine("Shift-click to print the timer in chat.", 0.7, 0.7, 0.7)
    end
    GameTooltip:AddLine("Right-click to pin or unpin this craft.", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

local function buildStar(row)
    local button = CreateFrame("Button", nil, row)
    button:SetSize(ICON_SIZE, ROW_HEIGHT)
    button:SetPoint("LEFT")
    row.star = button:CreateTexture(nil, "ARTWORK")
    row.star:SetPoint("CENTER")
    row.star:SetSize(STAR_SIZE, STAR_SIZE)
    button:SetScript("OnClick", function() clickRow(row, "RightButton") end)
    W.Tooltip(button, function(tip)
        if not row.entry then return end
        local label = row.entry.favorite and "Unpin " or "Pin "
        tip:AddLine(label .. row.entry.name)
        tip:AddLine("Applies to all crafters in both cooldown lists.", 0.7, 0.7, 0.7, true)
    end)
    return button
end

-- List layout ---------------------------------------------------------------

local function buildRow(view, index)
    local y = -INSET - (index - 1) * ROW_HEIGHT
    local row = CreateFrame("Button", nil, view.list)
    row.view = view
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", INSET, y)
    row:SetPoint("TOPRIGHT", -SCROLL_GAP, y)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", clickRow)
    row:SetScript("OnEnter", rowTooltip)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
    row.highlight:SetAllPoints()
    row.starBtn = buildStar(row)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ICON_SIZE, ICON_SIZE)
    row.icon:SetPoint("LEFT", ICON_SIZE, 0)
    row.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    row.label = W.Text(row, 12)
    row.label:SetPoint("TOPLEFT", LABEL_X, -3)
    row.label:SetPoint("TOPRIGHT", -TIMER_WIDTH, -3)
    row.owner = W.Text(row, 11)
    row.owner:SetPoint("BOTTOMLEFT", LABEL_X, 4)
    row.owner:SetPoint("BOTTOMRIGHT", -TIMER_WIDTH, 4)
    row.timer = W.Text(row, 12, Theme.text, "RIGHT")
    row.timer:SetPoint("RIGHT", -INSET, 0)
    row.heading = W.Text(row, 12)
    row.heading:SetPoint("LEFT", INSET, 0)
    row:Hide()
    return row
end

local function paintTimer(row, now)
    local left = row.entry.cd.readyAt - now
    row.timer:SetText(Cooldowns.TimeText(left))
    row.timer:SetTextColor(unpack(left <= 0 and Theme.online or Theme.text))
end

local function paintOwner(row, c)
    local color = c.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[c.class]
    local label = c.name
    if c.state == "you" then
        label = label .. " · You"
    elseif c.mine then
        label = label .. " · Alt"
    elseif not Data.IsOnline(c.state) then
        label = label .. " · Offline"
    end
    row.owner:SetText(label)
    if color and Data.IsOnline(c.state) then
        row.owner:SetTextColor(color.r, color.g, color.b)
    else
        row.owner:SetTextColor(unpack(Theme.muted))
    end
end

local function paintRow(row, entry, now)
    row.entry = entry or false
    row:SetShown(entry ~= nil)
    if not entry then return end
    row.highlight:SetColorTexture(unpack(Theme.hoverWash))
    row.heading:SetShown(entry.header == true)
    row.icon:SetShown(not entry.header)
    row.label:SetShown(not entry.header)
    row.owner:SetShown(not entry.header)
    row.starBtn:SetShown(not entry.header)
    if entry.header then
        row.heading:SetText((entry.collapsed and "+  " or "−  ") .. entry.name)
        row.heading:SetTextColor(unpack(Theme.accent))
        row.timer:SetText(tostring(entry.count))
        row.timer:SetTextColor(unpack(Theme.muted))
        return
    end
    row.icon:SetTexture(entry.icon)
    row.label:SetText(entry.name)
    row.label:SetTextColor(unpack(Theme.text))
    W.SetStar(row.star, entry.favorite)
    paintOwner(row, entry.crafter)
    paintTimer(row, now)
end

local function drawList(view, offset)
    local rows, count, now = view.model.rows, #view.rows, ns.Now()
    view.offset = math.max(0, math.min(offset, #rows - count))
    for i, row in ipairs(view.rows) do
        paintRow(row, rows[view.offset + i], now)
    end
    view.scroll:Update(view.offset, count, #rows)
    view.empty:SetShown(#rows == 0)
    local filter = view.filter
    if filter.member or filter.onlineOnly or filter.mine or (filter.query or "") ~= "" then
        view.empty:SetText("No cooldowns match these filters.")
    else
        view.empty:SetText("Open a profession to scan cooldowns. Guildmates appear when they share theirs.")
    end
    view.empty:SetTextColor(unpack(Theme.muted))
end

local function buildList(view, parent, width, height)
    local list = W.Panel(parent, "inset")
    list:SetSize(width, height)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        drawList(view, view.offset - delta * SCROLL_STEP)
    end)
    view.list, view.rows, view.offset = list, {}, 0
    view.scroll = W.ScrollBar(list, function(offset) drawList(view, offset) end)
    view.scroll:SetPoint("TOPRIGHT", -INSET, -INSET)
    view.scroll:SetPoint("BOTTOMRIGHT", -INSET, INSET)
    view.empty = W.Text(list, 12, Theme.muted, "CENTER")
    view.empty:SetWordWrap(true)
    view.empty:SetWidth(width - 4 * PAD)
    view.empty:SetPoint("CENTER")
    local count = math.floor((height - 2 * INSET) / ROW_HEIGHT)
    for i = 1, count do view.rows[i] = buildRow(view, i) end
end

-- Updates -------------------------------------------------------------------

local function visible(view)
    return view and view.frame:IsShown() and view.header:IsShown()
end

local function rebuild(view, context, shared)
    context = context or ns.BrowserData.GuildContext()
    local model = shared or Cooldowns.List(context, view.filter, ns.db.cooldownFavorites, ns.Now())
    view.model = model
    view.summary:SetText(string.format("%d/%d ready", model.ready, model.total))
    view.summary:SetTextColor(unpack(model.ready > 0 and Theme.online or Theme.muted))
    if view.list:IsShown() then drawList(view, view.offset) end
    return model
end

-- A large guild can have thousands of timers. Both windows can read one
-- sorted list while keeping their own scroll positions and group controls.
local function sameFilters(a, b)
    return not a.member and not b.mine and a.query == b.query and a.onlineOnly == b.onlineOnly
        and not next(a.collapsed) and not next(b.collapsed)
end

function Panel.Refresh(context)
    local showInline, showDetached = visible(inline), visible(detached)
    if not showInline and not showDetached then return end
    context = context or ns.BrowserData.GuildContext()
    local shared
    if showInline then shared = rebuild(inline, context) end
    if not showDetached then return end
    if shared and not sameFilters(inline.filter, detached.filter) then shared = nil end
    rebuild(detached, context, shared)
end

local function tick(view, elapsed)
    if not view.model then return end
    view.elapsed = (view.elapsed or 0) + elapsed
    if view.elapsed < TICK_SECONDS then return end
    view.elapsed = 0
    local now = ns.Now()
    if now >= view.model.nextChange then
        if inline and detached and inline.model == detached.model then
            Panel.Refresh()
        else
            rebuild(view)
        end
        return
    end
    if not view.list:IsShown() then return end
    for _, row in ipairs(view.rows) do
        if row.entry and not row.entry.header and row.entry.left > 0 then
            paintTimer(row, now)
        end
    end
end

-- Many guildmates can answer a single hello. Batch those redraws, including
-- when the recipe browser is closed and only the detached tracker is visible.
local queued = false
function Cooldowns.OnChange()
    if queued or (not visible(inline) and not visible(detached)) then return end
    queued = true
    C_Timer.After(REFRESH_DELAY, function()
        queued = false
        Panel.Refresh()
    end)
end

-- All professions -----------------------------------------------------------

-- Returns the inline view with a header and list for Window to anchor.
function Panel.Build(browser, height)
    local view = { frame = browser, filter = { collapsed = {} } }
    inline = view
    local header = CreateFrame("Frame", nil, browser.browse)
    header:SetSize(Panel.WIDTH, HEADER_HEIGHT)
    view.header = header
    view.title = W.Text(header, 14)
    view.title:SetPoint("TOPLEFT", 0, -2)
    view.title:SetText(TITLE)
    view.summary = W.Text(header, 12, Theme.muted)
    view.summary:SetPoint("BOTTOMLEFT", 0, 2)
    view.popOut = W.Button(header, "Pop out", POP_OUT_WIDTH, BUTTON_HEIGHT, Panel.Toggle)
    view.popOut:SetPoint("RIGHT")
    W.Tooltip(view.popOut, function(tip)
        tip:AddLine("Toggle the standalone tracker (/mkt cd).")
    end)
    view.toggle = W.Button(header, "Hide", TOGGLE_WIDTH, BUTTON_HEIGHT, function()
        ns.db.settings.hideCooldowns = not ns.db.settings.hideCooldowns
        ns.Window.Refresh()
    end)
    view.toggle:SetPoint("RIGHT", view.popOut, "LEFT", -INSET, 0)
    header:SetScript("OnUpdate", function(_, dt) tick(view, dt) end)
    buildList(view, browser.browse, Panel.WIDTH, height)
    return view
end

-- Mirror browser filters without sharing its scroll offset or collapsed groups.
-- Returns whether to reserve the right part of the list for cooldowns.
function Panel.Layout(state)
    local filter = inline.filter
    local shown = state.view == "professions" and state.prof == "all"
    local expanded = shown and not ns.db.settings.hideCooldowns
    inline.header:SetShown(shown)
    inline.list:SetShown(expanded)
    inline.title:SetTextColor(unpack(Theme.text))
    inline.toggle:SetLabel(expanded and "Hide" or "Show")
    if filter.query ~= state.query or filter.member ~= state.member or filter.onlineOnly ~= state.onlineOnly then
        inline.offset = 0
    end
    filter.query, filter.member, filter.onlineOnly = state.query, state.member, state.onlineOnly
    return expanded
end

-- Detached window -----------------------------------------------------------

local function place(frame)
    local pos = ns.db.settings.cooldownWindowPos
    frame:ClearAllPoints()
    if type(pos) == "table" and pos[1] and pos[2] and pos[3] and pos[4] then
        frame:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", DEFAULT_X, DEFAULT_Y)
    end
end

local function rememberPosition(point, relative, x, y)
    -- Keep the title bar in place when a dragged window folds or unfolds.
    local left, top = detached.frame:GetLeft(), detached.frame:GetTop()
    if left and top then
        point, relative, x, y = "TOPLEFT", "BOTTOMLEFT", left, top
    end
    ns.db.settings.cooldownWindowPos = { point, relative, math.floor(x + 0.5), math.floor(y + 0.5) }
    place(detached.frame)
end

local function setCompact(view, compact)
    ns.db.settings.cooldownCompact = compact
    view.frame:SetHeight(compact and COMPACT_HEIGHT or WINDOW_HEIGHT)
    view.list:SetShown(not compact)
    view.search:SetShown(not compact)
    view.online:SetShown(not compact)
    view.fold:SetLabel(compact and "Expand" or "Collapse")
end

local function changeFilter(view, key, value)
    view.filter[key], view.offset = value, 0
    rebuild(view)
end

local function buildControls(view)
    local frame, filter = view.frame, view.filter
    view.search = W.SearchBox(frame, SEARCH_WIDTH, "Search crafts or crafters", function(text)
        changeFilter(view, "query", text)
    end)
    view.search:SetPoint("TOPLEFT", PAD, -(W.TITLE_BAR_HEIGHT + PAD))
    view.online = W.Toggle(frame, "Online only", function() return filter.onlineOnly end, function(on)
        changeFilter(view, "onlineOnly", on)
    end)
    view.online:SetWidth(WINDOW_WIDTH - SEARCH_WIDTH - 3 * PAD)
    view.online:SetPoint("LEFT", view.search, "RIGHT", PAD, 0)
    view.mine = W.Toggle(frame, "My characters", function() return filter.mine end, function(on)
        changeFilter(view, "mine", on)
    end)
    view.mine:SetPoint("LEFT", frame, "BOTTOMLEFT", PAD, W.FOOTER_BAR_HEIGHT / 2)
    view.fold = W.Button(frame, "Collapse", POP_OUT_WIDTH, BUTTON_HEIGHT, function()
        setCompact(view, not ns.db.settings.cooldownCompact)
        rebuild(view)
    end)
    view.fold:SetPoint("RIGHT", frame, "BOTTOMRIGHT", -PAD, W.FOOTER_BAR_HEIGHT / 2)
end

local function buildWindow()
    local frame = W.Window("MarketplaceCooldownWindow", WINDOW_WIDTH, WINDOW_HEIGHT, TITLE, rememberPosition)
    local filter = { query = "", onlineOnly = false, collapsed = {} }
    local view = { frame = frame, header = frame, summary = frame.subtitle, filter = filter }
    detached, frame.cooldowns = view, view
    frame.title:SetPoint("RIGHT", frame.subtitle, "LEFT", -PAD, 0)
    place(frame)
    buildList(view, frame, WINDOW_WIDTH - 2 * PAD, WINDOW_ROWS * ROW_HEIGHT + 2 * INSET)
    view.list:SetPoint("TOPLEFT", PAD, -TOP)
    buildControls(view)
    setCompact(view, ns.db.settings.cooldownCompact == true)
    frame:HookScript("OnShow", function()
        ns.db.settings.cooldownWindowOpen = true
        rebuild(view)
    end)
    frame:HookScript("OnHide", function()
        if not frame:IsShown() then ns.db.settings.cooldownWindowOpen = false end
    end)
    frame:HookScript("OnUpdate", function(_, dt) tick(view, dt) end)
end

function Panel.Toggle()
    if not detached then buildWindow() end
    local frame = detached.frame
    frame:SetShown(not frame:IsShown())
    if frame:IsShown() then frame:Raise() end
end

function Panel.Restore()
    if not ns.db.settings.cooldownWindowOpen then return end
    if not detached then buildWindow() end
    detached.frame:Show()
end

function Panel.ResetPosition()
    ns.db.settings.cooldownWindowPos = nil
    if detached then place(detached.frame) end
end

Theme.OnChange(function()
    if inline then inline.title:SetTextColor(unpack(Theme.text)) end
    Panel.Refresh()
end)
