#import "BLDSession.h"
#import "BLDRoute.h"
#import <TargetConditionals.h>
#import <mach/mach_time.h>
#import <sys/sysctl.h>
#include <math.h>
static BOOL fail(NSError **error,NSString *text){if(error)*error=[NSError errorWithDomain:@"BumpSession" code:1 userInfo:@{NSLocalizedDescriptionKey:text}];return NO;}
double BLDContinuousTime(void){static mach_timebase_info_data_t scale;static dispatch_once_t once;dispatch_once(&once,^{mach_timebase_info(&scale);});return (double)mach_continuous_time()*((double)scale.numer/scale.denom)/1e9;}
NSString *BLDBootToken(void){char token[128]={0};size_t size=sizeof(token);if(sysctlbyname("kern.bootsessionuuid",token,&size,NULL,0)!=0 || !size || size>=sizeof(token))return @"";return [NSString stringWithUTF8String:token]?:@"";}
static BOOL finiteNumber(id value){return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]);}
double BLDResumeElapsed(NSDictionary *progress,double now,NSString *boot){double elapsed=[progress[@"elapsed"] doubleValue];if(boot.length && [progress[@"boot"] isEqual:boot] && now>=[progress[@"continuous"] doubleValue])elapsed+=now-[progress[@"continuous"] doubleValue];return MAX(0,elapsed);}
static BOOL validConfiguration(NSDictionary *c){
 if(![c isKindOfClass:NSDictionary.class] || ![c[@"id"] isKindOfClass:NSString.class] || [c[@"id"] length]>128 || !finiteNumber(c[@"speed"]) || [c[@"speed"] doubleValue]<0 || !finiteNumber(c[@"accuracy"]) || [c[@"accuracy"] doubleValue]<=0 || ![c[@"background"] isKindOfClass:NSNumber.class])return NO;
 NSArray *p=c[@"points"],*t=c[@"offsets"];if(![p isKindOfClass:NSArray.class] || !p.count || p.count>(t?BLD_TIMED_MAX_POINTS:BLD_ROUTE_MAX_POINTS) || (t && (![t isKindOfClass:NSArray.class] || t.count!=p.count)))return NO;
 for(NSUInteger i=0;i<p.count;i++){id pair=p[i];if(![pair isKindOfClass:NSArray.class] || [pair count]!=2 || !finiteNumber(pair[0]) || !finiteNumber(pair[1]) || !BLDPointIsValid((BLDPoint){[pair[0] doubleValue],[pair[1] doubleValue]}))return NO;if(t && (!finiteNumber(t[i]) || (i==0?[t[i] doubleValue]!=0:[t[i] doubleValue]<=[t[i-1] doubleValue])))return NO;}return YES;
}
static BOOL validProgress(NSDictionary *p){return [p isKindOfClass:NSDictionary.class] && [p[@"id"] isKindOfClass:NSString.class] && [p[@"active"] isKindOfClass:NSNumber.class] && finiteNumber(p[@"elapsed"]) && [p[@"elapsed"] doubleValue]>=0 && finiteNumber(p[@"continuous"]) && [p[@"continuous"] doubleValue]>=0 && [p[@"boot"] isKindOfClass:NSString.class] && [p[@"boot"] length]<128;}
@interface BLDSessionStore ()
@property(nonatomic,strong) NSURL *directory;
@end
@implementation BLDSessionStore
- (instancetype)initWithDirectory:(NSURL *)directory {if((self=[super init]))_directory=directory;return self;}
- (BOOL)write:(NSDictionary *)value name:(NSString *)name limit:(NSUInteger)limit error:(NSError **)error {
 NSData *data=[NSJSONSerialization dataWithJSONObject:value options:0 error:error];if(!data || data.length>limit)return fail(error,@"再開データのサイズが不正です。");
 if(![NSFileManager.defaultManager createDirectoryAtURL:self.directory withIntermediateDirectories:YES attributes:nil error:error])return NO;
 NSDataWritingOptions options=NSDataWritingAtomic;
#if TARGET_OS_IOS
 options|=NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication;
#endif
 NSURL *url=[self.directory URLByAppendingPathComponent:name];if(![data writeToURL:url options:options error:error])return NO;[url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];return YES;
}
- (BOOL)saveConfiguration:(NSDictionary *)configuration error:(NSError **)error {@synchronized(self){if(!validConfiguration(configuration))return fail(error,@"再開する経路の形式が不正です。");return [self write:configuration name:@"session-v2.json" limit:2*1024*1024 error:error];}}
- (BOOL)saveProgress:(NSDictionary *)progress error:(NSError **)error {@synchronized(self){if(!validProgress(progress))return fail(error,@"再開位置の形式が不正です。");return [self write:progress name:@"progress-v2.json" limit:4096 error:error];}}
- (NSDictionary *)read:(NSString *)name limit:(NSUInteger)limit error:(NSError **)error {
 NSURL *url=[self.directory URLByAppendingPathComponent:name];if(![NSFileManager.defaultManager fileExistsAtPath:url.path])return nil;
 NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:url.path error:error];if(!attributes)return nil;if([attributes fileSize]>limit){fail(error,@"再開データが大きすぎます。");return nil;}
 NSData *data=[NSData dataWithContentsOfURL:url options:0 error:error];if(!data)return nil;return [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
}
- (NSDictionary *)load:(NSError **)error {@synchronized(self){
 NSDictionary *c=[self read:@"session-v2.json" limit:2*1024*1024 error:error];if(!c)return nil;
 NSDictionary *p=[self read:@"progress-v2.json" limit:4096 error:error];if(!p)return nil;
 if(!validConfiguration(c) || !validProgress(p)){fail(error,@"保存済みの再開データを確認してください。元ファイルは保持しています。");return nil;}
 if(![c[@"id"] isEqual:p[@"id"]] || ![p[@"active"] boolValue])return nil;
 return @{@"configuration":c,@"progress":p};
}}
@end
