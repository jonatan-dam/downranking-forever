-- Forecast: how much damage someone will take while your heal is on its way,
-- from the hits they took in the last seconds.
--
-- The formula. Each hit counts less the older it is, with TAU seconds as the
-- memory, so the rate follows a change quickly without jumping at each hit:
--
--   damage per second = sum of  hit x e^(-age / TAU) / TAU   over recent hits
--                       divided by  1 - e^(-watched / TAU)
--
-- The divisor makes up for a fight that only just began: `watched` is how
-- long hits have been counted. The damage to come is that rate times the
-- seconds until the heal lands.
--
-- In combat Forever hides every hit's amount, though not that there was one,
-- so the addon cannot work out the sum. But the weight of each hit is plain:
-- it only depends on time. So this file gives the weights, and where amounts
-- are hidden the game adds them up, as lengths of status bars end to end (see
-- Gates.Forecast). Heals do not count: only damage is projected.
local _, ns = ...

local Forecast = {}
ns.Forecast = Forecast

Forecast.TAU = 4          -- seconds of memory
Forecast.MAX_HITS = 8     -- the newest hits counted, one bar each
Forecast.MIN_WATCHED = 3  -- a first hit counts as if watched this long
Forecast.MIN_CUT = 1      -- or this long, once there were more hits than are kept
Forecast.KEEP = 10        -- seconds after which a hit no longer counts
Forecast.HOT_AHEAD = 6    -- how far a heal over time looks ahead, at most

local TRACKED = { player = true, target = true, party1 = true, party2 = true, party3 = true, party4 = true }
local GROUP = { "party1", "party2", "party3", "party4" }

-- [unit] = { since = when counting began, cut = true once older hits were
-- dropped, { time = , amount = }, ... }, oldest
-- first. An amount may be hidden: it is only stored and passed on.
local hits = {}

local function Now() return GetTime and GetTime() or 0 end

function Forecast.AddHit(unit, amount)
  local now = Now()
  local list = hits[unit]
  if not list or #list == 0 or now - list[#list].time > Forecast.KEEP then
    list = { since = now }
    hits[unit] = list
  end
  list[#list + 1] = { time = now, amount = amount }
  if #list > Forecast.MAX_HITS then
    -- Counting now begins at the dropped hit: the kept ones came after it.
    list.since = table.remove(list, 1).time
    list.cut = true
  end
end

function Forecast.Forget(unit)
  hits[unit] = nil
end

-- The share of each hit that counts toward the damage per second, for hits of
-- these ages, counted for `watched` seconds. A fight's first hits count as if
-- watched for longer, since one hit says little about the rate. Not so once
-- hits were dropped (`cut`): many in a short time is then what is happening.
function Forecast.Weight(age, watched, cut)
  local tau = Forecast.TAU
  local least = cut and Forecast.MIN_CUT or Forecast.MIN_WATCHED
  return math.exp(-age / tau) / tau / (1 - math.exp(-math.max(watched, least) / tau))
end

-- The unit whose hits are known for this person: themselves or the party
-- member they are, whichever goes back further. Those of your target begin
-- when you target them, those of the party when it last changed, and the game
-- reports none for "mouseover".
local function Source(unit)
  local best = hits[unit] and unit
  if unit == "player" then return best end
  for _, member in ipairs(GROUP) do
    if hits[member] and (not best or hits[member].since < hits[best].since) and ns.Answer(UnitIsUnit, unit, member) then
      best = member
    end
  end
  return best
end

-- The recent hits on a unit: a list of { amount, weight }, newest last, with
-- `hidden` true when the game hides any amount. Nil when there are none, and
-- while the game says the person is out of combat: no more damage is coming
-- after a fight, nor after a fall. Hits are still kept then, since the game
-- may say so for a moment when a fight's first hit comes.
function Forecast.Recent(unit)
  local source = unit and Source(unit)
  local list = source and hits[source]
  if not list then return nil end
  if ns.Answer(UnitAffectingCombat, source) == false then return nil end
  local now = Now()
  local recent = { hidden = false }
  for _, hit in ipairs(list) do
    local age = now - hit.time
    if age <= Forecast.KEEP then
      recent[#recent + 1] = { amount = hit.amount, weight = Forecast.Weight(age, now - list.since, list.cut) }
      if not ns.Readable(hit.amount) then recent.hidden = true end
    end
  end
  if #recent > 0 then return recent end
  hits[source] = nil
end

-- The damage per second behind readable hits.
function Forecast.Rate(recent)
  local rate = 0
  for _, hit in ipairs(recent) do rate = rate + hit.amount * hit.weight end
  return rate
end

-- How many seconds ahead to look for these ranks of one spell: the longest
-- cast among them, at least a global cooldown. A heal over time heals as it
-- goes, so it looks over its duration, but no further than a rate of the last
-- seconds can tell. One answer for all of a spell's ranks, so that for any
-- health exactly one of them is the pick.
function Forecast.Ahead(list)
  local ahead = ns.GCD
  for _, res in ipairs(list) do
    if res.instantLow == nil then
      ahead = math.max(ahead, math.min(res.duration or res.rank.duration or 0, Forecast.HOT_AHEAD))
    end
    ahead = math.max(ahead, res.cast or 0)
  end
  return ahead
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

-- UNIT_COMBAT tells of each hit: what it was ("WOUND" for damage) stays
-- readable in combat, the amount does not.
ns.OnEvent("UNIT_COMBAT", function(_, unit, action, _, amount)
  if not ns.Readable(unit) or not TRACKED[unit] then return end
  if not ns.Readable(action) or action ~= "WOUND" then return end
  if type(amount) ~= "number" then return end
  Forecast.AddHit(unit, amount)
end)
ns.OnEvent("PLAYER_TARGET_CHANGED", function() Forecast.Forget("target") end)
-- The game may say you are out of combat when your fight's first hit comes:
-- that hit counts again once the fight has begun.
ns.OnEvent("PLAYER_REGEN_DISABLED", function()
  if hits.player and ns.Glow then ns.Glow.Request() end
end)
ns.OnEvent("GROUP_ROSTER_UPDATE", function()
  for _, unit in ipairs(GROUP) do Forecast.Forget(unit) end
end)
