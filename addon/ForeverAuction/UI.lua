-- Forever Auction: window.
-- One window, one tab per registered module, and a table that draws whatever
-- columns and rows the selected module provides. Nothing in here knows about
-- vendor prices or quests.

local _, FA = ...

local UI = {}
FA.UI = UI

local ROW_HEIGHT = 20
local VISIBLE_ROWS = 15
local WIDTH = 760
local PAD = 12
local ACTION_WIDTH = 52

local FOOTER_HEIGHT = 26

local frame, statusText, statusBar, errorText, hintText, summaryText, emptyText, scanButton, slider
local footerText, footerButton, footerInput, footerLabel
local tabs, headers, rowFrames, checks = {}, {}, {}, {}
local current        -- selected module
local offset = 0

local function Backdrop(f)
    if not f.SetBackdrop then return end
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f:SetBackdropColor(0, 0, 0, 0.92)
end

-------------------------------------------------------------------------------
-- Table
-------------------------------------------------------------------------------

local function Rows()
    if not current then return {} end
    return current:GetRows() or {}
end

local function ShowRowTooltip(rowFrame)
    local row = rowFrame.row
    if not row then return end
    GameTooltip:SetOwner(rowFrame, "ANCHOR_CURSOR")
    if row.link then
        GameTooltip:SetHyperlink(row.link)
    else
        GameTooltip:SetText(row.cells[current.columns[1].key] or "")
    end
    if current.OnRowTooltip then FA.SafeCall(current.OnRowTooltip, current, row, GameTooltip) end
    GameTooltip:Show()
end

--- The optional bar under the table (see `footer` in Core.lua's module contract).
local function RefreshFooter()
    local footer = current.footer
    if not footer or (footer.IsShown and not footer.IsShown(current)) then
        footerText:Hide()
        footerButton:Hide()
        footerInput:Hide()
        footerLabel:Hide()
        return
    end
    footerText:SetText(footer.GetText and footer.GetText(current) or "")
    footerText:Show()
    local button = footer.button
    if button then
        footerButton:SetText(button.GetLabel and button.GetLabel(current) or button.label or "Go")
        if not button.IsEnabled or button.IsEnabled(current) then footerButton:Enable() else footerButton:Disable() end
        footerButton:Show()
    else
        footerButton:Hide()
    end
    local input = footer.input
    if input then
        footerLabel:SetText(input.label or "")
        footerLabel:Show()
        if not footerInput.editing then footerInput:SetText(input.Get(current) or "") end
        footerInput:Show()
    else
        footerLabel:Hide()
        footerInput:Hide()
    end
end

function UI:Refresh()
    if not frame or not frame:IsShown() or not current then return end
    FA.SafeCall(RefreshFooter)
    local rows = Rows()
    local maxOffset = math.max(0, #rows - VISIBLE_ROWS)
    if offset > maxOffset then offset = maxOffset end

    slider.updating = true
    slider:SetMinMaxValues(0, maxOffset)
    slider:SetValue(offset)
    slider.updating = false
    if maxOffset > 0 then slider:Show() else slider:Hide() end

    for i = 1, VISIBLE_ROWS do
        local rowFrame = rowFrames[i]
        local row = rows[offset + i]
        rowFrame.row = row
        if row then
            for c, column in ipairs(current.columns) do
                rowFrame.cells[c]:SetText(row.cells[column.key] or "")
            end
            if current.action then
                rowFrame.action:SetText(current.action.label or "Go")   -- a module may change it
                rowFrame.action:Show()
            else
                rowFrame.action:Hide()
            end
            rowFrame:Show()
        else
            rowFrame:Hide()
        end
    end

    if #rows == 0 then
        if FA.Scanner.scanning then
            emptyText:SetText(FA.Scanner.status or "Scanning...")
        else
            emptyText:SetText(current.empty or "Nothing to show.")
        end
        emptyText:Show()
    else
        emptyText:Hide()
    end
    summaryText:SetText(current.summary or "")
end

local function Scroll(delta)
    local maxOffset = math.max(0, #Rows() - VISIBLE_ROWS)
    offset = math.max(0, math.min(maxOffset, offset - delta * 3))
    UI:Refresh()
end

--- Lays out headers, cells and option checkboxes for the selected module.
local function ApplyLayout()
    local x = PAD
    for c = 1, math.max(#headers, #current.columns) do
        local column = current.columns[c]
        local header = headers[c]
        if column then
            if not header then
                header = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                headers[c] = header
            end
            header:ClearAllPoints()
            header:SetPoint("TOPLEFT", frame, "TOPLEFT", x, -92)
            header:SetWidth(column.width)
            header:SetJustifyH(column.align or "LEFT")
            header:SetText(column.title)
            header:Show()
        elseif header then
            header:Hide()
        end
        for i = 1, VISIBLE_ROWS do
            local rowFrame = rowFrames[i]
            local cell = rowFrame.cells[c]
            if column then
                if not cell then
                    cell = rowFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                    cell:SetHeight(ROW_HEIGHT)
                    if cell.SetWordWrap then cell:SetWordWrap(false) end
                    rowFrame.cells[c] = cell
                end
                cell:ClearAllPoints()
                cell:SetPoint("LEFT", rowFrame, "LEFT", x - PAD, 0)
                cell:SetWidth(column.width)
                cell:SetJustifyH(column.align or "LEFT")
                cell:Show()
            elseif cell then
                cell:SetText("")
                cell:Hide()
            end
        end
        if column then x = x + column.width + 6 end
    end

    for i = 1, VISIBLE_ROWS do
        local button = rowFrames[i].action
        if current.action then button:SetText(current.action.label or "Go") end
    end

    local cx = PAD
    for c = 1, math.max(#checks, #current.controls) do
        local control = current.controls[c]
        local check = checks[c]
        if control then
            if not check then
                check = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
                check:SetWidth(24)
                check:SetHeight(24)
                check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                check.label:SetPoint("LEFT", check, "RIGHT", 2, 0)
                check:SetScript("OnClick", function(self)
                    FA:SetSetting(current, self.control.key, self:GetChecked() and true or false)
                end)
                check:SetScript("OnEnter", function(self)
                    if not self.control.tooltip then return end
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(self.control.label)
                    GameTooltip:AddLine(self.control.tooltip, 1, 1, 1, true)
                    GameTooltip:Show()
                end)
                check:SetScript("OnLeave", function() GameTooltip:Hide() end)
                checks[c] = check
            end
            check.control = control
            check.label:SetText(control.label)
            check:ClearAllPoints()
            check:SetPoint("TOPLEFT", frame, "TOPLEFT", cx, -62)
            check:SetChecked(current.settings[control.key] and true or false)
            check:Show()
            cx = cx + 30 + check.label:GetStringWidth() + 16
        elseif check then
            check:Hide()
        end
    end
end

function UI:Select(key)
    local def = FA.modules[key] or FA.moduleList[1]
    if not def then return end
    current = def
    offset = 0
    FA.db.window.tab = def.key
    for _, tab in ipairs(tabs) do
        if tab.key == def.key then tab:LockHighlight() else tab:UnlockHighlight() end
    end
    ApplyLayout()
    if def.OnShow then FA.SafeCall(def.OnShow, def) end
    self:Refresh()
end

-------------------------------------------------------------------------------
-- Building the window
-------------------------------------------------------------------------------

local function UpdateScanButton()
    if not scanButton then return end
    local scanner = FA.Scanner
    if scanner.scanning then
        scanButton:SetText("Stop")
        scanButton:Enable()
    else
        scanButton:SetText("Scan")
        if scanner.atAuctionHouse and scanner:CooldownLeft() == 0 then
            scanButton:Enable()
        else
            scanButton:Disable()
        end
    end
end

local function SetStatus(text, fraction)
    if not statusText then return end
    statusText:SetText(text or "")
    if fraction then
        statusBar:SetValue(fraction)
        statusBar:Show()
    else
        statusBar:Hide()
    end
end

local function ShowError(err)
    if not errorText then return end
    if err then
        errorText:SetText("|cffff4040Addon error:|r " .. err)
        errorText:Show()
        hintText:Hide()
    else
        errorText:Hide()
        hintText:Show()
    end
end

--- Once a second while the window is open: count down to the next allowed scan.
local function Tick()
    if not frame or not frame:IsShown() then return end
    local scanner = FA.Scanner
    if scanner.scanning then return end
    local left = scanner:CooldownLeft()
    if left > 0 then
        local text = string.format("Next full scan allowed in %d:%02d.", math.floor(left / 60), left % 60)
        if scanner.lastScan then
            text = string.format("Last scan: %d auctions. ", #scanner.auctions) .. text
        end
        SetStatus(text, nil)
    elseif frame.wasOnCooldown then
        SetStatus(scanner.atAuctionHouse and "Ready. Press Scan." or "Scan is ready. Open the auction house.", nil)
    end
    frame.wasOnCooldown = left > 0
    UpdateScanButton()
end

local function Build()
    if frame then return end
    frame = CreateFrame("Frame", "ForeverAuctionFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    frame:SetWidth(WIDTH)
    frame:SetHeight(110 + VISIBLE_ROWS * ROW_HEIGHT + 62 + FOOTER_HEIGHT)
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint(1)
        FA.db.window.pos = { point, relPoint, x, y }
    end)
    Backdrop(frame)
    local pos = FA.db.window.pos
    if pos then
        frame:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    elseif AuctionHouseFrame then
        frame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 12, 0)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 200, 0)
    end
    frame:Hide()
    table.insert(UISpecialFrames, "ForeverAuctionFrame")   -- Escape closes it

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -12)
    title:SetText("Forever Auction")

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)

    scanButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    scanButton:SetWidth(70)
    scanButton:SetHeight(22)
    scanButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -34, -9)
    scanButton:SetScript("OnClick", function()
        if FA.Scanner.scanning then FA.Scanner:Stop() else FA.Scanner:Start() end
        UpdateScanButton()
    end)
    scanButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        GameTooltip:SetText("Scan the auction house")
        GameTooltip:AddLine("Reads every auction. The game allows this once every 15 minutes.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    scanButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

    statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    statusText:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -116, -8)
    statusText:SetWidth(WIDTH - 300)
    statusText:SetHeight(28)
    statusText:SetJustifyH("RIGHT")
    if statusText.SetWordWrap then statusText:SetWordWrap(true) end

    statusBar = CreateFrame("StatusBar", nil, frame)
    statusBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, -70)
    statusBar:SetWidth(240)
    statusBar:SetHeight(10)
    statusBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    statusBar:SetStatusBarColor(0.2, 0.8, 0.2)
    statusBar:SetMinMaxValues(0, 1)
    statusBar:SetValue(0)
    local barBack = statusBar:CreateTexture(nil, "BACKGROUND")
    barBack:SetAllPoints(statusBar)
    barBack:SetColorTexture(0, 0, 0, 0.6)
    statusBar:Hide()
    SetStatus(FA.Scanner.status or "Open the auction house and press Scan.", FA.Scanner.fraction)

    -- Module tabs
    local tx = PAD
    for _, def in ipairs(FA.moduleList) do
        local tab = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
        tab.key = def.key
        tab:SetHeight(22)
        tab:SetText(def.title)
        tab:SetWidth(math.max(80, tab:GetFontString():GetStringWidth() + 22))
        tab:SetPoint("TOPLEFT", frame, "TOPLEFT", tx, -38)
        tab:SetScript("OnClick", function(self) UI:Select(self.key) end)
        tabs[#tabs + 1] = tab
        tx = tx + tab:GetWidth() + 4
    end

    -- Rows
    for i = 1, VISIBLE_ROWS do
        local rowFrame = CreateFrame("Button", nil, frame)
        rowFrame:SetHeight(ROW_HEIGHT)
        rowFrame:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -108 - (i - 1) * ROW_HEIGHT)
        rowFrame:SetPoint("RIGHT", frame, "RIGHT", -28, 0)
        rowFrame.cells = {}
        local highlight = rowFrame:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints(rowFrame)
        highlight:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        highlight:SetBlendMode("ADD")
        if i % 2 == 0 then
            local stripe = rowFrame:CreateTexture(nil, "BACKGROUND")
            stripe:SetAllPoints(rowFrame)
            stripe:SetColorTexture(1, 1, 1, 0.04)
        end
        rowFrame:SetScript("OnEnter", ShowRowTooltip)
        rowFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)
        rowFrame:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        rowFrame:SetScript("OnClick", function(self, button)
            if not self.row then return end
            if button == "RightButton" then
                if current.OnRowRightClick then FA.SafeCall(current.OnRowRightClick, current, self.row) end
            elseif IsModifiedClick and IsModifiedClick("CHATLINK") and self.row.link and ChatEdit_InsertLink then
                ChatEdit_InsertLink(self.row.link)
            elseif current.OnRowClick then
                FA.SafeCall(current.OnRowClick, current, self.row)
            end
        end)

        local action = CreateFrame("Button", nil, rowFrame, "UIPanelButtonTemplate")
        action:SetWidth(ACTION_WIDTH)
        action:SetHeight(ROW_HEIGHT - 2)
        action:SetPoint("RIGHT", rowFrame, "RIGHT", 0, 0)
        action:SetScript("OnClick", function()
            if rowFrame.row and current.action and current.action.OnClick then
                FA.SafeCall(current.action.OnClick, current, rowFrame.row)
            end
        end)
        rowFrame.action = action
        rowFrames[i] = rowFrame
    end

    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function(_, delta) Scroll(delta) end)

    slider = CreateFrame("Slider", nil, frame)
    slider:SetOrientation("VERTICAL")
    slider:SetWidth(14)
    slider:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -108)
    slider:SetHeight(VISIBLE_ROWS * ROW_HEIGHT)
    slider:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
    slider:SetMinMaxValues(0, 0)
    slider:SetValueStep(1)
    slider:SetValue(0)
    local track = slider:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints(slider)
    track:SetColorTexture(0, 0, 0, 0.4)
    slider:SetScript("OnValueChanged", function(self, value)
        if self.updating then return end
        offset = math.floor(value + 0.5)
        UI:Refresh()
    end)

    emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    emptyText:SetPoint("TOP", frame, "TOP", 0, -108 - 5 * ROW_HEIGHT)
    emptyText:SetWidth(WIDTH - 80)

    summaryText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    summaryText:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, 12)
    summaryText:SetWidth(WIDTH - 2 * PAD)
    summaryText:SetJustifyH("LEFT")
    if summaryText.SetWordWrap then summaryText:SetWordWrap(true) end

    -- Footer bar: [text ...............] [label [input]] [button]
    footerButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    footerButton:SetWidth(150)
    footerButton:SetHeight(22)
    footerButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -PAD, 62)
    footerButton:SetScript("OnClick", function()
        -- Runs inside the click itself: the game only lets a real click buy an auction.
        local button = current and current.footer and current.footer.button
        if button and button.OnClick then FA.SafeCall(button.OnClick, current) end
    end)

    footerInput = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
    footerInput:SetWidth(44)
    footerInput:SetHeight(20)
    footerInput:SetPoint("RIGHT", footerButton, "LEFT", -12, 0)
    footerInput:SetAutoFocus(false)
    footerInput:SetMaxLetters(7)
    local function CommitInput(self)
        self.editing = false
        local input = current and current.footer and current.footer.input
        if input and input.Set then FA.SafeCall(input.Set, current, self:GetText() or "") end
        UI:Refresh()
    end
    footerInput:SetScript("OnEditFocusGained", function(self) self.editing = true end)
    footerInput:SetScript("OnEditFocusLost", CommitInput)
    footerInput:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    footerInput:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

    footerLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footerLabel:SetPoint("RIGHT", footerInput, "LEFT", -8, 0)

    footerText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footerText:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, 62)
    footerText:SetWidth(WIDTH - 2 * PAD - 150 - 12 - 44 - 8 - 120)
    footerText:SetHeight(22)
    footerText:SetJustifyH("LEFT")
    if footerText.SetWordWrap then footerText:SetWordWrap(true) end

    hintText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hintText:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -PAD, 44)
    hintText:SetText("/fah to open   -   shift-click a row to link the item")

    errorText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    errorText:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, 44)
    errorText:SetWidth(WIDTH - 2 * PAD)
    errorText:SetJustifyH("LEFT")
    errorText:Hide()
    if FA.lastError then ShowError(FA.lastError) end

    if C_Timer.NewTicker then C_Timer.NewTicker(1, Tick) end

    frame:SetScript("OnShow", function()
        UpdateScanButton()
        UI:Select(FA.db.window.tab)
    end)
end

function UI:Show()
    Build()
    frame:Show()
end

function UI:Toggle()
    Build()
    if frame:IsShown() then frame:Hide() else frame:Show() end
end

-------------------------------------------------------------------------------
-- Button on the auction house window
-------------------------------------------------------------------------------

local ahButton

local function AddAuctionHouseButton()
    local parent = AuctionHouseFrame or AuctionFrame
    if ahButton or not parent then return end
    ahButton = CreateFrame("Button", "ForeverAuctionToggleButton", parent, "UIPanelButtonTemplate")
    ahButton:SetWidth(130)
    ahButton:SetHeight(22)
    ahButton:SetText("Forever Auction")
    ahButton:SetPoint("TOPRIGHT", parent, "BOTTOMRIGHT", -4, -2)
    ahButton:SetScript("OnClick", function() UI:Toggle() end)
end

-------------------------------------------------------------------------------
-- Wiring
-------------------------------------------------------------------------------

FA:On("TOGGLE_WINDOW", function() UI:Toggle() end)

FA:On("ROWS_CHANGED", function(key)
    if current and current.key == key then UI:Refresh() end
end)

FA:On("SCAN_STATUS", function(text, fraction)
    SetStatus(text, fraction)
    UpdateScanButton()
    if FA.Scanner.scanning then UI:Refresh() end
end)

FA:On("SCAN_START", function()
    ShowError(nil)
    UpdateScanButton()
end)
FA:On("SCAN_COMPLETE", UpdateScanButton)
FA:On("SCAN_ABORTED", function()
    UpdateScanButton()
    UI:Refresh()
end)
FA:On("ERROR", ShowError)
FA:On("BUYER", function() UI:Refresh() end)

FA:On("AUCTION_HOUSE", function(open)
    if open then
        AddAuctionHouseButton()
        if FA.db.window.openWithAuctionHouse ~= false then UI:Show() end
    end
    UpdateScanButton()
end)
