-- Gates: glows the game shows or hides by itself from health it keeps secret.
--
-- Forever hides health from addons, so the addon cannot compare it with what a
-- rank heals. A status bar accepts the hidden number, though, and where its
-- fill ends depends on it. Hang the glow from the end of that fill, inside a
-- frame that clips it, and it lands on the button only when the comparison
-- holds. The addon never learns the answer. Forever's UsefulPlatesAndTooltips
-- lights its lethal glow the same way.
--
-- Three kinds:
--   band   one person is missing more than `low` and at most `high`
--   group  at least `count` of up to five people are missing `from` or more,
--          and fewer than `count` are missing `upTo` or more
--   forecast  one person is hurt, and what they are missing plus the damage
--          to come is more than `low` and at most `high`
--
-- Glow.lua decides the numbers. This file only builds the frames and passes
-- the hidden values on. Frames are made out of combat only.
local _, ns = ...

local Gates = {}
ns.Gates = Gates

local BORDER = "Interface\\Buttons\\UI-ActionButton-Border"   -- a ring around the button
local SHINE = "Interface\\Buttons\\ButtonHilight-Square"      -- the white hover shine over the icon
local BAR_TEXTURE = "Interface\\Buttons\\WHITE8X8"
local REACH = 4    -- how far a full bar moves things, in button sizes
Gates.MAX_PEOPLE = 5

---------------------------------------------------------------------------
-- Looks
---------------------------------------------------------------------------

function Gates.ButtonSize(button)
  local size = button:GetWidth()
  if not size or size <= 0 then size = 36 end
  return size
end

-- A strong white pulse: a doubled white ring around the button and a white
-- shine over the icon, all added light. The pulse runs on an inner frame, so
-- it multiplies with the overlay's own alpha instead of fighting it.
function Gates.Decorate(overlay, size)
  local pulseFrame = CreateFrame("Frame", nil, overlay)
  pulseFrame:SetAllPoints(overlay)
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
end

---------------------------------------------------------------------------
-- Building
---------------------------------------------------------------------------

-- A frame that clips its children, above the button.
local function Clip(parent, button)
  local clip = CreateFrame("Frame", nil, parent)
  clip:SetFrameLevel((button:GetFrameLevel() or 0) + 5)
  clip:SetClipsChildren(true)
  return clip
end

-- An invisible bar `width` long.
local function Bar(parent, width)
  local bar = CreateFrame("StatusBar", nil, parent)
  bar:SetSize(width, 1)
  bar:SetStatusBarTexture(BAR_TEXTURE)
  bar:SetStatusBarColor(0, 0, 0, 0)
  bar:SetMinMaxValues(0, 1)
  bar:SetValue(0)
  return bar
end

-- Where a bar's fill ends.
local function FillEnd(bar)
  return bar:GetStatusBarTexture(), "RIGHT"
end

-- The band gate:
--   root    a frame twice the button's size on the button, clipping the glow;
--           a closed gate moves the glow REACH sizes away
--   above   full when more is missing than the band's low edge
--   within  empty when no more is missing than the band's high edge
--   overlay the glow, centred on where within's fill ends
-- above starts REACH sizes left of the button's centre, within starts where
-- above's fill ends, so the glow is on the button only with above full and
-- within empty. A wrong `above` moves it left, a wrong `within` right. Both
-- cannot be wrong at once (that would need more missing than the high edge
-- and no more than the low one), so they never cancel out.
local function MakeBand(button)
  local size = Gates.ButtonSize(button)
  local reach = size * REACH
  local root = Clip(button, button)
  root:Hide() -- at once, so a gate the game refuses halfway shows nothing
  root:SetSize(size * 2, size * 2) -- the ring reaches 0.9 sizes from the centre
  root:SetPoint("CENTER", button, "CENTER")
  local above, within = Bar(root, reach), Bar(root, reach)
  above:SetPoint("LEFT", root, "CENTER", -reach, 0)
  within:SetPoint("LEFT", FillEnd(above))
  local overlay = CreateFrame("Frame", nil, root)
  overlay:SetSize(size, size)
  overlay:SetPoint("CENTER", FillEnd(within))
  Gates.Decorate(overlay, size)
  return { root = root, above = above, within = within, overlay = overlay }
end

-- Five bars, each starting where the one before ends. Each is full or empty,
-- so the last one ends as many `reach` from the start as there are full ones.
local function Chain(root, button, reach)
  local bars = {}
  for i = 1, Gates.MAX_PEOPLE do
    local bar = Bar(root, reach)
    if i == 1 then
      bar:SetPoint("LEFT", button, "CENTER")
    else
      bar:SetPoint("LEFT", FillEnd(bars[i - 1]))
    end
    bars[i] = bar
  end
  return bars
end

-- The group gate. The glow stays on the button, inside two windows that clip
-- it, one in the other. Each window hangs from the end of a chain of five
-- bars, one per person, so it slides with how many of them are hurt enough:
--   enough  covers the button when `count` people or more are missing `from`
--   fewer   covers it while fewer than `count` are missing `upTo`
local function MakeGroup(button)
  local size = Gates.ButtonSize(button)
  local reach = size * REACH
  local root = CreateFrame("Frame", nil, button)
  root:Hide()
  root:SetSize(size, size)
  root:SetPoint("CENTER", button, "CENTER")
  local enough = Clip(root, button)
  local fewer = Clip(enough, button)
  local overlay = CreateFrame("Frame", nil, fewer)
  overlay:SetSize(size, size)
  overlay:SetPoint("CENTER", button, "CENTER")
  Gates.Decorate(overlay, size)
  return {
    root = root, enough = enough, fewer = fewer, overlay = overlay, size = size, reach = reach,
    hurt = Chain(root, button, reach), worse = Chain(root, button, reach),
  }
end

-- The forecast gate. Here lengths add up what the addon may not: a bar as long
-- as the missing health, then one bar per recent hit, as long as that hit's
-- part of the damage to come, end to end. The glow stays on the button, in a
-- window hung from the end of the last bar, which covers the button while the
-- sum is in the rank's band. Around an edge of the band it covers part of the
-- glow, and the neighbouring rank's window the rest.
--   hurt   a clip on the button only when any health is missing
--   band   the window
local FORECAST_LENGTH = 6000 -- of a bar standing for the highest band's low edge
local function MakeForecast(button)
  local size = Gates.ButtonSize(button)
  local reach = size * REACH
  local root = CreateFrame("Frame", nil, button)
  root:Hide()
  root:SetSize(size, size)
  root:SetPoint("CENTER", button, "CENTER")
  local any = Bar(root, reach)
  any:SetPoint("LEFT", button, "CENTER", -reach, 0)
  local hurt = Clip(root, button)
  hurt:SetSize(size * 2, size * 2)
  hurt:SetPoint("CENTER", FillEnd(any))
  local band = Clip(hurt, button)
  local bars = {}
  for i = 1, ns.Forecast.MAX_HITS + 1 do
    bars[i] = Bar(root, reach)
    if i == 1 then
      bars[i]:SetPoint("LEFT", button, "CENTER")
    else
      bars[i]:SetPoint("LEFT", FillEnd(bars[i - 1]))
    end
  end
  local overlay = CreateFrame("Frame", nil, band)
  overlay:SetSize(size, size)
  overlay:SetPoint("CENTER", button, "CENTER")
  Gates.Decorate(overlay, size)
  return { root = root, any = any, hurt = hurt, band = band, bars = bars, overlay = overlay, size = size }
end

local KINDS = { band = MakeBand, group = MakeGroup, forecast = MakeForecast }
local made = { band = {}, group = {}, forecast = {} } -- [kind][button] = gate, or false when the game refused one

function Gates.Available()
  return type(UnitHealthMissing) == "function"
end

-- The button's gate of a kind, made if needed and possible: gate, or nil and
-- the game's error when it refused just now.
function Gates.Get(button, kind)
  local gate = made[kind][button]
  if gate ~= nil or InCombatLockdown() or not Gates.Available() then return gate or nil end
  local ok, result = pcall(KINDS[kind], button)
  made[kind][button] = ok and result or false
  if ok then return result end
  return nil, "making a gate: " .. tostring(result)
end

---------------------------------------------------------------------------
-- Opening and closing
---------------------------------------------------------------------------

local function Show(button, kind)
  for other, gates in pairs(made) do
    if other ~= kind and gates[button] then Gates.CloseOne(gates[button]) end
  end
  local gate = made[kind][button]
  if not gate.root:IsShown() then
    gate.root:Show()
    if gate.overlay.pulse then gate.overlay.pulse:Play() end
  end
end

function Gates.CloseOne(gate)
  if gate.root:IsShown() then
    if gate.overlay.pulse then gate.overlay.pulse:Stop() end
    gate.root:Hide()
  end
end

function Gates.Close(button)
  for _, gates in pairs(made) do
    if gates[button] then Gates.CloseOne(gates[button]) end
  end
end

-- Sets up a gate under pcall and shows it. Returns true, or false and why.
local function Open(button, kind, setup)
  local gate, why = Gates.Get(button, kind)
  if not gate then return false, why or "no gate on this button yet" end
  local ok, err = pcall(setup, gate)
  if not ok then
    Gates.Close(button)
    return false, "gate: " .. tostring(err)
  end
  Show(button, kind)
  return true
end

-- Full when `value` is at least `edge`, else empty. Health is whole numbers,
-- so the bar runs over one point. `value` may be hidden: it only goes in.
local function Step(bar, edge, value)
  bar:SetMinMaxValues(edge - 1, edge)
  bar:SetValue(value)
end

local function Empty(bar)
  bar:SetMinMaxValues(0, 1)
  bar:SetValue(0)
end

-- Opens the button's gate for a band of missing health, `low` excluded and
-- `high` included (nil: no high edge), on the hidden amount missing.
function Gates.Band(button, low, high, missing)
  return Open(button, "band", function(gate)
    Step(gate.above, math.floor(low) + 1, missing)
    if high then Step(gate.within, math.floor(high) + 1, missing) else Empty(gate.within) end
  end)
end

-- Places the windows for `count` people. With k bars full a chain ends k
-- reaches right of the button's centre. Each window's edges lie half a reach
-- from the glow at every whole k, so it covers all of it or nothing.
local function PlaceWindows(gate, count)
  if gate.count == count then return end
  gate.count = nil -- until every window is placed: the game may refuse one
  local size, reach = gate.size, gate.reach
  local edge = (count - 0.5) * reach
  local far = Gates.MAX_PEOPLE * reach + size
  gate.enough:ClearAllPoints()
  gate.enough:SetSize(far - edge, size * 2)
  local fill, side = FillEnd(gate.hurt[Gates.MAX_PEOPLE])
  gate.enough:SetPoint("LEFT", fill, side, -far, 0)
  gate.fewer:ClearAllPoints()
  gate.fewer:SetSize(edge + size, size * 2)
  fill, side = FillEnd(gate.worse[Gates.MAX_PEOPLE])
  gate.fewer:SetPoint("LEFT", fill, side, -edge, 0)
  gate.count = count
end

-- Opens the button's gate for a group heal: lit while at least `count` of the
-- people are missing `from` or more, and fewer than `count` are missing
-- `upTo` or more (nil: no such limit). `missing` lists the hidden amounts.
function Gates.Group(button, count, from, upTo, missing)
  return Open(button, "group", function(gate)
    PlaceWindows(gate, count)
    for i = 1, Gates.MAX_PEOPLE do
      local there = i <= missing.n
      if there then Step(gate.hurt[i], from, missing[i]) else Empty(gate.hurt[i]) end
      if there and upTo then Step(gate.worse[i], upTo, missing[i]) else Empty(gate.worse[i]) end
    end
  end)
end

-- Sizes the bars and the window. `top` is the low edge of the spell's highest
-- band, the same for all its ranks, so their windows meet. No bar needs to
-- tell more than a little above it.
local function PlaceBand(gate, low, high, top)
  if gate.low == low and gate.high == high and gate.top == top then return end
  gate.low = nil -- until the window is placed: the game may refuse it
  local size = gate.size
  local scale = FORECAST_LENGTH / math.max(top, 1) -- length per point of health
  gate.cap = math.max(top, 1) + 2 * size / scale
  for _, bar in ipairs(gate.bars) do bar:SetSize(gate.cap * scale, 1) end
  -- From 0 on the window covers the whole button: `hurt` sees to full health.
  local right = low > 0 and low * scale or -size
  local left = high and high * scale or #gate.bars * gate.cap * scale + size
  gate.band:ClearAllPoints()
  gate.band:SetSize(left - right, size * 2)
  local fill, side = FillEnd(gate.bars[#gate.bars])
  gate.band:SetPoint("LEFT", fill, side, -left, 0)
  gate.low, gate.high, gate.top = low, high, top
end

-- Opens the button's gate for a band of missing health plus damage to come.
-- `hits` lists the recent hits (Forecast.Recent), each with its weight per
-- second; `ahead` is how many seconds to look ahead. Both the amount missing
-- and the hits may be hidden.
function Gates.Forecast(button, low, high, top, missing, hits, ahead)
  return Open(button, "forecast", function(gate)
    PlaceBand(gate, low, high, top)
    Step(gate.any, 1, missing)
    gate.bars[1]:SetMinMaxValues(0, gate.cap)
    gate.bars[1]:SetValue(missing)
    for i = 2, #gate.bars do
      local hit = hits[i - 1]
      local part = hit and hit.weight * ahead or 0
      if part > 0 then
        gate.bars[i]:SetMinMaxValues(0, gate.cap / part)
        gate.bars[i]:SetValue(hit.amount)
      else
        Empty(gate.bars[i])
      end
    end
  end)
end

-- For the tests: the button's open gate and its kind (in game what its bars
-- hold is hidden, so only tests can read it).
function Gates.Shown(button)
  for kind, gates in pairs(made) do
    if gates[button] and gates[button].root:IsShown() then return gates[button], kind end
  end
end
