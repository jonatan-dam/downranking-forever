# Changelog

The newest version comes first. The packager uploads this file as the release notes on CurseForge.

## 1.1.0

- **Spell data** from the current game build (1.60.1.71542). Power Word: Shield absorbs more at every rank up to 9 (30% at ranks 1 to 6), Drain Life deals more at ranks 1 to 5, and Riptide's heal over time gets twice as much from your spell power.
- **Group heals in the glow**: Wild Growth, Prayer of Healing and Chain Heal no longer glow for one person's missing health. They glow when at least three of your group are each hurt enough for it. `/dr group 2` to `5` changes how many.
- **Rejuvenation and Renew while yours is ticking**: the glow now remembers who you cast them on, by name (surnames included), instead of "your target". So it still knows after you target someone else and come back, and when you change target before the cast lands. This stops them glowing again in combat, where Forever hides the aura.
- **Recast on time**: while your own Rejuvenation, Renew or Wild Growth runs, its ranks now glow again in its last 20%, so you can recast it on time with the right rank. That is the last 2.4 seconds of a 12-second Rejuvenation and 3 of a 15-second Renew. A heal with a cast time, such as Wild Growth, lights that much sooner, so the new one lands as the old one ends. Ranks below the one ticking stay dark, since the game refuses them. `/dr refresh 0` to `100` sets the percentage.
- **A minimum before glowing**: a rank now waits until at least half of it would land, so a scratch no longer lights the smallest rank, and a slightly bigger wound no longer jumps to a rank that mostly overheals. `/dr minimum 0` to `100` sets the percentage; 0 is how it was.
- **Ranks you cannot cast** no longer glow: without the mana for a rank, the biggest one you can afford is considered instead, and a heal on cooldown waits until it is ready.
- **Mouseover healing**: `/dr mouseover on` makes the glow follow the friend under your mouse, and the DR macros heal them first, falling back to your target or yourself. The glow also follows the game's own mouseover casting when that is on.
- **Damage forecast**: the glow now counts the damage someone is about to take while you cast, judged by the hits they took in the last seconds, with the newest counting most. Someone being beaten on gets a bigger rank than someone with the same wound and no attacker. `/dr forecast off` goes back to the missing health alone.
- **Your talents, for every spell**: the addon now learns how much your talents raise each spell from the tooltips of its ranks, and reads every rank around that. Talents of any size are read, and planning at another level or spell power keeps them ("estimated with your talents").
- **Talented heals over time**: heals and damage over time, such as a druid's Rejuvenation and Regrowth, are now read from their tooltips when talents make them much bigger and longer than the data. Before, the addon fell back on its untalented estimate, which rated a talented Rejuvenation at little more than half and lit ranks bigger than needed. Your Rejuvenation is now also remembered for as long as the game says it lasts (15 seconds with talents, not 12).
- **Damage forecast only in a fight**: hits count only while the person is in combat, so a fall or the last hits of a fight no longer light a bigger rank afterwards.
- **Settings page**: the addon's options are now in the game's Options window, under AddOns. `/dr options` or the **Settings** button in the `/dr` window opens it. The slash commands still work.
- After updating, restart the game fully: a `/reload` does not load the addon's new files.
- **Not tried in game yet**: this version was tested solo on a druid. Healing in a party (group heals, and Rejuvenation or Renew remembered on party members), mouseover healing, staying dark without the mana for a rank, and other classes' talents have only been tested outside the game. If one misbehaves, type `/dr health` while it does, and report what it says.

## 1.0.1

- **Glow on bars** now lights when you target a party member, not only for heals on yourself. Forever hides a party member's maximum health from addons as well as their current health, so the glow had nothing to go on. Now the game compares the hidden missing health with each rank itself.
- **Glow on bars** now lights heals over time too, such as Rejuvenation and Renew. They count with their whole total, as in the tooltip's missing-health suggestion. Before, only heals with a direct part could glow.
- **Glow on bars** no longer lights Rejuvenation or Renew while your own is already ticking on the one you would heal, so following the glow does not waste mana on recasting it. This works out of combat; in combat Forever hides that aura, and the glow may still light it.

## 1.0.0

First release.

- **Rank table** (`/dr`): for every heal, shield and damage spell of priests, druids, paladins, shamans, mages and warlocks, each rank's mana, cast time, amount, amount per mana and per second, and how much of its spell power bonus it keeps under Forever's penalty on old ranks. It marks the best rank for mana and the best rank per second (DPS or HPS). Type another level or spell power to plan ahead, or pick another class.
- **Numbers from the game**: for your own ranks the amounts come from the game's tooltips, with your spell power, talents and haste. Planning views use the spell data of the Forever client itself.
- **Spell tooltips** show what the rank does for you, how it compares, and when its bonus runs out.
- **Level-up check**: lists the ranks on your action bars that have started to lose their bonus (`/dr check` at any time).
- **Glow on bars**: the action button holding the cheapest heal rank that covers the missing health pulses white. It works on the default action bars and on Bartender4's, in and out of combat, also where Forever hides health from addons. It hides while you are shapeshifted unless you turn on **Glow while shapeshifted** (`/dr forms`).
- **Modifier macros** (`/dr macro <spell>`): one macro casts the best rank for mana, with Shift the best per second, with Ctrl a small rank. The addon keeps it up to date as you train and level.
- **Diagnostics**: `/dr probe` and `/dr health` save a report of what the game tells addons, for bug reports.
