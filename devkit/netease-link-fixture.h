// Synthetic data in the 0.1.1 local wire format. Uses the caller's monotonic clock.
static NSData *NECharacters(void) {
    return [NSData dataWithContentsOfFile:@"devkit/fixtures/netease-link/characters.json"];
}

static NSData *NEJSON(id object) {
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
}

static NSMutableDictionary *NEPacket(NSString *state) {
    NSData *bytes = [NSData dataWithContentsOfFile:@"devkit/fixtures/netease-link/snapshot.json"];
    NSMutableDictionary *s = [NSJSONSerialization JSONObjectWithData:bytes options:NSJSONReadingMutableContainers error:nil];
    s[@"server_uptime_seconds"] = @(NSProcessInfo.processInfo.systemUptime);
    s[@"state"] = state;
    if ([state isEqual:@"active"]) return s;
    if ([state isEqual:@"gap"]) {
        s[@"playback"][@"position_ms"] = @4150;
        [s removeObjectsForKeys:@[@"current_sentence", @"current_spans"]];
        return s;
    }
    if ([state isEqual:@"waiting_for_document"]) {
        s[@"observed_song"] = s[@"song"];
        s[@"observed_playback"] = s[@"playback"];
    }
    s[@"available"] = @NO;
    [s removeObjectsForKeys:@[@"current_sentence", @"current_spans", @"next_sentence", @"playback"]];
    if (![state isEqual:@"static"]) [s removeObjectsForKeys:@[@"song", @"lyrics", @"primary_document_id"]];
    return s;
}

static NSDictionary *NESnapshot(NSString *state) {
    return NLSReadSnapshot(NEJSON(NEPacket(state)),nil);
}
