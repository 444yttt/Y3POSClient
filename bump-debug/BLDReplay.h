#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT BOOL BLDValidateTimeline(NSArray * _Nullable points,NSDictionary * _Nullable timeline,NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSDictionary *BLDRouteDetails(NSArray *points,NSDictionary * _Nullable timeline);
FOUNDATION_EXPORT NSString *BLDFormatSeconds(double seconds);
FOUNDATION_EXPORT NSArray<NSDictionary *> * _Nullable BLDImportGPX(NSData *data,NSError * _Nullable * _Nullable error);
NS_ASSUME_NONNULL_END
