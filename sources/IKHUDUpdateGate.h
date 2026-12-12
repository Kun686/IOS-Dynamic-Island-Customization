#pragma once
#import <Foundation/Foundation.h>
#import <notify.h>

// Consult the last settings check only when starting a new HUD. A running HUD
// never observes update notifications or contacts the release site.
static inline BOOL IKMayStartHUD(BOOL supervised, const char *changed, const char *dismiss, BOOL (^required)(void)) {
    if (!required()) return YES;
    if (!supervised) return NO;

    __block BOOL decided = NO, permitted = NO;
    CFRunLoopRef loop = CFRunLoopGetCurrent();
    void (^finish)(BOOL) = ^(BOOL allowed) {
        if (decided) return;
        decided = YES;
        permitted = allowed;
        CFRunLoopStop(loop);
    };
    int changedToken = 0, stopToken = 0;
    BOOL listening = notify_register_dispatch(changed, &changedToken, dispatch_get_main_queue(), ^(int token) {
        if (!required()) finish(YES);
    }) == NOTIFY_STATUS_OK;
    BOOL cancellable = notify_register_dispatch(dismiss, &stopToken, dispatch_get_main_queue(), ^(int token) {
        finish(NO);
    }) == NOTIFY_STATUS_OK;
    if (!listening || !cancellable) {
        if (listening) notify_cancel(changedToken);
        if (cancellable) notify_cancel(stopToken);
        return !required();
    }
    // A launchd KeepAlive job stays idle while blocked. Its policy and dismissal
    // notifications can wake this run loop without repeatedly relaunching the job.
    NSPort *port = [NSPort port];
    [NSRunLoop.currentRunLoop addPort:port forMode:NSDefaultRunLoopMode];
    if (!required() && !decided) { decided = YES; permitted = YES; }
    while (!decided) CFRunLoopRun();
    [port invalidate];
    notify_cancel(changedToken);
    notify_cancel(stopToken);
    return permitted;
}
