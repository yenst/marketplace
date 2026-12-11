local _, ns = ...

-- Opt-in mailbox helper: adds a compact Marketplace button above the mailbox
-- that opens a clean popup listing tradeable recipe patterns in your bags and
-- guildmates who can learn them (now or once they level up). Clicking a
-- guildmate prefills the Send Mail form with the attached pattern and note.
local Theme, W, Data = ns.Theme, ns.W, ns.Data

local Mail = {}
ns.Mail = Mail

local POPUP_WIDTH = 344
local POPUP_HEIGHT = 385
local PAD = 10
local ROW_HEIGHT = 28
local VISIBLE_ROWS = 11
local BUTTON_WIDTH = 114
local BUTTON_WIDTH_BADGE = 136
local BUTTON_HEIGHT = 22
local DEFAULT_BAG_SLOTS = 4
local DEFAULT_MAX_ATTACHMENTS = 12
local UNKNOWN_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local launcher
local popup
local patterns
local mailOpen = false
local userMoved = false
local state = {
    suggestions = {},
    rows = {},
    offset = 0,
    collapsed = {},
    activeKey = nil,
    feedback = nil,
}

-- Bag & item helpers ---------------------------------------------------------

local function bagNumSlots(bag)
    if C_Container and C_Container.GetContainerNumSlots then
        return C_Container.GetContainerNumSlots(bag) or 0
    end
    if GetContainerNumSlots then
        return GetContainerNumSlots(bag) or 0
    end
    return 0
end

local function isSlotBound(bag, slot, infoBound)
    if infoBound ~= nil then
        return infoBound == true
    end
    if C_Item and C_Item.IsBound and ItemLocation and ItemLocation.CreateFromBagAndSlot then
        local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
        if loc and (not C_Item.DoesItemExist or C_Item.DoesItemExist(loc)) then
            return C_Item.IsBound(loc) == true
        end
    end
    return false
end

local function resolveItemDisplay(itemID, hyperlink, name, icon, quality)
    if (not name or name == "") and hyperlink then
        name = hyperlink:match("%[(.-)%]")
    end
    if (not name or name == "" or not icon or not quality) and itemID then
        local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if getInfo then
            local infoName, _, infoQuality, _, _, _, _, _, _, infoIcon = getInfo(itemID)
            name = (name and name ~= "") and name or infoName
            quality = quality or infoQuality
            icon = icon or infoIcon
        end
    end
    if (not name or name == "") and itemID and C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(itemID)
    end
    return name, icon, quality
end

local function readBagSlot(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if not (info and info.itemID) then
            return nil
        end
        local name, icon, quality = resolveItemDisplay(
            info.itemID, info.hyperlink, info.itemName, info.iconFileID, info.quality
        )
        return {
            itemID = info.itemID,
            bag = bag,
            slot = slot,
            count = info.stackCount or 1,
            name = name,
            icon = icon,
            quality = quality,
            hyperlink = info.hyperlink,
            bound = isSlotBound(bag, slot, info.isBound),
        }
    end
    if not GetContainerItemInfo then
        return nil
    end
    local texture, count, _, quality, _, _, hyperlink, _, _, itemID = GetContainerItemInfo(bag, slot)
    if not itemID and hyperlink then
        itemID = tonumber(hyperlink:match("item:(%d+)"))
    end
    if not itemID then
        return nil
    end
    local name, icon, resolvedQuality = resolveItemDisplay(itemID, hyperlink, nil, texture, quality)
    return {
        itemID = itemID,
        bag = bag,
        slot = slot,
        count = count or 1,
        name = name,
        icon = icon,
        quality = resolvedQuality,
        hyperlink = hyperlink,
        bound = isSlotBound(bag, slot, nil),
    }
end

local function scanBags()
    local items = {}
    local lastBag = NUM_BAG_SLOTS or DEFAULT_BAG_SLOTS
    for bag = 0, lastBag do
        for slot = 1, bagNumSlots(bag) do
            local entry = readBagSlot(bag, slot)
            if entry then
                items[#items + 1] = entry
            end
        end
    end
    return items
end

-- Confirms the expected bag slot still holds an unbound copy of itemID,
-- falling back to a full bag scan if the player moved items around.
local function findBagSlot(itemID, preferredBag, preferredSlot)
    if preferredBag ~= nil and preferredSlot ~= nil then
        local current = readBagSlot(preferredBag, preferredSlot)
        if current and current.itemID == itemID and not current.bound then
            return preferredBag, preferredSlot
        end
    end
    local lastBag = NUM_BAG_SLOTS or DEFAULT_BAG_SLOTS
    for bag = 0, lastBag do
        for slot = 1, bagNumSlots(bag) do
            local entry = readBagSlot(bag, slot)
            if entry and entry.itemID == itemID and not entry.bound then
                return bag, slot
            end
        end
    end
    return nil, nil
end

local function insertLink(link)
    if not link then
        return
    end
    if ChatFrameUtil and ChatFrameUtil.InsertLink then
        ChatFrameUtil.InsertLink(link)
    elseif ChatEdit_InsertLink then
        ChatEdit_InsertLink(link)
    end
end

-- Mail prefill helpers -------------------------------------------------------

local function openSendMailTab()
    if SendMailFrame and SendMailFrame.IsShown and SendMailFrame:IsShown() then
        return
    end
    if MailFrameTab_OnClick then
        MailFrameTab_OnClick(MailFrameTab2, 2)
    elseif MailFrameTab2 and MailFrameTab2.Click then
        MailFrameTab2:Click()
    else
        if PanelTemplates_SetTab and MailFrame then
            PanelTemplates_SetTab(MailFrame, 2)
        end
        if InboxFrame and InboxFrame.Hide then
            InboxFrame:Hide()
        end
        if SendMailFrame and SendMailFrame.Show then
            SendMailFrame:Show()
        end
    end
end

local function sendMailAttachmentState()
    local count, firstItemID = 0, nil
    local limit = ATTACHMENTS_MAX_SEND or DEFAULT_MAX_ATTACHMENTS
    for i = 1, limit do
        local link = GetSendMailItemLink and GetSendMailItemLink(i) or nil
        local name = GetSendMailItem and (GetSendMailItem(i)) or nil
        if link or name then
            count = count + 1
            if not firstItemID and link then
                firstItemID = tonumber(link:match("item:(%d+)"))
            end
        end
    end
    return count, firstItemID
end

-- Uses PickupContainerItem + ClickSendMailItemButton instead of
-- UseContainerItem so a recipe pattern can never be accidentally learned if
-- the Send Mail tab isn't ready.
local function attachBagItem(bag, slot, itemID)
    local count, firstItemID = sendMailAttachmentState()
    if count == 1 and firstItemID == itemID then
        return true
    end
    if count > 0 and ClearSendMail then
        ClearSendMail()
    end
    if ClearCursor then
        ClearCursor()
    end
    if C_Container and C_Container.PickupContainerItem then
        C_Container.PickupContainerItem(bag, slot)
    elseif PickupContainerItem then
        PickupContainerItem(bag, slot)
    else
        return false
    end
    if ClickSendMailItemButton then
        ClickSendMailItemButton()
    end
    if ClearCursor then
        ClearCursor()
    end
    return true
end

local function setEditBoxText(box, text)
    if box and box.SetText then
        box:SetText(text or "")
    end
end

local function prefillMail(suggestion, recipient)
    local bag, slot = findBagSlot(suggestion.itemID, suggestion.bag, suggestion.slot)
    if not bag then
        state.feedback = "Recipe is no longer in your bags."
        Mail.Refresh()
        return false
    end
    openSendMailTab()
    attachBagItem(bag, slot, suggestion.itemID)
    setEditBoxText(SendMailNameEditBox, recipient.name)
    setEditBoxText(SendMailSubjectEditBox, suggestion.name)
    setEditBoxText(SendMailBodyEditBox, recipient.body)
    if SendMailFrame_CanSend then
        SendMailFrame_CanSend()
    end
    state.activeKey = suggestion.itemID .. ":" .. recipient.key
    state.feedback = "Prefilled mail to " .. recipient.name
    Mail.Draw()
    return true
end

-- Data refresh ---------------------------------------------------------------

local function isEnabled()
    return not (ns.db and ns.db.settings and ns.db.settings.mailHelper == false)
end

local function rebuildSuggestions()
    if not (IsInGuild() and ns.db and ns.RecipeDB and ns.Window and ns.Window.Model) then
        state.suggestions = {}
        state.rows = {}
        state.offset = 0
        return
    end
    patterns = patterns or Data.PatternIndex(ns.RecipeDB)
    local model = ns.Window.Model()
    state.suggestions = Data.MailSuggestions(scanBags(), model.recipes, model.crafters, patterns)
    state.rows = Data.MailRows(state.suggestions, state.collapsed)
    local maxOffset = math.max(0, #state.rows - VISIBLE_ROWS)
    state.offset = math.min(state.offset, maxOffset)
end

-- Visual helpers -------------------------------------------------------------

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

local function recipientStatusText(recipient, requiredSkill)
    if recipient.canLearn then
        local ready = Theme.Hex(Theme.online) .. "Can learn|r"
        if recipient.skill and recipient.skill > 0 then
            return recipient.skill .. " · " .. ready
        end
        return ready
    end
    if recipient.skill and recipient.skill > 0 then
        return recipient.skill .. " · Needs " .. requiredSkill
    end
    return "Needs " .. requiredSkill
end

-- Popup UI -------------------------------------------------------------------

local function onRowClick(self)
    local item = self.item
    if not item then
        return
    end
    if item.header then
        local s = item.suggestion
        if IsModifiedClick and IsModifiedClick("CHATLINK") and s.hyperlink then
            insertLink(s.hyperlink)
            return
        end
        state.collapsed[s.itemID] = not state.collapsed[s.itemID] or nil
        state.rows = Data.MailRows(state.suggestions, state.collapsed)
        local maxOffset = math.max(0, #state.rows - VISIBLE_ROWS)
        state.offset = math.min(state.offset, maxOffset)
        Mail.Draw()
        return
    end
    prefillMail(item.suggestion, item.recipient)
end

local function onRowEnter(self)
    local item = self.item
    if not item then
        return
    end
    self.hover:Show()
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if item.header then
        local s = item.suggestion
        if GameTooltip.SetBagItem and s.bag ~= nil and s.slot ~= nil then
            GameTooltip:SetBagItem(s.bag, s.slot)
        elseif GameTooltip.SetItemByID then
            GameTooltip:SetItemByID(s.itemID)
        end
        GameTooltip:Show()
        return
    end
    local r, s = item.recipient, item.suggestion
    local title = "Prefill mail to " .. r.name .. (r.mine and " (Your alt)" or "")
    GameTooltip:AddLine(title, 1, 1, 1)
    GameTooltip:AddLine(s.name, Theme.accent[1], Theme.accent[2], Theme.accent[3])
    GameTooltip:AddLine('"' .. r.body .. '"', 0.78, 0.78, 0.78, true)
    GameTooltip:Show()
end

local function buildRow(list, index)
    local row = CreateFrame("Button", nil, list)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 3, -3 - (index - 1) * ROW_HEIGHT)
    row:SetPoint("TOPRIGHT", -12, -3 - (index - 1) * ROW_HEIGHT)

    row.band = row:CreateTexture(nil, "BACKGROUND", nil, -1)
    row.band:SetAllPoints()
    row.band:SetColorTexture(1, 1, 1, 0.05)

    row.sep = W.Line(row, Theme.hairline)
    row.sep:SetPoint("TOPLEFT")
    row.sep:SetPoint("TOPRIGHT")

    row.selectedBg = row:CreateTexture(nil, "BACKGROUND")
    row.selectedBg:SetAllPoints()
    row.selectedBg:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 0.16)

    row.hover = row:CreateTexture(nil, "BACKGROUND")
    row.hover:SetAllPoints()
    row.hover:SetColorTexture(1, 1, 1, 0.06)
    row.hover:Hide()

    row.tile = W.IconTile(row, 22)
    row.tile:SetPoint("LEFT", 5, 0)

    row.dot = row:CreateTexture(nil, "ARTWORK")
    row.dot:SetSize(6, 6)
    row.dot:SetPoint("LEFT", 12, 0)
    row.dot:SetColorTexture(unpack(Theme.online))

    row.class = row:CreateTexture(nil, "ARTWORK")
    row.class:SetSize(16, 16)
    row.class:SetPoint("LEFT", 23, 0)

    row.label = W.Text(row, 12)
    row.label:SetPoint("LEFT", 33, 0)
    row.label:SetPoint("RIGHT", -112, 0)

    row.meta = W.Text(row, 11, Theme.muted, "RIGHT")
    row.meta:SetPoint("RIGHT", -6, 0)

    row:SetScript("OnEnter", onRowEnter)
    row:SetScript("OnLeave", function(self)
        self.hover:Hide()
        GameTooltip:Hide()
    end)
    row:SetScript("OnClick", onRowClick)
    return row
end

local function paintHeaderRow(row, item, isFirst)
    local s = item.suggestion
    row.band:Show()
    row.sep:SetShown(not isFirst)
    row.selectedBg:Hide()
    row.dot:Hide()
    row.class:Hide()
    row.tile:Show()
    row.tile.icon:SetTexture(s.icon or UNKNOWN_ICON)
    row.tile:SetQuality(s.quality)

    row.label:ClearAllPoints()
    row.label:SetPoint("LEFT", 33, 0)
    row.label:SetPoint("RIGHT", -110, 0)
    local countTag = s.count > 1 and (Theme.Hex(Theme.muted) .. " x" .. s.count .. "|r") or ""
    row.label:SetText(Theme.QualityHex(s.quality) .. s.name .. "|r" .. countTag)
    row.label:SetTextColor(unpack(Theme.text))

    local profLabel = s.skill > 0 and (s.profName .. " " .. s.skill) or s.profName
    local fold = item.collapsed and " +" or ""
    row.meta:SetText(profLabel .. fold)
    row.meta:SetTextColor(unpack(Theme.muted))
end

local function paintRecipientRow(row, item)
    local r, s = item.recipient, item.suggestion
    local key = s.itemID .. ":" .. r.key
    row.band:Hide()
    row.sep:Hide()
    row.tile:Hide()
    row.selectedBg:SetColorTexture(Theme.accent[1], Theme.accent[2], Theme.accent[3], 0.16)
    row.selectedBg:SetShown(state.activeKey == key)
    row.dot:SetShown(r.online)
    setClassIcon(row.class, r.class)

    row.label:ClearAllPoints()
    row.label:SetPoint("LEFT", 44, 0)
    row.label:SetPoint("RIGHT", -124, 0)
    local altTag = r.mine and (Theme.Hex(Theme.muted) .. " (Alt)|r") or ""
    row.label:SetText(r.name .. altTag)
    local color = r.canLearn and classColor(r.class) or Theme.muted
    row.label:SetTextColor(unpack(color))

    row.meta:SetText(recipientStatusText(r, s.skill))
    row.meta:SetTextColor(unpack(r.canLearn and Theme.text or Theme.muted))
end

local function dockPopup()
    if not (popup and MailFrame) or userMoved then
        return
    end
    popup:ClearAllPoints()
    popup:SetPoint("TOPLEFT", MailFrame, "TOPRIGHT", 6, 0)
end

local function updateLauncher()
    if not launcher then
        return
    end
    local show = isEnabled() and IsInGuild()
    launcher:SetShown(show)
    if not show then
        return
    end
    local count = #state.suggestions
    if count > 0 then
        launcher:SetWidth(BUTTON_WIDTH_BADGE)
        launcher:SetLabel("Marketplace " .. Theme.Hex(Theme.accent) .. "(" .. count .. ")|r")
    else
        launcher:SetWidth(BUTTON_WIDTH)
        launcher:SetLabel("Marketplace")
    end
    launcher:SetSelected(popup and popup:IsShown() or false)
end

local function ensurePopup()
    if popup then
        return popup
    end
    popup = W.Window("MarketplaceMailPopup", POPUP_WIDTH, POPUP_HEIGHT, "Mail Recipes", function()
        userMoved = true
    end)
    popup.subtitle:Hide()

    local list = W.Panel(popup, "inset")
    list:SetPoint("TOPLEFT", PAD, -(W.TITLE_BAR_HEIGHT + PAD))
    list:SetPoint("BOTTOMRIGHT", -PAD, W.FOOTER_BAR_HEIGHT + PAD)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        local maxOffset = math.max(0, #state.rows - VISIBLE_ROWS)
        state.offset = math.max(0, math.min(maxOffset, state.offset - delta))
        Mail.Draw()
    end)
    popup.list = list

    popup.rows = {}
    for i = 1, VISIBLE_ROWS do
        popup.rows[i] = buildRow(list, i)
    end
    popup.scrollBar = W.ScrollBar(list, function(nextOffset)
        state.offset = nextOffset
        Mail.Draw()
    end)
    popup.scrollBar:SetPoint("TOPRIGHT", -3, -4)
    popup.scrollBar:SetPoint("BOTTOMRIGHT", -3, 4)

    popup.empty = W.Text(list, 12, Theme.muted, "CENTER")
    popup.empty:SetPoint("LEFT", 20, 0)
    popup.empty:SetPoint("RIGHT", -20, 0)
    popup.empty:SetWordWrap(true)

    local footerRule = W.Line(popup, Theme.hairline)
    footerRule:SetPoint("BOTTOMLEFT", 0, W.FOOTER_BAR_HEIGHT)
    footerRule:SetPoint("BOTTOMRIGHT", 0, W.FOOTER_BAR_HEIGHT)

    popup.footer = W.Text(popup, 11, Theme.muted)
    popup.footer:SetPoint("BOTTOMLEFT", 10, 7)
    popup.footer:SetPoint("BOTTOMRIGHT", -10, 7)

    popup:HookScript("OnHide", function()
        updateLauncher()
    end)
    return popup
end

local function ensureButton()
    if launcher or not MailFrame then
        return launcher
    end
    launcher = W.Button(MailFrame, "Marketplace", BUTTON_WIDTH, BUTTON_HEIGHT, function()
        Mail.Toggle()
    end, { icon = ns.ICON, iconSize = 14 })
    launcher:SetPoint("BOTTOMRIGHT", MailFrame, "TOPRIGHT", 0, 4)
    W.Tooltip(launcher, function(tip)
        tip:AddLine("Marketplace · Mail Recipes", 1, 1, 1)
        tip:AddLine("See which guildmates can learn the recipe patterns in your bags and prefill a mail to them.", 0.7, 0.7, 0.7, true)
        local count = #state.suggestions
        if count > 0 then
            tip:AddLine(" ")
            tip:AddLine(ns.Plural(count, "recipe") .. " in your bags matched guildmates.", Theme.accent[1], Theme.accent[2], Theme.accent[3])
        end
    end)
    if MailFrame.HookScript then
        MailFrame:HookScript("OnHide", function()
            Mail.OnMailClosed()
        end)
    end
    updateLauncher()
    return launcher
end

-- Public API -----------------------------------------------------------------

function Mail.Draw()
    updateLauncher()
    if not (popup and popup:IsShown()) then
        return
    end
    for i = 1, VISIBLE_ROWS do
        local row = popup.rows[i]
        local idx = state.offset + i
        local item = state.rows[idx]
        row.item = item
        if item then
            if item.header then
                paintHeaderRow(row, item, idx == 1)
            else
                paintRecipientRow(row, item)
            end
            row:Show()
        else
            row:Hide()
        end
    end
    popup.scrollBar:Update(state.offset, VISIBLE_ROWS, #state.rows)

    local hasRows = #state.rows > 0
    popup.empty:SetShown(not hasRows)
    if not hasRows then
        if not IsInGuild() then
            popup.empty:SetText("Join a guild to see recipe mail suggestions.")
        else
            popup.empty:SetText("No tradeable recipes in your bags need a guildmate.\n\nPatterns, plans, and formulas that a guildmate doesn't know yet will appear here.")
        end
    end

    if state.feedback then
        popup.footer:SetText(state.feedback)
    elseif #state.suggestions > 0 then
        popup.footer:SetText(ns.Plural(#state.suggestions, "recipe") .. " · Click a guildmate to prefill")
    else
        popup.footer:SetText("No recipes to send")
    end
end

function Mail.Refresh()
    rebuildSuggestions()
    Mail.Draw()
end

function Mail.Toggle()
    ensureButton()
    ensurePopup()
    if popup:IsShown() then
        popup:Hide()
        updateLauncher()
        return
    end
    state.feedback = nil
    dockPopup()
    popup:Show()
    Mail.Refresh()
end

function Mail.OnMailShow()
    mailOpen = true
    userMoved = false
    state.activeKey = nil
    state.feedback = nil
    ensureButton()
    Mail.Refresh()
end

function Mail.OnMailClosed()
    mailOpen = false
    state.activeKey = nil
    state.feedback = nil
    if popup and popup:IsShown() then
        popup:Hide()
    end
    updateLauncher()
end

function Mail.OnMailSent()
    if not mailOpen then
        return
    end
    state.activeKey = nil
    state.feedback = nil
    Mail.Refresh()
end

function Mail.OnMailChanged()
    if not mailOpen then
        return
    end
    local count = sendMailAttachmentState()
    if count == 0 then
        state.activeKey = nil
    end
    Mail.Refresh()
end

function Mail.OnBagUpdate()
    if not mailOpen then
        return
    end
    Mail.Refresh()
end

function Mail.OnItemData()
    if mailOpen and popup and popup:IsShown() then
        Mail.Refresh()
    end
end

function Mail.Update()
    ensureButton()
    if not isEnabled() and popup and popup:IsShown() then
        popup:Hide()
    end
    if mailOpen then
        Mail.Refresh()
    else
        updateLauncher()
    end
end

function Mail.Init()
    ensureButton()
    updateLauncher()
end

function Mail.Button()
    return launcher
end

function Mail.Popup()
    return popup
end

ns.OnRefresh(function()
    if mailOpen then
        Mail.Refresh()
    end
end)

Theme.OnChange(function()
    Mail.Draw()
end)
