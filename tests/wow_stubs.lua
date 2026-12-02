-- tests/wow_stubs.lua -- minimal WoW API stubs for the LuaJIT test harness.
-- Covers only what Core.lua + Settings.lua touch at load and during the tested flows;
-- UI.lua and Casting.lua are never loaded here (frame-heavy presentation and
-- secure-binding code are verifiable only in the game client -- see CONTRIBUTING.md).
--
-- Usage: local stubs = dofile("tests/wow_stubs.lua"); stubs.install(); ...
-- install() resets every knob, so each test starts from a clean world.

local M = {}

-- Mutable knobs. Reset by install().
local function resetState()
  M.now = 1000            -- GetTime clock (uptime; does NOT survive a simulated reload)
  M.epoch = 1720000000    -- time() clock (wall clock; carried across a reload via opts.setup)
  M.timers = {}           -- pending C_Timer.After callbacks { at=, fn=, done= }
  M.charName = "Tester"
  M.surname = nil         -- UnitName's second return; Retail has none for the player
  M.realm = "TestRealm"   -- nil or "" models a realm the client hasn't reported yet
  M.guid = "Player-1-0000AAAA"  -- UnitGUID("player"); nil models a client that withholds it
  M.zone = "Zone1"
  M.sub = "SubA"
  M.mapID = 1500
  M.isFishingLoot = false
  M.spellNames = { [7620] = "Fishing", [131474] = "Fishing", [131476] = "Fishing" }
  M.spellDescriptions = {} -- C_Spell.GetSpellDescription text by spell ID; absent reads as not loaded ("")
  M.spellRequests = {}     -- every spell ID passed to C_Spell.RequestLoadSpellData, in order
  M.skillLines = {}        -- C_SkillInfo answer by skill line ID: { name=, rank=, modifier=, maxRank= }; absent reads as nil
  M.skillRequests = {}     -- every skill line ID asked for, in order
  M.lootSlots = {}
  M.lootLinkToItem = {}
  M.lootSlotCalls = 0     -- number of LootSlot() calls since install/setLoot
  M.prices = nil          -- Auctionator price map { [itemID] = copper }; nil = not installed
  M.locale = "enUS"       -- GetLocale(): the client's language
  M.panel = nil           -- options-panel recording; nil until installSettingsPanel()
  M.printed = {}          -- everything the addon print()ed
  M.frames = {}           -- every mock frame CreateFrame returned
end

function M.setTime(t) M.now = t end

-- Advance both clocks, then run any C_Timer callbacks that came due (a callback may
-- schedule more, so loop until quiet) -- models the game's timer wheel.
function M.advance(dt)
  M.now = M.now + dt
  M.epoch = M.epoch + dt
  local ran = true
  while ran do
    ran = false
    for i = 1, #M.timers do
      local t = M.timers[i]
      if t and not t.done and t.at <= M.now then
        t.done = true
        ran = true
        t.fn()
      end
    end
  end
end

-- Loot-window model: slots = array of { itemID=, name=, quantity=, quality=, link= }.
-- link = false models a money slot (GetLootSlotLink returns nil for it).
function M.setLoot(slots)
  M.lootSlots = {}
  M.lootLinkToItem = {}
  M.lootSlotCalls = 0
  for i, s in ipairs(slots) do
    local slot = {
      link = (s.link == false) and nil or (s.link or ("item:" .. tostring(s.itemID))),
      name = s.name or ("Item" .. tostring(s.itemID)),
      quantity = s.quantity or 1,
      quality = s.quality or 1,
    }
    if slot.link and s.itemID then M.lootLinkToItem[slot.link] = s.itemID end
    M.lootSlots[i] = slot
  end
end

-- Auctionator price stub: map = { [itemID] = copper }. Installs the public API table
-- the pricing seams probe at CALL time (Core never captures the global at load, so a
-- test may call this before or after loadAddon). Absent by default -- install() clears
-- _G.Auctionator, otherwise one priced test would leak PricingActive() true into every
-- later test (auctionatorPrices defaults on).
function M.setPrices(map)
  M.prices = map or {}
  _G.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function(_, itemID)
      -- Mirror the real API's contract: error() on a non-number itemID -- pins Core's
      -- tonumber coercion + pcall guard.
      if type(itemID) ~= "number" then error("Auctionator API: itemID must be a number") end
      return M.prices[itemID]
    end,
  } } }
end

-- Options-panel stub (opt-in, like setPrices): a recording model of the modern Settings
-- API, covering exactly the calls Settings.lua's RegisterPanel makes. M.panel collects
-- the section headers, every control (kind, key, name, tooltip, varType, default, its
-- dropdown options / slider formatter, and its parent nesting) so tests can read the
-- panel's strings. Absent by default -- without the Settings global RegisterPanel
-- early-returns, which every other test relies on; install() clears the globals so one
-- panel test can't leak a registered panel into the next.
function M.installSettingsPanel()
  local panel = { headers = {}, controls = {}, byKey = {}, callbacks = {} }
  M.panel = panel
  local function control(kind, setting, tooltip)
    local c = {
      kind = kind, key = setting.key, name = setting.name, tooltip = tooltip,
      varType = setting.varType, default = setting.default, setting = setting,
    }
    function c:SetParentInitializer(parent, predicate)
      self.parent = parent
      self.enabled = predicate
    end
    panel.controls[#panel.controls + 1] = c
    panel.byKey[c.key] = c
    return c
  end
  _G.Settings = {
    RegisterVerticalLayoutCategory = function(name)
      panel.categoryName = name
      local category = { GetID = function() return 1 end }
      local layout = {
        AddInitializer = function(_, init) panel.headers[#panel.headers + 1] = init.text end,
      }
      return category, layout
    end,
    RegisterAddOnSetting = function(_, variable, key, tbl, varType, name, default)
      return { variable = variable, key = key, tbl = tbl, varType = varType, name = name, default = default }
    end,
    CreateControlTextContainer = function()
      local data = {}
      return {
        Add = function(_, value, label) data[#data + 1] = { value = value, label = label } end,
        GetData = function() return data end,
      }
    end,
    CreateSliderOptions = function(min, max, step)
      return {
        min = min, max = max, step = step,
        SetLabelFormatter = function(self, _, fn) self.formatter = fn end,
      }
    end,
    CreateDropdown = function(_, setting, optionsFn, tooltip)
      local c = control("dropdown", setting, tooltip)
      c.options = optionsFn
      return c
    end,
    CreateCheckbox = function(_, setting, tooltip) return control("checkbox", setting, tooltip) end,
    CreateSlider = function(_, setting, options, tooltip)
      local c = control("slider", setting, tooltip)
      c.sliderOptions = options
      return c
    end,
    SetOnValueChangedCallback = function(variable, fn) panel.callbacks[variable] = fn end,
    RegisterAddOnCategory = function() panel.registered = true end,
  }
  _G.CreateSettingsListSectionHeaderInitializer = function(text) return { text = text } end
  _G.MinimalSliderWithSteppersMixin = { Label = { Right = "right" } }
end

-- Turns the freshly installed world into WoW: Forever. Call it from loadAddon's setup
-- hook: the game is read once, when Core.lua loads. It mirrors what that client reports:
-- its project ID, a surname as UnitName's second return, an EMPTY-STRING realm (there are
-- no realms, and "" is truthy), and its own Fishing spells (the four classic ranks; the
-- two Retail IDs don't exist there). install() undoes all of it, so the next test starts
-- on Retail again.
function M.forever()
  _G.WOW_PROJECT_ID = 18
  _G.WOW_PROJECT_CAMELOT = 18
  M.surname = "Surname"
  M.realm = ""
  M.spellNames = { [7620] = "Fishing", [7731] = "Fishing", [7732] = "Fishing", [18248] = "Fishing" }
end

-- Fire an event into every mock frame registered for it (the harness's event bus).
function M.fire(event, ...)
  for _, f in ipairs(M.frames) do
    if f.events[event] and f.scripts.OnEvent then
      f.scripts.OnEvent(f, event, ...)
    end
  end
end

function M.install()
  resetState()

  _G.GetTime = function() return M.now end
  _G.time = function() return M.epoch end
  _G.C_Timer = {
    After = function(delay, fn)
      M.timers[#M.timers + 1] = { at = M.now + delay, fn = fn }
    end,
  }

  -- Mock frame: captures RegisterEvent + SetScript so M.fire can drive OnEvent.
  _G.CreateFrame = function()
    local f = { events = {}, scripts = {} }
    function f:RegisterEvent(e) self.events[e] = true end
    function f:UnregisterEvent(e) self.events[e] = nil end
    function f:SetScript(k, fn) self.scripts[k] = fn end
    M.frames[#M.frames + 1] = f
    return f
  end

  _G.UnitName = function() return M.charName, M.surname end
  _G.GetNormalizedRealmName = function() return M.realm end
  _G.UnitGUID = function() return M.guid end
  -- Which game this is. Cleared on every install so a Forever world (M.forever) can
  -- never leak into a later test: no project ID at all reads as Retail.
  _G.WOW_PROJECT_ID = nil
  _G.WOW_PROJECT_CAMELOT = nil
  _G.GetRealZoneText = function() return M.zone end
  _G.GetSubZoneText = function() return M.sub end
  _G.UNKNOWN = "Unknown"

  _G.C_Map = { GetBestMapForUnit = function() return M.mapID end }

  -- Models the 12.x client: the spell name comes from C_Spell alone. The legacy
  -- global GetSpellInfo went with the 11.x deprecation shims, so it is nil here exactly as
  -- in-game -- the suite must prove the resolver never falls back to it.
  -- A description the client hasn't loaded reads as "" (never nil for a real spell), and
  -- asking for a load is only recorded: a test changes M.spellDescriptions and fires
  -- SPELL_TEXT_UPDATE itself when it wants the text to arrive.
  _G.C_Spell = {
    GetSpellName = function(id) return M.spellNames[id] end,
    GetSpellDescription = function(id) return M.spellDescriptions[id] or "" end,
    RequestLoadSpellData = function(id) M.spellRequests[#M.spellRequests + 1] = id end,
  }
  _G.GetSpellInfo = nil
  _G.issecretvalue = nil  -- a test that models secret values installs its own and must not leak it

  -- The skill reader's one call. A line the character doesn't have, or that doesn't
  -- exist, answers nil (the default for every ID). The answer is a fresh table each
  -- time, as in the client, and every ID asked for is recorded.
  _G.C_SkillInfo = {
    GetSkillLineInfoByID = function(id)
      M.skillRequests[#M.skillRequests + 1] = id
      local line = M.skillLines[id]
      if not line then return nil end
      local out = {}
      for k, v in pairs(line) do out[k] = v end
      return out
    end,
  }

  _G.GetNumLootItems = function() return #M.lootSlots end
  _G.GetLootSlotLink = function(i)
    local s = M.lootSlots[i]
    return s and s.link or nil
  end
  _G.GetLootSlotInfo = function(i)
    local s = M.lootSlots[i]
    if not s then return nil end
    return "tex", s.name, s.quantity, nil, s.quality
  end
  -- Models the client since 12.1.5: the item deprecation shims are gone, so only the
  -- C_Item namespace resolves an item link -- the suite must prove Core never calls the
  -- legacy global GetItemInfoInstant (nil here, exactly as in-game).
  _G.C_Item = { GetItemInfoInstant = function(link) return M.lootLinkToItem[link] end }
  _G.GetItemInfoInstant = nil
  _G.LootSlot = function(i)
    M.lootSlotCalls = M.lootSlotCalls + 1
    table.remove(M.lootSlots, i)  -- models the client re-indexing the loot list
  end
  _G.IsFishingLoot = function() return M.isFishingLoot end

  _G.C_AddOns = { GetAddOnMetadata = function() return "test" end }
  _G.SlashCmdList = {}
  _G.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    M.printed[#M.printed + 1] = table.concat(parts, " ")
  end

  _G.GetLocale = function() return M.locale end

  _G.Auctionator = nil  -- pricing stub is opt-in per test via M.setPrices
  -- Options-panel stub is opt-in per test via M.installSettingsPanel
  _G.Settings = nil
  _G.CreateSettingsListSectionHeaderInitializer = nil
  _G.MinimalSliderWithSteppersMixin = nil
  _G.FishTipsDB = nil
end

return M
