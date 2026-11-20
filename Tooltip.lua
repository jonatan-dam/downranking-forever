-- Adds rank advice to spell tooltips (spellbook, action bars, chat links).
local _, ns = ...

local Color = ns.Color
local GREY, ORANGE = "9d9d9d", "ff9933"

-- Health values are exact for yourself and your group.
local function TargetMissingHealth()
  local unit = "target"
  if not UnitExists(unit) or UnitIsDeadOrGhost(unit) or not UnitIsFriend("player", unit) then return end
  if not (UnitIsUnit(unit, "player") or UnitInParty(unit) or UnitInRaid(unit)) then return end
  local missing = UnitHealthMax(unit) - UnitHealth(unit)
  if missing > 0 then return missing end
end

-- How a rank's covering amount is meant: a pure heal over time covers it over
-- time; a heal with a heal over time on top covers it with its direct heal.
local function CoverWhen(res)
  if res.instantLow == nil then return " over time" end
  if res.low - res.instantLow >= 1 then return " at once" end
  return ""
end

local function AddAdvice(tooltip, rank)
  local spell = rank.spell
  local analysis = ns.AnalyzeForPlayer(spell)
  local res = analysis.results[rank.index]
  local best, top, fastest = analysis.best, analysis.top, analysis.fastest
  local label = ns.RankLabel(rank)

  tooltip:AddLine(" ")
  tooltip:AddDoubleLine(
    Color("ffd100", "Downrank Forever"),
    Color(GREY, ("level %d, %d %s"):format(analysis.level, ns.Round(analysis.power), ns.PowerLabel(spell))))

  -- What this rank does at your level and gear.
  local speed = ns.SpeedLabel(spell)
  tooltip:AddLine(("%s: %d %s, %.2f per mana, %d %s"):format(
    label, ns.Round(res.total), ns.AmountNoun(spell), res.perMana, ns.Round(res.perSecond), speed), 1, 1, 1)

  -- Forever's level penalty.
  if res.share <= 0 then
    tooltip:AddLine("Gets none of your spell power: you are 37+ levels past it", 1, 0.25, 0.25)
  elseif res.share < 1 then
    tooltip:AddLine(Color(ORANGE, ("Keeps %s of its spell power bonus, none from level %d"):format(
      ns.Pct(res.share), ns.FadeEndLevel(rank.level))))
  else
    tooltip:AddLine(Color(GREY, ("Full spell power bonus until level %d"):format(ns.FadeStartLevel(rank.level) - 1)))
  end

  if not res.available then
    tooltip:AddLine(Color(ns.VERDICT_COLOR.unavailable, rank.level > analysis.level
      and ("Not learnable until level %d"):format(rank.level)
      or "Not in your spellbook"))
  end

  -- How it compares with the other ranks you have: the best for mana (gold)
  -- and the best per second of casting (blue, DPS or HPS).
  if best then
    local C = ns.VERDICT_COLOR
    if res == best then
      local gain = ns.PerManaGain(best, top)
      local text = "Best for mana"
      if res ~= top and gain >= 0.005 then
        text = text .. (" (+%s vs %s)"):format(ns.Pct(gain), ns.RankLabel(top.rank))
      end
      tooltip:AddLine(Color(C.best, text))
    else
      local prefix = ""
      if res.verdict == "keep" or res.verdict == "drop" then
        prefix = Color(C[res.verdict], ns.VERDICT_TEXT[res.verdict] .. ". ")
      end
      local gain = ns.PerManaGain(best, res)
      local compare = gain >= 0 and (ns.Pct(gain) .. " more") or (ns.Pct(-gain) .. " less")
      tooltip:AddLine(prefix .. Color(C.best, ("Best for mana: %s (%s per mana than this rank)"):format(
        ns.RankLabel(best.rank), compare)))
    end
    if res == fastest then
      tooltip:AddLine(Color(C.fastest, ("Best %s (%d per sec)"):format(speed, ns.Round(res.perSecond))))
    elseif fastest then
      tooltip:AddLine(Color(C.fastest, ("Best %s: %s (%d per sec)"):format(
        speed, ns.RankLabel(fastest.rank), ns.Round(fastest.perSecond))))
    end
  end

  -- Heal what is missing, no more.
  if ns.db.missing and spell.kind == "heal" and best then
    local ok, missing = pcall(TargetMissingHealth)
    if ok and missing then
      local pick = ns.CheapestCovering(analysis, missing)
      if pick then
        tooltip:AddLine(("Target missing %d: %s covers it%s for %d mana"):format(
          ns.Round(missing), ns.RankLabel(pick.rank), CoverWhen(pick), ns.Round(pick.mana)), 0.4, 0.8, 1)
      else
        tooltip:AddLine(("Target missing %d: no rank covers it, %s heals at least %d%s"):format(
          ns.Round(missing), ns.RankLabel(top.rank), ns.Round(ns.CoverAmount(top)), CoverWhen(top)), 0.4, 0.8, 1)
      end
    end
  end

  -- Advice that leans on an estimate says so, even when this rank was read.
  if analysis.live and res.source ~= "game" then
    tooltip:AddLine(Color(GREY, "Amount estimated from the addon's data: the game's text was not available"))
  elseif ns.HasEstimates(analysis) then
    tooltip:AddLine(Color(GREY, "Some of your ranks are estimated from the addon's data: the game's text was not available"))
  elseif analysis.level > ns.MEASURED_TO and not analysis.live then
    tooltip:AddLine(Color(GREY, ("Penalty above level %d is extrapolated from beta measurements"):format(ns.MEASURED_TO)))
  end
  if spell.unverified then
    tooltip:AddLine(Color(GREY, "This spell's numbers are not confirmed yet"))
  end
end

local processed = setmetatable({}, { __mode = "k" })
local reportedError = false

local function Handle(tooltip, spellID)
  if not spellID or not ns.db or not ns.db.tooltip then return end
  if processed[tooltip] == spellID then return end
  local rank = ns.BySpellID[spellID]
  if not rank then return end
  processed[tooltip] = spellID

  local ok, err = pcall(AddAdvice, tooltip, rank)
  if not ok and not reportedError then
    reportedError = true
    ns.Print("tooltip error, please report it: " .. tostring(err))
  end
  tooltip:Show()
end

local function OnCleared(tooltip)
  processed[tooltip] = nil
end

local tooltips = { GameTooltip, ItemRefTooltip }

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
    and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Spell then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Spell, function(tooltip, data)
    if tooltip == GameTooltip or tooltip == ItemRefTooltip then
      Handle(tooltip, data and data.id)
    end
  end)
else
  for _, tooltip in ipairs(tooltips) do
    tooltip:HookScript("OnTooltipSetSpell", function(self)
      local _, spellID = self:GetSpell()
      Handle(self, spellID)
    end)
  end
end

for _, tooltip in ipairs(tooltips) do
  tooltip:HookScript("OnTooltipCleared", OnCleared)
end
