-- Reads each rank's numbers from the game itself: its amount from the spell's
-- description, its mana cost and its cast time. The game's numbers include
-- your spell power, Forever's penalty on old ranks, your talents and haste,
-- and they follow every patch and hotfix.
--
-- The bundled data is still used to find the right numbers in the text (the
-- ones closest to its own estimate, so it works in any language) and for what
-- the text does not say: tick counts, chain jumps and how much bonus a rank
-- keeps. When a description cannot be read, the data's estimate is used.
local _, ns = ...

---------------------------------------------------------------------------
-- Reading descriptions
---------------------------------------------------------------------------

-- All numbers in a text, in order ("1,234" and "1.5" included). Percentages
-- ("slowing by 50%") are never an amount and are left out.
function ns.ParseNumbers(text)
  local list = {}
  if type(text) ~= "string" then return list end
  text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  text = text:gsub("(%d)[,%.](%d%d%d)%f[%D]", "%1%2")
  for n, after in text:gmatch("(%d+%.?%d*)(%s*%%?)") do
    if after:sub(-1) ~= "%" then list[#list + 1] = tonumber(n) end
  end
  return list
end

-- The description's value for one effect of the model (an EvaluateRank part):
-- the "X to Y" pair whose middle, or the single number, is closest to it.
-- Heals over time show their total. Channels show either one tick ("87 every
-- 2 sec") or the total ("150 Shadow damage over 3 sec"), so both are tried.
-- Returns nil when nothing is within 30%, e.g. only a duration is left.
-- used marks numbers already taken by another effect.
--
-- A heal or damage over time (not channelled) with a known `duration` may be
-- far above the data: talents raise both its amount and its duration (a
-- druid's Rejuvenation: 15 sec instead of 12 and 1.7 times the total). So when
-- nothing is within 30%, a number up to three times the data's counts too,
-- unless it looks like the duration. Its value then also carries `duration`,
-- the game's, when the text shows one number that can be it.
local function DurationLike(n, duration)
  return n >= duration * 0.5 and n <= duration * 2.5
end

-- The game's duration: the one number left from the data's length up to twice
-- it (talents only lengthen), so "within 30 yards" or "up to 5 targets" is
-- not taken for it.
local function ShownDuration(numbers, used, duration)
  local found
  for i, n in ipairs(numbers) do
    if not used[i] and n >= duration and n <= duration * 2 then
      if found then return nil end -- two candidates: cannot tell
      found = n
    end
  end
  return found
end

local function OverTime(numbers, used, part, duration)
  local target = part.amount
  if target <= 0 then return nil end
  local best, bestDiff, bestIndex
  for i, n in ipairs(numbers) do
    local ratio = n / target
    if not used[i] and ratio >= 0.7 and ratio <= 3 and not DurationLike(n, duration) then
      local diff = math.abs(math.log(ratio))
      if not bestDiff or diff < bestDiff then best, bestDiff, bestIndex = n, diff, i end
    end
  end
  if not best then return nil end
  used[bestIndex] = true
  return { kind = "single", shown = best, ticks = 1, value = best, low = best, high = best,
    duration = ShownDuration(numbers, used, duration) }
end

function ns.FindGameValue(numbers, used, part, channel, duration)
  local best, bestDiff, bestIndex
  if part.type == "direct" and part.high - part.low >= 1 then
    -- A range is about as wide as the model's; this skips pairs of unrelated
    -- numbers such as "within 10 yards ... for 52 to 60".
    local maxWidth = (part.high - part.low) * 2 + 3
    for i = 1, #numbers - 1 do
      local a, b = numbers[i], numbers[i + 1]
      if not used[i] and not used[i + 1] and b > a and b - a <= maxWidth then
        local diff = math.abs((a + b) / 2 - part.amount)
        if not bestDiff or diff < bestDiff then bestDiff, bestIndex = diff, i end
      end
    end
    if not bestIndex or bestDiff > math.max(3, part.amount * 0.3) then return nil end
    used[bestIndex], used[bestIndex + 1] = true, true
    local low, high = numbers[bestIndex], numbers[bestIndex + 1]
    return { kind = "range", value = (low + high) / 2, low = low, high = high }
  end

  -- Each reading is how many ticks one shown number stands for. A channel's
  -- total is tried first: one tick's smaller target is easily matched by a
  -- duration ("over 15 sec"), while nothing else in a text is near the total.
  local ticks = (part.type == "periodic" and channel) and (part.ticks or 1) or 1
  local readings = ticks > 1 and { 1, ticks } or { 1 }
  for _, perNumber in ipairs(readings) do
    local target = part.amount / perNumber
    for i, n in ipairs(numbers) do
      if not used[i] then
        local diff = math.abs(n - target)
        if not bestDiff or diff < bestDiff then best, bestDiff, bestIndex = n, diff, i end
      end
    end
    if best and bestDiff <= math.max(3, target * 0.3) then
      used[bestIndex] = true
      local value = best * perNumber
      local found = { kind = "single", shown = best, ticks = perNumber, value = value, low = value, high = value }
      if part.type == "periodic" and not channel and duration then
        found.duration = ShownDuration(numbers, used, duration)
      end
      return found
    end
    best, bestDiff, bestIndex = nil, nil, nil
  end
  if part.type == "periodic" and not channel and duration then return OverTime(numbers, used, part, duration) end
  return nil
end

-- Finds every effect of a rank in a description. Direct effects go first so a
-- heal over time cannot take one end of a range. Nil if any effect is missing.
function ns.ReadDescription(text, rank, model)
  local numbers = ns.ParseNumbers(text)
  if #numbers == 0 then return nil end
  local used, found = {}, {}
  for pass = 1, 2 do
    for i, part in ipairs(model.parts) do
      if (pass == 1) == (part.type == "direct") then
        found[i] = ns.FindGameValue(numbers, used, part, rank.channel, rank.duration)
        if not found[i] then return nil end
      end
    end
  end
  return found
end

---------------------------------------------------------------------------
-- Talents
---------------------------------------------------------------------------

-- Talents multiply every rank of a spell alike (+10% healing, a longer heal
-- over time), and so does anything else the data leaves out. So each effect
-- of a spell has one factor between the data and the game, which shows in
-- the texts of its ranks: the ratio of shown number to estimate that most
-- ranks share. Numbers that are not the amount do not line up that way: a
-- duration, a range in yards or a tick interval stays the same while the
-- amounts grow from rank to rank.
local MIN_FACTOR, MAX_FACTOR = 0.5, 4
local CLOSE = 1.06 -- ratios within 6% agree (rounding, and small ranks)
local NO_TALENT = 0.02 -- factors this near 1 are rounding: the data is right

-- The values one effect could have in a text: { value, first, last } with the
-- indexes of the numbers it takes. A direct heal with a spread is an "X to Y"
-- pair about as wide as the estimate times its ratio.
local function Readings(numbers, used, part, channel)
  local list = {}
  if part.type == "direct" and part.high - part.low >= 1 then
    for i = 1, #numbers - 1 do
      local a, b = numbers[i], numbers[i + 1]
      if not used[i] and not used[i + 1] and b > a then
        local value = (a + b) / 2
        if b - a <= (part.high - part.low) * 2 * value / part.amount + 3 then
          list[#list + 1] = { value = value, first = i, last = i + 1 }
        end
      end
    end
    return list
  end
  local ticks = (part.type == "periodic" and channel) and (part.ticks or 1) or 1
  for i, n in ipairs(numbers) do
    if not used[i] then
      list[#list + 1] = { value = n, first = i, last = i }
      if ticks > 1 then list[#list + 1] = { value = n * ticks, first = i, last = i } end
    end
  end
  return list
end

local function Distance(ratio, factor) return math.abs(math.log(ratio / factor)) end

-- The factor of each effect, from the texts of a spell's ranks: `entries` is
-- a list of { numbers = ns.ParseNumbers(text), model = ns.EvaluateRank(...),
-- rank = }. Returns { [effect index] = factor }, or nil when fewer than two
-- ranks are described or no factor is more than 2% from 1. An effect without a factor most ranks share is left
-- out (the data's). Direct effects go first, and the numbers they take are
-- not read again. Where readings tie, the factor nearest 1 wins.
function ns.FindTalentFactors(entries)
  if #entries < 2 then return nil end
  local parts = entries[1].model.parts
  local used = {}
  for k = 1, #entries do used[k] = {} end
  local factors, any = {}, false
  for pass = 1, 2 do
    for i, first in ipairs(parts) do
      if (pass == 1) == (first.type == "direct") then
        local readings = {}
        for k, entry in ipairs(entries) do
          local part = entry.model.parts[i]
          readings[k] = {}
          if part and part.amount > 0 then
            for _, reading in ipairs(Readings(entry.numbers, used[k], part, entry.rank.channel)) do
              reading.ratio = reading.value / part.amount
              if reading.ratio >= MIN_FACTOR and reading.ratio <= MAX_FACTOR then
                readings[k][#readings[k] + 1] = reading
              end
            end
          end
        end
        -- The ratio most ranks share.
        local best, bestCount
        for k = 1, #entries do
          for _, reading in ipairs(readings[k]) do
            local count = 0
            for m = 1, #entries do
              for _, other in ipairs(readings[m]) do
                if Distance(other.ratio, reading.ratio) <= math.log(CLOSE) then
                  count = count + 1
                  break
                end
              end
            end
            if not bestCount or count > bestCount
                or (count == bestCount and math.abs(math.log(reading.ratio)) < math.abs(math.log(best))) then
              best, bestCount = reading.ratio, count
            end
          end
        end
        if best and bestCount >= 2 and bestCount * 2 >= #entries then
          -- Each rank's reading nearest that ratio; their median is the factor.
          local ratios = {}
          for k = 1, #entries do
            local pick
            for _, reading in ipairs(readings[k]) do
              if Distance(reading.ratio, best) <= math.log(CLOSE)
                  and (not pick or Distance(reading.ratio, best) < Distance(pick.ratio, best)) then
                pick = reading
              end
            end
            if pick then
              ratios[#ratios + 1] = pick.ratio
              for n = pick.first, pick.last do used[k][n] = true end
            end
          end
          table.sort(ratios)
          local n = #ratios
          factors[i] = (ratios[math.floor((n + 1) / 2)] + ratios[math.floor(n / 2) + 1]) / 2
          if math.abs(factors[i] - 1) > NO_TALENT then any = true end
        end
      end
    end
  end
  return any and factors or nil
end

---------------------------------------------------------------------------
-- Game API
---------------------------------------------------------------------------

local requested = {}

-- Asks the client for a spell's data; SPELL_DATA_LOAD_RESULT follows.
local function RequestLoad(id)
  if requested[id] then return end
  requested[id] = true
  if C_Spell and C_Spell.RequestLoadSpellData then
    pcall(C_Spell.RequestLoadSpellData, id)
  end
end

-- The game's last readable answers, by spell ID. Forever can hide them in
-- combat; then the ones from before the fight are used. They hold your
-- talents, which the data leaves out, and the spell power of that moment,
-- which is also the one used in combat (see ns.GetPlayerPower).
local shown = { text = {}, cost = {}, cast = {} }

-- A readable answer is kept; a hidden one gives the last kept.
local function Keep(store, id, value, hidden)
  if hidden then return store[id] end
  if value ~= nil then store[id] = value end
  return value
end

function ns.GameDescription(id)
  local fn = (C_Spell and C_Spell.GetSpellDescription) or GetSpellDescription
  if not fn then return nil end
  local ok, text = pcall(fn, id)
  if ok and not ns.Readable(text) then return shown.text[id] end
  if ok and type(text) == "string" and text ~= "" then return Keep(shown.text, id, text) end
  RequestLoad(id)
end

-- A number the game shows: the number, or nil and true when it is hidden.
local function ShownNumber(value)
  if not ns.Readable(value) then return nil, true end
  if type(value) == "number" then return value end
end

-- Mana cost, after talents.
function ns.GameManaCost(id)
  local fn = (C_Spell and C_Spell.GetSpellPowerCost) or GetSpellPowerCost
  if not fn then return nil end
  local ok, costs = pcall(fn, id)
  if not ok then return nil end
  if not ns.Readable(costs) then return shown.cost[id] end
  if type(costs) ~= "table" then return nil end
  for _, cost in ipairs(costs) do
    if type(cost) == "table" then
      if not (ns.Readable(cost.type) and ns.Readable(cost.name)) then return shown.cost[id] end
      if cost.type == 0 or cost.name == "MANA" then return Keep(shown.cost, id, ShownNumber(cost.cost)) end
    end
  end
end

-- Cast time in milliseconds, after haste. 0 for instants and channels.
function ns.GameCastTime(id)
  if C_Spell and C_Spell.GetSpellInfo then
    local ok, info = pcall(C_Spell.GetSpellInfo, id)
    if not ok then return nil end
    if not ns.Readable(info) then return shown.cast[id] end
    if type(info) ~= "table" then return nil end
    return Keep(shown.cast, id, ShownNumber(info.castTime))
  end
  if GetSpellInfo then
    local ok, _, _, _, castTime = pcall(GetSpellInfo, id)
    if not ok then return nil end
    return Keep(shown.cast, id, ShownNumber(castTime))
  end
end

-- Why you cannot cast a spell right now: "mana", or "cooldown" and the time
-- it ends. Nil when you can, or when the game does not say: what it hides is
-- never taken for a no. Last, true when it hid an answer.
function ns.CastBlock(id)
  local hidden = false
  local function ask(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, first, second = pcall(fn, ...)
    if not ok then return nil end
    if not (ns.Readable(first) and ns.Readable(second)) then
      hidden = true
      return nil
    end
    return first, second
  end

  local _, noMana = ask(C_Spell and C_Spell.IsSpellUsable or IsUsableSpell, id)
  if noMana == nil then
    local mana = ask(UnitPower, "player", 0)
    local cost = ns.GameManaCost(id)
    noMana = type(mana) == "number" and cost ~= nil and cost > mana
  end
  if noMana and noMana ~= 0 then return "mana", nil, hidden end

  local info = ask(C_Spell and C_Spell.GetSpellCooldown, id)
  if type(info) == "table" then
    local start, duration = info.startTime, info.duration
    if not (ns.Readable(start) and ns.Readable(duration)) then
      hidden = true
    elseif type(start) == "number" and type(duration) == "number" and start > 0 and duration > ns.GCD then
      return "cooldown", start + duration, hidden -- anything shorter is the global cooldown
    end
  end
  return nil, nil, hidden
end

---------------------------------------------------------------------------
-- Evaluating a rank with the game's numbers
---------------------------------------------------------------------------

-- Same result as ns.EvaluateRank, with the game's mana cost and cast time
-- when it gives them (gameMana = true for the cost), and the game's amount
-- when it can read the description (source = "game"). When it cannot, the
-- amount is the data's (source = "data"); ns.AnalyzeSpell then scales it to
-- match the ranks the game did describe.
-- `shared`, from ns.AnalyzeSpell, keeps the spell's talent factors for its
-- other ranks, so the texts are gathered once per analysis.
function ns.EvaluateLive(rank, level, power, shared)
  local model = ns.EvaluateRank(rank, level, power)
  local mana = ns.GameManaCost(rank.id)
  local gameMana = mana ~= nil and mana > 0
  if not gameMana then mana = rank.mana end
  local cast = rank.cast
  local castMs = ns.GameCastTime(rank.id)
  if castMs and castMs > 0 and not rank.channel then cast = castMs / 1000 end
  local busy = rank.channel and rank.cast or math.max(cast, ns.GCD)

  -- The text is read around the estimate with your talents, if they show;
  -- failing that, around the data's.
  local text = ns.GameDescription(rank.id)
  local factors
  if text and shared and shared.factorsDone then
    factors = shared.factors
  elseif text then
    factors = ns.SpellFactors(rank.spell, level, power)
    if shared then shared.factors, shared.factorsDone = factors, true end
  end
  local found = factors and ns.ReadDescription(text, rank, ns.EvaluateRank(rank, level, power, nil, factors))
  found = found or (text and ns.ReadDescription(text, rank, model))
  if not found then
    model.gameMana = gameMana
    model.mana, model.cast, model.busy = mana, cast, busy
    model.perMana = mana > 0 and model.total / mana or 0
    model.perSecond = busy > 0 and model.total / busy or model.total
    return model
  end

  local base = ns.EvaluateRank(rank, level, 0)
  local first, total, fromRank, low, high = 0, 0, 0, 0, 0
  local instantLow
  local duration = rank.duration -- the game's, if the text shows it (talents lengthen some)
  for i, part in ipairs(rank.parts) do
    local targets = ns.ChainFactor(part)
    local value = found[i]
    if part.type ~= "periodic" then instantLow = (instantLow or 0) + value.low end
    if value.duration then duration = value.duration end
    first = first + value.value
    low = low + value.low
    high = high + value.high
    total = total + value.value * targets
    fromRank = fromRank + base.parts[i].amount * targets
  end

  return {
    rank = rank,
    source = "game",
    modelTotal = model.total,
    share = model.share,
    fromRank = fromRank,
    fromGear = math.max(0, total - fromRank),
    total = total,
    first = first,
    low = low,
    high = high,
    instantLow = instantLow,
    gameMana = gameMana,
    mana = mana,
    cast = cast,
    busy = busy,
    duration = duration,
    parts = model.parts,
    perMana = mana > 0 and total / mana or 0,
    perSecond = busy > 0 and total / busy or total,
  }
end

-- Your talent factors by spell, from the texts the game gave its ranks
-- (ns.FindTalentFactors). Worked out again only when a text, your level or
-- your spell power changed. The last ones found are kept for planning
-- (ns.Evaluator): talents stay the same at another level or spell power.
local factorMemo = {}
local lastFactors = {}

-- For the tests: forgets the factors kept for planning.
function ns.ForgetTalentsForTest()
  lastFactors, factorMemo = {}, {}
end

function ns.SpellFactors(spell, level, power)
  local entries, texts = {}, { level, power }
  for _, rank in ipairs(spell.ranks) do
    local text = ns.GameDescription(rank.id)
    if type(text) == "string" and text ~= "" then
      texts[#texts + 1] = text
      entries[#entries + 1] = { text = text, rank = rank }
    end
  end
  local key = table.concat(texts, "\n")
  local memo = factorMemo[spell]
  local factors
  if memo and memo.key == key then
    factors = memo.factors
  else
    for _, entry in ipairs(entries) do
      entry.numbers = ns.ParseNumbers(entry.text)
      entry.model = ns.EvaluateRank(entry.rank, level, power)
    end
    factors = ns.FindTalentFactors(entries)
    factorMemo[spell] = { key = key, factors = factors }
  end
  -- In combat the texts may be the last ones from before the fight while
  -- spell power is not: planning keeps the factors found out of combat.
  local fighting = InCombatLockdown and InCombatLockdown()
  if #entries >= 2 and not fighting then lastFactors[spell] = factors end
  return factors
end

-- The game's numbers describe you as you are now: your class, your level and
-- your gear. Any what-if (another level, typed spell power) uses the data,
-- with your talents as your texts show them.
function ns.UsesGameNumbers(spell, level, powerOverridden)
  return ns.db ~= nil and ns.db.gameNumbers ~= false and not powerOverridden
    and spell.class == ns.playerClass and level == UnitLevel("player")
end

function ns.Evaluator(spell, level, powerOverridden)
  if ns.UsesGameNumbers(spell, level, powerOverridden) then return ns.EvaluateLive end
  local factors = ns.db ~= nil and ns.db.gameNumbers ~= false and spell.class == ns.playerClass and lastFactors[spell]
  if factors then
    return function(rank, atLevel, power) return ns.EvaluateRank(rank, atLevel, power, nil, factors) end
  end
  return ns.EvaluateRank
end
