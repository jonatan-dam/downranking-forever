-- Game-facing glue: saved settings, the player's spellbook and spell power,
-- action bar checks and slash commands.
local ADDON, ns = ...

local DEFAULTS = {
  tooltip = true,     -- add rank advice to spell tooltips
  missing = true,     -- suggest the cheapest rank that covers the target's missing health
  alerts = true,      -- on level up, list fading ranks on your action bars
  rankMode = "known", -- "known": ranks in your spellbook, "level": every rank up to your level
  gameNumbers = true, -- read amounts, mana and cast times from the game when possible
  helper = "glow",    -- one-button helpers: "glow", "macro", "both" or "off"
  glowMinimum = 50,   -- percent of a heal that must land before its rank glows
  hotRefreshPercent = 20, -- the last part of your heal over time in which its ranks glow again
  glowGroup = 3,      -- how many of your group must be hurt before a group heal glows
  forecast = true,    -- count the damage someone is about to take as missing health
  mouseover = false,  -- you heal whoever is under your mouse: the glow and the macros follow them
  glowInForms = false, -- glow while shapeshifted (Cat, Bear, Ghost Wolf, Shadowform...), where heals cannot be cast
}

ns.DEFAULTS = DEFAULTS

-- The helpers that pick a rank for you, in the order the window lists them.
ns.HELPER_MODES = {
  { key = "glow", label = "Glow on bars" },
  { key = "macro", label = "Modifier macros" },
  { key = "both", label = "Glow and macros" },
  { key = "off", label = "No helpers" },
}

-- True when the helper ("glow" or "macro") is turned on.
function ns.HelperOn(kind)
  local mode = ns.db and ns.db.helper
  return mode == kind or mode == "both"
end

-- The helpers' files load only after a full client restart: a /reload after
-- an update can leave them missing.
function ns.HelpersLoaded()
  return ns.Gates ~= nil and ns.Forecast ~= nil and ns.Glow ~= nil and ns.Macros ~= nil
end

-- Brings the glow and the macros up to date after a change in settings.
function ns.RefreshHelpers()
  if ns.Glow then ns.Glow.Invalidate() end
  if ns.Macros then ns.Macros.Request() end
end

-- Whether the glow shows while you are shapeshifted.
function ns.SetGlowInForms(on)
  ns.db.glowInForms = on and true or false
  if ns.Glow then ns.Glow.Request() end
  ns.RequestRefresh()
end

-- Whether the glow counts the damage to come.
function ns.SetForecast(on)
  ns.db.forecast = on and true or false
  if ns.Glow then ns.Glow.Request() end
end

-- Whether you heal whoever is under your mouse.
function ns.SetMouseover(on)
  ns.db.mouseover = on and true or false
  ns.RefreshHelpers()
  ns.RequestRefresh()
end

-- The percent of a heal that must land before its rank glows: 0 glows at any
-- missing health, 100 only when all of it would.
function ns.SetGlowMinimum(percent)
  ns.db.glowMinimum = math.max(0, math.min(100, ns.Round(percent)))
  if ns.Glow then ns.Glow.Request() end
end

-- In what last part of your own heal over time its ranks glow again, in
-- percent of its duration, so a recast can be timed with the right rank.
function ns.SetHotRefresh(percent)
  ns.db.hotRefreshPercent = math.max(0, math.min(100, ns.Round(percent)))
  if ns.Glow then ns.Glow.RefreshChanged() end
end

-- How many of your group must be hurt before a group heal glows.
ns.GROUP_MIN, ns.GROUP_MAX = 2, 5
function ns.SetGlowGroup(count)
  ns.db.glowGroup = math.max(ns.GROUP_MIN, math.min(ns.GROUP_MAX, ns.Round(count)))
  if ns.Glow then ns.Glow.Request() end
end

-- Which ranks count: "known", from your spellbook, or "level", all up to yours.
function ns.SetRankMode(mode)
  ns.db.rankMode = mode
  ns.RefreshHelpers()
  ns.UI.Refresh()
end

-- Whether amounts come from the game, or from the addon's data.
function ns.SetGameNumbers(on)
  ns.db.gameNumbers = on and true or false
  ns.RefreshHelpers()
  ns.UI.Refresh()
end

function ns.SetHelper(mode)
  local macrosWereOn = ns.HelperOn("macro")
  ns.db.helper = mode
  ns.RefreshHelpers()
  if macrosWereOn and not ns.HelperOn("macro") and ns.Macros and ns.Macros.CountKept() > 0 then
    ns.Print("your DR macros stay on your bars, but are no longer updated while macros are off.")
  end
  ns.UI.Refresh()
end

-- Classes in the data, in the order the window's dropdown lists them.
ns.CLASS_ORDER = {}
for _, class in ipairs({ "PRIEST", "DRUID", "PALADIN", "SHAMAN", "MAGE", "WARLOCK" }) do
  if ns.Spells[class] then ns.CLASS_ORDER[#ns.CLASS_ORDER + 1] = class end
end

ns.SCHOOL_INDEX = { Physical = 1, Holy = 2, Fire = 3, Nature = 4, Frost = 5, Shadow = 6, Arcane = 7 }
ns.MULTI_SCHOOL = { Frostfire = { 3, 5 } }

ns.VERDICT_TEXT = {
  best = "Best for mana",
  keep = "Worth a slot",
  drop = "Less efficient",
  unavailable = "Not trained",
}
ns.VERDICT_COLOR = {
  best = "ffd100",    -- best for mana: gold
  fastest = "66ccff", -- best DPS / HPS: blue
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

-- Text the player typed, quoted for a chat line. Every "|" is doubled, so it
-- shows as typed instead of starting an escape code (a colour, link or
-- texture). A "||" the chat box already escaped is undone first, so it does
-- not show twice.
function ns.Quote(text)
  local plain = tostring(text):gsub("||", "|")
  return '"' .. (plain:gsub("|", "||")) .. '"'
end

-- Text safe for macro text and the chat box: a readable, non-empty string
-- with no control character (a line break would start a new macro line) and
-- no "|" (which starts an escape code). The bytes are listed rather than
-- using %c, so letters of other alphabets pass whatever the locale.
function ns.IsPlainText(text)
  if type(text) ~= "string" or not ns.Readable(text) then return false end
  return text ~= "" and not text:find("[%z\1-\31\127|]")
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

-- "Rank 2" in the client's language. It goes into macro text, so the client's
-- word is used only when it is plain text.
function ns.RankLabel(rank)
  return (ns.IsPlainText(RANK) and RANK or "Rank") .. " " .. rank.rank
end

local nameCache = {}
-- Localized spell name, falling back to the English name from the data.
-- Spell names go into macro text and the chat box, so the client's name is
-- used only when it is plain text (ns.IsPlainText).
function ns.GetSpellName(spell)
  local name = nameCache[spell]
  if name then return name end
  local id = spell.ranks[1].id
  if C_Spell and C_Spell.GetSpellName then
    name = C_Spell.GetSpellName(id)
  elseif GetSpellInfo then
    name = GetSpellInfo(id)
  end
  if ns.IsPlainText(name) then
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
  return spell.kind == "absorb" and "absorb" or "heal"
end

-- What "per second" is called for a spell: DPS for damage, HPS for heals.
function ns.SpeedLabel(spell)
  return spell.kind == "damage" and "DPS" or "HPS"
end

-- A rank's verdict as colored text: "Best for mana", "Best DPS" (or HPS),
-- "Best for mana + DPS" when it is both, "Worth a slot", "Less efficient"
-- or "Not trained".
function ns.VerdictText(res)
  local C = ns.VERDICT_COLOR
  local speed = ns.SpeedLabel(res.rank.spell)
  if res.verdict == "best" and res.isFastest then
    return ns.Color(C.best, "Best for mana") .. " + " .. ns.Color(C.fastest, speed)
  elseif res.verdict == "fastest" then
    return ns.Color(C.fastest, "Best " .. speed)
  end
  return ns.Color(C[res.verdict], ns.VERDICT_TEXT[res.verdict])
end

---------------------------------------------------------------------------
-- Spell power
---------------------------------------------------------------------------

-- Spell power that scales this spell: Spell Healing for heals and shields,
-- the school's spell damage for damage spells.
-- Spell power as the game last showed it, by key ("heal", or a school's
-- index). Forever hides spell power in combat; the ranks are then worked out
-- with the value from before the fight.
local lastPower = {}
local function ReadPower(key, fn, ...)
  if not fn then return 0 end
  local value = fn(...)
  if not ns.Readable(value) then return lastPower[key] or 0 end
  if type(value) ~= "number" then return 0 end
  lastPower[key] = value
  return value
end

function ns.GetPlayerPower(spell)
  if spell.kind == "damage" then
    local schools = ns.MULTI_SCHOOL[spell.school]
    if schools then
      local best = 0
      for _, school in ipairs(schools) do
        best = math.max(best, ReadPower(school, GetSpellBonusDamage, school))
      end
      return best
    end
    local school = ns.SCHOOL_INDEX[spell.school] or 1
    return ReadPower(school, GetSpellBonusDamage, school)
  end
  return ReadPower("heal", GetSpellBonusHealing)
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

---------------------------------------------------------------------------
-- Errors
---------------------------------------------------------------------------

-- An error goes to chat and to the game's error handler, once per message.
-- Chat because the game's own error display is off by default.
local reported = {}
function ns.ReportError(err)
  local message = tostring(err)
  if reported[message] then return end
  reported[message] = true
  ns.Print("error, please report it: " .. message)
  local handler = geterrorhandler and geterrorhandler()
  if handler then pcall(handler, message) end
end

---------------------------------------------------------------------------
-- Who a heal lands on
---------------------------------------------------------------------------

-- Whether the game lets addons see a value. Forever runs on an engine that
-- can hide values from addons ("secret values"): a hidden one may only be
-- passed on, never compared, tested or used as a table key.
function ns.Readable(value)
  if not issecretvalue or type(value) == "nil" then return true end
  local ok, secret = pcall(issecretvalue, value)
  return ok and not secret
end

-- Returns the number, or nil and true when it is hidden.
local function KnownNumber(value)
  if issecretvalue then
    local ok, secret = pcall(issecretvalue, value)
    if not ok or secret then return nil, true end
  end
  if type(value) == "number" then return value end
end

-- A yes/no answer about a unit: true or false, or nil when the game hides it,
-- refuses, or cannot tell.
local function Answer(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, value = pcall(fn, ...)
  if not ok or not ns.Readable(value) or value == nil then return nil end
  return value ~= false and value ~= 0
end

ns.Answer = Answer

-- Whether your heals go to the friendly unit under your mouse: you said so
-- (/dr mouseover, which also writes it into the macros), or the game's own
-- mouseover casting is on and its key, if it has one, is held.
function ns.GameMouseover()
  return Answer(C_CVar and C_CVar.GetCVarBool or GetCVarBool, "enableMouseoverCast") == true
end
function ns.MouseoverHeals()
  if ns.db and ns.db.mouseover then return true end
  if not ns.GameMouseover() then return false end
  local ok, key = pcall(GetModifiedClick, "MOUSEOVERCAST")
  return ok and ns.Readable(key) and (key == "NONE" or Answer(IsModifiedClick, "MOUSEOVERCAST") == true)
end

-- The friendly, living unit under your mouse: "player" or "target" when it is
-- one of those (the game sends their health events), else "mouseover".
local function MouseoverUnit()
  if not ns.MouseoverHeals() or not Answer(UnitExists, "mouseover") or not Answer(UnitCanAssist, "player", "mouseover")
      or Answer(UnitIsDeadOrGhost, "mouseover") then
    return nil
  end
  if Answer(UnitIsUnit, "mouseover", "player") then return "player" end
  if Answer(UnitIsUnit, "mouseover", "target") then return "target" end
  return "mouseover"
end

-- The unit a heal lands on when the mouse has no say: your friendly target,
-- else you, also with an enemy targeted. (The game's self-cast setting is not
-- checked: in Forever it reads as off while heals still land on you.)
local function TargetUnit()
  if Answer(UnitExists, "target") and Answer(UnitCanAssist, "player", "target")
      and not Answer(UnitIsUnit, "target", "player") then
    return "target"
  end
  return "player"
end

-- The unit a heal lands on, and whether the game reports its health exactly
-- (yourself and your group; older clients give others only a percentage).
local function HealUnit()
  local unit = MouseoverUnit() or TargetUnit()
  return unit, unit == "player" or Answer(UnitInParty, unit) or Answer(UnitInRaid, unit) or false
end

-- Whether your heals go to someone only because the mouse is on them. The
-- game does not tell when it leaves, so the glow then has to keep asking.
function ns.MouseDecides()
  local ok, decides = pcall(function()
    local over = MouseoverUnit()
    return over ~= nil and over ~= TargetUnit()
  end)
  return ok and decides
end

-- The unit your heal would land on now, whatever its health, or nil.
function ns.HealUnit()
  local ok, unit = pcall(HealUnit)
  return ok and unit or nil
end

-- The unit your heal would land on ("player", "target" or "mouseover") and how much
-- health it is missing. Otherwise nil, nil and why: "unknown" (no unit
-- whose health is exact), "hidden" (the game keeps it secret), "dead" or
-- "full". When hidden, also the unit and, if the game shows it, its maximum
-- health: Forever hides current health even out of combat, but not every
-- maximum (a party member's is hidden too). The glow still works from
-- those, with or without the maximum (see Glow.lua): the game evaluates it.
function ns.HealTarget()
  local ok, unit, missing, reason, maxKnown = pcall(function()
    local unit, exact = HealUnit()
    if not unit then return nil, nil, "unknown" end
    if UnitIsDeadOrGhost(unit) then return nil, nil, "dead" end
    local health, healthHidden = KnownNumber(UnitHealth(unit))
    local maxHealth, maxHidden = KnownNumber(UnitHealthMax(unit))
    if healthHidden or maxHidden then return unit, nil, "hidden", maxHealth end
    if not exact or not health or not maxHealth then return nil, nil, "unknown" end
    return unit, maxHealth - health
  end)
  if not ok then
    -- A hidden value used in a test errors; anything else is a bug to report.
    if tostring(unit):lower():find("secret") then return nil, nil, "hidden" end
    ns.ReportError(unit)
    return nil, nil, "unknown"
  end
  if reason == "hidden" then return nil, nil, "hidden", unit, maxKnown end
  if unit and missing and missing > 0 then return unit, missing end
  return nil, nil, reason or "full"
end

-- How much health a unit is missing, or nil when the game does not say.
function ns.UnitMissing(unit)
  local ok, missing = pcall(function()
    local health, maxHealth = KnownNumber(UnitHealth(unit)), KnownNumber(UnitHealthMax(unit))
    return health and maxHealth and maxHealth - health
  end)
  return ok and missing or nil
end

-- What tells a person apart, whatever unit they are now: a list of keys, any
-- of which may match later. You are "player". Others go by GUID and by name;
-- the game may show one now and hide it in a fight, so both are kept. With
-- both hidden, only the unit itself is left, good until it changes. The name
-- is the first name only, as not every call gives the rest: two people who
-- share one are told apart by their GUIDs.
function ns.PersonKeys(unit)
  if unit == "player" or Answer(UnitIsUnit, unit, "player") then return { "player" } end
  local keys = {}
  local ok, guid = pcall(UnitGUID, unit)
  if ok and ns.Readable(guid) and type(guid) == "string" then keys[#keys + 1] = "guid:" .. guid end
  local name = ns.PersonName(unit)
  if name then keys[#keys + 1] = "name:" .. name end
  if #keys == 0 then keys[1] = unit end
  return keys
end

-- Splits a name in two: the first name, and what follows it, if anything. In
-- Forever that is the surname ("Papa Johnson", perhaps with a realm after
-- it); elsewhere the realm ("Papa-Realm").
function ns.NameParts(name)
  local names = Constants and Constants.CharacterNameSeparatorConsts
  local separator = type(names) == "table" and names.CHARACTERNAME_SURNAME_SEPARATOR
  if type(separator) == "string" and separator ~= "" then
    local at, to = name:find(separator, 1, true)
    if at and at > 1 then name = name:sub(1, at - 1) .. " " .. name:sub(to + 1) end
  end
  local first, second = name:match("^([^%s%-]+)[%s%-]*([^%s%-]*)")
  return first, second ~= "" and second or nil
end

-- A unit's first name, or nil when the game hides it; and its surname
-- (Forever) or realm, if the game gives one. Forever's UnitName gives the
-- first name and the surname as two values.
function ns.PersonName(unit)
  if type(UnitName) ~= "function" then return nil end
  local ok, name, second = pcall(UnitName, unit)
  if not ok or not ns.Readable(name) or type(name) ~= "string" or name == "" then return nil end
  local first, rest = ns.NameParts(name)
  if not rest and ns.Readable(second) and type(second) == "string" and second ~= "" then
    rest = ns.NameParts(second)
  end
  return first, rest
end

-- The people a group heal can land on: you and your party, living and not
-- known to be out of its range; and how many you are with those. In a raid the
-- party units are your own group.
local GROUP_UNITS = { "player", "party1", "party2", "party3", "party4" }
function ns.GroupPeople(spell)
  local people, members = {}, 0
  local name = ns.GetSpellName(spell)
  for _, unit in ipairs(GROUP_UNITS) do
    if unit == "player" or Answer(UnitExists, unit) then
      members = members + 1
      if not Answer(UnitIsDeadOrGhost, unit)
          and (unit == "player" or Answer(C_Spell and C_Spell.IsSpellInRange, name, unit) ~= false) then
        people[#people + 1] = unit
      end
    end
  end
  return people, members
end

---------------------------------------------------------------------------
-- /dr health: what the game tells addons about health
---------------------------------------------------------------------------

-- One call's answer: "secret" when the game hides it, "error: ..." when the
-- call fails, "missing" when the client has no such function, else the value.
local function Describe(fn, ...)
  if type(fn) ~= "function" then return "missing" end
  local ok, value = pcall(fn, ...)
  if not ok then return "error: " .. tostring(value) end
  if issecretvalue then
    local checked, secret = pcall(issecretvalue, value)
    if not checked then return "secret check failed" end
    if secret then return "secret" end
  end
  if value == nil then return "nil" end
  return tostring(value)
end
ns.Describe = Describe

-- Asks for each health-related value on its own, to see which ones the game
-- hides from addons and when. The last 10 checks are saved in
-- DownrankForeverDB.healthChecks, written to disk on /reload or logout.
function ns.HealthCheck()
  local secrets = C_Secrets
  local targetExists = Describe(UnitExists, "target")
  local lines = {
    "in combat: " .. Describe(InCombatLockdown),
    "shapeshift form: " .. Describe(GetShapeshiftForm) .. " (0 is none)",
    ("hiding API: issecretvalue %s, C_Secrets %s"):format(issecretvalue and "yes" or "no", secrets and "yes" or "no"),
    ("target: exists %s, can assist %s, is you %s, in party %s, in raid %s"):format(targetExists,
      Describe(UnitCanAssist, "player", "target"), Describe(UnitIsUnit, "target", "player"),
      Describe(UnitInParty, "target"), Describe(UnitInRaid, "target")),
  }
  local units = { "player" }
  if targetExists ~= "false" and targetExists ~= "nil" then units[#units + 1] = "target" end
  local overExists = Describe(UnitExists, "mouseover")
  lines[#lines + 1] = ("mouseover: exists %s, can assist %s, heals follow it %s"):format(overExists,
    Describe(UnitCanAssist, "player", "mouseover"), Describe(ns.MouseoverHeals))
  if overExists == "true" then units[#units + 1] = "mouseover" end
  for _, unit in ipairs(units) do
    local parts = {
      "health " .. Describe(UnitHealth, unit),
      "max " .. Describe(UnitHealthMax, unit),
      "dead " .. Describe(UnitIsDeadOrGhost, unit),
    }
    if UnitHealthPercent then parts[#parts + 1] = "percent " .. Describe(UnitHealthPercent, unit) end
    if UnitHealthMissing then parts[#parts + 1] = "missing " .. Describe(UnitHealthMissing, unit) end
    if secrets and secrets.ShouldUnitHealthMaxBeSecret then
      parts[#parts + 1] = "max hidden by rule " .. Describe(secrets.ShouldUnitHealthMaxBeSecret, unit)
    end
    -- Whether the game shows who they are, not who: names stay out of the record.
    for _, what in ipairs({ "UnitName", "UnitGUID" }) do
      local answer = Describe(_G[what], unit)
      if answer:find("^error: ") or answer == "secret check failed" then
        answer = "refused"
      elseif answer ~= "secret" and answer ~= "missing" and answer ~= "nil" then
        answer = "readable"
      end
      parts[#parts + 1] = (what == "UnitName" and "name " or "GUID ") .. answer
    end
    lines[#lines + 1] = unit .. ": " .. table.concat(parts, ", ")
  end
  if secrets then
    local parts = { "auras hidden by rule: all " .. Describe(secrets.ShouldAurasBeSecret) }
    for _, spell in ipairs(ns.Spells[ns.playerClass or ""] or {}) do
      local first = spell.ranks[1]
      if spell.kind == "heal" and first.duration then
        parts[#parts + 1] = spell.name .. " " .. Describe(secrets.ShouldSpellAuraBeSecret, first.id)
      end
    end
    lines[#lines + 1] = table.concat(parts, ", ")
  end
  local unit, missing, reason = ns.HealTarget()
  lines[#lines + 1] = "the addon reads: "
    .. (unit and (unit .. " missing " .. ns.Round(missing)) or ("nothing (" .. tostring(reason) .. ")"))
  -- Saved before the glow's part, so a problem there cannot lose the rest.
  local entry = ns.SaveCheck("health", lines)
  if ns.Glow then
    local ok, glowLines = pcall(function()
      ns.Glow.Update() -- what the glow decides right now
      local found = { ns.Glow.DebugText() }
      for _, line in ipairs(ns.Glow.BarLines()) do found[#found + 1] = line end
      return found
    end)
    if not ok then glowLines = { "glow record failed: " .. tostring(glowLines) } end
    for _, line in ipairs(glowLines) do lines[#lines + 1] = line end
    ns.SaveCheck(nil, glowLines, entry)
  end
  return lines
end

-- A saved line is plain text: a hidden value cannot be written to disk.
local function Plain(text)
  if issecretvalue then
    local ok, secret = pcall(issecretvalue, text)
    if not ok or secret then return "(hidden by the game)" end
  end
  return type(text) == "string" and text or tostring(text)
end

-- Keeps diagnostic lines in DownrankForeverDB.healthChecks (the last 10
-- entries), written to disk on /reload or logout. Adds to `entry` when given.
function ns.SaveCheck(kind, lines, entry)
  if not entry then
    local checks = ns.db.healthChecks or {}
    ns.db.healthChecks = checks
    entry = { time = date and date("%Y-%m-%d %H:%M:%S") or "", kind = kind, lines = {} }
    table.insert(checks, entry)
    -- The last 10 of each kind: /dr helper does not push out /dr health.
    local count = 0
    for i = #checks, 1, -1 do
      if checks[i].kind == kind then
        count = count + 1
        if count > 10 then table.remove(checks, i) end
      end
    end
  end
  for _, line in ipairs(lines) do
    entry.lines[#entry.lines + 1] = Plain(line)
  end
  return entry
end

-- Refreshes the open window once after a burst of events (spell data
-- arriving, buffs, gear). A closed window refreshes when it opens.
local refreshPending = false
function ns.RequestRefresh()
  if refreshPending or not ns.UI.IsShown() then return end
  refreshPending = true
  C_Timer.After(0.2, function()
    refreshPending = false
    ns.UI.Refresh()
  end)
end

---------------------------------------------------------------------------
-- Action bar check
---------------------------------------------------------------------------

-- The spell an action slot casts, for spells and spell macros, and what the
-- slot holds: "spell", "macro", "empty", "hidden" (the game keeps it
-- secret), "error", or another action type. Guarded: clients differ in how
-- many action slots they have, and a hidden value is never compared.
local function ActionSpellID(slot)
  local ok, actionType, id, subType = pcall(GetActionInfo, slot)
  if not ok then return nil, "error" end
  local readable = ns.Readable
  if not (readable(actionType) and readable(id) and readable(subType)) then return nil, "hidden" end
  if actionType == nil then return nil, "empty" end
  if actionType == "spell" then return id, "spell" end
  if actionType ~= "macro" then return nil, tostring(actionType) end
  if subType == "spell" then return id, "macro" end
  if not GetMacroSpell then return nil, "macro" end
  local found, spellID = pcall(GetMacroSpell, id)
  if not found then return nil, "error" end
  if not readable(spellID) then return nil, "hidden" end
  return spellID, "macro"
end
ns.ActionSpellID = ActionSpellID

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
    local line = ("  %s (%s) keeps %s of its bonus: %s."):format(
      ns.GetSpellName(rank.spell), ns.RankLabel(rank), ns.Pct(res.share), ns.VerdictText(res))
    local others = {}
    if analysis.best and analysis.best ~= res then
      others[#others + 1] = "best for mana: " .. ns.RankLabel(analysis.best.rank)
    end
    if analysis.fastest and analysis.fastest ~= res then
      others[#others + 1] = ("best %s: %s"):format(ns.SpeedLabel(rank.spell), ns.RankLabel(analysis.fastest.rank))
    end
    if #others > 0 then
      local text = table.concat(others, ", ")
      line = line .. " " .. text:sub(1, 1):upper() .. text:sub(2) .. "."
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

-- On/off commands: the setting each one turns, its name in chat, and a
-- function when turning it needs more than saving it.
local TOGGLES = {
  tooltip = { key = "tooltip", name = "tooltip" },
  missing = { key = "missing", name = "missing" },
  alerts = { key = "alerts", name = "alerts" },
  forecast = { key = "forecast", name = "damage forecast", set = function(on) ns.SetForecast(on) end },
  mouseover = { key = "mouseover", name = "mouseover healing", set = function(on) ns.SetMouseover(on) end },
  forms = { key = "glowInForms", name = "glow while shapeshifted", set = function(on) ns.SetGlowInForms(on) end },
}

local function PrintHelp()
  ns.Print("commands:")
  local lines = {
    "/dr - open the rank table",
    "/dr <spell name> - open the table on that spell, e.g. /dr healing wave",
    "/dr options - open the settings page",
    "/dr check - list fading ranks on your action bars",
    "/dr tooltip [on||off] - rank advice in spell tooltips (" .. OnOff(ns.db.tooltip) .. ")",
    "/dr missing [on||off] - suggest a rank for your target's missing health (" .. OnOff(ns.db.missing) .. ")",
    "/dr alerts [on||off] - fading-rank check on level up (" .. OnOff(ns.db.alerts) .. ")",
    "/dr forecast [on||off] - the glow counts the damage someone is about to take, judged by their last hits ("
      .. OnOff(ns.db.forecast) .. ")",
    "/dr mouseover [on||off] - the glow follows the friend under your mouse, and the macros heal them ("
      .. OnOff(ns.db.mouseover) .. ")",
    "/dr forms [on||off] - glow while in Cat, Bear and other forms, where heals cannot be cast ("
      .. OnOff(ns.db.glowInForms) .. ")",
    "/dr refresh <0-100> - in what last part of your heal over time its ranks glow again, in percent (now "
      .. ns.db.hotRefreshPercent .. ")",
    "/dr minimum <0-100> - how much of a heal must land before its rank glows, in percent (now " .. ns.db.glowMinimum .. ")",
    "/dr group <2-5> - how many of your group must be hurt before a group heal such as Prayer of Healing glows (now "
      .. ns.db.glowGroup .. ")",
    "/dr mode known||level - ranks from your spellbook, or every rank up to your level (now " .. ns.db.rankMode .. ")",
    "/dr numbers game||data - amounts from the game's own tooltips, or estimated from the addon's data (now "
      .. (ns.db.gameNumbers ~= false and "game" or "data") .. ")",
    "/dr helper [glow||macro||both||off] - one-button helpers: light up the rank to cast, modifier macros, or both (now "
      .. ns.db.helper .. "); without a choice it shows their status",
    "/dr macro <spell> - make a macro: no modifier casts the best rank for mana, Shift the best per second, Ctrl a small rank",
    "/dr macro remove <spell> - delete that macro; /dr macro list - the macros kept up to date",
    "/dr health - show which health values the game lets addons read right now (saved for the developers)",
    "/dr probe [spell] - record what the game reports for each rank, to compare with the addon's data",
  }
  for _, line in ipairs(lines) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end
end

local RESTART = "restart the game fully to load all of the addon: a /reload does not load new addon files."

function ns.PrintHelperStatus()
  if not ns.HelpersLoaded() then
    ns.Print(RESTART)
    return
  end
  ns.Print(("helper: %s (/dr helper glow||macro||both||off)"):format(ns.db.helper))
  local lines = { ns.Glow.StatusText(), ns.Glow.DebugText(), ns.Macros.StatusText() }
  for _, line in ipairs(lines) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end
  ns.SaveCheck("helper", lines) -- kept with the /dr health checks
end

SLASH_DOWNRANKFOREVER1 = "/downrank"
SLASH_DOWNRANKFOREVER2 = "/dr"
SlashCmdList.DOWNRANKFOREVER = function(msg)
  msg = (msg or ""):match("^%s*(.-)%s*$")
  local cmd, rest = msg:match("^(%S*)%s*(.-)$")
  cmd = cmd:lower()
  local arg = rest:lower()

  if cmd == "" then
    ns.UI.Toggle()
  elseif cmd == "help" then
    PrintHelp()
  elseif cmd == "options" or cmd == "settings" or cmd == "config" then
    if ns.SettingsPage then ns.SettingsPage.Open() else ns.Print(RESTART) end
  elseif TOGGLES[cmd] then
    local toggle = TOGGLES[cmd]
    local value
    if arg == "on" or arg == "off" then
      value = arg == "on"
    elseif arg == "" then
      value = not ns.db[toggle.key]
    else
      ns.Print(("usage: /dr %s [on||off]"):format(cmd))
      return
    end
    if toggle.set then toggle.set(value) else ns.db[toggle.key] = value end
    ns.Print(toggle.name .. " " .. OnOff(ns.db[toggle.key]))
  elseif cmd == "minimum" then
    local percent = tonumber((arg:gsub("%%$", "")))
    if not percent or percent < 0 or percent > 100 then
      ns.Print(("usage: /dr minimum <0-100> (now %d)"):format(ns.db.glowMinimum))
      return
    end
    ns.SetGlowMinimum(percent)
    ns.Print(("a rank glows when at least %d%% of it would land"):format(ns.db.glowMinimum))
  elseif cmd == "refresh" then
    local percent = tonumber((arg:gsub("%%$", "")))
    if not percent or percent < 0 or percent > 100 then
      ns.Print(("usage: /dr refresh <0-100> (now %d)"):format(ns.db.hotRefreshPercent))
      return
    end
    ns.SetHotRefresh(percent)
    ns.Print(("your heal over time glows again in its last %d%%"):format(ns.db.hotRefreshPercent))
  elseif cmd == "group" then
    local count = tonumber(arg)
    if not count or count < ns.GROUP_MIN or count > ns.GROUP_MAX then
      ns.Print(("usage: /dr group <%d-%d> (now %d)"):format(ns.GROUP_MIN, ns.GROUP_MAX, ns.db.glowGroup))
      return
    end
    ns.SetGlowGroup(count)
    ns.Print(("group heals glow when %d of your group are hurt"):format(ns.db.glowGroup))
  elseif cmd == "mode" then
    if arg ~= "known" and arg ~= "level" then
      ns.Print("usage: /dr mode known||level (now " .. ns.db.rankMode .. ")")
      return
    end
    ns.SetRankMode(arg)
    ns.Print("ranks counted: " .. (arg == "known" and "from your spellbook" or "every rank up to your level"))
  elseif cmd == "check" then
    ns.ScanActionBars(nil, true)
  elseif cmd == "numbers" then
    if arg ~= "game" and arg ~= "data" then
      ns.Print("usage: /dr numbers game||data (now " .. (ns.db.gameNumbers ~= false and "game" or "data") .. ")")
      return
    end
    ns.SetGameNumbers(arg == "game")
    ns.Print("numbers " .. (arg == "game"
      and "from the game's own tooltips where it gives them"
      or "estimated from the addon's data"))
  elseif cmd == "helper" then
    local valid = false
    for _, mode in ipairs(ns.HELPER_MODES) do
      if mode.key == arg then valid = true end
    end
    if valid then
      ns.SetHelper(arg)
      ns.Print("helper: " .. arg)
    elseif arg == "" then
      ns.PrintHelperStatus()
    else
      ns.Print("usage: /dr helper glow||macro||both||off (now " .. ns.db.helper .. ")")
    end
  elseif cmd == "macro" and not ns.HelpersLoaded() then
    ns.Print(RESTART)
  elseif cmd == "macro" then
    local sub, name = arg:match("^(%S*)%s*(.-)$")
    if arg == "" or arg == "list" then
      ns.Macros.List()
    elseif sub == "remove" and name ~= "" then
      local spell = ns.FindSpellByName(name)
      if spell then ns.Macros.Remove(spell) else ns.Print("unknown spell " .. ns.Quote(name) .. ".") end
    else
      local spell = ns.FindSpellByName(arg)
      if spell then ns.Macros.Create(spell) else ns.Print("unknown spell " .. ns.Quote(arg) .. ". Type /dr help.") end
    end
  elseif cmd == "health" then
    ns.Print("what the game lets addons read about health:")
    local ok, lines = pcall(ns.HealthCheck)
    if not ok then
      -- The failure itself is saved, so it reaches the developers.
      ns.SaveCheck("health", { "the check failed: " .. tostring(lines) })
      ns.ReportError(lines)
      lines = {}
    end
    for _, line in ipairs(lines) do DEFAULT_CHAT_FRAME:AddMessage("  " .. line) end
    DEFAULT_CHAT_FRAME:AddMessage("  Saved. Type /reload to write it to SavedVariables\\DownrankForever.lua.")
  elseif cmd == "probe" then
    ns.RunProbe(rest ~= "" and rest or nil)
  else
    local spell = ns.FindSpellByName(msg)
    if spell then
      ns.UI.Open(spell)
    else
      ns.Print("unknown command or spell " .. ns.Quote(msg) .. ". Type /dr help.")
    end
  end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

-- Saved settings, with anything missing or of the wrong type reset to its default.
local function LoadSettings()
  if type(DownrankForeverDB) ~= "table" then DownrankForeverDB = {} end
  local db = DownrankForeverDB
  for key, value in pairs(DEFAULTS) do
    if type(db[key]) ~= type(value) then db[key] = value end
  end
  if db.rankMode ~= "known" and db.rankMode ~= "level" then db.rankMode = DEFAULTS.rankMode end
  local helperOk = false
  for _, mode in ipairs(ns.HELPER_MODES) do
    if mode.key == db.helper then helperOk = true end
  end
  if not helperOk then db.helper = DEFAULTS.helper end
  if not (db.glowMinimum >= 0 and db.glowMinimum <= 100 and db.glowMinimum % 1 == 0) then
    db.glowMinimum = DEFAULTS.glowMinimum
  end
  if not (db.hotRefreshPercent >= 0 and db.hotRefreshPercent <= 100 and db.hotRefreshPercent % 1 == 0) then
    db.hotRefreshPercent = DEFAULTS.hotRefreshPercent
  end
  db.hotRefresh = nil -- seconds, before it became a share
  if not (db.glowGroup >= ns.GROUP_MIN and db.glowGroup <= ns.GROUP_MAX and db.glowGroup % 1 == 0) then
    db.glowGroup = DEFAULTS.glowGroup
  end
  local pos = db.position
  if pos ~= nil and not (type(pos) == "table" and type(pos[1]) == "string" and type(pos[2]) == "string"
      and type(pos[3]) == "number" and type(pos[4]) == "number") then
    db.position = nil
  end
  for _, key in ipairs({ "probe", "probeSpells", "healthChecks" }) do
    if db[key] ~= nil and type(db[key]) ~= "table" then db[key] = nil end
  end
  ns.db = db

  -- Per character: the spells whose macros the addon keeps up to date.
  if type(DownrankForeverCharDB) ~= "table" then DownrankForeverCharDB = {} end
  local char = DownrankForeverCharDB
  if type(char.macros) ~= "table" then char.macros = {} end
  -- [spell key] = the macro's name. An early test version saved true; Macros
  -- turns that into the name at login. A name is kept only if the addon could
  -- have made it ("DR ", at most 16 bytes, plain text): the addon rewrites and
  -- deletes the macro of that name, so any other name could be one of the
  -- player's own macros.
  for key, value in pairs(char.macros) do
    local valid = type(key) == "string" and (value == true or (ns.IsPlainText(value)
      and #value <= 16 and value:sub(1, 3) == "DR "))
    if not valid then char.macros[key] = nil end
  end
  ns.charDB = char
end

local events = CreateFrame("Frame")

local function SafeRegister(event)
  pcall(events.RegisterEvent, events, event)
end

-- An event for some units only, or for every unit on clients without unit events.
local function SafeRegisterUnit(event, ...)
  if events.RegisterUnitEvent and pcall(events.RegisterUnitEvent, events, event, ...) then return end
  SafeRegister(event)
end

-- Other files react to events through this frame:
--   ns.OnEvent(event, handler)          handler(event, ...)
--   ns.OnEvent(event, handler, "unit")  only for those units (up to two)
-- Core's own handling below runs first. The first call for an event decides
-- its units; later calls share that registration, so a handler for a unit
-- event should still check the unit it gets. Each handler runs on its own:
-- an error in one is reported once and does not stop the others.
local handlers = {}
function ns.OnEvent(event, handler, ...)
  if not handlers[event] then
    handlers[event] = {}
    if select("#", ...) > 0 then SafeRegisterUnit(event, ...) else SafeRegister(event) end
  end
  local list = handlers[event]
  list[#list + 1] = handler
end

local SPELLBOOK_EVENTS = {
  SPELLS_CHANGED = true,
  LEARNED_SPELL_IN_TAB = true,
  LEARNED_SPELL_IN_SKILL_LINE = true,
}

local ReportError = ns.ReportError

local function CoreHandle(event, ...)
  local arg1 = ...
  if event == "ADDON_LOADED" then
    if arg1 ~= ADDON then return end
    LoadSettings()
    events:UnregisterEvent("ADDON_LOADED")
  elseif event == "PLAYER_LOGIN" then
    ns.playerClass = select(2, UnitClass("player"))
    -- Register first, so a spellbook error cannot cost the session its events.
    SafeRegister("SPELLS_CHANGED")
    SafeRegister("LEARNED_SPELL_IN_TAB")
    SafeRegister("LEARNED_SPELL_IN_SKILL_LINE")
    SafeRegister("PLAYER_LEVEL_UP")
    SafeRegister("PLAYER_EQUIPMENT_CHANGED")
    SafeRegister("SPELL_DATA_LOAD_RESULT")
    -- Spell power and talents also change with buffs and talent points. The
    -- glow also watches your heals over time on your target. Registering
    -- again replaces the units, so this names every unit a file asks for.
    SafeRegisterUnit("UNIT_AURA", "player", "target")
    SafeRegister("PLAYER_DAMAGE_DONE_MODS")
    SafeRegister("CHARACTER_POINTS_CHANGED")
    ns.RefreshKnown()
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
  elseif event == "UNIT_AURA" then
    if arg1 == "player" then ns.RequestRefresh() end
  elseif event == "PLAYER_EQUIPMENT_CHANGED" or event == "PLAYER_DAMAGE_DONE_MODS"
      or event == "CHARACTER_POINTS_CHANGED" then
    -- A moment later, once the game's spell power and descriptions follow.
    ns.RequestRefresh()
  elseif SPELLBOOK_EVENTS[event] then
    ns.RefreshKnown()
    ns.RequestRefresh()
  end
end

events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event, ...)
  local ok, err = pcall(CoreHandle, event, ...)
  if not ok then ReportError(err) end
  local list = handlers[event]
  if list then
    for _, handler in ipairs(list) do
      ok, err = pcall(handler, event, ...)
      if not ok then ReportError(err) end
    end
  end
end)
