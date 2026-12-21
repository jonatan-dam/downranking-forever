-- The rank table window (/dr): every rank of a spell at a level and spell
-- power you can change, like the table in the downranking guide.
local _, ns = ...

local UI = {}
ns.UI = UI

local KIND_COLOR = {
  heal = { 0.55, 1, 0.55 },
  absorb = { 0.6, 0.85, 1 },
  damage = { 1, 0.6, 0.45 },
}
-- The per-second column is titled DPS or HPS for the selected spell.
local COLUMNS = {
  { key = "rank", title = "Rank", width = 40, justify = "LEFT" },
  { key = "level", title = "Learned", width = 54 },
  { key = "mana", title = "Mana", width = 48 },
  { key = "cast", title = "Cast", width = 46 },
  { key = "amount", title = "Amount", width = 62 },
  { key = "perMana", title = "Per mana", width = 62 },
  { key = "perSecond", title = "HPS", width = 50 },
  { key = "share", title = "Bonus", width = 52 },
  { key = "verdict", title = "", width = 128, justify = "LEFT" },
}
local MAX_SPELLS, MAX_RANKS = 18, 12
local LIST_X, LIST_W, TOP = 20, 180, -112
local LINE_H = 20
local TABLE_X = LIST_X + LIST_W + 16
local TABLE_W = 0
for _, col in ipairs(COLUMNS) do TABLE_W = TABLE_W + col.width end
local FRAME_W = TABLE_X + TABLE_W + 22
local FRAME_H = -TOP + MAX_SPELLS * LINE_H + 28

local frame
local state = {
  class = nil,      -- class whose spells are listed
  selected = {},    -- [class] = spell key
  level = nil,      -- what-if level (nil = yours)
  powers = {},      -- what-if spell power by stat label (missing = yours)
}

local function FindSpell(list, key)
  for _, spell in ipairs(list) do
    if spell.key == key then return spell end
  end
end

local function SelectedSpell()
  local list = ns.Spells[state.class] or {}
  return FindSpell(list, state.selected[state.class]) or list[1]
end

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------

local function RowOnEnter(self)
  local res = self.res
  if not res then return end
  local rank = res.rank
  local spell = rank.spell
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:AddLine(("%s (%s)"):format(ns.GetSpellName(spell), ns.RankLabel(rank)), 1, 0.82, 0)
  local source = res.talented and "Estimated from the addon's data, with your talents as your tooltips show them"
    or "Estimated from the addon's data"
  if res.source == "game" then
    source = "Numbers from the game"
  elseif self.live and res.gameMana then
    source = "Amount estimated from the addon's data, mana cost from the game"
  end
  GameTooltip:AddLine(source, 0.6, 0.6, 0.6)
  GameTooltip:AddDoubleLine("Learned at level", rank.level, 1, 1, 1, 1, 1, 1)
  GameTooltip:AddDoubleLine("From the rank", ns.Round(res.fromRank), 1, 1, 1, 1, 1, 1)
  GameTooltip:AddDoubleLine("From your spell power", ("%d (%s of its bonus)"):format(
    ns.Round(res.fromGear), ns.Pct(res.share)), 1, 1, 1, 1, 1, 1)
  if res.high - res.low >= 1 then
    GameTooltip:AddDoubleLine("Range", ("%d to %d"):format(ns.Round(res.low), ns.Round(res.high)), 1, 1, 1, 1, 1, 1)
  end
  GameTooltip:AddDoubleLine("Full bonus until level", ns.FadeStartLevel(rank.level) - 1, 1, 1, 1, 1, 1, 1)
  GameTooltip:AddDoubleLine("No bonus from level", ns.FadeEndLevel(rank.level), 1, 1, 1, 1, 1, 1)
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine(("/cast %s(%s)"):format(ns.GetSpellName(spell), ns.RankLabel(rank)), 0.6, 0.6, 0.6)
  if ns.IsRankKnown(rank) then
    GameTooltip:AddLine("Drag to an action bar, shift-click to put the macro line in chat", 0.5, 0.5, 0.5)
  end
  GameTooltip:Show()
end

local function RowOnDragStart(self)
  local res = self.res
  if not res or InCombatLockdown() or not ns.IsRankKnown(res.rank) then return end
  if C_Spell and C_Spell.PickupSpell then
    C_Spell.PickupSpell(res.rank.id)
  elseif PickupSpell then
    PickupSpell(res.rank.id)
  end
end

local function RowOnClick(self)
  local res = self.res
  if not res or not IsShiftKeyDown() then return end
  local text = ("/cast %s(%s)"):format(ns.GetSpellName(res.rank.spell), ns.RankLabel(res.rank))
  local editBox = ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow()
  if editBox then
    editBox:Insert(text)
  elseif ChatFrame_OpenChat then
    ChatFrame_OpenChat(text)
  end
end

local function CreateRow(parent, index)
  local row = CreateFrame("Button", nil, parent)
  row:SetSize(TABLE_W, LINE_H)
  row:SetPoint("TOPLEFT", TABLE_X, TOP - LINE_H * index)
  row.bg = row:CreateTexture(nil, "BACKGROUND")
  row.bg:SetAllPoints()
  row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
  row.cells = {}
  local x = 0
  for _, col in ipairs(COLUMNS) do
    local cell = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cell:SetPoint("LEFT", x + 4, 0)
    cell:SetWidth(col.width - 8)
    cell:SetJustifyH(col.justify or "RIGHT")
    cell:SetWordWrap(false)
    row.cells[col.key] = cell
    x = x + col.width
  end
  row:RegisterForDrag("LeftButton")
  row:SetScript("OnEnter", RowOnEnter)
  row:SetScript("OnLeave", GameTooltip_Hide)
  row:SetScript("OnDragStart", RowOnDragStart)
  row:SetScript("OnClick", RowOnClick)
  return row
end

local function FillRow(row, res, index, analysis)
  row.res = res
  row.live = analysis.live
  local rank = res.rank
  local c = row.cells
  c.rank:SetText(rank.rank)
  c.level:SetText(rank.level)
  c.mana:SetText(res.mana)
  c.cast:SetText(res.cast > 0 and ("%.1fs"):format(res.cast) or "Instant")
  -- An asterisk marks a rank estimated from the data in a game-numbers view.
  local estimated = analysis.live and res.source ~= "game"
  c.amount:SetText(ns.Round(res.total) .. (estimated and "*" or ""))
  c.perMana:SetText(("%.2f"):format(res.perMana))
  c.perSecond:SetText(ns.Round(res.perSecond))
  c.share:SetText(ns.Pct(res.share))
  c.verdict:SetText(ns.VerdictText(res))

  local dim = res.verdict == "unavailable" or res.verdict == "drop"
  for _, col in ipairs(COLUMNS) do
    if col.key ~= "verdict" then
      local v = dim and 0.55 or 1
      c[col.key]:SetTextColor(v, v, v)
    end
  end
  if not dim then
    if res.share <= 0 then
      c.share:SetTextColor(1, 0.25, 0.25)
    elseif res.share < 1 then
      c.share:SetTextColor(1, 0.6, 0.2)
    end
    -- The winning cell of each "best" in its color: per mana gold, per second blue.
    if res.isBestMana then c.perMana:SetTextColor(1, 0.82, 0) end
    if res.isFastest then c.perSecond:SetTextColor(0.4, 0.8, 1) end
  end

  if res.verdict == "best" then
    row.bg:SetColorTexture(1, 0.82, 0, 0.18)
  elseif res.verdict == "fastest" then
    row.bg:SetColorTexture(0.4, 0.8, 1, 0.14)
  elseif index % 2 == 0 then
    row.bg:SetColorTexture(1, 1, 1, 0.05)
  else
    row.bg:SetColorTexture(0, 0, 0, 0)
  end
  row:Show()
end

---------------------------------------------------------------------------
-- Summary under the table
---------------------------------------------------------------------------

local function Summary(spell, analysis)
  local lines = {}
  local best, top, fastest = analysis.best, analysis.top, analysis.fastest
  if not best then
    lines[#lines + 1] = ("No rank of %s is available at level %d."):format(ns.GetSpellName(spell), analysis.level)
  else
    local C = ns.VERDICT_COLOR
    local speed = ns.SpeedLabel(spell)
    if best == top then
      lines[#lines + 1] = ("Best for mana: %s, your top rank."):format(ns.Color(C.best, ns.RankLabel(best.rank)))
    else
      lines[#lines + 1] = ("Best for mana: %s, %s more per mana than your top rank (%s)."):format(
        ns.Color(C.best, ns.RankLabel(best.rank)), ns.Pct(ns.PerManaGain(best, top)), ns.RankLabel(top.rank))
    end
    lines[#lines + 1] = ("Best %s: %s, %d per second of casting%s."):format(
      speed, ns.Color(C.fastest, ns.RankLabel(fastest.rank)), ns.Round(fastest.perSecond),
      fastest == best and ", also the best for mana" or "")
    if spell.kind == "damage" then
      lines[#lines + 1] = "Cast the best DPS rank while mana lasts. The best for mana stretches it over a long fight, and a low rank is also worth it for its effect (like a rank 1 Frostbolt to slow)."
    else
      lines[#lines + 1] = "Cast the best rank for mana when damage is light or mana runs low, the best HPS rank when you need healing fast, and the smallest one that covers what is missing."
    end
  end

  local notes = {}
  if analysis.live then
    notes[#notes + 1] = "Amounts, mana and cast times are the game's own, with your talents and haste."
    for _, res in ipairs(analysis.results) do
      if res.source ~= "game" then
        notes[#notes + 1] = res.scale
          and "* Amount estimated from the addon's data, scaled to the ranks the game describes: the game's text was not available."
          or "* Amount estimated from the addon's data: the game's text was not available."
        break
      end
    end
  else
    local talented = analysis.results[1] and analysis.results[1].talented
    notes[#notes + 1] = talented
      and "Estimated from the addon's data for this level and spell power, with your talents as your tooltips show them."
      or "Estimated from the addon's data for this level and spell power."
    if analysis.level > ns.MEASURED_TO then
      notes[#notes + 1] = ("Above level %d the penalty extends the rule measured in the beta."):format(ns.MEASURED_TO)
    end
  end
  for _, part in ipairs(spell.ranks[1].parts) do
    if part.chain and part.chain > 1 then
      notes[#notes + 1] = ("Amounts count all %d targets."):format(part.chain)
      break
    end
  end
  if spell.unverified then
    notes[#notes + 1] = "This spell's numbers are not confirmed yet."
  end
  notes[#notes + 1] = "Crits raise every rank by the same share, so they do not change which rank is best."
  lines[#lines + 1] = ns.Color("9d9d9d", table.concat(notes, " "))
  return table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Frame
---------------------------------------------------------------------------

local function NumberBox(parent, width, onCommit)
  local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  box:SetSize(width, 20)
  box:SetAutoFocus(false)
  box:SetNumeric(true)
  box:SetMaxLetters(5)
  box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEscapePressed", function(self)
    self.cancelled = true
    self:ClearFocus()
  end)
  box:SetScript("OnEditFocusLost", function(self)
    if self.cancelled then
      self.cancelled = nil
    else
      onCommit(tonumber(self:GetText()))
    end
    UI.Refresh()
  end)
  return box
end

local function CreateMainFrame()
  local f = CreateFrame("Frame", "DownrankForeverFrame", UIParent, "BackdropTemplate")
  f:SetSize(FRAME_W, FRAME_H)
  f:SetFrameStrata("DIALOG")
  f:SetToplevel(true)
  f:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 },
  })
  f:EnableMouse(true)
  f:SetMovable(true)
  f:SetClampedToScreen(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relativePoint, x, y = self:GetPoint()
    ns.db.position = { point, relativePoint, x, y }
  end)
  f:SetScript("OnShow", function() UI.Refresh() end)
  f:Hide()
  tinsert(UISpecialFrames, "DownrankForeverFrame")

  local pos = ns.db.position
  if not (pos and pcall(f.SetPoint, f, pos[1], UIParent, pos[2], pos[3], pos[4])) then
    ns.db.position = nil
    f:ClearAllPoints()
    f:SetPoint("CENTER")
  end

  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -6, -6)

  local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOP", 0, -18)
  title:SetText("Downrank Forever")

  if ns.SettingsPage then
    local options = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    options:SetSize(80, 22)
    options:SetPoint("TOPLEFT", LIST_X, -16)
    options:SetText("Settings")
    options:SetScript("OnClick", function()
      if not InCombatLockdown() then f:Hide() end
      ns.SettingsPage.Open()
    end)
    f.optionsButton = options
  end

  -- Controls: class, level, spell power.
  -- The class dropdown uses the client's menu system, as Questie and
  -- Auctionator do in Forever. Each class is a radio entry; the dropdown shows
  -- the selected one.
  local classDropdown = CreateFrame("DropdownButton", nil, f, "WowStyle1DropdownTemplate")
  classDropdown:SetWidth(LIST_W)
  classDropdown:SetPoint("TOPLEFT", LIST_X, -46)
  classDropdown:SetupMenu(function(_, rootDescription)
    for _, class in ipairs(ns.CLASS_ORDER) do
      rootDescription:CreateRadio(ns.ClassLabel(class),
        function() return state.class == class end,
        function()
          state.class = class
          -- Refresh after the menu has handled the click: it rebuilds the menu.
          C_Timer.After(0, UI.Refresh)
          return MenuResponse and MenuResponse.Close
        end,
        class)
    end
  end)
  f.classDropdown = classDropdown

  local levelLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  levelLabel:SetPoint("TOPLEFT", TABLE_X, -51)
  levelLabel:SetText("Level")
  f.levelBox = NumberBox(f, 34, function(value)
    if value then
      value = math.max(1, math.min(80, value))
      state.level = value ~= UnitLevel("player") and value or nil
    end
  end)
  f.levelBox:SetPoint("LEFT", levelLabel, "RIGHT", 10, 0)

  f.powerLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  f.powerLabel:SetPoint("LEFT", f.levelBox, "RIGHT", 18, 0)
  f.powerBox = NumberBox(f, 48, function(value)
    local spell = SelectedSpell()
    if not value or not spell then return end
    -- Your own spell power is no what-if: leaving the box unchanged keeps the
    -- game's numbers and follows your gear.
    local own = value == ns.Round(ns.GetPlayerPower(spell))
    state.powers[ns.PowerLabel(spell)] = (not own) and value or nil
  end)
  f.powerBox:SetPoint("LEFT", f.powerLabel, "RIGHT", 10, 0)

  local reset = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  reset:SetSize(110, 22)
  reset:SetPoint("LEFT", f.powerBox, "RIGHT", 12, 0)
  reset:SetText("My character")
  reset:SetScript("OnClick", function()
    state.level = nil
    wipe(state.powers)
    if ns.Spells[ns.playerClass or ""] then state.class = ns.playerClass end
    UI.Refresh()
  end)

  f.modeText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.modeText:SetPoint("LEFT", reset, "RIGHT", 10, 0)
  f.modeText:SetPoint("RIGHT", f, "RIGHT", -20, 0)
  f.modeText:SetJustifyH("LEFT")

  -- Second row: the one-button helpers.
  local helperDropdown = CreateFrame("DropdownButton", nil, f, "WowStyle1DropdownTemplate")
  helperDropdown:SetWidth(LIST_W)
  helperDropdown:SetPoint("TOPLEFT", LIST_X, -76)
  helperDropdown:SetupMenu(function(_, rootDescription)
    for _, mode in ipairs(ns.HELPER_MODES) do
      rootDescription:CreateRadio(mode.label,
        function() return ns.db.helper == mode.key end,
        function()
          C_Timer.After(0, function() ns.SetHelper(mode.key) end)
          return MenuResponse and MenuResponse.Close
        end,
        mode.key)
    end
    -- Druid forms, Ghost Wolf and Shadowform keep you from healing.
    if rootDescription.CreateCheckbox then
      if rootDescription.CreateDivider then rootDescription:CreateDivider() end
      rootDescription:CreateCheckbox("Glow while shapeshifted",
        function() return ns.db.glowInForms end,
        function()
          ns.SetGlowInForms(not ns.db.glowInForms)
          return MenuResponse and MenuResponse.Refresh
        end)
    end
  end)
  f.helperDropdown = helperDropdown

  f.macroButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.macroButton:SetSize(110, 22)
  f.macroButton:SetPoint("TOPLEFT", TABLE_X - 4, -78)
  f.macroButton:SetText("Make macro")
  f.macroButton:SetScript("OnClick", function()
    local spell = SelectedSpell()
    if spell then ns.Macros.Create(spell) end
  end)
  f.macroButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("One button for this spell")
    GameTooltip:AddLine("No modifier: the best rank for mana", 1, 1, 1)
    GameTooltip:AddLine("Shift: the best rank per second", 1, 1, 1)
    GameTooltip:AddLine("Ctrl: a small rank (heals) or rank 1 (damage)", 1, 1, 1)
    GameTooltip:AddLine("Kept up to date as you level and change gear.", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
  end)
  f.macroButton:SetScript("OnLeave", GameTooltip_Hide)

  f.macroText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.macroText:SetPoint("LEFT", f.macroButton, "RIGHT", 10, 0)
  f.macroText:SetPoint("RIGHT", f, "RIGHT", -20, 0)
  f.macroText:SetJustifyH("LEFT")

  -- Spell list.
  f.spellButtons = {}
  for i = 1, MAX_SPELLS do
    local b = CreateFrame("Button", nil, f)
    b:SetSize(LIST_W, LINE_H)
    b:SetPoint("TOPLEFT", LIST_X, TOP - LINE_H * (i - 1))
    b.selected = b:CreateTexture(nil, "BACKGROUND")
    b.selected:SetAllPoints()
    b.selected:SetColorTexture(1, 0.82, 0, 0.2)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetSize(16, 16)
    b.icon:SetPoint("LEFT", 4, 0)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.text:SetPoint("LEFT", b.icon, "RIGHT", 6, 0)
    b.text:SetPoint("RIGHT", -4, 0)
    b.text:SetJustifyH("LEFT")
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b:SetScript("OnClick", function(self)
      state.selected[state.class] = self.spell.key
      UI.Refresh()
    end)
    f.spellButtons[i] = b
  end

  local divider = f:CreateTexture(nil, "ARTWORK")
  divider:SetColorTexture(1, 1, 1, 0.12)
  divider:SetSize(1, MAX_SPELLS * LINE_H)
  divider:SetPoint("TOPLEFT", TABLE_X - 9, TOP)

  -- Rank table.
  local header = CreateFrame("Frame", nil, f)
  header:SetSize(TABLE_W, LINE_H)
  header:SetPoint("TOPLEFT", TABLE_X, TOP)
  local x = 0
  f.headers = {}
  for _, col in ipairs(COLUMNS) do
    local fs = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("LEFT", x + 4, 0)
    fs:SetWidth(col.width - 8)
    fs:SetJustifyH(col.justify or "RIGHT")
    fs:SetText(col.title)
    f.headers[col.key] = fs
    x = x + col.width
  end

  f.rows = {}
  for i = 1, MAX_RANKS do
    f.rows[i] = CreateRow(f, i)
  end

  f.summary = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.summary:SetPoint("TOPLEFT", TABLE_X, TOP - LINE_H * (MAX_RANKS + 1) - 10)
  f.summary:SetWidth(TABLE_W)
  f.summary:SetJustifyH("LEFT")
  f.summary:SetJustifyV("TOP")
  f.summary:SetSpacing(3)

  return f
end

---------------------------------------------------------------------------
-- Public
---------------------------------------------------------------------------

function UI.Refresh()
  if not frame or not frame:IsShown() then return end
  if not state.class then
    state.class = ns.Spells[ns.playerClass or ""] and ns.playerClass or ns.CLASS_ORDER[1]
  end

  -- Rebuilding a menu updates its dropdown's text to the selected entry.
  frame.classDropdown:GenerateMenu()
  frame.helperDropdown:GenerateMenu()
  -- The helper's name only: a ticked checkbox could otherwise join the text.
  for _, mode in ipairs(ns.HELPER_MODES) do
    if mode.key == ns.db.helper and frame.helperDropdown.OverrideText then
      pcall(frame.helperDropdown.OverrideText, frame.helperDropdown, mode.label)
    end
  end

  local list = ns.Spells[state.class] or {}
  local spell = SelectedSpell()
  for i, b in ipairs(frame.spellButtons) do
    local s = list[i]
    if s then
      b.spell = s
      b.icon:SetTexture(ns.GetSpellIcon(s))
      b.text:SetText(ns.GetSpellName(s))
      local color = KIND_COLOR[s.kind] or KIND_COLOR.heal
      b.text:SetTextColor(color[1], color[2], color[3])
      b.selected:SetShown(s == spell)
      b:Show()
    else
      b.spell = nil
      b:Hide()
    end
  end

  for _, row in ipairs(frame.rows) do
    row.res = nil
    row:Hide()
  end
  if not spell then
    frame.summary:SetText("")
    return
  end

  local level = state.level or UnitLevel("player")
  local typedPower = state.powers[ns.PowerLabel(spell)]
  local power = typedPower or ns.GetPlayerPower(spell)
  local analysis = ns.AnalyzeSpell(spell, level, power, ns.Availability(spell, level),
    ns.Evaluator(spell, level, typedPower ~= nil))

  if not frame.levelBox:HasFocus() then frame.levelBox:SetText(tostring(level)) end
  if not frame.powerBox:HasFocus() then frame.powerBox:SetText(tostring(ns.Round(power))) end
  frame.powerLabel:SetText(ns.PowerLabel(spell))
  frame.headers.perSecond:SetText(ns.SpeedLabel(spell))
  frame.modeText:SetText(("%s, %s"):format(
    ns.UsesSpellbook(spell, level) and "Your spellbook" or "Ranks by level",
    analysis.live and "game numbers"
      or (analysis.results[1] and analysis.results[1].talented) and "estimated with your talents" or "estimated"))

  for i, res in ipairs(analysis.results) do
    local row = frame.rows[i]
    if row then FillRow(row, res, i, analysis) end
  end
  frame.summary:SetText(Summary(spell, analysis))

  -- The macro for this spell, from your trained ranks as they are now.
  -- Missing until a full restart loads the helpers' files.
  local macros = ns.Macros
  frame.helperDropdown:SetShown(ns.HelpersLoaded())
  frame.macroButton:SetShown(macros ~= nil)
  frame.macroText:SetShown(macros ~= nil)
  if not macros then return end
  local own = spell.class == ns.playerClass
  local kept = own and macros.IsKept(spell)
  frame.macroButton:SetEnabled(own)
  frame.macroButton:SetText(kept and "Update macro" or "Make macro")
  if not own then
    frame.macroText:SetText("Macros are for your own class's spells")
    return
  end
  local summary = macros.Summary(spell, macros.Analyze(spell))
  if not summary then
    frame.macroText:SetText("No rank of this spell trained yet")
  elseif kept and not ns.HelperOn("macro") then
    frame.macroText:SetText("Your macro is not updated while macros are off")
  else
    frame.macroText:SetText((kept and "Your macro casts: " or "A macro would cast: ") .. summary)
  end
end

function UI.IsShown()
  return frame ~= nil and frame:IsShown()
end

function UI.Toggle()
  if not frame then frame = CreateMainFrame() end
  frame:SetShown(not frame:IsShown())
end

function UI.Show()
  if not frame then frame = CreateMainFrame() end
  frame:Show()
end

function UI.Open(spell)
  if not frame then frame = CreateMainFrame() end
  state.class = spell.class
  state.selected[spell.class] = spell.key
  if frame:IsShown() then
    UI.Refresh()
  else
    frame:Show()
  end
end
