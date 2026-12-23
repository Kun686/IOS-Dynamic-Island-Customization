#import "QLSClient.h"
#import "QLSProtocol.h"
@interface QLSClient () <NSURLSessionDataDelegate>
@end
@implementation QLSClient {
    NSURLSession *_session;
    NSURLSessionDataTask *_task;
    NSTimer *_timer;
    NSDictionary *_profile;
    NSMutableData *_body;
    NSString *_failure;
    NSInteger _httpStatus;
    double _nextPoll,_requestStarted;
    BOOL _fetchingLyrics;
    NSUInteger _pollFailures;
    void (^_lyricsCompletion)(NSData *,NSError *);
}
- (void)start:(NSDictionary *)profile {
    NSAssert(NSThread.isMainThread,@"Client runs on main queue");[self stop];
    _profile=[profile copy];_running=YES;_nextPoll=0;_pollFailures=0;
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache=nil;config.HTTPCookieStorage=nil;config.URLCredentialStorage=nil;
    config.timeoutIntervalForRequest=1.5;config.timeoutIntervalForResource=1.5;
    config.connectionProxyDictionary=@{};
    _session=[NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    __weak QLSClient *weakSelf=self;
    _timer=[NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(__unused NSTimer *timer) { [weakSelf poll]; }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];[self poll];
}
- (void)stop {
    [_timer invalidate];_timer=nil;_running=NO;
    [_task cancel];_task=nil;[_session invalidateAndCancel];_session=nil;_body=nil;_profile=nil;
    void (^finish)(NSData *,NSError *)=_lyricsCompletion;
    _lyricsCompletion=nil;_fetchingLyrics=NO;
    if (finish) finish(nil,QLSError(@"接收已停止"));
}
- (void)fetchCurrentLyrics:(void (^)(NSData *,NSError *))completion {
    NSAssert(NSThread.isMainThread,@"Client runs on main queue");
    if (!_running || _lyricsCompletion) {
        completion(nil,QLSError(_running ? @"歌词正在导出" : @"请先开始接收"));return;
    }
    _lyricsCompletion=[completion copy];[self poll];
}
- (void)poll {
    if (!_running || _task || (!_lyricsCompletion && NSProcessInfo.processInfo.systemUptime<_nextPoll)) return;
    NSString *path=[_profile[@"path"] isEqual:@"/v1/local/snapshot"] ? @"/v1/local/snapshot" : @"/v1/snapshot";
    _fetchingLyrics=_lyricsCompletion!=nil;
    if (_fetchingLyrics) path=@"/v1/local/lyrics";
    NSURL *url=[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@%@",_profile[@"port"],path]];
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:1.5];
    if (!_fetchingLyrics && _profile[@"token"]) [request setValue:[@"Bearer " stringByAppendingString:_profile[@"token"]] forHTTPHeaderField:@"Authorization"];
    [request setValue:@"close" forHTTPHeaderField:@"Connection"];
    _body=[NSMutableData data];_failure=nil;_httpStatus=0;
    _requestStarted=NSProcessInfo.processInfo.systemUptime;_task=[_session dataTaskWithRequest:request];[_task resume];
}
- (void)URLSession:(__unused NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(__unused NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    if (task==_task) _failure=@"invalid_response";completionHandler(nil);
}
- (void)URLSession:(__unused NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
        completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if (task!=_task) {completionHandler(NSURLSessionResponseCancel);return;}
    NSInteger status=[response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
    _httpStatus=status;
    if (status!=200 || response.expectedContentLength>QLSBodyLimit) {
        BOOL direct=[_profile[@"path"] isEqual:@"/v1/local/snapshot"];
        _failure=direct && (status==401 || status==404) ? @"plugin_upgrade_required" : (status==401 ? @"authorization_error" : @"invalid_response");
        completionHandler(NSURLSessionResponseCancel);return;
    }
    completionHandler(NSURLSessionResponseAllow);
}
- (void)URLSession:(__unused NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (task!=_task) return;
    if (_body.length+data.length>QLSBodyLimit) {_failure=@"invalid_response";[task cancel];return;}
    [_body appendData:data];
}
- (void)URLSession:(__unused NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (task!=_task || !_running) return;
    if (_fetchingLyrics) {
        void (^finish)(NSData *,NSError *)=_lyricsCompletion;
        NSData *data=!error && !_failure && _httpStatus==200 ? [_body copy] : nil;
        NSString *message=@"未收到完整歌词文件，请确认 QQ 音乐正在播放";
        if (_httpStatus==401 || _httpStatus==404) message=@"请将 QQ 音乐内的歌词插件更新到 0.6.7 或更高版本";
        if (_httpStatus==503) message=@"QQ 音乐暂时无法提供当前歌曲文件";
        if (self.reader) message=@"未收到完整歌词文件，请检查播放器的外部联动";
        _task=nil;_body=nil;_failure=nil;_lyricsCompletion=nil;_fetchingLyrics=NO;_nextPoll=0;
        finish(data,data ? nil : [NSError errorWithDomain:self.reader ? @"LocalLyricSync" : @"QQLyricSync" code:_httpStatus userInfo:@{NSLocalizedDescriptionKey:message}]);
        return;
    }
    NSError *validation=nil;
    NSDictionary *snapshot=(!error && !_failure) ? (self.reader ? self.reader(_body,&validation) : QLSReadSnapshot(_body,&validation)) : nil;
    if (!snapshot) {
        NSMutableDictionary *detail=[@{@"http_status":@(_httpStatus),@"body_bytes":@(_body.length)} mutableCopy];
        if (error) {detail[@"domain"]=error.domain;detail[@"code"]=@(error.code);}
        if (validation) detail[@"validation"]=validation.localizedDescription;
        snapshot=@{@"schema":_profile[@"schema"] ?: @"qqmusic_live_v1",@"available":@NO,
            @"state":_failure ?: (error ? @"connection_error" : @"invalid_response"),@"transport_error":detail};
    }
    NSMutableDictionary *measured=[snapshot mutableCopy];
    measured[@"request_duration_ms"]=@(llround(MAX(0,NSProcessInfo.processInfo.systemUptime-_requestStarted)*1000));
    snapshot=measured;
    _task=nil;_body=nil;_failure=nil;
    BOOL connected=![snapshot[@"state"] isEqual:@"connection_error"] && ![snapshot[@"state"] isEqual:@"invalid_response"] &&
        ![snapshot[@"state"] isEqual:@"plugin_upgrade_required"] && ![snapshot[@"state"] isEqual:@"authorization_error"];
    _pollFailures=connected ? 0 : MIN(_pollFailures+1,5U);
    double retry=connected ? 0.2 : MIN(8.0,0.9*(1U<<(_pollFailures-1)));
    _nextPoll=NSProcessInfo.processInfo.systemUptime+retry;
    if (self.onSnapshot) self.onSnapshot(snapshot);
    if (_lyricsCompletion) [self poll];
}
@end
