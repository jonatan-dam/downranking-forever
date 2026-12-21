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
function ns.EvaluateLive(rank, level, power)
  local model = ns.EvaluateRank(rank, level, power)
  local mana = ns.GameManaCost(rank.id)
  local gameMana = mana ~= nil and mana > 0
  if not gameMana then mana = rank.mana end
  local cast = rank.cast
  local castMs = ns.GameCastTime(rank.id)
  if castMs and castMs > 0 and not rank.channel then cast = castMs / 1000 end
  local busy = rank.channel and rank.cast or math.max(cast, ns.GCD)

  local text = ns.GameDescription(rank.id)
  local found = text and ns.ReadDescription(text, rank, model)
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

-- The game's numbers describe you as you are now: your class, your level and
-- your gear. Any what-if (another level, typed spell power) uses the data.
function ns.UsesGameNumbers(spell, level, powerOverridden)
  return ns.db ~= nil and ns.db.gameNumbers ~= false and not powerOverridden
    and spell.class == ns.playerClass and level == UnitLevel("player")
end

function ns.Evaluator(spell, level, powerOverridden)
  if ns.UsesGameNumbers(spell, level, powerOverridden) then return ns.EvaluateLive end
  return ns.EvaluateRank
end
