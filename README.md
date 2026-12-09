# Fish & Tips

A lightweight World of Warcraft fishing addon. It **tracks every fish by where you caught
it**, **loots the bobber for you**, and lets you **double-right-click to cast**. With
**Auctionator** installed, it also shows what your session's catch is worth, live, while
you fish. For Retail and WoW: Forever.

**Get it on [CurseForge](https://www.curseforge.com/wow/addons/fish-tips) or
[Wago](https://addons.wago.io/addons/fish-tips).**

```
Fish & Tips — this session                  78 casts · 284 catches/hr
  Voidstorm — Den of Predaxas
  Midnight Fishing 285 (+28) / 300  Lure 8m    ▲ 3
    🐟 Hollow Grouper ........ 23 (32%)   ▲ Pike 81.2
    🐟 Shimmersiren .......... 18 (25%)   Trophy
    🐟 Null Voidfish ......... 15 (21%)   Minnow 76.4
    +4 more v
  Anglin' Score                             2,143.6 / 2,500
  78 casts · 71 catches · 284/hr · 15m      1,234 🪙 (4,936 🪙/hr)
```

## Features

- **Catch tracking by location.** Every fish is logged by zone and subzone, for the
  current session and for all time, per character and across your whole Warband. Stand
  at any fishing spot and see everything you've ever pulled out of it. Casts and fish
  per hour are counted for your session.
- **An interactive catch list.** Each fish shows its icon, hovering shows the item
  tooltip, shift-click links it in chat, and the mouse wheel scrolls the list. Gray junk
  sorts to the bottom so real catches stay on top, or you can hide it entirely. It keeps
  being tracked either way.
- **Anglin' Score and catch ranks.** Every fish with a catch rank shows its rank and
  Anglin' Score right in the list, with your Warband's total toward the Briny Best
  underneath, so you can stop opening the Fishing Journal after every catch.
- **Your fishing skill and lure at a glance.** The window shows your skill with the
  bonus from your lure and gear, how many minutes the lure has left, and how many points
  you've gained this session. Once your skill is maxed the line steps aside, and comes
  back whenever a lure is involved.
- **Lure reminders.** A chat line and a short sound tell you when your lure runs out,
  and remind you when you start or resume fishing without one. Out of the box it only
  speaks up if you fished with a lure this time or the time before, so it never nags a
  player who doesn't use them. You can have it always remind you, or never.
- **Fishing-only auto-loot.** Click the bobber and the whole catch is looted for you.
  Mobs and chests are left alone. Because the addon does the looting, your counts are
  exact: no fish slips past the counter. Turn auto-loot off and your catches are still
  tracked.
- **Sessions that manage themselves.** The session list keeps up as you hop between
  pools and zones. The timer pauses when you stop fishing, so a break doesn't wreck your
  fish per hour, while flying to the next pool still counts. After a long break your
  next cast starts a fresh session (you pick the rule), and a session survives a
  `/reload`.
- **A stats window that stays out of the way.** It can open when you start fishing, full
  size or as a compact strip, and tuck itself away when you stop. A window you opened
  yourself stays put, and one you close while fishing stays closed until your next
  break.
- **Gold values with Auctionator.** Fish to sell? Each fish shows what your stack is
  worth at auction, and the footer keeps a running session total with your gold per
  hour, so you can tell whether a pool is worth staying at. You can sort the list by
  value, to keep the fish that earn the most on top. When a session ends, a chat line
  tells you what the outing was worth.
- **Catch alerts.** Land something rare or better and you get a short sound and a
  clickable chat line. You can also set a gold amount and be alerted for any fish worth
  that much, since the best sellers aren't always rare. The first time you ever catch a
  fish, its row gets a quiet **New!** tag.
- **Casting your way.** A keybind, the classic double-right-click on the water, both, or
  neither. The double-click only counts on the world, so right-clicking through your
  bags never casts.
- **Retail and WoW: Forever.** The same tracking, looting, sessions, alerts and casting.

Out of the box, tracking, auto-loot, catch ranks, rare-catch alerts and gold values are
on (gold values only show with Auctionator installed), your fishing skill shows until
it is maxed, and lure reminders, with their sound, follow your own use of lures.
Casting, high-value alerts, the rank-up sound and the minimap button are off until you
turn them on.

**In WoW: Forever** values are shown in gold, silver and copper, since a fish there sells 
for silver. Equip your fishing pole before you cast, as the game requires.

## Installation

The easiest way is the CurseForge or Wago app: search for **Fish & Tips**, or use the
links above.

To install by hand:

1. Download the addon from CurseForge or Wago, or clone this repository.
2. Put the folder in your AddOns directory so it sits at:
   - **Windows:** `World of Warcraft\_retail_\Interface\AddOns\FishTips\`
   - **macOS:** `World of Warcraft/_retail_/Interface/AddOns/FishTips/`
   - **WoW: Forever:** the same path, with `_forever_` in place of `_retail_`.
3. The folder name must be **`FishTips`**.
4. Restart WoW and make sure **Fish & Tips** is enabled in the AddOns list on the
   character-select screen.

## Using it

Open the stats window with `/ft`, or from the minimap's addon compartment: left-click
the entry for the window, right-click for options. Prefer a dedicated minimap button?
Turn on **Show minimap button** in the options.

To cast with a key, pick a keybind mode and then assign the key under **Key Bindings →
Fish & Tips → Cast Fishing**.

Every setting lives under **Options → AddOns → Fish & Tips**. Most have a slash command
too:

| Command | What it does |
|---|---|
| `/ft` | Show or hide the stats window |
| `/ft options` | Open the options |
| `/ft cast off\|doubleclick\|key\|both` | Choose how you cast |
| `/ft autoloot on\|off` | Loot your catch automatically |
| `/ft session manual\|idle\|zone\|zoneidle` | When a new session starts: only when you say so, after inactivity, on a zone change, or both together |
| `/ft alerts on\|off` | Rare-catch alerts |
| `/ft alerts rare\|epic` | The quality that triggers an alert |
| `/ft alerts value on\|off` | High-value alerts (needs Auctionator) |
| `/ft alerts value <gold>` | The gold amount that triggers one, from 10 to 1000 |
| `/ft alerts rank on\|off` | A sound when a fish reaches a new catch rank (Retail) |
| `/ft alerts lure on\|off` | The sound that goes with lure reminders |
| `/ft score on\|off` | Catch ranks and Anglin' Scores in the window (Retail) |
| `/ft junk on\|off` | Show gray junk in the list and totals |
| `/ft junksort on\|off` | Keep junk at the bottom of the list |
| `/ft icons on\|off` | Item icons in the catch list |
| `/ft skill untilmaxed\|always\|off` | Your fishing skill in the window: until it is maxed, always, or never |
| `/ft lure auto\|always\|off` | Lure reminders: when you use lures, always, or never |
| `/ft auc on\|off` | Auctionator gold values |
| `/ft valuesort on\|off` | Sort the session list by value instead of by count (needs Auctionator) |

## Plays by the rules

Fish & Tips does nothing you didn't trigger. The cast happens on **your** keypress or
double-click, through Blizzard's standard secure bindings, and the loot only happens
because **you** clicked the bobber: there is no loot window without your click, and the
addon simply grabs what that window offered. No automation, no AFK fishing, nothing
against the Terms of Service. The addon cannot and does not detect the bobber splash.
You fish, it keeps the books.

## Contributing

Bug reports and PRs are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md) for the
dev setup and the in-game smoke pass, and [DESIGN.md](DESIGN.md) for how and why it
works. One hard rule: all code must be original work, written from public API
documentation.

## Support

Fish & Tips is free and always will be. If it lands you a few more fish, you can
[buy me a coffee](https://buymeacoffee.com/busnumber). ☕

## License

Copyright © 2026 BusNumber.

Licensed under the [GNU General Public License v3.0](LICENSE).

---

World of Warcraft and Blizzard Entertainment are trademarks or registered trademarks of
Blizzard Entertainment, Inc. This addon is unofficial and is not affiliated with or
endorsed by Blizzard Entertainment.
