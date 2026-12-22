<p align="center">
  <img src="media/banner.jpg" alt="KwikCraft: know what to buy, craft and sell before you spend a copper. A free, open source WoW: Forever addon." width="100%">
</p>

<p align="center">
  <b>A crafting and auction house planner for World of Warcraft: Forever.</b><br>
  It turns your recipes and your own auction scans into a short list of what's worth doing next.
</p>

<p align="center">
  <img src="media/kwikcraft-demo.gif" alt="KwikCraft's craft list, an opened plan, a live price quote, a ready craft and the scorecard" width="440">
</p>

<p align="center"><sub>Rendered from the real addon in a UI simulator. The prices and sales are made up.</sub></p>

## What it does

- **Ranks your recipes.** See the estimated profit for each batch after the auction house cut and the cost of every material, including the ones you gathered.
- **Picks a sensible batch size.** It looks at your own recent sales, your listings and the stock in your bags, so you don't make 20 of something that rarely sells.
- **Shops for the plan.** Open a row to see what you have and what's missing. Ask for a live quote and see the exact total first.
- **Helps you post and watches the market.** It flags listings that were undercut and items selling well below their usual price.
- **Learns from your sales.** It follows what you buy, craft, post and sell, including through Auctionator or Blizzard's own window, then shows how the results compared with the plan.
- **Suggests recipes to learn,** with what they cost, where to get them and whether they'd pay.

**You stay in control.** KwikCraft never spends gold on its own. A purchase only happens when you click the red Buy button.

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/buy-quote.png" alt="A plan for 14 Major Mana Potions with a live quote for the missing Dreamfoil"></td>
    <td width="50%"><img src="media/screenshots/scorecard.png" alt="The scorecard comparing a week of sales with the plans"></td>
  </tr>
  <tr>
    <td align="center">The exact total, before you buy</td>
    <td align="center">Did the advice hold up?</td>
  </tr>
</table>

## Install

1. Download the latest zip from [Releases](https://github.com/postblink/KwikCraft/releases).
2. Unzip it into `World of Warcraft/_forever_/Interface/AddOns/`, so you have `AddOns/KwikCraft/KwikCraft.toc`.
3. Start the game and tick **KwikCraft** in the AddOns list.

**Used ForeverTaskDirector before?** That was this addon's old name. Leave the old folder in place, install KwikCraft beside it and log in. KwikCraft copies your history, turns the old addon off for that character and asks you to `/reload`. Log in once on each character you use, then delete the old folder.

## Quick start

1. **Open each of your profession windows once** so KwikCraft learns your recipes.
2. **Visit the auction house.** The panel opens beside it. At a neutral auction house, tick **Blackwater** first.
3. **Click Scan recipes** and keep going until it finishes.
4. **Open the Craft tab** and click a row to see its materials and costs.
5. **Buy what's missing, craft, and post.** Collect your auction mail as usual so KwikCraft can learn what sells.

| Command | What it does |
|---|---|
| `/kcraft` | Lists the commands |
| `/kcraft settings` | Opens settings |
| `/kcraft learn` | Shows recipes you could pick up |
| `/kcraft profit` | Sums up your last seven days |
| `/kcraft scorecard` | Compares your sales with the plans |
| `/kcraft report` | Creates a bug report you can copy |

`/kwikcraft` and the old `/ftd` work too. The [full guide](GUIDE.txt) explains every number on the panel.

## Good to know

- **This is a beta.** Prices and profits are estimates based on asking prices. They don't promise a sale.
- **English clients only for now.** The recipe catalog relies on English profession names.
- **Profit tracking can miss sales.** Auction mail doesn't say which listing sold, so KwikCraft leaves out anything it can't match confidently.
- **No other addons needed.** Syndicator adds materials from your bank, mail and alts. Mastercraft adds a reference price.

## Prices

Before your first scan, KwikCraft can show estimates so you aren't starting blind. **[Data by Umbral Market](https://umbralmarket.com/forever).** The estimates expire after seven days and never affect the rankings or what you can buy. Those use your own scans.

## Feedback

Found a bug or a number that looks wrong? Run `/kcraft report` and paste the result into a [new issue](https://github.com/postblink/KwikCraft/issues). The report leaves out character names and gold totals.

## License

KwikCraft is free software under [GPL-3.0-or-later](LICENSE). Umbral Market's prices and the What's Training? recipe data keep their own terms, listed in [NOTICE](NOTICE).

World of Warcraft is a trademark of Blizzard Entertainment, Inc. KwikCraft is not affiliated with or endorsed by Blizzard.
