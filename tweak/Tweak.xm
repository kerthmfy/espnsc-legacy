// RE-SPN -- step 1: the host swap.
//
// ScoreCenter 3.2 builds every request from a urlFormats table it fetches at
// launch: http://scores.espn.go.com/allsports/scorecenter/startup, whose
// bootStrapURL is http://scores.espn.com/allsports/scorecenter/main. Both are
// plain http and both still answer -- on a different host:
//
//   scores.espn.com/allsports/...   ->   403 (CloudFront; origin gone)
//   www.espn.com/allsports/...      ->   200, the same JSON, in the shape this
//                                        app was written to parse
//
// The app's data is alive; the host name it dials is not. This build rewrites
// the host and hands the app the upstream body untouched. Nothing is
// synthesized:
//
//   scores.espn.com              -> www.espn.com       same path, same query
//   scores.espn.go.com           -> www.espn.com
//   w88.m.espn.go.com            -> www.espn.com       that name is DNS 0.0.0.0
//   /esi/scorecenter/feed.esi    -> sportscenter.api.espn.com
//                                   /apis/v1/sportscenter/scfeed
//
// feed.esi is the Home / My Teams screen. On the origin it is not JSON at all
// but an ESI template whose own <esi:when> redirects to
// http://sportscenter.api.espn.com/apis/v1/sportscenter/scfeed?<query>, and
// that endpoint answers 200 with the dashboard/myEvents envelope today. We call
// it directly rather than ask a CDN that no longer runs ESI.
//
// Everything else keeps the old behaviour: a fixture for the *original* URL is
// served if present, otherwise the request is logged and passed through. Only
// the legacy hosts are rewritten -- api.espn.com, m.espn.com and a.espncdn.com
// are left exactly as the app asked for them.
//
// Note: an NSURLProtocol only sees the URL Loading System. ScoreCenter 3.2 uses
// AFNetworking over NSURLConnection (AFHTTPClient / AFHTTPRequestOperation are
// in the binary), so it is seen. If a route the app clearly uses never appears
// in the log, that is the signal to go looking for a socket hook.
//
// The log records routes, host rewrites, statuses and sizes. It never records
// request bodies.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "ESPNRouter.h"   // host swap; checked by tests/router_test.m

static NSString *const kFixtureDir = @"/Library/RESPN/fixtures";
static NSString *const kHandledKey = @"RESPNHandled";
static NSString *const kLogName    = @"espn-probe.jsonl";
static const unsigned long long kLogCap = 4ULL * 1024 * 1024;

#pragma mark - home league cache

// Which league answered the Home probe last, and when. It lives in the process,
// so an app restart forgets it, and kESPNTopLeagueTTL (ESPNRouter.h) bounds it
// inside one run. Without this every Home refresh would re-walk up to seven
// leagues, one request each.
// Two slots, because the scoreboard and the headlines tab are answered by
// different leagues often enough: NBA headlines in July, NFL headlines in
// February, and the board the other way round.
typedef struct { NSString *league; double at; } ESPNLeagueSlot;

static ESPNLeagueSlot sTopEventsSlot    = { nil, 0.0 };
static ESPNLeagueSlot sTopHeadlinesSlot = { nil, 0.0 };

static ESPNLeagueSlot *ESPNTopSlotForRoute(NSString *route) {
    if ([route isEqualToString:@"headlines"]) return &sTopHeadlinesSlot;
    return &sTopEventsSlot;
}

static NSString *ESPNCachedTopLeague(NSString *route) {
    ESPNLeagueSlot *slot = ESPNTopSlotForRoute(route);
    if (!ESPNTopCacheValid(slot->at, [NSDate timeIntervalSinceReferenceDate],
                           kESPNTopLeagueTTL)) {
        slot->league = nil;
        return nil;
    }
    return slot->league;
}

static void ESPNCacheTopLeague(NSString *route, NSString *league) {
    ESPNLeagueSlot *slot = ESPNTopSlotForRoute(route);
    slot->league = league;
    slot->at = league ? [NSDate timeIntervalSinceReferenceDate] : 0.0;
}

#pragma mark - paths

static NSString *ESPNLogPath(void) {
    // lastObject, not firstObject: firstObject is iOS 7+.
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                          NSUserDomainMask, YES) lastObject];
    return [docs stringByAppendingPathComponent:kLogName];
}

#pragma mark - logging

// Minimal JSON string escaping. The log is read by jq and by scripts, so a raw
// quote in a URL must not break the line.
static NSString *ESPNJSONString(NSString *s) {
    if (!s) return @"null";
    NSMutableString *out = [NSMutableString stringWithCapacity:[s length] + 8];
    [out appendString:@"\""];
    NSUInteger n = [s length];
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        switch (c) {
            case '"':  [out appendString:@"\\\""]; break;
            case '\\': [out appendString:@"\\\\"]; break;
            case '\n': [out appendString:@"\\n"];  break;
            case '\r': [out appendString:@"\\r"];  break;
            case '\t': [out appendString:@"\\t"];  break;
            default:
                if (c < 0x20) [out appendFormat:@"\\u%04x", c];
                else          [out appendFormat:@"%C", c];
        }
    }
    [out appendString:@"\""];
    return out;
}

// The log grows without limit otherwise; cap it rather than let it fill a
// 2011 device's storage.
static void ESPNLogTrimIfNeeded(NSString *path) {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if (!attrs) return;
    if ([attrs fileSize] < kLogCap) return;
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

static void ESPNLogLine(NSString *line) {
    NSString *path = ESPNLogPath();
    ESPNLogTrimIfNeeded(path);
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) { [fm createFileAtPath:path contents:data attributes:nil]; return; }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) { [data writeToFile:path atomically:NO]; return; }
    @try { [fh seekToEndOfFile]; [fh writeData:data]; }
    @catch (NSException *e) { /* never let logging break a request */ }
    [fh closeFile];
}

// One line per finished exchange. "u" is what the app asked for, "v" is what we
// actually dialed -- when they differ, that is the host swap doing its job.
static void ESPNLog(NSString *method, NSString *url, NSString *dialed,
                    NSInteger status, long long bytes, double ms,
                    BOOL fixture, NSInteger tries) {
    NSMutableString *line = [NSMutableString stringWithFormat:
        @"{\"t\":%.3f,\"m\":%@,\"u\":%@,\"s\":%ld,\"b\":%lld,\"ms\":%.0f",
        [NSDate timeIntervalSinceReferenceDate], ESPNJSONString(method),
        ESPNJSONString(url), (long)status, bytes, ms];
    if (dialed && ![dialed isEqualToString:url]) {
        [line appendFormat:@",\"v\":%@", ESPNJSONString(dialed)];
    }
    if (fixture) [line appendString:@",\"fixture\":true"];
    if (tries > 1) [line appendFormat:@",\"tries\":%ld", (long)tries];
    [line appendString:@"}\n"];
    ESPNLogLine(line);
}

#pragma mark - the box score page

// STATS used to be an ESPN page. It is now a 2026 client-rendered app, so this
// builds the page the 2012 web view can actually draw, from the same game's
// JSON. Deliberately plain: one stylesheet in the head, tables, no script -- the
// UIWebView on 6.1.3 has no ES6 and no flexbox.
static NSString *ESPNHTMLEscape(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || [s length] == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithString:s];
    NSRange all;
    all = NSMakeRange(0, [out length]);
    [out replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:all];
    all = NSMakeRange(0, [out length]);
    [out replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0 range:all];
    all = NSMakeRange(0, [out length]);
    [out replaceOccurrencesOfString:@">" withString:@"&gt;" options:0 range:all];
    all = NSMakeRange(0, [out length]);
    [out replaceOccurrencesOfString:@"\"" withString:@"&quot;" options:0 range:all];
    return out;
}

static NSString *ESPNStringValue(id dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    id v = [(NSDictionary *)dict objectForKey:key];
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    return nil;
}

static NSArray *ESPNArrayValue(id dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    id v = [(NSDictionary *)dict objectForKey:key];
    return [v isKindOfClass:[NSArray class]] ? v : nil;
}
static NSDictionary *ESPNDictValue(id dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    id v = [(NSDictionary *)dict objectForKey:key];
    return [v isKindOfClass:[NSDictionary class]] ? v : nil;
}
// A clip's length arrives as seconds from the site API and as "(0:30)" from the
// app's own feed. The Videos tab is fed the shape it already parses.
static NSString *ESPNDurationText(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if (![value isKindOfClass:[NSNumber class]]) return nil;
    NSInteger seconds = [value integerValue];
    if (seconds <= 0) return nil;
    return [NSString stringWithFormat:@"(%ld:%02ld)", (long)(seconds / 60),
            (long)(seconds % 60)];
}

static NSString *ESPNBoxScorePage(NSString *title, NSString *body) {
    return [NSString stringWithFormat:
        @"<!DOCTYPE html><html><head><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
         "<title>%@</title><style>"
         "body{margin:0;background:#0e0e0e;color:#f2f2f2;font:12px Helvetica,Arial,sans-serif;"
         "-webkit-text-size-adjust:none}"
         ".bar{background:#a11111;background:-webkit-gradient(linear,left top,left bottom,"
         "from(#c81717),to(#8c0d0d));border-bottom:1px solid #000;padding:7px 8px;"
         "font-weight:bold;font-style:italic;letter-spacing:.5px;text-shadow:0 -1px 0 #5a0000}"
         ".score{display:table;width:100%%;padding:8px}"
         ".score .t{display:table-row}"
         ".score .t span{display:table-cell;padding:2px 0;font-size:15px}"
         ".score .t .s{text-align:right;font-weight:bold}"
         ".status{color:#9a9a9a;font-size:11px;padding:0 8px 8px}"
         ".h{color:#bdbdbd;font-size:11px;font-weight:bold;letter-spacing:1px;"
         "padding:10px 8px 4px;border-top:1px solid #2a2a2a}"
         "table{width:100%%;table-layout:fixed;border-collapse:collapse;font-size:9px}"
         "th{color:#8d8d8d;font-weight:normal;text-align:right;padding:3px 1px;"
         "white-space:nowrap;border-bottom:1px solid #333}"
         "th.n,td.n{text-align:left}"
         "td{text-align:right;padding:3px 1px;white-space:nowrap;"
         "border-bottom:1px solid #1c1c1c;overflow:hidden}"
         "tr:nth-child(even) td{background:#161616}"
         ".none{padding:14px 8px;color:#aaa}"
         ".story{padding:0 8px 12px;font-size:12px;line-height:1.45;color:#ddd}"
         ".story h2{font-size:15px;line-height:1.3;color:#fff;margin:4px 0 6px}"
         ".story p{margin:0 0 9px}"
         ".story .by{color:#8d8d8d;font-size:10px;margin-bottom:10px}"
         ".story a{color:#79b8ff;text-decoration:none}"
         "</style></head><body>%@</body></html>", title, body];
}

// Away first, then home, matching the score header the app itself draws. The
// payload always lists the home side first.
static NSArray *ESPNOrderedCompetitors(NSArray *competitors) {
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[competitors count]];
    for (NSString *side in [NSArray arrayWithObjects:@"away", @"home", nil]) {
        for (NSDictionary *c in competitors) {
            if (![c isKindOfClass:[NSDictionary class]]) continue;
            if ([[ESPNStringValue(c, @"homeAway") lowercaseString] isEqualToString:side])
                [out addObject:c];
        }
    }
    for (id c in competitors) if (![out containsObject:c]) [out addObject:c];
    return out;
}

// "LeBron James" is ~52 px at 9 px; 84 leaves room for the longest names the
// feeds carry without wrapping them.
static const double kESPNNameColumn = 84.0;
static const double kESPNScreenWidth = 320.0;

// Build one team table. Columns are kept only while they fit the remaining
// width, measured from the widest label or value in that column, so the table
// never runs past the screen and no cell ever needs to wrap. Later columns are
// the ones dropped (for basketball that is +/-, PF first).
static void ESPNAppendTeamTable(NSMutableString *body, NSString *abbr,
                                NSArray *labels, NSArray *athletes) {
    if (![labels isKindOfClass:[NSArray class]] || [labels count] == 0) return;
    if (![athletes isKindOfClass:[NSArray class]] || [athletes count] == 0) return;

    NSUInteger nLabels = [labels count];
    NSMutableArray *widths = [NSMutableArray arrayWithCapacity:nLabels];
    NSMutableArray *chars = [NSMutableArray arrayWithCapacity:nLabels];
    for (NSUInteger i = 0; i < nLabels; i++) {
        NSUInteger maxChars = [[labels objectAtIndex:i] length];
        for (NSDictionary *a in athletes) {
            NSArray *values = ESPNArrayValue(a, @"stats");
            if (i < [values count]) {
                NSUInteger l = [[values objectAtIndex:i] length];
                if (l > maxChars) maxChars = l;
            }
        }
        [chars addObject:[NSNumber numberWithUnsignedInteger:maxChars]];
        // 5.4 px per character plus cell padding, safe at 9 px Helvetica.
        [widths addObject:[NSNumber numberWithDouble:(maxChars * 5.4 + 3.0)]];
    }

    double budget = kESPNScreenWidth - kESPNNameColumn;
    double used = 0.0;
    NSUInteger nCols = 0;
    for (NSUInteger i = 0; i < nLabels; i++) {
        double w = [[widths objectAtIndex:i] doubleValue];
        if (nCols >= 3 && used + w > budget) break;
        used += w;
        nCols++;
    }
    if (nCols == 0) return;

    [body appendFormat:@"<div class=h>%@</div><table><colgroup><col width=\"%.0f\">",
                    ESPNHTMLEscape(abbr ?: @""), kESPNNameColumn];
    for (NSUInteger i = 0; i < nCols; i++)
        [body appendFormat:@"<col width=\"%.0f\">", [[widths objectAtIndex:i] doubleValue]];
    [body appendString:@"</colgroup><tr><th class=n>PLAYER</th>"];
    for (NSUInteger i = 0; i < nCols; i++)
        [body appendFormat:@"<th>%@</th>", ESPNHTMLEscape([labels objectAtIndex:i])];
    [body appendString:@"</tr>"];

    for (NSDictionary *a in athletes) {
        NSArray *values = ESPNArrayValue(a, @"stats");
        if ([values count] == 0) continue;
        NSString *name = ESPNStringValue([a objectForKey:@"athlete"], @"displayName");
        if (![name length]) name = ESPNStringValue([a objectForKey:@"athlete"], @"shortName");
        [body appendFormat:@"<tr><td class=n>%@</td>", ESPNHTMLEscape(name ?: @"")];
        for (NSUInteger i = 0; i < nCols; i++)
            [body appendFormat:@"<td>%@</td>",
                            ESPNHTMLEscape(i < [values count] ? [values objectAtIndex:i] : @"-")];
        [body appendString:@"</tr>"];
    }
    [body appendString:@"</table>"];
}

static NSString *ESPNScoreBlock(NSDictionary *comp) {
    NSMutableString *out = [NSMutableString string];
    NSArray *competitors = ESPNArrayValue(comp, @"competitors");
    if ([competitors count]) {
        [out appendString:@"<div class=score>"];
        for (NSDictionary *c in ESPNOrderedCompetitors(competitors)) {
            NSString *abbr = ESPNStringValue([c objectForKey:@"team"], @"abbreviation");
            NSString *score = ESPNStringValue(c, @"score");
            [out appendFormat:@"<div class=t><span>%@</span><span class=s>%@</span></div>",
                             ESPNHTMLEscape(abbr), ESPNHTMLEscape(score ?: @"-")];
        }
        [out appendString:@"</div>"];
        NSString *detail = ESPNStringValue([[comp objectForKey:@"status"] objectForKey:@"type"], @"detail");
        if ([detail length]) [out appendFormat:@"<div class=status>%@</div>", ESPNHTMLEscape(detail)];
    }
    return out;
}

static NSDictionary *ESPNGameHeader(NSData *json) {
    id root = nil;
    if ([json length]) root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    if (![root isKindOfClass:[NSDictionary class]]) return nil;
    NSArray *comps = ESPNArrayValue([root objectForKey:@"header"], @"competitions");
    return [comps count] ? [comps objectAtIndex:0] : nil;
}

static NSString *ESPNBoxScoreHTML(NSData *json) {
    if (![ESPNGameHeader(json) isKindOfClass:[NSDictionary class]])
        return ESPNBoxScorePage(@"Box score",
                                @"<div class=bar>BOX SCORE</div>"
                                 "<div class=none>This game has no box score available.</div>");

    id root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSMutableString *body = [NSMutableString string];
    [body appendString:@"<div class=bar>BOX SCORE</div>"];
    [body appendString:ESPNScoreBlock(ESPNGameHeader(json))];

    NSArray *players = ESPNArrayValue([root objectForKey:@"boxscore"], @"players");
    if ([players count] == 0)
        [body appendString:@"<div class=none>ESPN has not published a stat line for this game.</div>"];

    // The header's away/home order decides the table order too.
    NSMutableArray *teamOrder = [NSMutableArray array];
    for (NSDictionary *c in ESPNOrderedCompetitors(
             ESPNArrayValue(ESPNGameHeader(json), @"competitors"))) {
        NSString *abbr = ESPNStringValue([c objectForKey:@"team"], @"abbreviation");
        if ([abbr length]) [teamOrder addObject:abbr];
    }

    for (NSString *abbr in teamOrder) {
        for (NSDictionary *group in players) {
            if (![[ESPNStringValue([group objectForKey:@"team"], @"abbreviation")
                   uppercaseString] isEqualToString:[abbr uppercaseString]]) continue;
            NSArray *stats = ESPNArrayValue(group, @"statistics");
            if ([stats count] == 0) continue;
            NSDictionary *stat = [stats objectAtIndex:0];
            ESPNAppendTeamTable(body, abbr, ESPNArrayValue(stat, @"labels"),
                                ESPNArrayValue(stat, @"athletes"));
        }
    }

    return ESPNBoxScorePage(@"Box score", body);
}

// RECAP: the same game summary carries ESPN's recap article in `article.story`.
// It is already HTML, so it is embedded as-is; only links are left for the web
// view to follow.
static NSString *ESPNArticleHTML(NSData *json, BOOL preview) {
    NSDictionary *game = ESPNGameHeader(json);
    NSString *state = ESPNStringValue([[game objectForKey:@"status"] objectForKey:@"type"], @"state");
    if ([state caseInsensitiveCompare:@"pre"] == NSOrderedSame) preview = YES;
    NSString *bar = preview ? @"PREVIEW" : @"RECAP";
    if (![game isKindOfClass:[NSDictionary class]]) {
        NSMutableString *page = [NSMutableString string];
        [page appendFormat:@"<div class=bar>%@</div>", bar];
        [page appendFormat:@"<div class=none>ESPN has no %@ for this game.</div>",
                           preview ? @"preview" : @"recap"];
        return ESPNBoxScorePage(bar, page);
    }

    id root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSMutableString *body = [NSMutableString string];
    [body appendFormat:@"<div class=bar>%@</div>", bar];
    [body appendString:ESPNScoreBlock(game)];

    NSDictionary *article = [root objectForKey:@"article"];
    NSString *headline = ESPNStringValue(article, @"headline");
    NSString *story = ESPNStringValue(article, @"story");
    if ([headline length] == 0 && [story length] == 0) {
        [body appendFormat:@"<div class=none>ESPN has not published a %@ for this game yet.</div>",
                           preview ? @"preview" : @"recap"];
        return ESPNBoxScorePage(bar, body);
    }

    [body appendString:@"<div class=story>"];
    if ([headline length])
        [body appendFormat:@"<h2>%@</h2>", ESPNHTMLEscape(headline)];
    NSMutableArray *by = [NSMutableArray array];
    NSString *source = ESPNStringValue(article, @"source");
    if ([source length]) [by addObject:source];
    NSString *published = ESPNStringValue(article, @"published");
    if ([published length]) [by addObject:published];
    if ([by count])
        [body appendFormat:@"<div class=by>%@</div>", ESPNHTMLEscape([by componentsJoinedByString:@" · "])];
    if ([story length]) [body appendString:story];
    [body appendString:@"</div>"];

    return ESPNBoxScorePage(bar, body);
}

// RECAP and PREVIEW are one URL with no `gcSection` at all: the app offers the
// tab its game deserves, so the payload's own state decides which it was.
static NSString *ESPNRecapHTML(NSData *json) { return ESPNArticleHTML(json, NO); }

// A story from the site API's news endpoint: the same `story` HTML as the recap,
// only the article is at the top level instead of under `article`.
static NSString *ESPNStoryHTML(NSData *json) {
    id root = nil;
    if ([json length]) root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSArray *items = ESPNArrayValue(root, @"headlines");
    NSDictionary *article = [items count] ? [items objectAtIndex:0] : nil;
    NSString *headline = ESPNStringValue(article, @"headline");
    NSString *story = ESPNStringValue(article, @"story");
    if (![article isKindOfClass:[NSDictionary class]] || ([headline length] == 0 && [story length] == 0))
        return ESPNBoxScorePage(@"Story",
                                @"<div class=bar>STORY</div>"
                                 "<div class=none>This story is not available.</div>");

    NSMutableString *body = [NSMutableString string];
    [body appendString:@"<div class=bar>STORY</div><div class=story>"];
    if ([headline length]) [body appendFormat:@"<h2>%@</h2>", ESPNHTMLEscape(headline)];
    NSString *byline = ESPNStringValue(article, @"byline");
    NSString *published = ESPNStringValue(article, @"published");
    NSMutableArray *by = [NSMutableArray array];
    if ([byline length]) [by addObject:byline];
    if ([published length]) [by addObject:published];
    if ([by count])
        [body appendFormat:@"<div class=by>%@</div>", ESPNHTMLEscape([by componentsJoinedByString:@" · "])];
    if ([story length]) [body appendString:story];
    [body appendString:@"</div>"];
    return ESPNBoxScorePage(@"Story", body);
}

// A clip from the site API. iOS 6's <video> plays HLS, so the page points at the
// clip's HLS playlist and the device's own player takes it from there.
static NSString *ESPNVideoHTML(NSData *json) {
    id root = nil;
    if ([json length]) root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSArray *items = ESPNArrayValue(root, @"videos");
    NSDictionary *clip = [items count] ? [items objectAtIndex:0] : nil;
    NSDictionary *links = ESPNDictValue(clip, @"links");
    NSString *hls = ESPNStringValue(ESPNDictValue(ESPNDictValue(links, @"source"), @"HLS"),
                                    @"href");
    if (![clip isKindOfClass:[NSDictionary class]] || [hls length] == 0)
        return ESPNBoxScorePage(@"Video",
                                @"<div class=bar>VIDEO</div>"
                                 "<div class=none>This clip has no playable copy.</div>");

    NSString *headline = ESPNStringValue(clip, @"headline");
    NSString *description = ESPNStringValue(clip, @"description");
    NSString *poster = ESPNStringValue(ESPNDictValue(clip, @"posterImages"), @"default");
    if ([poster length] == 0) poster = ESPNStringValue(clip, @"thumbnail");
    // Plain http, as everywhere else here: the 2011 stack's TLS is what this
    // device cannot be relied on for, and ESPN's CDN answers http as well.
    if ([[hls lowercaseString] hasPrefix:@"https://"])
        hls = [@"http://" stringByAppendingString:[hls substringFromIndex:8]];
    NSMutableString *body = [NSMutableString string];
    [body appendString:@"<div class=bar>VIDEO</div><div class=story>"];
    [body appendFormat:@"<video controls=\"controls\" width=\"100%%\" poster=\"%@\" src=\"%@\"></video>",
                       ESPNHTMLEscape(poster ?: @""), ESPNHTMLEscape(hls)];
    if ([headline length]) [body appendFormat:@"<h2>%@</h2>", ESPNHTMLEscape(headline)];
    if ([description length]) [body appendFormat:@"<p>%@</p>", ESPNHTMLEscape(description)];
    [body appendString:@"</div>"];
    return ESPNBoxScorePage(@"Video", body);
}

// One stat by its name: the site API sends `stats[]` as name/displayValue pairs,
// so the column is found by name and nothing about a sport is assumed.
static NSString *ESPNStatValue(NSArray *stats, NSString *name) {
    for (NSDictionary *stat in stats) {
        if (![stat isKindOfClass:[NSDictionary class]]) continue;
        if ([ESPNStringValue(stat, @"name") caseInsensitiveCompare:name] == NSOrderedSame)
            return ESPNStringValue(stat, @"displayValue");
    }
    return nil;
}

// The standings tab: one block per conference, one row per team. The payload is
// the site API's v2 standings -- children[] of conferences, each carrying its own
// standings.entries[] with the team and its stats.
static NSString *ESPNStandingsHTML(NSData *json) {
    id root = nil;
    if ([json length]) root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSArray *children = ESPNArrayValue(root, @"children");
    if ([children count] == 0)
        return ESPNBoxScorePage(@"Standings",
                                @"<div class=bar>STANDINGS</div>"
                                 "<div class=none>ESPN has no standings for this sport.</div>");

    NSMutableString *body = [NSMutableString string];
    // Five columns on a 320 pt page: the team name takes a third, and the last
    // column keeps clear of the edge so GB is never cut off.
    [body appendString:@"<style>th.n,td.n{width:32%}th:last-child,td:last-child{padding-right:8px}"
                  "</style>"];
    [body appendString:@"<div class=bar>STANDINGS</div>"];
    BOOL wroteTable = NO;
    for (NSDictionary *child in children) {
        if (![child isKindOfClass:[NSDictionary class]]) continue;
        NSArray *entries = ESPNArrayValue(ESPNDictValue(child, @"standings"), @"entries");
        if ([entries count] == 0) continue;

        wroteTable = YES;
        NSString *conference = ESPNStringValue(child, @"name");
        if ([conference length])
            [body appendFormat:@"<div class=h>%@</div>", ESPNHTMLEscape(conference)];
        [body appendString:@"<table><tr><th class=n>TEAM</th><th>W</th><th>L</th>"
                          "<th>PCT</th><th>GB</th></tr>"];
        for (NSDictionary *entry in entries) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *team = ESPNDictValue(entry, @"team");
            NSArray *stats = ESPNArrayValue(entry, @"stats");
            NSString *abbr = ESPNStringValue(team, @"abbreviation");
            if ([abbr length] == 0) abbr = ESPNStringValue(team, @"shortDisplayName");
            if ([abbr length] == 0) continue;
            NSString *wins = ESPNStatValue(stats, @"wins");
            NSString *losses = ESPNStatValue(stats, @"losses");
            NSString *pct = ESPNStatValue(stats, @"winPercent");
            NSString *behind = ESPNStatValue(stats, @"gamesBehind");
            if ([behind length] == 0) behind = @"-";
            [body appendFormat:@"<tr><td class=n>%@</td><td>%@</td><td>%@</td>"
                               "<td>%@</td><td>%@</td></tr>",
                               ESPNHTMLEscape(abbr), ESPNHTMLEscape(wins ?: @"-"),
                               ESPNHTMLEscape(losses ?: @"-"), ESPNHTMLEscape(pct ?: @"-"),
                               ESPNHTMLEscape(behind)];
        }
        [body appendString:@"</table>"];
    }
    if (!wroteTable)
        [body appendString:@"<div class=none>ESPN has no standings for this sport yet.</div>"];
    return ESPNBoxScorePage(@"Standings", body);
}

#pragma mark - the game screen's button bar

// The bar is filled from the tile's own `buttons` array, and almost none of
// those links are ours: tickets and PickCenter leave the app for a page the 2011
// web view cannot render, and a watch link is a video page that is just as dead.
// The `gamecast` link is the one the tweak answers itself (RECAP, STATS, and the
// pre-game preview all resolve to it), so the bar is rebuilt from those alone
// and lays its buttons out again for the smaller set.
//
// A PickCenter button carries no `format` at all, only a share URL that leaves
// the app, so a missing format is a miss too -- it is not an unknown shape.
// Only an element that is not a dictionary with a `link` is kept: an empty bar
// is worse than a dead button.
static BOOL ESPNButtonIsRevivable(id button) {
    if (![button isKindOfClass:[NSDictionary class]]) return YES;
    id link = [(NSDictionary *)button objectForKey:@"link"];
    if (![link isKindOfClass:[NSDictionary class]]) return YES;
    id format = [(NSDictionary *)link objectForKey:@"format"];
    if (![format isKindOfClass:[NSString class]]) return NO;
    return ([(NSString *)format caseInsensitiveCompare:@"gamecast"] == NSOrderedSame);
}

static NSArray *ESPNRevivableButtons(NSArray *buttons) {
    if (![buttons isKindOfClass:[NSArray class]]) return buttons;
    NSUInteger total = [buttons count];
    if (total == 0) return buttons;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:total];
    for (id button in buttons) {
        if (ESPNButtonIsRevivable(button)) [kept addObject:button];
    }
    return ([kept count] == total) ? buttons : kept;
}

// Declared here because the app does not ship its headers. This one owns the
// board, the tab bar and the ad slot under them, so it is where that slot is
// reached and given back to the board.
@interface ESPNSCContentViewController : UIViewController
@end

// Declared here because the app does not ship its headers. The two setters are
// both used (the view is built with the array and can be given another later),
// so both are filtered; `layoutSubviews` is hooked only to reach `alertsButton`.
@interface ESPNSCScoreboardViewController : UIViewController
@end

@interface ESPNSCMacroButtonsView : UIView
- (id)initWithFrame:(CGRect)frame buttons:(NSArray *)buttons;
- (void)setButtons:(NSArray *)buttons;
- (UIButton *)alertsButton;
- (void)setupButtons;
@end

#pragma mark - the dead banner slot

// ScoreCenter keeps a 320x50 slot above the tab bar for an ad that no longer
// loads here, so it draws as a plain black cut-out. Its height goes to the board
// underneath it, and the empty slot is removed.
#define kESPNAdStrippedTag 0x45534e41

static void ESPNStripAdBand(UIView *content) {
    if (![content isKindOfClass:[UIView class]]) return;
    NSArray *subviews = [content subviews];
    if ([subviews count] < 2) return;

    // Find the board first: the tallest full-width view. Everything below it,
    // down to whatever closes the space, is the slot that no longer loads.
    CGFloat width = CGRectGetWidth([content bounds]);
    UIView *board = nil;
    for (UIView *v in subviews) {
        CGRect f = [v frame];
        if (f.size.width < width - 1) continue;
        if (!board || f.size.height > CGRectGetHeight([board frame])) board = v;
    }
    if (!board) return;

    CGFloat bottom = CGRectGetHeight([content bounds]);
    if (bottom < 1) bottom = CGRectGetMaxY([content frame]);
    CGFloat boardBottom = CGRectGetMaxY([board frame]);
    CGFloat strip = bottom - boardBottom;
    // The slot is one banner tall. A tab bar under the board is not part of it:
    // that is the iPhone, where the bar is a sibling of the board.
    UIView *bar = nil;
    for (UIView *v in subviews)
        if ([v isKindOfClass:[UITabBar class]]) bar = v;
    if (bar) {
        strip = CGRectGetMinY([bar frame]) - boardBottom;
        bottom = CGRectGetMinY([bar frame]);
        // Before 0.9.3 the slot was measured off the tab bar; keep that path.
        if (strip < 20) {
            for (UIView *v in subviews) {
                CGRect f = [v frame];
                if (v == bar || v == board) continue;
                if (f.size.height < 40 || f.size.height > 60) continue;
                if (f.size.width < width - 1) continue;
                if (fabs(CGRectGetMaxY(f) - bottom) > 1) continue;
                [v setHidden:YES];
                strip = f.size.height;
                break;
            }
        }
    }
    if (strip < 20 || strip > 90) return;

    // Anything that fills the slot is the dead slot itself.
    for (UIView *v in subviews) {
        if (v == board || v == bar) continue;
        CGRect f = [v frame];
        if (f.size.width < width - 1) continue;
        if (CGRectGetMinY(f) < boardBottom - 1) continue;
        [v setHidden:YES];
    }

    // The board takes the slot's height so the scores run to the bottom.
    CGRect f = [board frame];
    f.size.height += strip;
    [board setFrame:f];
    for (UIView *v in [board subviews]) {
        if (![v isKindOfClass:[UITableView class]]) continue;
        CGRect g = [v frame];
        g.size.height += strip;
        [v setFrame:g];
    }
    ESPNLog(@"band", @"filled the empty ad slot", nil, 0, (long long)strip, 0, NO, 1);
}

static void ESPNStripAdBandDeep(UIView *node) {
    if (![node isKindOfClass:[UIView class]]) return;
    ESPNStripAdBand(node);
    for (UIView *child in [node subviews]) ESPNStripAdBandDeep(child);
}

static void ESPNStripAdBandSoon(void) {
    // The tab bar lays its content out after the tap, so the scan waits for it.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ESPNStripAdBandDeep([[UIApplication sharedApplication] keyWindow]);
    });
}

@interface ESPNSCScoreboardMicroViewContainer : UIView
@end

%hook ESPNSCScoreboardViewController

- (void)viewDidLayoutSubviews {
    %orig;
    ESPNStripAdBand([self view]);
}

- (void)tabBar:(UITabBar *)tabBar didSelectItem:(UITabBarItem *)item {
    %orig;
    ESPNStripAdBandSoon();
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ESPNStripAdBandSoon();
}

%end

%hook ESPNSCContentViewController

- (void)viewDidLayoutSubviews {
    %orig;
    ESPNStripAdBand([self view]);
}

%end


%hook ESPNSCMacroButtonsView

- (id)initWithFrame:(CGRect)frame buttons:(NSArray *)buttons {
    return %orig(frame, ESPNRevivableButtons(buttons));
}

- (void)setButtons:(NSArray *)buttons {
    %orig(ESPNRevivableButtons(buttons));
}

- (void)setupButtons {
    %orig();
    // Alerts register through api.espn.com, which answers 404: a bell that can
    // never ring is dead weight next to the revivable buttons.
    UIButton *bell = [(id)self alertsButton];
    if ([bell isKindOfClass:[UIButton class]]) [bell setHidden:YES];
}

%end

#pragma mark - protocol

@interface RESPNProtocol : NSURLProtocol <NSURLConnectionDelegate, NSURLConnectionDataDelegate>
@property (nonatomic, strong) NSURLConnection *connection;
@property (nonatomic, strong) NSArray *candidates;
@property (nonatomic, assign) NSUInteger candidateIndex;
@property (nonatomic, assign) BOOL retrying;
@property (nonatomic, assign) double startedAt;
// An image is retried once on the other CDN name; this counts that try.
@property (nonatomic, assign) BOOL imageRetried;
@property (nonatomic, assign) BOOL servedFixture;
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, assign) long long bytes;
// Only for the Home route: its body has to be read before it can be answered.
@property (nonatomic, assign) BOOL contentProbe;
// STATS on the game screen: the body we read is the site API's summary JSON and
// what goes back to the app is HTML we build from it.
@property (nonatomic, assign) BOOL boxScoreMode;
@property (nonatomic, assign) BOOL recapMode;
@property (nonatomic, assign) BOOL standingsMode;
@property (nonatomic, assign) BOOL headlinesMode;
// Videos list, a video page and a story page: each held and rebuilt from the
// site API, with the page kind recorded here so deliver knows what to build.
@property (nonatomic, assign) BOOL videosListMode;
@property (nonatomic, assign) BOOL videoPageMode;
@property (nonatomic, assign) BOOL storyPageMode;
// The URL this connection is actually dialing, so a 403 can be retried on the
// other site API name without losing which candidate we were on.
@property (nonatomic, strong) NSURL *dialTarget;
@property (nonatomic, assign) BOOL triedAlternate;
@property (nonatomic, strong) NSMutableData *probeBuffer;
@property (nonatomic, strong) NSDictionary *pendingHeaders;
@property (nonatomic, assign) NSInteger pendingStatus;
@end

@implementation RESPNProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    NSString *scheme = [[request URL] scheme];
    if (![scheme caseInsensitiveCompare:@"http"] && ![scheme caseInsensitiveCompare:@"https"])
        return NO;
    // The inner connection we open must not be intercepted again, or this
    // recurses until the app dies.
    if ([NSURLProtocol propertyForKey:kHandledKey inRequest:request]) return NO;
    return YES;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    NSURLRequest *request = [self request];
    NSString *url = [[request URL] absoluteString];
    self.startedAt = [NSDate timeIntervalSinceReferenceDate];
    self.statusCode = 0;
    self.bytes = 0;

    // Fixture first: lets one route be pinned while the mapping is checked.
    NSString *fixturePath = [[kFixtureDir stringByAppendingPathComponent:ESPNSlugForURL(url)]
                             stringByAppendingPathExtension:@"json"];
    NSData *fixture = [NSData dataWithContentsOfFile:fixturePath];
    if (fixture) {
        self.servedFixture = YES;
        NSHTTPURLResponse *resp =
            [[NSHTTPURLResponse alloc] initWithURL:[request URL]
                                        statusCode:200
                                       HTTPVersion:@"HTTP/1.1"
                                      headerFields:@{@"Content-Type": @"application/json",
                                                     @"Content-Length":
                                                         [NSString stringWithFormat:@"%lu",
                                                          (unsigned long)[fixture length]]}];
        [self.client URLProtocol:self didReceiveResponse:resp
              cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:fixture];
        [self.client URLProtocolDidFinishLoading:self];
        ESPNLog([request HTTPMethod], url, nil, 200, (long long)[fixture length],
                ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0, YES, 1);
        return;
    }

    // RECAP and STATS: the app wants a web page the origin no longer serves in a
    // form iOS 6 can run. Ask the site API for the same game instead, then
    // render the tab that was actually pressed -- box score or recap.
    ESPNGamecastMode gamecast = ESPNGamecastModeForURL([request URL]);
    if (gamecast != ESPNGamecastNone) {
        NSURL *summary = ESPNBoxScoreJSONURL([request URL]);
        if (summary) {
            self.boxScoreMode = (gamecast == ESPNGamecastBoxScore);
            self.recapMode = (gamecast == ESPNGamecastRecap);
            self.contentProbe = YES;   // hold the body; it is not for the app as-is
            self.candidates = [NSArray arrayWithObject:summary];
            self.candidateIndex = 0;
            [self dial:summary];
            return;
        }
    }

    // Videos and stories: the app's own page for a clip or an article is a web
    // page the 2011 view cannot draw. Ask the site API for the same item, and
    // build a page it can play or read.
    NSURL *apiItem = nil;
    if (ESPNIsVideoPageURL([request URL])) {
        apiItem = ESPNVideoClipAPIURL([request URL]);
        self.videoPageMode = YES;
    } else if (ESPNIsStoryPageURL([request URL])) {
        apiItem = ESPNStoryAPIURL([request URL]);
        self.storyPageMode = YES;
    }
    if (apiItem) {
        self.contentProbe = YES;
        self.candidates = [NSArray arrayWithObject:apiItem];
        self.candidateIndex = 0;
        [self dial:apiItem];
        return;
    }

    // Standings: the fourth tab answers with HTML that only says Sign In, so the
    // site API's own standings are drawn instead. Its payload is not what the
    // app asked for either, so it is held and handed over as a page.
    self.standingsMode = ESPNIsStandingsURL([request URL]);

    // Headlines: the frozen v3 payload has to be held and repacked, even for a
    // single league, not only for the `sport=top` walk.
    self.headlinesMode = ESPNIsHeadlinesURL([request URL]);
    self.videosListMode = ESPNIsVideosListURL([request URL]);
    self.contentProbe = ESPNIsTopSlugURL([request URL]) || self.headlinesMode ||
                        self.videosListMode || self.standingsMode;
    self.candidates = ESPNCandidatesForURLPreferring(
        [request URL], self.contentProbe ? ESPNCachedTopLeague(ESPNTopRouteKey([request URL])) : nil);
    if ([self.candidates count] == 0) {
        [self dial:[request URL]];
        return;
    }
    self.candidateIndex = 0;
    self.triedAlternate = NO;
    [self dial:[self.candidates objectAtIndex:0]];
}

// Open a connection to `target`, carrying the app's method and headers. The
// handled marker keeps this protocol from seeing its own request.
- (void)dial:(NSURL *)target {
    NSURLRequest *original = [self request];
    self.dialTarget = target;
    // An image is small, so it does not need the full 25 s grace, and the host
    // that stopped answering gets a short leash instead of a long stall.
    NSTimeInterval timeout = 25.0;
    if (ESPNIsImageURL(target)) timeout = (ESPNIsDeadImageHost(target) ? 6.0 : 12.0);
    NSMutableURLRequest *copy = [NSMutableURLRequest requestWithURL:target
                                                        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                    timeoutInterval:timeout];
    [copy setHTTPMethod:[original HTTPMethod]];
    // ESPN's edge wants JSON; the app already sends this, but say it anyway.
    [copy setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [NSURLProtocol setProperty:@YES forKey:kHandledKey inRequest:copy];
    self.statusCode = 0;
    self.bytes = 0;
    self.pendingStatus = 0;
    self.pendingHeaders = nil;
    self.probeBuffer = self.contentProbe ? [NSMutableData data] : nil;
    self.connection = [NSURLConnection connectionWithRequest:copy delegate:self];
}

- (void)stopLoading {
    [self.connection cancel];
    self.connection = nil;
}

// A 4xx/5xx from the first candidate is a wrong guess at a route, not a
// verdict: move to the next one before the app ever sees it.
// A board with nothing in it is a league that is out of season, and the same is
// true of headlines: `mlb` answers 200 with `"contents":[]` every winter. Both
// routes nest their items one level down, so one check covers both.
// Repack the site API's `articles` list into the `contents` envelope the
// ScoreCenter headlines list parses. Same fields the frozen v3 payload used:
// linkText, description, itemDate, link.uri and shareURL.
// Some Akamai edges answer the site API with "Access Denied" -- a 403 and an
// HTML page, not a verdict about the league -- while other edges serve the very
// same URL. Which edge a name resolves to is not ours to choose, and a refreshed
// scoreboard and the headlines tab cannot both lose that coin toss. ESPN serves
// the same payload on both site API names, so a 403 is retried on the other one
// before the candidate counts as a miss.
static NSURL *ESPNAlternateSiteHostURL(NSURL *url) {
    NSString *host = [[url host] lowercaseString];
    NSString *alt = nil;
    if ([host isEqualToString:@"site.api.espn.com"])
        alt = @"site.web.api.espn.com";
    else if ([host isEqualToString:@"site.web.api.espn.com"])
        alt = @"site.api.espn.com";
    if (![alt length]) return nil;

    NSMutableString *out = [NSMutableString stringWithFormat:@"%@://%@", [url scheme], alt];
    NSString *path = [url path];
    if ([path length]) [out appendString:path];
    NSString *query = [url query];
    if ([query length]) [out appendFormat:@"?%@", query];
    return [NSURL URLWithString:out];
}

static NSData *ESPNHeadlinesPayload(NSData *news, NSString *refreshURL) {
    id root = nil;
    if ([news length]) root = [NSJSONSerialization JSONObjectWithData:news options:0 error:NULL];
    NSArray *articles = ESPNArrayValue(root, @"articles");
    if (![articles isKindOfClass:[NSArray class]]) articles = [NSArray array];

    NSMutableArray *items = [NSMutableArray arrayWithCapacity:[articles count]];
    for (NSDictionary *a in articles) {
        if (![a isKindOfClass:[NSDictionary class]]) continue;
        NSString *sid = ESPNStringValue(a, @"id");
        NSString *text = ESPNStringValue(a, @"headline");
        if ([text length] == 0) text = ESPNStringValue(a, @"linkText");
        if ([text length] == 0) continue;
        NSString *desc = ESPNStringValue(a, @"description");
        NSString *when = ESPNStringValue(a, @"published");
        if ([when length] == 0) when = ESPNStringValue(a, @"lastModified");
        NSString *share = ESPNStringValue([a objectForKey:@"links"], @"web");
        if (![share length]) share = @"";
        if ([share length] == 0) {
            NSDictionary *links = [a objectForKey:@"links"];
            if ([links isKindOfClass:[NSDictionary class]]) {
                NSDictionary *web = [links objectForKey:@"web"];
                if ([web isKindOfClass:[NSDictionary class]]) share = ESPNStringValue(web, @"href") ?: @"";
            }
        }

        NSMutableDictionary *item = [NSMutableDictionary dictionary];
        [item setObject:(sid ?: @"") forKey:@"id"];
        [item setObject:text forKey:@"linkText"];
        [item setObject:text forKey:@"headline"];
        [item setObject:(desc ?: @"") forKey:@"description"];
        [item setObject:(when ?: @"") forKey:@"itemDate"];
        [item setObject:(when ?: @"") forKey:@"lastModified"];
        [item setObject:share forKey:@"shareURL"];
        [item setObject:[NSDictionary dictionaryWithObjectsAndKeys:
                         @"internal", @"type",
                         @"story", @"format",
                         @"", @"defaultFormat",
                         [NSString stringWithFormat:@"storyId=%@&appsrc=sc", sid ?: @""], @"uri",
                         @"", @"deleteUri", nil] forKey:@"link"];
        [items addObject:item];
    }

    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                                 @"itemDate", @"sort", items, @"contents", nil]], @"contents",
        [NSDictionary dictionaryWithObjectsAndKeys:(refreshURL ?: @""), @"url", nil], @"refresh",
        nil];
    return [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
}

// The Videos tab reads the same `contents` envelope as Headlines. Each clip is
// one item; its link opens the video page, which the tweak builds itself.
static NSData *ESPNVideosPayload(NSData *clips, NSString *refreshURL) {
    id root = nil;
    if ([clips length]) root = [NSJSONSerialization JSONObjectWithData:clips options:0 error:NULL];
    NSArray *videos = ESPNArrayValue(root, @"videos");
    if (![videos isKindOfClass:[NSArray class]]) videos = [NSArray array];

    NSMutableArray *items = [NSMutableArray arrayWithCapacity:[videos count]];
    for (NSDictionary *v in videos) {
        if (![v isKindOfClass:[NSDictionary class]]) continue;
        NSString *vid = ESPNStringValue(v, @"id");
        NSString *text = ESPNStringValue(v, @"headline");
        if ([vid length] == 0 || [text length] == 0) continue;
        NSString *desc = ESPNStringValue(v, @"description");
        NSString *when = ESPNStringValue(v, @"lastModified");
        NSString *poster = ESPNStringValue(ESPNDictValue(v, @"posterImages"), @"default");
        if ([poster length] == 0) poster = ESPNStringValue(v, @"thumbnail");
        NSString *duration = ESPNDurationText([v objectForKey:@"duration"]);

        NSMutableDictionary *item = [NSMutableDictionary dictionary];
        [item setObject:vid forKey:@"id"];
        [item setObject:text forKey:@"linkText"];
        [item setObject:text forKey:@"headline"];
        [item setObject:(desc ?: @"") forKey:@"description"];
        [item setObject:(when ?: @"") forKey:@"itemDate"];
        [item setObject:(duration ?: @"") forKey:@"duration"];
        // The tab parses `image` as an object, not a bare string.
        [item setObject:[NSDictionary dictionaryWithObject:(poster ?: @"") forKey:@"uri"]
                 forKey:@"image"];
        [item setObject:[NSDictionary dictionaryWithObjectsAndKeys:
                         @"internal", @"type",
                         @"video", @"format",
                         @"", @"defaultFormat",
                         [NSString stringWithFormat:@"vid=%@&appsrc=sc", vid], @"uri",
                         @"", @"deleteUri", nil] forKey:@"link"];
        [items addObject:item];
    }

    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                                 @"itemDate", @"sort", items, @"contents", nil]], @"contents",
        [NSDictionary dictionaryWithObjectsAndKeys:(refreshURL ?: @""), @"url", nil], @"refresh",
        nil];
    return [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
}

- (BOOL)probeHasContent {
    if ([self.probeBuffer length] == 0) return NO;
    id json = [NSJSONSerialization JSONObjectWithData:self.probeBuffer options:0 error:NULL];
    if (![json isKindOfClass:[NSDictionary class]]) return NO;
    if (self.headlinesMode) {
        id articles = [json objectForKey:@"articles"];
        return ([articles isKindOfClass:[NSArray class]] && [articles count] > 0);
    }
    if (self.videosListMode) {
        id videos = [json objectForKey:@"videos"];
        return ([videos isKindOfClass:[NSArray class]] && [videos count] > 0);
    }
    if (self.standingsMode) {
        id children = [json objectForKey:@"children"];
        if (![children isKindOfClass:[NSArray class]]) return NO;
        for (id child in children) {
            NSArray *entries = ESPNArrayValue(ESPNDictValue(child, @"standings"), @"entries");
            if ([entries count] > 0) return YES;
        }
        return NO;
    }
    id sections = [json objectForKey:@"contents"];
    if (![sections isKindOfClass:[NSArray class]] || [sections count] == 0) return NO;
    for (id section in sections) {
        if (![section isKindOfClass:[NSDictionary class]]) continue;
        id tiles = [section objectForKey:@"contents"];
        if ([tiles isKindOfClass:[NSArray class]] && [tiles count] > 0) return YES;
    }
    return NO;
}

- (void)deliverProbeWithEvents:(BOOL)hasEvents {
    // Remember the league that answered, so the next Home load goes straight to
    // it instead of walking the season. An empty board is never cached: that is
    // the case the full walk exists for.
    if (hasEvents) {
        NSString *dialed = nil;
        if (self.candidateIndex < [self.candidates count])
            dialed = [[self.candidates objectAtIndex:self.candidateIndex] absoluteString];
        NSString *league = ESPNLeagueInURL([NSURL URLWithString:dialed]);
        NSString *route = ESPNTopRouteKey([[self request] URL]);
        if (league && route) ESPNCacheTopLeague(route, league);
    }

    NSData *payload = self.probeBuffer;
    if (self.headlinesMode) {
        payload = ESPNHeadlinesPayload(self.probeBuffer,
                                       [[[self request] URL] absoluteString]);
    }
    if (self.videosListMode) {
        payload = ESPNVideosPayload(self.probeBuffer,
                                    [[[self request] URL] absoluteString]);
    }

    NSHTTPURLResponse *clean =
        [[NSHTTPURLResponse alloc] initWithURL:[[self request] URL]
                                    statusCode:(self.pendingStatus ? self.pendingStatus : 200)
                                   HTTPVersion:@"HTTP/1.1"
                                  headerFields:(self.pendingHeaders ? self.pendingHeaders
                                                                     : [NSDictionary dictionary])];
    // The clip list is a rolling feed: never let the app hold a copy, so opening
    // the tab shows what ESPN has now, not what it had last time.
    [self.client URLProtocol:self didReceiveResponse:clean
          cacheStoragePolicy:(self.videosListMode ? NSURLCacheStorageNotAllowed
                                                  : NSURLCacheStorageAllowed)];
    if ([payload length]) [self.client URLProtocol:self didLoadData:payload];
    [self.client URLProtocolDidFinishLoading:self];

    NSString *url = [[[self request] URL] absoluteString];
    NSString *dialed = nil;
    if (self.candidateIndex < [self.candidates count])
        dialed = [[self.candidates objectAtIndex:self.candidateIndex] absoluteString];
    ESPNLog([[self request] HTTPMethod], url, dialed, self.pendingStatus,
            (long long)[payload length],
            ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0,
            NO, (NSInteger)self.candidateIndex + 1);

    // Every board the app draws goes through here, so this is also the point to
    // clear the dead ad slot: the response arrives just before the layout does.
    ESPNStripAdBandSoon();
}

- (void)deliverBoxScore {
    NSString *html = nil;
    if (self.videoPageMode)      html = ESPNVideoHTML(self.probeBuffer);
    else if (self.storyPageMode) html = ESPNStoryHTML(self.probeBuffer);
    else if (self.recapMode)     html = ESPNRecapHTML(self.probeBuffer);
    else if (self.standingsMode) html = ESPNStandingsHTML(self.probeBuffer);
    else                         html = ESPNBoxScoreHTML(self.probeBuffer);
    NSData *data = [html dataUsingEncoding:NSUTF8StringEncoding];
    NSHTTPURLResponse *resp =
        [[NSHTTPURLResponse alloc] initWithURL:[[self request] URL]
                                    statusCode:200
                                   HTTPVersion:@"HTTP/1.1"
                                  headerFields:@{@"Content-Type": @"text/html; charset=utf-8",
                                                 @"Content-Length":
                                                     [NSString stringWithFormat:@"%lu",
                                                      (unsigned long)[data length]]}];
    [self.client URLProtocol:self didReceiveResponse:resp
          cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:data];
    [self.client URLProtocolDidFinishLoading:self];

    NSString *dialed = ([self.candidates count] ?
                        [[self.candidates objectAtIndex:0] absoluteString] : nil);
    ESPNLog([[self request] HTTPMethod], [[[self request] URL] absoluteString], dialed, 200,
            (long long)[data length],
            ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0, NO, 1);
}

- (BOOL)advanceCandidate {
    if (self.candidateIndex + 1 >= [self.candidates count]) return NO;
    self.candidateIndex++;
    self.triedAlternate = NO;
    self.retrying = YES;
    [self.connection cancel];
    self.connection = nil;
    [self dial:[self.candidates objectAtIndex:self.candidateIndex]];
    return YES;
}

#pragma mark NSURLConnection delegate

- (void)connection:(NSURLConnection *)connection didReceiveResponse:(NSURLResponse *)response {
    NSInteger status = 0;
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        status = [(NSHTTPURLResponse *)response statusCode];
        self.statusCode = status;
    }
    // A 403 from the site API names is an edge refusing the request, not an
    // answer about the league: try the other name once before moving on.
    if (status == 403 && !self.triedAlternate) {
        NSURL *alt = self.dialTarget ? ESPNAlternateSiteHostURL(self.dialTarget) : nil;
        if (alt) {
            self.triedAlternate = YES;
            self.retrying = YES;
            [self.connection cancel];
            self.connection = nil;
            [self dial:alt];
            return;
        }
    }
    if (status >= 400 && [self advanceCandidate]) return;

    // Headers the app must not inherit: Content-Encoding describes the bytes on
    // the wire, and NSURLConnection has already decompressed them for us.
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        [headers addEntriesFromDictionary:[(NSHTTPURLResponse *)response allHeaderFields]];
    }
    [headers removeObjectForKey:@"Content-Encoding"];
    [headers removeObjectForKey:@"Content-Length"];
    [headers removeObjectForKey:@"Transfer-Encoding"];
    if (self.contentProbe) {
        // Hold the answer until the body has been read: the app must not be
        // shown a 200 that turns out to be an empty board.
        self.pendingStatus = (status ? status : 200);
        self.pendingHeaders = headers;
        return;
    }
    NSHTTPURLResponse *clean =
        [[NSHTTPURLResponse alloc] initWithURL:[[self request] URL]
                                    statusCode:(status ? status : 200)
                                   HTTPVersion:@"HTTP/1.1"
                                  headerFields:headers];
    [self.client URLProtocol:self didReceiveResponse:clean
          cacheStoragePolicy:NSURLCacheStorageAllowed];
}

- (void)connection:(NSURLConnection *)connection didReceiveData:(NSData *)data {
    self.bytes += (long long)[data length];
    if (self.contentProbe) { [self.probeBuffer appendData:data]; return; }
    [self.client URLProtocol:self didLoadData:data];
}

- (void)connection:(NSURLConnection *)connection
didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge {
    [self.client URLProtocol:self didReceiveAuthenticationChallenge:challenge];
}

- (void)connection:(NSURLConnection *)connection didFailWithError:(NSError *)error {
    // Cancelling to try the next candidate lands here with NSURLErrorCancelled.
    if (self.retrying) { self.retrying = NO; return; }
    if (self.candidates && [self advanceCandidate]) return;

    // A logo or a poster that a busy edge dropped is asked for again, once, on
    // the other CDN name where there is one: the same path, other bytes host.
    NSURL *asked = [[self request] URL];
    if (!self.imageRetried && ESPNIsImageURL(asked)) {
        NSURL *mirror = ESPNMirroredImageURL(asked);
        NSURL *again = mirror ? mirror : asked;
        if (!mirror && ESPNIsDeadImageHost(asked)) again = nil;
        if (again) {
            self.imageRetried = YES;
            self.candidates = nil;
            self.candidateIndex = 0;
            [self dial:again];
            return;
        }
    }

    NSString *url = [[[self request] URL] absoluteString];
    ESPNLog([[self request] HTTPMethod], url, nil, [error code], 0,
            ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0,
            NO, (NSInteger)self.candidateIndex + 1);
    [self.client URLProtocol:self didFailWithError:error];
    self.connection = nil;
}

- (void)connectionDidFinishLoading:(NSURLConnection *)connection {
    // RECAP / STATS: the summary JSON is not what the web view asked for, so
    // build the page here and hand that over instead.
    if (self.boxScoreMode || self.recapMode || self.standingsMode ||
        self.videoPageMode || self.storyPageMode) {
        [self deliverBoxScore];
        self.connection = nil;
        return;
    }

    // Home / Headlines: keep trying leagues until one actually has items in hand.
    if (self.contentProbe) {
        BOOL hasEvents = [self probeHasContent];
        if (!hasEvents && [self advanceCandidate]) return;
        [self deliverProbeWithEvents:hasEvents];
        self.connection = nil;
        return;
    }

    NSString *url = [[[self request] URL] absoluteString];
    NSString *dialed = nil;
    if (self.candidates && self.candidateIndex < [self.candidates count])
        dialed = [[self.candidates objectAtIndex:self.candidateIndex] absoluteString];
    ESPNLog([[self request] HTTPMethod], url, dialed, self.statusCode, self.bytes,
            ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0,
            NO, (NSInteger)self.candidateIndex + 1);
    [self.client URLProtocolDidFinishLoading:self];
    self.connection = nil;
}

@end

#pragma mark - entry

// Register once, when Substrate loads the dylib into the app.
%ctor {
    @autoreleasepool {
        [NSURLProtocol registerClass:[RESPNProtocol class]];
    }
}
