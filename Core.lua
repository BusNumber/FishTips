local addonName, ns = ...

-- Core.lua -- data layer: SavedVariables DB, character identity, current-location
-- resolution, catch tracking + fishing-only auto-loot, and the read-only `ns.Get*` seams
-- the UI renders from. A demo provider (ns.demo) backs the same seams so the UI can be
-- worked on without fishing. The UI never reads FishTipsDB directly.

local DB_VERSION = 1

-- Which game this is. Retail and WoW: Forever run these same files, and this flag is the
-- only place the difference is decided. It never leaves this file: the other files read
-- the capability seams just below (what this game has), never the game itself. Forever's
-- project constant is defined on that client only, so the numeric fallback keeps the test
-- working where the constant is absent (Retail) or is ever renamed, and a client with no
-- WOW_PROJECT_ID at all compares false.
local IS_FOREVER = WOW_PROJECT_ID == (WOW_PROJECT_CAMELOT or 18)

-- Capability seams for the other files:
--   ns.HAS_ANGLIN_SCORE  whether this game has the Fishing Journal's Anglin' Scores and
--                        catch ranks. Without them Score.lua reads nothing, and the score
--                        options and commands are not offered.
--   ns.PRICE_DETAIL      how fine a price is shown: "gold" where a fish sells for gold,
--                        "all" (down to the copper) where it sells for silver.
--   ns.FISHING_SKILL_LINE  the skill line Skill.lua reads. Retail keeps one Fishing line
--                        per expansion under a parent (356) that reports the wrong cap
--                        and no bonus, so the current expansion's own line is read:
--                        2911, Midnight Fishing. Forever has the one line, 356.
--   ns.FISHING_SKILL_TOP   the rank the skill ends at, where a line's cap is not it:
--                        Forever's cap is the tier trained so far (75, 150, ...), and
--                        the range ends at 300. nil where the line's cap is the end.
--   ns.FISHING_POLE_SLOT   the inventory slot a fishing pole is equipped in, where
--                        Skill.lua looks for a lure. Retail has a slot for the fishing
--                        tool alone, 28; Forever's pole is a weapon in the main hand, 16.
--   ns.FISHING_POLE_IS_WEAPON  whether that slot takes other weapons too. Their own
--                        temporary enchants are not lures, so there the item is first
--                        checked for being a pole.
ns.HAS_ANGLIN_SCORE = not IS_FOREVER
ns.PRICE_DETAIL = IS_FOREVER and "all" or "gold"
ns.FISHING_SKILL_LINE = IS_FOREVER and 356 or 2911
ns.FISHING_SKILL_TOP = IS_FOREVER and 300 or nil
ns.FISHING_POLE_SLOT = IS_FOREVER and 16 or 28
ns.FISHING_POLE_IS_WEAPON = IS_FOREVER

-- ---------------------------------------------------------------------------
-- Refresh notification (data layer -> presentation)
-- ---------------------------------------------------------------------------
local refreshers = {}

function ns.RegisterRefresh(fn)
  refreshers[#refreshers + 1] = fn
end

function ns.FireRefresh()
  for i = 1, #refreshers do
    refreshers[i]()
  end
end

-- Fishing-start notification -- used by the UI to auto-open the window when the player
-- begins fishing. Separate from FireRefresh because that one only repaints an already-open
-- window; this one must be able to *show* it.
local fishingStarters = {}

function ns.RegisterFishingStart(fn)
  fishingStarters[#fishingStarters + 1] = fn
end

function ns.FireFishingStart()
  for i = 1, #fishingStarters do
    fishingStarters[i]()
  end
end

-- Session-pause notification -- fired once when the session goes idle (the pause grace
-- elapses after the last cast with no new one). The UI subscribes to auto-hide an
-- auto-opened surface. Separate from FireRefresh for the same reason as
-- FireFishingStart: this must be able to *hide* a surface, not just repaint one.
local sessionPausers = {}

function ns.RegisterSessionPause(fn)
  sessionPausers[#sessionPausers + 1] = fn
end

function ns.FireSessionPause()
  for i = 1, #sessionPausers do
    sessionPausers[i]()
  end
end

-- Catch-alert notification -- fired at most once per fishing loot window, when the
-- window recorded at least one alert-worthy catch: quality >= the alertQuality
-- threshold (catchAlerts on), OR unit price >= the alertValueGold threshold
-- (valueAlerts on + Auctionator installed; independent of the price-overlay display
-- setting) -- like the includeJunk filter, the policy lives in the data layer. The FIRST notifier with a payload: an array of
-- { itemID, name, link, quality, count } merged by itemID, valid only for the
-- duration of the synchronous fire -- subscribers must not retain it. Value-qualified
-- entries additionally carry `value` (copper, unit x merged count); subscribers must
-- tolerate its absence (quality-only entries never set it). The UI subscriber
-- delivers sound + chat and deliberately never touches window visibility.
-- Score.lua fires it as well, after the loot window, for catch rank-ups: entries with
-- `rankUp` and a finished chat `line`, and `silent` set on the array itself when the
-- lines are to be printed without the sound. Skill.lua fires it for the lure: one entry
-- with a finished `line`, and `sound = "lure"` on the array, which asks for the lure
-- sound in place of the catch fanfare (`silent` as above).
local catchAlerters = {}

function ns.RegisterCatchAlert(fn)
  catchAlerters[#catchAlerters + 1] = fn
end

function ns.FireCatchAlert(items)
  for i = 1, #catchAlerters do
    catchAlerters[i](items)
  end
end

-- Shared chat-line prefix for the addon's own messages (new code only -- older
-- call sites keep their inline copies).
function ns.Say(msg)
  print("|cffffd36eFish & Tips|r: " .. msg)
end

-- ---------------------------------------------------------------------------
-- Character identity -- resolved lazily; the normalized realm is unreliable at
-- ADDON_LOADED, so we wait until PLAYER_LOGIN / first use (PEW-safe).
--
-- Retail: "Name-NormalizedRealm". Forever has no realms (the realm functions return an
-- empty string there) and names a character by first name plus surname, UnitName's
-- second return: the key is the full name joined by a space, "First Surname".
--
-- A Forever character can report no surname (some regions have none). Before
-- PLAYER_ENTERING_WORLD that means "not known yet" and there is no key. From then on
-- the first name alone is used, but only as a GUESS: it answers reads, is checked
-- again at every call, and becomes the character's key only when something is written
-- under it (see writeKey). A surname that arrives late therefore leaves nothing filed
-- under the first name, and catch history is never split by a guess.
-- ---------------------------------------------------------------------------
local charKey               -- the settled key, memoized; nil while there is none or only a guess
local enteredWorld = false  -- PLAYER_ENTERING_WORLD has fired at least once
local keyReady = {}         -- [key] = true once prepareKey has run for it this login
local prepareKey            -- defined with the session code below

-- A value the client marks secret can't be compared or stored; it is treated as absent.
local function isSecret(v)
  return issecretvalue ~= nil and issecretvalue(v)
end

-- The key as the client reports it right now, and whether it is settled.
local function reportedKey()
  if IS_FOREVER then
    local name, surname = UnitName("player")
    if not name then return nil end
    if surname and surname ~= "" then return name .. " " .. surname, true end
    if enteredWorld then return name, false end
    return nil
  end
  local name = UnitName("player")
  local realm = GetNormalizedRealmName()
  if name and realm and realm ~= "" then return name .. "-" .. realm, true end
  return nil
end

function ns.CharKey()
  local key = charKey
  if not key then
    local settled
    key, settled = reportedKey()
    if not key then return nil end
    if settled then charKey = key end
  end
  if not keyReady[key] then prepareKey(key) end
  return key
end

-- What a key shows as: the realm is dropped on Retail and the surname on Forever, so
-- same-named characters merge in display while their keys stay apart. Character names
-- contain neither "-" nor a space, so the first segment is exact in both games.
local function displayName(key)
  return key:match("^[^%- ]+") or key
end

-- The scope that owns the live session. Session data is inherently the current
-- character; under demo we point at the demo's primary character so the Session view
-- has data to show.
function ns.GetSessionScope()
  if ns.demoOn then return ns.demo.currentKey end
  return ns.CharKey()
end

-- ---------------------------------------------------------------------------
-- Session bookkeeping. The bucket lives in memory, keyed by charKey, and is also
-- linked into the DB as a disposable snapshot (db.chars[key].session) so it survives
-- /reload -- see sessionOf/restoreSession. Session TIME is an ACTIVE-time
-- accumulator, not a start timestamp: each cast adds the gap since the previous
-- cast, capped at the pause grace, so a pool-hunter's between-pool flying counts in
-- full while an AFK break adds at most the grace. Session BOUNDARIES are judged
-- lazily at the next cast (never by a timer or zone event), so a finished session
-- stays readable on screen until fishing actually resumes.
-- ---------------------------------------------------------------------------
local realSession = {}  -- [charKey] = { casts, zones, activeTime, lastCastAt, lastCastEpoch, lastCastZone, scoreGain, skillGain, lureEnd, lureGone }

-- The per-gap cap on counted session time (seconds); also the auto-hide delay.
local function pauseGraceSecs()
  local s = ns.GetSettings and ns.GetSettings()
  return ((s and s.sessionGraceMinutes) or 5) * 60
end

-- The cap the CLOCK actually applies: uncapped when the pause setting is off
-- (wall-clock behavior). The pause *notifier* keys off pauseGraceSecs regardless --
-- that checkbox only governs the elapsed-time arithmetic.
local function clockGraceSecs()
  local s = ns.GetSettings and ns.GetSettings()
  if s and s.sessionPause == false then return math.huge end
  return pauseGraceSecs()
end

-- Does a new cast (or a restored snapshot) begin a NEW session? gap = seconds since
-- the session's last cast (nil = unknown); zoneChanged = nil means "can't tell yet"
-- (login) -- the zone-based modes then wait for the next cast to decide.
local function sessionEnded(gap, zoneChanged)
  local s = ns.GetSettings and ns.GetSettings()
  local mode = (s and s.sessionEnd) or "idle"
  if mode == "manual" then return false end
  local idle = gap ~= nil and gap > ((s and s.sessionIdleMinutes) or 30) * 60
  if mode == "idle" then return idle end
  if mode == "zone" then return zoneChanged == true end
  return zoneChanged == true and idle  -- "zoneidle": both, so a same-spot AFK return continues
end

function ns.SessionElapsed()
  if ns.demoOn then
    return ns.demo and ns.demo.sessionElapsed or 0
  end
  local key = ns.CharKey()
  local sess = key and realSession[key]
  if not sess then return 0 end
  local elapsed = sess.activeTime or 0
  -- Live tail since the last cast, capped like any other gap -- this is what makes
  -- the footer clock visibly freeze at activeTime + grace while idle. Right after a
  -- /reload lastCastAt is gone (uptime clock), so the tail runs on the epoch stamp
  -- instead and the displayed minutes never dip.
  if sess.lastCastAt then
    elapsed = elapsed + math.min(GetTime() - sess.lastCastAt, clockGraceSecs())
  elseif sess.lastCastEpoch then
    elapsed = elapsed + math.min(time() - sess.lastCastEpoch, clockGraceSecs())
  end
  return elapsed
end

-- Is the session paused right now? The data layer owns this question -- the UI's
-- auto-open suppression must not duplicate the grace arithmetic. False mid-channel;
-- otherwise the gap since the last CAST decides, mirroring armPauseTimer (below) and
-- SessionElapsed's live tail: uptime while lastCastAt survives, the epoch stamp right
-- after a /reload (restore drops the uptime clock). No session or no cast yet reads
-- as idle. Keys off pauseGraceSecs, NOT clockGraceSecs -- like the pause notifier,
-- the sessionPause checkbox has no say here. Deliberately realSession/CharKey, not
-- GetSessionScope: the demo scope has no real session and would read idle forever.
function ns.IsSessionIdle()
  if ns.fishingActive then return false end
  local key = ns.CharKey()
  local sess = key and realSession[key]
  if not sess then return true end
  local gap
  if sess.lastCastAt then
    gap = GetTime() - sess.lastCastAt
  elseif sess.lastCastEpoch then
    gap = time() - sess.lastCastEpoch
  end
  return gap == nil or gap >= pauseGraceSecs()
end

-- Auto-hide's trigger: the ONE deliberate timer in the session model (a pause must
-- ACT at a moment; every other boundary is judged lazily at the next cast). Armed
-- when a fishing channel ends, for the remainder of lastCastAt + grace; a new cast
-- bumps the generation token so an in-flight callback no-ops (C_Timer.After has no
-- cancel handle).
local pauseGen = 0

local function cancelPauseTimer()
  pauseGen = pauseGen + 1
end

local function armPauseTimer()
  pauseGen = pauseGen + 1
  local key = ns.CharKey()
  local sess = key and realSession[key]
  if not (sess and sess.lastCastAt) then return end
  local gen = pauseGen
  local delay = sess.lastCastAt + pauseGraceSecs() - GetTime()
  if delay < 0 then delay = 0 end
  C_Timer.After(delay, function()
    if gen ~= pauseGen then return end   -- superseded by a newer cast
    if ns.fishingActive then return end  -- mid-channel; the next stop re-arms
    ns.FireSessionPause()
  end)
end

-- ---------------------------------------------------------------------------
-- Demo toggle
-- ---------------------------------------------------------------------------
function ns.SetDemo(on)
  ns.demoOn = on and true or false
  ns.FireRefresh()
end

function ns.IsDemo()
  return ns.demoOn and true or false
end

-- ---------------------------------------------------------------------------
-- Active data source -- demo set, or the real per-character store
-- ---------------------------------------------------------------------------
local function realChars()
  local out = {}
  local db = ns.db
  if db and db.chars then
    for key, c in pairs(db.chars) do
      out[key] = {
        display = displayName(key),
        lifetime = c.lifetime,
        session = realSession[key],
      }
    end
  end
  local me = ns.CharKey()
  if me and not out[me] then
    local life = db and db.chars and db.chars[me] and db.chars[me].lifetime
    out[me] = {
      display = displayName(me),
      lifetime = life or { casts = 0, zones = {} },
      session = realSession[me],
    }
  end
  return out
end

local function activeChars()
  if ns.demoOn then return ns.demo.chars end
  return realChars()
end

local function bucketOf(c, mode)
  if mode == "session" then return c.session end
  return c.lifetime
end

-- Display-time filter: when the includeJunk setting is off, gray (quality-0) catches are
-- hidden from the read seams (list + totals) but still recorded. Settings may be nil before
-- InitSettings -> treat as "show everything".
local function junkHidden()
  local s = ns.GetSettings and ns.GetSettings()
  return s ~= nil and s.includeJunk == false
end

-- Display-time ordering: when the sortJunkLast setting is on (the default), gray
-- (quality-0) catches group below every non-junk row in the item lists. Nil-settings-safe,
-- default ON -- inverse polarity of junkHidden: that one is "hidden only on an explicit
-- false"; this one is "sorted last unless an explicit false".
local function junkSortedLast()
  local s = ns.GetSettings and ns.GetSettings()
  return s == nil or s.sortJunkLast ~= false
end

local function sumItems(items)
  local n = 0
  if items then
    local hide = junkHidden()
    for _, it in pairs(items) do
      if not (hide and it.quality == 0) then n = n + (it.count or 0) end
    end
  end
  return n
end

local function bucketCatches(bucket)
  local n = 0
  if bucket and bucket.zones then
    for _, z in pairs(bucket.zones) do
      if z.subs then
        for _, s in pairs(z.subs) do n = n + sumItems(s.items) end
      end
    end
  end
  return n
end

local function scopeChars(scope)
  local chars = activeChars()
  if scope == "account" then return chars end
  local c = chars[scope]
  if c then return { [scope] = c } end
  return {}
end

-- ---------------------------------------------------------------------------
-- Read-only seams (UI talks only to these). The account rollup is derived here,
-- so the invariant "account total = sum of characters" can't be broken by a
-- rendering path.
-- ---------------------------------------------------------------------------
function ns.GetCurrentLocation()
  if ns.demoOn then
    return ns.demo.location
  end
  local zone = GetRealZoneText()
  if not zone or zone == "" then zone = UNKNOWN end
  local sub = GetSubZoneText() or ""
  local mapID = C_Map.GetBestMapForUnit("player")
  return { zone = zone, subZone = sub, isSpecialPool = false, mapID = mapID }
end

function ns.GetScopes()
  local list = {}
  for key, c in pairs(activeChars()) do
    list[#list + 1] = { key = key, name = c.display or key }
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  -- The all-characters entry, under the game's own word for the account's characters.
  list[#list + 1] = { key = "account", name = IS_FOREVER and ns.L.SCOPE_ACCOUNT or ns.L.SCOPE_WARBAND }
  return list
end

function ns.GetTotals(scope, mode)
  local casts, catches = 0, 0
  for _, c in pairs(scopeChars(scope)) do
    local b = bucketOf(c, mode)
    if b then
      casts = casts + (b.casts or 0)
      catches = catches + bucketCatches(b)
    end
  end
  -- Session only: lifetime has no clock, so an elapsed or a rate there would be a
  -- fabrication -- lifetime totals carry bare casts + catches and the footer renders
  -- them that way (DESIGN.md, "Catch tracking and the stats window").
  local elapsed, rate
  if mode == "session" then
    elapsed = ns.SessionElapsed()
    if elapsed and elapsed > 0 then
      rate = math.floor(catches / (elapsed / 3600) + 0.5)
    end
  end
  return { casts = casts, catches = catches, ratePerHour = rate, elapsed = elapsed }
end

function ns.GetZoneTotals(scope, mode)
  local acc = {}
  for _, c in pairs(scopeChars(scope)) do
    local b = bucketOf(c, mode)
    if b and b.zones then
      for zoneName, z in pairs(b.zones) do
        local n = 0
        if z.subs then
          for _, s in pairs(z.subs) do n = n + sumItems(s.items) end
        end
        acc[zoneName] = (acc[zoneName] or 0) + n
      end
    end
  end
  local list = {}
  for zoneName, n in pairs(acc) do
    list[#list + 1] = { zone = zoneName, catches = n }
  end
  table.sort(list, function(a, b) return a.catches > b.catches end)
  return list
end

local function resolveItem(m)
  if not m.name and m.link then
    m.name = m.link:match("%[(.-)%]")
  end
  if not m.name then m.name = "item:" .. tostring(m.itemID) end
  if not m.quality then m.quality = 1 end
  return m
end

-- Display-time ordering of the Session list: by what each stack is worth, when the
-- sortByValue setting asks for it. It follows the price overlay (PricingActive): ordered
-- by a number that isn't on screen, the list would only look shuffled. Nil-settings-safe,
-- default off.
local function valueSorted()
  local s = ns.GetSettings and ns.GetSettings()
  return s ~= nil and s.sortByValue == true and ns.PricingActive()
end

-- One sort for both item seams (same one-place doctrine as sumItems). Count-desc;
-- with sortJunkLast on, quality-0 rows group below every non-junk row, count-desc
-- within each group. Display-time only -- nothing in the write path changes.
--
-- byValue (the Session list; see valueSorted) orders within those groups by the stack's
-- value instead: unit price x the row's count, the number the row shows. Rows with no
-- price follow the priced ones, and the count breaks every tie. Each row is priced
-- once, before the sort, not once per comparison.
local function sortItems(list, byValue)
  local junkLast = junkSortedLast()
  local worth
  if byValue then
    worth = {}
    for i = 1, #list do
      local it = list[i]
      local unit = ns.GetItemPrice(it.itemID)
      if unit then worth[it] = unit * it.count end
    end
  end
  table.sort(list, function(a, b)
    if junkLast then
      local aj, bj = a.quality == 0, b.quality == 0
      if aj ~= bj then return bj end
    end
    if worth then
      local av, bv = worth[a], worth[b]
      if av ~= bv then
        if av == nil then return false end
        if bv == nil then return true end
        return av > bv
      end
    end
    return a.count > b.count
  end)
end

function ns.GetLocationItems(scope, mode, zone, sub)
  local merged = {}
  local hide = junkHidden()
  for _, c in pairs(scopeChars(scope)) do
    local b = bucketOf(c, mode)
    local z = b and b.zones and b.zones[zone]
    local s = z and z.subs and z.subs[sub]
    if s and s.items then
      for itemID, it in pairs(s.items) do
        if not (hide and it.quality == 0) then
          local m = merged[itemID]
          if not m then
            m = { itemID = itemID, count = 0, name = it.name, quality = it.quality, link = it.link }
            merged[itemID] = m
          end
          m.count = m.count + (it.count or 0)
        end
      end
    end
  end
  local list = {}
  for _, m in pairs(merged) do
    list[#list + 1] = resolveItem(m)
  end
  sortItems(list)
  return list
end

-- Whole-session catch list: everything recorded this session, across all zones/subs,
-- merged by itemID (sortItems order, by value when that is asked for; same row shape as
-- GetLocationItems, which shows no prices and is never ordered by them). The Session view
-- renders this -- a pool-hunter's list must not empty out when they fly to the next
-- pool; location filtering stays a Lifetime-view concern.
function ns.GetSessionItems(scope)
  local merged = {}
  local lifeCounts = {}  -- itemID -> lifetime count, for the "New!" first-catch marker
  local hide = junkHidden()
  for _, c in pairs(scopeChars(scope)) do
    local b = c.session
    if b and b.zones then
      for _, z in pairs(b.zones) do
        if z.subs then
          for _, sub in pairs(z.subs) do
            if sub.items then
              for itemID, it in pairs(sub.items) do
                if not (hide and it.quality == 0) then
                  local m = merged[itemID]
                  if not m then
                    m = { itemID = itemID, count = 0, name = it.name, quality = it.quality, link = it.link }
                    merged[itemID] = m
                  end
                  m.count = m.count + (it.count or 0)
                end
              end
            end
          end
        end
      end
      -- A char with a live session also contributes its lifetime counts (all zones --
      -- the session list is cross-zone, so the comparison must be too). Junk stays
      -- counted here: this is a total-count map, not a display list.
      local life = c.lifetime
      if life and life.zones then
        for _, z in pairs(life.zones) do
          if z.subs then
            for _, sub in pairs(z.subs) do
              if sub.items then
                for itemID, it in pairs(sub.items) do
                  lifeCounts[itemID] = (lifeCounts[itemID] or 0) + (it.count or 0)
                end
              end
            end
          end
        end
      end
    end
  end
  local list = {}
  for itemID, m in pairs(merged) do
    -- First-ever catch: session records also write to lifetime, so equal counts mean
    -- every catch of this item ever happened this session. Only this seam sets the
    -- field, so the marker is session-view-only by construction.
    m.isNew = m.count == (lifeCounts[itemID] or 0)
    list[#list + 1] = resolveItem(m)
  end
  sortItems(list, valueSorted())
  return list
end

-- ---------------------------------------------------------------------------
-- Pricing seam (optional Auctionator integration). Display-only: prices are
-- never recorded -- they're read live from Auctionator's public v1 API and shown
-- for the current session. All Auctionator access lives here, behind these seams,
-- so the UI never touches another addon directly.
-- ---------------------------------------------------------------------------
local AUC_CALLER = addonName  -- non-empty callerID the API requires; just our name

-- Is Auctionator's public API actually reachable? Presence only -- no settings read.
-- The value-alert gate keys off this alone: the alert and the price *overlay* are
-- separate features, so hiding the overlay must not silence the alert.
local function auctionatorPresent()
  return Auctionator ~= nil and Auctionator.API ~= nil and Auctionator.API.v1 ~= nil
    and Auctionator.API.v1.GetAuctionPriceByItemID ~= nil
end

-- The same question for the options panel, which grays out the controls that can do
-- nothing without Auctionator.
function ns.HasAuctionator()
  return auctionatorPresent()
end

-- True only when the user opted in AND Auctionator's API is actually present. Single
-- source of truth for "show prices" -- the UI and the display-facing seams gate on this.
function ns.PricingActive()
  local s = ns.GetSettings and ns.GetSettings()
  if not (s and s.auctionatorPrices) then return false end
  return auctionatorPresent()
end

-- Unit market price for one item, in COPPER, or nil when Auctionator is absent or has
-- no scanned data for it. Presence-gated only -- the auctionatorPrices DISPLAY setting
-- is enforced by PricingActive/GetSessionValue* and the UI call sites, which lets the
-- value-alert gate price catches while the overlay is hidden. itemID is coerced to a
-- number (the API errors otherwise); the call is pcall-wrapped since it's a third-party
-- entry point that can error().
function ns.GetItemPrice(itemID)
  if not auctionatorPresent() then return nil end
  itemID = tonumber(itemID)
  if not itemID then return nil end
  local ok, price = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, AUC_CALLER, itemID)
  -- tonumber, not the raw return: callers compare and multiply this, and a third-party
  -- API's return type is not ours to trust.
  if ok then return tonumber(price) end
  return nil
end

-- Total value of the current session's catches, in COPPER, or nil if pricing is off.
-- Sums count * unit price across every zone/sub in the session bucket, skipping items
-- with no price (they contribute 0, not "?"), and honoring the includeJunk filter so
-- the total stays consistent with the visible list.
function ns.GetSessionValue()
  if not ns.PricingActive() then return nil end
  local hide = junkHidden()
  local total = 0
  for _, c in pairs(scopeChars(ns.GetSessionScope())) do
    local b = c.session
    if b and b.zones then
      for _, z in pairs(b.zones) do
        if z.subs then
          for _, s in pairs(z.subs) do
            if s.items then
              for itemID, it in pairs(s.items) do
                if not (hide and it.quality == 0) then
                  local unit = ns.GetItemPrice(itemID)
                  if unit then total = total + unit * (it.count or 0) end
                end
              end
            end
          end
        end
      end
    end
  end
  return total
end

-- Session value per hour, in COPPER (integer), or nil when pricing is off or the
-- session clock hasn't started (pre-first-cast, so no divide-by-zero rate spikes).
-- Rounded to an integer on purpose: goldStr's deferred goldsilver/all branches do
-- modulo arithmetic that a float would garble if the precision picker ever ships.
function ns.GetSessionValueRate()
  local v = ns.GetSessionValue()
  if not v then return nil end
  local e = ns.SessionElapsed()
  if not e or e <= 0 then return nil end
  return math.floor(v / (e / 3600) + 0.5)
end

-- A copper amount as the gold, silver and copper to show, for the price precision that
-- goes down to the copper (ns.PRICE_DETAIL "all"). A denomination that is zero comes
-- back nil and is left out, the way the game's own money text reads ("1g 20c", "3s");
-- an amount of nothing is 0 copper, so there is always something to show. nil in, nil
-- out: no price is not a price of zero. The arithmetic lives here, where the suite can
-- check it; the window only adds the coin icons.
function ns.MoneyParts(copper)
  if type(copper) ~= "number" then return nil end
  copper = math.floor(copper)
  if copper <= 0 then return nil, nil, 0 end
  local gold = math.floor(copper / 10000)
  local silver = math.floor((copper % 10000) / 100)
  local rest = copper % 100
  return gold > 0 and gold or nil, silver > 0 and silver or nil, rest > 0 and rest or nil
end

-- ---------------------------------------------------------------------------
-- Demo provider -- the mock dataset from the UI concepts. Dev-gated by
-- `/fishtips demo`; clearly separated from the real DB and never written to it.
-- Two characters so the account rollup (and scope dropdown) is exercised; itemIDs
-- are shared across characters so account-merge sums the same fish.
-- Keyed by REAL Midnight (12.0) fishing itemIDs so the Auctionator price overlay
-- shows live AH prices in demo mode. Qualities confirmed in-game: Lynxfish /
-- Arcane Wyrmfish / Sin'dorei Swarmer common, Shimmersiren / Tender Lumifin uncommon,
-- Eversong Trout rare. The gray junk entry uses a placeholder id (vendor trash has no
-- AH price -> renders "?") and only exists to exercise the includeJunk filter and the
-- junk-last sort (its session count tops the list, the stress case for both the sort
-- and the bar scale; session != lifetime count so demo never shows a "New!" tag).
-- ---------------------------------------------------------------------------
ns.demo = {
  sessionElapsed = 900,
  currentKey = "Nariel-Silvermoon",
  location = { zone = "Voidstorm", subZone = "Den of Predaxas", isSpecialPool = true, mapID = 2405 },
  chars = {
    ["Nariel-Silvermoon"] = {
      display = "Nariel",
      lifetime = {
        casts = 4127,
        zones = {
          ["Voidstorm"] = { subs = { ["Den of Predaxas"] = { items = {
            [238378] = { name = "Shimmersiren",      quality = 2, count = 421 },
            [238366] = { name = "Lynxfish",          quality = 1, count = 388 },
            [990001] = { name = "Tangled Fishing Line", quality = 0, count = 350 },
            [238371] = { name = "Arcane Wyrmfish",   quality = 1, count = 305 },
            [238365] = { name = "Sin'dorei Swarmer", quality = 1, count = 142 },
            [238374] = { name = "Tender Lumifin",    quality = 2, count = 64 },
            [238383] = { name = "Eversong Trout",    quality = 3, count = 41 },
          } } } },
          ["Eversong Woods"] = { subs = { ["Elrendar River"] = { items = {
            [238366] = { name = "Lynxfish",            quality = 1, count = 1208 },
            [238371] = { name = "Arcane Wyrmfish",     quality = 1, count = 742 },
            [238374] = { name = "Tender Lumifin",      quality = 2, count = 96 },
            [990001] = { name = "Tangled Fishing Line", quality = 0, count = 64 },
            [238383] = { name = "Eversong Trout",      quality = 3, count = 38 },
          } } } },
          ["Silvermoon City"] = { subs = { ["Ruby Quarter"] = { items = {
            [238365] = { name = "Sin'dorei Swarmer", quality = 1, count = 884 },
          } } } },
        },
      },
      session = {
        casts = 78,
        zones = {
          ["Voidstorm"] = { subs = { ["Den of Predaxas"] = { items = {
            [990001] = { name = "Tangled Fishing Line", quality = 0, count = 44 },
            [238366] = { name = "Lynxfish",          quality = 1, count = 31 },
            [238378] = { name = "Shimmersiren",      quality = 2, count = 23 },
            [238371] = { name = "Arcane Wyrmfish",   quality = 1, count = 19 },
            [238365] = { name = "Sin'dorei Swarmer", quality = 1, count = 12 },
            [238374] = { name = "Tender Lumifin",    quality = 2, count = 5 },
            [238383] = { name = "Eversong Trout",    quality = 3, count = 2 },
          } } } },
        },
      },
    },
    ["Thalric-Silvermoon"] = {
      display = "Thalric",
      lifetime = {
        casts = 470,
        zones = {
          ["Voidstorm"] = { subs = { ["Den of Predaxas"] = { items = {
            [238378] = { name = "Shimmersiren", quality = 2, count = 140 },
            [238366] = { name = "Lynxfish",     quality = 1, count = 96 },
          } } } },
          ["Isle of Quel'Danas"] = { subs = { ["Sun's Reach Harbor"] = { items = {
            [238374] = { name = "Tender Lumifin", quality = 2, count = 210 },
            [238366] = { name = "Lynxfish",       quality = 1, count = 47 },
          } } } },
        },
      },
      session = nil,
    },
  },
}

-- ---------------------------------------------------------------------------
-- Fishing spell identity + catch write-path
-- ---------------------------------------------------------------------------
-- Fishing fires TWO spells on a real cast (confirmed in-game via UNIT_SPELLCAST_SUCCEEDED):
-- 131476 is the spell the player actively casts; it triggers 131474 (the channel/effect).
-- Casting.lua casts it BY NAME through the secure binding system (SetOverrideBindingSpell)
-- -- CastSpellByID/Name silently no-op for this profession spell on 12.0 -- and detection
-- matches either id (or the shared localized name, for pole-override variants).
--
-- Forever has neither of those two IDs. Its Fishing spells are the classic ranks (7620,
-- 7731, 7732, 18248), all carrying the one name, so there the name comparison is what
-- recognizes a cast, and 7620 is what supplies the name. /ft castdebug prints the ID a
-- real cast uses.
--
-- Voidstorm's Oceanic Vortexes are fished with a spell of their own, "Void Hole Fishing".
-- It is a channel like the other and ends in fishing loot, but it carries another name,
-- so only its ID can match it.
local FISHING_SPELL_ID = 131476    -- the spell the player casts (Retail)
local FISHING_CHANNEL_ID = 131474  -- triggered channel; also matched for detection (Retail)
local FISHING_BASE_ID = 7620       -- classic base "Fishing" skill, in both games; most reliable name source
local VORTEX_FISHING_ID = 1224771  -- the channel of a cast into an Oceanic Vortex (Retail)

-- The localized Fishing name -- the ONE resolver for both detection (here) and the cast
-- (Casting.lua override-binds the key to cast by this name, like `/cast Fishing`).
-- Memoized only on a SUCCESSFUL lookup: the non-localized "Fishing" literal is returned
-- per-call and never cached, so an early nil lookup can't poison the name for the whole
-- session (on a non-English client a cached literal would silently break the cast).
-- C_Spell.GetSpellName is native on every supported client; the legacy GetSpellInfo global went
-- with the 11.x deprecation shims, so there is no fallback to it (lint rejects the name).
local fishingName
function ns.FishingSpellName()
  if fishingName then return fishingName end
  local n = C_Spell.GetSpellName(FISHING_BASE_ID) or C_Spell.GetSpellName(FISHING_CHANNEL_ID)
      or C_Spell.GetSpellName(FISHING_SPELL_ID)
  if n then fishingName = n end
  return n or "Fishing"
end

local function spellNameByID(spellID)
  return C_Spell.GetSpellName(spellID)
end

local function isFishingSpell(spellID)
  if not spellID then return false end
  if spellID == FISHING_SPELL_ID or spellID == FISHING_CHANNEL_ID
      or spellID == VORTEX_FISHING_ID then
    return true
  end
  local name = spellNameByID(spellID)
  return name ~= nil and name == ns.FishingSpellName()
end

-- Always the *real* location (GetCurrentLocation is demo-aware; recording never is).
local function currentZoneSub()
  local zone = GetRealZoneText()
  if not zone or zone == "" then zone = UNKNOWN end
  local mapID = C_Map.GetBestMapForUnit("player")
  return zone, (GetSubZoneText() or ""), mapID
end

local function bucketSub(bucket, zone, sub, mapID)
  bucket.zones = bucket.zones or {}
  local z = bucket.zones[zone]
  if not z then z = { subs = {} }; bucket.zones[zone] = z end
  z.subs = z.subs or {}
  local s = z.subs[sub]
  if not s then s = { items = {} }; z.subs[sub] = s end
  s.items = s.items or {}
  -- Stamp the RAW uiMapID (GetBestMapForUnit -- may be a micro/floor map) on both levels.
  -- Written for the future locale-safe re-keying; no reader consumes it yet. Never
  -- overwrite a stored id with nil (a loading-screen nil must not erase good data).
  if mapID then
    z.mapID = mapID
    s.mapID = mapID
  end
  return s
end

-- Record one fished item into a single bucket (lifetime or session). Keyed by itemID, so
-- the item is always referenceable programmatically; name/quality/link are stored for lazy
-- display and backfilled if an earlier record lacked them.
local function recordInto(bucket, zone, sub, itemID, count, name, quality, link, mapID)
  local s = bucketSub(bucket, zone, sub, mapID)
  local it = s.items[itemID]
  if not it then
    it = { count = 0, name = name, quality = quality, link = link }
    s.items[itemID] = it
  end
  it.count = it.count + count
  if it.name == nil then it.name = name end
  if it.quality == nil then it.quality = quality end
  if it.link == nil then it.link = link end
end

local function lifetimeOf(key)
  local db = ns.db
  if not db then return nil end
  db.chars = db.chars or {}
  local c = db.chars[key]
  if not c then c = {}; db.chars[key] = c end
  c.lifetime = c.lifetime or { casts = 0, zones = {} }
  return c.lifetime
end

local function sessionOf(key)
  local sess = realSession[key]
  if not sess then
    sess = { casts = 0, zones = {}, activeTime = 0 }
    realSession[key] = sess
    -- Link the live struct into the DB as a disposable snapshot: SavedVariables
    -- serialize at logout/reload, so the session survives a /reload with no explicit
    -- save step. (On the downgrade guard's throwaway store this is a harmless no-op --
    -- that table is never saved.)
    local db = ns.db
    if db then
      db.chars = db.chars or {}
      local c = db.chars[key]
      if not c then c = {}; db.chars[key] = c end
      c.session = sess
    end
  end
  return sess
end

-- A session is over: the boundary at a cast, a snapshot that outlived its break, or the
-- New session button. One thing is kept from it, on the character and outside any
-- session: whether it had a lure on. The next session's lure reminders follow that
-- habit (Skill.lua), and a session without a lure clears it again.
local function retireSession(key, sess)
  local db = ns.db
  local c = db and db.chars and db.chars[key]
  if c then c.usedLure = (sess.lureEnd ~= nil or sess.lureGone == true) or nil end
end

-- One quiet line when a session ends itself, so the reset isn't a mystery -- the
-- closed session's final tally. Skipped when it caught nothing, and not used for the
-- manual "New session" button (the player asked for that reset).
local function summarizeSession(sess, elapsed)
  local catches = bucketCatches(sess)
  if catches == 0 then return end
  local mins = math.floor(elapsed / 60 + 0.5)
  local rate = elapsed > 0 and math.floor(catches / (elapsed / 3600) + 0.5) or 0
  -- The gold-farm audience's number: the closing session's value, when pricing can
  -- supply one. Reads the still-live old session (the caller retires it AFTER this
  -- line). Demo-guarded: GetSessionValue goes through the demo-poisoned session scope,
  -- and a real session's summary must never print a demo-derived figure. Plain "~Ng"
  -- text -- goldStr/fmtNum (icons, separators) are UI-local and Core stays print-only.
  local gold = 0
  if not ns.demoOn and ns.PricingActive() then
    gold = math.floor((ns.GetSessionValue() or 0) / 10000)
  end
  local castsStr = ns.Plural(sess.casts or 0, ns.L.CASTS_ONE, ns.L.CASTS_MANY)
  local catchesStr = ns.Plural(catches, ns.L.CATCHES_ONE, ns.L.CATCHES_MANY)
  local line
  if gold > 0 then
    line = ns.L.CHAT_SESSION_ENDED_VALUE:format(castsStr, catchesStr, mins, rate, gold)
  else
    line = ns.L.CHAT_SESSION_ENDED:format(castsStr, catchesStr, mins, rate)
  end
  print("|cffffd36eFish & Tips|r: " .. line)
end

-- The key a write files under. Where the key is still a first-name guess (see the
-- character-identity notes), this is the moment it becomes the character's own: it is
-- settled for the rest of the login, and its entry is marked with the player's GUID --
-- the proof prepareKey needs to move that entry to the full name, should a later login
-- report a surname.
local function writeKey()
  local key = ns.CharKey()
  if key and not charKey then
    charKey = key
    local db = ns.db
    local guid = UnitGUID("player")
    if db and guid ~= nil and not isSecret(guid) then
      db.chars = db.chars or {}
      local c = db.chars[key]
      if not c then c = {}; db.chars[key] = c end
      c.guid = guid
    end
  end
  return key
end

-- Counts a fishing cast and judges the session boundary. Returns two facts about the
-- cast, for whoever has something to say at such a moment (the lure reminders): whether
-- it began a session, and whether it resumed one after a pause (a gap of the pause
-- grace or more since the cast before it).
function ns.RecordCast()
  local key = writeKey()
  if not key then return false, false end
  local life = lifetimeOf(key)
  if life then life.casts = (life.casts or 0) + 1 end
  local sess = sessionOf(key)
  local now = GetTime()
  local zone = currentZoneSub()
  -- Session boundary -- judged HERE, lazily, on the next cast (never a timer or a
  -- zone event). A /reload gap is measured off the persisted epoch stamp when the
  -- uptime clock didn't survive.
  local gap
  if sess.lastCastAt then
    gap = now - sess.lastCastAt
  elseif sess.lastCastEpoch then
    gap = time() - sess.lastCastEpoch
  end
  local zoneChanged = sess.lastCastZone ~= nil and zone ~= sess.lastCastZone
  if sessionEnded(gap, zoneChanged) then
    summarizeSession(sess, (sess.activeTime or 0) + math.min(gap or 0, clockGraceSecs()))
    retireSession(key, sess)
    realSession[key] = nil
    sess = sessionOf(key)
    gap = nil
  end
  local resumed = gap ~= nil and gap >= pauseGraceSecs()
  -- Active-time clock: the gap counts toward elapsed only up to the pause grace.
  if gap then
    sess.activeTime = (sess.activeTime or 0) + math.min(gap, clockGraceSecs())
  end
  sess.casts = (sess.casts or 0) + 1
  sess.lastCastAt = now
  sess.lastCastEpoch = time()
  sess.lastCastZone = zone
  ns.FireRefresh()
  return sess.casts == 1, resumed
end

-- Reset the live session for the current character: drop the in-memory session store
-- (and its persisted snapshot), so the Session view reads as if fishing had just
-- begun -- the elapsed clock stays at zero until the next cast. The persisted
-- lifetime history is never touched. (Under demo the Session view is backed by the
-- fixed mock dataset, so this has no visible effect there.)
function ns.ResetSession()
  local key = ns.CharKey()
  if key then
    if realSession[key] then retireSession(key, realSession[key]) end
    realSession[key] = nil
    local db = ns.db
    local c = db and db.chars and db.chars[key]
    if c then c.session = nil end
  end
  ns.FireRefresh()
end

-- How much each fish's Anglin' Score rose this session (Score.lua notices the rises).
-- Kept in the session bucket, so the marker survives /reload and ends with the session.
function ns.NoteScoreGain(itemID, gain)
  local key = writeKey()
  if not key then return end
  local sess = sessionOf(key)
  sess.scoreGain = sess.scoreGain or {}
  sess.scoreGain[itemID] = (sess.scoreGain[itemID] or 0) + gain
end

function ns.GetScoreGain(itemID)
  local key = ns.CharKey()
  local sess = key and realSession[key]
  return sess and sess.scoreGain and sess.scoreGain[itemID] or nil
end

-- How many Fishing skill points this session gained (Skill.lua notices the rises). Kept
-- in the session bucket like the score gains, and absent until there is a point. Unlike
-- them it never starts a session: a session is born from a cast, and a point with no
-- live session to belong to is dropped. True when the points were counted.
function ns.NoteSkillGain(points)
  local key = ns.CharKey()
  local sess = key and realSession[key]
  if not sess then return false end
  sess.skillGain = (sess.skillGain or 0) + points
  return true
end

function ns.GetSkillGain()
  local key = ns.CharKey()
  local sess = key and realSession[key]
  return sess and sess.skillGain or nil
end

-- The lure the session has seen (Skill.lua looks at the pole). lureEnd is the second a
-- lure seen on the pole is due to run out, and lureGone says that the session's last
-- lure is gone with none put on since. The second is wall-clock time, so it means the
-- same after a /reload. Like the skill gain, neither starts a session: a lure seen
-- before the first cast is shown and not remembered. NoteLure is true when it was.
function ns.NoteLure(endEpoch)
  local key = ns.CharKey()
  local sess = key and realSession[key]
  if not sess then return false end
  sess.lureEnd, sess.lureGone = endEpoch, nil
  return true
end

function ns.NoteLureGone()
  local key = ns.CharKey()
  local sess = key and realSession[key]
  if sess then sess.lureEnd, sess.lureGone = nil, true end
end

function ns.GetLure()
  local key = ns.CharKey()
  local sess = key and realSession[key]
  if not sess then return nil, nil end
  return sess.lureEnd, sess.lureGone
end

-- Whether this character's last finished session had a lure on (see retireSession).
function ns.LastSessionHadLure()
  local key = ns.CharKey()
  local db = ns.db
  local c = key and db and db.chars and db.chars[key]
  return c ~= nil and c.usedLure == true
end

-- Internal recorder: writes the catch, fires nothing. The loot handler batches many of
-- these into ONE refresh per loot window; the public seam below keeps the old behavior.
-- Returns true when the catch was actually recorded.
local function recordCatchNoRefresh(itemID, count, name, quality, link)
  if not itemID then return end
  local key = writeKey()
  if not key then return end
  count = count or 1
  local zone, sub, mapID = currentZoneSub()
  local life = lifetimeOf(key)
  if life then recordInto(life, zone, sub, itemID, count, name, quality, link, mapID) end
  recordInto(sessionOf(key), zone, sub, itemID, count, name, quality, link, mapID)
  return true
end

function ns.RecordCatch(itemID, count, name, quality, link)
  recordCatchNoRefresh(itemID, count, name, quality, link)
  ns.FireRefresh()
end

-- Read every item slot of a fishing loot window into the tracker and, when the autoLoot
-- setting is on, grab the loot too. Gated to fishing so mob / chest / herb loot is never
-- read or looted.
--
-- Runs at LOOT_READY first -- it fires BEFORE the loot window shows, ahead of external
-- fast-loot addons (which loot at LOOT_READY and can finish before LOOT_OPENED ever
-- fires) -- with LOOT_OPENED as the fallback. A once-per-window flag (cleared at
-- LOOT_CLOSED, and on the next fishing cast in case LOOT_CLOSED was ever missed) makes
-- the two registrations process each window exactly once. The flag is NOT set when the
-- fishing gate fails, so the fallback event can still record if the gate turns true.
--
-- We iterate in REVERSE because LootSlot() re-indexes the loot list (a forward loop would
-- skip slots), and we read each slot's info BEFORE looting it (a looted slot's link/info
-- clears). When the client itself is auto-looting (the event's autoLoot payload), we
-- record but skip our own LootSlot pass -- the client is already grabbing every slot.
-- All slots are recorded refresh-free, then ONE refresh repaints the UI.
--
-- Looting is an insecure-callable action here -- the bobber click is the player's
-- hardware event -- so no secure button is needed.
local lootProcessed = false

-- The player's last channel that was NOT recognized as Fishing: its spell ID, and when
-- it ended (nil while it runs). The event handler keeps both, and a recognized cast
-- clears them. Fishing loot that follows such a channel means the game has a fishing
-- spell this addon doesn't know, as the Oceanic Vortex's once was: the catch is
-- recorded all the same, the cast was never counted, and one line per login says so.
local otherChannel, otherChannelStop
local unknownSpellReported = false

local function reportUnknownSpell()
  if unknownSpellReported or not otherChannel then return end
  -- The same second the loot gate allows a recognized channel.
  if otherChannelStop and GetTime() - otherChannelStop > 1.0 then return end
  unknownSpellReported = true
  ns.Say(ns.L.CHAT_UNKNOWN_FISHING_SPELL:format(spellNameByID(otherChannel) or UNKNOWN, otherChannel))
end

local function processLoot(nativeAutoLoot)
  if lootProcessed then return end
  -- IsFishingLoot() is the primary gate; the channel-state heuristic stays as a
  -- fallback (and covers loot arriving within ~1s of the channel ending).
  local castKnown = ns.fishingActive or (ns.lastFishing and GetTime() - ns.lastFishing <= 1.0)
  if not (IsFishingLoot() or castKnown) then return end
  lootProcessed = true
  local s = ns.GetSettings and ns.GetSettings()
  -- autoLoot default-on; nil settings => default behavior. Skip our pass when the client
  -- is natively auto-looting, so the slots aren't requested twice.
  local doLoot = ((not s) or s.autoLoot ~= false) and not nativeAutoLoot
  -- Catch alerts: same live-read discipline as autoLoot. Only successfully RECORDED
  -- slots can alert (so the fishing gate and untracked slots are excluded for free),
  -- merged by itemID, ONE FireCatchAlert per window -- one sound, however many slots.
  local alertsOn = (not s) or s.catchAlerts ~= false
  -- Dev override (/ft alertall): threshold drops to zero so EVERY recorded catch
  -- alerts -- the full record->gate->notifier->delivery path without waiting for a
  -- rare. Lives on ns, never in settings, so it cannot survive a logout or /reload.
  -- It does not bypass the catchAlerts enable gate above.
  local alertMinQ = ns.alertAllCatches and 0
    or (((s and s.alertQuality) == "epic") and 4 or 3)
  -- Value alerts: the second, independent alert path (rare-quality != valuable) --
  -- fires on a catch whose UNIT market price meets the alertValueGold threshold,
  -- whatever its quality. Opt-in (default off) and inert only without Auctionator
  -- itself (the options tooltip's claim) -- deliberately NOT gated by the
  -- auctionatorPrices display setting (the overlay and the alert are separate
  -- features; a player who hides the price column keeps the jackpot ping) and NOT by
  -- catchAlerts (that checkbox is quality-specific). /ft alertall drops only the
  -- quality threshold above, never this one.
  local valueOn = (s and s.valueAlerts) and auctionatorPresent() or false
  local minValueCopper = valueOn and ((s.alertValueGold or 100) * 10000) or nil
  local priceCache = valueOn and {} or nil  -- per-window; false = "no price" sentinel
  local alerts, alertByID
  local n = GetNumLootItems()
  local recorded = 0
  for i = n, 1, -1 do
    local link = GetLootSlotLink(i)  -- nil for money slots
    if link then
      local _, name, quantity, _, quality = GetLootSlotInfo(i)
      -- C_Item namespace (present since 10.2.6): the legacy global GetItemInfoInstant was
      -- removed in 12.1.5 with the deprecation shims. nil for currency -> not tracked.
      local itemID = C_Item.GetItemInfoInstant(link)
      if itemID and recordCatchNoRefresh(itemID, quantity or 1, name, quality, link) then
        recorded = recorded + 1
        -- Read before the slot is looted, so the journal still holds the fish's score
        -- from before this catch.
        if ns.NoteScoreCatch then ns.NoteScoreCatch(itemID, name, link, quality) end
        local unit
        if valueOn then
          unit = priceCache[itemID]
          if unit == nil then unit = ns.GetItemPrice(itemID) or false; priceCache[itemID] = unit end
        end
        local valueHit = unit and unit ~= false and unit >= minValueCopper
        if (alertsOn and (quality or 0) >= alertMinQ) or valueHit then
          if not alerts then alerts, alertByID = {}, {} end
          local a = alertByID[itemID]
          if not a then
            a = { itemID = itemID, name = name, link = link, quality = quality, count = 0 }
            alertByID[itemID] = a
            alerts[#alerts + 1] = a
          end
          a.count = a.count + (quantity or 1)
          -- Recompute from the merged count (never increment): value == unit x count
          -- stays exact however same-item slots interleave with the quality path.
          if valueHit then a.value = unit * a.count end
        end
      end
    end
    if doLoot then LootSlot(i) end  -- grabs item, money, and currency slots alike
  end
  if recorded > 0 then ns.FireRefresh() end
  if alerts then ns.FireCatchAlert(alerts) end  -- record first, announce second
  -- Only the game's own word let this window in: no cast of ours stands behind it.
  if not castKnown then reportUnknownSpell() end
end

-- ---------------------------------------------------------------------------
-- DB init + events
-- ---------------------------------------------------------------------------
local function migrate(db)
  if db.version == nil then db.version = DB_VERSION end
  -- Future migrations preserve the catch history (never reset):
  -- while db.version < DB_VERSION do ... db.version = db.version + 1 end
end

-- Restore the persisted session snapshot for the current character (linked by
-- reference in sessionOf; survives /reload). The uptime-based lastCastAt can't cross
-- a reload -- it is dropped, and the next cast (and the live elapsed tail) measure
-- the gap off lastCastEpoch instead. The end-rule judges the reload gap right here
-- where it already can (the idle half, so a week-old session doesn't greet the
-- player at login); the zone half can't be known yet, so those modes restore and
-- decide at the next cast. The snapshot is DISPOSABLE data: malformed shapes are
-- discarded, never migrated -- unlike the catch history.
local function restoreSession(key)
  local db = ns.db
  local c = db and db.chars and db.chars[key]
  local snap = c and c.session
  if type(snap) ~= "table" or type(snap.zones) ~= "table" then
    if c and snap ~= nil then c.session = nil end
    return
  end
  snap.casts = type(snap.casts) == "number" and snap.casts or 0
  snap.activeTime = type(snap.activeTime) == "number" and snap.activeTime or 0
  if type(snap.lastCastEpoch) ~= "number" then snap.lastCastEpoch = nil end
  if type(snap.lastCastZone) ~= "string" then snap.lastCastZone = nil end
  -- Score gains: numbers keyed by item ID, or they are dropped.
  if type(snap.scoreGain) ~= "table" then
    snap.scoreGain = nil
  else
    for itemID, gain in pairs(snap.scoreGain) do
      if type(itemID) ~= "number" or type(gain) ~= "number" then snap.scoreGain[itemID] = nil end
    end
  end
  -- Skill gain: a number of points above zero, or it is dropped.
  if type(snap.skillGain) ~= "number" or snap.skillGain <= 0 then snap.skillGain = nil end
  -- The lure: the second it is due to end, and the mark that it is gone, or neither.
  if type(snap.lureEnd) ~= "number" then snap.lureEnd = nil end
  if snap.lureGone ~= true then snap.lureGone = nil end
  snap.lastCastAt = nil
  local gap
  if snap.lastCastEpoch then gap = time() - snap.lastCastEpoch end
  if sessionEnded(gap, nil) then
    retireSession(key, snap)
    c.session = nil  -- the break outlived the session; a fresh one starts at the next cast
    return
  end
  realSession[key] = snap
end

-- Runs once per login for each key ns.CharKey() hands out, as soon as the saved data is
-- there: it restores that key's session snapshot. The restore follows the key and not a
-- login event, so however late a key becomes known, no cast can start a fresh bucket
-- over a saved session.
--
-- On Forever a settled full name first takes over an entry filed under the first name
-- alone: the same character, written at a login that reported no surname. Only on
-- proof -- the entry carries this player's GUID (writeKey) and no full-name entry exists
-- yet. Without it the two stay apart: "Bob" and "Bob Smith" can be two characters, and
-- a history merged by mistake could not be taken apart again.
function prepareKey(key)
  local db = ns.db
  if not db then return end  -- before ADDON_LOADED: the next call tries again
  keyReady[key] = true
  local first = IS_FOREVER and key == charKey and key:match("^(%S+) ")
  if first then
    local chars = db.chars
    local old = chars and chars[first]
    local guid = UnitGUID("player")
    if type(old) == "table" and chars[key] == nil
        and guid ~= nil and not isSecret(guid) and old.guid == guid then
      chars[key], chars[first] = old, nil
      old.guid = nil
    end
    -- A session restored for the first-name guess is not live under that key any more:
    -- it has moved with its entry (and is restored under the full name just below), or
    -- it belongs to another character.
    realSession[first] = nil
  end
  restoreSession(key)
end

local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("ZONE_CHANGED")
f:RegisterEvent("ZONE_CHANGED_NEW_AREA")
f:RegisterEvent("ZONE_CHANGED_INDOORS")
f:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
f:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
f:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")  -- dev diagnostic (/ft castdebug) only
f:RegisterEvent("UNIT_SPELLCAST_FAILED")     -- dev diagnostic (/ft castdebug) only
f:RegisterEvent("LOOT_READY")   -- primary catch signal: fires before the window shows
f:RegisterEvent("LOOT_OPENED")  -- fallback if LOOT_READY didn't fire for this window
f:RegisterEvent("LOOT_CLOSED")  -- clears the once-per-window guard
f:SetScript("OnEvent", function(_, event, arg1, _, arg3)  -- arg3 = spellID (spellcast events)
  if event == "ADDON_LOADED" then
    if arg1 == addonName then
      FishTipsDB = FishTipsDB or {}  -- only writes the global when nil (a fresh install can't be a downgrade)
      local db = FishTipsDB
      if type(db.version) == "number" and db.version > DB_VERSION then
        -- SavedVariables written by a NEWER addon version. Reading -- and above all
        -- re-saving -- a schema this build doesn't understand could corrupt real catch
        -- history, so the persisted table is left completely untouched (zero writes; it
        -- re-serializes as-is at logout) and this session runs on a throwaway in-memory
        -- store: tracking and settings work, but none of it persists.
        print("|cffffd36eFish & Tips|r: " .. ns.L.CHAT_NEWER_DATA:format(db.version, DB_VERSION))
        db = { version = DB_VERSION, chars = {} }
      else
        migrate(db)
        db.chars = db.chars or {}
        db.addonVersion = C_AddOns.GetAddOnMetadata(addonName, "Version")
      end
      ns.db = db
      if ns.InitSettings then ns.InitSettings(db) end
    end
  elseif event == "PLAYER_LOGIN" then
    ns.CharKey()  -- the first moment the key can be known; resolving it restores the session
  elseif event == "PLAYER_ENTERING_WORLD" then
    enteredWorld = true
    ns.CharKey()  -- a key that wasn't known at login gets its chance here
    ns.FireRefresh()
  elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
    if arg1 == "player" then
      if ns.castDebug then  -- logs the REAL fishing spellID (manual cast) + whether we matched it
        print(("|cffffd36eFish & Tips|r: CHANNEL_START id=%s name=%s match=%s"):format(
          tostring(arg3), tostring(spellNameByID(arg3)), tostring(isFishingSpell(arg3))))
      end
      otherChannel, otherChannelStop = nil, nil  -- whatever channel came before is over
      if isFishingSpell(arg3) then  -- arg3 = spellID
        ns.fishingActive = true
        ns.lastFishing = GetTime()
        lootProcessed = false  -- a new cast: any previous loot window is over, even if LOOT_CLOSED was missed
        cancelPauseTimer()     -- fishing resumed; a pending pause no longer applies
        -- Before the cast is recorded: that is where a session can end, and a skill
        -- point from the last catch belongs to the session it was earned in.
        if ns.NoteSkillCast then ns.NoteSkillCast() end
        local isNew, resumed = ns.RecordCast()
        -- After it: a lure belongs to the session the cast is in, and a cast that starts
        -- or resumes fishing is when a missing lure is worth a reminder.
        if ns.NoteLureCast then ns.NoteLureCast(isNew, resumed) end
        ns.FireFishingStart()
      elseif not isSecret(arg3) and arg3 ~= nil then
        -- Some other channel: kept in case fishing loot follows it (reportUnknownSpell).
        -- A spell ID the client marks secret is treated as absent.
        otherChannel = arg3
      end
    end
  elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
    if arg1 == "player" then
      if isFishingSpell(arg3) then
        ns.fishingActive = false
        ns.lastFishing = GetTime()
        armPauseTimer()  -- fires the session-pause notifier if no new cast lands within the grace
      elseif otherChannel ~= nil and not isSecret(arg3) and arg3 == otherChannel then
        otherChannelStop = GetTime()
      end
    end
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" or event == "UNIT_SPELLCAST_FAILED" then
    if arg1 == "player" and ns.castDebug then  -- dev probe: did our cast even reach the server?
      print(("|cffffd36eFish & Tips|r: %s id=%s name=%s"):format(
        event, tostring(arg3), tostring(spellNameByID(arg3))))
    end
  elseif event == "LOOT_READY" or event == "LOOT_OPENED" then
    processLoot(arg1)  -- arg1 = the client's native-autoloot flag for both events
  elseif event == "LOOT_CLOSED" then
    lootProcessed = false
  else
    ns.FireRefresh()
  end
end)
