-- Forever Auction module: gear upgrades for sale.
-- The upgrade lists come from GearQuest Forever (global `GearQuest`), so this tab
-- needs that addon. For every slot it asks GearQuest which items it suggests at
-- your current level, class and spec, then shows the ones listed on the auction
-- house with the cheapest buyout and how much GearQuest says each one improves
-- on what you are wearing.
--
-- GearQuest functions used (version 1.1.5), all called through pcall:
--   GearQuest.Data:WarmSlotNames()                    slots unlocked at your level
--   GearQuest.Data:GetCandidatesForSlot(slot)         every item it lists for the slot now
--   GearQuest.Data:GetTopUpgradesForSlot(slot)        its top three picks for the slot
--   GearQuest.Data:GearScoreUpgradeDelta(entry, slot) score gain over what you wear
--   GearQuest.Data:EntrySuffixMatchesLink(entry, link) "of the Bear" is not "of the Eagle"

local _, FA = ...

local PER_TICK = 4000

local SLOT_LABEL = {
    Head = "Head", Neck = "Neck", Shoulder = "Shoulder", Back = "Back", Chest = "Chest",
    Wrist = "Wrist", Hands = "Hands", Waist = "Waist", Legs = "Legs", Feet = "Feet",
    Finger = "Ring", Trinket = "Trinket", MainHand = "Main hand", SecondaryHand = "Off hand",
    Ranged = "Ranged",
}

local function SourceLabel(sourceType)
    local gq = _G.GearQuest
    if gq and gq.GetSourceLabel then
        local ok, label = pcall(gq.GetSourceLabel, gq, sourceType)
        if ok and type(label) == "string" and label ~= "" then return label end
    end
    return tostring(sourceType)
end

local Upgrades = FA:RegisterModule({
    key = "upgrades",
    title = "Gear Upgrades",
    order = 25,
    columns = {
        { key = "slot",    title = "Slot",        width = 70 },
        { key = "item",    title = "Item",        width = 200 },
        { key = "pick",    title = "GQ pick",     width = 55, align = "CENTER" },
        { key = "gain",    title = "Upgrade",     width = 60, align = "RIGHT" },
        { key = "req",     title = "Req",         width = 35, align = "CENTER" },
        { key = "price",   title = "Cheapest",    width = 95, align = "RIGHT" },
        { key = "perPt",   title = "Per point",   width = 85, align = "RIGHT" },
        { key = "stock",   title = "For sale",    width = 50, align = "RIGHT" },
    },
    controls = {
        { key = "onlyUpgrades", label = "Only upgrades", default = true,
          tooltip = "On: only items GearQuest scores higher than what you wear.\nOff: every item GearQuest lists for your level that is on the auction house." },
        { key = "onlyPicks", label = "Only GearQuest's top 3", default = false,
          tooltip = "On: only the three items GearQuest recommends for each slot (the ones on the right-click slot list)." },
    },
    action = { label = "Find" },
    empty = "No scan yet. Press Scan.",
})

-------------------------------------------------------------------------------
-- GearQuest access (everything guarded: it may be missing, loading, or change)
-------------------------------------------------------------------------------

local function GQData()
    local gq = _G.GearQuest
    local data = gq and gq.Data
    if not (data and data.GetCandidatesForSlot and data.WarmSlotNames) then return nil end
    return data
end

local function Call(data, method, ...)
    local fn = data[method]
    if not fn then return nil end
    local ok, a, b = pcall(fn, data, ...)
    if ok then return a, b end
    return nil
end

--- What GearQuest suggests right now: itemId -> list of { entry, slot, pick, gain, measured }.
--- Returns nil, reason when GearQuest can't be asked.
local function CollectWanted()
    local data = GQData()
    if not data then return nil, "missing" end
    local slots = Call(data, "WarmSlotNames")
    if type(slots) ~= "table" or #slots == 0 then return nil, "loading" end

    local wanted, count = {}, 0
    for _, slot in ipairs(slots) do
        local picks = {}
        local top = Call(data, "GetTopUpgradesForSlot", slot)
        if type(top) == "table" then
            for rank, entry in ipairs(top) do
                if entry.itemId then
                    picks[tostring(entry.itemId) .. ":" .. tostring(entry.suffix or "")] = rank
                end
            end
        end
        local candidates = Call(data, "GetCandidatesForSlot", slot)
        if type(candidates) == "table" then
            for _, entry in ipairs(candidates) do
                local itemId = entry.itemId
                if itemId then
                    local gain, measured = Call(data, "GearScoreUpgradeDelta", entry, slot)
                    local list = wanted[itemId]
                    if not list then
                        list = {}
                        wanted[itemId] = list
                        count = count + 1
                    end
                    list[#list + 1] = {
                        entry = entry,
                        slot = slot,
                        pick = picks[tostring(itemId) .. ":" .. tostring(entry.suffix or "")],
                        gain = type(gain) == "number" and gain or nil,
                        measured = measured and true or false,
                    }
                end
            end
        end
    end
    if count == 0 then return nil, "empty" end
    return wanted
end

local function SuffixMatches(want, link)
    local entry = want.entry
    if not entry.suffix or entry.suffix == "" then return true end
    if not link then return false end
    local data = GQData()
    if not data or not data.EntrySuffixMatchesLink then return true end
    local ok, match = pcall(data.EntrySuffixMatchesLink, data, entry, link)
    return ok and match and true or false
end

local function RequiredLevel(itemId)
    local GetInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not GetInfo then return nil end
    local name, _, _, _, req = GetInfo(itemId)
    if not name then return nil end
    return req or 0
end

-------------------------------------------------------------------------------
-- Building the rows
-------------------------------------------------------------------------------

local function PlayerLevel()
    local gq = _G.GearQuest
    if gq and gq.GetEffectiveLevel then
        local ok, level = pcall(gq.GetEffectiveLevel, gq)
        if ok and type(level) == "number" then return level end
    end
    return UnitLevel and UnitLevel("player") or 1
end

--- Matches the scan against what GearQuest wants. Runs on the scan, and again
--- when your gear or level changes (the scan is kept, the upgrade list is not).
function Upgrades:Match()
    if self.job then self.job.cancelled = true end
    self.job = nil
    self.groups = {}
    local auctions = self.auctions
    if not auctions then self:Publish() return end

    local wanted, reason = CollectWanted()
    self.reason = reason
    if not wanted then self:Publish() return end
    self.wanted = wanted

    self.job = FA:RunChunked(#auctions, PER_TICK, function(i)
        local auction = auctions[i]
        if auction.mine or auction.buyout <= 0 then return end
        local list = wanted[auction.itemId]
        if not list then return end
        local each = auction.buyout / math.max(1, auction.count)
        local link = FA.Scanner:GetLink(auction)
        for _, want in ipairs(list) do
            if SuffixMatches(want, link) then
                local key = want.entry.id or (tostring(auction.itemId) .. ":" .. want.slot)
                local group = self.groups[key]
                if not group then
                    group = { want = want, itemId = auction.itemId, qty = 0, lots = 0 }
                    self.groups[key] = group
                end
                group.qty = group.qty + auction.count
                group.lots = group.lots + 1
                if not group.cheapest or each < group.cheapest then
                    group.cheapest = each
                    group.sample = auction
                end
                if not group.dearest or each > group.dearest then group.dearest = each end
            end
        end
    end, function()
        self.job = nil
        self:Publish()
    end)
    self:Publish()
end

function Upgrades:Publish()
    local rows = {}
    local onlyUpgrades = self.settings and self.settings.onlyUpgrades
    local onlyPicks = self.settings and self.settings.onlyPicks
    local level = PlayerLevel()
    local hiddenNotUpgrade = 0

    for _, group in pairs(self.groups or {}) do
        local want = group.want
        local isUpgrade = want.gain ~= nil and want.gain > 0
        local keep = true
        if onlyPicks and not want.pick then keep = false end
        if onlyUpgrades and not isUpgrade then
            keep = false
            hiddenNotUpgrade = hiddenNotUpgrade + 1
        end
        if keep then
            local link = group.sample and FA.Scanner:GetLink(group.sample)
            local req = RequiredLevel(group.itemId)
            local gainText
            if want.gain == nil then
                gainText = "|cff999999?|r"
            elseif want.gain > 0 then
                gainText = string.format("|cff40ff40+%d|r", want.gain)
            elseif want.gain == 0 then
                gainText = "|cff9999990|r"
            else
                gainText = string.format("|cffff4040%d|r", want.gain)
            end
            if want.gain and not want.measured then gainText = gainText .. "*" end
            local reqText = req and tostring(req) or "?"
            if req and req > level then reqText = "|cffff4040" .. req .. "|r" end
            rows[#rows + 1] = {
                group = group,
                link = link,
                gain = want.gain or -math.huge,
                perPoint = isUpgrade and group.cheapest / want.gain or nil,
                name = FA:GetItemName(group.itemId) or "",
                cells = {
                    slot = SLOT_LABEL[want.slot] or want.slot,
                    item = link or FA:GetItemName(group.itemId) or ("Item " .. group.itemId .. " (loading)"),
                    pick = want.pick and ("|cffffd100#" .. want.pick .. "|r") or "",
                    gain = gainText,
                    req = reqText,
                    price = FA:FormatMoney(group.cheapest),
                    perPt = isUpgrade and FA:FormatMoney(group.cheapest / want.gain) or "",
                    stock = tostring(group.qty),
                },
            }
        end
    end
    -- Biggest upgrade first; for equal upgrades, the cheaper one.
    table.sort(rows, function(a, b)
        if a.gain ~= b.gain then return a.gain > b.gain end
        if a.group.cheapest ~= b.group.cheapest then return a.group.cheapest < b.group.cheapest end
        if a.name ~= b.name then return a.name < b.name end
        return a.group.itemId < b.group.itemId
    end)
    self.rows = rows

    if self.reason == "missing" then
        self.empty = "Needs GearQuest Forever (and its folder for your class) installed and enabled."
        self.summary = nil
    elseif not self.auctions then
        self.empty = "No scan yet. Press Scan."
        self.summary = nil
    elseif self.reason == "loading" or self.reason == "empty" then
        self.empty = "GearQuest has no upgrade list yet. Open its log once (minimap button), then press Refresh here."
        self.summary = nil
    elseif self.job then
        self.empty = "Matching the scan against GearQuest's lists..."
        self.summary = nil
    elseif #rows > 0 then
        local extra = ""
        if hiddenNotUpgrade > 0 then
            extra = string.format(" (%d more listed that aren't upgrades)", hiddenNotUpgrade)
        end
        self.summary = string.format("%d GearQuest items for sale%s. * = upgrade estimated, your worn item has no GearQuest score.",
            #rows, extra)
    else
        self.empty = hiddenNotUpgrade > 0
            and string.format("%d GearQuest items are for sale, but none beat what you wear. Untick \"Only upgrades\" to see them.", hiddenNotUpgrade)
            or "None of the gear GearQuest suggests for your level is on the auction house right now."
        self.summary = nil
    end
    FA:Fire("ROWS_CHANGED", self.key)
end

-------------------------------------------------------------------------------
-- Module hooks
-------------------------------------------------------------------------------

function Upgrades:OnInit()
    self.groups = {}
    self.rows = {}
    if not GQData() then self.reason = "missing" end
    FA:On("SCAN_START", function()
        if self.job then self.job.cancelled = true end
        self.job = nil
        self.auctions = nil
        self.groups = {}
        self.rows = {}
        self.empty = "Scanning..."
        self.summary = nil
        FA:Fire("ROWS_CHANGED", self.key)
    end)
    FA:On("ITEM_INFO", function()
        if self.auctions and not self.job then self:Publish() end
    end)
    -- New gear or a new level changes what counts as an upgrade.
    local refreshQueued = false
    local function Refresh()
        if not self.auctions or refreshQueued then return end
        refreshQueued = true
        FA:After(1, function()
            refreshQueued = false
            if self.auctions then self:Match() end
        end)
    end
    FA:OnGameEvent("PLAYER_EQUIPMENT_CHANGED", Refresh, true)
    FA:OnGameEvent("PLAYER_LEVEL_UP", Refresh, true)
    FA:On("SLASH_COMMAND", function(msg)
        if msg == "upgrades" then
            if self.auctions then
                self:Match()
                FA:Print("Gear upgrades rechecked against the last scan.")
            else
                FA:Print("Scan the auction house first.")
            end
        end
    end)
end

function Upgrades:OnScanComplete(auctions)
    self.auctions = auctions
    self:Match()
end

function Upgrades:OnSettingChanged()
    if self.auctions and not self.job then self:Publish() end
end

function Upgrades:GetRows()
    return self.rows
end

function Upgrades:OnRowClick(row)
    FA.Scanner:SearchBrowse(row.group.itemId)
end

Upgrades.action.OnClick = function(self, row)
    FA.Scanner:SearchBrowse(row.group.itemId)
end

Upgrades.footer = {
    IsShown = function(self) return self.auctions ~= nil end,
    GetText = function(self)
        return "Changed gear or spec in GearQuest? Refresh rechecks the last scan."
    end,
    button = {
        GetLabel = function() return "Refresh" end,
        IsEnabled = function(self) return self.auctions ~= nil and not self.job end,
        OnClick = function(self) self:Match() end,
    },
}

function Upgrades:OnRowTooltip(row, tooltip)
    local group, want = row.group, row.group.want
    local entry = want.entry
    tooltip:AddLine(" ")
    if want.gain then
        tooltip:AddDoubleLine("GearQuest score vs. what you wear",
            (want.gain > 0 and "+" or "") .. want.gain .. (want.measured and "" or " (estimate)"), 1, 0.82, 0)
    else
        tooltip:AddLine("GearQuest has no score for this item.", 1, 0.82, 0)
    end
    if want.pick then
        tooltip:AddLine(string.format("GearQuest's #%d pick for %s.", want.pick, SLOT_LABEL[want.slot] or want.slot), 1, 0.82, 0)
    end
    if group.cheapest == group.dearest then
        tooltip:AddDoubleLine("Listed for", FA:FormatMoney(group.cheapest), 1, 0.82, 0)
    else
        tooltip:AddDoubleLine("Listed for", FA:FormatMoney(group.cheapest) .. " to " .. FA:FormatMoney(group.dearest), 1, 0.82, 0)
    end
    if row.perPoint then
        tooltip:AddDoubleLine("Cost per score point", FA:FormatMoney(row.perPoint), 1, 0.82, 0)
    end
    local source = entry.sourceType and SourceLabel(entry.sourceType)
    if source then
        local where = type(entry.zone) == "string" and (" (" .. entry.zone .. ")") or ""
        tooltip:AddLine("Other way to get it: " .. source .. where, 0.8, 0.8, 0.8, true)
    end
    if entry.suffix and entry.suffix ~= "" then
        tooltip:AddLine("Only the \"" .. tostring(entry.suffix) .. "\" version is counted.", 0.8, 0.8, 0.8, true)
    end
    tooltip:AddLine("Click to show this item in the auction window.", 0.4, 0.8, 1)
end
