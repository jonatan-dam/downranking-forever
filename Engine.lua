-- Pure calculation engine: no WoW API calls, so it can be tested outside the game.
--
-- The model follows the downranking guide on foreverchanges.pro:
--   * A rank's amount is its own base value plus a bonus from your spell power.
--   * The bonus is spell power x the rank's coefficient x the share it keeps.
--   * In Forever a rank keeps its full coefficient for 17 levels after you learn
--     it, then loses 5% of it per level, and keeps nothing 37 levels after:
--         share = 1 - (playerLevel - 17 - learnLevel) * 0.05, clamped to [0, 1]
--     (measured in the beta up to level 30, extrapolated above that).
--   * A rank's own base value grows a little per level until its max level.
local _, ns = ...

ns.FULL_BONUS_LEVELS = 17 -- levels after learning a rank with the full bonus
ns.FADE_LEVELS = 20       -- then 5% (1/20) is lost per level
ns.GCD = 1.5              -- instant spells still cost a global cooldown
ns.MEASURED_TO = 30       -- the fading rule was measured up to this level
ns.DROP_THRESHOLD = 0.9   -- "less efficient": 10%+ worse per mana than the top rank

local floor, max, min = math.floor, math.max, math.min

-- Share of its coefficient a rank learned at learnLevel keeps at level.
function ns.BonusShare(level, learnLevel)
  local over = level - ns.FULL_BONUS_LEVELS - learnLevel
  if over <= 0 then return 1 end
  if over >= ns.FADE_LEVELS then return 0 end
  return (ns.FADE_LEVELS - over) / ns.FADE_LEVELS
end

-- First level at which the rank keeps less than its full bonus.
function ns.FadeStartLevel(learnLevel)
  return learnLevel + ns.FULL_BONUS_LEVELS + 1
end

-- First level at which the rank keeps none of its bonus.
function ns.FadeEndLevel(learnLevel)
  return learnLevel + ns.FULL_BONUS_LEVELS + ns.FADE_LEVELS
end

-- Total multiplier of a chain spell when every jump lands (1 + j + j^2 ...).
function ns.ChainFactor(part)
  local targets = part.chain or 1
  if targets <= 1 then return 1 end
  local jump, factor, sum = part.jump or 1, 1, 1
  for _ = 2, targets do
    factor = factor * jump
    sum = sum + factor
  end
  return sum
end

-- Evaluates one rank at a player level and spell power.
-- total, perMana and perSecond count every tick and every chain jump.
-- low/high are the first target's range for direct effects.
-- parts lists each effect for the first target (periodic amounts over all ticks).
-- shareOverride replaces the level penalty (1 = no penalty), for comparisons.
-- factors, if given, multiplies each effect (by its index in rank.parts): the
-- player's talents, as ns.FindTalentFactors measured them. talented is then true.
function ns.EvaluateRank(rank, level, power, shareOverride, factors)
  local share = shareOverride or ns.BonusShare(level, rank.level)
  local levels = max(0, min(level, rank.maxLevel or rank.level) - rank.level)

  local fromRank, fromGear, first, spread = 0, 0, 0, 0
  local instantLow -- low end of the direct effects on the first target; nil for a pure heal over time
  local parts = {}
  for i, part in ipairs(rank.parts) do
    local factor = factors and factors[i] or 1
    -- The game truncates per-level growth to whole points.
    local value = part.base + floor((part.perLevel or 0) * levels + 1e-6)
    local bonus = (part.coef or 0) * power * share
    local ticks, halfSpread = 1, 0
    if part.type == "periodic" then
      ticks = part.ticks or 1
      value, bonus = value * ticks, bonus * ticks
    elseif part.variance then
      halfSpread = part.base * part.variance / 2 * factor
      spread = spread + part.base * part.variance * factor
    end
    value, bonus = value * factor, bonus * factor
    local amount = value + bonus
    parts[#parts + 1] = {
      type = part.type,
      amount = amount,
      low = amount - halfSpread,
      high = amount + halfSpread,
      ticks = ticks,
    }
    if part.type ~= "periodic" then instantLow = (instantLow or 0) + amount - halfSpread end
    local targets = ns.ChainFactor(part)
    first = first + amount
    fromRank = fromRank + value * targets
    fromGear = fromGear + bonus * targets
  end

  local total = fromRank + fromGear
  local cast = rank.cast or 0
  local busy = rank.channel and cast or max(cast, ns.GCD)
  return {
    rank = rank,
    source = "data",
    share = share,
    fromRank = fromRank,
    fromGear = fromGear,
    total = total,
    first = first,
    low = first - spread / 2,
    high = first + spread / 2,
    instantLow = instantLow,
    mana = rank.mana,
    cast = cast,
    busy = busy,
    duration = rank.duration,
    talented = factors ~= nil,
    parts = parts,
    perMana = rank.mana > 0 and total / rank.mana or 0,
    perSecond = busy > 0 and total / busy or total,
  }
end

-- In a view with the game's numbers, a rank the game has not described (yet)
-- is estimated from the data, which knows nothing of talents. Its amounts are
-- scaled by the median of game / data over the ranks the game did describe,
-- so it compares fairly with them. res.scale records the factor.
function ns.ScaleEstimates(results)
  local ratios = {}
  for _, res in ipairs(results) do
    if res.source == "game" and (res.modelTotal or 0) > 0 then
      ratios[#ratios + 1] = res.total / res.modelTotal
    end
  end
  local n = #ratios
  if n == 0 then return end
  table.sort(ratios)
  local ratio = (ratios[floor((n + 1) / 2)] + ratios[floor(n / 2) + 1]) / 2
  for _, res in ipairs(results) do
    if res.source ~= "game" then
      res.scale = ratio
      res.total, res.first = res.total * ratio, res.first * ratio
      res.low, res.high = res.low * ratio, res.high * ratio
      if res.instantLow then res.instantLow = res.instantLow * ratio end
      res.fromRank, res.fromGear = res.fromRank * ratio, res.fromGear * ratio
      res.perMana = res.mana > 0 and res.total / res.mana or 0
      res.perSecond = res.busy > 0 and res.total / res.busy or res.total
    end
  end
end

-- True when a game-numbers analysis had to estimate any rank the player has.
function ns.HasEstimates(analysis)
  if not analysis.live then return false end
  for _, res in ipairs(analysis.results) do
    if res.available and res.source ~= "game" then return true end
  end
  return false
end

-- Evaluates every rank of a spell and classifies them like the guide's table:
--   best        the most per point of mana ("best for mana"); may also be the fastest
--   fastest     the most per second of casting ("best DPS" or "best HPS")
--   keep        worth a slot
--   drop        smaller than the best rank and at least 10% less per mana than
--               the top rank: only worth it for a very small heal
--   unavailable not trained (or not learnable yet at this level)
-- isAvailable(rank, level) decides which ranks the player can cast.
-- evaluate(rank, level, power) defaults to the data model (ns.EvaluateRank);
-- ns.EvaluateLive reads the game's own numbers instead.
function ns.AnalyzeSpell(spell, level, power, isAvailable, evaluate)
  evaluate = evaluate or ns.EvaluateRank
  local live = evaluate == ns.EvaluateLive -- planning with talents (ns.Evaluator) is not
  local shared = live and {} or nil -- what EvaluateLive works out once for all ranks
  local results, best, top, fastest = {}, nil, nil, nil
  for i, rank in ipairs(spell.ranks) do
    local res
    if live then res = evaluate(rank, level, power, shared) else res = evaluate(rank, level, power) end
    res.available = isAvailable(rank, level) and true or false
    results[i] = res
  end
  if live then ns.ScaleEstimates(results) end

  for _, res in ipairs(results) do
    local rank = res.rank
    if res.available then
      -- Strict comparisons keep the cheaper rank on ties.
      if not best or res.perMana > best.perMana + 1e-9 then best = res end
      if not fastest or res.perSecond > fastest.perSecond + 1e-9 then fastest = res end
      if not top or rank.rank > top.rank.rank then top = res end
    end
  end

  for _, res in ipairs(results) do
    res.isBestMana = res == best
    res.isFastest = res == fastest
    if not res.available then
      res.verdict = "unavailable"
    elseif res == best then
      res.verdict = "best"
    elseif res == fastest then
      res.verdict = "fastest"
    elseif res.total < best.total and res.perMana <= top.perMana * ns.DROP_THRESHOLD then
      res.verdict = "drop"
    else
      res.verdict = "keep"
    end
  end

  return {
    spell = spell,
    level = level,
    power = power,
    live = live,
    results = results,
    best = best,
    top = top,
    fastest = fastest,
  }
end

-- How much more per mana a result gives than another, as a fraction (0.3 = +30%).
function ns.PerManaGain(res, than)
  if not res or not than or than.perMana <= 0 then return 0 end
  return res.perMana / than.perMana - 1
end

-- The least a rank heals its first target for: its direct heal right away,
-- or the whole total of a heal over time that has no direct part.
function ns.CoverAmount(res)
  return res.instantLow or res.low
end

-- Cheapest available rank whose smallest first-target amount covers `missing`.
function ns.CheapestCovering(analysis, missing)
  local pick
  for _, res in ipairs(analysis.results) do
    if res.available and ns.CoverAmount(res) >= missing then
      if not pick or res.mana < pick.mana then pick = res end
    end
  end
  return pick
end

-- Indexes every rank by spell ID and links ranks back to their spell.
ns.BySpellID = {}
for class, list in pairs(ns.Spells) do
  for _, spell in ipairs(list) do
    spell.class = class
    for i, rank in ipairs(spell.ranks) do
      rank.spell = spell
      rank.index = i
      ns.BySpellID[rank.id] = rank
    end
  end
end
