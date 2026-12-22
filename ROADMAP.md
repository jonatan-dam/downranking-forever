# Roadmap

What is planned for Downrank Forever, so nothing is forgotten. Each item gets its own branch (see `CLAUDE.md` for the workflow). Update the status here on the item's branch, so it changes on `main` when the item is merged.

Status: **planned**, **in progress**, **needs in-game check** (built and tested outside the game), **done** (merged).

## Planned work

| # | Item | Branch | Status |
| --- | --- | --- | --- |
| 1 | Spell data for the installed game build | `data/build-71542` | needs in-game check |
| 2 | Group heals in the glow | `fix/glow-group-heals` | needs in-game check |
| 3 | Heals over time still glow in combat while yours ticks | `fix/glow-hot-combat`, `fix/hot-in-combat` | confirmed in game on yourself (the cause was surnames); a party member is untested |
| 4 | A minimum before glowing | `feature/glow-minimum` | needs in-game check |
| 5 | Skip ranks you cannot cast | `feature/glow-castable` | needs in-game check |
| 6 | Mouseover healing | `feature/mouseover` | needs in-game check |
| 7 | Predict incoming damage | `feature/damage-forecast` | stage 1 needs in-game check |
| 8 | A settings page | `feature/settings-page` | needs in-game check |
| 9 | Light a heal over time again before yours ends | `feature/hot-refresh` | needs in-game check |
| 10 | Your talents, from your tooltips | `fix/solo-test-findings`, `feature/talent-factor` | needs in-game check |

Each branch is built on the one above it. `fix/review-findings`, on top of them all, fixes what the review of items 2 to 8 found. Check that one in game, then merge it: it brings the rest along.

### 1. Spell data for the installed game build

`Data.lua` came from build 1.60.1.70959; the installed game is 1.60.1.71542. Refreshed: 17 of 424 ranks changed (Power Word: Shield 1 to 9, Drain Life 1 to 5, Riptide 1 to 3). The branch `data/aoe-spells` changes the same generated files: whichever is merged second regenerates them.

### 2. Group heals in the glow

Wild Growth, Prayer of Healing and Chain Heal glow for one person's missing health, as if they were single-target heals. Now they glow when enough of your group are each missing what the heal does for them (`/dr group`). The game decides from the hidden health, through gates (`Gates.lua`).

### 3. Heals over time still glow in combat while yours ticks

Forever hides the aura in combat. The addon remembers your casts instead, but in game that did not work. Casts were remembered on "target", so every target change lost them; they are now remembered on the person, from the name the game gives when the cast is sent. If one still glows while yours ticks, run `/dr health` in that fight: its "last heal over time cast" line says what the game showed.

### 4. A minimum before glowing

The smallest rank pulsed at 1 missing health. Now every rank waits until a share of it would land (`/dr minimum`, half at first), and until then the rank below it stays lit.

### 5. Skip ranks you cannot cast

Ranks you lack the mana for, or that are on cooldown, do not glow. To check in game: whether the game still says so in combat (the "not castable" part of `/dr health`). If it hides it, every rank counts as castable.

### 6. Mouseover healing

`/dr mouseover on`: the glow follows the friend under the mouse, and the macros get `[@mouseover,help,nodead]`. The glow also follows the game's own mouseover casting. To check in game: whether the gates accept the `mouseover` unit (`/dr health` with the mouse over a party member's frame).

### 7. Predict incoming damage

Choose the rank that covers the missing health plus the damage that will land while the heal is on its way. `Forecast.lua` has the formula.

- **Stage 1, built:** the damage per second from the last 8 hits, the newest counting most (4 seconds of memory), times the longest cast of the spell's ranks. Forever hides each hit's amount in combat and blocks the combat log, so the addon never knows the rate: it weighs the hits by age, and the game adds them up as the lengths of status bars. To check in game: whether `UNIT_COMBAT` reaches you, your target and your party, and whether its hidden amounts are accepted by the bars (`/dr health` in a fight, the "damage to come" part). Under attack it replaces the curves, which are known to work, so if the glow stops while you are being hit but works with `/dr forecast off`, the forecast must be off by default until that is solved.
- **Stage 2:** choose between spells, not only between ranks: light the faster heal when someone would not live until the slow one lands. The gates could compare the hidden health with the damage to come.
- **Stage 3:** count heals already on their way (`UnitGetIncomingHeals`, hidden in combat but accepted by bars), so two healers do not both cover the same wound. Bring group heals into the forecast.
- **Tuning:** the memory, and how far a heal over time looks ahead (6 seconds), are guesses until played with.

### 8. A settings page

A page in the game's Options window (AddOns) for what was only slash commands, with the new settings above. To check in game: the sliders, the dropdown and the section titles, which no installed Forever addon uses. `/dr options` names any the client refused.

### 9. Light a heal over time again before yours ends

Asked for after the first in-game test: recasting a few seconds early is normal, and the glow should still show the right rank then. `/dr refresh` (20% at first) is a share of each heal's own duration, plus its cast time. Tested in game: the game refuses a lower rank of Rejuvenation over your own higher one ("A more powerful spell is already active"), so in this window only the ticking rank and higher ones light (`fix/hot-in-combat`). Regrowth's lower ranks can be cast over a higher one: the direct heal lands and the higher heal over time stays, so they keep lighting.

### 10. Your talents, from your tooltips

Found in the solo test: a level 56 druid's talents make Rejuvenation 1.74 times the data and 15 seconds long, too far from the data for the tooltip reader, so the addon fell back on untalented numbers and lit bigger ranks. Now each spell gets the factor its ranks' texts share (game number over data estimate, per effect), and every rank is read around the estimate times that factor. Planning views at another level or spell power keep the factor. The duration is read from the text too. To check in game: `/dr` shows "game numbers" for Rejuvenation and Regrowth with amounts as in their tooltips; at another level it says "estimated with your talents". Other classes are untested: a `/dr probe` from a talented priest, shaman or paladin would show it.

## Waiting

- Area spells (`data/aoe-spells`): Hurricane, Consecration, Blizzard and Rain of Fire. Built and reviewed; some tooltips still need a check in game.

## Ideas, not planned yet

- The level-up check lists "Less efficient" ranks under "ranks that lost bonus" even when they keep their full bonus.
- The tooltip's missing-health line cannot appear in Forever. Show how much missing health each rank covers instead.
- Support Dominos' action buttons.
- Translations.
