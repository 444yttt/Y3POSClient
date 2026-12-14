#import <Foundation/Foundation.h>
#import "../BLDSession.h"
#include <math.h>
#define CHECK(v) do{n++;if(!(v)){fprintf(stderr,"Session check failed: %s\n",#v);return 1;}}while(0)
int main(void){@autoreleasepool{NSUInteger n=0;NSError *error=nil;NSURL *dir=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
BLDSessionStore *store=[[BLDSessionStore alloc] initWithDirectory:dir];CHECK(![store load:&error] && !error);
NSDictionary *c=@{@"id":@"A",@"points":@[@[@35,@139],@[@35,@139],@[@36,@140]],@"offsets":@[@0,@1320,@1330],@"speed":@0,@"accuracy":@5,@"background":@YES};
NSDictionary *progress=@{@"id":@"A",@"active":@YES,@"elapsed":@1200,@"continuous":@5000,@"boot":@"boot-one"};
CHECK([store saveConfiguration:c error:&error]);CHECK([store saveProgress:progress error:&error]);
BLDSessionStore *reopened=[[BLDSessionStore alloc] initWithDirectory:dir];NSDictionary *v=[reopened load:&error];CHECK([v[@"configuration"] isEqual:c]);CHECK([v[@"progress"] isEqual:progress]);
CHECK(BLDResumeElapsed(progress,5120,@"boot-one")==1320);CHECK(BLDResumeElapsed(progress,200,@"boot-two")==1200);CHECK(BLDResumeElapsed(progress,5120,@"")==1200);
NSMutableDictionary *stopped=[progress mutableCopy];stopped[@"active"]=@NO;CHECK([store saveProgress:stopped error:&error]);CHECK(![reopened load:&error]);
NSMutableDictionary *bad=[c mutableCopy];bad[@"offsets"]=@[@0,@0,@1];CHECK(![store saveConfiguration:bad error:&error]);
CHECK([store saveProgress:progress error:&error]);NSMutableDictionary *other=[c mutableCopy];other[@"id"]=@"B";CHECK([store saveConfiguration:other error:&error]);CHECK(![reopened load:&error]);
CHECK(BLDContinuousTime()>0);CHECK([BLDBootToken() isKindOfClass:NSString.class]);
[NSFileManager.defaultManager removeItemAtURL:dir error:NULL];printf("{\"status\":\"passed\",\"checks\":%lu}\n",(unsigned long)n);return 0;}}
