#pragma once
#import "IKLocalSocket.h"
#import "../headers/libproc.h"
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

// The sender is the HUD and the recipient is the active app. A peer's uid
// alone cannot identify an iOS app: unrelated applications run as mobile too.
static inline BOOL IKCopyPeerIsThisExecutable(int fd) {
    audit_token_t token;
    socklen_t length = sizeof(token);
    char path[4 * MAXPATHLEN], ownPath[4 * MAXPATHLEN];
    struct stat peer, own;
    return getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 && length == sizeof(token) &&
        proc_pidpath_audittoken(&token, path, sizeof(path)) > 0 && proc_pidpath(getpid(), ownPath, sizeof(ownPath)) > 0 &&
        stat(path, &peer) == 0 && stat(ownPath, &own) == 0 && peer.st_dev == own.st_dev && peer.st_ino == own.st_ino;
}

static inline BOOL IKTransferCopyBytes(int fd, void *bytes, size_t size, BOOL writing, double deadline) {
    uint8_t *cursor = (uint8_t *)bytes;
    while (size) {
        if (IKWaitLocalSocket(fd, writing ? POLLOUT : POLLIN, deadline)) return NO;
        ssize_t count = writing ? send(fd, cursor, size, 0) : recv(fd, cursor, size, 0);
        if (count < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (count <= 0) return NO;
        cursor += count;
        size -= (size_t)count;
    }
    return YES;
}

typedef struct {
    uint8_t kind, length;
    char characters[8];
} IKCopyFrame;

static inline BOOL IKValidCopyFrame(const IKCopyFrame *frame) {
    if ((frame->kind != 'S' && frame->kind != 'L') || frame->length < 4 || frame->length > 8) return NO;
    for (unsigned i = 0; i < frame->length; ++i) {
        char c = frame->characters[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) return NO;
    }
    return YES;
}

// Both closures run on the main queue. Losing foreground invalidates its
// activation even if the app comes back before a pending packet is processed.
static inline IKLocalSocketListener *IKListenForCodeCopy(NSURL *directory, NSUInteger (^activeGeneration)(void),
                                                         BOOL (^writeCode)(NSString *, BOOL)) {
    return [[IKLocalSocketListener alloc] initWithDirectory:directory readerUID:geteuid() status:NULL accept:^(int peer) {
        uid_t uid; gid_t group;
        if (getpeereid(peer, &uid, &group) != 0 || (uid != 0 && !IKCopyPeerIsThisExecutable(peer))) return;
        __block NSUInteger generation;
        dispatch_sync(dispatch_get_main_queue(), ^{ generation = activeGeneration(); });
        uint8_t ready = generation ? 'R' : 'N';
        double deadline = NSProcessInfo.processInfo.systemUptime + 1;
        if (!IKTransferCopyBytes(peer, &ready, 1, YES, deadline) || !generation) return;
        __block IKCopyFrame frame = {};
        if (!IKTransferCopyBytes(peer, &frame, sizeof(frame), NO, deadline) || !IKValidCopyFrame(&frame)) return;
        __block uint8_t receipt = 'N';
        dispatch_sync(dispatch_get_main_queue(), ^{
            if (NSProcessInfo.processInfo.systemUptime >= deadline || activeGeneration() != generation) return;
            NSString *code = [[NSString alloc] initWithBytes:frame.characters length:frame.length encoding:NSASCIIStringEncoding];
            if (code && writeCode(code, frame.kind == 'S')) receipt = 'Y';
        });
        IKTransferCopyBytes(peer, &receipt, 1, YES, deadline);
    }];
}

// Call off the main queue. Only "waiting" can be retried automatically:
// after sending bytes an absent receipt does not rule out a completed write.
static inline NSString *IKSendCodeToForeground(NSURL *directory, BOOL sample, NSString *(^currentCode)(void)) {
    double deadline = NSProcessInfo.processInfo.systemUptime + 1;
    int fd = IKConnectLocalSocket(directory, deadline, NULL);
    if (fd < 0) return @"waiting";
    @try {
        if (!IKCopyPeerIsThisExecutable(fd)) return @"foregroundPeer";
        uint8_t ready = 0;
        if (!IKTransferCopyBytes(fd, &ready, 1, NO, deadline) || ready != 'R') return @"waiting";
        __block IKCopyFrame frame = {};
        __block BOOL authorized = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            NSString *code = currentCode();
            NSData *bytes = [code dataUsingEncoding:NSASCIIStringEncoding];
            if (bytes.length < 4 || bytes.length > sizeof(frame.characters)) return;
            frame.kind = sample ? 'S' : 'L';
            frame.length = (uint8_t)bytes.length;
            [bytes getBytes:frame.characters length:bytes.length];
            authorized = IKValidCopyFrame(&frame);
        });
        if (!authorized || NSProcessInfo.processInfo.systemUptime >= deadline) return @"foregroundCancelled";
        uint8_t receipt = 0;
        if (!IKTransferCopyBytes(fd, &frame, sizeof(frame), YES, deadline) ||
            !IKTransferCopyBytes(fd, &receipt, 1, NO, deadline)) return @"foregroundUnconfirmed";
        return receipt == 'Y' ? @"foregroundWritten" : @"foregroundDenied";
    } @finally { close(fd); }
}
