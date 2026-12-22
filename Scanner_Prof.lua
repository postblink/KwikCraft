local addonName, addon = ...
addon.name = addonName or "KwikCraft"

addon.profScanIncomplete = false
addon.lastSyncedSummary = {}

-- Internal helper to commit a scraped profession table into KwikCraftDB
local function SaveProfessionSnapshot(profName, curRank, maxRank, recipes, isIncomplete, learnedIDs)
    if not profName or profName == "" or profName == "UNKNOWN" then
        return
    end

    addon:InitDB()
    local charKey = addon:GetCharKey()
    local charData = KwikCraftDB.chars[charKey]
    charData.cooldowns = charData.cooldowns or {}
    local charProf = charData.professions[profName] or {}
    charProf.curRank = curRank or 0
    charProf.maxRank = maxRank or 0
    charProf.recipes = charProf.recipes or {}
    if learnedIDs and next(learnedIDs) then
        charProf.learnedRecipeIDs = charProf.learnedRecipeIDs or {}
        for recipeID in pairs(learnedIDs) do charProf.learnedRecipeIDs[recipeID] = true end
    end

    -- Merge newly resolved recipes into cached table
    local count = 0
    for outputItemID, recipeData in pairs(recipes) do
        local previous = charProf.recipes[outputItemID]
        local same = previous and previous.recipeID == recipeData.recipeID and previous.name == recipeData.name
        if addon:IsLimitedRecipe(outputItemID, same and previous) or (recipeData.cooldownReadyAt or 0) > 0 then
            recipeData.limitedUse = true
        end
        charProf.recipes[outputItemID] = recipeData
        if recipeData.cooldownReadyAt and recipeData.cooldownReadyAt > 0 then
            charData.cooldowns[outputItemID] = recipeData.cooldownReadyAt
        else
            charData.cooldowns[outputItemID] = nil
        end
    end
    for _ in pairs(charProf.recipes) do
        count = count + 1
    end

    KwikCraftDB.chars[charKey].professions[profName] = charProf
    addon.profScanIncomplete = isIncomplete

    if isIncomplete then
        addon:Debug(string.format(
            "Profession scan incomplete for %s (client item cache warming up); awaiting next update.",
            profName
        ))
        return
    end

    local summaryKey = string.format("%s:%d:%d:%d", profName, charProf.curRank, charProf.maxRank, count)
    if count > 0 and addon.lastSyncedSummary[profName] ~= summaryKey then
        addon.lastSyncedSummary[profName] = summaryKey
        addon:SyncNotice(string.format(
            "Synced %s (%d/%d): %d recipes cached.",
            profName, charProf.curRank, charProf.maxRank, count
        ))
    end

    addon:RefreshWorkflowState()
    if addon.EvaluateTasks and addon:GetPricedItemCount() > 0 then
        addon:EvaluateTasks()
    end
    addon:FireCallback("PROFESSIONS_UPDATED", profName, count)
end

-- Index-based profession list, for clients without the recipe API
function addon:ScanTradeSkills()
    if not GetTradeSkillLine or not GetNumTradeSkills then
        return
    end

    local profName, curRank, maxRank = GetTradeSkillLine()
    if not profName or profName == "" or profName == "UNKNOWN" then
        return
    end

    local numSkills = GetNumTradeSkills() or 0
    if numSkills <= 0 then
        return
    end

    local recipes = {}
    local incomplete = false

    for i = 1, numSkills do
        local skillName, skillType = GetTradeSkillInfo(i)
        if skillName and skillType and skillType ~= "header" and skillType ~= "subheader" then
            local itemLink = GetTradeSkillItemLink and GetTradeSkillItemLink(i)
            local outputItemID = self:ExtractItemID(itemLink)

            if not itemLink then
                incomplete = true
            elseif outputItemID then
                local minMade, maxMade = 1, 1
                if GetTradeSkillNumMade then
                    local lo, hi = GetTradeSkillNumMade(i)
                    if lo and lo > 0 then
                        minMade = lo
                        maxMade = (hi and hi >= lo) and hi or lo
                    end
                end
                local avgMade = (minMade + maxMade) / 2

                local numReagents = (GetTradeSkillNumReagents and GetTradeSkillNumReagents(i)) or 0
                local reagents = {}
                local reagentsComplete = true

                for r = 1, numReagents do
                    local reagentName, _, reagentCount = GetTradeSkillReagentInfo(i, r)
                    local reagentLink = GetTradeSkillReagentItemLink and GetTradeSkillReagentItemLink(i, r)
                    local reagentItemID = self:ExtractItemID(reagentLink)

                    if not reagentLink or not reagentName or not reagentItemID then
                        reagentsComplete = false
                        incomplete = true
                        break
                    end

                    tinsert(reagents, {
                        itemID = reagentItemID,
                        name = reagentName,
                        count = reagentCount or 1,
                    })
                end

                if reagentsComplete and #reagents > 0 then
                    local cdSeconds = GetTradeSkillCooldown and GetTradeSkillCooldown(i)
                    local now = (GetServerTime and GetServerTime()) or time()
                    local readyAt = (cdSeconds and cdSeconds > 0) and (now + math.floor(cdSeconds)) or 0
                    recipes[outputItemID] = {
                        name = skillName,
                        skillType = skillType,
                        avgMade = avgMade,
                        reagents = reagents,
                        skillIndex = i,
                        apiType = "TRADESKILL",
                        bindType = self:GetItemBindType(outputItemID),
                        cooldownReadyAt = readyAt,
                    }
                end
            end
        end
    end

    SaveProfessionSnapshot(profName, curRank, maxRank, recipes, incomplete)
end

-- Difficulty reported by the recipe API, as the colour names the evaluator ranks by
local function DifficultyName(info)
    local levels = Enum and Enum.TradeskillRelativeDifficulty
    local value = info.relativeDifficulty
    if type(value) == "number" then
        if value == (levels and levels.Optimal or 0) then
            return "optimal"
        elseif value == (levels and levels.Medium or 1) then
            return "medium"
        elseif value == (levels and levels.Easy or 2) then
            return "easy"
        end
        return "trivial"
    end
    if info.canSkillUp == false then
        return "trivial"
    end
    return "easy"
end

-- True only for the player's own profession window; linked, guild and NPC views are not ours
local function OwnProfessionOpen(api)
    if api.IsTradeSkillReady and api.IsTradeSkillReady() ~= true then
        return false
    end
    -- While the window switches professions the recipe list still belongs to the previous one
    if api.IsDataSourceChanging and api.IsDataSourceChanging() then
        return false
    end
    local foreignChecks = { "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember", "IsNPCCrafting" }
    for i = 1, #foreignChecks do
        local fn = api[foreignChecks[i]]
        if fn and fn() then
            return false
        end
    end
    return true
end

-- Name and rank of the open profession. The base entry carries the plain profession name;
-- the child entry, when present, carries the rank the window shows.
local function OpenProfession(api)
    local base = api.GetBaseProfessionInfo and api.GetBaseProfessionInfo()
    if not base or not base.professionName or base.professionName == "" then
        return nil
    end
    local child = api.GetChildProfessionInfo and api.GetChildProfessionInfo()
    local ranked = base
    if child and type(child.skillLevel) == "number" and (child.maxSkillLevel or 0) > 0 then
        ranked = child
    end
    local ids = {}
    if base.professionID then
        ids[base.professionID] = true
    end
    if child and child.professionID then
        ids[child.professionID] = true
    end
    return base.professionName, ranked.skillLevel or 0, ranked.maxSkillLevel or 0, ids
end

-- Whether a recipe belongs to the open profession: true, false, or nil when the client cannot say.
-- The recipe list can lag behind the window when switching professions, so every recipe is checked.
local function RecipeBelongs(api, recipeID, profName, profIDs)
    local owner = api.GetProfessionInfoByRecipeID and api.GetProfessionInfoByRecipeID(recipeID)
    if type(owner) == "table" then
        if (owner.professionID and profIDs[owner.professionID])
            or (owner.parentProfessionID and profIDs[owner.parentProfessionID]) then
            return true
        end
        if owner.professionID or owner.parentProfessionID then
            return false
        end
        if owner.parentProfessionName or owner.professionName then
            return owner.parentProfessionName == profName or owner.professionName == profName
        end
    end
    if api.IsRecipeInSkillLine then
        local known = false
        for professionID in pairs(profIDs) do
            local inLine = api.IsRecipeInSkillLine(recipeID, professionID)
            if inLine == true then
                return true
            elseif inLine == false then
                known = true
            end
        end
        if known then
            return false
        end
    end
    return nil
end

-- Drop recipes an earlier read filed under the wrong profession
local function PruneForeignRecipes(api, profName, profIDs)
    local charData = KwikCraftDB and KwikCraftDB.chars and KwikCraftDB.chars[addon:GetCharKey()]
    local prof = charData and charData.professions and charData.professions[profName]
    if not prof or not prof.recipes then
        return
    end
    for key, recipe in pairs(prof.recipes) do
        if recipe.recipeID and RecipeBelongs(api, recipe.recipeID, profName, profIDs) == false then
            prof.recipes[key] = nil
            if charData.cooldowns then
                charData.cooldowns[key] = nil
            end
        end
    end
end

-- Fixed item reagents of a recipe, or nil when the client has not supplied them all yet
local function ReadSchematicReagents(schematic)
    local basicType = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic
    local quantities, order = {}, {}
    for _, slot in ipairs(schematic.reagentSlotSchematics) do
        local isBasic = (slot.reagentType == nil or basicType == nil or slot.reagentType == basicType)
        if slot.required ~= false and isBasic then
            local reagent = slot.reagents and slot.reagents[1]
            local count = slot.quantityRequired
            if not reagent or not reagent.itemID or type(count) ~= "number" or count <= 0 then
                return nil
            end
            if not quantities[reagent.itemID] then
                tinsert(order, reagent.itemID)
            end
            quantities[reagent.itemID] = (quantities[reagent.itemID] or 0) + count
        end
    end
    local reagents = {}
    for i = 1, #order do
        local itemID = order[i]
        tinsert(reagents, {
            itemID = itemID,
            name = addon:ClientItemName(itemID) or ("Item " .. itemID),
            count = quantities[itemID],
        })
    end
    return reagents
end

local function ReadOpenProfession(api)
    if not OwnProfessionOpen(api) then
        return
    end
    local profName, curRank, maxRank, profIDs = OpenProfession(api)
    if not profName then
        return
    end
    local recipeIDs = (api.GetAllRecipeIDs and api.GetAllRecipeIDs())
        or (api.GetFilteredRecipeIDs and api.GetFilteredRecipeIDs())
    if type(recipeIDs) ~= "table" or #recipeIDs == 0 then
        return
    end

    local recipes = {}
    local learnedIDs = {}
    local incomplete = false
    local now = (GetServerTime and GetServerTime()) or time()

    for i = 1, #recipeIDs do
        local recipeID = recipeIDs[i]
        local info = api.GetRecipeInfo(recipeID)
        local belongs = info and RecipeBelongs(api, recipeID, profName, profIDs)
        if info and info.learned and belongs == true then
            learnedIDs[recipeID] = true
        end
        local craftable = info and info.learned and info.name
            and belongs ~= false
            and not (info.isRecraft or info.isSalvageRecipe or info.isGatheringRecipe or info.isDummyRecipe)
        if craftable then
            local schematic = api.GetRecipeSchematic(recipeID, false)
            local reagents = schematic and type(schematic.reagentSlotSchematics) == "table"
                and ReadSchematicReagents(schematic)
            if not reagents then
                incomplete = true
            elseif #reagents > 0 then
                local outputItemID = tonumber(schematic.outputItemID)
                if outputItemID and outputItemID <= 0 then
                    outputItemID = nil
                end
                local minMade = tonumber(schematic.quantityMin) or 1
                local maxMade = tonumber(schematic.quantityMax) or minMade
                local fixedYield = type(schematic.quantityMin) == "number"
                    and type(schematic.quantityMax) == "number" and minMade > 0 and maxMade == minMade
                if minMade <= 0 then
                    minMade = 1
                end
                if maxMade < minMade then
                    maxMade = minMade
                end
                local cdSeconds = api.GetRecipeCooldown and api.GetRecipeCooldown(recipeID)
                -- Enchants make no item; a negative key keeps them available for skill-ups.
                recipes[outputItemID or -recipeID] = {
                    name = info.name,
                    skillType = DifficultyName(info),
                    avgMade = (minMade + maxMade) / 2,
                    yieldVerified = fixedYield or nil,
                    reagents = reagents,
                    recipeID = recipeID,
                    isEnchantSpell = (outputItemID == nil) or nil,
                    bindType = outputItemID and addon:GetItemBindType(outputItemID) or nil,
                    apiType = "RECIPE",
                    cooldownReadyAt = (type(cdSeconds) == "number" and cdSeconds > 0)
                        and (now + math.floor(cdSeconds)) or 0,
                }
            end
        end
    end

    addon:InitDB()
    PruneForeignRecipes(api, profName, profIDs)
    SaveProfessionSnapshot(profName, curRank, maxRank, recipes, incomplete, learnedIDs)
end

-- Read the open profession window through the recipe API this client provides
function addon:ScanRecipes()
    local api = C_TradeSkillUI
    if not api or not api.GetRecipeInfo or not api.GetRecipeSchematic then
        return false
    end
    local ok, err = pcall(ReadOpenProfession, api)
    if not ok then
        self:Debug("Profession scan failed: " .. tostring(err))
    end
    return true
end

-- Prefer the recipe API; fall back to the index-based list on clients without it
function addon:ScanProfessionWindow()
    if not self:ScanRecipes() then
        self:ScanTradeSkills()
    end
end

-- True when the task's profession window is currently open and ready to craft this recipe
function addon:CanCraftTaskNow(task)
    if not task then
        return false
    end
    if task.isAltTask or task.taskType == self.TASK_TYPES.CONVERSION_FLIP
        or task.taskType == self.TASK_TYPES.DISENCHANT_EV then
        return (task.readyToCraft == true) and not task.mailQty
    end
    if task.taskType == self.TASK_TYPES.RESALE then
        return false
    end
    if task.apiType == "RECIPE" then
        local api = C_TradeSkillUI
        local openName = api and api.CraftRecipe and OwnProfessionOpen(api) and OpenProfession(api)
        return (task.recipeID ~= nil) and (openName == task.profName)
    end
    if not GetNumTradeSkills or not DoTradeSkill then
        return false
    end
    if GetTradeSkillLine then
        local openLine = GetTradeSkillLine()
        if openLine and openLine ~= "UNKNOWN" and openLine ~= "" and task.profName and openLine ~= task.profName then
            return false
        end
    end
    local numSkills = GetNumTradeSkills() or 0
    for i = 1, numSkills do
        local sName, sType = GetTradeSkillInfo(i)
        if sName == task.recipeName and sType ~= "header" and sType ~= "subheader" then
            return true
        end
    end
    return (task.skillIndex or 0) > 0 and numSkills > 0
end

-- The intermediate a recipe card still has to make before its own craft, as a craft of its own
-- sized to what the bags are short of; nil when every intermediate is made.
function addon:GetPendingPreCraft(task)
    local pre = task and task.preCrafts
    if not pre then
        return nil
    end
    local batch = task.batchCrafts or 1
    for i = 1, #pre do
        local p = pre[i]
        local short = math.ceil(p.perCraft * batch - 1e-9) - self:GetBagItemCount(p.itemID)
        if short > 0 then
            return {
                taskType = self.TASK_TYPES.PROFIT_CRAFT,
                profName = p.profName,
                recipeName = p.recipeName,
                recipeID = p.recipeID,
                skillIndex = p.skillIndex,
                apiType = p.apiType,
                outputItemID = p.itemID,
                outputName = p.name,
                batchCrafts = math.ceil(short / (p.avgMade or 1) - 1e-9),
                isPreCraft = true,
            }
        end
    end
    return nil
end

-- Hardware-event craft trigger (CraftRecipe, or DoTradeSkill on index-based clients)
function addon:ExecuteTaskCraft(task)
    if not self.identityReady then return false end
    if task and task.restockHeld then return false end
    if not task then
        return false
    end
    if task.ownedMaterials then
        self:SyncTaskShoppingStep(task)
        if not task.readyToCraft then
            self:Print("Materials are missing from your bags.")
            return false
        end
    else
        for _, line in ipairs(task.shoppingList or {}) do
            if line.isVendor or self:HasOtherMaterialOrder(task, line.itemID) then
                self:SyncTaskShoppingStep(task)
                if not task.readyToCraft then
                    self:Print("Materials are missing from your bags; check the Craft card for the next step.")
                    return false
                end
                break
            end
        end
    end
    if task.isAltTask then
        local owner = tostring(task.ownerName or "Alt")
        if SendMailNameEditBox and SendMailNameEditBox.SetText then
            SendMailNameEditBox:SetText(owner)
        end
        if SendMailSubjectEditBox and SendMailSubjectEditBox.SetText then
            SendMailSubjectEditBox:SetText(string.format("KwikCraft reagents: %s", tostring(task.recipeName)))
        end
        self:Print(string.format(
            "[%s] belongs to alt %s (%s). Mail the purchased reagents to %s to craft.",
            tostring(task.recipeName), owner, tostring(task.profName), owner
        ))
        return false
    end
    if task.taskType == self.TASK_TYPES.CONVERSION_FLIP then
        self:Print(string.format(
            "Conversion task [%s]: Use Smelting, Tailoring, or right-click [%s] in your bags.",
            tostring(task.recipeName), tostring(task.targetItemName)
        ))
        return false
    end
    if task.taskType == self.TASK_TYPES.DISENCHANT_EV then
        self:Print(string.format(
            "Disenchant task [%s]: Cast Disenchant on [%s] in your bags.",
            tostring(task.recipeName), tostring(task.targetItemName)
        ))
        return false
    end
    local pre = self:GetPendingPreCraft(task)
    if pre then
        self:Print(string.format("[%s] needs %s first.", tostring(task.recipeName), tostring(pre.outputName)))
        return self:ExecuteTaskCraft(pre)
    end

    local qty = task.batchCrafts or 1
    local char = KwikCraftDB.chars[self:GetCharKey()]
    local timer = char and char.cooldowns and char.cooldowns[task.outputItemID]
    if timer and timer > ((GetServerTime and GetServerTime()) or time()) then
        self:Print("That recipe is on cooldown. Reopen the profession to sync.")
        return false
    end
    if task.limitedUse or self:IsLimitedRecipe(task.outputItemID, task) then qty = 1 end
    if task.apiType == "RECIPE" then
        local api = C_TradeSkillUI
        local openName = api and api.CraftRecipe and OwnProfessionOpen(api) and OpenProfession(api)
        if not task.recipeID or openName ~= task.profName then
            self:Print(string.format("Open your %s window first to craft [%s].",
                tostring(task.profName), tostring(task.recipeName)))
            return false
        end
        local remaining = api.GetRecipeCooldown and api.GetRecipeCooldown(task.recipeID)
        if type(remaining) == "number" and remaining > 0 then
            self:Print("That recipe is on cooldown. Refresh the profession.")
            return false
        end
        self:WatchProfitCraft(task, qty)
        self.directorCall = "CraftRecipe"
        api.CraftRecipe(task.recipeID, qty)
        self.directorCall = nil
        self:Print(string.format("Crafting %dx [%s]...", qty, tostring(task.recipeName)))
        return true
    else
        if not GetNumTradeSkills or not DoTradeSkill then
            self:Print(string.format("Open your %s window first to craft [%s].",
                tostring(task.profName), tostring(task.recipeName)))
            return false
        end
        local numSkills = GetNumTradeSkills() or 0
        local targetIdx = nil
        for i = 1, numSkills do
            local sName, sType = GetTradeSkillInfo(i)
            if sName == task.recipeName and sType ~= "header" and sType ~= "subheader" then
                targetIdx = i
                break
            end
        end
        targetIdx = targetIdx or task.skillIndex
        if not targetIdx or targetIdx <= 0 then
            self:Print(string.format("Open your %s window to locate [%s].",
                tostring(task.profName), tostring(task.recipeName)))
            return false
        end
        local remaining = GetTradeSkillCooldown and GetTradeSkillCooldown(targetIdx)
        if type(remaining) == "number" and remaining > 0 then
            self:Print("That recipe is on cooldown. Refresh the profession.")
            return false
        end
        if SelectTradeSkill then
            SelectTradeSkill(targetIdx)
        end
        self:WatchProfitCraft(task, qty)
        DoTradeSkill(targetIdx, qty)
        self:Print(string.format("Crafting %dx [%s]...", qty, tostring(task.recipeName)))
        return true
    end
end

-- Rescan whenever the open profession window gains or changes its recipe list
local PROFESSION_EVENTS = {
    "TRADE_SKILL_SHOW",
    "TRADE_SKILL_LIST_UPDATE",
    "TRADE_SKILL_DATA_SOURCE_CHANGED",
    "NEW_RECIPE_LEARNED",
}
for i = 1, #PROFESSION_EVENTS do
    addon:RegisterEvent(PROFESSION_EVENTS[i], function(self)
        self:ScanProfessionWindow()
    end)
end
