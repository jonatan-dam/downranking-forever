-- Lights up the action button to press. For each direct heal on your default
-- action bars, it lights the cheapest of the ranks you placed there whose
-- direct heal covers what the unit you would heal is missing. When no rank
-- on your bars covers it, it lights the biggest one. This only shows
-- information: you still press the button, which is all an addon may do.
-- On with /dr helper glow or both.
local _, ns = ...

local Glow = {}
ns.Glow = Glow

-- The default Blizzard action bars, 12 buttons each.
local BAR_PREFIXES = {
  "ActionButton", "MultiBarBottomLeftButton", "MultiBarBottomRightButton",
  "MultiBarRightButton", "MultiBarLeftButton", "MultiBar5Button", "MultiBar6Button",
  "MultiBar7Button", "BonusActionButton",
}

local BORDER = "Interface\\Buttons\\UI-ActionButton-Border"
local CACHE_SECONDS = 5 -- spell power buffs come and go; analyses refresh at least this often

local buttons = {}  -- action buttons found
local overlays = {} -- [button] = overlay frame
local lit = {}      -- [button] = true while lit
local cache, cacheTime = {}, nil
local pending = false
local lastCounts = { heals = 0, lit = 0 }
local lastReason = nil  -- why nothing is missing, from ns.HealTarget ("hidden", "full", ...)
local reportedError = false

---------------------------------------------------------------------------
-- Buttons
---------------------------------------------------------------------------

local function TryNumber(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, value = pcall(fn, ...)
  value = ok and tonumber(value) or nil
  if value and value > 0 then return value end
end

-- The action slot a button shows now, bar pages and stances included.
local function ButtonSlot(button)
  local slot = tonumber(button.action)
  if slot and slot > 0 then return slot end
  return TryNumber(button.GetPagedID, button)
    or TryNumber(ActionButton_GetPagedID, button)
    or TryNumber(button.GetAttribute, button, "action")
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
end

-- A pulsing border over the button. Made out of combat only: in combat the
-- addon just shows and hides overlays it already has.
local function Overlay(button)
  local overlay = overlays[button]
  if overlay or InCombatLockdown() then return overlay end

  overlay = CreateFrame("Frame", nil, button)
  overlay:SetAllPoints(button)
  overlay:SetFrameLevel((button:GetFrameLevel() or 0) + 5)
  local size = button:GetWidth()
  if not size or size <= 0 then size = 36 end
  local border = overlay:CreateTexture(nil, "OVERLAY")
  border:SetTexture(BORDER)
  border:SetBlendMode("ADD")
  border:SetVertexColor(0.3, 1, 0.45)
  border:SetSize(size * 1.75, size * 1.75)
  border:SetPoint("CENTER")
  overlay:Hide()

  local pulse = overlay.CreateAnimationGroup and overlay:CreateAnimationGroup()
  if pulse then
    local fade = pulse:CreateAnimation("Alpha")
    if fade then
      fade:SetFromAlpha(1)
      fade:SetToAlpha(0.35)
      fade:SetDuration(0.6)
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

local function SetLit(button, on)
  local overlay = on and Overlay(button) or overlays[button]
  if not overlay then return false end
  if on and not overlay:IsShown() then
    overlay:Show()
    if overlay.pulse then overlay.pulse:Play() end
  elseif not on and overlay:IsShown() then
    if overlay.pulse then overlay.pulse:Stop() end
    overlay:Hide()
  end
  return true
end

local function ClearAll()
  for button in pairs(lit) do SetLit(button, false) end
  wipe(lit)
end

---------------------------------------------------------------------------
-- Choosing the rank
---------------------------------------------------------------------------

local function Analysis(spell)
  local now = GetTime and GetTime() or 0
  if not cacheTime or now - cacheTime > CACHE_SECONDS then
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

-- Your heal ranks on visible buttons: { [spell] = { [rank] = { button, ... } } }.
local function HealsOnBars()
  local found, count = {}, 0
  for _, button in ipairs(buttons) do
    local slot = button:IsVisible() and ButtonSlot(button)
    local spellID = slot and ns.ActionSpellID(slot)
    local rank = spellID and ns.BySpellID[spellID]
    if rank and rank.spell.kind == "heal" and rank.spell.class == ns.playerClass then
      local byRank = found[rank.spell] or {}
      found[rank.spell] = byRank
      if not byRank[rank] then
        byRank[rank] = {}
        count = count + 1
      end
      table.insert(byRank[rank], button)
    end
  end
  return found, count
end

-- Of the ranks you placed, the cheapest whose direct heal covers `missing`,
-- else the one with the biggest direct heal. Heals over time are left out:
-- they cover nothing right away.
function Glow.Pick(analysis, ranks, missing)
  local pick, biggest
  for rank in pairs(ranks) do
    local res = analysis.results[rank.index]
    if res and res.available and res.instantLow then
      local cover = ns.CoverAmount(res)
      if cover >= missing and (not pick or res.mana < pick.mana
          or (res.mana == pick.mana and rank.rank < pick.rank.rank)) then
        pick = res
      end
      if not biggest or cover > ns.CoverAmount(biggest) then biggest = res end
    end
  end
  return pick or biggest
end

local function ResetStatus()
  lastReason = nil
  lastCounts.heals, lastCounts.lit = 0, 0
end

local function UpdateNow()
  if not ns.db or not ns.HelperOn("glow") or not ns.playerClass then
    ClearAll()
    ResetStatus()
    -- The status still tells what is on your bars.
    if ns.playerClass then lastCounts.heals = select(2, HealsOnBars()) end
    return
  end

  local heals, count = HealsOnBars()
  local _, missing, reason = ns.HealTarget()
  lastReason = reason
  local want = {}
  if missing then
    for spell, ranks in pairs(heals) do
      local pick = Glow.Pick(Analysis(spell), ranks, missing)
      if pick then
        for _, button in ipairs(ranks[pick.rank]) do want[button] = true end
      end
    end
  end

  for button in pairs(lit) do
    if not want[button] then
      SetLit(button, false)
      lit[button] = nil
    end
  end
  local litCount = 0
  for button in pairs(want) do
    if SetLit(button, true) then
      lit[button] = true
      litCount = litCount + 1
    end
  end
  lastCounts.heals, lastCounts.lit = count, litCount
end

-- Runs often in combat. An error clears the glow and is reported once, not
-- with every health change; the next update tries again.
function Glow.Update()
  pending = false
  local ok, err = pcall(UpdateNow)
  if not ok then
    pcall(ClearAll)
    ResetStatus()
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
function Glow.MarkStale()
  cacheTime = nil
end

-- Whether a button is lit now (used by the tests).
function Glow.IsLit(button)
  return lit[button] == true
end

function Glow.StatusText()
  local state = ns.HelperOn("glow") and "on" or "off"
  local text = ("Glow: %s. %d default action buttons found, %d heal ranks on them, %d lit now."):format(
    state, #buttons, lastCounts.heals, lastCounts.lit)
  if lastReason == "hidden" then
    text = text .. " The game hides that health from addons right now, so nothing can be lit."
  end
  return text
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local function Rescan()
  FindButtons()
  PrepareOverlays()
  Glow.Request()
end

ns.OnEvent("PLAYER_LOGIN", Rescan)
ns.OnEvent("PLAYER_REGEN_ENABLED", Rescan) -- bars changed in combat get overlays now

for _, event in ipairs({
  "PLAYER_TARGET_CHANGED", "GROUP_ROSTER_UPDATE", "ACTIONBAR_SLOT_CHANGED", "ACTIONBAR_PAGE_CHANGED",
  "UPDATE_BONUS_ACTIONBAR", "UPDATE_SHAPESHIFT_FORM", "UPDATE_MACROS",
}) do
  ns.OnEvent(event, Glow.Request)
end
-- Health of you and your target. On clients that send unit events for every
-- unit, the rest are ignored.
local function OnHealth(_, unit)
  if unit == "target" or unit == "player" then Glow.Request() end
end
ns.OnEvent("UNIT_HEALTH", OnHealth, "target", "player")
ns.OnEvent("UNIT_MAXHEALTH", OnHealth, "target", "player")

-- What a rank heals for changes with these.
ns.OnEvent("SPELLS_CHANGED", Glow.Invalidate)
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
