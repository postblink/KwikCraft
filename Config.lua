local addonName, addon = ...
addon.name = addonName or "KwikCraft"

addon.CONFIG = {
    -- Auction House parameters
    AH_NET_MULT = 0.95,
    BLACKWATER_AH_NET_MULT = 0.85,
    BATCH_SIZE = 45,
    PRICE_STALE_SECONDS = 3600,        -- Scanned prices older than this are not used for tasks or posting
    UNDERCUT_COPPER = 1,
    DEFAULT_POST_DURATION = 2,         -- 1 = 12h, 2 = 24h, 3 = 48h in C_AuctionHouse

    -- Evaluator arbitrage thresholds
    LEVELUP_MAX_LOSS = -2000,          -- Allow up to 20s loss per craft for optimal/medium skill-ups
    MIN_PROFIT_COPPER = 15000,         -- Minimum 1g 50s net profit per craft for PROFIT_CRAFT
    MIN_ROI_PERCENT = 0.18,            -- Minimum 18% ROI for PROFIT_CRAFT
    CONSUMABLE_BATCH_PROFIT = 10000,   -- 1g after estimated lost deposits on the actual batch
    STRONG_SELLER_MAX_CRAFTS = 40,     -- Largest restock for a consumable with strong recent sales
    STRONG_SELLER_MIN_ROI = 0.10,      -- ...which may also earn a thinner return than MIN_ROI_PERCENT
    EXPENSIVE_CRAFT_COST = 50000,      -- Retain the per-craft floor from 5g of inputs upward
    MIN_CONVERSION_PROFIT = 5000,      -- Minimum 50s net profit per batch for CONVERSION_FLIP
    MIN_CONVERSION_ROI = 0.12,         -- Minimum 12% ROI for CONVERSION_FLIP
    MIN_DE_PROFIT_COPPER = 8000,       -- Minimum 80s expected net profit per disenchant
    MIN_DE_ROI_PERCENT = 0.20,         -- Minimum 20% expected ROI for DISENCHANT_EV

    -- Task sizing & priority weights
    DEFAULT_CRAFT_BATCH = 5,           -- Default batch multiplier for shopping list quantities
    SKILLUP_CRAFT_BATCH = 3,           -- Default batch multiplier for skill-up tasks
    -- Gold comes first: skill-ups rank by their own profit. Raise these to favour leveling again.
    SKILLUP_PRIORITY_BOOST = 0,        -- Priority added when a craft can still give a skill point
    OPTIMAL_BONUS = 0,                 -- Extra priority for orange (optimal) over yellow (medium) skill-ups
    MAX_TASK_CARDS = 6,                -- Fixed number of task cards in UI_Main
    BUCKET_QUOTA = 2,                  -- Slots reserved per non-empty bucket in All view
    MAX_PRICE_HISTORY_SAMPLES = 30,    -- Rolling price history ring buffer per itemID
    PRICE_SPIKE_WARN_MULT = 1.35,      -- Warn when live reagent price > 135% of historical median
    HISTORY_SAMPLE_WINDOW = 21600,     -- Prices seen within 6 hours count as one history sample (its lowest)

    -- Snipe / resale: buy listings well below the item's own price history and relist them
    SNIPE_MIN_SAMPLES = 5,             -- Earlier history samples needed before a reference price is trusted
    SNIPE_MIN_SPAN_SECONDS = 172800,   -- ...and they must cover at least this long (2 days)
    SNIPE_MAX_SPREAD = 0.35,           -- Skip items whose history swings more than this around its median
    SNIPE_MIN_DISCOUNT = 0.30,         -- Listing must be at least 30% below the reference price
    SNIPE_MIN_UNIT_PROFIT = 2500,      -- Minimum 25s net per unit after the auction cut
    SNIPE_MAX_UNITS = 20,              -- Most units one snipe card will buy
    SNIPE_MAX_SPEND = 500000,          -- Most gold (50g) one snipe card will spend
    SNIPE_MAX_CARDS = 3,               -- Snipe cards shown at once; /kcraft snipes lists them all
    RESALE_HOLD_SECONDS = 604800,      -- Forget bought-for-resale stock that was never posted after 7 days

    -- Transaction safety
    VERIFY_MAX_AGE = 120,              -- A purchase needs a live listing check no older than this
    PENDING_TIMEOUT = 15,              -- Seconds before an unanswered request can be abandoned
    GOLD_RESERVE = 30000,              -- Gold (3g) the character always keeps; buying only uses what is above it

    -- Purse planning: buy cards share the gold above the reserve, best card first
    RETURN_WEIGHT = 1.0,               -- How much a card that ties up the whole purse is marked down (0 = off)

    -- Vendor-floor flips: an AH listing below what any vendor pays for the item
    VENDOR_FLIP_MIN_PROFIT = 500,      -- Minimum 5s expected per card
    VENDOR_FLIP_MAX_UNITS = 200,       -- Most units one vendor flip card will buy
    VENDOR_FLIP_MAX_SPEND = 200000,    -- Most gold (20g) one vendor flip card will spend
    VENDOR_FLIP_MAX_CARDS = 2,
    -- Sale outcomes from auction mail
    SELL_THROUGH_MIN_UNITS = 5,        -- Units sold or returned before an item's own sell-through is used
    DEFAULT_SELL_THROUGH = 0.5,        -- Assumed share of listed units that sell, until measured
    SELL_THROUGH_FLOOR = 0.1,          -- Lowest sell-through used when pricing lost deposits
    DEPOSIT_VENDOR_RATES = { 0.15, 0.30, 0.60 }, -- Deposit estimate per unit, x vendor price, by duration
    SALES_LIST_LIMIT = 10,             -- Items listed by /kcraft sales         -- Vendor flip cards shown at once

    -- Trainer recipe suggestions (/kcraft suggest)
    SUGGEST_MAX_LINES = 10,            -- Max suggestions printed to chat
    SUGGEST_SKILLUP_WINDOW = 25,       -- Heuristic: within this many points of the requirement is a likely skill-up

    -- High-margin Daily / Multi-day Cooldown Recipes (outputItemID -> cooldownSeconds)
    COOLDOWN_RECIPES = {
        [12360] = 172800, -- Transmute: Arcanite (48h)
        [251290] = true, -- Legionite: one use, read actual remaining time from the client
        [7076]  = 86400,  -- Transmute: Earth to Water / Elemental (24h)
        [7078]  = 86400,  -- Transmute: Fire to Earth (24h)
        [7080]  = 86400,  -- Transmute: Water to Air (24h)
        [7082]  = 86400,  -- Transmute: Air to Fire (24h)
        [12808] = 86400,  -- Transmute: Undeath to Water (24h)
        [12803] = 86400,  -- Transmute: Life to Earth (24h)
        [14342] = 345600, -- Mooncloth (96h)
        [15409] = 259200, -- Refined Deeprock Salt / Salt Shaker (72h)
    },

    -- UI width; the panel height follows its visible task rows.
    UI_WIDTH = 484,

    -- Static Conversion & Disenchant / Material Flip Tables
    -- Each entry models converting inputCount of inputItemID into outputYield of outputItemID
    -- requires = { prof, rank }: hidden unless an eligible character qualifies. When that
    -- character's profession window is synced, the learned recipe for outputItemID decides;
    -- the rank is a fallback for unsynced windows. Entries without requires need no profession.
    CONVERSIONS = {
        -- Mining / Smelting spreads
        {
            id = "conv_copper_bar",
            name = "Smelt Copper Bar (20x)",
            requires = { prof = "Mining", rank = 1 },
            inputItemID = 2770,
            inputName = "Copper Ore",
            inputCount = 20,
            outputItemID = 2840,
            outputName = "Copper Bar",
            outputYield = 20,
        },
        {
            id = "conv_iron_bar",
            name = "Smelt Iron Bar (20x)",
            requires = { prof = "Mining", rank = 125 },
            inputItemID = 2772,
            inputName = "Iron Ore",
            inputCount = 20,
            outputItemID = 3575,
            outputName = "Iron Bar",
            outputYield = 20,
        },
        {
            id = "conv_mithril_bar",
            name = "Smelt Mithril Bar (20x)",
            requires = { prof = "Mining", rank = 175 },
            inputItemID = 3858,
            inputName = "Mithril Ore",
            inputCount = 20,
            outputItemID = 3860,
            outputName = "Mithril Bar",
            outputYield = 20,
        },
        {
            id = "conv_thorium_bar",
            name = "Smelt Thorium Bar (20x)",
            requires = { prof = "Mining", rank = 250 },
            inputItemID = 10620,
            inputName = "Thorium Ore",
            inputCount = 20,
            outputItemID = 12359,
            outputName = "Thorium Bar",
            outputYield = 20,
        },
        {
            id = "conv_truesilver_bar",
            name = "Smelt Truesilver Bar (10x)",
            requires = { prof = "Mining", rank = 230 },
            inputItemID = 7911,
            inputName = "Truesilver Ore",
            inputCount = 10,
            outputItemID = 6037,
            outputName = "Truesilver Bar",
            outputYield = 10,
        },
        {
            id = "conv_dark_iron_bar",
            name = "Smelt Dark Iron Bar (2x)",
            requires = { prof = "Mining", rank = 230 },
            inputItemID = 11370,
            inputName = "Dark Iron Ore",
            inputCount = 16,
            outputItemID = 11371,
            outputName = "Dark Iron Bar",
            outputYield = 2,
        },
        -- Enchanting Essence splits & combines (zero-cooldown right-click conversions)
        {
            id = "conv_greater_to_lesser_eternal",
            name = "Split Greater Eternal Essence (5x)",
            inputItemID = 16203,
            inputName = "Greater Eternal Essence",
            inputCount = 5,
            outputItemID = 16202,
            outputName = "Lesser Eternal Essence",
            outputYield = 15,
        },
        {
            id = "conv_lesser_to_greater_eternal",
            name = "Combine Lesser Eternal Essence (15x)",
            inputItemID = 16202,
            inputName = "Lesser Eternal Essence",
            inputCount = 15,
            outputItemID = 16203,
            outputName = "Greater Eternal Essence",
            outputYield = 5,
        },
        {
            id = "conv_greater_to_lesser_nether",
            name = "Split Greater Nether Essence (5x)",
            inputItemID = 11175,
            inputName = "Greater Nether Essence",
            inputCount = 5,
            outputItemID = 11174,
            outputName = "Lesser Nether Essence",
            outputYield = 15,
        },
        {
            id = "conv_lesser_to_greater_nether",
            name = "Combine Lesser Nether Essence (15x)",
            inputItemID = 11174,
            inputName = "Lesser Nether Essence",
            inputCount = 15,
            outputItemID = 11175,
            outputName = "Greater Nether Essence",
            outputYield = 5,
        },
        {
            id = "conv_greater_to_lesser_mystic",
            name = "Split Greater Mystic Essence (5x)",
            inputItemID = 11135,
            inputName = "Greater Mystic Essence",
            inputCount = 5,
            outputItemID = 11134,
            outputName = "Lesser Mystic Essence",
            outputYield = 15,
        },
        {
            id = "conv_lesser_to_greater_mystic",
            name = "Combine Lesser Mystic Essence (15x)",
            inputItemID = 11134,
            inputName = "Lesser Mystic Essence",
            inputCount = 15,
            outputItemID = 11135,
            outputName = "Greater Mystic Essence",
            outputYield = 5,
        },
        -- Fish / Catalyst Oil spreads
        {
            id = "conv_blackmouth_oil",
            name = "Convert Oily Blackmouth -> Blackmouth Oil (10x)",
            requires = { prof = "Alchemy", rank = 80 },
            inputItemID = 6358,
            inputName = "Oily Blackmouth",
            inputCount = 20,
            outputItemID = 6370,
            outputName = "Blackmouth Oil",
            outputYield = 10,
        },
        {
            id = "conv_fire_oil",
            name = "Convert Firefin Snapper -> Fire Oil (10x)",
            requires = { prof = "Alchemy", rank = 130 },
            inputItemID = 6359,
            inputName = "Firefin Snapper",
            inputCount = 20,
            outputItemID = 6371,
            outputName = "Fire Oil",
            outputYield = 10,
        },
        {
            id = "conv_stonescale_oil",
            name = "Convert Stonescale Eel -> Stonescale Oil (10x)",
            requires = { prof = "Alchemy", rank = 250 },
            inputItemID = 13422,
            inputName = "Stonescale Eel",
            inputCount = 10,
            outputItemID = 13423,
            outputName = "Stonescale Oil",
            outputYield = 10,
        },
        -- Tailoring Cloth -> Bolt spreads
        {
            id = "conv_bolt_linen",
            name = "Weave Bolt of Linen Cloth (10x)",
            requires = { prof = "Tailoring", rank = 1 },
            inputItemID = 2589,
            inputName = "Linen Cloth",
            inputCount = 20,
            outputItemID = 2996,
            outputName = "Bolt of Linen Cloth",
            outputYield = 10,
        },
        {
            id = "conv_bolt_wool",
            name = "Weave Bolt of Wool Cloth (10x)",
            requires = { prof = "Tailoring", rank = 75 },
            inputItemID = 2592,
            inputName = "Wool Cloth",
            inputCount = 30,
            outputItemID = 2997,
            outputName = "Bolt of Wool Cloth",
            outputYield = 10,
        },
        {
            id = "conv_bolt_silk",
            name = "Weave Bolt of Silk Cloth (10x)",
            requires = { prof = "Tailoring", rank = 125 },
            inputItemID = 4306,
            inputName = "Silk Cloth",
            inputCount = 40,
            outputItemID = 4305,
            outputName = "Bolt of Silk Cloth",
            outputYield = 10,
        },
        {
            id = "conv_bolt_mageweave",
            name = "Weave Bolt of Mageweave (10x)",
            requires = { prof = "Tailoring", rank = 175 },
            inputItemID = 4338,
            inputName = "Mageweave Cloth",
            inputCount = 50,
            outputItemID = 4339,
            outputName = "Bolt of Mageweave",
            outputYield = 10,
        },
        {
            id = "conv_bolt_runecloth",
            name = "Weave Bolt of Runecloth (10x)",
            requires = { prof = "Tailoring", rank = 250 },
            inputItemID = 14047,
            inputName = "Runecloth",
            inputCount = 50,
            outputItemID = 14048,
            outputName = "Bolt of Runecloth",
            outputYield = 10,
        },
        -- Enchanting Astral Essence split & combine
        {
            id = "conv_greater_to_lesser_astral",
            name = "Split Greater Astral Essence (5x)",
            inputItemID = 11082,
            inputName = "Greater Astral Essence",
            inputCount = 5,
            outputItemID = 10998,
            outputName = "Lesser Astral Essence",
            outputYield = 15,
        },
        {
            id = "conv_lesser_to_greater_astral",
            name = "Combine Lesser Astral Essence (15x)",
            inputItemID = 10998,
            inputName = "Lesser Astral Essence",
            inputCount = 15,
            outputItemID = 11082,
            outputName = "Greater Astral Essence",
            outputYield = 5,
        },
        -- Enchanting Magic Essence split & combine
        {
            id = "conv_greater_to_lesser_magic",
            name = "Split Greater Magic Essence (5x)",
            inputItemID = 10939,
            inputName = "Greater Magic Essence",
            inputCount = 5,
            outputItemID = 10938,
            outputName = "Lesser Magic Essence",
            outputYield = 15,
        },
        {
            id = "conv_lesser_to_greater_magic",
            name = "Combine Lesser Magic Essence (15x)",
            inputItemID = 10938,
            inputName = "Lesser Magic Essence",
            inputCount = 15,
            outputItemID = 10939,
            outputName = "Greater Magic Essence",
            outputYield = 5,
        },
    },

    -- Static NPC Vendor Baseline Prices (in Copper)
    -- Prevents recipes using vials, threads, dyes, flux, coal, or wood from failing AH evaluation
    -- and excludes vendor-bought materials from AH shopping steps.
    VENDOR_PRICES = {
        -- Alchemy Vials
        [3371]  = 4,     -- Empty Vial
        [3372]  = 40,    -- Leaded Vial
        [8925]  = 500,   -- Crystal Vial
        [18256] = 3000,  -- Imbued Vial
        -- Tailoring & Leatherworking Threads, Dyes, Salt, Bleach
        [2320]  = 10,    -- Coarse Thread
        [2321]  = 100,   -- Fine Thread
        [4291]  = 500,   -- Silken Thread
        [8343]  = 2000,  -- Heavy Silken Thread
        [14341] = 5000,  -- Rune Thread
        [2324]  = 25,    -- Bleach
        [2604]  = 50,    -- Red Dye
        [2605]  = 100,   -- Green Dye
        [4340]  = 350,   -- Gray Dye
        [4341]  = 500,   -- Yellow Dye
        [4342]  = 2500,  -- Purple Dye
        [6260]  = 50,    -- Blue Dye
        [6261]  = 1000,  -- Orange Dye
        [10290] = 2500,  -- Pink Dye
        [2325]  = 1000,  -- Black Dye
        [4289]  = 50,    -- Salt
        -- Blacksmithing & Engineering Flux, Coal, Stocks, Inks
        [2880]  = 100,   -- Weak Flux
        [3466]  = 2000,  -- Strong Flux
        [3857]  = 500,   -- Coal
        [4399]  = 200,   -- Wooden Stock
        [4400]  = 2000,  -- Heavy Stock
        [10647] = 2000,  -- Engineer's Ink
        [10648] = 125,   -- Blank Parchment
        -- Enchanting & Cooking Wood, Spices, Liquids
        [4470]  = 38,    -- Simple Wood
        [11291] = 4500,  -- Star Wood
        [2678]  = 10,    -- Mild Spices
        [2692]  = 40,    -- Hot Spices
        [3713]  = 160,   -- Soothing Spices
        [159]   = 25,    -- Refreshing Spring Water
        [1179]  = 125,   -- Ice Cold Milk
    },

    -- Disenchant Expected Value (EV) Salvage Targets
    -- High-volume crafted / BOE Uncommon items priced against weighted Enchanting yield
    DISENCHANT_TARGETS = {
        {
            id = "de_heavy_bronze_mace",
            name = "DE: Heavy Bronze Mace (21-25)",
            requires = { prof = "Enchanting", rank = 25 },
            inputItemID = 3480,
            inputName = "Heavy Bronze Mace",
            outputs = {
                { itemID = 10940, name = "Strange Dust", weight = 0.20, avgQty = 5.0 },
                { itemID = 10939, name = "Greater Magic Essence", weight = 0.75, avgQty = 1.5 },
                { itemID = 10978, name = "Small Glimmering Shard", weight = 0.05, avgQty = 1.0 },
            },
        },
        {
            id = "de_green_iron_bracers",
            name = "DE: Green Iron Bracers (31-35)",
            requires = { prof = "Enchanting", rank = 75 },
            inputItemID = 3836,
            inputName = "Green Iron Bracers",
            outputs = {
                { itemID = 11083, name = "Soul Dust", weight = 0.75, avgQty = 2.0 },
                { itemID = 11082, name = "Greater Astral Essence", weight = 0.20, avgQty = 1.5 },
                { itemID = 11084, name = "Small Glowing Shard", weight = 0.05, avgQty = 1.0 },
            },
        },
        {
            id = "de_heavy_mithril_pants",
            name = "DE: Heavy Mithril Pants (46-50)",
            requires = { prof = "Enchanting", rank = 150 },
            inputItemID = 7919,
            inputName = "Heavy Mithril Pants",
            outputs = {
                { itemID = 11176, name = "Dream Dust", weight = 0.75, avgQty = 2.0 },
                { itemID = 11175, name = "Greater Nether Essence", weight = 0.20, avgQty = 1.5 },
                { itemID = 11177, name = "Small Radiant Shard", weight = 0.05, avgQty = 1.0 },
            },
        },
        {
            id = "de_runecloth_belt",
            name = "DE: Runecloth Belt (51-55)",
            requires = { prof = "Enchanting", rank = 175 },
            inputItemID = 13856,
            inputName = "Runecloth Belt",
            outputs = {
                { itemID = 16204, name = "Illusion Dust", weight = 0.75, avgQty = 2.0 },
                { itemID = 16202, name = "Lesser Eternal Essence", weight = 0.20, avgQty = 1.5 },
                { itemID = 14343, name = "Small Brilliant Shard", weight = 0.05, avgQty = 1.0 },
            },
        },
        {
            id = "de_runecloth_tunic",
            name = "DE: Runecloth Tunic (56-60)",
            requires = { prof = "Enchanting", rank = 200 },
            inputItemID = 13857,
            inputName = "Runecloth Tunic",
            outputs = {
                { itemID = 16204, name = "Illusion Dust", weight = 0.75, avgQty = 3.5 },
                { itemID = 16203, name = "Greater Eternal Essence", weight = 0.20, avgQty = 1.5 },
                { itemID = 14344, name = "Large Brilliant Shard", weight = 0.05, avgQty = 1.0 },
            },
        },
    },
}
