bags[13463], bags[13467] = 42, 28
addon:EvaluateTasks()
addon:SetActiveBucket("CRAFT")
local card = cardFor(HERO)
card:GetScript("OnClick")(card, "LeftButton")
