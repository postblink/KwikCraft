-- Offline harness for KwikCraft. Run from anywhere with Lua 5.1:
--   lua5.1 tests/test_kwikcraft.lua
-- Loads every file in .toc order against a minimal WoW API mock and exercises the
-- profession gating, trainer recording, recipe suggestions, pricing and UI wiring.

local scriptDir = (arg and arg[0] and arg[0]:match("^(.*)[/\\]")) or "."
local addonDir = scriptDir .. "/../"

local passed, failed = 0, 0
local function check(cond, label)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. label)
    end
end

---------------------------------------------------------------------------
-- WoW API mock
---------------------------------------------------------------------------
local chatLog = {}
local frames = {}

local function NewMock(name)
    local obj = { scripts = {}, frameName = name, shown = false }
    return setmetatable(obj, {
        __index = function(_, key)
            if type(key) ~= "string" or not key:match("^%u") then
                return nil
            end
            if key == "SetScript" then
                return function(self, script, fn) self.scripts[script] = fn end
            elseif key == "GetScript" then
                return function(self, script) return self.scripts[script] end
            elseif key == "HookScript" then
                return function(self, script, fn)
                    local old = self.scripts[script]
                    self.scripts[script] = function(...) if old then old(...) end; fn(...) end
                end
            elseif key == "CreateFontString" or key == "CreateTexture" then
                return function() return NewMock() end
            elseif key == "Show" then
                return function(self) self.shown = true end
            elseif key == "Hide" then
                return function(self) self.shown = false end
            elseif key == "IsShown" then
                return function(self) return self.shown end
            elseif key == "SetText" then
                return function(self, text) self.text = text end
            elseif key == "SetHeight" or key == "SetMaxLines" or key == "SetWordWrap" then
                return function(self, value) self[key:sub(4):lower()] = value end
            elseif key == "SetTexture" then
                return function(self, tex) self.texture = tex end
            elseif key == "GetTexture" then
                return function(self) return self.texture end
            elseif key == "RegisterEvent" then
                return function(_, event)
                    if event == "NOT_A_REAL_EVENT" then error("unknown event") end
                end
            elseif key == "GetText" then
                return function(self) return self.text end
            end
            return function() end
        end,
    })
end

local createdTemplates = {}
_G.CreateFrame = function(_, name, _, template)
    local f = NewMock(name)
    f.template = template
    if template then createdTemplates[template] = (createdTemplates[template] or 0) + 1 end
    if name then
        frames[name] = f
        _G[name] = f
    end
    return f
end
_G.UIParent = NewMock("UIParent")
_G.BackdropTemplateMixin = {}
_G.DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) tinsert(chatLog, msg) end }
_G.SlashCmdList = {}
_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
_G.strmatch = string.match
_G.strlower = string.lower
_G.tinsert = table.insert
_G.tremove = table.remove

local currentName = "Mira"
_G.UnitName = function(unit)
    if unit == "npc" then return "Trainer Joe" end
    return currentName
end
_G.GetRealmName = function() return "Forever" end
local serverNow = 1800000000
_G.GetServerTime = function() return serverNow end
_G.GetItemCount = function() return 0 end

local skillLines = {
    { "Professions", true, nil, 0, nil, nil, 0 },
    { "Mining", false, nil, 130, nil, nil, 150 },
    { "Enchanting", false, nil, 80, nil, nil, 150 },
    { "Tailoring", false, nil, 80, nil, nil, 150 },
}
_G.GetNumSkillLines = function() return #skillLines end
_G.GetSkillLineInfo = function(i)
    local s = skillLines[i]
    return s[1], s[2], s[3], s[4], s[5], s[6], s[7]
end

local itemNames = {
    ["Wool Cloth"] = 2592, ["Coarse Thread"] = 2320, ["Woolen Cape"] = 2584,
}
_G.GetItemInfo = function(nameOrID)
    local id = itemNames[nameOrID]
    if id then
        return nameOrID, "|cffffffff|Hitem:" .. id .. "::::::::|h[" .. nameOrID .. "]|h|r"
    end
    return nil
end

local function chatContains(fragment)
    for i = 1, #chatLog do
        if string.find(chatLog[i], fragment, 1, true) then
            return true
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Load addon in .toc order
---------------------------------------------------------------------------
local ns = {}
local tocFiles = {}
for line in io.lines(addonDir .. "KwikCraft.toc") do
    line = line:gsub("\r", "")
    if line:match("%.lua$") then
        tinsert(tocFiles, line)
    end
end
check(#tocFiles == 12, "toc lists 12 Lua files (got " .. #tocFiles .. ")")
for i = 1, #tocFiles do
    local chunk = assert(loadfile(addonDir .. tocFiles[i]))
    chunk("KwikCraft", ns)
end
local addon = ns
do
    local count = 0
    for _, book in pairs(addon.marketPreviews or {}) do
        count = count + 1
        check(book.ts > 0 and next(book.alliance) and next(book.horde) and next(book.blackwater),
            "bundled markets have dated profession prices for all three houses")
    end
    check(count == 8, "US and EU each include four rulesets")
end
check(addon.recipeSourceCatalog and addon.recipeSourceCatalog.Alchemy and #addon.recipeSourceCatalog.Alchemy > 0,
    "real catalog loads in manifest order")
addon.recipeSourceCatalog = nil -- existing tests intentionally isolate their own data
local eventFrame = frames["KwikCraftEventFrame"]
local function fire(event, ...)
    if event == "TEST_OPEN_FACTION" then
        eventFrame.scripts.OnEvent(eventFrame, "AUCTION_HOUSE_SHOW")
        addon:HandleSlashCommand("market faction")
        return
    end
    eventFrame.scripts.OnEvent(eventFrame, event, ...)
end

-- Regression: a missing realm must not manufacture an identity.
do
    local originalRealmName = GetRealmName
    _G.GetRealmName = function() return "" end
    check(addon:GetCharKey() == nil, "empty realm cannot invent a character key")
    KwikCraftDB = { chars = { ["Mira-Old realm"] = { professions = {}, marker = 42 } },
        pendingOwnedMail = { ["Mira-Old realm"] = { [123] = { qty = 2 } } },
        uncertainPurchase = { itemID = 123 } }
    fire("AUCTION_HOUSE_SHOW")
    check(not addon.identityPrompt and KwikCraftIdentityDB == nil,
        "an auction event before addon initialization cannot select or display identity")
    fire("ADDON_LOADED", "KwikCraft")
    fire("PLAYER_LOGIN")
    local function click(b) b:GetScript("OnClick")(b) end
    local pick = addon.identityPrompt
    check(pick and pick:IsShown() and pick.rows and not pick.confirm.enabled,
        "missing realm opens the chooser on login with no guessed selection")
    if pick and pick.rows then
        click(pick.rows[1])
        check(pick.confirm.enabled and not KwikCraftIdentityDB
            and pick.rows[1]:GetText():find("Mira-Old realm", 1, true),
            "preview shows the full saved key and never commits it")
        click(pick.later)
        check(not pick:IsShown() and not addon.identityReady, "later stays paused without a record")
        fire("AUCTION_HOUSE_SHOW")
        check(pick:IsShown() and not addon.directorFrame and not pick.confirm.enabled,
            "AH recovers the paused picker without a stale selection")
        fire("AUCTION_HOUSE_CLOSED")
        check(not pick:IsShown(), "auction recovery closes with the auction house")
        addon:HandleSlashCommand("guide reset")
        check(pick:IsShown() and pick.newBtn.enabled, "paused reset offers a separate record outside the AH")
        click(pick.newBtn)
        check(not KwikCraftIdentityDB and not KwikCraftDB.chars["Mira-KC-1"], "new needs confirmation too")
        click(pick.later)
        addon:HandleSlashCommand("identity")
        check(chatContains("Mira-Old realm") and not KwikCraftIdentityDB, "chat recovery still lists exact records")
    end
    check(pcall(addon.EvaluateTasks, addon), "paused direct evaluation returns without a nil-key error")
    check(not addon:ExecuteTaskCommodityPurchase({ itemID = 123 }), "paused direct purchase is refused")
    check(not addon:ExecuteTaskPost({ itemID = 123 }), "paused direct post is refused")
    check(not addon:ExecuteCancelUndercut({ undercutAuctionID = 123 }), "paused auction cancellation is refused")
    check(not addon:ExecuteTaskCraft({ recipeID = 123 }), "paused crafting is refused")
    check(pcall(addon.AnchorDirectorFrame, addon), "paused frame anchoring does not error")
    check(KwikCraftDB.chars["Mira-"] == nil and KwikCraftDB.chars["Unknown-"] == nil,
        "missing identity does not initialize a phantom character")
    check(KwikCraftDB.chars["Mira-Old realm"].marker == 42 and KwikCraftDB.uncertainPurchase.itemID == 123,
        "missing identity preserves legacy records and uncertain purchase")
    _G.GetRealmName = function() return "Future" end
    fire("PLAYER_ENTERING_WORLD")
    check(not addon.identityReady, "realm becoming readable later cannot bypass selection")
    _G.GetRealmName = function() return "" end
    addon:HandleSlashCommand("reconcile checked")
    check(KwikCraftDB.uncertainPurchase ~= nil, "blocked slash cannot acknowledge uncertain purchase")
    addon:DoNextStep()
    check(KwikCraftDB.pendingOwnedMail["Mira-Old realm"][123].qty == 2,
        "blocked keybinding does not change pending mail")
    addon:HandleSlashCommand("identity 1")
    fire("AUCTION_HOUSE_SHOW")
    check(addon.identityPrompt and addon.identityPrompt:IsShown()
        and addon.identityPrompt.newBtn and not addon.identityPrompt.newBtn.enabled
        and string.find(addon.identityPrompt.message:GetText(), "/reload", 1, true),
        "after explicit selection the prompt explains reload and cannot reselect")
    check(addon:GetCharKey() == nil, "selected identity is unavailable to mutators until reload")
    check(KwikCraftIdentityDB and KwikCraftIdentityDB.key == "Mira-Old realm",
        "explicit selection binds the original exact key per character")
    check(KwikCraftDB.pendingOwnedMail["Mira-Old realm"][123].qty == 2,
        "selection preserves existing mail records")
    wipe(chatLog)
    fire("PLAYER_LOGIN")
    check(not addon.identityReady and not chatContains("Character identity is not available"),
        "selection waits for reload without a misleading new identity warning")
    addon:HideIdentityPrompt()
    addon.identityAwaitingReload = nil
    addon.identityNeedsChoice = nil
    addon.identityAddonLoaded = nil
    fire("ADDON_LOADED", "KwikCraft")
    fire("PLAYER_LOGIN")
    check(addon.identityReady and addon:GetCharKey() == "Mira-Old realm",
        "selected identity is reused on simulated reload with empty realm")
    check(not pick:IsShown() and not KwikCraftDB.chars["Mira-Old realm"].guide,
        "an existing record stays compact after chat recovery")
    check(KwikCraftDB.pendingOwnedMail["Mira-Old realm"][123].qty == 2
        and KwikCraftDB.uncertainPurchase.itemID == 123,
        "selected identity preserves mail and uncertainty after login")
    if pick and pick.rows then
        local chars = KwikCraftDB.chars
        chars["Mira"] = { professions = { Alchemy = { recipes = { [1] = {}, [2] = {} } } } }
        for i = 1, 4 do chars["Other-" .. i] = {} end
        addon:HandleSlashCommand("guide reset")
        check(pick.rows[1]:GetText():find("2 recipes"), "record size distinguishes similar names")
        click(pick.rows[1]); click(pick.nextBtn)
        check(not pick.confirm.enabled and pick.rows[1]:GetText():find("Other"), "page change clears the preview")
        click(pick.prevBtn); click(pick.rows[1])
        local saved = chars.Mira
        chars.Mira = {}
        click(pick.confirm)
        check(KwikCraftIdentityDB.key == "Mira-Old realm", "replaced records cannot be selected from a stale preview")
        chars.Mira = saved
        addon:HandleSlashCommand("guide reset")
        click(pick.rows[1]); chars.Aardvark = {}
        local pending = addon.HasPendingTransaction
        addon.HasPendingTransaction = function() return true end
        click(pick.confirm)
        check(KwikCraftIdentityDB.key == "Mira-Old realm", "an auction in progress blocks a record switch")
        addon.HasPendingTransaction = pending
        click(pick.confirm)
        check(KwikCraftIdentityDB.key == "Mira" and addon:GetCharKey() == "Mira-Old realm"
            and not saved.guide and pick.message:GetText():find("Mira-Old realm", 1, true)
                and pick.message:GetText():find("/reload"),
            "bind the exact preview despite reordering; clearly label the still-active record")
        addon:HandleSlashCommand("guide reset")
        check(not pick.confirm.enabled and pick.undo:IsShown(), "reset cannot replace a pending switch")
        click(pick.undo)
        check(KwikCraftIdentityDB.key == "Mira-Old realm" and not pick:IsShown(),
            "undo restores the previous binding")
    end
    addon:HandleSlashCommand("identity change")
    check(KwikCraftIdentityDB.chooseAgain and addon:GetCharKey() == "Mira-Old realm",
        "identity correction schedules a choice without changing the active session")
    addon.identityReady = nil
    addon.identitySessionKey = nil
    check(addon:GetCharKey() == nil, "scheduled identity correction pauses after reload")
    addon.identityAwaitingReload = nil
    KwikCraftIdentityDB = nil
    local old = KwikCraftDB.chars["Mira-Old realm"]
    KwikCraftDB.pendingOwnedMail["Mira-KC-1"] = { [111] = { qty = 1 } }
    addon:HandleSlashCommand("identity new")
    local newKey = KwikCraftIdentityDB and KwikCraftIdentityDB.key
    check(KwikCraftDB.chars[newKey].guide == true, "explicit new record starts guided")
    check(newKey and newKey ~= "Mira-Old realm" and KwikCraftDB.chars[newKey] ~= nil,
        "explicit new identity creates a separate character record")
    check(KwikCraftDB.chars["Mira-Old realm"] == old and old.marker == 42,
        "creating a new identity leaves old characters intact")
    check(newKey ~= "Mira-KC-1", "new identity avoids orphaned references outside chars")
    addon.identityAwaitingReload = nil
    KwikCraftIdentityDB = nil
    KwikCraftDB.chars = {}
    addon:HandleSlashCommand("guide reset")
    check(pick.empty and pick.empty:IsShown() and not pick.confirm.enabled,
        "empty chooser tells a new player how to begin without selecting for them")
    click(pick.newBtn); click(pick.confirm)
    check(KwikCraftIdentityDB.startGuide and addon.identityAwaitingReload and not addon:GetCharKey(),
        "creation from setup queues the guide and stays paused until reload")
    addon:HideIdentityPrompt()
    addon.identityAwaitingReload, addon.identityNeedsChoice = nil, nil
    fire("ADDON_LOADED", "KwikCraft")
    fire("PLAYER_LOGIN")
    check(addon.identityReady and not KwikCraftIdentityDB.startGuide and not pick:IsShown()
        and KwikCraftDB.chars[addon:GetCharKey()].guide, "explicit choice starts guide once without a second chooser")
    addon.identityReady, addon.identitySessionKey = nil, nil
    KwikCraftIdentityDB = nil
    KwikCraftDB = nil
    addon.identityAwaitingReload = nil
    addon.identityNeedsChoice = nil
    addon.identityAddonLoaded = nil
    _G.GetRealmName = originalRealmName
end

fire("ADDON_LOADED", "KwikCraft")
fire("PLAYER_LOGIN")

do
    local pick = addon.identityPrompt
    check(pick and pick:IsShown() and pick.rows and pick.rows[1]:GetText():find("Mira-Forever", 1, true),
        "first login offers the detected character before visiting the AH")
    if pick and pick.rows then
        pick.confirm:GetScript("OnClick")(pick.confirm)
        check(not pick:IsShown() and not addon.identityAwaitingReload, "keeping this character needs no reload")
        check(KwikCraftIdentityDB and KwikCraftIdentityDB.key == "Mira-Forever",
            "explicitly confirming the detected record remembers it even if the realm vanishes")
        fire("PLAYER_LOGIN")
        check(not pick:IsShown(), "normal logins never reopen setup")
    end
end
fire("TEST_OPEN_FACTION")

local ME = "Mira-Forever"
local ALT = "Alt-Forever"

do -- Learn without spending. Existing saves don't opt in on upgrade.
    local me, f = KwikCraftDB.chars[ME], addon.directorFrame
    check(me.guide == true and chatContains("/kcraft guide"), "new record introduces the ledger guide")
    local start = #chatLog
    fire("PLAYER_LOGIN")
    check(#chatLog == start, "returning player gets no repeated pitch")
    do
        check(f.guide:IsShown() and f.guide.title:GetText():find("profession"), "no recipes: sync first")
        f.guideBtn:GetScript("OnClick")(f.guideBtn)
        fire("AUCTION_HOUSE_CLOSED")
        fire("AUCTION_HOUSE_SHOW")
        check(me.guide == false and not f.guide:IsShown(), "hide survives the next visit")
        SlashCmdList.KWIKCRAFT("guide")
        check(f.guide:IsShown() and f.guide.title:GetText():find("profession") and addon:GetMarketKind() == "faction",
            "replay keeps the character's default house and resumes profession setup")
        me.guide = nil
        addon:InitDB()
        addon:RefreshDirectorUI()
        check(not f.guide:IsShown() and f.guideBtn:GetText() == "Guide", "existing record stays compact")
        fire("AUCTION_HOUSE_CLOSED")
        fire("TEST_OPEN_FACTION")
        f.toolsBtn:GetScript("OnClick")(f.toolsBtn)
        SlashCmdList.KWIKCRAFT("guide")
        check(f.guide:IsShown() and not f.tools:IsShown(), "explicit guide replay returns from Tools")
        f.toolsBtn:GetScript("OnClick")(f.toolsBtn)
        check(not f.guide:IsShown() and f.tools:IsShown(), "guide yields to Tools")
        f.toolsBtn:GetScript("OnClick")(f.toolsBtn)
        SlashCmdList.KWIKCRAFT("guide off")
        check(me.guide == false and not f.guide:IsShown(), "slash command turns the guide off")
        SlashCmdList.KWIKCRAFT("guide reset")
        local pick = addon.identityPrompt
        check(pick and pick:IsShown() and pick.rows and pick.confirm.enabled,
            "reset reopens chooser for an active character")
        if pick and pick.rows then
            pick.confirm:GetScript("OnClick")(pick.confirm)
            check(me.guide and f.guide:IsShown() and KwikCraftDB.chars[ME] == me,
                "reset shows guide without replacing data")
            SlashCmdList.KWIKCRAFT("guide off")
        end
    end
end

---------------------------------------------------------------------------
-- Skill sync, short names, ownership
---------------------------------------------------------------------------
check(KwikCraftDB.chars[ME].skills.Mining.rank == 130, "skill lines synced on login")
check(KwikCraftDB.chars[ME].skills.Professions == nil, "skill headers skipped")
check(addon:GetProfessionRank(ME, "Enchanting") == 80, "GetProfessionRank reads skill lines")
check(addon:GetProfessionRank(ME, "Alchemy") == nil, "missing profession returns nil")
check(addon:ShortCharName(ALT) == "Alt", "ShortCharName returns character, not realm")

check(addon:FindQualifiedChar({ prof = "Mining", rank = 125 }) == ME, "Mining 130 qualifies for 125")
check(addon:FindQualifiedChar({ prof = "Mining", rank = 175 }) == nil, "Mining 130 blocked from 175")
check(addon:FindQualifiedChar(nil) == ME, "no requirement means current character")

-- Learned recipe beats rank once the profession window is synced
KwikCraftDB.chars[ME].professions.Mining = {
    curRank = 130, maxRank = 150,
    recipes = { [2840] = { name = "Copper Bar", skillType = "trivial", reagents = { { itemID = 2770, count = 1 } } } },
}
check(addon:FindQualifiedChar({ prof = "Mining", rank = 125 }, 3575) == nil,
    "synced window without Iron Bar blocks iron smelting despite rank")
check(addon:FindQualifiedChar({ prof = "Mining", rank = 1 }, 2840) == ME, "learned Copper Bar qualifies")

-- Alt only counts with includeAlts
KwikCraftDB.chars[ALT] = {
    skills = { Alchemy = { rank = 150, maxRank = 225 } },
    professions = {
        Tailoring = {
            curRank = 120, maxRank = 150,
            recipes = {
                [4343] = { name = "Brown Linen Pants", skillType = "trivial", avgMade = 1, yieldVerified = true,
                    reagents = { { itemID = 2996, name = "Bolt of Linen Cloth", count = 2 },
                        { itemID = 2320, name = "Coarse Thread", count = 1 } } },
                [5000] = { name = "Fancy Robe", skillType = "trivial", avgMade = 1, yieldVerified = true,
                    reagents = { { itemID = 2996, name = "Bolt of Linen Cloth", count = 1 } } },
            },
        },
    },
}
check(addon:FindQualifiedChar({ prof = "Alchemy", rank = 130 }, 6371) == nil, "alt ignored with includeAlts off")
KwikCraftDB.includeAlts = true
check(addon:FindQualifiedChar({ prof = "Alchemy", rank = 130 }, 6371) == ALT, "alt qualifies with includeAlts on")
KwikCraftDB.includeAlts = false

---------------------------------------------------------------------------
-- Conversion and disenchant gating in EvaluateTasks
---------------------------------------------------------------------------
local function price(id, p)
    addon:GetMarketData().prices[id] = { minPrice = p, totalQuantity = 100, timestamp = serverNow }
end
price(2770, 10);   price(2840, 1000)    -- copper ore -> bar (learned)
price(3858, 10);   price(3860, 5000)    -- mithril (rank too low)
price(6359, 10);   price(6371, 3000)    -- firefin -> fire oil (alt alchemy)
price(16203, 100); price(16202, 5000)   -- greater -> lesser eternal (anyone)
price(3836, 1000)                       -- green iron bracers (Enchanting 75)
price(11083, 5000); price(11082, 9000); price(11084, 5000)
price(7919, 1000)                       -- heavy mithril pants (Enchanting 150)
price(11176, 9000); price(11175, 20000); price(11177, 9000)

local function findTask(recipeName)
    for i = 1, #addon.activeTasks do
        if addon.activeTasks[i].recipeName == recipeName then
            return addon.activeTasks[i]
        end
    end
    return nil
end

addon:EvaluateTasks()
check(findTask("Smelt Copper Bar (20x)") ~= nil, "learned smelting conversion offered")
check(findTask("Smelt Mithril Bar (20x)") == nil, "unqualified smelting conversion hidden")
check(findTask("Convert Firefin Snapper -> Fire Oil (10x)") == nil, "alt-only conversion hidden with alts off")
check(findTask("Split Greater Eternal Essence (5x)") ~= nil, "essence split offered without profession")
check(findTask("DE: Green Iron Bracers (31-35)") ~= nil, "disenchant within Enchanting rank offered")
check(findTask("DE: Heavy Mithril Pants (46-50)") == nil, "disenchant above Enchanting rank hidden")

local pool = {}
for _, key in ipairs(addon:BuildTargetItemPool()) do
    pool[key.itemID] = true
end
check(pool[2770] and not pool[3858], "scan pool skips unqualified conversion items")
check(not pool[7919], "scan pool skips disenchant targets above rank")

KwikCraftDB.includeAlts = true
price(2996, 400); price(5000, 100000)
addon:EvaluateTasks()
local oilTask = findTask("Convert Firefin Snapper -> Fire Oil (10x)")
check(oilTask and oilTask.isAltTask and oilTask.ownerName == "Alt", "alt conversion owned by alt short name")
local robeTask = findTask("Fancy Robe")
check(robeTask and robeTask.isAltTask and robeTask.ownerName == "Alt", "alt recipe task owner is character name")
KwikCraftDB.includeAlts = false

---------------------------------------------------------------------------
-- Trainer recording
---------------------------------------------------------------------------
local services = {
    { name = "Tailoring Recipes", category = "header" },
    { name = "Journeyman Tailoring", category = "available", rank = "Journeyman", fee = 500,
        isProfession = true, skill = "Tailoring", req = 50 },
    { name = "Expert Tailor", category = "available", rank = "Expert", fee = 1000,
        isProfession = false, skill = "Tailoring", req = 125 },
    { name = "Woolen Cape", category = "available", fee = 450, skill = "Tailoring", req = 75, spellID = 2402,
        link = "|Hitem:2584::::::::|h[Woolen Cape]|h",
        reagents = "Reagents: |cffffffffWool Cloth (3)|r, Coarse Thread (2)" },
    { name = "Gray Woolen Shirt", category = "used", fee = 300, skill = "Tailoring", req = 70, spellID = 2406 },
    { name = "Spidersilk Boots", category = "unavailable", fee = 2000, skill = "Tailoring", req = 200, spellID = 3855 },
    { name = "Brown Linen Pants", category = "available", fee = 100, skill = "Tailoring", req = 30, spellID = 3914 },
    { name = "Red Linen Bag", category = "available", fee = 200, skill = "Tailoring", req = 70, spellID = 6686,
        reagents = "Reagents: Mystery Cloth (4)" },
}
_G.IsTradeskillTrainer = function() return true end
_G.GetNumTrainerServices = function() return #services end
_G.GetTrainerServiceInfo = function(i)
    local s = services[i]
    return s.name, s.category, nil, nil, s.rank
end
_G.GetTrainerServiceCost = function(i) return services[i].fee or 0, services[i].isProfession or false end
_G.GetTrainerServiceSkillReq = function(i)
    local s = services[i]
    if s.skill then return s.skill, s.req, true end
    return nil
end
_G.GetTrainerServiceItemLink = function(i) return services[i].link end
_G.C_TooltipInfo = {
    GetTrainerService = function(i)
        local s = services[i]
        local lines = { { leftText = s.name } }
        if s.reagents then
            tinsert(lines, { leftText = s.reagents })
        end
        return { id = s.spellID, lines = lines }
    end,
}

_G.GetRealZoneText = function() return "Home City" end
fire("TRAINER_SHOW")
local tailoring = KwikCraftDB.trainerRecipes.Tailoring
local recordedCount = 0
for _ in pairs(tailoring or {}) do
    recordedCount = recordedCount + 1
end
check(recordedCount == 5, "trainer records 5 recipes, skipping header and rank-up (got " .. recordedCount .. ")")
check(chatContains("Recorded 5 Tailoring trainer recipes"), "trainer scan announces recording")
do
    local rec = KwikCraftDB.chars[ME]
    rec.quietSync = true
    local before = #chatLog
    fire("TRAINER_SHOW")
    check(#chatLog == before, "quiet notices suppress automatic trainer messages")
    rec.quietSync = nil
end
local cape = tailoring[2402]
check(cape and cape.outputItemID == 2584 and cape.reqRank == 75 and cape.fee == 450, "offer core fields recorded")
check(cape and cape.availabilityBy[ME].zone == "Home City", "remember trainer location per character")
check(cape and cape.trainer == "Trainer Joe" and cape.observedAt == serverNow,
    "trainer provenance includes the observed trainer and time")
check(cape and cape.availabilityBy and cape.availabilityBy[ME]
    and cape.availabilityBy[ME].status == "available" and cape.availabilityBy[ME].observedAt == serverNow,
    "trainer availability is recorded per character as a dated observation")
_G.GetRealZoneText = nil
services[4].category = "unavailable"
fire("TRAINER_UPDATE")
check(cape.availabilityBy[ME].status == "unavailable", "trainer unavailability is preserved for this character")
services[4].category = "available"
fire("TRAINER_UPDATE")
check(cape and cape.reagents and #cape.reagents == 2 and cape.reagents[1].itemID == 2592
    and cape.reagents[1].count == 3 and cape.reagents[2].itemID == 2320, "tooltip reagents parsed and resolved")
check(tailoring[2406].knownBy[ME] == true, "used service marked known for this character")

local chatBefore = #chatLog
fire("TRAINER_UPDATE")
check(#chatLog == chatBefore, "repeat TRAINER_UPDATE does not spam chat")

---------------------------------------------------------------------------
-- Suggested recipes
---------------------------------------------------------------------------
price(2592, 100); price(2584, 5000); price(4343, 3000)
local list = addon:GetSuggestedRecipes()
local names = {}
for i = 1, #list do
    names[list[i].name] = list[i]
end
check(#list == 3, "three eligible unlearned suggestions (got " .. #list .. ")")
check(names["Spidersilk Boots"] == nil, "recipe above rank not suggested")
check(names["Gray Woolen Shirt"] == nil, "known recipe not suggested")
check(names["Woolen Cape"] and names["Woolen Cape"].acquisitionSource == "TRAIN",
    "a trainer-scanned service has a Train observation")
check(list[1].name == "Brown Linen Pants" and list[1].netProfit == 2040 and list[1].dataFromAlt,
    "a fully known alt recipe is ranked by estimated per-craft margin")
check(list[2].name == "Woolen Cape" and list[2].netProfit == nil,
    "trainer-only offer with unknown yield is not assigned a guessed value")
check(list[3].name == "Red Linen Bag" and list[3].netProfit == nil and list[3].likelySkillUp,
    "unresolved reagent leaves suggestion unpriced, flagged likely skill-up")

pool = {}
for _, key in ipairs(addon:BuildTargetItemPool()) do
    pool[key.itemID] = true
end
check(pool[2584] and pool[4343] and pool[2592], "suggestion outputs and reagents join scan pool")

chatLog = {}
SlashCmdList["KWIKCRAFT"]("suggest")
check(chatContains("Suggested Recipes (3 candidates"),
    "/kcraft suggest prints candidates without claiming current eligibility")
check(chatContains("Brown Linen Pants") and chatContains("fee back in 1"), "/kcraft suggest prints ranked line")
check(chatContains("unknown (recipe/yield or fresh prices missing)"), "/kcraft suggest marks unknown suggestions")

-- Learned recipes drop out of suggestions once synced
KwikCraftDB.chars[ME].professions.Tailoring = {
    curRank = 80, maxRank = 150,
    recipes = { [2584] = { name = "Woolen Cape", skillType = "medium", reagents = { { itemID = 2592, count = 3 } } } },
}
list = addon:GetSuggestedRecipes()
check(#list == 2 and list[1].name ~= "Woolen Cape", "synced learned recipe removed from suggestions")

local savedTrainer = KwikCraftDB.trainerRecipes
KwikCraftDB.trainerRecipes = {}
chatLog = {}
addon:PrintSuggestedRecipes()
check(chatContains("No trainer data yet"), "empty trainer data explains next step")
KwikCraftDB.trainerRecipes = savedTrainer

---------------------------------------------------------------------------
-- UI wiring
---------------------------------------------------------------------------
fire("AUCTION_HOUSE_SHOW")
check(addon.directorFrame and addon.directorFrame.shown, "director frame shown on AH open")
local learnBtn = frames["KwikCraftLearnButton"]
check(learnBtn and learnBtn.text == "Learn", "Learn button created")
check(learnBtn.tooltipText and learnBtn.tooltipText:find("catalog", 1, true),
    "Learn help describes catalog as well as trainer candidates")
chatLog = {}
addon:HandleSlashCommand("suggest")
check(chatContains("Suggested Recipes"), "suggest retains chat output")
wipe(chatLog)
learnBtn.scripts.OnClick()
check(addon.learnPanel and addon.learnPanel:IsShown() and #chatLog == 0, "Learn opens a quiet recipe panel")
if addon.learnPanel then addon.learnPanel:Hide() end
addon:HandleSlashCommand("suggest")
check(chatContains("[Train: observed]") and chatContains("availability unverified"),
    "suggest labels trainer observations without promising current availability")
check(chatContains("last trainer status") and chatContains("eligibility unknown"),
    "Learn shows dated historical status and does not imply current eligibility")

do -- Rank by estimated per-craft margin, with explicit provenance and unknowns last
    local savedOffers = KwikCraftDB.trainerRecipes
    local me, alt = KwikCraftDB.chars[ME], KwikCraftDB.chars[ALT]
    local oldMe, oldAlt = me.professions.ValueFixture, alt.professions.ValueFixture
    me.professions.ValueFixture = { curRank = 100, maxRank = 150, recipes = {} }
    local entries = {
        { "Alpha", 991001, 10000 }, { "Beta", 991002, 10000 },
        { "Loss", 991003, 100 }, { "Stale", 991004, 50000 },
    }
    local offers, known = {}, {}
    for _, v in ipairs(entries) do
        offers[v[1]] = { name = v[1], outputItemID = v[2], reqRank = 90, fee = 6000, trainer = "Fixture" }
        known[v[2]] = { name = v[1], avgMade = 1, reagents = { { itemID = 991010, count = 1 } } }
        price(v[2], v[3])
    end
    offers.Unknown = { name = "Unknown", outputItemID = 991005, reqRank = 90, fee = 0,
        reagents = { { itemID = 991010, count = 1 } } }
    offers.Conflict = { name = "Conflict", outputItemID = 991006, reqRank = 90, fee = 0 }
    known[991007] = { name = "Conflict", avgMade = 1, reagents = { { itemID = 991010, count = 1 } } }
    price(991006, 10000)
    offers.Zero = { name = "Zero", outputItemID = 991008, reqRank = 90, fee = 100 }
    known[991008] = { name = "Zero", avgMade = 1, reagents = { { itemID = 991011, count = 1 } } }
    price(991008, 20000); price(991011, 19000)
    price(991010, 1000)
    addon:GetMarketData().prices[991004].timestamp = serverNow - 100000
    KwikCraftDB.trainerRecipes = { ValueFixture = offers }
    alt.professions.ValueFixture = { recipes = known }
    local ranked = addon:GetSuggestedRecipes()
    check(#ranked == 7 and ranked[1].name == "Alpha" and ranked[2].name == "Beta"
        and ranked[3].name == "Zero" and ranked[3].netProfit == 0
        and ranked[4].name == "Loss" and ranked[4].netProfit < 0,
        "priced values including zero sort descending with deterministic ties ahead of unknowns")
    check(ranked[5].netProfit == nil and ranked[6].netProfit == nil and ranked[7].netProfit == nil,
        "conflicting recipe output, stale prices and unverified trainer yield remain unknown")
    check(ranked[1].priceAge ~= nil and ranked[1].dataFromAlt,
        "priced suggestion records price age and recipe source")
    do
        wipe(chatLog)
        addon:HandleSlashCommand("learn")
        local book = addon.learnPanel
        check(book and book:IsShown() and #chatLog == 0, "learn slash opens ranked rows without chat")
        if book then
            check(book.rows[1].detail:GetText():find("skill%-up"), "skill-up hint visible without opening chat")
            check(book.rows[1].title:GetText() == "Alpha" and book.rows[1].value:GetText() == "+85s"
                and book.rows[3].value:GetText() == "0c" and book.rows[4].value:GetText():find("-")
                and book.rows[5].value:GetText() == "Unknown", "show net per craft with losses, zero and unknown")
            book.filters.profit:GetScript("OnClick")()
            check(book.rows[2].suggestion.name == "Beta" and not book.rows[3]:IsShown(), "positive estimates only")
            book.filters.all:GetScript("OnClick")()
            book.close:GetScript("OnClick")()
            check(not book:IsShown(), "dismiss recipe window")
        end
    end
    check(ranked[1].acquisitionSource == "UNKNOWN",
        "an AH price for a crafted output does not establish how to acquire the recipe")
    offers.Alpha.observedAt, offers.Alpha.trainer = serverNow, ""
    local noTrainer = addon:GetSuggestedRecipes()
    check(noTrainer[1].acquisitionSource == "UNKNOWN", "timestamp alone is not trainer provenance")
    offers.Alpha.trainer, offers.Alpha.observedAt = "Fixture", 0
    noTrainer = addon:GetSuggestedRecipes()
    check(noTrainer[1].acquisitionSource == "UNKNOWN", "trainer name without a valid observation time is unknown")
    offers.Alpha.trainer, offers.Alpha.observedAt = "Fixture", nil
    check(ranked[1].netProfit == 8500 and ranked[1].fee == 6000 and ranked[1].paybackCrafts == 1,
        "training fee stays separate from the per-craft margin and is used only for estimated payback")
    KwikCraftDB.chars["Other-Fixture"] = { professions = { ValueFixture = { recipes = {
        [991001] = { name = "Alpha", avgMade = 2, reagents = { { itemID = 991010, count = 1 } } },
    } } } }
    local ambiguous = addon:GetSuggestedRecipes()
    local ambiguousAlpha
    for _, suggestion in ipairs(ambiguous) do if suggestion.name == "Alpha" then ambiguousAlpha = suggestion end end
    check(ambiguousAlpha and ambiguousAlpha.netProfit == nil,
        "conflicting known recipe yields are unknown rather than picked arbitrarily")
    local otherRecipe = KwikCraftDB.chars["Other-Fixture"].professions.ValueFixture.recipes[991001]
    otherRecipe.avgMade = 1
    otherRecipe.reagents[1].count = 2
    ambiguous = addon:GetSuggestedRecipes()
    for _, suggestion in ipairs(ambiguous) do if suggestion.name == "Alpha" then ambiguousAlpha = suggestion end end
    check(ambiguousAlpha and ambiguousAlpha.netProfit == nil, "conflicting reagent counts leave value unknown")
    otherRecipe.reagents[1].count = 1
    ambiguous = addon:GetSuggestedRecipes()
    for _, suggestion in ipairs(ambiguous) do if suggestion.name == "Alpha" then ambiguousAlpha = suggestion end end
    check(ambiguousAlpha and ambiguousAlpha.netProfit == 8500, "matching duplicate recipe observations remain priced")
    KwikCraftDB.chars["Other-Fixture"] = nil
    offers.NoOutput = { name = "No Output", reqRank = 90, fee = 0 }
    known[-991] = { name = "No Output", avgMade = 1, reagents = { { itemID = 991010, count = 1 } } }
    local oldResolve = addon.ResolveItemIDByName
    addon.ResolveItemIDByName = function(self, name)
        if name == "No Output" then return 991001 end
        return oldResolve(self, name)
    end
    local noOutput = addon:GetSuggestedRecipes()
    local foundNoOutput
    for _, suggestion in ipairs(noOutput) do if suggestion.name == "No Output" then foundNoOutput = suggestion end end
    check(foundNoOutput and foundNoOutput.netProfit == nil,
        "a name-resolved item cannot turn an outputless recipe into an estimated item sale")
    addon.ResolveItemIDByName = oldResolve
    offers.NoOutput, known[-991] = nil, nil
    addon:GetMarketData().prices[991010].timestamp = serverNow - 7200
    local staleInputs = addon:GetSuggestedRecipes()
    local alpha
    for _, suggestion in ipairs(staleInputs) do if suggestion.name == "Alpha" then alpha = suggestion end end
    check(alpha and alpha.netProfit == nil, "stale reagent prices make the value unknown")
    price(991010, 1000)
    local oldAuctionator = Auctionator
    _G.Auctionator = { API = { v1 = { GetAuctionPriceByItemID = function(_, id)
        return id == 991004 and 50000 or nil
    end } } }
    local external = addon:GetSuggestedRecipes()
    local staleValue
    for _, suggestion in ipairs(external) do
        if suggestion.name == "Stale" then staleValue = suggestion.netProfit end
    end
    check(staleValue == nil, "an unscoped Auctionator price cannot rank a recipe")
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    check(not chatContains("Auctionator estimate"), "Learn only labels prices scoped to this market")
    _G.Auctionator = oldAuctionator
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    check(chatContains("estimated") and chatContains("per craft") and chatContains("one-time")
        and chatContains("unknown") and chatContains("scan"),
        "suggest command explains estimate, fee, source age and unknown fallback")
    check(chatContains("[Source: unknown]") and not chatContains("[AH"),
        "suggest command does not label crafted-output prices as recipe AH availability")
    local positions = {}
    for i, message in ipairs(chatLog) do
        for _, name in ipairs({ "Alpha", "Beta", "Zero", "Loss", "Conflict", "Stale", "Unknown" }) do
            if message:find(name, 1, true) then positions[name] = i end
        end
    end
    check(positions.Alpha and positions.Beta and positions.Zero and positions.Loss and positions.Unknown
        and positions.Alpha < positions.Beta and positions.Beta < positions.Zero
        and positions.Zero < positions.Loss and positions.Loss < positions.Unknown,
        "suggest command prints priced positive, zero and negative margins before unknowns in value order")
    me.professions.ValueFixture, alt.professions.ValueFixture = oldMe, oldAlt
    KwikCraftDB.trainerRecipes = savedOffers
    for _, id in ipairs({ 991001, 991002, 991003, 991004, 991005, 991006, 991007, 991008, 991010, 991011 }) do
        addon:GetMarketData().prices[id] = nil
    end
end
fire("AUCTION_HOUSE_CLOSED")
check(not addon.directorFrame.shown, "director frame hidden on AH close")
fire("TEST_OPEN_FACTION")

---------------------------------------------------------------------------
-- Pricing helpers, ledger, history
---------------------------------------------------------------------------
_G.Auctionator = { API = { v1 = { GetAuctionPriceByItemID = function(callerID, itemID)
    if callerID == "KwikCraft" and itemID == 13463 then return 6125 end
    return nil
end } } }
local atrPrice, atrQty = addon:GetCachedMinPrice(13463)
check(atrPrice == nil and atrQty == 0, "an unscoped Auctionator price is not used when uncached")
check(addon:GetCachedMinPrice(2770) == 10, "local cache wins over Auctionator")
_G.Auctionator = { API = { v1 = { GetAuctionPriceByItemID = function() error("boom") end } } }
check(addon:GetCachedMinPrice(99999) == nil, "unscoped Auctionator prices are ignored without calling its API")
_G.Auctionator = nil

addon:RecordLedgerEvent("BUY", 5000, 5, 2592)
addon:RecordLedgerEvent("POST", 9000, 1, 2584)
check(KwikCraftDB.ledger.spent == 5000 and KwikCraftDB.ledger.posted == 9000, "ledger records buys and posts")

for i, p in ipairs({ 100, 120, 110 }) do
    addon:RecordPriceSample(13463, p, serverNow + i * 86400)
end
check(addon:GetHistoricalMedianPrice(13463) == 110, "historical median computed")
addon:RecordPriceSample(13463, 90, serverNow + 3 * 86400 + 600)
addon:RecordPriceSample(13463, 300, serverNow + 3 * 86400 + 1200)
check(#addon:GetMarketData().priceHistory[13463] == 3 and addon:GetMarketData().priceHistory[13463][3].price == 90,
    "prices seen in one market visit count as a single sample holding the lowest")

---------------------------------------------------------------------------
-- Price freshness
---------------------------------------------------------------------------
addon:GetMarketData().prices[40001] = { minPrice = 500, totalQuantity = 9, timestamp = serverNow - 7200 }
addon:GetMarketData().prices[40002] = { minPrice = 700, totalQuantity = 9, timestamp = serverNow - 600 }
check(addon:GetCachedMinPrice(40001) == nil, "price older than the stale limit is not used")
check(addon:GetCachedMinPrice(40002) == 700, "recent price is used")
local staleInfo, freshInfo = addon:GetPriceInfo(40001), addon:GetPriceInfo(40002)
check(staleInfo.fresh == false and staleInfo.age == 7200 and staleInfo.source == "scan",
    "stale price labelled with age")
check(freshInfo.fresh == true and freshInfo.age == 600, "fresh price labelled with age")
check(addon:GetPriceInfo(40099) == nil, "unknown item has no price info")
_G.Auctionator = { API = { v1 = { GetAuctionPriceByItemID = function() return 900 end } } }
local estInfo = addon:GetPriceInfo(40099)
check(estInfo == nil, "unscoped Auctionator price is not returned by the scoped lookup")
check(addon:GetCachedMinPrice(40001) == nil, "a stale scoped scan cannot fall back to an unscoped estimate")
_G.Auctionator = nil
check(addon:FormatAge(30) == "just now" and addon:FormatAge(600) == "10m" and addon:FormatAge(7200) == "2h"
    and addon:FormatAge(200000) == "2d", "FormatAge buckets")

price(2770, 10); price(2840, 1000)
addon:GetMarketData().prices[2770].timestamp = serverNow - 900
addon:EvaluateTasks()
local copperTask = findTask("Smelt Copper Bar (20x)")
check(copperTask and copperTask.priceAge == 900 and copperTask.usesEstimate == false,
    "task carries the age of its oldest price")
addon:GetMarketData().prices[2840].timestamp = serverNow - 7200
addon:EvaluateTasks()
check(findTask("Smelt Copper Bar (20x)") == nil, "task with a stale output price is dropped")
price(2770, 10); price(2840, 1000)

check(addon:RegisterEvent("NOT_A_REAL_EVENT", function() end) == false and addon.unsupportedEvents.NOT_A_REAL_EVENT,
    "unsupported client event is recorded, not fatal")

-- Gold-first ranking: a break-even skill-up no longer outranks a profitable flip
KwikCraftDB.chars[ME].professions.Tailoring = {
    curRank = 80, maxRank = 150,
    recipes = { [40010] = { name = "Practice Shirt", skillType = "optimal", avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 40011, name = "Practice Cloth", count = 1 } } } },
}
price(40010, 1000); price(40011, 1000)
addon:EvaluateTasks()
local skillTask, copperRank, skillRank = findTask("Practice Shirt"), nil, nil
for i = 1, #addon.activeTasks do
    if addon.activeTasks[i].recipeName == "Smelt Copper Bar (20x)" then copperRank = i end
    if addon.activeTasks[i] == skillTask then skillRank = i end
end
check(skillTask and skillTask.taskType == addon.TASK_TYPES.SKILL_UP, "loss-tolerant skill-up is still offered")
check(copperRank and skillRank and copperRank < skillRank, "profitable flip ranks above a break-even skill-up")
KwikCraftDB.chars[ME].professions.Tailoring = nil

---------------------------------------------------------------------------
-- Purchases: quote, confirm, server-reported result
---------------------------------------------------------------------------
local ahCalls = {}
local function called(name)
    local n = 0
    for i = 1, #ahCalls do
        if ahCalls[i][1] == name then n = n + 1 end
    end
    return n
end
local function lastCall(name)
    for i = #ahCalls, 1, -1 do
        if ahCalls[i][1] == name then return ahCalls[i] end
    end
end
local commodityTiers = { { unitPrice = 10, quantity = 30 }, { unitPrice = 50, quantity = 100 } }
local itemListings = {}
local money = 1000000
_G.GetMoney = function() return money end
_G.C_AuctionHouse = {
    GetNumCommoditySearchResults = function() return #commodityTiers end,
    GetCommoditySearchResultInfo = function(_, i) return commodityTiers[i] end,
    GetNumItemSearchResults = function() return #itemListings end,
    GetItemSearchResultInfo = function(_, i) return itemListings[i] end,
    StartCommoditiesPurchase = function(id, qty) tinsert(ahCalls, { "Start", id, qty }) end,
    ConfirmCommoditiesPurchase = function(id, qty) tinsert(ahCalls, { "Confirm", id, qty }) end,
    CancelCommoditiesPurchase = function() tinsert(ahCalls, { "CancelQuote" }) end,
    PlaceBid = function(id, amount) tinsert(ahCalls, { "PlaceBid", id, amount }) end,
    PostCommodity = function(_, dur, qty, unit) tinsert(ahCalls, { "PostCommodity", dur, qty, unit }) end,
    PostItem = function(_, dur, qty, bid, buyout) tinsert(ahCalls, { "PostItem", dur, qty, bid, buyout }) end,
    MakeItemKey = function(id) return { itemID = id } end,
}
local function resetLedger()
    KwikCraftDB.ledger = { spent = 0, posted = 0, purchases = 0, posts = 0 }
end

local buyTask = { targetItemID = 2770, targetItemName = "Copper Ore", maxUnitBuy = 12, needQty = 20 }
resetLedger()
check(addon:ExecuteTaskCommodityPurchase(buyTask) == false and called("Start") == 0,
    "purchase refused without a live listing check")
buyTask.verifiedCheapQty = 30
buyTask.verifiedAt = serverNow - 500
check(addon:ExecuteTaskCommodityPurchase(buyTask) == false and called("Start") == 0,
    "purchase refused when the listing check is too old")

buyTask.verifiedAt = serverNow
buyTask.verifiedItemID = buyTask.targetItemID
check(addon:ExecuteTaskCommodityPurchase(buyTask) == true and called("Start") == 1 and lastCall("Start")[3] == 20,
    "first click requests a quote for the needed quantity")
check(addon:GetPurchaseStage(buyTask) == "QUOTING" and called("Confirm") == 0, "no confirmation before the quote")
check(addon:ExecuteTaskCommodityPurchase(buyTask) == false and called("Start") == 1 and called("Confirm") == 0,
    "clicking again while the quote is pending does nothing")
fire("COMMODITY_PURCHASE_SUCCEEDED")
check(KwikCraftDB.ledger.spent == 0 and addon:GetPurchaseStage(buyTask) == "QUOTING",
    "success before quote or confirmation is ignored")
fire("COMMODITY_PRICE_UPDATED", 11, 220)
fire("COMMODITY_PURCHASE_SUCCEEDED")
check(KwikCraftDB.ledger.spent == 0 and addon:GetPurchaseStage(buyTask) == "QUOTED",
    "success after quote but before confirmation is ignored")
check(addon:GetPurchaseStage(buyTask) == "QUOTED" and called("Confirm") == 0,
    "quote within limit waits for a click instead of confirming itself")
check(KwikCraftDB.ledger.spent == 0, "nothing recorded at quote time")
check(addon:ExecuteTaskCommodityPurchase(buyTask) == true and called("Confirm") == 1 and lastCall("Confirm")[3] == 20,
    "second click confirms the quoted quantity")
check(KwikCraftDB.ledger.spent == 0 and (buyTask.purchasedQty or 0) == 0,
    "nothing recorded until the server reports success")
fire("COMMODITY_PURCHASE_SUCCEEDED")
check(KwikCraftDB.ledger.spent == 220 and KwikCraftDB.ledger.purchases == 20,
    "success records the quoted total, not the limit price")
check(buyTask.purchasedQty == 20 and addon:GetPurchaseStage(buyTask) == nil and buyTask.verifiedAt == nil,
    "success credits the task and clears the listing check")

-- Quote above the limit
buyTask.verifiedCheapQty = 30; buyTask.verifiedAt = serverNow; buyTask.verifiedItemID = buyTask.targetItemID
addon:ExecuteTaskCommodityPurchase(buyTask)
fire("COMMODITY_PRICE_UPDATED", 14, 280)
check(addon:GetPurchaseStage(buyTask) == nil and called("Confirm") == 1 and called("CancelQuote") == 1,
    "quote above the limit is cancelled, never confirmed")
check(chatContains("Quote rejected"), "over-limit quote is explained")

-- Server failure after confirm
buyTask.verifiedCheapQty = 30; buyTask.verifiedAt = serverNow; buyTask.verifiedItemID = buyTask.targetItemID
addon:ExecuteTaskCommodityPurchase(buyTask)
fire("COMMODITY_PRICE_UPDATED", 10, 200)
addon:ExecuteTaskCommodityPurchase(buyTask)
fire("COMMODITY_PURCHASE_FAILED")
check(KwikCraftDB.ledger.spent == 220 and buyTask.purchasedQty == 20 and addon:GetPurchaseStage(buyTask) == nil,
    "failed purchase records nothing")

-- Not enough gold at confirm time
buyTask.verifiedCheapQty = 30; buyTask.verifiedAt = serverNow; buyTask.verifiedItemID = buyTask.targetItemID
addon:ExecuteTaskCommodityPurchase(buyTask)
fire("COMMODITY_PRICE_UPDATED", 10, 200)
money = 50
local confirmsBefore = called("Confirm")
check(addon:ExecuteTaskCommodityPurchase(buyTask) == false and called("Confirm") == confirmsBefore
    and addon:GetPurchaseStage(buyTask) == nil, "confirm refused without enough gold")
money = 1000000

-- No stock under the limit in the live tiers
commodityTiers = { { unitPrice = 40, quantity = 100 } }
buyTask.verifiedCheapQty = 30; buyTask.verifiedAt = serverNow; buyTask.verifiedItemID = buyTask.targetItemID
local startsBefore = called("Start")
check(addon:ExecuteTaskCommodityPurchase(buyTask) == false and called("Start") == startsBefore,
    "purchase aborted when live tiers moved above the limit")
commodityTiers = { { unitPrice = 10, quantity = 30 }, { unitPrice = 50, quantity = 100 } }

-- Closing the AH drops an unconfirmed quote
buyTask.verifiedCheapQty = 30; buyTask.verifiedAt = serverNow; buyTask.verifiedItemID = buyTask.targetItemID
addon:ExecuteTaskCommodityPurchase(buyTask)
fire("AUCTION_HOUSE_CLOSED")
check(addon:HasPendingTransaction() == false, "closing the AH clears pending requests")
fire("COMMODITY_PURCHASE_SUCCEEDED")
check(KwikCraftDB.ledger.spent == 220, "stray success event without a pending purchase records nothing")
fire("TEST_OPEN_FACTION")

-- Inspecting again abandons an unconfirmed quote
_G.C_AuctionHouse.SendSearchQuery = function() end
buyTask.verifiedCheapQty = 30; buyTask.verifiedAt = serverNow; buyTask.verifiedItemID = buyTask.targetItemID
addon:ExecuteTaskCommodityPurchase(buyTask)
fire("COMMODITY_PRICE_UPDATED", 10, 200)
addon:InspectTaskCommodity(buyTask)
check(addon:GetPurchaseStage(buyTask) == nil and buyTask.verifiedAt == nil,
    "re-inspecting drops the unconfirmed quote and the old listing check")
buyTask.isVerifying = false

-- Item buyout: cheapest qualifying listing, never our own, recorded on completion
resetLedger()
itemListings = {
    { auctionID = 71, buyoutAmount = 900, quantity = 1 },
    { auctionID = 72, buyoutAmount = 400, quantity = 1, containsOwnerItem = true },
    { auctionID = 73, buyoutAmount = 600, quantity = 1 },
    { auctionID = 74, buyoutAmount = 5000, quantity = 1 },
}
local itemTask = { targetItemID = 3836, targetItemName = "Green Iron Bracers", maxUnitBuy = 1000, needQty = 1,
    isNonCommodity = true, verifiedCheapQty = 2, verifiedAt = serverNow, verifiedItemID = 3836 }
do
    local count = called("PlaceBid")
    itemTask.bestAuctionID, itemTask.bestBuyoutAmount, itemTask.bestAuctionQty = 71, 900, 1
    check(not addon:ExecuteTaskCommodityPurchase(itemTask) and called("PlaceBid") == count,
        "a different live listing cannot inherit approval, even if cheaper")
    check(itemTask.bestAuctionID == 73 and itemTask.bestBuyoutAmount == 600,
        "the new listing is available for a separate decision")
end
check(addon:ExecuteTaskCommodityPurchase(itemTask) == true and lastCall("PlaceBid")[2] == 73
    and lastCall("PlaceBid")[3] == 600, "buyout picks the cheapest listing that is not ours")
check(KwikCraftDB.ledger.spent == 0 and addon:GetPurchaseStage(itemTask) == "BIDDING",
    "buyout not recorded until the server confirms")
fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 999)
check(KwikCraftDB.ledger.spent == 0, "completion for a different auction is ignored")
fire("AUCTION_HOUSE_PURCHASE_COMPLETED")
check(KwikCraftDB.ledger.spent == 0 and addon:GetPurchaseStage(itemTask) == "BIDDING",
    "completion without the matching auction ID cannot credit a pending buyout")
fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 73)
check(KwikCraftDB.ledger.spent == 600 and itemTask.purchasedQty == 1, "buyout recorded on completion")

itemTask.verifiedCheapQty = 1; itemTask.verifiedAt = serverNow; itemTask.verifiedItemID = itemTask.targetItemID
addon:ExecuteTaskCommodityPurchase(itemTask)
fire("AUCTION_HOUSE_SHOW_ERROR")
check(KwikCraftDB.ledger.spent == 600 and addon:HasPendingTransaction() == false,
    "AH error clears the buyout without recording it")
check(KwikCraftDB.uncertainPurchase and KwikCraftDB.uncertainPurchase.auctionID == 73,
    "generic AH error keeps the buyout outcome uncertain")
addon:HandleSlashCommand("reconcile checked")

itemListings = { { auctionID = 75, buyoutAmount = 1001, quantity = 10 } }
itemTask.needQty = 1
itemTask.verifiedCheapQty = 10; itemTask.verifiedAt = serverNow
do
    local before = called("PlaceBid")
    check(not addon:ExecuteTaskCommodityPurchase(itemTask) and called("PlaceBid") == before,
        "ten grouped items above the limit are not each a tenth of the price")
end
itemListings = { { auctionID = 75, buyoutAmount = 21, quantity = 2 } }
do
    local none = addon:ComputeItemSearchDepth(3836, 20)
    local units, each, id, buyout, buys = addon:ComputeItemSearchDepth(3836, 21, 1)
    check(none == 0 and units == 2 and each == 21 and id == 75 and buyout == 21 and buys == 1,
        "a grouped listing is priced per item and bought one at a time")
end
addon:GetMarketData().prices[3836] = { minPrice = 90, timestamp = serverNow - 7200 }
itemListings = {}
addon:ComputeItemSearchDepth(3836, 10)
check(addon:GetMarketData().prices[3836].timestamp == serverNow - 7200,
    "empty item inspection does not make an old cached price fresh")
itemListings = { { auctionID = 74, buyoutAmount = 5000, quantity = 1 } }
itemTask.verifiedCheapQty = 1; itemTask.verifiedAt = serverNow; itemTask.verifiedItemID = itemTask.targetItemID
local bidsBefore = called("PlaceBid")
check(addon:ExecuteTaskCommodityPurchase(itemTask) == false and called("PlaceBid") == bidsBefore,
    "buyout aborted when no listing is within the limit")

---------------------------------------------------------------------------
-- Posting: listing type, fresh undercut price, recorded on creation
---------------------------------------------------------------------------
resetLedger()
local bagCount = 5
_G.GetItemCount = function() return bagCount end
addon.FindBagItemLocation = function() return { bag = 0, slot = 1 } end
local commodityStatus = 2
_G.C_AuctionHouse.GetItemCommodityStatus = function() return commodityStatus end
_G.C_AuctionHouse.CalculateCommodityDeposit = function() return 30 end
_G.C_AuctionHouse.CalculateItemDeposit = function() return 45 end
local postTask = { outputItemID = 2840, outputName = "Copper Bar", totalReagentCost = 200, avgMade = 1,
    outputUnitPrice = 1000 }

addon:GetMarketData().prices[2840].timestamp = serverNow - 7200
check(addon:ExecuteTaskPost(postTask) == false and called("PostCommodity") == 0,
    "post refused when the market price is stale")
price(2840, 1000)
check(addon:ExecuteTaskPost(postTask) == true and called("PostCommodity") == 1 and called("PostItem") == 0,
    "stackable item posts as a commodity")
check(lastCall("PostCommodity")[3] == 5 and lastCall("PostCommodity")[4] == 999,
    "commodity post undercuts by one copper")
check(KwikCraftDB.ledger.posted == 0, "post not recorded before the server creates it")
check(addon:ExecuteTaskPost(postTask) == false and called("PostCommodity") == 1,
    "second post blocked while one is pending")
fire("AUCTION_HOUSE_AUCTION_CREATED")
check(KwikCraftDB.ledger.posted == 4995 and KwikCraftDB.ledger.posts == 5 and KwikCraftDB.ledger.deposits == 30,
    "created auction records asking total, units and deposit")

commodityStatus = 1
check(addon:ExecuteTaskPost(postTask) == true and called("PostItem") == 1,
    "non-stackable item posts as individual auctions")
check(lastCall("PostItem")[3] == 5 and lastCall("PostItem")[5] == 999,
    "item post passes the per-item buyout, not the stack total")
fire("AUCTION_HOUSE_SHOW_ERROR")
check(KwikCraftDB.ledger.posted == 4995, "rejected post is not recorded")

commodityStatus = 0
_G.GetItemInfo = function() return nil end
check(addon:ExecuteTaskPost(postTask) == false and called("PostItem") == 1 and called("PostCommodity") == 1,
    "post refused when the listing type cannot be determined")
commodityStatus = 2

price(2840, 100)
addon:ExecuteTaskPost(postTask)
check(lastCall("PostCommodity")[4] == 211, "post never goes below the break-even floor")
fire("AUCTION_HOUSE_AUCTION_CREATED")

addon:GetMarketData().prices[2840] = { minPrice = 0, totalQuantity = 0, timestamp = serverNow }
addon:ExecuteTaskPost(postTask)
check(lastCall("PostCommodity")[4] == 1000, "empty market posts at the evaluated price, not an undercut of nothing")
fire("AUCTION_HOUSE_AUCTION_CREATED")

_G.ERR_AUCTION_SOLD_S = "A buyer has been found for your auction of %s."
fire("CHAT_MSG_SYSTEM", "A buyer has been found for your auction of Copper Bar.")
fire("CHAT_MSG_SYSTEM", "You have learned a new spell.")
check(KwikCraftDB.ledger.sales == 1, "sale notice counted once; other system messages ignored")

addon:HandleSlashCommand("ledger")
check(not chatContains("estimate only") and chatContains("bought (confirmed)") and chatContains("seen in chat: 1")
    and chatContains("listed (confirmed)") and chatContains("sold (read from mail)") and chatContains("cash so far"),
    "ledger keeps confirmed outcomes separate without applying one cut to mixed markets")
addon:HandleSlashCommand("status")
check(chatContains("too old to use"), "status reports usable and stale price counts")
check(chatContains(" usable (oldest "), "status shows the oldest usable price age")
local keptPrices = addon:GetMarketData().prices
addon:GetMarketData().prices = { [40001] = { minPrice = 500, totalQuantity = 9, timestamp = serverNow - 7200 } }
wipe(chatLog)
addon:HandleSlashCommand("status")
check(chatContains("0 usable, 1 too old to use") and not chatContains("oldest"),
    "status gives no age when no price is usable")
addon:GetMarketData().prices = keptPrices

---------------------------------------------------------------------------
-- Bought reagents waiting in the mailbox
---------------------------------------------------------------------------
local realBagCount = addon.GetBagItemCount
local mailBags = {}
addon.GetBagItemCount = function(_, itemID) return mailBags[itemID] or 0 end
local mailTask = { outputItemID = 40031, shoppingIndex = 1, shoppingList = {
    { itemID = 40030, name = "Mail Ore", requiredQty = 15, unitPrice = 100, maxUnitBuy = 110 } } }
addon:SyncTaskShoppingStep(mailTask)
check(mailTask.mailQty == nil and mailTask.readyToCraft == false, "nothing is expected in the mail before a purchase")
addon:CreditPurchase(mailTask, 40030, 15)
check(not mailTask.readyToCraft and mailTask.mailQty == 15 and mailTask.mailItemName == "Mail Ore",
    "a confirmed purchase is a delivery, not craft-ready stock")
mailBags[40030] = 15
addon:SyncTaskShoppingStep(mailTask)
check(mailTask.readyToCraft and mailTask.mailQty == 15, "bags can become craft-ready without proving delivery")
addon:HandleSlashCommand("mailchecked 40030")
mailBags[40030] = 0; mailBags[40031] = 3
addon:SyncTaskShoppingStep(mailTask)
check(mailTask.mailQty == nil, "converted reagents are not reported as waiting in the mail")
addon.GetBagItemCount = realBagCount

---------------------------------------------------------------------------
-- Profession window read through the recipe API
---------------------------------------------------------------------------
_G.GetItemInfo = function(id) return id == 40021 and "Test Ore" or nil end
local tradeSkill = { ready = true, linked = false, crafted = {} }
local recipeInfo = {
    [9001] = { name = "Test Bar", learned = true, relativeDifficulty = 0 },
    [9002] = { name = "Unlearned Bar", learned = false, relativeDifficulty = 0 },
    [9003] = { name = "Test Enchant", learned = true, relativeDifficulty = 3 },
    [9004] = { name = "Loading Bar", learned = true, relativeDifficulty = 1 },
}
local recipeSchematics = {
    [9001] = { outputItemID = 40020, quantityMin = 1, quantityMax = 3, reagentSlotSchematics = {
        { required = true, reagentType = 1, quantityRequired = 2, reagents = { { itemID = 40021 } } },
        { required = true, reagentType = 1, quantityRequired = 1, reagents = { { itemID = 40021 } } },
        { required = false, reagentType = 1, quantityRequired = 1, reagents = { { itemID = 40029 } } },
        { reagentType = 0, quantityRequired = 1, reagents = { { itemID = 40028 } } },
    } },
    [9002] = { outputItemID = 40022, reagentSlotSchematics = {
        { required = true, quantityRequired = 1, reagents = { { itemID = 40021 } } } } },
    [9003] = { outputItemID = 0, reagentSlotSchematics = {
        { required = true, quantityRequired = 4, reagents = { { itemID = 40023 } } } } },
    [9004] = { outputItemID = 40024, reagentSlotSchematics = {
        { required = true, quantityRequired = 1, reagents = {} } } },
}
_G.Enum = _G.Enum or {}
_G.Enum.CraftingReagentType = { Modifying = 0, Basic = 1 }
_G.C_TradeSkillUI = {
    IsTradeSkillReady = function() return tradeSkill.ready end,
    IsTradeSkillLinked = function() return tradeSkill.linked end,
    IsDataSourceChanging = function() return tradeSkill.changing end,
    GetBaseProfessionInfo = function()
        return { professionID = 773, professionName = "Inscription", skillLevel = 0, maxSkillLevel = 0 }
    end,
    GetProfessionInfoByRecipeID = function(id)
        if tradeSkill.noOwnerApi then return nil end
        if id >= 9100 then return { professionID = 2259, parentProfessionID = 171 } end
        return { professionID = 2599, parentProfessionID = 773 }
    end,
    GetChildProfessionInfo = function()
        return { professionID = 2514, professionName = "Classic Inscription", skillLevel = 140, maxSkillLevel = 225 }
    end,
    GetAllRecipeIDs = function() return { 9001, 9002, 9003, 9004 } end,
    GetRecipeInfo = function(id) return recipeInfo[id] end,
    GetRecipeSchematic = function(id) return recipeSchematics[id] end,
    GetRecipeCooldown = function(id) return id == 9001 and 90 or nil end,
    CraftRecipe = function(id, qty) tinsert(tradeSkill.crafted, { id, qty }) end,
}
local function minedRecipes()
    local prof = KwikCraftDB.chars[ME].professions.Inscription
    return prof, prof and prof.recipes or {}
end

tradeSkill.linked = true
fire("TRADE_SKILL_SHOW")
check(KwikCraftDB.chars[ME].professions.Inscription == nil, "someone else's linked profession is not recorded")
tradeSkill.linked = false
fire("TRADE_SKILL_LIST_UPDATE")
local miningProf, mined = minedRecipes()
check(miningProf and miningProf.curRank == 140 and miningProf.maxRank == 225,
    "profession name comes from the base entry and rank from the child entry")
local bar = mined[40020]
check(bar and bar.recipeID == 9001 and bar.apiType == "RECIPE" and bar.skillType == "optimal" and bar.avgMade == 2,
    "learned recipe recorded with id, difficulty and average yield")
check(bar and not bar.yieldVerified, "a variable output range is not treated as a verified fixed yield")
check(bar and #bar.reagents == 1 and bar.reagents[1].itemID == 40021 and bar.reagents[1].count == 3
    and bar.reagents[1].name == "Test Ore",
    "required reagent slots are summed; optional and modifying slots are ignored")
check(bar and bar.cooldownReadyAt == serverNow + 90
    and KwikCraftDB.chars[ME].cooldowns[40020] == serverNow + 90, "recipe cooldown recorded")
check(mined[40022] == nil, "unlearned recipe is not recorded")
check(mined[-9003] and mined[-9003].isEnchantSpell == true and mined[-9003].skillType == "trivial"
    and mined[-9003].reagents[1].name == "Item 40023", "recipe without an output item is keyed by its recipe id")
check(mined[40024] == nil and addon.profScanIncomplete == true,
    "recipe with missing reagent data is skipped and the scan marked incomplete")
check(miningProf.learnedRecipeIDs and miningProf.learnedRecipeIDs[9001] and miningProf.learnedRecipeIDs[9004],
    "learned spell IDs are captured even when the schematic is incomplete")
do
    recipeInfo[9005] = { name = "Shared A", learned = true }
    recipeInfo[9006] = { name = "Shared B", learned = true }
    recipeSchematics[9005] = { outputItemID = 40020, reagentSlotSchematics = {} }
    recipeSchematics[9006] = { outputItemID = 40020, quantityMin = 2, quantityMax = 2, reagentSlotSchematics = {
        { required = true, quantityRequired = 1, reagents = { { itemID = 40021 } } } } }
    _G.C_TradeSkillUI.GetAllRecipeIDs = function() return { 9001, 9005, 9006 } end
    fire("TRADE_SKILL_LIST_UPDATE")
    check(chatContains("Synced Inscription"), "complete profession scan announces by default")
    KwikCraftDB.chars[ME].quietSync = true
    addon.lastSyncedSummary.Inscription = nil
    wipe(chatLog)
    fire("TRADE_SKILL_LIST_UPDATE")
    check(addon.lastSyncedSummary.Inscription and not chatContains("Synced Inscription"),
        "mute complete sync without preventing it")
    KwikCraftDB.chars[ME].quietSync = nil
    check(miningProf.learnedRecipeIDs[9001] and miningProf.learnedRecipeIDs[9005]
        and miningProf.learnedRecipeIDs[9006],
        "reagent-free and shared-output learned spells retain distinct identities")
    check(mined[40020] and mined[40020].recipeID == 9006 and mined[40020].yieldVerified == true,
        "an explicit fixed schematic yield is recorded for catalog pricing")
    check(not mined[40020].limitedUse, "a different recipe sharing the output does not inherit a timer")
    check(miningProf.learnedRecipeIDs[9004], "a shorter or incomplete later read preserves earlier learned IDs")
    recipeInfo[9005], recipeInfo[9006], recipeSchematics[9005], recipeSchematics[9006] = nil, nil, nil, nil
    _G.C_TradeSkillUI.GetAllRecipeIDs = function() return { 9001, 9002, 9003, 9004 } end
end

local craftTask = { taskType = addon.TASK_TYPES.CRAFT_PROFIT, apiType = "RECIPE", recipeID = 9001, batchCrafts = 4,
    profName = "Inscription", recipeName = "Test Bar" }
check(not addon:ExecuteTaskCraft(craftTask) and #tradeSkill.crafted == 0,
    "live timer rejects the unavailable recipe before crafting")
craftTask.recipeID = 9006 -- ordinary, available recipe in the same profession
check(addon:ExecuteTaskCraft(craftTask) == true and tradeSkill.crafted[1][1] == 9006 and tradeSkill.crafted[1][2] == 4,
    "craft button crafts the recipe id for the batch size")
craftTask.profName = "Tailoring"
check(addon:ExecuteTaskCraft(craftTask) == false and #tradeSkill.crafted == 1,
    "craft is refused while a different profession window is open")
tradeSkill.ready = false
craftTask.profName = "Inscription"
check(addon:ExecuteTaskCraft(craftTask) == false and #tradeSkill.crafted == 1,
    "craft is refused while the profession window is closed")
-- The recipe list can still hold the previous profession's recipes right after a switch
recipeInfo[9101] = { name = "Other Potion", learned = true, relativeDifficulty = 1 }
recipeSchematics[9101] = { outputItemID = 40040, reagentSlotSchematics = {
    { required = true, quantityRequired = 1, reagents = { { itemID = 40021 } } } } }
_G.C_TradeSkillUI.GetAllRecipeIDs = function() return { 9001, 9101 } end
mined[40041] = { name = "Misfiled Potion", recipeID = 9102, apiType = "RECIPE", reagents = {} }
tradeSkill.ready = true
tradeSkill.changing = true
fire("TRADE_SKILL_LIST_UPDATE")
check(mined[40041] ~= nil, "nothing is read while the window is switching professions")
tradeSkill.changing = false
fire("TRADE_SKILL_LIST_UPDATE")
check(mined[40020] ~= nil and mined[40040] == nil, "another profession's recipe in the list is not recorded")
check(mined[40041] == nil, "a recipe filed under the wrong profession earlier is removed")
tradeSkill.noOwnerApi = true
_G.C_TradeSkillUI.IsRecipeInSkillLine = function(id, professionID) return id < 9100 and professionID == 773 end
mined[40041] = { name = "Misfiled Potion", recipeID = 9102, apiType = "RECIPE", reagents = {} }
fire("TRADE_SKILL_LIST_UPDATE")
check(mined[40020] ~= nil and mined[40040] == nil and mined[40041] == nil,
    "skill line membership is used when the recipe owner is unavailable")
_G.C_TradeSkillUI.IsRecipeInSkillLine = nil
fire("TRADE_SKILL_LIST_UPDATE")
check(mined[40040] ~= nil, "recipes are kept when the client cannot say which profession owns them")
_G.C_TradeSkillUI.GetRecipeInfo = function() error("client hiccup") end
tradeSkill.ready = true
check(pcall(fire, "NEW_RECIPE_LEARNED", 9001), "a failing recipe read does not raise an error")

---------------------------------------------------------------------------
-- Snipes: reference price from history, resale stock, watchlist
---------------------------------------------------------------------------
local DAY = 86400
local function history(id, prices, lastAge)
    local hist = {}
    for i = 1, #prices do
        hist[i] = { price = prices[i], ts = serverNow - (lastAge or DAY) - (#prices - i) * DAY }
    end
    addon:GetMarketData().priceHistory[id] = hist
end
_G.GetItemInfo = function(id) return type(id) == "number" and id >= 50000 and ("Snipe Item " .. id) or nil end

addon:GetMarketData().priceHistory[50090] = {
    { price = 500, ts = 1000 }, { price = 300, ts = 1060 }, { price = 900, ts = 1120 },
    { price = 400, ts = 1000 + DAY }, { price = 0, ts = 1000 + 2 * DAY }, "junk",
}
addon:CompactPriceHistory()
local compacted = addon:GetMarketData().priceHistory[50090]
check(#compacted == 2 and compacted[1].price == 300 and compacted[1].ts == 1000 and compacted[2].price == 400,
    "old per-listing history is merged into one lowest sample per visit")
addon:GetMarketData().priceHistory[50090] = nil

history(50001, { 10000, 10400, 9800, 10000, 10200, 9900 })
price(50001, 5000)
local ref = addon:GetReferencePrice(50001)
check(ref and ref.usable and ref.price == 10000 and ref.samples == 6 and ref.span == 5 * DAY
    and ref.confidence == "medium", "reference price is the median of earlier samples")
addon:RecordPriceSample(50001, 5000, serverNow)
ref = addon:GetReferencePrice(50001)
check(ref.price == 10000 and ref.samples == 6, "the current cheap price does not lower its own reference")
history(50002, { 10000, 10000, 10000, 10000 })
check(addon:GetReferencePrice(50002).usable == false and addon:GetReferencePrice(50002).reason == "few samples",
    "too few samples give no usable reference")
addon:GetMarketData().priceHistory[50003] = {}
for i = 1, 6 do
    addon:GetMarketData().priceHistory[50003][i] = { price = 10000, ts = serverNow - DAY - (6 - i) * 25000 }
end
check(addon:GetReferencePrice(50003).reason == "short history", "samples covering under two days are not trusted")
history(50004, { 2000, 20000, 9000, 3000, 30000, 15000 })
check(addon:GetReferencePrice(50004).reason == "erratic price", "a price that swings widely is not trusted")
history(50005, { 10000, 10000, 10100, 9900, 10000, 10000, 10000, 10050, 9950, 10000, 10000 })
check(addon:GetReferencePrice(50005).confidence == "high", "long steady history is marked high confidence")
check(addon:GetReferencePrice(50099) == nil, "item without history has no reference")

local function snipeFor(id)
    for i = 1, #addon.activeTasks do
        local t = addon.activeTasks[i]
        if t.taskType == addon.TASK_TYPES.RESALE and t.outputItemID == id then return t end
    end
end
local snipeBags = {}
addon.GetBagItemCount = function(_, itemID) return snipeBags[itemID] or 0 end
KwikCraftDB.resale = {}
price(50002, 5000); price(50003, 5000); price(50004, 5000)
addon:EvaluateTasks()
local snipe = snipeFor(50001)
check(snipe and snipe.targetUnitPrice == 5000 and snipe.refPrice == 10000 and snipe.netProfit == 4500
    and snipe.recipeName == "Resell Snipe Item 50001", "listing half its usual price becomes a snipe")
check(snipe and snipe.maxUnitBuy == 7000 and snipe.needQty == 20,
    "buy limit keeps the discount and profit margins; quantity is capped")
check(snipe and snipe.priceAge == 0 and snipe.usesEstimate == false, "snipe carries the age of its price")
check(not snipeFor(50002) and not snipeFor(50003) and not snipeFor(50004), "untrusted history never produces a snipe")

price(50001, 8000)
addon:EvaluateTasks()
check(not snipeFor(50001), "20% below usual is not a snipe")
history(50006, { 100000, 100000, 100000, 100000, 100000, 100000 }); price(50006, 80000)
addon:EvaluateTasks()
check(not snipeFor(50006), "a small discount is not a snipe however large the profit")
history(50006, { 9000, 9000, 9000, 9000, 9000, 9000 }); price(50006, 5000)
addon:EvaluateTasks()
check(snipeFor(50006) and snipeFor(50006).maxUnitBuy == 6050, "buy limit leaves the minimum profit on every unit")
history(50006, { 3000, 3000, 3000, 3000, 3000, 3000 }); price(50006, 1500)
addon:EvaluateTasks()
check(not snipeFor(50006), "a big discount worth too little per unit is not a snipe")
history(50006, { 300000, 300000, 300000, 300000, 300000, 300000 }); price(50006, 100000)
addon:EvaluateTasks()
check(snipeFor(50006) and snipeFor(50006).maxUnitBuy == 210000 and snipeFor(50006).needQty == 2,
    "expensive items are capped by the spend limit")
addon:GetMarketData().prices[50006] = nil; addon:GetMarketData().priceHistory[50006] = nil
price(50001, 5000)
addon:GetMarketData().prices[50001].timestamp = serverNow - 7200
addon:EvaluateTasks()
check(not snipeFor(50001), "an old price is never a snipe")
_G.Auctionator = { API = { v1 = { GetAuctionPriceByItemID = function() return 100 end } } }
addon:EvaluateTasks()
check(not snipeFor(50001), "an Auctionator estimate is never a snipe")
_G.Auctionator = nil
addon.CONFIG.VENDOR_PRICES[50001] = 1
price(50001, 5000)
addon:EvaluateTasks()
check(not snipeFor(50001), "vendor-sold items are never snipes")
addon.CONFIG.VENDOR_PRICES[50001] = nil

-- Only the best few get a card; the chat list shows all of them
for id = 50011, 50014 do
    history(id, { 10000, 10000, 10000, 10000, 10000, 10000 })
    price(id, 5000 + (id - 50011) * 100)
end
addon:EvaluateTasks()
local snipeCards = 0
for i = 1, #addon.activeTasks do
    if addon.activeTasks[i].taskType == addon.TASK_TYPES.RESALE then snipeCards = snipeCards + 1 end
end
check(snipeCards == 3 and snipeFor(50011) and snipeFor(50001) and not snipeFor(50014),
    "only the three best snipes take a card")
wipe(chatLog)
addon:HandleSlashCommand("snipes")
check(chatContains("Snipes (5)") and chatContains("Snipe Item 50014") and chatContains("50% below")
    and chatContains("6 samples, medium confidence"), "/kcraft snipes lists every snipe with its evidence")
for id = 50011, 50014 do
    addon:GetMarketData().prices[id] = nil; addon:GetMarketData().priceHistory[id] = nil
end

-- Gold on hand: a snipe the character cannot pay for, above its 3g reserve, is not offered
history(50015, { 100000, 100000, 100000, 100000, 100000, 100000 }); price(50015, 50000)
addon:EvaluateTasks()
check(addon.CONFIG.GOLD_RESERVE == 30000 and addon:GetSpendableGold() == 970000,
    "spendable gold is what the character carries above the 3g reserve")
check(snipeFor(50015) and snipeFor(50015).needQty == 7 and snipeFor(50001).needQty == 20,
    "with plenty of gold the spend limit sets the quantity")
money = 180000
addon:EvaluateTasks()
check(snipeFor(50015) and snipeFor(50015).needQty == 2 and snipeFor(50001).needQty == 7,
    "quantity shrinks to what the gold above the reserve can pay for, after the cards ranked above")
money = 90000
addon:EvaluateTasks()
check(snipeFor(50015) and snipeFor(50015).needQty == 1,
    "one unit is still offered when the listing itself is affordable")
money = 79999
addon:EvaluateTasks()
check(not snipeFor(50015) and snipeFor(50001) and snipeFor(50001).needQty == 7 and addon.snipesOutOfReach == 1,
    "a snipe that would dip into the reserve is not offered")
check(string.find(addon:GetHeaderSummaryText(), "1 buy out of reach", 1, true),
    "status line counts the buys out of reach")
KwikCraftDB.watchlist[50015] = true
wipe(chatLog)
addon:HandleSlashCommand("snipes")
check(chatContains("1 more bargain cost more than the") and chatContains("this character can spend")
    and chatContains("Snipe Item 50015 (not enough gold)") and chatContains("Snipes (1)"),
    "/kcraft snipes says how many bargains are out of reach")
KwikCraftDB.watchlist[50015] = nil
-- An unaffordable snipe frees its card for the next one
for id = 50011, 50013 do
    history(id, { 10000, 10000, 10000, 10000, 10000, 10000 })
    price(id, 5000 + (id - 50011) * 100)
end
money = 1000000
addon:EvaluateTasks()
check(snipeFor(50015) and not snipeFor(50012), "the dearest bargain takes a card while it is affordable")
money = 50000
addon:EvaluateTasks()
check(not snipeFor(50015) and snipeFor(50012), "an out-of-reach snipe leaves its card to the next best")
for id = 50011, 50013 do
    addon:GetMarketData().prices[id] = nil; addon:GetMarketData().priceHistory[id] = nil
end
-- Gold changing between scans: spending hides the card, a gain brings it back
money = 1000000
addon:EvaluateTasks()
local dear, cheap = snipeFor(50015), snipeFor(50001)
local function onDashboard(task)
    local shown = addon:SelectDashboardTasks("ALL", 6)
    for i = 1, #shown do
        if shown[i] == task then return true end
    end
    return false
end
check(onDashboard(dear) and onDashboard(cheap), "affordable snipes are on the dashboard")
local _, bucketsBefore = addon:SelectDashboardTasks("BUY", 6)
money = 60000
fire("PLAYER_MONEY")
check(not onDashboard(dear) and onDashboard(cheap) and cheap.needQty == 4 and snipeFor(50015) == dear,
    "spending gold hides the snipe now out of reach and shrinks the other")
local _, buckets = addon:SelectDashboardTasks("BUY", 6)
check(#buckets.BUY == #bucketsBefore.BUY - 1, "an out-of-reach snipe is not counted on the Buy tab")
addon.pendingItemPurchase = { task = dear }
check(onDashboard(dear), "a purchase waiting on the server keeps its card")
addon.pendingItemPurchase = nil
money = 1000000
fire("PLAYER_MONEY")
check(onDashboard(dear) and dear.needQty == 7 and cheap.needQty == 20 and snipeFor(50015) == dear,
    "regained gold brings the same card back at full quantity")
money = 50000
addon:EvaluateTasks()
check(not snipeFor(50015) and addon.snipesOutOfReach == 1, "evaluation with little gold leaves the dear snipe out")
addon.pendingItemPurchase = { task = snipeFor(50001) }
money = 1000000
fire("PLAYER_MONEY")
check(not snipeFor(50015), "tasks are not rebuilt while a purchase is waiting on the server")
addon.pendingItemPurchase = nil
fire("PLAYER_MONEY")
check(snipeFor(50015) and addon.snipesOutOfReach == 0, "a gain in gold brings back bargains that were left out")
check(not string.find(addon:GetHeaderSummaryText(), "out of reach", 1, true),
    "status line is quiet when every buy is affordable")
money = 50000
addon:EvaluateTasks()
local keptTask = snipeFor(50001)
fire("PLAYER_MONEY")
money = 45000
fire("PLAYER_MONEY")
check(snipeFor(50001) == keptTask and keptTask.needQty == 2 and not snipeFor(50015),
    "unchanged or lower gold does not rebuild the task list")
money = 1000000
addon:GetMarketData().prices[50015] = nil; addon:GetMarketData().priceHistory[50015] = nil

-- The reserve applies to every card that asks for a purchase, not just snipes
price(3836, 1000); price(11083, 5000); price(11082, 9000); price(11084, 5000)
addon:EvaluateTasks()
local split, deCard = findTask("Split Greater Eternal Essence (5x)"), findTask("DE: Green Iron Bracers (31-35)")
cheap = snipeFor(50001)
check(split and deCard and onDashboard(split) and onDashboard(deCard) and addon:CountOutOfReach() == 0,
    "conversion and disenchant cards are offered with gold to spare")
money = 30499
fire("PLAYER_MONEY")
check(not onDashboard(split) and not onDashboard(deCard) and not onDashboard(cheap) and split.needQty == 5,
    "a buy that would dip into the reserve is hidden, and a conversion is never shrunk")
local _, reachBuckets = addon:SelectDashboardTasks("BUY", 6)
check(#reachBuckets.BUY == 0 and addon:CountOutOfReach() == 3
    and string.find(addon:GetHeaderSummaryText(), "3 buys out of reach", 1, true),
    "hidden buy cards leave the Buy tab and are counted on the status line")
wipe(chatLog)
addon:HandleSlashCommand("status")
check(chatContains("always kept back") and chatContains("Buys out of reach: 3"),
    "/kcraft status reports the reserve and the buys out of reach")
money = 30500
fire("PLAYER_MONEY")
check(onDashboard(split) and not onDashboard(deCard) and findTask("Split Greater Eternal Essence (5x)") == split,
    "a conversion returns once its whole batch is affordable")
money = 30999
fire("PLAYER_MONEY")
check(not onDashboard(deCard), "a disenchant target one copper short stays hidden")
money = 31000
fire("PLAYER_MONEY")
check(not onDashboard(deCard) and deCard.overBudget and onDashboard(split) and addon:CountOutOfReach() == 1,
    "a disenchant target affordable alone waits while the split ranked above holds part of the purse")
local _, waitBuckets = addon:SelectDashboardTasks("BUY", 6)
local onBuyTab = false
for i = 1, #waitBuckets.BUY do onBuyTab = onBuyTab or waitBuckets.BUY[i] == deCard end
check(onBuyTab and addon.purse.committed == 500 and addon.purse.free == 500 and addon.purse.waiting == 1,
    "the Buy tab still lists a waiting card; the plan reports what is held and what is left")
money = 31500
fire("PLAYER_MONEY")
check(onDashboard(deCard) and onDashboard(split) and not deCard.overBudget and not onDashboard(cheap),
    "a disenchant target returns once the purse covers it together with the cards above")
money = 30000
fire("PLAYER_MONEY")
split.purchasedQty = 5
fire("PLAYER_MONEY")
check(onDashboard(split) and not onDashboard(deCard), "a card whose input is already bought keeps its place")
split.purchasedQty = nil
money = 30999
addon:EvaluateTasks()
check(onDashboard(findTask("Split Greater Eternal Essence (5x)"))
    and findTask("DE: Green Iron Bracers (31-35)") and not onDashboard(findTask("DE: Green Iron Bracers (31-35)")),
    "a fresh evaluation leaves buys the character cannot pay for off the dashboard")

-- A recipe needs all of its missing reagents, so the whole remaining shopping list must be affordable
do
local reachCraft = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Reach Test", outputItemID = 59001,
    shoppingList = {
        { itemID = 59002, name = "Reagent A", requiredQty = 2, unitPrice = 10000, maxUnitBuy = 12000, boughtQty = 0 },
        { itemID = 59003, name = "Reagent B", requiredQty = 1, unitPrice = 5000, maxUnitBuy = 6000, boughtQty = 0 },
    } }
money = 54999
addon:SyncTaskShoppingStep(reachCraft)
check(addon:IsTaskOutOfReach(reachCraft), "a craft whose reagents cost more than the spendable gold is out of reach")
money = 55000
addon:SyncTaskShoppingStep(reachCraft)
check(not addon:IsTaskOutOfReach(reachCraft), "a craft is offered when every missing reagent is affordable")
snipeBags[59002] = 2
money = 34999
addon:SyncTaskShoppingStep(reachCraft)
check(addon:IsTaskOutOfReach(reachCraft), "reagents already in bags do not count, but the rest must be affordable")
money = 35000
addon:SyncTaskShoppingStep(reachCraft)
check(not addon:IsTaskOutOfReach(reachCraft), "only the reagents still missing are priced")
local reachMail = KwikCraftDB.pendingOwnedMail[addon:GetCharKey()]
reachMail[59003] = { qty = 1 }
money = 0
addon:SyncTaskShoppingStep(reachCraft)
check(reachCraft.mailQty == 1 and not addon:IsTaskOutOfReach(reachCraft),
    "a craft with nothing left to buy is never out of reach")
snipeBags[59002] = nil
reachMail[59002], reachMail[59003] = { qty = 2 }, nil
addon:SyncTaskShoppingStep(reachCraft)
check(reachCraft.outOfReach and reachCraft.mailQty == 2 and not addon:IsTaskOutOfReach(reachCraft),
    "reagents waiting in the mailbox keep the card even when the rest is unaffordable")
reachMail[59002] = nil
end

-- The reserve also holds at the moment of purchase
money = 1000000
commodityTiers = { { unitPrice = 10, quantity = 30 }, { unitPrice = 50, quantity = 100 } }
local reserveBuy = { targetItemID = 2770, targetItemName = "Copper Ore", maxUnitBuy = 12, needQty = 20,
    verifiedCheapQty = 30, verifiedAt = serverNow, verifiedItemID = 2770 }
addon:ExecuteTaskCommodityPurchase(reserveBuy)
fire("COMMODITY_PRICE_UPDATED", 10, 200)
money = 30199
local reserveConfirms = called("Confirm")
wipe(chatLog)
check(addon:ExecuteTaskCommodityPurchase(reserveBuy) == false and called("Confirm") == reserveConfirms
    and chatContains("Not enough gold") and chatContains("while keeping"),
    "confirm is refused when paying would dip into the reserve")
money = 30200
reserveBuy.verifiedCheapQty = 30; reserveBuy.verifiedAt = serverNow
addon:ExecuteTaskCommodityPurchase(reserveBuy)
fire("COMMODITY_PRICE_UPDATED", 10, 200)
check(addon:ExecuteTaskCommodityPurchase(reserveBuy) == true and called("Confirm") == reserveConfirms + 1,
    "confirm goes through when the reserve is left untouched")
fire("COMMODITY_PURCHASE_FAILED")
money = 1000000

-- Buying a snipe records the stock; posting it uses that stock and its cost
addon:EvaluateTasks()
snipe = snipeFor(50001)
resetLedger()
commodityTiers = { { unitPrice = 5000, quantity = 4 }, { unitPrice = 9900, quantity = 50 } }
snipe.verifiedCheapQty = 4; snipe.verifiedAt = serverNow; snipe.verifiedItemID = snipe.targetItemID
addon:ExecuteTaskCommodityPurchase(snipe)
check(lastCall("Start")[2] == 50001 and lastCall("Start")[3] == 4, "snipe buys only the units under its limit")
fire("COMMODITY_PRICE_UPDATED", 5000, 20000)
check(next(addon:GetResaleHoldings()) == nil, "nothing is held before the server confirms")
addon:ExecuteTaskCommodityPurchase(snipe)
fire("COMMODITY_PURCHASE_SUCCEEDED")
local held = addon:GetResaleHoldings()[50001]
check(held and held.qty == 4 and held.cost == 20000 and held.target == 10000
    and KwikCraftDB.resale[ME][50001] == held,
    "confirmed snipe is recorded as resale stock for this character")
check(snipe.mailQty == 4 and snipe.holdUnitCost == 5000, "bought snipe waits in the mailbox")
addon:CreateDirectorFrame()
addon:RefreshDirectorUI()
local snipeCard
for i = 1, #addon.directorFrame.cards do
    if addon.directorFrame.cards[i].task == snipe then snipeCard = addon.directorFrame.cards[i] end
end
check(snipeCard and string.find(snipeCard.line1.text, "Check mail: 4x [Snipe Item 50001]", 1, true)
    and string.find(snipeCard.line2.text, "Relist", 1, true) and string.find(snipeCard.line2.text, "each", 1, true)
    and snipeCard.craftBtn.shown == false, "snipe card shows the mailbox step and no Craft button")

local postsBefore = called("PostCommodity")
check(addon:ExecuteTaskPost(snipe) == false and called("PostCommodity") == postsBefore,
    "resale stock still in the mail cannot be posted")
snipeBags[50001] = 10
addon:SyncTaskShoppingStep(snipe)
check(snipe.mailQty == nil and snipe.outputInBags == 4, "collected stock is ready to relist")
price(50001, 9900)
addon:SyncResaleTask(snipe)
check(snipe.postUnitPrice == 9899, "card shows the undercut price once the market has recovered")
check(addon:ExecuteTaskPost(snipe) == true and lastCall("PostCommodity")[3] == 4
    and lastCall("PostCommodity")[4] == 9899,
    "post relists only the resale stock, just under the market")
fire("AUCTION_HOUSE_AUCTION_CREATED")
check(addon:GetResaleHoldings()[50001] == nil and KwikCraftDB.ledger.posts == 4, "listed stock is no longer held")
postsBefore = called("PostCommodity")
check(addon:ExecuteTaskPost(snipe) == false and called("PostCommodity") == postsBefore,
    "the player's own stock of a snipe item is never posted")

addon:AddResaleHolding(50001, 6, 30000, 10000, "Snipe Item 50001")
addon:AddResaleHolding(50001, 4, 30000)
held = addon:GetResaleHoldings()[50001]
check(held.qty == 10 and held.cost == 60000 and held.target == 10000 and held.name == "Snipe Item 50001",
    "a second purchase adds to the held stock and its cost")
price(50001, 8000)
addon:EvaluateTasks()
local holdTask = snipeFor(50001)
check(holdTask and holdTask.isHolding and holdTask.holdQty == 10 and holdTask.holdUnitCost == 6000
    and holdTask.netProfit == 3500 - 8 and holdTask.depositLoss == 8 and holdTask.depositSource == "posted",
    "held stock keeps its card after the bargain is gone, less the deposits it may lose")
holdTask.verifiedCheapQty = 5; holdTask.verifiedAt = serverNow
local holdStarts = called("Start")
check(addon:ExecuteTaskCommodityPurchase(holdTask) == false and called("Start") == holdStarts,
    "a holding card never buys")
check(holdTask.minFloorPrice == 8948 and holdTask.postUnitPrice == 9999,
    "card shows the usual price while the market is below the resale floor")
wipe(chatLog)
check(addon:ExecuteTaskCommodityPurchase(holdTask) == false and chatContains("no longer cheap enough"),
    "a holding card explains why it will not buy")
addon:ExecuteTaskPost(holdTask)
check(lastCall("PostCommodity")[3] == 10 and lastCall("PostCommodity")[4] == 9999,
    "resale stock is not dumped into a market below its floor")
fire("AUCTION_HOUSE_SHOW_ERROR")
do -- Underwater resale stock: lay out the exits, act only on an explicit choice
    local lot = addon:GetResaleHoldings()[50001] -- 10 units at 60s, market 80s
    check(addon:GetExitPlan(holdTask) and addon:GetExitPlan(holdTask).net > 0,
        "below the minimum profit but above cost: selling now still gains")
    price(50001, 4000)
    addon:SyncResaleTask(holdTask)
    local plan = addon:GetExitPlan(holdTask)
    check(plan and plan.qty == 10 and plan.hold == 9999 and plan.even == 6316 and plan.sell == 3999
        and plan.back == 37991 and plan.net == -22009 and plan.mode == "hold", "exit plan prices all three choices")
    check(holdTask.postUnitPrice == 9999, "showing the exits changes nothing")
    history(50001, { 11000, 11000, 11000, 11000, 11000, 10000, 9000, 7000, 5000 })
    check(addon:GetExitPlan(holdTask).lean:find("Still falling", 1, true), "a sliding price favours getting out")
    history(50001, { 10000, 10000, 10000, 10000, 10000, 4100, 4000, 4050 })
    check(addon:GetExitPlan(holdTask).lean:find("recovery", 1, true), "a settled price states the recovery needed")
    addon:GetMarketData().priceHistory[50001] = nil
    check(addon:GetExitPlan(holdTask).lean:find("history", 1, true), "no history, no opinion")
    local vendorPrice = addon.GetVendorSellPrice
    addon.GetVendorSellPrice = function() return 5000 end
    check(addon:GetExitPlan(holdTask).lean:find("vendor", 1, true), "a better vendor payout is pointed out")
    addon.GetVendorSellPrice = vendorPrice

    addon.activeTasks = { holdTask }
    addon:SetActiveBucket("SELL")
    addon.directorFrame.expandedTask = holdTask
    addon:RefreshDirectorUI()
    local card = addon.directorFrame.cards[1]
    check(card.task == holdTask and card.exit:IsShown() and card.netText:GetText():find("-2g 20s 9c", 1, true)
        and card.exit.sell:GetText() == "Sell 39s 99c" and card.exit.market:GetText() == "Lowest ask 40s"
        and card.proceeds:GetText() == "After cut each: 94s 99c",
        "card leads with today's loss, not the hoped-for price")
    local posts = called("PostCommodity")
    card.exit.even:GetScript("OnClick")(card.exit.even)
    check(called("PostCommodity") == posts and lot.exit.mode == "even" and holdTask.postUnitPrice == 6316,
        "choosing an exit sets the price without posting")
    card.exit.sell:GetScript("OnClick")(card.exit.sell)
    check(holdTask.postUnitPrice == 3999 and addon:GetExitPlan(holdTask).mode == "sell",
        "selling now undercuts the market")
    price(50001, 3000)
    addon:ExecuteTaskPost(holdTask)
    check(lastCall("PostCommodity")[4] == 3999, "a further drop never lowers the accepted price by itself")
    fire("AUCTION_HOUSE_SHOW_ERROR")
    check(addon:GetExitPlan(holdTask).lean:find("dropped again", 1, true), "a further drop asks for a new choice")
    price(50001, 8000)
    addon:SyncResaleTask(holdTask)
    check(holdTask.postUnitPrice == 7999, "a recovery raises the exit price")
    local visit = addon.auctionVisit
    addon.auctionVisit = { kind = "blackwater" }
    addon:SyncResaleTask(holdTask)
    check(holdTask.minFloorPrice ~= 3999, "an exit accepted in one house never applies to the other")
    addon.auctionVisit = visit
    price(50001, 4000)
    addon.pendingPost = { startedAt = serverNow }
    check(not addon:SetResaleExit(holdTask, "even") and lot.exit.mode == "sell",
        "no price changes during a transaction")
    addon.pendingPost = nil
    check(addon:SetResaleExit(holdTask, "hold") and not lot.exit and holdTask.minFloorPrice == 8948,
        "holding again restores the normal floor")
    addon:SetResaleExit(holdTask, "sell")
    addon:AddResaleHolding(50001, 1, 6000)
    check(not lot.exit, "new stock needs its own decision")
    lot.qty, lot.cost = 10, 60000
    addon:GetMarketData().prices[50001].timestamp = serverNow - 7200
    check(not addon:GetExitPlan(holdTask), "a stale price can't set an exit")
    price(50001, 20000)
    check(not addon:GetExitPlan(holdTask), "a lot in profit needs no exit")
    snipeBags[50001] = 0
    price(50001, 4000); addon:SyncResaleTask(holdTask)
    check(not addon:GetExitPlan(holdTask), "stock in the mail can't be sold yet")
    snipeBags[50001] = 10
    price(50001, 8000); addon:SyncResaleTask(holdTask)
    history(50001, { 10000, 10400, 9800, 10000, 10200, 9900 })
    addon.directorFrame.expandedTask = nil
    addon:SetActiveBucket("ALL")
end
addon:GetResaleHoldings()[50001].cost = 95000
addon:SyncResaleTask(holdTask)
addon:ExecuteTaskPost(holdTask)
check(holdTask.postUnitPrice == 12632 and lastCall("PostCommodity")[4] == 12632,
    "resale never posts below cost plus the minimum profit")
fire("AUCTION_HOUSE_SHOW_ERROR")
addon:GetResaleHoldings()[50001].cost = 60000
addon:ExecuteTaskPost(holdTask)
fire("AUCTION_HOUSE_SHOW_ERROR")
check(addon:GetResaleHoldings()[50001].qty == 10, "a rejected post leaves the held stock alone")
snipeBags[50001] = 3
addon:ExecuteTaskPost(holdTask)
fire("AUCTION_HOUSE_AUCTION_CREATED")
held = addon:GetResaleHoldings()[50001]
check(held.qty == 7 and held.cost == 42000, "a partial listing keeps the rest at the same unit cost")
wipe(chatLog)
addon:HandleSlashCommand("snipes")
check(chatContains("not yet posted: 7x Snipe Item 50001 (cost 60"), "/kcraft snipes lists held stock")

-- Held stock is forgotten once it has been seen in bags and then left them
snipeBags[50001] = 0
check(addon:SyncResaleHoldings() == false and addon:GetResaleHoldings()[50001] ~= nil,
    "stock not yet collected from the mail is kept")
snipeBags[50001] = 7
check(addon:SyncResaleHoldings() == true and addon:GetResaleHoldings()[50001].seenInBags == true,
    "collected stock is marked as seen")
addon:AddResaleHolding(50001, 1, 6000)
check(addon:GetResaleHoldings()[50001].seenInBags == nil, "buying more expects another mailbox trip")
addon:SyncResaleHoldings()
snipeBags[50001] = 0
check(addon:SyncResaleHoldings() == true and addon:GetResaleHoldings()[50001] == nil,
    "stock that left the bags some other way is forgotten")
addon:AddResaleHolding(50001, 2, 12000)
addon:GetResaleHoldings()[50001].boughtAt = serverNow - 8 * DAY
addon:SyncResaleHoldings()
check(addon:GetResaleHoldings()[50001] == nil, "stock never collected is forgotten after a week")

-- Watchlist
local function inPool(id)
    for _, key in ipairs(addon:BuildTargetItemPool()) do
        if key.itemID == id then return true end
    end
    return false
end
check(not inPool(50020), "unwatched item is not scanned")
tinsert(addon.scanQueue, { { itemID = 1 } })
addon:HandleSlashCommand("watch 50020")
check(KwikCraftDB.watchlist[50020] == true and inPool(50020) and #addon.scanQueue == 0,
    "watched item joins the scan pool and the queue is rebuilt")
addon:HandleSlashCommand("watch |cffffffff|Hitem:50021::::::::|h[Snipe Item 50021]|h|r")
check(KwikCraftDB.watchlist[50021] == true, "watch accepts a shift-clicked link")
wipe(chatLog)
addon:HandleSlashCommand("watch no such thing")
check(chatContains("Could not find an item") and KwikCraftDB.watchlist[50021] == true,
    "unknown watch input is reported")
history(50021, { 10000, 10000 }); price(50021, 5000)
wipe(chatLog)
addon:HandleSlashCommand("snipes")
check(chatContains("Snipe Item 50020 (not scanned yet)") and chatContains("Snipe Item 50021 (few samples)"),
    "/kcraft snipes says why a watched item is not a snipe")
wipe(chatLog)
addon:HandleSlashCommand("watch")
check(chatContains("Watchlist (2)") and chatContains("Snipe Item 50020 (50020)"),
    "watch without an item lists the watchlist")
addon:HandleSlashCommand("unwatch 50020")
check(KwikCraftDB.watchlist[50020] == nil and not inPool(50020), "unwatch removes the item")
addon:AddResaleHolding(50022, 1, 100)
check(inPool(50022), "held resale stock is scanned so it can be priced for posting")
KwikCraftDB.resale = {}
addon.GetBagItemCount = realBagCount

KwikCraftDB.priceHistory = { [50030] = { { price = 9, ts = 100 }, { price = 5, ts = 160 } } }
addon:InitDB()
check(#KwikCraftDB.priceHistory[50030] == 2 and addon:GetMarketData().priceHistory[50030] == nil,
    "legacy history remains intact but is never imported into a selected market")
addon:CompactPriceHistory()
check(#KwikCraftDB.priceHistory[50030] == 2, "compacting a scoped market does not modify legacy history")

---------------------------------------------------------------------------
-- Dashboard Buckets, Reference Price Cache & Visual Pass
---------------------------------------------------------------------------
-- 1. Reference price cache returns identical table until invalidated by new sample or compaction
history(50040, { 10000, 10000, 10000, 10000, 10000 })
price(50040, 6000)
local ref1 = addon:GetReferencePrice(50040)
local ref2 = addon:GetReferencePrice(50040)
check(ref1 ~= nil and ref1 == ref2 and ref1.usable == true and ref1.price == 10000,
    "GetReferencePrice caches the computed reference table across repeated calls")
-- Updating the latest historical sample inside its 6h window with a lower price invalidates the cache
local lastSampleTs = addon:GetMarketData().priceHistory[50040][5].ts
addon:RecordPriceSample(50040, 9000, lastSampleTs + 60)
local ref3 = addon:GetReferencePrice(50040)
check(ref3 ~= ref1 and addon:GetMarketData().priceHistory[50040][5].price == 9000,
    "updating a history sample in-window invalidates the cached reference price")
-- Appending a new history sample in a later window invalidates and increments sample count
local refBeforeWindow = addon:GetReferencePrice(50040)
addon:RecordPriceSample(50040, 10500, lastSampleTs + 7 * 3600)
local refAfterWindow = addon:GetReferencePrice(50040)
check(refAfterWindow ~= refBeforeWindow and refAfterWindow.samples == refBeforeWindow.samples + 1,
    "adding a new history sample window recomputes the reference price")
-- CompactPriceHistory clears the cache
addon:CompactPriceHistory()
check(next(addon.refPriceCache) == nil, "CompactPriceHistory clears refPriceCache")

-- 2. Bucket classification (SELL, BUY, CRAFT) and quota selection
local sellTask1 = { taskType = addon.TASK_TYPES.RESALE, isHolding = true, holdQty = 5,
    priorityScore = 1000, netProfit = 1000, recipeName = "Held A", outputItemID = 60001 }
local sellTask2 = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, outputInBags = 2,
    priorityScore = 900, netProfit = 900, recipeName = "Bag Craft B", outputItemID = 60002 }
local sellTask3 = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, undercutAuctionID = 77,
    priorityScore = 800, netProfit = 800, recipeName = "Undercut C", outputItemID = 60003 }
local buyTask1 = { taskType = addon.TASK_TYPES.RESALE, isHolding = false,
    priorityScore = 5000, netProfit = 5000, recipeName = "Snipe 1", outputItemID = 60004 }
local buyTask2 = { taskType = addon.TASK_TYPES.CONVERSION_FLIP,
    priorityScore = 4500, netProfit = 4500, recipeName = "Flip 2", outputItemID = 60005 }
local buyTask3 = { taskType = addon.TASK_TYPES.DISENCHANT_EV,
    priorityScore = 4000, netProfit = 4000, recipeName = "DE 3", outputItemID = 60006 }
local buyTask4 = { taskType = addon.TASK_TYPES.RESALE, isHolding = false,
    priorityScore = 3500, netProfit = 3500, recipeName = "Snipe 4", outputItemID = 60007 }
local craftTask1 = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, readyToCraft = true,
    priorityScore = 700, netProfit = 700, recipeName = "Craft 1", outputItemID = 60008,
    profName = "Alchemy", apiType = "RECIPE", recipeID = 901 }
local craftTask2 = { taskType = addon.TASK_TYPES.SKILL_UP, readyToCraft = false,
    priorityScore = 600, netProfit = 600, recipeName = "Craft 2", outputItemID = 60009 }

check(addon:GetTaskBucket(sellTask1) == "SELL" and addon:GetTaskBucket(sellTask2) == "SELL"
    and addon:GetTaskBucket(sellTask3) == "SELL",
    "held stock, finished bag items, and undercut listings classify into SELL")
check(addon:GetTaskBucket(buyTask1) == "BUY" and addon:GetTaskBucket(buyTask2) == "BUY"
    and addon:GetTaskBucket(buyTask3) == "BUY",
    "snipes, conversion flips, and disenchant targets classify into BUY")
check(addon:GetTaskBucket(craftTask1) == "CRAFT" and addon:GetTaskBucket(craftTask2) == "CRAFT",
    "profession recipes without finished bag stock classify into CRAFT")

addon.activeTasks = {
    buyTask1, buyTask2, buyTask3, buyTask4,
    sellTask1, sellTask2, sellTask3,
    craftTask1, craftTask2,
}
local allSelected, bucketMap = addon:SelectDashboardTasks("ALL", 6)
check(#bucketMap.SELL == 3 and #bucketMap.BUY == 4 and #bucketMap.CRAFT == 2,
    "GetBucketedTasks partitions active tasks into SELL, BUY, and CRAFT")
check(#allSelected == 6
    and allSelected[1] == sellTask1 and allSelected[2] == sellTask2
    and allSelected[3] == buyTask1 and allSelected[4] == buyTask2
    and allSelected[5] == craftTask1 and allSelected[6] == craftTask2,
    "ALL view reserves BUCKET_QUOTA=2 per non-empty bucket and orders SELL -> BUY -> CRAFT")

-- When one bucket has only 1 item, unused quota is filled by highest-priority remaining tasks
addon.activeTasks = { buyTask1, buyTask2, buyTask3, buyTask4, sellTask1, craftTask1 }
local fillSelected = addon:SelectDashboardTasks("ALL", 6)
check(#fillSelected == 6
    and fillSelected[1] == sellTask1
    and fillSelected[2] == buyTask1 and fillSelected[3] == buyTask2
    and fillSelected[4] == buyTask3 and fillSelected[5] == buyTask4
    and fillSelected[6] == craftTask1,
    "unused bucket quota slots fill with highest-priority remaining tasks")

-- Single-bucket filter returns only that bucket's tasks
local onlyBuy = addon:SelectDashboardTasks("BUY", 6)
check(#onlyBuy == 4 and onlyBuy[1] == buyTask1 and onlyBuy[4] == buyTask4,
    "filtering by BUY returns only BUY bucket tasks in priority order")

-- 3. Visual pass: bucket tabs, summary header, stripe/icon, disabled button reasons, and tooltip
addon.activeTasks = { sellTask1, buyTask1, craftTask1, craftTask2 }
addon:SetActiveBucket("ALL")
local df = addon:CreateDirectorFrame()
addon:RefreshDirectorUI()
check(df.summaryText and strmatch(df.summaryText:GetText() or "", "Prices:")
    and strmatch(df.summaryText:GetText() or "", "Gold:")
    and strmatch(df.summaryText:GetText() or "", "Held:"),
    "one-line summary header shows usable prices, player gold, and held stock")
do
    local originalPlan, originalCount = addon.PlanPurse, addon.CountOutOfReach
    addon.PlanPurse = function() return { committed = 432100, free = 14500, waiting = 3 } end
    addon.CountOutOfReach = function() return 5 end
    addon:RefreshDirectorUI()
    check(not df.summaryText:GetText():find("Plan:", 1, true)
        and df.purseText and df.purseText:GetText():find("(+3 waiting)", 1, true)
        and df.purseText:GetText():find("5 buys out of reach", 1, true),
        "purse and budget warnings stay out of the market summary row")
    check(df.title:GetText() == "KwikCraft" and df.tools and not df.tools:IsShown()
        and df.stats and df.stats:IsShown(), "the default ledger prioritizes the queue over secondary controls")
    if df.toolsBtn then
        df.toolsBtn:GetScript("OnClick")()
        check(df.tools:IsShown() and not df.stats:IsShown(), "Tools reveals price, purse and maintenance controls")
        df.toolsBtn:GetScript("OnClick")()
        check(not df.tools:IsShown() and df.stats:IsShown(), "closing Tools restores the summary")
    end
    local height = df.height or 0
    df.bucketTabs.BUY:GetScript("OnClick")()
    local row = df.cards[1]
    check(row.titleText and row.titleText.wordwrap == false and row.titleText.maxlines == 1
        and row.line1.maxlines == 2 and row.line2.maxlines == 2,
        "long titles and instructions are bounded in their own lanes")
    check(df.height and df.height < height, "panel contracts when the Buy tab has fewer tasks")
    addon.PlanPurse, addon.CountOutOfReach = originalPlan, originalCount
    df.bucketTabs.ALL:GetScript("OnClick")()
end
do
    df.GetTop = function() return 400 end
    addon:RefreshDirectorUI()
    local firstRow = df.cards[1]
    firstRow:GetScript("OnClick")(firstRow)
    check(firstRow.details and firstRow.details:IsShown() and df.cardScrollBar:IsShown() and df.height <= 400,
        "a low-docked ledger fits the expanded row and scrolls the rest")
    local wheel = df:GetScript("OnMouseWheel")
    wheel(df, -2)
    check(df.cards[1].task == craftTask1 and not (firstRow.details and firstRow.details:IsShown()),
        "scrolling to the first Craft task clears the recycled row's detail pane")
    wheel(df, -1)
    check(df.cards[1].task == craftTask2 or df.cards[2].task == craftTask2,
        "the last task is reachable in a short ledger")
    df.GetTop = nil
    df.bucketTabs.ALL:GetScript("OnClick")()
end
check(df.bucketTabs and df.bucketTabs.ALL and strmatch(df.bucketTabs.ALL:GetText(), "All %(4%)")
    and strmatch(df.bucketTabs.SELL:GetText(), "Sell %(1%)")
    and strmatch(df.bucketTabs.BUY:GetText(), "Buy %(1%)")
    and strmatch(df.bucketTabs.CRAFT:GetText(), "Craft %(2%)"),
    "bucket filter tabs display live task counts per bucket")

-- Clicking a bucket tab filters the visible cards
df.bucketTabs.CRAFT:GetScript("OnClick")()
check(addon.activeBucket == "CRAFT" and df.cards[1]:IsShown() and df.cards[1].task == craftTask1
    and df.cards[2]:IsShown() and df.cards[2].task == craftTask2
    and not df.cards[3]:IsShown(),
    "clicking the Craft bucket tab filters the dashboard to Craft cards")
df.bucketTabs.ALL:GetScript("OnClick")()

-- Card visual elements: stripe, icon, headline profit on right, explanatory disabled button labels
local card1 = df.cards[1] -- sellTask1 (RESALE holding, holdQty=5, outputInBags=0)
check(card1.stripe ~= nil and card1.icon ~= nil and card1.icon:GetTexture() ~= nil,
    "task card renders a left colour stripe and item icon texture")
check(strmatch(card1.headerLeft:GetText() or "", "%[SELL%]")
    and strmatch(card1.headerLeft:GetText() or "", "HOLD")
    and strmatch(card1.headerRight:GetText() or "", "%+"),
    "card header pairs bucket/type badges on the left with headline net profit on the right")
check(not card1.headerRight:GetText():find("just now", 1, true),
    "a held card without a timed scan does not imply one on the card face")
check(not card1.craftBtn:IsShown() and card1.postBtn:GetText() == "Check Mail" and card1.postBtn.enabled == false,
    "resale holding card hides Craft button and explains why Post is disabled when stock is in mail")

-- Craft button state explains why when reagents are missing, in mail, or profession window is closed
local card3 = df.cards[3] -- craftTask1 (readyToCraft=true, Alchemy RECIPE)
C_TradeSkillUI = { IsTradeSkillReady = function() return false end }
addon:RefreshDirectorUI()
check(card3.craftBtn:IsShown() and card3.craftBtn:GetText() == "Open Prof" and card3.craftBtn.enabled == false,
    "craft button is disabled with 'Open Prof' when the required profession window is closed")
C_TradeSkillUI = {
    IsTradeSkillReady = function() return true end,
    IsDataSourceChanging = function() return false end,
    IsTradeSkillGuild = function() return false end,
    IsTradeSkillLinked = function() return false end,
    IsNPCCrafting = function() return false end,
    GetBaseProfessionInfo = function() return { professionName = "Alchemy" } end,
    CraftRecipe = function() end,
}
addon:RefreshDirectorUI()
check(card3.craftBtn:GetText() == "Craft" and card3.craftBtn.enabled == true,
    "craft button enables with 'Craft' once the matching profession window is open")

local card4 = df.cards[4] -- craftTask2 (readyToCraft=false)
check(card4.craftBtn:GetText() == "Inspect" and card4.craftBtn.enabled == false
    and card4.postBtn:GetText() == "Craft First" and card4.postBtn.enabled == false,
    "unready craft card disables Craft ('Inspect') and Post ('Craft First') with clear reasons")

-- Evidence tooltip populates on hover
local tooltipLines = {}
local tooltipOwner, tooltipShown
GameTooltip = {
    SetPoint = function() end, ClearAllPoints = function() end,
    SetOwner = function(_, owner) tooltipOwner = owner end,
    ClearLines = function() wipe(tooltipLines) end,
    SetText = function(_, text) tinsert(tooltipLines, text) end,
    AddLine = function(_, text) tinsert(tooltipLines, text) end,
    Show = function() tooltipShown = true end,
    Hide = function() tooltipShown = false end,
    IsOwned = function(_, owner) return tooltipOwner == owner end,
}
local function batchTip(task)
    addon:ShowTaskCardTooltip({ task = task })
    return table.concat(tooltipLines, " | ")
end
buyTask1.refPrice = 10000
buyTask1.discount = 0.40
buyTask1.refSamples = 8
buyTask1.refSpan = 4 * DAY
buyTask1.refSpread = 0.12
buyTask1.refConfidence = "high"
buyTask1.priceAge = 180
local card2 = df.cards[2] -- buyTask1
card2:GetScript("OnEnter")(card2)
local joinedTip = table.concat(tooltipLines, " | ")
check(strmatch(joinedTip, "Usual price:") and strmatch(joinedTip, "8 samples")
    and strmatch(joinedTip, "high confidence"),
    "hovering a snipe card populates GameTooltip with usual price and sample history evidence")
check(tooltipOwner == card2 and tooltipShown
    and joinedTip:find("Why this card: the scanned ask is below its local price history.", 1, true)
    and joinedTip:find("Local asking-price history: 8 samples", 1, true)
    and joinedTip:find("AH scan inputs: oldest 3m at evaluation", 1, true)
    and joinedTip:find("A live listing check could confirm the price.", 1, true),
    "snipe hover explains the discount, reuses dated asking-price evidence, and offers an optional check")

do -- The actual button hover handlers show distinct help and hide only their own tooltip
    local function hover(btn)
        wipe(tooltipLines)
        btn:GetScript("OnEnter")(btn)
        return table.concat(tooltipLines, " | ")
    end
    check(hover(df.refreshBtn):find("without", 1, true) and tooltipShown and tooltipOwner == df.refreshBtn,
        "Refresh hover explains rebuilding without a scan")
    df.refreshBtn:GetScript("OnLeave")(df.refreshBtn)
    check(not tooltipShown, "leaving Refresh hides its tooltip")
    check(hover(df.whyBtn):find("block", 1, true), "Why hover explains blockers")
    for _, btn in ipairs({ df.actionBtn, df.learnBtn, df.altBtn, df.bucketTabs.ALL, df.bucketTabs.SELL,
        df.bucketTabs.BUY, df.bucketTabs.CRAFT, addon:CreateStepStrip().button }) do
        check(#hover(btn) > 0 and tooltipOwner == btn, "button hover explains " .. tostring(btn.frameName))
    end
    check(df.closeBtn:GetScript("OnEnter") ~= nil, "close button has hover help")
    check(hover(df.closeBtn):find("Close", 1, true), "close button explains its action")
    df.closeBtn:GetScript("OnLeave")(df.closeBtn)
    check(not tooltipShown, "leaving the close button hides its tooltip")
    hover(df.refreshBtn)
    local onHide = df.refreshBtn:GetScript("OnHide")
    check(onHide ~= nil, "button cleans up its tooltip if hidden")
    if onHide then onHide(df.refreshBtn) end
    check(not tooltipShown, "hiding a hovered button clears its tooltip")
    check(hover(card4.craftBtn):find("material", 1, true), "disabled Craft hover explains missing materials")
    check(hover(card4.postBtn):find("craft", 1, true), "disabled Post hover explains craft-first blocker")
    local savedCraft, savedPost = card4.craftBtn:GetText(), card4.postBtn:GetText()
    for label, expected in pairs({ ["Craft"] = "Craft", ["Open Prof"] = "profession", ["Make Part"] = "intermediate",
        ["Convert"] = "instructions", ["Disenchant"] = "instructions", ["Mail Alt"] = "mail" }) do
        card4.craftBtn:SetText(label)
        check(hover(card4.craftBtn):find(expected, 1, true), "craft tooltip follows " .. label)
    end
    for label, expected in pairs({ ["Post"] = "Post", ["Cancel"] = "Cancel", ["Scan Price"] = "fresh",
        ["Vendor"] = "vendor", ["No Post"] = "manually", ["In Mail"] = "mailbox" }) do
        card4.postBtn:SetText(label)
        check(hover(card4.postBtn):find(expected, 1, true), "post tooltip follows " .. label)
    end
    card4.postBtn:SetText("Unknown State")
    local okUnknown, unknownText = pcall(hover, card4.postBtn)
    check(okUnknown and unknownText == "", "an unrecognized button state does not display a function as tooltip text")
    card4.craftBtn:SetText(savedCraft)
    card4.postBtn:SetText(savedPost)
    card2:GetScript("OnEnter")(card2)
    check(tooltipOwner == card2 and table.concat(tooltipLines, " | "):find("Usual price", 1, true),
        "card evidence tooltip remains intact")
    check(table.concat(tooltipLines, " | "):find("inspect", 1, true),
        "task card tooltip explains the click action")
    df.whyBtn:GetScript("OnLeave")(df.whyBtn)
    check(tooltipShown and tooltipOwner == card2, "leaving a button does not hide another owner's tooltip")
    local cardHide = card2:GetScript("OnHide")
    check(cardHide ~= nil, "card clears its evidence tooltip if hidden")
    if cardHide then cardHide(card2) end
    check(not tooltipShown, "hiding the card hides its own tooltip")
    card2:GetScript("OnLeave")(card2)
end

---------------------------------------------------------------------------
-- Return-weighted ranking: a card is marked down by the share of the purse it ties up
---------------------------------------------------------------------------
local cheapBuy = { taskType = addon.TASK_TYPES.CONVERSION_FLIP, recipeName = "Rank Cheap", priorityScore = 10000,
    needQty = 1, purchasedQty = 0, targetUnitPrice = 10000, netProfit = 5000 }
local dearBuy = { taskType = addon.TASK_TYPES.CONVERSION_FLIP, recipeName = "Rank Dear", priorityScore = 15000,
    needQty = 1, purchasedQty = 0, targetUnitPrice = 100000, netProfit = 8000 }
check(addon:GetRankScore(dearBuy, 100000) == 7500 and addon:GetRankScore(cheapBuy, 100000) == 10000 / 1.1,
    "rank divides priority by one plus the share of the purse the card ties up")
check(addon:GetRankScore(dearBuy, 10000000) > addon:GetRankScore(cheapBuy, 10000000),
    "with a large purse the larger profit ranks first again")
check(addon:GetRankScore(dearBuy, nil) == 15000 and addon:GetRankScore(dearBuy, 0) == 15000,
    "without a gold reading the plain priority is used")
addon.CONFIG.RETURN_WEIGHT = 0
check(addon:GetRankScore(dearBuy, 100000) == 15000, "a return weight of 0 turns the markdown off")
addon.CONFIG.RETURN_WEIGHT = 1.0
local savedTasks = addon.activeTasks
addon.activeTasks = { dearBuy, cheapBuy }
money = 130000
addon:RankTasks()
check(addon.activeTasks[1] == cheapBuy, "with 1g to spend the cheap buy with the better return ranks first")
money = 10030000
addon:RankTasks()
check(addon.activeTasks[1] == dearBuy, "with 1000g to spend the bigger profit ranks first")
addon.snipesOutOfReach = 0
money = 130000
fire("PLAYER_MONEY")
check(addon.activeTasks[1] == cheapBuy and #addon.activeTasks == 2, "a change in gold re-ranks the cards in place")

-- Purse plan: buys share the gold in rank order
money = 130000 -- 1g spendable: the cheap buy fits, the dear one waits
addon:RankTasks()
local purse = addon:PlanPurse()
check(purse.committed == 10000 and purse.free == 90000 and purse.waiting == 1
    and dearBuy.overBudget and not cheapBuy.overBudget, "the plan commits the best buy and makes the rest wait")
local shownPlan = addon:SelectDashboardTasks("ALL", 6)
local dearShown = false
for i = 1, #shownPlan do dearShown = dearShown or shownPlan[i] == dearBuy end
check(not dearShown and #shownPlan == 1, "the All view shows only buys the purse covers together")
local function craftCard(n) return { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Fill " .. n,
    priorityScore = 1 } end
local fillC = { craftCard(1), craftCard(2), craftCard(3) }
addon.activeTasks = { cheapBuy, dearBuy, fillC[1], fillC[2], fillC[3] }
local filled = addon:SelectDashboardTasks("ALL", 4)
check(#filled == 4 and filled[4] == fillC[3], "a waiting buy does not use up a spare slot")
addon.activeTasks = { dearBuy, cheapBuy }
check(string.find(addon:GetHeaderSummaryText(), "Plan: ", 1, true)
    and string.find(addon:GetHeaderSummaryText(), "(+1 waiting)", 1, true), "status line shows the plan")
wipe(chatLog)
addon:HandleSlashCommand("status")
check(chatContains("Purse plan:") and chatContains("Waiting for gold: 1"), "/kcraft status reports the purse plan")
cheapBuy.purchasedQty = 1
purse = addon:PlanPurse()
check(purse.committed == 100000 and purse.free == 0 and not dearBuy.overBudget and purse.waiting == 0,
    "bought input frees its share of the plan")
cheapBuy.purchasedQty = 0
addon.pendingItemPurchase = { task = dearBuy }
purse = addon:PlanPurse()
check(not dearBuy.overBudget and purse.committed == 10000, "a purchase in progress is not re-planned")
addon.pendingItemPurchase = nil
local planSnipe = { taskType = addon.TASK_TYPES.RESALE, recipeName = "Plan Snipe", priorityScore = 1,
    needQty = 20, targetUnitPrice = 4000, maxUnitBuy = 7000, outputItemID = 59500 }
addon.activeTasks = { cheapBuy, planSnipe }
purse = addon:PlanPurse()
check(planSnipe.needQty == 12 and purse.committed == 10000 + 12 * 4000,
    "a snipe takes as many units as the gold left after the cards above covers")
local hungry = { taskType = addon.TASK_TYPES.RESALE, recipeName = "Hungry", priorityScore = 1,
    needQty = 5, targetUnitPrice = 4000, maxUnitBuy = 95000, outputItemID = 59501 }
addon.activeTasks = { cheapBuy, hungry }
addon:PlanPurse()
check(hungry.overBudget and hungry.needQty == 5, "a snipe with no unit left in the plan waits")
money = nil
local savedGetMoney = _G.GetMoney
_G.GetMoney = nil
check(addon:PlanPurse() == nil and not hungry.overBudget and addon.purse == nil,
    "without a gold reading nothing waits")
_G.GetMoney = savedGetMoney
money = 1000000
addon.activeTasks = savedTasks

---------------------------------------------------------------------------
-- Vendor-floor flips: an AH listing below what a vendor pays
---------------------------------------------------------------------------
local itemInfoCalls = 0
local savedItemInfo = _G.GetItemInfo
local savedBagCount = addon.GetBagItemCount
addon.GetBagItemCount = function(_, itemID) return snipeBags[itemID] or 0 end
_G.GetItemInfo = function(id)
    if id == 60001 or id == 60002 or id == 60003 then
        itemInfoCalls = itemInfoCalls + 1
        return "Vendor Item " .. id, nil, nil, nil, nil, nil, nil, nil, nil, nil, 1000
    end
    return savedItemInfo(id)
end
price(60001, 400)
check(addon:GetVendorSellPrice(60001) == 1000 and KwikCraftDB.vendorSell[60001] == 1000,
    "vendor sell price is read from item info and saved")
local callsBefore = itemInfoCalls
check(addon:GetVendorSellPrice(60001) == 1000 and itemInfoCalls == callsBefore,
    "a saved vendor price is not asked again")
check(addon:GetVendorSellPrice(59999) == nil, "an item whose data has not loaded has no vendor price yet")
price(60002, 1000)                                       -- listed at the vendor price: nothing in it
price(60003, 999); addon:GetMarketData().prices[60003].totalQuantity = 1 -- 1 copper: too little
addon:EvaluateTasks()
local function flipFor(id)
    for i = 1, #addon.activeTasks do
        local t2 = addon.activeTasks[i]
        if t2.isVendorFlip and t2.outputItemID == id then return t2 end
    end
end
local flip = flipFor(60001)
check(flip and flip.recipeName == "Vendor Vendor Item 60001" and flip.netProfit == 600 and flip.maxUnitBuy == 999
    and flip.needQty == 200 and flip.expectedProfit == 600,
    "a listing below the vendor price becomes a vendor flip")
check(not flipFor(60002) and not flipFor(60003), "no flip at the vendor price or for a copper")
addon.CONFIG.VENDOR_FLIP_MIN_PROFIT = 0
addon:EvaluateTasks()
local allFlips = addon:FindVendorFlips()
local atVendorPrice = false
for i = 1, #allFlips do atVendorPrice = atVendorPrice or allFlips[i].outputItemID == 60002 end
check(not atVendorPrice and flipFor(60003), "a listing at the vendor price is never a flip, whatever the minimum")
addon.CONFIG.VENDOR_FLIP_MIN_PROFIT = 500
check(flip and addon:GetTaskBucket(flip) == addon.BUCKETS.BUY, "a vendor flip is a buy")
addon:GetMarketData().prices[60001].timestamp = serverNow - 7200
addon:EvaluateTasks()
check(not flipFor(60001), "an old price is never a vendor flip")
-- A vendor flip takes the item over a snipe on it
history(60001, { 10000, 10000, 10000, 10000, 10000, 10000 })
price(60001, 400)
local sniped = false
local snipeList = addon:FindSnipes()
for i = 1, #snipeList do sniped = sniped or snipeList[i].outputItemID == 60001 end
check(sniped, "the item is a snipe as well as a vendor flip")
addon:EvaluateTasks()
local onItem = 0
for i = 1, #addon.activeTasks do
    if addon.activeTasks[i].outputItemID == 60001 then onItem = onItem + 1 end
end
flip = flipFor(60001)
check(flip and onItem == 1, "a vendor flip replaces a snipe on the same item")
local flipLine1, flipLine2
for i = 1, #df.cards do
    if df.cards[i].task == flip then flipLine1, flipLine2 = df.cards[i].line1.text, df.cards[i].line2.text end
end
check(flipLine1 and string.find(flipLine1, "a vendor pays", 1, true)
    and string.find(flipLine2, "Sell to any vendor", 1, true), "the card says to sell it to a vendor")
money = 30000 + 300
addon:EvaluateTasks()
check(not flipFor(60001) and addon.snipesOutOfReach >= 1, "a vendor flip the character cannot pay for is not offered")
money = 1000000
addon:EvaluateTasks()
flip = flipFor(60001)
addon:CreditPurchase(flip, 60001, 10, 4000)
local vendorHeld = addon:GetResaleHoldings()[60001]
check(vendorHeld and vendorHeld.vendor == true and vendorHeld.qty == 10,
    "stock bought on a vendor flip is held for a vendor")
snipeBags[60001] = 10
addon:EvaluateTasks()
flip = flipFor(60001)
check(flip and flip.holdQty == 10 and addon:GetTaskBucket(flip) == addon.BUCKETS.SELL,
    "while the listing is still cheap the flip card carries the stock bought on it")
addon:GetMarketData().prices[60001].timestamp = serverNow - 7200
addon:EvaluateTasks()
flip = flipFor(60001)
check(flip and flip.isHolding and flip.recipeName == "Vendor Vendor Item 60001" and flip.netProfit == 600,
    "held vendor stock keeps a vendor card at the vendor price once the listing is gone")
wipe(chatLog)
check(addon:ExecuteTaskPost(flip) == false and chatContains("to any vendor"), "vendor stock is never posted")
snipeBags[60001] = 4
addon:SyncResaleHoldings()
check(addon:GetResaleHoldings()[60001].qty == 4, "selling to a vendor shrinks the holding")
snipeBags[60001] = nil
KwikCraftDB.resale = {}
for id = 60001, 60003 do addon:GetMarketData().prices[id] = nil; addon:GetMarketData().priceHistory[id] = nil end
_G.GetItemInfo = savedItemInfo
addon.GetBagItemCount = savedBagCount
addon:EvaluateTasks()

---------------------------------------------------------------------------
-- Skill ranks: read from the skill list, else from the profession list
---------------------------------------------------------------------------
local savedLines = skillLines
skillLines = {}
check(addon:SyncSkillLines() == 0 and KwikCraftDB.chars[ME].skills.Mining.rank == 130,
    "an empty skill list keeps the ranks recorded earlier")
_G.GetProfessions = function() return 1, nil, 2 end
_G.GetProfessionInfo = function(i)
    if i == 1 then return "Alchemy", nil, 210, 225 end
    return "Herbalism", nil, 190, 225
end
check(addon:SyncSkillLines() == 2 and KwikCraftDB.chars[ME].skills.Alchemy.rank == 210
    and KwikCraftDB.chars[ME].skills.Herbalism.rank == 190 and addon.skillSyncNote == "profession list",
    "the profession list fills in when the skill list is empty")
_G.GetProfessions = nil; _G.GetProfessionInfo = nil
wipe(chatLog)
addon:SyncSkillLines()
addon:HandleSlashCommand("status")
check(chatContains("Skill ranks could not be read") and chatContains("skill ranks: 2"),
    "/kcraft status says when skill ranks cannot be read and how many are recorded")
skillLines = savedLines
addon:SyncSkillLines()
check(KwikCraftDB.chars[ME].skills.Mining.rank == 130 and addon.skillSyncNote == "skill list",
    "the skill list is read again once it loads")
local gotWorld = false
for _, h in ipairs(addon.eventHandlers.PLAYER_ENTERING_WORLD or {}) do gotWorld = gotWorld or h ~= nil end
check(gotWorld, "skill ranks are read again on entering the world")

---------------------------------------------------------------------------
-- Flat buttons
---------------------------------------------------------------------------
check(not createdTemplates.UIPanelButtonTemplate, "no button uses UIPanelButtonTemplate")
local scanBtn = df.actionBtn
check(scanBtn.isFlat and scanBtn.flatStyle == "accent" and df.cards[1].postBtn.isFlat and df.learnBtn.isFlat,
    "scan, card and header buttons are flat")
local bgLog = {}
scanBtn.surfaceFill.SetColorTexture = function(_, r) tinsert(bgLog, r) end
scanBtn.enabled = true
scanBtn:GetScript("OnEnter")(scanBtn)
scanBtn:GetScript("OnLeave")(scanBtn)
check(#bgLog == 2 and bgLog[1] > bgLog[2], "hovering a flat button lifts it and leaving restores it")
wipe(bgLog)
scanBtn.enabled = false
scanBtn:GetScript("OnEnter")(scanBtn)
check(#bgLog == 1 and bgLog[1] < 0.1, "a disabled flat button does not light up")
scanBtn.hovered = nil
scanBtn.enabled = true
addon:SetActiveBucket("BUY")
check(df.bucketTabs.BUY.flatStyle == "selected" and df.bucketTabs.ALL.flatStyle == "normal"
    and not string.find(df.bucketTabs.BUY.text, "|c", 1, true), "the active tab is styled, not colour-coded")
addon:SetActiveBucket("ALL")

---------------------------------------------------------------------------
-- Sale outcomes from auction mail
---------------------------------------------------------------------------
do
local inbox = {}
_G.AUCTION_EXPIRED_MAIL_SUBJECT = "Auction expired: %s"
_G.AUCTION_REMOVED_MAIL_SUBJECT = "Auction cancelled: %s"
_G.GetInboxNumItems = function() return #inbox end
_G.GetInboxHeaderInfo = function(i)
    local m = inbox[i]
    return nil, nil, "Auction House", m.subject, m.money or 0, 0, m.expires and (m.expires - serverNow) / DAY or nil, 1
end
_G.GetInboxInvoiceInfo = function(i)
    local inv = inbox[i].invoice
    if not inv then return nil end
    return inv[1], inv[2], "Buyer", inv[3], inv[3], 0, 0, 0, 0, 0, inv[4]
end
_G.GetInboxItem = function(i)
    local at = inbox[i].attach
    if not at then return nil end
    return "Item", at[1], nil, at[2]
end
local function soldMail(name, bid, count, attached, expires)
    return { subject = "Auction successful: " .. name, money = attached, expires = expires or serverNow + 30 * DAY,
        invoice = { "seller", name, bid, count } }
end
addon:RecordPostDetails(61001, "Mail Ore", 10, 300, 2)
check(KwikCraftDB.postedNames["Mail Ore"] == 61001 and addon:GetMarketData().deposits[61001].perUnit == 30,
    "a post records the item's name and its deposit per unit")
check(KwikCraftDB.postedNames["Snipe Item 50001"] == 50001 and addon:GetMarketData().deposits[50001].perUnit > 0
    and addon:GetMarketData().deposits[50001].duration == 2, "a confirmed post saves its deposit for later cards")
resetLedger()
inbox = {
    soldMail("Mail Ore", 5000, 2, 4800),
    soldMail("Mail Ore", 5000, 2, 4800),
    { subject = "Auction expired: Mail Ore", expires = serverNow + 30 * DAY, attach = { 61001, 1 } },
    { subject = "Auction cancelled: Mail Ore", expires = serverNow + 30 * DAY, attach = { 61001, 3 } },
    { subject = "Auction won: Mail Ore", expires = serverNow + 30 * DAY, invoice = { "buyer", "Mail Ore", 900, 1 },
        attach = { 61001, 1 } },
    { subject = "Hello there", money = 100, expires = serverNow + 30 * DAY },
}
check(addon:ReadAuctionMail() == 4, "two sales, a return and a cancellation are read; a purchase and a letter are not")
local oreStats = KwikCraftDB.sales[61001]
check(oreStats and oreStats.sold == 4 and oreStats.gross == 10000 and oreStats.received == 9600
    and oreStats.expired == 1 and oreStats.cancelled == 3,
    "the item's record counts units sold, returned and cancelled")
check(KwikCraftDB.ledger.soldUnits == 4 and KwikCraftDB.ledger.received == 9600
    and KwikCraftDB.ledger.grossSales == 10000 and KwikCraftDB.ledger.expiredUnits == 1,
    "the ledger takes the sale gold actually received")
check(addon:ReadAuctionMail() == 0 and oreStats.sold == 4, "mail still in the inbox is not counted twice")
serverNow = serverNow + 3600
check(addon:ReadAuctionMail() == 0, "an hour later the same mail is still recognised")
for i = 1, #inbox do inbox[i].expires = inbox[i].expires + 420 end
check(addon:ReadAuctionMail() == 0, "a few minutes' drift in the time left does not make it a new mail")
for i = 1, #inbox do inbox[i].expires = inbox[i].expires - 420 end
table.remove(inbox, 1)
check(addon:ReadAuctionMail() == 0 and oreStats.sold == 4, "taking one of two identical sales loses neither")
tinsert(inbox, soldMail("Mail Ore", 5000, 2, 4800))
check(addon:ReadAuctionMail() == 1 and oreStats.sold == 6, "a new identical sale later on is counted")
local mailItemInfo = _G.GetItemInfo
_G.GetItemInfo = function(nameOrID)
    if nameOrID == "Wool Cloth" then return "Wool Cloth", "|cffffffff|Hitem:2592::::::::|h[Wool Cloth]|h|r" end
    if nameOrID == "Linked Gem" then return "Linked Gem", "|cffffffff|Hitem:63001::::::::|h[Linked Gem]|h|r" end
    return mailItemInfo(nameOrID)
end
inbox = { soldMail("Wool Cloth", 300, 1, 285), soldMail("Mystery Thing", 700, 1, 665) }
check(addon:ReadAuctionMail() == 2 and KwikCraftDB.sales[2592] and KwikCraftDB.sales[2592].sold == 1
    and KwikCraftDB.sales["Mystery Thing"].received == 665,
    "a sale is filed under the item id the client knows, else under its name")
inbox = { soldMail("Linked Gem", 900, 1, 855) }
check(addon:ReadAuctionMail() == 1 and KwikCraftDB.sales[63001] and KwikCraftDB.sales[63001].sold == 1,
    "a sale of an item no recipe names is filed under the id from its item link")
_G.GetItemInfo = mailItemInfo
addon.itemNames[61999] = "Mystery Thing"
check(addon:GetSaleStats(61999) and addon:GetSaleStats(61999).sold == 1, "a sale filed by name is found by item id")
KwikCraftDB.mailSeen["old"] = serverNow - 2 * DAY
addon:ReadAuctionMail()
check(KwikCraftDB.mailSeen["old"] == nil, "records of mail long gone are dropped")
local invoiceInfo = _G.GetInboxInvoiceInfo
_G.GetInboxInvoiceInfo = function() error("no invoices") end
inbox = { { subject = "Auction expired: Mail Ore", expires = serverNow + 29 * DAY, attach = { 61001, 2 } } }
check(addon:ReadAuctionMail() == 1 and oreStats.expired == 3, "returns are still read when invoices fail")
_G.GetInboxInvoiceInfo = invoiceInfo
local savedNum = _G.GetInboxNumItems
_G.GetInboxNumItems = nil
check(addon:ReadAuctionMail() == 0, "no inbox API, nothing read")
_G.GetInboxNumItems = savedNum
inbox = { soldMail("Mail Ore", 5000, 1, 2400, serverNow + 28 * DAY) }
local evalsBefore = 0
local savedEval = addon.EvaluateTasks
addon.EvaluateTasks = function(self2) evalsBefore = evalsBefore + 1; return savedEval(self2) end
fire("MAIL_INBOX_UPDATE")
check(oreStats.sold == 7 and evalsBefore == 1, "opening the mailbox records new sales and re-prices the cards")
fire("MAIL_INBOX_UPDATE")
check(evalsBefore == 1, "nothing new in the mail, no re-pricing")
addon.EvaluateTasks = savedEval

-- Sell-through: measured from enough units, assumed until then
local rate, measured = addon:GetSellThrough(61001) -- 7 sold, 3 returned
check(math.abs(rate - 0.7) < 1e-9 and measured, "sell-through is units sold over units sold or returned")
rate, measured = addon:GetSellThrough(2592)
check(rate == 0.5 and not measured, "one sale is too few to measure; the assumption is used")
check(addon:GetSellThrough(61888) == 0.5, "an item never listed uses the assumption")

-- Deposits: the posted one, else an estimate from the vendor price
check(addon:GetDepositPerUnit(61001) == 30 and select(2, addon:GetDepositPerUnit(61001)) == "posted",
    "the deposit actually paid is used")
addon:RecordPostDetails(61002, "Long Ore", 1, 500, 3)
check(addon:GetDepositPerUnit(61002) == nil, "a deposit paid for another duration is not used")
KwikCraftDB.vendorSell[61003] = 1000
check(addon:GetDepositPerUnit(61003) == 300 and select(2, addon:GetDepositPerUnit(61003)) == "estimate",
    "without a post the deposit is estimated from the vendor price")

local function saleTask(id, fields)
    local task = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Sale " .. id, outputItemID = id,
        netProfit = 1000, batchNetProfit = 5000, batchCrafts = 5, avgMade = 1, roi = 0.5, priorityScore = 1500 }
    for key, value in pairs(fields or {}) do task[key] = value end
    return task
end
local st = saleTask(61001)
addon:ApplySaleOutcomes(st)
-- 30 deposit, 70% sell: each sale loses 30 * (1 / 0.7 - 1) = 12.9 -> 13 in returned listings
check(st.depositLoss == 13 and st.netProfit == 987 and st.batchNetProfit == 5000 - 65,
    "profit is lowered by the deposits a sale is expected to lose")
check(math.abs(st.priorityScore - (1500 - 13 * 1.5) * 0.7) < 1e-6,
    "a measured sell-through ranks the card by it")
addon:ApplySaleOutcomes(st)
check(st.netProfit == 987, "a card is adjusted once")
local st2 = saleTask(61001, { avgMade = 2 })
addon:ApplySaleOutcomes(st2)
check(st2.depositLoss == 26, "a craft making two units loses two deposits")
local st3 = saleTask(61003)
addon:ApplySaleOutcomes(st3)
check(st3.depositLoss == 300 and st3.priorityScore == 1500 - 300 * 1.5 and not st3.sellThroughMeasured,
    "an assumed sell-through prices deposits but leaves the rank otherwise alone")
local vf = saleTask(61001, { isVendorFlip = true })
addon:ApplySaleOutcomes(vf)
check(vf.netProfit == 1000 and not vf.depositLoss, "a vendor flip pays no deposit")
KwikCraftDB.sales[61004] = { sold = 0, expired = 6, cancelled = 0, gross = 0, received = 0 }
addon:RecordPostDetails(61004, "Dud Ore", 1, 30, 2)
local dud = saleTask(61004, { netProfit = 200 })
addon:ApplySaleOutcomes(dud)
check(dud.depositLoss == 270 and dud.netProfit == -70, "an item that never sells uses the lowest sell-through")
check(addon:IsLossAfterDeposits(dud), "a card the deposits make a loss is not an offer")
dud.outputInBags = 2
check(not addon:IsLossAfterDeposits(dud), "stock already made keeps its card")
dud.outputInBags = nil
dud.taskType = addon.TASK_TYPES.SKILL_UP
check(not addon:IsLossAfterDeposits(dud), "a skill-up keeps its card")
check(not addon:IsLossAfterDeposits(st), "a card still in profit stays")

-- A snipe the deposits eat into is no bargain
history(61005, { 10000, 10000, 10000, 10000, 10000, 10000 })
price(61005, 5000)
KwikCraftDB.watchlist[61005] = true
local function snipeListed(id)
    local found = addon:FindSnipes()
    for i = 1, #found do if found[i].outputItemID == id then return found[i] end end
end
check(snipeListed(61005) and snipeListed(61005).depositLoss == 0, "the snipe stands while no deposit is known")
addon:RecordPostDetails(61005, "Snipe Item 61005", 1, 2500, 2)
local _, watchedNow = addon:FindSnipes()
check(not snipeListed(61005) and watchedNow[61005] == "no bargain after deposits",
    "a snipe whose margin the deposits take is dropped and says why")
-- Every card the evaluation keeps has been priced on its sales, and losses are dropped
addon:GetMarketData().deposits[61005] = nil
local saleBagCount = addon.GetBagItemCount
addon.GetBagItemCount = function() return 0 end
addon:EvaluateTasks()
local allAdjusted, victim = true, nil
for i = 1, #addon.activeTasks do
    local task = addon.activeTasks[i]
    if task.outputItemID and task.outputItemID > 0 and not task.isVendorFlip then
        allAdjusted = allAdjusted and task.saleAdjusted == true
        if not victim and not task.isHolding and (task.holdQty or 0) == 0 and (task.outputInBags or 0) == 0
            and task.taskType ~= addon.TASK_TYPES.SKILL_UP and task.taskType ~= addon.TASK_TYPES.RESALE then
            victim = task
        end
    end
end
check(allAdjusted, "every evaluated card is priced on its sales")
check(victim ~= nil, "an evaluated craft card is available to price out")
if victim then
    local victimID, victimName = victim.outputItemID, victim.recipeName
    addon:GetMarketData().deposits[victimID] = { perUnit = 10000000, duration = 2 }
    addon:EvaluateTasks()
    local still = false
    for i = 1, #addon.activeTasks do
        local other = addon.activeTasks[i]
        still = still or (other.recipeName == victimName and other.outputItemID == victimID)
    end
    check(not still, "the evaluation drops a card the deposits make a loss")
    addon:GetMarketData().deposits[victimID] = nil
end
addon.GetBagItemCount = saleBagCount
KwikCraftDB.watchlist[61005] = nil
addon:GetMarketData().prices[61005] = nil
addon:GetMarketData().priceHistory[61005] = nil

-- Ledger and /kcraft sales
KwikCraftDB.ledger = { spent = 10000, posted = 0, purchases = 1, posts = 0, deposits = 500, received = 12000 }
wipe(chatLog)
addon:HandleSlashCommand("ledger")
local cashLine
for i = 1, #chatLog do if string.find(chatLog[i], "cash so far", 1, true) then cashLine = chatLog[i] end end
check(cashLine and not string.find(cashLine, "so far: -", 1, true) and string.find(cashLine, "15", 1, true),
    "cash so far is received minus bought minus deposits")
KwikCraftDB.ledger.received = 0
wipe(chatLog)
addon:HandleSlashCommand("ledger")
check(chatContains("cash so far: -"), "cash so far can be negative")
wipe(chatLog)
addon:HandleSlashCommand("sales")
local oreLine, mysteryLine
for i = 1, #chatLog do
    if string.find(chatLog[i], "Mail Ore:", 1, true) then oreLine = i end
    if string.find(chatLog[i], "Mystery Thing:", 1, true) then mysteryLine = i end
end
check(oreLine and chatContains("Mail Ore: sold 7 of 10 (70%)") and chatContains("3 cancelled")
    and mysteryLine and oreLine < mysteryLine, "/kcraft sales lists items by gold received")
local savedSales = KwikCraftDB.sales
KwikCraftDB.sales = {}
wipe(chatLog)
addon:HandleSlashCommand("sales")
check(chatContains("No auction mail read yet"), "/kcraft sales says when no mail has been read")
KwikCraftDB.sales = savedSales

-- The card tooltip explains the sales evidence
local function saleHover(task, bucket)
    local oldTask, oldBucket = card2.task, addon.activeBucket
    card2.task, addon.activeBucket = task, bucket or "ALL"
    card2:GetScript("OnEnter")(card2)
    local text = table.concat(tooltipLines, " | ")
    card2:GetScript("OnLeave")(card2)
    card2.task, addon.activeBucket = oldTask, oldBucket
    return text
end
local tipText = saleHover(st)
check(tipText:find("Your auction mail (all houses): 7 sold, 3 expired", 1, true)
    and tipText:find("70% sold", 1, true)
    and tipText:find("Expected deposit loss: " .. addon:FormatGold(13) .. " per craft", 1, true)
    and tipText:find("your posted deposit", 1, true),
    "craft hover reports personal outcomes and the recorded deposit behind the per-craft loss")
tipText = saleHover(st3)
check(tipText:find("no sold/expired sample", 1, true) and tipText:find("assuming 50% sell", 1, true)
    and tipText:find("estimated deposit", 1, true) and not tipText:find("0% sold", 1, true),
    "no personal sample is distinct from measured zero and labels the assumed rate and deposit")
tipText = saleHover(dud)
check(tipText:find("Your auction mail (all houses): 0 sold, 6 expired", 1, true) and tipText:find("0% sold", 1, true)
    and not tipText:find("assuming", 1, true), "measured zero sales is a real personal observation")
local thin, unknown = saleTask(2592), saleTask(61888)
addon:ApplySaleOutcomes(thin)
addon:ApplySaleOutcomes(unknown)
tipText = saleHover(thin)
check(tipText:find("Your auction mail (all houses): 1 sold, 0 expired", 1, true)
    and tipText:find("assuming 50% sell", 1, true) and not tipText:find("100% sold", 1, true),
    "small personal samples display their counts but do not replace the assumed rate")
tipText = saleHover(unknown)
check(tipText:find("Expected deposit loss: unknown (no deposit estimate).", 1, true),
    "a missing deposit estimate is not a zero loss")
KwikCraftDB.sales[61888] = { sold = 6 }
addon:RecordPostDetails(61888, "Zero Loss", 1, 30, 2)
local zeroLoss = saleTask(61888)
addon:ApplySaleOutcomes(zeroLoss)
tipText = saleHover(zeroLoss)
check(tipText:find("Expected deposit loss: " .. addon:FormatGold(0) .. " per craft", 1, true),
    "known zero expected loss is displayed when the model has a deposit")
KwikCraftDB.sales[61888], KwikCraftDB.postedNames["Zero Loss"] = nil, nil
addon:GetMarketData().deposits[61888] = nil

local types = addon.TASK_TYPES
local heldOffer = saleTask(61001, { taskType = types.RESALE, holdQty = 3, discount = 0.4,
    refPrice = 9000, refSamples = 2, refSpan = DAY })
tipText = saleHover(heldOffer)
check(tipText:find("Why this card: you already bought this stock.", 1, true)
    and tipText:find("Local asking-price history: 2 samples", 1, true)
    and tipText:find("No current scan used in this estimate.", 1, true)
    and not tipText:find("scanned ask is below", 1, true) and not tipText:find("confidence", 1, true),
    "held resale is explained by owned stock without attributing missing confidence or a current scan")
heldOffer.discount = nil
tipText = saleHover(heldOffer)
check(tipText:find("Saved target price:", 1, true) and not tipText:find("Usual price:", 1, true),
    "an unusable local history does not turn a held stock's saved target into an observed reference")
heldOffer.undercutAuctionID = 123
tipText = saleHover(heldOffer)
check(tipText:find("Why this card: your listing has been undercut.", 1, true),
    "an undercut card explains why the existing listing is shown")
tipText = saleHover(vf)
check(tipText:find("Why this card: the vendor payout exceeds the scanned ask.", 1, true)
    and not tipText:find("Sure profit", 1, true) and not tipText:find("Your auction mail", 1, true)
    and not tipText:find("Expected deposit loss", 1, true), "vendor flips use the vendor baseline, not sale mail")
tipText = saleHover(saleTask(61001, { taskType = types.RESALE, isVendorFlip = true, isHolding = true,
    holdUnitCost = 100, targetUnitPrice = 100, vendorPrice = 200 }))
check(tipText:find("Why this card: you already bought this stock for vendor resale.", 1, true)
    and tipText:find("bought at", 1, true) and not tipText:find("scanned ask", 1, true),
    "held vendor stock does not present its buy cost as a current ask")
tipText = saleHover(saleTask(61001, { usesEstimate = true, priceAge = 180 }))
check(tipText:find("Why this card: estimated output value covers the material cost with room to spare.", 1, true)
    and tipText:find("Auctionator estimate (age unknown)", 1, true)
    and not tipText:find("AH scan inputs:", 1, true), "profit-craft hover does not date the external estimate")
tipText = saleHover(dud)
check(tipText:find("Why this card: this recipe offers a possible skill-up.", 1, true),
    "a skill-up card has a reason even when the economic estimate is a loss")
local conversion = saleTask(61001, { taskType = types.CONVERSION_FLIP, avgMade = 2 })
addon:ApplySaleOutcomes(conversion)
tipText = saleHover(conversion)
check(tipText:find("Why this card: the estimated conversion output is worth more than the input.", 1, true)
    and tipText:find("Expected deposit loss: " .. addon:FormatGold(26) .. " per conversion", 1, true),
    "conversion evidence scopes expected loss to its full yield")
local disenchant = saleTask(61001, { taskType = types.DISENCHANT_EV })
addon:ApplySaleOutcomes(disenchant)
tipText = saleHover(disenchant)
check(tipText:find("Why this card: estimated material value exceeds the input cost; drops can vary.", 1, true)
    and tipText:find("Your auction mail (all houses; main material): 7 sold, 3 expired", 1, true)
    and tipText:find("per disenchant, main material only", 1, true),
    "disenchant evidence does not present one material's outcomes as the whole drop table")
st.outputInBags, st.usesEstimate = 1, true
tipText = saleHover(st, "CRAFT")
check(tipText:find("Why this card: you already have finished output in your bags.", 1, true)
    and tipText:find("Craft sort margin: unknown", 1, true)
    and tipText:find("Task estimate (separate from Craft sort):", 1, true)
    and tipText:find("Your auction mail (all houses): 7 sold, 3 expired", 1, true)
    and tipText:find("Auctionator estimate (age unknown)", 1, true)
    and not tipText:find("Est. net:", 1, true),
    "unknown Craft sort margin stays unknown without hiding the separate task evidence")
end

---------------------------------------------------------------------------
-- Next-step key
---------------------------------------------------------------------------
do
local bindingsXml = assert(io.open(addonDir .. "Bindings.xml")):read("*a")
check(strmatch(bindingsXml, 'name="KWIKCRAFT_NEXT_STEP"')
    and strmatch(bindingsXml, "KwikCraft_NextStep%(%)")
    and type(_G.KwikCraft_NextStep) == "function"
    and type(_G.BINDING_NAME_KWIKCRAFT_NEXT_STEP) == "string",
    "Bindings.xml binds the next-step key to the addon's handler")
local spy = {}
local function spyOn(name)
    local saved = addon[name]
    addon[name] = function(_, task) tinsert(spy, { name, task }); return true end
    return function() addon[name] = saved end
end
local restores = {}
for _, name in ipairs({ "TriggerNextBatchScan", "ExecuteTaskPost", "ExecuteTaskCraft", "ExecuteCancelUndercut",
    "InspectTaskCommodity", "ExecuteTaskCommodityPurchase" }) do
    tinsert(restores, spyOn(name))
end
local function lastSpy() return spy[#spy] and spy[#spy][1], spy[#spy] and spy[#spy][2] end
local savedActive = addon.activeTasks
for i = 1, #df.cards do df.cards[i].postBtn.shown = true end -- a child button is shown unless hidden
local function showOnly(shown)
    addon.activeTasks = shown
    addon:SetActiveBucket("ALL")
end
df:Hide()
wipe(chatLog)
check(addon:DoNextStep() == false and chatContains("Open the auction house first") and #spy == 0,
    "the key does nothing with the auction house closed")
df:Show()
showOnly({})
addon:DoNextStep()
check(lastSpy() == "TriggerNextBatchScan", "with no cards the key scans")
local undercutTask = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Key Undercut", outputItemID = 62001,
    outputName = "Key Undercut", undercutAuctionID = 7, outputInBags = 1, priorityScore = 5 }
showOnly({ undercutTask })
addon:DoNextStep()
local spyName, spyTask = lastSpy()
check(spyName == "ExecuteCancelUndercut" and spyTask == undercutTask, "the key cancels an undercut listing")
local convertTask = { taskType = addon.TASK_TYPES.CONVERSION_FLIP, recipeName = "Key Convert", outputItemID = 62002,
    outputName = "Key Convert", readyToCraft = true, priorityScore = 5, needQty = 1, purchasedQty = 1 }
showOnly({ convertTask })
addon:DoNextStep()
spyName, spyTask = lastSpy()
check(spyName == "ExecuteTaskCraft" and spyTask == convertTask, "the key crafts a card that is ready")
local keySnipe = { taskType = addon.TASK_TYPES.RESALE, recipeName = "Key Snipe", outputItemID = 62003,
    outputName = "Key Snipe", targetItemID = 62003, needQty = 3, purchasedQty = 0, targetUnitPrice = 100,
    maxUnitBuy = 150, priorityScore = 5 }
showOnly({ keySnipe })
addon:DoNextStep()
spyName, spyTask = lastSpy()
check(spyName == "InspectTaskCommodity" and spyTask == keySnipe and df.cards[1].stage == 2,
    "the key's first press on a buy inspects the listing")
local function inspected(t)
    t.verifiedAt, t.verifiedItemID, t.verifiedCheapQty = serverNow, t.targetItemID, t.needQty
    addon:RefreshDirectorUI()
end
inspected(keySnipe)
addon:DoNextStep()
spyName, spyTask = lastSpy()
check(spyName == "ExecuteTaskCommodityPurchase" and spyTask == keySnipe, "the next press takes the buy step")
local keySnipe2 = { taskType = addon.TASK_TYPES.RESALE, recipeName = "Key Snipe 2", outputItemID = 62004,
    outputName = "Key Snipe 2", targetItemID = 62004, needQty = 1, purchasedQty = 0, targetUnitPrice = 100,
    maxUnitBuy = 150, priorityScore = 1 }
showOnly({ keySnipe, keySnipe2 })
df.cards[2]:GetScript("OnClick")(df.cards[2])
inspected(keySnipe2)
addon:DoNextStep()
spyName, spyTask = lastSpy()
check(df.cards[2].task == keySnipe2 and spyName == "ExecuteTaskCommodityPurchase" and spyTask == keySnipe2,
    "the key works on the selected card rather than the top one")
local stalePost = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Key Stale", outputItemID = 62005,
    outputName = "Key Stale", outputInBags = 2, readyToCraft = true, priorityScore = 5 }
showOnly({ stalePost })
local spyCount = #spy
addon:DoNextStep()
check(df.cards[1].postBtn:GetText() == "Scan Price" and lastSpy() == "TriggerNextBatchScan" and #spy == spyCount + 1,
    "a price too old to post at sends the key to scan")
local vendorHeldTask = { taskType = addon.TASK_TYPES.RESALE, isVendorFlip = true, isHolding = true,
    recipeName = "Vendor Key Item", outputItemID = 62006, outputName = "Key Item", holdQty = 5, needQty = 0,
    priorityScore = 5 }
showOnly({ vendorHeldTask })
spyCount = #spy
wipe(chatLog)
check(addon:DoNextStep() == false and #spy == spyCount and chatContains("sell it to any vendor"),
    "vendor stock gets a hint, not an auction call")
showOnly({ keySnipe })
keySnipe.overBudget = true
spyCount = #spy
wipe(chatLog)
check(addon:DoNextStep() == false and #spy == spyCount and chatContains("wait for gold"),
    "a buy waiting for gold is not started")
keySnipe.overBudget = nil
spyCount = #spy
addon:ResetCardStages(nil)
addon:HandleSlashCommand("next")
check(#spy == spyCount + 1, "/kcraft next takes the same step")
_G.KwikCraft_NextStep()
check(#spy == spyCount + 2, "the binding handler takes the same step")
for i = 1, #restores do restores[i]() end
addon.activeTasks = savedActive
addon:ResetCardStages(nil)
addon:SetActiveBucket("ALL")
end

---------------------------------------------------------------------------
-- Dashboard buckets, card selection, reference cache, craft readiness, status line
---------------------------------------------------------------------------
do
local T = addon.TASK_TYPES
local function bucketOf(fields)
    local task = { taskType = T.PROFIT_CRAFT }
    for key, value in pairs(fields) do task[key] = value end
    return addon:GetTaskBucket(task), task
end
check(bucketOf({ isHolding = true }) == "SELL", "held stock is a sale")
check(bucketOf({ holdQty = 2 }) == "SELL", "stock bought for a card is a sale")
check(bucketOf({ outputInBags = 1 }) == "SELL", "output in the bags is a sale")
check(bucketOf({ undercutAuctionID = 9 }) == "SELL", "an undercut listing is a sale")
check(bucketOf({ taskType = T.RESALE }) == "BUY" and bucketOf({ taskType = T.CONVERSION_FLIP }) == "BUY"
    and bucketOf({ taskType = T.DISENCHANT_EV }) == "BUY", "snipes, conversions and disenchants are buys")
local craftBucket, tagged = bucketOf({})
check(craftBucket == "CRAFT" and tagged.bucket == "CRAFT", "a recipe is a craft, and the task is tagged")
check(addon:GetTaskBucket(nil) == "CRAFT", "no task falls in Craft")

local savedActive = addon.activeTasks
local function crafts(n, prefix)
    local made = {}
    for i = 1, n do
        made[i] = { taskType = T.PROFIT_CRAFT, recipeName = prefix .. i, priorityScore = 100 - i }
    end
    return made
end
local sells = { { taskType = T.PROFIT_CRAFT, recipeName = "Sell A", outputInBags = 1, priorityScore = 50 },
    { taskType = T.PROFIT_CRAFT, recipeName = "Sell B", outputInBags = 1, priorityScore = 49 } }
local craftList = crafts(6, "Pick ")
addon.activeTasks = { craftList[1], craftList[2], craftList[3], craftList[4], craftList[5], craftList[6] }
check(#addon:SelectDashboardTasks("CRAFT", 3) == 3, "a single tab shows no more cards than there are slots")
addon.activeTasks = { sells[1], sells[2], craftList[1], craftList[2], craftList[3] }
local two = addon:SelectDashboardTasks("ALL", 2)
check(#two == 2 and two[1] == sells[1] and two[2] == sells[2], "reserved slots stop at the card limit")
addon.activeTasks = { sells[1], craftList[1], craftList[2], craftList[3], craftList[4], craftList[5] }
local four = addon:SelectDashboardTasks("ALL", 4)
check(#four == 4 and four[1] == sells[1] and four[4] == craftList[3], "spare slots fill up to the limit and no further")
addon.activeTasks = savedActive

-- Reference price cache: any change to the history it was computed from is noticed
local CID = 64001
local function setHistory(prices, firstAge)
    local hist = {}
    local n, age = #prices, firstAge or 4 * DAY
    for i = 1, n do
        hist[i] = { price = prices[i], ts = serverNow - age + (i - 1) * math.floor(age / n) }
    end
    addon:GetMarketData().priceHistory[CID] = hist
    addon:GetMarketData().prices[CID] = nil
    return hist
end
local hist = setHistory({ 100, 100, 200, 200, 200 })
check(addon:GetReferencePrice(CID).price == 200, "reference is the median of the history")
check(addon.refPriceCache[CID] ~= nil, "the reference is cached")
hist[5].price = 100
check(addon:GetReferencePrice(CID).price == 100 and addon:GetReferencePrice(CID).samples == 5,
    "a changed last price is noticed")
tinsert(hist, 2, { price = 100, ts = hist[1].ts + 1 })
check(addon:GetReferencePrice(CID).samples == 6, "an added sample is noticed")
local same = setHistory({ 300, 300, 300, 300, 100 })
same[1].ts, same[#same].ts = hist[1].ts, hist[#hist].ts
tinsert(same, 2, { price = 300, ts = same[1].ts + 1 })
check(addon:GetReferencePrice(CID).price == 300, "a replaced history with the same ends is noticed")
local spanHist = setHistory({ 500, 500, 500, 500, 500 })
check(addon:GetReferencePrice(CID).usable, "five samples over four days are usable")
spanHist[1].ts = spanHist[#spanHist].ts - 3600
check(not addon:GetReferencePrice(CID).usable and addon:GetReferencePrice(CID).reason == "short history",
    "a later first sample is noticed")
spanHist[1].ts = serverNow - 4 * DAY
check(addon:GetReferencePrice(CID).usable, "restored span is usable again")
spanHist[#spanHist].ts = spanHist[1].ts + 3600
check(not addon:GetReferencePrice(CID).usable, "an earlier last sample is noticed")
spanHist[#spanHist].ts = serverNow - 3600
local cfg = addon.CONFIG
cfg.SNIPE_MIN_SAMPLES = 6
check(addon:GetReferencePrice(CID).reason == "few samples", "a stricter sample minimum is noticed")
cfg.SNIPE_MIN_SAMPLES = 5
cfg.SNIPE_MIN_SPAN_SECONDS = 5 * DAY
check(addon:GetReferencePrice(CID).reason == "short history", "a longer span minimum is noticed")
cfg.SNIPE_MIN_SPAN_SECONDS = 172800
setHistory({ 400, 500, 600, 500, 700 })
check(addon:GetReferencePrice(CID).usable, "a 0.35 spread limit lets this history through")
cfg.SNIPE_MAX_SPREAD = 0.01
check(addon:GetReferencePrice(CID).reason == "erratic price", "a tighter spread limit is noticed")
cfg.SNIPE_MAX_SPREAD = 0.35
addon:GetMarketData().priceHistory[CID] = { { price = 700, ts = serverNow - 60 } }
addon:GetMarketData().prices[CID] = { minPrice = 700, totalQuantity = 1, timestamp = serverNow }
check(addon:GetReferencePrice(CID) == nil, "the current visit alone is no reference")
-- Recording a sample drops the cached reference; clear and reset drop them all
setHistory({ 500, 500, 500, 500, 500 })
addon:GetReferencePrice(CID)
addon:RecordPriceSample(CID, 400, serverNow)
check(addon.refPriceCache[CID] == nil, "a new sample drops the cached reference")
addon:GetReferencePrice(CID)
addon:RecordPriceSample(CID, 300, serverNow + 60)
check(addon.refPriceCache[CID] == nil, "a lower price in the same visit drops the cached reference")
addon:GetReferencePrice(CID)
local cacheTable = addon.refPriceCache
local savedPrices, savedHistory = addon:GetMarketData().prices, addon:GetMarketData().priceHistory
local pricesCopy, historyCopy = {}, {}
for k, v in pairs(savedPrices) do pricesCopy[k] = v end
for k, v in pairs(savedHistory) do historyCopy[k] = v end
addon:HandleSlashCommand("clear")
check(next(cacheTable) == nil, "/kcraft clear empties the reference cache")
for k, v in pairs(pricesCopy) do addon:GetMarketData().prices[k] = v end
for k, v in pairs(historyCopy) do addon:GetMarketData().priceHistory[k] = v end
addon:GetMarketData().priceHistory[CID] = nil
addon:GetMarketData().prices[CID] = nil

-- Craft readiness on index-based clients
local tsNames, tsTypes = { "Header Row", "Bolt of Test" }, { "header", "optimal" }
_G.GetNumTradeSkills = function() return #tsNames end
_G.DoTradeSkill = function() end
_G.GetTradeSkillInfo = function(i) return tsNames[i], tsTypes[i] end
_G.GetTradeSkillLine = function() return "Tailoring" end
local idx = { taskType = T.PROFIT_CRAFT, profName = "Tailoring", recipeName = "Bolt of Test" }
check(addon:CanCraftTaskNow(idx), "a recipe in the open profession can be crafted")
_G.GetTradeSkillLine = function() return "Alchemy" end
check(not addon:CanCraftTaskNow(idx), "another profession's window cannot craft it")
_G.GetTradeSkillLine = function() return "Tailoring" end
check(not addon:CanCraftTaskNow({ taskType = T.PROFIT_CRAFT, profName = "Tailoring", recipeName = "Header Row" }),
    "a header row is not a recipe")
check(addon:CanCraftTaskNow({ taskType = T.PROFIT_CRAFT, profName = "Tailoring", recipeName = "Missing",
    skillIndex = 2 }), "a recipe found by its saved index can be crafted")
check(not addon:CanCraftTaskNow({ taskType = T.RESALE, profName = "Tailoring", recipeName = "Bolt of Test" }),
    "resale stock is never crafted")
check(not addon:CanCraftTaskNow({ taskType = T.CONVERSION_FLIP, readyToCraft = true, mailQty = 2 }),
    "a conversion whose input is still in the mail cannot run")
check(addon:CanCraftTaskNow({ taskType = T.CONVERSION_FLIP, readyToCraft = true }), "a ready conversion can run")
_G.GetNumTradeSkills, _G.DoTradeSkill, _G.GetTradeSkillInfo, _G.GetTradeSkillLine = nil, nil, nil, nil

-- Status line parts
local savedFresh, savedHold = addon.GetPriceFreshnessSummary, addon.GetResaleHoldings
addon.GetPriceFreshnessSummary = function() return 12, 3, 600 end
addon.GetResaleHoldings = function() return { [1] = { qty = 4 }, [2] = { qty = 1 }, [3] = { qty = 0 } } end
local line = addon:GetHeaderSummaryText()
check(string.find(line, "Prices: 12 (", 1, true) and string.find(line, "Held: 5x (2)", 1, true),
    "status line counts usable prices and held stock, skipping empty holdings")
addon.GetPriceFreshnessSummary = function() return 0, 3, 0 end
addon.GetResaleHoldings = function() return {} end
line = addon:GetHeaderSummaryText()
check(string.find(line, "Prices: 0 fresh (3 stale)", 1, true) and string.find(line, "Held: 0", 1, true),
    "status line says when every price is too old and nothing is held")
addon.GetPriceFreshnessSummary = function() return 0, 0, 0 end
check(string.find(addon:GetHeaderSummaryText(), "Prices: 0  |", 1, true), "status line with no prices at all")
addon.GetPriceFreshnessSummary, addon.GetResaleHoldings = savedFresh, savedHold

-- Card icons: item icon, then the item API, then item info, then a question mark
local iconTask = { outputItemID = 64100 }
_G.GetItemIcon = function() return "icon-a" end
check(addon:GetTaskIconTexture(iconTask) == "icon-a", "the item's icon is used")
_G.GetItemIcon = function() return nil end
_G.C_Item = { GetItemIconByID = function() return "icon-b" end }
check(addon:GetTaskIconTexture(iconTask) == "icon-b", "the item API's icon is used next")
_G.C_Item = nil
local iconItemInfo = _G.GetItemInfo
_G.GetItemInfo = function() return "Name", nil, nil, nil, nil, nil, nil, nil, nil, "icon-c" end
check(addon:GetTaskIconTexture(iconTask) == "icon-c", "item info's icon is used last")
_G.GetItemInfo = function() return nil end
check(string.find(addon:GetTaskIconTexture(iconTask), "QuestionMark", 1, true), "no icon falls back to a question mark")
_G.GetItemInfo = iconItemInfo
_G.GetItemIcon = nil

-- /kcraft reset empties the cache too; snapshot and restore the database around it
local function deepCopy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = deepCopy(v) end
    return out
end
local dbCopy, tasksCopy = deepCopy(KwikCraftDB), {}
for i = 1, #addon.activeTasks do tasksCopy[i] = addon.activeTasks[i] end
setHistory({ 500, 500, 500, 500, 500 })
addon:GetReferencePrice(CID)
addon:CompactPriceHistory()
check(next(addon.refPriceCache) == nil, "compacting history empties the reference cache")
setHistory({ 500, 500, 500, 500, 500 })
addon:GetReferencePrice(CID)
local resetCache = addon.refPriceCache
local savedCompact = addon.CompactPriceHistory
addon.CompactPriceHistory = function() end
addon:HandleSlashCommand("reset")
addon.CompactPriceHistory = savedCompact
check(next(resetCache) == nil, "/kcraft reset empties the reference cache")
wipe(KwikCraftDB)
for k, v in pairs(dbCopy) do KwikCraftDB[k] = v end
addon:GetMarketData().priceHistory[CID] = nil
for i = 1, #tasksCopy do addon.activeTasks[i] = tasksCopy[i] end
end

---------------------------------------------------------------------------
-- Batches sized to the purse, own listings, intermediates, mailbox and vendor steps
---------------------------------------------------------------------------
do
local bags = {}
local savedBags = addon.GetBagItemCount
addon.GetBagItemCount = function(_, itemID) return bags[itemID] or 0 end
local savedCur = KwikCraftDB.chars[ME].cooldowns
KwikCraftDB.chars[ME].cooldowns = {}
KwikCraftDB.chars[ME].professions.TestCraft = { curRank = 300, maxRank = 300, recipes = {
    [65001] = { name = "Fit Robe", skillType = "trivial", avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 65002, name = "Fit Cloth", count = 1 } } },
    [65010] = { name = "Fit Bolt", skillType = "trivial", avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 65011, name = "Fit Raw", count = 3 } } },
    [65012] = { name = "Fit Gown", skillType = "trivial", avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 65010, name = "Fit Bolt", count = 2 },
            { itemID = 65011, name = "Fit Raw", count = 1 } } },
    [65013] = { name = "Fit Cloak", skillType = "trivial", avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 65010, name = "Fit Bolt", count = 1 } } },
} }
local savedOre, savedBar = addon:GetMarketData().prices[2770], addon:GetMarketData().prices[2840]
price(2770, 10); price(2840, 1000)
price(65001, 40000); price(65002, 12000)
price(65010, 5000); price(65011, 1000); price(65012, 50000); price(65013, 30000)
addon.pendingCommodityPurchase, addon.pendingItemPurchase, addon.pendingPost = nil, nil, nil
addon:SetState(addon.STATES.TASKS_READY)

do -- A recipe batch shrinks to the crafts the gold covers, and grows back
    money = 70000 -- 4g above the 3g reserve, each craft 1g20s
    addon:EvaluateTasks()
    local robe = findTask("Fit Robe")
    check(robe and robe.fullBatchCrafts == 5 and robe.batchCrafts == 3 and not addon:IsTaskOutOfReach(robe),
        "a recipe the gold cannot fully cover is cut to the crafts it can")
    check(batchTip(robe):find("Why x3? Gold limit", 1, true), "explains x3? gold limit")
    check(robe and robe.shoppingList[1].requiredQty == 3 and robe.needQty == 3
        and robe.batchNetProfit == robe.netProfit * 3, "the cut batch buys and earns for three crafts")
    money = 1000000
    fire("PLAYER_MONEY")
    check(robe.batchCrafts == 5 and robe.shoppingList[1].requiredQty == 5, "more gold restores the full batch")
    check(batchTip(robe):find("Why x5? Standard batch", 1, true), "explains x5? standard batch")
    money = 35000
    fire("PLAYER_MONEY")
    check(robe.batchCrafts == 1 and robe.outOfReach and addon:IsTaskOutOfReach(robe),
        "not even one craft affordable: one craft, out of reach")
    check(batchTip(robe):find("Not affordable", 1, true), "minimum of one is not a claim the player can afford it")
    money = 1000000
    robe.verifiedCheapQty = 2
    addon:UpdateTaskReach(robe)
    check(robe.batchCrafts == 2, "the batch is cut to the stock verified under the buy limit")
    check(batchTip(robe):find("Why x2? Buy limit", 1, true), "explains x2? buy limit")
    check(batchTip(robe):find("2 crafts / 2 items (target: x5)", 1, true), "compare the fitted plan with its target")
    do
        local mock = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, batchCrafts = 3, fullBatchCrafts = 5,
            verifiedCheapQty = 1, shoppingList = { { count = 1, needQty = 3, receipt = { qty = 3 } } } }
        addon:UpdateTaskReach(mock)
        check(mock.batchLimit == "paid", "already committed materials override a smaller stock cap")
    end
    robe.verifiedCheapQty = nil
    bags[65001] = 2
    addon:SyncTaskShoppingStep(robe)
    check(not robe.batchFloor and robe.batchCrafts == 3 and robe.needQty == 3 and not robe.restockHeld,
        "finished gear in bags shrinks the batch and what it buys")
    check(batchTip(robe):find("Why x3? In bags", 1, true), "explains x3? in bags")
    bags[65001] = 5
    addon:SyncTaskShoppingStep(robe)
    check(robe.restockHeld and not robe.canBuyMaterial and not robe.readyToCraft,
        "a full batch in bags stops the restock")
    robe.limitedUse = true
    addon:SyncTaskShoppingStep(robe)
    check(robe.batchCrafts == 5 and not robe.restockHeld, "a cooldown craft ignores finished stock")
    robe.limitedUse, robe.taskType = nil, addon.TASK_TYPES.SKILL_UP
    addon:SyncTaskShoppingStep(robe)
    check(robe.batchCrafts == 5 and not robe.restockHeld, "a skill-up ignores finished stock")
    robe.taskType, bags[65001] = addon.TASK_TYPES.PROFIT_CRAFT, nil
    addon:SyncTaskShoppingStep(robe)
    check(robe.batchCrafts == 5 and not robe.restockHeld and robe.canBuyMaterial,
        "selling the stock brings the batch back")
    KwikCraftDB.pendingOwnedMail[addon:GetCharKey()][65002] = { qty = 4 }
    money = 30000
    addon:SyncTaskShoppingStep(robe)
    check(robe.batchCrafts == 4, "a batch is never cut below the reagents already bought for it")
    KwikCraftDB.pendingOwnedMail[addon:GetCharKey()][65002] = nil
    bags[65002] = 2
    money = 70000
    addon:SyncTaskShoppingStep(robe)
    check(robe.batchCrafts == 5, "reagents in the bags are not priced into the batch")
    bags[65002] = nil
    money = 1000000
end

do -- A reagent the crafter can make for less is made first
    addon:EvaluateTasks()
    local gown = findTask("Fit Gown")
    check(gown and gown.preCrafts and gown.preCrafts[1].itemID == 65010 and gown.preCrafts[1].perCraft == 2
        and gown.preCrafts[1].recipeName == "Fit Bolt", "a cheaper made intermediate goes on the craft list")
    check(gown and #gown.shoppingList == 1 and gown.shoppingList[1].itemID == 65011
        and gown.shoppingList[1].count == 7 and gown.totalReagentCost == 7000 and not gown.shoppingList[1].viaItemID,
        "its materials join the shopping list, merged with the same material used directly")
    check(gown and gown.shoppingList[1].requiredQty == 35, "the merged step is bought for the whole batch")
    local cloak = findTask("Fit Cloak")
    check(cloak and cloak.shoppingList[1].viaItemID == 65010 and cloak.shoppingList[1].viaRatio == 3,
        "a material bought only for an intermediate remembers it")
    bags[65010] = 2
    addon:SyncTaskShoppingStep(cloak)
    check(cloak.shoppingList[1].haveQty == 6, "intermediates already made count as their materials")
    bags[65010] = nil
    local pre = addon:GetPendingPreCraft(gown)
    check(pre and pre.recipeName == "Fit Bolt" and pre.batchCrafts == 10 and pre.profName == "TestCraft",
        "the intermediate's craft is sized to the batch")
    bags[65010] = 9
    check(addon:GetPendingPreCraft(gown).batchCrafts == 1, "intermediates in the bags are not made again")
    bags[65010] = 10
    check(addon:GetPendingPreCraft(gown) == nil, "with every intermediate made the recipe itself is next")
    bags[65010] = nil
    local tsNames, made = { "Fit Bolt", "Fit Gown" }, {}
    _G.GetNumTradeSkills = function() return #tsNames end
    _G.GetTradeSkillInfo = function(i) return tsNames[i], "optimal" end
    _G.DoTradeSkill = function(i, n) tinsert(made, { i, n }) end
    check(addon:ExecuteTaskCraft(gown) and made[1] and made[1][1] == 1 and made[1][2] == 10,
        "crafting the card makes the intermediates first")
    bags[65010] = 10
    check(addon:ExecuteTaskCraft(gown) and made[2] and made[2][1] == 2 and made[2][2] == 5,
        "then the recipe itself")
    bags[65010] = nil
    _G.GetNumTradeSkills, _G.GetTradeSkillInfo, _G.DoTradeSkill = nil, nil, nil
    addon:ShowTaskCardTooltip({ task = gown })
    check(string.find(table.concat(tooltipLines, " | "), "Make 10x Fit Bolt first (TestCraft)", 1, true),
        "the tooltip names the intermediate to make")
    price(65010, 2000)
    addon:EvaluateTasks()
    gown = findTask("Fit Gown")
    check(gown and not gown.preCrafts and gown.shoppingList[1].itemID == 65010,
        "an intermediate cheaper to buy is bought")
    addon:GetMarketData().prices[65010] = nil
    addon:EvaluateTasks()
    check(findTask("Fit Gown") and findTask("Fit Gown").preCrafts, "an unpriced intermediate is made")
    KwikCraftDB.chars[ME].cooldowns[65010] = serverNow + 600
    addon:EvaluateTasks()
    check(not findTask("Fit Gown"), "an intermediate on cooldown is not made")
    KwikCraftDB.chars[ME].cooldowns[65010] = nil
    price(65010, 5000)
    KwikCraftDB.chars[ME].professions.TestCraft.recipes[65010].yieldVerified = nil
    addon:EvaluateTasks()
    gown = findTask("Fit Gown")
    check(gown and not gown.preCrafts, "unverified intermediate yield is never used to set an economic limit")
    KwikCraftDB.chars[ME].professions.TestCraft.recipes[65010].yieldVerified = true
    -- Of two recipes for the intermediate the cheaper per unit made is used, whichever comes first
    local profs = KwikCraftDB.chars[ME].professions
    profs.TestCraft2 = { curRank = 300, maxRank = 300, recipes = { [65010] = { name = "Fit Bolt Pair",
        skillType = "trivial", avgMade = 2, yieldVerified = true,
        reagents = { { itemID = 65011, name = "Fit Raw", count = 5 } } } } }
    addon:EvaluateTasks()
    gown = findTask("Fit Gown")
    check(gown and gown.preCrafts[1].profName == "TestCraft2" and gown.preCrafts[1].avgMade == 2
        and math.abs(gown.shoppingList[1].count - 6) < 1e-9, "a recipe making two counts half the material each")
    profs.TestCraft2.recipes[65010] = { name = "Fit Bolt Dear", skillType = "trivial",
        avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 65011, name = "Fit Raw", count = 4 } } }
    addon:EvaluateTasks()
    gown = findTask("Fit Gown")
    check(gown and gown.preCrafts[1].profName == "TestCraft" and gown.shoppingList[1].count == 7,
        "the dearer recipe for the intermediate is passed over")
    profs.TestCraft2 = nil
    -- An intermediate made from the item being crafted is never used for it
    profs.TestCraft.recipes[65030] = { name = "Fit Loop", skillType = "trivial", avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 65031, name = "Fit Loop Part", count = 1 } } }
    profs.TestCraft.recipes[65031] = { name = "Fit Loop Part", skillType = "trivial", avgMade = 10,
        reagents = { { itemID = 65030, name = "Fit Loop", count = 1 } } }
    price(65030, 40000); price(65031, 10000)
    addon:EvaluateTasks()
    check(findTask("Fit Loop") and not findTask("Fit Loop").preCrafts,
        "a recipe never makes its own reagent from itself")
    profs.TestCraft.recipes[65030], profs.TestCraft.recipes[65031] = nil, nil
    addon:GetMarketData().prices[65030], addon:GetMarketData().prices[65031] = nil, nil
end

do -- Own listings: summed per item, and those still selling cap the batch
    local owned = {}
    local queries = 0
    C_AuctionHouse.GetOwnedAuctions = function() return owned end
    C_AuctionHouse.QueryOwnedAuctions = function() queries = queries + 1 end
    local function listing(id, auctionID, qty, unit)
        return { auctionID = auctionID, itemKey = { itemID = id }, quantity = qty,
            buyoutAmount = unit, status = 0 }
    end
    owned = { listing(65001, 1, 2, 39000), listing(65001, 2, 2, 38000), listing(65001, 3, 1, 45000),
        listing(65001, 4, 1, 46000), { auctionID = 5, itemKey = { itemID = 65001 }, quantity = 9, status = 1 } }
    local tracked = addon:GetMarketData().trackedPosts
    for _, row in ipairs(owned) do tracked[row.auctionID] = { itemID = row.itemKey.itemID, time = serverNow } end
    owned[#owned + 1] = listing(65001, 6, 20, 100) -- owned, but the venue of this row is unknown
    addon:EvaluateTasks()
    local evals = 0
    local savedEval = addon.EvaluateTasks
    addon.EvaluateTasks = function(self2) evals = evals + 1; return savedEval(self2) end
    addon:OnOwnedAuctionsUpdated()
    local entry = addon:GetMarketData().ownedAuctions[65001]
    check(entry and entry.quantity == 6 and entry.liveQty == 4 and entry.undercutQty == 2 and entry.listings == 4,
        "every active listing of an item is summed, sold ones left out")
    check(entry and entry.observedAt == nil, "owned auction observation does not alter the saved record schema")
    check(addon.receiptOwnedObserved[65001] == serverNow, "tracked stock records when this visit saw the listing")
    check(entry and entry.isUndercut and entry.auctionID == 4 and entry.unitPrice == 46000,
        "the dearest undercut listing is the one to cancel")
    local robe = findTask("Fit Robe")
    check(evals == 1 and robe and robe.fullBatchCrafts == 1 and robe.listedQty == 4 and robe.undercutAuctionID == 4,
        "units still selling are taken off the batch, and the cards are re-priced")
    check(batchTip(robe):find("Why x1? Already listed", 1, true), "explains x1? already listed")
    addon:OnOwnedAuctionsUpdated()
    check(evals == 1, "the same listings again do not re-price")
    owned = { listing(65001, 2, 3, 38000), listing(65001, 1, 2, 39000) }
    addon:OnOwnedAuctionsUpdated()
    check(evals == 2 and not findTask("Fit Robe") and addon:GetMarketData().ownedAuctions[65001].auctionID == 2,
        "a batch covered by listings still selling waits for them")
    KwikCraftDB.chars[ME].professions.TestCraft.recipes[65001].skillType = "optimal"
    KwikCraftDB.chars[ME].professions.TestCraft.curRank = 100
    addon:EvaluateTasks()
    check(findTask("Fit Robe") and findTask("Fit Robe").fullBatchCrafts == 3, "a skill-up is not capped by listings")
    KwikCraftDB.chars[ME].professions.TestCraft.recipes[65001].skillType = "trivial"
    KwikCraftDB.chars[ME].professions.TestCraft.curRank = 300
    check(findTask("Smelt Copper Bar (20x)") ~= nil, "a conversion is offered with nothing listed")
    owned = { listing(2840, 9, 20, 1000) }
    tracked[9] = { itemID = 2840, time = serverNow }
    addon:OnOwnedAuctionsUpdated()
    check(findTask("Smelt Copper Bar (20x)") == nil, "a conversion waits while a batch's worth is listed")
    owned = { listing(2840, 9, 19, 1000) }
    addon:OnOwnedAuctionsUpdated()
    check(findTask("Smelt Copper Bar (20x)") ~= nil, "less than a batch listed does not hold a conversion")
    addon:SetState(addon.STATES.SCANNING_BATCH)
    owned = {}
    local evalsBefore = evals
    addon:OnOwnedAuctionsUpdated()
    check(evals == evalsBefore, "listings arriving mid-scan wait for the scan's own evaluation")
    addon.EvaluateTasks = savedEval
    addon:SetState(addon.STATES.TASKS_READY)
    C_AuctionHouse.SearchForItemKeys = function() end
    wipe(addon.scanQueue)
    addon:TriggerNextBatchScan()
    check(queries == 1, "starting a scan refreshes the character's listings")
    addon:SetState(addon.STATES.TASKS_READY)
    if #addon.scanQueue > 0 then
        addon:TriggerNextBatchScan()
        check(queries == 1, "later batches of the same scan do not ask again")
    end
    wipe(addon.scanQueue)
    addon.lastBatchItemIDs = nil
    addon:SetState(addon.STATES.TASKS_READY)
    do -- A repeated server row cannot be counted twice as observed stock.
        addon:SetState(addon.STATES.SCANNING_BATCH)
        owned = { listing(65001, 1, 3, 39000), listing(65001, 1, 3, 39000) }
        addon:OnOwnedAuctionsUpdated()
        local task, receipt = { outputItemID = 65001 }, { market = "faction",
            truncated = false, unassigned = 0, sold = 6, listings = 3, saleReadDays = 3, peakReadUnits = 2 }
        local _, observed = addon:GetCraftStock(task, receipt)
        check(not observed, "duplicate auction IDs suppress the observational stock total")
        owned = { { auctionID = 1, itemKey = { itemID = 65001 }, buyoutAmount = 39000, status = 0 },
            listing(65001, 2, 5, 38000) }
        addon:OnOwnedAuctionsUpdated()
        _, observed = addon:GetCraftStock(task, receipt)
        check(not observed, "one missing owned quantity suppresses the entire observed item total")
        owned = { listing(65001, 1, 3, 39000), listing(65001, 2, 3, 38000) }
        addon:OnOwnedAuctionsUpdated()
        _, observed = addon:GetCraftStock(task, receipt)
        check(observed == 6, "a later complete observation restores the actual tracked total")
        addon:OnOwnedAuctionsUpdated()
        _, observed = addon:GetCraftStock(task, receipt)
        check(observed == 6, "repeated complete observations replace rather than accumulate stock")
        addon:SetState(addon.STATES.TASKS_READY)
    end
    C_AuctionHouse.GetOwnedAuctions, C_AuctionHouse.QueryOwnedAuctions = nil, nil
    C_AuctionHouse.SearchForItemKeys = nil
    wipe(addon:GetMarketData().ownedAuctions)
    addon.ownedLiveSignature = nil
end

do -- At a mailbox the key collects the next auction mail
    local saved = { _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.GetInboxInvoiceInfo, _G.GetInboxItem }
    local mail = {
        { subject = "Hi there", money = 500 },
        { subject = "Auction won: Fit Cloth", cod = 100, attach = { [1] = 65002 } },
        { subject = "Auction won: Fit Cloth", attach = { [3] = 65002 } },
        { subject = "Auction successful: Fit Robe", money = 38000 },
        { subject = "Auction successful: Fit Robe", money = 0 },
    }
    local took = {}
    _G.GetInboxNumItems = function() return #mail end
    _G.GetInboxHeaderInfo = function(i)
        local m = mail[i]
        local count = 0
        for _ in pairs(m.attach or {}) do count = count + 1 end
        return nil, nil, "Auction House", m.subject, m.money or 0, m.cod or 0, 29, count > 0 and count or nil
    end
    _G.GetInboxInvoiceInfo = function() return nil end
    _G.GetInboxItem = function(i, slot)
        local id = mail[i].attach and mail[i].attach[slot]
        if id then return "Fit Cloth", id, nil, 1 end
    end
    _G.TakeInboxMoney = function(i) tinsert(took, { "money", i }) end
    _G.TakeInboxItem = function(i, slot) tinsert(took, { "item", i, slot }) end
    local reads = 0
    local savedRead = addon.ReadAuctionMail
    addon.ReadAuctionMail = function(self2) reads = reads + 1; return savedRead(self2) end
    _G.MailFrame = NewMock("MailFrame")
    _G.MailFrame:Show()
    _G.MerchantFrame = NewMock("MerchantFrame")
    local panelWasShown = addon.directorFrame and addon.directorFrame:IsShown()
    if addon.directorFrame then addon.directorFrame:Hide() end
    fire("MAIL_SHOW")
    local strip = addon.stepStrip
    local anchoredTo
    if strip then
        strip.SetPoint = function(_, _, host) anchoredTo = host end
    end
    check(strip and strip:IsShown() and strip.button.text == "Collect" and strip.button.enabled
        and strip.text.text == "Collect 2 auction mails: " .. addon:FormatGold(38000) .. ", 1 item",
        "a strip beside the mailbox counts the auction mail to collect")
    check(not (addon.directorFrame and addon.directorFrame:IsShown()), "the full panel stays at the auction house")
    if panelWasShown then addon.directorFrame:Show() end
    addon:DoNextStep()
    check(took[1] and took[1][1] == "item" and took[1][2] == 3 and took[1][3] == 3 and reads == 1,
        "the key takes the next auction mail's item, skipping letters and cash on delivery, after recording it")
    table.remove(mail, 3)
    fire("MAIL_INBOX_UPDATE")
    check(strip:IsShown() and anchoredTo == _G.MailFrame
        and strip.text.text == "Collect 1 auction mail: " .. addon:FormatGold(38000),
        "the strip counts down as mail is taken, beside the mailbox")
    addon:DoNextStep()
    check(took[2] and took[2][1] == "money" and took[2][2] == 3, "then the next sale's gold")
    table.remove(mail, 3)
    fire("MAIL_INBOX_UPDATE")
    check(not strip:IsShown(), "the strip goes once nothing is left to collect, empty auction mail aside")
    tinsert(mail, { subject = "Auction won: Fit Cloth", attach = { [2] = 65002 } })
    fire("MAIL_INBOX_UPDATE")
    check(strip.text.text == "Collect 1 auction mail: 1 item", "mail holding only an item shows no gold")
    table.remove(mail)
    fire("MAIL_INBOX_UPDATE")
    wipe(chatLog)
    check(addon:DoNextStep() == false and #took == 2 and chatContains("No auction mail left"),
        "nothing left to collect is said, and nothing is taken")
    _G.GetInboxInvoiceInfo = function(i) if i == 1 then return "buyer", "Fit Cloth" end end
    addon:DoNextStep()
    check(took[3] and took[3][1] == "money" and took[3][2] == 1, "an auction invoice marks auction mail too")
    fire("MAIL_CLOSED")
    wipe(chatLog)
    addon:DoNextStep()
    check(#took == 3 and addon.mailOpen == nil and not strip:IsShown(),
        "with the mailbox closed the key does not take mail, and the strip is gone")
    _G.MailFrame, _G.MerchantFrame = nil, nil
    addon.ReadAuctionMail = savedRead
    _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.GetInboxInvoiceInfo, _G.GetInboxItem =
        saved[1], saved[2], saved[3], saved[4]
    _G.TakeInboxMoney, _G.TakeInboxItem = nil, nil
end

do -- At a vendor the key sells held vendor-flip stock
    local slots = { { 65019, 1 }, { 65020, 3 }, { 65020, 2 }, { 65020, 10 } }
    local used = {}
    _G.C_Container = {
        GetContainerNumSlots = function(bag) return bag == 0 and #slots or 0 end,
        GetContainerItemID = function(_, slot) return slots[slot] and slots[slot][1] end,
        GetContainerItemInfo = function(_, slot) return slots[slot] and { stackCount = slots[slot][2] } end,
        UseContainerItem = function(bag, slot) tinsert(used, { bag, slot }) end,
    }
    KwikCraftDB.resale[ME] = {}
    addon:AddResaleHolding(65020, 5, 500, nil, "Flip Junk", true)
    addon:AddResaleHolding(65019, 1, 100, 9000, "Relist Thing", false)
    _G.MerchantFrame = NewMock("MerchantFrame")
    _G.MerchantFrame:Show()
    fire("MERCHANT_SHOW")
    local strip = addon.stepStrip
    local junkValue = addon:FormatGold((addon:GetVendorSellPrice(65020) or 0) * 5)
    check(strip:IsShown() and strip.text.text == "Sell 5x [Flip Junk] for about " .. junkValue
        and strip.button.text == "Sell" and strip.button.enabled, "a strip beside the vendor names the stock to sell")
    wipe(chatLog)
    check(addon:DoNextStep() == true and #used == 2 and used[1][2] == 2 and used[2][2] == 3
        and addon:GetResaleHoldings()[65020] == nil and chatContains("Sold 5x [Flip Junk]"),
        "the key sells the held vendor stock and clears the holding")
    check(addon:GetResaleHoldings()[65019] ~= nil, "stock held to relist is never sold to a vendor")
    check(not strip:IsShown(), "the strip goes once the held stock is sold")
    addon:AddResaleHolding(65020, 4, 400, nil, "Flip Junk", true)
    addon:AddResaleHolding(65024, 1, 100, nil, "Flip Lump", true)
    slots = { { 65020, 6 }, { 65024, 5 } }
    wipe(chatLog)
    check(addon:DoNextStep() == false and #used == 2 and chatContains("stacked with units you had already"),
        "a stack larger than the held stock is left alone")
    fire("BAG_UPDATE")
    check(strip:IsShown() and not strip.button.enabled
        and strip.text.text == "[Flip Junk] shares a stack with your own; sell the bought ones by hand",
        "the strip says a merged stack is sold by hand, with its button off")
    _G.C_Container = nil
    slots = { { 65020, 4 }, { 65023, 1 } }
    KwikCraftDB.resale[ME][65024] = nil
    addon:AddResaleHolding(65023, 2, 50, nil, "Flip Odd", true) -- one unit still in the mail
    fire("BAG_UPDATE")
    _G.GetContainerNumSlots = function(bag) return bag == 0 and #slots or 0 end
    _G.GetContainerItemID = function(_, slot) return slots[slot] and slots[slot][1] end
    _G.GetContainerItemInfo = function(_, slot) return "tex", slots[slot] and slots[slot][2] end
    _G.UseContainerItem = function(bag, slot) tinsert(used, { bag, slot }) end
    fire("BAG_UPDATE")
    check(strip:IsShown() and string.find(strip.text.text, "Sell 5 held units of 2 items", 1, true)
        and string.find(strip.text.text, "[Flip Junk] first", 1, true), "several items to sell are summed")
    check(addon:DoNextStep() == true and #used == 3 and addon:GetResaleHoldings()[65020] == nil,
        "older clients' bag functions sell it too, one item a press")
    check(strip:IsShown() and string.find(strip.text.text, "Sell 1x [Flip Odd]", 1, true),
        "the strip moves on to the next item")
    addon:DoNextStep()
    check(addon:GetResaleHoldings()[65023] and addon:GetResaleHoldings()[65023].qty == 1,
        "only the units sold leave the holding; those still in the mail stay held")
    fire("MAIL_SHOW")
    check(string.find(strip.text.text, "Flip Odd", 1, true), "at a vendor the strip is about the vendor")
    fire("MAIL_CLOSED")
    fire("MERCHANT_CLOSED")
    check(addon.merchantOpen == nil and not strip:IsShown(), "closing the vendor ends the selling step")
    _G.MerchantFrame = nil
    _G.GetContainerNumSlots, _G.GetContainerItemID, _G.GetContainerItemInfo, _G.UseContainerItem = nil, nil, nil, nil
    KwikCraftDB.resale[ME] = {}
end

do -- Syndicator: stock held elsewhere is shown, and alts' live listings cap the batch
    local now = serverNow
    local function listing(id, qty, expires) return { itemID = id, itemCount = qty, expirationTime = expires } end
    local chars = {
        ["Mira-Forever"] = { details = { faction = "Horde", show = { inventory = true } },
            auctions = { listing(65001, 9, now + 3600) } },
        ["Tilda-Forever"] = { details = { faction = "Horde", show = { inventory = true } }, auctions = {} },
        ["Hidden-Forever"] = { details = { faction = "Horde", show = { inventory = false } },
            auctions = { listing(65001, 7, now + 3600) } },
        ["Ally-Forever"] = { details = { faction = "Alliance", show = { inventory = true } },
            auctions = { listing(65001, 7, now + 3600) } },
        ["Far-Elsewhere"] = { details = { faction = "Horde", show = { inventory = true } },
            auctions = { listing(65001, 7, now + 3600) } },
    }
    local inv, ready, current, askedWith = {}, true, "Mira-Forever", nil
    _G.Syndicator = { API = {
        IsReady = function() return ready end,
        GetCurrentCharacter = function() return current end,
        GetAllCharacters = function()
            local charNames = {}
            for name in pairs(chars) do tinsert(charNames, name) end
            table.sort(charNames)
            return charNames
        end,
        GetByCharacterFullName = function(name) return chars[name] end,
        GetInventoryInfoByItemID = function(id, sameRealm, sameFaction)
            askedWith = { sameRealm, sameFaction }
            return { characters = inv[id] or {}, guilds = { { guild = "Mordor", bank = 99 } }, warband = { 0 } }
        end,
    } }
    _G.UnitFactionGroup = function() return "Horde" end
    money = 1000000
    inv[65002] = {
        { character = "Mira", realmNormalized = "Forever", bags = 3, bank = 7, mail = 2, equipped = 0 },
        { character = "Tilda", realmNormalized = "Forever", bags = 4, bank = 0, mail = 0, equipped = 1, auctions = 6 },
    }
    addon:EvaluateTasks()
    local robe = findTask("Fit Robe")
    check(robe and robe.elsewhereQty == 13 and robe.needQty == 5 and askedWith[1] == true and askedWith[2] == true,
        "materials in the bank, the mail and alts' bags are counted, this realm and faction only")
    check(robe and robe.elsewherePlaces[1].who == "you" and robe.elsewherePlaces[1].where == "bank"
        and robe.elsewherePlaces[2].who == "Tilda" and robe.elsewherePlaces[2].qty == 4,
        "the places are listed largest first")
    check(robe and addon:DescribeStockPlaces(robe.elsewherePlaces)
        == "7 in your bank, 4 in Tilda's bags, 2 in your mail", "the places read plainly")
    check(addon:DescribeStockPlaces(robe.elsewherePlaces, 2) == "7 in your bank, 4 in Tilda's bags, and more",
        "a long list is cut short")
    addon:ShowTaskCardTooltip({ task = robe })
    check(string.find(table.concat(tooltipLines, " | "),
        "[Fit Cloth] held elsewhere: 7 in your bank, 4 in Tilda's bags, 2 in your mail", 1, true),
        "the tooltip says where the material is held")
    addon:RefreshDirectorUI()
    local cardLine
    for i = 1, #addon.directorFrame.cards do
        if addon.directorFrame.cards[i].task == robe then cardLine = addon.directorFrame.cards[i].line1.text end
    end
    check(cardLine and string.find(cardLine, "13 held elsewhere", 1, true), "the card notes it too")
    current = nil
    addon:SyncTaskShoppingStep(robe)
    check(robe.elsewhereQty == 13, "without Syndicator's own name for the character, its name is used")
    current = "Mira-Forever"
    bags[65002] = 5
    addon:SyncTaskShoppingStep(robe)
    check(robe.elsewhereQty == nil, "nothing is said once the bags hold what the step needs")
    bags[65002] = nil
    ready = false
    addon:SyncTaskShoppingStep(robe)
    check(robe.elsewhereQty == nil, "Syndicator still loading is ignored")
    ready = true
    local savedInfo = Syndicator.API.GetInventoryInfoByItemID
    Syndicator.API.GetInventoryInfoByItemID = function() error("boom") end
    addon:SyncTaskShoppingStep(robe)
    check(robe.elsewhereQty == nil, "Syndicator errors are contained")
    Syndicator.API.GetInventoryInfoByItemID = savedInfo
    inv[65002] = nil

    check(addon:GetAltListedQuantity(65001) == 0, "no alt listings, nothing capped")
    chars["Tilda-Forever"].auctions = { listing(65001, 2, now + 3600), listing(65001, 5, now - 10),
        { itemID = 65001, itemCount = 4 }, listing(65099, 9, now + 3600) }
    check(addon:GetAltListedQuantity(65001) == 2,
        "only alts' live listings count: not expired, undated, hidden, other faction or realm, or this character's")
    addon:EvaluateTasks()
    robe = findTask("Fit Robe")
    check(robe and robe.fullBatchCrafts == 5 and not robe.altListedQty,
        "alt listings with no market attribution do not shrink the batch")
    addon:ShowTaskCardTooltip({ task = robe })
    check(not string.find(table.concat(tooltipLines, " | "), "by your alts", 1, true),
        "the tooltip does not attribute unscoped alt listings to this market")
    addon:GetMarketData().ownedAuctions[65001] = { liveQty = 1, quantity = 1 }
    local total, alt = addon:GetListedQuantity(65001)
    check(total == 1 and alt == 0, "only this visit's checked listing affects the batch")
    chars["Tilda-Forever"].auctions[2].expirationTime = now + 3600
    addon:EvaluateTasks()
    check(findTask("Fit Robe"), "an alt listing with no known market cannot suppress the craft")
    current = nil
    check(addon:GetAltListedQuantity(65001) == 0, "without knowing which character is logged in, alts are not counted")
    current = "Mira-Forever"
    _G.Syndicator = nil
    check(addon:GetAltListedQuantity(65001) == 0 and addon:GetStockElsewhere(65002) == 0,
        "without Syndicator nothing changes")
    _G.Syndicator = { API = { IsReady = function() return true end } }
    check(addon:GetAltListedQuantity(65001) == 0 and addon:GetStockElsewhere(65002) == 0,
        "an older Syndicator without these calls is ignored")
    _G.Syndicator, _G.UnitFactionGroup = nil, nil
    wipe(addon:GetMarketData().ownedAuctions)
    addon:EvaluateTasks()
end

KwikCraftDB.chars[ME].professions.TestCraft = nil
KwikCraftDB.chars[ME].cooldowns = savedCur
for _, id in ipairs({ 65001, 65002, 65010, 65011, 65012, 65013 }) do
    addon:GetMarketData().prices[id] = nil
    addon:GetMarketData().priceHistory[id] = nil
end
addon:GetMarketData().prices[2770], addon:GetMarketData().prices[2840] = savedOre, savedBar
addon.GetBagItemCount = savedBags
money = 1000000
addon:EvaluateTasks()
end

do -- An owned recipe is still useful without any auction prices
    local char = KwikCraftDB.chars[ME]
    local savedProf, savedCount = char.professions.OwnedFixture, addon.GetBagItemCount
    char.professions.OwnedFixture = { curRank = 1, maxRank = 75, recipes = {
        [990001] = { name = "Owned Fixture", skillType = "trivial", avgMade = 1,
            reagents = { { itemID = 990002, name = "Fixture Material", count = 2 } } },
    } }
    addon.GetBagItemCount = function(_, id) return id == 990002 and 2 or 0 end
    addon:EvaluateTasks()
    local found
    for _, task in ipairs(addon.activeTasks) do
        if task.recipeName == "Owned Fixture" then found = task end
    end
    check(found and found.readyToCraft and found.netProfit == nil,
        "fully owned recipe appears craftable without inventing profit when prices are missing")
    check(addon.taskDiagnostics and (addon.taskDiagnostics.missingPrice or 0) > 0,
        "diagnostics count recipes excluded from economic evaluation by missing prices")
    check(addon.directorFrame.whyBtn ~= nil, "dashboard exposes why-not diagnostics")
    check(addon.directorFrame.refreshBtn ~= nil, "dashboard exposes price-free recommendation refresh")
    check(type(addon.RefreshRecommendations) == "function", "recommendations can be refreshed without a scan")
    addon.pendingPost = { marker = true }
    check(not addon:RefreshRecommendations() and addon.pendingPost.marker,
        "refresh refuses to replace tasks during a pending transaction")
    addon.pendingPost = nil
    if found then
        addon.activeTasks = { found }
        addon.activeBucket = "CRAFT"
        addon:RefreshDirectorUI()
        local card = addon.directorFrame.cards[1]
        check(card.task == found and card.netText.text:find("unknown", 1, true),
            "owned card shows unknown profit instead of zero")
        check(card.line1.text:find("Ready", 1, true), "owned card says materials are ready")
        check(card.headerLeft.text:find("MATS", 1, true), "materials check shows the MATS badge")
        do
            local tip = batchTip(found)
            check(tip:find("You already have some or all of the materials for this craft.", 1, true)
                and tip:find("Profitability is not guaranteed.", 1, true), "MATS hover explains bag stock and risk")
        end
        check(card.headerLeft.text:find("Materials check") and batchTip(found):find("Why x1? Materials check", 1, true),
            "the row and tooltip distinguish an owned-material preview from low demand")
        check(card.postBtn.enabled == false, "owned card does not allow posting")
        do -- A saved cold-cache label is not an item name. No profession rescan or replan.
            local f, step = addon.directorFrame, found.shoppingList[1]
            local shown, open = f:IsShown(), f.expandedTask
            local savedInfo, savedItem, timer = GetItemInfo, C_Item, _G.C_Timer
            local oldName, oldCache = step.name, addon.itemNames[990002]
            local label, queued, requests = nil, nil, 0
            _G.GetItemInfo, _G.C_Item = nil, {
                GetItemNameByID = function(id) if id == 990002 then return label end end,
                RequestLoadItemDataByID = function(id) if id == 990002 then requests = requests + 1 end end,
            }
            _G.C_Timer = { After = function(_, fn) queued = fn end }
            step.name, addon.itemNames[990002] = "Item 990002", "Item #990002"
            f:Show(); f.expandedTask = found
            addon:RefreshDirectorUI(); addon:RefreshDirectorUI()
            check(requests == 1 and card.ingredients[1].name:GetText():find("990002"),
                "cold material keeps a usable ID and requests its name once across redraws")
            fire("ITEM_DATA_LOAD_RESULT", 990002, false)
            fire("GET_ITEM_INFO_RECEIVED", 990099, true)
            check(not queued, "failed and unrelated item data do not repaint the ledger")
            fire("ITEM_DATA_LOAD_RESULT", 990002, true)
            check(not queued, "success before a name becomes readable waits for the next cache signal")
            label = "Heavy Leather"
            fire("GET_ITEM_INFO_RECEIVED", 990002, true)
            fire("ITEM_DATA_LOAD_RESULT", 990002, true)
            if queued then queued() end
            check(card.ingredients[1].name:GetText() == label and card.task == found and f.expandedTask == found,
                "item data repaints the existing expanded material grid by ID")
            check(batchTip(found):find("Heavy Leather: 2 / 2", 1, true) and step.name == "Item 990002",
                "tooltip resolves a saved placeholder without rewriting the plan")
            step.name, addon.itemNames[990002] = oldName, oldCache
            _G.GetItemInfo, _G.C_Item, _G.C_Timer = savedInfo, savedItem, timer
            f.expandedTask = open; if not shown then f:Hide() end
            addon:RefreshDirectorUI()
        end
        found.targetItemID, found.maxUnitBuy = 990002, 1
        check(addon:InspectTaskCommodity(found) == false, "owned plan cannot inspect for buying")
        local savedAH, savedLoc, savedMode, savedPrice = C_AuctionHouse, addon.FindBagItemLocation,
            addon.ResolvePostMode, addon.GetPriceInfo
        local calls = 0
        _G.C_AuctionHouse = {
            StartCommoditiesPurchase = function() calls = calls + 1 end,
            ConfirmCommoditiesPurchase = function() calls = calls + 1 end,
            PostCommodity = function() calls = calls + 1 end,
        }
        found.verifiedAt, found.verifiedCheapQty, found.needQty = serverNow, 1, 1
        check(addon:ExecuteTaskCommodityPurchase(found) == false and calls == 0,
            "owned plan cannot purchase even with verified stock and a live API")
        local ownedBags = addon.GetBagItemCount
        addon.GetBagItemCount = function(_, id) return id == 990001 and 1 or id == 990002 and 2 or 0 end
        addon.FindBagItemLocation = function() return {} end
        addon.ResolvePostMode = function() return "COMMODITY" end
        addon.GetPriceInfo = function() return { fresh = true, price = 100 } end
        check(addon:ExecuteTaskPost(found) == false and calls == 0,
            "owned plan cannot post even with output and a fresh price")
        addon.GetBagItemCount = ownedBags
        _G.C_AuctionHouse, addon.FindBagItemLocation, addon.ResolvePostMode, addon.GetPriceInfo =
            savedAH, savedLoc, savedMode, savedPrice
        addon.pendingCommodityPurchase, addon.pendingPost = nil, nil
        local search = C_AuctionHouse and C_AuctionHouse.SendSearchQuery
        local searches = 0
        if C_AuctionHouse then C_AuctionHouse.SendSearchQuery = function() searches = searches + 1 end end
        card:GetScript("OnClick")(card)
        check(searches == 0 and card.stage ~= 2, "clicking owned card does not inspect or buy")
        if C_AuctionHouse then C_AuctionHouse.SendSearchQuery = search end
        local n, info, line, craft = GetNumTradeSkills, GetTradeSkillInfo, GetTradeSkillLine, DoTradeSkill
        local crafted
        _G.GetNumTradeSkills = function() return 1 end
        _G.GetTradeSkillInfo = function() return "Owned Fixture", "optimal" end
        _G.GetTradeSkillLine = function() return "OwnedFixture" end
        _G.DoTradeSkill = function(index, qty) crafted = { index, qty } end
        addon:RefreshDirectorUI()
        addon.directorFrame:Show()
        check(addon:DoNextStep() and crafted and crafted[1] == 1 and crafted[2] == 1,
            "next-step key crafts the ready owned recipe through the real craft handler")
        _G.GetNumTradeSkills, _G.GetTradeSkillInfo, _G.GetTradeSkillLine, _G.DoTradeSkill = n, info, line, craft
        wipe(chatLog)
        addon.directorFrame.whyBtn:GetScript("OnClick")()
        check(chatContains("First economic blocker"), "why button prints diagnostic counts")
        local state, inspect, inspectID = addon.currentState, addon.activeInspectTask, addon.activeInspectItemID
        addon.currentState, addon.activeInspectTask, addon.activeInspectItemID = addon.STATES.READY_TO_SCAN, nil, nil
        addon:ResetCardStages(nil)
        addon.directorFrame.refreshBtn:GetScript("OnClick")()
        local refreshed
        for _, task in ipairs(addon.activeTasks) do
            if task.recipeName == "Owned Fixture" then refreshed = task end
        end
        check(refreshed and refreshed ~= found and refreshed.readyToCraft,
            "refresh button rebuilds owned plans without scanning")
        addon.currentState, addon.activeInspectTask, addon.activeInspectItemID = state, inspect, inspectID
    end
    char.professions.OwnedFixture.recipes[990001].reagents[2] =
        { itemID = 990003, name = "Missing Material", count = 3 }
    price(990002, 100)
    price(990003, 200)
    addon:EvaluateTasks()
    found = nil
    for _, task in ipairs(addon.activeTasks) do
        if task.recipeName == "Owned Fixture" then found = task end
    end
    check(found and not found.readyToCraft and found.cashNeeded == 600 and found.materialValue == 800,
        "owned partial plan separates missing cash from full material value")
    if found then
        addon:GetMarketData().prices[990003] = nil
        addon.activeTasks = { found }
        addon:RefreshDirectorUI()
        local ownedCard
        for _, card in ipairs(addon.directorFrame.cards) do if card.task == found then ownedCard = card end end
        check(ownedCard and ownedCard.headerLeft:GetText():find("MATS", 1, true)
            and batchTip(found):find("some or all of the materials", 1, true), "MATS also covers partial stock")
        check(ownedCard and ownedCard.craftBtn:GetText() == "Find Mats" and ownedCard.craftBtn.enabled,
            "partial owned plan offers a manual-search action rather than automatic buying")
        wipe(chatLog)
        check(addon:DoNextStep() and chatContains("Search manually") and chatContains("no purchase was made"),
            "next-step key explains manual searching when the native AH frame is unavailable")
        price(990003, 200)
        addon:SyncTaskShoppingStep(found)
        addon:ShowTaskCardTooltip({ task = found })
        check(string.find(table.concat(tooltipLines, " | "), "scan", 1, true),
            "owned estimates identify their scan price source")
        price(990001, 9000)
        addon:SyncTaskShoppingStep(found)
        addon:RefreshDirectorUI()
        check(found.ownedPrimaryMargin == nil,
            "owned margin remains unknown when recorded output yield is not verified")
        found.yieldVerified = true
        addon:SyncTaskShoppingStep(found)
        addon:RefreshDirectorUI()
        check(found.ownedPrimaryMargin == 7750 and ownedCard.headerRight:GetText():find("Est", 1, true),
            "owned craft shows an estimated primary-output margin when all prices are fresh")
        addon:ShowTaskCardTooltip({ task = found })
        check(string.find(table.concat(tooltipLines, " | "), "Output asking price", 1, true)
            and string.find(table.concat(tooltipLines, " | "), "extra outputs", 1, true),
            "owned estimate discloses excluded extra outputs and sale uncertainty")
        addon:GetMarketData().prices[990001].timestamp = serverNow - 7200
        addon:SyncTaskShoppingStep(found)
        addon:ShowTaskCardTooltip({ task = found })
        check(string.find(table.concat(tooltipLines, " | "), "Output asking price: unknown", 1, true),
            "owned output asking price becomes unknown when the scan is stale")
        addon:GetMarketData().prices[990001] = nil
        addon:GetMarketData().prices[990003].timestamp = serverNow - 100000
        addon:SyncTaskShoppingStep(found)
        check(found.cashNeeded == nil and found.materialValue == nil,
            "stale missing material prices remain unknown, not zero")
        price(990003, 200)
        addon.GetBagItemCount = function(_, id) return id == 990002 and 2 or id == 990003 and 3 or 0 end
        addon:SyncTaskShoppingStep(found)
        check(found.readyToCraft and found.cashNeeded == 0,
            "cash needed and readiness follow current bag counts")
        addon.GetBagItemCount = function(_, id) return id == 990002 and 2 or 0 end
        local n, info, line, craft = GetNumTradeSkills, GetTradeSkillInfo, GetTradeSkillLine, DoTradeSkill
        local calls = 0
        _G.GetNumTradeSkills = function() return 1 end
        _G.GetTradeSkillInfo = function() return "Owned Fixture", "optimal" end
        _G.GetTradeSkillLine = function() return "OwnedFixture" end
        _G.DoTradeSkill = function() calls = calls + 1 end
        check(not addon:ExecuteTaskCraft(found) and calls == 0,
            "craft rechecks bags when a formerly ready plan loses materials")
        _G.GetNumTradeSkills, _G.GetTradeSkillInfo, _G.GetTradeSkillLine, _G.DoTradeSkill = n, info, line, craft
    end
    char.cooldowns[990001] = serverNow + 100
    addon:EvaluateTasks()
    found = nil
    for _, task in ipairs(addon.activeTasks) do
        if task.recipeName == "Owned Fixture" then found = task end
    end
    check(not found and addon.taskDiagnostics.cooldown > 0, "cooldown blocks the owned plan and is diagnosed")
    char.cooldowns[990001] = nil
    char.professions.OwnedFixture.recipes[990001].yieldVerified = true
    price(990001, 100000)
    addon:EvaluateTasks()
    found = nil
    for _, task in ipairs(addon.activeTasks) do
        if task.recipeName == "Owned Fixture" then found = task end
    end
    check(found and not found.ownedMaterials and found.ownedPlan
        and found.ownedPlan.cashNeeded == 600 and found.ownedPlan.materialValue == 800,
        "priced economic cards also carry owned-material estimates for one craft")
    if found then
        addon:ShowTaskCardTooltip({ task = found })
        check(string.find(table.concat(tooltipLines, " | "), "One craft", 1, true),
            "economic card tooltip explains the one-craft owned-material estimates")
    end
    addon:GetMarketData().prices[990001] = nil
    addon:GetMarketData().prices[990002], addon:GetMarketData().prices[990003] = nil, nil
    char.professions.OwnedFixture, addon.GetBagItemCount = savedProf, savedCount
    addon:EvaluateTasks()
end

do
local function checkCatalogDiscovery()
    local priorBagReader = addon.GetBagItemCount
    addon.GetBagItemCount = function() return 0 end -- unrelated earlier posting test has stock for every ID
    local oldOffers, oldCatalog, oldSpell, oldBuild =
        KwikCraftDB.trainerRecipes, addon.recipeSourceCatalog, C_Spell, GetBuildInfo
    _G.GetBuildInfo = function() return "1.60.1", "70959", "", 16001 end
    local char = KwikCraftDB.chars[ME]
    local oldProf = char.professions.Alchemy
    char.professions.Alchemy = { curRank = 100, maxRank = 150, recipes = {} }
    KwikCraftDB.trainerRecipes = {}
    addon.recipeSourceCatalog = { Alchemy = {
        { spell = 991101, skill = 50, creates = 991102, teach = 991103,
            source = { "vendor", "drop" }, vendors = { { npc = 1 } }, bound = false },
    } }
    _G.C_Spell = { GetSpellInfo = function(id)
        if id == 991101 then return { name = "Catalog Fixture" } end
    end }
    local rows = addon:GetSuggestedRecipes()
    local row
    for _, v in ipairs(rows) do if v.spellID == 991101 then row = v end end
    check(row and row.teachingItemID == 991103, "Learn discovers recipe-item catalog rows without trainer data")
    do
        local alt = KwikCraftDB.chars[ALT]
        local oldAlt = alt.professions.Alchemy
        alt.professions.Alchemy = { recipes = { [991102] = { name = "Catalog Fixture", recipeID = 991101,
            avgMade = 1, yieldVerified = true, reagents = { { itemID = 991104, count = 2 } } } } }
        price(991102, 10000); price(991104, 1000)
        local priced = addon:GetSuggestedRecipes()
        local pricedRow
        for _, v in ipairs(priced) do if v.spellID == 991101 then pricedRow = v end end
        check(pricedRow and pricedRow.netProfit == 7500 and pricedRow.dataFromAlt,
            "catalog candidate uses compatible known alt recipe data to estimate value")
        alt.professions.Alchemy.recipes[991102].recipeID = nil
        priced = addon:GetSuggestedRecipes(); pricedRow = nil
        for _, v in ipairs(priced) do if v.spellID == 991101 then pricedRow = v end end
        check(pricedRow and pricedRow.netProfit == nil, "catalog price is unknown when alt identity is name-only")
        alt.professions.Alchemy.recipes[991102].recipeID = 991101
        alt.professions.Alchemy.recipes[991102].yieldVerified = nil
        priced = addon:GetSuggestedRecipes(); pricedRow = nil
        for _, v in ipairs(priced) do if v.spellID == 991101 then pricedRow = v end end
        check(pricedRow and pricedRow.netProfit == nil,
            "catalog price is unknown when recorded yield has no verification")
        alt.professions.Alchemy = oldAlt
        addon:GetMarketData().prices[991102], addon:GetMarketData().prices[991104] = nil, nil
    end
    KwikCraftDB.trainerRecipes = { Alchemy = { [991101] = {
        name = "Catalog Fixture", spellID = 991101, reqRank = 50, knownBy = {}, trainer = "Trainer Joe",
        observedAt = serverNow,
    } } }
    local mergedRows = addon:GetSuggestedRecipes()
    local mergedCount, mergedRow = 0, nil
    for _, v in ipairs(mergedRows) do
        if v.spellID == 991101 then mergedCount, mergedRow = mergedCount + 1, v end
    end
    check(mergedCount == 1 and mergedRow.acquisitionSource == "TRAIN" and mergedRow.teachingItemID == 991103,
        "trainer and catalog sources merge by spell ID without duplicate recommendations")
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    do
        local apis, places, maps, side, combat = _G.C_AddOns, _G.WhatsTraining_RecipeSourcesData,
            _G.C_Map, UnitFactionGroup, _G.InCombatLockdown
        local loads = 0
        local pack = { sources = {
            { name = "Wrong side", side = "Horde" },
            { name = "Quartermaster", side = "Alliance", places = { { area = 40, map = 111, pins = { 32, 58 } } } },
            { name = "Wrong item" }, { name = "The Boglord" },
        }, recipes = { [991101] = { vendors = { 1, 2 }, drops = { { sources = { 4 } } },
            quests = { { name = "Find the bog", alternatives = { { sides = { "Horde" } } } } } },
            [991103] = { vendors = { 3 } } } }
        _G.C_Map = { GetAreaInfo = function(id) if id == 40 then return "Marsh" end end }
        _G.UnitFactionGroup = function() return "Alliance" end
        _G.C_AddOns = { IsAddOnLoaded = function(name) return name == "WhatsTraining" end,
            LoadAddOn = function(name)
                check(name == "WhatsTraining_RecipeSources", "only request the optional source data pack")
                loads = loads + 1
                _G.WhatsTraining_RecipeSourcesData = pack
                return true
            end }
        _G.InCombatLockdown = function() return true end
        learnBtn.scripts.OnClick()
        check(loads == 0, "do not load optional data in combat")
        _G.InCombatLockdown = function() return false end
        learnBtn.scripts.OnClick()
        local book = addon.learnPanel
        local function pickup()
            local line = book.rows[1]
            line:GetScript("OnEnter")(line)
            return table.concat(tooltipLines, " | ")
        end
        local visit = addon.auctionVisit
        addon.auctionVisit = { kind = "blackwater" }
        book.rows[1]:GetScript("OnLeave")(book.rows[1])
        pickup()
        check(not tooltipShown, "old visit cannot paint on hover")
        addon.auctionVisit = visit
        local offer = KwikCraftDB.trainerRecipes.Alchemy[991101]
        offer.availabilityBy = { [ME] = { trainer = "Local Teacher", zone = "Home City", status = "unavailable",
            observedAt = serverNow } }
        learnBtn.scripts.OnClick()
        check(pickup():find("Home City") and pickup():find("Local Teacher") and pickup():find("unavailable")
            and book.rows[1].detail:GetText():find("Local Teacher"), "personal trainer and location take precedence")
        offer.availabilityBy = nil
        learnBtn.scripts.OnClick()
        local tipText = pickup()
        check(loads == 1 and tipText:find("Quartermaster") and tipText:find("Marsh") and tipText:find("32, 58")
            and tipText:find("Boglord") and not tipText:find("Wrong") and not tipText:find("Find the bog"),
            "look up source by spell, filter factions and show named drop and vendor location")
        _G.C_Map = { GetMapInfo = function(id) if id == 111 then return { name = "Town" } end end }
        check(pickup():find("Town") and pickup():find("32, 58"), "map name fallback keeps coordinates usable")
        _G.C_Map = nil
        check(pickup():find("Map #111") and pickup():find("32, 58"), "unresolved map keeps a qualified pin")
        pack.recipes[991101].quests[1].alternatives[1].sides = { "Alliance" }
        check(pickup():find("Find the bog"), "matching quest route retained")
        pack.recipes[991101].drops = { { category = "world", levels = { 5, 14 } } }
        check(pickup():find("World drop") and pickup():find("14"), "distinguish world drops from named drops")
        book.filters.trainer:GetScript("OnClick")()
        check(book.rows[1]:IsShown(), "trainer filter includes actual observations")
        book.filters.all:GetScript("OnClick")()
        _G.WhatsTraining_RecipeSourcesData = { recipes = false }
        check(pickup():find("Trainer Joe"), "malformed pack falls back to trainer evidence")
        _G.WhatsTraining_RecipeSourcesData = nil
        _G.C_AddOns.LoadAddOn = function() error("unavailable") end
        learnBtn.scripts.OnClick()
        check(pickup():find("Trainer Joe"), "failed optional load cannot block core suggestions")
        _G.C_AddOns, _G.WhatsTraining_RecipeSourcesData, _G.C_Map, _G.UnitFactionGroup, _G.InCombatLockdown =
            apis, places, maps, side, combat
    end
    do
        learnBtn.scripts.OnClick()
        local book = addon.learnPanel
        if book then
            local line = book.rows[1]
            line:GetScript("OnEnter")(line)
            local where = table.concat(tooltipLines, " | ")
            check(where:find("Visit a recipe vendor") and where:find("drop"), "solo vendor route")
            check(tooltipShown and tooltipOwner == line and where:find("Trainer Joe") and where:find("vendor")
                and where:find("drop") and where:find("991103") and where:find("AH: unknown"),
                "pickup hover distinguishes trainer, vendor, drop, teaching item and unknown AH")
            line:GetScript("OnLeave")(line)
            check(not tooltipShown, "source hover clears when leaving")
            book:Hide()
        end
    end
    do
        local saved = addon.GetBagItemCount
        addon.GetBagItemCount = function(_, id) return id == 991103 and 1 or 0 end
        addon:ShowRecipePickups()
        local learnedItem = addon.learnPanel.rows[1]
        learnedItem:GetScript("OnEnter")(learnedItem)
        check(learnedItem.detail:GetText():find("In bags") and not table.concat(tooltipLines):find("Search:"),
            "a teaching item in bags offers learning instead of a second purchase")
        addon.GetBagItemCount = saved
        addon.learnPanel:Hide()
    end
    check(chatContains("[Train: observed]") and chatContains("vendor") and chatContains("drop"),
        "Learn preserves trainer, vendor and drop labels together")
    KwikCraftDB.trainerRecipes = {}
    char.professions.Alchemy.recipes[991102] = { name = "Catalog Fixture" }
    local knownRows = addon:GetSuggestedRecipes()
    local wronglyKnown
    for _, v in ipairs(knownRows) do if v.spellID == 991101 then wronglyKnown = true end end
    check(not wronglyKnown, "a recipe already recorded by name is not recommended again")
    do
        local requestedIDs = {}
        _G.C_Spell = { GetSpellInfo = function() return nil end,
            RequestLoadSpellData = function(id) requestedIDs[id] = (requestedIDs[id] or 0) + 1 end }
        local pendingRows = addon:GetSuggestedRecipes()
        local appeared
        for _, v in ipairs(pendingRows) do if v.spellID == 991101 then appeared = true end end
        check(not appeared and requestedIDs[991101] == 1,
            "uncached name is withheld and requested when an old snapshot has only known names")
        addon:GetSuggestedRecipes()
        check(requestedIDs[991101] == 1, "name requests are throttled")
        serverNow = serverNow + 31
        addon:GetSuggestedRecipes()
        check(requestedIDs[991101] == 2, "a lost spell-data response can be retried after the throttle")
        serverNow = serverNow - 31
        fire("SPELL_DATA_LOAD_RESULT", 991101, false)
        check(not addon.pendingRecipeNameRequests[991101], "failed spell data load can be retried")
    end
    char.professions.Alchemy.recipes[991102] = nil
    char.professions.Alchemy.learnedRecipeIDs = { [991101] = true }
    _G.C_Spell = { GetSpellInfo = function() return nil end }
    do
        local learnedRows = addon:GetSuggestedRecipes()
        local wronglyKnownID
        for _, v in ipairs(learnedRows) do if v.spellID == 991101 then wronglyKnownID = true end end
        check(not wronglyKnownID, "learned ID suppresses a catalog recipe even when its name is uncached")
    end
    char.professions.Alchemy.learnedRecipeIDs = nil
    _G.C_Spell = { GetSpellInfo = function(id) if id == 991101 then return { name = "Catalog Fixture" } end end }
    KwikCraftDB.trainerRecipes = { Alchemy = { [991101] = {
        name = "Catalog Fixture", spellID = 991101, reqRank = 50, knownBy = { [ME] = true },
    } } }
    local knownTrainer = addon:GetSuggestedRecipes()
    local wronglyLearned
    for _, v in ipairs(knownTrainer) do if v.spellID == 991101 then wronglyLearned = true end end
    check(not wronglyLearned, "trainer-recorded known spells are not reintroduced by the catalog")
    KwikCraftDB.trainerRecipes = {}
    _G.GetBuildInfo = function() return "1.15.9", "1", "", 11509 end
    local unsupported = addon:GetSuggestedRecipes()
    local wronglyCrossClient
    for _, v in ipairs(unsupported) do if v.spellID == 991101 then wronglyCrossClient = true end end
    check(not wronglyCrossClient, "Forever catalog is not applied to another client")
    _G.GetBuildInfo = function() return "1.60.1", "70959", "", 16001 end
    do
        local oldLocale = GetLocale
        _G.GetLocale = function() return "deDE" end
        local wrongLocale = addon:GetSuggestedRecipes()
        local wronglyLocalized
        for _, v in ipairs(wrongLocale) do if v.spellID == 991101 then wronglyLocalized = true end end
        check(not wronglyLocalized, "English-keyed catalog is not misapplied in another locale")
        _G.GetLocale = oldLocale
    end
    local fixturePool = addon:BuildTargetItemPool()
    local target
    for _, key in ipairs(fixturePool) do if key.itemID == 991103 then target = true end end
    check(target, "Learn's teaching item joins the actual target pool")
    local oldVendor = addon.GetVendorPrice
    addon.GetVendorPrice = function(self, id)
        if id == 991103 then return 10 end
        return oldVendor(self, id)
    end
    fixturePool, target = addon:BuildTargetItemPool(), nil
    for _, key in ipairs(fixturePool) do if key.itemID == 991103 then target = true end end
    check(target, "a vendor-sold recipe item is still eligible for AH scan")
    addon.GetVendorPrice = oldVendor
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    do
        local book = addon.learnPanel
        learnBtn.scripts.OnClick()
        book.filters.trainer:GetScript("OnClick")()
        check(not book.rows[1]:IsShown(), "trainer filter excludes vendor-only routes")
        local routes = addon.recipeSourceCatalog.Alchemy[1].source
        addon.recipeSourceCatalog.Alchemy[1].source = { "trainer" }
        book.refresh:GetScript("OnClick")()
        check(book.rows[1]:IsShown(), "trainer filter accepts catalog route without personal observation")
        addon.recipeSourceCatalog.Alchemy[1].source = routes
        book.filters.all:GetScript("OnClick")()
        book:Hide()
    end
    check(chatContains("Catalog Fixture") and chatContains("vendor") and chatContains("drop")
        and chatContains("What’s Training") and chatContains("AH: unknown"),
        "Learn displays multiple attributed sources and unknown AH before scan")
    addon:GetMarketData().prices[991103] = { minPrice = 1, totalQuantity = 2, timestamp = serverNow }
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    check(chatContains("AH: unknown") and not chatContains("AH: observed"),
        "legacy price without correlation provenance is not called a recipe listing")
    addon:GetMarketData().prices[991103] = nil
    addon.recipeSourceCatalog.Alchemy[1].teach = nil
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    check(chatContains("AH: unknown"), "missing teaching item is displayed as AH unknown")
    addon.recipeSourceCatalog.Alchemy[1].teach = 991103
    local requested = {}
    _G.C_Spell = { GetSpellInfo = function() return nil end,
        RequestLoadSpellData = function(id) requested[id] = true end }
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    check(requested[991101] and chatContains("Spell #991101"),
        "uncached spell names are requested and show an explicit ID fallback")
    _G.C_Spell = { GetSpellInfo = function(id) if id == 991101 then return { name = "Catalog Fixture" } end end }
    local oldAH, oldQueue, oldBatch, oldState =
        C_AuctionHouse, addon.scanQueue, addon.lastBatchItemIDs,
        { state = addon.currentState, inspect = addon.activeInspectTask }
    addon.activeInspectTask = nil
    local queried
    _G.C_AuctionHouse = {
        SearchForItemKeys = function(batch) queried = batch end,
        GetBrowseResults = function() return { { itemKey = { itemID = 991103 }, minPrice = 1234,
            totalQuantity = 2 } } end,
        HasFullBrowseResults = function() return true end,
    }
    local oldBatchSize = addon.CONFIG.BATCH_SIZE
    addon.CONFIG.BATCH_SIZE = 10000 -- one synthetic batch so the real pool reaches the mock query
    addon.scanQueue, addon.lastBatchItemIDs, addon.currentState = {}, nil, addon.STATES.READY_TO_SCAN
    addon.directorFrame.actionBtn:GetScript("OnClick")()
    local queriedTeaching
    for _, key in ipairs(queried or {}) do if key.itemID == 991103 then queriedTeaching = true end end
    check(queriedTeaching, "actual scan button builds the pool and requests the teaching item")
    addon.CONFIG.BATCH_SIZE = oldBatchSize
    fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check(addon:GetMarketData().prices[991103] and addon:GetMarketData().prices[991103].totalQuantity == 2,
        "actual browse event records teaching item result")
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    check(chatContains("AH: observed"), "Learn shows the teaching item seen by the scan")
    addon:GetMarketData().prices[991103].timestamp = serverNow - 120
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    learnBtn.scripts.OnClick()
    do
        local book = addon.learnPanel
        local line = book.rows[1]
        line:GetScript("OnEnter")(line)
        check(table.concat(tooltipLines):find("Search"), "solo source tip helps look up the teaching item by name")
        check(table.concat(tooltipLines):find("AH ask: 12s 34c") and table.concat(tooltipLines):find("2m"),
            "hover shows exact teaching item listing and age")
        local clock = serverNow
        addon:GetMarketData().prices[991103].timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS
        book.refresh:GetScript("OnClick")()
        line:GetScript("OnEnter")(line)
        serverNow = serverNow + 1
        book:GetScript("OnUpdate")(book, 1.1)
        check(book.rows[1].suggestion and not addon:GetTeachingListing(book.rows[1].suggestion),
            "stale teaching listing rejected independently of tooltip")
        check(not tooltipShown, "listing alone expires at first stale second")
        line:GetScript("OnEnter")(line)
        check(table.concat(tooltipLines):find("AH: unknown"), "expired pickup ask retired")
        serverNow = clock
        addon:GetMarketData().prices[991103].timestamp = serverNow - 120
        local was = serverNow
        serverNow = was + 3601
        book:GetScript("OnUpdate")(book, 1.1)
        check(not tooltipShown, "retire stale price hover")
        serverNow = was
        book:Hide()
    end
    check(chatContains("AH: observed") and chatContains("2m") and chatContains("991103"),
        "Learn labels observed exact recipe item and listing age")
    _G.C_AuctionHouse.GetNumCommoditySearchResults = function() return 0 end
    addon:ComputeCommodityDepth(991103, 100)
    check(not addon:GetMarketData().prices[991103].matchedBrowseBatch,
        "an unrelated direct search clears the previous batch correlation")
    addon:GetMarketData().prices[991103].matchedBrowseBatch = true
    _G.C_AuctionHouse.GetNumItemSearchResults = function() return 0 end
    addon:ComputeItemSearchDepth(991103, 100)
    check(not addon:GetMarketData().prices[991103].matchedBrowseBatch,
        "an unrelated item search also clears previous batch correlation")
    addon:GetMarketData().prices[991103].matchedBrowseBatch = true
    addon:GetMarketData().prices[991103].timestamp = serverNow - 7200
    wipe(chatLog)
    addon:HandleSlashCommand("suggest")
    check(chatContains("AH: unknown") and not chatContains("AH: observed"), "stale listing is not shown as current")
    _G.C_AuctionHouse, addon.scanQueue, addon.lastBatchItemIDs, addon.currentState =
        oldAH, oldQueue, oldBatch, oldState.state
    addon.activeInspectTask = oldState.inspect
    addon:GetMarketData().prices[991103] = nil
    assert(loadfile(addonDir .. "RecipeSources.lua"))("KwikCraft", addon)
    local actualRows = addon:GetSuggestedRecipes()
    local rage, lesser
    for _, v in ipairs(actualRows) do
        if v.spellID == 6617 then rage = v end
        if v.spellID == 1250794 then lesser = v end
    end
    check(rage and rage.teachingItemID == 5640 and rage.catalogSources[1] == "vendor",
        "real generated catalog exposes vendor Rage Potion teaching item")
    check(lesser and lesser.teachingItemID == 250381 and lesser.catalogSources[1] == "vendor",
        "real generated catalog exposes Lesser Spirit teaching item")
    local realPool = addon:BuildTargetItemPool()
    local gotRage, gotLesser
    for _, key in ipairs(realPool) do
        if key.itemID == 5640 then gotRage = true end
        if key.itemID == 250381 then gotLesser = true end
    end
    check(gotRage and gotLesser, "real generated catalog teaching items reach target pool")
    addon.GetBagItemCount = priorBagReader
    char.professions.Alchemy, KwikCraftDB.trainerRecipes, addon.recipeSourceCatalog, _G.C_Spell, _G.GetBuildInfo =
        oldProf, oldOffers, oldCatalog, oldSpell, oldBuild
end
checkCatalogDiscovery()
end

do -- Large Learn lists remain reachable beyond the first ten results
    local oldGet, oldOffers = addon.GetSuggestedRecipes, KwikCraftDB.trainerRecipes
    local many = {}
    for i = 1, 12 do
        many[i] = { profName = "Test", reqRank = 1, name = "PageFixture" .. i, fee = 0,
            acquisitionSource = "UNKNOWN" }
    end
    addon.GetSuggestedRecipes = function() return many end
    KwikCraftDB.trainerRecipes = { Test = {} }
    wipe(chatLog)
    SlashCmdList.KWIKCRAFT("suggest 2")
    check(chatContains("PageFixture11") and not chatContains("PageFixture1 -"),
        "slash page two reaches recipes beyond the display cap")
    learnBtn.scripts.OnClick()
    local book = addon.learnPanel
    if book then
        book.next:GetScript("OnClick")()
        book:GetScript("OnMouseWheel")(book, 1)
        check(book.page == 1 and book.rows[1].suggestion == many[1], "wheel back to first recipe page")
        book:GetScript("OnMouseWheel")(book, -1)
        check(book.summary:GetText():find("12 matches") and not book.summary:GetText():find("12 shown"),
            "match count is not a count of visible rows")
        check(book.page == 2 and book.rows[1].suggestion == many[#book.rows + 1], "page through Learn")
        book.rows[1]:GetScript("OnEnter")(book.rows[1])
        book.filters.profit:GetScript("OnClick")()
        check(book.page == 1 and book.empty:IsShown() and not book.rows[1].suggestion and not tooltipShown,
            "empty filter resets page, hover and recycled data")
        book.filters.all:GetScript("OnClick")()
        book:Hide()
    end
    addon.GetSuggestedRecipes, KwikCraftDB.trainerRecipes = oldGet, oldOffers
end

do -- Browse events can arrive partially or belong to a different addon search
    local oldAH, oldQueue, oldBatch, oldState =
        C_AuctionHouse, addon.scanQueue, addon.lastBatchItemIDs,
        { state = addon.currentState, inspect = addon.activeInspectTask }
    addon.activeInspectTask = nil
    local full, results, moreCalls, retried = false,
        { { itemKey = { itemID = 998101 }, minPrice = 123, totalQuantity = 2 } }, 0, nil
    _G.C_AuctionHouse = { GetBrowseResults = function() return results end,
        SearchForItemKeys = function(batch) retried = batch end,
        HasFullBrowseResults = function() return full end,
        RequestMoreBrowseResults = function() moreCalls = moreCalls + 1 end }
    addon.scanQueue, addon.lastBatchItemIDs, addon.currentState = { { { itemID = 998103 } } },
        { 998101, 998102 }, addon.STATES.SCANNING_BATCH
    for _, id in ipairs({ 998101, 998102, 998999 }) do addon:GetMarketData().prices[id] = nil end
    do
        local fullMethod = C_AuctionHouse.HasFullBrowseResults
        C_AuctionHouse.HasFullBrowseResults = nil
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(not addon:GetMarketData().prices[998101] and addon.lastBatchItemIDs and addon.scanUncertain,
            "missing completeness API leaves the response unverified")
        C_AuctionHouse.HasFullBrowseResults = function() return nil end
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(addon.scanUncertain and not addon.scanNeedsMore,
            "an indeterminate completeness result is unverified, not partial")
        C_AuctionHouse.HasFullBrowseResults = fullMethod
        C_AuctionHouse.GetBrowseResults = function() error("synthetic browse failure") end
        addon.scanUncertain = nil
        local okFailure = pcall(fire, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(okFailure and addon.scanUncertain, "browse API failure remains retryable and does not raise")
        C_AuctionHouse.GetBrowseResults = function() return results end
        addon.scanUncertain = nil
        C_AuctionHouse.GetBrowseResults = nil
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(addon.scanUncertain, "missing browse API leaves a retryable unknown batch")
        C_AuctionHouse.GetBrowseResults = function() return results end
    end
    fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check(not addon:GetMarketData().prices[998101] and addon.currentState == addon.STATES.SCANNING_BATCH,
        "partial browse does not refresh prices or finish the batch")
    addon:RefreshDirectorUI()
    check(addon.directorFrame.actionBtn.enabled and addon.directorFrame.actionBtn:GetText() == "Load More Results",
        "partial scan exposes an explicit continue button")
    check(type(addon.directorFrame.actionBtn.tooltipText) == "function"
        and addon.directorFrame.actionBtn.tooltipText():find("more", 1, true),
        "scan button tooltip follows its partial-results action")
    addon.directorFrame.actionBtn:GetScript("OnClick")()
    check(moreCalls == 1 and addon.currentState == addon.STATES.SCANNING_BATCH,
        "clicking continue requests another result page without finishing the batch")
    full = true
    results = { { itemKey = { itemID = 998999 }, minPrice = 50, totalQuantity = 1 } }
    fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check(not addon:GetMarketData().prices[998999] and addon.lastBatchItemIDs
        and addon.currentState == addon.STATES.SCANNING_BATCH,
        "foreign browse results do not finish the pending batch")
    addon:RefreshDirectorUI()
    check(addon.directorFrame.actionBtn:GetText() == "Retry Unverified Batch",
        "unverified reply presents a retry action")
    addon.directorFrame.actionBtn:GetScript("OnClick")()
    check(retried and retried[1].itemID == 998101 and retried[2].itemID == 998102,
        "retry button resends the original batch")
    results = { { itemKey = { itemID = 998101 }, minPrice = 123, totalQuantity = 2 },
        { itemKey = { itemID = 998999 }, minPrice = 50, totalQuantity = 1 } }
    fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check(not addon:GetMarketData().prices[998101] and not addon:GetMarketData().prices[998999]
        and addon.currentState == addon.STATES.SCANNING_BATCH,
        "mixed requested and foreign rows are not accepted as a correlated batch")
    results = { { itemKey = { itemID = 998101 }, minPrice = 123, totalQuantity = 2 } }
    fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", results)
    check(addon:GetMarketData().prices[998101] and not addon:GetMarketData().prices[998102]
        and addon.currentState == addon.STATES.SCAN_NEXT_BATCH,
        "complete overlapping results record only positive observed IDs, without inventing empty listings")
    addon.lastBatchItemIDs, addon.currentState = { 998101 }, addon.STATES.SCANNING_BATCH
    results = {}
    fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    check(addon.lastBatchItemIDs and addon.currentState == addon.STATES.SCANNING_BATCH,
        "empty full response remains uncorrelated and does not complete the batch")
    addon:HandleSlashCommand("skipscan")
    check(not addon.lastBatchItemIDs and addon.currentState == addon.STATES.SCAN_NEXT_BATCH,
        "user can explicitly skip an unverified batch without recording empty listings")
    addon.lastBatchItemIDs, addon.currentState = { 998101 }, addon.STATES.SCANNING_BATCH
    fire("AUCTION_HOUSE_CLOSED")
    check(not addon.lastBatchItemIDs and addon.currentState ~= addon.STATES.SCANNING_BATCH,
        "closing the AH clears the stalled scan so it can be retried")
    fire("TEST_OPEN_FACTION")
    for _, id in ipairs({ 998101, 998102, 998999 }) do addon:GetMarketData().prices[id] = nil end
    _G.C_AuctionHouse, addon.scanQueue, addon.lastBatchItemIDs, addon.currentState =
        oldAH, oldQueue, oldBatch, oldState.state
    addon.activeInspectTask = oldState.inspect
end

do -- Missing economic materials must be actionable through the visible button.
    local oldTasks, oldBucket, oldAH = addon.activeTasks, addon.activeBucket, C_AuctionHouse
    local calls = { search = 0, quote = 0, confirm = 0 }
    _G.C_AuctionHouse = {
        SendSearchQuery = function() calls.search = calls.search + 1 end,
        GetNumCommoditySearchResults = function() return 1 end,
        GetCommoditySearchResultInfo = function() return { unitPrice = 10, quantity = 10 } end,
        StartCommoditiesPurchase = function() calls.quote = calls.quote + 1 end,
        ConfirmCommoditiesPurchase = function() calls.confirm = calls.confirm + 1 end,
        CancelCommoditiesPurchase = function() end,
    }
    addon.pendingCommodityPurchase, addon.pendingItemPurchase, addon.pendingPost = nil, nil, nil
    local task = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Button Fixture", outputItemID = 998800,
        targetItemID = 998801, targetItemName = "Fixture Material", targetUnitPrice = 10, maxUnitBuy = 12,
        needQty = 2, readyToCraft = false, netProfit = 1000, priorityScore = 1000 }
    addon.activeTasks = { task }
    addon:SetActiveBucket("CRAFT")
    addon.directorFrame:Show()
    local card = addon.directorFrame.cards[1]
    task.mailQty = 1
    addon:RefreshDirectorUI()
    card.craftBtn:GetScript("OnClick")()
    check(not card.craftBtn.enabled and calls.search == 0 and card.stage == 1,
        "missing materials in mail cannot be bypassed by directly invoking the button")
    task.mailQty = nil
    addon:RefreshDirectorUI()
    check(card.task == task and card.craftBtn:GetText() == "Inspect" and card.craftBtn.enabled,
        "priced craft with missing reagents enables the Inspect action")
    card.craftBtn:GetScript("OnClick")()
    check(calls.search == 1 and calls.quote == 0 and calls.confirm == 0,
        "Inspect first click inspects listings without buying")
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", 998801)
    card.craftBtn:GetScript("OnClick")()
    check(calls.quote == 1 and calls.confirm == 0, "Get Quote requests a quote only")
    fire("COMMODITY_PRICE_UPDATED", 10, 20)
    check(calls.confirm == 0, "quote event never confirms automatically")
    local down = card.craftBtn:GetScript("OnMouseDown")
    if down then
        down(card.craftBtn, "LeftButton")
        addon.pendingCommodityPurchase.quotedTotal = 21
        addon:RefreshDirectorUI()
        card.craftBtn:GetScript("OnClick")()
        check(calls.confirm == 0, "a price change between mouse-down and release cannot spend")
        addon.pendingCommodityPurchase.quotedTotal = 20
        addon:RefreshDirectorUI()
    end
    check(down ~= nil, "a price-bearing action captures the intent at mouse-down")
    card.craftBtn:GetScript("OnClick")()
    check(calls.confirm == 1, "the labeled Buy action confirms the quoted purchase")
    fire("COMMODITY_PURCHASE_FAILED")
    local oldFrame, oldInfo = AuctionHouseFrame, GetItemInfo
    local searched
    _G.AuctionHouseFrame = { IsShown = function() return true end,
        SetSearchText = function(_, name) searched = name; return true end }
    _G.GetItemInfo = function(id) return id == 998801 and "Fixture Material" or nil end
    local advisory = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
        recipeName = "Owned Fixture", outputItemID = 998800, avgMade = 1, readyToCraft = false,
        shoppingList = { { itemID = 998801, name = "Fixture Material", requiredQty = 2 } }, priorityScore = 0 }
    local oldBag = addon.GetBagItemCount
    addon.GetBagItemCount = function() return 0 end
    addon:GetMarketData().prices[998801] = nil
    addon:SyncTaskShoppingStep(advisory)
    addon.activeTasks = { advisory }; addon:RefreshDirectorUI()
    card = addon.directorFrame.cards[1]
    check(card.task == advisory and card.craftBtn.enabled and card.craftBtn:GetText() == "Find Mats",
        "owned advisory with missing materials offers a manual-search action")
    card.craftBtn:GetScript("OnClick")()
    check(searched == "Fixture Material" and calls.search == 1 and calls.quote == 1 and calls.confirm == 1,
        "Find Mats fills the native search text without making any new auction calls")
    searched = nil
    card:GetScript("OnClick")(card)
    check(searched == "Fixture Material" and calls.search == 1 and calls.quote == 1 and calls.confirm == 1,
        "clicking the advisory card guides a manual search without any auction call")
    searched = nil
    check(addon:DoNextStep() and searched == "Fixture Material" and calls.quote == 1 and calls.confirm == 1,
        "next-step binding guides the same manual search without a purchase")
    _G.AuctionHouseFrame.SetSearchText = function() return false end
    wipe(chatLog)
    check(not addon:GuideOwnedMaterialSearch(advisory) and chatContains("Search manually")
        and calls.search == 1 and calls.quote == 1 and calls.confirm == 1,
        "unsupported native search is explained without making a purchase")
    _G.AuctionHouseFrame.SetSearchText = function(_, name) searched = name; return true end
    _G.GetItemInfo = function() return nil end
    advisory.shoppingList[1].name = ""
    searched = nil
    wipe(chatLog)
    check(not addon:GuideOwnedMaterialSearch(advisory) and searched == nil and chatContains("998801"),
        "uncached and empty material names fall back to explicit item ID without searching empty text")
    addon.GetBagItemCount, _G.AuctionHouseFrame, _G.GetItemInfo = oldBag, oldFrame, oldInfo
    do
        local oldDiagnostics = addon.taskDiagnostics
        addon.taskDiagnostics = { considered = 1, economic = 0, owned = 1, missingPrice = 0,
            missingReagents = 0, cooldown = 0, threshold = 1, listed = 0 }
        wipe(chatLog)
        addon:PrintTaskDiagnostics()
        check(chatContains("minimum") and chatContains("18%") and chatContains("skill-ups"),
            "Why explains the configured profit and skill-up gates")
        addon.taskDiagnostics = oldDiagnostics
    end
    _G.C_AuctionHouse, addon.activeTasks, addon.activeBucket = oldAH, oldTasks, oldBucket
    addon:RefreshDirectorUI()
end

do -- Live reagent costs are display-only and price the selected batch's actual shortage.
    local oldTasks, oldBucket, oldAH, oldBag = addon.activeTasks, addon.activeBucket,
        C_AuctionHouse, addon.GetBagItemCount
    local oldInspect, oldInspectID = addon.activeInspectTask, addon.activeInspectItemID
    local bag = { [998810] = 1 }
    addon.GetBagItemCount = function(_, id) return bag[id] or 0 end
    local tiers = { { unitPrice = 80, quantity = 2 }, { unitPrice = 120, quantity = 8 },
        { unitPrice = 160, quantity = 10 } }
    local queries, requested, confirmed, full = 0, nil, false, true
    local spent = KwikCraftDB.ledger.spent
    _G.C_AuctionHouse = {
        SendSearchQuery = function() queries = queries + 1 end,
        GetNumCommoditySearchResults = function() return #tiers end,
        HasFullCommoditySearchResults = function(id) return id == 998810 and full end,
        GetCommoditySearchResultInfo = function(id, i)
            local row = tiers[i]
            row.itemID = id
            return row
        end,
        StartCommoditiesPurchase = function(_, qty) requested = qty end,
        ConfirmCommoditiesPurchase = function() confirmed = true end,
        CancelCommoditiesPurchase = function() end,
        GetNumItemSearchResults = function() return 1 end,
        GetItemSearchResultInfo = function() return { auctionID = 1, buyoutAmount = 100, quantity = 2 } end,
    }
    local first = { itemID = 998810, name = "Tier Material", count = 3, requiredQty = 6,
        unitPrice = 100, maxUnitBuy = 150 }
    local second = { itemID = 998811, name = "Other Material", count = 2, requiredQty = 4,
        unitPrice = 70, maxUnitBuy = 90 }
    local task = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Tier Batch",
        outputItemID = 998812, outputUnitPrice = 990, avgMade = 1, shoppingList = { first, second },
        netProfit = 500, totalReagentCost = 440, batchNetProfit = 1000, batchCrafts = 2, priorityScore = 1000 }
    local function has(line, text) return line:GetText():find(text, 1, true) ~= nil end
    local function cost(amount) return addon:FormatGold(amount) end
    addon:SyncTaskShoppingStep(task)
    addon.activeTasks = { task }
    addon:SetActiveBucket("CRAFT")
    addon.directorFrame:Show()
    local card = addon.directorFrame.cards[1]
    check(card.details and not card.details:IsShown(), "a new filter starts as a compact ledger")
    do
        local original, paints = addon.PlanPurse, 0
        addon.PlanPurse = function(self) paints = paints + 1; return original(self) end
        card:GetScript("OnClick")(card)
        addon.PlanPurse = original
        check(paints == 1, "opening a row does not repaint or replan the queue twice")
        check(has(card.line1, "Checking") and has(card.line2, "Limit each"),
            "inspection keeps the exact ceiling separate from truncatable names")
    end
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    local rows = card.ingredients
    check(card.details and card.details:IsShown() and rows and rows[2]
        and has(rows[1].name, "Tier Material") and has(rows[1].count, "1 / 6") and has(rows[1].status, "Need 5")
        and has(rows[2].name, "Other Material") and has(rows[2].count, "0 / 4") and has(rows[2].status, "Need 4"),
        "one click expands all ingredients with actual bags, full batch needs and shortages")
    do
        local previous = task.recipeName
        task.recipeName = "Elixir of the Unnecessarily Long Recipe Name"
        addon:RefreshDirectorUI()
        check(card.titleText:GetText():match("^x2  "), "batch count stays visible before a clipped name")
        task.recipeName = previous
        addon:RefreshDirectorUI()
    end
    check(card.netText and has(card.netText, "+10s") and has(card.titleText, "x2"),
        "row compares estimated batch net, not a single cast or the next payment")
    check(queries == 1 and not requested and not confirmed and card.task == task
        and has(card.line1, "Indicative") and has(card.line1, "5x") and has(card.line1, cost(520))
        and has(card.line1, "just now"), "selected craft shows 2 cheap + 3 dear units as an indicative AH cost")
    check(has(card.line2, "Projected batch margin") and has(card.line2, cost(980)),
        "projected margin replaces the five missing units at baseline price, not the entire line or batch")
    local oldTooltip = GameTooltip
    local hover = {}
    _G.GameTooltip = { SetOwner = function() end, SetText = function() end, Show = function() end,
        AddLine = function(_, text) tinsert(hover, text) end }
    card:GetScript("OnEnter")(card)
    local details = table.concat(hover, "\n")
    check(details:find(cost(520), 1, true) and details:find("other inputs at plan prices", 1, true)
        and details:find(cost(150), 1, true), "inspected hover shows the exact cost, cap and projection assumptions")
    _G.GameTooltip = oldTooltip
    check(task.maxUnitBuy == 150 and task.batchNetProfit == 1000 and task.boughtQty == nil
        and first.boughtQty == nil and task.batchCrafts == 2,
        "inspected costs do not reprice the cap, overwrite the baseline, resize or credit the batch")
    _G.KwikCraft_NextStep()
    check(requested == 5 and not confirmed, "next-step binding still requests only the exact available shortage")
    fire("COMMODITY_PRICE_UPDATED", 100, 575)
    check(not confirmed and has(card.line1, "Server quote") and has(card.line1, "5x")
        and has(card.line1, cost(575)) and not has(card.line1, "Indicative"),
        "actual server total supersedes the indicative tiers and rounded unit price")
    check(has(card.line2, "Projected batch margin") and has(card.line2, cost(925)),
        "quoted batch margin uses the server total without confirming")
    check(addon.directorFrame.stats and addon.directorFrame.stats.net
        and addon.directorFrame.stats.net:GetText():find("+10s", 1, true),
        "ledger summarizes the known planned craft estimates separately from the live line quote")
    check(card.headerRight:GetText():find("batch", 1, true), "green total labels its batch scope")
    check(card.craftBtn:GetText() == "Buy 5 for 5s 75c" and not card.postBtn:IsShown(),
        "the exact quote is the only action; no competing Craft First button")
    card:GetScript("OnClick")(card)
    card:GetScript("OnClick")(card)
    _G.KwikCraft_NextStep()
    check(not confirmed and addon:GetPurchaseStage(task) == "QUOTED" and queries == 1,
        "row clicks and the generic next-step key never accept a server quote")
    bag[first.itemID] = 0
    fire("BAG_UPDATE")
    check(rows and has(rows[1].count, "0 / 6") and has(rows[1].status, "Need 6"),
        "bag updates repaint the expanded ingredient count without changing the quote")
    check(has(card.line2, "unknown") and not has(card.line2, cost(925)),
        "a quote for five units does not price the new six-unit shortage")
    bag[first.itemID] = 1
    fire("BAG_UPDATE")
    serverNow = serverNow + addon.CONFIG.PENDING_TIMEOUT + 1
    local tick = card:GetScript("OnUpdate")
    if tick then tick(card, 1) end
    check(has(card.line2, "unknown") and not has(card.line1, "Server quote"),
        "an aged quote expires from an idle visible card without a purchase or refresh event")
    check(not card.craftBtn.offer and card.craftBtn:GetText() == "Recheck"
        and card.craftBtn.flatStyle ~= "buy", "idle expiry clears both the red action and its authorization")
    check(not addon:ConfirmPendingCommodityPurchase() and not confirmed and not addon:HasPendingTransaction(),
        "an expired visible quote cannot be submitted by the confirmation path")
    serverNow = serverNow - addon.CONFIG.PENDING_TIMEOUT - 1
    addon:SetActiveBucket("CRAFT")
    card:GetScript("OnClick")(card)
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    _G.KwikCraft_NextStep()
    fire("COMMODITY_PRICE_UPDATED", 110)
    check(not has(card.line1, "Server quote") and not addon:HasPendingTransaction()
        and not addon:ConfirmPendingCommodityPurchase() and not confirmed,
        "an event without a total drops the quote without authorizing confirmation or stalling the card")
    addon:SetActiveBucket("CRAFT")
    card:GetScript("OnClick")(card)
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    _G.KwikCraft_NextStep()
    fire("COMMODITY_PRICE_UPDATED", 100, 575)
    bag[first.itemID] = 6
    fire("BAG_UPDATE")
    bag[first.itemID] = 1
    fire("BAG_UPDATE")
    check(not has(card.line1, "Server quote") and has(card.line2, "unknown"),
        "a pending quote cannot regain projection credit after the selected reagent changed away and back")
    fire("COMMODITY_PURCHASE_FAILED")

    local function inspect()
        addon:SetActiveBucket("CRAFT")
        card:GetScript("OnClick")(card)
    end
    local function unknownCost() return has(card.line1, "Exact line cost: unknown") end
    tiers[2].quantity, tiers[2].unitPrice = 2, 150
    tiers[1].quantity = 3
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(has(card.line1, cost(540)), "the last units at exactly the cap count toward the full fill")
    bag[first.itemID] = 2
    fire("BAG_UPDATE")
    check(has(card.line1, "4x") and has(card.line1, cost(390)) and has(card.line2, cost(1010)),
        "a smaller current shortfall is repriced from the same captured tiers")
    bag[first.itemID] = 1
    fire("BAG_UPDATE")
    first.count, task.totalReagentCost = 2.75, 415
    addon:RefreshDirectorUI()
    check(has(card.line1, cost(540)) and has(card.line2, cost(910)),
        "a fractional recipe baseline does not credit the rounded-up portion of the purchase")
    first.count, task.totalReagentCost = 3, 440
    task.netProfit, task.batchNetProfit = 0, 0
    addon:RefreshDirectorUI()
    check(has(card.line2, cost(-40)), "a known zero original margin can result in a projected loss")
    task.netProfit, task.batchNetProfit = 500, 1000
    first.needQty = nil
    addon:RefreshDirectorUI()
    check(unknownCost() and has(card.line2, "unknown"), "unknown current shortage does not yield a cost")
    first.needQty = 5

    second.unitPrice = nil
    addon:RefreshDirectorUI()
    check(has(card.line1, cost(540)) and has(card.line2, "unknown"),
        "unknown other reagent price blocks the projection, not this line's indicative cost")
    second.unitPrice, second.needQty = 70, nil
    addon:RefreshDirectorUI()
    check(has(card.line1, cost(540)) and has(card.line2, "unknown"),
        "unknown other reagent quantity cannot enter the projection as zero")
    second.needQty, task.netProfit = 4, nil
    addon:RefreshDirectorUI()
    check(has(card.line2, "unknown"), "a batch field alone does not stand in for missing original margin")
    task.netProfit = 500

    tiers[1].quantity, tiers[2].quantity = 2, 1
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(unknownCost() and has(card.line2, "unknown"),
        "stock above the cap does not fill out the three affordable units to the five needed")
    _G.KwikCraft_NextStep()
    fire("COMMODITY_PRICE_UPDATED", 100, 310)
    check(requested == 3 and has(card.line1, "Partial quote") and has(card.line1, cost(310))
        and has(card.line2, "unknown"), "a partial-fill quote is visible without pricing the whole line or batch")
    fire("COMMODITY_PURCHASE_FAILED")

    tiers[2].quantity = 8
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", second.itemID)
    check(not has(card.line1, "Indicative"), "another item's reply cannot price the selected line")
    fire("COMMODITY_SEARCH_RESULTS_UPDATED")
    check(task.isVerifying and not has(card.line1, "Indicative"),
        "a reply without an item identifier leaves the active check waiting")
    tiers[1].quantity = nil
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(unknownCost(), "an unreadable quantity in a cheaper tier is not skipped to make a price")
    tiers[1].quantity, tiers[1].unitPrice = 2, nil
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(unknownCost(), "an unreadable price is not silently excluded from the exact fill")
    tiers[1].unitPrice = 80
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(has(card.line1, "Indicative"), "an identified readable reply restores the indicative cost")
    full = false
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(unknownCost(), "partial commodity results cannot establish the complete line estimate")
    full = true
    tiers[1].containsAccountItem = true
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(unknownCost(), "ambiguous account-owned stock cannot establish a purchasable line estimate")
    tiers[1].containsAccountItem = nil
    tiers[1], tiers[3] = tiers[3], tiers[1]
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    check(has(card.line1, cost(610)), "an out-of-order book can price cheaper tiers after an above-cap tier")
    tiers[1], tiers[3] = tiers[3], tiers[1]
    inspect()
    fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = first.itemID })
    check(card.craftBtn:GetText() == "Buy 1 for 1s" and not card.postBtn:IsShown(),
        "a grouped item listing offers one at its exact buyout")
    check(has(card.line1, "Listing") and not has(card.line1, "Indicative")
        and not has(card.line1, "Server quote"), "non-commodity cards keep existing single-listing instructions only")
    serverNow = serverNow + addon.CONFIG.VERIFY_MAX_AGE + 1
    tick = card:GetScript("OnUpdate")
    if tick then tick(card, 1) end
    check(not card.craftBtn.offer and card.craftBtn:GetText() == "Recheck",
        "an expired buyout is not presented as actionable")
    serverNow = serverNow - addon.CONFIG.VERIFY_MAX_AGE - 1
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    serverNow = serverNow + addon.CONFIG.VERIFY_MAX_AGE + 1
    tick = card:GetScript("OnUpdate")
    if tick then tick(card, 1) end
    check(unknownCost(), "old inspected tiers expire from an idle visible card")
    check(card.craftBtn:GetText() == "Recheck", "idle indicative expiry also retires Get Quote")
    serverNow = serverNow - addon.CONFIG.VERIFY_MAX_AGE - 1
    addon:SetActiveBucket("CRAFT")
    check(not has(card.line1, "Indicative") and not has(card.line2, "Projected batch margin"),
        "clearing the selected card clears the live cost and projected margin from the display")
    inspect()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", first.itemID)
    bag[first.itemID] = 6
    fire("BAG_UPDATE")
    check(task.targetItemID == second.itemID and not has(card.line1, "Indicative")
        and not has(card.line2, cost(980)), "a bag update that advances the line drops its old cost and margin")
    check(not confirmed and KwikCraftDB.ledger.spent == spent,
        "the inspection, changed shortage and partial and exact quotes do not debit gold or confirm")
    _G.C_AuctionHouse, addon.activeTasks, addon.activeBucket, addon.GetBagItemCount = oldAH, oldTasks, oldBucket, oldBag
    addon.activeInspectTask, addon.activeInspectItemID = oldInspect, oldInspectID
    addon:SetActiveBucket(oldBucket)
end

do -- Scroll through every craft without replacing an in-flight task.
    local oldTasks, oldBucket = addon.activeTasks, addon.activeBucket
    local scrollTasks = {}
    for i = 1, 10 do
        scrollTasks[i] = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Scroll " .. i,
            outputItemID = 997000 + i, targetItemID = 996000 + i, targetItemName = "Material",
            maxUnitBuy = 10, targetUnitPrice = 5, needQty = 1, priorityScore = 11 - i }
    end
    addon.activeTasks = scrollTasks
    addon:SetActiveBucket("CRAFT")
    local f = addon.directorFrame
    check(f.cardScrollBar ~= nil and f.cardScrollBar:IsShown(), "scrollbar appears when crafts exceed six")
    if f.cardScrollBar then
        f.cardScrollBar:GetScript("OnValueChanged")(f.cardScrollBar, 4)
        check(f.cards[1].task == scrollTasks[5] and f.cards[6].task == scrollTasks[10],
            "scrollbar reaches last craft without omitting any")
        f.GetTop = function() return 540 end
        f.cards[6]:GetScript("OnClick")(f.cards[6])
        local last
        for _, c in ipairs(f.cards) do if c.task == scrollTasks[10] then last = c end end
        check(last and last.details and last.details:IsShown() and f.height <= 540,
            "expanding the last row scrolls just enough to keep its action on screen")
        if last and last.details then
            last:GetScript("OnClick")(last)
            check(not f.expandedTask and not f.selectedTask, "a second click folds a row without advancing")
        end
        f.GetTop = nil
        addon:SetActiveBucket("CRAFT")
        f.cardScrollBar:GetScript("OnValueChanged")(f.cardScrollBar, 4)
        f.cards[1].stage = 2
        f.selectedTask = scrollTasks[5]
        addon.pendingCommodityPurchase = { task = scrollTasks[5], stage = "QUOTED", qty = 1, quotedTotal = 5 }
        f.cardScrollBar:GetScript("OnValueChanged")(f.cardScrollBar, 0)
        f.cardScrollBar:GetScript("OnValueChanged")(f.cardScrollBar, 4)
        check(f.cards[1].task == scrollTasks[5] and f.cards[1].stage == 2
            and addon.pendingCommodityPurchase.task == scrollTasks[5],
            "scrolling retains selected pending purchase identity")
        f.cardScrollBar:GetScript("OnValueChanged")(f.cardScrollBar, 0)
        fire("COMMODITY_PURCHASE_FAILED")
        f.cardScrollBar:GetScript("OnValueChanged")(f.cardScrollBar, 4)
        check(f.cards[1].stage == 1, "failed purchase while scrolled away clears selected stage")
        f:GetScript("OnMouseWheel")(f, 1)
        check(f.cards[1].task == scrollTasks[4], "mouse wheel scrolls crafts by a row")
        addon:SetActiveBucket("BUY")
        check(not f.cardScrollBar:IsShown(), "scrollbar hides when filtered tab fits")
    end
    addon.activeTasks, addon.activeBucket = oldTasks, oldBucket
    addon:RefreshDirectorUI()
end

do -- A priced owned-material shortage can be inspected and quoted without bypassing limits.
    local oldTasks, oldBucket, oldAH, oldBag = addon.activeTasks, addon.activeBucket,
        C_AuctionHouse, addon.GetBagItemCount
    local calls = { search = 0, quote = 0, confirm = 0, recordedBeforeCall = false }
    _G.C_AuctionHouse = {
        SendSearchQuery = function() calls.search = calls.search + 1 end,
        GetNumCommoditySearchResults = function() return 1 end,
        HasFullCommoditySearchResults = function(id) return id == 995001 end,
        GetCommoditySearchResultInfo = function(id) return { itemID = id, unitPrice = 10, quantity = 10 } end,
        StartCommoditiesPurchase = function() calls.quote = calls.quote + 1 end,
        ConfirmCommoditiesPurchase = function()
            calls.confirm = calls.confirm + 1
            calls.recordedBeforeCall = KwikCraftDB.uncertainPurchase ~= nil
        end,
        CancelCommoditiesPurchase = function() end,
    }
    addon.pendingCommodityPurchase, addon.pendingItemPurchase, addon.pendingPost = nil, nil, nil
    addon.GetBagItemCount = function() return 0 end
    price(995001, 10)
    local owned = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
        recipeName = "Owned buy", outputItemID = 995002, avgMade = 1, priorityScore = 0,
        shoppingList = { { itemID = 995001, name = "Owned material", requiredQty = 2 } } }
    addon:SyncTaskShoppingStep(owned)
    addon.activeTasks = { owned }
    addon:SetActiveBucket("CRAFT")
    local card = addon.directorFrame.cards[1]
    check(card.craftBtn:GetText() == "Inspect", "priced owned shortage offers guarded inspection")
    card.craftBtn:GetScript("OnClick")()
    check(calls.search == 1 and calls.quote == 0, "owned Inspect checks first without purchase")
    card.craftBtn:GetScript("OnClick")()
    check(card.stage == 2 and calls.quote == 0, "early second click waits for inspection instead of resetting")
    serverNow = serverNow + 4
    card.craftBtn:GetScript("OnClick")()
    check(calls.search == 2 and calls.quote == 0, "a later click retries an unanswered inspection without buying")
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", 995001)
    check(card.craftBtn:GetText() == "Get Quote", "inspected owned card identifies its next quote step")
    check(card.line1:GetText():find("Indicative", 1, true)
        and card.line1:GetText():find(addon:FormatGold(20), 1, true)
        and not card.line2:GetText():find("Projected", 1, true),
        "owned advisory shows an indicative shortage cost without inventing an original batch margin")
    card.craftBtn:GetScript("OnClick")()
    check(calls.quote == 1 and calls.confirm == 0, "owned second click requests a capped quote")
    fire("COMMODITY_PRICE_UPDATED", 10, 20)
    check(card.craftBtn:GetText() == "Buy 2 for 20c", "owned purchase names the exact quantity and total")
    check(card.line1:GetText():find("Server quote", 1, true), "the owned advisory switches to its actual server total")
    check(calls.confirm == 0, "owned quote event does not auto-confirm")
    card.craftBtn:GetScript("OnClick")()
    check(calls.confirm == 1 and calls.recordedBeforeCall,
        "owned third hardware click confirms only after storing an uncertain intent")
    fire("COMMODITY_PURCHASE_SUCCEEDED")
    check(owned.mailQty == 2 and not owned.readyToCraft,
        "owned purchase is credited only after success and waits for mail")
    local rebuilt = { ownedMaterials = true, outputItemID = 995002, avgMade = 1,
        shoppingList = { { itemID = 995001, name = "Owned material", requiredQty = 2 } } }
    addon:SyncTaskShoppingStep(rebuilt)
    check(rebuilt.mailQty == 2, "stored purchased-mail record is read by a rebuilt task")
    addon:HandleSlashCommand("mailchecked 995001")
    check(KwikCraftDB.pendingOwnedMail[addon:GetCharKey()][995001] ~= nil,
        "mail acknowledgement is refused while the purchased quantity is not in bags")
    addon.GetBagItemCount = function() return 2 end
    addon:SyncTaskShoppingStep(owned)
    check(owned.readyToCraft and owned.mailQty == 2,
        "bags can be craft-ready without proving the bought mail was collected")
    addon:RefreshDirectorUI()
    check(card.line2:GetText():find("Collect normally", 1, true), "mail step recommends the ordinary inbox")
    addon:ShowTaskCardTooltip(card)
    check(string.find(table.concat(tooltipLines, " | "), "/kcraft mailreviewed 995001", 1, true),
        "mail recovery command is fully available in the card tooltip")
    wipe(chatLog)
    addon:HandleSlashCommand("status")
    check(chatContains("/kcraft mailreviewed 995001"),
        "status exposes the pending-mail recovery command even without its original card")
    local economic = { targetItemID = 995001, maxUnitBuy = 10, needQty = 1,
        verifiedItemID = 995001, verifiedAt = serverNow, verifiedCheapQty = 1 }
    local priorQuotes = calls.quote
    check(not addon:ExecuteTaskCommodityPurchase(economic) and calls.quote == priorQuotes,
        "pending owned mail blocks duplicate purchases through economic tasks")
    addon:HandleSlashCommand("mailchecked 995001")
    addon:SyncTaskShoppingStep(owned)
    check(owned.readyToCraft and not owned.mailQty,
        "explicit mailbox acknowledgement clears the persisted block when materials are in bags")
    addon.GetBagItemCount = function() return 0 end
    addon:SyncTaskShoppingStep(owned)
    check(not owned.mailQty, "later bag consumption does not resurrect an old mail step")
    addon:RefreshDirectorUI()
    card.craftBtn:GetScript("OnClick")()
    fire("COMMODITY_SEARCH_RESULTS_UPDATED", 995001)
    card.craftBtn:GetScript("OnClick")()
    check(calls.quote == 2 and addon.pendingCommodityPurchase ~= nil,
        "second owned purchase fixture actually requests a quote before testing rejection")
    fire("COMMODITY_PRICE_UPDATED", 11, 22)
    check(addon.pendingCommodityPurchase == nil and calls.confirm == 1,
        "owned quote above the scanned ceiling is rejected without confirmation")
    _G.C_AuctionHouse, addon.GetBagItemCount, addon.activeTasks, addon.activeBucket = oldAH, oldBag, oldTasks, oldBucket
    addon:GetMarketData().prices[995001] = nil
    addon:RefreshDirectorUI()
end

do -- Verification belongs to exactly one active reagent.
    local oldBag = addon.GetBagItemCount
    addon.GetBagItemCount = function(_, id) return id == 994001 and 1 or 0 end
    local task = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, outputItemID = 994000,
        targetItemID = 994001, verifiedAt = serverNow, verifiedCheapQty = 100,
        shoppingList = { { itemID = 994001, name = "A", unitPrice = 10, maxUnitBuy = 20, requiredQty = 1 },
            { itemID = 994002, name = "B", unitPrice = 10, maxUnitBuy = 20, requiredQty = 1 } } }
    price(994002, 10); addon:GetMarketData().prices[994002].deepStockUnderTarget = 50
    addon:SyncTaskShoppingStep(task)
    check(task.targetItemID == 994002 and not task.verifiedAt and not task.verifiedCheapQty,
        "switching reagents invalidates the old verification and never substitutes cached depth")
    addon.GetBagItemCount = oldBag
    addon:GetMarketData().prices[994002] = nil
end

do -- Owned-material needs can change while the listing check or quote is pending.
    local oldBag, oldAH = addon.GetBagItemCount, C_AuctionHouse
    local bags, starts, confirms = 0, 0, 0
    addon.GetBagItemCount = function() return bags end
    _G.C_AuctionHouse = { GetNumCommoditySearchResults = function() return 1 end,
        GetCommoditySearchResultInfo = function() return { unitPrice = 10, quantity = 10 } end,
        StartCommoditiesPurchase = function(_, qty) starts = qty end,
        ConfirmCommoditiesPurchase = function() confirms = confirms + 1 end,
        CancelCommoditiesPurchase = function() end }
    local line = { itemID = 993001, requiredQty = 3 }
    local parent = { ownedMaterials = true, shoppingList = { line }, outputItemID = 993002, avgMade = 1 }
    local proxy = { ownedParent = parent, ownedLine = line, targetItemID = 993001,
        maxUnitBuy = 10, needQty = 3, verifiedCheapQty = 10, verifiedAt = serverNow, verifiedItemID = 993001 }
    addon:SyncTaskShoppingStep(parent)
    bags = 1
    check(addon:ExecuteTaskCommodityPurchase(proxy) and starts == 2,
        "owned quote quantity rechecks current bags")
    fire("COMMODITY_PRICE_UPDATED", 10, 20)
    bags = 2
    check(not addon:ExecuteTaskCommodityPurchase(proxy) and confirms == 0,
        "owned quote is not confirmed after bags reduce the remaining shortfall")
    addon:ResetPendingTransactions()
    addon.GetBagItemCount, _G.C_AuctionHouse = oldBag, oldAH
end

do -- A quoted purchase cannot confirm if the task's active item has changed.
    local oldAH = C_AuctionHouse
    local confirms = 0
    _G.C_AuctionHouse = { ConfirmCommoditiesPurchase = function() confirms = confirms + 1 end,
        CancelCommoditiesPurchase = function() end }
    local task = { targetItemID = 992002, needQty = 5 }
    addon.pendingCommodityPurchase = { task = task, itemID = 992001, qty = 1,
        maxUnitBuy = 10, quotedTotal = 10, quotedAt = serverNow, stage = "QUOTED" }
    check(not addon:ConfirmPendingCommodityPurchase() and confirms == 0,
        "a quote for a previous reagent is not confirmed for a changed task")
    addon:ResetPendingTransactions()
    _G.C_AuctionHouse = oldAH
end

do -- Verification cannot be reused after changing a task's item identifier.
    local oldAH = C_AuctionHouse
    local starts = 0
    _G.C_AuctionHouse = { GetNumCommoditySearchResults = function() return 0 end,
        StartCommoditiesPurchase = function() starts = starts + 1 end,
        ConfirmCommoditiesPurchase = function() end }
    local task = { targetItemID = 991002, verifiedItemID = 991001, verifiedAt = serverNow,
        verifiedCheapQty = 10, needQty = 1, maxUnitBuy = 10 }
    check(not addon:ExecuteTaskCommodityPurchase(task) and starts == 0,
        "verification for another item cannot authorize a quote")
    _G.C_AuctionHouse = oldAH
end

do -- Economic recommendations cannot authorize buys from assumed output yields.
    local char = KwikCraftDB.chars[ME]
    local previous, oldBag = char.professions.YieldGate, addon.GetBagItemCount
    addon.GetBagItemCount = function() return 0 end
    char.professions.YieldGate = { curRank = 75, maxRank = 75, recipes = {
        [992101] = { name = "Yield Gate", skillType = "trivial", avgMade = 1,
            reagents = { { itemID = 992102, name = "Input", count = 1 } } } } }
    price(992101, 100000); price(992102, 100)
    addon:EvaluateTasks()
    check(not findTask("Yield Gate"), "unverified yield cannot produce an economic craft or buy limit")
    char.professions.YieldGate.recipes[992101].yieldVerified = true
    addon:EvaluateTasks()
    check(findTask("Yield Gate") ~= nil, "verified fixed yield can support economic evaluation")
    char.professions.YieldGate, addon.GetBagItemCount = previous, oldBag
    addon:GetMarketData().prices[992101], addon:GetMarketData().prices[992102] = nil, nil
end

do -- Confirmed requests with an unknown outcome must not silently become safe to buy again.
    local oldAH, oldRecord = C_AuctionHouse, KwikCraftDB.uncertainPurchase
    local calls = 0
    _G.C_AuctionHouse = { GetNumCommoditySearchResults = function() return 1 end,
        GetCommoditySearchResultInfo = function() return { unitPrice = 10, quantity = 10 } end,
        StartCommoditiesPurchase = function() calls = calls + 1 end,
        ConfirmCommoditiesPurchase = function() end, CancelCommoditiesPurchase = function() end }
    local task = { targetItemID = 986001, targetItemName = "Uncertain material", maxUnitBuy = 10,
        verifiedItemID = 986001, verifiedAt = serverNow, verifiedCheapQty = 10, needQty = 1 }
    addon.pendingCommodityPurchase = { task = task, stage = "CONFIRMING", itemID = 986001,
        qty = 1, quotedTotal = 10, maxUnitBuy = 10, confirmedAt = serverNow }
    addon:ResetPendingTransactions("Timeout")
    check(KwikCraftDB.uncertainPurchase and KwikCraftDB.uncertainPurchase.itemID == 986001,
        "timeout preserves a durable uncertain purchase instead of forgetting it")
    local spentBefore = KwikCraftDB.ledger.spent
    fire("COMMODITY_PURCHASE_SUCCEEDED")
    check(KwikCraftDB.uncertainPurchase and KwikCraftDB.ledger.spent == spentBefore,
        "an uncorrelated late success cannot resolve uncertainty or invent ledger spend")
    check(not addon:ExecuteTaskCommodityPurchase(task) and calls == 0,
        "uncertain outcome blocks a new purchase even with verified stock")
    local itemCalls = 0
    C_AuctionHouse.GetNumItemSearchResults = function() return 1 end
    C_AuctionHouse.GetItemSearchResultInfo = function()
        return { auctionID = 88, quantity = 1, buyoutAmount = 10 }
    end
    C_AuctionHouse.PlaceBid = function() itemCalls = itemCalls + 1 end
    check(not addon:ExecuteItemBuyout(task) and itemCalls == 0,
        "direct item-buyout entry point cannot bypass uncertain-outcome block")
    local confirms = 0
    C_AuctionHouse.ConfirmCommoditiesPurchase = function() confirms = confirms + 1 end
    addon.pendingCommodityPurchase = { task = task, stage = "QUOTED", itemID = 986001,
        qty = 1, quotedTotal = 10, maxUnitBuy = 10 }
    check(not addon:ConfirmPendingCommodityPurchase() and confirms == 0,
        "direct quote confirmation cannot bypass an earlier uncertain outcome")
    addon.pendingCommodityPurchase = nil
    wipe(chatLog)
    addon:HandleSlashCommand("reconcile")
    check(KwikCraftDB.uncertainPurchase and chatContains("986001"),
        "reconciliation without explicit acknowledgement reports the unresolved item")
    addon:HandleSlashCommand("reconcile checked")
    check(not KwikCraftDB.uncertainPurchase and calls == 0,
        "explicit acknowledgement clears the block without recording or buying anything")
    _G.C_AuctionHouse, KwikCraftDB.uncertainPurchase = oldAH, oldRecord
end

do -- A target-pool scan must not replace tasks during a pending transaction.
    local oldAH, oldState, oldQueue = C_AuctionHouse, addon.currentState, addon.scanQueue
    local searches = 0
    _G.C_AuctionHouse = { SearchForItemKeys = function() searches = searches + 1 end }
    addon.currentState, addon.scanQueue = addon.STATES.SCAN_NEXT_BATCH, { { { itemID = 985001 } } }
    addon.pendingCommodityPurchase = { stage = "QUOTED", itemID = 985001, qty = 1, quotedTotal = 10 }
    check(not addon:TriggerNextBatchScan() and searches == 0 and #addon.scanQueue == 1,
        "scan button cannot start a scan while a purchase is pending")
    do
        local oldTasks, oldBucket = addon.activeTasks, addon.activeBucket
        local pendingTask = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Pending scan guard",
            targetItemID = 985001, maxUnitBuy = 10, needQty = 1, priorityScore = 1 }
        addon.activeTasks = { pendingTask }; addon:SetActiveBucket("CRAFT")
        local frame, card = addon.directorFrame, addon.directorFrame.cards[1]
        card.stage, frame.selectedTask = 2, pendingTask
        addon.pendingCommodityPurchase.task = pendingTask
        frame.actionBtn:GetScript("OnClick")()
        check(searches == 0 and card.stage == 2 and frame.selectedTask == pendingTask,
            "blocked scan click preserves the selected transaction card")
        addon.activeTasks, addon.activeBucket = oldTasks, oldBucket
    end
    addon.pendingCommodityPurchase = nil
    local inspectCalls = 0
    C_AuctionHouse.SendSearchQuery = function() inspectCalls = inspectCalls + 1 end
    addon.currentState = addon.STATES.SCANNING_BATCH
    check(not addon:InspectTaskCommodity({ targetItemID = 985001, maxUnitBuy = 10 }) and inspectCalls == 0,
        "a live listing inspection cannot displace an active scan")
    do
        local oldTasks, oldBucket = addon.activeTasks, addon.activeBucket
        local cardTask = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Scan guard card",
            targetItemID = 985001, targetItemName = "Material", maxUnitBuy = 10, needQty = 1, priorityScore = 1 }
        addon.activeTasks = { cardTask }; addon:SetActiveBucket("CRAFT")
        local card = addon.directorFrame.cards[1]
        card.craftBtn:GetScript("OnClick")()
        check(card.stage == 1 and addon.directorFrame.selectedTask ~= cardTask and inspectCalls == 0,
            "blocked inspection does not leave a card falsely selected")
        addon.activeTasks, addon.activeBucket = oldTasks, oldBucket
    end
    local buyCalls = 0
    C_AuctionHouse.StartCommoditiesPurchase = function() buyCalls = buyCalls + 1 end
    C_AuctionHouse.ConfirmCommoditiesPurchase = function() end
    C_AuctionHouse.GetNumCommoditySearchResults = function() return 1 end
    C_AuctionHouse.GetCommoditySearchResultInfo = function() return { unitPrice = 10, quantity = 10 } end
    local verified = { targetItemID = 985001, verifiedItemID = 985001, verifiedAt = serverNow,
        verifiedCheapQty = 10, needQty = 1, maxUnitBuy = 10 }
    check(not addon:ExecuteTaskCommodityPurchase(verified) and buyCalls == 0,
        "a previously verified task cannot request a quote during a scan")
    addon.activeInspectTask = { isVerifying = true }
    addon.activeInspectItemID = 985001
    fire("AUCTION_HOUSE_CLOSED")
    check(not addon.activeInspectTask and not addon.activeInspectItemID,
        "closing the auction house clears an unanswered inspection so scans can recover")
    fire("TEST_OPEN_FACTION")
    _G.C_AuctionHouse, addon.currentState, addon.scanQueue = oldAH, oldState, oldQueue
end

do -- Skipping the last unverified batch must still publish earlier successful scans.
    local oldTasks, oldQueue, oldBatch, oldState = addon.activeTasks, addon.scanQueue,
        addon.lastBatchItemIDs, addon.currentState
    local oldBag, oldSync = addon.GetBagItemCount, addon.SyncResaleHoldings
    local char = KwikCraftDB.chars[ME]
    local oldProf = char.professions.FinalSkip
    char.professions.FinalSkip = { curRank = 75, maxRank = 75, recipes = {
        [984001] = { name = "Final skip fixture", skillType = "trivial", avgMade = 1, yieldVerified = true,
            reagents = { { itemID = 984002, name = "Final material", count = 1 } } } } }
    addon.GetBagItemCount = function() return 0 end
    local synced = 0
    addon.SyncResaleHoldings = function() synced = synced + 1 end
    price(984001, 100000); price(984002, 100)
    addon.activeTasks, addon.scanQueue, addon.lastBatchItemIDs = {}, {}, { 984003 }
    addon.currentState, addon.scanUncertain = addon.STATES.SCANNING_BATCH, true
    addon.pendingPost = { marker = true }
    do
        local oldAH = C_AuctionHouse
        _G.C_AuctionHouse = { HasFullBrowseResults = function() return true end,
            GetBrowseResults = function() return { { itemKey = { itemID = 984003 },
                minPrice = 10, totalQuantity = 1 } } end }
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(addon.lastBatchItemIDs and not addon:GetMarketData().prices[984003] and synced == 0,
            "a scan reply cannot rebuild or replace task state while a transaction is pending")
        _G.C_AuctionHouse = oldAH
    end
    addon:HandleSlashCommand("skipscan")
    check(addon.lastBatchItemIDs and addon.pendingPost and synced == 0 and not findTask("Final skip fixture"),
        "final skip cannot rebuild or discard a batch while a transaction is pending")
    addon.pendingPost = nil
    addon:HandleSlashCommand("skipscan")
    check(addon.currentState == addon.STATES.TASKS_READY and findTask("Final skip fixture") and synced == 1
        and not addon:GetMarketData().prices[984003],
        "final skip evaluates earlier known prices without inventing skipped listings")
    addon.GetBagItemCount, addon.SyncResaleHoldings, char.professions.FinalSkip = oldBag, oldSync, oldProf
    addon.activeTasks, addon.scanQueue, addon.lastBatchItemIDs, addon.currentState =
        oldTasks, oldQueue, oldBatch, oldState
    addon:GetMarketData().prices[984001], addon:GetMarketData().prices[984002] = nil, nil
end

do -- A mail acknowledgement must not mistake pre-existing bag stock for the purchase.
    local key, oldBag, oldMail = addon:GetCharKey(), addon.GetBagItemCount, KwikCraftDB.pendingOwnedMail
    local oldState, oldInspect = addon.currentState, addon.activeInspectTask
    local quantity = 10
    addon.GetBagItemCount = function() return quantity end
    addon.currentState, addon.activeInspectTask = addon.STATES.TASKS_READY, nil
    KwikCraftDB.pendingOwnedMail = { [key] = { [984100] = { qty = 2, bagAtPurchase = 10 } } }
    addon:HandleSlashCommand("mailchecked 984100")
    check(KwikCraftDB.pendingOwnedMail[key][984100] ~= nil,
        "pre-existing bags cannot satisfy the purchased-mail acknowledgement threshold")
    quantity = 12
    addon.activeInspectTask = { isVerifying = true }
    addon:HandleSlashCommand("mailchecked 984100")
    addon:HandleSlashCommand("mailreviewed 984100")
    check(KwikCraftDB.pendingOwnedMail[key][984100] ~= nil,
        "mail acknowledgement cannot disturb a live listing inspection")
    addon.activeInspectTask = nil
    addon:HandleSlashCommand("mailchecked 984100")
    check(KwikCraftDB.pendingOwnedMail[key][984100] == nil,
        "the normal mail acknowledgement accepts the purchase-sized increase")
    KwikCraftDB.pendingOwnedMail[key][984100] = { qty = 2 }
    addon:HandleSlashCommand("mailchecked 984100")
    check(KwikCraftDB.pendingOwnedMail[key][984100] ~= nil,
        "a missing purchase baseline cannot be treated as zero")
    KwikCraftDB.pendingOwnedMail[key][984100] = { qty = 2, bagAtPurchase = 10 }
    quantity = 0
    addon:HandleSlashCommand("mailreviewed 984100")
    check(KwikCraftDB.pendingOwnedMail[key][984100] == nil,
        "explicit manual mail review provides recovery if materials moved or were consumed")
    addon.GetBagItemCount, KwikCraftDB.pendingOwnedMail = oldBag, oldMail
    addon.currentState, addon.activeInspectTask = oldState, oldInspect
end

do -- Sort only the Craft view by a comparable per-craft margin, with unknown last.
    local oldTasks, oldBucket, oldMargin = addon.activeTasks, addon.activeBucket, addon.GetCraftPrimaryMargin
    local high = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
        recipeName = "High owned", fixtureMargin = 500, priorityScore = 0 }
    local economic = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Economic",
        fixtureMargin = 300, priorityScore = 5000 }
    local loss = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
        recipeName = "Loss", fixtureMargin = -50, priorityScore = 0 }
    local zero = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
        recipeName = "Zero", fixtureMargin = 0, priorityScore = 0 }
    local unknown = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
        recipeName = "Unknown", priorityScore = 0 }
    addon.GetCraftPrimaryMargin = function(_, task) return task.fixtureMargin end
    addon.activeTasks = { economic, unknown, loss, high, zero }
    local chosen = addon:SelectDashboardTasks("CRAFT", 5)
    check(chosen[1] == high and chosen[2] == economic and chosen[3] == zero
        and chosen[4] == loss and chosen[5] == unknown,
        "Craft order compares per-craft margins, places losses after zero and unknown last")
    check(addon.activeTasks[1] == economic and addon.activeTasks[2] == unknown,
        "Craft-only sorting leaves global ranking and purse allocation order unchanged")
    local limited = addon:SelectDashboardTasks("CRAFT", 2)
    check(limited[1] == high and limited[2] == economic, "sorting occurs before the visible-card cap")
    high.fixtureMargin = 300
    chosen = addon:SelectDashboardTasks("CRAFT", 5)
    check(chosen[1] == economic and chosen[2] == high, "equal margins retain the global order")
    high.fixtureMargin = 500
    high.shoppingList, loss.shoppingList, zero.shoppingList, unknown.shoppingList = {}, {}, {}, {}
    addon:SetActiveBucket("CRAFT")
    check(addon.directorFrame.cards[1].task == high
        and string.find(addon.directorFrame.cards[1].headerRight:GetText(), "/craft", 1, true)
        and string.find(addon.directorFrame.cards[2].headerRight:GetText(), "/craft", 1, true),
        "both card types display the per-craft metric used for sorting")
    addon.activeTasks, addon.activeBucket, addon.GetCraftPrimaryMargin = oldTasks, oldBucket, oldMargin
end

do -- Comparable values are full replacement costs with strictly dated prices.
    local oldBag, oldVendor = addon.GetBagItemCount, addon.CONFIG.VENDOR_PRICES[989002]
    local bagOwned = 2
    addon.GetBagItemCount = function(_, id) return id == 989002 and bagOwned or 0 end
    addon.CONFIG.VENDOR_PRICES[989002] = 300
    price(989001, 1000); price(989002, 100)
    local owned = { ownedMaterials = true, outputItemID = 989001, avgMade = 1, yieldVerified = true,
        shoppingList = { { itemID = 989002, name = "Input", requiredQty = 2 } } }
    local economic = { outputItemID = 989001, avgMade = 1, yieldVerified = true,
        replacementReagents = { { itemID = 989002, count = 2 } }, netOutputValue = 950, totalReagentCost = 1 }
    check(addon:GetCraftPrimaryMargin(owned) == 750 and addon:GetCraftPrimaryMargin(economic) == 750,
        "owned and economic sort margins use the same full replacement cost")
    local _, _, materialCost, cashNeeded, usedVendor = addon:GetCraftPrimaryMargin(owned)
    check(materialCost == 200 and cashNeeded == 0 and usedVendor == false,
        "owned metric distinguishes input value, cash needed, and scan-only source")
    addon.CONFIG.VENDOR_PRICES[989002] = 50
    local cheaperMargin, _, cheaperCost, _, usedCheaperVendor = addon:GetCraftPrimaryMargin(owned)
    check(cheaperMargin == 850 and cheaperCost == 100 and usedCheaperVendor == true,
        "metric identifies a lower vendor replacement price when it is actually used")
    addon.CONFIG.VENDOR_PRICES[989002] = 300
    bagOwned = 0
    local _, _, replacement, missingCash = addon:GetCraftPrimaryMargin(owned)
    check(addon:GetCraftPrimaryMargin(owned) == 750 and replacement == 200 and missingCash == 200,
        "owned bag quantities change cash needed, never make inputs free")
    addon:SyncTaskShoppingStep(owned)
    owned.mailItemID = 989002
    addon:GetMarketData().prices[989002].timestamp = serverNow - 7200
    local ownedMargin, ownedAge, ownedCost, _, usedFallback = addon:GetCraftPrimaryMargin(owned)
    check(ownedMargin == 350 and ownedCost == 600 and ownedAge == 0 and usedFallback
        and addon:GetCraftPrimaryMargin(economic) == 350,
        "stale AH input uses the distinct vendor baseline for both card types, not the old AH price")
    do
        local oldTasks, oldBucket, oldAH, oldState = addon.activeTasks, addon.activeBucket,
            C_AuctionHouse, addon.currentState
        local searchCalls, buyCalls = 0, 0
        _G.C_AuctionHouse = { SendSearchQuery = function() searchCalls = searchCalls + 1 end,
            StartCommoditiesPurchase = function() buyCalls = buyCalls + 1 end,
            ConfirmCommoditiesPurchase = function() end,
            GetNumCommoditySearchResults = function() return 1 end,
            GetCommoditySearchResultInfo = function() return { unitPrice = 10, quantity = 10 } end }
        addon.currentState = addon.STATES.TASKS_READY
        owned.taskType, owned.recipeName, owned.priorityScore = addon.TASK_TYPES.OWNED_CRAFT, "Vendor fallback", 0
        addon.activeTasks = { owned }; addon:SetActiveBucket("CRAFT")
        local shown = addon.directorFrame.cards[1]
        check(shown.task == owned and shown.headerRight:GetText():find("/craft", 1, true)
            and not shown.headerRight:GetText():find("unknown", 1, true),
            "real Craft card displays the vendor-fallback estimate")
        check(shown.craftBtn:GetText() == "Find Mats", "stale AH data does not authorize buying from the card")
        shown:GetScript("OnEnter")(shown)
        local ownedTip = table.concat(tooltipLines, " | ")
        check(ownedTip:find("Why this card: you already own some or all of the materials.", 1, true)
            and ownedTip:find("Comparing replacement cost with the output ask may help.", 1, true)
            and ownedTip:find("vendor baseline", 1, true)
            and not ownedTip:find("Your auction mail", 1, true),
            "the selected owned Craft card explains its bag basis without mixing in the economic estimate")
        shown:GetScript("OnLeave")(shown)
        local direct = { ownedMaterials = true, targetItemID = 989002, targetItemName = "Input", needQty = 1,
            maxUnitBuy = 20, verifiedItemID = 989002, verifiedAt = serverNow, verifiedCheapQty = 10 }
        check(not addon:InspectTaskCommodity(direct) and searchCalls == 0,
            "otherwise-actionable owned material cannot bypass inspection guard")
        check(not addon:ExecuteTaskCommodityPurchase(direct) and buyCalls == 0,
            "otherwise-actionable owned material cannot bypass purchase guard")
        addon.activeTasks, addon.activeBucket, _G.C_AuctionHouse, addon.currentState =
            oldTasks, oldBucket, oldAH, oldState
        addon:RefreshDirectorUI()
    end
    local oldBucket = addon.activeBucket
    addon.activeBucket = "CRAFT"
    addon:ShowTaskCardTooltip({ task = owned })
    local tip = table.concat(tooltipLines, " | ")
    check(string.find(tip, "vendor baseline", 1, true)
        and string.find(tip, "availability", 1, true)
        and string.find(tip, "/kcraft mailreviewed 989002", 1, true),
        "vendor fallback tooltip discloses baseline availability and preserves mail recovery")
    addon.CONFIG.VENDOR_PRICES[989002] = nil
    addon:ShowTaskCardTooltip({ task = owned })
    tip = table.concat(tooltipLines, " | ")
    check(string.find(tip, "unknown", 1, true) and not string.find(tip, "Estimated primary-output margin", 1, true)
        and string.find(tip, "/kcraft mailreviewed 989002", 1, true),
        "stale non-vendor tooltip remains unknown and preserves mail recovery")
    addon.activeBucket = oldBucket
    check(addon:GetCraftPrimaryMargin(owned) == nil and addon:GetCraftPrimaryMargin(economic) == nil,
        "stale input without a valid vendor baseline remains unknown")
    addon.CONFIG.VENDOR_PRICES[989002] = 300
    price(989002, 100); addon:GetMarketData().prices[989001].timestamp = serverNow - 7200
    check(addon:GetCraftPrimaryMargin(owned) == nil and addon:GetCraftPrimaryMargin(economic) == nil,
        "a stale output makes both estimates unknown")
    price(989001, 1000); addon:GetMarketData().prices[989002] = nil; addon.CONFIG.VENDOR_PRICES[989002] = nil
    check(addon:GetCraftPrimaryMargin(owned) == nil and addon:GetCraftPrimaryMargin(economic) == nil,
        "missing direct input is unknown, not zero")
    price(989002, 100); economic.yieldVerified = false
    check(addon:GetCraftPrimaryMargin(economic) == nil, "unverified yield is unknown")
    economic.yieldVerified = true; addon:GetMarketData().prices[989002].timestamp = serverNow - 123
    local margin, age = addon:GetCraftPrimaryMargin(economic)
    check(margin == 750 and age == 123, "metric reports the oldest input or output scan age")
    addon:GetMarketData().prices[989001], addon:GetMarketData().prices[989002] = nil, nil
    addon.CONFIG.VENDOR_PRICES[989002], addon.GetBagItemCount = oldVendor, oldBag
end

do -- Exercise parity through the actual evaluator, not only synthetic task tables.
    local char, oldBag = KwikCraftDB.chars[ME], addon.GetBagItemCount
    local oldProf = char.professions.SortParity
    char.professions.SortParity = { curRank = 75, maxRank = 75, recipes = {
        [988001] = { name = "Sort parity", skillType = "trivial", avgMade = 1, yieldVerified = true,
            reagents = { { itemID = 988002, name = "Parity input", count = 2 } } } } }
    addon.GetBagItemCount = function(_, id) return id == 988002 and 1 or 0 end
    price(988001, 100000); price(988002, 100)
    addon:EvaluateTasks()
    local economic = findTask("Sort parity")
    check(economic and economic.ownedPlan and addon:GetCraftPrimaryMargin(economic) == 94800
        and addon:GetCraftPrimaryMargin(economic.ownedPlan) == 94800,
        "real economic and owned views share one replacement-cost margin")
    if economic and economic.ownedPlan then
        addon:GetMarketData().prices[988002].timestamp = serverNow - 7200
        check(addon:GetCraftPrimaryMargin(economic) == nil and addon:GetCraftPrimaryMargin(economic.ownedPlan) == nil,
            "both real views become unknown as a required scan ages out")
    end
    char.professions.SortParity, addon.GetBagItemCount = oldProf, oldBag
    addon:GetMarketData().prices[988001], addon:GetMarketData().prices[988002] = nil, nil
    addon:EvaluateTasks()
end

do -- Reordering when a price ages out cannot retarget a pending purchase.
    local oldTasks, oldBucket, oldBag = addon.activeTasks, addon.activeBucket, addon.GetBagItemCount
    local oldAH, oldMoney = C_AuctionHouse, GetMoney
    local confirmedID, confirmedQty
    _G.C_AuctionHouse = { ConfirmCommoditiesPurchase = function(id, qty) confirmedID, confirmedQty = id, qty end,
        CancelCommoditiesPurchase = function() end }
    _G.GetMoney = function() return 100000 end
    addon.GetBagItemCount = function() return 0 end
    price(987001, 1000); price(987002, 100); price(987003, 900); price(987004, 100)
    local first = { ownedMaterials = true, taskType = addon.TASK_TYPES.OWNED_CRAFT, recipeName = "First",
        outputItemID = 987001, yieldVerified = true, avgMade = 1, priorityScore = 0,
        shoppingList = { { itemID = 987002, name = "First mat", requiredQty = 1 } } }
    local second = { ownedMaterials = true, taskType = addon.TASK_TYPES.OWNED_CRAFT, recipeName = "Second",
        outputItemID = 987003, yieldVerified = true, avgMade = 1, priorityScore = 0,
        shoppingList = { { itemID = 987004, name = "Second mat", requiredQty = 1 } } }
    addon:SyncTaskShoppingStep(first); addon:SyncTaskShoppingStep(second)
    addon.activeTasks = { first, second }; addon:SetActiveBucket("CRAFT")
    local frame = addon.directorFrame
    local proxy = { ownedParent = first, ownedLine = first.shoppingList[1], targetItemID = 987002, needQty = 1 }
    first.ownedBuyProxy = proxy
    frame.cards[1].stage, frame.selectedTask = 2, first
    addon.pendingCommodityPurchase = { task = proxy, stage = "QUOTED", itemID = 987002,
        qty = 1, quotedTotal = 100, quotedAt = serverNow }
    addon:GetMarketData().prices[987002].timestamp = serverNow - 7200
    addon:RefreshDirectorUI()
    check(frame.cards[1].task == second and frame.cards[2].task == first and frame.cards[2].stage == 2
        and addon.pendingCommodityPurchase.task == proxy and proxy.ownedParent == first,
        "stale-price reorder preserves selected and pending task identity")
    frame.cards[2].craftBtn:GetScript("OnClick")()
    check(confirmedID == 987002 and confirmedQty == 1,
        "confirming the reordered card still targets its originally quoted material")
    fire("COMMODITY_PURCHASE_FAILED")
    addon.GetBagItemCount, addon.activeTasks, addon.activeBucket = oldBag, oldTasks, oldBucket
    _G.C_AuctionHouse, _G.GetMoney = oldAH, oldMoney
    for _, id in ipairs({ 987001, 987002, 987003, 987004 }) do addon:GetMarketData().prices[id] = nil end
    addon:ResetCardStages(nil)
    addon:RefreshDirectorUI()
end

do -- A purchase still in the mail must not block a different reagent on the same Craft card.
    local oldTasks, oldBucket, oldAH, oldBag, oldMail = addon.activeTasks, addon.activeBucket,
        C_AuctionHouse, addon.GetBagItemCount, KwikCraftDB.pendingOwnedMail
    local oldState, oldInspect, oldInspectID = addon.currentState, addon.activeInspectTask, addon.activeInspectItemID
    local first, second = 997991, 997992
    local firstStock = 40
    local searches, quotes, confirms = {}, {}, {}
    local bags = { [first] = 3 }
    addon.GetBagItemCount = function(_, id) return bags[id] or 0 end
    _G.C_AuctionHouse = {
        SendSearchQuery = function(key) searches[#searches + 1] = key.itemID end,
        GetNumCommoditySearchResults = function() return 1 end,
        HasFullCommoditySearchResults = function() return true end,
        GetCommoditySearchResultInfo = function(id)
            return { itemID = id, unitPrice = 10, quantity = id == first and firstStock or 40 }
        end,
        StartCommoditiesPurchase = function(id, qty) quotes[#quotes + 1] = { id, qty } end,
        ConfirmCommoditiesPurchase = function(id, qty) confirms[#confirms + 1] = { id, qty } end,
        CancelCommoditiesPurchase = function() end,
    }
    for _, kind in ipairs({ "economic", "owned", "partial" }) do
        wipe(searches); wipe(quotes); wipe(confirms)
        bags[first], bags[second] = kind == "economic" and 3 or 0, 0
        firstStock = kind == "partial" and 2 or 40
        KwikCraftDB.pendingOwnedMail = {}
        addon.currentState = addon.STATES.TASKS_READY
        price(first, 10); price(second, 10)
        local owned = kind == "owned"
        local task = {
            taskType = owned and addon.TASK_TYPES.OWNED_CRAFT or addon.TASK_TYPES.PROFIT_CRAFT,
            ownedMaterials = owned, recipeName = "Two materials (" .. kind .. ")", outputItemID = 997993,
            outputUnitPrice = 10000, avgMade = 1, priorityScore = 1000, batchCrafts = 1,
            shoppingList = {
                { itemID = first, name = "First material", requiredQty = 5, unitPrice = 10, maxUnitBuy = 10 },
                { itemID = second, name = "Second material", requiredQty = 3, unitPrice = 10, maxUnitBuy = 10 },
            },
        }
        addon:SyncTaskShoppingStep(task)
        addon.activeTasks = { task }
        addon:SetActiveBucket("CRAFT")
        local card = addon.directorFrame.cards[1]
        local function click() card.craftBtn:GetScript("OnClick")() end
        local need = math.min(5 - bags[first], firstStock)
        click(); fire("COMMODITY_SEARCH_RESULTS_UPDATED", first); click()
        check(searches[1] == first and quotes[1] and quotes[1][1] == first and quotes[1][2] == need,
            kind .. ": first quote covers only the first reagent shortage")
        fire("COMMODITY_PRICE_UPDATED", 10, need * 10); click(); fire("COMMODITY_PURCHASE_SUCCEEDED")
        check(card.details:IsShown() and card.ingredients[1].status:GetText() == "Mail: " .. need
            and card.ingredients[2].status:GetText():find("Need 3", 1, true),
            kind .. ": the grid distinguishes an outstanding delivery from the next ingredient")
        check(task.mailQty == need and #confirms == 1 and #searches == 1,
            kind .. ": first purchase waits in mail without automatically starting the next one")
        click(); fire("COMMODITY_SEARCH_RESULTS_UPDATED", second); click()
        check(searches[2] == second and quotes[2] and quotes[2][1] == second and quotes[2][2] == 3,
            kind .. ": Craft button can quote the second reagent before collecting the first")
        fire("COMMODITY_PRICE_UPDATED", 10, 30)
        check(#confirms == 1, kind .. ": second reagent still requires an explicit confirmation click")
        click(); fire("COMMODITY_PURCHASE_SUCCEEDED")
        check(confirms[2] and confirms[2][1] == second and card.craftBtn:GetText() == "Check Mail",
            kind .. ": after both purchases the Craft button directs the player to the mailbox")
        click()
        card:GetScript("OnClick")(card)
        check(not addon:DoNextStep() and not addon:ExecuteTaskCommodityPurchase(task)
            and #searches == 2 and #quotes == 2 and #confirms == 2,
            kind .. ": neither outstanding reagent can be bought again through another entry point")
        bags[first], bags[second] = bags[first] + need, 3
        fire("BAG_UPDATE", 0)
        addon:HandleSlashCommand("mailchecked " .. first)
        check(task.mailQty == 3, kind .. ": acknowledging one receipt does not clear the other")
        addon:HandleSlashCommand("mailchecked " .. second)
        if kind == "partial" then
            check(not task.mailQty and task.targetItemID == first and task.needQty == 3
                and card.craftBtn:GetText() == "Inspect",
                "partial: only the remaining shortage can be bought after pickup")
        else
            check(not task.mailQty and task.readyToCraft, kind .. ": Craft becomes ready after collection")
        end
        addon:ResetPendingTransactions()
    end
    local market = addon:GetMarketData()
    market.prices[first], market.prices[second] = nil, nil
    addon.activeTasks, addon.activeBucket, _G.C_AuctionHouse, addon.GetBagItemCount, KwikCraftDB.pendingOwnedMail =
        oldTasks, oldBucket, oldAH, oldBag, oldMail
    addon.currentState, addon.activeInspectTask, addon.activeInspectItemID = oldState, oldInspect, oldInspectID
    addon:RefreshDirectorUI()
end

do -- Soulbound (BoP / quest / account-bound) crafts are excluded from craft cards and AH target scans.
    local char = KwikCraftDB.chars[ME]
    local oldProf = char.professions.SoulboundTest
    local oldBag = addon.GetBagItemCount
    local oldInfo = _G.GetItemInfo
    local oldCItem = _G.C_Item
    local oldBindCache = KwikCraftDB.itemBind
    KwikCraftDB.itemBind = {}
    _G.C_Item = nil
    local bindByID = {
        [9149] = 1,   -- Philosopher's Stone (Bind on Pickup)
        [986001] = 2, -- Bind on Equip (auctionable)
        [986002] = 0, -- Unbound (auctionable)
        [986003] = 4, -- Quest item (un-auctionable)
        [986004] = 8, -- Account-bound (un-auctionable)
    }
    _G.GetItemInfo = function(id)
        if bindByID[id] ~= nil then
            return "Item " .. tostring(id), nil, 1, 1, 1, "Misc", "Misc", 1, "", "icon", 100, 0, 0, bindByID[id]
        end
        return nil
    end
    char.professions.SoulboundTest = {
        curRank = 225, maxRank = 300,
        recipes = {
            [9149] = { name = "Philosopher's Stone", skillType = "optimal", avgMade = 1, yieldVerified = true,
                reagents = { { itemID = 986010, name = "Iron Bar", count = 4 } } },
            [986001] = { name = "BoE Craft", skillType = "trivial", avgMade = 1, yieldVerified = true,
                reagents = { { itemID = 986010, name = "Iron Bar", count = 1 } } },
            [986002] = { name = "Unbound Craft", skillType = "trivial", avgMade = 1, yieldVerified = true,
                reagents = { { itemID = 986010, name = "Iron Bar", count = 1 } } },
            [986003] = { name = "Quest Craft", skillType = "optimal", avgMade = 1, yieldVerified = true,
                reagents = { { itemID = 986010, name = "Iron Bar", count = 1 } } },
            [986004] = { name = "Account Craft", skillType = "trivial", avgMade = 1, yieldVerified = true,
                reagents = { { itemID = 986010, name = "Iron Bar", count = 1 } } },
            [986005] = { name = "Cached BoP Craft", skillType = "trivial", avgMade = 1, yieldVerified = true,
                bindType = 1, reagents = { { itemID = 986010, name = "Iron Bar", count = 1 } } },
        },
    }
    addon.GetBagItemCount = function(_, id) return id == 986010 and 4 or 0 end
    price(9149, 200000); price(986001, 200000); price(986002, 200000)
    price(986003, 200000); price(986004, 200000); price(986005, 200000); price(986010, 100)
    addon:EvaluateTasks()
    check(findTask("Philosopher's Stone") == nil,
        "BoP craft (Philosopher's Stone) is excluded from both economic/skill-up and owned craft cards")
    check(findTask("Quest Craft") == nil and findTask("Account Craft") == nil,
        "quest and account-bound crafts are excluded from craft cards")
    check(findTask("Cached BoP Craft") == nil,
        "recipe-stored bindType excludes BoP craft even when GetItemInfo returns nil")
    check(findTask("BoE Craft") ~= nil and findTask("Unbound Craft") ~= nil,
        "BoE and unbound crafts remain eligible for craft cards")
    check((addon.taskDiagnostics and addon.taskDiagnostics.soulbound or 0) == 4,
        "taskDiagnostics records soulbound recipe exclusions")
    wipe(chatLog)
    addon:PrintTaskDiagnostics()
    check(chatContains("4 soulbound"), "PrintTaskDiagnostics reports soulbound blocker count")
    local sbPool = addon:BuildTargetItemPool()
    local sbInPool = {}
    for _, key in ipairs(sbPool) do sbInPool[key.itemID] = true end
    check(not sbInPool[9149] and not sbInPool[986003] and not sbInPool[986004] and not sbInPool[986005],
        "BuildTargetItemPool skips soulbound recipe outputs")
    check(sbInPool[986001] and sbInPool[986002] and sbInPool[986010],
        "BuildTargetItemPool keeps tradeable outputs and shared reagents")

    -- Late item-info load: uncached BoP output drops once GET_ITEM_INFO_RECEIVED resolves it.
    char.professions.SoulboundTest.recipes[986006] = {
        name = "Late BoP Craft", skillType = "trivial", avgMade = 1, yieldVerified = true,
        reagents = { { itemID = 986010, name = "Iron Bar", count = 1 } },
    }
    price(986006, 200000)
    addon:EvaluateTasks()
    check(findTask("Late BoP Craft") ~= nil and addon.pendingBindItemIDs and addon.pendingBindItemIDs[986006],
        "uncached output is tracked until item info arrives")
    bindByID[986006] = 1
    fire("GET_ITEM_INFO_RECEIVED", 986006, true)
    check(findTask("Late BoP Craft") == nil,
        "GET_ITEM_INFO_RECEIVED removes a craft card once its output loads as soulbound")

    char.professions.SoulboundTest = oldProf
    addon.GetBagItemCount, _G.GetItemInfo, _G.C_Item = oldBag, oldInfo, oldCItem
    KwikCraftDB.itemBind = oldBindCache
    local marketPrices = addon:GetMarketData().prices
    for _, id in ipairs({ 9149, 986001, 986002, 986003, 986004, 986005, 986006, 986010 }) do
        marketPrices[id] = nil
    end
    addon:EvaluateTasks()
end

---------------------------------------------------------------------------
-- Each visit has a scoped default; Ask retains the explicit market gate.
do
    local oldDB, oldAH = KwikCraftDB, C_AuctionHouse
    local id = 999071
    KwikCraftDB = { prices = { [id] = { minPrice = 777, timestamp = serverNow } },
        priceHistory = { [id] = { { price = 777, ts = serverNow } } } }
    addon:InitDB()
    local sawSearch, listed = 0, 0
    _G.C_AuctionHouse = {
        SearchForItemKeys = function() sawSearch = sawSearch + 1 end,
        HasFullBrowseResults = function() return true end,
        GetBrowseResults = function()
            return { { itemKey = addon:MakeItemKey(id), minPrice = listed, totalQuantity = 4 } }
        end,
    }
    fire("AUCTION_HOUSE_CLOSED")
    fire("AUCTION_HOUSE_SHOW")
    check(not addon:GetPriceInfo(id), "default visit cannot read unscoped legacy prices")
    local panel, record = addon.directorFrame, KwikCraftDB.chars[ME]
    local function click(b) b:GetScript("OnClick")(b) end
    check(addon:GetMarketKind() == "faction" and sawSearch == 0 and not panel.marketButtons[1]:IsShown(),
        "Faction is the default, with neither an automatic query nor a chooser")
    addon:HandleSlashCommand("config")
    local cfg = addon.configPanel
    check(cfg and cfg:IsShown() and panel.neutral and panel.neutral:IsShown(),
        "settings and the visit-only Blackwater check are discoverable")
    check(cfg.general and cfg.general:IsShown() and cfg.market and not cfg.market:IsShown(),
        "Settings opens a dedicated general page")
    if cfg.general then
        local oldGuide, oldAlts, oldDebug = record.guide, KwikCraftDB.includeAlts, KwikCraftDB.debug
        wipe(chatLog)
        click(cfg.guide)
        check(record.guide == not oldGuide and cfg.guide:GetText() == (record.guide and "On" or "Off"),
            "guide button updates the character and its label")
        click(cfg.guide)
        click(cfg.notices)
        check(record.quietSync and cfg.status:GetText():find("Saved") and #chatLog == 0,
            "disable routine notices with inline confirmation")
        click(cfg.close); addon:HandleSlashCommand("settings")
        check(cfg:IsShown() and cfg.notices:GetText() == "Off", "settings alias restores the saved character choice")
        click(cfg.notices)
        click(cfg.debug); check(KwikCraftDB.debug ~= oldDebug, "debug toggle uses existing account option")
        click(cfg.debug)
        local queue = addon.scanQueue
        addon.scanQueue = { { 1 } }
        click(cfg.alts)
        check(KwikCraftDB.includeAlts == oldAlts and #addon.scanQueue == 1 and cfg.status:GetText():find("Finish"),
            "settings preserve unfinished scan and explain why")
        addon.scanQueue = queue
        addon.pendingPost = { itemID = id }
        click(cfg.alts)
        check(KwikCraftDB.includeAlts == oldAlts, "settings do not replan during post")
        addon.pendingPost = nil
        local state, inspect = addon.currentState, addon.activeInspectTask
        addon.currentState = addon.STATES.SCANNING_BATCH
        click(cfg.alts); check(KwikCraftDB.includeAlts == oldAlts, "in-flight final batch keeps its task owners")
        addon.currentState, addon.activeInspectTask = state, { isVerifying = true }
        click(cfg.alts); check(KwikCraftDB.includeAlts == oldAlts, "listing request keeps its task owners")
        addon.activeInspectTask, panel.selectedTask = inspect, {}
        click(cfg.alts); check(KwikCraftDB.includeAlts == oldAlts, "selected offer remains stable")
        panel.selectedTask = nil
        KwikCraftDB.uncertainPurchase = {}
        click(cfg.alts); check(KwikCraftDB.includeAlts == oldAlts, "unknown purchase keeps task owners")
        KwikCraftDB.uncertainPurchase = nil
        click(cfg.alts)
        check(KwikCraftDB.includeAlts ~= oldAlts and sawSearch == 0, "cross-character toggle never scans")
        click(cfg.alts)
        click(cfg.pickups)
        check(addon.learnPanel:IsShown() and not cfg:IsShown(), "open pickups from Settings without stacking dialogs")
        click(panel.configBtn)
        check(not addon.learnPanel:IsShown() and cfg:IsShown(), "Settings dismisses recipe window")
        if cfg.performanceTab then click(cfg.performanceTab) end
        check(cfg.performance and cfg.performance:IsShown() and not cfg.general:IsShown()
            and not cfg.market:IsShown() and sawSearch == 0, "performance is a read-only third settings tab")
        click(cfg.marketTab)
        check(cfg.market:IsShown() and not cfg.general:IsShown(), "auction defaults and preview have their own page")
    end
    do -- Only synthetic prices here; test precedence even when the shipped file ages out.
        local books, realm, faction, region, bucket = addon.marketPreviews, GetRealmName, UnitFactionGroup,
            GetCurrentRegion, addon.activeBucket
        local book = { ts = serverNow - 7200, alliance = { [id] = 1250, [999072] = 180 },
            horde = { [id] = 990 }, blackwater = { [id] = 770 } }
        addon.marketPreviews = { ["us-pve"] = book, ["eu-rppvp"] = { ts = serverNow, alliance = { [id] = 17 } } }
        _G.GetRealmName = function() return "Forever" end
        _G.GetCurrentRegion = function() return 1 end
        _G.UnitFactionGroup = function() return "Alliance" end
        local function previewPrice() return addon.GetMarketPreview and addon:GetMarketPreview(id) end
        check(not previewPrice(), "unknown ruleset cannot silently default to PvE")
        _G.GetRealmName = function() return "CAMWOW US5 Realm 8 PvE" end
        check(previewPrice() == 1250, "numbered client label resolves only the region and explicit ruleset")
        _G.GetRealmName = function() return "CAMWOW US5 Realm 8 Hardcore" end
        check(not previewPrice(), "unsupported rulesets get no automatic reference")
        _G.GetRealmName = function() return "Forever" end
        if cfg and cfg.previewOptions then
            click(cfg.previewOptions["us-pve"])
            check(previewPrice() == 1250 and record.previewMarket == "us-pve", "character selects the sample market")
            _G.GetCurrentRegion = function() return 3 end
            check(not previewPrice(), "known region mismatch cannot show a different region's sample")
            click(cfg.previewOptions["eu-rppvp"])
            check(previewPrice() == 17, "EU RP-PvP is a separate book")
            _G.GetCurrentRegion = function() return 1 end
            click(cfg.previewOptions["us-pve"])
            _G.UnitFactionGroup = function() return "Horde" end
            check(previewPrice() == 990 and not addon:GetMarketPreview(999072),
                "missing Horde rows do not use Alliance")
            _G.UnitFactionGroup = function() return "Neutral" end
            check(not previewPrice(), "unknown faction gets no faction price")
            click(panel.neutral)
            check(previewPrice() == 770, "Blackwater is a distinct book independent of player faction")
            click(panel.neutral)
            _G.UnitFactionGroup = function() return "Alliance" end
            addon.activeBucket = "CRAFT"
            local task = { recipeName = "Test craft", outputItemID = id, ownedMaterials = true,
                taskType = addon.TASK_TYPES.OWNED_CRAFT, marketVisit = addon.auctionVisit, yieldVerified = true,
                avgMade = 1, shoppingList = { { itemID = 999072, requiredQty = 2, name = "Test herb" } } }
            local text = batchTip(task)
            check(text:find("12s 50c", 1, true) and text:find("1s 80c", 1, true)
                and text:find("2h", 1, true) and text:find("Data by Umbral Market", 1, true)
                and text:find("US PvE / Alliance", 1, true) and text:find("Scan", 1, true),
                "missing output and reagent get labeled aged unit estimates and a scan path")
            check(not text:find("Cash needed: unknown", 1, true) and text:find("Expand", 1, true),
                "unpriced hover directs users to bag counts instead of repeating unknown totals")
            check(not addon:GetCraftPrimaryMargin(task) and not addon:GetPriceInfo(id)
                and not addon:GetCachedMinPrice(id) and not addon:GetReferencePrice(id)
                and not text:find("Break-even", 1, true) and sawSearch == 0,
                "preview never prices a decision, seeds the history, or starts a scan")
            wipe(chatLog); addon:HandleSlashCommand("price " .. id)
            check(chatContains(addon:FormatGold(1250)) and chatContains("Data by Umbral Market"),
                "lookup also works without a Craft card")
            local prices = addon:GetMarketData().prices
            prices[id] = { timestamp = serverNow, minPrice = 0 }
            check(not previewPrice() and not batchTip(task):find("12s 50c", 1, true),
                "confirmed empty scan beats preview")
            prices[id].minPrice = 400
            check(not previewPrice() and not batchTip(task):find("12s 50c", 1, true),
                "fresh scans replace preview per item")
            check(batchTip(task):find("Output asking price: ", 1, true)
                and batchTip(task):find("1s 80c", 1, true),
                "a real output ask remains visible beside a missing material")
            addon.activeBucket = "ALL"
            task.ownedOutputAsking = 400
            check(batchTip(task):find("Output asking price: ", 1, true)
                and batchTip(task):find("1s 80c", 1, true), "All also preserves known asks alongside estimates")
            addon.activeBucket = "CRAFT"
            prices[id].timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS - 1
            check(not previewPrice(), "a more recent local observation still beats an older preview")
            prices[id] = nil
            book.ts = serverNow + 1; check(not previewPrice(), "future preview rejected")
            book.ts = serverNow - 7 * 86400; check(not previewPrice(), "preview expires at seven days")
            book.ts = serverNow - 7 * 86400 + 1; check(previewPrice() == 1250, "last second before expiry")
            _G.GetRealmName = function() return "CAMWOW US2 Realm 11 PvP" end
            check(not previewPrice(), "saved PvE choice cannot override a known PvP market")
            _G.GetRealmName = function() return "Forever" end
            click(cfg.previewOptions.off); check(not previewPrice(), "player can disable estimates")
            click(cfg.previewOptions.auto)
            check(not previewPrice() and not record.previewMarket, "Auto clears override")
            click(cfg.close)
        else check(false, "settings expose market preview controls") end
        addon.marketPreviews, _G.GetRealmName, _G.UnitFactionGroup, _G.GetCurrentRegion, addon.activeBucket =
            books, realm, faction, region, bucket
    end
    if cfg and panel.neutral then
        local initial = addon.auctionVisit
        click(panel.neutral)
        check(addon:GetMarketKind() == "blackwater" and addon.auctionVisit ~= initial
            and not addon:RequireAuctionMarket({ marketVisit = initial }) and sawSearch == 0,
            "checkbox changes house without querying and invalidates old cards")
        local chosen = addon.auctionVisit
        fire("AUCTION_HOUSE_SHOW")
        check(addon.auctionVisit == chosen, "duplicate AH show cannot reset the selected venue")
        click(panel.neutral)
        check(addon:GetMarketKind() == "faction", "uncheck Blackwater to return to Faction before scanning")
        addon.pendingPost = { itemID = id }
        click(panel.neutral)
        check(addon:GetMarketKind() == "faction", "pending operation refuses a checkbox switch")
        addon.pendingPost = nil
        click(cfg.options.blackwater)
        check(record.marketDefault == "blackwater" and addon:GetMarketKind() == "faction",
            "saved default never reassigns an open visit")
        fire("AUCTION_HOUSE_CLOSED"); fire("AUCTION_HOUSE_SHOW")
        check(addon:GetMarketKind() == "blackwater" and addon:GetMarketNetMultiplier() == 0.85,
            "Blackwater preference takes effect on next visit")
        click(cfg.options.ask); click(cfg.close)
        fire("AUCTION_HOUSE_CLOSED"); fire("AUCTION_HOUSE_SHOW")
        check(not cfg:IsShown() and not addon:GetMarketKind() and not panel.neutral:IsShown(),
            "Ask each visit restores explicit selection before any scans")
    end
    local marketMethod = type(addon.GetMarketData) == "function"
    check(marketMethod, "KwikCraft exposes a scoped market record for its price paths")
    if marketMethod then
        check(not addon:GetMarketKind() and not addon:TriggerNextBatchScan() and sawSearch == 0,
            "unknown market cannot issue a scan")
        check(not addon:ExecuteItemBuyout({ targetItemID = id }) and not addon:ConfirmPendingCommodityPurchase()
            and not addon:ExecuteTaskPost({ outputItemID = id }), "unknown market refuses direct transaction paths")
        local f = frames.KwikCraftMarketFactionButton
        check(f and f:IsShown(), "market selector is visible on an unlabelled visit")
        if f then f:GetScript("OnClick")() end
        check(not addon:GetPriceInfo(id), "choosing Faction does not adopt legacy prices")
        if cfg then
            click(panel.configBtn); if cfg.marketTab then click(cfg.marketTab) end
            click(cfg.options.faction); click(cfg.close)
            check(record.marketDefault == "faction", "Settings restores the character default")
        end
        local faction = addon:GetMarketData()
        addon:RecordPriceSample(id, 110, serverNow - 86400)
        listed = 100
        addon.scanQueue = { { addon:MakeItemKey(id) } }
        frames.KwikCraftScanButton:GetScript("OnClick")()
        check(not addon:SelectAuctionMarket("blackwater"), "an in-flight scan cannot change venue")
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(sawSearch == 1 and addon:GetPriceInfo(id).price == 100 and addon:GetMarketNetMultiplier() == 0.95,
            "Faction scan appears with the faction cut assumption")
        addon.pendingPost = { itemID = id, qty = 1, unitPrice = 100, deposit = 3, duration = 2, name = "Scoped resale" }
        fire("AUCTION_HOUSE_AUCTION_CREATED", 123456)
        check(faction.trackedPosts[123456].itemID == id and addon:GetDepositPerUnit(id) == 3,
            "a confirmed KwikCraft listing carries its auction ID and actual deposit in the Faction record")
        addon:AddResaleHolding(id, 1, 20, 12345, "Scoped resale")
        addon:HandleSlashCommand("market blackwater")
        check(addon:GetMarketData() == faction, "market choice stays locked after a completed scan")
        fire("AUCTION_HOUSE_CLOSED")
        fire("AUCTION_HOUSE_SHOW")
        addon:HandleSlashCommand("market blackwater")
        local neutral = addon:GetMarketData()
        check(not addon:GetPriceInfo(id) and not addon:GetReferencePrice(id),
            "Blackwater starts without Faction prices or history")
        local holding = findTask("Resell Scoped resale")
        check(holding and holding.marketPriceUnknown and holding.outputUnitPrice == 0,
            "held stock is visible in Blackwater without its earlier Faction resale target")
        _G.C_AuctionHouse.GetNumCommoditySearchResults = function() return 1 end
        _G.C_AuctionHouse.GetCommoditySearchResultInfo = function() return { unitPrice = 777, quantity = 4 } end
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", id)
        check(not neutral.prices[id], "a search event without a current KwikCraft inspection cannot pollute Blackwater")
        local previousCard = { targetItemID = id, marketVisit = { kind = "faction" } }
        wipe(chatLog)
        check(not addon:ExecuteTaskCommodityPurchase(previousCard) and chatContains("previous auction visit"),
            "an earlier visit's card is specifically rejected for wrong market context")
        check(addon.directorFrame.marketText and addon.directorFrame.marketText:GetText():find("Blackwater AH", 1, true)
            and addon.directorFrame.footer:GetText():find("15%", 1, true),
            "the panel shows its market and estimated cut")
        addon:RecordPriceSample(id, 210, serverNow - 86400)
        listed = 200
        addon.scanQueue = { { addon:MakeItemKey(id) } }
        frames.KwikCraftScanButton:GetScript("OnClick")()
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(sawSearch == 2 and addon:GetPriceInfo(id).price == 200 and addon:GetMarketNetMultiplier() == 0.85,
            "Blackwater scan appears with the Blackwater cut assumption")
        check(addon:GetDepositPerUnit(id) == nil, "Blackwater has neither Faction's actual nor assumed deposit")
        _G.C_AuctionHouse.GetOwnedAuctions = function() return {
            { auctionID = 123456, itemKey = { itemID = id }, quantity = 3, buyoutAmount = 1000 },
        } end
        fire("OWNED_AUCTIONS_UPDATED")
        check(not neutral.ownedAuctions[id], "an owned listing with no house attribution cannot influence Blackwater")
        fire("AUCTION_HOUSE_CLOSED")
        fire("AUCTION_HOUSE_SHOW")
        check(addon:GetMarketKind() == "faction", "neutral override lasts only this visit")
        addon:HandleSlashCommand("market faction")
        check(addon:GetPriceInfo(id).price == 100 and addon:GetReferencePrice(id).price == 110
            and neutral.priceHistory[id][1].price == 210 and KwikCraftDB.prices[id].minPrice == 777,
            "switching back preserves each market history and leaves legacy data intact")
        fire("OWNED_AUCTIONS_UPDATED")
        check(faction.ownedAuctions[id] and faction.ownedAuctions[id].auctionID == 123456,
            "the previous Faction listing can only influence the Faction visit")
        addon:HandleSlashCommand("clear")
        check(not addon:GetPriceInfo(id) and neutral.prices[id].minPrice == 200,
            "clearing Faction prices preserves Blackwater")
    end
    fire("AUCTION_HOUSE_CLOSED")
    KwikCraftDB, _G.C_AuctionHouse = oldDB, oldAH
end

do -- Mastercraft's own scan is useful context but its cache does not identify the auction house.
    local oldDB, oldRealm, oldFaction, oldGUID = MastercraftDB, GetRealmName, UnitFactionGroup, UnitGUID
    local oldBucket = addon.activeBucket
    local id = 997987
    local row = { p = 1250, t = serverNow - 120, n = 17 }
    local items = { [id] = row }
    _G.GetRealmName = function() return "CAMWOW US5 Realm 8 PvP" end
    _G.UnitFactionGroup = function() return "Horde" end
    _G.UnitGUID = function() return "Player-6950-00ABCD12" end
    _G.MastercraftDB = {
        pricesUnitFixed = true,
        prices = { ["us-pvp-Horde"] = { items = items }, ["us-pvp-Alliance"] = { items = { [id] = { p = 1 } } } },
    }
    local function lookup()
        return addon.GetMastercraftReference and addon:GetMastercraftReference(id)
    end
    local reference = lookup()
    check(reference and reference.price == 1250 and reference.age == 120,
        "Mastercraft reference reads its own dated unit price for the current server and faction")
    wipe(chatLog)
    addon:HandleSlashCommand("price " .. id)
    check(chatContains("Mastercraft reference") and chatContains("house unknown") and chatContains("2m"),
        "price command displays Mastercraft provenance, age and unknown venue")
    addon.activeBucket = "BUY"
    addon:ShowTaskCardTooltip({ task = { taskType = addon.TASK_TYPES.RESALE, targetItemID = id, outputItemID = id } })
    local tooltip = table.concat(tooltipLines, " | ")
    check(tooltip:find("Mastercraft reference", 1, true) and tooltip:find("house unknown", 1, true),
        "card hover labels an unscoped Mastercraft observation separately from actionable prices")
    addon.activeBucket = "CRAFT"
    addon:ShowTaskCardTooltip({ task = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
        ownedBuyLine = { itemID = id, name = "Fixture Reagent" }, outputItemID = id + 1 } })
    check(table.concat(tooltipLines, " | "):find("Fixture Reagent: Mastercraft reference", 1, true),
        "an owned-material plan shows the Mastercraft reference for its next reagent")
    check(not addon:GetPriceInfo(id) and not addon:GetCachedMinPrice(id) and not addon:GetReferencePrice(id),
        "Mastercraft-only data cannot become a KwikCraft scan, recommendation price, or resale history")
    check(row.p == 1250 and row.n == 17 and row.t == serverNow - 120,
        "KwikCraft does not alter the provider’s observation")
    _G.GetRealmName = function() return "" end
    check(not lookup(), "Mastercraft reference never guesses a server from existing books")
    MastercraftDB.serverBySid = { ["6950"] = "CAMWOW US5 Realm 4 PvP" }
    check(lookup() ~= nil, "an exact saved Mastercraft server ID resolves a blank client realm")
    _G.UnitFactionGroup = function() return "Neutral" end
    check(not lookup(), "unattributed faction does not fall back to another faction’s prices")
    _G.UnitFactionGroup = function() return "Horde" end
    row.gone, row.t = true, serverNow - 7200
    wipe(chatLog)
    addon:HandleSlashCommand("price " .. id)
    check(chatContains("last seen") and chatContains("not listed in Mastercraft's last check"),
        "old and absent Mastercraft records are shown as history, not current stock")
    row.t = serverNow + 60
    check(not lookup(), "Mastercraft reference refuses a future timestamp")
    row.p, row.t = math.huge, serverNow - 10
    check(not lookup(), "Mastercraft reference rejects a non-finite price")
    row.p = 1250
    MastercraftDB.pricesUnitFixed = false
    check(not lookup(), "Mastercraft reference refuses legacy books with unverified price units")
    _G.MastercraftDB = nil
    wipe(chatLog)
    addon:HandleSlashCommand("price " .. id)
    check(chatContains("No usable Mastercraft reference"), "Mastercraft is optional and an absent cache is explained")
    _G.MastercraftDB, _G.GetRealmName, _G.UnitFactionGroup, _G.UnitGUID = oldDB, oldRealm, oldFaction, oldGUID
    addon.activeBucket = oldBucket
end

do -- Normal inbox reads reconcile deliveries without taking anything or counting it as bags.
    local oldMail, tasks = KwikCraftDB.pendingOwnedMail, addon.activeTasks
    local count, header, item, invoice = GetInboxNumItems, GetInboxHeaderInfo, GetInboxItem, GetInboxInvoiceInfo
    local oldBag, oldItemCount = addon.GetBagItemCount, GetItemCount
    local oldMailAPI, oldTake = C_Mail, TakeInboxItem
    local id, bags, bank = 997978, 0, 0
    local loaded, total, quantity, unresolved = 0, 0, 0, false
    local mailCommandPending, takeCalls = false, 0
    _G.C_Mail = { IsCommandPending = function() return mailCommandPending end }
    _G.TakeInboxItem = function() takeCalls = takeCalls + 1 end
    _G.GetInboxNumItems = function() return loaded, total end
    _G.GetInboxHeaderInfo = function()
        return nil, nil, "Auction House", "Auction won: Fixture Ore", 0, 0, 30, 1
    end
    _G.GetInboxInvoiceInfo = function() return "buyer" end
    _G.GetInboxItem = function(_, slot)
        if slot == 2 and not unresolved then return "Fixture Ore", id, nil, quantity end
    end
    addon.GetBagItemCount = function(_, key) return key == id and bags or 0 end
    _G.GetItemCount = function(key, includeBank) return key == id and (bags + (includeBank and bank or 0)) or 0 end
    local deliveries = {}
    KwikCraftDB.pendingOwnedMail = { [addon:GetCharKey()] = deliveries }
    local line = { itemID = id, name = "Fixture Ore", requiredQty = 4, unitPrice = 100, maxUnitBuy = 100 }
    local task = { taskType = addon.TASK_TYPES.PROFIT_CRAFT, recipeName = "Mailbox Fixture",
        outputItemID = id + 1, avgMade = 1, shoppingList = { line } }
    addon.activeTasks = { task }
    addon:CreditPurchase(task, id, 4, 400, 0)
    fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
    check(deliveries[id] and not task.readyToCraft and not task.canBuyMaterial and line.haveQty == 0,
        "a confirmed but not yet observed delivery blocks repeat buying without crediting stock")
    loaded, total, quantity = 1, 1, 4
    fire("MAIL_INBOX_UPDATE")
    check(deliveries[id] and deliveries[id].seen and not task.readyToCraft,
        "normal opening observes auction attachments without making the material craft-ready")
    check(takeCalls == 0, "passive tracking never collects mail or calls the attachment pickup function")
    loaded, total = 0, 1
    fire("MAIL_INBOX_UPDATE")
    check(deliveries[id] ~= nil, "partial inbox cannot clear an observed delivery")
    loaded, total, unresolved = 1, 1, true
    fire("MAIL_INBOX_UPDATE")
    check(deliveries[id] ~= nil, "unresolved attachment slots cannot clear a delivery")
    unresolved, quantity = false, 2
    fire("MAIL_INBOX_UPDATE")
    check(deliveries[id] and deliveries[id].qty == 2, "normal partial pickup leaves the remainder in delivery state")
    loaded, total, bank, mailCommandPending = 0, 0, 4, true
    fire("MAIL_INBOX_UPDATE")
    check(deliveries[id] ~= nil, "a mailbox operation in flight cannot clear a delivery")
    mailCommandPending = false
    fire("MAIL_INBOX_UPDATE")
    check(not deliveries[id] and not task.mailQty and not task.readyToCraft and not task.canBuyMaterial
        and task.bankQty == 4 and addon:GetRemainingBuyCost(task) == 0,
        "normal pickup and banking clears delivery; bank stock blocks buying without making a craft ready")
    check(not addon:ExecuteTaskCommodityPurchase(task), "direct purchase path cannot buy a bank-blocked reagent")
    bank, bags = 0, 4
    fire("BAG_UPDATE", 0)
    check(task.readyToCraft and not task.bankQty, "moving bank stock to bags makes the craft ready")
    bags = 0
    fire("BAG_UPDATE", 0)
    check(task.canBuyMaterial and not task.mailQty, "using the ingredient does not resurrect its old delivery")
    task.profName, task.recipeID = "Fixture", 1
    local other = { ownedMaterials = true, recipeID = 2, profName = "Fixture", outputItemID = id + 2,
        recipeName = "Other", shoppingList = { { itemID = id, requiredQty = 4 } } }
    addon.activeTasks = { other, task }
    addon:CreditPurchase(task, id, 4, 400, 0)
    check(other.ownedBuyLine and other.ownedBuyLine.needQty == 4, "owned fallback cannot borrow another order")
    addon:CreditPurchase({ ownedParent = other }, id, 4, 400, 0)
    loaded, total, quantity = 1, 1, 8
    fire("MAIL_INBOX_UPDATE")
    quantity, bags = 5, 3
    fire("MAIL_INBOX_UPDATE")
    check(task.mailQty == 1 and other.mailQty == 4 and line.haveQty == 3 and not other.readyToCraft,
        "partial inbox pickup goes to the oldest order; reversed dashboard order has no effect")
    quantity, bags = 4, 4
    fire("MAIL_INBOX_UPDATE")
    check(task.readyToCraft and not task.mailQty and other.mailQty == 4 and not other.readyToCraft,
        "one fully delivered order does not make the second ready")
    loaded, total, bags = 0, 0, 8
    fire("MAIL_INBOX_UPDATE")
    check(not deliveries[id] and other.readyToCraft and line.haveQty == 4,
        "automatic reconciliation retires the exact last pending quantity")
    fire("MAIL_CLOSED")
    KwikCraftDB.pendingOwnedMail, addon.activeTasks = oldMail, tasks
    _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.GetInboxItem, _G.GetInboxInvoiceInfo = count, header, item, invoice
    addon.GetBagItemCount, _G.GetItemCount = oldBag, oldItemCount
    _G.C_Mail, _G.TakeInboxItem = oldMailAPI, oldTake
    addon:RefreshDirectorUI()
end

do -- A priced vendor ingredient remains a required but manual acquisition step.
    local oldTasks, oldBucket, oldAH = addon.activeTasks, addon.activeBucket, C_AuctionHouse
    local oldBag, oldState = addon.GetBagItemCount, addon.currentState
    local char = KwikCraftDB.chars[ME]
    local oldProf = char.professions.VendorFixture
    local out, ah, vial = 997970, 997971, 3371
    local stock, queries = { [ah] = 20 }, 0
    addon.GetBagItemCount = function(_, id) return stock[id] or 0 end
    _G.C_AuctionHouse = { SendSearchQuery = function() queries = queries + 1 end }
    addon.currentState = addon.STATES.TASKS_READY
    char.professions.VendorFixture = { curRank = 300, maxRank = 300, recipes = {
        [out] = { name = "Vendor Fixture", skillType = "trivial", avgMade = 1, yieldVerified = true,
            reagents = { { itemID = ah, name = "Fixture Herb", count = 1 },
                { itemID = vial, name = "Empty Vial", count = 2 } } },
    } }
    local prices = addon:GetMarketData().prices
    local oldVial = prices[vial]
    prices[vial] = nil
    price(out, 50000); price(ah, 100)
    addon:EvaluateTasks()
    local task = assert(findTask("Vendor Fixture"))
    addon.activeTasks = { task }
    addon:SetActiveBucket("CRAFT")
    addon.directorFrame:Show()
    local card = addon.directorFrame.cards[1]
    card:GetScript("OnClick")(card)
    check(card.ingredients and card.ingredients[2] and card.ingredients[2].status:GetText():find("Vendor", 1, true),
        "a missing vendor vial is not presented as an AH shortage")
    check(task.totalReagentCost == 108 and not task.readyToCraft,
        "a missing vendor-priced vial contributes to margin and blocks craft readiness")
    check(card.craftBtn:GetText() == "Vendor Mats" and not card.craftBtn.enabled
        and card.line1:GetText():find("Get from vendor:", 1, true)
        and card.line1:GetText():find(tostring(task.batchCrafts * 2) .. "x Empty Vial", 1, true),
        "the card shows the missing vial quantity and a manual vendor step")
    check(addon:GetRemainingBuyCost(task) == task.batchCrafts * 8,
        "vendor quantities still cost gold in batch planning")
    check(not addon:ExecuteTaskCraft(task), "the direct craft handler cannot start with vendor materials missing")
    card:GetScript("OnClick")(card)
    card.craftBtn:GetScript("OnClick")()
    check(not addon:DoNextStep() and queries == 0, "vendor-only shortage cannot trigger an auction search")
    stock[ah] = 0
    fire("BAG_UPDATE", 0)
    check(task.targetItemID == ah and card.craftBtn:GetText() == "Inspect"
        and card.line2:GetText():find("Vendor:", 1, true),
        "mixed shortage keeps AH action and surfaces the vendor errand")
    stock[ah], stock[vial] = 20, 20
    fire("BAG_UPDATE", 0)
    check(task.readyToCraft and not task.vendorLine, "bag pickup clears the vendor step without a new market scan")
    stock[vial] = 0
    price(vial, 3)
    addon:EvaluateTasks()
    local cheaper = assert(findTask("Vendor Fixture"))
    check(cheaper.totalReagentCost == 106 and cheaper.targetItemID == vial and cheaper.canBuyMaterial,
        "a cheaper fresh auction listing routes the vial through normal AH checks")
    prices[vial].timestamp = serverNow - 7200
    addon:EvaluateTasks()
    local stale = assert(findTask("Vendor Fixture"))
    check(stale.totalReagentCost == 108 and stale.vendorLine and not stale.canBuyMaterial,
        "a stale cheap listing cannot displace the configured vendor baseline")
    char.professions.VendorFixture.recipes[out].reagents = { { itemID = vial, name = "Empty Vial", count = 2 } }
    addon:EvaluateTasks()
    local allVendor = assert(findTask("Vendor Fixture"))
    check(not addon:InspectTaskCommodity(allVendor) and not addon:ExecuteTaskCommodityPurchase(allVendor)
        and queries == 0, "a vendor-only plan cannot directly inspect or quote its vendor item")
    local ownedFixture = { ownedMaterials = true, taskType = addon.TASK_TYPES.OWNED_CRAFT,
        outputItemID = out, shoppingList = { { itemID = vial, name = "Empty Vial", requiredQty = 2 } } }
    addon:SyncTaskShoppingStep(ownedFixture)
    check(ownedFixture.vendorLine and ownedFixture.cashNeeded == 8 and not ownedFixture.ownedBuyLine,
        "owned-material cards also budget the vial without an auction action")
    price(vial, 3)
    addon:SyncTaskShoppingStep(ownedFixture)
    check(not ownedFixture.vendorLine and ownedFixture.cashNeeded == 6 and ownedFixture.ownedBuyLine,
        "owned-material cards use the same cheaper fresh AH policy")
    prices[out], prices[ah], prices[vial], char.professions.VendorFixture = nil, nil, oldVial, oldProf
    addon.activeTasks, addon.activeBucket, _G.C_AuctionHouse = oldTasks, oldBucket, oldAH
    addon.GetBagItemCount, addon.currentState = oldBag, oldState
    addon:RefreshDirectorUI()
end

-- Keep the large guide fixture in its own Lua 5.1 local scope.
local function checkCraftGuide()
    local db, visit, state, bucket = KwikCraftDB, addon.auctionVisit, addon.currentState, addon.activeBucket
    local oldAH, queue, more, uncertain = C_AuctionHouse, addon.scanQueue, addon.scanNeedsMore, addon.scanUncertain
    local f, calls, oldBag = addon.directorFrame, 0, addon.GetBagItemCount
    addon.GetBagItemCount = function() return 0 end
    local g = f.guide
    local function count() calls = calls + 1 end
    _G.C_AuctionHouse = { SearchForItemKeys = count, SendSearchQuery = count, StartCommoditiesPurchase = count,
        PlaceBid = count, ConfirmCommoditiesPurchase = count, RequestMoreBrowseResults = count }
    KwikCraftDB = { chars = { [ME] = { guide = true, professions = { Alchemy = { recipes = {
        [997965] = { name = "Trial Oil", avgMade = 1, yieldVerified = true, skillType = "trivial",
            reagents = { { itemID = 997966, count = 1, name = "Trial Herb" } } },
    } } } } } }
    addon.scanQueue, addon.auctionVisit = {}, {}
    addon:SetActiveBucket("ALL")
    f.marketButtons[1]:GetScript("OnClick")(f.marketButtons[1])
    check(g:IsShown() and g.body:GetText():find("Scan Target Pool") and g.tip:GetText():find("Buy"),
        "first scoped scan names the real control and the purchase boundary")
    check(g.scan and g.scan:IsShown() and g.scan.enabled, "learned-only scan is in reach without opening Tools")
    do
        local oldBooks, oldFaction, oldRegion = addon.marketPreviews, UnitFactionGroup, GetCurrentRegion
        local owner = KwikCraftDB.chars[addon:GetCharKey()]
        owner.previewMarket = "us-pve"
        _G.UnitFactionGroup = function() return "Alliance" end
        _G.GetCurrentRegion = function() return 1 end
        addon.marketPreviews = { ["us-pve"] = { ts = serverNow - 60,
            alliance = { [997965] = 500000, [997966] = 2 } } }
        check(addon:GetMarketPreview(997965) == 500000 and addon:GetMarketPreview(997966) == 2
            and addon:GetPricedItemCount() == 0, "full preview coverage still counts as zero scanned items")
        local firstQuery, previous = nil, addon.lastBatchItemIDs
        C_AuctionHouse.SearchForItemKeys = function(keys) firstQuery = keys end
        KwikCraftDB.watchlist[997967] = true
        addon:SetLedgerGuide(false)
        addon:SetState(addon.STATES.TASKS_READY)
        check(not g:IsShown() and g.scan:IsShown() and g.scan.enabled and not f.actionBtn:IsShown()
            and g.scan:GetText() == "Scan recipes" and not firstQuery,
            "returning crafter gets a visible first scan without enabling guide or submitting a query")
        f.toolsBtn:GetScript("OnClick")(f.toolsBtn)
        check(f.actionBtn:IsShown() and f.gapsBtn.enabled and not g.scan:IsShown(),
            "Tools retains both the full pool and gap scan when the guide is off")
        f.toolsBtn:GetScript("OnClick")(f.toolsBtn)
        g.scan:GetScript("OnClick")(g.scan)
        check(f.actionBtn:IsShown() and not g.scan:IsShown(), "batch controls replace the header shortcut")
        addon:SetLedgerGuide(true)
        check(firstQuery and #firstQuery == 2 and firstQuery[1].itemID == 997965
            and firstQuery[2].itemID == 997966 and not g.scan:IsShown(),
            "one explicit scan requests only learned output and reagent, no watchlist")
        C_AuctionHouse.GetBrowseResults = function() return {
            { itemKey = { itemID = 997965 }, totalQuantity = 2, minPrice = 100 },
            { itemKey = { itemID = 997966 }, totalQuantity = 2, minPrice = 200 } } end
        C_AuctionHouse.HasFullBrowseResults = function() return true end
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(not addon:GetMarketPreview(997965) and not addon:GetMarketPreview(997966)
            and addon:GetPriceInfo(997965).price == 100 and addon:GetPriceInfo(997966).price == 200,
            "real scan replaces both estimates even when it reverses apparent profitability")
        owner.previewMarket = nil
        addon.marketPreviews, _G.UnitFactionGroup, _G.GetCurrentRegion = oldBooks, oldFaction, oldRegion
        check(g.title:GetText():find("Craft") and not g.scan:IsShown() and not f.expandedTask,
            "real browse event ends the short scan at a decision, not a trade")
        addon.lastBatchItemIDs = previous
        C_AuctionHouse.SearchForItemKeys = count
    end
    addon.scanNeedsMore = true
    addon:SetState(addon.STATES.SCANNING_BATCH)
    check(g.body:GetText():find("Load More Results"), "partial scan follows the load-more control")
    addon.scanNeedsMore, addon.scanUncertain = nil, true
    addon:RefreshDirectorUI()
    check(g.body:GetText():find("Retry Unverified Batch") and g.tip:GetText():find("skipscan"),
        "unverified results don't claim an empty market")
    addon.scanUncertain, addon.scanQueue = nil, { {} }
    addon:SetState(addon.STATES.SCAN_NEXT_BATCH)
    check(g.body:GetText():find("Scan Next Batch", 1, true), "continue a manual scan")
    addon.scanQueue = {}
    price(997965, 100); price(997966, 200)
    addon:EvaluateTasks(); addon:SetState(addon.STATES.TASKS_READY)
    check(g.title:GetText():find("Craft") and f.emptyText:GetText():find("thresholds"),
        "no offer: All explains the actual threshold instead of a pointless rescan")
    price(997965, 50000)
    addon:EvaluateTasks()
    check(g.body:GetText():find("Hover") and g.title:GetText():find("Craft"), "mixed queue points to Craft")
    local craft = f.bucketTabs.CRAFT
    craft:GetScript("OnClick")(craft)
    check(g.title:GetText():find("Trial Oil") and g.tip:GetText():find("deposit"),
        "Craft opens a named example with a deposit caveat")
    do
        check(g.tip:GetText():find("[Bb]atch") and g.tip:GetText():find("deposit"),
            "one craft is not a promise of the same return across a batch")
        check(g.math:IsShown() and g.net:GetText() == "4g 73s" and g.cost:GetText() == "2s"
            and g.sale:GetText() == "4g 75s", "guide shows exactly the sort calculation, not a batch")
        local plan = f.cards[1].task
        local function capitalChecks() -- Two direct batches, each spending the same stack independently.
            local tasks, bags, oldCount, wallet, reserve = addon.activeTasks, addon.GetBagItemCount,
                _G.GetItemCount, _G.GetMoney, addon.CONFIG.GOLD_RESERVE
            local ore, flux, gem, ingot, ring = 998901, 998902, 998903, 998904, 998905
            local oreBags, bank = 20, 0
            addon.GetBagItemCount = function(_, id) return id == ore and oreBags or 0 end
            _G.GetItemCount = function(id, include) return id == ore and oreBags + (include and bank or 0) or 0 end
            _G.GetMoney = function() return 5000000 end
            addon.CONFIG.GOLD_RESERVE = 3000000
            price(ore, 30000); price(flux, 200000); price(gem, 500000)
            price(ingot, 1600000); price(ring, 1800000)
            local function batch(id, name, other, profit)
                return { recipeName = name, taskType = addon.TASK_TYPES.PROFIT_CRAFT, ownerCharKey = ME,
                    recipeID = id + 1, profName = "Smith", outputItemID = id, avgMade = 1, yieldVerified = true,
                    marketVisit = addon.auctionVisit, batchCrafts = 1, batchNetProfit = profit, priorityScore = 0,
                    shoppingList = { { itemID = ore, name = "Ore", requiredQty = 20, count = 20 },
                        { itemID = other, name = "Other", requiredQty = 1, count = 1 } } }
            end
            local a, b = batch(ingot, "Ingot", flux, 720000), batch(ring, "Ring", gem, 610000)
            a.replacementReagents, b.replacementReagents = a.shoppingList, b.shoppingList
            local buy = { taskType = addon.TASK_TYPES.RESALE, targetUnitPrice = 1200000, needQty = 1 }
            addon.activeTasks = { b, a, buy }
            addon:RefreshDirectorUI()
            check(f.stats.net:GetText():find("+72g", 1, true),
                "header never adds competing estimates that both claim the same ore")
            local function compare()
                return addon:GetCraftCapital(a, f.capitalOrder, f.capitalPurse)
            end
            local comparison = compare()
            check(comparison.free == 800000 and comparison.first.cash == 200000 and comparison.other.cash == 500000
                and comparison.first.margin == 720000 and comparison.other.margin == 610000,
                "leave reserve and Buy intact, value held stock for margin but not for cash")
            check(comparison.both.cash == 1300000 and comparison.both.extra == 600000
                and comparison.both.shared == "Ore" and comparison.both.double == 20,
                "both batches consume the same ore once and reveal the extra 60g")
            check(addon.activeTasks[1] == b and not a.overBudget and not b.overBudget and addon.purse.free == 800000,
                "comparing neither reserves extra money nor changes the execution order")
            local market = addon:GetMarketData()
            local scan = market.prices[ore]
            scan.matchedBrowseBatch, scan.totalQuantity = true, 4
            oreBags = 34
            local short = compare().both
            check(short.short and short.short.need == 6 and short.short.listed == 4 and short.cash == nil,
                "when combined needs exceed all listings, suppress the combined price")
            scan.matchedBrowseBatch = nil
            check(compare().both.cash == 880000, "unscoped quantity is not depth at the minimum")
            oreBags, bank = 20, 10
            check(not compare().both, "a shared bank stack only needed for the pair blocks joint pricing")
            bank = 0
            KwikCraftDB.pendingOwnedMail = { [ME] = { [ore] = { qty = 20 } } }
            check(not compare().both, "don't suggest replacing a stack already on the way")
            KwikCraftDB.pendingOwnedMail = nil
            oreBags = 0
            check(compare().both.cash == 1900000 and compare().both.extra == 0,
                "a common reagent with no held stock does not create a fictitious overlap penalty")
            oreBags = 20
            a.batchCrafts, a.shoppingList[1].requiredQty, a.shoppingList[2].requiredQty = 2, 40, 2
            check(compare().first.cash == 1000000 and compare().first.margin == 1440000,
                "compare the full cards, not just one cast")
            a.batchCrafts, a.shoppingList[1].requiredQty, a.shoppingList[2].requiredQty = 1, 20, 1
            b.isAltTask = true
            check(not compare().other, "do not allocate another crafter's stock")
            b.isAltTask, b.limitedUse = nil, true
            check(not compare().other, "exclude shared cooldown risk")
            b.limitedUse, b.preCrafts = nil, {}
            check(not compare().other, "no intermediate expansion in cash comparisons")
            b.preCrafts = nil
            market.prices[ring].timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS - 1
            check(not compare().other, "a stale alternative cannot influence the pair")
            market.prices[ring].timestamp = serverNow
            market.prices[ingot].timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS - 1
            check(not compare(), "the primary must have fresh prices too")
            market.prices[ingot].timestamp = serverNow
            local visitNow = addon.auctionVisit
            addon.auctionVisit = { kind = "faction" }
            check(not compare(), "no prior-visit batch in the same house")
            addon.auctionVisit = visitNow
            _G.GetMoney = function() return 4000000 end
            check(not compare(), "purse must belong to the same gold snapshot")
            _G.GetMoney = function() return 5000000 end
            addon:SetState(addon.STATES.SCANNING_BATCH)
            check(not compare(), "scanning cannot produce a budget")
            addon:SetState(addon.STATES.TASKS_READY)
            local ctrl, shift, down, showReceipt = _G.IsControlKeyDown, _G.IsShiftKeyDown, false, false
            _G.IsControlKeyDown = function() return down end
            _G.IsShiftKeyDown = function() return showReceipt end
            local card = f.cards[1]
            local function tooltip() return table.concat(tooltipLines, " | ") end
            local function enter() card:GetScript("OnEnter")(card); return tooltip() end
            local beforeCalls = calls
            check(enter():find("Ctrl") and card.task == a, "normal Craft hover teaches the budget shortcut")
            down = true
            fire("MODIFIER_STATE_CHANGED", "LCTRL", 1)
            local budget = tooltip()
            check(budget:find("80g") and budget:find("Ring") and budget:find("Ore") and budget:find("60g")
                and budget:find("at least 130g") and budget:find("short by at least 50g"),
                "Ctrl reveals why two individually affordable batches compete for cash")
            check(budget:find("72g") and budget:find("61g") and budget:find("before deposits")
                and budget:find("14d") and budget:find("quotes") and not budget:find("Consider"),
                "shows margins with sale evidence and quote caveats, not a trade verdict")
            local key = addon:CraftReceiptKey(ME, a.profName, ingot, a.recipeID)
            local char = KwikCraftDB.chars[ME]
            char.profit = { version = 1, rows = {}, posts = {
                [123] = { id = ingot, time = serverNow, market = "faction", source = "craft",
                    recipe = key, qty = 3, cost = 250000 } } }
            local openText = enter()
            check(openText:find("Unresolved: 3") and openText:find("25g") and openText:find("80g"),
                "show tied-up output cost separately, never deduct it from current cash")
            char.profit = nil
            addon.CONFIG.VENDOR_PRICES[ore] = 20000
            check(enter():find("Vendor stock") and tooltip():find("at least 110g"),
                "a shared vendor floor needs a stock warning even when either batch alone uses bags")
            addon.CONFIG.VENDOR_PRICES[ore] = nil
            local oldMoney = _G.GetMoney
            _G.GetMoney = function() return nil end
            addon:RefreshDirectorUI()
            check(not compare(), "an unavailable wallet is not a verified zero")
            _G.GetMoney = oldMoney
            addon:RefreshDirectorUI()
            local other = b.shoppingList[2]
            other.itemID = flux
            addon.GetBagItemCount = function(_, id) return id == ore and 20 or id == flux and 1 or 0 end
            local pair = compare().both
            check(pair.conflicts == 2 and pair.extra == 800000 and pair.shared == nil,
                "a second overlap contributes to the total without misattributing its cost to ore")
            other.itemID = gem
            addon.GetBagItemCount = function(_, id) return id == ore and oreBags or 0 end
            local prior = addon.CONFIG.COOLDOWN_RECIPES[ring]
            addon.CONFIG.COOLDOWN_RECIPES[ring] = true
            b.ownedMaterials = true
            check(not compare().other, "owned fallback cannot bypass a known cooldown")
            b.ownedMaterials, addon.CONFIG.COOLDOWN_RECIPES[ring] = nil, prior
            local active = f.capitalOrder
            local c = batch(998910, "Third", gem, 300000)
            c.replacementReagents = c.shoppingList
            price(c.outputItemID, 1500000)
            f.capitalOrder = { {task = a, margin = 720000}, {task = b, margin = 610000},
                {task = c, margin = 325000} }
            check(compare().other.task == b, "take the first comparable card in Craft order")
            b.shoppingList[1].itemID, b.shoppingList[1].count, b.shoppingList[1].requiredQty = flux, 1, 1
            check(compare().other.task == b, "any shared input counts, not just the first slot")
            b.shoppingList[1].itemID = gem
            check(compare().other.task == c, "a higher-ranked unrelated craft is not the alternative")
            b.shoppingList[1].itemID, b.shoppingList[1].count, b.shoppingList[1].requiredQty = ore, 20, 20
            f.capitalOrder, market.prices[c.outputItemID] = active, nil
            b.batchNetProfit = -1
            check(not compare().other, "a losing planned batch cannot be highlighted as a positive alternative")
            b.batchNetProfit = 610000
            KwikCraftDB.uncertainPurchase = true
            check(not compare() and enter():find("reconcile"), "budget mode never displaces a pending warning")
            KwikCraftDB.uncertainPurchase = nil
            showReceipt = true
            fire("MODIFIER_STATE_CHANGED", "RSHIFT", 1)
            check(tooltip():find("Receipt") and not tooltip():find("Both:"), "Shift keeps receipt priority")
            showReceipt = false
            oreBags, scan.matchedBrowseBatch, scan.totalQuantity = 34, true, 4
            local blocked = enter()
            check(blocked:find("4 listed") and blocked:find("need 6") and not blocked:find("88g"),
                "thin joint supply replaces the total with the actual gap")
            oreBags, scan.matchedBrowseBatch, scan.totalQuantity = 40, nil, 100
            market.ownedAuctions[ring] = { quantity = 2, liveQty = 2 }
            local day = math.floor(serverNow / 86400)
            KwikCraftDB.sales = { [ring] = { days = { { day = day, sold = 1, expired = 6 } } } }
            local plenty = enter()
            check(plenty:find("at least 70g") and plenty:find("2 listed") and plenty:find("1 sold")
                and plenty:find("6 expired") and not plenty:find("fits"),
                "enough at the lowest asks is not a fill; show existing stock and recent evidence")
            market.ownedAuctions[ring], KwikCraftDB.sales = nil, nil
            market.prices[ring].timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS
            enter()
            local expire = f:GetScript("OnUpdate")
            serverNow = serverNow + 1
            if expire then expire(f, 1.1) end
            check(not tooltipShown, "comparison expires with the older of the two cards")
            serverNow = serverNow - 1
            market.prices[ring].timestamp = serverNow
            enter(); down = false; fire("MODIFIER_STATE_CHANGED", "RCTRL", 0)
            check(tooltip():find("Break-even", 1, true) and not tooltip():find("Both:") and calls == beforeCalls,
                "Ctrl release restores one craft without a search or purchase")
            card:GetScript("OnLeave")(card)
            _G.IsControlKeyDown, _G.IsShiftKeyDown = ctrl, shift
            addon.activeTasks, addon.GetBagItemCount, _G.GetItemCount = tasks, bags, oldCount
            _G.GetMoney, addon.CONFIG.GOLD_RESERVE = wallet, reserve
            for _, id in ipairs({ ore, flux, gem, ingot, ring }) do addon:GetMarketData().prices[id] = nil end
            addon:RefreshDirectorUI()
        end
        capitalChecks()
        local function visibleDecision(i)
            local strip = f.cards[i or 1].decision
            return strip and strip:IsShown() and strip.label:GetText() or ""
        end
        local function decision() addon:RefreshDirectorUI(); return g.verdict:GetText() end
        local day = math.floor(serverNow / 86400)
        local outcomes = { sold = 20, expired = 0, days = {} }
        KwikCraftDB.sales = { [997965] = outcomes }
        check(decision():find("Caution: too little recent mail"), "old sales cannot boost confidence")
        check(visibleDecision():find("Test small", 1, true), "first Craft row explains limited sales before hover")
        outcomes.days[1] = { day = day, sold = 4, expired = 0 }
        check(decision():find("too little"), "thin personal history is not strong evidence")
        outcomes.days[1] = { day = day, sold = 2, expired = 3 }
        check(decision():find("Caution") and g.verdict:GetText():find("3 expired"),
            "weak recent results temper a large margin")
        outcomes.days[1] = { day = day, sold = 7, expired = 3 }
        check(decision():find("Consider") and g.verdict:GetText():find("7 sold")
            and g.verdict:GetText():find("all houses"), "margin and recent personal evidence support consideration")
        local reagent = addon:GetMarketData().prices[997966]
        check(visibleDecision():find("7 sold") and visibleDecision():find("3 expired"),
            "row includes recent personal evidence")
        plan.outOfReach = true
        addon:RefreshDirectorUI()
        check(visibleDecision() == "", "unaffordable hidden task leaves no verdict")
        plan.bankQty = 1
        addon:RefreshDirectorUI()
        check(visibleDecision():find("gold") and not visibleDecision():find("Consider"),
            "strong mail must not suggest a batch the player cannot afford")
        plan.outOfReach, plan.bankQty = nil, nil
        local line = plan.replacementReagents[1]
        line.count, reagent.totalQuantity, reagent.matchedBrowseBatch = 2, 1, true
        check(decision():find("Caution: too few materials"), "even the full browse supply cannot replace one craft")
        reagent.matchedBrowseBatch = nil
        check(not decision():find("too few materials"), "an inspection cannot inherit old browse depth")
        line.count, reagent.totalQuantity = 1, 100
        addon:SetState(addon.STATES.SCANNING_BATCH)
        addon:ShowTaskCardTooltip(f.cards[1])
        check(table.concat(tooltipLines, " | "):find("Finish scanning")
            and not table.concat(tooltipLines, " | "):find("Consider"), "no endorsement mid-scan")
        addon:SetState(addon.STATES.TASKS_READY)
        local old = plan.profitSignal
        plan.profitSignal = { net = -1, percent = -10, units = 5 }
        check(decision():find("losses here"), "local matched losses outweigh pooled sale volume")
        check(visibleDecision():find("losses"), "matched losses override pooled sales on the row")
        plan.profitSignal = old
        local previousBatch = plan.batchNetProfit
        plan.batchNetProfit = -1
        check(decision():find("batch"), "positive direct margin never endorses a losing plan")
        plan.batchNetProfit = previousBatch
        local spike = plan.isPriceSpiked
        plan.isPriceSpiked = true
        check(decision():find("spike"), "material spike warrants checking the price")
        plan.isPriceSpiked = spike
        local oldVendor = addon.CONFIG.VENDOR_PRICES[997966]
        addon.CONFIG.VENDOR_PRICES[997966] = 100
        check(decision():find("vendor stock"), "vendor baseline is not verified inventory")
        addon.CONFIG.VENDOR_PRICES[997966] = oldVendor
        price(997965, 230)
        check(decision():find("thin margin"), "positive but below configured replacement ROI is not strong")
        price(997965, 50000)
        f.guideBtn:GetScript("OnClick")(f.guideBtn)
        f.cards[1]:GetScript("OnEnter")(f.cards[1])
        local comparison = table.concat(tooltipLines, " | ")
        check(not g:IsShown() and comparison:find("Consider") and comparison:find("14d")
            and comparison:find("Break-even 2s 10c each", 1, true), "decision remains useful after hiding the guide")
        check(comparison:find("Shift") and comparison:find("receipt"), "Craft teaches the receipt shortcut")
        local originalShift, down = _G.IsShiftKeyDown, true
        _G.IsShiftKeyDown = function() return down end
        fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
        local receipt = table.concat(tooltipLines, " | ")
        check(receipt:find("Receipt") and receipt:find("Faction") and receipt:find("mailbox")
            and not receipt:find("Consider") and not receipt:find("Break-even", 1, true),
            "Shift swaps a forecast for an empty receipt and a next step without clicking")
        down = false
        fire("MODIFIER_STATE_CHANGED", "LSHIFT", 0)
        check(table.concat(tooltipLines, " | ") == comparison, "releasing Shift restores the forecast")
        down = true
        KwikCraftDB.uncertainPurchase = true
        fire("MODIFIER_STATE_CHANGED", "RSHIFT", 1)
        check(table.concat(tooltipLines, " | "):find("reconcile"), "receipts never cover a purchase warning")
        KwikCraftDB.uncertainPurchase = nil
        GameTooltip:SetOwner(f)
        fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
        check(GameTooltip:IsOwned(f), "Shift does not take over another tooltip")
        down = false
        addon:ShowTaskCardTooltip(f.cards[1])
        _G.IsShiftKeyDown = originalShift
        local compactTick = f:GetScript("OnUpdate")
        local thenTime = serverNow
        serverNow = thenTime + addon.CONFIG.PRICE_STALE_SECONDS
        if compactTick then compactTick(f, 1.1) end
        check(tooltipShown, "comparison lasts through the inclusive freshness cutoff")
        serverNow = serverNow + 1
        if compactTick then compactTick(f, 1.1) end
        check(not tooltipShown, "compact mode expires the tooltip without a visible guide")
        do
            local strip = f.cards[1].decision
            local update = strip and strip:GetScript("OnUpdate")
            if update then update(strip, 1.1) end
            check(visibleDecision():find("Rescan") and not visibleDecision():find("sold"),
                "compact card expires without a tooltip or guide")
        end
        serverNow = thenTime
        f.cards[1]:GetScript("OnLeave")(f.cards[1])
        f.guideBtn:GetScript("OnClick")(f.guideBtn)
        KwikCraftDB.sales = {}

        local function owned(id, name)
            return { recipeName = name, taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true,
                marketVisit = addon.auctionVisit, outputItemID = id, avgMade = 2, yieldVerified = true,
                priorityScore = 0, shoppingList = { { itemID = 997966, requiredQty = 2, name = "Trial Herb" } } }
        end
        local loss, missing = owned(997968, "Second"), owned(997969, "Missing")
        addon.GetBagItemCount = function(_, id) return id == 997966 and 2 or 0 end
        price(997968, 100)
        tinsert(addon.activeTasks, loss); tinsert(addon.activeTasks, missing); addon:RefreshDirectorUI()
        local row = f.cards[2]
        row:GetScript("OnEnter")(row)
        check(visibleDecision(2):find("Pass") and visibleDecision(3):find("Scan gaps"),
            "loss and unknown have distinct visible actions")
        check(row.task == loss and g.title:GetText():find("Second") and g.net:GetText() == "-2s 10c"
            and g.cost:GetText() == "4s" and g.sale:GetText() == "1s 90c" and g.tip:GetText():find("loss"),
            "hover teaches the loss for two outputs even when materials are in bags")
        local function tip() return table.concat(tooltipLines, " | ") end
        local function competingRecipes()
            local tasks, bags, binds, before = addon.activeTasks, addon.GetBagItemCount, KwikCraftDB.itemBind, calls
            local prices = addon:GetMarketData().prices
            local leaf, bloom, dust, heal, mana, solo, weak = 998911, 998912, 998913, 998914, 998915, 998916, 998917
            local stock = { [leaf] = 15, [bloom] = 10, [dust] = 20 }
            addon.GetBagItemCount = function(_, id) return stock[id] or 0 end
            KwikCraftDB.itemBind = {}
            for id = leaf, weak do KwikCraftDB.itemBind[id] = 0 end
            price(leaf, 6200); price(bloom, 1300); price(dust, 100)
            price(heal, 44000); price(mana, 13000); price(solo, 33000); price(weak, 30000)
            local function recipe(id, name, cap, made, inputs)
                local items = {}
                for _, item in ipairs(inputs) do
                    tinsert(items, { itemID = item[1], name = "Input", requiredQty = item[2] * cap })
                    item.itemID, item.count = item[1], item[2]
                end
                return { ownerCharKey = ME, recipeName = name, recipeID = id, outputItemID = id, profName = "Alchemy",
                    taskType = addon.TASK_TYPES.PROFIT_CRAFT, marketVisit = addon.auctionVisit, priorityScore = 0,
                    batchCrafts = cap, yieldVerified = true, avgMade = made,
                    replacementReagents = inputs, shoppingList = items }
            end
            local a = recipe(heal, "Heal", 8, 1, { { leaf, 4 }, { bloom, 1 } })
            local b = recipe(mana, "Mana", 5, 2, { { leaf, 1 }, { leaf, 1 }, { bloom, 1 } })
            local unrelated = recipe(solo, "Solo", 10, 1, { { dust, 1 } })
            local other = recipe(weak, "Other", 1, 1, { { leaf, 2 }, { bloom, 1 } })
            addon.activeTasks = { a, b }
            f.cardOffset, f.expandedTask = 0, nil
            addon:RefreshDirectorUI()
            local card = f.cards[1]
            card:GetScript("OnClick")(card)
            local panel = card.rival
            check(panel and panel:IsShown() and f.expandedTask == a, "open craft compares competing recipes")
            if panel then
                local function shown() addon:RefreshDirectorUI(); return panel:IsShown() end
                check(panel.current:GetText() == "This: 3x Heal" and panel.other:GetText() == "Other: 5x Mana"
                    and panel.mine:GetText() == "+5g 10s 15c" and panel.theirs:GetText() == "+5g 84s 25c"
                    and panel.lead:GetText() == "Other by 74s 10c", "smaller margin wins across fitted bag crafts")
                check(panel.note:GetText():find("Test small"), "alternative retains weak evidence warning")
                addon.activeTasks = { a, other, b }
                check(shown() and panel.other:GetText() == "Other: 5x Mana",
                    "best shared batch need not be first by margin")
                addon.activeTasks = { a, b }
                price(leaf, 6201); price(mana, 13002)
                check(shown() and panel.theirs:GetText() == "+5g 84s 35c", "round leftover and output lots once")
                local cut = addon.GetMarketNetMultiplier
                addon.GetMarketNetMultiplier = function() return 0.85 end
                check(shown() and panel.theirs:GetText() == "+5g 22s 83c", "both sides use active house cut")
                addon.GetMarketNetMultiplier = cut
                price(leaf, 6200); price(mana, 13000)
                price(heal, 46600)
                check(shown() and panel.lead:GetText() == "Same return", "equal outcomes have no winner")
                price(heal, 26000); price(mana, 5000)
                check(shown() and panel.lead:GetText() == "Materials ahead", "neither batch beats the raw materials")
                price(heal, 44000); price(mana, 13000)
                f.selectedTask = a
                check(not shown(), "no advice during listing inspection")
                f.selectedTask = nil
                check(shown(), "inspection finished")
                local oldVisit = addon.auctionVisit
                addon.auctionVisit = { kind = oldVisit.kind }
                panel:GetScript("OnUpdate")(panel, 1.1)
                check(not panel:IsShown(), "idle card drops previous visit")
                addon.auctionVisit = oldVisit
                f.GetTop = function() return 600 end
                check(shown() and not f.cards[2]:IsShown(), "offscreen alternative still competes")
                f.cardOffset = 1
                check(not shown() and card.task == b and f.cardScrollMax == 1, "recycled row clears the comparison")
                f.cardOffset, f.GetTop = 0, nil
                stock[leaf] = 16
                check(shown() and panel.lead:GetText() == "This by 95s 95c", "bag change reverses lead")
                stock[leaf] = 15
                b.batchCrafts = 1
                check(shown() and panel.other:GetText() == "Other: 1x Mana", "fit never exceeds fitted cap")
                b.batchCrafts = 5
                addon.activeTasks = { a, unrelated }
                check(not shown() and not f.cards[2].rival:IsShown(), "ignore independent uses and clear recycled rows")
                addon.activeTasks = { a, b }
                b.limitedUse = true; check(not shown(), "skip limited-use alternatives"); b.limitedUse = nil
                local duplicate = recipe(heal, "Same output", 1, 1, { { leaf, 5 }, { bloom, 1 } })
                addon.activeTasks = { a, duplicate }
                check(not shown() and card.task == a and f.expandedTask == a, "skip same output without reranking")
                addon.activeTasks = { a, b }
                b.ownerCharKey = "Alt"; check(not shown(), "no cross-character advice"); b.ownerCharKey = ME
                b.marketVisit = -1
                check(not shown(), "no rival from previous visit")
                b.marketVisit = addon.auctionVisit
                b.batchCrafts = nil; check(not shown(), "no unknown cap"); b.batchCrafts = 5
                b.preCrafts = {}; check(not shown(), "no nested recipe"); b.preCrafts = nil
                tinsert(b.replacementReagents, { itemID = dust, count = 1 })
                stock[dust] = 0; check(not shown(), "all extra inputs must be in bags")
                stock[dust] = 2
                check(shown() and panel.theirs:GetText() == "+2g 31s 80c", "nonshared inputs constrain count and net")
                KwikCraftDB.itemBind[dust] = 1
                check(not shown(), "bound extra ingredient")
                KwikCraftDB.itemBind[dust] = 0
                prices[dust].timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS
                check(shown(), "rival available at inclusive cutoff")
                serverNow = serverNow + 1
                panel:GetScript("OnUpdate")(panel, 1.1)
                check(not panel:IsShown() and card.decision:IsShown(), "expire only rival on older input")
                check(not shown(), "reject stale extra ingredient on refresh")
                serverNow = serverNow - 1
                table.remove(b.replacementReagents)
                f.GetTop = function() return 405 end
                check(not shown(), "don't squeeze actions off a low dock")
                f.GetTop = nil
                check(shown(), "recover comparison with space")
                KwikCraftDB.uncertainPurchase = {}
                check(not shown(), "pending blocks comparison")
                KwikCraftDB.uncertainPurchase = nil
                check(shown() and card.task == a and a.batchCrafts == 8 and b.batchCrafts == 5 and not f.selectedTask
                    and before == calls, "comparison does not change rank, size, stage or call auction APIs")
                card:GetScript("OnClick")(card)
                check(not panel:IsShown(), "collapse clears comparison")
            end
            for id = leaf, weak do prices[id] = nil end
            addon.activeTasks, addon.GetBagItemCount, KwikCraftDB.itemBind = tasks, bags, binds
            f.expandedTask, f.revealTask, f.cardOffset = nil, nil, 0
            addon:RefreshDirectorUI()
            row:GetScript("OnEnter")(row)
        end
        competingRecipes()
        local function checkMaterials()
            local binds, beforeCalls = KwikCraftDB.itemBind, calls
            KwikCraftDB.itemBind = { [997966] = 0, [997968] = 2, [997965] = 0 }
            loss.ownerCharKey = ME
            local function compare()
                addon:RefreshDirectorUI()
                local strip = row.decision
                return strip:IsShown() and strip.edge and strip.edge:GetText() or ""
            end
            check(compare() == "Mats ahead 1s 90c", "two outputs vs two bag inputs after both cuts")
            check(f.footer:GetText():find("one craft", 1, true) and f.footer:GetText():find("all houses", 1, true),
                "the on-card difference is scoped to one craft, not the batch")
            check(visibleDecision(2):find("replacement loss"), "the verdict specifies its cost basis")
            check(f.cards[1].decision.edge and f.cards[1].decision.edge:GetText() == "Craft ahead 4g 73s 10c",
                "one craft, not batch, compares direct economic inputs")
            check(f.cards[3].decision.edge and f.cards[3].decision.edge:GetText() == "", "unknown output has no edge")
            row:GetScript("OnEnter")(row)
            check(tip():find("Craft 1s 90c", 1, true) and tip():find("Mats 3s 80c", 1, true)
                and tip():find("if sold", 1, true), "hover explains each side as conditional sale proceeds")
            price(997968, 200)
            check(compare() == "Same proceeds" and row.measure.margin == -20,
                "equal net proceeds are not a replacement break-even")
            price(997968, 205)
            check(compare() == "Craft ahead 10c" and row.measure.margin == -10
                and visibleDecision(2):find("Below replacement"),
                "one craft can beat liquidation while losing replacement value")
            local input = loss.shoppingList[1]
            input.requiredQty = 1
            loss.shoppingList[2] = { itemID = 997966, requiredQty = 2 }
            check(compare() == "", "two lines cannot spend the same bags")
            loss.shoppingList[2].requiredQty = 1
            price(997966, 10)
            check(compare() == "Craft ahead 3s 71c", "merge repeated inputs before rounding the cut per listing")
            price(997966, 200)
            input.requiredQty, loss.shoppingList[2] = 2, nil
            KwikCraftDB.itemBind[997966] = 1
            check(compare() == "", "no sale assumption for bound materials")
            KwikCraftDB.itemBind[997966] = nil
            check(compare() == "", "no sale assumption for missing bind evidence")
            KwikCraftDB.itemBind[997966], KwikCraftDB.itemBind[997968] = 0, 1
            check(compare() == "", "no comparison for bound output")
            KwikCraftDB.itemBind[997968] = 2
            loss.ownerCharKey = "Another"
            check(compare() == "", "never count another character's stock")
            loss.ownerCharKey, loss.preCrafts = ME, {}
            check(compare() == "", "no comparison against a substituted intermediate plan")
            loss.preCrafts, loss.isAltTask = nil, true
            check(compare() == "", "an alt is not the current seller")
            loss.isAltTask, loss.isVerifying = nil, true
            check(compare() == "", "a live price verification takes precedence")
            loss.isVerifying = nil
            price(997968, 100)
            local oldPrice = addon.CONFIG.VENDOR_PRICES[997966]
            addon.CONFIG.VENDOR_PRICES[997966] = 150
            check(compare() == "Mats ahead 1s 90c", "real ask, never vendor purchase cost, for resale")
            local herb = addon:GetMarketData().prices[997966]
            herb.timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS
            check(compare() ~= "", "oldest eligible sale ask can be used")
            serverNow = serverNow + 1
            row.decision:GetScript("OnUpdate")(row.decision, 1.1)
            check(row.decision.edge and row.decision.edge:GetText() == "" and visibleDecision(2):find("Pass"),
                "vendor margin outlives the material resale scan")
            check(compare() == "", "stale material ask cannot become a vendor resale price")
            serverNow, herb.timestamp = serverNow - 1, serverNow - 1
            addon.CONFIG.VENDOR_PRICES[997966] = oldPrice
            check(compare() ~= "" and calls == beforeCalls and not f.expandedTask, "comparison never acts")
            loss.ownedBuyProxy = { isVerifying = true }
            check(compare() == "", "delegated reagent check suppresses comparison")
            loss.ownedBuyProxy = nil
            loss.yieldVerified = false
            check(compare() == "" and visibleDecision(2):find("Reopen profession"), "no unverified yield comparison")
            loss.yieldVerified = true
            check(compare() ~= "", "restoring evidence brings back the comparison")
            addon:SetActiveBucket("ALL")
            check(not f.cards[1].decision:IsShown() and not f.cards[2].decision:IsShown(),
                "switching out of Craft retires every reused decision row")
            addon:SetActiveBucket("CRAFT")
            local before = serverNow
            serverNow = before + addon.CONFIG.PRICE_STALE_SECONDS
            row.decision:GetScript("OnUpdate")(row.decision, 1.1)
            check(row.decision.edge:GetText() ~= "", "comparison remains through inclusive cutoff")
            serverNow = serverNow + 1
            row.decision:GetScript("OnUpdate")(row.decision, 1.1)
            check(row.decision.edge:GetText() == "" and visibleDecision(2):find("Rescan"),
                "expired comparisons clear both lanes")
            serverNow = before
            check(compare() ~= "", "fresh paint restores comparison")
            f.GetTop = function() return 405 end
            f.expandedTask, f.revealTask = loss, loss
            addon:RefreshDirectorUI()
            check(f.height <= 405 and f.cards[1].task == loss and f.cards[1].details:IsShown(),
                "short ledger reserves the verdict and action before fitting ingredients")
            f.GetTop, f.expandedTask, f.cardOffset = nil, nil, 0
            addon:RefreshDirectorUI()
            KwikCraftDB.itemBind = binds
        end
        checkMaterials()
        row:GetScript("OnEnter")(row)
        check(tip():find("Pass for profit", 1, true) and tip():find("Ask 1s", 1, true)
            and tip():find("Break-even 2s 11c each", 1, true),
            "two-output loss shows current unit ask and first price covering both inputs")
        check(g.verdict and g.verdict:GetText():find("Pass for profit") and g.tip:GetText():find("2s 11c"),
            "a ready craft can be a pass on replacement value")
        row:GetScript("OnLeave")(row)
        check(g.title:GetText():find("Trial Oil"), "leave restores first visible comparison")
        f.cards[3]:GetScript("OnEnter")(f.cards[3])
        check(not g.math:IsShown() and g.body:GetText():find("Scan gaps"), "unknown isn't a zero or last example")
        check(tip():find("Investigate") and not tip():find("Break-even", 1, true),
            "unpriced craft gives a next step, not a made-up floor")
        check(f.cards[3].headerRight:GetText():find("Hover", 1, true),
            "an unknown craft invites the player to hover instead of repeating the margin")
        check(tip():find("Missing output price: Missing", 1, true) and tip():find("Tools > Scan gaps", 1, true),
            "hover names the missing output and the gap scan")
        do
            local prices = addon:GetMarketData().prices
            local herb = prices[997966]
            prices[997966] = nil
            missing.shoppingList[2] = { itemID = 2321, name = "Fine Thread", requiredQty = 1 }
            local text = batchTip(missing)
            check(text:find("Missing material price: Trial Herb", 1, true)
                and not text:find("material price: Fine Thread", 1, true),
                "missing ask does not hide missing inputs or flag a vendor baseline")
            missing.shoppingList[2] = nil
            price(997969, 300)
            prices[997966] = { minPrice = 100, timestamp = serverNow - addon.CONFIG.PRICE_STALE_SECONDS - 1 }
            text = batchTip(missing)
            check(text:find("Stale material price: Trial Herb", 1, true)
                and not text:find("Missing output price", 1, true), "only stale input needs a price")
            prices[997966] = herb
            missing.yieldVerified = false
            text = batchTip(missing)
            check(text:find("Output quantity unverified", 1, true) and text:find("Reopen your profession", 1, true)
                and not text:find("Scan gaps", 1, true)
                and not text:find("Break-even", 1, true), "a scan cannot resolve an unverified craft yield")
            missing.yieldVerified = true
            prices[997969] = nil
        end
        f.cards[3]:GetScript("OnLeave")(f.cards[3])
        f.cards[1]:GetScript("OnEnter")(f.cards[1])
        check(tooltipShown and tip():find("Break-even", 1, true), "fresh hover has a price comparison")
        local now = serverNow
        serverNow = now + addon.CONFIG.PRICE_STALE_SECONDS + 1
        g:GetScript("OnUpdate")(g, 1.1)
        check(not g.math:IsShown() and g.body:GetText():find("Scan gaps"), "idle guide retires stale estimates")
        local tick = f:GetScript("OnUpdate")
        if tick then tick(f, 1.1) end
        check(not tooltipShown, "idle hover cannot keep an expired comparison alive")
        f.cards[1]:GetScript("OnLeave")(f.cards[1])
        serverNow = now
        KwikCraftDB.uncertainPurchase = {}; addon:RefreshDirectorUI()
        check(g.title:GetText():find("Pause") and g.tip:GetText():find("reconcile") and not g.math:IsShown(),
            "unresolved purchase replaces the example with recovery guidance")
        addon:ShowTaskCardTooltip(f.cards[1])
        check(tip():find("reconcile") and not tip():find("Break-even", 1, true),
            "unresolved purchase also pauses the tooltip decision")
        KwikCraftDB.uncertainPurchase = nil
        addon:RefreshDirectorUI()
        local adviceHeight = f.cards[1].height
        addon.pendingPost = {}; addon:RefreshDirectorUI()
        addon:ShowTaskCardTooltip(f.cards[1])
        check(tip():find("transaction pending") and not tip():find("Break-even", 1, true),
            "tooltip yields to pending transactions")
        check(not g:IsShown(), "pending transaction takes precedence over guide")
        check(visibleDecision() == "", "pending trade hides row advice")
        check(not f.cards[1].decision:IsShown(), "pending trade has no comparison lane")
        check(f.cards[1].height < adviceHeight, "pending trade returns decision space to the transaction")
        addon.pendingPost = nil
        f.expandedTask = loss; addon:RefreshDirectorUI()
        check(not g:IsShown(), "expanded card gives space back to the player")
        addon:ResetCardStages(nil)
        addon.auctionVisit = {kind = "blackwater"}
        price(997966, 200); price(997968, 100)
        addon.activeTasks = { loss }; addon:RefreshDirectorUI()
        check(not g.math:IsShown(), "old visit cannot become a new example")
        check(visibleDecision() == "", "reused card does not advise on a different visit")
        addon:ShowTaskCardTooltip(f.cards[1])
        check(tip():find("Investigate") and not tip():find("Break-even", 1, true), "no cross-visit unit floor")
        loss.marketVisit = addon.auctionVisit; addon:RefreshDirectorUI()
        check(g.math:IsShown() and g.sale:GetText() == "1s 70c", "Blackwater cut applies to every output")
        do
            local saved = KwikCraftDB.itemBind
            KwikCraftDB.itemBind = { [997966] = 0, [997968] = 0 }
            addon:RefreshDirectorUI()
            check(f.cards[1].decision.edge and f.cards[1].decision.edge:GetText() == "Mats ahead 1s 70c",
                "neutral house cut applied to both options")
            KwikCraftDB.itemBind = saved
        end
        check(g.tip:GetText():find("2s 35c"), "neutral floor uses the same net rounding as the ledger")
        local savedVendor = addon.CONFIG.VENDOR_PRICES[997966]
        addon.CONFIG.VENDOR_PRICES[997966] = 190
        addon:RefreshDirectorUI()
        check(g.verdict:GetText():find("vendor") and g.verdict:GetText():find("Pass"),
            "loss discloses the vendor assumption too")
        addon.CONFIG.VENDOR_PRICES[997966] = savedVendor
        price(997968, 235); addon:RefreshDirectorUI()
        check(g.net:GetText() == "0c" and g.verdict and g.verdict:GetText():find("Break%-even"),
            "rounded break-even is not a profit")
        loss.avgMade, loss.shoppingList[1].requiredQty = 3, 1
        price(997966, 77); price(997968, 30); addon:RefreshDirectorUI()
        check(g.net:GetText() == "0c" and g.tip:GetText():find("Break-even 30c each", 1, true),
            "three-output half-copper tie follows forward rounding, not division drift")
        price(997966, 76); addon:RefreshDirectorUI()
        check(g.tip:GetText():find("Break-even 30c each", 1, true), "lower whole copper does not cover cost")
        f.cards[1]:GetScript("OnEnter")(f.cards[1])
        addon:RefreshDirectorUI()
        check(not tooltipShown, "repaint dismisses a potentially superseded Craft comparison")
        f.cards[1]:GetScript("OnLeave")(f.cards[1])
    end
    check(calls == 0 and not f.expandedTask, "no automatic query, selection, inspection or purchase")
    KwikCraftDB, addon.auctionVisit, addon.currentState, addon.activeBucket = db, visit, state, bucket
    addon.GetBagItemCount = oldBag
    _G.C_AuctionHouse, addon.scanQueue, addon.scanNeedsMore, addon.scanUncertain = oldAH, queue, more, uncertain
    addon:EvaluateTasks()
end
checkCraftGuide()

do -- The empty Craft tab explains the actual blocker using the same evaluation as Why?.
    local db, visit, state = KwikCraftDB, addon.auctionVisit, addon.currentState
    local bucket, oldBag = addon.activeBucket, addon.GetBagItemCount
    local frame = addon.directorFrame
    local output, reagent = 997960, 997961
    local function has(text)
        return frame.emptyText:IsShown() and frame.emptyText:GetText():find(text, 1, true) ~= nil
    end
    KwikCraftDB = { chars = { [ME] = { professions = {} } } }
    addon.auctionVisit = { kind = "faction" }
    addon.currentState = addon.STATES.TASKS_READY
    addon.GetBagItemCount = function() return 0 end
    addon:SetActiveBucket("CRAFT")
    addon:EvaluateTasks()
    check(has("Open a profession window"), "empty Craft with no synced recipes tells you to sync")

    KwikCraftDB.chars[ME].professions.Alchemy = { curRank = 300, maxRank = 300, recipes = {
        [output] = { name = "Fixture Elixir", skillType = "trivial", avgMade = 1, yieldVerified = true,
            reagents = { { itemID = reagent, name = "Fixture Herb", count = 1 } } },
    } }
    addon:EvaluateTasks()
    check(has("Scan prices at this auction house"), "empty Craft without observations suggests a scoped scan")
    addon:SetState(addon.STATES.SCAN_NEXT_BATCH)
    check(has("Finish scanning the Target Pool"), "unfinished scans do not look like negative recipe results")
    addon:SetState(addon.STATES.TASKS_READY)
    price(output, 100)
    addon:EvaluateTasks()
    check(has("Missing a fresh price for Fixture Herb") and has("Fixture Elixir") and has("Tools > Scan gaps"),
        "a partially priced recipe points to the specific missing reagent")

    local prices = addon:GetMarketData().prices
    prices[reagent] = { minPrice = 0, totalQuantity = 0, timestamp = serverNow }
    addon:EvaluateTasks()
    check(has("Missing a fresh price for Fixture Herb") and not has("No listings"),
        "zero cannot prove absence when a browse response has no request ID")
    prices[reagent].timestamp = serverNow - 7200
    addon:EvaluateTasks()
    check(has("Missing a fresh price for Fixture Herb"), "an old zero result is no longer evidence of no listings")
    price(reagent, 200)
    addon:EvaluateTasks()
    check(has("profit or skill-up thresholds") and not has("Scan prices"),
        "currently priced recipes that fail thresholds do not prompt another scan")

    local recipe = KwikCraftDB.chars[ME].professions.Alchemy.recipes[output]
    recipe.cooldownReadyAt = serverNow + 300
    addon:EvaluateTasks()
    check(has("on cooldown"), "cooled-down recipe guidance does not ask for more prices")
    recipe.cooldownReadyAt, recipe.yieldVerified = nil, false
    addon:EvaluateTasks()
    check(has("Reopen the profession window"), "an unknown yield sends the player to sync, not to the auction scan")
    recipe.yieldVerified = true

    price(output, 50000)
    local savedGold = money
    money = 30000
    addon:EvaluateTasks()
    check(has("Not enough gold"), "a recipe hidden by the reserve explains its cost blocker")
    money = 1000000
    fire("PLAYER_MONEY")
    check(not frame.emptyText:IsShown() and frame.cards[1].task.outputItemID == output,
        "a profitable and affordable craft still displays its normal card")
    addon.GetBagItemCount = function(_, id) return id == output and 1 or 0 end
    addon:EvaluateTasks()
    check(has("in the Sell tab"), "a crafted output moved to Sell does not look like a blocked recipe")
    money = savedGold
    addon.GetBagItemCount = function() return 0 end

    prices[output] = nil
    addon:EvaluateTasks()
    check(has("Missing a fresh price for Fixture Elixir"), "the missing price can also be on the recipe output")
    local factionHint = frame.emptyText:GetText()
    price(output, 50000)
    addon:RefreshDirectorUI()
    check(has("Prices changed") and has("Tools > Refresh"),
        "an observation arriving after evaluation invalidates the hint")
    addon.auctionVisit = { kind = "blackwater" }
    addon:RefreshDirectorUI()
    check(has("Scan prices at this auction house") and frame.emptyText:GetText() ~= factionHint,
        "a new market never displays the last visit's missing item")
    addon.auctionVisit = {}
    addon:RefreshDirectorUI()
    check(has("Choose Faction AH or Blackwater"), "the empty panel prompts for the required venue first")
    addon:SetActiveBucket("BUY")
    check(not has("Choose Faction AH or Blackwater"), "Craft diagnostics do not replace other tabs' empty states")
    KwikCraftDB, addon.auctionVisit, addon.currentState = db, visit, state
    addon.activeBucket, addon.GetBagItemCount = bucket, oldBag
    addon:EvaluateTasks()
end

do -- Read the output item's mail history on the actual Craft and Sell cards, not the current quote's input.
    local oldSales, oldTasks, oldNames, oldBucket = KwikCraftDB.sales, addon.activeTasks,
        addon.itemNames, addon.activeBucket
    local output, input = 997955, 997956
    addon.itemNames = { [output] = "Fixture Tonic" }
    KwikCraftDB.sales = {
        [output] = { sold = 5, expired = 1, lastSold = serverNow - 7200 },
        ["Fixture Tonic"] = { sold = 3, expired = 2, lastSold = serverNow - 120 },
        [input] = { sold = 99, expired = 99, lastSold = serverNow },
    }
    local task = { taskType = addon.TASK_TYPES.OWNED_CRAFT, ownedMaterials = true, readyToCraft = true,
        outputItemID = output, targetItemID = input, recipeName = "Fixture Tonic", shoppingList = {} }
    addon.activeTasks = { task }
    addon:SetActiveBucket("CRAFT")
    local card = addon.directorFrame.cards[1]
    local function footer()
        return card.salesText and card.salesText:IsShown() and card.salesText:GetText() or ""
    end
    card:GetScript("OnClick")(card)
    check(card.details and card.details:IsShown(), "even a ready row opens for sales without a search")
    for i = 1, 7 do
        task.shoppingList[i] = { name = "Component " .. i, itemID = 999210 + i, requiredQty = i }
    end
    addon:RefreshDirectorUI()
    local nextPage = card.grid.more
    check(nextPage:IsShown(), "long ingredient lists have a separate page control")
    nextPage:GetScript("OnClick")()
    check(card.ingredients[2].name:GetText() == "Component 7" and not card.ingredients[3].name:IsShown(),
        "the last ingredient is reachable and the tail of the previous page is hidden")
    task.shoppingList = {}
    addon:RefreshDirectorUI()
    local marginText = card.headerRight:GetText()
    check(footer():find("Your sales:", 1, true) and footer():find("8 sold", 1, true)
        and footer():find("3 expired", 1, true) and not footer():find("99", 1, true),
        "Craft shows merged output history, not the reagent's sales")
    check(footer():find("sale seen 2m ago", 1, true), "recency uses the newest observed sale notice across records")
    check(footer():find("all houses", 1, true), "card does not present pooled mail as the selected house's sales")
    KwikCraftDB.sales = {}
    addon:RefreshDirectorUI()
    check(footer():find("No sales seen yet", 1, true) and not footer():find("0 sold", 1, true)
        and card.headerRight:GetText() == marginText,
        "no observations are not a negative sale signal or a change to the margin")
    KwikCraftDB.sales[output] = { sold = 0, expired = 4, cancelled = 9 }
    addon:RefreshDirectorUI()
    check(footer():find("4 expired", 1, true) and not footer():find("9 expired", 1, true),
        "observed expirations are shown without counting cancellations as expirations")
    KwikCraftDB.sales[output] = { sold = 1, expired = 0 }
    task.taskType, task.ownedMaterials, task.outputInBags = addon.TASK_TYPES.PROFIT_CRAFT, nil, 1
    addon:SetActiveBucket("SELL")
    card:GetScript("OnClick")(card)
    check(footer():find("1 sold", 1, true) and not footer():find("ago", 1, true),
        "Sell shows older records without inventing a timestamp")
    task.taskType, task.outputInBags = addon.TASK_TYPES.RESALE, 0
    addon:SetActiveBucket("BUY")
    check(card.task == task and footer() == "", "recycled Buy rows do not leak the previous footer")
    KwikCraftDB.sales, addon.itemNames = oldSales, oldNames
    addon.activeTasks, addon.activeBucket = oldTasks, oldBucket
    addon:RefreshDirectorUI()
end

-- End-to-end market regression cases use only the synthetic character and AH.
do
    local function marketCases()
        local function reset()
            money = 3000000
            KwikCraftDB = { chars = { [ME] = { professions = {}, cooldowns = {} } }, sales = {}, ledger = {} }
            addon.identityReady, addon.auctionVisit = true, { kind = "faction" }
            addon.currentState = addon.STATES.TASKS_READY
            addon:InitDB()
            addon:ResetPendingTransactions()
            addon.activeInspectTask, addon.activeInspectItemID = nil, nil
            addon.GetBagItemCount = function() return 0 end
            _G.GetItemCount = function() return 0 end
            addon.GetStockElsewhere = function() return 0, {} end
            addon.GetVendorSellPrice = function() return nil end
            addon.directorFrame:Show()
        end
        local first, second, output = 998951, 998952, 998953
        local function brew(id, name, value, prof)
            local recipe = { name = name, skillType = "trivial", yieldVerified = true, avgMade = 1, reagents = {
                { itemID = first, name = "Fixture A", count = 1 },
                { itemID = second, name = "Fixture B", count = 1 },
            } }
            KwikCraftDB.chars[ME].professions[prof or "Alchemy"] = {
                curRank = 300, maxRank = 300, recipes = { [id] = recipe },
            }
            price(id, value or 100000); price(first, 20000); price(second, 20000)
            addon:EvaluateTasks()
            addon:SetActiveBucket("CRAFT")
            return findTask(name), recipe
        end
        reset()
        local unit, stock, quotes, confirmations = 50000, 200, 0, 0
        _G.C_AuctionHouse = {
            SendSearchQuery = function() end,
            HasFullCommoditySearchResults = function() return true end,
            GetNumCommoditySearchResults = function() return 1 end,
            GetCommoditySearchResultInfo = function(id)
                return { itemID = id, quantity = stock, unitPrice = unit }
            end,
            StartCommoditiesPurchase = function() quotes = quotes + 1 end,
            ConfirmCommoditiesPurchase = function() confirmations = confirmations + 1 end,
            CancelCommoditiesPurchase = function() end,
        }
        local function inspect(task)
            assert(addon:InspectTaskCommodity(task))
            fire("COMMODITY_SEARCH_RESULTS_UPDATED", task.targetItemID)
        end
        local plan = assert(brew(output, "Fixture Brew"))
        local card = addon.directorFrame.cards[1]
        local function click() card.craftBtn:GetScript("OnClick")() end
        click(); fire("COMMODITY_SEARCH_RESULTS_UPDATED", first); click()
        fire("COMMODITY_PRICE_UPDATED", 50000, 250000); click(); fire("COMMODITY_PURCHASE_SUCCEEDED")
        check(confirmations == 1 and plan.targetItemID == second, "first material settles and advances")
        click(); fire("COMMODITY_SEARCH_RESULTS_UPDATED", second)
        check(card.line2:GetText():find(addon:FormatGold(-25000), 1, true),
            "the next projected margin includes actual spend, not the original price")
        click(); fire("COMMODITY_PRICE_UPDATED", 50000, 250000)
        check(not addon.pendingCommodityPurchase and confirmations == 1,
            "two individually eligible but jointly losing quotes cannot reach confirmation")
        addon:ResetPendingTransactions()
        unit = 30000
        inspect(plan)
        check(addon:ExecuteTaskCommodityPurchase(plan), "a revised quote can use the remaining budget")
        fire("COMMODITY_PRICE_UPDATED", unit, 150000)
        check(addon:GetPurchaseStage(plan) == "QUOTED", "the exact remaining margin floor passes")
        plan.depositLoss = 1
        check(not addon:ConfirmPendingCommodityPurchase() and confirmations == 1,
            "confirmation checks the whole batch again if costs change")
        addon:ResetPendingTransactions()
        price(first, 20000); price(second, 20000)
        addon:EvaluateTasks()
        plan = assert(findTask("Fixture Brew"))
        inspect(plan); addon:ExecuteTaskCommodityPurchase(plan)
        fire("COMMODITY_PRICE_UPDATED", 30001, 150001)
        check(not addon.pendingCommodityPurchase, "a rebuild keeps the first receipt while the delivery is in flight")
        addon:ResetPendingTransactions()
        check(quotes >= 3, "rebuild exercised the live request path")
        addon.GetBagItemCount = function(_, id) return id == first and 5 or 0 end
        addon:HandleSlashCommand("mailchecked " .. first)
        price(second, 20000) -- keep replacement prices fixed after the live tier inspection
        addon:EvaluateTasks()
        plan = assert(findTask("Fixture Brew"))
        check(plan.batchNetProfit == 125000, "after pickup a rebuild keeps the batch basis for unspent materials")
        _G.C_AuctionHouse.GetNumItemSearchResults = function() return 1 end
        _G.C_AuctionHouse.GetItemSearchResultInfo = function()
            return { auctionID = 667, quantity = 5, buyoutAmount = 50001 }
        end
        local bids = 0
        _G.C_AuctionHouse.PlaceBid = function() bids = bids + 1 end
        addon:InspectTaskCommodity(plan)
        fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = second })
        check(plan.bestAuctionID == 667 and plan.bestAuctionQty == 1 and addon:ExecuteItemBuyout(plan) and bids == 1,
            "one of a grouped listing fits the batch margin")
        fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 667)
        addon:InspectTaskCommodity(plan)
        fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = second })
        wipe(chatLog)
        check(plan.bestAuctionID == 667 and not addon:ExecuteItemBuyout(plan) and bids == 1
            and chatContains("no longer meets its margin"),
            "single buyouts cannot spend the same batch margin twice")
        addon:ResetPendingTransactions()
        price(second, 20000)
        addon.GetBagItemCount = function(_, id) return id == first and 5 or id == second and 1 or 0 end
        addon:HandleSlashCommand("mailchecked " .. second)
        addon.GetBagItemCount = function() return 0 end
        addon:EvaluateTasks()
        check(findTask("Fixture Brew").batchNetProfit == 275000, "a new batch does not inherit consumed costs")
        local function sharedOrders()
            reset()
            local bags = { [first] = 3, [second] = 6 }
            addon.GetBagItemCount = function(_, id) return bags[id] or 0 end
            unit, stock = 20000, 200
            brew(output, "Alpha")
            brew(output + 1, "Beta", nil, "Other")
            local alpha, beta = assert(findTask("Alpha")), assert(findTask("Beta"))
            assert(alpha.needQty == 2 and beta.needQty == 2)
            inspect(alpha)
            assert(addon:ExecuteTaskCommodityPurchase(alpha))
            fire("COMMODITY_PRICE_UPDATED", unit, 40000)
            assert(addon:ConfirmPendingCommodityPurchase())
            check(beta.needQty == 2, "a confirmation click alone reserves nothing")
            fire("COMMODITY_PURCHASE_SUCCEEDED")
            check(beta.targetItemID == first and beta.needQty == 5 and beta.shoppingList[2].needQty == 4,
                "success reserves both the starting bags and other held ingredients on Alpha")
            addon:EvaluateTasks()
            alpha, beta = assert(findTask("Alpha")), assert(findTask("Beta"))
            check(alpha.mailQty == 2 and not alpha.canBuyMaterial and not alpha.readyToCraft,
                "Alpha retains its delivery on rebuild")
            check(not beta.mailQty and beta.targetItemID == first and beta.needQty == 5 and beta.canBuyMaterial,
                "Beta can buy the full shared reagent even with Alpha in the mail")
            if beta.targetItemID ~= first or not beta.canBuyMaterial then return end
            inspect(beta)
            assert(addon:ExecuteTaskCommodityPurchase(beta))
            check(addon.pendingCommodityPurchase.qty == 5, "live quote excludes Alpha's materials")
            fire("COMMODITY_PRICE_UPDATED", unit, 100000)
            assert(addon:ConfirmPendingCommodityPurchase())
            fire("COMMODITY_PURCHASE_SUCCEEDED")
            check(KwikCraftDB.pendingOwnedMail[ME][first].qty == 7 and alpha.mailQty == 2 and beta.mailQty == 5,
                "two simultaneous deliveries sum for the buyer, not on either individual card")
            bags[first] = 5
            fire("BAG_UPDATE", 0)
            addon:HandleSlashCommand("mailchecked " .. first)
            check(KwikCraftDB.pendingOwnedMail[ME][first] and beta.shoppingList[1].haveQty == 0,
                "collecting only two does not release or duplicate another card's stock")
            bags[first] = 10
            addon:HandleSlashCommand("mailchecked " .. first)
            check(alpha.readyToCraft and not beta.readyToCraft and beta.targetItemID == second and beta.needQty == 4,
                "after delivery Beta still needs the unfilled second ingredient")
            check(alpha.shoppingList[1].haveQty == 5 and beta.shoppingList[1].haveQty == 5,
                "each batch has only its share in bags")
            local f = addon.directorFrame
            f.expandedTask = beta
            addon:RefreshDirectorUI()
            for _, row in ipairs(f.cards) do
                if row.task == beta then
                    check(row.ingredients[1].count:GetText() == "5 / 5", "grid reports the card share, not ten")
                    addon:ShowTaskCardTooltip(row)
                    check(table.concat(tooltipLines):find("Reserved"), "hover explains reserved stock")
                end
            end
            addon:WatchProfitCraft(alpha, 5)
            bags[first], bags[second], bags[output] = 5, 1, 5
            fire("BAG_UPDATE", 0)
            check(beta.shoppingList[1].haveQty == 5 and beta.needQty == 4 and beta.targetItemID == second,
                "an observed Alpha craft releases only Alpha's share, even though Beta still has stock")
            check(not addon:GetMarketData().materialReceipts[first][alpha.receiptKey]
                and addon:GetMarketData().materialReceipts[first][beta.receiptKey].qty == 5,
                "paid batch basis retires for the consumed recipe only")
        end
        sharedOrders()
        do
            reset()
            local batch = assert(brew(output, "Top up"))
            addon:CreditPurchase(batch, first, 2, 40000, 0)
            check(batch.targetItemID == first and batch.needQty == 3 and batch.mailQty == 2,
                "partial order allows the exact remainder before pickup")
            addon.GetBagItemCount = function(_, id) return id == first and 2 or 0 end
            addon:SyncTaskShoppingStep(batch)
            check(batch.shoppingList[1].needQty == 3, "bags arriving before the inbox update are not counted twice")
            addon:HandleSlashCommand("mailchecked " .. first)
            _G.GetItemCount = function(id, bank) return bank and id == first and 1 or 0 end
            addon:SyncTaskShoppingStep(batch)
            check(batch.targetItemID == first and batch.needQty == 2 and batch.bankQty == 1,
                "one bank unit offsets only one unit of the shortage")
        end
        local item = 993302
        local function resale(vendor, ask, reference, qty)
            reset()
            unit, stock = ask, qty or 1
            addon.GetVendorSellPrice = function(_, id) if vendor and id == item then return reference end end
            history(item, { reference, reference, reference, reference, reference, reference })
            price(item, ask)
            local plans = vendor and addon:FindVendorFlips() or addon:FindSnipes()
            return plans[1]
        end
        for _, vendor in ipairs({ false, true }) do
            local cap, reference = vendor and 200000 or 500000, vendor and 260000 or 1200000
            local kind = vendor and "vendor" or "snipe"
            check(not resale(vendor, cap + 1, reference), kind .. ": one unit over the entire cap is not offered")
            local offer = assert(resale(vendor, cap, reference))
            check(offer.maxUnitBuy == cap and offer.needQty == 1, kind .. ": exact cap remains actionable")
            inspect(offer); assert(addon:ExecuteTaskCommodityPurchase(offer))
            fire("COMMODITY_PRICE_UPDATED", cap + 1, cap + 1)
            check(not addon.pendingCommodityPurchase, kind .. ": a later quote over the cap is rejected")
            addon:ResetPendingTransactions()
            inspect(offer); assert(addon:ExecuteTaskCommodityPurchase(offer))
            fire("COMMODITY_PRICE_UPDATED", cap, cap)
            local key = vendor and "VENDOR_FLIP_MAX_SPEND" or "SNIPE_MAX_SPEND"
            addon.CONFIG[key] = cap - 1
            check(not addon:ConfirmPendingCommodityPurchase(), kind .. ": recheck the cap at confirmation")
            addon.CONFIG[key] = cap
            addon:ResetPendingTransactions()
        end
        do
            local old = assert(resale(false, 3000, 7000))
            inspect(old); assert(addon:ExecuteTaskCommodityPurchase(old))
            fire("COMMODITY_PRICE_UPDATED", 3000, 3000)
            assert(addon.pendingCommodityPurchase)
            history(item, { 11000, 11000, 11000, 11000, 11000, 10000, 9000, 7000, 5000 })
            check(#addon:FindSnipes() == 0, "skip a sliding resale even below the recent median")
            check(not addon:ConfirmPendingCommodityPurchase(), "recheck the slide before spending on an old card")
            addon:ResetPendingTransactions()
            history(item, { 11000, 11000, 11000, 11000, 11000, 7100, 6900, 6600 })
            check(#addon:FindSnipes() == 0, "don't mistake a slowing decline for a new floor")
            history(item, { 11000, 11000, 11000, 11000, 11000, 11000, 9000, 8500 })
            check(#addon:FindSnipes() == 0, "a rapid slide can precede the median trend")
        end
        check(not resale(true, 900, 1000), "unverified browse quantity cannot clear vendor minimum")
        local offer = assert(resale(true, 400, 1000, 2))
        check(offer.expectedProfit == 600, "rank on a single unit until eligible depth is known")
        inspect(offer)
        check(offer.expectedProfit == 1200, "rank on verified eligible units after inspection")
        assert(addon:ExecuteTaskCommodityPurchase(offer))
        fire("COMMODITY_PRICE_UPDATED", 850, 1700)
        check(not addon.pendingCommodityPurchase, "quoted vendor spread must still clear the card minimum")
        addon:ResetPendingTransactions()
        reset()
        history(item, { 10000, 10000, 10000, 10000, 10000, 10000, 10000, 10000, 10000, 10000, 6000, 6000, 6000 })
        price(item, 6000)
        local reference = addon:GetReferencePrice(item)
        check(reference.price == 10000 and reference.recent == 6000 and reference.trend == "falling"
            and reference.confidence ~= "high",
            "a shift in recent asking prices is separate from the full reference")
        check(#addon:FindSnipes() == 0, "a sustained fall is not a bargain")
        price(item, 3000)
        local bargain = addon:FindSnipes()[1]
        check(bargain and bargain.refPrice == 6000 and bargain.maxUnitBuy == 3200,
            "a genuine bargain on both windows uses the lower exit and ceiling")
        history(item, { 10000, 10000, 10000, 10000, 10000, 15000, 15000, 15000 })
        price(item, 8500)
        check(addon:GetReferencePrice(item).trend == "rising" and #addon:FindSnipes() == 0,
            "a rally cannot inflate the safe exit")
        history(item, { 10000, 10000, 10000, 10000, 10000, 10000 }, 10 * DAY)
        price(item, 4500)
        check(#addon:FindSnipes() == 0, "a long gap leaves no recent support")
        reset()
        KwikCraftDB.sales[output] = { sold = 2, expired = 70, cancelled = 0, gross = 0, received = 0 }
        addon:RecordSaleOutcome("SOLD", output, "Test Potion", 9, 20000, 19000)
        addon:RecordSaleOutcome("EXPIRED", output, "Test Potion", 1)
        addon:RecordSaleOutcome("CANCELLED", output, "Test Potion", 25)
        local recentRate, observed, sold, expired, recent = addon:GetSellThrough(output)
        check(recent and observed and recentRate == 0.9 and sold == 9 and expired == 1,
            "sufficient dated mail outranks pooled older records; cancellations are not expirations")
        check(addon:GetSaleStats(output).expired == 71, "recent outcomes never replace the lifetime counts")
        serverNow = serverNow + 15 * DAY
        check(not select(5, addon:GetSellThrough(output)), "old mail cannot masquerade as recent activity")
        serverNow = serverNow - 15 * DAY
        reset()
        do
            addon:RecordSaleOutcome("SOLD", output, "Test Potion", 40, 20000, 19000)
            serverNow = serverNow + 5 * DAY
            addon:RecordSaleOutcome("EXPIRED", output, "Test Potion", 6)
            check(select(6, addon:GetSellThrough(output)) == 14, "one mailbox day cannot flip the demand window")
            serverNow = serverNow + DAY
            addon:RecordSaleOutcome("EXPIRED", output, "Test Potion", 2)
            local shift = { outputItemID = output }
            addon:ApplySaleOutcomes(shift)
            check(shift.sellThrough == 0 and shift.expiredUnits == 8 and shift.outcomeDays == 3,
                "two recent bad days override earlier sales for ranking and sizing")
            check(addon:GetSaleStats(output).recentSold == 40, "keep the full fortnight for comparison")
            serverNow = serverNow - 6 * DAY
            reset()
            local brewPlan = assert(brew(output, "Repriced"))
            local reagent = brewPlan.targetItemID
            history(reagent, { 20000, 20000, 20000, 20000, 20000, 10000, 10500, 10000 })
            addon:SyncTaskShoppingStep(brewPlan)
            check(brewPlan.isPriceSpiked and brewPlan.historicalMedianPrice == 10000
                and brewPlan.historicalSampleCount == 3, "recent lower input prices can expose a hidden spike")
            reset()
        end
        local function consumable(name, prof, value)
            brew(output, name, value or 14000, prof)
            price(first, 5000); price(second, 5000)
            addon:EvaluateTasks()
            return findTask(name)
        end
        local probe = consumable("Test Potion")
        check(probe and probe.batchCrafts == 5 and probe.batchNetProfit == 16500,
            "a repeatable potion can qualify on batch earnings")
        check(not consumable("Test Trinket"), "equipment keeps the stricter per-craft floor")
        check(not consumable("Test Potion", "Alchemy", 12500), "a low total cannot qualify on ROI alone")
        check(not consumable("Test Stew", "Cooking"), "cooking probes start smaller than five")
        local meal = consumable("Test Stew", "Cooking", 16000)
        check(meal and meal.batchCrafts == 3, "an unknown food gets a small test batch")
        check(batchTip(meal):find("Why x3? Test batch", 1, true), "explains x3? test batch")
        meal.avgMade = 5
        check(batchTip(meal):find("3 crafts / 15 items", 1, true), "casts are not finished item counts")
        meal.yieldVerified = false
        check(not batchTip(meal):find("15 items", 1, true), "do not invent a yield for an unknown output")
        addon:RecordSaleOutcome("SOLD", output, "Test Potion", 12, 500000, 450000)
        local refill = consumable("Test Potion")
        check(refill and refill.batchCrafts == 12 and refill.recentOutcomes,
            "strong recent demand earns a restock no larger than recent sales")
        check(batchTip(refill):find("Why x12? Recent sales", 1, true), "explains x12? recent sales")
        addon:RecordSaleOutcome("SOLD", output, "Test Potion", 28, 500000, 450000)
        local thin = consumable("Test Potion", "Alchemy", 11800)
        check(thin and thin.batchCrafts == 40 and thin.batchNetProfit == 48400,
            "a proven seller can restock 40 on a 12% return")
        check(thin and select(2, addon:BatchProjection(thin)), "the quote check accepts the same thinner return")
        if thin then thin.minRoi = nil end
        check(thin and not select(2, addon:BatchProjection(thin)), "other cards keep the full return at the quote")
        check(not consumable("Test Potion", "Alchemy", 11500), "a proven seller still needs a 10% return")
        local proven = KwikCraftDB.sales[output]
        KwikCraftDB.sales[output] = nil
        check(not consumable("Test Potion", "Alchemy", 11800) and not consumable("Test Potion", "Alchemy", 11000),
            "without sales evidence a thin return stays hidden")
        KwikCraftDB.sales[output] = proven
        addon:RecordSaleOutcome("EXPIRED", output, "Test Potion", 80)
        local slow = consumable("Test Potion", "Alchemy", 24000)
        check(slow and slow.batchCrafts == 1, "repeated expirations limit the next run to one craft")
        check(batchTip(slow):find("Why x1? Frequent expirations", 1, true), "explains x1? frequent expirations")
        reset()
        addon:RecordPostDetails(output, "Test Potion", 1, 1500, 2)
        check(not consumable("Test Potion"), "estimated deposit loss counts against the batch floor")
        reset()
        money = 50000
        local poor = consumable("Test Potion")
        check(not poor or addon:IsTaskOutOfReach(poor), "a purse-limited lot must still meet the batch floor")
        reset()
        local arc, arcRecipe = brew(12360, "Transmute: Arcanite")
        check(arc and arc.batchCrafts == 1 and arc.needQty == 1, "a ready transmute buys for one cast")
        check(batchTip(arc):find("Why x1? Cooldown", 1, true), "explains x1? cooldown")
        local alch = KwikCraftDB.chars[ME].professions.Alchemy
        alch.recipes[251290] = { name = "Transmute: Legionite", recipeID = 1317279, avgMade = 1,
            yieldVerified = true, reagents = arcRecipe.reagents, skillType = "trivial" }
        price(251290, 120000)
        local cooldowns = KwikCraftDB.chars[ME].cooldowns
        cooldowns[12360] = serverNow + 90
        addon:EvaluateTasks()
        local leg = findTask("Transmute: Legionite")
        check(not findTask("Transmute: Arcanite") and leg and leg.batchCrafts == 1,
            "separate cached cooldowns; Legionite is limited even when ready")
        local choices = addon.GetCooldownPlans and addon:GetCooldownPlans()
        check(choices and #choices == 2 and choices[1].id == 251290 and choices[1].margin == 74000
            and choices[2].remaining == 90 and choices[2].cost == 40000 and choices[2].inputs:find("Fixture A"),
            "compare ready alternatives and show one-cast costs, ingredients and timers")
        cooldowns[12360] = nil
        local cast, live = 0, 90
        _G.C_TradeSkillUI = {
            GetBaseProfessionInfo = function() return { professionName = "Alchemy" } end,
            GetRecipeCooldown = function() return live end,
            CraftRecipe = function(_, qty) cast = qty end,
        }
        leg.apiType, leg.recipeID, leg.batchCrafts = "RECIPE", 1317279, 5
        check(not addon:ExecuteTaskCraft(leg) and cast == 0, "live cooldown stops a stale card")
        live = 0
        check(addon:ExecuteTaskCraft(leg) and cast == 1, "hardware craft call never requests five transmutes")
        addon:HandleSlashCommand("cd")
        check(chatContains("One cast") and chatContains("Fixture A") and chatContains(addon:FormatGold(74000)),
            "the cooldown command shows per-use economics, timing and inputs")
        reset()
        KwikCraftDB.sales[output] = { sold = 200, expired = 5 }
        check(consumable("Test Potion").batchCrafts == 5, "undated sales alone cannot double production")
        addon.GetBagItemCount = function(_, id) return id == output and 1 or 0 end
        local stocked = consumable("Test Potion")
        check(stocked.batchCrafts == 4 and stocked.needQty == 4, "finished bag stock reduces a restock")
        check(batchTip(stocked):find("Why x4? In bags", 1, true), "explains x4? in bags")
        addon.GetBagItemCount = function(_, id) return id == output and 5 or 0 end
        addon:SyncTaskShoppingStep(stocked)
        check(addon:GetTaskBucket(stocked) == "SELL" and not stocked.canBuyMaterial and not stocked.readyToCraft,
            "a stocked product stays sellable without a new shopping recommendation")
        check(not batchTip(stocked):find("Why x", 1, true), "held restocks do not advertise new production")
        addon.GetBagItemCount = function() return 0 end
        addon:SyncTaskShoppingStep(stocked)
        check(stocked.canBuyMaterial and stocked.needQty == 5, "a new bag snapshot reopens the restock")
        reset()
        local frame = addon.directorFrame
        local function press(btn) if btn then btn:GetScript("OnClick")() end end
        brew(output, "Test Potion")
        local faction = addon:GetMarketData()
        faction.prices[first].timestamp = serverNow - 7200
        faction.prices[output] = nil
        KwikCraftDB.watchlist[999995] = true
        local queries, reply = {}, {}
        _G.C_AuctionHouse.SearchForItemKeys = function(keys) tinsert(queries, keys) end
        _G.C_AuctionHouse.HasFullBrowseResults = function() return true end
        _G.C_AuctionHouse.GetBrowseResults = function() return reply end
        addon.scanQueue, addon.lastBatchItemIDs = {}, nil
        addon.auctionVisit.kind = nil
        press(frame.gapsBtn)
        check(#queries == 0, "a gap scan requires a selected house")
        addon.auctionVisit.kind = "faction"
        addon.pendingPost = { itemID = first }
        press(frame.gapsBtn)
        check(#queries == 0, "gap scan cannot replace an active transaction")
        addon.pendingPost = nil
        press(frame.gapsBtn)
        check(#queries == 1 and #queries[1] == 2 and queries[1][1].itemID == first
            and queries[1][2].itemID == output, "Scan gaps requests stale and missing recipe prices only")
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(addon.scanUncertain and not faction.prices[output], "an unverified gap stays unknown")
        press(frame.gapsBtn)
        check(#queries == 1, "gap scan cannot discard the current batch")
        if frame.gapsBtn then press(frame.actionBtn) end
        reply = { { itemKey = { itemID = first }, minPrice = 10000, totalQuantity = 20 },
            { itemKey = { itemID = output }, minPrice = 100000, totalQuantity = 8 } }
        fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        check(addon:GetCachedMinPrice(output) == 100000 and addon.currentState == addon.STATES.TASKS_READY,
            "retry of a targeted scan uses ordinary scan settlement")
        press(frame.gapsBtn)
        check(#queries == 2 and addon.currentState == addon.STATES.TASKS_READY,
            "no missing prices means no full-scan fallback or loss of ready state")
        addon.auctionVisit = { kind = "blackwater" }
        press(frame.gapsBtn)
        check(queries[3] and #queries[3] == 3, "Faction prices do not close Blackwater gaps")
        reset()
        addon.scanQueue, addon.lastBatchItemIDs, addon.scanUncertain = {}, nil, nil
        brew(12360, "Transmute: Arcanite")
        wipe(chatLog); press(frame.cdBtn)
        check(chatContains("One cast"), "cooldown button opens the comparison")
        KwikCraftDB.pendingOwnedMail = { [ME] = { [first] = { qty = 3, bagAtPurchase = 1 },
            [second] = { qty = 1, seen = true } }, other = { [999991] = { qty = 55 } } }
        addon.itemNames = addon.itemNames or {}
        addon.itemNames[first] = "Fixture A"
        addon.GetBagItemCount = function(_, id) return id == first and 4 or 0 end
        addon:RefreshDirectorUI()
        wipe(chatLog); press(frame.deliveriesBtn)
        local panel = addon.deliveryPanel
        check(panel and panel:IsShown() and panel.rows[1].title:GetText():find("Fixture A") and #chatLog == 0,
            "Deliveries opens a quiet review panel with named items")
        addon:HandleSlashCommand("deliveries")
        check(frame.deliveriesBtn and frame.deliveriesBtn.value
            and frame.deliveriesBtn.value:GetText() == "2 open" and chatContains("Fixture A")
            and chatContains("in bags: 4") and chatContains("mailchecked " .. first) and chatContains("seen in inbox")
            and not chatContains("999991"), "review separates bag evidence and visible mail for this buyer")
        check(KwikCraftDB.pendingOwnedMail[ME][first] and KwikCraftDB.pendingOwnedMail[ME][second],
            "review never acknowledges pending purchases")
        wipe(chatLog); addon:HandleSlashCommand("deliveries")
        check(chatContains("mailreviewed") and chatContains("not yet verified"), "delivery review works away from AH")
        if panel then
            local mail = KwikCraftDB.pendingOwnedMail[ME]
            press(panel.rows[1].action)
            check(mail[first] and panel.confirm:IsShown(), "review is not a reset")
            press(panel.cancel)
            check(mail[first] and not panel.confirm:IsShown(), "cancel leaves the reminder alone")
            press(panel.rows[1].action)
            addon.pendingPost = {}
            press(panel.confirm)
            addon.pendingPost = nil
            check(mail[first] ~= nil, "no clearing during a transaction")
            press(panel.rows[1].action)
            mail[first] = { qty = 3 }
            press(panel.confirm)
            check(mail[first] ~= nil, "a replaced record cannot be cleared with an old confirmation")
            press(panel.rows[1].action); press(panel.confirm)
            check(not mail[first] and mail[second] and KwikCraftDB.pendingOwnedMail.other[999991],
                "confirmed recovery clears only one reminder for this buyer")
            local bought = assert(resale(false, 5000, 10000))
            addon:RecordLedgerEvent("BUY", 5000, 1, item)
            bought.outputName = "Recipe: Fixture Potion"
            addon:CreditPurchase(bought, item, 1, 5000, 0)
            addon:EvaluateTasks()
            local spent = KwikCraftDB.ledger.spent
            press(frame.deliveriesBtn)
            check(panel.rows[1].title:GetText():find("Recipe: Fixture Potion"), "resale uses its saved item name")
            check(panel.rows[1].detail:GetText():find("Resale") and frame.deliveriesBtn.value:GetText() == "1 open",
                "unseen resale stock appears in Deliveries too")
            press(panel.rows[1].action); press(panel.confirm)
            check(not addon:GetResaleHoldings()[item] and not addon:FindSnipes()[1]
                and KwikCraftDB.ledger.spent == spent, "cleared holding does not reappear as Buy on the same scan")
            price(item, 5000)
            check(addon:FindSnipes()[1], "a new scan may show a new resale opportunity")
            do -- reset mailbox: settings button, command and the missed pickup behind it
                reset()
                local batch = assert(brew(output, "Release"))
                addon:CreditPurchase(batch, first, 5, 100000, 0)
                addon:AddResaleHolding(item, 5, 25000, 10000, "Stuck recipe")
                KwikCraftDB.pendingOwnedMail.other = { [999991] = { qty = 55 } }
                local _, open = addon:DeliveryRows(true)
                local paid = KwikCraftDB.ledger.spent
                addon:ShowLedgerConfig("general")
                local cfg = addon.configPanel
                press(cfg.resetMail)
                check(open == 2 and addon:GetResaleHoldings()[item] and cfg.resetMail:GetText() == "Confirm reset"
                    and cfg.status:GetText():find("Drop 2 waiting items", 1, true),
                    "reset asks before dropping anything")
                addon:ShowLedgerConfig("general")
                check(cfg.resetMail:GetText() == "Reset mailbox" and cfg.resetArmed == nil,
                    "reopening settings disarms it")
                press(cfg.resetMail)
                addon.mailOpen = true
                press(cfg.resetMail)
                addon.mailOpen = nil
                check(addon:GetResaleHoldings()[item] and cfg.status:GetText():find("Close the mailbox", 1, true),
                    "no reset while the mailbox is open")
                press(cfg.resetMail); press(cfg.resetMail)
                _, open = addon:DeliveryRows(true)
                check(open == 0 and not addon:GetResaleHoldings()[item] and not KwikCraftDB.pendingOwnedMail[ME]
                    and KwikCraftDB.pendingOwnedMail.other[999991] and KwikCraftDB.ledger.spent == paid
                    and cfg.status:GetText():find("2 dropped", 1, true), "confirmed reset drops only this buyer's mail")
                KwikCraftDB.chars[ME].materialOrders = { [first] = { { key = "lost", held = 0, incoming = 4 },
                    { key = "kept", held = 2, incoming = 0 } } }
                KwikCraftDB.pendingOwnedMail[ME] = { [first] = { qty = 4, scoped = true, stockBefore = 0 } }
                addon:HandleSlashCommand("resetmail")
                check(KwikCraftDB.pendingOwnedMail[ME], "the command alone only explains")
                addon:HandleSlashCommand("resetmail confirm")
                local queue = KwikCraftDB.chars[ME].materialOrders[first]
                check(not KwikCraftDB.pendingOwnedMail[ME] and #queue == 1
                    and queue[1].key == "kept" and queue[1].held == 2,
                    "reset keeps reserved bag stock")
                KwikCraftDB.pendingOwnedMail[ME] = { [first] = { qty = 4, scoped = true, stockBefore = 0 } }
                local _, listed = addon:DeliveryRows(true)
                addon:ResetMailbox()
                check(listed == 0 and not KwikCraftDB.pendingOwnedMail[ME],
                    "tracking missing from the list is dropped too")
                cfg:Hide()

                local bags = 0
                addon.GetBagItemCount = function(_, id) return id == item and bags or 0 end
                addon:AddResaleHolding(item, 5, 25000, 10000, "Stuck recipe")
                bags = 2; fire("BAG_UPDATE")
                check(not addon:GetResaleHoldings()[item].seenInBags, "part of a lot is not the whole delivery")
                bags = 5; fire("BAG_UPDATE")
                bags = 0; fire("BAG_UPDATE")
                addon:SyncResaleHoldings()
                check(not addon:GetResaleHoldings()[item],
                    "stock collected and listed elsewhere between scans clears itself")
            end
            reset()
            local batch = assert(brew(output, "Release"))
            addon:CreditPurchase(batch, first, 5, 100000, 0)
            addon.GetBagItemCount = function(_, id) return id == first and 5 or 0 end
            addon:HandleSlashCommand("deliveries review")
            press(panel.rows[1].action); press(panel.confirm)
            check(not KwikCraftDB.pendingOwnedMail[ME][first] and panel.rows[1].detail:GetText():find("Release"),
                "clearing a missed pickup retains the collected stock for that recipe")
            press(panel.rows[1].action); press(panel.confirm)
            check(not KwikCraftDB.chars[ME].materialOrders[first], "an abandoned card can release its reserved bags")
            reset()
            local have = 3
            addon.GetBagItemCount = function(_, id) return id == first and have or 0 end
            brew(output, "Aster")
            brew(output + 1, "Briar", nil, "Other")
            addon:CreditPurchase(assert(findTask("Aster")), first, 2, 40000, 3)
            addon:CreditPurchase(assert(findTask("Briar")), first, 5, 100000, 3)
            addon:ShowDeliveries()
            local right = panel.rows[1].entry.record.name == "Briar" and 1 or 2
            press(panel.rows[right].action)
            check(panel.status:GetText():find("Briar"), "confirmation identifies the selected recipe")
            KwikCraftDB.uncertainPurchase = { itemID = first }
            press(panel.confirm)
            check(KwikCraftDB.pendingOwnedMail[ME][first].qty == 7, "unresolved purchase blocks clearing")
            KwikCraftDB.uncertainPurchase = nil
            press(panel.rows[right].action)
            local records = KwikCraftDB.chars[ME].materialOrders[first]
            local updated = {}
            for field, value in pairs(records[2]) do updated[field] = value end
            records[2] = updated
            press(panel.confirm)
            check(KwikCraftDB.pendingOwnedMail[ME][first].qty == 7 and updated.incoming == 5,
                "a rebuilt order cannot be cleared by a stale dialog even with identical quantities")
            press(panel.rows[right].action)
            local venue = addon:GetMarketData()
            local previousVisit = addon.auctionVisit
            addon.auctionVisit = nil
            local orderKey = panel.rows[right].entry.record.key
            local cost = venue.materialReceipts[first][orderKey]
            press(panel.confirm)
            addon.auctionVisit = previousVisit
            check(cost and not venue.materialReceipts[first][orderKey], "away from AH, clear the stale card quote too")
            local pending = KwikCraftDB.pendingOwnedMail[ME][first]
            local queue = KwikCraftDB.chars[ME].materialOrders[first]
            check(pending and pending.qty == 2 and pending.stockBefore == 3 and #queue == 1
                and queue[1].name == "Aster" and queue[1].held == 3 and queue[1].incoming == 2,
                "clearing Briar cannot seize Aster's stock or affect its incoming baseline")
            have = 5
            addon:HandleSlashCommand("mailreviewed " .. first)
            have = 0
            addon:EvaluateTasks()
            check(not KwikCraftDB.chars[ME].materialOrders[first], "empty stock retires old holds on rebuild")
            reset()
            have = 3
            addon.GetBagItemCount = function(_, id) return id == first and have or 0 end
            brew(output, "Aster")
            brew(output + 1, "Briar", nil, "Other")
            local aster, briar = assert(findTask("Aster")), assert(findTask("Briar"))
            addon:CreditPurchase(aster, first, 2, 40000, 3)
            have = 5
            addon:HandleSlashCommand("mailchecked " .. first)
            addon:CreditPurchase(briar, first, 5, 100000, 5)
            have = 0
            addon:ConsumeMaterials(first, aster.receiptKey, 5, "faction")
            have = 5
            addon:SyncTaskShoppingStep(briar)
            check(briar.shoppingList[1].haveQty == 0 and briar.mailQty == 5,
                "consuming the prior batch preserves quarantine for the next pickup")
            panel:Hide()
        end
        reset()
        brew(output, "Refresh probe")
        local planOnce, estimateOnce = addon.PlanPurse, addon.GetCraftPrimaryMargin
        local plans, estimates = 0, 0
        addon.PlanPurse = function(self)
            plans = plans + 1
            return planOnce(self)
        end
        addon.GetCraftPrimaryMargin = function(self, task)
            estimates = estimates + 1
            return estimateOnce(self, task)
        end
        addon.activeBucket = "CRAFT"
        addon:RefreshDirectorUI()
        check(plans == 1 and estimates == 1, "Craft sorts and paints with one purse pass and one margin per card")
        price(output, 110000)
        addon:RefreshDirectorUI()
        check(estimates == 2 and frame.cards[1].headerRight:GetText():find("6g 45s/craft", 1, true),
            "the next paint sees changed prices; no cross-refresh margin cache")
        plans, estimates, addon.activeBucket = 0, 0, "ALL"
        addon:RefreshDirectorUI()
        check(plans == 1 and estimates == 0, "All reuses the purse for both quota and overflow")
        addon.PlanPurse, addon.GetCraftPrimaryMargin = planOnce, estimateOnce
        reset()
        local batch = assert(brew(output, "Test Brew"))
        addon:CreditPurchase(batch, first, 5, 250000, 0)
        money = 51000
        addon:SyncTaskShoppingStep(batch)
        check(batch.batchCrafts == 5 and batch.outOfReach, "a paid first line cannot shrink into one cheap craft")
        money = 3000000
        _G.GetItemCount = function(id, bank) return bank and id == first and 5 or 0 end
        addon:HandleSlashCommand("mailreviewed " .. first)
        addon:EvaluateTasks()
        batch = assert(findTask("Test Brew"))
        addon:SetActiveBucket("CRAFT")
        frame.cards[1]:GetScript("OnClick")(frame.cards[1])
        check(frame.cards[1].ingredients[1].status:GetText() == "Bank: 5"
            and frame.cards[1].ingredients[1].count:GetText() == "0 / 5", "banked stock is not shown as bag credit")
        check(batch.bankQty == 5 and batch.batchNetProfit == 125000,
            "moving a confirmed purchase to the bank does not erase its cost")
        reset()
        local withDeposit = assert(resale(false, 5000, 10000))
        addon:RecordPostDetails(item, "Test Item", 1, 1000, 2)
        local safer = assert(addon:FindSnipes()[1])
        check(safer.maxUnitBuy == 6000 and safer.maxUnitBuy < withDeposit.maxUnitBuy,
            "a higher quoted price must still leave minimum snipe profit after expected deposits")
        local flipTest = assert(resale(true, 400, 1000, 2))
        addon.activeTasks = { flipTest }
        addon:SetActiveBucket("BUY")
        local flipCard = frame.cards[1]
        flipCard:GetScript("OnClick")(flipCard)
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", item)
        check(flipCard.craftBtn:GetText() == "Get Quote" and flipCard.details:IsShown(),
            "Buy rows also offer an explicit quote button")
        flipCard.craftBtn:GetScript("OnClick")()
        fire("COMMODITY_PRICE_UPDATED", 700, 1400)
        local beforeBuy = confirmations
        flipCard:GetScript("OnClick")(flipCard)
        addon:DoNextStep()
        check(flipCard.craftBtn:GetText() == "Buy 2 for 14s" and confirmations == beforeBuy,
            "only a dedicated click can buy the resale quantity")
        check(not flipCard.unitNet:GetText():find("craft", 1, true)
            and flipCard.proceeds:GetText():find("Vendor", 1, true), "vendor resale has no craft or AH cut")
        local header = frame.cards[1].headerRight:GetText()
        check(header:find("2x", 1, true) and header:find(addon:FormatGold(600), 1, true)
            and not header:find("each", 1, true), "vendor card displays the current total spread, not 600 each")
        addon:ResetPendingTransactions()
        local stack = assert(resale(true, 150000, 260000))
        _G.C_AuctionHouse.GetNumItemSearchResults = function() return 2 end
        _G.C_AuctionHouse.GetItemSearchResultInfo = function(_, i)
            if i == 1 then return { auctionID = 91, quantity = 8, buyoutAmount = 900000 } end
            return { auctionID = 92, quantity = 1, buyoutAmount = 150000 }
        end
        addon.activeTasks = { stack }
        addon:SetActiveBucket("BUY")
        flipCard:GetScript("OnClick")(flipCard)
        fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = item })
        check(stack.bestAuctionID == 92 and stack.vendorFillQty == 1 and stack.expectedProfit == 110000,
            "vendor inspection cannot rank a cheap stack larger than the permitted purchase")
        local placed
        _G.C_AuctionHouse.PlaceBid = function(id, total) placed = { id, total } end
        addon:DoNextStep()
        check(flipCard.craftBtn:GetText() == "Buy 1 for 15g" and not placed,
            "the generic key cannot accept an item buyout")
        flipCard.craftBtn:GetScript("OnClick")()
        check(placed and placed[1] == 92 and placed[2] == 150000, "the buyout button places the reviewed bid")
        fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 92)
        reset()
        local _, shared = brew(output, "First Formula")
        shared.recipeID = 8801
        addon:EvaluateTasks()
        addon:CreditPurchase(assert(findTask("First Formula")), first, 5, 250000, 0)
        shared.recipeID = 8802
        addon:EvaluateTasks()
        check(findTask("First Formula").batchNetProfit == 275000,
            "the same output from a different recipe does not inherit the purchase cost")
        shared.recipeID = 8801
        addon.GetBagItemCount = function(_, id) return id == first and 5 or 0 end
        addon:HandleSlashCommand("mailchecked " .. first)
        addon:EvaluateTasks()
        addon:SetActiveBucket("ALL")
        check(frame.cards[1].task == findTask("First Formula")
            and frame.cards[1].headerRight:GetText():find("(+36%)", 1, true),
            "the displayed batch ROI uses the same paid and planned costs as the margin")
        local _, other = brew(output + 1, "Second Formula")
        other.reagents[1].count = 2
        price(output + 1, 125000)
        addon:EvaluateTasks()
        local secondPlan = assert(findTask("Second Formula"))
        check(secondPlan.targetItemID == first and secondPlan.needQty == 10,
            "another formula cannot borrow five already collected for the first")
        addon:CreditPurchase(secondPlan, first, 5, 120000, 5)
        addon.GetBagItemCount = function(_, id) return id == first and 10 or 0 end
        addon:HandleSlashCommand("mailchecked " .. first)
        KwikCraftDB.chars[ME].professions.Alchemy.recipes[output] = shared
        addon:EvaluateTasks()
        check(findTask("First Formula").batchNetProfit == 125000,
            "a second recipe buying the same ingredient does not erase the first recipe's receipt")
    end
    marketCases()
end

-- All operations below use a fresh synthetic seller, inbox, profession and auction house.
do
    local function profitCases()
        local id, herb, vial = 998980, 998981, 998982
        local name, bags, inbox = "Fixture Tonic", {}, {}
        _G.GetItemInfo = function() return nil end
        local deposit, nextID, available, sent = 30, 80000, nil, 0
        local function resetBook()
            KwikCraftDB = { chars = { [ME] = { professions = {} } } }
            addon.identitySessionKey, addon.identityReady, addon.auctionVisit = ME, true, { kind = "faction" }
            addon:InitDB()
            addon:ResetPendingTransactions()
            addon.activeTasks = {}
            addon.directorFrame:Hide()
            addon.itemNames[id] = name
            bags, inbox, deposit, available = {}, {}, 30, nil
            serverNow = serverNow + 3600
        end
        resetBook()
        addon.GetBagItemCount = function(_, item) return bags[item] or 0 end
        _G.GetItemCount = function(item) return bags[item] or 0 end
        addon.FindBagItemLocation = function() return { bag = 0, slot = 1 } end
        _G.C_AuctionHouse = {
            GetItemCommodityStatus = function() return 2 end,
            GetAvailablePostCount = function() return available end,
            CalculateCommodityDeposit = function() return deposit end,
            PostCommodity = function() sent = sent + 1 end,
        }
        _G.GetInboxNumItems = function() return #inbox, #inbox end
        _G.GetInboxHeaderInfo = function(i)
            local m = inbox[i]
            return nil, nil, "Auction House", m.subject, m.money, m.cod or 0, (m.expires - serverNow) / DAY,
                m.returned and (m.attached or 1) or 0, false, false, false, m.reply or false
        end
        _G.GetInboxInvoiceInfo = function(i)
            local m = inbox[i]
            if m.returned then return end
            return m.kind or "seller", name, "Buyer", m.gross, m.gross, m.refund, m.cut, 0, 0, 0, m.qty
        end
        _G.GetInboxItem = function(i, slot)
            local m = inbox[i]
            if not m.returned then return end
            if not m.stacks then return name, id, nil, m.qty end
            if m.stacks[slot] then return name, id, nil, m.stacks[slot] end
        end
        local function invoice(qty, unit, cut, refund)
            return { subject = "Auction successful: " .. name, qty = qty, gross = qty * unit, cut = cut,
                refund = refund, money = qty * unit - cut + refund, expires = serverNow + 30 * DAY }
        end
        local function purchase(task, item, qty, cost)
            addon.pendingCommodityPurchase = { task = task, itemID = item, qty = qty, quotedTotal = cost,
                stage = "CONFIRMING", bagAtPurchase = bags[item] or 0 }
            fire("COMMODITY_PURCHASE_SUCCEEDED")
            bags[item] = (bags[item] or 0) + qty
            fire("BAG_UPDATE", 0)
        end
        local function resale(qty, cost)
            local task = { taskType = addon.TASK_TYPES.RESALE, outputItemID = id, outputName = name,
                outputUnitPrice = 1000, targetItemID = id, targetItemName = name }
            purchase(task, id, qty, cost)
            return task
        end
        local function post(task, unit)
            price(id, (unit or 10000) + 1)
            assert(addon:ExecuteTaskPost(task))
            local pending = addon.pendingPost
            nextID = nextID + 1
            bags[id] = bags[id] - pending.qty
            fire("BAG_UPDATE", 0)
            fire("AUCTION_HOUSE_AUCTION_CREATED", nextID)
            return pending.unitPrice
        end
        local function report(item)
            return addon.GetProfitReport and addon:GetProfitReport(item) or {}
        end
        local function slash(text)
            wipe(chatLog)
            SlashCmdList.KWIKCRAFT(text)
            return table.concat(chatLog, " ")
        end
        check(slash("profit"):find("No matched sales", 1, true), "profit starts empty, not at a made-up profit")
        local function dashboard(netText, coverage, estimate)
            local before = sent
            local message = slash("performance")
            local f = addon.configPanel
            local panel = f and f.performance
            check(message == "" and sent == before and panel and f:IsShown() and panel:IsShown()
                and panel.net:GetText() == netText and panel.coverage:GetText() == coverage
                and panel.estimate:GetText() == estimate, "performance snapshot: " .. netText .. " / " .. coverage)
            if f then f:Hide() end
        end
        dashboard("No costed sales", "No matched sales", "No estimate")
        local offer = resale(3, 1001)
        check(report(id).held == 1001, "a confirmed purchase is held cost, not a realized loss")
        local unit = post(offer)
        check(unit == 10000 and report(id).open == 3 and report(id).listed == 1001 and not report(id).net,
            "confirmed listing moves only paid cost into open stock; asking price earns nothing")
        fire("AUCTION_HOUSE_CLOSED")
        serverNow = serverNow + 3700
        inbox = { invoice(3, unit, 1500, 30) }
        fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE"); fire("MAIL_INBOX_UPDATE")
        local result = report(id)
        check(result.sold == 3 and result.cut == 1500 and result.proceeds == 28500 and result.cost == 1001
            and result.net == 27499 and result.open == 0, "one settled snipe: exclude deposit refund and cut once")
        dashboard("2g 74s 99c", "3 / 3 sold units costed", "No estimate")
        check(slash("profit " .. id):find(addon:FormatGold(27499), 1, true) and chatContains(name)
            and chatContains("7 days"), "item report names product and shows signed confirmed economics")
        check(sent == 1 and KwikCraftDB.ledger.received == 28530, "profit is read-only; preserve pooled ledger")
        resetBook()
        local splitPrice = post(resale(3, 1001))
        inbox = { invoice(1, splitPrice, 500, 10) }
        addon:ReadAuctionMail()
        local partial = report(id)
        check(partial.cost == 333 and partial.listed == 668 and partial.open == 2,
            "partial settlement keeps exact unallocated basis on the open units")
        local function returned(qty, cancelled)
            return { returned = true, qty = qty, money = 0, expires = serverNow + 30 * DAY,
                subject = (cancelled and "Auction cancelled: " or "Auction expired: ") .. name }
        end
        inbox = { returned(2) }
        addon:ReadAuctionMail(); addon:ReadAuctionMail()
        local expired = report(id)
        check(expired.net == 9147 and expired.lost == 20 and expired.open == 0 and expired.expired == 2,
            "a returned remainder loses only the remaining deposit, not the stock's purchase cost")
        resetBook()
        post(resale(3, 1001))
        for _, cancel in ipairs({ false, true }) do
            resetBook(); post(resale(3, 1001))
            inbox = { returned(3, cancel) }; inbox[1].subject = inbox[1].subject .. " (3)"
            addon:ReadAuctionMail(); addon:ReadAuctionMail()
            local settled = report(id)
            check(settled.open == 0 and settled.unknown == 0 and settled.lost == 30 and settled.name == name,
                "stacked return settles once with canonical name: " .. tostring(cancel))
        end
        resetBook(); post(resale(3, 1001))
        inbox = { returned(3) }; inbox[1].subject = inbox[1].subject .. " (2)"
        addon:ReadAuctionMail()
        check(report(id).open == 3, "a conflicting subject count cannot settle a stack")
        resetBook(); post(resale(3, 1001))
        inbox = { returned(3, true) }; addon:ReadAuctionMail()
        dashboard("No costed sales", "No matched sales", "No estimate")
        check(report(id).net == -30 and report(id).cancelled == 3, "cancellation loses one deposit and no units")
        resetBook()
        post(resale(3, 1001))
        inbox = { returned(3) }; inbox[1].reply = true; addon:ReadAuctionMail()
        check(report(id).open == 3 and not report(id).net, "ordinary mail cannot settle a post by subject")
        resetBook()
        post(resale(3, 1001))
        inbox = { invoice(1, 10000, 500, 10), invoice(2, 10000, 1000, 20) }
        addon:ReadAuctionMail()
        check(report(id).net == 27499 and report(id).cost == 1001, "split invoices conserve every copper")
        resetBook()
        post(resale(3, 1001))
        addon.auctionVisit = { kind = "blackwater" }
        post(resale(3, 500))
        inbox = { invoice(3, 10000, 1500, 30) }; addon:ReadAuctionMail()
        check(report(id).unknown == 3 and not report(id).net and report(id).open == 6,
            "identical posts at two houses cannot be silently assigned to the selected house")
        resetBook()
        post(resale(3, 1001))
        inbox = { invoice(3, 10000, 1500, 30) }
        addon.identitySessionKey = ALT; addon:InitDB(); addon:ReadAuctionMail()
        check(not report(id).net and report().unknown == 3, "another character's invoice cannot use this cost")
        addon.identitySessionKey = ME; addon:ReadAuctionMail()
        check(report(id).net == 27499, "identical mail from an alt cannot suppress the seller's receipt")
        serverNow = serverNow + 7 * DAY + 1
        check(not report(id).net and report(id).sold == 0, "dated profit ages out after a week; no backfill")
        for _, bad in ipairs({ "money", "count", "refund", "cut", "cod", "old", "price", "missing", "oversize" }) do
            resetBook()
            if bad == "missing" then deposit = nil end
            post(resale(3, 1001))
            local m = invoice(3, 10000, 1500, 30)
            if bad == "money" then m.money = 0
            elseif bad == "count" then m.qty = nil
            elseif bad == "refund" then m.refund, m.money = 25, 28525
            elseif bad == "cut" then m.cut = nil
            elseif bad == "cod" then m.cod = 10
            elseif bad == "old" then m.expires = m.expires - DAY
            elseif bad == "price" then m = invoice(3, 9999, 1500, 30)
            elseif bad == "oversize" then m = invoice(4, 10000, 2000, 30) end
            inbox = { m }; addon:ReadAuctionMail()
            check(not report(id).net and report(id).open == 3, "unreliable invoice remains unmatched: " .. bad)
        end
        resetBook()
        local abandoned = resale(3, 1001)
        price(id, 10001); assert(addon:ExecuteTaskPost(abandoned))
        check(report(id).open == 0 and report(id).held == 1001, "a click does not consume basis")
        addon:ResetPendingTransactions(); fire("AUCTION_HOUSE_AUCTION_CREATED", 432)
        check(report(id).open == 0 and report(id).held == 1001, "aborted post and stray success earn nothing")
        resetBook()
        bags[id] = 3
        post({ outputItemID = id, outputName = name, totalReagentCost = 200, avgMade = 1 })
        inbox = { invoice(3, 10000, 1500, 30) }; addon:ReadAuctionMail()
        check(report(id).unknown == 3 and not report(id).net and report(id).open == 0,
            "a plan price never becomes the actual cost of unknown inventory")
        check(slash("profit"):find("excluded", 1, true), "unpriced or ambiguous sales are disclosed")
        local casts = 0
        _G.C_TradeSkillUI = {
            GetBaseProfessionInfo = function() return { professionName = "Alchemy" } end,
            CraftRecipe = function(_, n) casts = casts + n end,
        }
        local function recipe(num, made)
            price(herb, 1000); price(vial, 30)
            return { taskType = addon.TASK_TYPES.PROFIT_CRAFT, profName = "Alchemy", apiType = "RECIPE",
                outputItemID = id, outputName = name, recipeName = name, recipeID = 8801, yieldVerified = true,
                ownerCharKey = ME, receiptKey = "First", avgMade = made or 1, batchCrafts = num, readyToCraft = true,
                shoppingList = { { itemID = herb, count = 1, requiredQty = num, unitPrice = 1000 },
                    { itemID = vial, count = 1, requiredQty = num, unitPrice = 30 } } }
        end
        local function craftBags(n, made)
            bags[herb], bags[vial] = bags[herb] - n, bags[vial] - n
            bags[id] = (bags[id] or 0) + n * (made or 1)
            fire("BAG_UPDATE", 0)
        end
        local function sell(task)
            local count = bags[id]
            local ask = post(task)
            inbox = { invoice(count, ask, 500 * count, 30) }
            addon:ReadAuctionMail()
            return report(id)
        end
        resetBook()
        local task = recipe(3)
        purchase(task, herb, 3, 1001); purchase(task, vial, 3, 90)
        check(addon:ExecuteTaskCraft(task) and casts == 3 and report(id).held == 0,
            "a craft request is not evidence of production")
        craftBags(1)
        check(report(id).held == 363 and report(herb).held == 668, "one completed cast moves its share of paid inputs")
        craftBags(2); fire("BAG_UPDATE", 0)
        check(report(id).held == 1091 and report(herb).held == 0, "bag-confirmed output receives the exact remainder")
        check(sell(task).net == 27409 and report(id).cost == 1091,
            "sold craft uses the two receipts, not estimated replacement prices")
        resetBook()
        task = recipe(2)
        bags[herb], bags[vial] = 2, 2
        assert(addon:ExecuteTaskCraft(task)); craftBags(2)
        local unpriced = sell(task)
        task.marketVisit = addon.auctionVisit
        local missing = addon:GetCraftReceipt(task)
        check(missing.missing == 2 and not missing.net, "replacement prices cannot plug a receipt gap")
        check(unpriced.unknown == 2 and not unpriced.net and unpriced.estimateNet == 16940,
            "unpriced ingredients only qualify for a separate replacement estimate")
        dashboard("No costed sales", "0 / 2 sold units costed", "1g 69s 40c on 2 units")
        local function mixedCosts()
            resetBook()
            local plan = recipe(3)
            bags[herb] = 1
            purchase(plan, herb, 2, 1001); purchase(plan, vial, 3, 90)
            check(report(herb).held == 1001, "a loose herb does not erase paid units")
            addon:WatchProfitCraft(plan, 3); craftBags(3)
            local mixed = sell(plan)
            check(not mixed.net and mixed.estimateNet == 26409 and mixed.estimated == 3,
                "only missing units use replacement estimates; partial costs never count as realized")
            resetBook(); plan = recipe(3)
            purchase(plan, herb, 2, 1001); bags[herb] = 3; fire("BAG_UPDATE", 0)
            slash("cost " .. herb .. " 3 0")
            check(report(herb).held == 1001, "whole-stack declaration cannot overwrite a partial receipt")
            slash("cost " .. herb .. " 1 5")
            purchase(plan, vial, 3, 90)
            addon:WatchProfitCraft(plan, 3); craftBags(1); craftBags(2)
            local topped = sell(plan)
            check(topped.cost == 1096 and topped.declared == 3, "declare only the missing remainder, retain rounding")
            resetBook(); plan = recipe(2)
            local other = recipe(3); other.receiptKey = "Second"
            addon:CreditPurchase(plan, herb, 2, 801, 0)
            addon:CreditPurchase(other, herb, 3, 1500, 0)
            bags[herb] = 5; fire("BAG_UPDATE", 0)
            purchase(plan, vial, 2, 65)
            addon:WatchProfitCraft(plan, 2); craftBags(2)
            check(report(herb).held == 1500 and report(id).held == 866,
                "separate simultaneous deliveries move only the crafting card's cost")
            resetBook(); plan = recipe(2)
            purchase(plan, herb, 2, 801); purchase(plan, vial, 2, 65)
            addon:CreditPurchase(other, herb, 3, 1500, 2)
            addon:WatchProfitCraft(plan, 2); craftBags(2)
            check(report(herb).held == 1500 and report(id).held == 866,
                "another delivery in transit cannot erase previously collected stock")
            bags[herb] = 3; fire("BAG_UPDATE", 0)
            check(report(herb).held == 1500, "a later pickup preserves its own receipt")
            resetBook(); plan = recipe(2)
            bags[herb] = 2
            addon:CreditPurchase(plan, herb, 2, 801, 2)
            purchase(plan, vial, 2, 65)
            addon:WatchProfitCraft(plan, 2); craftBags(2)
            check(report(herb).held == 801 and not sell(plan).net,
                "a craft cannot spend the basis of a parcel that hasn't arrived")
            resetBook(); plan = recipe(2)
            purchase(plan, herb, 2, 801); purchase(plan, vial, 2, 65)
            plan.marketVisit = addon.auctionVisit
            addon.auctionVisit = nil
            addon:WatchProfitCraft(plan, 2); craftBags(2)
            check(report(id).held == 866, "craft after leaving the AH retains the card venue for both receipts")
            resetBook(); plan = recipe(2)
            local cash, prev = 5000000, GetMoney
            _G.GetMoney = function() return cash end
            _G.GetMerchantNumItems = function() return 1 end
            _G.GetMerchantItemID = function() return vial end
            _G.C_MerchantFrame = { GetItemInfo = function()
                return { price = 54, stackCount = 2, hasExtendedCost = false } end }
            addon.CONFIG.VENDOR_PRICES[vial] = 30
            purchase(plan, herb, 2, 801)
            fire("MERCHANT_SHOW"); bags[vial], cash = 2, cash - 54
            fire("BAG_UPDATE", 0); fire("MERCHANT_CLOSED"); fire("MERCHANT_CLOSED")
            addon:WatchProfitCraft(plan, 2); craftBags(2)
            check(sell(plan).cost == 855, "observed vendor pack price beats the configured vial estimate")
            resetBook(); fire("MERCHANT_SHOW"); bags[vial], cash = 2, cash - 55; fire("MERCHANT_CLOSED")
            check(report(vial).held == 0, "an unexplained merchant cash delta cannot assign cost")
            resetBook(); _G.C_MerchantFrame.GetItemInfo = function()
                return { price = 54, stackCount = 2, hasExtendedCost = true } end
            fire("MERCHANT_SHOW"); bags[vial], cash = 2, cash - 54; fire("MERCHANT_CLOSED")
            check(report(vial).held == 0, "currency plus gold is not a cash-only reagent purchase")
            addon.CONFIG.VENDOR_PRICES[vial] = nil
            _G.GetMoney, _G.GetMerchantNumItems, _G.GetMerchantItemID, _G.C_MerchantFrame = prev, nil, nil, nil
        end
        mixedCosts()
        local function scoreCases()
            local function planned(n, sale, net, rate)
                local plan = recipe(n)
                plan.netOutputValue, plan.netProfit, plan.sellThrough = sale, net, rate
                return plan
            end
            local function made(plan, n)
                purchase(plan, herb, n, 1000 * n); purchase(plan, vial, n, 30 * n)
                assert(addon:ExecuteTaskCraft(plan))
            end
            resetBook()
            check(addon:GetScorecard().sold == 0 and addon:GetScorecard().verdict == "early", "no results, no verdict")
            local plan = planned(5, 10000, 8970, 0.8)
            made(plan, 5); craftBags(2)
            plan.netOutputValue, plan.netProfit = 1, 1 -- a later rescan can't rewrite the forecast
            craftBags(3)
            check(addon:GetScorecard().held == 5, "planned stock waits in bags, unscored")
            local ask = post(plan)
            check(addon:GetScorecard().open == 5 and addon:GetScorecard().sold == 0, "a listing is not a result")
            inbox = { invoice(2, ask, 1000, 10) }; addon:ReadAuctionMail()
            local s = addon:GetScorecard()
            check(s.sold == 2 and s.sale == 19000 and s.planSale == 20000 and s.net == 16940 and s.planNet == 17940
                and s.costed == 2 and s.open == 3 and s.verdict == "early", "partial sale scores only its share")
            inbox = { returned(3) }; addon:ReadAuctionMail()
            s = addon:GetScorecard()
            check(s.returned == 3 and s.net == 16920 and s.planNet == 17940 and s.planSale == 20000
                and s.sellPlan == 0.8 and s.sellActual == 0.4,
                "a return costs its deposit and counts against sell-through")
            check(s.items[1].id == id and s.items[1].sold == 2 and s.items[1].returned == 3, "misses name the item")

            resetBook()
            for i = 1, 3 do
                plan = planned(4, i == 1 and 11000 or 12000, 9000, 1)
                made(plan, 4); craftBags(4); sell(plan)
                serverNow = serverNow + 3600 -- mail with the same terms and expiry is one mail
            end
            s = addon:GetScorecard()
            check(s.sold == 12 and s.verdict == "below", "ten units over three listings earn a verdict")
            local rows = KwikCraftDB.chars[ME].profit.rows
            for _, row in ipairs(rows) do row.planSale = row.proceeds end
            check(addon:GetScorecard().verdict == "close", "matching the plan is close, not a win")
            for _, row in ipairs(rows) do row.planSale = 1000 end
            check(addon:GetScorecard().verdict == "above", "beating the plan is shown too")
            rows[1].time = serverNow - 7 * DAY - 1
            check(addon:GetScorecard().sold == 8, "scorecard keeps the same seven-day window")

            resetBook()
            plan = planned(2, 10000, 8970, 0.8)
            bags[herb], bags[vial] = 2, 2
            assert(addon:ExecuteTaskCraft(plan)); craftBags(2); sell(plan)
            s = addon:GetScorecard()
            check(s.sold == 2 and s.planSale == 20000 and s.costed == 0 and s.net == 0 and s.planNet == 0,
                "unknown cost still tests the price forecast, never the profit")
            resetBook()
            plan = planned(2, 10000, 8970, 0.8); plan.ownedMaterials = true
            bags[herb], bags[vial] = 2, 2
            addon:WatchProfitCraft(plan, 2); craftBags(2); sell(recipe(2))
            s = addon:GetScorecard()
            check(s.sold == 0 and s.unplanned == 2, "a materials check was never a recommendation")

            resetBook()
            local lotTask = { taskType = addon.TASK_TYPES.RESALE, outputItemID = id, outputName = name,
                outputUnitPrice = 12000, targetItemID = id, targetItemName = name, sellThrough = 0.5, depositLoss = 7 }
            purchase(lotTask, id, 3, 1001)
            sell(lotTask)
            s = addon:GetScorecard()
            check(s.planSale == 34200 and s.planNet == 34200 - 1001 - 21 and s.net == 28500 - 1001,
                "a snipe is judged on its own resale target, cost and expected deposits")

            resetBook()
            plan = planned(3, 10000, 8970, 0.8); made(plan, 3); craftBags(3); post(plan)
            serverNow = serverNow + 1800
            inbox = { returned(3) }; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
            bags[id] = 3; fire("BAG_UPDATE", 0)
            inbox = {}; fire("MAIL_INBOX_UPDATE"); fire("MAIL_CLOSED")
            sell(plan)
            s = addon:GetScorecard()
            check(s.sold == 3 and s.returned == 3 and s.planSale == 30000 and s.sellActual == 0.5,
                "a relisted lot keeps its original forecast")
            check(slash("scorecard") == "" and addon.configPanel.scorecard:IsShown()
                and not addon.configPanel.performance:IsShown()
                and addon.configPanel.scorecard.verdict:GetText():find("Too early", 1, true)
                and addon.configPanel.scorecard.sale:GetText() == "2g 85s  /  plan 3g"
                and addon.configPanel.scorecard.sell:GetText() == "50%  /  plan 80%",
                "scorecard page shows actual beside plan")
            addon.configPanel:Hide()
        end
        scoreCases()
        resetBook()
        task = recipe(2)
        bags[herb], bags[vial] = 2, 2
        check(slash("cost " .. herb .. " 3 0"):find("bag count", 1, true) and report(herb).held == 0,
            "a manual total requires the exact whole bag quantity")
        slash("cost " .. herb .. " 2 0"); slash("cost " .. vial .. " 2 60")
        check(report(vial).held == 60, "vendor receipt can be declared without changing the purchase ledger")
        assert(addon:ExecuteTaskCraft(task)); craftBags(2)
        local declared = sell(task)
        check(declared.net == 18940 and declared.declared == 2 and declared.rawDelta == 17043,
            "explicit zero-cash herbs do not erase the separate after-cut raw-material comparison")
        resetBook()
        task = recipe(1, 2)
        purchase(task, herb, 1, 970); purchase(task, vial, 1, 31)
        slash("cost " .. herb .. " 1 0")
        check(report(herb).held == 970, "cannot replace a confirmed receipt with a manual zero")
        assert(addon:ExecuteTaskCraft(task)); craftBags(1, 2)
        check(sell(task).net == 17999, "multi-output craft allocates one cast's inputs across both units")
        for _, fault in ipairs({ "different recipe", "different house", "intermediate", "mixed", "missing input",
            "wrong yield", "cancelled", "stale", "banked", "replaced", "unverified yield" }) do
            resetBook()
            task = recipe(2)
            purchase(task, herb, 2, 1001); purchase(task, vial, 2, 60)
            if fault == "different recipe" then task.receiptKey = "Another"
            elseif fault == "different house" then addon.auctionVisit = { kind = "blackwater" }
            elseif fault == "intermediate" then task.shoppingList[1].viaItemID = 83838
            elseif fault == "mixed" then bags[id] = 1
            elseif fault == "unverified yield" then task.yieldVerified = false
            elseif fault == "banked" then bags[herb] = 0
            elseif fault == "replaced" then bags[herb] = 0; fire("BAG_UPDATE", 0); bags[herb] = 2 end
            if fault == "different recipe" then
                check(not addon:ExecuteTaskCraft(task), "a different card cannot craft from reserved inputs")
                addon:WatchProfitCraft(task, 2) -- also check the independent reporting guard below
            else
                assert(addon:ExecuteTaskCraft(task))
            end
            if fault == "cancelled" then serverNow = serverNow + DAY end
            if fault == "stale" then addon:ResetPendingTransactions(); serverNow = serverNow + 3600 end
            bags[id], bags[herb] = (bags[id] or 0) + (fault == "wrong yield" and 3 or 2), 0
            if fault ~= "missing input" then bags[vial] = 0 end
            fire("BAG_UPDATE", 0)
            check(not sell(task).net, "never convert uncertain craft evidence to realized profit: " .. fault)
        end
        resetBook()
        local function evaluate()
            local brew = { name = name, skillType = "trivial", recipeID = 8801, avgMade = 1,
                yieldVerified = true, reagents = { { itemID = herb, count = 1 }, { itemID = vial, count = 1 } } }
            KwikCraftDB.chars[ME].professions.Alchemy = {
                curRank = 300, maxRank = 300, recipes = { [id] = brew } }
            price(herb, 1000); price(vial, 30); price(id, 100000)
            addon:EvaluateTasks()
            return assert(findTask(name))
        end
        -- Drive the same Blizzard call signatures used by Auctionator and the native UI.
        do
            local api, cb, oldHook = C_AuctionHouse, {}, _G.hooksecurefunc
            local external = { "PostCommodity", "PostItem", "ConfirmPostCommodity", "ConfirmPostItem",
                "PlaceBid", "StartCommoditiesPurchase",
                "ConfirmCommoditiesPurchase", "CancelCommoditiesPurchase", "CancelAuction" }
            local restore = {}
            for _, k in ipairs(external) do
                restore[k] = api[k]
                api[k] = api[k] or function() end
            end
            _G.hooksecurefunc = function(_, k, callback)
                assert(not cb[k], "duplicate observer")
                cb[k] = callback
            end
            addon:InstallObserverHooks(); addon:InstallObserverHooks()
            _G.hooksecurefunc = oldHook
            local function nativeBuy(item, n, total)
                cb.StartCommoditiesPurchase(item, n)
                fire("COMMODITY_PRICE_UPDATED", math.ceil(total / n), total)
                cb.ConfirmCommoditiesPurchase(item, n)
                fire("COMMODITY_PURCHASE_SUCCEEDED"); fire("COMMODITY_PURCHASE_SUCCEEDED")
                bags[item] = (bags[item] or 0) + n
                fire("BAG_UPDATE", 0)
            end
            local loc = { GetItemID = function() return id end }
            local function nativePost(n, askPrice, first)
                cb.PostCommodity(loc, 1, n, askPrice)
                nextID = nextID + 1
                if first then fire("AUCTION_HOUSE_AUCTION_CREATED", nextID) end
                bags[id] = bags[id] - n; fire("BAG_UPDATE", 0)
                fire("AUCTION_HOUSE_AUCTION_CREATED", nextID)
            end
            resetBook(); evaluate()
            local function book() return KwikCraftDB.chars[ME].profit end
            nativeBuy(herb, 5, 5001); nativeBuy(vial, 5, 150)
            check(report(herb).held == 5001 and KwikCraftDB.ledger.spent == 5151,
                "an exact outside quote, confirm and success records once; unit rounding is not cost")
            local visit = addon.auctionVisit
            addon.auctionVisit = nil
            cb.CraftRecipe(8801, 5); craftBags(2); craftBags(3)
            addon.auctionVisit = visit
            check(report(id).held == 5151 and report(herb).held == 0, "native crafts need matching input and output")
            nativePost(5, 10000, true)
            check(report(id).listed == 5151 and report(id).open == 5 and KwikCraftDB.ledger.posts == 5,
                "outside listing with creation before bag change records only once")
            local savedOwned = api.GetOwnedAuctions
            api.GetOwnedAuctions = function() return { { auctionID = nextID, itemKey = { itemID = id },
                quantity = 5, status = 0, buyoutAmount = 10000 } } end
            fire("OWNED_AUCTIONS_UPDATED")
            local listing = addon:GetMarketData().ownedAuctions[id]
            check(listing and listing.quantity == 5 and not listing.isUndercut,
                "outside listings count but cannot cancel")
            local marketPrice = addon:GetMarketData().prices[id]
            price(id, 10000); fire("OWNED_AUCTIONS_UPDATED")
            listing = addon:GetMarketData().ownedAuctions[id]
            check(listing.liveQty == 5 and listing.undercutQty == 0,
                "an outside listing at the market is still selling")
            price(id, 9999); fire("OWNED_AUCTIONS_UPDATED")
            listing = addon:GetMarketData().ownedAuctions[id]
            check(listing.liveQty == 0 and listing.undercutQty == 5 and listing.quantity == 5
                and not listing.isUndercut and addon:GetListedQuantity(id) == 0,
                "an undercut outside listing frees the batch but cannot be cancelled")
            addon:GetMarketData().prices[id] = marketPrice
            api.GetOwnedAuctions = savedOwned
            cb.CancelAuction(nextID)
            check(not book().posts[nextID].cancelled, "cancel click is not proof")
            fire("AUCTION_CANCELED", nextID); fire("AUCTION_CANCELED", nextID)
            check(book().posts[nextID].cancelled and report(id).lost == 0, "cancel waits for deposit evidence")
            inbox = { returned(5, true) }; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
            inbox = {}; fire("MAIL_INBOX_UPDATE"); bags[id] = 5; fire("BAG_UPDATE", 0); fire("MAIL_CLOSED")
            serverNow = serverNow + 1200
            nativePost(5, 10000)
            inbox = { invoice(5, 10000, 2500, 30) }; addon:ReadAuctionMail(); addon:ReadAuctionMail()
            check(report(id).net == 42319 and report(id).cancelled == 5 and report(id).sold == 5,
                "native buy/craft/cancel/pickup/relist expends basis and each lost deposit exactly once")
            for _, fault in ipairs({ "missing", "other", "notConfirmed", "failed", "duplicate", "expired", "visit",
                "overlap", "cancelled", "house" }) do
                resetBook()
                cb.StartCommoditiesPurchase(herb, 2)
                if fault ~= "missing" then fire("COMMODITY_PRICE_UPDATED", 25, 50) end
                if fault == "duplicate" then fire("COMMODITY_PRICE_UPDATED", 25, 50) end
                if fault == "overlap" then cb.StartCommoditiesPurchase(herb, 2)
                    fire("COMMODITY_PRICE_UPDATED", 25, 50) end
                if fault ~= "notConfirmed" then cb.ConfirmCommoditiesPurchase(fault == "other" and vial or herb, 2) end
                if fault == "failed" then fire("COMMODITY_PURCHASE_FAILED") end
                if fault == "cancelled" then cb.CancelCommoditiesPurchase() end
                if fault == "expired" then serverNow = serverNow + 600 end
                if fault == "visit" then addon.auctionVisit = { kind = "faction" } end
                if fault == "house" then addon.auctionVisit.kind = "blackwater" end
                fire("COMMODITY_PURCHASE_SUCCEEDED")
                check(report(herb).held == 0 and (KwikCraftDB.ledger.spent or 0) == 0,
                    "do not claim outside purchase: " .. fault)
            end
            resetBook()
            local key = { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
            api.GetAuctionInfoByID = function() return { itemKey = key, buyoutAmount = 400 } end
            api.GetNumItemSearchResults = function() return 1 end
            api.GetItemSearchResultInfo = function() return { auctionID = 455, itemKey = key, quantity = 1,
                buyoutAmount = 400, containsOwnerItem = false, containsAccountItem = false } end
            api.GetItemKeyFromItem = function() return key end
            key.itemSuffix = 7
            cb.PlaceBid(455, 400); fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 455)
            check(report(id).held == 0, "random suffix cannot be collapsed into a plain item")
            key.itemSuffix = nil
            cb.PlaceBid(455, 400); fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 455)
            check(report(id).held == 0, "incomplete buyout key is unknown")
            key.itemSuffix = 0
            cb.PlaceBid(455, 200); fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 455)
            check(report(id).held == 0, "a bid is not a buyout")
            cb.PlaceBid(455, 400); fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 456)
            check(report(id).held == 0, "item buyout needs the same ID")
            fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 455); fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 455)
            bags[id] = 1; fire("BAG_UPDATE", 0)
            check(report(id).held == 400 and KwikCraftDB.ledger.spent == 400, "exact cached buyout confirmed once")
            api.CalculateItemDeposit = function() return deposit end
            cb.PostItem(loc, 1, 1, nil, 10000); bags[id] = 0; fire("BAG_UPDATE", 0)
            fire("AUCTION_HOUSE_AUCTION_CREATED", 99081)
            check(report(id).listed == 400, "native single item listing keeps buyout cost")
            api.GetAuctionInfoByID, api.GetNumItemSearchResults, api.GetItemSearchResultInfo = nil, nil, nil
            resetBook(); bags[id] = 1; key.itemLevel = 25
            cb.PostItem(loc, 1, 1, nil, 10000); bags[id] = 0; fire("BAG_UPDATE", 0)
            fire("AUCTION_HOUSE_AUCTION_CREATED", 99083)
            check(report(id).open == 0, "nonflat item listing is not merged by ID")
            api.GetItemKeyFromItem = nil
            api.CalculateItemDeposit = nil
            resetBook(); bags[id] = 1
            cb.PostCommodity(loc, 1, 1, 10000); fire("AUCTION_HOUSE_AUCTION_CREATED", 99082)
            check(report(id).open == 0, "creation without bag or owned corroboration is not attached")
            fire("AUCTION_HOUSE_SHOW_ERROR"); bags[id] = 0; fire("BAG_UPDATE", 0)
            check(report(id).open == 0, "late bag delta cannot revive a rejected listing")
            resetBook(); evaluate()
            check(not KwikCraftDB.chars[ME].flight, "recorder is off and unallocated by default")
            slash("trace on")
            nativeBuy(herb, 5, 5001); nativeBuy(vial, 5, 150)
            cb.CraftRecipe(8801, 5); craftBags(2); craftBags(3)
            nativePost(5, 10000)
            local traceAuction = nextID
            inbox = { invoice(2, 10000, 1000, 10) }; addon:ReadAuctionMail()
            inbox = { invoice(3, 10000, 1500, 20) }; addon:ReadAuctionMail()
            cb.StartCommoditiesPurchase(herb, 5); fire("COMMODITY_PURCHASE_FAILED")
            inbox = { invoice(2, 20000, 2000, 30) }; addon:ReadAuctionMail()
            local summary = report(id)
            check(summary.seen == 7 and summary.matched == 5 and summary.sold == 5 and summary.reasons.NO_POST == 2,
                "distinguish unlinked sale mail from matched unpriced and costed sales")
            local secret = "not-for-export"
            addon:TraceTrade(secret, { id = secret, name = secret, qty = secret })
            slash("trace off"); slash("replay")
            check(addon.reportPanel.heading and addon.reportPanel.heading:GetText() == "Flight recorder"
                and addon.reportPanel.help:GetText():find("prices", 1, true),
                "copy panel distinguishes the optional financial trace from a normal bug report")
            local text = addon.reportPanel.box:GetText()
            check(text:match("^KC1 ") and text:find(" SOLD ") and text:find(" FAILED ") and text:find(" NO_POST ")
                and not text:find(ME, 1, true) and not text:find(secret, 1, true) and not text:find(name, 1, true)
                and not text:find(tostring(traceAuction), 1, true) and not text:find(tostring(serverNow), 1, true),
                "trace uses validated codes, relative times and local references only")
            if arg and arg[1] == "--trace-fixture" then print(text) end
            local reportText = addon:BuildReport()
            check(reportText:find("Passive hooks: 10", 1, true), "bug report shows which observer hooks installed")
            check(reportText:find("NO_POST=2", 1, true) and not reportText:find("KC1", 1, true),
                "report gives coverage and reasons without embedding private trace")
            addon:TraceTrade("ERROR"); check(addon:ExportFlight() == text, "off freezes recording")
            slash("trace on")
            for _ = 1, 220 do addon:TraceTrade("ERROR") end
            check(addon:ExportFlight():match("^KC1 192 [1-9]") and #KwikCraftDB.chars[ME].flight.rows == 192,
                "per-character recorder bounded with explicit loss flag")
            slash("trace clear")
            check(addon:ExportFlight() == "KC1 0 0" and report(id).sold == 5,
                "clearing trace leaves settlement records intact")
            addon.reportPanel:Hide(); resetBook()
            local function outsideSeries(cost, expected)
                resetBook(); local goal = evaluate()
                local keyBefore = goal.receiptKey
                for i = 1, 3 do
                    nativeBuy(herb, 2, cost); nativeBuy(vial, 2, 60)
                    cb.CraftRecipe(8801, 2); craftBags(2)
                    if i == 2 then post(recipe(2)) else nativePost(2, 10000, i == 1) end
                    serverNow = serverNow + 5400
                    inbox = { invoice(2, 10000, 1000, 30) }; addon:ReadAuctionMail()
                    if i < 3 then check(not evaluate().profitSignal, "outside sample still too small") end
                    if i == 1 then serverNow = serverNow + DAY end
                end
                local ranked = evaluate()
                local boost = ranked.profitSignal
                check(boost and boost.percent == expected and boost.outside == 6 and boost.count == 3
                    and ranked.receiptKey == keyBefore, "native craft outcomes reach the canonical product rank")
                check(addon:GetScorecard().unplanned == 6 and addon:GetScorecard().costed == 0,
                    "actual outside sale history is not a KwikCraft forecast")
                local max, n, margin = ranked.maxUnitBuy, ranked.batchCrafts, ranked.batchNetProfit
                local hover = addon.directorFrame.cards[1]
                hover.task = ranked; addon.activeBucket = "CRAFT"; hover:GetScript("OnEnter")(hover)
                check(table.concat(tooltipLines, " | "):find("6 included outside activity", 1, true),
                    "rank tooltip discloses outside evidence")
                hover:GetScript("OnLeave")(hover)
                book().truncated = serverNow
                local plain = evaluate()
                check(not plain.profitSignal and plain.maxUnitBuy == max and plain.batchCrafts == n
                    and plain.batchNetProfit == margin, "rank is not authority and incomplete weeks do not rank")
                book().truncated = nil
                book().rows[1].manual = true
                check(not evaluate().profitSignal, "removing declared basis drops below sample threshold")
                book().rows[1].manual, book().rows[1].cost = nil, nil
                check(not evaluate().profitSignal, "incomplete basis cannot complete a sample")
                addon.auctionVisit = { kind = "blackwater" }
                check(not evaluate().profitSignal, "external evidence never crosses selling houses")
            end
            outsideSeries(2000, 5); outsideSeries(22000, -10)
            resetBook()
            -- Native confirmation dialogs re-submit the same arguments, sometimes much later.
            resetBook(); bags[id] = 2
            cb.PostCommodity(loc, 1, 2, 10000); serverNow = serverNow + 120
            cb.ConfirmPostCommodity(loc, 1, 2, 10000)
            nextID = nextID + 1; bags[id] = 0; fire("BAG_UPDATE", 0)
            fire("AUCTION_HOUSE_AUCTION_CREATED", nextID)
            check(report(id).open == 2, "confirmation refreshes the intent, never settles it by itself")
            resetBook(); bags[id] = 2
            cb.PostCommodity(loc, 1, 2, 10000); fire("AUCTION_HOUSE_POST_ERROR")
            bags[id] = 0; fire("BAG_UPDATE", 0); fire("AUCTION_HOUSE_AUCTION_CREATED", 2222)
            check(report(id).open == 0, "post error clears attribution before late creation")
            resetBook(); cb.StartCommoditiesPurchase(herb, 2); fire("COMMODITY_PRICE_UPDATED", 25, 50)
            cb.ConfirmCommoditiesPurchase(herb, 2); fire("COMMODITY_PURCHASED", vial, 2)
            fire("COMMODITY_PURCHASE_SUCCEEDED")
            check(report(herb).held == 0, "positive purchase evidence for another item rejects this quote")
            resetBook(); evaluate(); nativeBuy(herb, 2, 1001); nativeBuy(vial, 2, 60)
            local explicit = { { reagent = { itemID = herb }, quantity = 1, dataSlotIndex = 1 },
                { reagent = { itemID = vial }, quantity = 1, dataSlotIndex = 2 } }
            cb.CraftRecipe(8801, 2, explicit, 1, nil, false); craftBags(2)
            check(report(id).held == 1061, "matching native allocations are eligible for exact craft verification")
            resetBook(); evaluate(); nativeBuy(herb, 2, 1001); nativeBuy(vial, 2, 60)
            explicit[1].quantity = 2
            cb.CraftRecipe(8801, 2, explicit, 1, nil, false); craftBags(2)
            check(report(id).held == 0, "a reagent selection which differs from the recipe cannot mint paid output")
            resetBook(); evaluate(); nativeBuy(herb, 2, 1001); nativeBuy(vial, 2, 60)
            cb.CraftRecipe(8801, 2); craftBags(2); nativePost(2, 10000)
            fire("AUCTION_CANCELED", nextID)
            inbox = { returned(1, true), invoice(1, 10000, 500, 15) }
            inbox[2].expires = inbox[2].expires + 0.5
            addon:ReadAuctionMail()
            check(report(id).cancelled == 1 and report(id).sold == 1 and report(id).lost == 15,
                "a partial sale can predate a cancellation, including fractional mail expiry")
            resetBook(); local plan = evaluate(); plan.apiType = "RECIPE"
            local amt = plan.batchCrafts
            nativeBuy(herb, amt, 1000 * amt); nativeBuy(vial, amt, 30 * amt)
            local direct = recipe(amt); direct.receiptKey = plan.receiptKey
            local originalCraft, originalPost = C_TradeSkillUI.CraftRecipe, api.PostCommodity
            C_TradeSkillUI.CraftRecipe = function(...) originalCraft(...); cb.CraftRecipe(...) end
            api.PostCommodity = function(...) originalPost(...); cb.PostCommodity(...) end
            direct.netOutputValue, direct.netProfit = 9500, 8470
            assert(addon:ExecuteTaskCraft(direct)); craftBags(amt)
            local priceEach = post(direct)
            inbox = { invoice(amt, priceEach, amt * 500, 30) }; addon:ReadAuctionMail()
            check(report(id).sold == amt and report(id).outside == amt and KwikCraftDB.ledger.posts == amt
                and addon:GetScorecard().costed == amt, "KwikCraft post-hooks do not duplicate a mixed purchase plan")
            C_TradeSkillUI.CraftRecipe, api.PostCommodity = originalCraft, originalPost
            resetBook()
            resetBook(); evaluate(); slash("trace on")
            nativeBuy(herb, 2, 1001); nativeBuy(vial, 2, 60)
            cb.CraftRecipe(8801, 2); fire("TRADE_SKILL_CRAFT_BEGIN", 8801); craftBags(2)
            price(id, 10001); local sentBefore = sent
            cb.PostCommodity(loc, 1, 2, 10000)
            check(not addon:ExecuteTaskPost(recipe(2)) and sent == sentBefore,
                "an external post pending confirmation blocks an overlapping KwikCraft post")
            nextID = nextID + 1
            bags[id] = 0; fire("BAG_UPDATE", 0); fire("AUCTION_HOUSE_AUCTION_CREATED", nextID)
            fire("AUCTION_CANCELED", nextID)
            inbox = { returned(1, true), invoice(1, 10000, 500, 15) }; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
            bags[id] = 1; fire("BAG_UPDATE", 0); inbox = {}; fire("MAIL_INBOX_UPDATE"); fire("MAIL_CLOSED")
            serverNow = serverNow + 7200
            nativePost(1, 11000); inbox = { invoice(1, 11000, 550, 30) }; addon:ReadAuctionMail()
            check(report(id).net == 18874 and report(id).open == 0, "partial sale before cancel, then relist")
            if arg and arg[1] == "--cancel-fixture" then print(addon:ExportFlight()) end
            resetBook(); bags[id] = 5
            nativePost(5, 10000); fire("AUCTION_CANCELED", nextID)
            check(book().posts[nextID].cancelled, "the client reports a cancellation")
            inbox = { invoice(5, 10000, 2500, 30) }; addon:ReadAuctionMail()
            check(report(id).matched == 5 and report(id).open == 0 and not book().posts[nextID],
                "a full sale invoice outranks an earlier cancellation event")
            do -- relisting: which listing came back, and does its cost come along?
                local owned, full = {}, true
                local savedList, savedFull = api.GetOwnedAuctions, api.HasFullOwnedAuctionResults
                api.GetOwnedAuctions = function() return owned end
                api.HasFullOwnedAuctionResults = function() return full end
                local function showOwned(...)
                    owned = {}
                    for i, auction in ipairs({ ... }) do
                        owned[i] = { auctionID = auction, itemKey = { itemID = id },
                            quantity = 1, status = 0, buyoutAmount = 1 }
                    end
                    fire("OWNED_AUCTIONS_UPDATED")
                end
                local function stack(n, paid, ask)
                    addon:BeginProfitMail()
                    book().stock[id] = { qty = n, cost = paid, time = serverNow, source = "resale", market = "faction" }
                    bags[id] = n; nativePost(n, ask or 10000)
                    return nextID
                end
                local function back(n, size, ago)
                    local mail = returned(n, true)
                    mail.subject, mail.expires = mail.subject .. " (" .. (size or n) .. ")", mail.expires - (ago or 0)
                    return mail
                end
                local function read(...) inbox = { ... }; fire("MAIL_INBOX_UPDATE") end
                local function heldCost() return report(id).held end

                resetBook()
                stack(20, 111); serverNow = serverNow + 30000
                stack(20, 222); serverNow = serverNow + 30000
                local latest = stack(20, 333); serverNow = serverNow + 600
                showOwned(latest)
                check(book().posts[latest].live and not book().posts[latest].gone and book().posts[latest - 1].gone,
                    "a complete owned list marks listings that no longer exist")
                full = false; serverNow = serverNow + 60; showOwned(1)
                check(not book().posts[latest].gone, "a partial owned list proves nothing")
                full = true; showOwned()
                check(not book().posts[latest].gone, "an empty owned list proves nothing")
                serverNow = serverNow + 600; showOwned(1)
                fire("MAIL_SHOW"); read(back(20, 20, 5))
                read(); bags[id] = 20; fire("BAG_UPDATE", 0); fire("MAIL_CLOSED")
                check(heldCost() == 333 and report(id).unknown == 0, "a return goes to the listing that just ended")
                nativePost(20, 9000); inbox = { invoice(20, 9000, 9000, 30) }; addon:ReadAuctionMail()
                check(report(id).sold == 20 and report(id).cost == 333, "a relisted stack sells with its original cost")

                resetBook()
                stack(20, 111); local old = nextID; stack(20, 222); serverNow = serverNow + 600
                showOwned(nextID); fire("MAIL_SHOW"); read(); serverNow = serverNow + 7300; read(); read()
                check(not book().posts[old] and book().posts[nextID] and report(id).open == 20,
                    "a listing with no mail long after it ended is retired")
                showOwned(nextID); fire("MAIL_CLOSED")

                resetBook()
                stack(80, 8000); serverNow = serverNow + 600
                local parcel = back(80)
                parcel.stacks, parcel.attached = {}, 16
                for i = 1, 16 do parcel.stacks[i] = 5 end
                fire("MAIL_SHOW"); read(parcel)
                check(report(id).cancelled == 80 and report(id).open == 0 and KwikCraftDB.sales[id].cancelled == 80,
                    "a return split over many attachments counts once, in full")
                for i = 16, 1, -1 do
                    parcel.stacks[i], parcel.attached = nil, i - 1
                    if i % 2 == 0 then bags[id] = (bags[id] or 0) + 5; fire("BAG_UPDATE", 0) end
                    if i == 1 then read() else read(parcel) end
                    if i % 2 == 1 then bags[id] = (bags[id] or 0) + 5; fire("BAG_UPDATE", 0) end
                end
                fire("MAIL_CLOSED")
                check(bags[id] == 80 and heldCost() == 8000 and report(id).unpriced == 0
                    and report(id).cancelled == 80 and KwikCraftDB.sales[id].cancelled == 80,
                    "taking the stacks one by one keeps the whole cost and adds no returns")

                resetBook()
                stack(80, 8000)
                parcel = back(80); parcel.stacks, parcel.attached = { [16] = 5 }, 1
                fire("MAIL_SHOW"); read(parcel); read(); bags[id] = 80; fire("BAG_UPDATE", 0); fire("MAIL_CLOSED")
                check(heldCost() == 0 and report(id).cancelled == 80 and report(id).open == 0,
                    "stacks taken before the first read get no guessed cost")
                resetBook()
                stack(80, 8000)
                parcel = back(80); parcel.stacks, parcel.attached = { 5, 5 }, 16
                fire("MAIL_SHOW"); read(parcel); fire("MAIL_CLOSED")
                check(report(id).open == 80, "a mail whose attachments are still loading is not a return yet")

                resetBook()
                stack(80, 8000); read(back(5))
                check(report(id).open == 80 and report(id).unknown == 5,
                    "a smaller return needs proof its listing ended")
                resetBook()
                stack(80, 8000); stack(5, 100); serverNow = serverNow + 600; showOwned(1)
                fire("MAIL_SHOW"); read(back(5)); fire("MAIL_CLOSED")
                check(report(id).open == 80 and book().returns[id].cost == 100,
                    "a listing of exactly that size is matched before part of a larger one")
                resetBook()
                stack(4, 400); inbox = { invoice(2, 10000, 1000, 15) }; addon:ReadAuctionMail()
                fire("MAIL_SHOW"); read(back(2)); fire("MAIL_CLOSED")
                check(report(id).open == 0 and report(id).cancelled == 2 and book().returns[id].cost == 200,
                    "what is left of a partly sold listing comes back under its own count")
                resetBook()
                stack(80, 8000); serverNow = serverNow + 600; showOwned(1)
                fire("MAIL_SHOW"); read(back(5))
                read(); bags[id] = 5; fire("BAG_UPDATE", 0)
                check(heldCost() == 500 and report(id).open == 75 and report(id).cancelled == 5,
                    "the unsold part of a stack returns with its share of the cost")
                read(invoice(75, 10000, 37500, 30)); fire("MAIL_CLOSED")
                check(report(id).sold == 75 and report(id).cost == 7500 and report(id).open == 0,
                    "the invoice for the sold part still matches after the return")

                resetBook()
                stack(20, 100); stack(20, 300); serverNow = serverNow + 600
                fire("MAIL_SHOW"); read(back(20), back(20))
                check(report(id).open == 0, "equal stacks that all came back need no telling apart")
                read(back(20)); check(heldCost() == 0, "mail leaving the inbox is not yet in the bags")
                bags[id] = 20; fire("BAG_UPDATE", 0)
                check(heldCost() == 200, "collecting one of two stacks moves half of their cost")
                bags[id] = 40; fire("BAG_UPDATE", 0); read(); fire("MAIL_CLOSED")
                check(heldCost() == 400 and report(id).unpriced == 0, "bags may update before the inbox")

                resetBook()
                stack(20, 100); stack(20, 300); serverNow = serverNow + 600
                fire("MAIL_SHOW"); read(back(20)); fire("MAIL_CLOSED")
                check(report(id).unknown == 20 and report(id).open == 40, "one of two differing stacks is not guessed")
                resetBook()
                stack(20, 100); stack(20, 300); fire("AUCTION_CANCELED", nextID)
                fire("MAIL_SHOW"); read(back(20)); fire("MAIL_CLOSED")
                check(report(id).unknown == 0 and book().returns[id].cost == 300,
                    "the cancel moment tells them apart")
                serverNow = serverNow + 3600
                fire("MAIL_SHOW"); read(back(20, 20, 3600))
                read(); bags[id] = 20; fire("BAG_UPDATE", 0); fire("MAIL_CLOSED")
                check(heldCost() == 300, "a return left in the mail keeps its cost for a later visit")

                resetBook()
                local ended = stack(20, 100); stack(20, 300); serverNow = serverNow + 600
                showOwned(ended, nextID); serverNow = serverNow + 100; showOwned(nextID)
                fire("MAIL_SHOW"); read(back(20, 20, 100)); fire("MAIL_CLOSED")
                check(book().returns[id].cost == 100 and book().posts[nextID], "a listing still up did not come back")

                resetBook()
                local clientInfo, label = GetItemInfo, addon.itemNames[id]
                _G.GetItemInfo = function(item) if item == id then return name end return clientInfo(item) end
                addon.itemNames[id] = "Transmute: " .. name
                stack(2, 500)
                check(book().posts[nextID].name == name and KwikCraftDB.postedNames[name] == id,
                    "an outside listing is filed under the name its mail will use")
                book().posts[nextID].name = "Transmute: " .. name; KwikCraftDB.postedNames = {}
                showOwned(nextID)
                inbox = { invoice(2, 10000, 1000, 30) }; addon:ReadAuctionMail()
                check(report(id).sold == 2 and report(id).cost == 500,
                    "a listing saved under a recipe name is repaired")
                stack(3, 600)
                book().posts[nextID].name = "Transmute: " .. name; KwikCraftDB.postedNames = {}
                inbox = { invoice(3, 10000, 1500, 30) }; addon:ReadAuctionMail()
                check(report(id).sold == 5 and report(id).cost == 1100 and report(id).unknown == 0,
                    "and so it is when the mailbox is opened before the auction house")
                _G.GetItemInfo, addon.itemNames[id] = clientInfo, label

                resetBook(); stack(20, 100)
                fire("MAIL_SHOW"); read(back(20)); fire("MAIL_CLOSED")
                bags[id] = 20; fire("BAG_UPDATE", 0); fire("MAIL_SHOW"); read(); fire("MAIL_CLOSED")
                check(heldCost() == 0 and not book().returns[id], "stock collected unseen gets no cost")
                resetBook(); stack(20, 100)
                fire("MAIL_SHOW"); read(back(20), back(5))
                read(); bags[id] = 25; fire("BAG_UPDATE", 0); fire("MAIL_CLOSED")
                check(heldCost() == 100 and report(id).unpriced > 0,
                    "an unknown stack beside it is not given a full cost")
                resetBook(); stack(20, 100)
                fire("MAIL_SHOW"); read(back(20)); read(); fire("MAIL_CLOSED"); bags[id] = 20; fire("BAG_UPDATE", 0)
                check(heldCost() == 100, "bags may catch up just after the mailbox closes")
                api.GetOwnedAuctions, api.HasFullOwnedAuctionResults = savedList, savedFull
                inbox = {}
            end
            resetBook(); evaluate(); slash("trace on")
            nativeBuy(herb, 2, 1001); nativeBuy(vial, 2, 60)
            cb.CraftRecipe(8801, 2); fire("TRADE_SKILL_CRAFT_BEGIN", 9999); craftBags(2)
            check(report(id).held == 0 and addon:ExportFlight():find(" CONFLICT "),
                "mismatched native spell evidence invalidates queued craft")
            resetBook(); evaluate(); slash("trace on")
            nativeBuy(herb, 2, 1001); nativeBuy(vial, 2, 60)
            cb.CraftRecipe(8801, 2); bags[id] = 2; fire("BAG_UPDATE", 0)
            check(report(id).held == 0 and addon:ExportFlight():find(" GAP "),
                "unmatched output explains why no cost was minted")
            resetBook()
            resetBook(); bags[id] = 2
            local origItemAPI = _G.C_Item
            _G.C_Item = { GetItemID = function() return id end }
            cb.PostCommodity({ bagID = 0, slotIndex = 1 }, 1, 2, 10000)
            _G.C_Item = origItemAPI
            nextID = nextID + 1; fire("AUCTION_HOUSE_AUCTION_CREATED", nextID)
            api.GetOwnedAuctions = function() return { { auctionID = nextID, itemKey = { itemID = id },
                quantity = 2, status = 0, buyoutAmount = 10000 } } end
            fire("OWNED_AUCTIONS_UPDATED"); fire("OWNED_AUCTIONS_UPDATED")
            check(report(id).open == 2 and KwikCraftDB.ledger.posts == 2,
                "C_Item fallback and same-ID owned evidence can settle before bag updates")
            api.GetOwnedAuctions = savedOwned
            resetBook(); addon.auctionVisit = {}
            nativeBuy(herb, 2, 1000)
            check(report(herb).held == 0, "no default invented in ask-each-visit mode")
            resetBook(); bags[id] = 2
            cb.PostCommodity(loc, 1, 2, 10000); addon.auctionVisit = { kind = "blackwater" }
            bags[id] = 0; fire("BAG_UPDATE", 0); fire("AUCTION_HOUSE_AUCTION_CREATED", 123456)
            check(report(id).open == 0, "wrong visit cannot inherit another house's post")
            resetBook()
            for _, k in ipairs(external) do api[k] = restore[k] end
            resetBook()
        end
        do
            local function brewed(n, start)
                resetBook(); bags[id] = start
                local batch = recipe(n)
                purchase(batch, herb, n, 1001); purchase(batch, vial, n, 60)
                addon:WatchProfitCraft(batch, n); craftBags(n)
                return batch
            end
            local batch = brewed(2, 1)
            check(report(id).held == 1061 and report(id).unpriced == 1,
                "unpriced old output must not wipe paid craft cost or acquire a price")
            local mix = sell(batch)
            check(not mix.net and mix.excludedCost == 1061 and mix.unknown == 3,
                "whole mixed listing keeps its known component but no manufactured profit")
            batch = brewed(2, 0); bags[id] = 3; fire("BAG_UPDATE", 0)
            check(report(id).held == 1061 and report(id).unpriced == 1, "later loose output keeps known cost")
            available = 2; local ask = post(batch)
            check(report(id).held + report(id).listed == 1061, "partial post conserves the mixed pool")
            inbox = { invoice(1, ask, 500, 15) }; addon:ReadAuctionMail()
            mix = report(id)
            check(mix.excludedCost and mix.held + mix.listed + mix.excludedCost == 1061 and not mix.net,
                "partial mixed invoice conserves copper without upgrading a subset")
            resetBook(); bags[id] = 2
            local resold = resale(3, 1001)
            check(report(id).held == 1001 and report(id).unpriced == 2, "buying into old stack keeps resale basis")
            check(not sell(resold).net, "old unpriced resale units are not free")
            resetBook(); batch = recipe(3); bags[herb] = 1
            purchase(batch, herb, 2, 1001); purchase(batch, vial, 3, 90)
            addon:WatchProfitCraft(batch, 3); craftBags(3)
            check(report(id).held == 1091 and not sell(batch).net, "paid portion of an incomplete recipe survives")
            resetBook(); bags[id] = 1
            addon:TrackPaidStock({ external = true }, id, 2, 1001, 1)
            bags[id] = 3; fire("BAG_UPDATE", 0); post(recipe(3))
            check(report(id).listed == 1001 and report(id).open == 3, "mixed material posted directly retains cost")
            inbox = { returned(3) }; bags[id] = 4; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
            bags[id] = 7; fire("BAG_UPDATE", 0); inbox = {}; fire("MAIL_INBOX_UPDATE"); fire("MAIL_CLOSED")
            check(report(id).held == 1001 and report(id).unpriced == 5,
                "return into unknown stock keeps only the returned paid portion")
            batch = brewed(2, 0); bags[id] = 0; fire("BAG_UPDATE", 0); bags[id] = 2; fire("BAG_UPDATE", 0)
            check(report(id).held == 0 and not sell(batch).net, "replacement units do not inherit banked cost")
            resetBook()
        end
        do
            resetBook(); bags[herb] = 1
            local batch = recipe(2)
            purchase(batch, herb, 2, 801); purchase(batch, vial, 2, 60)
            bags[herb] = 2; fire("BAG_UPDATE", 0)
            check(report(herb).held == 534, "an unexplained partial removal conserves only the allocated remainder")
            addon:WatchProfitCraft(batch, 2); craftBags(2)
            check(report(id).held == 594 and not sell(batch).net,
                "an ambiguous remainder contributes paid copper but not verified cost")
            resetBook(); batch = recipe(2)
            purchase(batch, herb, 2, 801); purchase(batch, vial, 2, 60)
            addon:WatchProfitCraft(batch, 2); craftBags(2)
            bags[id] = 3; fire("BAG_UPDATE", 0)
            local replacement = recipe(1)
            purchase(replacement, herb, 1, 400); purchase(replacement, vial, 1, 30)
            addon:WatchProfitCraft(replacement, 1); craftBags(1)
            check(report(id).held == 1291 and report(id).unpriced == 1, "successive batches retain old paid totals")
            resetBook()
        end
        -- Go through the real evaluated craft button, including repricing by collected receipts.
        do
            local function clickForecast(paid)
                resetBook()
                local p = evaluate()
                local n = p.batchCrafts
                purchase(p, herb, n, paid * n); purchase(p, vial, n, 30 * n)
                slash("mailchecked " .. herb); slash("mailchecked " .. vial)
                p = assert(findTask(name)); p.apiType = "RECIPE"
                addon:SyncTaskShoppingStep(p)
                addon.currentState = addon.STATES.TASKS_READY
                local frame = addon.directorFrame
                frame:Show(); addon:SetActiveBucket("CRAFT"); addon:RefreshDirectorUI()
                local card
                for _, c in ipairs(frame.cards) do if c.task == p then card = c; break end end
                assert(card, "missing evaluated card")
                if not card.details:IsShown() then card:GetScript("OnClick")(card) end
                local displayed = p.batchNetProfit
                assert(displayed == addon:BatchProjection(p) and p.readyToCraft and card.craftBtn:IsShown())
                local beforeCasts = casts
                card.craftBtn:GetScript("OnMouseDown")(card.craftBtn)
                card.craftBtn:GetScript("OnClick")(card.craftBtn)
                assert(casts == beforeCasts + n)
                frame:Hide(); craftBags(1); craftBags(n - 1)
                local ask = post(p, 100000)
                inbox = { invoice(n, ask, 5000 * n, 30) }; addon:ReadAuctionMail()
                local score = addon:GetScorecard()
                check(score.costed == n and score.net == displayed and score.planNet == displayed,
                    "score uses the batch shown at click, not the older price: " .. paid)
            end
            clickForecast(1000); clickForecast(3000); clickForecast(800)
            resetBook()
            local batch = recipe(3)
            batch.netProfit, batch.netOutputValue, batch.batchNetProfit = 7000, 9500, 21001
            purchase(batch, herb, 3, 1500); purchase(batch, vial, 3, 90)
            addon:WatchProfitCraft(batch, 3); craftBags(1); craftBags(1); craftBags(1)
            sell(batch)
            check(addon:GetScorecard().planNet == 21001, "split queue retains the odd forecast copper")
            resetBook()
        end
        local function turnover(expensive)
            local plan = recipe(2)
            plan.receiptKey = evaluate().receiptKey
            purchase(plan, herb, 2, expensive and 22000 or 2000); purchase(plan, vial, 2, 60)
            assert(addon:ExecuteTaskCraft(plan)); craftBags(2)
            local ask = post(plan)
            serverNow = serverNow + 5400
            inbox = { invoice(2, ask, 1000, 30) }; addon:ReadAuctionMail()
        end
        -- Receipts describe linked mail, not returns on every unit made or posted.
        do
            local savedItemCount = _G.GetItemCount
            _G.GetItemCount = function(item) return bags[item] or 0 end
            local function receipt(plan) return addon:GetCraftReceipt(plan) end
            local function review(plan)
                local shift, bucket = _G.IsShiftKeyDown, addon.activeBucket
                _G.IsShiftKeyDown = function() return true end
                addon.activeBucket = "CRAFT"
                local card = { task = plan }
                addon:ShowTaskCardTooltip(card)
                local text = table.concat(tooltipLines, " | ")
                addon:RefreshDirectorUI()
                check(not tooltipShown, "a refreshed row cannot keep an old receipt")
                _G.IsShiftKeyDown, addon.activeBucket = shift, bucket
                return text
            end
            local function normal(plan)
                local shift, ctrl, bucket = _G.IsShiftKeyDown, _G.IsControlKeyDown, addon.activeBucket
                _G.IsShiftKeyDown, _G.IsControlKeyDown = function() return false end, function() return false end
                addon.activeBucket = "CRAFT"
                addon:ShowTaskCardTooltip({ task = plan })
                local text = table.concat(tooltipLines, " | ")
                _G.IsShiftKeyDown, _G.IsControlKeyDown, addon.activeBucket = shift, ctrl, bucket
                return text
            end
            local fresh = recipe(3)
            fresh.marketVisit = addon.auctionVisit
            local char = KwikCraftDB.chars[ME]
            char.profit = nil
            check(receipt(fresh).sold == 0 and not char.profit, "a new character's receipt creates no ledger")
            check(review(fresh):find("No matched sales", 1, true) and not char.profit,
                "an empty ledger renders a receipt without creating saved data")
            purchase(fresh, herb, 3, 1001); purchase(fresh, vial, 3, 90)
            assert(addon:ExecuteTaskCraft(fresh)); craftBags(3)
            for i = 1, 3 do
                post(fresh)
                serverNow = serverNow + 1800
                inbox = { returned(3, i == 2) }; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
                bags[id] = 3; fire("BAG_UPDATE", 0)
                inbox = {}; fire("MAIL_INBOX_UPDATE"); fire("MAIL_CLOSED")
            end
            local back = receipt(fresh)
            check(back.returns == 3 and back.lost == 90 and not back.net and back.sold == 0,
                "relisting counts return events, not new stock or a sale loss")
            local ask = post(fresh)
            inbox = { invoice(1, ask, 500, 10) }; addon:ReadAuctionMail()
            local fill = receipt(fresh)
            check(fill.sold == 1 and fill.listings == 1 and fill.cost == 363
                and fill.open == 2 and fill.openPosts == 1 and fill.openCost == 728,
                "the unsold balance is still tied up, not charged to a partial fill")
            check(fill.net == 9047, "unresolved inventory does not reduce the matched net")
            local open = char.profit.posts[nextID]
            open.manual = true
            check(not receipt(fresh).openCost, "manual unresolved costs do not look like confirmed spend")
            open.manual = nil
            local text = review(fresh)
            check(text:find("Unresolved") and text:find("7s 28c") and text:find("unsold")
                and not text:find("Break-even", 1, true), "stock still at risk is visible beside the matched result")
            inbox = { invoice(2, ask, 1000, 20), inbox[1] }; addon:ReadAuctionMail(); addon:ReadAuctionMail()
            local done = receipt(fresh)
            check(done.sold == 3 and done.listings == 1 and done.returns == 3 and done.lost == 90
                and done.proceeds == 28500 and done.cost == 1091 and done.net == 27319 and done.open == 0,
                "three relists and two partial invoices charge basis and deposits once, even on reread")
            check(review(fresh):find("2g 73s 19c"), "receipt shows the exact result without a recommendation")
            local book = char.profit
            book.pruned = 1
            local function extra(fields)
                local row = { id = id, time = serverNow, market = "faction", source = "craft", recipe = "First",
                    kind = "SOLD", qty = 2, auction = 917, proceeds = 80, cost = 20 }
                for k, v in pairs(fields) do row[k] = v end
                tinsert(book.rows, row)
                local r = receipt(fresh)
                tremove(book.rows)
                return r
            end
            for _, data in ipairs({ { id = herb }, { market = "blackwater" }, { recipe = "Other" },
                { source = "resale" }, { time = serverNow + 1 }, { time = serverNow - 7 * DAY - 1 } }) do
                check(extra(data).net == done.net, "exclude other products, houses, recipes, resales and dates")
            end
            check(extra({ time = serverNow - 7 * DAY }).sold == 5 and book.pruned == 1,
                "inclusive seven-day boundary; hovering never prunes the book")
            check(extra({ market = "blackwater", source = false }).net == done.net,
                "an unattributed post in a known different house cannot mask these sales")
            local hand = extra({ manual = true, cost = 0 })
            check(hand.manual == 2 and hand.sold == 5 and not hand.net, "declared zero is not tracked spend")
            local gap = extra({ kind = "UNKNOWN", market = false, recipe = false, source = false })
            check(gap.unassigned == 1 and not gap.net and gap.sold == 3,
                "unassigned mail counts notices across houses, not inferred units")
            check(not extra({ source = false, recipe = false }).net, "a missing origin is not proof of resale")
            check(not extra({ kind = "UNKNOWN", id = false, name = name }).net,
                "a name-only notice warns but can never supply proceeds")
            local recent = extra({ kind = "CANCELLED", lost = 28000 })
            check(recent.net == -681, "lost deposits can erase the entire gain on matched sales")
            book.truncated = serverNow
            check(not receipt(fresh).net and review(fresh):find("incomplete"), "a capped week cannot appear complete")
            book.truncated = nil
            do -- Compare units, not days of cover. A mailbox read is not a sale timestamp.
                local rows, posts = book.rows, book.posts
                local owned = addon:GetMarketData().ownedAuctions
                local savedReceiptVisit, savedObserved = addon.receiptOwnedVisit, addon.receiptOwnedObserved
                addon.receiptOwnedVisit = addon.auctionVisit
                addon.receiptOwnedObserved = { [id] = serverNow }
                local prior, count = owned[id], bags[id]
                local function sold(n, ago, auction)
                    return { id = id, recipe = "First", market = "faction", source = "craft", kind = "SOLD",
                        qty = n, auction = auction, time = serverNow - ago * DAY, proceeds = 50, cost = 10 }
                end
                book.rows = { sold(2, 0, 1), sold(2, 1, 2), sold(2, 2, 3), sold(100, 8, 4) }
                local r = receipt(fresh)
                check(r.saleReadDays == 3 and r.peakReadUnits == 2, "count distinct mail days within the receipt")
                bags[id] = 6
                owned[id] = { quantity = 2, liveQty = 1 }
                local hint = review(fresh)
                local ordinary = normal(fresh)
                check(ordinary:find("Bags alone cover", 1, true) and ordinary:find("7 days", 1, true)
                    and ordinary:find("Shift", 1, true),
                    "ordinary Craft hover flags comparable stock before a decision")
                do
                    local original, calls = addon.GetCraftReceipt, 0
                    addon.GetCraftReceipt = function(self, plan)
                        calls = calls + 1; return original(self, plan)
                    end
                    normal(fresh)
                    check(calls == 1, "ordinary hover traverses its receipt only once")
                    calls = 0
                    review(fresh)
                    check(calls == 1, "Shift hover traverses its receipt only once")
                    addon.GetCraftReceipt = original
                    local uncertain = KwikCraftDB.uncertainPurchase
                    KwikCraftDB.uncertainPurchase = { itemID = herb }
                    local warning = normal(fresh)
                    check(not warning:find("alone cover", 1, true) and warning:find("reconcile", 1, true),
                        "uncertain purchase warning retains priority over the stock cue")
                    KwikCraftDB.uncertainPurchase = uncertain
                end
                check(hint:find("6 in bags") and hint:find("2 tracked here") and hint:find("3 mail days")
                    and hint:find("Bags alone"), "show physical stock separately from tracked and matched quantities")
                do
                    local itemCount, itemAPI, bagReader = _G.GetItemCount, _G.C_Item, addon.GetBagItemCount
                    _G.GetItemCount, _G.C_Item, addon.GetBagItemCount = nil, nil, realBagCount
                    local unknown = review(fresh)
                    check(unknown:find("bags unknown", 1, true) and not unknown:find("0 in bags", 1, true)
                        and not unknown:find("Bags alone", 1, true),
                        "missing bag APIs remain unknown in the actual receipt tooltip")
                    _G.GetItemCount, _G.C_Item, addon.GetBagItemCount = itemCount, itemAPI, bagReader
                end
                do -- Missing, invalid and zero are different bag observations.
                    local reader, itemAPI = _G.GetItemCount, _G.C_Item
                    _G.C_Item = nil
                    for _, response in ipairs({ function() return nil end, function() error("unavailable") end }) do
                        _G.GetItemCount = response
                        local bagText = review(fresh)
                        check(bagText:find("bags unknown", 1, true) and not bagText:find("Bags alone", 1, true),
                            "a failed bag read remains unknown without crashing the tooltip")
                    end
                    _G.GetItemCount = function() return 0 end
                    check(review(fresh):find("0 in bags", 1, true), "a known zero is displayed as zero")
                    _G.GetItemCount = nil
                    _G.C_Item = { GetItemCount = function() return 6 end }
                    check(review(fresh):find("6 in bags", 1, true), "the modern item count API supplies bag stock")
                    _G.GetItemCount, _G.C_Item = reader, itemAPI
                end
                do -- A recent prior visit is not a current observation.
                    local visit = addon.auctionVisit
                    addon.auctionVisit = { kind = "faction" }
                    fresh.marketVisit = addon.auctionVisit
                    bags[id] = 1
                    owned[id].quantity = 6
                    check(not review(fresh):find("tracked here", 1, true),
                        "a fresh timestamp from an earlier visit cannot establish current listings")
                    addon.auctionVisit, fresh.marketVisit, bags[id] = visit, visit, 6
                    owned[id].quantity = 2
                end
                book.posts = { { id = id, market = "faction", source = "craft", recipe = "First",
                    qty = 25, time = serverNow, cost = 1 } }
                bags[id] = 1
                check(not review(fresh):find("alone"), "unresolved posts are never added to listings or bags")
                check(not normal(fresh):find("alone cover", 1, true),
                    "ordinary hover never combines separate stock pools")
                owned[id].quantity = 6
                check(normal(fresh):find("Tracked listings alone cover", 1, true),
                    "ordinary hover identifies tracked rather than all listings")
                check(review(fresh):find("Listings alone"), "tracked listings include undercut stock")
                owned[id].liveQty = nil
                check(review(fresh):find("Listings alone"), "total tracked stock does not require an at-market count")
                owned[id].liveQty = 1
                for _, age in ipairs({ 0, 300 }) do
                    addon.receiptOwnedObserved[id] = serverNow - age
                    check(review(fresh):find("Listings alone"), "listing freshness includes both boundary instants")
                end
                for _, delta in ipairs({ 301, -1 }) do
                    addon.receiptOwnedObserved[id] = serverNow - delta
                    check(not review(fresh):find("tracked here"), "stale or future listings cannot support coverage")
                end
                owned[id] = nil
                bags[id] = 100
                book.rows = { sold(2, 0, 1), sold(2, 1, 2), sold(1, 2, 3) }
                check(review(fresh):find("Bags alone"), "five units on three days meet the minimum")
                book.rows[2].qty = 1
                check(not review(fresh):find("alone"), "four units do not meet the minimum")
                check(not normal(fresh):find("alone cover", 1, true),
                    "ordinary hover does not treat sparse sales as a stock signal")
                book.rows = { sold(3, 0, 1), sold(2, 1, 2), sold(1, 2, 3) }
                check(review(fresh):find("Bags alone"), "exactly half on one day meets the concentration limit")
                book.rows[1].qty = 4
                check(not review(fresh):find("alone"), "more than half on one day suppresses comparison")
                book.rows = { sold(2, 0, 1), sold(2, 1, 2), sold(2, 2, 3), sold(100, 8, 4) }
                book.rows[1].qty = 30
                check(not review(fresh):find("alone"), "a single burst cannot support a comparison")
                book.rows[1].qty = 2
                book.rows[1].auction = 2
                check(not review(fresh):find("alone"), "partials from one listing are not independent sales")
                book.rows[1].auction = 1
                book.rows[1].time = book.rows[2].time
                check(not review(fresh):find("alone"), "bunched mail days do not establish a pace")
                book.rows[1].time = serverNow
                book.truncated = serverNow
                check(not review(fresh):find("alone"), "incomplete week cannot support a stock comparison")
                check(not normal(fresh):find("alone cover", 1, true), "ordinary hover suppresses incomplete history")
                book.truncated = nil
                book.rows[4] = { kind = "UNKNOWN", id = id, time = serverNow }
                check(not review(fresh):find("alone"), "ambiguous mail cannot support a stock comparison")
                check(not normal(fresh):find("alone cover", 1, true), "ordinary hover suppresses unassigned mail")
                book.rows[4] = sold(99, 0, 4); book.rows[4].market = "blackwater"
                check(review(fresh):find("Bags alone"), "foreign volume cannot hide the local comparison")
                book.rows, book.posts, bags[id], owned[id] = rows, posts, count, prior
                addon.receiptOwnedVisit = savedReceiptVisit
                addon.receiptOwnedObserved = savedObserved
            end
            fresh.ownerCharKey = "Elsewhere"
            check(not receipt(fresh), "another crafter cannot inherit this character's results")
            fresh.ownerCharKey, fresh.marketVisit = ME, { kind = "faction" }
            check(not receipt(fresh), "stale visit cannot display a receipt")
            _G.GetItemCount = savedItemCount
            resetBook()
        end
        turnover()
        local once = evaluate()
        do
            local owned = recipe(1)
            owned.receiptKey, owned.marketVisit, owned.ownedMaterials = nil, addon.auctionVisit, true
            check(addon:GetCraftReceipt(owned).net == 16940 and not owned.receiptKey,
                "the owned-materials view recognizes the evaluated recipe without creating a purchase key")
            owned.recipeID = nil
            check(not addon:GetCraftReceipt(owned), "never join two missing recipe identities")
        end
        check(not once.profitSignal and addon:GetRankScore(once) == once.priorityScore,
            "one observation cannot move recommendations")
        serverNow = serverNow + DAY
        turnover(); turnover()
        local proven = evaluate()
        local week = report(id)
        check(week.matched == 6 and week.avgDelay == 5400 and week.net == 50820,
            "seven-day volume and unit-weighted post-to-mail lag accompany matched profit")
        check(proven.profitSignal and addon:GetRankScore(proven) > proven.priorityScore
            and addon:GetRankScore(proven) <= proven.priorityScore * 1.05,
            "repeat profitable sales give a small rank boost, not a bigger order or a higher buy limit")
        local detail = slash("profit")
        check(detail:find(name, 1, true) and detail:find("6 units", 1, true)
            and detail:find("post to mail", 1, true) and detail:find("lost deposits", 1, true),
            "summary shows item names, sales pace, mail lag and deposit losses")
        check(slash("profit " .. id):find("vs selling inputs", 1, true) and chatContains("Faction"),
            "product detail separates raw comparison and selling house")
        check(slash("ledger"):find("/kcraft profit", 1, true), "cash ledger links to the matched report")
        check(slash("profit 9999876"):find("No matched sales", 1, true), "item filter never falls through to all")
        addon.auctionVisit = { kind = "blackwater" }
        check(not evaluate().profitSignal, "the other venue has no rank evidence for this recipe")
        addon.auctionVisit = { kind = "faction" }
        serverNow = serverNow + 8 * DAY
        check(not evaluate().profitSignal, "old sales do not keep a rank boost")
        resetBook()
        turnover(true); serverNow = serverNow + DAY; turnover(true); turnover(true)
        local loser = evaluate()
        check(loser.profitSignal and addon:GetRankScore(loser) < loser.priorityScore
            and addon:GetRankScore(loser) >= loser.priorityScore * 0.90 and report(id).net < 0,
            "repeat realized losses modestly lower rank without hiding the plan")
        check(slash("profit " .. id):find(addon:FormatGold(-9180), 1, true), "losses keep their sign")
        check(slash("profit"):find("/kcraft profit", 1, true), "summary points to the per-item report")
        local hover = addon.directorFrame.cards[1]
        hover.task = loser; addon.activeBucket = "CRAFT"; hover:GetScript("OnEnter")(hover)
        check(table.concat(tooltipLines, " | "):find("Rank -10%", 1, true),
            "actual hover explains the direction of the ranking adjustment")
        hover:GetScript("OnLeave")(hover)
        resetBook()
        post(resale(3, 1001)); inbox = { returned(2), invoice(1, 10000, 500, 10) }; addon:ReadAuctionMail()
        check(report(id).net == 9147, "a return above a partial sale in the same inbox reconciles correctly")
        resetBook()
        post(resale(3, 1001))
        check(slash("profit"):find("Open", 1, true) and chatContains(addon:FormatGold(1001)),
            "show outstanding cost even with no completed sales")
        serverNow = serverNow + 34 * DAY
        check(report(id).open == 0 and not report(id).net, "lost mail cannot leave immortal listed stock")
        resetBook()
        local originalInfo = GetItemInfo
        _G.GetItemInfo = function(item) if item == id then return name end end
        local alias = resale(1, 4000); alias.outputName = "Transmute: " .. name
        post(alias); inbox = { invoice(1, 10000, 500, 30) }; addon:ReadAuctionMail()
        check(report(id).net == 5500, "use the item's client name, not a different recipe label, for sale mail")
        _G.GetItemInfo = originalInfo
        resetBook()
        task = recipe(2); bags[herb], bags[vial] = 2, 2
        assert(addon:ExecuteTaskCraft(task)); craftBags(2); sell(task)
        check(slash("profit " .. id):find("replacement", 1, true) and chatContains("excluded"),
            "show replacement economics for unpriced crafts without reporting them as realized profit")
        resetBook()
        task = recipe(2)
        purchase(task, herb, 2, 941); purchase(task, vial, 2, 60)
        assert(addon:ExecuteTaskCraft(task)); craftBags(2); post(task)
        inbox = { returned(2) }; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
        check(report(id).net == -30 and report(id).held == 0, "a return is a deposit loss, not bag evidence")
        bags[id] = 2; fire("BAG_UPDATE", 0)
        check(report(id).held == 0, "a bag increase alone does not prove a return was collected")
        inbox = {}; fire("MAIL_INBOX_UPDATE"); fire("MAIL_CLOSED")
        check(report(id).held == 1001, "passive pickup restores a uniquely returned lot to costed stock")
        serverNow = serverNow + 1800
        check(sell(task).net == 17969, "relisting and selling expenses each input and failed deposit once")
        resetBook()
        local splitLot = resale(3, 1001)
        available = 1; deposit = 10; post(splitLot)
        check(report(id).held == 668 and report(id).listed == 333, "partial listing conserves held basis")
        inbox = { returned(1) }; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
        bags[id] = 3; inbox = {}; fire("MAIL_INBOX_UPDATE"); fire("BAG_UPDATE", 0); fire("MAIL_CLOSED")
        check(report(id).held == 1001 and report(id).listed == 0 and report(id).unpriced == 0,
            "a returned paid unit rejoins its two paid siblings, without double counting")
        resetBook()
        post(resale(3, 1001))
        inbox = { invoice(1, 10000, 500, 10), invoice(1, 10000, 500, 10) }
        inbox[1].expires = inbox[1].expires + 610
        addon:ReadAuctionMail(); addon:ReadAuctionMail()
        check(report(id).sold == 2 and report(id).open == 1, "two similar invoices in adjacent time buckets both count")
        table.remove(inbox, 1); addon:ReadAuctionMail()
        check(report(id).sold == 2, "pickup cannot count the remaining invoice twice")
        resetBook()
        post(resale(3, 1001))
        inbox = { invoice(1, 10000, 500, 10), invoice(1, 10000, 500, 10) }
        local edge = math.floor(inbox[1].expires / 600) * 600 + 1200
        inbox[1].expires, inbox[2].expires = edge, edge + 150
        local soldBefore = KwikCraftDB.ledger.soldUnits or 0
        check(addon:ReadAuctionMail() == 2, "two identical invoices in one time bucket both count")
        inbox[1].expires, inbox[2].expires = edge - 1, edge + 149
        check(addon:ReadAuctionMail() == 0 and report(id).sold == 2
            and KwikCraftDB.ledger.soldUnits == soldBefore + 2,
            "one of two identical invoices slipping a second into the earlier bucket is not a new sale")
        inbox[1].expires, inbox[2].expires = edge + 590, edge + 740
        check(addon:ReadAuctionMail() == 0 and report(id).sold == 2,
            "nor is the other slipping into the later bucket")
        resetBook()
        post(resale(3, 1001))
        inbox = { invoice(1, 10000, 500, 10) }
        edge = math.floor(inbox[1].expires / 600) * 600 + 1200
        inbox[1].expires = edge
        check(addon:ReadAuctionMail() == 1, "the first of two identical invoices counts")
        table.insert(inbox, 1, invoice(1, 10000, 500, 10))
        inbox[1].expires = edge + 600
        check(addon:ReadAuctionMail() == 1, "an identical invoice ten minutes newer, listed first, counts once")
        check(addon:ReadAuctionMail() == 0 and addon:ReadAuctionMail() == 0 and report(id).sold == 2,
            "and rereading that inbox does not count the older invoice again")
        resetBook()
        post(resale(3, 1001))
        serverNow = serverNow + 34 * DAY
        post(resale(3, 1001))
        inbox = { invoice(3, 10000, 1500, 30) }; addon:ReadAuctionMail()
        check(report(id).net == 27499, "an obsolete unmatched post cannot poison the same price next month")
        resetBook()
        do -- One invoice paying for units of several listings at the same price.
            local function posts()
                local open = {}
                for auction, listing in pairs(KwikCraftDB.chars[ME].profit.posts) do
                    tinsert(open, { auction = auction, post = listing })
                end
                table.sort(open, function(a, b) return a.auction < b.auction end)
                return open
            end
            local function pair()
                resetBook()
                post(resale(3, 1001)); serverNow = serverNow + 60; post(resale(2, 800))
            end
            pair()
            inbox = { invoice(5, 10000, 2501, 60) }
            check(addon:ReadAuctionMail() == 1 and addon:ReadAuctionMail() == 0, "a spanning invoice is one mail, once")
            local r, rows = report(id), KwikCraftDB.chars[ME].profit.rows
            check(r.sold == 5 and r.seen == 5 and r.matched == 5 and r.open == 0 and not next(r.reasons)
                and r.proceeds == 47499 and r.cut == 2501 and r.cost == 1801 and r.net == 45698,
                "an invoice for exactly two listings settles both, with units, gross and cost conserved")
            check(#rows == 2 and rows[1].qty == 3 and rows[2].qty == 2 and rows[1].auction < rows[2].auction
                and rows[1].cost == 1001 and rows[2].cost == 800 and rows[1].cut == 1500 and rows[2].cut == 1001
                and rows[1].refund == 30 and rows[2].refund == 30, "the older listing is filled first")
            check(KwikCraftDB.ledger.soldUnits == 5 and KwikCraftDB.ledger.grossSales == 50000,
                "the sales ledger counts the spanning invoice once")
            pair()
            inbox = { invoice(4, 10000, 2000, 40) }; addon:ReadAuctionMail()
            r = report(id)
            check(not r.net and r.open == 5 and r.reasons.AMBIGUOUS == 4 and r.listed == 1801,
                "unsold units are not guessed when the listings cost different amounts")
            -- Seen in a live save: 4 and 20 listed at one price, one of them without a known cost.
            resetBook()
            post(resale(20, 120000), 9895); post(resale(4, 100), 9895)
            local four = posts()[2].post
            four.cost, four.cancelled = nil, true
            inbox = { invoice(24, 9895, 11874, 60) }; addon:ReadAuctionMail()
            r = report(id)
            check(r.matched == 24 and r.open == 0 and r.sold == 20 and r.cost == 120000,
                "listings with and without a known cost settle together when all of it sold")
            resetBook()
            post(resale(3, 1200)); serverNow = serverNow + 60; post(resale(2, 800))
            post(resale(3, 900), 9000)
            inbox = { invoice(4, 10000, 2000, 40) }; addon:ReadAuctionMail()
            r = report(id)
            local rest = posts()
            check(r.sold == 4 and r.open == 4 and r.proceeds == 38000 and r.cut == 2000 and r.cost == 1600
                and #rest == 2 and rest[1].post.qty == 1 and rest[1].post.deposit == 20 and rest[1].post.cost == 400
                and rest[2].post.qty == 3 and rest[2].post.deposit == 30,
                "a spanning invoice leaves the rest of the last listing it reached, and other listings, open")
            tinsert(inbox, invoice(1, 10000, 500, 20))
            check(addon:ReadAuctionMail() == 1 and report(id).sold == 5 and report(id).open == 3
                and report(id).cost == 2000 and report(id).proceeds == 47500 and not next(report(id).reasons),
                "a later single-listing invoice still matches the listing a spanning invoice left behind")
            tinsert(inbox, invoice(3, 9000, 1350, 30))
            check(addon:ReadAuctionMail() == 1 and report(id).sold == 8 and report(id).open == 0
                and report(id).net == 73150 - 2900, "and so does the listing it never touched")
            pair()
            inbox = { invoice(6, 10000, 3000, 60) }; addon:ReadAuctionMail()
            r = report(id)
            check(not r.net and r.open == 5 and r.reasons.NO_POST == 6 and r.listed == 1801,
                "an invoice for more than the listings hold together stays unmatched")
            pair()
            inbox = { invoice(5, 10000, 2500, 50) }; addon:ReadAuctionMail()
            r = report(id)
            check(not r.net and r.open == 5 and r.reasons.DEPOSIT == 5 and r.listed == 1801
                and posts()[1].post.deposit == 30,
                "a refund that disagrees with the listings' deposits settles none of them")
            pair()
            posts()[2].post.market = "blackwater"
            inbox = { invoice(5, 10000, 2500, 60) }; addon:ReadAuctionMail()
            r = report(id)
            check(not r.net and r.open == 5 and r.reasons.AMBIGUOUS == 5,
                "listings in different houses are not combined")
            resetBook()
            post(resale(3, 1001)); post(resale(2, 800), 9000)
            inbox = { invoice(5, 10000, 2500, 60) }; addon:ReadAuctionMail()
            r = report(id)
            check(not r.net and r.open == 5 and r.reasons.NO_POST == 5,
                "a listing at another price is never drawn into a spanning invoice")
        end
        resetBook()
        local idle = resale(3, 1001); price(id, 10001); assert(addon:ExecuteTaskPost(idle))
        serverNow = serverNow + DAY
        fire("AUCTION_HOUSE_AUCTION_CREATED", 7789)
        check(report(id).open == 0, "a stale pending click cannot create an inferred profit lot")
        resetBook()
        post(resale(3, 1001)); inbox = { invoice(3, 10000, 1500, 30) }
        local oldKey = "SOLD|" .. name .. "|30000#1@" .. math.floor(inbox[1].expires / 600)
        KwikCraftDB.mailSeen[oldKey] = inbox[1].expires
        check(addon:ReadAuctionMail() == 0 and not report(id).net, "legacy seen mail does not replay into profit")
        resetBook()
        task = recipe(2); purchase(task, herb, 2, 941); purchase(task, vial, 2, 60)
        assert(addon:ExecuteTaskCraft(task)); craftBags(2); post(task)
        inbox = { returned(2) }; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
        local goodHeader = GetInboxHeaderInfo
        _G.GetInboxHeaderInfo = function() error("mail is still loading") end
        bags[id] = 2; fire("MAIL_INBOX_UPDATE"); fire("BAG_UPDATE", 0)
        check(report(id).held == 0, "an unreadable inbox is not proof of return delivery")
        _G.GetInboxHeaderInfo = goodHeader; fire("MAIL_CLOSED")
        resetBook()
        local pending = resale(1, 4000); price(id, 10001); assert(addon:ExecuteTaskPost(pending))
        addon.auctionVisit = { kind = "blackwater" }; fire("AUCTION_HOUSE_AUCTION_CREATED", 7999)
        check(report(id).open == 0, "a late confirmation from a different visit cannot reserve an earnings lot")
        resetBook()
        post(resale(1, 4000)); inbox = { invoice(1, 10000, 500, 30) }
        inbox[1].kind = "seller_temp_invoice"; fire("MAIL_INBOX_UPDATE")
        check(not report(id).net and report(id).open == 1, "pending funds are not a sale receipt")
        inbox[1].kind = "seller"; fire("MAIL_INBOX_UPDATE")
        check(report(id).net == 5500, "only the final invoice settles a pending sale")
        resetBook()
        post(resale(1, 4000)); inbox = { invoice(1, 10000, 500, 30) }
        addon.identityReady = false
        check(addon:ReadAuctionMail() == 0 and slash("profit"):find("paused", 1, true),
            "unresolved identity blocks inbox writes and report access")
        addon.identityReady = true
        resetBook()
        task = recipe(2); bags[herb], bags[vial] = 2, 2
        slash("cost " .. herb .. " 2 0"); slash("cost " .. vial .. " 2 60")
        assert(addon:ExecuteTaskCraft(task)); craftBags(2); sell(task)
        check(slash("profit " .. id):find("declared", 1, true), "manual costs are disclosed on the report")
        resetBook()
        local fresh = resale(1, 4000); post(fresh)
        inbox = { invoice(1, 10000, 500, 30) }; addon:ReadAuctionMail()
        local oldCosts = KwikCraftDB.chars[ME].profit
        for _ = 1, 2050 do
            addon:TrackProfitMail("SOLD", id, name, 1, 100, 95, {})
        end
        check(#oldCosts.rows == 2048 and slash("profit"):find("Partial week", 1, true),
            "large seller history is bounded and an incomplete window is disclosed")
    end
    profitCases()
end

do -- /kcraft report: useful state, no names
    local db, key, ready, tasks = KwikCraftDB, addon.identitySessionKey, addon.identityReady, addon.activeTasks
    local info, name = _G.GetBuildInfo, currentName
    currentName = "Ana Bel"
    _G.GetBuildInfo = function() return "1.60.1", "71542" end
    _G.GetAddOnMetadata = function(_, field) return field == "Version" and "9.8.7" or nil end
    KwikCraftDB = { chars = { ["Ana Bel-PvE"] = { professions = { Alchemy = { curRank = 300, maxRank = 300,
        recipes = { [1] = {}, [2] = {} } } } }, ["Zo-PvE"] = {} } }
    addon.identitySessionKey, addon.identityReady = "Ana Bel-PvE", true
    addon:InitDB()
    addon.activeTasks = {
        { taskType = "PROFIT_CRAFT", outputName = "Zorbing Elixir", outputItemID = 77, batchCrafts = 5,
            batchNetProfit = 1234, needQty = 3, targetItemID = 78, readyToCraft = true },
        { taskType = "PROFIT_CRAFT", outputName = "Zo's Tonic", outputItemID = 79, isAltTask = true, ownerName = "Zo" },
    }
    KwikCraftDB.ledger.received = 987654321
    wipe(addon.errors)
    local shown = {}
    addon:RegisterEvent("FTD_TEST_ERROR", function()
        error("Interface/AddOns/KwikCraft/Core.lua:1: bad mail for Ana Bel-PvE")
    end)
    check(not pcall(fire, "FTD_TEST_ERROR"), "without a client handler an event error still surfaces")
    _G.geterrorhandler = function() return function(err) tinsert(shown, err) end end
    fire("FTD_TEST_ERROR")
    _G.geterrorhandler = nil
    fire("ADDON_ACTION_FORBIDDEN", "KwikCraft", "PlaceBid()")
    fire("ADDON_ACTION_FORBIDDEN", "SomebodyElse", "Logout()")
    check(#shown == 1 and #addon.errors == 2 and addon.errors[1].count == 2,
        "event errors reach the client handler and are kept once with a count")
    _G.BugGrabber = { GetSessionId = function() return 4 end, GetDB = function() return {
        { session = 4, message = "KwikCraft/UI_Main.lua:9: click by Zo", counter = 3 },
        { session = 3, message = "KwikCraft old" }, { session = 4, message = "OtherAddon broke" } } end }
    addon:HandleSlashCommand("report")
    local text = addon.reportPanel.box:GetText()
    local function has(s) return text:find(s, 1, true) ~= nil end
    check(addon.reportPanel:IsShown() and has("9.8.7") and has("71542") and has("Alchemy 300/300 (2)")
        and has("Zorbing Elixir #77 x5 net 1234 need 3 of #78 [readyToCraft]"),
        "report carries version, client and cards")
    check(has("bad mail for [character]") and has("PlaceBid()") and has("click by [character]")
        and not has("Logout") and not has("KwikCraft old") and not has("OtherAddon"),
        "report lists only KwikCraft's errors")
    check(not has("Ana") and not has("PvE") and not text:find("%f[%w]Zo%f[%W]") and not has("987654321")
        and not has("AddOns"), "report has no character names, paths or gold totals")
    addon.reportPanel.box:SetText("typed over")
    addon.reportPanel.box:GetScript("OnTextChanged")(addon.reportPanel.box, true)
    check(addon.reportPanel.box:GetText() == text, "typing can't alter the report")
    for i = 1, 30 do addon:RecordError("X", "error " .. i) end
    check(#addon.errors == 10 and addon.errors[10].message == "error 30", "error history is bounded, newest kept")
    addon.identityReady = false
    addon.identitySessionKey = nil
    check(addon:BuildReport():find("Paused", 1, true), "report works before a character is chosen")
    wipe(addon.errors)
    _G.BugGrabber, _G.GetAddOnMetadata, _G.GetBuildInfo, currentName = nil, nil, info, name
    KwikCraftDB, addon.identitySessionKey, addon.identityReady, addon.activeTasks = db, key, ready, tasks
    addon.reportPanel:Hide()
end

-- Replacing the old ForeverTaskDirector addon: a fresh load in its own globals, so nothing leaks.
do
    local function load(globals)
        local env = setmetatable({}, { __index = function(_, k)
            if k == "KwikCraftDB" or k == "KwikCraftIdentityDB" then return nil end
            return _G[k]
        end })
        env._G = env
        for k, v in pairs(globals) do env[k] = v end
        env.chat = {}
        env.DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) tinsert(env.chat, text) end }
        local fresh = {}
        for _, file in ipairs(tocFiles) do
            local chunk = assert(loadfile(addonDir .. file))
            setfenv(chunk, env)("KwikCraft", fresh)
        end
        local handle = fresh.eventFrame:GetScript("OnEvent")
        handle(fresh.eventFrame, "ADDON_LOADED", "KwikCraft")
        handle(fresh.eventFrame, "PLAYER_LOGIN")
        return env, fresh
    end
    local off
    local function api(installed)
        off = nil
        return { IsAddOnLoaded = function(name) return installed and name == "ForeverTaskDirector" end,
            DisableAddOn = function(name, who) off = name .. "/" .. tostring(who) end }
    end
    local who = currentName .. "-Forever"
    local old = { chars = { [who] = { professions = { Alchemy = { recipes = {} } } } }, sales = { [7] = { sold = 3 } } }
    local env, fresh = load({ C_AddOns = api(true), ForeverTaskDB = old, ForeverTaskIdentityDB = { key = who } })
    check(env.KwikCraftDB and env.KwikCraftDB.sales[7].sold == 3 and env.KwikCraftIdentityDB.key == who,
        "history and character choice come over from the old addon")
    env.KwikCraftDB.sales[7].sold = 9
    check(old.sales[7].sold == 3 and env.KwikCraftDB ~= old, "the old addon's save is copied, never shared")
    check(off == "ForeverTaskDirector/nil" and not fresh.identityReady and not fresh:GetCharKey(),
        "the old addon is switched off for everyone and nothing is tracked until a reload")
    for _, notice in ipairs({ table.concat(env.chat, " "), fresh.identityPrompt.message:GetText() }) do
        local reload, disable = notice:find("/reload", 1, true), notice:find("isable ForeverTaskDirector", 1, true)
        local delete = notice:find("delete its folder", 1, true)
        check(notice:find("history was copied", 1, true) and reload and disable and delete
            and reload < disable and disable < delete, "the notice says reload, then disable, then optionally delete")
    end
    local mine = { chars = { [who] = { professions = {} } }, sales = {} }
    env, fresh = load({ C_AddOns = api(true), ForeverTaskDB = old, KwikCraftDB = mine })
    check(env.KwikCraftDB == mine and not mine.sales[7] and not fresh.copiedHistory and fresh.identityAwaitingReload,
        "existing KwikCraft history is never replaced")
    env, fresh = load({ C_AddOns = api(false) })
    check(fresh.identityReady and not off and env.KwikCraftDB.chars[who], "a new install starts normally")
    env, fresh = load({ C_AddOns = api(false), KwikCraftDB = mine })
    check(fresh.identityReady and env.KwikCraftDB == mine, "the reload after the switch starts normally")
end

print(string.format("%d passed, %d failed", passed, failed))
if failed > 0 then
    os.exit(1)
end
print("ALL_KWIKCRAFT_TESTS_PASSED")
