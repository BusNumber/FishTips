# Fish & Tips — Design Notes

This document explains what Fish & Tips does and why, how the code is organized, and the
WoW API facts the implementation is built around. Read it before changing behavior:
several "obvious simplifications" are addressed here. Setup, tests and the in-game smoke
pass are in [CONTRIBUTING.md](CONTRIBUTING.md).

Fish & Tips runs in Retail (currently Midnight, 12.x) and in WoW: Forever.
[Game versions](#game-versions) lists what differs in Forever.

## Why this addon exists

The historic retail catch-trackers have gone unmaintained on Midnight. The fishing addons
that remain are casting quality-of-life tools: they make casting one button, but they
don't track *what* you catch or *where*. And none of them does fishing-only auto-loot
well on modern retail.

Fish & Tips fills that gap: a maintained **per-location catch tracker** with an
**integrated fishing-only auto-loot**, plus the classic **double-right-click cast** for
players who prefer clicking the water over soft-targeting.

## The facts everything rests on

- **There is no bite or splash event.** The game never tells an addon that the bobber
  splashed, so Fish & Tips never tries to detect it. The player clicks the bobber, and
  the addon reacts only to what a successful catch produces: the loot window. (Anything
  that claims to detect the splash is doing out-of-game audio detection, which is against
  the Terms of Service.)
- **A catch is a loot event.** Looting a fished bobber fires the standard loot events
  with readable loot slots. That is both the catch signal and the data source.
- **Protected actions need a hardware event.** Casting, using items and equipping gear
  are protected. An addon can trigger them only from the player's own click or keypress,
  through Blizzard's secure mechanisms, never on a timer. This is why the cast is a
  double-click and not an automatic loop, and why there is no "AFK fishing" here.
- **Looting is the exception that makes auto-loot possible.** `LootSlot()` is not a
  protected action: it can be called from the ordinary loot-event handler, because the
  bobber click that opened the window is the hardware event. It still can't run on a
  timer, since there is no loot window without the player's click.

## Game versions

Everything in this document holds in both games. Forever differs as follows; each
difference is stated here once, and the sections below point back instead of repeating
it.

- **Characters have a first name and a surname, and no realm.** The character selector
  shows the first name, the way it drops the realm in Retail. Two characters sharing a
  first name read the same there, while their histories stay apart.
- **A surname can be missing.** Some regions have none. Such a character is tracked
  under its first name. If a later login reports a surname, that history moves to the
  full name, but only on proof that it is the same character (see
  [Saved data](#saved-data)). Without proof the two stay separate: a history merged by
  mistake could not be taken apart again, while a split one still adds up in the total.
- **The all-characters rollup is called Account.** Forever has no Warbands. It sums
  every character, whatever its ruleset: a catch is history, not an item that would
  have to be reachable.
- **There is no Anglin' Score.** The fish that carry one, and their Fishing Journal
  entries, don't exist there. Nothing is read, the two score options are not shown, and
  `/ft score` and `/ft alerts rank` are not commands. The stored settings are left as
  they are, since nothing reads them.
- **Prices go down to the copper.** A fish there sells for silver, and a figure floored
  to whole gold would read zero on nearly every row. A denomination that is zero is
  left out, as in the game's own money text.
- **A fishing pole has to be equipped to cast.** That is the game's rule, and the game
  says so when a cast fails for it. The addon doesn't equip one.
- **The pole is a weapon.** It goes in the main hand, where Retail has a slot for the
  fishing tool alone. That slot is where each game's lure is read, and in Forever the
  item there is first checked for being a pole (see [Lures](#lures)).
- **Fishing is one skill, capped by training.** Retail keeps a Fishing skill for each
  expansion, and the window shows the current one's. Forever has a single skill whose
  cap is the tier trained so far (75 at first), in a range that ends at 300. So the
  skill counts as maxed there at the end of the range, not at the cap: at 75 of 75 a
  trainer raises it, and the line stays (see [Fishing skill](#fishing-skill)).

Considered and rejected:

- **A separate Forever edition.** The two games share every rule but the differences
  above, and two copies of the tracking and session code is how they would start to
  disagree.
- **Marking the saved data with the game that wrote it.** Each game keeps its own saved
  data, in its own game folder, and their character keys can't be confused: a Retail
  key always has a hyphen and a Forever key never does. A file copied across by hand
  adds characters to the list. It corrupts nothing, and those catches are still the
  player's history.
- **Moving a first-name history on the name alone.** "Bob" and "Bob Smith" can be two
  characters.

## Design principles

These hold across every feature. A change that breaks one needs a reason written here.

- **The player's experience comes first.** When a trade-off pits implementation
  convenience, purity or brevity against how the addon feels to use, the experience
  wins. In practice:
  - Nothing vanishes or resets while the player is looking at it.
  - The UI never lies. A control is grayed out only when it truly has no effect, and a
    number is shown only when it is real.
  - Behavior is configurable where playstyles genuinely differ.
  - Defaults are right for most players out of the box.
- **Nothing happens without the player's own input.** Their keypress casts, their bobber
  click loots. No timer drives a gameplay action.
- **Data and presentation are separate.** `Core.lua` owns the saved data and the game
  logic and exposes read-only `ns.Get*` seams. `UI.lua` renders only from those. New
  data sources go in the data layer, never in the UI.
- **Filtering and ordering happen at display time, in one place.** The junk filter, the
  junk-last sort and the order by value live in the data layer's read seams, not in the
  write path and not in the UI. The list and every total therefore always agree, and turning a filter off
  restores everything it hid.
- **Catch history is real user data.** There is no way to re-derive how many fish
  someone caught in a zone last month, so a schema change migrates the history and never
  resets it. The live-session snapshot is the opposite: disposable.
- **Settings are additive and account-wide.** A new setting is filled with its default
  when absent (an `== nil` check, never a falsy one, so a saved `false` survives) and
  sanitized on load. Adding a setting never bumps the DB version.
- **Prices are never stored.** They are read live from Auctionator, so there is nothing
  to persist, version or migrate.
- **Scores are never stored either.** Anglin' Scores and catch ranks are read live from
  the game, which already keeps them for the whole Warband.
- **Only display text is localized.** Nothing written to SavedVariables depends on the
  text language.
- **Decisions are judged lazily.** A session boundary is evaluated at the next cast, not
  by a running timer or a zone event. The session pause is the one timer a decision
  waits for. The only other timer repaints a lure's minutes while the window is open.
- **Binding code is isolated.** Everything that touches secure bindings lives in
  `Casting.lua`, away from the data logic, to contain taint.
- **One codebase for every supported game.** A difference between Retail and Forever is
  a guarded branch inside the existing files, never a second copy of anything. Only the
  data layer knows which game it is; the other files ask it what this game has (see
  [Game versions](#game-versions)).

## Features

### Casting

The `castMode` setting picks how you cast: **double-right-click** (the classic
click-the-water style), a **keybind**, **both**, or **off** (the default). `castDelay`
(default 0.3s) is the double-click window.

Casting is a protected action, so it is always driven by a real hardware event through
the secure binding system, casting Fishing by name: the player's own key, or a brief
right-button override armed by the second of two quick right-clicks. Only clicks on the
world count: a right-click on a bag, a unit frame or any other window is not half of a
double-click. There is deliberately no frame over the world, because that breaks hover
and mouselook. The
mechanics, and the approaches that don't work, are in
[Casting mechanics](#casting-mechanics).

### Catch tracking and the stats window

Every catch is logged by **zone and subzone**, with **current-session** and **lifetime**
totals, **per character** plus an account-wide rollup shown as **Warband**. Casts are
counted too, which gives a fish-per-hour rate.

The stats window is movable and has a compact strip form. It opens from `/ft`, from the
minimap's addon compartment (the default access path), or from an opt-in minimap button
(`showMinimap`, default off).

**Views.** The window has a Session / Lifetime toggle. The character / Warband selector
appears only in Lifetime, because a session is inherently the current character. The
**New session** button appears only in Session and asks for confirmation first, to guard
against an accidental wipe. The Lifetime view also shows a chart of the top zones.

**What the list covers.** Session lists the whole session, merged across locations, so a
pool-hunter's list doesn't empty out when they fly to the next pool. Lifetime filters to
the current zone and subzone, which a location header names.

**Rows.** Each catch is a real item row: an item icon (`listIcons`, default on), the
rarity-colored name, a thin frequency bar, the count, and the count's share of the list.
Gray junk is dimmed, name and icon, so it visibly recedes. Hovering a row shows the item
tooltip and shift-click links the item in chat. Rows with no stored link (older records,
demo data) fall back to a by-ID tooltip and skip the chat link. The tooltip and linking
have no setting: they have no visual footprint until used.

**Scrolling.** The list shows six rows and scrolls. The mouse wheel works anywhere over
the window, and the "+N more" line is a live control: a click pages down, and at the end
it becomes "Back to top". The scroll position is transient. It resets when the list
itself is replaced (view, scope or location change), clamps when the list shrinks, and
is never saved. Auto-hide never resets it, so a window that hid itself comes back where
the player left off. Bars and share percentages are relative to the whole list, not the
visible slice.

**Footer.** The footer shows the current view's totals. In Session that is casts,
catches, fish per hour and minutes fished, plus the price overlay's block. In Lifetime
it is casts and catches only: there is no lifetime clock, so a lifetime rate or minutes
would be fabricated, and they are simply not shown.

**Junk.** `includeJunk` (default on) decides whether gray catches appear at all. With it
off they are dropped from the list and from every total (footer, rate, top zones), but
they are still recorded, so turning it back on restores the history. Junk is quality 0;
an item with no recorded quality counts as non-junk.

With junk shown, `sortJunkLast` (default on) groups gray catches below every other row.
Within each group the rows run by count, largest first, or by value where the price
overlay's sort is on (see [Auctionator price overlay](#auctionator-price-overlay)).
Grays are often the most numerous and would
otherwise crowd real fish out of the six-row view. Its checkbox is nested under
**Include junk items** and grays out with it, which is a truthful gray-out: with junk
hidden there is nothing to order.

### Fishing-only auto-loot

Tracking and auto-loot are the same mechanism. When fishing loot becomes available, one
handler reads every slot, recording each catch, and then loots it.

Because the addon reads at the earliest moment an addon can see the loot, and does the
looting itself, **the recorded counts stay exact** whenever Fish & Tips or the game's
own auto-loot grabs the catch. This sidesteps the classic catch-tracker bug where a
separate fast-loot addon took the fish before it could be counted. Against a third-party
fast-looter racing the same event, recording is best-effort.

- Each loot window is processed once, and the window repaints once per loot window, not
  once per fish.
- When the game's native auto-loot is doing the looting, Fish & Tips records and skips
  its own looting pass.
- Mob, chest and gathering loot is never touched.
- `autoLoot` (default on) is read live on each catch. With it off, the addon still reads
  the slots to record the catch and loots nothing.
- There is no auto-confirm for bind-on-pickup dialogs. Fished loot isn't bind-on-pickup,
  so the rare dialog is left to the player.

The events and gates involved are in [Loot events](#loot-events).

### Auctionator price overlay

A display-only overlay for people who fish to sell. `auctionatorPrices` is on by
default, and the overlay renders only when Auctionator is installed. It shows, for the
**current session only**:

- next to each fish, the value of that stack in parentheses: `count × unit price`, shown
  as `N 🪙`, or `? 🪙` when Auctionator has no data for the item;
- in the footer and the compact strip, a right-aligned session total with gold per hour:
  `total 🪙 (rate 🪙/hr)`.

Decisions:

- Prices are floored to whole gold. (Forever shows them to the copper; see
  [Game versions](#game-versions).)
- The rate is session value over active time, the same clock as fish per hour, so a
  break doesn't decay it. Before the first cast the parenthetical isn't shown: there is
  no rate yet.
- When a session ends itself, its chat summary includes the session's value (`~Ng`) if
  it floors to at least 1g. The figure is never derived from demo data.
- Lifetime shows no prices, because lifetime price data goes stale.
- A gray hidden by `includeJunk` is excluded from the total too, so the number matches
  the visible list.
- Without Auctionator the checkbox is grayed out, and its tooltip states the
  requirement. [Options panel](#options-panel) says how.

**Sort by value** (`sortByValue`, default off) orders the Session list by what each
stack is worth, the number in its parentheses, for a player who fishes to sell and
wants the earners on top.

- **It follows the overlay.** The order applies only while the prices show. Ordered by
  a number that isn't on screen, the list would only look shuffled. So its checkbox is
  nested under **Show Auctionator prices** and grays out with it, and without
  Auctionator.
- **Session only,** like the prices themselves.
- **A row with no price comes after the priced ones,** and the count orders those rows
  and breaks every tie.
- **Junk-last still groups first.** A gray with a price stays below the real catches
  while that setting is on.
- **The bar, the count and the share stay catches.** In value order the bars no longer
  run from longest to shortest, but each row's bar still agrees with the numbers beside
  it.

### Sessions

A session is not login-to-logout.

**When a session ends** (`sessionEnd`, default `idle`). The next cast begins a new
session:

- `manual`: never. Only the **New session** button resets it.
- `idle`: after more than `sessionIdleMinutes` (default 30) since the last cast.
- `zone`: when the zone has changed since the last cast.
- `zoneidle`: only when both are true, so an AFK return to the same spot continues the
  session.

The boundary is judged at the next cast, so a finished session stays readable on screen
until fishing actually resumes. When a session ends itself and had catches, one chat
line summarizes it. The manual button prints nothing, because the player asked for it.

**The clock pauses** (`sessionPause` default on, `sessionGraceMinutes` default 5).
Session time is an accumulator, not a start timestamp: each gap between casts counts
only up to the grace (`activeTime += min(gap, grace)`), and the live tail since the last
cast is capped the same way, so the footer clock visibly freezes while idle. A
pool-hunter's two-minute flight between pools counts in full, because search time is
fishing time, while a dinner break adds at most the grace. Fish per hour stays honest
for both playstyles. With the pause off, the clock runs on wall time. It reads zero
before the first cast: the clock starts when fishing does, not at login.

**Sessions survive `/reload`.** The live session is stored with the saved data as a
disposable snapshot. At login it is restored and judged by the same end rules: the idle
rule right away (a week-old session doesn't greet the player), the zone rule at the next
cast (the current zone isn't reliable at login). Under `manual`, a session deliberately
survives even a logout until the button resets it.

**Auto-open** (`autoOpen`: `off`, `full`, or `collapsed` for the compact strip). When
fishing starts, the chosen surface is shown. It acts only when nothing is already up, so
it never fights a surface the player is using, and it never saves the window's
shown state, so an auto-open can't overwrite the player's own show or hide preference.

**Auto-hide** (`autoHide`, default on). When the session pauses, a surface that
auto-open showed *and the player never touched* tucks itself away, and the next cast
brings it back. What makes default-on safe:

- A window the player opened is never hidden.
- Any interaction with an auto-opened surface (a drag, a click, a scroll) makes it the
  player's, and it stays.
- A surface under the mouse is skipped. It is in use.

Auto-hide needs a pause moment, so it also requires `sessionPause`. In the options,
**Auto-hide stats window** and **Pause after** are nested under **Pause session when not
fishing** and gray out with it.

The pause is the one deliberate timer: armed when a fishing channel ends, for the rest
of the grace period, and canceled by the next cast. Its notification fires whatever the
`sessionPause` and `sessionEnd` settings are, since the checkbox only governs how
elapsed time is counted. Auto-hide checks both of its settings itself.

**A manual close wins.** Closing the window or the strip while fishing (the X, `/ft`, a
compartment or minimap click) keeps auto-open quiet until the session next pauses:
closed while fishing stays closed until you take a break, and the next outing auto-opens
as usual. Because the pause notification fires in every configuration, auto-open always
re-arms. Details:

- Reopening manually re-arms it immediately.
- It is never saved, so every login starts clear.
- Closing while idle arms nothing, since no auto-open is imminent. Neither does
  `autoOpen = off`.
- Collapsing to the strip is a switch, not a close, and auto-hide is not a close either.
- The first such close per login prints a one-line hint pointing at `/ft` and the addon
  compartment, for a player who only ever met the window through auto-open.

### Alerts and the New! marker

Fishing is played eyes-elsewhere, ears-on, and the game has no quality-based catch alert
and no "first time you caught this" banner of its own. The three parts of this feature
have different noise profiles, so they get different treatments.

**Rare-catch alert** (`catchAlerts` default on; `alertQuality` is `rare` or `epic`,
default `rare`). When a fishing loot window records a catch at or above the threshold,
the addon plays one sound and prints one chat line per item with its clickable link.

- One sound per loot window, however many slots qualified.
- It never touches the window: no forced show, no change of ownership, so it can't fight
  auto-hide or a manual close.
- Only a recorded catch can alert, so mob and chest loot never does.
- Rare catches are genuinely infrequent, which is what makes a default-on sound safe.

**The New! marker.** A fish never caught before gets a quiet **New!** tag on its
Session row. No sound, no chat line. Firsts are bursty (on a fresh install everything is
new, and every new zone brings several), and there is no API to ask "have I ever looted
this", so a silent tag makes the burst harmless. It is derived at display time, per
character: the session count equals the lifetime count. It appears in the Session view
only and has no setting.

**High-value alert** (`valueAlerts` default off; `alertValueGold` from 10 to 1000g,
default 100). Rare quality isn't the same as valuable: the best-selling fish are often
white. This is a second, independent path through the same alert:

- It triggers on the **unit** price, never the stack total, so a pile of cheap fish
  can't alert and the trigger stays predictable.
- The chat line states the stack's value. Without the number, an alert on a white fish
  would read like a bug.
- It is independent of `catchAlerts`: a seller can want value alerts alone.
- It is off by default. In a gold farm a default-on value alert would fire constantly
  and get the whole feature turned off.
- A fish that qualifies both ways appears once, with its value, and the window still
  plays one sound.
- It needs Auctionator itself, not the `auctionatorPrices` display setting. The overlay
  and the alert are separate features, so hiding the price column keeps the alert.

In the options, the threshold dropdown is nested under **Alert on rare catches** and the
gold slider under **Alert on high-value catches**. Both are real dependencies. The
high-value checkbox itself stays top-level, like the price overlay's, and like it is
grayed out without Auctionator.

### Anglin' Score and catch ranks

The game gives each of Midnight's fish a catch rank and an Anglin' Score, shared by the
Warband, and shows them only inside the Fishing Journal. It announces nothing when a
catch improves one. `anglinScore` (default on) brings both into the window, so the
journal doesn't have to be opened after every catch. (Retail only; see
[Game versions](#game-versions).)

- **On the row**, in both views: the rank, as the game's own word in the game's own rank
  color, and the score. They sit on the bar line, so the name line keeps all its room
  for names and prices. A fish at the maximum shows its rank alone.
- **In the row's tooltip:** the score out of the maximum, the rank, and how much the
  score rose this session.
- **Above the footer:** the Warband's total with a bar toward 2,500, the Briny Best
  achievement, and toward the maximum once that is reached.

Decisions:

- **Shown only on evidence.** The rank column appears when a fish in the list on screen
  has a score, and the total whenever the Warband's total is above zero. A player who
  has never caught a scoring fish sees the window exactly as it is without the feature.
  Nothing in the client says whether the score "applies" to a player, so the score
  itself is the test. A score of zero counts as none.
- **The total does not depend on the list.** It is the Warband's number, so it is there
  from the first paint of an empty session, and in zones with no scoring fish. Tied to
  the list, it would appear mid-session, with the first scoring catch.
- **When a list has a scored fish, every row's bar gets shorter**, by a fixed width, so
  the bars stay comparable with each other and don't change length as a fish ranks up
  or the list scrolls.
- **The rank comes from the game, never from the score.** A rank is its own value, and
  the thresholds between ranks are not in the client's data. For the same reason there
  is no "points to the next rank".
- **The score of a single catch is not available**, only the fish's standing score. So
  the addon shows what a catch changed, by re-reading the fish it just recorded.
- **A gain is quiet, a rank-up is announced.** The same split as New! against the
  rare-catch alert. Gains are bursty, so a fish whose score rose this session gets a
  small up arrow on its row (Session view) and nothing else. A rank-up can happen at
  most four times per fish, ever, so it prints one chat line with the new rank and
  score. A first catch starts at the lowest rank, which is not news; one that lands
  above it is.
- **The rank-up sound is opt-in** (`rankSound`, default off). It is the rare-catch
  fanfare, and a rank-up matters to fewer players than a rare catch does: played for
  everyone, it would send players looking for a rare that isn't there and teach them to
  ignore the sound. The chat line is quiet enough to be on for everyone.
- **Only a catch can be an event.** A rise counts for a fish caught since it was last
  read, and only against a value that was already known. The first read after login,
  and a text that arrives late, are never a gain and never alert.
- **The text says "score", not "record".** The game doesn't state whether a score moves
  with every catch or only with a better one.
- **It is always the Warband's.** The character selector has no effect on it.
- **A rank-up goes through the catch-alert notifier**, after the loot window, with its
  payload marked silent unless the sound is on. With the sound on, a rare fish that also
  ranks up therefore sounds twice, a moment apart.
- **Off means off.** With the setting off nothing is requested from the client, no event
  is listened to, and nothing is added to the session. **Play a sound on catch
  rank-ups** is nested under **Show Anglin' Score**: a rank-up is only known while
  scores are read.
- If the journal's text for a fish just caught can't be made sense of, one chat line per
  login asks for a report. An empty score is not that case.

### Fishing skill

The window shows the logged-in character's Fishing skill on a second line of the
location box: the skill's name, the rank, the bonus from lures and gear, and the cap, in
the form the game's own windows use (`Midnight Fishing 285 (+8) / 300`). A lure on the
fishing pole follows on the same line, with the minutes it has left (`Lure 8m`).
`fishingSkill` picks when: **Until maxed** (the default), **Always** or **Disabled**.

Decisions:

- **It sits with the location, not with the totals.** The location box is the one part
  of the window that means "you, here, now". Everything below it follows the view and
  the character selector; the skill follows neither. It is also a condition of the
  fishing, like the place, where the bottom of the window holds the results.
- **The box is the same in both views,** so switching between Session and Lifetime
  moves nothing.
- **Text, not a bar.** The part that changes from minute to minute is the bonus, which
  a bar can't show. And where the cap is a training tier, a bar would fill up and then
  fall back after a trainer visit.
- **The name is the game's own.** It needs no translation, and it says which skill this
  is. That matters on Retail, where the line is the current expansion's and older
  waters use another (see [Considered and deferred](#considered-and-deferred)).
- **Only a bonus is drawn,** in the game's green. A modifier of zero or below shows
  nothing.
- **Until maxed is the default.** At the end of the range the rank has nothing more to
  say. So a maxed player's window looks as it does without the feature, and a leveling
  player gets the line without opening the options. A lure brings the line back (see
  below), and **Always** is for a player who wants the gear bonus in view. What "maxed"
  means differs between the games; see [Game versions](#game-versions).
- **Reaching the top doesn't take the line away.** A session in which the skill rose
  keeps the line to its end, so the last point is seen landing. The next session starts
  without it.
- **Shown only on evidence.** A character who hasn't learned the skill, or whose skill
  can't be read, gets no line and the one-line box.
- **The session's gain is a quiet marker:** the rows' up arrow and the number of points,
  at the right of the line, in the Session view only. The game already prints a chat
  line for every point.
- **A point counts only after a cast.** Points come from catches, so the first read of a
  login is a baseline and never a gain, and so is a rank that settles late at login. A
  point noticed with no live session is dropped: a session starts with a cast, not
  with a skill change.
- **Disabled means off.** Nothing is asked of the client, no event is listened to, and
  nothing is added to the session.
- **The compact strip doesn't show it.** The strip holds the session's results.

The lure is part of this line, and what makes it worth having: Retail's own windows
show a lure's time nowhere, and Forever's only among the buffs.

- **It follows the skill text,** because it explains the bonus beside it. So it sits in
  the same place in both views, and the session's gain keeps the right edge.
- **Whole minutes, rounded down.** The tag never promises more time than is left. Its
  last minute reads `Lure <1m`, in amber.
- **The minutes count down while the window is open.** A paint that shows a lure asks
  for one more paint, for the moment the text is due to change. Nothing runs while the
  window is closed.
- **Two messages, because they are two things.** That a lure ran out is an event: one
  chat line the moment it happens, whether or not the session is paused. The pause is
  about the stats, and a lure doesn't pause. That there is no lure is a state: a red
  `No lure` on the line, and one chat line at a cast that starts a session or resumes
  one after a pause, which is when it can be acted on. A player who was away when the
  lure ended gets that second line at the first cast back, for the price of one cast.
- **One line per cast.** A cast that itself notices the lure ran out says that, and not
  the reminder as well.
- **Taking a lure off is not announced.** One that goes before its time was the
  player's own doing. Only the tag changes, and the reminder follows when fishing next
  resumes.
- **A lure already gone at login is old news.** Only a lure seen on the pole since the
  login or `/reload` can be said to have run out. The reminder at the next cast covers
  the rest.
- **Who is told there is none** is `lureReminders`. A permanent `No lure` and a line at
  every outing are right for a player who relies on lures, and noise for one who never
  uses them. So the default, **When I use lures**, follows the player's own habit: it
  applies when this session had a lure, or the last one did. **Always** applies
  whatever the history, and **Disabled** leaves only the countdown.
- **The habit is one session deep.** A session that ends leaves one fact on the
  character: whether it had a lure. That buys the next session the tag and one reminder
  as it starts. The reminder after a pause needs a lure in the session itself. So a
  player who tried a lure once hears of it once more, and a session without a lure ends
  the habit. Most players never open the options, and this serves the ones who rely on
  lures without asking them to.
- **The reminders have a sound of their own** (`lureSound`, default on). Fishing is
  played eyes-elsewhere, and a chat line doesn't reach that player. It is not the
  rare-catch fanfare, which would send players looking for a rare that isn't there.
  Default on is safe for the reason the tag is: only a player the reminders apply to
  can ever hear it.
- **The line shows whenever it has a lure tag to carry,** whatever the rank, and a
  session that had a lure keeps the line to its end, so the lure running out doesn't
  take the line with it.
- **With no pole in its slot, nothing is said about a lure.** It stays on the pole while
  that sits in the bags, and comes back with it.
- **It is remembered with the session,** as the time it is due to end, so a `/reload`
  changes nothing. A lure seen before the first cast is shown and not remembered: a
  session starts with a cast.
- **Both controls are nested under Show fishing skill,** and the sound grays out with
  the reminders too. The lure is part of the skill line, and **Disabled** there turns
  all of it off.
- **Only the lure is read.** A ward or another fishing buff is not an enchant on the
  pole.

## Architecture

The Lua files share one private table through the `local addonName, ns = ...` vararg and
load in this order:

| File | What it holds |
|---|---|
| `Locale.lua` | The string-table mechanism: `ns.L`, the locale registry, the choice of language, and the helpers `ns.Plural` and `ns.FormatNumber`. |
| `Locales/enUS.lua` | The base locale. It defines every string key, in English. Translations load right after it. |
| `Core.lua` | The data layer: saved data, fishing detection, the loot reader and auto-loot, zone resolution, the catch store, session rules, the Warband rollup and the pricing seams. |
| `Score.lua` | The data layer's Anglin' Score reader: the table of scoring fish, the Fishing Journal text parser, the watch on fish just caught, and the score seams. |
| `Skill.lua` | The data layer's Fishing skill reader: the skill's rank, bonus and cap, the points a session gained, the lure on the pole, and the skill seams. |
| `Casting.lua` | The cast triggers. |
| `UI.lua` | Presentation: the stats window, the compact strip, the addon-compartment handlers, the minimap button and a small theme engine. |
| `Settings.lua` | Setting defaults and sanitizing, the options panel, the slash commands. |

`Bindings.xml` declares the Cast Fishing key binding and is loaded by the client on its
own. `tests/` holds a headless suite that loads every file but `UI.lua` against stubs
(see [CONTRIBUTING.md](CONTRIBUTING.md)).

At start-up, Core's `ADDON_LOADED` handler initializes the saved data and then calls
`ns.InitSettings(db)`. Until then `ns.GetSettings()` returns nil, and callers treat nil
as default behavior.

### Data seams

`UI.lua` reads only through these. Exact signatures and payloads are documented at each
function in `Core.lua`.

| Seam | Gives |
|---|---|
| `ns.GetCurrentLocation()` | The current zone, subzone and map ID. |
| `ns.GetScopes()` | The characters with data, ending with the Warband entry. |
| `ns.GetTotals(scope, mode)` | Casts and catches. The rate and elapsed time exist for the session only. |
| `ns.GetZoneTotals(scope, mode)` | Catches per zone, for the top-zones chart. |
| `ns.GetLocationItems(scope, mode, zone, subZone)` | The catch list for one location (the Lifetime view). |
| `ns.GetSessionItems(scope)` | The whole session's catch list, merged across locations. Rows carry `isNew`. |
| `ns.GetSessionScope()`, `ns.IsSessionIdle()` | Which scope owns the live session, and whether it is paused right now. |
| `ns.PricingActive()`, `ns.GetItemPrice(id)`, `ns.GetSessionValue()`, `ns.GetSessionValueRate()` | The price overlay's data, in copper, or nil when unavailable. |
| `ns.MoneyParts(copper)` | A copper amount as the gold, silver and copper to show, zero denominations left out. |
| `ns.HasFishScore(id)`, `ns.GetFishScore(id, withGain)`, `ns.GetScoreTotal()`, `ns.ScoreTooltipLines(id)` | A fish's Anglin' Score, catch rank and session gain, the Warband total with its goal, and a row's tooltip lines. Nothing for a fish without a score, or with the setting off. |
| `ns.GetSkillLine(withGain)`, `ns.SkillLineText(sk)`, `ns.SkillLureText(sk)` | The logged-in character's Fishing skill with the session's gain and the lure on the pole, the line's text, and the lure tag with its tone. Nothing when the setting hides the line or there is no skill to read. |

The write path feeds the same store: `ns.RecordCast()` (which also judges the session
boundary, and says whether the cast began a session or resumed one after a pause),
`ns.RecordCatch(...)` and `ns.ResetSession()`.

The data layer tells the UI that something happened through four notifiers.
`RegisterRefresh` repaints what is already shown. `RegisterFishingStart` may show a
surface and `RegisterSessionPause` may hide one, which a repaint can't do.
`RegisterCatchAlert` delivers the alert payload for one loot window, for a rank-up
noticed after it, or for a lure notice, which asks for its own sound.

Contracts worth knowing:

- The Warband rollup is computed here at display time, so "account total equals the sum
  of the characters" can't be broken by a rendering path.
- The junk filter and the junk-last sort are applied inside these seams, through one
  shared sum and one shared sort, so the two lists and every total can't drift apart.
  The order by value is that same sort, asked for by the Session list alone.
- `PricingActive` is the single gate the UI checks for the overlay. `GetItemPrice`
  depends only on Auctionator being present, which is what lets a value alert price a
  catch while the overlay is hidden. The options panel asks `ns.HasAuctionator()`, that
  presence alone, to gray out the controls that need it.
- Catch rows carry no score fields. The window asks the score seams per row, as it does
  for prices, and the wording of everything it then shows (the row label, the tooltip
  lines, the rank-up chat line) is composed in `Score.lua`, where the suite can check it.
- The skill line works the same way: `Skill.lua` decides whether there is a line to
  show and words it, and the window only places it.
- Which game is running is decided once, in `Core.lua`, and never leaves that file. The
  other files read what the game has: `ns.HAS_ANGLIN_SCORE`, `ns.PRICE_DETAIL` for how
  fine a price is shown, `ns.FISHING_SKILL_LINE` with `ns.FISHING_SKILL_TOP` for which
  skill line is Fishing and where it ends, and `ns.FISHING_POLE_SLOT` with
  `ns.FISHING_POLE_IS_WEAPON` for where the pole is equipped.

### Rendering

WoW never garbage-collects frames, textures or font strings. The window body is
therefore drawn from small manual widget pools: a rebuild releases and re-acquires the
same widgets instead of creating new ones. Catch rows come from their own button pool,
the only pooled widgets with mouse handlers, so the shared pools stay mouse-inert.

Refreshes are coalesced to one per frame, and only the visible surface repaints. A
hidden surface repaints when it is shown. The window chrome (title bar, controls, the
compact strip, the minimap button) is built once.

The theme engine is a registry of palettes and body layouts applied by `ApplyTheme`. It
is locked to a single look, with no chooser, and kept for future customizable themes.

### Options panel

The panel is built with the modern Settings API, so its controls match Blizzard's own
pages and the native **Defaults** button resets every setting. It is registered once, at
the end of `ns.InitSettings`, so the settings table it is bound to is never replaced
afterward.

A control is grayed out by a predicate, and the Settings API has two ways to give it
one. Making it the child of another control also indents it under that control. That
suits a dependency between two settings, where the nesting shows what the control
depends on. A predicate of the control's own grays it out where it stands. That is how
the two controls that need Auctionator (**Show Auctionator prices**, **Alert on
high-value catches**) are grayed out without it: another addon's presence isn't a
setting to nest under. Their tooltips state the requirement, and a tooltip still shows
on a grayed-out control. Such a predicate is evaluated when the panel sets the row up,
which is enough for a fact that doesn't change while the panel is open. A nested row is
also looked at again when its parent's setting changes. One that depends on a second
setting asks for that with `AddEvaluateStateCVar`, by that setting's variable: the
lure sound follows the lure reminders that way.

An option a release adds carries the game's own NEW label, the one Blizzard's pages put
beside a setting a patch added, and so does the Fish & Tips entry in the list of
addons. The page holds some two dozen options, and a player who updates has no other
cue that more have joined them.

- **Only for a player who had the addon before.** On a first install every option is
  new, so none is marked.
- **Seen means on screen.** An option counts as seen once its row was drawn with the
  label, each option on its own. Opening the page is not enough: a new option can sit
  below the fold.
- **A label lasts the session it was seen in.** Which options are marked is decided
  once, as the panel is built, so a label can't vanish while the player is looking.
  From the next login or `/reload`, an option that was seen has none.
- **The entry in the list follows the options.** The game asks one question for both,
  so the two labels show and clear together.
- **What was seen is kept with the settings,** account-wide.
- **An option stays marked in the code until a later release adds options.** A mark
  left in place shows to nobody who has seen it, and to nobody on a first install.

The game has no call for the label. A row asks its option's own object whether it is
new (`IsNewTagShown`) and tells it once it was drawn that way (`MarkSettingAsSeen`),
and the list of addons asks every option of the page the first question. The panel
answers both on its own option objects. It calls nothing, and nothing of the game's is
changed. If a patch renames either question, the label stops showing.

Two other ways in don't fit:

- **Blizzard's own list of new settings** (`NewSettings`) is keyed by the game's
  version, so a label from it lasts until the game's next patch, whatever the player
  has seen. The Game Menu reads the same list to mark its Options button, so an addon's
  entry would mark that button for every player at every login, and would put an
  addon's value in a table the Game Menu's own code reads.
- **A hook on the row's drawing** runs for every row of every options page, the game's
  own included.

### Localization

Every word the addon displays lives in one string table, `ns.L`, whose keys are defined
by `Locales/enUS.lua`, the base locale. Only English ships today. The layer exists so
that a translation is one more file plus one TOC line, with no code changes;
[CONTRIBUTING.md](CONTRIBUTING.md) has the translator's steps.

- **Symbolic keys** (`L.OPT_AUTO_LOOT`), not English-phrase keys. Rewording the English
  never orphans a translation, one English word in two roles stays two strings
  ("Disabled" is both a cast mode and an auto-open choice), and the panel's long
  tooltips stay out of the code. The cost is that code no longer shows its own wording,
  which is what the base file's grouping comments are for.
- **Which language is shown**, in priority order: a locale set explicitly, then the game
  client's language when a translation for it is registered, then enUS. A string a
  translation leaves out falls back to English on its own. The explicit choice is the
  dev-only `/ft locale <code>`.
- **The choice needs a `/reload`, so it is saved.** The options panel's labels and the
  window's fixed buttons are built once, so a live switch would leave them in the old
  language. The choice lives in `settings.locale` (absent by default) and is applied at
  `ADDON_LOADED`, before the panel registers.
- **Locale files don't gate themselves on `GetLocale()`.** Saved settings don't exist
  yet while files load, so a file that skipped itself on the wrong client could never be
  chosen afterward. Every locale file, enUS included, registers its table with
  `ns.NewLocale("<code>")`, and `Locale.lua` picks the active one. `ns.L` is a lookup
  over that choice: the active translation, then enUS, then the key's own name.
- **Strings handed to the game at file load** (the Key Bindings label, the New-session
  prompt) are set through `ns.OnLocale`, which runs again when the active locale
  changes.
- **Nothing stored is localized.** DB keys, saved item names and links, setting values,
  the session snapshot and slash tokens are identical in every language. `Core.lua` does
  read the table, but only to print its own chat lines and to label the Warband scope.
- **Format strings, not concatenation**, wherever a word meets a value (`"+%d more"`),
  so a translation can move the number. The game's `string.format` accepts positional
  arguments (`%2$d`); stock Lua does not, so the base locale, which the headless suite
  runs, sticks to plain placeholders.
- **Counted nouns** get a singular and a plural key (`CASTS_ONE`, `CASTS_MANY`), picked
  by `n == 1` through `ns.Plural`. A language with other plural rules uses the client's
  own plural escape inside the value (`"%d |4cast:casts;"`).
- **Grouped digits** go through `ns.FormatNumber`, whose separator is itself a key, so
  number style follows the text language.
- **Deliberately not in the table:** the *Fish & Tips* name (one name in every language,
  so screenshots and bug reports stay recognizable), the `/ft` command with its
  sub-command words and usage lines, dev-only output, item and zone names and catch-rank
  words (the game's own text), texture paths, and the punctuation that glues segments
  together. The reset
  prompt's buttons are Blizzard's own `YES` and `NO`.
- **A missing key reads back as its own name**, so a typo shows as visible ALL_CAPS text
  instead of throwing inside a render. The suite is what keeps typos out: every key the
  code reads must be defined, and every defined key must be read.
- **No dynamic lookups.** Code reads the table only as `L.KEY`, never `L[expr]`, so the
  key check can be a plain scan of the source. That scan is also what covers `UI.lua`,
  which the headless suite can't load.
- The TOC's own text localizes separately, through `## Title-xxXX` and `## Notes-xxXX`.

## Saved data

```
FishTipsDB = {
  version = 1,
  addonVersion = "<TOC version string>",        -- write-only diagnostic, never read
  settings = { ... },                           -- account-wide: behavior + display
  chars = {
    ["Name-NormalizedRealm"] = {        -- in Forever "First Surname", or "First" alone
      guid = <the player's GUID>,       -- Forever only, on a first-name-only entry
      usedLure = true,                  -- the last finished session had a lure on
      lifetime = {
        casts = <n>,                    -- cast counter lives at the bucket root only
        zones = {
          [zoneName] = {                -- zoneName = localized GetRealZoneText()
            mapID = <uiMapID>,          -- raw GetBestMapForUnit at catch time
            subs = {
              [subZoneName] = {         -- subZoneName = localized GetSubZoneText()
                mapID = <uiMapID>,      -- raw GetBestMapForUnit at catch time
                items = {
                  [itemID] = { count = <n>, name = <string>, quality = <n>, link = <hyperlink> },
                },
              },
            },
          },
        },
      },
      session = { ... },              -- disposable live-session snapshot (see below):
                                      -- casts/zones like lifetime, plus activeTime,
                                      -- lastCastEpoch, lastCastZone, scoreGain, skillGain,
                                      -- lureEnd, lureGone
    },
  },
}
```

- **Per-character data is stored; the Warband rollup is derived** at display time.
- **Character key:** `UnitName("player") .. "-" .. GetNormalizedRealmName()`, resolved
  lazily at first use, because the normalized realm isn't reliable at `ADDON_LOADED`.
  Same-named characters on different realms stay distinct in the data. Display names
  drop the realm.
- **Character key in Forever:** the full name, `First Surname`. `UnitName("player")`
  returns the surname as its second value, and the realm functions return an empty
  string. A character that reports no surname has no key until the world is entered.
  From then on its first name is used as a guess: it answers reads, is checked again at
  every call, and becomes the key only when something is written under it. A surname
  that arrives late therefore leaves nothing filed under the first name.
- **`guid`** is stored on an entry written under a first name alone, and is the
  player's own GUID. At a login where the full name is known, a first-name entry with
  the same GUID is renamed to the full name, unless a full-name entry already exists.
  Two entries are never summed into one.
- **`usedLure`** is written when a session ends: set if it had a lure on, cleared if it
  had none. It is what the lure reminders' default goes by (see
  [Fishing skill](#fishing-skill)), and the one thing a session leaves behind.
- **`name`, `quality` and `link`** are stored with the first record of an item and
  backfilled if an earlier record lacked them, so display never has to re-scan. A name
  still missing at render time is parsed from the stored link.
- **`session`** is the same table the live session uses in memory, linked into the DB by
  reference, so it serializes at logout or reload with no save step. It has `casts` and
  `zones` like `lifetime`, plus `activeTime` (counted seconds), `lastCastEpoch` (a
  wall-clock stamp, so it crosses a reload), `lastCastZone`, `scoreGain` (how many
  Anglin' Score points each fish gained this session, by item ID), `skillGain` (how
  many Fishing skill points the session gained), `lureEnd` (the wall-clock second the
  lure seen on the pole is due to run out) and `lureGone` (set once the session's lure
  is gone and none has been put on since). It is disposable: restore
  sanitizes the shape and discards anything malformed, and a future shape change may
  simply drop old snapshots. Only the current character's snapshot is loaded, so the
  Warband session view sees exactly one live session. It is restored the first time the
  character's key is known, not at a fixed login event, so a key that arrives late
  can't let a cast start a fresh session over the saved one.
- **`mapID`** is the raw `C_Map.GetBestMapForUnit("player")` at catch time, possibly a
  micro or floor map (caves and city districts have their own IDs), deliberately not
  normalized at write time and never overwritten with nil. Nothing reads it yet. It is
  there so zones can later be re-keyed in a locale-safe way; see
  [Considered and deferred](#considered-and-deferred). Until then zones are keyed by
  their localized names and every read seam is name-based, on purpose: grouping reads by
  raw map ID would wrongly split a zone whose subzones sit on different micro-maps.

### Versioning

`DB_VERSION` is checked at `ADDON_LOADED`.

- A version bump runs a real `version == k → transform` migration that preserves the
  catch history. It never wipes it.
- Additive changes (a new optional field, a new setting) don't bump the version. Readers
  tolerate nil, and `ns.InitSettings` fills and sanitizes the settings table.
- **Downgrade guard.** If the stored version is newer than the build's (a newer addon
  wrote it, then the player rolled back), the addon leaves the saved table completely
  untouched, warns once in chat, and runs the session on a throwaway in-memory store.
  Tracking works and settings are usable at their defaults, but nothing from that
  session persists. A rollback can therefore never re-save, and corrupt, a schema it
  doesn't understand.
- `addonVersion` is restamped every load as a diagnostic for bug reports. It never
  drives logic.

## WoW API notes

Facts about the current API surface that explain why the code looks the way it does. The
TOC lists Interface `120107`, `120200`, `16001` and `16002`, so one build serves Retail
patches 12.1.7 and 12.2.0 and WoW: Forever patches 1.60.1 and 1.60.2.

### WoW: Forever

Forever is built on the Retail codebase: client 1.60.1 on 12.1.5's, while 1.60.2 has
nearly the same API as 12.1.7. Both have every function, event and template the addon
uses. What is new in Retail 12.2.0 is mostly in neither.

- `WOW_PROJECT_ID` is 18 there and 1 on Retail. The constant for Forever's value,
  `WOW_PROJECT_CAMELOT`, is defined on that client only, so the test for it carries the
  number as a fallback.
- `UnitName("player")` returns the surname as a second value. `GetNormalizedRealmName()`
  returns an empty string, which is truthy in Lua, so a plain "is there a realm" test
  passes there.
- The surname is optional in Blizzard's own name helpers.
- Neither the Midnight fish nor their Fishing Journal spells are in its data.

### Casting mechanics

**What works.** For the Fishing profession spell, the cast goes through the secure
binding system, by name: `SetOverrideBindingSpell(owner, true, key, <localized name>)`.
That resolves the spell the same way a `/cast Fishing` macro does.

- **Keybind.** The player's "Cast Fishing" key is override-bound to cast by name, and
  re-applied out of combat.
- **Double-right-click.** The `GLOBAL_REGION_MOUSE_DOWN` event times two quick
  right-button presses on the world. The second arms a one-shot `BUTTON2` override, so
  that click's release casts.
  The override is cleared as soon as it has done its job: when the fishing channel
  starts, when combat starts, or by a short timer as a backstop for a cast that never
  starts a channel.
- **The event says where a press landed.** It carries the UI region under the pointer
  and the button, and no region for a press on the world. A unit and its nameplate
  count as the world. It fires for every press, at the same moment as
  `GLOBAL_MOUSE_DOWN`, which carries the button alone. Blizzard's generated
  documentation marks the region as never nil; the client and Blizzard's own handler
  say otherwise.
- **A press with a region is ignored whole.** It neither arms nor counts as half of a
  pair. The region is only tested for being there, never indexed or called: it can be
  any frame, one an addon may not touch included.
- The two paths use separate override owners, so clearing the one-shot never disturbs
  the keybind.
- Every binding change happens out of combat: at login, on a mode change, at combat
  start and at combat end. Combat lockdown begins *after* `PLAYER_REGEN_DISABLED` fires
  and ends *before* `PLAYER_REGEN_ENABLED`, so the combat-start event is the last moment
  a binding can still be cleared. The `InCombatLockdown` guard stays anyway. If a build
  ever orders these differently, the one-shot stays until the fight ends and one chat
  line says so.

**What doesn't work, and why.**

- **A secure action button.** `type="spell"` (which ends in `CastSpellByID` or
  `CastSpellByName`) and `type="macro"` with `macrotext="/cast Fishing"` all silently do
  nothing for this spell. That is why there is no cast button.
- **A mouse-enabled frame over the world.** It eats mouse motion, and no API forwards
  motion to the world, so the hover outline dies. Passing the buttons through sends the
  click to the world and the cast never fires; propagating clicks never reaches the
  world frame and breaks mouselook. Never cover the world with a mouse frame.
- **Arming the right-button override on the first click.** Left set for the whole
  double-click window, it hijacks the next right-hold and swallows the button-up, which
  leaves the character stuck rotating. Arm only on the second press of a quick pair.
- **Changing bindings or secure attributes during the click that casts.** Doing it from
  insecure code taints the protected cast, which the game then blocks without an error.
- **`WorldFrame:HookScript` to detect the clicks.** Hooking the world frame taints the
  cast in the same way. Use the event.
- **Letting the one-shot outlive the start of combat.** Its clear is blocked in combat,
  so the right button stays bound to the cast, with no mouselook, for the whole fight.

**Around the binding.**

- The binding has its own "Fish & Tips " category in Key Bindings, set with
  `category="Fish &amp; Tips "` in `Bindings.xml`. A category that resolves to a global
  *token* taints. Plain text that can't match one is safe, and the **trailing space**
  guarantees that. Don't drop it.
- `Bindings.xml` is loaded by the client automatically. **Don't list it in the TOC**:
  the generic XML loader then parses it too and warns "Unrecognized XML".
- The double-click arms on the second right-press and casts on the release. With the
  `ActionButtonUseKeyDown` CVar on, the cast edge may differ; this is unconfirmed.

### Fishing detection

- Fishing is a channel. Detection uses `UNIT_SPELLCAST_CHANNEL_START` and `_STOP` for
  the player.
- A cast fires two spells: **131476**, the one the player casts, triggers **131474**,
  the channel. Detection matches either ID or the spell name, so a pole-override variant
  still registers.
- Forever has neither ID. Its Fishing spells are the classic ranks (7620, 7731, 7732
  and 18248), all under the one name, so there the name is what recognizes a cast.
- **An Oceanic Vortex has a spell of its own.** Voidstorm has next to no open water, and
  its vortexes are fished with **1224771**, Void Hole Fishing. It is a channel as well
  and ends in fishing loot, but it carries another name, so it is matched by its ID. A
  vortex is a game object, and that spell is cast by clicking it: the Fishing key and
  the double-click don't cast into one.
- **A fishing spell the addon doesn't know still gives its catch.** The loot gate takes
  the game's word for fishing loot (see [Loot events](#loot-events)), so the catch is
  recorded. The cast is not: nothing recognized it, so the session clock, the rate,
  auto-open and the pause never hear of it. When fishing loot follows a channel of the
  player's that wasn't recognized, one chat line per login names the spell and its ID
  and asks for a report. It can't be set off by other loot: the game has to call the
  window fishing loot, and a recognized cast must not stand behind it.
- The name comes from one resolver, `ns.FishingSpellName()`, shared with the cast. It
  asks `C_Spell.GetSpellName` for 7620, 131474 and 131476 in turn and remembers only a
  successful answer. The plain "Fishing" fallback is never remembered, so an unlucky
  early lookup can't leave a non-English client stuck with the English name.
- The channel start counts a cast, judges the session boundary and fires the
  fishing-start notifier.

### Skill lines

`C_SkillInfo.GetSkillLineInfoByID(id)` returns one skill line: its `name`, `rank`,
`modifier` (the bonus on top of the rank) and `maxRank`, or nil for a line that doesn't
exist. Both games have the call.

- **Retail keeps a Fishing line per expansion** under a parent line, 356. Midnight
  Fishing is 2911, and it reports what the game's own profession window shows.
- **The parent is not a shortcut.** On Retail line 356 reports the current expansion's
  rank with a cap of 75 and no bonus, so it is never read there.
- **Forever's Fishing is line 356.** Its `maxRank` is the tier trained so far. Its data
  also has a child line, 2943, that reports the same numbers.
- **The line's ID and Forever's top rank are content data,** two numbers the client
  doesn't supply: a new Retail expansion brings a new line.
- **`SKILL_LINES_CHANGED` carries nothing.** It says that some skill line moved, not
  which, so it is answered with one read and a repaint only if the Fishing line
  changed. The skill is also read at every cast and at every repaint, so the line never
  depends on the event alone, and a point is counted once whichever read notices it.
- **The read at a cast comes before the cast is recorded.** A session can end at that
  moment, and a point from its last catch belongs to it.

### Lures

A fishing lure is a temporary enchant on the fishing pole, in both games.
`C_PaperDollInfo.GetTemporaryEnchantmentInfo(slot)` answers for an inventory slot: the
enchant's `remainingTimeMs` and `hasExpirationTime` among others, or nothing at all when
the item there has no temporary enchant.

- **The slot is the pole's.** Retail equips a fishing rod in the fishing tool slot, 28.
  It has no named constant: the number is the one Blizzard's own profession window
  uses. Forever's pole goes in the main hand, 16.
- **Forever's main hand needs a second look.** Another weapon there can carry a
  temporary enchant of its own. `C_Item.GetItemInfoInstant` gives the equipped item's
  class and subclass, and only a weapon (2) of the fishing-pole kind (20) is asked
  about.
- **`C_Item.GetWeaponEnchantInfo` can't be used.** It covers the main hand, the off
  hand and the ranged slot, so it doesn't reach Retail's rod.
- **`SKILL_LINES_CHANGED` is the lure's event.** A lure going on or running out moves
  the skill's bonus, and that event fires for it in both games.
  `WEAPON_ENCHANT_CHANGED` fires for Forever's main hand and never for Retail's rod, so
  it is not listened to.
- **A lure stays on a pole that is put away.** Swapping the pole for a weapon and back
  finds the lure still on it.
- **A lure outlives its clock by a moment.** The game removes it two or three seconds
  after its time reaches zero, and goes on reporting the enchant until then. So a time
  of zero still means a lure that is on: the tag stays at its last minute, and the
  running out is announced once the enchant is gone.
- **Nothing is keyed on which lure it is.** Any temporary enchant on a pole counts, so
  a new expansion's lures need no change as long as they work this way.
- **Blizzard's buff frame reads the three weapon slots only.** That is why Forever
  shows a lure among the buffs and Retail shows it nowhere.

### Loot events

- `LOOT_READY` fires before the loot window shows. It is the earliest point an addon can
  act, and fast-loot addons can finish there before `LOOT_OPENED` ever fires. One
  handler serves both events, with a once-per-window guard cleared at `LOOT_CLOSED` and
  again at the next cast, in case a close was missed. The guard is set only when a
  window is actually processed, so a failed gate leaves the fallback event its chance.
- **The fishing gate** is `IsFishingLoot()`, or failing that a heuristic: a fishing
  channel is active, or the loot arrived within about a second of one.
- **Reading a slot:** `GetLootSlotLink` (nil for money) and `GetLootSlotInfo` give the
  name, quantity and quality; `C_Item.GetItemInfoInstant(link)` gives the item ID (nil
  for currency). Money and currency are looted but not tracked.
- **Looting** calls `LootSlot(i)` on every slot. The loop walks **in reverse**, because
  looting a slot re-indexes the list, and reads each slot **before** looting it, because
  a looted slot loses its link and info.
- Both events carry the client's own auto-loot flag as their first argument. When it is
  set the client is already taking every slot, and a second request would double up, so
  the addon only records.
- If `LootSlot()` were ever blocked, the fallback is to turn the `autoLootDefault` CVar
  on for the fishing window and restore it afterward. That CVar has been account-wide
  since 12.1.0, so a botched restore would hit every character, which is why it stays a
  fallback. A self-reverting override would have no restore to botch; see
  [Considered and deferred](#considered-and-deferred).

### Removed legacy globals

Patch 12.1.5 removed the legacy global item functions (`GetItemInfo`,
`GetItemInfoInstant`, `GetItemIcon`, `GetItemCount` and some forty more) and the old
currency, sound, socket and LFG wrappers. They had lived in the `Blizzard_Deprecated*`
shim addons, which are themselves still there for other names. The legacy
`GetSpellInfo` is gone on every 12.x client as well. Use the namespaced forms
(`C_Item.*`, `C_Spell.*`, `C_CurrencyInfo.*`, `C_Sound.*`), which arrived between 10.2
and 11.0.

A nil call inside the loot handler would end every window before recording or looting,
so there is a guard: `.luacheckrc` whitelists none of the removed names, and lint
therefore fails on any of them. Lint also covers `UI.lua`, which the test suite never
loads. The test stubs model a client without the legacy globals.

### Addon compartment and minimap

- The TOC's `## AddonCompartmentFunc`, `...FuncOnEnter` and `...FuncOnLeave` name
  **global** functions that the client resolves at load. Registration is static and
  always on. Whether the drawer shows is a Blizzard setting on the player's side. The
  entry's icon is the TOC's `## IconTexture`.
- Since 11.0 the handlers receive `(addonName, buttonName)` and no button frame, so the
  tooltip anchors defensively: a region if one was passed, else the global
  `AddonCompartmentFrame`, else it is skipped.
- The entry mirrors the minimap button: left-click toggles the window, right-click opens
  the options.
- Because the compartment covers reachability, the minimap button is opt-in. A setting's
  default applies only when nothing is stored, so players who had the button before the
  default changed keep it.
- The button's ring radius derives from the live minimap width and re-places when the
  minimap is resized. That hook only positions our own button and makes no protected
  calls.
- Since 12.1.5 the client draws player coordinates below the minimap. A button dragged
  to the bottom of the ring may sit on them.

### Zones

- `GetRealZoneText()` and `GetSubZoneText()` give the names, and
  `C_Map.GetBestMapForUnit("player")` a map ID that is stamped at write time.
- **Log by the loot event, not by pool detection.** Some pools resist zone
  auto-detection (Voidstorm's "Oceanic Vortex", the Coiled Isle's "Cursed Fishing"
  pools) but still produce loot. The catch is tagged with whatever zone and subzone is
  readable rather than dropped.

### Secret values

`C_Secrets` (new in 12.0) restricts combat-sensitive unit data on tainted code paths.
12.1.0 extended it to aura data and unit identity, and 12.1.7 obfuscates creature and
object GUIDs. None of this touches loot, containers, CVars, zones or the cast, so the
addon is unaffected. The only GUID it stores is the player's own, on a Forever entry
filed under a first name alone (see [Saved data](#saved-data)). The Fishing Journal's
texts, that GUID, what is read of the pole, the region of a mouse press and the ID of a
channel that wasn't recognized go through a guard all the same: a value the client marks
secret is treated as absent.

### Fishing Journal and the Anglin' Score

There is no API for the Fishing Journal, for a fish's Anglin' Score or for its catch
rank, and the journal is not part of Blizzard's Lua UI. The client stores both values as
Warband-wide "player data elements" and has no function that reads one.

- **What can be read.** Each scoring fish has a journal entry that is a hidden spell.
  `C_Spell.GetSpellDescription(spellID)` returns the entry's text, and the two values
  are written into its first two lines, each after a colored label:

  ```
  |cff69ccf0Anglin' Score:|r 81.2 points.
  |cff69ccf0Catch Rank:|r |cff0070ddPike|r
  ```

- **Read by position and color, never by words.** The layout is the same in all eleven
  client languages. The score is the number on the first line. The rank word is always
  wrapped in one of five colors, the item-quality colors for Common through Legendary,
  lowest rank first, so the color gives the rank and the word is only displayed. There
  is no per-language table to maintain.
- **Numbers come in the client's style:** a period or a comma for the decimals, and a
  period, comma, space or apostrophe between thousands. A separator followed by exactly
  three digits groups thousands; otherwise the last one is the decimal point.
- **No score yet:** an empty score, or a zero, reads as none, and a rank line that isn't
  exactly one word in a rank color reads as no rank. The six Cursed Oddities have neither
  line and are not scoring fish.
- **The total** is in the same form in the entry "The Briny Best of 'Em" (spell
  1303630): the number after its one line with a colored label. The Briny Best
  achievement (63510) has one criterion that counts the same total in whole points; the
  dev command prints it as a cross-check.
- **From 12.2.0 that entry also lists every fish's score,** a plain line per fish below
  the total. The list is not read. It gives a score without a rank, under the fish's
  name in the client's language, so each fish's own entry is still needed.
- **Nothing announces that a score changed.** The addon reads every entry once, lazily,
  at the first cast or the first time a score is needed. For a fish just caught it
  reads again when the loot window closes, when achievement progress moves
  (`CRITERIA_UPDATE`, listened to only while a fish is being watched), and at the next
  two casts. No timer is involved.
- **Every read first asks the client to load the text,** and the two Retail patches
  answer differently. On 12.1.7 a text is empty until the client has loaded it, and one
  that loads later is announced by `SPELL_TEXT_UPDATE` or `SPELL_DATA_LOAD_RESULT`. From
  12.2.0 spell text is always loaded: `SPELL_TEXT_UPDATE` is never sent, and the request
  is answered with `SPELL_DATA_LOAD_RESULT` before it returns. The reader's handler then
  runs inside its own request, and the read that follows finds nothing new. Either
  order ends in one update and one announcement.
- **The list of entries can't be found at runtime.** The profession API only knows the
  journal's entries once the player has opened the journal, and an addon can't open it.
  `Score.lua` therefore ships a table of item ID to journal spell ID for the 28 scoring
  fish, the addon's one table of content data. It is derived from the game's own data
  files (an entry is named after its fish), and a fish missing from it simply shows no
  rank.

What doesn't exist, and why the feature has the shape it has:

- **The score of the catch just made.** Only the fish's standing score is written.
- **Rank thresholds.** The rank is a stored value of its own, not computed from the
  score in anything the client has.
- **Per-character values.** Both are Warband-wide.

### Auctionator

The overlay calls Auctionator's public API,
`Auctionator.API.v1.GetAuctionPriceByItemID(callerID, itemID)`, which returns the market
price in **copper**, or nil when there is no scanned data for the item.

- `callerID` is any non-empty string. The addon passes its own name; there is no
  registration.
- `itemID` must be a number or the API raises an error, so the call is wrapped in
  `tonumber` and `pcall`, and the result goes through `tonumber` too.
- Presence is detected by checking that the API table exists at call time, which is safe
  whatever the load order.

### Sound

`PlaySound(soundKitID, "SFX")` is plain UI API and not a protected action. The channel
is passed explicitly: public documentation disagrees on the default, and the choice is
to respect the player's sound mix rather than punch through a muted effects slider.

### Clocks and timers

- `GetTime()` is an uptime clock and doesn't survive `/reload`. `time()` is wall-clock
  epoch. The session stamps both at every cast: live math runs on `GetTime`, and only
  the epoch stamp crosses a reload.
- `C_Timer.After` has no cancel handle. The session-pause timer "cancels" through a
  generation token that the next cast bumps, so a callback already in flight sees a
  stale token and does nothing. The repaint for a lure's minutes does the same with the
  time it is due.

## Considered and deferred

Ideas that were researched or scaffolded and not built. None is a promise.

- **Junk auto-discard.** Two paths are viable, both keyed on the quality the loot reader
  already records. *Skip-loot grays*: don't loot quality-0 slots while fishing. It is
  automatic, but an unlooted slot leaves the loot window open on the gray. *Auto-sell
  grays at a vendor*: on `MERCHANT_SHOW`, sell quality-0 items with
  `C_Container.UseContainerItem`, subject to a sell-rate throttle. Deleting grays on
  catch is not feasible: `DeleteCursorItem` needs a hardware event per item and can't
  run from the loot handler. `C_Item.DeleteItem(itemGUID)` is restricted too, but it
  needs no cursor pickup, so a per-click "discard grays" control is conceivable.
- **Splash or bite detection.** Not possible through a clean API. Listed only to record
  that it was considered and rejected.
- **The skill for older expansions' waters.** On Retail the window shows the current
  expansion's Fishing skill, and water from an older expansion uses that expansion's
  own (see [Skill lines](#skill-lines)). Showing the one that applies where the player
  stands needs a way to tell which that is, from the zone or from the line a catch
  raises. Finding the lines is not the hard part: the indexed skill list
  (`C_SkillInfo.GetNumSkillLines`, `GetSkillLineInfo`) holds every Fishing line the
  character has learned, each with line 356 as its parent.
- **A trainer reminder in Forever.** At a training cap the rank stops rising until a
  trainer raises the cap. The window shows `75 / 75` and says nothing more.
- **The skill a water needs.** No API gives it, and the client's area data has no
  fishing column. The game states it only in the error a cast fails with.
- **Legacy data importer.** Reading an older catch-tracker's saved data was cut from the
  first release: those trackers are largely unmaintained and their users have moved on.
- **Lures, gear and sound.** Auto-applying the best lure (as a prompt, never silently),
  a one-click gear swap, and enhanced sound while fishing. In Forever a pole has to be
  equipped and lures raise skill, so a gear swap and a lure prompt would earn the most
  there, and the double-click could arm only with a pole equipped.
- **Other fishing buffs.** Only the lure on the pole is read. A ward or a chum buff
  would need its own way of being recognized.
- **A double-click that ignores units.** A press on a unit or its nameplate reports as a
  press on the world, so a double right-click there still arms.
- **A high-value alert scale for Forever.** The threshold runs from 10 to 1000 gold, a
  range few fish there reach. The session summary's whole-gold figure is in the same
  position.
- **More gold analytics.** Gold per hour by zone, and lifetime gold, on top of the
  session overlay.
- **Session history.** A closed session is discarded once fishing resumes; only its chat
  summary survives. A "recent sessions" view could keep the last few closed sessions in
  the same disposable snapshot slot, with no migration burden.
- **Price precision.** A picker for gold only, gold and silver, or all three. The money
  formatter and the `priceDetail` setting exist, but the setting is pinned to gold and
  its dropdown isn't registered.
- **Locale-safe zone keys.** Re-key zones by a parent-normalized map ID (walking
  `C_Map.GetMapInfo` up to a Zone-type map), derive display names live in the current
  locale, and fall back to a name scan for records that predate the `mapID` field.
  Subzones would stay keyed by name; they have no stable ID.
- **A special-pool badge.** The location header can show a "Special pool" tag, but no
  pool detection sets the flag for live data.
- **A zone's Anglin' Score.** The current zone's score against its maximum, with the
  zone's fish listed, including the ones not caught yet. Each journal entry names where
  its fish lives, but as display text that doesn't always match the zone the player
  stands in (two entries name a vault instead of their zone), so this needs zones keyed
  by map ID first; see the next item.
- **Repaint after an auction scan.** Auctionator's `RegisterForDBUpdate` could trigger
  it. Prices rarely change mid-session, so it hasn't been needed.
- **First translations.** The string table is ready and only English ships. One known
  follow-up for the first translation: the window's layout is fixed-width (the view
  buttons, the footer against the gold block, the top-zones names), so longer text may
  need room. The client's plural escape and positional placeholders will get their first
  real use then, too.
- **Customizable themes.** The theme engine is in place behind `ApplyTheme`. Exposing a
  chooser needs no data-layer change.
- **Client APIs not used yet.** Both games have them, and each needs a check in the
  client before it replaces something that works. `C_LootFrame.TryAutoLoot()` is the
  client's own loot-all and could replace the reverse `LootSlot()` loop.
  `C_CVar.SetTempCVar` gives self-reverting CVar overrides, for CVars that aren't
  secure; `autoLootDefault` is not, so it would make the auto-loot fallback safe.
