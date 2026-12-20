#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT double BLDContinuousTime(void);
FOUNDATION_EXPORT NSString *BLDBootToken(void);
FOUNDATION_EXPORT double BLDResumeElapsed(NSDictionary *progress, double now, NSString *boot, double wall);
@interface BLDSessionStore : NSObject
- (instancetype)initWithDirectory:(NSURL *)directory;
- (BOOL)saveSession:(NSDictionary *)configuration progress:(NSDictionary *)progress error:(NSError * _Nullable * _Nullable)error;
- (BOOL)saveProgress:(NSDictionary *)progress error:(NSError * _Nullable * _Nullable)error;
- (NSDictionary * _Nullable)load:(NSError * _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
