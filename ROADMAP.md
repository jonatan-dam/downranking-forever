# Roadmap

What is planned for Downrank Forever, so nothing is forgotten. Each item gets its own branch (see `CLAUDE.md` for the workflow). Update the status here on the item's branch, so it changes on `main` when the item is merged.

Status: **planned**, **in progress**, **needs in-game check** (built and tested outside the game), **done** (merged).

## Planned work

| # | Item | Branch | Status |
| --- | --- | --- | --- |
| 1 | Spell data for the installed game build | `data/build-71542` | needs in-game check |
| 2 | Group heals in the glow | `fix/glow-group-heals` | needs in-game check |
| 3 | Heals over time still glow in combat while yours ticks | `fix/glow-hot-combat` | needs in-game check |
| 4 | A minimum before glowing | `feature/glow-minimum` | needs in-game check |
| 5 | Skip ranks you cannot cast | `feature/glow-castable` | needs in-game check |
| 6 | Mouseover healing | `feature/mouseover` | needs in-game check |
| 7 | Predict incoming damage | `feature/damage-forecast` | planned |
| 8 | A settings page | `feature/settings-page` | planned |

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

Estimate how fast the unit is losing health now, project it over the heal's cast time, and choose the rank that covers the missing health plus that. Forever hides health from addons, so first find out which damage numbers are readable. May be built in stages.

### 8. A settings page

A page in the game's Settings window for what is now only slash commands, including the new settings above.

## Waiting

- Area spells (`data/aoe-spells`): Hurricane, Consecration, Blizzard and Rain of Fire. Built and reviewed; some tooltips still need a check in game.

## Ideas, not planned yet

- The level-up check lists "Less efficient" ranks under "ranks that lost bonus" even when they keep their full bonus.
- The tooltip's missing-health line cannot appear in Forever. Show how much missing health each rank covers instead.
- Support Dominos' action buttons.
- Translations.
