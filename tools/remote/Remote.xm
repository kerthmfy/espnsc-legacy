// ESPNRemote -- drive ScoreCenter from the shell, from inside the app.
//
// The device's HID touch injector cannot work here: /usr/bin/stouch is a 2018
// build that needs IOHIDEventSystemClientCreateWithType (iOS 9+), and hand-made
// IOHID digitizer events dispatched from a root CLI are ignored on this 6.1.3
// stack. So this does not synthesize touches at all -- it runs inside the app,
// where the objects are reachable, and calls them.
//
// Protocol: commands, one per line, in the app's own Documents folder
//
//   /var/mobile/Applications/<UUID>/Documents/espn-cmd.txt
//
// (the app is sandboxed and cannot read /var/mobile/Library). The file is
// consumed and answered in Documents/espn-cmd.out. Everything runs on the main
// queue every 0.5 s, so the app stays in charge of its own state.
//
//   dump                 view tree: class, frame, label text, table section count
//   vc                   view controllers, including drawer-container ivars
//   tabs                 tab bar buttons and which one is selected
//   tab N                select tab bar button N
//   text NEEDLE          views whose text contains NEEDLE, with tap points
//   press NEEDLE         activate the control/cell around the first text match
//   tables               visible UITableViews: index, sections, rows per section
//   row T S R            select row R of section S in table T
//   tap X Y              hit-test the window at a point (points, not pixels)
//   back                 pop the top navigation controller
//   shot                 render the window to Documents/espn-shot.png
//
// The window is 320x480 points on a 4S, i.e. half the screenshot's pixels.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static NSString *DocsPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
}
static NSString *CmdPath(void)  { return [DocsPath() stringByAppendingPathComponent:@"espn-cmd.txt"]; }
static NSString *OutPath(void)  { return [DocsPath() stringByAppendingPathComponent:@"espn-cmd.out"]; }
static NSString *ShotPath(void) { return [DocsPath() stringByAppendingPathComponent:@"espn-shot.png"]; }

// ScoreCenter shows the macro (game detail) in its own window, so the *key*
// window is the only reliable answer to "what is on screen" -- picking the
// first normal-level window reports the scoreboard while the detail is visible.
static UIWindow *KeyWindow(void) {
    UIApplication *app = [UIApplication sharedApplication];
    UIWindow *key = [app keyWindow];
    if (key) return key;
    for (UIWindow *w in [app windows]) {
        if (w.windowLevel == UIWindowLevelNormal) return w;
    }
    return nil;
}

static void Append(NSMutableString *out, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    [out appendString:s];
    [out appendString:@"\n"];
}

// The text a view is showing, whether it is a label, a button or a text field.
static NSString *ViewText(UIView *v) {
    if ([v isKindOfClass:[UILabel class]]) return [(UILabel *)v text];
    if ([v isKindOfClass:[UIButton class]]) {
        NSString *t = [[(UIButton *)v titleLabel] text];
        if ([t length]) return t;
        return [[(UIButton *)v currentTitle] length] ? [(UIButton *)v currentTitle] : nil;
    }
    if ([v isKindOfClass:[UITextField class]]) return [(UITextField *)v text];
    if ([v isKindOfClass:[UINavigationBar class]]) return [(UINavigationBar *)v topItem].title;
    return nil;
}

// Path from a window down to the point, so a view's location on screen is the
// sum of the frames of its ancestors.
static CGPoint ScreenOrigin(UIView *v) {
    CGPoint p = CGPointZero;
    UIView *cur = v;
    while (cur) {
        p.x += [cur frame].origin.x;
        p.y += [cur frame].origin.y;
        cur = [cur superview];
    }
    return p;
}

static void DumpView(UIView *v, int depth, NSMutableString *out) {
    NSMutableString *pad = [NSMutableString string];
    for (int i = 0; i < depth; i++) [pad appendString:@"  "];
    CGRect f = [v frame];
    NSString *text = ViewText(v);
    NSString *extra = @"";
    if ([text length]) extra = [NSString stringWithFormat:@" text=\"%@\"", text];
    if ([v isKindOfClass:[UITableView class]])
        extra = [extra stringByAppendingFormat:@" sections=%d", (int)[(UITableView *)v numberOfSections]];
    Append(out, @"%@%@ (%.0f,%.0f %.0fx%.0f)%@", pad, NSStringFromClass([v class]),
           f.origin.x, f.origin.y, f.size.width, f.size.height, extra);
    for (UIView *sub in [v subviews]) DumpView(sub, depth + 1, out);
}

static void CollectTables(UIView *v, NSMutableArray *into) {
    if ([v isKindOfClass:[UITableView class]] && ![v isHidden] && [v alpha] > 0.01)
        [into addObject:v];
    for (UIView *sub in [v subviews]) CollectTables(sub, into);
}

static UIView *FindByText(UIView *root, NSString *needle) {
    NSString *text = ViewText(root);
    if ([text length] && [text rangeOfString:needle
                                     options:NSCaseInsensitiveSearch].location != NSNotFound)
        return root;
    for (UIView *sub in [root subviews]) {
        UIView *hit = FindByText(sub, needle);
        if (hit) return hit;
    }
    return nil;
}

static void ListByText(UIView *root, NSString *needle, NSMutableString *out) {
    NSString *text = ViewText(root);
    if ([text length] && [text rangeOfString:needle
                                     options:NSCaseInsensitiveSearch].location != NSNotFound) {
        CGPoint o = ScreenOrigin(root);
        CGRect f = [root frame];
        Append(out, @"  %@ \"%@\" at (%.0f,%.0f) %.0fx%.0f", NSStringFromClass([root class]),
               text, o.x, o.y, f.size.width, f.size.height);
    }
    for (UIView *sub in [root subviews]) ListByText(sub, needle, out);
}

// Activate whatever the view is: a control, a cell, or a tab button.
static BOOL ActivateView(UIView *v, NSMutableString *out) {
    UIView *cur = v;
    while (cur) {
        if ([cur isKindOfClass:[UITableViewCell class]]) {
            UIView *p = [cur superview];
            while (p && ![p isKindOfClass:[UITableView class]]) p = [p superview];
            if (p) {
                UITableView *table = (UITableView *)p;
                NSIndexPath *ip = [table indexPathForCell:(UITableViewCell *)cur];
                Append(out, @"select cell %@ (%d,%d)", ip, (int)[ip section], (int)[ip row]);
                id<UITableViewDelegate> d = [table delegate];
                if ([d respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
                    [d tableView:table didSelectRowAtIndexPath:ip];
                [table deselectRowAtIndexPath:ip animated:YES];
                return YES;
            }
        }
        if ([cur isKindOfClass:[UIControl class]]) {
            Append(out, @"press %@", NSStringFromClass([cur class]));
            [(UIControl *)cur sendActionsForControlEvents:UIControlEventTouchUpInside];
            return YES;
        }
        cur = [cur superview];
    }
    return NO;
}

// ScoreCenter's game cards are not controls: they take taps through a
// UITapGestureRecognizer on an ancestor view, so a hit test that only looks for
// UIControl/UITableViewCell does nothing there. Fire the recognizer's own
// target/action pairs instead of inventing a touch.
static id IvarValue(id obj, const char *name) {
    Ivar iv = class_getInstanceVariable([obj class], name);
    if (!iv) return nil;
    @try { return object_getIvar(obj, iv); } @catch (NSException *e) { return nil; }
}

static SEL IvarSelector(id obj, const char *name) {
    Ivar iv = class_getInstanceVariable([obj class], name);
    if (!iv) return NULL;
    void *addr = (__bridge void *)obj;
    SEL sel = NULL;
    memcpy(&sel, (char *)addr + ivar_getOffset(iv), sizeof(SEL));
    return sel;
}

static BOOL FireTapGesture(UIView *v, NSMutableString *out) {
    UIView *cur = v;
    while (cur) {
        for (UIGestureRecognizer *g in [cur gestureRecognizers]) {
            if (![g isKindOfClass:[UITapGestureRecognizer class]]) continue;
            if ([g state] != UIGestureRecognizerStatePossible) continue;
            NSArray *targets = nil;
            @try { targets = IvarValue(g, "_targets"); } @catch (NSException *e) { targets = nil; }
            for (id t in targets) {
                id target = IvarValue(t, "_target");
                SEL action = IvarSelector(t, "_action");
                if (!target || !action) continue;
                if (![target respondsToSelector:action]) continue;
                Append(out, @"firing %@ on %@ (gesture on %@)", NSStringFromSelector(action),
                       NSStringFromClass([target class]), NSStringFromClass([cur class]));
                typedef void (*ActionFn)(id, SEL, id);
                ((ActionFn)[target methodForSelector:action])(target, action, g);
                return YES;
            }
        }
        cur = [cur superview];
    }
    return NO;
}

// A drawer container keeps its children in ivars, not in childViewControllers.
static void DumpChildVCs(UIViewController *vc, int depth, NSMutableString *out) {
    NSMutableString *pad = [NSMutableString string];
    for (int i = 0; i < depth; i++) [pad appendString:@"  "];
    Append(out, @"%@%@", pad, NSStringFromClass([vc class]));
    for (UIViewController *child in [vc childViewControllers]) DumpChildVCs(child, depth + 1, out);
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UIViewController *top = [(UINavigationController *)vc topViewController];
        Append(out, @"%@  top: %@", pad, NSStringFromClass([top class]));
        DumpChildVCs(top, depth + 1, out);
    }
    if ([vc presentedViewController]) DumpChildVCs([vc presentedViewController], depth + 1, out);

    Class klass = [vc class];
    while (klass && klass != [NSObject class]) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(klass, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *enc = ivar_getTypeEncoding(ivars[i]);
            if (!enc || enc[0] != '@') continue;
            id value = nil;
            @try { value = object_getIvar(vc, ivars[i]); } @catch (NSException *e) { continue; }
            if ([value isKindOfClass:[UIViewController class]])
                Append(out, @"%@  ivar %s = %@", pad, ivar_getName(ivars[i]),
                       NSStringFromClass([value class]));
            else if ([value isKindOfClass:[NSArray class]])
                Append(out, @"%@  ivar %s = NSArray(%lu)", pad, ivar_getName(ivars[i]),
                       (unsigned long)[value count]);
        }
        if (ivars) free(ivars);
        klass = class_getSuperclass(klass);
    }
}

static UITabBar *FindTabBarView(UIView *v) {
    if ([v isKindOfClass:[UITabBar class]] && ![v isHidden]) return (UITabBar *)v;
    for (UIView *sub in [v subviews]) {
        UITabBar *hit = FindTabBarView(sub);
        if (hit) return hit;
    }
    return nil;
}

// The card grid is the table whose delegate is the scoreboard panel, not the
// drawer menu's table (which is the other visible one).
static UITableView *FindCardTable(UIView *root, NSMutableString *out) {
    NSMutableArray *tables = [NSMutableArray array];
    CollectTables(root, tables);
    UITableView *fallback = nil;
    for (UITableView *t in tables) {
        NSString *d = NSStringFromClass([[t delegate] class]);
        if ([d rangeOfString:@"Panel" options:NSCaseInsensitiveSearch].location != NSNotFound)
            return t;
        BOOL isMenu = ([d rangeOfString:@"Menu" options:NSCaseInsensitiveSearch].location != NSNotFound);
        if (!fallback && !isMenu) fallback = t;
    }
    if (out) Append(out, @"(no Panel delegate; using %@)",
                    fallback ? NSStringFromClass([[fallback delegate] class]) : @"nothing");
    return fallback;
}

// A game card is an ESPNSCMicroView inside an ESPNSCEventsCell. The real touch
// path is: cell touchesEnded: -> cell.delegate (ESPNSCEventsViewController)
// -> eventsCell:didSelectEvent:. Neither a UITableView row selection nor a
// control press reaches it, so the card's own event object is handed over.
static void CollectMicroViews(UIView *v, NSMutableArray *into) {
    Class micro = NSClassFromString(@"ESPNSCMicroView");
    if (micro && [v isKindOfClass:micro] && ![v isHidden]) [into addObject:v];
    for (UIView *sub in [v subviews]) CollectMicroViews(sub, into);
}

static NSString *EventLabel(id event) {
    if (!event) return @"nil";
    for (NSString *key in [NSArray arrayWithObjects:@"eventUid", @"uid", @"eventId", nil]) {
        @try {
            id value = [event valueForKey:key];
            if (value) return [NSString stringWithFormat:@"%@=%@", key, value];
        } @catch (NSException *e) { }
    }
    return [event description];
}

static NSArray *TabButtons(UITabBar *bar) {
    NSMutableArray *buttons = [NSMutableArray array];
    for (UIView *v in [bar subviews]) {
        if ([v isKindOfClass:NSClassFromString(@"UITabBarButton")]) [buttons addObject:v];
    }
    return buttons;
}

static void RenderShot(NSMutableString *out) {
    UIWindow *w = KeyWindow();
    if (!w) { Append(out, @"no window"); return; }
    UIGraphicsBeginImageContextWithOptions([w bounds].size, YES, 2.0);
    [[w layer] renderInContext:UIGraphicsGetCurrentContext()];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    BOOL ok = [UIImagePNGRepresentation(img) writeToFile:ShotPath() atomically:YES];
    Append(out, @"shot %@ -> %@", ok ? @"ok" : @"failed", ShotPath());
}

static void RunCommand(NSString *line, NSMutableString *out) {
    NSArray *parts = [line componentsSeparatedByString:@" "];
    if ([parts count] == 0) return;
    NSString *cmd = [parts objectAtIndex:0];
    UIWindow *w = KeyWindow();

    if ([cmd isEqualToString:@"dump"]) {
        if (!w) { Append(out, @"no window"); return; }
        DumpView(w, 0, out);
        return;
    }
    if ([cmd isEqualToString:@"vc"]) {
        UIViewController *root = [w rootViewController];
        if (!root) { Append(out, @"no root view controller"); return; }
        DumpChildVCs(root, 0, out);
        return;
    }
    if ([cmd isEqualToString:@"tabs"]) {
        UITabBar *bar = w ? FindTabBarView(w) : nil;
        if (!bar) { Append(out, @"no tab bar"); return; }
        id delegate = [bar delegate];
        Append(out, @"bar delegate=%@", delegate ? NSStringFromClass([delegate class]) : @"nil");
        NSArray *buttons = TabButtons(bar);
        for (NSUInteger i = 0; i < [buttons count]; i++) {
            UIView *b = [buttons objectAtIndex:i];
            NSString *title = nil;
            for (UIView *sub in [b subviews]) {
                NSString *t = ViewText(sub);
                if ([t length]) { title = t; break; }
            }
            Append(out, @"  [%lu] %@ selected=%d", (unsigned long)i, title ?: @"?",
                   (int)[(UIControl *)b isSelected]);
        }
        return;
    }
    if ([cmd isEqualToString:@"tab"] && [parts count] >= 2) {
        UITabBar *bar = w ? FindTabBarView(w) : nil;
        if (!bar) { Append(out, @"no tab bar"); return; }
        NSArray *buttons = TabButtons(bar);
        NSInteger n = [[parts objectAtIndex:1] integerValue];
        if (n < 0 || n >= (NSInteger)[buttons count]) { Append(out, @"tab out of range"); return; }
        NSArray *items = [bar items];
        id delegate = [bar delegate];
        Append(out, @"tab %d: bar=%@ items=%lu delegate=%@", (int)n,
               NSStringFromClass([bar class]), (unsigned long)[items count],
               delegate ? NSStringFromClass([delegate class]) : @"nil");
        if (n < (NSInteger)[items count]) {
            UITabBarItem *item = [items objectAtIndex:n];
            // ScoreCenter's own controller is the bar delegate; tapping a tab
            // button ends up in exactly this callback, so call it directly.
            if ([delegate respondsToSelector:@selector(tabBar:didSelectItem:)]) {
                [delegate tabBar:bar didSelectItem:item];
                Append(out, @"called tabBar:didSelectItem:");
            } else {
                Append(out, @"delegate does not implement tabBar:didSelectItem:");
            }
        }
        UIControl *b = [buttons objectAtIndex:n];
        [bar setSelectedItem:[items objectAtIndex:n]];
        [b sendActionsForControlEvents:UIControlEventTouchUpInside];
        return;
    }
    if ([cmd isEqualToString:@"text"] && [parts count] >= 2) {
        if (!w) { Append(out, @"no window"); return; }
        NSString *needle = [line substringFromIndex:[@"text " length]];
        Append(out, @"matching \"%@\":", needle);
        ListByText(w, needle, out);
        return;
    }
    if ([cmd isEqualToString:@"press"] && [parts count] >= 2) {
        if (!w) { Append(out, @"no window"); return; }
        NSString *needle = [line substringFromIndex:[@"press " length]];
        UIView *hit = FindByText(w, needle);
        if (!hit) { Append(out, @"nothing showing \"%@\"", needle); return; }
        Append(out, @"found %@ \"%@\"", NSStringFromClass([hit class]), ViewText(hit));
        if (!ActivateView(hit, out) && !FireTapGesture(hit, out))
            Append(out, @"nothing activatable around it");
        return;
    }
    if ([cmd isEqualToString:@"tables"]) {
        NSMutableArray *tables = [NSMutableArray array];
        if (w) CollectTables(w, tables);
        Append(out, @"%lu tables", (unsigned long)[tables count]);
        for (NSUInteger i = 0; i < [tables count]; i++) {
            UITableView *t = [tables objectAtIndex:i];
            NSMutableString *shape = [NSMutableString string];
            for (NSInteger s = 0; s < (NSInteger)[t numberOfSections]; s++)
                [shape appendFormat:@"%d ", (int)[t numberOfRowsInSection:s]];
            Append(out, @"  [%lu] %@ sections=%d rows=%@ delegate=%@", (unsigned long)i,
                   NSStringFromClass([t class]), (int)[t numberOfSections], shape,
                   NSStringFromClass([[t delegate] class]));
        }
        return;
    }
    // A game card is a row in the scoreboard panel's table; selecting it is what
    // the app itself does, and it pushes ESPNSCMacroViewController.
    if ([cmd isEqualToString:@"games"]) {
        if (!w) { Append(out, @"no window"); return; }
        UITableView *t = FindCardTable(w, out);
        if (!t) { Append(out, @"no card table"); return; }
        Append(out, @"cards: %@ sections=%d rows=%d delegate=%@",
               NSStringFromClass([t class]), (int)[t numberOfSections],
               (int)[t numberOfRowsInSection:0], NSStringFromClass([[t delegate] class]));
        for (NSInteger r = 0; r < (NSInteger)[t numberOfRowsInSection:0]; r++) {
            UITableViewCell *cell = [t cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:0]];
            Append(out, @"  row %d: %@", (int)r, cell ? NSStringFromClass([cell class]) : @"(not loaded)");
        }
        return;
    }
    if ([cmd isEqualToString:@"cards"]) {
        if (!w) { Append(out, @"no window"); return; }
        NSMutableArray *micros = [NSMutableArray array];
        CollectMicroViews(w, micros);
        Append(out, @"%lu cards on screen", (unsigned long)[micros count]);
        for (NSUInteger i = 0; i < [micros count]; i++) {
            UIView *m = [micros objectAtIndex:i];
            id event = nil;
            @try { event = [m valueForKey:@"event"]; } @catch (NSException *e) { }
            CGPoint o = ScreenOrigin(m);
            Append(out, @"  card %lu at (%.0f,%.0f) %.0fx%.0f event=%@", (unsigned long)i,
                   o.x, o.y, [m frame].size.width, [m frame].size.height, EventLabel(event));
        }
        return;
    }
    if ([cmd isEqualToString:@"card"] && [parts count] >= 2) {
        if (!w) { Append(out, @"no window"); return; }
        NSMutableArray *micros = [NSMutableArray array];
        CollectMicroViews(w, micros);
        NSInteger n = [[parts objectAtIndex:1] integerValue];
        if (n < 0 || n >= (NSInteger)[micros count]) {
            Append(out, @"card %d out of range (0..%d)", (int)n, (int)[micros count] - 1);
            return;
        }
        UIView *micro = [micros objectAtIndex:n];
        id event = nil;
        @try { event = [micro valueForKey:@"event"]; } @catch (NSException *e) { }
        UIView *cellView = [micro superview];
        while (cellView && ![cellView isKindOfClass:[UITableViewCell class]])
            cellView = [cellView superview];
        if (!cellView) { Append(out, @"card has no cell ancestor"); return; }
        id delegate = nil;
        @try { delegate = [cellView valueForKey:@"delegate"]; } @catch (NSException *e) { }
        if (!delegate) { Append(out, @"cell has no delegate"); return; }
        Append(out, @"opening card %d (%@) via %@", (int)n, EventLabel(event),
               NSStringFromClass([delegate class]));
        SEL open = NSSelectorFromString(@"eventsCell:didSelectEvent:");
        if ([delegate respondsToSelector:open]) {
            typedef void (*OpenFn)(id, SEL, id, id);
            ((OpenFn)[delegate methodForSelector:open])(delegate, open, cellView, event);
            Append(out, @"called eventsCell:didSelectEvent:");
        } else {
            Append(out, @"delegate does not implement eventsCell:didSelectEvent:");
        }
        return;
    }
    if ([cmd isEqualToString:@"game"] && [parts count] >= 2) {
        if (!w) { Append(out, @"no window"); return; }
        UITableView *t = FindCardTable(w, out);
        if (!t) { Append(out, @"no card table"); return; }
        NSInteger r = [[parts objectAtIndex:1] integerValue];
        if (r < 0 || r >= (NSInteger)[t numberOfRowsInSection:0]) {
            Append(out, @"row %d out of range (0..%d)", (int)r,
                   (int)[t numberOfRowsInSection:0] - 1);
            return;
        }
        NSIndexPath *ip = [NSIndexPath indexPathForRow:r inSection:0];
        Append(out, @"opening card row %d via %@", (int)r,
               NSStringFromClass([[t delegate] class]));
        id<UITableViewDelegate> d = [t delegate];
        if ([d respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
            [d tableView:t didSelectRowAtIndexPath:ip];
        else
            Append(out, @"delegate has no didSelectRow");
        return;
    }
    if ([cmd isEqualToString:@"row"] && [parts count] >= 4) {
        NSMutableArray *tables = [NSMutableArray array];
        if (w) CollectTables(w, tables);
        NSInteger ti = [[parts objectAtIndex:1] integerValue];
        NSInteger s  = [[parts objectAtIndex:2] integerValue];
        NSInteger r  = [[parts objectAtIndex:3] integerValue];
        if (ti < 0 || ti >= (NSInteger)[tables count]) { Append(out, @"no such table"); return; }
        UITableView *t = [tables objectAtIndex:ti];
        if (r < 0 || r >= (NSInteger)[t numberOfRowsInSection:s]) { Append(out, @"row out of range"); return; }
        NSIndexPath *ip = [NSIndexPath indexPathForRow:r inSection:s];
        Append(out, @"selecting %@ in %@", ip, NSStringFromClass([t class]));
        id<UITableViewDelegate> d = [t delegate];
        if ([d respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
            [d tableView:t didSelectRowAtIndexPath:ip];
        return;
    }
    if ([cmd isEqualToString:@"tap"] && [parts count] >= 3) {
        if (!w) { Append(out, @"no window"); return; }
        CGPoint p = CGPointMake([[parts objectAtIndex:1] floatValue],
                                [[parts objectAtIndex:2] floatValue]);
        UIView *hit = [w hitTest:p withEvent:nil];
        Append(out, @"hit %@ at %.0f,%.0f", hit ? NSStringFromClass([hit class]) : @"nil", p.x, p.y);
        if (hit && !ActivateView(hit, out) && !FireTapGesture(hit, out))
            Append(out, @"nothing activatable there");
        return;
    }
    if ([cmd isEqualToString:@"back"]) {
        UIViewController *root = [w rootViewController];
        UINavigationController *nav = nil;
        for (UIViewController *vc = [root presentedViewController]; vc && !nav;
             vc = [vc presentedViewController]) {
            if ([vc isKindOfClass:[UINavigationController class]]) nav = (UINavigationController *)vc;
        }
        if (!nav && [root isKindOfClass:[UINavigationController class]])
            nav = (UINavigationController *)root;
        if (!nav) {
            // Drawer container: the visible navigation controller sits on screen.
            UIView *found = nil;
            NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
            while ([stack count] && !found) {
                UIView *v = [stack lastObject];
                [stack removeLastObject];
                if ([v isKindOfClass:[UINavigationBar class]]) { found = v; break; }
                [stack addObjectsFromArray:[v subviews]];
            }
            if (found) {
                UIResponder *r = [found nextResponder];
                while (r && ![r isKindOfClass:[UINavigationController class]]) r = [r nextResponder];
                UIViewController *vc = (UIViewController *)r;
                if ([vc isKindOfClass:[UINavigationController class]]) nav = (UINavigationController *)vc;
            }
        }
        if (!nav) { Append(out, @"no navigation controller"); return; }
        Append(out, @"popping %@", NSStringFromClass([[nav topViewController] class]));
        [nav popViewControllerAnimated:YES];
        return;
    }
    if ([cmd isEqualToString:@"list"] && [parts count] >= 2) {
        Class cls = NSClassFromString([parts objectAtIndex:1]);
        if (!cls) { Append(out, @"no class %@", [parts objectAtIndex:1]); return; }
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        Append(out, @"%@: %u methods", NSStringFromClass(cls), count);
        for (unsigned int i = 0; i < count; i++)
            Append(out, @"  %s", sel_getName(method_getName(methods[i])));
        if (methods) free(methods);
        return;
    }
    if ([cmd isEqualToString:@"windows"]) {
        for (UIWindow *win in [[UIApplication sharedApplication] windows]) {
            Append(out, @"window %.0f key=%d hidden=%d root=%@", [win windowLevel],
                   (int)[win isKeyWindow], (int)[win isHidden],
                   NSStringFromClass([[[win rootViewController] class] class]));
        }
        return;
    }
    if ([cmd isEqualToString:@"shot"]) { RenderShot(out); return; }

    Append(out, @"unknown command: %@", line);
}

static void Tick(void) {
    @autoreleasepool {
        NSString *raw = [NSString stringWithContentsOfFile:CmdPath()
                                                  encoding:NSUTF8StringEncoding
                                                     error:NULL];
        if ([raw length] == 0) return;
        // Consume first: a crash mid-command must not re-run it forever.
        [[NSFileManager defaultManager] removeItemAtPath:CmdPath() error:NULL];

        NSMutableString *out = [NSMutableString string];
        for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
            NSString *trimmed = [line stringByTrimmingCharactersInSet:
                                 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([trimmed length] == 0 || [trimmed hasPrefix:@"#"]) continue;
            @try { RunCommand(trimmed, out); }
            @catch (NSException *e) { Append(out, @"exception: %@", e); }
        }
        [out writeToFile:OutPath() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}

// The timer has to outlive the constructor: a local dispatch_source_t under ARC
// is released at the end of %ctor, which cancels it before it can ever fire.
static dispatch_source_t gTicker = NULL;

static void StartTicker(void) {
    if (gTicker) return;
    gTicker = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                     dispatch_get_main_queue());
    if (!gTicker) return;
    dispatch_source_set_timer(gTicker, dispatch_time(DISPATCH_TIME_NOW, 0),
                              500 * NSEC_PER_MSEC, 100 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(gTicker, ^{ Tick(); });
    dispatch_resume(gTicker);
}

%ctor {
    @autoreleasepool {
        StartTicker();
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) { StartTicker(); }];
    }
}
