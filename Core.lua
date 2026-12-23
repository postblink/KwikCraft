local addonName, addon = ...
addon.name = addonName or "KwikCraft"

-- Workflow State Machine Definitions
addon.STATES = {
    NEED_PROF_SYNC  = "NEED_PROF_SYNC",
    READY_TO_SCAN   = "READY_TO_SCAN",
    SCANNING_BATCH  = "SCANNING_BATCH",
    SCAN_NEXT_BATCH = "SCAN_NEXT_BATCH",
    TASKS_READY     = "TASKS_READY",
}

addon.STATE_BANNERS = {
    NEED_PROF_SYNC  = "STEP 1: Open your Profession window once to cache recipes.",
    READY_TO_SCAN   = "STEP 2: Click [Scan Target Pool] to fetch live AH baselines.",
    SCANNING_BATCH  = "WAIT: Receiving batch item prices from server...",
    SCAN_NEXT_BATCH = "STEP 2B: Click [Scan Next Batch] (%d remaining) to finish baseline scan.",
    TASKS_READY     = "Select a row for details. Only the Buy button purchases items.",
}

addon.currentState = addon.STATES.NEED_PROF_SYNC
addon.activeTasks = {}
addon.scanQueue = {}
addon.eventHandlers = {}
addon.unsupportedEvents = {}
addon.callbacks = {}

-- Utility: Print to chat
function addon:Print(msg)
    local prefix = "|cff00ccff[KwikCraft]|r "
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage(prefix .. tostring(msg))
    else
        print(prefix .. tostring(msg))
    end
end

-- Only routine profession updates are optional. Keep trade and error messages intact.
function addon:SyncNotice(message)
    local record = KwikCraftDB.chars[self:GetCharKey()]
    if not (record and record.quietSync) then self:Print(message) end
end

-- Utility: Conditional debug logging
function addon:Debug(msg)
    if KwikCraftDB and KwikCraftDB.debug then
        local prefix = "|cff888888[KwikCraft:DBG]|r "
        if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
            DEFAULT_CHAT_FRAME:AddMessage(prefix .. tostring(msg))
        else
            print(prefix .. tostring(msg))
        end
    end
end

-- Utility: Get canonical Character-Realm key
function addon:GetCharKey()
    if self.identitySessionKey then return self.identitySessionKey end
    if self.identityAwaitingReload or self.identityNeedsChoice then return nil end
    local name = UnitName and UnitName("player")
    if type(name) ~= "string" or name == "" or name == "Unknown" then return nil end
    if type(KwikCraftIdentityDB) == "table" and KwikCraftIdentityDB.chooseAgain then return nil end
    if type(KwikCraftIdentityDB) == "table" and type(KwikCraftIdentityDB.key) == "string" then
        local key = KwikCraftIdentityDB.key
        if KwikCraftDB and type(KwikCraftDB.chars) == "table"
            and type(KwikCraftDB.chars[key]) == "table" then return key end
        return nil
    end
    local realm = GetRealmName and GetRealmName()
    if type(realm) ~= "string" or realm == "" then return nil end
    return name .. "-" .. realm
end

-- Gold the logged-in character may spend: what it carries above the reserve it always keeps.
-- Returns nil when the client cannot say; the second value is the reserve.
function addon:GetSpendableGold()
    local reserve = (self.CONFIG and self.CONFIG.GOLD_RESERVE) or 0
    if not GetMoney then
        return nil, reserve
    end
    return math.max(0, (GetMoney() or 0) - reserve), reserve
end

-- Utility: Color-coded Gold/Silver/Copper formatter
function addon:FormatGold(copper)
    if type(copper) ~= "number" then
        return "0|cffeda55fc|r"
    end
    local isNegative = copper < 0
    local absCopper = math.floor(math.abs(copper) + 0.5)
    local g = math.floor(absCopper / 10000)
    local s = math.floor((absCopper % 10000) / 100)
    local c = absCopper % 100

    local parts = {}
    if g > 0 then
        tinsert(parts, string.format("%d|cffffd700g|r", g))
        tinsert(parts, string.format("%02d|cffc7c7cfs|r", s))
        tinsert(parts, string.format("%02d|cffeda55fc|r", c))
    elseif s > 0 then
        tinsert(parts, string.format("%d|cffc7c7cfs|r", s))
        tinsert(parts, string.format("%02d|cffeda55fc|r", c))
    else
        tinsert(parts, string.format("%d|cffeda55fc|r", c))
    end

    local formatted = table.concat(parts, " ")
    if isNegative then
        return "|cffff4444-" .. formatted .. "|r"
    end
    return formatted
end

-- Utility: Extract numeric itemID from itemLink or item string
function addon:ExtractItemID(itemLink)
    if not itemLink then
        return nil
    end
    if type(itemLink) == "number" then
        return itemLink
    end
    if type(itemLink) ~= "string" then
        return nil
    end
    local idStr = strmatch(itemLink, "item:(%d+)")
    if not idStr then
        idStr = strmatch(itemLink, "^(%d+)$")
    end
    if idStr then
        return tonumber(idStr)
    end
    return nil
end

-- Utility: Query player's current bag inventory count for an itemID
function addon:GetBagItemCount(itemID)
    if not itemID or itemID <= 0 then
        return 0
    end
    if GetItemCount then
        return GetItemCount(itemID, false) or 0
    end
    if C_Item and C_Item.GetItemCount then
        return C_Item.GetItemCount(itemID) or 0
    end
    return 0
end

-- Utility: Look up static NPC vendor baseline price in copper (or nil if AH-only)
function addon:GetVendorPrice(itemID)
    if not itemID or not self.CONFIG or not self.CONFIG.VENDOR_PRICES then
        return nil
    end
    return self.CONFIG.VENDOR_PRICES[itemID]
end

-- What a vendor pays for one of an item, in copper (nil when nothing or not known yet).
-- Item data that has loaded is kept, so each item is asked about once.
function addon:GetVendorSellPrice(itemID)
    if not itemID or itemID <= 0 then
        return nil
    end
    self:InitDB()
    local cached = KwikCraftDB.vendorSell[itemID]
    if cached == nil and GetItemInfo then
        local ok, name, _, _, _, _, _, _, _, _, _, sellPrice = pcall(GetItemInfo, itemID)
        if ok and name then
            cached = (type(sellPrice) == "number" and sellPrice > 0) and sellPrice or 0
            KwikCraftDB.vendorSell[itemID] = cached
        end
    end
    if cached and cached > 0 then
        return cached
    end
    return nil
end

-- Item bind type from WoW's item info (14th return), cached once loaded.
function addon:GetItemBindType(itemID)
    if not itemID or itemID <= 0 then
        return nil
    end
    self:InitDB()
    local cached = KwikCraftDB.itemBind[itemID]
    if type(cached) == "number" then
        return cached
    end
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if getInfo then
        local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(getInfo, itemID)
        if ok and name and type(bindType) == "number" then
            KwikCraftDB.itemBind[itemID] = bindType
            return bindType
        end
    end
    return nil
end

-- True when an item binds on pickup/quest/account and cannot be posted on the auction house.
function addon:IsSoulboundItem(itemID, recipe)
    local bindType = self:GetItemBindType(itemID)
    if type(bindType) ~= "number" and type(recipe) == "table" then
        if recipe.isSoulbound == true then
            return true
        end
        if type(recipe.bindType) == "number" then
            bindType = recipe.bindType
        end
    end
    if type(bindType) ~= "number" then
        return false
    end
    local b = Enum and Enum.ItemBind
    return bindType == (b and b.OnAcquire or 1)
        or bindType == (b and b.Quest or 4)
        or bindType == (b and b.ToWoWAccount or 7)
        or bindType == (b and b.ToBnetAccount or 8)
        or bindType == (b and b.ToBnetAccountUntilEquipped or 9)
end

-- Utility: Locate first bag/slot containing itemID for C_AuctionHouse posting
function addon:FindBagItemLocation(itemID)
    if not itemID or itemID <= 0 then
        return nil
    end
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getSlotItemID = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
    if getNumSlots and getSlotItemID then
        for bag = 0, 4 do
            local numSlots = getNumSlots(bag) or 0
            for slot = 1, numSlots do
                if getSlotItemID(bag, slot) == itemID then
                    if ItemLocation and ItemLocation.CreateFromBagAndSlot then
                        return ItemLocation:CreateFromBagAndSlot(bag, slot)
                    end
                    return { bagID = bag, slotIndex = slot }
                end
            end
        end
    end
    if self:GetBagItemCount(itemID) > 0 then
        if ItemLocation and ItemLocation.CreateFromBagAndSlot then
            return ItemLocation:CreateFromBagAndSlot(0, 1)
        end
        return { bagID = 0, slotIndex = 1 }
    end
    return nil
end

-- SavedVariables Initialization
function addon:InitDB()
    if not self.identityReady then return false end
    if type(KwikCraftDB) ~= "table" then
        KwikCraftDB = {}
    end
    if type(KwikCraftDB.chars) ~= "table" then
        KwikCraftDB.chars = {}
    end
    if type(KwikCraftDB.ledger) ~= "table" then
        KwikCraftDB.ledger = { spent = 0, posted = 0, purchases = 0, posts = 0 }
    end
    if type(KwikCraftDB.trainerRecipes) ~= "table" then
        KwikCraftDB.trainerRecipes = {}
    end
    if type(KwikCraftDB.watchlist) ~= "table" then
        KwikCraftDB.watchlist = {}
    end
    if type(KwikCraftDB.resale) ~= "table" then
        KwikCraftDB.resale = {}
    end
    if type(KwikCraftDB.vendorSell) ~= "table" then
        KwikCraftDB.vendorSell = {}
    end
    if type(KwikCraftDB.itemBind) ~= "table" then
        KwikCraftDB.itemBind = {}
    end
    for _, field in ipairs({ "sales", "mailSeen", "postedNames", "deposits" }) do
        if type(KwikCraftDB[field]) ~= "table" then
            KwikCraftDB[field] = {}
        end
    end
    self.refPriceCache = self.refPriceCache or {}
    if KwikCraftDB.debug == nil then
        KwikCraftDB.debug = false
    end
    if KwikCraftDB.includeAlts == nil then
        KwikCraftDB.includeAlts = false
    end

    local charKey = self:GetCharKey()
    if type(KwikCraftDB.chars[charKey]) ~= "table" then
        KwikCraftDB.chars[charKey] = { professions = {}, guide = true, introduceGuide = true }
    elseif type(KwikCraftDB.chars[charKey].professions) ~= "table" then
        KwikCraftDB.chars[charKey].professions = {}
    end
end

-- Forever does not report the house. A character preference labels new
-- visits only; never infer a house from unscoped historical data.
local marketFields = { "prices", "priceHistory", "competitors", "ownedAuctions", "deposits", "trackedPosts" }
local unavailableMarket = {}
for _, field in ipairs(marketFields) do unavailableMarket[field] = {} end

function addon:GetMarketKind()
    return self.auctionVisit and self.auctionVisit.kind
end

function addon:GetMarketData()
    local kind = self:GetMarketKind()
    if not kind or not self.identityReady or not KwikCraftDB then return unavailableMarket end
    local key = self:GetCharKey()
    if not key then return unavailableMarket end
    local db = KwikCraftDB
    if type(db.markets) ~= "table" then db.markets = {} end
    if type(db.markets[key]) ~= "table" then db.markets[key] = {} end
    local markets = db.markets[key]
    if type(markets[kind]) ~= "table" then markets[kind] = {} end
    local data = markets[kind]
    for _, field in ipairs(marketFields) do
        if type(data[field]) ~= "table" then data[field] = {} end
    end
    return data
end

function addon:GetMarketNetMultiplier()
    local cfg = self.CONFIG or {}
    if self:GetMarketKind() == "blackwater" then return cfg.BLACKWATER_AH_NET_MULT or 0.85 end
    -- When no house is picked, there are no AH prices or executable AH cards.
    return cfg.AH_NET_MULT or 0.95
end

function addon:GetMarketLabel()
    local kind = self:GetMarketKind()
    if not kind then return "AH market not selected" end
    return string.format("%s AH (%d%% cut est.)", kind == "blackwater" and "Blackwater" or "Faction",
        math.floor((1 - self:GetMarketNetMultiplier()) * 100 + 0.5))
end

function addon:GetMarketDefault()
    local chars = KwikCraftDB and KwikCraftDB.chars
    local record = chars and chars[self:GetCharKey()]
    local preference = record and record.marketDefault
    if preference == "blackwater" or preference == "ask" then return preference end
    return "faction"
end

function addon:MarketLocked()
    return (self.auctionVisit and self.auctionVisit.locked) or self:HasPendingTransaction()
        or self.currentState == self.STATES.SCANNING_BATCH or self:GetRemainingBatchCount() > 0
        or (self.activeInspectTask and self.activeInspectTask.isVerifying)
end

function addon:SelectAuctionMarket(kind)
    if not self.identityReady or not self.auctionVisit then
        self:Print("Open the auction house before selecting a market.")
        return false
    end
    if kind ~= "faction" and kind ~= "blackwater" then return false end
    if self:GetMarketKind() == kind then return true end
    if self:GetMarketKind() and self:MarketLocked() then
        self:Print("This visit is locked to " .. self:GetMarketLabel() .. "; close and reopen to change it.")
        return false
    end
    -- Never mutate a visit already referenced by a task or listing receipt.
    self.auctionVisit = { kind = kind }
    self:ResetCardStages(nil)
    self:InitDB()
    wipe(self:GetMarketData().ownedAuctions) -- only owned listings read in this visit may drive cards
    wipe(self.refPriceCache)
    self:EvaluateTasks()
    self:RefreshWorkflowState()
    return true
end

function addon:RequireAuctionMarket(task)
    if not self.identityReady then return false end
    if not self:GetMarketKind() then
        self:Print("Choose Faction AH or Blackwater for this visit before using KwikCraft's auction actions.")
        return false
    end
    local origin = task and (task.ownedParent or task).marketVisit
    if origin and origin ~= self.auctionVisit then
        self:Print("This card is from a previous auction visit. Choose a current card.")
        return false
    end
    return true
end

-- Utility: Short character name from a Name-Realm key
function addon:ShortCharName(charKey)
    if type(charKey) ~= "string" then
        return "Unknown"
    end
    return strmatch(charKey, "^([^%-]+)") or charKey
end

-- Record profession ranks from the skill list so requirement checks work before any
-- profession window has been opened on this character.
-- Returns how many skills were recorded; addon.skillSyncNote says which source answered.
local function ReadSkillLines(skills)
    if not GetNumSkillLines or not GetSkillLineInfo then
        return 0, "skill list API missing"
    end
    local okCount, numLines = pcall(GetNumSkillLines)
    numLines = okCount and tonumber(numLines) or 0
    local count = 0
    for i = 1, numLines do
        local ok, skillName, isHeader, _, skillRank, _, _, skillMaxRank = pcall(GetSkillLineInfo, i)
        if ok and skillName and not isHeader and type(skillRank) == "number" then
            skills[skillName] = { rank = skillRank, maxRank = skillMaxRank or 0 }
            count = count + 1
        end
    end
    if count == 0 then
        return 0, "skill list empty"
    end
    return count, "skill list"
end

-- Newer clients list professions separately from the skill list
local function ReadProfessionList(skills)
    if not GetProfessions or not GetProfessionInfo then
        return 0
    end
    local okList, a, b, c, d, e = pcall(GetProfessions)
    if not okList then
        return 0
    end
    local count = 0
    local indices = { a, b, c, d, e }
    for i = 1, 5 do
        local index = indices[i]
        if index then
            local ok, name, _, rank, maxRank = pcall(GetProfessionInfo, index)
            if ok and name and type(rank) == "number" and not skills[name] then
                skills[name] = { rank = rank, maxRank = maxRank or 0 }
                count = count + 1
            end
        end
    end
    return count
end

function addon:SyncSkillLines()
    self:InitDB()
    local skills = {}
    local count, note = ReadSkillLines(skills)
    local profCount = ReadProfessionList(skills)
    if profCount > 0 and count == 0 then
        note = "profession list"
    end
    count = count + profCount
    self.skillSyncNote = note
    if count <= 0 then
        -- Skill data may not have loaded yet; keep whatever an earlier sync recorded
        return 0
    end
    local charData = KwikCraftDB.chars[self:GetCharKey()]
    charData.skills = skills
    charData.skillsAt = (GetServerTime and GetServerTime()) or time()
    return count
end

-- Best known rank for a profession on a character (nil when the character lacks it)
function addon:GetProfessionRank(charKey, profName)
    local charData = KwikCraftDB and KwikCraftDB.chars and KwikCraftDB.chars[charKey]
    if not charData or not profName then
        return nil
    end
    local best = nil
    local prof = charData.professions and charData.professions[profName]
    if prof and type(prof.curRank) == "number" and prof.curRank > 0 then
        best = prof.curRank
    end
    local skill = charData.skills and charData.skills[profName]
    if skill and type(skill.rank) == "number" and skill.rank > 0 and (not best or skill.rank > best) then
        best = skill.rank
    end
    return best
end

-- Characters eligible for task ownership: current first, then alts when includeAlts is on
function addon:GetCandidateCharKeys()
    local currentCharKey = self:GetCharKey()
    local keys = { currentCharKey }
    if KwikCraftDB and KwikCraftDB.includeAlts and KwikCraftDB.chars then
        local others = {}
        for charKey in pairs(KwikCraftDB.chars) do
            if charKey ~= currentCharKey then
                tinsert(others, charKey)
            end
        end
        table.sort(others)
        for i = 1, #others do
            tinsert(keys, others[i])
        end
    end
    return keys
end

-- Find the first eligible character meeting a profession requirement.
-- req = { prof = "Mining", rank = 125 }; nil req means anyone can do it.
-- When the character's profession window has been synced, a learned recipe producing
-- learnedOutputID is authoritative; otherwise the rank threshold is used as a fallback.
function addon:FindQualifiedChar(req, learnedOutputID)
    local candidates = self:GetCandidateCharKeys()
    if not req or not req.prof then
        return candidates[1]
    end
    for i = 1, #candidates do
        local charKey = candidates[i]
        local charData = KwikCraftDB.chars[charKey]
        local prof = charData and charData.professions and charData.professions[req.prof]
        local hasRecipeCache = prof and prof.recipes and next(prof.recipes) ~= nil
        if learnedOutputID and hasRecipeCache then
            if prof.recipes[learnedOutputID] then
                return charKey
            end
        else
            local rank = self:GetProfessionRank(charKey, req.prof)
            if rank and rank >= (req.rank or 1) then
                return charKey
            end
        end
    end
    return nil
end

-- Check if the current character (or account when includeAlts is active) has cached recipes
function addon:HasCachedProfessions()
    if not KwikCraftDB or not KwikCraftDB.chars then
        return false
    end
    if KwikCraftDB.includeAlts then
        for _, charData in pairs(KwikCraftDB.chars) do
            if charData and charData.professions then
                for _, prof in pairs(charData.professions) do
                    if prof.recipes and next(prof.recipes) ~= nil then
                        return true
                    end
                end
            end
        end
        return false
    end
    local charKey = self:GetCharKey()
    local charData = KwikCraftDB.chars[charKey]
    if charData and charData.professions then
        for _, prof in pairs(charData.professions) do
            if prof.recipes and next(prof.recipes) ~= nil then
                return true
            end
        end
    end
    return false
end

-- Toggle Cross-Alt Profession Queueing mode
function addon:ToggleIncludeAlts()
    self:InitDB()
    if self:HasPendingTransaction() or KwikCraftDB.uncertainPurchase or self:GetRemainingBatchCount() > 0
        or self.currentState == self.STATES.SCANNING_BATCH
        or (self.activeInspectTask and self.activeInspectTask.isVerifying)
        or (self.directorFrame and self.directorFrame.selectedTask) then
        return nil, "Finish the scan or trade and close any listing check first."
    end
    KwikCraftDB.includeAlts = not KwikCraftDB.includeAlts
    if self.EvaluateTasks and self:GetPricedItemCount() > 0 then
        self:EvaluateTasks()
    end
    self:RefreshWorkflowState()
    self:FireCallback("TASKS_UPDATED")
    return KwikCraftDB.includeAlts
end

-- Check if we have any cached AH baseline prices
function addon:GetPricedItemCount()
    local fresh = self:GetPriceFreshnessSummary()
    return fresh
end

-- Human-readable age for a price ("just now", "12m", "3h", "2d")
function addon:FormatAge(seconds)
    if not seconds then
        return "unknown age"
    end
    if seconds < 60 then
        return "just now"
    elseif seconds < 3600 then
        return string.format("%dm", math.floor(seconds / 60))
    elseif seconds < 86400 then
        return string.format("%dh", math.floor(seconds / 3600))
    end
    return string.format("%dd", math.floor(seconds / 86400))
end

-- Count this addon's own scanned prices: usable now, too old to act on, and the oldest usable age
function addon:GetPriceFreshnessSummary()
    local now = (GetServerTime and GetServerTime()) or time()
    local staleAfter = (self.CONFIG and self.CONFIG.PRICE_STALE_SECONDS) or 3600
    local fresh, stale, oldest = 0, 0, 0
    for _, entry in pairs(self:GetMarketData().prices) do
        if entry.minPrice and entry.minPrice > 0 then
            local age = entry.timestamp and (now - entry.timestamp) or nil
            if age and age <= staleAfter then
                fresh = fresh + 1
                if age > oldest then
                    oldest = age
                end
            else
                stale = stale + 1
            end
        end
    end
    return fresh, stale, oldest
end

-- Optional Syndicator inventory tracking; nil when it is missing or still loading its data
local function SyndicatorAPI()
    local api = Syndicator and Syndicator.API
    if type(api) ~= "table" then
        return nil
    end
    if api.IsReady then
        local ok, ready = pcall(api.IsReady)
        if not ok or not ready then
            return nil
        end
    end
    return api
end

-- Syndicator's "Name-Realm" for the logged-in character, or nil when it cannot say
local function SyndicatorCurrentCharacter(api)
    if not api.GetCurrentCharacter then
        return nil
    end
    local ok, name = pcall(api.GetCurrentCharacter)
    return ok and type(name) == "string" and name or nil
end

local STOCK_PLACES_MINE = { "bank", "mail" }
local STOCK_PLACES_ALT = { "bags", "bank", "mail" }

-- Units of an item the account holds outside the logged-in character's bags, by Syndicator: this
-- character's bank and mail, and other same-faction characters' bags, bank and mail. Guild banks
-- are left out. Returns the total and a list of { who, where, qty }, largest first; 0 and an
-- empty list without Syndicator.
function addon:GetStockElsewhere(itemID)
    local api = SyndicatorAPI()
    if not api or not api.GetInventoryInfoByItemID or not itemID then
        return 0, {}
    end
    local ok, info = pcall(api.GetInventoryInfoByItemID, itemID, true, true)
    if not ok or type(info) ~= "table" or type(info.characters) ~= "table" then
        return 0, {}
    end
    local current = SyndicatorCurrentCharacter(api)
    local myName = UnitName and UnitName("player")
    local list, total = {}, 0
    for _, entry in ipairs(info.characters) do
        if type(entry) == "table" and entry.character then
            local realm = entry.realmNormalized
            local full = tostring(entry.character) .. ((realm and realm ~= "") and ("-" .. realm) or "")
            local isMe
            if current then
                isMe = (full == current)
            else
                isMe = (entry.character == myName)
            end
            local places = isMe and STOCK_PLACES_MINE or STOCK_PLACES_ALT
            for i = 1, #places do
                local qty = tonumber(entry[places[i]]) or 0
                if qty > 0 then
                    tinsert(list, { who = isMe and "you" or tostring(entry.character), where = places[i], qty = qty })
                    total = total + qty
                end
            end
        end
    end
    table.sort(list, function(a, b)
        if a.qty ~= b.qty then
            return a.qty > b.qty
        end
        return (a.who .. a.where) < (b.who .. b.where)
    end)
    return total, list
end

-- "12 in Tilda's bank, 4 in your mail": the first few places an item is held
function addon:DescribeStockPlaces(list, maxPlaces)
    local parts = {}
    for i = 1, math.min(#(list or {}), maxPlaces or 3) do
        local place = list[i]
        local owner = place.who == "you" and "your" or (place.who .. "'s")
        tinsert(parts, string.format("%d in %s %s", place.qty, owner, place.where))
    end
    if #(list or {}) > (maxPlaces or 3) then
        tinsert(parts, "and more")
    end
    return table.concat(parts, ", ")
end

-- Units of an item other characters of this faction and realm have listed and that have not yet
-- run out, by Syndicator. Their prices are not tracked, so an undercut alt listing still counts.
-- The logged-in character's own listings come from its scan (KwikCraftDB.ownedAuctions).
function addon:GetAltListedQuantity(itemID)
    local api = SyndicatorAPI()
    if not api or not itemID or not api.GetAllCharacters or not api.GetByCharacterFullName then
        return 0
    end
    local current = SyndicatorCurrentCharacter(api)
    local okAll, names = pcall(api.GetAllCharacters)
    if not current or not okAll or type(names) ~= "table" then
        return 0
    end
    local realm = strmatch(current, "%-([^%-]+)$")
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    -- Syndicator dates listings with the local clock; the server's is the same epoch
    local now = (GetServerTime and GetServerTime()) or time()
    local total = 0
    for _, name in ipairs(names) do
        if name ~= current and (not realm or strmatch(name, "%-([^%-]+)$") == realm) then
            local ok, data = pcall(api.GetByCharacterFullName, name)
            local details = ok and type(data) == "table" and type(data.details) == "table" and data.details or {}
            local hidden = type(details.show) == "table" and details.show.inventory == false
            local otherFaction = faction and details.faction and details.faction ~= faction
            if ok and type(data) == "table" and type(data.auctions) == "table" and not hidden and not otherFaction then
                for _, item in ipairs(data.auctions) do
                    -- Listings without an expiry cannot be told from ones that have run out
                    if type(item) == "table" and item.itemID == itemID
                        and (tonumber(item.expirationTime) or 0) > now then
                        total = total + (tonumber(item.itemCount) or 0)
                    end
                end
            end
        end
    end
    return total
end

-- Where a price comes from and whether it is recent enough to act on.
-- A fresh scan price of 0 means no listings in the selected market.
function addon:GetPriceInfo(itemID)
    if not itemID then
        return nil
    end
    local entry = self:GetMarketData().prices[itemID]
    if entry and entry.timestamp then
        local now = (GetServerTime and GetServerTime()) or time()
        local staleAfter = (self.CONFIG and self.CONFIG.PRICE_STALE_SECONDS) or 3600
        local age = math.max(0, now - entry.timestamp)
        return {
            price = entry.minPrice or 0,
            quantity = entry.totalQuantity or 0,
            age = age,
            source = "scan",
            fresh = (age <= staleAfter),
            matchedBrowseBatch = entry.matchedBrowseBatch == true,
        }
    end
    return nil
end

-- Mastercraft 2.1.1 groups numbered Forever realms by region/ruleset and faction.
-- Its book has no venue, so keep this reader out of GetPriceInfo and the evaluator.
local MASTERCRAFT_REGIONS = { eu = "eu", us = "us", na = "us", kr = "kr", tw = "tw", cn = "cn" }
local MASTERCRAFT_RULESETS = {
    [""] = "normal", normal = "normal", pve = "normal", pvp = "pvp", rp = "roleplay", roleplay = "roleplay",
    rppvp = "roleplay-pvp", ["rp pvp"] = "roleplay-pvp", ["rp-pvp"] = "roleplay-pvp",
    ["roleplay pvp"] = "roleplay-pvp", ["roleplay-pvp"] = "roleplay-pvp", hc = "hardcore", hardcore = "hardcore",
}

local function ReadableText(value)
    return type(value) == "string" and not (issecretvalue and issecretvalue(value)) and value ~= ""
end

local function PositiveInteger(value)
    return type(value) == "number" and not (issecretvalue and issecretvalue(value))
        and value > 0 and value < math.huge and value == math.floor(value)
end

-- Display only. No price record, scan timestamp, or auction task is created here.
addon.previewRules = { pve = "PvE", pvp = "PvP", rp = "RP", rppvp = "RP-PvP" }
addon.previewLifetime = 7 * 86400
local previewRulesets = { normal = "pve", pvp = "pvp", roleplay = "rp", ["roleplay-pvp"] = "rppvp" }
local previewRegions = { [1] = "us", [3] = "eu" }

function addon:GetPreviewBook()
    if not self.identityReady then return nil end
    local record = KwikCraftDB.chars[self:GetCharKey()]
    local choice = record and record.previewMarket
    if choice == "off" then return nil, "Estimates off" end
    local code = GetCurrentRegion and GetCurrentRegion()
    local region = PositiveInteger(code) and previewRegions[code] or nil
    if PositiveInteger(code) and not region then return nil, "Region not supported" end
    -- Some clients expose a numbered label, some just the ruleset, some neither.
    -- Never key on the number, the saved character name, or a blank PvE suffix.
    local label = GetRealmName and GetRealmName()
    local text = ReadableText(label) and label:lower() or ""
    local token, suffix = text:match("%f[%a](%a%a)%d*%s+realm%s+%d+%s*(.-)%s*$")
    local detected = token and MASTERCRAFT_REGIONS[token]
    if detected and region and detected ~= region then return nil, "Region mismatch" end
    region = region or detected
    local rule = (suffix or text):gsub("%s+", " ")
    local kind = rule ~= "" and MASTERCRAFT_RULESETS[rule]
    if kind == "hardcore" then return nil, "Ruleset not supported" end
    local ruleset = previewRulesets[kind]
    local key = choice or (region and ruleset and region .. "-" .. ruleset)
    if not key then return nil, "Choose region and ruleset", nil, "choose" end
    local book = self.marketPreviews and self.marketPreviews[key]
    if not book then return nil, "No matching snapshot" end
    local r, s = key:match("^(%a+)%-(%a+)$")
    if (region and r ~= region) or (ruleset and s ~= ruleset) then return nil, "Market mismatch" end
    local name = r:upper() .. " " .. self.previewRules[s]
    local now = (GetServerTime and GetServerTime()) or time()
    if not PositiveInteger(book.ts) or not PositiveInteger(now) or book.ts > now then
        return nil, name .. ": check clock"
    end
    local age = now - book.ts
    if age >= self.previewLifetime then return nil, name .. ": snapshot expired" end
    return book, name, age
end

function addon:GetMarketPreview(itemID)
    local market = self:GetMarketKind()
    if not market or not PositiveInteger(itemID) then return nil end
    local book, name, age = self:GetPreviewBook()
    if not book then return nil end
    local house = market == "blackwater" and "Blackwater" or nil
    if market == "faction" then
        house = UnitFactionGroup and UnitFactionGroup("player")
        if not ReadableText(house) or (house ~= "Alliance" and house ~= "Horde") then return nil end
    end
    local prices = house and book[house:lower()]
    local value = prices and prices[itemID]
    if not PositiveInteger(value) then return nil end
    local scan = self:GetPriceInfo(itemID)
    if scan and (scan.fresh or scan.age <= age) then return nil end -- even a confirmed empty result
    return value, name .. " / " .. house, age
end

function addon:GetMastercraftReference(itemID)
    local db = MastercraftDB
    if not PositiveInteger(itemID) or type(db) ~= "table" or db.pricesUnitFixed ~= true
        or type(db.prices) ~= "table" then return nil end
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    if not ReadableText(faction) or (faction ~= "Alliance" and faction ~= "Horde") then return nil end
    local realm = GetRealmName and GetRealmName()
    if not ReadableText(realm) then
        local guid = UnitGUID and UnitGUID("player")
        local sid = ReadableText(guid) and guid:match("^Player%-(%d+)%-%x+$")
        realm = sid and type(db.serverBySid) == "table" and db.serverBySid[sid]
        if not ReadableText(realm) then return nil end
    end
    local region, suffix = realm:lower():match("%f[%a](%a%a)%d*%s+realm%s+%d+%s*(.-)%s*$")
    if region and MASTERCRAFT_REGIONS[region] then
        local ruleset = MASTERCRAFT_RULESETS[suffix:gsub("%s+", " ")]
        if not ruleset then return nil end
        realm = MASTERCRAFT_REGIONS[region] .. "-" .. ruleset
    end
    local book = db.prices[realm .. "-" .. faction]
    local row = type(book) == "table" and type(book.items) == "table" and book.items[itemID]
    if type(row) ~= "table" or not PositiveInteger(row.p) or not PositiveInteger(row.t)
        or (row.gone ~= nil and type(row.gone) ~= "boolean") then return nil end
    local now = (GetServerTime and GetServerTime()) or time()
    if not PositiveInteger(now) or row.t > now then return nil end
    return { price = row.p, age = now - row.t, gone = row.gone == true }
end

function addon:FormatMastercraftReference(itemID)
    local info = self:GetMastercraftReference(itemID)
    if not info then return nil end
    return string.format("Mastercraft reference: %s each (last seen %s; house unknown%s).",
        self:FormatGold(info.price), self:FormatAge(info.age),
        info.gone and "; not listed in Mastercraft's last check" or "")
end

-- Record a price sample into the rolling ring buffer for an itemID
function addon:RecordPriceSample(itemID, unitPrice, timestamp)
    if not itemID or itemID <= 0 or not unitPrice or unitPrice <= 0 then
        return
    end
    if not self:GetMarketKind() then return end
    self:InitDB()
    local hist = self:GetMarketData().priceHistory[itemID]
    if type(hist) ~= "table" then
        hist = {}
        self:GetMarketData().priceHistory[itemID] = hist
    end
    local maxSamples = (self.CONFIG and self.CONFIG.MAX_PRICE_HISTORY_SAMPLES) or 30
    local window = (self.CONFIG and self.CONFIG.HISTORY_SAMPLE_WINDOW) or 21600
    local now = timestamp or (GetServerTime and GetServerTime()) or time()
    -- One sample per visit to the market: repeated looks keep the lowest price seen
    local last = hist[#hist]
    if last and (now - (last.ts or 0)) < window then
        if unitPrice < last.price then
            last.price = unitPrice
            if self.refPriceCache then
                self.refPriceCache[itemID] = nil
            end
        end
        return
    end
    tinsert(hist, { price = unitPrice, ts = now })
    while #hist > maxSamples do
        tremove(hist, 1)
    end
    if self.refPriceCache then
        self.refPriceCache[itemID] = nil
    end
end

-- Merge history samples taken within one sampling window into a single lowest-price sample
function addon:CompactPriceHistory()
    if not self:GetMarketKind() then return end
    local history = self:GetMarketData().priceHistory
    if self.refPriceCache then
        wipe(self.refPriceCache)
    end
    local window = (self.CONFIG and self.CONFIG.HISTORY_SAMPLE_WINDOW) or 21600
    for itemID, hist in pairs(history) do
        local compact = {}
        if type(hist) == "table" then
            for i = 1, #hist do
                local sample = hist[i]
                if type(sample) == "table" and sample.price and sample.price > 0 and sample.ts then
                    local last = compact[#compact]
                    if last and (sample.ts - last.ts) < window then
                        if sample.price < last.price then
                            last.price = sample.price
                        end
                    else
                        tinsert(compact, { price = sample.price, ts = sample.ts })
                    end
                end
            end
        end
        history[itemID] = compact
    end
end

local function Median(vals)
    local n = #vals
    table.sort(vals)
    local mid = math.floor((n + 1) / 2)
    if (n % 2) == 1 then
        return vals[mid]
    end
    return math.floor((vals[mid] + vals[mid + 1]) / 2 + 0.5)
end

-- What an item has usually cost, judged only from this addon's own earlier scans.
-- The sample belonging to the current price is left out, so a cheap listing cannot pull
-- its own reference down. usable is false when the history is too short, too recent or
-- too erratic to call anything a bargain; reason then says why.
function addon:GetReferencePrice(itemID)
    local hist = itemID and self:GetMarketData().priceHistory[itemID]
    if type(hist) ~= "table" or #hist == 0 then
        return nil
    end
    local cfg = self.CONFIG or {}
    local window = cfg.HISTORY_SAMPLE_WINDOW or 21600
    local entry = self:GetMarketData().prices[itemID]
    local count = #hist
    if entry and entry.timestamp and (entry.timestamp - (hist[count].ts or 0)) < window then
        count = count - 1
    end
    if count <= 0 then
        return nil
    end
    local minSamples = cfg.SNIPE_MIN_SAMPLES or 5
    local minSpan = cfg.SNIPE_MIN_SPAN_SECONDS or 172800
    local maxSpread = cfg.SNIPE_MAX_SPREAD or 0.35
    local firstSample = hist[1]
    local lastSample = hist[count]
    local asOf = entry and entry.timestamp or lastSample.ts
    local recentEnough = count >= 3 and asOf - hist[count - 2].ts <= 7 * 86400 and asOf >= lastSample.ts
    local cache = self.refPriceCache
    if not cache then
        cache = {}
        self.refPriceCache = cache
    end
    local cached = cache[itemID]
    if cached and cached.hist == hist and cached.count == count
        and cached.firstTs == firstSample.ts and cached.lastTs == lastSample.ts
        and cached.lastPrice == lastSample.price
        and cached.recentEnough == recentEnough
        and cached.minSamples == minSamples and cached.minSpan == minSpan
        and cached.maxSpread == maxSpread then
        return cached.ref
    end
    local vals = {}
    for i = 1, count do
        tinsert(vals, hist[i].price)
    end
    local median = Median(vals)
    local deviations = {}
    for i = 1, #vals do
        deviations[i] = math.abs(vals[i] - median)
    end
    local ref = {
        price = median,
        samples = #vals,
        span = lastSample.ts - firstSample.ts,
        spread = Median(deviations) / median,
        usable = false,
    }
    ref.trend = "insufficient evidence"
    if recentEnough then
        ref.recent = Median({ hist[count - 2].price, hist[count - 1].price, lastSample.price })
        ref.trend = ref.recent * 5 <= median * 4 and "falling"
            or ref.recent * 5 >= median * 6 and "rising" or "stable"
        -- A lower plateau can support a bargain; a moving floor cannot. Exclude the
        -- current quote, so one genuinely cheap listing isn't its own veto.
        local a, b, c = hist[count - 2].price, hist[count - 1].price, lastSample.price
        ref.sliding = (ref.trend == "falling" and math.min(a, b, c) * 10 < math.max(a, b, c) * 9)
            or (a > b and b > c and (ref.trend == "falling" or c * 100 <= a * 85))
        ref.exit = math.min(median, ref.recent)
    end
    if ref.samples < minSamples then
        ref.reason = "few samples"
    elseif ref.span < minSpan then
        ref.reason = "short history"
    elseif ref.spread > maxSpread then
        ref.reason = "erratic price"
    else
        ref.usable = true
        local strong = ref.samples >= minSamples * 2 and ref.span >= minSpan * 2 and ref.spread <= maxSpread / 2
        ref.confidence = strong and ref.trend == "stable" and "high" or "medium"
    end
    cache[itemID] = {
        hist = hist,
        count = count,
        firstTs = firstSample.ts,
        lastTs = lastSample.ts,
        lastPrice = lastSample.price,
        recentEnough = recentEnough,
        minSamples = minSamples,
        minSpan = minSpan,
        maxSpread = maxSpread,
        ref = ref,
    }
    return ref
end

-- Compute historical median unit price from rolling ring buffer (or nil if no samples)
function addon:FormatMarketTrend(itemID)
    if not self:GetMarketKind() then return end
    local ref = self:GetReferencePrice(itemID)
    if not ref then return "Local asks: insufficient evidence" end
    local trend = ref.usable and ref.trend or ("insufficient evidence: " .. ref.reason)
    if ref.usable and ref.sliding then trend = "falling; skip resale" end
    return string.format("Local asks: recent %s / historical %s (%s)",
        ref.recent and self:FormatGold(ref.recent) or "unknown", self:FormatGold(ref.price), trend)
end
function addon:GetHistoricalMedianPrice(itemID)
    if not itemID then
        return nil, 0
    end
    local hist = self:GetMarketData().priceHistory[itemID]
    if type(hist) ~= "table" or #hist == 0 then
        return nil, 0
    end
    local vals = {}
    for i = 1, #hist do
        if hist[i] and hist[i].price and hist[i].price > 0 then
            tinsert(vals, hist[i].price)
        end
    end
    local n = #vals
    if n == 0 then
        return nil, 0
    end
    return Median(vals), n
end

-- Stock bought to relist, kept per character until it is posted or leaves the bags
function addon:GetResaleHoldings()
    self:InitDB()
    local charKey = self:GetCharKey()
    if type(KwikCraftDB.resale[charKey]) ~= "table" then
        KwikCraftDB.resale[charKey] = {}
    end
    return KwikCraftDB.resale[charKey]
end

function addon:AddResaleHolding(itemID, qty, totalCost, targetUnitPrice, name, toVendor)
    if not itemID or not qty or qty <= 0 then
        return
    end
    local holdings = self:GetResaleHoldings()
    local holding = holdings[itemID]
    if not holding then
        holding = { qty = 0, cost = 0 }
        holdings[itemID] = holding
    end
    holding.qty = holding.qty + qty
    holding.cost = holding.cost + (totalCost or 0)
    if targetUnitPrice then
        holding.target = targetUnitPrice
        holding.targetMarket = self:GetMarketKind()
    end
    holding.name = name or holding.name
    -- Stock bought below what a vendor pays is sold to a vendor, not relisted
    if toVendor then
        holding.vendor = true
    end
    holding.boughtAt = (GetServerTime and GetServerTime()) or time()
    -- The new units arrive by mail, so the stock has to show up in bags again
    holding.seenInBags = nil
    -- An exit was accepted for the earlier lot at its own cost
    holding.exit = nil
end

-- A confirmed listing uses up that much of the stock held for resale
function addon:ConsumeResaleHolding(itemID, qty)
    local holdings = self:GetResaleHoldings()
    local holding = itemID and holdings[itemID]
    if not holding then
        return false
    end
    local unitCost = holding.cost / holding.qty
    holding.qty = holding.qty - (qty or 0)
    if holding.qty <= 0 then
        holdings[itemID] = nil
    else
        holding.cost = math.floor(unitCost * holding.qty + 0.5)
    end
    return true
end

-- Bag functions: C_Container on newer clients, the old globals otherwise
local function ContainerAPI()
    local c = C_Container
    return (c and c.GetContainerNumSlots) or GetContainerNumSlots,
        (c and c.GetContainerItemID) or GetContainerItemID,
        (c and c.GetContainerItemInfo) or GetContainerItemInfo,
        (c and c.UseContainerItem) or UseContainerItem
end

local function SlotStackCount(slotInfo, bag, slot)
    local ok, info, count = pcall(slotInfo, bag, slot)
    if not ok then
        return 0
    end
    if type(info) == "table" then
        return info.stackCount or 0
    end
    return count or 0
end

-- Held vendor-flip stock that can be sold from the bags, in item id order:
-- { itemID, name, qty, slots = { {bag, slot}, ... } }, plus the name of an item whose bought units
-- share a stack with the player's own, and the sell function. Nil when the bags cannot be read.
-- Stacks larger than what is held are left alone, so the player's own units are never sold.
local function SellableVendorStock(self)
    local numSlots, slotItem, slotInfo, use = ContainerAPI()
    if not numSlots or not slotItem or not slotInfo or not use then
        return nil
    end
    local holdings = self:GetResaleHoldings()
    local ids = {}
    for itemID, holding in pairs(holdings) do
        if holding.vendor and (holding.qty or 0) > 0 then
            tinsert(ids, itemID)
        end
    end
    table.sort(ids)
    local list, tooBig = {}, nil
    for i = 1, #ids do
        local itemID, holding = ids[i], holdings[ids[i]]
        local left, slots = holding.qty, {}
        for bag = 0, (NUM_BAG_SLOTS or 4) do
            for slot = 1, (numSlots(bag) or 0) do
                if slotItem(bag, slot) == itemID then
                    local count = SlotStackCount(slotInfo, bag, slot)
                    if count > 0 and count <= left then
                        tinsert(slots, { bag, slot })
                        left = left - count
                    elseif count > left then
                        tooBig = tooBig or holding.name or self:GetItemName(itemID)
                    end
                end
            end
        end
        if #slots > 0 then
            tinsert(list, { itemID = itemID, name = holding.name or self:GetItemName(itemID),
                qty = holding.qty - left, slots = slots })
        end
    end
    return list, tooBig, use
end

-- What the vendor step has left: units of held stock to sell, their vendor value, the name of
-- the next item to sell, the name of one that has to be sold by hand, and how many items to sell
function addon:GetSellableVendorStock()
    local list, tooBig = SellableVendorStock(self)
    if not list then
        return 0, 0, nil, nil, 0
    end
    local units, value = 0, 0
    for i = 1, #list do
        units = units + list[i].qty
        value = value + (self:GetVendorSellPrice(list[i].itemID) or 0) * list[i].qty
    end
    return units, value, list[1] and list[1].name, tooBig, #list
end

-- Next-step key at an open vendor: sell one item's held vendor-flip stock from the bags and
-- clear it from the holding.
function addon:SellHeldVendorStock()
    if not self.identityReady then return false end
    local list, tooBig, use = SellableVendorStock(self)
    if not list then
        self:Print("This client's bags cannot be read; sell the vendor stock by hand.")
        return false
    end
    local stock = list[1]
    if stock then
        for i = 1, #stock.slots do
            use(stock.slots[i][1], stock.slots[i][2])
        end
        local each = self:GetVendorSellPrice(stock.itemID) or 0
        self:ConsumeResaleHolding(stock.itemID, stock.qty)
        self:Print(string.format("Sold %dx [%s] to the vendor for about %s.", stock.qty, tostring(stock.name),
            self:FormatGold(each * stock.qty)))
        if self.EvaluateTasks then
            self:EvaluateTasks()
        end
        return true
    end
    if tooBig then
        self:Print(string.format("[%s] is stacked with units you had already; sell the bought ones by hand.",
            tostring(tooBig)))
    else
        self:Print("No vendor-flip stock in your bags to sell.")
    end
    return false
end

-- Drop holdings that were sold, used or posted some other way, and ones never collected.
-- Returns true when anything changed.
function addon:SyncResaleHoldings()
    local holdings = self:GetResaleHoldings()
    local now = (GetServerTime and GetServerTime()) or time()
    local maxHold = (self.CONFIG and self.CONFIG.RESALE_HOLD_SECONDS) or 604800
    local changed = false
    for itemID, holding in pairs(holdings) do
        local inBags = self:GetBagItemCount(itemID)
        if inBags > 0 then
            if not holding.seenInBags then
                holding.seenInBags = true
                changed = true
            end
            if inBags < holding.qty then
                -- Part of the stock is gone; keep the cost of what is left
                holding.cost = math.floor(holding.cost / holding.qty * inBags + 0.5)
                holding.qty = inBags
                changed = true
            end
        elseif holding.seenInBags or (now - (holding.boughtAt or now)) > maxHold then
            holdings[itemID] = nil
            changed = true
        end
    end
    return changed
end

-- Scans are too far apart to be the only look at the bags: stock collected and listed between two
-- of them would wait in the mail forever. Only a full lot counts, since it can arrive in parts.
function addon:NoteResaleArrivals()
    if not self.identityReady or not KwikCraftDB then return end
    for itemID, holding in pairs(self:GetResaleHoldings()) do
        if not holding.seenInBags and self:GetBagItemCount(itemID) >= holding.qty then
            holding.seenInBags = true
        end
    end
end

-- Turn "/kcraft watch" input (item id, shift-clicked link or exact name) into an item id
function addon:ResolveItemArg(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local id = tonumber(strmatch(text, "item:(%d+)") or strmatch(text, "^(%d+)$"))
    if not id and self.ResolveItemIDByName then
        id = self:ResolveItemIDByName(text)
    end
    return id
end

-- Older profession snapshots contain both "Item 123" and "Item #123".
function addon:IsItemLabel(name)
    return type(name) == "string" and name ~= "" and not name:match("^Item #?%d+$")
end

local function ReadName(fn, id)
    if not fn then return end
    local ok, name = pcall(fn, id)
    if ok and addon:IsItemLabel(name) then return name end
end

function addon:ClientItemName(id)
    if type(id) ~= "number" or id <= 0 then return end
    return ReadName(C_Item and C_Item.GetItemNameByID, id)
        or ReadName(C_Item and C_Item.GetItemInfo, id) or ReadName(GetItemInfo, id)
end

function addon:GetItemName(itemID)
    local name = self.itemNames and self.itemNames[itemID]
    if self:IsItemLabel(name) then return name end
    return self:ClientItemName(itemID) or ("Item #" .. tostring(itemID))
end

-- Record accounting ledger entry for reagent purchases or auction postings
-- BUY and POST are recorded only after the server confirms them. SOLD counts sale notices;
-- sale gold arrives by mail and is not tallied here.
function addon:RecordLedgerEvent(kind, copperAmount, qty, itemID, deposit)
    self:InitDB()
    local ledger = KwikCraftDB.ledger
    if kind == "SOLD" then
        ledger.sales = (ledger.sales or 0) + (qty or 1)
        return
    end
    if not copperAmount or copperAmount <= 0 then
        return
    end
    if kind == "BUY" then
        ledger.spent = (ledger.spent or 0) + copperAmount
        ledger.purchases = (ledger.purchases or 0) + (qty or 1)
    elseif kind == "POST" then
        ledger.posted = (ledger.posted or 0) + copperAmount
        ledger.posts = (ledger.posts or 0) + (qty or 1)
        if deposit and deposit > 0 then
            ledger.deposits = (ledger.deposits or 0) + deposit
        end
    end
    self:Debug(string.format("Ledger [%s]: +%s (itemID=%s, qty=%s)",
        tostring(kind), self:FormatGold(copperAmount), tostring(itemID), tostring(qty)))
end

function addon:IsLimitedRecipe(id, recipe)
    return self.CONFIG.COOLDOWN_RECIPES[id] ~= nil or (recipe and
        (recipe.limitedUse or (recipe.cooldownReadyAt or 0) > 0)) or false
end
-- Check active profession cooldowns across all characters in KwikCraftDB
function addon:GetCooldownSummary()
    self:InitDB()
    local now = (GetServerTime and GetServerTime()) or time()
    local readyList = {}
    local activeList = {}
    for charKey, charData in pairs(KwikCraftDB.chars) do
        local shortChar = strmatch(charKey, "^([^%-]+)") or charKey
        local cdMap = charData.cooldowns or {}
        if charData.professions then
            for profName, prof in pairs(charData.professions) do
                if prof.recipes then
                    for outputItemID, recipe in pairs(prof.recipes) do
                        local numID = tonumber(outputItemID)
                        local readyAt = (numID and cdMap[numID]) or recipe.cooldownReadyAt or 0
                        local hasCD = numID and (self:IsLimitedRecipe(numID, recipe) or readyAt > 0)
                        if hasCD then
                            if readyAt > now then
                                local remHours = math.ceil((readyAt - now) / 3600)
                                tinsert(activeList, string.format(
                                    "%s: %s (%dh left)", shortChar, recipe.name, remHours))
                            else
                                tinsert(readyList, string.format(
                                    "%s: %s (%s READY)", shortChar, recipe.name, profName))
                            end
                        end
                    end
                end
            end
        end
    end
    return readyList, activeList
end

-- State Machine Management
function addon:SetState(newState)
    if not self.STATES[newState] then
        return
    end
    local oldState = self.currentState
    self.currentState = newState
    self:Debug(string.format("State transition: %s -> %s", tostring(oldState), tostring(newState)))
    self:FireCallback("STATE_CHANGED", newState, oldState)
end

function addon:GetState()
    return self.currentState
end

function addon:GetBannerText()
    if self.auctionVisit and not self:GetMarketKind() then
        return "Choose the market for this visit. KwikCraft won't guess."
    end
    local state = self.currentState
    local template = self.STATE_BANNERS[state] or self.STATE_BANNERS.NEED_PROF_SYNC
    if state == self.STATES.SCANNING_BATCH then
        if self.scanNeedsMore then
            if C_AuctionHouse and C_AuctionHouse.RequestMoreBrowseResults then
                return "Partial results: click Load More or /kcraft skipscan."
            end
            return "Partial results cannot be continued here; /kcraft skipscan or close the auction house."
        end
        if self.scanUncertain then return "Unverified reply: retry or /kcraft skipscan; listings remain unknown." end
    end
    if state == self.STATES.SCAN_NEXT_BATCH then
        local remaining = (self.GetRemainingBatchCount and self:GetRemainingBatchCount()) or #self.scanQueue
        return string.format(template, remaining)
    end
    return template
end

function addon:RefreshWorkflowState()
    if self.currentState == self.STATES.SCANNING_BATCH then
        return
    end
    if self.scanQueue and #self.scanQueue > 0 then
        self:SetState(self.STATES.SCAN_NEXT_BATCH)
        return
    end
    if not self:HasCachedProfessions() then
        self:SetState(self.STATES.NEED_PROF_SYNC)
        return
    end
    if self.activeTasks and #self.activeTasks > 0 then
        self:SetState(self.STATES.TASKS_READY)
        return
    end
    self:SetState(self.STATES.READY_TO_SCAN)
end

-- Internal Pub/Sub Callback System
function addon:RegisterCallback(eventName, fn)
    if not self.callbacks[eventName] then
        self.callbacks[eventName] = {}
    end
    tinsert(self.callbacks[eventName], fn)
end

function addon:FireCallback(eventName, ...)
    local list = self.callbacks[eventName]
    if not list then
        return
    end
    for i = 1, #list do
        list[i](...)
    end
end

-- KwikCraft was ForeverTaskDirector before 1.2.1. When the old addon is still installed, copy what
-- KwikCraft doesn't have yet, switch the old one off and wait for a reload, so
-- the two never track or trade side by side. Existing KwikCraft data is never replaced.
local OLD_NAME = "ForeverTaskDirector"
local function CopyTable(source)
    local copy = {}
    for key, value in pairs(source) do copy[key] = type(value) == "table" and CopyTable(value) or value end
    return copy
end
local function ReplaceOldAddon()
    local api = C_AddOns
    if not api or not api.IsAddOnLoaded or not api.IsAddOnLoaded(OLD_NAME) then return end
    local old, oldIdentity = _G.ForeverTaskDB, _G.ForeverTaskIdentityDB
    if KwikCraftDB == nil and type(old) == "table" then
        KwikCraftDB = CopyTable(old)
        addon.copiedHistory = true
    end
    if KwikCraftIdentityDB == nil and type(oldIdentity) == "table" then
        KwikCraftIdentityDB = CopyTable(oldIdentity)
    end
    -- No character argument: that means everyone. The client wants a GUID there and ignores a name.
    if api.DisableAddOn then pcall(api.DisableAddOn, OLD_NAME) end
    addon.replacingOld, addon.identityAwaitingReload = true, true
end

-- WoW Event Dispatcher
local eventFrame = CreateFrame("Frame", "KwikCraftEventFrame")
addon.eventFrame = eventFrame

function addon:RegisterEvent(event, handler)
    if not self.eventHandlers[event] then
        -- Registering an event this client does not have raises an error; record it instead
        local ok = pcall(eventFrame.RegisterEvent, eventFrame, event)
        if not ok then
            self.unsupportedEvents[event] = true
            return false
        end
        self.eventHandlers[event] = {}
    end
    tinsert(self.eventHandlers[event], handler)
    return true
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" and (...) == addon.name then
        addon.identityAddonLoaded = true
        ReplaceOldAddon()
    end
    if not addon.identityReady then
        if not addon.identityAddonLoaded then return end
        if event == "AUCTION_HOUSE_CLOSED" and addon.HideIdentityPrompt then addon:HideIdentityPrompt() end
        if addon.identityAwaitingReload then
            if event == "PLAYER_LOGIN" and addon.replacingOld then
                addon:Print("KwikCraft replaces ForeverTaskDirector. "
                    .. (addon.copiedHistory and "Your history was copied. " or "")
                    .. "Type /reload to finish. Then disable ForeverTaskDirector for all characters in the AddOns list,"
                    .. " or delete its folder. You don't need it anymore, and new updates only come to KwikCraft.")
                addon:ShowIdentityPrompt()
            end
            if event == "AUCTION_HOUSE_SHOW" and addon.ShowIdentityPrompt then addon:ShowIdentityPrompt() end
            return
        end
        local key = addon:GetCharKey()
        if not key then
            if event == "PLAYER_LOGIN" then
                addon.identityNeedsChoice = true
                addon:Print("Character identity is not available. KwikCraft is paused; use /kcraft guide reset.")
                addon:ShowIdentityPrompt()
            end
            if event == "AUCTION_HOUSE_SHOW" and addon.ShowIdentityPrompt then addon:ShowIdentityPrompt() end
            return
        end
        addon.identitySessionKey = key
        addon.identityReady = true
        if event ~= "ADDON_LOADED" then
            local init = addon.eventHandlers.ADDON_LOADED or {}
            for i = 1, #init do init[i](addon, "ADDON_LOADED", addon.name) end
        end
    end
    local handlers = addon.eventHandlers[event]
    if handlers then
        for i = 1, #handlers do
            -- Keep a copy for /kcraft report, then let the client show the error as usual
            local ok, err = pcall(handlers[i], addon, event, ...)
            if not ok then
                if addon.RecordError then addon:RecordError(event, err) end
                if not geterrorhandler then error(err, 0) end
                geterrorhandler()(err)
            end
        end
    end
end)

-- ADDON_LOADED Handler
addon:RegisterEvent("ADDON_LOADED", function(self, _, loadedName)
    if loadedName ~= self.name then
        return
    end
    self:InitDB()
    if self:HasCachedProfessions() then
        self:SetState(self.STATES.READY_TO_SCAN)
        if self.EvaluateTasks and self:GetPricedItemCount() > 0 then
            self:EvaluateTasks()
        end
    else
        self:SetState(self.STATES.NEED_PROF_SYNC)
    end
end)

-- Slash Command Handler (/kcraft)
-- Review is read-only. A bag increase is a clue, not proof of delivery.
function addon:ReviewDeliveries(printRows)
    local all = KwikCraftDB and KwikCraftDB.pendingOwnedMail
    local own = all and all[self:GetCharKey()]
    local count = 0
    for id, entry in pairs(own or {}) do
        if type(id) == "number" and type(entry) == "table" and (tonumber(entry.qty) or 0) > 0 then
            count = count + 1
            if printRows then
                local bags = self:GetBagItemCount(id)
                local evidence = entry.seen and "seen in inbox" or "delivery not yet verified"
                local when = entry.purchasedAt and ("; bought " .. self:FormatAge(
                    math.max(0, ((GetServerTime and GetServerTime()) or time()) - entry.purchasedAt)) .. " ago") or ""
                local hint = ""
                if not entry.seen and entry.bagAtPurchase and bags >= entry.bagAtPurchase + entry.qty then
                    hint = " Bag increase matches; after checking, /kcraft mailchecked " .. id .. "."
                end
                self:Print(string.format("%s #%d: %dx tracked; %s%s; in bags: %d.%s "
                    .. "Only if already collected: /kcraft mailreviewed %d.",
                    self:GetItemName(id), id, entry.qty, evidence, when, bags, hint, id))
            end
        end
    end
    return count
end

function addon:IdentityRecords()
    local chars = type(KwikCraftDB) == "table" and KwikCraftDB.chars
    local keys = {}
    if type(chars) == "table" then
        for key, value in pairs(chars) do
            if type(key) == "string" and type(value) == "table" then tinsert(keys, key) end
        end
    end
    table.sort(keys)
    return keys, type(chars) == "table" and chars or {}
end

local function NewIdentity(self)
    local name = UnitName and UnitName("player")
    if type(name) ~= "string" or name == "" or name == "Unknown" then
        self:Print("Player name is unavailable; cannot create an identity yet.")
        return
    end
    if KwikCraftDB ~= nil and type(KwikCraftDB) ~= "table" then
        self:Print("Saved data is invalid; no identity was created.")
        return
    end
    local db = KwikCraftDB or {}
    if db.chars ~= nil and type(db.chars) ~= "table" then
        self:Print("Character data is invalid; no identity was created.")
        return
    end
    -- Avoid existing keys *and* references in legacy structures, including mail.
    local function contains(value, wanted, seen)
        if value == wanted then return true end
        if type(value) ~= "table" or seen[value] then return false end
        seen[value] = true
        for k, v in pairs(value) do
            if k == wanted or contains(v, wanted, seen) then return true end
        end
        return false
    end
    local n, key = 1
    repeat
        key = name .. "-KC-" .. n
        n = n + 1
    until not contains(db, key, {})
    db.chars = db.chars or {}
    db.chars[key] = { professions = {}, guide = true, introduceGuide = true }
    KwikCraftDB = db
    return key
end

-- Never retarget a running session or resolve a preview by its (mutable) list position.
function addon:ChooseIdentity(key, record, create, guided)
    if self.identityAwaitingReload or self.pendingIdentity then return end
    if not create then
        local _, chars = self:IdentityRecords()
        if not record or chars[key] ~= record then
            self:ShowIdentityPrompt()
            return "Records changed. Choose again."
        end
        if self.identityReady and key == self.identitySessionKey then
            KwikCraftIdentityDB = { key = key }
            self:HideIdentityPrompt()
            self:SetLedgerGuide(true)
            return
        end
    end
    if self.identityReady and (self:HasPendingTransaction() or self.currentState == self.STATES.SCANNING_BATCH
        or (self.activeInspectTask and self.activeInspectTask.isVerifying)) then
        return "Finish the auction operation before switching records."
    end
    if create then
        key = NewIdentity(self)
        if not key then return "Cannot create a record. See chat for details." end
    end
    if self.identityReady then
        self.pendingIdentity = { previous = KwikCraftIdentityDB }
    else
        self.identityAwaitingReload = true
    end
    KwikCraftIdentityDB = { key = key, startGuide = guided }
    self:Print("Selected " .. key .. ". /reload to activate; existing records were not moved.")
    if self.identityPrompt and self.identityPrompt:IsShown() then self:ShowIdentityPrompt() end
end

function addon:HandleSlashCommand(msg)
    local cmd = strlower(strmatch(msg or "", "^%s*(%S*)") or "")
    local rest = strmatch(msg or "", "^%s*%S+%s+(.-)%s*$") or ""

    if cmd == "price" then
        local itemID = rest:match("^%d+$") and tonumber(rest)
        if not PositiveInteger(itemID) then
            self:Print("Usage: /kcraft price <item ID>")
        else
            local trend = self:FormatMarketTrend(itemID)
            if trend then self:Print(trend) end
            local reference = self:FormatMastercraftReference(itemID)
            local value, name, age = self:GetMarketPreview(itemID)
            if value then
                self:Print(string.format("Item #%d: est. %s each (%s, %s old). Not live. Data by Umbral Market",
                    itemID, self:FormatGold(value), name, self:FormatAge(age)))
                self:Print("https://umbralmarket.com/forever/item/" .. itemID)
            end
            if reference or not value then
                self:Print("Item #" .. itemID .. ": " .. (reference or "No usable Mastercraft reference."))
            end
            if not value and self.identityReady and not self:GetPriceInfo(itemID) then
                local book, status = self:GetPreviewBook()
                if not self:GetMarketKind() then
                    self:Print("Open the auction house and choose a house for price previews.")
                elseif not book then
                    self:Print(status .. ". Check /kcraft config.")
                else
                    self:Print("No matching estimate. Scan for current listings.")
                end
            end
        end
        return
    end

    if (cmd == "guide" and rest == "reset") or (cmd == "identity" and self.pendingIdentity) then
        self:ShowIdentityPrompt()
        return
    end

    if self.identityReady and cmd == "identity" then
        if rest == "change" then
            KwikCraftIdentityDB = KwikCraftIdentityDB or {}
            KwikCraftIdentityDB.chooseAgain = true
            self:Print("Identity selection will be required after /reload. No records were changed.")
        else
            self:Print("Current character record: " .. self.identitySessionKey
                .. ". Use /kcraft identity change, then /reload to select a different record.")
        end
        return
    end

    if not self.identityReady then
        if cmd ~= "identity" then
            self:Print("KwikCraft is paused until character identity is selected: /kcraft identity")
            return
        end
        if self.identityAwaitingReload then
            self:Print("Identity saved; /reload before using KwikCraft.")
            return
        end
        local keys, chars = self:IdentityRecords()
        local index = tonumber(rest)
        if rest == "new" then
            self:ChooseIdentity(nil, nil, true)
        elseif index and index % 1 == 0 and keys[index] then
            self:ChooseIdentity(keys[index], chars[keys[index]])
        else
            self:Print("Select the record for THIS character with /kcraft identity <number>; then /reload.")
            self:Print("For a genuinely new character, use /kcraft identity new instead.")
            for i, key in ipairs(keys) do self:Print(i .. ": " .. key) end
            if #keys == 0 then self:Print("No existing character records were found; identity remains paused.") end
        end
        return
    end
    self:InitDB()

    if cmd == "config" or cmd == "settings" then
        self:ShowLedgerConfig()
    elseif cmd == "guide" then
        if rest ~= "" and rest ~= "off" and rest ~= "on" then
            self:Print("Use /kcraft guide, /kcraft guide reset or /kcraft guide off.")
            return
        end
        self:SetLedgerGuide(rest ~= "off")
    elseif cmd == "market" then
        if rest == "faction" or rest == "blackwater" then
            self:SelectAuctionMarket(rest)
        else
            self:Print(self:GetMarketLabel()
                .. ". In an AH visit, use /kcraft market faction or /kcraft market blackwater.")
        end
    elseif cmd == "status" or cmd == "" then
        self:Print("=== KwikCraft Status ===")
        self:Print(self:GetMarketLabel())
        if self.PrintUncertainPurchase then self:PrintUncertainPurchase() end
        self:ReviewDeliveries(true)
        local charCount = 0
        for charKey, charData in pairs(KwikCraftDB.chars) do
            charCount = charCount + 1
            local profSummaries = {}
            if charData.professions then
                for profName, profInfo in pairs(charData.professions) do
                    local recipeCount = 0
                    if profInfo.recipes then
                        for _ in pairs(profInfo.recipes) do
                            recipeCount = recipeCount + 1
                        end
                    end
                    tinsert(profSummaries, string.format("%s (%d/%d: %d recipes)",
                        profName, profInfo.curRank or 0, profInfo.maxRank or 0, recipeCount))
                end
            end
            local skillCount = 0
            for _ in pairs(charData.skills or {}) do
                skillCount = skillCount + 1
            end
            local skillNote = string.format(" | skill ranks: %d", skillCount)
            if #profSummaries > 0 then
                self:Print(string.format("Char [%s]: %s%s", charKey, table.concat(profSummaries, ", "), skillNote))
            else
                self:Print(string.format("Char [%s]: No profession windows synced yet%s.", charKey, skillNote))
            end
        end
        if charCount == 0 then
            self:Print("No characters recorded in KwikCraftDB.")
        end
        local freshCount, staleCount, oldestAge = self:GetPriceFreshnessSummary()
        local ageNote = ""
        if freshCount > 0 then
            ageNote = string.format(" (oldest %s)", self:FormatAge(oldestAge))
        end
        self:Print(string.format("Scanned prices: %d usable%s, %d too old to use | Tasks: %d | State: %s",
            freshCount, ageNote, staleCount,
            #(self.activeTasks or {}), tostring(self.currentState)))
        local spendable, reserve = self:GetSpendableGold()
        if spendable then
            local dear = (self.CountOutOfReach and self:CountOutOfReach()) or 0
            self:Print(string.format("Gold: %s to spend, %s always kept back | Buys out of reach: %d",
                self:FormatGold(spendable), self:FormatGold(reserve), dear))
            local purse = self.PlanPurse and self:PlanPurse()
            if purse then
                self:Print(string.format("Purse plan: %s for the cards shown, %s left over | Waiting for gold: %d",
                    self:FormatGold(purse.committed), self:FormatGold(purse.free), purse.waiting))
            end
        end
        if self.skillSyncNote and self.skillSyncNote ~= "skill list" and self.skillSyncNote ~= "profession list" then
            self:Print("Skill ranks could not be read on this character (" .. self.skillSyncNote
                .. "). Opening each profession window still records it.")
        end
        local missing = {}
        for event in pairs(self.unsupportedEvents) do
            tinsert(missing, event)
        end
        if #missing > 0 then
            table.sort(missing)
            self:Print("Events this client does not provide: " .. table.concat(missing, ", "))
        end

    elseif cmd == "deliveries" and rest == "review" then
        self:ShowDeliveries()
    elseif cmd == "deliveries" then
        if self:ReviewDeliveries(true) == 0 then self:Print("No tracked material deliveries for this character.") end
    elseif cmd == "resetmail" then
        local _, waiting = self:DeliveryRows(true)
        if rest ~= "confirm" then
            self:Print(string.format("%d waiting in KwikCraft's mail tracking. Collect any real mail first, then type "
                .. "/kcraft resetmail confirm. Your mailbox and sales history aren't touched.", waiting))
        else
            local dropped, reason = self:ResetMailbox()
            self:Print(reason or string.format("Mailbox reset: %d dropped. Sales history kept.", dropped))
        end
    elseif cmd == "mailchecked" or cmd == "mailreviewed" then
        local itemID = tonumber(rest)
        local mail = KwikCraftDB.pendingOwnedMail and KwikCraftDB.pendingOwnedMail[self:GetCharKey()]
        local entry = itemID and mail and mail[itemID]
        if self:HasPendingTransaction() or self.currentState == self.STATES.SCANNING_BATCH
            or (self.activeInspectTask and self.activeInspectTask.isVerifying) then
            self:Print("Finish the current auction operation before acknowledging mail.")
        elseif type(entry) ~= "table" or type(entry.qty) ~= "number" or entry.qty <= 0 then
            self:Print("No tracked purchased material for that item ID.")
        elseif cmd == "mailchecked" and (type(entry.bagAtPurchase) ~= "number" or entry.bagAtPurchase < 0
            or self:GetBagItemCount(itemID) < entry.bagAtPurchase + entry.qty) then
            self:Print("The bag count does not show the full purchased increase. Check mail and bags; "
                .. "if already collected or moved, explicitly use /kcraft mailreviewed " .. tostring(itemID) .. ".")
        else
            self:ReceiveMaterials(itemID, entry, 0)
            mail[itemID] = nil
            self:Print(string.format("Material #%d manually acknowledged; mail collection was not verified.", itemID))
            for _, task in ipairs(self.activeTasks or {}) do self:SyncTaskShoppingStep(task) end
            if self.RefreshDirectorUI then self:RefreshDirectorUI() end
        end

    elseif cmd == "reconcile" then
        if not KwikCraftDB.uncertainPurchase then
            self:Print("No uncertain KwikCraft purchase is recorded.")
        elseif rest ~= "checked" or self:HasPendingTransaction() then
            self:PrintUncertainPurchase()
        else
            KwikCraftDB.uncertainPurchase = nil
            self:Print("Uncertain purchase acknowledged; no success or ledger amount was inferred.")
        end

    elseif cmd == "clear" then
        if not self:RequireAuctionMarket() then return end
        if self:HasPendingTransaction() or self.currentState == self.STATES.SCANNING_BATCH
            or (self.activeInspectTask and self.activeInspectTask.isVerifying) then
            self:Print("Finish the current auction check before clearing prices.")
            return
        end
        local market = self:GetMarketData()
        wipe(market.prices)
        wipe(market.priceHistory)
        if self.refPriceCache then
            wipe(self.refPriceCache)
        end
        wipe(market.ownedAuctions)
        wipe(market.competitors)
        wipe(self.activeTasks)
        wipe(self.scanQueue)
        self:RefreshWorkflowState()
        self:FireCallback("TASKS_UPDATED")
        self:Print("Cleared prices for the selected AH (other markets and character recipes preserved).")

    elseif cmd == "reset" then
        if KwikCraftDB.uncertainPurchase then
            self:PrintUncertainPurchase()
            return
        end
        wipe(KwikCraftDB)
        if self.refPriceCache then
            wipe(self.refPriceCache)
        end
        self:InitDB()
        wipe(self.activeTasks)
        wipe(self.scanQueue)
        self:SetState(self.STATES.NEED_PROF_SYNC)
        self:FireCallback("TASKS_UPDATED")
        self:Print("Reset entire KwikCraftDB database.")

    elseif cmd == "debug" then
        KwikCraftDB.debug = not KwikCraftDB.debug
        self:Print("Verbose debug logging: " .. (KwikCraftDB.debug and "|cff00ff00ON|r" or "|cffff4444OFF|r"))

    elseif cmd == "alts" then
        local enabled, reason = self:ToggleIncludeAlts()
        if reason then self:Print(reason); return end
        self:Print("Cross-Alt Profession Queueing: " .. (enabled and "|cff00ff00ON|r" or "|cffff4444OFF|r"))

    elseif cmd == "cost" then
        self:DeclareCost(rest)

    elseif cmd == "performance" then
        self:ShowLedgerConfig("performance")

    elseif cmd == "scorecard" then
        self:ShowLedgerConfig("scorecard")

    elseif cmd == "trace" or cmd == "replay" then
        self:FlightCommand(cmd == "replay" and "show" or strlower(rest))

    elseif cmd == "report" then
        self:ShowReport()

    elseif cmd == "profit" then
        self:PrintProfit(rest)

    elseif cmd == "ledger" then
        local ledger = KwikCraftDB.ledger or { spent = 0, posted = 0, purchases = 0, posts = 0 }
        self:Print(string.format("Ledger - bought (confirmed): %s for %d units.",
            self:FormatGold(ledger.spent or 0), ledger.purchases or 0))
        self:Print(string.format("Ledger - listed (confirmed): %s asking for %d units, %s in deposits.",
            self:FormatGold(ledger.posted or 0), ledger.posts or 0, self:FormatGold(ledger.deposits or 0)))
        self:Print(string.format("Ledger - sold (read from mail): %d units for %s; %s received after the cut.",
            ledger.soldUnits or 0, self:FormatGold(ledger.grossSales or 0), self:FormatGold(ledger.received or 0)))
        self:Print(string.format("Ledger - came back unsold: %d units. Sale notices seen in chat: %d.",
            ledger.expiredUnits or 0, ledger.sales or 0))
        local cash = (ledger.received or 0) - (ledger.spent or 0) - (ledger.deposits or 0)
        self:Print(string.format("Ledger - cash so far: %s%s received minus bought and deposits paid."
            .. " Stock still held or listed is not counted.",
            (cash < 0) and "-" or "", self:FormatGold(math.abs(cash))))

        self:Print("Cash flow is not profit. Use /kcraft profit for matched sales on this character.")

    elseif cmd == "cd" or cmd == "cooldowns" then
        local readyList, activeList = self:GetCooldownSummary()
        local plans = self:GetCooldownPlans()
        if #plans > 0 then
            self:Print("One cast each, this character, " .. self:GetMarketLabel()
                .. ". Estimated margins before deposits. Alternatives may share a timer.")
            local function value(amount) return amount and self:FormatGold(amount) or "unknown" end
            for _, row in ipairs(plans) do
                local when = row.remaining == 0 and "ready" or (math.ceil(row.remaining / 60) .. "m left")
                self:Print(string.format("%s (%s): margin %s; materials %s; missing from bags %s. %s",
                    row.name, when, value(row.margin), value(row.cost), value(row.cash), row.inputs))
            end
        end
        if #readyList == 0 and #activeList == 0 then
            self:Print("No tracked profession cooldown recipes cached yet.")
        else
            if #readyList > 0 then
                self:Print("|cff00ff88Ready Cooldowns:|r " .. table.concat(readyList, " | "))
            end
            if #activeList > 0 then
                self:Print("|cffffaa00Active Cooldowns:|r " .. table.concat(activeList, " | "))
            end
        end

    elseif cmd == "why" then
        if self.PrintTaskDiagnostics then self:PrintTaskDiagnostics() end
    elseif cmd == "learn" and rest == "" then
        self:ShowRecipePickups()
    elseif cmd == "suggest" or cmd == "learn" then
        if self.PrintSuggestedRecipes then
            self:PrintSuggestedRecipes(tonumber(rest))
        end

    elseif cmd == "skipscan" then
        if self.SkipUnverifiedScanBatch then self:SkipUnverifiedScanBatch() end
    elseif cmd == "snipes" or cmd == "snipe" then
        if self.PrintSnipes then
            self:PrintSnipes()
        end

    elseif cmd == "sales" then
        self:PrintSales()

    elseif cmd == "next" then
        self:DoNextStep()

    elseif cmd == "watch" or cmd == "unwatch" then
        if rest == "" then
            local names = {}
            for itemID in pairs(KwikCraftDB.watchlist) do
                tinsert(names, string.format("%s (%d)", self:GetItemName(itemID), itemID))
            end
            table.sort(names)
            if #names == 0 then
                self:Print("Watchlist is empty. Add an item with /kcraft watch <item id, link or exact name>.")
            else
                self:Print(string.format("Watchlist (%d): %s", #names, table.concat(names, ", ")))
            end
            return
        end
        local itemID = self:ResolveItemArg(rest)
        if not itemID then
            self:Print(string.format("Could not find an item for \"%s\". Use the item id or shift-click a link.", rest))
            return
        end
        if cmd == "watch" then
            KwikCraftDB.watchlist[itemID] = true
            self:Print(string.format("Watching %s (%d). It is scanned with the target pool from now on.",
                self:GetItemName(itemID), itemID))
        else
            KwikCraftDB.watchlist[itemID] = nil
            self:Print(string.format("Stopped watching %s (%d).", self:GetItemName(itemID), itemID))
        end
        wipe(self.scanQueue)

    else
        self:Print("Commands: /kcraft status | /kcraft snipes | /kcraft watch <item> | /kcraft unwatch <item>"
            .. " | /kcraft suggest | /kcraft config | /kcraft learn | /kcraft guide [off|reset] | /kcraft alts"
            .. " | /kcraft ledger | /kcraft sales | /kcraft next"
            .. " | /kcraft trace [on|off|show|clear] | /kcraft replay"
            .. " | /kcraft performance | /kcraft scorecard | /kcraft report | /kcraft cd"
            .. " | /kcraft clear | /kcraft reset | /kcraft debug"
            .. " | /kcraft deliveries | /kcraft profit [item] | /kcraft cost <ID> <bag count> <total copper>"
            .. " | /kcraft price <item ID> | /kcraft reconcile | /kcraft mailchecked <item ID>"
            .. " | /kcraft mailreviewed <item ID> | /kcraft resetmail")
    end
end

addon:RegisterEvent("BAG_UPDATE", function(self) self:NoteResaleArrivals() end)

-- Keep profession ranks current for requirement checks and recipe suggestions
addon:RegisterEvent("PLAYER_LOGIN", function(self)
    self:SyncSkillLines()
    local record = KwikCraftDB.chars[self:GetCharKey()]
    local binding = KwikCraftIdentityDB
    if type(binding) == "table" and binding.key == self.identitySessionKey and binding.startGuide then
        binding.startGuide = nil
        record.guide, record.introduceGuide = true, true
    end
    if record.introduceGuide then
        record.introduceGuide = nil
        if record.guide then
            if type(binding) ~= "table" or not binding.key then self:ShowIdentityPrompt() end
            self:Print("Open a crafting profession, then visit the auction house to compare costs. "
                .. "No purchase needed. /kcraft guide to review, /kcraft guide off to hide.")
        end
    end
end)

addon:RegisterEvent("SKILL_LINES_CHANGED", function(self)
    self:SyncSkillLines()
end)

-- Skill data is often not loaded yet at login; read it again once the world is up
addon:RegisterEvent("PLAYER_ENTERING_WORLD", function(self)
    self:SyncSkillLines()
end)

SLASH_KWIKCRAFT1 = "/kcraft"
SLASH_KWIKCRAFT2 = "/kwikcraft"
SLASH_KWIKCRAFT3 = "/ftd" -- the name before 1.2.1
SlashCmdList["KWIKCRAFT"] = function(msg)
    addon:HandleSlashCommand(msg)
end
