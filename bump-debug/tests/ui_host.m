#import <UIKit/UIKit.h>
#import "../BLDState.h"
#import "../BLDLibrary.h"
#import "../BLDReplay.h"
#import "../BLDOnboarding.h"
#import <math.h>
#import <stdlib.h>
#import <objc/runtime.h>

static BOOL enabled;
static BOOL nativeReady;
NSUInteger BLDInstalledHookCount(void){return enabled?2:0;}
BOOL BLDInitializeNativeStartup(void){return YES;}
// The UIKit host substitutes state APIs; the native hook harness exercises the
// real host-identity validator with the exact reported SideStore identifier.
BOOL BLDIsSupportedBundleInfo(NSDictionary *info){(void)info;return YES;}
NSString *BLDGroupResolutionStatus(void){return @"appGroup native=0 private=0 missing=0";}
BOOL BLDResumeSavedSession(NSError **error){(void)error;return NO;}
BOOL BLDNativeUIReady(void){return nativeReady;}
void BLDSetNativeUIReady(BOOL ready){nativeReady=ready;}
void BLDPrepareDeferredRestore(void){nativeReady=NO;}
static UIView *nativeAgeContainer;
static NSUInteger nativeDisappearances;
static BOOL backgroundPreference=YES;
static BOOL resumePreference=YES;
BOOL BLDResumeEnabled(void){return resumePreference;}
void BLDSetResumeEnabled(BOOL value){resumePreference=value;}
void BLDCheckpointSession(void){}
BOOL BLDRestoreSession(NSError **error){(void)error;return NO;}
void BLDSetBackgroundEnabled(BOOL value){backgroundPreference=value;}
BOOL BLDBackgroundEnabled(void){return backgroundPreference;}
@interface UIViewController (BLDTestLibraryActions)
- (void)saveRouteNamed:(NSString *)name;
- (void)loadRecord:(NSDictionary *)item;
- (void)importURL:(NSURL *)url;
- (void)applyImport:(NSDictionary *)item sourceName:(NSString *)name;
- (void)start;
- (NSDictionary *)activeTimeline;
@end
static NSUInteger starts, stops, checks;
static NSArray *lastPoints,*lastOffsets;
static double lastSpeed,lastAccuracy;
static UIWindow *hostWindow;
static UIViewController *hostRoot;
static BOOL scheduled;
static UITextField *nativeAge;
static UIButton *nativeContinue;
static NSUInteger nativeEnds,nativeContinues;
@interface BLDTouchFixture : NSObject
@property(nonatomic,strong) UIView *view;
@end
@implementation BLDTouchFixture
@end

BOOL BLDStart(NSArray<NSArray<NSNumber *> *> *points, double speed, double accuracy, NSError **error) {
    (void)error;
    if (!points.count || speed < 0 || accuracy <= 0) return NO;
    lastPoints=points;lastSpeed=speed;lastAccuracy=accuracy;
    enabled = YES; starts++; return YES;
}
BOOL BLDStartTimed(NSArray *points,NSArray *offsets,double accuracy,NSError **error){lastOffsets=offsets;return BLDStart(points,0,accuracy,error);}
void BLDStop(void) { enabled = NO; stops++; }
BOOL BLDIsEnabled(void) { return enabled; }
BOOL BLDIsPaused(void) { return NO; }
void BLDPause(void) { enabled = NO; }
NSString *BLDPerformanceStatus(void) { return @"fixture diagnostics"; }
void BLDCollectResourceSample(void) {}
void BLDRecordLifecycle(NSString *event, BOOL background) { (void)event; (void)background; }
NSString *BLDStatusText(void) { return enabled ? @"UI fixture: input ON" : @"UI fixture: input OFF"; }

static void result(NSString *status, NSString *detail) {
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"status":status,@"detail":detail,@"checks":@(checks),@"real_location_calls":@0,@"app_binary_executed":@NO} options:NSJSONWritingPrettyPrinted error:NULL];
    [data writeToFile:[dir stringByAppendingPathComponent:@"ui-tests.json"] atomically:YES];
    if(hostWindow){
        UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc] initWithBounds:hostWindow.bounds];
        NSData *png=[renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context){(void)context;[hostWindow drawViewHierarchyInRect:hostWindow.bounds afterScreenUpdates:NO];}];
        [png writeToFile:[dir stringByAppendingPathComponent:@"ui-in-app.png"] atomically:YES];
    }
}
static void check(BOOL value, NSString *detail) {
    checks++;
    if (!value) { result(@"failed",detail); exit(1); }
}
static UIView *find(UIView *root, BOOL (^predicate)(UIView *)) {
    if (predicate(root)) return root;
    for (UIView *child in root.subviews) { UIView *found = find(child,predicate); if (found) return found; }
    return nil;
}
static UIButton *button(NSString *title, NSString *identifier) {
    return (UIButton *)find(hostWindow, ^BOOL(UIView *view) {
        if (![view isKindOfClass:UIButton.class]) return NO;
        UIButton *button = (UIButton *)view;
        return (identifier && [button.accessibilityIdentifier isEqualToString:identifier]) ||
            (title && [[button titleForState:UIControlStateNormal] isEqualToString:title]);
    });
}
static void after(double delay, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),block);
}
static void checkHost(void) {
    check(hostWindow.isKeyWindow,@"application keeps key window");
    check(hostWindow.rootViewController == hostRoot,@"application root controller is unchanged");
    check(hostWindow.windowLevel == UIWindowLevelNormal,@"application window level is unchanged");
    check([hostRoot.view.backgroundColor isEqual:UIColor.whiteColor],@"original visible content is unchanged");
}
static UIBarButtonItem *toolbarItem(UIView *input,NSString *title) {
    UIView *accessory = input.inputAccessoryView;
    check([accessory isKindOfClass:UIToolbar.class],@"every editor has a keyboard toolbar");
    for (UIBarButtonItem *item in ((UIToolbar *)accessory).items) if ([item.title isEqualToString:title]) return item;
    return nil;
}
static void useItem(UIBarButtonItem *item) {
    check(item != nil && item.enabled,@"keyboard toolbar action is available");
    [UIApplication.sharedApplication sendAction:item.action to:item.target from:item forEvent:nil];
}
static void waitFor(BOOL (^condition)(void),NSUInteger tries,dispatch_block_t completion) {
    if(condition()){completion();return;}
    check(tries>0,@"asynchronous UI action finishes within deadline");
    after(0.1,^{waitFor(condition,tries-1,completion);});
}
static void hiddenUIChecks(dispatch_block_t completion){
    [hostWindow endEditing:YES];[button(nil,@"bld.openControls") sendActionsForControlEvents:UIControlEventTouchUpInside];
    after(0.7,^{
        UINavigationController *nav=(UINavigationController *)hostRoot.presentedViewController;check([nav isKindOfClass:UINavigationController.class],@"settings reopen for hide test");
        UIViewController *form=nav.topViewController;UISwitch *visible=(UISwitch *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqual:@"bld.controlsVisible"];});
        enabled=YES;visible.on=NO;[visible sendActionsForControlEvents:UIControlEventValueChanged];
        UIBarButtonItem *done=form.navigationItem.rightBarButtonItem;[UIApplication.sharedApplication sendAction:done.action to:done.target from:done forEvent:nil];
        waitFor(^BOOL{return hostRoot.presentedViewController==nil;},200,^{
            check(button(nil,@"bld.openControls").hidden && enabled,@"hiding overlay leaves active injection untouched");
            UIAccessibilityCustomAction *entry=nil;for(UIAccessibilityCustomAction *a in hostRoot.view.accessibilityCustomActions)if([a.name isEqual:@"位置設定を開く"])entry=a;
            check(entry && entry.actionHandler && entry.actionHandler(entry),@"hidden nonvisual settings entry can reopen controls");
            after(0.7,^{
                UINavigationController *restored=(UINavigationController *)hostRoot.presentedViewController;check([restored isKindOfClass:UINavigationController.class],@"hidden controls have a usable recovery path");
                UISwitch *restoredVisible=(UISwitch *)find(restored.topViewController.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqual:@"bld.controlsVisible"];});check(restoredVisible && !restoredVisible.on,@"hidden preference survives panel reopening");
                restoredVisible.on=YES;[restoredVisible sendActionsForControlEvents:UIControlEventValueChanged];enabled=NO;
                UIBarButtonItem *close=restored.topViewController.navigationItem.rightBarButtonItem;[UIApplication.sharedApplication sendAction:close.action to:close.target from:close forEvent:nil];
                waitFor(^BOOL{return hostRoot.presentedViewController==nil;},200,^{checkHost();completion();});
            });
        });
    });
}
static void timedUIChecks(UIViewController *form,UITextView *coordinates,NSDictionary *saved,dispatch_block_t completion){
    NSError *error=nil;NSData *data=[NSData dataWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"timed-route" withExtension:@"gpx"]];
    NSArray *items=BLDImportCandidates(data,@"gpx",&error);check(items.count==1,@"synthetic timed GPX imports");
    [form applyImport:items[0] sourceName:@"Timed fixture"];
    UISegmentedControl *mode=(UISegmentedControl *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqual:@"bld.playbackMode"];});
    UILabel *summary=(UILabel *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqual:@"bld.routeSummary"];});
    check(mode.selectedSegmentIndex==1 && !enabled && starts==0,@"timed GPX selects recorded time without auto-start");
    check([summary.text containsString:@"06:00:00"] && [summary.text containsString:@"11か所"],@"duration distance and dwell summary visible");
    check(BLDParseCoordinates(coordinates.text,10000,NULL).count==1024,@"UI retains more than256 timed points");
    [form saveRouteNamed:@"Timed fixture"];
    NSDictionary *timed=[BLDLibrary.sharedLibrary snapshot][@"routes"][0];
    check([timed[@"timeline"][@"offsets"] count]==1024,@"UI saves all timing offsets");
    [form loadRecord:timed];check([form activeTimeline]!=nil && mode.selectedSegmentIndex==1,@"saved route restores timing mode");
    [form start];check(enabled && starts==1 && lastPoints.count==1024 && lastOffsets.count==1024 && lastSpeed==0,@"start dispatches recorded offsets instead of manual speed");
    check([BLDLibrary.sharedLibrary snapshot][@"history"][0][@"timeline"]!=nil,@"start history retains timing");
    BLDStop();enabled=NO;starts=0;stops=0;lastOffsets=nil;
    coordinates.text=[coordinates.text stringByAppendingString:@"\n50,11"];
    check([form activeTimeline]==nil,@"coordinate edits cannot reuse stale timing");
    [form loadRecord:timed];
    [button(nil,@"bld.showStays") sendActionsForControlEvents:UIControlEventTouchUpInside];
    after(0.6,^{
        UITableViewController *list=(UITableViewController *)form.navigationController.topViewController;
        check([list isKindOfClass:UITableViewController.class] && [list.tableView numberOfRowsInSection:0]==11,@"dwell list shows11 stops");
        UITableViewCell *cell=[list.tableView.dataSource tableView:list.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
        check([cell.textLabel.text isEqual:@"Fixture stop 1"] && [cell.detailTextLabel.text containsString:@"00:35:00"],@"dwell list includes matched name recorded duration and distance");
        UINavigationController *nav=form.navigationController;
        [nav popViewControllerAnimated:NO];
        waitFor(^BOOL{return nav.topViewController==form && form.view.window!=nil && form.transitionCoordinator==nil && nav.transitionCoordinator==nil;},200,^{
            [form loadRecord:saved];check(mode.selectedSegmentIndex==0,@"ordinary saved route restores manual mode");
            NSDictionary *history=[BLDLibrary.sharedLibrary snapshot][@"history"][0];
            check([BLDLibrary.sharedLibrary removeFrom:@"history" identifier:history[@"id"] error:NULL],@"timed fixture history cleanup");
            check([BLDLibrary.sharedLibrary removeFrom:@"routes" identifier:timed[@"id"] error:NULL],@"timed fixture route cleanup");
            // A nonanimated navigation pop still commits its responder hierarchy
            // on the next UI turn. Do not start the keyboard test inside it.
            after(0.5,completion);
        });
    });
}
static void libraryChecks(UIViewController *form,dispatch_block_t completion) {
    UITextView *coordinates=(UITextView *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqualToString:@"bld.coordinates"];});
    NSString *initial=coordinates.text;
    for(NSString *identifier in @[@"bld.saveRoute",@"bld.savePlace",@"bld.openLibrary",@"bld.importFile"])check(button(nil,identifier)!=nil,@"save/library/import controls exist");
    UISwitch *background=(UISwitch *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqualToString:@"bld.backgroundEnabled"];});
    check(background && background.on,@"background continuation has a visible default-on preference");
    background.on=NO;[background sendActionsForControlEvents:UIControlEventValueChanged];
    check(!BLDBackgroundEnabled() && ![[BLDLibrary.sharedLibrary snapshot][@"draft"][@"background"] boolValue],@"background preference changes and persists");
    background.on=YES;[background sendActionsForControlEvents:UIControlEventValueChanged];
    [form saveRouteNamed:@"Fixture route"];
    NSDictionary *saved=[BLDLibrary.sharedLibrary snapshot][@"routes"][0];
    check([saved[@"name"] isEqual:@"Fixture route"] && !enabled && starts==0,@"saving route persists without starting injection");
    [button(nil,@"bld.openLibrary") sendActionsForControlEvents:UIControlEventTouchUpInside];
    waitFor(^BOOL{
        UINavigationController *nav=form.navigationController;
        return nav.topViewController!=form && nav.topViewController.viewIfLoaded.window!=nil && nav.transitionCoordinator==nil;
    },200,^{
        UINavigationController *nav=form.navigationController;
        UITableViewController *list=(UITableViewController *)nav.topViewController;
        check([list isKindOfClass:UITableViewController.class] && [list.tableView numberOfRowsInSection:0]==1,@"saved routes appear in a browsable list");
        [list.tableView.delegate tableView:list.tableView didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
        waitFor(^BOOL{return nav.topViewController==form && form.viewIfLoaded.window!=nil && nav.transitionCoordinator==nil;},200,^{
            check(nav.topViewController==form && !enabled && starts==0,@"selecting saved route returns to form without starting");
            [button(nil,@"bld.savePlace") sendActionsForControlEvents:UIControlEventTouchUpInside];
            after(0.5,^{
                UIAlertController *name=(UIAlertController *)form.presentedViewController;
                check([name isKindOfClass:UIAlertController.class] && name.textFields.count==1 && [name.title isEqual:@"地点"],@"save-place control requests a name");
                [name dismissViewControllerAnimated:NO completion:^{
                    waitFor(^BOOL{return form.presentedViewController==nil && form.transitionCoordinator==nil && form.navigationController.transitionCoordinator==nil && !form.isBeingDismissed && !form.isBeingPresented;},200,^{
                    UIButton *import=(UIButton *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqualToString:@"bld.importFile"];});
                    check(import && import.enabled && form.view.window!=nil,@"import control is attached after naming alert closes");
                    [import sendActionsForControlEvents:UIControlEventTouchUpInside];
                    waitFor(^BOOL{
                        UIViewController *shown=form.presentedViewController?:form.navigationController.presentedViewController;
                        return [shown isKindOfClass:UIDocumentPickerViewController.class] && !shown.isBeingPresented && shown.transitionCoordinator==nil && shown.view.window!=nil;
                    },200,^{
                        UIViewController *picker=form.presentedViewController?:form.navigationController.presentedViewController;
                        check([picker isKindOfClass:UIDocumentPickerViewController.class],[NSString stringWithFormat:@"file import opens system picker; actual=%@ nav=%@",NSStringFromClass(form.presentedViewController.class),NSStringFromClass(form.navigationController.presentedViewController.class)]);
                        [picker dismissViewControllerAnimated:NO completion:^{
                            NSURL *url=[[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"fixture-import.txt"];
                            [@"48.868293,2.301152\n48.869000,2.302000" writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                            [form importURL:url];
                            waitFor(^BOOL{return [coordinates.text hasPrefix:@"48.868293"];},50,^{
                                NSArray *imported=BLDParseCoordinates(coordinates.text,256,NULL);
                                check(imported.count==2 && !enabled && starts==0,@"file import loads all points without starting injection");
                                [form loadRecord:saved];
                                check([BLDParseCoordinates(coordinates.text,256,NULL)[0][0] doubleValue]==35.681236,@"saved route can replace imported draft");
                                timedUIChecks(form,coordinates,saved,^{
                                    coordinates.text=initial;
                                    [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
                                    completion();
                                });
                            });
                        }];
                    });
                    });
                }];
            });
        });
    });
}
static void openDebugChecks(void) {
    UIButton *open = button(nil,@"bld.openControls");
    NSUInteger disappearances=nativeDisappearances;
    [open sendActionsForControlEvents:UIControlEventTouchUpInside];
    after(0.8, ^{
        checkHost();
        check(nativeDisappearances==disappearances,@"debug panel does not trigger native disappearance and age resubmission");
        UINavigationController *nav = (UINavigationController *)hostRoot.presentedViewController;
        check([nav isKindOfClass:UINavigationController.class],@"controls present from original app controller");
        check(nav.modalPresentationStyle==UIModalPresentationOverFullScreen,@"debug panel uses no dimmed iPad sheet");
        UIViewController *form = nav.topViewController;
        check([form.title isEqualToString:@"位置情報テスト"],@"location controls are visible");
        UIButton *toggle=button(nil,@"bld.toggleDiagnostics");
        UIButton *copy=button(nil,@"bld.copyScreenDiagnostics");
        check(toggle && copy.hidden,@"technical diagnostics start collapsed");
        [toggle sendActionsForControlEvents:UIControlEventTouchUpInside];
        check(!copy.hidden,@"diagnostics can be expanded");
        [copy sendActionsForControlEvents:UIControlEventTouchUpInside];
        check([UIPasteboard.generalPasteboard.string containsString:@"existing-app-window/v13-onboarding"],@"diagnostic copy identifies startup revision");
        check([UIPasteboard.generalPasteboard.string containsString:@"hostBundle="],@"diagnostic copy includes the actual signed bundle identity");
        NSString *diagnostics=UIPasteboard.generalPasteboard.string;
        check([diagnostics containsString:@"appGroup native="] && [diagnostics containsString:@"keychainProbe skipped"],@"diagnostics report container counts and skip keychain probing for unrelated bundle IDs");
        check([diagnostics containsString:@"BEFORE POSITION PANEL"] && [diagnostics containsString:@"CURRENT SCREEN"],@"diagnostics separate native pre-panel state from debug presentation");
        check([diagnostics containsString:@"owner=debug"] && [diagnostics containsString:@"owner=native"] && [diagnostics containsString:@"installedHooks="],@"diagnostics label debug controllers and startup hook state");
        [toggle sendActionsForControlEvents:UIControlEventTouchUpInside];
        UITextView *coordinates=(UITextView *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqualToString:@"bld.coordinates"];});
        UITextField *speed=(UITextField *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqualToString:@"bld.speed"];});
        UITextField *accuracy=(UITextField *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqualToString:@"bld.accuracy"];});
        check(coordinates && speed && accuracy,@"all input fields are accessible");
        NSString *originalCoordinates=coordinates.text;
        UISwitch *visible=(UISwitch *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqual:@"bld.controlsVisible"];});
        UIButton *resume=(UIButton *)find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqual:@"bld.resumeSaved"];});
        check(visible && resume,@"visibility and explicit saved-resume controls are exposed");
        visible.on=NO;[visible sendActionsForControlEvents:UIControlEventValueChanged];
        check(![NSUserDefaults.standardUserDefaults boolForKey:@"bld.controlsVisible"],@"overlay visibility preference persists");
        UILongPressGestureRecognizer *entry=nil;for(UIGestureRecognizer *g in hostWindow.gestureRecognizers)if([g isKindOfClass:UILongPressGestureRecognizer.class] && ((UILongPressGestureRecognizer *)g).numberOfTouchesRequired==2)entry=(id)g;
        check(entry && !entry.cancelsTouchesInView,@"two-finger hidden settings entry is attached without cancelling app touches");
        visible.on=YES;[visible sendActionsForControlEvents:UIControlEventValueChanged];
        check(find(form.view,^BOOL(UIView *v){return [v.accessibilityIdentifier isEqual:@"bld.autoResume"]; }) != nil,@"automatic recovery has a visible preference");
        libraryChecks(form, ^{
        [coordinates becomeFirstResponder];
        after(0.8, ^{
            check(coordinates.isFirstResponder,@"coordinate editor accepts focus");
            check(coordinates.inputAccessoryView.window != nil,@"keyboard close toolbar is attached to a visible keyboard");
            useItem(toolbarItem(coordinates,@"キーボードを閉じる"));
            check(!coordinates.isFirstResponder,@"coordinate keyboard dismisses without closing form");
            check([coordinates.text isEqualToString:originalCoordinates],@"keyboard dismissal preserves coordinate text");
            [coordinates becomeFirstResponder];
            useItem(toolbarItem(coordinates,@"次へ"));
            check(speed.isFirstResponder,@"next moves from coordinates to speed");
            useItem(toolbarItem(speed,@"次へ"));
            check(accuracy.isFirstResponder,@"next moves to accuracy");
            check(!toolbarItem(accuracy,@"次へ").enabled,@"next is disabled at final field");
            useItem(toolbarItem(accuracy,@"前へ"));
            check(speed.isFirstResponder,@"previous returns to speed");
            useItem(toolbarItem(speed,@"キーボードを閉じる"));
            check(!speed.isFirstResponder,@"numeric keyboard has a working dismiss action");
            [accuracy becomeFirstResponder];
            useItem(toolbarItem(accuracy,@"キーボードを閉じる"));
            check(!accuracy.isFirstResponder,@"accuracy numeric keyboard dismisses");
            UIScrollView *scroll=(UIScrollView *)find(form.view,^BOOL(UIView *v){return [v isKindOfClass:UIScrollView.class] && ![v isKindOfClass:UITextView.class];});
            UITapGestureRecognizer *blank=nil;
            for (UIGestureRecognizer *g in scroll.gestureRecognizers) if ([g isKindOfClass:UITapGestureRecognizer.class] && g.delegate==(id)form) blank=(UITapGestureRecognizer *)g;
            check(blank && !blank.cancelsTouchesInView,@"blank-area dismiss gesture does not cancel controls");
            BLDTouchFixture *touch=[BLDTouchFixture new];touch.view=speed;
            check(![blank.delegate gestureRecognizer:blank shouldReceiveTouch:(UITouch *)(id)touch],@"editing field taps are preserved");
            touch.view=button(nil,@"bld.startFeed");
            check(![blank.delegate gestureRecognizer:blank shouldReceiveTouch:(UITouch *)(id)touch],@"action button taps are preserved");
            touch.view=[UILabel new];
            check([blank.delegate gestureRecognizer:blank shouldReceiveTouch:(UITouch *)(id)touch],@"blank content permits keyboard dismissal");
            check(scroll.keyboardDismissMode==UIScrollViewKeyboardDismissModeInteractive,@"dragging can dismiss the keyboard interactively");
            [speed becomeFirstResponder];speed.text=@"invalid";
            UIButton *start=button(nil,@"bld.startFeed");
            [start sendActionsForControlEvents:UIControlEventTouchUpInside];
            check(!speed.isFirstResponder && !enabled && starts==0,@"invalid input dismisses keyboard and does not start feed");
            UIViewController *alert=form.presentedViewController;
            check([alert isKindOfClass:UIAlertController.class],@"validation message remains accessible");
            [alert dismissViewControllerAnimated:NO completion:^{
                speed.text=@"1.4";
                [coordinates becomeFirstResponder];
                after(0.7, ^{
                    [form.view layoutIfNeeded];
                    CGRect frame=[start convertRect:start.bounds toView:form.view];
                    check(CGRectGetMaxY(frame)<=CGRectGetMinY(form.view.keyboardLayoutGuide.layoutFrame)+1,@"start action stays above keyboard");
                    [start sendActionsForControlEvents:UIControlEventTouchUpInside];
                    check(enabled && starts==1 && !coordinates.isFirstResponder,@"start works while keyboard is open and dismisses it");
                    check([[BLDLibrary.sharedLibrary snapshot][@"history"] count]==1,@"successful start saves exactly one history entry");
                    check(lastPoints.count==1 && fabs([lastPoints[0][0] doubleValue]-35.681236)<0.000001 && fabs([lastPoints[0][1] doubleValue]-139.767125)<0.000001,@"coordinate data reaches feed unchanged");
                    check(fabs(lastSpeed-1.4)<0.001 && fabs(lastAccuracy-5)<0.001,@"numeric data reaches feed unchanged");
                    [accuracy becomeFirstResponder];
                    UIButton *stop=button(nil,@"bld.stopFeed");
                    [stop sendActionsForControlEvents:UIControlEventTouchUpInside];
                    check(!enabled && stops==1 && !accuracy.isFirstResponder,@"stop works without manually hiding keyboard first");
                    [coordinates becomeFirstResponder];
                    UIBarButtonItem *done=form.navigationItem.rightBarButtonItem;
                    [UIApplication.sharedApplication sendAction:done.action to:done.target from:done forEvent:nil];
                    after(0.8, ^{
                        checkHost();
                        check(!coordinates.isFirstResponder && hostRoot.presentedViewController==nil,@"closing form ends editing and restores app content");
                        check(button(nil,@"bld.openControls") && !button(nil,@"bld.openControls").hidden,@"debug button returns after dismissal");
                        // Leave a native number pad open for the regression screenshot.
                        nativeAge.text=@"2";
                        [hostRoot.view addSubview:nativeAgeContainer];
                        [nativeAge becomeFirstResponder];
                        after(0.8, ^{
                            check(!button(nil,@"bld.dismissAppKeyboard").hidden,@"native keyboard close control returns outside settings");
                            hiddenUIChecks(^{result(@"passed",@"explicit native age confirmation, navigation diagnostics, saved replay and original window verified");});
                        });
                    });
                });
            }];
        });
        });
    });
}
static NSUInteger manualAgeCommits, nativeAgeEdits;
static NSString *lastConfirmedAge;
@interface BLDEndEditingRemovesField : NSObject <UITextFieldDelegate>
@property(nonatomic) BOOL removed;
@end
@implementation BLDEndEditingRemovesField
- (void)textFieldDidEndEditing:(UITextField *)field{self.removed=YES;[field removeFromSuperview];}
@end
static void fixtureNativeAgeTap(id view,SEL selector) {
    (void)selector;
    UITextField *field=(UITextField *)find(view,^BOOL(UIView *v){return [v isKindOfClass:UITextField.class];});
    manualAgeCommits++;lastConfirmedAge=[field.text copy];
}
static void fixtureNativeAgeEdit(id view,SEL selector){(void)view;(void)selector;nativeAgeEdits++;}
static void checkAfterAgeDestinations(UINavigationController *navigation, dispatch_block_t completion) {
    Class nextClass=objc_allocateClassPair(UIViewController.class,"OnboardingLib.NextStepViewController",0);
    objc_registerClassPair(nextClass);
    UIViewController *next=[nextClass new];
    UILabel *prompt=[[UILabel alloc] initWithFrame:CGRectMake(20,100,250,80)];
    prompt.text=@"Next onboarding step";
    [next.view addSubview:prompt];
    [navigation setViewControllers:@[next] animated:NO];
    waitFor(^BOOL{return next.viewIfLoaded.window==hostWindow;},100,^{
        after(1.5,^{
            check(navigation.topViewController==next && prompt.window==hostWindow,@"native progression after age keeps the next screen attached");
            check(button(nil,@"bld.confirmNativeAge")==nil,@"the age helper is gone on the next onboarding screen");
            check(!BLDNativeUIReady(),@"the next onboarding screen keeps replay pending");

            UIViewController *destination=[UIViewController new];
            UILabel *destinationContent=[[UILabel alloc] initWithFrame:CGRectMake(20,100,250,80)];
            destinationContent.text=@"Post-onboarding native content";
            [destination.view addSubview:destinationContent];
            [navigation setViewControllers:@[destination] animated:NO];
            waitFor(^BOOL{return BLDNativeUIReady();},100,^{
                check(navigation.topViewController==destination && destinationContent.window==hostWindow,@"native post-onboarding content is visible before replay is ready");
                check(button(nil,@"bld.confirmNativeAge")==nil,@"the age helper stays absent on the post-onboarding screen");
                [navigation willMoveToParentViewController:nil];
                [navigation.view removeFromSuperview];
                [navigation removeFromParentViewController];
                checkHost();
                completion();
            });
        });
    });
}
static void ageContinuationChecks(dispatch_block_t completion) {
    check(button(nil,@"bld.confirmNativeAge")==nil,@"age assistance is absent from unrelated controllers");
    Class ageClass=objc_getClass("_TtC13OnboardingAPI7AgeView");
    class_addMethod(ageClass,NSSelectorFromString(@"tapButton"),(IMP)fixtureNativeAgeTap,"v@:");
    class_addMethod(ageClass,NSSelectorFromString(@"textFieldDidChange"),(IMP)fixtureNativeAgeEdit,"v@:");
    Class controllerClass=objc_allocateClassPair(UIViewController.class,"OnboardingLib.AgeViewController",0);objc_registerClassPair(controllerClass);
    Class navigationClass=objc_allocateClassPair(UINavigationController.class,"NavigationInternal.TopViewControllerForwarderNavigationController",0);objc_registerClassPair(navigationClass);
    Class introClass=objc_allocateClassPair(UIViewController.class,"OnboardingLib.IntroVideoViewController",0);objc_registerClassPair(introClass);
    UIViewController *intro=[introClass new];
    UILabel *introContent=[[UILabel alloc] initWithFrame:CGRectMake(20,100,250,80)];
    introContent.text=@"Native intro";[intro.view addSubview:introContent];
    UIViewController *controller=[controllerClass new];
    UIView *age=[[ageClass alloc] initWithFrame:hostRoot.view.bounds];age.backgroundColor=UIColor.whiteColor;
    UITextField *field=[[UITextField alloc] initWithFrame:CGRectMake(100,180,150,70)];field.keyboardType=UIKeyboardTypeNumberPad;field.text=@"19";[age addSubview:field];
    controller.view=age;
    UINavigationController *navigation=[[navigationClass alloc] initWithRootViewController:intro];
    [hostRoot addChildViewController:navigation];navigation.view.frame=hostRoot.view.bounds;[hostRoot.view addSubview:navigation.view];[navigation didMoveToParentViewController:hostRoot];
    BLDRefreshOnboardingControls(hostWindow,NO);
    after(1.2,^{
        check(!BLDNativeUIReady(),@"native intro controller blocks replay readiness even with ordinary UIKit views");
        [navigation setViewControllers:@[controller] animated:NO];
        waitFor(^BOOL{return navigation.topViewController==controller && field.window==hostWindow;},100,^{
        BLDRefreshOnboardingControls(hostWindow,NO);
        UIButton *confirm=button(nil,@"bld.confirmNativeAge");
        check(confirm && confirm.enabled && !confirm.hidden,@"only the exact attached native age screen gets a confirmation control");
        check(manualAgeCommits==0 && [field.text isEqual:@"19"],@"refresh never submits or alters native age input");
        [controller.view layoutIfNeeded];CGRect frame=[confirm convertRect:confirm.bounds toView:controller.view];
        check(CGRectContainsRect(UIEdgeInsetsInsetRect(controller.view.bounds,controller.view.safeAreaInsets),frame),@"age action stays within the app's local compatibility surface");
        check(!BLDNativeUIReady(),@"native age screen is still onboarding");
        SEL editSelector=NSSelectorFromString(@"textFieldDidChange");
        void (*edit)(id,SEL)=(void *)class_getMethodImplementation(ageClass,editSelector);
        edit(age,editSelector);
        [confirm sendActionsForControlEvents:UIControlEventTouchUpInside];
        check(nativeAgeEdits==1 && manualAgeCommits==0,@"native two-digit event blocks a duplicate confirmation before the next refresh");
        BLDRefreshOnboardingControls(hostWindow,NO);
        check(!confirm.enabled,@"duplicate confirmation stays disabled after the next refresh");
        field.text=@"invalid";
        edit(age,editSelector);
        BLDRefreshOnboardingControls(hostWindow,NO);
        check(!confirm.enabled,@"invalid input cannot be submitted");
        field.text=@"9";
        edit(age,editSelector);
        BLDRefreshOnboardingControls(hostWindow,NO);
        [field becomeFirstResponder];[confirm sendActionsForControlEvents:UIControlEventTouchUpInside];
        check(manualAgeCommits==1 && [lastConfirmedAge isEqual:@"9"] && !field.isFirstResponder,@"explicit confirmation invokes the original native action with untouched input and closes the keyboard");
        [confirm sendActionsForControlEvents:UIControlEventTouchUpInside];
        check(manualAgeCommits==1,@"rapid duplicate confirmation is suppressed");
        check(nativeAgeEdits==3,@"passive age observer forwards each native edit exactly once");
        NSString *trace=[BLDOnboardingDiagnostics() componentsJoinedByString:@"\n"];
        BOOL safeTrace=YES;
        for(NSString *event in BLDOnboardingDiagnostics())if([event containsString:@" age."] &&
            [event rangeOfString:@"^t=[0-9.]+ age\\.(manual|edit) (length=[0-9]+|returned|cancelled)$" options:NSRegularExpressionSearch].location==NSNotFound)safeTrace=NO;
        check([trace containsString:@"age.manual length=1"] && safeTrace,@"age diagnostics contain counts without the entered age");
        check([trace containsString:@" launch"] && [trace containsString:@"ageSubmissionStarted=1"],@"diagnostics distinguish a launch and an attempted native age submission");
        BLDRefreshOnboardingControls(hostWindow,YES);
        check(confirm.superview==nil,@"age action leaves the hierarchy while the settings panel is presented");
        BLDRefreshOnboardingControls(hostWindow,NO);
        check(!confirm.enabled,@"closing the panel keeps the original age submission state");
        field.text=@"2";
        edit(age,editSelector);
        BLDRefreshOnboardingControls(hostWindow,NO);
        check(confirm.enabled,@"a new native input edit permits an explicit confirmation");
        BLDEndEditingRemovesField *delegate=[BLDEndEditingRemovesField new];field.delegate=delegate;
        [field becomeFirstResponder];[confirm sendActionsForControlEvents:UIControlEventTouchUpInside];
        check(delegate.removed && manualAgeCommits==1,@"editing-end teardown cannot invoke a stale native action");
        [navigation setViewControllers:@[] animated:NO];
        BLDRefreshOnboardingControls(hostWindow,NO);
        check(button(nil,@"bld.confirmNativeAge")==nil,@"empty native navigation does not retain a stale age action during teardown");
        NSString *navigationTrace=[BLDOnboardingDiagnostics() componentsJoinedByString:@"\n"];
        check([navigationTrace containsString:@"nav.set count=0"],@"native empty-stack transition is recorded without changing it");
        after(1.2,^{
            check(!BLDHasNativeContent(hostWindow) && !BLDNativeUIReady(),@"settled empty native stack has no ready content and keeps replay pending");
            NSString *startupTrace=[BLDOnboardingDiagnostics() componentsJoinedByString:@"\n"];
            check([startupTrace containsString:@"startup content=0 onboarding=0"],@"empty startup is recorded even when no native navigation callback arrives");
            UILabel *content=[[UILabel alloc] initWithFrame:CGRectMake(20,100,250,80)];content.text=@"Direct native content";[navigation.view addSubview:content];
            check(!BLDHasNativeContent(hostWindow),@"Bump's empty forwarding navigation stays unready even with an attached placeholder");
            [content removeFromSuperview];
            checkAfterAgeDestinations(navigation,completion);
        });
        });
    });
}
static void nativeAutoDismissChecks(void) {
    nativeAge.text=@"20";[nativeAge becomeFirstResponder];
    [NSNotificationCenter.defaultCenter postNotificationName:UITextFieldTextDidChangeNotification object:nativeAge];
    NSUInteger ends=nativeEnds,submits=nativeContinues;
    after(1.1,^{
        check(nativeAge.isFirstResponder && nativeEnds==ends,@"injection UI does not autonomously end native age editing");
        check(nativeContinues==submits,@"injection UI never submits or navigates native onboarding");
        check(!BLDNativeUIReady(),@"native age screen keeps replay in a safe pending state");
        [hostWindow endEditing:YES];[nativeAgeContainer removeFromSuperview];
        waitFor(^BOOL{return BLDNativeUIReady();},200,^{check(BLDNativeUIReady(),@"replay becomes ready only after native onboarding leaves the hierarchy");ageContinuationChecks(^{openDebugChecks();});});
    });
}
static void runChecks(void) {
    checkHost();
    NSUInteger visible=0;
    for (UIWindow *window in hostWindow.windowScene.windows) if (!window.hidden && window.alpha>0 && window.rootViewController) visible++;
    check(visible==1,@"debug controls create no extra application window");
    check(button(nil,@"bld.openControls").window==hostWindow,@"controls attach to original app window");
    UIButton *floating=button(nil,@"bld.openControls");
    check(CGRectGetMinY(floating.frame)>=hostWindow.safeAreaInsets.top+88,@"default debug button leaves native top navigation clear");
    CGFloat initialX=floating.center.x;
    NSArray<UIAccessibilityCustomAction *> *moves=floating.accessibilityCustomActions;
    check(moves.count==2 && moves[0].actionHandler && moves[1].actionHandler,@"button movement is accessible without dragging");
    check(moves[0].actionHandler(moves[0]) && floating.center.x<initialX,@"floating controls can move away from native buttons");
    check(moves[1].actionHandler(moves[1]) && fabs(floating.center.x-initialX)<1,@"floating controls can return to the right");
    checkHost();
    check(nativeAge.inputAccessoryView==nil,@"native age input starts with unmodified number pad");
    // Keep this manual-close test incomplete so automatic age dismissal cannot
    // legitimately win the race while a cold simulator brings up its keyboard.
    nativeAge.text=@"2";
    [nativeAge becomeFirstResponder];
    waitFor(^BOOL{
        UIButton *dismiss=button(nil,@"bld.dismissAppKeyboard");
        return nativeAge.isFirstResponder && dismiss && !dismiss.hidden;
    },100,^{
        UIButton *dismiss=button(nil,@"bld.dismissAppKeyboard");
        check(nativeAge.isFirstResponder && dismiss && !dismiss.hidden,@"native age screen exposes an explicit keyboard close control");
        check(nativeAge.inputAccessoryView==nil && nativeAge.keyboardType==UIKeyboardTypeNumberPad,@"helper does not replace native keyboard or accessory");
        nativeAge.text=@"24";
        [NSNotificationCenter.defaultCenter postNotificationName:UITextFieldTextDidChangeNotification object:nativeAge];
        [dismiss sendActionsForControlEvents:UIControlEventTouchUpInside];
        after(0.5, ^{
            check(!nativeAge.isFirstResponder && nativeEnds>=1,@"native keyboard closes through original editing-end delegate");
            check([nativeAge.text isEqualToString:@"24"],@"native age value is preserved");
            check(nativeContinues==0,@"keyboard close does not bypass onboarding");
            check(dismiss.hidden,@"keyboard close control hides when no keyboard remains");
            [nativeContinue sendActionsForControlEvents:UIControlEventTouchUpInside];
            check(nativeContinues==1,@"original continue action remains usable after dismissal");
            nativeAutoDismissChecks();
        });
    });
}

@interface BLDTestRoot : UIViewController <UITextFieldDelegate>
@end
@implementation BLDTestRoot
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor=UIColor.whiteColor;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(20,220,340,160)];
    label.text=@"Original app content remains visible";label.textColor=UIColor.blackColor;label.backgroundColor=UIColor.systemTealColor;
    label.numberOfLines=0;label.textAlignment=NSTextAlignmentCenter;label.font=[UIFont boldSystemFontOfSize:28];
    label.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:label];
    nativeAge=[[UITextField alloc] initWithFrame:CGRectMake(20,110,140,70)];
    nativeAge.keyboardType=UIKeyboardTypeNumberPad;nativeAge.text=@"24";nativeAge.font=[UIFont systemFontOfSize:40];nativeAge.delegate=self;
    // Use the exact pinned runtime class name only inside this test host.
    Class ageClass=objc_allocateClassPair(UIView.class,"_TtC13OnboardingAPI7AgeView",0);
    objc_registerClassPair(ageClass);
    UIView *ageContainer=[[ageClass alloc] initWithFrame:self.view.bounds];nativeAgeContainer=ageContainer;
    ageContainer.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:ageContainer];
    [ageContainer addSubview:nativeAge];
    nativeContinue=[UIButton buttonWithType:UIButtonTypeSystem];
    [nativeContinue setTitle:@"Continue onboarding" forState:UIControlStateNormal];
    nativeContinue.translatesAutoresizingMaskIntoConstraints=NO;
    [nativeContinue addTarget:self action:@selector(continueOnboarding) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:nativeContinue];
    [NSLayoutConstraint activateConstraints:@[[nativeContinue.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],[nativeContinue.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],[nativeContinue.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-16],[nativeContinue.heightAnchor constraintEqualToConstant:48]]];
}
- (void)textFieldDidEndEditing:(UITextField *)textField { (void)textField;nativeEnds++; }
- (void)continueOnboarding { nativeContinues++; }
- (void)viewWillDisappear:(BOOL)animated {[super viewWillDisappear:animated];nativeDisappearances++;}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!scheduled) {
        scheduled=YES;
        after(2, ^{
            waitFor(^BOOL{
                UIButton *open=button(nil,@"bld.openControls");
                return open && open.window==hostWindow;
            },150,^{
                [hostWindow layoutIfNeeded];
                runChecks();
            });
        });
    }
}
@end
@interface BLDTestScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation BLDTestScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    (void)session; (void)options;
    self.window=[[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    hostRoot=[BLDTestRoot new]; self.window.rootViewController=hostRoot; hostWindow=self.window;
    [self.window makeKeyAndVisible];
}
@end
@interface BLDTestApp : UIResponder <UIApplicationDelegate>
@end
@implementation BLDTestApp
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)application; (void)options;
    // Exercise installation before the real app scene/root/window exists.
    BLDInstallDebugUI(); return YES;
}
- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    (void)application;(void)options;
    UISceneConfiguration *config=[[UISceneConfiguration alloc] initWithName:@"Tests" sessionRole:session.role];
    config.delegateClass=BLDTestScene.class; return config;
}
@end
int main(int argc,char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass(BLDTestApp.class)); }
}
