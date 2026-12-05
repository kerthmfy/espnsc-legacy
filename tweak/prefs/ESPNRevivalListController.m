// Settings > ESPN Revival. There is nothing to configure: the page thanks the
// user, shows the mark, and says what this tweak is and is not.

#import <UIKit/UIKit.h>

// The private Preferences.framework, declared by hand: the vendored headers use
// syntax this SDK's compiler setup rejects. Only what this page uses.
@interface PSSpecifier : NSObject
+ (id)emptyGroupSpecifier;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

@interface PSListController : UIViewController <UITableViewDelegate, UITableViewDataSource> {
    NSMutableArray *_specifiers;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section;
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section;
@end

@interface ESPNRevivalListController : PSListController
@end

@implementation ESPNRevivalListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        PSSpecifier *group = [PSSpecifier emptyGroupSpecifier];
        [group setProperty:@"Thank you for using ESPN Revival. It is not configurable: every route it "
                            "answers is drawn from ESPN's own JSON, so there is nothing to set.\n\n"
                            "The ESPN ScoreCenter app and its data belong to ESPN. This tweak is not "
                            "affiliated with ESPN, and no app binaries are included."
                     forKey:@"footerText"];
        [group setProperty:@1 forKey:@"footerAlignment"];   // centred
        _specifiers = [@[ group ] mutableCopy];
    }
    return _specifiers;
}

// The mark and the thank-you note sit in the first section's header.
- (UIView *)headerView {
    CGFloat width = self.view.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 240)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    header.backgroundColor = [UIColor clearColor];

    NSString *path = [[NSBundle bundleForClass:[self class]] pathForResource:@"logo" ofType:@"png"];
    UIImageView *logo = [[UIImageView alloc] initWithImage:[UIImage imageWithContentsOfFile:path]];
    logo.frame = CGRectMake(floor((width - 120) / 2), 18, 120, 120);
    logo.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [header addSubview:logo];

    UILabel *title = [self labelWithFrame:CGRectMake(0, 146, width, 30)
                                    font:[UIFont boldSystemFontOfSize:24]];
    title.text = @"ESPN Revival";
    [header addSubview:title];

    UILabel *version = [self labelWithFrame:CGRectMake(0, 176, width, 18)
                                      font:[UIFont systemFontOfSize:13]];
    version.text = @"Version " ESPN_VERSION;
    [header addSubview:version];

    UILabel *credits = [self labelWithFrame:CGRectMake(20, 202, width - 40, 22)
                                      font:[UIFont systemFontOfSize:15]];
    credits.text = @"made with ♥ by kerthmfy";
    [header addSubview:credits];
    return header;
}

- (UILabel *)labelWithFrame:(CGRect)frame font:(UIFont *)font {
    UILabel *label = [[UILabel alloc] initWithFrame:frame];
    label.font = font;
    label.textAlignment = NSTextAlignmentCenter;
    label.backgroundColor = [UIColor clearColor];
    label.textColor = [UIColor colorWithRed:0.30 green:0.34 blue:0.42 alpha:1];   // group label color
    label.shadowColor = [UIColor whiteColor];
    label.shadowOffset = CGSizeMake(0, 1);
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    return label;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    if (section == 0) return [self headerView];
    return [super tableView:tableView viewForHeaderInSection:section];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return (section == 0) ? 240 : [super tableView:tableView heightForHeaderInSection:section];
}

@end
