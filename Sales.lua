local _, addon = ...

-- What actually happened to the listings: sales and returns read from auction mail, and the
-- deposits paid to list. Cards are then priced on what sells instead of on asking prices.
--
-- Mail stays in the inbox until it is taken, so the inbox is read in full each time it updates.
-- Each mail is recorded once, under a key built from what it says that does not change while it
-- waits (kind, item, sale price) and roughly when it expires, plus its position among identical
-- mails so that five listings returned together are five returns.

local DAY = 86400
local SALES_DAYS = 14
local EXPIRY_BUCKET = 600

local function Now()
    return (GetServerTime and GetServerTime()) or time()
end

-- Turn a localized "Auction expired: %s" subject into a pattern capturing the item name
local function SubjectPattern(fmt)
    if type(fmt) ~= "string" or fmt == "" then
        return nil
    end
    local escaped = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
    escaped = escaped:gsub("%%s", "(.+)")
    return "^" .. escaped .. "$"
end

-- Item id for a sold item's name: what this addon posted under that name, then known recipes
-- and the client's item cache
function addon:ResolveSoldItemID(name)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    local posted = KwikCraftDB.postedNames and KwikCraftDB.postedNames[name]
    if posted then
        return posted
    end
    return self.ResolveItemIDByName and self:ResolveItemIDByName(name) or nil
end

-- Add one mail's outcome to the item's record and to the ledger
function addon:RecordSaleOutcome(kind, itemID, name, qty, gross, received)
    self:InitDB()
    itemID = itemID or self:ResolveSoldItemID(name)
    local key = itemID or name
    if not key then
        return
    end
    qty = math.max(1, qty or 1)
    local stats = KwikCraftDB.sales[key]
    if not stats then
        stats = { sold = 0, expired = 0, cancelled = 0, gross = 0, received = 0 }
        KwikCraftDB.sales[key] = stats
    end
    stats.name = name or stats.name
    -- Date the inbox observation, not the unknown auction completion. No backfill.
    if kind == "SOLD" or kind == "EXPIRED" then
        local day = math.floor(Now() / DAY)
        stats.days = stats.days or {}
        local slot = day % SALES_DAYS + 1
        local row = stats.days[slot]
        if not row or row.day ~= day then
            row = { day = day, sold = 0, expired = 0 }
            stats.days[slot] = row
        end
        local field = kind == "SOLD" and "sold" or "expired"
        row[field] = row[field] + qty
    end
    local ledger = KwikCraftDB.ledger
    if kind == "SOLD" then
        stats.sold = stats.sold + qty
        stats.gross = stats.gross + (gross or 0)
        stats.received = stats.received + (received or 0)
        stats.lastSold = Now()
        ledger.soldUnits = (ledger.soldUnits or 0) + qty
        ledger.grossSales = (ledger.grossSales or 0) + (gross or 0)
        ledger.received = (ledger.received or 0) + (received or 0)
    elseif kind == "EXPIRED" then
        stats.expired = stats.expired + qty
        ledger.expiredUnits = (ledger.expiredUnits or 0) + qty
    elseif kind == "CANCELLED" then
        stats.cancelled = stats.cancelled + qty
    end
end

-- Read one inbox entry. Returns kind, item name, units, sale price, gold attached and item id,
-- or nil for mail that is not about an auction this character listed.
local function ReadMail(index, patterns, scan)
    local ok, _, _, _, subject, money, cod, daysLeft, attached, _, returned, _, reply = pcall(GetInboxHeaderInfo, index)
    if not ok or type(subject) ~= "string" or type(daysLeft) ~= "number" or daysLeft < 0 then
        scan.complete = false
        return nil
    end
    local qty, itemID
    if attached and attached ~= 0 then
        -- One return can hold many stacks: 80 oils come back as 16 attachments of 5.
        -- Never infer collection from a partially readable mail.
        local found, mixed = 0, false
        for slot = 1, GetInboxItem and (ATTACHMENTS_MAX_RECEIVE or 16) or 0 do
            if found == attached then break end
            local okItem, _, attachID, _, count = pcall(GetInboxItem, index, slot)
            attachID, count = okItem and tonumber(attachID), okItem and tonumber(count)
            if attachID and count and count > 0 then
                found = found + 1
                mixed = mixed or (itemID and itemID ~= attachID)
                itemID, qty = attachID, (qty or 0) + count
                scan.visible[attachID] = (scan.visible[attachID] or 0) + count
            end
        end
        if found ~= attached then scan.complete, qty = false, nil end
        if mixed then qty = nil end
    end
    if (tonumber(cod) or 0) > 0 then return nil end
    if GetInboxInvoiceInfo then
        local okInv, invType, itemName, _, bid, _, refund, cut, _, _, _, count = pcall(GetInboxInvoiceInfo, index)
        if okInv and invType == "seller" and type(itemName) == "string" then
            return "SOLD", itemName, tonumber(count) or 1, tonumber(bid) or 0, tonumber(money) or 0, nil, daysLeft,
                { count = count, refund = refund, cut = cut }
        end
    end
    local kind, name
    for i = 1, #patterns do
        name = strmatch(subject, patterns[i][2])
        if name then
            kind = patterns[i][1]
            break
        end
    end
    if not kind then
        return nil
    end
    if not itemID or not qty or qty <= 0 then return nil end
    -- The subject counts what came back. It doesn't change while the stacks are taken one by one.
    local whole = tonumber(strmatch(name, " %((%d+)%)$"))
    if whole and whole > qty then qty = whole end
    return kind, name, qty or 1, 0, 0, itemID, daysLeft,
        { count = qty, attachment = itemID, systemReturn = reply == false and not returned and money == 0 }
end

-- Stamps already stored, grouped by the mail they describe and ordered by expiry bucket
local function IndexSeen(seen)
    local index = {}
    for stamp in pairs(seen) do
        local base, bucket = strmatch(stamp, "^(.*)#%d+@(%-?%d+)$")
        if base then
            index[base] = index[base] or {}
            tinsert(index[base], { stamp = stamp, bucket = tonumber(bucket) })
        end
    end
    for _, stamps in pairs(index) do
        table.sort(stamps, function(a, b)
            if a.bucket ~= b.bucket then return a.bucket < b.bucket end
            return a.stamp < b.stamp
        end)
    end
    return index
end

-- Pair inbox mails with stored stamps of the same identity whose expiry is within one bucket.
-- The time left drifts between reads, so the pairing goes by expiry order rather than by a
-- per-bucket counter: one mail crossing a bucket edge must not renumber an identical neighbour.
local function ClaimSeen(mails, field, index)
    local groups = {}
    for _, mail in ipairs(mails) do
        if not mail.seen then
            local base = mail[field]
            groups[base] = groups[base] or {}
            tinsert(groups[base], mail)
        end
    end
    for base, group in pairs(groups) do
        local stamps = index[base]
        if stamps then
            table.sort(group, function(a, b)
                if a.bucket ~= b.bucket then return a.bucket < b.bucket end
                return a.order < b.order
            end)
            local at = 1
            for _, mail in ipairs(group) do
                while stamps[at] and (stamps[at].claimed or stamps[at].bucket < mail.bucket - 1) do
                    at = at + 1
                end
                local stamp = stamps[at]
                if stamp and stamp.bucket <= mail.bucket + 1 then
                    stamp.claimed, mail.seen = true, true
                    at = at + 1
                end
            end
        end
    end
end

-- MAIL_INBOX_UPDATE: record every auction mail not seen before. Returns how many were new.
function addon:ReadAuctionMail()
    if not GetInboxNumItems or not GetInboxHeaderInfo then
        return 0
    end
    if not self.identityReady or not self:GetCharKey() then return 0 end
    self:InitDB()
    local okCount, numItems, total = pcall(GetInboxNumItems)
    local complete = okCount and type(numItems) == "number" and numItems == total
        and not (C_Mail and C_Mail.IsCommandPending and C_Mail.IsCommandPending())
    numItems = okCount and tonumber(numItems) or 0
    local now = Now()
    local seen = KwikCraftDB.mailSeen
    for key, expires in pairs(seen) do
        if expires < now - DAY then
            seen[key] = nil
        end
    end
    local patterns = {}
    local expired = SubjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT or "Auction expired: %s")
    local removed = SubjectPattern(AUCTION_REMOVED_MAIL_SUBJECT or "Auction cancelled: %s")
    if expired then
        tinsert(patterns, { "EXPIRED", expired })
    end
    if removed then
        tinsert(patterns, { "CANCELLED", removed })
    end
    local mails, returns = {}, {}
    self:BeginProfitMail()
    local scan = { complete = complete, visible = {} }
    for i = 1, numItems do
        local kind, name, qty, gross, received, itemID, daysLeft, invoice = ReadMail(i, patterns, scan)
        if kind then
            local expires = now + daysLeft * DAY
            -- Unscoped keys from earlier builds are checked until those inbox messages expire.
            local legacy = kind .. "|" .. name .. "|" .. tostring(gross)
            tinsert(mails, { order = #mails + 1, kind = kind, name = name, qty = qty, gross = gross,
                received = received, itemID = itemID, invoice = invoice, expires = expires,
                bucket = math.floor(expires / EXPIRY_BUCKET), legacy = legacy,
                scoped = self:GetCharKey() .. "|" .. legacy .. "|" .. qty })
        end
    end
    local index = IndexSeen(seen)
    ClaimSeen(mails, "scoped", index)
    ClaimSeen(mails, "legacy", index)
    local recorded = 0
    for _, mail in ipairs(mails) do
        if not mail.seen then
            local occurrence, stamp = 0
            repeat
                occurrence = occurrence + 1
                stamp = mail.scoped .. "#" .. occurrence .. "@" .. mail.bucket
            until not seen[stamp]
            seen[stamp] = mail.expires
            self:RecordSaleOutcome(mail.kind, mail.itemID, mail.name, mail.qty, mail.gross, mail.received)
            mail.invoice.expires = mail.expires
            if mail.kind == "SOLD" then
                self:TrackProfitMail(mail.kind, self:ResolveSoldItemID(mail.name), mail.name, mail.qty,
                    mail.gross, mail.received, mail.invoice)
            else
                tinsert(returns, { mail.kind, mail.itemID, mail.name, mail.qty, mail.invoice })
            end
            recorded = recorded + 1
        end
    end
    -- Apply partial sales before a remaining stack's return, regardless of inbox order.
    local peers = {}
    for _, m in ipairs(returns) do
        local key = m[1] .. "|" .. m[3] .. "|" .. m[4]
        peers[key] = (peers[key] or 0) + 1
    end
    for _, m in ipairs(returns) do
        m[5].peers = peers[m[1] .. "|" .. m[3] .. "|" .. m[4]]
        self:TrackProfitMail(m[1], m[2], m[3], m[4], 0, 0, m[5])
    end
    self:CheckProfitReturns(scan.complete, scan.visible)
    return recorded
end

-- An item's sale record, merging what was filed under its id and under its name
function addon:GetSaleStats(itemID)
    local sales = KwikCraftDB and KwikCraftDB.sales
    if not sales or not itemID then
        return nil
    end
    local byID = sales[itemID]
    local byName = self.itemNames and self.itemNames[itemID] and sales[self.itemNames[itemID]]
    if not byName and GetItemInfo then
        local ok, name = pcall(GetItemInfo, itemID)
        byName = ok and type(name) == "string" and sales[name] or nil
    end
    if not byID and not byName then
        return nil
    end
    local merged = { sold = 0, expired = 0, cancelled = 0, gross = 0, received = 0 }
    local day, recentSold, recentExpired = math.floor(Now() / DAY), 0, 0
    local shortSold, shortExpired, firstDay, multiple = 0, 0, nil, false
    local lastSold
    for _, part in ipairs({ byID or {}, byName or {} }) do
        for field in pairs(merged) do
            merged[field] = merged[field] + (part[field] or 0)
        end
        for _, row in pairs(part.days or {}) do
            if row.day <= day and row.day > day - SALES_DAYS then
                if row.day > day - 3 and row.sold + row.expired > 0 then
                    shortSold, shortExpired = shortSold + row.sold, shortExpired + row.expired
                    firstDay = firstDay or row.day
                    multiple = multiple or firstDay ~= row.day
                end
                recentSold = recentSold + row.sold
                recentExpired = recentExpired + row.expired
            end
        end
        -- lastSold records when the notice was read, not when the auction sold.
        local observedAt = part.lastSold
        if type(observedAt) == "number" and observedAt > 0 and observedAt < math.huge
            and observedAt > (lastSold or 0) then
            lastSold = observedAt
        end
    end
    merged.lastSold = lastSold
    merged.recentSold, merged.recentExpired = recentSold, recentExpired
    -- A single collection can cover many days. Require independent mail days
    -- and a 20 percentage point shift before shortening the evidence window.
    local short, full = shortSold + shortExpired, recentSold + recentExpired
    if multiple and short >= (self.CONFIG.SELL_THROUGH_MIN_UNITS or 5)
        and math.abs(shortSold * full - recentSold * short) * 5 >= short * full then
        merged.shortSold, merged.shortExpired = shortSold, shortExpired
    end
    return merged
end

-- Share of listed units that sold. Measured once enough units have sold or come back;
-- until then the configured assumption is used. Last returns: recent flag and day window.
function addon:GetSellThrough(itemID)
    local cfg = self.CONFIG or {}
    local stats = self:GetSaleStats(itemID)
    local sold = stats and stats.sold or 0
    local expired = stats and stats.expired or 0
    if stats and stats.shortSold then
        return stats.shortSold / (stats.shortSold + stats.shortExpired), true,
            stats.shortSold, stats.shortExpired, true, 3
    end
    if stats and stats.recentSold + stats.recentExpired >= (cfg.SELL_THROUGH_MIN_UNITS or 5) then
        return stats.recentSold / (stats.recentSold + stats.recentExpired), true,
            stats.recentSold, stats.recentExpired, true, SALES_DAYS
    end
    if sold + expired >= (cfg.SELL_THROUGH_MIN_UNITS or 5) then
        return sold / (sold + expired), true, sold, expired
    end
    return cfg.DEFAULT_SELL_THROUGH or 0.5, false, sold, expired
end

-- Deposit per unit at the configured duration: learned from this addon's own posts, else
-- estimated from the vendor price. Returns copper and "posted" or "estimate", or nil.
function addon:GetDepositPerUnit(itemID)
    local cfg = self.CONFIG or {}
    local duration = cfg.DEFAULT_POST_DURATION or 2
    local learned = self:GetMarketData().deposits[itemID]
    if learned and learned.duration == duration then
        return learned.perUnit, "posted"
    end
    -- The fallback schedule is not verified for neutral listings.
    if self:GetMarketKind() ~= "faction" then return nil end
    local rate = cfg.DEPOSIT_VENDOR_RATES and cfg.DEPOSIT_VENDOR_RATES[duration]
    local vendor = rate and self:GetVendorSellPrice(itemID)
    if vendor then
        return math.floor(vendor * rate + 0.5), "estimate"
    end
    return nil
end

-- Remember what a post cost, so later cards use the real deposit and sale mail finds the item
function addon:RecordPostDetails(itemID, name, qty, deposit, duration)
    self:InitDB()
    if type(name) == "string" and itemID then
        KwikCraftDB.postedNames[name] = itemID
    end
    if self:GetMarketKind() and itemID and deposit and deposit >= 0 and qty and qty > 0 then
        self:GetMarketData().deposits[itemID] = { perUnit = math.floor(deposit / qty + 0.5), duration = duration }
    end
end

-- A deposit is returned when the listing sells and lost when it comes back. Each unit sold
-- costs on average deposit * (1 / sellThrough - 1) in deposits lost to earlier tries.
-- Lowers the card's profit by that, and once the sell-through is measured ranks it by it too.
function addon:ApplySaleOutcomes(task)
    if not task or task.saleAdjusted or task.ownedMaterials or not task.outputItemID or task.outputItemID <= 0
        or task.isVendorFlip then
        return
    end
    task.saleAdjusted = true
    local cfg = self.CONFIG or {}
    local rate, measured, sold, expired, recent, days = self:GetSellThrough(task.outputItemID)
    task.recentOutcomes, task.outcomeDays = recent, days
    task.sellThrough, task.sellThroughMeasured = rate, measured
    task.soldUnits, task.expiredUnits = sold, expired
    local deposit, source = self:GetDepositPerUnit(task.outputItemID)
    task.depositPerUnit, task.depositSource = deposit, source
    local floorRate = math.max(rate, cfg.SELL_THROUGH_FLOOR or 0.1)
    local perUnit = deposit and math.floor(deposit * (1 / floorRate - 1) + 0.5) or 0
    local loss = perUnit * (task.avgMade or 1)
    task.depositLoss = loss
    if loss > 0 then
        task.netProfit = (task.netProfit or 0) - loss
        task.batchNetProfit = (task.batchNetProfit or 0) - loss * (task.batchCrafts or 1)
        task.priorityScore = (task.priorityScore or 0) - loss * (1 + math.min(task.roi or 0, 1.5))
    end
    if measured and (task.priorityScore or 0) > 0 then
        task.priorityScore = task.priorityScore * rate
    end
end

-- A card whose profit the deposits it is expected to lose wipe out is no longer an offer.
-- Stock already bought, made or on its way keeps its card.
function addon:IsLossAfterDeposits(task)
    if not task or (task.depositLoss or 0) <= 0 or (task.netProfit or 0) > 0 then
        return false
    end
    if task.taskType == self.TASK_TYPES.SKILL_UP or task.isHolding or (task.holdQty or 0) > 0
        or (task.outputInBags or 0) > 0 or task.mailQty or (task.purchasedQty or 0) > 0 then
        return false
    end
    return not (self.GetPurchaseStage and self:GetPurchaseStage(task))
end

-- /kcraft sales
function addon:PrintSales()
    self:InitDB()
    local rows = {}
    for key, stats in pairs(KwikCraftDB.sales) do
        tinsert(rows, { key = key, stats = stats })
    end
    if #rows == 0 then
        self:Print("No auction mail read yet. Sales and returns are recorded when you open a mailbox.")
        return
    end
    table.sort(rows, function(a, b)
        if a.stats.received ~= b.stats.received then
            return a.stats.received > b.stats.received
        end
        return tostring(a.key) < tostring(b.key)
    end)
    self:Print(string.format("=== Sales from auction mail (%d items) ===", #rows))
    local limit = (self.CONFIG and self.CONFIG.SALES_LIST_LIMIT) or 10
    for i = 1, math.min(#rows, limit) do
        local stats = rows[i].stats
        local name = stats.name or (type(rows[i].key) == "number" and self:GetItemName(rows[i].key))
            or tostring(rows[i].key)
        local listed = stats.sold + stats.expired
        local pct = listed > 0 and math.floor(stats.sold / listed * 100 + 0.5) or 0
        self:Print(string.format("  %s: sold %d of %d (%d%%), %s received%s", name, stats.sold, listed, pct,
            self:FormatGold(stats.received),
            stats.cancelled > 0 and string.format(", %d cancelled", stats.cancelled) or ""))
    end
end

-- Subjects of auction mail worth collecting: sale proceeds, items won, returns and refunds
local function CollectablePatterns()
    local patterns = {}
    local subjects = {
        AUCTION_SOLD_MAIL_SUBJECT or "Auction successful: %s",
        AUCTION_WON_MAIL_SUBJECT or "Auction won: %s",
        AUCTION_EXPIRED_MAIL_SUBJECT or "Auction expired: %s",
        AUCTION_REMOVED_MAIL_SUBJECT or "Auction cancelled: %s",
        AUCTION_OUTBID_MAIL_SUBJECT or "Outbid on %s",
    }
    for i = 1, #subjects do
        local pattern = SubjectPattern(subjects[i])
        if pattern then
            tinsert(patterns, pattern)
        end
    end
    return patterns
end

local function IsAuctionMail(index, subject, patterns)
    if GetInboxInvoiceInfo then
        local ok, invType = pcall(GetInboxInvoiceInfo, index)
        if ok and invType then
            return true
        end
    end
    if type(subject) ~= "string" then
        return false
    end
    for i = 1, #patterns do
        if strmatch(subject, patterns[i]) then
            return true
        end
    end
    return false
end

-- Reconciliation needs a complete inbox and every advertised attachment ID and count.
-- An unseen purchase may still be in transit; absence alone cannot clear it.
local function ReadDeliveryAttachments()
    if not GetInboxNumItems or not GetInboxHeaderInfo or not GetInboxItem then return end
    if C_Mail and C_Mail.IsCommandPending and C_Mail.IsCommandPending() then return end
    local ok, loaded, total = pcall(GetInboxNumItems)
    if not ok or type(loaded) ~= "number" or loaded < 0 or loaded ~= total then return end
    local wonPattern = SubjectPattern(AUCTION_WON_MAIL_SUBJECT or "Auction won: %s")
    local rows = {}
    for i = 1, loaded do
        local headerOK, _, _, _, subject, _, cod, _, attached = pcall(GetInboxHeaderInfo, i)
        if not headerOK or type(subject) ~= "string"
            or (attached ~= nil and (type(attached) ~= "number" or attached < 0)) then return end
        if (attached or 0) > 0 then
            local invoiceOK, kind = false, nil
            if GetInboxInvoiceInfo then invoiceOK, kind = pcall(GetInboxInvoiceInfo, i) end
            local won = (invoiceOK and kind == "buyer") or (wonPattern and strmatch(subject, wonPattern))
            if won and (tonumber(cod) or 0) == 0 then
                local found = 0
                for slot = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do
                    local itemOK, name, itemID, _, qty = pcall(GetInboxItem, i, slot)
                    if not itemOK then return end
                    if name or itemID then
                        if type(itemID) ~= "number" or itemID <= 0 or type(qty) ~= "number" or qty <= 0 then
                            return
                        end
                        found = found + 1
                        rows[itemID] = (rows[itemID] or 0) + qty
                    end
                end
                if found ~= attached then return end
            end
        end
    end
    return rows
end

local function ReconcileDeliveries(self)
    local all = KwikCraftDB and KwikCraftDB.pendingOwnedMail
    local deliveries = all and all[self:GetCharKey()]
    if not self.mailOpen or not deliveries or not next(deliveries) then return false end
    local rows = ReadDeliveryAttachments()
    if not rows then return false end
    local changed = false
    for itemID, entry in pairs(deliveries) do
        if type(entry) == "table" and type(entry.qty) == "number" and entry.qty > 0 then
            local visible = rows[itemID] or 0
            if entry.seen and visible < entry.qty then
                self:ReceiveMaterials(itemID, entry, visible)
                if visible == 0 then
                    deliveries[itemID] = nil
                else
                    entry.qty, entry.bagAtPurchase = visible, nil
                end
                changed = true
            elseif not entry.seen and visible >= entry.qty then
                entry.seen, changed = true, true
            end
        end
    end
    return changed
end

-- First attachment slot of a mail holding an item
local function FirstAttachment(index)
    if not GetInboxItem then
        return 1
    end
    for slot = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do
        local ok, name, itemID = pcall(GetInboxItem, index, slot)
        if ok and (name or itemID) then
            return slot
        end
    end
    return nil
end

-- Auction mail with something to take, in inbox order: { index, subject, money, slot }.
-- Cash-on-delivery mail is left alone, since taking it pays the sender.
local function CollectableMail()
    local list = {}
    if not GetInboxNumItems or not GetInboxHeaderInfo then
        return list
    end
    local okCount, numItems = pcall(GetInboxNumItems)
    numItems = okCount and tonumber(numItems) or 0
    local patterns = CollectablePatterns()
    for i = 1, numItems do
        local ok, _, _, _, subject, money, cod, _, hasItem = pcall(GetInboxHeaderInfo, i)
        money = ok and tonumber(money) or 0
        if ok and (tonumber(cod) or 0) <= 0 and IsAuctionMail(i, subject, patterns) then
            local slot = hasItem and hasItem ~= 0 and FirstAttachment(i) or nil
            if money > 0 or slot then
                tinsert(list, { index = i, subject = subject, money = money, slot = slot })
            end
        end
    end
    return list
end

-- What the mailbox step has left: auction mails to collect, the gold they hold, and how many
-- carry an item
function addon:GetCollectableMail()
    local list = CollectableMail()
    local gold, items = 0, 0
    for i = 1, #list do
        gold = gold + list[i].money
        if list[i].slot then
            items = items + 1
        end
    end
    return #list, gold, items
end

-- Next-step key at an open mailbox: take the gold or item from the next auction mail (sale,
-- purchase, return or refund). One take per press, since the server answers each in turn.
-- Mail is read and recorded first, so taking it never loses a sale record.
function addon:CollectNextAuctionMail()
    if not GetInboxNumItems or not GetInboxHeaderInfo then
        return false
    end
    self:ReadAuctionMail()
    local mail = CollectableMail()[1]
    if mail and mail.money > 0 and TakeInboxMoney then
        TakeInboxMoney(mail.index)
        self:Print(string.format("Took %s from \"%s\".", self:FormatGold(mail.money), tostring(mail.subject)))
        return true
    end
    if mail and mail.slot and TakeInboxItem then
        TakeInboxItem(mail.index, mail.slot)
        self:Print(string.format("Took the item from \"%s\".", tostring(mail.subject)))
        return true
    end
    self:Print("No auction mail left to collect.")
    return false
end

addon:RegisterEvent("MAIL_SHOW", function(self)
    self.mailOpen = true
end)

addon:RegisterEvent("MAIL_CLOSED", function(self)
    self.mailOpen = nil
end)

-- Vendor stock is sold at a merchant (Core.lua: SellHeldVendorStock)
addon:RegisterEvent("MERCHANT_SHOW", function(self)
    self.merchantOpen = true
end)

addon:RegisterEvent("MERCHANT_CLOSED", function(self)
    self.merchantOpen = nil
end)

addon:RegisterEvent("MAIL_INBOX_UPDATE", function(self)
    if ReconcileDeliveries(self) then
        for _, task in ipairs(self.activeTasks or {}) do self:SyncTaskShoppingStep(task) end
        self:RefreshDirectorUI()
    end
    local recorded = self:ReadAuctionMail()
    if recorded > 0 then
        self:Debug(string.format("Recorded %d auction mail%s.", recorded, recorded == 1 and "" or "s"))
        if not self.pendingItemPurchase and not self.pendingCommodityPurchase and not self.pendingPost then
            self:EvaluateTasks()
        end
    end
end)
