#import "../BLDState.h"
#import "../BLDRoute.h"
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreLocation/CoreLocation.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>

/*
 * All manager objects below are NSObject test doubles. Before hook installation,
 * the CLLocationManager methods that the hooks capture as originals are replaced
 * by harmless in-process fixtures. No real CLLocationManager is initialized and
 * no location scan, permission request or daemon-backed API is invoked.
 */
static NSUInteger checks;
static const void *receivedKey = &receivedKey;
static const void *callbackCountKey = &callbackCountKey;
static const void *callbackMainThreadKey = &callbackMainThreadKey;
static const void *delegateKey = &delegateKey;
static const void *storedLocationKey = &storedLocationKey;
static const void *startCountKey = &startCountKey;
static const void *stopCountKey = &stopCountKey;
static const void *significantStartCountKey = &significantStartCountKey;
static const void *significantStopCountKey = &significantStopCountKey;
static const void *requestCountKey = &requestCountKey;

#define REQUIRE(condition, label) do { \
    checks++; \
    if (!(condition)) { \
        fprintf(stderr, "FAIL line %d: %s\n", __LINE__, (label)); \
        exit(1); \
    } \
} while (0)

@interface BLDFilesFixture : NSFileManager
@property(nonatomic, strong) NSURL *root;
@property(nonatomic) BOOL failCreation;
@property(nonatomic) NSUInteger writes;
@end
@implementation BLDFilesFixture
- (NSArray<NSURL *> *)URLsForDirectory:(NSSearchPathDirectory)directory inDomains:(NSSearchPathDomainMask)domains {
    (void)directory; (void)domains;
    return self.root ? @[self.root] : @[];
}
- (BOOL)createDirectoryAtURL:(NSURL *)url withIntermediateDirectories:(BOOL)create attributes:(NSDictionary *)attributes error:(NSError **)error {
    (void)url; (void)create; (void)attributes; (void)error;
    self.writes++;
    return !self.failCreation;
}
@end

@interface BLDBackgroundFixture : NSObject
@property(nonatomic) BOOL allowsBackgroundLocationUpdates;
@property(nonatomic) BOOL pausesLocationUpdatesAutomatically;
@end
@implementation BLDBackgroundFixture
@end
static void checkBackground(void) {
    BLDBackgroundFixture *manager=[BLDBackgroundFixture new];manager.pausesLocationUpdatesAutomatically=YES;
    REQUIRE(!BLDBackgroundPolicyApply(manager,YES,NO),"background requires declared location mode");
    REQUIRE(!manager.allowsBackgroundLocationUpdates && manager.pausesLocationUpdatesAutomatically,"ineligible background settings untouched");
    REQUIRE(BLDBackgroundPolicyApply(manager,YES,YES),"eligible manager opts into background updates");
    REQUIRE(manager.allowsBackgroundLocationUpdates && !manager.pausesLocationUpdatesAutomatically,"background and pause flags applied");
    REQUIRE(BLDBackgroundPolicyApply(manager,YES,YES),"repeat application keeps original snapshot");
    REQUIRE(!BLDBackgroundPolicyApply(manager,NO,YES),"stop restores background policy");
    REQUIRE(!manager.allowsBackgroundLocationUpdates && manager.pausesLocationUpdatesAutomatically,"original flags restored on stop");
    manager.allowsBackgroundLocationUpdates=YES;manager.pausesLocationUpdatesAutomatically=NO;
    REQUIRE(BLDBackgroundPolicyApply(manager,YES,YES),"preexisting native background setup accepted");
    BLDBackgroundPolicyApply(manager,NO,YES);
    REQUIRE(manager.allowsBackgroundLocationUpdates && !manager.pausesLocationUpdatesAutomatically,"preexisting background setup preserved");
    REQUIRE(!BLDBackgroundPolicyApply([NSObject new],YES,YES),"unsupported manager fails without location API calls");
    BLDSetBackgroundEnabled(NO);REQUIRE(!BLDBackgroundEnabled(),"background preference can be disabled");
    BLDSetBackgroundEnabled(YES);REQUIRE(BLDBackgroundEnabled(),"background preference can be enabled");
}
static void checkStartup(void) {
    checkBackground();
    NSMutableDictionary *info = [@{@"CFBundleIdentifier":@"com.ayato.bumpdebug.2CLB9J3SQB",
        @"CFBundleShortVersionString":@"2.135.0", @"CFBundleVersion":@"261126153935", @"CFBundleExecutable":@"Location"} mutableCopy];
    REQUIRE(BLDIsSupportedBundleInfo(info), "installed team-suffixed identity supported");
    for (NSString *identifier in @[@"co.amo.ios.location", @"co.amo.ios.location.2CLB9J3SQB", @"co.amo.ios.location.ABCDE12345", @"com.ayato.bumpdebug"]) {
        info[@"CFBundleIdentifier"] = identifier;
        REQUIRE(BLDIsSupportedBundleInfo(info), "original and delivery identities supported");
    }
    for (NSString *identifier in @[@"com.unrelated.app", @"com.ayato.bumpdebug.evil", @"com.ayato.bumpdebug.2CLB9J3SQB.extra", @"com.ayato.bumpdebug.2clb9j3sqb", @"co.amo.ios.location.evil", @"co.amo.ios.location.2CLB9J3SQB.extra", @"co.amo.ios.location.2clb9j3sqb", @"co.amo.ios.location.2CLB9J3SQ", @"co.amo.ios.locationX.2CLB9J3SQB", @"co.amo.ios.location.!!!!!!!!!!"]) {
        info[@"CFBundleIdentifier"] = identifier;
        REQUIRE(!BLDIsSupportedBundleInfo(info), "unrelated or malformed identity rejected");
    }
    info[@"CFBundleIdentifier"] = @"com.ayato.bumpdebug.2CLB9J3SQB";
    info[@"CFBundleVersion"] = @"other";
    REQUIRE(!BLDIsSupportedBundleInfo(info), "different app binary build rejected");
    BLDFilesFixture *files = [BLDFilesFixture new];
    files.root = [NSURL fileURLWithPath:@"/fixture/app-private-support" isDirectory:YES];
    NSURL *original = [NSURL fileURLWithPath:@"/fixture/valid-group" isDirectory:YES];
    REQUIRE(BLDResolveGroupContainer(files, original, @"group.co.amo") == original, "existing group identity retained");
    REQUIRE(files.writes == 0, "valid group does not trigger fallback writes");
    REQUIRE(BLDResolveGroupContainer(files, nil, @"group.unrelated") == nil, "unrelated missing group untouched");
    NSURL *fallback = BLDResolveGroupContainer(files, nil, @"group.co.amo");
    REQUIRE([fallback.path isEqualToString:@"/fixture/app-private-support/BumpLocationDebug/GroupContainer"], "missing original group resolves app-private startup URL");
    files.failCreation = YES;
    REQUIRE(BLDResolveGroupContainer(files, nil, @"group.co.amo") == nil, "filesystem failure propagates");
    files.root = nil;
    REQUIRE(BLDResolveGroupContainer(files, nil, @"group.co.amo") == nil, "absent app support path handled");
}


static void increment(id object, const void *key) {
    NSUInteger count = [objc_getAssociatedObject(object, key) unsignedIntegerValue];
    objc_setAssociatedObject(object, key, @(count + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSUInteger countFor(id object, const void *key) {
    return [objc_getAssociatedObject(object, key) unsignedIntegerValue];
}

static void receive(id receiver, SEL selector, CLLocationManager *manager,
                    NSArray<CLLocation *> *locations) {
    (void)selector;
    (void)manager;
    objc_setAssociatedObject(receiver, receivedKey, locations, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(receiver, callbackMainThreadKey, @(NSThread.isMainThread),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    increment(receiver, callbackCountKey);
}

static void setDelegate(id manager, SEL selector, id delegate) {
    (void)selector;
    objc_setAssociatedObject(manager, delegateKey, delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static id getDelegate(id manager, SEL selector) {
    (void)selector;
    return objc_getAssociatedObject(manager, delegateKey);
}

static id getLocation(id manager, SEL selector) {
    (void)selector;
    return objc_getAssociatedObject(manager, storedLocationKey);
}

static void startUpdating(id manager, SEL selector) {
    (void)selector;
    increment(manager, startCountKey);
}

static void stopUpdating(id manager, SEL selector) {
    (void)selector;
    increment(manager, stopCountKey);
}

static void startSignificant(id manager, SEL selector) {
    (void)selector;
    increment(manager, significantStartCountKey);
}

static void stopSignificant(id manager, SEL selector) {
    (void)selector;
    increment(manager, significantStopCountKey);
}

static void requestLocation(id manager, SEL selector) {
    (void)selector;
    increment(manager, requestCountKey);
}

static void installStub(SEL selector, IMP implementation, const char *fallback) {
    Method original = class_getInstanceMethod(CLLocationManager.class, selector);
    const char *encoding = original ? method_getTypeEncoding(original) : fallback;
    class_replaceMethod(CLLocationManager.class, selector, implementation, encoding);
}

static void installManagerFixtures(void) {
    installStub(@selector(setDelegate:), (IMP)setDelegate, "v24@0:8@16");
    installStub(@selector(delegate), (IMP)getDelegate, "@16@0:8");
    installStub(@selector(location), (IMP)getLocation, "@16@0:8");
    installStub(@selector(startUpdatingLocation), (IMP)startUpdating, "v16@0:8");
    installStub(@selector(stopUpdatingLocation), (IMP)stopUpdating, "v16@0:8");
    installStub(@selector(startMonitoringSignificantLocationChanges), (IMP)startSignificant, "v16@0:8");
    installStub(@selector(stopMonitoringSignificantLocationChanges), (IMP)stopSignificant, "v16@0:8");
    installStub(@selector(requestLocation), (IMP)requestLocation, "v16@0:8");
}

static Class makeDelegateClass(const char *name, const char *encoding) {
    Class cls = objc_allocateClassPair(NSObject.class, name, 0);
    REQUIRE(cls != Nil, "allocate exact-name delegate fixture");
    REQUIRE(class_addMethod(cls, @selector(locationManager:didUpdateLocations:),
                           (IMP)receive, encoding), "fixture owns its callback");
    objc_registerClassPair(cls);
    return cls;
}

static Class makeManagerClass(void) {
    Class cls = objc_allocateClassPair(NSObject.class, "BLDHarnessManager", 0);
    REQUIRE(cls != Nil, "allocate manager test double");
    SEL selectors[] = {
        @selector(setDelegate:), @selector(delegate), @selector(location),
        @selector(startUpdatingLocation), @selector(stopUpdatingLocation),
        @selector(startMonitoringSignificantLocationChanges),
        @selector(stopMonitoringSignificantLocationChanges), @selector(requestLocation)
    };
    for (NSUInteger i = 0; i < sizeof(selectors) / sizeof(selectors[0]); i++) {
        Method method = class_getInstanceMethod(CLLocationManager.class, selectors[i]);
        REQUIRE(method != NULL, "installed manager entry exists");
        REQUIRE(class_addMethod(cls, selectors[i], method_getImplementation(method),
                               method_getTypeEncoding(method)), "copy installed hook to NSObject fixture");
    }
    objc_registerClassPair(cls);
    return cls;
}

static void invokeVoid(id object, SEL selector) {
    IMP implementation = class_getMethodImplementation(object_getClass(object), selector);
    ((void (*)(id, SEL))implementation)(object, selector);
}

static void assignDelegate(id manager, id delegate) {
    SEL selector = @selector(setDelegate:);
    IMP implementation = class_getMethodImplementation(object_getClass(manager), selector);
    ((void (*)(id, SEL, id))implementation)(manager, selector, delegate);
}

static CLLocation *currentLocation(id manager) {
    SEL selector = @selector(location);
    IMP implementation = class_getMethodImplementation(object_getClass(manager), selector);
    return ((CLLocation *(*)(id, SEL))implementation)(manager, selector);
}

static void deliver(id delegate, id manager, NSArray<CLLocation *> *locations) {
    SEL selector = @selector(locationManager:didUpdateLocations:);
    IMP implementation = class_getMethodImplementation(object_getClass(delegate), selector);
    ((void (*)(id, SEL, id, id))implementation)(delegate, selector, manager, locations);
}

static void pump(NSTimeInterval seconds) {
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + seconds;
    while (NSProcessInfo.processInfo.systemUptime < deadline) {
        @autoreleasepool {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.03, false);
        }
    }
}

static void rejectRoute(NSArray *route, double speed, double accuracy) {
    NSError *error = nil;
    REQUIRE(!BLDStart(route, speed, accuracy, &error), "invalid route rejected");
    REQUIRE(error != nil, "invalid route returns an error");
    REQUIRE(!BLDIsEnabled(), "invalid input cannot enable injection");
}

static void checkSample(CLLocation *location, double latitude, double longitude,
                         double accuracy, NSDate *earliest) {
    REQUIRE(location != nil, "replacement location exists");
    REQUIRE(fabs(location.coordinate.latitude - latitude) < 1e-9, "fixed latitude substituted");
    REQUIRE(fabs(location.coordinate.longitude - longitude) < 1e-9, "fixed longitude substituted");
    REQUIRE(location.horizontalAccuracy == accuracy, "specified horizontal accuracy retained");
    REQUIRE(location.verticalAccuracy < 0.0, "altitude accuracy remains unknown");
    REQUIRE(location.speed == 0.0, "fixed point has zero speed");
    REQUIRE(location.course < 0.0, "fixed point has unknown course");
    CLLocation *platformDefault = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(latitude,longitude)
        altitude:0 horizontalAccuracy:accuracy verticalAccuracy:-1 course:-1 courseAccuracy:-1 speed:0 speedAccuracy:0.2 timestamp:earliest];
    REQUIRE(location.sourceInformation.isSimulatedBySoftware == platformDefault.sourceInformation.isSimulatedBySoftware,
            "source information follows the platform public initializer default");
    REQUIRE(location.sourceInformation.isProducedByAccessory == platformDefault.sourceInformation.isProducedByAccessory,
            "accessory provenance is not fabricated");
    REQUIRE([location.timestamp compare:earliest]!=NSOrderedAscending && fabs(location.timestamp.timeIntervalSinceNow)<2,"fresh timestamp avoids stale native GPS rewind");

}

int main(void) {
    @autoreleasepool {
        REQUIRE(NSThread.isMainThread, "harness runs on main thread");
        IMP sourceSimulation = class_getMethodImplementation(CLLocationSourceInformation.class,@selector(isSimulatedBySoftware));
        IMP sourceAccessory = class_getMethodImplementation(CLLocationSourceInformation.class,@selector(isProducedByAccessory));
        IMP nativeStartBefore=class_getMethodImplementation(CLLocationManager.class,@selector(startUpdatingLocation));
        REQUIRE(BLDInitializeNativeStartup(),"native-safe initialization succeeds");
        REQUIRE(BLDInstalledHookCount()==0 && !BLDIsEnabled()  ,"safe startup installs no injection before native readiness");
        REQUIRE(class_getMethodImplementation(CLLocationManager.class,@selector(startUpdatingLocation))==nativeStartBefore,"safe startup leaves Core Location methods untouched");
        BLDSetNativeUIReady(YES);
        checkStartup();
        BLDSetBackgroundEnabled(NO);BLDSetResumeEnabled(YES);
        installManagerFixtures();
        IMP beforeInstall = class_getMethodImplementation(CLLocationManager.class, @selector(setDelegate:));
        REQUIRE(!BLDInstallHooks(), "missing target classes fail closed");
        REQUIRE(class_getMethodImplementation(CLLocationManager.class, @selector(setDelegate:)) == beforeInstall,
                "failed install leaves manager entries intact");

        const char *firstName = "_TtC15LocationBindingP33_6C00B80C985AD151B6934B64C045240F19CoreLocationManager";
        const char *secondName = "_TtC21LocationManagerShared23LocationManagerProvider";
        Class firstClass = makeDelegateClass(firstName, "v32@0:8@16@24");
        REQUIRE(!BLDInstallHooks(), "one missing callback cannot partially install");
        Class secondClass = makeDelegateClass(secondName, "@32@0:8@16@24");
        REQUIRE(!BLDInstallHooks(), "wrong callback ABI fails closed");
        REQUIRE(class_getMethodImplementation(firstClass, @selector(locationManager:didUpdateLocations:)) == (IMP)receive,
                "ABI rejection leaves the other delegate unmodified");
        // Replacing an existing IMP does not replace its runtime type encoding.
        // No instances exist, so discard this deliberately incompatible fixture.
        objc_disposeClassPair(secondClass);
        REQUIRE(objc_getClass(secondName) == Nil, "discard incompatible fixture without instances");
        secondClass = makeDelegateClass(secondName, "v32@0:8@16@24");
        REQUIRE(BLDInstallHooks(), "both exact callbacks install successfully");
        REQUIRE(sourceSimulation == class_getMethodImplementation(CLLocationSourceInformation.class,@selector(isSimulatedBySoftware)), "simulation provenance implementation untouched");
        REQUIRE(sourceAccessory == class_getMethodImplementation(CLLocationSourceInformation.class,@selector(isProducedByAccessory)), "accessory provenance implementation untouched");
        IMP installed = class_getMethodImplementation(firstClass, @selector(locationManager:didUpdateLocations:));
        IMP installedManager = class_getMethodImplementation(CLLocationManager.class, @selector(setDelegate:));
        REQUIRE(installed != (IMP)receive, "target callback was replaced");
        REQUIRE(BLDInstallHooks(), "second installation succeeds idempotently");
        REQUIRE(class_getMethodImplementation(firstClass, @selector(locationManager:didUpdateLocations:)) == installed,
                "callback is not wrapped twice");
        REQUIRE(class_getMethodImplementation(CLLocationManager.class, @selector(setDelegate:)) == installedManager,
                "manager is not wrapped twice");
        REQUIRE(!BLDIsEnabled(), "injection starts disabled");
        REQUIRE([BLDStatusText() containsString:@"2/2"], "status reports both installed callbacks");

        rejectRoute(@[], 1.0, 5.0);
        rejectRoute(@[@[@91.0, @0.0]], 1.0, 5.0);
        rejectRoute(@[@[@0.0, @181.0]], 1.0, 5.0);
        rejectRoute(@[@[@(NAN), @0.0]], 1.0, 5.0);
        rejectRoute(@[@[@0.0]], 1.0, 5.0);
        rejectRoute(@[@[@"0", @"0"]], 1.0, 5.0);
        rejectRoute(@[NSNull.null], 1.0, 5.0);
        rejectRoute(@[@[@0.0, @0.0]], -1.0, 5.0);
        rejectRoute(@[@[@0.0, @0.0]], INFINITY, 5.0);
        rejectRoute(@[@[@0.0, @0.0]], 1.0, 0.0);
        rejectRoute(@[@[@0.0, @0.0]], 1.0, NAN);
        NSMutableArray *tooMany = [NSMutableArray array];
        for (NSUInteger i = 0; i <= BLD_ROUTE_MAX_POINTS; i++) [tooMany addObject:@[@0.0, @0.0]];
        rejectRoute(tooMany, 1.0, 5.0);

        Class managerClass = makeManagerClass();
        id firstDelegate = [firstClass new];
        id firstManager = [managerClass new];
        assignDelegate(firstManager, firstDelegate);
        CLLocation *original = [[CLLocation alloc] initWithLatitude:12.0 longitude:34.0];
        NSArray *originals = @[original];
        objc_setAssociatedObject(firstManager, storedLocationKey, original, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        deliver(firstDelegate, firstManager, originals);
        REQUIRE(objc_getAssociatedObject(firstDelegate, receivedKey) == originals,
                "disabled callback preserves exact array identity");
        REQUIRE(currentLocation(firstManager) == original,
                "disabled getter preserves original location identity");

        NSError *error = nil;
        NSDate *started = original.timestamp;
        REQUIRE(BLDStart(@[@[@35.0, @139.0]], 0.0, 4.0, &error), "fixed route enabled");
        REQUIRE(BLDIsEnabled(), "successful start enables injection");
        deliver(firstDelegate, firstManager, originals);
        NSArray *replacement = objc_getAssociatedObject(firstDelegate, receivedKey);
        REQUIRE(replacement != originals && replacement.count == 1, "enabled callback replaces array with one fix");
        checkSample(replacement.firstObject, 35.0, 139.0, 4.0, started);
        checkSample(currentLocation(firstManager), 35.0, 139.0, 4.0, started);
        REQUIRE(fabs(currentLocation(firstManager).coordinate.latitude-35)<1e-9,"getter samples current route without native cache dependency");
        CLLocation *older = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(1, 2)
            altitude:0 horizontalAccuracy:3 verticalAccuracy:-1 timestamp:[NSDate dateWithTimeInterval:-1 sinceDate:original.timestamp]];
        deliver(firstDelegate, firstManager, @[older, original]);
        NSArray *batch = objc_getAssociatedObject(firstDelegate, receivedKey);
        REQUIRE(batch.count==1,"historical native batch collapses to one current synthetic fix");
        REQUIRE([((CLLocation *)batch[0]).timestamp compare:original.timestamp]!=NSOrderedAscending,"stale native timestamp cannot rewind path");
        id batchForwarded=[secondClass new];deliver(batchForwarded,firstManager,batch);
        NSArray *forwardedBatch=objc_getAssociatedObject(batchForwarded,receivedKey);
        REQUIRE(forwardedBatch == batch, "forwarding reuses the exact location array");
        deliver(batchForwarded, firstManager, batch);
        REQUIRE(countFor(batchForwarded, callbackCountKey) == 1, "the same tagged fix cannot recurse through one delegate");
        REQUIRE(countFor(firstDelegate, callbackCountKey) == 2, "native bursts produce no additional delivery inside the interval");



        Class unrelatedClass = makeDelegateClass("BLDUnrelatedDelegate", "v32@0:8@16@24");
        id unrelatedDelegate = [unrelatedClass new];
        id unrelatedManager = [managerClass new];
        assignDelegate(unrelatedManager, unrelatedDelegate);
        objc_setAssociatedObject(unrelatedManager, storedLocationKey, original, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        deliver(unrelatedDelegate, unrelatedManager, originals);
        REQUIRE(objc_getAssociatedObject(unrelatedDelegate, receivedKey) == originals,
                "unrelated callback unaffected while injection enabled");
        REQUIRE(currentLocation(unrelatedManager) == original,
                "unrelated manager getter unaffected");
        REQUIRE(class_getMethodImplementation(unrelatedClass, @selector(locationManager:didUpdateLocations:)) == (IMP)receive,
                "unrelated class method unmodified");

        NSUInteger count = countFor(firstDelegate, callbackCountKey);
        pump(1.3);
        REQUIRE(countFor(firstDelegate, callbackCountKey) == count,
                "observed callback alone does not start periodic injection");

        // The actual provider forwards a CLLocation array to another hooked
        // delegate on a work queue. That downstream invocation must neither
        // replace our generated fix again nor move the manager's delivery loop.
        id forwardedDelegate = [secondClass new];
        REQUIRE(BLDStart(@[@[@35,@139]],0,4,&error), "fresh generation for background forwarding");
        deliver(firstDelegate, firstManager, originals);
        NSArray *backgroundFix = objc_getAssociatedObject(firstDelegate, receivedKey);
        invokeVoid(firstManager, @selector(startUpdatingLocation));
        count = countFor(firstDelegate, callbackCountKey);
        dispatch_semaphore_t forwarded = dispatch_semaphore_create(0);
        __block BOOL forwardedOnBackground = NO;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @autoreleasepool {
                forwardedOnBackground = !NSThread.isMainThread;
                deliver(forwardedDelegate, firstManager, backgroundFix);
            }
            dispatch_semaphore_signal(forwarded);
        });
        REQUIRE(dispatch_semaphore_wait(forwarded, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0,
                "background forwarded callback completed");
        REQUIRE(forwardedOnBackground, "forwarding fixture actually ran off the main thread");
        NSArray *forwardedLocations = objc_getAssociatedObject(forwardedDelegate, receivedKey);
        REQUIRE(forwardedLocations.count==1,"forwarded injected callback contains one fresh fix");
        REQUIRE(fabs(((CLLocation *)forwardedLocations.firstObject).coordinate.latitude-35)<1e-9,
                "forwarded injected position stays on current route");
        REQUIRE(![objc_getAssociatedObject(forwardedDelegate, callbackMainThreadKey) boolValue],
                "downstream fixture observed the background callback");
        pump(6.4);
        REQUIRE(countFor(firstDelegate, callbackCountKey) > count,
                "background forwarding preserves periodic delivery to actual delegate");
        REQUIRE([objc_getAssociatedObject(firstDelegate, callbackMainThreadKey) boolValue],
                "periodic delivery retains the actual delegate's main run loop");
        CLLocation *latestTimed = currentLocation(firstManager);
        deliver(firstDelegate, firstManager, originals);
        REQUIRE([currentLocation(firstManager).timestamp compare:latestTimed.timestamp]!=NSOrderedAscending,
                "older native batch cannot regress the latest injected getter cache");
        invokeVoid(firstManager, @selector(stopUpdatingLocation));

        id secondDelegate = [secondClass new];
        id secondManager = [managerClass new];
        assignDelegate(secondManager, secondDelegate);
        invokeVoid(secondManager, @selector(startUpdatingLocation));
        REQUIRE(countFor(secondManager, startCountKey) == 1, "start forwarded to harmless fixture");
        pump(1.3);
        REQUIRE(countFor(secondDelegate, callbackCountKey) == 0,
                "no synthetic delivery before observing actual callback run loop");
        deliver(secondDelegate, secondManager, originals);
        checkSample([objc_getAssociatedObject(secondDelegate, receivedKey) firstObject],
                    35.0, 139.0, 4.0, started);
        count = countFor(secondDelegate, callbackCountKey);
        pump(6.4);
        REQUIRE(countFor(secondDelegate, callbackCountKey) > count,
                "started observed manager receives periodic synthetic updates");
        invokeVoid(secondManager, @selector(stopUpdatingLocation));
        REQUIRE(countFor(secondManager, stopCountKey) == 1, "stop forwarded to harmless fixture");
        count = countFor(secondDelegate, callbackCountKey);
        pump(1.3);
        REQUIRE(countFor(secondDelegate, callbackCountKey) == count,
                "stopped manager receives no periodic synthetic updates");

        invokeVoid(firstManager, @selector(startMonitoringSignificantLocationChanges));
        REQUIRE(countFor(firstManager, significantStartCountKey) == 1,
                "significant-change start forwarded to harmless fixture");
        count = countFor(firstDelegate, callbackCountKey);
        pump(6.4);
        REQUIRE(countFor(firstDelegate, callbackCountKey) > count,
                "observed significant-change manager receives synthetic update");
        invokeVoid(firstManager, @selector(stopMonitoringSignificantLocationChanges));
        REQUIRE(countFor(firstManager, significantStopCountKey) == 1,
                "significant-change stop forwarded to harmless fixture");
        count = countFor(firstDelegate, callbackCountKey);
        pump(1.3);
        REQUIRE(countFor(firstDelegate, callbackCountKey) == count,
                "significant-change stop ends periodic delivery");

        id requestDelegate = [firstClass new];
        id requestManager = [managerClass new];
        assignDelegate(requestManager, requestDelegate);
        invokeVoid(requestManager, @selector(requestLocation));
        pump(0.1);
        REQUIRE(countFor(requestManager, requestCountKey) == 1, "request forwarded to harmless fixture");
        REQUIRE(countFor(requestDelegate, callbackCountKey) == 0,
                "one-shot without observed run loop does not synthesize");
        deliver(requestDelegate, requestManager, originals);
        count = countFor(requestDelegate, callbackCountKey);
        invokeVoid(requestManager, @selector(requestLocation));
        pump(0.1);
        REQUIRE(countFor(requestDelegate, callbackCountKey) == count + 1,
                "observed one-shot request receives one synthetic callback");
        REQUIRE(countFor(requestManager, requestCountKey) == 2,
                "both one-shot requests were forwarded");

        // An already queued one-shot must not leak into a newly started configuration.
        invokeVoid(requestManager, @selector(requestLocation));
        NSUInteger previousRequests = countFor(requestDelegate, callbackCountKey);
        BLDStop();
        REQUIRE(BLDStart(@[@[@36.0,@140.0]],0,4,&error), "restart accepts new configuration");
        pump(0.1);
        REQUIRE(countFor(requestDelegate, callbackCountKey) == previousRequests, "old queued work cannot inject after restart");
        deliver(firstDelegate, firstManager, originals);
        checkSample(currentLocation(firstManager),36,140,4,original.timestamp);
        BLDStop();
        REQUIRE(!BLDIsEnabled(), "stop disables injection");
        deliver(firstDelegate, firstManager, originals);
        REQUIRE(objc_getAssociatedObject(firstDelegate, receivedKey) == originals,
                "stop restores exact original callback array");
        REQUIRE(currentLocation(firstManager) == original, "stop restores original getter result");
        count = countFor(firstDelegate, callbackCountKey);
        pump(1.3);
        REQUIRE(countFor(firstDelegate, callbackCountKey) == count,
                "disabled timer generates no callbacks");

        REQUIRE(BLDStartTimed(@[@[@50,@10],@[@50,@10],@[@50,@10.01]],@[@0,@2100,@2110],7,&error),"timed replay starts on installed targets");
        deliver(firstDelegate,firstManager,originals);
        CLLocation *held=currentLocation(firstManager);
        REQUIRE(fabs(held.coordinate.latitude-50)<1e-8 && fabs(held.coordinate.longitude-10)<1e-8,"timed dwell holds supplied position");
        REQUIRE(held.speed==0 && held.horizontalAccuracy==7,"timed dwell supplies zero speed and requested accuracy");
        REQUIRE([BLDStatusText() containsString:@"GPX時刻再生："],"timed progress is exposed");
        REQUIRE(!BLDStartTimed(@[@[@50,@10],@[@50,@11]],@[@0,@0],7,&error),"simultaneous moving positions rejected without replacing replay");
        REQUIRE(BLDIsEnabled(),"invalid timed update preserves active replay");
        BLDPause(); NSString *frozen = BLDStatusText(); pump(1.1);
        REQUIRE(BLDIsPaused() && [BLDStatusText() isEqual:frozen], "paused timed progress remains frozen");
        REQUIRE([BLDPerformanceStatus() containsString:@"配信タイマー稼働数：0"], "paused feed timer is parked");
        checkSample(currentLocation(firstManager), 50, 10, 7, original.timestamp);
        REQUIRE(BLDResumeSavedSession(&error) && BLDIsEnabled(), "manual resume starts paused replay");
        BLDStop();
        REQUIRE(BLDStart(@[@[@36,@140]],0,4,&error),"manual start can replace timed replay");
        REQUIRE(![BLDStatusText() containsString:@"GPX時刻再生："],"manual restart clears timed metadata");BLDStop();
        REQUIRE(BLDStart(@[@[@37,@141]],0,6,&error),"persisted active route starts");
        REQUIRE(BLDRestoreSession(&error),"active session restores without user restart");
        checkSample(currentLocation(firstManager),37,141,6,original.timestamp);
        NSArray *oldGeneration=replacement;
        REQUIRE(BLDStart(@[@[@38,@142]],0,6,&error),"new route generation starts");
        NSUInteger beforeStale = countFor(firstDelegate, callbackCountKey);
        deliver(firstDelegate,firstManager,oldGeneration);
        REQUIRE(countFor(firstDelegate, callbackCountKey) == beforeStale, "queued old fix is dropped");
        deliver(firstDelegate,firstManager,originals);
        REQUIRE(fabs(((CLLocation *)[objc_getAssociatedObject(firstDelegate,receivedKey) firstObject]).coordinate.latitude-38)<1e-9,"queued tagged fix from old route cannot reset new route");
        objc_setAssociatedObject(firstManager,storedLocationKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        REQUIRE(currentLocation(firstManager)!=nil,"active route supplies location even when native getter is nil");
        BLDSetResumeEnabled(NO);REQUIRE(!BLDRestoreSession(&error),"user may disable automatic restore");BLDSetResumeEnabled(YES);
        BLDStop();REQUIRE(!BLDRestoreSession(&error),"explicit Stop persists across restore");
        BLDSetBackgroundEnabled(YES);REQUIRE(BLDStart(@[@[@35,@139]],0,4,&error),"background continuity route starts");
        invokeVoid(firstManager,@selector(startUpdatingLocation));deliver(firstDelegate,firstManager,originals);
        NSUInteger stopsBefore=countFor(firstManager,stopCountKey);invokeVoid(firstManager,@selector(stopUpdatingLocation));
        REQUIRE(countFor(firstManager,stopCountKey)==stopsBefore,"native lifecycle stop is deferred while background injection owns updates");
        NSUInteger beforeHeld=countFor(firstDelegate,callbackCountKey);pump(6.4);
        REQUIRE(countFor(firstDelegate,callbackCountKey)>beforeHeld,"held native subscription continues synthetic delivery");
        BLDStop();REQUIRE(countFor(firstManager,stopCountKey)==stopsBefore+1,"explicit injection Stop releases deferred native stop exactly once");
        BLDSetBackgroundEnabled(NO);REQUIRE(BLDStart(@[@[@36,@140]],0,4,&error),"GCD delivery route starts");
        id gcdManager=[managerClass new],gcdDelegate=[firstClass new];assignDelegate(gcdManager,gcdDelegate);invokeVoid(gcdManager,@selector(startUpdatingLocation));
        dispatch_queue_t appQueue=dispatch_queue_create("LocationManagerProvider.workQueue",DISPATCH_QUEUE_SERIAL);
        dispatch_sync(appQueue,^{deliver(gcdDelegate,gcdManager,originals);});NSUInteger beforeGCD=countFor(gcdDelegate,callbackCountKey);
        pump(6.4);dispatch_sync(appQueue,^{});
        REQUIRE(countFor(gcdDelegate,callbackCountKey)>beforeGCD,"observed GCD queue receives periodic delivery without a running CFRunLoop");
        REQUIRE(![objc_getAssociatedObject(gcdDelegate,callbackMainThreadKey) boolValue],"GCD callbacks stay on observed app context");
        BLDStop();
        REQUIRE(BLDStart(@[@[@50,@10]],0,4,&error),"onboarding safety fixture starts");
        objc_setAssociatedObject(firstManager,storedLocationKey,original,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        BLDSetNativeUIReady(NO);REQUIRE(!BLDNativeUIReady() && BLDIsEnabled(),"onboarding pauses delivery without deleting chosen route");
        deliver(firstDelegate,firstManager,originals);REQUIRE(objc_getAssociatedObject(firstDelegate,receivedKey)==originals,"onboarding receives untouched native location array");
        REQUIRE(currentLocation(firstManager)==original,"onboarding getter is native while injection is held");
        NSUInteger paused=countFor(firstDelegate,callbackCountKey);pump(1.3);REQUIRE(countFor(firstDelegate,callbackCountKey)==paused,"no synthetic timer delivery during onboarding");
        BLDSetNativeUIReady(YES);checkSample(currentLocation(firstManager),50,10,4,original.timestamp);
        BLDPrepareDeferredRestore();REQUIRE(!BLDIsEnabled() && !BLDNativeUIReady(),"fresh launch defers saved injection before UI readiness");
        BLDSetNativeUIReady(NO);REQUIRE(!BLDIsEnabled(),"age screen cannot trigger deferred replay");
        BLDSetNativeUIReady(YES);pump(0.3);REQUIRE(BLDIsEnabled(),"ready native UI restores active saved route");checkSample(currentLocation(firstManager),50,10,4,original.timestamp);
        BLDStop();BLDPrepareDeferredRestore();BLDSetNativeUIReady(YES);REQUIRE(!BLDIsEnabled(),"stopped saved route stays stopped after deferred launch");
        REQUIRE(BLDStart(@[@[@51,@11]],0,4,&error),"deferred Stop fixture starts");BLDPrepareDeferredRestore();BLDStop();BLDSetNativeUIReady(YES);REQUIRE(!BLDIsEnabled(),"Stop before restore cancels durable pending replay");
        REQUIRE(BLDStart(@[@[@52,@12]],0,4,&error),"manual restore fixture starts");BLDSetResumeEnabled(NO);
        REQUIRE(BLDResumeSavedSession(&error),"explicit saved replay works while auto-resume is disabled");
        REQUIRE(!BLDResumeEnabled(),"manual resume does not arm startup restoration");BLDStop();
        BLDSetBackgroundEnabled(NO);REQUIRE(BLDStart(@[@[@53,@13]],0,4,&error),"preexisting manager fixture starts");
        BLDRecordLifecycle(@"didEnterBackground", YES);
        REQUIRE([BLDPerformanceStatus() containsString:@"配信タイマー稼働数：0"], "background opt-out parks the feed timer");
        REQUIRE(currentLocation(firstManager) == original, "background opt-out returns native getter");
        BLDRecordLifecycle(@"willEnterForeground", NO);
        REQUIRE([BLDPerformanceStatus() containsString:@"配信タイマー稼働数：1"], "foreground continues the same active session");
        id legacyManager=[managerClass new],legacyDelegate=[firstClass new];
        setDelegate(legacyManager,@selector(setDelegate:),legacyDelegate);
        deliver(legacyDelegate,legacyManager,originals);NSUInteger legacyCount=countFor(legacyDelegate,callbackCountKey);pump(6.4);
        REQUIRE(countFor(legacyDelegate,callbackCountKey)>legacyCount,"manager already receiving before lazy hooks gains synthetic cadence");
        REQUIRE(countFor(legacyManager,startCountKey)==0,"lazy attach does not invent a native GPS subscription");
        invokeVoid(legacyManager,@selector(stopUpdatingLocation));legacyCount=countFor(legacyDelegate,callbackCountKey);pump(1.3);
        REQUIRE(countFor(legacyDelegate,callbackCountKey)==legacyCount,"observed native stop ends preexisting-manager cadence");BLDStop();
        NSDictionary *result = @{
            @"status": @"passed", @"checks": @(checks),
            @"fixture": @"NSObject manager doubles and exact-name delegate classes",
            @"real_location_api_calls": @0,
            @"platform_default_simulated": @(((CLLocation *)replacement.lastObject).sourceInformation.isSimulatedBySoftware),
            @"platform_default_accessory": @(((CLLocation *)replacement.lastObject).sourceInformation.isProducedByAccessory),
            @"app_binary_executed": @NO,
            @"covers": @[@"fail-closed installation", @"ABI rejection", @"idempotence",
                          @"disabled identity", @"route rejection", @"fixed replacement",
                          @"default source metadata", @"stale native timestamp protection", @"unrelated delegate",
                          @"observed run-loop requirement", @"forwarded array identity",
                          @"background forwarding retains delivery loop",
                          @"periodic delivery", @"stop restoration"]
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:NULL];
        REQUIRE(json != nil, "serialize safe result");
        fwrite(json.bytes, 1, json.length, stdout);
        fputc('\n', stdout);
    }
    return 0;
}
