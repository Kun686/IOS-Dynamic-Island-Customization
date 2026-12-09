#import <UIKit/UIKit.h>
#import <notify.h>

// Only an explicit sample test publishes a nonce to Settings. The HUD's
// local check on a real tap only confirms that the writer sees its own item.
#define IKBeadCopyChallenge "com.islandkit.beads/copy-challenge"

// Settings and the HUD use the same app build and OS version for a successful
// sample. Older results cannot attest to the current runtime.
static inline NSString * _Nullable IKBeadCopyEnvironment(void) {
    id build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    NSString *system = UIDevice.currentDevice.systemVersion;
    if (![build isKindOfClass:NSString.class] || ![build length] || !system.length) return nil;
    return [NSString stringWithFormat:@"%@/%@", build, system];
}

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
static inline NSString * _Nonnull IKBeadItemType(uint64_t nonce) {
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
