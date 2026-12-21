-- tests/run_tests.lua -- LuaJIT test harness for everything but the window: the data
-- layer, Settings.lua and Casting.lua.
-- Runs the REAL addon files against the stubbed WoW API in tests/wow_stubs.lua and
-- asserts the design invariants (DESIGN.md). Anything these stubs can't model
-- (rendering, whether a binding really casts, taint) belongs on the in-game checklist
-- instead.
--
--   luajit tests/run_tests.lua
--
-- Each test loads a fresh addon world via loadAddon(), so tests are independent.

local here = (arg and arg[0] or ""):match("^(.*[/\\])") or ""
local root = here .. "../"
local stubs = dofile(here .. "wow_stubs.lua")
local localeTools = dofile(here .. "locale_tools.lua")

local realPrint = print  -- stubs.install() replaces _G.print; keep the real one for results

-- ---------------------------------------------------------------------------
-- Tiny framework
-- ---------------------------------------------------------------------------
local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

local function fail(msg) error(msg or "assertion failed", 3) end

local function assertTrue(v, msg)
  if not v then fail((msg or "expected truthy") .. " (got " .. tostring(v) .. ")") end
end

local function assertEq(got, want, msg)
  if got ~= want then
    fail((msg and msg .. ": " or "") .. "expected " .. tostring(want) .. ", got " .. tostring(got))
  end
end

local function deepEqual(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do
    if not deepEqual(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

local function deepCopy(t)
  if type(t) ~= "table" then return t end
  local out = {}
  for k, v in pairs(t) do out[k] = deepCopy(v) end
  return out
end

-- ---------------------------------------------------------------------------
-- Addon loader -- a fresh world per call. Loads the real files with the WoW
-- addon vararg injected (file chunks receive addonName, ns).
-- ---------------------------------------------------------------------------
-- The load list is read from the TOC itself, so the suite boots the files -- in the
-- order -- the game client would (a translation added to the TOC is loaded here too).
-- UI.lua is in-game-only (frames and rendering) and is skipped.
local IN_GAME_ONLY = { ["UI.lua"] = true }
local ADDON_FILES = {}
for _, file in ipairs(localeTools.tocFiles(root)) do
  if not IN_GAME_ONLY[file] then ADDON_FILES[#ADDON_FILES + 1] = file end
end

-- opts.locale(ns) runs once Locale.lua and the Locales/ files have loaded and BEFORE any
-- other file does -- the place to register a stand-in translation, exactly where a real
-- Locales/xxXX.lua would sit.
local function loadAddon(opts)
  opts = opts or {}
  stubs.install()
  if opts.setup then opts.setup(stubs) end
  _G.FishTipsDB = opts.db
  local ns = {}
  local localeHookRan = false
  for _, file in ipairs(ADDON_FILES) do
    if opts.locale and not localeHookRan and file ~= "Locale.lua" and not file:find("^Locales/") then
      localeHookRan = true
      opts.locale(ns)
    end
    assert(loadfile(root .. file))("FishTips", ns)
  end
  stubs.fire("ADDON_LOADED", "FishTips")
  if not opts.noLogin then stubs.fire("PLAYER_LOGIN") end
  return ns, stubs
end

-- Seed helper: one character's lifetime bucket with a single zone/sub of items.
local function lifeWith(casts, zone, sub, items)
  return { lifetime = { casts = casts, zones = { [zone] = { subs = { [sub] = { items = items } } } } } }
end

-- ---------------------------------------------------------------------------
-- Invariant tests (the DESIGN.md guarantees)
-- ---------------------------------------------------------------------------

test("account_rollup_sums_chars", function()
  local ns = loadAddon({ db = { version = 1, chars = {
    ["Alpha-RealmA"] = lifeWith(10, "Zone1", "SubA", { [111] = { count = 5, quality = 1, name = "FishA" } }),
    ["Beta-RealmB"]  = lifeWith(3,  "Zone1", "SubA", { [111] = { count = 2, quality = 1, name = "FishA" } }),
  } } })
  local a = ns.GetTotals("Alpha-RealmA", "lifetime")
  local b = ns.GetTotals("Beta-RealmB", "lifetime")
  local acc = ns.GetTotals("account", "lifetime")
  assertEq(acc.casts, a.casts + b.casts, "account casts = sum")
  assertEq(acc.catches, a.catches + b.catches, "account catches = sum")
  assertEq(acc.casts, 13)
  assertEq(acc.catches, 7)
  -- Account view merges the same itemID across characters.
  local items = ns.GetLocationItems("account", "lifetime", "Zone1", "SubA")
  assertEq(#items, 1, "same fish merges across chars")
  assertEq(items[1].count, 7)
end)

test("cross_realm_same_name_distinct", function()
  local ns = loadAddon({ db = { version = 1, chars = {
    ["Fisher-RealmA"] = lifeWith(1, "Zone1", "SubA", { [111] = { count = 5, quality = 1 } }),
    ["Fisher-RealmB"] = lifeWith(2, "Zone1", "SubA", { [111] = { count = 9, quality = 1 } }),
  } } })
  local seen = {}
  for _, sc in ipairs(ns.GetScopes()) do seen[sc.key] = true end
  assertTrue(seen["Fisher-RealmA"], "RealmA char in scopes")
  assertTrue(seen["Fisher-RealmB"], "RealmB char in scopes")
  assertEq(ns.GetTotals("Fisher-RealmA", "lifetime").catches, 5)
  assertEq(ns.GetTotals("Fisher-RealmB", "lifetime").catches, 9)
  assertEq(ns.GetTotals("account", "lifetime").catches, 14, "account sums both realms")
end)

test("include_junk_filter_consistent", function()
  local key = "Tester-TestRealm"  -- matches the stub identity => the current character
  local ns = loadAddon({ db = { version = 1, chars = {
    [key] = lifeWith(0, "Zone1", "SubA", {
      [111] = { count = 6, quality = 1, name = "FishA" },
      [222] = { count = 4, quality = 0, name = "Junk" },
    }),
  } } })
  ns.GetSettings().includeJunk = false
  assertEq(ns.GetTotals(key, "lifetime").catches, 6, "totals drop junk")
  assertEq(ns.GetZoneTotals(key, "lifetime")[1].catches, 6, "zone chart drops junk")
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(#items, 1, "list drops junk")
  assertEq(items[1].itemID, 111)
  ns.GetSettings().includeJunk = true
  assertEq(ns.GetTotals(key, "lifetime").catches, 10, "junk still recorded while hidden")
  assertEq(#ns.GetLocationItems(key, "lifetime", "Zone1", "SubA"), 2)
end)

test("list_icons_setting_sanitized", function()
  local ns = loadAddon({ db = { version = 1, chars = {}, settings = { listIcons = "garbage" } } })
  assertEq(ns.GetSettings().listIcons, true, "type garbage falls back to the default")
  local ns2 = loadAddon({ db = { version = 1, chars = {}, settings = { listIcons = false } } })
  assertEq(ns2.GetSettings().listIcons, false, "persisted false survives the == nil fill")
end)

test("alert_settings_sanitized", function()
  local ns = loadAddon({ db = { version = 1, chars = {}, settings = {
    catchAlerts = "garbage", alertQuality = "legendary",
  } } })
  assertEq(ns.GetSettings().catchAlerts, true, "type garbage falls back to the default")
  assertEq(ns.GetSettings().alertQuality, "rare", "unknown threshold clamps to rare")
  local ns2 = loadAddon({ db = { version = 1, chars = {}, settings = {
    catchAlerts = false, alertQuality = "epic",
  } } })
  assertEq(ns2.GetSettings().catchAlerts, false, "persisted false survives the == nil fill")
  assertEq(ns2.GetSettings().alertQuality, "epic", "persisted epic survives the clamp")
end)

test("migrate_stamps_fresh_db", function()
  local ns = loadAddon({})
  assertEq(_G.FishTipsDB.version, 1, "DB version stamped")
  assertEq(_G.FishTipsDB.addonVersion, "test", "addonVersion stamped from TOC")
  assertEq(type(_G.FishTipsDB.chars), "table", "chars table created")
  assertTrue(ns.GetSettings() ~= nil, "settings initialized")
end)

test("session_reset_keeps_lifetime", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131476)
  S.setLoot({ { itemID = 111, name = "FishA", quantity = 3, quality = 1 } })
  S.fire("LOOT_OPENED", false)
  assertEq(ns.GetTotals(key, "session").casts, 1, "cast counted")
  assertEq(ns.GetTotals(key, "session").catches, 3, "catch recorded in session")
  assertEq(ns.GetTotals(key, "lifetime").catches, 3, "catch recorded in lifetime")
  ns.ResetSession()
  assertEq(ns.GetTotals(key, "session").catches, 0, "session cleared")
  assertEq(ns.GetTotals(key, "session").casts, 0, "session casts cleared")
  assertEq(ns.GetTotals(key, "lifetime").catches, 3, "lifetime survives reset")
end)

test("locale_lookup_reads_the_table_at_call_time", function()
  local ns = loadAddon({})
  assertEq(ns.L.SCOPE_WARBAND, "Warband", "the base locale supplies the text")
  ns.locales.enUS.SCOPE_WARBAND = "Kriegsmeute"
  local scopes = ns.GetScopes()
  assertEq(scopes[#scopes].name, "Kriegsmeute", "seams read ns.L at call time")
end)

test("fishing_name_resolver_never_caches_fallback", function()
  local ns, S = loadAddon({ setup = function(st) st.spellNames = {} end })
  assertEq(ns.FishingSpellName(), "Fishing", "fallback returned while lookups fail")
  S.spellNames = { [7620] = "P\195\170che" }
  assertEq(ns.FishingSpellName(), "P\195\170che", "a later successful lookup wins (fallback was never cached)")
  S.spellNames = {}
  assertEq(ns.FishingSpellName(), "P\195\170che", "successful lookup memoized")
end)

test("fishing_name_resolver_reads_c_spell_only", function()
  -- The legacy global GetSpellInfo is gone on every 12.x client (it went with the 11.x
  -- spell shims), so the resolver has no fallback to it and a reintroduced one could not hide
  -- behind the stubs. The name must come through C_Spell.GetSpellName alone.
  local ns = loadAddon({ setup = function(st) st.spellNames = { [7620] = "Angeln" } end })
  assertEq(_G.GetSpellInfo, nil, "stubs model the client: no legacy global")
  assertEq(ns.FishingSpellName(), "Angeln", "resolved through C_Spell.GetSpellName")
end)

test("downgrade_guard_leaves_db_untouched", function()
  -- SavedVariables stamped by a hypothetical future version, with fields this build
  -- doesn't know. The guard must not write a single byte to it.
  local db = {
    version = 99,
    futureField = { shape = { 1, 2, 3 } },
    chars = { ["Alpha-RealmA"] = { lifetime = { casts = 5, zones = {} }, futureBit = true } },
    settings = { includeJunk = false },
  }
  local snapshot = deepCopy(db)
  local ns, S = loadAddon({ db = db })
  assertTrue(deepEqual(_G.FishTipsDB, snapshot), "persisted table untouched at load")
  assertTrue(ns.db ~= _G.FishTipsDB, "session runs on a throwaway store")
  -- Tracking still works this session -- on the throwaway.
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131476)
  S.setLoot({ { itemID = 111, quantity = 2 } })
  S.fire("LOOT_READY", false)
  assertEq(ns.GetTotals(ns.CharKey(), "lifetime").catches, 2, "throwaway store tracks")
  -- Nothing seen could be remembered, so no option is marked new.
  for _, c in ipairs(S.panel.controls) do
    assertEq(c:IsNewTagShown(), false, c.key .. " carries no NEW label")
    c:MarkSettingAsSeen()
  end
  assertTrue(deepEqual(_G.FishTipsDB, snapshot), "still untouched after cast + catch")
  local warnings = 0
  for _, line in ipairs(S.printed) do
    if line:find("newer version", 1, true) then warnings = warnings + 1 end
  end
  assertEq(warnings, 1, "exactly one warning printed")
end)

test("current_version_still_migrates", function()
  loadAddon({ db = { version = 1, chars = {} } })
  assertEq(_G.FishTipsDB.version, 1, "version kept")
  assertEq(_G.FishTipsDB.addonVersion, "test", "addonVersion restamped on the normal path")
end)

-- ---------------------------------------------------------------------------
-- Loot pipeline (LOOT_READY-first, once-per-window, batched refresh)
-- ---------------------------------------------------------------------------

-- Shorthand: fresh world + a fishing channel started (sets fishingActive).
local function loadFishing(opts)
  local ns, S = loadAddon(opts)
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131476)
  return ns, S
end

test("loot_once_per_window", function()
  -- Native autoloot ON so our LootSlot pass is skipped and the slots persist across
  -- events -- without the guard, three deliveries would triple-count.
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({
    { itemID = 111, quantity = 2 },
    { itemID = 222, quantity = 1 },
    { itemID = 333, quantity = 4 },
  })
  S.fire("LOOT_READY", true)
  S.fire("LOOT_READY", true)   -- the known re-fire quirk
  S.fire("LOOT_OPENED", true)  -- the normal follow-up event
  assertEq(ns.GetTotals(key, "session").catches, 7, "each slot counted exactly once")
end)

test("records_at_loot_ready_alone", function()
  -- Fast-loot scenario: LOOT_OPENED never fires; LOOT_READY must both record and loot.
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, quantity = 2 }, { itemID = 222, quantity = 3 } })
  S.fire("LOOT_READY", false)
  assertEq(ns.GetTotals(key, "session").catches, 5, "recorded at LOOT_READY")
  assertEq(S.lootSlotCalls, 2, "our pass looted every slot")
  assertEq(#S.lootSlots, 0, "reverse loop cleared the re-indexing list")
end)

test("loot_reader_resolves_items_through_c_item", function()
  -- 12.1.5 removed the item deprecation shims, and with them the legacy global
  -- GetItemInfoInstant the reader used to turn a loot link into an itemID. The stubs model
  -- that client (no legacy global, C_Item only): a window must still record AND loot --
  -- i.e. the reader reads C_Item.GetItemInfoInstant (present since 10.2.6). A nil call
  -- here would end every window before either.
  local ns, S = loadFishing()
  local key = ns.CharKey()
  assertEq(_G.GetItemInfoInstant, nil, "stubs model the client: no legacy global")
  S.setLoot({ { itemID = 111, quantity = 1, name = "FishA", quality = 1 } })
  S.fire("LOOT_READY", false)
  assertEq(ns.GetTotals(key, "session").catches, 1, "catch recorded through C_Item")
  assertEq(S.lootSlotCalls, 1, "and the slot was looted")
end)

test("item_rows_carry_link_for_ui", function()
  -- The UI's tooltip/shift-click read row.link (nil tolerated -- demo/legacy records);
  -- the icon reads row.itemID. Assert the seams carry the full row shape.
  local ns, S = loadFishing({ db = { version = 1, chars = {
    ["Tester-TestRealm"] = lifeWith(0, "Zone1", "SubA", {
      [999] = { count = 3, quality = 1, name = "OldFish" },  -- pre-link-capture record
    }),
  } } })
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, name = "FishA", quantity = 2, quality = 3 } })
  S.fire("LOOT_READY", false)
  local rows = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  local byId = {}
  for _, r in ipairs(rows) do byId[r.itemID] = r end
  assertEq(byId[111].link, "item:111", "live catches carry the stored link")
  assertEq(byId[111].quality, 3, "quality survives the seam")
  assertEq(byId[111].name, "FishA", "name survives the seam")
  assertEq(byId[999].link, nil, "legacy record renders with no link")
  assertEq(byId[999].name, "OldFish", "legacy record keeps its name")
  local sess = ns.GetSessionItems(key)
  assertEq(sess[1].itemID, 111)
  assertEq(sess[1].link, "item:111", "session rows carry the link too")
end)

test("mixed_quality_window_stores_all_qualities", function()
  -- The catch-alert threshold and the "New!" marker read quality straight off the
  -- store; pin that a mixed window writes every slot's quality faithfully, once.
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({
    { itemID = 100, name = "Gray",   quantity = 1, quality = 0 },
    { itemID = 101, name = "White",  quantity = 2, quality = 1 },
    { itemID = 103, name = "Blue",   quantity = 1, quality = 3 },
    { itemID = 104, name = "Purple", quantity = 1, quality = 4 },
  })
  S.fire("LOOT_READY", false)
  for _, bucket in ipairs({ "lifetime", "session" }) do
    local items = _G.FishTipsDB.chars[key][bucket].zones[S.zone].subs[S.sub].items
    assertEq(items[100].quality, 0, bucket .. " stores poor quality")
    assertEq(items[101].quality, 1, bucket .. " stores common quality")
    assertEq(items[103].quality, 3, bucket .. " stores rare quality")
    assertEq(items[104].quality, 4, bucket .. " stores epic quality")
  end
  assertEq(ns.GetTotals(key, "session").catches, 5, "every slot recorded exactly once")
end)

test("empty_window_fires_no_refresh", function()
  -- A window with nothing recordable (money only) must not repaint the UI --
  -- pins the recorded > 0 conditional that the catch-alert fire sits beside.
  local ns, S = loadFishing()
  local refreshes = 0
  ns.RegisterRefresh(function() refreshes = refreshes + 1 end)
  S.setLoot({ { link = false }, { link = false } })  -- two money slots
  S.fire("LOOT_READY", false)
  assertEq(refreshes, 0, "no refresh for a window with nothing recorded")
  assertEq(S.lootSlotCalls, 2, "money slots still looted")
end)

test("alert_fires_once_per_window_with_payload", function()
  -- Native autoloot ON so the slots persist across the re-fired events -- without the
  -- once-per-window guard covering alerts, three deliveries would mean three sounds.
  local ns, S = loadFishing()
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  S.setLoot({
    { itemID = 111, name = "BlueFish", quantity = 2, quality = 3 },
    { itemID = 222, name = "GrayJunk", quantity = 1, quality = 0 },
  })
  S.fire("LOOT_READY", true)
  S.fire("LOOT_READY", true)
  S.fire("LOOT_OPENED", true)
  assertEq(fires, 1, "one alert per window across re-fired events")
  assertEq(#last, 1, "only the rare slot qualifies")
  assertEq(last[1].itemID, 111)
  assertEq(last[1].name, "BlueFish", "payload carries the name")
  assertEq(last[1].link, "item:111", "payload carries the link")
  assertEq(last[1].quality, 3, "payload carries the quality")
  assertEq(last[1].count, 2, "payload carries the quantity")
end)

test("two_rares_one_window_single_fire", function()
  local ns, S = loadFishing()
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  S.setLoot({
    { itemID = 111, quantity = 1, quality = 3 },
    { itemID = 222, quantity = 1, quality = 4 },
  })
  S.fire("LOOT_READY", false)
  assertEq(fires, 1, "two alert-worthy items, still one fire (one sound)")
  assertEq(#last, 2, "both items in the payload")
  S.fire("LOOT_CLOSED")
  -- Two slots of the SAME rare merge into one payload entry with the summed count.
  S.setLoot({
    { itemID = 333, quantity = 1, quality = 3 },
    { itemID = 333, quantity = 2, quality = 3 },
  })
  S.fire("LOOT_READY", false)
  assertEq(fires, 2)
  assertEq(#last, 1, "same itemID merged")
  assertEq(last[1].count, 3, "counts summed across slots")
end)

test("below_threshold_no_alert", function()
  local ns, S = loadFishing()
  local fires = 0
  ns.RegisterCatchAlert(function() fires = fires + 1 end)
  S.setLoot({
    { itemID = 111, quantity = 1, quality = 1 },
    { itemID = 222, quantity = 1, quality = 2 },
  })
  S.fire("LOOT_READY", false)
  assertEq(fires, 0, "common/uncommon catches never alert at the rare threshold")
end)

test("alerts_off_no_fire_still_records", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  ns.GetSettings().catchAlerts = false
  local fires = 0
  ns.RegisterCatchAlert(function() fires = fires + 1 end)
  S.setLoot({ { itemID = 111, quantity = 1, quality = 4 } })
  S.fire("LOOT_READY", false)
  assertEq(fires, 0, "setting off silences the notifier")
  assertEq(ns.GetTotals(key, "session").catches, 1, "tracking unaffected")
end)

test("epic_threshold_filters_rares", function()
  local ns, S = loadFishing()
  ns.GetSettings().alertQuality = "epic"
  local fires = 0
  ns.RegisterCatchAlert(function() fires = fires + 1 end)
  S.setLoot({ { itemID = 111, quantity = 1, quality = 3 } })
  S.fire("LOOT_READY", false)
  assertEq(fires, 0, "rare stays silent at the epic threshold")
  S.fire("LOOT_CLOSED")
  S.setLoot({ { itemID = 222, quantity = 1, quality = 4 } })
  S.fire("LOOT_READY", false)
  assertEq(fires, 1, "epic alerts at the epic threshold")
end)

test("alertall_override_alerts_on_common_catches", function()
  -- Dev override (/ft alertall): every recorded catch alerts, via an ns flag that is
  -- never a setting -- so it cannot be persisted and clears at the next login/reload.
  local ns, S = loadFishing()
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  _G.SlashCmdList["FISHTIPS"]("alertall on")
  S.setLoot({ { itemID = 111, quantity = 1, quality = 1 } })
  S.fire("LOOT_READY", false)
  assertEq(fires, 1, "a common catch alerts under the override")
  assertEq(last[1].quality, 1, "payload carries the real quality")
  assertEq(ns.GetSettings().alertAllCatches, nil, "override never lands in saved settings")
  S.fire("LOOT_CLOSED")
  ns.GetSettings().catchAlerts = false
  S.setLoot({ { itemID = 222, quantity = 1, quality = 1 } })
  S.fire("LOOT_READY", false)
  assertEq(fires, 1, "the override does not bypass the enable gate")
  _G.SlashCmdList["FISHTIPS"]("alertall off")
  assertEq(ns.alertAllCatches, false, "slash toggles the flag off")
end)

test("non_fishing_loot_no_alert", function()
  local ns, S = loadAddon({})  -- no channel, IsFishingLoot stays false
  local fires = 0
  ns.RegisterCatchAlert(function() fires = fires + 1 end)
  S.setLoot({ { itemID = 111, quantity = 1, quality = 4 } })
  S.fire("LOOT_READY", false)
  S.fire("LOOT_OPENED", false)
  assertEq(fires, 0, "an epic mob/chest drop never alerts (not recorded, so not alerted)")
end)

test("opened_fallback_when_ready_missing", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, quantity = 3 } })
  S.fire("LOOT_OPENED", false)
  assertEq(ns.GetTotals(key, "session").catches, 3, "LOOT_OPENED fallback records")
end)

test("native_autoloot_records_without_lootslot", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, quantity = 2 } })
  S.fire("LOOT_READY", true)  -- client is natively auto-looting
  assertEq(ns.GetTotals(key, "session").catches, 2, "still recorded")
  assertEq(S.lootSlotCalls, 0, "no double LootSlot requests")
end)

test("one_refresh_per_window", function()
  local ns, S = loadFishing()
  local refreshes = 0
  ns.RegisterRefresh(function() refreshes = refreshes + 1 end)  -- after the cast's refresh
  S.setLoot({ { itemID = 111 }, { itemID = 222 }, { itemID = 333 } })
  S.fire("LOOT_READY", true)
  S.fire("LOOT_READY", true)
  S.fire("LOOT_OPENED", true)
  assertEq(refreshes, 1, "one refresh per window, not per slot or per event")
end)

test("loot_closed_resets_guard", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_READY", true)
  S.fire("LOOT_CLOSED")
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_READY", true)
  assertEq(ns.GetTotals(key, "session").catches, 2, "second window recorded after LOOT_CLOSED")
end)

test("new_cast_resets_guard", function()
  -- Belt-and-suspenders: if LOOT_CLOSED is ever missed, the next fishing cast unsticks it.
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_READY", true)
  -- no LOOT_CLOSED
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131476)
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_READY", true)
  assertEq(ns.GetTotals(key, "session").catches, 2, "next cast cleared a stuck guard")
end)

test("non_fishing_loot_ignored", function()
  local ns, S = loadAddon({})  -- no channel, IsFishingLoot stays false
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, quantity = 5 } })
  S.fire("LOOT_READY", false)
  S.fire("LOOT_OPENED", false)
  assertEq(ns.GetTotals(key, "session").catches, 0, "mob/chest loot never recorded")
  assertEq(S.lootSlotCalls, 0, "mob/chest loot never auto-looted")
end)

test("isfishingloot_gate_alone", function()
  -- Laggy realm: the channel ended long ago (heuristic stale), but IsFishingLoot says yes.
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  S.isFishingLoot = true
  S.setLoot({ { itemID = 111, quantity = 2 } })
  S.fire("LOOT_READY", false)
  assertEq(ns.GetTotals(key, "session").catches, 2, "IsFishingLoot alone gates the window in")
end)

test("heuristic_window_boundary", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", nil, 131476)
  S.advance(0.9)  -- within the 1.0s post-channel window
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_OPENED", false)
  assertEq(ns.GetTotals(key, "session").catches, 1, "loot 0.9s after channel stop records")
  S.fire("LOOT_CLOSED")
  S.advance(0.3)  -- now 1.2s after the stop -> heuristic stale, IsFishingLoot false
  S.setLoot({ { itemID = 222, quantity = 1 } })
  S.fire("LOOT_OPENED", false)
  assertEq(ns.GetTotals(key, "session").catches, 1, "loot 1.2s after channel stop is ignored")
end)

test("money_slot_looted_not_tracked", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({
    { itemID = 111, quantity = 2 },
    { link = false },  -- money slot: GetLootSlotLink returns nil
    { itemID = 222, quantity = 1 },
  })
  S.fire("LOOT_READY", false)
  assertEq(ns.GetTotals(key, "session").catches, 3, "items recorded; money not counted")
  assertEq(S.lootSlotCalls, 3, "money slot still looted")
end)

test("mapid_stamped_on_zone_and_sub", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.mapID = 2369
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_READY", false)
  local z = _G.FishTipsDB.chars[key].lifetime.zones[S.zone]
  assertEq(z.mapID, 2369, "zone bucket stamped")
  assertEq(z.subs[S.sub].mapID, 2369, "sub bucket stamped")
  -- A later catch with an unresolvable map (loading screen) must not erase the ids.
  S.fire("LOOT_CLOSED")
  S.mapID = nil
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_READY", false)
  assertEq(z.mapID, 2369, "nil never overwrites the zone id")
  assertEq(z.subs[S.sub].mapID, 2369, "nil never overwrites the sub id")
end)

test("autoloot_setting_off_still_records", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  ns.GetSettings().autoLoot = false
  S.setLoot({ { itemID = 111, quantity = 4 } })
  S.fire("LOOT_READY", false)
  assertEq(ns.GetTotals(key, "session").catches, 4, "tracking works without auto-loot")
  assertEq(S.lootSlotCalls, 0, "no LootSlot with the setting off")
end)

-- ---------------------------------------------------------------------------
-- Session semantics (lazy end-at-next-cast, active-time clock, reload persistence,
-- whole-session list, pause notifier)
-- ---------------------------------------------------------------------------

local function cast(S) S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131476) end
local function stopChannel(S) S.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", nil, 131476) end
local function catchFish(S, itemID, qty, quality)
  S.setLoot({ { itemID = itemID, quantity = qty or 1, quality = quality or 1 } })
  S.fire("LOOT_READY", false)
  S.fire("LOOT_CLOSED")
end

-- Anglin' Score helpers: a model of what the Fishing Journal says about a fish.
local LYNXFISH, WYRMFISH = 238366, 238371  -- two scoring fish
local TOTAL_SPELL = 1303630                -- the journal entry that states the Warband total
local RANK_HEX = { "ffffff", "1eff00", "0070dd", "a335ee", "ff8000" }
local RANK_WORDS = { "Guppy", "Minnow", "Pike", "Shark", "Trophy" }

-- A fish's journal entry as the client hands it out: the two labelled lines, then the
-- rest of the entry (with numbers of its own, which must never be mistaken for a score).
-- score is text ("81.2"); a nil score or rank leaves that value empty, as for a fish
-- that has none yet.
local function journalText(score, rank)
  return "|cff69ccf0Anglin' Score:|r " .. (score or "") .. " points.\r\n\r\n"
    .. "|cff69ccf0Catch Rank:|r " .. (rank and ("|cff" .. RANK_HEX[rank] .. RANK_WORDS[rank] .. "|r") or "")
    .. "\r\n\r\n|cff2dae5aDescription:|R\r\nSwims in 2 rivers and 30 lakes.\r\n\r\n"
    .. "|cff2dae5aAreas you can find this fish:|R\r\n- Zone1\r\n"
end

local function totalText(score)
  return "So, you think you're truly Briny?\r\n\r\nProve it!\r\n\r\n"
    .. "|cff69ccf0Midnight Anglin' Score:|r " .. score .. " points.\r\n"
end

-- What the journal now says about a fish. It is read at the next load or re-read.
local function setFish(ns, S, itemID, score, rank)
  S.spellDescriptions[ns.ScoringFish[itemID]] = journalText(score, rank)
end

-- The client announces that the fish's entry has a new text.
local function arrive(ns, S, itemID)
  S.fire("SPELL_TEXT_UPDATE", ns.ScoringFish[itemID])
end

-- One fish is on the line: its loot window opens and is read (and not yet closed).
local function hookFish(S, itemID, name)
  S.setLoot({ { itemID = itemID, name = name or ("Fish" .. itemID), quantity = 1, quality = 1 } })
  S.fire("LOOT_READY", false)
end

local function assertNear(got, want, msg)
  if type(got) ~= "number" or math.abs(got - want) > 1e-6 then
    fail((msg and msg .. ": " or "") .. "expected " .. tostring(want) .. ", got " .. tostring(got))
  end
end

-- The score reader's own frame (Core's is the first one created), and the skill
-- reader's after it.
local function scoreFrame(S) return S.frames[2] end
local function skillFrame(S) return S.frames[3] end

test("elapsed_zero_before_first_cast_and_caps_gaps", function()
  local ns, S = loadAddon({})
  assertEq(ns.SessionElapsed(), 0, "no clock before the first cast")
  cast(S)
  assertEq(ns.SessionElapsed(), 0, "clock starts at zero on the first cast")
  S.advance(120)  -- 2 min between casts: under the 5-min grace -> counts in full
  assertEq(ns.SessionElapsed(), 120, "short live tail counts in full")
  cast(S)
  assertEq(ns.SessionElapsed(), 120, "short gap accumulated in full")
  S.advance(1200)  -- 20 min idle: tail freezes at the grace
  assertEq(ns.SessionElapsed(), 120 + 300, "live tail capped at the grace")
  cast(S)
  assertEq(ns.SessionElapsed(), 120 + 300, "long gap accumulated capped, no jump")
  ns.GetSettings().sessionPause = false  -- wall-clock mode: gaps count uncapped
  S.advance(1200)
  assertEq(ns.SessionElapsed(), 120 + 300 + 1200, "pause off = wall clock")
end)

test("idle_end_starts_new_session_at_next_cast", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  cast(S)
  catchFish(S, 111, 2)
  S.advance(29 * 60)
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 2, "29-min gap continues the session")
  assertEq(ns.GetTotals(key, "session").catches, 2)
  S.advance(31 * 60)
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 1, "31-min gap starts a new session")
  assertEq(ns.GetTotals(key, "session").catches, 0, "old catches left with the old session")
  assertEq(ns.GetTotals(key, "lifetime").catches, 2, "lifetime intact")
  assertEq(ns.GetTotals(key, "lifetime").casts, 3, "lifetime casts intact")
  local summaries = 0
  for _, line in ipairs(S.printed) do
    if line:find("session ended", 1, true) then summaries = summaries + 1 end
  end
  assertEq(summaries, 1, "exactly one auto-end summary printed")
end)

test("zone_end_mode", function()
  local ns, S = loadAddon({})
  ns.GetSettings().sessionEnd = "zone"
  local key = ns.CharKey()
  cast(S)
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 2, "same zone continues")
  S.zone = "Zone2"
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 1, "zone change starts a new session")
end)

test("zoneidle_requires_both", function()
  local ns, S = loadAddon({})
  ns.GetSettings().sessionEnd = "zoneidle"
  local key = ns.CharKey()
  cast(S)
  S.zone = "Zone2"
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 2, "zone change alone continues")
  S.advance(31 * 60)
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 3, "idle alone continues")
  S.advance(31 * 60)
  S.zone = "Zone3"
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 1, "zone change + idle together end it")
end)

test("manual_mode_never_auto_ends", function()
  local ns, S = loadAddon({})
  ns.GetSettings().sessionEnd = "manual"
  local key = ns.CharKey()
  cast(S)
  S.advance(10 * 3600)
  S.zone = "Zone9"
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 2, "manual mode survives any gap + zone change")
  ns.ResetSession()
  assertEq(ns.GetTotals(key, "session").casts, 0, "the manual button still resets")
end)

test("session_items_merge_across_zones", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  cast(S)
  S.setLoot({
    { itemID = 111, quantity = 2, quality = 1 },
    { itemID = 999, quantity = 1, quality = 0 },
  })
  S.fire("LOOT_READY", false)
  S.fire("LOOT_CLOSED")
  S.zone = "Zone2"; S.sub = "SubB"
  cast(S)  -- small gap, default idle mode -> same session across the zone line
  catchFish(S, 111, 3)
  local items = ns.GetSessionItems(key)
  assertEq(#items, 2, "whole-session list spans both zones")
  assertEq(items[1].itemID, 111, "count-desc order")
  assertEq(items[1].count, 5, "same fish merged across zones")
  ns.GetSettings().includeJunk = false
  items = ns.GetSessionItems(key)
  assertEq(#items, 1, "junk filter honored by the session list")
  assertEq(items[1].itemID, 111)
end)

test("session_rows_resolve_name_and_quality", function()
  -- The isNew derivation lands in GetSessionItems' output loop; pin that session
  -- rows pass through resolveItem intact (name/quality/link) before that changes.
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, name = "FishA", quantity = 2, quality = 3 } })
  S.fire("LOOT_READY", false)
  local rows = ns.GetSessionItems(key)
  assertEq(#rows, 1)
  assertEq(rows[1].name, "FishA", "session row carries the name")
  assertEq(rows[1].quality, 3, "session row carries the quality")
  assertEq(rows[1].link, "item:111", "session row carries the link")
end)

test("session_items_isnew_derivation", function()
  -- "New!" marker: session count == lifetime count <=> every catch of the item ever
  -- happened this session (session records also write to lifetime).
  local ns, S = loadFishing({ db = { version = 1, chars = {
    ["Tester-TestRealm"] = lifeWith(5, "Zone1", "SubA", {
      [999] = { count = 3, quality = 1, name = "OldFish" },
    }),
  } } })
  local key = ns.CharKey()
  local function rowById(id)
    for _, r in ipairs(ns.GetSessionItems(key)) do
      if r.itemID == id then return r end
    end
  end
  catchFish(S, 999, 1)
  assertEq(rowById(999).isNew, false, "a fish with prior lifetime history is not new")
  catchFish(S, 111, 2)
  assertEq(rowById(111).isNew, true, "first-ever catch is new")
  catchFish(S, 111, 1)
  assertEq(rowById(111).isNew, true, "stays new while all its catches are this session")
  catchFish(S, 555, 1, 0)
  assertEq(rowById(555).isNew, true, "the marker is quality-agnostic (junk firsts count)")
  ns.ResetSession()
  catchFish(S, 111, 1)
  assertEq(rowById(111).isNew, false, "a later session sees the lifetime history")
  local lrows = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  for _, r in ipairs(lrows) do
    assertEq(r.isNew, nil, "lifetime rows never carry the marker")
  end
end)

test("session_survives_reload", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  cast(S)
  S.setLoot({ { itemID = 111, quantity = 2 } })
  S.fire("LOOT_READY", false)
  local db = _G.FishTipsDB
  local epoch = S.epoch
  -- "Reload" 3 minutes later: a fresh world on the SAME SavedVariables table.
  local ns2 = loadAddon({ db = db, setup = function(st) st.epoch = epoch + 180 end })
  assertEq(ns2.GetTotals(key, "session").catches, 2, "session restored across reload")
  assertEq(ns2.GetTotals(key, "session").casts, 1, "casts restored")
  assertEq(ns2.SessionElapsed(), 180, "elapsed keeps running on the epoch tail (no dip)")
  -- A 31-minute gap instead: the idle rule judges the reload gap at restore time.
  local ns3 = loadAddon({ db = db, setup = function(st) st.epoch = epoch + 31 * 60 end })
  assertEq(ns3.GetTotals(key, "session").catches, 0, "idle rule ends the session at login")
  assertEq(_G.FishTipsDB.chars[key].session, nil, "stale snapshot dropped from the DB")
end)

test("malformed_snapshot_discarded", function()
  local key = "Tester-TestRealm"  -- matches the stub identity => the current character
  local ns, S = loadAddon({ db = { version = 1, chars = {
    [key] = { lifetime = { casts = 1, zones = {} }, session = "garbage" },
  } } })
  assertEq(ns.GetTotals(key, "session").catches, 0, "no session restored from garbage")
  assertEq(_G.FishTipsDB.chars[key].session, nil, "malformed snapshot discarded")
  cast(S)
  assertEq(ns.GetTotals(key, "session").casts, 1, "a fresh session still works")
end)

test("pause_notifier_fires_once_then_cancels_on_recast", function()
  local ns, S = loadAddon({})
  local fired = 0
  ns.RegisterSessionPause(function() fired = fired + 1 end)
  cast(S)
  S.advance(20)
  stopChannel(S)
  S.advance(600)  -- past lastCast + 5-min grace
  assertEq(fired, 1, "fires once when the grace elapses")
  S.advance(600)
  assertEq(fired, 1, "never re-fires while idle")
  cast(S)
  S.advance(20)
  stopChannel(S)
  cast(S)          -- recast before the grace elapses
  S.advance(600)   -- the superseded timer comes due -> must no-op
  assertEq(fired, 1, "a new cast cancels the pending pause")
  S.advance(20)
  stopChannel(S)
  S.advance(600)
  assertEq(fired, 2, "the pause fires again after the next stop")
end)

test("is_session_idle_lifecycle", function()
  local ns, S = loadAddon({})
  assertTrue(ns.IsSessionIdle(), "idle before any cast")
  cast(S)
  assertEq(ns.IsSessionIdle(), false, "mid-channel is never idle")
  S.advance(20)
  stopChannel(S)
  assertEq(ns.IsSessionIdle(), false, "just stopped: inside the grace")
  S.advance(279)  -- 299s since the cast
  assertEq(ns.IsSessionIdle(), false, "still inside the 5-min grace")
  S.advance(2)    -- 301s since the cast
  assertTrue(ns.IsSessionIdle(), "grace elapsed since the last cast -> idle")
  cast(S)
  assertEq(ns.IsSessionIdle(), false, "the next cast un-idles immediately")
  -- A marathon channel never reads idle while it runs; at stop, the gap since the
  -- CAST governs (mirrors armPauseTimer, whose delay clamps to 0 in that case).
  S.advance(600)
  assertEq(ns.IsSessionIdle(), false, "fishingActive overrides any gap")
  stopChannel(S)
  assertTrue(ns.IsSessionIdle(), "stop after an over-grace channel is immediately idle")
end)

test("is_session_idle_respects_grace_setting", function()
  local ns, S = loadAddon({})
  ns.GetSettings().sessionGraceMinutes = 1
  cast(S)
  S.advance(20)
  stopChannel(S)
  S.advance(45)  -- 65s since the cast: past a 1-min grace
  assertTrue(ns.IsSessionIdle(), "shorter grace respected")
  ns.GetSettings().sessionGraceMinutes = 5
  assertEq(ns.IsSessionIdle(), false, "grace read live: a longer grace un-idles the same gap")
  ns.GetSettings().sessionGraceMinutes = 1
  ns.GetSettings().sessionPause = false
  assertTrue(ns.IsSessionIdle(), "the sessionPause checkbox has no say in idleness")
end)

test("is_session_idle_epoch_fallback_after_reload", function()
  local _, S = loadAddon({})
  cast(S)
  S.advance(20)
  stopChannel(S)
  local db = _G.FishTipsDB
  local epoch = S.epoch
  -- "Reload": lastCastAt is uptime-based and dropped at restore, so the gap must
  -- run on the epoch stamp (which sits 20s behind `epoch` -- stamped at the cast).
  local ns2 = loadAddon({ db = db, setup = function(st) st.epoch = epoch + 100 end })
  assertEq(ns2.IsSessionIdle(), false, "inside the grace on the epoch stamp")
  -- Past the grace but inside the 30-min idle rule, so the session itself restores --
  -- exactly the state the auto-open suppression clear cares about.
  local ns3 = loadAddon({ db = db, setup = function(st) st.epoch = epoch + 360 end })
  assertTrue(ns3.IsSessionIdle(), "past the grace on the epoch stamp")
end)

test("pause_notifier_fires_with_pause_setting_off", function()
  -- Core's contract: the notifier keys off the grace REGARDLESS of the sessionPause
  -- checkbox (that governs only the elapsed-time arithmetic). The UI's auto-open
  -- suppression clear depends on this firing unconditionally.
  local ns, S = loadAddon({})
  ns.GetSettings().sessionPause = false
  local fired = 0
  ns.RegisterSessionPause(function() fired = fired + 1 end)
  cast(S)
  S.advance(20)
  stopChannel(S)
  S.advance(600)
  assertEq(fired, 1, "the pause notifier fires with the checkbox off")
end)

-- ---------------------------------------------------------------------------
-- Catch-list ordering (the item seams' sort contract)
-- ---------------------------------------------------------------------------

test("location_items_nonjunk_count_desc_baseline", function()
  -- Baseline pin: non-junk rows come back count-desc from GetLocationItems. This
  -- must hold before AND after any junk-grouping change (within-group order).
  local key = "Tester-TestRealm"
  local ns = loadAddon({ db = { version = 1, chars = {
    [key] = lifeWith(0, "Zone1", "SubA", {
      [201] = { count = 4, quality = 3, name = "Blue" },
      [202] = { count = 9, quality = 1, name = "White" },
      [203] = { count = 2, quality = 2, name = "Green" },
      [204] = { count = 7, quality = 1, name = "White2" },
    }),
  } } })
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(#items, 4)
  assertEq(items[1].itemID, 202, "highest count first")
  assertEq(items[2].itemID, 204)
  assertEq(items[3].itemID, 201)
  assertEq(items[4].itemID, 203, "lowest count last")
end)

test("session_items_nonjunk_count_desc_baseline", function()
  -- Same pin for the whole-session list.
  local ns, S = loadFishing()
  local key = ns.CharKey()
  catchFish(S, 301, 3)
  catchFish(S, 302, 8)
  catchFish(S, 303, 5)
  local items = ns.GetSessionItems(key)
  assertEq(#items, 3)
  assertEq(items[1].itemID, 302, "highest count first")
  assertEq(items[2].itemID, 303)
  assertEq(items[3].itemID, 301, "lowest count last")
end)

test("nil_quality_resolves_to_common_baseline", function()
  -- Legacy records may lack a quality; resolveItem defaults it to 1 (non-junk) on
  -- the way out of both seams, and the junk filter treats it as non-junk too. The
  -- sort's quality == 0 test leans on this.
  local key = "Tester-TestRealm"
  local ns = loadAddon({ db = { version = 1, chars = {
    [key] = lifeWith(0, "Zone1", "SubA", {
      [401] = { count = 2, name = "NoQuality" },
    }),
  } } })
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(items[1].quality, 1, "nil quality resolves to common")
  ns.GetSettings().includeJunk = false
  assertEq(#ns.GetLocationItems(key, "lifetime", "Zone1", "SubA"), 1,
    "a nil-quality row is non-junk to the filter")
end)

-- Shared seed for the junk-sort tests: junk holds the GLOBAL max count (the crowding
-- case the feature exists for), a second junk, and two non-junk rows.
local function junkSortWorld()
  local key = "Tester-TestRealm"
  local ns = loadAddon({ db = { version = 1, chars = {
    [key] = lifeWith(0, "Zone1", "SubA", {
      [501] = { count = 50, quality = 0, name = "Junk50" },
      [502] = { count = 20, quality = 0, name = "Junk20" },
      [503] = { count = 10, quality = 1, name = "Fish10" },
      [504] = { count = 5,  quality = 3, name = "Fish5" },
    }),
  } } })
  return ns, key
end

test("junk_sorts_below_catches_location", function()
  -- Default on: every non-junk above every junk, count-desc within each group --
  -- even when a junk row holds the list's top count.
  local ns, key = junkSortWorld()
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(#items, 4)
  assertEq(items[1].itemID, 503, "non-junk group first, count-desc")
  assertEq(items[2].itemID, 504)
  assertEq(items[3].itemID, 501, "junk group last, count-desc within it")
  assertEq(items[4].itemID, 502)
end)

test("junk_sorts_below_catches_session", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  catchFish(S, 601, 9, 0)  -- junk, top count
  catchFish(S, 602, 2, 1)
  local items = ns.GetSessionItems(key)
  assertEq(#items, 2)
  assertEq(items[1].itemID, 602, "non-junk above the higher-count junk")
  assertEq(items[2].itemID, 601)
end)

test("junk_sort_boundary_tie_nonjunk_first", function()
  -- A count tie across the junk boundary resolves deterministically: non-junk first.
  local key = "Tester-TestRealm"
  local ns = loadAddon({ db = { version = 1, chars = {
    [key] = lifeWith(0, "Zone1", "SubA", {
      [701] = { count = 5, quality = 0, name = "Junk5" },
      [702] = { count = 5, quality = 1, name = "Fish5" },
    }),
  } } })
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(items[1].itemID, 702, "non-junk wins the cross-boundary tie")
  assertEq(items[2].itemID, 701)
end)

test("junk_sort_setting_off_restores_count_desc", function()
  local ns, key = junkSortWorld()
  ns.GetSettings().sortJunkLast = false
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(items[1].itemID, 501, "pure count-desc with the setting off")
  assertEq(items[2].itemID, 502)
  assertEq(items[3].itemID, 503)
  assertEq(items[4].itemID, 504)
end)

test("junk_sort_inert_when_junk_hidden", function()
  -- The nesting's truthfulness claim, data-layer half: with junk hidden there are no
  -- junk rows to order, so the sort setting has no observable effect.
  local ns, key = junkSortWorld()
  ns.GetSettings().includeJunk = false
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(#items, 2, "junk filtered out entirely")
  assertEq(items[1].itemID, 503, "survivors still count-desc")
  assertEq(items[2].itemID, 504)
end)

test("junk_sort_setting_sanitized", function()
  local ns = loadAddon({ db = { version = 1, chars = {}, settings = { sortJunkLast = "garbage" } } })
  assertEq(ns.GetSettings().sortJunkLast, true, "type garbage falls back to the default")
  local ns2 = loadAddon({ db = { version = 1, chars = {}, settings = { sortJunkLast = false } } })
  assertEq(ns2.GetSettings().sortJunkLast, false, "persisted false survives the == nil fill")
end)

test("junk_sort_slash_toggle", function()
  local ns, key = junkSortWorld()
  local refreshes = 0
  ns.RegisterRefresh(function() refreshes = refreshes + 1 end)
  _G.SlashCmdList["FISHTIPS"]("junksort off")
  assertEq(ns.GetSettings().sortJunkLast, false, "slash off writes the setting")
  assertEq(refreshes, 1, "one refresh per toggle")
  assertEq(ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")[1].itemID, 501)
  _G.SlashCmdList["FISHTIPS"]("junksort on")
  assertEq(ns.GetSettings().sortJunkLast, true, "slash on writes the setting")
  assertEq(refreshes, 2)
  assertEq(ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")[1].itemID, 503)
end)

test("nil_quality_sorts_as_non_junk", function()
  -- Legacy nil-quality records resolve to quality 1, so they sort with the non-junk
  -- group -- above junk even at a fraction of its count.
  local key = "Tester-TestRealm"
  local ns = loadAddon({ db = { version = 1, chars = {
    [key] = lifeWith(0, "Zone1", "SubA", {
      [801] = { count = 50, quality = 0, name = "Junk50" },
      [802] = { count = 1, name = "LegacyNoQuality" },
    }),
  } } })
  local items = ns.GetLocationItems(key, "lifetime", "Zone1", "SubA")
  assertEq(items[1].itemID, 802, "nil-quality row sorts as non-junk")
  assertEq(items[2].itemID, 801)
end)

-- ---------------------------------------------------------------------------
-- Auctionator pricing seams (baseline pins -- landed BEFORE the gold/hr and
-- value-alert features so the pre-feature contract those stack on is pinned)
-- ---------------------------------------------------------------------------

test("pricing_inactive_without_auctionator_baseline", function()
  -- Baseline pin: with the setting at its default (on) but no Auctionator installed,
  -- every pricing seam reads "off". Must hold before AND after gold/hr + value alerts.
  local ns = loadAddon({})
  assertEq(ns.PricingActive(), false, "no Auctionator => pricing inactive")
  assertEq(ns.GetItemPrice(111), nil, "no Auctionator => no unit price")
  assertEq(ns.GetSessionValue(), nil, "no Auctionator => no session value")
end)

test("pricing_seams_with_stub_baseline", function()
  -- Baseline pin: the seam contract against a present API -- copper unit price,
  -- string itemID coerced, nil for unscanned items. The auctionatorPrices setting is
  -- the DISPLAY off switch (PricingActive/GetSessionValue); the raw price lookup keys
  -- on Auctionator's presence alone, so the decoupled value alerts can price catches
  -- while the overlay is hidden.
  local ns, S = loadAddon({})
  S.setPrices({ [111] = 250000 })  -- 25g
  assertEq(ns.PricingActive(), true, "setting on + API present => active")
  assertEq(ns.GetItemPrice(111), 250000, "unit price in copper")
  assertEq(ns.GetItemPrice("111"), 250000, "string itemID coerced to a number")
  assertEq(ns.GetItemPrice(999), nil, "no scanned data => nil")
  ns.GetSettings().auctionatorPrices = false
  assertEq(ns.PricingActive(), false, "the setting alone turns the overlay off")
  assertEq(ns.GetItemPrice(111), 250000, "unit price is presence-gated, not setting-gated")
  assertEq(ns.GetSessionValue(), nil, "session value gated by the setting")
end)

test("session_value_math_and_junk_filter_baseline", function()
  -- Baseline pin: GetSessionValue = sum(count x unit) over the live session, skipping
  -- unpriced items and honoring includeJunk -- the base the gold/hr rate divides.
  local ns, S = loadFishing()
  S.setPrices({ [111] = 100000, [222] = 30000 })  -- 10g, 3g; 333 stays unpriced
  catchFish(S, 111, 2, 1)
  catchFish(S, 222, 3, 0)  -- gray
  catchFish(S, 333, 1, 1)  -- no price data => contributes 0, not "?"
  assertEq(ns.GetSessionValue(), 2 * 100000 + 3 * 30000, "sum of priced catches")
  ns.GetSettings().includeJunk = false
  assertEq(ns.GetSessionValue(), 200000, "hidden gray's value drops from the total")
end)

test("lifetime_rate_nil_baseline", function()
  -- Baseline pin: lifetime totals never carry a rate -- there is no lifetime clock,
  -- and the footer-honesty fix must keep that absence rather than fabricate a number.
  local key = "Tester-TestRealm"
  local ns = loadAddon({ db = { version = 1, chars = {
    [key] = lifeWith(10, "Zone1", "SubA", { [111] = { count = 5, quality = 1 } }),
  } } })
  assertEq(ns.GetTotals(key, "lifetime").ratePerHour, nil, "no fabricated lifetime rate")
end)

test("auctionator_presence_never_alerts_baseline", function()
  -- Baseline pin: prices alone never alert -- quality is the only alert path today.
  -- After the value-alert feature ships (default OFF), this same world doubles as its
  -- default-off proof: an expensive common catch stays silent until the player opts in.
  local ns, S = loadFishing()
  S.setPrices({ [111] = 5000000 })  -- a 500g common fish
  local fires = 0
  ns.RegisterCatchAlert(function() fires = fires + 1 end)
  catchFish(S, 111, 1, 1)
  assertEq(fires, 0, "an expensive common catch stays silent")
end)

-- ---------------------------------------------------------------------------
-- Footer honesty + gold/hr (lifetime totals carry no clock; the value rate seam)
-- ---------------------------------------------------------------------------

test("lifetime_totals_carry_no_clock", function()
  -- Lifetime elapsed is nil now (was: the live session clock, a fabricated number
  -- the old always-session footer leaned on); the session table keeps its clock.
  local ns, S = loadAddon({})
  cast(S)
  S.advance(60)
  cast(S)
  local key = ns.CharKey()
  assertEq(ns.GetTotals(key, "lifetime").elapsed, nil, "no lifetime clock")
  assertEq(ns.GetTotals(key, "lifetime").ratePerHour, nil, "no lifetime rate")
  assertEq(ns.GetTotals(key, "session").elapsed, 60, "session clock intact")
  assertTrue(ns.GetTotals(key, "session").ratePerHour ~= nil, "session rate intact")
end)

test("session_value_rate_math_and_nil_cases", function()
  local ns, S = loadAddon({})
  assertEq(ns.GetSessionValueRate(), nil, "no rate without Auctionator")
  S.setPrices({ [111] = 100000 })  -- 10g
  assertEq(ns.GetSessionValueRate(), nil, "no rate before the first cast (clock at zero)")
  cast(S)
  catchFish(S, 111, 2, 1)  -- 20g in the session
  S.advance(120)           -- 2 min of active time (under the grace)
  cast(S)
  -- 200000 copper over 120s of active time -> 200000 / (120/3600) = 6,000,000 c/hr.
  assertEq(ns.GetSessionValueRate(), 6000000, "value / active hours, integer copper")
  ns.GetSettings().auctionatorPrices = false
  assertEq(ns.GetSessionValueRate(), nil, "pricing off => no rate")
end)

-- ---------------------------------------------------------------------------
-- Value-based catch alerts (the second, independent alert path)
-- ---------------------------------------------------------------------------

test("value_alert_fires_on_cheap_quality_expensive_fish", function()
  local ns, S = loadFishing()
  ns.GetSettings().valueAlerts = true
  S.setPrices({ [111] = 2000000 })  -- 200g unit >= the 100g default threshold
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  catchFish(S, 111, 2, 1)  -- common quality
  assertEq(fires, 1, "value path fires without quality")
  assertEq(#last, 1)
  assertEq(last[1].itemID, 111)
  assertEq(last[1].count, 2)
  assertEq(last[1].value, 2 * 2000000, "payload value = unit x merged count")
end)

test("value_alert_unit_basis_stack_never_qualifies", function()
  -- The threshold judges the UNIT price: a pile of cheap fish never alerts,
  -- however much the stack is worth in total.
  local ns, S = loadFishing()
  ns.GetSettings().valueAlerts = true
  S.setPrices({ [111] = 300000 })  -- 30g each; 5 of them = 150g > threshold
  local fires = 0
  ns.RegisterCatchAlert(function() fires = fires + 1 end)
  catchFish(S, 111, 5, 1)
  assertEq(fires, 0, "stack total never qualifies")
end)

test("value_alerts_ignore_overlay_setting", function()
  -- The decoupling pin: the price OVERLAY and the value ALERT are separate features.
  -- With "Show Auctionator prices" off (no prices anywhere in the window), a
  -- threshold-passing catch still alerts -- only Auctionator's presence is required.
  local ns, S = loadFishing()
  ns.GetSettings().valueAlerts = true
  ns.GetSettings().auctionatorPrices = false
  S.setPrices({ [111] = 5000000 })
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  catchFish(S, 111, 1, 1)
  assertEq(fires, 1, "overlay off does not silence the value alert")
  assertEq(last[1].value, 5000000, "payload still carries the value")
  assertEq(ns.GetSessionValue(), nil, "the overlay itself stays off")
end)

test("value_alert_without_auctionator_no_error", function()
  local ns, S = loadFishing()
  ns.GetSettings().valueAlerts = true  -- opted in, but no Auctionator installed
  local fires = 0
  ns.RegisterCatchAlert(function() fires = fires + 1 end)
  catchFish(S, 111, 1, 1)
  assertEq(fires, 0, "no Auctionator => silent, no error")
  assertEq(ns.GetTotals(ns.CharKey(), "session").catches, 1, "catch still records")
end)

test("mixed_quality_value_window_single_fire", function()
  local ns, S = loadFishing()
  ns.GetSettings().valueAlerts = true
  S.setPrices({ [222] = 1500000 })  -- the white fish is worth 150g; the rare unpriced
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  S.setLoot({
    { itemID = 111, name = "BlueFish", quantity = 1, quality = 3 },
    { itemID = 222, name = "RichWhite", quantity = 1, quality = 1 },
  })
  S.fire("LOOT_READY", false)
  assertEq(fires, 1, "one sound for a mixed rare+value window")
  assertEq(#last, 2, "both entries in the one payload")
  local byId = {}
  for _, a in ipairs(last) do byId[a.itemID] = a end
  assertEq(byId[111].value, nil, "quality-only entry carries no value")
  assertEq(byId[222].value, 1500000, "value entry carries the stack value")
end)

test("value_and_quality_qualified_single_entry", function()
  local ns, S = loadFishing()
  ns.GetSettings().valueAlerts = true
  S.setPrices({ [111] = 2000000 })
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  catchFish(S, 111, 1, 3)  -- rare AND expensive
  assertEq(fires, 1)
  assertEq(#last, 1, "both paths merge into one entry")
  assertEq(last[1].quality, 3)
  assertEq(last[1].value, 2000000)
end)

test("same_item_slots_merge_value", function()
  local ns, S = loadFishing()
  ns.GetSettings().valueAlerts = true
  S.setPrices({ [111] = 2000000 })
  local last
  ns.RegisterCatchAlert(function(items) last = items end)
  S.setLoot({
    { itemID = 111, quantity = 2, quality = 1 },
    { itemID = 111, quantity = 1, quality = 1 },
  })
  S.fire("LOOT_READY", false)
  assertEq(#last, 1, "same item merges to one entry")
  assertEq(last[1].count, 3)
  assertEq(last[1].value, 3 * 2000000, "value recomputed from the merged count")
end)

test("value_alerts_independent_of_catch_alerts", function()
  -- "Alert on rare catches" is quality-specific by label; turning it off must not
  -- silence the value path -- and under it, an unpriced rare stays silent.
  local ns, S = loadFishing()
  ns.GetSettings().catchAlerts = false
  ns.GetSettings().valueAlerts = true
  S.setPrices({ [111] = 2000000 })
  local fires, last = 0, nil
  ns.RegisterCatchAlert(function(items) fires = fires + 1; last = items end)
  S.setLoot({
    { itemID = 111, name = "RichWhite", quantity = 1, quality = 1 },
    { itemID = 222, name = "PoorRare", quantity = 1, quality = 3 },  -- unpriced rare
  })
  S.fire("LOOT_READY", false)
  assertEq(fires, 1, "value path fires with quality alerts off")
  assertEq(#last, 1, "the unpriced rare stays out of the payload")
  assertEq(last[1].itemID, 111)
end)

test("value_alert_settings_sanitized", function()
  local ns = loadAddon({ db = { version = 1, chars = {}, settings = {
    valueAlerts = "garbage", alertValueGold = "lots",
  } } })
  assertEq(ns.GetSettings().valueAlerts, false, "type garbage falls back to the default (off)")
  assertEq(ns.GetSettings().alertValueGold, 100, "type garbage falls back to 100g")
  local ns2 = loadAddon({ db = { version = 1, chars = {}, settings = {
    valueAlerts = true, alertValueGold = 5,
  } } })
  assertEq(ns2.GetSettings().valueAlerts, true, "persisted true survives the == nil fill")
  assertEq(ns2.GetSettings().alertValueGold, 10, "below-range clamps up to 10")
  local ns3 = loadAddon({ db = { version = 1, chars = {}, settings = { alertValueGold = 5000 } } })
  assertEq(ns3.GetSettings().alertValueGold, 1000, "above-range clamps down to 1000")
end)

test("value_alert_slash", function()
  local ns, S = loadAddon({})
  _G.SlashCmdList["FISHTIPS"]("alerts value on")
  assertEq(ns.GetSettings().valueAlerts, true, "slash on writes the setting")
  _G.SlashCmdList["FISHTIPS"]("alerts value 250")
  assertEq(ns.GetSettings().alertValueGold, 250, "slash sets the threshold")
  _G.SlashCmdList["FISHTIPS"]("alerts value 25000")
  assertEq(ns.GetSettings().alertValueGold, 1000, "out-of-range input clamps")
  local echoed = false
  for _, line in ipairs(S.printed) do
    if line:find("1000g", 1, true) then echoed = true end
  end
  assertTrue(echoed, "the applied (clamped) value is echoed back")
  _G.SlashCmdList["FISHTIPS"]("alerts value off")
  assertEq(ns.GetSettings().valueAlerts, false, "slash off writes the setting")
  _G.SlashCmdList["FISHTIPS"]("alerts off")
  assertEq(ns.GetSettings().catchAlerts, false, "the plain on/off path still works")
end)

-- ---------------------------------------------------------------------------
-- Session-end summary value
-- ---------------------------------------------------------------------------

test("summary_includes_value_when_priced", function()
  local _, S = loadAddon({})
  S.setPrices({ [111] = 100000 })  -- 10g
  cast(S)
  catchFish(S, 111, 2, 1)  -- a 20g session
  S.advance(31 * 60)
  cast(S)  -- idle end -> the old session's summary prints before it retires
  local line
  for _, l in ipairs(S.printed) do
    if l:find("session ended", 1, true) then line = l end
  end
  assertTrue(line ~= nil, "summary printed")
  assertTrue(line:find("~20g", 1, true) ~= nil, "summary carries the session value")
end)

test("summary_plain_without_pricing", function()
  local _, S = loadAddon({})
  cast(S)
  catchFish(S, 111, 2, 1)
  S.advance(31 * 60)
  cast(S)
  local line
  for _, l in ipairs(S.printed) do
    if l:find("session ended", 1, true) then line = l end
  end
  assertTrue(line ~= nil, "summary printed")
  assertEq(line:find("~", 1, true), nil, "no value fragment without pricing")
end)

test("summary_value_demo_guarded", function()
  -- A real session's closing line must never print a demo-derived figure --
  -- GetSessionValue reads through the demo-poisoned session scope.
  local ns, S = loadAddon({})
  S.setPrices({ [111] = 100000 })
  cast(S)
  catchFish(S, 111, 2, 1)
  ns.demoOn = true
  S.advance(31 * 60)
  cast(S)
  ns.demoOn = false
  local line
  for _, l in ipairs(S.printed) do
    if l:find("session ended", 1, true) then line = l end
  end
  assertTrue(line ~= nil, "summary still printed under demo")
  assertEq(line:find("~", 1, true), nil, "demo on => no value in the summary")
end)

-- ---------------------------------------------------------------------------
-- Localization: exact English text (the "nothing changes in English" pins), the
-- options panel's strings, and the static key lint
-- ---------------------------------------------------------------------------

local PREFIX = "|cffffd36eFish & Tips|r: "

-- The last printed line containing `fragment` (default: the English session summary).
local function summaryLine(S, fragment)
  local line
  for _, l in ipairs(S.printed) do
    if l:find(fragment or "session ended", 1, true) then line = l end
  end
  return line
end

-- Run a slash command and return the line it printed.
local function slash(S, msg)
  local before = #S.printed
  _G.SlashCmdList["FISHTIPS"](msg)
  assertEq(#S.printed, before + 1, "/ft " .. msg .. " prints exactly one line")
  return S.printed[#S.printed]
end

test("english_summary_line_exact", function()
  -- 2 casts 120s apart + the capped 5-min tail = 420s active; 3 catches -> 26/hr.
  local _, S = loadAddon({})
  cast(S)
  catchFish(S, 111, 2, 1)
  S.advance(120)
  cast(S)
  catchFish(S, 111, 1, 1)
  S.advance(31 * 60)
  cast(S)
  assertEq(summaryLine(S), PREFIX .. "session ended: 2 casts, 3 catches in 7m (26/hr).")
end)

test("english_summary_line_exact_priced", function()
  local _, S = loadAddon({})
  S.setPrices({ [111] = 100000 })  -- 10g each
  cast(S)
  catchFish(S, 111, 2, 1)
  S.advance(120)
  cast(S)
  catchFish(S, 111, 1, 1)
  S.advance(31 * 60)
  cast(S)
  assertEq(summaryLine(S), PREFIX .. "session ended: 2 casts, 3 catches in 7m (26/hr), ~30g.")
end)

test("english_summary_line_exact_singular", function()
  local _, S = loadAddon({})
  cast(S)
  catchFish(S, 111, 1, 1)
  S.advance(31 * 60)
  cast(S)
  -- The one English line that changed with the plural hook: this used to read
  -- "1 casts, 1 catches".
  assertEq(summaryLine(S), PREFIX .. "session ended: 1 cast, 1 catch in 5m (12/hr).")
end)

test("english_downgrade_warning_exact", function()
  local _, S = loadAddon({ db = { version = 99, chars = {} } })
  assertEq(S.printed[1], PREFIX .. "your saved data is from a newer version (v99; this build reads v1). "
    .. "Running without saving -- catches and settings from this session will NOT persist. "
    .. "Please update the addon.")
end)

test("english_slash_output_exact", function()
  local _, S = loadAddon({})
  local function expect(msg, want) assertEq(slash(S, msg), PREFIX .. want, "/ft " .. msg) end
  expect("cast key", "cast mode: key.")
  expect("cast", "cast: off | doubleclick | key | both")
  expect("session zone", "new sessions start: zone.")
  expect("session", "session: manual | idle | zone | zoneidle  (currently zone)")
  expect("autoloot off", "auto-loot off.")
  expect("autoloot", "autoloot: on | off  (currently off)")
  expect("alerts off", "catch alerts off.")
  expect("alerts epic", "alert threshold: epic.")
  expect("alerts value on", "value alerts on.")
  expect("alerts value 250", "value alert threshold: 250g.")
  expect("alerts value", "alerts value: on | off | <10-1000>  (currently on, 250g)")
  expect("alerts rank", "alerts rank: on | off  (currently off)")
  expect("alerts rank on", "rank-up sound on.")
  expect("alerts rank", "alerts rank: on | off  (currently on)")
  expect("alerts lure", "alerts lure: on | off  (currently on)")
  expect("alerts lure off", "lure sound off.")
  expect("alerts lure", "alerts lure: on | off  (currently off)")
  expect("alerts", "alerts: on | off | rare | epic | value ... | rank ... | lure ...  (currently off, epic; value on, 250g; rank sound on; lure sound off)")
  expect("score off", "Anglin' Score off.")
  expect("score", "score: on | off  (currently off)")
  expect("junk off", "junk items off.")
  expect("junk", "junk: on | off  (currently off)")
  expect("junksort off", "junk sort off.")
  expect("junksort", "junksort: on | off  (currently off)")
  expect("icons off", "list icons off.")
  expect("icons", "icons: on | off  (currently off)")
  expect("skill", "skill: untilmaxed | always | off  (currently untilmaxed)")
  expect("skill always", "fishing skill: always.")
  expect("skill", "skill: untilmaxed | always | off  (currently always)")
  expect("skill on", "skill: untilmaxed | always | off  (currently always)")
  expect("lure", "lure: auto | always | off  (currently auto)")
  expect("lure always", "lure reminders: always.")
  expect("lure", "lure: auto | always | off  (currently always)")
  expect("lure on", "lure: auto | always | off  (currently always)")
  expect("auc off", "auctionator prices off.")
  expect("auc", "auc: on | off  (currently off)")
  expect("valuesort", "valuesort: on | off  (currently off)")
  expect("valuesort on", "sort by value on.")
  expect("valuesort", "valuesort: on | off  (currently on)")
  expect("theme classic", "theme set to classic.")
  expect("theme", "theme: classic | modern | blend")
  expect("bogus", "commands: /ft  (toggle)  |  config  |  cast off|doubleclick|key|both  |  "
    .. "session manual|idle|zone|zoneidle  |  autoloot on|off  |  alerts on|off|rare|epic  |  "
    .. "alerts value on|off|<gold>  |  alerts lure on|off  |  alerts rank on|off  |  score on|off  |  "
    .. "junk on|off  |  junksort on|off  |  icons on|off  |  skill untilmaxed|always|off  |  "
    .. "lure auto|always|off  |  auc on|off  |  valuesort on|off  |  demo on|off")
end)

test("options_panel_registers_cleanly", function()
  local ns, S = loadAddon({ setup = function(st) st.installSettingsPanel() end })
  local panel = S.panel
  assertTrue(panel.registered, "the category was registered")
  assertEq(panel.categoryName, "Fish & Tips", "the brand names the category")
  assertEq(#panel.controls, 24, "every option is registered")
  for _, c in ipairs(panel.controls) do
    assertTrue(type(c.name) == "string" and c.name ~= "", c.key .. " has a label")
    assertTrue(type(c.tooltip) == "string" and c.tooltip ~= "", c.key .. " has a tooltip")
    -- RegisterAddOnSetting reads/writes db.settings by key; the VarType comes from the
    -- default's Lua type (a mismatch is an in-game-only failure otherwise).
    assertEq(c.setting.tbl, ns.GetSettings(), c.key .. " binds the live settings table")
    assertTrue(c.default ~= nil, c.key .. " has a default")
    assertEq(c.varType, type(c.default), c.key .. " VarType matches its default")
    assertEq(type(c.setting.tbl[c.key]), c.varType, c.key .. " stored value matches the VarType")
    if c.kind == "dropdown" then
      local options = c.options()
      assertTrue(#options > 0, c.key .. " has options")
      for _, o in ipairs(options) do
        assertTrue(type(o.label) == "string" and o.label ~= "", c.key .. " option label")
      end
    end
  end
  for _, h in ipairs(panel.headers) do
    assertTrue(type(h) == "string" and h ~= "", "section header text")
  end
  -- The truthful gray-outs: each nested control sits under the setting it depends on.
  local nesting = {
    castDelay = "castMode", alertQuality = "catchAlerts", alertValueGold = "valueAlerts",
    sessionIdleMinutes = "sessionEnd", sessionGraceMinutes = "sessionPause",
    autoHide = "sessionPause", sortJunkLast = "includeJunk", rankSound = "anglinScore",
    lureReminders = "fishingSkill", lureSound = "fishingSkill",
    sortByValue = "auctionatorPrices",
  }
  for _, c in ipairs(panel.controls) do
    assertEq(c.parent and c.parent.key or nil, nesting[c.key], c.key .. " nesting")
  end
end)

test("english_options_slider_labels_exact", function()
  local _, S = loadAddon({ setup = function(st) st.installSettingsPanel() end })
  local function label(key, value) return S.panel.byKey[key].sliderOptions.formatter(value) end
  assertEq(label("castDelay", 0.3), "0.30s")
  assertEq(label("alertValueGold", 100), "100g")
  assertEq(label("sessionIdleMinutes", 30), "30m")
  assertEq(label("sessionGraceMinutes", 5), "5m")
end)

-- A scripted outing that touches everything stored: casts and catches in two zones, a
-- junk catch, settings changed through slash commands, and a session that ends itself.
-- Returns a deep copy of the resulting SavedVariables.
local function storedDataAfterOuting(opts)
  local _, S = loadAddon(opts)
  cast(S)
  S.setLoot({ { itemID = 111, name = "FishA", quantity = 2, quality = 1 } })
  S.fire("LOOT_READY", false)
  S.fire("LOOT_CLOSED")
  S.advance(90)
  S.zone, S.sub, S.mapID = "Zone2", "SubB", 1600
  cast(S)
  S.setLoot({ { itemID = 222, name = "Junk", quantity = 1, quality = 0 } })
  S.fire("LOOT_READY", false)
  S.fire("LOOT_CLOSED")
  _G.SlashCmdList["FISHTIPS"]("alerts epic")
  _G.SlashCmdList["FISHTIPS"]("junk off")
  S.advance(31 * 60)
  cast(S)  -- idle end: the summary prints and a fresh session starts
  catchFish(S, 111, 1, 1)
  return deepCopy(_G.FishTipsDB), S
end

test("stored_data_outing_is_deterministic", function()
  local db = storedDataAfterOuting({})
  local again = storedDataAfterOuting({})
  assertTrue(deepEqual(db, again), "the same outing stores the same data")
  local me = db.chars["Tester-TestRealm"]
  assertEq(me.lifetime.casts, 3)
  assertEq(me.lifetime.zones["Zone1"].subs["SubA"].items[111].name, "FishA", "item names stored as looted")
  assertEq(me.lifetime.zones["Zone2"].subs["SubB"].items[222].count, 1)
  assertEq(db.settings.alertQuality, "epic", "setting values are tokens")
  assertEq(db.settings.includeJunk, false)
end)

-- ---------------------------------------------------------------------------
-- The string table (Locale.lua + Locales/): the base locale, its keys, which language
-- is shown, and the helpers that format counts and numbers
-- ---------------------------------------------------------------------------

local function sortedKeys(t)
  local keys = {}
  for key in pairs(t) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

test("locale_files_load_first", function()
  -- Every other file reads ns.L, and an explicit locale choice is applied on top of
  -- whatever registered -- both need the mechanism, then the locale files, up front.
  local files = localeTools.tocFiles(root)
  assertEq(files[1], "Locale.lua", "the mechanism loads first")
  assertEq(files[2], localeTools.BASE_LOCALE, "then the base locale")
  local i = 3
  while files[i] and files[i]:find("^Locales/") do i = i + 1 end
  for j = i, #files do
    assertTrue(not files[j]:find("^Locales/"), files[j] .. " must load with the other locale files, before Core.lua")
  end
end)

test("locale_keys_defined_and_used", function()
  local ns = loadAddon({})
  local base = ns.locales.enUS
  local scan = localeTools.scanKeys(root)
  -- A computed lookup would hide its key from this scan.
  assertEq(#scan.dynamic, 0, "the string table is read only as L.KEY: " .. table.concat(scan.dynamic, "; "))
  for _, key in ipairs(sortedKeys(scan.read)) do
    assertTrue(base[key] ~= nil,
      scan.read[key] .. " reads L." .. key .. ", which " .. localeTools.BASE_LOCALE .. " never defines")
  end
  for _, key in ipairs(sortedKeys(base)) do
    assertTrue(scan.read[key], localeTools.BASE_LOCALE .. " defines " .. key .. ", which no file reads")
  end
end)

test("locale_base_values_wellformed", function()
  local ns = loadAddon({})
  local count = 0
  for key, value in pairs(ns.locales.enUS) do
    count = count + 1
    assertTrue(type(key) == "string" and key:find("^[%u][%u%d_]*$") ~= nil, "key is not UPPER_SNAKE: " .. tostring(key))
    assertTrue(type(value) == "string" and value ~= "", key .. " must be a non-empty string")
    local sig, reason, positional = localeTools.signature(value)
    assertTrue(sig, key .. ": " .. tostring(reason))
    -- The base locale is the one that runs headless, and stock Lua's string.format has
    -- no positional arguments -- those are for translations, in the game client.
    assertTrue(not positional, key .. ": the base locale uses plain placeholders only")
  end
  assertTrue(count > 100, "the base locale defines the addon's strings")
end)

test("locale_missing_key_reads_back_as_its_name", function()
  local ns = loadAddon({})
  -- A typo'd key must render as visible text, never throw inside a render...
  assertEq(ns.L.NO_SUCH_KEY, "NO_SUCH_KEY")
  assertEq(ns.L.NO_SUCH_KEY:format(3), "NO_SUCH_KEY")
  -- ...and the fallback never writes the miss into the table.
  assertEq(rawget(ns.L, "NO_SUCH_KEY"), nil)
end)

test("locale_priority_explicit_then_client_then_english", function()
  -- Priority 3: no translation for this client's language -> English.
  local ns = loadAddon({ setup = function(st) st.locale = "xxXX" end })
  assertEq(ns.GetLocaleCode(), "enUS")
  assertEq(ns.L.SCOPE_WARBAND, "Warband")

  -- Priority 2: the client's language, as soon as a translation for it registers.
  local mine = ns.NewLocale("xxXX")
  mine.SCOPE_WARBAND = "Kriegsmeute"
  assertEq(ns.GetLocaleCode(), "xxXX")
  assertEq(ns.L.SCOPE_WARBAND, "Kriegsmeute")
  assertEq(ns.L.ZONES_TITLE, "Top zones", "a key the translation leaves out stays English")
  assertEq(ns.GetScopes()[#ns.GetScopes()].name, "Kriegsmeute", "seams read the table at call time")

  -- Another language's translation is inert on this client...
  local other = ns.NewLocale("yyYY")
  other.SCOPE_WARBAND = "Bataillon"
  assertEq(ns.L.SCOPE_WARBAND, "Kriegsmeute")

  -- ...until it is chosen explicitly. Priority 1 beats the client's language.
  assertTrue(ns.SetLocale("yyYY"))
  assertEq(ns.GetLocaleCode(), "yyYY")
  assertEq(ns.L.SCOPE_WARBAND, "Bataillon")
  assertTrue(ns.SetLocale("enUS"), "English can be chosen explicitly on a translated client")
  assertEq(ns.L.SCOPE_WARBAND, "Warband")
  assertEq(ns.SetLocale("zzZZ"), false, "an unregistered code is refused")
  assertEq(ns.GetLocaleCode(), "enUS", "... and changes nothing")

  -- Clearing the choice returns to the client's language.
  assertTrue(ns.SetLocale(nil))
  assertEq(ns.GetLocaleCode(), "xxXX")
  local codes = table.concat(ns.GetLocaleCodes(), ",")
  assertTrue(codes:find("enUS", 1, true) and codes:find("xxXX,yyYY", 1, true), "registered codes, sorted: " .. codes)
end)

test("locale_codes_can_share_a_translation", function()
  local ns = loadAddon({})
  local shared = ns.NewLocale("xxXX", "yyYY")
  shared.SCOPE_WARBAND = "Banda"
  assertEq(ns.locales.xxXX, ns.locales.yyYY, "one table serves both client codes")
  assertTrue(ns.SetLocale("yyYY"))
  assertEq(ns.L.SCOPE_WARBAND, "Banda")
end)

test("locale_listeners_follow_the_active_locale", function()
  -- ns.OnLocale keeps the strings handed to the game at file load (the Key Bindings
  -- label, the New-session prompt) in step with an explicit choice applied later.
  local ns = loadAddon({})
  local seen = {}
  ns.OnLocale(function() seen[#seen + 1] = ns.L.SCOPE_WARBAND end)
  assertEq(#seen, 1, "runs once right away")
  assertEq(seen[1], "Warband")
  local other = ns.NewLocale("xxXX")
  other.SCOPE_WARBAND = "Kriegsmeute"
  assertEq(#seen, 1, "another client's translation registering changes nothing")
  ns.SetLocale("xxXX")
  assertEq(seen[2], "Kriegsmeute", "runs again when the active locale changes")
  ns.SetLocale("xxXX")
  assertEq(#seen, 2, "... and not when it stays the same")
  ns.SetLocale(nil)
  assertEq(seen[3], "Warband")
end)

test("plural_matches_the_old_inline_rule", function()
  -- The oracle is the expression the footers used before ns.Plural existed.
  local ns = loadAddon({})
  for _, n in ipairs({ 0, 1, 2, 21, 101 }) do
    assertEq(ns.Plural(n, ns.L.CASTS_ONE, ns.L.CASTS_MANY), ("%d %s"):format(n, n == 1 and "cast" or "casts"))
    assertEq(ns.Plural(n, ns.L.CATCHES_ONE, ns.L.CATCHES_MANY), ("%d %s"):format(n, n == 1 and "catch" or "catches"))
  end
end)

test("format_number_matches_the_old_ui_helper", function()
  -- Verbatim copy of UI.lua's fmtNum as it was before ns.FormatNumber replaced it.
  local function oldFmtNum(n)
    n = n or 0
    local s = tostring(math.floor(n + 0.5))
    local sign, digits = s:match("^(%-?)(%d+)$")
    if not digits then return s end
    digits = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
    return sign .. digits
  end
  local ns = loadAddon({})
  local samples = { 0, 1, 12, 999, 1000, 1234, 12345, 123456, 1234567, 1234567890,
    -1, -999, -1000, -1234567, 0.4, 0.5, 999.5, 1234.49, 1e15, 1e16 }
  for _, n in ipairs(samples) do
    assertEq(ns.FormatNumber(n), oldFmtNum(n), "n = " .. tostring(n))
  end
  for n = 0, 250000, 137 do
    assertEq(ns.FormatNumber(n), oldFmtNum(n), "n = " .. n)
  end
  assertEq(ns.FormatNumber(nil), oldFmtNum(nil), "nil counts as zero")
  assertEq(ns.FormatNumber(1234567), "1,234,567")
end)

test("format_number_uses_the_locale_separator", function()
  local ns = loadAddon({})
  local T = ns.NewLocale("xxXX")
  ns.SetLocale("xxXX")
  assertEq(ns.FormatNumber(1234567), "1,234,567", "not translated: the English separator")
  T.THOUSANDS_SEPARATOR = "."
  assertEq(ns.FormatNumber(1234567), "1.234.567")
  assertEq(ns.FormatNumber(-1234), "-1.234")
  T.THOUSANDS_SEPARATOR = "\226\128\175"  -- a multi-byte separator (narrow no-break space)
  assertEq(ns.FormatNumber(1234567), "1\226\128\175234\226\128\175567")
  T.THOUSANDS_SEPARATOR = "%"             -- a pattern-special character is taken literally
  assertEq(ns.FormatNumber(1234), "1%234")
  T.THOUSANDS_SEPARATOR = ""              -- no grouping; must not hang
  assertEq(ns.FormatNumber(1234567), "1234567")
end)

-- ---------------------------------------------------------------------------
-- A translated client. The stand-in translation is built from the base locale itself:
-- every ASCII letter becomes "#", placeholders survive in place. Any letter that still
-- shows up afterwards did not come from the string table.
-- ---------------------------------------------------------------------------

local function standIn(value)
  local parts, pos = {}, 1
  while true do
    local s, e = value:find("%%[%d%.]*%a", pos)
    parts[#parts + 1] = (value:sub(pos, (s or 0) - 1):gsub("%a", "#"))
    if not s then break end
    parts[#parts + 1] = value:sub(s, e)
    pos = e + 1
  end
  return table.concat(parts)
end

-- A loadAddon opts.locale hook that registers the stand-in under `code`, exactly where
-- a real Locales/<code>.lua would load. P (optional) receives the translated table.
local function standInLocale(code, P)
  return function(ns)
    local T = ns.NewLocale(code)
    for key, value in pairs(ns.locales.enUS) do
      T[key] = standIn(value)
      if P then P[key] = T[key] end
    end
  end
end

-- Fails when `text` still shows a letter once the brand, the color codes, and the given
-- tokens (a slash word the player typed, a stubbed value) are taken out.
local function assertNoEnglish(text, where, ...)
  local s = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("Fish & Tips", "")
  for i = 1, select("#", ...) do
    local token = select(i, ...)
    if token then s = s:gsub(token, "", 1) end
  end
  local leak = s:match("%a[%a ']*")
  if leak then
    error(where .. ': "' .. leak .. '" is displayed without going through the string table', 2)
  end
end

test("locale_translation_reaches_every_displayed_string", function()
  -- Everything the harness-loaded files can display, under the stand-in. The other
  -- files see the table through a proxy that records which keys they ever read.
  local P, used = {}, {}
  local function hook(ns)
    standInLocale("xxXX", P)(ns)
    local real = ns.L
    ns.L = setmetatable({}, { __index = function(_, key)
      used[key] = true
      return real[key]
    end })
  end
  local function world(db)
    return loadAddon({ locale = hook, db = db, setup = function(st)
      st.locale = "xxXX"
      st.installSettingsPanel()
    end })
  end

  -- ---- seam labels and number formatting
  local ns, S = world()
  assertEq(ns.GetLocaleCode(), "xxXX")
  assertEq(ns.GetScopes()[#ns.GetScopes()].name, P.SCOPE_WARBAND)
  assertNoEnglish(P.SCOPE_WARBAND, "the Warband scope")
  assertEq(ns.FormatNumber(1234), "1,234")

  -- ---- the options panel: every label, tooltip, dropdown choice, slider value, header
  for _, c in ipairs(S.panel.controls) do
    assertNoEnglish(c.name, c.key .. " label")
    assertNoEnglish(c.tooltip, c.key .. " tooltip")
    if c.kind == "dropdown" then
      for _, o in ipairs(c.options()) do assertNoEnglish(o.label, c.key .. " choice") end
    end
    if c.sliderOptions then
      assertNoEnglish(c.sliderOptions.formatter(c.sliderOptions.min), c.key .. " slider value")
    end
  end
  assertTrue(#S.panel.headers >= 8, "section headers plus the two footer lines")
  for _, h in ipairs(S.panel.headers) do
    assertNoEnglish(h, "panel header", "test")  -- the stubbed version / donate value
  end

  -- ---- every /ft setting reply (the typed word is a command token and stays as typed)
  local function reply(msg, token)
    assertNoEnglish(slash(S, msg), "/ft " .. msg, token)
  end
  reply("cast key", "key")
  reply("session zone", "zone")
  reply("autoloot off", "off")
  reply("alerts off", "off")
  reply("alerts epic", "epic")
  reply("alerts value on", "on")
  reply("alerts value 250")
  reply("alerts rank off", "off")
  reply("score off", "off")
  reply("junk off", "off")
  reply("junksort off", "off")
  reply("icons off", "off")
  reply("skill always", "always")
  reply("lure always", "always")
  reply("alerts lure off", "off")
  reply("auc off", "off")
  reply("valuesort on", "on")
  reply("theme classic", "classic")

  -- ---- session summaries: singular and plural nouns, without and with a gold value
  local _, S2 = world()
  cast(S2)
  catchFish(S2, 111, 1, 1)
  S2.advance(31 * 60)
  cast(S2)                       -- ends the 1-cast, 1-catch session: the plain summary
  catchFish(S2, 111, 2, 1)
  S2.advance(60)
  cast(S2)
  S2.setPrices({ [111] = 100000 })  -- 10g each
  S2.advance(31 * 60)
  cast(S2)                       -- ends the 2-cast, 2-catch session: the priced summary
  assertEq(#S2.printed, 2, "two summaries printed")
  assertEq(S2.printed[1], PREFIX .. P.CHAT_SESSION_ENDED:format(
    P.CASTS_ONE:format(1), P.CATCHES_ONE:format(1), 5, 12))
  assertEq(S2.printed[2], PREFIX .. P.CHAT_SESSION_ENDED_VALUE:format(
    P.CASTS_MANY:format(2), P.CATCHES_MANY:format(2), 6, 20, 20))
  assertNoEnglish(S2.printed[1], "session summary")
  assertNoEnglish(S2.printed[2], "priced session summary")

  -- ---- the newer-saved-data warning
  local _, S3 = world({ version = 99, chars = {} })
  assertEq(S3.printed[1], PREFIX .. P.CHAT_NEWER_DATA:format(99, 1))
  assertNoEnglish(S3.printed[1], "newer-data warning")

  -- ---- the report line for a fishing spell the addon doesn't know. The spell's name is
  -- the game's own text.
  local _, S6 = world()
  S6.isFishingLoot = true
  S6.spellNames[424242] = "Angelzauber"
  S6.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 424242)
  catchFish(S6, 111, 1, 1)
  assertEq(S6.printed[1], PREFIX .. P.CHAT_UNKNOWN_FISHING_SPELL:format("Angelzauber", 424242))
  assertNoEnglish(S6.printed[1], "unknown-spell line", "Angelzauber")

  -- ---- the Anglin' Score: a fish's row label and tooltip lines, the total, the rank-up
  -- line and the report line. The rank word and the item link are the game's own text.
  local ns4, S4 = world()
  setFish(ns4, S4, LYNXFISH, "78.3", 2)
  S4.spellDescriptions[TOTAL_SPELL] = totalText("2,143.6")
  S4.spellDescriptions[ns4.ScoringFish[WYRMFISH]] = "a text with no labelled lines"
  cast(S4)
  local rankUp
  ns4.RegisterCatchAlert(function(items) rankUp = items[1].line end)
  hookFish(S4, LYNXFISH)
  setFish(ns4, S4, LYNXFISH, "81.2", 3)
  S4.fire("LOOT_CLOSED")
  assertEq(rankUp, P.ALERT_RANK_UP:format("item:" .. LYNXFISH, "|cff0070ddPike|r", "81.2"))
  assertNoEnglish(rankUp, "rank-up line", "item:" .. LYNXFISH, "Pike")
  assertNoEnglish(ns4.ScoreLabel(ns4.GetFishScore(LYNXFISH)), "a fish's row label", "Pike")
  assertNoEnglish(ns4.ScoreTotalText(ns4.GetScoreTotal()), "the score total")
  local tipLines = ns4.ScoreTooltipLines(LYNXFISH)
  assertEq(#tipLines, 3, "score, rank and this session's gain")
  for _, line in ipairs(tipLines) do
    assertNoEnglish(line.left, "a tooltip label")
    assertNoEnglish(line.right, "a tooltip value", "Pike")
  end
  S4.advance(20)
  cast(S4)
  hookFish(S4, WYRMFISH)
  S4.fire("LOOT_CLOSED")
  assertEq(S4.printed[#S4.printed], PREFIX .. P.CHAT_SCORE_UNREADABLE)
  assertNoEnglish(S4.printed[#S4.printed], "unreadable-journal line")

  -- ---- the Fishing skill line, without and with a bonus. The line's name is the
  -- game's own text.
  S4.skillLines[ns4.FISHING_SKILL_LINE] = { name = "Angeln", rank = 285, modifier = 0, maxRank = 300 }
  assertNoEnglish(ns4.SkillLineText(ns4.GetSkillLine()), "the skill line", "Angeln")
  S4.skillLines[ns4.FISHING_SKILL_LINE].modifier = 8
  assertNoEnglish(ns4.SkillLineText(ns4.GetSkillLine()), "the skill line with a bonus", "Angeln")

  -- ---- the lure tag beside it, in its three states, and the two lines about a lure
  local lureSaid = {}
  ns4.RegisterCatchAlert(function(items)
    if items.sound == "lure" then lureSaid[#lureSaid + 1] = items[1].line end
  end)
  local function tag() return (ns4.SkillLureText(ns4.GetSkillLine())) end
  S4.inventory[28] = 244711
  S4.setLure(28, 500)
  assertEq(tag(), P.SKILL_LURE:format(8))
  assertNoEnglish(tag(), "the lure tag")
  S4.setLure(28, 30)
  cast(S4)
  assertEq(tag(), P.SKILL_LURE_SOON)
  assertNoEnglish(tag(), "the lure tag in its last minute")
  S4.advance(31)
  assertEq(tag(), P.SKILL_NO_LURE)
  assertNoEnglish(tag(), "the tag once the lure is gone")
  assertEq(lureSaid[1], P.CHAT_LURE_OUT)
  assertNoEnglish(lureSaid[1], "the lure ran-out line")
  S4.advance(6 * 60)
  cast(S4)  -- fishing resumes after a pause, still without a lure
  assertEq(lureSaid[2], P.CHAT_NO_LURE)
  assertNoEnglish(lureSaid[2], "the no-lure reminder")

  -- ---- Casting.lua: the Key Bindings label, and the line for a binding combat held
  assertEq(_G.BINDING_NAME_FISHTIPSCAST, P.KEYBIND_CAST)
  assertNoEnglish(_G.BINDING_NAME_FISHTIPSCAST, "the binding's label")
  ns4.GetSettings().castMode = "doubleclick"
  S4.fire("GLOBAL_REGION_MOUSE_DOWN", nil, "RightButton")
  S4.advance(0.2)
  S4.fire("GLOBAL_REGION_MOUSE_DOWN", nil, "RightButton")
  S4.inCombat = true
  S4.fire("PLAYER_REGEN_DISABLED")
  assertEq(S4.printed[#S4.printed], PREFIX .. P.CHAT_CAST_STUCK_IN_COMBAT)
  assertNoEnglish(S4.printed[#S4.printed], "the stuck-binding line")

  -- ---- the one string only WoW: Forever shows: its name for the all-characters scope
  local ns5 = loadAddon({ locale = hook, setup = function(st)
    st.forever()
    st.locale = "xxXX"
  end })
  assertEq(ns5.GetScopes()[#ns5.GetScopes()].name, P.SCOPE_ACCOUNT)
  assertNoEnglish(P.SCOPE_ACCOUNT, "the Account scope")

  -- ---- and together they read every key these files use: a key they never read is a
  -- string this test cannot vouch for. (UI.lua can't load here; its keys are covered by
  -- locale_keys_defined_and_used only.)
  local scan = localeTools.scanKeys(root)
  for _, file in ipairs({ "Locale.lua", "Core.lua", "Score.lua", "Skill.lua", "Casting.lua", "Settings.lua" }) do
    for _, key in ipairs(sortedKeys(scan.byFile[file])) do
      assertTrue(used[key], file .. " reads L." .. key .. ", which this test never displays: extend it")
    end
  end
end)

test("locale_saved_choice_applies_before_the_panel_registers", function()
  local P = {}
  local ns, S = loadAddon({
    locale = standInLocale("xxXX", P),
    setup = function(st) st.installSettingsPanel() end,  -- an enUS client
    db = { version = 1, chars = {}, settings = { locale = "xxXX" } },
  })
  assertEq(ns.GetLocaleCode(), "xxXX", "the saved choice wins over the client's language")
  assertEq(S.panel.byKey.autoLoot.name, P.OPT_AUTO_LOOT, "the panel registered in the chosen language")
  assertEq(ns.GetScopes()[#ns.GetScopes()].name, P.SCOPE_WARBAND)
  assertEq(ns.GetSettings().locale, "xxXX", "the choice stays until changed")
end)

test("locale_saved_choice_stale_or_garbage_is_dropped", function()
  local ns = loadAddon({ db = { version = 1, chars = {}, settings = { locale = "zzZZ" } } })
  assertEq(ns.GetLocaleCode(), "enUS", "an unregistered code falls back to the client, then English")
  assertEq(ns.GetSettings().locale, nil, "... and is cleared")
  assertEq(ns.L.SCOPE_WARBAND, "Warband")
  local ns2 = loadAddon({ db = { version = 1, chars = {}, settings = { locale = 42 } } })
  assertEq(ns2.GetSettings().locale, nil, "type garbage is cleared")
  assertEq(ns2.GetLocaleCode(), "enUS")
  local ns3 = loadAddon({})
  assertEq(_G.FishTipsDB.settings.locale, nil, "nothing is stored unless a choice is made")
  assertEq(ns3.GetLocaleCode(), "enUS")
end)

test("locale_slash_command", function()
  local P = {}
  local ns, S = loadAddon({ locale = standInLocale("xxXX", P) })
  local choices = table.concat(ns.GetLocaleCodes(), " | ") .. " | default"
  assertEq(slash(S, "locale"), PREFIX .. "locale: " .. choices .. "  (showing enUS, set to default)")
  assertEq(slash(S, "locale xxXX"), PREFIX .. "locale: xxXX. /reload to apply.",
    "the code matches case-insensitively and is stored in its real spelling")
  assertEq(ns.GetSettings().locale, "xxXX")
  assertEq(ns.L.SCOPE_WARBAND, "Warband", "nothing switches until the reload")
  -- The reload: the same SavedVariables, a fresh addon world.
  local ns2, S2 = loadAddon({ locale = standInLocale("xxXX"), db = deepCopy(_G.FishTipsDB) })
  assertEq(ns2.L.SCOPE_WARBAND, P.SCOPE_WARBAND, "after the reload the choice is in effect")
  assertEq(slash(S2, "locale"), PREFIX .. "locale: " .. choices .. "  (showing xxXX, set to xxXX)")
  assertEq(slash(S2, "locale klingon"), PREFIX .. "locale: no translation 'klingon'. Available: " .. choices)
  assertEq(ns2.GetSettings().locale, "xxXX", "a refused code changes nothing")
  assertEq(slash(S2, "locale enUS"), PREFIX .. "locale: enUS. /reload to apply.")
  assertEq(ns2.GetSettings().locale, "enUS", "English can be set explicitly")
  assertEq(slash(S2, "locale default"),
    PREFIX .. "locale: default (the game client's language). /reload to apply.")
  assertEq(ns2.GetSettings().locale, nil)
  local ns3 = loadAddon({ locale = standInLocale("xxXX"), db = deepCopy(_G.FishTipsDB) })
  assertEq(ns3.GetLocaleCode(), "enUS", "back to the client's language")
end)

test("stored_data_is_identical_in_every_language", function()
  -- Only display text is localized: the same outing must store identical data whatever
  -- language the text renders in.
  local english, SE = storedDataAfterOuting({})
  assertTrue(summaryLine(SE) ~= nil, "the English run printed the English summary")

  local P = {}
  local translated, ST = storedDataAfterOuting({
    locale = standInLocale("xxXX", P),
    setup = function(st) st.locale = "xxXX" end,
  })
  assertTrue(summaryLine(ST) == nil, "the translated run printed no English summary")
  assertTrue(summaryLine(ST, P.CHAT_SESSION_ENDED:match("^[^%%]+")) ~= nil, "... it printed the translated one")
  assertTrue(deepEqual(translated, english), "a translation changes nothing that is stored")

  -- Saved settings make this a player who updated, so the seen options are seeded as the
  -- English run's first install left them.
  local chosen = storedDataAfterOuting({
    locale = standInLocale("xxXX"),
    db = { version = 1, chars = {}, settings = {
      locale = "xxXX", seenOptions = deepCopy(english.settings.seenOptions),
    } },
  })
  assertEq(chosen.settings.locale, "xxXX")
  chosen.settings.locale = nil  -- the saved choice itself is the only difference
  assertTrue(deepEqual(chosen, english), "an explicit choice changes nothing else that is stored")
end)

-- ---------------------------------------------------------------------------
-- Translation files
-- ---------------------------------------------------------------------------

test("locale_translation_check_catches_mistakes", function()
  local check = localeTools.checkTranslation
  local base = { BAGS = "bags %d", ALT = "%s %d", PLAIN = "plain", DELAY = "%.2fs" }
  -- Reworded, reordered through the positional form, a changed precision, and the
  -- game's plural escape: all fine.
  assertEq(#check(base, {
    BAGS = "%d |4Tasche:Taschen;",
    ALT = "%2$d \195\151 %1$s",
    PLAIN = "schlicht",
    DELAY = "%.1f Sek.",
  }), 0)
  assertEq(check(base, { BAGZ = "Taschen %d" })[1], "BAGZ: not a key of the base locale")
  assertEq(#check(base, { BAGS = "Taschen" }), 1, "a dropped placeholder")
  assertEq(#check(base, { BAGS = "Taschen %s" }), 1, "a placeholder of the wrong kind")
  assertEq(#check(base, { ALT = "%d %s" }), 1, "reordered without the positional form")
  assertEq(#check(base, { ALT = "%1$s %1$s" }), 1, "an argument used twice, one lost")
  assertEq(#check(base, { ALT = "%2$d %s" }), 1, "positional and plain placeholders mixed")
  assertEq(#check(base, { PLAIN = "100% schlicht" }), 1, "a stray percent sign")
  assertEq(#check(base, { PLAIN = "100%% schlicht" }), 0, "an escaped percent sign is fine")
  assertEq(#check(base, { PLAIN = "" }), 1, "an empty value")
  assertEq(#check(base, { PLAIN = true }), 1, "a non-string value")
end)

test("locale_translation_files_valid", function()
  -- Every Locales/xxXX.lua the TOC lists besides the base: it registers the client
  -- language its file name promises and assigns only base keys, placeholders intact.
  -- (No translation ships yet, so today this loop has nothing to visit -- the first one
  -- added to the TOC is checked from then on.)
  for _, file in ipairs(localeTools.tocFiles(root)) do
    local code = file:match("^Locales/(%w+)%.lua$")
    if code and file ~= localeTools.BASE_LOCALE then
      assertTrue(localeTools.LOCALE_CODES[code], file .. ": '" .. code .. "' is not a client language code")
      stubs.install()
      local ns = {}
      assert(loadfile(root .. "Locale.lua"))("FishTips", ns)
      assert(loadfile(root .. localeTools.BASE_LOCALE))("FishTips", ns)
      local base = deepCopy(ns.locales.enUS)
      assert(loadfile(root .. file))("FishTips", ns)
      local overlay = ns.locales[code]
      assertTrue(type(overlay) == "table" and next(overlay) ~= nil,
        file .. " must register '" .. code .. "' and translate something")
      assertTrue(overlay ~= ns.locales.enUS and deepEqual(ns.locales.enUS, base),
        file .. " must not write into the base locale")
      for registered in pairs(ns.locales) do
        assertTrue(localeTools.LOCALE_CODES[registered],
          file .. " registers '" .. tostring(registered) .. "', which is not a client language code")
      end
      assertEq(table.concat(localeTools.checkTranslation(base, overlay), " | "), "", file)
    end
  end
end)

-- ---------------------------------------------------------------------------
-- Exact-shape pins: literal comparisons of what the data layer hands out and stores,
-- so an accidental extra field, a reordered step or a changed default shows up as a
-- named difference instead of slipping past a field-by-field check.
-- ---------------------------------------------------------------------------

-- Where two values first differ, as a readable path ("value.session.casts: expected 1,
-- got 2"), or nil when they are the same.
local function firstDifference(got, want, path)
  path = path or "value"
  if type(got) ~= "table" or type(want) ~= "table" then
    if got ~= want then
      return path .. ": expected " .. tostring(want) .. ", got " .. tostring(got)
    end
    return nil
  end
  for k, v in pairs(want) do
    local d = firstDifference(got[k], v, path .. "." .. tostring(k))
    if d then return d end
  end
  for k in pairs(got) do
    if want[k] == nil then
      return path .. "." .. tostring(k) .. ": unexpected (" .. tostring(got[k]) .. ")"
    end
  end
  return nil
end

local function assertSame(got, want, msg)
  local d = firstDifference(got, want)
  if d then fail((msg and msg .. ": " or "") .. d) end
end

-- The settings a fresh install starts with. A key whose default is nil is absent.
local DEFAULT_SETTINGS = {
  theme = "blend", statMode = "session", showMinimap = false, minimapAngle = 200,
  castMode = "off", castDelay = 0.3, autoLoot = true,
  catchAlerts = true, alertQuality = "rare", valueAlerts = false, alertValueGold = 100,
  anglinScore = true, rankSound = false,
  sessionEnd = "idle", sessionIdleMinutes = 30, sessionPause = true, sessionGraceMinutes = 5,
  autoHide = true, includeJunk = true, sortJunkLast = true, listIcons = true,
  fishingSkill = "untilmaxed", lureReminders = "auto", lureSound = true,
  auctionatorPrices = true, sortByValue = false, priceDetail = "gold", autoOpen = "full", demo = false,
  uiShown = false, uiCollapsed = false,
  -- Every option is new to this player, so the ones a NEW label is for count as seen.
  seenOptions = { lureReminders = true, lureSound = true, sortByValue = true },
}

-- What storedDataAfterOuting leaves for the character: the lifetime history of all
-- three casts, and the fresh session the idle end started (one cast, one catch).
local OUTING_CHARACTER = {
  lifetime = { casts = 3, zones = {
    Zone1 = { mapID = 1500, subs = { SubA = { mapID = 1500, items = {
      [111] = { count = 2, name = "FishA", quality = 1, link = "item:111" },
    } } } },
    Zone2 = { mapID = 1600, subs = { SubB = { mapID = 1600, items = {
      [222] = { count = 1, name = "Junk", quality = 0, link = "item:222" },
      [111] = { count = 1, name = "Item111", quality = 1, link = "item:111" },
    } } } },
  } },
  session = {
    casts = 1, activeTime = 0,
    lastCastAt = 2950, lastCastEpoch = 1720001950, lastCastZone = "Zone2",
    zones = { Zone2 = { mapID = 1600, subs = { SubB = { mapID = 1600, items = {
      [111] = { count = 1, name = "Item111", quality = 1, link = "item:111" },
    } } } } },
  },
}

-- The events Core's own frame listens to (the first frame created).
local CORE_EVENTS = {
  ADDON_LOADED = true, PLAYER_LOGIN = true, PLAYER_ENTERING_WORLD = true,
  ZONE_CHANGED = true, ZONE_CHANGED_NEW_AREA = true, ZONE_CHANGED_INDOORS = true,
  UNIT_SPELLCAST_CHANNEL_START = true, UNIT_SPELLCAST_CHANNEL_STOP = true,
  UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_FAILED = true,
  LOOT_READY = true, LOOT_OPENED = true, LOOT_CLOSED = true,
}

test("item_rows_have_exactly_these_fields", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, name = "FishA", quantity = 2, quality = 3 } })
  S.fire("LOOT_READY", false)
  assertSame(ns.GetSessionItems(key), {
    { itemID = 111, count = 2, name = "FishA", quality = 3, link = "item:111", isNew = true },
  }, "session rows")
  assertSame(ns.GetLocationItems(key, "lifetime", "Zone1", "SubA"), {
    { itemID = 111, count = 2, name = "FishA", quality = 3, link = "item:111" },
  }, "lifetime rows")
end)

test("alert_payload_is_exact_and_follows_the_repaint", function()
  local ns, S = loadFishing()
  local log, payload = {}, nil
  ns.RegisterRefresh(function() log[#log + 1] = "repaint" end)
  ns.RegisterCatchAlert(function(items)
    log[#log + 1] = "alert"
    payload = deepCopy(items)
  end)
  S.setLoot({
    { itemID = 111, name = "BlueA", quantity = 2, quality = 3 },
    { itemID = 222, name = "BlueB", quantity = 1, quality = 3 },
  })
  S.fire("LOOT_READY", false)
  assertEq(table.concat(log, ","), "repaint,alert", "the catch is on screen before it is announced")
  -- Slots are read last to first, so the payload lists them in that order.
  assertSame(payload, {
    { itemID = 222, name = "BlueB", link = "item:222", quality = 3, count = 1 },
    { itemID = 111, name = "BlueA", link = "item:111", quality = 3, count = 2 },
  }, "alert payload")
end)

test("value_alert_payload_is_exact", function()
  local ns, S = loadFishing({ setup = function(st) st.setPrices({ [111] = 1500000 }) end })
  ns.GetSettings().valueAlerts = true
  local payload
  ns.RegisterCatchAlert(function(items) payload = deepCopy(items) end)
  S.setLoot({ { itemID = 111, name = "WhiteFish", quantity = 2, quality = 1 } })
  S.fire("LOOT_READY", false)
  assertSame(payload, {
    { itemID = 111, name = "WhiteFish", link = "item:111", quality = 1, count = 2, value = 3000000 },
  }, "value alert payload")
end)

test("notifiers_reach_every_subscriber_in_order", function()
  local ns = loadAddon({})
  local log = {}
  local function sub(tag) return function() log[#log + 1] = tag end end
  ns.RegisterRefresh(sub("r1")); ns.RegisterRefresh(sub("r2"))
  ns.RegisterFishingStart(sub("f1")); ns.RegisterFishingStart(sub("f2"))
  ns.RegisterSessionPause(sub("p1")); ns.RegisterSessionPause(sub("p2"))
  ns.RegisterCatchAlert(sub("a1")); ns.RegisterCatchAlert(sub("a2"))
  ns.FireRefresh(); ns.FireFishingStart(); ns.FireSessionPause(); ns.FireCatchAlert({})
  assertEq(table.concat(log, ","), "r1,r2,f1,f2,p1,p2,a1,a2")
end)

test("core_listens_to_exactly_these_events", function()
  local _, S = loadAddon({})
  assertSame(S.frames[1].events, CORE_EVENTS, "Core's frame")
end)

test("fishing_start_fires_for_a_fishing_channel_only", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  local starts = 0
  ns.RegisterFishingStart(function() starts = starts + 1 end)
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 12345)   -- some other channel
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "target", nil, 131476)  -- someone else fishing
  assertEq(starts, 0, "neither is the player fishing")
  assertEq(ns.GetTotals(key, "session").casts, 0, "and neither counts as a cast")
  cast(S)
  assertEq(starts, 1, "the player's fishing channel does")
  assertEq(ns.GetTotals(key, "session").casts, 1)
end)

-- The order a cast is handled in: it is counted, and the session boundary judged, before
-- any fishing-start subscriber runs.
test("cast_is_counted_before_fishing_start_subscribers_run", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  local seen = {}
  ns.RegisterFishingStart(function() seen[#seen + 1] = ns.GetTotals(key, "session").casts end)
  cast(S)
  cast(S)
  assertSame(seen, { 1, 2 }, "each call sees its own cast already counted")
end)

test("failed_loot_gate_does_not_use_up_the_window", function()
  local ns, S = loadAddon({})  -- no fishing channel, and IsFishingLoot() says no
  local key = ns.CharKey()
  S.setLoot({ { itemID = 111, quantity = 1 } })
  S.fire("LOOT_READY", true)
  assertEq(ns.GetTotals(key, "session").catches, 0, "not fishing loot yet")
  S.isFishingLoot = true
  S.fire("LOOT_OPENED", true)
  assertEq(ns.GetTotals(key, "session").catches, 1, "the fallback event still gets its chance")
end)

test("currency_slot_is_looted_but_not_recorded", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  local alerts = 0
  ns.RegisterCatchAlert(function() alerts = alerts + 1 end)
  -- A link the client resolves to no item ID: a currency slot.
  S.setLoot({
    { link = "currency:1", name = "Venom", quality = 4 },
    { itemID = 111, quantity = 1, quality = 1 },
  })
  S.fire("LOOT_READY", false)
  assertEq(ns.GetTotals(key, "session").catches, 1, "only the item is a catch")
  assertEq(S.lootSlotCalls, 2, "both slots are looted")
  assertEq(alerts, 0, "an untracked slot can't alert, whatever its quality")
end)

test("restore_sanitizes_known_fields_and_keeps_unknown_ones", function()
  local snap = {
    zones = {}, casts = "x", activeTime = {}, lastCastEpoch = "y", lastCastZone = 5,
    lastCastAt = 123, futureField = 1,
  }
  local ns = loadAddon({ db = { version = 1, chars = { ["Tester-TestRealm"] = { session = snap } } } })
  local restored = _G.FishTipsDB.chars["Tester-TestRealm"].session
  assertTrue(restored == snap, "the snapshot is restored in place, not copied")
  assertSame(restored, { zones = {}, casts = 0, activeTime = 0, futureField = 1 }, "restored snapshot")
  assertEq(ns.GetTotals(ns.CharKey(), "session").casts, 0)
end)

test("restore_discards_a_snapshot_without_a_zones_table", function()
  loadAddon({ db = { version = 1, chars = { ["Tester-TestRealm"] = { session = { zones = "bad", casts = 3 } } } } })
  assertEq(_G.FishTipsDB.chars["Tester-TestRealm"].session, nil)
end)

test("reset_session_clears_the_snapshot_and_repaints_once", function()
  local ns, S = loadFishing()
  local key = ns.CharKey()
  catchFish(S, 111, 2, 1)
  assertTrue(_G.FishTipsDB.chars[key].session ~= nil, "a live session is linked into the saved data")
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  ns.ResetSession()
  assertEq(_G.FishTipsDB.chars[key].session, nil, "the snapshot is gone")
  assertEq(repaints, 1)
  assertEq(ns.SessionElapsed(), 0)
  assertEq(ns.GetTotals(key, "session").catches, 0)
  assertEq(ns.GetTotals(key, "lifetime").catches, 2, "the history is untouched")
end)

test("default_settings_are_exactly_these", function()
  local ns = loadAddon({})
  assertSame(ns.GetSettings(), DEFAULT_SETTINGS, "settings")
end)

test("stored_data_after_an_outing_is_exactly_this", function()
  local db = storedDataAfterOuting({})
  assertSame(db.chars, { ["Tester-TestRealm"] = OUTING_CHARACTER }, "chars")
  local settings = deepCopy(DEFAULT_SETTINGS)
  settings.alertQuality, settings.includeJunk = "epic", false  -- the outing's two slash commands
  assertSame(db, {
    version = 1, addonVersion = "test", settings = settings,
    chars = { ["Tester-TestRealm"] = OUTING_CHARACTER },
  }, "saved data")
end)

test("current_location_has_exactly_these_fields", function()
  local ns, S = loadAddon({})
  assertSame(ns.GetCurrentLocation(),
    { zone = "Zone1", subZone = "SubA", isSpecialPool = false, mapID = 1500 }, "location")
  S.zone = ""
  assertEq(ns.GetCurrentLocation().zone, "Unknown", "an empty zone name reads as unknown")
end)

test("demo_backs_the_read_seams_and_never_the_store", function()
  local ns, S = loadFishing()
  catchFish(S, 111, 1, 1)
  ns.SetDemo(true)
  assertEq(ns.GetSessionScope(), "Nariel-Silvermoon")
  assertEq(ns.SessionElapsed(), 900)
  assertSame(ns.GetCurrentLocation(),
    { zone = "Voidstorm", subZone = "Den of Predaxas", isSpecialPool = true, mapID = 2405 }, "demo location")
  assertEq(ns.GetTotals("Nariel-Silvermoon", "session").casts, 78)
  local rows = ns.GetSessionItems("Nariel-Silvermoon")
  assertEq(#rows, 7)
  assertEq(rows[1].itemID, 238366, "the most-caught fish leads")
  assertEq(rows[1].count, 31)
  assertEq(rows[7].itemID, 990001, "junk sorts last even when it is the most numerous")
  for _, row in ipairs(rows) do assertEq(row.isNew, false, row.name .. " is not new in the demo") end
  -- A real catch made while the demo is showing still goes to the real history.
  catchFish(S, 111, 1, 1)
  assertEq(_G.FishTipsDB.chars["Tester-TestRealm"].lifetime.zones.Zone1.subs.SubA.items[111].count, 2)
  ns.SetDemo(false)
  assertEq(ns.GetSessionScope(), "Tester-TestRealm")
  assertEq(ns.GetCurrentLocation().zone, "Zone1")
end)

test("locale_scan_covers_every_code_file_the_toc_loads", function()
  local scanned = {}
  for _, file in ipairs(localeTools.SOURCE_FILES) do scanned[file] = true end
  for _, file in ipairs(localeTools.tocFiles(root)) do
    if not file:find("^Locales/") then
      assertTrue(scanned[file], file .. " is loaded by the TOC but never scanned for string keys")
    end
  end
end)

-- ---------------------------------------------------------------------------
-- Anglin' Score and catch ranks (Score.lua): reading the Fishing Journal's text,
-- telling what a catch changed, and showing nothing without evidence
-- ---------------------------------------------------------------------------

-- The first two lines of a fish's entry in each client language, with a score filled
-- in and one rank word in its rank color: { score line, rank line, rank, rank word }.
local JOURNAL_LINES = {
  enUS = { "|cff69ccf0Anglin' Score:|r 81.2 points.", "|cff69ccf0Catch Rank:|r |cff0070ddPike|r", 3, "Pike" },
  deDE = { "|cff69ccf0Angelwertung:|r 81,2 Punkte.", "|cff69ccf0Fangrang:|r |cffa335eeHai|r", 4, "Hai" },
  frFR = { "|cff69ccf0Score de pêche :|r 81,2.", "|cff69ccf0Rang de capture :|r |cff0070ddbrochet|r", 3, "brochet" },
  ruRU = { "|cff69ccf0Счет рыбалки:|r 81,2.", "|cff69ccf0Категория улова:|r |cff1eff00пескарь|r", 2, "пескарь" },
  koKR = { "|cff69ccf0강태공 점수:|r 81.2점", "|cff69ccf0어획 등급:|r |cffffffff치어|r", 1, "치어" },
  zhCN = { "|cff69ccf0钓鱼得分：|r81.2分。", "|cff69ccf0捕获等级：|r|cffff8000奖杯鱼|r", 5, "奖杯鱼" },
  zhTW = { "|cff69ccf0釣魚分數：|r81.2分。", "|cff69ccf0漁獲等級：|r|cffffffff孔雀魚|r", 1, "孔雀魚" },
  esES = { "|cff69ccf0Puntuación de pesca:|r 81,2 puntos.", "|cff69ccf0Rango de la captura:|r |cffffffffLebiste|r", 1, "Lebiste" },
  esMX = { "|cff69ccf0Puntaje de pesca:|r 81.2 puntos.", "|cff69ccf0Rango de Rango de la pesca:|r |cffffffffLebiestes|r", 1, "Lebiestes" },
  ptBR = { "|cff69ccf0Pontuação de pescaria:|r 81,2 pontos.", "|cff69ccf0Grau da captura:|r |cffffffffLebiste|r", 1, "Lebiste" },
  itIT = { "|cff69ccf0Punteggio di Pesca:|r 81,2 punti.", "|cff69ccf0Grado di Cattura:|r |cffffffffBavosa|r", 1, "Bavosa" },
}

test("journal_text_reads_the_same_in_every_language", function()
  local ns = loadAddon({})
  local seen = 0
  for code in pairs(localeTools.LOCALE_CODES) do
    local lines = JOURNAL_LINES[code]
    assertTrue(lines, code .. " has journal lines to test")
    seen = seen + 1
    -- Either decimal mark, whichever the client writes.
    for _, mark in ipairs({ ".", "," }) do
      local scoreLine = lines[1]:gsub("81[%.,]2", "81" .. mark .. "2")
      local text = scoreLine .. "\r\n\r\n" .. lines[2] .. "\r\n\r\nLives in 2 zones and 30 pools.\r\n"
      local recognized, score, rank, rankName = ns.ParseJournalText(text)
      assertTrue(recognized, code .. ": the two labelled lines are found")
      assertEq(score, 81.2, code .. " score with a '" .. mark .. "'")
      assertEq(rank, lines[3], code .. " rank, by its color")
      assertEq(rankName, lines[4], code .. " rank word, as the game wrote it")
    end
  end
  assertEq(seen, 11, "every client language")
end)

test("journal_text_of_a_fish_with_no_score_yet", function()
  local ns = loadAddon({})
  local function parse(scoreLine, rankLine)
    return { ns.ParseJournalText(scoreLine .. "\n\n" .. rankLine .. "\n\nA fish from 3 rivers.\n") }
  end
  assertSame(parse("|cff69ccf0Anglin' Score:|r  points.", "|cff69ccf0Catch Rank:|r "),
    { true }, "both values empty")
  assertSame(parse("|cff69ccf0Anglin' Score:|r  points.",
    "|cff69ccf0Catch Rank:|r [|cffffffffGuppy|r][|cff1eff00Minnow|r][|cff0070ddPike|r][|cffa335eeShark|r][|cffff8000Trophy|r]"),
    { true }, "every rank word at once is no rank")
  assertSame(parse("|cff69ccf0Anglin' Score:|r 0 points.", "|cff69ccf0Catch Rank:|r |cffffffffGuppy|r"),
    { true, 0, 1, "Guppy" }, "a zero is read as written; what it means is decided later")
  assertSame(parse("|cff69ccf0Anglin' Score:|r 81.2 points.", "|cff69ccf0Catch Rank:|r |cff123456Whale|r"),
    { true, 81.2 }, "a word in no rank's color is not a rank")
  assertSame(parse("|cff69ccf0Anglin' Score:|r 81.2 points.", "|cff69ccf0Catch Rank:|r |CFF0070DDPike|R"),
    { true, 81.2 }, "the color escape is lowercase |c, as the game writes it")
  assertSame(parse("|cff69ccf0Anglin' Score:|r 81.2 points.", "|cff69ccf0Catch Rank:|r |cff0070DDPike|R"),
    { true, 81.2, 3, "Pike" }, "hex digits and the closing |R in either case")
end)

test("journal_text_in_another_layout_is_not_recognized", function()
  local ns = loadAddon({})
  assertEq(ns.ParseJournalText(""), false)
  assertEq(ns.ParseJournalText("Anglin' Score: 81.2 points.\nCatch Rank: Pike\n"), false, "no colored labels")
  assertEq(ns.ParseJournalText("|cff69ccf0Anglin' Score:|r 81.2 points."), false, "only one labelled line")
  assertEq(ns.ParseJournalText("A new opening line.\n|cff69ccf0Anglin' Score:|r 81.2 points.\n|cff69ccf0Catch Rank:|r |cff0070ddPike|r"),
    false, "the labelled lines no longer come first")
  -- The game's "|n" line break is a line break too.
  assertSame({ ns.ParseJournalText("|cff69ccf0Anglin' Score:|r 81.2 points.|n|cff69ccf0Catch Rank:|r |cff0070ddPike|r") },
    { true, 81.2, 3, "Pike" })
end)

test("journal_numbers_read_in_every_style", function()
  local ns = loadAddon({})
  local function total(s) return ns.ParseJournalTotal(totalText(s)) end
  assertEq(total("2,143.6"), 2143.6)
  assertEq(total("2.143,6"), 2143.6)
  assertEq(total("2 143,6"), 2143.6)
  assertEq(total("2\194\160143,6"), 2143.6, "a no-break space groups thousands")
  assertEq(total("2\226\128\175143,6"), 2143.6, "so does a narrow one")
  assertEq(total("2'143.6"), 2143.6)
  assertEq(total("2143.6"), 2143.6)
  assertEq(total("2143"), 2143)
  assertEq(total("2,143"), 2143, "three digits after the mark: thousands, not decimals")
  assertEq(total("2.143"), 2143)
  assertEq(total("2,800.0"), 2800)
  assertEq(total("81.25"), 81.25)
  assertEq(total("0"), 0)
  assertEq(total(""), nil, "no number at all")
  assertEq(ns.ParseJournalTotal("Catch 28 fish.\n\nNo labelled line here: 2,143.6 points.\n"), nil,
    "only the labelled line is read")
end)

test("scoring_fish_table_is_wellformed", function()
  local ns = loadAddon({})
  local count, spells = 0, {}
  for itemID, spellID in pairs(ns.ScoringFish) do
    count = count + 1
    assertTrue(type(itemID) == "number" and itemID > 0, "item ID " .. tostring(itemID))
    assertTrue(type(spellID) == "number" and spellID > 0, "journal spell of " .. tostring(itemID))
    assertTrue(not spells[spellID], "journal spell " .. tostring(spellID) .. " belongs to one fish")
    spells[spellID] = true
  end
  assertEq(count, 28, "the fish that carry a catch rank")
  assertTrue(not spells[TOTAL_SPELL], "the total's entry is not a fish")
end)

test("scores_load_lazily_at_the_first_cast", function()
  local ns, S = loadAddon({})
  assertEq(#S.frames, 6, "Core's frame, the score reader's, the skill reader's, and Casting's three")
  assertSame(scoreFrame(S).events, {}, "nothing is listened to before it is needed")
  assertEq(#S.spellRequests, 0, "and the client is asked for nothing")
  setFish(ns, S, LYNXFISH, "81.2", 3)
  cast(S)
  assertEq(#S.spellRequests, 29, "every fish's entry and the total, once")
  assertSame(scoreFrame(S).events, { SPELL_TEXT_UPDATE = true, SPELL_DATA_LOAD_RESULT = true },
    "now it listens for the texts")
  assertSame(ns.GetFishScore(LYNXFISH), { score = 81.2, rank = 3, rankName = "Pike" },
    "a text the client already had is read at once")
  S.advance(20)
  cast(S)
  assertEq(#S.spellRequests, 29, "a later cast asks for nothing more")
end)

test("a_score_shows_only_once_the_game_reports_one", function()
  local ns, S = loadFishing()
  local repaints, alerts = 0, 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  ns.RegisterCatchAlert(function() alerts = alerts + 1 end)
  assertEq(ns.HasFishScore(LYNXFISH), false, "no text yet")
  assertEq(ns.GetFishScore(LYNXFISH), nil)
  assertEq(ns.GetScoreTotal(), nil)
  assertEq(ns.ScoreTooltipLines(LYNXFISH), nil)
  setFish(ns, S, LYNXFISH, nil, nil)
  arrive(ns, S, LYNXFISH)
  assertEq(ns.HasFishScore(LYNXFISH), false, "an empty score is no score")
  setFish(ns, S, LYNXFISH, "0", 1)
  arrive(ns, S, LYNXFISH)
  assertEq(ns.HasFishScore(LYNXFISH), false, "neither is a zero")
  setFish(ns, S, LYNXFISH, "81.2", 3)
  arrive(ns, S, LYNXFISH)
  assertEq(ns.HasFishScore(LYNXFISH), true)
  assertEq(ns.HasFishScore(111), false, "a fish outside the journal never has one")
  assertEq(ns.GetFishScore(111), nil)
  assertTrue(repaints >= 1, "a text that arrives repaints the window")
  assertEq(alerts, 0, "and first sight is never an event")
  S.spellDescriptions[TOTAL_SPELL] = totalText("0")
  S.fire("SPELL_TEXT_UPDATE", TOTAL_SPELL)
  assertEq(ns.GetScoreTotal(), nil, "a Warband that has scored nothing is shown no total")
  S.spellDescriptions[TOTAL_SPELL] = totalText("2,143.6")
  S.fire("SPELL_DATA_LOAD_RESULT", TOTAL_SPELL, true)
  assertSame(ns.GetScoreTotal(), { total = 2143.6, goal = 2500, max = 2800 }, "total")
  assertEq(ns.ScoreTotalText(ns.GetScoreTotal()), "2,143.6 / 2,500")
  S.spellDescriptions[TOTAL_SPELL] = totalText("2,612.4")
  S.fire("SPELL_TEXT_UPDATE", TOTAL_SPELL)
  assertSame(ns.GetScoreTotal(), { total = 2612.4, goal = 2800, max = 2800 },
    "past the achievement, the goal is the maximum")
  assertEq(ns.ScoreTotalText(ns.GetScoreTotal()), "2,612.4 / 2,800")
end)

test("the_total_is_there_for_an_empty_session", function()
  -- The total is the Warband's, not the list's: it needs no cast and no catch.
  local ns, S = loadAddon({})
  S.spellDescriptions[TOTAL_SPELL] = totalText("2,143.6")
  assertEq(#ns.GetSessionItems(ns.CharKey()), 0, "nothing cast, nothing caught")
  assertSame(ns.GetScoreTotal(), { total = 2143.6, goal = 2500, max = 2800 }, "total")
  assertEq(#S.spellRequests, 29, "asking for it is what loads the journal")
end)

test("a_catch_that_raises_the_rank_marks_the_gain_and_alerts_once", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, "78.3", 2)
  cast(S)
  local log, payload = {}, nil
  ns.RegisterRefresh(function() log[#log + 1] = "repaint" end)
  ns.RegisterCatchAlert(function(items)
    log[#log + 1] = "alert"
    payload = deepCopy(items)
  end)
  hookFish(S, LYNXFISH, "Lynxfish")
  assertEq(table.concat(log, ","), "repaint", "the catch is on screen; there is nothing to announce yet")
  assertSame(scoreFrame(S).events, {
    SPELL_TEXT_UPDATE = true, SPELL_DATA_LOAD_RESULT = true, LOOT_CLOSED = true, CRITERIA_UPDATE = true,
  }, "the fish is watched")
  setFish(ns, S, LYNXFISH, "81.2", 3)
  S.fire("LOOT_CLOSED")
  assertEq(table.concat(log, ","), "repaint,repaint,alert", "the new score is on screen before it is announced")
  -- Out of the box the rank-up is a chat line only: the payload says to skip the sound.
  assertSame(payload, { silent = true, {
    itemID = LYNXFISH, name = "Lynxfish", link = "item:" .. LYNXFISH, quality = 1,
    rankUp = true, rank = 3, rankName = "Pike", score = 81.2,
    line = "item:" .. LYNXFISH .. " is now |cff0070ddPike|r (81.2)",
  } }, "rank-up payload")
  assertNear(ns.GetFishScore(LYNXFISH, true).gain, 2.9, "this session's gain")
  assertEq(ns.GetFishScore(LYNXFISH).gain, nil, "the gain is given only when asked for")
  assertNear(_G.FishTipsDB.chars["Tester-TestRealm"].session.scoreGain[LYNXFISH], 2.9, "kept with the session")
  assertSame(ns.ScoreTooltipLines(LYNXFISH), {
    { left = "Anglin' Score", right = "81.2 / 100" },
    { left = "Catch Rank", right = "Pike", rank = 3 },
    { left = "This session", right = "+2.9" },
  }, "tooltip lines")
  S.fire("CRITERIA_UPDATE")
  S.fire("SPELL_TEXT_UPDATE", ns.ScoringFish[LYNXFISH])
  assertEq(table.concat(log, ","), "repaint,repaint,alert", "an unchanged text is not announced again")
end)

test("a_gain_without_a_rank_change_is_quiet", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, "78.3", 2)
  cast(S)
  local repaints, alerts = 0, 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  ns.RegisterCatchAlert(function() alerts = alerts + 1 end)
  hookFish(S, LYNXFISH)
  setFish(ns, S, LYNXFISH, "79.0", 2)
  S.fire("CRITERIA_UPDATE")  -- achievement progress moved: the journal is re-read
  assertNear(ns.GetFishScore(LYNXFISH, true).gain, 0.7)
  assertEq(repaints, 2, "the catch, then the new score")
  assertEq(alerts, 0, "no sound and no chat line for a plain gain")
end)

test("the_rank_up_sound_is_opt_in", function()
  -- Whether a rank-up's payload is silent, for a given stored setting.
  local function silentWith(settings)
    local ns, S = loadAddon({ db = { settings = settings } })
    setFish(ns, S, LYNXFISH, "78.3", 2)
    cast(S)
    local fires, silent, line = 0, nil, nil
    ns.RegisterCatchAlert(function(items)
      fires = fires + 1
      silent, line = items.silent, items[1].line
    end)
    hookFish(S, LYNXFISH)
    setFish(ns, S, LYNXFISH, "81.2", 3)
    S.fire("LOOT_CLOSED")
    assertEq(fires, 1, "the rank-up is announced either way")
    assertEq(line, "item:" .. LYNXFISH .. " is now |cff0070ddPike|r (81.2)", "with its chat line")
    return silent
  end
  assertEq(silentWith({}), true, "no sound out of the box")
  assertEq(silentWith({ rankSound = true }), nil, "the sound plays once it is turned on")
  assertEq(silentWith({ rankSound = "yes" }), true, "a malformed setting reads as off")
end)

test("a_catch_alert_is_never_marked_silent", function()
  local ns, S = loadFishing()
  local payload
  ns.RegisterCatchAlert(function(items) payload = items end)
  S.setLoot({ { itemID = 111, name = "BlueFish", quantity = 1, quality = 3 } })
  S.fire("LOOT_READY", false)
  assertEq(payload.silent, nil, "a rare catch always sounds")
end)

test("a_rise_nobody_fished_for_is_not_a_gain", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, "50.0", 1)
  cast(S)
  local alerts = 0
  ns.RegisterCatchAlert(function() alerts = alerts + 1 end)
  setFish(ns, S, LYNXFISH, "81.2", 3)  -- an old text replaced by the current one, say
  arrive(ns, S, LYNXFISH)
  assertEq(ns.GetFishScore(LYNXFISH).score, 81.2, "the new value is shown")
  assertEq(ns.GetFishScore(LYNXFISH, true).gain, nil, "but it is nobody's gain")
  assertEq(alerts, 0)
  assertEq(_G.FishTipsDB.chars["Tester-TestRealm"].session.scoreGain, nil)
end)

test("a_late_update_still_credits_the_fish_it_belongs_to", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, "78.3", 2)
  setFish(ns, S, WYRMFISH, "60.0", 1)
  cast(S)
  hookFish(S, LYNXFISH)
  S.fire("LOOT_CLOSED")  -- the journal hasn't caught up with the catch yet
  assertEq(ns.GetFishScore(LYNXFISH, true).gain, nil)
  S.advance(20)
  cast(S)
  hookFish(S, WYRMFISH)
  setFish(ns, S, LYNXFISH, "79.0", 2)  -- only now does the first catch show
  S.fire("LOOT_CLOSED")
  assertNear(ns.GetFishScore(LYNXFISH, true).gain, 0.7, "the fish whose score rose gets the gain")
  assertEq(ns.GetFishScore(WYRMFISH, true).gain, nil, "not the fish caught last")
end)

test("a_first_catch_alerts_only_above_the_lowest_rank", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, nil, nil)
  setFish(ns, S, WYRMFISH, nil, nil)
  cast(S)
  local alerted = {}
  ns.RegisterCatchAlert(function(items)
    for _, it in ipairs(items) do alerted[#alerted + 1] = it.itemID end
  end)
  hookFish(S, LYNXFISH)
  setFish(ns, S, LYNXFISH, "43.5", 1)
  S.fire("LOOT_CLOSED")
  assertEq(#alerted, 0, "the lowest rank is where every fish starts")
  assertEq(ns.GetFishScore(LYNXFISH).score, 43.5)
  assertEq(ns.GetFishScore(LYNXFISH, true).gain, nil, "a first score is not a gain")
  S.advance(20)
  cast(S)
  hookFish(S, WYRMFISH)
  setFish(ns, S, WYRMFISH, "82.0", 3)
  S.fire("LOOT_CLOSED")
  assertSame(alerted, { WYRMFISH }, "landing above it is news")
end)

test("a_catch_is_watched_for_two_casts", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, "78.3", 2)
  cast(S)
  hookFish(S, LYNXFISH)
  S.fire("LOOT_CLOSED")
  cast(S)
  assertTrue(scoreFrame(S).events.CRITERIA_UPDATE, "still watched after one cast")
  cast(S)
  assertSame(scoreFrame(S).events, { SPELL_TEXT_UPDATE = true, SPELL_DATA_LOAD_RESULT = true },
    "let go after the second")
  setFish(ns, S, LYNXFISH, "79.0", 2)
  arrive(ns, S, LYNXFISH)
  assertEq(ns.GetFishScore(LYNXFISH, true).gain, nil, "a rise this late is no longer the catch's")
end)

test("an_unreadable_journal_text_asks_for_a_report_once", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, nil, nil)
  S.spellDescriptions[ns.ScoringFish[WYRMFISH]] = "Anglin' Score: 81.2 points.\nCatch Rank: Pike\n"
  cast(S)
  hookFish(S, LYNXFISH)
  S.fire("LOOT_CLOSED")
  assertEq(#S.printed, 0, "an empty score in a known layout is not a fault")
  S.advance(20)
  cast(S)
  assertEq(#S.printed, 0, "and an unread fish nobody caught proves nothing")
  hookFish(S, WYRMFISH)
  S.fire("LOOT_CLOSED")
  assertEq(#S.printed, 1)
  assertEq(S.printed[1], PREFIX .. "couldn't read a fish's Anglin' Score from the Fishing Journal. "
    .. "This shouldn't happen -- please report it so we can look into it.")
  S.advance(20)
  cast(S)
  hookFish(S, WYRMFISH)
  S.fire("LOOT_CLOSED")
  assertEq(#S.printed, 1, "once per login")
  assertEq(ns.HasFishScore(WYRMFISH), false, "and nothing is shown for it")
end)

test("a_text_the_client_wont_hand_out_is_skipped", function()
  local ns, S = loadAddon({})
  local SECRET = {}
  _G.issecretvalue = function(v) return v == SECRET end
  S.spellDescriptions[ns.ScoringFish[LYNXFISH]] = SECRET
  cast(S)
  assertEq(ns.HasFishScore(LYNXFISH), false)
  S.fire("SPELL_TEXT_UPDATE", SECRET)  -- a spell ID that is secret is left alone too
  assertEq(ns.HasFishScore(LYNXFISH), false)
  _G.issecretvalue = nil
end)

test("score_gains_survive_a_reload_and_end_with_the_session", function()
  local ns, S = loadAddon({})
  setFish(ns, S, LYNXFISH, "78.3", 2)
  cast(S)
  hookFish(S, LYNXFISH)
  setFish(ns, S, LYNXFISH, "79.0", 2)
  S.fire("LOOT_CLOSED")
  local saved = deepCopy(_G.FishTipsDB)
  local ns2, S2 = loadAddon({ db = saved })  -- a /reload: the saved data comes back
  assertNear(ns2.GetScoreGain(LYNXFISH), 0.7, "restored with the session")
  setFish(ns2, S2, LYNXFISH, "79.0", 2)
  assertNear(ns2.GetFishScore(LYNXFISH, true).gain, 0.7, "the marker is back on the row")
  ns2.ResetSession()
  assertEq(ns2.GetScoreGain(LYNXFISH), nil, "a new session starts without it")
  assertEq(ns2.GetFishScore(LYNXFISH, true).gain, nil)
end)

test("restore_drops_malformed_score_gains", function()
  local function restored(scoreGain)
    loadAddon({ db = { version = 1, chars = {
      ["Tester-TestRealm"] = { session = { zones = {}, scoreGain = scoreGain } },
    } } })
    return _G.FishTipsDB.chars["Tester-TestRealm"].session.scoreGain
  end
  assertEq(restored("x"), nil)
  assertSame(restored({ [LYNXFISH] = 1.5, [WYRMFISH] = "a", name = 2 }), { [LYNXFISH] = 1.5 }, "score gains")
end)

test("score_text_formats", function()
  local ns = loadAddon({})
  assertEq(ns.FormatScore(81.2), "81.2")
  assertEq(ns.FormatScore(100), "100.0")
  assertEq(ns.FormatScore(99.96), "100.0", "rounds up into the next whole number")
  assertEq(ns.FormatScore(2143.6), "2,143.6")
  assertEq(ns.FormatScore(2.9000000000000057), "2.9", "a gain computed from two scores")
  assertEq(ns.ScoreLabel({ score = 81.2, rank = 3, rankName = "Pike" }), "Pike 81.2")
  assertEq(ns.ScoreLabel({ score = 100, rank = 5, rankName = "Trophy" }), "Trophy",
    "at the maximum the number says nothing more")
  assertEq(ns.ScoreLabel({ score = 96.1, rank = 5, rankName = "Trophy" }), "Trophy 96.1",
    "the number is dropped for the maximum only, whatever the rank")
  assertEq(ns.ScoreLabel({ score = 81.2 }), "81.2", "a score whose rank couldn't be read")
  local T = ns.NewLocale("xxXX")
  ns.SetLocale("xxXX")
  T.DECIMAL_SEPARATOR, T.THOUSANDS_SEPARATOR = ",", "."
  assertEq(ns.FormatScore(2143.6), "2.143,6", "number style follows the text language")
  T.DECIMAL_SEPARATOR = "%"
  assertEq(ns.FormatScore(81.2), "81%2", "a pattern-special character is taken literally")
end)

test("demo_has_scores_of_its_own", function()
  local ns, S = loadAddon({})
  ns.SetDemo(true)
  assertSame(ns.GetFishScore(LYNXFISH, true), { score = 81.2, rank = 3, rankName = "Pike", gain = 2.9 }, "demo score")
  assertEq(ns.GetFishScore(LYNXFISH).gain, nil)
  assertEq(ns.HasFishScore(LYNXFISH), true)
  assertEq(ns.HasFishScore(990001), false, "the demo's junk has none")
  assertSame(ns.GetScoreTotal(), { total = 2143.6, goal = 2500, max = 2800 }, "demo total")
  assertEq(#S.spellRequests, 0, "the journal is never asked while the demo shows")
  ns.GetSettings().anglinScore = false
  assertEq(ns.GetFishScore(LYNXFISH), nil, "the setting still decides")
  assertEq(ns.GetScoreTotal(), nil)
end)

-- An outing in which a scoring fish is caught and its score and rank rise: everything
-- the feature reacts to. Returns ns, S and a function giving how many alerts fired.
local function scoringOuting(opts)
  local ns, S = loadAddon(opts)
  local alerts = 0
  ns.RegisterCatchAlert(function() alerts = alerts + 1 end)
  setFish(ns, S, LYNXFISH, "78.3", 2)
  S.spellDescriptions[TOTAL_SPELL] = totalText("2,140.7")
  cast(S)
  hookFish(S, LYNXFISH, "Lynxfish")
  setFish(ns, S, LYNXFISH, "81.2", 3)
  S.spellDescriptions[TOTAL_SPELL] = totalText("2,143.6")
  S.fire("LOOT_CLOSED")
  S.fire("CRITERIA_UPDATE")
  S.advance(20)
  cast(S)
  return ns, S, function() return alerts end
end

-- What that outing stores for the character, apart from the score gain.
local function scoringOutingCharacter()
  local zones = { Zone1 = { mapID = 1500, subs = { SubA = { mapID = 1500, items = {
    [LYNXFISH] = { count = 1, name = "Lynxfish", quality = 1, link = "item:" .. LYNXFISH },
  } } } } }
  return {
    lifetime = { casts = 2, zones = deepCopy(zones) },
    session = {
      casts = 2, activeTime = 20, zones = zones,
      lastCastAt = 1020, lastCastEpoch = 1720000020, lastCastZone = "Zone1",
    },
  }
end

local LYNXFISH_ROW = {
  itemID = LYNXFISH, count = 1, name = "Lynxfish", quality = 1, link = "item:" .. LYNXFISH, isNew = true,
}

test("with_the_score_off_nothing_about_it_happens", function()
  local ns, S, alerts = scoringOuting({ db = { settings = { anglinScore = false } } })
  local key = ns.CharKey()
  assertEq(#S.spellRequests, 0, "the client is asked for nothing")
  assertSame(scoreFrame(S).events, {}, "no event is listened to")
  assertEq(alerts(), 0, "nothing is announced")
  assertEq(ns.HasFishScore(LYNXFISH), false)
  assertEq(ns.GetFishScore(LYNXFISH, true), nil)
  assertEq(ns.GetScoreTotal(), nil)
  assertEq(ns.ScoreTooltipLines(LYNXFISH), nil)
  -- What is handed out and what is saved are what they were before scores existed.
  assertSame(ns.GetSessionItems(key), { LYNXFISH_ROW }, "session rows")
  assertSame(_G.FishTipsDB.chars[key], scoringOutingCharacter(), "saved character")
end)

test("with_the_score_on_only_the_gain_is_added_to_what_is_saved", function()
  local ns, S, alerts = scoringOuting({})
  local key = ns.CharKey()
  assertEq(alerts(), 1, "the rank-up")
  assertSame(ns.GetSessionItems(key), { LYNXFISH_ROW }, "rows carry no score fields: the window asks the score seam")
  assertSame(ns.GetScoreTotal(), { total = 2143.6, goal = 2500, max = 2800 }, "total")
  local saved = deepCopy(_G.FishTipsDB.chars[key])
  assertNear(saved.session.scoreGain[LYNXFISH], 2.9)
  saved.session.scoreGain = nil
  assertSame(saved, scoringOutingCharacter(), "saved character, the gain aside")
  assertEq(#S.spellRequests, 29 + 2 * 3, "the load, then the fish and the total at each of three re-reads")
end)

test("the_other_pins_hold_with_the_score_off", function()
  local db = storedDataAfterOuting({ db = { settings = { anglinScore = false } } })
  local settings = deepCopy(DEFAULT_SETTINGS)
  settings.alertQuality, settings.includeJunk, settings.anglinScore = "epic", false, false
  settings.seenOptions = {}  -- settings were saved before: an updating player, who has seen nothing
  assertSame(db, {
    version = 1, addonVersion = "test", settings = settings,
    chars = { ["Tester-TestRealm"] = OUTING_CHARACTER },
  }, "saved data")
end)

test("turning_the_score_off_takes_effect_at_once", function()
  local ns, S = scoringOuting({})
  assertEq(ns.HasFishScore(LYNXFISH), true)
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  slash(S, "score off")
  assertEq(repaints, 1, "the window repaints without it")
  assertSame(scoreFrame(S).events, {}, "every event is dropped")
  assertEq(ns.GetFishScore(LYNXFISH), nil)
  assertEq(ns.GetScoreTotal(), nil)
  local asked = #S.spellRequests
  S.advance(20)
  cast(S)
  hookFish(S, LYNXFISH)
  S.fire("LOOT_CLOSED")
  assertEq(#S.spellRequests, asked, "and nothing more is asked of the client")
  slash(S, "score on")
  assertEq(ns.HasFishScore(LYNXFISH), true, "back on, it reads again at the first need")
end)

test("the_options_checkbox_applies_the_score_setting", function()
  local ns, S = loadAddon({ setup = function(st) st.installSettingsPanel() end })
  setFish(ns, S, LYNXFISH, "81.2", 3)
  cast(S)
  assertEq(ns.HasFishScore(LYNXFISH), true)
  ns.GetSettings().anglinScore = false  -- what the checkbox does to the bound table
  S.panel.callbacks["FishTips_anglinScore"]()
  assertSame(scoreFrame(S).events, {}, "unchecking it stops the listening")
  assertEq(ns.HasFishScore(LYNXFISH), false)
  assertTrue(S.panel.byKey.rankSound.enabled() == false, "and grays out the sound option nested under it")
end)

-- ---------------------------------------------------------------------------
-- Retail 12.2.0: spell text is always loaded (DESIGN.md "Fishing Journal and the
-- Anglin' Score"). Every score test above boots 12.1.7's model, where a load is only
-- asked for and a test says when a text arrives. These boot the other one through
-- stubs.retail122(): a request is answered inside the request, so the reader's event
-- handler runs before its own caller reads. They pin that the reader ends up in the same
-- place either way.
-- ---------------------------------------------------------------------------

local IN_12_2 = { setup = function(st) st.retail122() end }

-- The total's entry as 12.2.0 words it: the labelled line, then a line per fish, in
-- plain text. What the line of a fish never caught reads is a guess.
local function totalText122(score)
  return "So, you think you're truly Briny?\n\nProve it!\n\n"
    .. "|cff69ccf0Midnight Anglin' Score:|r " .. score .. " points.\n\n"
    .. "Sin'dorei Swarmer: 100\nLynxfish: 81.2\nRoot Crab: 0\nArcane Wyrmfish: \n"
end

test("in_12_2_the_answer_comes_inside_the_request", function()
  -- The model these tests rest on, and what the client is expected to do.
  loadAddon(IN_12_2)
  local order = {}
  local f = _G.CreateFrame("Frame")
  f:RegisterEvent("SPELL_DATA_LOAD_RESULT")
  f:RegisterEvent("SPELL_TEXT_UPDATE")
  f:SetScript("OnEvent", function(_, event, spellID, success)
    order[#order + 1] = event .. " " .. spellID .. " " .. tostring(success)
  end)
  order[#order + 1] = "before"
  _G.C_Spell.RequestLoadSpellData(TOTAL_SPELL)
  order[#order + 1] = "after"
  assertSame(order, { "before", "SPELL_DATA_LOAD_RESULT " .. TOTAL_SPELL .. " true", "after" }, "order")
end)

test("the_total_is_read_from_12_2s_text_with_its_fish_list", function()
  local ns = loadAddon({})
  assertEq(ns.ParseJournalTotal(totalText122("2,143.6")), 2143.6, "the labelled line's number, not a fish's")
  assertEq(ns.ParseJournalTotal(totalText122("")), nil, "an empty total is not filled in from the list below")
end)

test("in_12_2_scores_are_there_the_first_time_they_are_asked_for", function()
  local ns, S = loadAddon(IN_12_2)
  local alerts = 0
  ns.RegisterCatchAlert(function() alerts = alerts + 1 end)
  setFish(ns, S, LYNXFISH, "81.2", 3)
  S.spellDescriptions[TOTAL_SPELL] = totalText122("2,143.6")
  assertSame(ns.GetScoreTotal(), { total = 2143.6, goal = 2500, max = 2800 }, "no cast, no catch, no wait")
  assertSame(ns.GetFishScore(LYNXFISH), { score = 81.2, rank = 3, rankName = "Pike" }, "fish")
  assertEq(#S.spellRequests, 29, "every entry once: an answer inside the request starts no second load")
  assertSame(scoreFrame(S).events, { SPELL_TEXT_UPDATE = true, SPELL_DATA_LOAD_RESULT = true }, "score frame")
  assertEq(alerts, 0, "first sight is never an event")
  cast(S)
  assertEq(#S.spellRequests, 29, "and a cast asks for nothing more")
end)

test("in_12_2_a_catch_that_raises_the_rank_marks_the_gain_and_alerts_once", function()
  local ns, S = loadAddon(IN_12_2)
  setFish(ns, S, LYNXFISH, "78.3", 2)
  cast(S)
  local log, payloads = {}, {}
  ns.RegisterRefresh(function() log[#log + 1] = "repaint" end)
  ns.RegisterCatchAlert(function(items)
    log[#log + 1] = "alert"
    payloads[#payloads + 1] = deepCopy(items)
  end)
  hookFish(S, LYNXFISH, "Lynxfish")
  assertEq(table.concat(log, ","), "repaint", "the catch is on screen; there is nothing to announce yet")
  setFish(ns, S, LYNXFISH, "81.2", 3)
  S.fire("LOOT_CLOSED")
  assertEq(table.concat(log, ","), "repaint,repaint,alert", "the new score is on screen before it is announced")
  assertSame(payloads, { { silent = true, {
    itemID = LYNXFISH, name = "Lynxfish", link = "item:" .. LYNXFISH, quality = 1,
    rankUp = true, rank = 3, rankName = "Pike", score = 81.2,
    line = "item:" .. LYNXFISH .. " is now |cff0070ddPike|r (81.2)",
  } } }, "one rank-up payload")
  assertNear(ns.GetFishScore(LYNXFISH, true).gain, 2.9, "counted once, though the handler and the caller both read")
  S.fire("CRITERIA_UPDATE")
  S.advance(20)
  cast(S)
  assertEq(#payloads, 1, "an unchanged text is not announced again")
  assertNear(ns.GetFishScore(LYNXFISH, true).gain, 2.9, "nor counted again")
end)

test("in_12_2_a_score_that_shows_late_is_picked_up_at_the_next_cast", function()
  -- No text arrives by event there. A journal that hasn't caught up when the loot window
  -- closes is found by the re-reads that follow.
  local ns, S = loadAddon(IN_12_2)
  setFish(ns, S, LYNXFISH, "78.3", 2)
  cast(S)
  local alerted = {}
  ns.RegisterCatchAlert(function(items)
    for _, it in ipairs(items) do alerted[#alerted + 1] = it.itemID end
  end)
  hookFish(S, LYNXFISH)
  S.fire("LOOT_CLOSED")
  assertEq(ns.GetFishScore(LYNXFISH, true).gain, nil, "the journal hasn't caught up with the catch yet")
  setFish(ns, S, LYNXFISH, "81.2", 3)
  S.advance(20)
  cast(S)
  assertNear(ns.GetFishScore(LYNXFISH, true).gain, 2.9, "the next cast finds it")
  assertSame(alerted, { LYNXFISH }, "and announces the rank-up")
  cast(S)
  assertSame(alerted, { LYNXFISH }, "once")
end)

test("in_12_2_an_outing_ends_where_it_does_in_12_1_7", function()
  local function outcome(opts)
    local ns, S, alerts = scoringOuting(opts)
    local key = ns.CharKey()
    return {
      alerts = alerts(), requests = #S.spellRequests, listening = deepCopy(scoreFrame(S).events),
      rows = ns.GetSessionItems(key), total = ns.GetScoreTotal(), fish = ns.GetFishScore(LYNXFISH, true),
      saved = deepCopy(_G.FishTipsDB.chars[key]),
    }
  end
  local was, now = outcome({}), outcome(IN_12_2)
  assertEq(now.alerts, 1, "the rank-up, once")
  assertNear(now.fish.gain, 2.9, "this session's gain")
  assertSame(now, was, "everything the outing leaves behind")
end)

-- ---------------------------------------------------------------------------
-- Retail pins: the behavior that support for a second game is built next to and must
-- leave alone -- how a character is keyed and named, the scope list, session restore,
-- which spells count as fishing, the price precision, the score reader's dev command.
-- Every test here boots the default (Retail) world.
-- ---------------------------------------------------------------------------

test("retail_key_waits_for_a_realm", function()
  -- No realm yet: no key, and nothing is filed anywhere.
  local ns, S = loadAddon({ setup = function(st) st.realm = nil end })
  assertEq(ns.CharKey(), nil)
  cast(S)
  catchFish(S, 111, 1)
  assertEq(next(_G.FishTipsDB.chars), nil, "nothing is recorded without a key")
  S.realm = ""
  assertEq(ns.CharKey(), nil, "an empty realm is no realm")
  S.realm = "TestRealm"
  assertEq(ns.CharKey(), "Tester-TestRealm")
  cast(S)
  catchFish(S, 111, 2)
  assertEq(ns.GetTotals("Tester-TestRealm", "session").casts, 1, "from then on casts count")
  assertEq(ns.GetTotals("Tester-TestRealm", "lifetime").catches, 2)
  for key in pairs(_G.FishTipsDB.chars) do assertEq(key, "Tester-TestRealm") end
end)

test("retail_key_ignores_a_second_name_return", function()
  local ns, S = loadAddon({ setup = function(st) st.surname = "Surname" end })
  assertEq(ns.CharKey(), "Tester-TestRealm")
  cast(S)
  for key in pairs(_G.FishTipsDB.chars) do assertEq(key, "Tester-TestRealm") end
end)

test("retail_scopes_show_names_without_realms_and_end_with_warband", function()
  local ns = loadAddon({ db = { version = 1, chars = {
    ["Zed-RealmA"] = lifeWith(1, "Zone1", "SubA", { [111] = { count = 1, quality = 1 } }),
    ["Abe-RealmB"] = lifeWith(1, "Zone1", "SubA", { [111] = { count = 1, quality = 1 } }),
    ["Solo"]       = lifeWith(1, "Zone1", "SubA", { [111] = { count = 1, quality = 1 } }),
  } } })
  -- Sorted by display name; the current character is listed before it has any data; a
  -- key with no realm part shows whole.
  assertSame(ns.GetScopes(), {
    { key = "Abe-RealmB", name = "Abe" },
    { key = "Solo", name = "Solo" },
    { key = "Tester-TestRealm", name = "Tester" },
    { key = "Zed-RealmA", name = "Zed" },
    { key = "account", name = "Warband" },
  }, "scopes")
  assertEq(ns.GetSessionScope(), "Tester-TestRealm")
end)

test("retail_restored_session_continues_at_the_next_cast", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  cast(S)
  catchFish(S, 111, 2)
  local db, epoch = _G.FishTipsDB, S.epoch
  local ns2, S2 = loadAddon({ db = db, setup = function(st) st.epoch = epoch + 180 end })
  local snap = db.chars[key].session
  assertEq(ns2.GetTotals(key, "session").catches, 2, "restored at login")
  cast(S2)
  assertTrue(db.chars[key].session == snap, "the restored snapshot goes on living: no fresh table replaces it")
  assertEq(ns2.GetTotals(key, "session").casts, 2, "the next cast continues the restored session")
  assertEq(ns2.GetTotals(key, "session").catches, 2)
  assertEq(db.chars[key].lifetime.casts, 2)
  assertEq(ns2.SessionElapsed(), 180, "the reload gap counted, under the grace")
end)

test("retail_fishing_matches_by_id_and_by_name", function()
  local ns, S = loadAddon({ setup = function(st)
    st.spellNames[55555] = "Fishing"
    st.spellNames[12345] = "Hearthstone"
  end })
  local key = ns.CharKey()
  local function channel(spellID) S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, spellID) end
  local function casts() return ns.GetTotals(key, "session").casts end
  channel(131476); assertEq(casts(), 1, "the spell the player casts")
  channel(131474); assertEq(casts(), 2, "the channel it triggers")
  channel(55555);  assertEq(casts(), 3, "any spell that carries the Fishing name")
  channel(12345);  assertEq(casts(), 3, "a channel with another name")
  channel(99999);  assertEq(casts(), 3, "a spell the client has no name for")
  channel(nil);    assertEq(casts(), 3, "no spell ID at all")
  -- The two IDs need no name: they match while the client has loaded none.
  local ns2, S2 = loadAddon({ setup = function(st) st.spellNames = {} end })
  S2.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131476)
  S2.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131474)
  S2.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 7620)
  assertEq(ns2.GetTotals(ns2.CharKey(), "session").casts, 2, "7620 only names the spell; unnamed, it is not a match")
end)

-- ---- an Oceanic Vortex is fished with a spell of its own, under another name

local VORTEX = 1224771

test("retail_vortex_cast_is_a_fishing_cast", function()
  local ns, S = loadAddon({ setup = function(st) st.spellNames[VORTEX] = "Void Hole Fishing" end })
  local key = ns.CharKey()
  local starts, pauses = 0, 0
  ns.RegisterFishingStart(function() starts = starts + 1 end)
  ns.RegisterSessionPause(function() pauses = pauses + 1 end)
  local function vortexCast() S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, VORTEX) end
  local function vortexStop() S.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", nil, VORTEX) end
  vortexCast()
  assertEq(ns.GetTotals(key, "session").casts, 1, "matched by its ID: the name is not Fishing's")
  assertEq(starts, 1, "fishing has started")
  assertEq(ns.IsSessionIdle(), false, "mid-channel")
  catchFish(S, 111, 1)
  vortexStop()
  S.advance(60)
  vortexCast()
  local t = ns.GetTotals(key, "session")
  assertEq(t.casts, 2)
  assertEq(t.catches, 1)
  assertEq(t.elapsed, 60, "the session clock runs from one vortex cast to the next")
  assertEq(t.ratePerHour, 60, "so there is a rate")
  assertEq(#S.printed, 0, "and nothing to report")
  vortexStop()
  S.advance(5 * 60)
  assertEq(pauses, 1, "the channel's end arms the pause")
  -- Like the other two IDs it needs no name: it matches while the client has loaded none.
  local ns2, S2 = loadAddon({ setup = function(st) st.spellNames = {} end })
  S2.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, VORTEX)
  assertEq(ns2.GetTotals(ns2.CharKey(), "session").casts, 1)
end)

test("retail_price_detail_is_pinned_to_gold", function()
  for _, stored in ipairs({ "all", "goldsilver", "garbage", 5, false }) do
    local ns = loadAddon({ db = { version = 1, chars = {}, settings = { priceDetail = stored } } })
    assertEq(ns.GetSettings().priceDetail, "gold", "stored " .. tostring(stored))
  end
end)

test("retail_scoredebug_reads_the_journal_whatever_the_setting", function()
  for _, setting in ipairs({ true, false }) do
    local _, S = loadAddon({ db = { version = 1, chars = {}, settings = { anglinScore = setting } } })
    assertEq(#S.spellRequests, 0, "nothing is asked before it is needed")
    _G.SlashCmdList["FISHTIPS"]("scoredebug")
    assertEq(S.printed[1], PREFIX .. "score debug on.")
    assertEq(#S.spellRequests, 29, "the 28 fish and the total")
    assertSame(scoreFrame(S).events, { SPELL_TEXT_UPDATE = true, SPELL_DATA_LOAD_RESULT = true }, "score frame")
  end
end)

test("retail_scoredebug_prints_the_achievement_criterion", function()
  local _, S = loadAddon({})
  _G.SlashCmdList["FISHTIPS"]("scoredebug")
  assertTrue(S.printed[#S.printed]:find("achievement 507/2500", 1, true), "the criterion's count and its goal")
  local _, S2 = loadAddon({ setup = function(st) st.criterion = nil end })
  _G.SlashCmdList["FISHTIPS"]("scoredebug")
  assertTrue(S2.printed[#S2.printed]:find("achievement ?", 1, true), "a call that fails prints a question mark")
end)

test("retail_entering_the_world_repaints_once", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  S.fire("PLAYER_ENTERING_WORLD")
  assertEq(repaints, 1)
  assertEq(ns.CharKey(), key, "and the key is what it was at login")
  assertEq(next(_G.FishTipsDB.chars), nil, "nothing is written by logging in")
end)

-- ---------------------------------------------------------------------------
-- WoW: Forever, the second game the same files run in. Every test above boots a Retail
-- world; these boot one through stubs.forever() and pin what differs there (DESIGN.md
-- "Game versions"), each next to the Retail behavior it must leave alone.
-- ---------------------------------------------------------------------------

local FOREVER_OWN = "Tester Surname"  -- the stub identity's key in a Forever world

-- loadAddon in a Forever world. opts.setup still runs, after the switch. The world is
-- entered too (PLAYER_ENTERING_WORLD), unless opts.noWorld leaves it at the login event.
local function loadForever(opts)
  local o = {}
  for k, v in pairs(opts or {}) do o[k] = v end
  local setup = o.setup
  o.setup = function(st)
    st.forever()
    if setup then setup(st) end
  end
  local ns, S = loadAddon(o)
  if not o.noWorld then S.fire("PLAYER_ENTERING_WORLD") end
  return ns, S
end

-- A cast with one of that game's own Fishing spells (Retail's two IDs don't exist there).
local function castForever(S) S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 7732) end

test("forever_detection_follows_project_id", function()
  -- No project ID at all (every other test's world) reads as Retail...
  local ns = loadAddon({})
  assertEq(ns.HAS_ANGLIN_SCORE, true)
  assertEq(ns.PRICE_DETAIL, "gold")
  assertEq(ns.FISHING_SKILL_LINE, 2911, "Midnight Fishing, never the parent line")
  assertEq(ns.FISHING_SKILL_TOP, nil, "the line's own cap is where the skill ends")
  -- ...and so does Retail's own ID, with or without Forever's constant defined.
  ns = loadAddon({ setup = function() _G.WOW_PROJECT_ID = 1 end })
  assertEq(ns.HAS_ANGLIN_SCORE, true)
  ns = loadAddon({ setup = function() _G.WOW_PROJECT_ID, _G.WOW_PROJECT_CAMELOT = 1, 18 end })
  assertEq(ns.HAS_ANGLIN_SCORE, true)
  assertEq(ns.PRICE_DETAIL, "gold")
  assertEq(ns.FISHING_SKILL_LINE, 2911)

  ns = loadForever({})
  assertEq(ns.HAS_ANGLIN_SCORE, false)
  assertEq(ns.PRICE_DETAIL, "all")
  assertEq(ns.FISHING_SKILL_LINE, 356, "that game's one Fishing line")
  assertEq(ns.FISHING_SKILL_TOP, 300, "its cap is a training tier, so the end is stated")
  -- The constant renamed away: the numeric fallback still recognizes the game.
  ns = loadForever({ setup = function() _G.WOW_PROJECT_CAMELOT = nil end })
  assertEq(ns.HAS_ANGLIN_SCORE, false)
  assertEq(ns.FISHING_SKILL_LINE, 356)

  -- A Forever world never leaks into the next one.
  ns = loadAddon({})
  assertEq(ns.HAS_ANGLIN_SCORE, true)
  assertEq(_G.WOW_PROJECT_ID, nil)
end)

-- ---- how a character is keyed and named

test("forever_key_is_full_name_shown_as_first_name", function()
  local ns, S = loadForever({})
  assertEq(ns.CharKey(), FOREVER_OWN)
  castForever(S)
  catchFish(S, 111, 2)
  local db = _G.FishTipsDB
  -- The realm functions return "" there; nothing may be keyed "Tester-" or "Tester".
  for key in pairs(db.chars) do assertEq(key, FOREVER_OWN) end
  assertEq(db.chars[FOREVER_OWN].lifetime.casts, 1)
  assertEq(db.chars[FOREVER_OWN].guid, nil, "a full name needs no proof of whose it is")
  assertEq(ns.GetTotals(FOREVER_OWN, "session").catches, 2)
  assertEq(ns.GetSessionScope(), FOREVER_OWN)
  -- The selector shows first names, and the all-characters entry is the Account.
  assertSame(ns.GetScopes(), {
    { key = FOREVER_OWN, name = "Tester" },
    { key = "account", name = "Account" },
  }, "scopes")
end)

test("forever_key_is_known_at_login_when_the_surname_is", function()
  -- No PLAYER_ENTERING_WORLD needed: a reported surname settles the key at once.
  local ns = loadForever({ noWorld = true })
  assertEq(ns.CharKey(), FOREVER_OWN)
end)

test("forever_same_first_name_characters_stay_apart", function()
  local ns = loadForever({ db = { version = 1, chars = {
    ["Tester Surname"] = lifeWith(1, "Zone1", "SubA", { [111] = { count = 5, quality = 1 } }),
    ["Tester Other"]   = lifeWith(2, "Zone1", "SubA", { [111] = { count = 9, quality = 1 } }),
    ["Abe Surname"]    = lifeWith(3, "Zone1", "SubA", { [111] = { count = 1, quality = 1 } }),
  } } })
  local names, keys = {}, {}
  for i, sc in ipairs(ns.GetScopes()) do names[i], keys[sc.key] = sc.name, true end
  assertEq(table.concat(names, ","), "Abe,Tester,Tester,Account", "same first name: same label, as two realms on Retail")
  assertTrue(keys["Tester Surname"] and keys["Tester Other"], "but two entries")
  assertEq(ns.GetTotals("Tester Surname", "lifetime").catches, 5)
  assertEq(ns.GetTotals("Tester Other", "lifetime").catches, 9)
  assertEq(ns.GetTotals("account", "lifetime").catches, 15, "the Account sums them all")
end)

test("forever_surname_less_key_from_entering_world", function()
  -- No surname before PLAYER_ENTERING_WORLD means "not known yet": no key.
  local ns, S = loadForever({ noWorld = true, setup = function(st) st.surname = nil end })
  assertEq(ns.CharKey(), nil)
  castForever(S)
  assertEq(next(_G.FishTipsDB.chars), nil, "and nothing is filed anywhere")
  -- From then on the first name is used: a character with no surname is still tracked.
  S.fire("PLAYER_ENTERING_WORLD")
  assertEq(ns.CharKey(), "Tester")
  castForever(S)
  catchFish(S, 111, 1)
  assertEq(ns.GetTotals("Tester", "lifetime").catches, 1)
  assertEq(_G.FishTipsDB.chars.Tester.guid, "Player-1-0000AAAA", "the entry says whose it is")
  -- An empty surname is no surname either.
  local ns2, S2 = loadForever({ setup = function(st) st.surname = "" end })
  assertEq(ns2.CharKey(), "Tester")
  assertEq(S2.surname, "")
end)

test("forever_first_name_guess_is_never_written", function()
  -- The surname arrives after the world is entered, before the first cast.
  local ns, S = loadForever({ setup = function(st) st.surname = nil end })
  assertEq(ns.CharKey(), "Tester", "the guess answers reads")
  assertEq(ns.GetScopes()[1].key, "Tester")
  assertEq(next(_G.FishTipsDB.chars), nil, "but reading files nothing")
  S.surname = "Surname"
  assertEq(ns.CharKey(), FOREVER_OWN, "each call checks again while the key is a guess")
  castForever(S)
  catchFish(S, 111, 1)
  for key in pairs(_G.FishTipsDB.chars) do assertEq(key, FOREVER_OWN, "nothing was filed under the guess") end
end)

test("forever_first_name_key_settles_at_the_first_write", function()
  local ns, S = loadForever({ setup = function(st) st.surname = nil end })
  castForever(S)
  S.surname = "Surname"  -- too late for this login: the history has a home already
  assertEq(ns.CharKey(), "Tester")
  catchFish(S, 111, 1)
  for key in pairs(_G.FishTipsDB.chars) do assertEq(key, "Tester") end
  assertEq(ns.GetTotals("Tester", "session").catches, 1, "one session, one key")
end)

-- A character filed under its first name alone (a login that reported no surname), with
-- the GUID that proves whose entry it is, a session included.
local function firstNameOnlyDB(guid)
  local entry = lifeWith(4, "Zone1", "SubA", { [111] = { count = 6, quality = 1, name = "FishA" } })
  entry.guid = guid
  entry.session = { casts = 2, activeTime = 30, zones = {}, lastCastEpoch = 1720000000 - 60 }
  return { version = 1, chars = { Tester = entry } }
end

test("forever_first_name_entry_moves_to_the_full_name", function()
  local db = firstNameOnlyDB("Player-1-0000AAAA")
  local entry = db.chars.Tester
  local ns, S = loadForever({ db = db })
  assertEq(db.chars.Tester, nil, "the first-name entry is gone")
  assertTrue(db.chars[FOREVER_OWN] == entry, "it is the same entry under the full name: nothing was copied or summed")
  assertEq(entry.guid, nil, "the proof has done its job")
  assertEq(ns.GetTotals(FOREVER_OWN, "lifetime").catches, 6, "the history came along")
  assertEq(ns.GetTotals(FOREVER_OWN, "session").casts, 2, "and so did the session")
  castForever(S)
  assertEq(ns.GetTotals(FOREVER_OWN, "session").casts, 3, "which the next cast continues")
  assertEq(entry.lifetime.casts, 5)
  assertSame(ns.GetScopes(), {
    { key = FOREVER_OWN, name = "Tester" },
    { key = "account", name = "Account" },
  }, "one character, listed once")
  -- The same when the surname shows up late, after the first-name guess has already
  -- read that entry and restored its session: both follow the entry to the full name.
  local db2 = firstNameOnlyDB("Player-1-0000AAAA")
  local entry2 = db2.chars.Tester
  local ns2, S2 = loadForever({ db = db2, setup = function(st) st.surname = nil end })
  assertEq(ns2.GetTotals("Tester", "session").casts, 2, "read through the guess first")
  assertTrue(db2.chars.Tester == entry2, "a guess moves nothing")
  S2.surname = "Surname"
  assertEq(ns2.CharKey(), FOREVER_OWN)
  assertTrue(db2.chars[FOREVER_OWN] == entry2 and db2.chars.Tester == nil, "moved once the full name is known")
  assertEq(ns2.GetTotals(FOREVER_OWN, "session").casts, 2, "the session is live under the full name")
  assertEq(ns2.GetTotals("account", "session").casts, 2, "and counted once")
  castForever(S2)
  assertTrue(entry2.session ~= nil and ns2.GetTotals(FOREVER_OWN, "session").casts == 3, "and it goes on")
end)

test("forever_first_name_entry_stays_without_proof", function()
  local function untouched(db, why)
    local before = deepCopy(db.chars.Tester.lifetime)
    local ns = loadForever({ db = db })
    assertTrue(db.chars.Tester ~= nil, why .. ": the first-name entry stays")
    assertSame(db.chars.Tester.lifetime, before, why .. ": untouched")
    assertEq(ns.GetTotals(FOREVER_OWN, "session").casts, 0, why .. ": its session is not this character's")
    return ns
  end
  -- Another character's GUID: "Tester" and "Tester Surname" are two characters.
  untouched(firstNameOnlyDB("Player-1-0000BBBB"), "another GUID")
  -- No GUID on the entry: nothing says whose it is.
  untouched(firstNameOnlyDB(nil), "no GUID stored")
  -- The client withholds the player's GUID, or marks it secret.
  local db = firstNameOnlyDB("Player-1-0000AAAA")
  loadForever({ db = db, setup = function(st) st.guid = nil end })
  assertTrue(db.chars.Tester ~= nil, "no GUID from the client: stays")
  db = firstNameOnlyDB("Player-1-0000AAAA")
  loadForever({ db = db, setup = function() _G.issecretvalue = function() return true end end })
  assertTrue(db.chars.Tester ~= nil, "a secret GUID: stays")
  -- A full-name entry already exists: two histories are never summed into one.
  db = firstNameOnlyDB("Player-1-0000AAAA")
  db.chars[FOREVER_OWN] = lifeWith(1, "Zone1", "SubA", { [111] = { count = 2, quality = 1 } })
  local ns = untouched(db, "both entries exist")
  assertEq(ns.GetTotals(FOREVER_OWN, "lifetime").catches, 2)
  assertEq(ns.GetTotals("account", "lifetime").catches, 8, "the Account still counts both")
end)

test("forever_a_guess_leaves_no_live_session_behind", function()
  -- "Tester" is another character (another GUID) with a saved session. While this
  -- character's surname is missing, the guess reads that entry, session included...
  local db = firstNameOnlyDB("Player-1-0000BBBB")
  local ns, S = loadForever({ db = db, setup = function(st) st.surname = nil end })
  assertEq(ns.CharKey(), "Tester")
  assertEq(ns.GetTotals("Tester", "session").casts, 2, "the guess shows what is filed under it")
  -- ...and once the full name is known, that session is no longer live under any key,
  -- so the one-live-session rule holds and the other character's data is as it was.
  S.surname = "Surname"
  assertEq(ns.CharKey(), FOREVER_OWN)
  assertEq(ns.GetTotals("Tester", "session").casts, 0)
  assertEq(ns.GetTotals("account", "session").casts, 0, "no stray session in the rollup")
  assertEq(ns.GetTotals("Tester", "lifetime").catches, 6, "its history is still listed")
  assertEq(db.chars.Tester.guid, "Player-1-0000BBBB")
  assertEq(db.chars.Tester.session.casts, 2, "and its saved session is still its own")
  castForever(S)
  assertEq(db.chars.Tester.lifetime.casts, 4, "nothing of this character's is written there")
  assertEq(db.chars[FOREVER_OWN].lifetime.casts, 1)
end)

test("forever_session_survives_reload_with_a_late_surname", function()
  local _, S = loadForever({})
  castForever(S)
  catchFish(S, 111, 2)
  local db, epoch = _G.FishTipsDB, S.epoch
  local snap = db.chars[FOREVER_OWN].session
  -- "Reload" 3 minutes later; this time the surname is not there at login, nor when the
  -- world is entered.
  local ns2, S2 = loadForever({ db = db, setup = function(st)
    st.epoch = epoch + 180
    st.surname = nil
  end })
  assertEq(ns2.CharKey(), "Tester")
  S2.surname = "Surname"
  assertEq(ns2.GetTotals(ns2.CharKey(), "session").catches, 2, "restored the moment the key is known")
  castForever(S2)
  assertTrue(db.chars[FOREVER_OWN].session == snap, "the saved session goes on: no fresh one replaced it")
  assertEq(ns2.GetTotals(FOREVER_OWN, "session").casts, 2)
  assertEq(db.chars.Tester, nil, "and the guess left nothing behind")
end)

test("forever_surname_less_session_survives_reload", function()
  local _, S = loadForever({ setup = function(st) st.surname = nil end })
  castForever(S)
  catchFish(S, 111, 2)
  local db, epoch = _G.FishTipsDB, S.epoch
  local ns2, S2 = loadForever({ db = db, setup = function(st)
    st.epoch = epoch + 180
    st.surname = nil
  end })
  assertEq(ns2.GetTotals("Tester", "session").catches, 2, "on screen again before the next cast")
  castForever(S2)
  assertEq(ns2.GetTotals("Tester", "session").casts, 2, "and continued by it")
  assertEq(ns2.SessionElapsed(), 180)
end)

test("retail_late_key_still_restores_the_session", function()
  -- The same guarantee on Retail: a realm that isn't reported at login must not cost
  -- the saved session when the first cast comes.
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  cast(S)
  catchFish(S, 111, 2)
  local db, epoch = _G.FishTipsDB, S.epoch
  local snap = db.chars[key].session
  local ns2, S2 = loadAddon({ db = db, setup = function(st)
    st.epoch = epoch + 180
    st.realm = nil
  end })
  assertEq(ns2.CharKey(), nil)
  S2.realm = "TestRealm"
  cast(S2)
  assertTrue(db.chars[key].session == snap, "the saved session was restored, not overwritten")
  assertEq(ns2.GetTotals(key, "session").casts, 2)
  assertEq(ns2.GetTotals(key, "session").catches, 2)
end)

test("retail_first_name_shaped_entries_are_left_alone", function()
  -- Nothing on Retail is ever moved or marked: the move is Forever's, and so is the GUID.
  local db = firstNameOnlyDB("Player-1-0000AAAA")
  local ns, S = loadAddon({ db = db })
  cast(S)
  assertTrue(db.chars.Tester ~= nil)
  assertEq(db.chars.Tester.guid, "Player-1-0000AAAA", "a stored field is kept as found")
  assertEq(db.chars["Tester-TestRealm"].guid, nil, "and a Retail entry gets none")
  assertEq(ns.GetScopes()[#ns.GetScopes()].name, "Warband")
end)

-- ---- no Anglin' Score there: the fish and their journal entries don't exist

test("forever_nothing_about_the_score_happens", function()
  -- The scoring outing itself (journal texts that rise, a rank-up), with the setting at
  -- its default: on. Twin of with_the_score_off_nothing_about_it_happens.
  local ns, S, alerts = scoringOuting({ setup = function(st) st.forever() end })
  local key = ns.CharKey()
  assertEq(key, FOREVER_OWN)
  assertEq(ns.GetSettings().anglinScore, true, "the setting is on, and is left as stored")
  assertEq(#S.spellRequests, 0, "the client is asked for nothing")
  assertSame(scoreFrame(S).events, {}, "no event is listened to")
  assertEq(alerts(), 0, "nothing is announced")
  assertEq(ns.HasFishScore(LYNXFISH), false)
  assertEq(ns.GetFishScore(LYNXFISH, true), nil)
  assertEq(ns.GetScoreTotal(), nil)
  assertEq(ns.ScoreTooltipLines(LYNXFISH), nil)
  assertSame(ns.GetSessionItems(key), { LYNXFISH_ROW }, "session rows")
  assertSame(_G.FishTipsDB.chars[key], scoringOutingCharacter(), "saved character: no score gain")
  -- The demo's mock scores stay out of the window too.
  ns.SetDemo(true)
  assertEq(ns.HasFishScore(LYNXFISH), false)
  assertEq(ns.GetScoreTotal(), nil)
  ns.SetDemo(false)
  -- And the reader's dev entry point, called directly, still asks the client for nothing.
  ns.ScoreDebug()
  assertEq(#S.spellRequests, 0, "no journal entry is requested, by any path")
  assertSame(scoreFrame(S).events, {}, "and still nothing is listened to")
  -- The same outing on Retail does all of it (the capability, not the test, is the difference).
  local _, R, retailAlerts = scoringOuting({})
  assertTrue(#R.spellRequests > 0)
  assertEq(retailAlerts(), 1)
end)

test("forever_slash_offers_no_score_commands", function()
  local ns, S = loadForever({})
  local function expect(msg, want) assertEq(slash(S, msg), PREFIX .. want, "/ft " .. msg) end
  local USAGE = "commands: /ft  (toggle)  |  config  |  cast off|doubleclick|key|both  |  "
    .. "session manual|idle|zone|zoneidle  |  autoloot on|off  |  alerts on|off|rare|epic  |  "
    .. "alerts value on|off|<gold>  |  alerts lure on|off  |  junk on|off  |  "
    .. "junksort on|off  |  icons on|off  |  skill untilmaxed|always|off  |  lure auto|always|off  |  "
    .. "auc on|off  |  valuesort on|off  |  demo on|off"
  local ALERTS = "alerts: on | off | rare | epic | value ... | lure ...  (currently on, rare; value off, 100g; lure sound on)"
  expect("bogus", USAGE)
  -- The score words are not commands there: each gets the usage line, which lists neither.
  expect("score", USAGE)
  expect("score off", USAGE)
  expect("scoredebug", USAGE)
  assertEq(ns.GetSettings().anglinScore, true, "and no stored setting is changed")
  assertEq(#S.spellRequests, 0)
  expect("alerts", ALERTS)
  expect("alerts rank on", ALERTS)
  assertEq(ns.GetSettings().rankSound, false)
  -- Every other command answers as it does on Retail.
  expect("alerts epic", "alert threshold: epic.")
  expect("alerts value on", "value alerts on.")
  expect("autoloot off", "auto-loot off.")
  expect("junk off", "junk items off.")
  expect("lure always", "lure reminders: always.")
  expect("alerts lure off", "lure sound off.")
end)

test("forever_options_panel_has_no_score_controls", function()
  local ns, S = loadForever({ setup = function(st) st.installSettingsPanel() end })
  local panel = S.panel
  assertTrue(panel.registered, "the category was registered")
  assertEq(#panel.controls, 22, "every option but the two score ones")
  assertEq(panel.byKey.anglinScore, nil)
  assertEq(panel.byKey.rankSound, nil)
  assertEq(panel.byKey.fishingSkill.kind, "dropdown", "the skill line is offered in both games")
  assertEq(panel.callbacks["FishTips_anglinScore"], nil, "no callback for a control that isn't there")
  for _, h in ipairs(panel.headers) do
    assertTrue(h ~= ns.L.HEADER_SCORE, "no Anglin' Score section")
  end
  -- The rest is the Retail panel: the same controls, nested the same way.
  local nesting = {
    castDelay = "castMode", alertQuality = "catchAlerts", alertValueGold = "valueAlerts",
    sessionIdleMinutes = "sessionEnd", sessionGraceMinutes = "sessionPause",
    autoHide = "sessionPause", sortJunkLast = "includeJunk",
    lureReminders = "fishingSkill", lureSound = "fishingSkill",
    sortByValue = "auctionatorPrices",
  }
  for _, c in ipairs(panel.controls) do
    assertEq(c.parent and c.parent.key or nil, nesting[c.key], c.key .. " nesting")
    assertEq(c.setting.tbl, ns.GetSettings(), c.key .. " binds the live settings table")
  end
  local _, R = loadAddon({ setup = function(st) st.installSettingsPanel() end })
  assertEq(#R.panel.controls, #panel.controls + 2)
  assertEq(#R.panel.headers, #panel.headers + 1)
  for _, c in ipairs(R.panel.controls) do
    if c.key ~= "anglinScore" and c.key ~= "rankSound" then
      assertTrue(panel.byKey[c.key] ~= nil, c.key .. " exists in both games")
    end
  end
  -- Stored values are kept as stored: nothing reads them there, so nothing rewrites them.
  local ns2 = loadForever({ db = { version = 1, chars = {}, settings = { anglinScore = false, rankSound = true } } })
  assertEq(ns2.GetSettings().anglinScore, false)
  assertEq(ns2.GetSettings().rankSound, true)
end)

-- ---- prices down to the copper: a fish sells for silver there

test("forever_prices_keep_silver_and_copper", function()
  for _, stored in ipairs({ "gold", "goldsilver", "garbage", 5 }) do
    local ns = loadForever({ db = { version = 1, chars = {}, settings = { priceDetail = stored } } })
    assertEq(ns.GetSettings().priceDetail, "all", "stored " .. tostring(stored))
  end
  assertEq(loadForever({}).GetSettings().priceDetail, "all", "a fresh install")
  assertEq(loadAddon({}).GetSettings().priceDetail, "gold", "Retail stays at whole gold")
  -- The values themselves are the same copper in both games: only their display differs.
  local ns, S = loadForever({ setup = function(st) st.setPrices({ [111] = 320 }) end })
  castForever(S)
  catchFish(S, 111, 3)
  assertEq(ns.GetItemPrice(111), 320)
  assertEq(ns.GetSessionValue(), 960, "3 fish at 3s 20c")
  assertSame({ ns.MoneyParts(ns.GetSessionValue()) }, { [2] = 9, [3] = 60 }, "shown as 9s 60c")
end)

test("money_parts_leave_out_zero_denominations", function()
  local ns = loadAddon({})
  local function parts(copper) return { ns.MoneyParts(copper) } end
  assertSame(parts(12), { [3] = 12 }, "copper only")
  assertSame(parts(320), { [2] = 3, [3] = 20 }, "silver and copper")
  assertSame(parts(300), { [2] = 3 }, "whole silver")
  assertSame(parts(10320), { 1, 3, 20 }, "all three")
  assertSame(parts(10000), { 1 }, "whole gold")
  assertSame(parts(10020), { 1, [3] = 20 }, "a zero in the middle is left out too")
  assertSame(parts(12345678), { 1234, 56, 78 }, "gold is not capped")
  assertSame(parts(99), { [3] = 99 })
  assertSame(parts(100), { [2] = 1 })
  assertSame(parts(9999), { [2] = 99, [3] = 99 })
  -- Nothing is still an amount: there is always one part to show.
  assertSame(parts(0), { [3] = 0 }, "zero")
  assertSame(parts(-5), { [3] = 0 }, "never a negative price")
  assertSame(parts(320.7), { [2] = 3, [3] = 20 }, "a per-hour rate is floored to the copper")
  -- No price is not a price of zero.
  assertEq(select("#", ns.MoneyParts(nil)), 1)
  assertEq(ns.MoneyParts(nil), nil)
  assertEq(ns.MoneyParts("320"), nil)
  -- The same function in both games.
  assertSame({ loadForever({}).MoneyParts(10320) }, { 1, 3, 20 })
end)

-- ---- which spells are fishing: Retail's two IDs don't exist there, the name decides

test("forever_fishing_detected_by_name", function()
  local ns, S = loadForever({})
  local function channel(spellID) S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, spellID) end
  local function casts() return ns.GetTotals(FOREVER_OWN, "session").casts end
  assertEq(ns.FishingSpellName(), "Fishing", "named by the classic base spell, which both games have")
  for i, rank in ipairs({ 7620, 7731, 7732, 18248 }) do
    channel(rank)
    assertEq(casts(), i, "rank spell " .. rank)
  end
  S.spellNames[1229271] = "Fishing"
  channel(1229271); assertEq(casts(), 5, "and any other spell of that game carrying the name")
  S.spellNames[2575] = "Mining"
  channel(2575);    assertEq(casts(), 5, "a channel with another name")
  channel(99999);   assertEq(casts(), 5, "a spell the client has no name for")
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "target", nil, 7732)
  assertEq(casts(), 5, "someone else fishing")
  -- The whole loop on a rank spell: the start notifier, the loot gate, the pause.
  local starts, pauses = 0, 0
  ns.RegisterFishingStart(function() starts = starts + 1 end)
  ns.RegisterSessionPause(function() pauses = pauses + 1 end)
  castForever(S)
  assertEq(starts, 1)
  assertEq(ns.IsSessionIdle(), false, "mid-channel")
  catchFish(S, 111, 1)
  assertEq(ns.GetTotals(FOREVER_OWN, "session").catches, 1, "the catch passes the fishing gate")
  S.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", nil, 7732)
  S.advance(5 * 60)
  assertEq(pauses, 1, "the channel's end arms the pause")
  -- A client in another language: the base spell names it, and the cast matches that name.
  local ns2, S2 = loadForever({ setup = function(st)
    st.spellNames = { [7620] = "Angeln", [7732] = "Angeln", [2575] = "Bergbau" }
  end })
  assertEq(ns2.FishingSpellName(), "Angeln")
  S2.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 7732)
  S2.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 2575)
  assertEq(ns2.GetTotals(FOREVER_OWN, "session").casts, 1)
end)

test("forever_vortex_id_is_matched_the_same", function()
  -- The ID is compared and nothing is asked of the client about it, so the match is
  -- the same in both games, whatever that game's data calls the spell.
  local ns, S = loadForever({})
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, VORTEX)
  assertEq(ns.GetTotals(FOREVER_OWN, "session").casts, 1)
  assertEq(ns.IsSessionIdle(), false, "mid-channel")
  catchFish(S, 111, 1)
  assertEq(ns.GetTotals(FOREVER_OWN, "session").catches, 1)
  assertEq(#S.printed, 0, "nothing to report")
end)

-- ---- a fishing spell the addon doesn't know: the catch is kept, one line asks for a report

local MYSTERY = 424242  -- a channel no rule recognizes as Fishing
local UNKNOWN_SPELL_LINE = PREFIX
  .. "this catch came from a fishing spell the addon doesn't know (Mystery Fishing, ID 424242), "
  .. "so its cast wasn't counted. This shouldn't happen -- please report it so we can look into it."

-- A world where the game calls the loot fishing loot, which is all that lets a window in
-- when no recognized cast stands behind it.
local function mysteryWorld(load)
  local ns, S = load({ setup = function(st) st.spellNames[MYSTERY] = "Mystery Fishing" end })
  S.isFishingLoot = true
  return ns, S
end
local function mysteryCast(S) S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, MYSTERY) end
local function mysteryStop(S) S.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", nil, MYSTERY) end

local function unknownSpellIsReportedOnce(load)
  local ns, S = mysteryWorld(load)
  local key = ns.CharKey()
  mysteryCast(S)
  catchFish(S, 111, 2)
  local t = ns.GetTotals(key, "session")
  assertEq(t.catches, 2, "the catch is recorded: the game calls it fishing loot")
  assertEq(t.casts, 0, "the cast is not: nothing recognized it")
  assertEq(#S.printed, 1)
  assertEq(S.printed[1], UNKNOWN_SPELL_LINE)
  mysteryStop(S)
  mysteryCast(S)
  catchFish(S, 111, 1)
  assertEq(#S.printed, 1, "once per login")
  assertEq(ns.GetTotals(key, "session").catches, 3, "and the catches go on being recorded")
end

test("retail_unknown_fishing_spell_is_reported_once", function()
  unknownSpellIsReportedOnce(loadAddon)
end)

test("forever_unknown_fishing_spell_is_reported_once", function()
  unknownSpellIsReportedOnce(loadForever)
end)

test("unknown_fishing_spell_report_needs_the_channel_and_the_loot_together", function()
  -- The loot can arrive just after the channel's end, as it can for a recognized cast.
  local _, S0 = mysteryWorld(loadAddon)
  mysteryCast(S0); mysteryStop(S0)
  S0.advance(0.5)
  catchFish(S0, 111, 1)
  assertEq(S0.printed[1], UNKNOWN_SPELL_LINE, "within the second the loot gate allows")
  -- Longer after it, the channel has nothing to do with the loot.
  local ns, S = mysteryWorld(loadAddon)
  mysteryCast(S); mysteryStop(S)
  S.advance(2)
  catchFish(S, 111, 1)
  assertEq(#S.printed, 0)
  assertEq(ns.GetTotals(ns.CharKey(), "session").catches, 1, "the catch is still recorded")
  -- Loot the game doesn't call fishing loot: not a catch, and nothing to say about it.
  ns, S = mysteryWorld(loadAddon)
  S.isFishingLoot = false
  mysteryCast(S)
  catchFish(S, 111, 1)
  assertEq(#S.printed, 0, "a channel followed by some other loot")
  assertEq(ns.GetTotals(ns.CharKey(), "session").catches, 0)
end)

test("a_recognized_cast_is_never_reported", function()
  local ns, S = mysteryWorld(loadAddon)
  cast(S)
  catchFish(S, 111, 1)
  assertEq(#S.printed, 0, "fishing loot behind a cast of ours")
  -- It also ends whatever channel came before it: loot that arrives late, let in on the
  -- game's word alone, is not pinned on that older channel.
  mysteryCast(S); mysteryStop(S)
  cast(S); stopChannel(S)
  S.advance(2)
  catchFish(S, 111, 1)
  assertEq(#S.printed, 0)
  assertEq(ns.GetTotals(ns.CharKey(), "session").catches, 2)
end)

test("unknown_fishing_spell_without_a_name_or_with_a_secret_id", function()
  -- A spell the client has no name for is still reported, by its ID.
  local _, S = loadAddon({})
  S.isFishingLoot = true
  mysteryCast(S)
  catchFish(S, 111, 1)
  assertEq(S.printed[1], PREFIX .. "this catch came from a fishing spell the addon doesn't know "
    .. "(Unknown, ID 424242), so its cast wasn't counted. "
    .. "This shouldn't happen -- please report it so we can look into it.")
  -- An ID the client marks secret is treated as absent: there is nothing to report with.
  local ns2, S2 = loadAddon({})
  S2.isFishingLoot = true
  local SECRET = {}
  _G.issecretvalue = function(v) return v == SECRET end
  S2.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, SECRET)
  catchFish(S2, 111, 1)
  S2.fire("UNIT_SPELLCAST_CHANNEL_STOP", "player", nil, SECRET)
  _G.issecretvalue = nil
  assertEq(#S2.printed, 0)
  assertEq(ns2.GetTotals(ns2.CharKey(), "session").catches, 1, "the catch is recorded all the same")
end)

-- ---- exactly what is stored there

test("forever_stored_data_after_an_outing_is_exactly_this", function()
  -- The outing of stored_data_after_an_outing_is_exactly_this, in a Forever world: the
  -- same history under the full-name key, and nothing a game stamp or a GUID would add.
  local db = storedDataAfterOuting({ setup = function(st) st.forever() end })
  local settings = deepCopy(DEFAULT_SETTINGS)
  settings.alertQuality, settings.includeJunk = "epic", false  -- the outing's two slash commands
  settings.priceDetail = "all"                                 -- that game's price precision
  assertSame(db, {
    version = 1, addonVersion = "test", settings = settings,
    chars = { [FOREVER_OWN] = OUTING_CHARACTER },
  }, "saved data")
  -- A character with no surname is stored the same way under its first name, with one
  -- field more: the GUID that says whose entry it is.
  local _, S = loadForever({ setup = function(st) st.surname = nil end })
  castForever(S)
  catchFish(S, 111, 2, 1)
  local function zones()
    return { Zone1 = { mapID = 1500, subs = { SubA = { mapID = 1500, items = {
      [111] = { count = 2, name = "Item111", quality = 1, link = "item:111" },
    } } } } }
  end
  assertSame(_G.FishTipsDB.chars, { Tester = {
    guid = "Player-1-0000AAAA",
    lifetime = { casts = 1, zones = zones() },
    session = {
      casts = 1, activeTime = 0, zones = zones(),
      lastCastAt = 1000, lastCastEpoch = 1720000000, lastCastZone = "Zone1",
    },
  } }, "saved characters")
end)

-- ---------------------------------------------------------------------------
-- Fishing skill: the session's gain (Core.lua)
-- ---------------------------------------------------------------------------

test("a_skill_gain_needs_a_live_session", function()
  local ns, S = loadAddon({})
  local key = ns.CharKey()
  assertEq(ns.NoteSkillGain(1), false, "no session yet: the point is dropped")
  assertEq(ns.GetSkillGain(), nil)
  assertEq(next(_G.FishTipsDB.chars), nil, "and no session was started for it")
  cast(S)
  assertEq(_G.FishTipsDB.chars[key].session.skillGain, nil, "absent until there is a point")
  assertEq(ns.NoteSkillGain(1), true)
  assertEq(ns.NoteSkillGain(2), true)
  assertEq(ns.GetSkillGain(), 3)
  assertEq(_G.FishTipsDB.chars[key].session.skillGain, 3, "kept in the session snapshot")
  ns.ResetSession()
  assertEq(ns.GetSkillGain(), nil, "it ends with the session")
  assertEq(ns.NoteSkillGain(1), false)
  assertEq(_G.FishTipsDB.chars[key].session, nil)
end)

test("restore_drops_a_malformed_skill_gain", function()
  local function restored(skillGain)
    local ns = loadAddon({ db = { version = 1, chars = {
      ["Tester-TestRealm"] = { session = { zones = {}, skillGain = skillGain } },
    } } })
    return _G.FishTipsDB.chars["Tester-TestRealm"].session.skillGain, ns.GetSkillGain()
  end
  for _, bad in ipairs({ "x", 0, -1, {}, true }) do
    local saved, live = restored(bad)
    assertEq(saved, nil, "a skill gain of " .. tostring(bad))
    assertEq(live, nil)
  end
  local saved, live = restored(3)
  assertEq(saved, 3, "a number of points is kept")
  assertEq(live, 3, "and is the restored session's gain")
end)

test("forever_a_skill_gain_files_nothing_under_a_guess", function()
  -- No surname yet: the key is a first-name guess, which only a cast may settle.
  local ns, S = loadForever({ setup = function(st) st.surname = nil end })
  assertEq(ns.NoteSkillGain(1), false)
  assertEq(next(_G.FishTipsDB.chars), nil, "a dropped point writes nothing")
  S.surname = "Surname"
  castForever(S)
  assertEq(ns.NoteSkillGain(2), true)
  assertSame(_G.FishTipsDB.chars[FOREVER_OWN].session.skillGain, 2, "the gain is the full-name session's")
  assertEq(_G.FishTipsDB.chars.Tester, nil)
end)

-- ---------------------------------------------------------------------------
-- Fishing skill: the setting (Settings.lua)
-- ---------------------------------------------------------------------------

test("fishing_skill_setting_sanitized", function()
  for _, stored in ipairs({ "garbage", true, 5 }) do
    local ns = loadAddon({ db = { version = 1, chars = {}, settings = { fishingSkill = stored } } })
    assertEq(ns.GetSettings().fishingSkill, "untilmaxed", "a stored " .. tostring(stored) .. " falls back to the default")
  end
  for _, stored in ipairs({ "untilmaxed", "always", "off" }) do
    local ns = loadAddon({ db = { version = 1, chars = {}, settings = { fishingSkill = stored } } })
    assertEq(ns.GetSettings().fishingSkill, stored, "a stored choice survives")
  end
end)

test("forever_slash_sets_the_skill_line", function()
  local ns, S = loadForever({})
  assertEq(slash(S, "skill off"), PREFIX .. "fishing skill: off.")
  assertEq(ns.GetSettings().fishingSkill, "off")
  assertEq(slash(S, "skill"), PREFIX .. "skill: untilmaxed | always | off  (currently off)")
end)

-- ---------------------------------------------------------------------------
-- Fishing skill: the reader (Skill.lua). The game's Fishing skill line as C_SkillInfo
-- reports it: Midnight Fishing (2911) on Retail, Fishing (356) in WoW: Forever.
-- ---------------------------------------------------------------------------
local MIDNIGHT_FISHING, CLASSIC_FISHING = 2911, 356

-- What the client now says about a skill line.
local function setSkill(S, id, name, rank, modifier, maxRank)
  S.skillLines[id] = { skillID = id, name = name, rank = rank, modifier = modifier or 0, maxRank = maxRank }
end

-- A world whose character has the skill line `id` at rank/cap, set before the addon
-- loads. `load` is loadAddon or loadForever.
local function loadWithSkill(load, id, name, rank, modifier, cap, opts)
  local o = {}
  for k, v in pairs(opts or {}) do o[k] = v end
  local setup = o.setup
  o.setup = function(st)
    setSkill(st, id, name, rank, modifier, cap)
    if setup then setup(st) end
  end
  return load(o)
end

-- A Retail character with Midnight Fishing at rank/300.
local function loadSkilled(rank, modifier, opts)
  return loadWithSkill(loadAddon, MIDNIGHT_FISHING, "Midnight Fishing", rank, modifier, 300, opts)
end

-- The client announces that some skill line changed (it never says which).
local function skillChanged(S) S.fire("SKILL_LINES_CHANGED") end

-- The line moved to a new rank, and the client said so.
local function skillUp(S, id, rank)
  S.skillLines[id].rank = rank
  skillChanged(S)
end

test("skill_line_reads_the_expansion_line", function()
  local ns, S = loadSkilled(285, 8)
  setSkill(S, CLASSIC_FISHING, "Fishing", 285, 0, 75)  -- the parent line: right rank, wrong cap, no bonus
  local sk = ns.GetSkillLine()
  assertSame(sk, { name = "Midnight Fishing", rank = 285, bonus = 8, cap = 300 }, "the skill line")
  assertEq(ns.SkillLineText(sk), "Midnight Fishing 285 |cff19ff19(+8)|r / 300")
  cast(S)
  skillChanged(S)
  assertEq(#S.skillRequests, 3, "one read for the ask, the cast and the event")
  for _, id in ipairs(S.skillRequests) do assertEq(id, MIDNIGHT_FISHING, "only its own line is ever asked for") end
end)

test("skill_line_text_formats", function()
  local ns, S = loadSkilled(7, 0)
  assertEq(ns.SkillLineText(ns.GetSkillLine()), "Midnight Fishing 7 / 300", "no bonus, no parentheses")
  S.skillLines[MIDNIGHT_FISHING].modifier = -5
  assertEq(ns.GetSkillLine().bonus, nil, "only a bonus above zero is one")
  assertEq(ns.SkillLineText(ns.GetSkillLine()), "Midnight Fishing 7 / 300")
  S.skillLines[MIDNIGHT_FISHING].modifier = 101
  assertEq(ns.SkillLineText(ns.GetSkillLine()), "Midnight Fishing 7 |cff19ff19(+101)|r / 300")
  setSkill(S, MIDNIGHT_FISHING, "Pesca de Medianoche", 285.9, 8.2, 300.5)
  assertEq(ns.SkillLineText(ns.GetSkillLine()), "Pesca de Medianoche 285 |cff19ff19(+8)|r / 300",
    "the name is the game's own, and the numbers are whole")
end)

test("skill_loads_lazily", function()
  local ns, S = loadSkilled(285, 8)
  assertSame(skillFrame(S).events, {}, "nothing is listened to before it is needed")
  assertEq(#S.skillRequests, 0, "and the client is asked for nothing")
  assertTrue(ns.GetSkillLine() ~= nil)  -- the window's first paint
  assertSame(skillFrame(S).events, { SKILL_LINES_CHANGED = true }, "the first ask starts it")
  assertEq(#S.skillRequests, 1)
  local _, S2 = loadSkilled(285, 8)
  cast(S2)
  assertSame(skillFrame(S2).events, { SKILL_LINES_CHANGED = true }, "and so does the first cast")
  assertEq(#S2.skillRequests, 1)
end)

test("no_skill_line_for_a_skill_that_cant_be_read", function()
  local SECRET = {}
  local function secret() _G.issecretvalue = function(v) return v == SECRET end end
  -- What the window gets, after a cast and an event, for a line the client reports as
  -- `line`. Always: nothing may hide the line but its own unreadability.
  local function shown(line, setup)
    local ns, S = loadAddon({ db = { settings = { fishingSkill = "always" } }, setup = function(st)
      st.skillLines[MIDNIGHT_FISHING] = line
      if setup then setup(st) end
    end })
    cast(S)
    skillChanged(S)
    local sk = ns.GetSkillLine(true)
    assertEq(ns.GetSkillGain(), nil)
    _G.issecretvalue = nil
    return sk
  end
  assertEq(shown(nil), nil, "a line the character doesn't have")
  assertEq(shown({ name = "Midnight Fishing", rank = 0, modifier = 0, maxRank = 0 }), nil, "a line with nothing in it")
  assertEq(shown({ name = "Midnight Fishing", rank = 0, modifier = 0, maxRank = 300 }), nil, "no rank")
  assertEq(shown({ name = "Midnight Fishing", rank = 5, modifier = 0, maxRank = 0 }), nil, "no cap")
  assertEq(shown({ name = "", rank = 5, modifier = 0, maxRank = 300 }), nil, "an empty name")
  assertEq(shown({ rank = 5, modifier = 0, maxRank = 300 }), nil, "no name")
  assertEq(shown({ name = "Midnight Fishing", rank = "5", modifier = 0, maxRank = 300 }), nil, "a rank that isn't a number")
  assertEq(shown({ name = "Midnight Fishing", rank = SECRET, modifier = 0, maxRank = 300 }, secret), nil, "a secret rank")
  assertEq(shown({ name = "Midnight Fishing", rank = 5, modifier = SECRET, maxRank = 300 }, secret), nil, "a secret bonus")
  assertEq(shown(nil, function()
    secret()
    _G.C_SkillInfo = { GetSkillLineInfoByID = function() return SECRET end }
  end), nil, "a secret answer")
  local line = { name = "Midnight Fishing", rank = 5, modifier = 0, maxRank = 300 }
  assertSame(shown(line), { name = "Midnight Fishing", rank = 5, cap = 300 }, "a readable line, for contrast")
end)

test("skill_first_read_is_a_baseline", function()
  local ns, S = loadSkilled(285, 8)
  local key = ns.CharKey()
  cast(S)
  catchFish(S, 111, 1)
  skillChanged(S)
  assertEq(ns.GetSkillGain(), nil, "a rank read for the first time is no gain")
  assertEq(ns.GetSkillLine(true).gain, nil)
  assertEq(_G.FishTipsDB.chars[key].session.skillGain, nil, "and nothing is saved")
  -- A skill learned in the middle of a session: its first rank is a baseline too.
  local ns2, S2 = loadAddon({})
  cast(S2)
  setSkill(S2, MIDNIGHT_FISHING, "Midnight Fishing", 1, 0, 300)
  skillChanged(S2)
  assertEq(ns2.GetSkillGain(), nil)
  skillUp(S2, MIDNIGHT_FISHING, 2)
  assertEq(ns2.GetSkillGain(), 1, "the point after it counts")
end)

test("a_skill_point_counts_once_however_it_is_noticed", function()
  local ns, S = loadSkilled(285, 8)
  local key = ns.CharKey()
  cast(S)
  catchFish(S, 111, 1)
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  skillUp(S, MIDNIGHT_FISHING, 286)            -- the client announces it
  assertEq(ns.GetSkillGain(), 1)
  assertEq(repaints, 1, "the new rank is repainted")
  skillChanged(S)
  skillChanged(S)
  assertEq(ns.GetSkillGain(), 1, "repeating the event adds nothing")
  assertEq(repaints, 1)
  S.skillLines[MIDNIGHT_FISHING].rank = 287    -- no event: the window's next paint notices
  assertSame(ns.GetSkillLine(true),
    { name = "Midnight Fishing", rank = 287, bonus = 8, cap = 300, gain = 2 }, "the line")
  skillChanged(S)
  assertEq(ns.GetSkillGain(), 2, "and the late event doesn't count it again")
  S.skillLines[MIDNIGHT_FISHING].rank = 289    -- neither: the next cast notices
  S.advance(20)
  cast(S)
  assertEq(ns.GetSkillGain(), 4)
  assertEq(_G.FishTipsDB.chars[key].session.skillGain, 4, "kept in the session snapshot")
end)

test("a_rise_before_the_first_cast_is_not_a_gain", function()
  -- A session restored at login and a rank that settles late: nothing was caught yet.
  local db = { version = 1, chars = { ["Tester-TestRealm"] = { session = {
    casts = 3, activeTime = 60, zones = {}, lastCastEpoch = 1720000000 - 60,
  } } } }
  local ns, S = loadAddon({ db = db })
  setSkill(S, MIDNIGHT_FISHING, "Midnight Fishing", 0, 0, 0)
  assertEq(ns.GetSkillLine(), nil)
  setSkill(S, MIDNIGHT_FISHING, "Midnight Fishing", 284, 0, 300)
  skillChanged(S)
  skillUp(S, MIDNIGHT_FISHING, 285)
  assertEq(ns.GetSkillLine().rank, 285)
  assertEq(ns.GetSkillGain(), nil, "no cast yet this login: a rise is the rank settling")
  cast(S)
  skillUp(S, MIDNIGHT_FISHING, 286)
  assertEq(ns.GetSkillGain(), 1, "after a cast it is a point")
end)

test("a_rank_that_fell_is_not_counted_on_the_way_back", function()
  local ns, S = loadSkilled(285, 0)
  cast(S)
  skillUp(S, MIDNIGHT_FISHING, 1)      -- a low value that doesn't last
  skillUp(S, MIDNIGHT_FISHING, 285)
  assertEq(ns.GetSkillGain(), nil, "back where it was: not 284 points")
  skillUp(S, MIDNIGHT_FISHING, 286)
  assertEq(ns.GetSkillGain(), 1, "the next real point counts")
end)

test("an_unrelated_skill_event_is_quiet", function()
  local ns, S = loadSkilled(285, 8)
  cast(S)
  local repaints, asked = 0, #S.skillRequests
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  skillChanged(S)  -- some other skill line moved
  assertEq(repaints, 0, "nothing to repaint")
  assertEq(ns.GetSkillGain(), nil)
  assertEq(#S.skillRequests, asked + 1, "it costs one read")
end)

test("a_bonus_that_comes_and_goes_repaints_and_is_no_gain", function()
  local ns, S = loadSkilled(285, 0)
  cast(S)
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  S.skillLines[MIDNIGHT_FISHING].modifier = 25  -- a lure goes on
  skillChanged(S)
  assertEq(repaints, 1)
  assertEq(ns.SkillLineText(ns.GetSkillLine()), "Midnight Fishing 285 |cff19ff19(+25)|r / 300")
  S.skillLines[MIDNIGHT_FISHING].modifier = 0   -- and runs out
  skillChanged(S)
  assertEq(repaints, 2)
  assertEq(ns.SkillLineText(ns.GetSkillLine()), "Midnight Fishing 285 / 300")
  assertEq(ns.GetSkillGain(), nil)
end)

test("a_point_noticed_at_the_next_cast_stays_with_its_session", function()
  -- The event never came. The cast after the catch notices the point, and it does so
  -- before that cast is recorded, which is where a session can end.
  local function outing(sessionEnd)
    local ns, S = loadSkilled(285, 0, { db = { settings = { sessionEnd = sessionEnd } } })
    cast(S)
    catchFish(S, 111, 1)
    S.skillLines[MIDNIGHT_FISHING].rank = 286
    S.advance(31 * 60)
    cast(S)
    return ns.GetSkillGain(), ns.GetTotals(ns.CharKey(), "session").casts
  end
  local gain, casts = outing("manual")
  assertEq(casts, 2, "the session goes on")
  assertEq(gain, 1, "and the point is its own")
  gain, casts = outing("idle")
  assertEq(casts, 1, "the idle rule started a new session")
  assertEq(gain, nil, "which did not earn the point")
end)

test("a_skill_point_with_no_live_session_is_not_counted", function()
  local ns, S = loadSkilled(285, 0)
  local key = ns.CharKey()
  cast(S)
  ns.ResetSession()                    -- the New session button
  skillUp(S, MIDNIGHT_FISHING, 286)
  assertEq(ns.GetSkillGain(), nil)
  assertEq(_G.FishTipsDB.chars[key].session, nil, "and no session is started for it")
  cast(S)
  assertEq(ns.GetSkillGain(), nil, "nor is it carried into the next one")
end)

test("skill_gain_survives_a_reload_and_ends_with_the_session", function()
  local ns, S = loadSkilled(285, 0)
  cast(S)
  skillUp(S, MIDNIGHT_FISHING, 286)
  assertEq(ns.GetSkillGain(), 1)
  local saved, epoch = deepCopy(_G.FishTipsDB), S.epoch
  -- A /reload a minute later: the saved data comes back, and the skill is read anew.
  local ns2, S2 = loadSkilled(286, 0, { db = saved, setup = function(st) st.epoch = epoch + 60 end })
  assertEq(ns2.GetSkillGain(), 1, "restored with the session")
  assertEq(ns2.GetSkillLine(true).gain, 1, "the first read after it is a baseline: nothing is counted twice")
  cast(S2)
  skillChanged(S2)
  assertEq(ns2.GetSkillGain(), 1)
  skillUp(S2, MIDNIGHT_FISHING, 287)
  assertEq(ns2.GetSkillGain(), 2, "and the session goes on counting")
  S2.advance(31 * 60)
  cast(S2)
  assertEq(ns2.GetSkillGain(), nil, "a new session starts without it")
  assertEq(ns2.GetSkillLine(true).gain, nil)
end)

test("skill_line_until_maxed", function()
  local ns = loadSkilled(300, 12)
  assertEq(ns.GetSkillLine(), nil, "at the cap there is nothing left to level, whatever the bonus")
  ns.GetSettings().fishingSkill = "always"
  assertSame(ns.GetSkillLine(), { name = "Midnight Fishing", rank = 300, bonus = 12, cap = 300 }, "Always shows it")
  local S
  ns, S = loadSkilled(299, 0)
  assertEq(ns.GetSkillLine().rank, 299, "one point short of the cap: shown")
  -- Reaching the cap doesn't make the line vanish: it stays to the end of that session.
  cast(S)
  skillUp(S, MIDNIGHT_FISHING, 300)
  assertSame(ns.GetSkillLine(true), { name = "Midnight Fishing", rank = 300, cap = 300, gain = 1 },
    "the session it maxed in")
  assertTrue(ns.GetSkillLine() ~= nil, "in the Lifetime view too")
  local saved, epoch = deepCopy(_G.FishTipsDB), S.epoch
  local ns3, S3 = loadSkilled(300, 0, { db = saved, setup = function(st) st.epoch = epoch + 60 end })
  assertTrue(ns3.GetSkillLine() ~= nil, "across a /reload")
  S3.advance(31 * 60)
  cast(S3)
  assertEq(ns3.GetSkillLine(), nil, "and is gone from the next session")
end)

test("skill_gain_is_given_only_when_asked_for", function()
  local ns, S = loadSkilled(285, 0)
  cast(S)
  skillUp(S, MIDNIGHT_FISHING, 286)
  assertEq(ns.GetSkillLine(true).gain, 1, "the Session view asks for it")
  assertEq(ns.GetSkillLine().gain, nil, "the Lifetime view doesn't")
  assertEq(ns.GetSkillLine(false).gain, nil)
end)

test("with_the_skill_line_disabled_nothing_about_it_happens", function()
  local ns, S = loadSkilled(285, 8, { db = { settings = { fishingSkill = "off" } } })
  local key = ns.CharKey()
  assertEq(ns.GetSkillLine(true), nil)
  cast(S)
  catchFish(S, 111, 1)
  skillUp(S, MIDNIGHT_FISHING, 286)  -- nobody listens
  S.advance(20)
  cast(S)
  assertEq(ns.GetSkillLine(true), nil)
  assertEq(#S.skillRequests, 0, "the client is asked for nothing")
  assertSame(skillFrame(S).events, {}, "no event is listened to")
  assertEq(_G.FishTipsDB.chars[key].session.skillGain, nil, "and nothing is saved")
end)

test("the_other_pins_hold_whatever_the_skill_line_does", function()
  -- A skill that doesn't rise adds nothing to what an outing stores, in any mode.
  local function outing(mode, rank)
    local db = storedDataAfterOuting({ db = { settings = { fishingSkill = mode } }, setup = function(st)
      setSkill(st, MIDNIGHT_FISHING, "Midnight Fishing", rank, 8, 300)
    end })
    local settings = deepCopy(DEFAULT_SETTINGS)
    settings.alertQuality, settings.includeJunk, settings.fishingSkill = "epic", false, mode
    settings.seenOptions = {}  -- settings were saved before: an updating player, who has seen nothing
    assertSame(db, {
      version = 1, addonVersion = "test", settings = settings,
      chars = { ["Tester-TestRealm"] = OUTING_CHARACTER },
    }, "saved data with the skill line on " .. mode)
  end
  outing("off", 285)
  outing("untilmaxed", 285)
  outing("always", 300)
end)

test("a_skill_gain_is_the_only_thing_added_to_what_is_saved", function()
  local ns, S = loadSkilled(285, 8)
  local key = ns.CharKey()
  cast(S)
  catchFish(S, 111, 2, 1)
  skillUp(S, MIDNIGHT_FISHING, 286)
  local zones = { Zone1 = { mapID = 1500, subs = { SubA = { mapID = 1500, items = {
    [111] = { count = 2, name = "Item111", quality = 1, link = "item:111" },
  } } } } }
  assertSame(_G.FishTipsDB.chars[key], {
    lifetime = { casts = 1, zones = deepCopy(zones) },
    session = {
      casts = 1, activeTime = 0, zones = zones, skillGain = 1,
      lastCastAt = 1000, lastCastEpoch = 1720000000, lastCastZone = "Zone1",
    },
  }, "saved character")
end)

test("turning_the_skill_line_off_takes_effect_at_once", function()
  local ns, S = loadSkilled(285, 0)
  cast(S)
  assertTrue(ns.GetSkillLine() ~= nil)
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  _G.SlashCmdList["FISHTIPS"]("skill off")
  assertEq(repaints, 1, "the window repaints without the line")
  assertSame(skillFrame(S).events, {}, "the listening stops")
  assertEq(ns.GetSkillLine(), nil)
  local asked = #S.skillRequests
  skillUp(S, MIDNIGHT_FISHING, 286)
  S.advance(20)
  cast(S)
  assertEq(#S.skillRequests, asked, "and nothing more is asked")
  -- Back on: a new baseline. The point gained meanwhile is not counted, and nothing
  -- counts again before a cast.
  _G.SlashCmdList["FISHTIPS"]("skill always")
  assertEq(ns.GetSkillLine(true).rank, 286)
  assertEq(ns.GetSkillLine(true).gain, nil)
  skillUp(S, MIDNIGHT_FISHING, 287)
  assertEq(ns.GetSkillGain(), nil, "no cast since it was turned on")
  S.advance(20)
  cast(S)
  skillUp(S, MIDNIGHT_FISHING, 288)
  assertEq(ns.GetSkillGain(), 1)
end)

test("the_options_dropdown_applies_the_skill_setting", function()
  local ns, S = loadSkilled(285, 0, { setup = function(st) st.installSettingsPanel() end })
  cast(S)
  assertSame(skillFrame(S).events, { SKILL_LINES_CHANGED = true })
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  ns.GetSettings().fishingSkill = "off"  -- what the dropdown does to the bound table
  S.panel.callbacks["FishTips_fishingSkill"]()
  assertSame(skillFrame(S).events, {}, "Disabled stops the listening")
  assertEq(ns.GetSkillLine(), nil)
  assertEq(repaints, 1)
  local choices = {}
  for _, o in ipairs(S.panel.byKey.fishingSkill.options()) do
    choices[#choices + 1] = o.value .. "=" .. o.label
  end
  assertEq(table.concat(choices, ", "), "untilmaxed=Until maxed, always=Always, off=Disabled")
  assertEq(S.panel.byKey.fishingSkill.name, "Show fishing skill")
  assertEq(S.panel.byKey.fishingSkill.parent, nil, "it depends on no other setting")
end)

test("demo_has_a_skill_line_of_its_own", function()
  local ns, S = loadSkilled(120, 0)
  ns.SetDemo(true)
  assertSame(ns.GetSkillLine(true),
    { name = "Midnight Fishing", rank = 285, bonus = 28, cap = 300, gain = 3, lure = 512 }, "the demo line")
  assertEq(ns.GetSkillLine().gain, nil)
  assertEq(#S.skillRequests, 0, "the mock asks the client nothing")
  ns.GetSettings().fishingSkill = "off"
  assertEq(ns.GetSkillLine(true), nil, "Disabled hides the mock too")
  local nsF = loadForever({})
  nsF.SetDemo(true)
  assertSame(nsF.GetSkillLine(true),
    { name = "Fishing", rank = 7, bonus = 25, cap = 75, gain = 2, lure = 512 }, "that game's demo line")
end)

-- ---- the same reader in WoW: Forever, whose one Fishing line is capped by training

-- A Forever character with Fishing at rank/cap.
local function loadForeverSkilled(rank, modifier, cap, opts)
  return loadWithSkill(loadForever, CLASSIC_FISHING, "Fishing", rank, modifier, cap, opts)
end

test("forever_skill_line_reads_the_classic_line", function()
  local ns, S = loadForeverSkilled(7, 25, 75)
  setSkill(S, 2943, "Fishing", 7, 25, 75)  -- its child line says the same, and is never asked for
  local sk = ns.GetSkillLine()
  assertSame(sk, { name = "Fishing", rank = 7, bonus = 25, cap = 75 }, "the skill line")
  assertEq(ns.SkillLineText(sk), "Fishing 7 |cff19ff19(+25)|r / 75")
  castForever(S)
  skillChanged(S)
  assertEq(#S.skillRequests, 3)
  for _, id in ipairs(S.skillRequests) do assertEq(id, CLASSIC_FISHING, "only its own line is ever asked for") end
end)

test("forever_skill_line_stays_at_a_training_tier", function()
  local function shown(rank, cap)
    local ns = loadForeverSkilled(rank, 0, cap)
    return ns.GetSkillLine() ~= nil
  end
  assertEq(shown(6, 75), true)
  assertEq(shown(75, 75), true, "capped at a tier: a trainer raises it, so the line stays")
  assertEq(shown(150, 150), true)
  assertEq(shown(225, 225), true)
  assertEq(shown(300, 300), false, "the end of the range")
  assertEq(shown(300, 375), true, "unless the range ever grows past it")
  -- Reaching the end keeps the line for the rest of that session, as on Retail.
  local ns, S = loadForeverSkilled(299, 0, 300)
  castForever(S)
  skillUp(S, CLASSIC_FISHING, 300)
  assertSame(ns.GetSkillLine(true), { name = "Fishing", rank = 300, cap = 300, gain = 1 }, "the session it maxed in")
  S.advance(31 * 60)
  castForever(S)
  assertEq(ns.GetSkillLine(), nil, "gone from the next session")
  ns.GetSettings().fishingSkill = "always"
  assertTrue(ns.GetSkillLine() ~= nil, "Always still shows it")
end)

test("forever_a_trainer_visit_repaints_and_is_no_gain", function()
  local ns, S = loadForeverSkilled(75, 0, 75)
  castForever(S)
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  S.skillLines[CLASSIC_FISHING].maxRank = 150
  skillChanged(S)
  assertEq(repaints, 1)
  assertEq(ns.SkillLineText(ns.GetSkillLine()), "Fishing 75 / 150")
  assertEq(ns.GetSkillGain(), nil)
end)

test("forever_skill_gain_counts_and_survives_a_reload", function()
  local ns, S = loadForeverSkilled(6, 0, 75)
  castForever(S)
  catchFish(S, 111, 1)
  skillUp(S, CLASSIC_FISHING, 7)
  assertEq(ns.GetSkillLine(true).gain, 1)
  assertEq(_G.FishTipsDB.chars[FOREVER_OWN].session.skillGain, 1, "under the full-name key")
  local saved, epoch = deepCopy(_G.FishTipsDB), S.epoch
  local ns2, S2 = loadForeverSkilled(7, 0, 75, { db = saved, setup = function(st) st.epoch = epoch + 60 end })
  assertEq(ns2.GetSkillLine(true).gain, 1, "restored, and not counted twice")
  castForever(S2)
  skillUp(S2, CLASSIC_FISHING, 8)
  assertEq(ns2.GetSkillGain(), 2)
end)

test("forever_nothing_about_the_skill_happens_when_disabled", function()
  local db = storedDataAfterOuting({ db = { settings = { fishingSkill = "off" } }, setup = function(st)
    st.forever()
    setSkill(st, CLASSIC_FISHING, "Fishing", 7, 25, 75)
  end })
  local settings = deepCopy(DEFAULT_SETTINGS)
  settings.alertQuality, settings.includeJunk = "epic", false  -- the outing's two slash commands
  settings.priceDetail, settings.fishingSkill = "all", "off"
  settings.seenOptions = {}  -- settings were saved before: an updating player, who has seen nothing
  assertSame(db, {
    version = 1, addonVersion = "test", settings = settings,
    chars = { [FOREVER_OWN] = OUTING_CHARACTER },
  }, "saved data")
  local ns, S = loadForeverSkilled(7, 25, 75, { db = { settings = { fishingSkill = "off" } } })
  castForever(S)
  skillUp(S, CLASSIC_FISHING, 8)
  assertEq(ns.GetSkillLine(true), nil)
  assertEq(#S.skillRequests, 0, "the client is asked for nothing")
  assertSame(skillFrame(S).events, {}, "no event is listened to")
  assertEq(ns.GetSkillGain(), nil)
end)

test("forever_a_skill_read_files_nothing_under_a_guess", function()
  -- No surname yet: reads answer under a first-name guess, which nothing is filed under.
  local ns, S = loadForeverSkilled(7, 0, 75, { setup = function(st) st.surname = nil end })
  assertEq(ns.GetSkillLine(true).rank, 7)
  skillUp(S, CLASSIC_FISHING, 8)
  assertEq(ns.GetSkillLine(true).gain, nil)
  assertEq(next(_G.FishTipsDB.chars), nil, "reading the skill writes nothing")
end)

-- ---------------------------------------------------------------------------
-- Fishing skill: the lure on the pole (Skill.lua). A lure is a temporary enchant on the
-- item in the pole's slot. The stub's lure runs out with the stub clock, and the test
-- fires the skill event the game sends when it goes.
-- ---------------------------------------------------------------------------

local ROD_SLOT, MAIN_HAND = 28, 16           -- where the pole is equipped: Retail, Forever
local ROD, POLE, STAFF = 244711, 6256, 2495  -- a Retail rod; a Forever pole; some other weapon
local LURE_OUT = "your lure ran out."
local NO_LURE = "you're fishing without a lure."

-- The lure's two lines reach the player through the catch-alert notifier, which the
-- window's side prints (UI.lua, not loaded here). This stands in for it: every lure
-- notice of the world just loaded is kept in S.lureNotes, with whether it was silent.
local function watchLure(ns, S)
  S.lureNotes = {}
  ns.RegisterCatchAlert(function(items)
    if items.sound ~= "lure" then return end
    for _, it in ipairs(items) do
      S.lureNotes[#S.lureNotes + 1] = { line = it.line, silent = items.silent }
    end
  end)
end

-- A Retail character at rank/300 with a rod in the fishing tool slot.
local function loadRod(rank, opts)
  local ns, S = loadSkilled(rank or 285, 0, opts)
  S.inventory[ROD_SLOT] = ROD
  watchLure(ns, S)
  return ns, S
end

-- A Forever character at rank/cap with a fishing pole in the main hand.
local function loadPole(rank, cap, opts)
  local ns, S = loadForeverSkilled(rank or 7, 0, cap or 75, opts)
  S.inventory[MAIN_HAND] = POLE
  S.itemClass[POLE] = { 2, 20 }   -- a weapon, of the fishing-pole kind
  S.itemClass[STAFF] = { 2, 10 }  -- a weapon, of another kind
  watchLure(ns, S)
  return ns, S
end

-- The lure tag the window would draw beside the skill, and its tone.
local function lureTag(ns)
  local sk = ns.GetSkillLine()
  if not sk then return nil end
  return ns.SkillLureText(sk)
end

-- How many times a lure line was said: as a notice, or printed straight to chat.
local function said(S, text)
  local n = 0
  for _, l in ipairs(S.printed) do if l == PREFIX .. text then n = n + 1 end end
  for _, note in ipairs(S.lureNotes) do if note.line == text then n = n + 1 end end
  return n
end

-- How many times the lure was said to have run out, and how many reminders that there
-- is none were given.
local function lureLines(S) return said(S, LURE_OUT) end
local function reminders(S) return said(S, NO_LURE) end

test("the_lure_is_read_from_the_fishing_tool_slot", function()
  local ns, S = loadRod()
  assertEq(lureTag(ns), nil, "no lure, and none seen this session: nothing to say")
  S.setLure(MAIN_HAND, 1700)  -- a weapon's own enchant is in another slot, and never asked for
  assertEq(lureTag(ns), nil)
  S.setLure(ROD_SLOT, 500)
  local sk = ns.GetSkillLine()
  assertNear(sk.lure, 500, "the seconds the lure has left")
  assertEq(sk.noLure, nil)
  assertEq(ns.SkillLureText(sk), "Lure 8m")
  assertSame(S.enchantRequests, { ROD_SLOT, ROD_SLOT, ROD_SLOT }, "only the rod's slot, once per look")
end)

test("no_rod_in_the_slot_claims_nothing", function()
  local ns, S = loadSkilled(285, 0)
  S.setLure(ROD_SLOT, 500)
  cast(S)
  assertEq(lureTag(ns), nil)
  assertEq(#S.enchantRequests, 0, "an empty slot isn't asked for its enchant")
end)

test("the_lure_tag_counts_whole_minutes_down", function()
  local ns, S = loadRod()
  local function tagAt(seconds)
    S.setLure(ROD_SLOT, seconds)
    return lureTag(ns)
  end
  assertEq(tagAt(600), "Lure 10m")
  assertEq(tagAt(599), "Lure 9m", "rounded down: never more time than is left")
  assertEq(tagAt(60), "Lure 1m")
  assertEq(select(2, tagAt(61)), nil, "no tone while there is time")
  local text, tone = tagAt(59.5)
  assertEq(text, "Lure <1m", "the last minute")
  assertEq(tone, "soon")
end)

test("the_lure_is_looked_at_lazily", function()
  local ns, S = loadRod()
  S.setLure(ROD_SLOT, 500)
  assertEq(#S.enchantRequests, 0, "nothing is asked before it is needed")
  assertEq(#S.timers, 0)
  cast(S)
  assertEq(#S.enchantRequests, 1, "a cast looks at the pole")
  assertEq(#S.timers, 0, "and asks for no repaint: only a paint does")
  skillChanged(S)
  assertEq(#S.enchantRequests, 2, "and so does the skill event, which is also the lure's")
  assertSame(skillFrame(S).events, { SKILL_LINES_CHANGED = true }, "no event of its own")
  assertEq(lureTag(ns), "Lure 8m")
end)

test("with_the_skill_line_disabled_nothing_about_the_lure_happens", function()
  local ns, S = loadRod(285, { db = { settings = { fishingSkill = "off" } } })
  local key = ns.CharKey()
  S.setLure(ROD_SLOT, 30)
  cast(S)
  skillChanged(S)
  assertEq(ns.GetSkillLine(), nil)
  S.advance(31)
  skillChanged(S)
  cast(S)
  assertEq(#S.enchantRequests, 0, "the client is asked for nothing")
  assertEq(#S.timers, 0, "no repaint is scheduled")
  assertEq(lureLines(S), 0, "nothing is said")
  local sess = _G.FishTipsDB.chars[key].session
  assertEq(sess.lureEnd, nil, "and nothing is remembered")
  assertEq(sess.lureGone, nil)
end)

test("turning_the_skill_line_off_stops_the_lure_too", function()
  local ns, S = loadRod()
  S.setLure(ROD_SLOT, 45)
  cast(S)
  assertEq(lureTag(ns), "Lure <1m")  -- the paint asked for a repaint at the lure's end
  slash(S, "skill off")
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  S.advance(60)
  assertEq(repaints, 0, "the pending repaint does nothing once the line is off")
  assertEq(lureLines(S), 0)
end)

test("a_lure_is_remembered_only_in_a_live_session", function()
  local ns, S = loadRod()
  local key = ns.CharKey()
  S.setLure(ROD_SLOT, 500)
  assertEq(lureTag(ns), "Lure 8m", "shown before any cast")
  assertEq(next(_G.FishTipsDB.chars), nil, "but nothing is remembered: a session starts with a cast")
  S.setLure(ROD_SLOT, nil)
  skillChanged(S)
  assertEq(lureTag(ns), nil, "so taking it off leaves nothing to say")
  S.setLure(ROD_SLOT, 500)
  cast(S)
  assertEq(_G.FishTipsDB.chars[key].session.lureEnd, S.epoch + 500, "the cast's session notes when the lure is due to end")
  ns.ResetSession()
  S.setLure(ROD_SLOT, nil)
  assertEq(ns.GetLure(), nil, "a session that was reset has forgotten its lure")
  assertEq(lureTag(ns), "No lure", "but that it had one is kept, and sets what the next session expects")
end)

test("a_lure_adds_only_its_own_fields_to_what_is_saved", function()
  local function outing(lure)
    local ns, S = loadRod()
    if lure then S.setLure(ROD_SLOT, lure) end
    cast(S)
    catchFish(S, 111, 1, 1)
    S.advance(30)
    skillChanged(S)
    cast(S)
    return deepCopy(_G.FishTipsDB.chars[ns.CharKey()]), S
  end
  local plain = outing()
  local on, S1 = outing(500)
  plain.session.lureEnd = S1.epoch + 470
  assertSame(on, plain, "a lure that is on adds the second it is due to end")
  local out = outing(20)
  plain.session.lureEnd, plain.session.lureGone = nil, true
  assertSame(out, plain, "one that ran out leaves only the mark that it is gone")
end)

test("restore_drops_a_malformed_lure", function()
  local function restored(lureEnd, lureGone)
    loadAddon({ db = { version = 1, chars = {
      ["Tester-TestRealm"] = { session = { zones = {}, lureEnd = lureEnd, lureGone = lureGone } },
    } } })
    local sess = _G.FishTipsDB.chars["Tester-TestRealm"].session
    return sess.lureEnd, sess.lureGone
  end
  for _, bad in ipairs({ "x", {}, true }) do
    assertEq(restored(bad, nil), nil, "a due time of " .. tostring(bad))
  end
  for _, bad in ipairs({ "x", {}, 1, false }) do
    assertEq(select(2, restored(nil, bad)), nil, "a gone mark of " .. tostring(bad))
  end
  local lureEnd, lureGone = restored(1720000300, nil)
  assertEq(lureEnd, 1720000300, "a number is kept")
  assertEq(lureGone, nil)
  assertEq(select(2, restored(nil, true)), true, "and so is the mark")
end)

test("a_lure_running_out_while_fishing_says_so_once_however_it_is_noticed", function()
  -- A session with a one-minute lure, and the minute gone by.
  local function lureJustRanOut()
    local ns, S = loadRod()
    S.setLure(ROD_SLOT, 60)
    cast(S)
    S.advance(61)
    return ns, S
  end
  -- Whatever notices first, every later look stays quiet.
  local function andOnlyOnce(ns, S, how)
    assertEq(lureLines(S), 1, how)
    local text, tone = lureTag(ns)
    assertEq(text, "No lure", how)
    assertEq(tone, "gone")
    skillChanged(S)
    ns.GetSkillLine()
    S.advance(20)
    cast(S)
    assertEq(lureLines(S), 1, how .. ", and it is said once")
  end

  local ns, S = lureJustRanOut()
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  skillChanged(S)  -- the bonus went with the lure, and the game says a skill line changed
  assertEq(repaints, 1, "the line is repainted")
  andOnlyOnce(ns, S, "noticed by the event")

  ns, S = lureJustRanOut()
  ns.GetSkillLine()
  andOnlyOnce(ns, S, "noticed by a paint of the window")

  ns, S = lureJustRanOut()
  cast(S)
  andOnlyOnce(ns, S, "noticed by the next cast")
end)

-- The game takes two or three seconds to remove a lure whose time is up, and reports the
-- enchant meanwhile. `timed` is whether it still reports a running time then.
local function lingering(timed)
  return function(st)
    st.lureLinger = 3
    st.lureLingerTimed = timed
  end
end

test("a_lure_at_its_end_keeps_its_tag_until_the_game_removes_it", function()
  for _, timed in ipairs({ true, false }) do
    local how = timed and "its time at zero" or "no time reported"
    local ns, S = loadRod(285, { setup = lingering(timed) })
    S.setLure(ROD_SLOT, 60)
    cast(S)
    local repaints = 0
    ns.RegisterRefresh(function()  -- the open window
      repaints = repaints + 1
      ns.GetSkillLine()
    end)
    assertEq(lureTag(ns), "Lure 1m")
    S.advance(61)  -- the time is up; the game hasn't removed the enchant yet
    assertEq(repaints, 1, how .. ": the repaint asked for at the lure's end")
    local text, tone = lureTag(ns)
    assertEq(text, "Lure <1m", how .. ": the tag stays, with no blank moment")
    assertEq(tone, "soon")
    assertEq(lureLines(S), 0, how .. ": and nothing is said while the lure is still on")
    local pending = 0
    for _, t in ipairs(S.timers) do if not t.done then pending = pending + 1 end end
    assertEq(pending, 0, how .. ": nothing is scheduled; the game's own event ends the wait")
    S.advance(2.5)
    skillChanged(S)  -- the game removes it, and says a skill line changed
    assertEq(lureTag(ns), "No lure", how)
    assertEq(lureLines(S), 1, how .. ": said once it is really gone")
    assertEq(repaints, 2)
  end
end)

test("an_enchant_with_no_time_is_the_lure_only_at_the_lures_due_time", function()
  -- Before any cast there is no session to say a lure was due: nothing is claimed.
  local ns, S = loadRod(285, { setup = lingering(false) })
  S.setLure(ROD_SLOT, 60)
  S.advance(61)
  assertEq(lureTag(ns), nil, "an enchant with no time, and no lure known to be ending")
  -- With its time at zero the enchant speaks for itself.
  local ns2, S2 = loadRod(285, { setup = lingering(true) })
  S2.setLure(ROD_SLOT, 60)
  S2.advance(61)
  assertEq(lureTag(ns2), "Lure <1m")
  _G.C_PaperDollInfo.GetTemporaryEnchantmentInfo = function()
    return { enchantID = 8675, remainingTimeMs = -400, chargesRemaining = 0, hasExpirationTime = true }
  end
  assertEq(lureTag(ns2), "Lure <1m", "a time below zero is zero")
end)

test("forever_a_lure_at_its_end_is_said_at_once_fishing_or_not", function()
  -- Fishing through the lure's end: the tag holds, then the line comes.
  local ns, S = loadPole(7, 75, { setup = lingering(true) })
  S.setLure(MAIN_HAND, 60, 263)
  castForever(S)
  S.advance(61)
  assertEq(lureTag(ns), "Lure <1m")
  S.advance(2.5)
  skillChanged(S)
  skillChanged(S)
  assertEq(lureTag(ns), "No lure")
  assertEq(lureLines(S), 1, "said while fishing")
  assertEq(reminders(S), 0)

  -- The same lure ending during a break longer than the pause grace. A first lure was
  -- taken off by hand, a second put on, and nobody cast while it ran down.
  ns, S = loadPole(7, 75, { setup = lingering(true) })
  S.setLure(MAIN_HAND, 600, 263)
  castForever(S)
  stopChannel(S)
  S.advance(20)
  S.setLure(MAIN_HAND, nil)
  skillChanged(S)
  assertEq(lureTag(ns), "No lure", "taken off by hand")
  assertEq(lureLines(S), 0, "which is never announced")
  S.setLure(MAIN_HAND, 600, 263)
  skillChanged(S)
  assertEq(lureTag(ns), "Lure 10m")
  S.advance(603)
  skillChanged(S)
  assertEq(lureTag(ns), "No lure")
  assertEq(lureLines(S), 1, "said at once, though the session is paused: a lure doesn't pause")
  castForever(S)
  assertEq(reminders(S), 1, "and whoever was away is reminded at the next cast")
  assertEq(lureLines(S), 1, "by the reminder, not by the news again")
end)

test("a_lure_that_runs_out_during_a_break_is_said_then_and_recalled_at_the_next_cast", function()
  local ns, S = loadRod()
  S.setLure(ROD_SLOT, 400)
  cast(S)
  stopChannel(S)
  S.advance(10 * 60)  -- past the 5-minute grace: the session is paused, and the lure ended meanwhile
  skillChanged(S)
  assertEq(lureLines(S), 1, "said as it happens: the pause is about the stats, and a lure doesn't pause")
  assertEq(lureTag(ns), "No lure")
  cast(S)
  assertEq(reminders(S), 1, "whoever was away is reminded as fishing resumes")
  assertEq(lureLines(S), 1, "by the reminder, not by the news again")
  S.advance(20)
  cast(S)
  assertEq(reminders(S), 1, "once: the cast after it resumes nothing")
end)

test("a_cast_that_notices_the_lure_ran_out_says_that_and_nothing_more", function()
  local _, S = loadRod()
  S.setLure(ROD_SLOT, 400)
  cast(S)
  stopChannel(S)
  S.advance(10 * 60)  -- it ended during the break, and no event said so
  cast(S)
  assertEq(lureLines(S), 1, "the cast is what noticed")
  assertEq(reminders(S), 0, "one line per cast, never both")
end)

test("a_break_that_ends_the_session_leaves_a_reminder_for_the_next_one", function()
  local ns, S = loadRod()
  local key = ns.CharKey()
  S.setLure(ROD_SLOT, 400)
  cast(S)
  stopChannel(S)
  S.advance(31 * 60)
  cast(S)  -- the idle rule starts a new session
  assertEq(_G.FishTipsDB.chars[key].usedLure, true, "the session that ended had a lure")
  assertEq(lureLines(S), 0, "its lure is not the new session's news")
  assertEq(reminders(S), 1, "but a player who uses lures is told that this one has none")
  assertEq(lureTag(ns), "No lure")
end)

test("a_lure_taken_off_early_is_quiet", function()
  local ns, S = loadRod()
  S.setLure(ROD_SLOT, 500)
  cast(S)
  S.advance(100)
  S.setLure(ROD_SLOT, nil)
  skillChanged(S)
  assertEq(lureLines(S), 0, "the player's own doing is not announced")
  assertEq(lureTag(ns), "No lure", "the line still says there is none")
  S.advance(500)  -- past the time it would have run out
  skillChanged(S)
  cast(S)
  assertEq(lureLines(S), 0, "and its old due time means nothing any more")
  assertEq(reminders(S), 1, "fishing that resumes without one still gets the reminder")
end)

test("a_new_lure_replaces_the_tag_and_is_news_again_when_it_runs_out", function()
  local ns, S = loadRod()
  local key = ns.CharKey()
  S.setLure(ROD_SLOT, 60)
  cast(S)
  S.advance(61)
  skillChanged(S)
  assertEq(lureTag(ns), "No lure")
  S.setLure(ROD_SLOT, 600)
  skillChanged(S)
  assertEq(lureTag(ns), "Lure 10m")
  assertEq(_G.FishTipsDB.chars[key].session.lureGone, nil, "the mark is taken back")
  S.advance(590)
  cast(S)
  S.advance(11)
  skillChanged(S)
  assertEq(lureLines(S), 2, "each lure that runs out is said")
end)

test("a_skill_event_repaints_for_the_lure_only_when_its_tag_changes", function()
  local ns, S = loadRod()
  S.setLure(ROD_SLOT, 500)
  cast(S)
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  skillChanged(S)
  assertEq(repaints, 0, "the same minute: nothing to repaint")
  S.advance(30)
  skillChanged(S)
  assertEq(repaints, 1, "a minute less: the line is repainted")
end)

test("until_maxed_a_lure_brings_the_line_back", function()
  local ns, S = loadRod(300)
  assertEq(ns.GetSkillLine(), nil, "maxed, no lure: no line")
  S.setLure(ROD_SLOT, 500)
  assertEq(lureTag(ns), "Lure 8m", "a lure on the rod shows the line, before any cast")
  S.setLure(ROD_SLOT, nil)
  assertEq(ns.GetSkillLine(), nil, "off again with no session to remember it: no line")
  S.setLure(ROD_SLOT, 500)
  cast(S)
  S.advance(501)
  skillChanged(S)
  assertEq(lureTag(ns), "No lure", "the session that had a lure keeps the line once it is gone")
  S.inventory[ROD_SLOT] = nil
  assertTrue(ns.GetSkillLine() ~= nil, "even with the rod put away")
  assertEq(lureTag(ns), nil, "though nothing is said about a lure then")
  S.inventory[ROD_SLOT] = ROD
  stopChannel(S)
  S.advance(31 * 60)
  cast(S)
  assertEq(lureTag(ns), "No lure", "the next session expects a lure too, and shows that it has none")
  stopChannel(S)
  S.advance(31 * 60)
  cast(S)
  assertEq(ns.GetSkillLine(), nil, "the session after one without a lure is back to no line")
end)

test("the_lure_minutes_count_down_while_the_window_paints", function()
  local ns, S = loadRod()
  S.setLure(ROD_SLOT, 150)
  cast(S)
  local repaints = 0
  ns.RegisterRefresh(function()  -- the open window: every repaint asks for the line again
    repaints = repaints + 1
    ns.GetSkillLine()
  end)
  assertEq(lureTag(ns), "Lure 2m")
  assertEq(#S.timers, 1, "the paint asks for one more, for when the minute changes")
  lureTag(ns)
  lureTag(ns)
  assertEq(#S.timers, 1, "further paints in that minute ask for nothing")
  S.advance(29)
  assertEq(repaints, 0)
  S.advance(2)
  assertEq(repaints, 1, "repainted just past the whole minute")
  assertEq(lureTag(ns), "Lure 1m")
  S.advance(60)
  assertEq(repaints, 2)
  assertEq(lureTag(ns), "Lure <1m")
  S.advance(60)
  assertEq(repaints, 3, "and once more as the lure ends")
  assertEq(lureTag(ns), "No lure")
  assertEq(lureLines(S), 1, "which is also when its running out is noticed")
  local pending = 0
  for _, t in ipairs(S.timers) do if not t.done then pending = pending + 1 end end
  assertEq(pending, 0, "with no lure left there is nothing to wait for")
end)

test("a_closed_window_stops_the_lure_countdown", function()
  local ns, S = loadRod()
  S.setLure(ROD_SLOT, 150)
  cast(S)
  lureTag(ns)  -- one paint, then the window is closed: nothing asks for the line again
  S.advance(31)
  assertEq(#S.timers, 1, "the one repaint ran, and nothing armed another")
  -- A lure put on anew replaces the pending repaint instead of adding to it.
  local ns2, S2 = loadRod()
  S2.setLure(ROD_SLOT, 150)
  cast(S2)
  lureTag(ns2)
  S2.setLure(ROD_SLOT, 600)
  local repaints = 0
  ns2.RegisterRefresh(function() repaints = repaints + 1 end)
  lureTag(ns2)
  S2.advance(31)
  assertEq(repaints, 1, "the old lure's repaint does nothing; the new one's is the only one")
end)

test("a_lure_the_client_wont_hand_out_is_neither_shown_nor_missed", function()
  local SECRET = {}
  local function seen(setup)
    local ns, S = loadRod()
    S.setLure(ROD_SLOT, 60)
    cast(S)
    S.advance(61)  -- the lure the session knew has run its time
    _G.issecretvalue = function(v) return v == SECRET end
    setup()
    skillChanged(S)
    local tag = lureTag(ns)
    _G.issecretvalue = nil
    return tag, lureLines(S)
  end
  local function assertSilent(how, setup)
    local tag, lines = seen(setup)
    assertEq(tag, nil, how .. ": nothing is shown")
    assertEq(lines, 0, how .. ": and nothing is announced on a guess")
  end
  local function enchant(answer)
    return function() _G.C_PaperDollInfo.GetTemporaryEnchantmentInfo = function() return answer end end
  end
  assertSilent("a secret item in the slot", function() _G.GetInventoryItemID = function() return SECRET end end)
  assertSilent("a secret answer", enchant(SECRET))
  assertSilent("a secret time", enchant({ remainingTimeMs = SECRET, hasExpirationTime = true }))
  assertSilent("an answer that isn't a table", enchant("x"))
  assertSilent("a time that isn't a number", enchant({ remainingTimeMs = "x", hasExpirationTime = true }))
  local tag, lines = seen(enchant({ remainingTimeMs = 0, hasExpirationTime = false }))
  assertEq(tag, "Lure <1m", "an enchant with no running time, as the lure is due to end, is the lure still on")
  assertEq(lines, 0, "so nothing is announced yet")
  tag, lines = seen(function() end)
  assertEq(tag, "No lure", "a plain 'no enchant' is the one answer that means it")
  assertEq(lines, 1)
end)

test("the_lure_is_remembered_across_a_reload", function()
  local _, S = loadRod()
  S.setLure(ROD_SLOT, 300)
  cast(S)
  local saved, epoch = deepCopy(_G.FishTipsDB), S.epoch
  -- A /reload two minutes later: the lure is still on the rod.
  local ns2, S2 = loadRod(285, { db = saved, setup = function(st) st.epoch = epoch + 120 end })
  S2.setLure(ROD_SLOT, 180)
  assertEq(lureTag(ns2), "Lure 3m")
  assertEq(lureLines(S2), 0)
  -- A /reload six minutes later: it ran out meanwhile, and the session is paused.
  local ns3, S3 = loadRod(285, { db = deepCopy(saved), setup = function(st) st.epoch = epoch + 360 end })
  assertEq(lureTag(ns3), "No lure", "the saved session had a lure, and it is gone")
  assertEq(lureLines(S3), 0, "a lure already gone at the first look after a reload is old news")
  cast(S3)
  assertEq(lureLines(S3), 0)
  assertEq(reminders(S3), 1, "the reminder at the first cast back covers it")
end)

test("demo_shows_a_lure_without_asking_the_client", function()
  local ns, S = loadRod()
  ns.SetDemo(true)
  assertEq(ns.SkillLureText(ns.GetSkillLine()), "Lure 8m")
  assertEq(#S.enchantRequests, 0)
  assertEq(#S.timers, 0, "the mock lure doesn't count down")
end)

-- ---- who is reminded: the lureReminders setting

-- A session's break: the channel ends and `minutes` pass with no cast.
local function breakFor(S, minutes)
  stopChannel(S)
  S.advance(minutes * 60)
end

test("lure_reminders_say_nothing_to_a_player_who_never_used_a_lure", function()
  local ns, S = loadRod()
  local key = ns.CharKey()
  cast(S)
  breakFor(S, 6)
  cast(S)            -- resumes after a pause
  breakFor(S, 31)
  cast(S)            -- a new session
  assertEq(lureTag(ns), nil, "no tag")
  assertEq(reminders(S), 0, "no reminder")
  assertEq(lureLines(S), 0)
  assertEq(_G.FishTipsDB.chars[key].usedLure, nil, "and nothing is kept about lures")
end)

test("lure_reminders_follow_the_last_session", function()
  local ns, S = loadRod()
  local key = ns.CharKey()
  S.setLure(ROD_SLOT, 60)
  cast(S)            -- session 1, fished with a lure
  S.advance(61)
  skillChanged(S)
  assertEq(lureLines(S), 1)
  breakFor(S, 31)
  cast(S)            -- session 2 starts without one
  assertEq(reminders(S), 1, "a player who used a lure last time is told as the session starts")
  assertEq(lureTag(ns), "No lure")
  breakFor(S, 6)
  cast(S)
  assertEq(reminders(S), 1, "an inherited habit buys no reminder after a pause")
  assertEq(lureTag(ns), "No lure", "the tag stays for the session")
  breakFor(S, 31)
  cast(S)            -- session 3: the one before it had no lure
  assertEq(_G.FishTipsDB.chars[key].usedLure, nil, "a session without a lure clears the habit")
  assertEq(reminders(S), 1, "so nothing more is said")
  assertEq(lureTag(ns), nil, "or shown")
end)

test("lure_reminders_always_need_no_history", function()
  local ns, S = loadRod(285, { db = { settings = { lureReminders = "always" } } })
  assertEq(lureTag(ns), "No lure", "never a lure, and it is shown all the same")
  cast(S)
  assertEq(reminders(S), 1, "said at the session's first cast")
  S.advance(20)
  cast(S)
  assertEq(reminders(S), 1, "not at every cast")
  breakFor(S, 6)
  cast(S)
  assertEq(reminders(S), 2, "again when fishing resumes after a pause")
  S.setLure(ROD_SLOT, 900)
  breakFor(S, 6)
  cast(S)
  assertEq(reminders(S), 2, "with a lure on there is nothing to remind of")
  S.setLure(ROD_SLOT, nil)
  S.inventory[ROD_SLOT] = nil
  breakFor(S, 6)
  cast(S)
  assertEq(reminders(S), 2, "nor without a rod to put one on")
  assertEq(lureTag(ns), nil)
  breakFor(S, 31)
  S.inventory[ROD_SLOT] = ROD
  cast(S)
  assertEq(reminders(S), 3, "and at the first cast of every new session")
  -- A maxed character under "Until maxed": always means the line is there to carry the tag.
  local ns2 = loadRod(300, { db = { settings = { lureReminders = "always" } } })
  assertEq(lureTag(ns2), "No lure")
end)

test("lure_reminders_disabled_leave_only_the_countdown", function()
  local ns, S = loadRod(300, { db = { settings = { lureReminders = "off" } } })
  local key = ns.CharKey()
  S.setLure(ROD_SLOT, 60)
  cast(S)
  assertEq(lureTag(ns), "Lure 1m", "the time left still shows")
  S.advance(61)
  skillChanged(S)
  assertEq(lureLines(S), 0, "nothing is said when it runs out")
  assertTrue(ns.GetSkillLine() ~= nil, "a maxed character's line still stays for the session")
  assertEq(lureTag(ns), nil, "with no tag on it")
  breakFor(S, 6)
  cast(S)
  breakFor(S, 31)
  cast(S)
  assertEq(reminders(S), 0, "and nobody is reminded")
  assertEq(#S.lureNotes, 0)
  assertEq(_G.FishTipsDB.chars[key].usedLure, true, "the habit is still kept, for when reminders are turned on")
  slash(S, "lure auto")
  assertEq(lureTag(ns), "No lure", "which takes effect at once")
end)

test("the_lure_settings_are_sanitized", function()
  local function stored(lureReminders, lureSound)
    local ns = loadAddon({ db = { settings = { lureReminders = lureReminders, lureSound = lureSound } } })
    return ns.GetSettings().lureReminders, ns.GetSettings().lureSound
  end
  for _, bad in ipairs({ "x", 5, true }) do
    assertEq(stored(bad, true), "auto", "lure reminders stored as " .. tostring(bad))
  end
  for _, bad in ipairs({ "x", 5 }) do
    assertEq(select(2, stored("auto", bad)), true, "a lure sound stored as " .. tostring(bad))
  end
  for _, good in ipairs({ "auto", "always", "off" }) do
    assertEq(stored(good, false), good)
  end
  assertEq(select(2, stored("auto", false)), false, "a sound turned off stays off")
end)

test("a_lure_notice_asks_for_the_lure_sound_unless_it_is_turned_off", function()
  local ns, S = loadRod()
  local got = {}
  ns.RegisterCatchAlert(function(items) got[#got + 1] = deepCopy(items) end)
  S.setLure(ROD_SLOT, 60)
  cast(S)
  S.advance(61)
  skillChanged(S)
  breakFor(S, 6)
  cast(S)
  assertSame(got, {
    { sound = "lure", { line = "your lure ran out." } },
    { sound = "lure", { line = "you're fishing without a lure." } },
  }, "the two notices, each with one finished line and the lure's own sound")
  slash(S, "alerts lure off")
  breakFor(S, 6)
  cast(S)
  assertSame(got[3], { sound = "lure", silent = true, { line = "you're fishing without a lure." } },
    "with the sound off the line still comes, marked silent")
end)

test("the_lure_slash_commands_take_effect_at_once", function()
  local ns, S = loadRod()
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  assertEq(lureTag(ns), nil)
  slash(S, "lure always")
  assertEq(ns.GetSettings().lureReminders, "always")
  assertEq(repaints, 1, "the window is repainted: the tag may have come or gone")
  assertEq(lureTag(ns), "No lure")
  slash(S, "lure off")
  assertEq(lureTag(ns), nil)
  slash(S, "alerts lure off")
  assertEq(ns.GetSettings().lureSound, false)
end)

test("with_the_skill_line_disabled_no_lure_setting_brings_anything_back", function()
  local _, S = loadRod(285, { db = { settings = { fishingSkill = "off", lureReminders = "always" } } })
  cast(S)
  breakFor(S, 6)
  cast(S)
  assertEq(#S.lureNotes, 0, "nothing is said")
  assertEq(#S.enchantRequests, 0, "and the pole isn't looked at")
end)

test("the_dev_alert_test_previews_the_lure_notice_too", function()
  local ns = loadAddon({})
  local got = {}
  ns.RegisterCatchAlert(function(items) got[#got + 1] = deepCopy(items) end)
  _G.SlashCmdList["FISHTIPS"]("alerttest")
  assertEq(#got, 2, "the catch alert, then the lure notice")
  assertSame(got[2], { sound = "lure", { line = "your lure ran out." } })
end)

-- ---- what a cast tells Core's callers, and what a session leaves behind

test("a_cast_says_whether_it_starts_or_resumes_a_session", function()
  local function watch(ns)
    local seen, real = {}, ns.NoteLureCast
    ns.NoteLureCast = function(isNew, resumed)
      seen[#seen + 1] = (isNew and "new" or "") .. (resumed and "resumed" or "")
      return real(isNew, resumed)
    end
    return seen
  end
  local ns, S = loadAddon({})
  local seen = watch(ns)
  cast(S)            -- the first cast ever
  S.advance(20)
  cast(S)            -- the next one
  S.advance(299)
  cast(S)            -- just inside the pause grace
  S.advance(300)
  cast(S)            -- the grace has passed: fishing resumes
  S.advance(31 * 60)
  cast(S)            -- the idle rule: a new session, which resumes nothing
  ns.ResetSession()
  cast(S)            -- after the New session button
  assertEq(table.concat(seen, ","), "new,,,resumed,new,new")
  -- After a /reload the gap is measured on the wall clock.
  local saved, epoch = deepCopy(_G.FishTipsDB), S.epoch
  local ns2, S2 = loadAddon({ db = saved, setup = function(st) st.epoch = epoch + 400 end })
  local seen2 = watch(ns2)
  cast(S2)
  assertEq(seen2[1], "resumed")
  assertSame({ ns2.RecordCast() }, { false, false }, "the seam itself returns the two facts")
end)

test("a_session_that_ends_leaves_only_whether_it_had_a_lure", function()
  -- Ended by the New session button.
  local ns, S = loadRod()
  local key = ns.CharKey()
  S.setLure(ROD_SLOT, 600)
  cast(S)
  ns.ResetSession()
  assertEq(ns.LastSessionHadLure(), true, "the button")
  local c = _G.FishTipsDB.chars[key]
  assertSame(c, { lifetime = c.lifetime, usedLure = true }, "the one field a session leaves on the character")
  -- Ended at login, by a saved session that outlived its break.
  local _, S1 = loadRod()
  S1.setLure(ROD_SLOT, 600)
  cast(S1)
  local saved, epoch = deepCopy(_G.FishTipsDB), S1.epoch
  local ns2, S2 = loadRod(285, { db = saved, setup = function(st) st.epoch = epoch + 7200 end })
  assertEq(_G.FishTipsDB.chars[key].session, nil, "the saved session was dropped")
  assertEq(ns2.LastSessionHadLure(), true, "a snapshot dropped at login")
  assertEq(lureTag(ns2), "No lure", "so the tag is there before the first cast")
  cast(S2)
  assertEq(reminders(S2), 1, "and the first cast reminds")
  -- A stored flag that isn't `true` reads as none.
  local ns3 = loadAddon({ db = { version = 1, chars = { ["Tester-TestRealm"] = { usedLure = "yes" } } } })
  assertEq(ns3.LastSessionHadLure(), false)
end)

-- ---- the same in WoW: Forever, where the pole is a weapon in the main hand

test("forever_lure_reminders_follow_the_same_rules", function()
  -- The default: the habit of the last session, kept under the character's full name.
  local ns, S = loadPole()
  S.setLure(MAIN_HAND, 60, 263)
  castForever(S)
  S.advance(61)
  skillChanged(S)
  assertEq(lureLines(S), 1)
  stopChannel(S)
  S.advance(31 * 60)
  castForever(S)
  assertEq(_G.FishTipsDB.chars[FOREVER_OWN].usedLure, true)
  assertEq(reminders(S), 1, "the new session is told it has no lure")
  assertEq(lureTag(ns), "No lure")
  -- Always: whenever a pole is in hand, and never for another weapon.
  local ns2, S2 = loadPole(7, 75, { db = { settings = { lureReminders = "always" } } })
  assertEq(lureTag(ns2), "No lure")
  castForever(S2)
  assertEq(reminders(S2), 1)
  S2.inventory[MAIN_HAND] = STAFF
  stopChannel(S2)
  S2.advance(6 * 60)
  castForever(S2)
  assertEq(reminders(S2), 1, "a staff in hand is no pole without a lure")
  assertEq(lureTag(ns2), nil)
  -- Disabled: the countdown only.
  local ns3, S3 = loadPole(7, 75, { db = { settings = { lureReminders = "off" } } })
  S3.setLure(MAIN_HAND, 60, 263)
  castForever(S3)
  assertEq(lureTag(ns3), "Lure 1m")
  S3.advance(61)
  skillChanged(S3)
  assertEq(lureTag(ns3), nil)
  assertEq(#S3.lureNotes, 0)
end)

test("forever_the_lure_is_read_from_a_pole_in_the_main_hand", function()
  local ns, S = loadPole()
  S.setLure(ROD_SLOT, 500)  -- Retail's slot, which this game never asks about
  assertEq(lureTag(ns), nil)
  S.setLure(MAIN_HAND, 500, 263)
  assertEq(lureTag(ns), "Lure 8m")
  assertSame(S.enchantRequests, { MAIN_HAND, MAIN_HAND }, "only the main hand")
end)

test("forever_another_weapons_enchant_is_not_a_lure", function()
  local ns, S = loadPole()
  S.inventory[MAIN_HAND] = STAFF
  S.setLure(MAIN_HAND, 1700, 40)  -- a weapon's own temporary enchant
  castForever(S)
  skillChanged(S)
  assertEq(lureTag(ns), nil, "a staff's enchant is not a lure")
  assertEq(#S.enchantRequests, 0, "a weapon that isn't a pole isn't even asked")
  S.inventory[MAIN_HAND] = 99999  -- an item the client can't classify
  assertEq(lureTag(ns), nil)
  assertEq(#S.enchantRequests, 0)
  assertEq(_G.FishTipsDB.chars[FOREVER_OWN].session.lureEnd, nil, "and nothing was remembered")
end)

test("forever_a_lure_running_out_while_fishing_says_so_once", function()
  local ns, S = loadPole()
  S.setLure(MAIN_HAND, 60, 263)
  castForever(S)
  assertEq(_G.FishTipsDB.chars[FOREVER_OWN].session.lureEnd, S.epoch + 60)
  S.advance(61)
  skillChanged(S)
  skillChanged(S)  -- that game says it twice
  assertEq(lureLines(S), 1)
  assertEq(lureTag(ns), "No lure")
end)

test("forever_a_pole_put_away_claims_nothing_and_its_lure_comes_back_with_it", function()
  local ns, S = loadPole()
  S.setLure(MAIN_HAND, 500, 263)
  castForever(S)
  S.advance(60)
  S.inventory[MAIN_HAND] = STAFF  -- swapped for a weapon: the lure stays on the pole, in the bags
  skillChanged(S)
  assertEq(lureLines(S), 0, "a lure out of sight has not run out")
  assertEq(lureTag(ns), nil, "and with no pole in hand there is nothing to say")
  S.advance(60)
  S.inventory[MAIN_HAND] = POLE
  skillChanged(S)
  assertEq(lureTag(ns), "Lure 6m", "back with the pole, two minutes shorter")
  -- One that runs out in the bags is noticed when the pole is back in hand.
  S.inventory[MAIN_HAND] = STAFF
  S.advance(400)
  skillChanged(S)
  assertEq(lureLines(S), 0)
  S.inventory[MAIN_HAND] = POLE
  castForever(S)
  assertEq(lureLines(S), 1)
  assertEq(lureTag(ns), "No lure")
end)

test("forever_until_maxed_a_lure_brings_the_line_back_for_its_session", function()
  local ns, S = loadPole(300, 300)
  assertEq(ns.GetSkillLine(), nil, "at the end of the range, no lure: no line")
  S.setLure(MAIN_HAND, 500, 263)
  castForever(S)
  assertEq(lureTag(ns), "Lure 8m")
  S.advance(501)
  skillChanged(S)
  assertEq(lureTag(ns), "No lure", "the session keeps the line")
end)

test("forever_looking_at_the_pole_files_nothing_under_a_guess", function()
  -- No surname yet: reads answer under a first-name guess, which nothing is filed under.
  local ns, S = loadPole(7, 75, { setup = function(st) st.surname = nil end })
  S.setLure(MAIN_HAND, 500, 263)
  assertEq(lureTag(ns), "Lure 8m")
  skillChanged(S)
  assertEq(next(_G.FishTipsDB.chars), nil, "looking at the pole writes nothing")
  assertEq(ns.GetLure(), nil, "and nothing is remembered without a session")
end)

-- ---------------------------------------------------------------------------
-- Casting (Casting.lua): what the cast triggers ask the game to bind, and when. The
-- binding calls are recording stubs, so these prove the timing and the guards, never
-- that the game casts.
-- ---------------------------------------------------------------------------

-- A world with the cast mode chosen, the way the options dropdown applies it.
local function loadCasting(mode, opts)
  local ns, S = loadAddon(opts)
  ns.GetSettings().castMode = mode
  ns.Casting.ApplyMode()
  return ns, S
end

-- The player's key for Cast Fishing, for loadAddon's setup hook.
local function boundToF(st) st.bindingKeys.FISHTIPSCAST = { "F" } end

-- A mouse button goes down, as the client announces it: on the world unless a UI
-- `region` is given (the event carries the region under the pointer, and none for the
-- world).
local function press(S, button, region) S.fire("GLOBAL_REGION_MOUSE_DOWN", region, button) end
local function rightPress(S, region) press(S, "RightButton", region) end

-- A UI frame as that event hands it over. Reading anything from it fails the test: the
-- region may be a frame an addon must not touch.
local function uiRegion()
  return setmetatable({}, {
    __index = function() error("the region was indexed") end,
    __newindex = function() error("the region was written to") end,
    __call = function() error("the region was called") end,
  })
end

-- The frame Casting.lua listens on: the last it creates, after its two binding owners.
local function castingFrame(S) return S.frames[6] end

-- Two right presses `gap` seconds apart (a comfortable double-click by default).
local function rightPair(S, gap)
  rightPress(S)
  S.advance(gap or 0.2)
  rightPress(S)
end

test("double_click_arms_on_the_second_quick_right_press", function()
  local _, S = loadCasting("doubleclick")
  rightPress(S)
  assertEq(S.boundSpell("BUTTON2"), nil, "one press arms nothing")
  S.advance(0.2)
  rightPress(S)
  assertEq(S.boundSpell("BUTTON2"), "Fishing", "the second binds the right button to the cast")
end)

test("a_press_on_a_ui_frame_never_arms", function()
  local _, S = loadCasting("doubleclick")
  local bag = uiRegion()
  rightPress(S, bag)
  S.advance(0.2)
  rightPress(S, bag)
  assertEq(S.boundSpell("BUTTON2"), nil, "a double right-click on a bag is not a cast")
  S.advance(1)
  rightPress(S)
  S.advance(0.2)
  rightPress(S, bag)
  assertEq(S.boundSpell("BUTTON2"), nil, "nor is one that ends on the bag")
  S.advance(1)
  rightPress(S, bag)
  S.advance(0.2)
  rightPress(S)
  assertEq(S.boundSpell("BUTTON2"), nil, "nor one that starts there")
end)

test("a_ui_press_is_not_half_of_a_pair", function()
  local _, S = loadCasting("doubleclick")
  rightPress(S)
  S.advance(0.1)
  rightPress(S, uiRegion())  -- ignored whole: it neither completes the pair nor restarts it
  S.advance(0.1)
  rightPress(S)
  assertEq(S.boundSpell("BUTTON2"), "Fishing", "the two presses on the water are the pair")
end)

test("a_region_the_client_wont_hand_out_counts_as_a_ui_frame", function()
  local SECRET = {}
  local _, S = loadCasting("doubleclick")
  _G.issecretvalue = function(v) return v == SECRET end
  rightPress(S, SECRET)
  S.advance(0.2)
  rightPress(S, SECRET)
  local bound = S.boundSpell("BUTTON2")
  _G.issecretvalue = nil
  assertEq(bound, nil)
end)

test("casting_listens_to_exactly_these_events", function()
  local _, S = loadCasting("doubleclick")
  assertSame(castingFrame(S).events, {
    PLAYER_LOGIN = true, PLAYER_REGEN_DISABLED = true, PLAYER_REGEN_ENABLED = true,
    GLOBAL_REGION_MOUSE_DOWN = true,
  }, "Casting's frame")
  S.fire("GLOBAL_MOUSE_DOWN", "RightButton")
  S.advance(0.2)
  S.fire("GLOBAL_MOUSE_DOWN", "RightButton")
  assertEq(S.boundSpell("BUTTON2"), nil, "the event that carries no region is not listened to")
end)

test("a_pair_too_slow_or_too_fast_does_not_arm", function()
  local _, S = loadCasting("doubleclick")
  rightPair(S, 0.31)
  assertEq(S.boundSpell("BUTTON2"), nil, "slower than the double-click window")
  S.advance(0.2)
  rightPress(S)
  assertEq(S.boundSpell("BUTTON2"), "Fishing", "but the late press opened a new pair")
  local _, S2 = loadCasting("doubleclick")
  rightPair(S2, 0.03)
  assertEq(S2.boundSpell("BUTTON2"), nil, "closer together than two real clicks")
end)

test("the_double_click_window_follows_the_setting", function()
  local ns, S = loadCasting("doubleclick")
  ns.GetSettings().castDelay = 0.6
  rightPair(S, 0.5)
  assertEq(S.boundSpell("BUTTON2"), "Fishing")
end)

test("the_double_click_arms_only_in_its_cast_modes", function()
  for mode, want in pairs({ off = false, key = false, doubleclick = true, both = true }) do
    local _, S = loadCasting(mode)
    rightPair(S)
    assertEq(S.boundSpell("BUTTON2") ~= nil, want, "cast mode " .. mode)
  end
end)

test("the_double_click_does_not_arm_where_a_cast_is_not_meant", function()
  local function armed(setup, button)
    local _, S = loadCasting("doubleclick")
    if setup then setup(S) end
    press(S, button or "RightButton")
    S.advance(0.2)
    press(S, button or "RightButton")
    return S.boundSpell("BUTTON2") ~= nil
  end
  assertEq(armed(), true, "a plain pair of right presses")
  assertEq(armed(function(S) S.inCombat = true end), false, "in combat")
  assertEq(armed(function(S) S.mouseDown.LeftButton = true end), false, "with the left button held, which is steering")
  assertEq(armed(function(S) S.setLoot({ { itemID = 111 } }) end), false, "over an open loot window")
  assertEq(armed(nil, "LeftButton"), false, "a pair of left presses")
  assertEq(armed(nil, nil), true, "and nothing above broke the plain pair")
end)

test("a_cast_just_made_is_not_armed_again_for_half_a_second", function()
  local _, S = loadCasting("doubleclick")
  rightPair(S)
  cast(S)  -- the cast went out, which released the binding
  assertEq(S.boundSpell("BUTTON2"), nil)
  S.advance(0.1)
  rightPair(S)
  assertEq(S.boundSpell("BUTTON2"), nil, "presses in the same burst arm nothing")
  S.advance(0.3)
  rightPair(S)
  assertEq(S.boundSpell("BUTTON2"), "Fishing", "a new double-click half a second on recasts")
end)

test("the_one_shot_binding_is_released_the_moment_the_cast_goes_out", function()
  local _, S = loadCasting("doubleclick")
  rightPair(S)
  S.fire("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 12345)  -- some other channel
  assertEq(S.boundSpell("BUTTON2"), "Fishing", "another spell's channel leaves it armed")
  cast(S)
  assertEq(S.boundSpell("BUTTON2"), nil, "the fishing channel releases it")
end)

test("the_one_shot_binding_is_released_by_its_timer_when_no_cast_follows", function()
  local _, S = loadCasting("doubleclick")
  rightPair(S)
  S.advance(0.5)
  assertEq(S.boundSpell("BUTTON2"), "Fishing", "still armed for the window plus a quarter second")
  S.advance(0.1)
  assertEq(S.boundSpell("BUTTON2"), nil, "then released: the cast never started a channel")
end)

test("releasing_the_one_shot_binding_leaves_the_keybind", function()
  local _, S = loadCasting("both", { setup = boundToF })
  rightPair(S)
  cast(S)
  assertEq(S.boundSpell("BUTTON2"), nil)
  assertEq(S.boundSpell("F"), "Fishing")
end)

test("combat_starting_releases_the_one_shot_binding", function()
  local _, S = loadCasting("both", { setup = boundToF })
  local before = #S.printed
  S.fire("PLAYER_REGEN_DISABLED")
  assertEq(#S.printed, before, "with nothing armed, nothing happens")
  rightPair(S)
  S.fire("PLAYER_REGEN_DISABLED")
  assertEq(S.boundSpell("BUTTON2"), nil, "the right button is free for the fight")
  assertEq(S.boundSpell("F"), "Fishing", "the player's own key is left alone")
  assertEq(#S.printed, before, "and nothing is said")
end)

test("a_release_that_combat_blocked_says_so_and_lands_after_the_fight", function()
  local _, S = loadCasting("doubleclick")
  rightPair(S)
  S.inCombat = true  -- the lockdown was already in effect when the event arrived
  S.fire("PLAYER_REGEN_DISABLED")
  assertEq(S.boundSpell("BUTTON2"), "Fishing", "the binding could not be cleared")
  assertEq(S.printed[#S.printed], PREFIX .. "combat started mid-cast -- the right mouse button stays bound "
    .. "to Cast Fishing until the fight ends (the game blocks binding changes in combat). "
    .. "This shouldn't happen -- please report it so we can look into it.")
  S.inCombat = false
  S.fire("PLAYER_REGEN_ENABLED")
  assertEq(S.boundSpell("BUTTON2"), nil, "released when the fight ends")
end)

test("the_keybind_follows_the_cast_mode", function()
  local ns, S = loadCasting("key", { setup = function(st) st.bindingKeys.FISHTIPSCAST = { "F", "CTRL-F" } end })
  assertEq(S.boundSpell("F"), "Fishing", "the first key bound to Cast Fishing casts")
  assertEq(S.boundSpell("CTRL-F"), "Fishing", "and so does the second")
  for _, mode in ipairs({ "off", "doubleclick" }) do
    ns.GetSettings().castMode = mode
    ns.Casting.ApplyMode()
    assertEq(S.boundSpell("F"), nil, "cast mode " .. mode .. " releases the key")
    assertEq(S.boundSpell("CTRL-F"), nil)
  end
  ns.GetSettings().castMode = "both"
  ns.Casting.ApplyMode()
  assertEq(S.boundSpell("F"), "Fishing", "and both binds it again")
end)

test("the_keybind_is_applied_at_login_and_after_combat_never_during", function()
  local ns, S = loadAddon({ setup = boundToF, db = { settings = { castMode = "key" } } })
  assertEq(S.boundSpell("F"), "Fishing", "a saved cast mode is applied at login")
  S.inCombat = true
  ns.GetSettings().castMode = "off"
  ns.Casting.ApplyMode()
  assertEq(S.boundSpell("F"), "Fishing", "nothing is changed in combat")
  S.inCombat = false
  S.fire("PLAYER_REGEN_ENABLED")
  assertEq(S.boundSpell("F"), nil, "the change lands when the fight ends")
end)

test("the_cast_is_bound_by_the_games_own_name_for_fishing", function()
  local _, S = loadCasting("both", { setup = function(st)
    boundToF(st)
    st.spellNames = { [7620] = "Angeln", [131474] = "Angeln", [131476] = "Angeln" }
  end })
  assertEq(S.boundSpell("F"), "Angeln")
  rightPair(S)
  assertEq(S.boundSpell("BUTTON2"), "Angeln")
end)

test("the_key_bindings_entry_is_named_and_reapplies_the_keybind", function()
  local _, S = loadCasting("key", { setup = boundToF })
  assertEq(_G.BINDING_NAME_FISHTIPSCAST, "Cast Fishing", "the label in the game's Key Bindings list")
  S.overrides = {}  -- something cleared every override
  _G.FishTips_RunKeybind()
  assertEq(S.boundSpell("F"), "Fishing", "pressing the key puts its override back")
end)

test("the_slash_command_applies_the_cast_mode", function()
  local _, S = loadAddon({ setup = boundToF })
  slash(S, "cast both")
  assertEq(S.boundSpell("F"), "Fishing")
  rightPair(S)
  assertEq(S.boundSpell("BUTTON2"), "Fishing")
end)

test("forever_the_double_click_and_the_keybind_bind_the_cast_the_same_way", function()
  local ns, S = loadForever({ setup = boundToF })
  ns.GetSettings().castMode = "both"
  ns.Casting.ApplyMode()
  assertEq(S.boundSpell("F"), "Fishing")
  rightPress(S, uiRegion())
  S.advance(0.2)
  rightPress(S, uiRegion())
  assertEq(S.boundSpell("BUTTON2"), nil, "a double right-click on a UI frame is not a cast there either")
  S.advance(1)
  rightPair(S)
  assertEq(S.boundSpell("BUTTON2"), "Fishing")
  castForever(S)
  assertEq(S.boundSpell("BUTTON2"), nil, "that game's own fishing channel releases the one-shot")
  assertEq(S.boundSpell("F"), "Fishing")
end)

-- ---------------------------------------------------------------------------
-- Sort by value: the Session list ordered by what each stack is worth
-- ---------------------------------------------------------------------------

-- A session of four catches, the last a gray. By count: 901 (6), 902 (3), 903 (1), then
-- the gray 904 (9), which sorts last. With GOLD_PRICES the stacks are worth 60g, 120g
-- and 100g, and the gray has no price.
local GOLD_PRICES = { [901] = 100000, [902] = 400000, [903] = 1000000 }

local function valueSortWorld(load, fish, prices)
  local ns, S = load({})
  fish(S)
  catchFish(S, 901, 6, 1)
  catchFish(S, 902, 3, 1)
  catchFish(S, 903, 1, 2)
  catchFish(S, 904, 9, 0)
  if prices ~= false then S.setPrices(prices or GOLD_PRICES) end
  return ns, S
end

local function sessionOrder(ns)
  local ids = {}
  for i, it in ipairs(ns.GetSessionItems(ns.CharKey())) do ids[i] = it.itemID end
  return ids
end

local function sessionListSortsByValue(load, fish, prices)
  local ns = valueSortWorld(load, fish, prices)
  assertSame(sessionOrder(ns), { 901, 902, 903, 904 }, "by count until it is asked for")
  ns.GetSettings().sortByValue = true
  assertSame(sessionOrder(ns), { 902, 903, 901, 904 }, "by the stack's value, the gray still last")
  -- The Lifetime list shows no prices and is never ordered by them.
  local loc = ns.GetCurrentLocation()
  local ids = {}
  for i, it in ipairs(ns.GetLocationItems(ns.CharKey(), "lifetime", loc.zone, loc.subZone)) do
    ids[i] = it.itemID
  end
  assertSame(ids, { 901, 902, 903, 904 }, "the Lifetime list stays by count")
  ns.GetSettings().sortByValue = false
  assertSame(sessionOrder(ns), { 901, 902, 903, 904 }, "and off restores the order by count")
end

test("session_list_sorts_by_value", function()
  sessionListSortsByValue(loadAddon, cast)
end)

test("forever_session_list_sorts_by_value", function()
  -- Prices there are in silver and copper: stacks worth 9s, 12s 60c and 11s.
  sessionListSortsByValue(loadForever, castForever, { [901] = 150, [902] = 420, [903] = 1100 })
end)

test("value_sort_puts_unpriced_rows_after_priced_and_ties_go_by_count", function()
  local ns, S = valueSortWorld(loadAddon, cast, { [903] = 1000000 })
  ns.GetSettings().sortByValue = true
  assertSame(sessionOrder(ns), { 903, 901, 902, 904 }, "the priced row, then the rest by count")
  S.setPrices({ [901] = 100000, [902] = 200000 })  -- both stacks worth 60g
  assertSame(sessionOrder(ns), { 901, 902, 903, 904 }, "equal value: the larger count first")
  S.setPrices({})  -- Auctionator knows none of them
  assertSame(sessionOrder(ns), { 901, 902, 903, 904 }, "no price at all is the order by count")
end)

test("value_sort_keeps_junk_last_while_that_is_on", function()
  -- A gray with a price, worth more than everything else.
  local prices = { [901] = 100000, [902] = 400000, [903] = 1000000, [904] = 5000000 }
  local ns = valueSortWorld(loadAddon, cast, prices)
  ns.GetSettings().sortByValue = true
  assertSame(sessionOrder(ns), { 902, 903, 901, 904 }, "junk-last groups first, value orders within")
  ns.GetSettings().sortJunkLast = false
  assertSame(sessionOrder(ns), { 904, 902, 903, 901 }, "without it the gray takes its place by value")
  ns.GetSettings().includeJunk = false
  assertSame(sessionOrder(ns), { 902, 903, 901 }, "and a hidden gray is not in the list at all")
end)

test("value_sort_follows_the_price_overlay", function()
  -- Ordered by a number that isn't on screen the list would look shuffled, so the sort
  -- applies only while the prices show.
  local ns = valueSortWorld(loadAddon, cast)
  ns.GetSettings().sortByValue = true
  ns.GetSettings().auctionatorPrices = false
  assertSame(sessionOrder(ns), { 901, 902, 903, 904 }, "prices hidden: by count")
  ns.GetSettings().auctionatorPrices = true
  assertSame(sessionOrder(ns), { 902, 903, 901, 904 })
  local ns2 = valueSortWorld(loadAddon, cast, false)  -- no Auctionator
  ns2.GetSettings().sortByValue = true
  assertSame(sessionOrder(ns2), { 901, 902, 903, 904 }, "no Auctionator: by count")
end)

test("value_sort_setting_sanitized_and_slash_toggle", function()
  local ns = loadAddon({ db = { version = 1, chars = {}, settings = { sortByValue = "garbage" } } })
  assertEq(ns.GetSettings().sortByValue, false, "type garbage falls back to the default")
  local ns2 = loadAddon({ db = { version = 1, chars = {}, settings = { sortByValue = true } } })
  assertEq(ns2.GetSettings().sortByValue, true, "a saved choice survives")
  local ns3 = valueSortWorld(loadAddon, cast)
  local refreshes = 0
  ns3.RegisterRefresh(function() refreshes = refreshes + 1 end)
  _G.SlashCmdList["FISHTIPS"]("valuesort on")
  assertEq(ns3.GetSettings().sortByValue, true, "slash on writes the setting")
  assertEq(refreshes, 1, "one refresh per toggle")
  assertEq(sessionOrder(ns3)[1], 902)
  _G.SlashCmdList["FISHTIPS"]("valuesort off")
  assertEq(ns3.GetSettings().sortByValue, false)
  assertEq(refreshes, 2)
  assertEq(sessionOrder(ns3)[1], 901)
end)

-- ---------------------------------------------------------------------------
-- The options panel in every world
-- ---------------------------------------------------------------------------

-- Whether the panel would draw a control as usable: every predicate it carries holds,
-- its own and the one it was nested with.
local function usable(S, key)
  local c = S.panel.byKey[key]
  for _, predicate in ipairs(c.predicates or {}) do
    if not predicate() then return false end
  end
  return not c.enabled or (c.enabled() and true or false)
end

local function auctionatorOptionsFollowAuctionator(load)
  local ns, S = load({})
  for _, key in ipairs({ "auctionatorPrices", "valueAlerts" }) do
    assertEq(S.panel.byKey[key].parent, nil, key .. " stays top-level")
    assertEq(usable(S, key), false, key .. " is grayed out without Auctionator")
  end
  ns.GetSettings().valueAlerts = true
  assertEq(usable(S, "alertValueGold"), false, "and so is the threshold, whatever its checkbox says")
  assertEq(ns.GetSettings().auctionatorPrices, true)
  assertEq(usable(S, "sortByValue"), false, "and the value sort, with the prices set to show")
  assertEq(usable(S, "autoLoot"), true, "a control that needs nothing is not")
  S.setPrices({})  -- Auctionator is there
  assertEq(usable(S, "auctionatorPrices"), true)
  assertEq(usable(S, "valueAlerts"), true)
  assertEq(usable(S, "alertValueGold"), true)
  assertEq(usable(S, "sortByValue"), true)
  ns.GetSettings().valueAlerts = false
  assertEq(usable(S, "alertValueGold"), false, "the threshold still follows its checkbox")
  ns.GetSettings().auctionatorPrices = false
  assertEq(usable(S, "sortByValue"), false, "and the sort follows the prices it sorts by")
  -- Changed in the panel, the sort repaints the window.
  local repaints = 0
  ns.RegisterRefresh(function() repaints = repaints + 1 end)
  S.panel.callbacks["FishTips_sortByValue"]()
  assertEq(repaints, 1)
end

test("options_that_need_auctionator_are_grayed_out_without_it", function()
  auctionatorOptionsFollowAuctionator(loadAddon)
end)

test("forever_options_that_need_auctionator_are_grayed_out_without_it", function()
  auctionatorOptionsFollowAuctionator(loadForever)
end)

test("the_lure_controls_follow_the_skill_line_and_each_other", function()
  local function check(load)
    local ns, S = load({})
    local p, s = S.panel.byKey, ns.GetSettings()
    assertEq(p.lureReminders.kind, "dropdown")
    assertEq(p.lureSound.kind, "checkbox")
    local choices = {}
    for _, o in ipairs(p.lureReminders.options()) do choices[#choices + 1] = o.value .. "=" .. o.label end
    assertEq(table.concat(choices, ", "), "auto=When I use lures, always=Always, off=Disabled")
    assertSame(p.lureSound.reevaluatedBy, { "FishTips_lureReminders" },
      "the sound is looked at again when the reminders change, which its parent doesn't cover")
    assertEq(usable(S, "lureReminders"), true)
    assertEq(usable(S, "lureSound"), true)
    s.lureReminders = "off"
    assertEq(usable(S, "lureReminders"), true)
    assertEq(usable(S, "lureSound"), false, "no reminders, no sound to choose")
    s.lureReminders = "always"
    s.fishingSkill = "off"
    assertEq(usable(S, "lureReminders"), false, "with the skill line disabled neither does anything")
    assertEq(usable(S, "lureSound"), false)
    local repaints = 0
    ns.RegisterRefresh(function() repaints = repaints + 1 end)
    S.panel.callbacks["FishTips_lureReminders"]()
    assertEq(repaints, 1, "changing the reminders in the panel repaints the window")
  end
  check(loadAddon)
  check(loadForever)
end)

-- The NEW label. The game's row asks a control whether to show it and, having shown it,
-- tells the control so. drawn() does the same, and says whether the label was shown.
local function isNew(S, key) return S.panel.byKey[key]:IsNewTagShown() end

local function drawn(S, key)
  local c = S.panel.byKey[key]
  if not c:IsNewTagShown() then return false end
  c:MarkSettingAsSeen()
  return true
end

-- Saved data from a version that had no lure options: settings, and nothing seen.
local function updatingDB() return { version = 1, chars = {}, settings = { autoLoot = true } } end

-- The next login or /reload on the same saved data.
local function nextSession(load, db)
  local _, S = load({ db = db })
  return S
end

test("new_options_carry_the_new_label_for_a_player_who_updates", function()
  local function check(load)
    local db = updatingDB()
    local ns, S = load({ db = db })
    assertEq(isNew(S, "lureReminders"), true, "an option this release adds")
    assertEq(isNew(S, "lureSound"), true)
    assertEq(isNew(S, "sortByValue"), true)
    for _, c in ipairs(S.panel.controls) do
      if c.key ~= "lureReminders" and c.key ~= "lureSound" and c.key ~= "sortByValue" then
        assertEq(c:IsNewTagShown(), false, c.key .. " is not new")
      end
    end
    assertSame(ns.GetSettings().seenOptions, {}, "nothing is seen until a row is drawn")
    assertEq(drawn(S, "lureReminders"), true)
    assertSame(db.settings.seenOptions, { lureReminders = true },
      "a drawn row is remembered in the saved settings, on its own")
    assertEq(isNew(S, "lureReminders"), true, "and keeps its label for the rest of the session")
    S = nextSession(load, db)
    assertEq(isNew(S, "lureReminders"), false, "its row was on screen last session")
    assertEq(isNew(S, "lureSound"), true, "this one's never was")
    assertEq(drawn(S, "lureSound"), true)
    S = nextSession(load, db)
    assertEq(isNew(S, "lureSound"), false)
    assertSame(db.settings.seenOptions, { lureReminders = true, lureSound = true })
  end
  check(loadAddon)
  check(loadForever)
end)

test("a_first_install_has_no_new_labels", function()
  local function check(load)
    local ns, S = load({})
    for _, c in ipairs(S.panel.controls) do
      assertEq(c:IsNewTagShown(), false, c.key .. ": every option is new to this player, so none is marked")
    end
    assertSame(ns.GetSettings().seenOptions, { lureReminders = true, lureSound = true, sortByValue = true },
      "recorded as seen, so the next login marks none either")
    S = nextSession(load, _G.FishTipsDB)
    assertEq(isNew(S, "lureReminders"), false)
    assertEq(isNew(S, "lureSound"), false)
    assertEq(isNew(S, "sortByValue"), false)
  end
  check(loadAddon)
  check(loadForever)
end)

test("the_seen_options_are_sanitized", function()
  local function check(load)
    local db = updatingDB()
    db.settings.seenOptions = "junk"
    local ns, S = load({ db = db })
    assertSame(ns.GetSettings().seenOptions, {}, "a malformed list is started over")
    assertEq(isNew(S, "lureSound"), true)
    db = updatingDB()
    db.settings.seenOptions = { lureSound = true, anEarlierOption = true }
    ns, S = load({ db = db })
    assertSame(ns.GetSettings().seenOptions, { lureSound = true },
      "a key no option is flagged with is dropped")
    assertEq(isNew(S, "lureSound"), false)
    assertEq(isNew(S, "lureReminders"), true)
  end
  check(loadAddon)
  check(loadForever)
end)

test("slash_config_opens_the_options_category", function()
  local _, S = loadAddon({})
  assertTrue(S.panel.registered, "the panel is registered in a plain world")
  _G.SlashCmdList["FISHTIPS"]("config")
  assertEq(S.panel.opened, 1, "the category the panel registered")
  S.panel.opened = nil
  _G.SlashCmdList["FISHTIPS"]("options")
  assertEq(S.panel.opened, 1, "the other word for it")
end)

-- ---------------------------------------------------------------------------
-- Runner
-- ---------------------------------------------------------------------------
local failed = 0
for _, t in ipairs(tests) do
  local ok, err = xpcall(t.fn, debug.traceback)
  if ok then
    realPrint("PASS  " .. t.name)
  else
    failed = failed + 1
    realPrint("FAIL  " .. t.name .. "\n" .. tostring(err))
  end
end
realPrint(("-- %d/%d passed"):format(#tests - failed, #tests))
if failed > 0 then os.exit(1) end
