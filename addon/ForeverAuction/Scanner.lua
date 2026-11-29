-- Forever Auction: scanner.
--
-- Forever uses the modern auction house (C_AuctionHouse). The scan asks the
-- server for a copy of every auction ("replicate"), which the game allows once
-- every 15 minutes, then reads it a slice per frame.
--
-- Fires:
--   SCAN_START()
--   SCAN_STATUS(text, fraction)   progress for the window (fraction 0..1 or nil)
--   SCAN_COMPLETE(auctions)       array of { index, itemId, count, buyout, minBid, mine }
--                                 buyout and minBid are for the whole stack, in copper

local _, FA = ...

local Scanner = {
    auctions = {},
    scanning = false,
    atAuctionHouse = false,
}
FA.Scanner = Scanner

local COOLDOWN = 15 * 60
local READ_PER_TICK = 2000
-- A busy server can take a while to send the full list. After STILL_WAITING
-- the window says so; after ANSWER_TIMEOUT the scan gives up, but a list that
-- still arrives while the auction house is open is read anyway.
local STILL_WAITING = 30
local ANSWER_TIMEOUT = 120

local AH = C_AuctionHouse

local function Status(text, fraction)
    Scanner.status = text
    Scanner.fraction = fraction
    FA:Fire("SCAN_STATUS", text, fraction)
end

local function FormatTime(seconds)
    seconds = math.max(0, math.floor(seconds))
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

--- Seconds until the game will allow another full scan (0 when ready).
function Scanner:CooldownLeft()
    local last = FA.db and FA.db.lastFullScan
    if not last then return 0 end
    local left = COOLDOWN - (time() - last)
    if left < 0 or left > COOLDOWN then return 0 end
    return left
end

function Scanner:IsSupported()
    return AH and AH.ReplicateItems and AH.GetNumReplicateItems and AH.GetReplicateItemInfo and true or false
end

-------------------------------------------------------------------------------
-- Reading
-------------------------------------------------------------------------------

-- Saves a price summary of the scan (ForeverAuctionDB.prices) so it can be read
-- outside the game after a /reload or logout. Per item: the cheapest buyout
-- prices per single item and how many are for sale at each, as
-- "price:quantity;price:quantity;..." in copper, cheapest first.
local MAX_PRICE_TIERS = 40

local function SavePrices(auctions)
    local byItem = {}
    local used = 0
    for i = 1, #auctions do
        local a = auctions[i]
        if a.buyout > 0 and not a.mine then
            local unit = math.ceil(a.buyout / a.count)
            local tiers = byItem[a.itemId]
            if not tiers then
                tiers = {}
                byItem[a.itemId] = tiers
            end
            tiers[unit] = (tiers[unit] or 0) + a.count
            used = used + 1
        end
    end
    local items, itemCount = {}, 0
    for itemId, tiers in pairs(byItem) do
        local units = {}
        for unit in pairs(tiers) do units[#units + 1] = unit end
        table.sort(units)
        local parts = {}
        for j = 1, math.min(#units, MAX_PRICE_TIERS) do
            parts[j] = units[j] .. ":" .. tiers[units[j]]
        end
        items[itemId] = table.concat(parts, ";")
        itemCount = itemCount + 1
    end
    FA.db.prices = {
        time = time(),
        date = date("%Y-%m-%d %H:%M"),
        auctions = #auctions,
        withBuyout = used,
        itemCount = itemCount,
        items = items,
    }
end

local function Finish()
    Scanner.scanning = false
    Scanner.job = nil
    Scanner.lastScan = time()
    local count = #Scanner.auctions
    local ok, err = pcall(SavePrices, Scanner.auctions)
    if not ok then FA:ReportError("saving prices: " .. tostring(err)) end
    Status(string.format("Scan done: %d auctions read.", count), nil)
    FA:Print(string.format("Scan done: %d auctions read.", count))
    FA:Fire("SCAN_COMPLETE", Scanner.auctions)
end

local function Abort(reason)
    if not Scanner.scanning then return end
    Scanner.scanning = false
    if Scanner.job then Scanner.job.cancelled = true end
    Scanner.job = nil
    Status(reason, nil)
    FA:Print(reason)
    FA:Fire("SCAN_ABORTED")
end

local function ReadEverything()
    local total = AH.GetNumReplicateItems()
    local auctions = {}
    Scanner.auctions = auctions
    if total == 0 then
        Finish()
        return
    end
    Scanner.job = FA:RunChunked(total, READ_PER_TICK, function(i)
        -- The game's list is numbered from 0.
        local index = i - 1
        local _, _, count, _, _, _, _, minBid, _, buyout, _, _, _, owner, _, _, itemId =
            AH.GetReplicateItemInfo(index)
        if itemId and itemId > 0 then
            auctions[#auctions + 1] = {
                index = index,
                itemId = itemId,
                count = (count and count > 0) and count or 1,
                buyout = buyout or 0,
                minBid = minBid or 0,
                mine = owner ~= nil,   -- the game only names the seller on your own auctions
            }
        end
        if i % READ_PER_TICK == 0 then
            Status(string.format("Reading auctions... %d / %d", i, total), i / total)
        end
    end, Finish)
end

-------------------------------------------------------------------------------
-- Public
-------------------------------------------------------------------------------

function Scanner:Start()
    if self.scanning then return end
    if not self.atAuctionHouse then
        Status("Open the auction house first, then press Scan.")
        FA:Print("Open the auction house first, then press Scan.")
        return
    end
    if not self:IsSupported() then
        Status("This game client doesn't have the full-scan feature this addon needs.")
        return
    end
    local left = self:CooldownLeft()
    if left > 0 then
        Status(string.format("The game allows one full scan every 15 minutes. Ready in %s.", FormatTime(left)))
        return
    end

    self.scanning = true
    self.gotAnswer = false
    self.lateScanId = nil
    self.auctions = {}
    self.scanId = (self.scanId or 0) + 1
    local scanId = self.scanId
    FA:Fire("SCAN_START")
    Status("Asked the auction house for every auction. Waiting for the answer...", 0)
    FA:Print("Scan started.")
    AH.ReplicateItems()

    FA:After(STILL_WAITING, function()
        if Scanner.scanning and Scanner.scanId == scanId and not Scanner.gotAnswer then
            Status("Still waiting for the auction house (a busy server can take a minute or two)...", 0)
        end
    end)
    FA:After(ANSWER_TIMEOUT, function()
        if Scanner.scanning and Scanner.scanId == scanId and not Scanner.gotAnswer then
            Abort("No answer from the auction house after 2 minutes. If the list still arrives while the auction house is open, it will be read. Otherwise the server may be refusing full scans for now: try again in 15 minutes.")
            Scanner.lateScanId = scanId
        end
    end)
end

function Scanner:Stop()
    Abort("Scan stopped.")
end

--- Item link for an auction from the last scan (carries random enchants and so on).
function Scanner:GetLink(auction)
    if auction.link then return auction.link end
    if AH and AH.GetReplicateItemLink and self.lastScan and not self.scanning then
        local ok, link = pcall(AH.GetReplicateItemLink, auction.index)
        if ok and link then
            auction.link = link
            return link
        end
    end
    return FA:GetItemLink(auction.itemId)
end

--- Shows an item in the game's own auction window so it can be bought there.
function Scanner:SearchBrowse(itemId)
    if not self.atAuctionHouse then
        FA:Print("Open the auction house first.")
        return
    end
    local name = FA:GetItemName(itemId)
    if not name then
        FA:Print("That item's name hasn't loaded yet. Try again in a second.")
        return
    end
    local frame = AuctionHouseFrame
    local bar = frame and frame.SearchBar
    local box = bar and bar.SearchBox
    if not (box and bar.StartSearch) then
        FA:Print("Search for \"" .. name .. "\" in the auction window.")
        return
    end
    if frame.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
        FA.SafeCall(frame.SetDisplayMode, frame, AuctionHouseFrameDisplayMode.Buy)
    end
    box:SetText(name)
    FA.SafeCall(bar.StartSearch, bar)
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

FA:OnGameEvent("AUCTION_HOUSE_SHOW", function()
    Scanner.atAuctionHouse = true
    if not Scanner.scanning then
        local left = Scanner:CooldownLeft()
        if not Scanner:IsSupported() then
            Status("This game client doesn't have the full-scan feature this addon needs.")
        elseif left > 0 then
            Status(string.format("Next full scan allowed in %s.", FormatTime(left)))
        elseif Scanner.lastScan then
            Status(string.format("Last scan: %d auctions. Press Scan to refresh.", #Scanner.auctions))
        else
            Status("Ready. Press Scan.")
        end
    end
    FA:Fire("AUCTION_HOUSE", true)
end)

FA:OnGameEvent("AUCTION_HOUSE_CLOSED", function()
    Scanner.atAuctionHouse = false
    Scanner.lateScanId = nil
    Abort("Scan stopped because the auction house closed.")
    FA:Fire("AUCTION_HOUSE", false)
end)

FA:OnGameEvent("REPLICATE_ITEM_LIST_UPDATE", function()
    if not Scanner.scanning and Scanner.lateScanId and Scanner.atAuctionHouse then
        -- The answer to a scan that had already given up: read it after all.
        Scanner.lateScanId = nil
        Scanner.scanning = true
        Scanner.gotAnswer = false
        Scanner.auctions = {}
        FA:Fire("SCAN_START")
        FA:Print("The auction house answered late; reading the list now.")
    end
    if not Scanner.scanning or Scanner.gotAnswer then return end
    Scanner.gotAnswer = true
    FA.db.lastFullScan = time()
    Status("Got the list. Reading auctions...", 0)
    ReadEverything()
end)
