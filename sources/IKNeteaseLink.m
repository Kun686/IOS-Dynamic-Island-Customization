#import "IKNeteaseLink.h"
#import "IKQQMusicLink.h"
#import "IKLyricsTimeline.h"
#import "QLSProtocol.h"

static NSDictionary *IKNeteaseOriginal(NSDictionary *snapshot) {
    if (![snapshot[@"available"] boolValue] && ![snapshot[@"state"] isEqual:@"static"]) return nil;
    NSDictionary *entry = [snapshot[@"lyrics"] firstObject];
    NSDictionary *doc = entry[@"document"];
    if (![entry[@"role"] isEqual:@"original"] || ![doc[@"kind"] isEqual:@"original"] ||
        ![doc[@"document_id"] isEqual:snapshot[@"primary_document_id"]] || ![doc[@"lines"] count]) return nil;
    return doc;
}

NSArray *IKNeteaseDocumentKey(NSDictionary *snapshot) {
    NSDictionary *doc = IKNeteaseOriginal(snapshot);
    if (!doc) return nil;
    return @[@{@"capture_session":snapshot[@"capture_session"], @"song":snapshot[@"song"],
               @"duration_ms":snapshot[@"duration_ms"], @"document":doc}, snapshot[@"binding_id"]];
}

BOOL IKNeteaseMatchesTrack(NSDictionary *snapshot, NSDictionary *track, NSString *bundleID) {
    if (![bundleID.lowercaseString isEqual:@"com.netease.cloudmusic"] || [track[@"live"] boolValue]) return NO;
    NSDictionary *song = snapshot[@"song"];
    return IKSameRecording(track, IKTrackIdentity(nil, nil, song[@"title"], song[@"artist"],
                                                  [snapshot[@"duration_ms"] doubleValue] / 1000));
}

static NSDictionary *IKNeteaseScore(NSDictionary *snapshot, NSDictionary *file, NSString **reason) {
    return IKLinkTimelineFromDocument(snapshot, IKNeteaseOriginal(snapshot), file, @"com.netease.cloudmusic",
                                      @"neteaseLocal", IKNeteaseDocumentKey(snapshot), reason);
}

NSDictionary *IKNeteaseTimeline(NSDictionary *snapshot) {
    return IKNeteaseScore(snapshot, nil, NULL);
}

NSDictionary *IKNeteaseReadCharacters(NSDictionary *snapshot, NSData *data, NSString **reason) {
    if (!QLSValidateCharacterFile(data, nil)) {
        if (reason) *reason = @"format";
        return nil;
    }
    return IKNeteaseScore(snapshot, [NSJSONSerialization JSONObjectWithData:data options:0 error:nil], reason);
}

static NSString *IKCreditText(NSString *field) {
    NSString *value = [field stringByReplacingOccurrencesOfString:@" / " withString:@"/"];
    return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        .precomposedStringWithCanonicalMapping.lowercaseString;
}

// A slash can be part of a normal artist list. Only use a complete, independently known pair.
NSDictionary *IKNeteaseResolveCredit(NSString *rawTitle, NSString *rawArtist, NSDictionary *credit, NSString **line) {
    if (line) *line = nil;
    if (![credit isKindOfClass:NSDictionary.class] || ![rawArtist containsString:@"/"]) return nil;
    NSString *artist = IKLyricString(credit[@"artist"],512), *title = IKLyricString(credit[@"title"],512);
    if (!artist || !title || ![IKCreditText(rawArtist) isEqual:IKCreditText([NSString stringWithFormat:@"%@/%@",artist,title])])
        return nil;
    if (line && ![rawTitle isEqual:title]) *line = rawTitle;
    return credit;
}

NSString *IKNeteaseStateMessage(NSString *state) {
    static NSDictionary *messages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        messages = @{@"connecting":@"正在连接网易云音乐", @"client_stopped":@"接收已暂停",
            @"connection_error":@"未连接 · 请确认网易云音乐已加载 NE-YcLDD 并开启外部联动",
            @"plugin_upgrade_required":@"请检查网易云音乐内的歌词插件版本",
            @"waiting_for_track":@"已连接 · 等待播放歌曲", @"waiting_for_document":@"已连接 · 正在匹配歌词",
            @"static":@"已收到歌词 · 使用系统播放进度", @"instrumental":@"已连接 · 纯音乐",
            @"active":@"已连接", @"gap":@"已连接 · 等待下一句", @"stale":@"播放位置待更新",
            @"reconnecting":@"正在重新连接", @"recording_paused":@"网易云音乐插件已暂停采集",
            @"invalid_response":@"歌词数据校验失败", @"background":@"已暂停后台接收"};
    });
    return messages[state ?: @""] ?: @"等待网易云音乐播放信息";
}
