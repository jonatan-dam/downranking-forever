-- One macro per chosen spell, so one button casts the rank you pick with a
-- modifier key:
--   no modifier  the best rank for mana
--   Shift        the best rank per second (HPS or DPS)
--   Ctrl         heals: the smallest rank worth a slot, for topping up;
--                damage: rank 1, for its effect (a rank 1 Frostbolt still slows)
-- Ctrl rather than Alt, because Alt is the game's self-cast key.
-- With /dr mouseover on, a heal goes to the friend under your mouse first.
-- The addon rewrites the macros when your ranks, level, talents or gear
-- change, and only names ranks you have trained. The game allows that only
-- out of combat, and the addon also waits while the macro window is open, so
-- a change can wait for the end of a fight. The macros are per character and
-- named "DR <spell>". They are kept up to date while /dr helper is macro or both.
local _, ns = ...

local Macros = {}
ns.Macros = Macros

local ICON = 134400   -- the question mark: with #showtooltip the game shows the spell being cast
local MAX_BODY = 255  -- the game's limit for macro text
local MAX_NAME = 16   -- and for macro names
local pending = false -- an update waits for the end of combat or for the macro window to close
local requested = false
local watchingMacroWindow = false

---------------------------------------------------------------------------
-- Names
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

local function Trim(text)
  return (text:gsub("%s+$", ""))
end

-- The kept macros: [spell key] = macro name.
local function Kept()
  return ns.charDB and ns.charDB.macros or {}
end

-- The name a new macro for this spell gets: "DR Healing Wave". A long
-- English name shortens to its initials ("DR LHW"); others are cut to fit.
function Macros.Name(spell)
  local spellName = ns.GetSpellName(spell)
  local name = "DR " .. spellName
  if #name <= MAX_NAME then return name end
  if not spellName:find("[\128-\255]") then
    local initials = ""
    for word in spellName:gmatch("%w+") do initials = initials .. word:sub(1, 1):upper() end
    if initials ~= "" then return Trim(Cut("DR " .. initials, MAX_NAME)) end
  end
  return Trim(Cut(name, MAX_NAME))
end

-- A name no other kept macro uses. Cut names can clash: "Слово Тьмы: Боль"
-- and "Слово Тьмы: Смерть" both cut to "DR Слово Т". A clash gets a digit.
function Macros.NameFor(spell)
  local kept = Kept()[spell.key]
  if kept then return kept end
  local taken = {}
  for key, name in pairs(Kept()) do
    if key ~= spell.key then taken[name] = true end
  end
  local name = Macros.Name(spell)
  if not taken[name] then return name end
  for digit = 2, 9 do
    local candidate = Trim(Cut(name, MAX_NAME - 1)) .. digit
    if not taken[candidate] then return candidate end
  end
end

---------------------------------------------------------------------------
-- Text
---------------------------------------------------------------------------

-- Your ranks as you are now, counting trained ranks only: a macro must
-- never name a rank you cannot cast, whatever /dr mode says.
function Macros.Analyze(spell)
  local level = UnitLevel("player")
  return ns.AnalyzeSpell(spell, level, ns.GetPlayerPower(spell), ns.IsRankKnown, ns.Evaluator(spell, level))
end

-- The ranks the macro casts: plain, shift and ctrl results (shift and ctrl
-- may be nil or the same as plain). Nil when no rank is trained yet.
function Macros.Choices(spell, analysis)
  local plain, shift = analysis.best, analysis.fastest
  if not plain then return nil end
  local ctrl
  if spell.kind == "damage" then
    local first = analysis.results[1]
    if first and first.available then ctrl = first end
  else
    for _, res in ipairs(analysis.results) do
      if res.available and res.verdict ~= "drop" then
        ctrl = res
        break
      end
    end
  end
  return plain, shift, ctrl
end

local function CastText(spell, res)
  return ("%s(%s)"):format(ns.GetSpellName(spell), ns.RankLabel(res.rank))
end

-- The macro's text. With mouseover healing on, each clause of a heal first
-- tries the living friend under your mouse, then casts as it would without.
-- Text over the game's limit drops the Ctrl clause, then Shift's, then the
-- mouseover.
function Macros.Body(spell, analysis)
  local plain, shift, ctrl = Macros.Choices(spell, analysis)
  if not plain then return nil end
  if shift == plain then shift = nil end
  if ctrl == plain or ctrl == shift then ctrl = nil end
  local over = ns.db.mouseover and spell.kind ~= "damage"

  local function build(withShift, withCtrl, withOver)
    local clauses = {}
    local function add(modifier, res)
      local conditions = modifier and ("[" .. modifier .. "] ") or ""
      if withOver then
        conditions = modifier and ("[%s,@mouseover,help,nodead][%s] "):format(modifier, modifier)
          or "[@mouseover,help,nodead][] "
      end
      clauses[#clauses + 1] = conditions .. CastText(spell, res)
    end
    if withShift then add("mod:shift", shift) end
    if withCtrl then add("mod:ctrl", ctrl) end
    add(nil, plain)
    return "#showtooltip\n/cast " .. table.concat(clauses, "; ")
  end

  local body = build(shift, ctrl, over)
  if #body > MAX_BODY then body = build(shift, nil, over) end
  if #body > MAX_BODY then body = build(nil, nil, over) end
  if #body > MAX_BODY then body = build(nil, nil, nil) end
  return body
end

-- "no modifier Rank 7, Shift Rank 10, Ctrl Rank 1", for chat and the window.
function Macros.Summary(spell, analysis)
  local plain, shift, ctrl = Macros.Choices(spell, analysis)
  if not plain then return nil end
  local parts = { "no modifier " .. ns.RankLabel(plain.rank) }
  if shift and shift ~= plain then parts[#parts + 1] = "Shift " .. ns.RankLabel(shift.rank) end
  if ctrl and ctrl ~= plain and ctrl ~= shift then parts[#parts + 1] = "Ctrl " .. ns.RankLabel(ctrl.rank) end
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

local function MacroWindowOpen()
  return MacroFrame ~= nil and MacroFrame.IsVisible ~= nil and MacroFrame:IsVisible()
end

-- Why macros cannot be changed now: "combat", or "window" while the macro
-- window is open (making, editing or deleting a macro there would lose what
-- you are typing). Nil when they can. A skipped update runs when the window
-- closes or combat ends.
local function Blocked()
  if InCombatLockdown() then return "combat" end
  if MacroWindowOpen() then
    if not watchingMacroWindow and MacroFrame.HookScript then
      watchingMacroWindow = true
      MacroFrame:HookScript("OnHide", function()
        if pending then Macros.Request() end
      end)
    end
    return "window"
  end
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
-- macro was deleted) or "none" (no rank of the spell is trained).
local function UpdateOne(spell, name)
  local body = Macros.Body(spell, Macros.Analyze(spell))
  if not body then return "none" end
  local index = MacroIndex(name)
  if index == 0 then return "missing" end
  local ok, _, icon, current = pcall(GetMacroInfo, index)
  if ok and type(current) == "string" and Trim(current) == body then return "ok" end
  pcall(EditMacro, index, name, (ok and icon) or ICON, body)
  return "ok"
end

-- True once the game reports any macro. Right after login the client may
-- not have loaded them, and every kept macro would then look deleted.
local function MacrosLoaded()
  local ok, account, character = pcall(GetNumMacros)
  return ok and ((tonumber(account) or 0) + (tonumber(character) or 0)) > 0
end

function Macros.UpdateAll()
  requested = false
  local char = ns.charDB
  if not char or not ns.HelperOn("macro") or not ns.playerClass then return end
  if Blocked() then
    pending = true
    return
  end
  pending = false
  local loaded = MacrosLoaded()
  for key, name in pairs(char.macros) do
    local spell = OwnSpell(key)
    if spell and UpdateOne(spell, name) == "missing" and loaded then
      -- You deleted it: do not make it again behind your back.
      char.macros[key] = nil
      ns.Print(("the macro %s was deleted, so it is no longer kept up to date. /dr macro %s makes it again.")
        :format(name, ns.GetSpellName(spell):lower()))
    end
  end
end

-- An early test version saved true instead of the macro's name.
local function UpgradeSaved()
  local char = ns.charDB
  if not char then return end
  for key, name in pairs(char.macros) do
    if name == true then
      local spell = OwnSpell(key)
      char.macros[key] = spell and Macros.Name(spell) or nil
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
  return Kept()[spell.key] ~= nil
end

function Macros.CountKept()
  local count = 0
  for _ in pairs(Kept()) do count = count + 1 end
  return count
end

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

local function PrintBlocked(blocked)
  if blocked == "combat" then
    ns.Print("macros can only be changed out of combat.")
  else
    ns.Print("close the macro window first: changing macros while it is open would lose what you are typing.")
  end
end

function Macros.Create(spell)
  if spell.class ~= ns.playerClass then
    ns.Print(("%s is not a spell of your class."):format(ns.GetSpellName(spell)))
    return
  end
  local blocked = Blocked()
  if blocked then
    PrintBlocked(blocked)
    return
  end
  local analysis = Macros.Analyze(spell)
  local body = Macros.Body(spell, analysis)
  if not body then
    ns.Print(("you have not trained a rank of %s yet."):format(ns.GetSpellName(spell)))
    return
  end
  local name = Macros.NameFor(spell)
  if not name then
    ns.Print(("no free macro name for %s."):format(ns.GetSpellName(spell)))
    return
  end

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
    UpdateOne(spell, name)
  end

  ns.charDB.macros[spell.key] = name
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
  local blocked = Blocked()
  if blocked == "window" then
    PrintBlocked(blocked)
    return
  end
  local kept = Kept()[spell.key]
  local name = kept or Macros.Name(spell)
  -- Without a macro of its own, this spell's usual name may belong to another
  -- spell's macro (cut names can clash): never delete that one.
  if not kept then
    for key, other in pairs(Kept()) do
      if other == name and key ~= spell.key then
        ns.Print(("there is no macro for %s."):format(ns.GetSpellName(spell)))
        return
      end
    end
  end
  if ns.charDB then ns.charDB.macros[spell.key] = nil end
  local index = MacroIndex(name)
  if index == 0 then
    ns.Print(kept and ("%s is no longer kept up to date."):format(name) or ("there is no macro %s."):format(name))
  elseif blocked == "combat" then
    ns.Print(("%s is no longer kept up to date. Delete it out of combat, or with /macro."):format(name))
  elseif pcall(DeleteMacro, index) then
    ns.Print(("deleted the macro %s."):format(name))
  end
  ns.UI.Refresh()
end

function Macros.List()
  local any = false
  for key, name in pairs(Kept()) do
    local spell = OwnSpell(key)
    if spell then
      if not any then
        ns.Print(ns.HelperOn("macro") and "macros kept up to date:"
          or "your macros (not updated while macros are off: /dr helper macro or both):")
      end
      any = true
      DEFAULT_CHAT_FRAME:AddMessage(("  %s: %s"):format(name,
        Macros.Summary(spell, Macros.Analyze(spell)) or "no rank trained yet"))
    end
  end
  if not any then ns.Print("no macros yet. /dr macro <spell> makes one, e.g. /dr macro healing wave.") end
end

function Macros.StatusText()
  local count = Macros.CountKept()
  if not ns.HelperOn("macro") then
    return ("Macros: off. %d made, not updated while macros are off."):format(count)
  end
  return ("Macros: on. %d kept up to date%s."):format(count,
    pending and ", an update waits for the end of combat or for the macro window to close" or "")
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

ns.OnEvent("PLAYER_LOGIN", function()
  UpgradeSaved()
  Macros.Request()
end)
-- Macros loading after login, or changed in the macro window.
ns.OnEvent("UPDATE_MACROS", Macros.Request)
ns.OnEvent("PLAYER_REGEN_ENABLED", function()
  if pending then Macros.Request() end
end)
for _, event in ipairs({ "SPELLS_CHANGED", "PLAYER_EQUIPMENT_CHANGED", "CHARACTER_POINTS_CHANGED" }) do
  ns.OnEvent(event, Macros.Request)
end
ns.OnEvent("SPELL_DATA_LOAD_RESULT", function(_, spellID)
  if ns.BySpellID[spellID] then Macros.Request() end
end)
ns.OnEvent("PLAYER_LEVEL_UP", function()
  C_Timer.After(1.5, Macros.Request) -- after the spellbook catches up
end)
