# Downrank Forever

A World of Warcraft: Forever addon that shows which rank of each heal and nuke is best for your mana and which is best per second (DPS or HPS), at your level and with your gear. It accounts for Forever's penalty on old ranks.

For your own ranks it reads the numbers from the game itself: each rank's amount from its tooltip text, and its mana cost and cast time from the game. Those already include your spell power, Forever's penalty, your talents and your haste, and they follow every patch. For planning at another level or spell power it uses the spell data from the game client itself (build 1.60.1.71542) and the penalty rule from the [downranking guide](https://foreverchanges.pro/downranking) on foreverchanges.pro.

## What it does

- **Spell tooltips** (spellbook, action bars, chat links) get a short block:
  - what this rank heals or deals at your level and spell power, per mana and per second of casting
  - how much of its spell power bonus it still keeps, and when that runs out
  - your best rank for mana (gold) and your best DPS or HPS rank (blue), and how this rank compares
  - the cheapest rank that covers the missing health of whoever the heal would land on, with its direct heal, or over time for a heal over time like Renew. That is a friendly party or raid member you target, or you when you have no friendly target.
- **`/dr` opens a rank table** for every spell of your class. It lists each rank's mana, cast time, amount, per mana, per second and bonus kept, and marks it *Best for mana*, *Best DPS* (or *HPS*), both, *Worth a slot*, *Less efficient* or *Not trained*. You can type another level or spell power to plan ahead (for example level 60 with 860 Spell Healing) and pick another class from the dropdown; those views are estimated from the data, and the table says which you are looking at. You can drag a row to an action bar, or shift-click it to put `/cast Healing Wave(Rank 3)` in chat.
- **On level up** it lists the ranks on your action bars that have started losing their bonus (`/dr check` does the same at any time).

### One-button helpers

The game does not let an addon choose what you cast: casting must come from your key press, and macros cannot check health. Within those rules, two helpers get close. Choose them in the `/dr` window's second dropdown or with `/dr helper`: **Glow on bars** (the default), **Modifier macros**, **Glow and macros**, or **No helpers**.

- **Glow on bars.** Put a few ranks of a heal on your action bars: the default ones, or those of a bar addon built on LibActionButton, such as Bartender4 (ElvUI should work too, but is not tested). While someone is missing health, the button holding the cheapest of those ranks that covers it pulses white: with its direct heal, or, for a heal over time like Rejuvenation or Renew, with its whole total. When none covers it, the biggest rank pulses.
  - It updates live, also in combat. If the game stops saying what a button holds during a fight, the glow goes by what it read there before the fight.
  - Forever hides current health from addons, even out of combat. There the addon works out, for each rank on your bars, the health range in which it is the one to cast. It hands the game one curve per button, and the game sets the glow's brightness from the hidden health. The addon never sees the number. That needs the unit's maximum health, which the game shows only for you.
  - For a party member the game hides the maximum health too. There each button gets two hidden status bars that the game fills from the missing health, and the glow shows only when the fills say it is that rank's turn. Again the addon never sees the number.
  - A rank waits until at least half of it would land. Until then the next smaller rank stays lit, and below half of your smallest rank nothing glows. `/dr minimum 0` to `100` sets that share: 0 glows at any missing health, 100 only when all of the heal would land.
  - The damage someone is about to take counts as missing health too. The addon looks at the hits they took in the last seconds, the newest counting most, and how many more will land while you cast. So a wounded tank under attack gets a bigger rank than someone with the same wound and no attacker. It only adds damage, never heals, and at full health nothing glows. It counts only while the person is in a fight, so a fall or the end of a fight lights nothing bigger. It works for you, your target and your party, not yet for group heals. Forever hides how hard each hit was in combat, so the game does the adding up itself. `/dr forecast off` turns it off.
  - Ranks you lack the mana for, or that are on cooldown, do not glow. The choice is then among the ranks you can cast. If the game hides this in combat, every rank counts as castable.
  - Each heal on your bars gets its own glow, so a Rejuvenation and a Healing Touch rank may pulse at once. Regrowth counts only its direct heal, as in the tooltip. Channelled heals such as Tranquility do not glow.
  - Group heals (Wild Growth, Prayer of Healing, Chain Heal) go by your group, not by one person. One glows when at least three of you and your party are each hurt enough for it: the same share (half at first) must land on each. With several ranks on your bars, the biggest that does so glows. In a raid that is your own group. People who are dead or out of range do not count, and alone they never glow. `/dr group 2` to `5` changes how many must be hurt. While your own Wild Growth runs, it does not glow again until its last 20% (`/dr refresh`, below).
  - While your own Rejuvenation or Renew (any rank) ticks on the one you would heal, its ranks do not pulse until it is about to end, so you do not cast it over itself. They pulse again in its last 20% (Wild Growth too), so you can recast it on time with the right rank. That is the last 2.4 seconds of a 12-second Rejuvenation and 3 of a 15-second Renew. A heal that talents make longer counts with the game's duration: 3 seconds of a druid's 15-second Rejuvenation. A heal with a cast time, such as Wild Growth, lights that much sooner, so the new one lands as the old one ends. Only the rank that is ticking and higher ones pulse then: the game refuses a lower rank over a higher one ("A more powerful spell is already active"). `/dr refresh 0` to `100` sets the percentage. Someone else's does not count, and Regrowth still pulses. In combat Forever hides the aura from addons; the addon then goes by your own casts, remembered for each person by name. One that is dispelled early stays remembered until its time is up. `/dr health` says what the glow could see ("remembered" when it went by your cast) and how it saw your last cast.
  - While you are shapeshifted (a druid form; Ghost Wolf and Shadowform should count too, but are not tested yet), where heals cannot be cast, the glow hides. To show it there too, tick **Glow while shapeshifted** in the helper dropdown, or type `/dr forms on`.
  - The heal goes to your friendly target, or to you when you have none or have an enemy targeted.
  - With `/dr mouseover on` it goes to the friend under your mouse first, if there is one. Turn it on if you heal with `[@mouseover]` macros, such as this addon's. When the game's own mouseover casting is on, the glow follows your mouse without it.
  - In Forever any friendly target works, as long as the game shows its maximum health.
  - On clients that show health directly, only you and your group do, because other players' health is only a percentage there.
- **Modifier macros.** `/dr macro healing wave`, or **Make macro** in the window, makes a character macro called `DR Healing Wave` and puts it on your cursor for an action bar. Long names shorten to initials, such as `DR LHW`.
  - No modifier casts the best rank for mana.
  - Shift casts the best rank per second.
  - Ctrl casts the smallest rank worth a slot, for topping up. On a damage spell it casts rank 1, for its effect. It is Ctrl rather than Alt because Alt is the game's self-cast key.
  - With `/dr mouseover on`, each of these heals the living friend under your mouse first, and otherwise whoever it would have. Do not add `[@mouseover]` to the macro yourself: the addon would overwrite it.

  Clicking the macro works with any modifier. If you bind it to a key, avoid number keys you also use with Shift or Ctrl: by default Shift+1 to 6 switch action bar pages and Ctrl+1 to 0 press pet buttons, and the game uses those bindings before the macro sees the modifier. Either bind the macro to another key, or clear those bindings in Key Bindings.

  The macro only ever names ranks you have trained. The addon rewrites it as you train ranks, level and change gear. The game only allows that out of combat, and the addon also waits while the macro window is open, so a change can wait for the fight to end or for the window to close. If you delete the macro yourself, the addon stops keeping it rather than making it again. While the helper setting leaves macros off, your macros stay on your bars but are not updated.

After updating to a version with new files, restart the game fully: a `/reload` does not load new addon files. `/dr helper` says so if they are missing.

Covered: priest, druid, paladin, shaman, mage and warlock heals, shields and damage spells, 68 spells and 424 ranks. Hurricane, Consecration, Blizzard and Rain of Fire are not covered yet: their damage comes from separate area effects the data build does not read.

## Install

Download a release zip and unzip it into:

```
World of Warcraft\_forever_\Interface\AddOns\
```

so that you have `...\AddOns\DownrankForever\DownrankForever.toc`, then restart the game.

From source: the repository root is the addon folder. Clone or link it as `AddOns\DownrankForever` (the folder must be named `DownrankForever`); `tools/` and `tests/` are left out of releases.

## Settings

The addon's options are in the game's Options window, under AddOns. `/dr options` opens them out of combat, and so does the **Settings** button in the `/dr` window. Each one is also a command.

## Commands

| Command | Does |
| --- | --- |
| `/dr` | open or close the rank table |
| `/dr <spell>` | open the table on a spell, e.g. `/dr healing wave` |
| `/dr options` | open the settings page |
| `/dr help` | list the commands and your settings |
| `/dr check` | list fading ranks on your action bars |
| `/dr tooltip` / `/dr tooltip on` / `off` | toggle the tooltip block, or turn it on or off |
| `/dr missing` / `/dr missing on` / `off` | toggle the missing-health suggestion, or turn it on or off |
| `/dr alerts` / `/dr alerts on` / `off` | toggle the level-up check, or turn it on or off |
| `/dr mode known` / `/dr mode level` | count ranks from your spellbook (default), or every rank up to your level |
| `/dr numbers game` / `/dr numbers data` | read amounts, mana and cast times from the game (default), or estimate them from the data |
| `/dr helper` | show the helpers' status: buttons found, ranks lit, macros kept |
| `/dr helper glow` / `macro` / `both` / `off` | choose the one-button helpers |
| `/dr forecast` / `/dr forecast on` / `off` | the glow counts the damage someone is about to take (on at first) |
| `/dr mouseover` / `/dr mouseover on` / `off` | the glow follows the friend under your mouse, and the macros heal them first (off at first) |
| `/dr forms` / `/dr forms on` / `off` | toggle whether the glow shows while you are shapeshifted (off at first) |
| `/dr refresh <0-100>` | in what last part of your heal over time its ranks glow again, in percent of its duration (20 at first) |
| `/dr minimum <0-100>` | how much of a heal must land before its rank glows, in percent (50 at first) |
| `/dr group <2-5>` | how many of your group must be hurt before a group heal glows (3 at first) |
| `/dr macro <spell>` | make a modifier macro for that spell and keep it up to date |
| `/dr macro list` / `/dr macro remove <spell>` | list the macros kept up to date, or delete one |
| `/dr health` | show which health values the game lets addons read right now; the last 10 checks are saved for the developers |
| `/dr probe` / `/dr probe <spell>` | record what the game itself reports for each rank (see below) |

`/downrank` works too.

## How it calculates

**Your ranks, now.** Each rank's tooltip text gives what it heals or deals for you right now, and the game gives its mana cost and cast time. The addon takes the "X to Y" range (its middle) or the total of a heal over time from the text; for a channeled spell the text may give one tick ("87 every 2 sec") or the total ("over 3 sec"), and both are tried. It finds them as the numbers closest to its own estimate, so it does not depend on the wording and skips durations and ranges in yards. A heal or damage over time that talents make up to three times bigger and longer than the data is still read, and so is its longer duration. Per mana and per second follow from those numbers. If a rank's tooltip text cannot be read yet, its amount is estimated from the data and marked with `*`. The estimate is scaled to match the ranks the game did describe, so your talents still count, and its mana cost and cast time still come from the game when it gives them. The tooltip says when its advice leans on such an estimate.

**Your talents.** Talents multiply every rank of a spell alike, so each spell has one factor between the game's numbers and the data's estimate, per effect: a druid's Rejuvenation 1.74, its Regrowth 1.1 for the direct heal and 1.56 for the heal over time. The addon finds it as the ratio most of a spell's ranks share in their texts (durations and distances do not grow with the rank, so they never line up), then reads each rank around the estimate times that factor. So talents of any size are read, in any language, without a list of talents, as long as the amount is the number in the text that grows with the rank. Where two numbers grow alike (Hellfire's damage to you and to enemies), the one nearer the data's estimate is taken, as before. Planning at another level or spell power keeps the factor; the table then says "estimated with your talents". Other classes use the data alone.

**Planning.** For another level or spell power, and for other classes, the addon estimates each rank from the data. For a rank learned at level `T`, at your level `L`:

```
bonus share = 1 - (L - 17 - T) × 0.05, between 0 and 1
amount      = rank base (growing per level until the rank's max level)
            + spell power × coefficient × bonus share
```

A rank keeps its full bonus for 17 levels after you learn it, then loses 5% of it per level, and keeps nothing 37 levels after. Heals over time count every tick, and Chain Heal counts all three targets. Instant spells count as a 1.5 second global cooldown for "per second".

The ranks are classified like the guide's table:

- **Best for mana**: the most healing or damage per point of mana.
- **Best DPS** (damage) or **Best HPS** (heals): the most per second of casting. Instant spells count as a 1.5 second global cooldown. One rank can be both. For damage it is the top rank, as the guide says.
- **Less efficient**: smaller than the best rank *and* at least 10% less per mana than your top rank, so only worth it for a very small heal.
- **Worth a slot**: everything else you know.

Crits raise every rank by the same share, so they do not change which rank is best. The game's numbers already include your talents.

## Caveats

- The 5%-per-level rule is not official. It was measured on heals in the beta up to level 30. Above 30, and for damage spells, it is the guide's assumption. It only affects the planning view and the "keeps X% of its bonus" line. Amounts for your own ranks come from the game.
- The beta measurements stray from the rule for a few rank 1 spells. Healing Touch 1 and Holy Light 1 behave as if learned at level 0, and Healing Wave 1 fades a bit faster. The planner uses the rule, like the site.
- The missing-health suggestion uses the low end of each rank's range and ignores crits. A heal over time on top of a direct heal (Regrowth) does not count toward it; a pure heal over time (Renew, Rejuvenation, Riptide) counts its whole total, healed over its duration. It only works on yourself and your group, where health values are exact.
- The TOC targets interface `16001`, the version the other Forever addons use.
- The glow works with the default action bars and with bar addons built on LibActionButton: Bartender4 is tested, ElvUI is not. Other bar addons, such as Dominos, use their own buttons, and the addon does not find those.
- Forever runs on the newer game engine, which hides numbers from addons. `/dr health` showed that your current health is hidden at all times, in and out of combat. Your maximum health is readable; a party member's or an enemy's is hidden too.
  - So the tooltip's missing-health line cannot appear in Forever.
  - The glow still works, through curves or status bars the game fills itself (see the glow above).
  - `/dr helper` tells you which way the glow is working.
  - In combat the game also hides your spell power, and may hide a spell's description, mana cost and cast time. The addon then uses what the game showed before the fight: your spell power and each spell's numbers, talents included. For a spell the game never showed, it uses its own data. A buff that starts mid-fight counts from the next fight on.

## Development

```
Data.lua                     every rank's numbers, from the game client (generated)
Engine.lua                   the data model: penalty rule, amounts, best rank
Live.lua                     reads amounts, mana and cast times from the game
Core.lua                     settings, spellbook, spell power, bar check, commands
Tooltip.lua                  the tooltip block
UI.lua                       the /dr window
Gates.lua                    glows the game shows itself from health it hides
Forecast.lua                 how much damage someone will take while your heal is on its way
Glow.lua                     lights up the action button holding the rank to cast
Macros.lua                   modifier macros kept up to date (DR <spell>)
Settings.lua                 the page in the game's Options window
Probe.lua                    /dr probe
tools/spells.json            which spell IDs make up each spell, by class (maintained by hand)
tools/extract-db2.js         reads the client's spell tables into tools/forever.json
tools/gen-lua.js             turns tools/forever.json into Data.lua
tests/engine_test.lua        checks the math against every number published in the guide
tests/smoke_test.lua         loads the whole addon against a mocked WoW API, including real tooltip text from the game
tools/run-lua.js             runs and syntax-checks the Lua files in Node (npm test, npm run check)
.pkgmeta                     release packaging: what the zip leaves out
CLAUDE.md, .claude/agents/   workflow and subagents for Claude sessions
```

### Probe: can the numbers come from the game?

`/dr probe` asks the client about every rank of your class: its description text, mana cost, cast time, learn level, tooltip lines and whether the spellbook reports it. It compares each description with the addon's model in three versions: with your spell power and Forever's penalty, without the penalty, and without spell power. It prints a summary in chat, and `/dr probe <spell>` prints every rank. After a `/reload` the full report is in `WTF\Account\<account>\SavedVariables\DownrankForever.lua`, under `probe` for the whole class and `probeSpells` for single spells. A report stays there until the next probe of the same kind replaces it. The game rounds the amounts it shows down, and the probe allows for that. The more spell power you wear, the clearer the comparison.

For each rank the probe measures the share of its bonus the game applies, (game amount - amount without spell power) / full bonus, like the site's beta measurements. It compares that with the rule and gives a margin for rounding.

Results from a level 31 druid with 4 spell power, all 74 ranks of 10 spells:

- The client gives a description, mana cost, cast time and learn level for every rank, learned or not.
- Mana cost and learn level match the data on all 74.
- Cast times come back with your haste applied (all 44 cast-time ranks exactly 13% shorter).
- Every amount matches the data's middle value to within about half a point. The data's min-max ranges are often 1 to 2 points narrower than the game's (Wrath, Moonfire, Regrowth), so the game's own numbers are the more exact ones.
- At 4 spell power most ranks' whole bonus is 1 to 4 points, about the size of the rounding. Only Rejuvenation ranks 1 and 2 can test the penalty, and both follow the rule. No rank contradicts it. Damage spells need more spell power to test.

### Data from the game client

All numbers in `Data.lua` come from the WoW Forever client's own spell tables (DB2 files: SpellEffect, SpellLevels, SpellMisc, SpellPower, SpellCastTimes, SpellDuration, SpellName). [wago.tools](https://wago.tools/builds) publishes them as CSV for every Forever build (product `wowf`). `tools/spells.json` is the only hand-kept part: which spell IDs are the ranks of each spell.

To refresh the data after a game update, use the new build number (shown on the login screen and on wago.tools):

```
node tools/extract-db2.js 1.60.1.71542 tools/db2 tools/forever.json
node tools/gen-lua.js tools/forever.json Data.lua
```

The CSVs are downloaded into `tools/db2/` (git-ignored). When this replaced the earlier data, all 424 ranks came out identical.

### Tests and workflow

The tests run in Node, with nothing else to install:

```
npm ci --ignore-scripts
npm test
```

`npm run check` checks every Lua file's syntax. Any Lua 5.1+ interpreter also works, run from the repository root: `lua tests/engine_test.lua` and `lua tests/smoke_test.lua`.

Each task gets its own git branch, merged into `main` when it is done. `CLAUDE.md` describes the workflow for Claude sessions, and the subagents in `.claude/agents/` help with it:

- `forever-api-scout` checks how addons installed for Forever use an API.
- `lua-reviewer` reviews a branch before it is merged.
- `probe-analyst` reads `/dr probe` reports.

`.pkgmeta` keeps the development files out of the release zip: `tests/`, `tools/`, `CLAUDE.md`, `RELEASING.md`, the npm files and everything starting with a period.

### Releasing

Pushing a version tag (`v1.0.0`) makes a release: GitHub Actions runs the tests, then the BigWigs packager uploads the zip to CurseForge and to a GitHub release. `RELEASING.md` has the one-time setup and the steps for each release. `CHANGELOG.md` lists the changes for players, newest first; the packager uploads it as the release notes. The tests also run on every push (`.github/workflows/tests.yml`).

Spell data: the WoW Forever client, via [wago.tools](https://wago.tools). The 5%-per-level penalty rule: the [downranking guide](https://foreverchanges.pro/downranking) on foreverchanges.pro (guide by Vektor; measurements by Whiteleaf, DoubleZug and holypalaswe).

## License

MIT. See `LICENSE`.
