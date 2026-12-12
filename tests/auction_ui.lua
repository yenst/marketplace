-- Auction browser smoke checks using the existing Marketplace window.
local ns = ...
local win = MarketplaceWindow
local tab = win.ah
local originalSnapshot = ns.AH.BestSnapshotAsync
local originalFilter = ns.AH.FilterItems
local originalTimer, originalItem = C_Timer, C_Item
local pending, attempts, sorts = {}, {}, 0
local names = { [21] = "Silver", [22] = "Tin" }

C_Timer = { After = function(_, fn) pending[#pending + 1] = fn end }
local function flush()
    while #pending > 0 do
        table.remove(pending, 1)()
    end
end

C_Item = {
    GetItemNameByID = function(id) return names[id] end,
    RequestLoadItemDataByID = function(id) attempts[id] = (attempts[id] or 0) + 1 end,
}
ns.AH.BestSnapshotAsync = function(callback)
    callback({ prices = { [21] = 50, [22] = 20, [23] = 80, [24] = 60, [25] = 90 }, ages = {}, count = 5 })
end
ns.AH.FilterItems = function(...)
    sorts = sorts + 1
    return originalFilter(...)
end

local function search(text)
    tab.search:SetText(text)
    tab.search:Fire("OnTextChanged")
    flush()
end

ns.AH.MarkDirty()
ns.Window.ShowAuctions()
ns.AuctionTab.SetSort("name")
flush()
local initialSorts = sorts
search("silver")
assert(tab.rows[1].entry.id == 21 and not tab.rows[2].shown, "name filter uses sorted entries")
search("gold")
assert(not tab.rows[1].shown, "unknown name not in search results")
assert(attempts[23] == 1, "item data requested only once while pending")

win.guildTab:Fire("OnClick")
names[23] = "Gold"
ns.Window.ItemDataArrived(23, true)
assert(not tab.rows[1].shown, "hidden auction search redraw deferred")
win.ahTab:Fire("OnClick")
assert(tab.rows[1].entry.id == 23 and attempts[23] == 1, "late item searchable when tab reopens")

ns.Window.ItemDataArrived(24, false)
ns.Window.ItemDataArrived(24, false)
flush()
ns.Window.ItemDataArrived(24, false)
flush()
assert(attempts[24] == 2, "duplicate failures trigger only one retry")
search("")
ns.AuctionTab.ToggleFavorite(22)
names[24], names[25] = "Tin", "Copper"
ns.Window.ItemDataArrived(24, true)
ns.Window.ItemDataArrived(25, true)
win:Hide()
flush()
win:Show()
assert(tab.rows[1].entry.id == 22, "favorite stays pinned when late names merge")
search("tin")
assert(tab.rows[1].entry.id == 22 and tab.rows[2].entry.id == 24, "favorites in search")
ns.AuctionTab.ToggleFavorite(22)
search("")
for i, id in ipairs({ 25, 23, 21, 22, 24 }) do
    assert(tab.rows[i].entry.id == id, "loaded names merge in name and ID order after reopening")
end
assert(sorts == initialSorts, "search and late names avoid sorting the full list again")
ns.AuctionTab.SetSort("price_desc")
assert(tab.rows[1].entry.id == 25 and tab.rows[2].entry.id == 23, "changing sort replaces cached order")

ns.AH.BestSnapshotAsync, ns.AH.FilterItems = originalSnapshot, originalFilter
C_Timer, C_Item = originalTimer, originalItem
