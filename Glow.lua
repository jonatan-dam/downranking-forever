-- Lights up the action button to press. For each direct heal on your action
-- bars (the default ones, or those of a LibActionButton bar addon such as
-- Bartender4), it lights the cheapest of the ranks you placed there whose
-- direct heal covers what the unit you would heal is missing. When no rank
-- on your bars covers it, it lights the biggest one. This only shows
-- information: you still press the button, which is all an addon may do.
-- On with /dr helper glow or both.
--
-- Two ways to light it:
--   direct  where the game lets addons read health, the addon picks the rank
--   curves  Forever hides current health from addons, even out of combat.
--           There the addon works out, for each rank on your bars, the range
--           of health percent in which that rank is the one to cast (it can:
--           maximum health stays readable). It gives the game a step curve
--           per button, 1 in that range and 0 outside, and the game turns
--           the hidden health into each button's brightness. The addon never
--           learns the health or which button shines. Forever addons such as
--           HealerTrafficLight and ThreatPlates work the same way.
local _, ns = ...

local Glow = {}
ns.Glow = Glow

-- The default Blizzard action bars, 12 buttons each.
local BAR_PREFIXES = {
  "ActionButton", "MultiBarBottomLeftButton", "MultiBarBottomRightButton",
  "MultiBarRightButton", "MultiBarLeftButton", "MultiBar5Button", "MultiBar6Button",
  "MultiBar7Button", "BonusActionButton",
}

local BORDER = "Interface\\Buttons\\UI-ActionButton-Border"   -- a ring around the button
local SHINE = "Interface\\Buttons\\ButtonHilight-Square"      -- the white hover shine over the icon
local CACHE_SECONDS = 5 -- spell power buffs come and go; analyses refresh at least this often

local buttons = {}  -- action buttons found
local sources = { default = 0, library = 0 } -- how many are the game's, and from bar addons
local rescanPending = false
local overlays = {} -- [button] = overlay frame
local lit = {}      -- [button] = true while its overlay shows (directly lit, or brightness set by a curve)
local cache, cacheTime = {}, nil
local curves = {}   -- [key] = curve, kept while the session lasts (see CurveFor)
local pending = false
local lastCounts = { heals = 0, lit = 0, curved = 0 }
local lastReason = nil  -- why nothing is missing, from ns.HealTarget ("hidden", "full", ...)
local reportedError = false
-- What the last update decided, and what the game refused since login, for
-- /dr helper and /dr health.
local diag = {
  mode = "off", unit = "-", reason = "-", maxHealth = "-", combat = "-",
  curveRefusals = 0, alphaRefusals = 0, noOverlay = 0, lastRefusal = nil, lastError = nil,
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

-- A strong white pulse over the button: a doubled white ring around it and a
-- white shine over the icon, all added light. Made out of combat only: in
-- combat the addon just shows and hides overlays it already has.
-- The overlay's own alpha belongs to the curves (on or off); the pulse runs
-- on an inner frame, so the two multiply instead of fighting.
local function Overlay(button)
  local overlay = overlays[button]
  if overlay or InCombatLockdown() then return overlay end

  overlay = CreateFrame("Frame", nil, button)
  overlay:SetAllPoints(button)
  overlay:SetFrameLevel((button:GetFrameLevel() or 0) + 5)
  local pulseFrame = CreateFrame("Frame", nil, overlay)
  pulseFrame:SetAllPoints(overlay)

  local size = button:GetWidth()
  if not size or size <= 0 then size = 36 end
  for _ = 1, 2 do -- two layers of added light make the ring brighter
    local ring = pulseFrame:CreateTexture(nil, "OVERLAY")
    ring:SetTexture(BORDER)
    ring:SetBlendMode("ADD")
    ring:SetVertexColor(1, 1, 1)
    ring:SetSize(size * 1.8, size * 1.8)
    ring:SetPoint("CENTER")
  end
  local shine = pulseFrame:CreateTexture(nil, "OVERLAY")
  shine:SetTexture(SHINE)
  shine:SetBlendMode("ADD")
  shine:SetVertexColor(1, 1, 1)
  shine:SetAllPoints(pulseFrame)
  overlay:Hide()

  local pulse = pulseFrame.CreateAnimationGroup and pulseFrame:CreateAnimationGroup()
  if pulse then
    local fade = pulse:CreateAnimation("Alpha")
    if fade then
      fade:SetFromAlpha(1)
      fade:SetToAlpha(0.15)
      fade:SetDuration(0.5)
      pulse:SetLooping("BOUNCE")
      overlay.pulse = pulse
    end
  end

  overlays[button] = overlay
  return overlay
end

local function PrepareOverlays()
  if InCombatLockdown() then return end
  for _, button in ipairs(buttons) do Overlay(button) end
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

local function ClearAll()
  for button in pairs(lit) do SetGlow(button, false) end
  wipe(lit)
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

-- The ranks you placed that can be picked: trained, with a direct heal.
-- Heals over time are left out: they cover nothing right away.
local function Candidates(analysis, ranks)
  local list = {}
  for rank in pairs(ranks) do
    local res = analysis.results[rank.index]
    if res and res.available and res.instantLow then list[#list + 1] = res end
  end
  return list
end

local function Cheaper(a, b)
  return a.mana < b.mana or (a.mana == b.mana and a.rank.rank < b.rank.rank)
end

-- Of the ranks you placed, the cheapest whose direct heal covers `missing`,
-- else the one with the biggest direct heal.
function Glow.Pick(analysis, ranks, missing)
  local pick, biggest
  for _, res in ipairs(Candidates(analysis, ranks)) do
    local cover = ns.CoverAmount(res)
    if cover >= missing and (not pick or Cheaper(res, pick)) then pick = res end
    if not biggest or cover > ns.CoverAmount(biggest) then biggest = res end
  end
  return pick or biggest
end

-- The same choice as Glow.Pick for every amount missing at once, as health
-- percent bands for a unit with maxHealth: { [res] = { {from, to}, ... } },
-- `from` included, `to` not. A rank whose heal is h covers what is missing
-- while health is at least 1 - h / maxHealth. Nothing is picked at full health.
function Glow.Bands(list, maxHealth)
  local covers = {}
  for _, res in ipairs(list) do covers[#covers + 1] = ns.CoverAmount(res) end
  table.sort(covers)
  local steps = {}
  for _, cover in ipairs(covers) do
    if cover > 0 and cover ~= steps[#steps] then steps[#steps + 1] = cover end
  end

  -- Health and heals are whole numbers. Each edge sits half a health point
  -- below the health where a rank just covers what is missing, so rounding
  -- in the game's percent cannot move an exact match to a bigger rank.
  local full = (maxHealth - 0.5) / maxHealth
  local bands = {}
  local function add(res, from, to)
    from, to = math.max(0, from), math.min(full, to)
    if res and to > from then
      bands[res] = bands[res] or {}
      table.insert(bands[res], { from, to })
    end
  end
  local function percent(missing)
    return missing <= 0 and full or (maxHealth - missing - 0.5) / maxHealth
  end

  -- Missing between two steps: the cheapest rank covering the upper step.
  local low = 0
  for _, high in ipairs(steps) do
    local pick
    for _, res in ipairs(list) do
      if ns.CoverAmount(res) >= high and (not pick or Cheaper(res, pick)) then pick = res end
    end
    add(pick, percent(high), percent(low))
    low = high
  end
  -- Missing more than any rank heals: the biggest.
  local biggest
  for _, res in ipairs(list) do
    if not biggest or ns.CoverAmount(res) > ns.CoverAmount(biggest) then biggest = res end
  end
  add(biggest, 0, percent(low))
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

local function ResetStatus()
  lastReason = nil
  lastCounts.heals, lastCounts.lit, lastCounts.curved = 0, 0, 0
end

local function UpdateNow()
  if not ns.db or not ns.HelperOn("glow") or not ns.playerClass then
    ClearAll()
    ResetStatus() -- the bars are scanned only when /dr helper asks (StatusText)
    return
  end
  -- The bars are scanned in a form too: the slot memory stays current for
  -- when you shift out in a fight, and /dr health counts the ranks.
  local heals, count = HealsOnBars()
  local okCombat, combat = pcall(function() return tostring(InCombatLockdown()) end)
  diag.combat = okCombat and combat or "?"
  if not ns.db.glowInForms and Shapeshifted() then
    ClearAll()
    lastReason, diag.mode = "form", "hidden in a form"
    diag.unit, diag.reason, diag.maxHealth = "-", "form", "-"
    lastCounts.heals, lastCounts.lit, lastCounts.curved = count, 0, 0
    return
  end

  local unit, missing, reason, hiddenUnit, maxHealth = ns.HealTarget()
  lastReason = reason
  diag.unit = tostring(unit or hiddenUnit or "-")
  diag.reason = tostring(reason or "missing")
  diag.maxHealth = tostring(maxHealth or "-")
  diag.mode = missing and "direct" or "none"
  local want, alphas = {}, {} -- buttons to show, and their alpha: 1, or the game's for a curve
  local curved = 0
  if missing then
    for spell, ranks in pairs(heals) do
      local pick = Glow.Pick(Analysis(spell), ranks, missing)
      if pick then
        for _, button in ipairs(ranks[pick.rank]) do want[button], alphas[button] = true, 1 end
      end
    end
  elseif reason == "hidden" and hiddenUnit and maxHealth and maxHealth > 0 and CurvesAvailable() then
    diag.mode = "curves"
    for spell, ranks in pairs(heals) do
      local bands = Glow.Bands(Candidates(Analysis(spell), ranks), maxHealth)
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
  end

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
  lastCounts.heals, lastCounts.lit, lastCounts.curved = count, litCount, curved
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

-- One line on what the glow last decided and what the game refused.
function Glow.DebugText()
  if not ns.HelperOn("glow") then diag.mode = "off" end
  return ("glow: %s, unit %s (%s), max health %s, in combat %s, %d buttons on curves; since login %d curve"
    .. " and %d brightness refusals, %d buttons without an overlay%s%s"):format(
    diag.mode, diag.unit, diag.reason, diag.maxHealth, diag.combat, lastCounts.curved,
    diag.curveRefusals, diag.alphaRefusals, diag.noOverlay,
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
-- Health of you and your target. With curves the game gives each button its
-- brightness at the moment of asking, so every change asks again. On clients
-- that send unit events for every unit, the rest are ignored.
local function OnHealth(_, unit)
  if unit == "target" or unit == "player" then Glow.Request() end
end
ns.OnEvent("UNIT_HEALTH", OnHealth, "target", "player")
ns.OnEvent("UNIT_MAXHEALTH", OnHealth, "target", "player")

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
-- is asked for at once.
ns.OnEvent("UNIT_AURA", function(_, unit)
  if unit ~= "player" then return end
  Glow.MarkStale()
  if not InCombatLockdown() then Glow.Request() end
end, "player")
ns.OnEvent("PLAYER_DAMAGE_DONE_MODS", Glow.MarkStale)
