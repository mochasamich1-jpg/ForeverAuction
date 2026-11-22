-- Forever Auction: core.
--
-- How the addon is put together:
--   Core.lua     shared helpers, a small message bus, saved settings, the module registry
--   Scanner.lua  reads the auction house and fires SCAN_COMPLETE with every auction it saw
--   UI.lua       one window with a tab per module and a generic table
--   Modules\*    one file per feature
--
-- Adding a feature: create Modules\MyThing.lua, add it to the .toc, and call
--
--   FA:RegisterModule({
--     key = "mything", title = "My Thing", order = 30,
--     columns  = { { key = "item", title = "Item", width = 240 }, ... },
--     controls = { { key = "someOption", label = "Some option", default = false } },
--     action   = { label = "Buy", OnClick = function(self, row) end },   -- optional row button
--     OnInit         = function(self) end,                  -- settings are loaded
--     OnScanComplete = function(self, auctions) end,        -- build self.rows here
--     OnSettingChanged = function(self, key, value) end,
--     GetRows        = function(self) return self.rows end, -- row = { cells = {colKey = text}, link = itemLink }
--     OnRowClick     = function(self, row) end,
--     OnRowRightClick = function(self, row) end,
--     OnRowTooltip   = function(self, row, tooltip) end,
--     empty = "Text shown when there are no rows.",
--     footer = {                                            -- optional bar under the table
--       IsShown = function(self) end, GetText = function(self) end,
--       button = { GetLabel = function(self) end, IsEnabled = function(self) end, OnClick = function(self) end },
--       input  = { label = "Text", Get = function(self) end, Set = function(self, text) end },
--     },
--   })
--
-- Call FA:Fire("ROWS_CHANGED", self.key) whenever a module's rows change.

local ADDON, FA = ...
_G.ForeverAuction = FA

FA.name = ADDON
FA.version = "0.5.1"
FA.modules = {}      -- key -> module
FA.moduleList = {}   -- sorted by .order

-------------------------------------------------------------------------------
-- Printing and timers
-------------------------------------------------------------------------------

function FA:Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffForever Auction:|r " .. tostring(msg))
end

function FA:After(seconds, fn)
    C_Timer.After(seconds, fn)
end

--- Records an addon error where the user can see it (window + chat) and where it
--- can be read back later (ForeverAuctionDB.errors).
FA.errors = {}
function FA:ReportError(err)
    err = tostring(err)
    local list = (self.db and self.db.errors) or self.errors
    list[#list + 1] = date("%m-%d %H:%M:%S") .. "  " .. err
    while #list > 30 do table.remove(list, 1) end
    self.lastError = err
    if self.lastPrinted ~= err then
        self.lastPrinted = err
        self:Print("|cffff4040error:|r " .. err)
    end
    self:Fire("ERROR", err)
end

local function SafeCall(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then FA:ReportError(err) end
    return ok
end
FA.SafeCall = SafeCall

--- Runs fn(i) for i = 1..count, a slice per frame, so big loops don't freeze the game.
--- Returns a handle; set handle.cancelled = true to stop.
function FA:RunChunked(count, perTick, fn, done)
    local handle = { cancelled = false }
    local i = 0
    local function step()
        if handle.cancelled then return end
        local stop = math.min(count, i + perTick)
        while i < stop do
            i = i + 1
            if not SafeCall(fn, i) then break end
        end
        if i < count then
            C_Timer.After(0, step)
        elseif done then
            SafeCall(done)
        end
    end
    -- Always start on the next frame, so callers get the handle before `done` can run.
    C_Timer.After(0, step)
    return handle
end

-------------------------------------------------------------------------------
-- Message bus (addon-internal messages) and game events
-------------------------------------------------------------------------------

local listeners = {}

function FA:On(message, fn)
    listeners[message] = listeners[message] or {}
    table.insert(listeners[message], fn)
end

function FA:Fire(message, ...)
    local list = listeners[message]
    if not list then return end
    for i = 1, #list do
        if message == "ERROR" then pcall(list[i], ...) else SafeCall(list[i], ...) end
    end
end

local eventFrame = CreateFrame("Frame")
local gameHandlers = {}

--- optional = true: an event this client may not have; its absence isn't reported.
function FA:OnGameEvent(event, fn, optional)
    if not gameHandlers[event] then
        -- An event this client doesn't know must not stop the rest of the addon loading.
        local ok, err = pcall(eventFrame.RegisterEvent, eventFrame, event)
        if not ok then
            FA.missingEvents = FA.missingEvents or {}
            FA.missingEvents[#FA.missingEvents + 1] = event
            if not optional then
                FA:ReportError("game event " .. event .. " is not available: " .. tostring(err))
            end
            return false
        end
        gameHandlers[event] = {}
    end
    table.insert(gameHandlers[event], fn)
    return true
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    local list = gameHandlers[event]
    if not list then return end
    for i = 1, #list do
        SafeCall(list[i], ...)
    end
end)

-------------------------------------------------------------------------------
-- Money and items
-------------------------------------------------------------------------------

function FA:FormatMoney(copper)
    copper = math.floor((copper or 0) + 0.5)
    local sign = ""
    if copper < 0 then
        sign = "-"
        copper = -copper
    end
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local out
    if g > 0 then
        out = string.format("|cffffd700%dg|r |cffc7c7cf%02ds|r |cffeda55f%02dc|r", g, s, c)
    elseif s > 0 then
        out = string.format("|cffc7c7cf%ds|r |cffeda55f%02dc|r", s, c)
    else
        out = string.format("|cffeda55f%dc|r", c)
    end
    return sign .. out
end

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo

function FA:GetItemName(itemId)
    local name = GetItemInfo(itemId)
    if not name and C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(itemId) end
    return name
end

function FA:GetItemLink(itemId)
    local _, link = GetItemInfo(itemId)
    return link
end

local sellPriceCache = {}
local requested = {}

--- Vendor sell price for one unit, or nil while the game is still loading the item.
--- When it returns nil the item has been requested; listen for ITEM_INFO to retry.
function FA:GetSellPrice(itemId)
    local cached = sellPriceCache[itemId]
    if cached then return cached end
    local name, _, _, _, _, _, _, _, _, _, sellPrice = GetItemInfo(itemId)
    if name and sellPrice then
        sellPriceCache[itemId] = sellPrice
        return sellPrice
    end
    if not requested[itemId] then
        requested[itemId] = true
        if C_Item and C_Item.RequestLoadItemDataByID then
            C_Item.RequestLoadItemDataByID(itemId)
        end
    end
    return nil
end

-- Item data arrives in bursts; collapse them into one ITEM_INFO message.
local itemInfoPending = false
FA:OnGameEvent("GET_ITEM_INFO_RECEIVED", function()
    if itemInfoPending then return end
    itemInfoPending = true
    C_Timer.After(0.5, function()
        itemInfoPending = false
        FA:Fire("ITEM_INFO")
    end)
end)

-------------------------------------------------------------------------------
-- Auction house cut, measured from the player's own sale mail
-------------------------------------------------------------------------------

local MIN_SALES_FOR_CUT = 1000   -- copper; smaller sales round too coarsely to trust

--- The share the auction house keeps from a sale (for example 0.05), or nil if
--- it hasn't been measured yet. It is never assumed.
function FA:GetAuctionCut()
    local cut = self.db and self.db.ahCut
    return cut and cut.rate or nil
end

local function MeasureCut()
    if not (FA.db and GetInboxNumItems and GetInboxInvoiceInfo) then return end
    local sold, kept, mails = 0, 0, 0
    for i = 1, GetInboxNumItems() do
        local kind, _, _, bid, _, _, consignment = GetInboxInvoiceInfo(i)
        if kind == "seller" and bid and bid > 0 and consignment then
            sold = sold + bid
            kept = kept + consignment
            mails = mails + 1
        end
    end
    if sold < MIN_SALES_FOR_CUT then return end
    local known = FA.db.ahCut
    if known and known.sold >= sold then return end   -- keep the more precise measurement
    FA.db.ahCut = { rate = kept / sold, sold = sold, kept = kept, mails = mails, time = date("%Y-%m-%d %H:%M") }
    if not known or math.abs(known.rate - kept / sold) > 0.0005 then
        FA:Print(string.format("Measured the auction house cut from your sale mail: %.1f%%.", kept / sold * 100))
    end
    FA:Fire("AH_CUT")
end

FA:OnGameEvent("MAIL_INBOX_UPDATE", MeasureCut)

-------------------------------------------------------------------------------
-- Modules and settings
-------------------------------------------------------------------------------

function FA:RegisterModule(def)
    assert(type(def) == "table" and type(def.key) == "string", "RegisterModule: def.key is required")
    assert(not self.modules[def.key], "RegisterModule: duplicate key " .. def.key)
    def.title = def.title or def.key
    def.order = def.order or 100
    def.columns = def.columns or {}
    def.controls = def.controls or {}
    def.rows = def.rows or {}
    self.modules[def.key] = def
    table.insert(self.moduleList, def)
    table.sort(self.moduleList, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.key < b.key
    end)
    if self.ready then self:InitModule(def) end
    return def
end

function FA:InitModule(def)
    local saved = ForeverAuctionDB.modules
    saved[def.key] = saved[def.key] or {}
    def.settings = saved[def.key]
    for _, control in ipairs(def.controls) do
        if def.settings[control.key] == nil then
            def.settings[control.key] = control.default
        end
    end
    if def.OnInit then SafeCall(def.OnInit, def) end
end

function FA:SetSetting(def, key, value)
    def.settings[key] = value
    if def.OnSettingChanged then SafeCall(def.OnSettingChanged, def, key, value) end
end

FA:On("SCAN_COMPLETE", function(auctions)
    for _, def in ipairs(FA.moduleList) do
        if def.OnScanComplete then SafeCall(def.OnScanComplete, def, auctions) end
    end
end)

-------------------------------------------------------------------------------
-- Startup
-------------------------------------------------------------------------------

FA:OnGameEvent("ADDON_LOADED", function(loaded)
    if loaded ~= ADDON then return end
    ForeverAuctionDB = ForeverAuctionDB or {}
    ForeverAuctionDB.modules = ForeverAuctionDB.modules or {}
    ForeverAuctionDB.window = ForeverAuctionDB.window or {}
    FA.db = ForeverAuctionDB
    ForeverAuctionDB.errors = FA.errors   -- this session's errors only
    FA.ready = true
    for _, def in ipairs(FA.moduleList) do
        FA:InitModule(def)
    end
    FA:Fire("READY")
end)

-- Notes what this client's auction house offers, so problems can be diagnosed
-- from the saved-variables file after a /reload.
FA:OnGameEvent("AUCTION_HOUSE_SHOW", function()
    local probe = { version = FA.version, time = date("%Y-%m-%d %H:%M:%S") }
    if GetBuildInfo then
        local v, build, _, toc = GetBuildInfo()
        probe.client = tostring(v) .. " build " .. tostring(build) .. " toc " .. tostring(toc)
    end
    local names = {}
    if C_AuctionHouse then
        for name in pairs(C_AuctionHouse) do names[#names + 1] = name end
        table.sort(names)
    end
    probe.auctionApi = table.concat(names, " ")
    probe.frame = AuctionHouseFrame and "AuctionHouseFrame" or (AuctionFrame and "AuctionFrame") or "none"
    probe.searchBar = AuctionHouseFrame and AuctionHouseFrame.SearchBar and AuctionHouseFrame.SearchBar.StartSearch and true or false
    probe.mailInvoice = GetInboxInvoiceInfo and true or false
    probe.itemInstant = (C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant) and true or false
    probe.bags = (C_Container and C_Container.GetContainerItemID and "C_Container") or (GetContainerItemID and "global") or "none"
    probe.loot = GetLootSlotLink and GetNumLootItems and true or false
    probe.questie = Questie and Questie.API and Questie.API.isReady or false
    probe.missingEvents = table.concat(FA.missingEvents or {}, " ")
    probe.sortOrders = Enum and Enum.AuctionHouseSortOrder and true or false
    FA.db.probe = probe
end)

SLASH_FOREVERAUCTION1 = "/fah"
SLASH_FOREVERAUCTION2 = "/foreverauction"
SlashCmdList["FOREVERAUCTION"] = function(msg)
    msg = string.lower(msg or "")
    if msg == "scan" then
        FA.Scanner:Start()
    elseif msg == "" then
        FA:Fire("TOGGLE_WINDOW")
    else
        FA:Fire("SLASH_COMMAND", msg)   -- modules add their own commands
    end
end
