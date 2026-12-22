-- Smoke test: loads every addon file against a small mock of the WoW API and
-- drives the main code paths (events, slash commands, tooltip, window, action
-- bar check). It catches typos and nil references, not real API behaviour.
-- Run from the repository root:  lua tests/smoke_test.lua
local ADDON = "DownrankForever"
local ns = {}
local output = {}
local frames = {}

-- The addon catches errors and reports them instead of failing, so the test
-- keeps every report for the whole run and checks them at the end.
local reports = {}       -- chat lines asking to report an error
local handlerErrors = {} -- messages sent to the game's error handler
local violations = {}    -- calls the game would refuse (macro changes in combat)
function geterrorhandler()
  return function(message) handlerErrors[#handlerErrors + 1] = message end
end

local function log(text)
  output[#output + 1] = text
  if text:find("please report it") then reports[#reports + 1] = text end
end

---------------------------------------------------------------------------
-- Mock widgets
---------------------------------------------------------------------------

local Mock = {}
Mock.__index = function(self, key)
  local method = Mock[key]
  if method then return method end
  -- Any other widget method (CamelCase) is a no-op; data fields stay nil.
  if type(key) == "string" and key:match("^%u") then
    return function() end
  end
end

local function NewObject(kind, name)
  local o = setmetatable({ kind = kind, name = name, shown = true, text = "", scripts = {}, lines = {} }, Mock)
  frames[#frames + 1] = o
  if name then _G[name] = o end
  return o
end

function Mock:SetScript(event, fn) self.scripts[event] = fn end
function Mock:GetScript(event) return self.scripts[event] end
function Mock:HookScript(event, fn)
  local old = self.scripts[event]
  self.scripts[event] = function(...)
    if old then old(...) end
    fn(...)
  end
end
function Mock:Fire(event, ...)
  local fn = self.scripts[event]
  if fn then fn(self, ...) end
end
function Mock:Show()
  if not self.shown then
    self.shown = true
    self:Fire("OnShow")
  end
end
function Mock:Hide()
  if self.shown then
    self.shown = false
    self:Fire("OnHide")
  end
end
function Mock:SetShown(shown)
  if shown then self:Show() else self:Hide() end
end
function Mock:IsShown() return self.shown end
function Mock:IsVisible() return self.shown end
function Mock:GetName() return self.name end
function Mock:SetText(text)
  assert(text == nil or type(text) == "string" or type(text) == "number", "SetText got " .. type(text))
  self.text = text
end
function Mock:GetText() return self.text end
function Mock:HasFocus() return false end
function Mock:GetPoint() return "CENTER", nil, "CENTER", 10, 20 end
local ANCHORS = { TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true, RIGHT = true,
  BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true }
function Mock:SetPoint(point, relativeTo, relativePoint, offsetX)
  assert(ANCHORS[point], "SetPoint: unknown anchor " .. tostring(point))
  if type(relativePoint) == "string" then assert(ANCHORS[relativePoint], "SetPoint: unknown anchor " .. relativePoint) end
  self.anchor = { point = point, to = relativeTo, x = offsetX or 0 }
end
function Mock:SetSize(width, height) self.width, self.height = width, height end
function Mock:GetWidth() return self.width end
-- StatusBar: the range and value are kept, so tests can work out the fill.
function Mock:SetMinMaxValues(low, high)
  assert(type(low) == "number" and type(high) == "number" and high > low, "SetMinMaxValues needs a range")
  self.barMin, self.barMax = low, high
end
function Mock:SetValue(value)
  assert(type(value) == "number", "SetValue needs a number")
  self.barValue = value
end
function Mock:GetStatusBarTexture()
  self.barTexture = self.barTexture or NewObject("Texture")
  return self.barTexture
end
-- How full a status bar is, 0 to 1, as the game clamps it.
local function BarFill(bar)
  local fill = (bar.barValue - bar.barMin) / (bar.barMax - bar.barMin)
  return math.max(0, math.min(1, fill))
end
function Mock:CreateFontString() return NewObject("FontString") end
function Mock:CreateTexture() return NewObject("Texture") end
function Mock:RegisterEvent(event)
  assert(type(event) == "string")
  self.events = self.events or {}
  self.events[event] = true
end
function Mock:RegisterUnitEvent(event, ...)
  assert(type(event) == "string" and select("#", ...) >= 1 and select("#", ...) <= 2)
  for i = 1, select("#", ...) do assert(type(select(i, ...)) == "string") end
  self.events = self.events or {}
  self.events[event] = table.concat({ ... }, ",") -- registering again replaces the units, as in game
end
function Mock:UnregisterEvent(event)
  if self.events then self.events[event] = nil end
end
function Mock:AddLine(text)
  assert(type(text) == "string", "AddLine needs a string")
  self.lines[#self.lines + 1] = text
end
function Mock:AddDoubleLine(left, right)
  self.lines[#self.lines + 1] = tostring(left) .. " | " .. tostring(right)
end
function Mock:ClearLines() self.lines = {} end
function Mock:SetOwner() self.lines = {} end
function Mock:Insert(text) log("chat insert: " .. text) end
-- DropdownButton: the generator adds radio entries; the text is the selected one.
function Mock:SetupMenu(generator)
  self.menuGenerator = generator
  self:GenerateMenu()
end
function Mock:GenerateMenu()
  local entries = {}
  local root = {
    CreateRadio = function(_, text, isSelected, setSelected, data)
      entries[#entries + 1] = { text = text, isSelected = isSelected, select = setSelected, data = data }
    end,
    CreateCheckbox = function(_, text, isSelected, setSelected)
      entries[#entries + 1] = { text = text, isSelected = isSelected, select = setSelected, checkbox = true }
    end,
    CreateDivider = function() end,
  }
  self.menuGenerator(self, root)
  self.menuEntries = entries
  -- Like the game's, a ticked checkbox counts as a selection too.
  for _, entry in ipairs(entries) do
    if entry.isSelected() then self.text = entry.text end
  end
end
function Mock:OverrideText(text) self.text = text end

---------------------------------------------------------------------------
-- Mock API
---------------------------------------------------------------------------

UIParent = NewObject("Frame", "UIParent")
GameTooltip = NewObject("GameTooltip", "GameTooltip")
ItemRefTooltip = NewObject("GameTooltip", "ItemRefTooltip")
DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) log(text) end }
UISpecialFrames = {}
SlashCmdList = {}
RANK = "Rank"
LOCALIZED_CLASS_NAMES_MALE = { SHAMAN = "Shaman", PRIEST = "Priest", DRUID = "Druid" }
tinsert = table.insert
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
function CreateFrame(kind, name) return NewObject(kind, name) end
function GameTooltip_Hide() GameTooltip:Hide() end

local level = 30
local knownIDs = {}
function UnitLevel() return level end
function UnitClass() return "Shaman", "SHAMAN" end
function GetSpellBonusHealing() return 200 end
function GetSpellBonusDamage(school) return school == 4 and 150 or 0 end
-- Switches for the helper tests: combat, a friendly party member targeted,
-- health, and the self-cast setting.
local world = { combat = false, target = true, health = 740, maxHealth = 1000, selfCast = true }
function InCombatLockdown() return world.combat end
function GetShapeshiftForm() return world.form or 0 end
function IsShiftKeyDown() return true end
-- world.party: { [unit] = health } of you and your party, for the group heals.
function UnitExists(unit)
  if world.party and unit ~= "target" then return world.party[unit] ~= nil end
  return unit == "target" and world.target
end
function UnitCanAssist() return world.friendly ~= false end
function UnitIsDeadOrGhost() return false end
-- In a fight unless a test says otherwise (world.affecting = false).
function UnitAffectingCombat() return world.affecting ~= false end
function UnitIsFriend() return true end
function UnitIsUnit(a, b)
  return world.selfTarget == true and ((a == "target" and b == "player") or (a == "player" and b == "target"))
end
function UnitInParty() return world.inGroup ~= false end
function UnitInRaid() return nil end
function UnitHealth(unit) return world.party and world.party[unit] or world.health end
function UnitHealthMax() return world.maxHealth end
function GetCVarBool(name)
  if name == "autoSelfCast" then return world.selfCast end
end
function ChatEdit_GetActiveWindow() return NewObject("EditBox") end

-- The game's own numbers: Healing Wave descriptions are generated from the
-- model and rounded down like the game; other spells have none, so the addon
-- falls back to its data for them. Switches for later tests: rank 1 without
-- the penalty (for the probe), a mana cost talent and haste.
-- talent multiplies the described amounts; unloaded holds spell IDs whose
-- description the client has not loaded yet.
local probe = { spellbook = {}, rank1NoPenalty = false, manaScale = 1, haste = 1, talent = 1, unloaded = {} }
local function round(x) return math.floor(x + 0.5) end
C_Spell = {
  GetSpellName = function(id) return nil end, -- force the English fallback
  GetSpellTexture = function(id) return 136052 end,
  PickupSpell = function(id) log("pickup " .. id) end,
  RequestLoadSpellData = function(id) log("load " .. id) end,
  GetSpellDescription = function(id)
    local rank = ns.BySpellID[id]
    if rank and rank.spell.key == "regrowth" then -- a direct heal with a heal over time
      local res = ns.EvaluateRank(rank, level, 200)
      return ("Heals a friendly target for %d to %d and another %d over 21 sec."):format(
        math.floor(res.parts[1].low), math.floor(res.parts[1].high), math.floor(res.parts[2].amount))
    end
    if rank and rank.spell.key == "rejuvenation" and probe.rejuvenation and not probe.unloaded[id] then -- talented: longer and bigger
      local res = ns.EvaluateRank(rank, level, 200)
      return ("Heals the target for %d over %d sec."):format(
        math.floor(res.total * probe.rejuvenation.factor), probe.rejuvenation.duration)
    end
    if not rank or rank.spell.key ~= "healing-wave" or probe.unloaded[id] then return "" end
    local res = ns.EvaluateRank(rank, level, 200, (probe.rank1NoPenalty and rank.rank == 1) and 1 or nil)
    return ("Heals a friendly target for %d to %d."):format(
      math.floor(res.low * probe.talent), math.floor(res.high * probe.talent))
  end,
  GetSpellPowerCost = function(id)
    local rank = ns.BySpellID[id]
    if probe.unloaded[id] and probe.noCostUnloaded then return {} end
    local scale = (rank and rank.spell.key == "healing-wave") and probe.manaScale or 1
    return rank and { { type = 0, name = "MANA", cost = math.floor(rank.mana * scale) } } or {}
  end,
  GetSpellInfo = function(id)
    local rank = ns.BySpellID[id]
    return rank and { name = rank.spell.name, castTime = round(rank.cast * 1000 / probe.haste) } or nil
  end,
}
C_TooltipInfo = {
  GetSpellByID = function(id)
    local rank = ns.BySpellID[id]
    if not rank then return nil end
    return { lines = { { leftText = rank.spell.name, rightText = "Rank " .. rank.rank }, { leftText = rank.mana .. " Mana" } } }
  end,
}
Spell = {
  CreateFromSpellID = function(_, id)
    return {
      IsSpellEmpty = function() return ns.BySpellID[id] == nil end,
      ContinueOnSpellLoad = function(_, callback) callback() end,
    }
  end,
}
Enum = { SpellBookSpellBank = { Player = 0 }, TooltipDataType = { Spell = 1 } }
C_SpellBook = {
  IsSpellKnown = function(id) return knownIDs[id] == true end,
  IsSpellInSpellBook = function() return false end,
  GetNumSpellBookSkillLines = function() return 1 end,
  GetSpellBookSkillLineInfo = function()
    return { name = "Restoration", itemIndexOffset = 0, numSpellBookItems = #probe.spellbook }
  end,
  GetSpellBookItemInfo = function(index) return probe.spellbook[index] end,
}
function GetBuildInfo() return "1.60.1", "70959", "Nov 1 2026", 16001 end
function GetLocale() return "enUS" end
function date() return "2026-11-20 12:00" end
-- A clock the tests move by hand.
local clock = { now = 0 }
function GetTime() return clock.now end
-- Timers run at once, unless a test queues them to check what waits.
local timers = { queue = false }
C_Timer = {
  After = function(_, fn)
    if timers.queue then timers[#timers + 1] = fn else fn() end
  end,
}
-- Tickers are kept, and a test fires them by hand.
local tickers = {}
C_Timer.NewTicker = function(seconds, fn)
  assert(seconds >= 0.1, "a ticker that is not too fast")
  local ticker = { fn = fn, seconds = seconds, Cancel = function(self) self.cancelled = true end }
  tickers[#tickers + 1] = ticker
  return ticker
end
local function tick()
  local ran = 0
  for _, ticker in ipairs(tickers) do
    if not ticker.cancelled then
      ran = ran + 1
      ticker.fn()
    end
  end
  return ran
end
local function tickerSeconds() -- of the one running
  for _, ticker in ipairs(tickers) do
    if not ticker.cancelled then return ticker.seconds end
  end
end
local function flushTimers()
  timers.queue = false
  local pending = {}
  for i = 1, #timers do pending[i], timers[i] = timers[i], nil end
  for _, fn in ipairs(pending) do fn() end
  return #pending
end

local tooltipCallback
TooltipDataProcessor = {
  AddTooltipPostCall = function(dataType, fn)
    assert(dataType == Enum.TooltipDataType.Spell)
    tooltipCallback = fn
  end,
}

local actions = {}
function GetActionInfo(slot)
  if slot > 120 then error("invalid action slot") end -- a client with 120 slots
  local a = actions[slot]
  if a then return a[1], a[2], a[3] end
end
function GetMacroSpell(index) return index == 7 and knownIDs.macroSpell or nil end

-- A bar addon's button library (LibActionButton-1.0, as in Bartender4),
-- shared through LibStub. Its buttons keep their slot in .action.
local lab = { buttons = {}, callbacks = {} }
function lab:GetAllButtons()
  local all = {}
  for _, button in ipairs(self.buttons) do all[button] = true end
  return all
end
function lab.RegisterCallback(owner, event, fn)
  assert(type(owner) == "table" or type(owner) == "string", "a callback owner")
  lab.callbacks[event] = fn
end
LibStub = setmetatable({}, {
  __call = function(_, name, silent)
    if name == "LibActionButton-1.0" then return lab, 171 end
    assert(silent, "LibStub asked for a missing library without silent")
  end,
})

-- Character macros, checked against the game's limits.
local macros = {}
MAX_CHARACTER_MACROS = 18
function GetNumMacros() return 0, #macros end
function GetMacroIndexByName(name)
  for i, macro in ipairs(macros) do
    if macro.name == name then return i end
  end
  return 0
end
-- What the game would refuse is recorded (the addon's pcall would hide the error).
local function refuse(cond, what)
  if not cond then
    violations[#violations + 1] = what
    error(what)
  end
end
local function macroWindowOpen() return MacroFrame ~= nil and MacroFrame:IsVisible() end
function CreateMacro(name, icon, body, perCharacter)
  refuse(not world.combat, "CreateMacro in combat")
  refuse(not macroWindowOpen(), "CreateMacro with the macro window open")
  refuse(perCharacter == true, "macro not made per character")
  refuse(#name <= 16 and #body <= 255, "macro name or text too long")
  macros[#macros + 1] = { name = name, icon = icon, body = body }
  return #macros
end
function EditMacro(index, name, icon, body)
  refuse(not world.combat, "EditMacro in combat")
  refuse(not macroWindowOpen(), "EditMacro with the macro window open")
  local macro = macros[index]
  refuse(macro ~= nil, "EditMacro on no macro " .. tostring(index))
  macro.name, macro.icon, macro.body = name or macro.name, icon or macro.icon, body or macro.body
  return index
end
function GetMacroInfo(index)
  local macro = macros[index]
  if macro then return macro.name, macro.icon, macro.body end
end
function DeleteMacro(index)
  refuse(not world.combat, "DeleteMacro in combat")
  refuse(not macroWindowOpen(), "DeleteMacro with the macro window open")
  table.remove(macros, index)
end
function PickupMacro(index) log("pickup macro " .. index) end

-- The game's Settings window. page.items is what the addon put on its page.
local page = { items = {}, buttons = {}, titles = {} }
Settings = {
  VarType = { Boolean = "boolean", Number = "number", String = "string" },
  RegisterVerticalLayoutCategory = function(name)
    page.name = name
    return { GetID = function() return 77 end },
      { AddInitializer = function(_, item) table.insert(item.click and page.buttons or page.titles, item) end }
  end,
  RegisterProxySetting = function(category, variable, varType, name, default, get, set)
    assert(category:GetID() == 77 and variable:find("^DOWNRANKFOREVER_[%u]+$"), "a setting's category and variable")
    assert(type(default) == varType and type(get()) == varType, variable .. ": default and value are a " .. varType)
    return { variable = variable, name = name, default = default, get = get, set = set }
  end,
  CreateCheckbox = function(_, setting, tip) page.items[setting.variable] = { setting = setting, tip = tip } end,
  CreateSliderOptions = function(low, high, step)
    return { low = low, high = high, step = step, SetLabelFormatter = function(self, _, fn) self.format = fn end }
  end,
  CreateSlider = function(_, setting, options, tip)
    page.items[setting.variable] = { setting = setting, options = options, tip = tip }
  end,
  CreateControlTextContainer = function()
    local data = {}
    return { Add = function(_, value, label) data[#data + 1] = { value = value, label = label } end,
      GetData = function() return data end }
  end,
  CreateDropdown = function(_, setting, options, tip)
    page.items[setting.variable] = { setting = setting, choices = options(), tip = tip }
  end,
  RegisterAddOnCategory = function() page.registered = (page.registered or 0) + 1 end,
  OpenToCategory = function(id) page.opened = id end,
}
MinimalSliderWithSteppersMixin = { Label = { Right = 2 } }
function CreateSettingsButtonInitializer(name, text, click, tip, searchTags)
  assert(searchTags == false, "a button with search tags taints the game's options search")
  return { name = name, text = text, click = click, tip = tip }
end
function CreateSettingsListSectionHeaderInitializer(title) return { title = title } end

---------------------------------------------------------------------------
-- Load the addon
---------------------------------------------------------------------------

local files = {}
if io and io.lines then
  for line in io.lines(ADDON .. ".toc") do
    if line:match("%.lua%s*$") then files[#files + 1] = line:match("^%s*(.-)%s*$") end
  end
else -- minimal Lua builds (e.g. fengari) have no io.lines
  files = { "Data.lua", "Engine.lua", "Core.lua", "Live.lua", "Tooltip.lua", "UI.lua", "Gates.lua", "Forecast.lua", "Glow.lua", "Macros.lua",
    "Settings.lua",
    "Probe.lua" }
end
assert(#files == 12, "expected 12 files in the toc")
for _, file in ipairs(files) do
  local chunk = assert(loadfile(file))
  chunk(ADDON, ns)
end

local function spellRank(class, key, rank)
  for _, s in ipairs(ns.Spells[class]) do
    if s.key == key then return s.ranks[rank] end
  end
end

local hw1, hw3, hw5 = spellRank("SHAMAN", "healing-wave", 1), spellRank("SHAMAN", "healing-wave", 3),
  spellRank("SHAMAN", "healing-wave", 5)
local lhw1 = spellRank("SHAMAN", "lesser-healing-wave", 1)
knownIDs[hw5.id] = true  -- the client only reports the top rank
knownIDs[lhw1.id] = true
knownIDs.macroSpell = hw3.id
probe.spellbook[1] = { spellID = hw5.id, name = "Healing Wave", subName = "Rank 5" }
probe.spellbook[2] = { spellID = lhw1.id, name = "Lesser Healing Wave", subName = "Rank 1" }
probe.spellbook[3] = { spellID = 2645, name = "Ghost Wolf", subName = "" }
actions[1] = { "spell", hw1.id }
actions[2] = { "macro", 7 }
actions[3] = { "spell", hw5.id }
-- The first three default action buttons show those slots.
local barButtons = {}
for i = 1, 3 do
  barButtons[i] = NewObject("CheckButton", "ActionButton" .. i)
  barButtons[i].action = i
end

local eventFrame
for _, f in ipairs(frames) do
  if f.scripts.OnEvent then eventFrame = f end
end
assert(eventFrame, "no event frame")

local failures = 0
local function check(cond, msg)
  if not cond then
    failures = failures + 1
    print("FAIL: " .. msg)
  end
end
local function logged(pattern)
  for _, text in ipairs(output) do
    if text:find(pattern) then return true end
  end
  return false
end

-- Saved settings from an older or damaged file: wrong types are reset, valid values kept.
DownrankForeverDB = { tooltip = "yes", missing = false, rankMode = "sometimes", position = { "CENTER", 5 }, probe = 3,
  hotRefresh = 3 }
eventFrame:Fire("OnEvent", "ADDON_LOADED", ADDON)
eventFrame:Fire("OnEvent", "PLAYER_LOGIN")
check(ns.db and ns.db.tooltip == true and ns.db.rankMode == "known", "defaults applied")
check(ns.db.missing == false, "a valid saved setting is kept")
check(ns.db.position == nil and ns.db.probe == nil, "a damaged position and probe report are dropped")
ns.db.missing = true
check(ns.db.glowMinimum == 50 and ns.db.glowGroup == 3 and ns.db.hotRefreshPercent == 20 and ns.db.hotRefresh == nil,
  "the glow's defaults, and the seconds of a test version are dropped")
ns.db.glowMinimum = 0 -- most tests below light a rank at any missing health
ns.db.hotRefreshPercent = 0 -- and keep a heal over time dark until it ends
check(eventFrame.events.SPELLS_CHANGED, "SPELLS_CHANGED registered")
check(eventFrame.events.UNIT_AURA == "player,target", "UNIT_AURA registered for you and your target, got "
  .. tostring(eventFrame.events.UNIT_AURA))
check(ns.IsRankKnown(hw1) and ns.IsRankKnown(hw3), "lower ranks count as known")
check(not ns.IsRankKnown(spellRank("SHAMAN", "healing-wave", 6)), "rank 6 not known")

-- Tooltip on Healing Wave rank 1 with a party member missing 260 health.
tooltipCallback(GameTooltip, { id = hw1.id })
local tip = table.concat(GameTooltip.lines, "\n")
print("--- tooltip, Healing Wave rank 1 ---\n" .. tip)
check(tip:find("Keeps 40%% of its spell power bonus"), "tooltip shows the 40% share")
check(tip:find("Best for mana: Rank 3"), "tooltip names rank 3 as best for mana")
check(tip:find("Best HPS: Rank 5 %(175 per sec%)"), "tooltip names rank 5 as best HPS")
check(tip:find("Target missing 260: Rank 3 covers it for 80 mana"), "tooltip missing-health advice")
local lineCount = #GameTooltip.lines
tooltipCallback(GameTooltip, { id = hw1.id })
check(#GameTooltip.lines == lineCount, "no duplicate lines on a repeated post call")
GameTooltip:Fire("OnTooltipCleared")

GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = hw3.id })
print("--- tooltip, Healing Wave rank 3 ---\n" .. table.concat(GameTooltip.lines, "\n"))
check(table.concat(GameTooltip.lines, "\n"):find("Best for mana %(%+30%% vs Rank 5%)"), "rank 3 is best for mana (+30%)")
GameTooltip:Fire("OnTooltipCleared")

GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = hw5.id })
check(table.concat(GameTooltip.lines, "\n"):find("Best HPS %(175 per sec%)"), "rank 5 is the best HPS")
GameTooltip:Fire("OnTooltipCleared")

GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = 999999 })
check(#GameTooltip.lines == 0, "unknown spells get no lines")

-- A heal whose description the game has not given yet is estimated.
GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = lhw1.id })
print("--- tooltip, Lesser Healing Wave rank 1 ---\n" .. table.concat(GameTooltip.lines, "\n"))
check(table.concat(GameTooltip.lines, "\n"):find("estimated from the addon's data"),
  "a heal without a readable description says it is estimated")
GameTooltip:Fire("OnTooltipCleared")

-- Missing health with heals over time: Regrowth covers it with its direct
-- heal ("at once"), Renew with its whole total ("over time").
GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = spellRank("DRUID", "regrowth", 1).id })
tip = table.concat(GameTooltip.lines, "\n")
check(tip:find("Target missing 260: Rank %d+ covers it at once for %d+ mana"), "Regrowth covers missing health at once:\n" .. tip)
GameTooltip:Fire("OnTooltipCleared")
GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = spellRank("PRIEST", "renew", 1).id })
tip = table.concat(GameTooltip.lines, "\n")
check(tip:find("Target missing 260: Rank %d+ covers it over time for %d+ mana"), "Renew covers missing health over time:\n" .. tip)
GameTooltip:Fire("OnTooltipCleared")

-- A damage spell: school power, DPS wording.
GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = spellRank("SHAMAN", "lightning-bolt", 1).id })
tip = table.concat(GameTooltip.lines, "\n")
print("--- tooltip, Lightning Bolt rank 1 ---\n" .. tip)
check(tip:find("150 Nature damage") and tip:find("DPS"), "damage tooltip uses Nature damage power and DPS")
GameTooltip:Fire("OnTooltipCleared")

-- The game's text for a direct heal with a heal over time: only the direct
-- heal counts toward missing health.
do
  local rank = spellRank("DRUID", "regrowth", 3)
  local live = ns.EvaluateLive(rank, level, 200)
  local direct = ns.EvaluateRank(rank, level, 200).parts[1]
  check(live.source == "game" and live.instantLow == math.floor(direct.low) and ns.CoverAmount(live) == live.instantLow,
    "Regrowth's direct heal is read from its text, got " .. tostring(live.instantLow) .. " from " .. live.source)
end

-- Slash commands and the window. A saved position the client rejects
-- falls back to the center.
ns.db.position = { "NOWHERE", "CENTER", 0, 0 }
SlashCmdList.DOWNRANKFOREVER("")
local frame = DownrankForeverFrame
check(frame and frame:IsShown(), "/dr opens the window")
check(ns.db.position == nil, "a rejected window position is dropped")
local row3 = frame.rows[3]
check(row3:IsShown() and row3.cells.verdict.text:find("Best for mana"), "row 3 is best for mana")
check(frame.rows[5].cells.verdict.text:find("Best HPS"), "row 5 is best HPS")
check(frame.headers.perSecond.text == "HPS", "per-second column is HPS for a heal")
check(frame.rows[6]:IsShown() and frame.rows[6].cells.verdict.text:find("Not trained"), "row 6 not trained")
check(not frame.rows[11]:IsShown(), "row 11 hidden (10 ranks)")
check(frame.modeText.text == "Your spellbook, game numbers", "spellbook ranks with game numbers, got "
  .. tostring(frame.modeText.text))
-- 261.7 to 285.7 in the model shows as 261 to 285 in game: middle 273, not 274.
check(row3.cells.amount.text == "273", "row 3 amount from the game, got " .. tostring(row3.cells.amount.text))
print("--- summary ---\n" .. frame.summary.text)

-- A mana talent and haste show up because they come from the game.
probe.manaScale, probe.haste = 0.9, 1.15
ns.UI.Refresh()
check(row3.cells.mana.text == 72, "row 3 mana after a 10% talent, got " .. tostring(row3.cells.mana.text))
check(row3.cells.cast.text == "2.2s", "row 3 cast time with 15% haste, got " .. tostring(row3.cells.cast.text))
probe.manaScale, probe.haste = 1, 1

-- +10% healing and -5% mana talents, and rank 3's description not loaded yet:
-- its estimate is scaled to the ranks the game read and uses the game's mana,
-- so it stays the best for mana, and the advice says it leans on an estimate.
probe.talent, probe.manaScale, probe.unloaded[hw3.id] = 1.1, 0.95, true
output = {}
ns.UI.Refresh()
check(row3.cells.verdict.text:find("Best for mana"), "an unloaded rank 3 stays best for mana, got "
  .. tostring(row3.cells.verdict.text) .. " / row 2: " .. tostring(frame.rows[2].cells.verdict.text))
check(row3.cells.amount.text == "301*", "rank 3 estimate scaled by the talent, got " .. tostring(row3.cells.amount.text))
check(row3.cells.mana.text == 76, "an estimated rank still uses the game's mana, got " .. tostring(row3.cells.mana.text))
check(logged("load " .. hw3.id), "an unloaded description is requested from the client")
row3:Fire("OnEnter")
check(table.concat(GameTooltip.lines, "\n"):find("mana cost from the game"), "the row says its mana is the game's")
-- If the client has no cost yet either, the data's cost is used and the row says so.
probe.noCostUnloaded = true
ns.UI.Refresh()
check(row3.cells.mana.text == 80, "no game cost falls back to the data's, got " .. tostring(row3.cells.mana.text))
row3:Fire("OnEnter")
local rowTip = table.concat(GameTooltip.lines, "\n")
check(rowTip:find("Estimated from the addon's data") and not rowTip:find("from the game"),
  "the row does not claim the game's mana it did not get:\n" .. rowTip)
probe.noCostUnloaded = nil
ns.UI.Refresh()
check(frame.summary.text:find("scaled to the ranks the game describes"), "the summary says the estimate is scaled")
-- With no rank read at all (Lesser Healing Wave has no text), nothing is scaled.
ns.UI.Open(lhw1.spell)
check(frame.summary.text:find("%* Amount estimated from the addon's data: the game's text"),
  "the summary does not claim a scale it could not apply:\n" .. frame.summary.text)
ns.UI.Open(hw3.spell)
GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = spellRank("SHAMAN", "healing-wave", 2).id })
check(table.concat(GameTooltip.lines, "\n"):find("Some of your ranks are estimated"),
  "a read rank's tooltip says when other ranks are estimated")
GameTooltip:Fire("OnTooltipCleared")
-- The description arrives: the window refreshes with the game's number.
probe.unloaded[hw3.id] = nil
eventFrame:Fire("OnEvent", "SPELL_DATA_LOAD_RESULT", hw3.id, true)
check(row3.cells.amount.text == "301", "rank 3 read after its data loads, got " .. tostring(row3.cells.amount.text))
probe.talent, probe.manaScale = 1, 1
ns.UI.Refresh()

-- /dr numbers data shows the estimate instead.
SlashCmdList.DOWNRANKFOREVER("numbers data")
check(frame.modeText.text == "Your spellbook, estimated" and row3.cells.amount.text == "274",
  "/dr numbers data uses the estimate")
SlashCmdList.DOWNRANKFOREVER("numbers game")
check(ns.db.gameNumbers == true and row3.cells.amount.text == "273", "/dr numbers game switches back")

-- Clicking into the spell power box and out again is no what-if: the game's
-- numbers stay, and the box follows a buff or new gear.
frame.powerBox:Fire("OnEditFocusLost")
check(frame.modeText.text == "Your spellbook, game numbers", "an unchanged power box keeps the game numbers, got "
  .. tostring(frame.modeText.text))
-- A burst of buff events waits a moment and refreshes the window once (and
-- the glow once, out of combat).
GetSpellBonusHealing = function() return 300 end
timers.queue = true
for _ = 1, 3 do eventFrame:Fire("OnEvent", "UNIT_AURA", "player") end
eventFrame:Fire("OnEvent", "UNIT_AURA", "target")
check(#timers == 2 and frame.powerBox.text == "200", "buff events wait for one window and one glow refresh, queued " .. #timers)
check(flushTimers() == 2 and frame.powerBox.text == "300",
  "a buff updates the open window's spell power, got " .. tostring(frame.powerBox.text))
GetSpellBonusHealing = function() return 200 end
eventFrame:Fire("OnEvent", "PLAYER_EQUIPMENT_CHANGED")
check(frame.powerBox.text == "200", "new gear updates the open window's spell power, got " .. tostring(frame.powerBox.text))

row3:Fire("OnEnter")
check(#GameTooltip.lines > 5, "row tooltip has details")
row3:Fire("OnDragStart")
check(logged("pickup " .. hw3.id), "dragging a row picks up the spell")
row3:Fire("OnClick")
check(logged("chat insert: /cast Healing Wave%(Rank 3%)"), "shift-click inserts the macro")

-- What-if level 60 with 860 Spell Healing.
frame.levelBox.text = "60"
frame.levelBox:Fire("OnEditFocusLost")
frame.powerBox.text = "860"
frame.powerBox:Fire("OnEditFocusLost")
check(frame.modeText.text == "Ranks by level, estimated", "what-if level is estimated by learn level, got "
  .. tostring(frame.modeText.text))
check(frame.rows[10]:IsShown() and frame.rows[10].cells.rank.text == 10, "rank 10 shown at 60")
print("--- summary at 60 / 860 ---\n" .. frame.summary.text)

-- Switch spell, class and back.
SlashCmdList.DOWNRANKFOREVER("lesser healing wave")
check(frame.powerLabel.text == "Spell Healing", "power label is Spell Healing")
check(frame.powerBox.text == "860", "the typed Spell Healing applies to every heal, got " .. tostring(frame.powerBox.text))
SlashCmdList.DOWNRANKFOREVER("lightning bolt")
check(frame.powerLabel.text == "Nature damage", "power label follows a damage spell")
check(frame.powerBox.text == "150", "damage spells use their own power, not the heal override")
check(frame.headers.perSecond.text == "DPS", "per-second column is DPS for a damage spell")
local dpsRow
for _, row in ipairs(frame.rows) do
  if row:IsShown() and row.cells.verdict.text:find("DPS") then dpsRow = row end
end
check(dpsRow ~= nil, "a Lightning Bolt rank is marked best DPS")

-- Class dropdown.
local dropdown = frame.classDropdown
check(dropdown.text == "Shaman", "dropdown shows the open spell's class, got " .. tostring(dropdown.text))
local labels = {}
for _, entry in ipairs(dropdown.menuEntries) do labels[#labels + 1] = entry.text end
check(table.concat(labels, ",") == "Priest,Druid,Paladin,Shaman,Mage,Warlock",
  "dropdown lists the six classes, got " .. table.concat(labels, ","))
dropdown.menuEntries[1].select()
check(dropdown.text == "Priest" and frame.spellButtons[1].text.text == "Lesser Heal",
  "picking Priest shows priest heals, got " .. tostring(dropdown.text))
check(frame.modeText.text == "Ranks by level, estimated", "another class is estimated")
-- Every spell of every class renders.
for _, entry in ipairs(dropdown.menuEntries) do
  entry.select()
  for _, button in ipairs(frame.spellButtons) do
    if button:IsShown() then button:Fire("OnClick") end
  end
end
check(dropdown.text == "Warlock", "last pick was Warlock")
SlashCmdList.DOWNRANKFOREVER("") -- close
check(not frame:IsShown(), "/dr toggles the window closed")

SlashCmdList.DOWNRANKFOREVER("help")
SlashCmdList.DOWNRANKFOREVER("tooltip")
check(ns.db.tooltip == false, "/dr tooltip toggles off")
SlashCmdList.DOWNRANKFOREVER("tooltip")
SlashCmdList.DOWNRANKFOREVER("mode level")
check(ns.db.rankMode == "level", "/dr mode level")
SlashCmdList.DOWNRANKFOREVER("mode known")
SlashCmdList.DOWNRANKFOREVER("nonsense words")
check(logged("unknown command or spell"), "unknown input is reported")
-- Typed text is echoed as typed: "|" is doubled, so it cannot start a colour,
-- link or texture escape code in the chat line.
check(ns.Quote("a|cffff0000b|r") == '"a||cffff0000b||r"', "ns.Quote doubles |")
check(ns.Quote("a||b") == '"a||b"', "ns.Quote keeps a | the chat box already escaped as one")
output = {}
SlashCmdList.DOWNRANKFOREVER("|Hspell:1|h[x]|h")
check(logged('"||Hspell:1||h%[x%]||h"') and not logged('"|H'), "unknown input is echoed with | doubled")

-- on/off set a setting instead of toggling it; arguments ignore case.
SlashCmdList.DOWNRANKFOREVER("tooltip on")
check(ns.db.tooltip == true, "/dr tooltip on keeps it on")
SlashCmdList.DOWNRANKFOREVER("missing OFF")
SlashCmdList.DOWNRANKFOREVER("missing off")
check(ns.db.missing == false, "/dr missing off twice leaves it off")
SlashCmdList.DOWNRANKFOREVER("missing")
check(ns.db.missing == true, "/dr missing alone toggles")
output = {}
SlashCmdList.DOWNRANKFOREVER("alerts maybe")
check(ns.db.alerts == true and logged("usage: /dr alerts"), "/dr alerts maybe prints usage")
SlashCmdList.DOWNRANKFOREVER("mode Level")
check(ns.db.rankMode == "level", "/dr mode Level")
SlashCmdList.DOWNRANKFOREVER("mode known")
SlashCmdList.DOWNRANKFOREVER("numbers Data")
check(ns.db.gameNumbers == false, "/dr numbers Data")
SlashCmdList.DOWNRANKFOREVER("numbers game")
output = {}
SlashCmdList.DOWNRANKFOREVER("mode")
SlashCmdList.DOWNRANKFOREVER("numbers")
check(logged("usage: /dr mode") and logged("usage: /dr numbers") and not logged("unknown command"),
  "/dr mode and /dr numbers without a choice print usage")

-- Action bar check.
output = {}
SlashCmdList.DOWNRANKFOREVER("check")
print("--- /dr check ---\n" .. table.concat(output, "\n"))
check(logged("Healing Wave %(Rank 1%) keeps 40%%"), "bar check flags rank 1")
check(not logged("Rank 5%)"), "bar check ignores the full-bonus top rank")

-- Level up: alerts run at the new level.
output = {}
level = 31
eventFrame:Fire("OnEvent", "PLAYER_LEVEL_UP", 31)
check(logged("Level 31") and logged("keeps 35%%"), "level-up alert at 31")
eventFrame:Fire("OnEvent", "SPELLS_CHANGED")
eventFrame:Fire("OnEvent", "PLAYER_EQUIPMENT_CHANGED")

---------------------------------------------------------------------------
-- One-button helpers
---------------------------------------------------------------------------

level = 30
ns.RefreshKnown()
world.health, world.target = 740, true -- a party member missing 260
local function litButtons()
  local lit = {}
  for i, button in ipairs(barButtons) do
    if ns.Glow.IsLit(button) then lit[#lit + 1] = i end
  end
  return table.concat(lit, ",")
end

-- Glow. The bars hold rank 1 (button 1), rank 3 through a macro (button 2) and rank 5 (button 3).
SlashCmdList.DOWNRANKFOREVER("helper glow")
check(litButtons() == "2", "260 missing lights rank 3, the cheapest rank on the bars that covers it, got " .. litButtons())
world.health = 100
ns.Glow.Request()
check(litButtons() == "3", "900 missing: no rank covers it, so the biggest (rank 5) is lit, got " .. litButtons())
world.health = 1000
ns.Glow.Request()
check(litButtons() == "", "full health lights nothing, got " .. litButtons())

-- Without a friendly target the heal goes to you.
world.health, world.target = 740, false
ns.Glow.Request()
check(litButtons() == "2", "no target: your own missing health, got " .. litButtons())
GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = hw1.id })
check(table.concat(GameTooltip.lines, "\n"):find("You are missing 260: Rank 3"), "the tooltip speaks of you without a target")
GameTooltip:Fire("OnTooltipCleared")
-- Forever reports the self-cast setting as off, yet a heal without a target lands on you.
world.selfCast = false
ns.Glow.Request()
check(litButtons() == "2", "no target follows your own health even when self-cast reads as off, got " .. litButtons())
world.selfCast, world.target = true, true

-- Health the game keeps secret counts as unknown.
issecretvalue = function() return true end
ns.Glow.Request()
check(litButtons() == "", "secret health lights nothing")
issecretvalue = nil

SlashCmdList.DOWNRANKFOREVER("helper off")
check(ns.db.helper == "off" and litButtons() == "", "/dr helper off clears the glow")
output = {}
SlashCmdList.DOWNRANKFOREVER("helper")
check(logged("3 default action buttons and 0 from bar addons found, 3 heal ranks on them"), "/dr helper reports what it found")
SlashCmdList.DOWNRANKFOREVER("helper glow")
check(litButtons() == "2", "/dr helper glow lights it again")

-- Macros.
local hw = hw1.spell
local hw6 = spellRank("SHAMAN", "healing-wave", 6)
check(ns.Macros.Name(hw) == "DR Healing Wave", "macro name")
check(ns.Macros.Name(lhw1.spell) == "DR LHW", "a long name shortens to initials, got " .. ns.Macros.Name(lhw1.spell))
output = {}
SlashCmdList.DOWNRANKFOREVER("macro healing wave")
local function hwMacro() return macros[GetMacroIndexByName("DR Healing Wave")] end
check(hwMacro() and hwMacro().body
  == "#showtooltip\n/cast [mod:shift] Healing Wave(Rank 5); [mod:ctrl] Healing Wave(Rank 1); Healing Wave(Rank 3)",
  "macro text, got " .. tostring(hwMacro() and hwMacro().body))
check(ns.charDB.macros["healing-wave"] == "DR Healing Wave", "the macro is kept up to date under its name")
check(ns.db.helper == "both", "making a macro turns the macro helper on next to the glow")
check(logged("pickup macro"), "the new macro goes on the cursor")

-- A rank learned in combat: the macro changes once combat ends.
level, knownIDs[hw6.id] = 32, true
world.combat = true
eventFrame:Fire("OnEvent", "SPELLS_CHANGED")
check(hwMacro().body:find("%[mod:shift%] Healing Wave%(Rank 5%)"), "no edit in combat")
check(ns.Macros.StatusText():find("an update waits for the end of combat"), "status says the update waits")
world.combat = false
eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
check(hwMacro().body:find("%[mod:shift%] Healing Wave%(Rank 6%)"),
  "after combat Shift casts the new top rank, got " .. hwMacro().body)

-- Not while the macro window is open; once it closes.
level, knownIDs[hw6.id] = 30, nil
MacroFrame = NewObject("Frame", "MacroFrame")
eventFrame:Fire("OnEvent", "SPELLS_CHANGED")
check(hwMacro().body:find("Rank 6"), "no edit while the macro window is open")
MacroFrame:Hide()
check(not hwMacro().body:find("Rank 6"), "edited when the macro window closes, got " .. hwMacro().body)
MacroFrame = nil

-- Right after login the game may report no macros at all: a missing macro
-- then is not taken as deleted.
table.remove(macros, GetMacroIndexByName("DR Healing Wave"))
check(#macros == 0, "no macros left")
eventFrame:Fire("OnEvent", "SPELLS_CHANGED")
check(ns.charDB.macros["healing-wave"] == "DR Healing Wave", "with no macros loaded, a missing macro stays kept")

-- A macro you delete is not made again behind your back.
macros[1] = { name = "Mount", icon = 1, body = "/cast Ghost Wolf" } -- one of your own
output = {}
eventFrame:Fire("OnEvent", "SPELLS_CHANGED")
check(ns.charDB.macros["healing-wave"] == nil and logged("was deleted"), "a deleted macro is no longer kept")
check(GetMacroIndexByName("DR Healing Wave") == 0, "and is not made again")
table.remove(macros, 1)

SlashCmdList.DOWNRANKFOREVER("macro healing wave")
check(GetMacroIndexByName("DR Healing Wave") > 0, "made again on request")
output = {}
SlashCmdList.DOWNRANKFOREVER("macro list")
check(logged("DR Healing Wave: no modifier Rank 3, Shift Rank 5, Ctrl Rank 1"), "/dr macro list")
SlashCmdList.DOWNRANKFOREVER("macro remove healing wave")
check(GetMacroIndexByName("DR Healing Wave") == 0 and ns.charDB.macros["healing-wave"] == nil,
  "/dr macro remove deletes it")

world.combat = true
output = {}
SlashCmdList.DOWNRANKFOREVER("macro healing wave")
check(logged("out of combat") and #macros == 0, "no macro made in combat")
world.combat = false
output = {}
SlashCmdList.DOWNRANKFOREVER("macro flash heal")
check(logged("not a spell of your class") and #macros == 0, "no macro for another class's spell")

-- Health events reach the glow, for you and your target only.
world.health = 740
ns.Glow.Request()
check(litButtons() == "2", "lit before the health events")
world.health = 100
eventFrame:Fire("OnEvent", "UNIT_HEALTH", "raid5")
check(litButtons() == "2", "another unit's health event is ignored")
eventFrame:Fire("OnEvent", "UNIT_HEALTH", "target")
check(litButtons() == "3", "the target's health event updates the glow, got " .. litButtons())

-- The analysis cache: a talent the addon was not told about counts after 5 seconds.
clock.now = 100
world.health = 700 -- missing 300: rank 3 heals at least 261, rank 5 at least 499
ns.Glow.Invalidate()
check(litButtons() == "3", "300 missing: rank 5, got " .. litButtons())
probe.talent = 1.2 -- rank 3 now heals at least 313
ns.Glow.Request()
check(litButtons() == "3", "within 5 seconds the cached amounts stay")
clock.now = 106
ns.Glow.Request()
check(litButtons() == "2", "after 5 seconds the new amounts count: rank 3, got " .. litButtons())
probe.talent, world.health = 1, 740
ns.Glow.Invalidate()

-- An error while working out the glow is reported once and turns it off.
local realAnalyze = ns.AnalyzeForPlayer
ns.AnalyzeForPlayer = function() error("test failure") end
output = {}
ns.Glow.Invalidate()
ns.Glow.Invalidate()
local glowErrors = 0
for _, text in ipairs(output) do
  if text:find("glow error") then glowErrors = glowErrors + 1 end
end
check(glowErrors == 1 and litButtons() == "", "a glow error is reported once and clears the glow, got "
  .. glowErrors .. " reports")
ns.AnalyzeForPlayer = realAnalyze
ns.Glow.Invalidate()

-- In combat Forever hides spell power and the spell's own numbers too (a
-- hidden number fails on arithmetic, as this stand-in does). The ranks are
-- then worked out with what the game showed before the fight: spell power,
-- descriptions (with talents), mana costs and cast times.
local hidden = setmetatable({}, { __tostring = function() return "secret" end })
local realHealing, realSpell = GetSpellBonusHealing, C_Spell
issecretvalue = function(value) return value == hidden end
check(litButtons() == "2" and ns.GetPlayerPower(hw1.spell) == 200, "out of combat the glow lights rank 3")
local before = ns.AnalyzeForPlayer(hw1.spell).results[3]
world.combat = true
GetSpellBonusHealing = function() return hidden end
C_Spell = setmetatable({
  GetSpellDescription = function() return hidden end,
  GetSpellPowerCost = function() return { { type = hidden, name = hidden, cost = hidden } } end,
  GetSpellInfo = function() return { castTime = hidden } end,
}, { __index = realSpell })
ns.Glow.Invalidate()
check(litButtons() == "2", "in combat with spell power and spell numbers hidden, rank 3 still lights, got " .. litButtons())
local inCombat = ns.AnalyzeForPlayer(hw1.spell).results[3]
check(ns.GetPlayerPower(hw1.spell) == 200 and inCombat.source == "game" and inCombat.total == before.total
  and inCombat.mana == before.mana and inCombat.cast == before.cast,
  "the game's numbers from before the fight are used, got " .. inCombat.source .. " " .. inCombat.total)
local neverShown = ns.AnalyzeForPlayer(lhw1.spell).results[1]
check(neverShown.source == "data" and neverShown.fromGear > 0,
  "a spell the game never described uses the data, with the spell power from before the fight")
GetSpellBonusHealing, C_Spell, issecretvalue = realHealing, realSpell, nil
world.combat = false
ns.Glow.Invalidate()
check(litButtons() == "2", "the glow recovers")

-- One failing event handler does not stop the next one.
local errorsBefore = #handlerErrors
local secondRan = 0
output = {}
ns.OnEvent("DRF_TEST_EVENT", function() error("first handler fails") end)
ns.OnEvent("DRF_TEST_EVENT", function() secondRan = secondRan + 1 end)
eventFrame:Fire("OnEvent", "DRF_TEST_EVENT")
eventFrame:Fire("OnEvent", "DRF_TEST_EVENT")
check(secondRan == 2 and #handlerErrors == errorsBefore + 1 and handlerErrors[#handlerErrors]:find("first handler fails"),
  "a failing handler is reported once and the next handler still runs")
check(logged("error, please report it: .*first handler fails"), "and the report shows in chat")

-- An error while reading health is reported, not taken for hidden health.
local realDead = UnitIsDeadOrGhost
UnitIsDeadOrGhost = function() error("health reading broke") end
local _, _, why = ns.HealTarget()
check(why == "unknown" and logged("please report it: .*health reading broke"), "a health bug is reported, got " .. tostring(why))
UnitIsDeadOrGhost = function() error("attempt to compare a secret value") end
_, _, why = ns.HealTarget()
check(why == "hidden", "a hidden value in a test counts as hidden health, got " .. tostring(why))
UnitIsDeadOrGhost = realDead

-- Macros name trained ranks only, even when /dr mode counts every rank up to your level.
SlashCmdList.DOWNRANKFOREVER("mode level")
level = 32 -- rank 6 is learnable at 32 but not trained
ns.RefreshKnown()
SlashCmdList.DOWNRANKFOREVER("macro healing wave")
check(hwMacro() and not hwMacro().body:find("Rank 6"),
  "a macro never names an untrained rank, got " .. tostring(hwMacro() and hwMacro().body))
SlashCmdList.DOWNRANKFOREVER("macro remove healing wave")
SlashCmdList.DOWNRANKFOREVER("mode known")
level = 30
ns.RefreshKnown()

-- Nothing changes while the macro window is open.
MacroFrame = NewObject("Frame", "MacroFrame")
output = {}
SlashCmdList.DOWNRANKFOREVER("macro healing wave")
check(#macros == 0 and logged("close the macro window first"), "no macro made while the macro window is open")
MacroFrame:Hide()
MacroFrame = nil

-- Full character macro slots.
for i = 1, 18 do macros[i] = { name = "M" .. i, icon = 1, body = "" } end
output = {}
SlashCmdList.DOWNRANKFOREVER("macro healing wave")
check(logged("character macros are full %(18 of 18%)") and GetMacroIndexByName("DR Healing Wave") == 0,
  "full macro slots are reported")
for i = #macros, 1, -1 do macros[i] = nil end

-- Names cut to 16 bytes stay whole characters, without a trailing space, and do not clash.
local function fakeSpell(key, name) return { key = key, name = name, kind = "heal", ranks = { { id = 999900 } } } end
local pain, death = fakeSpell("swp", "Слово Тьмы: Боль"), fakeSpell("swd", "Слово Тьмы: Смерть")
check(ns.Macros.Name(pain) == "DR Слово Т" and ns.Macros.Name(death) == "DR Слово Т", "both cut to the same name")
ns.charDB.macros.swp = ns.Macros.NameFor(pain)
local deathName = ns.Macros.NameFor(death)
check(deathName == "DR Слово2", "a clash gets a digit, got " .. tostring(deathName))
ns.charDB.macros.swp = nil
check(ns.Macros.Name(fakeSpell("hf", "Святой огонь")) == "DR Святой", "no trailing space")

-- Only a plain client name reaches macro text. A line break would add a line
-- (such as /run) to the macro and "|" starts an escape code, so such a name,
-- or an empty one, falls back to the data's name.
local realGetSpellName = C_Spell.GetSpellName
for _, bad in ipairs({ "Heal\n/run print(1)", "Heal\r/run print(1)", "Heal|cffff0000", "Heal\0", "" }) do
  C_Spell.GetSpellName = function() return bad end
  check(ns.GetSpellName(fakeSpell("plain", "Healing Wave")) == "Healing Wave",
    ("the client name %q falls back to the data's name"):format(bad))
end
for _, good in ipairs({ "Onde de soins", "Слово Тьмы: Боль", "治疗波" }) do
  C_Spell.GetSpellName = function() return good end
  check(ns.GetSpellName(fakeSpell("plain", "Healing Wave")) == good, "the plain client name " .. good .. " is used")
end
local realIsSecret = issecretvalue
issecretvalue = function(value) return value == "Hidden" end
C_Spell.GetSpellName = function() return "Hidden" end
check(ns.GetSpellName(fakeSpell("plain", "Healing Wave")) == "Healing Wave", "a hidden client name falls back")
issecretvalue = realIsSecret
-- The client's word for "Rank" goes into macro text too.
local realRank = RANK
for _, bad in ipairs({ "Rank\n/run print(1)", "Rang|r", "", 7 }) do
  RANK = bad
  check(ns.RankLabel({ rank = 2 }) == "Rank 2", ("the rank word %q falls back to Rank"):format(tostring(bad)))
end
RANK = "Ранг"
check(ns.RankLabel({ rank = 2 }) == "Ранг 2", "a plain rank word is used")
RANK = realRank
C_Spell.GetSpellName = function() return "Heal\n/run print(1)" end
local tricky = fakeSpell("tricky", "Healing Wave")
local trickyRes = { rank = { rank = 1, spell = tricky }, available = true, verdict = "best" }
local trickyBody = ns.Macros.Body(tricky, { best = trickyRes, results = { trickyRes } })
check(trickyBody == "#showtooltip\n/cast Healing Wave(Rank 1)", "macro text holds no line from a spell name, got "
  .. tostring(trickyBody))
C_Spell.GetSpellName = realGetSpellName

-- Macro text over the game's 255 characters falls back to the best rank alone.
local long = fakeSpell("long", string.rep("Heal ", 30))
local function fakeRes(n, verdict) return { rank = { rank = n, spell = long }, available = true, verdict = verdict } end
local longBest, longFast = fakeRes(2, "best"), fakeRes(3, "fastest")
local longBody = ns.Macros.Body(long, { best = longBest, fastest = longFast, results = { fakeRes(1, "keep"), longBest, longFast } })
check(#longBody <= 255 and not longBody:find("mod:") and longBody:find("%(Rank 2%)$"),
  "long macro text keeps only the best rank")

-- Removing a spell's macro never deletes another spell's macro with the same cut name.
ns.charDB.macros.swp = "DR Слово Т"
macros[1] = { name = "DR Слово Т", icon = 1, body = "/cast Pain" }
output = {}
ns.Macros.Remove(death)
check(GetMacroIndexByName("DR Слово Т") == 1 and ns.charDB.macros.swp == "DR Слово Т" and logged("there is no macro for"),
  "removing Death leaves Pain's macro alone")
ns.charDB.macros.swp = nil
table.remove(macros, 1)

-- A macro saved as true by an early test version gets its name at login.
SlashCmdList.DOWNRANKFOREVER("macro healing wave")
ns.charDB.macros["healing-wave"] = true
eventFrame:Fire("OnEvent", "PLAYER_LOGIN")
check(ns.charDB.macros["healing-wave"] == "DR Healing Wave", "an old saved entry is upgraded, got "
  .. tostring(ns.charDB.macros["healing-wave"]))

-- Removing waits while the macro window is open.
MacroFrame = NewObject("Frame", "MacroFrame")
output = {}
SlashCmdList.DOWNRANKFOREVER("macro remove healing wave")
check(GetMacroIndexByName("DR Healing Wave") > 0 and logged("close the macro window first"),
  "no macro deleted while the macro window is open")
MacroFrame:Hide()
MacroFrame = nil
SlashCmdList.DOWNRANKFOREVER("macro remove healing wave")
check(GetMacroIndexByName("DR Healing Wave") == 0, "removed once the window is closed")

-- The glow skips a rank on your bars that you have not trained.
local hw6Button = NewObject("CheckButton", "ActionButton4")
hw6Button.action, actions[4], barButtons[4] = 4, { "spell", hw6.id }, hw6Button
eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED") -- rescans the bars
world.health = 100 -- missing 900: none covers it; the biggest trained rank is rank 5
ns.Glow.Invalidate()
check(litButtons() == "3", "an untrained rank on the bars is never lit, got " .. litButtons())
hw6Button:Hide()
actions[4], barButtons[4] = nil, nil
eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")

-- Targeting yourself counts as you.
world.health, world.selfTarget = 740, true
GameTooltip:ClearLines()
tooltipCallback(GameTooltip, { id = hw1.id })
check(table.concat(GameTooltip.lines, "\n"):find("You are missing 260"), "targeting yourself: the tooltip speaks of you")
GameTooltip:Fire("OnTooltipCleared")
world.selfTarget = false

-- What changes the amounts brings the glow up to date; unrelated spell data does not.
world.health = 700 -- missing 300: rank 5 now; rank 3 covers it with a 20% talent
ns.Glow.Invalidate()
check(litButtons() == "3", "300 missing: rank 5")
probe.talent = 1.2
eventFrame:Fire("OnEvent", "SPELL_DATA_LOAD_RESULT", 12345, true)
check(litButtons() == "3", "data for an unrelated spell changes nothing")
eventFrame:Fire("OnEvent", "SPELL_DATA_LOAD_RESULT", hw3.id, true)
check(litButtons() == "2", "data for one of your ranks refreshes the glow, got " .. litButtons())
probe.talent = 1
eventFrame:Fire("OnEvent", "PLAYER_EQUIPMENT_CHANGED")
check(litButtons() == "3", "a gear change refreshes the glow, got " .. litButtons())
probe.talent = 1.2
SlashCmdList.DOWNRANKFOREVER("numbers game")
check(litButtons() == "2", "/dr numbers refreshes the glow, got " .. litButtons())
probe.talent = 1
SlashCmdList.DOWNRANKFOREVER("mode known")
check(litButtons() == "3", "/dr mode refreshes the glow, got " .. litButtons())

-- /dr helper says when the game hides health.
issecretvalue = function() return true end
ns.Glow.Request()
output = {}
SlashCmdList.DOWNRANKFOREVER("helper")
check(logged("hides that health"), "/dr helper says health is hidden")
issecretvalue = nil
world.health = 740
ns.Glow.Request()

-- Forever hides current health even out of combat, but not the maximum. The
-- glow then hands the game one step curve per button; the game turns the
-- hidden health into each button's alpha. Here the mock plays the game.
local curvesMade = 0
C_CurveUtil = {
  CreateCurve = function()
    curvesMade = curvesMade + 1
    local curve = { points = {} }
    function curve:SetType(curveType) self.type = curveType end
    function curve:AddPoint(x, y)
      local last = self.points[#self.points]
      refuse(not last or x > last[1], "curve points out of order")
      self.points[#self.points + 1] = { x, y }
    end
    return curve
  end,
}
Enum.LuaCurveType = { Linear = 0, Step = 1 }
function UnitHealthPercent(unit, usePredicted, curve)
  local percent = world.health / world.maxHealth
  if not curve then return percent end
  refuse(curve.type == Enum.LuaCurveType.Step, "a step curve")
  local value = 0 -- a step holds its value from its point to the next one
  for _, point in ipairs(curve.points) do
    if percent >= point[1] then value = point[2] end
  end
  return value
end
issecretvalue = function(value) return value == world.health and value ~= world.maxHealth end
local function alphas()
  local out = {}
  for i = 1, 3 do out[i] = tostring(ns.Glow.TestAlpha(barButtons[i]) or "-") end
  return table.concat(out, ",")
end
-- Bars: rank 1 (heals 70), rank 3 (261), rank 5 (499); maximum health 1000.
world.health = 740 -- missing 260
ns.Glow.Invalidate()
check(alphas() == "0,1,0", "hidden health, 260 missing: the game lights rank 3, got " .. alphas())
world.health = 950 -- missing 50
ns.Glow.Request()
check(alphas() == "1,0,0", "50 missing: rank 1, got " .. alphas())
world.health = 600 -- missing 400: only rank 5 covers it
ns.Glow.Request()
check(alphas() == "0,0,1", "400 missing: rank 5, got " .. alphas())
world.health = 300 -- missing 700: none covers it, the biggest
ns.Glow.Request()
check(alphas() == "0,0,1", "700 missing: the biggest, rank 5, got " .. alphas())
world.health = 740
eventFrame:Fire("OnEvent", "UNIT_HEALTH", "target")
check(alphas() == "0,1,0", "a health event asks the game again, got " .. alphas())
world.target = false -- no target: your own health, hidden the same way
eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
check(alphas() == "0,1,0", "no target: the curves follow your own health, got " .. alphas())
world.target = true

-- An enemy targeted: the heal goes to you, so the curves follow your health.
world.friendly = false
eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
check(alphas() == "0,1,0", "enemy target: the curves follow your own health, got " .. alphas())
check(ns.Glow.DebugText():find("^glow: curves, unit player %(hidden%), max health 1000"),
  "the glow's record shows the curves on you, got " .. ns.Glow.DebugText())
world.friendly = true

-- A friendly target outside your group: the game evaluates the curves, so it glows too.
world.inGroup = false
eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
check(alphas() == "0,1,0", "friendly target outside the group: curves, got " .. alphas())
check(ns.Glow.DebugText():find("unit target %(hidden%)"), "the record shows the target")
world.inGroup = true

-- A curve the game refuses is counted, with its error.
local realPercent = UnitHealthPercent
UnitHealthPercent = function() error("not allowed here") end
ns.Glow.Request()
check(alphas() == "0,0,0" and ns.Glow.DebugText():find("3 curve and 0 brightness refusals")
  and ns.Glow.DebugText():find("last: curve: .*not allowed here"), "refusals are recorded, got " .. ns.Glow.DebugText())
UnitHealthPercent = realPercent
ns.Glow.Request()
check(alphas() == "0,1,0", "the glow comes back")

-- In combat the game may refuse or hide what a slot holds: the glow uses
-- the ranks it read there before.
world.combat = true
local realActionInfo = GetActionInfo
GetActionInfo = function() error("not in combat") end
ns.Glow.Request()
check(alphas() == "0,1,0", "in combat with refused slots, the remembered ranks glow, got " .. alphas())
check(table.concat(ns.Glow.BarLines(), "\n"):find("last scan in combat: [^\n]*the slots hold error 3; 0 in the addon's data,"
  .. " 0 heal ranks read, 3 remembered"), "the scan says the ranks came from memory, got "
  .. table.concat(ns.Glow.BarLines(), "\n"))
GetActionInfo = realActionInfo
local slotHiding = issecretvalue
issecretvalue = function(value) return value == "spell" or value == "macro" or slotHiding(value) end
ns.Glow.Request()
check(alphas() == "0,1,0", "in combat with secret slots, the remembered ranks glow, got " .. alphas())
issecretvalue = slotHiding
-- A slot that reads as another spell in combat is not overruled by memory.
actions[1] = { "spell", 2645 }
ns.Glow.Request()
check(alphas():sub(1, 1) == "-", "a slot now holding another spell does not glow, got " .. alphas())
actions[1] = { "spell", hw1.id }
-- A heal dragged off the bar in combat: the slot reads empty, so it stops glowing.
GetActionInfo = function() return nil end
ns.Glow.Request()
check(alphas() == "-,-,-", "slots that read empty in combat do not glow, got " .. alphas())
GetActionInfo = realActionInfo
world.combat = false
eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
check(alphas() == "0,1,0", "out of combat the slots are read again, got " .. alphas())
-- Out of combat, a slot the game does not answer for keeps its memory.
GetActionInfo = function() error("not now") end
ns.Glow.Request()
GetActionInfo = realActionInfo
check(table.concat(ns.Glow.BarLines(), "\n"):find("3 slots remembered with a heal rank"),
  "an unanswered slot is not forgotten, got " .. table.concat(ns.Glow.BarLines(), "\n"))
ns.Glow.Request()

-- Bartender4 hides the default bars and shows its own buttons, made by
-- LibActionButton: the glow finds them through the library.
check(lab.callbacks.OnButtonCreated and lab.callbacks.OnButtonUpdate, "the glow listens to the button library")
for i = 1, 3 do
  barButtons[i].shown = false
  local button = NewObject("CheckButton", "BT4Button" .. i)
  button.action = i
  lab.buttons[i] = button
end
lab.callbacks.OnButtonCreated("OnButtonCreated", lab.buttons[3])
local function labAlphas()
  local out = {}
  for i = 1, 3 do out[i] = tostring(ns.Glow.TestAlpha(lab.buttons[i]) or "-") end
  return table.concat(out, ",")
end
check(labAlphas() == "0,1,0" and alphas() == "-,-,-", "Bartender's buttons glow, the hidden default ones not, got "
  .. labAlphas() .. " and " .. alphas())
output = {}
SlashCmdList.DOWNRANKFOREVER("helper")
check(logged("and 3 from bar addons found"), "/dr helper counts the bar addon's buttons")
-- A form switch pages the bar in combat: the library updates the button's slot.
world.combat = true
lab.buttons[3].action = 73 -- a form's page, without heals
lab.callbacks.OnButtonUpdate("OnButtonUpdate", lab.buttons[3])
check(labAlphas() == "0,1,-", "a paged button follows its new slot, got " .. labAlphas())
world.combat = false
lab.buttons[3].action = 3
lab.buttons = {}
for i = 1, 3 do barButtons[i].shown = true end
eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
check(alphas() == "0,1,0", "back on the default bars, got " .. alphas())
output = {}
SlashCmdList.DOWNRANKFOREVER("health")
check(logged("glow: curves"), "/dr health includes the glow's record")
local function savedOf(kind)
  local found = {}
  for _, entry in ipairs(ns.db.healthChecks or {}) do
    if entry.kind == kind then found[#found + 1] = entry end
  end
  return found
end
local healthSaved = savedOf("health")
local savedText = healthSaved[1] and table.concat(healthSaved[1].lines, "\n") or ""
check(#healthSaved == 1 and savedText:find("\nglow: curves") and savedText:find("\nbars: 3 heal ranks on visible buttons")
  and savedText:find("shapeshift form: "), "and saves it, with the glow's record and the bars")
check(savedText:find("last scan out of combat: [^\n]*, %d+ buttons, 3 visible, 3 with a slot; the slots hold macro 1,"
  .. " spell 2; 3 in the addon's data, 3 heal ranks read, 0 remembered") and savedText:find("\nlast scan in combat: "),
  "the bar lines count each step of the scan, got " .. savedText)
check(savedText:find("3 slots remembered with a heal rank")
  and savedText:find("slot 1 remembered Healing Wave rank 1: the game says now spell %d+ nil; shown on ActionButton1")
  and savedText:find("slot 2 remembered Healing Wave rank 3: the game says now macro 7 nil; shown on ActionButton2"),
  "the bar lines say what each remembered heal slot holds, got " .. savedText)
-- The game might hide what a slot holds: that shows as secret.
local curveHidingNow = issecretvalue
issecretvalue = function(value) return value == hw1.id or curveHidingNow(value) end
check(table.concat(ns.Glow.BarLines(), "\n"):find("the game says now spell secret"), "a hidden action slot shows as secret")
issecretvalue = curveHidingNow
output = {}
SlashCmdList.DOWNRANKFOREVER("helper")
check(#savedOf("helper") >= 1 and savedOf("helper")[#savedOf("helper")].lines[2]:find("^glow: "),
  "/dr helper saves its lines too")

-- A failing check saves its error, so it reaches the developers.
local realHealTarget = ns.HealTarget
ns.HealTarget = function() error("health check broke") end
output = {}
SlashCmdList.DOWNRANKFOREVER("health")
ns.HealTarget = realHealTarget
local failed = savedOf("health")
check(failed[#failed].lines[1]:find("the check failed: .*health check broke") and logged("please report it"),
  "a failing /dr health saves and reports its error")

-- A hidden value is never written to disk as is.
local curveHiding = issecretvalue
issecretvalue = function(value) return value == "a hidden line" end
local entry = ns.SaveCheck("test", { "a hidden line", "a plain line" })
issecretvalue = curveHiding
check(entry.lines[1] == "(hidden by the game)" and entry.lines[2] == "a plain line", "hidden lines are saved as plain text")
ns.db.healthChecks = nil
world.target = true
-- A new maximum health needs new curves: one per button, then reused, also
-- after the ranks are worked out again.
curvesMade = 0
world.maxHealth = 1001 -- 740 health: missing 261, exactly what rank 3 heals
eventFrame:Fire("OnEvent", "UNIT_MAXHEALTH", "target")
local made = curvesMade
eventFrame:Fire("OnEvent", "UNIT_HEALTH", "target")
ns.Glow.Invalidate()
check(made == 3 and curvesMade == made, "one curve per button, made once and reused, made " .. curvesMade)
check(alphas() == "0,1,0", "a rank that heals exactly what is missing is picked, got " .. alphas())
world.maxHealth = 1000
ns.Glow.Request()
output = {}
SlashCmdList.DOWNRANKFOREVER("helper")
check(logged("it lights the right one itself"), "/dr helper says the game lights the button")
world.health = 1000 -- full: nothing shows
ns.Glow.Request()
check(alphas() == "-,-,-", "full health shows nothing, got " .. alphas())
issecretvalue = function() return true end -- the maximum hidden too (a party member): no curves
world.health = 740
ns.Glow.Request()
check(alphas() == "-,-,-", "with the maximum hidden too and no gates, nothing shows")

-- Two ranks that heal the same: the cheaper is picked, also above what any
-- heals, and each rank gets one band.
do
  local small = { mana = 20, rank = { rank = 1 }, instantLow = 100 }
  local dear = { mana = 60, rank = { rank = 2 }, instantLow = 300 }
  local cheap = { mana = 50, rank = { rank = 3 }, instantLow = 300 }
  for _, order in ipairs({ { small, dear, cheap }, { cheap, dear, small }, { dear, small, cheap } }) do
    local bands = ns.Glow.MissingBands(order)
    check(bands[small][1] == 0 and bands[small][2] == 100, "tie: the small rank's band is (0, 100]")
    check(bands[cheap][1] == 100 and bands[cheap][2] == nil, "tie: the cheaper big rank takes the rest")
    check(bands[dear] == nil, "tie: the dearer big rank is never picked")
    local results, ranks = {}, {}
    for i, res in ipairs(order) do
      res.available, res.rank.index = true, i
      results[i] = res
      ranks[res.rank] = {}
    end
    check(ns.Glow.Pick({ results = results }, ranks, 500) == cheap, "tie: Pick takes the cheaper biggest too")
  end
end

-- A pure heal over time (Rejuvenation) is picked by its whole total; a heal
-- with one on top (Regrowth) by its direct heal.
do
  local rejuv1 = ns.EvaluateRank(ns.BySpellID[774], 20, 0)
  check(rejuv1.instantLow == nil and ns.CoverAmount(rejuv1) > 0, "Rejuvenation covers with its total over time")
  local small = { mana = 25, rank = { rank = 1 }, low = 32 }             -- a heal over time, 32 in all
  local big = { mana = 40, rank = { rank = 2 }, low = 56 }
  local regrowth = { mana = 80, rank = { rank = 3 }, instantLow = 40, low = 120 }
  local results, ranks = {}, {}
  for i, res in ipairs({ small, big, regrowth }) do
    res.available, res.rank.index = true, i
    results[i] = res
    ranks[res.rank] = {}
  end
  local analysis = { results = results }
  check(ns.Glow.Pick(analysis, ranks, 30) == small, "a heal over time covering 30 is picked")
  check(ns.Glow.Pick(analysis, ranks, 50) == big, "50 missing: the bigger heal over time")
  check(ns.Glow.Pick(analysis, ranks, 100) == big, "100 missing: Regrowth's 40 at once covers less, so the biggest")
  check(ns.Glow.MissingBands({ small, big, regrowth })[small][2] == 32, "the bands count heals over time too")
  -- Your own heal over time already running: only the heal with a direct part is left.
  check(ns.Glow.Pick(analysis, ranks, 30, true) == regrowth, "a running heal over time is not picked again")
  -- A channelled heal (Tranquility) is never picked, not even as the biggest.
  local tranquility = { mana = 375, rank = { rank = 1, index = 4, channel = true }, low = 900, available = true }
  results[4], ranks[tranquility.rank] = tranquility, {}
  check(ns.Glow.Pick(analysis, ranks, 500) == big, "a channelled heal does not glow")
  check(ns.Glow.Pick(analysis, { [tranquility.rank] = {} }, 500) == nil, "a channelled heal alone does not glow")
  results[4], ranks[tranquility.rank] = nil, nil
end

-- With the maximum hidden, the gates: two status bars per button fed the
-- hidden missing health. The glow is on the button when the bar for the low
-- edge is full and the one for the high edge empty.
function UnitHealthMissing() return world.maxHealth - world.health end
-- Only health is hidden: the action slots stay readable, as in game.
issecretvalue = function(value) return value == world.health or value == world.maxHealth end
local function gateStates()
  local out = {}
  for i = 1, 3 do
    local gate = ns.Glow.TestGate(barButtons[i])
    if not gate then
      out[i] = "-"
    else
      out[i] = (BarFill(gate.above) == 1 and BarFill(gate.within) == 0) and "1" or "0"
    end
  end
  return table.concat(out, ",")
end
-- Bars: rank 1 (heals 70), rank 3 (261), rank 5 (499).
local gateCases = {
  { 740, "0,1,0", "260 missing: rank 3" },
  { 739, "0,1,0", "261 missing, exactly what rank 3 heals: rank 3" },
  { 738, "0,0,1", "262 missing: rank 5" },
  { 950, "1,0,0", "50 missing: rank 1" },
  { 999, "1,0,0", "1 missing: rank 1" },
  { 300, "0,0,1", "700 missing, more than any heals: the biggest" },
  { 1000, "0,0,0", "full health: none" },
}
for _, case in ipairs(gateCases) do
  world.health = case[1]
  eventFrame:Fire("OnEvent", "UNIT_HEALTH", "target")
  check(gateStates() == case[2], "gates, " .. case[3] .. ", got " .. gateStates())
end
check(alphas() == "-,-,-", "the gates light no overlay of their own")
check(ns.Glow.DebugText():find("^glow: gates, unit target %(hidden%)")
  and ns.Glow.DebugText():find("3 on gates"), "the glow's record shows the gates, got " .. ns.Glow.DebugText())
output = {}
SlashCmdList.DOWNRANKFOREVER("helper")
check(logged("through the addon's gates"), "/dr helper says the gates light the button")
-- A refused missing health is counted and opens nothing.
UnitHealthMissing = function() error("not allowed here") end
ns.Glow.Request()
check(gateStates() == "-,-,-" and ns.Glow.DebugText():find("last: missing health: .*not allowed here"),
  "a refused missing health is recorded, got " .. ns.Glow.DebugText())
UnitHealthMissing = function() return world.maxHealth - world.health end
world.health = 740
ns.Glow.Request()
check(gateStates() == "0,1,0", "the gates come back, got " .. gateStates())
-- Readable health again: the gates close and the glow is direct.
issecretvalue = nil
ns.Glow.Request()
check(gateStates() == "-,-,-" and alphas() == "-,1,-",
  "readable health closes the gates, got " .. gateStates() .. " / " .. alphas())
-- Your own heal over time already on the unit you would heal is not lit
-- again. Someone else's, one on another unit, or one the game hides changes
-- nothing. A druid with Rejuvenation rank 2 on button 1.
do
  local realClass, savedActions = ns.playerClass, { actions[1], actions[2], actions[3] }
  ns.playerClass = "DRUID"
  knownIDs[774], knownIDs[1058] = true, true
  ns.RefreshKnown()
  actions[1], actions[2], actions[3] = { "spell", 1058 }, nil, nil
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED") -- rescans the bars
  local auras = {} -- [unit] = { [spell ID] = aura }
  local function byID(unit, id)
    refuse(type(unit) == "string" and type(id) == "number", "an aura asked for by unit and spell ID")
    return auras[unit] and auras[unit][id]
  end
  C_UnitAuras = { GetUnitAuraBySpellID = byID }
  ns.Glow.Invalidate()
  check(litButtons() == "1", "no Rejuvenation on the target: it glows, got " .. litButtons())
  check(ns.Glow.DebugText():find("heals over time running: Rejuvenation no;"),
    "the record says yours is not running, got " .. ns.Glow.DebugText())

  auras.target = { [774] = { spellId = 774, sourceUnit = "player" } }
  eventFrame:Fire("OnEvent", "UNIT_AURA", "target")
  check(litButtons() == "", "your Rejuvenation (rank 1) on the target: rank 2 does not glow, got " .. litButtons())
  check(ns.Glow.DebugText():find("heals over time running: Rejuvenation yes, its end hidden;"),
    "the record says yours is running, got " .. ns.Glow.DebugText())

  auras.target[774].sourceUnit = "party1"
  eventFrame:Fire("OnEvent", "UNIT_AURA", "target")
  check(litButtons() == "1", "another druid's Rejuvenation: it glows, got " .. litButtons())

  auras.target, auras.player = nil, { [1058] = { spellId = 1058, sourceUnit = "player" } }
  eventFrame:Fire("OnEvent", "UNIT_AURA", "player")
  check(litButtons() == "1", "yours on you while the heal goes to the target: it glows, got " .. litButtons())
  world.target = false -- no target: the heal goes to you, where yours runs
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  check(litButtons() == "", "no target, yours on you: it does not glow, got " .. litButtons())
  world.target, auras.player = true, nil

  -- Where the game hides health, the curves and the gates leave it out too.
  issecretvalue = function(value) return value == world.health and value ~= world.maxHealth end
  auras.target = nil
  ns.Glow.Request()
  check(alphas() == "1,-,-", "curves: no Rejuvenation on the target, it gets a curve, got " .. alphas())
  auras.target = { [1058] = { sourceUnit = "player" } }
  ns.Glow.Request()
  check(alphas() == "-,-,-", "curves: yours on the target, no curve, got " .. alphas())
  issecretvalue = function(value) return value == world.health or value == world.maxHealth end
  auras.target = nil
  ns.Glow.Request()
  check(gateStates() == "1,-,-", "gates: no Rejuvenation on the target, its gate is set, got " .. gateStates())
  auras.target = { [1058] = { sourceUnit = "player" } }
  ns.Glow.Request()
  check(gateStates() == "-,-,-", "gates: yours on the target, no gate, got " .. gateStates())
  issecretvalue, auras.target = nil, nil
  ns.Glow.Request()

  -- Hidden by the game: the aura, its caster, or the whole call.
  auras.target = { [1058] = "a hidden aura" }
  issecretvalue = function(value) return value == "a hidden aura" or value == "a hidden caster" end
  ns.Glow.Request()
  check(litButtons() == "1" and ns.Glow.DebugText():find("Rejuvenation hidden"),
    "a hidden aura: it glows as before, got " .. litButtons() .. " / " .. ns.Glow.DebugText())
  auras.target = { [1058] = { sourceUnit = "a hidden caster" } }
  ns.Glow.Request()
  check(litButtons() == "1", "a hidden caster: it glows as before, got " .. litButtons())
  issecretvalue = nil
  C_UnitAuras.GetUnitAuraBySpellID = function() error("Auras cannot be accessed when secret") end
  ns.Glow.Request()
  check(litButtons() == "1", "a refused aura call: it glows as before, got " .. litButtons())
  C_UnitAuras = nil
  ns.Glow.Request()
  check(litButtons() == "1" and ns.Glow.DebugText():find("Rejuvenation no API"),
    "a client without the aura call: it glows as before, got " .. litButtons())

  -- In combat an aura change on the target updates the glow at once.
  C_UnitAuras = { GetUnitAuraBySpellID = byID }
  auras.target = { [1058] = { sourceUnit = "player" } }
  world.combat, timers.queue = true, true
  eventFrame:Fire("OnEvent", "UNIT_AURA", "target")
  check(flushTimers() == 1 and litButtons() == "", "in combat your new Rejuvenation stops the glow, got " .. litButtons())
  -- An enemy targeted: the heal goes to you, so its auras ask for nothing.
  world.friendly, timers.queue = false, false
  ns.Glow.Request()
  timers.queue = true
  eventFrame:Fire("OnEvent", "UNIT_AURA", "target")
  check(flushTimers() == 0, "in combat an enemy target's auras ask for nothing")
  timers.queue = true
  eventFrame:Fire("OnEvent", "UNIT_AURA", "player")
  check(flushTimers() == 1, "in combat your own auras do, as the heal goes to you")
  world.friendly = nil
  world.combat = false

  -- Forever answers nil for most auras in combat. Your own casts are
  -- remembered on the glow's unit for the rank's duration instead.
  auras.target = nil
  ns.Glow.Request()
  check(litButtons() == "1", "before the cast: it glows, got " .. litButtons())
  world.combat = true
  clock.now = 200
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 5185) -- Healing Touch
  check(litButtons() == "1", "a heal that is not over time is not remembered, got " .. litButtons())
  issecretvalue = function(value) return value == 1058 end
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-2", 1058)
  issecretvalue = nil
  check(litButtons() == "1", "a hidden spell ID is not remembered, got " .. litButtons())
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "party1", "cast-3", 1058)
  check(litButtons() == "1", "someone else's cast is not remembered, got " .. litButtons())
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-4", 1058)
  check(litButtons() == "" and ns.Glow.DebugText():find("Rejuvenation remembered"),
    "in combat your cast is remembered: it does not glow, got " .. litButtons() .. " / " .. ns.Glow.DebugText())
  clock.now = 211
  ns.Glow.Request()
  check(litButtons() == "", "11 seconds on, Rejuvenation (12 s) still runs, got " .. litButtons())
  clock.now = 212.5
  ns.Glow.Request()
  check(litButtons() == "1", "after 12 seconds it glows again, got " .. litButtons())
  -- Talents make Rejuvenation last 15 seconds: the game's description says
  -- so, and your cast is remembered that long.
  probe.rejuvenation = { factor = 1.74, duration = 15 }
  ns.Glow.Invalidate()
  clock.now = 300
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-talented", 1058)
  check(litButtons() == "" and ns.Glow.DebugText():find("Rejuvenation remembered, 15 s left"),
    "a talented cast is remembered for 15 s, got " .. litButtons() .. " / " .. ns.Glow.DebugText())
  clock.now = 314
  ns.Glow.Request()
  check(litButtons() == "", "14 seconds on, a talented Rejuvenation still runs, got " .. litButtons())
  clock.now = 315.5
  ns.Glow.Request()
  check(litButtons() == "1", "after 15 seconds it glows again, got " .. litButtons())
  -- A rank whose text the game has not loaded yet lasts as long as the others.
  probe.unloaded[1058] = true
  ns.Glow.Invalidate()
  clock.now = 400
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-unloaded", 1058)
  check(ns.Glow.DebugText():find("Rejuvenation remembered, 15 s left"),
    "an unread rank takes the read ranks' 15 s, got " .. ns.Glow.DebugText())
  probe.unloaded[1058] = nil
  probe.rejuvenation = nil
  ns.Glow.ForgetHotsForTest()
  clock.now = 212.5
  ns.Glow.Invalidate()
  -- A new target does not carry what was cast on the old one.
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-5", 1058)
  check(litButtons() == "", "cast again: it does not glow, got " .. litButtons())
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  check(litButtons() == "1", "a new target: it glows, got " .. litButtons())
  -- Out of combat the game's plain "no" is believed.
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-6", 1058)
  world.combat = false
  ns.Glow.Request()
  check(litButtons() == "1", "out of combat the game's no forgets the cast, got " .. litButtons())
  -- An aura seen before the fight, with its end, lasts into it.
  auras.target = { [1058] = { sourceUnit = "player", expirationTime = 220 } }
  ns.Glow.Request()
  check(litButtons() == "", "yours seen out of combat: it does not glow, got " .. litButtons())
  auras.target, world.combat = nil, true
  ns.Glow.Request()
  check(litButtons() == "" and ns.Glow.DebugText():find("Rejuvenation remembered"),
    "in the fight it is remembered until it ends, got " .. litButtons())
  clock.now = 220.5
  ns.Glow.Request()
  check(litButtons() == "1", "after it ends it glows again, got " .. litButtons())
  -- A cast right after a target change, before any update, goes to the new
  -- target; what is remembered on you lasts through target changes.
  world.combat = true
  world.target = false
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-7", 1058)
  check(litButtons() == "", "no target: your cast on you stops the glow, got " .. litButtons())
  world.target, timers.queue = true, true
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-8", 1058)
  flushTimers()
  check(litButtons() == "", "a cast before the update counts on the new target, got " .. litButtons())
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  check(litButtons() == "1", "a new target again: it glows, got " .. litButtons())
  world.target = false
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  check(litButtons() == "", "back to you: yours there is still remembered, got " .. litButtons())
  world.target = true
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  ns.Glow.ForgetHotsForTest()
  ns.Glow.Request()
  -- A hidden end is not remembered.
  world.combat = false
  auras.target = { [1058] = { sourceUnit = "player", expirationTime = "a hidden end" } }
  issecretvalue = function(value) return value == "a hidden end" end
  ns.Glow.Request()
  auras.target, world.combat = nil, true
  ns.Glow.Request()
  issecretvalue = nil
  check(litButtons() == "1", "a hidden end is not remembered, got " .. litButtons())
  world.combat = false
  ns.Glow.ForgetHotsForTest()

  -- With names, your heal over time is remembered on the person, not on "target".
  do
    local names = { player = "Me", target = "Anna" }
    local surnames = {} -- [first name] = surname, given as Forever does
    function UnitName(unit) return names[unit], surnames[names[unit]] end
    function UnitGUID(unit) return names[unit] and "Player-1-" .. names[unit] end
    local function target(name)
      names.target = name
      eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
    end
    local function cast(name, id, landedID)
      eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SENT", "player", name, "cast-" .. id, 1058)
      return function() eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-" .. id, landedID or 1058) end
    end
    local function fresh()
      ns.Glow.ForgetHotsForTest()
      target("Anna")
      check(litButtons() == "1", "Anna has none of yours: it glows, got " .. litButtons())
    end
    auras.target, world.combat, clock.now = nil, true, 1000
    target("Anna")
    cast("Anna", "a")()
    check(litButtons() == "", "cast on Anna: it does not glow, got " .. litButtons())
    target("Bob")
    check(litButtons() == "1", "Bob has none: it glows, got " .. litButtons())
    target("Anna")
    check(litButtons() == "", "back to Anna: hers is still known, got " .. litButtons())
    check(table.concat(ns.Glow.BarLines(), "\n"):find("last heal over time cast: Rejuvenation rank 2, 0 s ago, by name; the game showed its spell ID,"
      .. " showed its cast ID, and said when it was sent"), "/dr health tells how the cast was seen, got "
      .. table.concat(ns.Glow.BarLines(), "\n"))
    -- Only one of name and GUID readable in the fight is enough.
    local realGUID = UnitGUID
    UnitGUID = function() return "hidden GUID" end
    issecretvalue = function(value) return value == "hidden GUID" end
    ns.Glow.Request()
    check(litButtons() == "", "a hidden GUID: the name still tells, got " .. litButtons())
    UnitGUID = realGUID
    issecretvalue = function(value) return value == "Anna" end
    ns.Glow.Request()
    check(litButtons() == "", "a hidden name: the GUID still tells, got " .. litButtons())
    issecretvalue = nil
    -- The target changes between the button press and the landing.
    fresh()
    local land = cast("Anna", "b")
    target("Bob")
    land()
    check(litButtons() == "1", "it landed on Anna, so Bob still glows, got " .. litButtons())
    target("Anna")
    check(litButtons() == "", "and Anna does not, got " .. litButtons())
    -- A cast on yourself while Anna is targeted, and on someone who is no unit.
    fresh()
    cast("Me", "c")()
    check(litButtons() == "1", "cast on yourself: Anna still glows, got " .. litButtons())
    cast("Carl-Realm", "d")()
    check(table.concat(ns.Glow.BarLines(), "\n"):find("by name, no unit (its shape: xxxx-xxxxx)", 1, true),
      "/dr health shows the shape of a name no unit has, never the name")
    target("Carl")
    check(litButtons() == "", "cast on Carl by a macro, then targeted, got " .. litButtons())
    -- The landing hides its spell ID, or also its cast ID: what was sent tells.
    for _, hide in ipairs({ { [7777] = true }, { [7777] = true, ["cast-e"] = true } }) do
      fresh()
      issecretvalue = function(value) return hide[value] == true end
      cast("Anna", "e", 7777)()
      check(litButtons() == "", "a hidden spell ID: the sent cast tells, got " .. litButtons())
      issecretvalue = nil
    end
    -- The name hidden: whoever the heal lands on now.
    fresh()
    issecretvalue = function(value) return value == "hidden name" end
    cast("hidden name", "f")()
    check(litButtons() == "", "a hidden target name: your target, got " .. litButtons())
    issecretvalue = nil
    -- Units' names and GUIDs hidden, though the cast says whom it was aimed at.
    ns.Glow.ForgetHotsForTest()
    issecretvalue = function(value) return value == "Anna" or value == "Player-1-Anna" end
    cast("Anna-Realm", "g")()
    check(litButtons() == "", "nobody can be told by name: the one you heal, got " .. litButtons())
    target("Bob")
    check(litButtons() == "1", "and no longer after a target change, got " .. litButtons())
    issecretvalue = nil
    -- Not with the mouse on someone: they may be the one aimed at.
    fresh()
    local realExists, realSame = UnitExists, UnitIsUnit
    UnitExists = function(unit) return unit == "mouseover" or realExists(unit) end
    UnitIsUnit = function(one, other) return one ~= "mouseover" and realSame(one, other) end
    issecretvalue = function(value) return value == "Anna" or value == "Player-1-Anna" end
    cast("Dora", "k")()
    check(litButtons() == "1", "aimed at someone under the mouse: your target still glows, got " .. litButtons())
    UnitExists, UnitIsUnit, issecretvalue = realExists, realSame, nil
    -- Another spell lands with its ID hidden: Rejuvenation did not land again.
    fresh()
    cast("Anna", "h")()
    clock.now = clock.now + 10
    issecretvalue = function(value) return value == 7777 end
    eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-other", 7777)
    issecretvalue = nil
    clock.now = clock.now + 2.5
    ns.Glow.Request()
    check(litButtons() == "1", "it ends when the cast's own time is up, got " .. litButtons())
    -- One that failed is not taken for landed when something else lands.
    fresh()
    cast("Anna", "i")
    issecretvalue = function(value) return value == 7777 end
    eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-other", 7777)
    issecretvalue = nil
    check(litButtons() == "1", "a failed cast is not remembered, got " .. litButtons())
    -- Two people of one name are told apart by their GUIDs.
    fresh()
    cast("Anna", "j")()
    check(litButtons() == "", "cast on the first Anna, got " .. litButtons())
    local oneGUID = UnitGUID
    UnitGUID = function(unit) return unit == "target" and "Player-2-Anna" or oneGUID(unit) end
    target("Anna")
    check(litButtons() == "1", "another Anna has none, got " .. litButtons())
    UnitGUID = oneGUID
    target("Anna")
    check(litButtons() == "", "the first one still does, got " .. litButtons())
    -- With /dr refresh its ranks light again a few seconds before it ends.
    fresh()
    SlashCmdList.DOWNRANKFOREVER("refresh 25%")
    local castAt = clock.now
    cast("Anna", "r")()
    clock.now = castAt + 12 - 3.1
    ns.Glow.Request()
    check(litButtons() == "", "more than a quarter of its 12 seconds left: dark, got " .. litButtons())
    clock.now = castAt + 12 - 2.9
    ns.Glow.Request()
    check(litButtons() == "1" and ns.Glow.DebugText():find("Rejuvenation remembered, ending soon"),
      "less than 3 seconds left: it glows, got " .. litButtons() .. " / " .. ns.Glow.DebugText())
    -- The same with the aura the game shows out of combat.
    ns.Glow.ForgetHotsForTest()
    world.combat = false
    auras.target = { [1058] = { sourceUnit = "player", expirationTime = clock.now + 2.9 } }
    ns.Glow.Request()
    check(litButtons() == "1" and ns.Glow.DebugText():find("Rejuvenation ending soon"), "an aura ending soon glows, got " .. litButtons())
    auras.target[1058].expirationTime = clock.now + 3.1
    ns.Glow.Request()
    check(litButtons() == "", "one with longer to go does not, got " .. litButtons())
    auras.target, world.combat = nil, true
    -- The game refuses a lower rank over your own higher one that still ticks
    -- ("a more powerful spell is already active"): rank 1 stays dark then.
    do
      local health = world.health
      knownIDs[1430] = true
      ns.RefreshKnown()
      actions[2], actions[3] = { "spell", 774 }, { "spell", 1430 }
      eventFrame:Fire("OnEvent", "ACTIONBAR_SLOT_CHANGED")
      ns.Glow.ForgetHotsForTest()
      ns.Glow.Invalidate()
      auras.target, world.combat, world.health = nil, true, world.maxHealth - 10
      ns.Glow.Request()
      check(litButtons() == "2", "a small wound, none ticking: rank 1 glows, got " .. litButtons())
      local at = clock.now
      cast("Anna", "s")() -- rank 2
      check(litButtons() == "", "rank 2 just cast: dark, got " .. litButtons())
      clock.now = at + 10
      ns.Glow.Request()
      check(litButtons() == "1", "rank 2 ending: rank 2 glows, as rank 1 is refused, got " .. litButtons())
      clock.now = at + 12.5
      ns.Glow.Request()
      check(litButtons() == "2", "it ended: rank 1 glows again, got " .. litButtons())
      -- The same by the aura, with its end shown or known from your cast.
      world.combat = false
      auras.target = { [1430] = { sourceUnit = "player", expirationTime = clock.now + 2 } }
      ns.Glow.Request()
      check(litButtons() == "3", "rank 3's aura ending: only rank 3 is left, got " .. litButtons())
      auras.target[1430].expirationTime = nil
      ns.Glow.Request()
      check(litButtons() == "3", "its end hidden but remembered: the same, got " .. litButtons())
      auras.target, world.combat, world.health = nil, true, health
      actions[2], actions[3], knownIDs[1430] = nil, nil, nil
      ns.RefreshKnown()
      eventFrame:Fire("OnEvent", "ACTIONBAR_SLOT_CHANGED")
      ns.Glow.ForgetHotsForTest()
      ns.Glow.Invalidate()
    end
    -- Forever has surnames: UnitName gives the two parts, a cast the full name.
    do
      surnames.Me, surnames.Anna = "Myself", "Smith"
      for _, full in ipairs({ "Anna Smith", "Anna Smith-Realm", "Anna-Smith", "Anna", "Anna-Realm" }) do
        fresh()
        cast(full, "full")()
        check(litButtons() == "", "cast on " .. full .. ": Anna is known, got " .. litButtons())
      end
      check(table.concat(ns.Glow.BarLines(), "\n"):find("by first name; "), "a realm for a surname: by first name")
      -- You and your target share a first name: the surname tells.
      surnames.Me, names.player = nil, "Anna"
      UnitName = function(unit) return names[unit], unit == "player" and "Jones" or surnames[names[unit]] end
      fresh()
      cast("Anna Jones", "jones")()
      check(litButtons() == "1", "cast on yourself, Anna Jones: Anna Smith still glows, got " .. litButtons())
      UnitName = function(unit) return names[unit], surnames[names[unit]] end
      names.player, surnames.Me = "Me", "Myself"
      -- An enemy targeted, or yourself: the heal is on you.
      target("Me")
      world.friendly = false
      ns.Glow.ForgetHotsForTest()
      ns.Glow.Request()
      check(litButtons() == "1", "an enemy of your name, none on you: it glows, got " .. litButtons())
      cast("Me Myself", "w")()
      check(litButtons() == "", "your heal is on you, not on the enemy, got " .. litButtons())
      check(table.concat(ns.Glow.BarLines(), "\n"):find("by name; .* remembered by player;"
        .. " your casts seen since login: %d+ sent, %d+ landed; the one you would heal is known by player"),
        "and /dr health says so, got " .. table.concat(ns.Glow.BarLines(), "\n"))
      -- A name in a shape never seen: alone and with no friend targeted, it is you.
      ns.Glow.ForgetHotsForTest()
      local realExists = UnitExists
      UnitExists = function(unit) return unit == "target" end
      cast("Sir Me", "odd")()
      check(litButtons() == "", "an odd name while alone: you, got " .. litButtons())
      check(table.concat(ns.Glow.BarLines(), "\n"):find("as no unit has the name (its shape: xxx xx)", 1, true), "and its shape is told")
      ns.Glow.ForgetHotsForTest()
      UnitExists = function(unit) return unit == "target" or unit == "party1" end
      cast("Sir Me", "party")()
      check(litButtons() == "1", "in a party it may be anyone, got " .. litButtons())
      UnitExists = realExists
      -- A pet of your first name only is targeted: your full name fits you better.
      world.friendly, surnames.Me, names.player = nil, nil, "Anna"
      UnitName = function(unit) return names[unit], unit == "player" and "Jones" or nil end
      fresh()
      cast("Anna Jones", "pet")()
      check(litButtons() == "1", "cast on yourself, not on the pet Anna, got " .. litButtons())
      UnitName = function(unit) return names[unit], surnames[names[unit]] end
      names.player = "Me"
      -- The game's own separator, whatever it is.
      Constants = { CharacterNameSeparatorConsts = { CHARACTERNAME_SURNAME_SEPARATOR = "_" } }
      local one, two = ns.NameParts("Anna_Smith-Realm")
      check(one == "Anna" and two == "Smith", "the game's separator splits a name, got " .. tostring(one) .. ", " .. tostring(two))
      Constants = nil
      surnames.Me, surnames.Anna = nil, nil
      target("Me")
      world.friendly = false
      ns.Glow.ForgetHotsForTest()
      issecretvalue = function(value) return value == "Me" end
      cast("Me-Realm", "x")()
      check(litButtons() == "", "your own name hidden: still you, got " .. litButtons())
      issecretvalue, world.friendly = nil, nil
      ns.Glow.ForgetHotsForTest()
      target("Anna")
      cast("Anna", "y")() -- as the checks below expect
    end
    output = {}
    for _, bad in ipairs({ "", "-1", "101", "soon" }) do SlashCmdList.DOWNRANKFOREVER("refresh " .. bad) end
    check(ns.db.hotRefreshPercent == 25 and logged("usage: /dr refresh <0%-100>"), "a bad number changes nothing")
    SlashCmdList.DOWNRANKFOREVER("refresh 0")
    -- Auras can be hidden outside your own fight: "no" is then not believed.
    world.combat = false
    C_Secrets = { ShouldAurasBeSecret = function() return true end }
    ns.Glow.Request()
    check(litButtons() == "", "auras hidden out of combat: still remembered, got " .. litButtons())
    output = {}
    SlashCmdList.DOWNRANKFOREVER("health")
    check(logged("auras hidden by rule: all true, Rejuvenation missing"), "/dr health lists which auras are hidden")
    check(logged("name readable") and logged("GUID readable") and not logged("Anna"), "and whether names show, without them")
    C_Secrets = nil
    ns.Glow.Request()
    check(litButtons() == "1", "shown again: the game's no is believed, got " .. litButtons())
    ns.db.healthChecks = nil
    ns.Glow.ForgetHotsForTest()
    UnitName, UnitGUID = nil, nil
  end

  C_UnitAuras, ns.playerClass = nil, realClass
  knownIDs[774], knownIDs[1058] = nil, nil
  ns.RefreshKnown()
  actions[1], actions[2], actions[3] = savedActions[1], savedActions[2], savedActions[3]
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
  ns.Glow.Invalidate()
  check(litButtons() == "2", "the shaman's bars glow again, got " .. litButtons())
  -- Without a heal over time on the bars, aura changes in combat wait for health events.
  world.combat, timers.queue = true, true
  eventFrame:Fire("OnEvent", "UNIT_AURA", "target")
  check(flushTimers() == 0, "no heal over time on the bars: a target aura in combat asks for nothing")
  world.combat = false
end

issecretvalue, C_CurveUtil, UnitHealthPercent, Enum.LuaCurveType, UnitHealthMissing = nil, nil, nil, nil, nil
ns.Glow.Invalidate()

-- A rank waits until enough of it would land. Bars: rank 1 (heals 70),
-- rank 3 (261), rank 5 (499).
do
  local function at(missing)
    world.health = 1000 - missing
    ns.Glow.Request()
    return litButtons()
  end
  SlashCmdList.DOWNRANKFOREVER("minimum 50")
  for _, case in ipairs({ { 1, "" }, { 34, "" }, { 35, "1" }, { 70, "1" }, { 130, "1" }, { 131, "2" }, { 261, "2" },
    { 262, "3" }, { 900, "3" } }) do
    check(at(case[1]) == case[2], ("at 50 percent, %d missing: expected %q, got %q"):format(case[1], case[2], at(case[1])))
  end
  SlashCmdList.DOWNRANKFOREVER("minimum 100%")
  for _, case in ipairs({ { 69, "" }, { 70, "1" }, { 260, "1" }, { 261, "2" }, { 498, "2" }, { 499, "3" } }) do
    check(at(case[1]) == case[2], ("at 100 percent, %d missing: expected %q, got %q"):format(case[1], case[2], at(case[1])))
  end
  output = {}
  for _, bad in ipairs({ "", "-1", "101", "half" }) do SlashCmdList.DOWNRANKFOREVER("minimum " .. bad) end
  check(ns.db.glowMinimum == 100 and logged("usage: /dr minimum <0%-100>"), "a bad minimum changes nothing")

  -- The curves and the gates use the same bands.
  local list = {}
  for i, size in ipairs({ 70, 261, 499 }) do list[i] = { mana = i * 30, rank = { rank = i }, instantLow = size } end
  local bands = ns.Glow.MissingBands(list, 0.5)
  check(bands[list[1]][1] == 34 and bands[list[1]][2] == 130 and bands[list[2]][2] == 261 and bands[list[3]][1] == 261
    and bands[list[3]][2] == nil, "bands at 50 percent join up")
  local percent = ns.Glow.Bands(list, 1000, 0.5)
  check(math.abs(percent[list[1]][1][2] - 0.9655) < 1e-9, "as percent, rank 1 starts at 35 missing, got "
    .. tostring(percent[list[1]][1][2]))
  SlashCmdList.DOWNRANKFOREVER("minimum 0")
  check(at(1) == "1" and at(0) == "", "at 0 percent any missing health lights, full health does not")
  at(260)
end

-- Ranks you cannot cast now do not glow. Bars: rank 1, rank 3, rank 5.
do
  local noMana, cooldowns, calls = {}, {}, 0
  C_Spell.IsSpellUsable = function(id)
    calls = calls + 1
    return not noMana[id], noMana[id] == true
  end
  C_Spell.GetSpellCooldown = function(id) return cooldowns[id] or { startTime = 0, duration = 0 } end
  world.health = 300 -- missing 700: the biggest
  ns.Glow.Request()
  check(litButtons() == "3" and calls == 3, "each rank is asked about once an update, got " .. litButtons() .. ", " .. calls)
  noMana[hw5.id] = true
  eventFrame:Fire("OnEvent", "SPELL_UPDATE_USABLE")
  check(litButtons() == "2", "no mana for rank 5: rank 3 is the biggest you can cast, got " .. litButtons())
  check(ns.Glow.DebugText():find("not castable: 1 ranks without the mana, 0 on cooldown;"), "the record counts it, got "
    .. ns.Glow.DebugText())
  noMana[hw1.id], noMana[hw3.id] = true, true
  ns.Glow.Request()
  check(litButtons() == "", "no mana for any: nothing glows, got " .. litButtons())
  noMana = {}
  clock.now = 2000
  cooldowns[hw5.id] = { startTime = 1999, duration = 1.5 }
  ns.Glow.Request()
  check(litButtons() == "3", "the global cooldown is not a cooldown, got " .. litButtons())
  cooldowns[hw5.id] = { startTime = 1999, duration = 6 }
  timers.queue = true
  eventFrame:Fire("OnEvent", "SPELL_UPDATE_COOLDOWN")
  flushTimers()
  check(litButtons() == "2", "on cooldown: the next rank, got " .. litButtons())
  cooldowns[hw5.id] = nil
  -- What the game hides or refuses is not taken for a no.
  issecretvalue = function(value) return value == "hidden" end
  C_Spell.IsSpellUsable = function() return "hidden", "hidden" end
  C_Spell.GetSpellCooldown = function() return { startTime = "hidden", duration = "hidden" } end
  ns.Glow.Request()
  check(litButtons() == "3" and ns.Glow.DebugText():find("0 on cooldown, some hidden by the game;"),
    "hidden answers: it glows as before, got " .. litButtons() .. " / " .. ns.Glow.DebugText())
  -- Hidden there, but your own mana is readable: that is compared instead.
  function UnitPower(unit, kind) return unit == "player" and kind == 0 and 100 or 0 end
  ns.Glow.Request()
  check(litButtons() == "2", "100 mana pays for rank 3 but not rank 5, got " .. litButtons())
  UnitPower = function() return "hidden" end
  ns.Glow.Request()
  check(litButtons() == "3", "hidden mana too: it glows as before, got " .. litButtons())
  UnitPower, issecretvalue = nil, nil
  C_Spell.IsSpellUsable = function() error("not now") end
  ns.Glow.Request()
  check(litButtons() == "3", "a refused answer: it glows as before, got " .. litButtons())
  C_Spell.IsSpellUsable, C_Spell.GetSpellCooldown = nil, nil
  world.health = 740
  ns.Glow.Request()
end

-- Mouseover healing: the glow follows the friend under your mouse.
do
  local people = { player = { 1000 }, target = { 740 }, mouseover = nil } -- health; missing 0, 260
  local real = { UnitExists, UnitHealth, UnitCanAssist, UnitIsDeadOrGhost, UnitIsUnit }
  function UnitExists(unit) return people[unit] ~= nil end
  function UnitHealth(unit) return people[unit][1] end
  function UnitCanAssist(_, unit) return not people[unit].enemy end
  function UnitIsDeadOrGhost(unit) return people[unit].dead == true end
  function UnitIsUnit(a, b) return people[a] ~= nil and people[a] == people[b] end
  local function over(person)
    people.mouseover = person
    eventFrame:Fire("OnEvent", "UPDATE_MOUSEOVER_UNIT")
    return litButtons()
  end
  ns.Glow.Request()
  check(litButtons() == "2" and over({ 300 }) == "2", "off: the mouse changes nothing, got " .. litButtons())
  check(tick() == 0, "and nothing is polled")
  SlashCmdList.DOWNRANKFOREVER("mouseover on")
  check(ns.db.mouseover and litButtons() == "3", "on: 700 missing under the mouse, got " .. litButtons())
  people.mouseover[1] = 950
  check(tick() == 1 and litButtons() == "1", "their health is followed, got " .. litButtons())
  people.mouseover = nil -- the mouse leaves: no event
  check(tick() == 1 and litButtons() == "2" and tick() == 0, "the mouse left: your target again, got " .. litButtons())
  check(over({ 300, enemy = true }) == "2", "an enemy under the mouse: your target, got " .. litButtons())
  check(over({ 0, dead = true }) == "2", "a dead friend under the mouse: your target, got " .. litButtons())
  check(over(people.player) == "", "yourself under the mouse, unhurt, got " .. litButtons())
  people.mouseover = nil -- off your own frame again: no event
  check(tick() == 1 and litButtons() == "2" and tick() == 0, "the mouse left you: your target again, got " .. litButtons())
  -- Whether they are in your group may be hidden; their health still counts.
  local realParty = UnitInParty
  UnitInParty = function(unit) return unit == "mouseover" and "hidden answer" or realParty(unit) end
  issecretvalue = function(value) return value == "hidden answer" end
  over({ 300 })
  check(ns.HealUnit() == "mouseover", "a hidden party answer loses nobody")
  UnitInParty, issecretvalue = realParty, nil
  over(nil)
  check(over(people.target) == "2" and tick() == 0, "your target under the mouse needs no polling, got " .. litButtons())
  people.target = nil
  check(over({ 740 }) == "2", "without a target, got " .. litButtons())
  people.target = { 740 }
  over(nil)

  -- The game's own mouseover casting counts too, while its key is held.
  SlashCmdList.DOWNRANKFOREVER("mouseover off")
  local realCVar, held, key = GetCVarBool, false, "NONE"
  GetCVarBool = function(name) return name == "enableMouseoverCast" end
  function GetModifiedClick(action) return action == "MOUSEOVERCAST" and key end
  function IsModifiedClick(action) return action == "MOUSEOVERCAST" and held end
  check(over({ 300 }) == "3", "the game casts on mouseover: the glow follows, got " .. litButtons())
  key = "SHIFT"
  eventFrame:Fire("OnEvent", "MODIFIER_STATE_CHANGED", "LSHIFT", 0)
  check(litButtons() == "2", "only with a key that is not held, got " .. litButtons())
  held = true
  eventFrame:Fire("OnEvent", "MODIFIER_STATE_CHANGED", "LSHIFT", 1)
  check(litButtons() == "3", "with the key held, got " .. litButtons())
  GetCVarBool, GetModifiedClick, IsModifiedClick = realCVar, nil, nil

  -- The macros.
  local best = { rank = { rank = 3 }, mana = 1 }
  local fast, tiny = { rank = { rank = 5 } }, { rank = { rank = 1 }, available = true, verdict = "keep" }
  local function body(name, kind)
    local spell = { key = "x", name = name, kind = kind, ranks = { { id = 999901 } } }
    return ns.Macros.Body(spell, { best = best, fastest = fast, results = { tiny } })
  end
  local off = body("Healing Wave", "heal")
  check(off == "#showtooltip\n/cast [mod:shift] Healing Wave(Rank 5); [mod:ctrl] Healing Wave(Rank 1); Healing Wave(Rank 3)",
    "without mouseover the macro is as before, got " .. off)
  ns.db.mouseover = true
  check(body("Healing Wave", "heal") == "#showtooltip\n/cast [mod:shift,@mouseover,help,nodead][mod:shift] Healing Wave(Rank 5);"
    .. " [mod:ctrl,@mouseover,help,nodead][mod:ctrl] Healing Wave(Rank 1); [@mouseover,help,nodead][] Healing Wave(Rank 3)",
    "each clause tries the mouseover first, got " .. body("Healing Wave", "heal"))
  check(not body("Frostbolt", "damage"):find("mouseover"), "a damage macro has no friendly mouseover")
  for length, expected in pairs({ [30] = "ctrl", [31] = "shift", [60] = "shift", [100] = "over", [215] = "plain" }) do
    local text = body(string.rep("x", length), "heal")
    check(#text <= 255, "never over the limit, got " .. #text)
    local got = text:find("mod:ctrl") and "ctrl" or text:find("mod:shift") and "shift" or text:find("mouseover") and "over" or "plain"
    check(got == expected, ("a name of %d: expected %s, got %s (%d)"):format(length, expected, got, #text))
  end
  ns.db.mouseover = false
  UnitExists, UnitHealth, UnitCanAssist, UnitIsDeadOrGhost, UnitIsUnit = real[1], real[2], real[3], real[4], real[5]
  ns.Glow.Request()
end

-- The damage to come counts as missing. Bars: rank 1 (heals 70, 1.5 s cast),
-- rank 3 (261, 2.5 s), rank 5 (499, 3 s), so it looks 3 seconds ahead.
do
  local F = ns.Forecast
  -- The formula: a steady 100 damage every 2 seconds is 50 per second.
  local sum = 0
  for i = 0, 200 do sum = sum + 100 * F.Weight(i * 2 + 1, 1e6) end
  check(math.abs(sum - 50) < 1, "steady hits give their rate, got " .. sum)
  check(F.Weight(0, 100) > F.Weight(4, 100) and math.abs(F.Weight(4, 100) / F.Weight(0, 100) - math.exp(-1)) < 1e-9,
    "a hit fades with age")
  check(F.Weight(0, 0) == F.Weight(0, F.MIN_WATCHED) and F.Weight(0, 0) < 0.5, "a first hit alone is no panic")
  -- Several attackers: more hits than are kept, in less than three seconds.
  for _, every in ipairs({ 0.1, 0.2, 0.4, 1 }) do
    F.Forget("target")
    clock.now = 2900
    for _ = 1, 30 do
      clock.now = clock.now + every
      F.AddHit("target", 100)
    end
    local ratio = F.Rate(F.Recent("target")) / (100 / every)
    check(ratio > 0.75 and ratio < 1.25, ("a hit every %.1f s: %.0f%% of the true rate"):format(every, ratio * 100))
  end
  F.Forget("target")
  check(F.Ahead({ { instantLow = 1, cast = 0, rank = {} } }) == ns.GCD, "an instant heal looks a global cooldown ahead")
  check(F.Ahead({ { cast = 0, rank = { duration = 12 } } }) == F.HOT_AHEAD, "a heal over time looks a little further")
  check(F.Ahead({ { instantLow = 1, cast = 1.5, rank = {} }, { instantLow = 1, cast = 3, rank = {} } }) == 3,
    "ranks of one spell look as far as the slowest")

  local function hit(unit, amount, action)
    eventFrame:Fire("OnEvent", "UNIT_COMBAT", unit, action or "WOUND", "", amount, 1)
  end
  clock.now = 3000
  world.health = 800 -- missing 200
  ns.Glow.Request()
  check(litButtons() == "2" and tick() == 0, "no hits: 200 missing is rank 3, got " .. litButtons())
  hit("target", 300, "HEAL")
  hit("party3", 300)
  hit("nameplate4", 300)
  check(litButtons() == "2", "a heal, or a hit on someone else, changes nothing, got " .. litButtons())
  hit("target", 100)
  local rate = 100 * F.Weight(0, 0)
  check(200 + 3 * rate > 261 and litButtons() == "3", "a hit of 100: more than rank 3 heals is needed, got " .. litButtons())
  clock.now = 3008
  check(tick() == 1 and litButtons() == "2", "without more hits it fades, got " .. litButtons())
  clock.now = 3011
  check(tick() == 1 and litButtons() == "2" and tick() == 0, "and is forgotten, got " .. litButtons())
  hit("target", 100)
  check(litButtons() == "3", "hit again, got " .. litButtons())
  eventFrame:Fire("OnEvent", "PLAYER_TARGET_CHANGED")
  check(litButtons() == "2", "a new target was not hit, got " .. litButtons())
  -- Without a heal on the bars nothing is asked over and over.
  do
    local saved = { actions[1], actions[2], actions[3] }
    actions[1], actions[2], actions[3] = nil, nil, nil
    eventFrame:Fire("OnEvent", "ACTIONBAR_SLOT_CHANGED", 1)
    hit("target", 100)
    check(tick() == 0, "no heals on the bars: hits start no ticker")
    actions[1], actions[2], actions[3] = saved[1], saved[2], saved[3]
    eventFrame:Fire("OnEvent", "ACTIONBAR_SLOT_CHANGED", 1)
    check(tick() == 1, "with them they do")
  end
  -- Out of combat no more damage is coming: a fall, or the end of a fight.
  world.affecting = false
  hit("target", 100)
  check(litButtons() == "2" and not F.Recent("target"), "out of combat a hit counts for nothing, got " .. litButtons())
  world.affecting = nil
  ns.Glow.Request()
  check(litButtons() == "3", "the game saying so a moment late loses no hit, got " .. litButtons())
  for _ = 1, 20 do hit("target", 100) end
  check(#F.Recent("target") == F.MAX_HITS, "only the newest hits are kept")
  SlashCmdList.DOWNRANKFOREVER("forecast off")
  check(not ns.db.forecast and litButtons() == "2", "/dr forecast off, got " .. litButtons())
  SlashCmdList.DOWNRANKFOREVER("forecast on")
  F.Forget("target")

  -- With health and hits hidden the gates add them up. The test works out
  -- where the game would put each window.
  function UnitHealthMissing() return world.maxHealth - world.health end
  local hiddenNow = {}
  issecretvalue = function(value) return value == world.health or value == world.maxHealth or hiddenNow[value] == true end
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED") -- makes the gates
  world.combat = true
  -- How much of the glow each button shows, 0 to 1.
  local function shares()
    local out = {}
    for i = 1, 3 do
      local gate, kind = ns.Glow.TestGate(barButtons[i])
      check(kind == "forecast", "a forecast gate, got " .. tostring(kind))
      local stop = 0
      for _, bar in ipairs(gate.bars) do stop = stop + BarFill(bar) * bar.width end
      check(gate.band.anchor.to == gate.bars[#gate.bars].barTexture, "the window hangs from the last bar")
      local left = stop + gate.band.anchor.x
      local right = left + gate.band.width
      local shown = math.max(0, math.min(right, gate.size) - math.max(left, -gate.size)) / (2 * gate.size)
      out[i] = BarFill(gate.any) == 1 and shown or 0
    end
    return out
  end
  local function expect(needed, what)
    local got = shares()
    local pick = needed <= 70 and 1 or needed <= 261 and 2 or 3
    for i = 1, 3 do
      check(math.abs(got[i] - (i == pick and 1 or 0)) < 0.01, ("%s, %.1f needed: rank on button %d, got %.2f %.2f %.2f")
        :format(what, needed, pick, got[1], got[2], got[3]))
    end
  end
  for _, missing in ipairs({ 1, 30, 55, 150, 250, 400, 900 }) do
    world.health = 1000 - missing
    F.Forget("target")
    local rateNow = 0
    clock.now = clock.now + 100
    local began = clock.now
    for i, amount in ipairs({ 11.5, 47, 133, 333 }) do
      clock.now = began + (i - 1) * 1.5
      hiddenNow[amount] = true
      hit("target", amount)
      rateNow = 0
      for j, earlier in ipairs({ 11.5, 47, 133, 333 }) do
        if j <= i then rateNow = rateNow + earlier * F.Weight((i - j) * 1.5, clock.now - began) end
      end
      local needed = missing + 3 * rateNow
      -- Near an edge two ranks share the glow: checked below.
      if math.abs(needed - 70) > 4 and math.abs(needed - 261) > 4 then expect(needed, missing .. " missing, " .. i .. " hits") end
    end
  end
  check(ns.Glow.DebugText():find("^glow: forecast, unit target") and ns.Glow.DebugText():find("4 recent hits, amounts hidden"),
    "the record says so, got " .. ns.Glow.DebugText())
  -- The windows meet: around an edge the two ranks show one glow between them.
  local needle = 1.25
  hiddenNow[needle] = true
  F.Forget("target")
  world.health = 1000 - 260
  hit("target", needle)
  local near = shares()
  check(near[2] > 0 and near[3] > 0 and math.abs(near[2] + near[3] - 1) < 0.01, ("at an edge the glow is shared, got %.2f and %.2f")
    :format(near[2], near[3]))
  -- Any wound is enough for the smallest rank at 0 percent, and shows it whole.
  F.Forget("target")
  hiddenNow[0.01] = true
  world.health = 1000 - 1
  hit("target", 0.01)
  check(shares()[1] == 1, "1 missing: all of the smallest rank's glow, got " .. shares()[1])
  -- The game refuses to place a window once: it is placed the next time.
  do
    local gate = ns.Glow.TestGate(barButtons[2])
    local setPoint, placed = gate.band.SetPoint, 0
    gate.band.SetPoint = function() error("refused") end
    SlashCmdList.DOWNRANKFOREVER("minimum 60")
    check(not ns.Glow.TestGate(barButtons[2]), "a gate that could not be placed is closed")
    gate.band.SetPoint = function(...)
      placed = placed + 1
      return setPoint(...)
    end
    ns.Glow.Request() -- the same band again
    check(ns.Glow.TestGate(barButtons[2]) == gate and placed == 1, "and placed at the next update, got " .. placed)
    gate.band.SetPoint = nil
    SlashCmdList.DOWNRANKFOREVER("minimum 0")
  end
  world.health = 1000 -- unhurt, though under attack
  ns.Glow.Request()
  local none = shares()
  check(none[1] + none[2] + none[3] == 0, "at full health nothing glows")
  -- The hits fade: the plain gates take over.
  world.health = 800
  clock.now = clock.now + 20
  ns.Glow.Request()
  check(select(2, ns.Glow.TestGate(barButtons[2])) == "band", "without recent hits the bands are back")
  -- A button without a forecast gate, such as one first shown in combat, falls back to its band.
  hit("target", needle)
  check(select(2, ns.Glow.TestGate(barButtons[2])) == "forecast", "a new hit brings it back")
  -- The hits of a party member count when they are under your mouse.
  F.Forget("target")
  hit("party2", needle)
  local realIsUnit = UnitIsUnit
  UnitIsUnit = function(one, other) return one == "mouseover" and other == "party2" end
  check(F.Recent("mouseover") and not F.Recent("target"), "the mouseover is known by the party member they are")
  UnitIsUnit = function(one, other) return one == "target" and other == "party2" end
  hit("party2", needle)
  clock.now = clock.now + 1
  hit("target", needle)
  check(#F.Recent("target") == 2, "a new target in your party keeps the hits from before")
  clock.now = clock.now + 1
  eventFrame:Fire("OnEvent", "GROUP_ROSTER_UPDATE")
  hit("target", needle)
  hit("party2", needle)
  check(#F.Recent("target") == 2, "and a change of the party does not lose your target's")
  F.Forget("party2")
  F.Forget("target")
  UnitIsUnit = realIsUnit
  eventFrame:Fire("OnEvent", "GROUP_ROSTER_UPDATE")
  check(not F.Recent("party2"), "a new group starts afresh")

  issecretvalue, UnitHealthMissing = nil, nil
  world.combat, world.health = false, 740
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
  check(litButtons() == "2", "readable again, got " .. litButtons())
end

-- The settings page: every option shows its value and changes it.
do
  check(page.name == "Downrank Forever" and page.registered == 1 and #page.titles == 3, "the page is registered once")
  local function item(key) return page.items["DOWNRANKFOREVER_" .. key:upper()] end
  for _, key in ipairs({ "mouseover", "forecast", "glowInForms", "tooltip", "missing", "alerts", "gameNumbers" }) do
    local option = item(key)
    check(option and #option.tip > 20, key .. " is on the page, with a tooltip")
    local before = ns.db[key]
    check(option.setting.get() == before, key .. " shows its value")
    option.setting.set(not before)
    check(ns.db[key] == not before and option.setting.get() == not before, key .. " is changed")
    option.setting.set(before)
  end
  check(item("rankMode").setting.get() == true, "ranks are from your spellbook")
  item("rankMode").setting.set(false)
  check(ns.db.rankMode == "level", "or every rank by level")
  item("rankMode").setting.set(true)
  item("glowMinimum").setting.set(34.9999996)
  check(ns.db.glowMinimum == 35 and item("glowMinimum").options.format(34.9999996) == "35%", "a slider's value is made whole")
  item("glowMinimum").setting.set(0)
  item("hotRefreshPercent").setting.set(30.2)
  check(ns.db.hotRefreshPercent == 30 and item("hotRefreshPercent").options.format(30) == "30%", "the refresh slider")
  item("hotRefreshPercent").setting.set(0)
  item("glowGroup").setting.set(4)
  check(ns.db.glowGroup == 4 and item("glowGroup").options.low == 2 and item("glowGroup").options.high == 5, "the group slider")
  item("glowGroup").setting.set(3)
  local helper, mode = item("helper"), ns.db.helper
  check(#helper.choices == 4 and helper.setting.get() == mode, "the helpers are a dropdown")
  helper.setting.set("off")
  check(ns.db.helper == "off" and litButtons() == "", "no helpers: the glow is off")
  helper.setting.set(mode)
  check(litButtons() == "2", "and back on, got " .. litButtons())

  DownrankForeverFrame:Hide()
  page.buttons[1].click()
  check(DownrankForeverFrame:IsShown(), "its button opens the rank table")
  DownrankForeverFrame.optionsButton:Fire("OnClick")
  check(page.opened == 77 and not DownrankForeverFrame:IsShown(), "the window's button opens the page")
  page.opened = nil
  SlashCmdList.DOWNRANKFOREVER("options")
  check(page.opened == 77, "/dr options opens it")
  page.opened, world.combat, output = nil, true, {}
  SlashCmdList.DOWNRANKFOREVER("options")
  check(not page.opened and logged("open out of combat"), "not in combat")
  world.combat = false

  -- A client without sliders: the other options are still there, and it says so.
  local realSlider = Settings.CreateSlider
  Settings.CreateSlider = nil
  page.items = {}
  local other = setmetatable({}, { __index = ns })
  assert(loadfile("Settings.lua"))(ADDON, other)
  other.SettingsPage.Register()
  check(item("forecast") and item("helper") and not item("glowMinimum"), "options the client lacks are left out")
  output = {}
  other.SettingsPage.Open()
  check(logged("not on the settings page on this client: Glow when this much of a heal lands, Light a heal over time again before it ends, People hurt"), "and named")
  Settings.CreateSlider = realSlider
  SlashCmdList.DOWNRANKFOREVER("") -- the window is open again for the tests below
end

-- A group heal glows by how many of your group are hurt, not by one person.
do
  local realClass, realSpell = ns.playerClass, C_Spell.IsSpellInRange
  local savedActions = { actions[1], actions[2], actions[3] }
  local wg = { spellRank("DRUID", "wild-growth", 1), spellRank("DRUID", "wild-growth", 2) }
  ns.playerClass, level, ns.db.glowMinimum = "DRUID", 60, 100
  knownIDs[wg[1].id], knownIDs[wg[2].id] = true, true
  ns.RefreshKnown()
  actions[1], actions[2], actions[3] = { "spell", wg[1].id }, { "spell", wg[2].id }, nil
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED") -- rescans the bars
  local analysis = ns.AnalyzeForPlayer(wg[1].spell)
  local small = math.ceil(ns.Glow.PerPerson(analysis.results[1]))
  local big = math.ceil(ns.Glow.PerPerson(analysis.results[2]))
  check(wg[1].spell.group and small > 100 and big > small, "Wild Growth is a group heal with two sizes")

  world.maxHealth = 3000
  local function party(...) -- how much each of you is missing, you first
    world.party = {}
    for i, missing in ipairs({ ... }) do world.party[i == 1 and "player" or "party" .. (i - 1)] = 3000 - missing end
    ns.Glow.Invalidate()
  end
  world.health = 100 -- your target is nearly dead, which is not what decides
  ns.Glow.Invalidate()
  check(litButtons() == "", "alone, a group heal never glows, got " .. litButtons())
  party(2000, 0, 0, 0, 0)
  check(litButtons() == "", "one hurt of five: no group heal, got " .. litButtons())
  party(small, small, small, 0, 0)
  check(litButtons() == "1", "three hurt enough for the small rank, got " .. litButtons())
  party(small, small, small - 1, 0, 0)
  check(litButtons() == "", "the third would waste some of it, got " .. litButtons())
  party(big, big, small, big, 0)
  check(litButtons() == "2", "three hurt enough for the big rank, got " .. litButtons())
  party(big, big, small, 0, 0)
  check(litButtons() == "1", "only two hurt that much: the small rank, got " .. litButtons())

  SlashCmdList.DOWNRANKFOREVER("minimum 50")
  party(small, math.ceil(small / 2), math.ceil(small / 2), 0, 0)
  check(litButtons() == "1", "at 50 percent, half of it landing on each is enough, got " .. litButtons())
  party(small, math.ceil(small / 2), math.ceil(small / 2) - 1, 0, 0)
  check(litButtons() == "", "and a point less is not, got " .. litButtons())
  SlashCmdList.DOWNRANKFOREVER("minimum 100")
  party(big, big, small, 0, 0)

  -- The dead and those out of range do not count.
  local realDeadCheck = UnitIsDeadOrGhost
  UnitIsDeadOrGhost = function(unit) return unit == "party1" end
  ns.Glow.Request()
  check(litButtons() == "", "a dead member does not count, got " .. litButtons())
  UnitIsDeadOrGhost = realDeadCheck
  C_Spell.IsSpellInRange = function(_, unit) return unit ~= "party2" end
  ns.Glow.Request()
  check(litButtons() == "", "one out of range does not count, got " .. litButtons())
  C_Spell.IsSpellInRange = function() return nil end
  ns.Glow.Request()
  check(litButtons() == "1", "an unknown range counts, got " .. litButtons())
  C_Spell.IsSpellInRange = realSpell

  SlashCmdList.DOWNRANKFOREVER("group 2")
  check(ns.db.glowGroup == 2 and litButtons() == "2", "/dr group 2: two are hurt for the big rank, got " .. litButtons())
  output = {}
  for _, bad in ipairs({ "", "1", "6", "x" }) do SlashCmdList.DOWNRANKFOREVER("group " .. bad) end
  check(ns.db.glowGroup == 2 and logged("usage: /dr group <2%-5>"), "a bad number changes nothing")
  SlashCmdList.DOWNRANKFOREVER("group 3")

  -- The game sends no health events for the party: the glow asks by itself.
  world.party.party2 = 3000
  check(litButtons() == "1", "nothing changed yet")
  check(tick() == 1 and litButtons() == "", "a ticker follows the party's health, got " .. litButtons())

  check(tickerSeconds() == 1, "slowly at rest")
  world.combat = true
  ns.Glow.Request()
  check(tickerSeconds() == 0.2, "and fast in a fight")
  world.combat = false
  -- One walks out of range and comes back: no event tells of either.
  party(big, big, small)
  C_Spell.IsSpellInRange = function(_, unit) return unit ~= "party2" end
  check(tick() == 1 and litButtons() == "", "one of three walked off, got " .. litButtons())
  C_Spell.IsSpellInRange = realSpell
  check(tick() == 1 and litButtons() == "1", "and came back, got " .. litButtons())
  party(big, big)
  check(tick() == 0, "a group too small for it is not followed")

  -- With all health hidden the gates decide. Here the test works out where
  -- the game would put the windows, and whether each covers the button.
  function UnitHealthMissing(unit) return world.maxHealth - UnitHealth(unit) end
  issecretvalue = function(value) return type(value) == "number" and value > 900 and value <= 3000 end -- every health
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
  local function covers(window, bars, gate)
    local full = 0
    for _, bar in ipairs(bars) do
      local fill = BarFill(bar)
      check(fill == 0 or fill == 1, "a bar is full or empty")
      full = full + fill
    end
    check(window.anchor.to == bars[5].barTexture and window.anchor.point == "LEFT", "a window hangs from its chain")
    local left = full * gate.reach + window.anchor.x
    local right = left + window.width
    local all, none = left <= -gate.size and right >= gate.size, right <= -gate.size or left >= gate.size
    check(all or none, ("a window covers all of the glow or nothing, got %s to %s"):format(left, right))
    return all
  end
  local function groupGates()
    local out = {}
    for i = 1, 2 do
      local gate, kind = ns.Glow.TestGate(barButtons[i])
      out[i] = not gate and "-" or kind ~= "group" and "?"
        or (covers(gate.enough, gate.hurt, gate) and covers(gate.fewer, gate.worse, gate)) and "1" or "0"
    end
    return table.concat(out, ",")
  end
  local s, b = small, big
  for _, count in ipairs({ 2, 3, 4, 5 }) do
    SlashCmdList.DOWNRANKFOREVER("group " .. count)
    for _, amounts in ipairs({ { 0, 0, 0, 0, 0 }, { s, s, 0, 0, 0 }, { s, s, s, 0, 0 }, { b, b, s, 0, 0 }, { b, b, b, 0, 0 },
      { s - 1, s, s, s, 0 }, { b, s, b, s, b }, { s, s, s, s, s }, { b, b, b, b, b }, { 0, b, b - 1, b, b } }) do
      party(amounts[1], amounts[2], amounts[3], amounts[4], amounts[5])
      local hurt, worse = 0, 0
      for _, missing in ipairs(amounts) do
        if missing >= s then hurt = hurt + 1 end
        if missing >= b then worse = worse + 1 end
      end
      local expected = (hurt >= count and worse < count and "1" or "0") .. "," .. (worse >= count and "1" or "0")
      check(groupGates() == expected, ("%d needed, missing %s: expected %s, got %s"):format(
        count, table.concat(amounts, " "), expected, groupGates()))
    end
  end
  SlashCmdList.DOWNRANKFOREVER("group 3")
  party(b, b)
  check(groupGates() == "-,-", "a group of two never has three hurt, got " .. groupGates())
  party(s, s, s)
  check(groupGates() == "1,0", "a group of three, got " .. groupGates())
  check(ns.Glow.DebugText():find("group heals: Wild Growth 3 of 3 needed"), "the record says so, got " .. ns.Glow.DebugText())

  -- Just cast: not lit again while it runs.
  clock.now = 500
  eventFrame:Fire("OnEvent", "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-9", wg[1].id)
  check(groupGates() == "-,-", "your Wild Growth runs: it does not glow, got " .. groupGates())
  -- A quarter of its 7 seconds is 1.75; its 3-second cast comes on top.
  SlashCmdList.DOWNRANKFOREVER("refresh 25")
  clock.now = 502.1
  ns.Glow.Request()
  check(groupGates() == "-,-", "4.9 seconds left: dark, got " .. groupGates())
  clock.now = 502.4
  ns.Glow.Request()
  check(groupGates() == "1,0" and ns.Glow.DebugText():find("Wild Growth 3 of 3 needed, yours ending soon"),
    "4.6 left, its last quarter and its cast: it glows, got " .. groupGates() .. " / " .. ns.Glow.DebugText())
  SlashCmdList.DOWNRANKFOREVER("refresh 0")
  check(groupGates() == "-,-", "with /dr refresh 0 dark again, got " .. groupGates())
  clock.now = 507.5
  ns.Glow.Request()
  check(groupGates() == "1,0", "it ended: it glows again, got " .. groupGates())

  -- Chain Heal: three targets at most, judged by what it heals on average.
  local chain = ns.EvaluateRank(spellRank("SHAMAN", "chain-heal", 1), 60, 0)
  check(math.abs(ns.Glow.PerPerson(chain) - chain.first * 1.75 / 3) < 0.01, "Chain Heal counts its average target")

  issecretvalue, UnitHealthMissing, world.party = nil, nil, nil
  world.health, world.maxHealth, ns.playerClass, level, ns.db.glowMinimum = 740, 1000, realClass, 30, 0
  knownIDs[wg[1].id], knownIDs[wg[2].id] = nil, nil
  ns.RefreshKnown()
  actions[1], actions[2], actions[3] = savedActions[1], savedActions[2], savedActions[3]
  ns.Glow.ForgetHotsForTest()
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
  ns.Glow.Invalidate()
  check(litButtons() == "2" and tick() == 0, "the shaman's bars glow again, without a ticker, got " .. litButtons())
end

-- /dr health asks for each value on its own and saves what it found.
output = {}
SlashCmdList.DOWNRANKFOREVER("health")
check(logged("player: health 740, max 1000, dead false") and logged("the addon reads: target missing 260"),
  "/dr health lists the values")
check(logged("target: exists true, can assist true, is you false, in party true"), "/dr health lists the target checks")
issecretvalue = function(value) return value == 740 end -- only the current health is hidden
output = {}
SlashCmdList.DOWNRANKFOREVER("health")
check(logged("player: health secret, max 1000") and logged("the addon reads: nothing %(hidden%)"),
  "/dr health shows which value is hidden")
issecretvalue = nil
local savedHealth = {}
for _, saved in ipairs(ns.db.healthChecks) do
  if saved.kind == "health" then savedHealth[#savedHealth + 1] = saved end
end
check(#savedHealth == 2 and #savedHealth[2].lines >= 5, "the checks are saved")

-- Turning macros off says the kept ones stop updating.
SlashCmdList.DOWNRANKFOREVER("macro healing wave")
output = {}
SlashCmdList.DOWNRANKFOREVER("helper glow")
check(logged("no longer updated while macros are off"), "turning macros off says the macros stop updating")
check(ns.Macros.StatusText():find("not updated while macros are off"), "status says so too")
SlashCmdList.DOWNRANKFOREVER("helper both")
SlashCmdList.DOWNRANKFOREVER("macro remove healing wave")

-- The window: helper dropdown and macro button.
SlashCmdList.DOWNRANKFOREVER("healing wave")
check(frame:IsShown(), "window open on Healing Wave")
check(frame.macroText.text == "A macro would cast: no modifier Rank 3, Shift Rank 5, Ctrl Rank 1",
  "the window says what a macro would cast, got " .. tostring(frame.macroText.text))
frame.macroButton:Fire("OnClick")
check(GetMacroIndexByName("DR Healing Wave") > 0 and frame.macroButton.text == "Update macro"
  and frame.macroText.text:find("^Your macro casts"), "Make macro in the window")
labels = {}
for _, entry in ipairs(frame.helperDropdown.menuEntries) do labels[#labels + 1] = entry.text end
check(table.concat(labels, ",") == "Glow on bars,Modifier macros,Glow and macros,No helpers,Glow while shapeshifted",
  "helper dropdown entries, got " .. table.concat(labels, ","))
check(frame.helperDropdown.text == "Glow and macros", "helper dropdown shows the setting")
frame.helperDropdown.menuEntries[4].select()
check(ns.db.helper == "off" and frame.helperDropdown.text == "No helpers" and litButtons() == "",
  "picking No helpers turns both off")
SlashCmdList.DOWNRANKFOREVER("macro remove healing wave")
SlashCmdList.DOWNRANKFOREVER("helper glow")

-- Shapeshifted (Ghost Wolf, for this shaman) the glow hides, unless the
-- setting lets it show there too.
world.health = 740
ns.Glow.Request()
check(litButtons() == "2" and ns.db.glowInForms == false, "the glow shows out of a form; in forms it is off by default")
world.form = 1
eventFrame:Fire("OnEvent", "UPDATE_SHAPESHIFT_FORM")
check(litButtons() == "", "in a form the glow hides, got " .. litButtons())
output = {}
SlashCmdList.DOWNRANKFOREVER("helper")
check(logged("Hidden while you are shapeshifted") and logged("3 heal ranks on them"),
  "/dr helper says the glow hides in forms, and still counts the ranks")
check(ns.Glow.BarLines()[1]:find("^bars: 3 heal ranks") and ns.Glow.DebugText():find("^glow: hidden in a form, unit %- %(form%)"),
  "/dr health counts the ranks in a form too, got " .. ns.Glow.BarLines()[1] .. " / " .. ns.Glow.DebugText())
do
  -- Bars changed in a form are read again: shifting out in a fight where
  -- the game refuses the slots, the glow goes by the new bars.
  actions[1] = { "spell", hw3.id }
  eventFrame:Fire("OnEvent", "ACTIONBAR_SLOT_CHANGED", 1)
  world.combat = true
  local realInfo = GetActionInfo
  GetActionInfo = function() error("not in combat") end
  world.form = nil
  eventFrame:Fire("OnEvent", "UPDATE_SHAPESHIFT_FORM")
  check(litButtons() == "1,2", "out of the form in a fight, the slots changed in the form count, got " .. litButtons())
  GetActionInfo = realInfo
  actions[1] = { "spell", hw1.id }
  world.combat, world.form = false, 1
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
  check(litButtons() == "", "back in the form, hidden again, got " .. litButtons())

  -- In a form a button may show an empty slot that holds a heal once you
  -- shift out, and gates cannot be made in a fight: it gets them now.
  function UnitHealthMissing() return 0 end
  local paged = NewObject("CheckButton", "ActionButton6")
  paged.action = 6
  local function gateInCombat()
    world.combat = true
    local gate = ns.Gates.Get(paged, "forecast")
    world.combat = false
    return gate
  end
  world.form = nil
  eventFrame:Fire("OnEvent", "PLAYER_REGEN_ENABLED")
  check(not gateInCombat(), "out of a form an empty button needs no forecast gate")
  world.form = 1
  ns.Glow.Request()
  check(gateInCombat(), "in a form it gets one")
  paged.shown, UnitHealthMissing = false, nil
end
local formsBox = frame.helperDropdown.menuEntries[5]
check(formsBox.checkbox and not formsBox.isSelected(), "the helper dropdown has the forms checkbox, unticked")
formsBox.select()
check(ns.db.glowInForms and formsBox.isSelected() and litButtons() == "2", "ticking it lights the glow in the form, got "
  .. litButtons())
check(frame.helperDropdown.text == "Glow on bars", "the dropdown still shows the helper, got " .. tostring(frame.helperDropdown.text))
output = {}
SlashCmdList.DOWNRANKFOREVER("forms")
check(ns.db.glowInForms == false and litButtons() == "" and logged("glow while shapeshifted .*off"),
  "/dr forms turns it off again")
SlashCmdList.DOWNRANKFOREVER("forms on")
check(ns.db.glowInForms == true and litButtons() == "2", "/dr forms on")
SlashCmdList.DOWNRANKFOREVER("forms off")
output = {}
SlashCmdList.DOWNRANKFOREVER("forms maybe")
check(logged("usage: /dr forms"), "/dr forms rejects other words")
-- A paladin's aura can count as a form; it does not stop a heal.
local realClass = ns.playerClass
ns.playerClass = "PALADIN"
ns.Glow.Request()
check(not ns.Glow.DebugText():find("hidden in a form"), "a paladin's aura does not hide the glow")
ns.playerClass = realClass
world.form = nil
eventFrame:Fire("OnEvent", "UPDATE_SHAPESHIFT_FORM")
check(litButtons() == "2", "out of the form the glow is back, got " .. litButtons())
SlashCmdList.DOWNRANKFOREVER("") -- close the window

-- After a /reload without a restart the new helper files are missing.
local savedMacros = ns.Macros
ns.Macros = nil
output = {}
SlashCmdList.DOWNRANKFOREVER("macro list")
check(logged("restart the game fully"), "without the helper files, /dr macro asks for a restart")
SlashCmdList.DOWNRANKFOREVER("helper")
check(logged("restart the game fully"), "and /dr helper too")
SlashCmdList.DOWNRANKFOREVER("healing wave")
check(not frame.macroButton:IsShown(), "the macro button hides without the helper files")
SlashCmdList.DOWNRANKFOREVER("") -- close the window
ns.Macros = savedMacros

-- Probe: every Shaman rank, compared with the model.
level = 30
probe.rank1NoPenalty = true
output = {}
SlashCmdList.DOWNRANKFOREVER("probe")
print("--- /dr probe ---\n" .. table.concat(output, "\n"))
local report = ns.db.probe
local shamanRanks = 0
for _, s in ipairs(ns.Spells.SHAMAN) do shamanRanks = shamanRanks + #s.ranks end
local sum = report and report.summary
check(sum and sum.ranks == shamanRanks, "probe covers every Shaman rank")
check(sum and sum.full == 9 and sum.nopenalty == 1, "9 Healing Wave descriptions match, rank 1 lacks the penalty")
check(sum and sum.empty == shamanRanks - 10, "other spells have no description")
check(sum and sum.penaltyShown == 2, "penalty visible on Healing Wave ranks 2 and 3")
check(sum and sum.manaSame == shamanRanks and sum.manaDiff == 0, "mana costs match the data")
check(sum and sum.castDiff == 0 and sum.castMissing == 0, "cast times match the data")
check(sum and sum.learnedMissing == shamanRanks, "no learn-level API in the mock")
check(report and #report.spellbook == 2 and report.spellbookTotal == 3, "spellbook scan keeps the addon's spells")
check(report and report.apis.description == "C_Spell.GetSpellDescription", "description API detected")
check(report and report.ranks[1].tooltip == "Healing Wave | (Rank 1) | 25 Mana", "tooltip lines recorded")
check(logged("type /reload to save"), "probe tells you to /reload")

output = {}
SlashCmdList.DOWNRANKFOREVER("probe healing wave")
print("--- /dr probe healing wave (first lines) ---\n" .. table.concat(output, "\n", 1, 6))
check(logged("Rank 1 .*%[nopenalty%]") and logged("Rank 3 .*%[full%]"), "per-rank probe lines")
check(ns.db.probeSpells["healing-wave"].summary.ranks == 10, "single-spell probe covers its 10 ranks")
check(ns.db.probe.summary.ranks == shamanRanks, "single-spell probe keeps the class report")
check(not logged("Wear spell power gear"), "no low-power warning at 200 Spell Healing")

-- Real descriptions from a level 31 druid with 4 spell power (game build
-- 1.60.1.70959). Shown amounts are rounded down, and the data's min-max
-- ranges are a point or two narrower than the game's.
local real = {
  rejuvenation = { "Heals the target for %s over 12 sec.",
    { 33 }, { 50 }, { 95 }, { 131 }, { 171 }, { 207 }, { 287 }, { 379 }, { 499 }, { 647 }, { 779 } },
  ["healing-touch"] = { "Heals a friendly target for %s to %s.",
    { 40, 55 }, { 96, 121 }, { 191, 236 }, { 341, 416 }, { 514, 621 }, { 645, 777 }, { 822, 982 },
    { "1,075", "1,279" }, { "1,392", "1,648" }, { "1,766", "2,082" }, { "2,143", "2,529" } },
  regrowth = { "Heals a friendly target for %s to %s and another %s over 21 sec.",
    { 90, 105, 92 }, { 166, 189, 155 }, { 235, 268, 225 }, { 296, 335, 295 }, { 371, 420, 365 },
    { 475, 536, 477 }, { 609, 684, 617 }, { 772, 865, 792 }, { 966, "1,079", 995 } },
  starfire = { "Causes %s to %s Arcane damage to the target.",
    { 115, 137 }, { 153, 184 }, { 187, 223 }, { 257, 305 }, { 345, 407 }, { 436, 514 }, { 494, 580 } },
  wrath = { "Causes %s to %s Nature damage to the target.",
    { 16, 19 }, { 22, 27 }, { 33, 38 }, { 39, 46 }, { 44, 51 }, { 53, 60 }, { 66, 75 }, { 88, 99 } },
  moonfire = { "Burns the enemy for %s to %s Arcane damage and then an additional %s Arcane damage over 12 sec.",
    { 10, 13, 13 }, { 15, 20, 26 }, { 25, 30, 38 }, { 37, 44, 54 }, { 48, 57, 78 }, { 54, 65, 94 },
    { 67, 80, 126 }, { 83, 100, 158 }, { 102, 121, 198 }, { 124, 147, 242 } },
  tranquility = { "Regenerates all nearby party members within 20 yards for %s every 2 sec for 10 sec.",
    { 87 }, { 129 }, { 196 }, { 285 } },
}
local savedDescription, savedLevel = C_Spell.GetSpellDescription, level
local savedDamage = GetSpellBonusDamage
C_Spell.GetSpellDescription = function(id)
  local rank = ns.BySpellID[id]
  local spell = rank and real[rank.spell.key]
  if not spell then return "" end
  local unpackValues = unpack or table.unpack
  return spell[1]:format(unpackValues(spell[rank.rank + 1]))
end
GetSpellBonusHealing = function() return 4 end
GetSpellBonusDamage = function() return 4 end
level = 31

local function probeReal(key)
  output = {}
  SlashCmdList.DOWNRANKFOREVER("probe " .. key:gsub("-", " "))
  local report = ns.db.probeSpells[key]
  local verdicts = {}
  for _, entry in ipairs(report.ranks) do
    verdicts[#verdicts + 1] = ("%d=%s(%s/%s)"):format(entry.rank, entry.verdict,
      tostring(entry.measuredShare), tostring(entry.noise))
  end
  return report.summary, table.concat(verdicts, " ")
end

local rs, rv = probeReal("rejuvenation")
check(rs.full == 11, "real Rejuvenation: all 11 match the rule, got " .. rv)
check(rs.penaltyShown == 2, "real Rejuvenation: ranks 1 and 2 show the penalty, got " .. rv)
check(logged("Wear spell power gear"), "low-power warning at 4 spell power")
rs, rv = probeReal("starfire")
check(rs.full == 7, "real Starfire: all 7 match the rule, got " .. rv)
rs, rv = probeReal("wrath")
check(rs.nomatch == 0 and rs.unclear == 8, "real Wrath: too little spell power to tell, got " .. rv)
rs, rv = probeReal("moonfire")
check(rs.nomatch == 0 and rs.penaltyMissing == 0, "real Moonfire: no contradiction, got " .. rv)
rs, rv = probeReal("healing-touch")
check(rs.nomatch == 0 and rs.penaltyMissing == 0, "real Healing Touch: no contradiction, got " .. rv)
rs, rv = probeReal("regrowth")
check(rs.nomatch == 0 and rs.penaltyMissing == 0, "real Regrowth: no contradiction, got " .. rv)
rs, rv = probeReal("tranquility")
check(rs.nomatch == 0, "real Tranquility: ticks read from 'every 2 sec', got " .. rv)

-- A rank the probe cannot measure is reported, not dropped: its chat line
-- needs every field as text, since Lua 5.1's %s rejects nil.
local savedHealing = GetSpellBonusHealing
GetSpellBonusHealing = function() error("no spell power yet") end
output = {}
SlashCmdList.DOWNRANKFOREVER("probe healing wave")
check(logged("Rank 1 .*probe error: .*no spell power yet") and logged("model error, base error"),
  "a probe error is printed for its rank")
check(logged("type /reload to save"), "a probe with errors still finishes")
GetSpellBonusHealing = savedHealing

-- With every spell cached, the report is built once, right after queueing.
output = {}
timers.queue = true
SlashCmdList.DOWNRANKFOREVER("probe healing wave")
local reportsNow = 0
for _, text in ipairs(output) do if text:find("type /reload to save") then reportsNow = reportsNow + 1 end end
flushTimers()
local reportsAfter = 0
for _, text in ipairs(output) do if text:find("type /reload to save") then reportsAfter = reportsAfter + 1 end end
check(reportsNow == 1 and reportsAfter == 1, ("a cached probe reports once at once, got %d then %d"):format(reportsNow, reportsAfter))

-- Channels: some texts show one tick, others the total (vanilla wording),
-- with talents raising the game's amount above the data's.
local function readValue(class, key, rankNo, lvl, power, template, talent)
  local rank = spellRank(class, key, rankNo)
  local model = ns.EvaluateRank(rank, lvl, power)
  local shown = math.floor(model.total * talent / (template.perTick and model.parts[1].ticks or 1))
  local found = ns.ReadDescription(template.text:format(shown, shown), rank, model)
  return found and found[1].value, template.perTick and shown * model.parts[1].ticks or shown
end
local channelTexts = {
  { "PRIEST", "mind-flay", { text = "Assault the target's mind with Shadow energy, causing %d Shadow damage over 3 sec and slowing their movement speed by 50%%." } },
  { "WARLOCK", "drain-soul", { text = "Drains the soul of the target, causing %d Shadow damage over 15 sec.  If the target dies while being drained, the caster gains a Soul Shard." } },
  { "PRIEST", "starshards", { text = "Rains starshards down on the enemy target's head, causing %d Arcane damage over 6 sec." } },
  { "MAGE", "arcane-missiles", { perTick = true, text = "Launches Arcane Missiles at the enemy, causing %d Arcane damage each second for 3 sec." } },
  { "DRUID", "tranquility", { perTick = true, text = "Regenerates all nearby party members within 20 yards for %d every 2 sec for 10 sec." } },
  { "WARLOCK", "drain-life", { perTick = true, text = "Transfers %d health every 1 sec from the target to the caster.  Lasts 5 sec." } },
  { "WARLOCK", "hellfire", { perTick = true, text = "Ignites the area surrounding the caster, causing %d Fire damage to herself and %d Fire damage to all nearby enemies every 1 sec.  Lasts 15 sec." } },
}
for _, case in ipairs(channelTexts) do
  local class, key, template = case[1], case[2], case[3]
  local list
  for _, s in ipairs(ns.Spells[class]) do if s.key == key then list = s.ranks end end
  for rankNo, rank in ipairs(list) do
    for _, power in ipairs({ 0, 80, 150, 200, 400 }) do
      for _, talent in ipairs({ 1, 1.15, 1.25 }) do
        local lvl = math.min(60, rank.level + 10)
        local value, expected = readValue(class, key, rankNo, lvl, power, template, talent)
        check(value == expected, ("%s rank %d at %d power, talents x%s, reads %s from its text, got %s"):format(
          key, rankNo, power, tostring(talent), tostring(expected), tostring(value)))
      end
    end
  end
end

-- A range is not built from two unrelated numbers ("within 10 yards ... for 52").
do
  local rank = spellRank("PRIEST", "holy-nova", 1)
  local model = ns.EvaluateRank(rank, 24, 40)
  local low, high = math.floor(model.low) + 2, math.floor(model.high) + 2
  local healLow = ns.Round(model.parts[1].amount * 2 - 10) -- (10 + healLow) / 2 sits on the model
  local text = ("Causes an explosion of holy light around the caster, causing %d to %d Holy damage to all enemy targets within 10 yards and healing all party members within 10 yards for %d to %d."):format(
    low, high, healLow, healLow + 8)
  local found = ns.ReadDescription(text, rank, model)
  check(found and found[1].low == low and found[1].high == high,
    ("Holy Nova reads %d to %d, got %s"):format(low, high, found and (found[1].low .. " to " .. found[1].high) or "nothing"))
end

-- Talents raise a heal over time far above the data, and lengthen it: the
-- druid's Rejuvenation and Regrowth (probe at level 56). The text's duration
-- is never taken for the amount, and is read as the game's duration.
do
  local rank = spellRank("DRUID", "rejuvenation", 9)
  local model = ns.EvaluateRank(rank, 56, 0)
  for _, case in ipairs({ { 1, 12 }, { 1.74, 15 }, { 2.5, 15 } }) do
    local shown = math.floor(model.total * case[1])
    local found = ns.ReadDescription(("Heals the target for %d over %d sec."):format(shown, case[2]), rank, model)
    check(found and found[1].value == shown and found[1].duration == case[2],
      ("Rejuvenation x%s over %d s reads %d, got %s over %s"):format(tostring(case[1]), case[2], shown,
        found and tostring(found[1].value) or "nothing", found and tostring(found[1].duration) or "-"))
  end
  check(ns.ReadDescription("Heals the target over 15 sec.", rank, model) == nil, "a duration alone is no amount")
  local inYards = ns.ReadDescription(("Heals the target within 30 yards for %d."):format(math.floor(model.total * 1.74)), rank, model)
  check(inYards and inYards[1].duration == nil, "a range in yards is no duration")
  local wg = spellRank("DRUID", "wild-growth", 1)
  local wm = ns.EvaluateRank(wg, 56, 0)
  for _, factor in ipairs({ 1, 1.21, 2 }) do
    local shown = math.floor(wm.total * factor)
    local wf = ns.ReadDescription(("Heals up to 5 friendly party or raid members within 15 yards of the target for %d over 7 sec."):format(shown), wg, wm)
    check(wf and wf[1].value == shown and wf[1].duration == 7,
      ("Wild Growth x%s reads %d over 7 s, got %s over %s"):format(tostring(factor), shown,
        wf and tostring(wf[1].value) or "nothing", wf and tostring(wf[1].duration) or "-"))
  end
  local res
  local savedText = C_Spell.GetSpellDescription
  C_Spell.GetSpellDescription = function(id)
    return id == rank.id and ("Heals the target for %d over 15 sec."):format(math.floor(model.total * 1.74)) or ""
  end
  res = ns.EvaluateLive(rank, 56, 0)
  C_Spell.GetSpellDescription = savedText
  check(res.source == "game" and res.duration == 15, "the game's duration is the rank's, got " .. tostring(res.duration))
  check(ns.EvaluateRank(rank, 56, 0).duration == 12, "without a text the data's")
  local regrowth = spellRank("DRUID", "regrowth", 9)
  local rm = ns.EvaluateRank(regrowth, 56, 0)
  local low, high = math.floor(rm.parts[1].low * 1.1), math.floor(rm.parts[1].high * 1.1)
  local hot = math.floor(rm.parts[2].amount * 1.21 * 27 / 21)
  local found = ns.ReadDescription(("Heals a friendly target for %d to %d and another %d over 27 sec."):format(low, high, hot),
    regrowth, rm)
  check(found and found[1].low == low and found[1].high == high and found[2].value == hot and found[2].duration == 27,
    ("talented Regrowth reads %d to %d and %d over 27 s"):format(low, high, hot))
end

-- Talent factors: the ratio of the game's numbers to the data's that the
-- ranks of a spell share. Texts as a level 56 druid's, at 0 spell power.
do
  local function entries(key, lvl, make)
    local list = {}
    for _, s in ipairs(ns.Spells.DRUID) do
      if s.key == key then
        for _, rank in ipairs(s.ranks) do
          if rank.level <= lvl then
            local model = ns.EvaluateRank(rank, lvl, 0)
            list[#list + 1] = { numbers = ns.ParseNumbers(make(model, rank)), model = model, rank = rank }
          end
        end
      end
    end
    return list
  end
  local function near(value, want) return value and math.abs(value / want - 1) < 0.02 end
  local rejuv = ns.FindTalentFactors(entries("rejuvenation", 56, function(m)
    return ("Heals the target for %d over 15 sec."):format(math.floor(m.total * 1.74))
  end))
  check(rejuv and near(rejuv[1], 1.74), "Rejuvenation's factor is 1.74, got " .. tostring(rejuv and rejuv[1]))
  local regrowth = ns.FindTalentFactors(entries("regrowth", 56, function(m)
    return ("Heals a friendly target for %d to %d and another %d over 27 sec."):format(
      math.floor(m.parts[1].low * 1.1), math.floor(m.parts[1].high * 1.1), math.floor(m.parts[2].amount * 1.556))
  end))
  check(regrowth and near(regrowth[1], 1.1) and near(regrowth[2], 1.556),
    ("Regrowth's factors are 1.1 and 1.556, got %s and %s"):format(tostring(regrowth and regrowth[1]), tostring(regrowth and regrowth[2])))
  local plain = ns.FindTalentFactors(entries("healing-touch", 56, function(m)
    return ("Heals a friendly target for %d to %d."):format(math.floor(m.low), math.floor(m.high))
  end))
  check(plain == nil, "without talents there is no factor, got " .. tostring(plain and plain[1]))
  local growth = ns.FindTalentFactors(entries("wild-growth", 60, function(m)
    return ("Heals up to 5 friendly party or raid members within 15 yards of the target for %d over 7 sec."):format(
      math.floor(m.total * 1.21))
  end))
  check(growth and near(growth[1], 1.21), "Wild Growth's factor is 1.21, got " .. tostring(growth and growth[1]))
  -- Another number that grows with the ranks: the factor nearer 1 wins.
  local decoy = ns.FindTalentFactors(entries("rejuvenation", 56, function(m)
    return ("Absorbs %d damage and heals the target for %d over 15 sec."):format(math.floor(m.total * 2), math.floor(m.total * 1.2))
  end))
  check(decoy and near(decoy[1], 1.2), "of two growing numbers the nearer is the amount, got " .. tostring(decoy and decoy[1]))
  local one = entries("healing-touch", 1, function(m) return ("Heals for %d to %d."):format(math.floor(m.low), math.floor(m.high)) end)
  check(#one == 1 and ns.FindTalentFactors(one) == nil, "one rank tells no factor")
  local none = ns.FindTalentFactors(entries("healing-touch", 56, function() return "Heals a friendly target." end))
  check(none == nil, "texts without amounts tell no factor")

  -- A talent far above the data (+50%) is still read, and planning at another
  -- level keeps it.
  local savedText, savedClass = C_Spell.GetSpellDescription, ns.playerClass
  ns.playerClass = "DRUID"
  C_Spell.GetSpellDescription = function(id)
    local rank = ns.BySpellID[id]
    if not rank or rank.spell.key ~= "healing-touch" then return "" end
    local m = ns.EvaluateRank(rank, 56, 0)
    return ("Heals a friendly target for %d to %d."):format(math.floor(m.low * 1.5), math.floor(m.high * 1.5))
  end
  local touch = spellRank("DRUID", "healing-touch", 5)
  local m5 = ns.EvaluateRank(touch, 56, 0)
  local res = ns.EvaluateLive(touch, 56, 0)
  check(res.source == "game" and res.low == math.floor(m5.low * 1.5),
    ("Healing Touch at +50%% reads %d, got %s from %s"):format(math.floor(m5.low * 1.5), tostring(res.low), res.source))
  local plan = ns.AnalyzeSpell(touch.spell, 40, 0, function() return true end, ns.Evaluator(touch.spell, 40))
  local m40 = ns.EvaluateRank(touch, 40, 0)
  check(not plan.live and plan.results[5].talented and near(plan.results[5].total, m40.total * 1.5),
    ("planning at level 40 keeps the talents: %d, got %s"):format(math.floor(m40.total * 1.5), tostring(plan.results[5].total)))
  local scaled = ns.EvaluateRank(touch, 56, 0, nil, { 1.5 })
  check(near(scaled.low, m5.low * 1.5) and near(scaled.high, m5.high * 1.5) and near(scaled.instantLow, m5.instantLow * 1.5)
    and scaled.talented and not m5.talented, "a factor scales the range and the direct part")
  -- In combat the factors found are not kept for planning.
  ns.ForgetTalentsForTest()
  world.combat = true
  ns.EvaluateLive(touch, 56, 0)
  check(ns.Evaluator(touch.spell, 40) == ns.EvaluateRank, "texts read in combat do not set the planning factors")
  world.combat = false
  -- New texts or spell power: worked out again. Without talents, none kept.
  ns.EvaluateLive(touch, 56, 0)
  check(ns.Evaluator(touch.spell, 40) ~= ns.EvaluateRank, "out of combat they do")
  C_Spell.GetSpellDescription = function(id)
    local rank = ns.BySpellID[id]
    if not rank or rank.spell.key ~= "healing-touch" then return "" end
    local m = ns.EvaluateRank(rank, 56, 0)
    return ("Heals a friendly target for %d to %d."):format(math.floor(m.low), math.floor(m.high))
  end
  ns.EvaluateLive(touch, 56, 0)
  check(ns.Evaluator(touch.spell, 40) == ns.EvaluateRank, "talents gone: planning uses the data again")
  -- An analysis gathers the texts once, not once per rank.
  local asked = 0
  local plainText = C_Spell.GetSpellDescription
  C_Spell.GetSpellDescription = function(id) asked = asked + 1; return plainText(id) end
  ns.AnalyzeSpell(touch.spell, 56, 1, function() return true end, ns.EvaluateLive)
  check(asked <= 2 * #touch.spell.ranks, ("an analysis asks for each text about twice, asked %d for %d ranks"):format(asked, #touch.spell.ranks))
  ns.playerClass = "PRIEST"
  check(ns.Evaluator(touch.spell, 40) == ns.EvaluateRank, "another class plans with the data")
  C_Spell.GetSpellDescription, ns.playerClass = savedText, savedClass
  ns.ForgetTalentsForTest()
end

C_Spell.GetSpellDescription, level = savedDescription, savedLevel
GetSpellBonusHealing = function() return 200 end
GetSpellBonusDamage = savedDamage

-- A saved variable that is not a table at all starts over with the defaults.
DownrankForeverDB = 42
eventFrame:Fire("OnEvent", "ADDON_LOADED", ADDON)
check(type(ns.db) == "table" and ns.db == DownrankForeverDB and ns.db.tooltip == true,
  "a saved variable that is not a table is replaced")

-- Saved macro names are kept only if the addon could have made them: "DR "
-- and at most 16 bytes of plain text. Another name could be one of the
-- player's own macros, which the addon would then rewrite or delete.
DownrankForeverCharDB = { macros = {
  ["healing-wave"] = "DR Healing Wave", regrowth = true, swp = "DR Слово Т",
  ["flash-heal"] = "MyMacro", heal = "DR |cffff0000x", renew = "DR Renew\n/run x",
  ["lesser-heal"] = "DR name too long!", [5] = "DR Five", rejuvenation = "",
} }
eventFrame:Fire("OnEvent", "ADDON_LOADED", ADDON)
local keptNames = ns.charDB.macros
check(keptNames["healing-wave"] == "DR Healing Wave" and keptNames.regrowth == true and keptNames.swp == "DR Слово Т",
  "saved macro names the addon makes are kept")
local dropped = {}
for _, key in ipairs({ "flash-heal", "heal", "renew", "lesser-heal", 5, "rejuvenation" }) do
  if keptNames[key] ~= nil then dropped[#dropped + 1] = tostring(key) end
end
check(#dropped == 0, "saved macro names the addon would not make are dropped, kept: " .. table.concat(dropped, ", "))

-- Nothing went wrong behind the addon's error handling, beyond the
-- deliberate test errors.
local expected = { "test failure", "first handler fails", "health reading broke", "health check broke" }
local function isExpected(message)
  for _, text in ipairs(expected) do
    if message:find(text, 1, true) then return true end
  end
  return false
end
for _, message in ipairs(reports) do
  check(isExpected(message), "unexpected error report: " .. message)
end
for _, message in ipairs(handlerErrors) do
  check(isExpected(message), "unexpected error: " .. message)
end
for _, what in ipairs(violations) do
  check(false, "the game would refuse: " .. what)
end

print(failures == 0 and "smoke test passed" or (failures .. " smoke failures"))
os.exit(failures == 0 and 0 or 1)
