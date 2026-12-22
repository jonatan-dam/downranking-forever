-- Lights up the action button to press. For each heal on your action bars
-- (the default ones, or those of a LibActionButton bar addon such as
-- Bartender4), it lights the cheapest of the ranks you placed there that
-- covers what the unit you would heal is missing: with its direct heal, or
-- for a pure heal over time (Renew, Rejuvenation) with its whole total, as
-- ns.CoverAmount counts it. When no rank on your bars covers it, it lights
-- the biggest one. A rank waits until enough of it would land (/dr minimum),
-- so a scratch lights nothing. This only shows
-- information: you still press the button, which is all an addon may do.
-- On with /dr helper glow or both.
--
-- Three ways to light it:
--   direct  where the game lets addons read health, the addon picks the rank
--   curves  Forever hides current health from addons, even out of combat.
--           There the addon works out, for each rank on your bars, the range
--           of health percent in which that rank is the one to cast (it can:
--           your maximum health stays readable). It gives the game a step
--           curve per button, 1 in that range and 0 outside, and the game
--           turns the hidden health into each button's brightness. The addon
--           never learns the health or which button shines. Forever addons
--           such as HealerTrafficLight and ThreatPlates work the same way.
--   gates   A party member's maximum health is hidden too, so percent bands
--           cannot be worked out. Each button then gets a gate, which the
--           game opens and closes from the hidden missing health (Gates.lua).
--
-- A heal that lands on several people (Wild Growth, Prayer of Healing, Chain
-- Heal) is not judged by one person's missing health. It glows when enough
-- of your party are each hurt enough for it: your own group in a
-- raid. /dr group sets how many. Gates do this too where health is hidden.
--
-- Someone under attack loses more health while you cast. With /dr forecast on,
-- the damage to come (Forecast.lua) counts as missing too. Hits are hidden in
-- combat like health, so there a third kind of gate adds them up, in place of
-- the curves and bands, for as long as there were recent hits.
local _, ns = ...

-- A /reload after an update does not load new files. Without the gates the
-- glow stays off, and the addon says to restart the game (ns.HelpersLoaded).
local Gates = ns.Gates
if not Gates or not ns.Forecast then return end

local Glow = {}
ns.Glow = Glow

-- The default Blizzard action bars, 12 buttons each.
local BAR_PREFIXES = {
  "ActionButton", "MultiBarBottomLeftButton", "MultiBarBottomRightButton",
  "MultiBarRightButton", "MultiBarLeftButton", "MultiBar5Button", "MultiBar6Button",
  "MultiBar7Button", "BonusActionButton",
}

local CACHE_SECONDS = 5 -- spell power buffs come and go; analyses refresh at least this often

local buttons = {}  -- action buttons found
local sources = { default = 0, library = 0 } -- how many are the game's, and from bar addons
local rescanPending = false
local overlays = {} -- [button] = overlay frame
local lit = {}      -- [button] = true while its overlay shows (directly lit, or brightness set by a curve)
local cache, cacheTime = {}, nil
local curves = {}   -- [key] = curve, kept while the session lasts (see CurveFor)
local opened = {}   -- [button] = true while its gate is set to a band
local pending = false
local lastCounts = { heals = 0, lit = 0, curved = 0, gated = 0 }
local lastReason = nil  -- why nothing is missing, from ns.HealTarget ("hidden", "full", ...)
local reportedError = false
local hotsOnBars = false -- a pure heal over time rank was on your bars at the last update
local healUnit = nil     -- the unit the last update lit the glow for ("player", "target" or "mouseover")
-- What the last update decided, and what the game refused since login, for
-- /dr helper and /dr health.
local diag = {
  mode = "off", unit = "-", reason = "-", maxHealth = "-", combat = "-",
  group = "-", -- for each group heal on your bars, how many people it was judged on
  forecast = "-", -- what the damage to come was based on
  hots = "-", -- for each heal over time on your bars, whether yours runs on the unit
  curveRefusals = 0, alphaRefusals = 0, gateRefusals = 0, noOverlay = 0, lastRefusal = nil, lastError = nil,
  sentCasts = 0, landedCasts = 0, -- your casts the game told of
  scans = {}, -- ["out"] and ["in"] (of combat): what the last bar scan found, step by step
}
-- Your heal ranks by action slot, as last read: [slot] = rank. A slot the
-- game hides or refuses to answer for is taken from here.
local memory = {}
local memoryDirty = true -- read every slot again at the next update out of combat
local MAX_SLOTS = 180 -- every bar page, forms and stances included
local curveCount, MAX_CURVES = 0, 256

---------------------------------------------------------------------------
-- Buttons
---------------------------------------------------------------------------

-- A slot number, or nil when there is none or the game hides it.
local function SlotNumber(value)
  if not ns.Readable(value) then return nil end
  value = tonumber(value)
  if value and value > 0 then return value end
end

local function TrySlot(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, value = pcall(fn, ...)
  if ok then return SlotNumber(value) end
end

-- The action slot a button shows now, bar pages and stances included. A
-- readable .action is trusted: LibActionButton sets it to 0 for a button
-- that shows no action slot (a vehicle exit button, for one).
local function ButtonSlot(button)
  local action = button.action
  if ns.Readable(action) and type(action) == "number" then return action > 0 and action or nil end
  return TrySlot(button.GetPagedID, button)
    or TrySlot(ActionButton_GetPagedID, button)
    or TrySlot(button.GetAttribute, button, "action")
end

local function Shown(button)
  local ok, shown = pcall(button.IsVisible, button)
  return ok and ns.Readable(shown) and shown == true
end

local function Now() return GetTime and GetTime() or 0 end

local function InCombat()
  local ok, combat = pcall(InCombatLockdown)
  return ok and ns.Readable(combat) and combat == true
end

-- Classes whose shapeshift forms keep them from healing: the druid's forms,
-- the shaman's Ghost Wolf, the priest's Shadowform. Paladin auras can count
-- as forms on some clients, and they do not stop a heal.
local FORM_CLASSES = { DRUID = true, SHAMAN = true, PRIEST = true }
local function Shapeshifted()
  if not FORM_CLASSES[ns.playerClass or ""] or type(GetShapeshiftForm) ~= "function" then return false end
  local ok, form = pcall(GetShapeshiftForm)
  return ok and ns.Readable(form) and type(form) == "number" and form > 0
end

-- LibActionButton-1.0, shared through LibStub by the bar addons that use it
-- (Bartender4), and ElvUI's own copy of it (not tried in Forever yet).
local LIBRARY_NAMES = { "LibActionButton-1.0", "LibActionButton-1.0-ElvUI" }
local function ActionButtonLibraries()
  local libs = {}
  if not LibStub then return libs end
  for _, name in ipairs(LIBRARY_NAMES) do
    local ok, lib = pcall(LibStub, name, true)
    if ok and type(lib) == "table" then libs[#libs + 1] = lib end
  end
  return libs
end

local function FindButtons()
  wipe(buttons)
  for _, prefix in ipairs(BAR_PREFIXES) do
    for i = 1, 12 do
      local button = _G[prefix .. i]
      if type(button) == "table" and type(button.IsVisible) == "function" then
        buttons[#buttons + 1] = button
      end
    end
  end
  sources.default = #buttons
  -- Bar addons built on LibActionButton make their own buttons. Each keeps
  -- the slot it shows in .action, as the default ones do.
  for _, lib in ipairs(ActionButtonLibraries()) do
    local ok, all = false, nil
    if type(lib.GetAllButtons) == "function" then ok, all = pcall(lib.GetAllButtons, lib) end
    if ok and type(all) == "table" then
      for button in pairs(all) do
        if type(button) == "table" and type(button.IsVisible) == "function" then
          buttons[#buttons + 1] = button
        end
      end
    end
  end
  sources.library = #buttons - sources.default
end

-- The pulse over a button. Made out of combat only: in combat the addon just
-- shows and hides overlays it already has. The overlay's own alpha belongs to
-- the curves (on or off).
local function Overlay(button)
  local overlay = overlays[button]
  if overlay or InCombatLockdown() then return overlay end

  overlay = CreateFrame("Frame", nil, button)
  overlay:SetAllPoints(button)
  overlay:SetFrameLevel((button:GetFrameLevel() or 0) + 5)
  Gates.Decorate(overlay, Gates.ButtonSize(button))
  overlay:Hide()
  overlays[button] = overlay
  return overlay
end

-- Counts what a gate refused, for /dr health.
local function Refused(why)
  diag.gateRefusals = diag.gateRefusals + 1
  diag.lastRefusal = why
end

local function PrepareOverlays()
  if InCombatLockdown() then return end
  for _, button in ipairs(buttons) do
    Overlay(button)
    local _, why = Gates.Get(button, "band")
    if why then Refused(why) end
  end
end

-- Shows the overlay at the given alpha (1 when lit directly, or the value a
-- curve gave), or hides it. A curve's alpha is hidden from the addon: it is
-- only stored and passed on, never compared.
local function SetGlow(button, show, alpha)
  local overlay = show and Overlay(button) or overlays[button]
  if not overlay then
    if show then diag.noOverlay = diag.noOverlay + 1 end
    return false
  end
  if not show then
    if overlay:IsShown() then
      if overlay.pulse then overlay.pulse:Stop() end
      overlay:Hide()
    end
    return true
  end
  local ok, err = pcall(overlay.SetAlpha, overlay, alpha)
  if not ok then
    diag.alphaRefusals = diag.alphaRefusals + 1
    diag.lastRefusal = "alpha: " .. tostring(err)
    pcall(overlay.SetAlpha, overlay, 0)
  end
  overlay.gameAlpha = alpha -- read by the tests only: in game it is hidden
  if not overlay:IsShown() then
    overlay:Show()
    if overlay.pulse then overlay.pulse:Play() end
  end
  return true
end

-- Keeps a button's gate open after Gates opened it, or counts why it did not.
-- Kept at once, so an error later in the update cannot leave it shown.
local function Opened(button, ok, why)
  if ok then
    opened[button] = true
  else
    opened[button] = nil
    Refused(why)
  end
  return ok
end

local function ClearAll()
  for button in pairs(lit) do SetGlow(button, false) end
  wipe(lit)
  for button in pairs(opened) do Gates.Close(button) end
  wipe(opened)
end

---------------------------------------------------------------------------
-- Choosing the rank
---------------------------------------------------------------------------

-- Out of combat the analyses are made again every few seconds. In combat the
-- game hides spell power, so those from before the fight stay; leaving
-- combat brings new ones (see Rescan).
local function Analysis(spell)
  local now = GetTime and GetTime() or 0
  if not cacheTime or (now - cacheTime > CACHE_SECONDS and not InCombat()) then
    wipe(cache)
    cacheTime = now
  end
  local analysis = cache[spell]
  if not analysis then
    analysis = ns.AnalyzeForPlayer(spell)
    cache[spell] = analysis
  end
  return analysis
end

local function HealRank(spellID)
  local rank = spellID and ns.BySpellID[spellID]
  if rank and rank.spell.kind == "heal" and rank.spell.class == ns.playerClass then return rank end
end

-- What a slot holds now, kept in memory; a slot the game hides or refuses
-- to answer for is taken from memory instead. Returns the heal rank, what
-- the slot holds, the spell ID and whether the rank came from memory.
local function ReadSlot(slot)
  local spellID, holds = ns.ActionSpellID(slot)
  if holds == "hidden" or holds == "error" then return memory[slot], holds, nil, true end
  local rank = HealRank(spellID)
  memory[slot] = rank
  return rank, holds, spellID, false
end

-- Every action slot, bar pages included, after the bars or macros changed.
-- Out of combat only: a druid's form page is read before the fight.
local function Remember()
  for slot = 1, MAX_SLOTS do ReadSlot(slot) end
  memoryDirty = false
end

-- One line on a bar scan, step by step: the step where the buttons drop out
-- tells why none glows.
local function ScanText(scan)
  local kinds = {}
  for kind, n in pairs(scan.holds) do kinds[#kinds + 1] = ("%s %d"):format(kind, n) end
  table.sort(kinds)
  local steps = scan.steps
  local now = GetTime and GetTime() or scan.time
  return ("%.0f s ago, %d buttons, %d visible, %d with a slot; the slots hold %s; %d in the addon's data,"
    .. " %d heal ranks read, %d remembered"):format(
    now - scan.time, steps.buttons, steps.visible, steps.slot,
    #kinds > 0 and table.concat(kinds, ", ") or "nothing", steps.data, steps.read, steps.remembered)
end

-- Your heal ranks on visible buttons: { [spell] = { [rank] = { button, ... } } }.
local function HealsOnBars()
  local combat = InCombat()
  if memoryDirty and not combat then Remember() end
  local steps = { buttons = #buttons, visible = 0, slot = 0, data = 0, read = 0, remembered = 0 }
  local holds = {}
  local found, count = {}, 0
  for _, button in ipairs(buttons) do
    local shown = Shown(button)
    if shown then steps.visible = steps.visible + 1 end
    local slot = shown and ButtonSlot(button)
    local rank
    if slot then
      steps.slot = steps.slot + 1
      local what, spellID, remembered
      rank, what, spellID, remembered = ReadSlot(slot)
      holds[what] = (holds[what] or 0) + 1
      if spellID and ns.BySpellID[spellID] then steps.data = steps.data + 1 end
      if rank and remembered then
        steps.remembered = steps.remembered + 1
      elseif rank then
        steps.read = steps.read + 1
      end
    end
    if rank then
      local byRank = found[rank.spell] or {}
      found[rank.spell] = byRank
      if not byRank[rank] then
        byRank[rank] = {}
        count = count + 1
      end
      table.insert(byRank[rank], button)
    end
  end
  diag.scans[combat and "in" or "out"] = { steps = steps, holds = holds, time = GetTime and GetTime() or 0 }
  return found, count
end

-- Whether you could cast a rank now: not without the mana, nor on cooldown.
-- Asked once per rank and update. What the game hides counts as castable.
local castable = {}    -- [rank] = true or false, for this update
local wakeups = {}     -- [spell] = the cooldown's end an update is asked for
local blocked = { mana = 0, cooldown = 0, hidden = false }

local function ForgetCastable()
  wipe(castable)
  blocked.mana, blocked.cooldown, blocked.hidden = 0, 0, false
end

local function Castable(rank)
  if castable[rank] ~= nil then return castable[rank] end
  local why, ends, hidden = nil, nil, false
  if rank.id then why, ends, hidden = ns.CastBlock(rank.id) end
  castable[rank] = why == nil
  if why then blocked[why] = blocked[why] + 1 end
  if hidden then blocked.hidden = true end
  if ends and wakeups[rank.spell] ~= ends then
    wakeups[rank.spell] = ends
    C_Timer.After(math.max(0, ends - Now()) + 0.05, Glow.Request)
  end
  return castable[rank]
end

local function CastableText()
  return ("%d ranks without the mana, %d on cooldown%s"):format(blocked.mana, blocked.cooldown,
    blocked.hidden and ", some hidden by the game" or "")
end

-- The ranks you placed that can be picked: trained, castable now, and healing
-- something.
-- A heal with a heal over time on top (Regrowth) counts its direct heal, a
-- pure heal over time its whole total (ns.CoverAmount). Channelled heals
-- (Tranquility) are left out: they heal the whole group for a long cast,
-- which one unit's missing health says little about. With `hotRunning` true
-- (your own heal over time of this spell ticks on the unit) its pure heal
-- over time ranks are left out too: casting one again would waste mana. When
-- it is about to end, `hotRunning` is the index of the rank that ticks: the
-- game refuses a lower one over it ("a more powerful spell is already
-- active"), so only those below it are left out.
local function Candidates(analysis, ranks, hotRunning)
  local list = {}
  for rank in pairs(ranks) do
    local res = analysis.results[rank.index]
    local refused = hotRunning and res and res.instantLow == nil
      and (hotRunning == true or rank.index < hotRunning)
    if res and res.available and not rank.channel and (ns.CoverAmount(res) or 0) > 0
        and Castable(rank) and not refused then
      list[#list + 1] = res
    end
  end
  return list
end

-- Whether a rank on your bars is a pure heal over time (Rejuvenation, Renew).
local function HasPureHot(analysis, ranks)
  for rank in pairs(ranks) do
    local res = analysis.results[rank.index]
    if res and res.available and not rank.channel and res.instantLow == nil and (res.low or 0) > 0 then
      return true
    end
  end
  return false
end

-- Your own heals over time the glow remembers, for when the game will not
-- say (Forever hides most auras from addons in combat):
-- [spell] = { [person] = { ends = , duration = , cast = , index = the rank's,
-- guid = theirs if known } }. Filled from your casts and from
-- auras the game did show, with the time they end. A person is one of the
-- keys of ns.PersonKeys, so yours on someone is still known after you target
-- others and come back; a group heal's is kept under "group".
local remembered = {}

local function Field(t, key) return t[key] end -- for pcall, without a closure per aura

-- The GUID among a person's keys, if the game showed it.
local function GuidIn(keys)
  for _, key in ipairs(keys) do
    if key:find("^guid:") then return key end
  end
end

-- When your heal over time is about to end, its ranks light again (/dr refresh).
-- The last part of a heal over time lasting `duration` seconds, in seconds:
-- /dr refresh percent of it, so a long heal gets a longer warning. A heal with
-- a cast time (Wild Growth) gets that much more, so the new one lands as the
-- old one ends rather than after.
local function Window(duration, cast)
  local percent = ns.db.hotRefreshPercent or 0
  if percent <= 0 then return 0 end
  return (duration or 0) * percent / 100 + (cast or 0)
end

-- Asks for an update when the ranks of a heal over time ending then light
-- again, and just after it ends.
local function WakeFor(ends, duration, cast)
  if not (C_Timer and C_Timer.After) then return end
  local left, window = ends - Now(), Window(duration, cast)
  if window > 0 and left > window then C_Timer.After(left - window + 0.05, Glow.Request) end
  if left > 0 then C_Timer.After(left + 0.05, Glow.Request) end
end

-- /dr refresh changed: the ranks of those remembered light again at another time.
function Glow.RefreshChanged()
  local seen = {}
  for _, people in pairs(remembered) do
    for _, entry in pairs(people) do
      local key = entry.ends .. "/" .. (entry.duration or 0) .. "/" .. (entry.cast or 0)
      if not seen[key] then
        seen[key] = true
        WakeFor(entry.ends, entry.duration, entry.cast)
      end
    end
  end
  Glow.Request()
end

-- Remembers your heal over time of `rank` on a person (a list of keys) until
-- `ends`, and asks for an update when its ranks light again, and after it ends.
local function RememberHot(rank, keys, ends, duration, cast)
  local left = ends - Now()
  if left <= 0 then return end
  local spell, index = rank.spell, rank.index
  local people = remembered[spell] or {}
  remembered[spell] = people
  local new, guid = false, GuidIn(keys)
  for _, key in ipairs(keys) do
    local entry = people[key]
    if not entry or entry.ends ~= ends or entry.guid ~= guid or entry.duration ~= duration or entry.cast ~= cast
        or entry.index ~= index then
      people[key], new = { ends = ends, guid = guid, duration = duration, cast = cast, index = index }, true
    end
  end
  if new then WakeFor(ends, duration, cast) end
end

-- What is remembered of a spell under a key, unless it is on someone else of
-- the same name: guards share one, and so do people of different realms.
local function Entry(spell, key, guid)
  local entry = remembered[spell] and remembered[spell][key]
  if entry and not (entry.guid and guid and entry.guid ~= guid) then return entry end
end

-- Whether your heal over time of `spell` is remembered on the person, and
-- if so whether it is about to end (its last /dr refresh percent, plus its
-- cast time), when it ends, and the index of its rank.
local function RememberedHot(spell, keys)
  local guid = GuidIn(keys)
  local ending, ends, index = false, nil, nil
  for _, key in ipairs(keys) do
    local entry = Entry(spell, key, guid)
    if entry and entry.ends - Window(entry.duration, entry.cast) > Now() then return true, false, entry.ends, entry.index end
    if entry and entry.ends > Now() and entry.ends > (ends or 0) then ending, ends, index = true, entry.ends, entry.index end
  end
  return ending, ending, ends, index
end

-- How long your heal over time of a rank lasts and how long it takes to cast,
-- as the game describes them: talents make some last longer than the data
-- says (a druid's Rejuvenation 15 seconds, not 12) and cast faster.
-- A rank whose text was not read takes the longest duration the game gave
-- the spell's other ranks.
local function HotTiming(rank)
  local ok, results = pcall(function() return Analysis(rank.spell).results end)
  local res = ok and results and results[rank.index] or nil
  local duration = res and res.duration or rank.duration
  if ok and results and not (res and res.source == "game") then
    for _, other in ipairs(results) do
      if other.source == "game" and other.duration and other.duration > (duration or 0) then duration = other.duration end
    end
  end
  return duration, res and res.cast or rank.cast
end

-- For /dr health: how long a heal over time has left, in whole seconds.
local function LeftText(ends)
  if not ends then return "" end
  return (", %d s left"):format(math.max(0, math.floor(ends - Now() + 0.5)))
end

local function ForgetHot(spell, keys)
  local guid = GuidIn(keys)
  for _, key in ipairs(keys) do
    if Entry(spell, key, guid) then remembered[spell][key] = nil end
  end
end

-- Forgets what was remembered on a unit the game would not name: it may be
-- someone else now.
local function ForgetUnit(unit)
  for _, people in pairs(remembered) do people[unit] = nil end
end

-- Whether the game may be hiding auras now, so that a plain "no" proves
-- nothing. It can do so outside your own fights too (while your group fights).
local function AurasHidden(spellID)
  if InCombat() then return true end
  local secrets = C_Secrets
  if type(secrets) ~= "table" then return false end
  local function says(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, hidden = pcall(fn, ...)
    return ok and (not ns.Readable(hidden) or hidden == true)
  end
  return says(secrets.ShouldAurasBeSecret) or says(secrets.ShouldSpellAuraBeSecret, spellID)
end

-- Whether your own heal over time of `spell` is on `unit`: "yes", "no", or
-- why it cannot be told ("hidden", "no API"). With "yes", also when it ends,
-- if the game says, and which rank it is. Every rank's ID from the data is asked for; the game may
-- hide any part of the answer, and a hidden value is never compared. The
-- game gives the first aura of an ID only: when someone else's of the same
-- rank comes first, yours is missed. Forever answers nil in combat for most
-- auras, so there "no" proves nothing (RunningHots).
local function OwnHot(spell, unit)
  local auras = C_UnitAuras
  if type(auras) ~= "table" or type(auras.GetUnitAuraBySpellID) ~= "function" then return "no API" end
  local answer = "no"
  for _, rank in ipairs(spell.ranks) do
    local ok, aura = pcall(auras.GetUnitAuraBySpellID, unit, rank.id)
    if not ok or not ns.Readable(aura) then
      answer = "hidden"
    elseif type(aura) == "table" then
      local okSource, source = pcall(Field, aura, "sourceUnit")
      if not okSource or not ns.Readable(source) then
        answer = "hidden"
      elseif type(source) == "string" then
        local mine = source == "player"
        if not mine then
          local okSame, same = pcall(UnitIsUnit, source, "player")
          if not okSame or not ns.Readable(same) then
            answer = "hidden"
          else
            mine = same and true or false
          end
        end
        if mine then
          local okEnds, ends = pcall(Field, aura, "expirationTime")
          if okEnds and ns.Readable(ends) and type(ends) == "number" and ends > 0 then
            return "yes", ends, rank
          end
          return "yes", nil, rank
        end
      end
    end
  end
  return answer
end

-- For each spell on your bars with a pure heal over time rank: whether your
-- own heal over time of it runs on `unit`. Returns { [spell] = true } for
-- those running, or the running rank's index for those about to end (see
-- Candidates), and whether any spell had such a rank. What the game shows
-- comes first. Where it cannot tell (in combat, or hidden), the heal over
-- time is taken as running while one remembered on that person lasts
-- ("remembered"). While auras are not hidden a plain "no" is believed, and
-- forgets what was remembered.
local function RunningHots(heals, unit)
  local running, any = {}, false
  local answers = {}
  local keys = unit and ns.PersonKeys(unit)
  for spell, ranks in pairs(heals) do
    if HasPureHot(Analysis(spell), ranks) then
      any = true
      local answer, ends, rank = "no unit", nil, nil
      local left = ""
      if unit then answer, ends, rank = OwnHot(spell, unit) end
      if answer == "yes" then
        -- About to end: its ranks light again, for a recast on time. When the
        -- game hides the end, your remembered cast tells.
        if ends then
          local duration, cast = HotTiming(rank)
          RememberHot(rank, keys, ends, duration, cast)
          if ends - Now() <= Window(duration, cast) then answer = "ending soon" end
          left = LeftText(ends) .. " by its aura"
        else
          local _, ending, remembered = RememberedHot(spell, keys)
          if ending then answer = "ending soon" end
          left = remembered and (LeftText(remembered) .. " by your cast") or ", its end hidden"
        end
      elseif unit and (answer ~= "no" or AurasHidden(spell.ranks[1].id)) then
        local known, ending, remembered, index = RememberedHot(spell, keys)
        if ending then
          answer, running[spell] = "remembered, ending soon", index
        elseif known then
          answer = "remembered"
        end
        left = LeftText(remembered)
      elseif unit then
        ForgetHot(spell, keys)
      end
      answers[#answers + 1] = spell.name .. " " .. answer .. left
      if answer == "yes" or answer == "remembered" then
        running[spell] = true
      elseif answer == "ending soon" then
        running[spell] = rank.index
      end
    end
  end
  table.sort(answers)
  diag.hots = #answers > 0 and table.concat(answers, ", ") or "-"
  return running, any
end

-- A rank you cast that is a pure heal over time (every part periodic, not
-- channelled), or nil.
local function PureHotRank(spellID)
  local rank = spellID and ns.BySpellID[spellID]
  if not rank or rank.channel or not rank.duration or rank.spell.kind ~= "heal" then return nil end
  for _, part in ipairs(rank.parts) do
    if part.type ~= "periodic" then return nil end
  end
  return rank
end

-- For the tests: forgets every remembered heal over time.
function Glow.ForgetHotsForTest()
  remembered = {}
end

-- Who each of your casts was aimed at, taken when you press the button: the
-- game says the target's name then and only then, and a target or mouseover
-- can change before the cast lands. [cast ID] = { keys, spellID, how, time }.
local sent, lastSent = {}, nil
local SENT_SECONDS = 12 -- longer than any heal's cast
local CAST_UNITS = { "target", "mouseover", "player", "party1", "party2", "party3", "party4" }
local GROUP_KEY = { "group" }

-- The person a cast aimed at `name` goes to, and how that was found: the
-- unit of that name, the name itself when no unit has it, or, when the game
-- hides or leaves out the name, whoever your heal lands on now. In Forever
-- the name given is the full one, surname included, while UnitName gives it
-- in two parts: both are compared by their parts.
local function CastPerson(name)
  if ns.Readable(name) and type(name) == "string" and name ~= "" then
    local first, second = ns.NameParts(name)
    first = first or name
    local partly, sameFirst
    for _, unit in ipairs(CAST_UNITS) do
      local unitFirst, unitSecond = ns.PersonName(unit)
      -- Never an enemy: a heal does not land there.
      if unitFirst == first and (unit == "player" or ns.Answer(UnitCanAssist, "player", unit) ~= false) then
        if second == unitSecond then return ns.PersonKeys(unit), "by name" end
        if not second or not unitSecond then partly = partly or unit else sameFirst = sameFirst or unit end
      end
    end
    if partly then return ns.PersonKeys(partly), "by name" end
    -- The rest differs: a realm on one side and a surname on the other. Not
    -- when the name has a surname too: that is someone else.
    if sameFirst and not name:find(" ", 1, true) then return ns.PersonKeys(sameFirst), "by first name" end
    -- No unit has it. The game may hide the names of units: then it is most
    -- likely the one you would heal now. So it is, whatever the name, when that
    -- is you and you have no party. Their keys are kept too.
    local keys, unit = { "name:" .. first }, ns.HealUnit()
    local shape = name:gsub("[^%s%-]", "x") -- all /dr health tells of it: "xxxx xxxxxxx"
    local alone = unit == "player" and not ns.Answer(UnitExists, "party1")
    -- Not with the mouse on a friend: a click or a macro may have aimed there.
    local over = unit and ns.Answer(UnitExists, "mouseover") and not ns.Answer(UnitIsUnit, "mouseover", unit)
      and ns.Answer(UnitCanAssist, "player", "mouseover") ~= false
    if not unit or over or (ns.PersonName(unit) and not alone) then
      return keys, ("by name, no unit (its shape: %s)"):format(shape)
    end
    for _, key in ipairs(ns.PersonKeys(unit)) do keys[#keys + 1] = key end
    return keys, ("by unit, as no unit has the name (its shape: %s)"):format(shape)
  end
  local unit = ns.HealUnit()
  return unit and ns.PersonKeys(unit), "by unit"
end

local function Plain(value, kind)
  if ns.Readable(value) and type(value) == kind then return value end
end

local function CastSent(name, castID, spellID)
  local keys, how = CastPerson(name)
  diag.sentCasts = diag.sentCasts + 1
  lastSent = { keys = keys, how = how, spellID = Plain(spellID, "number"), time = Now() }
  for id, cast in pairs(sent) do
    if Now() - cast.time > SENT_SECONDS then sent[id] = nil end
  end
  castID = Plain(castID, "string")
  lastSent.named = castID ~= nil
  if castID then sent[castID] = lastSent end
end

-- What kinds of keys tell a person apart, for /dr health: never who they are.
local function KeyKinds(keys)
  local kinds = {}
  for i, key in ipairs(keys or {}) do kinds[i] = key:match("^(%a+):") or key end
  return #kinds > 0 and table.concat(kinds, "+") or "nothing"
end

-- Your cast landed. What the game said about it is kept for /dr health.
local function CastLanded(castID, spellID)
  diag.landedCasts = diag.landedCasts + 1
  local id = Plain(castID, "string")
  local cast = id and sent[id]
  if id then sent[id] = nil end
  -- Without a cast ID to go by it was the last one sent. With one that was
  -- never sent it was something else, such as a spell another one set off.
  if not cast and lastSent and not (id and lastSent.named) and Now() - lastSent.time <= SENT_SECONDS
      and (not Plain(spellID, "number") or lastSent.spellID == spellID) then
    cast = lastSent
  end
  if cast == lastSent then lastSent = nil end -- each lands once
  local rank = PureHotRank(Plain(spellID, "number") or (cast and cast.spellID))
  local keys, how
  if cast and cast.keys then
    keys, how = cast.keys, cast.how
  else
    keys, how = CastPerson(nil)
  end
  if rank or not ns.Readable(spellID) then
    diag.cast = {
      time = Now(), rank = rank, how = keys and how or "on nobody known", keys = KeyKinds(keys),
      spellHidden = not ns.Readable(spellID), castHidden = not ns.Readable(castID), sent = cast ~= nil,
    }
  end
  if not rank then return end
  if rank.spell.group then keys = GROUP_KEY end -- Wild Growth: on your group, whoever that was
  if not keys then return end
  local duration, cast = HotTiming(rank)
  RememberHot(rank, keys, Now() + duration, duration, cast)
  Glow.Request()
end

-- The last heal over time you cast, as the addon saw it. Names are left out.
local function CastText()
  local cast = diag.cast
  local unit = ns.HealUnit()
  local seen = ("; your casts seen since login: %d sent, %d landed; the one you would heal is known by %s"):format(
    diag.sentCasts, diag.landedCasts, KeyKinds(unit and ns.PersonKeys(unit)))
  if not cast then return "last heal over time cast: none seen since login" .. seen end
  return ("last heal over time cast: %s, %.0f s ago, %s; the game %s its spell ID, %s its cast ID, and %s when it was sent; remembered by %s"):format(
    cast.rank and (cast.rank.spell.name .. " rank " .. cast.rank.rank) or "unknown", Now() - cast.time, cast.how,
    cast.spellHidden and "hid" or "showed", cast.castHidden and "hid" or "showed", cast.sent and "said" or "did not say", cast.keys) .. seen
end

local function Cheaper(a, b)
  return a.mana < b.mana or (a.mana == b.mana and a.rank.rank < b.rank.rank)
end

-- The part of a heal that must land before it glows, 0 to 1 (/dr minimum).
local function MinimumShare()
  return (ns.db.glowMinimum or 0) / 100
end

-- Which rank is the one to cast for every amount missing, as one band of
-- missing health per rank: { [res] = { low, high } }, `low` excluded and
-- `high` included; high is nil for the biggest heal, picked however much is
-- missing. Nothing is picked at full health (`low` is at least 0).
--
-- It is the cheapest rank that covers what is missing, or the biggest when
-- none does, but a rank waits until at least `share` of it would land. Until
-- then the rank below it stays the pick, and below the smallest rank's share
-- nothing is.
-- Each rank gets one band: as the amount grows, the ranks that cover it
-- only get fewer, so the cheapest of them never comes back once it changed.
function Glow.MissingBands(list, share)
  local covers = {}
  for _, res in ipairs(list) do covers[#covers + 1] = ns.CoverAmount(res) end
  table.sort(covers)

  -- The picks, smallest first: for each size, the cheapest rank covering it.
  local picks = {}
  for _, size in ipairs(covers) do
    local pick
    for _, res in ipairs(list) do
      if ns.CoverAmount(res) >= size and (not pick or Cheaper(res, pick)) then pick = res end
    end
    if size > 0 and pick ~= picks[#picks] then picks[#picks + 1] = pick end
  end

  -- A pick starts above what the one before it covers, or where its own share
  -- would land if that is more.
  local bands, before = {}, nil
  for i, pick in ipairs(picks) do
    local covered = i > 1 and ns.CoverAmount(picks[i - 1]) or 0
    local low = math.max(covered, math.ceil((share or 0) * ns.CoverAmount(pick)) - 1)
    bands[pick] = { low, nil }
    if before then bands[before][2] = low end
    before = pick
  end
  return bands
end

-- The rank to cast for `missing`, from those you placed, or nil when too
-- little of any would land. `hotRunning` as in Candidates.
function Glow.Pick(analysis, ranks, missing, hotRunning, share)
  for res, band in pairs(Glow.MissingBands(Candidates(analysis, ranks, hotRunning), share)) do
    if missing > band[1] and (not band[2] or missing <= band[2]) then return res end
  end
end

-- The same bands as health percent for a unit with maxHealth:
-- { [res] = { {from, to}, ... } }, `from` included, `to` not. A rank whose
-- heal is h covers what is missing while health is at least 1 - h / maxHealth.
function Glow.Bands(list, maxHealth, share)
  -- Health and heals are whole numbers. Each edge sits half a health point
  -- below the health where a rank just covers what is missing, so rounding
  -- in the game's percent cannot move an exact match to a bigger rank.
  local full = (maxHealth - 0.5) / maxHealth
  local function percent(missing)
    if not missing then return 0 end
    return missing <= 0 and full or (maxHealth - missing - 0.5) / maxHealth
  end
  local bands = {}
  for res, band in pairs(Glow.MissingBands(list, share)) do
    local from, to = math.max(0, percent(band[2])), math.min(full, percent(band[1]))
    if to > from then bands[res] = { { from, to } } end
  end
  return bands
end

local function CurvesAvailable()
  return C_CurveUtil ~= nil and type(C_CurveUtil.CreateCurve) == "function"
    and type(UnitHealthPercent) == "function"
    and Enum ~= nil and Enum.LuaCurveType ~= nil and Enum.LuaCurveType.Step ~= nil
end

-- A step curve over health percent: 1 inside the bands, 0 elsewhere. A step
-- holds its value from its point to the next one.
local function MakeCurve(intervals)
  table.sort(intervals, function(a, b) return a[1] < b[1] end)
  local points = { { 0, 0 } }
  local function point(x, y)
    local last = points[#points]
    if last[1] == x then last[2] = y else points[#points + 1] = { x, y } end
  end
  for _, band in ipairs(intervals) do
    point(band[1], 1)
    point(band[2], 0)
  end
  local curve = C_CurveUtil.CreateCurve()
  curve:SetType(Enum.LuaCurveType.Step)
  for _, p in ipairs(points) do curve:AddPoint(p[1], p[2]) end
  return curve
end

local function CurveFor(spell, res, intervals, maxHealth)
  local parts = { spell.key, res.rank.rank, maxHealth }
  for _, band in ipairs(intervals) do
    parts[#parts + 1] = ("%.5f-%.5f"):format(band[1], band[2])
  end
  local key = table.concat(parts, ":")
  -- The key holds all a curve depends on, so curves are kept across new
  -- analyses; only a long session's pile of them is dropped.
  if curves[key] == nil then
    if curveCount >= MAX_CURVES then
      wipe(curves)
      curveCount = 0
    end
    local ok, curve = pcall(MakeCurve, intervals)
    if not ok then
      diag.curveRefusals = diag.curveRefusals + 1
      diag.lastRefusal = "making a curve: " .. tostring(curve)
    end
    curves[key] = ok and curve or false
    curveCount = curveCount + 1
  end
  return curves[key] or nil
end

-- The brightness the game gives a curve for the unit's health right now.
local function GameAlpha(unit, curve)
  local ok, alpha = pcall(UnitHealthPercent, unit, false, curve)
  if ok and type(alpha) == "number" then return alpha end
  diag.curveRefusals = diag.curveRefusals + 1
  diag.lastRefusal = "curve: " .. (ok and ("gave " .. type(alpha)) or tostring(alpha))
  return 0
end

-- Forgets what the last update found about your heals over time.
local function ForgetHots()
  hotsOnBars, healUnit, diag.hots, diag.group, diag.forecast = false, nil, "-", "-", "-"
end

local function ResetStatus()
  ForgetHots()
  lastReason = nil
  lastCounts.heals, lastCounts.lit, lastCounts.curved, lastCounts.gated = 0, 0, 0, 0
end

-- The hidden amount the unit is missing, only to pass on to the gates.
-- Returns it and true, or nothing. Only its type is checked: a hidden value
-- may not be compared, even with nil.
local function HiddenMissing(unit)
  local ok, missing = pcall(UnitHealthMissing, unit)
  if ok and type(missing) == "number" then return missing, true end
  diag.gateRefusals = diag.gateRefusals + 1
  diag.lastRefusal = "missing health: " .. (ok and ("gave " .. type(missing)) or tostring(missing))
end

-- Sets the gates of the ranks on your bars to their bands of missing
-- health, and marks each button in `set`.
local function SetGates(heals, unit, running, set)
  local hidden, got = HiddenMissing(unit)
  if not got then return end
  for spell, ranks in pairs(heals) do
    for res, band in pairs(Glow.MissingBands(Candidates(Analysis(spell), ranks, running[spell]), MinimumShare())) do
      for _, button in ipairs(ranks[res.rank]) do
        if Opened(button, Gates.Band(button, band[1], band[2], hidden)) then set[button] = true end
      end
    end
  end
end

-- The gates a heal on the bars may need in a fight, made before it.
local function PrepareGates(heals, kind)
  if InCombatLockdown() then return end
  for _, ranks in pairs(heals) do
    for _, list in pairs(ranks) do
      for _, button in ipairs(list) do
        local _, why = Gates.Get(button, kind)
        if why then Refused(why) end
      end
    end
  end
end

-- In a form the main bar shows other slots, so the buttons that will hold your
-- heals when you shift out cannot be told: every button on screen gets gates.
local function PrepareForShiftingOut()
  if InCombatLockdown() or not Shapeshifted() then return end
  local any, group = false, false
  for _, rank in pairs(memory) do
    any = true
    if rank.spell.group then group = true end
  end
  for _, button in ipairs(any and buttons or {}) do
    if Shown(button) then
      if group then Gates.Get(button, "group") end
      if ns.db.forecast then Gates.Get(button, "forecast") end
    end
  end
end

-- The recent hits on the unit you would heal, when the forecast is on.
local function RecentHits(unit)
  if not unit or not ns.db.forecast then return nil end
  return ns.Forecast.Recent(unit)
end

-- Sets the gates to the bands of missing health plus the damage to come. A
-- button without such a gate (a bar that changed in combat) gets a plain band.
local function SetForecastGates(heals, unit, running, hits, set)
  local hidden, got = HiddenMissing(unit)
  if not got then return end
  for spell, ranks in pairs(heals) do
    local list = Candidates(Analysis(spell), ranks, running[spell])
    local bands = Glow.MissingBands(list, MinimumShare())
    local ahead, top = ns.Forecast.Ahead(list), 0
    for _, band in pairs(bands) do top = math.max(top, band[1]) end
    for res, band in pairs(bands) do
      for _, button in ipairs(ranks[res.rank]) do
        local ok, why
        if Gates.Get(button, "forecast") then
          ok, why = Gates.Forecast(button, math.max(0, band[1]), band[2], top, hidden, hits, ahead)
        else
          ok, why = Gates.Band(button, band[1], band[2], hidden)
        end
        if Opened(button, ok, why) then set[button] = true end
      end
    end
  end
end

---------------------------------------------------------------------------
-- Group heals
---------------------------------------------------------------------------

-- What a group heal does for each person it lands on. Chain Heal gives each
-- jump less, so it counts with the average of its targets.
function Glow.PerPerson(res)
  for _, part in ipairs(res.rank.parts or {}) do
    if (part.chain or 1) > 1 then return res.total / part.chain end
  end
  return ns.CoverAmount(res)
end

-- How many people must be hurt for this spell: /dr group, or every target of
-- a chain when it has fewer.
local function GroupCount(spell)
  local count = ns.db.glowGroup
  for _, part in ipairs(spell.ranks[1].parts) do
    if (part.chain or 1) > 1 then count = math.min(count, part.chain) end
  end
  return count
end

-- The missing health from which each rank is the one to cast, per person:
-- { { res = , from = , upTo = }, ... }, smallest first. From
-- `from` at least `share` of what the rank heals one person for lands;
-- `upTo` is the next rank's `from`, nil for the biggest. A rank no cheaper than a bigger one is out.
function Glow.GroupBands(list, share)
  local sorted = {}
  for _, res in ipairs(list) do sorted[#sorted + 1] = res end
  table.sort(sorted, function(a, b)
    local perA, perB = Glow.PerPerson(a), Glow.PerPerson(b)
    if perA ~= perB then return perA > perB end
    return Cheaper(a, b)
  end)
  local bands, upTo, cheapest = {}, nil, nil
  for _, res in ipairs(sorted) do -- biggest first
    local from = math.max(1, math.ceil((share or 1) * Glow.PerPerson(res)))
    if (not cheapest or res.mana < cheapest) and from ~= upTo then
      table.insert(bands, 1, { res = res, from = from, upTo = upTo })
      upTo, cheapest = from, res.mana
    end
  end
  return bands
end

-- What each of them is missing: a list with its length in n, and whether the
-- game hid any of it. A hidden amount is only passed on.
local function MissingOf(people)
  local list, hidden = { n = 0 }, false
  for _, unit in ipairs(people) do
    local missing = ns.UnitMissing(unit)
    if not missing then
      hidden = true
      break
    end
    list.n = list.n + 1
    list[list.n] = missing
  end
  if not hidden then return list, false end
  list = { n = 0 }
  if not Gates.Available() then return list, true end
  for _, unit in ipairs(people) do
    local amount, got = HiddenMissing(unit)
    if got then
      list.n = list.n + 1
      list[list.n] = amount
    end
  end
  return list, true
end

-- Lights the group heals on your bars: marks buttons to light in `want` and
-- `alphas`, and those with a gate in `set`. Returns whether any of them
-- follows your group's health, which is then checked a few times a second:
-- the game sends health events for you and your target only.
local function LightGroupHeals(heals, want, alphas, set)
  local watching = false
  local notes = {}
  for spell, ranks in pairs(heals) do
    local people, members = ns.GroupPeople(spell)
    local count = GroupCount(spell)
    local note = ("%d of %d needed"):format(#people, count)
    local known, ending, _, index = RememberedHot(spell, GROUP_KEY)
    local bands = Glow.GroupBands(Candidates(Analysis(spell), ranks, ending and index), MinimumShare())
    -- Also while too few are near or alive: no event tells when they are back.
    if #bands > 0 and members >= count then watching = true end
    if ending then
      note = note .. ", yours ending soon"
    end
    if known and not ending then
      note = "remembered"
    elseif #people >= count then
      local missing, hidden = MissingOf(people)
      for _, band in ipairs(bands) do
        local lights = false
        if not hidden then
          local hurt, worse = 0, 0
          for i = 1, missing.n do
            if missing[i] >= band.from then hurt = hurt + 1 end
            if band.upTo and missing[i] >= band.upTo then worse = worse + 1 end
          end
          lights = hurt >= count and worse < count
        end
        for _, button in ipairs(ranks[band.res.rank]) do
          if lights then
            want[button], alphas[button] = true, 1
          elseif hidden and missing.n >= count
              and Opened(button, Gates.Group(button, count, band.from, band.upTo, missing)) then
            set[button] = true
          end
        end
      end
    end
    notes[#notes + 1] = spell.name .. " " .. note
  end
  table.sort(notes)
  diag.group = #notes > 0 and table.concat(notes, ", ") or "-"
  return watching
end

-- Asks for updates a few times a second while something on your bars follows
-- health the game sends no events for; once a second is enough for a group
-- at rest. Nil stops it.
local WATCH_SECONDS, REST_SECONDS = 0.2, 1
local watch, watchSeconds
local function SetWatching(seconds)
  if seconds == watchSeconds then return end
  if watch then watch:Cancel() end
  watch, watchSeconds = nil, nil
  if seconds and C_Timer and C_Timer.NewTicker then
    watch, watchSeconds = C_Timer.NewTicker(seconds, Glow.Request), seconds
  end
end

-- Splits the heals on your bars into those for one person and those for a group.
local function SplitHeals(heals)
  local single, group = {}, {}
  for spell, ranks in pairs(heals) do
    if spell.group then group[spell] = ranks else single[spell] = ranks end
  end
  return single, group
end

local function UpdateNow()
  if not ns.db or not ns.HelperOn("glow") or not ns.playerClass then
    ClearAll()
    SetWatching(nil)
    ResetStatus() -- the bars are scanned only when /dr helper asks (StatusText)
    return
  end
  -- The bars are scanned in a form too: the slot memory stays current for
  -- when you shift out in a fight, and /dr health counts the ranks.
  ForgetCastable()
  local all, count = HealsOnBars()
  local heals, groupHeals = SplitHeals(all)
  local okCombat, combat = pcall(function() return tostring(InCombatLockdown()) end)
  diag.combat = okCombat and combat or "?"
  PrepareForShiftingOut()
  PrepareGates(groupHeals, "group")
  if ns.db.forecast then PrepareGates(heals, "forecast") end
  if not ns.db.glowInForms and Shapeshifted() then
    ClearAll()
    SetWatching(nil)
    lastReason, diag.mode = "form", "hidden in a form"
    diag.unit, diag.reason, diag.maxHealth = "-", "form", "-"
    lastCounts.heals, lastCounts.lit, lastCounts.curved, lastCounts.gated = count, 0, 0, 0
    ForgetHots()
    return
  end

  local unit, missing, reason, hiddenUnit, maxHealth = ns.HealTarget()
  lastReason = reason
  diag.unit = tostring(unit or hiddenUnit or "-")
  diag.reason = tostring(reason or "missing")
  diag.maxHealth = tostring(maxHealth or "-")
  diag.mode = missing and "direct" or "none"
  -- Your own heals over time already ticking there are not lit again.
  healUnit = unit or hiddenUnit
  local running
  running, hotsOnBars = RunningHots(heals, healUnit)
  local hits = RecentHits(healUnit)
  diag.forecast = not ns.db.forecast and "off" or not hits and "no recent hits"
    or ("%d recent hits, amounts %s"):format(#hits, hits.hidden and "hidden" or "readable")
  local want, alphas = {}, {} -- buttons to show, and their alpha: 1, or the game's for a curve
  local curved = 0
  local gated = {} -- buttons whose gate is set to a band
  if missing then
    local rate = hits and not hits.hidden and ns.Forecast.Rate(hits) or 0
    for spell, ranks in pairs(heals) do
      local coming = rate > 0 and rate * ns.Forecast.Ahead(Candidates(Analysis(spell), ranks, running[spell])) or 0
      local pick = Glow.Pick(Analysis(spell), ranks, missing + coming, running[spell], MinimumShare())
      if pick then
        for _, button in ipairs(ranks[pick.rank]) do want[button], alphas[button] = true, 1 end
      end
    end
  elseif reason == "hidden" and hiddenUnit and hits and Gates.Available() then
    diag.mode = "forecast"
    SetForecastGates(heals, hiddenUnit, running, hits, gated)
  elseif reason == "hidden" and hiddenUnit and maxHealth and maxHealth > 0 and CurvesAvailable() then
    diag.mode = "curves"
    for spell, ranks in pairs(heals) do
      local bands = Glow.Bands(Candidates(Analysis(spell), ranks, running[spell]), maxHealth, MinimumShare())
      for res, intervals in pairs(bands) do
        local curve = CurveFor(spell, res, intervals, maxHealth)
        if curve then
          local alpha = GameAlpha(hiddenUnit, curve)
          for _, button in ipairs(ranks[res.rank]) do
            want[button], alphas[button] = true, alpha
            curved = curved + 1
          end
        end
      end
    end
  elseif reason == "hidden" and hiddenUnit and Gates.Available() then
    -- The maximum is hidden too (a party member): the gates.
    diag.mode = "gates"
    SetGates(heals, hiddenUnit, running, gated)
  end
  local watching = LightGroupHeals(groupHeals, want, alphas, gated)
  -- Someone under your mouse: the game tells neither their health changes
  -- nor when the mouse leaves them. And the damage to come fades with every
  -- second since the last hit.
  if next(heals) and (hits or ns.MouseDecides()) or (watching and InCombat()) then
    SetWatching(WATCH_SECONDS)
  else
    SetWatching(watching and REST_SECONDS or nil)
  end

  for button in pairs(opened) do
    if not gated[button] then
      Gates.Close(button)
      opened[button] = nil
    end
  end
  local gatedCount = 0
  for _ in pairs(gated) do gatedCount = gatedCount + 1 end

  for button in pairs(lit) do
    if not want[button] then
      SetGlow(button, false)
      lit[button] = nil
    end
  end
  local litCount = 0
  for button in pairs(want) do
    if SetGlow(button, true, alphas[button]) then
      lit[button] = true
      if curved == 0 then litCount = litCount + 1 end
    end
  end
  lastCounts.heals, lastCounts.lit, lastCounts.curved, lastCounts.gated = count, litCount, curved, gatedCount
end

-- Runs often in combat. An error clears the glow and is reported once, not
-- with every health change; the next update tries again.
function Glow.Update()
  pending = false
  local ok, err = pcall(UpdateNow)
  if not ok then
    pcall(ClearAll)
    ResetStatus()
    diag.lastError = tostring(err)
    if not reportedError then
      reportedError = true
      ns.Print("glow error, please report it: " .. tostring(err))
    end
  end
end

-- Updates once after a burst of events (health changes many times a second).
function Glow.Request()
  if pending then return end
  pending = true
  C_Timer.After(0.1, Glow.Update)
end

function Glow.Invalidate()
  cacheTime = nil
  Glow.Request()
end

-- The next update works the ranks out again (for buffs, which change often).
-- Not in combat: the game hides spell power there, so nothing would change.
function Glow.MarkStale()
  if not InCombat() then cacheTime = nil end
end

-- For the tests: whether a button is lit directly, and the alpha its overlay
-- last got (in game a curve's alpha is hidden, so only tests can read it).
function Glow.IsLit(button)
  return lit[button] == true and lastCounts.curved == 0
end

function Glow.TestAlpha(button)
  local overlay = overlays[button]
  if overlay and overlay:IsShown() then return overlay.gameAlpha end
end

-- For the tests: a button's gate while it is set to a band (in game what its
-- bars hold is hidden, so only tests can read it).
function Glow.TestGate(button)
  if opened[button] then return Gates.Shown(button) end
end

-- One line on what the glow last decided and what the game refused.
function Glow.DebugText()
  if not ns.HelperOn("glow") then diag.mode = "off" end
  return ("glow: %s, unit %s (%s), max health %s, in combat %s, %d buttons on curves, %d on gates, your heals over time running: %s; group heals: %s; not castable: %s; damage to come: %s; since login"
    .. " %d curve and %d brightness refusals, %d gate refusals, %d buttons without an overlay%s%s"):format(
    diag.mode, diag.unit, diag.reason, diag.maxHealth, diag.combat, lastCounts.curved, lastCounts.gated, diag.hots, diag.group, CastableText(), diag.forecast,
    diag.curveRefusals, diag.alphaRefusals, diag.gateRefusals, diag.noOverlay,
    diag.lastRefusal and ("; last: " .. diag.lastRefusal) or "",
    diag.lastError and ("; last error: " .. diag.lastError) or "")
end

-- What the game says about an action slot: type, ID and subtype, each one
-- "secret" when hidden.
local function DescribeAction(slot)
  local results = { pcall(GetActionInfo, slot) }
  if not results[1] then return "error: " .. tostring(results[2]) end
  local function value(v)
    if issecretvalue then
      local ok, secret = pcall(issecretvalue, v)
      if not ok or secret then return "secret" end
    end
    return tostring(v)
  end
  return ("%s %s %s"):format(value(results[2]), value(results[3]), value(results[4]))
end

-- The buttons showing a slot now, "(hidden)" after those not on screen.
local function ShownOn(slot)
  local names = {}
  for _, button in ipairs(buttons) do
    if ButtonSlot(button) == slot then
      local name = button.GetName and button:GetName() or "?"
      names[#names + 1] = tostring(name) .. (Shown(button) and "" or " (hidden)")
    end
  end
  return #names > 0 and table.concat(names, ", ") or "no button"
end

-- For /dr health: the last bar scan in and out of combat, step by step, and
-- for a few slots remembered with a heal rank, what the game says about them
-- and which buttons show them now (a druid form, or a hidden action bar,
-- would show here).
function Glow.BarLines()
  local lines = {
    ("bars: %d heal ranks on visible buttons at this update"):format(lastCounts.heals),
    "last scan out of combat: " .. (diag.scans.out and ScanText(diag.scans.out) or "none since login"),
    "last scan in combat: " .. (diag.scans["in"] and ScanText(diag.scans["in"]) or "none since login"),
    CastText(),
  }
  local slots = {}
  for slot in pairs(memory) do slots[#slots + 1] = slot end
  table.sort(slots)
  lines[#lines + 1] = ("%d slots remembered with a heal rank"):format(#slots)
  for i = 1, math.min(4, #slots) do
    local slot = slots[i]
    local rank = memory[slot]
    lines[#lines + 1] = ("slot %d remembered %s rank %d: the game says now %s; shown on %s"):format(
      slot, rank.spell.name, rank.rank or rank.index, DescribeAction(slot), ShownOn(slot))
  end
  return lines
end

function Glow.StatusText()
  local state = ns.HelperOn("glow") and "on" or "off"
  -- With the glow off the bars are not scanned on updates: count them now.
  if state == "off" and ns.playerClass then lastCounts.heals = select(2, HealsOnBars()) end
  local text = ("Glow: %s. %d default action buttons and %d from bar addons found, %d heal ranks on them"):format(
    state, sources.default, sources.library, lastCounts.heals)
  if state == "on" and lastReason == "form" then
    return text .. ". Hidden while you are shapeshifted (/dr forms on shows it there too)."
  end
  if lastCounts.curved > 0 then
    return text .. (". The game hides health from addons, so it lights the right one itself from the addon's"
      .. " curves (%d buttons follow the health).")
      :format(lastCounts.curved)
  end
  if lastCounts.gated > 0 then
    return text .. (". The game hides that unit's health and maximum health from addons, so it lights the right"
      .. " one itself through the addon's gates (%d buttons follow the health).")
      :format(lastCounts.gated)
  end
  text = text .. (", %d lit now."):format(lastCounts.lit)
  if lastReason == "hidden" then
    text = text .. " The game hides that health from addons right now, so nothing can be lit."
  end
  return text
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

-- At login and after each fight: the buttons, every slot, and the ranks
-- worked out again (with buffs gained in the fight).
local function Rescan()
  rescanPending = false
  FindButtons()
  PrepareOverlays()
  memoryDirty = true
  cacheTime = nil
  Glow.Request()
end

-- Once after a burst: a bar addon makes its buttons one by one. In combat
-- the rescan waits for the fight to end (PLAYER_REGEN_ENABLED rescans).
local function RequestRescan()
  if rescanPending or InCombat() then return end
  rescanPending = true
  C_Timer.After(0.2, Rescan)
end

-- LibActionButton tells when it makes a button, and when one changes what it
-- shows (a bar page or form switch reaches it in combat too).
local function HookLibraries()
  for _, lib in ipairs(ActionButtonLibraries()) do
    if type(lib.RegisterCallback) == "function" then
      pcall(lib.RegisterCallback, Glow, "OnButtonCreated", RequestRescan)
      pcall(lib.RegisterCallback, Glow, "OnButtonUpdate", Glow.Request)
    end
  end
end

ns.OnEvent("PLAYER_LOGIN", function()
  HookLibraries() -- every addon has loaded by now
  Rescan()
end)
ns.OnEvent("PLAYER_ENTERING_WORLD", RequestRescan) -- bar addons may make their buttons after login
ns.OnEvent("PLAYER_REGEN_ENABLED", Rescan) -- bars changed in combat get overlays now

-- What the slots hold changed: read them all again.
local function BarsChanged()
  memoryDirty = true
  Glow.Request()
end
ns.OnEvent("ACTIONBAR_SLOT_CHANGED", BarsChanged)
ns.OnEvent("UPDATE_MACROS", BarsChanged)
for _, event in ipairs({
  "PLAYER_TARGET_CHANGED", "GROUP_ROSTER_UPDATE", "ACTIONBAR_PAGE_CHANGED",
  "UPDATE_BONUS_ACTIONBAR", "UPDATE_SHAPESHIFT_FORM",
}) do
  ns.OnEvent(event, Glow.Request)
end
-- Whether you can cast a rank: your mana and cooldowns.
ns.OnEvent("SPELL_UPDATE_USABLE", Glow.Request)
ns.OnEvent("SPELL_UPDATE_COOLDOWN", Glow.Request)
-- Health of you and your target. With curves the game gives each button its
-- brightness at the moment of asking, so every change asks again. On clients
-- that send unit events for every unit, the rest are ignored.
local function OnHealth(_, unit)
  if unit == "target" or unit == "player" then Glow.Request() end
end
ns.OnEvent("UNIT_HEALTH", OnHealth, "target", "player")
ns.OnEvent("UNIT_MAXHEALTH", OnHealth, "target", "player")

-- A hit on the one you would heal: more damage to come. (Forecast.lua, loaded
-- before this file, has counted it by now.)
ns.OnEvent("UNIT_COMBAT", function(_, unit)
  if ns.db.forecast and ns.Readable(unit) and (unit == healUnit or healUnit == "mouseover") then Glow.Request() end
end)

-- What a rank heals for changes with these.
ns.OnEvent("SPELLS_CHANGED", function()
  memoryDirty = true -- a macro may now cast another rank
  Glow.Invalidate()
end)
ns.OnEvent("SPELL_DATA_LOAD_RESULT", function(_, spellID)
  if ns.BySpellID[spellID] then Glow.Invalidate() end
end)
-- Spell power and descriptions follow gear and talents a moment later.
local function SoonInvalidate()
  C_Timer.After(0.3, Glow.Invalidate)
end
ns.OnEvent("PLAYER_EQUIPMENT_CHANGED", SoonInvalidate)
ns.OnEvent("CHARACTER_POINTS_CHANGED", SoonInvalidate)
ns.OnEvent("PLAYER_LEVEL_UP", function()
  C_Timer.After(1.5, Glow.Invalidate) -- after the spellbook catches up
end)
-- Buffs change spell power often: work the ranks out again at the next
-- update. In combat health changes bring that update soon; out of combat it
-- is asked for at once. With a heal over time on your bars, an aura change
-- on the unit you would heal is asked for at once in combat too: yours may
-- have just started or ended there. (Core registers UNIT_AURA for both units.)
ns.OnEvent("UNIT_AURA", function(_, unit)
  if unit ~= "player" and unit ~= "target" then return end
  if unit == "player" then Glow.MarkStale() end
  if (hotsOnBars and unit == healUnit) or (unit == "player" and not InCombat()) then Glow.Request() end
end, "player", "target")
ns.OnEvent("PLAYER_DAMAGE_DONE_MODS", Glow.MarkStale)
-- Your casts of a heal over time are remembered on the person they were aimed
-- at, for the rank's duration, since Forever hides the aura in combat. One
-- dispelled or overwritten early stays remembered until its time is up.
ns.OnEvent("UNIT_SPELLCAST_SENT", function(_, unit, name, castID, spellID)
  if unit == "player" then CastSent(name, castID, spellID) end
end, "player")
ns.OnEvent("UNIT_SPELLCAST_SUCCEEDED", function(_, unit, castID, spellID)
  if unit == "player" then CastLanded(castID, spellID) end
end, "player")
-- The mouse moved onto someone. One the game would not name may be someone else now.
ns.OnEvent("UPDATE_MOUSEOVER_UNIT", function()
  if not ns.MouseoverHeals() then return end
  ForgetUnit("mouseover")
  Glow.Request()
end)
-- The key of the game's own mouseover casting, pressed or let go.
ns.OnEvent("MODIFIER_STATE_CHANGED", function()
  if ns.GameMouseover() then Glow.Request() end
end)
-- A target the game would not name may be someone else now.
ns.OnEvent("PLAYER_TARGET_CHANGED", function()
  ForgetUnit("target")
  Glow.Request() -- again, in case the update asked for above ran first
end)
