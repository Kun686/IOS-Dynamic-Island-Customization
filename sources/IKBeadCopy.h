#import <UIKit/UIKit.h>
#import <notify.h>

// The HUD publishes a fresh challenge only after a user taps the test beads.
// Settings acknowledges it only if the foreground app sees the same test item.
// Darwin state contains a nonce, never clipboard text.
#define IKBeadCopyChallenge "com.islandkit.beads/copy-challenge"
#define IKBeadCopyAck "com.islandkit.beads/copy-ack"

static inline int IKBeadNotifyToken(BOOL ack) {
    static int challenge = -1, confirmed = -1;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (notify_register_check(IKBeadCopyChallenge, &challenge) != NOTIFY_STATUS_OK) challenge = -1;
        if (notify_register_check(IKBeadCopyAck, &confirmed) != NOTIFY_STATUS_OK) confirmed = -1;
    });
    return ack ? confirmed : challenge;
}
static inline uint64_t IKBeadCopyState(BOOL ack) {
    uint64_t value = 0;
    int token = IKBeadNotifyToken(ack);
    return token >= 0 && notify_get_state(token, &value) == NOTIFY_STATUS_OK ? value : 0;
}
static inline void IKBeadSetCopyState(BOOL ack, uint64_t value) {
    int token = IKBeadNotifyToken(ack);
    if (token >= 0 && notify_set_state(token, value) == NOTIFY_STATUS_OK)
        notify_post(ack ? IKBeadCopyAck : IKBeadCopyChallenge);
}
static inline NSString *IKBeadSampleType(uint64_t nonce) {
    return [NSString stringWithFormat:@"com.islandkit.bead-test.x%llx", (unsigned long long)nonce];
}
static inline BOOL IKBeadCopyVerified(void) {
    uint64_t challenge = IKBeadCopyState(NO);
    return challenge && challenge == IKBeadCopyState(YES);
}
static inline BOOL IKBeadVerifySample(void) {
    uint64_t challenge = IKBeadCopyState(NO);
    if (challenge && [UIPasteboard.generalPasteboard containsPasteboardTypes:@[IKBeadSampleType(challenge)]])
        IKBeadSetCopyState(YES, challenge);
    return IKBeadCopyVerified();
}
