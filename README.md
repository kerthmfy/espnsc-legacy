<p align="center"><img src="assets/icon.png" width="128" alt="RE-SPN icon"></p>

# RE-SPN

RE-SPN is a tweak that answers the app's old requests on the device itself, using ESPN's own JSON as the source.

Not affiliated with ESPN.

## What works

- Home, the drawer and every sport's scoreboard, with team logos (signed out, the
  iPad's Home is its myESPN panel, so the app opens on the NBA board instead;
  the drawer still opens every other sport, and the dead Sign In is hidden)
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

