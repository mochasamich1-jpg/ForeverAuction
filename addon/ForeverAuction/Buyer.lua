-- Forever Auction: buyer.
--
-- Buys the listings of one item, one per click, cheapest first, and never at or
-- above a price limit the calling module sets. Gear has no "buy all" in the game:
-- every piece is its own auction, and the game wants a real click per purchase,
-- so BuyNext must be called straight from a button's OnClick.
--
-- How it knows a purchase went through: your gold went down by the price.
-- Nothing is counted as bought on the game's say-so alone.
--
--   FA.Buyer:Start(itemId, limitEach)   look up the item's listings
--   FA.Buyer:BuyNext()                  buy the cheapest one below the limit
--   FA.Buyer:Stop()
--   FA.Buyer:SetCap(copper or nil)      stop after spending this much (counter restarts)
--   FA.Buyer.session                    nil, or the state described in Start
--
-- Fires BUYER whenever the state changes. What happened is also kept in
-- ForeverAuctionDB.buyLog, so problems can be read back after a /reload.

local ADDON, FA = ...

local AH = C_AuctionHouse
local CONFIRM_TIMEOUT = 4    -- seconds to wait for the gold to leave
local SEARCH_TIMEOUT = 4     -- seconds to wait for listings
local THROTTLE_RETRIES = 20  -- x 0.5s

local Buyer = { spent = 0, cap = nil }
FA.Buyer = Buyer

local function Log(text)
    local log = FA.db and FA.db.buyLog
    if not log then return end
    log[#log + 1] = date("%m-%d %H:%M:%S") .. "  " .. text
    while #log > 60 do table.remove(log, 1) end
end

local function Changed()
    FA:Fire("BUYER")
end

function Buyer:IsSupported()
    return AH and AH.SendSearchQuery and AH.MakeItemKey and AH.GetNumItemSearchResults
        and AH.GetItemSearchResultInfo and AH.PlaceBid and GetMoney and true or false
end

local function KeyId(key)
    return (key.itemID or 0) .. ":" .. (key.itemLevel or 0) .. ":" .. (key.itemSuffix or 0)
end

--- Stop after spending this much (copper), or nil for no limit. Restarts the count.
function Buyer:SetCap(copper)
    self.cap = (copper and copper > 0) and copper or nil
    self.spent = 0
    if self.session then self:Recompute() end
    Changed()
end

--- How much more may be spent before the limit, or nil when there is no limit.
function Buyer:CapLeft()
    if not self.cap then return nil end
    return math.max(0, self.cap - self.spent)
end

-------------------------------------------------------------------------------
-- Reading the listings
-------------------------------------------------------------------------------

--- Works out the next listing to buy from what the game has loaded.
function Buyer:Recompute()
    local s = self.session
    if not s then return end
    local best, below, loaded, partial = nil, 0, 0, nil
    for _, key in ipairs(s.keys) do
        local count = AH.GetNumItemSearchResults(key) or 0
        loaded = loaded + count
        for i = 1, count do
            local r = AH.GetItemSearchResultInfo(key, i)
            if r and r.auctionID and not s.done[r.auctionID] and (r.buyoutAmount or 0) > 0
                and not r.containsOwnerItem and not r.containsAccountItem then
                local quantity = (r.quantity and r.quantity > 0) and r.quantity or 1
                local each = r.buyoutAmount / quantity
                if each < s.limit then
                    below = below + 1
                    if not best or each < best.each then
                        best = { auctionID = r.auctionID, price = r.buyoutAmount, each = each, quantity = quantity }
                    end
                end
            end
        end
        if AH.HasFullItemSearchResults and not AH.HasFullItemSearchResults(key) then
            partial = partial or key
        end
    end
    s.next, s.below, s.loaded = best, below, loaded
    s.loading = false
    -- Nothing left to buy in what's loaded, but the game has more listings: ask for them.
    if not best and partial and AH.RequestMoreItemSearchResults then
        local id = KeyId(partial)
        if not s.asked[id] then
            s.asked[id] = true
            pcall(AH.RequestMoreItemSearchResults, partial)
        end
        s.loading = true
    end
end

local function OnResults(itemKey)
    local s = Buyer.session
    if not s or type(itemKey) ~= "table" or itemKey.itemID ~= s.itemId then return end
    local id = KeyId(itemKey)
    if not s.keyIds[id] then
        s.keyIds[id] = true
        s.keys[#s.keys + 1] = itemKey
    end
    s.asked[id] = nil
    s.searching = false
    Buyer:Recompute()
    if s.loaded > 0 and s.note and s.noteKind == "search" then s.note, s.noteKind = nil, nil end
    Changed()
end

local function SendSearch(s, tries)
    if Buyer.session ~= s then return end
    if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() and tries < THROTTLE_RETRIES then
        FA:After(0.5, function() SendSearch(s, tries + 1) end)
        return
    end
    local order = Enum and Enum.AuctionHouseSortOrder
    local byPrice = order and (order.Buyout or order.Price)
    local sorts = byPrice and { { sortOrder = byPrice, reverseSort = false } } or {}
    local ok, err = pcall(function()
        AH.SendSearchQuery(AH.MakeItemKey(s.itemId), sorts, false)
    end)
    if not ok then Log("search failed: " .. tostring(err)) end

    FA:After(SEARCH_TIMEOUT, function()
        if Buyer.session ~= s or (s.loaded or 0) > 0 then return end
        -- Items with a random "of the ..." ending are listed under their own keys,
        -- which the game hands over when you open the item in its own window.
        s.searching = false
        s.note = "No listings came back. Click the item in the auction window and they will be picked up here."
        s.noteKind = "search"
        Log("no results for item " .. s.itemId .. " after " .. SEARCH_TIMEOUT .. "s")
        FA.Scanner:SearchBrowse(s.itemId)
        Changed()
    end)
end

-------------------------------------------------------------------------------
-- Public
-------------------------------------------------------------------------------

--- Starts buying one item. limitEach: only listings priced below this (copper, per piece).
function Buyer:Start(itemId, limitEach)
    self:Stop(true)
    if not FA.Scanner.atAuctionHouse then
        FA:Print("Open the auction house first.")
        return false
    end
    if not self:IsSupported() then
        FA:Print("This game client doesn't offer what buying needs.")
        return false
    end
    local s = {
        itemId = itemId,
        name = FA:GetItemName(itemId) or ("Item " .. itemId),
        limit = limitEach,
        keys = {}, keyIds = {}, asked = {},
        done = {},          -- auctionID -> true once bought or given up on
        bought = 0, cost = 0, failed = 0,
        below = 0, loaded = 0,
        searching = true,
    }
    self.session = s
    Log(string.format("start item %d (%s), limit %d", itemId, s.name, math.floor(limitEach)))
    SendSearch(s, 0)
    Changed()
    return true
end

function Buyer:Stop(quiet)
    if not self.session then return end
    self.session = nil
    if not quiet then Changed() end
end

local function Resolve(s, wait, success, reason)
    if s.waiting ~= wait then return end
    s.waiting = nil
    s.done[wait.auctionID] = true
    if success then
        s.bought = s.bought + wait.quantity
        s.cost = s.cost + wait.price
        Buyer.spent = Buyer.spent + wait.price
        s.note, s.noteKind = nil, nil
        Log(string.format("bought auction %d for %d", wait.auctionID, wait.price))
    else
        s.failed = s.failed + 1
        s.late = wait   -- if the gold leaves after all, it is still counted (see PLAYER_MONEY)
        s.note = reason or "The game didn't confirm that purchase, so it was skipped (someone may have got there first)."
        s.noteKind = "buy"
        Log(string.format("auction %d not bought: %s", wait.auctionID, s.note))
    end
    if Buyer.session == s then
        Buyer:Recompute()
        Changed()
    end
end

--- true when the gold has gone down by the price of the purchase being waited on.
local function Paid(wait)
    return wait.money - GetMoney() >= wait.price
end

--- Buys the next listing. Call it straight from a click.
function Buyer:BuyNext()
    local s = self.session
    if not s or s.waiting then return end
    local nextUp = s.next
    if not nextUp then return end
    local left = self:CapLeft()
    if left and nextUp.price > left then return end
    local money = GetMoney()
    if money < nextUp.price then
        s.note, s.noteKind = "You don't have enough gold for the next one.", "buy"
        Changed()
        return
    end

    local wait = { auctionID = nextUp.auctionID, price = nextUp.price, quantity = nextUp.quantity, money = money }
    s.waiting = wait
    s.late = nil
    s.note, s.noteKind = nil, nil
    local ok, err = pcall(AH.PlaceBid, wait.auctionID, wait.price)
    if not ok then
        Resolve(s, wait, false, "The game refused the purchase: " .. tostring(err))
        return
    end
    FA:After(CONFIRM_TIMEOUT, function()
        if s.waiting == wait then Resolve(s, wait, Paid(wait)) end
    end)
    Changed()
end

-------------------------------------------------------------------------------
-- Events (all optional: a client without one of them still loads)
-------------------------------------------------------------------------------

FA:OnGameEvent("ITEM_SEARCH_RESULTS_UPDATED", OnResults, true)
FA:OnGameEvent("ITEM_SEARCH_RESULTS_ADDED", OnResults, true)

FA:OnGameEvent("PLAYER_MONEY", function()
    local s = Buyer.session
    local wait = s and s.waiting
    if wait then
        if Paid(wait) then Resolve(s, wait, true) end
    elseif s and s.late and Paid(s.late) then
        -- A purchase that was given up on went through late: count it after all.
        local late = s.late
        s.late = nil
        s.failed = s.failed - 1
        s.bought = s.bought + late.quantity
        s.cost = s.cost + late.price
        Buyer.spent = Buyer.spent + late.price
        s.note, s.noteKind = nil, nil
        Log(string.format("auction %d went through late for %d", late.auctionID, late.price))
        Buyer:Recompute()
        Changed()
    end
end, true)

-- The game's red error text ("You don't have enough money", "That item is no longer
-- available"...). It doesn't say what it's about, so the gold decides, a moment later.
FA:OnGameEvent("UI_ERROR_MESSAGE", function(_, message)
    local s = Buyer.session
    local wait = s and s.waiting
    if not wait then return end
    FA:After(0.5, function()
        if s.waiting ~= wait then return end
        if Paid(wait) then
            Resolve(s, wait, true)
        else
            Resolve(s, wait, false, "Not bought. The game said: " .. tostring(message))
        end
    end)
end, true)

-- Fired when the game stops an addon from doing something only its own buttons may do.
FA:OnGameEvent("ADDON_ACTION_FORBIDDEN", function(addon, what)
    if addon ~= ADDON then return end
    Log("forbidden: " .. tostring(what))
    local s = Buyer.session
    if s and s.waiting then
        Resolve(s, s.waiting, false, "The game blocks addons from doing this (" .. tostring(what) .. "). Buy it in the auction window instead.")
    end
end, true)

FA:On("READY", function()
    FA.db.buyLog = FA.db.buyLog or {}
end)

FA:On("AUCTION_HOUSE", function(open)
    if not open then Buyer:Stop() end
end)
