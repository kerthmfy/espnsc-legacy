# RE-SPN

Brings the **ESPN ScoreCenter** app back to life on **iOS 6**.

ScoreCenter 3.2 asks `scores.espn.com` for everything it draws, and that host
now answers **403**. The same JSON is still served by **`www.espn.com`**, so this
tweak rewrites the host name inside the app and hands the app the upstream body
untouched. Where ESPN replaced a page with something a 2011 web view cannot draw,
the tweak draws that page itself from ESPN's own JSON.

## Status

Everything below is installed and running on a real **iPhone 4S (iOS 6.1.3)**:

| what | state |
|---|---|
| Home, the drawer, every sport's scoreboard | draws, with team logos |
| Headlines | lists ESPN's live articles |
| Videos | lists ESPN's live clips, and a tapped clip plays on the device |
| a game's STATS, RECAP and PREVIEW | rebuilt from ESPN's own game JSON |
| an article | rebuilt from ESPN's own story HTML |
| Standings | drawn from ESPN's own standings data |

The dead ad slot above the tab bar is gone, and the Videos tab fetches fresh
every time it is opened.

## Install

1. In Cydia, add the source `https://kerthmfy.github.io/repo/`.
2. Install **RE-SPN**.
3. Open ScoreCenter. To pull its log: `espn-revival/tweak/pull-log.sh <device-ip>`.

It needs a jailbroken device on iOS 6, Mobile Substrate, and the **ESPN
ScoreCenter** app 3.2 (386). The app is no longer on the App Store; get it with
[Veteris](https://repo.victorlobe.me/).

**Settings > RE-SPN** shows the mark and the acknowledgement. There is
nothing to switch: every route is fixed, and the page only credits the work.

## What gets rewritten

Only the dead host names, and the pages ESPN stopped drawing:

| the app asks | it is dialed as |
|---|---|
| `scores.espn.com/...` | `www.espn.com/...` |
| `scores.espn.go.com/...` | `www.espn.com/...` |
| `w88.m.espn.go.com/...` | `www.espn.com/...` |
| `/esi/scorecenter/feed.esi?...` | `sportscenter.api.espn.com/.../scfeed` |

Path and query are kept exactly, and the scheme is forced to plain `http` — what
the app speaks anyway, and what avoids TLS on a 2011 baseband. Every other host
passes through untouched; a logo a busy edge drops is retried once on the other
CDN name.

The page routes are answered by the tweak itself: **STATS**, **RECAP** and
**PREVIEW** for a game, a **video**, an **article**, and **standings**. The route
table, the payloads and the measurements are in
[docs/PROTOCOL.md](docs/PROTOCOL.md); what is left is in
[docs/ROADMAP.md](docs/ROADMAP.md).

## Build

Theos with the iOS 6.1 SDK. Theos does not accept paths with spaces, so
`stage-build.sh` copies the tweak to `/tmp` first.

```shell
cd tweak
./stage-build.sh                     # release .deb, from a space-free path
clang -fobjc-arc -framework Foundation tests/router_test.m -o /tmp/rt && /tmp/rt
```

`-marm` is mandatory (see the Makefile): a Thumb-2 build puts even pointers in
`__mod_init_func`, iOS 6 dyld calls them as ARM, and the app dies with SIGILL
before `main()`.

## Logo

`assets/` holds the tweak's mark: an LED dot board spelling **SC** with a dot
heart under it, on the app icon's oxblood field and diagonal hatch. It carries no
type at all — no ESPN wordmark, since this tweak is not ESPN. The letters are
hand-set dot matrices, so they stay readable at 60 px. `python3
assets/make_logo.py` redraws `logo-1024.png` and the 180/120/114/60 px sizes
from the same code, with Pillow only.

![RE-SPN logo](assets/icon-180.png)

The mark is served from the repo site as `/repo/assets/icons/respn.png`, which is
the file `control`'s `Icon:` points at, so Cydia draws it in the package list. The
same 60 px mark ships in the package as `/Library/RESPN/logo.png`, next to the
fixtures.

## Not affiliated with ESPN

The ScoreCenter app and its data belong to ESPN. This is a hobby project to keep
an app you already own working on old hardware.
