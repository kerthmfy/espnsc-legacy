# ESPN Revival

Brings the **ESPN ScoreCenter** app back to life on **iOS 6**.

ScoreCenter 3.2 fetches a `urlFormats` table at launch and then asks
`http://scores.espn.com/allsports/scorecenter/...` for everything it draws. That
host now answers **403** — but the same JSON is served, unchanged, by
**`www.espn.com`**. ESPN Revival rewrites the host name inside the app and hands
the app the upstream body untouched. There is no synthesizer and no response
shape to invent.

> **Status: the host swap, plus the two dead pages, installed and drawing on a
> real iPhone 4S (iOS 6.1.3).** On 2026-12-05 the app bootstrapped from
> `www.espn.com`, fetched a 24 KB NFL scoreboard and asked for ten team logos to
> draw five game tiles. On 2026-12-06, 0.6.2, the Headlines tab lists ESPN's
> live articles and a finished game's **STATS** draws its box score
> (`capture/screens/scorecenter-headlines-the-lead-2026-12-05.png`,
> `capture/screens/scorecenter-stats-2026-12-05.png`).
> See [docs/PROTOCOL.md](docs/PROTOCOL.md) for the route table, the device log
> and the `403` that is not about the request.

## The app

Read from the shipped binaries, not from a list:

| build | bundle id | version | min iOS | SDK |
|---|---|---|---|---|
| iPhone | `com.espn.ScoreCenter` | **3.2 (386)** | 5.0 | iphoneos6.0 |
| iPad | `com.espn.ScoreCenterXL` | 3.1.3 | 5.0 | iphoneos5.0 |

The tweak filters on both ids. **3.2 (386)** is the build to run: the last
ScoreCenter-branded iPhone release, compiled against the iOS 6.0 SDK, and an
armv7 binary. The 4.0 rename to *SportsCenter* arrived as an update to the same
app record, so the id is unchanged; only the name on the icon is different.

## What gets rewritten

| the app asks | it is dialed as | why |
|---|---|---|
| `scores.espn.com/allsports/...` | `www.espn.com/allsports/...` | origin gone, `403` |
| `scores.espn.go.com/allsports/...` | `www.espn.com/allsports/...` | same |
| `w88.m.espn.go.com/...` | `www.espn.com/...` | DNS `0.0.0.0` |
| `/esi/scorecenter/feed.esi?...` | `sportscenter.api.espn.com/apis/v1/sportscenter/scfeed?...` | the origin returns an ESI *template*; this is the JSON the template redirects to |

Path and query are preserved exactly; scheme is forced to plain `http`, which is
what the app speaks anyway and which avoids TLS negotiation with a 2011 baseband
in the loop. Everything else — `api.espn.com`, `m.espn.com`, `a.espncdn.com`,
`i.espncdn.com` — passes through untouched.

All three hosts are reached through `NSURLProtocol`, and ScoreCenter 3.2 uses
AFNetworking over `NSURLConnection` (`AFHTTPClient` / `AFHTTPRequestOperation`
are in the binary), so the URL Loading System does see them.

## What works

Verified from a desktop on 2026-12-05, with `ScoreCenter/3.2 CFNetwork/609
Darwin/13.0.0`:

| route | on `scores.espn.com` | on `www.espn.com` |
|---|---|---|
| `/allsports/scorecenter/startup` | `403` / DNS fail | **200**, 531 B |
| `/allsports/scorecenter/main` (the urlFormats table) | `403` | **200**, 1 008 595 B |
| `/allsports/scorecenter/dashboard?sport=nfl` | `403` | **200**, 55 380 B |
| `/allsports/scorecenter/dashboard?sport=mlb` | `403` | **200**, 22 006 B |
| `/allsports/scorecenter/event/build?eventId=…` | `403` | **200** |
| `/esi/scorecenter/feed.esi?sport=top` | ESI template, not JSON | via `sportscenter.api.espn.com/…/scfeed` → **200** |

The dashboard payload carries the scores themselves: `dashboard.sections[]` with
`type:"events"`, and each tile has `statusType`, a `macro` link for the game
page, and a share string such as `"NFL: FINAL - CHIEFS 17 RAMS 10"`.

### Device run, 2026-12-05 (iPhone 4S, iOS 6.1.3, ScoreCenter 3.2 build 386)

The app asks `v3/` routes, not the ones in `main`'s `urlFormats`:

| the app asked | result |
|---|---|
| `startup` | 200, 553 B |
| `main` | 200, 1 010 354 B — the urlFormats table |
| `v3/dashboard?sport=top` | 200, 1 329 B |
| `main/openNotifications` | 200, 200 B |
| `v3/events?sport=top` | **503** on `www.espn.com` for every parameter combo |
| `v3/events?sport=nfl` | 200, 24 153 B — tiles with `competitors[].score`, `winner`, `record`, `status:"Final"` |
| ten `a.espncdn.com/.../scoreboard/<team>.png&w=40` | 200 — five tiles drawn |

Screen check, same device: `capture/screens/scorecenter-home-2026-12-05.png`.
The NBA tab is drawing two FINAL tiles (PHI 98 – ATL 107, SA 129 – DAL 122) with
team logos, the Dec 03 chip selected, live from ESPN. Screenshots come off the
device without touching it: `activator send libactivator.system.take-screenshot`,
then `scp` the newest `Media/DCIM/101APPLE/IMG_*.PNG`.

So `sport=top` is the one slug ESPN dropped. For that single route the tweak
walks the leagues in season order — NFL, NBA, NHL, college football, college
basketball, MLB, Premier League — and keeps the first answer whose board
actually has tiles. An empty board is skipped, not shown: `mlb` answers `200`
with `"contents":[]` all winter, so a status check alone is not enough and the
body has to be read before the app sees it.

That walk costs up to seven requests, so **the league that won is cached for ten
minutes** (`kESPNTopLeagueTTL`, in-process, so an app restart clears it):

* cold — walk as above, starting at the dead slug; the winner is remembered;
* warm — go straight to the remembered league, one request;
* warm but the cached board is empty, or errors — fall back to the full walk
  immediately and remember the new winner.

Measured on the device on 2026-12-05, same process, Home loaded twice:

```
+ 4.4s  status=200  bytes=24153  attempts=2  served by sport=nfl   (cold)
+27.6s  status=200  bytes=24153  attempts=1  served by sport=nfl   (warm)
``` Everything else is untouched: the `w88`
hit in the log is Omniture analytics (`/b/ss/...`, 404, harmless), the
`api.espn.com/alerts/...` 404 is alert prefs, and the Facebook 400s are the SDK.

Every request is still logged to `Documents/espn-probe.jsonl`:

```
{"t":812.4,"m":"GET","u":"http://scores.espn.com/allsports/scorecenter/dashboard?sport=nfl",
 "v":"http://www.espn.com/allsports/scorecenter/dashboard?sport=nfl","s":200,"b":55380,"ms":310}
```

`u` is what the app asked for, `v` what was dialed; `v` missing means the request
was passed through. A fixture at `/Library/ESPNRevival/fixtures/<slug>.json`
still overrides any route, and is logged with `"fixture":true`.

### Game detail

Opening a card pushes `ESPNSCMacroViewController`; the card calls
`eventsCell:didSelectEvent:` with its own event model. That screen asks for
`details?sport=nba&id=401909450` (200, 6 374 B) plus the recap web view's
`v3/util/css`, jQuery and `linklanguage` assets — all 200, all already covered by
the host swap. `capture/screens/scorecenter-game-detail-2026-12-05.png`.

Its **STATS** button loads
`m.espn.com/nba/gamecast?gameId=…&gcSection=boxscore`, which is now a 742 KB
2026 client-rendered page that pulls a `cdn1.espn.net/fitt` bundle and on its
own stays blank on iOS 6. Since 0.6.0 the tweak keeps the app's URL but answers
it itself: it asks
`site.api.espn.com/apis/site/v2/sports/<sport>/summary?event=<id>` over plain
HTTP for the same game and renders the score, the status line and each team's
player table into a script-free page the 2012 `UIWebView` can draw. The labels
come from the payload (`labels` / `athletes[].stats`), so nothing about a sport
is hardcoded beyond the league → sport path map. Routes and the dispatch
mechanism are in
[docs/PROTOCOL.md](docs/PROTOCOL.md#game-detail--the-macro-screen).

#### The button bar

The bar under the score is filled from the tile's own `buttons` array, and almost
none of those links are ours: **TICKETS** and **PICKCENTER** leave the app for
pages the 2011 web view cannot draw, and a `watch` link is a video page that is
just as dead. So the bar is rebuilt from the `gamecast` links alone — the one
kind the tweak answers itself — and the app lays the smaller set out again:
**RECAP** and **STATS** on a finished game, **PREVIEW** on one that has not
started. A PickCenter entry carries no `format` at all, only a share URL, so a
missing format is a miss too. The bell is dropped as well: game alerts register
through `api.espn.com/alerts`, which answers `404`.

`capture/screens/scorecenter-game-buttons-final-2026-12-05.png`,
`capture/screens/scorecenter-game-buttons-pregame-2026-12-05.png`.

### Headlines

The Headlines tab asks `v3/headlines/build?sport=top`, the same dead slug as
the Home board, so it goes through the same walk. It has its own cache slot:
the league that answers the scoreboard and the one that answers headlines are
often different (NBA in July, NFL in February). Once a league answers, its live
news route is repacked into the frozen `contents` envelope, which is what the
tab parses. Checked on the device on 2026-12-06: the tab draws **THE LEAD**
with three articles from the NFL list (9m, 26m and 5h old) —
`capture/screens/scorecenter-headlines-the-lead-2026-12-05.png`, served by
`sport=nfl` (`"b":7857`). `capture/screens/scorecenter-headlines-tab-2026-12-05.png`
is from before the fix and shows the empty state.

One thing this route taught: some Akamai edges answer a good site API URL with
`403` and an `Access Denied` page while other edges serve it, so a `403` there is
retried once on the second site API name (`site.web.api.espn.com`, a different
address pool) before it counts as a miss. Without that, all seven leagues in the
walk can answer `403` and the tab draws the empty state again. Measured
reference is in [docs/PROTOCOL.md](docs/PROTOCOL.md#the-403-that-is-not-about-the-request).

## Driving the app from a shell

Touch injection is dead on 6.1.3 (SimulateTouch's `stouch` needs an iOS 9
symbol; hand-made IOHID digitizer events from a root CLI are ignored), so
[tools/remote](tools/remote/README.md) is a development tweak that runs inside
the app instead and drives its UIKit objects from a command file in
`Documents/`. It can switch tabs, open the drawer, change sport, open a game
card and screenshot the window — `cards` / `card 0` are how the detail screen
below was reached without touching the phone.

## Requirements

* A jailbroken device on **iOS 6**.
* The **ESPN ScoreCenter** app, 3.2 (386). It is no longer on the App Store; get
  it with [Veteris](https://repo.victorlobe.me/).
* **Mobile Substrate**.

## Install

1. In Cydia, add the source `https://kerthmfy.github.io/repo/`.
2. Install **ESPN Revival**.
3. Open ScoreCenter, use it for a minute, then pull the log:
   `espn-revival/tweak/pull-log.sh <device-ip>`.

## Build

Theos with the iOS 6.1 SDK. Theos does not accept paths with spaces, so
`stage-build.sh` copies the tweak to `/tmp` first.

```shell
cd tweak
./stage-build.sh                    # release .deb, from a space-free path
clang -fobjc-arc -framework Foundation tests/router_test.m -o /tmp/rt && /tmp/rt
```

`-marm` is mandatory (see the Makefile): a Thumb-2 build puts even pointers in
`__mod_init_func`, iOS 6 dyld calls them as ARM, and the app dies with SIGILL
before `main()`.

## Logo

`assets/` holds the tweak's mark: the ESPN wordmark over an LED dot board
spelling **SC**, on the app icon's oxblood field and diagonal hatch. It is
drawn, not painted — `python3 assets/make_logo.py` regenerates
`logo-1024.png` and the 180/120/114/60 px sizes from the same code, with Pillow
and system fonts only, so the thing is reproducible instead of a one-off.

![ESPN Revival logo](assets/icon-180.png)

The 60 px version ships inside the package as `/Library/ESPNRevival/logo.png`;
that is the file `control`'s `Icon:` points at, so Cydia draws the same mark in
the package list.

## Not affiliated with ESPN

No app binaries are included. The ScoreCenter app and its data belong to ESPN.
This is a hobby project to keep an app you already own working on old hardware.
