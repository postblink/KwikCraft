local _, addon = ...

-- A bug report a player can paste in public. It carries versions, settings, card state and
-- recent errors, and never a character name, a gold total or the saved ledger.
local MAX_ERRORS, MAX_CARDS = 10, 12
addon.errors = {}

function addon:RecordError(where, message)
    self:TraceTrade("ERROR")
    message = tostring(message):gsub("[^%s\"]*AddOns[/\\]+", ""):gsub("%s+", " "):sub(1, 300)
    for _, entry in ipairs(self.errors) do
        if entry.message == message and entry.where == where then
            entry.count = entry.count + 1
            return
        end
    end
    if #self.errors >= MAX_ERRORS then tremove(self.errors, 1) end
    tinsert(self.errors, { where = where, message = message, count = 1 })
end

for _, event in ipairs({ "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
    addon:RegisterEvent(event, function(self, _, name, action)
        if name == self.name then self:RecordError(event, action) end
    end)
end

local function Escape(text) return (text:gsub("%p", "%%%0")) end

-- Recipes, errors and alt cards can all carry a name. Longest first, so a full
-- character-realm key goes before the name inside it.
local function Redact(text)
    local names = {}
    local function add(name)
        if type(name) == "string" and #name > 1 then tinsert(names, name) end
    end
    for key, char in pairs(KwikCraftDB and KwikCraftDB.chars or {}) do
        add(key)
        add(key:match("^(.-)%-"))
        if type(char) == "table" then add(char.name) end
    end
    add(addon:GetCharKey())
    add(UnitName and UnitName("player"))
    table.sort(names, function(a, b) return #a > #b end)
    for _, name in ipairs(names) do
        -- Whole words only: a short name may also sit inside an item name.
        text = (" " .. text .. " "):gsub("([^%w\128-\255])" .. Escape(name) .. "%f[^%w\128-\255]", "%1[character]")
        text = text:sub(2, -2)
    end
    return text
end

local function Count(t)
    local n = 0
    for _ in pairs(t or {}) do n = n + 1 end
    return n
end

-- Errors from clicks and drawing never reach KwikCraft; BugGrabber has them when installed.
local function GrabbedErrors(out)
    local grabber = BugGrabber
    if type(grabber) ~= "table" or not grabber.GetDB then return end
    pcall(function()
        local session, list = grabber:GetSessionId(), grabber:GetDB()
        local shown = 0
        for i = #list, 1, -1 do
            local e = list[i]
            if shown < 5 and e.session == session and tostring(e.message):find("KwikCraft", 1, true) then
                shown = shown + 1
                tinsert(out, "BugGrabber x" .. tostring(e.counter or 1) .. ": "
                    .. tostring(e.message):gsub("%s+", " "):sub(1, 300))
            end
        end
    end)
end

function addon:BuildReport()
    local out = {}
    local function line(...) tinsert(out, string.format(...)) end
    local function yes(value) return value and "yes" or "no" end
    local meta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    local version = meta and meta(self.name, "Version") or "unknown"
    local client, build = "unknown", "unknown"
    if GetBuildInfo then client, build = GetBuildInfo() end
    line("KwikCraft %s", tostring(version))
    line("Client %s (%s) %s", tostring(client), tostring(build), GetLocale and GetLocale() or "")
    if not self.identityReady or not KwikCraftDB then
        line("Paused: no character record selected")
    else
        local char = KwikCraftDB.chars[self:GetCharKey()] or {}
        local fresh, stale = self:GetPriceFreshnessSummary()
        line("State %s | House %s | Prices %d fresh, %d old", tostring(self:GetState()),
            tostring(self:GetMarketKind() or "none"), fresh, stale)
        line("Settings: guide %s, notices %s, alts %s, debug %s, house %s, preview %s", yes(char.guide),
            yes(not char.quietSync), yes(KwikCraftDB.includeAlts), yes(KwikCraftDB.debug),
            tostring(self:GetMarketDefault()), tostring(char.previewMarket or "auto"))
        local profs = {}
        for name, prof in pairs(char.professions or {}) do
            tinsert(profs, string.format("%s %s/%s (%d)", tostring(name), tostring(prof.curRank),
                tostring(prof.maxRank), Count(prof.recipes)))
        end
        table.sort(profs)
        line("Professions: %s | Other records: %d", #profs > 0 and table.concat(profs, ", ") or "none",
            math.max(0, Count(KwikCraftDB.chars) - 1))
        local _, open = self:DeliveryRows(true)
        line("Pending: buy %s, item %s, post %s, uncertain %s | Deliveries %d, reserved %d, resale lots %d",
            self.pendingCommodityPurchase and tostring(self.pendingCommodityPurchase.stage) or "no",
            yes(self.pendingItemPurchase), yes(self.pendingPost), yes(KwikCraftDB.uncertainPurchase),
            open, Count(char.materialOrders), Count(self:GetResaleHoldings()))
        line("Passive hooks: %d (%s)", self:ObserverStatus())
        local profit, score = self:GetProfitReport(), self:GetScorecard()
        if profit and score then
            line("Tracking, 7 days: %d matched, %d costed, %d unknown | Planned: %d sold, %d returned (%s)",
                profit.matched, profit.sold, profit.unknown, score.sold, score.returned, score.verdict)
            line("Seller units: %d seen, %d linked, %d costed, %d with outside activity", profit.seen,
                profit.matched, profit.sold, profit.outside)
            local causes = {}
            for code, n in pairs(profit.reasons) do
                if type(code) == "string" and code:match("^[A-Z_]+$") then tinsert(causes, code .. "=" .. n) end
            end
            table.sort(causes)
            if #causes > 0 then line("Unmatched units: %s", table.concat(causes, ", ")) end
            local rec = char.flight
            line("Flight recorder: %s, %d events, %d dropped. Export separately: /kcraft replay",
                rec and rec.on and "on" or "off", rec and #rec.rows or 0, rec and rec.dropped or 0)
        end
        line("Cards: %d", #self.activeTasks)
        for i = 1, math.min(MAX_CARDS, #self.activeTasks) do
            local t = self.activeTasks[i]
            local flags = {}
            for _, flag in ipairs({ "readyToCraft", "ownedMaterials", "isAltTask", "isHolding", "isVendorFlip",
                "restockHeld", "overBudget", "outOfReach", "isPriceSpiked", "marketPriceUnknown", "isVerifying",
                "mailQty", "bankQty", "undercutAuctionID", "exitPrice" }) do
                if t[flag] then tinsert(flags, flag) end
            end
            line("%d. %s %s #%s x%s net %s need %s of #%s [%s]", i, tostring(t.taskType),
                tostring(t.outputName or t.recipeName), tostring(t.outputItemID), tostring(t.batchCrafts or 1),
                tostring(t.batchNetProfit or t.netProfit or "?"), tostring(t.needQty or 0),
                tostring(t.targetItemID), table.concat(flags, " "))
        end
    end
    local missing = {}
    for event in pairs(self.unsupportedEvents) do tinsert(missing, event) end
    table.sort(missing)
    if #missing > 0 then line("Events this client lacks: %s", table.concat(missing, ", ")) end
    line("Errors this session: %d", #self.errors)
    for _, e in ipairs(self.errors) do tinsert(out, e.where .. " x" .. e.count .. ": " .. e.message) end
    GrabbedErrors(out)
    local text = table.concat(out, "\n"):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    return Redact(text)
end

-- Opt-in, character-local. No raw arguments, names, GUIDs, auction IDs, text,
-- wall clock, wallet balances or stack traces. Re-validate even saved rows on export.
local LIMIT = 192
local codes = {}
for code in ([[START QUOTE CONFIRM BID BUY VENDOR DECLARE BEGIN INPUT CRAFT OFFER CREATED POST
    CANCEL_REQUEST CANCEL PICKUP SOLD EXPIRED CANCELLED ERROR FAILED BAD_QUOTE CONFLICT OVERLAP
    STALE UNSUPPORTED BAD_INVOICE AMBIGUOUS NO_POST DEPOSIT RETURN_CONFLICT GAP RANK]]):gmatch("%S+") do
    codes[code] = true
end
local function Scalar(v)
    if type(v) == "number" and v >= 0 and v <= 9007199254740991 and math.floor(v) == v then return v end
end
local function Character()
    local key = addon.identityReady and addon:GetCharKey()
    return key and KwikCraftDB and KwikCraftDB.chars and KwikCraftDB.chars[key]
end
local function Append(code, row, external, link)
    local char = Character()
    local rec = char and char.flight
    if not rec or not rec.on or not codes[code] then return end
    row = row or {}
    local unknown = row.kind == "UNKNOWN"
    local venue = not unknown and (row.market or addon:GetMarketKind())
    local now = (GetServerTime and GetServerTime()) or time()
    rec.start = rec.start or now
    local rows = rec.rows
    if #rows >= LIMIT then tremove(rows, 1); rec.dropped = rec.dropped + 1 end
    rec.seq = rec.seq + 1
    local t = math.max(rec.elapsed or 0, now - rec.start)
    rec.elapsed = t
    rows[#rows + 1] = { seq = rec.seq, t = t, code = code, lane = unknown and "U" or external and "X" or "D",
        house = venue == "faction" and "F" or venue == "blackwater" and "B" or "-",
        id = Scalar(row.itemID or row.id), n = Scalar(row.qty or row.casts),
        amount = Scalar(row.amount or row.quotedTotal or row.proceeds), cost = Scalar(row.cost),
        partial = Scalar(row.partial), fee = Scalar(row.deposit or row.lost or row.refund),
        link = Scalar(link), manual = row.manual and 1 or 0 }
    return rec.seq
end
function addon:TraceTrade(...)
    -- Diagnostic failure must not interfere with a live client event.
    local ok, seq = pcall(Append, ...)
    if ok then return seq end
end
local function Number(v)
    return Scalar(v) and string.format("%.0f", v) or "-"
end
function addon:ExportFlight()
    local char = Character()
    local rec = char and char.flight
    local rows = rec and rec.rows or {}
    local dropped = rec and Scalar(rec.dropped) or 0
    local out = { "KC1 " .. #rows .. " " .. Number(dropped) }
    for _, r in ipairs(rows) do
        out[#out + 1] = table.concat({ Number(r.seq), Number(r.t), codes[r.code] and r.code or "ERROR",
            (r.lane == "X" or r.lane == "U") and r.lane or "D",
            (r.house == "F" or r.house == "B") and r.house or "-",
            Number(r.id), Number(r.n), Number(r.amount), Number(r.cost), Number(r.partial), Number(r.fee),
            Number(r.link), r.manual == 1 and "1" or "0" }, " ")
    end
    return table.concat(out, "\n")
end
function addon:FlightCommand(arg)
    local char = Character()
    if not char then return self:Print("Choose a character first.") end
    local rec = char.flight
    if arg == "on" then
        char.flight = rec or { seq = 0, rows = {}, dropped = 0 }
        char.flight.on = true
        return self:Print("Local trace on. Records item IDs, quantities and prices. /kcraft trace off to stop.")
    elseif arg == "off" then
        if rec then rec.on = nil end
        return self:Print("Trace stopped. /kcraft replay to copy; /kcraft trace clear to erase.")
    elseif arg == "clear" then
        -- Never reuse old links on still-open auctions. Erase rows and stop recording.
        if rec then char.flight = { seq = rec.seq, rows = {}, dropped = 0 } end
        if self.reportPanel and self.reportPanel.flight then
            self.reportPanel.report = ""; self.reportPanel.box:SetText(""); self.reportPanel:Hide()
        end
        return self:Print("Trace erased. Recording off. Accounting unchanged.")
    elseif arg == "show" or arg == "export" or arg == "replay" then
        self:Print("Local history only: review quantities and prices before sharing. Nothing is sent or executed.")
        return self:ShowReport(true)
    end
    self:Print(string.format("Trace %s: %d/%d. /kcraft trace on | off | clear | show. /kcraft replay to copy.",
        rec and rec.on and "on" or "off", rec and #rec.rows or 0, LIMIT))
end
