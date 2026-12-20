#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT BOOL BLDStart(NSArray<NSArray<NSNumber *> *> *points,
                                double speed, double accuracy, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL BLDStartTimed(NSArray<NSArray<NSNumber *> *> *points,
                                     NSArray<NSNumber *> *offsets, double accuracy, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT void BLDStop(void);
FOUNDATION_EXPORT void BLDPause(void);
FOUNDATION_EXPORT BOOL BLDIsPaused(void);
FOUNDATION_EXPORT BOOL BLDResumeEnabled(void);
FOUNDATION_EXPORT void BLDSetResumeEnabled(BOOL enabled);
FOUNDATION_EXPORT BOOL BLDRestoreSession(NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT void BLDCheckpointSession(void);
FOUNDATION_EXPORT void BLDPrepareDeferredRestore(void);
FOUNDATION_EXPORT BOOL BLDInitializeNativeStartup(void);
FOUNDATION_EXPORT NSUInteger BLDInstalledHookCount(void);
FOUNDATION_EXPORT BOOL BLDResumeSavedSession(NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT void BLDSetNativeUIReady(BOOL ready);
FOUNDATION_EXPORT BOOL BLDNativeUIReady(void);
FOUNDATION_EXPORT BOOL BLDIsEnabled(void);
FOUNDATION_EXPORT void BLDSetBackgroundEnabled(BOOL enabled);
FOUNDATION_EXPORT BOOL BLDBackgroundEnabled(void);
FOUNDATION_EXPORT BOOL BLDBackgroundPolicyApply(id manager, BOOL enabled, BOOL locationModeAllowed);
FOUNDATION_EXPORT NSString *BLDStatusText(void);
FOUNDATION_EXPORT NSString *BLDPerformanceStatus(void);
FOUNDATION_EXPORT void BLDRecordLifecycle(NSString *event, BOOL inBackground);
FOUNDATION_EXPORT void BLDCollectResourceSample(void);
FOUNDATION_EXPORT void BLDInstallDebugUI(void);
FOUNDATION_EXPORT BOOL BLDInstallHooks(void);
FOUNDATION_EXPORT BOOL BLDIsSupportedBundleInfo(NSDictionary *info);
FOUNDATION_EXPORT NSString *BLDGroupResolutionStatus(void);
FOUNDATION_EXPORT NSURL * _Nullable BLDResolveGroupContainer(NSFileManager *files, NSURL * _Nullable original, NSString *group);
NS_ASSUME_NONNULL_END
