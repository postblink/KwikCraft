local card = cardFor(HERO)
card:GetScript("OnClick")(card, "LeftButton")
click(cardFor(HERO)); fire("COMMODITY_SEARCH_RESULTS_UPDATED", 13463)
click(cardFor(HERO)); fire("COMMODITY_PRICE_UPDATED", 31 * S, 42 * 31 * S)
