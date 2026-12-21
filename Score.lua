local _, ns = ...

-- Score.lua -- data layer: the Anglin' Score and catch ranks of Midnight's fish.
--
-- The game keeps, for the whole Warband, a score (up to 100) and a catch rank (1 to 5)
-- for each scoring fish, and shows them in the Fishing Journal. No API returns either.
-- The one place they reach an addon is the description of the fish's journal entry, a
-- hidden spell, whose first two lines read
--
--   |cff69ccf0Anglin' Score:|r 81.2 points.
--   |cff69ccf0Catch Rank:|r |cff0070ddPike|r
--
-- in every client language: a colored label, then the value. The score is the number
-- on the first line. The rank is told by the COLOR of the word on the second, so no
-- text is matched and nothing here depends on the language; the word itself is kept
-- only to be shown, as the game wrote it.
--
-- Nothing is stored. Like prices, scores are read live; the only thing saved is how
-- much each fish gained this session, in the disposable session snapshot (Core.lua).

local L = ns.L

-- Item ID -> the spell that is the fish's Fishing Journal entry: the 28 fish whose
-- entry carries a Catch Rank line. An entry is named after its fish, which is how the
-- pairs are found (CONTRIBUTING.md has the steps for a patch that adds fish). A fish
-- missing from this table simply shows no rank.
local JOURNAL = {
  [238365] = 1225245, -- Sin'dorei Swarmer
  [238366] = 1225270, -- Lynxfish
  [238367] = 1225269, -- Root Crab
  [238368] = 1225280, -- Twisted Tetra
  [238369] = 1225266, -- Bloomtail Minnow
  [238370] = 1225272, -- Shimmer Spinefish
  [238371] = 1225282, -- Arcane Wyrmfish
  [238372] = 1225277, -- Restored Songfish
  [238373] = 1225273, -- Ominous Octopus
  [238374] = 1225281, -- Tender Lumifin
  [238375] = 1225276, -- Fungalskin Pike
  [238376] = 1225284, -- Lucky Loa
  [238377] = 1225274, -- Blood Hunter
  [238378] = 1225271, -- Shimmersiren
  [238379] = 1225279, -- Warping Wise
  [238380] = 1225268, -- Null Voidfish
  [238381] = 1225267, -- Hollow Grouper
  [238382] = 1225275, -- Gore Guppy
  [238383] = 1225283, -- Eversong Trout
  [238384] = 1225278, -- Sunwell Fish
  [274587] = 1295404, -- Spotted Killifish
  [274588] = 1295405, -- Toxic Tlhapi
  [274589] = 1295406, -- Ula'tek Snakehead
  [274590] = 1295407, -- Sulfurous Sludgefish
  [274591] = 1295408, -- Coiled Stargorger
  [274592] = 1295409, -- Dirty Darter
  [274593] = 1295411, -- Blightswarmer
  [274594] = 1295410, -- Polluted Puffer
}
ns.ScoringFish = JOURNAL  -- read-only; the suite checks its shape

local TOTAL_SPELL = 1303630  -- the journal entry that states the Warband's total
local SCORE_GOAL = 2500      -- the total the Briny Best achievement asks for
local GOAL_ACHIEVEMENT = 63510
local FISH_MAX = 100         -- the most one fish can score

local ITEM_OF = {}           -- spellID -> itemID
local SCORE_MAX = 0          -- every fish at its maximum
for itemID, spellID in pairs(JOURNAL) do
  ITEM_OF[spellID] = itemID
  SCORE_MAX = SCORE_MAX + FISH_MAX
end

-- The color the game gives each rank's word, lowest rank first. They are the item
-- quality colors for Common through Legendary, so rank n draws in quality n's color.
local RANK_COLORS = { "ffffff", "1eff00", "0070dd", "a335ee", "ff8000" }
local RANK_OF_COLOR = {}
for rank, hex in ipairs(RANK_COLORS) do RANK_OF_COLOR[hex] = rank end

-- ---------------------------------------------------------------------------
-- Reading the journal's text
-- ---------------------------------------------------------------------------

-- A number as the game prints it in any language: "81.2", "81,2", "2,143.6",
-- "2.143,6", "2 143,6". The last period or comma is the decimal point unless exactly
-- three digits follow it, which makes it a thousands mark; a space or an apostrophe
-- always is one. nil when the text holds no number.
local function parseNumber(text)
  text = text:gsub("\194\160", " "):gsub("\226\128\175", " ")  -- no-break spaces
  local token = text:match("%d[%d%.,' ]*")
  if not token then return nil end
  token = token:gsub("[%.,' ]+$", "")  -- punctuation that ends the sentence, not the number
  local head, sep, tail = token:match("^(.*)([%.,' ])(%d+)$")
  if head and #tail ~= 3 and (sep == "." or sep == ",") then
    return tonumber((head:gsub("%D", "")) .. "." .. tail)
  end
  return tonumber((token:gsub("%D", "")))
end

-- The text's non-empty lines.
local function linesOf(text)
  local out = {}
  for line in (text:gsub("|n", "\n") .. "\n"):gmatch("([^\n]*)\n") do
    line = line:gsub("\r", "")
    if line:find("%S") then out[#out + 1] = line end
  end
  return out
end

-- What follows a line's colored label, or nil when the line doesn't start with one.
local function afterLabel(line)
  return line:match("^%s*|c%x%x%x%x%x%x%x%x.-|[rR](.*)$")
end

-- Reads a fish entry's text: recognized, score, rank, rankName. recognized is false
-- when the text doesn't open with the two labelled lines at all (the layout changed).
-- score and rank are nil for a fish that has none yet: an empty score, and a rank line
-- that isn't exactly one word in one of the five rank colors.
function ns.ParseJournalText(text)
  local lines = linesOf(text)
  local scoreText = lines[1] and afterLabel(lines[1])
  local rankText = lines[2] and afterLabel(lines[2])
  if not (scoreText and rankText) then return false end
  local score = parseNumber(scoreText)
  local words, rank, rankName = 0, nil, nil
  for hex, word in rankText:gmatch("|c%x%x(%x%x%x%x%x%x)([^|]*)|[rR]") do
    words = words + 1
    rank, rankName = RANK_OF_COLOR[hex:lower()], word:match("^%s*(.-)%s*$")
  end
  if words ~= 1 or not rank or rankName == "" then rank, rankName = nil, nil end
  return true, score, rank, rankName
end

-- Reads the total entry's text: the number after its one labelled line, or nil.
function ns.ParseJournalTotal(text)
  for _, line in ipairs(linesOf(text)) do
    local rest = afterLabel(line)
    local n = rest and parseNumber(rest)
    if n then return n end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Display text
-- ---------------------------------------------------------------------------

-- A score with one decimal, in the text language's number style: 2143.6 -> "2,143.6".
function ns.FormatScore(n)
  local whole = math.floor(n)
  local tenth = math.floor((n - whole) * 10 + 0.5)
  if tenth == 10 then whole, tenth = whole + 1, 0 end
  return ns.FormatNumber(whole) .. L.DECIMAL_SEPARATOR .. tenth
end

-- What a fish's row shows: "Pike 81.2". A fish at the maximum shows its rank alone
-- (the number could only be 100), and one whose rank couldn't be read its score alone.
function ns.ScoreLabel(sc)
  if not sc.rankName then return ns.FormatScore(sc.score) end
  if sc.score >= FISH_MAX then return sc.rankName end
  return L.SCORE_RANK_VALUE:format(sc.rankName, ns.FormatScore(sc.score))
end

-- "2,143.6 / 2,500" for a ns.GetScoreTotal() result.
function ns.ScoreTotalText(t)
  return L.SCORE_OF:format(ns.FormatScore(t.total), ns.FormatNumber(t.goal))
end

-- ---------------------------------------------------------------------------
-- Live state
-- ---------------------------------------------------------------------------
local cache = {}        -- [itemID] = { score, rank, rankName }; absent until its text was read
local total             -- the Warband total; nil until read
local watched = {}      -- [itemID] = { casts, name, link, quality }: caught, its new score not yet seen
local loading = false   -- whether this login has asked the client for the journal texts
local warned = false    -- the unreadable-text line prints once per login
local debugOn = false   -- /ft scoredebug
local frame = CreateFrame("Frame")

-- Mock scores for the demo dataset's fish (ns.demo in Core.lua), so the window can be
-- worked on without a journal behind it.
local DEMO = {
  total = 2143.6,
  fish = {
    [238366] = { score = 81.2, rank = 3, rankName = "Pike", gain = 2.9 },
    [238378] = { score = 100,  rank = 5, rankName = "Trophy" },
    [238371] = { score = 76.4, rank = 2, rankName = "Minnow" },
    [238365] = { score = 43.5, rank = 1, rankName = "Guppy" },
    [238374] = { score = 96.0, rank = 4, rankName = "Shark", gain = 0.8 },
    [238383] = { score = 58.1, rank = 1, rankName = "Guppy" },
  },
}

-- Read live, like autoLoot. nil settings (before InitSettings) mean the default: on.
-- In a game without Anglin' Scores there is nothing to read, whatever the setting says.
local function enabled()
  if not ns.HAS_ANGLIN_SCORE then return false end
  local s = ns.GetSettings and ns.GetSettings()
  return s == nil or s.anglinScore ~= false
end

-- The rank-up sound is opt-in: off unless the setting says otherwise.
local function soundEnabled()
  local s = ns.GetSettings and ns.GetSettings()
  return s ~= nil and s.rankSound == true
end

local function isSecret(v)
  return issecretvalue ~= nil and issecretvalue(v)
end

-- A journal entry's text, or nil while the client hasn't loaded it (it comes back
-- empty until then) or won't hand it out.
local function describe(spellID)
  local text = C_Spell.GetSpellDescription(spellID)
  if text == nil or isSecret(text) or type(text) ~= "string" or text == "" then return nil end
  return text
end

-- Nothing announces a changed score, so every re-read first asks the client to load the
-- entry again. On 12.1.7 the answer comes later, as an event. From 12.2.0 spell text is
-- always loaded and the answer comes inside this call: the event handler below reads
-- the entry before the caller does, and the caller's own read then finds nothing new.
local function request(spellID)
  C_Spell.RequestLoadSpellData(spellID)
end

local function rankUpEntry(itemID, w, score, rank, rankName)
  local label = w.link or w.name or ("item:" .. tostring(itemID))
  local rankText = "|cff" .. RANK_COLORS[rank] .. rankName .. "|r"
  return {
    itemID = itemID, name = w.name, link = w.link, quality = w.quality,
    rankUp = true, rank = rank, rankName = rankName, score = score,
    line = L.ALERT_RANK_UP:format(label, rankText, ns.FormatScore(score)),
  }
end

-- Re-reads one fish; true when what is known about it changed. A rise counts as the
-- player's gain only while the fish is watched (caught since its last settled read)
-- and a value was known before: the first read of a login, or a text that arrives
-- late, is a baseline and never an event. Rank-ups are appended to `alerts`.
local function readFish(itemID, alerts)
  local text = describe(JOURNAL[itemID])
  if not text then return false end
  local recognized, score, rank, rankName = ns.ParseJournalText(text)
  local w = watched[itemID]
  if not recognized then
    -- Only a fish just caught proves there was something to read.
    if w and not warned then
      warned = true
      ns.Say(L.CHAT_SCORE_UNREADABLE)
    end
    return false
  end
  if score == 0 then score = nil end  -- nothing scored yet reads the same as no score
  local old = cache[itemID]
  if old and old.score == score and old.rank == rank and old.rankName == rankName then
    return false
  end
  cache[itemID] = { score = score, rank = rank, rankName = rankName }
  if w and old and score then
    if old.score and score > old.score then ns.NoteScoreGain(itemID, score - old.score) end
    -- A first catch starts at the lowest rank, so only a higher one is news.
    if alerts and rank and rank > (old.rank or 1) then
      alerts[#alerts + 1] = rankUpEntry(itemID, w, score, rank, rankName)
    end
  end
  return true
end

local function readTotal()
  local text = describe(TOTAL_SPELL)
  local n = text and ns.ParseJournalTotal(text)
  if n == nil or n == total then return false end
  total = n
  return true
end

-- Repaint first, announce second, the same order a catch uses. A rank-up always gets
-- its chat line; the payload is marked silent unless the player asked for the sound too.
local function finish(changed, alerts)
  if changed then ns.FireRefresh() end
  if alerts and #alerts > 0 then
    if not soundEnabled() then alerts.silent = true end
    ns.FireCatchAlert(alerts)
  end
end

-- Asks the client for every journal text, once per login, and reads whatever it
-- already has. Lazy: nothing is requested, and no event is listened to, until the
-- first cast or the first time a score is asked for. True when something was read.
-- Never in a game without Anglin' Scores: the journal's entries don't exist there, and
-- the dev command reaches this without going through enabled().
local function load()
  if loading or not ns.HAS_ANGLIN_SCORE then return false end
  loading = true
  frame:RegisterEvent("SPELL_TEXT_UPDATE")
  frame:RegisterEvent("SPELL_DATA_LOAD_RESULT")
  local changed = false
  for itemID, spellID in pairs(JOURNAL) do
    request(spellID)
    if readFish(itemID) then changed = true end
  end
  request(TOTAL_SPELL)
  if readTotal() then changed = true end
  return changed
end

-- Re-reads every watched fish and the total.
local function recheck()
  if next(watched) == nil then return end
  local changed, alerts = false, {}
  for itemID in pairs(watched) do
    request(JOURNAL[itemID])
    if readFish(itemID, alerts) then changed = true end
  end
  request(TOTAL_SPELL)
  if readTotal() then changed = true end
  finish(changed, alerts)
end

local function unwatch(itemID)
  watched[itemID] = nil
  if next(watched) == nil then
    frame:UnregisterEvent("LOOT_CLOSED")
    frame:UnregisterEvent("CRITERIA_UPDATE")
  end
end

-- Called by the loot handler for every recorded catch, at the moment the loot is
-- read (before it is taken, so the text still holds the score from before the catch).
-- A scoring fish is then watched: re-read when the loot window closes, whenever
-- achievement progress moves, and at the next two casts. No timer.
function ns.NoteScoreCatch(itemID, name, link, quality)
  if not JOURNAL[itemID] or not enabled() then return end
  load()
  watched[itemID] = { casts = 2, name = name, link = link, quality = quality }
  frame:RegisterEvent("LOOT_CLOSED")
  frame:RegisterEvent("CRITERIA_UPDATE")
end

ns.RegisterFishingStart(function()
  if not enabled() then return end
  if load() then ns.FireRefresh() end
  recheck()
  for itemID, w in pairs(watched) do
    w.casts = w.casts - 1
    if w.casts <= 0 then unwatch(itemID) end
  end
end)

frame:SetScript("OnEvent", function(_, event, spellID)
  if event == "SPELL_TEXT_UPDATE" or event == "SPELL_DATA_LOAD_RESULT" then
    if isSecret(spellID) then return end
    local itemID = ITEM_OF[spellID]
    if not itemID and spellID ~= TOTAL_SPELL then return end
    if debugOn then print(("Fish & Tips score debug: %.2f %s %s"):format(GetTime(), event, tostring(spellID))) end
    if itemID then
      local alerts = {}
      finish(readFish(itemID, alerts), alerts)
    else
      finish(readTotal())
    end
  else  -- LOOT_CLOSED, CRITERIA_UPDATE: registered only while a fish is watched
    if debugOn then print(("Fish & Tips score debug: %.2f %s"):format(GetTime(), event)) end
    recheck()
  end
end)

-- The setting changed: turning it off drops every event and everything read, so the
-- addon is back to doing nothing here; turning it on loads again at the next need.
function ns.ScoreSettingChanged()
  if not enabled() then
    frame:UnregisterEvent("SPELL_TEXT_UPDATE")
    frame:UnregisterEvent("SPELL_DATA_LOAD_RESULT")
    frame:UnregisterEvent("LOOT_CLOSED")
    frame:UnregisterEvent("CRITERIA_UPDATE")
    cache, watched, total, loading = {}, {}, nil, false
  end
  ns.FireRefresh()
end

-- ---------------------------------------------------------------------------
-- Read seams. All three answer "nothing" with the setting off, before the texts have
-- loaded, and for a fish the game reports no score for, so the window shows score
-- information only on evidence.
-- ---------------------------------------------------------------------------

-- Does this fish have a score to show?
function ns.HasFishScore(itemID)
  if not enabled() then return false end
  if ns.demoOn then return DEMO.fish[itemID] ~= nil end
  load()
  local e = cache[itemID]
  return e ~= nil and e.score ~= nil
end

-- { score, rank, rankName, gain } for one fish, or nil. rank (1 to 5) and rankName can
-- be nil when only the score could be read. gain is how much the score rose this
-- session, present only when asked for and above zero.
function ns.GetFishScore(itemID, withGain)
  if not enabled() then return nil end
  if ns.demoOn then
    local d = DEMO.fish[itemID]
    if not d then return nil end
    return { score = d.score, rank = d.rank, rankName = d.rankName, gain = withGain and d.gain or nil }
  end
  load()
  local e = cache[itemID]
  if not (e and e.score) then return nil end
  local gain = withGain and ns.GetScoreGain(itemID) or nil
  if gain and gain <= 0 then gain = nil end
  return { score = e.score, rank = e.rank, rankName = e.rankName, gain = gain }
end

-- { total, goal, max } for the Warband, or nil. goal is the achievement's 2,500 until
-- it is reached, then the maximum. A total of zero is no total: a Warband that has
-- scored nothing is not shown a score.
function ns.GetScoreTotal()
  if not enabled() then return nil end
  local n
  if ns.demoOn then
    n = DEMO.total
  else
    load()
    n = total
  end
  if not n or n <= 0 then return nil end
  return { total = n, goal = (n < SCORE_GOAL) and SCORE_GOAL or SCORE_MAX, max = SCORE_MAX }
end

-- The lines a fish's row tooltip adds, each { left, right }: its score out of the
-- maximum, its rank (that line also carries `rank`, for the color), and this session's
-- gain when there is one. nil for a fish with no score.
function ns.ScoreTooltipLines(itemID)
  local sc = ns.GetFishScore(itemID, true)
  if not sc then return nil end
  local lines = {
    { left = L.SCORE_TITLE, right = L.SCORE_OF:format(ns.FormatScore(sc.score), ns.FormatNumber(FISH_MAX)) },
  }
  if sc.rankName then
    lines[#lines + 1] = { left = L.RANK_TITLE, right = sc.rankName, rank = sc.rank }
  end
  if sc.gain then
    lines[#lines + 1] = { left = L.SCORE_SESSION_GAIN, right = L.SCORE_GAIN_VALUE:format(ns.FormatScore(sc.gain)) }
  end
  return lines
end

-- ---------------------------------------------------------------------------
-- Dev-only (/ft scoredebug): what the client hands out and what was made of it, then
-- a log of the events around the next catches. Not localized, like the other dev output.
-- ---------------------------------------------------------------------------
local function visible(text)
  return (text:gsub("|", "||"))
end

function ns.ScoreDebug()
  debugOn = not debugOn
  ns.Say("score debug " .. (debugOn and "on." or "off."))
  if not debugOn then return end
  load()
  local watching = 0
  for _ in pairs(watched) do watching = watching + 1 end
  print(("  setting %s, watching %d"):format(enabled() and "on" or "off", watching))
  local sum = 0
  local ids = {}
  for itemID in pairs(JOURNAL) do ids[#ids + 1] = itemID end
  table.sort(ids)
  for _, itemID in ipairs(ids) do
    local text = describe(JOURNAL[itemID])
    local e = cache[itemID]
    if e and e.score then sum = sum + e.score end
    local lines = text and linesOf(text) or {}
    print(('  %d (%d): "%s" / "%s" -> score %s, rank %s %s'):format(
      itemID, JOURNAL[itemID], visible(lines[1] or "(no text)"), visible(lines[2] or ""),
      tostring(e and e.score), tostring(e and e.rank), tostring(e and e.rankName)))
  end
  local totalText = describe(TOTAL_SPELL)
  local totalLines = totalText and linesOf(totalText) or {}
  local criterion = "?"
  local ok, _, _, _, quantity, required = pcall(GetAchievementCriteriaInfo, GOAL_ACHIEVEMENT, 1)
  if ok then criterion = tostring(quantity) .. "/" .. tostring(required) end
  print(('  total: "%s" -> %s, sum of fish %.1f, achievement %s'):format(
    visible(totalLines[#totalLines] or "(no text)"), tostring(total), sum, criterion))
end
