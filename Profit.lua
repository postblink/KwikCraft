local _, addon = ...

-- Separate from the old pooled cash ledger. An invoice is a sale, not a wallet event.
-- Forever exposes no auction ID on mail. A match is an inference, never an action token.
local DAY = 86400
local function Now()
    return (GetServerTime and GetServerTime()) or time()
end

local function Whole(n, min)
    return type(n) == "number" and n >= min and n < math.huge and n == math.floor(n)
end

local function Book()
    local key = addon.identityReady and addon:GetCharKey()
    local char = key and KwikCraftDB and KwikCraftDB.chars and KwikCraftDB.chars[key]
    if not char then return end
    char.profit = char.profit or { version = 1, stock = {}, posts = {}, rows = {} }
    local book = char.profit
    if type(book) ~= "table" or book.version ~= 1 then return end
    local now = Now()
    if not book.pruned or now - book.pruned >= DAY then
        for auction, post in pairs(book.posts) do
            if now - post.time > 33 * DAY then book.posts[auction] = nil end
        end
        for id, lot in pairs(book.returns or {}) do
            if now - lot.time > 33 * DAY then book.returns[id] = nil end
        end
        for id, lot in pairs(book.stock) do
            if now - lot.time > 33 * DAY or (lot.waiting and now - lot.time > DAY) then book.stock[id] = nil end
        end
        book.pruned = now
    end
    return book
end

-- Move a share of a lot in integer copper. Leave all rounding residue in the remainder.
local function Split(lot, qty)
    local part = { qty = qty, source = lot.source, manual = lot.manual, recipe = lot.recipe, external = lot.external }
    for _, field in ipairs({ "cost", "partial", "priced", "estimate", "raw", "planSale", "planNet", "planSell" }) do
        local total = lot[field]
        if total then
            part[field] = qty == lot.qty and total or math.floor(total / lot.qty * qty)
            lot[field] = total - part[field]
        end
    end
    lot.qty = lot.qty - qty
    return part
end

-- What the card promised when the player acted on it: sale after the cut, net, and expected
-- sales in thousandths of a unit. It follows the stock like a cost, so rescans can't rewrite it.
local function AddPlan(lot, plan, n)
    for _, field in ipairs({ "planSale", "planNet", "planSell" }) do
        lot[field] = lot[field] and plan and plan[field] and lot[field] + plan[field] * n or nil
    end
end

-- Only recommendations are scored. A materials check makes no profit claim.
local function CraftPlan(task, casts)
    if task.taskType ~= addon.TASK_TYPES.PROFIT_CRAFT or task.ownedMaterials
        or type(task.netOutputValue) ~= "number" or type(task.netProfit) ~= "number" then return end
    -- The evaluator revises the whole batch after pickup, not its scan-time unit estimate.
    local total = task.batchCrafts == casts and task.batchNetProfit or task.netProfit * casts
    return { qty = casts, planSale = math.floor(task.netOutputValue * casts + 0.5),
        planNet = math.floor(total + 0.5),
        planSell = task.sellThrough and math.floor(task.sellThrough * 1000 + 0.5) * task.avgMade * casts }
end

local function Recipe(task)
    return task.receiptKey or (task.recipeID and tostring(task.recipeID))
end

-- Use an independent cost book, never the evaluator's planned prices or its delivery guards.
-- A material balance includes unpriced units and incoming purchases. Each paid
-- portion belongs to one card and venue, or is unrestricted (vendor / declared).
local function Materials(lot, count)
    if lot and lot.parts then return lot end
    local pool = { source = "inputs", qty = count, parts = {}, time = Now() }
    if lot and lot.cost and (lot.source == "material" or lot.source == "declared") then
        pool.parts[1] = lot
        pool.qty, pool.waiting, pool.time = lot.qty, lot.waiting, lot.time
    end
    return pool
end

local function Balance(pool)
    local units, cost = 0, 0
    for _, part in ipairs(pool.parts) do
        units, cost = units + part.qty, cost + part.cost
    end
    return units, cost
end

-- Known copper survives mixing; only a completely priced pool has `cost`.
-- Partial copper is a conserved allocation, not a price for an arbitrary unit.
-- Splitting it can never promote either side into realized profit.
local function Basis(lot)
    if lot.parts then return Balance(lot) end
    return lot.cost and lot.qty or lot.priced or 0, lot.cost or lot.partial or 0
end

local function Flatten(pool)
    if not pool.parts then return pool end
    local units, amount = Balance(pool)
    local lot = { qty = pool.qty, source = "material", time = pool.time, external = pool.external }
    for _, p in ipairs(pool.parts) do lot.manual = lot.manual or p.manual end
    if units == pool.qty then lot.cost = amount else lot.priced, lot.partial = units, amount end
    if #pool.parts == 1 and lot.cost then
        lot.recipe, lot.market = pool.parts[1].recipe, pool.parts[1].market
        if lot.manual then lot.source = "declared" end
    end
    return lot
end

local function Combine(previous, count, addition)
    addition.time = Now()
    if count == 0 then return addition end
    local a = previous and previous.qty == count and Flatten(previous) or { qty = count }
    local same = a.source == addition.source and a.recipe == addition.recipe and a.market == addition.market
    local lot = { qty = count + addition.qty, source = same and a.source or "mixed", time = Now(),
        recipe = same and a.recipe or nil, market = same and a.market or nil,
        manual = a.manual or addition.manual, external = a.external or addition.external }
    if a.cost and addition.cost then
        lot.cost = a.cost + addition.cost
    else
        local units, paid = Basis(a)
        local plus, value = Basis(addition)
        lot.priced, lot.partial = units + plus, paid + value
    end
    for _, field in ipairs({ "estimate", "raw", "planSale", "planNet", "planSell" }) do
        if same and a[field] and addition[field] then lot[field] = a[field] + addition[field] end
    end
    return lot
end

local function Loose(lot, count)
    if lot.parts or lot.source == "declared" or lot.source == "material" and lot.cost then
        local pool = Materials(lot, lot.qty)
        pool.qty = count
        return pool
    end
    return Combine(lot, lot.qty, { qty = count - lot.qty })
end
local function AddInput(pool, qty, cost, recipe, market, manual, incoming, external)
    for _, part in ipairs(pool.parts) do
        if part.recipe == recipe and part.market == market and part.manual == manual
            and part.incoming == incoming and part.external == external then
            part.qty, part.cost = part.qty + qty, part.cost + cost
            return
        end
    end
    tinsert(pool.parts, { qty = qty, cost = cost, recipe = recipe, market = market,
        manual = manual, incoming = incoming, external = external })
end

local function Arrived(lot)
    lot.waiting, lot.delivered = nil, nil
    if lot.parts then
        for i = #lot.parts, 1, -1 do
            local part = lot.parts[i]
            if part.incoming then
                table.remove(lot.parts, i)
                AddInput(lot, part.qty, part.cost, part.recipe, part.market, part.manual, nil, part.external)
            end
        end
    end
end

-- Spend this recipe's receipt first, then unrestricted stock. Never borrow
-- another card's basis. Drop the balance if the remaining units don't fit.
local function SpendInput(pool, recipe, market, n)
    local cost, manual, outside = 0, nil, nil
    for pass = 1, 2 do
        for i = #pool.parts, 1, -1 do
            local p = pool.parts[i]
            if n > 0 and not p.incoming and ((pass == 1 and p.recipe == recipe and recipe and p.market == market)
                or (pass == 2 and not p.recipe)) then
                local share = Split(p, math.min(n, p.qty))
                outside = outside or share.external
                cost, manual, n = cost + share.cost, manual or share.manual, n - share.qty
                if p.qty == 0 then table.remove(pool.parts, i) end
            end
        end
    end
    return cost, manual, n, outside
end

function addon:TrackPaidStock(task, id, qty, cost, before)
    local book = Book()
    if not book or not Whole(id, 1) or not Whole(qty, 1) or not Whole(cost, 1) then return end
    self:TraceTrade("BUY", { id = id, qty = qty, amount = cost, cost = cost }, task.external)
    local parent = task.ownedParent or task
    local source, recipe
    if task.external then
        source = "material"
    elseif task.taskType == self.TASK_TYPES.RESALE and not task.isVendorFlip then
        source = "resale"
    elseif parent.shoppingList and not parent.isAltTask and Recipe(parent) then
        source, recipe = "material", Recipe(parent)
    end
    local lot, market = book.stock[id], self:GetMarketKind()
    if not market or not Whole(before, 0) then return end
    if not source then return end
    if lot and not lot.waiting and lot.qty < before then lot = Loose(lot, before) end
    if source == "material" and (not lot or lot.parts or lot.source == "declared"
        or (lot.source == "material" and lot.cost)) then
        local pool = Materials(lot, before)
        if pool.qty < before or (not pool.waiting and pool.qty ~= before) then pool = Materials(nil, before) end
        pool.external = pool.external or task.external
        -- Keep the already-delivered balance spendable while a second card
        -- is in transit. Don't guess which parcel arrived on partial pickup.
        if not pool.waiting then pool.delivered = before end
        AddInput(pool, qty, cost, recipe, market, nil, true, task.external)
        pool.qty, pool.time, pool.waiting = pool.qty + qty, Now(), true
        book.stock[id] = pool
        return
    end
    local incoming = { qty = qty, cost = cost, source = source, recipe = recipe, market = market,
        external = task.external, planSale = 0, planNet = 0, planSell = 0 }
    local sale = task.outputUnitPrice and math.floor(task.outputUnitPrice * self:GetMarketNetMultiplier() + 0.5)
    AddPlan(incoming, sale and { planSale = sale * qty, planNet = (sale - (task.depositLoss or 0)) * qty - cost,
        planSell = task.sellThrough and math.floor(task.sellThrough * 1000 + 0.5) * qty }, 1)
    local count = lot and lot.waiting and math.max(lot.qty, before) or before
    local combined = Combine(lot, count, incoming)
    combined.waiting, combined.delivered = true, before
    book.stock[id] = combined
end

-- Observe a simple vendor visit, never a purchase click. Config identifies
-- reagents only; require the merchant's actual pack quote and exact cash delta.
local merchant
addon:RegisterEvent("MERCHANT_SHOW", function(self)
    merchant = nil
    if not (GetMerchantNumItems and GetMerchantItemID and C_MerchantFrame and C_MerchantFrame.GetItemInfo
        and GetMoney) then return end
    local book, cash = Book(), GetMoney()
    if not book or not Whole(cash, 0) then return end
    local items = {}
    for i = 1, GetMerchantNumItems() do
        local id = GetMerchantItemID(i)
        if self:GetVendorPrice(id) then
            local info = C_MerchantFrame.GetItemInfo(i)
            if items[id] or not info or info.hasExtendedCost ~= false or not Whole(info.price, 1)
                or not Whole(info.stackCount, 1) then return end
            items[id] = { before = self:GetBagItemCount(id), price = info.price, pack = info.stackCount }
        end
    end
    if next(items) then merchant = { book = book, cash = cash, items = items } end
end)

addon:RegisterEvent("MERCHANT_CLOSED", function(self)
    local visit = merchant
    merchant = nil
    if not visit or visit.book ~= Book() or self:HasPendingTransaction() then return end
    local cash, total = GetMoney(), 0
    if not Whole(cash, 0) or cash >= visit.cash then return end
    for id, row in pairs(visit.items) do
        local count = self:GetBagItemCount(id)
        row.qty = count - row.before
        if row.qty < 0 or row.qty % row.pack ~= 0 then return end
        if row.qty > 0 then
            local lot = visit.book.stock[id]
            if lot and (lot.waiting or (lot.qty ~= count and lot.qty ~= row.before)
                or not (lot.parts or (lot.cost and (lot.source == "declared" or lot.source == "material")))) then
                return
            end
            row.cost = row.qty / row.pack * row.price
            total = total + row.cost
        end
    end
    if total ~= visit.cash - cash then return end
    for id, row in pairs(visit.items) do
        if row.cost then
            local pool = Materials(visit.book.stock[id], row.before)
            if Balance(pool) <= row.before then
                AddInput(pool, row.qty, row.cost)
                pool.qty, pool.time = row.before + row.qty, Now()
                self:TraceTrade("VENDOR", { id = id, qty = row.qty, cost = row.cost }, true)
                visit.book.stock[id] = pool
            end
        end
    end
end)

-- Manual basis is for untracked stock only, including farmed materials and vendor purchases.
function addon:DeclareCost(text)
    local item, count, total = text:match("^(%d+)%s+(%d+)%s+(%d+)$")
    local id, qty, cost = tonumber(item), tonumber(count), tonumber(total)
    if not Whole(id, 1) or not Whole(qty, 1) or not Whole(cost, 0) or cost > 100000000000 then
        return self:Print("Use /kcraft cost <item ID> <bag count> <total copper>. Zero means gathered, not unknown.")
    end
    local book = Book()
    if not book then return end
    local lot, inBags = book.stock[id], self:GetBagItemCount(id)
    local missing = lot and lot.parts and lot.qty == inBags and not lot.waiting and inBags - Balance(lot)
    if (lot and not missing) or self:HasPendingTransaction() then
        return self:Print("Already tracked or busy. No change made.")
    end
    if qty ~= (missing or inBags) then
        return self:Print("Use the untracked bag count (" .. (missing or inBags) .. "), not bank or mail.")
    end
    if lot then
        AddInput(lot, qty, cost, nil, nil, true)
    else
        book.stock[id] = { qty = qty, cost = cost, source = "declared", manual = true, time = Now() }
    end
    self:TraceTrade("DECLARE", { id = id, qty = qty, cost = cost, manual = true })
    self:Print(string.format("Declared %s total for %dx %s. Reporting only.",
        self:FormatGold(cost), qty, self:GetItemName(id)))
end

-- The request itself proves nothing. Reconcile exact fixed-yield output and every direct
-- input as the client updates the bags; a cancelled queue can finish only a prefix.
local pendingCraft
function addon:WatchProfitCraft(task, casts)
    pendingCraft = nil
    local id, yield, book = task.outputItemID, task.avgMade, Book()
    if not book or not Whole(id, 1) or not Whole(casts, 1) or not Whole(yield, 1) or task.yieldVerified ~= true
        or task.preCrafts or task.isPreCraft or task.isAltTask or not task.shoppingList or #task.shoppingList == 0
        or (task.ownerCharKey and task.ownerCharKey ~= self:GetCharKey()) then return end
    local snapshot = { id = id, book = book, count = self:GetBagItemCount(id), yield = yield,
        casts = casts, external = task.external, time = Now(), inputs = {}, recipe = Recipe(task),
        spell = task.recipeID,
        market = self:GetMarketKind() or (task.marketVisit and task.marketVisit.kind),
        cardKey = self:MaterialCardKey(task), plan = CraftPlan(task, casts),
        mult = self:GetMarketNetMultiplier() }
    for _, step in ipairs(task.shoppingList) do
        local item, n = step.itemID, step.count or step.requiredQty
        if step.viaItemID or not Whole(item, 1) or item == id or not Whole(n, 1)
            or snapshot.inputs[item] then return end
        local before = self:GetBagItemCount(item)
        if before < n * casts then return end
        local quote = self:GetPriceInfo(item)
        local ask = quote and quote.fresh and quote.source == "scan" and Whole(quote.price, 1) and quote.price or nil
        local vendor = self:GetVendorPrice(item)
        local unit = ask
        if Whole(vendor, 1) and (not ask or vendor < ask) then unit = vendor end
        snapshot.inputs[item] = { before = before, count = n, ask = ask, unit = unit, lot = book.stock[item] }
    end
    snapshot.trace = self:TraceTrade("BEGIN", snapshot, snapshot.external)
    pendingCraft = snapshot
end

-- Look up the scanned fixed recipe, never a translated spell name or an output-only delta.
function addon:ObserveRecipe(spell, n, choices, level, order)
    pendingCraft = nil
    if not Whole(spell, 1) or (order and order ~= 0) or (level and level > 1) then
        self:TraceTrade("UNSUPPORTED", nil, true); return
    end
    local owner, book = self:GetCharKey(), Book()
    if not book then return end
    local task
    for prof, data in pairs(KwikCraftDB.chars[owner].professions or {}) do
        for id, r in pairs(data.recipes or {}) do
            if r.recipeID == spell and Whole(id, 1) and r.yieldVerified and r.reagents then
                if task then return end
                task = { external = true, recipeID = spell, outputItemID = id, profName = prof,
                    ownerCharKey = owner, receiptKey = self:CraftReceiptKey(owner, prof, id, spell),
                    avgMade = r.avgMade, yieldVerified = true, shoppingList = r.reagents }
            end
        end
    end
    if not task then return end
    -- Native manual allocations are safe only when identical to the fixed bill.
    if choices and next(choices) then
        local needed = {}
        for _, entry in ipairs(task.shoppingList) do needed[entry.itemID] = entry.count end
        for _, choice in pairs(choices) do
            local r = choice.reagent
            local id = r and r.itemID
            if not needed[id] or r.currencyID or not Whole(choice.quantity, 1) then
                self:TraceTrade("UNSUPPORTED", task, true); return
            end
            needed[id] = needed[id] - choice.quantity
        end
        for _, left in pairs(needed) do
            if left ~= 0 then self:TraceTrade("CONFLICT", task, true); return end
        end
    end
    -- Outside an AH, only a unique reservation can identify the input venue.
    if not self:GetMarketKind() then
        local venue
        for _, reagent in ipairs(task.shoppingList) do
            local pool = book.stock[reagent.itemID]
            for _, part in ipairs(pool and pool.parts or {}) do
                if part.recipe == task.receiptKey and part.market then
                    if venue and venue ~= part.market then return end
                    venue = part.market
                end
            end
        end
        if venue then task.marketVisit = { kind = venue } end
    end
    self:WatchProfitCraft(task, n or 1)
end
addon:RegisterEvent("TRADE_SKILL_CRAFT_BEGIN", function(self, _, spell)
    if pendingCraft and pendingCraft.spell and spell and pendingCraft.spell ~= spell then
        self:TraceTrade("CONFLICT", pendingCraft, pendingCraft.external, pendingCraft.trace)
        pendingCraft = nil
    end
end)
local function ObserveCraft(self, batch)
    local stock = batch.book.stock
    local made = self:GetBagItemCount(batch.id) - batch.count
    local casts = made / batch.yield
    if casts < 0 or casts > batch.casts then
        self:TraceTrade("CONFLICT", batch, batch.external, batch.trace)
        pendingCraft = nil; return
    end
    if not Whole(casts, 1) then return end
    for item, line in pairs(batch.inputs) do
        local used = line.before - self:GetBagItemCount(item)
        if used ~= casts * line.count then
            if not line.gap then
                self:TraceTrade("GAP", { id = item, qty = casts * line.count }, batch.external, batch.trace)
                line.gap = true
            end
            return
        end
    end
    local previous, paidTotal = stock[batch.id], 0
    local cost, raw, estimate, manual = 0, 0, 0, nil
    for item, line in pairs(batch.inputs) do
        local n, lot = casts * line.count, stock[item]
        self:ConsumeMaterials(item, batch.cardKey, n, batch.market)
        local paid, declared, missing, outside = 0, nil, n, nil
        if lot and lot == line.lot and (lot.qty == line.before or lot.delivered == line.before)
            and (lot.parts or (lot.cost and (lot.source == "declared" or lot.source == "material"))) then
            local pool = Materials(lot, line.before)
            if pool.qty == line.before then
                if pool.waiting then Arrived(pool) end
            else
                pool.delivered = pool.delivered - n
            end
            pool.qty = pool.qty - n
            paid, declared, missing, outside = SpendInput(pool, batch.recipe, batch.market, n)
            if #pool.parts == 0 or Balance(pool) > pool.qty then pool = nil end
            stock[item], line.lot = pool, pool
        elseif lot and lot == line.lot and not lot.waiting and lot.qty == line.before then
            -- A finished intermediate can be an ingredient too. A partial
            -- allocation must not close a receipt gap or double-count an estimate.
            local share = Split(lot, n)
            paid, declared = share.cost or share.partial or 0, share.manual
            if share.cost then missing = 0 else estimate = nil end
            if lot.qty == 0 then stock[item] = nil end
        else
            stock[item] = nil
        end
        self:TraceTrade("INPUT", { id = item, qty = n, cost = missing == 0 and paid or nil,
            partial = missing > 0 and paid or nil, manual = declared, market = batch.market },
            batch.external, batch.trace)
        batch.external = batch.external or outside
        paidTotal = paidTotal + paid
        manual = manual or declared
        cost = cost and missing == 0 and (cost + paid) or nil
        local gap = missing == 0 and 0 or line.unit and missing * line.unit
        estimate = estimate and gap and estimate + paid + gap
        raw = raw and line.ask and raw + n * line.ask
        line.before, line.gap = line.before - n, nil
    end
    local output = { qty = made, source = "craft", recipe = batch.recipe, manual = manual, external = batch.external,
        cost = cost, estimate = estimate, raw = raw and math.floor(raw * batch.mult + 0.5),
        planSale = 0, planNet = 0, planSell = 0 }
    if not cost then output.partial = paidTotal end
    AddPlan(output, batch.plan and Split(batch.plan, casts), 1)
    output.id = batch.id
    self:TraceTrade("CRAFT", output, batch.external, batch.trace)
    stock[batch.id] = Combine(previous, batch.count, output)
    batch.count, batch.casts = batch.count + made, batch.casts - casts
    if batch.casts == 0 then pendingCraft = nil end
end

-- Both pickup orders are valid. Require parcel disappearance AND an exact
-- increase over the same prior bag snapshot in this complete mailbox visit.
local pickups = {}
-- Returned stock keeps its cost in book.returns until it is collected, on this visit or a later one.
-- Collection needs both sides: the attachments left the inbox and the bags grew by the same count.
local function CheckPickups(self, book)
    for id, p in pairs(pickups) do
        local lot = book.returns and book.returns[id]
        local count, taken = self:GetBagItemCount(id), p.left - p.seen
        local open = self.mailOpen or (taken > 0 and p.closed and Now() - p.closed <= 5)
        if not open or not lot or p.book ~= book or book.stock[id] ~= p.prior
            or count < p.before or count > p.before + p.left then
            pickups[id] = nil
        elseif taken > 0 and count == p.before + taken then
            -- Other mail held the same item. Which units came out is unknown, so share the cost.
            if p.left > lot.qty then lot = Combine(lot, lot.qty, { qty = p.left - lot.qty }) end
            local part = Split(lot, taken)
            part.id, part.market = id, lot.market
            self:TraceTrade("PICKUP", part, part.external, lot.trace)
            book.stock[id] = Combine(p.prior, p.before, part)
            book.returns[id] = lot.qty > 0 and lot or nil
            p.before, p.prior, p.left = count, book.stock[id], p.seen
            if lot.qty == 0 then pickups[id] = nil end
        end
    end
end

local function AddReturn(book, row)
    book.returns = book.returns or {}
    local lot = { qty = row.qty, source = row.source, manual = row.manual,
        cost = row.cost, partial = row.partial, priced = row.priced, estimate = row.estimate,
        raw = row.raw, recipe = row.recipe, external = row.external, trace = row.trace,
        market = row.source ~= "craft" and row.market or nil,
        planSale = row.planSale, planNet = row.planNet, planSell = row.planSell }
    local held = book.returns[row.id]
    book.returns[row.id] = Combine(held, held and held.qty or 0, lot)
end

function addon:CheckProfitReturns(complete, visible)
    local book = Book()
    if not self.mailOpen or not book then wipe(pickups); return end
    -- A pending mail command hides nothing for good. Decide on the next complete read.
    if not complete then return end
    for id, lot in pairs(book.returns or {}) do
        local seen, p, stock = visible[id] or 0, pickups[id], book.stock[id]
        if p then
            p.left, p.seen = math.max(p.left, seen), seen
        elseif not (stock and stock.waiting) then
            -- Whatever left the inbox unobserved takes its share of the cost with it.
            if seen < lot.qty then Split(lot, lot.qty - seen) end
            if lot.qty == 0 then
                book.returns[id] = nil
            else
                pickups[id] = { book = book, prior = stock, left = seen, seen = seen,
                    before = self:GetBagItemCount(id) }
            end
        end
    end
    CheckPickups(self, book)
    book.mailRead = Now()
end

addon:RegisterEvent("MAIL_CLOSED", function()
    for _, p in pairs(pickups) do p.closed = Now() end
end)

addon:RegisterEvent("BAG_UPDATE", function(self)
    local book = Book()
    if not book then return end
    if pendingCraft and (pendingCraft.book ~= book or Now() - pendingCraft.time > 180
        or Now() < pendingCraft.time) then
        if pendingCraft.book == book then self:TraceTrade("STALE", pendingCraft, pendingCraft.external) end
        pendingCraft = nil
    end
    if pendingCraft then ObserveCraft(self, pendingCraft) end
    if next(pickups) then CheckPickups(self, book) end
    for id, lot in pairs(book.stock) do
        if not (pendingCraft and (pendingCraft.inputs[id] or id == pendingCraft.id))
            and not pickups[id] and not (self.pendingPost and self.pendingPost.itemID == id)
            and not self:ObservingListing(id) then
            local count = self:GetBagItemCount(id)
            if count == lot.qty then
                lot.postLag = nil
                if lot.waiting then Arrived(lot) end
            elseif lot.postLag and count == lot.postLag then
                -- Owned confirmation may arrive before the bag update. Preserve the remainder only briefly.
                if Now() - (lot.confirmedAt or 0) > 15 then book.stock[id] = nil end
            elseif not lot.waiting and count > 0 and count < lot.qty then
                -- Trade, bank or an unobserved craft: preserve the pro-rata
                -- remainder only as partial copper. Do not transfer a reservation.
                local remainder = Flatten(lot)
                Split(remainder, lot.qty - count)
                book.stock[id] = { qty = count, partial = remainder.cost or remainder.partial,
                    manual = remainder.manual, time = remainder.time, source = "mixed" }
            elseif lot.delivered and count < lot.delivered then
                book.stock[id] = nil
            elseif count > lot.qty and not lot.waiting then
                book.stock[id] = Loose(lot, count)
            elseif not lot.waiting or count > lot.qty or Now() - lot.time > DAY then
                book.stock[id] = nil
            end
        end
    end
end)

-- Freeze the bag evidence at click time. The bags can change before the server replies.
function addon:ProfitPostSnapshot(id)
    local book = Book()
    local lot = book and book.stock[id]
    if lot and lot.qty == self:GetBagItemCount(id) then return lot end
end

function addon:TrackProfitPost(pending, auctionID)
    local book, market = Book(), self:GetMarketKind()
    if not book or not market or pending.seller ~= self:GetCharKey() or pending.visit ~= self.auctionVisit
        or Now() < pending.startedAt or Now() - pending.startedAt > (self.CONFIG.PENDING_TIMEOUT or 15) then return end
    if not Whole(auctionID, 1) or book.posts[auctionID] then return end
    local id, qty = pending.itemID, pending.qty
    local lot = book.stock[id]
    local post = { qty = qty }
    local verified = lot and lot == pending.basis and lot.qty >= qty
    if verified and not lot.waiting then
        lot = Flatten(lot)
        book.stock[id] = lot
        post = Split(lot, qty)
        if lot.qty == 0 then book.stock[id] = nil
        elseif self:GetBagItemCount(id) == lot.qty + qty then
            lot.postLag, lot.confirmedAt = lot.qty + qty, Now()
        end
    else
        book.stock[id] = nil
    end
    post.id, post.market, post.time = id, market, Now()
    post.name, post.unit, post.deposit = pending.name, pending.unitPrice, pending.deposit
    post.external = pending.external or post.external
    post.amount = pending.unitPrice * qty
    post.trace = self:TraceTrade("POST", post, post.external)
    book.posts[auctionID] = post
    return true
end

function addon:ObserveCancellation(auction)
    local book = Book()
    local post = book and book.posts[auction]
    if not post or post.cancelled or post.market ~= self:GetMarketKind() then return end
    post.cancelled, post.cancelledAt = true, Now()
    self:GetMarketData().trackedPosts[auction] = nil
    self:TraceTrade("CANCEL", post, post.external, post.trace)
end

local function Record(book, row)
    local rows = book.rows
    row.time = Now()
    while #rows > 0 and rows[1].time < row.time - 7 * DAY do tremove(rows, 1) end
    if #rows >= 2048 then book.truncated = tremove(rows, 1).time end
    tinsert(rows, row)
end

-- The seller invoice shows bid + returned deposit - consignment as attached money.
-- Reject stale mail, ambiguous houses, incomplete invoices and deposit conflicts.
-- Listings saved before 1.2.4 can carry a recipe's name, which no mail will ever use. Players often
-- open the mailbox before the auction house, so this runs for both.
local function RepairNames(self, book)
    for _, post in pairs(book.posts) do
        local label = self:ClientItemName(post.id)
        if label and label ~= post.name then
            post.name = label
            KwikCraftDB.postedNames[label] = post.id
        end
    end
end

-- A complete owned list says which listings still exist. One that left it is only marked: its mail
-- may still be on the way, and a listing that shows up again is live after all.
function addon:ReconcilePosts(auctions)
    local book = Book()
    local market, api = self:GetMarketKind(), C_AuctionHouse
    if not book or not market or #auctions == 0 or not api.HasFullOwnedAuctionResults then return end
    local ok, full = pcall(api.HasFullOwnedAuctionResults)
    if not ok or full ~= true then return end
    RepairNames(self, book)
    local active, now = {}, Now()
    for _, a in ipairs(auctions) do
        if a.auctionID and (a.status == nil or a.status == 0) then active[a.auctionID] = true end
    end
    for auction, post in pairs(book.posts) do
        if post.market == market then
            if active[auction] then post.live, post.gone = now, nil
            elseif now - post.time > 60 then post.gone = post.gone or now end
        end
    end
end

-- Auction mail follows a sale or return quickly. Once a complete inbox read two hours after a
-- listing ended had nothing for it, stop offering it as a match for newer mail.
local function DropDeadPosts(book)
    for auction, post in pairs(book.posts) do
        if post.gone and book.mailRead and book.mailRead > post.gone + 2 * 3600 then book.posts[auction] = nil end
    end
end

-- A return is mailed the moment a listing ends, so its date tells apart listings with equal terms.
-- Listings that can't be told apart may still be settled when it makes no difference which is which.
local function PickReturn(found, data)
    local at, fits = data.expires - 30 * DAY, {}
    for _, f in ipairs(found) do
        local post = f.post
        if post.time <= at + 60 and (not post.gone or at <= post.gone + 120)
            and (not post.live or at >= post.live - 60) then tinsert(fits, f) end
    end
    if #fits == 0 then fits = found end
    -- A listing of exactly this size explains the mail better than a larger one that sold in part.
    local whole = {}
    for _, f in ipairs(fits) do if f.exact then tinsert(whole, f) end end
    if #whole > 0 then fits = whole end
    if #fits > 1 then
        local near
        for _, f in ipairs(fits) do
            if f.post.cancelledAt and math.abs(f.post.cancelledAt - at) <= 5 then near = near == nil and f end
        end
        if near then return near end
    end
    local first, same = fits[1], true
    for _, f in ipairs(fits) do
        for _, field in ipairs({ "qty", "deposit", "market", "cost", "partial", "priced", "manual",
            "recipe", "planSale" }) do
            same = same and f.post[field] == first.post[field]
        end
        if f.post.time < first.post.time then first = f end
    end
    if #fits == 1 or same or (#fits <= (data.peers or 1) and fits[1].exact) then return first end
end

-- Thirty-day auction mail is a rejection bound, not a way to infer time of sale.
local function Stale(post, data)
    return post.time > Now() or Now() - post.time > 33 * DAY or type(data.expires) ~= "number"
        or not (data.expires > 0 and data.expires < math.huge)
        or data.expires + 60 < post.time + 30 * DAY
end

-- One invoice can pay for units of several listings at one price when none of them holds that
-- many. Nothing is settled unless the listings together cover the invoice and every deposit agrees
-- with it. Which listing keeps unsold units is unknown, so then all must have cost the same per
-- unit; the oldest is filled first. Returns one row per listing.
local function MatchAcross(book, id, name, qty, gross, data)
    local found, total = {}, 0
    for k, post in pairs(book.posts) do
        if post.name == name and post.unit * qty == gross and Now() - post.time <= 33 * DAY then
            tinsert(found, { key = k, post = post })
            total = total + post.qty
        end
    end
    if total < qty then return nil, "NO_POST" end
    table.sort(found, function(a, b)
        if a.post.time ~= b.post.time then return a.post.time < b.post.time end
        return a.key < b.key
    end)
    if total > qty then
        local a = found[1].post
        for _, f in ipairs(found) do
            local b = f.post
            if (a.cost == nil) ~= (b.cost == nil) or (a.cost or 0) * b.qty ~= (b.cost or 0) * a.qty
                or a.partial ~= b.partial or a.manual ~= b.manual then return nil, "AMBIGUOUS" end
        end
    end
    local parts, left, refund = {}, qty, data.refund
    for _, f in ipairs(found) do
        local post = f.post
        if post.market ~= found[1].post.market then return nil, "AMBIGUOUS" end
        if left > 0 then
            if post.rest then return nil, "AMBIGUOUS" end
            if post.id ~= id then return nil, "NO_POST" end
            if Stale(post, data) then return nil, "STALE" end
            if not Whole(post.deposit, 0) then return nil, "DEPOSIT" end
            -- A listing sold out hands back its whole deposit. Only the last one can keep some.
            local n = math.min(left, post.qty)
            local back = left > n and post.deposit or refund
            if back > refund or back > post.deposit or (n == post.qty and back ~= post.deposit) then
                return nil, "DEPOSIT"
            end
            left, refund = left - n, refund - back
            tinsert(parts, { key = f.key, post = post, qty = n, refund = back })
        end
    end
    local cut = data.cut
    for i, p in ipairs(parts) do
        local post = p.post
        local fee = i == #parts and cut or math.floor(data.cut * p.qty / qty)
        cut = cut - fee
        local part = Split(post, p.qty)
        if post.qty == 0 then book.posts[p.key] = nil end
        part.id, part.name, part.market, part.kind, part.auction = id, post.name, post.market, "SOLD", p.key
        part.trace, part.refund = post.trace, p.refund
        post.deposit = post.deposit - p.refund
        part.proceeds, part.cut, part.delay = post.unit * p.qty - fee, fee, Now() - post.time
        parts[i] = part
    end
    return parts
end

local function Match(book, kind, id, name, qty, gross, money, data)
    if not data or not Whole(data.count, 1) or data.count ~= qty or not id then return nil, "BAD_INVOICE" end
    local sold = kind == "SOLD"
    if sold and (not Whole(gross, 1) or not Whole(data.cut, 0) or not Whole(data.refund, 0)
        or gross <= data.cut or money ~= gross + data.refund - data.cut) then return nil, "BAD_INVOICE" end
    local key, post
    local found, base = {}, nil
    if not sold and data.systemReturn and data.attachment == id then
        -- The stack suffix is presentation, not part of the item name.
        local label, count = name:match("^(.+) %((%d+)%)$")
        if tonumber(count) == qty then base = label end
    end
    for k, candidate in pairs(book.posts) do
        local exact = candidate.qty == qty
        -- The rest of a larger listing can have sold with its invoice still to come. That needs
        -- proof that the listing ended, and only one part of it can come back.
        local rest = not sold and not exact and (candidate.gone or candidate.cancelled) and not candidate.rest
        if (candidate.name == name or base and candidate.name == base) and candidate.qty >= qty
            and Now() - candidate.time <= 33 * DAY
            -- AUCTION_CANCELED also reaches listings that went on to sell in full, so it never
            -- outranks a seller invoice. A real return removes the lot when its mail is matched.
            and (sold or not candidate.cancelled or kind == "CANCELLED")
            and (not sold or candidate.unit * qty == gross) then
            tinsert(found, { key = k, post = candidate, exact = exact, rest = rest })
        end
    end
    if sold and #found == 0 then return MatchAcross(book, id, name, qty, gross, data) end
    local pick = found[1]
    if #found > 1 then
        pick = not sold and type(data.expires) == "number" and PickReturn(found, data)
        if not pick then return nil, "AMBIGUOUS" end
    end
    if pick then key, post = pick.key, pick.post end
    if not post or id ~= post.id then return nil, "NO_POST" end
    if Stale(post, data) then return nil, "STALE" end
    if not Whole(post.deposit, 0) then return nil, "DEPOSIT" end
    if sold then
        if not post.rest and (data.refund > post.deposit or (qty == post.qty and data.refund ~= post.deposit)) then
            return nil, "DEPOSIT"
        end
    elseif (qty ~= post.qty and not pick.rest) or data.attachment ~= id or not data.systemReturn then
        return nil, "RETURN_CONFLICT"
    end
    -- The rest of a returned stack sold, and that invoice can be read later.
    local lost = qty == post.qty and post.deposit or math.floor(post.deposit / post.qty * qty)
    local part = Split(post, qty)
    if post.qty == 0 then book.posts[key] = nil end
    part.id, part.name, part.market, part.kind, part.auction = id, post.name, post.market, kind, key
    part.trace, part.refund = post.trace, sold and data.refund or nil
    if sold then
        post.deposit = math.max(0, post.deposit - data.refund)
        part.proceeds, part.cut, part.delay = gross - data.cut, data.cut, Now() - post.time
    else
        part.lost, post.deposit, post.rest = lost, post.deposit - lost, true
    end
    return part
end

function addon:BeginProfitMail()
    local book = Book()
    if not book then return end
    RepairNames(self, book)
    DropDeadPosts(book)
end

function addon:TrackProfitMail(kind, id, name, qty, gross, money, data)
    local book = Book()
    if not book then return end
    local row, reason = Match(book, kind, id, name, qty, gross, money, data)
    if not row then
        row = { kind = "UNKNOWN", observed = kind, id = id, name = name, qty = qty, reason = reason }
    end
    for _, part in ipairs(row[1] and row or { row }) do
        self:TraceTrade(reason or kind, part, part.external, part.trace)
        if part.lost and self.mailOpen then AddReturn(book, part) end
        Record(book, part)
    end
end

-- On-demand audit only. Book() creates and prunes records; a hover must do neither.
function addon:GetCraftReceipt(task)
    local owner, market = self.identityReady and self:GetCharKey(), self:GetMarketKind()
    local char = owner and KwikCraftDB and KwikCraftDB.chars and KwikCraftDB.chars[owner]
    local id = task.outputItemID
    if not char or not market or task.marketVisit ~= self.auctionVisit or not Whole(id, 1)
        or task.isAltTask or task.ownerCharKey ~= owner or not Recipe(task) then return end
    local book = char.profit
    if book and (type(book) ~= "table" or book.version ~= 1) then return end
    -- Owned-material crafts use a bare spell ID. Bridge the two views without
    -- assigning an economic receipt key to an owned-material purchase.
    local key, spell = task.receiptKey, nil
    if task.recipeID and task.profName then
        local canonical = self:CraftReceiptKey(owner, task.profName, id, task.recipeID)
        if not key or key == canonical then key, spell = canonical, tostring(task.recipeID) end
    end
    if not key then return end
    local function linked(row)
        return row.market == market and row.source == "craft" and row.recipe
            and (row.recipe == key or row.recipe == spell)
    end
    local r = { market = market, sold = 0, listings = 0, proceeds = 0, cost = 0, manual = 0, missing = 0,
        returns = 0, lost = 0, unassigned = 0, open = 0, openPosts = 0, openCost = 0 }
    if not book then return r end
    local now, sales, readDays = Now(), {}, {}
    r.saleReadDays, r.peakReadUnits = 0, 0
    r.truncated = book.truncated and book.truncated >= now - 7 * DAY
    for _, row in ipairs(book.rows) do
        if row.time >= now - 7 * DAY and row.time <= now then
            if row.kind == "UNKNOWN" then
                -- An unmatched notice has no reliable house, outcome or recipe.
                if row.id == id or (not row.id and row.name and row.name == task.outputName) then
                    r.unassigned = r.unassigned + 1
                end
            elseif row.id == id and row.market == market then
                if not row.source or (row.source == "craft" and not row.recipe) then
                    r.unassigned = r.unassigned + 1
                elseif linked(row) then
                    if row.lost then
                        r.returns, r.lost = r.returns + 1, r.lost + row.lost
                    elseif row.proceeds then
                        if not sales[row.auction] then
                            sales[row.auction], r.listings = true, r.listings + 1
                        end
                        r.sold, r.proceeds = r.sold + row.qty, r.proceeds + row.proceeds
                        -- Calendar days of mail reads, not days listed or days of demand.
                        local day = math.floor(row.time / DAY)
                        if not readDays[day] then r.saleReadDays = r.saleReadDays + 1 end
                        readDays[day] = (readDays[day] or 0) + row.qty
                        r.peakReadUnits = math.max(r.peakReadUnits, readDays[day])
                        if not row.cost then r.missing = r.missing + row.qty
                        elseif row.manual then r.manual = r.manual + row.qty
                        else r.cost = r.cost + row.cost end
                    end
                end
            end
        end
    end
    for _, post in pairs(book.posts) do
        if post.id == id and linked(post) and post.time <= now and post.time >= now - 33 * DAY then
            r.open, r.openPosts = r.open + post.qty, r.openPosts + 1
            if post.manual or not post.cost then r.openCost = nil
            elseif r.openCost then r.openCost = r.openCost + post.cost end
        end
    end
    if r.sold > 0 and not r.truncated and r.missing + r.manual + r.unassigned == 0 then
        r.net = r.proceeds - r.cost - r.lost
    end
    return r
end

-- Compare each pool independently. Open posts can be listed, sold or on their way back.
-- A receipt is already scoped to the current visit, character, recipe and auction house.
function addon:GetCraftStock(task, receipt)
    local owner = self:GetCharKey()
    local markets = KwikCraftDB.markets and KwikCraftDB.markets[owner]
    local market = markets and markets[receipt.market]
    local entry = self.receiptOwnedVisit == self.auctionVisit and market and market.ownedAuctions
        and market.ownedAuctions[task.outputItemID]
    local observedAt = self.receiptOwnedObserved and self.receiptOwnedObserved[task.outputItemID]
    local age = entry and Whole(observedAt, 1) and Now() - observedAt
    local listed = age and age >= 0 and age <= 300 and Whole(entry.quantity, 1) and entry.quantity or nil
    local bags
    local count = GetItemCount or (C_Item and C_Item.GetItemCount)
    if count then
        local ok, value = pcall(count, task.outputItemID, false)
        if ok and Whole(value, 0) then bags = value end
    end
    local pool
    if not receipt.truncated and receipt.unassigned == 0 and receipt.sold >= 5 and receipt.listings >= 3
        and receipt.saleReadDays >= 3 and receipt.peakReadUnits * 2 <= receipt.sold then
        if bags and bags >= receipt.sold then pool = "Bags"
        elseif listed and listed >= receipt.sold then pool = "Listings" end
    end
    return bags, listed, pool
end

function addon:GetProfitReport(itemID)
    local book = Book()
    if not book then return end
    local now = Now()
    local out = { sold = 0, proceeds = 0, cost = 0, cut = 0, open = 0, listed = 0, held = 0, unknown = 0,
        lost = 0, expired = 0, cancelled = 0, declared = 0, compared = 0, estimated = 0,
        unpriced = 0, excludedCost = 0, seen = 0, outside = 0, reasons = {},
        items = {}, matched = 0, faction = 0, blackwater = 0, delay = 0,
        truncated = book.truncated and book.truncated >= now - 7 * DAY }
    for id, lot in pairs(book.stock) do
        if not itemID or itemID == id then
            local units, paid = Basis(lot)
            out.held, out.unpriced = out.held + paid, out.unpriced + lot.qty - units
        end
    end
    for _, post in pairs(book.posts) do
        if now - post.time <= 33 * DAY and (not itemID or itemID == post.id) then
            out.open = out.open + post.qty
            out.listed = out.listed + (post.cost or post.partial or 0)
        end
    end
    for _, row in ipairs(book.rows) do
        if row.time <= now and row.time >= now - 7 * DAY and (not itemID or itemID == row.id) then
            if row.kind == "SOLD" or row.observed == "SOLD" then out.seen = out.seen + row.qty end
            if row.reason then out.reasons[row.reason] = (out.reasons[row.reason] or 0) + row.qty end
            if row.external and row.proceeds then out.outside = out.outside + row.qty end
            if row.proceeds then
                out.matched = out.matched + row.qty
                out[row.market] = out[row.market] + row.qty
                out.delay = out.delay + row.delay * row.qty
            end
            if row.id and (row.lost or row.cost) then
                local item = out.items[row.id] or { id = row.id, name = row.name, net = 0, sold = 0 }
                out.items[row.id] = item
                if row.lost then
                    item.net = item.net - row.lost
                else
                    item.net = item.net + row.proceeds - row.cost
                    item.sold = item.sold + row.qty
                end
            end
            if row.raw and row.proceeds then
                out.rawDelta = (out.rawDelta or 0) + row.proceeds - row.raw
                out.compared = out.compared + row.qty
            end
            if row.lost then
                out.lost = out.lost + row.lost
                local field = row.kind == "EXPIRED" and "expired" or "cancelled"
                out[field] = out[field] + row.qty
            elseif row.cost then
                if row.manual then out.declared = out.declared + row.qty end
                out.sold = out.sold + row.qty
                out.proceeds, out.cut = out.proceeds + row.proceeds, out.cut + row.cut
                out.cost = out.cost + row.cost
            else
                out.unknown = out.unknown + row.qty
                if row.proceeds then out.excludedCost = out.excludedCost + (row.partial or 0) end
                if row.estimate and row.proceeds then
                    out.estimated = out.estimated + row.qty
                    out.estimateNet = (out.estimateNet or 0) + row.proceeds - row.estimate
                end
            end
        end
    end
    if out.matched > 0 then out.avgDelay = out.delay / out.matched end
    if itemID and out.items[itemID] then out.name = out.items[itemID].name end
    if out.sold > 0 or out.lost > 0 then out.net = out.proceeds - out.cost - out.lost end
    return out
end

-- Did the advice hold up? Compare settled results with the forecast saved when the player
-- crafted or bought. Price needs no cost; net uses only units whose cost is known.
function addon:GetScorecard()
    local book = Book()
    if not book then return end
    local now = Now()
    local s = { sold = 0, returned = 0, sale = 0, planSale = 0, costed = 0, net = 0, planNet = 0,
        open = 0, held = 0, unplanned = 0, listings = 0, items = {},
        truncated = book.truncated and book.truncated >= now - 7 * DAY }
    local seen, byID, expected, trials, trialSold = {}, {}, 0, 0, 0
    for _, lot in pairs(book.stock) do
        if lot.planSale then s.held = s.held + lot.qty end
    end
    for _, post in pairs(book.posts) do
        if post.planSale and now - post.time <= 33 * DAY then s.open = s.open + post.qty end
    end
    for _, row in ipairs(book.rows) do
        if row.time <= now and row.time >= now - 7 * DAY and row.id then
            if not row.planSale then
                if row.proceeds then s.unplanned = s.unplanned + row.qty end
            elseif row.proceeds or row.lost then
                local item = byID[row.id]
                if not item then
                    item = { id = row.id, name = row.name, sold = 0, returned = 0, sale = 0, planSale = 0 }
                    byID[row.id] = item
                    tinsert(s.items, item)
                end
                if row.proceeds then
                    s.sold, s.sale, s.planSale = s.sold + row.qty, s.sale + row.proceeds, s.planSale + row.planSale
                    item.sold, item.sale = item.sold + row.qty, item.sale + row.proceeds
                    item.planSale = item.planSale + row.planSale
                    if row.cost then
                        s.costed, s.net = s.costed + row.qty, s.net + row.proceeds - row.cost
                        s.planNet = s.planNet + row.planNet
                    end
                else
                    if row.cost then s.net = s.net - row.lost end
                    if row.kind == "EXPIRED" then
                        s.returned, item.returned = s.returned + row.qty, item.returned + row.qty
                    end
                end
                -- The player chose to cancel; that says nothing about demand.
                if row.kind ~= "CANCELLED" then
                    if not seen[row.auction] then
                        seen[row.auction], s.listings = true, s.listings + 1
                    end
                    if row.planSell then
                        expected, trials = expected + row.planSell, trials + row.qty
                        if row.proceeds then trialSold = trialSold + row.qty end
                    end
                end
            end
        end
    end
    if trials > 0 then s.sellPlan, s.sellActual = expected / 1000 / trials, trialSold / trials end
    table.sort(s.items, function(a, b)
        local x, y = math.abs(a.sale - a.planSale), math.abs(b.sale - b.planSale)
        if x ~= y then return x > y end
        if a.returned ~= b.returned then return a.returned > b.returned end
        return a.id < b.id
    end)
    -- A few lucky units prove nothing either way.
    if s.truncated or s.sold == 0 or s.sold + s.returned < 10 or s.listings < 3 then s.verdict = "early"
    elseif s.sale * 10 < s.planSale * 9 then s.verdict = "below"
    elseif s.sale * 10 > s.planSale * 11 then s.verdict = "above"
    else s.verdict = "close" end
    return s
end

-- Rank actual fully costed crafts regardless of UI, scoped to the recipe and selling house.
-- partial invoices for one listing are not independent trials. Never change ceilings.
function addon:ProfitSignals()
    local book, market, now = Book(), self:GetMarketKind(), Now()
    local signals = {}
    if not book or not market or (book.truncated and book.truncated >= now - 7 * DAY) then return signals end
    for _, row in ipairs(book.rows) do
        local key = row.recipe
        if key and row.market == market and row.source == "craft" and not row.manual and row.cost
            and row.time >= now - 7 * DAY and row.time <= now then
            local x = signals[key] or { net = 0, outside = 0, units = 0, posts = {}, count = 0 }
            signals[key] = x
            if row.lost then
                x.net = x.net - row.lost
            elseif row.proceeds then
                x.net = x.net + row.proceeds - row.cost
                x.units = x.units + row.qty
                if row.external then x.outside = x.outside + row.qty end
                x.first, x.last = math.min(x.first or now, row.time), math.max(x.last or 0, row.time)
                if not x.posts[row.auction] then
                    x.posts[row.auction] = true
                    x.count = x.count + 1
                end
            end
        end
    end
    for key, x in pairs(signals) do
        if x.count < 3 or x.units < 5 or x.last - x.first < DAY or x.net == 0 then
            signals[key] = nil
        else
            x.percent = x.net > 0 and 5 or -10
            x.posts = nil
        end
    end
    return signals
end

function addon:PrintProfit(text)
    local id = text ~= "" and self:ResolveItemArg(text) or nil
    if text ~= "" and not Whole(id, 1) then return self:Print("Use /kcraft profit [item ID or link].") end
    local r = self:GetProfitReport(id)
    if not r then return end
    local function gold(n) return self:FormatGold(n) end
    local title = id and (r.name or self:GetItemName(id)) or "This character"
    self:Print(title .. " - 7 days by mail read, all houses. Matches inferred, not auction IDs.")
    if r.truncated then self:Print("Partial week: only the latest 2,048 outcomes are retained.") end
    if r.net then
        self:Print(string.format("Matched profit: %s on %d sold. After cut: %s; cost: %s; lost deposits: %s.",
            gold(r.net), r.sold, gold(r.proceeds), gold(r.cost), gold(r.lost)))
        if r.declared > 0 then self:Print(r.declared .. " sold units include player-declared costs.") end
    else
        self:Print("No matched sales with known costs yet. Open your mailbox after listing.")
    end
    if r.seen > 0 then
        self:Print(string.format("Seller mail: %d seen, %d linked, %d fully costed; %d with outside activity.",
            r.seen, r.matched, r.sold, r.outside))
    end
    if r.matched > 0 then
        self:Print(string.format("%d units matched (Faction %d, Blackwater %d); "
            .. "avg post to mail read: %.1fh, not sale time.",
            r.matched, r.faction, r.blackwater, r.avgDelay / 3600))
    end
    if r.unknown > 0 then self:Print(r.unknown .. " units excluded: unknown cost or unmatched mail.") end
    if r.excludedCost > 0 then
        self:Print("Paid portion of excluded sales: " .. gold(r.excludedCost) .. ". Not profit.")
    end
    if r.unpriced > 0 then self:Print(r.unpriced .. " held/incoming units lack full costs.") end
    if r.open > 0 or r.held > 0 then
        self:Print(string.format("Open posts: %d units awaiting mail. Known cost: listed %s; held/incoming %s.",
            r.open, gold(r.listed), gold(r.held)))
    end
    if id then
        self:Print(string.format("House cut on costed sales: %s. Returns: %d expired, %d cancelled.",
            gold(r.cut), r.expired, r.cancelled))
        if r.estimateNet then
            self:Print(string.format("Excluded: %d sold, est. margin %s (gaps at replacement, before relists).",
                r.estimated, gold(r.estimateNet)))
        end
        if r.rawDelta then
            self:Print(string.format("%d sold: %s vs selling inputs at craft-time asks (est., before relists).",
                r.compared, gold(r.rawDelta)))
        end
    else
        local items = {}
        for _, item in pairs(r.items) do tinsert(items, item) end
        table.sort(items, function(x, y)
            if x.net == y.net then return x.id < y.id end
            return x.net > y.net
        end)
        for i = 1, math.min(4, #items) do
            local item = items[i]
            self:Print(string.format("%s (#%d): %s, %d sold.", item.name, item.id, gold(item.net), item.sold))
        end
        self:Print("Details: /kcraft profit <item ID or link>. Untracked inputs: /kcraft cost before crafting.")
    end
end
