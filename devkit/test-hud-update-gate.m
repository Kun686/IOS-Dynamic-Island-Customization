#import <Foundation/Foundation.h>
#import <notify.h>
#import <assert.h>
#import <unistd.h>

// Run the product's run loop with process-local deliveries. Headless test hosts
// can reject notifyd Mach ports; device builds use the real notify(3) functions.
static const char *changed = "test.changed", *dismiss = "test.dismiss";
static notify_handler_t subscriptions[2];
static int dismissals;

static uint32_t subscribe(const char *name, int *token, dispatch_queue_t queue, notify_handler_t handler) {
    assert(queue == dispatch_get_main_queue());
    *token = strcmp(name, changed) == 0 ? 0 : 1;
    assert(!subscriptions[*token]);
    subscriptions[*token] = [handler copy];
    return NOTIFY_STATUS_OK;
}
static uint32_t cancel(int token) {
    subscriptions[token] = nil;
    return NOTIFY_STATUS_OK;
}
static uint32_t post(const char *name) {
    int token = strcmp(name, changed) == 0 ? 0 : 1;
    if (token == 1) dismissals++;
    notify_handler_t handler = subscriptions[token];
    if (handler) dispatch_async(dispatch_get_main_queue(), ^{ handler(token); });
    return NOTIFY_STATUS_OK;
}
#define notify_register_dispatch subscribe
#define notify_cancel cancel
#define notify_post post
#import "IKHUDUpdateGate.h"

int main(void) {
    @autoreleasepool {
        alarm(8);
        __block BOOL blocked = NO;
        BOOL (^required)(void) = ^{ return blocked; };
        __block IKHUDUpdateReply pending;
        assert(IKMayStartHUD(NO, changed, dismiss, required, ^(IKHUDUpdateReply reply) { pending = reply; }));
        assert(pending);
        pending(YES, NO);
        assert(dismissals == 0);
        assert(IKMayStartHUD(NO, changed, dismiss, required, ^(IKHUDUpdateReply reply) { pending = reply; }));
        pending(NO, YES);
        assert(dismissals == 1);

        blocked = YES;
        assert(!IKMayStartHUD(NO, changed, dismiss, required, ^(IKHUDUpdateReply reply) {
            dispatch_async(dispatch_get_main_queue(), ^{ reply(NO, NO); });
        }));
        assert(IKMayStartHUD(NO, changed, dismiss, required, ^(IKHUDUpdateReply reply) {
            dispatch_async(dispatch_get_main_queue(), ^{ blocked = NO; reply(YES, YES); });
        }));

        // After the offline refresh a supervised job must stay asleep until an actual notification.
        for (NSNumber *action in @[@NO, @YES]) {
            BOOL withdraw = action.boolValue;
            blocked = YES;
            __block BOOL delivered = NO;
            BOOL allowed = IKMayStartHUD(YES, changed, dismiss, required, ^(IKHUDUpdateReply reply) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    reply(NO, NO);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                        delivered = YES;
                        if (withdraw) blocked = NO;
                        notify_post(withdraw ? changed : dismiss);
                    });
                });
            });
            assert(delivered && allowed == withdraw);
            assert(!subscriptions[0] && !subscriptions[1]);
        }
        alarm(0);
        puts("Native HUD gate: immediate startup, verified dismissal, cached mandate, supervised cancellation and wake passed");
    }
    return 0;
}
