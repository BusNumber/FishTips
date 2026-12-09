local addonName, ns = ...

-- Settings.lua -- settings layer: defaults/sanitizing for db.settings (account-wide
-- display + behavior), the options panel, and the slash commands. Owns ns.InitSettings /
-- ns.GetSettings. The panel uses the modern Settings API (Settings.RegisterVerticalLayout-
-- Category + RegisterAddOnSetting), so the controls match current Blizzard options pages and
-- the native "Defaults" button resets every registered setting for free. Theme and compact
-- state are additive display settings, so they do NOT bump DB_VERSION; defaults are filled
-- with `== nil` checks so a persisted `false` survives.

local L = ns.L  -- user-facing strings go through the locale table (English keys)

local DEFAULTS = {
  theme = "blend",          -- locked to "blend"; engine kept for future custom themes
  statMode = "session",     -- "session" | "lifetime"
  scope = nil,              -- last selected scope key; nil => current character
  showMinimap = false,      -- opt-in; the Addon Compartment entry is the default access path
  minimapAngle = 200,       -- degrees around the ring
  castMode = "off",         -- cast trigger: "off" | "doubleclick" | "key" | "both"
  castDelay = 0.3,          -- double-click window (seconds)
  autoLoot = true,          -- auto-loot a fishing catch (read live by Core's loot handler)
  catchAlerts = true,       -- sound + chat line on an alert-worthy catch (read live by Core)
  alertQuality = "rare",    -- alert threshold: "rare" (quality >= 3) | "epic" (>= 4)
  valueAlerts = false,      -- also alert on unit price >= alertValueGold; opt-in (a low default in a gold farm would alert constantly), needs pricing active
  alertValueGold = 100,     -- value-alert threshold in whole gold (per fish, not per stack)
  anglinScore = true,       -- show catch ranks and Anglin' Scores (read live by Score.lua)
  rankSound = false,        -- also play the alert sound on a catch rank-up (its chat line prints regardless); needs anglinScore
  sessionEnd = "idle",      -- when a NEW session starts: "manual" | "idle" | "zone" | "zoneidle"
  sessionIdleMinutes = 30,  -- inactivity threshold (minutes since last cast) for idle/zoneidle
  sessionPause = true,      -- session clock counts inter-cast gaps only up to the grace below
  sessionGraceMinutes = 5,  -- per-gap cap on counted time; also the auto-hide delay
  autoHide = true,          -- hide an AUTO-OPENED surface when the session pauses
  includeJunk = true,       -- show gray (quality-0) catches in the stats window + totals
  sortJunkLast = true,      -- with junk shown, sort gray catches below every non-junk catch
  listIcons = true,         -- show item icons in the stats window catch list
  fishingSkill = "untilmaxed", -- the skill line in the window: "untilmaxed" | "always" | "off" (read live by Skill.lua)
  lureReminders = "auto",   -- who is told about a missing lure: "auto" (a player who uses lures) | "always" | "off" (read live by Skill.lua); needs fishingSkill
  lureSound = true,         -- play the lure sound with those reminders; needs lureReminders
  auctionatorPrices = true, -- show session gold values from Auctionator (only renders if it's installed)
  sortByValue = false,      -- order the Session list by each stack's value, not its count; needs auctionatorPrices
  priceDetail = "gold",     -- price precision: "gold" | "goldsilver" | "all" (picker deferred; pinned to gold)
  autoOpen = "full",        -- on fishing start, show: "off" | "full" (window) | "collapsed" (strip)
  demo = false,             -- dev: back the seams with the demo dataset
  locale = nil,             -- text language set explicitly (/ft locale); nil => the client's own
  uiShown = false,
  uiCollapsed = false,
  uiPos = nil,
  compactPos = nil,
}

local settings
local categoryID
local firstRun  -- nothing was saved before this load; set by ns.InitSettings
local RegisterPanel -- forward decl; defined below, called from ns.InitSettings

local function applyDefaults(s)
  -- Migrate the old boolean autoOpenOnFishing -> the autoOpen enum (before the default-fill,
  -- so a stored `false` maps to "off" rather than being lost). Additive -- no DB_VERSION bump.
  if s.autoOpen == nil and s.autoOpenOnFishing ~= nil then
    s.autoOpen = s.autoOpenOnFishing and "full" or "off"
  end
  s.autoOpenOnFishing = nil
  for k, v in pairs(DEFAULTS) do
    if s[k] == nil then s[k] = v end
  end
  if s.autoOpen ~= "off" and s.autoOpen ~= "full" and s.autoOpen ~= "collapsed" then
    s.autoOpen = "full"
  end
  if s.theme ~= "classic" and s.theme ~= "modern" and s.theme ~= "blend" then
    s.theme = "blend"
  end
  if s.statMode ~= "session" and s.statMode ~= "lifetime" then
    s.statMode = "session"
  end
  if s.castMode ~= "off" and s.castMode ~= "doubleclick"
     and s.castMode ~= "key" and s.castMode ~= "both" then
    s.castMode = "off"
  end
  if type(s.castDelay) ~= "number" or s.castDelay < 0.1 then s.castDelay = 0.1
  elseif s.castDelay > 1.0 then s.castDelay = 1.0 end
  if s.sessionEnd ~= "manual" and s.sessionEnd ~= "idle"
     and s.sessionEnd ~= "zone" and s.sessionEnd ~= "zoneidle" then
    s.sessionEnd = DEFAULTS.sessionEnd
  end
  if type(s.sessionIdleMinutes) ~= "number" then s.sessionIdleMinutes = DEFAULTS.sessionIdleMinutes end
  if s.sessionIdleMinutes < 5 then s.sessionIdleMinutes = 5
  elseif s.sessionIdleMinutes > 120 then s.sessionIdleMinutes = 120 end
  if type(s.sessionGraceMinutes) ~= "number" then s.sessionGraceMinutes = DEFAULTS.sessionGraceMinutes end
  if s.sessionGraceMinutes < 1 then s.sessionGraceMinutes = 1
  elseif s.sessionGraceMinutes > 15 then s.sessionGraceMinutes = 15 end
  if type(s.catchAlerts) ~= "boolean" then s.catchAlerts = DEFAULTS.catchAlerts end
  if s.alertQuality ~= "rare" and s.alertQuality ~= "epic" then
    s.alertQuality = DEFAULTS.alertQuality
  end
  if type(s.valueAlerts) ~= "boolean" then s.valueAlerts = DEFAULTS.valueAlerts end
  if type(s.alertValueGold) ~= "number" then s.alertValueGold = DEFAULTS.alertValueGold end
  if s.alertValueGold < 10 then s.alertValueGold = 10
  elseif s.alertValueGold > 1000 then s.alertValueGold = 1000 end
  if type(s.anglinScore) ~= "boolean" then s.anglinScore = DEFAULTS.anglinScore end
  if type(s.rankSound) ~= "boolean" then s.rankSound = DEFAULTS.rankSound end
  if type(s.sessionPause) ~= "boolean" then s.sessionPause = DEFAULTS.sessionPause end
  if type(s.autoHide) ~= "boolean" then s.autoHide = DEFAULTS.autoHide end
  if type(s.includeJunk) ~= "boolean" then s.includeJunk = DEFAULTS.includeJunk end
  if type(s.sortJunkLast) ~= "boolean" then s.sortJunkLast = DEFAULTS.sortJunkLast end
  if type(s.listIcons) ~= "boolean" then s.listIcons = DEFAULTS.listIcons end
  if s.fishingSkill ~= "untilmaxed" and s.fishingSkill ~= "always" and s.fishingSkill ~= "off" then
    s.fishingSkill = DEFAULTS.fishingSkill
  end
  if s.lureReminders ~= "auto" and s.lureReminders ~= "always" and s.lureReminders ~= "off" then
    s.lureReminders = DEFAULTS.lureReminders
  end
  if type(s.lureSound) ~= "boolean" then s.lureSound = DEFAULTS.lureSound end
  if type(s.auctionatorPrices) ~= "boolean" then s.auctionatorPrices = DEFAULTS.auctionatorPrices end
  if type(s.sortByValue) ~= "boolean" then s.sortByValue = DEFAULTS.sortByValue end
  -- The precision picker isn't shipped yet (its options control is hidden), so everyone is
  -- pinned to the game's own precision for now: whole gold, or down to the copper where
  -- a fish sells for silver. Restore the validation clamp below when the dropdown is
  -- re-enabled:
  --   if s.priceDetail ~= "gold" and ~= "goldsilver" and ~= "all" then s.priceDetail = "goldsilver" end
  s.priceDetail = ns.PRICE_DETAIL or "gold"
  if type(s.locale) ~= "string" or s.locale == "" then s.locale = nil end
  -- The new options whose NEW label this player has had on screen (see MarkNew below).
  -- State, like uiPos, and not in DEFAULTS: a table there would be shared by reference.
  if type(s.seenOptions) ~= "table" then s.seenOptions = {} end
  s.doubleClickCast = nil  -- obsolete: replaced by castMode
end

function ns.InitSettings(db)
  -- No saved settings: a first install, or the downgrade guard's throwaway store.
  firstRun = db.settings == nil
  db.settings = db.settings or {}
  settings = db.settings
  applyDefaults(settings)
  ns.settings = settings
  if ns.demoOn == nil then ns.demoOn = settings.demo and true or false end
  -- An explicitly set text language (/ft locale) outranks the client's own. Applied
  -- BEFORE the panel registers, so its labels -- and everything built later -- read
  -- the chosen language. A code that is no longer registered is dropped: the text
  -- falls back to the client's language, then English.
  if settings.locale and not ns.SetLocale(settings.locale) then
    settings.locale = nil
  end
  RegisterPanel()  -- bind the options panel to this (stable) settings table
end

function ns.GetSettings()
  return settings
end

function ns.SetSetting(key, value)
  if not settings then return end
  settings[key] = value
end

-- ---------------------------------------------------------------------------
-- Options panel (modern Settings API -- the canvas/custom-widget panel was replaced so
-- the controls match current Blizzard options pages and inherit the native "Defaults"
-- button, which resets every RegisterAddOnSetting below for free).
-- ---------------------------------------------------------------------------

-- Cast-mode dropdown options. Rebuilt each time the dropdown opens (the framework calls the
-- getter), so the wordings stay current.
local function CastModeOptions()
  local c = Settings.CreateControlTextContainer()
  c:Add("off",         L.CHOICE_CAST_OFF)
  c:Add("doubleclick", L.CHOICE_CAST_DOUBLECLICK)
  c:Add("key",         L.CHOICE_CAST_KEY)
  c:Add("both",        L.CHOICE_CAST_BOTH)
  return c:GetData()
end

local function AutoOpenOptions()
  local c = Settings.CreateControlTextContainer()
  c:Add("off",       L.CHOICE_OPEN_OFF)
  c:Add("full",      L.CHOICE_OPEN_FULL)
  c:Add("collapsed", L.CHOICE_OPEN_COMPACT)
  return c:GetData()
end

local function AlertQualityOptions()
  local c = Settings.CreateControlTextContainer()
  c:Add("rare", L.CHOICE_ALERT_RARE)
  c:Add("epic", L.CHOICE_ALERT_EPIC)
  return c:GetData()
end

local function SessionEndOptions()
  local c = Settings.CreateControlTextContainer()
  c:Add("idle",     L.CHOICE_SESSION_IDLE)
  c:Add("zone",     L.CHOICE_SESSION_ZONE)
  c:Add("zoneidle", L.CHOICE_SESSION_ZONEIDLE)
  c:Add("manual",   L.CHOICE_SESSION_MANUAL)
  return c:GetData()
end

local function SkillOptions()
  local c = Settings.CreateControlTextContainer()
  c:Add("untilmaxed", L.CHOICE_SKILL_UNMAXED)
  c:Add("always",     L.CHOICE_SKILL_ALWAYS)
  c:Add("off",        L.CHOICE_SKILL_OFF)
  return c:GetData()
end

local function LureOptions()
  local c = Settings.CreateControlTextContainer()
  c:Add("auto",   L.CHOICE_LURE_AUTO)
  c:Add("always", L.CHOICE_LURE_ALWAYS)
  c:Add("off",    L.CHOICE_LURE_OFF)
  return c:GetData()
end

-- defined via the forward-declared local so ns.InitSettings (above) can call it.
function RegisterPanel()
  if categoryID then return end  -- registered once
  local category, layout = Settings.RegisterVerticalLayoutCategory("Fish & Tips")
  categoryID = category:GetID()

  -- Binds settings[key] to a control. RegisterAddOnSetting reads/writes that exact table, so
  -- `settings` (== db.settings) must never be replaced after InitSettings. The default and the
  -- Lua type() of the default drive the native Defaults button and the VarType.
  local function Register(key, name)
    return Settings.RegisterAddOnSetting(category, addonName .. "_" .. key, key,
      settings, type(DEFAULTS[key]), name, DEFAULTS[key])
  end

  -- Puts the game's own NEW label on an option a release adds, and with it on the
  -- Fish & Tips entry in the list of addons. Nothing is called for that: a row asks its
  -- option's object whether it is new and tells it once it was drawn that way, and the
  -- list asks every option of the page the first question. So the two answers are given
  -- here, on our own objects. They are given once, as the panel is built: a label shown
  -- at login stays for the session, and is gone from the next for an option whose row
  -- was on screen. A first run shows none, every option being new to that player.
  -- Both functions run inside the game's row drawing, so they do nothing that can fail.
  -- DESIGN's "Options panel" has the reasons.
  -- To flag an option, pass its control here. A release that adds options takes these
  -- calls away from the ones a released version added.
  local flagged = {}
  local function MarkNew(init, key)
    flagged[key] = true
    if firstRun then settings.seenOptions[key] = true end
    if settings.seenOptions[key] then return end
    init.IsNewTagShown = function() return true end
    init.MarkSettingAsSeen = function() settings.seenOptions[key] = true end
  end

  -- Casting -------------------------------------------------------------------------------
  layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(L.HEADER_CASTING))
  local castInit = Settings.CreateDropdown(category, Register("castMode", L.OPT_CAST_MODE),
    CastModeOptions,
    L.OPT_CAST_MODE_TIP)
  Settings.SetOnValueChangedCallback(addonName .. "_castMode", function()
    if ns.Casting and ns.Casting.ApplyMode then ns.Casting.ApplyMode() end
  end)

  local delayOptions = Settings.CreateSliderOptions(0.1, 1.0, 0.05)
  delayOptions:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right,
    function(value) return L.UNIT_SECONDS:format(value) end)
  local delayInit = Settings.CreateSlider(category, Register("castDelay", L.OPT_CAST_DELAY),
    delayOptions, L.OPT_CAST_DELAY_TIP)
  -- Only meaningful for the double-click paths; gray it out otherwise.
  delayInit:SetParentInitializer(castInit, function()
    return settings.castMode == "doubleclick" or settings.castMode == "both"
  end)

  -- Looting -------------------------------------------------------------------------------
  -- No side-effect callback: Core's loot handler reads settings.autoLoot live on each catch.
  layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(L.HEADER_LOOTING))
  Settings.CreateCheckbox(category, Register("autoLoot", L.OPT_AUTO_LOOT),
    L.OPT_AUTO_LOOT_TIP)

  -- Alerts --------------------------------------------------------------------------------
  -- No side-effect callbacks: Core reads both live per loot window, like autoLoot.
  layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(L.HEADER_ALERTS))
  local alertsInit = Settings.CreateCheckbox(category, Register("catchAlerts", L.OPT_CATCH_ALERTS),
    L.OPT_CATCH_ALERTS_TIP)
  local alertQualityInit = Settings.CreateDropdown(category, Register("alertQuality", L.OPT_ALERT_QUALITY),
    AlertQualityOptions, L.OPT_ALERT_QUALITY_TIP)
  -- A real dependency (the threshold is meaningless with alerts off), so the gray-out
  -- tells the truth, and nesting under its checkbox shows what it depends on.
  alertQualityInit:SetParentInitializer(alertsInit, function() return settings.catchAlerts end)
  -- Value alerts: a second, independent alert path (rare-quality != valuable) --
  -- independent of catchAlerts AND of the "Show Auctionator prices" display setting;
  -- its only external requirement is Auctionator itself. Another addon's presence isn't
  -- a setting to nest under, so the checkbox stays top-level and is grayed out by a
  -- predicate of its own while Auctionator is missing: it could do nothing then. The
  -- tooltip, which still shows on a grayed-out control, names the requirement.
  local valueInit = Settings.CreateCheckbox(category,
    Register("valueAlerts", L.OPT_VALUE_ALERTS),
    L.OPT_VALUE_ALERTS_TIP)
  valueInit:AddModifyPredicate(ns.HasAuctionator)
  local valueOptions = Settings.CreateSliderOptions(10, 1000, 10)
  valueOptions:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right,
    function(value) return L.UNIT_GOLD:format(value) end)
  local valueGoldInit = Settings.CreateSlider(category,
    Register("alertValueGold", L.OPT_ALERT_VALUE),
    valueOptions, L.OPT_ALERT_VALUE_TIP)
  -- With value alerts off the threshold has no effect, and neither has it while its
  -- checkbox is grayed out for want of Auctionator.
  valueGoldInit:SetParentInitializer(valueInit, function()
    return settings.valueAlerts and ns.HasAuctionator()
  end)

  -- Anglin' Score -------------------------------------------------------------------------
  -- Only in a game that has it: a section whose two controls could do nothing is not
  -- built. Their stored values are left as they are; nothing reads them there.
  if ns.HAS_ANGLIN_SCORE then
    layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(L.HEADER_SCORE))
    local scoreInit = Settings.CreateCheckbox(category, Register("anglinScore", L.OPT_SCORE),
      L.OPT_SCORE_TIP)
    -- Off must take effect at once: Score.lua stops listening and forgets what it read.
    Settings.SetOnValueChangedCallback(addonName .. "_anglinScore", function()
      if ns.ScoreSettingChanged then ns.ScoreSettingChanged() end
    end)
    -- Off by default: the sound is the rare-catch fanfare, and a rank-up matters to fewer
    -- players than a rare catch does. The rank-up's chat line prints either way.
    local rankSoundInit = Settings.CreateCheckbox(category, Register("rankSound", L.OPT_RANK_SOUND),
      L.OPT_RANK_SOUND_TIP)
    -- A real dependency: a rank-up is only known while scores are being read.
    rankSoundInit:SetParentInitializer(scoreInit, function() return settings.anglinScore end)
  end

  -- Sessions ------------------------------------------------------------------------------
  -- Session boundaries and the clock are judged live in Core (lazily, at the next cast),
  -- so none of these need side-effect callbacks beyond a repaint where the display shifts.
  layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(L.HEADER_SESSIONS))
  local sessEndInit = Settings.CreateDropdown(category, Register("sessionEnd", L.OPT_SESSION_END),
    SessionEndOptions,
    L.OPT_SESSION_END_TIP)
  local idleOptions = Settings.CreateSliderOptions(5, 120, 5)
  idleOptions:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right,
    function(value) return L.UNIT_MINUTES:format(value) end)
  local idleInit = Settings.CreateSlider(category, Register("sessionIdleMinutes", L.OPT_SESSION_IDLE),
    idleOptions, L.OPT_SESSION_IDLE_TIP)
  -- Only meaningful for the inactivity-based modes; gray it out otherwise.
  idleInit:SetParentInitializer(sessEndInit, function()
    return settings.sessionEnd == "idle" or settings.sessionEnd == "zoneidle"
  end)
  local pauseInit = Settings.CreateCheckbox(category, Register("sessionPause", L.OPT_SESSION_PAUSE),
    L.OPT_SESSION_PAUSE_TIP)
  Settings.SetOnValueChangedCallback(addonName .. "_sessionPause", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  -- Both the delay and auto-hide nest under the pause checkbox: with the pause off there
  -- is no pause moment, so auto-hide is genuinely inert (the UI subscriber checks
  -- sessionPause too) and the gray-out tells the truth.
  local graceOptions = Settings.CreateSliderOptions(1, 15, 1)
  graceOptions:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right,
    function(value) return L.UNIT_MINUTES:format(value) end)
  local graceInit = Settings.CreateSlider(category, Register("sessionGraceMinutes", L.OPT_SESSION_GRACE),
    graceOptions,
    L.OPT_SESSION_GRACE_TIP)
  graceInit:SetParentInitializer(pauseInit, function() return settings.sessionPause end)
  Settings.SetOnValueChangedCallback(addonName .. "_sessionGraceMinutes", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  local autoHideInit = Settings.CreateCheckbox(category, Register("autoHide", L.OPT_AUTO_HIDE),
    L.OPT_AUTO_HIDE_TIP)
  autoHideInit:SetParentInitializer(pauseInit, function() return settings.sessionPause end)

  -- Stats window --------------------------------------------------------------------------
  layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(L.HEADER_WINDOW))
  Settings.CreateDropdown(category, Register("autoOpen", L.OPT_AUTO_OPEN), AutoOpenOptions,
    L.OPT_AUTO_OPEN_TIP)
  Settings.CreateCheckbox(category, Register("showMinimap", L.OPT_MINIMAP),
    L.OPT_MINIMAP_TIP)
  Settings.SetOnValueChangedCallback(addonName .. "_showMinimap", function()
    if ns.UI and ns.UI.SetMinimapShown then ns.UI.SetMinimapShown(settings.showMinimap) end
  end)
  local junkInit = Settings.CreateCheckbox(category, Register("includeJunk", L.OPT_INCLUDE_JUNK),
    L.OPT_INCLUDE_JUNK_TIP)
  Settings.SetOnValueChangedCallback(addonName .. "_includeJunk", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  local junkSortInit = Settings.CreateCheckbox(category, Register("sortJunkLast", L.OPT_SORT_JUNK),
    L.OPT_SORT_JUNK_TIP)
  -- A real dependency: with junk hidden there are no junk rows to order, so the
  -- gray-out tells the truth (the alertQuality precedent, not the Auctionator one).
  junkSortInit:SetParentInitializer(junkInit, function() return settings.includeJunk end)
  Settings.SetOnValueChangedCallback(addonName .. "_sortJunkLast", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  Settings.CreateCheckbox(category, Register("listIcons", L.OPT_LIST_ICONS),
    L.OPT_LIST_ICONS_TIP)
  Settings.SetOnValueChangedCallback(addonName .. "_listIcons", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  -- The Fishing skill line. Top-level, and offered in both games: it depends on no other
  -- setting. Skill.lua starts or stops reading on the change, then repaints.
  local skillInit = Settings.CreateDropdown(category, Register("fishingSkill", L.OPT_SKILL),
    SkillOptions, L.OPT_SKILL_TIP)
  Settings.SetOnValueChangedCallback(addonName .. "_fishingSkill", function()
    if ns.SkillSettingChanged then ns.SkillSettingChanged() end
  end)
  -- The lure is part of that line, so both of its controls nest under it: with the line
  -- Disabled nothing about a lure is read. Skill.lua reads both live; the repaint is for
  -- the "No lure" tag, which the choice can add or take away.
  local function skillShown() return settings.fishingSkill ~= "off" end
  local lureInit = Settings.CreateDropdown(category, Register("lureReminders", L.OPT_LURE),
    LureOptions, L.OPT_LURE_TIP)
  lureInit:SetParentInitializer(skillInit, skillShown)
  MarkNew(lureInit, "lureReminders")
  Settings.SetOnValueChangedCallback(addonName .. "_lureReminders", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  -- The sound depends on the reminders as well. A control has one parent, and a nested
  -- row is looked at again only when its parent's setting changes, so this one also asks
  -- to be looked at again when the reminders' setting does.
  local lureSoundInit = Settings.CreateCheckbox(category, Register("lureSound", L.OPT_LURE_SOUND),
    L.OPT_LURE_SOUND_TIP)
  lureSoundInit:SetParentInitializer(skillInit, function()
    return skillShown() and settings.lureReminders ~= "off"
  end)
  lureSoundInit:AddEvaluateStateCVar(addonName .. "_lureReminders")
  MarkNew(lureSoundInit, "lureSound")
  -- Auctionator integration: show session gold values. On by default, but only ever renders when
  -- Auctionator is installed (ns.PricingActive gates on the API being present). Top-level, and
  -- grayed out by its own predicate while Auctionator is missing, like the value-alert checkbox.
  local pricesInit = Settings.CreateCheckbox(category, Register("auctionatorPrices", L.OPT_PRICES),
    L.OPT_PRICES_TIP)
  pricesInit:AddModifyPredicate(ns.HasAuctionator)
  Settings.SetOnValueChangedCallback(addonName .. "_auctionatorPrices", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  -- Order the Session list by value. A real dependency on the overlay above: with prices
  -- hidden, or with Auctionator missing, no number on screen would explain the order, and
  -- Core then keeps the order by count. So it nests there and grays out in both cases.
  local valueSortInit = Settings.CreateCheckbox(category, Register("sortByValue", L.OPT_SORT_VALUE),
    L.OPT_SORT_VALUE_TIP)
  valueSortInit:SetParentInitializer(pricesInit, function()
    return settings.auctionatorPrices and ns.HasAuctionator()
  end)
  MarkNew(valueSortInit, "sortByValue")
  Settings.SetOnValueChangedCallback(addonName .. "_sortByValue", function()
    if ns.FireRefresh then ns.FireRefresh() end
  end)
  -- Price-precision picker (priceDetail) is deferred: the setting + goldStr branching exist, but
  -- the dropdown is intentionally not registered yet, so priceDetail stays pinned to "gold".
  -- (Demo data is a dev-only affordance, reachable via `/ft demo`; intentionally not surfaced here.)

  -- Footer: support link + version. The donate URL
  -- lives only in the TOC's X-Donate field (no field, no line); shown scheme-stripped as plain
  -- text since the client can't open a browser.
  local donate = C_AddOns.GetAddOnMetadata(addonName, "X-Donate")
  if donate then
    layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(
      L.FOOTER_DONATE:format(donate:gsub("^https?://", ""))))
  end
  layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(
    L.FOOTER_VERSION:format(C_AddOns.GetAddOnMetadata(addonName, "Version") or "?")))

  -- A key no control was flagged with is left from an earlier release's new options.
  for key in pairs(settings.seenOptions) do
    if not flagged[key] then settings.seenOptions[key] = nil end
  end

  Settings.RegisterAddOnCategory(category)
end

function ns.OpenConfig()
  if categoryID then Settings.OpenToCategory(categoryID) end
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------
local function say(msg)
  print("|cffffd36eFish & Tips|r: " .. msg)
end

SLASH_FISHTIPS1 = "/fishtips"
SLASH_FISHTIPS2 = "/ft"
SlashCmdList["FISHTIPS"] = function(msg)
  msg = (msg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
  local cmd, rest = msg:match("^(%S*)%s*(.-)$")
  -- The score commands exist only in a game that has Anglin' Scores. Elsewhere they are
  -- unknown words: they fall through to the usage line, which doesn't list them.
  local hasScore = ns.HAS_ANGLIN_SCORE

  if cmd == "" then
    if ns.UI and ns.UI.Toggle then ns.UI.Toggle() end
  elseif cmd == "config" or cmd == "options" then
    ns.OpenConfig()
  elseif cmd == "theme" then
    if rest == "classic" or rest == "modern" or rest == "blend" then
      ns.SetSetting("theme", rest)
      if ns.UI and ns.UI.ApplyTheme then ns.UI.ApplyTheme(rest) end
      say(L.CHAT_SET_THEME:format(rest))
    else
      say("theme: classic | modern | blend")
    end
  elseif cmd == "cast" then
    if rest == "off" or rest == "doubleclick" or rest == "key" or rest == "both" then
      settings.castMode = rest
      if ns.Casting and ns.Casting.ApplyMode then ns.Casting.ApplyMode() end
      say(L.CHAT_SET_CAST:format(rest))
    else
      say("cast: off | doubleclick | key | both")
    end
  elseif cmd == "session" then
    if rest == "manual" or rest == "idle" or rest == "zone" or rest == "zoneidle" then
      settings.sessionEnd = rest
      say(L.CHAT_SET_SESSION:format(rest))
    else
      say("session: manual | idle | zone | zoneidle  (currently " .. (settings.sessionEnd or "idle") .. ")")
    end
  elseif cmd == "autoloot" then
    if rest == "on" or rest == "off" then
      settings.autoLoot = (rest == "on")
      say(L.CHAT_SET_AUTO_LOOT:format(rest))
    else
      say("autoloot: on | off  (currently " .. (settings.autoLoot ~= false and "on" or "off") .. ")")
    end
  elseif cmd == "alerts" then
    local sub, arg = rest:match("^(%S*)%s*(.-)$")
    if rest == "on" or rest == "off" then
      settings.catchAlerts = (rest == "on")
      say(L.CHAT_SET_ALERTS:format(rest))
    elseif rest == "rare" or rest == "epic" then
      settings.alertQuality = rest
      say(L.CHAT_SET_ALERT_QUALITY:format(rest))
    elseif sub == "value" then
      if arg == "on" or arg == "off" then
        settings.valueAlerts = (arg == "on")
        say(L.CHAT_SET_VALUE_ALERTS:format(arg))
      elseif tonumber(arg) then
        -- Clamp to the slider's range and ECHO what was applied -- never silently
        -- accept an out-of-range number.
        local n = math.floor(tonumber(arg) + 0.5)
        if n < 10 then n = 10 elseif n > 1000 then n = 1000 end
        settings.alertValueGold = n
        say(L.CHAT_SET_ALERT_VALUE:format(n))
      else
        say("alerts value: on | off | <10-1000>  (currently "
          .. (settings.valueAlerts and "on" or "off")
          .. ", " .. (settings.alertValueGold or 100) .. "g)")
      end
    elseif sub == "rank" and hasScore then
      if arg == "on" or arg == "off" then
        settings.rankSound = (arg == "on")
        say(L.CHAT_SET_RANK_SOUND:format(arg))
      else
        say("alerts rank: on | off  (currently " .. (settings.rankSound and "on" or "off") .. ")")
      end
    elseif sub == "lure" then
      if arg == "on" or arg == "off" then
        settings.lureSound = (arg == "on")
        say(L.CHAT_SET_LURE_SOUND:format(arg))
      else
        say("alerts lure: on | off  (currently " .. (settings.lureSound ~= false and "on" or "off") .. ")")
      end
    else
      say("alerts: on | off | rare | epic | value ..." .. (hasScore and " | rank ..." or "") .. " | lure ...  (currently "
        .. (settings.catchAlerts ~= false and "on" or "off")
        .. ", " .. (settings.alertQuality or "rare")
        .. "; value " .. (settings.valueAlerts and "on" or "off")
        .. ", " .. (settings.alertValueGold or 100) .. "g"
        .. (hasScore and ("; rank sound " .. (settings.rankSound and "on" or "off")) or "")
        .. "; lure sound " .. (settings.lureSound ~= false and "on" or "off") .. ")")
    end
  elseif cmd == "score" and hasScore then
    if rest == "on" or rest == "off" then
      settings.anglinScore = (rest == "on")
      if ns.ScoreSettingChanged then ns.ScoreSettingChanged() end
      say(L.CHAT_SET_SCORE:format(rest))
    else
      say("score: on | off  (currently " .. (settings.anglinScore ~= false and "on" or "off") .. ")")
    end
  elseif cmd == "scoredebug" and hasScore then
    -- Dev-only (like castdebug): what the Fishing Journal's text says and how it was read.
    if ns.ScoreDebug then ns.ScoreDebug() end
  elseif cmd == "alerttest" then
    -- Dev-only (like castdebug): preview the alert sound + chat line without fishing.
    -- Bypasses the Core gate on purpose -- it exercises delivery, not policy.
    if ns.FireCatchAlert then
      -- Two entries: a quality alert and a value alert (the `value` field drives the
      -- "~Ng" chat-line shape), so both deliveries can be auditioned without fishing.
      ns.FireCatchAlert({
        { itemID = 238383, name = "Eversong Trout", quality = 3, count = 1 },
        { itemID = 238366, name = "Lynxfish", quality = 1, count = 2, value = 2440000 },
      })
      -- And a lure notice, which has a sound of its own.
      ns.FireCatchAlert({ sound = "lure", { line = L.CHAT_LURE_OUT } })
    end
    say("alert test fired.")
  elseif cmd == "alertall" then
    -- Dev-only: alert on EVERY recorded catch (the quality threshold drops to zero in
    -- Core) so the real loot->gate->notifier->delivery path can be tested on common
    -- fish. In-memory only -- never saved, so it clears at logout or /reload.
    if rest == "on" then ns.alertAllCatches = true
    elseif rest == "off" then ns.alertAllCatches = false
    else ns.alertAllCatches = not ns.alertAllCatches end
    if ns.alertAllCatches then
      say("alert on every catch: on (in-memory -- clears at logout or /reload)."
        .. (settings.catchAlerts == false and " Heads up: alerts are off in settings (/ft alerts on)." or ""))
    else
      say("alert on every catch: off.")
    end
  elseif cmd == "junk" then
    if rest == "on" or rest == "off" then
      settings.includeJunk = (rest == "on")
      if ns.FireRefresh then ns.FireRefresh() end
      say(L.CHAT_SET_JUNK:format(rest))
    else
      say("junk: on | off  (currently " .. (settings.includeJunk ~= false and "on" or "off") .. ")")
    end
  elseif cmd == "junksort" then
    if rest == "on" or rest == "off" then
      settings.sortJunkLast = (rest == "on")
      if ns.FireRefresh then ns.FireRefresh() end
      say(L.CHAT_SET_JUNK_SORT:format(rest))
    else
      say("junksort: on | off  (currently " .. (settings.sortJunkLast ~= false and "on" or "off") .. ")")
    end
  elseif cmd == "icons" then
    if rest == "on" or rest == "off" then
      settings.listIcons = (rest == "on")
      if ns.FireRefresh then ns.FireRefresh() end
      say(L.CHAT_SET_ICONS:format(rest))
    else
      say("icons: on | off  (currently " .. (settings.listIcons ~= false and "on" or "off") .. ")")
    end
  elseif cmd == "skill" then
    if rest == "untilmaxed" or rest == "always" or rest == "off" then
      settings.fishingSkill = rest
      if ns.SkillSettingChanged then ns.SkillSettingChanged() end
      say(L.CHAT_SET_SKILL:format(rest))
    else
      say("skill: untilmaxed | always | off  (currently " .. (settings.fishingSkill or "untilmaxed") .. ")")
    end
  elseif cmd == "lure" then
    if rest == "auto" or rest == "always" or rest == "off" then
      settings.lureReminders = rest
      if ns.FireRefresh then ns.FireRefresh() end
      say(L.CHAT_SET_LURE:format(rest))
    else
      say("lure: auto | always | off  (currently " .. (settings.lureReminders or "auto") .. ")")
    end
  elseif cmd == "auc" then
    if rest == "on" or rest == "off" then
      settings.auctionatorPrices = (rest == "on")
      if ns.FireRefresh then ns.FireRefresh() end
      say(L.CHAT_SET_PRICES:format(rest))
    else
      say("auc: on | off  (currently " .. (settings.auctionatorPrices and "on" or "off") .. ")")
    end
  elseif cmd == "valuesort" then
    if rest == "on" or rest == "off" then
      settings.sortByValue = (rest == "on")
      if ns.FireRefresh then ns.FireRefresh() end
      say(L.CHAT_SET_VALUE_SORT:format(rest))
    else
      say("valuesort: on | off  (currently " .. (settings.sortByValue and "on" or "off") .. ")")
    end
  elseif cmd == "castdebug" then
    ns.castDebug = not ns.castDebug
    say("cast debug " .. (ns.castDebug and "on." or "off."))
    if ns.Casting and ns.Casting.Debug then ns.Casting.Debug() end
  elseif cmd == "locale" then
    -- Dev-only (like demo): set the text language explicitly, to check a translation on
    -- any client. Saved rather than applied live: the options panel and the window's
    -- buttons are built once, so the choice takes effect through a /reload.
    local codes = ns.GetLocaleCodes()
    local choices = table.concat(codes, " | ") .. " | default"
    if rest == "" then
      say("locale: " .. choices .. "  (showing " .. ns.GetLocaleCode()
        .. ", set to " .. (settings.locale or "default") .. ")")
    elseif rest == "default" then
      settings.locale = nil
      say("locale: default (the game client's language). /reload to apply.")
    else
      local match  -- the input was lowercased with the rest of the command; codes are not
      for _, code in ipairs(codes) do
        if code:lower() == rest then match = code end
      end
      if match then
        settings.locale = match
        say("locale: " .. match .. ". /reload to apply.")
      else
        say("locale: no translation '" .. rest .. "'. Available: " .. choices)
      end
    end
  elseif cmd == "demo" then
    local on
    if rest == "on" then on = true
    elseif rest == "off" then on = false
    else on = not ns.demoOn end
    ns.SetSetting("demo", on)
    if ns.SetDemo then ns.SetDemo(on) end
    say("demo data " .. (on and "on." or "off."))
  else
    say("commands: /ft  (toggle)  |  config  |  cast off|doubleclick|key|both  |  session manual|idle|zone|zoneidle  |  autoloot on|off  |  alerts on|off|rare|epic  |  alerts value on|off|<gold>  |  alerts lure on|off  |  "
      .. (hasScore and "alerts rank on|off  |  score on|off  |  " or "")
      .. "junk on|off  |  junksort on|off  |  icons on|off  |  skill untilmaxed|always|off  |  lure auto|always|off  |  auc on|off  |  valuesort on|off  |  demo on|off")
  end
end
