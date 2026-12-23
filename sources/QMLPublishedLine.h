#import <Foundation/Foundation.h>
#import <math.h>

// QQ Music sometimes puts “title — artist” in one now-playing field and
// the published lyric in the other. The clock dates that publication, not
// either boundary of the sentence. Used on both sides of the local API.
static inline NSDictionary *QMLPublishedLine(NSDictionary *fields, NSDictionary *song) {
    if (![fields isKindOfClass:NSDictionary.class] || ![song isKindOfClass:NSDictionary.class]) return nil;
    NSString *title=fields[@"title"], *artist=fields[@"artist"];
    if (![title isKindOfClass:NSString.class] || ![artist isKindOfClass:NSString.class] ||
        title.length>4096 || artist.length>4096) return nil;
    NSCharacterSet *space=NSCharacterSet.whitespaceAndNewlineCharacterSet;
    BOOL titleComposite=[title containsString:@" — "], artistComposite=[artist containsString:@" — "];
    if (titleComposite==artistComposite) return nil;
    NSArray *pair=[(titleComposite ? title : artist) componentsSeparatedByString:@" — "];
    if (pair.count!=2 || ![[pair[0] stringByTrimmingCharactersInSet:space] isEqual:song[@"title"]] ||
        ![[pair[1] stringByTrimmingCharactersInSet:space] isEqual:song[@"artist"]]) return nil;
    NSString *line=[(titleComposite ? artist : title) stringByTrimmingCharactersInSet:space];
    if (!line.length || [line isEqual:song[@"artist"]] || [line isEqual:@"//"] ||
        [@[@"暂无歌词",@"暂无歌词信息",@"未知歌手"] containsObject:line]) return nil;
    NSNumber *position=fields[@"elapsed_seconds"];
    if (![position isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)position)==CFBooleanGetTypeID() ||
        !isfinite(position.doubleValue) || position.doubleValue<0 || position.doubleValue>86400) return nil;
    return @{@"text":line,@"reported_position_ms":@(llround(position.doubleValue*1000)),@"source":@"now_playing"};
}
