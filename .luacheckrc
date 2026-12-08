std = "lua51"
max_line_length = false

-- Globals this addon defines (SavedVariable + slash bindings).
globals = {
  "FishTipsDB",
  "SLASH_FISHTIPS1",
  "SLASH_FISHTIPS2",
  "SlashCmdList",  -- we assign SlashCmdList["FISHTIPS"]
  "StaticPopupDialogs",  -- we register StaticPopupDialogs["FISHTIPS_RESET_SESSION"]
  -- Addon Compartment handlers, resolved by name from the TOC's ## AddonCompartmentFunc*
  "FishTips_OnAddonCompartmentClick",
  "FishTips_OnAddonCompartmentEnter",
  "FishTips_OnAddonCompartmentLeave",
}

-- WoW API surface we read. These don't exist outside the game client, so only
-- syntax/lint checks are meaningful locally (see CONTRIBUTING.md).
read_globals = {
  "CreateFrame", "UIParent", "Minimap", "WorldFrame",
  "GetTime", "time", "GetCursorPosition", "InCombatLockdown", "C_Timer",
  "SetOverrideBindingClick", "SetOverrideBindingSpell", "ClearOverrideBindings",
  "GetBindingKey", "IsMouseButtonDown",
  "GetRealZoneText", "GetSubZoneText", "UnitName", "GetNormalizedRealmName",
  -- Which game is running: WOW_PROJECT_CAMELOT is WoW: Forever's value for the ID, and is
  -- defined on that client only.
  "WOW_PROJECT_ID", "WOW_PROJECT_CAMELOT",
  "UnitGUID",  -- the player's own, as proof that a first-name-only entry is this character's
  "C_Map", "C_AddOns", "C_Spell",
  "GetNumLootItems", "GetLootSlotLink", "GetLootSlotInfo", "LootSlot", "IsFishingLoot",
  -- Deliberately NOT listed: the legacy item/currency/sound globals 12.1.5 removed from the
  -- Blizzard_Deprecated* shims (GetItemInfo, GetItemInfoInstant, GetItemIcon, ...), nor the
  -- legacy spell global GetSpellInfo (gone with the 11.x spell shims; C_Spell.GetSpellName
  -- is the only resolver) -- so lint fails on any reintroduction, in UI.lua too (which the
  -- test suite never loads).
  "C_Item", "HandleModifiedItemClick",  -- catch-list row icons + shift-click chat linking
  "PlaySound", "SOUNDKIT",  -- rare-catch alert sound (UI.lua)
  "ITEM_QUALITY_COLORS", "STANDARD_TEXT_FONT", "UNKNOWN",
  "Settings", "GameTooltip", "StaticPopup_Show", "YES", "NO",
  "AddonCompartmentFrame",  -- tooltip anchor fallback for the compartment entry
  "CreateSettingsListSectionHeaderInitializer", "MinimalSliderWithSteppersMixin",
  "Auctionator",  -- Auctionator's public v1 API, present only if installed
  "GetLocale",  -- the client's language (Locale.lua picks which locale is shown)
  "issecretvalue",  -- Score.lua: a journal text the client won't hand out is skipped
  "C_SkillInfo",  -- Skill.lua: the Fishing skill line's rank, bonus and cap
  "GetInventoryItemID", "C_PaperDollInfo",  -- Skill.lua: the pole in its slot, and the lure on it
  "GetAchievementCriteriaInfo",  -- dev-only cross-check of the score total (/ft scoredebug)
}
