#import <UIKit/UIKit.h>
#import <notify.h>

// Settings sends a fresh, synthetic challenge for an explicit clipboard test.
// A live code never enters this channel.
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
static inline uint64_t IKBeadBeginCopyTest(void) {
    int token = IKBeadNotifyToken();
    if (token < 0) return 0;
    uint64_t value = 1 + arc4random_uniform(99999999);
    if (IKBeadTestNonce() == value) value = value % 99999999 + 1;
    return notify_set_state(token, value) == NOTIFY_STATUS_OK ? value : 0;
}
static inline NSString * _Nullable IKBeadSampleText(uint64_t challenge) {
    if (!challenge || challenge > 99999999) return nil;
    return [NSString stringWithFormat:@"%08u", (unsigned)challenge];
}
static inline BOOL IKBeadMatchesSample(uint64_t challenge, NSString * _Nullable pasted) {
    return [IKBeadSampleText(challenge) isEqualToString:pasted];
}
