# ESPN ScoreCenter — wire protocol

Two halves. **App side** is recovered from the binary and the probe log, never
guessed. **Source side** is measured live, route by route.

Status as of 2026-12-05: step 1. `tweak/Tweak.xm` rewrites the dead host names
to `www.espn.com` and relays ESPN's own JSON untouched — no synthesizer.
`tweak/ESPNRouter.h` holds the mapping, `tweak/tests/router_test.m` runs it.

---

## The app's route table

The app never hardcodes a path. At launch it asks `startup`, which names its
`bootStrapURL` (`.../allsports/scorecenter/main`), and `main` carries a 1 MB
`urlFormats` dictionary that is its entire address book. The entries that
matter:

| format | template |
|---|---|
| `dashboard` | `http://scores.espn.com/allsports/scorecenter/dashboard?[uri]` |
| `dashboardTop` | `http://scores.espn.com/esi/scorecenter/feed.esi?sport=top&teams=[teams]&games=[games]` |
| `macro` | `http://scores.espn.com/allsports/scorecenter/details?[uri]` |
| `singlemacro` | `http://scores.espn.com/allsports/scorecenter/event/build?[uri]` |
| `videoMacro` | `http://scores.espn.com/allsports/scorecenter/content/build?contentId=[id]` |
| `aboutSC` | `http://scores.espn.com/allsports/scorecenter/aboutscorecenter?...` |
| `general` | `http://scores.espn.com/allsports/scorecenter/[uri]` |
| `favorites` | `http://www.espn.com/composer/myespn?siteId=3` |
| `story`, `gamecast` | `http://m.espn.com/...` |
| `alerts` | `http://api.espn.com/alerts/app/library/[uri]` |
| `team`, `scoreboard`, `flag`, … | `https://a.espncdn.com/combiner/i?img=…[logo]…` |

Launch order: `startup` → `main` → per-screen `dashboard`. So the scoreboard is
**`dashboard?sport=<slug>`**, not the v1 `/events` route; `[uri]` is a query
fragment such as `sport=nfl` or `sport=nfl&date=20260906`, supplied by the menu
JSON in the same document.

### Host swap (what `tweak/ESPNRouter.h` does)

| dialed by the app | answers today | served from |
|---|---|---|
| `scores.espn.com/allsports/…` | `403` (CloudFront, origin gone) | `www.espn.com/allsports/…` → 200 |
| `scores.espn.go.com/allsports/…` | DNS / redirects away | `www.espn.com/allsports/…` → 200 |
| `w88.m.espn.go.com/…` | DNS `0.0.0.0` | `www.espn.com/…` |
| `/esi/scorecenter/feed.esi?…` | an ESI **template**, not JSON | `sportscenter.api.espn.com/apis/v1/sportscenter/scfeed?…` → 200 JSON |

`feed.esi` is the only route that needs a substitution. `www.espn.com` returns
the template's source (`Content-Type: text/esi`), and the template's first branch
is `$set_redirect('http://sportscenter.api.espn.com/apis/v1/sportscenter/scfeed?'
+ QUERY_STRING)`. Calling that endpoint ourselves returns the `dashboard` +
`myEvents` envelope the Home tab expects, with no ESI engine involved.

### Scorecard, measured with `ScoreCenter/3.2 CFNetwork/609 Darwin/13.0.0`

| path | `scores.espn.com` | `www.espn.com` |
|---|---|---|
| `/allsports/scorecenter/startup` | fail | **200** 531 B |
| `/allsports/scorecenter/main` | `403` | **200** 1 008 595 B |
| `/allsports/scorecenter/dashboard?sport=nfl` | `403` | **200** 55 380 B |
| `/allsports/scorecenter/dashboard?sport=mlb` | `403` | **200** 22 006 B |
| `/allsports/scorecenter/dashboard?sport=top` | `403` | **503** |
| `/allsports/scorecenter/dashboard/build?sport=top` | `403` | **503** |
| `/allsports/scorecenter/dashboard/build?sport=nfl` | `403` | **200** 55 325 B |
| `/allsports/scorecenter/event/build?eventId=…` | `403` | **200** 6 B (`{}`) |
| `/esi/scorecenter/feed.esi?sport=top` | ESI source | ESI source; via scfeed **200** 230 B |

### Scoreboard payload

`dashboard` is **not** the v1 envelope. The scores sit in sections:

```
{ "dashboard": {
    "omniture", "ads", "subNav": {"jumperNav"},
    "sections": [ { "type":"events", "header":"Scores", "macroGroup",
        "refresh":{...},
        "contents": [ { "contents": [ tile… ] } ] },
      { "type":"videos" }, { "type":"headlines" }, { "type":"webview" } ] },
  "isValid", "timeStamp" }
```

A tile carries `statusType` (`"3"` in the final sample), `gameType`, `note`,
`tv`, `macro` (`format:"macro"`, `uri:"sport=nfl&id=401873096"`), `buttons[]`
whose `link.format` is `gamecast`, and `share.text` such as
`"NFL: FINAL - CHIEFS 17 RAMS 10"`. The tile composes its own score string, so
the tweak never formats one: it relays the JSON.

Weak spots: `sport=top` is **503** on `www.espn.com`, and `scfeed` answers
`{"dashboard":{}}` when nothing is live.

### What ScoreCenter 3.2 actually asks (device log, 2026-12-05)

Captured on an iPhone 4S, iOS 6.1.3, with the tweak installed. The live app uses
`v3/` routes, which are **not** in `main`'s `urlFormats` table — those are the
older `dashboard?[uri]` form — so the v3 paths were only learned here:

| request | status | bytes |
|---|---|---|
| `scores.espn.go.com/allsports/scorecenter/startup?lang=en&timeOffset=480&version=v3` | 200 | 553 |
| `scores.espn.com/allsports/scorecenter/main?version=v3&lang=en&timeOffset=480` | 200 | 1 010 354 |
| `scores.espn.com/allsports/scorecenter/v3/dashboard?sport=top&lang=en&timeOffset=480` | 200 | 1 329 |
| `scores.espn.com/allsports/scorecenter/main/openNotifications?platform=ios&osVersion=6.1.3&deviceType=handset` | 200 | 200 |
| `scores.espn.com/allsports/scorecenter/v3/events?sport=top&lang=en&timeOffset=480` | **503** | 7 939 |
| `w88.m.espn.go.com/b/ss/wdgwespmascapps,wdgwespma/0/OIP-2.2.0/...` | 404 | 94 783 |
| `api.espn.com/alerts/app/library/getUserPrefKeys?apikey=…` | 404 | 97 |
| `ad.doubleclick.net/adx/m.app.espn.us.sc.top/events;…` | 404 | 43 |
| `a.espncdn.com/combiner/i?img=/i/teamlogos/nfl/500-dark/scoreboard/<team>.png&w=40` | 200 | 0.9–2 KB ×10 |

### Home probe, with the winning league cached

A full walk is up to seven requests, so the league that answered is remembered
for **ten minutes** in process memory (`kESPNTopLeagueTTL`); an app restart
clears it. Cold order is `sport=top` (dead, 503) then the leagues in
`ESPNTopFallbackLeagues()`; warm order is the cached league first, the rest
still queued behind it. A cached league that answers with an empty board falls
straight through to the full walk, and the new winner is cached instead.

The cached path drops the dead `sport=top` candidate entirely, so a warm Home
load is one request. Device run, one process, Home loaded twice:

```
+ 4.4s  200  24153b  attempts=2  served by sport=nfl    (cold: top->503, nfl)
+27.6s  200  24153b  attempts=1  served by sport=nfl    (warm: straight to nfl)
```

Two things that only the device showed:

* `w88.m.espn.go.com` is real but it is the **Omniture analytics** beacon
  (`/b/ss/...`), not an API. Rewriting it to `www.espn.com` turns it into a
  harmless 404; leaving it alone would stall on a dead DNS name instead.
* `v3/events?sport=top` is the Home feed and the only slug ESPN dropped. The
  tweak's second candidate rewrites it to `sport=nfl`, which is why the ten NFL
  logos appear: the app parsed the payload and built five game tiles.
* `v3/headlines/build?sport=top` is the Headlines tab's version of the same
  dead slug, and gets the same walk, with a cache slot of its own
  (`ESPNTopRouteKey` returns `headlines` vs `events`). The "No headlines
  currently available" screen predates that fix.

### v3 events payload (the scoreboard)

```
{ "contents": [ { "header": "…",
    "contents": [ { "uid", "type", "statusType","gameType","status":"Final",
      "gameDate", "note", "tv", "sport", "macroHeader",
      "macro": { "format":"macro", "uri":"sport=nfl&id=401873096" },
      "competitors": [ { "uid":"28:12","score":"17","winner":"false",
                          "record":"9-3","name","displayName","location",
                          "color":"#BE1415",
                          "logo":{"logoFormat":"scoreboard","logo":"kc"} } ],
      "buttons", "share": {"text","url"}, "ads", "omniture" } ] } ],
  "refresh": { "refreshIn": 120, "url": "http://scores.espn.com/…&scope=current&update" } }
```

`statusType` `"3"` is final, `"2"` in progress, `"1"` pre-game (same encoding as
`status.id` in the v1 feed). `competitors[]` order is home/away as returned; the
tile's own `share.text` is the composed scoreline. `refresh.url` points back at
`scores.espn.com`, so the refresh path is rewritten by the same rule.

### Game detail — the macro screen

Tapping a card pushes `ESPNSCMacroViewController`, built with
`initWithEvent:adData:` from the event model the card already holds. The card is
an `ESPNSCMicroView` inside an `ESPNSCEventsCell`; the cell's `touchesEnded:`
hands the event to its delegate with `eventsCell:didSelectEvent:`. A row
selection does **not** open it.

Measured on the device 2026-12-05 for `46:401909450` (PHI @ ATL), every request
`200`:

| request | status | bytes |
|---|---|---|
| `scores.espn.com/allsports/scorecenter/details?sport=nba&id=401909450&lang=en&timeOffset=480` | 200 | 6 374 |
| `scores.espn.com/allsports/scorecenter/v3/util/css` | 200 | 8 603 |
| `a.espncdn.com/combiner/c?js=jquery-1.7.1.js` | 200 | 139 215 |
| `a.espncdn.com/mobile/apps/libraries/js/linklanguage/v10/ios.js` | 200 | 8 139 |
| `a.espncdn.com/combiner/i?img=/i/teamlogos/nba/500-dark/scoreboard/{phi,atl}.png&w=70` | 200 | 2.8–3.6 K |

`details` is the `macro` format from `urlFormats` and is already served by the
host swap; the other three are the recap `UIWebView`'s own assets, untouched by
the tweak.

The bar under the score is `ESPNSCMacroButtonsView`, built with
`initWithFrame:buttons:` from the tile's `buttons` array and rebuilt by
`setButtons:`. Its entries are: `gamecast` (RECAP, STATS, and the pre-game
PREVIEW all resolve to it), an empty-format entry (`TICKETS`, a
`http://m.espn.com/…/tickets` page), a `PickCenter` entry that carries **no**
`format` at all but a share URL pointing at `insider.espn.com`, and a `watch`
entry for video. Only `gamecast` is answered by the tweak, so only it is kept,
and `setupButtons`' `alertsButton` is hidden — alerts register through
`api.espn.com/alerts`, which answers `404`. The screen draws the score, the quarter line and Game Leaders from
`details` alone.

The **STATS** button is a different story: it swaps in a modal web view pointing
at

```
http://m.espn.com/nba/gamecast?gameId=401909450&appsrc=sc&gcSection=boxscore&lang=en&timeOffset=480
```

which answers `200` with 742 KB — a 2026 ESPN web app that then pulls ~100
`cdn1.espn.net/fitt/<hash>-release-12-03-2026.2.0.6184/…` chunks, a 2.8 MB JS
bundle and `dcf.espn.com` ad bootstrap. On iOS 6 it renders blank. That route is
outside the revival's scope as it stands: the `scores.espn.com` side is fine, the
page served behind it is simply newer than the device's web view (see
`capture/screens/scorecenter-stats-gamecast-blank-2026-12-05.png`).

---

### iPad app 3.1.3, 2026-12-06

The iPad build (`com.espn.ScoreCenterXL`, 3.1.3 build 82, ipadOS 6.1 SDK,
`UIDeviceFamily` 2) is a different code line, and it needs nothing extra from the
tweak: the plain host swap covers every route it asks. Measured with the tweak
installed on an iPad 2 (iOS 6.1.3):

| the app asked | result |
|---|---|
| `sports.espn.go.com/allsports/scorecenter/startup` | 200, 531 B |
| `scores.espn.com/allsports/scorecenter/main` | 200, 1 008 616 B |
| `scores.espn.com/allsports/scorecenter/dashboard?sport=nba` | 200, 25 100 B |
| `scores.espn.com/allsports/scorecenter/standings/build?sport=nba` | 200, 4 117 B |
| `scores.espn.com/allsports/scorecenter/headlines/modules/chf` | 200, 4 237 B |
| eight `a.espncdn.com/.../teamlogos/nba/.../w=30` | 200 |
| `/esi/scorecenter/feed.esi?sport=top&teams=&games=` | the ESI template redirects to `sportscenter.api.espn.com/.../scfeed`, which answers a myEvents envelope with no teams |

Routes are the older ones — `dashboard` and `standings/build`, with no `v3/`
route at all — and the classes are its own: `ETR` prefix, `ESPNSCScoreboardMicroView`,
`ESPNSCPanel` (SCORES, VIDEOS and STANDINGS in a horizontal pager),
`ESPNSCAuthenticatedPanel`. The iPad draws the NBA board with live finals
(CELTICS 117 – PISTONS 103, GRIZZLIES 102 – TRAIL BLAZERS 88,
`capture/screens/scorecenter-ipad-nba-2026-12-06.png`). Signed out, its Home is the
myESPN panel and says "Sign in to sync your favorite Teams and Sports", which is
the app's own empty state, not a miss: the ESI feed it draws that panel from has
no teams or games in its query. The panels page horizontally, which a root shell
cannot swipe, so VIDEOS and STANDINGS on the iPad are the one thing not walked.

The grey the iPad shows is a flat **768×66 pt band** at the bottom of its window
(measured on 2026-12-06: rows 958–1023 pt are flat `#555555` from x 0 to x 767,
under every board). It is not a view: the band is the *container's* own
background. The tree, dumped from the device on 2026-12-06:

```
ESPNSCScoreboardMicroViewContainer  {0,0}   768×960
  ESPNSCScoreboardMicroView          {0,46}  768×848   (pager, content 1470 wide)
    ESPNSCPanel (scores)             {0,0}   731×848
    ESPNSCPanel (videos)             {731,0} 252×848
    ESPNSCPanel (headlines)          {983,0} 247×848
    ESPNSCPanel (standings)          {1230,0} 240×848
```

So the board sits 46 pt down and 66 pt up from the container's bottom: the band
is the container showing through. It is **not** removed by a class hook: the
iPad app's classes load in bundles after a dylib is injected, so no hook on them
attaches (a Logos hook on `ESPNSCScoreboardMicroViewContainer` never attached,
and a run-time hook taken with `method_setImplementation` never ran either).

Instead it is fixed by frame, from the dylib's own request callbacks, because the
container and the board are both in the window by then. Since 1.4.0 **RE-SPNPad**
runs PadFitBoard over the window after each request the board makes (three times,
at 0.2 s, 1.0 s and 1.8 s, because the app lays its frames out again on each tab
change): the board and its panels (and the panel content) take the band's height,
so the board fills the window, and the three panels take a third of the screen
each (256 pt), laid out from the scores page's own 731, so the split view fills
the width instead of ending 29 pt short at the right. The pager's content grows
to 1499, and when the panels are in view the pager is put at 731, so they start
at the screen's edge rather than 29 pt along it. Verified on the iPad on
2026-12-06: the split view now reads VIDEOS | HEADLINES | STANDINGS at 0, 256 and
512, and the board runs to the window's bottom.

Since 1.0.0 the iPad has its own dylib, **RE-SPNPad**, filtered on
`com.espn.ScoreCenterXL` alone, and the iPhone's **RE-SPN** is filtered on
`com.espn.ScoreCenter` alone: one package, two dylibs, nothing answering for the
other app. RE-SPNPad runs the same host swap for the older routes (a new
`dashboard?sport=nba` request answered 200, 25 100 B after the split). 1.0.0 hid
the app's dead sign-in surfaces; 1.2.0 un-hid them again, because signed out the
myESPN panel *is* the Home, and hiding it left a flat grey screen instead of a
screen with a sign-in. The **Sign In** panel stays, and the nav bar's **SIGN IN**
button opens ESPN's own login page, which no longer loads (see *Sign in* below).

Since 1.9.8 RE-SPNPad selects a sport in the drawer 2.5 s after launch, with
the same `selectRowAtIndexPath` a row tap makes (section 2 is the sports list),
and closes the drawer again; 1.9.9 makes it the NBA, found by the row's name
(MLB, NFL, NBA, NHL, PGA and NASCAR are the six, and its place is a fallback). Signed out, the app's Home is the myESPN
panel, which has nothing to draw, and the app does not restore the sport it last
had after a hard restart either, so without this the app opened on a flat grey
page; with it the app opens on a board. (1.1.0 had the same pick, 1.2.0 dropped
it, and 1.9.8 brings it back at the user's request: a sport tapped in the drawer
draws its board as before.)
Measured on the iPad on 2026-12-06, one run of 75 requests: the boards for
`dashboard?sport=mlb` and `dashboard?sport=auto&groupId=2` both answered 200, a
game's `details?sport=auto&id=202602044256` answered 200 (4 702 B),
`standings/build` answered 200, `headlines/modules/chf` answered 200 and the team
logos answered 200. So the app draws.

The app does not restore the board after a hard kill: relaunched with
`killall -9` (its process is `ScoreCenter`, not `ScoreCenterXL`), it opens on the
myESPN panel, which signed out draws as a flat grey field — the panel's own
content is a 0×0 `ESPNSCAuthenticatedPanel` — so a sport is picked in the drawer
by hand. Two things the log shows are dead weight: the `sz=768x66`
DoubleClick ad slot answers `-1004` (768×66 is exactly the band under the board,
which PadFitBoard now fills), and the `media.video-cdn.espn.com` posters answer
`-1001` after about 6.5 s, which is the short leash working. A few
`teamlogos/auto/2/500/45.png`, `60.png` and `97.png` answer `404`: those racing
series have no logo, and a tile draws without one.

The auto board has no site path of its own. The iPad asks its headlines and
standings with `sport=auto`, which is its **NASCAR Cup Series** board (the menu
calls it `sport=auto&groupId=2`; the board's own title is "NASCAR Cup Ser…").
`racing/auto`, `racing/nascar`, `racing/indycar`, `racing/formula-e` and
`racing/nhra` all answer `200` with 56 B — `{"name":"","abbreviation":"",
"children":[],"seasons":{}}`, nothing to draw.

`racing/nascar-premier` is the Cup Series path: `205 633` B of standings, Kyle
Larson on top, so since 1.3.0 `auto`, `nascar` and `racing` are mapped to it.
`racing/f1` is kept as `f1` (`269 705` B of standings, Kimi Antonelli on top;
`racing/nascar-premier/news` answers `200` with 246 B, no headlines, where
`racing/f1/news` has 12). Measured on the iPad on 2026-12-06: with the map the
board asks `standings/build?sport=auto` and is handed
`site.api.espn.com/apis/v2/sports/racing/nascar-premier/standings`, `200` with
`205 633` B where it used to time out at `-1001`, and the board draws NASCAR's
2026 races (Clash at Bowman Gray through Texas) under the season strip. Its scores
come from `dashboard?sport=auto&groupId=2`, which answers `200` (64 176 B).

### The iPad's videos and Cold Hard Facts, 2026-12-06

The board's Videos section is live: its titles and dates are current and its
links carry the clip ids. Its posters are not: every `image.uri` is on
`media.video-cdn.espn.com`, which answers `504` after 42 s from the desktop and
`-1001` after 6.5 s on the device, so every tile drew black with a play button.
The same file answers on the clip API's CDN, which is where a clip's `thumbnail`
and `posterImages` live:

| asked | answers |
|---|---|
| `media.video-cdn.espn.com/images/wsc/2026/1206/42c6…/42c6….jpg` | `504` after 42 s |
| `espnmedia-cdn.akamaized.net/espn/media/common/wsc/2026/1206/42c6…/42c6….jpg` | `200`, 164 771 B, 0.1 s |

Since 1.9.0 RE-SPNPad points each item's `image.uri` at that copy, with the
same host-and-prefix swap and plain http. Measured on the iPad: the Videos panel
draws its frames (`capture/screens/scorecenter-ipad-videos-2026-12-06.png`), and a
tapped clip opens `m.espn.com/general/video?vid=<id>`, which is answered with
the clip page (see above), whose `<video>` takes the clip's HLS playlist
(`cmp-espn.media.dssott.com/.../playlist.m3u8`, `200` over http, 2 731 B; its
variants answer `200`/569 B and its segments `200`/177 848 B). A 6.1.3 web view
draws a `<video>`'s poster but no control until it is tapped, and on the iPad that
read as "no way to play it": since 1.9.2 the poster carries a play button of its
own (a CSS circle with a triangle over it) that links to the clip's plain mp4
(`espnmedia-cdn.akamaized.net/espn/media/16x9/.../….mp4`, `206` over http), so a
tap opens the device's player either way. The poster is the clip's own
`posterImages.default.href` (`200`, 29 835 B, 576×324), not the thumbnail.

Why the iPad needed that where the iPhone did not: the iPhone's web view shows the
`<video>`'s own native controls and plays the HLS on a tap (that is the
`capture/screens/scorecenter-video-page-2026-12-06.png` page), while the iPad
app's macro web view draws the poster and never puts the video's native control on
screen, and its `webView:shouldStartLoadWithRequest:navigationType:` swallows a
link out of the page — so a button that navigated to the mp4 was a dead tap, and
the page's own `play()` (tried in 1.9.3) did not start it either: that web view
does not run the page's script. So since 1.9.4 the clip is not left to the web
view at all. A tap on a clip already opens its page, and that is the gesture the
device needs: when the clip's JSON arrives, RE-SPNPad hands its HLS to the app's
own `MPMoviePlayerController` (the class the app already carries, measured in its
binary) and opens it fullscreen over the page, which stays behind it.

That player first showed a **black screen**, and the reason was this protocol
itself: it intercepts every request, media included, and the AVFoundation loads a
playlist and its segments on a thread of its own, where a connection started by
the protocol is never serviced — the same shape as the story page's `-1001`. Since
1.9.5 `canInitWithRequest:` passes a `.m3u8`, a `.ts` and an `.mp4` straight
through to the device's player, untouched, like the iPhone's web view already does
for its own media. Its `view` was also put into the app's window, which left the
app looking at a black movie view with the player's own fullscreen window behind
it and no way back; since 1.9.6 only the player's own fullscreen window is used,
with its own Done button.

The **Cold Hard Facts** cell is the app's own Coors Light module, and it is
static: every request to `headlines/modules/chf` answers the same 4 166-B page
with the same 2015 fact ("On Leap Day, Russell Westbrook recorded his 20th
triple-double…"), and the dashboard's own fact item says "The Bulls' Pau Gasol
scored his ninth career triple-double…", also from 2015. There is no live source
for it, so it is dead weight: since 1.9.0 the item is dropped from the board's
Headlines section, and the panel shows only live stories.

### The iPad's story and clip pages, 2026-12-06

A tapped headline opens ESPN's own mobile page, not a view of the app's: the
app's `urlFormats` maps the `story` format to `http://m.espn.com/mobile/story?[uri]`
and the headline item carries `uri` `storyId=<id>&appsrc=sc`. Measured on the iPad
on 2026-12-06, a tap asked
`m.espn.com/mobile/story?storyId=50700614&appsrc=sc&lang=en&timeOffset=480`,
and that host answers today with ESPN's 2026 website (`200`, 287 070 B), which a
6.1.3 web view cannot draw: it goes nowhere.

Since 1.8.0 RE-SPNPad answers that page itself. The route is the one the router
already knows (`ESPNIsStoryPageURL` / `ESPNStoryAPIURL`, and
`ESPNIsVideoPageURL` / `ESPNVideoClipAPIURL` for `m.espn.com/general/video?vid=`),
and the page is the iPhone's: `ESPNStoryHTML` and `ESPNVideoHTML` moved into
`tweak/ESPNPages.h`. Measured against the same story's JSON
(`content.core.api.espn.com/v1/sports/news/50700614`, `200`, 5 873 B), the page is
3 985 B: a STORY bar, the headline, the date in words, and the story's HTML with
its `<a>` tags stripped, because those links lead to espn.com and a tap on one
would leave the reader for the same dead end. A wide page (the iPad) gets the
reader's type and measure through `@media (min-width:480px)` — 16 px on a 640-pt
column, where the iPhone's 320-pt page keeps 12 px.

### The iPad's headlines, 2026-12-06

The iPad's board carries its headlines in the *dashboard* payload (its third
section, `type: headlines`), and those are frozen too: measured on 2026-12-06,
every NBA item is from July 2015 (`itemDate` `2015-07-15T22:07:43Z`). Since
1.7.0 RE-SPNPad fetches the live news for the board's league and replaces the
section's items with it, keeping the app's own Cold Hard Facts cell after the
first story. Four of the nine leagues' boards carry no Headlines section at all
(measured 2026-12-06: NCAAF, NCAAM, EPL and LaLiga, where NFL, NBA, MLB, NHL
and MLS do), and their panel would stay empty; since 1.9.7 the section is added
in the app's own shape when it is missing. An item's `lastModified` is put in the
app's own words ("Sunday, December 6, 2026") because the cell prints it
verbatim, where the site API sends an ISO date. Measured on the iPad: the board's
payload logged 22 526 B after
where it logged 25 048 B before, and the Headlines panel draws "Randle, Nets to
visit Giddey, Bulls" and the rest of December 6, 2026 with the Coors Light cell
still there (`capture/screens/scorecenter-ipad-headlines-2026-12-06.png`). Three
things this took:

* The news endpoint **refuses the iPad's user agent**: `200` with a desktop one
  (56 353 B) and `403`, 443 B, Akamai's "Access Denied", with the app's own
  (measured 2026-12-06), so the fetch sets a desktop one.
* Every request the tweak makes goes back through its own protocol, which re-dials
  a fresh request (no headers carried), so the user agent was dropped on the
  way. The fetch marks its request handled, and goes straight to the edge.
* A message to `nil` does not return `NSNotFound` from `rangeOfString:` but a
  zero range, so the Cold Hard Facts check matched story items with no
  `headline` too, and the old stories came back with them. The empty check
  comes first.

### The iPad's standings panel, 2026-12-06

That panel is a `UIWebView` of the app's, 341 pt wide in landscape (240 in
portrait, and a third of the screen either way), and it drew `standings/build`'s
answer as text: the site API's JSON. Since 1.5.0 RE-SPNPad builds the page the
iPhone draws from that JSON — one builder, `tweak/ESPNPages.h`, for both dylibs —
and answers the request with it and `Content-Type: text/html`. Measured on the
iPad: `standings/build?sport=mlb` logged 4 130 B after (the page) where it logged
165 175 B before (the payload), and the panel draws American League and National
League with `NYY 93 68 .578 4.5` and the rest
(`capture/screens/scorecenter-ipad-standings-page-2026-12-06.png`, against
`scorecenter-ipad-standings-json-2026-12-06.png` before it). Three things
this took:

* The upstream headers must lose `Content-Encoding`, `Content-Length` and
  `Transfer-Encoding`: NSURLConnection has already decompressed the body, and a
  web view told `gzip` crashed the app (`EXC_BAD_ACCESS` in WebKit) on the first
  page. The JSON endpoints never noticed, because they parse the bytes.
* A page laid out at `device-width` lays itself out at the **screen's** width in
  a 6.1.3 `UIWebView`, not at the view's frame: 768 pt in a 341-pt panel, so
  `TEAM` filled the panel and W, L, PCT and GB sat outside it. The page takes a
  width now, and the tweak passes the panel's own (`micro view width / 3`):
  `width=341,initial-scale=1`.
* Its racing table is picked from the payload, not from the sport: entries with
  `athlete` draw `POS DRIVER PTS` (`rank`, `championshipPts`), entries with
  `team` draw `TEAM W L PCT GB`.

## Fallback: the keyed v1 API still answers

Measured 2026-12-05, after the tables below were written. `api.espn.com` returns
`401` only when the query has **no `apikey`**. Send the key that is compiled into
ScoreCenter 3.2 (`uwdsx56xd2grh4hjs3xmpbkw`, found in the binary next to
`registerUser` / `getTeamGameAlerts`) and it answers `200` with the *native*
envelope:

| route | result |
|---|---|
| `/v1/sports?apikey=...` | `200`, 3 780 216 B — every sport, every league, with today's events |
| `/v1/sports/basketball/nba/events?apikey=...` | `200`, 7 759 B — 2 events |
| `/v1/sports/basketball/nba/news?apikey=...` | `200`, 475 161 B — 10 headlines |

Shape, which is what the app parses:

```
{ "sports": [ { "name","slug","id","uid",
    "leagues": [ { "name","slug","abbreviation","id","uid","groupId","shortName",
      "events": [ { "id","uid","date","season","timeValid",
        "competitions": [ { "id","uid","date","timeValid","stats","period","clock",
          "status": { "id","description","detail","shortDetail","state" },
          "competitors": [ { "type","score","homeAway","isWinner",
                              "team": {...} } ] } ] } ] } ] } ],
  "timestamp", "status" }
```

`score` is a **number** here, not the string `site.api.espn.com` returns, and the
winner flag is `isWinner`, not `winner`. The ScoreCenter 3.2 scoreboard does not
use this route (it uses `dashboard` above), but the schema matches the era and
is the fallback if `dashboard` ever goes the way of `scores.espn.com`.

---

## Source side — keyless fallback (measured 2026-12-05)

Base: `https://site.api.espn.com/apis/site/v2/sports/<sport>/<league>/`

### Required headers

```
Accept: application/json
User-Agent: Mozilla/5.0 (iPhone; CPU iPhone OS 6_1_3 like Mac OS X) ...
```

**The `Accept` header is not optional.** `football/nfl/scoreboard` answers
`403` (442 bytes) without it and `200` with it. All other leagues answered
without it during capture, but send it everywhere; it costs nothing and the
difference looks like an edge rule, not a per-league rule.

### The 403 that is not about the request

Some Akamai edges answer a perfectly good site API URL with `403` and
`Server: AkamaiGHost`, `Content-Type: text/html`, an `Access Denied` page and
an `errors.edgesuite.net` reference. Measured on the 4S on 2026-12-05 with the
same request, seconds apart:

```
football/nfl          ip=1.37.69.64     200  58 713
football/canada        ip=1.37.69.64     400     102   (not a league)
basketball/nhl         ip=23.54.155.140  403     437   Access Denied
site.web.api.espn.com  ip=52.35.197.213  200  58 713
```

So `site.api.espn.com` resolves to a pool of edges where some serve the route
and some refuse it, and the same payload is served on the second name,
`site.web.api.espn.com` (a different pool: `52.35.197.213`,
`184.36.193.166`, `32.184.150.82`). A `403` is therefore retried once on the
other name before the candidate counts as a miss; it is not the league saying
no. `https://` on that name does not work at all from iOS 6 (`000`, empty), so
the retry stays plain `http`.

### Endpoints

| route | path | size |
|---|---|---|
| scoreboard | `<sport>/<league>/scoreboard` | 15 KB – 255 KB |
| news | `<sport>/<league>/news` | 28 KB – 33 KB |

### League slugs (all verified 200)

| app league | sport path | league path | events | bytes |
|---|---|---|---|---|
| NFL | `football` | `nfl` | 14 | 254 550 |
| NCAA Football | `football` | `college-football` | 4 | 79 619 |
| NBA | `basketball` | `nba` | 2 | 51 314 |
| NCAA Basketball | `basketball` | `mens-college-basketball` | 2 | 39 206 |
| MLB | `baseball` | `mlb` | 16 | 83 929 |
| NHL | `hockey` | `nhl` | 4 | 122 941 |
| Premier League | `soccer` | `eng.1` | 7 | 90 232 |
| MLS | `soccer` | `usa.1` | 1 | 15 330 |
| LaLiga | `soccer` | `esp.1` | 1 | 16 433 |

Event counts are a snapshot of one day and will be 0 on quiet days. A route
must render an empty scoreboard for `n=0`, not fall back to a fixture: the
app's own empty state is the correct UI.

### Scoreboard schema (common across all nine)

```
{
  "leagues": [ { "id","uid","name","abbreviation","slug","season" } ],
  "season":  { "year","type","name" },
  "day":     "YYYY-MM-DD",              // absent on ncaam/mls/laliga sometimes
  "week":    { "number" },              // football only
  "events":  [ {
      "id","uid","date","name","shortName",
      "season", "week"?, "links", "venue"?, "weather"?,
      "status": {
        "clock","displayClock","period",
        "type": { "state":"pre|in|post", "completed", "detail", "shortDetail" }
      },
      "competitions": [ {
          "id","uid","date","startDate"?, "attendance"?, "timeValid",
          "neutralSite", "conferenceCompetition", "recent",
          "venue", "broadcasts"?, "tickets"?, "format"?, "notes"?,
          "competitors": [ {
              "id","uid","type","order","homeAway",
              "winner": bool?,             // absent before the game starts
              "score": "24",               // string, not a number
              "linescores": [ {"value": 7} ],   // football/basketball/hockey
              "records": [ {"type","summary"} ],
              "curatedRank": { "current" },      // college only
              "hits","errors",                   // baseball only
              "team": { "id","uid","abbreviation","displayName",
                        "shortDisplayName","name","location","color",
                        "alternateColor","logo" },
              "statistics", "leaders", "probables"
          } ]
      } ]
  } ]
}
```

Notes for the synthesizer:

* `competitors` is always 2 for team sports but is **not ordered** — the home
  side is the one with `"homeAway":"home"`, never index 1.
* `score` is a string. Transpose carefully; the 2012 UI right-aligns digits.
* `winner` is absent (not `false`) before a game starts. Treat absent as false,
  and do not render a "L" from it during `state:"pre"`.
* `status.type.state` is the only reliable live/pre/post flag. `completed` sits
  beside it and is redundant.
* Sports differ in detail: baseball adds `hits`/`errors`, college adds
  `curatedRank`, soccer adds `form`/`leaders`, hockey adds `probables`. Anything
  the app does not draw should be dropped in the tweak, not passed along.

### News schema

```
{ "header": "...", "link": {...},
  "articles": [ { "id","nowId","contentKey","dataSourceIdentifier","type",
                  "headline","description","lastModified","published",
                  "images":[{"url","width","height","caption"}],
                  "categories":[{"type","description"}],
                  "byline"?, "links": {...} } ] }
```

6 articles per league in the capture. `images[].url` is HTTPS on ESPN's CDN, so
the tweak fetches it and hands the app a plain-HTTP or cached image exactly as
imdb-revival does for TMDB posters.

### Refresh policy

* Live game in progress (`state:"in"`): the app's own refresh interval, floor
  15 s.
* All games `pre` or `post`: 60–120 s is enough; the data changes slowly.
* Cache per `<sport>/<league>` in `NSCachesDirectory`. Respect the app's own
  pull-to-refresh by bypassing the cache on an explicit reload.
* Never cache an empty scoreboard for long — the next tick may have games.

---

## App side

Recovered from the binaries and from the live bootstrap; the probe log now only
confirms it. Anything still unchecked is a question for the next device run.

### Identity — VERIFIED (read from the shipped binaries, 2026-12-05)

Two archives were downloaded and their `Payload/*.app/Info.plist` read with
`plistlib`; the values below are copied from those files, not from a list.

| build | `CFBundleIdentifier` | version | min iOS | SDK | arch |
|---|---|---|---|---|---|
| iPhone 3.2 (386) | **`com.espn.ScoreCenter`** | 3.2 / 386 | 5.0 | iphoneos6.0 | arm_v7 |
| iPad 3.1.3 | **`com.espn.ScoreCenterXL`** | 3.1.3 | 5.0 | iphoneos5.0 | arm_v7 |
| iPhone 2.4.0 (358) | `com.espn.ScoreCenter` | 2.4.0 / 358 | 3.1.3 | iphoneos5.0 | arm_v7 |

The iPhone id is stable across 2.4 → 3.2. The 4.0 rebrand to **SportsCenter**
(Nov 2013) shipped as an *update to the ScoreCenter app record*, so the iPhone
bundle id did not change; the display name did. Filter on the id, never on the
name.

- [x] Bundle id → `tweak/RESPN.plist` `Filter.Bundles`:
      `com.espn.ScoreCenter` (iPhone) and `com.espn.ScoreCenterXL` (iPad).
      The `.XL` suffix is the only difference, and it is the easy way to break
      the filter — a plain `com.espn.ScoreCenter` does not match the iPad app.
- [x] Version being revived: **3.2, build 386** — the last ScoreCenter-branded
      iPhone build, compiled against the iOS 6.0 SDK, so it is the native match
      for an iOS 6 device. 2.4.0 is the fallback if a device only has that.
- [x] iPhone/iPad. Both exist and are separate apps; the filter carries both.

### Hosts — from the 3.2 binary (3.2, build 386)

Only three hosts are in the executable, and one of them is the API:

| string | role | today |
|---|---|---|
| `http://scores.espn.go.com/allsports/scorecenter/startup` | `ESPNSCDefaultStartupURL` in Info.plist — the launch call | **301** → `www.espn.com/…/startup`, **200** JSON |
| `w88.m.espn.go.com` | a base name compiled into the app; not used by any of the 35 `urlFormats` in the live bootstrap | DNS → **0.0.0.0** |
| `http://espn.go.com`, `a.espncdn.com` | an in-app web view (link-language shim) and images | 301 / 200 |

Earlier notes in this file said `w88.m.espn.go.com` was the API base. That was
wrong, and the live bootstrap settles it: no path is ever built on `w88`, and
the scoreboard route is `scores.espn.com/allsports/scorecenter/dashboard`. The
real finding is the one in "The app's route table" above — that host is dead
while `www.espn.com` still serves its paths.

`api.espn.com` is not in the 3.2 binary either; it appears only inside the
`urlFormats` the app downloads at runtime, for `/alerts/app/library/`. The key
`uwdsx56xd2grh4hjs3xmpbkw` in the binary goes with the alert-registration
constants (`registerUser`, `getTeamGameAlerts`, `events`) and is still accepted
by that host today — see the fallback section.

No URL path literal exists in the executable: `URLWithFormat:andParameters:` on
`ESPNSCURLFactory` fills templates from `_urlFormats`, `NSDictionary`, fed by
`main`. That is why a strings dump shows a host and no routes, and why `main`
had to be fetched to get the table.

### Requests

Run the probe, then for each logged URL record: method, query keys, body,
response `Content-Type` the app expects (`application/json`? XML? plist?).

- [x] Scoreboard route: `dashboard?sport=<slug>`, where `<slug>` is `nfl`,
      `mlb`, `nba`, … straight out of the menu JSON. Named by slug, not by id.
- [x] News: a `headlines` section inside the same `dashboard` payload; there is
      no separate news call in `urlFormats`.
- [x] Logos: `urlFormats.team` / `.scoreboard` / `.flag` →
      `https://a.espncdn.com/combiner/i?img=/i/teamlogos/[sport]/500/[logo].png`.
- [x] Bootstrap: `startup` → `bootStrapURL` → `main` (`urlFormats`, `menu`,
      `constants`, `ads`, `alerts`, `settings`, `omniture`).
- [x] Auth: the app sends `apikey=uwdsx56xd2grh4hjs3xmpbkw` (embedded in the
      binary) on `api.espn.com` alerts calls. Scoreboards need no key.
- [x] Transport: **AFNetworking 1.x over `NSURLConnection`**
      (`AFHTTPClient`, `AFHTTPRequestOperation`, `AFJSONRequestOperation`,
      `AFURLConnectionOperation` are all in the binary), so an `NSURLProtocol`
      sees every request. No socket hook needed.

### Response shapes

Recover with the `tools/re/` pipeline from ug-revived, copied here as
`tools/re/` once the binary is in hand:

```sh
lipo ScoreCenter -thin armv7 -output ScoreCenter.armv7
otool -oV ScoreCenter.armv7 > objc.txt
python3 tools/re/objc2h.py objc.txt > classes.txt
otool -tV ScoreCenter.armv7 > disasm.txt
python3 tools/re/annot.py ScoreCenter.armv7 disasm.txt objc.txt > ann.txt
python3 tools/re/meth.py ann.txt 'SomeModel initWithDictionary'
```

- [x] Top-level envelope: `{"dashboard":{"sections":[…],"subNav":…},"isValid","timeStamp"}`.
- [x] Tile keys: `statusType`, `gameType`, `note`, `tv`, `macro.uri`, `buttons[]`,
      `share.text`. Full shape in "Scoreboard payload" above.
- [x] Score formatting: the tile's own `share.text` is `"NFL: FINAL - CHIEFS 17
      RAMS 10"`, so the app receives composed text, not two numbers to join.
- [x] Dates: as `YYYYMMDD` in the menu/subNav `uri` values
      (`sport=nfl&date=20260906`), not epoch and not ISO.
- [ ] Empty-state and error-state shapes the app understands on a **live**
      `{ "dashboard": {} }` — needs one device run.

### Fixtures

`tweak/layout/Library/RESPN/fixtures/<slug>.json` is served for a
matching route. Slug comes from the request path with non-alphanumerics
collapsed, e.g. `/v1/sports/basketball/nba/events` →
`v1-sports-basketball-nba-events.json`. Fixtures in this repo are ESPN's own
public data, not app content, so they are safe to commit.

---

## Tools

```sh
capture/run-capture.sh /tmp/espn     # live capture, one file per league
tweak/pull-log.sh <device-ip>        # copy Documents/espn-probe.jsonl here

cd tweak                                            # check the host swap
clang -fobjc-arc -framework Foundation tests/router_test.m -o /tmp/rt && /tmp/rt
```

`capture/capture.py` writes `<league>.json` plus `summary.txt` with sizes, event
counts and the required-header check, so a league that starts 403ing is obvious
in a diff.

## Pages the tweak draws itself

ESPN replaced four of the app's pages with 2026 pages a 2011 web view cannot
draw, and one tab with a sign-in wall. Each is answered from ESPN's own JSON,
measured on the device on 2026-12-06.

### RECAP, STATS and PREVIEW

STATS asks `m.espn.com/<league>/gamecast?gameId=…&gcSection=boxscore`; RECAP and
PREVIEW ask the same URL with **no `gcSection` at all**, so the URL cannot tell
them apart. The game's own `status.type.state` does: `pre` is the preview,
anything else the recap. Before 0.7.1 a scheduled game drew its preview under a
RECAP bar. The payload is
`site.api.espn.com/apis/site/v2/sports/<sport>/summary?event=<id>`.

### Videos, clips and stories

The Videos tab asks `v3/videos/build?sport=top`, which still answers `200` with
clips from 2014 and 2015. The live list is
`content.core.api.espn.com/v1/video/clips`, repacked into the same `contents`
envelope as Headlines, with each item's `image` as an object (`{"uri": …}`) — a
bare string there crashes the app when it parses the item.

A tapped clip asks `m.espn.com/general/video?vid=…` and is drawn from
`content.core.api.espn.com/v1/video/clips/<id>`, as a page whose `<video>` source
is the clip's `links.source.HLS.href` over plain `http`. A tapped article asks
`m.espn.com/mobile/story?storyId=…` and is drawn from
`content.core.api.espn.com/v1/sports/news/<id>`. The Videos response is handed
over with `NSURLCacheStorageNotAllowed`, so reopening the tab asks again.

### Standings

The fourth tab, present once a sport is chosen, asks
`v3/standings/build?sport=<league>` and is answered with **HTML that only says
Sign In**. It is drawn from
`site.api.espn.com/apis/v2/sports/<sport>/standings` — one block per conference,
one row per team, with W, L, PCT and GB read from each entry's `stats[]` by name.

The rows are in `playoffSeed` order, with the seed in a `#` column, because the
payload's own order is not ESPN's. Measured on 2026-12-06: the NBA payload lists
its **last** seed first (MIL, 5-18, seeded 15) and its first seed last (PHI,
18-6, seeded 1), while `espn.com/nba/standings` runs PHI, MIA, BOS, ATL, DET
down to MIL; the NFL and NHL payloads run the other way already. An entry with no
seed sorts last.

Racing entries draw POS, DRIVER and PTS from `athlete`, `rank` and
`championshipPts` instead (see the iPad section above).

### Logos and posters

A busy edge now and then drops an image: `gb.png` answered `200` three times and
`-1001` once on the same day, and a dropped logo drew a tile with no team mark.
An image that fails is asked for again once on the other CDN name —
`a.espncdn.com` and `i.espncdn.com` serve the same `/combiner/i` path — and an
image gets a 12 s leash instead of 25 s. The CDNs' **https does not answer on
this device** either: measured 2026-12-07, `https` on `a.espncdn.com` and
`i.espncdn.com` answers `000` while `http` answers `200` (1 429 B), which is why
a board refreshed with no logos. So an image is always asked for over http, in
`ESPNCandidatesForURLPreferring`, before any other route. `media.video-cdn.espn.com` has stopped
answering from the desktop as well, so its posters get 6 s and no retry. After
the change, a launch and an NBA switch made 33 requests with no timeout.

### The dead slot above the tab bar

Under the board the app keeps a 320×50 slot for an ad that no longer loads, which
drew as a black cut-out. The slot is hidden and the board and its table grow to
the tab bar, on every layout, because the app lays its frames out again on each
tab change. It is found by its frame, not by a class: it is a bare `UIView` the
width of the screen and a banner tall, ending exactly where the tab bar begins.

### Sign in

The Sign In button is dead weight on the iPad, so since 1.10.0 it is hidden,
with the myESPN panel's own sign-in: `ESPNSCNavigationBarLoginView` and any
`AuthenticatedPanel` are found by class name at every board request and hidden.
It is not the tweak's to answer: it opens ESPN's own login web page in a
`UIWebView`. Measured on the
device on 2026-12-06: `m.espn.go.com/mobile/apps/reg/login` answers 200, and the
page's `dcf.espn.com/.../Bootstrap.js` and `secure.espn.com/.../i18n` answer
`-1001`, so the web view shows a black screen. The page is loaded by the web view
itself, so neither the URL protocol nor a `%hook` on `UIWebView`'s `loadRequest:`
replaced it (the page still drew ESPN's own SIGN IN). Replacing it needs the class
the app uses to create that web view, which is the next thing to find; nothing for
it is shipped.
