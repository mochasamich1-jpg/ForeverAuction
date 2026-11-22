-- Forever Auction module: auctions for items that quests need.
-- Quest data comes from Questie, so this tab needs Questie installed.

local _, FA = ...

local INDEX_PER_TICK = 150

local Quest = FA:RegisterModule({
    key = "quest",
    title = "Quest Items",
    order = 20,
    columns = {
        { key = "item",   title = "Item",          width = 190 },
        { key = "quest",  title = "Quest",         width = 190 },
        { key = "level",  title = "Lvl",           width = 30,  align = "CENTER" },
        { key = "status", title = "Status",        width = 70,  align = "CENTER" },
        { key = "price",  title = "Cheapest each", width = 100, align = "RIGHT" },
        { key = "stock",  title = "For sale",      width = 50,  align = "RIGHT" },
    },
    controls = {
        { key = "onlyMine", label = "Only quests I can do now", default = true,
          tooltip = "On: quests in your log or ones you could pick up right now.\nOff: every quest you haven't finished that your race and class can do, including ones for later." },
    },
    action = { label = "Find" },
    empty = "No scan yet. Press Scan.",
})

local STATUS = {
    log   = { rank = 1, text = "|cff40ff40In log|r" },
    ready = { rank = 2, text = "|cffffd100Available|r" },
    later = { rank = 3, text = "|cff999999Later|r" },
}

-------------------------------------------------------------------------------
-- Questie access (everything guarded: Questie may be missing or still loading)
-------------------------------------------------------------------------------

local QuestieDB, QuestiePlayer

local function QuestieReady()
    if QuestieDB then return true end
    if not (QuestieLoader and Questie and Questie.API and Questie.API.isReady) then return false end
    local ok, db = pcall(QuestieLoader.ImportModule, QuestieLoader, "QuestieDB")
    if not ok or not db or not db.QueryQuestSingle or not db.QuestPointers then return false end
    QuestieDB = db
    local okPlayer, player = pcall(QuestieLoader.ImportModule, QuestieLoader, "QuestiePlayer")
    QuestiePlayer = okPlayer and player or nil
    return true
end

local function Query(questId, key)
    local ok, value = pcall(QuestieDB.QueryQuestSingle, questId, key)
    if ok then return value end
    return nil
end

local function IsOnQuest(questId)
    if C_QuestLog and C_QuestLog.IsOnQuest then return C_QuestLog.IsOnQuest(questId) end
    if GetQuestLogIndexByID then
        local index = GetQuestLogIndexByID(questId)
        return index and index > 0
    end
    return false
end

local function IsDone(questId)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        if C_QuestLog.IsQuestFlaggedCompleted(questId) then return true end
    elseif IsQuestFlaggedCompleted and IsQuestFlaggedCompleted(questId) then
        return true
    end
    local char = Questie and Questie.db and Questie.db.char
    return char and char.complete and char.complete[questId] and true or false
end

local function FitsRaceAndClass(questId)
    if not QuestiePlayer then return true end
    local races = Query(questId, "requiredRaces")
    if races and races ~= 0 and QuestiePlayer.HasRequiredRace then
        local ok, fits = pcall(QuestiePlayer.HasRequiredRace, races)
        if ok and not fits then return false end
    end
    local classes = Query(questId, "requiredClasses")
    if classes and classes ~= 0 and QuestiePlayer.HasRequiredClass then
        local ok, fits = pcall(QuestiePlayer.HasRequiredClass, classes)
        if ok and not fits then return false end
    end
    return true
end

--- "log", "ready", "later", or nil when the quest is finished or not for this character.
local function QuestStatus(questId)
    if IsDone(questId) then return nil end
    if IsOnQuest(questId) then return "log" end
    if QuestieDB.IsDoable then
        local ok, doable = pcall(QuestieDB.IsDoable, questId)
        if ok and doable then return "ready" end
    end
    if not FitsRaceAndClass(questId) then return nil end
    return "later"
end

-------------------------------------------------------------------------------
-- Index: item id -> list of quest ids that need it
-------------------------------------------------------------------------------

local function AddItem(index, itemId, questId)
    if type(itemId) ~= "number" or itemId <= 0 then return end
    local list = index[itemId]
    if not list then
        index[itemId] = { questId }
        return
    end
    for i = 1, #list do
        if list[i] == questId then return end
    end
    list[#list + 1] = questId
end

function Quest:BuildIndex()
    if self.index or self.indexing then return end
    if not QuestieReady() then return end
    self.indexing = true
    local ids = {}
    for questId in pairs(QuestieDB.QuestPointers) do
        ids[#ids + 1] = questId
    end
    local index = {}
    FA:RunChunked(#ids, INDEX_PER_TICK, function(i)
        local questId = ids[i]
        local objectives = Query(questId, "objectives")
        local items = type(objectives) == "table" and objectives[3]
        if type(items) == "table" then
            for _, objective in pairs(items) do
                if type(objective) == "table" then AddItem(index, objective[1], questId) end
            end
        end
        local sourceItems = Query(questId, "requiredSourceItems")
        if type(sourceItems) == "table" then
            for _, itemId in pairs(sourceItems) do AddItem(index, itemId, questId) end
        end
    end, function()
        self.index = index
        self.indexing = false
        self:Rebuild()
    end)
end

-------------------------------------------------------------------------------
-- Rows
-------------------------------------------------------------------------------

--- Groups the scan by item, keeping only items some quest needs.
function Quest:Collect(auctions)
    local items = {}
    for i = 1, #auctions do
        local auction = auctions[i]
        if self.index[auction.itemId] and not auction.mine then
            local entry = items[auction.itemId]
            if not entry then
                entry = { itemId = auction.itemId, sample = auction, stock = 0, auctions = 0 }
                items[auction.itemId] = entry
            end
            entry.stock = entry.stock + auction.count
            entry.auctions = entry.auctions + 1
            if auction.buyout > 0 then
                local each = auction.buyout / auction.count
                if not entry.cheapest or each < entry.cheapest then
                    entry.cheapest = each
                end
            end
        end
    end
    self.items = items
end

function Quest:Rebuild()
    if not self.index then
        self.rows = {}
        self.summary = nil
        self.empty = QuestieReady() and "Reading Questie's quest list..."
            or "This tab needs Questie. It isn't loaded (or is still starting up)."
        FA:Fire("ROWS_CHANGED", self.key)
        self:BuildIndex()
        return
    end
    if not self.scanned then
        self.empty = "No scan yet. Press Scan."
    elseif self.settings.onlyMine then
        self.empty = "Nothing for sale is needed by a quest you can do right now. Untick the box above to see quests for later."
    else
        self.empty = "Nothing for sale is needed by any quest you have left."
    end
    if not self.items then self:Collect(FA.Scanner.auctions) end

    local onlyMine = self.settings.onlyMine
    local rows = {}
    for itemId, entry in pairs(self.items) do
        local quests = {}
        for _, questId in ipairs(self.index[itemId]) do
            local status = QuestStatus(questId)
            if status and (not onlyMine or status ~= "later") then
                quests[#quests + 1] = {
                    id = questId,
                    status = status,
                    name = Query(questId, "name") or ("Quest " .. questId),
                    level = tonumber(Query(questId, "questLevel")) or 0,
                }
            end
        end
        if #quests > 0 then
            table.sort(quests, function(a, b)
                local ra, rb = STATUS[a.status].rank, STATUS[b.status].rank
                if ra ~= rb then return ra < rb end
                if a.level ~= b.level then return a.level < b.level end
                return a.name < b.name
            end)
            local first = quests[1]
            local link = FA.Scanner:GetLink(entry.sample)
            entry.name = FA:GetItemName(itemId) or ""
            local questText = first.name
            if #quests > 1 then
                questText = questText .. " |cffaaaaaa+" .. (#quests - 1) .. "|r"
            end
            rows[#rows + 1] = {
                entry = entry,
                link = link,
                quests = quests,
                rank = STATUS[first.status].rank,
                level = first.level,
                cells = {
                    item = link or (entry.name ~= "" and entry.name) or ("Item " .. itemId .. " (loading)"),
                    quest = questText,
                    level = first.level > 0 and tostring(first.level) or "-",
                    status = STATUS[first.status].text,
                    price = entry.cheapest and FA:FormatMoney(entry.cheapest) or "|cff999999bid only|r",
                    stock = tostring(entry.stock),
                },
            }
        end
    end
    table.sort(rows, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.level ~= b.level then return a.level < b.level end
        if a.entry.name ~= b.entry.name then return a.entry.name < b.entry.name end
        return a.entry.itemId < b.entry.itemId
    end)
    self.rows = rows
    self.summary = #rows > 0 and string.format("%d quest items for sale", #rows) or nil
    FA:Fire("ROWS_CHANGED", self.key)
end

-------------------------------------------------------------------------------
-- Module hooks
-------------------------------------------------------------------------------

function Quest:OnInit()
    FA:On("SCAN_START", function()
        self.items = nil
        self.rows = {}
        self.summary = nil
        self.scanned = false
        self.empty = "Scanning..."
        FA:Fire("ROWS_CHANGED", self.key)
    end)
    -- Names and links arrive after the rows are first drawn; redraw when they do.
    FA:On("ITEM_INFO", function()
        if self.scanned and self.index then self:Rebuild() end
    end)
    -- Build the quest index ahead of time so the first scan doesn't wait on it.
    FA:On("AUCTION_HOUSE", function(open)
        if open then self:BuildIndex() end
    end)
end

function Quest:OnScanComplete(auctions)
    self.scanned = true
    self.items = nil
    if self.index then self:Collect(auctions) end
    self:Rebuild()
end

function Quest:OnSettingChanged()
    self:Rebuild()
end

function Quest:OnShow()
    if not self.index then self:Rebuild() end
end

function Quest:GetRows()
    return self.rows
end

function Quest:OnRowClick(row)
    FA.Scanner:SearchBrowse(row.entry.itemId)
end

Quest.action.OnClick = function(self, row)
    FA.Scanner:SearchBrowse(row.entry.itemId)
end

function Quest:OnRowTooltip(row, tooltip)
    tooltip:AddLine(" ")
    tooltip:AddLine("Needed for:", 1, 0.82, 0)
    for i, quest in ipairs(row.quests) do
        if i > 8 then
            tooltip:AddLine("...and " .. (#row.quests - 8) .. " more", 0.7, 0.7, 0.7)
            break
        end
        tooltip:AddDoubleLine(string.format("[%d] %s", quest.level, quest.name),
            STATUS[quest.status].text, 1, 1, 1)
    end
    tooltip:AddLine(string.format("%d auctions, %d for sale", row.entry.auctions, row.entry.stock), 0.7, 0.7, 0.7)
    tooltip:AddLine("Click to show this item in the auction window.", 0.4, 0.8, 1)
end
