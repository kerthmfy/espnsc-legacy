// RE-SPNPad -- the iPad app (ScoreCenterXL 3.1.3) on its own: this dylib is
// loaded only into that app, so nothing here has to answer for the iPhone.
//
// The iPad is an older code line: it asks `dashboard`, `standings/build` and
// `headlines/modules/chf` rather than the `v3/` routes, and every one of those
// is served unchanged by `www.espn.com`. So this dylib only has to move the
// host name, read the body and hand it back; there is no page to rebuild.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "ESPNRouter.h"

static NSString *const kPadHandledKey = @"RESPNPadHandled";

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

// The iPad app's own classes load in bundles after this dylib is injected, so
// no hook on them attaches. The walk runs from the first request instead, which
// is proof enough that the app is up, and finds the dead surfaces by name.
static void ESPNHidePadDeadSurfaces(void) {
    UIWindow *window = [[UIApplication sharedApplication] keyWindow];
    if (!window) return;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:window];
    while ([stack count]) {
        UIView *view = [stack lastObject];
        [stack removeLastObject];
        NSString *name = NSStringFromClass([view class]);
        // No myESPN account can exist, so its sign-in panel and bar are dead.
        if ([name rangeOfString:@"AuthenticatedPanel"].location != NSNotFound ||
            [name rangeOfString:@"NavigationBarLoginView"].location != NSNotFound) {
            [view setHidden:YES];
        }
        [stack addObjectsFromArray:[view subviews]];
    }
}

// Signed out, the iPad's Home is the myESPN panel, which has nothing to draw.
// Its drawer is lazy, so it is opened first, then the first sport is selected by
// calling the same delegate method a finger's row tap does, and the drawer shuts
// again. Measured on the device: while the drawer is shut, the app has no table
// at all, so there is nothing to select until it is opened.
@interface ETRSlidingMenuViewController : UIViewController
- (void)toggleMenu;
@property (nonatomic, assign, readonly, getter=isMenuShowing) BOOL menuShowing;
@end

static void ESPNPickPadSportInDrawer(void) {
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
            if (![delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) goto next;
            if ([table numberOfSections] <= 2 || [table numberOfRowsInSection:2] == 0) goto next;
            // Section 2 is the sports list; row 0 is the one in season first.
            [delegate tableView:table
                didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:2]];
            PadLog(@"picked", @"first sport", nil, 0, 0, 0);
            return;
        }
    next:
        [stack addObjectsFromArray:[view subviews]];
    }
}

static void ESPNAutoPickPadSport(void) {
    id root = [[[UIApplication sharedApplication] keyWindow] rootViewController];
    // The class lives in the app, so it is looked up at run time: linking it
    // here would fail, since the tweak cannot link against the app.
    if (![root isKindOfClass:NSClassFromString(@"ETRSlidingMenuViewController")]) return;
    [(ETRSlidingMenuViewController *)root toggleMenu];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ESPNPickPadSportInDrawer();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            id root = [[[UIApplication sharedApplication] keyWindow] rootViewController];
            if ([root isKindOfClass:NSClassFromString(@"ETRSlidingMenuViewController")] &&
                [(ETRSlidingMenuViewController *)root isMenuShowing])
                [(ETRSlidingMenuViewController *)root toggleMenu];
        });
    });
}

@interface RESPNPadProtocol : NSURLProtocol <NSURLConnectionDelegate, NSURLConnectionDataDelegate>
@property (nonatomic, strong) NSURLConnection *connection;
@property (nonatomic, strong) NSArray *candidates;
@property (nonatomic, assign) NSUInteger candidateIndex;
@property (nonatomic, assign) BOOL imageRetried;
@property (nonatomic, assign) BOOL retrying;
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
    return YES;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    NSURLRequest *request = [self request];
    self.startedAt = [NSDate timeIntervalSinceReferenceDate];
    static BOOL walked = NO;
    if (!walked) {
        walked = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ ESPNHidePadDeadSurfaces(); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ ESPNAutoPickPadSport(); });
    }
    self.candidates = ESPNCandidatesForURLPreferring([request URL], nil);
    if ([self.candidates count] == 0) {
        [self dial:[request URL]];
        return;
    }
    self.candidateIndex = 0;
    [self dial:[self.candidates objectAtIndex:0]];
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
    [NSURLProtocol setProperty:@YES forKey:kPadHandledKey inRequest:copy];
    self.pendingStatus = 0;
    self.pendingHeaders = nil;
    self.body = [NSMutableData data];
    self.connection = [NSURLConnection connectionWithRequest:copy delegate:self];
}

// The app cancels a load when the view that asked for it goes away. Without this
// the connection keeps running and calls back into a protocol that has finished.
- (void)stopLoading {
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
        self.pendingHeaders = [(NSHTTPURLResponse *)response allHeaderFields];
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

    NSHTTPURLResponse *clean =
        [[NSHTTPURLResponse alloc] initWithURL:[[self request] URL]
                                    statusCode:status
                                   HTTPVersion:@"HTTP/1.1"
                                  headerFields:(self.pendingHeaders ? self.pendingHeaders
                                                                     : [NSDictionary dictionary])];
    [self.client URLProtocol:self didReceiveResponse:clean
          cacheStoragePolicy:NSURLCacheStorageAllowed];
    if ([self.body length]) [self.client URLProtocol:self didLoadData:self.body];
    [self.client URLProtocolDidFinishLoading:self];

    NSString *asked = [[[self request] URL] absoluteString];
    PadLog([[self request] HTTPMethod], asked, ([self.dialTarget absoluteString] ?: nil),
           status, (long long)[self.body length],
           ([NSDate timeIntervalSinceReferenceDate] - self.startedAt) * 1000.0);
    self.connection = nil;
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

%ctor {
    @autoreleasepool {
        [NSURLProtocol registerClass:[RESPNPadProtocol class]];
    }
    // The app asks for nothing at all when it opens on its myESPN panel, so the
    // pick cannot hang off a request: it runs on a timer after launch instead.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ESPNAutoPickPadSport();
    });
    // The first line of the run: it says whether this dylib is loaded at all.
    PadLog(@"loaded", @"RE-SPNPad", nil, 0, 0, 0);
}
