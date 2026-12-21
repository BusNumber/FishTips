# Changelog

All notable changes to Fish & Tips are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.9.1] - 2026-12-20

Compatibility release for patch 12.2.0 and WoW: Forever patch 1.60.2.

## [1.9.0] - 2026-12-08

### Added

- **Lure timer and reminders.** The fishing skill line now shows how many minutes your
  lure has left, with reminders when it runs out, or when you start or resume fishing
  without one.
- **Sort by value.** With Auctionator, the session's catch list can be ordered by what
  each stack is worth, so the fish that earn the most sit on top. Turn on **Sort catches
  by value** in settings, or use `/ft valuesort on`.
- New options are marked **NEW** in the addon's settings after an update, so you can
  spot what was added.

### Fixed

- Fixed an issue where fishing in Voidstorm's Oceanic Vortexes didn't count casts or
  session time, so fish per hour and gold per hour stayed empty.
- Fixed an issue where double-right-clicking on game UI elements would trigger fishing.
- The options that require Auctionator are now grayed out when it isn't installed.

## [1.8.0] - 2026-12-01

### Added

- Support for **WoW: Forever**.
- **Anglin' Score and catch ranks.** Every fish with a catch rank now shows its rank and
  Anglin' Score right in the catch list, together with your Warband's total toward the
  Briny Best, so you can see where you stand without opening the Fishing Journal. You can
  always turn it off in the addon's settings or by typing `/ft score off`.
- When a catch lifts a fish to a higher catch rank, a chat line tells you its new rank
  and score. Want a sound, too? Turn it on in settings or type `/ft alerts rank on`.
- **Your fishing skill in the window.** The stats window now shows your fishing skill
  with the bonus from your lure and gear, so you can tell the moment a lure runs out,
  and how many points you've gained this session. The line hides itself once your skill
  is maxed. To keep it for the bonus, or to turn it off, use **Show fishing skill** in
  settings or type `/ft skill always`.

## [1.7.1] - 2026-11-01

Compatibility release for patch 12.1.7.

## [1.7.0] - 2026-10-21

### Changed

- **Improved double-right-click casting mechanics.** The one-shot cast binding behind the
  double-click is now released the moment your cast goes out, and the instant combat
  begins. An unexpected fight or a mob jumping you mid-cast can no longer tie up the right
  mouse button until the fight ends.

## [1.6.2] - 2026-10-12

Compatibility release for patch 12.1.5.

## [1.6.1] - 2026-10-04

### Changed

- Localization groundwork.

## [1.6.0] - 2026-08-31

### Added

- **Gold per hour.** With Auctionator installed, the footer and compact strip now show
  your session's gold-per-hour rate next to the running total: `1,234 🪙 (4,936 🪙/hr)`.
  The rate runs on the same pausing timer as fish/hour. The session-end chat summary also 
  prints the closing session's value.
- **High-value catch alerts.** A new **Alert on high-value catches** option (off by
  default; requires Auctionator): any catch whose per-fish auction value meets your gold
  threshold gets the alert fanfare and a chat line stating its value, because the 
  best-selling fish aren't always rare-quality.

### Fixed

- **The footer now shows the view you're looking at.** In the Lifetime view the footer
  stat bar used to show the current session's numbers; it now shows lifetime casts and
  catches correctly.

## [1.5.0] - 2026-08-19

### Added

- **Junk sorts below real catches.** With junk shown, gray catches now group at the
  bottom of the catch list, so the fish you care about stay on top. You can revert to
  the old behavior in settings.

## [1.4.1] - 2026-08-12

Compatibility release for patch 12.1.0.

## [1.4.0] - 2026-08-09

### Added

- **Rare-catch alerts.** Catching something **rare or better** now plays a short fanfare
  and drops the item link in chat, so a great catch never slips by while you're looking
  elsewhere. One sound per catch window even when several land at once. Raise the bar to
  epic-only with the **Alert threshold** option, or turn it all off with **Alert on rare
  catches** / `/ft alerts off`.
- **"New!" first-catch marker.** The first time you ever catch a fish, its row in the
  session list wears a quiet **New!** tag — no sound, no pop-up. (Right after installing,
  everything you catch is new to the tracker, so expect a burst of tags on day one.)

## [1.3.0] - 2026-07-23

### Added

- Every fish shows its **item icon**, hovering a row shows the **item tooltip**, 
  and **shift-click** links the catch in chat, just like any other item list in the game. 
  You can also disable icons in settings (or `/ft icons off`).
- You can now use the **mouse wheel** (anywhere over the window) to scroll through the
  entire list of every fish you've caught.

### Fixed

- Closing the stats window while fishing no longer fights auto-open: it now stays closed
  until your next fishing break, then auto-opens as usual on your next outing. A one-time
  chat hint explains how to reopen it sooner (`/ft` or the minimap addon drawer).

## [1.2.0] - 2026-07-14

### Added

- **Auto-start new sessions.** A new **Start a new session** option picks when your 
  next cast begins a fresh session: **after inactivity** (30 minutes by default, adjustable),
  **when the zone changes**, **both together** (so an AFK break at the same spot keeps 
  your session), or **manually only**. A finished session stays on screen until you actually 
  fish again, and ends with a one-line summary of its tally in chat.
- **The fish/hour timer now pauses when you stop fishing.** Breaks between casts count
  toward the session timer only up to a grace period (5 minutes, adjustable), so going
  AFK no longer craters your rate, while flying around hunting the next pool still
  counts. Turn **Pause session when not fishing** off for the old behavior. The clock 
  now also starts at your first cast instead of at login.
- **The session catch list now shows your whole outing.** Hop between pools across zones —
  every catch of the session stays in the Session view's list, merged per fish, instead of
  only what you caught at your current spot. (The Lifetime view still shows the current
  location's history.)
- **Sessions survive `/reload`.** A quick reload no longer wipes your session counts and
  timer; a long break is treated by the same session rules as any other break.
- **The auto-opened window now hides automatically.** If the stats window (or compact
  strip) auto-opened when you started fishing, it tucks itself away a few minutes after you
  stop — and returns on your next cast. A window you opened yourself stays until you close.
  Toggle with **Auto-hide stats window** (it lives under the pause option above — no
  pause, no auto-hide).
- **Fish & Tips now lives in the minimap's addon compartment.** Left-click the entry for
  the stats window, right-click for options.

## [1.1.0] - 2026-07-12

### Added

- **Version-rollback safeguard** — if your saved data was written by a newer version of the
  addon, Fish & Tips now warns and runs the session without saving instead of risking your
  catch history.
- Each catch location now also records its **map ID** alongside the zone name, laying the
  groundwork for keeping your history intact across game-language changes.

### Changed

- **Catches are now recorded the moment loot becomes available** (before the loot window
  even shows), with a once-per-window guard — so counts stay exact alongside fast-loot
  addons and across loot-window quirks. When the game's own auto-loot is doing the
  looting, Fish & Tips records without double-requesting the loot. Fishing loot is now
  identified by the game's own check first, with the timing heuristic as fallback.
- **The stats window no longer rebuilds itself from scratch on every update.** It now
  reuses its widgets, repaints at most once per frame, and skips repainting surfaces that
  aren't visible — long fishing sessions no longer accumulate UI memory.

### Fixed

- The compact strip showed zeros when the Lifetime scope selector pointed away from the
  current character — it now always shows the live session.
- On non-English game clients, an unlucky early spell lookup could leave the addon stuck
  with the English spell name "Fishing" — weakening fishing detection for the rest of the
  session, and leaving the cast mis-bound until it re-applied. Casting and detection now
  share one resolver that keeps retrying until a real lookup succeeds.

## [1.0.0] - 2026-06-26

Initial public release. For **Midnight, patch 12.0.7** (retail).

### Added

- **Per-location catch tracking** — every fish logged by zone + subzone, with current-session
  and lifetime totals, per character plus an account-wide (Warband) rollup.
- **Fishing-only auto-loot** — when a loot window opens while fishing, Fish & Tips loots the
  whole catch for you; mob and chest loot is left untouched. Because the addon does the looting,
  the recorded counts stay exact. Toggle in options or with `/ft autoloot on|off`.
- **Cast Fishing** by keybind, the classic **double-right-click** click-the-water cast, both, or
  off (the default) — chosen in options or with `/ft cast off|doubleclick|key|both`, with an
  adjustable double-click delay.
- **Auto-open** the stats window (full or compact) when fishing starts.
- **Optional Auctionator price overlay** — with Auctionator installed, the Session view shows
  each catch's auction value and a running session total. Toggle with `/ft auc on|off`.
- **Hide gray junk** from the stats and totals — the **Include junk items** option 
  or `/ft junk on|off`.
- **Movable stats window** with a Session/Lifetime toggle and a character/Warband scope selector,
  and a **compact strip**.

[1.9.1]: https://github.com/BusNumber/FishTips/releases/tag/v1.9.1
[1.9.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.9.0
[1.8.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.8.0
[1.7.1]: https://github.com/BusNumber/FishTips/releases/tag/v1.7.1
[1.7.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.7.0
[1.6.2]: https://github.com/BusNumber/FishTips/releases/tag/v1.6.2
[1.6.1]: https://github.com/BusNumber/FishTips/releases/tag/v1.6.1
[1.6.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.6.0
[1.5.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.5.0
[1.4.1]: https://github.com/BusNumber/FishTips/releases/tag/v1.4.1
[1.4.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.4.0
[1.3.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.3.0
[1.2.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.2.0
[1.1.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.1.0
[1.0.0]: https://github.com/BusNumber/FishTips/releases/tag/v1.0.0
