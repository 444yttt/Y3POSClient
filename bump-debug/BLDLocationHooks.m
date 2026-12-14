#import "BLDState.h"
#import "BLDRoute.h"
#import "BLDSession.h"
#import <CoreLocation/CoreLocation.h>
#import <objc/runtime.h>
#import <math.h>
#import <string.h>
#import <stdlib.h>
#include <stdatomic.h>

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
    BLDPoint points[BLD_ROUTE_MAX_POINTS];
    NSUInteger count;
    double speed;
    double accuracy;
    NSTimeInterval startedAt;
    BOOL enabled;
    NSUInteger received;
    NSUInteger injected;
    NSUInteger synthetic;
    NSUInteger generation;
}
@property(nonatomic, strong) NSHashTable<CLLocationManager *> *managers;
@property(nonatomic) BOOL backgroundEnabled;
@property(nonatomic,strong) NSData *timedPoints;
@property(nonatomic,strong) NSData *timedOffsets;
@property(nonatomic,strong) NSData *timedDistances;
@property(nonatomic) double stoppedElapsed;
@property(nonatomic,strong) NSDictionary *sessionConfiguration;
@property(nonatomic,copy) NSString *sessionError;
@property(nonatomic) BOOL resumed;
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
BOOL BLDResumeEnabled(void){id value=[NSUserDefaults.standardUserDefaults objectForKey:@"bld.resumeEnabled"];return value?[value boolValue]:YES;}
void BLDSetResumeEnabled(BOOL value){[NSUserDefaults.standardUserDefaults setBool:value forKey:@"bld.resumeEnabled"];}
static BOOL BLDCheckpoint(BOOL active) {
 @synchronized(BLDPlaybackStore()){
 BLDController *c=BLDShared();NSDictionary *progress;
 @synchronized(c){if(!c.sessionConfiguration || c->enabled!=active)return YES;double now=BLDContinuousTime();progress=@{@"id":c.sessionConfiguration[@"id"],@"active":@(active),@"elapsed":@(active?MAX(0,now-c->startedAt):c.stoppedElapsed),@"continuous":@(now),@"boot":BLDBootToken()};}
 NSError *error=nil;BOOL ok=[BLDPlaybackStore() saveProgress:progress error:&error];@synchronized(c){c.sessionError=ok?nil:error.localizedDescription;}return ok;
 }
}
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
    BLDController *controller=BLDShared();NSArray *managers;
    @synchronized(BLDPlaybackStore()){
    NSDictionary *configuration;@synchronized(controller){controller.backgroundEnabled=enabled;managers=controller.managers.allObjects;if(controller.sessionConfiguration){NSMutableDictionary *c=[controller.sessionConfiguration mutableCopy];c[@"background"]=@(enabled);controller.sessionConfiguration=c;}configuration=controller.sessionConfiguration;}
    if(configuration){NSError *error=nil;if(![BLDPlaybackStore() saveConfiguration:configuration error:&error])@synchronized(controller){controller.sessionError=error.localizedDescription;}}
    }
    for(CLLocationManager *manager in managers)BLDUpdateBackground(manager);
    BLDCheckpoint(BLDIsEnabled());
}
BOOL BLDBackgroundEnabled(void) { BLDController *controller=BLDShared();@synchronized(controller){return controller.backgroundEnabled;} }

static CLLocation *BLDSaveLatest(BLDManagerState *state, CLLocation *location, NSUInteger generation) {
    @synchronized(state) {
        if (state.latestGeneration != generation || !state.latestInjected ||
            [location.timestamp compare:state.latestInjected.timestamp] != NSOrderedAscending) {
            state.latestInjected = location;
            state.latestGeneration = generation;
        }
        return state.latestInjected;
    }
}

static CLLocation *BLDSampledLocation(NSDate *timestamp, NSUInteger generation) {
    BLDController *controller = BLDShared();
    BLDSample sample;
    double accuracy;
    @synchronized(controller) {
        if (!controller->enabled || !controller.nativeUIReady || controller->generation != generation) return nil;
        double age = timestamp ? MIN(0.0, timestamp.timeIntervalSinceNow) : 0.0;
        double elapsed = MAX(0.0, BLDContinuousTime() - controller->startedAt + age);
        BOOL ok=controller.timedPoints ? BLDTimedRouteSample(controller.timedPoints.bytes,controller.timedOffsets.bytes,controller.timedOffsets.length/sizeof(double),elapsed,&sample) : BLDRouteSample(controller->points, controller->count, controller->speed, elapsed, &sample);
        if(!ok)return nil;
        accuracy = controller->accuracy;
    }
    CLLocation *location = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(sample.point.latitude, sample.point.longitude)
        altitude:0 horizontalAccuracy:accuracy verticalAccuracy:-1
        course:sample.course courseAccuracy:(sample.course < 0 ? -1 : 5)
        speed:sample.speed speedAccuracy:0.2 timestamp:timestamp ?: [NSDate date]];
    objc_setAssociatedObject(location, BLDInjectedLocationKey, @(generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return location;
}

static void BLDReceivedLocations(id delegate, SEL selector, CLLocationManager *manager, NSArray<CLLocation *> *locations) {
    NSInteger index = BLDDelegateIndex(delegate);
    if (index < 0 || !BLDOriginalCallbacks[index]) return;
    BLDController *controller = BLDShared();
    // The provider can forward to the other hooked class on another queue.
    // Only the manager's actual delegate establishes its delivery run loop.
    if (manager.delegate == delegate) {
        BLDManagerState *state = BLDState(manager, YES);
        @synchronized(state) {
            if(!state.lifecycleObserved)state.existingSubscription=YES;
            CFRunLoopRef current = CFRunLoopGetCurrent();
            dispatch_queue_t queue=BLDObservedQueue();
            if (state.deliveryRunLoop != current || state.deliveryQueue!=queue) {
                state.deliveryQueue=queue;
                if (state.deliveryRunLoop) CFRelease(state.deliveryRunLoop);
                state.deliveryRunLoop = (CFRunLoopRef)CFRetain(current);
                state.loopGeneration++;
                state.pending = NO;
            }
        }
        @synchronized(controller) { controller->received++; }
        BLDUpdateBackground(manager);
    }
    NSUInteger generation;
    @synchronized(controller) { generation = controller->generation; }
    if (!BLDIsEnabled() || !BLDNativeUIReady() || !locations.count) {
        BLDOriginalCallbacks[index](delegate, selector, manager, locations);
        return;
    }
    // Waking GPS batches and queued tagged fixes must never rewind a route.
    // Every active callback delivers one current fix from the current generation.
    CLLocation *location=BLDSampledLocation(nil,generation);
    if(!location)return;
    @synchronized(controller){if(!controller->enabled || controller->generation!=generation)return;controller->injected++;}
    if(manager.delegate==delegate)BLDSaveLatest(BLDState(manager,YES),location,generation);
    BLDOriginalCallbacks[index](delegate,selector,manager,@[location]);
}

static void BLDSchedule(CLLocationManager *manager, BOOL oneShot) {
    if (BLDDelegateIndex(manager.delegate) < 0 || !BLDIsEnabled() || !BLDNativeUIReady()) return;
    BLDController *controller = BLDShared();
    NSUInteger injectionGeneration;
    @synchronized(controller) { injectionGeneration = controller->generation; }
    BLDManagerState *state = BLDState(manager, YES);
    CFRunLoopRef loop=NULL;dispatch_queue_t queue;
    NSUInteger generation;
    @synchronized(state) {
        // Only schedule on a run loop observed delivering the app's real callback.
        if ((!state.deliveryRunLoop && !state.deliveryQueue) || state.pending || (!oneShot && !state.continuous && !state.significant && !state.heldContinuous && !state.existingSubscription)) return;
        state.pending = YES;
        generation = state.loopGeneration;
        queue=state.deliveryQueue;if(state.deliveryRunLoop)loop = (CFRunLoopRef)CFRetain(state.deliveryRunLoop);
    }
    __weak CLLocationManager *weakManager = manager;
    __weak BLDManagerState *weakState = state;
    void (^delivery)(void)=^{
        BLDManagerState *deliveryState = weakState;
        if (!deliveryState) return;
        BOOL shouldDeliver;
        @synchronized(deliveryState) {
            if (deliveryState.loopGeneration != generation) return;
            deliveryState.pending = NO;
            shouldDeliver = oneShot || deliveryState.continuous || deliveryState.significant || deliveryState.heldContinuous || deliveryState.existingSubscription;
        }
        CLLocationManager *currentManager = weakManager;
        if (!currentManager || !shouldDeliver) return;
        id delegate = currentManager.delegate;
        NSInteger index = BLDDelegateIndex(delegate);
        if (index < 0) return;
        CLLocation *location = BLDSampledLocation(nil, injectionGeneration);
        if (!location) return;
        BLDController *controller = BLDShared();
        @synchronized(controller) { controller->injected++; controller->synthetic++; }
        BLDSaveLatest(deliveryState, location, injectionGeneration);
        BLDOriginalCallbacks[index](delegate, @selector(locationManager:didUpdateLocations:), currentManager, @[location]);
    };
    if(queue)dispatch_async(queue,delivery);
    else {CFRunLoopPerformBlock(loop,kCFRunLoopCommonModes,delivery);CFRunLoopWakeUp(loop);}
    if(loop)CFRelease(loop);
}

static void BLDEnsureTimer(void) {
    static dispatch_source_t timer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_queue_create("com.ayato.bumpdebug.feed",DISPATCH_QUEUE_SERIAL));
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler(timer, ^{
            if (!BLDIsEnabled() || !BLDNativeUIReady()) return;
            BLDController *controller = BLDShared();
            NSArray *managers;
            @synchronized(controller) { managers = controller.managers.allObjects; }
            for (CLLocationManager *manager in managers) BLDSchedule(manager, NO);
            static NSUInteger checkpoints;if(++checkpoints%5==0)BLDCheckpoint(YES);
        });
        dispatch_resume(timer);
    });
}

static BOOL BLDConfigure(NSArray *route,NSArray *offsets,double speed,double accuracy,double elapsed,BOOL background,NSError **error) {
 NSString *reason=nil;BOOL timed=offsets!=nil;
 if(!BLDInstallHooks())reason=@"このバージョンの位置更新処理を確認できません。";
 else if(!route.count || route.count>(timed?BLD_TIMED_MAX_POINTS:BLD_ROUTE_MAX_POINTS) || (timed && offsets.count!=route.count) || !isfinite(speed) || speed<0 || !isfinite(accuracy) || accuracy<=0 || !isfinite(elapsed) || elapsed<0)reason=@"経路・時刻・速度・精度を確認してください。";
 if(reason){if(error)*error=[NSError errorWithDomain:@"BumpLocationDebug" code:1 userInfo:@{NSLocalizedDescriptionKey:reason}];return NO;}
 NSMutableData *pd=[NSMutableData dataWithLength:route.count*sizeof(BLDPoint)],*td=timed?[NSMutableData dataWithLength:route.count*sizeof(double)]:nil,*dd=[NSMutableData dataWithLength:route.count*sizeof(double)];
 BLDPoint *points=pd.mutableBytes;double *times=td.mutableBytes,*distances=dd.mutableBytes;
 for(NSUInteger i=0;i<route.count;i++){
  id pair=route[i];if(![pair isKindOfClass:NSArray.class] || [pair count]!=2 || ![pair[0] isKindOfClass:NSNumber.class] || ![pair[1] isKindOfClass:NSNumber.class] || (timed && ![offsets[i] isKindOfClass:NSNumber.class])){reason=@"座標・時刻の形式が不正です。";break;}
  points[i]=(BLDPoint){[pair[0] doubleValue],[pair[1] doubleValue]};if(timed)times[i]=[offsets[i] doubleValue];if(i)distances[i]=distances[i-1]+BLDDistance(points[i-1],points[i]);
 }
 BLDSample sample;BOOL valid=!reason && (timed?BLDTimedRouteSample(points,times,route.count,elapsed,&sample):BLDRouteSample(points,route.count,speed,elapsed,&sample));
 if(!valid){if(error)*error=[NSError errorWithDomain:@"BumpLocationDebug" code:2 userInfo:@{NSLocalizedDescriptionKey:reason?:@"座標・時刻の範囲が不正です。"}];return NO;}
 NSMutableDictionary *config=[@{@"id":NSUUID.UUID.UUIDString,@"points":route,@"speed":@(speed),@"accuracy":@(accuracy),@"background":@(background)} mutableCopy];if(timed)config[@"offsets"]=offsets;
 double now=BLDContinuousTime();NSDictionary *progress=@{@"id":config[@"id"],@"active":@YES,@"elapsed":@(elapsed),@"continuous":@(now),@"boot":BLDBootToken()};
 @synchronized(BLDPlaybackStore()){
 if(![BLDPlaybackStore() saveConfiguration:config error:error] || ![BLDPlaybackStore() saveProgress:progress error:error])return NO;
 BLDController *c=BLDShared();@synchronized(c){c.timedPoints=timed?[pd copy]:nil;c.timedOffsets=[td copy];c.timedDistances=timed?[dd copy]:nil;if(!timed)memcpy(c->points,points,pd.length);c->count=route.count;c->speed=speed;c->accuracy=accuracy;c->startedAt=now-elapsed;c.stoppedElapsed=elapsed;c.sessionConfiguration=[config copy];c.backgroundEnabled=background;c.sessionError=nil;c.restorePending=NO;c->generation++;c->enabled=YES;}
 }
 BLDController *current=BLDShared();BLDEnsureTimer();NSArray *managers;@synchronized(current){managers=current.managers.allObjects;}for(CLLocationManager *manager in managers)BLDUpdateBackground(manager);return YES;
}
BOOL BLDStart(NSArray *route,double speed,double accuracy,NSError **error){return BLDConfigure(route,nil,speed,accuracy,0,BLDBackgroundEnabled(),error);}
BOOL BLDStartTimed(NSArray *route,NSArray *offsets,double accuracy,NSError **error){return BLDConfigure(route,offsets,0,accuracy,0,BLDBackgroundEnabled(),error);}
BOOL BLDRestoreSession(NSError **error){if(!BLDResumeEnabled())return NO;return BLDResumeSavedSession(error);}
BOOL BLDResumeSavedSession(NSError **error){
 NSDictionary *saved=[BLDPlaybackStore() load:error];if(!saved)return NO;NSDictionary *c=saved[@"configuration"];
 double elapsed=BLDResumeElapsed(saved[@"progress"],BLDContinuousTime(),BLDBootToken());BOOL ok=BLDConfigure(c[@"points"],c[@"offsets"],[c[@"speed"] doubleValue],[c[@"accuracy"] doubleValue],elapsed,[c[@"background"] boolValue],error);
 if(ok){BLDController *controller=BLDShared();@synchronized(controller){controller.resumed=YES;}}return ok;
}
void BLDCheckpointSession(void){BLDCheckpoint(BLDIsEnabled());}
static NSString *BLDTimedStatus(void) {
    BLDController *controller=BLDShared();
    @synchronized(controller){
        if(!controller.timedPoints)return @"";
        NSUInteger count=controller.timedOffsets.length/sizeof(double);const double *times=controller.timedOffsets.bytes,*distances=controller.timedDistances.bytes;
        double duration=times[count-1],elapsed=MIN(duration,MAX(0,controller->enabled?BLDContinuousTime()-controller->startedAt:controller.stoppedElapsed));
        NSUInteger lo=0,hi=count-1;while(hi-lo>1){NSUInteger mid=lo+(hi-lo)/2;if(times[mid]<=elapsed)lo=mid;else hi=mid;}
        double travelled=elapsed>=duration?distances[count-1]:distances[lo]+(distances[hi]-distances[lo])*(elapsed-times[lo])/(times[hi]-times[lo]);
        BLDSample sample;BLDTimedRouteSample(controller.timedPoints.bytes,times,count,elapsed,&sample);
        return [NSString stringWithFormat:@"\nGPX時刻再生：%.0f / %.0f秒（%@）\n移動距離：%.3f / %.3fkm",elapsed,duration,sample.finished?@"到着":(sample.speed==0?@"滞在":@"移動"),travelled/1000,distances[count-1]/1000];
    }
}

void BLDStop(void) {
    BLDController *controller = BLDShared();NSArray *managers;BOOL hasConfiguration;
    @synchronized(BLDPlaybackStore()) {
        @synchronized(controller) {
            if(controller->enabled)controller.stoppedElapsed=MAX(0,BLDContinuousTime()-controller->startedAt);
            controller->enabled=NO;controller.restorePending=NO;controller->generation++;
            managers=controller.managers.allObjects;hasConfiguration=controller.sessionConfiguration!=nil;
        }
        if(hasConfiguration)BLDCheckpoint(NO);
        else {
            // Stop must cancel a saved session even before deferred restore runs.
            NSError *error=nil;NSDictionary *saved=[BLDPlaybackStore() load:&error];
            if(saved){NSMutableDictionary *progress=[saved[@"progress"] mutableCopy];progress[@"active"]=@NO;[BLDPlaybackStore() saveProgress:progress error:&error];}
            if(error)@synchronized(controller){controller.sessionError=error.localizedDescription;}
        }
    }
    for(CLLocationManager *manager in managers)BLDUpdateBackground(manager);
}

BOOL BLDNativeUIReady(void){BLDController *c=BLDShared();@synchronized(c){return c.nativeUIReady;}}
void BLDPrepareDeferredRestore(void){
    BLDController *c=BLDShared();@synchronized(c){c.nativeUIReady=NO;c.restorePending=BLDResumeEnabled();c->enabled=NO;c->generation++;c.sessionConfiguration=nil;}
}
void BLDSetNativeUIReady(BOOL ready){
    BLDController *c=BLDShared();NSArray *managers;BOOL restore;
    @synchronized(BLDPlaybackStore()){
        @synchronized(c){if(c.nativeUIReady==ready)return;c.nativeUIReady=ready;c->generation++;managers=c.managers.allObjects;restore=ready && c.restorePending;c.restorePending=ready?NO:c.restorePending;}
        if(restore){NSError *error=nil;BLDRestoreSession(&error);if(error)@synchronized(c){c.sessionError=error.localizedDescription;}}
    }
    for(CLLocationManager *manager in managers)BLDUpdateBackground(manager);
}

BOOL BLDIsEnabled(void) {
    BLDController *controller = BLDShared();
    @synchronized(controller) { return controller->enabled; }
}

NSString *BLDStatusText(void) {
    BLDController *controller = BLDShared();
    BOOL on;
    NSUInteger received, injected, synthetic, managers = 0;
    @synchronized(controller) {
        on = controller->enabled;
        received = controller->received;
        injected = controller->injected;
        synthetic = controller->synthetic;
    }
    NSArray *registered;@synchronized(controller){registered=controller.managers.allObjects;}
    for(CLLocationManager *manager in registered)if(BLDDelegateIndex(manager.delegate)>=0)managers++;
    NSString *base=[NSString stringWithFormat:@"位置情報の置換：%@\n対象フック：%lu/2　位置取得：%lu\n更新の受信：%lu　注入：%lu（定期：%lu）\nBump内部への合成入力です。システム全体の位置や、Core Locationの出所判定の実装は書き換えません。\n背景継続：%@（位置情報の許可・iOSの稼働が必要）",
        on ? (BLDNativeUIReady()?@"ON":@"待機（初期設定中）") : @"OFF", (unsigned long)BLDInstalledCount, (unsigned long)managers,
        (unsigned long)received, (unsigned long)injected, (unsigned long)synthetic, BLDBackgroundEnabled() ? @"有効" : @"無効"];
    NSString *extra;@synchronized(controller){extra=controller.sessionError?[NSString stringWithFormat:@"\n再開保存エラー：%@",controller.sessionError]:@"";}
    return [[base stringByAppendingString:BLDTimedStatus()] stringByAppendingFormat:@"\n再起動時の再開：%@%@",BLDResumeEnabled()?@"ON":@"OFF",extra];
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
    BLDOriginalSetDelegate(manager, selector, delegate);
    if (BLDDelegateIndex(delegate) >= 0){BLDManagerState *state=BLDState(manager,YES);@synchronized(state){state.lifecycleObserved=YES;}}
    BLDUpdateBackground(manager);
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
    BLDManagerState *state=BLDState(manager,YES);@synchronized(state){state.lifecycleObserved=YES;}
    BLDOriginalRequest(manager, selector);
    BLDSchedule(manager, YES);
}
static CLLocation *BLDCurrentLocation(id manager, SEL selector) {
    if(BLDDelegateIndex([manager delegate])<0 || !BLDIsEnabled() || !BLDNativeUIReady())return BLDOriginalLocation(manager,selector);
    BLDController *controller=BLDShared();NSUInteger generation;@synchronized(controller){generation=controller->generation;}
    CLLocation *replacement=BLDSampledLocation(nil,generation);
    if(!replacement)return nil;
    return BLDSaveLatest(BLDState(manager,YES),replacement,generation);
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
    BLDSetResumeEnabled(NO);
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
