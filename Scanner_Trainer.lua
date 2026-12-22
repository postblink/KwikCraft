local addonName, addon = ...
addon.name = addonName or "KwikCraft"

-- Records profession trainer recipe lists into KwikCraftDB.trainerRecipes so the
-- suggestion engine can offer recipes a character qualifies for but has not learned.
-- The client only exposes unlearned recipes while a trainer window is open.
--
-- KwikCraftDB.trainerRecipes[profName][key] = {
--     name, spellID, reqRank, fee, trainer, observedAt,
--     outputItemID (optional), reagents = { { itemID?, name, count } } (optional),
--     knownBy = { [charKey] = true },
-- }

local RANK_TITLE_WORDS = { "Apprentice", "Journeyman", "Expert", "Artisan", "Master", "Grand Master" }

local function StripColor(text)
    if type(text) ~= "string" then
        return ""
    end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", "")
    text = text:gsub("|r", "")
    return text
end

local function Trim(text)
    return (strmatch(text or "", "^%s*(.-)%s*$")) or ""
end

local function IsRankTitle(text)
    if type(text) ~= "string" then
        return false
    end
    for i = 1, #RANK_TITLE_WORDS do
        if strmatch(text, "^" .. RANK_TITLE_WORDS[i]) then
            return true
        end
    end
    return false
end

-- Resolve an item name to an itemID using cached recipe data, then the client item cache
function addon:ResolveItemIDByName(itemName)
    if type(itemName) ~= "string" or itemName == "" then
        return nil
    end
    if KwikCraftDB and KwikCraftDB.chars then
        for _, charData in pairs(KwikCraftDB.chars) do
            if charData.professions then
                for _, prof in pairs(charData.professions) do
                    if prof.recipes then
                        for outputItemID, recipe in pairs(prof.recipes) do
                            if recipe.name == itemName and type(outputItemID) == "number" and outputItemID > 0 then
                                return outputItemID
                            end
                            if recipe.reagents then
                                for i = 1, #recipe.reagents do
                                    local r = recipe.reagents[i]
                                    if r.name == itemName and r.itemID then
                                        return r.itemID
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    if GetItemInfo then
        local ok, _, itemLink = pcall(GetItemInfo, itemName)
        if ok and itemLink then
            return self:ExtractItemID(itemLink)
        end
    end
    return nil
end

-- Parse "Reagents: Linen Cloth (2), Coarse Thread" from the trainer service tooltip
function addon:ParseTrainerReagents(index)
    if not C_TooltipInfo or not C_TooltipInfo.GetTrainerService then
        return nil
    end
    local ok, data = pcall(C_TooltipInfo.GetTrainerService, index)
    if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then
        return nil
    end
    for i = 1, #data.lines do
        local line = data.lines[i]
        local text = StripColor(line and line.leftText)
        local list = strmatch(text, "^Reagents:%s*(.+)$")
        if list then
            local reagents = {}
            for entry in string.gmatch(list, "[^,]+") do
                entry = Trim(entry)
                local reagentName, countStr = strmatch(entry, "^(.-)%s*%((%d+)%)$")
                if not reagentName then
                    reagentName, countStr = entry, "1"
                end
                if reagentName ~= "" then
                    tinsert(reagents, {
                        itemID = self:ResolveItemIDByName(reagentName),
                        name = reagentName,
                        count = tonumber(countStr) or 1,
                    })
                end
            end
            if #reagents > 0 then
                return reagents
            end
        end
    end
    return nil
end

local function GetServiceSpellID(index)
    if not C_TooltipInfo or not C_TooltipInfo.GetTrainerService then
        return nil
    end
    local ok, data = pcall(C_TooltipInfo.GetTrainerService, index)
    if ok and type(data) == "table" and type(data.id) == "number" then
        return data.id
    end
    return nil
end

local function GetServiceOutputItemID(index)
    if not GetTrainerServiceItemLink then
        return nil
    end
    local ok, itemLink = pcall(GetTrainerServiceItemLink, index)
    if ok and itemLink then
        return addon:ExtractItemID(itemLink)
    end
    return nil
end

-- Scrape the open profession trainer; returns the number of recipe offers recorded
function addon:ScanTrainer()
    if not GetNumTrainerServices or not GetTrainerServiceInfo then
        return 0
    end
    if IsTradeskillTrainer and not IsTradeskillTrainer() then
        return 0
    end
    self:InitDB()

    local numServices = GetNumTrainerServices() or 0
    if numServices <= 0 then
        return 0
    end

    -- First pass: the trainer's profession is the most common skill requirement name
    local skillVotes = {}
    local trainerProf, bestVotes = nil, 0
    for i = 1, numServices do
        local skillName = GetTrainerServiceSkillReq and GetTrainerServiceSkillReq(i)
        if skillName and skillName ~= "" then
            skillVotes[skillName] = (skillVotes[skillName] or 0) + 1
            if skillVotes[skillName] > bestVotes then
                bestVotes = skillVotes[skillName]
                trainerProf = skillName
            end
        end
    end

    local charKey = self:GetCharKey()
    local now = (GetServerTime and GetServerTime()) or time()
    local trainerName = (UnitName and UnitName("npc")) or "Trainer"
    local zone = _G.GetRealZoneText and _G.GetRealZoneText()
    local recorded = 0

    for i = 1, numServices do
        local serviceName, category, _, _, rankText = GetTrainerServiceInfo(i)
        local fee, isProfession = 0, false
        if GetTrainerServiceCost then
            fee, isProfession = GetTrainerServiceCost(i)
        end
        local skillName, reqRank
        if GetTrainerServiceSkillReq then
            skillName, reqRank = GetTrainerServiceSkillReq(i)
        end
        local profName = (skillName and skillName ~= "") and skillName or trainerProf

        local isRecipe = serviceName and category and category ~= "header"
            and not isProfession and profName
            and serviceName ~= profName
            and not IsRankTitle(rankText) and not IsRankTitle(serviceName)

        if isRecipe then
            local spellID = GetServiceSpellID(i)
            local key = spellID or serviceName
            local profTable = KwikCraftDB.trainerRecipes[profName] or {}
            KwikCraftDB.trainerRecipes[profName] = profTable
            local offer = profTable[key] or { knownBy = {} }
            offer.name = serviceName
            offer.spellID = spellID
            offer.reqRank = tonumber(reqRank) or offer.reqRank or 1
            offer.fee = tonumber(fee) or offer.fee or 0
            offer.trainer = trainerName
            offer.observedAt = now
            offer.availabilityBy = offer.availabilityBy or {}
            offer.availabilityBy[charKey] = {
                status = (category == "available" or category == "unavailable" or category == "used")
                    and category or "unknown",
                observedAt = now, trainer = trainerName, zone = zone,
            }
            offer.outputItemID = GetServiceOutputItemID(i) or offer.outputItemID
            offer.reagents = self:ParseTrainerReagents(i) or offer.reagents
            offer.knownBy = offer.knownBy or {}
            if category == "used" then
                offer.knownBy[charKey] = true
            else
                offer.knownBy[charKey] = nil
            end
            profTable[key] = offer
            recorded = recorded + 1
        end
    end

    if recorded > 0 then
        local summaryKey = string.format("%s:%s:%d", tostring(trainerProf), trainerName, recorded)
        if self.lastTrainerSummary ~= summaryKey then
            self.lastTrainerSummary = summaryKey
            self:SyncNotice(string.format(
                "Recorded %d %s trainer recipes. Open Learn or /kcraft learn for pickup tips.",
                recorded, tostring(trainerProf or "profession")
            ))
        end
        self:FireCallback("TRAINER_RECORDED", trainerProf, recorded)
    end
    return recorded
end

addon:RegisterEvent("TRAINER_SHOW", function(self)
    self.lastTrainerSummary = nil
    self:ScanTrainer()
end)

addon:RegisterEvent("TRAINER_UPDATE", function(self)
    self:ScanTrainer()
end)
