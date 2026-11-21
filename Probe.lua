-- /dr probe: records what the game client itself reports for each rank of
-- your class (description text, mana cost, cast time, learn level, tooltip
-- lines, spellbook status) next to the addon's own model. It tests whether
-- the numbers can be read from the game instead of being shipped in Data.lua.
--
-- Each description is compared with three versions of the model:
--   full       your spell power, with Forever's penalty on old ranks
--   nopenalty  your spell power, without the penalty
--   base       no spell power at all
-- The report is saved in DownrankForeverDB.probe, which the game writes to
-- WTF\Account\<account>\SavedVariables\DownrankForever.lua on /reload or logout.
local _, ns = ...

local unpack = unpack or table.unpack
local running = false

local function Pack(...)
  return { n = select("#", ...), ... }
end

-- Calls fn safely; returns nothing if it is missing or errors.
local function Try(fn, ...)
  if type(fn) ~= "function" then return nil end
  local r = Pack(pcall(fn, ...))
  if r[1] then return unpack(r, 2, r.n) end
end

local function Pick(...)
  for i = 1, select("#", ...), 2 do
    local name, fn = select(i, ...)
    if type(fn) == "function" then return { name = name, fn = fn } end
  end
  return { name = "none" }
end

local function ResolveAPIs()
  local C = C_Spell or {}
  return {
    description = Pick("C_Spell.GetSpellDescription", C.GetSpellDescription, "GetSpellDescription", GetSpellDescription),
    cost = Pick("C_Spell.GetSpellPowerCost", C.GetSpellPowerCost, "GetSpellPowerCost", GetSpellPowerCost),
    learned = Pick("C_Spell.GetSpellLevelLearned", C.GetSpellLevelLearned, "GetSpellLevelLearned", GetSpellLevelLearned),
    subtext = Pick("C_Spell.GetSpellSubtext", C.GetSpellSubtext, "GetSpellSubtext", GetSpellSubtext),
    info = Pick("C_Spell.GetSpellInfo", C.GetSpellInfo, "GetSpellInfo", GetSpellInfo),
    tooltip = Pick("C_TooltipInfo.GetSpellByID", C_TooltipInfo and C_TooltipInfo.GetSpellByID),
  }
end

---------------------------------------------------------------------------
-- Reading one rank
---------------------------------------------------------------------------

-- How far a description can sit from the model for reasons other than spell
-- power, in points. The game rounds shown amounts down (Rejuvenation 33.6
-- shows as 33), and the site's min-max ranges are often a point or two narrow,
-- so direct effects are judged by the middle of their "X to Y" range.
local NOISE_RANGE = 1.5   -- middle of an "X to Y" range
local NOISE_SINGLE = 0.6  -- one rounded-down number
local NOISE_COEF = 0.003  -- coefficients in the data have 3 decimals

-- Measures the share of its spell power bonus a rank keeps, the way the site
-- measured it in the beta: (game amount - amount without spell power) divided
-- by the full bonus, over all its effects. noise is the margin of that share.
local function MeasureShare(numbers, rank, noPenalty, base)
  local used, measured, bonus, noise = {}, 0, 0, 0
  -- Direct effects first, so a heal over time cannot take one end of a range.
  for pass = 1, 2 do
    for i, part in ipairs(noPenalty.parts) do
      if (pass == 1) == (part.type == "direct") then
        local found = ns.FindGameValue(numbers, used, part, rank.channel)
        if not found then return { found = false } end
        local value, partNoise
        if found.kind == "range" then
          value, partNoise = found.value, NOISE_RANGE
        else
          -- The middle of what rounds down to the shown number.
          value, partNoise = (found.shown + 0.5) * found.ticks, NOISE_SINGLE * found.ticks
        end
        local partBonus = part.amount - base.parts[i].amount
        measured = measured + value - base.parts[i].amount
        bonus = bonus + partBonus
        noise = noise + partNoise + partBonus * NOISE_COEF
      end
    end
  end
  if bonus <= 0 then return { found = true, bonus = 0 } end
  return { found = true, bonus = bonus, share = measured / bonus, noise = noise / bonus }
end

local function ModelText(res)
  local out = {}
  for _, part in ipairs(res.parts) do
    if part.type == "direct" and part.high - part.low >= 1 then
      out[#out + 1] = ("%d-%d"):format(ns.Round(part.low), ns.Round(part.high))
    elseif part.type == "periodic" then
      out[#out + 1] = ("%d over %d ticks"):format(ns.Round(part.amount), part.ticks)
    else
      out[#out + 1] = tostring(ns.Round(part.amount))
    end
  end
  return table.concat(out, " + ")
end

local function ManaCost(api, id)
  local costs = Try(api.cost.fn, id)
  if type(costs) ~= "table" then return nil end
  for _, cost in ipairs(costs) do
    if cost.type == 0 or cost.name == "MANA" then return cost.cost end
  end
end

-- Cast time in milliseconds.
local function CastTime(api, id)
  if api.info.name == "C_Spell.GetSpellInfo" then
    local info = Try(api.info.fn, id)
    return type(info) == "table" and info.castTime or nil
  end
  local _, _, _, castTime = Try(api.info.fn, id)
  return castTime
end

local function TooltipText(api, id)
  local data = Try(api.tooltip.fn, id)
  if type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
  local surface = TooltipUtil and TooltipUtil.SurfaceArgs
  local out = {}
  for _, line in ipairs(data.lines) do
    if surface and line.leftText == nil then Try(surface, line) end
    if line.leftText and line.leftText ~= "" then out[#out + 1] = line.leftText end
    if line.rightText and line.rightText ~= "" then out[#out + 1] = "(" .. line.rightText .. ")" end
  end
  return table.concat(out, " | ")
end

local function KnownDirect(id)
  local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
  if C_SpellBook and bank ~= nil then
    return Try(C_SpellBook.IsSpellKnown, id, bank) and true or false,
      Try(C_SpellBook.IsSpellInSpellBook, id, bank, false) and true or false
  end
  return Try(IsSpellKnown, id) and true or false, nil
end

local function ProbeRank(api, rank, level)
  local spell = rank.spell
  local power = ns.GetPlayerPower(spell)
  local full = ns.EvaluateRank(rank, level, power)
  local noPenalty = ns.EvaluateRank(rank, level, power, 1)
  local base = ns.EvaluateRank(rank, level, 0)

  local desc = Try(api.description.fn, rank.id)
  local numbers = ns.ParseNumbers(desc)
  local rule = full.share
  local m = MeasureShare(numbers, rank, noPenalty, base)

  -- full: the measured share is the rule's; nopenalty: the whole bonus;
  -- base: none of it; unclear: too little spell power to tell them apart.
  local verdict
  if #numbers == 0 then
    verdict = "empty"
  elseif not m.found then
    verdict = "nomatch"
  elseif m.bonus <= 0 then
    verdict = "nopower"
  elseif m.noise >= 0.5 then
    verdict = "unclear"
  elseif math.abs(m.share - rule) <= m.noise then
    verdict = "full"
  elseif math.abs(m.share - 1) <= m.noise then
    verdict = "nopenalty"
  elseif math.abs(m.share) <= m.noise then
    verdict = "base"
  else
    verdict = "nomatch"
  end
  -- Only fading ranks whose penalty is larger than the noise can test the rule.
  local testable = m.share ~= nil and (1 - rule) > m.noise

  local known, inBook = KnownDirect(rank.id)
  return {
    spell = spell.key,
    rank = rank.rank,
    id = rank.id,
    verdict = verdict,
    penaltyShown = testable and verdict == "full" or nil,
    penaltyMissing = testable and verdict == "nopenalty" or nil,
    measuredShare = m.share and math.floor(m.share * 1000 + 0.5) / 1000 or nil,
    noise = m.noise and math.floor(m.noise * 1000 + 0.5) / 1000 or nil,
    share = rule,
    power = power,
    desc = desc,
    numbers = table.concat(numbers, " "),
    model = ModelText(full),
    modelNoPenalty = full.share < 1 and ModelText(noPenalty) or nil,
    modelBase = ModelText(base),
    mana = ManaCost(api, rank.id),
    manaData = rank.mana,
    castMs = CastTime(api, rank.id),
    castData = ns.Round(rank.cast * 1000),
    channel = rank.channel,
    learned = Try(api.learned.fn, rank.id),
    levelData = rank.level,
    subtext = Try(api.subtext.fn, rank.id),
    knownByAddon = ns.IsRankKnown(rank),
    knownDirect = known,
    inSpellbook = inBook,
    tooltip = TooltipText(api, rank.id),
  }
end

---------------------------------------------------------------------------
-- Spellbook
---------------------------------------------------------------------------

-- What the spellbook lists for the addon's spells, to see whether it shows
-- every rank or only the top one.
local function ScanSpellbook()
  local entries, total = {}, 0
  local function add(tab, name, sub, id)
    total = total + 1
    if id and ns.BySpellID[id] then
      entries[#entries + 1] = { tab = tab, name = name, sub = sub, id = id }
    end
  end

  local SB = C_SpellBook
  local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
  if SB and SB.GetNumSpellBookSkillLines and SB.GetSpellBookSkillLineInfo and SB.GetSpellBookItemInfo and bank ~= nil then
    for line = 1, SB.GetNumSpellBookSkillLines() or 0 do
      local info = SB.GetSpellBookSkillLineInfo(line)
      if info then
        for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
          local item = SB.GetSpellBookItemInfo(i, bank)
          if item then add(info.name, item.name, item.subName, item.spellID or item.actionID) end
        end
      end
    end
    return entries, total, "C_SpellBook"
  end

  if GetNumSpellTabs and GetSpellTabInfo and GetSpellBookItemName and GetSpellBookItemInfo then
    local book = BOOKTYPE_SPELL or "spell"
    for tab = 1, GetNumSpellTabs() do
      local tabName, _, offset, count = GetSpellTabInfo(tab)
      for i = offset + 1, offset + count do
        local name, sub = GetSpellBookItemName(i, book)
        local _, id = GetSpellBookItemInfo(i, book)
        add(tabName, name, sub, id)
      end
    end
    return entries, total, "GetSpellBookItemInfo"
  end
  return entries, total, "none"
end

---------------------------------------------------------------------------
-- Report
---------------------------------------------------------------------------

local VERDICTS = { "full", "nopenalty", "base", "unclear", "nopower", "nomatch", "empty" }

local function Summarize(entries)
  local s = { ranks = #entries, fading = 0, penaltyShown = 0, penaltyMissing = 0 }
  for _, key in ipairs(VERDICTS) do s[key] = 0 end
  for _, key in ipairs({ "mana", "cast", "learned" }) do
    s[key .. "Same"], s[key .. "Diff"], s[key .. "Missing"] = 0, 0, 0
  end
  local castRatios = {}
  local function compare(key, value, data)
    if type(value) ~= "number" then
      s[key .. "Missing"] = s[key .. "Missing"] + 1
    elseif math.abs(value - data) < 1 then
      s[key .. "Same"] = s[key .. "Same"] + 1
    else
      s[key .. "Diff"] = s[key .. "Diff"] + 1
      if key == "cast" and data > 0 then castRatios[#castRatios + 1] = value / data end
    end
  end
  for _, e in ipairs(entries) do
    s[e.verdict] = (s[e.verdict] or 0) + 1
    if e.share < 1 then s.fading = s.fading + 1 end
    if e.penaltyShown then s.penaltyShown = s.penaltyShown + 1 end
    if e.penaltyMissing then s.penaltyMissing = s.penaltyMissing + 1 end
    compare("mana", e.mana, e.manaData)
    if not e.channel then compare("cast", e.castMs, e.castData) end
    compare("learned", e.learned, e.levelData)
  end
  -- Every differing cast time shorter by the same factor means haste.
  if #castRatios > 0 then
    local low, high = math.huge, 0
    for _, r in ipairs(castRatios) do low, high = math.min(low, r), math.max(high, r) end
    if high - low < 0.01 then s.castScale = math.floor((low + high) / 2 * 1000 + 0.5) / 1000 end
  end
  return s
end

local function ShareText(e)
  if not e.measuredShare then return "share not measured" end
  return ("bonus kept: measured %s, margin %s, rule %s"):format(
    ns.Pct(e.measuredShare), ns.Pct(e.noise), ns.Pct(e.share))
end

local function PrintRank(e)
  local color = (e.verdict == "full" and "40ff40") or (e.verdict == "nomatch" and "ff4040") or "ffd100"
  local text = e.error and ("(probe error: " .. e.error .. ")")
    or (type(e.desc) == "string" and e.desc ~= "" and e.desc) or "(no description)"
  DEFAULT_CHAT_FRAME:AddMessage(("  Rank %d %s: %s"):format(e.rank, ns.Color(color, "[" .. e.verdict .. "]"), text))
  -- tostring: Lua 5.1's %s does not accept nil.
  DEFAULT_CHAT_FRAME:AddMessage(ns.Color("9d9d9d", ("    %s | model %s, base %s | mana %s (data %d) | cast %s ms (data %d) | learned %s (data %d)"):format(
    ShareText(e),
    tostring(e.model),
    tostring(e.modelBase),
    tostring(e.mana), e.manaData,
    tostring(e.castMs), e.castData,
    tostring(e.learned), e.levelData)))
end

local function PrintSummary(report)
  local s = report.summary
  ns.Print(("probe of %d %s ranks at level %d:"):format(s.ranks, ns.ClassLabel(report.class), report.level))
  local lines = {
    ("APIs: description %s, mana %s, cast %s, learn level %s, tooltip %s"):format(
      report.apis.description, report.apis.cost, report.apis.info, report.apis.learned, report.apis.tooltip),
    ("Descriptions: %d match the rule, %d keep the whole bonus, %d have no spell power, %d too close to tell, %d no match, %d empty"):format(
      s.full, s.nopenalty, s.base, s.unclear + s.nopower, s.nomatch, s.empty),
    ("Penalty on fading ranks: as the rule says on %d, missing on %d, %d need more spell power to tell"):format(
      s.penaltyShown, s.penaltyMissing, s.fading - s.penaltyShown - s.penaltyMissing),
    ("Mana: %d same as the data, %d differ, %d unread. Learn level: %d same, %d differ, %d unread"):format(
      s.manaSame, s.manaDiff, s.manaMissing, s.learnedSame, s.learnedDiff, s.learnedMissing),
    s.castScale
      and ("Cast: %d same, %d all %s shorter (your haste), %d unread"):format(
        s.castSame, s.castDiff, ns.Pct(1 - s.castScale), s.castMissing)
      or ("Cast: %d same, %d differ, %d unread"):format(s.castSame, s.castDiff, s.castMissing),
    ("Spellbook (%s): %d entries, %d of them ranks the addon knows"):format(
      report.spellbookApi, report.spellbookTotal, #report.spellbook),
  }
  for _, line in ipairs(lines) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end

  -- The measurements that test the rule: fading ranks with enough spell power.
  local shown = 0
  for _, e in ipairs(report.ranks) do
    if e.share < 1 and e.measuredShare and e.verdict ~= "unclear" and shown < 12 then
      shown = shown + 1
      local rank = ns.BySpellID[e.id]
      DEFAULT_CHAT_FRAME:AddMessage(ns.Color("9d9d9d", ("    %s %d: %s"):format(
        rank and ns.GetSpellName(rank.spell) or e.spell, e.rank, ShareText(e))))
    end
  end
end

local function BuildReport(ranks, level, api)
  local entries = {}
  for _, rank in ipairs(ranks) do
    local ok, entry = pcall(ProbeRank, api, rank, level)
    if not ok then
      entry = { spell = rank.spell.key, rank = rank.rank, id = rank.id, verdict = "nomatch",
        share = 1, manaData = rank.mana, castData = ns.Round(rank.cast * 1000), levelData = rank.level,
        model = "error", modelBase = "error", error = tostring(entry) }
    end
    entries[#entries + 1] = entry
  end

  local spellbook, total, bookApi = ScanSpellbook()
  local build, buildNumber = Try(GetBuildInfo)
  local damage = {}
  for school, index in pairs(ns.SCHOOL_INDEX) do
    damage[school] = Try(GetSpellBonusDamage, index)
  end

  local apis = {}
  for key, entry in pairs(api) do apis[key] = entry.name end

  local report = {
    time = Try(date, "%Y-%m-%d %H:%M"),
    build = build and (build .. "." .. tostring(buildNumber)) or nil,
    dataBuild = ns.DATA_BUILD,
    locale = Try(GetLocale),
    class = ns.playerClass,
    level = level,
    healing = Try(GetSpellBonusHealing),
    damage = damage,
    apis = apis,
    ranks = entries,
    spellbook = spellbook,
    spellbookTotal = total,
    spellbookApi = bookApi,
  }
  report.summary = Summarize(entries)
  return report
end

---------------------------------------------------------------------------
-- Entry point
---------------------------------------------------------------------------

-- Probes every rank of your class, or of one spell when a name is given.
function ns.RunProbe(spellName)
  if running then
    ns.Print("a probe is already running.")
    return
  end
  local list = ns.Spells[ns.playerClass or ""]
  local spells = list
  if spellName then
    local spell = ns.FindSpellByName(spellName)
    if not spell then
      ns.Print("unknown spell " .. ns.Quote(spellName) .. ".")
      return
    end
    spells = { spell }
  elseif not list then
    ns.Print("no rank data for your class, nothing to probe.")
    return
  end

  local ranks = {}
  for _, spell in ipairs(spells) do
    for _, rank in ipairs(spell.ranks) do ranks[#ranks + 1] = rank end
  end

  running = true
  local api = ResolveAPIs()
  local level = UnitLevel("player")
  local done = false

  local function Finish()
    if done then return end
    done = true
    running = false
    local report = BuildReport(ranks, level, api)
    -- A single-spell probe must not replace the whole-class report.
    if spellName then
      ns.db.probeSpells = ns.db.probeSpells or {}
      ns.db.probeSpells[spells[1].key] = report
      ns.Print(("probe of %s at level %d:"):format(ns.GetSpellName(spells[1]), level))
      for _, entry in ipairs(report.ranks) do PrintRank(entry) end
    else
      ns.db.probe = report
      PrintSummary(report)
    end
    local power = 0
    for _, entry in ipairs(report.ranks) do
      if (entry.power or 0) > power then power = entry.power end
    end
    if power < 50 then
      ns.Print(("your spell power for these spells is %d, so the versions differ by only a point or two. Wear spell power gear for a clearer test."):format(ns.Round(power)))
    end
    ns.Print("type /reload to save the full report to SavedVariables\\DownrankForever.lua.")
  end

  -- Descriptions and costs are only filled in once the client has the spell data.
  -- Loaded can run inside the pcall below when the data is cached. The report
  -- is then built after the loop, or a frame later, never inside that pcall,
  -- so an error in it shows.
  local pending = #ranks
  local function Loaded()
    pending = pending - 1
    if pending == 0 then C_Timer.After(0, Finish) end
  end
  ns.Print(("probing %d ranks..."):format(#ranks))
  if type(Spell) == "table" and Spell.CreateFromSpellID then
    for _, rank in ipairs(ranks) do
      local ok, spell = pcall(Spell.CreateFromSpellID, Spell, rank.id)
      local queued = ok and type(spell) == "table" and not Try(spell.IsSpellEmpty, spell)
        and pcall(spell.ContinueOnSpellLoad, spell, Loaded)
      if not queued then Loaded() end
    end
  else
    pending = 0
  end
  if pending == 0 then
    Finish()
  else
    C_Timer.After(10, Finish) -- report whatever has loaded by then
  end
end
