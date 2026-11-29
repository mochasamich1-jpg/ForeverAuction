-- Smoke test: runs the addon against a fake game client (modern C_AuctionHouse).
-- Run with:  node tools/run_smoke.js   (from the ForeverAuction folder)

local ADDON_DIR = ...
local failures = 0
local function check(cond, label)
    if cond then
        print("  ok    " .. label)
    else
        failures = failures + 1
        print("  FAIL  " .. label)
    end
end

-------------------------------------------------------------------------------
-- Fake client
-------------------------------------------------------------------------------

local timers, clock = {}, 1000000
C_Timer = {
    After = function(s, fn) timers[#timers + 1] = { at = clock + s, fn = fn } end,
    NewTicker = function() end,
}
local function runTimers(limit)
    local n = 0
    while #timers > 0 do
        table.sort(timers, function(a, b) return a.at < b.at end)
        local t = table.remove(timers, 1)
        clock = math.max(clock, t.at)
        t.fn()
        n = n + 1
        assert(n < (limit or 100000), "timers never settle")
    end
end

time = function() return math.floor(clock) end
date = function() return "11-09 20:00:00" end
local chat = {}
DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) chat[#chat + 1] = m end }
SlashCmdList, UISpecialFrames = {}, {}
UIParent = {}
GetBuildInfo = function() return "1.60.1", "99999", "Nov 1 2026", 16001 end

local KNOWN_EVENTS = {
    ADDON_LOADED = true, GET_ITEM_INFO_RECEIVED = true, AUCTION_HOUSE_SHOW = true,
    AUCTION_HOUSE_CLOSED = true, REPLICATE_ITEM_LIST_UPDATE = true, MAIL_INBOX_UPDATE = true,
    UNIT_SPELLCAST_START = true, UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_INTERRUPTED = true,
    LOOT_READY = true, BAG_UPDATE_DELAYED = true,
    -- ITEM_SEARCH_RESULTS_ADDED and ADDON_ACTION_FORBIDDEN are left out on purpose:
    -- the buyer must load without them.
    ITEM_SEARCH_RESULTS_UPDATED = true, PLAYER_MONEY = true, UI_ERROR_MESSAGE = true,
}

local frames = {}
local function newWidget(kind)
    local w = { kind = kind, scripts = {}, events = {}, shown = true, text = "", width = 0 }
    local methods = {
        SetScript = function(self, name, fn) self.scripts[name] = fn end,
        RegisterEvent = function(self, e)
            if not KNOWN_EVENTS[e] then error('Attempt to register unknown event "' .. e .. '"') end
            self.events[e] = true
        end,
        UnregisterEvent = function(self, e) self.events[e] = nil end,
        Show = function(self) local was = self.shown; self.shown = true
            if not was and self.scripts.OnShow then self.scripts.OnShow(self) end end,
        Hide = function(self) self.shown = false end,
        IsShown = function(self) return self.shown end,
        SetText = function(self, t) self.text = t end,
        GetText = function(self) return self.text end,
        SetWidth = function(self, v) self.width = v end,
        GetWidth = function(self) return self.width end,
        GetStringWidth = function() return 60 end,
        GetPoint = function() return "CENTER", UIParent, "CENTER", 0, 0 end,
        SetChecked = function(self, v) self.checked = v end,
        GetChecked = function(self) return self.checked end,
        SetValue = function(self, v) self.value = v
            if self.scripts.OnValueChanged then self.scripts.OnValueChanged(self, v) end end,
        CreateFontString = function() return newWidget("FontString") end,
        CreateTexture = function() return newWidget("Texture") end,
        GetFontString = function() return newWidget("FontString") end,
        SetBackdrop = function() end,
        SetBackdropColor = function() end,
        StartMoving = function() end,
    }
    return setmetatable(w, { __index = function(_, k) return methods[k] or function() end end })
end
CreateFrame = function(kind, name)
    local f = newWidget(kind)
    frames[#frames + 1] = f
    if name then _G[name] = f end
    return f
end
BackdropTemplateMixin = {}
GameTooltip = newWidget("GameTooltip")
local function fire(event, ...)
    for i = 1, #frames do
        local f = frames[i]
        if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, ...) end
    end
end

-- Items: id -> { name, sellPrice }
local items = {
    [1] = { "Linen Cloth", 13 },
    [2] = { "Copper Bar", 10 },
    [3] = { "Worthless Rock", 0 },
    [4] = { "Late Loader", 500 },
    [5] = { "Zhevra Hooves", 1 },
    [6] = { "Alliance Thing", 5 },
    [7] = { "Done Quest Item", 5 },
    [8] = { "Later Quest Item", 5 },
    -- gear: name, sell price, quality, item level, class (2 weapon, 4 armor)
    [20] = { "Green Vest", 1, 2, 22, 4 },
    [21] = { "Green Sword", 1, 2, 22, 2 },
    [22] = { "Blue Vest", 1, 3, 22, 4 },
    [23] = { "White Vest", 1, 1, 22, 4 },
    [24] = { "High Green Vest", 1, 2, 58, 4 },
    [11288] = { "Greater Magic Wand", 1, 2, 23, 2 },
    -- GearQuest upgrades (white, so the disenchant tab ignores them)
    [30] = { "Upgrade Helm", 1, 1, 20, 4 },
    [31] = { "Worse Helm", 1, 1, 20, 4 },
    [32] = { "Wrong Suffix Ring", 1, 1, 20, 4 },
    [34] = { "Right Suffix Ring", 1, 1, 20, 4 },
    [35] = { "Unscored Ring", 1, 1, 20, 4 },
    -- enchanting materials
    [10940] = { "Strange Dust", 0 },
    [10998] = { "Lesser Astral Essence", 0 },
    [10978] = { "Small Glimmering Shard", 0 },
}
local late = 0
local function link(id) return "|cffffffff|Hitem:" .. id .. "|h[" .. items[id][1] .. "]|h|r" end
C_Item = {
    GetItemInfo = function(id)
        local it = items[id]
        if not it then return nil end
        if id == 4 then
            late = late + 1
            if late < 3 then return nil end
        end
        return it[1], link(id), it[3] or 1, it[4] or 1, nil, nil, nil, nil, nil, nil, it[2], it[5] or 7
    end,
    GetItemInfoInstant = function(id)
        local it = items[id]
        if not it then return nil end
        return id, nil, nil, nil, nil, it[5] or 7
    end,
    RequestLoadItemDataByID = function() end,
}

-- Auction house
local ah = {}
local replica = {}
local answers = true
local function A(itemId, count, minBid, buyout, mine)
    ah[#ah + 1] = { itemId = itemId, count = count, minBid = minBid, buyout = buyout, mine = mine }
end
C_AuctionHouse = {
    ReplicateItems = function()
        if not answers then return end
        replica = {}
        for i = 1, #ah do replica[i] = ah[i] end
        fire("REPLICATE_ITEM_LIST_UPDATE")
    end,
    GetNumReplicateItems = function() return #replica end,
    GetReplicateItemInfo = function(index)   -- numbered from 0, names not loaded yet
        local a = replica[index + 1]
        if not a then return nil end
        return nil, nil, a.count, 1, nil, 0, nil, a.minBid, 5, a.buyout, 0,
            nil, nil, a.mine and "Mocha" or nil, nil, 0, a.itemId, false
    end,
    GetReplicateItemLink = function(index)
        local a = replica[index + 1]
        return a and link(a.itemId)
    end,
}
-- Looking up and buying the listings of one item
local money = 100000
GetMoney = function() return money end
local listings = {}      -- itemId -> array of { auctionID, buyoutAmount, quantity, gone, containsOwnerItem }
local visible = {}       -- itemId -> how many the game has handed over so far
local PAGE = 2
local function sortedListings(itemId)
    local list = listings[itemId] or {}
    table.sort(list, function(a, b) return a.buyoutAmount < b.buyoutAmount end)
    return list
end
local function resultsEvent(itemId)
    fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = itemId, itemLevel = 0, itemSuffix = 0 })
end
C_AuctionHouse.MakeItemKey = function(itemId) return { itemID = itemId, itemLevel = 0, itemSuffix = 0 } end
C_AuctionHouse.IsThrottledMessageSystemReady = function() return true end
C_AuctionHouse.SendSearchQuery = function(key)
    if not listings[key.itemID] then return end   -- the server never answers
    visible[key.itemID] = PAGE
    C_Timer.After(0, function() resultsEvent(key.itemID) end)
end
C_AuctionHouse.GetNumItemSearchResults = function(key)
    return math.min(visible[key.itemID] or 0, #(listings[key.itemID] or {}))
end
C_AuctionHouse.GetItemSearchResultInfo = function(key, i)
    if i > (visible[key.itemID] or 0) then return nil end
    return sortedListings(key.itemID)[i]
end
C_AuctionHouse.HasFullItemSearchResults = function(key)
    return (visible[key.itemID] or 0) >= #(listings[key.itemID] or {})
end
C_AuctionHouse.RequestMoreItemSearchResults = function(key)
    visible[key.itemID] = 1000
    C_Timer.After(0, function() resultsEvent(key.itemID) end)
end
local bids = {}
C_AuctionHouse.PlaceBid = function(auctionID, amount)
    bids[#bids + 1] = { auctionID, amount }
    for itemId, list in pairs(listings) do
        for i, l in ipairs(list) do
            if l.auctionID == auctionID then
                if l.gone then
                    fire("UI_ERROR_MESSAGE", 1, "That item is no longer available")
                    return
                end
                assert(amount == l.buyoutAmount, "bid must be the buyout")
                table.remove(list, i)
                money = money - amount
                fire("PLAYER_MONEY")
                resultsEvent(itemId)
                return
            end
        end
    end
end

local searched
AuctionHouseFrameDisplayMode = { Buy = 1 }
AuctionHouseFrame = newWidget("Frame")
AuctionHouseFrame.SearchBar = {
    SearchBox = newWidget("EditBox"),
    StartSearch = function(self) searched = self.SearchBox:GetText() end,
}

-- Bags, spells and loot
local bags = { [0] = { 20, 2, 22 }, [1] = { 21 }, [2] = {}, [3] = {}, [4] = {} }
C_Container = {
    GetContainerNumSlots = function() return 16 end,
    GetContainerItemID = function(bag, slot) return bags[bag] and bags[bag][slot] end,
}
C_Spell = { GetSpellName = function(id) return id == 13262 and "Disenchant" or "Fireball" end }
local lootWindow = {}
GetNumLootItems = function() return #lootWindow end
GetLootSlotLink = function(slot) return lootWindow[slot] and link(lootWindow[slot][1]) end
GetLootSlotInfo = function(slot) return nil, "x", lootWindow[slot][2] end

-- Mailbox
local inbox = {}
GetInboxNumItems = function() return #inbox end
GetInboxInvoiceInfo = function(i)
    local m = inbox[i]
    if not m then return nil end
    return m.kind, "Thing", "Buyer", m.bid, m.bid, 10, m.cut
end

-- Questie
local quests = {
    [100] = { name = "In Log Quest",   questLevel = 12, objectives = { nil, nil, { { 5 } } } },
    [101] = { name = "Ready Quest",    questLevel = 10, objectives = { nil, nil, { { 1 } } } },
    [102] = { name = "Alliance Quest", questLevel = 8,  objectives = { nil, nil, { { 6 } } }, requiredRaces = 77 },
    [103] = { name = "Done Quest",     questLevel = 5,  objectives = { nil, nil, { { 7 } } } },
    [104] = { name = "Later Quest",    questLevel = 40, objectives = {}, requiredSourceItems = { 8 } },
    [105] = { name = "Kill Quest",     questLevel = 3,  objectives = { { { 99 } } } },
}
local QDB = {
    QuestPointers = {},
    QueryQuestSingle = function(id, key) return quests[id] and quests[id][key] end,
    IsDoable = function(id) return id == 101 end,
}
for id in pairs(quests) do QDB.QuestPointers[id] = true end
local QPlayer = {
    HasRequiredRace = function(mask) return mask ~= 77 end,
    HasRequiredClass = function() return true end,
}
QuestieLoader = { ImportModule = function(_, name) return name == "QuestieDB" and QDB or QPlayer end }
Questie = { API = { isReady = true }, db = { char = { complete = { [103] = true } } } }
C_QuestLog = {
    IsOnQuest = function(id) return id == 100 end,
    IsQuestFlaggedCompleted = function() return false end,
}

-- GearQuest Forever (only the functions the Upgrades tab calls)
local gqTop = { Head = { { itemId = 30 } } }
local gqCandidates = {
    Head = {
        { id = "h30", itemId = 30, sourceType = "boss_drop", zone = "Deadmines" },
        { id = "h31", itemId = 31 },
    },
    Finger = {
        { id = "f32", itemId = 32, suffix = "of the Bear" },
        { id = "f34", itemId = 34, suffix = "of the Eagle" },
        { id = "f35", itemId = 35 },
    },
}
local gqGain = { h30 = 12, h31 = -3, f32 = 9, f34 = 4 }
GearQuest = {
    GetEffectiveLevel = function() return 20 end,
    GetSourceLabel = function(_, s) return s == "boss_drop" and "Boss drop" or s end,
    Data = {
        WarmSlotNames = function() return { "Head", "Finger" } end,
        GetCandidatesForSlot = function(_, slot) return gqCandidates[slot] end,
        GetTopUpgradesForSlot = function(_, slot) return gqTop[slot] or {} end,
        GearScoreUpgradeDelta = function(_, e) return gqGain[e.id], e.id ~= "f34" end,
        EntrySuffixMatchesLink = function(_, e) return e.itemId == 34 end,
    },
}

-------------------------------------------------------------------------------
-- Load the addon the way the game does
-------------------------------------------------------------------------------

local ns = {}
for _, file in ipairs({ "Core.lua", "Scanner.lua", "Buyer.lua", "UI.lua", "Modules/Vendor.lua", "Modules/Quest.lua", "Modules/Upgrades.lua", "Modules/Disenchant.lua", "Modules/DisenchantLog.lua" }) do
    local chunk = assert(loadfile(ADDON_DIR .. "/" .. file))
    chunk("ForeverAuction", ns)
end
local FA = ns
fire("ADDON_LOADED", "ForeverAuction")
check(FA.ready and #FA.moduleList == 5, "addon loads with five modules")
check(#ForeverAuctionDB.errors == 0, "no errors while loading")
check(table.concat(FA.missingEvents or {}, " "):find("ITEM_SEARCH_RESULTS_ADDED"),
    "optional game events this client lacks are noted quietly")

print("Unknown game events")
local registered = FA:OnGameEvent("AUCTION_ITEM_LIST_UPDATE", function() end)
check(registered == false and #ForeverAuctionDB.errors == 1, "an event this client lacks is reported, not fatal")
ForeverAuctionDB.errors = {}
FA.db.errors = ForeverAuctionDB.errors
FA.lastError = nil

-------------------------------------------------------------------------------
-- Listings
-------------------------------------------------------------------------------

for _ = 1, 5000 do A(2, 1, 50, 100) end   -- filler, priced above vendor
A(1, 20, 50, 100)                 -- linen: vendors 260, profit 160
A(1, 10, 50, 50)                  -- linen: vendors 130, profit 80   (group profit 240)
A(1, 20, 50, 900)                 -- linen priced above vendor: not part of the deal
A(2, 10, 10, 40)                  -- copper: vendors 100, profit 60
A(4, 1, 100, 200)                 -- vendors 500, profit 300 (price loads late)
A(3, 5, 1, 1)                     -- vendors for nothing
A(1, 20, 1, 1, true)              -- my own auction
A(2, 5, 20, 0)                    -- bid only
A(5, 3, 10, 90)                   -- quest item, 30 each
A(5, 1, 10, 20)                   -- quest item, 20 each
A(6, 1, 10, 20)                   -- other faction's quest
A(7, 1, 10, 20)                   -- finished quest
A(8, 2, 10, 0)                    -- quest for later, bid only
A(10940, 10, 500, 1000)           -- Strange Dust, 100 each
A(10940, 5, 500, 2000)            -- Strange Dust, 400 each (not the cheapest)
A(10998, 2, 100, 800)             -- Lesser Astral Essence, 400 each
A(10978, 1, 100, 1000)            -- Small Glimmering Shard, 1000
A(20, 1, 100, 300)                -- green armor: mats 545, profit 245
A(20, 1, 100, 9000)               -- same item, overpriced
A(21, 1, 100, 700)                -- green weapon: mats 600, not a deal
A(22, 1, 100, 400)                -- blue armor: one shard 1000, profit 600
A(23, 1, 1, 1)                    -- white gear can't be disenchanted
A(24, 1, 1, 1)                    -- its materials aren't for sale, so worth nothing
A(11288, 1, 1, 5)                 -- crafted wand: looks like a bargain but can't be disenchanted
A(30, 1, 100, 800)                -- GearQuest #1 pick, +12
A(30, 1, 100, 500)                -- same, cheaper
A(30, 1, 1, 1, true)              -- my own listing of it
A(31, 1, 100, 100)                -- a downgrade
A(32, 1, 100, 100)                -- the suffix GearQuest doesn't want
A(34, 1, 100, 1200)               -- the suffix it wants, +4 estimated
A(35, 1, 100, 300)                -- no score

print("Before the auction house is open")
FA.Scanner:Start()
check(not FA.Scanner.scanning and FA.Scanner.status:find("Open the auction house"), "Scan says to open the auction house")

print("Scan")
fire("AUCTION_HOUSE_SHOW")
check(_G.ForeverAuctionFrame and _G.ForeverAuctionFrame:IsShown(), "window opens with the auction house")
check(FA.Scanner.status == "Ready. Press Scan.", "status says ready")
check(FA.db.probe and FA.db.probe.auctionApi:find("ReplicateItems"), "client details are saved for diagnosis")
local statuses = {}
FA:On("SCAN_STATUS", function(text) statuses[#statuses + 1] = text end)
FA.Scanner:Start()
check(FA.Scanner.scanning, "scan starts")
runTimers()
check(not FA.Scanner.scanning and #FA.Scanner.auctions == #ah, "scan read all " .. #ah .. " auctions")
local sawProgress = false
for _, text in ipairs(statuses) do if text:find("Reading auctions... %d+ / %d+") then sawProgress = true end end
check(sawProgress, "progress is reported while reading")
check(statuses[#statuses]:find("Scan done: " .. #ah), "status ends with the auction count")

print("Saved prices")
do
    local saved = FA.db.prices
    check(saved and saved.auctions == #ah and type(saved.items) == "table", "price summary is saved with the scan")
    -- expected: per item, cheapest price for one and the total for sale (own auctions and bid-only left out)
    local cheapest, total = {}, {}
    for _, a in ipairs(ah) do
        if a.buyout and a.buyout > 0 and not a.mine then
            local unit = math.ceil(a.buyout / a.count)
            if not cheapest[a.itemId] or unit < cheapest[a.itemId] then cheapest[a.itemId] = unit end
            total[a.itemId] = (total[a.itemId] or 0) + a.count
        end
    end
    local good, items = true, 0
    for itemId, unit in pairs(cheapest) do
        items = items + 1
        local text = saved and saved.items[itemId]
        local first = text and tonumber(text:match("^(%d+):"))
        local sum, last = 0, 0
        for price, qty in (text or ""):gmatch("(%d+):(%d+)") do
            if tonumber(price) <= last then good = false end
            last = tonumber(price)
            sum = sum + tonumber(qty)
        end
        if first ~= unit or sum ~= total[itemId] then good = false end
    end
    check(good and items > 0, "cheapest price and quantity are right for all " .. items .. " items")
    check(saved and saved.itemCount == items, "no items without a buyout are saved")
end

print("Below vendor")
local vendor, quest = FA.modules.vendor, FA.modules.quest
local rows = vendor:GetRows()
check(#rows == 3, "three items below vendor price (got " .. #rows .. ")")
check(rows[1] and rows[1].each == 300 and rows[2].each == 8 and rows[3].each == 6,
    "sorted by profit per piece, highest first: 300, 8, 6")
check(rows[2].profit == 240 and rows[2].cells.cost == FA:FormatMoney(5) and rows[2].cells.vendor == FA:FormatMoney(13),
    "prices are shown per piece, with the total kept alongside")
check(rows[2] and rows[2].group.qty == 30 and rows[2].group.cost == 150 and rows[2].group.lots == 2,
    "auctions of one item are added up, leaving out the overpriced one")
check(rows[1] and rows[1].cells.item:find("Late Loader"), "item names fill in once loaded")
check(vendor.summary and vendor.summary:find("3 items below vendor"), "summary line")
vendor.action.OnClick(vendor, rows[2])
check(searched == "Linen Cloth", "Find searches for the item in the auction window")

print("Quest items")
rows = quest:GetRows()
check(#rows == 2, "two quest items with the default filter (got " .. #rows .. ")")
check(rows[1] and rows[1].entry.itemId == 5 and rows[1].quests[1].status == "log", "quest in your log comes first")
check(rows[1] and rows[1].entry.cheapest == 20 and rows[1].entry.stock == 4, "cheapest price each and stock")
check(rows[2] and rows[2].entry.itemId == 1 and rows[2].quests[1].status == "ready", "available quest second")
FA:SetSetting(quest, "onlyMine", false)
runTimers()
rows = quest:GetRows()
check(#rows == 3 and rows[3].entry.itemId == 8 and rows[3].quests[1].status == "later",
    "turning the filter off adds later quests, not finished or other-faction ones")
FA:SetSetting(quest, "onlyMine", true)
runTimers()

print("Gear upgrades")
local up = FA.modules.upgrades
rows = up:GetRows()
check(#rows == 2, "two upgrades for sale with the default filter (got " .. #rows .. ")")
check(rows[1] and rows[1].group.itemId == 30 and rows[1].group.cheapest == 500 and rows[1].group.qty == 2,
    "biggest upgrade first, cheapest listing, own listing left out")
check(rows[1] and rows[1].cells.pick:find("#1") and rows[1].cells.gain:find("+12", 1, true)
    and rows[1].cells.slot == "Head", "GearQuest pick, gain and slot are shown")
check(rows[1] and rows[1].perPoint and math.abs(rows[1].perPoint - 500 / 12) < 0.01, "cost per score point")
check(rows[2] and rows[2].group.itemId == 34 and rows[2].cells.gain:find("*", 1, true) and rows[2].cells.slot == "Ring",
    "only the wanted suffix counts, estimates are marked")
check(up.summary and up.summary:find("2 more listed"), "summary says how many non-upgrades are hidden")
FA:SetSetting(up, "onlyUpgrades", false)
rows = up:GetRows()
check(#rows == 4 and rows[4].group.itemId == 35 and rows[4].cells.gain:find("?", 1, true),
    "filter off adds the downgrade and the unscored ring, last")
FA:SetSetting(up, "onlyPicks", true)
rows = up:GetRows()
check(#rows == 1 and rows[1].group.itemId == 30, "top-3 filter keeps only GearQuest's picks")
FA:SetSetting(up, "onlyPicks", false)
FA:SetSetting(up, "onlyUpgrades", true)
gqGain.h31 = 20   -- new gear: the helm GearQuest liked less is now the bigger gain
up.footer.button.OnClick(up)
runTimers()
rows = up:GetRows()
check(#rows == 3 and rows[1].group.itemId == 31, "Refresh rechecks the last scan without rescanning")
gqGain.h31 = -3
local savedGQ = GearQuest
GearQuest = nil
up:Match()
check(#up:GetRows() == 0 and up.empty:find("GearQuest Forever"), "says GearQuest is needed when it is missing")
GearQuest = savedGQ
up:Match()
runTimers()
check(#up:GetRows() == 2, "comes back when GearQuest is there")
check(#ForeverAuctionDB.errors == 0, "no errors in the upgrades tab")

print("Disenchant")
local de = FA.modules.disenchant
rows = de:GetRows()
check(de.prices[10940] == 100 and de.prices[10998] == 400 and de.prices[10978] == 1000,
    "material prices are the cheapest listing of each")
check(#rows == 2, "two items worth disenchanting (got " .. #rows .. ")")
check(rows[1] and rows[1].group.itemId == 22 and rows[1].profit == 600, "blue armor: one shard, profit 600")
check(rows[2] and rows[2].group.itemId == 20 and math.abs(rows[2].profit - 245) < 0.001,
    "green armor: 75% of 5 dust + 20% of 1.5 essence + 5% shard = 545, profit 245")
check(rows[2] and rows[2].group.qty == 1, "the overpriced copy isn't counted")
check(rows[1].each == 600 and math.abs(rows[2].each - 245) < 0.001 and rows[1].each > rows[2].each,
    "sorted by profit per piece, highest first")
do
    local function names(list)
        local t = {}
        for _, o in ipairs(list or {}) do t[#t + 1] = o.mat.name .. "@" .. o.chance end
        return table.concat(t, ",")
    end
    check(names(de.Outcomes(2, 2, 24)) == "Strange Dust@0.2,Greater Magic Essence@0.75,Small Glimmering Shard@0.05",
        "green weapon, item level 21-25: Greater Magic Essence, not Astral")
    check(names(de.Outcomes(2, 2, 26)) == "Soul Dust@0.2,Greater Magic Essence@0.75,Large Glimmering Shard@0.05",
        "green weapon, item level 26-30: Greater Magic Essence with Soul Dust")
    check(names(de.Outcomes(2, 2, 31)) == "Soul Dust@0.2,Lesser Mystic Essence@0.75,Small Glowing Shard@0.05",
        "green weapon, item level 31: back to the same essence as armor")
    check(names(de.Outcomes(2, 2, 19)) == "Strange Dust@0.2,Greater Magic Essence@0.75,Small Glimmering Shard@0.05",
        "green weapon, item level 16-20: unchanged")
    check(names(de.Outcomes(2, 4, 26)) == "Soul Dust@0.75,Greater Astral Essence@0.2,Large Glimmering Shard@0.05",
        "green armor, item level 26-30: still Astral")
    check(names(de.Outcomes(3, 4, 18)) == "Strange Dust@0.75,Greater Magic Essence@0.2,Small Glimmering Shard@0.05",
        "blue armor, item level 20 or less: disenchants like a green")
    check(names(de.Outcomes(3, 2, 12)) == "Strange Dust@0.2,Lesser Magic Essence@0.75",
        "blue weapon, item level 15 or less: like a green, no shard")
    check(names(de.Outcomes(3, 4, 21)) == "Small Glimmering Shard@1", "blue gear, item level 21 and up: always a shard")
end
check(FA:GetAuctionCut() == nil and de.summary:find("BEFORE the cut"), "cut is not assumed: profit is labelled as before the cut")

inbox = { { kind = "buyer", bid = 500, cut = 0 }, { kind = "seller", bid = 10000, cut = 500 } }
fire("MAIL_INBOX_UPDATE")
runTimers()
check(FA:GetAuctionCut() == 0.05 and FA.db.ahCut.mails == 1, "cut is measured from a sale mail: 5.0%")
rows = de:GetRows()
check(#rows == 2 and math.abs(rows[1].profit - 550) < 0.001 and math.abs(rows[2].profit - 217.75) < 0.001,
    "profits drop by the measured cut: 550 and 217.75")
check(de.summary:find("5.0%% auction house cut"), "summary names the measured cut")
FA:SetSetting(de, "subtractCut", false)
runTimers()
rows = de:GetRows()
check(#rows == 2 and rows[1].profit == 600, "unticking the box removes the cut")
FA:SetSetting(de, "subtractCut", true)
runTimers()

for _, r in ipairs(rows) do check(r.group.itemId ~= 11288, "crafted wand is left out: " .. r.cells.item:match("%[(.-)%]")) end
de:OnRowRightClick(rows[2])
runTimers()
rows = de:GetRows()
check(#rows == 1 and rows[1].group.itemId == 22 and ForeverAuctionDB.modules.disenchant.hidden[20] == "Green Vest",
    "right-click hides an item and remembers it")
check(de.summary:find("1 hidden by you"), "summary says how many are hidden")
SlashCmdList["FOREVERAUCTION"]("unhide")
runTimers()
check(#de:GetRows() == 2, "/fah unhide brings hidden items back")

items[10940][1] = "Something Else"
de:Recalculate()
runTimers()
check(de.wrongMats and de.wrongMats:find("Strange Dust"), "a material ID that names a different item is flagged, not used")
rows = de:GetRows()
check(#rows == 1 and rows[1].group.itemId == 22, "and gear that depends on it drops out")
items[10940][1] = "Strange Dust"
de:Recalculate()
runTimers()
check(not de.wrongMats and #de:GetRows() == 2, "back to normal once the name matches")

print("Buying")
local buyer = FA.Buyer
local foot = de.footer
FA.UI:Select("disenchant")
rows = de:GetRows()
local vestRow
for _, r in ipairs(rows) do if r.group.itemId == 20 then vestRow = r end end
searched = nil
de:OnRowClick(vestRow)
check(searched == "Green Vest" and not buyer.session and not foot.IsShown(de), "buying is off until its box is ticked")
FA:SetSetting(de, "buying", true)
check(foot.IsShown(de) and de.action.label == "Buy" and not foot.button.IsEnabled(de), "ticking it shows the Buy next bar")

-- Green Vest is worth 517.75 a piece after the cut.
listings[20] = {
    { auctionID = 1, buyoutAmount = 300, quantity = 1 },
    { auctionID = 2, buyoutAmount = 400, quantity = 1, gone = true },   -- someone else gets it first
    { auctionID = 3, buyoutAmount = 500, quantity = 1 },
    { auctionID = 4, buyoutAmount = 9000, quantity = 1 },
    { auctionID = 5, buyoutAmount = 100, quantity = 1, containsOwnerItem = true },
}
de:OnRowClick(vestRow)
check(buyer.session and buyer.session.searching and foot.GetText(de):find("Looking up"), "clicking a row looks up its listings")
runTimers()
local s = buyer.session
check(s.next and s.next.auctionID == 1 and s.next.price == 300, "the cheapest listing that is not yours is next")
check(foot.button.IsEnabled(de) and foot.button.GetLabel(de):find("Buy next %("), "the button shows its price")
buyer:BuyNext()
check(money == 99700 and s.bought == 1 and s.cost == 300 and buyer.spent == 300, "one click buys one, counted once the gold has left")
check(#bids == 1 and bids[1][1] == 1 and bids[1][2] == 300, "exactly one bid, at the buyout")
buyer:BuyNext()                      -- auction 2 is gone
check(s.waiting ~= nil and not foot.button.IsEnabled(de), "the button waits for the game to answer")
runTimers()
check(money == 99700 and s.bought == 1 and s.failed == 1, "a listing someone else got is skipped, not counted")
check(s.next and s.next.auctionID == 3, "more listings are loaded when the first page runs out")
buyer:BuyNext()
runTimers()
check(money == 99200 and s.bought == 2 and s.cost == 800, "the next one is bought")
check(s.next == nil and not foot.button.IsEnabled(de) and foot.GetText(de):find("none left below"),
    "it stops at what the materials are worth (the 90s copy is never bought)")
buyer:BuyNext()
check(#bids == 3, "pressing again does nothing")

local blueRow
for _, r in ipairs(de:GetRows()) do if r.group.itemId == 22 then blueRow = r end end
listings[22] = { { auctionID = 10, buyoutAmount = 400, quantity = 1 } }
foot.input.Set(de, "0.03")           -- 3 silver
de:OnRowClick(blueRow)
runTimers()
s = buyer.session
check(s.next and s.next.price == 400 and not foot.button.IsEnabled(de) and foot.GetText(de):find("Gold limit reached"),
    "the gold limit blocks a purchase that would pass it")
buyer:BuyNext()
check(#bids == 3 and money == 99200, "and nothing is bought")
foot.input.Set(de, "1")
check(de.settings.buyCap == 1 and foot.input.Get(de) == "1" and foot.button.IsEnabled(de), "raising the limit carries on")
money = 100
buyer:BuyNext()
check(#bids == 3 and foot.GetText(de):find("enough gold"), "not enough gold is said, not tried")
money = 99200

listings[21] = nil                   -- an item whose direct lookup gets no answer
searched = nil
buyer:Start(21, 600)
runTimers()
check(searched == "Green Sword" and buyer.session.note:find("Click the item"), "no listings back: asks you to open the item in the auction window")
listings[21] = { { auctionID = 20, buyoutAmount = 550, quantity = 1 } }
visible[21] = PAGE
fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 21, itemLevel = 22, itemSuffix = 7 })
check(buyer.session.next and buyer.session.next.auctionID == 20 and buyer.session.note == nil,
    "listings the game shows for that item are picked up")
FA:SetSetting(de, "buying", false)
check(buyer.session == nil and de.action.label == "Find", "unticking the box stops buying")
check(#ForeverAuctionDB.errors == 0 and #FA.db.buyLog > 0, "no errors, and purchases are logged")

print("Disenchant log")
local log = FA.modules.delog
local function disenchant(bag, slot, loot)
    fire("UNIT_SPELLCAST_START", "player", "cast", 13262)
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 13262)
    lootWindow = loot
    fire("LOOT_READY")
    fire("BAG_UPDATE_DELAYED")          -- materials arrive first: gear is still there
    bags[bag][slot] = nil
    fire("BAG_UPDATE_DELAYED")          -- now the item is gone
    runTimers()
end
-- A different spell followed by loot must not be recorded.
fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 133)
lootWindow = { { 10940, 3 } }
fire("LOOT_READY")
runTimers()
check(#FA.db.disenchants == 0, "loot from other spells is ignored")

disenchant(0, 1, { { 10940, 5 } })      -- green vest, item level 22 -> 5 Strange Dust
local rec = FA.db.disenchants[1]
check(#FA.db.disenchants == 1 and rec.itemId == 20 and rec.quality == 2 and rec.itemLevel == 22 and rec.classId == 4,
    "a disenchant is recorded with the right item, quality and item level")
check(rec.loot[10940] == 5, "and with the materials it gave")
disenchant(0, 3, { { 10978, 1 } })      -- blue vest -> Small Glimmering Shard
disenchant(1, 1, { { 10998, 2 }, { 2, 1 } })   -- green sword -> essence plus something unexpected
check(#FA.db.disenchants == 3, "three disenchants recorded")
FA.UI:Select("delog")
rows = log:GetRows()
check(rows[1] and rows[1].cells.kind == "Green armor, iLvl 21-25" and rows[1].cells.count == "1"
    and rows[1].cells.mat == "Strange Dust" and rows[1].cells.seen == "100% (1)"
    and rows[1].cells.table == "75%" and rows[1].cells.seenQty == "5" and rows[1].cells.tableQty == "5",
    "log compares what you got with the table")
local sawOdd, sawBlue = false, false
for _, r in ipairs(rows) do
    if r.cells.mat:find("Copper Bar") and r.cells.mat:find("not in table") then sawOdd = true end
    if r.cells.kind == "Blue gear, iLvl 21-25" and r.cells.table == "100%" then sawBlue = true end
end
check(sawOdd, "a material the table doesn't mention is pointed out")
check(sawBlue, "blue gear gets its own line")
check(log.summary and log.summary:find("3 disenchants recorded"), "summary counts the records")

print("Window")
FA.UI:Select("vendor")
FA.UI:Select("quest")
FA.UI:Select("upgrades")
FA.UI:Select("delog")
FA.UI:Select("disenchant")
for _, f in ipairs(frames) do
    if f.kind == "Button" and rawget(f, "row") and f.scripts.OnEnter then f.scripts.OnEnter(f) end
end
FA.UI:Select("vendor")
for _, f in ipairs(frames) do
    if f.kind == "Button" and rawget(f, "row") and f.scripts.OnEnter then f.scripts.OnEnter(f) end
end
check(#ForeverAuctionDB.errors == 0, "tabs and tooltips draw without errors")

print("Cooldown")
FA.Scanner:Start()
check(not FA.Scanner.scanning and FA.Scanner.status:find("Ready in 1[0-5]:"), "second scan is refused with a countdown")
clock = clock + 16 * 60
check(FA.Scanner:CooldownLeft() == 0, "cooldown ends after 15 minutes")

print("No answer from the server")
answers = false
FA.Scanner:Start()
check(FA.Scanner.scanning, "scan starts")
runTimers()
check(not FA.Scanner.scanning and FA.Scanner.status:find("No answer"), "gives up with a message after 2 minutes")
check(FA.Scanner:CooldownLeft() == 0, "a scan that got no answer doesn't start the cooldown")
answers = true

print("Late answer")
local completedLate = false
FA:On("SCAN_COMPLETE", function() completedLate = true end)
replica = {}
for i = 1, #ah do replica[i] = ah[i] end
fire("REPLICATE_ITEM_LIST_UPDATE")
runTimers()
check(completedLate and #FA.Scanner.auctions == #ah, "a list that arrives after giving up is still read")
completedLate = false
fire("REPLICATE_ITEM_LIST_UPDATE")
runTimers()
check(not completedLate, "but only once")
clock = clock + 16 * 60

print("Errors are visible")
FA:On("SCAN_COMPLETE", function() error("boom") end)
FA.Scanner:Start()
runTimers()
check(#ForeverAuctionDB.errors == 1 and ForeverAuctionDB.errors[1]:find("boom"), "a broken feature is recorded")
local printed = false
for _, m in ipairs(chat) do if m:find("error:") and m:find("boom") then printed = true end end
check(printed, "and shown in chat")
check(#vendor:GetRows() == 3, "other features keep working")

print("Closing")
clock = clock + 16 * 60
answers = false
FA.Scanner:Start()
fire("AUCTION_HOUSE_CLOSED")
check(not FA.Scanner.scanning, "closing the auction house stops a scan")
runTimers()

print(failures == 0 and "\nALL PASSED" or ("\n" .. failures .. " FAILED"))
return failures
