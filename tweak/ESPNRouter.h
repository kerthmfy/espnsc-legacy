// The host swap and the Home probe, kept separate from the tweak so they can be
// run on a Mac.
//
// ScoreCenter 3.2 asks three names that no longer answer, and one route that
// answers with an ESI template instead of JSON. On top of that, the Home tab's
// `sport=top` slug is gone, so that one route is answered from whichever league
// actually has a board. Everything below is a pure function of the URL plus one
// piece of state (the league that won last time), so `tests/router_test.m` can
// check it without a device.

#import <Foundation/Foundation.h>

static NSString *const kProxyHost = @"www.espn.com";
static NSString *const kFeedHost  = @"sportscenter.api.espn.com";
static NSString *const kFeedPath  = @"/esi/scorecenter/feed.esi";
static NSString *const kFeedRoute = @"/apis/v1/sportscenter/scfeed";

// Declared here because the Headlines candidates above use it; defined with the
// rest of the league mapping at the bottom of this file.
static NSString *ESPNSportPathForLeague(NSString *league);

// How long a winning league is trusted before the full walk happens again. The
// walk costs up to seven sequential requests, so it should be rare; the value is
// also forgotten when the app process dies, which is the "until the app
// restarts" half of the rule.
static const double kESPNTopLeagueTTL = 600.0;

// /v1/sports/basketball/nba/events -> v1-sports-basketball-nba-events
static NSString *ESPNSlugForURL(NSString *url) {
    NSRange r = [url rangeOfString:@"://"];
    NSString *rest = (r.location == NSNotFound) ? url : [url substringFromIndex:NSMaxRange(r)];
    NSRange slash = [rest rangeOfString:@"/"];
    NSString *host = (slash.location == NSNotFound) ? rest : [rest substringToIndex:slash.location];
    NSString *path = (slash.location == NSNotFound) ? @"" : [rest substringFromIndex:slash.location];
    NSRange q = [path rangeOfString:@"?"];
    if (q.location != NSNotFound) path = [path substringToIndex:q.location];

    NSString *raw = [NSString stringWithFormat:@"%@%@", host, path];
    NSMutableString *slug = [NSMutableString stringWithCapacity:[raw length]];
    NSUInteger n = [raw length];
    BOOL lastDash = NO;
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [raw characterAtIndex:i];
        BOOL ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
        if (ok) { [slug appendFormat:@"%C", c]; lastDash = NO; }
        else if (!lastDash) { [slug appendString:@"-"]; lastDash = YES; }
    }
    return slug;
}

// The three names the app dials that no longer answer. Everything else --
// api.espn.com, m.espn.com, a.espncdn.com -- is passed through untouched.
static BOOL ESPNIsLegacyHost(NSString *host) {
    if ([host length] == 0) return NO;
    if ([host isEqualToString:@"scores.espn.com"])    return YES;
    if ([host isEqualToString:@"scores.espn.go.com"]) return YES;
    if ([host isEqualToString:@"w88.m.espn.go.com"])  return YES;
    return NO;
}

// Leagues tried in place of `sport=top`, most-likely-in-season first. Order is
// cheap insurance, not logic: a candidate is kept only if its board has events,
// so a league that is out of season costs one request and is skipped.
static NSArray *ESPNTopFallbackLeagues(void) {
    static NSArray *leagues = nil;
    if (!leagues) {
        leagues = [[NSArray alloc] initWithObjects:
                   @"nfl",                    // Sep - Feb
                   @"nba",                    // Oct - Jun
                   @"nhl",                    // Oct - Jun
                   @"college-football",       // Aug - Jan
                   @"mens-college-basketball",// Nov - Apr
                   @"mlb",                    // Mar - Nov
                   @"eng.1",                  // Aug - May
                   nil];
    }
    return leagues;
}

// ?sport=nfl&lang=en -> the value for one key. NSURLComponents is iOS 7+, and
// this has to run on 6.
static NSString *ESPNQueryValue(NSURL *url, NSString *key) {
    NSString *q = [url query];
    if ([q length] == 0) return nil;
    NSString *needle = [key stringByAppendingString:@"="];
    NSArray *pairs = [q componentsSeparatedByString:@"&"];
    for (NSString *pair in pairs) {
        if ([pair hasPrefix:needle]) {
            NSString *value = [pair substringFromIndex:[needle length]];
            return [value length] ? value : nil;
        }
    }
    return nil;
}

// The scoreboard is not the only place the dead `sport=top` slug appears: the
// Headlines tab asks /v3/headlines/build?sport=top and is answered with the same
// empty board. Both routes take a league, so both get the same walk.
static BOOL ESPNIsTopSlugURL(NSURL *url) {
    if (![[ESPNQueryValue(url, @"sport") lowercaseString] isEqualToString:@"top"]) return NO;
    NSString *path = [url path];
    if ([path rangeOfString:@"/events"].location != NSNotFound)     return YES;
    if ([path rangeOfString:@"/headlines"].location != NSNotFound)  return YES;
    return NO;
}

// Which cache slot an answer belongs in: leagues that are worth reading differ
// between the scoreboard and the headlines.
static NSString *ESPNTopRouteKey(NSURL *url) {
    if (!ESPNIsTopSlugURL(url)) return nil;
    if ([[url path] rangeOfString:@"/headlines"].location != NSNotFound) return @"headlines";
    return @"events";
}

static NSString *ESPNQuerySuffix(NSURL *url) {
    NSString *q = [url query];
    return [q length] ? [@"?" stringByAppendingString:q] : @"";
}

// --- headlines ------------------------------------------------------------
//
// The tab asks /allsports/scorecenter/v3/headlines/build?sport=<league>. ESPN
// still answers it, but the data is frozen: every item in the NBA response is
// from July 2015. The live feed is the site API's news route, one article list
// per league, which is repacked into this app's `contents` shape when it
// arrives.
static BOOL ESPNIsHeadlinesURL(NSURL *url) {
    if (!ESPNIsLegacyHost([[url host] lowercaseString])) return NO;
    return ([[url path] rangeOfString:@"/headlines/build"].location != NSNotFound);
}

static NSURL *ESPNHeadlinesNewsURL(NSString *league) {
    NSString *sportPath = ESPNSportPathForLeague(league);
    if ([sportPath length] == 0) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:
        @"http://site.api.espn.com/apis/site/v2/sports/%@/news"
         "?region=us&lang=en&contentorigin=espn&limit=12", sportPath]];
}

// --- images ----------------------------------------------------------------
//
// The tiles ask for a logo per team, and the video list a poster per clip. Those
// requests go through here too (the protocol sees every host), so a logo that a
// busy edge drops once is retried on the other CDN name: a.espncdn.com and
// i.espncdn.com both answer the same /combiner/i path with the same bytes.
static BOOL ESPNIsImageURL(NSURL *url) {
    NSString *host = [[url host] lowercaseString];
    if (![host isEqualToString:@"a.espncdn.com"] &&
        ![host isEqualToString:@"i.espncdn.com"] &&
        ![host isEqualToString:@"media.video-cdn.espn.com"] &&
        ![host isEqualToString:@"espnmedia-cdn.akamaized.net"])
        return NO;
    NSString *path = [[url path] lowercaseString];
    if ([path rangeOfString:@"/combiner/"].location != NSNotFound) return YES;
    if ([path hasSuffix:@".png"] || [path hasSuffix:@".jpg"]) return YES;
    return ([path hasSuffix:@".jpeg"] || [path hasSuffix:@".webp"]);
}

// The other name for the same file, or nil when there is no pair.
static NSURL *ESPNMirroredImageURL(NSURL *url) {
    NSString *host = [[url host] lowercaseString];
    NSString *mirror = nil;
    if ([host isEqualToString:@"a.espncdn.com"]) mirror = @"i.espncdn.com";
    else if ([host isEqualToString:@"i.espncdn.com"]) mirror = @"a.espncdn.com";
    if (!mirror) return nil;
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@://%@%@",
                             [url scheme] ?: @"https", mirror, [url path] ?: @""];
    if ([[url query] length]) [text appendFormat:@"?%@", [url query]];
    return [NSURL URLWithString:text];
}

// The image CDNs answer http from this device but their https does not:
// measured 2026-12-07, https on a.espncdn.com and i.espncdn.com answer 000,
// while http answers 200 (1 429 B). An image has no page to rebuild, so it is
// simply asked for over http.
static NSURL *ESPNPlainImageURL(NSURL *url) {
    if (!ESPNIsImageURL(url)) return url;
    if ([[url scheme] caseInsensitiveCompare:@"https"] != NSOrderedSame) return url;
    NSMutableString *text = [NSMutableString stringWithFormat:@"http://%@%@",
                             [url host], [url path] ?: @""];
    if ([[url query] length]) [text appendFormat:@"?%@", [url query]];
    return [NSURL URLWithString:text];
}

// The host that stopped answering: measured on 2026-12-06, media.video-cdn.espn.com
// timed out from the desktop as well as on the device, so its posters are given a
// short leash instead of the full timeout.
static BOOL ESPNIsDeadImageHost(NSURL *url) {
    return [[[url host] lowercaseString] isEqualToString:@"media.video-cdn.espn.com"];
}

// --- standings -------------------------------------------------------------
//
// The fourth tab, present once a sport is chosen, asks
// /allsports/scorecenter/v3/standings/build?sport=<league>. That answers 200
// with HTML -- a page that says Sign In -- not with standings. The data is the
// site API's v2 route, which the tweak draws itself.
static BOOL ESPNIsStandingsURL(NSURL *url) {
    if (!ESPNIsLegacyHost([[url host] lowercaseString])) return NO;
    return ([[url path] rangeOfString:@"/standings/build"].location != NSNotFound);
}

// The site API answers 403 on some Akamai edges under its first name, so both
// names are candidates, the second only when the first is a miss.
static NSURL *ESPNStandingsAPIURL(NSString *league, BOOL alternateHost) {
    NSString *sportPath = ESPNSportPathForLeague(league);
    if ([sportPath length] == 0) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:
        @"http://%@/apis/v2/sports/%@/standings",
        alternateHost ? @"site.web.api.espn.com" : @"site.api.espn.com", sportPath]];
}

// --- videos and stories ----------------------------------------------------
//
// The Videos tab asks /allsports/scorecenter/v3/videos/build, which answers
// with clips from 2014 and 2015. The live clip list is the site API's video
// route; the tweak repacks it into the tab's envelope (see Tweak.xm).
static BOOL ESPNIsVideosListURL(NSURL *url) {
    if (!ESPNIsLegacyHost([[url host] lowercaseString])) return NO;
    return ([[url path] rangeOfString:@"/videos/build"].location != NSNotFound);
}

static NSURL *ESPNVideosListAPIURL(void) {
    return [NSURL URLWithString:@"http://content.core.api.espn.com/v1/video/clips?limit=12"];
}

// A tap on a story or a video opens an m.espn.com page the 2011 web view cannot
// draw. Both are rebuilt from the site API, by the id in their query.
static BOOL ESPNIsMobilePageURL(NSURL *url, NSString *page, NSString *key) {
    NSString *host = [[url host] lowercaseString];
    if (![host isEqualToString:@"m.espn.com"] && ![host isEqualToString:@"m.espn.go.com"])
        return NO;
    if (![[[url path] lastPathComponent] isEqualToString:page]) return NO;
    return [ESPNQueryValue(url, key) length] > 0;
}

// m.espn.com/general/video?vid=<clip id>
static BOOL ESPNIsVideoPageURL(NSURL *url) {
    return ESPNIsMobilePageURL(url, @"video", @"vid");
}

static NSURL *ESPNVideoClipAPIURL(NSURL *url) {
    NSString *vid = ESPNQueryValue(url, @"vid");
    if ([vid length] == 0) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:
        @"http://content.core.api.espn.com/v1/video/clips/%@", vid]];
}

// m.espn.com/mobile/story?storyId=<article id>
static BOOL ESPNIsStoryPageURL(NSURL *url) {
    return ESPNIsMobilePageURL(url, @"story", @"storyId");
}

static NSURL *ESPNStoryAPIURL(NSURL *url) {
    NSString *sid = ESPNQueryValue(url, @"storyId");
    if ([sid length] == 0) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:
        @"http://content.core.api.espn.com/v1/sports/news/%@", sid]];
}

// `sport=nfl&lang=en` -> @"nfl"
static NSString *ESPNLeagueInURL(NSURL *url) {
    NSString *q = [url query];
    if ([q length] == 0) return nil;
    NSRange r = [q rangeOfString:@"sport="];
    if (r.location == NSNotFound) return nil;
    NSString *rest = [q substringFromIndex:NSMaxRange(r)];
    NSRange amp = [rest rangeOfString:@"&"];
    if (amp.location != NSNotFound) rest = [rest substringToIndex:amp.location];
    return [rest length] ? rest : nil;
}

// A cached league is only trusted for kESPNTopLeagueTTL. Kept as a plain
// function of two timestamps so the rule can be tested without waiting.
static BOOL ESPNTopCacheValid(double cachedAt, double now, double ttl) {
    if (cachedAt <= 0) return NO;
    if (now < cachedAt) return NO;          // clock moved backwards
    return (now - cachedAt) <= ttl;
}

// Ordered candidates: the first is the real route, the rest are fallbacks tried
// only if it answers 4xx/5xx or an empty board. An empty array means "not ours,
// pass through".
//
// `preferredLeague` is the league that answered last time, or nil. With it, the
// Home walk starts there instead of at the dead slug, and the rest of the
// leagues stay behind it as the fallback: a cached league that has gone quiet
// degrades to the full walk rather than to nothing.
static NSArray *ESPNCandidatesForURLPreferring(NSURL *url, NSString *preferredLeague) {
    // An image is not a route: it is asked for over http, where the CDN answers.
    if (ESPNIsImageURL(url)) {
        NSURL *plain = ESPNPlainImageURL(url);
        return (plain ? [NSArray arrayWithObject:plain] : [NSArray array]);
    }
    NSString *host = [[url host] lowercaseString];
    if (!ESPNIsLegacyHost(host)) return [NSArray array];

    NSString *path = [url path];
    if ([path length] == 0) path = @"/";
    NSString *suffix = ESPNQuerySuffix(url);
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:2];

    // Headlines: the frozen v3 route is replaced by the live news list for the
    // same league. `sport=top` has no news route of its own, so it walks the
    // leagues exactly like the scoreboard does.
    if (ESPNIsHeadlinesURL(url)) {
        NSString *league = ESPNLeagueInURL(url);
        BOOL isTop = ([league length] == 0 ||
                      [[league lowercaseString] isEqualToString:@"top"]);
        if (!isTop) {
            NSURL *news = ESPNHeadlinesNewsURL(league);
            if (news) [out addObject:news];
            return out;
        }

        BOOL haveCached = ([preferredLeague length] > 0 &&
                           ESPNHeadlinesNewsURL(preferredLeague) != nil);
        NSMutableArray *order = [NSMutableArray array];
        if (haveCached) [order addObject:preferredLeague];
        for (NSString *candidate in ESPNTopFallbackLeagues()) {
            if (haveCached && [candidate isEqualToString:preferredLeague]) continue;
            [order addObject:candidate];
        }
        for (NSString *candidate in order) {
            NSURL *news = ESPNHeadlinesNewsURL(candidate);
            if (news) [out addObject:news];
        }
        return out;
    }

    if (ESPNIsStandingsURL(url)) {
        NSString *league = ESPNLeagueInURL(url);
        BOOL isTop = ([league length] == 0 ||
                       [[league lowercaseString] isEqualToString:@"top"]);
        NSArray *order = (isTop ? ESPNTopFallbackLeagues()
                                : [NSArray arrayWithObject:league]);
        for (NSString *candidate in order) {
            NSURL *api = ESPNStandingsAPIURL(candidate, NO);
            NSURL *alternate = ESPNStandingsAPIURL(candidate, YES);
            if (api) [out addObject:api];
            if (alternate) [out addObject:alternate];
        }
        return out;
    }

    if (ESPNIsVideosListURL(url)) {
        [out addObject:ESPNVideosListAPIURL()];
        return out;
    }

    if ([path isEqualToString:kFeedPath]) {
        // Home / My Teams on the old ESI route: the endpoint the template
        // redirects itself to.
        [out addObject:[NSURL URLWithString:
            [NSString stringWithFormat:@"http://%@%@%@", kFeedHost, kFeedRoute, suffix]]];
        // The dashboard builder the template also includes. 503 today; kept as
        // a second try so a future revival needs no rebuild.
        [out addObject:[NSURL URLWithString:
            [NSString stringWithFormat:@"http://%@/allsports/scorecenter/dashboard/build%@",
                                       kProxyHost, suffix]]];
        return out;
    }

    [out addObject:[NSURL URLWithString:
        [NSString stringWithFormat:@"http://%@%@%@", kProxyHost, path, suffix]]];

    // The Home tab is `v3/events?sport=top`, and that one slug is the only one
    // ESPN no longer serves: every parameter combination answers 503 while the
    // real leagues answer 200. So `sport=top` is replaced by each league in
    // turn, and the first one with events wins (the caller checks the body).
    if (ESPNIsTopSlugURL(url)) {

        // The dead slug itself is dropped from the walk once a league is known:
        // it only ever answers 503.
        BOOL haveCached = ([preferredLeague length] > 0 &&
                           [ESPNTopFallbackLeagues() containsObject:preferredLeague]);
        if (haveCached) [out removeAllObjects];

        NSMutableArray *order = [NSMutableArray array];
        if (haveCached) [order addObject:preferredLeague];
        for (NSString *league in ESPNTopFallbackLeagues()) {
            if (haveCached && [league isEqualToString:preferredLeague]) continue;
            [order addObject:league];
        }

        for (NSString *league in order) {
            NSString *alt = [suffix stringByReplacingOccurrencesOfString:@"sport=top"
                                                              withString:[@"sport=" stringByAppendingString:league]];
            [out addObject:[NSURL URLWithString:
                [NSString stringWithFormat:@"http://%@%@%@", kProxyHost, path, alt]]];
        }
    }
    return out;
}

// The no-state entry point: a full walk, starting at the dead slug. Only the
// test uses it now (the tweak always passes its cache), so it must be inline to
// stay warn-free under -Werror in the tweak build.
static inline NSArray *ESPNCandidatesForURL(NSURL *url) {
    return ESPNCandidatesForURLPreferring(url, nil);
}

#pragma mark - the mobile box score

// STATS on the game detail screen does not ask scorecenter for anything: it
// loads a web view at
//
//   http://m.espn.com/nba/gamecast?gameId=401909450&gcSection=boxscore
//
// That page has since become a 2026 client-rendered app (a 2.8 MB JS bundle off
// cdn1.espn.net) and renders blank on iOS 6. The same game is still described
// as JSON by the site summary endpoint, which is what this rebuilds the page
// from -- the old URL is kept, so the app goes on asking for what it knows.
static BOOL ESPNIsGamecastURL(NSURL *url) {
    NSString *host = [[url host] lowercaseString];
    if (![host isEqualToString:@"m.espn.com"] && ![host isEqualToString:@"m.espn.go.com"])
        return NO;
    return ([[url path] rangeOfString:@"gamecast"].location != NSNotFound);
}

// RECAP and STATS are two tabs on one URL: RECAP asks
// `gamecast?gameId=...&appsrc=sc` and STATS adds `gcSection=boxscore`. Treating
// every gamecast URL as a box score would make the two tabs identical.
typedef enum { ESPNGamecastNone = 0, ESPNGamecastRecap, ESPNGamecastBoxScore } ESPNGamecastMode;

static ESPNGamecastMode ESPNGamecastModeForURL(NSURL *url) {
    if (!ESPNIsGamecastURL(url)) return ESPNGamecastNone;
    NSString *section = ESPNQueryValue(url, @"gcSection");
    // nil must not compare equal to NSOrderedSame: that is the RECAP case.
    if ([section length] && [section caseInsensitiveCompare:@"boxscore"] == NSOrderedSame)
        return ESPNGamecastBoxScore;
    return ESPNGamecastRecap;
}

static NSString *ESPNGamecastEventID(NSURL *url) {
    NSString *gameId = ESPNQueryValue(url, @"gameId");
    if ([gameId length]) return gameId;
    return ESPNQueryValue(url, @"eventId");
}

// /nba/gamecast -> nba
static NSString *ESPNGamecastLeague(NSURL *url) {
    NSString *league = [[url path] lastPathComponent];
    if ([[league lowercaseString] isEqualToString:@"gamecast"]) {
        NSArray *parts = [[url path] pathComponents];
        if ([parts count] >= 2) league = [parts objectAtIndex:[parts count] - 2];
    }
    return [league length] ? [league lowercaseString] : nil;
}

// The league slug the app uses is not the sport path the site API uses.
static NSString *ESPNSportPathForLeague(NSString *league) {
    if ([league length] == 0) return nil;
    static NSDictionary *map = nil;
    if (!map) {
        map = [[NSDictionary alloc] initWithObjectsAndKeys:
               @"basketball/nba",                     @"nba",
               @"basketball/wnba",                    @"wnba",
               @"basketball/mens-college-basketball",  @"ncaam",
               @"basketball/mens-college-basketball",  @"mens-college-basketball",
               @"football/nfl",                       @"nfl",
               @"football/college-football",           @"ncaaf",
               @"football/college-football",           @"college-football",
               @"baseball/mlb",                       @"mlb",
               @"hockey/nhl",                         @"nhl",
               @"soccer/usa.1",                       @"mls",
               @"soccer/eng.1",                       @"eng.1",
               @"soccer/esp.1",                       @"esp.1",
               @"soccer/esp.1",                       @"laliga",
               // Racing: the iPad's auto board is the NASCAR Cup Series
               // (`sport=auto&groupId=2`), and `racing/nascar-premier` is its
               // series (205 633 B of standings, Kyle Larson on top). The bare
               // `racing/auto` and `racing/nascar` answer 200 with 56 B.
               @"racing/nascar-premier",              @"auto",
               @"racing/nascar-premier",              @"nascar",
               @"racing/nascar-premier",              @"racing",
               @"racing/f1",                          @"f1",
               nil];
    }
    return [map objectForKey:league];
}

static NSString *ESPNBoxScoreSportPath(NSString *league) {
    return ESPNSportPathForLeague(league);
}

static NSURL *ESPNBoxScoreJSONURL(NSURL *url) {
    if (!ESPNIsGamecastURL(url)) return nil;
    NSString *eventId = ESPNGamecastEventID(url);
    NSString *sportPath = ESPNBoxScoreSportPath(ESPNGamecastLeague(url));
    if ([eventId length] == 0 || [sportPath length] == 0) return nil;
    // Plain http, like every other route here: it answers, and it keeps the
    // 2011 TLS stack out of the way.
    return [NSURL URLWithString:[NSString stringWithFormat:
        @"http://site.api.espn.com/apis/site/v2/sports/%@/summary?event=%@",
        sportPath, eventId]];
}
