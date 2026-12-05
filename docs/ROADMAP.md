# ESPN Revival: roadmap

Based on the device probe log pulled 2026-12-06 (296 lines, ScoreCenter
container `017DC6C9-...`) and live checks of the site API.

## What the log shows

- Videos works. `v3/videos/build?sport=top` answers 200 from www.espn.com
  (2917 B). The items are from 2014 and 2015: the live list is
  `content.core.api.espn.com/v1/video/clips`.
- Headlines works. `v3/headlines/build` answers 200 (7857 B) through the NFL
  news route, on the first and later loads.
- Standings is not requested by the app. The data is alive at
  `site.api.espn.com/apis/v2/sports/basketball/nba/standings` (165 KB), but
  nothing in the log shows the app asking for it.
- Logo timeouts. Four `a.espncdn.com/combiner/i` logo requests ran for about
  25 s and failed with status -1001 (NSURLErrorTimedOut). Those tiles then drew
  without their logos.
- Harmless noise. `api.espn.com/alerts` returns 404 on every launch, and the
  Omniture `w88.m.espn.go.com` beacon returns 404. Neither needs action.

## Done

- Story pages for Headlines, 0.6.4. A tap on an article opened a 2026
  m.espn.com page; `content.core.api.espn.com/v1/sports/news/<id>` returns the
  body as HTML (`story`) with byline, and the tweak renders that through the
  recap layout. Checked on the device on 2026-12-06:
  `capture/screens/scorecenter-story-page-2026-12-06.png`.
- Videos, 0.6.4, refreshing as of 0.6.5. The tab lists the live clips, and a
  tap opens a page the tweak builds with the clip's own HLS playlist. The stream
  plays on the device over plain `http`, the scheme used everywhere else in this
  project; `https` is not checked. The list is never cached by the app, so each
  visit asks again. Verified playing 2026-12-06:
  `capture/screens/scorecenter-video-playing-2026-12-06.png`.

## Probed 2026-12-06

- **STANDINGS is a real fourth tab** (`tab 3`, only present once a sport is
  chosen). It asked `v3/standings/build?sport=nba`, which answered `200` with
  **HTML, 13 048 B** — a page that said *Sign In*. Done in 0.8.0: the data is
  `site.api.espn.com/apis/v2/sports/basketball/nba/standings`, two conferences
  of fifteen teams, each with `team` and `stats[]` (`wins`, `losses`,
  `winPercent`, `gamesBehind`), drawn as a table per conference.
- **The dead ad slot is gone**, 0.8.0, filled since 0.8.1. A bare 320×50 `UIView`
  sat between the board and the tab bar for an ad that never loads, and drew as a
  black cut-out. Hiding it alone left a flat grey band where the board's hatch
  should be: the app resets the board's frame on every layout, so the slot is now
  filled on each layout (`viewDidLayoutSubviews`), and the board's hatch reaches
  the tab bar. Found by frame, so it holds whatever the sport.
- **PREVIEW was a mislabelled recap** until 0.7.1: it asks the same gamecast URL
  as RECAP, with no `gcSection`, so the two are told apart by the payload's
  `status.type.state` (`pre` = preview). The `article` of a scheduled game has
  no `recap` key at all, only `story` (3 030 B for BOS @ DET).
- **Logos still time out.** On 2026-12-06 two `a.espncdn.com/combiner` requests
  answered `-1001` (`det.png`, `atl.png`) while the same file loaded from another
  edge milliseconds earlier. Those tiles draw without a logo.
- **Dead weight, and invisible.** The STANDINGS tab's sign-in wall
  (`ESPNSCSignInMessageView` plus a *Sign In* button) can never work: there is no
  ESPN account to have. The app also carries zero-size views that can never be
  touched — a `UIButton` and `UIButtonLabel` at 0×0 in the navigation bar and in
  the date strip, and an `ESPNSCEventsSectionHeaderCell` four points tall whose
  label and button are both 0×0. Its reused date cells sit parked at y ≈ 589 000,
  which is normal recycling, not weight. This tweak has no dead code of its own:
  it compiles clean with `-Wunused-function`.
- **Harmless noise**, already left alone: Crittercism's `ios_v3/crash` (`-1003`),
  the Facebook SDK (`400`), `api.espn.com/alerts` (`404`), and the Omniture
  beacon (`404`).

## Settings

Since 0.8.3 the package installs a Settings entry (`ESPNRevivalPrefs`, under
`/Library/PreferenceBundles`, listed by PreferenceLoader). It has nothing to
switch: the page shows the mark, the version and the acknowledgement. Checked on
the device on 2026-12-06: `capture/screens/settings-espn-revival-2026-12-06.png`.
It was built the same way as UG Revived's page, a `PSListController` with a
header view and one group whose footer carries the text.

## Next steps

1. Standings tab, from the v2 standings payload above: two conference blocks of
   fifteen rows, each with W-L, PCT, GB and seed.
2. Logo timeouts, 0.8.2. An image that fails is retried once on the other CDN
   name, images get a 12 s leash instead of 25 s, and the host that stopped
   answering gets 6 s. A run on the device sits at 0 timeouts. The retry path
   itself was never seen: forcing a failure by pointing `a.espncdn.com` at
   `127.0.0.1` in `/etc/hosts` did not reach the app, which kept answering
   `200`, so the retry is covered by the router tests and the mirror is checked
   live, but it has not fired end to end.
3. Synthesizer for `v3/events`. Only if ESPN drops `www.espn.com/allsports`
   altogether. Until then the host swap is enough.
4. Local notifications for favourite teams (game starts, final score). The
   scoreboard already has the data, and no server or API key is needed.
