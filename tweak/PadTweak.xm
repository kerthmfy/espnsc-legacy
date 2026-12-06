// RE-SPNPad -- the iPad app (ScoreCenterXL 3.1.3) on its own: this dylib is
// loaded only into that app, so nothing here has to answer for the iPhone.
//
// The iPad is an older code line: it asks `dashboard`, `standings/build` and
// `headlines/modules/chf` rather than the `v3/` routes, and every one of those
// is served unchanged by `www.espn.com`. So this dylib only has to move the
// host name, read the body and hand it back; there is no page to rebuild.
//
// It also fits the board to the window, which the app does not do by itself:
// its three panels are 739 pt wide in all, so the split view leans left, and
// its board is 66 pt short of the container's bottom, where the dead ad slot
// shows as a flat grey band. See PadFitBoard.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <MediaPlayer/MediaPlayer.h>
#import "ESPNRouter.h"
#import "ESPNPages.h"    // the standings page this web view draws

static NSString *const kPadHandledKey = @"RESPNPadHandled";

// The news endpoint refuses the iPad's own user agent (measured on 2026-12-06:
// the app's `ScoreCenter/82` UA on an iPad answers 403, 443 B) and accepts a
// desktop one, which is what the capture uses as well.
static NSString *const kPadNewsUserAgent =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
     "AppleWebKit/605.1.15 (KHTML, like Gecko) "
     "Version/17.0 Safari/605.1.15";

static void PadFitBoardSoon(void);
static double PadPanelWidth(void);

// Every request is logged next to the app, one JSON object a line.
static void PadLog(NSString *method, NSString *asked, NSString *dialed,
                   NSInteger status, long long bytes, NSTimeInterval ms) {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/espn-probe.jsonl"];
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    [entry setObject:[NSNumber numberWithDouble:
                      [NSDate timeIntervalSinceReferenceDate]] forKey:@"t"];
    [entry setObject:(method ?: @"GET") forKey:@"m"];
    [entry setObject:(asked ?: @"") forKey:@"u"];
    if ([dialed length]) [entry setObject:dialed forKey:@"v"];
    [entry setObject:[NSNumber numberWithInteger:status] forKey:@"s"];
    [entry setObject:[NSNumber numberWithLongLong:bytes] forKey:@"b"];
    [entry setObject:[NSNumber numberWithDouble:ms] forKey:@"ms"];
    NSData *line = [NSJSONSerialization dataWithJSONObject:entry options:0 error:NULL];
    FILE *file = fopen([path fileSystemRepresentation], "a");
    if (!file) return;
    fwrite([line bytes], 1, [line length], file);
    fputc('\n', file);
    fclose(file);
}

// The board's panels are a third of the screen wide (measured on 2026-12-06:
// 256 pt each in portrait, 341.33 in landscape). A page laid out at the
// screen's width (768) is clipped inside a panel -- that is why the standings
// table lost its W, L, PCT and GB columns -- so the page is laid out at the
// panel's width instead.
static double PadPanelWidth(void) {
    UIWindow *window = [[UIApplication sharedApplication] keyWindow];
    if (!window) return 240;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:window];
    while ([stack count]) {
        UIView *view = [stack lastObject];
        [stack removeLastObject];
        if ([NSStringFromClass([view class]) isEqualToString:@"ESPNSCScoreboardMicroView"])
            return CGRectGetWidth([view bounds]) / 3.0;
        [stack addObjectsFromArray:[view subviews]];
    }
    return 240;
}

@interface RESPNPadProtocol : NSURLProtocol <NSURLConnectionDelegate, NSURLConnectionDataDelegate>
@property (nonatomic, strong) NSURLConnection *connection;
@property (nonatomic, strong) NSArray *candidates;
@property (nonatomic, assign) NSUInteger candidateIndex;
@property (nonatomic, assign) BOOL imageRetried;
@property (nonatomic, assign) BOOL retrying;
@property (nonatomic, assign) BOOL cancelled;
@property (nonatomic, assign) NSInteger pageMode;   // 0 none, 1 story, 2 clip
@property (nonatomic, strong) id player;
@property (nonatomic, assign) double startedAt;
@property (nonatomic, strong) NSURL *dialTarget;
@property (nonatomic, assign) NSInteger pendingStatus;
@property (nonatomic, strong) NSDictionary *pendingHeaders;
@property (nonatomic, strong) NSMutableData *body;
@end

@implementation RESPNPadProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    NSString *scheme = [[request URL] scheme];
    if (![scheme caseInsensitiveCompare:@"http"] && ![scheme caseInsensitiveCompare:@"https"])
        return NO;
    // The inner connection must not be intercepted again, or this recurses.
    if ([NSURLProtocol propertyForKey:kPadHandledKey inRequest:request]) return NO;
    // Media is left to the device's own player: the AVFoundation loads a
    // playlist and its segments on a thread of its own, where a connection
    // started by this protocol is never serviced (a story's page timed out with
    // -1001 the same way), so a clip played black through here. A playlist, a
    // segment and an mp4 all pass through untouched.
    NSString *path = [[[request URL] path] lowercaseString];
    if ([path hasSuffix:@".m3u8"] || [path hasSuffix:@".ts"] || [path hasSuffix:@".mp4"])
        return NO;
    return YES;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    NSURLRequest *request = [self request];
    NSURL *url = [request URL];
    self.startedAt = [NSDate timeIntervalSinceReferenceDate];
    // A tapped story or clip opens an m.espn.com page that no longer exists.
    // Its content is rebuilt from the site API's JSON, as on the iPhone.
    NSURL *page = nil;
    if (ESPNIsStoryPageURL(url)) {
        self.pageMode = 1;
        page = ESPNStoryAPIURL(url);
    } else if (ESPNIsVideoPageURL(url)) {
        self.pageMode = 2;
        page = ESPNVideoClipAPIURL(url);
    }
    if (page) {
        self.candidates = [NSArray arrayWithObject:page];
        self.candidateIndex = 0;
        [self fetchPage:page];
        return;
    }
    self.candidates = ESPNCandidatesForURLPreferring(url, nil);
    if ([self.candidates count] == 0) {
        [self dial:url];
        return;
    }
    self.candidateIndex = 0;
    [self dial:[self.candidates objectAtIndex:0]];
}

// The iPad app's macro web view never starts a clip, whatever the page asks it
// to do (a link is swallowed by its webView:shouldStartLoadWithRequest:, and its
// <video> never gets the HLS), so the clip is given to the app's own player:
// the tap that opened this page is the gesture it needs, and the page stays
// behind it. MPMovieControlStyleFullscreen is 2.
- (void)playClip:(NSString *)hls {
    if ([hls length] == 0) return;
    NSURL *url = [NSURL URLWithString:hls];
    if (!url) return;
    MPMoviePlayerController *player =
        [[MPMoviePlayerController alloc] initWithContentURL:url];
    if (!player) return;
    self.player = player;
    // Fullscreen is the player's own window, with its own Done button. Its view
    // is not put into the app's window: that left the app looking at a black
    // movie view with the player's window behind it, and no way back.
    [player setControlStyle:MPMovieControlStyleFullscreen];
    [player prepareToPlay];
    [player play];

}

// A story's web view asks for its page on WebThread, and a connection started
// there timed out with -1001 after 25 s while the same URL answers in 0.7 s to
// curl on the device. The JSON is fetched off the main thread instead, with a
// handled request, so neither this protocol nor that run loop is in the way.
- (void)fetchPage:(NSURL *)target {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSData *json = nil;
        NSInteger status = 0;
        NSURLResponse *response = nil;
        NSError *error = nil;
        // These two endpoints are slow at times: measured 2026-12-06, the story
        // took 19 s for one user agent where the clip took 0.7 s. Two tries, 20 s
        // each, cover the slow edge without holding the app for a minute.
        for (int attempt = 0; attempt < 2 && ![json length]; attempt++) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:target
                cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20.0];
            [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
            // The content API is slow or refuses the app's own user agent too:
            // measured 2026-12-06, the same story took 19 s for ScoreCenter/82
            // and 0.086 s for a desktop one, and 0.024 s was taken for a clip.
            [request setValue:kPadNewsUserAgent forHTTPHeaderField:@"User-Agent"];
            [NSURLProtocol setProperty:@YES forKey:kPadHandledKey inRequest:request];
            response = nil;
            error = nil;
            json = [NSURLConnection sendSynchronousRequest:request
                                              returningResponse:&response
                                                          error:&error];
            status = 0;
            if ([response isKindOfClass:[NSHTTPURLResponse class]])
                status = [(NSHTTPURLResponse *)response statusCode];
            if (status >= 400) json = nil;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cancelled) return;
            // The builders answer a page even for no JSON: a reader saying the
            // story is not available beats an error the app restarts on.
            NSString *html = (self.pageMode == 2) ? ESPNVideoHTML(json)
                                                  : ESPNStoryHTML(json);
            NSData *body = [html dataUsingEncoding:NSUTF8StringEncoding];
            NSDictionary *headers = [NSDictionary dictionaryWithObjectsAndKeys:
                @"text/html; charset=utf-8", @"Content-Type", nil];
            NSHTTPURLResponse *clean =
                [[NSHTTPURLResponse alloc] initWithURL:[[self request] URL]
                                            statusCode:200
                                           HTTPVersion:@"HTTP/1.1"
                                          headerFields:headers];
            [self.client URLProtocol:self didReceiveResponse:clean
                  cacheStoragePolicy:NSURLCacheStorageAllowed];
            [self.client URLProtocol:self didLoadData:body];
            [self.client URLProtocolDidFinishLoading:self];
            PadLog([[self request] HTTPMethod], [[[self request] URL] absoluteString],
                   [target absoluteString], (status ? status : 200),
                   (long long)[body length],
                   ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0);
            // A clip's page comes with its player, opened over the page.
            if (self.pageMode == 2 && [json length]) {
                id root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
                NSArray *items = ESPNArrayValue(root, @"videos");
                NSDictionary *clip = [items count] ? [items objectAtIndex:0] : nil;
                NSDictionary *source = ESPNDictValue(ESPNDictValue(clip, @"links"), @"source");
                NSString *hls = ESPNStringValue(ESPNDictValue(source, @"HLS"), @"href");
                if ([hls length] == 0) hls = ESPNStringValue(ESPNDictValue(source, @"HD"), @"href");
                if ([hls length] == 0) hls = ESPNStringValue(source, @"href");
                if ([hls length] && [[hls lowercaseString] hasPrefix:@"https://"])
                    hls = [@"http://" stringByAppendingString:[hls substringFromIndex:8]];
                if ([hls length]) [self playClip:hls];
            }
        });
    });
}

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
    [copy setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    // A user agent the caller set on purpose is carried over: the news endpoint
    // refuses the app's own, so its fetch sets a desktop one and this keeps it.
    NSString *agent = [original valueForHTTPHeaderField:@"User-Agent"];
    if ([agent length]) [copy setValue:agent forHTTPHeaderField:@"User-Agent"];
    [NSURLProtocol setProperty:@YES forKey:kPadHandledKey inRequest:copy];
    self.pendingStatus = 0;
    self.pendingHeaders = nil;
    self.body = [NSMutableData data];
    self.connection = [NSURLConnection connectionWithRequest:copy delegate:self];
}

// The app cancels a load when the view that asked for it goes away. Without this
// the connection keeps running and calls back into a protocol that has finished.
- (void)stopLoading {
    // The answer may still be in flight (the news fetch below), and a client
    // that has stopped loading must not be called back into.
    self.cancelled = YES;
    NSURLConnection *current = self.connection;
    self.connection = nil;
    [current cancel];
}

- (BOOL)advanceCandidate {
    if (!self.candidates || self.candidateIndex + 1 >= [self.candidates count]) return NO;
    self.candidateIndex++;
    // Cancelling reports back as a failure; the flag makes that one report a no-op.
    self.retrying = YES;
    [self.connection cancel];
    [self dial:[self.candidates objectAtIndex:self.candidateIndex]];
    return YES;
}

// A connection that was cancelled, or replaced by the next candidate, still
// reports to this object. Only the current one may speak for the request.
- (void)connection:(NSURLConnection *)connection didReceiveResponse:(NSURLResponse *)response {
    if (connection != self.connection) return;
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        self.pendingStatus = [(NSHTTPURLResponse *)response statusCode];
        // Headers the app must not inherit: Content-Encoding and Content-Length
        // describe the bytes on the wire, and NSURLConnection has already
        // decompressed them for us. The JSON endpoints never noticed; the
        // standings web view did, and crashed on a page that said gzip.
        NSMutableDictionary *headers =
            [NSMutableDictionary dictionaryWithDictionary:
                [(NSHTTPURLResponse *)response allHeaderFields]];
        [headers removeObjectForKey:@"Content-Encoding"];
        [headers removeObjectForKey:@"Content-Length"];
        [headers removeObjectForKey:@"Transfer-Encoding"];
        self.pendingHeaders = headers;
    }
    [self.body setLength:0];
}

- (void)connection:(NSURLConnection *)connection didReceiveData:(NSData *)data {
    if (connection != self.connection) return;
    if ([self.body length] + [data length] >
        (NSUInteger)(ESPNIsImageURL([[self request] URL]) ? 4 * 1024 * 1024 : 16 * 1024 * 1024)) {
        [self.connection cancel];
        [self advanceCandidate];
        return;
    }
    [self.body appendData:data];
}

- (void)connection:(NSURLConnection *)connection
  didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge {
    if (connection != self.connection) return;
    // No page here needs an account, so a challenge is a miss like any other.
    if ([challenge previousFailureCount] == 0) {
        [[challenge sender] continueWithoutCredentialForAuthenticationChallenge:challenge];
        return;
    }
    [[challenge sender] cancelAuthenticationChallenge:challenge];
    [self.client URLProtocol:self didFailWithError:
        [NSError errorWithDomain:NSURLErrorDomain
                            code:NSURLErrorUserCancelledAuthentication
                        userInfo:nil]];
    self.connection = nil;
}

- (void)connectionDidFinishLoading:(NSURLConnection *)connection {
    if (connection != self.connection) return;
    NSInteger status = self.pendingStatus ? self.pendingStatus : 200;
    // A 4xx or 5xx, or an empty body, is a miss: try the next candidate.
    if ((status >= 400 || [self.body length] == 0) && [self advanceCandidate]) return;

    NSString *asked = [[[self request] URL] absoluteString];
    NSData *body = self.body;
    NSDictionary *headers = self.pendingHeaders ? self.pendingHeaders : [NSDictionary dictionary];
    // The standings tab is a web view of the app's, and the site API answers it
    // with JSON: it drew as raw text. The page is built from that JSON here,
    // and the Content-Type is what tells the web view to draw it.
    if ([asked rangeOfString:@"standings/build"].location != NSNotFound &&
        [body length] != 0) {
        body = [ESPNStandingsHTMLWidth(self.body, PadPanelWidth())
                dataUsingEncoding:NSUTF8StringEncoding];
        NSMutableDictionary *html = [NSMutableDictionary dictionaryWithDictionary:headers];
        [html setObject:@"text/html; charset=utf-8" forKey:@"Content-Type"];
        headers = html;
    }
    // The board's Headlines section is frozen as well (measured on 2026-12-06:
    // every NBA item is from July 2015), so the live news is fetched and
    // swapped in before the board is handed over.
    if ([asked rangeOfString:@"dashboard"].location != NSNotFound &&
        [body length] != 0 && [ESPNLeagueInURL([[self request] URL]) length]) {
        [self deliverDashboard:body headers:headers status:status asked:asked];
        return;
    }
    [self deliverBody:body headers:headers status:status asked:asked];
}

- (void)deliverDashboard:(NSData *)dashboard headers:(NSDictionary *)headers
                  status:(NSInteger)status asked:(NSString *)asked {
    NSString *league = ESPNLeagueInURL([[self request] URL]);
    NSURL *newsURL = ESPNHeadlinesNewsURL(league);
    if (!newsURL) {
        [self deliverBody:dashboard headers:headers status:status asked:asked];
        return;
    }
    // Off the main thread: the board's web view is waiting on this answer, and
    // the news is one small request of its own.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSMutableURLRequest *request =
            [NSMutableURLRequest requestWithURL:newsURL
                                    cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                timeoutInterval:8.0];
        [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [request setValue:kPadNewsUserAgent forHTTPHeaderField:@"User-Agent"];
        // Straight to the edge: this protocol would copy the header set on the
        // request, but the user agent has to survive to the wire either way.
        [NSURLProtocol setProperty:@YES forKey:kPadHandledKey inRequest:request];
        NSURLResponse *response = nil;
        NSError *error = nil;
        NSData *news = [NSURLConnection sendSynchronousRequest:request
                                              returningResponse:&response
                                                          error:&error];
        NSData *body = dashboard;
        if ([news length] && [response isKindOfClass:[NSHTTPURLResponse class]] &&
            [(NSHTTPURLResponse *)response statusCode] == 200)
            body = ESPNDashboardWithHeadlines(dashboard, news, league);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self deliverBody:body headers:headers status:status asked:asked];
        });
    });
}

- (void)deliverBody:(NSData *)body headers:(NSDictionary *)headers
             status:(NSInteger)status asked:(NSString *)asked {
    if (self.cancelled) return;
    NSHTTPURLResponse *clean =
        [[NSHTTPURLResponse alloc] initWithURL:[[self request] URL]
                                    statusCode:status
                                   HTTPVersion:@"HTTP/1.1"
                                  headerFields:headers];
    [self.client URLProtocol:self didReceiveResponse:clean
          cacheStoragePolicy:NSURLCacheStorageAllowed];
    if ([body length]) [self.client URLProtocol:self didLoadData:body];
    [self.client URLProtocolDidFinishLoading:self];

    PadLog([[self request] HTTPMethod], asked, ([self.dialTarget absoluteString] ?: nil),
           status, (long long)[body length],
           ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0);
    self.connection = nil;
    // A board request is the cue that the board is up or has just redrawn.
    if ([asked rangeOfString:@"dashboard"].location != NSNotFound ||
        [asked rangeOfString:@"standings"].location != NSNotFound ||
        [asked rangeOfString:@"headlines"].location != NSNotFound)
        PadFitBoardSoon();
}

- (void)connection:(NSURLConnection *)connection didFailWithError:(NSError *)error {
    if (connection != self.connection) return;
    if (self.retrying) { self.retrying = NO; return; }
    // A logo a busy edge dropped is asked for again once, on the other CDN name.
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
    if ([self advanceCandidate]) return;

    PadLog([[self request] HTTPMethod], [asked absoluteString],
           ([self.dialTarget absoluteString] ?: nil), [error code], 0,
           ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0);
    [self.client URLProtocol:self didFailWithError:error];
    self.connection = nil;
}

@end

// The iPad's board is laid out for a 768-pt screen but does not fill it: its
// three panels are 252, 247 and 240 wide (739 in all, so 29 pt is left over at
// the right of them, and the board looks pushed left), and the board is 848 tall
// inside a 960-pt container, so 66 pt of dead ad slot shows under it. Measured
// on the device on 2026-12-06: the board sits at y 46 in the container, the
// panels at x 731, 983 and 1230 in a 1470-pt pager. The panels take a third of
// the screen each, laid out from the scores page's own width, and the board and
// its content take the slot's height. Called after every request the board
// makes, because the app lays its frames out again on each tab change.
static void PadFitBoard(UIView *container) {
    UIView *micro = nil;
    for (UIView *v in [container subviews])
        if ([NSStringFromClass([v class]) isEqualToString:@"ESPNSCScoreboardMicroView"]) micro = v;
    if (!micro || ![micro isKindOfClass:[UIScrollView class]]) return;

    CGFloat screen = CGRectGetWidth([micro bounds]);
    CGFloat gap = CGRectGetHeight([container bounds]) -
                  (CGRectGetMinY([micro frame]) + CGRectGetHeight([micro frame]));
    BOOL fill = (gap > 20 && gap < 90);
    if (fill) {
        CGRect f = [micro frame];
        f.size.height += gap;
        [micro setFrame:f];
    }

    UIView *scores = nil;
    NSMutableArray *columns = [NSMutableArray array];
    for (UIView *v in [micro subviews]) {
        if ([NSStringFromClass([v class]) rangeOfString:@"ESPNSCPanel"].location == NSNotFound) continue;
        if (CGRectGetMinX([v frame]) < 1) scores = v;
        else [columns addObject:v];
    }
    if (!scores) return;

    NSMutableArray *panels = [NSMutableArray arrayWithObject:scores];
    [panels addObjectsFromArray:columns];
    for (UIView *panel in panels) {
        CGRect f = [panel frame];
        if (fill) f.size.height += gap;
        [panel setFrame:f];
        CGFloat panelHeight = CGRectGetHeight(f);
        for (UIView *inner in [panel subviews]) {
            CGRect g = [inner frame];
            if (!fill || g.size.height < panelHeight - 40) continue;
            g.size.height += gap;
            [inner setFrame:g];
        }
    }

    CGFloat scoresWidth = CGRectGetWidth([scores frame]);
    if ([columns count] != 3 || scoresWidth < screen - 100) return;
    CGFloat column = screen / 3.0;
    CGFloat x = scoresWidth;
    for (UIView *panel in columns) {
        CGRect f = [panel frame];
        f.origin.x = x;
        f.size.width = column;
        [panel setFrame:f];
        for (UIView *inner in [panel subviews]) {
            CGRect g = [inner frame];
            if (g.size.width < 100) continue;
            g.size.width = column - CGRectGetMinX(g) * 2;
            [inner setFrame:g];
        }
        x += column;
    }
    UIScrollView *scroll = (UIScrollView *)micro;
    CGSize size = [scroll contentSize];
    size.width = scoresWidth + screen;
    [scroll setContentSize:size];
    // Where the panels are in view, they start at the screen's edge, not 29 pt
    // along it.
    CGPoint offset = [scroll contentOffset];
    if (offset.x > scoresWidth - 60) {
        offset.x = scoresWidth;
        [scroll setContentOffset:offset animated:NO];
    }
}

static void (*sPadBoardLayout)(id, SEL) = NULL;

// The container's own layout, with the fit after it. The app lays its frames out
// again on every tab change and swipe, so this is where the fit belongs: one made
// from a request alone is undone by the next layout.
static void PadFitBoardLayout(id self, SEL _cmd) {
    if (sPadBoardLayout) sPadBoardLayout(self, _cmd);
    PadFitBoard((UIView *)self);
}

// The container's class lives in a bundle loaded after this dylib, so a Logos
// hook on it never attaches. At the first request its class is there, and its
// layout is taken over here instead.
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

// Run after each request a board makes: find the container, take its layout over
// the first time, and fit once in case it has already laid out.
// The Sign In button opens ESPN's login page in a web view, and that page's
// Bootstrap.js and i18n answer -1001 on this device, so the button only leads to
// a black screen: it is dead weight and it is hidden. The myESPN panel's sign-in
// is the same dead end and goes with it. Both are found by class name, at every
// board request, because the app builds its bar and its panel again on a restart.
static void PadHideSignIn(void) {
    UIWindow *window = [[UIApplication sharedApplication] keyWindow];
    if (!window) return;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:window];
    while ([stack count]) {
        UIView *view = [stack lastObject];
        [stack removeLastObject];
        NSString *name = NSStringFromClass([view class]);
        if ([name isEqualToString:@"ESPNSCNavigationBarLoginView"] ||
            [name rangeOfString:@"AuthenticatedPanel"].location != NSNotFound)
            [view setHidden:YES];
        [stack addObjectsFromArray:[view subviews]];
    }
}

static void PadFitBoardSoon(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIWindow *window = [[UIApplication sharedApplication] keyWindow];
        if (!window) return;
        NSMutableArray *stack = [NSMutableArray arrayWithObject:window];
        while ([stack count]) {
            UIView *view = [stack lastObject];
            [stack removeLastObject];
            if ([NSStringFromClass([view class]) isEqualToString:
                    @"ESPNSCScoreboardMicroViewContainer"]) {
                PadWatchBoard(view);
                PadFitBoard(view);
            }
            [stack addObjectsFromArray:[view subviews]];
        }
    });
}

// Signed out the app's Home is the myESPN panel, which has nothing to draw: it
// opens on a flat grey page. The sport the app last had open is not restored
// after a hard restart either, so the first sport in the drawer is selected here
// with the same tableView:didSelectRowAtIndexPath: a row tap makes, and the
// board opens in its place. The pick runs after the app's first request, because
// the drawer's table only exists once the app is up.
@interface ETRSlidingMenuViewController : UIViewController
- (void)toggleMenu;
@property (nonatomic, assign, readonly, getter=isMenuShowing) BOOL menuShowing;
@end

static void PadPickSportInDrawer(void) {
    UIWindow *window = [[UIApplication sharedApplication] keyWindow];
    if (!window) return;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:window];
    while ([stack count]) {
        UIView *view = [stack lastObject];
        [stack removeLastObject];
        if ([view isKindOfClass:[UITableView class]]) {
            UITableView *table = (UITableView *)view;
            id delegate = [table delegate];
            if ([NSStringFromClass([delegate class]) rangeOfString:@"MenuTableViewController"].location == NSNotFound)
                goto next;
            if (![delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
                goto next;
            if ([table numberOfSections] <= 2 || [table numberOfRowsInSection:2] == 0)
                goto next;
            // Section 2 is the sports list, and the NBA is the default board
            // (MLB, NFL, NBA, NHL, PGA, NASCAR in the app's own list). The row
            // is found by its name, and its place is only a fallback.
            NSInteger row = 2;
            for (NSInteger i = 0; i < (NSInteger)[table numberOfRowsInSection:2]; i++) {
                UITableViewCell *cell =
                    [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:2]];
                NSString *text = [[cell textLabel] text];
                if ([text caseInsensitiveCompare:@"NBA"] != NSOrderedSame) continue;
                row = i;
                break;
            }
            [delegate tableView:table
                didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:2]];
            PadLog(@"picked", @"the NBA board", nil, (NSInteger)row, 0, 0);
            return;
        }
    next:
        [stack addObjectsFromArray:[view subviews]];
    }
}

static void PadOpenOnABoard(void) {
    id root = [[[UIApplication sharedApplication] keyWindow] rootViewController];
    if (![root isKindOfClass:NSClassFromString(@"ETRSlidingMenuViewController")]) return;
    [(ETRSlidingMenuViewController *)root toggleMenu];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        PadPickSportInDrawer();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            id menu = [[[UIApplication sharedApplication] keyWindow] rootViewController];
            if ([menu isKindOfClass:NSClassFromString(@"ETRSlidingMenuViewController")] &&
                [(ETRSlidingMenuViewController *)menu isMenuShowing])
                [(ETRSlidingMenuViewController *)menu toggleMenu];
        });
    });
}

%ctor {
    @autoreleasepool {
        [NSURLProtocol registerClass:[RESPNPadProtocol class]];
        // The Home is chosen once the app is up, not before its drawer exists.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ PadOpenOnABoard(); });
        for (int i = 0; i < 3; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                            (int64_t)((1.0 + i * 1.5) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ PadHideSignIn(); });
        }
    }
}
