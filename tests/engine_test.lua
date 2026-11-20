-- Checks the engine against the numbers published in the downranking guide
-- (https://foreverchanges.pro/downranking). Run from the repository root with
-- any Lua 5.1+ interpreter:  lua tests/engine_test.lua
local ns = {}
for _, file in ipairs({ "Data.lua", "Engine.lua" }) do
  local chunk = assert(loadfile(file))
  chunk("DownrankForever", ns)
end

local failures, checks = 0, 0
local function check(cond, msg)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL: " .. msg)
  end
end
local function near(actual, expected, tolerance, msg)
  check(math.abs(actual - expected) <= tolerance,
    ("%s: expected %s, got %s"):format(msg, tostring(expected), tostring(actual)))
end
local function spell(class, key)
  for _, s in ipairs(ns.Spells[class]) do
    if s.key == key then return s end
  end
  error("no spell " .. class .. "/" .. key)
end
local function byLevel(rank, level) return rank.level <= level end
local function round10(x) return math.floor(x / 10 + 0.5) * 10 end
local function pct(x) return math.floor(x * 100 + 0.5) end

-- The fading rule: full for 17 levels, then -5% per level, none after 37.
near(ns.BonusShare(30, 1), 0.40, 1e-9, "HW r1 share at 30")
near(ns.BonusShare(30, 6), 0.65, 1e-9, "HW r2 share at 30")
near(ns.BonusShare(30, 12), 0.95, 1e-9, "level-12 rank share at 30")
near(ns.BonusShare(30, 13), 1.00, 1e-9, "level-13 rank keeps full bonus at 30")
near(ns.BonusShare(30, 4), 0.55, 1e-9, "Rejuvenation r1 share at 30")
near(ns.BonusShare(22, 4), 0.95, 1e-9, "Rejuvenation r1 share at 22")
near(ns.BonusShare(21, 4), 1.00, 1e-9, "Rejuvenation r1 share at 21")
near(ns.BonusShare(60, 20), 0.00, 1e-9, "Healing Touch r4 share at 60")
near(ns.BonusShare(60, 34), 0.55, 1e-9, "Heal r4 share at 60")
check(ns.FadeStartLevel(4) == 22, "Rejuvenation r1 starts fading at 22")
check(ns.FadeEndLevel(4) == 41, "Rejuvenation r1 has no bonus from 41")

-- Healing Wave at level 30 with 200 Spell Healing.
local hw = ns.AnalyzeSpell(spell("SHAMAN", "healing-wave"), 30, 200, byLevel)
local per1000 = { 3010, 3340, 3420, 2830, 2630 }
for r, expected in ipairs(per1000) do
  near(round10(hw.results[r].perMana * 1000), expected, 0, "HW r" .. r .. " per 1000 mana")
end
check(hw.best.rank.rank == 3, "HW best rank at 30 is rank 3")
check(hw.top.rank.rank == 5, "HW top rank at 30 is rank 5")
check(pct(ns.PerManaGain(hw.best, hw.top)) == 30, "HW rank 3 heals 30% more per mana than rank 5")
near(math.floor(hw.results[3].total + 0.5), 274, 0, "HW r3 heals 274")
near(math.floor(hw.results[4].total + 0.5), 438, 0, "HW r4 heals 438")
near(math.floor(hw.results[3].fromGear + 0.5), 136, 0, "HW r3 bonus 136")
near(math.floor(hw.results[5].fromGear + 0.5), 171, 0, "HW r5 bonus 171")
near(math.floor(hw.results[3].perSecond + 0.5), 109, 0, "HW r3 109 per second")
near(math.floor(hw.results[5].perSecond + 0.5), 175, 0, "HW r5 175 per second")
check(hw.fastest.rank.rank == 5, "HW fastest rank is the top rank")
check(hw.results[1].verdict == "keep" and hw.results[2].verdict == "keep", "HW r1/r2 worth a slot at 30")
check(hw.results[3].verdict == "best", "HW r3 best")
check(hw.results[3].isBestMana and not hw.results[3].isFastest, "HW r3 is best for mana only")
check(hw.results[5].verdict == "fastest" and hw.results[5].isFastest, "HW r5 is best HPS")
check(hw.results[6].verdict == "unavailable", "HW r6 not learnable at 30")
-- Heal what is missing: 260 missing -> rank 3 (261 to 286) is enough.
local pick = ns.CheapestCovering(hw, 260)
check(pick and pick.rank.rank == 3, "260 missing health picks HW rank 3")
near(math.floor(hw.results[3].low), 261, 0, "HW r3 low end 261")

-- A heal over time on top does not count toward missing health: Regrowth is
-- judged by its direct heal. A pure heal over time (Renew) counts its total.
local regrowth = ns.AnalyzeSpell(spell("DRUID", "regrowth"), 30, 200, byLevel)
local rg2 = regrowth.results[2]
check(rg2.low >= 400 and rg2.instantLow < 400, "Regrowth r2 reaches 400 only with its heal over time")
pick = ns.CheapestCovering(regrowth, 400)
check(not pick or (pick ~= rg2 and pick.instantLow >= 400), "400 missing is not covered by Regrowth r2's heal over time")
pick = ns.CheapestCovering(regrowth, 200)
check(pick and pick.instantLow >= 200 and ns.CoverAmount(pick) == pick.instantLow, "Regrowth covers 200 with its direct heal")
local renew = ns.AnalyzeSpell(spell("PRIEST", "renew"), 30, 200, byLevel)
pick = ns.CheapestCovering(renew, 260)
check(pick and pick.instantLow == nil and ns.CoverAmount(pick) == pick.low and pick.low >= 260,
  "Renew covers 260 with its whole heal over time")

-- The guide's best rank of each heal at level 30 with 200 Spell Healing.
local bestAt30 = {
  { "PRIEST", "heal", 1, 6 },
  { "PRIEST", "flash-heal", 1, 4 },
  { "PRIEST", "renew", 1, 153 },
  { "DRUID", "healing-touch", 2, 28 },
  { "DRUID", "regrowth", 1, 32 },
  { "DRUID", "rejuvenation", 1, 98 },
  { "PALADIN", "holy-light", 2, 39 },
  { "PALADIN", "flash-of-light", 1, 25 },
  { "SHAMAN", "healing-wave", 3, 30 },
  { "SHAMAN", "lesser-healing-wave", 1, 9 },
}
for _, row in ipairs(bestAt30) do
  local class, key, bestRank, gain = row[1], row[2], row[3], row[4]
  local a = ns.AnalyzeSpell(spell(class, key), 30, 200, byLevel)
  check(a.best.rank.rank == bestRank, ("%s best rank %d, got %d"):format(key, bestRank, a.best.rank.rank))
  check(pct(ns.PerManaGain(a.best, a.top)) == gain,
    ("%s +%d%% vs top, got +%d%%"):format(key, gain, pct(ns.PerManaGain(a.best, a.top))))
end

-- Every rank evaluates to finite, positive numbers at every level.
for class, list in pairs(ns.Spells) do
  for _, s in ipairs(list) do
    for level = 1, 60 do
      local a = ns.AnalyzeSpell(s, level, 300, byLevel)
      for _, res in ipairs(a.results) do
        local ok = res.total > 0 and res.total < 1e6 and res.perMana >= 0 and res.perSecond > 0
          and res.share >= 0 and res.share <= 1 and res.low <= res.high
        if not ok then
          check(false, ("%s/%s rank %d at level %d"):format(class, s.key, res.rank.rank, level))
        end
      end
      if level >= s.ranks[1].level then
        check(a.best ~= nil, ("%s/%s has a best rank at level %d"):format(class, s.key, level))
      end
    end
  end
end

-- Spell IDs index back to their rank.
local count = 0
for id, rank in pairs(ns.BySpellID) do
  count = count + 1
  check(rank.id == id and rank.spell.ranks[rank.index] == rank, "index for spell " .. id)
end
check(count == 424, "424 ranks indexed, got " .. count)

-- The guide: for damage, the top rank deals the most per second.
for class, list in pairs(ns.Spells) do
  for _, s in ipairs(list) do
    if s.kind == "damage" then
      for _, level in ipairs({ 30, 45, 60 }) do
        local a = ns.AnalyzeSpell(s, level, 300, byLevel)
        if a.top then
          check(a.fastest == a.top, ("%s/%s at %d: best DPS is rank %d, top rank is %d"):format(
            class, s.key, level, a.fastest.rank.rank, a.top.rank.rank))
        end
      end
    end
  end
end

print(("%d checks, %d failures"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
