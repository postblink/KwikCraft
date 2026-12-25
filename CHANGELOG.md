# Changelog

## 1.2.6

- Refreshed the bundled price estimates. Data by [Umbral Market](https://umbralmarket.com/forever).

## 1.2.5

- Fixed cancelled and expired mail that holds several stacks, such as 80 Shadow Oil. Only the last stack was read, so returns were undercounted and relisted items could still lose their cost.
- Fixed identical auction mails sometimes being counted twice.
- One sale mail that covers several of your listings now counts toward profit.
- Transmute listings saved by older versions are now recognized when you open the mailbox before the auction house.
- Refreshed the bundled price estimates. Data by [Umbral Market](https://umbralmarket.com/forever).

## 1.2.4

- Relisted items now keep what they cost. Cancelled and expired mail is matched to the listing that just ended, so older listings with the same terms no longer get in the way.
- Partly sold stacks keep the cost of what comes back, and so do several stacks collected together or left in the mail until later.
- Listings that no longer exist are cleared out of profit tracking.
- Sales of transmutes, such as Arcanite Bars, now count when you list them through another addon.
- Refreshed the bundled price estimates. Data by [Umbral Market](https://umbralmarket.com/forever).

## 1.2.3

- Finished items in your bags now reduce the suggested batch for every profit craft, not only potions and food. Cooldown and skill-up crafts are left alone.
- Potions, elixirs and food that have been selling well can now be restocked in batches of up to 40 crafts, up from 20. Batches still never go past what you recently sold unless that is below the normal starting batch.
- Fixed the price of gear and other items that don't stack when several are listed together. The price of one was divided by the number listed, so they looked cheaper than they were. KwikCraft now shows and buys them one at a time.
- Fixed undercut detection for stacks. Your listing's price was divided by the stack size, so undercut stacks looked like they were still selling and held back new batches.
- Fixed sales missing from profit tracking when the game had reported the listing as cancelled.
- Refreshed the bundled price estimates. Data by [Umbral Market](https://umbralmarket.com/forever).

## 1.2.2

- Settings has a **Reset mailbox** button that drops items stuck as waiting in mail. `/kcraft resetmail` does the same.
- Items you collect and list through another addon between scans no longer get stuck as waiting in mail.
- Refreshed the bundled price estimates. Data by [Umbral Market](https://umbralmarket.com/forever).

## 1.2.1

The first public beta, and a new name: ForeverTaskDirector is now **KwikCraft**.

- KwikCraft replaces ForeverTaskDirector. Log in once with both installed to copy your history, then `/reload`. After that, disable the old addon for all characters, or delete its folder. New updates only come to KwikCraft.
- `/ftd` still works beside `/kcraft`. If you had bound a key to the next step, bind it again.
- Potions, elixirs and food that have been selling well can now be restocked in batches of up to 20 crafts at a 10% return, never more than you recently sold unless that is below the normal starting batch.
- Listings you posted through Auctionator or Blizzard's window no longer count as still selling once someone undercuts them.
- Refreshed the bundled price estimates. Data by [Umbral Market](https://umbralmarket.com/forever).
- Licensed under GPL-3.0-or-later.
