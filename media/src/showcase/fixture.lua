-- KwikCraft showcase fixture for the Forever UI simulator.
-- Item and recipe names are real; every price, sale and stock count is invented.
assert(C_AddOns.LoadAddOn("KwikCraft"))
local addon = assert(KwikCraftShowcase, "bridge missing")
local NOW = GetServerTime()
local DAY = 86400
local G, S = 10000, 100

-- The simulator has no item database, so names and icons come from here.
local I = "Interface\\Icons\\"
local ITEMS = {
    [13444] = { "Major Mana Potion", "INV_Potion_76" },
    [13452] = { "Elixir of the Mongoose", "INV_Potion_32" },
    [3824] = { "Shadow Oil", "INV_Potion_106" },
    [20007] = { "Mageblood Potion", "INV_Potion_45" },
    [13931] = { "Nightfin Soup", "INV_Drink_17" },
    [13463] = { "Dreamfoil", "INV_Misc_Herb_DreamFoil" },
    [13467] = { "Icecap", "INV_Misc_Herb_IceCap" },
    [13465] = { "Mountain Silversage", "INV_Misc_Herb_MountainSilverSage" },
    [13466] = { "Plaguebloom", "INV_Misc_Herb_PlagueBloom" },
    [18256] = { "Crystal Vial", "INV_Drink_06" },
    [3818] = { "Fadeleaf", "INV_Misc_Herb_12" },
    [3369] = { "Grave Moss", "INV_Misc_Dust_02" },
    [3372] = { "Leaded Vial", "INV_Drink_06" },
    [13759] = { "Raw Nightfin Snapper", "INV_Misc_Fish_23" },
    [159] = { "Refreshing Spring Water", "INV_Drink_07" },
}
local baseInfo = GetItemInfo or C_Item.GetItemInfo
local function info(id)
    local item = ITEMS[tonumber(id) or 0]
    if not item then return baseInfo and baseInfo(id) end
    return item[1], "|cffffffff|Hitem:" .. id .. "|h[" .. item[1] .. "]|h|r", 1, 60, 45, "Consumable", "Consumable",
        20, "", I .. item[2], 0, 0, 0, 0
end
local function icon(id) local item = ITEMS[tonumber(id) or 0]; return item and I .. item[2] or 134400 end
GetItemInfo, GetItemIcon = info, icon
C_Item.GetItemInfo, C_Item.GetItemIconByID = info, icon

local bags = { [18256] = 60, [3372] = 20 }
addon.GetBagItemCount = function(_, id) return bags[id] or 0 end
addon.GetStockElsewhere = function() return 0, {} end
addon.IsSoulboundItem = function() return false end
GetItemCount = function(id) return bags[id] or 0 end
C_Item.GetItemCount = GetItemCount
GetMoney = function() return 412 * G + 37 * S end

local depth = {}
local house = {
    SendSearchQuery = function() end, CancelCommoditiesPurchase = function() end,
    StartCommoditiesPurchase = function() end,
    ConfirmCommoditiesPurchase = function() error("the showcase never buys") end,
    PlaceBid = function() error("the showcase never buys") end,
    HasFullCommoditySearchResults = function() return true end,
    GetNumCommoditySearchResults = function(id) return depth[id] and #depth[id] or 0 end,
    GetCommoditySearchResultInfo = function(id, i)
        return { itemID = id, unitPrice = depth[id][i][1], quantity = depth[id][i][2], owners = { "Seller" } }
    end,
    GetNumItemSearchResults = function() return 0 end,
}
for name, fn in pairs(house) do C_AuctionHouse[name] = fn end

local function fire(event, ...)
    addon.eventFrame:GetScript("OnEvent")(addon.eventFrame, event, ...)
end

if not addon.identityReady then
    addon.identityReady = true
end
addon:InitDB()
local ME = assert(addon:GetCharKey(), "no character")
addon.auctionVisit = { kind = "faction" }

local function recipe(id, ...)
    local reagents = {}
    for i, r in ipairs({ ... }) do reagents[i] = { itemID = r[1], name = ITEMS[r[1]][1], count = r[2] } end
    return { name = ITEMS[id][1], outputItemID = id, skillType = "trivial", yieldVerified = true, avgMade = 1, reagents = reagents }
end
local record = KwikCraftDB.chars[ME]
record.guide, record.introduceGuide = false, false
record.professions = {
    Alchemy = { curRank = 300, maxRank = 300, recipes = {
        [13444] = recipe(13444, { 13463, 3 }, { 13467, 2 }, { 18256, 1 }),
        [13452] = recipe(13452, { 13465, 2 }, { 13466, 2 }, { 18256, 1 }),
        [3824] = recipe(3824, { 3818, 4 }, { 3369, 4 }, { 3372, 1 }),
        [20007] = recipe(20007, { 13463, 1 }, { 13466, 2 }, { 18256, 1 }),
    } },
    Cooking = { curRank = 300, maxRank = 300, recipes = {
        [13931] = recipe(13931, { 13759, 1 }, { 159, 1 }),
    } },
}

local market = addon:GetMarketData()
for id, p in pairs({
    [13444] = 2 * G + 38 * S, [13452] = 2 * G + 95 * S, [3824] = 1 * G + 64 * S, [20007] = 1 * G + 92 * S, [13931] = 34 * S,
    [13463] = 31 * S, [13467] = 27 * S, [13465] = 58 * S, [13466] = 36 * S, [3818] = 11 * S, [3369] = 13 * S, [13759] = 14 * S,
}) do
    market.prices[id] = { minPrice = p, totalQuantity = 160, timestamp = NOW - 240 }
    depth[id] = { { p, 60 }, { p + 2 * S, 100 } }
end
local today = math.floor(NOW / DAY)
for id, n in pairs({ [13444] = { 14, 2 }, [13452] = { 9, 2 }, [3824] = { 11, 1 }, [20007] = { 7, 3 }, [13931] = { 22, 3 } }) do
    KwikCraftDB.sales[id] = { sold = n[1], expired = n[2], cancelled = 0, gross = 0, received = 0, lastSold = NOW - 5400,
        days = { { day = today - 1, sold = n[1], expired = n[2] } } }
    market.deposits[id] = { perUnit = 60, duration = addon.CONFIG.DEFAULT_POST_DURATION }
end

-- One invented week of settled sales for the Performance and Scorecard pages.
addon:GetProfitReport()
local book = assert(record.profit, "no profit book")
for i, r in ipairs({
    -- item, units, received each, planned each, cost each
    { 13444, 5, 226, 226, 153 }, { 13452, 5, 274, 280, 193 }, { 3824, 5, 158, 155, 97 },
    { 20007, 4, 176, 182, 108 }, { 13931, 8, 33, 32, 14 }, { 13444, 5, 219, 226, 150 }, { 3824, 3, 157, 155, 97 },
}) do
    local n = r[2]
    book.rows[#book.rows + 1] = { kind = "SOLD", id = r[1], name = ITEMS[r[1]][1], qty = n, market = "faction",
        auction = 7000 + i, time = NOW - i * 9 * 3600, delay = 5400, proceeds = r[3] * S * n, cut = math.floor(r[3] * S * n / 19),
        cost = r[5] * S * n, planSale = r[4] * S * n, planNet = (r[4] - r[5]) * S * n, planSell = 850 * n }
end
book.rows[#book.rows + 1] = { kind = "EXPIRED", id = 20007, name = ITEMS[20007][1], qty = 2, market = "faction",
    auction = 7100, time = NOW - 30 * 3600, delay = 0, lost = 240, cost = 216 * S, planSale = 364 * S,
    planNet = 148 * S, planSell = 1700 }

for _, child in ipairs({ UIParent:GetChildren() }) do
    if child ~= GameTooltip and child.Hide then pcall(child.Hide, child) end
end
addon.currentState = addon.STATES.TASKS_READY
addon:EvaluateTasks()
addon:AnchorDirectorFrame()
local frame = assert(addon.directorFrame, "no panel")
frame:SetParent(UIParent)
frame:ClearAllPoints()
frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 40, -40)
frame:Show()
addon:SetActiveBucket("CRAFT")

local function cardFor(name)
    for _, card in ipairs(frame.cards) do
        if card:IsShown() and card.task and card.task.recipeName == name then return card end
    end
    error("no card for " .. name)
end
local function click(card) card.craftBtn:GetScript("OnClick")(card.craftBtn, "LeftButton") end
local HERO = "Major Mana Potion"
