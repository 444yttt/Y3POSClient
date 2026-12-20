#import "BLDSession.h"
#import "BLDRoute.h"
#import <TargetConditionals.h>
#import <mach/mach_time.h>
#import <sys/sysctl.h>
#include <math.h>

static NSString * const sessionName = @"session-v3.json";
static NSString * const progressName = @"progress-v3.json";
static const NSUInteger sessionLimit = 2 * 1024 * 1024;
static const NSUInteger progressLimit = 4096;

static BOOL fail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"BumpSession" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}

double BLDContinuousTime(void) {
    static mach_timebase_info_data_t scale;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&scale); });
    return (double)mach_continuous_time() * ((double)scale.numer / scale.denom) / 1e9;
}

NSString *BLDBootToken(void) {
    static NSString *token;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char buffer[128] = {0};
        size_t size = sizeof(buffer);
        if (sysctlbyname("kern.bootsessionuuid", buffer, &size, NULL, 0) == 0 && size && size < sizeof(buffer)) {
            token = [NSString stringWithUTF8String:buffer];
        }
        if (!token) token = @"";
    });
    return token;
}

static BOOL finiteNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]);
}

double BLDResumeElapsed(NSDictionary *progress, double now, NSString *boot, double wall) {
    double elapsed = [progress[@"elapsed"] doubleValue];
    NSString *state = progress[@"state"];
    if (!(state ? [state isEqual:@"playing"] : [progress[@"active"] boolValue])) return elapsed;
    double checkpoint = [progress[@"continuous"] doubleValue];
    if (boot.length && [progress[@"boot"] isEqual:boot] && now >= checkpoint) return elapsed + now - checkpoint;
    if (finiteNumber(progress[@"wall"])) return elapsed + MAX(0, wall - [progress[@"wall"] doubleValue]);
    return elapsed;
}

static BOOL validConfiguration(NSDictionary *configuration) {
    if (![configuration isKindOfClass:NSDictionary.class] || ![configuration[@"id"] isKindOfClass:NSString.class] ||
        [configuration[@"id"] length] > 128 || !finiteNumber(configuration[@"speed"]) || [configuration[@"speed"] doubleValue] < 0 ||
        !finiteNumber(configuration[@"accuracy"]) || [configuration[@"accuracy"] doubleValue] <= 0 ||
        ![configuration[@"background"] isKindOfClass:NSNumber.class]) return NO;
    NSArray *points = configuration[@"points"], *offsets = configuration[@"offsets"];
    if (![points isKindOfClass:NSArray.class] || !points.count || points.count > BLD_ROUTE_MAX_POINTS ||
        (offsets && (![offsets isKindOfClass:NSArray.class] || offsets.count != points.count))) return NO;
    id mode = configuration[@"mode"];
    if (mode && ![mode isEqual:offsets ? @"gpxTime" : @"manualSpeed"]) return NO;
    for (NSUInteger i = 0; i < points.count; ++i) {
        id pair = points[i];
        if (![pair isKindOfClass:NSArray.class] || [pair count] != 2 || !finiteNumber(pair[0]) || !finiteNumber(pair[1]) ||
            !BLDPointIsValid((BLDPoint){[pair[0] doubleValue], [pair[1] doubleValue]})) return NO;
        if (offsets && (!finiteNumber(offsets[i]) || (i == 0 ? [offsets[i] doubleValue] != 0 : [offsets[i] doubleValue] <= [offsets[i-1] doubleValue]))) return NO;
    }
    return YES;
}

static BOOL validProgress(NSDictionary *progress) {
    if (![progress isKindOfClass:NSDictionary.class] || ![progress[@"id"] isKindOfClass:NSString.class] ||
        !finiteNumber(progress[@"elapsed"]) || [progress[@"elapsed"] doubleValue] < 0 ||
        !finiteNumber(progress[@"continuous"]) || [progress[@"continuous"] doubleValue] < 0 ||
        ![progress[@"boot"] isKindOfClass:NSString.class] || [progress[@"boot"] length] >= 128) return NO;
    id state = progress[@"state"];
    if (!state) return [progress[@"active"] isKindOfClass:NSNumber.class];
    return [@[@"playing", @"paused", @"stopped"] containsObject:state] && finiteNumber(progress[@"wall"]) &&
        finiteNumber(progress[@"startedWall"]) && [progress[@"background"] isKindOfClass:NSNumber.class];
}

@interface BLDSessionStore ()
@property(nonatomic,strong) NSURL *directory;
@end

@implementation BLDSessionStore
- (instancetype)initWithDirectory:(NSURL *)directory {
    if ((self = [super init])) _directory = directory;
    return self;
}

- (BOOL)write:(NSDictionary *)value name:(NSString *)name limit:(NSUInteger)limit error:(NSError **)error {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:error];
    if (!data || data.length > limit) return fail(error, @"再開データのサイズが不正です。");
    if (![NSFileManager.defaultManager createDirectoryAtURL:self.directory withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSDataWritingOptions options = NSDataWritingAtomic;
#if TARGET_OS_IOS
    options |= NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication;
#endif
    NSURL *url = [self.directory URLByAppendingPathComponent:name];
    if (![data writeToURL:url options:options error:error]) return NO;
    [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    return YES;
}

- (BOOL)saveSession:(NSDictionary *)configuration progress:(NSDictionary *)progress error:(NSError **)error {
    @synchronized(self) {
        if (!validConfiguration(configuration) || !validProgress(progress) || ![configuration[@"id"] isEqual:progress[@"id"]]) {
            return fail(error, @"再開する経路と再生状態を確認してください。");
        }
        // A crash during replacement leaves either the previous or the new complete session.
        return [self write:@{@"configuration":configuration, @"progress":progress} name:sessionName limit:sessionLimit error:error];
    }
}

- (BOOL)saveProgress:(NSDictionary *)progress error:(NSError **)error {
    @synchronized(self) {
        if (!validProgress(progress)) return fail(error, @"再開位置の形式が不正です。");
        return [self write:progress name:progressName limit:progressLimit error:error];
    }
}

- (id)read:(NSString *)name limit:(NSUInteger)limit error:(NSError **)error {
    NSURL *url = [self.directory URLByAppendingPathComponent:name];
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) return nil;
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:error];
    if (!attributes) return nil;
    if ([attributes fileSize] > limit) {
        fail(error, @"再開データが大きすぎます。");
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:error];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:error] : nil;
}

- (NSDictionary *)load:(NSError **)error {
    @synchronized(self) {
        NSError *readError = nil;
        id session = [self read:sessionName limit:sessionLimit error:&readError];
        if (readError) {
            if (error) *error = readError;
            return nil;
        }
        if (session && ![session isKindOfClass:NSDictionary.class]) {
            fail(error, @"保存済みの再生データを読み取れません。");
            return nil;
        }
        NSDictionary *configuration = session ? session[@"configuration"] : [self read:@"session-v2.json" limit:sessionLimit error:error];
        if (!configuration) return nil;
        NSDictionary *progress = session ? session[@"progress"] : [self read:@"progress-v2.json" limit:progressLimit error:error];
        if (!validConfiguration(configuration) || !validProgress(progress) || ![configuration[@"id"] isEqual:progress[@"id"]]) {
            fail(error, @"保存済みの再生データを読み取れません。");
            return nil;
        }
        id checkpoint = [self read:progressName limit:progressLimit error:NULL];
        if (validProgress(checkpoint) && [configuration[@"id"] isEqual:checkpoint[@"id"]]) progress = checkpoint;
        return @{@"configuration":configuration, @"progress":progress};
    }
}
@end
