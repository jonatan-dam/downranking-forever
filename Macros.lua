-- One macro per chosen spell, so one button casts the rank you pick with a
-- modifier key:
--   no modifier  the best rank for mana
--   Shift        the best rank per second (HPS or DPS)
--   Alt          heals: the smallest rank worth a slot, for topping up;
--                damage: rank 1, for its effect (a rank 1 Frostbolt still slows)
-- The addon rewrites the macros when your ranks, level, talents or gear
-- change. The game only allows that out of combat, so a change in combat
-- waits for the end of the fight. The macros are per character and named
-- "DR <spell>". On with /dr helper macro or both.
local _, ns = ...

local Macros = {}
ns.Macros = Macros

local ICON = 134400   -- the question mark: with #showtooltip the game shows the spell being cast
local MAX_BODY = 255  -- the game's limit for macro text
local MAX_NAME = 16
local pending = false -- an update waits for the end of combat
local requested = false

---------------------------------------------------------------------------
-- Text
---------------------------------------------------------------------------

-- Cuts a string to at most n bytes without splitting a UTF-8 character.
local function Cut(text, n)
  if #text <= n then return text end
  while n > 0 do
    local nextByte = text:byte(n + 1)
    if not nextByte or nextByte < 0x80 or nextByte >= 0xC0 then break end
    n = n - 1
  end
  return text:sub(1, n)
end

-- "DR Healing Wave"; a long name shortens to its initials ("DR LHW").
function Macros.Name(spell)
  local spellName = ns.GetSpellName(spell)
  local name = "DR " .. spellName
  if #name <= MAX_NAME then return name end
  if not spellName:find("[\128-\255]") then
    local initials = ""
    for word in spellName:gmatch("%w+") do initials = initials .. word:sub(1, 1):upper() end
    if initials ~= "" then return Cut("DR " .. initials, MAX_NAME) end
  end
  return Cut(name, MAX_NAME)
end

-- The ranks the macro casts: plain, shift and alt results (shift and alt may
-- be nil or the same as plain). Nil when no rank is known yet.
function Macros.Choices(spell, analysis)
  local plain, shift = analysis.best, analysis.fastest
  if not plain then return nil end
  local alt
  if spell.kind == "damage" then
    local first = analysis.results[1]
    if first and first.available then alt = first end
  else
    for _, res in ipairs(analysis.results) do
      if res.available and res.verdict ~= "drop" then
        alt = res
        break
      end
    end
  end
  return plain, shift, alt
end

local function CastText(spell, res)
  return ("%s(%s)"):format(ns.GetSpellName(spell), ns.RankLabel(res.rank))
end

function Macros.Body(spell, analysis)
  local plain, shift, alt = Macros.Choices(spell, analysis)
  if not plain then return nil end
  local clauses = {}
  if shift and shift ~= plain then
    clauses[#clauses + 1] = "[mod:shift] " .. CastText(spell, shift)
  end
  if alt and alt ~= plain and alt ~= shift then
    clauses[#clauses + 1] = "[mod:alt] " .. CastText(spell, alt)
  end
  clauses[#clauses + 1] = CastText(spell, plain)
  local body = "#showtooltip\n/cast " .. table.concat(clauses, "; ")
  if #body > MAX_BODY then body = "#showtooltip\n/cast " .. CastText(spell, plain) end
  return body
end

-- "no modifier Rank 7, Shift Rank 10, Alt Rank 1", for chat and the window.
function Macros.Summary(spell, analysis)
  local plain, shift, alt = Macros.Choices(spell, analysis)
  if not plain then return nil end
  local parts = { "no modifier " .. ns.RankLabel(plain.rank) }
  if shift and shift ~= plain then parts[#parts + 1] = "Shift " .. ns.RankLabel(shift.rank) end
  if alt and alt ~= plain and alt ~= shift then parts[#parts + 1] = "Alt " .. ns.RankLabel(alt.rank) end
  return table.concat(parts, ", ")
end

---------------------------------------------------------------------------
-- The game's macros
---------------------------------------------------------------------------

local function MacroIndex(name)
  if not GetMacroIndexByName then return 0 end
  local ok, index = pcall(GetMacroIndexByName, name)
  return ok and type(index) == "number" and index or 0
end

-- Editing is allowed out of combat, and not while the macro window is open:
-- an edit there would throw away what you are typing. A skipped update runs
-- when the window closes or combat ends.
local hookedMacroFrame = false
local function CanEdit()
  if InCombatLockdown() then return false end
  if MacroFrame and MacroFrame.IsVisible and MacroFrame:IsVisible() then
    if not hookedMacroFrame and MacroFrame.HookScript then
      hookedMacroFrame = true
      MacroFrame:HookScript("OnHide", function()
        if pending then Macros.Request() end
      end)
    end
    return false
  end
  return true
end

local function OwnSpell(key)
  for _, spell in ipairs(ns.Spells[ns.playerClass or ""] or {}) do
    if spell.key == key then return spell end
  end
end

local function MaxCharacterMacros()
  return MAX_CHARACTER_MACROS
    or (Constants and Constants.MacroConsts and Constants.MacroConsts.MAX_CHARACTER_MACROS)
    or 18
end

-- Rewrites one macro if its ranks changed. Returns "ok", "missing" (the
-- macro was deleted) or "none" (no rank of the spell is known).
local function UpdateOne(spell)
  local body = Macros.Body(spell, ns.AnalyzeForPlayer(spell))
  if not body then return "none" end
  local name = Macros.Name(spell)
  local index = MacroIndex(name)
  if index == 0 then return "missing" end
  local ok, _, icon, current = pcall(GetMacroInfo, index)
  if ok and current and current:gsub("%s+$", "") == body then return "ok" end
  pcall(EditMacro, index, name, (ok and icon) or ICON, body)
  return "ok"
end

function Macros.UpdateAll()
  requested = false
  local char = ns.charDB
  if not char or not ns.HelperOn("macro") or not ns.playerClass then return end
  if not CanEdit() then
    pending = true
    return
  end
  pending = false
  for key in pairs(char.macros) do
    local spell = OwnSpell(key)
    if spell and UpdateOne(spell) == "missing" then
      -- You deleted it: do not make it again behind your back.
      char.macros[key] = nil
      ns.Print(("the macro %s was deleted, so it is no longer kept up to date. /dr macro %s makes it again.")
        :format(Macros.Name(spell), ns.GetSpellName(spell):lower()))
    end
  end
end

-- Updates once after a burst of events.
function Macros.Request()
  if requested then return end
  requested = true
  C_Timer.After(1, Macros.UpdateAll)
end

function Macros.IsKept(spell)
  return ns.charDB ~= nil and ns.charDB.macros[spell.key] == true
end

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

function Macros.Create(spell)
  if spell.class ~= ns.playerClass then
    ns.Print(("%s is not a spell of your class."):format(ns.GetSpellName(spell)))
    return
  end
  if InCombatLockdown() then
    ns.Print("macros can only be made out of combat.")
    return
  end
  local analysis = ns.AnalyzeForPlayer(spell)
  local body = Macros.Body(spell, analysis)
  if not body then
    ns.Print(("you know no rank of %s yet."):format(ns.GetSpellName(spell)))
    return
  end

  local name = Macros.Name(spell)
  local index = MacroIndex(name)
  if index == 0 then
    local okCount, _, perCharacter = pcall(GetNumMacros)
    local max = MaxCharacterMacros()
    if okCount and type(perCharacter) == "number" and perCharacter >= max then
      ns.Print(("your character macros are full (%d of %d). Delete one, then try again."):format(perCharacter, max))
      return
    end
    local ok, result = pcall(CreateMacro, name, ICON, body, true)
    if not ok or type(result) ~= "number" or result == 0 then
      ns.Print("the game did not make the macro: " .. tostring(result))
      return
    end
    index = result
  else
    UpdateOne(spell)
  end

  ns.charDB.macros[spell.key] = true
  if not ns.HelperOn("macro") then
    ns.SetHelper(ns.db.helper == "glow" and "both" or "macro")
    ns.Print("helper: " .. ns.db.helper .. ", so the macro stays up to date.")
  end
  ns.Print(("made %s: %s. It is kept up to date as you level and change gear."):format(
    name, Macros.Summary(spell, analysis)))
  -- On the cursor, ready to drop on an action bar.
  if PickupMacro and pcall(PickupMacro, index) then
    DEFAULT_CHAT_FRAME:AddMessage("  It is on your cursor: drop it on an action bar.")
  end
  ns.UI.Refresh()
end

function Macros.Remove(spell)
  local name = Macros.Name(spell)
  local kept = Macros.IsKept(spell)
  if ns.charDB then ns.charDB.macros[spell.key] = nil end
  local index = MacroIndex(name)
  if index == 0 then
    ns.Print(kept and ("%s is no longer kept up to date."):format(name) or ("there is no macro %s."):format(name))
  elseif InCombatLockdown() then
    ns.Print(("%s is no longer kept up to date. Delete it out of combat, or with /macro."):format(name))
  elseif pcall(DeleteMacro, index) then
    ns.Print(("deleted the macro %s."):format(name))
  end
  ns.UI.Refresh()
end

function Macros.List()
  local any = false
  for key in pairs(ns.charDB and ns.charDB.macros or {}) do
    local spell = OwnSpell(key)
    if spell then
      if not any then ns.Print("macros kept up to date:") end
      any = true
      DEFAULT_CHAT_FRAME:AddMessage(("  %s: %s"):format(Macros.Name(spell),
        Macros.Summary(spell, ns.AnalyzeForPlayer(spell)) or "no rank known yet"))
    end
  end
  if not any then ns.Print("no macros yet. /dr macro <spell> makes one, e.g. /dr macro healing wave.") end
end

function Macros.StatusText()
  local count = 0
  for _ in pairs(ns.charDB and ns.charDB.macros or {}) do count = count + 1 end
  local state = ns.HelperOn("macro") and "on" or "off"
  return ("Macros: %s. %d kept up to date%s."):format(state, count,
    pending and ", waiting for the end of combat" or "")
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

ns.OnEvent("PLAYER_LOGIN", Macros.Request)
ns.OnEvent("PLAYER_REGEN_ENABLED", function()
  if pending then Macros.Request() end
end)
for _, event in ipairs({
  "SPELLS_CHANGED", "PLAYER_EQUIPMENT_CHANGED", "CHARACTER_POINTS_CHANGED", "SPELL_DATA_LOAD_RESULT",
}) do
  ns.OnEvent(event, Macros.Request)
end
ns.OnEvent("PLAYER_LEVEL_UP", function()
  C_Timer.After(1.5, Macros.Request) -- after the spellbook catches up
end)
