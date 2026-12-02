local _, ns = ...

-- Skill.lua -- data layer: the player's Fishing skill.
--
-- The game reports a skill line's rank, bonus and cap through C_SkillInfo, and says
-- nothing more than "skill lines changed" when one of them moves (see DESIGN.md, "Skill
-- lines"). Which line is the Fishing skill differs between the games, and Core.lua says
-- which (ns.FISHING_SKILL_LINE). This file reads that line, notices the points gained
-- while fishing, and answers the window: one line under the location, shown according
-- to the fishingSkill setting.
--
-- Nothing is stored. Like prices and scores, the skill is read live; the only thing
-- saved is how many points the session gained, in the disposable session snapshot
-- (Core.lua). The skill is always the logged-in character's.

local L = ns.L

local BONUS_COLOR = "19ff19"  -- the green the game itself draws a skill bonus in

-- ---------------------------------------------------------------------------
-- Live state
-- ---------------------------------------------------------------------------
local listening = false  -- whether SKILL_LINES_CHANGED is listened to (lazy: not before it is needed)
local lastRank           -- the rank at the last read that had one; nil until there is a baseline
local armed = false      -- a fishing cast was seen this login (or since the setting was last off)
local seen = false       -- what the last read showed, as one string; false for no line
local frame = CreateFrame("Frame")

-- A mock skill for the demo dataset, so the window can be worked on without fishing:
-- the line this game would show.
local DEMO = ns.FISHING_SKILL_TOP
  and { name = "Fishing", rank = 7, bonus = 25, cap = 75, gain = 2 }
  or { name = "Midnight Fishing", rank = 285, bonus = 8, cap = 300, gain = 3 }

-- Read live, like autoLoot. nil settings (before InitSettings) mean the default.
local function mode()
  local s = ns.GetSettings and ns.GetSettings()
  return s and s.fishingSkill or "untilmaxed"
end

local function isSecret(v)
  return issecretvalue ~= nil and issecretvalue(v)
end

-- The skill line as the client reports it now: { name, rank, bonus, cap }, or nil when
-- there is none to show. That covers a client without the call, a character who hasn't
-- learned the skill (no table, or one with no rank), and a value the client won't hand
-- out. bonus is present only above zero.
local function read()
  local get = C_SkillInfo and C_SkillInfo.GetSkillLineInfoByID
  if not get then return nil end
  local info = get(ns.FISHING_SKILL_LINE)
  if info == nil or isSecret(info) or type(info) ~= "table" then return nil end
  local name, rank, cap, bonus = info.name, info.rank, info.maxRank, info.modifier
  if isSecret(name) or isSecret(rank) or isSecret(cap) or isSecret(bonus) then return nil end
  if type(name) ~= "string" or name == "" then return nil end
  if type(rank) ~= "number" or type(cap) ~= "number" or rank < 1 or cap < 1 then return nil end
  bonus = type(bonus) == "number" and math.floor(bonus) or 0
  return {
    name = name, rank = math.floor(rank), cap = math.floor(cap),
    bonus = bonus > 0 and bonus or nil,
  }
end

-- Reads the skill and settles what the read means. Every path comes through here (the
-- event, a cast, a paint of the window), so a point is counted once however it is
-- noticed. Returns the line, and whether anything it shows changed since the last read.
--
-- A rise counts as the player's gain only against a rank that was already known, and
-- only once a cast was seen: points come from catches, so the first read of a login, or
-- a rank that settles late at login, is a baseline and never a gain. A rank that fell
-- can't be trusted either way, so it clears the baseline and the next read sets it anew.
-- A read with no line leaves the baseline alone.
local function sync()
  local sk = read()
  local sig = sk and table.concat({ sk.name, sk.rank, sk.bonus or 0, sk.cap }, "\0") or false
  local changed = sig ~= seen
  seen = sig
  if sk then
    if lastRank and sk.rank < lastRank then
      lastRank = nil
    else
      if lastRank and armed and sk.rank > lastRank then ns.NoteSkillGain(sk.rank - lastRank) end
      lastRank = sk.rank
    end
  end
  return sk, changed
end

-- Lazy, like the score reader: nothing is asked of the client, and no event is listened
-- to, until the first cast or the first time the window asks for the line.
local function start()
  if listening then return end
  listening = true
  frame:RegisterEvent("SKILL_LINES_CHANGED")
end

-- The event carries nothing and fires for every skill line, so it only says "look
-- again": one read, and a repaint only when the line itself changed.
frame:SetScript("OnEvent", function()
  local _, changed = sync()
  if changed then ns.FireRefresh() end
end)

-- Called by Core for every fishing cast, BEFORE the cast is recorded. The session
-- boundary is judged when the cast is recorded, and a point the event never announced
-- has to be noticed first, so it stays with the session whose catch earned it. No
-- repaint: recording the cast fires one.
function ns.NoteSkillCast()
  if mode() == "off" then return end
  start()
  sync()
  armed = true
end

-- The setting changed. Disabled drops the event and everything known, so the addon is
-- back to doing nothing here; any other choice starts again at the next need, with a
-- new baseline.
function ns.SkillSettingChanged()
  if mode() == "off" then
    frame:UnregisterEvent("SKILL_LINES_CHANGED")
    listening, lastRank, armed, seen = false, nil, false, false
  end
  ns.FireRefresh()
end

-- ---------------------------------------------------------------------------
-- Read seams
-- ---------------------------------------------------------------------------

-- The skill line the window shows, or nil: { name, rank, bonus, cap, gain }. bonus is
-- present only above zero. gain is how many points the skill rose this session, present
-- only when asked for (the Session view) and above zero.
--
-- nil with the setting on Disabled (and then the client isn't even asked), and when
-- there is no line to read. Under "Until maxed" it is also nil once the skill has
-- nowhere left to go: the rank has reached the line's cap, and the end of the range
-- where a cap is only a training tier (ns.FISHING_SKILL_TOP). A session in which the
-- skill rose keeps the line to its end, so reaching the top doesn't make it vanish.
-- The answer is the same in both views; only gain depends on who asks.
function ns.GetSkillLine(withGain)
  local m = mode()
  if m == "off" then return nil end
  if ns.demoOn then
    return {
      name = DEMO.name, rank = DEMO.rank, bonus = DEMO.bonus, cap = DEMO.cap,
      gain = withGain and DEMO.gain or nil,
    }
  end
  start()
  local sk = sync()
  if not sk then return nil end
  local gain = ns.GetSkillGain()
  if gain and gain <= 0 then gain = nil end
  if m ~= "always" and not gain and sk.rank >= math.max(ns.FISHING_SKILL_TOP or 0, sk.cap) then
    return nil
  end
  sk.gain = withGain and gain or nil
  return sk
end

-- "Midnight Fishing 285 (+8) / 300": the game's own name for the line, in the form its
-- own windows use, with the bonus in the game's green. "Fishing 7 / 75" without one.
function ns.SkillLineText(sk)
  if not sk.bonus then return L.SKILL_LINE:format(sk.name, sk.rank, sk.cap) end
  local bonus = "|cff" .. BONUS_COLOR .. L.SKILL_BONUS:format(sk.bonus) .. "|r"
  return L.SKILL_LINE_BONUS:format(sk.name, sk.rank, bonus, sk.cap)
end
