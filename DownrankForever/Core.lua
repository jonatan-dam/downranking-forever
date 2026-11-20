-- Game-facing glue: saved settings, the player's spellbook and spell power,
-- action bar checks and slash commands.
local ADDON, ns = ...

local DEFAULTS = {
  tooltip = true,     -- add rank advice to spell tooltips
  missing = true,     -- suggest the cheapest rank that covers the target's missing health
  alerts = true,      -- on level up, list fading ranks on your action bars
  rankMode = "known", -- "known": ranks in your spellbook, "level": every rank up to your level
  gameNumbers = true, -- read amounts, mana and cast times from the game when possible
}

ns.SCHOOL_INDEX = { Physical = 1, Holy = 2, Fire = 3, Nature = 4, Frost = 5, Shadow = 6, Arcane = 7 }
ns.MULTI_SCHOOL = { Frostfire = { 3, 5 } }

ns.VERDICT_TEXT = {
  best = "Best per mana",
  keep = "Worth a slot",
  drop = "Less efficient",
  unavailable = "Not trained",
}
ns.VERDICT_COLOR = {
  best = "ffd100",
  keep = "40ff40",
  drop = "9d9d9d",
  unavailable = "666666",
}

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

function ns.Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cffffd100Downrank Forever:|r " .. msg)
end

function ns.Round(x)
  return math.floor(x + 0.5)
end

function ns.Pct(x)
  return ns.Round(x * 100) .. "%"
end

function ns.Color(hex, text)
  return "|cff" .. hex .. text .. "|r"
end

function ns.RankLabel(rank)
  return (RANK or "Rank") .. " " .. rank.rank
end

local nameCache = {}
-- Localized spell name, falling back to the English name from the data.
function ns.GetSpellName(spell)
  local name = nameCache[spell]
  if name then return name end
  local id = spell.ranks[1].id
  if C_Spell and C_Spell.GetSpellName then
    name = C_Spell.GetSpellName(id)
  elseif GetSpellInfo then
    name = GetSpellInfo(id)
  end
  if name and name ~= "" then
    nameCache[spell] = name
    return name
  end
  return spell.name
end

function ns.GetSpellIcon(spell)
  local id = spell.ranks[1].id
  local icon
  if C_Spell and C_Spell.GetSpellTexture then
    icon = C_Spell.GetSpellTexture(id)
  elseif GetSpellTexture then
    icon = GetSpellTexture(id)
  end
  return icon or ("Interface\\Icons\\" .. spell.icon)
end

function ns.ClassLabel(class)
  local names = LOCALIZED_CLASS_NAMES_MALE
  return (names and names[class]) or (class:sub(1, 1) .. class:sub(2):lower())
end

function ns.AmountNoun(spell)
  if spell.kind == "damage" then return "damage" end
  if spell.kind == "absorb" then return "absorb" end
  return "heal"
end

---------------------------------------------------------------------------
-- Spell power
---------------------------------------------------------------------------

-- Spell power that scales this spell: Spell Healing for heals and shields,
-- the school's spell damage for damage spells.
function ns.GetPlayerPower(spell)
  if spell.kind == "damage" then
    if not GetSpellBonusDamage then return 0 end
    local schools = ns.MULTI_SCHOOL[spell.school]
    if schools then
      local best = 0
      for _, school in ipairs(schools) do
        best = math.max(best, GetSpellBonusDamage(school) or 0)
      end
      return best
    end
    return GetSpellBonusDamage(ns.SCHOOL_INDEX[spell.school] or 1) or 0
  end
  return GetSpellBonusHealing and GetSpellBonusHealing() or 0
end

function ns.PowerLabel(spell)
  if spell.kind == "damage" then return spell.school .. " damage" end
  return "Spell Healing"
end

---------------------------------------------------------------------------
-- Known ranks
---------------------------------------------------------------------------

local known = {}  -- [rank] = true
local knownAny = false

local function IsSpellIDKnown(id)
  local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
  if C_SpellBook and bank ~= nil then
    if C_SpellBook.IsSpellKnown and C_SpellBook.IsSpellKnown(id, bank) then return true end
    if C_SpellBook.IsSpellInSpellBook and C_SpellBook.IsSpellInSpellBook(id, bank, false) then return true end
  end
  if IsPlayerSpell and IsPlayerSpell(id) then return true end
  if IsSpellKnown and IsSpellKnown(id) then return true end
  return false
end

-- Trainers require the previous rank, so knowing a rank means knowing every
-- rank below it. This also covers clients that only report the top rank.
function ns.RefreshKnown()
  wipe(known)
  knownAny = false
  local list = ns.playerClass and ns.Spells[ns.playerClass]
  if not list then return end
  for _, spell in ipairs(list) do
    local highest = 0
    for i, rank in ipairs(spell.ranks) do
      if IsSpellIDKnown(rank.id) then highest = i end
    end
    for i = 1, highest do
      known[spell.ranks[i]] = true
      knownAny = true
    end
  end
end

function ns.IsRankKnown(rank)
  return known[rank] == true
end

-- True when availability comes from the player's spellbook rather than level.
function ns.UsesSpellbook(spell, level)
  return spell.class == ns.playerClass
    and level == UnitLevel("player")
    and ns.db and ns.db.rankMode ~= "level"
    and knownAny
end

local function ByLevel(rank, level) return rank.level <= level end
local function BySpellbook(rank) return known[rank] == true end

function ns.Availability(spell, level)
  if ns.UsesSpellbook(spell, level) then return BySpellbook end
  return ByLevel
end

-- Your ranks as you are now, with the game's own numbers where it gives them.
function ns.AnalyzeForPlayer(spell, level)
  level = level or UnitLevel("player")
  return ns.AnalyzeSpell(spell, level, ns.GetPlayerPower(spell), ns.Availability(spell, level),
    ns.Evaluator(spell, level))
end

-- Refreshes the window once after a burst of events (spell data arriving).
local refreshPending = false
function ns.RequestRefresh()
  if refreshPending then return end
  refreshPending = true
  C_Timer.After(0.2, function()
    refreshPending = false
    ns.UI.Refresh()
  end)
end

---------------------------------------------------------------------------
-- Action bar check
---------------------------------------------------------------------------

local function ActionSpellID(slot)
  local actionType, id, subType = GetActionInfo(slot)
  if actionType == "spell" then return id end
  if actionType == "macro" then
    if subType == "spell" then return id end
    if GetMacroSpell then return GetMacroSpell(id) end
  end
end

-- Lists ranks on the action bars that have started to lose their bonus.
function ns.ScanActionBars(level, verbose)
  if not GetActionInfo or not ns.Spells[ns.playerClass or ""] then
    if verbose then ns.Print("No rank data for your class.") end
    return
  end
  level = level or UnitLevel("player")

  local seen, found = {}, {}
  for slot = 1, 180 do
    local spellID = ActionSpellID(slot)
    local rank = spellID and ns.BySpellID[spellID]
    if rank and rank.spell.class == ns.playerClass and not seen[rank] then
      seen[rank] = true
      local spell = rank.spell
      local analysis = ns.AnalyzeForPlayer(spell, level)
      local res = analysis.results[rank.index]
      if res.share < 1 or res.verdict == "drop" then
        found[#found + 1] = { res = res, analysis = analysis }
      end
    end
  end

  if #found == 0 then
    if verbose then ns.Print("Every rank on your action bars keeps its full bonus.") end
    return
  end

  table.sort(found, function(a, b)
    local sa, sb = a.res.rank.spell, b.res.rank.spell
    if sa.name ~= sb.name then return sa.name < sb.name end
    return a.res.rank.rank < b.res.rank.rank
  end)

  ns.Print(("Level %d: ranks on your action bars that lost bonus:"):format(level))
  for _, item in ipairs(found) do
    local res, analysis = item.res, item.analysis
    local rank = res.rank
    local verdict = ns.Color(ns.VERDICT_COLOR[res.verdict], ns.VERDICT_TEXT[res.verdict])
    local line = ("  %s (%s) keeps %s of its bonus: %s."):format(
      ns.GetSpellName(rank.spell), ns.RankLabel(rank), ns.Pct(res.share), verdict)
    if analysis.best and analysis.best ~= res then
      line = line .. (" Best per mana: %s."):format(ns.RankLabel(analysis.best.rank))
    end
    DEFAULT_CHAT_FRAME:AddMessage(line)
  end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

function ns.FindSpellByName(text)
  text = text:lower()
  local function match(spell)
    return ns.GetSpellName(spell):lower() == text
      or spell.name:lower() == text
      or spell.key == text:gsub("%s+", "-")
  end
  local own = ns.Spells[ns.playerClass or ""]
  if own then
    for _, spell in ipairs(own) do
      if match(spell) then return spell end
    end
  end
  for _, list in pairs(ns.Spells) do
    for _, spell in ipairs(list) do
      if match(spell) then return spell end
    end
  end
end

local function OnOff(value)
  return value and "|cff40ff40on|r" or "|cffff4040off|r"
end

local function PrintHelp()
  ns.Print("commands:")
  local lines = {
    "/dr - open the rank table",
    "/dr <spell name> - open the table on that spell, e.g. /dr healing wave",
    "/dr check - list fading ranks on your action bars",
    "/dr tooltip - rank advice in spell tooltips (" .. OnOff(ns.db.tooltip) .. ")",
    "/dr missing - suggest a rank for your target's missing health (" .. OnOff(ns.db.missing) .. ")",
    "/dr alerts - fading-rank check on level up (" .. OnOff(ns.db.alerts) .. ")",
    "/dr mode known||level - ranks from your spellbook, or every rank up to your level (now " .. ns.db.rankMode .. ")",
    "/dr numbers game||data - amounts from the game's own tooltips, or estimated from the addon's data (now "
      .. (ns.db.gameNumbers ~= false and "game" or "data") .. ")",
    "/dr probe [spell] - record what the game reports for each rank, to compare with the addon's data",
  }
  for _, line in ipairs(lines) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end
end

SLASH_DOWNRANKFOREVER1 = "/downrank"
SLASH_DOWNRANKFOREVER2 = "/dr"
SlashCmdList.DOWNRANKFOREVER = function(msg)
  msg = (msg or ""):match("^%s*(.-)%s*$")
  local cmd, rest = msg:match("^(%S*)%s*(.-)$")
  cmd = cmd:lower()

  if cmd == "" then
    ns.UI.Toggle()
  elseif cmd == "help" then
    PrintHelp()
  elseif cmd == "tooltip" or cmd == "missing" or cmd == "alerts" then
    ns.db[cmd] = not ns.db[cmd]
    ns.Print(cmd .. " " .. OnOff(ns.db[cmd]))
  elseif cmd == "mode" and (rest == "known" or rest == "level") then
    ns.db.rankMode = rest
    ns.Print("ranks counted: " .. (rest == "known" and "from your spellbook" or "every rank up to your level"))
    ns.UI.Refresh()
  elseif cmd == "check" then
    ns.ScanActionBars(nil, true)
  elseif cmd == "numbers" and (rest == "game" or rest == "data") then
    ns.db.gameNumbers = rest == "game"
    ns.Print("numbers " .. (rest == "game"
      and "from the game's own tooltips where it gives them"
      or "estimated from the addon's data"))
    ns.UI.Refresh()
  elseif cmd == "probe" then
    ns.RunProbe(rest ~= "" and rest or nil)
  else
    local spell = ns.FindSpellByName(msg)
    if spell then
      ns.UI.Open(spell)
    else
      ns.Print("unknown command or spell \"" .. msg .. "\". Type /dr help.")
    end
  end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")

local function SafeRegister(event)
  pcall(events.RegisterEvent, events, event)
end

events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" then
    if arg1 ~= ADDON then return end
    DownrankForeverDB = DownrankForeverDB or {}
    for key, value in pairs(DEFAULTS) do
      if DownrankForeverDB[key] == nil then DownrankForeverDB[key] = value end
    end
    ns.db = DownrankForeverDB
    events:UnregisterEvent("ADDON_LOADED")
  elseif event == "PLAYER_LOGIN" then
    ns.playerClass = select(2, UnitClass("player"))
    ns.RefreshKnown()
    SafeRegister("SPELLS_CHANGED")
    SafeRegister("LEARNED_SPELL_IN_TAB")
    SafeRegister("LEARNED_SPELL_IN_SKILL_LINE")
    SafeRegister("PLAYER_LEVEL_UP")
    SafeRegister("PLAYER_EQUIPMENT_CHANGED")
    SafeRegister("SPELL_DATA_LOAD_RESULT")
  elseif event == "PLAYER_LEVEL_UP" then
    local newLevel = arg1
    -- UnitLevel() and the spellbook catch up a moment after the event.
    C_Timer.After(1, function()
      ns.RefreshKnown()
      ns.UI.Refresh()
      if ns.db.alerts then ns.ScanActionBars(newLevel, false) end
    end)
  elseif event == "SPELL_DATA_LOAD_RESULT" then
    if ns.BySpellID[arg1] then ns.RequestRefresh() end
  elseif event == "PLAYER_EQUIPMENT_CHANGED" then
    ns.UI.Refresh()
  else -- spellbook changed
    ns.RefreshKnown()
    ns.UI.Refresh()
  end
end)
