local addonName, addon = ...
addon.name = addonName or "KwikCraft"

addon.activeInspectTask = nil
addon.activeInspectItemID = nil
addon.pendingCommodityPurchase = nil
addon.pendingItemPurchase = nil
addon.pendingPost = nil
addon.lastBatchItemIDs = nil

local function Now()
    return (GetServerTime and GetServerTime()) or time()
end

-- Seconds a live listing check stays valid before a purchase must be re-inspected
local function VerifyMaxAge()
    return (addon.CONFIG and addon.CONFIG.VERIFY_MAX_AGE) or 120
end

-- Seconds before an unanswered request may be abandoned by clicking again
local function PendingTimeout()
    return (addon.CONFIG and addon.CONFIG.PENDING_TIMEOUT) or 15
end

function addon:GetListingAge(task)
    if task.verifiedItemID ~= task.targetItemID or not task.verifiedAt then return end
    local age = Now() - task.verifiedAt
    if age >= 0 and age <= VerifyMaxAge() then return age end
end

local function IsVerificationFresh(task)
    return addon:GetListingAge(task) ~= nil
end

-- Safe wrapper to construct an ItemKey for C_AuctionHouse
function addon:MakeItemKey(itemID)
    if C_AuctionHouse and C_AuctionHouse.MakeItemKey then
        return C_AuctionHouse.MakeItemKey(itemID, 0, 0, 0)
    end
    return {
        itemID = itemID,
        itemLevel = 0,
        itemSuffix = 0,
        battlePetSpeciesID = 0,
    }
end

-- Build deduplicated target pool of ItemKeys from cached professions + static conversions
function addon:BuildTargetItemPool(gapsOnly)
    self:InitDB()
    local seen = {}
    local itemIDs = {}

    local function AddItemID(id, includeVendor)
        if type(id) == "number" and id > 0 and not seen[id] and (includeVendor or not self:GetVendorPrice(id)) then
            if gapsOnly and self:GetCachedMinPrice(id) then return end
            seen[id] = true
            tinsert(itemIDs, id)
        end
    end

    local function SortedKeys()
        table.sort(itemIDs)
        local keys = {}
        for _, id in ipairs(itemIDs) do tinsert(keys, self:MakeItemKey(id)) end
        return keys
    end
    local function AddCharProfessions(charData)
        if charData and charData.professions then
            for _, prof in pairs(charData.professions) do
                if prof.recipes then
                    for outputItemID, recipe in pairs(prof.recipes) do
                        if not self:IsSoulboundItem(outputItemID, recipe) then
                            AddItemID(outputItemID)
                        end
                        if recipe.reagents then
                            for i = 1, #recipe.reagents do
                                AddItemID(recipe.reagents[i].itemID)
                            end
                        end
                    end
                end
            end
        end
    end

    -- 1. Current character's (or all alts') cached professions
    if KwikCraftDB.includeAlts then
        for _, charData in pairs(KwikCraftDB.chars) do
            AddCharProfessions(charData)
        end
    else
        local charKey = self:GetCharKey()
        AddCharProfessions(KwikCraftDB.chars[charKey])
    end

    if gapsOnly then return SortedKeys() end
    -- 2. Static conversion tables from Config.lua (only those an eligible character can perform)
    local conversions = (self.CONFIG and self.CONFIG.CONVERSIONS) or {}
    for i = 1, #conversions do
        local conv = conversions[i]
        if self:FindQualifiedChar(conv.requires, conv.outputItemID) then
            AddItemID(conv.inputItemID)
            AddItemID(conv.outputItemID)
        end
    end

    -- 3. Disenchant EV salvage targets and their output materials (Enchanting required)
    local deTargets = (self.CONFIG and self.CONFIG.DISENCHANT_TARGETS) or {}
    for i = 1, #deTargets do
        local de = deTargets[i]
        if self:FindQualifiedChar(de.requires) then
            AddItemID(de.inputItemID)
            if de.outputs then
                for j = 1, #de.outputs do
                    AddItemID(de.outputs[j].itemID)
                end
            end
        end
    end

    -- 4. Watched items and stock bought for resale
    for itemID in pairs(KwikCraftDB.watchlist) do
        AddItemID(itemID)
    end
    for itemID in pairs(self:GetResaleHoldings()) do
        AddItemID(itemID)
    end

    -- 5. Outputs and reagents of trainer recipes suggested for learning
    if self.GetSuggestionItemIDs then
        local suggestionIDs, teaching = self:GetSuggestionItemIDs()
        for i = 1, #suggestionIDs do
            AddItemID(suggestionIDs[i], teaching and teaching[suggestionIDs[i]])
        end
    end

    return SortedKeys()
end

-- Slice the target ItemKey pool into batches of CONFIG.BATCH_SIZE (45)
function addon:PrepareScanQueue(gapsOnly)
    if not self.identityReady then return false end
    wipe(self.scanQueue)
    local itemKeys = self:BuildTargetItemPool(gapsOnly)
    local batchSize = (self.CONFIG and self.CONFIG.BATCH_SIZE) or 45

    local currentBatch = {}
    for i = 1, #itemKeys do
        tinsert(currentBatch, itemKeys[i])
        if #currentBatch >= batchSize then
            tinsert(self.scanQueue, currentBatch)
            currentBatch = {}
        end
    end
    if #currentBatch > 0 then
        tinsert(self.scanQueue, currentBatch)
    end

    self:Debug(string.format("Prepared %d scan batches (batchSize=%d).", #self.scanQueue, batchSize))
    return #self.scanQueue
end

function addon:GetRemainingBatchCount()
    return (self.scanQueue and #self.scanQueue) or 0
end

-- Stage 1 Hardware Event Trigger: Pop next batch of up to 45 ItemKeys and call C_AuctionHouse.SearchForItemKeys
function addon:TriggerNextBatchScan(gapsOnly)
    if not self:RequireAuctionMarket() then return false end
    if gapsOnly and (self.currentState == self.STATES.SCANNING_BATCH or self:GetRemainingBatchCount() > 0) then
        self:Print("Finish the current scan first.")
        return false
    end
    if self.HasPendingTransaction and self:HasPendingTransaction() then
        self:Print("Wait for the current auction transaction before scanning.")
        return false
    end
    if self.activeInspectTask and self.activeInspectTask.isVerifying then
        self:Print("Wait for the current listing check before scanning.")
        return false
    end
    if not C_AuctionHouse or not C_AuctionHouse.SearchForItemKeys then
        self:Print("Auction House API unavailable. Open the Auction House first.")
        return false
    end

    if self.currentState == self.STATES.SCANNING_BATCH then
        if self.scanNeedsMore and C_AuctionHouse.RequestMoreBrowseResults then
            self.scanNeedsMore = nil
            C_AuctionHouse.RequestMoreBrowseResults()
            self:SetState(self.STATES.SCANNING_BATCH)
            return true
        end
        if self.scanUncertain and self.lastBatchItemIDs then
            local batch = {}
            for _, id in ipairs(self.lastBatchItemIDs) do tinsert(batch, self:MakeItemKey(id)) end
            self.scanUncertain = nil
            C_AuctionHouse.SearchForItemKeys(batch, {})
            self:SetState(self.STATES.SCANNING_BATCH)
            return true
        end
        self:Debug("Batch scan already in flight; ignoring click.")
        return false
    end

    if not self.scanQueue or #self.scanQueue == 0 then
        local numBatches = self:PrepareScanQueue(gapsOnly)
        if gapsOnly and numBatches == 0 then
            self:Print("No missing or stale learned recipe prices to scan here. Reopen professions to sync.")
            return false
        end
        if numBatches == 0 then
            self:Print("No target items to scan. Open your Profession window first.")
            self:SetState(self.STATES.NEED_PROF_SYNC)
            return false
        end
        -- A new scan also refreshes this character's listings, which cap the craft batches
        if C_AuctionHouse.QueryOwnedAuctions then
            pcall(C_AuctionHouse.QueryOwnedAuctions, {})
        end
    end

    local batch = tremove(self.scanQueue, 1)
    if not batch or #batch == 0 then
        return false
    end

    self.auctionVisit.locked = true -- browse replies carry no house identifier
    self.lastBatchItemIDs = {}
    self.scanNeedsMore, self.scanUncertain = nil, nil
    for i = 1, #batch do
        self.lastBatchItemIDs[i] = batch[i].itemID
    end

    self:SetState(self.STATES.SCANNING_BATCH)
    self:Debug(string.format("Querying AH batch of %d ItemKeys (%d batches remaining)...", #batch, #self.scanQueue))
    C_AuctionHouse.SearchForItemKeys(batch, {})
    return true
end

-- Skip a reply whose association or completeness cannot be established.
function addon:SkipUnverifiedScanBatch()
    if self.currentState ~= self.STATES.SCANNING_BATCH or not self.lastBatchItemIDs
        or not (self.scanUncertain or self.scanNeedsMore) then
        self:Print("There is no unverified scan batch to skip.")
        return false
    end
    if self.HasPendingTransaction and self:HasPendingTransaction() then
        self:Print("Wait for the current auction transaction before skipping a scan batch.")
        return false
    end
    self.lastBatchItemIDs, self.scanUncertain, self.scanNeedsMore = nil, nil, nil
    self:Print("Skipped an unverified batch; its listing status remains unknown.")
    if self.scanQueue and #self.scanQueue > 0 then
        self:SetState(self.STATES.SCAN_NEXT_BATCH)
    else
        self:SyncResaleHoldings()
        if self.EvaluateTasks then self:EvaluateTasks() end
        self:SetState(self.STATES.TASKS_READY)
    end
    return true
end

function addon:OnBrowseResultsUpdated()
    if not self:GetMarketKind() then return end
    if not C_AuctionHouse or not C_AuctionHouse.GetBrowseResults then
        if self.currentState == self.STATES.SCANNING_BATCH and self.lastBatchItemIDs then
            self.scanNeedsMore, self.scanUncertain = nil, true
            self:SetState(self.STATES.SCANNING_BATCH)
        end
        return
    end

    if self.currentState ~= self.STATES.SCANNING_BATCH or not self.lastBatchItemIDs then return end
    if self.HasPendingTransaction and self:HasPendingTransaction() then
        self.scanNeedsMore, self.scanUncertain = nil, true
        self:SetState(self.STATES.SCANNING_BATCH)
        return
    end
    local okFull, isFull = false, false
    if C_AuctionHouse.HasFullBrowseResults then
        okFull, isFull = pcall(C_AuctionHouse.HasFullBrowseResults)
    end
    local okResults, results = pcall(C_AuctionHouse.GetBrowseResults)
    if not okResults or type(results) ~= "table" then
        self.scanNeedsMore, self.scanUncertain = nil, true
        self:SetState(self.STATES.SCANNING_BATCH)
        return
    end
    local wanted, matched, foreign = {}, 0, false
    for _, id in ipairs(self.lastBatchItemIDs) do wanted[id] = true end
    for _, info in ipairs(results) do
        local id = info and info.itemKey and info.itemKey.itemID
        if not id or not wanted[id] then foreign = true else matched = matched + 1 end
    end
    -- With no request token, even a matching subset is only a heuristic, not proof.
    -- Never credit or complete on an empty, foreign, incomplete or unverifiable reply.
    self.scanNeedsMore, self.scanUncertain = nil, nil
    if foreign or matched == 0 or not okFull or type(isFull) ~= "boolean" then
        self.scanUncertain = true
        self:SetState(self.STATES.SCANNING_BATCH)
        return
    end
    if not isFull then
        self.scanNeedsMore = true
        self:SetState(self.STATES.SCANNING_BATCH)
        return
    end

    self:InitDB()
    local now = (GetServerTime and GetServerTime()) or time()
    local updatedCount = 0
    for _, info in ipairs(results) do
        local itemID = info.itemKey.itemID
        if type(info.minPrice) == "number" and info.minPrice > 0
            and type(info.totalQuantity) == "number" and info.totalQuantity > 0 then
            local existing = self:GetMarketData().prices[itemID]
            local deepStock = existing and existing.deepStockUnderTarget or 0
            self:GetMarketData().prices[itemID] = {
                minPrice = info.minPrice,
                totalQuantity = info.totalQuantity,
                deepStockUnderTarget = deepStock,
                timestamp = now,
                matchedBrowseBatch = true,
            }
            if self.RecordPriceSample then self:RecordPriceSample(itemID, info.minPrice, now) end
            updatedCount = updatedCount + 1
        end
    end
    self.lastBatchItemIDs = nil

    self:Debug(string.format("Browse results updated: %d items recorded.", updatedCount))

    if self.scanQueue and #self.scanQueue > 0 then
        self:SetState(self.STATES.SCAN_NEXT_BATCH)
    else
        -- Bags are certainly loaded here, so stock that left them can be forgotten safely
        self:SyncResaleHoldings()
        if self.EvaluateTasks then
            self:EvaluateTasks()
        end
        self:SetState(self.STATES.TASKS_READY)
    end

    self:FireCallback("PRICES_UPDATED", updatedCount)
end

-- Stage 2 (Click 1): Hardware-triggered Commodity Depth Inspection
function addon:InspectTaskCommodity(task)
    if not self:RequireAuctionMarket(task) then return false end
    if self.currentState == self.STATES.SCANNING_BATCH then
        self:Print("Finish or skip the active scan batch before inspecting listings.")
        return false
    end
    if not task or task.ownedMaterials or not task.targetItemID then
        return false
    end
    if task.vendorLine and not task.canBuyMaterial then return false end
    if not C_AuctionHouse or not C_AuctionHouse.SendSearchQuery then
        self:Print("Auction House commodity query API unavailable.")
        return false
    end

    -- Starting a new inspection abandons any quote that has not been confirmed
    local quote = self.pendingCommodityPurchase
    if quote and quote.stage ~= "CONFIRMING" then
        self:CancelUnconfirmedQuote()
        self.pendingCommodityPurchase = nil
    end

    self.auctionVisit.locked = true
    self.activeInspectTask = task
    self.activeInspectItemID = task.targetItemID
    task.verifiedCheapQty = nil
    task.verifiedAt = nil
    task.verifiedItemID = nil
    task.reagentInspection = nil
    task.isVerifying = true
    task.vendorFillQty, task.vendorFillCost = nil, nil
    task.inspectStartedAt = Now()

    local itemKey = self:MakeItemKey(task.targetItemID)
    self:Debug(string.format("Inspecting commodity depth for %s (itemID=%d, maxUnitBuy=%d)",
        tostring(task.targetItemName), task.targetItemID, task.maxUnitBuy or 0))

    C_AuctionHouse.SendSearchQuery(itemKey, {}, false)
    return true
end

local function IsPositiveInteger(value)
    return type(value) == "number" and value > 0 and value < math.huge and value == math.floor(value)
end

-- Calculate cumulative quantity available at or below maxUnitBuy from live CommoditySearchResults
function addon:ComputeCommodityDepth(itemID, maxUnitBuy, captureTiers)
    if not self:GetMarketKind() then return 0, nil end
    if not C_AuctionHouse or not C_AuctionHouse.GetNumCommoditySearchResults then
        return 0, nil
    end

    local numResults = C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
    local cumulativeQty = 0
    local lowestUnitPrice = nil
    local tiers
    if captureTiers and C_AuctionHouse.HasFullCommoditySearchResults then
        local ok, full = pcall(C_AuctionHouse.HasFullCommoditySearchResults, itemID)
        if ok and full == true then tiers = {} end
    end
    local withinDepth = true
    local now = (GetServerTime and GetServerTime()) or time()

    self:InitDB()
    self:GetMarketData().competitors[itemID] = self:GetMarketData().competitors[itemID] or {}
    wipe(self:GetMarketData().competitors[itemID])

    for i = 1, numResults do
        local result = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
        if tiers then
            local price, qty = result and result.unitPrice, result and result.quantity
            if not IsPositiveInteger(price) or not IsPositiveInteger(qty) or result.itemID ~= itemID then
                tiers = nil -- An unreadable tier cannot establish the cheapest exact fill.
            elseif maxUnitBuy and price <= maxUnitBuy then
                if result.containsOwnerItem or result.containsAccountItem then
                    tiers = nil -- The display cannot prove how many of these units are purchasable.
                else
                    tiers[#tiers + 1] = { price = price, qty = qty }
                end
            end
        end
        if withinDepth and result and IsPositiveInteger(result.unitPrice) and IsPositiveInteger(result.quantity) then
            if not lowestUnitPrice or result.unitPrice < lowestUnitPrice then
                lowestUnitPrice = result.unitPrice
            end

            if result.owners and #result.owners > 0 then
                for o = 1, #result.owners do
                    local seller = result.owners[o]
                    if seller then
                        self:GetMarketData().competitors[itemID][seller] = result.unitPrice
                    end
                end
            end

            if not maxUnitBuy or result.unitPrice <= maxUnitBuy then
                cumulativeQty = cumulativeQty + result.quantity
            else
                -- Leave the existing purchase-depth behavior alone. A complete indicative
                -- book needs all returned rows and is sorted independently below.
                withinDepth = false
            end
        end
        if not withinDepth and not tiers then break end
    end
    if tiers then
        table.sort(tiers, function(a, b) return a.price < b.price end)
        if tiers[1] then lowestUnitPrice = tiers[1].price end
    end

    -- Update cached price entry with verified deep stock and live minPrice
    local priceEntry = self:GetMarketData().prices[itemID] or {
        minPrice = lowestUnitPrice or 0,
        totalQuantity = cumulativeQty,
        deepStockUnderTarget = cumulativeQty,
        timestamp = now,
    }
    if lowestUnitPrice and lowestUnitPrice > 0 then
        priceEntry.minPrice = lowestUnitPrice
        priceEntry.timestamp = now
        priceEntry.matchedBrowseBatch = nil
        if self.RecordPriceSample then
            self:RecordPriceSample(itemID, lowestUnitPrice, now)
        end
    end
    priceEntry.deepStockUnderTarget = cumulativeQty
    priceEntry.matchedBrowseBatch = nil
    self:GetMarketData().prices[itemID] = priceEntry

    return cumulativeQty, lowestUnitPrice, tiers
end

-- Revalue the eligible fill, not the entire advertised pool.
local function UpdateVendorEstimate(task, qty, cost)
    if not task.isVendorFlip or task.isHolding then return end
    local profit = 0
    if cost and qty and qty > 0 then profit = math.max(0, task.vendorPrice * qty - cost) end
    task.expectedProfit = profit
    task.priorityScore = profit > 0 and profit * (1 + math.min(profit / cost, 1.5)) or 0
    task.vendorFillQty = profit > 0 and qty or nil
    task.vendorFillCost = profit > 0 and cost or nil
end
function addon:OnCommoditySearchResultsUpdated(itemID)
    if not self:GetMarketKind() then return end
    local task = self.activeInspectTask
    local targetID = itemID
    if not task or not task.isVerifying or not targetID or self.activeInspectItemID ~= targetID
        or task.targetItemID ~= targetID then return end
    local maxUnitBuy = task.maxUnitBuy
    local verifiedQty, liveMinPrice, tiers = self:ComputeCommodityDepth(targetID, maxUnitBuy,
        task.shoppingList or task.ownedLine or task.isVendorFlip)

    if task and task.targetItemID == targetID then
        task.isVerifying = false
        task.isNonCommodity = false
        task.verifiedCheapQty = verifiedQty
        task.verifiedAt = Now()
        task.verifiedItemID = targetID
        task.reagentInspection = tiers and { itemID = targetID, cap = maxUnitBuy, at = task.verifiedAt, tiers = tiers }
            or nil
        if liveMinPrice then
            task.liveUnitPrice = liveMinPrice
        end
        self:Debug(string.format("Verified commodity depth for itemID=%d: %d units <= %s (liveMin=%s)",
            targetID, verifiedQty, self:FormatGold(maxUnitBuy or 0), self:FormatGold(liveMinPrice or 0)))
        if task.isVendorFlip then
            local qty = math.min(verifiedQty, task.needQty)
            UpdateVendorEstimate(task, qty, self:GetInspectedReagentCost(task, qty))
        end
    end

    self:FireCallback("COMMODITY_DEPTH_UPDATED", targetID, verifiedQty, liveMinPrice)
end

-- Confirmation and display share the same expiry for an actual server quote.
function addon:GetCommodityQuoteAge(quote)
    if not quote or quote.stage ~= "QUOTED" or not quote.quotedAt or not IsPositiveInteger(quote.quotedTotal) then
        return nil
    end
    local age = Now() - quote.quotedAt
    if age >= 0 and age <= PendingTimeout() then return age end
end

-- Display only: prefer an actual server total for this exact line, then the captured tiers.
function addon:GetInspectedReagentCost(task, qty)
    if not task or not self:GetMarketKind() or self.activeInspectTask ~= task
        or self.activeInspectItemID ~= task.targetItemID
        or task.verifiedItemID ~= task.targetItemID or task.isVerifying or task.isNonCommodity
        or not IsPositiveInteger(qty) or not IsPositiveInteger(task.maxUnitBuy) then
        return nil
    end
    local now = Now()
    local quote = self.pendingCommodityPurchase
    if quote and quote.task == task and quote.stage == "QUOTED" then
        local age = self:GetCommodityQuoteAge(quote)
        if age and quote.itemID == task.targetItemID and quote.qty == qty and quote.maxUnitBuy == task.maxUnitBuy then
            return quote.quotedTotal, age, "Server quote"
        end
        return nil -- A quote for a different quantity is not a price for this shortfall.
    end
    local book = task.reagentInspection
    if not IsVerificationFresh(task) or not book or book.itemID ~= task.targetItemID or book.cap ~= task.maxUnitBuy
        or book.at ~= task.verifiedAt or now < book.at then
        return nil
    end
    local remaining, total = qty, 0
    for _, tier in ipairs(book.tiers) do
        local take = math.min(remaining, tier.qty)
        total = total + take * tier.price
        remaining = remaining - take
        if remaining == 0 then return total, now - book.at, "Indicative" end
    end
end

-- Calculate available non-commodity auctions at or below maxUnitBuy from live ItemSearchResults
function addon:ComputeItemSearchDepth(itemID, maxUnitBuy, maxQty)
    if not self:GetMarketKind() then return 0, nil end
    if not C_AuctionHouse or not C_AuctionHouse.GetNumItemSearchResults then
        return 0, nil, nil, nil, nil
    end

    local itemKey = self:MakeItemKey(itemID)
    local numResults = C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0
    local cumulativeQty = 0
    local lowestUnitPrice = nil
    local bestAuctionID = nil
    local bestBuyoutAmount = nil
    local bestUnitPrice = nil
    local bestQty = nil
    local now = (GetServerTime and GetServerTime()) or time()

    for i = 1, numResults do
        local result = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
        if result and result.buyoutAmount and result.buyoutAmount > 0 and not result.containsOwnerItem then
            -- A row can group identical items. Its buyout is the price of one, and a bid buys one.
            local qty = (result.quantity and result.quantity > 0) and result.quantity or 1
            local unitPrice = result.buyoutAmount
            if not lowestUnitPrice or unitPrice < lowestUnitPrice then
                lowestUnitPrice = unitPrice
            end
            if (not maxUnitBuy or unitPrice <= maxUnitBuy) and (not maxQty or maxQty >= 1) then
                cumulativeQty = cumulativeQty + qty
                if result.auctionID and (not bestUnitPrice or unitPrice < bestUnitPrice) then
                    bestUnitPrice = unitPrice
                    bestAuctionID = result.auctionID
                    bestBuyoutAmount = result.buyoutAmount
                    bestQty = 1
                end
            end
        end
    end

    self:InitDB()
    local priceEntry = self:GetMarketData().prices[itemID] or {
        minPrice = lowestUnitPrice or 0,
        totalQuantity = cumulativeQty,
        deepStockUnderTarget = cumulativeQty,
        timestamp = now,
    }
    if lowestUnitPrice and lowestUnitPrice > 0 then
        priceEntry.minPrice = lowestUnitPrice
        priceEntry.timestamp = now
        priceEntry.matchedBrowseBatch = nil
        if self.RecordPriceSample then
            self:RecordPriceSample(itemID, lowestUnitPrice, now)
        end
    end
    priceEntry.deepStockUnderTarget = cumulativeQty
    priceEntry.matchedBrowseBatch = nil
    self:GetMarketData().prices[itemID] = priceEntry

    return cumulativeQty, lowestUnitPrice, bestAuctionID, bestBuyoutAmount, bestQty
end

-- Process ITEM_SEARCH_RESULTS_UPDATED (non-commodity items)
function addon:OnItemSearchResultsUpdated(itemKey)
    if not self:GetMarketKind() then return end
    local task = self.activeInspectTask
    local targetID = itemKey and itemKey.itemID
    if not task or not task.isVerifying or not targetID or self.activeInspectItemID ~= targetID
        or task.targetItemID ~= targetID then return end
    local maxUnitBuy = task.maxUnitBuy
    local verifiedQty, liveMinPrice, bestAuctionID, bestBuyout, bestQty =
        self:ComputeItemSearchDepth(targetID, maxUnitBuy, task.needQty)

    if task and task.targetItemID == targetID then
        task.isVerifying = false
        task.isNonCommodity = true
        task.reagentInspection = nil
        task.verifiedCheapQty = verifiedQty
        task.verifiedAt = Now()
        task.verifiedItemID = targetID
        task.bestAuctionID = bestAuctionID
        task.bestBuyoutAmount = bestBuyout
        task.bestAuctionQty = bestQty
        UpdateVendorEstimate(task, bestQty, bestBuyout)
        if liveMinPrice then
            task.liveUnitPrice = liveMinPrice
        end
        self:Debug(string.format("Verified non-commodity listings for itemID=%d: %d units <= %s (auctionID=%s)",
            targetID, verifiedQty, self:FormatGold(maxUnitBuy or 0), tostring(bestAuctionID)))
    end

    self:FireCallback("COMMODITY_DEPTH_UPDATED", targetID, verifiedQty, liveMinPrice)
end

-- Which purchase step a task is waiting on: QUOTING, QUOTED, CONFIRMING, BIDDING or nil
function addon:GetPurchaseStage(task)
    local commodity = self.pendingCommodityPurchase
    if commodity and commodity.task and (commodity.task == task or commodity.task.ownedParent == task) then
        return commodity.stage
    end
    local item = self.pendingItemPurchase
    if item and item.task and (item.task == task or item.task.ownedParent == task) then
        return "BIDDING"
    end
    return nil
end

function addon:HasPendingTransaction()
    return self.pendingCommodityPurchase ~= nil or self.pendingItemPurchase ~= nil or self.pendingPost ~= nil
end

-- Persist only the intent, not a task reference: the server outcome remains unknown until confirmed.
function addon:MarkPurchaseUncertain(pending, kind)
    self:InitDB()
    KwikCraftDB.uncertainPurchase = {
        kind = kind, itemID = pending.itemID, qty = pending.qty, amount = pending.quotedTotal or pending.amount,
        auctionID = pending.auctionID, charKey = self:GetCharKey(), timestamp = Now(),
    }
end

function addon:PrintUncertainPurchase()
    local record = KwikCraftDB and KwikCraftDB.uncertainPurchase
    if not record then return false end
    self:Print(string.format("Purchase outcome unknown: item #%s, quantity %s, character %s. "
        .. "Check mailbox, bags, auctions and gold, then /kcraft reconcile checked. No ledger result is assumed.",
        tostring(record.itemID), tostring(record.qty), tostring(record.charKey)))
    return true
end

-- Credit a purchase the server has confirmed to the task's shopping step
function addon:CreditPurchase(task, itemID, qty, total, bagAtPurchase)
    if not task then
        return
    end
    self:TrackPaidStock(task, itemID, qty, total, bagAtPurchase)
    local parent = task.ownedParent or task
    for _, line in ipairs(parent.shoppingList or {}) do
        if line.itemID == itemID then
            self:ReserveMaterials(parent, itemID, qty, bagAtPurchase, Now())
            if parent.receiptKey then
                local market = self:GetMarketData()
                market.materialReceipts = market.materialReceipts or {}
                local lots = market.materialReceipts[itemID] or {}
                market.materialReceipts[itemID] = lots
                local prior = lots[parent.receiptKey]
                lots[parent.receiptKey] = { qty = (prior and prior.qty or 0) + qty,
                    total = (prior and prior.total or 0) + total }
            end
            for _, other in ipairs(self.activeTasks or {}) do
                if other ~= parent and other.shoppingList then self:SyncTaskShoppingStep(other) end
            end
            break
        end
    end
    if task.ownedParent then
        parent.ownedBuyProxy = nil
        self:SyncTaskShoppingStep(parent)
        return
    end
    task.purchasedQty = (task.purchasedQty or 0) + qty
    if task.taskType == self.TASK_TYPES.RESALE then
        task.vendorFillQty, task.vendorFillCost = nil, nil
        task.cardSpend = (task.cardSpend or 0) + total
        self:AddResaleHolding(itemID, qty, total, task.outputUnitPrice, task.outputName, task.isVendorFlip)
    end
    task.verifiedCheapQty = nil
    task.verifiedAt = nil
    task.verifiedItemID = nil
    task.bestAuctionID = nil
    task.bestBuyoutAmount = nil
    task.bestAuctionQty = nil
    if task.shoppingList and self.SyncTaskShoppingStep then
        self:SyncTaskShoppingStep(task)
    elseif task.taskType == self.TASK_TYPES.RESALE then
        self:SyncResaleTask(task)
    end
end

-- Release a commodity quote that has not been confirmed yet
function addon:CancelUnconfirmedQuote()
    local commodity = self.pendingCommodityPurchase
    if commodity and commodity.stage ~= "CONFIRMING" and C_AuctionHouse
        and C_AuctionHouse.CancelCommoditiesPurchase then
        self.directorCall = "CancelCommoditiesPurchase"
        C_AuctionHouse.CancelCommoditiesPurchase()
        self.directorCall = nil
    end
end

-- Drop every in-flight purchase or post without recording anything
function addon:ResetPendingTransactions(reason)
    local commodity = self.pendingCommodityPurchase
    local hadAny = self:HasPendingTransaction()
    self:CancelUnconfirmedQuote()
    local unresolved = (commodity and commodity.stage == "CONFIRMING") or self.pendingItemPurchase ~= nil
        or self.pendingPost ~= nil
    if commodity and commodity.stage == "CONFIRMING" then
        self:MarkPurchaseUncertain(commodity, "commodity")
    elseif self.pendingItemPurchase then
        self:MarkPurchaseUncertain(self.pendingItemPurchase, "item")
    end
    self.pendingCommodityPurchase = nil
    self.pendingItemPurchase = nil
    self.pendingPost = nil
    if hadAny then
        if unresolved then
            self:Print(string.format(
                "%s before the server answered. Nothing was recorded; check your bags and auctions.",
                reason or "Request dropped"
            ))
        end
        self:FireCallback("PURCHASE_STATE_CHANGED")
    end
end

-- Purchases are paid from the gold above the reserve, never from the reserve itself
local function CanAfford(total)
    local spendable = addon:GetSpendableGold()
    return spendable == nil or spendable >= total
end

local function ReserveNote()
    local _, reserve = addon:GetSpendableGold()
    if reserve <= 0 then
        return ""
    end
    return string.format(" while keeping %s back", addon:FormatGold(reserve))
end

-- Recheck the actual remaining reagent need immediately before quoting or buying.
local function RefreshPurchaseNeed(task)
    local allMail = KwikCraftDB and KwikCraftDB.pendingOwnedMail
    local ownMail = allMail and allMail[addon:GetCharKey()]
    local delivery = ownMail and ownMail[task.targetItemID]
    if delivery and not (delivery.scoped and (task.ownedParent or (task.shoppingList and #task.shoppingList > 0))) then
        addon:Print("This ingredient has an outstanding delivery. Open the mailbox and collect it normally.")
        return false
    end
    if task.ownedParent then
        addon:SyncTaskShoppingStep(task.ownedParent)
        local line = task.ownedLine
        if not line or line ~= task.ownedParent.ownedBuyLine or line.itemID ~= task.targetItemID then return false end
        task.needQty = line.needQty or 0
        return task.needQty > 0
    end
    if task.shoppingList and #task.shoppingList > 0 then
        local target = task.targetItemID
        addon:SyncTaskShoppingStep(task)
        return task.canBuyMaterial and task.targetItemID == target and (task.needQty or 0) > 0
    end
    return true
end

-- Shared by the server quote, the confirmation click, and non-commodity buyouts.
local function WithinPlan(task, itemID, qty, amount)
    if not task or task.targetItemID ~= itemID or not IsPositiveInteger(qty)
        or not IsPositiveInteger(amount) then return false end
    if task.taskType == addon.TASK_TYPES.RESALE then
        local cfg = addon.CONFIG
        if not task.isVendorFlip then
            local ref = addon:GetReferencePrice(itemID)
            if ref and ref.sliding or task.refPrice and (not ref or not ref.usable or not ref.exit
                or ref.exit < task.refPrice) then
                addon:Print("Purchase stopped: resale price weakened. Refresh before buying.")
                return false
            end
        end
        local cap = task.isVendorFlip and cfg.VENDOR_FLIP_MAX_SPEND or cfg.SNIPE_MAX_SPEND
        if amount + (task.cardSpend or 0) > cap or amount > qty * task.maxUnitBuy then
            addon:Print("Purchase stopped: above this card's spending limit.")
            return false
        end
        if task.isVendorFlip then
            UpdateVendorEstimate(task, qty, amount)
            if task.expectedProfit < cfg.VENDOR_FLIP_MIN_PROFIT or task.expectedProfit <= 0 then
                addon:Print("Purchase stopped: the vendor payout no longer covers the profit minimum.")
                return false
            end
        end
    end
    if task.plannedFloor then
        local line = task.shoppingList[task.shoppingIndex]
        local _, passes = addon:BatchProjection(task, line, qty, amount)
        if not line or line.itemID ~= itemID or not passes then
            addon:Print("Purchase stopped: the whole batch no longer meets its margin. Refresh or try a lower price.")
            return false
        end
    end
    return true
end
-- Buyout of a single non-commodity auction; recorded only when the server reports completion
function addon:ExecuteItemBuyout(task)
    if self:OtherAuctionPending(false) then return false end
    if not self:RequireAuctionMarket(task) then return false end
    if KwikCraftDB and KwikCraftDB.uncertainPurchase then
        self:PrintUncertainPurchase()
        return false
    end
    if not task or not RefreshPurchaseNeed(task) or not IsVerificationFresh(task) then return false end
    if not C_AuctionHouse.PlaceBid or not C_AuctionHouse.GetNumItemSearchResults then
        self:Print("Auction House buyout API unavailable.")
        return false
    end
    local itemKey = self:MakeItemKey(task.targetItemID)
    if (C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0) <= 0 then
        self:Print(string.format("No live listings loaded for [%s]. Click Inspect again before buying.",
            tostring(task.targetItemName)))
        return false
    end

    -- Re-read the live listings so the auction and price are current at click time
    local verifiedQty, liveMinPrice, auctionID, buyout, qty =
        self:ComputeItemSearchDepth(task.targetItemID, task.maxUnitBuy, task.needQty)
    local changed = task.bestAuctionID and (task.bestAuctionID ~= auctionID
        or task.bestBuyoutAmount ~= buyout or task.bestAuctionQty ~= qty)
    task.verifiedCheapQty = verifiedQty
    task.bestAuctionID = auctionID
    task.bestBuyoutAmount = buyout
    task.bestAuctionQty = qty
    if not auctionID or not buyout or buyout <= 0 then
        self:Print(string.format("No [%s] listed at or below %s (live floor: %s). Purchase aborted.",
            tostring(task.targetItemName), self:FormatGold(task.maxUnitBuy or 0), self:FormatGold(liveMinPrice or 0)))
        return false
    end
    if changed then
        self:Print("Listing changed. Review the new quantity and price before buying.")
        return false
    end
    if not WithinPlan(task, task.targetItemID, qty, buyout) then return false end
    if not CanAfford(buyout) then
        self:Print(string.format("Not enough gold to buy [%s] for %s%s.",
            tostring(task.targetItemName), self:FormatGold(buyout), ReserveNote()))
        return false
    end

    self.pendingItemPurchase = {
        task = task,
        itemID = task.targetItemID,
        auctionID = auctionID,
        amount = buyout,
        qty = qty or 1,
        bagAtPurchase = self:GetBagItemCount(task.targetItemID),
        startedAt = Now(),
    }
    self:MarkPurchaseUncertain(self.pendingItemPurchase, "item")
    self:Print(string.format("Buying out %dx [%s] for %s; waiting for the server to confirm...",
        qty or 1, tostring(task.targetItemName), self:FormatGold(buyout)))
    self.auctionVisit.locked = true
    self:TraceTrade("BID", self.pendingItemPurchase)
    self.directorCall = "PlaceBid"
    C_AuctionHouse.PlaceBid(auctionID, buyout)
    self.directorCall = nil
    self:FireCallback("PURCHASE_STATE_CHANGED", task)
    return true
end

-- Second click of a commodity purchase: accept the quote the server returned
function addon:ConfirmPendingCommodityPurchase()
    if self:OtherAuctionPending(false) then return false end
    if not self:RequireAuctionMarket() then return false end
    if KwikCraftDB and KwikCraftDB.uncertainPurchase then
        self:PrintUncertainPurchase()
        return false
    end
    local pending = self.pendingCommodityPurchase
    if not pending or pending.stage ~= "QUOTED" or not C_AuctionHouse
        or not C_AuctionHouse.ConfirmCommoditiesPurchase then
        return false
    end
    if not self:RequireAuctionMarket(pending.task) then return false end
    if not self:GetCommodityQuoteAge(pending) then
        self:Print("Quote expired or missing a server total. Nothing was bought; get a new quote.")
        self:ResetPendingTransactions()
        return false
    end
    if not pending.task or pending.task.targetItemID ~= pending.itemID or not RefreshPurchaseNeed(pending.task)
        or pending.task.targetItemID ~= pending.itemID
        or (pending.task.needQty and pending.qty > pending.task.needQty) then
        self:Print("Materials changed since the quote; purchase cancelled. Inspect again if needed.")
        self:ResetPendingTransactions()
        return false
    end
    if not WithinPlan(pending.task, pending.itemID, pending.qty, pending.quotedTotal) then
        self:ResetPendingTransactions()
        return false
    end
    if not CanAfford(pending.quotedTotal or 0) then
        self:Print(string.format("Not enough gold for the quoted %s%s. Purchase cancelled.",
            self:FormatGold(pending.quotedTotal or 0), ReserveNote()))
        self:ResetPendingTransactions()
        return false
    end
    pending.stage = "CONFIRMING"
    self:TraceTrade("CONFIRM", pending)
    pending.confirmedAt = Now()
    pending.bagAtPurchase = self:GetBagItemCount(pending.itemID)
    self:MarkPurchaseUncertain(pending, "commodity")
    self:Print(string.format("Confirming %dx %s for %s; waiting for the server...",
        pending.qty, tostring(pending.task and pending.task.targetItemName), self:FormatGold(pending.quotedTotal or 0)))
    self.auctionVisit.locked = true
    self.directorCall = "ConfirmCommoditiesPurchase"
    C_AuctionHouse.ConfirmCommoditiesPurchase(pending.itemID, pending.qty)
    self.directorCall = nil
    self:FireCallback("PURCHASE_STATE_CHANGED", pending.task)
    return true
end

-- Stage 2 (Click 2 and 3): hardware-triggered purchase.
-- Commodities take two clicks: the first requests a server quote, the second confirms it once
-- the quote is known to be within the task's limit. Nothing is credited until the server reports success.
function addon:ExecuteTaskCommodityPurchase(task)
    if self:OtherAuctionPending(false) then return false end
    if not self:RequireAuctionMarket(task) then return false end
    if task and task.ownedMaterials then return false end
    if not task or not task.targetItemID then
        return false
    end
    if self.currentState == self.STATES.SCANNING_BATCH then
        self:Print("Finish or skip the active scan batch before buying.")
        return false
    end
    if KwikCraftDB and KwikCraftDB.uncertainPurchase
        and not self.pendingCommodityPurchase and not self.pendingItemPurchase then
        self:PrintUncertainPurchase()
        return false
    end
    if not C_AuctionHouse then
        self:Print("Auction House API unavailable. Open the Auction House first.")
        return false
    end
    if task.isHolding then
        self:Print(string.format("[%s] is no longer cheap enough to buy more. Use Post to relist what you hold.",
            tostring(task.targetItemName)))
        return false
    end

    local pending = self.pendingCommodityPurchase
    if pending then
        if pending.task == task and pending.stage == "QUOTED" then
            return self:ConfirmPendingCommodityPurchase()
        end
        local since = pending.confirmedAt or pending.startedAt or Now()
        if (Now() - since) < PendingTimeout() then
            self:Print("A purchase is still waiting on the server. Give it a moment.")
            return false
        end
        self:ResetPendingTransactions("Purchase request timed out")
        return false
    end
    if self.pendingItemPurchase then
        if (Now() - (self.pendingItemPurchase.startedAt or Now())) < PendingTimeout() then
            self:Print("A buyout is still waiting on the server. Give it a moment.")
            return false
        end
        self:ResetPendingTransactions("Buyout request timed out")
        return false
    end

    if not RefreshPurchaseNeed(task) then
        self:Print("Materials changed; inspect the current shortage before buying.")
        return false
    end

    if not IsVerificationFresh(task) then
        self:Print(string.format("Listings for [%s] have not been checked in the last %d seconds. Click Inspect first.",
            tostring(task.targetItemName), VerifyMaxAge()))
        return false
    end

    if task.isNonCommodity then
        return self:ExecuteItemBuyout(task)
    end

    if not C_AuctionHouse.StartCommoditiesPurchase or not C_AuctionHouse.ConfirmCommoditiesPurchase then
        self:Print("Auction House commodity purchase API unavailable.")
        return false
    end

    -- Re-check the live price tiers when they are still loaded; otherwise rely on the recent inspection
    local verifiedQty = task.verifiedCheapQty
    local liveMinPrice = task.liveUnitPrice
    local hasLiveResults = C_AuctionHouse.GetNumCommoditySearchResults
        and (C_AuctionHouse.GetNumCommoditySearchResults(task.targetItemID) or 0) > 0
    if hasLiveResults then
        verifiedQty, liveMinPrice = self:ComputeCommodityDepth(task.targetItemID, task.maxUnitBuy)
        task.verifiedCheapQty = verifiedQty
    end

    if not verifiedQty or verifiedQty <= 0 then
        self:Print(string.format("Warning: No stock of %s available at or below %s (live floor: %s). Purchase aborted.",
            tostring(task.targetItemName), self:FormatGold(task.maxUnitBuy or 0), self:FormatGold(liveMinPrice or 0)))
        return false
    end

    local buyQty = verifiedQty
    if task.needQty and task.needQty > 0 and buyQty > task.needQty then
        buyQty = task.needQty
    end

    self.pendingCommodityPurchase = {
        task = task,
        itemID = task.targetItemID,
        qty = buyQty,
        maxUnitBuy = task.maxUnitBuy,
        stage = "QUOTING",
        startedAt = Now(),
    }
    self:Print(string.format("Requesting a quote for %dx %s (limit %s each)...",
        buyQty, tostring(task.targetItemName), self:FormatGold(task.maxUnitBuy or 0)))
    self.auctionVisit.locked = true
    self:TraceTrade("START", self.pendingCommodityPurchase)
    self.directorCall = "StartCommoditiesPurchase"
    C_AuctionHouse.StartCommoditiesPurchase(task.targetItemID, buyQty)
    self.directorCall = nil
    self:FireCallback("PURCHASE_STATE_CHANGED", task)
    return true
end

-- COMMODITY_PRICE_UPDATED: the server's actual price for the requested quantity.
-- Confirmation is never sent from here; it needs a click.
function addon:OnCommodityPriceUpdated(_, updatedTotalPrice)
    local pending = self.pendingCommodityPurchase
    if not self:GetMarketKind() or not pending or pending.stage == "CONFIRMING" then
        return
    end
    local qty, total = pending.qty, updatedTotalPrice
    if not IsPositiveInteger(total) or not IsPositiveInteger(qty) then
        -- No inferred debit from a rounded unit price, and no stalled confirmation.
        self:ResetPendingTransactions()
        self:Print("No exact quote total received. Nothing was bought; request a new quote.")
        return
    end
    local effectiveUnit = math.ceil(total / qty)
    local task = pending.task
    if pending.maxUnitBuy and effectiveUnit > pending.maxUnitBuy then
        self:ResetPendingTransactions()
        self:Print(string.format(
            "Quote rejected: %s each is above the %s limit. Nothing was bought.",
            self:FormatGold(effectiveUnit), self:FormatGold(pending.maxUnitBuy)
        ))
        return
    end
    if not WithinPlan(task, pending.itemID, qty, total) then
        self:ResetPendingTransactions()
        return
    end
    pending.quotedTotal = total
    pending.quotedUnit = effectiveUnit
    pending.quotedAt = Now()
    pending.stage = "QUOTED"
    self:TraceTrade("QUOTE", pending)
    self:Print(string.format("Quote: %dx %s for %s (%s each). Use Buy to accept this price.",
        qty, tostring(task and task.targetItemName), self:FormatGold(total), self:FormatGold(effectiveUnit)))
    self:FireCallback("PURCHASE_STATE_CHANGED", task)
end

-- COMMODITY_PURCHASE_SUCCEEDED: the only point where a commodity buy is recorded
function addon:OnCommodityPurchaseSucceeded()
    local pending = self.pendingCommodityPurchase
    if not pending or pending.stage ~= "CONFIRMING" or not pending.quotedTotal then
        return
    end
    self.pendingCommodityPurchase = nil
    KwikCraftDB.uncertainPurchase = nil
    local qty = pending.qty or 1
    local total = pending.quotedTotal
    if self.RecordLedgerEvent then
        self:RecordLedgerEvent("BUY", total, qty, pending.itemID)
    end
    self:Print(string.format("Bought %dx %s for %s.",
        qty, tostring(pending.task and pending.task.targetItemName), self:FormatGold(total)))
    self:CreditPurchase(pending.task, pending.itemID, qty, total, pending.bagAtPurchase)
    self:FireCallback("PURCHASE_STATE_CHANGED", pending.task)
end

-- COMMODITY_PURCHASE_FAILED / COMMODITY_PRICE_UNAVAILABLE
function addon:OnCommodityPurchaseFailed(reason)
    local pending = self.pendingCommodityPurchase
    if not pending then
        return
    end
    self:TraceTrade("FAILED", pending)
    self.pendingCommodityPurchase = nil
    KwikCraftDB.uncertainPurchase = nil
    self:Print(string.format("%s for %s. Nothing was bought; click Inspect to re-check the market.",
        reason or "Purchase failed", tostring(pending.task and pending.task.targetItemName)))
    self:FireCallback("PURCHASE_STATE_CHANGED", pending.task)
end

-- AUCTION_HOUSE_PURCHASE_COMPLETED: the only point where an item buyout is recorded
function addon:OnAuctionPurchaseCompleted(auctionID)
    local pending = self.pendingItemPurchase
    if not pending or not auctionID or pending.auctionID ~= auctionID then
        return
    end
    self.pendingItemPurchase = nil
    KwikCraftDB.uncertainPurchase = nil
    if self.RecordLedgerEvent then
        self:RecordLedgerEvent("BUY", pending.amount, pending.qty, pending.itemID)
    end
    self:Print(string.format("Bought %dx [%s] for %s.",
        pending.qty, tostring(pending.task and pending.task.targetItemName), self:FormatGold(pending.amount)))
    self:CreditPurchase(pending.task, pending.itemID, pending.qty, pending.amount, pending.bagAtPurchase)
    self:FireCallback("PURCHASE_STATE_CHANGED", pending.task)
end

-- AUCTION_HOUSE_SHOW_ERROR: the server refused whatever was in flight
function addon:OnAuctionHouseError()
    if not self:HasPendingTransaction() then
        return
    end
    self:ResetPendingTransactions("Auction House error")
end

-- Decide whether a bag item posts as a stackable commodity or as individual auctions.
-- Returns "COMMODITY", "ITEM", or nil when the client cannot tell.
function addon:ResolvePostMode(itemLoc, itemID)
    if C_AuctionHouse and C_AuctionHouse.GetItemCommodityStatus then
        local ok, status = pcall(C_AuctionHouse.GetItemCommodityStatus, itemLoc)
        if ok and status then
            local statusEnum = Enum and Enum.ItemCommodityStatus
            local commodity = (statusEnum and statusEnum.Commodity) or 2
            local item = (statusEnum and statusEnum.Item) or 1
            if status == commodity then
                return "COMMODITY"
            elseif status == item then
                return "ITEM"
            end
        end
    end
    if GetItemInfo then
        local name, _, _, _, _, _, _, maxStack = GetItemInfo(itemID)
        if name and maxStack then
            return (maxStack > 1) and "COMMODITY" or "ITEM"
        end
    end
    return nil
end

-- Hardware-triggered Sell / Undercut Post Execution for finished goods in bags
function addon:ExecuteTaskPost(task)
    if self:OtherAuctionPending(true) then return false end
    if not self:RequireAuctionMarket(task) then return false end
    if not task or task.ownedMaterials or not task.outputItemID or task.outputItemID <= 0 then
        return false
    end
    if not C_AuctionHouse then
        self:Print("Auction House posting API unavailable.")
        return false
    end
    if self.pendingPost then
        if (Now() - (self.pendingPost.startedAt or Now())) < PendingTimeout() then
            self:Print("A post is still waiting on the server. Give it a moment.")
            return false
        end
        self:ResetPendingTransactions("Post request timed out")
        return false
    end
    if task.isVendorFlip then
        -- Posting would undercut nothing and pay the auction cut on a sure vendor sale
        self:Print(string.format("Sell [%s] to any vendor for %s each instead of posting it.",
            tostring(task.outputName), self:FormatGold(task.outputUnitPrice or 0)))
        return false
    end
    local inBags = self:GetBagItemCount(task.outputItemID)
    local isResale = (task.taskType == self.TASK_TYPES.RESALE)
    if isResale then
        -- Only relist what was bought for resale, never the player's own stock of the item
        self:SyncResaleTask(task)
        if not task.holdQty then
            self:Print(string.format("Nothing bought for resale of [%s] yet.", tostring(task.outputName)))
            return false
        end
        inBags = math.min(inBags, task.holdQty)
    end
    if inBags <= 0 then
        self:Print(string.format("No [%s] found in bags to post.%s", tostring(task.outputName),
            isResale and " Collect it from the mailbox first." or ""))
        return false
    end
    local itemLoc = self:FindBagItemLocation(task.outputItemID)
    if not itemLoc then
        self:Print(string.format("Could not locate [%s] slot in bags.", tostring(task.outputName)))
        return false
    end

    local mode = self:ResolvePostMode(itemLoc, task.outputItemID)
    if not mode then
        self:Print(string.format("Could not tell how [%s] is listed (stack or single item). Post it manually.",
            tostring(task.outputName)))
        return false
    end
    task.outputIsNonCommodity = (mode == "ITEM")

    local postQty = inBags
    if C_AuctionHouse.GetAvailablePostCount then
        local ok, available = pcall(C_AuctionHouse.GetAvailablePostCount, itemLoc)
        if ok and available and available > 0 and available < postQty then
            postQty = available
        end
    end

    -- The undercut target must come from a recent look at the market, not an old cache entry
    local quote = self:GetPriceInfo(task.outputItemID)
    if not quote or not quote.fresh then
        self:Print(string.format(
            "Market price for [%s] is %s. Scan or Inspect before posting so the undercut is based on current listings.",
            tostring(task.outputName), quote and ("stale (" .. self:FormatAge(quote.age) .. " old)") or "unknown"
        ))
        return false
    end

    local cfg = self.CONFIG or {}
    local duration = cfg.DEFAULT_POST_DURATION or 2
    local undercut = cfg.UNDERCUT_COPPER or 1
    local liveOutPrice = quote.price or 0
    local netMult = (task.avgMade or 1) * self:GetMarketNetMultiplier()
    local minFloor = task.minFloorPrice or math.ceil((task.totalReagentCost or 0) / netMult)
    local postUnitPrice
    if isResale then
        if task.marketPriceUnknown and liveOutPrice <= 0 then
            self:Print("No resale price for this market; inspect the item or post it manually.")
            return false
        end
        postUnitPrice = self:GetResalePostPrice(task, liveOutPrice)
    elseif liveOutPrice > 0 then
        postUnitPrice = math.max(minFloor, liveOutPrice - undercut)
    else
        -- Nobody else is listing: fall back to the price the task was evaluated at
        postUnitPrice = math.max(minFloor, task.outputUnitPrice or 0)
    end
    if postUnitPrice <= 0 then
        self:Print(string.format("No reference price for [%s]; post it manually.", tostring(task.outputName)))
        return false
    end
    task.postUnitPrice = postUnitPrice

    if liveOutPrice > 0 and liveOutPrice < minFloor then
        self:Print(string.format(
            "Market floor alert for [%s]: AH min %s is below break-even floor %s; posting at floor %s.",
            tostring(task.outputName), self:FormatGold(liveOutPrice),
            self:FormatGold(minFloor), self:FormatGold(postUnitPrice)
        ))
    end

    local deposit
    if mode == "COMMODITY" then
        if not C_AuctionHouse.PostCommodity then
            self:Print("Auction House posting API unavailable.")
            return false
        end
        if C_AuctionHouse.CalculateCommodityDeposit then
            local ok, value = pcall(C_AuctionHouse.CalculateCommodityDeposit, task.outputItemID, duration, postQty)
            deposit = ok and value or nil
        end
    else
        if not C_AuctionHouse.PostItem then
            self:Print("Auction House posting API unavailable.")
            return false
        end
        if C_AuctionHouse.CalculateItemDeposit then
            local ok, value = pcall(C_AuctionHouse.CalculateItemDeposit, itemLoc, duration, postQty)
            deposit = ok and value or nil
        end
    end

    self.auctionVisit.locked = true
    self.pendingPost = {
        seller = self:GetCharKey(), visit = self.auctionVisit,
        basis = self:ProfitPostSnapshot(task.outputItemID),
        task = task,
        itemID = task.outputItemID,
        name = (GetItemInfo and GetItemInfo(task.outputItemID)) or task.outputName,
        qty = postQty,
        unitPrice = postUnitPrice,
        deposit = deposit,
        duration = duration,
        mode = mode,
        startedAt = Now(),
    }
    self:TraceTrade("OFFER", self.pendingPost)
    self:Print(string.format("Posting %dx [%s] @ %s each (%s, floor %s%s); waiting for the server...",
        postQty, tostring(task.outputName), self:FormatGold(postUnitPrice),
        (mode == "COMMODITY") and "stack listing" or "individual auctions", self:FormatGold(minFloor),
        deposit and (", deposit " .. self:FormatGold(deposit)) or ""))
    if mode == "COMMODITY" then
        self.directorCall = "PostCommodity"
        C_AuctionHouse.PostCommodity(itemLoc, duration, postQty, postUnitPrice)
        self.directorCall = nil
    else
        -- PostItem takes the buyout per item, not for the whole quantity
        self.directorCall = "PostItem"
        C_AuctionHouse.PostItem(itemLoc, duration, postQty, nil, postUnitPrice)
        self.directorCall = nil
    end
    self:FireCallback("PURCHASE_STATE_CHANGED", task)
    return true
end

-- AUCTION_HOUSE_AUCTION_CREATED: the listing exists, so it can be recorded as posted
function addon:OnAuctionCreated(auctionID)
    local pending = self.pendingPost
    if not pending then
        return
    end
    self.pendingPost = nil
    if self:GetMarketKind() and type(auctionID) == "number" and auctionID > 0 then
        local posts = self:GetMarketData().trackedPosts
        posts[auctionID] = { itemID = pending.itemID, time = Now() }
    end
    if self.RecordLedgerEvent then
        self:RecordLedgerEvent("POST", pending.unitPrice * pending.qty, pending.qty, pending.itemID, pending.deposit)
    end
    self:TraceTrade("CREATED", pending)
    self:TrackProfitPost(pending, auctionID)
    if self.RecordPostDetails then
        self:RecordPostDetails(pending.itemID, pending.name, pending.qty, pending.deposit, pending.duration)
    end
    if pending.task and pending.task.taskType == self.TASK_TYPES.RESALE then
        self:ConsumeResaleHolding(pending.itemID, pending.qty)
        self:SyncResaleTask(pending.task)
    end
    self:Print(string.format("Listed %dx [%s] @ %s each.",
        pending.qty, tostring(pending.name), self:FormatGold(pending.unitPrice)))
    self:FireCallback("PURCHASE_STATE_CHANGED", pending.task)
end

-- Synchronize owned auctions from C_AuctionHouse.GetOwnedAuctions and flag undercut listings
function addon:OnOwnedAuctionsUpdated()
    if not self:GetMarketKind() then return end
    if not C_AuctionHouse or not C_AuctionHouse.GetOwnedAuctions then
        return
    end
    self:InitDB()
    local market = self:GetMarketData()
    local owned, posts = market.ownedAuctions, market.trackedPosts
    wipe(owned)
    local oldest = Now() - 3 * 86400 -- longer than a normal listing; bound the identity cache
    for id, post in pairs(posts) do
        if type(post) ~= "table" or type(post.time) ~= "number" or post.time < oldest then posts[id] = nil end
    end
    -- Every active listing of an item is summed. Units at or below the market are still selling
    -- (liveQty); the card points at the dearest undercut listing to cancel, else the cheapest.
    local auctions = C_AuctionHouse.GetOwnedAuctions() or {}
    self:ObserveOwned(auctions)
    self:ReconcilePosts(auctions)
    self.receiptOwnedVisit = self.auctionVisit
    self.receiptOwnedObserved = {}
    local observedIDs, observed = {}, self.receiptOwnedObserved
    for i = 1, #auctions do
        local a = auctions[i]
        local itemID = a and a.itemKey and a.itemKey.itemID
        local post = a and posts[a.auctionID]
        -- The owned-results rows have no market tag. Only count a listing KwikCraft
        -- saw created at this market, and require the expected item before using it.
        if post and itemID and itemID == post.itemID and (a.status == nil or a.status == 0) then
            local qty = (a.quantity and a.quantity > 0) and a.quantity or 1
            -- The client reports the buyout per unit, for stacks too.
            local unitBuyout = a.buyoutAmount or 0
            local marketMin = self:GetCachedMinPrice(itemID)
            -- An undercut listing is not selling, whoever posted it. Only KwikCraft's own may be cancelled here.
            local beaten = marketMin and marketMin > 0 and unitBuyout > marketMin
            local isUndercut = beaten and not post.observed
            local entry = owned[itemID]
            if not entry then
                entry = { itemID = itemID, quantity = 0, liveQty = 0, undercutQty = 0, listings = 0,
                    marketMin = marketMin, isUndercut = false }
                owned[itemID] = entry
                observed[itemID] = Now()
            end
            -- The legacy planner falls back to one. Do not count that as observed stock.
            if not a.quantity or a.quantity <= 0 or observedIDs[a.auctionID] then observed[itemID] = nil end
            observedIDs[a.auctionID] = true
            entry.quantity = entry.quantity + qty
            entry.listings = entry.listings + 1
            if beaten then
                entry.undercutQty = entry.undercutQty + qty
            else
                entry.liveQty = entry.liveQty + qty
            end
            if isUndercut then
                if not entry.isUndercut or unitBuyout > entry.unitPrice then
                    entry.isUndercut, entry.auctionID, entry.unitPrice = true, a.auctionID, unitBuyout
                end
            elseif not entry.isUndercut and (not entry.unitPrice or unitBuyout < entry.unitPrice) then
                entry.auctionID, entry.unitPrice = a.auctionID, unitBuyout
            end
        end
    end
    -- What is still selling decides the batches, so a change there re-prices the cards
    local live = {}
    for itemID, entry in pairs(owned) do
        if entry.liveQty > 0 then
            tinsert(live, itemID .. ":" .. entry.liveQty)
        end
    end
    table.sort(live)
    local signature = table.concat(live, ",")
    local changed = signature ~= (self.ownedLiveSignature or "")
    self.ownedLiveSignature = signature
    if changed and self.EvaluateTasks and self.currentState ~= self.STATES.SCANNING_BATCH
        and not self:HasPendingTransaction() then
        self:EvaluateTasks()
        return
    end
    if self.activeTasks then
        for i = 1, #self.activeTasks do
            local t = self.activeTasks[i]
            local listing = t.outputItemID and owned[t.outputItemID]
            t.undercutAuctionID = (listing and listing.isUndercut) and listing.auctionID or nil
            t.ownedUnitPrice = listing and listing.unitPrice or nil
        end
    end
    self:FireCallback("TASKS_UPDATED", self.activeTasks)
end

-- Hardware-triggered Cancel Undercut Auction (or query owned auctions if not yet synced)
function addon:ExecuteCancelUndercut(task)
    if not self:RequireAuctionMarket(task) then return false end
    if not C_AuctionHouse then
        return false
    end
    if task and task.undercutAuctionID and C_AuctionHouse.CancelAuction then
        local cancelID = task.undercutAuctionID
        local post = self:GetMarketData().trackedPosts[cancelID]
        if post and post.observed then return false end
        self.auctionVisit.locked = true
        C_AuctionHouse.CancelAuction(cancelID)
        self:Print(string.format("Canceling undercut auction #%d for [%s] (listed @ %s vs market %s).",
            cancelID, tostring(task.outputName),
            self:FormatGold(task.ownedUnitPrice or 0),
            self:FormatGold(self:GetCachedMinPrice(task.outputItemID) or 0)))
        task.undercutAuctionID = nil
        if KwikCraftDB and self:GetMarketData().ownedAuctions and task.outputItemID then
            self:GetMarketData().ownedAuctions[task.outputItemID] = nil
        end
        return true
    end
    if C_AuctionHouse.QueryOwnedAuctions then
        C_AuctionHouse.QueryOwnedAuctions({})
        self:Print("Querying owned auctions for undercut check...")
        return true
    end
    return false
end

addon:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", function(self)
    self:OnBrowseResultsUpdated()
end)

addon:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", function(self)
    self:OnBrowseResultsUpdated()
end)

addon:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED", function(self, _, itemID)
    self:OnCommoditySearchResultsUpdated(itemID)
end)

addon:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED", function(self, _, itemKey)
    self:OnItemSearchResultsUpdated(itemKey)
end)

addon:RegisterEvent("COMMODITY_PRICE_UPDATED", function(self, _, updatedUnitPrice, updatedTotalPrice)
    self:OnCommodityPriceUpdated(updatedUnitPrice, updatedTotalPrice)
end)

addon:RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED", function(self)
    self:OnCommodityPurchaseSucceeded()
end)

addon:RegisterEvent("COMMODITY_PURCHASE_FAILED", function(self)
    self:OnCommodityPurchaseFailed("Purchase failed")
end)

addon:RegisterEvent("COMMODITY_PRICE_UNAVAILABLE", function(self)
    self:OnCommodityPurchaseFailed("No price quote available")
end)

addon:RegisterEvent("AUCTION_HOUSE_PURCHASE_COMPLETED", function(self, _, auctionID)
    self:OnAuctionPurchaseCompleted(auctionID)
end)

addon:RegisterEvent("AUCTION_HOUSE_AUCTION_CREATED", function(self, _, auctionID)
    self:OnAuctionCreated(auctionID)
end)

addon:RegisterEvent("AUCTION_HOUSE_SHOW_ERROR", function(self)
    self:OnAuctionHouseError()
end)

-- Sale notices arrive as system chat; count them without guessing the proceeds
addon:RegisterEvent("CHAT_MSG_SYSTEM", function(self, _, message)
    if type(message) ~= "string" or type(ERR_AUCTION_SOLD_S) ~= "string" then
        return
    end
    local pattern = "^" .. ERR_AUCTION_SOLD_S:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%s", "(.+)") .. "$"
    if strmatch(message, pattern) then
        self:RecordLedgerEvent("SOLD", 0, 1)
    end
end)

addon:RegisterEvent("AUCTION_HOUSE_SHOW", function(self)
    if self.auctionVisit then return end
    self.auctionVisit = {}
    local kind = self:GetMarketDefault()
    if kind ~= "ask" then self:SelectAuctionMarket(kind) end
end)

addon:RegisterEvent("AUCTION_HOUSE_CLOSED", function(self)
    self:ResetPendingTransactions("Auction House closed")
    self.auctionVisit = nil
    wipe(self.refPriceCache)
    wipe(self.activeTasks)
    if self.activeInspectTask then self.activeInspectTask.isVerifying = false end
    self.activeInspectTask, self.activeInspectItemID = nil, nil
    self.lastBatchItemIDs = nil
    self.scanNeedsMore, self.scanUncertain = nil, nil
    if self.scanQueue then wipe(self.scanQueue) end
    if self.currentState == self.STATES.SCANNING_BATCH then
        self:SetState(self.STATES.READY_TO_SCAN)
    end
end)

addon:RegisterEvent("OWNED_AUCTIONS_UPDATED", function(self)
    self:OnOwnedAuctionsUpdated()
end)

-- Passive lane: the stock UI and Auctionator both call Blizzard's API. Post-hooks
-- witness intent only. Never issue a query, spend, post, cancel, or credit a card here.
do
    local hooks, commodity, item, listing = {}, nil, nil, nil
    local function Note(code, row)
        addon:TraceTrade(code, row, true)
    end
    local function Intent(id, qty)
        if not addon.identityReady or not addon:GetMarketKind() or not IsPositiveInteger(id)
            or not IsPositiveInteger(qty) then return end
        return { itemID = id, qty = qty, startedAt = Now(), seller = addon:GetCharKey(),
            visit = addon.auctionVisit, market = addon:GetMarketKind(), external = true }
    end
    local function Current(row)
        if row and row.visit == addon.auctionVisit and row.seller == addon:GetCharKey()
            and row.market == addon:GetMarketKind() and Now() >= row.startedAt
            and Now() - row.startedAt <= PendingTimeout() then return row end
        if row then Note("STALE", row) end
    end
    function addon:OtherAuctionPending(posting)
        listing, commodity, item = Current(listing), Current(commodity), Current(item)
        if (posting and listing) or (not posting and (commodity or item)) then
            self:Print("Waiting for the other auction window. Check that action before trying again.")
            Note("OVERLAP", posting and listing or commodity or item)
            return true
        end
    end
    local function Bought(row)
        if not Current(row) then return end
        addon:RecordLedgerEvent("BUY", row.amount, row.qty, row.itemID)
        addon:TrackPaidStock(row, row.itemID, row.qty, row.amount, row.before)
    end
    local function Start(id, qty)
        local old = Current(commodity)
        commodity = nil
        if old then Note("OVERLAP", old); return end
        commodity = Intent(id, qty)
        Note("START", commodity)
    end
    addon:RegisterEvent("COMMODITY_PRICE_UPDATED", function(_, _, _, total)
        if not commodity then return end
        local row = Current(commodity)
        if not row or row.amount or not IsPositiveInteger(total) then
            Note("BAD_QUOTE", commodity); commodity = nil; return
        end
        row.amount = total
        Note("QUOTE", row)
    end)
    local function Confirm(id, qty)
        local row = Current(commodity)
        if not row or not row.amount or row.confirmed or row.itemID ~= id or row.qty ~= qty then
            Note("BAD_QUOTE", commodity); commodity = nil; return
        end
        row.before, row.confirmed = addon:GetBagItemCount(id), true
        Note("CONFIRM", row)
    end
    addon:RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED", function()
        local row = commodity
        commodity = nil
        if row and row.confirmed then Bought(row) elseif row then Note("BAD_QUOTE", row) end
    end)
    local function DropQuote()
        if commodity then Note("FAILED", commodity) end
        commodity = nil
    end
    addon:RegisterEvent("COMMODITY_PURCHASE_FAILED", DropQuote)
    addon:RegisterEvent("COMMODITY_PRICE_UNAVAILABLE", DropQuote)

    -- A bid or an auction ID alone says nothing about stack size or buyout.
    -- Only look at the already cached exact result, not a search by name.
    local function Plain(key)
        return key and IsPositiveInteger(key.itemID) and key.itemLevel == 0
            and key.itemSuffix == 0 and key.battlePetSpeciesID == 0
    end
    local function Bid(auction, amount)
        local api = C_AuctionHouse
        item = nil
        if not IsPositiveInteger(auction) or not IsPositiveInteger(amount) or not api.GetAuctionInfoByID
            or not api.GetNumItemSearchResults or not api.GetItemSearchResultInfo then return end
        local info = api.GetAuctionInfoByID(auction)
        local key = info and info.itemKey
        if not Plain(key) or info.buyoutAmount ~= amount then return end
        local found
        for i = 1, api.GetNumItemSearchResults(key) or 0 do
            local r = api.GetItemSearchResultInfo(key, i)
            if r and r.auctionID == auction then
                if found or r.containsOwnerItem ~= false or r.containsAccountItem ~= false or r.buyoutAmount ~= amount
                    or not Plain(r.itemKey) or r.itemKey.itemID ~= key.itemID then return end
                found = r
            end
        end
        item = found and Intent(key.itemID, 1) -- one bid buys one item of a grouped row
        if item then
            item.auction, item.amount, item.before = auction, amount, addon:GetBagItemCount(key.itemID)
            Note("BID", item)
        end
    end
    addon:RegisterEvent("AUCTION_HOUSE_PURCHASE_COMPLETED", function(_, _, auction)
        if item and item.auction == auction then
            local row = item
            item = nil
            Bought(row)
        end
    end)

    local function Post(loc, duration, qty, ask, stack)
        local old = Current(listing)
        listing = nil
        if old then Note("OVERLAP", old); return end
        if not loc or not IsPositiveInteger(ask) or not IsPositiveInteger(duration) then return end
        local id = loc.GetItemID and loc:GetItemID() or (_G.C_Item and _G.C_Item.GetItemID(loc))
        local row = Intent(id, qty)
        if not row or (not stack and qty ~= 1) then Note("UNSUPPORTED", row); return end
        if not stack then
            local key = C_AuctionHouse.GetItemKeyFromItem and C_AuctionHouse.GetItemKeyFromItem(loc)
            if not Plain(key) or key.itemID ~= id then Note("UNSUPPORTED", row); return end
        end
        row.before = addon:GetBagItemCount(id)
        if row.before < qty then return end
        row.basis = addon:ProfitPostSnapshot(id)
        -- Mail uses the item's own name, which a recipe such as a transmute doesn't share.
        row.name = addon:ClientItemName(id) or addon:GetItemName(id)
        row.duration, row.unitPrice, row.amount = duration, ask, ask * qty
        local api = C_AuctionHouse
        local calc = stack and api.CalculateCommodityDeposit or (not stack and api.CalculateItemDeposit)
        if calc then
            local ok, value = pcall(calc, stack and id or loc, duration, qty)
            if ok and (value == 0 or IsPositiveInteger(value)) then row.deposit = value end
        end
        listing = row
        Note("OFFER", row)
    end
    function addon:ObservingListing(id)
        listing = Current(listing)
        return listing and listing.itemID == id
    end
    local function Settle(owned)
        listing = Current(listing)
        local row = listing
        if not row or not row.auction then return end
        local id, qty = row.itemID, row.qty
        local delta = row.before - addon:GetBagItemCount(id)
        local exact
        for _, a in ipairs(owned or {}) do
            if a.auctionID == row.auction then
                if exact or not a.itemKey or a.itemKey.itemID ~= id or a.quantity ~= qty
                    or a.buyoutAmount ~= row.unitPrice or a.status ~= 0 then
                    listing = nil; Note("CONFLICT", row); return
                end
                exact = true
            end
        end
        if delta ~= qty and not (exact and delta == 0) then
            if delta ~= 0 then listing = nil; Note("CONFLICT", row) end
            return
        end
        listing = nil
        local posts = addon:GetMarketData().trackedPosts
        if posts[row.auction] or not addon:TrackProfitPost(row, row.auction) then return end
        posts[row.auction] = { itemID = id, time = Now(), observed = true }
        addon:RecordLedgerEvent("POST", row.amount, qty, id, row.deposit)
        addon:RecordPostDetails(id, row.name, qty, row.deposit, row.duration)
    end
    addon:RegisterEvent("AUCTION_HOUSE_AUCTION_CREATED", function(_, _, auction)
        if not listing or not IsPositiveInteger(auction) then return end
        if listing.auction and listing.auction ~= auction then Note("OVERLAP", listing); listing = nil; return end
        listing.auction = auction
        Note("CREATED", listing)
        Settle()
    end)
    addon:RegisterEvent("BAG_UPDATE", function() if listing then Settle() end end)
    function addon:ObserveOwned(owned) if listing then Settle(owned) end end
    local function Reset()
        if listing or item or commodity then Note("FAILED", listing or item or commodity) end
        listing, item, commodity = nil, nil, nil
    end
    addon:RegisterEvent("AUCTION_HOUSE_POST_ERROR", function()
        if listing then Note("FAILED", listing); listing = nil end
    end)
    addon:RegisterEvent("COMMODITY_PURCHASED", function(_, _, id, n)
        if commodity and (commodity.itemID ~= id or commodity.qty ~= n) then
            Note("CONFLICT", commodity); commodity = nil
        end
    end)
    addon:RegisterEvent("ITEM_PURCHASED", function(_, _, id)
        if item and item.itemID ~= id then Note("CONFLICT", item); item = nil end
    end)
    addon:RegisterEvent("AUCTION_HOUSE_SHOW_ERROR", Reset)
    addon:RegisterEvent("AUCTION_HOUSE_CLOSED", Reset)
    addon:RegisterEvent("AUCTION_CANCELED", function(self, _, auction)
        if IsPositiveInteger(auction) then self:ObserveCancellation(auction) end
    end)

    local function Attach(api, key, fn)
        if not api or type(api[key]) ~= "function" or hooks[key] == api then return end
        local ok = pcall(_G.hooksecurefunc, api, key, function(...)
            if not addon.identityReady then return end
            if addon.directorCall == key then
                if key == "PostCommodity" or key == "PostItem" then listing = nil
                elseif key == "PlaceBid" then item = nil
                elseif key ~= "CraftRecipe" then commodity = nil end
                return
            end
            -- A competing call invalidates KwikCraft's attribution. Do not call
            -- CancelCommoditiesPurchase from a hook: that would change the user's order.
            if (key == "PostCommodity" or key == "PostItem") and addon.pendingPost then
                addon.pendingPost = nil; listing = nil; Note("OVERLAP"); return
            elseif (key == "StartCommoditiesPurchase" or key == "ConfirmCommoditiesPurchase"
                or key == "CancelCommoditiesPurchase") and addon.pendingCommodityPurchase then
                addon.pendingCommodityPurchase = nil; commodity = nil; Note("OVERLAP"); return
            end
            local safe = pcall(fn, ...)
            if not safe then Reset(); Note("UNSUPPORTED") end
        end)
        if ok then hooks[key] = api end
    end
    function addon:ObserverStatus()
        local names = {}
        for name, api in pairs(hooks) do
            if api == C_AuctionHouse or api == _G.C_TradeSkillUI then tinsert(names, name) end
        end
        table.sort(names)
        return #names, table.concat(names, ", ")
    end
    function addon:InstallObserverHooks()
        if not _G.hooksecurefunc then return end
        local api = C_AuctionHouse
        Attach(api, "StartCommoditiesPurchase", Start)
        Attach(api, "ConfirmCommoditiesPurchase", Confirm)
        Attach(api, "CancelCommoditiesPurchase", DropQuote)
        Attach(api, "PlaceBid", Bid)
        Attach(api, "PostCommodity", function(loc, d, n, ask) Post(loc, d, n, ask, true) end)
        Attach(api, "PostItem", function(loc, d, n, _, ask) Post(loc, d, n, ask, false) end)
        -- A price warning may leave the first call pending beyond the timeout.
        -- Its explicit confirmation is fresh intent, not a second transaction.
        Attach(api, "ConfirmPostCommodity", function(loc, d, n, ask)
            if not self.pendingPost then listing = nil; Post(loc, d, n, ask, true) end
        end)
        Attach(api, "ConfirmPostItem", function(loc, d, n, _, ask)
            if not self.pendingPost then listing = nil; Post(loc, d, n, ask, false) end
        end)
        Attach(api, "CancelAuction", function() Note("CANCEL_REQUEST") end)
        Attach(_G.C_TradeSkillUI, "CraftRecipe", function(...) self:ObserveRecipe(...) end)
    end
    addon:RegisterEvent("PLAYER_LOGIN", function(self) self:InstallObserverHooks() end)
    addon:RegisterEvent("AUCTION_HOUSE_SHOW", function(self) self:InstallObserverHooks() end)
    addon:RegisterEvent("TRADE_SKILL_SHOW", function(self) self:InstallObserverHooks() end)
end
