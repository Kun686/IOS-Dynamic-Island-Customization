// Synthetic QRC source: [0,5000]手(0,300)机(300,700)本机(1000,1400)第一句
// This is the first example in the supplied QQ音乐调用逻辑 archive.
static NSMutableDictionary *QQFixture(double uptime, double position, double rate) {
    NSArray *lines = @[
        @{@"index":@0, @"text":@"手机本机第一句", @"start_ms":@0, @"end_ms":@5000},
        @{@"index":@1, @"text":@"下一句", @"start_ms":@6000, @"end_ms":@9000}
    ];
    NSDictionary *document = @{@"document_id":@"fixture-original", @"line_count":@2, @"format":@"qrc",
        @"lines":lines, @"word_spans":@[
            @[@[@0,@1,@0,@300], @[@1,@1,@300,@1000], @[@2,@2,@1000,@2400]],
            @[@[@0,@1,@6000,@6500], @[@1,@1,@6500,@7500], @[@2,@1,@7500,@9000]]
        ]};
    NSDictionary *current = QLSCueAtPosition(lines, position, NO), *next = QLSCueAtPosition(lines, position, YES);
    NSMutableDictionary *value = [@{@"schema":@"qqmusic_live_v1", @"available":@YES,
        @"state":current ? @"active" : @"gap", @"capture_session":@"fixture-session", @"binding_id":@"fixture-binding",
        @"primary_document_id":@"fixture-original", @"server_uptime_seconds":@(uptime),
        @"duration_ms":@30000, @"song":@{@"title":@"本机联动样例", @"artist":@"测试歌手"},
        @"playback":@{@"position_ms":@(position), @"sample_age_ms":@0, @"rate":@(rate), @"playing":@(rate != 0),
                      @"clock_source":@"host_coordinator"},
        @"lyrics":@[@{@"role":@"original", @"document":document}]} mutableCopy];
    if (current) value[@"current_sentence"] = current;
    if (next) value[@"next_sentence"] = next;
    return value;
}
