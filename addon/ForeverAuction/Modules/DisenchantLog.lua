-- Forever Auction module: records what your own disenchants really give and
-- shows it next to the table the Disenchant tab uses, so the table can be checked.
--
-- How a disenchant is recorded:
--   1. You start casting Disenchant: remember what gear is in your bags.
--   2. The cast succeeds and the loot window opens: read the materials.
--   3. Your bags update: the piece of gear that went missing is the one you disenchanted.
-- Every record is kept in ForeverAuctionDB.disenchants (shared by all characters).

local _, FA = ...

local DISENCHANT_SPELL_ID = 13262
local DISENCHANT_NAME = "Disenchant"
local LOOT_WINDOW = 5      -- seconds after the cast in which loot counts as its result
local CLASS_WEAPON, CLASS_ARMOR = 2, 4
local QUALITY_NAMES = { [2] = "Green", [3] = "Blue", [4] = "Purple" }

local Log = FA:RegisterModule({
    key = "delog",
    title = "Disenchant Log",
    order = 40,
    columns = {
        { key = "kind",     title = "Gear",          width = 170 },
        { key = "count",    title = "Done",          width = 40,  align = "RIGHT" },
        { key = "mat",      title = "Material",      width = 160 },
        { key = "seen",     title = "You got it",    width = 95,  align = "RIGHT" },
        { key = "table",    title = "Table says",    width = 70,  align = "RIGHT" },
        { key = "seenQty",  title = "Your avg",      width = 60,  align = "RIGHT" },
        { key = "tableQty", title = "Table avg",     width = 60,  align = "RIGHT" },
    },
    empty = "Nothing recorded yet. Disenchant some gear with this addon loaded and the results appear here.",
})

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local GetSlotItemID = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID

local function SpellName(spellId)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(spellId) end
    if GetSpellInfo then return (GetSpellInfo(spellId)) end
    return nil
end

local function IsDisenchant(spellId)
    return spellId == DISENCHANT_SPELL_ID or SpellName(spellId) == DISENCHANT_NAME
end

-------------------------------------------------------------------------------
-- Recording
-------------------------------------------------------------------------------

--- Count of each weapon and armor item in the bags, by item ID.
local function GearInBags()
    local gear = {}
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, (GetNumSlots(bag) or 0) do
            local itemId = GetSlotItemID(bag, slot)
            if itemId then
                local _, _, _, _, _, classId = GetItemInfoInstant(itemId)
                if classId == CLASS_WEAPON or classId == CLASS_ARMOR then
                    gear[itemId] = (gear[itemId] or 0) + 1
                end
            end
        end
    end
    return gear
end

local pending   -- the disenchant in progress

local function Finish()
    local cast = pending
    if not cast or not cast.loot or cast.finished then return end
    cast.finished = true
    pending = nil

    local after = GearInBags()
    local missing = {}
    for itemId, count in pairs(cast.before) do
        if (after[itemId] or 0) < count then missing[#missing + 1] = itemId end
    end

    local record = { time = time(), loot = cast.loot }
    if #missing == 1 then
        local itemId = missing[1]
        local _, _, quality, itemLevel, _, _, _, _, _, _, _, classId = GetItemInfo(itemId)
        record.itemId, record.quality, record.itemLevel, record.classId = itemId, quality, itemLevel, classId
    end
    local list = FA.db.disenchants
    list[#list + 1] = record

    if record.itemId and record.quality and record.itemLevel then
        FA:Print(string.format("Disenchant recorded (%d so far).", #list))
    else
        -- Kept, but it can't be compared with the table without knowing the item.
        FA:Print("Disenchant recorded, but I couldn't tell which item it was, so it isn't counted.")
    end
    Log:Rebuild()
end

function Log:OnInit()
    FA.db.disenchants = FA.db.disenchants or {}
    if not (GetNumSlots and GetSlotItemID and GetItemInfoInstant and GetNumLootItems and GetLootSlotLink) then
        self.unsupported = true
        self.empty = "This game client doesn't offer what the recorder needs (bag or loot functions are missing)."
        return
    end

    FA:OnGameEvent("UNIT_SPELLCAST_START", function(unit, _, spellId)
        if unit ~= "player" or not IsDisenchant(spellId) then return end
        pending = { before = GearInBags() }
    end)

    FA:OnGameEvent("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellId)
        if unit ~= "player" or not IsDisenchant(spellId) then return end
        pending = pending or { before = GearInBags() }
        pending.succeeded = time()
    end)

    FA:OnGameEvent("UNIT_SPELLCAST_INTERRUPTED", function(unit, _, spellId)
        if unit == "player" and pending and not pending.succeeded and IsDisenchant(spellId) then
            pending = nil
        end
    end)

    FA:OnGameEvent("LOOT_READY", function()
        local cast = pending
        if not cast or not cast.succeeded or cast.loot then return end
        if time() - cast.succeeded > LOOT_WINDOW then
            pending = nil
            return
        end
        local loot = {}
        for slot = 1, GetNumLootItems() do
            local link = GetLootSlotLink(slot)
            local itemId = link and tonumber(string.match(link, "item:(%d+)"))
            if itemId then
                local _, _, quantity = GetLootSlotInfo(slot)
                loot[itemId] = (loot[itemId] or 0) + (quantity or 1)
            end
        end
        cast.loot = loot
        -- The disenchanted item leaves the bags around now; give it a moment, then look.
        FA:After(2, function()
            if pending == cast then Finish() end
        end)
    end)

    FA:OnGameEvent("BAG_UPDATE_DELAYED", function()
        if pending and pending.loot then
            local cast = pending
            -- Looting changes the bags too; only finish once the gear is actually gone.
            local after = GearInBags()
            for itemId, count in pairs(cast.before) do
                if (after[itemId] or 0) < count then
                    Finish()
                    return
                end
            end
        end
    end)
end

-------------------------------------------------------------------------------
-- Comparing with the table
-------------------------------------------------------------------------------

local function Percent(fraction)
    local value = fraction * 100
    if value == math.floor(value) then return string.format("%d%%", value) end
    return string.format("%.1f%%", value)
end

local function Number(value)
    if value == math.floor(value) then return string.format("%d", value) end
    return string.format("%.2f", value)
end

function Log:Rebuild()
    local Disenchant = FA.modules.disenchant
    local groups, order = {}, {}
    local counted, uncounted = 0, 0

    for _, record in ipairs(FA.db.disenchants or {}) do
        local band, low, high
        if record.itemId and record.quality and record.itemLevel then
            band, low, high = Disenchant.BandRange(record.itemLevel)
        end
        if band and QUALITY_NAMES[record.quality] then
            counted = counted + 1
            local weapon = record.classId == CLASS_WEAPON
            -- Greens differ between weapons and armor in the table, and so do the
            -- low blues that disenchant like greens (they have a dust line).
            local split = record.quality == 2 or (record.quality == 3 and record.itemLevel <= 20)
            local key = record.quality * 10000 + band * 10 + ((split and weapon) and 1 or 0)
            local group = groups[key]
            if not group then
                local what = split and (weapon and " weapons" or " armor") or " gear"
                local range = high >= 999 and (low .. "+") or (low .. "-" .. high)
                group = {
                    key = key,
                    label = QUALITY_NAMES[record.quality] .. what .. ", iLvl " .. range,
                    count = 0,
                    mats = {},
                    expected = Disenchant.Outcomes(record.quality, weapon and CLASS_WEAPON or CLASS_ARMOR, record.itemLevel) or {},
                }
                groups[key] = group
                order[#order + 1] = group
            end
            group.count = group.count + 1
            for matId, quantity in pairs(record.loot) do
                local mat = group.mats[matId]
                if not mat then
                    mat = { times = 0, total = 0 }
                    group.mats[matId] = mat
                end
                mat.times = mat.times + 1
                mat.total = mat.total + quantity
            end
        else
            uncounted = uncounted + 1
        end
    end

    table.sort(order, function(a, b) return a.key < b.key end)
    local rows = {}
    for _, group in ipairs(order) do
        -- Every material the table expects, plus any you got that it doesn't mention.
        local lines, listed = {}, {}
        for _, outcome in ipairs(group.expected) do
            lines[#lines + 1] = { id = outcome.mat.id, name = outcome.mat.name, outcome = outcome }
            listed[outcome.mat.id] = true
        end
        for matId in pairs(group.mats) do
            if not listed[matId] then
                lines[#lines + 1] = { id = matId, name = FA:GetItemName(matId) or ("Item " .. matId) }
            end
        end
        for i, line in ipairs(lines) do
            local seen = group.mats[line.id]
            local outcome = line.outcome
            rows[#rows + 1] = {
                link = FA:GetItemLink(line.id),
                cells = {
                    kind = i == 1 and group.label or "",
                    count = i == 1 and tostring(group.count) or "",
                    mat = outcome and line.name or ("|cffff8040" .. line.name .. " (not in table)|r"),
                    seen = seen and string.format("%s (%d)", Percent(seen.times / group.count), seen.times) or "0%",
                    table = outcome and Percent(outcome.chance) or "-",
                    seenQty = seen and Number(seen.total / seen.times) or "-",
                    tableQty = outcome and Number(outcome.qty) or "-",
                },
            }
        end
    end
    self.rows = rows

    if counted > 0 then
        self.summary = string.format("%d disenchants recorded. The percentages only mean much after about 50 of one kind of gear.", counted)
        if uncounted > 0 then
            self.summary = self.summary .. string.format(" %d more couldn't be matched to an item.", uncounted)
        end
    elseif uncounted > 0 then
        self.summary = string.format("%d disenchants recorded, but none could be matched to an item.", uncounted)
    else
        self.summary = nil
    end
    FA:Fire("ROWS_CHANGED", self.key)
end

function Log:OnShow()
    if not self.unsupported then self:Rebuild() end
end

function Log:GetRows()
    return self.rows
end
