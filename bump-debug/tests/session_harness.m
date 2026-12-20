#import <Foundation/Foundation.h>
#import "../BLDSession.h"

#define CHECK(value) do { n++; if (!(value)) { fprintf(stderr, "Session check failed: %s\n", #value); return 1; } } while (0)

int main(void) {
    @autoreleasepool {
        NSUInteger n = 0;
        NSError *error = nil;
        NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        BLDSessionStore *store = [[BLDSessionStore alloc] initWithDirectory:dir];
        CHECK(![store load:&error] && !error);
        NSDictionary *config = @{@"id":@"A", @"points":@[@[@35,@139],@[@35,@139],@[@36,@140]], @"offsets":@[@0,@1320,@1330],
            @"speed":@0, @"accuracy":@5, @"background":@YES, @"mode":@"gpxTime"};
        NSDictionary *progress = @{@"id":@"A", @"state":@"playing", @"elapsed":@1200, @"continuous":@5000,
            @"boot":@"boot-one", @"wall":@20000, @"startedWall":@18800, @"background":@YES};
        CHECK([store saveSession:config progress:progress error:&error]);
        BLDSessionStore *reopened = [[BLDSessionStore alloc] initWithDirectory:dir];
        NSDictionary *value = [reopened load:&error];
        CHECK([value[@"configuration"] isEqual:config]);
        CHECK([value[@"progress"] isEqual:progress]);
        CHECK(BLDResumeElapsed(progress, 5120, @"boot-one", 20001) == 1320);
        CHECK(BLDResumeElapsed(progress, 200, @"boot-two", 20120) == 1320);
        CHECK(BLDResumeElapsed(progress, 200, @"boot-two", 19900) == 1200);

        NSMutableDictionary *paused = [progress mutableCopy];
        paused[@"state"] = @"paused";
        CHECK([store saveProgress:paused error:&error]);
        CHECK([[[reopened load:&error] objectForKey:@"progress"] isEqual:paused]);
        CHECK(BLDResumeElapsed(paused, 5120, @"boot-one", 20120) == 1200);
        CHECK(BLDResumeElapsed(paused, 200, @"boot-two", 30000) == 1200);
        paused[@"state"] = @"stopped";
        CHECK([store saveProgress:paused error:&error]);
        CHECK(BLDResumeElapsed([reopened load:&error][@"progress"], 5120, @"boot-one", 20120) == 1200);

        NSMutableDictionary *replacement = [config mutableCopy];
        replacement[@"offsets"] = @[@0,@0,@1];
        CHECK(![store saveSession:replacement progress:progress error:&error]);
        CHECK([[[reopened load:NULL] objectForKey:@"configuration"] isEqual:config]);
        replacement = [config mutableCopy];
        replacement[@"id"] = @"B";
        NSMutableDictionary *newProgress = [progress mutableCopy];
        newProgress[@"id"] = @"B";
        CHECK([store saveSession:replacement progress:newProgress error:&error]);
        CHECK([[[reopened load:&error] objectForKey:@"progress"] isEqual:newProgress]);
        CHECK([store saveProgress:paused error:&error]);
        CHECK([[[reopened load:&error] objectForKey:@"progress"] isEqual:newProgress]);

        [NSFileManager.defaultManager removeItemAtURL:[dir URLByAppendingPathComponent:@"session-v3.json"] error:NULL];
        NSDictionary *v2 = @{@"id":@"A", @"active":@YES, @"elapsed":@1200, @"continuous":@5000, @"boot":@"boot-one"};
        CHECK([[NSJSONSerialization dataWithJSONObject:config options:0 error:&error] writeToURL:[dir URLByAppendingPathComponent:@"session-v2.json"] atomically:YES]);
        CHECK([[NSJSONSerialization dataWithJSONObject:v2 options:0 error:&error] writeToURL:[dir URLByAppendingPathComponent:@"progress-v2.json"] atomically:YES]);
        [NSFileManager.defaultManager removeItemAtURL:[dir URLByAppendingPathComponent:@"progress-v3.json"] error:NULL];
        CHECK([[[reopened load:&error] objectForKey:@"progress"] isEqual:v2]);
        CHECK(BLDResumeElapsed(v2, 5120, @"boot-one", 20120) == 1320);
        CHECK(BLDResumeElapsed(v2, 200, @"other", 20120) == 1200);
        CHECK(BLDContinuousTime() > 0);
        CHECK([BLDBootToken() isKindOfClass:NSString.class]);
        [NSFileManager.defaultManager removeItemAtURL:dir error:NULL];
        printf("{\"status\":\"passed\",\"checks\":%lu}\n", (unsigned long)n);
        return 0;
    }
}
