<p align="center"><img src="assets/icon.png" width="128" alt="RE-SPN icon"></p>

# RE-SPN

RE-SPN is a tweak that answers the app's old requests on the device itself, using ESPN's own JSON as the source.

Not affiliated with ESPN.

## What works

- Home, the drawer and every sport's scoreboard, with team logos (signed out, the
  iPad's Home is its myESPN panel: the scores are one sport down in the drawer)
- Headlines, from ESPN's live news, on both apps: the iPad's board
  swaps its July 2015 payload items for the live ones
- Videos: ESPN's live clips, and a tapped clip plays on the device; the
  iPad's tiles draw their posters from the live CDN
- A game's STATS, RECAP and PREVIEW, rebuilt from ESPN's own game JSON
- An article, rebuilt from ESPN's own story HTML, on both apps: a
  tapped headline is a reader page, not ESPN's website
- Standings, drawn from ESPN's own standings data, on both apps: the
  iPad's panel is a page of this tweak's, not the payload's text


## Requirements

- A jailbroken device on iOS 6 with Mobile Substrate
- The ESPN ScoreCenter app 3.2 (386) on iPhone, or ScoreCenterXL 3.1.3 on iPad.
  get either with [Veteris](https://repo.victorlobe.me)
- PreferenceLoader, which lists the Settings page; Cydia installs it with the package

Tested on an iPhone 4S and an iPad 2, both on iOS 6.1.3. The package carries two
dylibs: **RE-SPN** for the iPhone app and **RE-SPNPad** for the iPad app, each
loaded only into its own.


## Install

1. In Cydia, add the source `https://kerthmfy.github.io/repo/`.
2. Install **RE-SPN**.
3. Open ScoreCenter.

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
answered now, is in [docs/PROTOCOL.md](docs/PROTOCOL.md); how one of these jobs
was done, command by command, is in [docs/WALKTHROUGH.md](docs/WALKTHROUGH.md).
