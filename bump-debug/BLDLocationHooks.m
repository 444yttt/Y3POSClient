#import "BLDState.h"
#import "BLDRoute.h"
#import "BLDSession.h"
#import <CoreLocation/CoreLocation.h>
#import <objc/runtime.h>
#import <math.h>
#import <string.h>
#import <stdlib.h>
#include <stdatomic.h>
#include <mach/mach.h>
#include <sys/resource.h>

// Names and Objective-C signatures are pinned to the supplied 2.135.0 binary.
static const char *BLDDelegateNames[] = {
    "_TtC15LocationBindingP33_6C00B80C985AD151B6934B64C045240F19CoreLocationManager",
    "_TtC21LocationManagerShared23LocationManagerProvider"
};
typedef void (*BLDLocationCallback)(id, SEL, CLLocationManager *, NSArray<CLLocation *> *);
static Class BLDDelegateClasses[2];
static BLDLocationCallback BLDOriginalCallbacks[2];
static NSUInteger BLDInstalledCount;
static const void *BLDManagerKey = &BLDManagerKey;
static const void *BLDInjectedLocationKey = &BLDInjectedLocationKey;

static void (*BLDOriginalSetDelegate)(id, SEL, id);
static void (*BLDOriginalStart)(id, SEL);
static void (*BLDOriginalStop)(id, SEL);
static void (*BLDOriginalSignificantStart)(id, SEL);
static void (*BLDOriginalSignificantStop)(id, SEL);
static void (*BLDOriginalRequest)(id, SEL);
static CLLocation *(*BLDOriginalLocation)(id, SEL);

@interface BLDManagerState : NSObject
@property(nonatomic, assign) CFRunLoopRef deliveryRunLoop;
@property(nonatomic,strong) dispatch_queue_t deliveryQueue;
@property(nonatomic) BOOL heldContinuous;
@property(nonatomic) BOOL continuous;
@property(nonatomic) BOOL lifecycleObserved;
@property(nonatomic) BOOL existingSubscription;
@property(nonatomic) BOOL significant;
@property(nonatomic) BOOL pending;
@property(nonatomic) BOOL oneShotPending;
@property(nonatomic) NSUInteger oneShotGeneration;
@property(nonatomic) NSUInteger pendingTicket;
@property(nonatomic) NSUInteger pendingGeneration;
@property(nonatomic) NSUInteger deliveredMask;
@property(nonatomic) double lastDelivery;
@property(nonatomic) double stationaryUntil;
@property(nonatomic, strong) CLLocation *getterLocation;
@property(nonatomic) double getterAt;
@property(nonatomic) NSUInteger getterGeneration;
@property(nonatomic) NSUInteger loopGeneration;
@property(nonatomic, strong) CLLocation *latestInjected;
@property(nonatomic) NSUInteger latestGeneration;
@end
@implementation BLDManagerState
- (instancetype)init {
    self = [super init];
    return self;
}
- (void)dealloc { if (_deliveryRunLoop) CFRelease(_deliveryRunLoop); }
@end

@protocol BLDBackgroundManager <NSObject>
@property(nonatomic) BOOL allowsBackgroundLocationUpdates;
@property(nonatomic) BOOL pausesLocationUpdatesAutomatically;
@end
@interface BLDBackgroundSnapshot : NSObject
@property(nonatomic) BOOL allowed;
@property(nonatomic) BOOL pauses;
@end
@implementation BLDBackgroundSnapshot
@end
static const void *BLDBackgroundKey=&BLDBackgroundKey;
BOOL BLDBackgroundPolicyApply(id object,BOOL enabled,BOOL locationModeAllowed) {
    @synchronized(object) {
        BLDBackgroundSnapshot *saved=objc_getAssociatedObject(object,BLDBackgroundKey);
        id<BLDBackgroundManager> manager=object;
        if(!enabled || !locationModeAllowed){
            if(saved){
                @try {
                    if(manager.allowsBackgroundLocationUpdates)manager.allowsBackgroundLocationUpdates=saved.allowed;
                    if(!manager.pausesLocationUpdatesAutomatically)manager.pausesLocationUpdatesAutomatically=saved.pauses;
                } @catch(NSException *exception){(void)exception;}
                objc_setAssociatedObject(object,BLDBackgroundKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return NO;
        }
        if(saved)return YES;
        for(NSString *name in @[@"allowsBackgroundLocationUpdates",@"setAllowsBackgroundLocationUpdates:",@"pausesLocationUpdatesAutomatically",@"setPausesLocationUpdatesAutomatically:"])
            if(![object respondsToSelector:NSSelectorFromString(name)])return NO;
        saved=[BLDBackgroundSnapshot new];
        @try {
            saved.allowed=manager.allowsBackgroundLocationUpdates;saved.pauses=manager.pausesLocationUpdatesAutomatically;
            manager.allowsBackgroundLocationUpdates=YES;manager.pausesLocationUpdatesAutomatically=NO;
            objc_setAssociatedObject(object,BLDBackgroundKey,saved,OBJC_ASSOCIATION_RETAIN_NONATOMIC);return YES;
        } @catch(NSException *exception){
            (void)exception;@try {manager.allowsBackgroundLocationUpdates=saved.allowed;manager.pausesLocationUpdatesAutomatically=saved.pauses;} @catch(NSException *restore){(void)restore;}
            return NO;
        }
    }
}

@interface BLDController : NSObject {
@public

    NSUInteger count;
    double speed;
    double accuracy;
    NSTimeInterval startedAt;
    BOOL enabled;
    NSUInteger received;
    NSUInteger injected;
    NSUInteger synthetic;
    NSUInteger generation;
    NSUInteger suppressed;
    NSUInteger intervalCount;
    double intervalTotal;
    double intervalLast;
}
@property(nonatomic, strong) NSHashTable<CLLocationManager *> *managers;
@property(nonatomic) BOOL backgroundEnabled;
@property(nonatomic,strong) NSData *routePoints;
@property(nonatomic,strong) NSData *routeOffsets;
@property(nonatomic,strong) NSData *routeDistances;
@property(nonatomic) double startedWall;
@property(nonatomic) BOOL paused;
@property(nonatomic) BOOL inBackground;
@property(nonatomic,strong) dispatch_source_t feedTimer;
@property(nonatomic) BOOL timerArmed;
@property(nonatomic) double checkpointAt;
@property(nonatomic) BOOL checkpointPending;
@property(nonatomic,strong) NSMutableArray<NSString *> *lifecycle;
@property(nonatomic,strong) NSMutableArray<NSString *> *resourceSamples;
@property(nonatomic) double previousCPU;
@property(nonatomic) double previousResourceAt;
@property(nonatomic) double stoppedElapsed;
@property(nonatomic,strong) NSDictionary *sessionConfiguration;
@property(nonatomic,copy) NSString *sessionError;
@property(nonatomic) BOOL nativeUIReady;
@property(nonatomic) BOOL restorePending;
@end
@implementation BLDController
@end

static BLDController *BLDShared(void) {
    static BLDController *controller;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        controller = [BLDController new];
        controller.managers = [NSHashTable weakObjectsHashTable];
        controller.backgroundEnabled = YES;
        controller.lifecycle = [NSMutableArray array];
        controller.resourceSamples = [NSMutableArray array];
#ifdef BLD_TEST_HOST
        controller.nativeUIReady = YES;
#endif
    });
    return controller;
}

static BLDSessionStore *BLDPlaybackStore(void) {
 static BLDSessionStore *store;static dispatch_once_t once;dispatch_once(&once,^{
#ifdef BLD_TEST_HOST
  NSURL *root=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
#else
  NSURL *root=[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
#endif
  store=[[BLDSessionStore alloc] initWithDirectory:[root URLByAppendingPathComponent:@"BumpLocationDebug/Playback" isDirectory:YES]];
 });return store;
}
static const double BLDFeedInterval = 1.0;
static const double BLDMovingMinimum = 0.9;
static const double BLDStationaryInterval = 5.0;
static const double BLDCheckpointInterval = 30.0;

BOOL BLDResumeEnabled(void) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:@"bld.autoResumeV3"];
    return value ? [value boolValue] : YES;
}
void BLDSetResumeEnabled(BOOL value) {
    [NSUserDefaults.standardUserDefaults setBool:value forKey:@"bld.autoResumeV3"];
    BLDController *controller = BLDShared();
    @synchronized(controller) { controller.restorePending = value && !controller.nativeUIReady && !controller.sessionConfiguration; }
}

static BOOL BLDCanDeliver(BLDController *controller) {
    return (controller->enabled || controller.paused) && controller.nativeUIReady &&
        (!controller.inBackground || controller.backgroundEnabled);
}

static double BLDElapsed(BLDController *controller, double now) {
    return controller->enabled ? MAX(0, now - controller->startedAt) : controller.stoppedElapsed;
}

static BOOL BLDSampleAt(BLDController *controller, double elapsed, BLDSample *sample, size_t *index) {
    return BLDIndexedRouteSample(controller.routePoints.bytes, controller.routeOffsets.bytes,
        controller.routeDistances.bytes, controller->count, controller->speed, elapsed, sample, index);
}

static NSDictionary *BLDProgress(NSDictionary *configuration, NSString *state, double elapsed,
                                 double now, double startedWall, BOOL background, size_t index) {
    return @{@"id":configuration[@"id"], @"state":state, @"elapsed":@(elapsed), @"pointIndex":@(index),
        @"continuous":@(now), @"boot":BLDBootToken(), @"wall":@(NSDate.date.timeIntervalSince1970),
        @"startedWall":@(startedWall), @"background":@(background)};
}

static NSString *BLDPlaybackState(BLDController *controller) {
    if (controller->enabled) return @"playing";
    return controller.paused ? @"paused" : @"stopped";
}

static BOOL BLDCheckpoint(void) {
    @synchronized(BLDPlaybackStore()) {
        BLDController *controller = BLDShared();
        NSDictionary *progress;
        @synchronized(controller) {
            if (!controller.sessionConfiguration) return YES;
            double now = BLDContinuousTime(), elapsed = BLDElapsed(controller, now);
            BLDSample sample;
            size_t index = 0;
            BLDSampleAt(controller, elapsed, &sample, &index);
            progress = BLDProgress(controller.sessionConfiguration, BLDPlaybackState(controller), elapsed,
                now, controller.startedWall, controller.backgroundEnabled, index);
        }
        NSError *error = nil;
        BOOL ok = [BLDPlaybackStore() saveProgress:progress error:&error];
        @synchronized(controller) { controller.sessionError = ok ? nil : error.localizedDescription; }
        return ok;
    }
}

static void BLDUpdateFeedTimer(void);

// Retain only an actually observed app queue. Never dispatch_sync or guess a queue.
static dispatch_queue_t BLDObservedQueue(void) {
 const char *label=dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
 if(!label || strcmp(label,"LocationManagerProvider.workQueue"))return NSThread.isMainThread?dispatch_get_main_queue():nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
 dispatch_queue_t queue=dispatch_get_current_queue();
#pragma clang diagnostic pop
 return queue;
}
static NSInteger BLDDelegateIndex(id delegate) {
    if (!delegate) return -1;
    for (Class cls = object_getClass(delegate); cls; cls = class_getSuperclass(cls)) {
        for (NSUInteger i = 0; i < 2; i++) {
            if (BLDDelegateClasses[i] && cls == BLDDelegateClasses[i]) return (NSInteger)i;
        }
    }
    return -1;
}

static BLDManagerState *BLDState(CLLocationManager *manager, BOOL create) {
    @synchronized(manager) {
        BLDManagerState *state = objc_getAssociatedObject(manager, BLDManagerKey);
        if (!state && create) {
            state = [BLDManagerState new];
            objc_setAssociatedObject(manager, BLDManagerKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            BLDController *controller = BLDShared();
            @synchronized(controller) { [controller.managers addObject:manager]; }
        }
        return state;
    }
}

static BOOL BLDShouldHold(CLLocationManager *manager) {
 BLDController *c=BLDShared();BOOL active;@synchronized(c){active=c->enabled && c.backgroundEnabled;}
 return active && BLDNativeUIReady() && BLDDelegateIndex(manager.delegate)>=0;
}
static void BLDUpdateBackground(CLLocationManager *manager) {
 BLDManagerState *state=BLDState(manager,NO);if(!state)return;
 dispatch_queue_t queue;CFRunLoopRef loop=NULL;
 @synchronized(state){queue=state.deliveryQueue;if(state.deliveryRunLoop)loop=(CFRunLoopRef)CFRetain(state.deliveryRunLoop);}
 if(!queue && !loop)return;
 __weak CLLocationManager *weakManager=manager;
 void (^apply)(void)=^{
  CLLocationManager *current=weakManager;if(!current)return;
  BLDManagerState *currentState=BLDState(current,NO);if(!currentState)return;
  BOOL hold=BLDShouldHold(current),continuous=NO,release=NO;
  @synchronized(currentState){continuous=currentState.continuous || currentState.heldContinuous || currentState.existingSubscription;if(!hold && currentState.heldContinuous){release=!currentState.continuous;currentState.heldContinuous=NO;}}
  if(release && BLDOriginalStop)BLDOriginalStop(current,@selector(stopUpdatingLocation));
  BOOL allowed=NO;
#ifndef BLD_TEST_HOST
  id modes=NSBundle.mainBundle.infoDictionary[@"UIBackgroundModes"];allowed=[modes isKindOfClass:NSArray.class] && [modes containsObject:@"location"];
#endif
  BLDBackgroundPolicyApply(current,hold && continuous,allowed);
 };
 if(loop && CFRunLoopGetCurrent()==loop)apply();
 else if(queue)dispatch_async(queue,apply);
 else {CFRunLoopPerformBlock(loop,kCFRunLoopCommonModes,apply);CFRunLoopWakeUp(loop);}
 if(loop)CFRelease(loop);
}
void BLDSetBackgroundEnabled(BOOL enabled) {
    BLDController *controller = BLDShared();
    NSArray *managers;
    @synchronized(controller) {
        if (controller.backgroundEnabled == enabled) return;
        controller.backgroundEnabled = enabled;
        if (controller.inBackground) controller->generation++;
        managers = controller.managers.allObjects;
    }
    BLDUpdateFeedTimer();
    for (CLLocationManager *manager in managers) BLDUpdateBackground(manager);
    BLDCheckpointSession();
}

BOOL BLDBackgroundEnabled(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) { return controller.backgroundEnabled; }
}

static CLLocation *BLDMakeLocation(BLDSample sample, double accuracy, NSUInteger generation) {
    CLLocation *location = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(sample.point.latitude, sample.point.longitude)
        altitude:0 horizontalAccuracy:accuracy verticalAccuracy:-1 course:sample.course courseAccuracy:(sample.course < 0 ? -1 : 5)
        speed:sample.speed speedAccuracy:0.2 timestamp:NSDate.date];
    objc_setAssociatedObject(location, BLDInjectedLocationKey, @(generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return location;
}

static CLLocation *BLDPrepareDelivery(BLDManagerState *state, NSInteger index, NSUInteger generation,
                                      BOOL synthetic, BOOL requested, CLLocation *forwarded) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        if (!BLDCanDeliver(controller) || controller->generation != generation) return nil;
        @synchronized(state) {
            NSUInteger mask = 1UL << index;
            BOOL sameGeneration = state.latestGeneration == generation && state.latestInjected;
            if (forwarded) {
                // The provider can feed a second native delegate. Pass the exact fix once.
                if (sameGeneration && forwarded == state.latestInjected && !(state.deliveredMask & mask)) {
                    state.deliveredMask |= mask;
                    return forwarded;
                }
                controller->suppressed++;
                return nil;
            }
            BOOL pending = state.oneShotPending && state.oneShotGeneration == generation;
            if (synthetic && requested && !pending) return nil;
            BOOL oneShot = (!synthetic || requested) && pending;
            if (oneShot) state.oneShotPending = NO;
            double now = BLDContinuousTime();
            double interval = sameGeneration ? now - state.lastDelivery : INFINITY;
            if (!oneShot && (interval < BLDMovingMinimum ||
                (interval < BLDStationaryInterval && now < state.stationaryUntil))) {
                controller->suppressed++;
                return nil;
            }
            BLDSample sample;
            size_t point = 0;
            if (!BLDSampleAt(controller, BLDElapsed(controller, now), &sample, &point)) return nil;
            if (controller.paused) { sample.speed = 0; sample.course = -1; }
            CLLocation *previous = state.latestInjected;
            if (!oneShot && interval < BLDStationaryInterval && sample.speed == 0 && previous.speed == 0 &&
                sample.point.latitude == previous.coordinate.latitude && sample.point.longitude == previous.coordinate.longitude) {
                controller->suppressed++;
                return nil;
            }
            CLLocation *location = BLDMakeLocation(sample, controller->accuracy, generation);
            state.latestInjected = location;
            state.latestGeneration = generation;
            state.lastDelivery = now;
            state.stationaryUntil = 0;
            if (sample.speed == 0) {
                const double *offsets = controller.routeOffsets.bytes;
                state.stationaryUntil = !controller.paused && offsets && point + 1 < controller->count
                    ? controller->startedAt + offsets[point + 1] : INFINITY;
            }
            state.deliveredMask = mask;
            controller->injected++;
            if (synthetic) controller->synthetic++;
            if (sameGeneration) {
                controller->intervalCount++;
                controller->intervalLast = interval;
                controller->intervalTotal += interval;
            }
            return location;
        }
    }
}

static void BLDReceivedLocations(id delegate, SEL selector, CLLocationManager *manager, NSArray<CLLocation *> *locations) {
    NSInteger index = BLDDelegateIndex(delegate);
    if (index < 0 || !BLDOriginalCallbacks[index]) return;
    BLDController *controller = BLDShared();
    CLLocation *last = locations.lastObject;
    BOOL tagged = last && objc_getAssociatedObject(last, BLDInjectedLocationKey) != nil;
    BLDManagerState *state = BLDState(manager, !tagged);
    if (!tagged && manager.delegate == delegate) {
        BOOL deliveryChanged = NO;
        @synchronized(state) {
            if (!state.lifecycleObserved) state.existingSubscription = YES;
            CFRunLoopRef current = CFRunLoopGetCurrent();
            dispatch_queue_t queue = BLDObservedQueue();
            if (state.deliveryRunLoop != current || state.deliveryQueue != queue) {
                state.deliveryQueue = queue;
                if (state.deliveryRunLoop) CFRelease(state.deliveryRunLoop);
                state.deliveryRunLoop = (CFRunLoopRef)CFRetain(current);
                state.loopGeneration++;
                state.pending = NO;
                deliveryChanged = YES;
            }
        }
        @synchronized(controller) { controller->received++; }
        if (deliveryChanged) BLDUpdateBackground(manager);
    }
    NSUInteger generation;
    BOOL active;
    @synchronized(controller) { generation = controller->generation; active = BLDCanDeliver(controller); }
    if ((!active || !last) && !tagged) {
        BLDOriginalCallbacks[index](delegate, selector, manager, locations);
        return;
    }
    if (!state) return;
    NSUInteger taggedGeneration = tagged ? [objc_getAssociatedObject(last, BLDInjectedLocationKey) unsignedIntegerValue] : generation;
    CLLocation *location = BLDPrepareDelivery(state, index, taggedGeneration, NO, NO, tagged ? last : nil);
    if (location) BLDOriginalCallbacks[index](delegate, selector, manager, tagged ? locations : @[location]);
}

static void BLDSchedule(CLLocationManager *manager, BOOL oneShot) {
    BLDController *controller = BLDShared();
    NSUInteger generation;
    @synchronized(controller) {
        if (!BLDCanDeliver(controller)) return;
        generation = controller->generation;
    }
    BLDManagerState *state = BLDState(manager, NO);
    if (!state) return;
    CFRunLoopRef loop = NULL;
    dispatch_queue_t queue;
    NSUInteger loopGeneration, ticket;
    @synchronized(state) {
        if ((!state.deliveryRunLoop && !state.deliveryQueue) ||
            (state.pending && state.pendingGeneration == generation) ||
            (!oneShot && !state.continuous && !state.significant && !state.heldContinuous && !state.existingSubscription)) return;
        double now = BLDContinuousTime();
        if (!oneShot && !(state.oneShotPending && state.oneShotGeneration == generation) &&
            state.latestGeneration == generation && now < state.stationaryUntil && now - state.lastDelivery < BLDStationaryInterval) return;
        state.pending = YES;
        state.pendingGeneration = generation;
        ticket = ++state.pendingTicket;
        loopGeneration = state.loopGeneration;
        queue = state.deliveryQueue;
        if (state.deliveryRunLoop) loop = (CFRunLoopRef)CFRetain(state.deliveryRunLoop);
    }
    __weak CLLocationManager *weakManager = manager;
    __weak BLDManagerState *weakState = state;
    void (^delivery)(void) = ^{
        @autoreleasepool {
            BLDManagerState *currentState = weakState;
            if (!currentState) return;
            BOOL shouldDeliver, requested;
            @synchronized(currentState) {
                if (currentState.loopGeneration != loopGeneration || currentState.pendingTicket != ticket) return;
                currentState.pending = NO;
                requested = oneShot || (currentState.oneShotPending && currentState.oneShotGeneration == generation);
                shouldDeliver = requested || currentState.continuous || currentState.significant || currentState.heldContinuous || currentState.existingSubscription;
            }
            CLLocationManager *currentManager = weakManager;
            if (!currentManager || !shouldDeliver) return;
            id delegate = currentManager.delegate;
            NSInteger index = BLDDelegateIndex(delegate);
            if (index < 0) return;
            CLLocation *location = BLDPrepareDelivery(currentState, index, generation, YES, requested, nil);
            if (location) BLDOriginalCallbacks[index](delegate, @selector(locationManager:didUpdateLocations:), currentManager, @[location]);
        }
    };
    if (queue) dispatch_async(queue, delivery);
    else { CFRunLoopPerformBlock(loop, kCFRunLoopCommonModes, delivery); CFRunLoopWakeUp(loop); }
    if (loop) CFRelease(loop);
}

static void BLDSampleResources(void);

static void BLDUpdateFeedTimer(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        BOOL active = controller->enabled && BLDCanDeliver(controller);
        if (active == controller.timerArmed) return;
        if (!controller.feedTimer) {
            dispatch_queue_t queue = dispatch_queue_create("com.ayato.bumpdebug.feed", DISPATCH_QUEUE_SERIAL);
            dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
            dispatch_source_set_timer(timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
            dispatch_source_set_event_handler(timer, ^{
                @autoreleasepool {
                    BLDController *current = BLDShared();
                    NSArray *managers;
                    BOOL checkpoint = NO;
                    @synchronized(current) {
                        if (!current->enabled || !BLDCanDeliver(current)) return;
                        managers = current.managers.allObjects;
                        double now = BLDContinuousTime();
                        if (now >= current.checkpointAt) {
                            current.checkpointAt = now + BLDCheckpointInterval;
                            checkpoint = YES;
                        }
                    }
                    for (CLLocationManager *manager in managers) BLDSchedule(manager, NO);
                    if (checkpoint) { BLDSampleResources(); BLDCheckpointSession(); }
                }
            });
            controller.feedTimer = timer;
            dispatch_activate(timer);
        }
        controller.timerArmed = active;
        uint64_t interval = (uint64_t)(BLDFeedInterval * NSEC_PER_SEC);
        dispatch_source_set_timer(controller.feedTimer, active ? dispatch_time(DISPATCH_TIME_NOW, interval) : DISPATCH_TIME_FOREVER,
            active ? interval : DISPATCH_TIME_FOREVER, active ? NSEC_PER_SEC / 20 : 0);
    }
}

static BOOL BLDConfigure(NSArray *route, NSArray *offsets, double speed, double accuracy, double elapsed,
                         double startedWall, BOOL background, BOOL paused, NSError **error) {
    NSString *reason = nil;
    if (!route.count || route.count > BLD_ROUTE_MAX_POINTS || (offsets && offsets.count != route.count) ||
        !isfinite(speed) || speed < 0 || !isfinite(accuracy) || accuracy <= 0 || !isfinite(elapsed) || elapsed < 0) {
        reason = @"経路・時刻・速度・精度を確認してください。";
    }
    NSMutableData *pointsData = nil, *offsetData = nil, *distanceData = nil;
    if (!reason) {
        pointsData = [NSMutableData dataWithLength:route.count * sizeof(BLDPoint)];
        offsetData = offsets ? [NSMutableData dataWithLength:route.count * sizeof(double)] : nil;
        distanceData = [NSMutableData dataWithLength:route.count * sizeof(double)];
        BLDPoint *points = pointsData.mutableBytes;
        double *times = offsetData.mutableBytes;
        for (NSUInteger i = 0; i < route.count; ++i) {
            id pair = route[i];
            if (![pair isKindOfClass:NSArray.class] || [pair count] != 2 || ![pair[0] isKindOfClass:NSNumber.class] ||
                ![pair[1] isKindOfClass:NSNumber.class] || (offsets && ![offsets[i] isKindOfClass:NSNumber.class])) {
                reason = @"座標・時刻の形式が不正です。";
                break;
            }
            points[i] = (BLDPoint){[pair[0] doubleValue], [pair[1] doubleValue]};
            if (times) times[i] = [offsets[i] doubleValue];
        }
        if (!reason && !BLDPrepareRoute(points, times, route.count, distanceData.mutableBytes)) reason = @"座標・時刻の範囲が不正です。";
    }
    if (!reason && !BLDInstallHooks()) reason = @"このバージョンの位置更新処理を確認できません。";
    if (reason) {
        if (error) *error = [NSError errorWithDomain:@"BumpLocationDebug" code:1 userInfo:@{NSLocalizedDescriptionKey:reason}];
        return NO;
    }

    NSMutableDictionary *configuration = [@{@"id":NSUUID.UUID.UUIDString, @"points":route, @"speed":@(speed),
        @"accuracy":@(accuracy), @"background":@(background), @"mode":offsets ? @"gpxTime" : @"manualSpeed"} mutableCopy];
    if (offsets) configuration[@"offsets"] = offsets;
    BLDSample sample;
    size_t index = 0;
    BLDIndexedRouteSample(pointsData.bytes, offsetData.bytes, distanceData.bytes, route.count, speed, elapsed, &sample, &index);
    BLDController *controller = BLDShared();
    NSArray *managers;
    @synchronized(BLDPlaybackStore()) {
        double now = BLDContinuousTime();
        if (startedWall <= 0) startedWall = NSDate.date.timeIntervalSince1970;
        NSDictionary *progress = BLDProgress(configuration, paused ? @"paused" : @"playing", elapsed, now, startedWall, background, index);
        if (![BLDPlaybackStore() saveSession:configuration progress:progress error:error]) return NO;
        // Only the compact route and its session ID are needed after the snapshot is written.
        @synchronized(controller) {
            controller.routePoints = pointsData;
            controller.routeOffsets = offsetData;
            controller.routeDistances = distanceData;
            controller->count = route.count;
            controller->speed = speed;
            controller->accuracy = accuracy;
            controller->startedAt = now - elapsed;
            controller.startedWall = startedWall;
            controller.stoppedElapsed = elapsed;
            controller.sessionConfiguration = @{@"id":configuration[@"id"]};
            controller.backgroundEnabled = background;
            controller.sessionError = nil;
            controller.restorePending = NO;
            controller.paused = paused;
            controller.checkpointAt = now + BLDCheckpointInterval;
            controller->generation++;
            controller->enabled = !paused;
            managers = controller.managers.allObjects;
        }
    }
    BLDUpdateFeedTimer();
    for (CLLocationManager *manager in managers) BLDUpdateBackground(manager);
    return YES;
}

BOOL BLDStart(NSArray *route, double speed, double accuracy, NSError **error) {
    return BLDConfigure(route, nil, speed, accuracy, 0, 0, BLDBackgroundEnabled(), NO, error);
}
BOOL BLDStartTimed(NSArray *route, NSArray *offsets, double accuracy, NSError **error) {
    return BLDConfigure(route, offsets, 0, accuracy, 0, 0, BLDBackgroundEnabled(), NO, error);
}

static dispatch_queue_t BLDSessionQueue(void) {
    static dispatch_once_t once;
    static dispatch_queue_t queue;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.ayato.bumpdebug.session", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static BOOL BLDLoadPlayback(BOOL automatic, NSError **error) {
    BLDController *controller = BLDShared();
    @synchronized(BLDPlaybackStore()) {
        @synchronized(controller) { if (controller->enabled) return YES; }
        NSDictionary *saved = [BLDPlaybackStore() load:error];
        if (!saved) return NO;
        NSDictionary *configuration = saved[@"configuration"], *progress = saved[@"progress"];
        NSString *state = progress[@"state"] ?: ([progress[@"active"] boolValue] ? @"playing" : @"stopped");
        if ([state isEqual:@"stopped"]) return NO;
        double wall = NSDate.date.timeIntervalSince1970;
        double elapsed = BLDResumeElapsed(progress, BLDContinuousTime(), BLDBootToken(), wall);
        double startedWall = progress[@"startedWall"] ? [progress[@"startedWall"] doubleValue] : wall - elapsed;
        BOOL background = [progress[@"background"] ?: configuration[@"background"] boolValue];
        return BLDConfigure(configuration[@"points"], configuration[@"offsets"], [configuration[@"speed"] doubleValue],
            [configuration[@"accuracy"] doubleValue], elapsed, startedWall, background, automatic && [state isEqual:@"paused"], error);
    }
}

BOOL BLDRestoreSession(NSError **error) { return BLDResumeEnabled() && BLDLoadPlayback(YES, error); }
BOOL BLDResumeSavedSession(NSError **error) { return BLDLoadPlayback(NO, error); }

void BLDCheckpointSession(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        if (controller.checkpointPending || !controller.sessionConfiguration) return;
        controller.checkpointPending = YES;
    }
    dispatch_async(BLDSessionQueue(), ^{
        @synchronized(controller) { controller.checkpointPending = NO; }
        BLDCheckpoint();
    });
}

static void BLDSetPlaybackInactive(BOOL paused) {
    BLDController *controller = BLDShared();
    NSArray *managers;
    @synchronized(BLDPlaybackStore()) {
        @synchronized(controller) {
            controller.restorePending = NO;
            if (paused && !controller->enabled) return;
            if (controller->enabled) controller.stoppedElapsed = BLDElapsed(controller, BLDContinuousTime());
            controller->enabled = NO;
            controller.paused = paused;
            controller->generation++;
            managers = controller.managers.allObjects;
        }
        if (controller.sessionConfiguration) {
            BLDCheckpoint();
        } else {
            NSError *error = nil;
            NSDictionary *saved = [BLDPlaybackStore() load:&error];
            if (saved) {
                NSDictionary *old = saved[@"progress"], *configuration = saved[@"configuration"];
                double elapsed = BLDResumeElapsed(old, BLDContinuousTime(), BLDBootToken(), NSDate.date.timeIntervalSince1970);
                NSDictionary *progress = BLDProgress(configuration, @"stopped", elapsed, BLDContinuousTime(),
                    [old[@"startedWall"] doubleValue], [old[@"background"] ?: configuration[@"background"] boolValue], [old[@"pointIndex"] unsignedIntegerValue]);
                [BLDPlaybackStore() saveProgress:progress error:&error];
            }
            if (error) @synchronized(controller) { controller.sessionError = error.localizedDescription; }
        }
    }
    BLDUpdateFeedTimer();
    for (CLLocationManager *manager in managers) BLDUpdateBackground(manager);
}

void BLDPause(void) { BLDSetPlaybackInactive(YES); }
void BLDStop(void) { BLDSetPlaybackInactive(NO); }

BOOL BLDNativeUIReady(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) { return controller.nativeUIReady; }
}
void BLDPrepareDeferredRestore(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        controller.nativeUIReady = NO;
        controller.restorePending = BLDResumeEnabled();
        controller->enabled = NO;
        controller.paused = NO;
        controller.sessionConfiguration = nil;
        controller.routePoints = nil;
        controller.routeOffsets = nil;
        controller.routeDistances = nil;
        controller->count = 0;
        controller->generation++;
    }
    BLDUpdateFeedTimer();
}
void BLDSetNativeUIReady(BOOL ready) {
    BLDController *controller = BLDShared();
    NSArray *managers;
    BOOL restore;
    NSUInteger generation;
    @synchronized(controller) {
        if (controller.nativeUIReady == ready) return;
        controller.nativeUIReady = ready;
        generation = ++controller->generation;
        managers = controller.managers.allObjects;
        restore = ready && controller.restorePending;
    }
    BLDUpdateFeedTimer();
    if (restore) dispatch_async(BLDSessionQueue(), ^{
        @synchronized(BLDPlaybackStore()) {
            @synchronized(controller) {
                if (!controller.restorePending || !controller.nativeUIReady || controller->generation != generation) return;
                controller.restorePending = NO;
            }
            NSError *error = nil;
            BLDRestoreSession(&error);
            if (error) @synchronized(controller) { controller.sessionError = error.localizedDescription; }
        }
    });
    for (CLLocationManager *manager in managers) BLDUpdateBackground(manager);
}

BOOL BLDIsEnabled(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) { return controller->enabled; }
}

BOOL BLDIsPaused(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) { return controller.paused; }
}

void BLDRecordLifecycle(NSString *event, BOOL inBackground) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        if (controller.inBackground != inBackground && !controller.backgroundEnabled) controller->generation++;
        controller.inBackground = inBackground;
        [controller.lifecycle addObject:[NSString stringWithFormat:@"t=%.1f %@", BLDContinuousTime(), event]];
        if (controller.lifecycle.count > 16) [controller.lifecycle removeObjectAtIndex:0];
    }
    BLDUpdateFeedTimer();
    BLDCollectResourceSample();
    BLDCheckpointSession();
}

static void BLDSampleResources(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        double now = BLDContinuousTime();
        if (controller.previousResourceAt && now - controller.previousResourceAt < 5) return;
        struct rusage usage;
        kern_return_t result;
        task_vm_info_data_t memory = {0};
        mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
        result = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&memory, &count);
        NSString *footprint = result == KERN_SUCCESS && count >= TASK_VM_INFO_REV1_COUNT
            ? [NSString stringWithFormat:@"%.1f MiB", memory.phys_footprint / (1024.0 * 1024.0)] : @"n/a";
        NSString *cpu = @"n/a";
        if (getrusage(RUSAGE_SELF, &usage) == 0) {
            double used = usage.ru_utime.tv_sec + usage.ru_stime.tv_sec + (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6;
            if (controller.previousResourceAt) cpu = [NSString stringWithFormat:@"%.1f%%", 100 * MAX(0, used - controller.previousCPU) / (now - controller.previousResourceAt)];
            controller.previousCPU = used;
        }
        controller.previousResourceAt = now;
        NSArray *thermal = @[@"nominal", @"fair", @"serious", @"critical"];
        NSInteger state = NSProcessInfo.processInfo.thermalState;
        [controller.resourceSamples addObject:[NSString stringWithFormat:@"t=%.1f %@ %@ CPU=%@ footprint=%@ thermal=%@", now,
            controller.inBackground ? @"background" : @"foreground", BLDPlaybackState(controller), cpu, footprint,
            state >= 0 && (NSUInteger)state < thermal.count ? thermal[(NSUInteger)state] : @"unknown"]];
        if (controller.resourceSamples.count > 24) [controller.resourceSamples removeObjectAtIndex:0];
    }
}

void BLDCollectResourceSample(void) {
    dispatch_async(BLDSessionQueue(), ^{ BLDSampleResources(); });
}

NSString *BLDPerformanceStatus(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        NSString *interval = controller->intervalCount ? [NSString stringWithFormat:@"%.2fs / 平均 %.2fs", controller->intervalLast,
            controller->intervalTotal / controller->intervalCount] : @"未計測";
        BLDSample sample;
        size_t index = 0;
        double elapsed = BLDElapsed(controller, BLDContinuousTime());
        NSString *position = @"位置：未設定";
        if (BLDSampleAt(controller, elapsed, &sample, &index)) {
            position = [NSString stringWithFormat:@"位置：%zu / %zu (%.8f, %.8f)・経過 %.3f秒",
                index + 1, controller->count, sample.point.latitude, sample.point.longitude, elapsed];
        }
        return [NSString stringWithFormat:@"注入抑制：%lu\n注入間隔（同一マネージャー）：%@\n配信タイマー稼働数：%d\n%@\n%@\n%@",
            (unsigned long)controller->suppressed, interval, controller.timerArmed, position,
            [controller.resourceSamples componentsJoinedByString:@"\n"], [controller.lifecycle componentsJoinedByString:@"\n"]];
    }
}

NSString *BLDStatusText(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) {
        NSString *state = controller->enabled ? (controller.nativeUIReady ? @"ON" : @"待機（初期設定中）") : controller.paused ? @"一時停止" : @"OFF";
        NSMutableString *status = [NSMutableString stringWithFormat:@"位置情報の置換：%@\n対象フック：%lu/2\n更新の受信：%lu　注入：%lu（定期：%lu）",
            state, (unsigned long)BLDInstalledCount, (unsigned long)controller->received, (unsigned long)controller->injected, (unsigned long)controller->synthetic];
        if (controller.routePoints) {
            BLDSample sample;
            size_t index = 0;
            double elapsed = BLDElapsed(controller, BLDContinuousTime());
            if (BLDSampleAt(controller, elapsed, &sample, &index)) {
                const double *distances = controller.routeDistances.bytes, *offsets = controller.routeOffsets.bytes;
                size_t last = controller->count - 1;
                double duration = offsets ? offsets[last] : controller->speed > 0 ? distances[last] / controller->speed : 0;
                double travelled = !offsets ? MIN(distances[last], elapsed * controller->speed) : distances[last];
                if (offsets && index < last) travelled = distances[index] + (distances[index+1] - distances[index]) *
                    ((elapsed - offsets[index]) / (offsets[index+1] - offsets[index]));
                [status appendFormat:@"\n%@：%.0f / %.0f秒（%@）\n地点：%zu / %zu\n移動距離：%.3f / %.3fkm",
                    offsets ? @"GPX時刻再生" : @"手動速度再生", duration > 0 ? MIN(elapsed, duration) : elapsed, duration,
                    sample.finished ? @"到着" : (sample.speed == 0 ? @"滞在" : @"移動"), index + 1, controller->count,
                    travelled / 1000, distances[last] / 1000];
            }
        }
        if (controller.sessionError) [status appendFormat:@"\n再開保存エラー：%@", controller.sessionError];
        return status;
    }
}

BOOL BLDIsSupportedBundleInfo(NSDictionary *info) {
    NSString *identifier = info[@"CFBundleIdentifier"];
    if (![identifier isKindOfClass:NSString.class]) return NO;
    BOOL allowed = NO;
    for (NSString *base in @[@"co.amo.ios.location", @"com.ayato.bumpdebug"]) {
        if ([identifier isEqualToString:base]) { allowed = YES; break; }
        NSString *prefix = [base stringByAppendingString:@"."];
        if ([identifier hasPrefix:prefix]) {
            NSString *suffix = [identifier substringFromIndex:prefix.length];
            NSCharacterSet *teamCharacters = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"];
            if (suffix.length == 10 && [suffix rangeOfCharacterFromSet:teamCharacters.invertedSet].location == NSNotFound) { allowed = YES; break; }
        }
    }
    return allowed && [info[@"CFBundleShortVersionString"] isEqualToString:@"2.135.0"] &&
        [info[@"CFBundleVersion"] isEqualToString:@"261126153935"] &&
        [info[@"CFBundleExecutable"] isEqualToString:@"Location"];
}

NSURL *BLDResolveGroupContainer(NSFileManager *files, NSURL *original, NSString *group) {
    if (original || ![group isEqualToString:@"group.co.amo"]) return original;
    // The original App Group is unavailable after signing with another team.
    // This fallback is app-private and does not share extension containers.
    NSURL *support = [files URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    if (!support) return nil;
    NSURL *fallback = [support URLByAppendingPathComponent:@"BumpLocationDebug/GroupContainer" isDirectory:YES];
    NSError *error = nil;
    if (![files createDirectoryAtURL:fallback withIntermediateDirectories:YES attributes:nil error:&error]) return nil;
    return fallback;
}

static atomic_uint BLDNativeGroupCount, BLDPrivateGroupCount, BLDMissingGroupCount;

NSString *BLDGroupResolutionStatus(void) {
    return [NSString stringWithFormat:@"appGroup native=%u private=%u missing=%u",
        atomic_load_explicit(&BLDNativeGroupCount, memory_order_relaxed),
        atomic_load_explicit(&BLDPrivateGroupCount, memory_order_relaxed),
        atomic_load_explicit(&BLDMissingGroupCount, memory_order_relaxed)];
}

#ifndef BLD_TEST_HOST
static NSURL *(*BLDOriginalGroupContainer)(id, SEL, NSString *);
static NSURL *BLDGroupContainer(id files, SEL selector, NSString *group) {
    NSURL *original = BLDOriginalGroupContainer(files, selector, group);
    NSURL *resolved = BLDResolveGroupContainer(files, original, group);
    if ([group isEqualToString:@"group.co.amo"]) {
        atomic_uint *counter = original ? &BLDNativeGroupCount : resolved ? &BLDPrivateGroupCount : &BLDMissingGroupCount;
        atomic_fetch_add_explicit(counter, 1, memory_order_relaxed);
    }
    return resolved;
}
static BOOL BLDInstallContainerFallback(void) {
    if (BLDOriginalGroupContainer) return YES;
    Method method = class_getInstanceMethod(NSFileManager.class, @selector(containerURLForSecurityApplicationGroupIdentifier:));
    if (!method) return NO;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (signature.numberOfArguments != 3 || signature.methodReturnType[0] != '@' ||
        [signature getArgumentTypeAtIndex:2][0] != '@') return NO;
    BLDOriginalGroupContainer = (void *)method_setImplementation(method, (IMP)BLDGroupContainer);
    return YES;
}
#endif


static void BLDSetDelegate(id manager, SEL selector, id delegate) {
    id previous = [manager delegate];
    BLDOriginalSetDelegate(manager, selector, delegate);
    BLDManagerState *state = BLDState(manager, BLDDelegateIndex(delegate) >= 0);
    if (state) {
        @synchronized(state) {
            state.lifecycleObserved = YES;
            if (previous != delegate) {
                state.loopGeneration++;
                state.pending = NO;
                state.oneShotPending = NO;
                state.latestInjected = nil;
                state.getterLocation = nil;
                state.stationaryUntil = 0;
            }
        }
        BLDUpdateBackground(manager);
    }
}
static void BLDStartUpdating(id manager, SEL selector) {
    BLDManagerState *state = BLDState(manager, YES);
    @synchronized(state) { state.lifecycleObserved=YES;state.continuous = YES; }
    BLDOriginalStart(manager, selector);
    BLDUpdateBackground(manager);
}
static void BLDStopUpdating(id manager, SEL selector) {
    BLDManagerState *state = BLDState(manager, NO);
    BOOL hold=state && BLDShouldHold(manager);
    if(state)@synchronized(state){hold=hold && (state.continuous || state.heldContinuous || state.existingSubscription);state.lifecycleObserved=YES;state.existingSubscription=NO;state.continuous=NO;if(hold)state.heldContinuous=YES;}
    if(!hold)BLDOriginalStop(manager,selector);
    BLDUpdateBackground(manager);
}
static void BLDStartSignificant(id manager, SEL selector) {
    BLDManagerState *state = BLDState(manager, YES);
    @synchronized(state) { state.lifecycleObserved=YES;state.significant = YES; }
    BLDOriginalSignificantStart(manager, selector);
}
static void BLDStopSignificant(id manager, SEL selector) {
    BLDManagerState *state = BLDState(manager, NO);
    if (state) @synchronized(state) { state.significant = NO; }
    BLDOriginalSignificantStop(manager, selector);
}
static void BLDRequestLocation(id manager, SEL selector) {
    BLDController *controller = BLDShared();
    if (BLDDelegateIndex([manager delegate]) >= 0) {
        BLDManagerState *state = BLDState(manager, YES);
        @synchronized(controller) {
            @synchronized(state) {
                state.lifecycleObserved = YES;
                state.oneShotPending = BLDCanDeliver(controller);
                state.oneShotGeneration = controller->generation;
            }
        }
    }
    BLDOriginalRequest(manager, selector);
    BLDSchedule(manager, YES);
}

static CLLocation *BLDCurrentLocation(id manager, SEL selector) {
    if (BLDDelegateIndex([manager delegate]) >= 0) {
        BLDManagerState *state = BLDState(manager, YES);
        BLDController *controller = BLDShared();
        @synchronized(controller) {
            if (BLDCanDeliver(controller)) {
                @synchronized(state) {
                    double now = BLDContinuousTime();
                    if (state.latestGeneration == controller->generation && state.latestInjected &&
                        (now < state.stationaryUntil || now - state.lastDelivery <= BLDFeedInterval + 0.1)) return state.latestInjected;
                    if (state.getterGeneration == controller->generation && state.getterLocation && now - state.getterAt < 0.05) return state.getterLocation;
                    BLDSample sample;
                    if (BLDSampleAt(controller, BLDElapsed(controller, now), &sample, NULL)) {
                        if (controller.paused) { sample.speed = 0; sample.course = -1; }
                        state.getterLocation = BLDMakeLocation(sample, controller->accuracy, controller->generation);
                        state.getterAt = now;
                        state.getterGeneration = controller->generation;
                        return state.getterLocation;
                    }
                }
            }
        }
    }
    return BLDOriginalLocation(manager, selector);
}

static BOOL BLDIsObjectArgument(const char *encoding) {
    return encoding && encoding[0] == '@';
}
static BOOL BLDCallbackIsCompatible(Method method) {
    if (!method) return NO;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    return signature.numberOfArguments == 4 && !strcmp(signature.methodReturnType, @encode(void)) &&
        BLDIsObjectArgument([signature getArgumentTypeAtIndex:0]) &&
        !strcmp([signature getArgumentTypeAtIndex:1], @encode(SEL)) &&
        BLDIsObjectArgument([signature getArgumentTypeAtIndex:2]) &&
        BLDIsObjectArgument([signature getArgumentTypeAtIndex:3]);
}
static BOOL BLDManagerMethodCompatible(SEL selector, const char *returnType, NSUInteger arguments) {
    Method method = class_getInstanceMethod(CLLocationManager.class, selector);
    if (!method) return NO;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (signature.numberOfArguments != arguments) return NO;
    if (returnType[0] == '@') { if (!BLDIsObjectArgument(signature.methodReturnType)) return NO; }
    else if (strcmp(signature.methodReturnType, returnType)) return NO;
    return arguments == 2 || BLDIsObjectArgument([signature getArgumentTypeAtIndex:2]);
}
static IMP BLDReplaceManagerMethod(SEL selector, IMP replacement) {
    Method method = class_getInstanceMethod(CLLocationManager.class, selector);
    IMP original = method_getImplementation(method);
    if (!class_addMethod(CLLocationManager.class, selector, replacement, method_getTypeEncoding(method)))
        method_setImplementation(method, replacement);
    return original;
}

BOOL BLDInstallHooks(void) {
    @synchronized(BLDShared()){
    if (BLDInstalledCount == 2) return YES;
#ifndef BLD_TEST_HOST
    if (!BLDIsSupportedBundleInfo(NSBundle.mainBundle.infoDictionary)) return NO;
    if (!BLDInstallContainerFallback()) return NO;
#endif
    SEL callback = @selector(locationManager:didUpdateLocations:);
    Method methods[2];
    Class classes[2];
    for (NSUInteger i = 0; i < 2; i++) {
        classes[i] = objc_getClass(BLDDelegateNames[i]);
        methods[i] = classes[i] ? class_getInstanceMethod(classes[i], callback) : NULL;
        if (!BLDCallbackIsCompatible(methods[i])) return NO;
        // Require an owned callback so replacing it cannot mutate a superclass.
        unsigned int count = 0;
        Method *owned = class_copyMethodList(classes[i], &count);
        BOOL found = NO;
        for (unsigned int j = 0; j < count; j++) if (method_getName(owned[j]) == callback) found = YES;
        free(owned);
        if (!found) return NO;
    }
    if (!BLDManagerMethodCompatible(@selector(setDelegate:), @encode(void), 3) ||
        !BLDManagerMethodCompatible(@selector(startUpdatingLocation), @encode(void), 2) ||
        !BLDManagerMethodCompatible(@selector(stopUpdatingLocation), @encode(void), 2) ||
        !BLDManagerMethodCompatible(@selector(startMonitoringSignificantLocationChanges), @encode(void), 2) ||
        !BLDManagerMethodCompatible(@selector(stopMonitoringSignificantLocationChanges), @encode(void), 2) ||
        !BLDManagerMethodCompatible(@selector(requestLocation), @encode(void), 2) ||
        !BLDManagerMethodCompatible(@selector(location), @encode(id), 2)) return NO;

    for (NSUInteger i = 0; i < 2; i++) {
        BLDDelegateClasses[i] = classes[i];
        BLDOriginalCallbacks[i] = (BLDLocationCallback)method_getImplementation(methods[i]);
        method_setImplementation(methods[i], (IMP)BLDReceivedLocations);
    }
    BLDOriginalSetDelegate=(void *)class_getMethodImplementation(CLLocationManager.class,@selector(setDelegate:));
    BLDOriginalStart=(void *)class_getMethodImplementation(CLLocationManager.class,@selector(startUpdatingLocation));
    BLDOriginalStop=(void *)class_getMethodImplementation(CLLocationManager.class,@selector(stopUpdatingLocation));
    BLDOriginalSignificantStart=(void *)class_getMethodImplementation(CLLocationManager.class,@selector(startMonitoringSignificantLocationChanges));
    BLDOriginalSignificantStop=(void *)class_getMethodImplementation(CLLocationManager.class,@selector(stopMonitoringSignificantLocationChanges));
    BLDOriginalRequest=(void *)class_getMethodImplementation(CLLocationManager.class,@selector(requestLocation));
    BLDOriginalLocation=(void *)class_getMethodImplementation(CLLocationManager.class,@selector(location));
    BLDReplaceManagerMethod(@selector(setDelegate:),(IMP)BLDSetDelegate);
    BLDReplaceManagerMethod(@selector(startUpdatingLocation),(IMP)BLDStartUpdating);
    BLDReplaceManagerMethod(@selector(stopUpdatingLocation),(IMP)BLDStopUpdating);
    BLDReplaceManagerMethod(@selector(startMonitoringSignificantLocationChanges),(IMP)BLDStartSignificant);
    BLDReplaceManagerMethod(@selector(stopMonitoringSignificantLocationChanges),(IMP)BLDStopSignificant);
    BLDReplaceManagerMethod(@selector(requestLocation),(IMP)BLDRequestLocation);
    BLDReplaceManagerMethod(@selector(location),(IMP)BLDCurrentLocation);
    BLDInstalledCount = 2;
    return YES;
    }
}
NSUInteger BLDInstalledHookCount(void){@synchronized(BLDShared()){return BLDInstalledCount;}}
BOOL BLDInitializeNativeStartup(void){
#ifndef BLD_TEST_HOST
    if(!BLDIsSupportedBundleInfo(NSBundle.mainBundle.infoDictionary) || !BLDInstallContainerFallback())return NO;
#endif
    // Do not read/replay saved GPS or mutate CLLocationManager during startup.
    BLDPrepareDeferredRestore();
    return YES;
}

#ifndef BLD_TEST_HOST
__attribute__((constructor)) static void BLDInitialize(void) {
    @autoreleasepool {
        if (!BLDInitializeNativeStartup()) return;
        dispatch_async(dispatch_get_main_queue(), ^{ BLDInstallDebugUI(); });
    }
}
#endif
