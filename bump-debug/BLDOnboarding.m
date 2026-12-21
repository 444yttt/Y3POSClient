#import "BLDOnboarding.h"
#import "BLDState.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#include <string.h>

static BOOL BLDNamed(id object, NSString *swiftName, NSString *runtimeName) {
    NSString *name=NSStringFromClass([object class]);
    return [name isEqualToString:swiftName] || [name isEqualToString:runtimeName];
}
static BOOL BLDAgeView(id view) {
    return BLDNamed(view,@"OnboardingAPI.AgeView",@"_TtC13OnboardingAPI7AgeView");
}
static BOOL BLDAgeController(id controller) {
    return BLDNamed(controller,@"OnboardingLib.AgeViewController",@"_TtC13OnboardingLib17AgeViewController");
}
static NSURL *BLDTraceURL(void) {
    NSURL *root=[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [[root URLByAppendingPathComponent:@"BumpLocationDebug" isDirectory:YES] URLByAppendingPathComponent:@"onboarding-trace.json"];
}
static NSMutableArray<NSString *> *BLDTrace(void) {
    static NSMutableArray *events;static dispatch_once_t once;
    dispatch_once(&once, ^{
        events=[NSMutableArray new];
        NSURL *url=BLDTraceURL();NSData *data=url?[NSData dataWithContentsOfURL:url]:nil;
        id saved=data.length && data.length<=32768 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if([saved isKindOfClass:NSArray.class])for(id entry in saved)
            if([entry isKindOfClass:NSString.class] && [entry length]<=1600 && events.count<16)[events addObject:entry];
    });return events;
}
static void BLDRecord(NSString *event) {
    if(event.length>1500)event=[event substringToIndex:1500];
    NSMutableArray *events=BLDTrace();
    @synchronized(events) {
        [events addObject:[NSString stringWithFormat:@"t=%.2f %@",NSProcessInfo.processInfo.systemUptime,event]];
        while(events.count>16)[events removeObjectAtIndex:0];
        // Keep observations out of native preferences and their change signals.
        NSData *data=[NSJSONSerialization dataWithJSONObject:events options:0 error:NULL];
        static dispatch_queue_t writer;static dispatch_once_t once;dispatch_once(&once,^{writer=dispatch_queue_create("bld.onboarding.trace",DISPATCH_QUEUE_SERIAL);});
        dispatch_async(writer,^{
            NSURL *url=BLDTraceURL();if(!url)return;
            [NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
            [data writeToURL:url options:NSDataWritingAtomic error:NULL];
        });
    }
}
static void BLDRecordLaunch(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ BLDRecord(@"launch"); });
}
static NSString *BLDCallers(void) {
    NSMutableArray *offsets=[NSMutableArray new];
    for(NSNumber *address in NSThread.callStackReturnAddresses) {
        Dl_info info={0};uintptr_t pc=(uintptr_t)address.unsignedLongLongValue;
        if(dladdr((void *)pc,&info) && info.dli_fname &&
           [[[NSString stringWithUTF8String:info.dli_fname] lastPathComponent] isEqualToString:@"Location"]) {
            [offsets addObject:[NSString stringWithFormat:@"0x%llx",(unsigned long long)(pc-(uintptr_t)info.dli_fbase)]];
            if(offsets.count==8)break;
        }
    }return [offsets componentsJoinedByString:@","];
}
static void (*BLDOriginalStack)(id,SEL,NSArray *,BOOL);
static void BLDSetStack(id nav,SEL selector,NSArray *controllers,BOOL animated) {
    NSMutableArray *names=[NSMutableArray new];
    for(id controller in controllers)if(names.count<8)[names addObject:NSStringFromClass([controller class])];
    BLDRecord([NSString stringWithFormat:@"nav.set count=%lu classes=%@ callers=%@",(unsigned long)controllers.count,[names componentsJoinedByString:@","],BLDCallers()]);
    BLDOriginalStack(nav,selector,controllers,animated);
}
static UITextField *BLDField(UIView *view, NSUInteger *budget) {
    if(!view || !*budget || view.hidden || view.alpha<=0.01)return nil;
    (*budget)--;
    if([view isKindOfClass:UITextField.class])return (UITextField *)view;
    for(UIView *child in view.subviews){UITextField *field=BLDField(child,budget);if(field)return field;}
    return nil;
}
static BOOL BLDAgeDigits(UITextField *field) {
    return field && !field.secureTextEntry && field.enabled && field.keyboardType==UIKeyboardTypeNumberPad && field.text.length>=1 && field.text.length<=3 &&
        [field.text rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location==NSNotFound;
}
static char BLDAgeSubmittedKey;

static BOOL BLDAgeSubmissionStarted(UIView *view) {
    return view && [objc_getAssociatedObject(view, &BLDAgeSubmittedKey) boolValue];
}

static void BLDSetAgeSubmissionStarted(UIView *view, BOOL started) {
    objc_setAssociatedObject(view, &BLDAgeSubmittedKey, started ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void (*BLDOriginalAgeChange)(id,SEL);
static void BLDAgeChanged(id view,SEL selector) {
    NSUInteger budget=100;UITextField *field=BLDField(view,&budget);
    // This build's native edit action attempts submission for two digits.
    // Mark it before UIKit or the action can synchronously update our controls.
    BOOL automatic = BLDAgeDigits(field) && field.text.length == 2;
    BLDSetAgeSubmissionStarted(view, automatic);
    BLDRecord([NSString stringWithFormat:@"age.edit length=%lu",(unsigned long)field.text.length]);
    BLDOriginalAgeChange(view,selector);
    BLDRecord(@"age.edit returned");
}
static BOOL BLDVoidAction(Method method) {
    if(!method)return NO;
    NSMethodSignature *signature=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    return signature.numberOfArguments==2 && signature.methodReturnType[0]=='v';
}
static void BLDInstallObservation(void) {
    if(!BLDIsSupportedBundleInfo(NSBundle.mainBundle.infoDictionary))return;
    BLDRecordLaunch();
    if(!BLDOriginalAgeChange) {
        Class age=NSClassFromString(@"OnboardingAPI.AgeView")?:objc_getClass("_TtC13OnboardingAPI7AgeView");
        Method method=class_getInstanceMethod(age,NSSelectorFromString(@"textFieldDidChange"));
        if(BLDVoidAction(method)) {
            BLDOriginalAgeChange=(void *)method_getImplementation(method);
            method_setImplementation(method,(IMP)BLDAgeChanged);
        }
    }
    if(!BLDOriginalStack) {
        Class nav=NSClassFromString(@"NavigationInternal.TopViewControllerForwarderNavigationController");
        Method method=class_getInstanceMethod(nav,@selector(setViewControllers:animated:));
        if(!method)return;
        NSMethodSignature *signature=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
        if(signature.numberOfArguments!=4 || signature.methodReturnType[0]!='v' ||
           [signature getArgumentTypeAtIndex:2][0]!='@' || strcmp([signature getArgumentTypeAtIndex:3],@encode(BOOL)))return;
        BLDOriginalStack=(void *)method_getImplementation(method);
        if(!class_addMethod(nav,@selector(setViewControllers:animated:),(IMP)BLDSetStack,method_getTypeEncoding(method)))
            method_setImplementation(class_getInstanceMethod(nav,@selector(setViewControllers:animated:)),(IMP)BLDSetStack);
    }
}
static UIViewController *BLDFindAgeController(UIViewController *controller,UIWindow *window,NSUInteger *budget) {
    if(!controller || !*budget)return nil;(*budget)--;
    if(controller.presentedViewController && !controller.presentedViewController.isBeingDismissed)return nil;
    UIView *view=controller.viewIfLoaded;
    if(!view || view.window!=window || view.hidden || view.alpha<=0.01)return nil;
    if(BLDAgeController(controller))return controller;
    if([controller isKindOfClass:UINavigationController.class])return BLDFindAgeController(((UINavigationController *)controller).topViewController,window,budget);
    for(UIViewController *child in controller.childViewControllers){UIViewController *found=BLDFindAgeController(child,window,budget);if(found)return found;}
    return nil;
}
static UIView *BLDFindAgeView(UIView *view,NSUInteger *budget) {
    if(!view || !*budget || view.hidden || view.alpha<=0.01)return nil;(*budget)--;
    if(BLDAgeView(view))return view;
    for(UIView *child in view.subviews){UIView *found=BLDFindAgeView(child,budget);if(found)return found;}
    return nil;
}
static BOOL BLDVisibleContent(UIView *view,UIWindow *window,NSUInteger *budget) {
    if(!view || !*budget || view.window!=window || view.hidden || view.alpha<=0.01 ||
       [view.accessibilityIdentifier hasPrefix:@"bld."] || [view isKindOfClass:UINavigationBar.class] || [view isKindOfClass:UIToolbar.class])return NO;
    (*budget)--;
    if([view isKindOfClass:UIControl.class] || ([view isKindOfClass:UILabel.class] && ((UILabel *)view).text.length) ||
       ([view isKindOfClass:UIImageView.class] && ((UIImageView *)view).image))return YES;
    NSString *name=NSStringFromClass(view.class);
    if([name containsString:@"."] || [name hasPrefix:@"_Tt"] || [NSStringFromClass(view.layer.class) containsString:@"Metal"])return YES;
    for(UIView *child in view.subviews)if(BLDVisibleContent(child,window,budget))return YES;
    return NO;
}
static BOOL BLDContent(UIViewController *controller,UIWindow *window,NSUInteger *budget) {
    if(!controller || !*budget)return NO;(*budget)--;
    UIView *view=controller.viewIfLoaded;
    if(!view || view.window!=window || view.hidden || view.alpha<=0.01)return NO;
    if([controller isKindOfClass:UINavigationController.class]) {
        UIViewController *top=((UINavigationController *)controller).topViewController;
        if(top)return BLDContent(top,window,budget);
        // This Bump container displays its destination through its stack. Its
        // wrapper views remain attached and can look like content when empty.
        if(BLDNamed(controller,@"NavigationInternal.TopViewControllerForwarderNavigationController",
                    @"_TtC18NavigationInternal46TopViewControllerForwarderNavigationController"))return NO;
        return BLDVisibleContent(view,window,budget);
    }
    if(controller.childViewControllers.count) {
        for(UIViewController *child in controller.childViewControllers)if(BLDContent(child,window,budget))return YES;
        return NO;
    }
    return BLDVisibleContent(view,window,budget);
}
BOOL BLDHasNativeContent(UIWindow *window){NSUInteger budget=100;return BLDContent(window.rootViewController,window,&budget);}

static void BLDDescribeStartup(UIViewController *controller, NSMutableArray<NSString *> *classes) {
    if (!controller || classes.count >= 12) return;
    NSString *name = NSStringFromClass(controller.class);
    if ([controller isKindOfClass:UINavigationController.class]) {
        NSUInteger count = ((UINavigationController *)controller).viewControllers.count;
        name = [name stringByAppendingFormat:@"[%lu]", (unsigned long)count];
    }
    [classes addObject:name];
    for (UIViewController *child in controller.childViewControllers) BLDDescribeStartup(child, classes);
    BLDDescribeStartup(controller.presentedViewController, classes);
}

void BLDObserveStartupScreen(UIWindow *window, BOOL hasContent, BOOL onboarding) {
    static NSString *previous;
    NSMutableArray<NSString *> *classes = [NSMutableArray new];
    BLDDescribeStartup(window.rootViewController, classes);
    NSString *state = [NSString stringWithFormat:@"startup content=%d onboarding=%d controllers=%@",
        hasContent, onboarding, [classes componentsJoinedByString:@","]];
    if ([state isEqualToString:previous]) return;
    previous = state;
    BLDRecord(state);
}

@interface BLDOnboardingSupport : NSObject
@property(nonatomic,strong) UIButton *button;
@property(nonatomic,weak) UIViewController *ageController;
@property(nonatomic,weak) UIView *ageView;
@property(nonatomic,weak) UITextField *field;
- (void)refresh:(UIWindow * _Nullable)window panelPresented:(BOOL)panel;
@end
static BLDOnboardingSupport *BLDSupport(void){static BLDOnboardingSupport *support;static dispatch_once_t once;dispatch_once(&once,^{support=[BLDOnboardingSupport new];});return support;}
@implementation BLDOnboardingSupport
- (void)refresh:(UIWindow *)window panelPresented:(BOOL)panel {
    BLDInstallObservation();
    if(!BLDIsSupportedBundleInfo(NSBundle.mainBundle.infoDictionary))window=nil;
    NSUInteger budget=100;UIViewController *controller=panel?nil:BLDFindAgeController(window.rootViewController,window,&budget);
    budget=150;UIView *age=BLDFindAgeView(controller.viewIfLoaded,&budget);
    budget=100;UITextField *field=BLDField(age,&budget);
    Method action=class_getInstanceMethod([age class],NSSelectorFromString(@"tapButton"));
    BOOL supported=controller && age && field && field.window==window && !field.secureTextEntry && BLDVoidAction(action);
    if(!supported){[self.button removeFromSuperview];self.ageController=nil;self.ageView=nil;self.field=nil;return;}
    if(self.ageController!=controller){[self.button removeFromSuperview];self.ageController=controller;}
    self.ageView=age;self.field=field;
    if(!self.button) {
        self.button=[UIButton buttonWithType:UIButtonTypeSystem];self.button.translatesAutoresizingMaskIntoConstraints=NO;
        UIButtonConfiguration *config=[UIButtonConfiguration filledButtonConfiguration];config.title=@"年齢を確定";config.contentInsets=NSDirectionalEdgeInsetsMake(12,24,12,24);self.button.configuration=config;
        self.button.accessibilityIdentifier=@"bld.confirmNativeAge";
        [self.button addTarget:self action:@selector(confirmAge) forControlEvents:UIControlEventTouchUpInside];
    }
    if(self.button.superview!=controller.viewIfLoaded) {
        UIView *view=controller.viewIfLoaded;[view addSubview:self.button];
        [NSLayoutConstraint activateConstraints:@[[self.button.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],[self.button.bottomAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.bottomAnchor constant:-20],[self.button.leadingAnchor constraintGreaterThanOrEqualToAnchor:view.safeAreaLayoutGuide.leadingAnchor constant:20],[self.button.trailingAnchor constraintLessThanOrEqualToAnchor:view.safeAreaLayoutGuide.trailingAnchor constant:-20],[self.button.heightAnchor constraintGreaterThanOrEqualToConstant:48]]];
    }
    self.button.enabled=BLDAgeDigits(field) && !BLDAgeSubmissionStarted(age);
    self.button.hidden=panel;
}
- (void)confirmAge {
    UIViewController *controller=self.ageController;UIView *target=self.ageView;UITextField *field=self.field;
    UIWindow *window=controller.viewIfLoaded.window;NSUInteger budget=100;
    if(!self.button.enabled || BLDAgeSubmissionStarted(target) || !BLDAgeDigits(field) || !window || BLDFindAgeController(window.rootViewController,window,&budget)!=controller || field.window!=window)return;
    budget=150;if(BLDFindAgeView(controller.viewIfLoaded,&budget)!=target)return;
    Method action=class_getInstanceMethod([target class],NSSelectorFromString(@"tapButton"));
    if(!BLDVoidAction(action))return;
    BLDRecord([NSString stringWithFormat:@"age.manual length=%lu",(unsigned long)field.text.length]);
    self.button.enabled=NO;
    [field resignFirstResponder];
    // Ending editing may itself advance native onboarding. Do not invoke an
    // action on a detached view or submit a second time after that transition.
    budget=100;
    if(field.window!=window || BLDAgeSubmissionStarted(target) || !BLDAgeDigits(field) || BLDFindAgeController(window.rootViewController,window,&budget)!=controller){BLDRecord(@"age.manual cancelled");return;}
    budget=150;
    if(BLDFindAgeView(controller.viewIfLoaded,&budget)!=target){BLDRecord(@"age.manual cancelled");return;}
    BLDSetAgeSubmissionStarted(target, YES);
    ((void (*)(id,SEL))method_getImplementation(action))(target,NSSelectorFromString(@"tapButton"));
    BLDRecord(@"age.manual returned");
}
@end
void BLDRefreshOnboardingControls(UIWindow *window,BOOL panelPresented){[BLDSupport() refresh:window panelPresented:panelPresented];}
NSArray<NSString *> *BLDOnboardingDiagnostics(void) {
    BLDOnboardingSupport *support=BLDSupport();
    UIView *age=support.ageView;
    NSMutableArray *result=[NSMutableArray arrayWithObject:[NSString stringWithFormat:@"ageConfirmAvailable=%d ageSubmissionStarted=%d nativeAgeObserver=%d nativeNavObserver=%d",support.button.superview!=nil,age && BLDAgeSubmissionStarted(age),BLDOriginalAgeChange!=NULL,BLDOriginalStack!=NULL]];
    NSMutableArray *events=BLDTrace();@synchronized(events){[result addObjectsFromArray:events];}return result;
}
