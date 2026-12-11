#pragma once
#import <Foundation/Foundation.h>
#import <notify.h>

typedef void (^IKHUDUpdateReply)(BOOL allowed, BOOL verified);

// Called on the main thread before creating the PID marker or the HUD window.
// The refresh completes on the same thread. Only a known mandate needs a wait.
static inline BOOL IKMayStartHUD(BOOL supervised, const char *changed, const char *dismiss,
                                 BOOL (^required)(void), void (^refresh)(IKHUDUpdateReply)) {
    if (!required()) {
        refresh(^(BOOL allowed, BOOL verified) {
            if (verified && !allowed) notify_post(dismiss);
        });
        return YES;
    }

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
    BOOL waitForPolicy = supervised && listening && cancellable;
    refresh(^(BOOL allowed, BOOL verified) {
        if (allowed || !waitForPolicy) finish(allowed);
    });
    // A launchd KeepAlive job stays idle while blocked. Its policy and dismissal
    // notifications can wake this run loop without repeatedly relaunching the job.
    NSPort *port = [NSPort port];
    [NSRunLoop.currentRunLoop addPort:port forMode:NSDefaultRunLoopMode];
    if (!required() && !decided) { decided = YES; permitted = YES; }
    while (!decided) CFRunLoopRun();
    [port invalidate];
    if (listening) notify_cancel(changedToken);
    if (cancellable) notify_cancel(stopToken);
    return permitted;
}
