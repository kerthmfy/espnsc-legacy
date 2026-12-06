# Walkthrough: making the iPad's standings panel draw

A step-by-step record of one job on this tweak, written to be followed by hand:
what was wrong, what was run to find out why, every file that changed, and the
two mistakes on the way. Every device command here was run on the iPad 2
(192.168.100.130, port 22, root) with:

```sh
ssh -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa \
    -o KexAlgorithms=+diffie-hellman-group1-sha1 root@192.168.100.130 '<command>'
```

The options are only there because the iPad's OpenSSH is from 2011: it offers
`ssh-rsa` and `diffie-hellman-group1-sha1`, which a 2026 client refuses
without them.

---

## 1. See what the device shows

The iPad's STANDINGS panel was a wall of JSON. That alone says a lot: the app
loads the standings URL in a `UIWebView`, and a web view draws whatever the
response says it is. The site API answers JSON, so the panel drew text.

To see the screen from the shell, this walkthrough used two throwaway tools that
are not part of the package:

- `scshot` — one call to `UIGetScreenImage()`, saved as a PNG
  (`/usr/bin/scshot`, built from `/tmp/scshot`, a few lines of UIKit).
- `espntouch` — touch injection for iOS 6, built from `tools/touch/main.m`
  (`/usr/bin/espntouch tap x y`), for when a panel has to be opened by hand.

```sh
scshot() { ssh ... root@192.168.100.130 "scshot $1"; scp ... root@192.168.100.130:$1 $1; }
```

The screenshot that mattered is
`capture/screens/scorecenter-ipad-standings-json-2026-12-06.png`: VIDEOS,
HEADLINES and STANDINGS side by side, the last one full of
`{"name":"","abbreviation":"","children":[...]}`, which is the standings
payload verbatim. The same panel after the work here is
`capture/screens/scorecenter-ipad-standings-page-2026-12-06.png`.

Two other things showed up while measuring and are covered in section 7:
the three panels were 252, 247 and 240 pt wide (739 of 768) before the fit, and
the board stopped 66 pt above the window's bottom.

## 2. Read the app's view tree

Guessing at frames wastes hours. The tree can be dumped from inside the tweak:
add a temporary function to `tweak/PadTweak.xm` that walks the window and
writes one line per view (class, frame, hidden, and a scroll view's offset and
content size), then call it 18 s after launch:

```objc
static void PadDumpView(NSMutableString *out, UIView *view, int depth) {
    if (depth > 24) return;
    NSString *pad = [@"" stringByPaddingToLength:(NSUInteger)(depth * 2)
                                      withString:@" " startingAtIndex:0];
    [out appendFormat:@"%@%@ %@ hidden=%d\n", pad, NSStringFromClass([view class]),
                      NSStringFromCGRect([view frame]), (int)[view isHidden]];
    if ([view isKindOfClass:[UIScrollView class]])
        [out appendFormat:@"%@  offset=%@ size=%@\n", pad,
                          NSStringFromCGPoint([(UIScrollView *)view contentOffset]),
                          NSStringFromCGSize([(UIScrollView *)view contentSize])];
    for (UIView *child in [view subviews]) PadDumpView(out, child, depth + 1);
}
```

Build, install, relaunch, pull the file:

```sh
stage=/tmp/espn-build; rm -rf "$stage"; mkdir -p "$stage"
tar -cf - --exclude=.git --exclude=.theos --exclude=packages --exclude=obj . |
  ( cd "$stage" && tar -xf - )
cd "$stage/tweak" && make package FINALPACKAGE=1
scp -O packages/dev.kerthmfy.respn_*_iphoneos-arm.deb root@192.168.100.130:/tmp/respn.deb
ssh ... root@192.168.100.130 'dpkg -i /tmp/respn.deb;
  killall -9 ScoreCenter; sleep 2;
  /usr/bin/uglaunch com.espn.ScoreCenterXL; sleep 20'
scp ... root@192.168.100.130:/var/mobile/Applications/<UDID>/Documents/espn-views.txt .
```

What the file said (landscape; portrait was the same shape with 768-wide frames):

```
ESPNSCScoreboardMicroViewContainer {0,0}      1024×704
  ESPNSCScoreboardMicroView         {0,46}     1024×592   offset={987,0} size={2011,592}
  ESPNSCPanel (scores)              {0,0}       987×592
  ESPNSCPanel (videos)              {987,0}     341.333×592
      UIWebView (standings)         {…}          341×592  content size 768×…
  ESPNSCPanel (headlines)           {1328.33,0} 341.333×592
  ESPNSCPanel (standings)           {1669.67,0} 341.333×592
```

Three facts came out of that dump, and each decided a piece of the fix:

1. The standings web view is 341 pt wide (240 in portrait), but its scroll
   view's content is **768 pt wide**. The page laid itself out at the screen's
   width, so its right-hand columns (W, L, PCT, GB) sat outside the panel.
2. The board sits at y 46 and is 592 tall in a 704-pt container, so 66 pt of the
   container's own background shows as the dead ad slot's band.
3. The three panels are already equal thirds in landscape (341.333 = 1024/3) but
   were 252/247/240 in portrait, 29 pt short of 768.

The temporary dump was removed once these were written down. Keep it in a branch
or a scratch copy while working like this; it must not ship.

## 3. Read the payload the app was handed

The app asks `http://scores.espn.com/allsports/scorecenter/standings/build?sport=mlb`,
and the router in `tweak/ESPNRouter.h` rewrites that to the site API:

```sh
curl -s "https://site.api.espn.com/apis/v2/sports/baseball/mlb/standings" \
  -o /tmp/mlb-standings.json
python3 - <<'EOF'
import json
d = json.load(open('/tmp/mlb-standings.json'))
print([c.get('name') for c in d.get('children') or []])
e = d['children'][0]['standings']['entries'][0]
print(e['team']['abbreviation'], [(s['name'], s['displayValue']) for s in e['stats']][:8])
EOF
```

Output:

```
['American League', 'National League']
NYY [('OTLosses', '11'), ('OTWins', '4'), ('avgPointsAgainst', '3.7'), ...]
```

The shape is `children[]` (one per conference) → `standings.entries[]` → `team`
plus `stats[]` of `{name, displayValue}` pairs. Nothing about a sport is fixed:
the columns are found by name (`wins`, `losses`, `winPercent`, `gamesBehind`).

Racing is the same shape with `athlete` where a team would be and only two
stats, `rank` and `championshipPts` (measured: `racing/nascar-premier`, 40
entries, Kyle Larson first):

```sh
curl -s "https://site.api.espn.com/apis/v2/sports/racing/nascar-premier/standings" \
  | python3 -c "import json,sys; e=json.load(sys.stdin)['children'][0]['standings']['entries'][0]; \
print(e['athlete']['displayName'], [(s['name'], s['displayValue']) for s in e['stats'][:2]])"
```

## 4. Reuse the page the iPhone already draws

`tweak/Tweak.xm` already had a standings page for the iPhone: `ESPNStandingsHTML(NSData *)`,
which turns the same payload into a dark table. Read it from the bottom up:

- `ESPNBoxScorePage(title, body)` — the whole HTML document, one stylesheet:
  `body` dark, `.bar` the red bar, `.h` the conference header, `table` with
  `table-layout:fixed`, `th.n`/`td.n` for the left column, and `.none` for an
  empty state.
- `ESPNStandingsHTML` — per conference, a header, a five-column table
  (`TEAM W L PCT GB`), and a row per entry from `team` + `stats`.
- `ESPNStatValue`, `ESPNStringValue`, `ESPNArrayValue`, `ESPNDictValue`,
  `ESPNHTMLEscape` — small helpers: find a stat by name, read a string or a
  number, and escape text before it goes into HTML.

The iPhone delivers that page after its web view has loaded the JSON: a hook on
the app's content controller swaps the body for the page. On the iPad that hook
never attaches, because the app's classes load in bundles after a dylib is
injected. That is why the page is delivered from the URL protocol instead
(section 6).

## 5. One page, two dylibs: `tweak/ESPNPages.h`

The page code was moved out of `Tweak.xm` into `tweak/ESPNPages.h` so both
dylibs use the same builder instead of a copy each:

- `ESPNPages.h` holds `ESPNBoxScorePageWidth`, `ESPNHTMLEscape`,
  `ESPNStringValue`, `ESPNArrayValue`, `ESPNDictValue`, `ESPNStatValue`,
  `ESPNStandingsHTMLWidth` and `ESPNStandingsHTML`.
- `Tweak.xm` and `PadTweak.xm` both `#import "ESPNPages.h"`; `Tweak.xm` lost its
  copies (about 150 lines) and nothing else changed for the iPhone.
- The functions stay `static` in a header: each dylib gets its own copy in its
  own translation unit, so there is no symbol to collide at link time.

Two signatures gained a width because the iPad's panel is narrower than its screen:

```objc
static NSString *ESPNBoxScorePageWidth(NSString *title, NSString *body, double width);
static NSString *ESPNBoxScorePage(NSString *title, NSString *body);      // width 0
static NSString *ESPNStandingsHTMLWidth(NSData *json, double width);
static NSString *ESPNStandingsHTML(NSData *json);                       // width 0
```

A width of 0 keeps the iPhone exactly as it was:

```html
<meta name="viewport" content="width=device-width,initial-scale=1">
```

A width above 0 gives a page that a 6.1.3 `UIWebView` lays out at that width
and keeps at scale 1:

```html
<meta name="viewport" content="width=341,initial-scale=1">
```

The racing table is chosen from the payload rather than from the sport: if the
first entry carries `athlete`, the page draws `POS DRIVER PTS`; otherwise it
draws `TEAM W L PCT GB`.

## 6. Serve the page from the URL protocol (iPad only)

`tweak/PadTweak.xm`'s `RESPNPadProtocol` already hands every answer back
untouched. One branch in `connectionDidFinishLoading` is all the page needed:

```objc
NSString *asked = [[[self request] URL] absoluteString];
NSData *body = self.body;
NSDictionary *headers = self.pendingHeaders ? self.pendingHeaders : [NSDictionary dictionary];
// The standings tab is a web view of the app's, and the site API answers it
// with JSON: it drew as raw text. The page is built from that JSON here, and
// the Content-Type is what tells the web view to draw it.
if ([asked rangeOfString:@"standings/build"].location != NSNotFound && [body length] != 0) {
    body = [ESPNStandingsHTMLWidth(self.body, PadPanelWidth())
            dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableDictionary *html = [NSMutableDictionary dictionaryWithDictionary:headers];
    [html setObject:@"text/html; charset=utf-8" forKey:@"Content-Type"];
    headers = html;
}
```

The panel's width comes from the board itself, not a guess:

```objc
// 256 pt each in portrait, 341.33 in landscape: the micro view is the screen.
static double PadPanelWidth(void) {
    // walk the window for ESPNSCScoreboardMicroView
    return CGRectGetWidth([micro bounds]) / 3.0;
}
```

## 7. Fit the board to the window

The other half of the job was the layout, and it is also a measurement:
`PadFitBoard(container)` finds the board in the container, takes the band's
height (`container` minus the board's bottom) when it is 20–90 pt, grows the
board, its panels and their content by it, gives the three panels a third of the
screen each, respaces them from the scores page's width, and puts the pager at
that width when the panels are in view.

Running it once from a request was not enough: the app lays its frames out again
on every tab change and swipe, which undid the fit. The container's class loads
after the dylib, so a Logos hook never attaches — but at the first request the
class is there, and its `layoutSubviews` can be taken over at run time:

```objc
static void (*sPadBoardLayout)(id, SEL) = NULL;

static void PadFitBoardLayout(id self, SEL _cmd) {
    if (sPadBoardLayout) sPadBoardLayout(self, _cmd);
    PadFitBoard((UIView *)self);
}

static void PadWatchBoard(UIView *container) {
    Class cls = [container class];
    SEL sel = @selector(layoutSubviews);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method || sPadBoardLayout) return;
    if (class_addMethod(cls, sel, (IMP)PadFitBoardLayout, method_getTypeEncoding(method))) {
        Method inherited = class_getInstanceMethod(class_getSuperclass(cls), sel);
        if (inherited) sPadBoardLayout = (void (*)(id, SEL))method_getImplementation(inherited);
        return;
    }
    sPadBoardLayout = (void (*)(id, SEL))method_getImplementation(method);
    method_setImplementation(method, (IMP)PadFitBoardLayout);
}
```

`class_addMethod` first, because a class that does not implement
`layoutSubviews` itself must not be given a copy of `UIView`'s.

## 8. The two mistakes, and what each taught

**The first page crashed the app.** `EXC_BAD_ACCESS` on the main thread, in
WebKit, with the app's own frame above it:

```
0 libobjc.A.dylib
1 ScoreCenter    +248414
2 CoreFoundation
...
5 WebKit
```

`NSURLConnection` hands back the body already decompressed, but the protocol
copied the upstream's headers as they were, `Content-Encoding: gzip` included.
The JSON endpoints never noticed — the app parsed the bytes and ignored the
headers. The web view believed the header, tried to gunzip plain HTML, and the
app died. The iPhone's protocol already knew this and strips the headers:

```objc
[headers removeObjectForKey:@"Content-Encoding"];
[headers removeObjectForKey:@"Content-Length"];
[headers removeObjectForKey:@"Transfer-Encoding"];
```

**The page was 768 wide in a 341-pt panel.** The first page laid itself out at
`device-width`, which a 6.1.3 `UIWebView` takes from the screen, not from the
view's frame. `TEAM` (32% of 768 = 246) filled the panel and `W L PCT GB`
sat past its edge, so the table looked empty. The width parameter in section 5
fixed it: the page is laid out at the panel's own third of the screen.

## 9. Build, install, check

```sh
# Theos does not accept the spaces in this folder: stage the tree first.
stage=/tmp/espn-build; rm -rf "$stage"; mkdir -p "$stage"
tar -cf - --exclude=.git --exclude=.theos --exclude=packages --exclude=obj . |
  ( cd "$stage" && tar -xf - )
cd "$stage/tweak" && make package FINALPACKAGE=1

scp -O packages/dev.kerthmfy.respn_1.4.0_iphoneos-arm.deb root@192.168.100.130:/tmp/respn.deb
ssh ... root@192.168.100.130 'dpkg -i /tmp/respn.deb;
  killall -9 ScoreCenter; sleep 2;
  /usr/bin/uglaunch com.espn.ScoreCenterXL'
```

`killall` takes the process's own name: on the iPad the binary is
`ScoreCenter`, not `ScoreCenterXL`. To tell whether the app died, read the
latest crash log:

```sh
ssh ... root@192.168.100.130 'ls -lt /var/mobile/Library/Logs/CrashReporter | head -3'
```

The protocol logs every request next to the app, so the answer is also in the log:

```sh
ssh ... root@192.168.100.130 'grep standings /var/mobile/Applications/<UDID>/Documents/espn-probe.jsonl | tail -2'
```

Before the page, `standings/build?sport=mlb` logged the payload's size
(`"b":165175`); after it, the page's (`"b":4130`) — the served body is the
page. The dashboard and the two other panels still log the upstream's sizes.

To reach the panels from the shell without touching the screen, a temporary
block opens a sport (the same `tableView:didSelectRowAtIndexPath:` a row tap
makes) and pans the pager to the scores page's width. That block was removed
after the checks; it is not part of the package.

## 10. Tests and docs

The router test builds and runs on the Mac:

```sh
clang -fobjc-arc -framework Foundation tweak/tests/router_test.m -o /tmp/rt && /tmp/rt
# all good (0 failures)
```

It covers the host swap, the routes, the racing path (`auto` → `racing/nascar-premier`,
`f1` → `racing/f1`), the game page, the video and story page and the image
hosts: 69 assertions.

Then the docs: `docs/PROTOCOL.md` gained the measured iPad layout and the page,
`README.md` says the standings draw on both apps, `tweak/control` takes the new
version and says the same. Commit under the owner's name (see `AGENTS.md`), and
push with the app's git tools.


## 11. A correction from looking at the page: the seed order

The first page was right except for the order: the last row was the first seed.
The payload was the reason, not the builder:

```sh
curl -s -H 'Accept: application/json' \
  "https://site.api.espn.com/apis/v2/sports/basketball/nba/standings" \
  -o /tmp/nba-standings.json
python3 - <<'PY'
import json
d = json.load(open('/tmp/nba-standings.json'))
for c in d['children']:
    for e in c['standings']['entries']:
        st = {s['name']: s['displayValue'] for s in e['stats']}
        print(c['name'], e['team']['abbreviation'], st['playoffSeed'],
              st['wins'], st['losses'])
PY
```

The payload lists **MIL (seed 15, 5-18) first** and **PHI (seed 1, 18-6) last**,
for both conferences: it runs from the last seed to the first. `espn.com`'s own page
runs 1 PHI, 2 MIA, 3 BOS … 15 MIL, and shows the rank in its first column.
(The NFL and NHL payloads run the other way already, and MLB's runs by division.)

So the page sorts a team table by the seed it already reads, and shows it:

```objc
static NSInteger ESPNSeedOf(id entry) {
    NSString *seed = ESPNStatValue(ESPNArrayValue(entry, @"stats"), @"playoffSeed");
    return [seed length] ? [seed integerValue] : NSIntegerMax;   // no seed: last
}

static NSInteger ESPNSeedOrder(id a, id b, void *context) {
    (void)context;
    NSInteger first = ESPNSeedOf(a), second = ESPNSeedOf(b);
    if (first < second) return NSOrderedAscending;
    if (first > second) return NSOrderedDescending;
    return NSOrderedSame;
}

entries = [entries sortedArrayUsingFunction:ESPNSeedOrder context:NULL];
```

and the table gains a `#` column before the team, two digits wide at most:

```html
<th class=p>#</th><th class=n>TEAM</th><th>W</th><th>L</th><th>PCT</th><th>GB</th>
```

`th.p` is left-aligned at 8% and the team name takes 28%, so the six columns fit
the iPad's 240-pt panel as well as the iPhone's 320-pt page. The racing table is
untouched: its payload is already in `rank` order, and it has its own POS column.

Measured after the change: Eastern Conference reads 1 PHI 18 6 .750 -, 2 MIA 14 7
.667 2.5 … 15 MIL 5 18 .217 12.5, and Western Conference 1 SA 19 5 .792 - …
exactly as ESPN's page does.


## 12. The headlines: the board's own payload was frozen

The iPad's HEADLINES panel drew stories from July 2015 ("Wall: I'm being paid
same as Pistons' Jackson", "Wednesday, July 15, 2015") while the iPhone's
Headlines tab showed the live ones. The reason is where each reads from: the
iPhone's `v3/headlines` is replaced by the site API's news by the router, while
the iPad's board carries its headlines in the **dashboard payload** itself, and
that part of ESPN's old feed has not moved since 2015:

```sh
curl -s "http://www.espn.com/allsports/scorecenter/dashboard?sport=nba&lang=en&timeOffset=480" \
  -o /tmp/dash-nba.json
python3 - <<'PY'
import json
d = json.load(open('/tmp/dash-nba.json'))
for s in d['dashboard']['sections']:
    print(s.get('type'), s.get('header'))
for s in d['dashboard']['sections']:
    if s.get('type') != 'headlines': continue
    for i in s['contents'][0]['contents']:
        print(i.get('itemDate'), '|', i.get('linkText'), '|', i.get('headline'))
PY
```

```
events Scores
videos Videos
headlines Headlines
webview Standings
2015-07-15T22:07:43Z | Wall: I'm being paid same as Pistons' Jackson | None
None | None | Coors Light Cold Hard Facts
2015-07-14T14:21:36Z | Silver: NBA not planning to tweak… | None
...
```

The live list is the site API's news, the same one the iPhone's Headlines tab is
fed from:

```sh
curl -s -o /tmp/news.json "https://site.api.espn.com/apis/site/v2/sports/basketball/nba/news?region=us&lang=en&contentorigin=espn&limit=12"
python3 -c "import json; a=json.load(open('/tmp/news.json'))['articles']; print(len(a), a[0]['headline'])"
# 12 Randle, Nets to visit Giddey, Bulls
```

So the item builder `ESPNHeadlineItems` moved into `tweak/ESPNPages.h`, both dylibs
share it, and a dashboard answer now goes through `ESPNDashboardWithHeadlines`,
which replaces the headlines section's items and keeps the app's Cold Hard Facts
cell after the first story. The items print their date, so `lastModified` is put in
the words the app's own payload used (`Sunday, December 6, 2026`), not the ISO
date the API sends. The fetch itself runs on a background queue, with a synchronous
request, because the board's web view is waiting on this answer.

Three traps this job had, all worth remembering:

1. **The news endpoint refuses the iPad's user agent.** Measured 2026-12-06: the
   app's own (an iPad `ScoreCenter/82` UA) answers `403`, 443 B, Akamai's "Access
   Denied"; a desktop UA answers `200`, 56 353 B. The fetch sets a desktop one,
   the same string `capture/capture.py` uses.
2. **The tweak's own protocol re-dials every request.** A request made by the
   tweak goes back through `RESPNPadProtocol`, whose `dial:` builds a fresh target
   request — so a user agent set on it was dropped before the wire. The fetch marks
   its request with the handled key and goes straight to the edge.
3. **`[nil rangeOfString:]` returns a zero range, not `NSNotFound`.**
   `[ESPNStringValue(item, @"headline") lowercaseString]` is `nil` for the old
   stories, and `location` came back `0`, which is not `NSNotFound`, so every old
   item matched the Cold Hard Facts check and was re-inserted. The empty check has
   to come first.

Measured after the change: the dashboard answer logged 22 526 B where it logged
25 048 B, and the Headlines panel reads "Sunday, December 6, 2026 —
Randle, Nets to visit Giddey, Bulls" down the panel, with the Coors Light cell
where it was (`capture/screens/scorecenter-ipad-headlines-2026-12-06.png`).


## 13. A tapped headline: a reader page instead of ESPN's website

Tapping a headline on the iPad went to ESPN's own mobile page, and that page no
longer exists: `m.espn.com/mobile/story` now answers with the 2026 website,
which a 6.1.3 web view cannot draw. The app builds that URL itself, from the
`story` format in its `urlFormats` table (`http://m.espn.com/mobile/story?[uri]`)
and the item's `uri` (`storyId=<id>&appsrc=sc`), so the request can be seen in
the device log after a real tap:

```
{"u":"http:\/\/m.espn.com\/mobile\/story?storyId=50700614&appsrc=sc&lang=en&timeOffset=480",
 "v":"http:\/\/m.espn.com\/mobile\/story?storyId=50700614&appsrc=sc&lang=en&timeOffset=480",
 "s":200,"b":287070}
```

That is 287 070 B of ESPN's modern site. The route the page's id needs is the one
the router already knows for the iPhone:

```objc
if (ESPNIsStoryPageURL(url))     api = ESPNStoryAPIURL(url);        // news/<id>
if (ESPNIsVideoPageURL(url))     api = ESPNVideoClipAPIURL(url);    // video/clips/<id>
```

and the reader page is the iPhone's: `ESPNStoryHTML` and `ESPNVideoHTML` moved
into `tweak/ESPNPages.h`, and `RESPNPadProtocol` answers the app's request with
them and `Content-Type: text/html`:

```objc
// in startLoading, before the legacy candidates
if (ESPNIsStoryPageURL(url)) {
    self.pageMode = 1;
    page = ESPNStoryAPIURL(url);
} else if (ESPNIsVideoPageURL(url)) {
    self.pageMode = 2;
    page = ESPNVideoClipAPIURL(url);
}

// in connectionDidFinishLoading
if (self.pageMode != 0 && [body length] != 0) {
    NSString *html = (self.pageMode == 2) ? ESPNVideoHTML(self.body)
                                          : ESPNStoryHTML(self.body);
    body = [html dataUsingEncoding:NSUTF8StringEncoding];
    // ... and Content-Type: text/html on the response
}
```

Two things make it a *reader* rather than another browser:

1. **The story's own links are stripped.** Its HTML is full of links to
   `www.espn.com`, and a tap on one would leave the reader for the same dead end.
   `ESPNWithoutLinks` removes the tags and keeps the text.
2. **A wide page gets the reader's type and measure.** The app's story view is
   full screen on the iPad, where 12 px across 768 pt is unreadable: the page's
   CSS gives `.story` a 640-pt measure and, through
   `@media (min-width:480px)`, 16 px type and a 24 px headline. The iPhone's
   320-pt page is unchanged.

The date is put in words too (`ESPNHeadlineDate`, the same helper the headline
items use), because the JSON sends `2026-12-06T07:04:34Z`.

One more thing the device showed: a tap's fetch timed out with `-1001` after
25 s (`b:0`) where `curl` for the same URL answers `200`, 5 873 B in 0.7 s. The
story's web view asks for its page on **WebThread**, and a connection started on
that thread was never serviced by its run loop. So the JSON is fetched on a
background queue with `sendSynchronousRequest`, the request marked handled so
neither this protocol nor that run loop is in the way, and the page is delivered
from the main queue — the same way the board's live news is fetched. When the
fetch fails the reader page still says "This story is not available", because an
error is what the app restarted on.

Checked on the Mac against the story's own JSON
(`content.core.api.espn.com/v1/sports/news/50700614`, 5 873 B): the page is
3 985 B, with the headline, `Sunday, December 6, 2026`, and the story text with
no `<a>` left in it (`no links left`). On the device, the same request was
confirmed as the one a tap makes; the reader page itself is served by the protocol
branch above.


## 14. The videos' posters, and the Cold Hard Facts

Two questions, one measurement each.

**The videos.** The board's Videos section is live — its titles, dates and clip
ids are all current — but every tile drew black with a play button, because every
`image.uri` is on `media.video-cdn.espn.com`:

```sh
python3 -c "import json; d=json.load(open('/tmp/dash-nba.json')); \
a=d['dashboard']['sections'][1]['contents'][0]['contents']; print(a[0]['image']['uri'])"
# https://media.video-cdn.espn.com/images/wsc/2026/1206/42c6…/42c6….jpg
```

That host is dead (504 after 42 s from the desktop, `-1001` after 6.5 s on the
device), but the same file is alive on the clip API's CDN, which is where a clip's
`thumbnail` and `posterImages` live:

```sh
curl -s "http://content.core.api.espn.com/v1/video/clips/50700028" -o /tmp/clip.json
python3 -c "import json; v=json.load(open('/tmp/clip.json'))['videos'][0]; \
print(v['thumbnail']); print(v['posterImages']['default']['href'])"
# https://espnmedia-cdn.akamaized.net/espn/media/common/wsc/2026/1206/42c6…/42c6….jpg
curl -s -o /dev/null -w '%{http_code} %{size_download} %{time_total}\n' \
  "http://espnmedia-cdn.akamaized.net/espn/media/common/wsc/2026/1206/42c6…/42c6….jpg"
# 200 164771 0.119679
```

The path is the same; only the host and a `/espn/media/common` prefix differ. So
the dashboard merge points each video item at that copy — no request of its own:

```objc
static NSString *ESPNLiveVideoImage(NSString *uri) {
    NSString *dead = @"https://media.video-cdn.espn.com/images/";
    if ([uri length] == 0 || ![uri hasPrefix:dead]) return uri;
    return [@"http://espnmedia-cdn.akamaized.net/espn/media/common/"
            stringByAppendingString:[uri substringFromIndex:[dead length]]];
}
```

Measured after, with a bite in between: the first build's clip page said "This clip
has no playable copy", because the page's fetch of the clip's JSON came back empty.
The content API is sensitive to the user agent the same way the news endpoint is —
measured on 2026-12-06, the same story takes 0.086 s for a desktop user agent,
**19.2 s** for `ScoreCenter/82 CFNetwork`, and fails outright for the iPad's own —
so the page's fetch now sets the news endpoint's desktop agent, tries twice at 20 s,
and falls back to the clip's plain mp4 when the JSON carries no HLS.

Then the page loaded but there was no way to play it: a 6.1.3 web view draws a
`<video>`'s poster and nothing else until the video itself is tapped, so the poster
now carries a play button of its own — a CSS circle with a triangle, absolutely
placed over it — as a link to the clip's plain mp4
(`espnmedia-cdn.akamaized.net/espn/media/16x9/.../….mp4`, `206` over http), which
the device's own player opens. The poster is also the real one now, the clip's
`posterImages.default.href` (576×324, `200`, 29 835 B), where the first page had
fallen back to the small thumbnail because that field is an object
(`{href,width,height}`) and a string read from it was always nil.

The iPhone's page plays where the iPad's did not, and the page is the same one, so
the difference is the web view: the iPhone's shows the `<video>`'s own native
controls and starts the HLS on a tap
(`capture/screens/scorecenter-video-page-2026-12-06.png`), while the iPad app's
macro web view shows the poster and never puts the video's native control on
screen, and its `webView:shouldStartLoadWithRequest:navigationType:` swallows a
link out of the page — so the button that navigated to the mp4 was a dead tap.
The button was made to call the video element's own `play()` instead (a user
gesture, no navigation) — and it still did not start, because that web view does
not run the page's script at all. The iPad's macro web view is the whole
difference, and no markup gets around it, so the clip is handed to something that
is not the web view: the app's own `MPMoviePlayerController` (its class is in the
app's binary). A tap on a clip already opens its page, which is the gesture, and
when the clip's JSON arrives the tweak opens the player fullscreen over the page:

```objc
MPMoviePlayerController *player = [[MPMoviePlayerController alloc] initWithContentURL:url];
[player setControlStyle:MPMovieControlStyleFullscreen];
[[player view] setFrame:[window bounds]];
[window addSubview:[player view]];
[player prepareToPlay];
[player play];
```

`RESPNPad_FRAMEWORKS` gains `MediaPlayer` for the class.

The first try played black, and the fault was the protocol's: it intercepts every
request, media included, and the AVFoundation loads a playlist and its segments on
a thread of its own, where a connection started by the protocol is never serviced
— the same shape as the story page's `-1001`. So `canInitWithRequest:` now passes
`.m3u8`, `.ts` and `.mp4` straight through, untouched, to the device's own
player, which is what the iPhone's web view was already getting.

The player's `view` was also put into the app's window, and that was the black
screen with no way back: the fullscreen style has a window of its own (with the
Done button), and the app's window was left looking at the movie view behind it.
Since 1.9.6 the player's view is not added anywhere; its own fullscreen window
does the whole job.

Measured after: the Videos panel draws its frames
(`capture/screens/scorecenter-ipad-videos-2026-12-06.png`), and a tapped clip
opens `m.espn.com/general/video?vid=<id>`, which the story/clip branch of
section 13 answers with the clip page; its `<video>` takes the HLS playlist
(`cmp-espn.media.dssott.com/.../playlist.m3u8`, `200` over http, 2 731 B).

**The Cold Hard Facts** does not refresh, and it cannot: the module's own page is
static. Every request to `headlines/modules/chf` answers the same 4 166-B page
with the same fact:

```sh
curl -s "http://www.espn.com/allsports/scorecenter/headlines/modules/chf?sport=nba&groupId=null" \
  | grep -o '<p class="fact">[^<]*'
# On Leap Day, Russell Westbrook recorded his 20th triple-double on since the start of last season…
```

The dashboard's fact item says the same kind of thing ("The Bulls' Pau Gasol scored
his ninth career triple-double…", July 2015). There is no live source, so the cell
is dead weight — the app's Coors Light module — and it is dropped from the board's
Headlines section instead of being left as a 2015 ad. The panel then draws only
live stories (`scorecenter-ipad-videos-2026-12-06.png`, the middle column).
