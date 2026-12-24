local addonName, addon = ...
addon.name = addonName or "KwikCraft"

-- Shared by restock sizing and the read-only one-craft comparison.
addon.STRONG_SELL_THROUGH = 0.70

-- Task Type Constants
addon.TASK_TYPES = {
    SKILL_UP        = "SKILL_UP",
    OWNED_CRAFT     = "OWNED_CRAFT",
    PROFIT_CRAFT    = "PROFIT_CRAFT",
    CONVERSION_FLIP = "CONVERSION_FLIP",
    DISENCHANT_EV   = "DISENCHANT_EV",
    RESALE          = "RESALE",
}

-- Dashboard Buckets: Sell now (held/bag/undercut stock), Buy (snipes & flips), Craft (recipes)
addon.BUCKETS = {
    SELL  = "SELL",
    BUY   = "BUY",
    CRAFT = "CRAFT",
}
addon.BUCKET_ORDER = { "SELL", "BUY", "CRAFT" }

-- Classify a task into its current dashboard bucket and tag task.bucket
function addon:GetTaskBucket(task)
    if not task then
        return self.BUCKETS.CRAFT
    end
    local bucket
    if task.isHolding or (task.holdQty and task.holdQty > 0)
        or (task.outputInBags and task.outputInBags > 0) or task.undercutAuctionID then
        bucket = self.BUCKETS.SELL
    elseif task.taskType == self.TASK_TYPES.RESALE
        or task.taskType == self.TASK_TYPES.CONVERSION_FLIP
        or task.taskType == self.TASK_TYPES.DISENCHANT_EV then
        bucket = self.BUCKETS.BUY
    else
        bucket = self.BUCKETS.CRAFT
    end
    task.bucket = bucket
    return bucket
end

-- Resolve the current market's own observation; Auctionator's database does not
-- distinguish Blackwater from faction scans and cannot provide scoped prices.
function addon:GetCachedMinPrice(itemID)
    local info = self:GetPriceInfo(itemID)
    if not info or not info.fresh or info.price <= 0 then return nil, 0 end
    local trace = self.priceTrace
    if trace and info.age > trace.oldestAge then trace.oldestAge = info.age end
    return info.price, info.quantity
end

-- Run an evaluator and tag the resulting task with the age and origin of the prices it used
local function Traced(evaluator, ...)
    local trace = { oldestAge = 0, usesEstimate = false }
    addon.priceTrace = trace
    local task, reason, detail = evaluator(...)
    addon.priceTrace = nil
    if task then
        task.marketVisit = addon.auctionVisit
        task.priceAge = trace.oldestAge
        task.usesEstimate = trace.usesEstimate
    end
    return task, reason, detail
end

-- Synchronize active shopping step across multi-reagent shoppingList and live bag counts
local function BankQuantity(itemID)
    local count = GetItemCount or (C_Item and C_Item.GetItemCount)
    if count then
        return math.max(0, (count(itemID, true) or 0) - (count(itemID, false) or 0))
    end
    return 0
end

-- A plan spends one margin allowance. Replace settled units at their actual cost,
-- count held stock at replacement value and round up the remaining purchase only.
function addon:BatchProjection(task, active, qty, total)
    local n = task.batchCrafts
    if not task.plannedFloor or not n or n < 1 then return end
    local cost, found = 0, not active
    for _, step in ipairs(task.shoppingList) do
        local required = step.requiredQty
        local paid = step.receipt
        local units, amount = paid and paid.qty or 0, paid and paid.total or 0
        if step == active then
            if qty > step.needQty then return end
            units, amount, found = units + qty, amount + total, true
        end
        -- Never dilute confirmed spend by shrinking the batch or credit an unmade surplus.
        cost = cost + amount + math.max(0, required - units) * step.unitPrice
    end
    if not found then return end
    local margin = (task.netOutputValue - (task.depositLoss or 0)) * n - cost
    local floor = task.batchFloor or task.plannedFloor * n
    local passes = margin >= floor and (task.taskType ~= self.TASK_TYPES.PROFIT_CRAFT
        or margin >= cost * (task.minRoi or self.CONFIG.MIN_ROI_PERCENT) - 1e-8)
    return margin, passes, cost
end

-- Reservations are buyer inventory, not market prices. Owned and priced views of
-- a recipe share the same key, even when a rescan replaces the entire card.
function addon:MaterialCardKey(task)
    if task.receiptKey then return task.receiptKey end
    local recipe = task.recipeID or task.recipeName
    local owner = task.ownerCharKey or self:GetCharKey()
    if owner and task.profName and recipe then
        return self:CraftReceiptKey(owner, task.profName, task.outputItemID, recipe)
    end
end

local function Orders()
    local char = KwikCraftDB.chars[addon:GetCharKey()]
    return char and char.materialOrders
end

function addon:HasOtherMaterialOrder(task, id)
    local orders = Orders()
    local queue = orders and orders[id]
    if not queue then return false end
    return #queue > 1 or queue[1].key ~= self:MaterialCardKey(task)
end

-- Allocate existing commitments first, oldest first. The rest is available to
-- any suggestion until the player actually buys through one of its lines.
local function Allocate(queue, key, bags, bank, mail)
    local mine, stored, incoming = 0, 0, 0
    if mail and mail.scoped then
        -- Bag and inbox events can arrive in either order. Quarantine possible
        -- pickups until reconciled, without hiding pre-purchase inventory.
        local moving = math.min(mail.qty, math.max(0, bags + bank - mail.stockBefore))
        bank, bags = bank - math.max(0, moving - bags), math.max(0, bags - moving)
    end
    for _, row in ipairs(queue) do
        local take = math.min(bags, row.held)
        local reserve = math.min(bank, row.held - take)
        bags, bank = bags - take, bank - reserve
        if row.key == key then mine, stored, incoming = take, reserve, row.incoming end
    end
    return bags + mine, bank + stored, incoming
end

-- Called only on a server-confirmed purchase. Commit the stock supporting the
-- whole batch, not just the last reagent clicked. Never reserve speculative needs.
function addon:ReserveMaterials(task, id, qty, before, now)
    local buyer, key = self:GetCharKey(), self:MaterialCardKey(task)
    local char = KwikCraftDB.chars[buyer]
    local all = KwikCraftDB.pendingOwnedMail or {}
    KwikCraftDB.pendingOwnedMail = all
    all[buyer] = all[buyer] or {}
    local mail = all[buyer][id]
    before = before or self:GetBagItemCount(id)
    if not mail then
        mail = { qty = 0, bagAtPurchase = before, stockBefore = before + BankQuantity(id),
            scoped = key and char and true or nil }
        all[buyer][id] = mail
    end
    if mail.scoped and key then
        char.materialOrders = char.materialOrders or {}
        for _, line in ipairs(task.shoppingList) do
            local item = line.itemID
            local queue = char.materialOrders[item] or {}
            local bags = item == id and before or self:GetBagItemCount(item)
            local free, bank = Allocate(queue, key, bags, BankQuantity(item), all[buyer][item])
            local row
            for _, order in ipairs(queue) do
                if order.key == key then row = order; break end
            end
            if not row and (item == id or free + bank > 0) then
                row = { key = key, name = task.recipeName, held = 0, incoming = 0 }
                queue[#queue + 1] = row
                char.materialOrders[item] = queue
            end
            if row then
                if item == id then row.incoming = row.incoming + qty end
                local needed = (line.requiredQty or 1) - row.incoming - (line.intermediateQty or 0)
                row.held = math.max(row.held, math.min(needed, free + bank))
            end
        end
    end
    if mail.bagAtPurchase ~= before then mail.bagAtPurchase = nil end
    mail.qty, mail.purchasedAt, mail.seen = mail.qty + qty, now, nil
end

-- Mail contains fungible items, not recipe IDs. Allocate confirmed pickups in
-- commitment order; a partial pickup moves only the observed difference.
function addon:ReceiveMaterials(id, mail, remaining)
    local orders = Orders()
    local moved = mail.qty - remaining
    if not mail.scoped or not orders or not orders[id] then return end
    for _, row in ipairs(orders[id]) do
        local qty = math.min(row.incoming, moved)
        row.incoming, row.held = row.incoming - qty, row.held + qty
        moved = moved - qty
        if moved == 0 then break end
    end
    mail.stockBefore = mail.stockBefore + mail.qty - remaining
end

-- Releasing a hold changes the plan's quote but never the spend ledger.
local function ReleaseMaterials(id, key, used, market)
    local orders = Orders()
    local queue = orders and orders[id]
    if not queue or not key then return end
    for i, row in ipairs(queue) do
        if row.key == key then
            row.held = math.max(0, row.held - used)
            local markets = KwikCraftDB.markets and KwikCraftDB.markets[addon:GetCharKey()]
            if row.held == 0 and row.incoming == 0 then
                table.remove(queue, i)
                if #queue == 0 then orders[id] = nil end
                -- The commitment is gone even if the player left the AH. Remove
                -- only this card's active quotes; never touch historical trades.
                for _, venue in pairs(markets or {}) do
                    local saved = venue.materialReceipts and venue.materialReceipts[id]
                    if saved then saved[key] = nil end
                end
                return
            end
            local receipts = markets and markets[market] and markets[market].materialReceipts
            local lots = receipts and receipts[id]
            local lot = lots and lots[key]
            if lot and row.incoming == 0 then
                if used >= lot.qty then lots[key] = nil
                else
                    lot.total = lot.total - math.floor(lot.total * used / lot.qty)
                    lot.qty = lot.qty - used
                end
            end
            return
        end
    end
end

-- Only a verified craft consumes physical stock. A pending pickup must not
-- become usable twice when its older sibling spends the original bag stock.
function addon:ConsumeMaterials(id, key, used, market)
    local pending = KwikCraftDB.pendingOwnedMail and KwikCraftDB.pendingOwnedMail[self:GetCharKey()]
    local mail = pending and pending[id]
    if mail and mail.scoped then
        mail.stockBefore, mail.bagAtPurchase = math.max(0, mail.stockBefore - used), nil
    end
    ReleaseMaterials(id, key, used, market)
end

-- Use the same list for the dashboard and recovery, even without active cards.
-- Capture record identity and quantities so an old dialog cannot clear a new buy.
function addon:DeliveryRows(countOnly)
    local buyer, list = self:GetCharKey(), {}
    if not self.identityReady or not buyer then return list, 0 end
    local reminders = KwikCraftDB.pendingOwnedMail and KwikCraftDB.pendingOwnedMail[buyer] or {}
    local orders = Orders() or {}
    local count = 0
    local function add(id, kind, record, n, mail)
        if kind ~= "release" then count = count + 1 end
        if countOnly then return end
        tinsert(list, { buyer = buyer, id = id, kind = kind, record = record, qty = n, mail = mail,
            outstanding = mail and mail.qty, seen = mail and mail.seen, bags = self:GetBagItemCount(id),
            bank = BankQuantity(id), stamp = record.boughtAt or (mail and mail.purchasedAt) })
    end
    for id, mail in pairs(reminders) do
        if type(id) == "number" and type(mail) == "table" and (tonumber(mail.qty) or 0) > 0 then
            if not mail.scoped or not orders[id] then add(id, "mail", mail, mail.qty, mail) end
        end
    end
    for id, queue in pairs(orders) do
        for _, row in ipairs(queue) do
            if row.incoming > 0 and reminders[id] then add(id, "mail", row, row.incoming, reminders[id])
            elseif row.held > 0 then add(id, "release", row, row.held) end
        end
    end
    for id, lot in pairs(KwikCraftDB.resale[buyer] or {}) do
        if lot.qty > 0 and self:GetBagItemCount(id) == 0 then add(id, "resale", lot, lot.qty) end
    end
    table.sort(list, function(x, y)
        if x.kind ~= y.kind then
            if x.kind == "release" or y.kind == "release" then return y.kind == "release" end
            return x.kind < y.kind
        end
        if x.id ~= y.id then return x.id < y.id end
        return (x.record.key or "") < (y.record.key or "")
    end)
    return list, count
end

local function DeliveryBlocked(self)
    if KwikCraftDB.uncertainPurchase then return "Review the unresolved purchase first: /kcraft reconcile" end
    if not self.identityReady or self:HasPendingTransaction()
        or self.currentState == self.STATES.SCANNING_BATCH or self.mailOpen
        or (self.activeInspectTask and self.activeInspectTask.isVerifying) then
        return "Close the mailbox and finish any auction operation first."
    end
end

-- Forget everything this character is still waiting to collect. Reserved bag stock, sales and
-- spending history stay, and the real mailbox is never touched. Returns how many were dropped,
-- or nil and the reason nothing was.
function addon:ResetMailbox()
    local blocked = DeliveryBlocked(self)
    if blocked then return nil, blocked end
    local _, total = self:DeliveryRows(true)
    for _ = 1, total do
        local entry = self:DeliveryRows()[1]
        if not entry or entry.kind == "release" then break end
        self:ResolveDelivery(entry)
    end
    -- Tracking that lost its other half is on no list but still holds up a buy.
    local buyer = self:GetCharKey()
    if KwikCraftDB.pendingOwnedMail then KwikCraftDB.pendingOwnedMail[buyer] = nil end
    local lost = {}
    for id, queue in pairs(Orders() or {}) do
        for _, row in ipairs(queue) do
            if row.incoming > 0 then tinsert(lost, { id, row }) end
        end
    end
    for _, order in ipairs(lost) do
        order[2].incoming = 0
        ReleaseMaterials(order[1], order[2].key, 0, self:GetMarketKind())
    end
    for _, task in ipairs(self.activeTasks or {}) do self:SyncTaskShoppingStep(task) end
    self:FireCallback("TASKS_UPDATED", self.activeTasks)
    local _, left = self:DeliveryRows(true)
    return total - left
end

function addon:ResolveDelivery(entry)
    local blocked = DeliveryBlocked(self)
    if blocked then return blocked end
    local match
    for _, now in ipairs(self:DeliveryRows()) do
        if now.buyer == entry.buyer and now.record == entry.record and now.id == entry.id and now.kind == entry.kind
            and now.qty == entry.qty and now.bags == entry.bags and now.bank == entry.bank and now.stamp == entry.stamp
            and now.mail == entry.mail and now.outstanding == entry.outstanding and now.seen == entry.seen then
            match = now; break
        end
    end
    if not match then return "Stock or tracking changed. Review the updated list." end
    local id, row, buyer = entry.id, entry.record, entry.buyer
    if entry.kind == "resale" then
        KwikCraftDB.resale[buyer][id] = nil
        -- Do not turn a stale holding straight back into a Buy from the same scan.
        for _, venue in pairs(KwikCraftDB.markets and KwikCraftDB.markets[buyer] or {}) do
            local price = venue.prices and venue.prices[id]
            if price then price.dismissedResale = true end
        end
    elseif entry.kind == "release" then
        ReleaseMaterials(id, row.key, row.held, self:GetMarketKind())
    else
        local mail = entry.mail
        mail.qty, mail.bagAtPurchase = mail.qty - entry.qty, nil
        if mail.qty == 0 then KwikCraftDB.pendingOwnedMail[buyer][id] = nil end
        if row ~= mail then
            -- A review is not proof of delivery. Preserve other holds and leave
            -- possible pickups for still-outstanding orders quarantined.
            local free, bank = Allocate(Orders()[id], nil, entry.bags, entry.bank, mail)
            local found = math.min(free + bank, entry.qty)
            row.held, row.incoming = row.held + entry.qty, 0
            mail.stockBefore = mail.stockBefore + found
            if found < entry.qty then
                -- Retire the missing part of this plan's quote, not the spend history.
                ReleaseMaterials(id, row.key, entry.qty - found, self:GetMarketKind())
            end
        end
    end
    self:ResetCardStages(nil)
    if entry.kind == "resale" then
        for i = #self.activeTasks, 1, -1 do
            local task = self.activeTasks[i]
            if task.taskType == self.TASK_TYPES.RESALE and task.outputItemID == id then
                table.remove(self.activeTasks, i)
            end
        end
    end
    for _, task in ipairs(self.activeTasks or {}) do self:SyncTaskShoppingStep(task) end
    self:FireCallback("TASKS_UPDATED", self.activeTasks)
    return entry.kind == "release" and "Reservation released. History kept." or "Tracking cleared. History kept."
end

-- The delivery guard belongs to the buyer. Its price belongs only to this recipe and venue.
local function RestoreReceipt(task, step, entry)
    if not task.receiptKey then return end
    local receipts = addon:GetMarketData().materialReceipts
    local lots = receipts and receipts[step.itemID]
    -- Retire lots only when the material is gone, not while it is banked or in transit.
    if lots and not entry and step.emptyStock then
        receipts[step.itemID], lots = nil, nil
    end
    step.receipt = lots and lots[task.receiptKey]
end
local function SetMaterialNeed(task, step, entry, bags, intermediate)
    local orders = Orders()
    local queue = orders and orders[step.itemID]
    local key = queue and addon:MaterialCardKey(task)
    local bank = BankQuantity(step.itemID)
    step.emptyStock = bags + bank + (intermediate or 0) == 0
    local available, stored, incoming = bags, bank, 0
    if queue then available, stored, incoming = Allocate(queue, key, bags, bank, entry) end
    step.availableBags, step.intermediateQty = available, intermediate
    step.reservedQty = bags + bank - available - stored
    step.haveQty = available + (intermediate or 0)
    local shortage = math.max(0, (step.requiredQty or 1) - step.haveQty)
    -- Unscoped reminders from earlier builds still require collection or review.
    local legacy = entry and not (entry.scoped and key and queue)
    step.bankQty = stored
    step.deliveryQty = legacy and (tonumber(entry.qty) or 0) or incoming
    step.needQty = legacy and 0 or math.max(0, shortage - stored - incoming)
    step.vendorQty = step.isVendor and step.needQty or 0
    if step.vendorQty > 0 then
        task.vendorLine = task.vendorLine or step
        step.needQty = 0
    end
    if entry and step.deliveryQty > 0 then
        task.mailQty = (task.mailQty or 0) + step.deliveryQty
        task.mailItemID = task.mailItemID or step.itemID
        task.mailItemName = task.mailItemName or step.name
        task.unseenDelivery = task.unseenDelivery or not entry.seen
    elseif shortage > 0 and step.bankQty > 0 then
        task.bankQty = (task.bankQty or 0) + math.min(shortage, step.bankQty)
        task.bankItemName = task.bankItemName or step.name
    end
    return shortage > 0
end

function addon:SyncTaskShoppingStep(task)
    if not task then
        return
    end
    if task.ownedPlan then self:SyncTaskShoppingStep(task.ownedPlan) end
    local mailByChar = KwikCraftDB and KwikCraftDB.pendingOwnedMail
    local charMail = mailByChar and mailByChar[self:GetCharKey()]
    task.bankQty, task.bankItemName, task.unseenDelivery = nil, nil, nil
    task.vendorLine = nil
    if task.ownedMaterials then
        local missing = false
        task.mailQty, task.mailItemID, task.mailItemName = nil, nil, nil
        task.ownedBuyLine = nil
        for _, step in ipairs(task.shoppingList) do
            local vendor = self:GetVendorPrice(step.itemID)
            local info = vendor and self:GetPriceInfo(step.itemID)
            step.isVendor = vendor ~= nil and not (info and info.source == "scan" and info.fresh
                and info.price > 0 and info.price < vendor)
            local entry = charMail and charMail[step.itemID]
            missing = SetMaterialNeed(task, step, entry, self:GetBagItemCount(step.itemID)) or missing
            if step.needQty > 0 and not task.ownedBuyLine then
                task.ownedBuyLine = step
            end
        end
        if task.ownedBuyProxy and task.ownedBuyProxy.ownedLine ~= task.ownedBuyLine then
            task.ownedBuyProxy = nil
        end
        task.canBuyMaterial = task.ownedBuyLine ~= nil
        task.readyToCraft = not missing
        if self.UpdateOwnedMaterialValues then self:UpdateOwnedMaterialValues(task) end
        task.outputInBags = 0
        task.bucket = self.BUCKETS.CRAFT
        return
    end

    if task.taskType == self.TASK_TYPES.RESALE then
        self:SyncResaleTask(task)
        return
    end

    -- Track finished output items currently sitting in player bags for 1-click Undercut/Post
    if task.outputItemID and task.outputItemID > 0 then
        task.outputInBags = self:GetBagItemCount(task.outputItemID)
        local cfg = self.CONFIG or {}
        local netMult = self:GetMarketNetMultiplier()
        local undercut = cfg.UNDERCUT_COPPER or 1
        local unitFloor = math.ceil((task.totalReagentCost or 0) / ((task.avgMade or 1) * netMult))
        task.minFloorPrice = unitFloor
        task.postUnitPrice = math.max(unitFloor, (task.outputUnitPrice or 0) - undercut)
        local owned = self:GetMarketData().ownedAuctions[task.outputItemID]
        task.undercutAuctionID = (owned and owned.isUndercut) and owned.auctionID or nil
        task.ownedUnitPrice = owned and owned.unitPrice or nil
    else
        task.outputInBags = 0
    end

    local list = task.shoppingList
    if not list or #list == 0 then
        self:UpdateTaskReach(task)
        self:GetTaskBucket(task)
        return
    end

    -- Delivery and bank stock are acquisition steps, never craft-ready inventory.
    task.mailQty, task.mailItemName, task.mailItemID = nil, nil, nil

    local activeStep = nil
    local activeIdx = 1
    local missing = false
    for i = 1, #list do
        local step = list[i]
        local intermediate
        if step.viaItemID and step.viaRatio then
            -- Material already made into the intermediate it is bought for still counts
            intermediate = math.floor(self:GetBagItemCount(step.viaItemID) * step.viaRatio + 1e-9)
        end
        local entry = charMail and charMail[step.itemID]
        missing = SetMaterialNeed(task, step, entry, self:GetBagItemCount(step.itemID), intermediate) or missing
        RestoreReceipt(task, step, entry)
        if not activeStep and step.needQty > 0 then
            activeStep, activeIdx = step, i
        end
    end

    if task.plannedFloor then
        local margin, _, cost = self:BatchProjection(task)
        task.batchNetProfit, task.batchCost = margin, cost
        if task.outputItemID and task.outputItemID > 0 then
            task.minFloorPrice = math.ceil(cost / (task.batchCrafts * task.avgMade * self:GetMarketNetMultiplier()))
            task.postUnitPrice = math.max(task.minFloorPrice, task.outputUnitPrice - (self.CONFIG.UNDERCUT_COPPER or 1))
        end
    end
    task.canBuyMaterial = activeStep ~= nil
    task.readyToCraft = not missing
    if not activeStep then
        activeStep = list[1]
        activeIdx = #list
    end

    local prevItemID = task.targetItemID
    task.shoppingIndex = activeIdx
    task.shoppingTotal = #list
    task.targetItemID = activeStep.itemID
    task.targetItemName = activeStep.name
    task.targetUnitPrice = activeStep.unitPrice
    task.maxUnitBuy = activeStep.maxUnitBuy
    task.needQty = (activeStep.needQty and activeStep.needQty > 0) and activeStep.needQty or activeStep.requiredQty

    -- Stock the account holds elsewhere (bank, mail, alts) could save the purchase; it is only
    -- shown, since it is not in this character's bags until fetched or mailed over
    task.elsewhereQty, task.elsewherePlaces = nil, nil
    if not task.readyToCraft and (activeStep.needQty or 0) > 0 and self.GetStockElsewhere then
        local elsewhere, places = self:GetStockElsewhere(activeStep.itemID)
        if elsewhere > 0 then
            task.elsewhereQty, task.elsewherePlaces = elsewhere, places
        end
    end

    -- Evaluate historical median price anomaly / spike detection on active reagent
    local medianPrice, sampleCount = self:GetHistoricalMedianPrice(task.targetItemID)
    -- Use a lower recent baseline for warnings only. A rally never relaxes a buy limit.
    local ref = self:GetReferencePrice(task.targetItemID)
    if ref and ref.usable and ref.trend == "falling" and ref.recent < medianPrice then
        medianPrice, sampleCount = ref.recent, 3
    end
    task.historicalMedianPrice = medianPrice
    task.historicalSampleCount = sampleCount
    local spikeMult = (self.CONFIG and self.CONFIG.PRICE_SPIKE_WARN_MULT) or 1.35
    if medianPrice and medianPrice > 0 and sampleCount >= 2 and task.targetUnitPrice > (medianPrice * spikeMult) then
        task.isPriceSpiked = true
        task.priceSpikeRatio = task.targetUnitPrice / medianPrice
    else
        task.isPriceSpiked = false
        task.priceSpikeRatio = nil
    end

    if prevItemID ~= task.targetItemID then
        task.verifiedAt, task.verifiedCheapQty, task.verifiedItemID = nil, nil, nil
        task.bestAuctionID = nil
        task.bestBuyoutAmount = nil
        task.isVerifying = false
    end
    self:UpdateTaskReach(task)
    self:GetTaskBucket(task)
end

-- What one unit of a reagent costs to buy: the vendor price, or the auction house when lower.
-- Returns the price (nil when neither is known) and whether it comes from a vendor.
local function MarketReagentPrice(itemID)
    local vendorPrice = addon:GetVendorPrice(itemID)
    local ahPrice = addon:GetCachedMinPrice(itemID)
    if vendorPrice and ahPrice and ahPrice > 0 and ahPrice < vendorPrice then
        return ahPrice, false
    end
    if vendorPrice then
        return vendorPrice, true
    end
    return ahPrice, false
end

function addon:UpdateOwnedMaterialValues(task)
    local materialValue, cashNeeded = 0, 0
    local parentTrace = self.priceTrace
    local trace = { oldestAge = 0, usesEstimate = false }
    self.priceTrace = trace
    local vendor, market = false, false
    for _, line in ipairs(task.shoppingList) do
        local price, isVendor = MarketReagentPrice(line.itemID)
        if price then
            if isVendor then vendor = true else market = true end
        end
        if materialValue and not price then
            materialValue = nil
        elseif materialValue then
            materialValue = materialValue + line.requiredQty * price
        end
        local toAcquire = line.needQty + (line.vendorQty or 0)
        if toAcquire > 0 then
            if not price then cashNeeded = nil
            elseif cashNeeded then cashNeeded = cashNeeded + toAcquire * price end
        end
    end
    self.priceTrace = parentTrace
    if parentTrace then
        parentTrace.oldestAge = math.max(parentTrace.oldestAge, trace.oldestAge)
        parentTrace.usesEstimate = parentTrace.usesEstimate or trace.usesEstimate
    end
    task.materialValue, task.cashNeeded = materialValue, cashNeeded
    task.ownedPriceAge, task.ownedUsesEstimate = trace.oldestAge, trace.usesEstimate
    task.ownedUsesVendor, task.ownedUsesMarket = vendor, market
    task.ownedOutputAsking, task.ownedOutputPriceAge, task.ownedPrimaryMargin = nil, nil, nil
    if type(task.outputItemID) == "number" and task.outputItemID > 0 and self.GetPriceInfo then
        local info = self:GetPriceInfo(task.outputItemID)
        if info and info.source == "scan" and info.fresh and type(info.price) == "number" and info.price > 0 then
            task.ownedOutputAsking, task.ownedOutputPriceAge = info.price, info.age
            if materialValue and task.yieldVerified and type(task.avgMade) == "number" and task.avgMade > 0 then
                local revenue = info.price * task.avgMade * self:GetMarketNetMultiplier()
                task.ownedPrimaryMargin = math.floor(revenue + 0.5) - materialValue
            end
        end
    end
end

-- Units of an item still selling: this character's listings at or below the market, plus what
-- its alts have listed (by Syndicator, when installed). The second value is the alts' share.
function addon:GetListedQuantity(itemID)
    local owned = itemID and self:GetMarketData().ownedAuctions[itemID]
    -- Syndicator does not identify the market of an alt listing. It cannot cap this market.
    return (owned and owned.liveQty or 0), 0
end

-- A recipe the crafter knows that makes a reagent from bought materials, and what one unit
-- made that way costs. One level deep only: its own materials are priced at the market.
-- Recipes on cooldown, and ones using the item being made, are skipped.
local function FindIntermediateRecipe(charData, itemID, parentOutputID, now)
    if not charData or not charData.professions or not itemID then
        return nil
    end
    local best
    for profName, prof in pairs(charData.professions) do
        for key, sub in pairs(prof.recipes or {}) do
            local made = sub.avgMade or 1
            local subOutput = tonumber(sub.outputItemID or key)
            local readyAt = (charData.cooldowns and charData.cooldowns[itemID]) or sub.cooldownReadyAt or 0
            if subOutput == itemID and sub.yieldVerified == true and made > 0 and readyAt <= now
                and not addon:IsLimitedRecipe(itemID, sub)
                and sub.reagents and #sub.reagents > 0 then
                local cost, parts = 0, {}
                for i = 1, #sub.reagents do
                    local sr = sub.reagents[i]
                    local p, isVendor = MarketReagentPrice(sr.itemID)
                    if not p or sr.itemID == parentOutputID or sr.itemID == itemID then
                        cost = nil
                        break
                    end
                    cost = cost + p * (sr.count or 1)
                    parts[i] = { itemID = sr.itemID, name = sr.name or ("Item #" .. tostring(sr.itemID)),
                        perUnit = (sr.count or 1) / made, unitPrice = p, isVendor = isVendor }
                end
                if cost and (not best or cost / made < best.unitCost) then
                    best = { profName = profName, recipe = sub, made = made, unitCost = cost / made, parts = parts }
                end
            end
        end
    end
    return best
end

-- Compare individual uses, not assumed shared cooldown groups. A timer never creates
-- a purchase recommendation; unverified yields and missing venue prices stay unknown.
function addon:GetCooldownPlans()
    local char = KwikCraftDB.chars[self:GetCharKey()]
    local now = (GetServerTime and GetServerTime()) or time()
    local rows = {}
    for profName, prof in pairs(char and char.professions or {}) do
        for key, recipe in pairs(prof.recipes or {}) do
            local id = tonumber(recipe.outputItemID or key)
            local ready = (char.cooldowns and char.cooldowns[id]) or recipe.cooldownReadyAt or 0
            if id and id > 0 and (ready > 0 or self:IsLimitedRecipe(id, recipe)) then
                local materials, cost, cash = {}, 0, 0
                for _, line in ipairs(recipe.reagents or {}) do
                    local count = line.count or 1
                    local price = MarketReagentPrice(line.itemID)
                    local need = math.max(0, count - self:GetBagItemCount(line.itemID))
                    tinsert(materials, string.format("%dx %s", count, line.name or self:GetItemName(line.itemID)))
                    cost = price and cost and cost + count * price or nil
                    if need > 0 then cash = price and cash and cash + need * price or nil end
                end
                if #materials == 0 then cost, cash = nil, nil end
                local ask = self:GetCachedMinPrice(id)
                local margin
                if ask and cost and recipe.yieldVerified and (recipe.avgMade or 0) > 0
                    and not self:IsSoulboundItem(id, recipe) then
                    margin = math.floor(ask * recipe.avgMade * self:GetMarketNetMultiplier() + 0.5) - cost
                end
                tinsert(rows, { id = id, name = recipe.name or self:GetItemName(id), prof = profName,
                    inputs = table.concat(materials, ", "), cost = cost, cash = cash, margin = margin,
                    remaining = math.max(0, ready - now) })
            end
        end
    end
    table.sort(rows, function(left, right)
        if (left.remaining > 0) ~= (right.remaining > 0) then return left.remaining == 0 end
        if left.margin ~= right.margin then return (left.margin or -math.huge) > (right.margin or -math.huge) end
        return left.id < right.id
    end)
    return rows
end
-- Only recognized, repeatable consumables use a batch floor. Gear, transmutations
-- and unknown products retain the per-craft threshold. Never relax expensive plans.
local function RestockPolicy(prof, recipe, output, cost, yield)
    local cfg = addon.CONFIG
    if cost >= cfg.EXPENSIVE_CRAFT_COST or not output or output <= 0 then return end
    local food = prof == "Cooking"
    local name = recipe.name or ""
    if not food and not (prof == "Alchemy" and (name:find("Potion") or name:find("Elixir")
        or name:find("Flask of ") or name:find(" Oil$") or name == "Gift of Arthas")) then return end
    local sample = { outputItemID = output, avgMade = yield }
    addon:ApplySaleOutcomes(sample)
    local n, why = food and 3 or cfg.DEFAULT_CRAFT_BATCH, "test batch"
    local minRoi = cfg.MIN_ROI_PERCENT
    if sample.sellThroughMeasured and sample.sellThrough < 0.35 then
        n, why = 1, "frequent expirations"
    elseif sample.recentOutcomes and sample.sellThrough >= addon.STRONG_SELL_THROUGH then
        local soldCrafts = math.floor(sample.soldUnits / yield)
        n = math.min(cfg.STRONG_SELLER_MAX_CRAFTS, math.max(n, soldCrafts))
        why, minRoi = "strong sell-through", cfg.STRONG_SELLER_MIN_ROI
    end
    return n, why, sample.depositLoss, minRoi
end
function addon:CraftReceiptKey(owner, profession, output, recipe)
    return table.concat({ owner, profession, output or 0, recipe }, ":")
end

-- Evaluate a single profession recipe and return a task table if actionable
local function EvaluateRecipe(profName, curRank, maxRank, outputItemID, recipe, ownerCharKey)
    local cfg = addon.CONFIG
    local isLevelingProf = (curRank or 0) < (maxRank or 0)
    local skillType = recipe.skillType or "trivial"
    local isSkillUpCandidate = (skillType == "optimal" or skillType == "medium")

    -- Skip recipes currently on an active profession cooldown
    local now = (GetServerTime and GetServerTime()) or time()
    local resolvedOutputID = tonumber(recipe.outputItemID or outputItemID)
    if resolvedOutputID and resolvedOutputID > 0 then
        if addon:IsSoulboundItem(resolvedOutputID, recipe) then
            return nil, "soulbound"
        end
        if not (KwikCraftDB and KwikCraftDB.itemBind and KwikCraftDB.itemBind[resolvedOutputID] ~= nil) then
            addon.pendingBindItemIDs = addon.pendingBindItemIDs or {}
            addon.pendingBindItemIDs[resolvedOutputID] = true
        end
    end
    local charData = KwikCraftDB and KwikCraftDB.chars and KwikCraftDB.chars[ownerCharKey or addon:GetCharKey()]
    local cdReadyAt = (charData and charData.cooldowns and resolvedOutputID and charData.cooldowns[resolvedOutputID])
        or recipe.cooldownReadyAt or 0
    if cdReadyAt > now then
        return nil, "cooldown"
    end
    if resolvedOutputID and resolvedOutputID > 0 and recipe.yieldVerified ~= true then
        return nil, "yieldUnknown"
    end

    -- Sum reagent costs and identify the highest-cost-weight AH bottleneck reagent
    local totalReagentCost = 0
    local bottleneckReagent = nil
    local bottleneckWeight = -1
    local fallbackVendorReagent = nil
    local resolvedReagents = {}

    if not recipe.reagents or #recipe.reagents == 0 then
        return nil, "missingReagents"
    end

    -- A reagent the crafter can make for less than it sells for is made: its materials go on
    -- the shopping list in its place and its recipe on the list of crafts to do first.
    -- Materials needed twice (directly and for an intermediate) share one shopping step.
    local preCrafts = {}
    local merged, order = {}, {}
    local function AddReagent(itemID, name, count, unitPrice, isVendor, viaItemID, viaRatio)
        local entry = merged[itemID]
        if not entry then
            entry = { itemID = itemID, name = name, count = 0, unitPrice = unitPrice, isVendor = isVendor,
                viaItemID = viaItemID, viaRatio = viaRatio }
            merged[itemID] = entry
            tinsert(order, entry)
        elseif entry.viaItemID ~= viaItemID then
            entry.viaItemID, entry.viaRatio = nil, nil
        end
        entry.count = entry.count + count
    end
    for i = 1, #recipe.reagents do
        local r = recipe.reagents[i]
        local rPrice, isVendor = MarketReagentPrice(r.itemID)
        local rCount = r.count or 1
        local via = FindIntermediateRecipe(charData, r.itemID, resolvedOutputID, now)
        if via and (not rPrice or via.unitCost < rPrice) then
            tinsert(preCrafts, {
                itemID = r.itemID,
                name = r.name or via.recipe.name or ("Item #" .. tostring(r.itemID)),
                perCraft = rCount,
                avgMade = via.made,
                unitCost = via.unitCost,
                marketPrice = rPrice,
                profName = via.profName,
                recipeName = via.recipe.name,
                recipeID = via.recipe.recipeID,
                skillIndex = via.recipe.skillIndex,
                apiType = via.recipe.apiType or "TRADESKILL",
            })
            for j = 1, #via.parts do
                local part = via.parts[j]
                AddReagent(part.itemID, part.name, part.perUnit * rCount, part.unitPrice, part.isVendor,
                    r.itemID, part.perUnit)
            end
        elseif not rPrice then
            -- Cannot price recipe until all non-vendor reagents have baseline AH prices
            return nil, "missingPrice", r.itemID
        else
            AddReagent(r.itemID, r.name or ("Item #" .. tostring(r.itemID)), rCount, rPrice, isVendor)
        end
    end

    for i = 1, #order do
        local entry = order[i]
        local lineCost = entry.unitPrice * entry.count
        entry.lineCost = lineCost
        totalReagentCost = totalReagentCost + lineCost
        tinsert(resolvedReagents, entry)
        local isVendor = entry.isVendor
        if not isVendor then
            if lineCost > bottleneckWeight then
                bottleneckWeight = lineCost
                bottleneckReagent = entry
            end
        elseif not fallbackVendorReagent or lineCost > fallbackVendorReagent.lineCost then
            fallbackVendorReagent = entry
        end
    end

    if not bottleneckReagent and fallbackVendorReagent then
        bottleneckReagent = fallbackVendorReagent
    end

    if totalReagentCost <= 0 or not bottleneckReagent then
        return nil, "missingReagents"
    end

    -- Output revenue calculation (0 for pure enchant spells without an auctionable item output)
    local outputUnitPrice = 0
    if resolvedOutputID and resolvedOutputID > 0 then
        local cachedOutPrice = addon:GetCachedMinPrice(resolvedOutputID)
        if not cachedOutPrice then
            return nil, "missingPrice", resolvedOutputID
        end
        outputUnitPrice = cachedOutPrice
    end

    local avgMade = recipe.avgMade or 1
    local grossOutputValue = outputUnitPrice * avgMade
    local netOutputValue = math.floor(grossOutputValue * addon:GetMarketNetMultiplier() + 0.5)
    local netProfitPerCraft = netOutputValue - totalReagentCost
    local roi = netProfitPerCraft / totalReagentCost

    local taskType
    local priorityScore
    local batchCrafts
    local minRequiredProfit
    local target, reason, loss, minRoi = RestockPolicy(profName, recipe, resolvedOutputID, totalReagentCost, avgMade)
    local limited = addon:IsLimitedRecipe(resolvedOutputID, recipe) or cdReadyAt > 0
    if limited then target = nil end
    local batchFloor

    if isSkillUpCandidate and isLevelingProf and netProfitPerCraft >= cfg.LEVELUP_MAX_LOSS then
        taskType = addon.TASK_TYPES.SKILL_UP
        batchCrafts = cfg.SKILLUP_CRAFT_BATCH or 3
        minRequiredProfit = cfg.LEVELUP_MAX_LOSS
        priorityScore = cfg.SKILLUP_PRIORITY_BOOST + netProfitPerCraft
        if skillType == "optimal" then
            priorityScore = priorityScore + cfg.OPTIMAL_BONUS
        end
    elseif target then
        local net = netProfitPerCraft - loss
        if net * target < cfg.CONSUMABLE_BATCH_PROFIT or net < totalReagentCost * minRoi then
            return nil, "threshold"
        end
        taskType, batchCrafts = addon.TASK_TYPES.PROFIT_CRAFT, target
        batchFloor = cfg.CONSUMABLE_BATCH_PROFIT
        minRequiredProfit = batchFloor / target + loss
        priorityScore = netProfitPerCraft * (1 + math.min(roi, 2.0))
    elseif outputUnitPrice > 0 and netProfitPerCraft >= cfg.MIN_PROFIT_COPPER and roi >= cfg.MIN_ROI_PERCENT then
        taskType = addon.TASK_TYPES.PROFIT_CRAFT
        batchCrafts = cfg.DEFAULT_CRAFT_BATCH or 5
        minRequiredProfit = cfg.MIN_PROFIT_COPPER
        priorityScore = netProfitPerCraft * (1 + math.min(roi, 2.0))
        if isSkillUpCandidate and isLevelingProf then
            priorityScore = priorityScore + (cfg.SKILLUP_PRIORITY_BOOST * 0.5)
        end
    else
        return nil, "threshold"
    end

    if limited then batchCrafts = 1 end
    -- Units already listed at or below the market are stock still selling: make only the rest of
    -- the batch, and nothing while the listings cover it. Skill-ups are about the skill point.
    local targetCrafts = batchCrafts
    local listedQty, altListedQty = 0, 0
    if taskType == addon.TASK_TYPES.PROFIT_CRAFT then
        listedQty, altListedQty = addon:GetListedQuantity(resolvedOutputID)
        if listedQty > 0 then
            batchCrafts = batchCrafts - math.floor(listedQty / avgMade + 1e-9)
            if batchCrafts < 1 then
                addon:Debug(string.format("Holding off %s: %d already listed at the market price.",
                    tostring(recipe.name), listedQty))
                return nil, "listed"
            end
        end
    end

    if batchFloor and (netProfitPerCraft - loss) * batchCrafts < batchFloor then return nil, "listed" end
    -- Build ordered multi-reagent shopping list (highest lineCost first so bottleneck leads)
    table.sort(resolvedReagents, function(a, b)
        if a.lineCost ~= b.lineCost then
            return a.lineCost > b.lineCost
        end
        return a.itemID < b.itemID
    end)

    local shoppingList = {}
    for i = 1, #resolvedReagents do
        local r = resolvedReagents[i]
        local otherReagentsCost = totalReagentCost - r.lineCost
        local maxAllowedLine = netOutputValue - otherReagentsCost - minRequiredProfit
        local rMaxUnitBuy = math.floor(maxAllowedLine / r.count)
        if rMaxUnitBuy < r.unitPrice then
            rMaxUnitBuy = r.unitPrice
        end
        local requiredQty = math.ceil(r.count * batchCrafts - 1e-9)
        local haveQty = addon:GetBagItemCount(r.itemID)
        local missingQty = math.max(0, requiredQty - haveQty)
        tinsert(shoppingList, {
            itemID = r.itemID,
            name = r.name,
            count = r.count,
            unitPrice = r.unitPrice,
            lineCost = r.lineCost,
            maxUnitBuy = not r.isVendor and rMaxUnitBuy or nil,
            isVendor = r.isVendor,
            requiredQty = requiredQty,
            haveQty = haveQty,
            needQty = missingQty,
            viaItemID = r.viaItemID,
            viaRatio = r.viaRatio,
        })
    end

    local batchNetProfit = netProfitPerCraft * batchCrafts

    local currentCharKey = addon:GetCharKey()
    local effectiveOwner = ownerCharKey or currentCharKey
    local ownerShortName = addon:ShortCharName(effectiveOwner)

    local task = {
        taskType = taskType,
        profName = profName,
        ownerCharKey = effectiveOwner,
        ownerName = ownerShortName,
        isAltTask = (effectiveOwner ~= currentCharKey),
        recipeName = recipe.name,
        skillType = skillType,
        skillIndex = recipe.skillIndex,
        recipeID = recipe.recipeID,
        apiType = recipe.apiType or "TRADESKILL",
        outputItemID = resolvedOutputID,
        outputName = recipe.name,
        outputUnitPrice = outputUnitPrice,
        avgMade = avgMade,
        yieldVerified = recipe.yieldVerified,
        replacementReagents = recipe.reagents,
        totalReagentCost = totalReagentCost,
        netOutputValue = netOutputValue,
        netProfit = netProfitPerCraft,
        batchNetProfit = batchNetProfit,
        batchCrafts = batchCrafts,
        targetCrafts = targetCrafts,
        fullBatchCrafts = batchCrafts,
        plannedFloor = minRequiredProfit,
        -- The market table already scopes the buyer and house. Keep separate lots for shared inputs.
        receiptKey = addon:CraftReceiptKey(effectiveOwner, profName, resolvedOutputID,
            recipe.recipeID or recipe.name or outputItemID),
        limitedUse = limited,
        batchFloor = batchFloor,
        restockReason = batchFloor and reason or nil,
        plannedDeposit = batchFloor and loss or nil,
        minRoi = batchFloor and minRoi or nil,
        listedQty = listedQty > 0 and listedQty or nil,
        altListedQty = altListedQty > 0 and altListedQty or nil,
        preCrafts = #preCrafts > 0 and preCrafts or nil,
        roi = roi,
        priorityScore = priorityScore,
        bottleneckReagent = bottleneckReagent,
        shoppingList = shoppingList,
        shoppingIndex = 1,
    }

    addon:SyncTaskShoppingStep(task)

    addon:Debug(string.format(
        "Task [%s] %s (%s): Cost=%s, NetOut=%s, NetProfit=%s, ROI=%.1f%%, Bottleneck=%s <= %s",
        taskType, recipe.name, profName,
        addon:FormatGold(totalReagentCost),
        addon:FormatGold(netOutputValue),
        addon:FormatGold(netProfitPerCraft),
        roi * 100,
        bottleneckReagent.name,
        addon:FormatGold(task.maxUnitBuy)
    ))

    return task
end

-- A one-craft inventory plan, independent of auction profitability. It is advisory only:
-- purchases and posts are never authorized by this task.
local function EvaluateOwnedRecipe(profName, outputItemID, recipe, charKey)
    local now = (GetServerTime and GetServerTime()) or time()
    local output = tonumber(recipe.outputItemID or outputItemID)
    if output and output > 0 then
        if addon:IsSoulboundItem(output, recipe) then
            return nil
        end
        if not (KwikCraftDB and KwikCraftDB.itemBind and KwikCraftDB.itemBind[output] ~= nil) then
            addon.pendingBindItemIDs = addon.pendingBindItemIDs or {}
            addon.pendingBindItemIDs[output] = true
        end
    end
    local charData = KwikCraftDB.chars[charKey]
    local readyAt = (charData.cooldowns and charData.cooldowns[output]) or recipe.cooldownReadyAt or 0
    if readyAt > now or not recipe.reagents or #recipe.reagents == 0 then return nil end
    local byID, list = {}, {}
    for _, r in ipairs(recipe.reagents) do
        if not r.itemID or type(r.count) ~= "number" or r.count <= 0 then return nil end
        local line = byID[r.itemID]
        if not line then
            line = { itemID = r.itemID, name = r.name or ("Item #" .. tostring(r.itemID)), requiredQty = 0 }
            byID[r.itemID] = line
            tinsert(list, line)
        end
        line.requiredQty = line.requiredQty + r.count
    end
    local owned = false
    for _, line in ipairs(list) do
        local have = addon:GetBagItemCount(line.itemID)
        if math.min(have, line.requiredQty) > 0 then owned = true end
    end
    if not owned then return nil end
    local task = {
        ownedMaterials = true, taskType = addon.TASK_TYPES.OWNED_CRAFT,
        profName = profName, ownerCharKey = charKey, recipeName = recipe.name,
        skillType = recipe.skillType, recipeID = recipe.recipeID, skillIndex = recipe.skillIndex,
        apiType = recipe.apiType or "TRADESKILL", outputItemID = output, outputName = recipe.name,
        avgMade = recipe.avgMade or 1, yieldVerified = recipe.yieldVerified, batchCrafts = 1, priorityScore = 0,
        limitedUse = addon:IsLimitedRecipe(output, recipe) or readyAt > 0,
        shoppingList = list,
    }
    addon:SyncTaskShoppingStep(task)
    return task
end

-- Evaluate a static conversion / disenchant / material flip entry from Config.lua
local function EvaluateConversion(conv)
    local cfg = addon.CONFIG
    local inPrice = addon:GetCachedMinPrice(conv.inputItemID)
    local outPrice = addon:GetCachedMinPrice(conv.outputItemID)
    if not inPrice or not outPrice then
        return nil
    end

    local inputCount = conv.inputCount or 1
    local outputYield = conv.outputYield or 1
    local totalCost = inPrice * inputCount
    if totalCost <= 0 then
        return nil
    end

    local grossOut = outPrice * outputYield
    local netOut = math.floor(grossOut * addon:GetMarketNetMultiplier() + 0.5)
    local netProfit = netOut - totalCost
    local roi = netProfit / totalCost

    if netProfit < cfg.MIN_CONVERSION_PROFIT or roi < cfg.MIN_CONVERSION_ROI then
        return nil
    end
    -- A batch's worth already listed at the market price is still selling; wait for it
    if addon:GetListedQuantity(conv.outputItemID) >= outputYield then
        return nil
    end

    local maxAllowedInputLine = netOut - cfg.MIN_CONVERSION_PROFIT
    local maxUnitBuy = math.floor(maxAllowedInputLine / inputCount)
    if maxUnitBuy < inPrice then
        maxUnitBuy = inPrice
    end

    local priorityScore = netProfit * (1 + math.min(roi, 1.5))

    local bottleneckReagent = {
        itemID = conv.inputItemID,
        name = conv.inputName,
        count = inputCount,
        unitPrice = inPrice,
        lineCost = totalCost,
    }

    local task = {
        taskType = addon.TASK_TYPES.CONVERSION_FLIP,
        profName = "Conversion",
        recipeName = conv.name,
        skillType = "conversion",
        outputItemID = conv.outputItemID,
        outputName = conv.outputName,
        outputUnitPrice = outPrice,
        avgMade = outputYield,
        totalReagentCost = totalCost,
        netOutputValue = netOut,
        netProfit = netProfit,
        batchNetProfit = netProfit,
        batchCrafts = 1,
        roi = roi,
        priorityScore = priorityScore,
        bottleneckReagent = bottleneckReagent,
        targetItemID = conv.inputItemID,
        targetItemName = conv.inputName,
        targetUnitPrice = inPrice,
        maxUnitBuy = maxUnitBuy,
        needQty = inputCount,
        verifiedCheapQty = nil,
    }
    addon:SyncTaskShoppingStep(task)
    return task
end

-- Evaluate a Disenchant Expected Value (EV) salvage target from Config.lua
local function EvaluateDisenchantTarget(de)
    local cfg = addon.CONFIG
    if not de or not de.inputItemID or not de.outputs or #de.outputs == 0 then
        return nil
    end
    local inPrice = addon:GetCachedMinPrice(de.inputItemID)
    if not inPrice or inPrice <= 0 then
        return nil
    end

    local expectedGross = 0
    local dominantOut = nil
    local dominantValue = -1
    for i = 1, #de.outputs do
        local out = de.outputs[i]
        local matPrice = addon:GetCachedMinPrice(out.itemID)
        if not matPrice or matPrice <= 0 then
            return nil
        end
        local weight = out.weight or 0
        local avgQty = out.avgQty or 1
        local contrib = matPrice * weight * avgQty
        expectedGross = expectedGross + contrib
        if contrib > dominantValue then
            dominantValue = contrib
            dominantOut = {
                itemID = out.itemID,
                name = out.name or ("Item #" .. tostring(out.itemID)),
                unitPrice = matPrice,
            }
        end
    end

    if expectedGross <= 0 or not dominantOut then
        return nil
    end

    local netExpectedOut = math.floor(expectedGross * addon:GetMarketNetMultiplier() + 0.5)
    local netProfit = netExpectedOut - inPrice
    local roi = netProfit / inPrice
    local minProfit = cfg.MIN_DE_PROFIT_COPPER or 8000
    local minRoi = cfg.MIN_DE_ROI_PERCENT or 0.20

    if netProfit < minProfit or roi < minRoi then
        return nil
    end

    local maxUnitBuy = math.max(inPrice, netExpectedOut - minProfit)
    local priorityScore = netProfit * (1 + math.min(roi, 1.5))

    local task = {
        taskType = addon.TASK_TYPES.DISENCHANT_EV,
        profName = "Disenchant",
        recipeName = de.name,
        skillType = "disenchant",
        outputItemID = dominantOut.itemID,
        outputName = dominantOut.name .. " (EV)",
        outputUnitPrice = netExpectedOut,
        avgMade = 1,
        totalReagentCost = inPrice,
        netOutputValue = netExpectedOut,
        netProfit = netProfit,
        batchNetProfit = netProfit,
        batchCrafts = 1,
        roi = roi,
        priorityScore = priorityScore,
        bottleneckReagent = {
            itemID = de.inputItemID,
            name = de.inputName,
            count = 1,
            unitPrice = inPrice,
            lineCost = inPrice,
        },
        targetItemID = de.inputItemID,
        targetItemName = de.inputName,
        targetUnitPrice = inPrice,
        maxUnitBuy = maxUnitBuy,
        needQty = 1,
        verifiedCheapQty = nil,
    }
    addon:SyncTaskShoppingStep(task)
    return task
end

-- Names of every item the recipes and static tables mention, so chat lines and cards can
-- name an item the client has not cached
local function CollectItemNames()
    local names = addon.itemNames or {}
    addon.itemNames = names
    for _, charData in pairs(KwikCraftDB.chars or {}) do
        for _, prof in pairs(charData.professions or {}) do
            for outputItemID, recipe in pairs(prof.recipes or {}) do
                if outputItemID > 0 and addon:IsItemLabel(recipe.name) then
                    names[outputItemID] = recipe.name
                end
                for i = 1, #(recipe.reagents or {}) do
                    local reagent = recipe.reagents[i]
                    if reagent.itemID and addon:IsItemLabel(reagent.name) then
                        names[reagent.itemID] = reagent.name
                    end
                end
            end
        end
    end
    local conversions = (addon.CONFIG and addon.CONFIG.CONVERSIONS) or {}
    for i = 1, #conversions do
        local conv = conversions[i]
        names[conv.inputItemID] = conv.inputName or names[conv.inputItemID]
        names[conv.outputItemID] = conv.outputName or names[conv.outputItemID]
    end
    local deTargets = (addon.CONFIG and addon.CONFIG.DISENCHANT_TARGETS) or {}
    for i = 1, #deTargets do
        local de = deTargets[i]
        names[de.inputItemID] = de.inputName or names[de.inputItemID]
        for j = 1, #(de.outputs or {}) do
            names[de.outputs[j].itemID] = de.outputs[j].name or names[de.outputs[j].itemID]
        end
    end
end

-- Lowest price a resale item may be posted at: what it cost plus the minimum profit, after the cut
local function ResaleFloor(unitCost)
    local cfg = addon.CONFIG or {}
    return math.ceil((unitCost + (cfg.SNIPE_MIN_UNIT_PROFIT or 2500)) / addon:GetMarketNetMultiplier())
end

-- Price to relist resale stock at. Undercut the market when that still clears cost plus the
-- minimum profit; while the market sits below that, ask the usual price and wait for the dip to pass.
function addon:GetResalePostPrice(task, marketPrice)
    local undercut = (self.CONFIG and self.CONFIG.UNDERCUT_COPPER) or 1
    local floorPrice = task.minFloorPrice or 0
    if marketPrice and marketPrice > 0 and marketPrice - undercut >= floorPrice then
        return marketPrice - undercut
    end
    if task.exitPrice then return floorPrice end
    return math.max(floorPrice, (task.outputUnitPrice or 0) - undercut)
end

-- Ways out of a resale lot the market has dropped below: hold for the old price, ask about
-- what it cost, or undercut today. Needs a fresh price and stock in bags. Changes nothing.
function addon:GetExitPlan(task)
    if not task or task.taskType ~= self.TASK_TYPES.RESALE or task.isVendorFlip
        or (task.outputInBags or 0) <= 0 then return end
    local id, qty = task.outputItemID, task.outputInBags
    local lot, info, kind = self:GetResaleHoldings()[id], self:GetPriceInfo(id), self:GetMarketKind()
    if not lot or not kind or not info or not info.fresh or info.price <= 0 then return end
    local undercut, mult = (self.CONFIG and self.CONFIG.UNDERCUT_COPPER) or 1, self:GetMarketNetMultiplier()
    local unitCost, sell = lot.cost / lot.qty, info.price - undercut
    local floor = ResaleFloor(unitCost)
    if sell <= 0 or sell >= floor then return end
    local plan = { qty = qty, market = info.price, sell = sell, even = math.max(math.ceil(unitCost / mult), sell),
        hold = math.max(floor, (task.outputUnitPrice or 0) - undercut),
        back = math.floor(sell * qty * mult + 0.5) }
    plan.net = plan.back - math.floor(unitCost * qty + 0.5)
    plan.holdRise = math.ceil((plan.hold / info.price - 1) * 100)
    plan.evenRise = math.max(0, math.ceil((plan.even / info.price - 1) * 100))
    local exit = lot.exit and lot.exit.market == kind and lot.exit
    plan.mode = exit and exit.mode or "hold"
    local ref, vendor = self:GetReferencePrice(id), self:GetVendorSellPrice(id)
    if vendor and vendor * qty > plan.back then
        plan.lean = "A vendor pays more: " .. self:FormatGold(vendor * qty) .. " for the lot."
    elseif exit and exit.mode == "sell" and sell < exit.price then
        plan.lean = "The price dropped again. Choose a new exit."
    elseif plan.net >= 0 then
        plan.lean = "Selling now still covers what you paid."
    elseif not ref or not ref.recent then
        plan.lean = "Too little recent price history to call a direction."
    elseif ref.sliding then
        plan.lean = "Still falling. Selling now limits the loss."
    elseif plan.evenRise <= 10 then
        plan.lean = "Close to break-even. A small rise covers it."
    else
        plan.lean = "Holding needs a " .. plan.holdRise .. "% recovery."
    end
    return plan
end

-- Save the player's choice for this lot and house. It moves the asking price only; posting
-- stays a separate click, and a later drop never lowers an accepted price.
function addon:SetResaleExit(task, mode)
    if self:HasPendingTransaction() then return false end
    local plan = self:GetExitPlan(task)
    if not plan or (mode ~= "hold" and mode ~= "even" and mode ~= "sell") then return false end
    self:GetResaleHoldings()[task.outputItemID].exit = mode ~= "hold"
        and { mode = mode, price = plan[mode], market = self:GetMarketKind() } or nil
    self:SyncResaleTask(task)
    self:FireCallback("PURCHASE_STATE_CHANGED", task)
    return true
end

-- What the purchases a card still asks for would cost at current prices
local function RemainingBuyCost(task)
    if task.restockHeld then return 0 end
    local list = task.shoppingList
    if list and #list > 0 then
        local total = 0
        for i = 1, #list do
            local step = list[i]
            total = total + ((step.needQty or 0) + (step.vendorQty or 0)) * (step.unitPrice or 0)
        end
        return total
    end
    local need = (task.needQty or 0) - (task.purchasedQty or 0)
    return math.max(0, need) * (task.targetUnitPrice or 0)
end

function addon:GetRemainingBuyCost(task)
    return task and RemainingBuyCost(task) or 0
end

-- What a recipe card's purchases would cost at n crafts, after what it already has
local function BatchBuyCost(list, n)
    local total = 0
    for i = 1, #list do
        local step = list[i]
        local need = math.ceil(step.count * n - 1e-9) - (step.haveQty or 0)
            - (step.deliveryQty or 0) - (step.bankQty or 0)
        if need > 0 then
            total = total + need * (step.unitPrice or 0)
        end
    end
    return total
end

-- Finished units in bags count toward the batch of anything made to sell. A cooldown craft is
-- worth doing whenever it is ready, and a skill-up is about the point, not the stock.
local function CountsBagStock(task)
    return task.taskType == addon.TASK_TYPES.PROFIT_CRAFT and not task.limitedUse
        and type(task.avgMade) == "number" and task.avgMade > 0
end

-- Crafts a recipe card can buy for now: its full batch, cut down to what the spendable gold
-- and the stock verified under the buy limit cover, never below one craft. Reagents already
-- bought count as had, so a batch is never cut below them.
local function FitCraftBatch(task, gold)
    local list = task.shoppingList
    local full = task.fullBatchCrafts
    if not full or not list or #list == 0 then
        return task.batchCrafts
    end
    local minimum = 1
    for _, step in ipairs(list) do
        if not step.count or step.count <= 0 then return task.batchCrafts end
        if step.receipt then
            minimum = math.max(minimum, math.ceil(step.receipt.qty / step.count - 1e-9))
        end
    end
    local n, limit = full, nil
    local active = list[task.shoppingIndex or 1]
    if CountsBagStock(task) then
        n = n - math.floor((task.outputInBags or 0) / task.avgMade + 1e-9)
        if n < full then limit = "bags" end
    end
    if active and (task.verifiedCheapQty or 0) > 0 and (active.needQty or 0) > 0 then
        local stock = (active.haveQty or 0) + (active.bankQty or 0) + (active.deliveryQty or 0)
        local available = math.floor((task.verifiedCheapQty + stock) / active.count + 1e-9)
        if available < n then n, limit = available, "stock" end
    end
    if gold then
        while n > 1 and BatchBuyCost(list, n) > gold do
            n, limit = n - 1, "gold"
        end
    end
    local fit = math.min(full, math.max(n, minimum))
    if minimum > 1 and n < minimum then limit = "paid" end
    return fit, fit < full and limit or nil
end

-- Mark whether the character can pay for what a card asks it to buy, out of the gold above
-- its reserve. A snipe shrinks to the units it can afford and a recipe to the crafts it can
-- afford; the rest need all of their remaining purchases.
function addon:UpdateTaskReach(task)
    local gold = self:GetSpendableGold()
    if task.taskType ~= self.TASK_TYPES.RESALE then
        local fit, limit = FitCraftBatch(task, gold)
        -- Sync below re-enters with different material needs; keep the cause of the applied fit.
        if not task.fittingBatch then task.batchLimit = limit end
        if fit ~= task.batchCrafts and not task.fittingBatch then
            task.batchCrafts = fit
            task.batchNetProfit = (task.netProfit or 0) * fit
            for i = 1, #task.shoppingList do
                local step = task.shoppingList[i]
                step.requiredQty = math.ceil(step.count * fit - 1e-9)
            end
            task.fittingBatch = true
            self:SyncTaskShoppingStep(task)
            task.fittingBatch = nil
            return
        end
        task.outOfReach = gold ~= nil and RemainingBuyCost(task) > gold
        if CountsBagStock(task) and task.fullBatchCrafts then
            local below = task.batchFloor and (task.netOutputValue - task.totalReagentCost - task.plannedDeposit)
                * task.batchCrafts < task.batchFloor
            local inBags = task.outputInBags or 0
            task.restockHeld = inBags > 0
                and (below or inBags >= task.fullBatchCrafts * task.avgMade)
            if task.restockHeld then task.canBuyMaterial, task.readyToCraft = false, false end
            if below then task.outOfReach = true end
        else
            task.restockHeld = nil
        end
        return
    end
    if (task.maxUnitBuy or 0) <= 0 then
        return
    end
    local qty = task.snipeQtyCap or task.needQty or 1
    task.outOfReach = false
    if gold then
        task.outOfReach = gold < (task.targetUnitPrice or 0)
        qty = math.min(qty, math.max(1, math.floor(gold / task.maxUnitBuy)))
    end
    task.needQty = qty
end

-- A card whose purchases the character cannot pay for is not an offer. Anything with stock to
-- sell or collect, and a purchase still waiting on the server, keeps its card.
function addon:IsTaskOutOfReach(task)
    if not task or not task.outOfReach then
        return false
    end
    if task.isHolding or (task.holdQty or 0) > 0 or (task.outputInBags or 0) > 0
        or task.undercutAuctionID or task.mailQty or task.bankQty then
        return false
    end
    return not (self.GetPurchaseStage and self:GetPurchaseStage(task))
end

-- Buys left off the dashboard for want of gold: snipes skipped at evaluation plus hidden cards
function addon:CountOutOfReach()
    local count = self.snipesOutOfReach or 0
    local tasks = self.activeTasks or {}
    for i = 1, #tasks do
        if self:IsTaskOutOfReach(tasks[i]) then
            count = count + 1
        end
    end
    return count
end

-- A card's rank once the purse is taken into account. Each card's priority is marked down by
-- the share of the spendable gold its purchases would tie up, so while gold is short a cheap
-- buy with a good return beats a dear one with a slightly larger profit. With a large purse
-- the share is small and the ranking is the plain priority.
function addon:GetRankScore(task, gold)
    local score = task.priorityScore or 0
    if task.profitSignal and score > 0 then score = score * (1 + task.profitSignal.percent / 100) end
    local weight = (self.CONFIG and self.CONFIG.RETURN_WEIGHT) or 0
    if not gold or gold <= 0 or weight <= 0 or score <= 0 then
        return score
    end
    local cost = RemainingBuyCost(task)
    if cost <= 0 then
        return score
    end
    return score / (1 + weight * math.min(cost / gold, 1))
end

local function RankOrder(gold)
    return function(a, b)
        local ra, rb = addon:GetRankScore(a, gold), addon:GetRankScore(b, gold)
        if ra ~= rb then
            return ra > rb
        end
        if (a.netProfit or 0) ~= (b.netProfit or 0) then
            return (a.netProfit or 0) > (b.netProfit or 0)
        end
        return tostring(a.recipeName) < tostring(b.recipeName)
    end
end

-- Order the task list for the gold the character has now
function addon:RankTasks()
    local tasks = self.activeTasks or {}
    table.sort(tasks, RankOrder(self:GetSpendableGold()))
    return tasks
end

-- Share the spendable gold out across the buy cards in rank order, so the cards offered can
-- all be bought together. A snipe takes as many units as the gold left over covers; any
-- other buy needs all of its remaining purchases or waits. Cards with stock to sell, mail to
-- collect or a purchase in progress are not buys and keep their place.
-- Returns { gold, committed, free, waiting }, or nil when the client cannot report gold.
function addon:PlanPurse()
    local gold = self:GetSpendableGold()
    local tasks = self.activeTasks or {}
    local free, committed, waiting = gold, 0, 0
    for i = 1, #tasks do
        local task = tasks[i]
        task.overBudget = nil
        if gold and not self:IsTaskOutOfReach(task) and self:GetTaskBucket(task) == self.BUCKETS.BUY
            and not (self.GetPurchaseStage and self:GetPurchaseStage(task)) then
            local cost = RemainingBuyCost(task)
            if cost > 0 then
                if task.taskType == self.TASK_TYPES.RESALE and (task.maxUnitBuy or 0) > 0 then
                    local qty = math.min(task.needQty or 1, math.floor(free / task.maxUnitBuy))
                    if qty >= 1 then
                        task.needQty = qty
                        local spend = qty * (task.targetUnitPrice or 0)
                        committed = committed + spend
                        free = free - spend
                    else
                        task.overBudget = true
                        waiting = waiting + 1
                    end
                elseif cost <= free then
                    committed = committed + cost
                    free = free - cost
                else
                    task.overBudget = true
                    waiting = waiting + 1
                end
            end
        end
    end
    if not gold then
        self.purse = nil
        return nil
    end
    self.purse = { gold = gold, committed = committed, free = free, waiting = waiting }
    return self.purse
end

-- Keep a resale card in step with the stock bought for it and with the bags
function addon:SyncResaleTask(task)
    local holding = self:GetResaleHoldings()[task.outputItemID]
    local inBags = self:GetBagItemCount(task.outputItemID)
    task.holdQty = holding and holding.qty or nil
    task.outputInBags = holding and math.min(inBags, holding.qty) or 0
    task.mailQty, task.mailItemName = nil, nil
    if holding and inBags <= 0 then
        task.mailQty, task.mailItemName = holding.qty, task.outputName
    end
    local unitCost = holding and (holding.cost / holding.qty) or (task.targetUnitPrice or 0)
    task.holdUnitCost = holding and math.floor(unitCost + 0.5) or nil
    local exit = holding and holding.exit
    task.exitPrice = exit and exit.market == self:GetMarketKind() and exit.price or nil
    task.minFloorPrice = task.exitPrice or ResaleFloor(unitCost)
    local info = self:GetPriceInfo(task.outputItemID)
    local market = info and info.fresh and info.source == "scan" and info.price or 0
    task.postUnitPrice = self:GetResalePostPrice(task, market)
    local owned = self:GetMarketData().ownedAuctions[task.outputItemID]
    task.undercutAuctionID = (owned and owned.isUndercut) and owned.auctionID or nil
    task.ownedUnitPrice = owned and owned.unitPrice or nil
    self:UpdateTaskReach(task)
    self:GetTaskBucket(task)
end

-- A listing far enough below the item's own usual price to buy and relist.
-- Returns the task, or nil plus the reason there is none.
local function EvaluateSnipe(itemID)
    local entry = addon:GetMarketData().prices[itemID]
    if entry and entry.dismissedResale then return nil, "dismissed until next scan" end
    local cfg = addon.CONFIG
    local info = addon:GetPriceInfo(itemID)
    if not info or info.source ~= "scan" or not info.fresh or info.price <= 0 then
        return nil, "no current price"
    end
    local ref = addon:GetReferencePrice(itemID)
    if not ref then
        return nil, "no history"
    end
    if not ref.usable then
        return nil, ref.reason
    end
    local price = info.price
    if ref.sliding then return nil, "resale price still falling" end
    if not ref.exit then return nil, "insufficient recent history" end
    local discount = 1 - price / ref.exit
    local netSell = math.floor(ref.exit * addon:GetMarketNetMultiplier() + 0.5)
    local unitProfit = netSell - price
    if discount < cfg.SNIPE_MIN_DISCOUNT or unitProfit < cfg.SNIPE_MIN_UNIT_PROFIT then
        return nil, "no bargain"
    end
    -- Both limits must hold for every unit bought, not just the cheapest one
    if price > cfg.SNIPE_MAX_SPEND then return nil, "above snipe cap" end
    local maxUnitBuy = math.min(math.floor(ref.exit * (1 - cfg.SNIPE_MIN_DISCOUNT)),
        netSell - cfg.SNIPE_MIN_UNIT_PROFIT, cfg.SNIPE_MAX_SPEND)
    local needQty = math.min(cfg.SNIPE_MAX_UNITS, math.floor(cfg.SNIPE_MAX_SPEND / maxUnitBuy))
    local roi = unitProfit / price
    local name = addon:GetItemName(itemID)
    local trace = addon.priceTrace
    if trace and info.age > trace.oldestAge then
        trace.oldestAge = info.age
    end
    local task = {
        taskType = addon.TASK_TYPES.RESALE,
        profName = "Resale",
        recipeName = "Resell " .. name,
        skillType = "resale",
        outputItemID = itemID,
        outputName = name,
        outputUnitPrice = ref.exit,
        avgMade = 1,
        totalReagentCost = price,
        netOutputValue = netSell,
        netProfit = unitProfit,
        batchNetProfit = unitProfit,
        batchCrafts = 1,
        roi = roi,
        priorityScore = unitProfit * (1 + math.min(roi, 1.5)),
        targetItemID = itemID,
        targetItemName = name,
        targetUnitPrice = price,
        maxUnitBuy = maxUnitBuy,
        needQty = needQty,
        snipeQtyCap = needQty,
        refPrice = ref.exit,
        refSamples = ref.samples,
        refSpan = ref.span,
        refSpread = ref.spread,
        refConfidence = ref.confidence,
        discount = discount,
    }
    addon:SyncResaleTask(task)
    if addon.ApplySaleOutcomes then
        addon:ApplySaleOutcomes(task)
        if task.netProfit < cfg.SNIPE_MIN_UNIT_PROFIT then
            return nil, "no bargain after deposits"
        end
        task.maxUnitBuy = math.min(task.maxUnitBuy, netSell - task.depositLoss - cfg.SNIPE_MIN_UNIT_PROFIT)
    end
    if addon:IsTaskOutOfReach(task) then
        return nil, "not enough gold"
    end
    return task
end

-- A listing below what a vendor pays for the item: buy it and sell it to any vendor. No
-- price history is needed, since the vendor price is fixed. Returns the task or nil plus why.
local function EvaluateVendorFlip(itemID)
    local cfg = addon.CONFIG
    local entry = addon:GetMarketData().prices[itemID]
    if entry and entry.dismissedResale then return nil, "dismissed until next scan" end
    local now = (GetServerTime and GetServerTime()) or time()
    if not entry or not entry.minPrice or entry.minPrice <= 0 or not entry.timestamp
        or now - entry.timestamp > (cfg.PRICE_STALE_SECONDS or 3600) then
        return nil, "no current price"
    end
    local sell = addon:GetVendorSellPrice(itemID)
    local price = entry.minPrice
    if not sell or price >= sell then
        return nil, "not below vendor price"
    end
    local unitProfit = sell - price
    local cap = cfg.VENDOR_FLIP_MAX_SPEND or 200000
    if price > cap then return nil, "above vendor flip cap" end
    local maxUnitBuy = math.min(sell - 1, cap)
    local needQty = math.min(cfg.VENDOR_FLIP_MAX_UNITS or 200, math.floor(cap / maxUnitBuy))
    -- Browse depth spans every price. Only inspection can establish a multi-unit fill.
    local expected = unitProfit
    if expected < (cfg.VENDOR_FLIP_MIN_PROFIT or 500) then
        return nil, "too little in it"
    end
    local roi = unitProfit / price
    local name = addon:GetItemName(itemID)
    local trace = addon.priceTrace
    if trace and (now - entry.timestamp) > trace.oldestAge then
        trace.oldestAge = now - entry.timestamp
    end
    local task = {
        taskType = addon.TASK_TYPES.RESALE,
        isVendorFlip = true,
        profName = "Resale",
        recipeName = "Vendor " .. name,
        skillType = "resale",
        outputItemID = itemID,
        outputName = name,
        outputUnitPrice = sell,
        avgMade = 1,
        totalReagentCost = price,
        netOutputValue = sell,
        netProfit = unitProfit,
        batchNetProfit = unitProfit,
        batchCrafts = 1,
        roi = roi,
        -- Start conservatively; inspection and the actual quote refine the spread.
        priorityScore = expected * (1 + math.min(roi, 1.5)),
        targetItemID = itemID,
        targetItemName = name,
        targetUnitPrice = price,
        maxUnitBuy = maxUnitBuy,
        needQty = needQty,
        snipeQtyCap = needQty,
        vendorPrice = sell,
        expectedProfit = expected,
    }
    addon:SyncResaleTask(task)
    if addon:IsTaskOutOfReach(task) then
        return nil, "not enough gold"
    end
    return task
end

-- Every current vendor flip the character can pay for, best first, plus how many cost too much
function addon:FindVendorFlips()
    self:InitDB()
    local flips = {}
    local outOfReach = 0
    for itemID in pairs(self:GetMarketData().prices) do
        local task, reason = Traced(EvaluateVendorFlip, itemID)
        if task then
            tinsert(flips, task)
        elseif reason == "not enough gold" then
            outOfReach = outOfReach + 1
        end
    end
    local gold = self:GetSpendableGold()
    table.sort(flips, function(a, b)
        local ra, rb = self:GetRankScore(a, gold), self:GetRankScore(b, gold)
        if ra ~= rb then
            return ra > rb
        end
        return a.outputItemID < b.outputItemID
    end)
    return flips, outOfReach
end

-- Stock already bought for resale stays on a card until it is posted, whatever the market does
local function HoldingTask(itemID, holding)
    local ref = addon:GetReferencePrice(itemID)
    local market = addon:GetMarketKind()
    local ownTarget = market and holding.targetMarket == market and holding.target
    local sellPrice = (ref and ref.usable and ref.exit) or ownTarget or addon:GetCachedMinPrice(itemID) or 0
    local unitCost = holding.cost / holding.qty
    local unitProfit = math.floor(sellPrice * addon:GetMarketNetMultiplier() + 0.5) - math.floor(unitCost + 0.5)
    local name = holding.name or addon:GetItemName(itemID)
    if holding.vendor then
        sellPrice = addon:GetVendorSellPrice(itemID) or holding.target or 0
        unitProfit = sellPrice - math.floor(unitCost + 0.5)
    end
    local task = {
        taskType = addon.TASK_TYPES.RESALE,
        isHolding = true,
        isVendorFlip = holding.vendor or nil,
        profName = "Resale",
        recipeName = (holding.vendor and "Vendor " or "Resell ") .. name,
        skillType = "resale",
        outputItemID = itemID,
        outputName = name,
        outputUnitPrice = sellPrice,
        marketPriceUnknown = not holding.vendor and sellPrice <= 0 or nil,
        avgMade = 1,
        totalReagentCost = math.floor(unitCost + 0.5),
        netProfit = unitProfit,
        batchNetProfit = unitProfit,
        batchCrafts = 1,
        roi = (unitCost > 0) and (unitProfit / unitCost) or 0,
        priorityScore = math.max(unitProfit, 0) * holding.qty + 1,
        targetItemID = itemID,
        targetItemName = name,
        targetUnitPrice = math.floor(unitCost + 0.5),
        maxUnitBuy = 0,
        needQty = 0,
        refPrice = sellPrice,
        refSamples = ref and ref.samples or nil,
        refSpan = ref and ref.span or nil,
        refSpread = ref and ref.spread or nil,
        refConfidence = ref and ref.confidence or nil,
    }
    addon:SyncResaleTask(task)
    return task
end

-- Every current snipe the character can pay for, best first, plus why each watched item is
-- not one and how many bargains cost more than the gold it may spend
function addon:FindSnipes()
    self:InitDB()
    local snipes, watched = {}, {}
    local outOfReach = 0
    for itemID in pairs(self:GetMarketData().prices) do
        -- Items without history can never qualify; skipping them keeps a large price cache cheap
        if KwikCraftDB.watchlist[itemID] and not self:GetMarketData().priceHistory[itemID] then
            watched[itemID] = "no history"
        elseif self:GetMarketData().priceHistory[itemID] and not self:GetVendorPrice(itemID) then
            local task, reason = Traced(EvaluateSnipe, itemID)
            if task then
                tinsert(snipes, task)
            else
                if reason == "not enough gold" then
                    outOfReach = outOfReach + 1
                end
                if KwikCraftDB.watchlist[itemID] then
                    watched[itemID] = reason
                end
            end
        end
    end
    for itemID in pairs(KwikCraftDB.watchlist) do
        if not self:GetMarketData().prices[itemID] then
            watched[itemID] = "not scanned yet"
        end
    end
    local gold = self:GetSpendableGold()
    table.sort(snipes, function(a, b)
        local ra, rb = self:GetRankScore(a, gold), self:GetRankScore(b, gold)
        if ra ~= rb then
            return ra > rb
        end
        return a.outputItemID < b.outputItemID
    end)
    return snipes, watched, outOfReach
end

-- /kcraft snipes
function addon:PrintSnipes()
    local snipes, watched, outOfReach = self:FindSnipes()
    if outOfReach > 0 then
        local spendable, reserve = self:GetSpendableGold()
        self:Print(string.format("%d more bargain%s cost more than the %s this character can spend (%s is kept back).",
            outOfReach, outOfReach == 1 and "" or "s", self:FormatGold(spendable or 0), self:FormatGold(reserve)))
    end
    if #snipes == 0 then
        self:Print("No snipes right now. A snipe needs a price from this hour that is well below"
            .. " what the item usually costs across several days of your own scans.")
    else
        self:Print(string.format("=== Snipes (%d) ===", #snipes))
        for i = 1, #snipes do
            local task = snipes[i]
            self:Print(string.format("  %s: %s now, usually %s (%d%% below, %d samples, %s confidence), about +%s each",
                task.outputName, self:FormatGold(task.targetUnitPrice), self:FormatGold(task.refPrice),
                math.floor(task.discount * 100 + 0.5), task.refSamples, task.refConfidence,
                self:FormatGold(task.netProfit)))
        end
    end
    local notes = {}
    for itemID, reason in pairs(watched) do
        tinsert(notes, string.format("%s (%s)", self:GetItemName(itemID), reason))
    end
    table.sort(notes)
    if #notes > 0 then
        self:Print("Watched, no snipe: " .. table.concat(notes, ", "))
    end
    local held = {}
    for itemID, holding in pairs(self:GetResaleHoldings()) do
        tinsert(held, string.format("%dx %s (cost %s each)", holding.qty,
            holding.name or self:GetItemName(itemID), self:FormatGold(math.floor(holding.cost / holding.qty + 0.5))))
    end
    table.sort(held)
    if #held > 0 then
        self:Print("Bought for resale, not yet posted: " .. table.concat(held, ", "))
    end
end

-- Do not let a finished or abandoned batch claim future, unrelated purchases.
-- Only prune at a rebuild with a readable inventory and no delivery in flight.
local function PruneEmptyOrders(self)
    local orders = Orders()
    local count = GetItemCount or (C_Item and C_Item.GetItemCount)
    if not orders or not count or self.mailOpen or self:HasPendingTransaction() then return end
    local pending = KwikCraftDB.pendingOwnedMail and KwikCraftDB.pendingOwnedMail[self:GetCharKey()]
    for id, queue in pairs(orders) do
        if not (pending and pending[id]) and self:GetBagItemCount(id) == 0 and count(id, true) == 0 then
            for index = #queue, 1, -1 do
                local row = queue[index]
                ReleaseMaterials(id, row.key, row.held)
            end
        end
    end
end

-- Run full arbitrage evaluation across current character (or all alts), conversions, and DE EV targets
function addon:EvaluateTasks()
    if not self.identityReady then return end
    self:InitDB()
    PruneEmptyOrders(self)
    wipe(self.activeTasks)
    CollectItemNames()

    local currentCharKey = self:GetCharKey()
    local seenRecipeKey = {}
    self.pendingBindItemIDs = {}
    local diagnostics = { considered = 0, missingPrice = 0, missingReagents = 0,
        cooldown = 0, threshold = 0, listed = 0, soulbound = 0, economic = 0, owned = 0,
        marketVisit = self.auctionVisit }
    self.taskDiagnostics = diagnostics

    local function EvaluateCharProfessions(charKey, charData)
        if not charData or not charData.professions then
            return
        end
        for profName, prof in pairs(charData.professions) do
            if prof.recipes then
                for outputItemID, recipe in pairs(prof.recipes) do
                    diagnostics.considered = diagnostics.considered + 1
                    local task, reason, missingItemID = Traced(EvaluateRecipe, profName, prof.curRank, prof.maxRank,
                        outputItemID, recipe, charKey)
                    if task then diagnostics.economic = diagnostics.economic + 1 end
                    if reason then diagnostics[reason] = (diagnostics[reason] or 0) + 1 end
                    if not task and charKey == currentCharKey then
                        task = Traced(EvaluateOwnedRecipe, profName, outputItemID, recipe, charKey)
                        if task then diagnostics.owned = diagnostics.owned + 1 end
                    elseif task and charKey == currentCharKey then
                        task.ownedPlan = Traced(EvaluateOwnedRecipe, profName, outputItemID, recipe, charKey)
                    end
                    if not task and reason == "missingPrice" and type(missingItemID) == "number"
                        and missingItemID > 0 then
                        local sample = diagnostics.missingPriceExample
                        local name = recipe.name or self:GetItemName(outputItemID)
                        if not sample or missingItemID < sample.itemID
                            or (missingItemID == sample.itemID and name < sample.recipe) then
                            diagnostics.missingPriceExample = { itemID = missingItemID, recipe = name }
                        end
                    end
                    if task then
                        local dedupKey = tostring(profName) .. ":" .. tostring(outputItemID)
                        local existingIdx = seenRecipeKey[dedupKey]
                        if not existingIdx then
                            tinsert(self.activeTasks, task)
                            seenRecipeKey[dedupKey] = #self.activeTasks
                        else
                            local prev = self.activeTasks[existingIdx]
                            if (not task.isAltTask and prev.isAltTask) or (task.priorityScore > prev.priorityScore) then
                                self.activeTasks[existingIdx] = task
                            end
                        end
                    end
                end
            end
        end
    end

    -- Always evaluate current character first
    EvaluateCharProfessions(currentCharKey, KwikCraftDB.chars[currentCharKey])

    -- Optionally evaluate all other characters on account when includeAlts is active
    if KwikCraftDB.includeAlts then
        for charKey, charData in pairs(KwikCraftDB.chars) do
            if charKey ~= currentCharKey then
                EvaluateCharProfessions(charKey, charData)
            end
        end
    end

    -- Static conversions and disenchant targets only surface when an eligible
    -- character has the profession (and the learned recipe, when its window is synced)
    local conversions = (self.CONFIG and self.CONFIG.CONVERSIONS) or {}
    for i = 1, #conversions do
        local conv = conversions[i]
        local owner = self:FindQualifiedChar(conv.requires, conv.outputItemID)
        if owner then
            local convTask = Traced(EvaluateConversion, conv)
            if convTask then
                self:AssignTaskOwner(convTask, owner)
                tinsert(self.activeTasks, convTask)
            end
        end
    end

    local deTargets = (self.CONFIG and self.CONFIG.DISENCHANT_TARGETS) or {}
    for i = 1, #deTargets do
        local de = deTargets[i]
        local owner = self:FindQualifiedChar(de.requires)
        if owner then
            local deTask = Traced(EvaluateDisenchantTarget, de)
            if deTask then
                self:AssignTaskOwner(deTask, owner)
                tinsert(self.activeTasks, deTask)
            end
        end
    end

    -- Snipes: the best few get a card; stock already bought always keeps one
    local snipes, _, snipesOutOfReach = self:FindSnipes()
    local flips, flipsOutOfReach = self:FindVendorFlips()
    self.snipesOutOfReach = snipesOutOfReach + flipsOutOfReach
    self.snipeGold = self:GetSpendableGold()
    local holdings = self:GetResaleHoldings()
    local maxSnipeCards = (self.CONFIG and self.CONFIG.SNIPE_MAX_CARDS) or 3
    local maxFlipCards = (self.CONFIG and self.CONFIG.VENDOR_FLIP_MAX_CARDS) or 2
    local hasCard = {}
    -- A vendor flip is a sure thing, so it takes the item over a snipe on the same item
    for i = 1, #flips do
        local itemID = flips[i].outputItemID
        if i <= maxFlipCards or holdings[itemID] then
            tinsert(self.activeTasks, flips[i])
            hasCard[itemID] = true
        end
    end
    local snipeCards = 0
    for i = 1, #snipes do
        local itemID = snipes[i].outputItemID
        if not hasCard[itemID] and (snipeCards < maxSnipeCards or holdings[itemID]) then
            tinsert(self.activeTasks, snipes[i])
            hasCard[itemID] = true
            snipeCards = snipeCards + 1
        end
    end
    for itemID, holding in pairs(holdings) do
        if not hasCard[itemID] then
            tinsert(self.activeTasks, HoldingTask(itemID, holding))
        end
    end

    -- Price every card on what its item actually sells for, and drop those deposits make a loss
    if self.ApplySaleOutcomes then
        local kept = {}
        for i = 1, #self.activeTasks do
            local task = self.activeTasks[i]
            self:ApplySaleOutcomes(task)
            if not self:IsLossAfterDeposits(task) then
                tinsert(kept, task)
            end
        end
        wipe(self.activeTasks)
        for i = 1, #kept do
            tinsert(self.activeTasks, kept[i])
        end
    end

    local signals = self:ProfitSignals()
    for _, task in ipairs(self.activeTasks) do
        if task.taskType == self.TASK_TYPES.PROFIT_CRAFT and not task.isAltTask then
            task.profitSignal = signals[task.receiptKey]
        end
    end
    self:RankTasks()

    for i = 1, #self.activeTasks do
        self.activeTasks[i].marketVisit = self.auctionVisit
        self:GetTaskBucket(self.activeTasks[i])
    end

    self:Debug(string.format("Evaluated tasks: %d actionable opportunities found.", #self.activeTasks))
    self:FireCallback("TASKS_UPDATED", self.activeTasks)
    return self.activeTasks
end

function addon:GetCraftEmptyText()
    if not self:GetMarketKind() then
        return self.auctionVisit and "Choose Faction AH or Blackwater for this visit."
            or "Open an auction house to see Craft cards."
    end
    local state = self:GetState()
    if state == self.STATES.SCANNING_BATCH or state == self.STATES.SCAN_NEXT_BATCH then
        return "Finish scanning the Target Pool.\nCraft cards update when the scan finishes."
    end

    local d = self.taskDiagnostics
    if not d or d.marketVisit ~= self.auctionVisit then
        return "Scan prices at this auction house.\nDirector keeps each market separate."
    end
    if d.considered == 0 then
        return "Open a profession window to sync its learned recipes."
    end

    local hiddenByGold, readyToSell = false, false
    local types = self.TASK_TYPES
    for _, task in ipairs(self.activeTasks) do
        local kind = task.taskType
        if kind == types.PROFIT_CRAFT or kind == types.SKILL_UP or kind == types.OWNED_CRAFT then
            if self:IsTaskOutOfReach(task) then
                hiddenByGold = true
            elseif task.bucket == self.BUCKETS.SELL then
                readyToSell = true
            end
        end
    end
    if hiddenByGold then
        return "Not enough gold for the available Craft plans.\nDirector keeps your gold reserve untouched."
    end
    if readyToSell then
        return "A crafted item is in the Sell tab.\nCheck Sell for its next step."
    end

    local example = d.missingPriceExample
    if example then
        local info = self:GetPriceInfo(example.itemID)
        if info and info.fresh and info.price > 0 then
            return "Prices changed.\nUse Tools > Refresh to rebuild Craft cards."
        end
        local itemName = self:GetItemName(example.itemID)
        if self:GetPriceFreshnessSummary() == 0 then
            return "Scan prices at this auction house.\nMissing a fresh price for " .. itemName .. "."
        end
        return "Missing a fresh price for " .. itemName .. ".\nNeeded to price " .. example.recipe
            .. ".\nUse Tools > Scan gaps or Scan Target Pool to retry."
    end
    if d.threshold == d.considered then
        return "No recipes met your profit or skill-up thresholds.\nSee Tools > Blockers for the current limits."
    end
    if d.listed == d.considered then
        return "Your active listings already cover the suggested batches."
    end
    if d.cooldown == d.considered then
        return "The synced recipes are on cooldown."
    end
    if (d.yieldUnknown or 0) + d.missingReagents == d.considered then
        return "Reopen the profession window to sync recipe materials and yields."
    end
    return "No Craft plans are available right now.\nSee Tools > Blockers for the recipe blockers."
end

function addon:PrintTaskDiagnostics()
    local d = self.taskDiagnostics
    if not d then
        self:Print("No evaluation yet. Open a profession window or scan the target pool.")
        return
    end
    self:Print(string.format("Recipes evaluated: %d; economic offers: %d; owned-material plans: %d.",
        d.considered, d.economic, d.owned))
    self:Print(string.format("First economic blocker: %d missing/stale price, %d missing reagents, %d cooldown, "
        .. "%d thresholds, %d already listed, %d soulbound.", d.missingPrice, d.missingReagents, d.cooldown,
        d.threshold, d.listed, d.soulbound or 0))
    self:Print(string.format("%d recipes have an unverified output yield; reopen the profession to sync.",
        d.yieldUnknown or 0))
    local cfg = self.CONFIG or {}
    self:Print("Repeatable consumables: " .. self:FormatGold(cfg.CONSUMABLE_BATCH_PROFIT)
        .. string.format(" per batch after estimated deposits. Strong recent sellers: %.0f%% ROI, up to %d crafts.",
            (cfg.STRONG_SELLER_MIN_ROI or 0) * 100, cfg.STRONG_SELLER_MAX_CRAFTS or 0))
    self:Print(string.format("Profit crafts: minimum %s per craft and %.0f%% ROI. "
        .. "Orange/yellow skill-ups require rank below cap and net at least %s per craft.",
        self:FormatGold(cfg.MIN_PROFIT_COPPER or 0), (cfg.MIN_ROI_PERCENT or 0) * 100,
        self:FormatGold(cfg.LEVELUP_MAX_LOSS or 0)))
    local visible = self:SelectDashboardTasks(self.activeBucket, self.CONFIG.MAX_TASK_CARDS)
    self:Print(string.format("Current tab shows %d of %d total tasks; tab, budget and card limits can hide others.",
        #visible, #(self.activeTasks or {})))
    self:Print("Only known, synced recipes are counted; owned plans may still appear despite an economic blocker.")
end

-- Partition tasks into SELL, BUY, and CRAFT lists (preserving priority order within each bucket)
-- With onlyPlanned, buys the purse plan cannot cover yet are left out as well.
function addon:GetBucketedTasks(tasks, onlyPlanned)
    local source = tasks or self.activeTasks or {}
    local buckets = { SELL = {}, BUY = {}, CRAFT = {} }
    for i = 1, #source do
        local task = source[i]
        local b = self:GetTaskBucket(task)
        if not self:IsTaskOutOfReach(task) and not (onlyPlanned and task.overBudget) then
            tinsert(buckets[b], task)
        end
    end
    return buckets
end

local function FreshAsk(info)
    return info and info.source == "scan" and info.fresh and type(info.price) == "number"
        and info.price > 0 and info.price
end

-- A stale ask cannot invalidate an independent vendor baseline.
local function ReplacementUnit(info, vendor)
    local scan = FreshAsk(info)
    if type(vendor) == "number" and vendor > 0 and (not scan or vendor < scan) then
        return vendor, true
    end
    return scan, false
end

-- The ordinary sort stops at the first blocker. Hover can collect every
-- missing price in one pass, without treating any unknown amount as zero.
function addon:GetCraftPrimaryMargin(task, gaps)
    if not task then return nil end
    if task.yieldVerified ~= true or type(task.avgMade) ~= "number" or task.avgMade <= 0 then
        if not gaps then return nil end
        gaps.yield = true
    end
    local output = self:GetPriceInfo(task.outputItemID)
    if not FreshAsk(output) then
        if not gaps then return nil end
        if type(task.outputItemID) == "number" and task.outputItemID > 0 then
            gaps.output = output and not output.fresh and "Stale" or "Missing"
        else
            gaps.recipe = true
        end
    end
    local oldest, cost, cash, usedVendor, thin = output and output.age or 0, 0, 0, false, false
    local reagents = task.ownedMaterials and task.shoppingList or task.replacementReagents
    if type(reagents) ~= "table" or #reagents == 0 then
        if gaps then gaps.recipe = true end
        return nil
    end
    for _, line in ipairs(reagents) do
        local quantity = task.ownedMaterials and line.requiredQty or line.count
        if type(line.itemID) ~= "number" or type(quantity) ~= "number" or quantity <= 0 then
            if gaps then gaps.recipe = true end
            return nil
        end
        local info = self:GetPriceInfo(line.itemID)
        local unit, vendor = ReplacementUnit(info, self:GetVendorPrice(line.itemID))
        if not unit then
            if not gaps then return nil end
            tinsert(gaps, { line = line, reason = info and not info.fresh and "Stale" or "Missing" })
        elseif not gaps or not next(gaps) then
            if vendor then
                usedVendor = true
            else
                oldest = math.max(oldest, info.age or 0)
                -- Browse quantity spans all tiers. It can disprove coverage, never prove it.
                if info.matchedBrowseBatch and type(info.quantity) == "number" and info.quantity > 0
                    and info.quantity < quantity then thin = true end
            end
            cost = cost + quantity * unit
            if task.ownedMaterials then
                local need = line.needQty or math.max(0, quantity - self:GetBagItemCount(line.itemID))
                cash = cash + (need + (line.vendorQty or 0)) * unit
            end
        end
    end
    if gaps and next(gaps) then return nil end
    local mult = self:GetMarketNetMultiplier()
    return math.floor(output.price * task.avgMade * mult + 0.5) - cost,
        oldest, cost, task.ownedMaterials and cash or nil, usedVendor, output.price, thin
end

-- Compare one craft with listing the very same bag inputs. The output side is
-- already rounded after cut; material resale uses asks, not replacement prices.
function addon:CompareCraftSales(task, proceeds, age, lots)
    if not proceeds or not age or not self:GetMarketKind() or task.marketVisit ~= self.auctionVisit
        or not task.ownerCharKey or task.ownerCharKey ~= self:GetCharKey() or task.isAltTask
        or task.restockHeld or task.preCrafts or task.yieldVerified ~= true or task.avgMade % 1 ~= 0
        or not task.outputItemID or KwikCraftDB.uncertainPurchase or task.isVerifying
        or (task.ownedBuyProxy and task.ownedBuyProxy.isVerifying)
        or self:HasPendingTransaction() then return end
    local bind = self:GetItemBindType(task.outputItemID)
    if bind ~= 0 and bind ~= 2 and bind ~= 3 then return end
    local quantities = {}
    local inputs = task.ownedMaterials and task.shoppingList or task.replacementReagents
    for _, line in ipairs(inputs or {}) do
        local id = line.itemID
        local n = task.ownedMaterials and line.requiredQty or line.count
        if not id or id == task.outputItemID or not n or n <= 0 or n % 1 ~= 0 or line.viaItemID then return end
        quantities[id] = (quantities[id] or 0) + n
    end
    if not next(quantities) then return end
    local net, mult = 0, self:GetMarketNetMultiplier()
    for id, n in pairs(quantities) do
        local info = self:GetPriceInfo(id)
        local ask = FreshAsk(info)
        local orders = Orders()
        if orders and orders[id] then return end -- alternatives require an uncommitted common pool
        local held = self:GetBagItemCount(id) or 0
        if not ask or held < n or self:GetItemBindType(id) ~= 0 then return end
        if lots then lots[id] = { ask = ask, held = held, need = n } end
        age = math.max(age, info.age)
        net = net + math.floor(ask * n * mult + 0.5)
    end
    return net, age
end

-- Compare each option with selling everything raw. Untouched items cancel;
-- round the leftover lots and the output lot only once.
local function BagOption(entry, shared)
    local task = entry.task
    local count = task.batchCrafts
    if not entry.ask or not count or count < 1 or count % 1 ~= 0
        or addon:IsLimitedRecipe(task.outputItemID, task) then return end
    if shared then
        local overlap = false
        for _, line in ipairs(task.ownedMaterials and task.shoppingList or task.replacementReagents or {}) do
            if shared[line.itemID] then overlap = true; break end
        end
        if not overlap then return end
    end
    local lots = {}
    local _, age = addon:CompareCraftSales(task, entry.margin + entry.cost, entry.age, lots)
    if not age then return end
    for _, lot in pairs(lots) do count = math.min(count, math.floor(lot.held / lot.need)) end
    local mult = addon:GetMarketNetMultiplier()
    local gain = math.floor(entry.ask * task.avgMade * count * mult + 0.5)
    for _, lot in pairs(lots) do
        local left = lot.held - count * lot.need
        gain = gain + math.floor(lot.ask * left * mult + 0.5) - math.floor(lot.ask * lot.held * mult + 0.5)
    end
    return { entry = entry, count = count, gain = gain, age = age }, lots
end

-- Compare only the open row with the full Craft list. Keep the existing order on ties.
function addon:CompareBagRecipes(ordered, index)
    local current, lots = BagOption(ordered[index])
    if not current then return end
    local other
    for _, entry in ipairs(ordered) do
        if entry.task.outputItemID ~= current.entry.task.outputItemID then
            local option = BagOption(entry, lots)
            if option and (not other or option.gain > other.gain) then other = option end
        end
    end
    if other then return { current = current, other = other, age = math.max(current.age, other.age) } end
end

-- Cash is a floor at the last scan, never a quote. Charge a bag unit once,
-- even when both cards count it toward their own standalone requirements.
local function PriceBasket(inputs, quantities, owner)
    local mail = KwikCraftDB.pendingOwnedMail and KwikCraftDB.pendingOwnedMail[owner]
    local basket = { cash = 0 }
    for id, quantity in pairs(quantities) do
        local item = inputs[id]
        local need = quantity - item.bags
        if need > 0 then
            if (mail and mail[id]) or BankQuantity(id) > 0 then return end
            if item.listed and item.listed < need then
                basket.short = { itemID = id, name = item.name, listed = item.listed, need = need }
                basket.cash = nil
                return basket
            end
            basket.cash = basket.cash + need * item.unit
            basket.vendor = basket.vendor or item.vendor
        end
    end
    return basket
end

local function CapitalBatch(task, owner, inputs)
    if task.ownerCharKey ~= owner or task.isAltTask or task.marketVisit ~= addon.auctionVisit
        or task.preCrafts or addon:IsLimitedRecipe(task.outputItemID, task) or task.restockHeld or not task.batchCrafts
        or task.batchCrafts < 1 or not task.shoppingList or #task.shoppingList == 0 then return end
    local margin, age = addon:GetCraftPrimaryMargin(task)
    if not margin then return end
    local qty = {}
    for _, step in ipairs(task.shoppingList) do
        local id, n = step.itemID, step.requiredQty
        local orders = Orders()
        if not id or not n or n <= 0 or step.viaItemID or (orders and orders[id]) then return end
        if not inputs[id] then
            local unit, vendor = MarketReagentPrice(id)
            if not unit then return end
            local info = not vendor and addon:GetPriceInfo(id)
            inputs[id] = { name = step.name or ("Item #" .. id), unit = unit, vendor = vendor,
                listed = info and info.matchedBrowseBatch and info.quantity, bags = addon:GetBagItemCount(id) }
        end
        qty[id] = (qty[id] or 0) + n
    end
    local batch = PriceBasket(inputs, qty, owner)
    if not batch then return end
    batch.task, batch.margin, batch.age, batch.qty = task, margin * task.batchCrafts, age, qty
    return batch
end

local function CombinedBasket(first, other, inputs, owner)
    local qty, conflicts, name, units = {}, 0
    for id, n in pairs(first.qty) do qty[id] = n end
    for id, n in pairs(other.qty) do
        local bags, used = inputs[id].bags, qty[id] or 0
        qty[id] = used + n
        local overlap = math.min(used, bags) + math.min(n, bags) - math.min(used + n, bags)
        if overlap > 0 then conflicts, name, units = conflicts + 1, inputs[id].name, overlap end
    end
    local both = PriceBasket(inputs, qty, owner)
    if both and both.cash then
        both.extra, both.conflicts = both.cash - first.cash - other.cash, conflicts
        if conflicts == 1 then both.shared, both.double = name, units end
    end
    return both
end

-- Reuse the painted purse and Craft order; don't re-plan, reserve or inspect on hover.
function addon:GetCraftCapital(task, ordered, purse)
    if not self.identityReady or not self:GetMarketKind() or not ordered or not purse
        or self:GetState() ~= self.STATES.TASKS_READY or not GetMoney or not GetMoney()
        or self:GetSpendableGold() ~= purse.gold
        or KwikCraftDB.uncertainPurchase or self:HasPendingTransaction() then return end
    local owner, inputs = self:GetCharKey(), {}
    local first = CapitalBatch(task, owner, inputs)
    if not first then return end
    local result = { first = first, free = purse.free, age = first.age }
    if first.short then return result end
    for _, entry in ipairs(ordered) do
        local candidate = entry.task
        if candidate ~= task and candidate.outputItemID ~= task.outputItemID and (entry.margin or 0) > 0
            and (not candidate.batchNetProfit or candidate.batchNetProfit > 0) then
            for _, line in ipairs(candidate.shoppingList or {}) do
                if first.qty[line.itemID] then
                    local other = CapitalBatch(candidate, owner, inputs)
                    if other and other.margin > 0 and not other.short then
                        result.other, result.age = other, math.max(first.age, other.age)
                        result.both = CombinedBasket(first, other, inputs, owner)
                        return result
                    end
                    break
                end
            end
        end
    end
    return result
end

-- Choose up to maxCards tasks for the dashboard.
-- A single-bucket filter returns the top cards from that bucket.
-- "ALL" reserves up to BUCKET_QUOTA slots for each non-empty bucket so no category starves
-- the others, fills any remaining slots by priority, and groups the result SELL -> BUY -> CRAFT.
-- "ALL" shows only the buys the purse plan covers together; the Buy tab lists every buy the
-- character could pay for on its own, marking the ones that wait on the cards above them.
function addon:SelectDashboardTasks(bucketFilter, maxCards, includeOverflow)
    local cfg = self.CONFIG or {}
    local limit = maxCards or cfg.MAX_TASK_CARDS or 6
    local filter = bucketFilter or self.activeBucket or "ALL"
    local purse = self:PlanPurse()
    local buckets = self:GetBucketedTasks()
    if filter ~= "ALL" and buckets[filter] then
        local out, ordered = {}, nil
        local list = buckets[filter]
        if includeOverflow then limit = #list end
        if filter == "CRAFT" then
            -- Keep the sortable measurements for this paint only, aligned with scroll positions.
            ordered = {}
            for i, task in ipairs(list) do
                local margin, age, cost, _, vendor, ask, thin = self:GetCraftPrimaryMargin(task)
                ordered[i] = { task = task, index = i, margin = margin, age = age, cost = cost,
                    vendor = vendor, ask = ask, thin = thin }
            end
            table.sort(ordered, function(a, b)
                if a.margin == nil and b.margin ~= nil then return false end
                if a.margin ~= nil and b.margin == nil then return true end
                if a.margin ~= b.margin then return a.margin > b.margin end
                return a.index < b.index
            end)
        end
        for i = 1, math.min(#list, limit) do
            tinsert(out, ordered and ordered[i].task or list[i])
        end
        return out, buckets, ordered, purse
    end

    local planned = self:GetBucketedTasks(nil, true)
    local quota = cfg.BUCKET_QUOTA or 2
    local picked = {}
    local count = 0
    for _, bKey in ipairs(self.BUCKET_ORDER) do
        local list = planned[bKey]
        for i = 1, math.min(#list, quota) do
            if count < limit then
                picked[list[i]] = true
                count = count + 1
            end
        end
    end
    if count < limit then
        local all = self.activeTasks or {}
        for i = 1, #all do
            local task = all[i]
            if not picked[task] and not self:IsTaskOutOfReach(task) and not task.overBudget then
                picked[task] = true
                count = count + 1
                if count >= limit then
                    break
                end
            end
        end
    end

    local ordered = {}
    for _, bKey in ipairs(self.BUCKET_ORDER) do
        local list = planned[bKey]
        for i = 1, #list do
            if picked[list[i]] then
                tinsert(ordered, list[i])
            end
        end
    end
    if includeOverflow then
        for _, key in ipairs(self.BUCKET_ORDER) do
            for _, task in ipairs(planned[key]) do
                if not picked[task] then tinsert(ordered, task) end
            end
        end
    end
    return ordered, buckets, nil, purse
end

addon:RegisterEvent("SPELL_DATA_LOAD_RESULT", function(self, _, spellID)
    if self.pendingRecipeNameRequests and type(spellID) == "number" then
        self.pendingRecipeNameRequests[spellID] = nil
    end
end)

addon:RegisterEvent("GET_ITEM_INFO_RECEIVED", function(self, _, itemID, success)
    if not success or not self.pendingBindItemIDs or not self.pendingBindItemIDs[itemID] then
        return
    end
    self.pendingBindItemIDs[itemID] = nil
    if self:IsSoulboundItem(itemID) then
        if self.scanQueue then
            wipe(self.scanQueue)
        end
        if self.EvaluateTasks and not (self.HasPendingTransaction and self:HasPendingTransaction()) then
            self:EvaluateTasks()
        end
    end
end)

-- Gold changed: buy cards follow what the character can now pay for. Spending only hides or
-- shrinks the cards already listed, and a gain shows them again; snipes left out at evaluation
-- need a fresh one to come back.
addon:RegisterEvent("PLAYER_MONEY", function(self)
    local tasks = self.activeTasks
    if not tasks or #tasks == 0 and (self.snipesOutOfReach or 0) == 0 then
        return
    end
    local gold = self:GetSpendableGold()
    local pending = self.HasPendingTransaction and self:HasPendingTransaction()
    if gold and self.snipeGold and gold > self.snipeGold and (self.snipesOutOfReach or 0) > 0 and not pending then
        self:EvaluateTasks()
        return
    end
    for i = 1, #tasks do
        self:UpdateTaskReach(tasks[i])
    end
    self:RankTasks()
    self:FireCallback("TASKS_UPDATED", tasks)
end)

-- Tag a task with the character who will perform it (alts get the mail-reagents flow)
function addon:AssignTaskOwner(task, charKey)
    local currentCharKey = self:GetCharKey()
    local owner = charKey or currentCharKey
    task.ownerCharKey = owner
    task.ownerName = self:ShortCharName(owner)
    task.isAltTask = (owner ~= currentCharKey)
    return task
end

-- Compare recipe data before combining same-name observations from different characters.
local function SameRecipeData(a, aOutput, b, bOutput, requireExactYield)
    if aOutput ~= bOutput or a.avgMade ~= b.avgMade
        or (requireExactYield and a.yieldVerified ~= b.yieldVerified)
        or (a.recipeID and b.recipeID and a.recipeID ~= b.recipeID) then return false end
    if type(a.reagents) ~= "table" or type(b.reagents) ~= "table" then return false end
    local counts = {}
    for _, r in ipairs(a.reagents) do
        if not r.itemID or type(r.count) ~= "number" then return false end
        counts[r.itemID] = (counts[r.itemID] or 0) + r.count
    end
    for _, r in ipairs(b.reagents) do
        if not r.itemID or type(r.count) ~= "number" or not counts[r.itemID] then return false end
        counts[r.itemID] = counts[r.itemID] - r.count
    end
    for _, count in pairs(counts) do if count ~= 0 then return false end end
    return true
end

-- Find full recipe data (reagents, output, yield) for a trainer offer from any character that knows it
local function FindKnownRecipeByName(profName, offer)
    if not KwikCraftDB or not KwikCraftDB.chars then
        return nil, nil
    end
    local matched, matchedOutput
    for _, charData in pairs(KwikCraftDB.chars) do
        local prof = charData.professions and charData.professions[profName]
        if prof and prof.recipes then
            for outputItemID, recipe in pairs(prof.recipes) do
                local sameOutput = not offer.outputItemID or offer.outputItemID == outputItemID
                local sameSpell = (not offer.spellID or not recipe.recipeID or offer.spellID == recipe.recipeID)
                    and (not offer.requireExactID or (recipe.recipeID and recipe.recipeID == offer.spellID))
                if recipe.name == offer.name and sameOutput and sameSpell then
                    if matched and not SameRecipeData(matched, matchedOutput, recipe, outputItemID,
                        offer.requireExactID) then
                        return nil, nil
                    end
                    matched, matchedOutput = recipe, outputItemID
                end
            end
        end
    end
    return matched, matchedOutput
end

-- Resolve an offer's output and reagents; only a compatible known recipe supplies recorded yield.
local function ResolveOfferRecipe(profName, offer)
    local reagents = offer.reagents
    local outputItemID = offer.outputItemID
    local avgMade
    local known, knownOutputID = FindKnownRecipeByName(profName, offer)
    if known then
        reagents = known.reagents
        if type(knownOutputID) == "number" and knownOutputID > 0 then
            if not offer.requireExactID or known.yieldVerified == true then avgMade = known.avgMade end
            outputItemID = outputItemID or knownOutputID
        end
    end
    if not outputItemID and addon.ResolveItemIDByName then
        outputItemID = addon:ResolveItemIDByName(offer.name)
    end
    return reagents, outputItemID, avgMade, (known ~= nil)
end

-- Price an offer; returns nil netProfit when any reagent or the output is unpriced
local function PriceOffer(reagents, outputItemID, avgMade)
    if not reagents or #reagents == 0 or not outputItemID
        or type(avgMade) ~= "number" or avgMade <= 0 then
        return nil, nil
    end
    local totalCost = 0
    for i = 1, #reagents do
        local r = reagents[i]
        if not r.itemID or type(r.count) ~= "number" or r.count <= 0 then
            return nil, nil
        end
        local vendorPrice = addon:GetVendorPrice(r.itemID)
        local ahPrice = addon:GetCachedMinPrice(r.itemID)
        local unitPrice = vendorPrice
        if ahPrice and ahPrice > 0 and (not unitPrice or ahPrice < unitPrice) then
            unitPrice = ahPrice
        end
        if not unitPrice then
            return nil, nil
        end
        totalCost = totalCost + unitPrice * r.count
    end
    local outPrice = addon:GetCachedMinPrice(outputItemID)
    if not outPrice or outPrice <= 0 then
        return nil, totalCost
    end
    local netOut = math.floor(outPrice * avgMade * addon:GetMarketNetMultiplier() + 0.5)
    return netOut - totalCost, totalCost
end

-- Recipes recorded at trainers that a character qualifies for but has not learned yet
function addon:GetSuggestedRecipes(charKey)
    self:InitDB()
    charKey = charKey or self:GetCharKey()
    local charData = KwikCraftDB.chars[charKey]
    local suggestions = {}
    if not charData then
        return suggestions
    end
    local window = (self.CONFIG and self.CONFIG.SUGGEST_SKILLUP_WINDOW) or 25

    for profName, offers in pairs(KwikCraftDB.trainerRecipes or {}) do
        local rank = self:GetProfessionRank(charKey, profName)
        if rank then
            local prof = charData.professions and charData.professions[profName]
            local knownNames = {}
            if prof and prof.recipes then
                for _, recipe in pairs(prof.recipes) do
                    if recipe.name then
                        knownNames[recipe.name] = true
                    end
                end
            end
            local maxRank = (prof and prof.maxRank) or (charData.skills and charData.skills[profName]
                and charData.skills[profName].maxRank) or 0

            for _, offer in pairs(offers) do
                local reqRank = offer.reqRank or 1
                local isKnown = knownNames[offer.name] or (offer.knownBy and offer.knownBy[charKey])
                    or (offer.spellID and prof and prof.learnedRecipeIDs and prof.learnedRecipeIDs[offer.spellID])
                if not isKnown and reqRank <= rank then
                    local reagents, outputItemID, avgMade, fromAlt = ResolveOfferRecipe(profName, offer)
                    local previousTrace = self.priceTrace
                    local trace = { oldestAge = 0, usesEstimate = false }
                    self.priceTrace = trace
                    local netProfit, reagentCost = PriceOffer(reagents, outputItemID, avgMade)
                    self.priceTrace = previousTrace
                    local fee = offer.fee or 0
                    local paybackCrafts = nil
                    if netProfit and netProfit > 0 then
                        paybackCrafts = math.ceil(fee / netProfit)
                    end
                    tinsert(suggestions, {
                        profName = profName,
                        name = offer.name,
                        spellID = offer.spellID,
                        reqRank = reqRank,
                        rank = rank,
                        fee = fee,
                        trainer = offer.trainer,
                        trainerAvailability = offer.availabilityBy and offer.availabilityBy[charKey],
                        acquisitionSource = type(offer.trainer) == "string" and offer.trainer ~= ""
                            and type(offer.observedAt) == "number" and offer.observedAt > 0 and "TRAIN" or "UNKNOWN",
                        outputItemID = outputItemID,
                        reagents = reagents,
                        netProfit = netProfit,
                        reagentCost = reagentCost,
                        paybackCrafts = paybackCrafts,
                        dataFromAlt = fromAlt,
                        priceAge = netProfit and trace.oldestAge or nil,
                        usesEstimate = trace.usesEstimate,
                        likelySkillUp = (rank < maxRank) and ((rank - reqRank) < window),
                    })
                end
            end
        end
    end

    -- Catalog-only recipes are reference candidates; player eligibility beyond skill is unverified.
    local seen = {}
    for _, row in ipairs(suggestions) do if row.spellID then seen[row.spellID] = row end end
    local build = GetBuildInfo and { pcall(GetBuildInfo) } or {}
    local catalog = build[1] and build[2] == "1.60.1" and build[5] == 16001 and self.recipeSourceCatalog or {}
    local locale = GetLocale and GetLocale()
    if locale and locale ~= "enUS" and locale ~= "enGB" then catalog = {} end
    local requests = 0
    self.pendingRecipeNameRequests = self.pendingRecipeNameRequests or {}
    self.suggestionNamesPending = 0
    for profName, records in pairs(catalog) do
        local rank = self:GetProfessionRank(charKey, profName)
        local prof = charData.professions and charData.professions[profName]
        local knownIDs, knownNames, legacyNames = {}, {}, false
        for id in pairs(prof and prof.learnedRecipeIDs or {}) do knownIDs[id] = true end
        for _, recipe in pairs(prof and prof.recipes or {}) do
            if recipe.recipeID then knownIDs[recipe.recipeID] = true end
            if recipe.name then knownNames[recipe.name] = true end
            if recipe.name and not recipe.recipeID then legacyNames = true end
        end
        for _, offer in pairs(KwikCraftDB.trainerRecipes[profName] or {}) do
            if offer.knownBy and offer.knownBy[charKey] then
                if offer.spellID then knownIDs[offer.spellID] = true end
                if offer.name then knownNames[offer.name] = true end
                if offer.name and not offer.spellID then legacyNames = true end
            end
        end
        if rank then
            for _, record in ipairs(records) do
                if record.spell and not record.rank and record.skill and record.skill <= rank
                    and not knownIDs[record.spell] then
                    local row = seen[record.spell]
                    local info
                    if not row and C_Spell and C_Spell.GetSpellInfo then
                        local ok, value = pcall(C_Spell.GetSpellInfo, record.spell)
                        if ok and type(value) == "table" then info = value end
                    end
                    local pendingLegacyName = not row and legacyNames and not (info and info.name)
                    if pendingLegacyName then
                        self.suggestionNamesPending = self.suggestionNamesPending + 1
                        local now = (GetServerTime and GetServerTime()) or time()
                        local lastRequest = self.pendingRecipeNameRequests[record.spell]
                        if requests < 20 and (not lastRequest or now - lastRequest >= 30)
                            and C_Spell and C_Spell.RequestLoadSpellData then
                            local ok = pcall(C_Spell.RequestLoadSpellData, record.spell)
                            if ok then
                                self.pendingRecipeNameRequests[record.spell] = now
                                requests = requests + 1
                            end
                        end
                    end
                    if not row and not pendingLegacyName and not (info and knownNames[info.name]) then
                        row = { profName = profName, name = (info and info.name) or ("Spell #" .. record.spell),
                            spellID = record.spell, reqRank = record.skill, rank = rank,
                            namePending = not (info and info.name),
                            outputItemID = record.creates, fee = nil, catalogOnly = true,
                            likelySkillUp = false, acquisitionSource = "UNKNOWN" }
                        if info and info.name then
                            local input, output, made, known = ResolveOfferRecipe(profName,
                                { name = info.name, spellID = record.spell,
                                    outputItemID = record.creates, requireExactID = true })
                            local previousTrace = self.priceTrace
                            local trace = { oldestAge = 0, usesEstimate = false }
                            self.priceTrace = trace
                            local margin, cost = PriceOffer(input, output, made)
                            self.priceTrace = previousTrace
                            row.reagents, row.netProfit, row.reagentCost, row.dataFromAlt = input, margin, cost, known
                            row.priceAge, row.usesEstimate = margin and trace.oldestAge or nil, trace.usesEstimate
                        end
                        tinsert(suggestions, row)
                        seen[record.spell] = row
                    end
                    if row then row.catalogSources, row.teachingItemID = record.source, record.teach end
                end
            end
        end
    end

    -- Priced estimates first, descending; ties and unknowns use the skill-up heuristic.
    table.sort(suggestions, function(a, b)
        local aP = a.netProfit ~= nil
        local bP = b.netProfit ~= nil
        if aP ~= bP then
            return aP
        end
        if aP and a.netProfit ~= b.netProfit then
            return a.netProfit > b.netProfit
        end
        if a.likelySkillUp ~= b.likelySkillUp then
            return a.likelySkillUp
        end
        if a.reqRank ~= b.reqRank then
            return a.reqRank > b.reqRank
        end
        if a.name ~= b.name then return a.name < b.name end
        return a.profName < b.profName
    end)
    return suggestions
end

-- Item IDs needed to price eligible suggestions (fed into the AH target pool)
function addon:GetSuggestionItemIDs()
    local ids = {}
    local teaching = {}
    local keys = self:GetCandidateCharKeys()
    for i = 1, #keys do
        local list = self:GetSuggestedRecipes(keys[i])
        for j = 1, #list do
            local s = list[j]
            if s.teachingItemID then
                tinsert(ids, s.teachingItemID)
                teaching[s.teachingItemID] = true
            end
            if s.outputItemID then
                tinsert(ids, s.outputItemID)
            end
            if s.reagents then
                for k = 1, #s.reagents do
                    if s.reagents[k].itemID then
                        tinsert(ids, s.reagents[k].itemID)
                    end
                end
            end
        end
    end
    return ids, teaching
end

-- A scan of the crafted output is not evidence of a recipe listing.
function addon:GetTeachingListing(row)
    local info = row.teachingItemID and self:GetPriceInfo(row.teachingItemID)
    if info and info.source == "scan" and info.matchedBrowseBatch and info.fresh
        and info.price > 0 and info.quantity > 0 then return info end
end

function addon:PrintSuggestedRecipes(page)
    self:InitDB()
    if not next(KwikCraftDB.trainerRecipes) and not self.recipeSourceCatalog then
        self:Print("No trainer data yet. Open a profession trainer once to record its recipe list.")
        return 0
    end
    local list = self:GetSuggestedRecipes()
    if #list == 0 then
        if (self.suggestionNamesPending or 0) > 0 then
            self:Print("Recipe names are unavailable or loading; open each profession to sync and retry Learn.")
        else
            self:Print("No recipe candidates at your recorded profession ranks. Open a profession window to sync.")
        end
        return 0
    end
    local maxLines = (self.CONFIG and self.CONFIG.SUGGEST_MAX_LINES) or 10
    local pages = math.ceil(#list / maxLines)
    page = math.max(1, math.min(pages, math.floor(tonumber(page) or 1)))
    local first = (page - 1) * maxLines + 1
    local last = math.min(#list, first + maxLines - 1)
    local hasCatalog = false
    for i = 1, #list do
        if list[i].catalogOnly or list[i].catalogSources then hasCatalog = true; break end
    end
    self:Print(string.format("=== Suggested Recipes (%d candidates, showing %d) ===", #list, last - first + 1))
    if pages > 1 then self:Print(string.format("Page %d/%d; use /kcraft suggest <page> for more.", page, pages)) end
    self:Print("Ranked by estimated margin per craft; unknown values use skill-up/rank order.")
    self:Print("Train = observed at a trainer; current eligibility unknown, availability unverified.")
    if hasCatalog then
        self:Print("Catalog: What’s Training? reference; learned status, source and eligibility are not live verified.")
    end
    if (self.suggestionNamesPending or 0) > 0 then
        self:Print("Some candidates are withheld while names are unavailable or loading; retry Learn later.")
    end
    for i = first, last do
        local s = list[i]
        if s.namePending and C_Spell and C_Spell.RequestLoadSpellData then
            pcall(C_Spell.RequestLoadSpellData, s.spellID)
        end
        local value
        if s.netProfit then
            local sign = (s.netProfit >= 0) and "+" or ""
            value = string.format("estimated %s%s per craft", sign, self:FormatGold(s.netProfit))
            if s.paybackCrafts then
                value = value .. string.format(", estimated fee back in %d crafts if sold", s.paybackCrafts)
            end
            local prices = s.usesEstimate and "Auctionator estimate (age unknown) and/or scan"
                or ("scan up to " .. self:FormatAge(s.priceAge) .. " old")
            local match = s.catalogOnly and "spell ID" or "name"
            local yieldNote = s.catalogOnly and "reported fixed yield" or "recorded yield (may default to 1)"
            value = value .. " [known recipe matched by " .. match .. ", " .. yieldNote .. "; "
                .. "AH asking prices/vendor inputs; " .. prices .. "; auction cut included, deposits excluded]"
        else
            value = "|cff999999unknown (recipe/yield or fresh prices missing)|r"
        end
        local tags = s.likelySkillUp and " |cffc9a96e(likely skill-up)|r" or ""
        local source = s.acquisitionSource == "TRAIN" and "[Train: observed]" or "[Source: unknown]"
        if s.trainerAvailability and type(s.trainerAvailability.observedAt) == "number" then
            local now = (GetServerTime and GetServerTime()) or time()
            source = source .. " [last trainer status: " .. tostring(s.trainerAvailability.status or "unknown")
                .. ", " .. self:FormatAge(math.max(0, now - s.trainerAvailability.observedAt)) .. " ago]"
        end
        if s.catalogSources and #s.catalogSources > 0 then
            source = source .. " [What’s Training: " .. table.concat(s.catalogSources, ", ") .. "]"
        end
        if s.teachingItemID then
            source = source .. " [Recipe item #" .. tostring(s.teachingItemID) .. "]"
            local info = self:GetTeachingListing(s)
            if info then
                source = source .. " [AH: observed " .. self:FormatAge(info.age) .. " ago, "
                    .. self:FormatGold(info.price) .. "; batch overlap, request unverified]"
            else
                source = source .. " [AH: unknown]"
            end
        elseif s.catalogOnly then
            source = source .. " [AH: unknown]"
        end
        local trainer = s.acquisitionSource == "TRAIN" and s.trainer or "trainer unknown"
        local fee = s.fee and self:FormatGold(s.fee) or "unknown"
        self:Print(string.format("%d. [%s %d] %s %s - one-time fee %s - %s%s (%s)",
            i, s.profName, s.reqRank, source, s.name, fee, value, tags, trainer))
    end
    for i = first, last do
        if list[i].namePending then
            self:Print("Some recipe names are loading; run Learn again to refresh them.")
            break
        end
    end
    return #list
end
