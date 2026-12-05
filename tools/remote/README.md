# ESPNRemote — driving ScoreCenter from the shell

A development-only tweak that lets a shell drive the running app: switch tabs,
open the drawer menu, pick a sport, read what is on screen. It exists so the
revival can be checked without a human touching the phone.

It is **not** part of the shipped package. The `control` here is separate
(`dev.kerthmfy.espnremote`) and the filter loads it into `com.espn.ScoreCenter`
only.

## Why not a touch injector

Two obvious routes were tried on the phone first and neither works on 6.1.3:

| tool | result |
|---|---|
| `/usr/bin/stouch` (SimulateTouch 0.7-17~beta5) | `Symbol not found: _IOHIDEventSystemClientCreateWithType` — that call only exists from iOS 9 |
| hand-written `espntouch` (`../touch/`) | links the iOS 6 names (`IOHIDEventSystemClientCreate` + `IOHIDEventCreateDigitizerEvent`), exits 0, but no combination of transducer type (finger/hand) or `isDisplayIntegrated` field value ever lands: events dispatched from a root CLI are ignored on this stack |
| `cycript` | attaches, prints nothing |

So this does not synthesize touches at all. It runs *inside* the app, where the
objects are, and calls them.

## Protocol

Two files in the app's own container:

```
/var/mobile/Applications/<UUID>/Documents/espn-cmd.txt    commands, one per line
/var/mobile/Applications/<UUID>/Documents/espn-cmd.out    the answer
```

The app is sandboxed, so `/var/mobile/Library` is not readable from inside it —
the channel has to live in `Documents`, next to `espn-probe.jsonl`. The command
file is consumed (deleted) before it runs, and read on the main queue every
half second.

| command | effect |
|---|---|
| `dump` | whole view tree: class, frame, label text, table section count |
| `vc` | view controllers, including the drawer container's private ivars |
| `tabs` | tab bar buttons, which is selected, who the bar's delegate is |
| `tab N` | select tab N through the bar's `tabBar:didSelectItem:` |
| `text NEEDLE` | views whose text contains NEEDLE, with their screen position |
| `press NEEDLE` | activate the control/cell around the first text match |
| `tables` | visible tables: index, sections, rows per section, delegate class |
| `row T S R` | select row R of section S in table T |
| `cards` | game cards on screen, each with its event uid |
| `card N` | open game card N — the real `eventsCell:didSelectEvent:` path |
| `tap X Y` | hit-test the window at a point and activate it (points, not pixels) |
| `windows` | every window: level, is-key, root controller |
| `back` | pop the visible navigation controller |
| `list CLASS` | instance methods of a class (debugging aid) |
| `shot` | render the window to `Documents/espn-shot.png` |

Frames are in points: the window is 320×480, screenshots are 640×960.

`tap` activates a `UIControl` or a `UITableViewCell` if it finds one on the way
up the view hierarchy, and otherwise fires a `UITapGestureRecognizer`'s own
target/action pairs.

### How a game card opens the detail screen

Selecting the row does **nothing**: `ESPNSCEventsViewController` implements
`tableView:didSelectRowAtIndexPath:`, but the cards are not what it acts on. A
card is an `ESPNSCMicroView` inside an `ESPNSCEventsCell`, and the real path is

```
cell touchesEnded:  ->  cell.delegate  ->  eventsCell:didSelectEvent:<event>
```

Each micro view carries the event model itself (`event` / `index` ivars,
`initWithFrame:event:`), so `card N` takes the N-th `ESPNSCMicroView` on screen,
its `event`, its cell, and the cell's delegate, and calls
`eventsCell:didSelectEvent:` with exactly that pair. That is the same call a
finger makes, minus the touch — which is why it works where `row` did not.

`windows` exists because the macro is shown in its own window; the first
normal-level window is not necessarily the visible one.

## Build and install

```shell
cp -R tools/remote /tmp/remoteb && cd /tmp/remoteb      # Theos dislikes spaces
make THEOS=$HOME/theos package FINALPACKAGE=1
scp packages/*.deb root@<device>:/var/root/
ssh root@<device> 'dpkg -i /var/root/dev.kerthmfy.espnremote_*.deb;
                   killall -9 ScoreCenter; sblaunch com.espn.ScoreCenter'
```

Then, from the host:

```shell
APP=$(ssh root@<device> 'ls -d /var/mobile/Applications/*/com.espn.ScoreCenter.app | sed "s#/com.espn.ScoreCenter.app##"')
ssh root@<device> "printf 'tabs\n' > $APP/Documents/espn-cmd.txt; sleep 2; cat $APP/Documents/espn-cmd.out"
```

## Three things that bit

* **`-marm`**, as everywhere else here: a Thumb-2 build puts even the
  constructor pointer in `__mod_init_func` and the app dies with SIGILL.
* **The timer must be a held global.** A local `dispatch_source_t` under ARC is
  released at the end of `%ctor`, which cancels it before it can ever fire — the
  tweak looks loaded and does nothing.
* **Nothing is a standard controller.** The root is
  `ESPNSCSlidingMenuViewController` (a drawer) that keeps its content and menu
  controllers in private ivars, and the tab bar's delegate is
  `ESPNSCScoreboardViewController`, not a `UITabBarController`. Both are reached
  by runtime introspection, not by `childViewControllers`.

## Session it was verified in

On the iPhone 4S, 2026-12-05, from a single shell script:

1. `tabs` → `SCORES / VIDEOS / HEADLINES`, delegate `ESPNSCScoreboardViewController`
2. `tab 2` → HEADLINES renders, but at the time the route was still unmapped
   ("No headlines currently available";
   `capture/screens/scorecenter-headlines-tab-2026-12-05.png`). It now walks the
   same leagues as the Home board.
3. `tab 0`, `tap 26 32` → drawer opens (`scorecenter-drawer-nba-2026-12-05.png`)
4. `row 0 2 2` → NBA selected; header becomes **NBA**, four tabs appear
   (STANDINGS), and the board draws PHI 98 – ATL 107, SA 129 – DAL 122 with a
   Nov 30 – Dec 05 date strip
   (`scorecenter-nba-slate-2026-12-05.png`)

5. `cards` on the NBA board → `card 0 … uid=46:401909450`,
   `card 1 … uid=46:401909451`
6. `card 0` → `called eventsCell:didSelectEvent:`, and the P HI @ ATL detail
   draws the score, the quarter line and Game Leaders off
   `details?sport=nba&id=401909450`
   (`capture/screens/scorecenter-game-detail-2026-12-05.png`)
7. `press STATS` → the app swaps in a modal web view and asks
   `m.espn.com/nba/gamecast?gameId=401909450&gcSection=boxscore`, which returns
   742 KB of a 2026 web app; on iOS 6 it stays blank
   (`scorecenter-stats-gamecast-blank-2026-12-05.png`).
