local _, ns = ...

-- UI.lua -- presentation only. Reads through the ns.Get* seams; never touches the DB.
-- One window with shared chrome (drag/scope/mode/close/collapse) and a themed body that
-- is rebuilt on theme change. Three themes share two body layouts: "classic" (inline hero
-- + footer) and "tiles" (location header + per-location list + top-zones chart + footer stat
-- bar, used by modern + blend). Item rows show the quality-colored name over a thin
-- frequency bar. A compact strip and a custom minimap button round out the surface.

local UI = {}
ns.UI = UI

local L = ns.L  -- user-facing strings go through the locale table (English keys)

-- Auto-open/auto-hide ownership: UI.autoShown is true while the visible surface was
-- shown by the auto-open path and untouched since. Any player interaction -- manual
-- toggle, a drag, any control click -- promotes the surface to player-owned, and
-- auto-hide (the session-pause subscriber at the bottom) then leaves it alone.
-- The converse: a manual close mid-fishing must beat the next cast's auto-open.
-- UI.autoSuppressed blocks ShowWindow until the session next pauses (or the player
-- reopens manually). In-memory only, never persisted -- symmetric with UI.autoShown,
-- so every login starts clear. Set/cleared in UI.Toggle and the session-pause
-- subscribers at the bottom.
local function markOwned() UI.autoShown = false end

local WIN_W = 340
local PAD = 12
local INNER = WIN_W - 2 * PAD

-- Rare-catch alert sound. One named constant so the sound pick stays a one-line swap
-- (audition it in-game with /ft alerttest); played on the SFX channel, once
-- per loot window. Ear-test alternates: UI_RAID_LOOT_TOAST_LESSER_ITEM_WON,
-- UI_LEGENDARY_LOOT_TOAST.
local ALERT_SOUND = SOUNDKIT.UI_EPICLOOT_TOAST

-- The lure reminders' sound. Not the fanfare above: that one means a rare catch, and a
-- player who hears it looks for one. The same kind of one-line swap, and /ft alerttest
-- plays it too. Ear-test alternates, all in both games: ALARM_CLOCK_WARNING_2,
-- ALARM_CLOCK_WARNING_3, IG_QUEST_LIST_COMPLETE.
local LURE_SOUND = SOUNDKIT.MAP_PING

-- Theme palettes. Colors are 0-1 RGB(A). accentText is the readable on-accent text color.
local PALETTES = {
  classic = {
    bg = { 0.051, 0.059, 0.086, 0.97 },
    border = { 0.769, 0.643, 0.384, 0.45 },
    accent = { 1.0, 0.808, 0.420 },
    accentText = { 1.0, 0.808, 0.420 },
    title = { 1.0, 0.808, 0.420 },
    textPrimary = { 0.914, 0.906, 0.878 },
    textSecondary = { 0.541, 0.529, 0.494 },
  },
  modern = {
    bg = { 0.043, 0.047, 0.067, 0.96 },
    border = { 1.0, 1.0, 1.0, 0.10 },
    accent = { 0.608, 0.529, 0.961 },
    accentText = { 0.804, 0.737, 1.0 },
    title = { 0.949, 0.945, 0.969 },
    textPrimary = { 0.906, 0.898, 0.937 },
    textSecondary = { 0.490, 0.482, 0.533 },
  },
  blend = {
    bg = { 0.051, 0.059, 0.086, 0.97 },
    border = { 0.769, 0.643, 0.384, 0.45 },
    accent = { 1.0, 0.808, 0.420 },
    accentText = { 1.0, 0.851, 0.541 },
    title = { 1.0, 0.808, 0.420 },
    textPrimary = { 0.914, 0.906, 0.878 },
    textSecondary = { 0.541, 0.529, 0.494 },
  },
}

local THEME_LAYOUT = { classic = "classic", modern = "tiles", blend = "tiles" }

-- ---------------------------------------------------------------------------
-- Primitive helpers
-- ---------------------------------------------------------------------------
local function setTex(tex, c)
  tex:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
end

local function MakeTex(parent, c, layer)
  local t = parent:CreateTexture(nil, layer or "BACKGROUND")
  setTex(t, c)
  return t
end

local function MakeFS(parent, size, color, flags)
  local fs = parent:CreateFontString(nil, "OVERLAY")
  fs:SetFont(STANDARD_TEXT_FONT, size, flags or "")
  local c = color or { 1, 1, 1 }
  fs:SetTextColor(c[1], c[2], c[3], c[4] or 1)
  return fs
end

local function MakeBorder(frame, c)
  local edges = {}
  for i = 1, 4 do edges[i] = MakeTex(frame, c, "BORDER") end
  edges[1]:SetPoint("TOPLEFT"); edges[1]:SetPoint("TOPRIGHT"); edges[1]:SetHeight(1)
  edges[2]:SetPoint("BOTTOMLEFT"); edges[2]:SetPoint("BOTTOMRIGHT"); edges[2]:SetHeight(1)
  edges[3]:SetPoint("TOPLEFT"); edges[3]:SetPoint("BOTTOMLEFT"); edges[3]:SetWidth(1)
  edges[4]:SetPoint("TOPRIGHT"); edges[4]:SetPoint("BOTTOMRIGHT"); edges[4]:SetWidth(1)
  return edges
end

local function recolorBorder(edges, c)
  for i = 1, #edges do setTex(edges[i], c) end
end

-- ---------------------------------------------------------------------------
-- Widget pools for the themed body. WoW never garbage-collects Frames / Textures /
-- FontStrings, so the old destroy-and-recreate body (Hide + SetParent(nil)) leaked
-- every widget it ever made. The body content is now drawn from these pools:
-- RebuildBody releases everything, the builders re-acquire, and a whole fishing
-- session reuses the same few dozen widgets.
--
-- Manual pools rather than Blizzard's CreateFramePool: that fixes the parent at pool
-- construction, but body widgets re-parent every pass (a texture can sit on the body
-- one build and inside a row the next), so acquire re-parents instead.
-- ---------------------------------------------------------------------------
local function newPool(create)
  local free, active = {}, {}
  return {
    Acquire = function(parent)
      local w = table.remove(free) or create()
      w:SetParent(parent)
      w:Show()
      active[#active + 1] = w
      return w
    end,
    ReleaseAll = function()
      for i = #active, 1, -1 do
        local w = active[i]
        w:Hide()
        w:ClearAllPoints()
        free[#free + 1] = w
        active[i] = nil
      end
    end,
  }
end

local framePool = newPool(function() return CreateFrame("Frame", nil, UIParent) end)
local texPool   = newPool(function() return UIParent:CreateTexture(nil, "BACKGROUND") end)
local fsPool    = newPool(function() return UIParent:CreateFontString(nil, "OVERLAY") end)

-- Catch-list rows get their own Button pool: they are the only pooled widgets with mouse
-- state, and the shared framePool must stay mouse-inert (bodyFrame resets no frame state,
-- so EnableMouse/scripts on a shared frame would bleed into whatever role that frame
-- plays next build). Handlers are installed ONCE here and read per-row fields (`it`,
-- `onAction`), which bodyRow clears on every acquire.
local rowPool = newPool(function()
  local r = CreateFrame("Button", nil, UIParent)
  r.hl = r:CreateTexture(nil, "HIGHLIGHT")
  r.hl:SetColorTexture(1, 1, 1, 0.05)
  r.hl:SetAllPoints()
  -- Mouse-enabled rows would swallow the window's drag-anywhere; forward to its handlers.
  r:RegisterForDrag("LeftButton")
  r:SetScript("OnDragStart", function() local w = UI.window; w:GetScript("OnDragStart")(w) end)
  r:SetScript("OnDragStop", function() local w = UI.window; w:GetScript("OnDragStop")(w) end)
  r:SetScript("OnEnter", function(s)
    if not s.it then return end  -- the "+N more" indicator row: highlight only
    GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
    -- Demo/legacy rows may have no stored link; pcall guards a malformed link or an
    -- itemID the client doesn't know (the demo's fake junk id).
    if s.it.link then pcall(GameTooltip.SetHyperlink, GameTooltip, s.it.link)
    elseif s.it.itemID then pcall(GameTooltip.SetItemByID, GameTooltip, s.it.itemID) end
    -- A scoring fish adds its Anglin' Score, catch rank and this session's gain. The
    -- rank is drawn in its own color, the item-quality color of the same number.
    local lines = s.it.itemID and ns.ScoreTooltipLines and ns.ScoreTooltipLines(s.it.itemID)
    if lines then
      GameTooltip:AddLine(" ")
      for i = 1, #lines do
        local line = lines[i]
        local c = line.rank and ITEM_QUALITY_COLORS[line.rank]
        GameTooltip:AddDoubleLine(line.left, line.right, 1, 0.82, 0,
          c and c.r or 1, c and c.g or 1, c and c.b or 1)
      end
      GameTooltip:Show()  -- re-fit the tooltip around the added lines
    end
  end)
  r:SetScript("OnLeave", function() GameTooltip:Hide() end)
  r:SetScript("OnClick", function(s)
    markOwned()
    if s.onAction then s.onAction()
    elseif s.it and s.it.link then HandleModifiedItemClick(s.it.link) end
  end)
  -- Scrolling must keep working while the cursor is over a row: forward the wheel
  -- to the window's handler.
  r:EnableMouseWheel(true)
  r:SetScript("OnMouseWheel", function(_, delta)
    local w = UI.window
    local h = w and w:GetScript("OnMouseWheel")
    if h then h(w, delta) end
  end)
  return r
end)

local function releaseBodyWidgets()
  framePool.ReleaseAll(); texPool.ReleaseAll(); fsPool.ReleaseAll(); rowPool.ReleaseAll()
end

-- Pooled acquire wrappers mirroring CreateFrame / MakeTex / MakeFS / MakeBorder for the
-- body builders. Every acquire re-sets the state a previous use could have left behind:
-- draw layer, texcoord, vertex color + color for textures (an icon use leaves a crop and
-- possibly a junk dim behind); font, color, JustifyH, word wrap and auto-sizing for
-- fontstrings (the footer stat text turns wrap off for its width-constrained line).
-- The SetSize(0, 0) reset is load-bearing -- it restores auto-sizing after
-- a width-constrained use (the zone chart's SetWidth would otherwise leak into a later
-- auto-sized label).
local function bodyFrame(parent)
  return framePool.Acquire(parent)
end

local function bodyRow(parent)
  local r = rowPool.Acquire(parent)
  r.it = nil
  r.onAction = nil
  return r
end

local function bodyTex(parent, c, layer)
  local t = texPool.Acquire(parent)
  t:SetDrawLayer(layer or "BACKGROUND")
  t:SetTexCoord(0, 1, 0, 1)
  t:SetVertexColor(1, 1, 1, 1)
  setTex(t, c)
  return t
end

local function bodyIcon(parent, itemID, dim)
  local t = texPool.Acquire(parent)
  t:SetDrawLayer("ARTWORK")
  t:SetTexCoord(0.07, 0.93, 0.07, 0.93)  -- trim the baked icon border
  t:SetTexture(C_Item.GetItemIconByID(itemID) or 134400)
  local v = dim and 0.36 or 1  -- junk icons recede like junk names
  t:SetVertexColor(v, v, v)
  return t
end

local function bodyFS(parent, size, color, flags)
  local fs = fsPool.Acquire(parent)
  fs:SetSize(0, 0)
  fs:SetJustifyH("LEFT")
  fs:SetWordWrap(true)
  fs:SetFont(STANDARD_TEXT_FONT, size, flags or "")
  local c = color or { 1, 1, 1 }
  fs:SetTextColor(c[1], c[2], c[3], c[4] or 1)
  return fs
end

local function bodyBorder(frame, c)
  local edges = {}
  for i = 1, 4 do edges[i] = bodyTex(frame, c, "BORDER") end
  edges[1]:SetPoint("TOPLEFT"); edges[1]:SetPoint("TOPRIGHT"); edges[1]:SetHeight(1)
  edges[2]:SetPoint("BOTTOMLEFT"); edges[2]:SetPoint("BOTTOMRIGHT"); edges[2]:SetHeight(1)
  edges[3]:SetPoint("TOPLEFT"); edges[3]:SetPoint("BOTTOMLEFT"); edges[3]:SetWidth(1)
  edges[4]:SetPoint("TOPRIGHT"); edges[4]:SetPoint("BOTTOMRIGHT"); edges[4]:SetWidth(1)
  return edges
end

local function qcolor(q)
  local c = ITEM_QUALITY_COLORS[q or 1]
  if c then return c.r, c.g, c.b end
  return 1, 1, 1
end

-- Counted nouns and grouped digits come from the locale layer (plural rules and the
-- thousands separator differ per language).
local function castsStr(n) return ns.Plural(n, L.CASTS_ONE, L.CASTS_MANY) end
local function catchesStr(n) return ns.Plural(n, L.CATCHES_ONE, L.CATCHES_MANY) end
local fmtNum = ns.FormatNumber

-- Money string. Auctionator prices come in copper; precision is the `priceDetail` setting:
-- "gold" (floor to whole gold), "goldsilver", or "all" (every denomination that isn't
-- zero, split by ns.MoneyParts). nil copper => "?" (no price data).
local GOLD_ICON   = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
local SILVER_ICON = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
local COPPER_ICON = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"
local function goldStr(copper)
  -- No space before an icon: the escape's 2px x-offset already supplies the gap.
  if not copper then return "?" .. GOLD_ICON end
  local s = ns.GetSettings and ns.GetSettings()
  local detail = (s and s.priceDetail) or "goldsilver"
  local g = math.floor(copper / 10000)
  if detail == "gold" then
    return fmtNum(g) .. GOLD_ICON
  end
  local silver = math.floor((copper % 10000) / 100)
  if detail == "goldsilver" then
    return fmtNum(g) .. GOLD_ICON .. " " .. silver .. SILVER_ICON
  end
  local gold, silverPart, copperPart = ns.MoneyParts(copper)
  local out = gold and (fmtNum(gold) .. GOLD_ICON) or nil
  if silverPart then out = (out and out .. " " or "") .. silverPart .. SILVER_ICON end
  if copperPart then out = (out and out .. " " or "") .. copperPart .. COPPER_ICON end
  return out
end

-- The footer/compact right block: session value + gold-per-hour pair, "N icon (M icon/hr)".
-- Callers already gate on PricingActive; the rate can still be nil on its own (the clock
-- is at zero before the first cast), in which case the value renders alone -- no empty
-- parens, no fabricated rate.
local function sessionValueStr()
  local v = goldStr(ns.GetSessionValue())
  local rate = ns.GetSessionValueRate()
  -- Two spaces before the paren: the icon escape's 2px x-offset visually eats one.
  if rate then return L.VALUE_WITH_RATE:format(v, goldStr(rate)) end
  return v
end

-- Confirmation for the "New session" button -- guards against an accidental session wipe.
-- The lifetime history is untouched; only the in-memory session counts/timer reset.
StaticPopupDialogs["FISHTIPS_RESET_SESSION"] = {
  button1 = YES,
  button2 = NO,
  OnAccept = function() if ns.ResetSession then ns.ResetSession() end end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}
-- The prompt's text: set now and again if the text language changes (an explicit locale
-- choice applies after this file has loaded).
ns.OnLocale(function() StaticPopupDialogs["FISHTIPS_RESET_SESSION"].text = L.POPUP_NEW_SESSION end)

-- Body-only (pooled): called from the two body builders each rebuild.
local function makeBadge(parent, p, text)
  local b = bodyFrame(parent)
  local bg = bodyTex(b, { p.accent[1], p.accent[2], p.accent[3], 0.18 }, "BACKGROUND")
  bg:SetAllPoints()
  local fs = bodyFS(b, 10, p.accentText or p.accent)
  fs:SetPoint("CENTER")
  fs:SetText(text)
  b:SetSize(fs:GetStringWidth() + 14, 15)
  return b
end

-- ---------------------------------------------------------------------------
-- Mini dropdown (custom, theme-neutral; used for scope + options)
-- ---------------------------------------------------------------------------
function UI.CreateDropdown(parent, width)
  local dd = CreateFrame("Button", nil, parent)
  dd:SetSize(width, 22)
  dd.bg = MakeTex(dd, { 1, 1, 1, 0.05 }); dd.bg:SetAllPoints()
  dd.border = MakeBorder(dd, { 1, 1, 1, 0.10 })
  dd.label = MakeFS(dd, 12, { 0.9, 0.9, 0.9 })
  dd.label:SetPoint("LEFT", 8, 0); dd.label:SetPoint("RIGHT", -18, 0); dd.label:SetJustifyH("LEFT")
  dd.arrow = MakeFS(dd, 9, { 0.6, 0.6, 0.6 })
  dd.arrow:SetPoint("RIGHT", -7, 0); dd.arrow:SetText("v")

  local menu = CreateFrame("Frame", nil, dd); dd.menu = menu
  menu:SetFrameStrata("DIALOG")
  menu:SetPoint("TOPLEFT", dd, "BOTTOMLEFT", 0, -2)
  menu.bg = MakeTex(menu, { 0.05, 0.05, 0.07, 0.98 }); menu.bg:SetAllPoints()
  menu.border = MakeBorder(menu, { 1, 1, 1, 0.12 })
  menu.rows = {}
  menu:Hide()

  dd:SetScript("OnClick", function(self) self.menu:SetShown(not self.menu:IsShown()) end)

  function dd:SetValue(text) self.label:SetText(text or "") end

  function dd:SetItems(list, currentKey, onSelect)
    for _, r in ipairs(self.menu.rows) do r:Hide() end
    local rowH = 20
    for i, item in ipairs(list) do
      local r = self.menu.rows[i]
      if not r then
        r = CreateFrame("Button", nil, self.menu)
        r.hl = r:CreateTexture(nil, "ARTWORK"); r.hl:SetColorTexture(1, 1, 1, 0.08)
        r.hl:SetAllPoints(); r.hl:Hide()
        r.fs = MakeFS(r, 12, { 0.88, 0.88, 0.9 }); r.fs:SetPoint("LEFT", 8, 0)
        r:SetScript("OnEnter", function(s) s.hl:Show() end)
        r:SetScript("OnLeave", function(s) s.hl:Hide() end)
        -- One shared handler per row, installed once; SetItems only updates the row's
        -- key/onSelect fields (no per-pass closure churn).
        r:SetScript("OnClick", function(s)
          menu:Hide()
          if s.onSelect then s.onSelect(s.key) end
        end)
        self.menu.rows[i] = r
      end
      r:SetSize(width, rowH)
      r:SetPoint("TOPLEFT", 0, -((i - 1) * rowH) - 2)
      r.fs:SetText(item.name)
      if item.key == currentKey then
        r.fs:SetTextColor(1, 0.82, 0.42)
      else
        r.fs:SetTextColor(0.88, 0.88, 0.9)
      end
      r.key = item.key
      r.onSelect = onSelect
      r:Show()
    end
    self.menu:SetSize(width, #list * rowH + 4)
  end

  return dd
end

-- ---------------------------------------------------------------------------
-- Scope helpers
-- ---------------------------------------------------------------------------
local function validScope(scope)
  for _, sc in ipairs(ns.GetScopes()) do
    if sc.key == scope then return true end
  end
  return false
end

local function ensureScope()
  local s = ns.GetSettings and ns.GetSettings()
  local want = s and s.scope
  if want and validScope(want) then UI.scope = want; return end
  local me = ns.CharKey()
  if me and validScope(me) then UI.scope = me; return end
  local scopes = ns.GetScopes()
  UI.scope = scopes[1] and scopes[1].key or "account"
end

local function gatherData()
  local mode = UI.mode
  local loc = ns.GetCurrentLocation()
  -- Session is always the current character; Lifetime follows the scope selector.
  local sessionScope = ns.GetSessionScope()
  local lifeScope = (mode == "session") and sessionScope or UI.scope
  -- The top-zones chart renders only in the tiles layouts' Lifetime view; skip the
  -- full zone walk everywhere else (session view, classic layout).
  local wantZones = mode == "lifetime" and THEME_LAYOUT[UI.themeKey] ~= "classic"
  return {
    mode = mode, loc = loc,
    session = ns.GetTotals(sessionScope, "session"),
    lifetime = ns.GetTotals(lifeScope, "lifetime"),
    -- Session view lists the WHOLE session (all locations, merged) -- a pool-hunter's
    -- catches must not vanish from the list when they fly to the next pool. Location
    -- filtering stays a Lifetime-view concern.
    items = (mode == "session") and ns.GetSessionItems(sessionScope)
            or ns.GetLocationItems(lifeScope, mode, loc.zone, loc.subZone),
    zones = wantZones and ns.GetZoneTotals(lifeScope, "lifetime") or nil,
    -- The logged-in character's Fishing skill, whatever the scope: it sits with the
    -- location, which is also "you, here, now". Only the Session view shows its gain.
    skill = ns.GetSkillLine and ns.GetSkillLine(mode == "session") or nil,
  }
end

-- ---------------------------------------------------------------------------
-- Item row (returns the new y cursor). A real item row: optional 16px icon, rarity-
-- colored name (junk = quality 0 reads gray via ITEM_QUALITY_COLORS), a thin frequency
-- bar beneath, count on the right. Hover tooltip / shift-click linking / drag and wheel
-- forwarding live on the pooled Button (rowPool above), keyed off row.it.
-- ---------------------------------------------------------------------------
local function renderRow(body, p, it, y, maxCount, total, priced, icons, scoreW, withGain)
  local row = bodyRow(body)
  row:SetPoint("TOPLEFT", PAD, y); row:SetSize(INNER, 28)
  row.it = it
  local indent = icons and 20 or 0  -- 16px icon + 4px gap; 0 keeps the pre-icon layout
  if icons then
    local icon = bodyIcon(row, it.itemID, (it.quality or 1) == 0)
    icon:SetPoint("TOPLEFT", 0, 0); icon:SetSize(16, 16)
  end
  local qr, qg, qb = qcolor(it.quality)
  -- Junk (quality 0) reads close to white at the default poor-gray; push it well dimmer so
  -- it visibly recedes from the worthwhile catches.
  if (it.quality or 1) == 0 then qr, qg, qb = 0.36, 0.36, 0.36 end
  -- First-ever catch marker (Session view only by construction -- only GetSessionItems
  -- sets isNew). The tag reserves width out of the name's box, so a long name truncates
  -- BEFORE the tag instead of underneath it.
  local rightInset = 82
  if it.isNew then
    local tag = bodyFS(row, 10, p.accent)
    tag:SetText(L.TAG_NEW)
    tag:SetPoint("TOPRIGHT", -84, -2)
    rightInset = 84 + tag:GetStringWidth() + 4
  end
  -- 12 is the size of the window's buttons (New session, Session / Lifetime). At -2 the
  -- name is centered on the 16px icon.
  local name = bodyFS(row, 12, { qr, qg, qb })
  name:SetPoint("TOPLEFT", indent, -2); name:SetPoint("RIGHT", -rightInset, 0); name:SetJustifyH("LEFT")
  -- Optional Auctionator value of this catch (count * unit price), appended after the name.
  if priced then
    local unit = ns.GetItemPrice(it.itemID)
    name:SetText(it.name .. "  (" .. goldStr(unit and unit * (it.count or 0) or nil) .. ")")
  else
    name:SetText(it.name)
  end
  -- scoreW is the room kept right of the bar for catch ranks: 0 for a list with no
  -- scored fish, which leaves the bar at its full width.
  local trackW = INNER - 90 - indent - scoreW
  local track = bodyTex(row, { 1, 1, 1, 0.07 }, "ARTWORK")
  track:SetPoint("TOPLEFT", indent, -19); track:SetSize(trackW, 3)
  local frac = maxCount > 0 and (it.count / maxCount) or 0
  local fill = bodyTex(row, { p.accent[1], p.accent[2], p.accent[3], 0.55 }, "OVERLAY")
  fill:SetPoint("TOPLEFT", track, "TOPLEFT"); fill:SetSize(math.max(2, trackW * frac), 3)
  -- Catch rank and Anglin' Score on the bar line, in the rank's own color (the
  -- item-quality color of the same number). The name line above is left alone, so names
  -- and prices keep their room. A fish whose score rose this session gets an up arrow.
  local sc = scoreW > 0 and ns.GetFishScore(it.itemID, withGain)
  if sc then
    local rank = bodyFS(row, 10, { qcolor(sc.rank) })
    rank:SetPoint("TOPRIGHT", -84, -15); rank:SetJustifyH("RIGHT"); rank:SetWordWrap(false)
    rank:SetText(ns.ScoreLabel(sc))
    -- A long rank word in another language truncates instead of running over the bar.
    local maxW = scoreW - 8 - (sc.gain and 12 or 0)
    if rank:GetStringWidth() > maxW then rank:SetWidth(maxW) end
    if sc.gain then
      local up = bodyTex(row, { 1, 1, 1, 1 }, "ARTWORK")
      up:SetAtlas("bags-greenarrow"); up:SetSize(9, 9)
      up:SetPoint("RIGHT", rank, "LEFT", -3, 0)
    end
  end
  -- count, then its share of the location's catches in gray parentheses
  local share = (total and total > 0) and math.floor(it.count / total * 100 + 0.5) or 0
  local pct = bodyFS(row, 12, p.textSecondary)
  pct:SetPoint("RIGHT", -2, 0); pct:SetText("(" .. share .. "%)")
  local cnt = bodyFS(row, 13, p.textPrimary)
  cnt:SetPoint("RIGHT", pct, "LEFT", -4, 0); cnt:SetText(tostring(it.count))
  return y - 30
end

local MAX_LIST_ROWS = 6
-- Room right of a row's bar for its catch rank and score ("Minnow 75.4", an up arrow).
-- Fixed, so the bars don't change length as fish rank up or the list scrolls.
local SCORE_W = 92

local function renderItems(body, p, data, y)
  local items = data.items
  if #items == 0 then
    local none = bodyFS(body, 12, p.textSecondary)
    none:SetPoint("TOPLEFT", PAD, y - 2); none:SetText(L.LIST_EMPTY)
    return y - 24
  end
  -- Windowed scrolling: UI.listOffset indexes into the full list and lives outside the
  -- pools, so it survives the release-everything rebuild every refresh performs. It
  -- resets only when the list itself is replaced (mode/scope/location change) -- never
  -- on hide/show, so auto-hide can't lose the player's place -- and clamps when the
  -- list shrinks (New session, junk filtered off).
  local listKey = data.mode == "session" and "session"
    or ("life\1" .. tostring(UI.scope) .. "\1" .. (data.loc.zone or "") .. "\1" .. (data.loc.subZone or ""))
  if listKey ~= UI.listKey then UI.listKey = listKey; UI.listOffset = 0 end
  local maxOffset = math.max(0, #items - MAX_LIST_ROWS)
  UI.listMaxOffset = maxOffset  -- read by the window's wheel handler
  if (UI.listOffset or 0) > maxOffset then UI.listOffset = maxOffset end
  local off = UI.listOffset or 0
  -- Prices are session-only (lifetime price data would be stale) and opt-in.
  local priced = data.mode == "session" and ns.PricingActive and ns.PricingActive()
  local s = ns.GetSettings and ns.GetSettings()
  local icons = not (s and s.listIcons == false)  -- nil settings => the default (on)
  -- Bars and share % stay relative to the WHOLE list, not the visible window. The bar
  -- scale is the list's largest count wherever it sits -- with junk sorted last, the
  -- top-count row is no longer guaranteed to be row 1.
  local maxCount, total = 1, 0
  for i = 1, #items do
    local c = items[i].count or 0
    total = total + c
    if c > maxCount then maxCount = c end
  end
  -- Catch ranks show only on evidence: room is made when some fish in the list has a
  -- score to show, and then for every row (judged on the whole list, like the bar
  -- scale), so the bars stay comparable.
  local scoreW = 0
  if ns.HasFishScore then
    for i = 1, #items do
      if ns.HasFishScore(items[i].itemID) then scoreW = SCORE_W; break end
    end
  end
  local shown = math.min(#items, MAX_LIST_ROWS)
  for i = off + 1, off + shown do
    y = renderRow(body, p, items[i], y, maxCount, total, priced, icons, scoreW, data.mode == "session")
  end
  if maxOffset > 0 then
    -- Live indicator in the old "+N more" slot: pages down until the end, then jumps back.
    local more = bodyRow(body)
    more:SetPoint("TOPLEFT", PAD, y - 2); more:SetSize(INNER, 16)
    local fs = bodyFS(more, 11, p.textSecondary)
    fs:SetPoint("LEFT", 0, 0)
    if off < maxOffset then
      fs:SetText(L.LIST_MORE:format(#items - off - shown) .. "  v")
      more.onAction = function()
        UI.listOffset = math.min(off + MAX_LIST_ROWS, maxOffset)
        UI.RebuildBody()
      end
    else
      fs:SetText(L.LIST_BACK_TO_TOP .. "  ^")
      more.onAction = function() UI.listOffset = 0; UI.RebuildBody() end
    end
    y = y - 18
  end
  return y - 4
end

local function locText(loc)
  if loc.subZone and loc.subZone ~= "" then
    return loc.zone .. "  -  " .. loc.subZone
  end
  return loc.zone
end

-- The Warband's Anglin' Score against its goal: label, progress bar, "2,143.6 / 2,500".
-- Both layouts draw it just above the footer whenever there is a total to show, whatever
-- the list holds: it is the Warband's number, not the list's, so it is there from the
-- first paint of an empty session. The seam answers nothing for a Warband with no score,
-- which keeps the line away from players it means nothing to. Returns the next y.
local function renderScoreLine(body, p, y)
  local t = ns.GetScoreTotal and ns.GetScoreTotal()
  if not t then return y end
  local label = bodyFS(body, 11, p.textSecondary)
  label:SetPoint("TOPLEFT", PAD + 8, y - 3); label:SetText(L.SCORE_TITLE)
  local value = bodyFS(body, 11, p.textPrimary)
  value:SetPoint("TOPRIGHT", body, "TOPLEFT", PAD + INNER - 8, y - 3); value:SetJustifyH("RIGHT")
  value:SetText(ns.ScoreTotalText(t))
  -- The bar takes whatever is left between the two texts.
  local labelW = label:GetStringWidth()
  local trackW = INNER - 16 - labelW - value:GetStringWidth() - 20
  if trackW >= 20 then
    local track = bodyTex(body, { 1, 1, 1, 0.07 }, "ARTWORK")
    track:SetPoint("TOPLEFT", PAD + 8 + labelW + 10, y - 7); track:SetSize(trackW, 4)
    local frac = t.goal > 0 and math.min(1, t.total / t.goal) or 0
    local fill = bodyTex(body, { p.accent[1], p.accent[2], p.accent[3], 0.8 }, "OVERLAY")
    fill:SetPoint("TOPLEFT", track, "TOPLEFT"); fill:SetSize(math.max(2, trackW * frac), 4)
  end
  return y - 20
end

-- The Fishing skill, a quiet second line inside the location box of both layouts:
-- "Midnight Fishing 285 (+8) / 300" (worded in Skill.lua), then the lure tag when the
-- line has one ("Lure 8m"), and in the Session view the points gained this session at
-- the right, behind the green up arrow the rows use for "rose this session". A box with
-- this line is SKILL_LINE_H taller. `width` is the room from x to the box's right
-- padding; a long name gives way to the tag and the gain, never the other way round.
local SKILL_LINE_H = 16
-- The lure tag by its tone: plain while there is time, amber in the last minute, red
-- once the lure is gone.
local LURE_COLOR = { soon = { 1, 0.82, 0 }, gone = { 1, 0.35, 0.3 } }
local function renderSkillLine(box, p, sk, x, y, width)
  local text = bodyFS(box, 11, p.textSecondary)
  text:SetPoint("TOPLEFT", x, y); text:SetWordWrap(false)
  text:SetText(ns.SkillLineText(sk))
  local room = width
  if sk.gain then
    local gain = bodyFS(box, 11, p.textPrimary)
    gain:SetPoint("TOPRIGHT", box, "TOPLEFT", x + width, y); gain:SetJustifyH("RIGHT")
    gain:SetText(fmtNum(sk.gain))
    local up = bodyTex(box, { 1, 1, 1, 1 }, "ARTWORK")
    up:SetAtlas("bags-greenarrow"); up:SetSize(9, 9)
    up:SetPoint("RIGHT", gain, "LEFT", -3, 0)
    room = width - gain:GetStringWidth() - 12 - 10  -- the number, its arrow, a gap
  end
  -- The tag follows the skill text wherever that ends, so it sits in the same place in
  -- both views. Its width is taken out of the text's room before the text is fitted.
  local tag, tone = ns.SkillLureText(sk)
  local lure
  if tag then
    lure = bodyFS(box, 11, LURE_COLOR[tone] or p.textPrimary)
    lure:SetWordWrap(false); lure:SetText(tag)
    room = room - lure:GetStringWidth() - 10
  end
  if text:GetStringWidth() > room then text:SetWidth(room) end
  if lure then lure:SetPoint("LEFT", text, "RIGHT", 10, 0) end
end

-- ---------------------------------------------------------------------------
-- Body layouts
-- ---------------------------------------------------------------------------
local function BuildBody_Classic(body, p, data)
  local y = -8

  -- With a skill line the hero is that much taller, and its stats sit that much lower.
  local sk = data.skill
  local drop = sk and SKILL_LINE_H or 0
  local hero = bodyFrame(body)
  hero:SetPoint("TOPLEFT", PAD, y); hero:SetSize(INNER, 58 + drop)
  local heroBg = bodyTex(hero, { p.accent[1], p.accent[2], p.accent[3], 0.08 })
  heroBg:SetAllPoints()
  local accentBar = bodyTex(hero, p.accent, "ARTWORK")
  accentBar:SetPoint("TOPLEFT"); accentBar:SetPoint("BOTTOMLEFT"); accentBar:SetWidth(3)
  local loc = bodyFS(hero, 13, p.textPrimary)
  loc:SetPoint("TOPLEFT", 10, -8); loc:SetText(locText(data.loc))
  if data.loc.isSpecialPool then
    local badge = makeBadge(hero, p, L.BADGE_SPECIAL_POOL)
    badge:SetPoint("TOPRIGHT", -8, -7)
  end
  if sk then renderSkillLine(hero, p, sk, 10, -26, INNER - 18) end
  local function stat(ax, value, label, color)
    local v = bodyFS(hero, 16, color or p.textPrimary)
    v:SetPoint("TOPLEFT", ax, -26 - drop); v:SetText(value)
    local l = bodyFS(hero, 11, p.textSecondary)
    l:SetPoint("TOPLEFT", ax, -44 - drop); l:SetText(label)
  end
  local totals = (data.mode == "session") and data.session or data.lifetime
  local rate = totals.ratePerHour and tostring(totals.ratePerHour) or "-"
  stat(12, tostring(totals.catches), L.STAT_CATCHES)
  stat(120, tostring(totals.casts), L.STAT_CASTS)
  stat(216, rate, L.STAT_RATE, p.accent)
  y = y - 58 - drop - 10

  local lbl = bodyFS(body, 11, p.textSecondary)
  lbl:SetPoint("TOPLEFT", PAD, y)
  lbl:SetText(data.mode == "session" and L.LIST_TITLE_SESSION or L.LIST_TITLE_LIFETIME)
  y = y - 18

  y = renderItems(body, p, data, y)

  y = renderScoreLine(body, p, y)
  local footer = bodyFrame(body)
  footer:SetPoint("TOPLEFT", PAD, y); footer:SetSize(INNER, 24)
  local fbg = bodyTex(footer, { 1, 1, 1, 0.04 }); fbg:SetAllPoints()
  -- Mode-appropriate footer, like the tiles layout: session numbers only in the
  -- session view; lifetime shows bare casts + catches (no lifetime clock). Redundant
  -- with the hero's lifetime stats above, but honest -- and classic is dev-only.
  local t = data.mode == "session" and data.session or data.lifetime
  local ftext
  if data.mode == "session" then
    local mins = math.floor((t.elapsed or 0) / 60 + 0.5)
    ftext = string.format(L.STATLINE_SESSION,
      castsStr(t.casts or 0), catchesStr(t.catches), t.ratePerHour or 0, mins)
  else
    ftext = string.format("%s    %s", castsStr(t.casts or 0), catchesStr(t.catches))
  end
  local ff = bodyFS(footer, 11, p.textSecondary)
  ff:SetPoint("LEFT", 8, 0); ff:SetText(ftext)
  -- Right-aligned session value + gold/hr (whole session, all zones), when Auctionator
  -- pricing is on.
  if data.mode == "session" and ns.PricingActive and ns.PricingActive() then
    local fg = bodyFS(footer, 11, p.textSecondary)
    fg:SetPoint("RIGHT", -8, 0); fg:SetText(sessionValueStr())
    ff:SetWordWrap(false)
    ff:SetPoint("RIGHT", fg, "LEFT", -8, 0)
  end
  y = y - 24

  return -y + 8
end

local function BuildBody_Tiles(body, p, data)
  local y = -8

  -- Location box. The catch counts live in the tiles-free body below + the footer stat bar,
  -- so this header carries just the current zone/subzone (no cast count -- it's in the footer)
  -- and, under it, the Fishing skill when there is one to show. Without a skill line the
  -- box is the one-line box it always was, the location centered in it; with one, the
  -- location and its badge move up to the first line.
  local sk = data.skill
  local blockH = 32 + (sk and SKILL_LINE_H or 0)
  local block = bodyFrame(body)
  block:SetPoint("TOPLEFT", PAD, y); block:SetSize(INNER, blockH)
  local bbg = bodyTex(block, { p.accent[1], p.accent[2], p.accent[3], 0.09 })
  bbg:SetAllPoints()
  bodyBorder(block, { p.accent[1], p.accent[2], p.accent[3], 0.28 })
  local loc = bodyFS(block, 13, p.textPrimary)
  if sk then loc:SetPoint("TOPLEFT", 10, -9) else loc:SetPoint("LEFT", 10, 0) end
  loc:SetText(locText(data.loc))
  if data.loc.isSpecialPool then
    local badge = makeBadge(block, p, L.BADGE_SPECIAL_POOL)
    if sk then badge:SetPoint("TOPRIGHT", -8, -8) else badge:SetPoint("RIGHT", -8, 0) end
  end
  if sk then renderSkillLine(block, p, sk, 10, -28, INNER - 20) end
  y = y - blockH - 10

  local lbl = bodyFS(body, 11, p.textSecondary)
  lbl:SetPoint("TOPLEFT", PAD, y)
  lbl:SetText(data.mode == "session" and L.LIST_TITLE_SESSION or L.LIST_TITLE_LIFETIME)
  y = y - 18

  y = renderItems(body, p, data, y)

  -- Top-zones chart -- Lifetime view only. Current zone row highlighted in the accent.
  if data.mode == "lifetime" then
    local divider = bodyTex(body, { 1, 1, 1, 0.06 }, "ARTWORK")
    divider:SetPoint("TOPLEFT", PAD, y); divider:SetSize(INNER, 1)
    y = y - 9
    local zlbl = bodyFS(body, 11, p.textSecondary)
    zlbl:SetPoint("TOPLEFT", PAD, y); zlbl:SetText(L.ZONES_TITLE)
    y = y - 18

    local zones = data.zones or {}  -- gatherData only walks zones when this chart renders
    local zmax = zones[1] and zones[1].catches or 1
    local zshown = math.min(#zones, 4)
    for i = 1, zshown do
      local z = zones[i]
      local current = (z.zone == data.loc.zone)
      local nameC = current and p.accent or p.textPrimary
      local zn = bodyFS(body, 12, nameC)
      zn:SetPoint("TOPLEFT", PAD, y); zn:SetWidth(108); zn:SetJustifyH("LEFT")
      zn:SetText(z.zone)
      local track = bodyTex(body, { 1, 1, 1, 0.06 }, "ARTWORK")
      track:SetPoint("TOPLEFT", PAD + 116, y - 4); track:SetSize(INNER - 116 - 44, 7)
      local frac = zmax > 0 and (z.catches / zmax) or 0
      local fa = current and 1.0 or 0.7
      local fill = bodyTex(body, { p.accent[1], p.accent[2], p.accent[3], fa }, "OVERLAY")
      fill:SetPoint("TOPLEFT", track, "TOPLEFT")
      fill:SetSize(math.max(2, (INNER - 116 - 44) * frac), 7)
      local zc = bodyFS(body, 12, p.textSecondary)
      zc:SetPoint("TOPRIGHT", body, "TOPLEFT", INNER + PAD, y); zc:SetJustifyH("RIGHT")
      zc:SetText(fmtNum(z.catches))
      y = y - 18
    end
    if zshown == 0 then
      local none = bodyFS(body, 11, p.textSecondary)
      none:SetPoint("TOPLEFT", PAD, y); none:SetText(L.ZONES_EMPTY)
      y = y - 18
    end
  end

  y = renderScoreLine(body, p, y)

  -- Footer stat bar -- the current view's totals. Session: casts/catches/rate/minutes;
  -- Lifetime: bare casts + catches (no lifetime clock exists, so a rate or minutes
  -- there would be fabrications -- the "never lie in the UI" rule).
  y = y - 4
  local footer = bodyFrame(body)
  footer:SetPoint("TOPLEFT", PAD, y); footer:SetSize(INNER, 24)
  local fbg = bodyTex(footer, { 1, 1, 1, 0.04 }); fbg:SetAllPoints()
  local t = data.mode == "session" and data.session or data.lifetime
  local ftext
  if data.mode == "session" then
    local mins = math.floor((t.elapsed or 0) / 60 + 0.5)
    ftext = string.format(L.STATLINE_SESSION,
      castsStr(t.casts or 0), catchesStr(t.catches), t.ratePerHour or 0, mins)
  else
    ftext = string.format("%s    %s", castsStr(t.casts or 0), catchesStr(t.catches))
  end
  local ff = bodyFS(footer, 11, p.textSecondary)
  ff:SetPoint("LEFT", 8, 0); ff:SetText(ftext)
  -- Right-aligned session value + gold/hr (whole session, all zones), when Auctionator
  -- pricing is on. Session view only -- lifetime prices would be stale.
  if data.mode == "session" and ns.PricingActive and ns.PricingActive() then
    local fg = bodyFS(footer, 11, p.textSecondary)
    fg:SetPoint("RIGHT", -8, 0); fg:SetText(sessionValueStr())
    -- The value block widened (gold/hr): bound the stat text against it so a long
    -- stat line truncates instead of overlapping.
    ff:SetWordWrap(false)
    ff:SetPoint("RIGHT", fg, "LEFT", -8, 0)
  end
  y = y - 24

  return -y + 8
end

-- ---------------------------------------------------------------------------
-- Chrome + theme application
-- ---------------------------------------------------------------------------
local function savePos()
  local s = ns.GetSettings and ns.GetSettings()
  if not s or not UI.window then return end
  local point, _, relPoint, x, y = UI.window:GetPoint()
  s.uiPos = { point, relPoint, x, y }
end

local function restorePos()
  local s = ns.GetSettings and ns.GetSettings()
  UI.window:ClearAllPoints()
  if s and s.uiPos then
    UI.window:SetPoint(s.uiPos[1], UIParent, s.uiPos[2], s.uiPos[3], s.uiPos[4])
  else
    UI.window:SetPoint("CENTER")
  end
end

local function saveCompactPos()
  local s = ns.GetSettings and ns.GetSettings()
  if not s or not UI.compact then return end
  local point, _, relPoint, x, y = UI.compact:GetPoint()
  s.compactPos = { point, relPoint, x, y }
end

local function restoreCompactPos()
  local s = ns.GetSettings and ns.GetSettings()
  UI.compact:ClearAllPoints()
  if s and s.compactPos then
    UI.compact:SetPoint(s.compactPos[1], UIParent, s.compactPos[2], s.compactPos[3], s.compactPos[4])
  else
    UI.compact:SetPoint("CENTER", 0, -120)
  end
end

function UI.SetModeActive(mode)
  UI.mode = mode
  local p = PALETTES[UI.themeKey]
  for key, btn in pairs(UI.modeBtns) do
    if key == mode then
      btn.bg:SetColorTexture(p.accent[1], p.accent[2], p.accent[3], 0.16)
      btn.fs:SetTextColor(p.accent[1], p.accent[2], p.accent[3])
    else
      btn.bg:SetColorTexture(1, 1, 1, 0.04)
      btn.fs:SetTextColor(0.6, 0.6, 0.6)
    end
  end
end

local function onScopeSelect(key)
  markOwned()
  UI.scope = key
  if ns.SetSetting then ns.SetSetting("scope", key) end
  UI.Refresh()
end

function UI.UpdateControls()
  local scopes = ns.GetScopes()
  local label
  for _, sc in ipairs(scopes) do
    if sc.key == UI.scope then label = sc.name end
  end
  UI.scopeDD:SetValue(label or UI.scope or "")
  UI.scopeDD:SetItems(scopes, UI.scope, onScopeSelect)
  UI.SetModeActive(UI.mode)
  -- Scope only applies to Lifetime; Session is always the current character. The "New session"
  -- reset is the converse -- only meaningful in the Session view.
  if UI.mode == "lifetime" then
    UI.scopeDD:Show()
    if UI.newSessionBtn then UI.newSessionBtn:Hide() end
  else
    UI.scopeDD:Hide()
    if UI.scopeDD.menu then UI.scopeDD.menu:Hide() end
    if UI.newSessionBtn then UI.newSessionBtn:Show() end
  end
end

function UI.RebuildBody()
  if not UI.window then return end
  -- The body frame is created ONCE and kept; its content comes from the widget pools,
  -- so a rebuild is release-everything + re-acquire (frames are never GC'd -- the old
  -- SetParent(nil) teardown leaked every widget it ever made).
  releaseBodyWidgets()
  local body = UI.body
  if not body then
    body = CreateFrame("Frame", nil, UI.window)
    UI.body = body
    -- Full window width; the PAD insets are applied inside the builders. y -60 sits just
    -- below the controls row (controls: top -32, height 22, +6 gap).
    body:SetPoint("TOPLEFT", UI.window, "TOPLEFT", 0, -60)
    body:SetPoint("TOPRIGHT", UI.window, "TOPRIGHT", 0, -60)
  end
  local p = PALETTES[UI.themeKey]
  local data = gatherData()
  local h
  if THEME_LAYOUT[UI.themeKey] == "classic" then
    h = BuildBody_Classic(body, p, data)
  else
    h = BuildBody_Tiles(body, p, data)
  end
  body:SetHeight(h)
  UI.window:SetHeight(68 + h)
end

function UI.ApplyTheme(key)
  if not UI.window then return end
  if not THEME_LAYOUT[key] then key = "blend" end
  UI.themeKey = key
  local p = PALETTES[key]
  setTex(UI.window.bg, p.bg)
  recolorBorder(UI.window.border, p.border)
  UI.title:SetTextColor(p.title[1], p.title[2], p.title[3])
  UI.scopeDD.label:SetTextColor(p.textPrimary[1], p.textPrimary[2], p.textPrimary[3])
  UI.RebuildBody()
  UI.SetModeActive(UI.mode)
end

local function BuildWindow()
  local window = CreateFrame("Frame", "FishTipsWindow", UIParent)
  UI.window = window
  window:SetSize(WIN_W, 160)
  window:SetClampedToScreen(true)
  window:SetFrameStrata("MEDIUM")
  window.bg = MakeTex(window, PALETTES.blend.bg, "BACKGROUND")
  window.bg:SetAllPoints()
  window.border = MakeBorder(window, PALETTES.blend.border)

  window:SetMovable(true); window:EnableMouse(true)
  window:RegisterForDrag("LeftButton")
  window:SetScript("OnDragStart", function(self) markOwned(); self:StartMoving() end)
  window:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePos() end)
  -- Wheel anywhere over the window scrolls the catch list (rows forward theirs here).
  window:EnableMouseWheel(true)
  window:SetScript("OnMouseWheel", function(_, delta)
    if (UI.listMaxOffset or 0) == 0 then return end  -- list fits: inert, no ownership claim
    markOwned()
    local off = UI.listOffset or 0
    local new = math.max(0, math.min(off - delta, UI.listMaxOffset))
    if new ~= off then UI.listOffset = new; UI.RebuildBody() end
  end)

  local fishSwatch = MakeTex(window, PALETTES.blend.accent, "ARTWORK")
  fishSwatch:SetPoint("TOPLEFT", 12, -10); fishSwatch:SetSize(12, 12)
  UI.title = MakeFS(window, 14, PALETTES.blend.title)
  UI.title:SetPoint("LEFT", fishSwatch, "RIGHT", 7, 0); UI.title:SetText("Fish & Tips")

  local close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 2, -1)
  close:SetScript("OnClick", function() UI.Toggle() end)

  local collapse = CreateFrame("Button", nil, window)
  collapse:SetSize(22, 22); collapse:SetPoint("RIGHT", close, "LEFT", 4, 0)
  local cfs = MakeFS(collapse, 18, { 0.6, 0.6, 0.6 }); cfs:SetPoint("CENTER", 0, 3); cfs:SetText("_")
  collapse:SetScript("OnEnter", function() cfs:SetTextColor(0.95, 0.95, 0.95) end)
  collapse:SetScript("OnLeave", function() cfs:SetTextColor(0.6, 0.6, 0.6) end)
  collapse:SetScript("OnClick", function() markOwned(); UI.SetCollapsed(true) end)

  local gear = CreateFrame("Button", nil, window)
  gear:SetSize(20, 20); gear:SetPoint("RIGHT", collapse, "LEFT", 0, 0)
  local gicon = gear:CreateTexture(nil, "ARTWORK")
  gicon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
  gicon:SetAllPoints()
  gear:SetScript("OnClick", function() markOwned(); if ns.OpenConfig then ns.OpenConfig() end end)

  local controls = CreateFrame("Frame", nil, window)
  UI.controls = controls
  controls:SetPoint("TOPLEFT", PAD, -32)
  controls:SetPoint("TOPRIGHT", -PAD, -32)
  controls:SetHeight(22)

  UI.scopeDD = UI.CreateDropdown(controls, 150)
  UI.scopeDD:SetPoint("LEFT", 0, 0)

  UI.modeBtns = {}
  local function modeBtn(text, key)
    local btn = CreateFrame("Button", nil, controls)
    btn:SetSize(64, 20)
    btn.bg = MakeTex(btn, { 1, 1, 1, 0.04 }); btn.bg:SetAllPoints()
    btn.fs = MakeFS(btn, 12, { 0.6, 0.6, 0.6 }); btn.fs:SetPoint("CENTER"); btn.fs:SetText(text)
    btn:SetScript("OnClick", function()
      markOwned()
      UI.mode = key
      if ns.SetSetting then ns.SetSetting("statMode", key) end
      UI.UpdateControls()
      UI.RebuildBody()
      UI.RefreshCompact()
    end)
    UI.modeBtns[key] = btn
    return btn
  end
  local lifeBtn = modeBtn(L.MODE_LIFETIME, "lifetime")
  lifeBtn:SetPoint("RIGHT", 0, 0)
  local sessBtn = modeBtn(L.MODE_SESSION, "session")
  sessBtn:SetPoint("RIGHT", lifeBtn, "LEFT", 4, 0)

  -- "New session" action -- sits left of the Session/Lifetime selector, shown in Session view
  -- only (UI.UpdateControls). Resets the live session; the persisted lifetime history is kept.
  local newSess = CreateFrame("Button", nil, controls)
  UI.newSessionBtn = newSess
  newSess:SetSize(96, 20)
  newSess.bg = MakeTex(newSess, { 1, 1, 1, 0.04 }); newSess.bg:SetAllPoints()
  newSess.fs = MakeFS(newSess, 12, { 0.6, 0.6, 0.6 })
  newSess.fs:SetPoint("CENTER"); newSess.fs:SetText(L.BTN_NEW_SESSION)
  -- Left edge of the controls row -- the same slot the scope dropdown uses in Lifetime view.
  -- They never show together (scope = Lifetime only, this = Session only), so sharing it is fine.
  newSess:SetPoint("LEFT", 0, 0)
  newSess:SetScript("OnEnter", function(self) self.fs:SetTextColor(0.95, 0.95, 0.95) end)
  newSess:SetScript("OnLeave", function(self) self.fs:SetTextColor(0.6, 0.6, 0.6) end)
  newSess:SetScript("OnClick", function()
    markOwned()
    StaticPopup_Show("FISHTIPS_RESET_SESSION")  -- confirm before wiping the live session
  end)
end

-- ---------------------------------------------------------------------------
-- Compact strip
-- ---------------------------------------------------------------------------
function UI.BuildCompact()
  local c = CreateFrame("Frame", "FishTipsCompact", UIParent)
  UI.compact = c
  c:SetSize(200, 30); c:SetClampedToScreen(true); c:SetFrameStrata("MEDIUM")
  c.bg = MakeTex(c, { 0.043, 0.047, 0.067, 0.95 }); c.bg:SetAllPoints()
  c.border = MakeBorder(c, { 1, 1, 1, 0.10 })
  c:EnableMouse(true); c:SetMovable(true); c:RegisterForDrag("LeftButton")
  c:SetScript("OnDragStart", function(self) markOwned(); self:StartMoving() end)
  c:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); saveCompactPos() end)

  c.icon = MakeTex(c, { 0.608, 0.529, 0.961, 1 }, "ARTWORK")
  c.icon:SetPoint("LEFT", 9, 0); c.icon:SetSize(12, 12)
  c.text = MakeFS(c, 12, { 0.9, 0.9, 0.95 })
  c.text:SetPoint("LEFT", 27, 0)

  local expand = CreateFrame("Button", nil, c)
  expand:SetSize(22, 22); expand:SetPoint("RIGHT", -3, 0)
  local efs = MakeFS(expand, 16, { 0.55, 0.55, 0.6 }); efs:SetPoint("CENTER"); efs:SetText("+")
  expand:SetScript("OnEnter", function() efs:SetTextColor(0.95, 0.95, 0.95) end)
  expand:SetScript("OnLeave", function() efs:SetTextColor(0.55, 0.55, 0.6) end)
  expand:SetScript("OnClick", function() markOwned(); UI.SetCollapsed(false) end)
  c:Hide()
end

function UI.RefreshCompact()
  if not UI.compact then return end
  local loc = ns.GetCurrentLocation()
  -- Session data is keyed to the current character -- never the Lifetime scope
  -- selector, which can point at another character (or "account", summing every
  -- character's session) and would render a wrong/zero strip.
  local t = ns.GetTotals(ns.GetSessionScope(), "session")
  local where = (loc.subZone and loc.subZone ~= "") and loc.subZone or loc.zone
  local p = PALETTES[UI.themeKey or "blend"]
  setTex(UI.compact.icon, p.accent)
  local txt = string.format(L.STATLINE_COMPACT,
    where, catchesStr(t.catches), t.ratePerHour or 0)
  -- The strip is inherently session, so show the session value + gold/hr pair
  -- whenever pricing is on.
  if ns.PricingActive and ns.PricingActive() then
    txt = txt .. "    " .. sessionValueStr()
  end
  UI.compact.text:SetText(txt)
  UI.compact:SetWidth(math.max(180, UI.compact.text:GetStringWidth() + 72))
end

function UI.SetCollapsed(collapsed)
  if ns.SetSetting then ns.SetSetting("uiCollapsed", collapsed and true or false) end
  if collapsed then
    UI.window:Hide()
    UI.RefreshCompact()
    UI.compact:Show()
  else
    UI.compact:Hide()
    UI.window:Show()
    UI.Refresh()  -- keep: repaints a window dirtied while hidden (coalesced refreshes skip it)
  end
end

-- ---------------------------------------------------------------------------
-- Minimap button (custom)
-- ---------------------------------------------------------------------------
local function placeMinimap(angleDeg)
  if not UI.minimap then return end
  local a = math.rad(angleDeg)
  -- Half the live minimap width + margin, not a constant: Edit Mode can resize/rescale
  -- the minimap (the default 140-wide ring yields the classic 80).
  local r = (Minimap:GetWidth() / 2) + 10
  UI.minimap:ClearAllPoints()
  UI.minimap:SetPoint("CENTER", Minimap, "CENTER", r * math.cos(a), r * math.sin(a))
end
UI.PlaceMinimap = placeMinimap

local function minimapDragUpdate()
  local mx, my = Minimap:GetCenter()
  local scale = Minimap:GetEffectiveScale()
  local px, py = GetCursorPosition()
  px, py = px / scale, py / scale
  local deg = math.deg(math.atan2(py - my, px - mx))
  local s = ns.GetSettings and ns.GetSettings()
  if s then s.minimapAngle = deg end
  placeMinimap(deg)
end

function UI.SetMinimapShown(shown)
  if not UI.minimap then return end
  if shown then UI.minimap:Show() else UI.minimap:Hide() end
end

function UI.BuildMinimap()
  local b = CreateFrame("Button", "FishTipsMinimapButton", Minimap)
  UI.minimap = b
  b:SetSize(31, 31); b:SetFrameStrata("MEDIUM"); b:SetFrameLevel(8)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:RegisterForDrag("LeftButton")

  local icon = b:CreateTexture(nil, "BACKGROUND")
  icon:SetTexture("Interface\\Icons\\inv_fishingpole_05")
  -- 17x17 at TOPLEFT (7,-6) centers the icon in the TrackingBorder ring's opening;
  -- the circular mask clips the square corners the ring art doesn't cover.
  icon:SetSize(17, 17); icon:SetPoint("TOPLEFT", 7, -6)
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  local mask = b:CreateMaskTexture()
  mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask",
    "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
  mask:SetAllPoints(icon)
  icon:AddMaskTexture(mask)
  local overlay = b:CreateTexture(nil, "OVERLAY")
  overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  overlay:SetSize(53, 53); overlay:SetPoint("TOPLEFT")

  b:SetScript("OnClick", function(_, button)
    if button == "RightButton" then
      if ns.OpenConfig then ns.OpenConfig() end
    else
      UI.Toggle()
    end
  end)
  b:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", minimapDragUpdate) end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Fish & Tips")
    GameTooltip:AddLine(L.TIP_LEFT_CLICK, 0.8, 0.8, 0.8)
    GameTooltip:AddLine(L.TIP_RIGHT_CLICK, 0.8, 0.8, 0.8)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)

  local s = ns.GetSettings and ns.GetSettings()
  placeMinimap((s and s.minimapAngle) or 200)
  if s and s.showMinimap == false then b:Hide() end

  -- The radius derives from the live minimap width, so re-place when Edit Mode
  -- resizes it. Cosmetic positioning of our own insecure button -- no protected calls.
  Minimap:HookScript("OnSizeChanged", function()
    local cur = ns.GetSettings and ns.GetSettings()
    placeMinimap((cur and cur.minimapAngle) or 200)
  end)
end

-- ---------------------------------------------------------------------------
-- Addon Compartment (Blizzard's addon drawer on the minimap)
-- ---------------------------------------------------------------------------
-- The TOC's ## AddonCompartmentFunc* directives resolve these by name, so all three
-- must be globals. The drawer entry is the default access path; the custom minimap
-- button above is opt-in (showMinimap, default off). Since 11.0 the handlers receive
-- (addonName, buttonName) with no menu-button frame, so the tooltip anchors to the
-- compartment frame when the client doesn't hand us a region.

function FishTips_OnAddonCompartmentClick(_, buttonName)
  if buttonName == "RightButton" then
    if ns.OpenConfig then ns.OpenConfig() end
  else
    UI.Toggle()
  end
end

function FishTips_OnAddonCompartmentEnter(_, anchor)
  local owner = (type(anchor) == "table" and anchor.GetObjectType and anchor)
    or AddonCompartmentFrame
  if not owner then return end
  GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
  GameTooltip:AddLine("Fish & Tips")
  GameTooltip:AddLine(L.TIP_LEFT_CLICK, 0.8, 0.8, 0.8)
  GameTooltip:AddLine(L.TIP_RIGHT_CLICK, 0.8, 0.8, 0.8)
  GameTooltip:Show()
end

function FishTips_OnAddonCompartmentLeave()
  GameTooltip:Hide()
end

-- ---------------------------------------------------------------------------
-- Public toggle + refresh
-- ---------------------------------------------------------------------------

-- A manual hide while the session is live arms the auto-open suppression, explained
-- once per login by a chat hint. An idle-time close arms nothing -- there is no
-- imminent auto-open to fight -- and neither does autoOpen "off" (the hint would lie).
local hintShown = false

local function suppressAuto()
  local s = ns.GetSettings and ns.GetSettings()
  if ((s and s.autoOpen) or "full") == "off" then return end
  if ns.IsSessionIdle and ns.IsSessionIdle() then return end
  UI.autoSuppressed = true
  if hintShown then return end
  hintShown = true
  print("|cffffd36eFish & Tips|r: " .. L.CHAT_AUTO_OPEN_HINT)
end

function UI.Toggle()
  markOwned()  -- a manual show/hide always takes ownership from auto-open
  local s = ns.GetSettings and ns.GetSettings()
  if s and s.uiCollapsed then
    if UI.compact:IsShown() then
      UI.compact:Hide()
      suppressAuto()  -- an explicit close mid-fishing beats the next cast's auto-open
      if ns.SetSetting then ns.SetSetting("uiShown", false) end
    else
      UI.RefreshCompact(); UI.compact:Show()
      UI.autoSuppressed = false  -- a manual reopen re-arms auto-open
      if ns.SetSetting then ns.SetSetting("uiShown", true) end
    end
  else
    if UI.window:IsShown() then
      UI.window:Hide()
      suppressAuto()  -- an explicit close mid-fishing beats the next cast's auto-open
      if ns.SetSetting then ns.SetSetting("uiShown", false) end
    else
      -- keep the Refresh: it repaints a window dirtied while hidden (coalesced refreshes skip it)
      UI.window:Show(); UI.Refresh()
      UI.autoSuppressed = false  -- a manual reopen re-arms auto-open
      if ns.SetSetting then ns.SetSetting("uiShown", true) end
    end
  end
end

function UI.Refresh()
  if not UI.window then return end
  ensureScope()
  UI.UpdateControls()
  UI.RebuildBody()
  UI.RefreshCompact()
end

-- Auto-open on fishing start. `mode` = "full" (the stats window) or "collapsed" (the compact
-- strip). Acts only when the UI is not already up, so it never fights a surface the player is
-- using -- and not while a mid-fishing manual close is being respected (UI.autoSuppressed,
-- cleared by the session-pause notifier or a manual reopen). Transient: it never persists
-- uiShown, so it can't override a manual hide on the next login. It does align the collapsed
-- form to `mode` (via SetCollapsed) so the toggle/state stay consistent.
function UI.ShowWindow(mode)
  if not UI.window then return end
  if UI.autoSuppressed then return end  -- a mid-fishing manual close holds until the next pause
  if UI.window:IsShown() or (UI.compact and UI.compact:IsShown()) then return end
  UI.SetCollapsed(mode == "collapsed")
  UI.autoShown = true  -- auto-hide may tuck this surface away when the session pauses
end

function UI.Build()
  if UI.window then return end
  BuildWindow()
  UI.BuildCompact()
  UI.BuildMinimap()

  local s = ns.GetSettings and ns.GetSettings()
  UI.mode = (s and s.statMode) or "session"
  ensureScope()
  UI.ApplyTheme((s and s.theme) or "blend")
  UI.UpdateControls()
  restorePos()
  restoreCompactPos()

  if s and s.uiShown then
    if s.uiCollapsed then UI.RefreshCompact(); UI.compact:Show() else UI.window:Show() end
  else
    UI.window:Hide(); UI.compact:Hide()
  end
end

local ef = CreateFrame("Frame")
ef:RegisterEvent("PLAYER_LOGIN")
ef:SetScript("OnEvent", function()
  UI.Build()
  -- Coalesced refresh: several data events can land in one frame (a zone change plus a
  -- cast; settings toggles), so the subscriber only schedules ONE flush for the next
  -- frame. Visibility is decided at flush time, and only the visible surface repaints:
  -- with just the compact strip up, the hidden full window is NOT rebuilt -- it simply
  -- repaints on show (every show path calls UI.Refresh).
  local refreshPending = false
  local function flushRefresh()
    refreshPending = false
    if UI.window and UI.window:IsShown() then
      UI.Refresh()
    elseif UI.compact and UI.compact:IsShown() then
      UI.RefreshCompact()
    end
  end
  ns.RegisterRefresh(function()
    if refreshPending then return end
    refreshPending = true
    C_Timer.After(0, flushRefresh)
  end)
  ns.RegisterFishingStart(function()
    local s = ns.GetSettings and ns.GetSettings()
    local mode = (s and s.autoOpen) or "full"
    if mode ~= "off" then UI.ShowWindow(mode) end
  end)
  -- Rare-catch alerts: one sound per loot window, one chat line per item (the payload
  -- is per-window, merged by itemID). Pure delivery -- Core gates on catchAlerts /
  -- alertQuality before firing. Deliberately NEVER touches window visibility: no
  -- ShowWindow, no autoShown/autoSuppressed -- an alert must not fight
  -- close-beats-auto-open or auto-hide.
  ns.RegisterCatchAlert(function(items)
    -- A payload marked silent (a rank-up or a lure notice whose sound is turned off) only
    -- prints. A lure notice asks for its own sound, so the fanfare keeps meaning a catch.
    if not items.silent then
      PlaySound(items.sound == "lure" and LURE_SOUND or ALERT_SOUND, "SFX")
    end
    for i = 1, #items do
      local it = items[i]
      local label = it.link or it.name or ("item:" .. tostring(it.itemID))
      -- An entry with a finished line (a rank-up from Score.lua, a lure notice from
      -- Skill.lua) is printed as it is. A value-qualified entry carries `value` (stack
      -- copper) and the line states it -- without the number, a white-quality alert would
      -- read like a bug.
      if it.line then
        ns.Say(it.line)
      elseif it.value then
        if (it.count or 1) > 1 then
          ns.Say(L.ALERT_CATCH_COUNT_VALUE:format(label, it.count, goldStr(it.value)))
        else
          ns.Say(L.ALERT_CATCH_VALUE:format(label, goldStr(it.value)))
        end
      elseif (it.count or 1) > 1 then
        ns.Say(L.ALERT_CATCH_COUNT:format(label, it.count))
      else
        ns.Say(L.ALERT_CATCH:format(label))
      end
    end
  end)
  -- The symmetric half of auto-open: when the session pauses (grace minutes after the
  -- last cast), tuck away the surface auto-open showed. Never a surface the player
  -- opened or touched (any interaction runs markOwned), never one under the mouse
  -- (it's in use -- the next fishing stop re-arms the pause), and uiShown is never
  -- persisted: like auto-open, auto-hide is transient. Requires sessionPause too: the
  -- options panel nests auto-hide under the pause checkbox, so its gray-out must not lie.
  ns.RegisterSessionPause(function()
    local s = ns.GetSettings and ns.GetSettings()
    if not (s and s.autoHide and s.sessionPause) then return end
    if not UI.autoShown then return end
    local surface
    if UI.window and UI.window:IsShown() then surface = UI.window
    elseif UI.compact and UI.compact:IsShown() then surface = UI.compact end
    if not surface then UI.autoShown = false; return end
    if surface:IsMouseOver() then return end
    surface:Hide()
    UI.autoShown = false
  end)
  -- A fishing break ends the standoff: the pause notifier fires ~grace after the
  -- last cast, and the NEXT cast may auto-open again. Deliberately not folded into
  -- the auto-hide subscriber above -- that one early-returns when autoHide or
  -- sessionPause are off, while Core fires this notifier unconditionally, which
  -- the clear relies on.
  ns.RegisterSessionPause(function() UI.autoSuppressed = false end)
end)
