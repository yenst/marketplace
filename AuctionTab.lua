local _, ns = ...

local Theme, W, AH, Data = ns.Theme, ns.W, ns.AH, ns.Data

-- Auction House browser view inside the Marketplace window: search, filter,
-- and sort scanned Auctionator prices on the go, jump to craftable recipes,
-- and ask the guild for a newer full scan.
local AuctionTab = {}
ns.AuctionTab = AuctionTab

local PAD = 14
local LIST_TOP = 132
local LIST_HEADER_HEIGHT = 20
local ROW_HEIGHT, ROWS = 22, 18
local LIST_HEIGHT = LIST_HEADER_HEIGHT + ROWS * ROW_HEIGHT + 6
local DETAIL_TOP = LIST_TOP + LIST_HEIGHT + 12
local DETAIL_HEIGHT = 80
local SEARCH_WIDTH = 284
local DROPDOWN_WIDTH = 156
local CRAFTABLE_WIDTH = 104
local MENU_ROWS = 12
local BUILD_BATCH = 200
local BUILD_BUDGET_MS = 2
local PRIME_BG_BATCH = 15
local PRIME_BG_INTERVAL = 0.25
local LOAD_RETRY_DELAY = 1
local PRIME_COMBAT_WAIT = 1.0
local REDRAW_DEBOUNCE = 0.25
local AGE_REFRESH_SECONDS = 15
local AUCTIONEER_ICON = "Interface\\Minimap\\Tracking\\Auctioneer"
local AUCTIONATOR_LOGO = "Interface\\AddOns\\Auctionator\\Images\\Logo"

local root, window, callbacks
local state = { query = "", classID = "all", sort = "price_desc", craftableOnly = false, offset = 0, selected = nil }
local model = {
    snapshot = nil, entries = {}, byID = {}, items = {}, categories = {},
    crafted = nil, namedCount = 0, version = nil, realm = nil, builtDay = nil, built = false, building = false,
}
local loadQueue, loadIndex, loadGen = nil, 1, 0
local buildGen = 0
local changedNames = {}
local redrawQueued = false
local ageElapsed = 0

-- Game item helpers ---------------------------------------------------------

local function tabVisible()
    return root and root:IsShown() and window:IsShown()
end

local function liveItemName(id)
    if C_Item and C_Item.GetItemNameByID then
        local name = C_Item.GetItemNameByID(id)
        if name then
            return name
        end
    end
    return GetItemInfo and (GetItemInfo(id))
end

local function liveItemQuality(id)
    if C_Item and C_Item.GetItemQualityByID then
        local q = C_Item.GetItemQualityByID(id)
        if q then
            return q
        end
    end
    return GetItemInfo and select(3, GetItemInfo(id))
end

local function readCachedItem(id)
    local cache = ns.db and ns.db.itemNames
    local raw = cache and cache[id]
    if type(raw) ~= "string" then
        return nil, nil
    end
    local qStr, name = raw:match("^(%d+):(.+)$")
    if name then
        return name, tonumber(qStr)
    end
    return raw, 1
end

local function saveCachedItem(id, name, quality)
    local cache = ns.db and ns.db.itemNames
    if cache and name and name ~= "" then
        cache[id] = tostring(quality or 1) .. ":" .. name
    end
end

-- Returns (name, quality, fromLive): checks live WoW cache first and persists
-- it so future logins have instant AH search without waiting for server loads.
local function resolveItem(id)
    local name = liveItemName(id)
    if name then
        local q = liveItemQuality(id) or 1
        saveCachedItem(id, name, q)
        return name, q, true
    end
    local cachedName, cachedQ = readCachedItem(id)
    if cachedName then
        return cachedName, cachedQ, false
    end
    return nil, nil, false
end

local function itemName(id)
    local name = resolveItem(id)
    return name
end

local function itemInstant(id)
    local fn = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if not fn then
        return nil, nil
    end
    local _, _, _, _, icon, classID = fn(id)
    return icon, classID
end

local function itemClassName(classID)
    if not classID then
        return ""
    end
    if C_Item and C_Item.GetItemClassInfo then
        return C_Item.GetItemClassInfo(classID) or ("Category " .. classID)
    end
    if GetItemClassInfo then
        return GetItemClassInfo(classID) or ("Category " .. classID)
    end
    return "Category " .. classID
end

local function requestItemLoad(e)
    if e.requested then
        return false
    end
    e.requested = true
    local id = e.id
    if C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(id)
    elseif Item and Item.CreateFromItemID then
        Item:CreateFromItemID(id)
    elseif GetItemInfo then
        GetItemInfo(id)
    end
    return true
end

local function craftedIndex()
    if not model.crafted then
        model.crafted = Data.CraftedIndex(ns.RecipeDB)
    end
    return model.crafted
end

-- Shared small UI helpers ---------------------------------------------------

local function ahFavorites()
    if not ns.db then
        return nil
    end
    ns.db.ahFavorites = ns.db.ahFavorites or {}
    return ns.db.ahFavorites
end

local function isFavorite(itemID)
    local favs = itemID and ns.db and ns.db.ahFavorites
    return favs and favs[itemID] == true or false
end

local function setStar(tex, on, offAlpha)
    if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo("auctionhouse-icon-favorite") then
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

local function paintRowStar(row, hovered)
    local fav = row.entry and isFavorite(row.entry.id) or false
    setStar(row.star, fav, hovered and 0.65 or 0.25)
    row.star:SetShown(fav or hovered)
end

local function hoverTexture(frame)
    local tex = frame:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints()
    tex:SetColorTexture(1, 1, 1, 0.05)
    tex:Hide()
    return tex
end

local function hideMenus()
    if not root then
        return
    end
    if root.catMenu then root.catMenu:Hide() end
    if root.sortMenu then root.sortMenu:Hide() end
end

function AuctionTab.HideMenus()
    hideMenus()
end

-- Building ------------------------------------------------------------------

local function buildHeader()
    local tile = W.IconTile(root, 44)
    tile:SetPoint("TOPLEFT", PAD, -40)
    tile.icon:SetTexture(AUCTIONEER_ICON)

    root.headTitle = W.Text(root, 15)
    root.headTitle:SetPoint("TOPLEFT", tile, "TOPRIGHT", 12, -2)
    root.headTitle:SetText("Auction House")

    root.headSummary = W.Text(root, 11, Theme.muted)
    root.headSummary:SetPoint("BOTTOMLEFT", tile, "BOTTOMRIGHT", 12, 2)
    root.headSummary:SetPoint("RIGHT", root, "RIGHT", -PAD, 0)

    local line = W.Line(root)
    line:SetPoint("TOPLEFT", PAD, -92)
    line:SetPoint("TOPRIGHT", -PAD, -92)
end

local function setCategory(classID)
    state.classID, state.offset, state.selected = classID, 0, nil
    hideMenus()
    AuctionTab.ApplyFilters()
end

local function setSort(sortID)
    if not AH.SortInfo(sortID) then
        return
    end
    state.sort, state.offset = sortID, 0
    if ns.db and ns.db.settings then
        ns.db.settings.ahSort = sortID
    end
    hideMenus()
    AuctionTab.ApplyFilters()
end

local function buildCategoryMenu()
    local menu = W.Panel(root, "popup")
    menu:SetSize(190, MENU_ROWS * 20 + 8)
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:EnableMouse(true)
    menu:EnableMouseWheel(true)
    menu:Hide()
    menu.offset = 0
    menu:SetScript("OnMouseWheel", function(self, delta)
        self.offset = math.max(0, math.min(math.max(0, #(self.entries or {}) - MENU_ROWS), self.offset - delta * 3))
        AuctionTab.DrawCategoryMenu()
    end)
    menu.scroll = W.ScrollBar(menu, function(offset)
        menu.offset = offset
        AuctionTab.DrawCategoryMenu()
    end)
    menu.scroll:SetPoint("TOPRIGHT", -3, -4)
    menu.scroll:SetPoint("BOTTOMRIGHT", -3, 4)

    menu.rows = {}
    for i = 1, MENU_ROWS do
        local row = CreateFrame("Button", nil, menu)
        row:SetHeight(20)
        row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * 20)
        row:SetPoint("TOPRIGHT", -12, -4 - (i - 1) * 20)
        row.hover = hoverTexture(row)
        row.label = W.Text(row, 11)
        row.label:SetPoint("LEFT", 6, 0)
        row.label:SetPoint("RIGHT", -6, 0)
        row:SetScript("OnEnter", function(self) self.hover:Show() end)
        row:SetScript("OnLeave", function(self) self.hover:Hide() end)
        row:SetScript("OnClick", function(self)
            if self.entry then
                setCategory(self.entry.id)
            end
        end)
        menu.rows[i] = row
    end
    root.catMenu = menu
end

local function buildSortMenu()
    local menu = W.Panel(root, "popup")
    menu:SetSize(168, #AH.SORTS * 20 + 8)
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:EnableMouse(true)
    menu:Hide()
    menu.rows = {}
    for i, info in ipairs(AH.SORTS) do
        local row = CreateFrame("Button", nil, menu)
        row:SetHeight(20)
        row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * 20)
        row:SetPoint("TOPRIGHT", -4, -4 - (i - 1) * 20)
        row.hover = hoverTexture(row)
        row.label = W.Text(row, 11)
        row.label:SetPoint("LEFT", 8, 0)
        row.label:SetPoint("RIGHT", -8, 0)
        row.label:SetText(info.label)
        row.sortID = info.id
        row:SetScript("OnEnter", function(self) self.hover:Show() end)
        row:SetScript("OnLeave", function(self) self.hover:Hide() end)
        row:SetScript("OnClick", function(self) setSort(self.sortID) end)
        menu.rows[i] = row
    end
    root.sortMenu = menu
end

local function buildFilters()
    local searchToken
    root.search = W.SearchBox(root, SEARCH_WIDTH, "Search items or item IDs", function(text)
        state.query, state.offset, state.selected = text, 0, nil
        local token = {}
        searchToken = token
        C_Timer.After(0.2, function()
            if searchToken == token then
                AuctionTab.ApplyFilters()
            end
        end)
    end)
    root.search:SetPoint("TOPLEFT", PAD, -102)
    root.search:HookScript("OnEditFocusGained", hideMenus)

    root.category = W.DropdownButton(root, "All categories", DROPDOWN_WIDTH, function()
        local show = not root.catMenu:IsShown()
        hideMenus()
        if show then
            root.catMenu.offset = 0
            root.catMenu:ClearAllPoints()
            root.catMenu:SetPoint("TOPLEFT", root.category, "BOTTOMLEFT", 0, -2)
            AuctionTab.DrawCategoryMenu()
            root.catMenu:Show()
        end
    end)
    root.category:SetPoint("LEFT", root.search, "RIGHT", 8, 0)
    buildCategoryMenu()

    root.sort = W.DropdownButton(root, "Sort: Price (high)", DROPDOWN_WIDTH, function()
        local show = not root.sortMenu:IsShown()
        hideMenus()
        if show then
            root.sortMenu:ClearAllPoints()
            root.sortMenu:SetPoint("TOPLEFT", root.sort, "BOTTOMLEFT", 0, -2)
            AuctionTab.DrawSortMenu()
            root.sortMenu:Show()
        end
    end)
    root.sort:SetPoint("LEFT", root.category, "RIGHT", 8, 0)
    buildSortMenu()

    local craftable = W.Toggle(root, "Craftable", function() return state.craftableOnly end, function(v)
        state.craftableOnly, state.offset, state.selected = v, 0, nil
        hideMenus()
        AuctionTab.ApplyFilters()
    end)
    craftable:SetWidth(CRAFTABLE_WIDTH)
    craftable:SetPoint("LEFT", root.sort, "RIGHT", 14, 0)
    root.craftableToggle = craftable
end

local function drawListHeader()
    if not (root and root.colItem and root.colAge and root.colPrice) then
        return
    end
    local priceSorted = state.sort == "price_desc" or state.sort == "price_asc"
    root.colItem.label:SetTextColor(unpack(state.sort == "name" and Theme.accent or Theme.muted))
    root.colAge.label:SetTextColor(unpack(state.sort == "age" and Theme.accent or Theme.muted))
    root.colPrice.label:SetTextColor(unpack(priceSorted and Theme.accent or Theme.muted))
end

local function columnHeaderButton(parent, label, width, justify, onClick)
    local button = CreateFrame("Button", nil, parent)
    button:SetWidth(width)
    button.label = W.Text(button, 11, Theme.muted, justify)
    button.label:SetAllPoints()
    button.label:SetText(label)
    button:SetScript("OnEnter", function(self) self.label:SetTextColor(unpack(Theme.text)) end)
    button:SetScript("OnLeave", drawListHeader)
    button:SetScript("OnClick", onClick)
    return button
end

local function buildListHeader(list)
    local header = CreateFrame("Frame", nil, list)
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(LIST_HEADER_HEIGHT)
    local bg = header:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, 0.03)
    local line = W.Line(header)
    line:SetPoint("BOTTOMLEFT")
    line:SetPoint("BOTTOMRIGHT")

    root.colItem = columnHeaderButton(header, "Item", 120, "LEFT", function()
        setSort("name")
    end)
    root.colItem:SetPoint("TOPLEFT", 46, 0)
    root.colItem:SetPoint("BOTTOMLEFT", 46, 0)

    root.colPrice = columnHeaderButton(header, "Price", 100, "RIGHT", function()
        setSort(state.sort == "price_desc" and "price_asc" or "price_desc")
    end)
    root.colPrice:SetPoint("TOPRIGHT", -19, 0)
    root.colPrice:SetPoint("BOTTOMRIGHT", -19, 0)

    root.colAge = columnHeaderButton(header, "Seen", 64, "RIGHT", function()
        setSort("age")
    end)
    root.colAge:SetPoint("TOPRIGHT", root.colPrice, "TOPLEFT", -12, 0)
    root.colAge:SetPoint("BOTTOMRIGHT", root.colPrice, "BOTTOMLEFT", -12, 0)

    local catLabel = W.Text(header, 11, Theme.muted, "LEFT")
    catLabel:SetWidth(120)
    catLabel:SetPoint("TOPRIGHT", root.colAge, "TOPLEFT", -12, 0)
    catLabel:SetPoint("BOTTOMRIGHT", root.colAge, "BOTTOMLEFT", -12, 0)
    catLabel:SetText("Category")
end

local function buildListRow(list, index)
    local row = CreateFrame("Button", nil, list)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 3, -LIST_HEADER_HEIGHT - 3 - (index - 1) * ROW_HEIGHT)
    row:SetPoint("TOPRIGHT", -12, -LIST_HEADER_HEIGHT - 3 - (index - 1) * ROW_HEIGHT)
    row.hover = hoverTexture(row)
    row.selectedBg = row:CreateTexture(nil, "BACKGROUND")
    row.selectedBg:SetAllPoints()
    row.selectedBg:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 0.16)

    row.starBtn = CreateFrame("Button", nil, row)
    row.starBtn:SetSize(18, 20)
    row.starBtn:SetPoint("LEFT", 4, 0)
    row.star = row.starBtn:CreateTexture(nil, "ARTWORK")
    row.star:SetSize(13, 13)
    row.star:SetPoint("CENTER")
    row.starBtn:SetScript("OnEnter", function()
        row.hover:Show()
        paintRowStar(row, true)
        if row.entry then
            GameTooltip:SetOwner(row.starBtn, "ANCHOR_RIGHT")
            GameTooltip:AddLine(isFavorite(row.entry.id) and "Remove from favorites" or "Pin to top", 1, 1, 1)
            GameTooltip:AddLine("Pinned items stay at the top of the Auction House list.", 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
        end
    end)
    row.starBtn:SetScript("OnLeave", function()
        row.hover:Hide()
        paintRowStar(row, false)
        GameTooltip:Hide()
    end)
    row.starBtn:SetScript("OnClick", function()
        hideMenus()
        if row.entry then
            AuctionTab.ToggleFavorite(row.entry.id)
        end
    end)

    row.favSep = W.Line(row, Theme.hairline)
    row.favSep:SetPoint("BOTTOMLEFT")
    row.favSep:SetPoint("BOTTOMRIGHT")
    row.favSep:Hide()

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(16, 16)
    row.icon:SetPoint("LEFT", 24, 0)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    row.price = W.Text(row, 11, Theme.text, "RIGHT")
    row.price:SetWidth(100)
    row.price:SetPoint("RIGHT", -8, 0)

    row.age = W.Text(row, 11, Theme.muted, "RIGHT")
    row.age:SetWidth(64)
    row.age:SetPoint("RIGHT", row.price, "LEFT", -12, 0)

    row.category = W.Text(row, 11, Theme.muted, "LEFT")
    row.category:SetWidth(120)
    row.category:SetPoint("RIGHT", row.age, "LEFT", -12, 0)

    row.name = W.Text(row, 12, Theme.text, "LEFT")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetPoint("RIGHT", row.category, "LEFT", -8, 0)

    row:SetScript("OnEnter", function(self)
        self.hover:Show()
        paintRowStar(self, true)
        if self.entry then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetItemByID(self.entry.id)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function(self)
        self.hover:Hide()
        paintRowStar(self, false)
        GameTooltip:Hide()
    end)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function(self, button)
        hideMenus()
        if not self.entry then
            return
        end
        if button == "RightButton" then
            AuctionTab.ToggleFavorite(self.entry.id)
            return
        end
        if IsModifiedClick and (IsModifiedClick("CHATLINK") or IsModifiedClick("DRESSUP")) then
            if callbacks and callbacks.onModifiedItemClick then
                callbacks.onModifiedItemClick(self.entry.id)
            end
            return
        end
        state.selected = self.entry.id
        AuctionTab.DrawList()
        AuctionTab.DrawDetail()
    end)
    return row
end

local function buildList()
    local list = W.Panel(root, "inset")
    list:SetPoint("TOPLEFT", PAD, -LIST_TOP)
    list:SetPoint("TOPRIGHT", -PAD, -LIST_TOP)
    list:SetHeight(LIST_HEIGHT)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        state.offset = math.max(0, math.min(math.max(0, #model.items - ROWS), state.offset - delta * 3))
        AuctionTab.DrawList()
    end)
    root.list = list
    buildListHeader(list)

    root.listScroll = W.ScrollBar(list, function(offset)
        state.offset = offset
        AuctionTab.DrawList()
    end)
    root.listScroll:SetPoint("TOPRIGHT", -3, -(LIST_HEADER_HEIGHT + 3))
    root.listScroll:SetPoint("BOTTOMRIGHT", -3, 3)

    root.empty = W.Text(list, 12, Theme.muted, "CENTER")
    root.empty:SetPoint("CENTER", 0, -LIST_HEADER_HEIGHT / 2)
    root.empty:SetWidth(520)
    root.empty:SetWordWrap(true)

    root.rows = {}
    for i = 1, ROWS do
        root.rows[i] = buildListRow(list, i)
    end
end

local function buildDetail()
    local panel = W.Panel(root, "inset")
    panel:SetPoint("TOPLEFT", PAD, -DETAIL_TOP)
    panel:SetPoint("TOPRIGHT", -PAD, -DETAIL_TOP)
    panel:SetHeight(DETAIL_HEIGHT)
    root.detail = panel

    local tile = W.IconTile(panel, 44)
    tile:SetPoint("LEFT", 12, 0)
    tile:EnableMouse(true)
    tile:SetScript("OnEnter", function(self)
        if state.selected then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetItemByID(state.selected)
            GameTooltip:Show()
        end
    end)
    tile:SetScript("OnLeave", function() GameTooltip:Hide() end)
    tile:SetScript("OnMouseUp", function()
        if state.selected and callbacks and callbacks.onModifiedItemClick then
            callbacks.onModifiedItemClick(state.selected)
        end
    end)
    root.detailTile = tile
    root.detailIcon = tile.icon

    root.detailName = W.Text(panel, 14)
    root.detailName:SetPoint("TOPLEFT", tile, "TOPRIGHT", 12, -2)
    root.detailName:SetPoint("RIGHT", panel, "RIGHT", -178, 0)

    root.detailMeta = W.Text(panel, 11, Theme.muted)
    root.detailMeta:SetPoint("TOPLEFT", root.detailName, "BOTTOMLEFT", 0, -4)
    root.detailMeta:SetPoint("RIGHT", panel, "RIGHT", -178, 0)

    root.detailPrice = W.Text(panel, 12, Theme.text)
    root.detailPrice:SetPoint("TOPLEFT", root.detailMeta, "BOTTOMLEFT", 0, -4)
    root.detailPrice:SetPoint("RIGHT", panel, "RIGHT", -178, 0)

    local fav = CreateFrame("Button", nil, panel)
    fav:SetSize(22, 22)
    fav:SetPoint("TOPRIGHT", -148, -12)
    fav.star = fav:CreateTexture(nil, "ARTWORK")
    fav.star:SetAllPoints()
    fav:SetScript("OnClick", function()
        if state.selected then
            AuctionTab.ToggleFavorite(state.selected)
        end
    end)
    fav:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(isFavorite(state.selected) and "Remove from favorites" or "Add to favorites", 1, 1, 1)
        GameTooltip:AddLine("Favorites are pinned to the top of the Auction House list. Right-click an item or click its star to do the same.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    fav:SetScript("OnLeave", function() GameTooltip:Hide() end)
    root.favorite = fav

    -- Jump straight to the crafting recipe when the item is craftable.
    root.viewRecipe = W.Button(panel, "View Recipe", 104, 24, function()
        local ids = state.selected and craftedIndex()[state.selected]
        if ids and ids[1] and callbacks and callbacks.onSelectRecipe then
            callbacks.onSelectRecipe(ids[1])
        end
    end)
    root.viewRecipe:SetPoint("TOPRIGHT", -12, -12)
    root.viewRecipe:Hide()

    -- Add selected item to an Auctionator shopping list.
    root.shop = W.Button(panel, "Shopping List", 126, 24, function()
        if not state.selected then
            return
        end
        local name = itemName(state.selected) or ("Item " .. state.selected)
        local listName = AH.ShoppingList(name, { { state.selected, 1 } }, itemName)
        if listName then
            ns.Print('Added to shopping list "' .. listName .. '".')
        end
    end, { icon = AUCTIONATOR_LOGO, iconSize = 14 })
    root.shop:SetPoint("BOTTOMRIGHT", -12, 12)
    W.Tooltip(root.shop, function(tip)
        tip:AddLine("Shopping list")
        tip:AddLine("Creates an exact-search shopping list in Auctionator and runs it if the auction house is open.", 1, 1, 1, true)
    end)

    root.detailEmpty = W.Text(panel, 12, Theme.muted, "CENTER")
    root.detailEmpty:SetPoint("CENTER")
    root.detailEmpty:SetText("Select an item to inspect its price or jump to its recipe.")
end

-- Forward-declared so the footer, live age ticker, and time-sliced builder can redraw.
local drawHeader, drawFooter, startBuild

local function buildFooter()
    local line = W.Line(root, Theme.hairline)
    line:SetPoint("BOTTOMLEFT", 0, W.FOOTER_BAR_HEIGHT)
    line:SetPoint("BOTTOMRIGHT", 0, W.FOOTER_BAR_HEIGHT)

    root.footer = W.Text(root, 11, Theme.muted)
    root.footer:SetPoint("BOTTOMLEFT", 12, 7)

    root.syncButton = W.Button(root, "Refresh", 64, 18, function()
        if model.built then
            drawHeader()
            drawFooter()
        end
        ns.AuctionSync.RequestNewer()
        AuctionTab.DrawSync()
    end)
    root.syncButton:SetPoint("BOTTOMRIGHT", -12, 4)
    W.Tooltip(root.syncButton, function(tip)
        tip:AddLine("Refresh")
        tip:AddLine("Asks the guild for auction prices newer than the ones you have.", 1, 1, 1, true)
    end)

    root.syncText = W.Text(root, 11, Theme.muted, "RIGHT")
    root.syncText:SetPoint("RIGHT", root.syncButton, "LEFT", -8, 0)
end

local function onTabUpdate(_, elapsed)
    ageElapsed = ageElapsed + (elapsed or 0)
    if ageElapsed < AGE_REFRESH_SECONDS then
        return
    end
    ageElapsed = 0
    if not model.built then
        return
    end
    if model.builtDay ~= AH.TodayDay() then
        startBuild()
        return
    end
    drawHeader()
end

function AuctionTab.Build(parent, opts)
    window = parent
    callbacks = opts or {}
    root = CreateFrame("Frame", nil, parent)
    root:SetAllPoints()
    root:Hide()

    local savedSort = ns.db and ns.db.settings and ns.db.settings.ahSort
    if AH.SortInfo(savedSort) then
        state.sort = savedSort
    end

    buildHeader()
    buildFilters()
    buildList()
    buildDetail()
    buildFooter()
    root:SetScript("OnUpdate", onTabUpdate)
    root:SetScript("OnHide", function()
        hideMenus()
        ageElapsed = 0
        loadGen = loadGen + 1
        loadQueue = nil
    end)
    return root
end

-- Data gathering & drawing --------------------------------------------------

local function stopNameLoader()
    loadGen = loadGen + 1
    loadQueue = nil
end

local function pumpNameLoader(gen)
    if gen ~= loadGen or not tabVisible() or not loadQueue then
        return
    end
    -- Pause background server queries during combat so FPS and tooltips stay smooth.
    if InCombatLockdown and InCombatLockdown() then
        if C_Timer and C_Timer.After then
            C_Timer.After(PRIME_COMBAT_WAIT, function() pumpNameLoader(gen) end)
        end
        return
    end
    local sent = 0
    while loadIndex <= #loadQueue and sent < PRIME_BG_BATCH do
        local e = loadQueue[loadIndex]
        loadIndex = loadIndex + 1
        if not e.name and requestItemLoad(e) then
            sent = sent + 1
        end
    end
    if loadIndex <= #loadQueue and C_Timer and C_Timer.After then
        C_Timer.After(PRIME_BG_INTERVAL, function()
            pumpNameLoader(gen)
        end)
    else
        loadQueue = nil
    end
end

-- Schedules gentle background item-data requests for every uncached item,
-- starting with the currently visible list order so on-screen rows resolve first.
local function startNameLoader()
    stopNameLoader()
    local queue, seen = {}, {}
    for _, e in ipairs(model.items) do
        if not e.name and not e.requested and not seen[e.id] then
            seen[e.id] = true
            queue[#queue + 1] = e
        end
    end
    for _, e in ipairs(model.entries) do
        if not e.name and not e.requested and not seen[e.id] then
            seen[e.id] = true
            queue[#queue + 1] = e
        end
    end
    if #queue == 0 then
        return
    end
    loadQueue, loadIndex = queue, 1
    pumpNameLoader(loadGen)
end

local function buildCategories(seenClass)
    local cats = { { id = "all", label = "All categories" } }
    local classList = {}
    for cid in pairs(seenClass) do
        classList[#classList + 1] = { id = cid, label = itemClassName(cid) }
    end
    table.sort(classList, function(a, b) return a.label < b.label end)
    for _, c in ipairs(classList) do
        cats[#cats + 1] = c
    end
    return cats
end

local function commitBuild(snap, version, realm, builtDay, entries, byID, seenClass, named)
    model.snapshot = snap
    model.entries = entries
    model.order = nil
    changedNames = {}
    model.byID = byID
    model.namedCount = named
    model.categories = buildCategories(seenClass)
    model.version = version
    model.realm = realm
    model.builtDay = builtDay
    model.built = true
    model.building = false
    model.needsDraw = not tabVisible()
    if tabVisible() then
        ageElapsed = 0
        drawHeader()
        drawFooter()
        AuctionTab.ApplyFilters()
        AuctionTab.DrawSync()
        startNameLoader()
    end
end

local function buildEntriesFromSnapshot(gen, snap, version, realm, builtDay)
    local crafted = craftedIndex()
    local entries, byID, seenClass = {}, {}, {}
    local named, cursor = 0, nil
    model.snapshot = snap

    local function step()
        if gen ~= buildGen then
            return
        end
        local startMs = debugprofilestop and debugprofilestop() or nil
        local done = 0
        while done < BUILD_BATCH do
            local id, price = next(snap.prices, cursor)
            cursor = id
            if id == nil then
                commitBuild(snap, version, realm, builtDay, entries, byID, seenClass, named)
                return
            end
            local icon, classID = itemInstant(id)
            local name, quality = resolveItem(id)
            if name then
                named = named + 1
            end
            if classID then
                seenClass[classID] = true
            end
            local entry = {
                id = id,
                price = price,
                age = snap.ages[id],
                icon = icon,
                classID = classID,
                name = name,
                nameLower = name and name:lower() or "",
                quality = quality,
                craftable = crafted[id] ~= nil,
            }
            entries[#entries + 1] = entry
            byID[id] = entry
            done = done + 1
            if startMs and done % 25 == 0 and (debugprofilestop() - startMs) >= BUILD_BUDGET_MS then
                break
            end
        end
        root.headSummary:SetText(string.format("Indexing %d / %d items…", #entries, snap.count))
        if C_Timer and C_Timer.After then
            C_Timer.After(0, step)
        else
            step()
        end
    end

    step()
end

-- Time-sliced entry builder: reads Auctionator's DB and builds browser entries
-- across frames so large 50k+ databases never hitch or time out on first open.
startBuild = function()
    stopNameLoader()
    buildGen = buildGen + 1
    local gen = buildGen
    local version, realm, builtDay = AH.Version(), AH.RealmKey(), AH.TodayDay()

    model.version = version
    model.realm = realm
    model.builtDay = builtDay
    model.built = false
    model.building = true
    if root and root.headSummary then
        root.headSummary:SetText("Indexing auction prices…")
    end

    local function onSnapshot(snap)
        if gen ~= buildGen then
            return
        end
        buildEntriesFromSnapshot(gen, snap, version, realm, builtDay)
    end

    if AH.BestSnapshotAsync then
        AH.BestSnapshotAsync(onSnapshot)
    else
        onSnapshot(AH.BestSnapshot())
    end
end

local function resolveEntry(e)
    if not e or e.name then
        return false
    end
    local name, quality = resolveItem(e.id)
    if not name then
        return false
    end
    e.name, e.nameLower, e.quality = name, name:lower(), quality
    model.namedCount = model.namedCount + 1
    if model.order == "name" then
        changedNames[e.id] = e
    end
    return true
end

local function updateAllMissingNames()
    local updated = false
    for _, e in ipairs(model.entries) do
        if resolveEntry(e) then
            updated = true
        end
    end
    return updated
end

local function filteredItems()
    if model.order ~= state.sort then
        model.entries = AH.FilterItems(model.entries, { sort = state.sort })
        model.order = state.sort
    elseif next(changedNames) then
        model.entries = AH.MergeItemNames(model.entries, changedNames)
    end
    changedNames = {}
    local items = model.entries
    if state.query ~= "" or state.classID ~= "all" or state.craftableOnly then
        items = AH.MatchingItems(items, state)
    end
    return AH.PinFavorites(items, ns.db and ns.db.ahFavorites)
end

local function findSelectedEntry()
    if not state.selected then
        return nil
    end
    for _, e in ipairs(model.items) do
        if e.id == state.selected then
            return e
        end
    end
    return nil
end

local function ensureSelection()
    if findSelectedEntry() then
        return
    end
    state.selected = model.items[1] and model.items[1].id or nil
end

function AuctionTab.DrawCategoryMenu()
    if not (root and root.catMenu) then
        return
    end
    local menu = root.catMenu
    local entries = model.categories
    menu.entries = entries
    menu.offset = math.max(0, math.min(menu.offset, math.max(0, #entries - MENU_ROWS)))
    for i, row in ipairs(menu.rows) do
        local e = entries[menu.offset + i]
        row.entry = e
        row:SetShown(e ~= nil)
        if e then
            row.label:SetText(e.label)
            row.label:SetTextColor(unpack(e.id == state.classID and Theme.accent or Theme.text))
        end
    end
    menu:SetHeight(math.min(MENU_ROWS, math.max(1, #entries)) * 20 + 8)
    menu.scroll:Update(menu.offset, MENU_ROWS, #entries)
end

function AuctionTab.DrawSortMenu()
    if not (root and root.sortMenu) then
        return
    end
    for _, row in ipairs(root.sortMenu.rows) do
        row.label:SetTextColor(unpack(row.sortID == state.sort and Theme.accent or Theme.text))
    end
end

drawHeader = function()
    local snap = model.snapshot
    if not snap or snap.count == 0 then
        root.headSummary:SetText("No auction prices yet — scan at the Auction House or click Refresh.")
        return
    end
    local parts = { ns.Plural(snap.count, "item") }
    if snap.scannedAt and snap.scannedAt > 0 then
        local when = AH.FormatScanAge(snap.scannedAt)
        if snap.by and snap.by ~= "" then
            parts[#parts + 1] = "Updated " .. when .. " by " .. snap.by
        else
            parts[#parts + 1] = "Updated " .. when
        end
    end
    if model.namedCount < snap.count then
        parts[#parts + 1] = string.format("Loading names (%d/%d)…", model.namedCount, snap.count)
    end
    root.headSummary:SetText(table.concat(parts, "  ·  "))
end

function AuctionTab.DrawList()
    if not root then
        return
    end
    local items = model.items
    state.offset = math.max(0, math.min(state.offset, math.max(0, #items - ROWS)))
    for i, row in ipairs(root.rows) do
        local idx = state.offset + i
        local e = items[idx]
        row.entry = e
        row:SetShown(e ~= nil)
        if e then
            if not e.name then
                requestItemLoad(e)
            end
            paintRowStar(row, false)
            local nextEntry = items[idx + 1]
            row.favSep:SetShown(isFavorite(e.id) and nextEntry ~= nil and not isFavorite(nextEntry.id))
            row.icon:SetTexture(e.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
            local label = e.name or ("Item #" .. e.id)
            local craftTag = e.craftable and (Theme.Hex(Theme.accent) .. " · craft|r") or ""
            row.name:SetText(Theme.QualityHex(e.quality or 1) .. label .. "|r" .. craftTag)
            row.category:SetText(itemClassName(e.classID))
            row.age:SetText(AH.FormatItemAge(e.age))
            row.price:SetText(AH.Money(e.price))
            row.selectedBg:SetShown(e.id == state.selected)
        end
    end
    -- Pre-request one page ahead while scrolling (skipped in combat).
    if not (InCombatLockdown and InCombatLockdown()) then
        local last = math.min(#items, state.offset + ROWS * 2)
        for i = state.offset + ROWS + 1, last do
            local e = items[i]
            if e and not e.name then
                requestItemLoad(e)
            end
        end
    end
    root.listScroll:Update(state.offset, ROWS, #items)
    drawListHeader()

    if #items == 0 then
        local snap = model.snapshot
        if not snap or snap.count == 0 then
            root.empty:SetText(AH.HasAuctionator()
                and "No auction prices yet. Scan at the Auction House, or click Refresh below to check your guild."
                or "No auction prices yet. Click Refresh below to fetch prices from your guild.")
        else
            root.empty:SetText("No items match your filter.")
        end
    else
        root.empty:SetText("")
    end
end

function AuctionTab.DrawDetail()
    if not root then
        return
    end
    local e = findSelectedEntry()
    local has = e ~= nil
    root.detailEmpty:SetShown(not has)
    root.detailTile:SetShown(has)
    root.detailName:SetShown(has)
    root.detailMeta:SetShown(has)
    root.detailPrice:SetShown(has)
    root.favorite:SetShown(has)
    root.viewRecipe:SetShown(has and e.craftable)
    root.shop:SetShown(has and AH.HasAuctionator())
    if not has then
        return
    end
    setStar(root.favorite.star, isFavorite(e.id))
    root.detailIcon:SetTexture(e.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
    root.detailTile:SetQuality(e.quality)
    local name = e.name or ("Item #" .. e.id)
    root.detailName:SetText(Theme.QualityHex(e.quality or 1) .. name .. "|r")

    local metaParts = {}
    local cat = itemClassName(e.classID)
    if cat ~= "" then
        metaParts[#metaParts + 1] = cat
    end
    local vendor = AH.VendorPrice(e.id)
    if vendor then
        metaParts[#metaParts + 1] = "Vendor: " .. AH.Money(vendor)
    end
    local age = AH.FormatItemAge(e.age)
    if age ~= "" then
        metaParts[#metaParts + 1] = "Seen " .. age
    end
    root.detailMeta:SetText(table.concat(metaParts, "  ·  "))
    root.detailPrice:SetText("Auction buyout: " .. AH.Money(e.price))
end

drawFooter = function()
    local snap = model.snapshot
    local src
    if snap and snap.hasLocal and snap.hasGuild then
        src = "Local & guild prices"
    elseif snap and snap.hasLocal then
        src = "Local prices"
    elseif snap and snap.hasGuild then
        src = "Guild prices"
    else
        src = "No prices yet"
    end
    root.footer:SetText(src)
end

function AuctionTab.DrawSync()
    if not tabVisible() then
        return
    end
    local disabled = ns.db and ns.db.settings and ns.db.settings.ahSync == false
    if disabled then
        root.syncText:SetText("Price sync disabled in settings")
        root.syncButton:SetDisabled(true)
        return
    end
    root.syncText:SetText(ns.AuctionSync.StatusText())
    local inGuild = IsInGuild and IsInGuild()
    local busy = ns.AuctionSync.Cooldown() > 0
    root.syncButton:SetDisabled(not inGuild or busy)
end

function AuctionTab.ToggleFavorite(itemID)
    local favs = itemID and ahFavorites()
    if not favs then
        return
    end
    favs[itemID] = not favs[itemID] or nil
    if root then
        AuctionTab.ApplyFilters()
    end
end

function AuctionTab.SetSort(sortID)
    if not AH.SortInfo(sortID) then
        return
    end
    state.sort, state.offset = sortID, 0
    if ns.db and ns.db.settings then
        ns.db.settings.ahSort = sortID
    end
    if tabVisible() then
        AuctionTab.ApplyFilters()
    else
        model.needsDraw = true
    end
end

function AuctionTab.ClearNameCache()
    if ns.db then
        ns.db.itemNames = {}
    end
    model.built = false
    if tabVisible() then
        AuctionTab.Refresh(true)
    end
end

function AuctionTab.ApplyFilters()
    if not root then
        return
    end
    local catLabel = "All categories"
    for _, c in ipairs(model.categories) do
        if c.id == state.classID then
            catLabel = c.label
            break
        end
    end
    root.category:SetLabel(catLabel)
    local sortInfo = AH.SortInfo(state.sort) or AH.SORTS[1]
    root.sort:SetLabel(sortInfo.buttonLabel)

    model.items = filteredItems()
    ensureSelection()
    AuctionTab.DrawList()
    AuctionTab.DrawDetail()
    AuctionTab.DrawCategoryMenu()
    AuctionTab.DrawSortMenu()
end

local function queueRedraw()
    if redrawQueued then
        return
    end
    redrawQueued = true
    local function finish()
        redrawQueued = false
        if not tabVisible() then
            model.needsDraw = true
            return
        end
        drawHeader()
        if (state.query or "") ~= "" or state.sort == "name" then
            model.items = filteredItems()
            ensureSelection()
        end
        AuctionTab.DrawList()
        AuctionTab.DrawDetail()
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(REDRAW_DEBOUNCE, finish)
    else
        finish()
    end
end

function AuctionTab.Refresh(force)
    if not tabVisible() then
        return
    end
    if AH.HookScans then
        AH.HookScans()
    end
    ageElapsed = 0
    local version, realm, today = AH.Version(), AH.RealmKey(), AH.TodayDay()
    if not force and model.version == version and model.realm == realm and model.builtDay == today then
        if model.built then
            if model.needsDraw then
                model.needsDraw = false
                AuctionTab.ApplyFilters()
            end
            drawHeader()
            drawFooter()
            AuctionTab.DrawSync()
            if model.snapshot and model.namedCount < model.snapshot.count and not loadQueue then
                startNameLoader()
            end
            return
        end
        if model.building then
            AuctionTab.DrawSync()
            return
        end
    end
    startBuild()
end

-- Both WoW events can report the same failure. Allow one retry per entry
-- and snapshot, deferring hidden tabs to the normal background loader.
local function retryLoad(e)
    if not e or e.name or e.retried or not e.requested then
        return
    end
    e.retried = true
    local function retry()
        if e.name or model.byID[e.id] ~= e then
            return
        end
        if tabVisible() and InCombatLockdown and InCombatLockdown() then
            C_Timer.After(PRIME_COMBAT_WAIT, retry)
            return
        end
        e.requested = nil
        if tabVisible() then
            requestItemLoad(e)
        end
    end
    C_Timer.After(LOAD_RETRY_DELAY, retry)
end

-- Retain late results across tab switches, deferring only the redraw.
function AuctionTab.OnItemLoaded(itemID, success)
    if not model.built then
        return
    end
    if itemID then
        local e = model.byID[itemID]
        if success == false or not resolveEntry(e) then
            retryLoad(e)
            return
        end
    elseif not updateAllMissingNames() then
        return
    end
    if not tabVisible() then
        model.needsDraw = true
        return
    end
    queueRedraw()
end

AuctionTab.ItemDataArrived = AuctionTab.OnItemLoaded

ns.AuctionSync.OnState = AuctionTab.DrawSync

Theme.OnChange(function()
    if not root then
        return
    end
    for _, row in ipairs(root.rows or {}) do
        row.selectedBg:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 0.16)
    end
    if tabVisible() then
        AuctionTab.DrawList()
    end
end)
