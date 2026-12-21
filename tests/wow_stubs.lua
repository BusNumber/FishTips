-- tests/wow_stubs.lua -- minimal WoW API stubs for the LuaJIT test harness.
-- Covers only what the data-layer files, Settings.lua and Casting.lua touch at load and
-- during the tested flows. UI.lua is never loaded here (frame-heavy presentation is
-- verifiable only in the game client -- see CONTRIBUTING.md). Casting.lua is loaded
-- against recording binding stubs: they prove what it asks the game to bind and when,
-- never that the game casts or that the secure path is free of taint.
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
  M.spellTextLoaded = false -- Retail 12.2.0's way with spell text; see M.retail122
  M.skillLines = {}        -- C_SkillInfo answer by skill line ID: { name=, rank=, modifier=, maxRank= }; absent reads as nil
  M.skillRequests = {}     -- every skill line ID asked for, in order
  M.inventory = {}         -- GetInventoryItemID("player", slot): the item equipped in a slot; absent reads as empty
  M.itemClass = {}         -- an item's { classID, subclassID }, as C_Item.GetItemInfoInstant reports them
  M.lures = {}             -- the temporary enchant on a slot's item: { endsAt = <GetTime>, enchantID = }; see M.setLure
  M.enchantRequests = {}   -- every slot asked for its temporary enchant, in order
  M.lureLinger = 0         -- seconds the game takes to remove a lure whose time is up (2 to 3 in the clients); 0 removes it at once
  M.lureLingerTimed = true -- what it reports meanwhile: a running time, at zero (true), or an enchant with none (false)
  M.lootSlots = {}
  M.lootLinkToItem = {}
  M.lootSlotCalls = 0     -- number of LootSlot() calls since install/setLoot
  M.prices = nil          -- Auctionator price map { [itemID] = copper }; nil = not installed
  M.locale = "enUS"       -- GetLocale(): the client's language
  M.panel = nil           -- options-panel recording, filled by install()
  M.inCombat = false      -- InCombatLockdown()
  M.mouseDown = {}        -- IsMouseButtonDown(button): { LeftButton = true } models a held button
  M.bindingKeys = {}      -- GetBindingKey(command): { FISHTIPSCAST = { "F", "CTRL-F" } }
  M.overrides = {}        -- [owner frame] = { [key] = spell name }, set by SetOverrideBindingSpell
  M.criterion = { quantity = 507, required = 2500 }  -- GetAchievementCriteriaInfo; nil models a call that fails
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

-- A lure on the item in `slot`, with `seconds` left; nil seconds takes it off. Its time
-- runs with the stub clock. Once it is up the client goes on reporting the enchant for
-- M.lureLinger seconds, then reports none, as in the game. The event that says so is the
-- test's to fire.
function M.setLure(slot, seconds, enchantID)
  M.lures[slot] = seconds and { endsAt = M.now + seconds, enchantID = enchantID or 8675 } or nil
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

-- Options-panel stub: a recording model of the modern Settings API, covering exactly
-- the calls Settings.lua makes. M.panel collects the section headers, every control
-- (kind, key, name, tooltip, varType, default, its dropdown options / slider formatter,
-- its parent nesting, its gray-out predicates and its answers about the NEW label) so tests
-- can read the panel's strings, and the category a call asked to open. Part of every world, as in the game: install() builds a fresh
-- one, so one test's registered panel can't leak into the next.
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
    -- A predicate of the control's own: it grays the control out without nesting it.
    function c:AddModifyPredicate(predicate)
      self.predicates = self.predicates or {}
      self.predicates[#self.predicates + 1] = predicate
    end
    -- A setting (by its variable) whose change makes the panel look at this row again.
    function c:AddEvaluateStateCVar(variable)
      self.reevaluatedBy = self.reevaluatedBy or {}
      self.reevaluatedBy[#self.reevaluatedBy + 1] = variable
    end
    -- What the game's row asks of a control as it draws: whether to show the NEW label
    -- and, having shown it, that it was seen. The game's own answers: no, and nothing.
    c.IsNewTagShown = function() return false end
    c.MarkSettingAsSeen = function() end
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
    OpenToCategory = function(id) panel.opened = id end,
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

-- Turns the freshly installed world into Retail 12.2.0, where spell text is always
-- loaded. Asking for a load answers with SPELL_DATA_LOAD_RESULT before the call returns,
-- so a listener's handler runs inside its own request, and SPELL_TEXT_UPDATE is never
-- sent: a test in this world doesn't fire it. Call it from loadAddon's setup hook, like
-- M.forever. install() undoes it, so the next test is on 12.1.7's model again.
function M.retail122()
  M.spellTextLoaded = true
end

-- The spell some owner has override-bound to `key`, or nil: what a press of that key
-- would cast. Casting.lua keeps its two kinds of binding under separate owners, so a
-- test can also ask how many owners hold the key.
function M.boundSpell(key)
  local spell, owners = nil, 0
  for _, keys in pairs(M.overrides) do
    if keys[key] then spell = keys[key]; owners = owners + 1 end
  end
  return spell, owners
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
  -- SPELL_TEXT_UPDATE itself when it wants the text to arrive. That is 12.1.7. In a
  -- 12.2.0 world (M.retail122) the request is answered before it returns.
  _G.C_Spell = {
    GetSpellName = function(id) return M.spellNames[id] end,
    GetSpellDescription = function(id) return M.spellDescriptions[id] or "" end,
    RequestLoadSpellData = function(id)
      M.spellRequests[#M.spellRequests + 1] = id
      if M.spellTextLoaded then M.fire("SPELL_DATA_LOAD_RESULT", id, true) end
    end,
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

  -- The lure reader's two calls. A slot with no temporary enchant on its item answers
  -- nothing at all; the answer is a fresh table each time.
  _G.GetInventoryItemID = function(_, slot) return M.inventory[slot] end
  _G.C_PaperDollInfo = {
    GetTemporaryEnchantmentInfo = function(slot)
      M.enchantRequests[#M.enchantRequests + 1] = slot
      local lure = M.lures[slot]
      if not lure then return end
      local left = lure.endsAt - M.now
      if left <= -M.lureLinger then return end
      if left <= 0 and not M.lureLingerTimed then
        return { enchantID = lure.enchantID, remainingTimeMs = 0, chargesRemaining = 0, hasExpirationTime = false }
      end
      return {
        enchantID = lure.enchantID, remainingTimeMs = math.max(left, 0) * 1000,
        chargesRemaining = 0, hasExpirationTime = true,
      }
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
  -- Given an item ID instead of a link, the same call answers at once from the client's
  -- own data: the ID, four values the addon doesn't read, then the class and subclass.
  _G.C_Item = { GetItemInfoInstant = function(item)
    if type(item) ~= "number" then return M.lootLinkToItem[item] end
    local class = M.itemClass[item]
    return item, nil, nil, nil, nil, class and class[1], class and class[2]
  end }
  _G.GetItemInfoInstant = nil
  _G.LootSlot = function(i)
    M.lootSlotCalls = M.lootSlotCalls + 1
    table.remove(M.lootSlots, i)  -- models the client re-indexing the loot list
  end
  _G.IsFishingLoot = function() return M.isFishingLoot end

  -- An achievement criterion's progress: the fourth and fifth values, after its text,
  -- its type and whether it is done. The call raises an error for a criterion the client
  -- doesn't have.
  _G.GetAchievementCriteriaInfo = function()
    if not M.criterion then error("GetAchievementCriteriaInfo: no such criterion") end
    return "Anglin' Score", 0, false, M.criterion.quantity, M.criterion.required
  end

  _G.C_AddOns = { GetAddOnMetadata = function() return "test" end }
  _G.SlashCmdList = {}
  _G.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    M.printed[#M.printed + 1] = table.concat(parts, " ")
  end

  _G.GetLocale = function() return M.locale end

  -- What Casting.lua asks of the binding system. Only recorded: which spell an owner
  -- bound to which key, and that an owner's bindings were cleared. The game refuses
  -- both calls in combat; Casting.lua tests InCombatLockdown() itself before either.
  _G.InCombatLockdown = function() return M.inCombat end
  _G.IsMouseButtonDown = function(button) return M.mouseDown[button] == true end
  _G.GetBindingKey = function(command)
    local keys = M.bindingKeys[command]
    if not keys then return nil end
    return keys[1], keys[2]
  end
  _G.SetOverrideBindingSpell = function(owner, _, key, spell)
    M.overrides[owner] = M.overrides[owner] or {}
    M.overrides[owner][key] = spell
  end
  _G.ClearOverrideBindings = function(owner) M.overrides[owner] = nil end

  _G.Auctionator = nil  -- pricing stub is opt-in per test via M.setPrices
  M.installSettingsPanel()
  _G.FishTipsDB = nil
end

return M
