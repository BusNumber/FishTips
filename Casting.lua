local _, ns = ...

-- Casting.lua -- cast triggers for Fishing. Mechanism (worked out against the 12.0
-- secure-binding APIs):
--   * Cast Fishing through the SECURE BINDING SYSTEM **by name** (`SetOverrideBindingSpell`),
--     which resolves the profession spell exactly like the `/cast Fishing` macro that works.
--     `type="spell"` (CastSpellByID/Name) and `type="macro"` (macrotext) BOTH silently no-op for
--     this spell on this build -- verified in-game -- so we do not use a secure action button.
--   * Detect the double-right-click via the **GLOBAL_REGION_MOUSE_DOWN event**, NOT
--     `WorldFrame:HookScript` (hooking the world frame taints the secure cast, which then no-ops).
--     The event names the UI region a press landed on and gives none for the world, which is how
--     a press on a bag or a unit frame is told from a press on the water.
-- Two paths, each gated by `castMode` (off / doubleclick / key / both):
--   * keybind            -- the player's bound key (Bindings.xml) is override-bound to cast by name.
--   * double-right-click -- two quick right-downs arm a one-shot BUTTON2 override that casts on the
--                           second release, then clears. `castDelay` is the double-click window.
--                           The override lives as briefly as possible: it is cleared at the fishing
--                           CHANNEL_START (the cast went out), at combat start
--                           (PLAYER_REGEN_DISABLED -- lockdown begins only AFTER that event, so it is
--                           the last moment ClearOverrideBindings is allowed), and by a short timer
--                           as the backstop. A one-shot override that outlived the start of combat
--                           used to hold BUTTON2 -- no camera mouselook -- for the whole fight.
ns.Casting = ns.Casting or {}

-- Bindings.xml binding label. Its body re-applies the keybind override (self-heal). _G[...] so
-- luacheck ignores these global writes. Set now and again if the text language changes
-- (an explicit locale choice applies after this file has loaded) -- a plain global string,
-- no binding API involved.
ns.OnLocale(function() _G.BINDING_NAME_FISHTIPSCAST = ns.L.KEYBIND_CAST end)

local DOUBLE_MIN = 0.04  -- ignore right-clicks closer together than this (debounce)

-- ---------------------------------------------------------------------------
-- Settings helpers
-- ---------------------------------------------------------------------------
local function mode()
  local s = ns.GetSettings and ns.GetSettings()
  return (s and s.castMode) or "off"
end

local function delay()
  local s = ns.GetSettings and ns.GetSettings()
  return (s and s.castDelay) or 0.3
end

local function keyEnabled() local m = mode(); return m == "key" or m == "both" end
local function doubleEnabled() local m = mode(); return m == "doubleclick" or m == "both" end

-- The localized Fishing name comes from the single resolver in Core.lua
-- (ns.FishingSpellName -- shared with catch detection, memoized on success only).
-- SetOverrideBindingSpell casts by this name, like `/cast Fishing`.
local function fishingName()
  return ns.FishingSpellName()
end

-- ---------------------------------------------------------------------------
-- Override-binding owners. Keybind override is persistent (while enabled); the double-click
-- override is transient (armed for one click). Separate owners so clearing one never disturbs the
-- other.
-- ---------------------------------------------------------------------------
local keyOwner = CreateFrame("Frame")
local dblOwner = CreateFrame("Frame")

-- True while the one-shot BUTTON2 override is set. Reset only when ClearOverrideBindings
-- actually ran, so a combat-blocked clear leaves it set (read by the PLAYER_REGEN_DISABLED branch).
local dblArmed = false

local function clearDouble()
  if InCombatLockdown() then return end  -- ClearOverrideBindings is #nocombat
  ClearOverrideBindings(dblOwner)
  dblArmed = false
end

-- The override's job ends the moment the cast goes out. Core fires this notifier at the fishing
-- CHANNEL_START -- milliseconds after the release that cast -- so the binding doesn't linger for
-- the rest of the `castDelay + 0.25` timer (which stays as the backstop for a cast that never
-- starts a channel, e.g. facing land). With nothing armed (keybind / manual casts) it's a no-op.
ns.RegisterFishingStart(clearDouble)

-- Bind the player's "Cast Fishing" key(s) to cast Fishing by name. Reapplied on login / mode change
-- / combat-end, and by the Bindings.xml body if it was ever cleared.
local function applyKeyOverride()
  if InCombatLockdown() then return end
  ClearOverrideBindings(keyOwner)
  if not keyEnabled() then return end
  local name = fishingName()
  local k1, k2 = GetBindingKey("FISHTIPSCAST")
  if k1 then SetOverrideBindingSpell(keyOwner, true, k1, name) end
  if k2 then SetOverrideBindingSpell(keyOwner, true, k2, name) end
end

_G.FishTips_RunKeybind = function() applyKeyOverride() end

-- ---------------------------------------------------------------------------
-- Double-right-click: time two quick right-downs on the world (GLOBAL_REGION_MOUSE_DOWN,
-- non-consuming so camera / hover are untouched); on the second, arm a one-shot BUTTON2 override
-- that casts on that click's release. It is cleared at the fishing CHANNEL_START, at combat start,
-- or by the timer below.
-- ---------------------------------------------------------------------------
local function isSecret(v)
  return issecretvalue ~= nil and issecretvalue(v)
end

local prevDown, lastCast = 0, 0
local function onMouseDown(region, button)
  -- A press on a UI frame is not a press on the water: it is ignored whole, so it neither arms
  -- nor counts as half of a pair. The world reports no region (a unit and its nameplate are the
  -- world too). The region is only tested for being there, never indexed or called: it can be
  -- any frame, one an addon may not touch included, and this file has to stay free of taint.
  if isSecret(region) or region ~= nil then return end
  if button ~= "RightButton" or not doubleEnabled() or InCombatLockdown() then return end
  if IsMouseButtonDown("LeftButton") then return end                       -- not a both-button move
  if GetNumLootItems() ~= 0 then return end                                -- don't fire over loot
  local now = GetTime()
  -- Debounce re-arming after a cast. Extra clicks are otherwise not guarded: one in the same fast
  -- burst can still recast until the channel start arrives from the server (that is where the
  -- one-shot binding is released), and a second double-click half a second or more later recasts
  -- on purpose -- it is the deliberate recast gesture.
  if now - lastCast < 0.5 then return end
  local diff = now - prevDown
  if diff >= DOUBLE_MIN and diff <= delay() then
    SetOverrideBindingSpell(dblOwner, true, "BUTTON2", fishingName())      -- 2nd release casts
    dblArmed = true
    lastCast = now
    prevDown = 0
    C_Timer.After(delay() + 0.25, clearDouble)
    if ns.castDebug then print("|cffffd36eFish & Tips|r: double-click armed -> /cast " .. fishingName()) end
  else
    prevDown = now
  end
end

-- ---------------------------------------------------------------------------
-- Apply the current cast mode. Out of combat (login / dropdown change / combat-end), taint-free.
-- ---------------------------------------------------------------------------
function ns.Casting.ApplyMode()
  applyKeyOverride()
  clearDouble()
end

-- Dev diagnostic (/ft castdebug): dump the live cast state.
function ns.Casting.Debug()
  local k1, k2 = GetBindingKey("FISHTIPSCAST")
  print("|cffffd36eFish & Tips|r cast debug:")
  print(string.format("  mode=%s  key=%s  double=%s  delay=%.2f",
    mode(), tostring(keyEnabled()), tostring(doubleEnabled()), delay()))
  print(string.format("  cast = /cast %s (via SetOverrideBindingSpell)", tostring(fishingName())))
  print(string.format("  keybind keys = %s , %s", tostring(k1), tostring(k2)))
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_REGEN_DISABLED")  -- combat begins: the last out-of-combat moment
f:RegisterEvent("PLAYER_REGEN_ENABLED")
f:RegisterEvent("GLOBAL_REGION_MOUSE_DOWN")  -- (region, button); the region is nil for the world
f:SetScript("OnEvent", function(_, event, arg1, arg2)
  if event == "GLOBAL_REGION_MOUSE_DOWN" then
    onMouseDown(arg1, arg2)
  elseif event == "PLAYER_REGEN_DISABLED" then
    -- Combat lockdown begins AFTER this event fires (API_InCombatLockdown), so a one-shot override
    -- armed just before the fight can still be dropped here. Before this branch existed its timed
    -- clear hit the lockdown and no-op'd, and BUTTON2 stayed bound to the cast -- no camera
    -- mouselook -- until PLAYER_REGEN_ENABLED. Only the transient owner is touched: the keybind
    -- override is the player's own key and is left alone.
    local wasArmed = dblArmed
    clearDouble()
    if dblArmed then
      -- The lockdown was already in effect, so the clear was blocked and the binding is stuck
      -- until combat ends. Say so: a dead right-click with no explanation is the worst outcome.
      print("|cffffd36eFish & Tips|r: " .. ns.L.CHAT_CAST_STUCK_IN_COMBAT)
    elseif wasArmed and ns.castDebug then
      print("|cffffd36eFish & Tips|r: combat started -- double-click override cleared")
    end
  else
    ns.Casting.ApplyMode()
  end
end)
