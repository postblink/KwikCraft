local addonName, addon = ...
addon.name = addonName or "KwikCraft"

local BADGE_LABELS = {
    SKILL_UP        = "|cffc9a96eSKILL|r",
    OWNED_CRAFT     = "|cff88ccffMATS|r",
    PROFIT_CRAFT    = "|cff88ad91MARGIN|r",
    CONVERSION_FLIP = "|cff86aeb0TRADE|r",
    DISENCHANT_EV   = "|cffb49bb5SALVAGE|r",
    RESALE          = "|cffd8c27aSNIPE|r",
    HOLD            = "|cff6fd89cHOLD|r",
    VENDOR          = "|cffe8e0c8VENDOR|r",
}

local STRIPE_COLORS = {
    SKILL_UP        = { r = 0.79, g = 0.66, b = 0.43 },
    PROFIT_CRAFT    = { r = 0.48, g = 0.72, b = 0.56 },
    CONVERSION_FLIP = { r = 0.46, g = 0.69, b = 0.73 },
    DISENCHANT_EV   = { r = 0.72, g = 0.58, b = 0.78 },
    RESALE          = { r = 0.90, g = 0.76, b = 0.35 },
    HOLD            = { r = 0.40, g = 0.82, b = 0.58 },
    VENDOR          = { r = 0.91, g = 0.88, b = 0.78 },
}

local BUCKET_DEFS = {
    { key = "ALL",   label = "All" },
    { key = "SELL",  label = "Sell" },
    { key = "BUY",   label = "Buy" },
    { key = "CRAFT", label = "Craft" },
}

local BUCKET_BADGES = {
    SELL  = "|cff6fd89c[SELL]|r",
    BUY   = "|cffd8c27a[BUY]|r",
    CRAFT = "|cff88ad91[CRAFT]|r",
}

local BANNER_COLORS = {
    NEED_PROF_SYNC  = { r = 0.83, g = 0.66, b = 0.43 },
    READY_TO_SCAN   = { r = 0.55, g = 0.73, b = 0.72 },
    SCANNING_BATCH  = { r = 0.82, g = 0.72, b = 0.49 },
    SCAN_NEXT_BATCH = { r = 0.82, g = 0.72, b = 0.49 },
    TASKS_READY     = { r = 0.55, g = 0.70, b = 0.59 },
}

local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
local PANEL_INSET, SCROLL_GUTTER = 14, 12
local TAB_TOP, TAB_HEIGHT = 115, 27
local CARD_TOP = TAB_TOP + TAB_HEIGHT + 8
local CARD_HEIGHT, CARD_GAP, DECISION_HEIGHT = 57, 4, 20
local MAX_MATERIALS, MATERIAL_HEIGHT = 5, 21
local FOOTER = 31

local DEFAULT_BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 8,
    edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

local function ApplyDarkStyle(frame, bgR, bgG, bgB, bgA, borderR, borderG, borderB, borderA, useTooltipEdge)
    if useTooltipEdge and frame.SetBackdrop then
        frame:SetBackdrop(DEFAULT_BACKDROP)
        frame:SetBackdropColor(bgR, bgG, bgB, bgA)
        frame:SetBackdropBorderColor(borderR, borderG, borderB, borderA)
    else
        if not frame.surfaceFill then
            frame.surfaceEdge = frame:CreateTexture(nil, "BACKGROUND", nil, -2)
            frame.surfaceEdge:SetAllPoints(frame)
            frame.surfaceFill = frame:CreateTexture(nil, "BACKGROUND", nil, -1)
            frame.surfaceFill:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
            frame.surfaceFill:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
        end
        frame.surfaceEdge:SetColorTexture(borderR, borderG, borderB, borderA)
        frame.surfaceFill:SetColorTexture(bgR, bgG, bgB, bgA)
    end
end

-- Flat button palette: idle, hover, disabled; "accent" is the primary action, "selected" an active tab
local FLAT_STYLES = {
    buy = { bg = { 0.45, 0.075, 0.045 }, edge = { 0.90, 0.58, 0.26 }, text = { 1, 0.91, 0.67 } },
    normal   = { bg = { 0.110, 0.115, 0.100 }, edge = { 0.30, 0.28, 0.22 }, text = { 0.88, 0.85, 0.78 } },
    accent   = { bg = { 0.300, 0.235, 0.090 }, edge = { 0.78, 0.62, 0.28 }, text = { 1.00, 0.90, 0.62 } },
    selected = { bg = { 0.185, 0.165, 0.105 }, edge = { 0.85, 0.70, 0.35 }, text = { 1.00, 0.86, 0.45 } },
}
local FLAT_HOVER_LIFT = 0.06
local FLAT_DISABLED = { bg = { 0.075, 0.078, 0.070 }, edge = { 0.20, 0.20, 0.18 }, text = { 0.63, 0.61, 0.56 } }

-- Fix both axes: wrapped content can never move the next row or enter a neighbouring lane.
local function TextLane(parent, font, left, right, top, height, lines, justify)
    local text = parent:CreateFontString(nil, "OVERLAY", font)
    text:SetPoint("TOPLEFT", parent, "TOPLEFT", left, -top)
    text:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -right, -top)
    text:SetHeight(height)
    text:SetJustifyH(justify or "LEFT")
    text:SetJustifyV("TOP")
    if text.SetWordWrap then text:SetWordWrap(lines > 1) end
    if text.SetMaxLines then text:SetMaxLines(lines) end
    return text
end

-- KwikCraft uses native fonts and textures, including the same density as the AH ledger.
local function Face(text, size)
    text:SetFont(size < 14 and "Fonts\\ARIALN.TTF" or "Fonts\\FRIZQT__.TTF", size, "")
    text:SetShadowColor(0, 0, 0, 0.95)
    text:SetShadowOffset(1, -1)
    text:SetJustifyV("MIDDLE")
    return text
end

local function Lane(parent, left, right, y, height, size, justify)
    return Face(TextLane(parent, "GameFontHighlight", left, right, y, height, 1, justify), size)
end

local function Visible(region, show)
    if show then region:Show() else region:Hide() end
end

local function Divider(parent, left, right, top)
    local line = parent:CreateTexture(nil, "BORDER")
    line:SetPoint("TOPLEFT", parent, "TOPLEFT", left, -top)
    line:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -right, -top)
    line:SetHeight(1)
    line:SetColorTexture(0.34, 0.27, 0.18, 1)
end

local function ShowButtonTooltip(btn)
    local text = btn.tooltipText
    if type(text) == "function" then text = text() end
    if not text or not GameTooltip or not GameTooltip.SetOwner then return end
    GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
    if GameTooltip.ClearLines then GameTooltip:ClearLines() end
    GameTooltip:SetText(text, 1, 1, 1, 1)
    GameTooltip:Show()
end

local function HideButtonTooltip(btn)
    if GameTooltip and GameTooltip.Hide and GameTooltip.IsOwned and GameTooltip:IsOwned(btn) then
        GameTooltip:Hide()
    end
end

local function PaintFlatButton(btn)
    if not btn or not btn.isFlat then
        return
    end
    local style = FLAT_STYLES[btn.flatStyle or "normal"] or FLAT_STYLES.normal
    if btn.enabled == false then
        style = FLAT_DISABLED
    end
    local lift = (btn.hovered and btn.enabled ~= false) and FLAT_HOVER_LIFT or 0
    local edgeLift = lift > 0 and 0.25 or 0
    ApplyDarkStyle(btn, style.bg[1] + lift, style.bg[2] + lift, style.bg[3] + lift, 0.98,
        math.min(1, style.edge[1] + edgeLift), math.min(1, style.edge[2] + edgeLift),
        math.min(1, style.edge[3] + edgeLift), 1.0, false)
    if btn.label and btn.label.SetTextColor then
        btn.label:SetTextColor(style.text[1], style.text[2], style.text[3])
    end
end

-- A flat, dark native button: 1px border, hover lift, dimmed when disabled. SetText works as on
-- any Button because the label is its font string.
local function CreateFlatButton(parent, name, width, height, text, style)
    local btn = CreateFrame("Button", name, parent)
    btn:SetSize(width, height)
    btn:RegisterForClicks("LeftButtonUp")
    btn.isFlat = true
    btn.flatStyle = style or "normal"
    btn.enabled = true

    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("CENTER", btn, "CENTER", 0, 0)
    label:SetWidth(width - 6)
    if label.SetWordWrap then label:SetWordWrap(false) end
    if label.SetMaxLines then label:SetMaxLines(1) end
    btn.label = label
    if btn.SetFontString then
        btn:SetFontString(label)
    end
    btn:SetText(text or "")
    btn:SetScript("OnEnter", function(self)
        self.hovered = true
        PaintFlatButton(self)
        ShowButtonTooltip(self)
    end)
    btn:SetScript("OnLeave", function(self)
        self.hovered = nil
        PaintFlatButton(self)
        HideButtonTooltip(self)
    end)
    btn:SetScript("OnHide", function(self)
        self.hovered = nil
        HideButtonTooltip(self)
    end)
    PaintFlatButton(btn)
    return btn
end

local function SetFlatStyle(btn, style)
    if btn and btn.flatStyle ~= style then
        btn.flatStyle = style
        PaintFlatButton(btn)
    end
end

local function SetButtonEnabled(btn, enabled)
    if not btn then
        return
    end
    btn.enabled = (enabled == true)
    if btn.SetEnabled then
        btn:SetEnabled(btn.enabled)
    end
    if btn.enabled then
        if btn.Enable then
            btn:Enable()
        end
    else
        if btn.Disable then
            btn:Disable()
        end
    end
    PaintFlatButton(btn)
end

-- Resolve an item's icon texture path or ID, falling back to the question mark icon
function addon:GetTaskIconTexture(task)
    local itemID = task and (task.outputItemID or task.targetItemID)
    if itemID and itemID > 0 then
        if GetItemIcon then
            local ok, icon = pcall(GetItemIcon, itemID)
            if ok and icon then
                return icon
            end
        end
        if C_Item and C_Item.GetItemIconByID then
            local ok, icon = pcall(C_Item.GetItemIconByID, itemID)
            if ok and icon then
                return icon
            end
        end
        if GetItemInfo then
            local ok, _, _, _, _, _, _, _, _, _, icon = pcall(GetItemInfo, itemID)
            if ok and icon then
                return icon
            end
        end
    end
    return FALLBACK_ICON
end

-- Keep the market snapshot separate from the optional purse plan in the dashboard.
local function GetHeaderRows(self, purse)
    local fresh, stale, oldest = self:GetPriceFreshnessSummary()
    local pricePart
    if fresh > 0 then
        pricePart = string.format("Prices: %d (%s)", fresh, self:FormatAge(oldest))
    elseif stale > 0 then
        pricePart = string.format("Prices: 0 fresh (%d stale)", stale)
    else
        pricePart = "Prices: 0"
    end
    local gold = (GetMoney and GetMoney()) or 0
    local goldPart = "Gold: " .. self:FormatGold(gold)
    local heldUnits, heldItems = 0, 0
    if self.GetResaleHoldings then
        for _, h in pairs(self:GetResaleHoldings()) do
            if h and (h.qty or 0) > 0 then
                heldItems = heldItems + 1
                heldUnits = heldUnits + h.qty
            end
        end
    end
    local holdPart = (heldUnits > 0)
        and string.format("Held: %dx (%d)", heldUnits, heldItems)
        or "Held: 0"
    local market = table.concat({ pricePart, goldPart, holdPart }, "  |  ")
    local parts = {}

    if purse and (purse.committed > 0 or purse.waiting > 0) then
        local waitNote = (purse.waiting > 0) and string.format(" (+%d waiting)", purse.waiting) or ""
        tinsert(parts, string.format("Plan: %s, %s free%s",
            self:FormatGold(purse.committed), self:FormatGold(purse.free), waitNote))
    end
    local dear = (self.CountOutOfReach and self:CountOutOfReach()) or 0
    if dear > 0 then
        tinsert(parts, string.format("%d buy%s out of reach", dear, dear == 1 and "" or "s"))
    end
    return market, table.concat(parts, "  |  "), fresh > 0 and oldest or nil
end

function addon:GetHeaderSummaryText()
    local market, purse = GetHeaderRows(self, self:PlanPurse())
    return purse == "" and market or (market .. "  |  " .. purse)
end

local function IsKnownNumber(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

-- Keep every copper on the purchase button, including uneven tier totals.
local function Coin(amount)
    if not IsKnownNumber(amount) then return "unknown" end
    local n = math.floor(math.abs(amount) + 0.5)
    local parts = {}
    if n >= 10000 then tinsert(parts, math.floor(n / 10000) .. "g") end
    if n % 10000 >= 100 then tinsert(parts, math.floor(n / 100) % 100 .. "s") end
    if n % 100 > 0 or n == 0 then tinsert(parts, n % 100 .. "c") end
    return (amount < 0 and "-" or "") .. table.concat(parts, " ")
end

-- A price and the identity of the offer must both match the last painted action.
local function PurchaseOffer(task, stage)
    if stage ~= 2 then return end
    local proxy = task.ownedBuyProxy or task
    local q = addon.pendingCommodityPurchase
    if q and q.task == proxy and q.stage == "QUOTED" then
        if addon:GetCommodityQuoteAge(q) and q.itemID == proxy.targetItemID and q.maxUnitBuy == proxy.maxUnitBuy
            and q.qty <= (proxy.needQty or 0) then
            return "Buy " .. q.qty .. " for " .. Coin(q.quotedTotal), q
        end
    elseif proxy.isNonCommodity and addon:GetListingAge(proxy)
        and not proxy.isVerifying and proxy.bestAuctionID and proxy.bestBuyoutAmount and proxy.bestAuctionQty
        and proxy.bestAuctionQty <= (proxy.needQty or 0) then
        return "Buy " .. proxy.bestAuctionQty .. " for " .. Coin(proxy.bestBuyoutAmount), proxy.bestAuctionID
    end
end

local function DisplayROI(task)
    if task.batchNetProfit and task.batchCost and task.batchCost > 0 then
        return task.batchNetProfit / task.batchCost
    end
    return task.roi or 0
end
local function ProjectBatchMargin(task, active, cost)
    local crafts, baseline = task.batchCrafts, task.batchNetProfit
    if not cost or not IsKnownNumber(crafts) or crafts < 1 or crafts ~= math.floor(crafts)
        or not IsKnownNumber(task.netProfit) or not IsKnownNumber(baseline)
        or not IsKnownNumber(task.totalReagentCost) or task.totalReagentCost <= 0 then return end
    for _, line in ipairs(task.shoppingList) do
        if not IsKnownNumber(line.count) or line.count <= 0 or not IsKnownNumber(line.unitPrice) or line.unitPrice <= 0
            or line.requiredQty ~= math.ceil(line.count * crafts - 1e-9) or not IsKnownNumber(line.needQty)
            or line.needQty < 0 or line.needQty > line.requiredQty or line.needQty ~= math.floor(line.needQty) then
            return
        end
    end
    -- Keep held inputs and all other plan prices in the original margin. The buy may round up
    -- a fractional intermediate requirement; do not credit that extra unit against the baseline.
    if task.plannedFloor then return addon:BatchProjection(task, active, active.needQty, cost) end
    local nominalMissing = math.max(0, active.count * crafts - (active.requiredQty - active.needQty))
    local projected = baseline + nominalMissing * active.unitPrice - cost
    return IsKnownNumber(projected) and projected or nil
end

local function WaitingForMaterialMail(task)
    return task.taskType ~= addon.TASK_TYPES.RESALE and (task.mailQty or 0) > 0
        and task.canBuyMaterial ~= true
end

local function WaitingForBank(task)
    return task.bankQty and not task.canBuyMaterial and not task.readyToCraft
end

local function WaitingForVendor(task)
    return task.vendorLine and not task.canBuyMaterial and not task.readyToCraft
end

-- Only request item data for displayed materials, never the whole scan pool.
local pendingNames = {}
local function MaterialName(id, hint)
    if addon:IsItemLabel(hint) then return hint end
    if type(id) ~= "number" or id <= 0 then return hint or "Item" end
    local name = addon:GetItemName(id)
    if addon:IsItemLabel(name) then return name end
    if not pendingNames[id] then
        pendingNames[id] = true
        if C_Item and C_Item.RequestLoadItemDataByID then
            pcall(C_Item.RequestLoadItemDataByID, id)
        end
    end
    return name
end

local function VendorInstruction(line, prefix)
    return string.format("%s: %dx %s", prefix or "Vendor", line.vendorQty, MaterialName(line.itemID, line.name))
end

local function FormatInspectedReagentLines(task, stage)
    if stage ~= 2 or not addon.directorFrame or addon.directorFrame.selectedTask ~= task
        or task.readyToCraft or WaitingForMaterialMail(task) or WaitingForBank(task) then return end
    local purchaseStage = addon:GetPurchaseStage(task)
    if purchaseStage and purchaseStage ~= "QUOTED" then return end
    local proxy, line = task, task.shoppingList and task.shoppingList[task.shoppingIndex or 1]
    if task.ownedMaterials then
        proxy = task.ownedBuyProxy
        line = task.ownedBuyLine
        if not proxy or line ~= proxy.ownedLine then return end
    end
    if not line or line.itemID ~= proxy.targetItemID then return end
    if proxy.isVerifying or proxy.isNonCommodity then return end
    local total, age, source = addon:GetInspectedReagentCost(proxy, line.needQty)
    local label = total and string.format("%s: %dx = %s (%s%s) [%s]",
        source, line.needQty, addon:FormatGold(total), source == "Indicative" and "AH " or "",
        addon:FormatAge(age), MaterialName(line.itemID, line.name)) or "Exact line cost: unknown"
    if not total and purchaseStage == "QUOTED" then
        local quote = addon.pendingCommodityPurchase
        if quote and IsKnownNumber(line.needQty) and IsKnownNumber(quote.qty) and quote.qty < line.needQty then
            local partial, partialAge, partialSource = addon:GetInspectedReagentCost(proxy, quote.qty)
            if partialSource == "Server quote" then
                label = string.format("Partial quote: %dx = %s (%s) [%s]",
                    quote.qty, addon:FormatGold(partial), addon:FormatAge(partialAge),
                    MaterialName(line.itemID, line.name))
                age = partialAge
            end
        end
    end
    if task.ownedMaterials then return label, "Limit: " .. addon:FormatGold(proxy.maxUnitBuy) .. " each", age end
    local margin = ProjectBatchMargin(task, line, total)
    return label, "Projected batch margin: " .. (margin and addon:FormatGold(margin) or "unknown"), age
end

-- Format the two-line explicit instruction for a Task Card
local function FormatTaskCardLines(task, stage)
    if task.restockHeld then
        return string.format("%dx in bags. Sell existing stock first.", task.outputInBags),
            "No additional batch recommended."
    end
    local quoteAge
    if addon:GetPurchaseStage(task) == "QUOTED" then
        quoteAge = addon:GetCommodityQuoteAge(addon.pendingCommodityPurchase)
        if not quoteAge then return "Quote expired", "Recheck to get a new quote; margin unknown" end
    end
    local listing = task.ownedBuyProxy or task
    if stage == 2 and listing.isNonCommodity and not listing.isVerifying and listing.verifiedAt
        and not addon:GetPurchaseStage(task) then
        local age = addon:GetListingAge(listing)
        if not age then return "Listing expired", "Check the current price again." end
        if not listing.bestAuctionID then return "No eligible listing", "Check again later." end
        return string.format("Listing: %dx %s", listing.bestAuctionQty, listing.targetItemName or "item"),
            "Stack total: " .. Coin(listing.bestBuyoutAmount) .. "  /  " .. addon:FormatAge(age), age
    end
    local inspected, projected, age = FormatInspectedReagentLines(task, stage)
    if inspected then return inspected, projected, age or quoteAge end
    if WaitingForMaterialMail(task) then
        if task.unseenDelivery then
            return string.format("Check mail for %dx purchased materials", task.mailQty), "Collect normally."
        end
        return string.format("Collect %dx purchased materials from mail", task.mailQty), "Use the normal inbox."
    end
    if WaitingForBank(task) then
        return string.format("Get %dx from your bank", task.bankQty), "Crafting requires the materials in your bags."
    end
    if WaitingForVendor(task) then
        return VendorInstruction(task.vendorLine, "Get from vendor"), "Buy manually; stock and discounts unverified."
    end
    if task.ownedMaterials then
        local proxy = task.ownedBuyProxy
        local purchaseStage = addon:GetPurchaseStage(task)
        if purchaseStage == "QUOTING" then return "Requesting a quote...", "Await the server" end
        if purchaseStage == "QUOTED" then
            return "Quote: " .. addon:FormatGold(addon.pendingCommodityPurchase.quotedTotal) .. " - review total",
                "No purchase until confirmation", quoteAge
        end
        if purchaseStage then return "Waiting for server...", "No new purchase until it answers" end
        if proxy and stage == 2 then
            if proxy.isVerifying then return "Checking live listings...", "Waiting for results" end
            return string.format("%dx available at or below %s", proxy.verifiedCheapQty or 0,
                addon:FormatGold(proxy.maxUnitBuy)), "Use Get Quote for the exact total"
        end
        local firstMissing = task.ownedBuyLine
        local step = firstMissing and string.format("Missing %dx %s", firstMissing.needQty,
            MaterialName(firstMissing.itemID, firstMissing.name))
            or "Ready: open profession and craft"
        local cash = task.cashNeeded and addon:FormatGold(task.cashNeeded) or "unknown"
        local mats = task.materialValue and addon:FormatGold(task.materialValue) or "unknown"
        return step, task.mailQty and (tostring(task.mailQty) .. " materials awaiting mail")
            or (task.vendorLine and VendorInstruction(task.vendorLine))
            or ("Cash: " .. cash .. " | Materials: " .. mats)
    end
    local maxBuyStr = addon:FormatGold(task.maxUnitBuy or 0)
    local netProfitVal = task.batchNetProfit or task.netProfit or 0
    local netSign = (netProfitVal >= 0) and "+" or ""
    local netStr = netSign .. addon:FormatGold(netProfitVal)

    local stepTag = ""
    if task.shoppingTotal and task.shoppingTotal > 1 then
        stepTag = string.format(" (%d/%d)", task.shoppingIndex or 1, task.shoppingTotal)
    end

    local targetName = MaterialName(task.targetItemID, task.targetItemName or task.outputName or task.recipeName)
    local isResale = (task.taskType == addon.TASK_TYPES.RESALE)
    local purchaseStage = addon.GetPurchaseStage and addon:GetPurchaseStage(task)
    local pendingBuy = addon.pendingCommodityPurchase
    local line1
    if purchaseStage == "QUOTING" then
        line1 = string.format("1%s. Asking the server for a quote on [%s]...", stepTag, targetName)
    elseif purchaseStage == "QUOTED" then
        line1 = string.format("Server quote%s: |cffffd700%s for %dx|r%s",
            stepTag, addon:FormatGold(pendingBuy.quotedTotal or 0), pendingBuy.qty or 0,
            isResale and "" or (" [" .. targetName .. "]"))
    elseif purchaseStage == "CONFIRMING" or purchaseStage == "BIDDING" then
        line1 = string.format("1%s. Buying [%s]; waiting for the server...", stepTag, targetName)
    elseif isResale and task.mailQty and (task.isHolding or stage ~= 2) then
        line1 = string.format("1. Check mail: %dx [%s]",
            task.mailQty, tostring(task.mailItemName or targetName))
    elseif isResale and task.isHolding then
        line1 = string.format("1. |cff00ff88Holding %dx|r [%s] bought @ %s each",
            task.holdQty or 0, targetName, addon:FormatGold(task.holdUnitCost or 0))
    elseif task.overBudget and stage ~= 2 then
        line1 = string.format("1. |cff999999Waiting for gold|r - the cards above use the purse for [%s]",
            targetName)
    elseif stage == 2 then
        if task.isVerifying then
            return "Checking" .. stepTag .. ": " .. targetName, "Limit each: " .. Coin(task.maxUnitBuy)
        elseif task.verifiedCheapQty and task.verifiedCheapQty > 0 then
            line1 = string.format("1%s. |cff00ff00Verified %dx|r [%s] <= %s (%s)",
                stepTag, task.verifiedCheapQty, targetName, maxBuyStr,
                task.isNonCommodity and "Listing" or "Get Quote")
        else
            line1 = string.format("1%s. |cffff44440x Stock|r [%s] <= %s (Price Wall)",
                stepTag, targetName, maxBuyStr)
        end
    elseif task.readyToCraft then
        line1 = "|cff79e3b0Materials ready|r  /  " .. (task.profName or "Open profession")
    elseif isResale and task.isVendorFlip then
        line1 = string.format("1. Buy up to %dx at <= %s (a vendor pays %s)",
            task.needQty or 1, maxBuyStr, addon:FormatGold(task.vendorPrice or task.outputUnitPrice or 0))
    elseif isResale then
        line1 = string.format("1. Buy up to %dx at %s each or less", task.needQty or 1, maxBuyStr)
    else
        local spikeTag = task.isPriceSpiked and " |cffff5555[SPIKE]|r" or ""
        local heldTag = task.elsewhereQty and string.format(" |cff88ccff%d held elsewhere|r", task.elsewhereQty) or ""
        line1 = string.format("1%s. Buy %dx at <= %s: %s%s%s",
            stepTag, task.needQty or 1, maxBuyStr, targetName, spikeTag, heldTag)
    end

    local actionVerb = "Craft"
    if task.taskType == addon.TASK_TYPES.CONVERSION_FLIP then
        actionVerb = "Convert"
    elseif task.taskType == addon.TASK_TYPES.DISENCHANT_EV then
        actionVerb = "Disenchant"
    end
    local postDisplay = addon:FormatGold(task.postUnitPrice or task.outputUnitPrice or 0)
    local bagTag = ""
    if task.undercutAuctionID then
        bagTag = " |cffff5555(UNDERCUT)|r"
    elseif task.outputInBags and task.outputInBags > 0 then
        bagTag = string.format(" |cff00ff88(%dx in bag)|r", task.outputInBags)
    end
    local line2
    if isResale and task.isVendorFlip then
        local payout = addon:FormatGold(task.outputUnitPrice or 0)
        if task.vendorFillQty then
            line2 = string.format("2. Sell to any vendor at %s each", payout)
        else
            line2 = string.format("2. Sell to any vendor%s at %s (net %s each)", bagTag, payout, netStr)
        end
    elseif isResale then
        line2 = string.format("2. Relist%s at %s each", bagTag, postDisplay)
    elseif task.mailQty then
        line2 = string.format("%dx materials awaiting mail", task.mailQty)
    elseif task.vendorLine then
        line2 = VendorInstruction(task.vendorLine)
    else
        line2 = string.format("2. %s / post at %s%s | Est. net %s", actionVerb, postDisplay, bagTag, netStr)
    end

    return line1, line2, quoteAge
end

local function RenderTaskCardLines(card)
    local first, second, age = FormatTaskCardLines(card.task, card.stage)
    card.line1:SetText(first)
    card.line2:SetText(second)
    -- Keep only the visible priced card's text current while idle; never replan or query here.
    if age then
        if not card.reagentElapsed then
            card:SetScript("OnUpdate", function(self, elapsed)
                self.reagentElapsed = self.reagentElapsed + elapsed
                if self.reagentElapsed >= 1 then
                    RenderTaskCardLines(self)
                    local listing = self.task.ownedBuyProxy or self.task
                    if (self.craftBtn.offer and not PurchaseOffer(self.task, self.stage))
                        or (self.craftBtn:GetText() == "Get Quote" and not addon:GetListingAge(listing)) then
                        self.craftBtn.offer = nil
                        self.craftBtn:SetText("Recheck")
                        SetFlatStyle(self.craftBtn, "accent")
                    end
                end
            end)
        end
        card.reagentElapsed = 0
    elseif card.reagentElapsed then
        card:SetScript("OnUpdate", nil)
        card.reagentElapsed = nil
    end
end

-- Compute Craft button visibility, label, and enabled state (greyed-out buttons explain why)
local function GetCraftButtonState(task, stage)
    if task and task.restockHeld then return false, "Craft", false end
    local resale = task and task.taskType == addon.TASK_TYPES.RESALE
    if not task or (resale and (task.isHolding or (task.holdQty or 0) > 0 or task.mailQty)) then
        return false, "Craft", false
    end
    if WaitingForMaterialMail(task) then
        return true, task.unseenDelivery and "Check Mail" or "In Mail", false
    end
    if WaitingForBank(task) then
        return true, "Get from Bank", false
    end
    if WaitingForVendor(task) then
        return true, "Vendor Mats", false
    end
    if not task.readyToCraft then
        local purchase = addon:GetPurchaseStage(task)
        if purchase == "QUOTED" then
            local label, offer = PurchaseOffer(task, stage)
            return true, label or "Recheck", true, offer
        end
        if purchase == "QUOTING" or purchase == "CONFIRMING" or purchase == "BIDDING" then
            return true, "Waiting", false
        end
        local inspected = task.ownedMaterials and task.ownedBuyProxy or task
        if stage == 2 and inspected and inspected.isVerifying then return true, "Checking", true end
        if stage == 2 and inspected and inspected.verifiedAt and (inspected.verifiedCheapQty or 0) > 0 then
            if not addon:GetListingAge(inspected) then return true, "Recheck", true end
            if not inspected.isNonCommodity then return true, "Get Quote", true end
            local label, offer = PurchaseOffer(task, stage)
            return true, label or "Recheck", true, offer
        end
        if resale then return true, "Inspect", not task.overBudget or stage == 2 end
        if task.ownedMaterials then
            if task.ownedBuyProxy then return true, "Inspect", true end
            local line = task.ownedBuyLine
            local info = line and addon:GetPriceInfo(line.itemID)
            if info and info.source == "scan" and info.fresh and (info.price or 0) > 0 then
                return true, "Inspect", true
            end
            return true, "Find Mats", true
        end
        return true, "Inspect", task.targetItemID ~= nil and (task.maxUnitBuy or 0) > 0
    end
    if task.isAltTask then
        return true, "Mail " .. tostring(task.ownerName or "Alt"), true
    end
    if task.taskType == addon.TASK_TYPES.CONVERSION_FLIP then
        return true, "Convert", true
    end
    if task.taskType == addon.TASK_TYPES.DISENCHANT_EV then
        return true, "Disenchant", true
    end
    -- An intermediate still to make is crafted first, in its own profession's window
    local pre = addon.GetPendingPreCraft and addon:GetPendingPreCraft(task)
    if addon.CanCraftTaskNow and not addon:CanCraftTaskNow(pre or task) then
        return true, "Open Prof", false
    end
    return true, pre and "Make Part" or "Craft", true
end

-- Compute Post button label and enabled state (greyed-out buttons explain why)
local function GetPostButtonState(task)
    if not task then
        return "Post", false
    end
    if task.ownedMaterials then return "No Post", false end
    if task.undercutAuctionID then
        return "Cancel", true
    end
    if not task.outputItemID or task.outputItemID <= 0 then
        return "No Item", false
    end
    local isResale = (task.taskType == addon.TASK_TYPES.RESALE)
    if task.isVendorFlip then
        -- Vendor stock is sold at a merchant, never posted
        return (task.holdQty and task.holdQty > 0) and "Vendor" or "Buy First", false
    end
    if isResale and task.mailQty then return "Check Mail", false end
    if isResale and (not task.holdQty or task.holdQty <= 0) then
        return "Buy First", false
    end
    if (task.outputInBags or 0) <= 0 then
        if task.mailQty and task.mailQty > 0 then
            return "In Mail", false
        end
        return isResale and "Check Mail" or "Craft First", false
    end
    local quote = addon.GetPriceInfo and addon:GetPriceInfo(task.outputItemID)
    if not quote or not quote.fresh then
        return "Scan Price", false
    end
    return "Post", true
end

local CRAFT_HELP = {
    ["Recheck"] = "Clear the expired quote without buying. Then request a fresh quote.",
    ["In Mail"] = "Collect the purchased materials from the mailbox first.",
    ["Check Mail"] = "Open the mailbox to check for a purchased ingredient. Use the normal inbox to collect it.",
    ["Get from Bank"] = "Move the material from your bank into your bags before crafting or buying more.",
    ["Vendor Mats"] = "Buy the missing material manually. KwikCraft does not verify vendor stock or discounts.",
    ["Get Mats"] = "Acquire the missing materials manually before crafting.",
    ["Find Mats"] = "Fill the auction search with the missing material; search and buy manually.",
    ["Inspect"] = "Inspect the next missing material. Buy each separately, then collect them together from mail.",
    ["Checking"] = "Wait for the listing check; click again after a few seconds to retry it.",
    ["Waiting"] = "Wait for the auction house to answer the current request.",
    ["Get Quote"] = "Request a quote at or below the displayed limit; no purchase happens yet.",
    ["Open Prof"] = "Open the matching profession window before crafting.",
    ["Make Part"] = "Craft the required intermediate first using its profession window.",
    ["Craft"] = "Craft this batch using the open profession window.",
    ["Convert"] = "Show instructions for performing this conversion.",
    ["Disenchant"] = "Show instructions for disenchanting the item.",
}
local POST_HELP = {
    ["No Post"] = "This advisory plan cannot post; list the output manually.",
    ["Cancel"] = "Cancel the undercut auction.",
    ["No Item"] = "This task has no auctionable output item.",
    ["Vendor"] = "Sell the held stock to a vendor instead of posting it.",
    ["Buy First"] = "Buy or collect the stock before posting it.",
    ["Check Mail"] = "Not in bags. Check your mailbox or open Deliveries to clear stale tracking.",
    ["In Mail"] = "Collect the item from the mailbox first.",
    ["Craft First"] = "First craft the output and put it in your bags.",
    ["Scan Price"] = "Scan a fresh market price before posting.",
    ["Post"] = "Post the item from your bags at the calculated price.",
}

-- Compare one craft at a uniform ask per output. This is not the batch posting floor.
local function CraftDecision(task, margin, cost, ask, vendor, thin)
    if KwikCraftDB.uncertainPurchase then return "Pause: review /kcraft reconcile first." end
    if addon:HasPendingTransaction() then return "Pause: transaction pending." end
    local state = addon:GetState()
    if state == addon.STATES.SCANNING_BATCH or state == addon.STATES.SCAN_NEXT_BATCH then
        return "Finish scanning before comparing crafts."
    end
    if not addon:GetMarketKind() or task.marketVisit ~= addon.auctionVisit or not IsKnownNumber(margin)
        or not IsKnownNumber(cost) or not IsKnownNumber(ask) then
        local hint = task.yieldVerified and "Check prices: Tools > Scan gaps" or "Reopen profession: check yield"
        return "Investigate: check this recipe before spending gold.", nil, hint
    end
    -- Find the first whole copper covering cost using the sort's exact rounding order.
    local mult, made = addon:GetMarketNetMultiplier(), task.avgMade
    local floor = math.floor((cost - 0.5) / (made * mult))
    if math.floor(floor * made * mult + 0.5) < cost then floor = floor + 1 end
    local prices = "Ask " .. Coin(ask) .. "  /  Break-even " .. Coin(floor) .. " each"
    if margin < 0 then
        return vendor and "Pass for profit: loss even at vendor cost." or "Pass for profit: loss at this ask.",
            prices, "Pass: replacement loss"
    end
    if margin == 0 then
        return vendor and "Break-even assuming vendor stock." or "Break-even: no room for a lost deposit.",
            prices, "Break-even: no buffer"
    end
    if task.outOfReach then
        return "Caution: not enough spendable gold for the batch.", prices, "Wait: not enough gold"
    end
    if thin then
        return "Caution: too few materials listed to replace one craft.", prices, "Check supply: too few listed"
    end
    if vendor then
        return "Caution: check vendor stock first.", prices, "Check vendor stock"
    end
    if task.batchNetProfit and task.batchNetProfit <= 0 then
        return "Caution: the planned batch has no profit.", prices, "Wait: no batch profit"
    end
    if task.profitSignal and (task.profitSignal.net or 0) < 0 then
        return "Caution: matched losses here over the last 7 days.", prices, "Wait: recent losses here"
    end
    if task.isPriceSpiked then
        return "Caution: check the material price spike.", prices, "Check material spike"
    end
    if margin < cost * addon.CONFIG.MIN_ROI_PERCENT then
        return "Caution: thin margin for replacing materials.", prices, "Caution: thin margin"
    end
    local rate, _, sold, expired, recent, days = addon:GetSellThrough(task.outputItemID)
    if not recent then
        return "Caution: too little recent mail. Check listings first.", prices, "Test small: little sales history"
    end
    local label = rate >= addon.STRONG_SELL_THROUGH and "Consider" or "Caution"
    local counts = string.format("%d sold, %d expired", sold, expired)
    return label .. ": your mail, " .. days .. "d, all houses: " .. counts .. ".", prices,
        label .. ": " .. counts .. " (" .. days .. "d)", rate >= addon.STRONG_SELL_THROUGH
end

-- Describe the plan the evaluator actually fitted, not the size of an auction stack.
local function BatchReason(task)
    local types = addon.TASK_TYPES
    if task.restockHeld or not task.batchCrafts or (task.taskType ~= types.PROFIT_CRAFT
        and task.taskType ~= types.SKILL_UP and task.taskType ~= types.OWNED_CRAFT) then return end
    if task.limitedUse then return "Cooldown", "Plan one use at a time." end
    if task.ownedMaterials then return "Materials check", "One craft to price the materials you own." end
    if task.batchLimit == "gold" then
        if task.outOfReach and task.batchCrafts == 1 and not task.batchFloor then
            return "Gold limit", "Not affordable even at one craft."
        end
        return "Gold limit", "Larger runs exceed your gold after reserves."
    end
    if task.batchLimit == "stock" then return "Buy limit", "Limited materials at or below your buy price." end
    if task.batchLimit == "paid" then return "Paid inputs", "Keep enough crafts for materials already bought." end
    if task.batchLimit == "bags" then return "In bags", "Finished items count toward the restock." end
    if task.targetCrafts and task.fullBatchCrafts and task.fullBatchCrafts < task.targetCrafts then
        return "Already listed", "Stock at market price counts toward the target."
    end
    if task.taskType == types.SKILL_UP then return "Skill points", "A short run for skill gains." end
    if task.restockReason == "frequent expirations" then
        return "Frequent expirations", "More items expired than sold."
    end
    if task.restockReason == "strong sell-through" then
        return "Recent sales", "Strong sell-through supports this restock."
    end
    if task.restockReason == "test batch" then return "Test batch", "Test demand before making more." end
    return "Standard batch", "Default recipe size, not a sales forecast."
end

local function AddBatchReason(task)
    local label, why = BatchReason(task)
    if not label then return end
    local n = task.batchCrafts
    local summary = n == 1 and "1 craft" or n .. " crafts"
    if task.yieldVerified and task.avgMade and task.avgMade > 0 then
        local units = n * task.avgMade
        summary = summary .. (units == 1 and " / 1 item" or " / " .. units .. " items")
    end
    if task.targetCrafts and task.targetCrafts > n then
        summary = summary .. " (target: x" .. task.targetCrafts .. ")"
    end
    GameTooltip:AddLine("Why x" .. n .. "? " .. label .. ". " .. why, 1, 0.85, 0.52, true)
    GameTooltip:AddLine(summary, 0.8, 0.85, 0.88, true)
end

local function AddTaskReason(task)
    local types = addon.TASK_TYPES
    local kind = task.taskType
    local held = task.isHolding or (task.holdQty or 0) > 0
    local reason, option
    if task.ownedMaterials then
        reason = "you already own some or all of the materials."
        option = "Comparing replacement cost with the output ask may help."
    elseif task.isVendorFlip then
        reason = held and "you already bought this stock for vendor resale."
            or "the vendor payout exceeds the scanned ask."
        option = held and "A vendor price check could confirm the payout."
            or "A live listing check could confirm the price."
    elseif task.undercutAuctionID then
        reason = "your listing has been undercut."
        option = "Current asking prices may help weigh relisting costs."
    elseif held then
        reason = "you already bought this stock."
    elseif (task.outputInBags or 0) > 0 then
        reason = "you already have finished output in your bags."
    elseif kind == types.RESALE and (task.discount or 0) > 0 then
        reason = "the scanned ask is below its local price history."
        option = "A live listing check could confirm the price."
    elseif kind == types.CONVERSION_FLIP then
        reason = "the estimated conversion output is worth more than the input."
    elseif kind == types.DISENCHANT_EV then
        reason = "estimated material value exceeds the input cost; drops can vary."
    elseif kind == types.SKILL_UP then
        reason = "this recipe offers a possible skill-up."
        option = "Comparing costs with other skill-up recipes may help."
    elseif kind == types.PROFIT_CRAFT and addon.activeBucket ~= "CRAFT" then
        reason = "estimated output value covers the material cost with room to spare."
    end
    if reason then
        GameTooltip:AddLine("Why this card: " .. reason, 1, 0.92, 0.72, true)
        GameTooltip:AddLine(option or "Live asking prices may help check the estimate.", 0.75, 0.78, 0.82)
    end
end

local function GetSalesFooter(task)
    if (task.bucket ~= "CRAFT" and task.bucket ~= "SELL") or task.isVendorFlip
        or type(task.outputItemID) ~= "number" or task.outputItemID <= 0 then return end
    local stats = addon:GetSaleStats(task.outputItemID)
    local sold, expired = stats and stats.sold or 0, stats and stats.expired or 0
    if sold == 0 and expired == 0 then return "Your sales: No sales seen yet" end
    local summary = sold > 0 and string.format("%d sold", sold) or "No sales seen yet"
    summary = summary .. string.format(" / %d expired", expired)
    local now = (GetServerTime and GetServerTime()) or time()
    if sold > 0 and stats.lastSold and stats.lastSold <= now then
        local age = now - stats.lastSold
        summary = summary .. " · sale seen " .. addon:FormatAge(age) .. (age >= 60 and " ago" or "")
    end
    return "Your sales: " .. summary .. " · all houses"
end

local function AddTaskSaleEvidence(task)
    if task.sellThrough == nil or task.isVendorFlip then return end
    local types = addon.TASK_TYPES
    local isDisenchant = task.taskType == types.DISENCHANT_EV
    local sold, expired = task.soldUnits or 0, task.expiredUnits or 0
    local sample = sold + expired > 0 and string.format("%d sold, %d expired (units)", sold, expired)
        or "no sold/expired sample"
    local pct = math.floor(task.sellThrough * 100 + 0.5)
    local rate = task.sellThroughMeasured and string.format("%d%% sold", pct)
        or string.format("assuming %d%% sell", pct)
    local scope = isDisenchant and "all houses; main material" or "all houses"
    if task.recentOutcomes then rate = rate .. " (last " .. (task.outcomeDays or 14) .. " days seen)" end
    GameTooltip:AddLine("Your auction mail (" .. scope .. "): " .. sample .. "; " .. rate .. ".",
        0.75, 0.78, 0.82, true)

    local signal = task.profitSignal
    if signal then
        GameTooltip:AddLine(string.format("Rank %+d%%: %d sold in 7 days, %s matched profit (this house).",
            signal.percent, signal.units, addon:FormatGold(signal.net)), 0.75, 0.85, 1, true)
        if (signal.outside or 0) > 0 then
            GameTooltip:AddLine(string.format("%d listings. Of the units sold, %d included outside activity.",
                signal.count, signal.outside), 0.75, 0.85, 1, true)
        end
    end
    if task.restockReason then
        GameTooltip:AddLine("Restock minimum: " .. addon:FormatGold(task.batchFloor), 0.9, 0.82, 0.55, true)
    end
    if task.depositPerUnit == nil then
        GameTooltip:AddLine("Expected deposit loss: unknown (no deposit estimate).", 0.85, 0.70, 0.45)
    else
        local unit = task.taskType == types.RESALE and "item" or task.taskType == types.CONVERSION_FLIP
            and "conversion" or isDisenchant and "disenchant, main material only" or "craft"
        GameTooltip:AddLine(string.format("Expected deposit loss: %s per %s (%s deposit %s/unit).",
            addon:FormatGold(task.depositLoss), unit, task.depositSource == "posted" and "your posted" or "estimated",
            addon:FormatGold(task.depositPerUnit)), 0.85, 0.70, 0.45)
    end
end

local function AddTaskPriceEvidence(task)
    local age = task.priceAge
    local pricing = task.usesEstimate and "Pricing includes an Auctionator estimate (age unknown)."
        or (age and ("AH scan inputs: oldest " .. (age < 60 and "under 1m" or addon:FormatAge(age))
            .. " at evaluation") or "No current scan used in this estimate.")
    GameTooltip:AddLine(pricing, 0.60, 0.60, 0.60)
end

-- A tooltip can outlive its prices even with the guide switched off. Expire only
-- our own comparison, never someone else's tooltip or a pending button.
local function ClearComparison(frame)
    if not frame or not frame.comparisonCard then return end
    HideButtonTooltip(frame.comparisonCard)
    frame.comparisonCard = nil
    frame:SetScript("OnUpdate", nil)
end

local function ExpireComparison(frame, age, lifetime)
    if not frame then return end
    local now = (GetServerTime and GetServerTime()) or time()
    local expires = now + (lifetime or addon.CONFIG.PRICE_STALE_SECONDS or 3600) - age
    frame:SetScript("OnUpdate", function(panel)
        if ((GetServerTime and GetServerTime()) or time()) > expires then ClearComparison(panel) end
    end)
end

local function ShowCraftCapital(frame, task)
    local plan = frame and addon:GetCraftCapital(task, frame.capitalOrder, frame.capitalPurse)
    local function line(text) GameTooltip:AddLine(text, 0.92, 0.90, 0.84, false) end
    local function gold(text) GameTooltip:AddLine(text, 1, 0.82, 0.46, false) end
    if not plan then
        gold("No direct batch comparison.")
        line("Check bank, mail and fresh prices. Use Tools > Refresh.")
        return
    end
    ExpireComparison(frame, plan.age)
    gold("After reserve and Buy plan: " .. Coin(plan.free))
    line("Est. batch margins at replacement cost, before deposits")
    local function floor(cash)
        return cash == 0 and "no new gold" or "at least " .. Coin(cash)
    end
    local function shortage(short)
        gold(string.format("%s: %d listed, need %d", MaterialName(short.itemID, short.name), short.listed, short.need))
    end
    local function batch(b, label)
        local t = b.task
        line(string.format("%s x%d  /  %s margin", label, t.batchCrafts, Coin(b.margin)))
        if b.short then shortage(b.short); return end
        local stock = addon:GetMarketData().ownedAuctions[t.outputItemID]
        local listed = stock and stock.quantity or 0
        line("Materials: " .. floor(b.cash))
        -- Mail records and owned listings may describe the same units. Never add them.
        local receipt = addon:GetCraftReceipt(t)
        if receipt and receipt.open > 0 then
            line("Unresolved: " .. receipt.open .. " units  /  Tracked cost: " .. Coin(receipt.openCost))
        elseif listed > 0 then
            line("Output: " .. listed .. " listed here at last check")
        end
        local sales = addon:GetSaleStats(t.outputItemID)
        local sold = sales and (sales.shortSold or sales.recentSold) or 0
        local expired = sales and (sales.shortExpired or sales.recentExpired) or 0
        line((sales and sales.shortSold and "3d" or "14d") .. " mail, all houses: " .. (sold + expired > 0 and
            string.format("%d sold, %d expired", sold, expired) or "no observations"))
    end
    batch(plan.first, "This batch")
    local both = plan.both
    if plan.other then
        batch(plan.other, plan.other.task.recipeName or "Alternative")
        if not both then gold("Check bank or mail before combining.")
        elseif both.short then shortage(both.short)
        else
            if both.extra > 0 then
                local conflict = both.shared and (both.double .. " x " .. both.shared)
                    or (both.conflicts .. " shared materials")
                line("Counted twice: " .. conflict .. "  /  Extra: " .. floor(both.extra))
            end
            gold("Both: " .. floor(both.cash))
        end
    elseif not plan.first.short then
        line("No comparable positive batch shares an input.")
    end
    local cost = plan.first.cash
    if plan.other then cost = both and both.cash end
    if cost and cost > plan.free then gold("Budget short by at least " .. Coin(cost - plan.free)) end
    if plan.first.vendor or plan.other and plan.other.vendor or both and both.vendor then
        line("Vendor stock is unverified.")
    end
    line("Scan minimums only. Check quantities and quotes.")
end

local function ShowCraftReceipt(task)
    local r = addon:GetCraftReceipt(task)
    local function line(text) GameTooltip:AddLine(text, 0.92, 0.90, 0.84, false) end
    if not r then
        line("Receipt unavailable for this recipe or house.")
        return
    end
    local house = r.market == "blackwater" and "Blackwater" or "Faction"
    GameTooltip:AddLine("Receipt  /  This character  /  " .. house, 1, 0.82, 0.46, false)
    line("Last 7 days of mail read. Matches are inferred.")
    local bags, listed, pool = addon:GetCraftStock(task, r)
    local stock = (bags and bags .. " in bags" or "bags unknown")
        .. (listed and "  /  " .. listed .. " tracked here at last check" or "")
    line("Stock: " .. stock)
    if pool then
        GameTooltip:AddLine(pool .. " alone cover the " .. r.sold .. " units seen sold in 7 days.", 1, 0.82, 0.46, true)
    end
    if r.truncated then line("The saved week is incomplete.") end
    if r.unassigned > 0 then
        line("Unassigned mail for this item (any house): " .. r.unassigned)
    end
    if r.open > 0 then
        line(string.format("Unresolved posts: %d  /  Units: %d  /  Cost: %s", r.openPosts, r.open, Coin(r.openCost)))
    end
    if r.returns > 0 then
        line(string.format("Return events: %d  /  Lost deposits: %s", r.returns, Coin(r.lost)))
    end
    if r.sold == 0 then
        line("No matched sales. Check your mailbox.")
        return
    end
    line(string.format("Units sold: %d  /  Listings: %d  /  %d mail day%s",
        r.sold, r.listings, r.saleReadDays, r.saleReadDays == 1 and "" or "s"))
    if r.missing > 0 then line("Sold with unknown cost: " .. r.missing) end
    if r.manual > 0 then line("Sold with manual cost: " .. r.manual) end
    if not r.net then
        line("No net shown. See /kcraft profit for the wider ledger.")
        return
    end
    line("After cut: " .. Coin(r.proceeds) .. "  /  Sold cost: " .. Coin(r.cost))
    GameTooltip:AddLine("Matched net after deposits: " .. Coin(r.net), 1, 1, 1)
    line("Excludes unsold stock costs. Not a forecast.")
end

local function ShowCraftGaps(task, gaps)
    local function note(text) GameTooltip:AddLine(text, 1, 0.82, 0.46, true) end
    if gaps.yield then
        note("Output quantity unverified. Reopen your profession. Variable yields may stay unknown.")
    elseif gaps.recipe then
        note("Incomplete recipe. Reopen your profession to refresh it.")
    end
    local market, age
    local function gapLine(prefix, id, name)
        local value, source, seconds = addon:GetMarketPreview(id)
        if value then
            market, age = source, seconds
            GameTooltip:AddLine(MaterialName(id, name) .. ": est. " .. Coin(value) .. " each", 0.57, 0.78, 0.94, true)
            return
        end
        note(prefix .. MaterialName(id, name))
    end
    if gaps.output then
        gapLine(gaps.output .. " output price: ", task.outputItemID, task.outputName or task.recipeName)
    end
    for _, gap in ipairs(gaps) do
        gapLine(gap.reason .. " material price: ", gap.line.itemID, gap.line.name)
    end
    if market then
        GameTooltip:AddLine(market .. " / " .. addon:FormatAge(age) .. " old / Data by Umbral Market", 0.57, 0.78, 0.94)
        ExpireComparison(addon.directorFrame, age, addon.previewLifetime - 1)
    elseif gaps.output or #gaps > 0 then
        local _, _, _, needsMarket = addon:GetPreviewBook()
        if needsMarket == "choose" then note("For estimates, choose your region and ruleset in Settings.") end
    end
    if not gaps.output and #gaps == 0 then return end
    local frame = addon.directorFrame
    if KwikCraftDB.uncertainPurchase or addon:HasPendingTransaction() then return market end
    if not addon:GetMarketKind() then
        note("Choose your auction house first.")
    elseif addon:GetState() == addon.STATES.SCANNING_BATCH or addon:GetRemainingBatchCount() > 0 then
        note("Finish the current scan before checking prices again.")
    elseif frame and frame.guide.scan:IsShown() then
        note("Click Scan recipes. No other addon needed.")
    else
        note("Use Tools > Scan gaps. An item without a listing may stay unpriced.")
    end
    return market
end

function addon:ShowTaskCardTooltip(card)
    local task = card and card.task
    if not task or not GameTooltip or not GameTooltip.SetOwner then
        return
    end
    GameTooltip:SetOwner(card, "ANCHOR_RIGHT")
    if GameTooltip.ClearLines then
        GameTooltip:ClearLines()
    end
    GameTooltip:SetText(tostring(task.recipeName or task.outputName or "Task"))
    local frame = self.directorFrame
    if frame and (self.activeBucket == "CRAFT" or task.ownedMaterials) then
        frame.comparisonCard = card
        frame:SetScript("OnUpdate", nil)
    end
    if self.activeBucket == "CRAFT" and GameTooltip.AddLine then
        if not KwikCraftDB.uncertainPurchase and not self:HasPendingTransaction() then
            if IsShiftKeyDown and IsShiftKeyDown() then
                ShowCraftReceipt(task)
                GameTooltip:Show()
                return
            end
            if IsControlKeyDown and IsControlKeyDown() then
                ShowCraftCapital(frame, task)
                GameTooltip:Show()
                return
            end
            local receipt = self:GetCraftReceipt(task)
            if receipt then
                local _, _, pool = self:GetCraftStock(task, receipt)
                if pool then
                    local label = pool == "Listings" and "Tracked listings" or pool
                    GameTooltip:AddLine(label .. " alone cover the " .. receipt.sold
                        .. " units seen sold in 7 days. Shift: details.", 1, 0.82, 0.46, true)
                end
            end
            GameTooltip:AddLine("Ctrl: compare budgets   /   Shift: stock + 7-day receipt", 0.70, 0.84, 1, true)
        end
    end
    if GameTooltip.AddLine and self:GetPurchaseStage(task) == "QUOTED" and task.targetItemName then
        GameTooltip:AddLine("Quoted item: " .. task.targetItemName, 1, 0.88, 0.65, true)
    end
    if GameTooltip.AddLine then
        for _, line in ipairs(task.shoppingList or {}) do
            if (line.reservedQty or 0) > 0 then
                GameTooltip:AddLine("Reserved stock and pending pickups are excluded. See Deliveries.",
                    0.83, 0.77, 0.66, true)
                break
            end
        end
        if task.taskType == self.TASK_TYPES.OWNED_CRAFT then
            GameTooltip:AddLine("MATS: You already have some or all of the materials for this craft.",
                0.53, 0.8, 1, true)
            GameTooltip:AddLine("Profitability is not guaranteed.", 0.83, 0.77, 0.66, true)
        end
        AddBatchReason(task)
        AddTaskReason(task)
        if task.vendorLine then
            for _, line in ipairs(task.shoppingList) do
                if (line.vendorQty or 0) > 0 then
                    GameTooltip:AddLine(VendorInstruction(line, "Get from vendor"), 0.88, 0.78, 0.60, true)
                end
            end
        end
        local output = self:FormatMastercraftReference(task.outputItemID)
        if output then GameTooltip:AddLine(output, 0.72, 0.74, 0.78, true) end
        local ownedLine = task.ownedBuyLine
        local targetID = ownedLine and ownedLine.itemID or task.targetItemID
        if targetID and targetID ~= task.outputItemID then
            local target = self:FormatMastercraftReference(targetID)
            if target then
                local name = MaterialName(targetID, (ownedLine and ownedLine.name) or task.targetItemName)
                GameTooltip:AddLine(tostring(name) .. ": " .. target, 0.72, 0.74, 0.78, true)
            end
        end
    end
    local inspected, projected = FormatInspectedReagentLines(task, card.stage)
    if inspected and GameTooltip.AddLine then
        GameTooltip:AddLine(inspected, 1, 1, 1, true)
        GameTooltip:AddLine(projected)
        if not task.ownedMaterials then
            GameTooltip:AddLine("Buy limit: " .. self:FormatGold(task.maxUnitBuy) .. " each")
            GameTooltip:AddLine("Projection uses confirmed costs, other inputs at plan prices and expected output.",
                0.8, 0.8, 0.8, true)
        end
    end
    local preview
    if self.activeBucket == "CRAFT" then
        local gaps = {}
        local margin, age, materialCost, cashNeeded, usedVendor, ask, thin = self:GetCraftPrimaryMargin(task, gaps)
        local verdict, prices = CraftDecision(task, margin, materialCost, ask, usedVendor, thin)
        GameTooltip:AddLine(verdict, 1, 0.82, 0.46, true)
        if prices then
            GameTooltip:AddLine(prices .. " (one craft, before deposits).", 1, 1, 1, true)
            local proceeds = margin + materialCost
            local mats, oldest = self:CompareCraftSales(task, proceeds, age)
            if mats then
                GameTooltip:AddLine("One craft vs bag inputs, if sold at scan asks:", 0.85, 0.84, 0.73)
                GameTooltip:AddLine("Craft " .. Coin(proceeds) .. "  /  Mats " .. Coin(mats) .. " after cut")
            end
            ExpireComparison(self.directorFrame, oldest or age)
        end
        if margin ~= nil then
            GameTooltip:AddLine("Craft sort: primary output less all direct replacement materials, per craft.")
            GameTooltip:AddLine("Prices: fresh scans (oldest " .. self:FormatAge(age or 0) .. ")"
                .. (usedVendor and " and vendor baseline (availability unverified)" or "") .. ";")
            GameTooltip:AddLine("Excludes deposits and extra outputs.")
            GameTooltip:AddLine("Sale not guaranteed.")
        else
            GameTooltip:AddLine("Craft sort margin: unknown")
            preview = ShowCraftGaps(task, gaps)
        end
        if task.ownedMaterials then
            if task.mailItemID then
                GameTooltip:AddLine("Stale? Open Deliveries for this card. All cards: /kcraft mailreviewed "
                    .. tostring(task.mailItemID))
            end
            if margin ~= nil then
                GameTooltip:AddLine("Estimated primary-output margin: " .. self:FormatGold(margin))
            end
            local output = self:GetPriceInfo(task.outputItemID)
            if output and output.source == "scan" and output.fresh and type(output.price) == "number"
                and output.price > 0 then
                GameTooltip:AddLine("Output asking price: " .. self:FormatGold(output.price)
                    .. " (scan " .. self:FormatAge(output.age or 0) .. " ago; not a sale).")
            elseif not preview then
                GameTooltip:AddLine("Output asking price: unknown (no fresh scan).")
            end
            if preview then
                GameTooltip:AddLine("Estimates only. Expand for bag counts. Trade manually.", 0.8, 0.8, 0.8, true)
                GameTooltip:Show()
                return
            end
            for _, line in ipairs(task.shoppingList or {}) do
                GameTooltip:AddLine(string.format("%s: %d / %d in bags", MaterialName(line.itemID, line.name),
                    line.availableBags or self:GetBagItemCount(line.itemID), line.requiredQty or 0))
            end
            GameTooltip:AddLine("Cash needed: " .. (cashNeeded and self:FormatGold(cashNeeded) or "unknown"))
            GameTooltip:AddLine("Materials replacement estimate: "
                .. (materialCost and self:FormatGold(materialCost) or "unknown"))
            GameTooltip:AddLine("Saleability and deposits are not verified.")
            GameTooltip:Show()
            return
        end
        GameTooltip:AddLine("Task estimate (separate from Craft sort):")
        if margin == nil then
            AddTaskSaleEvidence(task)
            AddTaskPriceEvidence(task)
            GameTooltip:AddLine("Select a row to inspect. Only the labeled Buy button spends gold.")
            GameTooltip:Show()
            return
        end
    end
    if not task.ownedMaterials and GameTooltip.AddLine then
        GameTooltip:AddLine("Select a row to inspect. Only the labeled Buy button spends gold.")
    end
    if task.ownedMaterials then
        if task.mailItemID then
            GameTooltip:AddLine("Stale? Open Deliveries for this card. All cards: /kcraft mailreviewed "
                .. tostring(task.mailItemID))
        end
        if task.ownedPrimaryMargin then
            GameTooltip:AddLine("Estimated primary-output margin: " .. self:FormatGold(task.ownedPrimaryMargin))
            GameTooltip:AddLine("Fixed recorded yield; extra outputs and deposits excluded;")
            GameTooltip:AddLine("sale not guaranteed.")
        else
            local gaps = {}
            self:GetCraftPrimaryMargin(task, gaps)
            GameTooltip:AddLine("Margin: unknown")
            preview = ShowCraftGaps(task, gaps)
        end
        if task.ownedOutputAsking then
            GameTooltip:AddLine("Output asking price: " .. self:FormatGold(task.ownedOutputAsking)
                .. " per item (scan " .. self:FormatAge(task.ownedOutputPriceAge or 0) .. " ago; not a sale).")
        elseif not preview then
            GameTooltip:AddLine("Output asking price: unknown (no fresh scan).")
        end
        if preview then
            GameTooltip:AddLine("Estimates only. Expand for bag counts. Trade manually.", 0.8, 0.8, 0.8, true)
            GameTooltip:Show()
            return
        end
        for _, line in ipairs(task.shoppingList) do
            GameTooltip:AddLine(string.format("%s: %d / %d in bags",
                MaterialName(line.itemID, line.name), line.haveQty, line.requiredQty))
        end
        GameTooltip:AddLine("Cash needed: " .. (task.cashNeeded and self:FormatGold(task.cashNeeded) or "unknown"))
        GameTooltip:AddLine("Materials replacement estimate: "
            .. (task.materialValue and self:FormatGold(task.materialValue) or "unknown"))
        local sources = {}
        if task.ownedUsesVendor then tinsert(sources, "vendor") end
        if task.ownedUsesMarket then
            tinsert(sources, task.ownedUsesEstimate and "Auctionator (age unknown) and/or scan"
                or ("scan, oldest " .. self:FormatAge(task.ownedPriceAge or 0)))
        end
        GameTooltip:AddLine("Estimate sources: " .. (#sources > 0 and table.concat(sources, ", ") or "unknown"))
        GameTooltip:AddLine("Advisory only: acquire missing materials and post manually.")
        GameTooltip:Show()
        return
    end
    local netVal = task.batchNetProfit or task.netProfit or 0
    local roiPct = DisplayROI(task) * 100
    if task.vendorFillQty then
        netVal, roiPct = task.expectedProfit, task.expectedProfit * 100 / task.vendorFillCost
    end
    if GameTooltip.AddLine then
        GameTooltip:AddLine(string.format("Est. net: %s%s (%+.0f%% ROI)",
            (netVal >= 0) and "+" or "", self:FormatGold(netVal), roiPct), 0.56, 0.85, 0.64)
        if task.elsewhereQty then
            GameTooltip:AddLine(string.format("[%s] held elsewhere: %s. Fetch or mail it over before buying.",
                tostring(task.targetItemName), self:DescribeStockPlaces(task.elsewherePlaces)), 0.53, 0.80, 1.0)
        end
        if task.isVendorFlip then
            local amount = self:FormatGold(task.vendorPrice or task.outputUnitPrice or 0)
            local paid = task.holdUnitCost and ("; bought at " .. self:FormatGold(task.holdUnitCost) .. " per item")
            local ask = not task.isHolding and (task.holdQty or 0) == 0
                and ("; scanned ask " .. self:FormatGold(task.targetUnitPrice or 0))
            GameTooltip:AddLine("Vendor payout: " .. amount .. " per item" .. (paid or ask or ""), 0.90, 0.88, 0.78)
            if task.vendorFillQty then
                GameTooltip:AddLine(string.format("Spread on %dx: %s", task.vendorFillQty,
                    self:FormatGold(task.expectedProfit)), 0.75, 0.78, 0.82)
            end
        elseif task.taskType == self.TASK_TYPES.RESALE then
            if task.refPrice and task.refPrice > 0 then
                local amount = self:FormatGold(task.refPrice)
                if (task.discount or 0) > 0 then
                    local discPct = math.floor(task.discount * 100 + 0.5)
                    GameTooltip:AddLine(string.format("Usual price: %s (scanned ask %d%% below)", amount, discPct),
                        0.90, 0.82, 0.55)
                else
                    local label = task.refConfidence and "Local reference price: " or "Saved target price: "
                    GameTooltip:AddLine(label .. amount, 0.90, 0.82, 0.55)
                end
            end
            local trend = self:FormatMarketTrend(task.outputItemID)
            if trend then GameTooltip:AddLine(trend, 0.75, 0.78, 0.82, true) end
            if task.refSamples then
                local spanDays = math.floor(((task.refSpan or 0) / 86400) * 10 + 0.5) / 10
                local spreadPct = math.floor((task.refSpread or 0) * 100 + 0.5)
                local confidence = task.refConfidence and (", " .. task.refConfidence .. " confidence") or ""
                GameTooltip:AddLine(string.format("Local asking-price history: %d samples over %.1fd (%d%% spread%s)",
                    task.refSamples, spanDays, spreadPct, confidence),
                    0.75, 0.78, 0.82)
            end
            if task.holdQty and task.holdQty > 0 then
                GameTooltip:AddLine(string.format("Held stock: %dx @ %s each (floor %s)",
                    task.holdQty, self:FormatGold(task.holdUnitCost or 0),
                    self:FormatGold(task.minFloorPrice or 0)), 0.45, 0.88, 0.65)
            end
            local exit = self:GetExitPlan(task)
            if exit then
                GameTooltip:AddLine("Sell now: " .. Coin(exit.net) .. " on " .. exit.qty .. ". " .. exit.lean,
                    1, 0.82, 0.46, true)
            end
        else
            GameTooltip:AddLine(string.format("Reagent cost: %s  |  Post @ %s",
                self:FormatGold(task.totalReagentCost or 0),
                self:FormatGold(task.postUnitPrice or task.outputUnitPrice or 0)), 0.80, 0.82, 0.85)
            if task.ownedPlan then
                local plan = task.ownedPlan
                GameTooltip:AddLine("One craft: cash needed "
                    .. (plan.cashNeeded and self:FormatGold(plan.cashNeeded) or "unknown")
                    .. "; materials replacement "
                    .. (plan.materialValue and self:FormatGold(plan.materialValue) or "unknown"))
                for _, line in ipairs(plan.shoppingList) do
                    GameTooltip:AddLine(string.format("%s: %d / %d in bags",
                        MaterialName(line.itemID, line.name), line.haveQty, line.requiredQty))
                end
                local sources = {}
                if plan.ownedUsesVendor then tinsert(sources, "vendor") end
                if plan.ownedUsesMarket then
                    tinsert(sources, plan.ownedUsesEstimate and "Auctionator (age unknown) and/or scan"
                        or ("scan, oldest " .. self:FormatAge(plan.ownedPriceAge or 0)))
                end
                GameTooltip:AddLine("Estimate sources: " .. (#sources > 0 and table.concat(sources, ", ") or "unknown"))
            end
            if task.historicalMedianPrice and (task.historicalSampleCount or 0) >= 2 then
                GameTooltip:AddLine(string.format("Reagent median: %s (%d samples)",
                    self:FormatGold(task.historicalMedianPrice), task.historicalSampleCount),
                    0.75, 0.78, 0.82)
            end
            for i = 1, #(task.preCrafts or {}) do
                local p = task.preCrafts[i]
                GameTooltip:AddLine(string.format("Make %dx %s first (%s): %s each vs %s to buy",
                    math.ceil(p.perCraft * (task.batchCrafts or 1) - 1e-9), tostring(p.name), tostring(p.profName),
                    self:FormatGold(math.floor(p.unitCost + 0.5)),
                    p.marketPrice and self:FormatGold(p.marketPrice) or "no price"), 0.80, 0.75, 0.55)
            end
            if task.listedQty and task.altListedQty then
                GameTooltip:AddLine(string.format("%d already listed (%d by your alts)",
                    task.listedQty, task.altListedQty), 0.75, 0.78, 0.82)
            elseif task.listedQty then
                GameTooltip:AddLine(string.format("%d already listed at the market price",
                    task.listedQty), 0.75, 0.78, 0.82)
            end
        end
        AddTaskSaleEvidence(task)
        AddTaskPriceEvidence(task)
    end
    if GameTooltip.Show then
        GameTooltip:Show()
    end
end

-- Reset all cards back to Stage 1 except optionally one active card
function addon:ResetCardStages(exceptCard)
    if not self.directorFrame or not self.directorFrame.cards then
        return
    end
    self.directorFrame.selectedTask = exceptCard and exceptCard.task or nil
    self.directorFrame.expandedTask = self.directorFrame.selectedTask
    self.directorFrame.revealTask = self.directorFrame.selectedTask
    for i = 1, #self.directorFrame.cards do
        local c = self.directorFrame.cards[i]
        if c ~= exceptCard then
            c.stage = 1
            ApplyDarkStyle(c, 0.075, 0.080, 0.075, 0.98, 0.28, 0.27, 0.22, 1.0, false)
        end
    end
end

-- Set the active dashboard bucket filter (ALL, SELL, BUY, CRAFT) and refresh
function addon:SetActiveBucket(bucketKey)
    self.activeBucket = bucketKey or "ALL"
    self:ResetCardStages(nil)
    if self.directorFrame then self.directorFrame.cardOffset = 0 end
    self:RefreshDirectorUI()
end

-- Hardware click handler for an individual Task Card (Two-Stage Execution)
function addon:GuideOwnedMaterialSearch(task)
    if not task or not task.ownedMaterials then return false end
    self:SyncTaskShoppingStep(task)
    local missing = task.ownedBuyLine
    if not missing then
        self:Print(task.mailQty and "Check the mailbox for the purchased materials first."
            or "Materials are in your bags; open the profession window to craft.")
        return false
    end
    local name = self:ClientItemName(missing.itemID)
    if not name and self:IsItemLabel(missing.name) then name = missing.name end
    if name and AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown()
        and AuctionHouseFrame.SetSearchText then
        local ok, accepted = pcall(AuctionHouseFrame.SetSearchText, AuctionHouseFrame, name)
        if ok and accepted then
            self:Print(string.format("Search filled for [%s]; press Search and buy manually. No purchase was made.",
                name))
            return true
        end
    end
    self:Print(string.format("Search manually for %s (item #%s); no purchase was made.",
        tostring(name or "the missing material"), tostring(missing.itemID)))
    return false
end

-- Row activation may only inspect. Only the labeled button supplies an offer.
local function AdvanceShopping(card, offer)
    local task = card.task
    if not task or task.restockHeld or WaitingForMaterialMail(task) or WaitingForBank(task)
        or WaitingForVendor(task) then return end
    local proxy = task
    if task.ownedMaterials then
        proxy = task.ownedBuyProxy
        if not proxy then
            addon:SyncTaskShoppingStep(task)
            local line = task.ownedBuyLine
            local info = line and addon:GetPriceInfo(line.itemID)
            if not info or info.source ~= "scan" or not info.fresh or (info.price or 0) <= 0 then
                addon:GuideOwnedMaterialSearch(task)
                addon:RefreshDirectorUI()
                return
            end
            proxy = { ownedParent = task, ownedLine = line, targetItemID = line.itemID,
                targetItemName = line.name, maxUnitBuy = info.price, needQty = line.needQty }
            task.ownedBuyProxy = proxy
        end
    end

    local started
    if card.stage == 2 and proxy.isVerifying then
        local now = (GetServerTime and GetServerTime()) or time()
        if now - (proxy.inspectStartedAt or now) < 3 then
            addon:Print("Still checking live listings; wait for the results before buying.")
            return
        end
        addon:Print("Retrying the unanswered listing check; nothing has been bought.")
        started = addon:InspectTaskCommodity(proxy)
    elseif card.stage == 1 or not offer and not addon:GetPurchaseStage(task)
        and (not proxy.verifiedAt or (proxy.verifiedCheapQty or 0) <= 0) then
        addon:ResetCardStages(card)
        card.stage = 2
        started = addon:InspectTaskCommodity(proxy)
    else
        if not offer and (addon:GetPurchaseStage(task) == "QUOTED" or proxy.isNonCommodity) then
            addon:Print("Review the price and use the Buy button. Nothing was purchased.")
            return
        end
        started = addon:ExecuteTaskCommodityPurchase(proxy)
    end
    if not started and not addon:GetPurchaseStage(task) then
        card.stage = 1
        task.ownedBuyProxy = nil
        addon.directorFrame.selectedTask = nil
    end
    addon:RefreshDirectorUI()
end

-- The card a next-step key press acts on: the selected one, else the top one
local function NextStepCard(frame)
    local cards = frame.cards or {}
    for i = 1, #cards do
        if cards[i].task and cards[i].task == frame.expandedTask and cards[i]:IsShown() then
            return cards[i]
        end
    end
    for i = 1, #cards do
        if cards[i].task and cards[i]:IsShown() then
            return cards[i]
        end
    end
    return nil
end

local function Press(btn)
    local handler = btn and btn:GetScript("OnClick")
    if handler then
        handler(btn, "LeftButton")
        return true
    end
    return false
end

local function Usable(btn)
    return btn and btn:IsShown() and btn.enabled ~= false
end

local NEXT_STEP_HINTS = {
    ["In Mail"] = "collect it from the mailbox",
    ["Check Mail"] = "check the mailbox for delivery and collect normally",
    ["Get from Bank"] = "move the material from your bank into your bags",
    ["Vendor Mats"] = "buy the missing material from a vendor manually",
    ["Get Mats"] = "acquire the missing materials manually",
    ["Vendor"] = "sell it to any vendor; this key sells it there",
    ["Craft First"] = "craft it first",
    ["Open Prof"] = "open the profession window to craft it",
}

-- Do the next step on the selected or top card: post or cancel, craft, or the next buy step
-- (inspect or request a quote, never confirm). With no cards, or a price too old to post at, scan.
-- At a vendor it sells held vendor-flip stock; at a mailbox it collects the next auction mail.
-- Runs from a key binding or a typed command, both hardware events, so the auction, mail and
-- merchant calls behind each step are allowed.
function addon:DoNextStep()
    if not self.identityReady then
        self:Print("KwikCraft is paused until character identity is selected: /kcraft identity")
        return
    end
    if self.merchantOpen and self.SellHeldVendorStock then
        local sold = self:SellHeldVendorStock()
        self:RefreshStepStrip()
        return sold
    end
    if self.mailOpen and self.CollectNextAuctionMail then
        -- The mailbox strip catches up on MAIL_INBOX_UPDATE, once the server has handed the mail over
        return self:CollectNextAuctionMail()
    end
    local frame = self.directorFrame
    if not frame or not frame:IsShown() then
        self:Print("Open the auction house first, or a mailbox or vendor; the next-step key works there.")
        return false
    end
    local card = NextStepCard(frame)
    if not card then
        return Press(frame.actionBtn)
    end
    local task = card.task
    local pending = self:GetPurchaseStage(task)
    if (self.pendingCommodityPurchase or self.pendingItemPurchase) and not pending then
        self:Print("Finish the pending purchase on its original row first.")
        return false
    end
    if pending == "QUOTED" or card.craftBtn.offer then
        self:Print("Review the price and use the Buy button. Nothing was purchased.")
        return false
    end
    if pending then
        -- Waiting or timed out: let the transaction handler reconcile, never accept a quote.
        return self:ExecuteTaskCommodityPurchase(task.ownedBuyProxy or task)
    end
    if Usable(card.postBtn) then
        return Press(card.postBtn)
    end
    if Usable(card.craftBtn) and not task.overBudget then
        return Press(card.craftBtn)
    end
    if (self:GetRemainingBuyCost(task) > 0 and not task.overBudget and not WaitingForMaterialMail(task)
            and not WaitingForBank(task) and not WaitingForVendor(task)) then
        AdvanceShopping(card)
        return true
    end
    local label = card.postBtn and card.postBtn:GetText()
    if label == "Scan Price" then
        return Press(frame.actionBtn)
    end
    local craftLabel = card.craftBtn and card.craftBtn:IsShown() and card.craftBtn:GetText()
    local hint = NEXT_STEP_HINTS[label] or NEXT_STEP_HINTS[craftLabel]
    if task.overBudget then
        hint = "wait for gold; the cards above use the purse"
    end
    self:Print(string.format("Next for [%s]: %s.", tostring(task.outputName or task.recipeName),
        hint or "nothing to do here yet"))
    return false
end

KwikCraft_NextStep = function()
    addon:DoNextStep()
end
BINDING_HEADER_KWIKCRAFT = "KwikCraft"
BINDING_NAME_KWIKCRAFT_NEXT_STEP = "Do the top card's next step"

-- Keep the expanded task independent of the listing check. Ready, bank, vendor and
-- held rows have details too; opening those must not enter the purchase workflow.
local function ToggleRow(card)
    local frame, task = addon.directorFrame, card.task
    if not task then return end
    local pending = addon:GetPurchaseStage(task)
    if frame.expandedTask == task then
        if pending then return end
        addon:ResetCardStages(nil)
        addon:RefreshDirectorUI()
        return
    end
    addon:ResetCardStages(nil)
    frame.expandedTask, frame.revealTask = task, task
    if pending then
        frame.selectedTask = task
        card.stage = 2
    elseif not task.readyToCraft and not task.isHolding and not task.undercutAuctionID
        and not task.restockHeld and not WaitingForVendor(task) and not WaitingForBank(task)
        and not WaitingForMaterialMail(task) and (task.ownedMaterials or task.targetItemID) then
        return AdvanceShopping(card)
    end
    addon:RefreshDirectorUI()
end

local function Headline(task, entry)
    if task.restockHeld then return "Sell existing stock" end
    if task.marketPriceUnknown then return "Price unknown" end
    local exit = addon:GetExitPlan(task)
    if exit then return (exit.net >= 0 and "|cff79e3b0+" or "|cffff8878") .. Coin(exit.net) .. "|r" end
    local value = task.batchNetProfit or task.netProfit
    if task.ownedMaterials then
        if entry then value = entry.margin else value = task.ownedPrimaryMargin end
    end
    if task.vendorFillQty then value = task.expectedProfit end
    if not IsKnownNumber(value) then return "Margin unknown" end
    return (value >= 0 and "|cff79e3b0+" or "|cffff8878") .. Coin(value) .. "|r"
end

local function RowHint(task, open)
    if task.undercutAuctionID then return "Undercut  /  Review listing" end
    if task.restockHeld then return "Sell stocked items first" end
    local exit = addon:GetExitPlan(task)
    if exit then
        return exit.mode == "hold" and "|cffffd175Below target  /  Choose an exit|r" or "Exit set  /  Ready to post"
    end
    if task.isHolding then return task.isVendorFlip and "Sell at a merchant" or "Relist held stock" end
    if open and task.batchCost and task.batchCost > 0 and task.batchNetProfit then
        return string.format("%s inputs   /   %.0f%% ROI", Coin(task.batchCost), DisplayROI(task) * 100)
    end
    if task.overBudget then return "Waiting for gold" end
    if WaitingForMaterialMail(task) then return "Collect materials from mail" end
    if WaitingForBank(task) then return "Retrieve from bank" end
    if WaitingForVendor(task) then return VendorInstruction(task.vendorLine) end
    if task.readyToCraft then
        local label = BatchReason(task)
        return label and "|cff79e3b0Ready|r  /  " .. label or "|cff79e3b0Ready to craft|r"
    end
    local line = task.ownedBuyLine or task
    if line.needQty and (line.name or line.targetItemName) then
        local verb = task.ownedMaterials and "Need" or "Buy"
        return string.format("%s %dx %s", verb, line.needQty,
            MaterialName(line.itemID or line.targetItemID, line.name or line.targetItemName))
    end
    return task.profName or "View details"
end

local function MaterialStatus(step, bags)
    if not step.requiredQty then return "Unknown" end
    if bags >= step.requiredQty then return "|cff79e3b0In bags|r" end
    if (step.needQty or 0) > 0 then return "|cfff5c66aNeed " .. step.needQty .. "|r" end
    if (step.vendorQty or 0) > 0 then return "Vendor: " .. step.vendorQty end
    if (step.deliveryQty or 0) > 0 then return "Mail: " .. step.deliveryQty end
    if (step.bankQty or 0) > 0 then return "Bank: " .. step.bankQty end
    if step.viaItemID then return "In parts" end
    return "Check stock"
end

-- The strip is informational. Its timer only withdraws advice, never refreshes a quote or plan.
local function CanCompareCraft()
    return addon:GetMarketKind() and addon:GetState() == addon.STATES.TASKS_READY
        and not KwikCraftDB.uncertainPurchase and not addon:HasPendingTransaction()
end

local function ExpireDecision(strip, elapsed)
    strip.elapsed = strip.elapsed + elapsed
    if strip.elapsed < 1 then return end
    strip.elapsed = 0
    if not CanCompareCraft() or strip.visit ~= addon.auctionVisit then
        strip:Hide()
        return
    end
    local now = (GetServerTime and GetServerTime()) or time()
    if strip.edgeExpires and now > strip.edgeExpires then
        strip.edge:SetText("")
        strip.edgeExpires = nil
    end
    if strip.expires and now > strip.expires then
        strip.label:SetText("Rescan: prices expired")
        strip.label:SetTextColor(1, 0.82, 0.46)
        strip.expires = nil
    end
end

local function PaintDecision(strip, entry)
    strip:Hide()
    local task = entry and entry.task
    if not task or task.marketVisit ~= addon.auctionVisit or task.restockHeld or task.isAltTask
        or task.isVerifying or (task.ownedBuyProxy and task.ownedBuyProxy.isVerifying) then return end
    local _, _, hint, strong = CraftDecision(task, entry.margin, entry.cost, entry.ask, entry.vendor, entry.thin)
    if not hint then return end
    strip.elapsed, strip.visit = 0, task.marketVisit
    local cutoff = ((GetServerTime and GetServerTime()) or time()) + (addon.CONFIG.PRICE_STALE_SECONDS or 3600)
    strip.expires = entry.age and cutoff - entry.age
    local proceeds = entry.cost and entry.margin and entry.cost + entry.margin
    local mats, age = addon:CompareCraftSales(task, proceeds, entry.age)
    strip.edgeExpires = age and cutoff - age
    local edge = ""
    if mats then
        local delta = proceeds - mats
        if entry.margin < 0 and delta > 0 then hint = "Below replacement cost" end
        edge = delta == 0 and "Same proceeds"
            or (delta > 0 and "Craft ahead " or "Mats ahead ") .. Coin(math.abs(delta))
    end
    strip.edge:SetText(edge)
    strip.label:SetText(hint)
    if strong then strip.label:SetTextColor(0.52, 0.88, 0.70)
    else strip.label:SetTextColor(1, 0.82, 0.46) end
    strip:Show()
end

local RIVAL_HEIGHT = 81
local function MakeRival(panel, width)
    local box = CreateFrame("Frame", nil, panel)
    box:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -25)
    box:SetSize(width, RIVAL_HEIGHT)
    Divider(box, 13, 13, 0)
    Lane(box, 14, 175, 3, 18, 13):SetText("|cffffd58aBag crafts vs selling mats|r")
    box.lead = Lane(box, width - 176, 14, 3, 18, 13, "RIGHT")
    box.lead:SetTextColor(0.62, 0.83, 1)
    box.current = Lane(box, 14, 148, 22, 18, 14)
    box.other = Lane(box, 14, 148, 40, 18, 14)
    box.mine = Lane(box, width - 146, 14, 22, 18, 14, "RIGHT")
    box.theirs = Lane(box, width - 146, 14, 40, 18, 14, "RIGHT")
    box.note = Lane(box, 14, 14, 58, 18, 12)
    box.note:SetTextColor(1, 0.82, 0.46)
    Divider(box, 13, 13, 78)
    box:SetScript("OnUpdate", function(self, elapsed)
        self.elapsed = self.elapsed + elapsed
        if self.elapsed < 1 then return end
        self.elapsed = 0
        if not CanCompareCraft() or self.visit ~= addon.auctionVisit
            or ((GetServerTime and GetServerTime()) or time()) > self.expires then self:Hide() end
    end)
    box:Hide()
    return box
end

local function PaintRival(box, pair)
    if not pair then box:Hide(); return end
    local function line(prefix, name, amount, option)
        local task = option.entry.task
        local title = task.recipeName or task.outputName or tostring(task.outputItemID)
        name:SetText(prefix .. option.count .. "x " .. title)
        amount:SetText((option.gain > 0 and "+" or "") .. Coin(option.gain))
    end
    line("This: ", box.current, box.mine, pair.current)
    line("Other: ", box.other, box.theirs, pair.other)
    local best = math.max(pair.current.gain, pair.other.gain)
    local gap = pair.current.gain - pair.other.gain
    box.lead:SetText(best < 0 and "Materials ahead" or best == 0 and "Materials tie"
        or gap == 0 and "Same return" or (gap > 0 and "This by " or "Other by ") .. Coin(math.abs(gap)))
    local e = pair.other.entry
    local _, _, hint = CraftDecision(e.task, e.margin, e.cost, e.ask, e.vendor, e.thin)
    box.note:SetText("If all sell. Other recipe: " .. (hint or "Check prices"))
    box.elapsed, box.visit = 0, addon.auctionVisit
    local now = (GetServerTime and GetServerTime()) or time()
    box.expires = now + (addon.CONFIG.PRICE_STALE_SECONDS or 3600) - pair.age
    box:Show()
end

local EXIT_HEIGHT = 110
local EXIT_HELP = {
    hold = "Keep asking the usual price and wait for the market to recover.",
    even = "Ask about what you paid, after the auction cut. It may sit until the price rises.",
    sell = "Undercut today's lowest price and take the result shown below.",
}
local function MakeExit(card, panel, width)
    local box = CreateFrame("Frame", nil, panel)
    box:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -25)
    box:SetSize(width, EXIT_HEIGHT)
    Divider(box, 13, 13, 0)
    Lane(box, 14, 190, 3, 18, 13):SetText("|cffffd58aMarket is below your target|r")
    box.market = Lane(box, width - 190, 14, 3, 18, 13, "RIGHT")
    box.lean = Lane(box, 14, 14, 22, 18, 13)
    box.lean:SetTextColor(1, 0.82, 0.46)
    local gap = 6
    local size = math.floor((width - 28 - 2 * gap) / 3)
    box.result = {}
    for i, mode in ipairs({ "hold", "even", "sell" }) do
        local x = 14 + (i - 1) * (size + gap)
        local b = CreateFlatButton(box, nil, size, 24, "")
        b:SetPoint("TOPLEFT", box, "TOPLEFT", x, -43)
        b.tooltipText = EXIT_HELP[mode] .. " Sets the price only; Post still lists it."
        b:SetScript("OnClick", function()
            if not addon:SetResaleExit(card.task, mode) then
                addon:Print("Can't change the exit now. Finish the current action or rescan the price.")
            end
            addon:RefreshDirectorUI()
        end)
        box[mode] = b
        box.result[mode] = Lane(box, x, width - x - size, 69, 17, 12, "CENTER")
    end
    box.back = Lane(box, 14, 14, 87, 18, 12)
    Divider(box, 13, 13, 107)
    box:Hide()
    return box
end

local function PaintExit(box, plan)
    if not plan then box:Hide(); return end
    box.market:SetText("Lowest ask " .. Coin(plan.market))
    box.lean:SetText(plan.lean)
    for mode, verb in pairs({ hold = "Hold ", even = "Even ", sell = "Sell " }) do
        box[mode]:SetText(verb .. Coin(plan[mode]))
        SetFlatStyle(box[mode], plan.mode == mode and "selected" or "normal")
    end
    box.result.hold:SetText("Needs +" .. plan.holdRise .. "%")
    box.result.even:SetText(plan.evenRise > 0 and ("Needs +" .. plan.evenRise .. "%") or "At market")
    box.result.sell:SetText((plan.net >= 0 and "|cff79e3b0+" or "|cffff8878") .. Coin(plan.net) .. "|r total")
    box.back:SetText("Selling returns " .. Coin(plan.back) .. " if it all sells. Pick a price, then Post.")
    box:Show()
end

local function MakeDetails(card, width)
    local panel = CreateFrame("Frame", nil, card)
    panel:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -CARD_HEIGHT)
    panel:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT")
    card.details = panel
    Divider(panel, 13, 13, 0)
    card.proceeds = Lane(panel, 14, width - 230, 3, 21, 13)
    card.unitNet = Lane(panel, 231, 14, 3, 21, 13, "RIGHT")
    card.rival = MakeRival(panel, width)
    card.exit = MakeExit(card, panel, width)
    card.grid = CreateFrame("Frame", nil, panel)
    local grid = card.grid
    grid:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -26)
    grid:SetWidth(width)
    grid.heading = Lane(grid, 14, 228, 0, 18, 12)
    Lane(grid, width - 227, 119, 0, 18, 12, "RIGHT"):SetText("|cffbeaf97FOR CARD / NEED|r")
    Lane(grid, width - 112, 14, 0, 18, 12, "RIGHT"):SetText("|cffbeaf97STATUS|r")
    grid.more = CreateFlatButton(grid, nil, 72, 18, "More")
    grid.more:SetPoint("TOPLEFT", grid, "TOPLEFT", 138, 0)
    grid.more:SetScript("OnClick", function()
        card.page = card.page % card.pages + 1
        addon:RefreshDirectorUI()
    end)
    card.ingredients = {}
    for i = 1, MAX_MATERIALS do
        local top = 19 + (i - 1) * MATERIAL_HEIGHT
        card.ingredients[i] = {
            name = Lane(grid, 14, 226, top, MATERIAL_HEIGHT, 14),
            count = Lane(grid, width - 224, 119, top, MATERIAL_HEIGHT, 14, "RIGHT"),
            status = Lane(grid, width - 115, 14, top, MATERIAL_HEIGHT, 14, "RIGHT"),
        }
    end
    card.actions = CreateFrame("Frame", nil, panel)
    local actions = card.actions
    actions:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 0, 0)
    actions:SetSize(width, 87)
    card.salesText = Lane(actions, 14, 12, 0, 19, 12)
    card.salesText:SetTextColor(0.79, 0.74, 0.63)
    local field = actions:CreateTexture(nil, "BACKGROUND")
    field:SetPoint("TOPLEFT", actions, "TOPLEFT", 9, -22)
    field:SetPoint("BOTTOMRIGHT", actions, "BOTTOMRIGHT", -9, 8)
    field:SetColorTexture(0.07, 0.06, 0.05, 1)
    card.line1 = Face(TextLane(actions, "GameFontHighlightSmall", 16, 186, 24, 26, 2), 13)
    card.line2 = Face(TextLane(actions, "GameFontHighlightSmall", 16, 186, 50, 26, 2), 12)
    card.line1:SetTextColor(1, 0.85, 0.52)
    card.line2:SetTextColor(0.87, 0.83, 0.74)
    panel:Hide()
end

local function FillDetails(card, rows)
    local task, grid = card.task, card.grid
    local list = task.shoppingList or {}
    local casts = task.batchCrafts or 1
    if task.ownedMaterials then
        card.proceeds:SetText("Inputs: " .. Coin(task.materialValue))
        card.unitNet:SetText("Cash needed: " .. Coin(task.cashNeeded))
    elseif task.taskType == addon.TASK_TYPES.RESALE then
        local payout = task.isVendorFlip and "Vendor each: " or "After cut each: "
        local net = task.netOutputValue
        if not net and not task.marketPriceUnknown and task.outputUnitPrice then
            net = task.outputUnitPrice * (task.isVendorFlip and 1 or addon:GetMarketNetMultiplier())
        end
        if addon:GetExitPlan(task) then net = task.postUnitPrice * addon:GetMarketNetMultiplier() end
        card.proceeds:SetText(payout .. Coin(net))
        if task.isHolding then
            card.unitNet:SetText("Paid each: " .. Coin(task.holdUnitCost))
        else
            card.unitNet:SetText("Limit each: " .. Coin(task.maxUnitBuy))
        end
    elseif task.netOutputValue and task.batchNetProfit and casts > 0 and not task.restockHeld then
        card.proceeds:SetText("Sale after cut: " .. Coin(task.netOutputValue * casts))
        card.unitNet:SetText("Est. net per craft: " .. Coin(task.batchNetProfit / casts))
    else
        card.proceeds:SetText(task.profName or task.targetItemName or "Listing details")
        card.unitNet:SetText(task.isVendorFlip and "Vendor sale" or addon:GetMarketLabel())
    end
    Visible(grid, rows > 0)
    if rows == 0 then return end
    grid:SetHeight(19 + rows * MATERIAL_HEIGHT)
    card.pages = math.ceil(#list / rows)
    card.page = math.min(card.page or 1, card.pages)
    grid.heading:SetText("|cffbeaf97INGREDIENT|r")
    Visible(grid.more, card.pages > 1)
    grid.more:SetText(string.format("%d/%d  >", card.page, card.pages))
    for i, row in ipairs(card.ingredients) do
        local step = i <= rows and list[(card.page - 1) * rows + i]
        row.material = step
        Visible(row.name, step)
        Visible(row.count, step)
        Visible(row.status, step)
        if step then
            -- haveQty can include the equivalent value of a completed intermediate.
            local bags = step.availableBags or addon:GetBagItemCount(step.itemID)
            row.name:SetText(MaterialName(step.itemID, step.name))
            row.count:SetText(bags .. " / " .. (step.requiredQty or "?"))
            row.status:SetText(MaterialStatus(step, bags))
        end
    end
end

-- Build a single Task Card row button
local function CreateTaskCard(parent, index, width)
    local card = CreateFrame("Button", "KwikCraftCard" .. index, parent)
    card:SetSize(width, CARD_HEIGHT)
    card:RegisterForClicks("LeftButtonUp")
    card.stage = 1

    ApplyDarkStyle(card, 0.075, 0.080, 0.075, 0.98, 0.28, 0.27, 0.22, 1.0, false)

    -- Left colour stripe indicating task type at a glance
    local stripe = card:CreateTexture(nil, "ARTWORK")
    stripe:SetWidth(3)
    stripe:SetPoint("TOPLEFT", card, "TOPLEFT", 1, -1)
    stripe:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 1, 1)
    if stripe.SetColorTexture then
        stripe:SetColorTexture(0.55, 0.70, 0.59, 1.0)
    end
    card.stripe = stripe

    -- Item icon
    local icon = card:CreateTexture(nil, "ARTWORK")
    icon:SetSize(37, 37)
    icon:SetPoint("TOPLEFT", card, "TOPLEFT", 13, -10)
    icon:SetTexture(FALLBACK_ICON)
    card.icon = icon

    card.titleText = Lane(card, 62, 145, 6, 23, 16)
    card.headerLeft = Lane(card, 63, 176, 30, 19, 13)
    card.headerLeft:SetTextColor(0.86, 0.80, 0.70)
    card.netText = Lane(card, width - 150, 13, 6, 23, 17, "RIGHT")
    card.headerRight = Lane(card, width - 176, 13, 30, 19, 12, "RIGHT")
    card.headerRight:SetTextColor(0.77, 0.71, 0.61)
    local strip = CreateFrame("Frame", nil, card)
    strip:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -49)
    strip:SetSize(width, DECISION_HEIGHT)
    strip.label = Lane(strip, 13, 185, 0, 18, 13)
    strip.edge = Lane(strip, width - 185, 13, 0, 18, 13, "RIGHT")
    strip.edge:SetTextColor(0.64, 0.81, 0.98)
    strip:SetScript("OnUpdate", ExpireDecision)
    strip:Hide()
    card.decision = strip
    MakeDetails(card, width)

    -- Hardware Post / Undercut / Cancel Button on right edge of card
    local postBtnName = "KwikCraftCard" .. index .. "PostButton"
    local postBtn = CreateFlatButton(card.actions, postBtnName, 161, 24, "Post")
    postBtn.tooltipText = function() return POST_HELP[postBtn:GetText()] end
    postBtn:SetPoint("TOPRIGHT", card.actions, "TOPRIGHT", -16, -52)
    Face(postBtn.label, 14)
    postBtn:SetScript("OnClick", function()
        if not card.task then
            return
        end
        if card.task.undercutAuctionID and addon.ExecuteCancelUndercut then
            addon:ExecuteCancelUndercut(card.task)
            addon:RefreshDirectorUI()
        elseif addon.ExecuteTaskPost then
            addon:ExecuteTaskPost(card.task)
            addon:RefreshDirectorUI()
        end
    end)
    card.postBtn = postBtn

    -- Hardware Craft Button above the Post Button
    local btnName = "KwikCraftCard" .. index .. "CraftButton"
    local craftBtn = CreateFlatButton(card.actions, btnName, 161, 25, "Craft")
    craftBtn.tooltipText = function()
        local label = craftBtn:GetText() or ""
        if craftBtn.offer then return "Buy only the quantity and total shown, subject to a final price check." end
        return CRAFT_HELP[label] or (label:match("^Mail ") and "Prepare a mail to the character who knows the recipe.")
    end
    Face(craftBtn.label, 14)
    -- The server or a rerank can replace the action while the mouse is held.
    craftBtn:SetScript("OnMouseDown", function(btn)
        btn.pressed = { task = card.task, offer = btn.offer, label = btn:GetText() }
    end)
    craftBtn:SetScript("OnClick", function()
        local task, intent = card.task, craftBtn.pressed
        craftBtn.pressed = nil
        if not task or (intent and (intent.task ~= task or intent.offer ~= craftBtn.offer
            or intent.label ~= craftBtn:GetText())) then return end
        local show, label, enabled, offer = GetCraftButtonState(task, card.stage)
        if not show or not enabled then return end
        if offer and not card.details:IsShown() then return end
        if craftBtn.offer ~= offer or craftBtn:GetText() ~= label then
            addon:RefreshDirectorUI()
            return
        end
        if label == "Recheck" then
            if addon:GetPurchaseStage(task) == "QUOTED" then addon:ResetPendingTransactions() end
            addon:ResetCardStages(nil)
            addon:RefreshDirectorUI()
        elseif not task.readyToCraft then
            AdvanceShopping(card, offer)
        elseif addon.ExecuteTaskCraft then
            addon:ExecuteTaskCraft(task)
            addon:RefreshDirectorUI()
        end
    end)
    card.craftBtn = craftBtn

    card:SetScript("OnClick", ToggleRow)

    card:SetScript("OnEnter", function(self)
        if not self.details:IsShown() then
            ApplyDarkStyle(self, 0.105, 0.11, 0.095, 0.99, 0.48, 0.43, 0.31, 1.0, false)
        end
        addon:ShowTaskCardTooltip(self)
    end)

    card:SetScript("OnLeave", function(self)
        if not self.details:IsShown() then
            ApplyDarkStyle(self, 0.075, 0.080, 0.075, 0.98, 0.28, 0.27, 0.22, 1.0, false)
        end
        HideButtonTooltip(self)
    end)
    card:SetScript("OnHide", HideButtonTooltip)

    return card
end

-- The chooser is independent of the AH: it must also work before the first visit.
local function RecordSummary(record)
    local n = 0
    if type(record.professions) == "table" then
        for _, prof in pairs(record.professions) do
            if type(prof) == "table" and type(prof.recipes) == "table" then
                for _ in pairs(prof.recipes) do n = n + 1 end
            end
        end
    end
    return n == 1 and "1 recipe" or n .. " recipes"
end

local function CreateIdentityPrompt()
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local f = CreateFrame("Frame", "KwikCraftIdentityPrompt", UIParent, template)
    f:SetPoint("CENTER", UIParent, "CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    ApplyDarkStyle(f, 0.045, 0.050, 0.045, 0.98, 0.48, 0.39, 0.25, 1.0, true)
    f.title = Lane(f, 18, 18, 12, 24, 17)
    f.title:SetTextColor(1, 0.83, 0.48)
    f.message = TextLane(f, "GameFontHighlight", 18, 18, 44, 55, 4)
    f.empty = Lane(f, 18, 18, 126, 28, 15, "CENTER")
    f.empty:SetText("No saved characters yet. Choose New record.")
    f.note = TextLane(f, "GameFontHighlight", 18, 18, 258, 36, 2)
    local function button(x, y, w, label, handler, style)
        local b = CreateFlatButton(f, nil, w, 27, label, style)
        b:SetPoint("TOPLEFT", f, "TOPLEFT", x, -y)
        b:SetScript("OnClick", handler)
        return b
    end
    local function selectRow(b)
        f.choice = b
        for _, row in ipairs(f.rows) do SetFlatStyle(row, row == b and "selected" or "normal") end
        SetFlatStyle(f.newBtn, b == f.newBtn and "selected" or "normal")
        local keep = b and b.key and b.key == addon.identitySessionKey
        f.confirm:SetText(keep and "Continue" or b == f.newBtn and "Create record" or "Use record")
        f.note:SetText(not b and "Choose an option above, then confirm."
            or keep and "Continue with " .. b.key .. ". No reload needed."
            or b == f.newBtn and "Start with a separate, empty record. Requires /reload."
            or "Use " .. b.key .. " after /reload. Do not select a different alt.")
        SetButtonEnabled(f.confirm, b ~= nil)
    end
    f.rows = {}
    for i = 1, 4 do f.rows[i] = button(18, 83 + (i - 1) * 33, 404, "", selectRow) end
    f.newBtn = button(18, 219, 143, "New record", selectRow)
    f.prevBtn = button(272, 219, 72, "Previous", function() addon:ShowIdentityPrompt(f.page - 1) end)
    f.nextBtn = button(350, 219, 72, "Next", function() addon:ShowIdentityPrompt(f.page + 1) end)
    f.pageLabel = Lane(f, 165, 172, 219, 27, 13, "CENTER")
    f.confirm = button(279, 299, 143, "Use record", function()
        local b = f.choice
        if not b or not f.confirm.enabled then return end
        local err = addon:ChooseIdentity(b.key, b.record, b == f.newBtn, true)
        if err then f.note:SetText(err) end
    end, "accent")
    f.later = button(18, 299, 105, "Later", function() addon:HideIdentityPrompt() end)
    f.undo = button(18, 106, 130, "Undo switch", function()
        if not addon.pendingIdentity then return end
        KwikCraftIdentityDB = addon.pendingIdentity.previous
        addon.pendingIdentity = nil
        addon:HideIdentityPrompt()
    end)
    f.selectRow = selectRow
    return f
end

function addon:ShowIdentityPrompt(page)
    self.identityPrompt = self.identityPrompt or CreateIdentityPrompt()
    local f = self.identityPrompt
    local current = self.identitySessionKey
    local locked = self.pendingIdentity or self.identityAwaitingReload
    local keys, chars = self:IdentityRecords()
    local focus
    if not page and current then
        for i, key in ipairs(keys) do if key == current then focus = i end end
    end
    local pages = math.max(1, math.ceil(#keys / #f.rows))
    f.page = math.min(pages, math.max(1, page or math.ceil((focus or 1) / #f.rows)))
    local replacing = self.replacingOld
    f:SetSize(440, replacing and 236 or locked and 149 or 344)
    f.message:SetHeight(replacing and 142 or 55)
    if f.message.SetMaxLines then f.message:SetMaxLines(replacing and 10 or 4) end
    f.title:SetText(replacing and "KwikCraft replaces ForeverTaskDirector"
        or locked and "KwikCraft   /   Reload required" or "KwikCraft   /   Choose a character record")
    f.message:SetText(replacing and ((self.copiedHistory and "Your history was copied. " or "")
        .. "Type /reload to finish.\n\nThen turn off the old addon:\n"
        .. "1. Disable ForeverTaskDirector for all characters in the AddOns list.\n"
        .. "2. If you like, delete its folder. You don't need it anymore.\n\n"
        .. "New updates only come to KwikCraft.")
        or locked and ((current and "Still active: " .. current or "KwikCraft is paused.")
        .. "\n/reload to use " .. KwikCraftIdentityDB.key .. ".")
        or current and "Active: " .. current .. "\nConfirm this record or recover one for the same character."
        or "KwikCraft is paused. Choose your own saved record or start a new one. Records are never merged.")
    for i, row in ipairs(f.rows) do
        local key = keys[(f.page - 1) * #f.rows + i]
        row.key, row.record, row.tooltipText = key, chars[key], key
        Visible(row, not locked and key)
        if key then row:SetText(key .. "    /    " .. RecordSummary(chars[key])) end
    end
    Visible(f.empty, not locked and #keys == 0)
    f.selectRow(not locked and focus and f.rows[(focus - 1) % #f.rows + 1] or nil)
    for _, b in ipairs({ f.note, f.confirm, f.newBtn }) do Visible(b, not locked) end
    SetButtonEnabled(f.newBtn, not locked)
    for _, b in ipairs({ f.prevBtn, f.nextBtn, f.pageLabel }) do Visible(b, not locked and pages > 1) end
    f.pageLabel:SetText(f.page .. " / " .. pages)
    SetButtonEnabled(f.prevBtn, f.page > 1)
    SetButtonEnabled(f.nextBtn, f.page < pages)
    Visible(f.undo, self.pendingIdentity)
    Visible(f.later, not self.pendingIdentity)
    f.later:ClearAllPoints()
    f.later:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 18, 18)
    f.later:SetText(locked and "Close" or "Later")
    f:Show()
end

function addon:HideIdentityPrompt()
    if self.identityPrompt then self.identityPrompt:Hide() end
end

local function LedgerDialog(name, width, height, title)
    local f = CreateFrame("Frame", name, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:Hide()
    f:SetSize(width, height)
    f:SetPoint("CENTER", UIParent, "CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    ApplyDarkStyle(f, 0.081, 0.07, 0.057, 1, 0.69, 0.52, 0.28, 1, true)
    local label = Lane(f, 18, 70, 12, 24, 18)
    label:SetTextColor(0.98, 0.80, 0.43)
    label:SetText(title)
    f.heading = label
    f.close = CreateFlatButton(f, nil, 26, 24, "×")
    f.close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -15, -12)
    f.close:SetScript("OnClick", function() f:Hide() end)
    return f
end

do
    local function SourceLabel(s)
        local sources = s.catalogSources
        if s.acquisitionSource == "TRAIN" then
            return "Trainer: " .. (s.trainerAvailability and s.trainerAvailability.trainer or s.trainer)
        end
        if sources and #sources > 0 then return table.concat(sources, " / ") end
        return s.teachingItemID and ("Recipe item #" .. s.teachingItemID) or "Source unknown"
    end

    local function Includes(values, wanted)
        for _, value in ipairs(values or {}) do if value == wanted then return true end end
        return false
    end

    -- Optional, read-only enrichment. Never load the host addon or use pack data for ranking.
    local function LoadPlaces()
        local api = _G.C_AddOns
        if _G.WhatsTraining_RecipeSourcesData or not (api and api.LoadAddOn and api.IsAddOnLoaded)
            or (_G.InCombatLockdown and _G.InCombatLockdown()) then return end
        local ok, loaded = pcall(api.IsAddOnLoaded, "WhatsTraining")
        if ok and loaded then pcall(api.LoadAddOn, "WhatsTraining_RecipeSources") end
    end

    local function Locations(s)
        local data = _G.WhatsTraining_RecipeSourcesData
        if not s.spellID or not (type(data) == "table" and type(data.recipes) == "table"
            and type(data.sources) == "table") then return end
        local record = data.recipes[s.spellID]
        if not record then return end
        local side = UnitFactionGroup and UnitFactionGroup("player")
        local lines, used = {}, {}
        local function areaName(area)
            local maps = _G.C_Map
            return area and maps and maps.GetAreaInfo and maps.GetAreaInfo(area)
        end
        local function named(label, ids, limit)
            for _, id in ipairs(ids or {}) do
                local src = data.sources[id]
                if src and src.name and (not src.side or src.side == side) and not used[label .. id] then
                    local place = src.places and src.places[1]
                    local map = place and place.map
                    local maps = _G.C_Map
                    local info = map and maps and maps.GetMapInfo and maps.GetMapInfo(map)
                    local area = (info and info.name) or (place and areaName(place.area)) or (map and ("Map #" .. map))
                    local pins = area and place.pins
                    local where = area and (" · " .. area) or ""
                    if pins and pins[1] and pins[2] and pins[1] >= 0 and pins[1] <= 100
                        and pins[2] >= 0 and pins[2] <= 100 then
                        where = where .. string.format(" (%.0f, %.0f)", pins[1], pins[2])
                    end
                    tinsert(lines, label .. ": " .. src.name .. where)
                    used[label .. id] = true
                    limit = limit - 1
                    if limit == 0 or #lines >= 6 then break end
                end
            end
        end
        named("Vendor", record.vendors, 3)
        named("Trainer", record.trainers, 2)
        for _, quest in ipairs(record.quests or {}) do
            if #lines >= 6 then break end
            local options = quest.alternatives or {}
            if #options == 0 and quest.name then tinsert(lines, "Quest: " .. quest.name) end
            for _, opt in ipairs(options) do
                if not opt.sides or #opt.sides == 0 or Includes(opt.sides, side) then
                    tinsert(lines, "Quest: " .. (quest.name or tostring(opt.id)))
                    if #lines < 6 then named("Start", opt.starts, 1) end
                    break
                end
            end
        end
        for _, drop in ipairs(record.drops or {}) do
            if #lines >= 6 then break end
            if drop.sources then named("Drop", drop.sources, 2)
            elseif drop.category == "world" then
                local range = drop.levels
                tinsert(lines, "World drop" .. (range and (" · creatures level " .. table.concat(range, "–")) or ""))
            elseif areaName(drop.area) then tinsert(lines, "Drop: " .. areaName(drop.area)) end
        end
        return lines
    end

    local function RecipeStock(s)
        local id = s.teachingItemID
        if not id then return end
        if addon:GetBagItemCount(id) > 0 then return "In bags: use the recipe, then reopen your profession." end
        local key = addon:GetCharKey()
        local mail = KwikCraftDB.pendingOwnedMail and KwikCraftDB.pendingOwnedMail[key]
        local resale = KwikCraftDB.resale[key]
        if (mail and mail[id]) or (resale and resale[id]) then
            return "Purchase tracked: check Deliveries before buying again."
        end
    end

    local function PickupTip(row)
        local s = row.suggestion
        if not s or not GameTooltip then return end
        local function note(msg) GameTooltip:AddLine(msg, 0.92, 0.88, 0.78, true) end
        if addon.learnPanel.visit ~= addon.auctionVisit then return end
        GameTooltip:SetOwner(row, "ANCHOR_NONE")
        GameTooltip:ClearAllPoints()
        local panel = addon.learnPanel
        local right = panel:GetRight()
        if right and right + 340 > UIParent:GetRight() then
            GameTooltip:SetPoint("TOPRIGHT", panel, "TOPLEFT", -8, -12)
        else
            GameTooltip:SetPoint("TOPLEFT", panel, "TOPRIGHT", 8, -12)
        end
        GameTooltip:ClearLines()
        GameTooltip:SetText(s.name, 1, 0.82, 0.46)
        note(s.profName .. " " .. s.reqRank .. (s.rank and ("   /   Your skill: " .. s.rank) or ""))
        if s.acquisitionSource == "TRAIN" then
            local history = s.trainerAvailability
            local trainer = history and history.trainer or s.trainer
            local zone = history and history.zone
            note("Observed trainer: " .. trainer .. (zone and zone ~= "" and (" · " .. zone) or ""))
            if history and history.observedAt then
                local now = (GetServerTime and GetServerTime()) or time()
                note("Last seen: " .. (history.status or "unknown") .. " ("
                    .. addon:FormatAge(math.max(0, now - history.observedAt)) .. " ago)")
            end
        end
        local ok, lines = pcall(Locations, s)
        if ok and lines and #lines > 0 then
            GameTooltip:AddLine("Where to look  /  What's Training?", 1, 0.82, 0.46)
            for _, text in ipairs(lines) do GameTooltip:AddLine(text, 0.92, 0.88, 0.78, #text > 54) end
        elseif s.catalogSources and #s.catalogSources > 0 then
            note("What's Training? reference: " .. table.concat(s.catalogSources, ", "))
            if Includes(s.catalogSources, "vendor") then note("Visit a recipe vendor. Stock may be limited.")
            elseif Includes(s.catalogSources, "trainer") then note("Check a " .. s.profName .. " trainer.") end
        elseif s.acquisitionSource ~= "TRAIN" then note("Source unknown. Visit a profession trainer to check.") end
        local stock = RecipeStock(s)
        if stock then note(stock)
        elseif s.teachingItemID then
            local info = addon:GetTeachingListing(s)
            local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(s.teachingItemID)
            note("Search: " .. (name or s.name) .. " (#" .. s.teachingItemID .. ")")
            note(info and ("AH ask: " .. Coin(info.price) .. " (" .. addon:FormatAge(info.age)
                .. " ago). Verify listing.") or "AH: unknown")
        end
        if s.fee and s.fee > 0 then
            note("Training fee: " .. Coin(s.fee) .. (s.paybackCrafts and
                ("   /   Crafts to recover if sold: " .. s.paybackCrafts) or ""))
        end
        if s.netProfit then
            note((s.dataFromAlt and "Alt recipe. " or "") .. "Scanned asks, not sales. After cut, before deposits.")
        else note("Margin unknown. Sync professions and scan the full target pool.") end
        note("Check availability and requirements in game.")
        GameTooltip:Show()
    end

    local function CreateBook()
        local f = LedgerDialog("KwikCraftLearn", 500, 512, "Recipes to learn")
        f.rows, f.filters, f.filter = {}, {}, "all"
        f.summary = Lane(f, 18, 18, 40, 19, 13)
        local function button(label, x, y, w, action)
            local b = CreateFlatButton(f, nil, w, 25, label)
            b:SetPoint("TOPLEFT", f, "TOPLEFT", x, -y)
            b:SetScript("OnClick", action)
            return b
        end
        for i, def in ipairs({ { "all", "All recipes" }, { "profit", "Positive margin" }, { "trainer", "Trainer" } }) do
            local key = def[1]
            f.filters[key] = button(def[2], 18 + (i - 1) * 115, 66, 109, function()
                f.filter = key
                addon:ShowRecipePickups(1)
            end)
        end
        f.refresh = button("Refresh", 378, 66, 104, function() addon:ShowRecipePickups(f.page) end)
        Lane(f, 20, 160, 97, 18, 12):SetText("|cffe0b979RECIPE   /   WHERE TO LOOK|r")
        Lane(f, 310, 20, 97, 18, 12, "RIGHT"):SetText("|cffe0b979EST. PER CRAFT|r")
        for i = 1, 6 do
            local row = CreateFlatButton(f, nil, 466, 49, "")
            row:SetPoint("TOPLEFT", f, "TOPLEFT", 17, -119 - (i - 1) * 53)
            row.title = Lane(row, 10, 150, 4, 21, 15)
            row.value = Lane(row, 310, 10, 4, 21, 15, "RIGHT")
            row.detail = Lane(row, 10, 10, 25, 19, 13)
            row.detail:SetTextColor(0.83, 0.77, 0.66)
            row:HookScript("OnEnter", PickupTip)
            f.rows[i] = row
        end
        f.empty = TextLane(f, "GameFontHighlight", 28, 28, 164, 95, 5, "CENTER")
        f.prev = button("Previous", 18, 468, 94, function() addon:ShowRecipePickups(f.page - 1) end)
        f.next = button("Next", 388, 468, 94, function() addon:ShowRecipePickups(f.page + 1) end)
        f.pages = Lane(f, 116, 116, 468, 25, 13, "CENTER")
        f.hint = Lane(f, 18, 18, 438, 21, 13)
        f:EnableMouseWheel(true)
        f:SetScript("OnMouseWheel", function(self, delta)
            addon:ShowRecipePickups(self.page + (delta > 0 and -1 or 1))
        end)
        f:SetScript("OnUpdate", function(self, elapsed)
            self.tick = self.tick + elapsed
            if self.tick < 1 then return end
            self.tick = 0
            local now = (GetServerTime and GetServerTime()) or time()
            if self.dirty or self.visit ~= addon.auctionVisit or now >= self.expires then
                addon:ShowRecipePickups(self.page)
            end
        end)
        f:SetScript("OnHide", function()
            for _, row in ipairs(f.rows) do HideButtonTooltip(row) end
        end)
        return f
    end

    function addon:ShowRecipePickups(page)
        if not self.identityReady then return end
        if self.configPanel then self.configPanel:Hide() end
        if self.deliveryPanel then self.deliveryPanel:Hide() end
        if not page then LoadPlaces() end
        local f = self.learnPanel or CreateBook()
        self.learnPanel = f
        local eligible, positive = {}, 0
        local now = (GetServerTime and GetServerTime()) or time()
        f.visit, f.tick, f.dirty, f.expires = self.auctionVisit, 0, false, now + 60
        for _, s in ipairs(self:GetSuggestedRecipes()) do
            local profit = s.netProfit and s.netProfit > 0
            if profit then positive = positive + 1 end
            if s.priceAge then
                f.expires = math.min(f.expires, now + self.CONFIG.PRICE_STALE_SECONDS - s.priceAge + 1)
            end
            if f.filter == "all" or f.filter == "profit" and profit or f.filter == "trainer"
                and (s.acquisitionSource == "TRAIN" or Includes(s.catalogSources, "trainer")) then
                tinsert(eligible, s)
            end
        end
        local pages = math.max(1, math.ceil(#eligible / #f.rows))
        f.page = math.min(pages, math.max(1, page or 1))
        local count = #eligible .. (#eligible == 1 and " match" or " matches")
        f.summary:SetText(count .. "   /   " .. positive .. " positive across all recipes   /   "
            .. (self:GetMarketKind() and self:GetMarketLabel() or "No house selected"))
        for key, b in pairs(f.filters) do SetFlatStyle(b, f.filter == key and "selected" or "normal") end
        for i, row in ipairs(f.rows) do
            HideButtonTooltip(row)
            local s = eligible[(f.page - 1) * #f.rows + i]
            row.suggestion = s
            Visible(row, s)
            if s then
                if s.namePending and C_Spell and C_Spell.RequestLoadSpellData then
                    pcall(C_Spell.RequestLoadSpellData, s.spellID)
                end
                local listing = self:GetTeachingListing(s)
                if listing then
                    f.expires = math.min(f.expires, now + self.CONFIG.PRICE_STALE_SECONDS - listing.age + 1)
                end
                row.title:SetText(s.name)
                local net = s.netProfit
                row.value:SetText(net and ((net > 0 and "+" or "") .. Coin(net)) or "Unknown")
                if net and net > 0 then row.value:SetTextColor(0.47, 0.89, 0.68)
                elseif net and net < 0 then row.value:SetTextColor(1, 0.53, 0.46)
                else row.value:SetTextColor(0.77, 0.72, 0.65) end
                local skill = s.likelySkillUp and "   /   Possible skill-up" or ""
                row.detail:SetText(RecipeStock(s) or
                    (s.profName .. " " .. s.reqRank .. "   /   " .. SourceLabel(s) .. skill))
            end
        end
        f.empty:SetText(f.filter ~= "all" and "No matches. Try All recipes." or
            "No recipes to show yet. Open your profession and visit a trainer, then refresh here.")
        Visible(f.empty, #eligible == 0)
        f.hint:SetText((self.suggestionNamesPending or 0) > 0 and "Some names are loading. Refresh to check again."
            or "Hover for pickup details. Estimates exclude training fees and lost deposits.")
        f.pages:SetText("Page " .. f.page .. " of " .. pages)
        SetButtonEnabled(f.prev, f.page > 1)
        SetButtonEnabled(f.next, f.page < pages)
        f:Show()
    end
    local function invalidate()
        if addon.learnPanel then addon.learnPanel.dirty = true end
    end
    addon:RegisterEvent("BAG_UPDATE", invalidate)
    addon:RegisterCallback("PURCHASE_STATE_CHANGED", invalidate)
    addon:RegisterCallback("TRAINER_RECORDED", invalidate)
    addon:RegisterCallback("PROFESSIONS_UPDATED", invalidate)
    addon:RegisterCallback("TASKS_UPDATED", invalidate)
end

-- Review a snapshot, never an index into a changing list. No mailbox API is called.
do
    local function CreateDeliveries()
        local f = LedgerDialog("KwikCraftDeliveries", 506, 471, "Deliveries & reservations")
        local function button(text, x, y, w, action)
            local b = CreateFlatButton(f, nil, w, 26, text)
            b:SetPoint("TOPLEFT", f, "TOPLEFT", x, -y)
            b:SetScript("OnClick", action)
            return b
        end
        f.summary = Lane(f, 18, 18, 40, 20, 13)
        f.rows = {}
        for i = 1, 5 do
            local y = 72 + (i - 1) * 55
            Divider(f, 18, 18, y - 4)
            local row = { title = Lane(f, 18, 132, y, 22, 15), detail = Lane(f, 18, 125, y + 22, 19, 13) }
            row.detail:SetTextColor(0.83, 0.77, 0.66)
            row.action = button("Review", 389, y + 8, 99, function()
                if not row.entry then return end
                local entry = row.entry
                f.pending = entry
                local warning = entry.kind == "release" and "Other recipes will be able to use this stock."
                    or entry.kind == "resale" and "Stop tracking this lot for resale. Check mail and bank first."
                    or "Check your inbox first. Clearing can allow another purchase."
                local recipe = entry.record.name and entry.record.key and (entry.record.name .. "  /  ") or ""
                f.status:SetText(recipe .. row.title:GetText() .. "\n" .. warning)
                f.confirm:SetText(entry.kind == "release" and "Release" or "Clear tracking")
                f.confirm:Show(); f.cancel:Show(); f.prev:Hide(); f.next:Hide(); f.refresh:Hide()
            end)
            f.rows[i] = row
        end
        Divider(f, 18, 18, 344)
        f.status = TextLane(f, "GameFontHighlight", 18, 18, 353, 57, 3)
        f.prev = button("Previous", 18, 424, 100, function() addon:ShowDeliveries(f.page - 1) end)
        f.next = button("Next", 388, 424, 100, function() addon:ShowDeliveries(f.page + 1) end)
        f.refresh = button("Refresh", 203, 424, 100, function() addon:ShowDeliveries(f.page) end)
        f.cancel = button("Cancel", 18, 424, 100, function() addon:ShowDeliveries(f.page) end)
        f.confirm = button("Clear tracking", 340, 424, 148, function()
            if not f.pending or not f:IsShown() then return end
            local selected = f.pending
            f.pending = nil
            addon:ShowDeliveries(f.page, addon:ResolveDelivery(selected))
        end)
        f:SetScript("OnHide", function() f.pending = nil end)
        return f
    end

    function addon:ShowDeliveries(page, status)
        if not self.identityReady then return end
        if self.configPanel then self.configPanel:Hide() end
        if self.learnPanel then self.learnPanel:Hide() end
        local f = self.deliveryPanel or CreateDeliveries()
        self.deliveryPanel = f
        local list, count = self:DeliveryRows()
        local pages = math.max(1, math.ceil(#list / #f.rows))
        f.page, f.pending = math.min(pages, math.max(1, page or 1)), nil
        f.summary:SetText(self:GetCharKey() .. "   /   " .. count .. " open   /   Page " .. f.page .. " of " .. pages)
        for i, row in ipairs(f.rows) do
            local entry = list[(f.page - 1) * #f.rows + i]
            row.entry = entry
            Visible(row.action, entry)
            row.title:SetText(""); row.detail:SetText("")
            if entry then
                local name = entry.kind == "resale" and entry.record.name or self:GetItemName(entry.id)
                local detail = entry.kind == "resale" and "Resale: not in bags"
                    or entry.kind == "release" and "Reserved" or entry.seen and "Seen in mail" or "Unverified"
                if entry.record.key then detail = detail .. " / " .. (entry.record.name or entry.record.key) end
                row.title:SetText(entry.qty .. "x " .. name .. "  /  #" .. entry.id)
                row.detail:SetText(detail .. "  /  Bags: " .. entry.bags .. "  Bank: " .. entry.bank)
                row.action:SetText(entry.kind == "release" and "Release..." or "Review...")
                row.action.tooltipText = row.title:GetText() .. "\n" .. row.detail:GetText()
            end
        end
        f.status:SetText(status or (#list == 0 and "No reminders or reservations on this character."
            or "Check your mailbox before clearing a reminder. Release reserved stock if you abandoned a craft."))
        f.confirm:Hide(); f.cancel:Hide(); f.prev:Show(); f.next:Show(); f.refresh:Show()
        SetButtonEnabled(f.prev, f.page > 1)
        SetButtonEnabled(f.next, f.page < pages)
        f:Show()
    end
end

-- Plain text to copy into a bug report. Typing can't change it; reopening refreshes it.
function addon:ShowReport(flight)
    if self.configPanel then self.configPanel:Hide() end
    local f = self.reportPanel
    if not f then
        f = LedgerDialog("KwikCraftReport", 560, 400, "Bug report")
        self.reportPanel = f
        f.help = TextLane(f, "GameFontHighlight", 18, 18, 42, 34, 2)
        local scroll = CreateFrame("ScrollFrame", nil, f)
        scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -82)
        scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -18, 18)
        local box = CreateFrame("EditBox", nil, scroll)
        box:SetMultiLine(true)
        box:SetAutoFocus(false)
        box:SetFont("Fonts\\ARIALN.TTF", 13, "")
        box:SetTextColor(0.88, 0.85, 0.78)
        box:SetWidth(520)
        scroll:SetScrollChild(box)
        scroll:EnableMouseWheel(true)
        scroll:SetScript("OnMouseWheel", function(frame, delta)
            local top = frame:GetVerticalScrollRange() or 0
            frame:SetVerticalScroll(math.max(0, math.min(top, (frame:GetVerticalScroll() or 0) - delta * 40)))
        end)
        box:SetScript("OnTextChanged", function(edit, typed)
            if typed then edit:SetText(f.report); edit:HighlightText() end
        end)
        box:SetScript("OnEscapePressed", function() f:Hide() end)
        f.box = box
    end
    f.flight = flight == true
    f.heading:SetText(f.flight and "Flight recorder" or "Bug report")
    f.help:SetText(f.flight and "Ctrl+C copies item IDs, quantities and prices. Review before sharing. Nothing is sent."
        or "Press Ctrl+C to copy. Include what you clicked and what you expected. Character names are removed.")
    f.report = f.flight and self:ExportFlight() or self:BuildReport()
    f.box:SetText(f.report)
    f:Show()
    f.box:SetFocus()
    f.box:HighlightText()
end

-- Defaults are per character. The current visit stays on the house shown
-- in the ledger, even when the preference is changed during a scan.
function addon:ShowLedgerConfig(tab, feedback)
    if not self.identityReady then return end
    if self.learnPanel then self.learnPanel:Hide() end
    if self.deliveryPanel then self.deliveryPanel:Hide() end
    local f = self.configPanel
    if not f then
        f = LedgerDialog("KwikCraftConfig", 420, 530, "KwikCraft settings")
        self.configPanel = f
        f.character = Lane(f, 18, 18, 39, 20, 13)
        local function page(key, label, x)
            local b = CreateFlatButton(f, nil, 93, 28, label)
            b:SetPoint("TOPLEFT", f, "TOPLEFT", x, -66)
            b:SetScript("OnClick", function() addon:ShowLedgerConfig(key) end)
            local body = CreateFrame("Frame", nil, f)
            body:SetSize(420, 395)
            body:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -37)
            f[key], f[key .. "Tab"] = body, b
        end
        page("general", "General", 18)
        page("market", "Auction house", 115)
        page("performance", "Performance", 212)
        page("scorecard", "Scorecard", 309)
        local results = f.scorecard
        local function heading(y, text)
            Lane(results, 18, 18, y, 18, 12):SetText("|cffffd58a" .. text .. "|r")
        end
        local function metric(y, title)
            Lane(results, 18, 226, y, 20, 13):SetText(title)
            return Lane(results, 168, 18, y, 20, 13, "RIGHT")
        end
        heading(70, "PLANS YOU ACTED ON   /   7 DAYS BY MAIL READ")
        results.verdict = Lane(results, 18, 18, 90, 29, 18)
        results.sale = metric(123, "Sales after cut")
        results.net = metric(144, "Net, known costs")
        results.sell = metric(165, "Sell-through")
        Divider(results, 18, 18, 193)
        heading(201, "BIGGEST DIFFERENCES   /   SALE PRICE VS PLAN")
        results.items = {}
        for i = 1, 5 do
            local y = 201 + i * 21
            results.items[i] = { name = Lane(results, 18, 208, y, 20, 13),
                result = Lane(results, 218, 18, y, 20, 13, "RIGHT") }
        end
        Divider(results, 18, 18, 333)
        heading(341, "NOT SCORED")
        results.waiting = Lane(results, 18, 18, 360, 19, 13)
        results.unplanned = Lane(results, 18, 18, 379, 19, 13)
        results = f.performance
        heading(70, "MATCHED NET   /   7 DAYS BY MAIL READ   /   BOTH HOUSES")
        results.net = Lane(results, 18, 18, 90, 29, 20)
        results.proceeds = metric(123, "Sales after cut")
        results.cost = metric(144, "Input costs")
        results.lost = metric(165, "Lost deposits")
        Divider(results, 18, 18, 193)
        heading(201, "COST COVERAGE   /   MATCHED SALES")
        results.coverage = Lane(results, 18, 18, 221, 22, 15)
        results.declared = Lane(results, 18, 18, 244, 19, 13)
        results.gaps = Lane(results, 18, 18, 264, 19, 13)
        results.open = Lane(results, 18, 18, 284, 19, 13)
        Divider(results, 18, 18, 310)
        heading(318, "ESTIMATE ONLY   /   EXCLUDED FROM NET")
        results.estimate = Lane(results, 18, 18, 338, 23, 15)
        results.estimate:SetTextColor(0.53, 0.80, 0.97)
        Lane(results, 18, 18, 362, 21, 13):SetText("Missing inputs at replacement prices, before relist losses.")
        local general, market = f.general, f.market
        local function toggle(key, title, hint, y)
            Lane(general, 18, 114, y, 22, 15):SetText(title)
            local help = Lane(general, 18, 16, y + 23, 19, 13)
            help:SetTextColor(0.82, 0.76, 0.66)
            help:SetText(hint)
            local b = CreateFlatButton(general, nil, 70, 23, "")
            b:SetPoint("TOPRIGHT", general, "TOPRIGHT", -18, -y)
            b:SetScript("OnClick", function()
                if not addon.identityReady then return end
                local record = KwikCraftDB.chars[addon:GetCharKey()]
                local feedbackText
                if key == "guide" then addon:SetLedgerGuide(not record.guide, true)
                elseif key == "notices" then record.quietSync = not record.quietSync
                elseif key == "debug" then KwikCraftDB.debug = not KwikCraftDB.debug
                elseif key == "alts" then
                    local _, reason = addon:ToggleIncludeAlts()
                    feedbackText = reason
                end
                addon:ShowLedgerConfig("general", feedbackText or ("Saved: " .. title .. "."))
            end)
            f[key] = b
        end
        Lane(general, 18, 18, 72, 18, 12):SetText("|cffffd58aTHIS CHARACTER|r")
        toggle("guide", "Ledger guide", "Show the next step above your auction tasks.", 96)
        toggle("notices", "Profession chat notices", "Announce syncs and trainer visits. Trade alerts stay on.", 147)
        Divider(general, 18, 18, 201)
        Lane(general, 18, 18, 210, 18, 12):SetText("|cffffd58aALL CHARACTERS|r")
        toggle("alts", "Include alts", "Include recipes and skills recorded on other characters.", 236)
        toggle("debug", "Debug logging", "Print extra troubleshooting details in chat.", 287)
        f.pickups = CreateFlatButton(general, nil, 124, 31, "Recipes to learn", "accent")
        f.deliveries = CreateFlatButton(general, nil, 124, 31, "Deliveries")
        f.report = CreateFlatButton(general, nil, 124, 31, "Bug report")
        f.report:SetPoint("TOPLEFT", general, "TOPLEFT", 278, -351)
        f.report:SetScript("OnClick", function() addon:ShowReport() end)
        f.deliveries:SetPoint("TOPLEFT", general, "TOPLEFT", 148, -351)
        f.deliveries:SetScript("OnClick", function() addon:ShowDeliveries() end)
        f.pickups:SetPoint("TOPLEFT", general, "TOPLEFT", 18, -351)
        f.pickups:SetScript("OnClick", function() addon:ShowRecipePickups() end)
        f.resetMail = CreateFlatButton(general, nil, 124, 31, "Reset mailbox")
        f.resetMail:SetPoint("TOPLEFT", general, "TOPLEFT", 18, -389)
        f.resetMail.tooltipText = "Drop items stuck as waiting in mail. Your real mailbox isn't touched."
        f.resetMail:SetScript("OnClick", function()
            if not addon.identityReady then return end
            local _, waiting = addon:DeliveryRows(true)
            -- A purchase made since the first click asks again.
            if f.resetArmed == waiting then
                local dropped, reason = addon:ResetMailbox()
                addon:ShowLedgerConfig("general", reason
                    or string.format("Mailbox reset: %d dropped. Sales history kept.", dropped))
                return
            end
            addon:ShowLedgerConfig("general", string.format("Drop %d waiting item%s? Collect any real mail first. "
                .. "Sales history stays.", waiting, waiting == 1 and "" or "s"))
            f.resetArmed = waiting
            f.resetMail:SetText("Confirm reset")
        end)
        Divider(f, 18, 18, 477)
        f.status = TextLane(f, "GameFontHighlight", 18, 18, 488, 37, 2)
        Lane(market, 18, 18, 70, 19, 13):SetText("Starting house   /   Next visit")
        f.options = {}
        local function option(kind, label, x)
            local b = CreateFlatButton(market, nil, 123, 28, label)
            b:SetPoint("TOPLEFT", market, "TOPLEFT", x, -94)
            b:SetScript("OnClick", function()
                if not addon.identityReady then return end
                KwikCraftDB.chars[addon:GetCharKey()].marketDefault = kind
                addon:ShowLedgerConfig("market", "Saved for this character.")
            end)
            f.options[kind] = b
        end
        option("faction", "Faction AH", 18)
        option("blackwater", "Blackwater", 148)
        option("ask", "Ask each visit", 278)
        TextLane(market, "GameFontHighlight", 18, 18, 133, 40, 2):SetText(
            "Applies next visit. WoW does not identify the house. For neutral auctions, check Blackwater first.")
        local previewHeading = Lane(market, 18, 18, 178, 24, 15)
        previewHeading:SetTextColor(0.98, 0.80, 0.43)
        previewHeading:SetText("Price preview   /   Before your first scan")
        f.previewOptions = {}
        local function previewOption(key, label, x, y, width)
            local b = CreateFlatButton(market, nil, width, 25, label)
            b:SetPoint("TOPLEFT", market, "TOPLEFT", x, -y)
            b:SetScript("OnClick", function()
                if not addon.identityReady then return end
                local record = KwikCraftDB.chars[addon:GetCharKey()]
                record.previewMarket = key
                if key == "auto" then record.previewMarket = nil end
                ClearComparison(addon.directorFrame)
                addon:ShowLedgerConfig("market", "Saved for this character.")
                if addon.directorFrame and addon.directorFrame:IsShown() and not addon:HasPendingTransaction() then
                    addon:RefreshDirectorUI()
                end
            end)
            f.previewOptions[key] = b
        end
        previewOption("auto", "Auto", 18, 209, 69)
        previewOption("off", "Off", 94, 209, 56)
        f.previewStatus = Lane(market, 159, 18, 209, 25, 12)
        for row, region in ipairs({ "us", "eu" }) do
            for col, rule in ipairs({ "pve", "pvp", "rp", "rppvp" }) do
                previewOption(region .. "-" .. rule, region:upper() .. " " .. addon.previewRules[rule],
                    18 + (col - 1) * 97, 211 + row * 30, 92)
            end
        end
        TextLane(market, "GameFontHighlight", 18, 18, 304, 39, 2):SetText(
            "Hover a Craft row for estimates. These expire after 7 days and never drive recommendations or purchases.")
        Lane(market, 18, 18, 348, 20, 13):SetText("Data by Umbral Market")
        Lane(market, 18, 18, 368, 19, 12):SetText("https://umbralmarket.com/forever")
    end
    if tab ~= "performance" and tab ~= "market" and tab ~= "scorecard" then tab = "general" end
    for _, key in ipairs({ "general", "market", "performance", "scorecard" }) do
        Visible(f[key], tab == key)
        SetFlatStyle(f[key .. "Tab"], tab == key and "selected" or "normal")
    end
    if tab == "performance" then
        local r, panel = self:GetProfitReport(), f.performance
        if not r then f:Hide(); return end
        local costed = r.sold > 0
        panel.net:SetText(costed and Coin(r.net) or "No costed sales")
        panel.proceeds:SetText(costed and Coin(r.proceeds) or "Not available")
        panel.cost:SetText(costed and Coin(r.cost) or "Not available")
        panel.lost:SetText(Coin(r.lost))
        panel.coverage:SetText(r.matched > 0 and (r.sold .. " / " .. r.matched .. " sold units costed")
            or "No matched sales")
        panel.declared:SetText(r.declared .. " costed units include manual entries.")
        panel.gaps:SetText(string.format("%d sold without cost   /   %d unmatched mail units",
            r.matched - r.sold, r.unknown - (r.matched - r.sold)))
        panel.open:SetText(r.open .. " posted units awaiting mail (all open posts)")
        panel.estimate:SetText(r.estimateNet and (Coin(r.estimateNet) .. " on " .. r.estimated .. " units")
            or "No estimate")
        feedback = r.truncated and "Partial week: only the latest 2,048 outcomes are retained."
            or "Inferred matches. Net uses costed sales less all matched deposit losses. Click Performance to refresh."
    end
    if tab == "scorecard" then
        local s, panel = self:GetScorecard(), f.scorecard
        if not s then f:Hide(); return end
        local function versus(actual, plan) return Coin(actual) .. "  /  plan " .. Coin(plan) end
        local function percent(rate) return math.floor(rate * 100 + 0.5) .. "%" end
        panel.verdict:SetText(s.verdict == "below" and "|cffff8878Selling below plan|r"
            or s.verdict == "above" and "|cff79e3b0Selling above plan|r"
            or s.verdict == "close" and "|cff79e3b0Close to plan|r" or "Too early to judge")
        panel.sale:SetText(s.sold > 0 and versus(s.sale, s.planSale) or "No planned sales yet")
        panel.net:SetText(s.costed > 0 and versus(s.net, s.planNet) or "No costed sales")
        panel.sell:SetText(s.sellPlan and (percent(s.sellActual) .. "  /  plan " .. percent(s.sellPlan))
            or "Not available")
        for i, row in ipairs(panel.items) do
            local item = s.items[i]
            row.name:SetText(item and (item.name or self:GetItemName(item.id)) or (i == 1 and "None yet" or ""))
            local gap = item and item.planSale > 0 and (item.sale / item.planSale - 1) * 100
            row.result:SetText(item and string.format("%d sold, %d back   %s", item.sold, item.returned,
                gap and string.format("%s%+.0f%%|r", gap >= 0 and "|cff79e3b0" or "|cffff8878", gap) or "-") or "")
        end
        panel.waiting:SetText(string.format("%d planned units listed   /   %d still held", s.open, s.held))
        panel.unplanned:SetText(s.unplanned .. " sold units had no saved plan.")
        feedback = s.truncated and "Partial week: only the latest 2,048 outcomes are retained."
            or "A plan is saved when you craft or buy through KwikCraft. A verdict needs 10 units over 3 listings."
    end
    local record = KwikCraftDB.chars[self:GetCharKey()]
    f.resetArmed = nil
    f.resetMail:SetText("Reset mailbox")
    local function paint(b, on)
        b:SetText(on and "On" or "Off")
        SetFlatStyle(b, on and "selected" or "normal")
    end
    paint(f.guide, record.guide)
    paint(f.notices, not record.quietSync)
    paint(f.debug, KwikCraftDB.debug)
    paint(f.alts, KwikCraftDB.includeAlts)
    local default = self:GetMarketDefault()
    f.character:SetText("Character: " .. self:GetCharKey())
    for kind, b in pairs(f.options) do SetFlatStyle(b, kind == default and "selected" or "normal") end
    local choice = KwikCraftDB.chars[self:GetCharKey()].previewMarket or "auto"
    for key, b in pairs(f.previewOptions) do SetFlatStyle(b, key == choice and "selected" or "normal") end
    local book, status, age = self:GetPreviewBook()
    f.previewStatus:SetText(book and (status .. " / " .. self:FormatAge(age) .. " old") or status)
    f.status:SetText(feedback or (tab == "general" and "Changes save immediately. Hover Learn rows for pickup tips."
        or ("Next visit: " .. f.options[default]:GetText())))
    f:Show()
end

-- Only new records opt in by default. Showing the guide never starts a scan or trade.
local function GuideEnabled()
    local chars = KwikCraftDB and KwikCraftDB.chars
    local record = chars and chars[addon:GetCharKey()]
    return record and record.guide == true
end

function addon:SetLedgerGuide(enabled, quiet)
    local record = self.identityReady and KwikCraftDB.chars[self:GetCharKey()]
    if not record then return end
    record.guide = enabled
    if enabled and self.directorFrame then self.directorFrame.showTools = false end
    if enabled and self.auctionVisit then
        self:AnchorDirectorFrame()
        self.directorFrame:Show()
    elseif enabled and not quiet then
        self:Print("Open a crafting profession, then visit the auction house. The Guide is on.")
    end
    self:RefreshDirectorUI()
end

local GuideExample

local function CreateGuide(frame, width)
    local button = CreateFlatButton(frame, nil, 84, 21, "Guide")
    button:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 6)
    button.tooltipText = "Show or hide guidance for this character. /kcraft guide brings it back."
    button:SetScript("OnClick", function() addon:SetLedgerGuide(not GuideEnabled()) end)
    frame.guideBtn = button
    local guide = CreateFrame("Frame", nil, frame)
    guide:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -60)
    guide:SetSize(width - 2 * PANEL_INSET, 85)
    ApplyDarkStyle(guide, 0.09, 0.105, 0.089, 1, 0.36, 0.39, 0.28, 1, false)
    guide.title = Lane(guide, 12, 112, 4, 21, 15)
    guide.age = Lane(guide, width - 142, 12, 5, 19, 12, "RIGHT")
    guide.math = CreateFrame("Frame", nil, guide)
    guide.math:SetAllPoints(guide)
    local function column(left, label)
        local right = width - 2 * PANEL_INSET - left - 136
        local caption = Lane(guide.math, left, right, 23, 16, 12)
        caption:SetText(label)
        caption:SetTextColor(0.84, 0.79, 0.7)
        return Lane(guide.math, left, right, 39, 22, 15)
    end
    guide.sale = column(12, "If sold at ask, after cut")
    guide.cost = column(166, "Replace mats incl. bags")
    guide.net = column(322, "Est. margin / craft")
    Lane(guide.math, 147, 292, 39, 22, 15):SetText("-")
    Lane(guide.math, 302, 138, 39, 22, 15):SetText("=")
    guide.title:SetTextColor(0.98, 0.80, 0.43)
    guide.body = Face(TextLane(guide, "GameFontHighlight", 12, 12, 26, 34, 2), 13)
    guide.tip = Lane(guide, 12, 12, 60, 19, 12)
    guide.tip:SetTextColor(0.81, 0.79, 0.68)
    guide.verdict = Lane(guide.math, 12, 12, 79, 19, 13)
    guide.verdict:SetTextColor(1, 0.82, 0.46)
    local elapsed = 0
    guide:SetScript("OnUpdate", function(self, dt)
        if not self.comparing then return end
        elapsed = elapsed + dt
        if elapsed < 1 then return end
        elapsed = 0
        GuideExample(frame, self.hovered or frame.cards[1])
    end)
    frame.guide = guide
end

-- Create the main Guided Step-by-Step AH Panel docked to AuctionHouseFrame
function addon:CreateDirectorFrame()
    if not self.identityReady then return nil end
    if self.directorFrame then
        return self.directorFrame
    end

    local cfg = self.CONFIG
    local frame = CreateFrame("Frame", "KwikCraftFrame", UIParent)
    local width = cfg.UI_WIDTH or 484
    local cardWidth = width - 2 * PANEL_INSET - SCROLL_GUTTER
    frame:SetSize(width, CARD_TOP + 88)
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    ApplyDarkStyle(frame, 0.081, 0.07, 0.057, 1.0, 0.69, 0.52, 0.28, 1.0, false)

    local band = frame:CreateTexture(nil, "BACKGROUND")
    band:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, -4)
    band:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)
    band:SetHeight(49)
    band:SetColorTexture(0.18, 0.14, 0.10, 1)
    local rock = frame:CreateTexture(nil, "BORDER")
    rock:SetAllPoints(band)
    rock:SetTexture("Interface\\FrameGeneral\\UI-Background-Rock")
    rock:SetAlpha(0.18)
    Divider(frame, 5, 5, 53)
    local emblem = frame:CreateTexture(nil, "ARTWORK")
    emblem:SetSize(31, 31)
    emblem:SetPoint("TOPLEFT", frame, "TOPLEFT", 17, -14)
    emblem:SetTexture("Interface\\AddOns\\KwikCraft\\Art\\KwikCraft.tga")
    frame.title = Lane(frame, 57, 244, 7, 24, 19)
    frame.title:SetTextColor(0.98, 0.80, 0.43)
    frame.title:SetText("KwikCraft")
    frame.marketText = Lane(frame, 58, 239, 30, 18, 12)
    frame.marketText:SetTextColor(0.89, 0.82, 0.72)
    frame.footer = Face(frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall"), 12)
    frame.footer:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 18, 8)
    frame.footer:SetTextColor(0.78, 0.72, 0.63)
    frame.footer:SetWidth(width - 126)
    frame.footer:SetJustifyH("LEFT")
    frame.footer:SetWordWrap(false)
    CreateGuide(frame, width)

    local closeBtn = CreateFlatButton(frame, nil, 24, 24, "×")
    closeBtn.tooltipText = "Close the KwikCraft panel."
    closeBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, -5)
    closeBtn:SetScript("OnClick", function() frame:Hide() end)
    frame.closeBtn = closeBtn
    local toolsBtn = CreateFlatButton(frame, "KwikCraftToolsButton", 65, 26, "Tools")
    toolsBtn.tooltipText = "Scan price gaps, refresh plans, review blockers and alts."
    toolsBtn:SetPoint("RIGHT", closeBtn, "LEFT", -7, 0)
    toolsBtn:SetScript("OnClick", function()
        frame.showTools = not frame.showTools
        addon:RefreshDirectorUI()
    end)
    frame.toolsBtn = toolsBtn
    local tools = CreateFrame("Frame", nil, frame)
    tools:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -60)
    tools:SetSize(width - 2 * PANEL_INSET, 62)
    frame.tools = tools
    local stats = CreateFrame("Frame", nil, frame)
    stats:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -60)
    stats:SetSize(width - 2 * PANEL_INSET, 48)
    frame.stats = stats
    Lane(stats, 5, 346, 2, 17, 12):SetText("|cffbeaf97Spendable|r")
    stats.cash = Lane(stats, 5, 346, 20, 25, 17)
    Lane(stats, 119, 222, 2, 17, 12):SetText("|cffbeaf97Peak batch est.|r")
    stats.net = Lane(stats, 119, 222, 20, 25, 17)
    local function metric(name, title, x)
        local button = CreateFlatButton(stats, name, 104, 48, title)
        button:SetPoint("TOPLEFT", stats, "TOPLEFT", x, 0)
        button.label:ClearAllPoints()
        button.label:SetPoint("TOP", button, "TOP", 0, -3)
        Face(button.label, 12)
        button.value = Lane(button, 3, 3, 19, 24, 15, "CENTER")
        return button
    end

    -- Cross-Alt Toggle Button in Header
    local altBtn = CreateFlatButton(tools, "KwikCraftAltToggleButton", 78, 24, "Alts: OFF")
    altBtn.tooltipText = "Include or exclude recipes and qualifications from your other characters."
    altBtn:SetPoint("TOPRIGHT", tools, "TOPRIGHT", 0, 0)
    altBtn:SetScript("OnClick", function()
        local _, reason = addon:ToggleIncludeAlts()
        if reason then addon:ShowLedgerConfig("general", reason) end
        addon:RefreshDirectorUI()
    end)
    frame.altBtn = altBtn




    frame.summaryText = Lane(tools, 3, 3, 27, 16, 12)
    frame.purseText = Lane(tools, 3, 3, 44, 16, 12)
    frame.purseText:SetTextColor(0.87, 0.80, 0.68)

    -- Top Status Banner Container
    local bannerFrame = CreateFrame("Frame", nil, frame)
    bannerFrame:SetSize(width - 2 * PANEL_INSET, 30)
    bannerFrame:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -69)
    ApplyDarkStyle(bannerFrame, 0.085, 0.090, 0.075, 0.98, 0.32, 0.30, 0.23, 1.0, false)
    frame.bannerFrame = bannerFrame

    local bannerText = TextLane(bannerFrame, "GameFontHighlightSmall", 9, 9, 4, 22, 2)
    bannerText:SetJustifyV("MIDDLE")
    frame.bannerText = bannerText

    -- Primary Action Button (Hardware Click Trigger for C_AuctionHouse.SearchForItemKeys)
    local actionBtn = CreateFlatButton(frame, "KwikCraftScanButton", 130, 26, "Scan Target Pool", "accent")
    actionBtn.tooltipText = function()
        if addon.currentState == addon.STATES.SCANNING_BATCH and addon.scanNeedsMore then
            return "Request more results for this partial batch; /kcraft skipscan leaves it unknown."
        end
        if addon.currentState == addon.STATES.SCANNING_BATCH and addon.scanUncertain then
            return "Retry the unverified batch; /kcraft skipscan leaves its listing status unknown."
        end
        return "Scan the next batch of target items at the auction house for prices."
    end
    actionBtn:SetPoint("RIGHT", toolsBtn, "LEFT", -7, 0)
    Face(actionBtn.label, 13)
    actionBtn:SetScript("OnClick", function()
        if addon:TriggerNextBatchScan() then addon:ResetCardStages(nil) end
        addon:RefreshDirectorUI()
    end)
    frame.actionBtn = actionBtn

    local neutral = CreateFlatButton(frame, nil, 130, 19, "[ ] Blackwater")
    neutral:SetPoint("TOP", actionBtn, "BOTTOM", 0, -2)
    neutral:SetScript("OnClick", function()
        local market = addon:GetMarketKind()
        if market then addon:SelectAuctionMarket(market == "faction" and "blackwater" or "faction") end
    end)
    frame.neutral = neutral
    local settings = CreateFlatButton(frame, nil, 96, 19, "Settings")
    settings:SetPoint("LEFT", neutral, "RIGHT", 7, 0)
    settings.tooltipText = "Set guide, notices, alts, auction house and preview. /kcraft config"
    settings:SetScript("OnClick", function() addon:ShowLedgerConfig() end)
    frame.configBtn = settings

    frame.marketButtons = {}
    for _, market in ipairs({ { "faction", "Faction AH", "Faction" }, { "blackwater", "Blackwater", "Blackwater" } }) do
        local kind, label, suffix = market[1], market[2], market[3]
        local button = CreateFlatButton(frame, "KwikCraftMarket" .. suffix .. "Button", 91, 26, label)
        local previous = frame.marketButtons[#frame.marketButtons]
        if previous then
            button:SetPoint("LEFT", previous, "RIGHT", 6, 0)
        else
            button:SetPoint("LEFT", actionBtn, "LEFT", 0, 0)
        end
        button.tooltipText = "Use this house for this visit. Set a default in Settings."
        button:SetScript("OnClick", function() addon:SelectAuctionMarket(kind) end)
        button:Hide()
        tinsert(frame.marketButtons, button)
    end

    local refreshBtn = CreateFlatButton(tools, "KwikCraftRefreshButton", 82, 24, "Refresh")
    refreshBtn.tooltipText = "Rebuild recommendations from current bags and cached prices without an auction scan."
    refreshBtn:SetPoint("TOPLEFT", tools, "TOPLEFT", 109, 0)
    refreshBtn:SetScript("OnClick", function() addon:RefreshRecommendations() end)
    frame.refreshBtn = refreshBtn
    local whyBtn = CreateFlatButton(tools, "KwikCraftWhyButton", 85, 24, "Blockers")
    whyBtn.tooltipText = "Print recipe evaluation blockers and the displayed task count in chat."
    whyBtn:SetPoint("LEFT", refreshBtn, "RIGHT", 6, 0)
    whyBtn:SetScript("OnClick", function() addon:PrintTaskDiagnostics() end)
    frame.whyBtn = whyBtn

    local gaps = CreateFlatButton(tools, "KwikCraftGapsButton", 103, 24, "Scan gaps")
    gaps:SetPoint("TOPLEFT", tools, "TOPLEFT", 0, 0)
    gaps.tooltipText = "Scan only missing or stale prices for learned recipes here. Continue with Scan Next Batch."
    local function scanRecipes()
        if addon:TriggerNextBatchScan(true) then addon:ResetCardStages(nil) end
        addon:RefreshDirectorUI()
    end
    gaps:SetScript("OnClick", scanRecipes)
    frame.gapsBtn = gaps
    local quick = CreateFlatButton(frame, nil, 123, 24, "Scan recipes", "accent")
    quick.tooltipText = "No other addon needed. " .. gaps.tooltipText .. " Open Tools for the full target pool."
    quick:SetScript("OnClick", scanRecipes)
    quick:Hide()
    frame.guide.scan = quick
    local cd = metric("KwikCraftCooldownsButton", "Cooldowns", 352)
    cd.tooltipText = "Compare one cast per cooldown in chat: timers, estimated margins and materials."
    cd:SetScript("OnClick", function() addon:HandleSlashCommand("cd") end)
    frame.cdBtn = cd
    local deliveries = metric("KwikCraftDeliveriesButton", "Deliveries", 240)
    deliveries.tooltipText = "Review mail reminders and reserved materials. Clear stale tracking here."
    deliveries:SetScript("OnClick", function() addon:ShowDeliveries() end)
    frame.deliveriesBtn = deliveries
    -- Bucket Filter Tabs (All | Sell | Buy | Craft)
    frame.bucketTabs = {}
    local tabWidth = (width - 2 * PANEL_INSET - 6 * #BUCKET_DEFS) / (#BUCKET_DEFS + 1)
    for i = 1, #BUCKET_DEFS do
        local def = BUCKET_DEFS[i]
        local tabName = "KwikCraftBucketTab" .. def.key
        local tab = CreateFlatButton(frame, tabName, tabWidth, TAB_HEIGHT, def.label .. " (0)")
        local tabHelp = {
            ALL = "Show the planned tasks across all categories.",
            SELL = "Show tasks with items to sell or manage.",
            BUY = "Show purchase opportunities, including those waiting for gold.",
            CRAFT = "Show profession and owned-material crafting tasks.",
        }
        Face(tab.label, 14)
        tab.tooltipText = tabHelp[def.key]
        if i == 1 then
            tab:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -TAB_TOP)
        else
            tab:SetPoint("LEFT", frame.bucketTabs[i - 1], "RIGHT", 6, 0)
        end
        tab.bucketKey = def.key
        tab.baseLabel = def.label
        tab:SetText(def.label .. " (0)")
        tab:SetScript("OnClick", function()
            addon:SetActiveBucket(def.key)
        end)
        frame.bucketTabs[i] = tab
        frame.bucketTabs[def.key] = tab
    end

    local learn = CreateFlatButton(frame, "KwikCraftLearnButton", tabWidth, TAB_HEIGHT, "Learn", "accent")
    learn:SetPoint("LEFT", frame.bucketTabs.CRAFT, "RIGHT", 6, 0)
    learn.tooltipText = "Browse trainer and catalog recipes. Hover a recipe for sources and costs."
    learn:SetScript("OnClick", function() addon:ShowRecipePickups() end)
    Face(learn.label, 14)
    frame.learnBtn = learn

    -- Recycled task rows; keep the original ordering and scroll behavior.
    frame.cards = {}
    local maxCards = cfg.MAX_TASK_CARDS or 6
    for i = 1, maxCards do
        local card = CreateTaskCard(frame, i, cardWidth)
        if i == 1 then
            card:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -CARD_TOP)
        else
            card:SetPoint("TOPLEFT", frame.cards[i - 1], "BOTTOMLEFT", 0, -CARD_GAP)
        end
        frame.cards[i] = card
        card:HookScript("OnEnter", function(row)
            frame.guide.hovered = row
            GuideExample(frame, row)
        end)
        local function leave(row)
            if frame.comparisonCard == row then ClearComparison(frame) end
            if frame.guide.hovered == row then
                frame.guide.hovered = nil
                GuideExample(frame, frame.cards[1])
            end
        end
        card:HookScript("OnLeave", leave)
        card:HookScript("OnHide", leave)
    end

    local scroll = CreateFrame("Slider", "KwikCraftCardScroll", frame)
    scroll:SetOrientation("VERTICAL")
    scroll:SetWidth(8)
    scroll:SetPoint("TOPLEFT", frame.cards[1], "TOPRIGHT", 4, 0)
    local thumb = scroll:CreateTexture(nil, "OVERLAY")
    thumb:SetSize(8, 22)
    thumb:SetColorTexture(0.55, 0.47, 0.32, 1)
    scroll:SetThumbTexture(thumb)
    scroll:SetValueStep(1)
    if scroll.SetObeyStepOnDrag then scroll:SetObeyStepOnDrag(true) end
    local track = scroll:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints(scroll)
    track:SetColorTexture(0.15, 0.15, 0.13, 0.9)
    frame.cardScrollBar = scroll
    scroll:SetScript("OnValueChanged", function(_, value)
        if frame.settingCardScroll then return end
        frame.cardOffset = math.floor(value + 0.5)
        addon:RefreshDirectorUI()
    end)
    frame:EnableMouseWheel(true)
    local function ScrollCards(_, delta)
        if not frame.cardScrollBar:IsShown() then return end
        frame.cardOffset = math.max(0, math.min(frame.cardScrollMax or 0, (frame.cardOffset or 0) - delta))
        addon:RefreshDirectorUI()
    end
    frame:SetScript("OnMouseWheel", ScrollCards)
    for _, card in ipairs(frame.cards) do
        card:EnableMouseWheel(true)
        card:SetScript("OnMouseWheel", ScrollCards)
    end

    -- Empty-state instruction label
    local emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    emptyText:SetPoint("TOP", frame, "TOP", 0, -CARD_TOP - 26)
    emptyText:SetWidth(width - 58)
    Face(emptyText, 14)
    emptyText:SetJustifyH("CENTER")
    emptyText:SetText("No actionable tasks yet.\nSync your profession window and scan the Target Pool.")
    frame.emptyText = emptyText

    frame:Hide()
    self.directorFrame = frame
    return frame
end

function addon:RefreshRecommendations()
    if not self.identityReady then return end
    if self.HasPendingTransaction and self:HasPendingTransaction()
        or self.currentState == self.STATES.SCANNING_BATCH
        or (self.activeInspectTask and self.activeInspectTask.isVerifying) then
        self:Print("Wait for the current auction operation before refreshing.")
        return false
    end
    if self.directorFrame and self.directorFrame.selectedTask then
        self:Print("Finish or deselect the current auction card before refreshing.")
        return false
    end
    for _, card in ipairs(self.directorFrame and self.directorFrame.cards or {}) do
        if card.stage == 2 then
            self:Print("Finish or deselect the current auction card before refreshing.")
            return false
        end
    end
    self.activeInspectTask, self.activeInspectItemID = nil, nil
    if self.auctionVisit then self:SyncResaleHoldings() end
    self:EvaluateTasks()
    return true
end

-- Anchor to AuctionHouseFrame when open
function addon:AnchorDirectorFrame()
    local frame = self:CreateDirectorFrame()
    if not frame then return end
    frame:ClearAllPoints()
    if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then
        frame:SetParent(AuctionHouseFrame)
        frame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 4, 0)
    else
        frame:SetParent(UIParent)
        frame:SetPoint("CENTER", UIParent, "CENTER", 260, 0)
    end
end

-- Reserve room for the open detail even while it scrolls out of view. Otherwise
-- a change in row count can clamp the offset back and trap the scroll wheel.
local function LedgerWindow(frame, tasks, cardTop, rowHeight, measured)
    local open = frame.selectedTask or frame.expandedTask
    local index
    for i, task in ipairs(tasks) do
        if task == open then index = i; break end
    end
    if not index then
        frame.selectedTask, frame.expandedTask, open = nil, nil, nil
    else
        frame.expandedTask = open
    end
    local available = (frame:GetTop() or 900) - cardTop - FOOTER - 5
    local rows, extra, pair, exit = 0, 0, nil, nil
    if open then
        extra = 116
        local n = #(open.shoppingList or {})
        local minimum = rowHeight + extra + (n > 0 and 19 + MATERIAL_HEIGHT or 0)
        if measured and not frame.selectedTask and available >= minimum + RIVAL_HEIGHT then
            pair = addon:CompareBagRecipes(measured, index)
            if pair then extra = extra + RIVAL_HEIGHT end
        end
        exit = available >= minimum + EXIT_HEIGHT and addon:GetExitPlan(open) or nil
        if exit then extra = extra + EXIT_HEIGHT end
        if n > 0 then
            local fits = math.floor((available - rowHeight - extra - 19) / MATERIAL_HEIGHT)
            rows = math.min(MAX_MATERIALS, n, math.max(1, fits))
            extra = extra + 19 + rows * MATERIAL_HEIGHT
        end
    end
    local limit = math.floor((available - extra + CARD_GAP) / (rowHeight + CARD_GAP))
    limit = math.max(1, math.min(#frame.cards, limit))
    frame.cardScrollMax = math.max(0, #tasks - limit)
    local offset = frame.cardOffset or 0
    if index and frame.revealTask == open then
        offset = math.min(index - 1, math.max(offset, index - limit))
    end
    frame.revealTask = nil
    frame.cardOffset = math.max(0, math.min(offset, frame.cardScrollMax))
    frame.settingCardScroll = true
    frame.cardScrollBar:SetMinMaxValues(0, frame.cardScrollMax)
    frame.cardScrollBar:SetValue(frame.cardOffset)
    frame.settingCardScroll = nil
    Visible(frame.cardScrollBar, frame.cardScrollMax > 0)
    return limit, open, rows, extra, pair, exit
end

-- Competing plans can claim the same stock. Show one estimate, never their sum.
local function RefreshLedgerHeader(frame, buckets, plan, needsMarket, state)
    local summary, purse, age = GetHeaderRows(addon, plan)
    frame.hasFreshPrices = age ~= nil
    frame.summaryText:SetText(summary)
    frame.purseText:SetText(purse)
    local kind = addon:GetMarketKind()
    local venue = kind == "blackwater" and "Blackwater AH" or "Faction AH"
    local prices = age and ("Price age: " .. addon:FormatAge(age)) or "No fresh prices"
    frame.marketText:SetText(kind and (venue .. "   /   " .. prices) or "Market not selected")
    local cut = math.floor((1 - addon:GetMarketNetMultiplier()) * 100 + 0.5)
    local footer = addon.activeBucket == "CRAFT" and "Ahead: one craft vs mats, %d%% cut. Sales: all houses."
        or "Estimates include %d%% AH cut. Sales cover all houses."
    frame.footer:SetText(kind and string.format(footer, cut)
        or "Prices stay separate for each market.")
    frame.stats.cash:SetText(Coin(addon:GetSpendableGold()))
    local peak, cooldowns = nil, 0
    for _, task in ipairs(buckets.CRAFT or {}) do
        if task.limitedUse then cooldowns = cooldowns + 1 end
        if task.batchNetProfit and not task.overBudget and not task.marketPriceUnknown then
            peak = math.max(peak or task.batchNetProfit, task.batchNetProfit)
        end
    end
    local sign = peak and peak >= 0 and "|cff79e3b0+" or "|cffff8878"
    frame.stats.net:SetText(peak and (sign .. Coin(peak) .. "|r") or "Unknown")
    local _, open = addon:DeliveryRows(true)
    frame.deliveriesBtn.value:SetText(open .. " open")
    frame.cdBtn.value:SetText(cooldowns .. (cooldowns == 1 and " plan" or " plans"))
    local tools = not needsMarket and frame.showTools
    local short = (frame:GetTop() or 900) < 480 and (frame.selectedTask or frame.expandedTask)
    Visible(frame.toolsBtn, not needsMarket)
    SetFlatStyle(frame.toolsBtn, tools and "selected" or "normal")
    Visible(frame.tools, tools)
    local enabled = GuideEnabled()
    frame.guideBtn:SetText(enabled and "Hide guide" or "Guide")
    local guided = enabled and addon.auctionVisit and not tools and not frame.expandedTask
        and not frame.selectedTask and not addon:HasPendingTransaction()
    Visible(frame.guide, guided)
    Visible(frame.stats, not (guided or tools or needsMarket or short))
    local banner = not guided and (needsMarket or state ~= addon.STATES.TASKS_READY and not short)
    Visible(frame.bannerFrame, banner)
    local comparing = guided and addon.activeBucket == "CRAFT" and #buckets.CRAFT > 0
    local guideHeight = comparing and 105 or 85
    frame.guide:SetHeight(guideHeight)
    local y = guided and 66 + guideHeight or tools and 128 or frame.stats:IsShown() and 115 or 60
    frame.bannerFrame:ClearAllPoints()
    frame.bannerFrame:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -y)
    if banner then y = y + 35 end
    frame.bucketTabs[1]:ClearAllPoints()
    frame.bucketTabs[1]:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -y)
    frame.cardTop = y + TAB_HEIGHT + 8
    frame.cards[1]:ClearAllPoints()
    frame.cards[1]:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_INSET, -frame.cardTop)
    frame.emptyText:ClearAllPoints()
    frame.emptyText:SetPoint("TOP", frame, "TOP", 0, -frame.cardTop - 16)
end

local function GuideStep(frame, buckets)
    if not addon:GetMarketKind() then
        return "Which market are you visiting?",
            "Pick Faction AH or Blackwater above. Each has its own prices and fees. If unsure, check first.",
            "Settings changes your default for future visits."
    end
    if KwikCraftDB.uncertainPurchase then
        return "Pause before buying again", "A previous purchase is unresolved. Check mail, bags, auctions and gold.",
            "Use /kcraft reconcile to review it. Don't assume the purchase failed."
    end
    local state, label = addon:GetState(), frame.actionBtn:GetText()
    if state == addon.STATES.SCANNING_BATCH then
        if addon.scanNeedsMore or addon.scanUncertain then
            local nextStep = frame.actionBtn.enabled and ("Click " .. label .. " to try again.")
                or "This client cannot load the rest of the batch."
            return "Incomplete prices", nextStep, "Or use /kcraft skipscan. Missing prices stay unknown."
        end
        return "Checking prices", "Wait for the auction house to reply. No purchase is needed.",
            "Each batch checks part of the list."
    end
    if state == addon.STATES.SCAN_NEXT_BATCH then
        return "Keep scanning", "Click " .. label .. ". Each click checks another group of items.",
            "Compare crafts once the last batch comes back."
    end
    if not addon:HasCachedProfessions() then
        return "Open a crafting profession once",
            "Open your recipe book, then return here. KwikCraft reads the recipes you know. No crafting required.",
            "No crafting profession? Scan Target Pool to explore resale instead."
    end
    if not frame.hasFreshPrices then
        local book, _, _, needsMarket = addon:GetPreviewBook()
        local hint = needsMarket == "choose" and "Settings: choose a market for estimates."
            or (book and (#buckets.CRAFT > 0 and "Hover a Craft row for estimates." or "Try /kcraft price <item ID>.")
                or "No extra addon needed.")
        return "What are your recipes worth?", "Scan recipes checks your crafts. " .. label
            .. " checks more items. " .. hint,
            "No gold spent. Purchases need the red Buy button.", true
    end
    if #buckets.CRAFT == 0 then
        if addon.activeBucket == "CRAFT" then
            return "When to wait", "Check the reason below before you buy materials. "
                .. "Missing evidence and a poor return are different problems.",
                "Tools > Blockers breaks down all the recipes checked."
        end
        return "No Craft plans to compare", "Open Craft for the reason. A missing price is not a loss. "
            .. "If margins are too thin, keep your materials.", "Tools > Blockers shows what held recipes back."
    end
    if addon.activeBucket == "CRAFT" then return nil end
    return "Open the Craft tab", "Hover over a recipe to see if one craft covers its materials. "
        .. "Compare another before you commit.", "Hover only. The next-step key can craft, post or cancel."
end

-- Compare the same one-craft estimate used to sort the visible rows, not the
-- batch projection. No click, inspection, second purse pass or queue mutation.
GuideExample = function(frame, card)
    local g = frame.guide
    if not g:IsShown() or not g.comparing then return end
    local entry = card and card.measure
    local task = entry and entry.task
    local now = (GetServerTime and GetServerTime()) or time()
    local age = entry and entry.age and entry.age + math.max(0, now - g.paintedAt)
    local valid = task and task == card.task and task.marketVisit == addon.auctionVisit
        and IsKnownNumber(entry.margin) and IsKnownNumber(entry.cost) and IsKnownNumber(age)
        and age <= (addon.CONFIG.PRICE_STALE_SECONDS or 3600)
    Visible(g.math, valid)
    Visible(g.body, not valid)
    g.age:SetText("")
    if not valid then
        g.title:SetText("Investigate: margin unknown")
        g.body:SetText("Use Tools > Scan gaps for missing or old prices. If the output quantity is "
            .. "unknown, reopen the profession.")
        g.tip:SetText("Don't count unpriced materials as free.")
        return
    end
    g.title:SetText("One craft: " .. (task.recipeName or task.outputName or "Unnamed recipe"))
    g.age:SetText("Oldest: " .. addon:FormatAge(age))
    g.sale:SetText(Coin(entry.margin + entry.cost))
    g.cost:SetText(Coin(entry.cost))
    g.net:SetText(Coin(entry.margin))
    local loss = entry.margin < 0
    g.net:SetTextColor(loss and 1 or 0.62, loss and 0.57 or 0.88, 0.69)
    local verdict, prices = CraftDecision(task, entry.margin, entry.cost, entry.ask, entry.vendor, entry.thin)
    g.verdict:SetText(verdict)
    local note = loss and "Est. loss before deposits" or "Pre-deposit; batch varies"
    g.tip:SetText((prices or "") .. "  /  " .. note)
end

local function RefreshGuide(frame, buckets)
    local g = frame.guide
    g.comparing = nil
    -- Expanded cards and returning players have no guide. Keep the same
    -- hardware-click control accessible there; Tools reveals the full pool.
    local guided = g:IsShown()
    local title, body, tip, quick = GuideStep(frame, buckets)
    local header = not guided and quick and frame.gapsBtn.enabled and not frame.tools:IsShown()
    g.scan:ClearAllPoints()
    if header then
        frame.actionBtn:Hide()
        g.scan:SetPoint("CENTER", frame.actionBtn, "CENTER")
    else
        g.scan:SetPoint("BOTTOMRIGHT", g, "BOTTOMRIGHT", -9, 6)
    end
    Visible(g.scan, header or (guided and quick))
    SetButtonEnabled(g.scan, quick and frame.gapsBtn.enabled)
    if not guided then return end
    if title then
        g.math:Hide()
        g.body:Show()
        g.age:SetText("")
        g.title:SetText(title)
        g.body:SetText(body)
        g.tip:SetText(tip)
    else
        g.comparing = true
        g.paintedAt = (GetServerTime and GetServerTime()) or time()
        GuideExample(frame, g.hovered or frame.cards[1])
    end
end

-- Refresh the dashboard from one selection and purse pass.
function addon:RefreshDirectorUI()
    local frame = self.directorFrame
    if not frame then
        return
    end

    ClearComparison(frame)
    local state = self:GetState()
    local color = BANNER_COLORS[state] or BANNER_COLORS.NEED_PROF_SYNC
    local market = self:GetMarketKind()
    local needsMarket = self.auctionVisit and not market
    frame.bannerText:SetText(self:GetBannerText())
    frame.bannerText:SetTextColor(color.r, color.g, color.b)
    local activeBucket = self.activeBucket or "ALL"
    local tasks, buckets, measured, plan = self:SelectDashboardTasks(activeBucket, #frame.cards, true)
    frame.capitalOrder, frame.capitalPurse = measured, plan
    RefreshLedgerHeader(frame, buckets, plan, needsMarket, state)
    SetButtonEnabled(frame.gapsBtn, market ~= nil and state ~= self.STATES.SCANNING_BATCH
        and self:GetRemainingBatchCount() == 0 and not self:HasPendingTransaction())

    if frame.altBtn then
        local includeAlts = KwikCraftDB and KwikCraftDB.includeAlts
        frame.altBtn:SetText(includeAlts and "Alts: ON" or "Alts: OFF")
    end

    local neutral = frame.neutral
    Visible(neutral, market)
    if market then
        local locked = self:MarketLocked()
        local checked = market == "blackwater"
        neutral:SetText((checked and "[x] " or "[ ] ") .. "Blackwater" .. (locked and " (locked)" or ""))
        SetFlatStyle(neutral, checked and "selected" or "normal")
        neutral.tooltipText = locked and "House locked. Close and reopen the auction house to change it."
            or "Check for neutral auctions. Uncheck for Faction. This visit only; locks on scan or trade."
    end

    -- Update Primary Action Button label and state
    if needsMarket then
        frame.actionBtn:Hide()
        SetButtonEnabled(frame.actionBtn, false)
        for _, button in ipairs(frame.marketButtons) do button:Show() end
    else
        frame.actionBtn:Show()
        for _, button in ipairs(frame.marketButtons) do button:Hide() end
    end
    if needsMarket then
        frame.actionBtn:SetText("Choose market first")
    elseif state == self.STATES.SCANNING_BATCH then
        if self.scanNeedsMore and C_AuctionHouse and C_AuctionHouse.RequestMoreBrowseResults then
            frame.actionBtn:SetText("Load More Results")
            SetButtonEnabled(frame.actionBtn, true)
        elseif self.scanUncertain then
            frame.actionBtn:SetText("Retry Unverified Batch")
            SetButtonEnabled(frame.actionBtn, true)
        else
            frame.actionBtn:SetText("Scanning Batch...")
            SetButtonEnabled(frame.actionBtn, false)
        end
    elseif state == self.STATES.SCAN_NEXT_BATCH then
        local remaining = self:GetRemainingBatchCount()
        frame.actionBtn:SetText(string.format("Scan Next Batch (%d)", remaining))
        SetButtonEnabled(frame.actionBtn, true)
    elseif state == self.STATES.TASKS_READY then
        frame.actionBtn:SetText("Rescan Target Pool")
        SetButtonEnabled(frame.actionBtn, true)
    else
        frame.actionBtn:SetText("Scan Target Pool")
        SetButtonEnabled(frame.actionBtn, true)
    end


    local totalCount = #(self.activeTasks or {})
    if frame.bucketTabs then
        for i = 1, #BUCKET_DEFS do
            local def = BUCKET_DEFS[i]
            local tab = frame.bucketTabs[i]
            if tab then
                local c = (def.key == "ALL") and totalCount or #(buckets[def.key] or {})
                local label = string.format("%s (%d)", def.label, c)
                tab:SetText(label)
                SetFlatStyle(tab, def.key == activeBucket and "selected" or "normal")
            end
        end
    end

    local cardTop = frame.cardTop or CARD_TOP
    local decisions = measured and CanCompareCraft()
    local rowHeight = CARD_HEIGHT + (decisions and DECISION_HEIGHT or 0)
    local rowLimit, open, rows, extra, pair, exit =
        LedgerWindow(frame, tasks, cardTop, rowHeight, decisions and measured)
    local stackHeight = 0

    -- Populate the recycled rows from the selected offset.
    local shownCount = 0
    for i = 1, #frame.cards do
        local card = frame.cards[i]
        local task = i <= rowLimit and tasks[i + frame.cardOffset]
        if task then
            shownCount = shownCount + 1
            if card.task ~= task then card.page = nil end
            local expanded = task == open
            card.task, card.stage = task, frame.selectedTask == task and 2 or 1
            local height = rowHeight + (expanded and extra or 0)
            card.details:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -rowHeight)
            stackHeight = stackHeight + height + CARD_GAP
            card:SetHeight(height)
            PaintRival(card.rival, expanded and pair)
            PaintExit(card.exit, expanded and exit)
            Visible(card.details, expanded)
            if expanded then
                ApplyDarkStyle(card, 0.13, 0.112, 0.086, 1, 0.64, 0.48, 0.23, 1, false)
                card.titleText:SetTextColor(0.98, 0.80, 0.43)
                card.grid:SetPoint("TOPLEFT", card.details, "TOPLEFT", 0, -26 - (pair and RIVAL_HEIGHT or 0))
                FillDetails(card, rows)
            else
                ApplyDarkStyle(card, 0.088, 0.08, 0.069, 1, 0.21, 0.18, 0.14, 1, false)
                card.titleText:SetTextColor(1, 0.94, 0.83)
            end
            local styleKey = task.taskType
            if task.isVendorFlip then
                styleKey = "VENDOR"
            elseif task.taskType == addon.TASK_TYPES.RESALE and task.isHolding then
                styleKey = "HOLD"
            end
            local badge = BADGE_LABELS[styleKey] or "[TASK]"
            local bTag = BUCKET_BADGES[task.bucket or addon:GetTaskBucket(task)] or ""
            local altPrefix = task.isAltTask
                and string.format("|cff88ccff[Alt:%s]|r ", tostring(task.ownerName or "Alt")) or ""
            local name = task.taskType == self.TASK_TYPES.RESALE and task.outputName or task.recipeName
            local casts = task.taskType ~= self.TASK_TYPES.RESALE and not task.restockHeld and task.batchCrafts
            local title = altPrefix .. (name or task.outputName or "Task")
            card.titleText:SetText(title .. (casts and ("  x" .. casts) or ""))
            if casts and (#title > 25 or card.titleText.IsTruncated and card.titleText:IsTruncated()) then
                card.titleText:SetText("x" .. casts .. "  " .. title)
            end
            local tags = activeBucket == "ALL" and (bTag .. " " .. badge .. "  ") or ""
            if task.ownedMaterials or task.isVendorFlip or task.taskType == self.TASK_TYPES.SKILL_UP then
                tags = badge .. "  "
            end
            card.tags = tags
            card.headerLeft:SetText(tags .. RowHint(task, expanded))
            local sc = STRIPE_COLORS[styleKey] or STRIPE_COLORS.PROFIT_CRAFT
            if expanded then card.stripe:SetColorTexture(0.96, 0.74, 0.38, 1)
            else card.stripe:SetColorTexture(sc.r, sc.g, sc.b, 0.55) end
            card.icon:SetTexture(self:GetTaskIconTexture(task))
            local entry = measured and measured[i + frame.cardOffset]
            card.measure = entry
            PaintDecision(card.decision, decisions and entry)
            card.netText:SetText(Headline(task, entry))
            local caption
            if entry then
                local scope = task.batchNetProfit and "Est. batch net" or "Est. net"
                caption = entry.margin and (scope .. "  /  " .. Coin(entry.margin) .. "/craft")
                    or (task.batchNetProfit and scope or "Hover for details")
            elseif task.vendorFillQty then
                caption = string.format("Net on %dx: %s", task.vendorFillQty, self:FormatGold(task.expectedProfit))
            elseif task.restockHeld then
                caption = "In bags: " .. (task.outputInBags or 0)
            elseif task.ownedMaterials then
                caption = task.ownedPrimaryMargin and "Est. net / craft" or "Hover for details"
            elseif task.marketPriceUnknown then
                caption = "Market price unknown"
            elseif self:GetExitPlan(task) then
                caption = "If all sold now"
            else
                local unit = casts and "batch" or "each"
                caption = string.format("Est. %s net (%+.0f%%)", unit, DisplayROI(task) * 100)
            end
            card.headerRight:SetText(caption)

            RenderTaskCardLines(card)
            local sales = GetSalesFooter(task)
            card.salesText:SetText(sales or "")
            if sales then card.salesText:Show() else card.salesText:Hide() end
            if card.craftBtn then
                local showCraft, craftLabel, craftEnabled, offer = GetCraftButtonState(task, card.stage)
                card.craftBtn.offer = offer
                if showCraft then
                    card.craftBtn:SetText(craftLabel)
                    SetButtonEnabled(card.craftBtn, craftEnabled)
                    card.craftBtn:Show()
                else
                    card.craftBtn:Hide()
                end
            end
            if card.postBtn then
                local postLabel, postEnabled = GetPostButtonState(task)
                card.postBtn:SetText(postLabel)
                SetButtonEnabled(card.postBtn, postEnabled)
                local craft = card.craftBtn
                local post = not (self:GetPurchaseStage(task) or craft.offer) and (postEnabled
                    or not craft:IsShown() or postLabel == "Scan Price")
                Visible(card.postBtn, post)
                local both = post and craft:IsShown()
                craft:ClearAllPoints()
                craft:SetPoint("TOPRIGHT", card.actions, "TOPRIGHT", -16, both and -24 or -34)
                craft:SetHeight(both and 24 or 33)
                SetFlatStyle(craft, craft.offer and "buy" or "accent")
                card.postBtn:ClearAllPoints()
                card.postBtn:SetPoint("TOPRIGHT", card.actions, "TOPRIGHT", -16, both and -52 or -34)
                card.postBtn:SetHeight(both and 24 or 33)
            end
            card:Show()
        else
            if card.reagentElapsed then
                card:SetScript("OnUpdate", nil)
                card.reagentElapsed = nil
            end
            card.task, card.page, card.measure = nil, nil, nil
            card.rival:Hide()
            card.exit:Hide()
            card.decision:Hide()
            if frame.guide.hovered == card then frame.guide.hovered = nil end
            card.details:Hide()
            card.stage = 1
            card:Hide()
        end
    end

    RefreshGuide(frame, buckets)
    stackHeight = shownCount > 0 and stackHeight - CARD_GAP or 84
    frame.cardScrollBar:SetHeight(stackHeight)
    frame:SetHeight(cardTop + stackHeight + FOOTER)
    if shownCount == 0 then
        if activeBucket == "CRAFT" then
            frame.emptyText:SetText(self:GetCraftEmptyText())
        elseif activeBucket == "ALL" and frame.guide:IsShown() then
            if market and state ~= self.STATES.SCANNING_BATCH and state ~= self.STATES.SCAN_NEXT_BATCH
                and frame.hasFreshPrices and self:HasCachedProfessions() and #buckets.CRAFT == 0 then
                frame.emptyText:SetText(self:GetCraftEmptyText())
            else
                frame.emptyText:SetText("Your plans will appear here.\nChecking prices never commits you to a trade.")
            end
        elseif totalCount > 0 and activeBucket ~= "ALL" then
            frame.emptyText:SetText("No tasks in this bucket right now.\nSwitch to [All] or another tab.")
        else
            frame.emptyText:SetText("No actionable tasks yet.\nSync your profession window and scan the Target Pool.")
        end
        frame.emptyText:Show()
    else
        frame.emptyText:Hide()
    end
end

-- Mailbox and vendor strip: a small bar beside the mail or vendor window saying what the
-- next-step key does there, with a button that does it. Hidden when there is nothing to do.
function addon:CreateStepStrip()
    if self.stepStrip then
        return self.stepStrip
    end
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local strip = CreateFrame("Frame", "KwikCraftStepStrip", UIParent, template)
    strip:SetSize(280, 50)
    strip:SetFrameStrata("HIGH")
    strip:EnableMouse(true)
    ApplyDarkStyle(strip, 0.045, 0.050, 0.045, 0.98, 0.48, 0.39, 0.25, 1.0, true)
    local title = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("TOPLEFT", strip, "TOPLEFT", 10, -8)
    title:SetText("|cffe0d2b5THE AUCTION LEDGER|r")
    local text = strip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    text:SetWidth(190)
    text:SetJustifyH("LEFT")
    strip.text = text
    local btn = CreateFlatButton(strip, "KwikCraftStepButton", 66, 22, "Collect", "accent")
    btn.tooltipText = function()
        if addon.merchantOpen then return "Sell the next eligible held vendor-flip stock." end
        return "Collect the next eligible auction mail, one action per click."
    end
    btn:SetPoint("RIGHT", strip, "RIGHT", -8, 0)
    -- A click is a hardware event, so the mail and merchant calls behind it are allowed
    btn:SetScript("OnClick", function()
        addon:DoNextStep()
    end)
    strip.button = btn
    strip:Hide()
    self.stepStrip = strip
    return strip
end

-- What the strip says at the open mailbox or vendor; nil when there is nothing to do there
function addon:GetStepStripText()
    if self.merchantOpen and self.GetSellableVendorStock then
        local units, value, name, tooBig, items = self:GetSellableVendorStock()
        if units > 0 and items == 1 then
            return string.format("Sell %dx [%s] for about %s", units, tostring(name), self:FormatGold(value)),
                "Sell"
        elseif units > 0 then
            return string.format("Sell %d held units of %d items for about %s; [%s] first", units, items,
                self:FormatGold(value), tostring(name)), "Sell"
        elseif tooBig then
            return string.format("[%s] shares a stack with your own; sell the bought ones by hand",
                tostring(tooBig)), nil
        end
        return nil
    end
    if self.mailOpen and self.GetCollectableMail then
        local count, gold, items = self:GetCollectableMail()
        if count > 0 then
            local parts = {}
            if gold > 0 then
                tinsert(parts, self:FormatGold(gold))
            end
            if items > 0 then
                tinsert(parts, string.format("%d item%s", items, items == 1 and "" or "s"))
            end
            return string.format("Collect %d auction mail%s: %s", count, count == 1 and "" or "s",
                table.concat(parts, ", ")), "Collect"
        end
    end
    return nil
end

function addon:RefreshStepStrip()
    local text, label = self:GetStepStripText()
    if not text then
        if self.stepStrip then
            self.stepStrip:Hide()
        end
        return
    end
    local strip = self:CreateStepStrip()
    local host = (self.merchantOpen and MerchantFrame) or (self.mailOpen and MailFrame) or nil
    strip:ClearAllPoints()
    if host and host.IsShown and host:IsShown() then
        strip:SetPoint("TOPLEFT", host, "TOPRIGHT", 4, 0)
    else
        strip:SetPoint("TOP", UIParent, "TOP", 0, -120)
    end
    strip.text:SetText(text)
    strip.button:SetText(label or "Sell")
    SetButtonEnabled(strip.button, label ~= nil)
    strip:Show()
end

-- Sales.lua sets mailOpen and merchantOpen first: it loads earlier, so its handlers run first
for _, event in ipairs({ "MAIL_SHOW", "MAIL_CLOSED", "MAIL_INBOX_UPDATE", "MERCHANT_SHOW", "MERCHANT_CLOSED" }) do
    addon:RegisterEvent(event, function(self)
        self:RefreshStepStrip()
    end)
end

-- Sold stock leaves the bags a moment after the sale
addon:RegisterEvent("BAG_UPDATE", function(self)
    if self.merchantOpen then
        self:RefreshStepStrip()
    end
end)

-- Event & Callback Wiring
-- Coalesce cache completions. Repaint text only: a full refresh can drop
-- the hovered comparison or change a live offer under the pointer.
local repaintQueued = false
local function RepaintNames()
    repaintQueued = false
    local frame = addon.directorFrame
    if not frame or not frame:IsShown() then return end
    for _, card in ipairs(frame.cards) do
        local task = card.task
        if task and card.tags and card:IsShown() then
            local open = card.details:IsShown()
            card.headerLeft:SetText(card.tags .. RowHint(task, open))
            RenderTaskCardLines(card)
            if open then
                for _, row in ipairs(card.ingredients) do
                    local step = row.material
                    if step then row.name:SetText(MaterialName(step.itemID, step.name)) end
                end
            end
            if GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(card) then
                addon:ShowTaskCardTooltip(card)
            end
        end
    end
end

local function ItemNameReady(self, _, id, success)
    if not success or not pendingNames[id] then return end
    pendingNames[id] = nil
    local name = self:ClientItemName(id)
    if not name then
        pendingNames[id] = true -- the other cache event may still be on its way
        return
    end
    self.itemNames = self.itemNames or {}
    self.itemNames[id] = name
    if repaintQueued then return end
    repaintQueued = true
    if C_Timer and C_Timer.After then C_Timer.After(0, RepaintNames) else RepaintNames() end
end
addon:RegisterEvent("ITEM_DATA_LOAD_RESULT", ItemNameReady)
addon:RegisterEvent("GET_ITEM_INFO_RECEIVED", ItemNameReady)

-- Only repaint a tooltip we still own. Never retarget a recycled row or
-- reopen a comparison dismissed by refresh, expiry or another tooltip.
addon:RegisterEvent("MODIFIER_STATE_CHANGED", function(self, _, key)
    if key ~= "LSHIFT" and key ~= "RSHIFT" and key ~= "LCTRL" and key ~= "RCTRL" then return end
    local frame = self.directorFrame
    local card = frame and frame.comparisonCard
    if card and self.activeBucket == "CRAFT" and frame.guide.hovered == card
        and GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(card) then
        self:ShowTaskCardTooltip(card)
    end
end)

addon:RegisterEvent("AUCTION_HOUSE_SHOW", function(self)
    self:RefreshWorkflowState()
    self:AnchorDirectorFrame()
    self:RefreshDirectorUI()
    self.directorFrame:Show()
end)

addon:RegisterEvent("AUCTION_HOUSE_CLOSED", function(self)
    if self.directorFrame then
        self:ResetCardStages(nil)
        self.directorFrame:Hide()
    end
end)

addon:RegisterCallback("STATE_CHANGED", function()
    addon:RefreshDirectorUI()
end)

addon:RegisterCallback("TASKS_UPDATED", function()
    addon:RefreshDirectorUI()
end)

addon:RegisterCallback("COMMODITY_DEPTH_UPDATED", function()
    if addon.activeInspectTask and addon.activeInspectTask.isVendorFlip then addon:RankTasks() end
    addon:RefreshDirectorUI()
end)

-- A purchase or post finished, failed or changed step: cards no longer waiting return to step 1
addon:RegisterCallback("PURCHASE_STATE_CHANGED", function()
    local frame = addon.directorFrame
    if frame and frame.cards then
        local selected = frame.selectedTask
        if selected and not addon:GetPurchaseStage(selected) and not selected.isVerifying
            and not (selected.verifiedCheapQty and selected.verifiedAt) then
            frame.selectedTask = nil
        end
        for i = 1, #frame.cards do
            local card = frame.cards[i]
            if card.stage == 2 and card.task and not addon:GetPurchaseStage(card.task)
                and not card.task.isVerifying and not (card.task.verifiedCheapQty and card.task.verifiedAt) then
                card.stage = 1
            end
        end
    end
    addon:RefreshDirectorUI()
end)

local function RefreshMaterialStock(self)
    if self.activeTasks and self.SyncTaskShoppingStep then
        for i = 1, #self.activeTasks do
            self:SyncTaskShoppingStep(self.activeTasks[i])
        end
        self:RefreshDirectorUI()
    end
end
addon:RegisterEvent("BAG_UPDATE", RefreshMaterialStock)
addon:RegisterEvent("BANKFRAME_OPENED", RefreshMaterialStock)
addon:RegisterEvent("PLAYERBANKSLOTS_CHANGED", RefreshMaterialStock)
