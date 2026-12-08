local _, ns = ...

-- Skill.lua -- data layer: the player's Fishing skill, and the lure on the pole.
--
-- The game reports a skill line's rank, bonus and cap through C_SkillInfo, and says
-- nothing more than "skill lines changed" when one of them moves (see DESIGN.md, "Skill
-- lines"). Which line is the Fishing skill differs between the games, and Core.lua says
-- which (ns.FISHING_SKILL_LINE). This file reads that line, notices the points gained
-- while fishing, and answers the window: one line under the location, shown according
-- to the fishingSkill setting.
--
-- A lure is a temporary enchant on the pole (DESIGN.md, "Lures"). Its time left is read
-- from the pole's slot, which Core.lua also names (ns.FISHING_POLE_SLOT), and shown
-- beside the skill. Putting a lure on or losing it moves the skill's bonus, so the same
-- event announces both. Two lines tell the player about it, according to the
-- lureReminders setting: one when a lure runs out, one when fishing starts or resumes
-- without one.
--
-- Nothing is stored. Like prices and scores, the skill and the lure are read live; the
-- only things saved are how many points the session gained and what it knows of its
-- lure, in the disposable session snapshot (Core.lua). Both are always the logged-in
-- character's.

local L = ns.L

local BONUS_COLOR = "19ff19"  -- the green the game itself draws a skill bonus in

-- ---------------------------------------------------------------------------
-- Live state
-- ---------------------------------------------------------------------------
local listening = false  -- whether SKILL_LINES_CHANGED is listened to (lazy: not before it is needed)
local lastRank           -- the rank at the last read that had one; nil until there is a baseline
local armed = false      -- a fishing cast was seen this login (or since the setting was last off)
local seen = false       -- what the last read showed, as one string; false for no line
local lureSeen = false   -- the lure tag the last look at the pole gave, or false for none
local lureLive = false   -- a lure was seen on the pole since login (or since the setting was last off)
local tickDue            -- when the pending repaint for the lure's minutes is due (GetTime); nil for none
local frame = CreateFrame("Frame")

-- A lure gone within this many seconds of its due time ran out; gone earlier, it was
-- taken off. The due time is kept in whole seconds, and the news arrives a moment late.
local LURE_SLACK = 3

-- The item class and subclass of a fishing pole that is a weapon.
local WEAPON, FISHING_POLE = 2, 20

-- A mock skill for the demo dataset, so the window can be worked on without fishing:
-- the line this game would show, with a lure on the pole.
local DEMO = ns.FISHING_SKILL_TOP
  and { name = "Fishing", rank = 7, bonus = 25, cap = 75, gain = 2, lure = 512 }
  or { name = "Midnight Fishing", rank = 285, bonus = 28, cap = 300, gain = 3, lure = 512 }

-- Read live, like autoLoot. nil settings (before InitSettings) mean the default.
local function mode()
  local s = ns.GetSettings and ns.GetSettings()
  return s and s.fishingSkill or "untilmaxed"
end

local function isSecret(v)
  return issecretvalue ~= nil and issecretvalue(v)
end

-- Who is told about a missing lure: "auto" (a player who uses lures), "always" or "off".
-- Read live as well.
local function lureMode()
  local s = ns.GetSettings and ns.GetSettings()
  return s and s.lureReminders or "auto"
end

-- One lure notice: a chat line, with the lure sound unless that is turned off. It goes
-- out through the catch-alert notifier, where the window's side plays sounds and prints
-- lines (Core.lua describes the payload).
local function notify(line)
  local s = ns.GetSettings and ns.GetSettings()
  ns.FireCatchAlert({ sound = "lure", silent = (s ~= nil and s.lureSound == false) or nil, { line = line } })
end

-- The skill line as the client reports it now: { name, rank, bonus, cap }, or nil when
-- there is none to show. That covers a character who hasn't learned the skill (no table,
-- or one with no rank) and a value the client won't hand out. bonus is present only
-- above zero.
local function read()
  local info = C_SkillInfo.GetSkillLineInfoByID(ns.FISHING_SKILL_LINE)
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

-- The lure on the pole: the seconds it has left, or nil for none. The second value is
-- whether that answer can be trusted to mean "no lure": only with a pole in its slot
-- and nothing unreadable in the way. Where the slot is the main hand, another weapon can
-- sit there with a temporary enchant of its own, so the item is first checked for being
-- a pole.
--
-- The game takes a couple of seconds to remove a lure whose time is up, and goes on
-- reporting the enchant meanwhile. A time at or below zero therefore reads as zero
-- seconds left: the lure is still on. The third value says that an enchant is there
-- with no running time at all, which this function can't call a lure by itself;
-- syncLure knows whether one was due to end.
local function readLure()
  local slot = ns.FISHING_POLE_SLOT
  local item = GetInventoryItemID("player", slot)
  if item == nil or isSecret(item) then return nil, false end
  if ns.FISHING_POLE_IS_WEAPON then
    local _, _, _, _, _, class, sub = C_Item.GetItemInfoInstant(item)
    if class ~= WEAPON or sub ~= FISHING_POLE then return nil, false end
  end
  local e = C_PaperDollInfo.GetTemporaryEnchantmentInfo(slot)
  if e == nil then return nil, true end
  if isSecret(e) or type(e) ~= "table" then return nil, false end
  local ms, timed = e.remainingTimeMs, e.hasExpirationTime
  if isSecret(ms) or isSecret(timed) then return nil, false end
  if timed ~= true then return nil, false, true end
  if type(ms) ~= "number" then return nil, false end
  return math.max(ms, 0) / 1000, true
end

-- "Lure 8m": whole minutes, rounded down, so the tag never promises more time than is
-- left. "Lure <1m" in the last minute, and "No lure" where a missing lure is to be
-- shown; each with its tone, for the window to color: nil, "soon" or "gone".
local function lureTag(left, missing)
  if left then
    if left < 60 then return L.SKILL_LURE_SOON, "soon" end
    return L.SKILL_LURE:format(math.floor(left / 60)), nil
  end
  if missing then return L.SKILL_NO_LURE, "gone" end
  return nil
end

-- Looks at the pole and settles what it means for the session. Every path comes through
-- here (the event, a cast, a paint of the window, the repaint timer), so a lure that ran
-- out is announced once however it is noticed. Returns the seconds left, whether a
-- missing lure is to be shown, and whether the tag changed since the last look.
--
-- A lure that is on is noted with the second it is due to end. One that is gone while
-- the pole is still equipped either ran its time or was taken off early, and the due
-- time tells which. Without a pole in the slot nothing is claimed either way: the lure
-- stays on the pole while it sits in the bags.
--
-- Two lines, and at most one per look:
--   * It ran out. An event, said the moment it is noticed, whether or not the session is
--     paused: a lure doesn't pause. Not before the enchant is really gone (between its
--     time running out and the game removing it, the lure counts as on with no time
--     left, so the tag holds at its last minute). Not for a lure taken off early, which
--     is the player's own doing. And only for a lure this login saw on the pole: one
--     that was already gone at the first look after a login or /reload is old news.
--   * There is none. A state, said at a cast that starts a session or resumes one after
--     a pause (`isNew`, `resumed`, from Core): the moment a missing lure can be acted on.
--
-- Who a missing lure is shown and said to is the lureReminders setting. "always":
-- everyone. "auto": a player who uses lures, which means this session had one, or the
-- last one did. An inherited habit buys the tag and one reminder as the session starts;
-- the reminder after a pause needs a lure in this session, so someone who tried a lure
-- once hears of it once more and then no longer. "off": nobody, and nothing is said.
local function syncLure(atCast, isNew, resumed)
  local left, known, untimed = readLure()
  local dueAt, wasGone = ns.GetLure()
  -- An enchant with no running time, at the moment the session's lure was due to end,
  -- is that lure waiting to be removed.
  if untimed and dueAt and time() >= dueAt - LURE_SLACK then left = 0 end
  local ranOut = false
  if left then
    ns.NoteLure(time() + math.floor(left + 0.5))
    lureLive = true
  elseif known and dueAt then
    ranOut = lureLive and time() >= dueAt - LURE_SLACK
    ns.NoteLureGone()
    wasGone = true
  end
  local m = lureMode()
  local hadLure = wasGone == true                 -- this session had a lure, and it is gone
  local habit = ns.LastSessionHadLure()           -- the last session had one
  local missing = known and not left and m ~= "off" and (m == "always" or hadLure or habit)
  if m ~= "off" then
    if ranOut then
      notify(L.CHAT_LURE_OUT)
    elseif atCast and missing then
      local due
      if m == "always" then
        due = isNew or resumed
      else
        due = (isNew and habit) or (resumed and hadLure)
      end
      if due then notify(L.CHAT_NO_LURE) end
    end
  end
  local tag = lureTag(left, missing) or false
  local changed = tag ~= lureSeen
  lureSeen = tag
  return left, missing, changed
end

-- The minutes count down while the window is open. A paint that shows a lure asks for
-- one more paint at the moment the tag changes: just past the next whole minute, or
-- just past the lure's end. One timer at a time: a paint inside the same minute finds
-- its timer already waiting, and a lure put on anew replaces it (C_Timer.After has no
-- cancel handle, so the stale one sees another due time and does nothing). Nothing arms
-- it but a paint, so with the window closed it stops by itself. A lure with no time left
-- asks for nothing: the game's own event says when it is gone.
local function armTick(left)
  local now = GetTime()
  local due = now + (left >= 60 and left % 60 or left) + 0.1
  if tickDue and tickDue > now and math.abs(due - tickDue) < 1 then return end
  tickDue = due
  C_Timer.After(due - now, function()
    if tickDue ~= due then return end
    tickDue = nil
    if mode() == "off" then return end
    syncLure(false)  -- so a lure that ended is noticed here even with the window closed
    ns.FireRefresh()
  end)
end

-- Lazy, like the score reader: nothing is asked of the client, and no event is listened
-- to, until the first cast or the first time the window asks for the line.
local function start()
  if listening then return end
  listening = true
  frame:RegisterEvent("SKILL_LINES_CHANGED")
end

-- The event carries nothing and fires for every skill line, so it only says "look
-- again": one read of the skill and one look at the pole (a lure going on or off moves
-- the bonus, so this is also the lure's event), and a repaint only when what the line
-- shows changed.
frame:SetScript("OnEvent", function()
  local _, changed = sync()
  local _, _, lureChanged = syncLure(false)
  if changed or lureChanged then ns.FireRefresh() end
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

-- Called by Core for every fishing cast, AFTER the cast is recorded, with what the cast
-- was: the first of a session, or the first after a pause. By then the session the cast
-- belongs to is the live one, so a lure is remembered in it, and a cast that starts or
-- resumes fishing is when a missing lure is worth a reminder. No repaint: recording the
-- cast fired one.
function ns.NoteLureCast(isNew, resumed)
  if mode() == "off" then return end
  syncLure(true, isNew, resumed)
end

-- The setting changed. Disabled drops the event and everything known, so the addon is
-- back to doing nothing here; any other choice starts again at the next need, with a
-- new baseline.
function ns.SkillSettingChanged()
  if mode() == "off" then
    frame:UnregisterEvent("SKILL_LINES_CHANGED")
    listening, lastRank, armed, seen = false, nil, false, false
    lureSeen, lureLive, tickDue = false, false, nil
  end
  ns.FireRefresh()
end

-- ---------------------------------------------------------------------------
-- Read seams
-- ---------------------------------------------------------------------------

-- The skill line the window shows, or nil: { name, rank, bonus, cap, gain, lure,
-- noLure }. bonus is present only above zero. gain is how many points the skill rose
-- this session, present only when asked for (the Session view) and above zero. lure is
-- the seconds the lure on the pole has left; noLure is true instead where a missing
-- lure is to be shown (syncLure says to whom). Without either the line says nothing
-- about a lure.
--
-- nil with the setting on Disabled (and then the client isn't even asked), and when
-- there is no line to read. Under "Until maxed" it is also nil once the skill has
-- nowhere left to go: the rank has reached the line's cap, and the end of the range
-- where a cap is only a training tier (ns.FISHING_SKILL_TOP). Three things keep the
-- line all the same: the skill rose this session; there is a lure tag to show; or a
-- lure was on this session, so that the line doesn't vanish with it. The answer is the
-- same in both views; only gain depends on who asks.
function ns.GetSkillLine(withGain)
  local m = mode()
  if m == "off" then return nil end
  if ns.demoOn then
    return {
      name = DEMO.name, rank = DEMO.rank, bonus = DEMO.bonus, cap = DEMO.cap,
      gain = withGain and DEMO.gain or nil, lure = DEMO.lure,
    }
  end
  start()
  local sk = sync()
  if not sk then return nil end
  local left, missing = syncLure(false)
  local gain = ns.GetSkillGain()
  if gain and gain <= 0 then gain = nil end
  if m ~= "always" and not gain and sk.rank >= math.max(ns.FISHING_SKILL_TOP or 0, sk.cap) then
    local dueAt, wasGone = ns.GetLure()
    if not (left or missing or dueAt or wasGone) then return nil end
  end
  sk.gain = withGain and gain or nil
  sk.lure, sk.noLure = left, missing or nil
  if left and left > 0 then armTick(left) end
  return sk
end

-- "Midnight Fishing 285 (+8) / 300": the game's own name for the line, in the form its
-- own windows use, with the bonus in the game's green. "Fishing 7 / 75" without one.
function ns.SkillLineText(sk)
  if not sk.bonus then return L.SKILL_LINE:format(sk.name, sk.rank, sk.cap) end
  local bonus = "|cff" .. BONUS_COLOR .. L.SKILL_BONUS:format(sk.bonus) .. "|r"
  return L.SKILL_LINE_BONUS:format(sk.name, sk.rank, bonus, sk.cap)
end

-- The lure tag that follows that text, and its tone (see lureTag). nil when the line has
-- nothing to say about a lure.
function ns.SkillLureText(sk)
  return lureTag(sk.lure, sk.noLure)
end
