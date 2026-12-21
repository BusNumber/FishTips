# Contributing

Thanks for your interest! Fish & Tips is deliberately small, with a strict split between
data and presentation and a handful of design principles. Please read
[DESIGN.md](DESIGN.md) before changing behavior. It explains why the addon works the way
it does, and several "obvious simplifications" are addressed there.

## Originality policy

All contributions must be **original work**, written from public API documentation:
[warcraft.wiki.gg](https://warcraft.wiki.gg), official Blizzard developer docs, or
Blizzard's own UI source for verifying that an API exists.

Every contribution must be written from scratch against those public references.
Unvetted copying puts this project's GPLv3 licensing at risk, so PRs that don't appear
to be original work will be declined.

## Dev setup

1. Clone the repo anywhere and symlink it into your AddOns directory:

   ```
   …/World of Warcraft/_retail_/Interface/AddOns/FishTips → <your clone>
   ```

   The folder (or symlink) name must be exactly **`FishTips`**, matching the `.toc` base
   name. WoW: Forever's folder is `_forever_/Interface/AddOns`; link the clone there as
   well to test in that game.
2. Turn on Lua error display in-game: `/console scriptErrors 1`.
3. After editing files, `/reload` picks up the changes.

A few dev-only commands help you work without fishing for an hour.

| Command | What it does |
|---|---|
| `/ft demo on\|off` | Fills the stats window with a sample dataset. It never writes to the catch history. The sample fish use real Midnight item IDs, so with Auctionator installed the price overlay shows live prices in demo mode too. |
| `/ft castdebug` | Prints the live cast state (mode, the resolved Fishing spell name, the bound keys) and, while on, logs when the double-click arms. Tells a trigger that didn't fire from a cast that didn't cast. |
| `/ft alerttest` | Plays the alert sound and prints both chat-line shapes without fishing, then does the same for a lure reminder, which has a sound of its own. It previews delivery only, so it ignores the alert settings. |
| `/ft alertall` | Makes every recorded catch alert through the real loot pipeline. In memory only: it clears at logout or `/reload`. It lowers the quality threshold but doesn't bypass the **Alert on rare catches** checkbox. |
| `/ft locale <code>` | Shows the addon in another registered language after a `/reload`, whatever the client's language. `/ft locale default` returns to the normal order, and bare `/ft locale` lists what is registered. |
| `/ft scoredebug` | Prints what the Fishing Journal's text says for every scoring fish and for the total, with color codes visible, next to what the addon read from it. While on, it also logs the events that make it re-read a fish. The first thing to look at when a rank or score seems wrong. Retail only: WoW: Forever has no Anglin' Score, and the command doesn't exist there. |

## Code conventions

- The Lua files share the addon's private table through `local addonName, ns = ...`.
- Keep data and presentation apart. New data sources and game-state logic go in the
  data layer (`Core.lua`, `Score.lua`, `Skill.lua`) behind its seams; `UI.lua` reads only through
  those seams.
- Binding code stays in `Casting.lua`, to contain taint.
- One codebase runs in Retail and in WoW: Forever. A difference between the two is a
  guarded branch in the existing files, never a second copy of anything. Only `Core.lua`
  knows which game it is; the other files read what it exports about the game
  (`ns.HAS_ANGLIN_SCORE`, `ns.PRICE_DETAIL`). A function that exists in only one of the
  games is checked for before it is called; one that both have is called plainly.
- Display text never goes inline. Every string the addon shows is a key in
  `Locales/enUS.lua`, read as `L.KEY` and never as `L[expr]` (the test suite checks keys
  by scanning the source).
- A count with its noun goes through `ns.Plural(n, L.X_ONE, L.X_MANY)`, and grouped
  digits through `ns.FormatNumber(n)`.
- Slash tokens and usage lines, dev-only output, texture paths and the "Fish & Tips"
  name stay as plain literals.
- Nothing written to SavedVariables may depend on the text language.
- Explain a non-obvious line where it is, in a comment. DESIGN.md is for decisions that
  span the code.

## Checks and tests

WoW's globals don't exist outside the game, so local checks are a syntax pass, lint, and
a stubbed test suite:

```
luajit -bl <file> /dev/null     # syntax (LuaJIT speaks Lua 5.1, WoW's dialect)
luacheck .                      # lint; .luacheckrc knows the WoW globals
luajit tests/run_tests.lua      # the test suite
```

CI runs all three on every push and pull request.

The suite loads every file the TOC lists except `UI.lua` (it reads the list from the
TOC) against small WoW API stubs in `tests/wow_stubs.lua`,
then drives real game events through the addon's own handlers. Each test boots a fresh
addon world: Retail by default, WoW: Forever when its setup hook calls `stubs.forever()`
(the suite's `loadForever` helper does that and enters the world). The Retail world
loads spell text the way patch 12.1.7 does, and `stubs.retail122()` switches it to
12.2.0's. It asserts the invariants
DESIGN.md promises: the Warband total is the sum of the characters, each loot window is
recorded once, the junk filter agrees across every seam, the session rules, the alert
gates, the pricing math, how the Fishing Journal's text is read, the lure on the pole,
when the double-click arms, and the string table.

`UI.lua` is not loaded: rendering can't be stubbed in a meaningful way, so anything
about the window is checked in the game. `Casting.lua` is loaded against stubs that
only record what it asks the game to bind. They prove its timing and its guards.
Whether a binding really casts, and that nothing taints it, is checked in the game.

- **Changing behavior outside `UI.lua`? Add a test.** If both games share the behavior,
  add one in a WoW: Forever world too, next to the Retail behavior it must leave alone.
- **Adding display text? Add a key to `Locales/enUS.lua`.** The suite fails until the
  code reads the key, and a key nothing reads fails too.
- **Using a WoW global?** Lint fails on any that isn't whitelisted in `.luacheckrc`.

## Adding a translation

Every displayed string already comes from one table, so a translation needs no 
   code changes:

1. Copy `Locales/enUS.lua` to `Locales/xxXX.lua`, where `xxXX` is the client's locale
   code (`deDE`, `frFR`, `ruRU`, `zhCN`, …), and change the one line that names the
   language:

   ```lua
   local L = ns.NewLocale("xxXX")
   ```

   One file can serve two clients: `ns.NewLocale("esES", "esMX")`.
2. Translate the values; never rename a key. Lines you leave out simply stay English, so
   a partial translation is fine.
3. Keep every placeholder (`%s`, `%d`, `%.2f`). To reorder them, use the positional form
   (`%2$d … %1$s`; the numbers are the English order). A literal percent sign is `%%`.
   Where a count needs proper plural forms, the game's own escape works inside a value:
   `%d |4cast:casts;`.
4. Save as UTF-8 without a BOM, one string per line.
5. Add `Locales\xxXX.lua` to `FishTips.toc`, on the line after `Locales\enUS.lua`. The
   AddOns-list text can be translated there too, with `## Title-xxXX:` and
   `## Notes-xxXX:` lines.
6. Run `luajit tests/run_tests.lua`. It picks the new file up from the TOC and checks
   that it only uses existing keys and keeps their placeholders.
7. Try it in the game after a full client restart. On a client in that language it shows
   automatically; on any other, use `/ft locale xxXX` and `/reload`.

Not translated, on purpose: the addon's name, the `/ft` command with its sub-command
words and usage lines, and item names, zone names and catch-rank words, which are the
game's own text.

## When a patch adds fish

Catch ranks rely on one small table at the top of `Score.lua`: item ID to the spell that
is the fish's Fishing Journal entry. A fish missing from it shows no rank and breaks
nothing, so after a content patch that adds fish, check the table against the game's
data files (a DB2 browser such as [wago.tools](https://wago.tools/db2) shows them):

1. Filter the `Spell` table's description for `Catch Rank`. Each row is one scoring
   fish's journal entry, and its ID is the spell ID.
2. The entry is named after its fish, and the row has the name (`Name_lang`). Data
   older than patch 12.2.0 keeps it in the `SpellName` table instead, under the same ID.
3. Find the item with exactly that name in `ItemSparse`. Its ID is the item ID.
4. Add any pair the table lacks, with the fish's name as the comment, and update the
   count the suite expects.

In the game, `/ft scoredebug` shows each fish's text and what was read from it.

A new expansion also brings a new Fishing skill line on Retail. The line the window
reads is one number at the top of `Core.lua` (`ns.FISHING_SKILL_LINE`), next to the rank
WoW: Forever's skill ends at. The `SkillLine` table lists the lines: the one to read is
the newest whose parent is line 356. In the game, this prints what a line reports:

```
/run local s=C_SkillInfo.GetSkillLineInfoByID(2911)print(s and s.name,s and s.rank,s and s.modifier,s and s.maxRank)
```

## Docs to update with your change

- **A behavior or a design decision changed:** update [DESIGN.md](DESIGN.md). Describe
  the design as it is now; history belongs in the commit message.
- **Players can see the change:** update [README.md](README.md) and
  [MARKETING_README.md](MARKETING_README.md) (the store-listing text), and add a
  [CHANGELOG.md](CHANGELOG.md) entry in plain player language.
- **A new dev-only command:** add it to the table above.

## In-game smoke pass

The addon can only be truly verified in the game. Before submitting, run the lines that
touch what you changed, with script errors on, and say in the PR what you checked.

- [ ] **Loads clean.** No Lua errors at login. `/ft` and the addon-compartment entry
      toggle the stats window; right-clicking the entry opens the options.
- [ ] **Casting off** (the default) changes nothing: hover outline, mouselook, character
      turning and right-click interact all behave as without the addon.
- [ ] **Casting on.** The keybind casts. A double right-click over water casts, while a
      single right-click still interacts and mouselooks, and a double right-click on a
      bag or another window does nothing. No "action blocked" errors, in or out of
      combat, or after `/reload`.
- [ ] **A catch.** Clicking the bobber loots everything and records each item once,
      under the right zone and subzone.
- [ ] **Other loot is left alone.** Killing a mob or opening a chest, even right after
      fishing, is neither auto-looted nor counted.
- [ ] **Auto-loot off** still tracks the catch and loots nothing. With the game's own
      auto-loot on, a catch is recorded once and looted once.
- [ ] **Views.** Session and Lifetime show the right numbers, and the footer follows the
      view (no rate or minutes in Lifetime). **New session** asks before it resets.
- [ ] **`/reload` while fishing.** Lifetime totals survive and the session resumes, with
      no jump in the minutes.
- [ ] **A session ends itself.** After a break longer than the timeout, the next cast
      starts a fresh session and one chat line summarizes the old one.
- [ ] **The window's manners.** It opens when you start fishing, tucks itself away a few
      minutes after you stop, and leaves alone a window you opened or touched. Closed
      while fishing, it stays closed until your next break.
- [ ] **The catch list.** Hover shows the item tooltip, shift-click links it in chat,
      the wheel scrolls a long list, and dragging from a row moves the window.
- [ ] **Options.** The panel renders, every control takes effect without a `/reload`,
      nested controls gray out with their parent, the two Auctionator options gray out
      without it, and **Defaults** resets everything.
- [ ] **Alerts.** `/ft alerttest` plays both sounds and prints their lines. A real
      rare-or-better catch plays one sound per loot window.
- [ ] **With and without Auctionator.** Prices and gold per hour appear only with it
      installed, in the Session view. Without it there are no errors.
- [ ] **Anglin' Score.** A fish with a catch rank shows it with its score, the Warband
      total sits above the footer, and with **Show Anglin' Score** off none of it shows.
- [ ] **Fishing skill.** The line under the location matches the game's own skill
      display, shows a lure's minutes and says when it runs out, and gains the
      up arrow after a skill-up. **Show fishing skill** on **Disabled** leaves the
      one-line location box.
- [ ] **WoW: Forever.** Run the pass on that client too, with a fishing pole equipped
      and without the Anglin' Score line. The character list shows first names and ends
      with **Account**, prices read in silver and copper, and the options have no
      Anglin' Score section.

If you have two characters with catches, also check that the Warband total equals their
sum.
