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

// An in-place write is useful only after the settings process has pasted the
// matching challenge on this build and OS. Both normal entry points use this.
static inline BOOL IKBeadUsesForeground(BOOL alwaysForeground, BOOL backgroundVerified) {
    return alwaysForeground || !backgroundVerified;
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
static const uint64_t IKBeadForegroundSampleFlag = UINT64_C(1) << 63;
// Regular samples can use either writer. Only the separate background probe
// (no flag) can grant a new background-paste verification.
static inline BOOL IKBeadSampleAllowsForeground(uint64_t challenge) {
    return (challenge & IKBeadForegroundSampleFlag) != 0;
}
static inline uint64_t IKBeadBeginCopyTestMode(BOOL allowForeground) {
    int token = IKBeadNotifyToken();
    if (token < 0) return 0;
    uint64_t value = 1 + arc4random_uniform(99999999);
    if ((IKBeadTestNonce() & ~IKBeadForegroundSampleFlag) == value) value = value % 99999999 + 1;
    if (allowForeground) value |= IKBeadForegroundSampleFlag;
    return notify_set_state(token, value) == NOTIFY_STATUS_OK ? value : 0;
}
static inline uint64_t IKBeadBeginCopyTest(void) {
    return IKBeadBeginCopyTestMode(NO);
}
static inline NSString * _Nullable IKBeadSampleText(uint64_t challenge) {
    challenge &= ~IKBeadForegroundSampleFlag;
    if (!challenge || challenge > 99999999) return nil;
    return [NSString stringWithFormat:@"%08u", (unsigned)challenge];
}
static inline BOOL IKBeadMatchesSample(uint64_t challenge, NSString * _Nullable pasted) {
    return [IKBeadSampleText(challenge) isEqualToString:pasted];
}

// Never read the previous clipboard contents. Only the recipient can confirm a paste.
static inline NSString * _Nonnull IKWriteCodeText(NSString * _Nonnull text) {
    @try {
        UIPasteboard *board = UIPasteboard.generalPasteboard;
        if (!board) return @"unavailable";
        NSInteger before = board.changeCount;
        [board setItems:@[@{@"public.utf8-plain-text":text}] options:@{UIPasteboardOptionLocalOnly:@YES,
            UIPasteboardOptionExpirationDate:[NSDate dateWithTimeIntervalSinceNow:60]}];
        if (board.changeCount == before) return @"unchanged";
        return board.hasStrings ? @"written" : @"noText";
    } @catch (__unused NSException *exception) { return @"exception"; }
}
