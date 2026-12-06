<p align="center"><img src="assets/icon.png" width="128" alt="RE-SPN icon"></p>

# RE-SPN

Brings the ESPN ScoreCenter 3.2 app back to life on iOS 6.

RE-SPN is a MobileSubstrate tweak that answers the app's old requests on the
device itself, using ESPN's own JSON as the source. ScoreCenter asks
`scores.espn.com` for everything it draws, and that host now answers **403**; the
same JSON is still served by **`www.espn.com`**. Where ESPN replaced a page with
something a 2011 web view cannot draw, the tweak draws that page itself. Its mark,
an LED dot board spelling SC with a dot heart under it, is drawn by
`python3 assets/make_logo.py`.

Not affiliated with ESPN.

## What works

- Home, the drawer and every sport's scoreboard, with team logos
- Headlines, from ESPN's live news
- Videos: ESPN's live clips, and a tapped clip plays on the device
- A game's STATS, RECAP and PREVIEW, rebuilt from ESPN's own game JSON
- An article, rebuilt from ESPN's own story HTML
- Standings, drawn from ESPN's own standings data
- Settings > RE-SPN, which shows the mark and the acknowledgement

Removed: the dead ad slot above the tab bar. The Videos tab is fetched fresh
every time it is opened.

## Requirements

- A jailbroken device on iOS 6 with Mobile Substrate
- The ESPN ScoreCenter app 3.2 (386). It is no longer on the App Store; get it
  with [Veteris](https://repo.victorlobe.me), which downloads old app versions
  with your Apple ID
- PreferenceLoader, which lists the Settings page; Cydia installs it with the package

Tested on an iPhone 4S and an iPad 2, both on iOS 6.1.3.

### Settings

There is nothing to switch. The page shows the mark, the version and the
acknowledgement, because every route is fixed in code.

## Install

1. In Cydia, add the source `https://kerthmfy.github.io/repo/`.
2. Install **RE-SPN**.
3. Open ScoreCenter. To pull its log: `respn/tweak/pull-log.sh <device-ip>`.

## Build

Theos with the iOS 6.1 SDK. Theos does not accept paths with spaces, so
`stage-build.sh` copies the tweak to `/tmp` first.

```sh
cd tweak
./stage-build.sh                      # release .deb, from a space-free path
clang -fobjc-arc -framework Foundation tests/router_test.m -o /tmp/rt && /tmp/rt
```

`-marm` is mandatory (see the Makefile): a Thumb-2 build puts even pointers in
`__mod_init_func`, iOS 6 dyld calls them as ARM, and the app dies with SIGILL
before `main()`. How the app talks to its old servers, and how each route is
answered now, is in [docs/PROTOCOL.md](docs/PROTOCOL.md).
