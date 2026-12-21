#import "BLDState.h"
#import "BLDLibrary.h"
#import "BLDReplay.h"
#import "BLDOnboarding.h"
#import "BLDRoute.h"
#import <Security/Security.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <UIKit/UIKit.h>
#include <math.h>

static CGRect BLDLastKeyboardFrame;
static BOOL BLDKeyboardVisible;
static BOOL BLDOverlayPolling;
static NSString *BLDPrePanelDiagnostics;
static void BLDAppendNativeControls(UIView *view, UIWindow *window, NSMutableArray<NSString *> *lines, NSUInteger *visited, NSUInteger *recorded) {
    if (!view || *visited >= 150 || *recorded >= 24) return;
    (*visited)++;
    BOOL own = [view.accessibilityIdentifier hasPrefix:@"bld."];
    if (own) return;
    if (!own && ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UITextView.class])) {
        (*recorded)++;
        CGRect frame=[view convertRect:view.bounds toView:window];
        NSString *entry=[NSString stringWithFormat:@"control=%@ frame=%@ hidden=%d alpha=%.2f",NSStringFromClass(view.class),NSStringFromCGRect(frame),view.hidden,(double)view.alpha];
        if ([view isKindOfClass:UIControl.class]) entry=[entry stringByAppendingFormat:@" enabled=%d",((UIControl *)view).enabled];
        if ([view isKindOfClass:UITextField.class]) {
            UITextField *field=(UITextField *)view;
            entry=[entry stringByAppendingFormat:@" keyboard=%ld return=%ld editing=%d length=%@ accessory=%@",(long)field.keyboardType,(long)field.returnKeyType,field.isFirstResponder,field.secureTextEntry ? @"redacted" : [NSString stringWithFormat:@"%lu",(unsigned long)field.text.length],field.inputAccessoryView ? NSStringFromClass(field.inputAccessoryView.class) : @"none"];
        }
        [lines addObject:entry];
    }
    for (UIView *child in view.subviews) BLDAppendNativeControls(child,window,lines,visited,recorded);
}
static BOOL BLDHasOnboardingView(UIView *view,UIWindow *window,NSUInteger *budget) {
    if(!view || !*budget || view.hidden || view.alpha<=0.01 || view.window!=window)return NO;
    (*budget)--;
    if(CGRectIsEmpty(CGRectIntersection([view convertRect:view.bounds toView:window],window.bounds)))return NO;
    if([NSStringFromClass(view.class) containsString:@"Onboarding"])return YES;
    for(UIView *child in view.subviews)if(BLDHasOnboardingView(child,window,budget))return YES;
    return NO;
}
static BOOL BLDHasOnboardingController(UIViewController *controller, UIWindow *window, NSUInteger *budget) {
    if (!controller || !*budget) return NO;
    (*budget)--;
    UIView *view = controller.viewIfLoaded;
    if (view.window != window || view.hidden || view.alpha <= 0.01) return NO;
    NSString *name = NSStringFromClass(controller.class);
    if ([name hasPrefix:@"OnboardingLib."] || [name hasPrefix:@"_TtC13OnboardingLib"]) return YES;
    if (BLDHasOnboardingController(controller.presentedViewController, window, budget)) return YES;
    if ([controller isKindOfClass:UINavigationController.class]) {
        return BLDHasOnboardingController(((UINavigationController *)controller).topViewController, window, budget);
    }
    for (UIViewController *child in controller.childViewControllers) {
        if (BLDHasOnboardingController(child, window, budget)) return YES;
    }
    return NO;
}
static BOOL BLDOwnController(UIViewController *controller){
    NSArray *owned=@[@"BLDFormController",@"BLDLibraryController",@"BLDStopsController"];
    if([owned containsObject:NSStringFromClass(controller.class)])return YES;
    if([controller isKindOfClass:UINavigationController.class]){
        for(UIViewController *child in ((UINavigationController *)controller).viewControllers)
            if([owned containsObject:NSStringFromClass(child.class)])return YES;
    }
    return NO;
}
static void BLDAppendControllers(UIViewController *controller,UIWindow *window,NSMutableArray *lines,NSMutableSet *seen,NSUInteger depth){
    if(!controller || depth>12 || seen.count>=64)return;
    NSValue *key=[NSValue valueWithNonretainedObject:controller];if([seen containsObject:key])return;[seen addObject:key];
    UIView *view=controller.viewIfLoaded;BOOL own=BLDOwnController(controller);
    if ([controller isKindOfClass:UINavigationController.class]) {
        [lines addObject:[NSString stringWithFormat:@"%@NavStack=%lu", own ? @"debug" : @"native",
            (unsigned long)((UINavigationController *)controller).viewControllers.count]];
    }
    [lines addObject:[NSString stringWithFormat:@"vc[%lu] owner=%@ class=%@ loaded=%d attached=%d view=%@ hidden=%d alpha=%.2f frame=%@ children=%lu",(unsigned long)depth,own?@"debug":@"native",NSStringFromClass(controller.class),controller.isViewLoaded,view.window==window,view?NSStringFromClass(view.class):@"none",view.hidden,(double)view.alpha,NSStringFromCGRect(view?view.frame:CGRectZero),(unsigned long)controller.childViewControllers.count]];
    if(!own && view){NSUInteger visited=0,recorded=0;BLDAppendNativeControls(view,window,lines,&visited,&recorded);}
    if(!own)for(UIViewController *child in controller.childViewControllers)BLDAppendControllers(child,window,lines,seen,depth+1);
    if(controller.presentedViewController)BLDAppendControllers(controller.presentedViewController,window,lines,seen,depth+1);
}
static NSString *BLDRawScreenDiagnostics(void) {
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:@"UI: existing-app-window/v13-onboarding"];
    [lines addObjectsFromArray:BLDOnboardingDiagnostics()];
    [lines addObject:[NSString stringWithFormat:@"画面監視タイマー稼働数：%d", BLDOverlayPolling]];
    [lines addObject:BLDGroupResolutionStatus()];
    NSDictionary *hostInfo=NSBundle.mainBundle.infoDictionary;
    [lines addObject:[NSString stringWithFormat:@"hostBundle=%@ supportedHost=%d",hostInfo[@"CFBundleIdentifier"] ?: @"none",BLDIsSupportedBundleInfo(hostInfo)]];
    [lines addObject:[NSString stringWithFormat:@"feedEnabled=%d uiReady=%d installedHooks=%lu autoResume=%d",BLDIsEnabled(),BLDNativeUIReady(),(unsigned long)BLDInstalledHookCount(),BLDResumeEnabled()]];
    [lines addObject:[NSString stringWithFormat:@"appState=%ld keyboardVisible=%d lastKeyboard=%@", (long)UIApplication.sharedApplication.applicationState, BLDKeyboardVisible, NSStringFromCGRect(BLDLastKeyboardFrame)]];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        [lines addObject:[NSString stringWithFormat:@"sceneState=%ld windows=%lu", (long)scene.activationState, (unsigned long)ws.windows.count]];
        for (UIWindow *window in ws.windows) {
            UIViewController *root = window.rootViewController;
            UIView *view = root.viewIfLoaded;
            [lines addObject:[NSString stringWithFormat:@"%@ key=%d hidden=%d level=%.0f root=%@ loaded=%d attached=%d children=%lu presented=%@",
                NSStringFromClass(window.class), window.isKeyWindow, window.hidden, (double)window.windowLevel,
                root ? NSStringFromClass(root.class) : @"none", root.isViewLoaded, view.window == window,
                (unsigned long)root.childViewControllers.count,
                root.presentedViewController ? NSStringFromClass(root.presentedViewController.class) : @"none"]];
            if (window.windowLevel == UIWindowLevelNormal && view) {
                BLDAppendControllers(root,window,lines,[NSMutableSet set],0);
            }
        }
    }
    return [lines componentsJoinedByString:@"\n"];
}

static NSString *BLDScreenDiagnostics(void){
    NSString *current=BLDRawScreenDiagnostics();
    return BLDPrePanelDiagnostics?[NSString stringWithFormat:@"BEFORE POSITION PANEL\n%@\nCURRENT SCREEN\n%@",BLDPrePanelDiagnostics,current]:current;
}

static NSString *BLDConfiguredSideStoreKeychainGroup(void) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *identifier = info[@"CFBundleIdentifier"];
    NSString *prefix = @"co.amo.ios.location.";
    if (!BLDIsSupportedBundleInfo(info) || ![identifier hasPrefix:prefix]) return nil;
    NSString *team = [identifier substringFromIndex:prefix.length];
    NSString *group = [team stringByAppendingString:@".co.amo.shared-group"];
    return [group isEqual:info[@"KEYCHAIN_SHARED_GROUP"]] ? group : nil;
}

static NSString *BLDProbeKeychain(NSString *group) {
    // An uncreated service checks lookup status without returning item data or
    // touching real accounts. Keep both queries tied to the current app.
    NSString *service = [@"BumpLocationDebug.diagnostic." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSMutableDictionary *query = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    } mutableCopy];
    OSStatus appStatus = SecItemCopyMatching((__bridge CFDictionaryRef)query, NULL);
    query[(__bridge id)kSecAttrAccessGroup] = group;
    OSStatus groupStatus = SecItemCopyMatching((__bridge CFDictionaryRef)query, NULL);
    return [NSString stringWithFormat:@"keychainProbe default=%d configuredGroup=%d", (int)appStatus, (int)groupStatus];
}

@interface BLDStopsController : UITableViewController
@property(nonatomic,strong) NSArray *stops;
@property(nonatomic,copy) NSString *sourceStart;
@end
@implementation BLDStopsController
- (void)viewDidLoad {[super viewDidLoad];self.title=@"GPXの滞在";UILabel *footer=[UILabel new];footer.numberOfLines=0;footer.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];footer.text=[NSString stringWithFormat:@"開始ボタンを押した時点が0秒です。\n元GPXの開始時刻：%@\n説明文の予定ではなく、経路本体の時刻と同一点の連続から算出します。",self.sourceStart?:@"なし"];footer.frame=CGRectMake(0,0,320,100);self.tableView.tableFooterView=footer;}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section{(void)tableView;(void)section;return (NSInteger)self.stops.count;}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:@"stay"];if(!cell)cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"stay"];
    NSDictionary *stay=self.stops[(NSUInteger)path.row];cell.textLabel.text=stay[@"name"];cell.textLabel.numberOfLines=2;cell.detailTextLabel.numberOfLines=2;
    double begin=[stay[@"start"] doubleValue],duration=[stay[@"duration"] doubleValue];cell.detailTextLabel.text=[NSString stringWithFormat:@"%@〜%@ / 滞在%@\nここまで%.3fkm",BLDFormatSeconds(begin),BLDFormatSeconds(begin+duration),BLDFormatSeconds(duration),[stay[@"distanceM"] doubleValue]/1000];return cell;
}
@end

@interface BLDLibraryController : UITableViewController
@property(nonatomic,strong) BLDLibrary *library;
@property(nonatomic,strong) UISegmentedControl *category;
@property(nonatomic,strong) NSArray<NSDictionary *> *items;
@property(nonatomic,copy) void (^choose)(NSDictionary *);
@end
@implementation BLDLibraryController
- (NSString *)collection { return @[@"routes",@"places",@"history"][(NSUInteger)self.category.selectedSegmentIndex]; }
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"保存と履歴";
    self.category=[[UISegmentedControl alloc] initWithItems:@[@"経路",@"地点",@"開始履歴"]];
    self.category.selectedSegmentIndex=0;self.category.accessibilityIdentifier=@"bld.library.category";
    [self.category addTarget:self action:@selector(reloadLibrary) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView=self.category;self.navigationItem.rightBarButtonItem=self.editButtonItem;
    self.tableView.accessibilityIdentifier=@"bld.library.table";[self reloadLibrary];
}
- (void)reloadLibrary {
    self.items=[self.library snapshot][[self collection]];[self.tableView reloadData];
    UILabel *empty=[[UILabel alloc] init];empty.numberOfLines=0;empty.textAlignment=NSTextAlignmentCenter;empty.textColor=UIColor.secondaryLabelColor;
    empty.text=self.library.loadError.localizedDescription?:@"まだ保存されていません。\n入力画面で保存、または開始すると履歴が残ります。";
    self.tableView.backgroundView=self.items.count?nil:empty;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { (void)tableView;(void)section;return (NSInteger)self.items.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:@"saved"];
    if(!cell)cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"saved"];
    NSDictionary *item=self.items[(NSUInteger)path.row];cell.textLabel.text=item[@"name"];
    NSDateFormatter *format=[NSDateFormatter new];format.dateStyle=NSDateFormatterShortStyle;format.timeStyle=NSDateFormatterShortStyle;
    NSUInteger count=[item[@"coordinates"] componentsSeparatedByString:@"\n"].count;
    cell.detailTextLabel.text=[NSString stringWithFormat:@"%@ · %lu地点 · %@m/s · 精度%@m",[format stringFromDate:[NSDate dateWithTimeIntervalSince1970:[item[@"createdAt"] doubleValue]]],(unsigned long)count,item[@"speed"],item[@"accuracy"]];
    if(item[@"timeline"])cell.detailTextLabel.text=[cell.detailTextLabel.text stringByAppendingString:@" · GPX時刻付き"];
    cell.detailTextLabel.numberOfLines=2;cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];if(self.choose)self.choose(self.items[(NSUInteger)path.row]);[self.navigationController popViewControllerAnimated:YES];
}
- (NSString *)tableView:(UITableView *)tableView titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath *)path { (void)tableView;(void)path;return @"削除"; }
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    (void)tableView;if(style!=UITableViewCellEditingStyleDelete)return;NSError *error=nil;
    if(![self.library removeFrom:[self collection] identifier:self.items[(NSUInteger)path.row][@"id"] error:&error]){
        UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"削除できませんでした" message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];[alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];[self presentViewController:alert animated:YES completion:nil];
    }[self reloadLibrary];
}
@end

@interface BLDFormController : UIViewController <UITextFieldDelegate, UITextViewDelegate, UIGestureRecognizerDelegate, UIDocumentPickerDelegate>
@property(nonatomic, copy) void (^finish)(void);
@property(nonatomic, copy) void (^saveFields)(NSString *, NSString *, NSString *);
@property(nonatomic, copy) NSString *initialCoordinates;
@property(nonatomic, copy) NSString *initialSpeed;
@property(nonatomic, copy) NSString *initialAccuracy;
@property(nonatomic, strong) UITextView *coordinates;
@property(nonatomic, strong) UITextField *speed;
@property(nonatomic, strong) UITextField *accuracy;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, strong) UILabel *screenStatus;
@property(nonatomic, strong) UIScrollView *scroll;
@property(nonatomic, strong) UIStackView *actions;
@property(nonatomic, strong) UIToolbar *keyboardToolbar;
@property(nonatomic, strong) UIBarButtonItem *previousInput;
@property(nonatomic, strong) UIBarButtonItem *nextInput;
@property(nonatomic, strong) UIButton *diagnosticToggle;
@property(nonatomic, strong) UIButton *diagnosticCopy;
@property(nonatomic) NSTimeInterval lastDiagnosticRefresh;
@property(nonatomic, strong) UIButton *startButton;
@property(nonatomic, strong) UIButton *stopButton;
@property(nonatomic, strong) UIButton *pauseButton;
@property(nonatomic,strong) BLDLibrary *library;
@property(nonatomic,strong) UISwitch *backgroundSwitch;
@property(nonatomic,strong) UISwitch *controlsSwitch;
@property(nonatomic,strong) UISwitch *resumeSwitch;
@property(nonatomic,copy) void (^visibilityChanged)(BOOL);
@property(nonatomic,strong) UILabel *libraryNotice;
@property(nonatomic,strong) UIButton *importButton;
@property(nonatomic,copy) NSString *routeName;
@property(nonatomic) NSUInteger draftGeneration;
@property(nonatomic,strong) NSDictionary *initialTimeline;
@property(nonatomic,strong) NSDictionary *timeline;
@property(nonatomic,strong) UISegmentedControl *playbackMode;
@property(nonatomic,strong) UILabel *routeSummary;
@property(nonatomic,strong) NSDictionary *routeDetails;
- (void)loadRecord:(NSDictionary *)item;
- (void)importURL:(NSURL *)url;
- (void)saveRouteNamed:(NSString *)name;
- (void)refreshRouteSummary;
- (NSDictionary *)activeTimeline;
- (void)refreshStatus;
- (void)rememberFields;
@end

static UILabel *BLDLabel(NSString *text, UIFontTextStyle style) {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.numberOfLines = 0;
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

static UITextField *BLDNumberField(NSString *value, NSString *label) {
    UITextField *field = [[UITextField alloc] init];
    field.text = value;
    field.accessibilityLabel = label;
    field.borderStyle = UITextBorderStyleRoundedRect;
    field.keyboardType = UIKeyboardTypeDecimalPad;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory = YES;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.spellCheckingType = UITextSpellCheckingTypeNo;
    [field.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return field;
}

static BOOL BLDParseNumber(NSString *text, double *value) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return NO;
    NSScanner *scanner = [NSScanner scannerWithString:trimmed];
    scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    double result = 0;
    if (![scanner scanDouble:&result] || !scanner.isAtEnd || !isfinite(result)) return NO;
    *value = result;
    return YES;
}

@implementation BLDFormController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.library=BLDLibrary.sharedLibrary;
    self.title = @"位置情報テスト";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"閉じる" style:UIBarButtonItemStyleDone target:self action:@selector(done)];

    self.keyboardToolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0,0,CGRectGetWidth(self.view.bounds),44)];
    self.keyboardToolbar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.previousInput = [[UIBarButtonItem alloc] initWithTitle:@"前へ" style:UIBarButtonItemStylePlain target:self action:@selector(previousField)];
    self.nextInput = [[UIBarButtonItem alloc] initWithTitle:@"次へ" style:UIBarButtonItemStylePlain target:self action:@selector(nextField)];
    UIBarButtonItem *space = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *dismiss = [[UIBarButtonItem alloc] initWithTitle:@"キーボードを閉じる" style:UIBarButtonItemStyleDone target:self action:@selector(dismissKeyboard)];
    self.keyboardToolbar.items = @[self.previousInput,self.nextInput,space,dismiss];
    self.actions = [[UIStackView alloc] init];
    self.actions.axis = UILayoutConstraintAxisHorizontal;
    self.actions.distribution = UIStackViewDistributionFillEqually;
    self.actions.spacing = 10;
    self.actions.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.actions];
    UIScrollView *scroll = [[UIScrollView alloc] init];
    self.scroll = scroll;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    UITapGestureRecognizer *blankTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    blankTap.cancelsTouchesInView = NO;
    blankTap.delegate = self;
    [scroll addGestureRecognizer:blankTap];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardShown:) name:UIKeyboardDidShowNotification object:nil];
    [self.view addSubview:scroll];
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    NSLayoutConstraint *keyboardBottom = [self.actions.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-8];
    keyboardBottom.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        keyboardBottom,
        [scroll.heightAnchor constraintGreaterThanOrEqualToConstant:0],
        [self.actions.topAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [self.actions.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.actions.topAnchor constant:-12],
        [self.actions.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:16],
        [self.actions.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40]
    ]];

    self.status = BLDLabel(@"", UIFontTextStyleFootnote);
    self.status.accessibilityLabel = @"位置情報注入の状態";
    [stack addArrangedSubview:self.status];
    self.timeline=self.initialTimeline;
    self.playbackMode=[[UISegmentedControl alloc] initWithItems:@[@"手動速度",@"GPX時刻"]];self.playbackMode.accessibilityIdentifier=@"bld.playbackMode";
    id mode=[self.library snapshot][@"draft"][@"timedEnabled"];self.playbackMode.selectedSegmentIndex=self.timeline && (!mode || [mode boolValue])?1:0;
    [self.playbackMode addTarget:self action:@selector(modeChanged) forControlEvents:UIControlEventValueChanged];[stack addArrangedSubview:self.playbackMode];
    self.routeSummary=BLDLabel(@"",UIFontTextStyleFootnote);self.routeSummary.accessibilityIdentifier=@"bld.routeSummary";[stack addArrangedSubview:self.routeSummary];
    UIButton *stays=[UIButton buttonWithType:UIButtonTypeSystem];[stays setTitle:@"GPXの滞在一覧" forState:UIControlStateNormal];stays.accessibilityIdentifier=@"bld.showStays";[stays addTarget:self action:@selector(showStays) forControlEvents:UIControlEventTouchUpInside];[stays.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;[stack addArrangedSubview:stays];

    UIStackView *backgroundRow=[[UIStackView alloc] init];backgroundRow.axis=UILayoutConstraintAxisHorizontal;backgroundRow.alignment=UIStackViewAlignmentCenter;backgroundRow.spacing=12;
    [backgroundRow addArrangedSubview:BLDLabel(@"バックグラウンドで継続",UIFontTextStyleBody)];
    self.backgroundSwitch=[[UISwitch alloc] init];self.backgroundSwitch.accessibilityIdentifier=@"bld.backgroundEnabled";
    id preference=[self.library snapshot][@"draft"][@"background"];self.backgroundSwitch.on=(BLDIsEnabled() || BLDIsPaused()) ? BLDBackgroundEnabled() : (preference ? [preference boolValue] : YES);
    [self.backgroundSwitch addTarget:self action:@selector(backgroundChanged) forControlEvents:UIControlEventValueChanged];
    [backgroundRow addArrangedSubview:self.backgroundSwitch];[stack addArrangedSubview:backgroundRow];
    UIStackView *visibleRow=[[UIStackView alloc] init];visibleRow.axis=UILayoutConstraintAxisHorizontal;visibleRow.alignment=UIStackViewAlignmentCenter;visibleRow.spacing=12;
    [visibleRow addArrangedSubview:BLDLabel(@"浮いている注入ステータスを表示",UIFontTextStyleBody)];
    self.controlsSwitch=[UISwitch new];self.controlsSwitch.accessibilityIdentifier=@"bld.controlsVisible";id visible=[NSUserDefaults.standardUserDefaults objectForKey:@"bld.controlsVisible"];self.controlsSwitch.on=visible?[visible boolValue]:YES;
    [self.controlsSwitch addTarget:self action:@selector(visibilityChangedAction) forControlEvents:UIControlEventValueChanged];[visibleRow addArrangedSubview:self.controlsSwitch];[stack addArrangedSubview:visibleRow];
    [stack addArrangedSubview:BLDLabel(@"非表示でも注入は続きます。アプリ画面を2本指で長押しすると設定を開けます。標準の設定画面がある場合は「位置設定」からも開けます。",UIFontTextStyleFootnote)];
    UIButton *resumeSaved=[UIButton buttonWithType:UIButtonTypeSystem];resumeSaved.configuration=[UIButtonConfiguration tintedButtonConfiguration];[resumeSaved setTitle:@"保存した再生を再開" forState:UIControlStateNormal];resumeSaved.accessibilityIdentifier=@"bld.resumeSaved";[resumeSaved addTarget:self action:@selector(resumeSavedSession) forControlEvents:UIControlEventTouchUpInside];[stack addArrangedSubview:resumeSaved];
    UIStackView *resumeRow = [[UIStackView alloc] init];
    resumeRow.alignment = UIStackViewAlignmentCenter;
    resumeRow.spacing = 12;
    [resumeRow addArrangedSubview:BLDLabel(@"再起動後に再生を復旧", UIFontTextStyleBody)];
    self.resumeSwitch = [UISwitch new];
    self.resumeSwitch.on = BLDResumeEnabled();
    self.resumeSwitch.accessibilityIdentifier = @"bld.autoResume";
    [self.resumeSwitch addTarget:self action:@selector(autoResumeChanged) forControlEvents:UIControlEventValueChanged];
    [resumeRow addArrangedSubview:self.resumeSwitch];
    [stack addArrangedSubview:resumeRow];

    [stack addArrangedSubview:BLDLabel(@"位置情報の許可があり、iOSがバックグラウンド動作を認めている間に継続します。強制終了・iOSによる停止後の常駐は保証できません。",UIFontTextStyleFootnote)];
    NSArray *titles=@[@"経路を保存",@"先頭地点を保存",@"保存・履歴",@"ファイル読込"];
    NSArray *selectors=@[NSStringFromSelector(@selector(saveRoute)),NSStringFromSelector(@selector(savePlace)),NSStringFromSelector(@selector(openLibrary)),NSStringFromSelector(@selector(openImport))];
    NSArray *identifiers=@[@"bld.saveRoute",@"bld.savePlace",@"bld.openLibrary",@"bld.importFile"];
    for(NSUInteger row=0;row<2;row++){
        UIStackView *buttons=[[UIStackView alloc] init];buttons.axis=UILayoutConstraintAxisHorizontal;buttons.spacing=8;buttons.distribution=UIStackViewDistributionFillEqually;
        for(NSUInteger col=0;col<2;col++){
            NSUInteger i=row*2+col;UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];button.configuration=[UIButtonConfiguration tintedButtonConfiguration];[button setTitle:titles[i] forState:UIControlStateNormal];button.accessibilityIdentifier=identifiers[i];[button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;[button addTarget:self action:NSSelectorFromString(selectors[i]) forControlEvents:UIControlEventTouchUpInside];[buttons addArrangedSubview:button];if(i==3)self.importButton=button;
        }[stack addArrangedSubview:buttons];
    }
    self.libraryNotice=BLDLabel(@"端末内に保存します。読込後は入力を確認してから「開始・更新」を押してください。TXT・CSV・GPX・GeoJSONに対応。",UIFontTextStyleFootnote);
    [stack addArrangedSubview:self.libraryNotice];
    if(self.library.loadError)self.libraryNotice.text=self.library.loadError.localizedDescription;
    [stack addArrangedSubview:BLDLabel(@"テスト座標（緯度, 経度）", UIFontTextStyleHeadline)];
    [stack addArrangedSubview:BLDLabel(@"経路は最大10000地点。GPX時刻モードでは記録された移動・滞在時間を再現します。", UIFontTextStyleFootnote)];

    self.coordinates = [[UITextView alloc] init];
    self.coordinates.text = self.initialCoordinates;
    self.coordinates.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightRegular]];
    self.coordinates.adjustsFontForContentSizeCategory = YES;
    self.coordinates.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.coordinates.layer.cornerRadius = 8;
    self.coordinates.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    self.coordinates.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    self.coordinates.inputAccessoryView = self.keyboardToolbar;
    self.coordinates.delegate = self;
    self.coordinates.accessibilityIdentifier = @"bld.coordinates";
    self.coordinates.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.coordinates.autocorrectionType = UITextAutocorrectionTypeNo;
    self.coordinates.spellCheckingType = UITextSpellCheckingTypeNo;
    self.coordinates.accessibilityLabel = @"テスト座標。1行につき緯度、カンマ、経度";
    [self.coordinates.heightAnchor constraintEqualToConstant:170].active = YES;
    [stack addArrangedSubview:self.coordinates];

    [stack addArrangedSubview:BLDLabel(@"移動速度（m/s、0で最初の地点に固定）", UIFontTextStyleHeadline)];
    self.speed = BLDNumberField(self.initialSpeed, @"移動速度。メートル毎秒");
    self.speed.inputAccessoryView = self.keyboardToolbar;
    self.speed.delegate = self;
    [self.speed addTarget:self action:@selector(draftChanged) forControlEvents:UIControlEventEditingChanged];
    self.speed.accessibilityIdentifier = @"bld.speed";
    [stack addArrangedSubview:self.speed];
    [stack addArrangedSubview:BLDLabel(@"水平精度（m、0より大きい数）", UIFontTextStyleHeadline)];
    self.accuracy = BLDNumberField(self.initialAccuracy, @"水平精度。メートル");
    self.accuracy.inputAccessoryView = self.keyboardToolbar;
    self.accuracy.delegate = self;
    [self.accuracy addTarget:self action:@selector(draftChanged) forControlEvents:UIControlEventEditingChanged];
    self.accuracy.accessibilityIdentifier = @"bld.accuracy";
    [stack addArrangedSubview:self.accuracy];

    self.startButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.startButton.configuration = [UIButtonConfiguration filledButtonConfiguration];
    self.startButton.accessibilityIdentifier = @"bld.startFeed";
    [self.startButton setTitle:@"開始・更新" forState:UIControlStateNormal];
    [self.startButton addTarget:self action:@selector(start) forControlEvents:UIControlEventTouchUpInside];
    self.startButton.accessibilityLabel = @"入力した座標で位置情報の置き換えを開始する";
    [self.startButton.heightAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    [self.actions addArrangedSubview:self.startButton];

    self.pauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.pauseButton.configuration = [UIButtonConfiguration borderedButtonConfiguration];
    self.pauseButton.accessibilityIdentifier = @"bld.pauseFeed";
    [self.pauseButton setTitle:@"一時停止" forState:UIControlStateNormal];
    [self.pauseButton addTarget:self action:@selector(pause) forControlEvents:UIControlEventTouchUpInside];
    [self.actions addArrangedSubview:self.pauseButton];

    self.stopButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.stopButton.configuration = [UIButtonConfiguration borderedButtonConfiguration];
    self.stopButton.accessibilityIdentifier = @"bld.stopFeed";
    self.stopButton.accessibilityLabel = @"位置情報の注入を停止する";
    [self.stopButton setTitle:@"停止" forState:UIControlStateNormal];
    [self.stopButton addTarget:self action:@selector(stop) forControlEvents:UIControlEventTouchUpInside];
    [self.stopButton.heightAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    [self.actions addArrangedSubview:self.stopButton];
    [stack addArrangedSubview:BLDLabel(@"経路の終端では最後の地点に留まります。「閉じる」で画面を閉じても、開始した注入は停止するまで続きます。", UIFontTextStyleFootnote)];
    [stack addArrangedSubview:BLDLabel(@"位置テストのボタンはドラッグで移動できます。本体の操作ボタンに重なる場合は移動してください。", UIFontTextStyleFootnote)];
    [stack addArrangedSubview:BLDLabel(@"Bump内部の位置情報経路に合成データを渡します。別アプリやMFi認証は使いません。内蔵GPSの実測値ではなく、他のアプリの位置は変更しません。", UIFontTextStyleFootnote)];
    self.diagnosticToggle = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.diagnosticToggle setTitle:@"診断情報を表示" forState:UIControlStateNormal];
    self.diagnosticToggle.accessibilityIdentifier = @"bld.toggleDiagnostics";
    [self.diagnosticToggle addTarget:self action:@selector(toggleDiagnostics) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:self.diagnosticToggle];
    self.screenStatus = BLDLabel(@"", UIFontTextStyleCaption1);
    self.screenStatus.hidden = YES;
    [stack addArrangedSubview:self.screenStatus];
    self.diagnosticCopy = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.diagnosticCopy setTitle:@"画面診断をコピー" forState:UIControlStateNormal];
    self.diagnosticCopy.accessibilityIdentifier = @"bld.copyScreenDiagnostics";
    self.diagnosticCopy.hidden = YES;
    [self.diagnosticCopy addTarget:self action:@selector(copyScreenDiagnostics) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:self.diagnosticCopy];
    [self refreshRouteSummary];
    [self refreshStatus];
}

- (NSDictionary *)activeTimeline {
    // Import and library loading validate all offsets. Editing invalidates the match.
    return [self.coordinates.text isEqualToString:self.timeline[@"coordinateText"]] ? self.timeline : nil;
}
- (void)refreshRouteSummary {
    self.speed.enabled=self.playbackMode.selectedSegmentIndex==0;
    NSDictionary *timeline=[self activeTimeline];NSArray *points=BLDParseCoordinates(self.coordinates.text,BLD_ROUTE_MAX_POINTS,NULL);
    if(!points){self.routeDetails=nil;self.routeSummary.text=@"座標を入力するかGPXを読み込んでください。";return;}
    NSDictionary *details=BLDRouteDetails(points,timeline);self.routeDetails=details;double distance=[details[@"distanceM"] doubleValue];
    self.routeSummary.text=(timeline && self.playbackMode.selectedSegmentIndex==1)?[NSString stringWithFormat:@"距離 %.3fkm / 所要 %@ / 滞在 %@（%luか所）\nGPX時刻モードでは入力速度を使わず、開始からの記録間隔を再現します。",distance/1000,BLDFormatSeconds([details[@"duration"] doubleValue]),BLDFormatSeconds([details[@"dwell"] doubleValue]),(unsigned long)[details[@"stops"] count]]:[NSString stringWithFormat:@"距離 %.3fkm / 手動速度で移動",distance/1000];
    self.speed.enabled=self.playbackMode.selectedSegmentIndex==0;
}
- (void)modeChanged {
    if(self.playbackMode.selectedSegmentIndex==1 && ![self activeTimeline]){self.playbackMode.selectedSegmentIndex=0;[self showError:@"全地点に有効な時刻のあるGPXを読み込んでください。"];}
    [self refreshRouteSummary];[self rememberFields];
}
- (void)showStays {
    [self dismissKeyboard];
    NSDictionary *timeline=[self activeTimeline];if(!timeline){[self showError:@"時刻付きGPXを読み込むと滞在一覧を表示します。"];return;}
    if (!self.routeDetails) [self refreshRouteSummary];
    BLDStopsController *list=[[BLDStopsController alloc] initWithStyle:UITableViewStyleInsetGrouped];list.stops=self.routeDetails[@"stops"];list.sourceStart=timeline[@"sourceStart"];[self.navigationController pushViewController:list animated:YES];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (NSArray<UIView *> *)inputs { return @[self.coordinates,self.speed,self.accuracy]; }
- (NSInteger)activeInputIndex {
    NSArray *inputs = [self inputs];
    for (NSUInteger i=0;i<inputs.count;i++) if ([inputs[i] isFirstResponder]) return (NSInteger)i;
    return NSNotFound;
}
- (void)updateInputNavigation {
    NSInteger index = [self activeInputIndex];
    self.previousInput.enabled = index != NSNotFound && index > 0;
    self.nextInput.enabled = index != NSNotFound && index < 2;
}
- (void)scrollToInput {
    NSInteger index = [self activeInputIndex];
    if (index == NSNotFound) return;
    UIView *input = [self inputs][(NSUInteger)index];
    [self.view layoutIfNeeded];
    CGRect rect = [input convertRect:input.bounds toView:self.scroll];
    [self.scroll scrollRectToVisible:CGRectInset(rect,-8,-8) animated:YES];
}
- (void)keyboardShown:(NSNotification *)note { (void)note; [self scrollToInput]; }
- (void)inputBegan {
    [self updateInputNavigation];
    dispatch_async(dispatch_get_main_queue(), ^{ [self scrollToInput]; });
}
- (void)textFieldDidBeginEditing:(UITextField *)textField { (void)textField; [self inputBegan]; }
- (void)textViewDidBeginEditing:(UITextView *)textView { (void)textView; [self inputBegan]; }
- (BOOL)textFieldShouldReturn:(UITextField *)textField { (void)textField; [self dismissKeyboard]; return YES; }
- (void)previousField {
    NSInteger index=[self activeInputIndex];
    if (index != NSNotFound && index > 0) [[self inputs][(NSUInteger)(index-1)] becomeFirstResponder];
}
- (void)nextField {
    NSInteger index=[self activeInputIndex];
    if (index != NSNotFound && index < 2) [[self inputs][(NSUInteger)(index+1)] becomeFirstResponder];
}
- (void)dismissKeyboard { [self.view.window endEditing:YES]; [self updateInputNavigation]; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    (void)recognizer;
    for (UIView *view=touch.view;view;view=view.superview) {
        if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UITextView.class]) return NO;
    }
    return YES;
}
- (void)toggleDiagnostics {
    [self dismissKeyboard];
    BOOL show = self.screenStatus.hidden;
    self.screenStatus.hidden = !show; self.diagnosticCopy.hidden = !show;
    if (show) { self.lastDiagnosticRefresh = 0; BLDCollectResourceSample(); [self refreshStatus]; }
    [self.diagnosticToggle setTitle:show ? @"診断情報を閉じる" : @"診断情報を表示" forState:UIControlStateNormal];
}
- (void)copyScreenDiagnostics {
    NSString *snapshot = BLDScreenDiagnostics();
    NSString *group = BLDConfiguredSideStoreKeychainGroup();
    snapshot = [NSString stringWithFormat:@"%@\n%@\n%@", snapshot, BLDStatusText(), BLDPerformanceStatus()];
    if (!group) {
        UIPasteboard.generalPasteboard.string = [snapshot stringByAppendingString:@"\nkeychainProbe skipped"];
        return;
    }
    self.diagnosticCopy.enabled = NO;
    [self.diagnosticCopy setTitle:@"起動診断を取得中…" forState:UIControlStateNormal];
    __weak BLDFormController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *result = BLDProbeKeychain(group);
        dispatch_async(dispatch_get_main_queue(), ^{
            BLDFormController *form = weakSelf;
            if (form.viewIfLoaded.window) UIPasteboard.generalPasteboard.string = [NSString stringWithFormat:@"%@\n%@", snapshot, result];
            form.diagnosticCopy.enabled = YES;
            [form.diagnosticCopy setTitle:@"画面診断をコピー" forState:UIControlStateNormal];
        });
    });
}
- (void)rememberFields {
    if(!self.coordinates)return;
    if (self.saveFields) self.saveFields(self.coordinates.text ?: @"", self.speed.text ?: @"", self.accuracy.text ?: @"");
    NSError *error=nil;
    NSMutableDictionary *draft=[@{@"coordinates":self.coordinates.text?:@"",@"speed":self.speed.text?:@"",@"accuracy":self.accuracy.text?:@"",@"background":@(self.backgroundSwitch.on),@"timedEnabled":@(self.playbackMode.selectedSegmentIndex==1)} mutableCopy];NSDictionary *timeline=[self activeTimeline];if(timeline)draft[@"timeline"]=timeline;
    if(![self.library saveDraft:draft error:&error])self.libraryNotice.text=[@"入力を保存できません：" stringByAppendingString:error.localizedDescription];
}
- (void)draftChanged {
    NSUInteger generation=++self.draftGeneration;
    __weak BLDFormController *weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{if(weakSelf && weakSelf.draftGeneration==generation){[weakSelf refreshRouteSummary];[weakSelf rememberFields];}});
}
- (void)textViewDidChange:(UITextView *)textView { (void)textView;self.timeline=nil;self.playbackMode.selectedSegmentIndex=0;[self draftChanged]; }
- (void)visibilityChangedAction {BOOL visible=self.controlsSwitch.on;[NSUserDefaults.standardUserDefaults setBool:visible forKey:@"bld.controlsVisible"];if(self.visibilityChanged)self.visibilityChanged(visible);}
- (void)resumeSavedSession {NSError *error=nil;[self dismissKeyboard];if(!BLDResumeSavedSession(&error)){[self showError:error.localizedDescription?:@"再開できる保存済みの再生がありません。"];return;}[self refreshStatus];}
- (void)autoResumeChanged { BLDSetResumeEnabled(self.resumeSwitch.on); }
- (void)backgroundChanged { BLDSetBackgroundEnabled(self.backgroundSwitch.on);[self rememberFields];[self refreshStatus]; }
- (BOOL)readNumbersSpeed:(double *)speed accuracy:(double *)accuracy {
    if(self.playbackMode.selectedSegmentIndex==1)*speed=0;
    if((self.playbackMode.selectedSegmentIndex==0 && (!BLDParseNumber(self.speed.text,speed) || *speed<0)) || !BLDParseNumber(self.accuracy.text,accuracy) || *accuracy<=0){[self showError:@"速度は0以上、精度は0より大きい数値で指定してください。"];return NO;}return YES;
}
- (NSString *)defaultName:(NSString *)prefix {
    NSDateFormatter *format=[NSDateFormatter new];format.dateFormat=@"yyyy/MM/dd HH:mm";return [NSString stringWithFormat:@"%@ %@",prefix,[format stringFromDate:NSDate.date]];
}
- (void)askName:(NSString *)title completion:(void (^)(NSString *))completion {
    [self dismissKeyboard];UIAlertController *alert=[UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field){field.text=[self defaultName:title];field.placeholder=@"名前（80文字まで）";field.clearButtonMode=UITextFieldViewModeWhileEditing;field.returnKeyType=UIReturnKeyDone;}];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert=alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){completion(weakAlert.textFields.firstObject.text?:@"");}]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)saveRoute {
    [self askName:@"経路" completion:^(NSString *name){[self saveRouteNamed:name];}];
}
- (void)saveRouteNamed:(NSString *)name {
    NSError *error=nil;NSArray *points=BLDParseCoordinates(self.coordinates.text,BLD_ROUTE_MAX_POINTS,&error);double speed,accuracy;
    if(!points){[self showError:error.localizedDescription];return;}if(![self readNumbersSpeed:&speed accuracy:&accuracy])return;
    if(![self.library addTo:@"routes" name:name points:points timeline:[self activeTimeline] speed:speed accuracy:accuracy error:&error]){[self showError:error.localizedDescription];return;}
    self.routeName=name;self.libraryNotice.text=@"経路を端末内に保存しました。";[self rememberFields];
}
- (void)savePlace {
    NSError *error=nil;NSArray *points=BLDParseCoordinates(self.coordinates.text,BLD_ROUTE_MAX_POINTS,&error);double speed,accuracy;
    if(!points){[self showError:error.localizedDescription];return;}if(![self readNumbersSpeed:&speed accuracy:&accuracy])return;
    NSArray *place=@[points.firstObject];
    [self askName:@"地点" completion:^(NSString *name){NSError *saveError=nil;if(![self.library addTo:@"places" name:name points:place speed:0 accuracy:accuracy error:&saveError]){[self showError:saveError.localizedDescription];return;}self.libraryNotice.text=@"入力の先頭地点を保存しました。";}];
}
- (void)loadRecord:(NSDictionary *)item {
    self.coordinates.text=item[@"coordinates"];self.speed.text=[item[@"speed"] stringValue];self.accuracy.text=[item[@"accuracy"] stringValue];self.routeName=item[@"name"];
    self.timeline=item[@"timeline"];self.playbackMode.selectedSegmentIndex=self.timeline?1:0;[self refreshRouteSummary];
    self.libraryNotice.text=@"入力欄に読み込みました。「開始・更新」で適用します。";[self rememberFields];
}
- (void)openLibrary {
    [self dismissKeyboard];BLDLibraryController *controller=[[BLDLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped];controller.library=self.library;
    __weak BLDFormController *weakSelf=self;controller.choose=^(NSDictionary *item){[weakSelf loadRecord:item];};[self.navigationController pushViewController:controller animated:YES];
}
- (void)openImport {
    [self dismissKeyboard];
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePlainText,UTTypeCommaSeparatedText,UTTypeJSON,UTTypeXML,UTTypeData] asCopy:YES];
    picker.delegate=self;picker.allowsMultipleSelection=NO;[self presentViewController:picker animated:YES completion:nil];
}
- (void)applyImport:(NSDictionary *)item sourceName:(NSString *)sourceName {
    NSArray *points=item[@"points"];if(points.count>(BLD_ROUTE_MAX_POINTS)){self.libraryNotice.text=@"地点数の上限のため読込を中止しました。入力は保持しています。";[self showError:[NSString stringWithFormat:@"この経路は%lu地点あります。上限10000地点のため入力は変更していません。圧縮版または分割したファイルを選んでください。",(unsigned long)points.count]];return;}
    self.coordinates.text=BLDCoordinateText(points);
    if(item[@"timeline"]){NSMutableDictionary *timeline=[item[@"timeline"] mutableCopy];timeline[@"coordinateText"]=self.coordinates.text;self.timeline=timeline;}else self.timeline=nil;
    self.playbackMode.selectedSegmentIndex=self.timeline?1:0;[self refreshRouteSummary];self.routeName=sourceName.length?sourceName:item[@"name"];self.libraryNotice.text=[NSString stringWithFormat:@"%lu地点を入力欄へ読み込みました。開始前に確認してください。",(unsigned long)points.count];[self rememberFields];
}
- (void)importURL:(NSURL *)url {
    self.importButton.enabled=NO;self.libraryNotice.text=@"ファイルを読み込んでいます…";
    __weak BLDFormController *weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        BOOL scoped=[url startAccessingSecurityScopedResource];__block NSError *readError=nil;__block NSData *data=nil;
        NSFileCoordinator *coordinator=[[NSFileCoordinator alloc] initWithFilePresenter:nil];
        [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges error:&readError byAccessor:^(NSURL *readingURL){data=BLDReadImportURL(readingURL,&readError);}];
        NSArray *candidates=data?BLDImportCandidates(data,url.pathExtension,&readError):nil;
        if(scoped)[url stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(),^{
            BLDFormController *form=weakSelf;if(!form)return;form.importButton.enabled=YES;
            if(!candidates){[form showError:readError.localizedDescription?:@"ファイルを読み取れません。"];form.libraryNotice.text=@"読込を中止しました。入力は保持しています。";return;}
            NSString *name=url.lastPathComponent.stringByDeletingPathExtension;
            if(candidates.count==1){[form applyImport:candidates[0] sourceName:name];return;}
            UIAlertController *select=[UIAlertController alertControllerWithTitle:@"読み込む経路を選択" message:@"複数の経路が含まれています。" preferredStyle:UIAlertControllerStyleActionSheet];
            for(NSDictionary *item in candidates){NSString *title=[NSString stringWithFormat:@"%@（%lu地点）",item[@"name"],(unsigned long)[item[@"points"] count]];[select addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){[form applyImport:item sourceName:item[@"name"]];}]];}
            [select addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action){form.libraryNotice.text=@"読込をキャンセルしました。入力は保持しています。";}]];select.popoverPresentationController.sourceView=form.importButton;select.popoverPresentationController.sourceRect=form.importButton.bounds;[form presentViewController:select animated:YES completion:nil];
        });
    });
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if(!urls.count)return;NSURL *url=urls.firstObject;[controller dismissViewControllerAnimated:YES completion:^{[self importURL:url];}];
}

- (void)done {
    [self dismissKeyboard];
    [self rememberFields];
    if (self.finish) self.finish();
}

- (void)showError:(NSString *)message {
    [self dismissKeyboard];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"入力を確認してください"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)start {
    [self dismissKeyboard];
    NSError *parseError=nil;
    NSDictionary *timeline=self.playbackMode.selectedSegmentIndex==1?[self activeTimeline]:nil;
    if(self.playbackMode.selectedSegmentIndex==1 && !timeline){[self showError:@"座標が編集されたためGPX時刻を使えません。GPXを再読込してください。"];return;}
    NSArray<NSArray<NSNumber *> *> *points=BLDParseCoordinates(self.coordinates.text,BLD_ROUTE_MAX_POINTS,&parseError);
    if(!points){[self showError:parseError.localizedDescription];return;}
    double speed=0, accuracy;
    if (!timeline && (!BLDParseNumber(self.speed.text, &speed) || speed < 0)) {
        [self showError:@"移動速度は0以上の有限の数で入力してください。"];
        return;
    }
    if (!BLDParseNumber(self.accuracy.text, &accuracy) || accuracy <= 0) {
        [self showError:@"水平精度は0より大きい有限の数で入力してください。"];
        return;
    }
    NSError *error = nil;
    BLDSetBackgroundEnabled(self.backgroundSwitch.on);
    if (!(timeline?BLDStartTimed(points,timeline[@"offsets"],accuracy,&error):BLDStart(points, speed, accuracy, &error))) {
        [self showError:error.localizedDescription ?: @"位置情報の注入を開始できませんでした。"];
        return;
    }
    NSError *historyError=nil;
    if(![self.library addTo:@"history" name:self.routeName?:[self defaultName:@"開始"] points:points timeline:timeline speed:speed accuracy:accuracy error:&historyError])self.libraryNotice.text=[@"開始しましたが履歴保存に失敗しました：" stringByAppendingString:historyError.localizedDescription];
    [self.view endEditing:YES];
    [self rememberFields];
    [self refreshStatus];
}

- (void)stop {
    [self dismissKeyboard];
    BLDStop();
    [self refreshStatus];
}

- (void)pause {
    [self dismissKeyboard];
    if (BLDIsPaused()) [self resumeSavedSession];
    else BLDPause();
    [self refreshStatus];
}

- (void)refreshStatus {
    if (!self.isViewLoaded) return;
    BOOL active = BLDIsEnabled(), paused = BLDIsPaused();
    NSString *status = BLDStatusText();
    if (![self.status.text isEqual:status]) {
        self.status.text = status;
        self.status.accessibilityValue = status;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!self.screenStatus.hidden && (!self.lastDiagnosticRefresh || now - self.lastDiagnosticRefresh >= 5)) {
        self.lastDiagnosticRefresh = now;
        NSString *diagnostics = [NSString stringWithFormat:@"%@\n%@", BLDPerformanceStatus(), BLDScreenDiagnostics()];
        if (![self.screenStatus.text isEqual:diagnostics]) self.screenStatus.text = diagnostics;
    }
    self.status.textColor = active ? UIColor.systemOrangeColor : UIColor.secondaryLabelColor;
    self.startButton.accessibilityValue = active ? @"注入中。押すと経路を最初から開始します" : @"停止中";
    self.stopButton.enabled = active || paused;
    self.pauseButton.enabled = active || paused;
    NSString *pauseTitle = paused ? @"再開" : @"一時停止";
    if (![[self.pauseButton titleForState:UIControlStateNormal] isEqual:pauseTitle]) {
        [self.pauseButton setTitle:pauseTitle forState:UIControlStateNormal];
    }
}

@end

@interface BLDOverlayController : NSObject <UIAdaptivePresentationControllerDelegate>
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic, strong) UIButton *debugButton;
@property(nonatomic, strong) UIButton *appKeyboardButton;
@property(nonatomic) BOOL appKeyboardVisible;
@property(nonatomic) BOOL controlsVisible;
@property(nonatomic,strong) UILongPressGestureRecognizer *hiddenEntry;
@property(nonatomic,strong) UIAccessibilityCustomAction *hiddenAccessibility;
@property(nonatomic,weak) UIView *hiddenAccessibilityView;
@property(nonatomic,strong) UIBarButtonItem *settingsEntry;
@property(nonatomic,weak) UINavigationItem *settingsItem;
@property(nonatomic,weak) UIViewController *stableRoot;
@property(nonatomic) NSTimeInterval readySince;
@property(nonatomic) NSTimeInterval lastResourcePoll;
@property(nonatomic) BOOL closing;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *buttonConstraints;
@property(nonatomic, strong) NSLayoutConstraint *buttonTop;
@property(nonatomic, strong) NSLayoutConstraint *buttonTrailing;
@property(nonatomic) CGPoint dragOrigin;
@property(nonatomic, strong) UINavigationController *navigation;
@property(nonatomic, weak) BLDFormController *form;
@property(nonatomic, strong) NSTimer *timer;
@property(nonatomic, copy) NSString *coordinatesText;
@property(nonatomic, copy) NSString *speedText;
@property(nonatomic, copy) NSString *accuracyText;
- (void)placeControlsAtCenter:(CGPoint)center;
@end

@implementation BLDOverlayController
- (instancetype)init {
    if ((self = [super init])) {
        NSDictionary *draft=[BLDLibrary.sharedLibrary snapshot][@"draft"];
        _coordinatesText = draft[@"coordinates"]?:@"35.681236,139.767125";
        _speedText = draft[@"speed"]?:@"1.4";
        _accuracyText = draft[@"accuracy"]?:@"5";
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        for (NSString *name in @[UIApplicationDidBecomeActiveNotification, UIApplicationWillEnterForegroundNotification,
                                 UISceneDidActivateNotification, UISceneWillDeactivateNotification, UISceneDidDisconnectNotification, UIApplicationDidEnterBackgroundNotification]) {
            [center addObserver:self selector:@selector(sceneChanged:) name:name object:nil];
        }
        for (NSString *name in @[UIKeyboardWillShowNotification,UIKeyboardWillHideNotification]) {
            [center addObserver:self selector:@selector(appKeyboardChanged:) name:name object:nil];
        }
        id visible=[NSUserDefaults.standardUserDefaults objectForKey:@"bld.controlsVisible"];_controlsVisible=visible?[visible boolValue]:YES;
        BOOL background = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
        BLDRecordLifecycle(@"launch", background);
        if (!background) [self startPolling];
    }
    return self;
}

- (void)startPolling {
    if (self.timer) return;
    __weak BLDOverlayController *weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *timer) { [weakSelf tick]; }];
    self.timer.tolerance = 0.1;
    BLDOverlayPolling = YES;
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (UIWindow *)readyAppWindow {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.hidden || candidate.alpha <= 0 || fabs(candidate.windowLevel - UIWindowLevelNormal) > 0.01) continue;
            UIViewController *root = candidate.rootViewController;
            // Do not create/load a root, attach a new UIWindow or take key status
            // while the real application is still connecting its scene.
            if (!root || !root.isViewLoaded || root.viewIfLoaded.window != candidate || CGRectIsEmpty(candidate.bounds)) continue;
            if (candidate.isKeyWindow) return candidate;
            if (!fallback) fallback = candidate;
        }
    }
    return fallback;
}

- (void)sceneChanged:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([note.name isEqual:UIApplicationDidEnterBackgroundNotification]) {
            [self.timer invalidate];
            self.timer = nil;
            BLDOverlayPolling = NO;
            [self.form rememberFields];
            BLDRecordLifecycle(@"didEnterBackground", YES);
        } else if ([note.name isEqual:UIApplicationWillEnterForegroundNotification]) {
            BLDRecordLifecycle(@"willEnterForeground", NO);
            [self startPolling];
        }
        if ([note.name isEqualToString:UISceneDidDisconnectNotification] && self.window.windowScene == note.object) {
            if (self.navigation) [self closeAnimated:NO];
            [NSLayoutConstraint deactivateConstraints:self.buttonConstraints ?: @[]];
            self.buttonConstraints = nil;
            [self.debugButton removeFromSuperview];
            [self.appKeyboardButton removeFromSuperview];
            [self.hiddenEntry.view removeGestureRecognizer:self.hiddenEntry];self.hiddenEntry=nil;
            self.window = nil;self.stableRoot=nil;self.readySince=0;BLDSetNativeUIReady(NO);
        }
        [self refresh];
    });
}
- (void)appKeyboardChanged:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.appKeyboardVisible = [note.name isEqualToString:UIKeyboardWillShowNotification];
        BLDKeyboardVisible = self.appKeyboardVisible;
        if (self.appKeyboardVisible) BLDLastKeyboardFrame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
        [self refresh];
    });
}
- (void)dismissAppKeyboard {
    if ([self.window endEditing:YES]) { self.appKeyboardVisible = NO; BLDKeyboardVisible = NO; }
    [self refresh];
}
- (void)tick {
    [self refresh];
    if (self.form.viewIfLoaded.window && self.navigation.topViewController == self.form) [self.form refreshStatus];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - self.lastResourcePoll >= 30) {
        self.lastResourcePoll = now;
        BLDCollectResourceSample();
    }
}
- (void)refresh {
    UIWindow *window = [self readyAppWindow];
    if (!window) { self.debugButton.hidden = YES; self.appKeyboardButton.hidden = YES; BLDRefreshOnboardingControls(nil,YES); return; }
    if (self.navigation && !self.navigation.presentingViewController && !self.navigation.isBeingPresented && !self.closing) {
        [self.form rememberFields]; self.navigation = nil; self.form = nil;
    }
    if (self.stableRoot != window.rootViewController) {
        self.stableRoot = window.rootViewController;
        self.readySince = 0;
        BLDSetNativeUIReady(NO);
    }
    // The debug presentation can attach views to the same window. Measure
    // readiness only with the native UI exposed, before or after the panel.
    BLDRefreshOnboardingControls(window, self.navigation != nil);
    if (!self.navigation) {
        NSUInteger controllerBudget = 64;
        NSUInteger viewBudget = 400;
        BOOL onboarding = BLDHasOnboardingController(window.rootViewController, window, &controllerBudget) ||
            BLDHasOnboardingView(window.rootViewController.viewIfLoaded, window, &viewBudget);
        BOOL content = BLDHasNativeContent(window);
        BLDObserveStartupScreen(window, content, onboarding);
        if (onboarding || !content) {
            self.readySince = 0;
            BLDSetNativeUIReady(NO);
        } else if (!self.readySince) {
            self.readySince = NSProcessInfo.processInfo.systemUptime;
        } else if (NSProcessInfo.processInfo.systemUptime - self.readySince >= 1) {
            BLDSetNativeUIReady(YES);
        }
    }
    if (self.window != window) {
        if (self.navigation) [self closeAnimated:NO];
        [NSLayoutConstraint deactivateConstraints:self.buttonConstraints ?: @[]];
        [self.debugButton removeFromSuperview];
        [self.appKeyboardButton removeFromSuperview];
        [self.hiddenEntry.view removeGestureRecognizer:self.hiddenEntry];
        self.window = window;
        self.hiddenEntry=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(openFromHiddenEntry:)];
        self.hiddenEntry.numberOfTouchesRequired=2;self.hiddenEntry.minimumPressDuration=1;self.hiddenEntry.cancelsTouchesInView=NO;self.hiddenEntry.delaysTouchesBegan=NO;[window addGestureRecognizer:self.hiddenEntry];
        if (!self.debugButton) {
            self.debugButton = [UIButton buttonWithType:UIButtonTypeSystem];
            self.debugButton.translatesAutoresizingMaskIntoConstraints = NO;
            self.debugButton.titleLabel.adjustsFontForContentSizeCategory = YES;
            self.debugButton.accessibilityLabel = @"位置情報テストの設定を開く";
            self.debugButton.accessibilityIdentifier = @"bld.openControls";
            self.debugButton.accessibilityHint = @"ドラッグで移動できます。";
            UIPanGestureRecognizer *move=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveControls:)];
            [self.debugButton addGestureRecognizer:move];
            __weak BLDOverlayController *weakSelf=self;
            UIAccessibilityCustomAction *left=[[UIAccessibilityCustomAction alloc] initWithName:@"左側へ移動" actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
                (void)action; BLDOverlayController *controller=weakSelf;
                if (!controller.window) return NO;
                [controller placeControlsAtCenter:CGPointMake(0,controller.debugButton.center.y)];return YES;
            }];
            UIAccessibilityCustomAction *right=[[UIAccessibilityCustomAction alloc] initWithName:@"右側へ移動" actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
                (void)action; BLDOverlayController *controller=weakSelf;
                if (!controller.window) return NO;
                [controller placeControlsAtCenter:CGPointMake(CGRectGetMaxX(controller.window.bounds),controller.debugButton.center.y)];return YES;
            }];
            self.debugButton.accessibilityCustomActions=@[left,right];
            [self.debugButton addTarget:self action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
        }
        if (!self.appKeyboardButton) {
            self.appKeyboardButton = [UIButton buttonWithType:UIButtonTypeSystem];
            self.appKeyboardButton.translatesAutoresizingMaskIntoConstraints = NO;
            UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
            configuration.title = @"キーボードを閉じる";
            configuration.contentInsets = NSDirectionalEdgeInsetsMake(10,12,10,12);
            self.appKeyboardButton.configuration = configuration;
            self.appKeyboardButton.accessibilityLabel = @"Bumpのキーボードを閉じる";
            self.appKeyboardButton.accessibilityIdentifier = @"bld.dismissAppKeyboard";
            [self.appKeyboardButton addTarget:self action:@selector(dismissAppKeyboard) forControlEvents:UIControlEventTouchUpInside];
        }
        [window addSubview:self.debugButton];
        [window addSubview:self.appKeyboardButton];
        self.buttonTop=[self.debugButton.topAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.topAnchor constant:104];
        self.buttonTrailing=[self.debugButton.trailingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.trailingAnchor constant:-12];
        self.buttonConstraints = @[
            self.buttonTop,
            self.buttonTrailing,
            [self.debugButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:window.safeAreaLayoutGuide.leadingAnchor constant:12],
            [self.debugButton.heightAnchor constraintGreaterThanOrEqualToConstant:44],
            [self.appKeyboardButton.topAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.topAnchor constant:8],
            [self.appKeyboardButton.trailingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.trailingAnchor constant:-12],
            [self.appKeyboardButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:window.safeAreaLayoutGuide.leadingAnchor constant:12],
            [self.appKeyboardButton.heightAnchor constraintGreaterThanOrEqualToConstant:44]
        ];
        [NSLayoutConstraint activateConstraints:self.buttonConstraints];
        self.debugButton.layer.zPosition = 10000;
        self.appKeyboardButton.layer.zPosition = 10000;
    }
    self.debugButton.hidden = self.navigation != nil || !self.controlsVisible;
    self.appKeyboardButton.hidden = !self.appKeyboardVisible || self.navigation != nil || !self.controlsVisible;
    UIButton *front = self.appKeyboardButton.hidden ? self.debugButton : self.appKeyboardButton;
    if (!front.hidden && window.subviews.lastObject != front) [window bringSubviewToFront:front];
    UIView *entryView=window.rootViewController.viewIfLoaded;
    if(self.hiddenAccessibilityView!=entryView){
        if(self.hiddenAccessibilityView && self.hiddenAccessibility){NSMutableArray *old=[self.hiddenAccessibilityView.accessibilityCustomActions mutableCopy];[old removeObjectIdenticalTo:self.hiddenAccessibility];self.hiddenAccessibilityView.accessibilityCustomActions=old;}
        self.hiddenAccessibilityView=entryView;
        if(!self.hiddenAccessibility){__weak BLDOverlayController *weakSelf=self;self.hiddenAccessibility=[[UIAccessibilityCustomAction alloc] initWithName:@"位置設定を開く" actionHandler:^BOOL(UIAccessibilityCustomAction *action){(void)action;[weakSelf open];return YES;}];}
        entryView.accessibilityCustomActions=[(entryView.accessibilityCustomActions?:@[]) arrayByAddingObject:self.hiddenAccessibility];
    }
    [self updateSettingsEntry];
    BOOL active = BLDIsEnabled();
    NSString *title = active ? (BLDNativeUIReady() ? @"位置注入 ON" : @"位置注入 待機") : @"位置テスト";
    if (![self.debugButton.configuration.title isEqual:title]) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
        configuration.title = title;
        configuration.baseBackgroundColor = active ? UIColor.systemOrangeColor : UIColor.systemIndigoColor;
        configuration.baseForegroundColor = UIColor.whiteColor;
        configuration.contentInsets = NSDirectionalEdgeInsetsMake(10, 14, 10, 14);
        self.debugButton.configuration = configuration;
        self.debugButton.accessibilityValue = active ? @"合成入力ON" : @"合成入力OFF";
    }
}

- (void)openFromHiddenEntry:(UILongPressGestureRecognizer *)gesture {if(gesture.state==UIGestureRecognizerStateBegan && !self.navigation)[self open];}
- (void)openSettingsEntry { [self open]; }
- (void)updateSettingsEntry {
 UIViewController *visible=[self presenter];if(!visible || visible==self.form || self.navigation)return;
 NSString *title=visible.navigationItem.title?:visible.title?:@"";
 BOOL settings=[@[@"設定",@"Settings",@"settings"] containsObject:title];
 if(!settings)return;
 UINavigationItem *item=visible.navigationItem;
 if(self.settingsItem!=item){if(self.settingsItem && self.settingsEntry){NSMutableArray *old=[self.settingsItem.rightBarButtonItems mutableCopy];[old removeObjectIdenticalTo:self.settingsEntry];self.settingsItem.rightBarButtonItems=old;}self.settingsItem=item;self.settingsEntry=[[UIBarButtonItem alloc] initWithTitle:@"位置設定" style:UIBarButtonItemStylePlain target:self action:@selector(openSettingsEntry)];self.settingsEntry.accessibilityIdentifier=@"bld.settingsEntry";}
 if(![item.rightBarButtonItems containsObject:self.settingsEntry])item.rightBarButtonItems=[(item.rightBarButtonItems?:@[]) arrayByAddingObject:self.settingsEntry];
}
- (void)placeControlsAtCenter:(CGPoint)center {
    UIWindow *window=self.window;
    if (!window) return;
    [window layoutIfNeeded];
    CGRect safe=UIEdgeInsetsInsetRect(window.bounds,window.safeAreaInsets);
    CGFloat halfWidth=CGRectGetWidth(self.debugButton.bounds)/2;
    CGFloat halfHeight=CGRectGetHeight(self.debugButton.bounds)/2;
    center.x=MAX(CGRectGetMinX(safe)+12+halfWidth,MIN(CGRectGetMaxX(safe)-12-halfWidth,center.x));
    center.y=MAX(CGRectGetMinY(safe)+8+halfHeight,MIN(CGRectGetMaxY(safe)-8-halfHeight,center.y));
    self.buttonTop.constant=center.y-halfHeight-CGRectGetMinY(safe);
    self.buttonTrailing.constant=center.x+halfWidth-CGRectGetMaxX(safe);
    [window layoutIfNeeded];
}
- (void)moveControls:(UIPanGestureRecognizer *)gesture {
    if (gesture.state==UIGestureRecognizerStateBegan) self.dragOrigin=self.debugButton.center;
    if (gesture.state==UIGestureRecognizerStateChanged || gesture.state==UIGestureRecognizerStateEnded) {
        CGPoint movement=[gesture translationInView:self.window];
        [self placeControlsAtCenter:CGPointMake(self.dragOrigin.x+movement.x,self.dragOrigin.y+movement.y)];
    }
}
- (UIViewController *)presenter {
    UIViewController *current = self.window.rootViewController;
    for (NSUInteger depth = 0; current && depth < 32; depth++) {
        if (current.presentedViewController && !current.presentedViewController.isBeingDismissed) {
            current = current.presentedViewController;
        } else if ([current isKindOfClass:UINavigationController.class] && ((UINavigationController *)current).visibleViewController) {
            current = ((UINavigationController *)current).visibleViewController;
        } else if ([current isKindOfClass:UITabBarController.class] && ((UITabBarController *)current).selectedViewController) {
            current = ((UITabBarController *)current).selectedViewController;
        } else break;
    }
    return current;
}
- (void)open {
    if (self.navigation) return;
    UIViewController *presenter = [self presenter];
    if (!presenter || !presenter.isViewLoaded || presenter.viewIfLoaded.window != self.window ||
        presenter.isBeingPresented || presenter.isBeingDismissed || presenter.transitionCoordinator || [presenter isKindOfClass:UIAlertController.class]) return;
    BLDPrePanelDiagnostics=[BLDRawScreenDiagnostics() copy];
    [self.window endEditing:YES];
    BLDFormController *form = [[BLDFormController alloc] init];
    form.initialCoordinates = self.coordinatesText;
    form.initialSpeed = self.speedText;
    form.initialAccuracy = self.accuracyText;
    form.initialTimeline = [BLDLibrary.sharedLibrary snapshot][@"draft"][@"timeline"];
    __weak BLDOverlayController *weakSelf = self;
    form.finish = ^{ [weakSelf closeAnimated:YES]; };
    form.visibilityChanged=^(BOOL visible){weakSelf.controlsVisible=visible;[weakSelf refresh];};
    form.saveFields = ^(NSString *coordinates, NSString *speed, NSString *accuracy) {
        weakSelf.coordinatesText = coordinates; weakSelf.speedText = speed; weakSelf.accuracyText = accuracy;
    };
    self.form = form;
    self.navigation = [[UINavigationController alloc] initWithRootViewController:form];
    // Do not dim/transform Bump's iPhone compatibility surface on iPad or
    // send native onboarding another disappearance/appearance cycle.
    self.navigation.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.navigation.view.backgroundColor=UIColor.systemBackgroundColor;
    self.navigation.presentationController.delegate = self;
    self.debugButton.hidden = YES;
    UINavigationController *navigation=self.navigation;
    [presenter presentViewController:navigation animated:NO completion:^{[weakSelf refresh];}];
    if(!navigation.presentingViewController && !navigation.isBeingPresented){self.navigation=nil;self.form=nil;[self refresh];}
}
- (void)closeAnimated:(BOOL)animated {
    UINavigationController *navigation = self.navigation;
    if (!navigation || self.closing) return;
    self.closing=YES;
    [navigation.view endEditing:YES];
    [self.form rememberFields];
    __weak BLDOverlayController *weakSelf = self;
    (void)animated;
    [navigation dismissViewControllerAnimated:NO completion:^{
        weakSelf.closing=NO;
        if (weakSelf.navigation == navigation) {
            weakSelf.navigation = nil; weakSelf.form = nil; [weakSelf refresh];
        }
    }];
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (presentationController.presentedViewController != self.navigation) return;
    [self.form rememberFields];
    self.closing=NO;self.navigation = nil; self.form = nil;
    [self refresh];
}
@end

void BLDInstallDebugUI(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static BLDOverlayController *controller;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ controller = [[BLDOverlayController alloc] init]; });
        [controller refresh];
    });
}
