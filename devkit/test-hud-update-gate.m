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
        assert(IKMayStartHUD(NO, changed, dismiss, required));
        assert(IKMayStartHUD(YES, changed, dismiss, required));
        assert(!subscriptions[0] && !subscriptions[1] && dismissals == 0);
        blocked = YES;
        assert(!IKMayStartHUD(NO, changed, dismiss, required));
        assert(!subscriptions[0] && !subscriptions[1] && dismissals == 0);

        // A blocked supervised job waits for a local policy change or user cancellation.
        for (NSNumber *action in @[@NO, @YES]) {
            BOOL withdraw = action.boolValue;
            blocked = YES;
            __block BOOL delivered = NO;
            dispatch_async(dispatch_get_main_queue(), ^{
                delivered = YES;
                if (withdraw) blocked = NO;
                notify_post(withdraw ? changed : dismiss);
            });
            BOOL allowed = IKMayStartHUD(YES, changed, dismiss, required);
            assert(delivered && allowed == withdraw);
            assert(!subscriptions[0] && !subscriptions[1]);
        }
        alarm(0);
        puts("Native HUD gate: cache-only startup, zero active subscriptions or dismissals, supervised cancellation and wake passed");
    }
    return 0;
}
