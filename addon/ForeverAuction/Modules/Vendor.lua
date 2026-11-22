-- Forever Auction module: auctions listed for less than a vendor pays.
-- One row per item, adding up every auction of it that is below vendor price.
-- Rows are sorted by the profit on one piece (bought at the cheapest listing), biggest first.

local _, FA = ...

local PER_TICK = 4000
local MAX_RETRIES = 15

local Vendor = FA:RegisterModule({
    key = "vendor",
    title = "Below Vendor",
    order = 10,
    columns = {
        { key = "item",   title = "Item",           width = 210 },
        { key = "qty",    title = "Qty",            width = 45, align = "RIGHT" },
        { key = "cost",   title = "Price each",     width = 90, align = "RIGHT" },
        { key = "vendor", title = "Vendor each",    width = 90, align = "RIGHT" },
        { key = "each",   title = "Profit each",    width = 90, align = "RIGHT" },
        { key = "profit", title = "If you buy all", width = 90, align = "RIGHT" },
    },
    action = { label = "Find" },
    empty = "No scan yet. Press Scan.",
})

--- true if the auction was counted as a deal, false if its vendor price hasn't loaded yet.
local function Evaluate(self, auction)
    if auction.mine or auction.buyout <= 0 then return nil end
    local sell = FA:GetSellPrice(auction.itemId)
    if sell == nil then return false end
    local vendorTotal = sell * auction.count
    if sell <= 0 or auction.buyout >= vendorTotal then return nil end

    local group = self.groups[auction.itemId]
    if not group then
        group = { itemId = auction.itemId, sell = sell, qty = 0, cost = 0, lots = 0, sample = auction }
        self.groups[auction.itemId] = group
    end
    group.qty = group.qty + auction.count
    group.cost = group.cost + auction.buyout
    group.lots = group.lots + 1
    local each = auction.buyout / auction.count
    if not group.cheapest or each < group.cheapest then group.cheapest = each end
    if not group.dearest or each > group.dearest then group.dearest = each end
    return true
end

--- Turns the groups into sorted rows and tells the window.
function Vendor:Publish()
    local rows = {}
    local total = 0
    for itemId, group in pairs(self.groups) do
        local vendorTotal = group.sell * group.qty
        local profit = vendorTotal - group.cost
        local link = FA.Scanner:GetLink(group.sample)
        -- One piece, bought at the cheapest listing. Dearer listings of it earn less.
        local each = group.sell - group.cheapest
        total = total + profit
        rows[#rows + 1] = {
            group = group,
            link = link,
            profit = profit,
            each = each,
            name = FA:GetItemName(itemId) or "",
            cells = {
                item = link or FA:GetItemName(itemId) or ("Item " .. itemId .. " (loading)"),
                qty = tostring(group.qty),
                cost = FA:FormatMoney(group.cheapest),
                vendor = FA:FormatMoney(group.sell),
                each = FA:FormatMoney(each),
                profit = FA:FormatMoney(profit),
            },
        }
    end
    table.sort(rows, function(a, b)
        if a.each ~= b.each then return a.each > b.each end
        if a.profit ~= b.profit then return a.profit > b.profit end
        if a.name ~= b.name then return a.name < b.name end
        return a.group.itemId < b.group.itemId
    end)
    self.rows = rows

    if not self.scanned then
        self.empty = "No scan yet. Press Scan."
        self.summary = nil
    elseif self.job or #self.pending > 0 then
        self.empty = "Checking vendor prices..."
        self.summary = string.format("%d deals so far, still checking %d auctions...", #rows, #self.pending)
    elseif #rows > 0 then
        self.summary = string.format("%d items below vendor price, %s profit if you bought every one", #rows, FA:FormatMoney(total))
    else
        self.empty = string.format("Checked %d auctions: nothing is listed below vendor price right now.", self.checked or 0)
        self.summary = nil
    end
    FA:Fire("ROWS_CHANGED", self.key)
end

--- Checks a set of auctions: the whole scan, or the ones still waiting on a vendor price.
function Vendor:Process(auctions)
    if self.job then self.job.cancelled = true end
    local pending = {}
    self.pending = pending
    self.job = FA:RunChunked(#auctions, PER_TICK, function(i)
        local auction = auctions[i]
        if Evaluate(self, auction) == false then
            pending[#pending + 1] = auction
        end
    end, function()
        self.job = nil
        -- Vendor prices the game hadn't loaded yet: look again shortly, then give up on them.
        if #pending > 0 and self.retries < MAX_RETRIES then
            self.retries = self.retries + 1
            FA:After(2, function()
                if not self.job and self.pending == pending then self:Process(pending) end
            end)
        elseif #pending > 0 then
            self.pending = {}
        end
        self:Publish()
    end)
    self:Publish()
end

function Vendor:Reset()
    if self.job then self.job.cancelled = true end
    self.job = nil
    self.groups = {}
    self.pending = {}
    self.rows = {}
    self.retries = 0
end

function Vendor:OnInit()
    self:Reset()
    FA:On("SCAN_START", function()
        self:Reset()
        self.scanned = false
        self.empty = "Scanning..."
        self.summary = nil
        FA:Fire("ROWS_CHANGED", self.key)
    end)
    -- Names and links arrive after the rows are first drawn; redraw when they do.
    FA:On("ITEM_INFO", function()
        if self.scanned and not self.job and #self.pending == 0 then self:Publish() end
    end)
end

function Vendor:OnScanComplete(auctions)
    self:Reset()
    self.scanned = true
    self.checked = #auctions
    self:Process(auctions)
end

function Vendor:GetRows()
    return self.rows
end

function Vendor:OnRowClick(row)
    FA.Scanner:SearchBrowse(row.group.itemId)
end

Vendor.action.OnClick = function(self, row)
    FA.Scanner:SearchBrowse(row.group.itemId)
end

function Vendor:OnRowTooltip(row, tooltip)
    local group = row.group
    tooltip:AddLine(" ")
    tooltip:AddDoubleLine("Vendor pays each", FA:FormatMoney(group.sell), 1, 0.82, 0)
    if group.cheapest == group.dearest then
        tooltip:AddDoubleLine("Listed for each", FA:FormatMoney(group.cheapest), 1, 0.82, 0)
    else
        tooltip:AddDoubleLine("Listed for each",
            FA:FormatMoney(group.cheapest) .. " to " .. FA:FormatMoney(group.dearest), 1, 0.82, 0)
    end
    tooltip:AddDoubleLine("All of them cost", FA:FormatMoney(group.cost), 1, 0.82, 0)
    tooltip:AddDoubleLine("All of them vendor for", FA:FormatMoney(group.sell * group.qty), 1, 0.82, 0)
    tooltip:AddLine(string.format("Buy the cheapest %d (%d auctions) and sell them to a vendor.", group.qty, group.lots), 1, 1, 1, true)
    tooltip:AddLine("Click to show this item in the auction window.", 0.4, 0.8, 1)
end
