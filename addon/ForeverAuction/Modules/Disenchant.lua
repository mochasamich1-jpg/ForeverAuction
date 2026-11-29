-- Forever Auction module: gear that is cheaper to buy than the materials it
-- disenchants into are worth. One row per item, sorted by the profit on one piece (bought at the cheapest listing), biggest first.
--
-- Where the numbers come from:
--   * Material prices: the cheapest listing of each material in your own scan.
--   * What an item disenchants into: the table below, taken from the
--     WoW-Professions "WoW Forever Disenchanting Guide" (read 2026-11-09), then
--     corrected on 2026-11-23 against real results: 320 of your own recorded
--     disenchants, the Icy Veins WoW Forever database (which lists, for every
--     material, the items players' addons saw it come from; 4,550 items), and
--     bug report 351 on ClassicWoWCommunity/forever-bugs. Two things differ from
--     the guide, see WEAPON_ESSENCE_LAG and BLUE_AS_GREEN_MAX below.
--     The chances are the guide's; your armor results agree with them
--     (74% dust, 21% essence, 5% shard over 292 disenchants).
--   * Material item IDs: checked against Questie's Forever item database, and
--     checked again in game by name every scan (see CheckMaterials).
--   * Auction house cut: measured from your own sale mail (FA:GetAuctionCut),
--     never assumed.

local _, FA = ...

local PER_TICK = 4000
local MAX_RETRIES = 15

-------------------------------------------------------------------------------
-- Materials
-------------------------------------------------------------------------------

local MATS = {
    StrangeDust = { 10940, "Strange Dust" },
    SoulDust = { 11083, "Soul Dust" },
    VisionDust = { 11137, "Vision Dust" },
    DreamDust = { 11176, "Dream Dust" },
    IllusionDust = { 16204, "Illusion Dust" },
    LesserMagic = { 10938, "Lesser Magic Essence" },
    GreaterMagic = { 10939, "Greater Magic Essence" },
    LesserAstral = { 10998, "Lesser Astral Essence" },
    GreaterAstral = { 11082, "Greater Astral Essence" },
    LesserMystic = { 11134, "Lesser Mystic Essence" },
    GreaterMystic = { 11135, "Greater Mystic Essence" },
    LesserNether = { 11174, "Lesser Nether Essence" },
    GreaterNether = { 11175, "Greater Nether Essence" },
    LesserEternal = { 16202, "Lesser Eternal Essence" },
    GreaterEternal = { 16203, "Greater Eternal Essence" },
    SmallGlimmering = { 10978, "Small Glimmering Shard" },
    LargeGlimmering = { 11084, "Large Glimmering Shard" },
    SmallGlowing = { 11138, "Small Glowing Shard" },
    LargeGlowing = { 11139, "Large Glowing Shard" },
    SmallRadiant = { 11177, "Small Radiant Shard" },
    LargeRadiant = { 11178, "Large Radiant Shard" },
    SmallBrilliant = { 14343, "Small Brilliant Shard" },
    LargeBrilliant = { 14344, "Large Brilliant Shard" },
    NexusCrystal = { 20725, "Nexus Crystal" },
}

local matById = {}
for _, mat in pairs(MATS) do
    matById[mat[1]] = { id = mat[1], name = mat[2] }
end

-- Bands by item level. { highest item level, dust, dustMin, dustMax, essence, essMin, essMax, shard, crystal? }
-- The source lists them by required level and gives the matching item levels.
local BANDS = {
    { 15,  "StrangeDust", 1, 2,  "LesserMagic", 1, 2,    nil },
    { 20,  "StrangeDust", 2, 3,  "GreaterMagic", 1, 2,   "SmallGlimmering" },
    { 25,  "StrangeDust", 4, 6,  "LesserAstral", 1, 2,   "SmallGlimmering" },
    { 30,  "SoulDust", 1, 2,     "GreaterAstral", 1, 2,  "LargeGlimmering" },
    { 35,  "SoulDust", 2, 5,     "LesserMystic", 1, 2,   "SmallGlowing" },
    { 40,  "VisionDust", 1, 2,   "GreaterMystic", 1, 2,  "LargeGlowing" },
    { 45,  "VisionDust", 2, 5,   "LesserNether", 1, 2,   "SmallRadiant" },
    { 50,  "DreamDust", 1, 2,    "GreaterNether", 1, 2,  "LargeRadiant" },
    { 55,  "DreamDust", 2, 5,    "LesserEternal", 1, 2,  "SmallBrilliant" },
    { 60,  "IllusionDust", 1, 2, "GreaterEternal", 1, 2, "LargeBrilliant", true },
    { 999, "IllusionDust", 2, 5, "GreaterEternal", 1, 3, "LargeBrilliant", true },
}
local MIN_ITEM_LEVEL = 5

-- Chances from the source. It gives the shard chance as "3-5%"; dust and essence
-- add up to 95%, so the shard is taken as the remaining 5%.
local GREEN_MAIN, GREEN_OTHER, GREEN_SHARD = 0.75, 0.20, 0.05

-- Green weapons of item level 21-30 give Greater Magic Essence, not the Astral
-- essence armor of the same level gives. Their dust and shard are the normal ones.
-- Seen in 22 of your own weapon disenchants, 22 in the bug report, and 36 of 37
-- weapons sampled from the Icy Veins lists (none gave an Astral essence). Weapons
-- of item level 31 and up give the same essence as armor again.
local WEAPON_ESSENCE_LAG = { low = 21, high = 30, essence = "GreaterMagic" }

-- Blue gear up to this item level disenchants like green gear (dust, essence or a
-- shard) instead of always giving a shard: all 6 blues of item level 16-20
-- sampled from the Icy Veins lists gave Strange Dust or Greater Magic Essence,
-- and all 16 sampled blues of item level 21 and up gave only a shard. How often each
-- comes up isn't known, so the green chances are used.
local BLUE_AS_GREEN_MAX = 20
local BLUE_CRYSTAL = 0.005   -- item level 56 and up

-- Gear the game won't let you disenchant. Each one is marked "Cannot be disenchanted"
-- on the Icy Veins WoW Forever database (db.icy-veins.com/wow-forever/items/<id>,
-- read 2026-11-09). That site has no list of such items, so this only holds the
-- ones looked up so far; anything else can be hidden in game with a right-click.
local NOT_DISENCHANTABLE = {
    [11287] = "Lesser Magic Wand",
    [11288] = "Greater Magic Wand",
    [11289] = "Lesser Mystic Wand",
    [217287] = "Greater Mystic Wand",
}

local QUALITY_GREEN, QUALITY_BLUE, QUALITY_PURPLE = 2, 3, 4
local CLASS_WEAPON, CLASS_ARMOR = 2, 4

--- What an item is expected to disenchant into: a list of { mat, chance, qty },
--- or nil if the source has no figures for it.
local function Outcomes(quality, classId, itemLevel)
    if itemLevel < MIN_ITEM_LEVEL then return nil end
    local band
    for i = 1, #BANDS do
        if itemLevel <= BANDS[i][1] then
            band = BANDS[i]
            break
        end
    end
    local dust = { mat = matById[MATS[band[2]][1]], qty = (band[3] + band[4]) / 2 }
    local essence = { mat = matById[MATS[band[5]][1]], qty = (band[6] + band[7]) / 2 }
    local shard = band[8] and matById[MATS[band[8]][1]]
    local crystal = band[9] and matById[MATS.NexusCrystal[1]]

    local weapon = classId == CLASS_WEAPON
    if quality == QUALITY_GREEN and weapon
        and itemLevel >= WEAPON_ESSENCE_LAG.low and itemLevel <= WEAPON_ESSENCE_LAG.high then
        essence.mat = matById[MATS[WEAPON_ESSENCE_LAG.essence][1]]
    end

    if quality == QUALITY_GREEN or (quality == QUALITY_BLUE and itemLevel <= BLUE_AS_GREEN_MAX) then
        dust.chance = weapon and GREEN_OTHER or GREEN_MAIN
        essence.chance = weapon and GREEN_MAIN or GREEN_OTHER
        local list = { dust, essence }
        if shard then list[#list + 1] = { mat = shard, chance = GREEN_SHARD, qty = 1 } end
        return list
    elseif quality == QUALITY_BLUE then
        if crystal then
            return { { mat = shard, chance = 1 - BLUE_CRYSTAL, qty = 1 },
                     { mat = crystal, chance = BLUE_CRYSTAL, qty = 1 } }
        end
        return { { mat = shard, chance = 1, qty = 1 } }
    elseif quality == QUALITY_PURPLE then
        -- The source gives no quantity for purples, so this counts a single one.
        if crystal then return { { mat = crystal, chance = 1, qty = 1 } } end
        if shard then return { { mat = shard, chance = 1, qty = 1 } } end
    end
    return nil
end

-------------------------------------------------------------------------------
-- Module
-------------------------------------------------------------------------------

local Disenchant = FA:RegisterModule({
    key = "disenchant",
    title = "Disenchant",
    order = 30,
    columns = {
        -- Prices are for ONE item, so they can be compared with the auction window.
        { key = "item",   title = "Item",         width = 190 },
        { key = "level",  title = "iLvl",         width = 30,  align = "CENTER" },
        { key = "qty",    title = "Qty",          width = 35,  align = "RIGHT" },
        { key = "cost",   title = "Price each",   width = 80,  align = "RIGHT" },
        { key = "value",  title = "Mats each",    width = 80,  align = "RIGHT" },
        { key = "each",   title = "Profit each",  width = 80,  align = "RIGHT" },
        { key = "profit", title = "If you buy all", width = 90, align = "RIGHT" },
    },
    controls = {
        { key = "subtractCut", label = "Subtract the auction house cut on the mats", default = true,
          tooltip = "On: profit assumes you sell the materials on the auction house, so its cut comes off.\nOff: use this if you keep the materials. The cut is measured from your own sale mail, not guessed." },
        { key = "buying", label = "Buy with one click each", default = false,
          tooltip = "On: clicking a row lines up that item's listings, and each press of Buy next buys the cheapest one, with no confirm box.\nIt never pays as much as the materials are worth, and stops at the gold limit you set.\nOff: clicking a row only shows the item in the auction window." },
    },
    action = { label = "Find" },
    empty = "No scan yet. Press Scan.",
})

local DEFAULT_BUY_CAP = 1   -- gold

-- Shared with the Disenchant Log tab, which compares this table to real results.
Disenchant.Outcomes = Outcomes
Disenchant.materials = matById

--- Which band an item level falls in: index, lowest and highest item level (nil below the table).
function Disenchant.BandRange(itemLevel)
    if not itemLevel or itemLevel < MIN_ITEM_LEVEL then return nil end
    local low = MIN_ITEM_LEVEL
    for i = 1, #BANDS do
        if itemLevel <= BANDS[i][1] then return i, low, BANDS[i][1] end
        low = BANDS[i][1] + 1
    end
end

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant

local gearClass = {}   -- itemId -> class id for weapons and armor, false for everything else

local function GearClass(itemId)
    local known = gearClass[itemId]
    if known ~= nil then return known end
    if not GetItemInfoInstant then return nil end
    local _, _, _, _, _, classId = GetItemInfoInstant(itemId)
    if classId == nil then return nil end
    local result = (classId == CLASS_WEAPON or classId == CLASS_ARMOR) and classId or false
    gearClass[itemId] = result
    return result
end

--- The cut rate to take off, or 0 when it's switched off or not measured yet.
function Disenchant:CutRate()
    if not self.settings.subtractCut then return 0 end
    return FA:GetAuctionCut() or 0
end

--- Value of one disenchant of this kind of item, at the scan's material prices.
function Disenchant:ExpectedValue(outcomes)
    local value, unpriced = 0, false
    for _, outcome in ipairs(outcomes) do
        local price = self.prices[outcome.mat.id]
        if price and not outcome.mat.wrong then
            value = value + outcome.chance * outcome.qty * price
        else
            unpriced = true
        end
    end
    return value * (1 - self:CutRate()), unpriced
end

--- Cheapest listing of every material, and whether each ID still names the material we expect.
function Disenchant:ReadMaterials(auctions)
    local prices, stock = {}, {}
    for i = 1, #auctions do
        local auction = auctions[i]
        if matById[auction.itemId] and auction.buyout > 0 and not auction.mine then
            local each = auction.buyout / auction.count
            local id = auction.itemId
            if not prices[id] or each < prices[id] then prices[id] = each end
            stock[id] = (stock[id] or 0) + auction.count
        end
    end
    self.prices, self.stock = prices, stock
    self:CheckMaterials()
end

function Disenchant:CheckMaterials()
    local wrong = {}
    for id, mat in pairs(matById) do
        local name = FA:GetItemName(id)
        mat.wrong = name ~= nil and name ~= mat.name
        if mat.wrong then wrong[#wrong + 1] = mat.name .. " is \"" .. name .. "\" here" end
    end
    table.sort(wrong)
    self.wrongMats = #wrong > 0 and table.concat(wrong, "; ") or nil
end

--- true if counted as a deal, false if the item's details haven't loaded yet.
local function Evaluate(self, auction)
    if auction.mine or auction.buyout <= 0 then return nil end
    local itemId = auction.itemId
    if NOT_DISENCHANTABLE[itemId] or self.settings.hidden[itemId] then return nil end
    local classId = GearClass(itemId)
    if classId == false then return nil end

    local info = self.info[itemId]
    if info == nil then
        local name, _, quality, itemLevel, _, _, _, _, _, _, _, fullClassId = GetItemInfo(itemId)
        if not name then
            FA:GetSellPrice(itemId)   -- asks the game to load the item
            return false
        end
        classId = classId or fullClassId
        local isGear = classId == CLASS_WEAPON or classId == CLASS_ARMOR
        local outcomes = isGear and quality and itemLevel and Outcomes(quality, classId, itemLevel)
        if outcomes then
            local each, unpriced = self:ExpectedValue(outcomes)
            info = { itemLevel = itemLevel, outcomes = outcomes, each = each, unpriced = unpriced }
        else
            info = false
        end
        self.info[itemId] = info
    end
    if not info then return nil end

    local value = info.each * auction.count
    if auction.buyout >= value then return nil end
    local group = self.groups[itemId]
    if not group then
        group = { itemId = itemId, info = info, qty = 0, cost = 0, lots = 0, sample = auction }
        self.groups[itemId] = group
    end
    group.qty = group.qty + auction.count
    group.cost = group.cost + auction.buyout
    group.lots = group.lots + 1
    local each = auction.buyout / auction.count
    if not group.cheapest or each < group.cheapest then group.cheapest = each end
    if not group.dearest or each > group.dearest then group.dearest = each end
    return true
end

function Disenchant:Publish()
    local rows = {}
    local total = 0
    for itemId, group in pairs(self.groups) do
        local value = group.info.each * group.qty
        local profit = value - group.cost
        local link = FA.Scanner:GetLink(group.sample)
        -- One piece, bought at the cheapest listing. Dearer listings of it earn less.
        local each = group.info.each - group.cheapest
        total = total + profit
        rows[#rows + 1] = {
            group = group,
            link = link,
            profit = profit,
            each = each,
            name = FA:GetItemName(itemId) or "",
            cells = {
                item = link or FA:GetItemName(itemId) or ("Item " .. itemId .. " (loading)"),
                level = tostring(group.info.itemLevel),
                qty = tostring(group.qty),
                cost = FA:FormatMoney(group.cheapest),
                value = FA:FormatMoney(group.info.each),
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

    local cut = FA:GetAuctionCut()
    local cutNote
    if not self.settings.subtractCut then
        cutNote = "Auction house cut not subtracted."
    elseif cut then
        cutNote = string.format("After the %.1f%% auction house cut (measured from your mail).", cut * 100)
    else
        cutNote = "|cffff8040Cut not measured yet, so profit is BEFORE the cut. Open a mail from an auction you sold to measure it.|r"
    end

    local hidden = 0
    for _ in pairs(self.settings.hidden) do hidden = hidden + 1 end
    if hidden > 0 then
        cutNote = cutNote .. string.format(" %d hidden by you (/fah unhide).", hidden)
    end

    if not self.scanned then
        self.empty = "No scan yet. Press Scan."
        self.summary = nil
    elseif self.wrongMats then
        self.empty = "Material IDs don't match this game: " .. self.wrongMats
        self.summary = "|cffff4040Some materials were left out: " .. self.wrongMats .. "|r"
    elseif self.job or #self.pending > 0 then
        self.empty = "Checking gear against material prices..."
        self.summary = string.format("%d deals so far, still checking %d auctions...", #rows, #self.pending)
    elseif #rows > 0 then
        self.summary = string.format("%d items, %s expected profit if you bought every one. %s", #rows, FA:FormatMoney(total), cutNote)
    else
        self.empty = "No gear is listed for less than its materials are worth right now."
        self.summary = cutNote
    end
    FA:Fire("ROWS_CHANGED", self.key)
end

function Disenchant:Process(auctions)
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

function Disenchant:Reset()
    if self.job then self.job.cancelled = true end
    self.job = nil
    self.groups = {}
    self.pending = {}
    self.rows = {}
    self.info = {}      -- itemId -> { itemLevel, outcomes, each } or false; depends on prices and cut
    self.retries = 0
end

--- Starts over from the last scan (prices, cut or a setting changed).
function Disenchant:Recalculate()
    if not self.scanned then
        self:Publish()
        return
    end
    self:Reset()
    self:ReadMaterials(FA.Scanner.auctions)
    self:Process(FA.Scanner.auctions)
end

function Disenchant:OnInit()
    self.settings.hidden = self.settings.hidden or {}   -- itemId -> name, hidden with a right-click
    if self.settings.buyCap == nil then self.settings.buyCap = DEFAULT_BUY_CAP end
    self.action.label = self.settings.buying and "Buy" or "Find"
    FA.Buyer:SetCap(self.settings.buyCap * 10000)
    FA:On("SLASH_COMMAND", function(command)
        if command ~= "unhide" then return end
        local count = 0
        for _ in pairs(self.settings.hidden) do count = count + 1 end
        self.settings.hidden = {}
        FA:Print(string.format("%d hidden items are back on the Disenchant tab.", count))
        self:Recalculate()
    end)
    self.prices, self.stock = {}, {}
    self:Reset()
    FA:On("SCAN_START", function()
        self:Reset()
        self.scanned = false
        self.empty = "Scanning..."
        self.summary = nil
        FA:Fire("ROWS_CHANGED", self.key)
    end)
    FA:On("ITEM_INFO", function()
        if self.scanned and not self.job and #self.pending == 0 then
            self:CheckMaterials()
            self:Publish()
        end
    end)
    FA:On("AH_CUT", function()
        if self.scanned then self:Recalculate() end
    end)
end

function Disenchant:OnScanComplete()
    self.scanned = true
    self:Recalculate()
end

function Disenchant:OnSettingChanged(key)
    if key == "buying" then
        self.action.label = self.settings.buying and "Buy" or "Find"
        FA.Buyer:Stop()
        FA:Fire("ROWS_CHANGED", self.key)
        return
    end
    FA.Buyer:Stop()   -- its price limit came from the old numbers
    self:Recalculate()
end

function Disenchant:GetRows()
    return self.rows
end

--- Right-click: hide an item for good, for gear the game won't let you disenchant.
function Disenchant:OnRowRightClick(row)
    local itemId = row.group.itemId
    local name = FA:GetItemName(itemId) or ("Item " .. itemId)
    self.settings.hidden[itemId] = name
    FA:Print(string.format("Hid %s from the Disenchant tab. Type /fah unhide to bring hidden items back.", name))
    self:Recalculate()
end

--- Buying on: line up the item's listings for the Buy next button, with what one
--- disenchant is worth as the price limit. Buying off: show it in the auction window.
function Disenchant:OnRowClick(row)
    if self.settings.buying then
        FA.Buyer:Start(row.group.itemId, row.group.info.each)
    else
        FA.Scanner:SearchBrowse(row.group.itemId)
    end
end

Disenchant.action.OnClick = Disenchant.OnRowClick

-------------------------------------------------------------------------------
-- The Buy next bar under the table
-------------------------------------------------------------------------------

local function CapReached(buyer, session)
    local left = buyer:CapLeft()
    return left ~= nil and session.next ~= nil and session.next.price > left
end

Disenchant.footer = {
    IsShown = function(self) return self.settings.buying end,

    GetText = function(self)
        local buyer = FA.Buyer
        local s = buyer.session
        if not buyer:IsSupported() then return "This game client doesn't offer what buying needs." end
        if not s then return "Click a row to line up its listings, then press Buy next for each one." end

        local text
        if s.searching then
            text = "Looking up listings of " .. s.name .. "..."
        elseif s.waiting then
            text = "Buying " .. s.name .. " for " .. FA:FormatMoney(s.waiting.price) .. "..."
        elseif s.loading then
            text = s.name .. ": loading more listings..."
        elseif s.below > 0 then
            text = string.format("%s: %d listed below %s.", s.name, s.below, FA:FormatMoney(s.limit))
        else
            text = string.format("%s: none left below %s.", s.name, FA:FormatMoney(s.limit))
        end
        if s.bought > 0 then
            text = text .. string.format(" Bought %d for %s.", s.bought, FA:FormatMoney(s.cost))
        end
        if CapReached(buyer, s) then
            text = text .. " |cffff8040Gold limit reached (" .. FA:FormatMoney(buyer.spent) .. " spent). Raise it to carry on.|r"
        elseif s.note then
            text = text .. " |cffff8040" .. s.note .. "|r"
        end
        return text
    end,

    button = {
        GetLabel = function()
            local s = FA.Buyer.session
            if s and s.next and not s.waiting then return "Buy next (" .. FA:FormatMoney(s.next.price) .. ")" end
            return "Buy next"
        end,
        IsEnabled = function()
            local s = FA.Buyer.session
            return s ~= nil and s.next ~= nil and not s.waiting and not CapReached(FA.Buyer, s)
        end,
        OnClick = function() FA.Buyer:BuyNext() end,
    },

    -- Changing the number also restarts the count of what has been spent.
    input = {
        label = "Gold limit (0 = none)",
        Get = function(self)
            local cap = self.settings.buyCap or 0
            return cap == math.floor(cap) and string.format("%d", cap) or tostring(cap)
        end,
        Set = function(self, text)
            local gold = tonumber(text)
            if not gold or gold < 0 or gold == self.settings.buyCap then return end
            self.settings.buyCap = gold
            FA.Buyer:SetCap(gold * 10000)
        end,
    },
}

function Disenchant:OnRowTooltip(row, tooltip)
    local group = row.group
    tooltip:AddLine(" ")
    tooltip:AddLine("Expected from one disenchant:", 1, 0.82, 0)
    for _, outcome in ipairs(group.info.outcomes) do
        local price = self.prices[outcome.mat.id]
        local right
        if outcome.mat.wrong then
            right = "|cffff4040wrong item ID|r"
        elseif price then
            right = FA:FormatMoney(price) .. " each"
        else
            right = "|cffff8040none for sale, counted as 0|r"
        end
        local chance = outcome.chance * 100
        local chanceText = (chance == math.floor(chance)) and string.format("%d%%", chance) or string.format("%.1f%%", chance)
        tooltip:AddDoubleLine(string.format("%s: %s x %s", chanceText, tostring(outcome.qty), outcome.mat.name), right, 1, 1, 1)
    end
    local rate = self:CutRate()
    if rate > 0 then
        tooltip:AddDoubleLine(string.format("Worth each, after the %.1f%% cut", rate * 100), FA:FormatMoney(group.info.each), 1, 0.82, 0)
    else
        tooltip:AddDoubleLine("Worth each, before any cut", FA:FormatMoney(group.info.each), 1, 0.82, 0)
    end
    tooltip:AddLine(string.format("%d listed below that (%d auctions), %s for all of them.", group.qty, group.lots, FA:FormatMoney(group.cost)), 1, 1, 1)
    tooltip:AddLine("An average over many disenchants. One piece can give much less: check the Disenchant Log tab against your own results.", 0.6, 0.6, 0.6, true)
    if self.settings.buying then
        tooltip:AddLine("Click to line up its listings for the Buy next button.", 0.4, 0.8, 1)
    else
        tooltip:AddLine("Click to show this item in the auction window.", 0.4, 0.8, 1)
    end
    tooltip:AddLine("Right-click to hide it for good (if it can't be disenchanted).", 0.4, 0.8, 1)
end
