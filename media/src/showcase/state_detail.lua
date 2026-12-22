local card = cardFor(HERO)
card:GetScript("OnClick")(card, "LeftButton")
click(cardFor(HERO)); fire("COMMODITY_SEARCH_RESULTS_UPDATED", 13463)
