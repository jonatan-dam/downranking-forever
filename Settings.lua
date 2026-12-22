-- The addon's page in the game's Settings window (Options > AddOns). Every
-- option there is also a slash command; both go through the same functions,
-- and the page reads the current value whenever it is shown.
--
-- Checkboxes and buttons are used by other Forever addons. The slider,
-- dropdown and section titles are the same game API but not seen in one yet,
-- so each option is added on its own: one the client refuses is left out, and
-- its slash command still works.
local _, ns = ...

local Page = {}
ns.SettingsPage = Page

local category
local refused = {} -- options the client did not accept, for /dr options

local function Try(what, fn, ...)
  local ok, result = pcall(fn, ...)
  if ok then return result end
  refused[#refused + 1] = what
end

-- The options in order. get and set use the saved settings; `section` starts
-- a new part of the page.
local OPTIONS = {
  { section = "Glow and macros" },
  { key = "helper", kind = "choice", name = "One-button helpers",
    tip = "Glow lights the action button holding the rank to cast. Modifier macros put several ranks on one button.",
    choices = ns.HELPER_MODES,
    get = function() return ns.db.helper end, set = function(value) ns.SetHelper(value) end },
  { key = "mouseover", name = "Mouseover healing",
    tip = "The glow follows the friend under your mouse, and the DR macros heal them first. Turn it on if you heal with mouseover macros.",
    get = function() return ns.db.mouseover end, set = function(value) ns.SetMouseover(value) end },
  { key = "forecast", name = "Count the damage to come",
    tip = "Someone under attack will lose more health while you cast. The glow adds that to what they are missing, judged by the hits they took in the last seconds.",
    get = function() return ns.db.forecast end, set = function(value) ns.SetForecast(value) end },
  { key = "glowMinimum", kind = "number", name = "Glow when this much of a heal lands",
    tip = "A rank glows once at least this share of it would heal. At 0% the smallest rank glows for any scratch, at 100% a rank waits until all of it would. With the damage to come counted, that damage is part of it.",
    min = 0, max = 100, step = 5, format = function(value) return ns.Round(value) .. "%" end,
    get = function() return ns.db.glowMinimum end, set = function(value) ns.SetGlowMinimum(value) end },
  { key = "hotRefreshPercent", kind = "number", name = "Light a heal over time again before it ends",
    tip = "While your own Rejuvenation, Renew or Wild Growth ticks, its ranks stay dark. They light again in this last part of it, so you can recast it on time with the right rank. At 20% that is the last 2.4 seconds of a 12-second Rejuvenation. A heal with a cast time lights that much sooner.",
    min = 0, max = 100, step = 5, format = function(value) return ns.Round(value) .. "%" end,
    get = function() return ns.db.hotRefreshPercent end, set = function(value) ns.SetHotRefresh(value) end },
  { key = "glowGroup", kind = "number", name = "People hurt before a group heal glows",
    tip = "How many of you and your party must be hurt before Wild Growth, Prayer of Healing or Chain Heal glows.",
    min = ns.GROUP_MIN, max = ns.GROUP_MAX, step = 1, format = function(value) return tostring(ns.Round(value)) end,
    get = function() return ns.db.glowGroup end, set = function(value) ns.SetGlowGroup(value) end },
  { key = "glowInForms", name = "Glow while shapeshifted",
    tip = "Also glow in Cat, Bear and other forms, where heals cannot be cast.",
    get = function() return ns.db.glowInForms end, set = function(value) ns.SetGlowInForms(value) end },
  { section = "Advice" },
  { key = "tooltip", name = "Rank advice in spell tooltips",
    tip = "Adds what a rank does for you, and which rank is best, to spell tooltips.",
    get = function() return ns.db.tooltip end, set = function(value) ns.db.tooltip = value end },
  { key = "missing", name = "Suggest a rank for the health missing",
    tip = "In the tooltip of a heal, names the cheapest rank that covers what your target is missing, when the game shows it.",
    get = function() return ns.db.missing end, set = function(value) ns.db.missing = value end },
  { key = "alerts", name = "Check your bars when you level up",
    tip = "Lists the ranks on your action bars that have started to lose their spell power bonus.",
    get = function() return ns.db.alerts end, set = function(value) ns.db.alerts = value end },
  { section = "Numbers" },
  { key = "gameNumbers", name = "Use the game's own numbers",
    tip = "Reads amounts, mana costs and cast times from the game, with your talents and gear. Off: estimates them from the addon's data.",
    get = function() return ns.db.gameNumbers ~= false end, set = function(value) ns.SetGameNumbers(value) end },
  { key = "rankMode", name = "Only count ranks you have trained",
    tip = "Off: counts every rank up to your level, trained or not.",
    get = function() return ns.db.rankMode == "known" end,
    set = function(value) ns.SetRankMode(value and "known" or "level") end },
}

local function AddOption(option)
  local kind = option.kind or "check"
  local types = Settings.VarType
  local varType = kind == "check" and types.Boolean or kind == "number" and types.Number or types.String
  local default = ns.DEFAULTS[option.key]
  if option.key == "rankMode" then default = default == "known" end
  -- Checked before the option is registered, so a refused one leaves nothing half made.
  if kind == "number" then
    assert(Settings.CreateSlider and Settings.CreateSliderOptions, "no sliders")
  elseif kind == "choice" then
    assert(Settings.CreateDropdown and Settings.CreateControlTextContainer, "no dropdowns")
  end
  local setting = Settings.RegisterProxySetting(category, "DOWNRANKFOREVER_" .. option.key:upper(), varType,
    option.name, default, option.get, option.set)
  if kind == "check" then
    Settings.CreateCheckbox(category, setting, option.tip)
  elseif kind == "number" then
    local sliderOptions = Settings.CreateSliderOptions(option.min, option.max, option.step)
    local label = MinimalSliderWithSteppersMixin and MinimalSliderWithSteppersMixin.Label
    if label and sliderOptions.SetLabelFormatter then
      sliderOptions:SetLabelFormatter(label.Right, option.format)
    end
    Settings.CreateSlider(category, setting, sliderOptions, option.tip)
  else
    Settings.CreateDropdown(category, setting, function()
      local container = Settings.CreateControlTextContainer()
      for _, choice in ipairs(option.choices) do container:Add(choice.key, choice.label) end
      return container:GetData()
    end, option.tip)
  end
end

function Page.Register()
  if category or type(Settings) ~= "table" or not (Settings.RegisterVerticalLayoutCategory
      and Settings.RegisterProxySetting and Settings.CreateCheckbox and Settings.RegisterAddOnCategory) then
    return
  end
  local layout
  category, layout = Settings.RegisterVerticalLayoutCategory("Downrank Forever")
  if layout and CreateSettingsButtonInitializer then
    -- The last argument stays false: with search tags the game's own options
    -- search runs tainted by the addon (noted by UsefulPlatesAndTooltips).
    Try("rank table button", function()
      layout:AddInitializer(CreateSettingsButtonInitializer("Rank table", "Open", function()
        if SettingsPanel and not InCombatLockdown() then pcall(HideUIPanel, SettingsPanel) end
        ns.UI.Show()
      end, "Every rank of your spells, with the best for mana and the best per second. Also /dr.", false))
    end)
  end
  for _, option in ipairs(OPTIONS) do
    if not option.section then
      Try(option.name, AddOption, option)
    elseif layout and CreateSettingsListSectionHeaderInitializer then
      Try("title " .. option.section, function()
        layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(option.section))
      end)
    end
  end
  Settings.RegisterAddOnCategory(category)
end

-- Opens the page. The game's Settings window is not opened in combat.
function Page.Open()
  if not category then
    ns.Print("this client has no settings page for addons. /dr help lists the commands.")
    return
  end
  if InCombatLockdown() then
    ns.Print("the settings open out of combat. /dr help lists the commands, which work now.")
    return
  end
  local id = category.GetID and category:GetID() or category.ID
  if not pcall(Settings.OpenToCategory, id) then
    ns.Print("the game did not open the settings. They are under Options, AddOns.")
  end
  if #refused > 0 then
    ns.Print("not on the settings page on this client: " .. table.concat(refused, ", ") .. ". See /dr help.")
  end
end

ns.OnEvent("PLAYER_LOGIN", Page.Register)
