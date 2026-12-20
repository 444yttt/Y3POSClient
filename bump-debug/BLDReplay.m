#import "BLDReplay.h"
#import "BLDRoute.h"
#include <math.h>
#include <float.h>
static BOOL bad(NSError **e,NSString *s){if(e)*e=[NSError errorWithDomain:@"BumpGPXTimeline" code:1 userInfo:@{NSLocalizedDescriptionKey:s}];return NO;}
static BOOL pair(id p){if(![p isKindOfClass:NSArray.class] || [p count]!=2 || ![p[0] isKindOfClass:NSNumber.class] || ![p[1] isKindOfClass:NSNumber.class])return NO;return BLDPointIsValid((BLDPoint){[p[0] doubleValue],[p[1] doubleValue]});}
static double distance(NSArray *a,NSArray *b){return BLDDistance((BLDPoint){[a[0] doubleValue],[a[1] doubleValue]},(BLDPoint){[b[0] doubleValue],[b[1] doubleValue]});}
BOOL BLDValidateTimeline(NSArray *points,NSDictionary *timeline,NSError **error){
    if(![timeline isKindOfClass:NSDictionary.class] || ![points isKindOfClass:NSArray.class] || !points.count || points.count>BLD_TIMED_MAX_POINTS)return bad(error,@"時刻付き経路は1〜10000地点で指定してください。");
    id times=timeline[@"offsets"];if(![times isKindOfClass:NSArray.class] || [times count]!=points.count)return bad(error,@"地点数とGPX時刻の数が一致しません。");
    for(NSUInteger i=0;i<points.count;i++){
        id value=times[i];double t=[value isKindOfClass:NSNumber.class]?[value doubleValue]:NAN;
        if(!pair(points[i]) || !isfinite(t) || (i==0?t!=0:t<=[times[i-1] doubleValue]))return bad(error,@"GPX時刻は逆転や異なる位置での同時刻を含めず、昇順にしてください。");
    }
    id text=timeline[@"coordinateText"];if(text && (![text isKindOfClass:NSString.class] || [text length]>320000))return bad(error,@"座標と時刻の保存情報が不正です。");
    id start=timeline[@"sourceStart"];if(start && (![start isKindOfClass:NSString.class] || [start length]>128))return bad(error,@"元の開始時刻が不正です。");
    id names=timeline[@"waypoints"];if(names && (![names isKindOfClass:NSArray.class] || [names count]>1000))return bad(error,@"地点メモが多すぎます。");
    for(id item in names){
        if(![item isKindOfClass:NSDictionary.class] || !pair(item[@"point"]) || ![item[@"name"] isKindOfClass:NSString.class] || [item[@"name"] length]>200)return bad(error,@"地点メモの形式が不正です。");
        id time=item[@"offset"];if(time && (![time isKindOfClass:NSNumber.class] || !isfinite([time doubleValue])))return bad(error,@"地点メモの時刻が不正です。");
    }return YES;
}
NSString *BLDFormatSeconds(double seconds){NSUInteger s=(NSUInteger)MAX(0,round(seconds));return [NSString stringWithFormat:@"%02lu:%02lu:%02lu",(unsigned long)(s/3600),(unsigned long)((s/60)%60),(unsigned long)(s%60)];}
NSDictionary *BLDRouteDetails(NSArray *points,NSDictionary *timeline){
    double total=0,dwell=0;NSMutableArray *cumulative=[NSMutableArray array];
    for(NSUInteger i=0;i<points.count;i++){if(i)total+=distance(points[i-1],points[i]);[cumulative addObject:@(total)];}
    NSMutableArray *stops=[NSMutableArray array];NSArray *times=timeline[@"offsets"];
    if(times)for(NSUInteger i=0;i<points.count;){
        NSUInteger j=i;while(j+1<points.count && distance(points[i],points[j+1])<=.000001)j++;
        if(j>i){double begin=[times[i] doubleValue],duration=[times[j] doubleValue]-begin;dwell+=duration;
            NSString *name=[NSString stringWithFormat:@"滞在%lu",(unsigned long)stops.count+1];
            double best=DBL_MAX;
            double latitude = [points[i][0] doubleValue];
            for (NSDictionary *waypoint in timeline[@"waypoints"]) {
                id time = waypoint[@"offset"];
                if (time && fabs([time doubleValue] - begin) > 1) continue;
                NSArray *point = waypoint[@"point"];
                if (fabs([point[0] doubleValue] - latitude) > 0.003) continue;
                double metres = distance(points[i], point);
                if (metres <= 250 && metres < best) { best = metres; name = waypoint[@"name"]; }
            }
            [stops addObject:@{@"name":name,@"point":points[i],@"start":@(begin),@"duration":@(duration),@"distanceM":cumulative[i]}];
        }i=j+1;
    }
    return @{@"distanceM":@(total),@"duration":times.count?times.lastObject:@0,@"dwell":@(dwell),@"stops":stops};
}
static NSDate *date(NSString *text){
    if(![text isKindOfClass:NSString.class] || text.length>128)return nil;
    static NSISO8601DateFormatter *fine,*plain;static dispatch_once_t once;dispatch_once(&once,^{fine=[NSISO8601DateFormatter new];fine.formatOptions=NSISO8601DateFormatWithInternetDateTime|NSISO8601DateFormatWithFractionalSeconds;plain=[NSISO8601DateFormatter new];plain.formatOptions=NSISO8601DateFormatWithInternetDateTime;});
    @synchronized(fine){return [fine dateFromString:text]?:[plain dateFromString:text];}
}
static BOOL number(NSString *text,double *value){if(!text)return NO;NSScanner *s=[NSScanner scannerWithString:text];s.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];return [s scanDouble:value] && s.isAtEnd && isfinite(*value);}
@interface BLDTimeGPX : NSObject<NSXMLParserDelegate>
@property(nonatomic,strong) NSMutableArray *routes,*waypoints,*group,*stack;
@property(nonatomic,strong) NSMutableDictionary *point;
@property(nonatomic,strong) NSMutableString *buffer;
@property(nonatomic,copy) NSString *field,*trackName,*groupName,*kind;
@property(nonatomic,strong) NSError *failure;
@end
@implementation BLDTimeGPX
- (instancetype)init {if((self=[super init])){_routes=[NSMutableArray array];_waypoints=[NSMutableArray array];_stack=[NSMutableArray array];_trackName=@"";_groupName=@"";}return self;}
- (void)stop:(NSXMLParser *)parser message:(NSString *)message {NSError *error=nil;bad(&error,message);self.failure=error;[parser abortParsing];}
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)tag namespaceURI:(NSString *)uri qualifiedName:(NSString *)q attributes:(NSDictionary *)attrs {
    (void)uri;(void)q;NSString *parent=self.stack.lastObject;
    if([tag isEqual:@"trk"])self.trackName=@"";
    if([@[@"trkseg",@"rte"] containsObject:tag]){if(self.group){[self stop:parser message:@"GPXの経路構造が不正です。"];return;}self.group=[NSMutableArray array];self.groupName=[tag isEqual:@"trkseg"]?self.trackName:@"";self.kind=tag;}
    if([@[@"trkpt",@"rtept",@"wpt"] containsObject:tag]){
        double lat,lon;if(self.point || (![tag isEqual:@"wpt"] && !self.group) || !number(attrs[@"lat"],&lat) || !number(attrs[@"lon"],&lon) || fabs(lat)>90 || fabs(lon)>180){[self stop:parser message:@"GPXの地点が不正です。"];return;}
        self.point=[@{@"point":@[@(lat),@(lon)],@"name":@""} mutableCopy];
    }
    if(([@[@"time",@"name"] containsObject:tag] && self.point) || ([tag isEqual:@"name"] && [@[@"trk",@"rte"] containsObject:parent])){self.field=tag;self.buffer=[NSMutableString string];}
    [self.stack addObject:tag];
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)text {(void)parser;if(self.buffer){if(self.buffer.length+text.length>512){[self stop:parser message:@"GPXの名前・時刻が長すぎます。"];return;}[self.buffer appendString:text];}}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)tag namespaceURI:(NSString *)uri qualifiedName:(NSString *)q {
    (void)uri;(void)q;
    if([tag isEqual:self.field]){NSString *text=[self.buffer stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(self.point){if([tag isEqual:@"name"])self.point[@"name"]=[text substringToIndex:MIN(text.length,200)];else {NSDate *d=date(text);if(!d){[self stop:parser message:@"GPXの日時を読み取れません。UTCまたは時差付きISO8601で指定してください。"];return;}self.point[@"time"]=@(d.timeIntervalSince1970);self.point[@"sourceTime"]=text;}}
        else if(self.group)self.groupName=text;else self.trackName=text;
        self.field=nil;self.buffer=nil;
    }
    if([@[@"trkpt",@"rtept",@"wpt"] containsObject:tag]){
        NSMutableArray *target=[tag isEqual:@"wpt"]?self.waypoints:self.group;
        if(target.count>=([tag isEqual:@"wpt"]?1000:BLD_TIMED_MAX_POINTS)){[self stop:parser message:@"GPXは経路10000地点、地点メモ1000件までです。"];return;}[target addObject:[self.point copy]];self.point=nil;
    }
    if([@[@"trkseg",@"rte"] containsObject:tag]){
        if(self.group.count){[self.routes addObject:@{@"name":self.groupName.length?self.groupName:@"GPX経路",@"raw":[self.group copy]}];if(self.routes.count>100){[self stop:parser message:@"GPXの経路は100本までです。"];return;}}self.group=nil;
    }
    if(self.stack.count)[self.stack removeLastObject];
}
@end
NSArray<NSDictionary *> *BLDImportGPX(NSData *data,NSError **error){
    BLDTimeGPX *reader=[BLDTimeGPX new];NSXMLParser *parser=[[NSXMLParser alloc] initWithData:data];parser.delegate=reader;parser.shouldResolveExternalEntities=NO;parser.shouldProcessNamespaces=YES;
    if(![parser parse] || reader.failure){if(error)*error=reader.failure?:[NSError errorWithDomain:@"BumpGPXTimeline" code:2 userInfo:@{NSLocalizedDescriptionKey:@"GPX/XMLを読み取れません。"}];return nil;}
    if(!reader.routes.count){if(!reader.waypoints.count){bad(error,@"読み込める経路・地点がありません。");return nil;}NSMutableArray *out=[NSMutableArray array];for(NSDictionary *w in reader.waypoints)[out addObject:@{@"name":[w[@"name"] length]?w[@"name"]:@"地点",@"points":@[w[@"point"]]}];return out;}
    NSMutableArray *out=[NSMutableArray array];
    for(NSDictionary *raw in reader.routes){
        NSMutableArray *points=[NSMutableArray array],*times=[NSMutableArray array];NSUInteger timed=0;double first=0;NSString *source=@"";
        for(NSDictionary *p in raw[@"raw"]){
            id time = p[@"time"];
            if (time) {
                if (!timed) { first = [time doubleValue]; source = p[@"sourceTime"]; }
                timed++;
                NSNumber *offset = @([time doubleValue] - first);
                // Identical duplicates add no information. Avoid shifting the remaining points.
                if ([offset isEqual:times.lastObject] && [p[@"point"] isEqual:points.lastObject]) continue;
                [times addObject:offset];
            }
            [points addObject:p[@"point"]];
        }
        if(timed && timed!=[raw[@"raw"] count]){bad(error,@"経路の一部に時刻がありません。時刻を落とさず読込を中止しました。");return nil;}
        NSMutableDictionary *item=[@{@"name":[raw[@"name"] substringToIndex:MIN([raw[@"name"] length],80)],@"points":points} mutableCopy];
        if(timed){
            NSMutableArray *names=[NSMutableArray array];for(NSDictionary *w in reader.waypoints){NSMutableDictionary *n=[@{@"name":w[@"name"],@"point":w[@"point"]} mutableCopy];if(w[@"time"])n[@"offset"]=@([w[@"time"] doubleValue]-first);[names addObject:n];}
            NSDictionary *timeline=@{@"offsets":times,@"sourceStart":source,@"waypoints":names};if(!BLDValidateTimeline(points,timeline,error))return nil;item[@"timeline"]=timeline;
        }
        item[@"details"]=BLDRouteDetails(points,item[@"timeline"]);[out addObject:item];
    }return out;
}
