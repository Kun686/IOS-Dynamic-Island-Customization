#import <UIKit/UIKit.h>
#import <notify.h>

// An optional cross-process test publishes only its nonce. A real tap can
// verify its own write directly and never publishes the item type or text.
#define IKBeadCopyChallenge "com.islandkit.beads/copy-challenge"

static inline int IKBeadNotifyToken(void) {
    static int challenge = -1;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (notify_register_check(IKBeadCopyChallenge, &challenge) != NOTIFY_STATUS_OK) challenge = -1;
    });
    return challenge;
}
static inline uint64_t IKBeadTestNonce(void) {
    uint64_t value = 0;
    int token = IKBeadNotifyToken();
    return token >= 0 && notify_get_state(token, &value) == NOTIFY_STATUS_OK ? value : 0;
}
static inline void IKBeadPublishTestNonce(uint64_t value) {
    int token = IKBeadNotifyToken();
    if (token >= 0) notify_set_state(token, value);
}
static inline NSString *IKBeadItemType(uint64_t nonce) {
    return [NSString stringWithFormat:@"com.islandkit.bead-test.x%llx", (unsigned long long)nonce];
}
static inline BOOL IKBeadVerifyNewSample(uint64_t previous) {
    uint64_t nonce = IKBeadTestNonce();
    if (!nonce || nonce == previous) return NO;
    @try {
        return [UIPasteboard.generalPasteboard containsPasteboardTypes:@[IKBeadItemType(nonce)]];
    } @catch (__unused NSException *error) {
        return NO;
    }
}
