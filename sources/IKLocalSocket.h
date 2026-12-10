#import <Foundation/Foundation.h>
#include <poll.h>
#include <sys/types.h>

// Serves a Unix socket in an owner-checked directory. The callback borrows
// the nonblocking descriptor on a serial queue for the duration of the call.
@interface IKLocalSocketListener : NSObject
- (instancetype)initWithDirectory:(NSURL *)directory readerUID:(uid_t)uid
                           status:(NSDictionary **)status accept:(void (^)(int peer))handler;
// Withdraw the endpoint and release its file lock before returning. A peer
// callback already in flight can finish on its queue after this call.
- (void)invalidate;
@end

// The caller closes the connected descriptor. Deadlines use systemUptime.
FOUNDATION_EXPORT int IKConnectLocalSocket(NSURL *directory, double deadline, NSDictionary **status);
FOUNDATION_EXPORT int IKWaitLocalSocket(int fd, short events, double deadline);
