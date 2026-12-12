// Synthetic QRC source: [0,5000]手(0,300)机(300,700)本机(1000,1400)第一句
// The 0.6.7 snapshot omits word_spans. The complete character file is loaded separately.
static NSMutableDictionary *QQFixture(double uptime, double position, double rate) {
    NSArray *texts = @[@"手机本机第一句", @"第二句随进度出现", @"第三句用来测试跳转", @"跳转后的第四句", @"最后一句"];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSUInteger index = 0; index < texts.count; index++)
        [lines addObject:@{@"index":@(index), @"text":texts[index], @"start_ms":@(index * 6000), @"end_ms":@(index * 6000 + 5000)}];
    NSDictionary *document = @{@"document_id":@"fixture-original", @"line_count":@(lines.count), @"format":@"qrc", @"lines":lines};
    NSDictionary *current = QLSCueAtPosition(lines, position, NO), *next = QLSCueAtPosition(lines, position, YES);
    NSMutableDictionary *value = [@{@"schema":@"qqmusic_live_v1", @"available":@YES,
        @"state":current ? @"active" : @"gap", @"capture_session":@"fixture-session", @"binding_id":@"fixture-binding",
        @"primary_document_id":@"fixture-original", @"server_uptime_seconds":@(uptime),
        @"duration_ms":@30000, @"song":@{@"title":@"手机联动测试", @"artist":@"自编测试"},
        @"playback":@{@"position_ms":@(position), @"sample_age_ms":@0, @"rate":@(rate), @"playing":@(rate != 0),
                      @"clock_source":@"host_coordinator"},
        @"lyrics":@[@{@"role":@"original", @"document":document}]} mutableCopy];
    if (current) value[@"current_sentence"] = current;
    if (next) value[@"next_sentence"] = next;
    return value;
}

static NSData *QQCharacterFixture(void) {
    return [NSData dataWithContentsOfFile:@"devkit/fixtures/qqmusic-link/characters.json"];
}
