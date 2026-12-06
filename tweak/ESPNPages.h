// The pages both dylibs draw, in one place: RE-SPN answers the iPhone app's
// STATS, RECAP, story and video screens with them, and RE-SPNPad answers the
// iPad app's standings web view with the same page.
//
// Nothing here is a page the app still serves itself. Each one is built from the
// JSON the site API answers with, and each is deliberately plain: one stylesheet
// in the head, tables, no script -- the UIWebView on 6.1.3 has no ES6 and no
// flexbox.

#import <Foundation/Foundation.h>

// The box score page: the app's STATS tab, the standings tab and the video page
// are all this page with a different body. Kept in one place so they share the
// same dark stylesheet.
//
// A page with a width of 0 lays itself out at the device's width (the iPhone's
// screen, which is the web view's width there). The iPad's panels are narrower
// than its screen, so its page is given the panel's width instead: `width=240`
// tells a 6.1.3 UIWebView to lay the page out at 240 pt and keep it at scale 1.
static NSString *ESPNBoxScorePageWidth(NSString *title, NSString *body, double width) {
    NSString *viewport = (width > 0)
        ? [NSString stringWithFormat:@"<meta name=\"viewport\" content=\"width=%.0f,initial-scale=1\">",
                                    width]
        : @"<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">";
    return [NSString stringWithFormat:
        @"<!DOCTYPE html><html><head>%@"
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
         ".story{max-width:640px;margin:0 auto;padding:0 8px 12px;font-size:12px;"
         "line-height:1.45;color:#ddd}"
         ".story h2{font-size:15px;line-height:1.3;color:#fff;margin:4px 0 6px}"
         ".story p{margin:0 0 9px}"
         ".story .by{color:#8d8d8d;font-size:10px;margin-bottom:10px}"
         ".story a{color:#79b8ff;text-decoration:none}"
         ".player{position:relative;max-width:640px;margin:0 auto}"
         ".player video{display:block;width:100%%;background:#000}"
         // A 6.1.3 web view shows a video's poster but no control until it is
         // tapped, so the poster carries a button of its own: a tap opens the
         // clip's mp4 in the device's player, while the video under it keeps the
         // HLS for the inline player.
         ".player .play{position:absolute;left:50%%;top:50%%;width:64px;height:64px;"
         "margin:-32px 0 0 -32px;background:rgba(0,0,0,.6);border:2px solid #fff;"
         "border-radius:34px;color:#fff;font:26px/58px Helvetica,Arial,sans-serif;"
         "text-align:center;text-decoration:none}"
         // The iPad's story page is a full-screen web view, where 12 px across
         // 768 pt is unreadable: a wide page gets the reader's type and measure.
         "@media (min-width:480px){.story{font-size:16px;line-height:1.55}"
         ".story h2{font-size:24px}.story .by{font-size:12px}}"
         "</style></head><body>%@</body></html>", viewport, title, body];
}

static NSString *ESPNBoxScorePage(NSString *title, NSString *body) {
    return ESPNBoxScorePageWidth(title, body, 0);
}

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

// A team entry's seed, from the `playoffSeed` stat. A payload without one sorts
// last, so nothing is lost.
static NSInteger ESPNSeedOf(id entry) {
    NSString *seed = ESPNStatValue(ESPNArrayValue(entry, @"stats"), @"playoffSeed");
    return [seed length] ? [seed integerValue] : NSIntegerMax;
}

static NSInteger ESPNSeedOrder(id a, id b, void *context) {
    (void)context;
    NSInteger first = ESPNSeedOf(a), second = ESPNSeedOf(b);
    if (first < second) return NSOrderedAscending;
    if (first > second) return NSOrderedDescending;
    return NSOrderedSame;
}

// The board's headline cell prints `lastModified` as it arrives, and the app's
// own payload carried "Wednesday, July 15, 2015"; the site API sends an ISO
// date ("2026-12-06T07:04:36Z"), which would print as is. It is put in the
// words the app's own payload used.
static NSString *ESPNHeadlineDate(NSString *published) {
    if ([published length] == 0) return nil;
    static NSDateFormatter *iso = nil;
    static NSDateFormatter *words = nil;
    if (!iso) {
        NSLocale *posix = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        iso = [[NSDateFormatter alloc] init];
        [iso setLocale:posix];
        [iso setDateFormat:@"yyyy-MM-dd'T'HH:mm:ss'Z'"];
        [iso setTimeZone:[NSTimeZone timeZoneWithAbbreviation:@"UTC"]];
        words = [[NSDateFormatter alloc] init];
        [words setLocale:[[NSLocale alloc] initWithLocaleIdentifier:@"en_US"]];
        [words setDateFormat:@"EEEE, MMMM d, yyyy"];
    }
    NSDate *date = [iso dateFromString:published];
    if (!date) {
        [iso setDateFormat:@"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"];
        date = [iso dateFromString:published];
        [iso setDateFormat:@"yyyy-MM-dd'T'HH:mm:ss'Z'"];
    }
    return date ? [words stringFromDate:date] : published;
}

// One headline item, in the shape both apps read: the iPhone's Headlines tab and
// the iPad's board both list a story as `linkText`, `description`, `itemDate` and
// a `storyId` link. Built from the site API's `articles[]`, whose headline,
// description and published date are the live ones.
static NSArray *ESPNHeadlineItems(NSData *news, NSString *league) {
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
        NSString *share = @"";
        NSDictionary *web = ESPNDictValue(ESPNDictValue(a, @"links"), @"web");
        if (web) share = ESPNStringValue(web, @"href") ?: @"";

        NSMutableDictionary *item = [NSMutableDictionary dictionary];
        [item setObject:(sid ?: @"") forKey:@"id"];
        [item setObject:text forKey:@"linkText"];
        [item setObject:text forKey:@"headline"];
        [item setObject:(desc ?: @"") forKey:@"description"];
        [item setObject:(when ?: @"") forKey:@"itemDate"];
        [item setObject:(ESPNHeadlineDate(when) ?: when ?: @"") forKey:@"lastModified"];
        [item setObject:share forKey:@"shareURL"];
        if ([league length])
            [item setObject:[NSDictionary dictionaryWithObjectsAndKeys:
                             league, @"league", league, @"sport", nil] forKey:@"omniture"];
        [item setObject:[NSDictionary dictionaryWithObjectsAndKeys:
                         @"internal", @"type",
                         @"story", @"format",
                         @"", @"defaultFormat",
                         [NSString stringWithFormat:@"storyId=%@&appsrc=sc", sid ?: @""], @"uri",
                         @"", @"deleteUri", nil] forKey:@"link"];
        [items addObject:item];
    }
    return items;
}

// The board's video posters are on media.video-cdn.espn.com, which stopped
// answering (measured 2026-12-06: 504 after 42 s from the desktop, -1001 after
// 6.5 s on the device), while the same file answers on the clip API's CDN as
// espnmedia-cdn.akamaized.net/espn/media/common/<rest> (200, 164 771 B in
// 0.1 s). Plain http, as everywhere else here.
static NSString *ESPNLiveVideoImage(NSString *uri) {
    NSString *dead = @"https://media.video-cdn.espn.com/images/";
    if ([uri length] == 0 || ![uri hasPrefix:dead]) return uri;
    return [@"http://espnmedia-cdn.akamaized.net/espn/media/common/"
            stringByAppendingString:[uri substringFromIndex:[dead length]]];
}

// The iPad's board carries its headlines and its videos in the dashboard
// payload, and both have frozen on the app's side of the wire: measured on
// 2026-12-06, every NBA headline is from July 2015 (`itemDate`
// `2015-07-15T22:07:43Z`) and every video poster is on a host that answers
// 504. The live news replaces the headlines section's items, the clips' posters
// are pointed at the CDN copy, and the app's Cold Hard Facts cell is dropped:
// its own page is a static 2015 fact, the same on every request.
static NSData *ESPNDashboardWithHeadlines(NSData *dashboard, NSData *news, NSString *league) {
    id root = nil;
    if ([dashboard length])
        root = [NSJSONSerialization JSONObjectWithData:dashboard
                                              options:NSJSONReadingMutableContainers
                                                error:NULL];
    NSDictionary *board = ESPNDictValue(root, @"dashboard");
    NSArray *sections = ESPNArrayValue(board, @"sections");
    if (![sections count]) return dashboard;

    BOOL changed = NO;
    NSArray *live = ESPNHeadlineItems(news, league);
    if ([live count]) {
        BOOL found = NO;
        for (NSDictionary *section in sections) {
            if (![section isKindOfClass:[NSDictionary class]]) continue;
            if ([ESPNStringValue(section, @"type") caseInsensitiveCompare:@"headlines"] != NSOrderedSame)
                continue;
            for (NSDictionary *sectionBody in ESPNArrayValue(section, @"contents")) {
                if (![sectionBody isKindOfClass:[NSDictionary class]]) continue;
                [(NSMutableDictionary *)sectionBody setObject:live forKey:@"contents"];
                changed = YES;
                found = YES;
            }
        }
        // Some boards have no Headlines section at all (measured 2026-12-06:
        // NCAAF, NCAAM, EPL and LaLiga), and the panel would stay empty. The
        // section is added in the app's own shape, after the others.
        if (!found) {
            NSDictionary *section = [NSDictionary dictionaryWithObjectsAndKeys:
                @"headlines", @"type",
                @"Headlines", @"header",
                [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"itemDate", @"sort", live, @"contents", nil]], @"contents",
                nil];
            [(NSMutableArray *)sections addObject:section];
            changed = YES;
        }
    }

    // The videos' titles are live; only their posters are on the dead host.
    for (NSDictionary *section in sections) {
        if (![section isKindOfClass:[NSDictionary class]]) continue;
        if ([ESPNStringValue(section, @"type") caseInsensitiveCompare:@"videos"] != NSOrderedSame)
            continue;
        for (NSDictionary *sectionBody in ESPNArrayValue(section, @"contents")) {
            for (NSDictionary *item in ESPNArrayValue(sectionBody, @"contents")) {
                NSDictionary *image = ESPNDictValue(item, @"image");
                NSString *uri = ESPNStringValue(image, @"uri");
                NSString *poster = ESPNLiveVideoImage(uri);
                if (poster == uri) continue;
                [(NSMutableDictionary *)image setObject:poster forKey:@"uri"];
                changed = YES;
            }
        }
    }
    if (!changed) return dashboard;
    return [NSJSONSerialization dataWithJSONObject:root options:0 error:NULL];
}

// The story's own links lead to espn.com, which the app's web view cannot use:
// a tap on one leaves the reader for a site that goes nowhere. The text is kept
// and the links are dropped, so the page is a reader.
static NSString *ESPNWithoutLinks(NSString *html) {
    if ([html length] == 0) return html;
    NSMutableString *out = [NSMutableString stringWithString:html];
    NSArray *patterns = [NSArray arrayWithObjects:@"<a\\b[^>]*>", @"</a>", nil];
    for (NSString *pattern in patterns) {
        NSRegularExpression *regex =
            [NSRegularExpression regularExpressionWithPattern:pattern
                                                     options:NSRegularExpressionCaseInsensitive
                                                       error:NULL];
        [regex replaceMatchesInString:out options:0
                               range:NSMakeRange(0, [out length]) withTemplate:@""];
    }
    return out;
}

// A story from the site API's news endpoint: the same `story` HTML as the recap,
// only the article is at the top level instead of under `article`. The iPhone's
// story page and the iPad's tapped story both draw it.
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
    if ([published length]) [by addObject:(ESPNHeadlineDate(published) ?: published)];
    if ([by count])
        [body appendFormat:@"<div class=by>%@</div>", ESPNHTMLEscape([by componentsJoinedByString:@" · "])];
    if ([story length]) [body appendString:ESPNWithoutLinks(story)];
    [body appendString:@"</div>"];
    return ESPNBoxScorePage(@"Story", body);
}

// A clip from the site API. iOS 6's <video> plays HLS, so the page points at the
// clip's HLS playlist and the device's own player takes it from there; a clip with
// no HLS falls back to its plain mp4, which the same player also takes.
static NSString *ESPNVideoHTML(NSData *json) {
    id root = nil;
    if ([json length]) root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSArray *items = ESPNArrayValue(root, @"videos");
    NSDictionary *clip = [items count] ? [items objectAtIndex:0] : nil;
    NSDictionary *source = ESPNDictValue(ESPNDictValue(clip, @"links"), @"source");
    NSString *hls = ESPNStringValue(ESPNDictValue(source, @"HLS"), @"href");
    if ([hls length] == 0) hls = ESPNStringValue(ESPNDictValue(source, @"HD"), @"href");
    if ([hls length] == 0) hls = ESPNStringValue(source, @"href");
    if (![clip isKindOfClass:[NSDictionary class]] || [hls length] == 0)
        return ESPNBoxScorePage(@"Video",
                                @"<div class=bar>VIDEO</div>"
                                 "<div class=none>This clip has no playable copy.</div>");

    NSString *headline = ESPNStringValue(clip, @"headline");
    NSString *description = ESPNStringValue(clip, @"description");
    // `posterImages.default` is an object of its own ({href,width,height}),
    // so the href is read from it, and the thumbnail is only a fallback.
    NSString *poster = ESPNStringValue(
        ESPNDictValue(ESPNDictValue(clip, @"posterImages"), @"default"), @"href");
    if ([poster length] == 0) poster = ESPNStringValue(clip, @"thumbnail");
    // Plain http, as everywhere else here: the 2011 stack's TLS is what this
    // device cannot be relied on for, and ESPN's CDN answers http as well.
    if ([[hls lowercaseString] hasPrefix:@"https://"])
        hls = [@"http://" stringByAppendingString:[hls substringFromIndex:8]];
    if ([[poster lowercaseString] hasPrefix:@"https://"])
        poster = [@"http://" stringByAppendingString:[poster substringFromIndex:8]];
    NSMutableString *body = [NSMutableString string];
    [body appendString:@"<div class=bar>VIDEO</div><div class=story>"];
    [body appendFormat:@"<div class=player><video id=v controls=\"controls\" width=\"100%%\""
                       " poster=\"%@\" src=\"%@\"></video>",
                       ESPNHTMLEscape(poster ?: @""), ESPNHTMLEscape(hls)];
    // The button plays the video element itself: a tap is the gesture iOS 6
    // wants for that, and nothing navigates, so a web view whose delegate
    // swallows its links (the iPad app's does) still starts the clip.
    [body appendString:@"<a class=play href=\"#\" onclick=\"var v=document.getElementById('v');"
                   "if(v){v.play();}return false;\">&#9654;</a>"];
    [body appendString:@"</div>"];
    if ([headline length]) [body appendFormat:@"<h2>%@</h2>", ESPNHTMLEscape(headline)];
    if ([description length]) [body appendFormat:@"<p>%@</p>", ESPNHTMLEscape(description)];
    [body appendString:@"</div>"];
    return ESPNBoxScorePage(@"Video", body);
}

// The standings tab: one block per conference, one row per team. The payload is
// the site API's v2 standings -- children[] of conferences, each carrying its own
// standings.entries[] with the team and its stats.
//
// The payload's own order is not the table's. Measured on 2026-12-06: the NBA
// lists its last seed first (MIL 5-18, seeded 15, first) and its first seed last
// (PHI 18-6, seeded 1, last), where ESPN's page runs 1 to 15; the NFL and NHL
// run the other way. Every team table is therefore put in `playoffSeed` order,
// with the seed in a `#` column, the way ESPN's own page shows it.
//
// Racing is the same shape with an athlete where a team would be: `team` is absent
// and `athlete` carries the driver, with `rank` and `championshipPts` as the two
// stats it has (measured on 2026-12-06: 40 entries, Kyle Larson first with
// rank 1 and 2501 points). That table reads POS, DRIVER, PTS.
static NSString *ESPNStandingsHTMLWidth(NSData *json, double width) {
    id root = nil;
    if ([json length]) root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSArray *children = ESPNArrayValue(root, @"children");
    if ([children count] == 0)
        return ESPNBoxScorePageWidth(@"Standings",
                                     @"<div class=bar>STANDINGS</div>"
                                      "<div class=none>ESPN has no standings for this sport.</div>",
                                     width);

    // Which table this is: the first entry with any standings says it, a team one
    // carries `team` and a driver one carries `athlete`.
    BOOL drivers = NO;
    for (NSDictionary *child in children) {
        if (![child isKindOfClass:[NSDictionary class]]) continue;
        NSArray *entries = ESPNArrayValue(ESPNDictValue(child, @"standings"), @"entries");
        if ([entries count] == 0) continue;
        drivers = (ESPNDictValue([entries objectAtIndex:0], @"athlete") != nil);
        break;
    }

    NSMutableString *body = [NSMutableString string];
    if (drivers)
        // Three columns: the position, the driver, and the points.
        [body appendString:@"<style>th.p,td.p{text-align:left;width:14%}"
                      "th.n,td.n{width:60%}th:last-child,td:last-child{padding-right:8px}"
                      "</style>"];
    else
        // Six columns: the seed, the team, then W, L, PCT and GB. The seed is two
        // digits at most, and the last column keeps clear of the edge so GB is
        // never cut off.
        [body appendString:@"<style>th.p,td.p{text-align:left;width:8%}"
                      "th.n,td.n{width:28%}th:last-child,td:last-child{padding-right:8px}"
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
        if (drivers)
            [body appendString:@"<table><tr><th class=p>POS</th><th class=n>DRIVER</th>"
                              "<th>PTS</th></tr>"];
        else
            [body appendString:@"<table><tr><th class=p>#</th><th class=n>TEAM</th><th>W</th>"
                              "<th>L</th><th>PCT</th><th>GB</th></tr>"];
        // A payload with seeds is put in seed order; one without any (a league
        // table) keeps the order it arrived in, which is the table's own.
        if (!drivers && [entries count] &&
            ESPNSeedOf([entries objectAtIndex:0]) != NSIntegerMax)
            entries = [entries sortedArrayUsingFunction:ESPNSeedOrder context:NULL];
        NSUInteger row = 0;
        for (NSDictionary *entry in entries) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            row++;
            NSArray *stats = ESPNArrayValue(entry, @"stats");
            if (drivers) {
                NSDictionary *athlete = ESPNDictValue(entry, @"athlete");
                NSString *driver = ESPNStringValue(athlete, @"displayName");
                if ([driver length] == 0) driver = ESPNStringValue(athlete, @"shortName");
                if ([driver length] == 0) continue;
                NSString *position = ESPNStatValue(stats, @"rank");
                NSString *points = ESPNStatValue(stats, @"championshipPts");
                [body appendFormat:@"<tr><td class=p>%@</td><td class=n>%@</td><td>%@</td></tr>",
                                   ESPNHTMLEscape(position ?: @"-"), ESPNHTMLEscape(driver),
                                   ESPNHTMLEscape(points ?: @"-")];
                continue;
            }
            NSDictionary *team = ESPNDictValue(entry, @"team");
            NSString *abbr = ESPNStringValue(team, @"abbreviation");
            if ([abbr length] == 0) abbr = ESPNStringValue(team, @"shortDisplayName");
            if ([abbr length] == 0) continue;
            NSString *seed = ESPNStatValue(stats, @"playoffSeed");
            if ([seed length] == 0)
                seed = [NSString stringWithFormat:@"%lu", (unsigned long)row];
            NSString *wins = ESPNStatValue(stats, @"wins");
            NSString *losses = ESPNStatValue(stats, @"losses");
            NSString *pct = ESPNStatValue(stats, @"winPercent");
            NSString *behind = ESPNStatValue(stats, @"gamesBehind");
            if ([behind length] == 0) behind = @"-";
            [body appendFormat:@"<tr><td class=p>%@</td><td class=n>%@</td><td>%@</td>"
                               "<td>%@</td><td>%@</td><td>%@</td></tr>",
                               ESPNHTMLEscape(seed), ESPNHTMLEscape(abbr),
                               ESPNHTMLEscape(wins ?: @"-"), ESPNHTMLEscape(losses ?: @"-"),
                               ESPNHTMLEscape(pct ?: @"-"), ESPNHTMLEscape(behind)];
        }
        [body appendString:@"</table>"];
    }
    if (!wroteTable)
        [body appendString:@"<div class=none>ESPN has no standings for this sport yet.</div>"];
    return ESPNBoxScorePageWidth(@"Standings", body, width);
}

static NSString *ESPNStandingsHTML(NSData *json) {
    return ESPNStandingsHTMLWidth(json, 0);
}
