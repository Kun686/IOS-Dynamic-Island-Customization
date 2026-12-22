#import "IKLyricsTimeline.h"
#import "IKLocalSocket.h"
#import <CommonCrypto/CommonDigest.h>
#import <math.h>
#import <errno.h>
#import <fcntl.h>
#import <poll.h>
#import <sys/socket.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

static const NSUInteger IKLiveLyricsLimit = IKMaxLyricBytes + 16384;

static id IKLiveSocketFailure(NSDictionary **status, NSString *stage, int error) {
    if (status) *status = @{@"stage":stage, @"errno":@(error)};
    return nil;
}

static int IKLiveDirectoryError(NSError *error) {
    if ([error.domain isEqual:NSPOSIXErrorDomain]) return (int)error.code;
    NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
    return [underlying isKindOfClass:NSError.class] && [underlying.domain isEqual:NSPOSIXErrorDomain] ? (int)underlying.code : 0;
}

static NSString *IKLiveLyricsAddress(NSURL *directory, struct sockaddr_un *address) {
    if (!directory.isFileURL) return nil;
    NSString *path = [directory.path stringByAppendingPathComponent:@"ls"];
    // Darwin provides only 104 bytes for a Unix socket path. /var is the same mount as /private/var.
    if ([path hasPrefix:@"/private/var/"]) path = [path substringFromIndex:@"/private".length];
    const char *bytes = path.fileSystemRepresentation;
    if (!bytes || strlen(bytes) >= sizeof(address->sun_path)) return nil;
    *address = (struct sockaddr_un){0};
    address->sun_family = AF_UNIX;
    strlcpy(address->sun_path, bytes, sizeof(address->sun_path));
    address->sun_len = SUN_LEN(address);
    return path;
}

static BOOL IKConfigureLiveSocket(int fd) {
    int noSignal = 1;
    return fcntl(fd, F_SETFL, O_NONBLOCK) == 0 && fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 &&
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, sizeof(noSignal)) == 0;
}

int IKWaitLocalSocket(int fd, short events, double deadline) {
    struct pollfd entry = {.fd = fd, .events = events};
    while (YES) {
        double remaining = deadline - NSProcessInfo.processInfo.systemUptime;
        if (remaining <= 0) return ETIMEDOUT;
        int ready = poll(&entry, 1, (int)ceil(remaining * 1000));
        if (ready > 0) return (entry.revents & (events | POLLHUP | POLLERR)) ? 0 : EBADF;
        if (ready == 0) return ETIMEDOUT;
        if (errno != EINTR) return errno;
    }
}

static void IKSendLiveLyrics(int fd, NSData *data) {
    const uint8_t *bytes = data.bytes;
    NSUInteger offset = 0;
    double deadline = NSProcessInfo.processInfo.systemUptime + 0.2;
    while (offset < data.length && IKWaitLocalSocket(fd, POLLOUT, deadline) == 0) {
        ssize_t count = send(fd, bytes + offset, data.length - offset, 0);
        if (count > 0) offset += (NSUInteger)count;
        else if (count == 0 || (errno != EINTR && errno != EAGAIN)) break;
    }
}

@implementation IKLocalSocketListener {
    dispatch_block_t _releaseEndpoint;
}
- (instancetype)initWithDirectory:(NSURL *)directory readerUID:(uid_t)readerUID status:(NSDictionary **)status
                           accept:(void (^)(int))handler {
    if (!(self = [super init])) return nil;
    struct sockaddr_un address;
    if (!IKLiveLyricsAddress(directory, &address)) return IKLiveSocketFailure(status, @"address", directory.isFileURL ? ENAMETOOLONG : EINVAL);
    NSError *directoryError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES
                                                attributes:@{NSFilePosixPermissions:@0755} error:&directoryError])
        return IKLiveSocketFailure(status, @"create-directory", IKLiveDirectoryError(directoryError));
    int dir = open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (dir < 0) return IKLiveSocketFailure(status, @"open-directory", errno);
    int lock = -1, fd = -1;
    BOOL ownsNode = NO, listening = NO;
    const struct sockaddr *endpoint = (const struct sockaddr *)&address;
    @try {
        struct stat directoryInfo;
        if (fstat(dir, &directoryInfo) != 0) return IKLiveSocketFailure(status, @"stat-directory", errno);
        if (directoryInfo.st_uid != geteuid()) return IKLiveSocketFailure(status, @"directory-owner", EPERM);
        if (directoryInfo.st_mode & 0022) return IKLiveSocketFailure(status, @"directory-mode", EACCES);
        lock = openat(dir, "ls.lock", O_RDONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (lock < 0) return IKLiveSocketFailure(status, @"open-lock", errno);
        struct stat lockInfo;
        if (fstat(lock, &lockInfo) != 0) return IKLiveSocketFailure(status, @"stat-lock", errno);
        if (!S_ISREG(lockInfo.st_mode) || lockInfo.st_uid != geteuid()) return IKLiveSocketFailure(status, @"verify-lock", EPERM);
        if (flock(lock, LOCK_EX | LOCK_NB) != 0) return IKLiveSocketFailure(status, @"lock", errno);
        fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) return IKLiveSocketFailure(status, @"create-socket", errno);
        if (!IKConfigureLiveSocket(fd)) return IKLiveSocketFailure(status, @"socket-options", errno);
        int bindError = bind(fd, endpoint, address.sun_len) == 0 ? 0 : errno;
        if (bindError == EADDRINUSE) {
            // An app killed without cleanup can leave its socket inode behind.
            struct stat stale, current;
            int probe = socket(AF_UNIX, SOCK_STREAM, 0);
            if (probe >= 0) {
                if (IKConfigureLiveSocket(probe) && fstatat(dir, "ls", &stale, AT_SYMLINK_NOFOLLOW) == 0 &&
                    S_ISSOCK(stale.st_mode) && (stale.st_uid == geteuid() || stale.st_uid == readerUID) && connect(probe, endpoint, address.sun_len) < 0 &&
                    errno == ECONNREFUSED && fstatat(dir, "ls", &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                    current.st_dev == stale.st_dev && current.st_ino == stale.st_ino && unlinkat(dir, "ls", 0) == 0)
                    bindError = bind(fd, endpoint, address.sun_len) == 0 ? 0 : errno;
                close(probe);
            }
        }
        if (bindError) return IKLiveSocketFailure(status, @"bind", bindError);
        struct stat inode, reachable;
        if (fstatat(dir, "ls", &inode, AT_SYMLINK_NOFOLLOW) != 0) return IKLiveSocketFailure(status, @"stat-node", errno);
        if (!S_ISSOCK(inode.st_mode) || inode.st_uid != geteuid()) return IKLiveSocketFailure(status, @"verify-node", EPERM);
        if (lstat(address.sun_path, &reachable) != 0) return IKLiveSocketFailure(status, @"stat-node", errno);
        if (reachable.st_dev != inode.st_dev || reachable.st_ino != inode.st_ino) return IKLiveSocketFailure(status, @"verify-node", ESTALE);
        ownsNode = YES;
        if (readerUID != geteuid() && fchownat(dir, "ls", readerUID, (gid_t)-1, AT_SYMLINK_NOFOLLOW) != 0)
            return IKLiveSocketFailure(status, @"node-owner", errno);
        if (fchmodat(dir, "ls", 0600, AT_SYMLINK_NOFOLLOW) != 0) return IKLiveSocketFailure(status, @"node-mode", errno);
        if (listen(fd, 4) != 0) return IKLiveSocketFailure(status, @"listen", errno);
        dispatch_queue_t queue = dispatch_queue_create("com.ycldd.local.socket",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        dispatch_source_t listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, queue);
        if (!listener) return IKLiveSocketFailure(status, @"listen-source", ENOMEM);
        dispatch_source_set_event_handler(listener, ^{
            @autoreleasepool {
                int peer = accept(fd, NULL, NULL);
                if (peer < 0) return;
                uid_t uid;
                gid_t group;
                if (IKConfigureLiveSocket(peer) && getpeereid(peer, &uid, &group) == 0 && (uid == 0 || uid == geteuid() || uid == readerUID))
                    handler(peer);
                close(peer);
            }
        });
        // GCD owns the listening fd until its last accept callback has left.
        // The callback never uses the directory fd or the flock.
        dispatch_source_set_cancel_handler(listener, ^{ close(fd); });
        _releaseEndpoint = ^{
            dispatch_source_cancel(listener);
            struct stat current;
            if (fstatat(dir, "ls", &current, AT_SYMLINK_NOFOLLOW) == 0 && current.st_dev == inode.st_dev && current.st_ino == inode.st_ino)
                unlinkat(dir, "ls", 0);
            close(lock);
            close(dir);
        };
        listening = YES;
        dispatch_resume(listener);
        if (status) *status = @{@"stage":@"ready", @"errno":@0};
        return self;
    } @finally {
        if (!listening) {
            if (ownsNode) unlinkat(dir, "ls", 0);
            if (fd >= 0) close(fd);
            if (lock >= 0) close(lock);
            close(dir);
        }
    }
}

- (void)invalidate {
    @synchronized (self) {
        if (_releaseEndpoint) {
            _releaseEndpoint();
            _releaseEndpoint = nil;
        }
    }
}

- (void)dealloc { [self invalidate]; }
@end

@interface IKLiveLyricsPublisher ()
@property(atomic, copy) NSData *payload;
@property(nonatomic, strong) IKLocalSocketListener *listener;
@end

@implementation IKLiveLyricsPublisher
- (instancetype)initWithDirectory:(NSURL *)directory {
    return [self initWithDirectory:directory readerUID:geteuid() status:NULL];
}

- (instancetype)initWithDirectory:(NSURL *)directory readerUID:(uid_t)readerUID {
    return [self initWithDirectory:directory readerUID:readerUID status:NULL];
}

- (instancetype)initWithDirectory:(NSURL *)directory readerUID:(uid_t)readerUID status:(NSDictionary **)status {
    if (!(self = [super init])) return nil;
    __weak typeof(self) weakSelf = self;
    _listener = [[IKLocalSocketListener alloc] initWithDirectory:directory readerUID:readerUID status:status
        accept:^(int peer) { IKSendLiveLyrics(peer, weakSelf.payload); }];
    return _listener ? self : nil;
}

- (BOOL)publishSnapshot:(NSDictionary *)snapshot {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:snapshot format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    BOOL valid = data.length && data.length <= IKLiveLyricsLimit;
    self.payload = valid ? data : nil;
    return valid;
}
@end

NSDictionary *IKReadLiveLyrics(NSURL *directory) {
    return IKReadLiveLyricsWithStatus(directory, NULL);
}

static int IKConnectFailure(NSDictionary **status, NSString *stage, int error) {
    IKLiveSocketFailure(status, stage, error);
    return -1;
}

int IKConnectLocalSocket(NSURL *directory, double deadline, NSDictionary **status) {
    struct sockaddr_un address;
    if (!IKLiveLyricsAddress(directory, &address)) return IKConnectFailure(status, @"address", directory.isFileURL ? ENAMETOOLONG : EINVAL);
    struct stat inode;
    if (lstat(address.sun_path, &inode) != 0) return IKConnectFailure(status, @"stat-node", errno);
    if (!S_ISSOCK(inode.st_mode)) return IKConnectFailure(status, @"verify-node", ENOTSOCK);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return IKConnectFailure(status, @"create-socket", errno);
    BOOL connected = NO;
    @try {
        if (!IKConfigureLiveSocket(fd)) return IKConnectFailure(status, @"socket-options", errno);
        int error = connect(fd, (const struct sockaddr *)&address, address.sun_len) == 0 ? 0 : errno;
        if (error == EINPROGRESS) {
            error = IKWaitLocalSocket(fd, POLLOUT, deadline);
            if (!error) {
                socklen_t length = sizeof(error);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) != 0) error = errno;
            }
        }
        if (error) return IKConnectFailure(status, @"connect", error);
        uid_t uid;
        gid_t group;
        if (getpeereid(fd, &uid, &group) != 0) return IKConnectFailure(status, @"peer", errno);
        if (uid != inode.st_uid && uid != 0) return IKConnectFailure(status, @"peer", EPERM);
        connected = YES;
        return fd;
    } @finally {
        if (!connected) close(fd);
    }
}

NSDictionary *IKReadLiveLyricsWithStatus(NSURL *directory, NSDictionary **status) {
    double deadline = NSProcessInfo.processInfo.systemUptime + 0.25;
    int fd = IKConnectLocalSocket(directory, deadline, status);
    if (fd < 0) return nil;
    NSMutableData *data = [NSMutableData data];
    @try {
        uint8_t bytes[8192];
        for (;;) {
            int waitError = IKWaitLocalSocket(fd, POLLIN, deadline);
            if (waitError) return IKLiveSocketFailure(status, @"read", waitError);
            ssize_t count = recv(fd, bytes, sizeof(bytes), 0);
            if (count == 0) break;
            if (count < 0 && (errno == EINTR || errno == EAGAIN)) continue;
            if (count < 0) return IKLiveSocketFailure(status, @"read", errno);
            if ((NSUInteger)count > IKLiveLyricsLimit - data.length) return IKLiveSocketFailure(status, @"read-limit", EMSGSIZE);
            [data appendBytes:bytes length:(NSUInteger)count];
        }
    } @finally {
        close(fd);
    }
    if (!data.length) return IKLiveSocketFailure(status, @"empty", 0);
    id packet = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil];
    if (![packet isKindOfClass:NSDictionary.class]) return IKLiveSocketFailure(status, @"decode", EINVAL);
    for (NSString *key in @[@"recording", @"timeline", @"clock"]) {
        id value = packet[key];
        if (value && ![value isKindOfClass:NSDictionary.class]) return IKLiveSocketFailure(status, @"decode", EINVAL);
    }
    if (status) *status = @{@"stage":@"ok", @"errno":@0};
    return packet;
}

NSString *IKLyricString(id value, NSUInteger limit) {
    if (![value isKindOfClass:NSString.class] || [value length] > limit) return nil;
    NSString *s = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return s.length ? s : nil;
}

NSString *IKLyricFold(NSString *text) {
    if (![text isKindOfClass:NSString.class] || text.length > 4096) return @"";
    NSString *plain = text.precomposedStringWithCompatibilityMapping.lowercaseString;
    NSMutableString *folded = [NSMutableString stringWithCapacity:plain.length];
    NSCharacterSet *dropped = ({
        NSMutableCharacterSet *set = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
        [set formUnionWithCharacterSet:NSCharacterSet.punctuationCharacterSet];
        [set formUnionWithCharacterSet:NSCharacterSet.symbolCharacterSet];
        [set formUnionWithCharacterSet:NSCharacterSet.controlCharacterSet];
        set;
    });
    [plain enumerateSubstringsInRange:NSMakeRange(0, plain.length) options:NSStringEnumerationByComposedCharacterSequences
                           usingBlock:^(NSString *piece, NSRange range, NSRange enclosing, BOOL *stop) {
        if ([piece rangeOfCharacterFromSet:dropped.invertedSet].location != NSNotFound) [folded appendString:piece];
    }];
    return folded;
}

NSDictionary *IKTrackIdentity(id externalID, id persistentID, id title, id artist, double duration) {
    NSString *external = IKLyricString(externalID, 512);
    NSString *persistent = [persistentID isKindOfClass:NSNumber.class] ? [persistentID stringValue] : IKLyricString(persistentID, 128);
    if ([persistent isEqualToString:@"0"]) persistent = nil;
    NSString *name = IKLyricString(title, 512);
    if (!external && !persistent && !name && !IKLyricString(artist,512) && !(duration > 0)) return nil;
    return @{@"externalID":external ?: @"", @"persistentID":persistent ?: @"", @"title":name ?: @"",
             @"artist":IKLyricString(artist, 512) ?: @"", @"duration":@(isfinite(duration) ? MAX(0, duration) : 0)};
}

NSDictionary *IKReportedTrack(id externalID, id persistentID, id title, id artist, id duration, BOOL live) {
    BOOL numeric = [duration isKindOfClass:NSNumber.class];
    double seconds = numeric ? [duration doubleValue] : 0;
    if ([duration isKindOfClass:NSString.class]) {
        NSScanner *scanner = [NSScanner scannerWithString:duration];
        numeric = [scanner scanDouble:&seconds] && scanner.atEnd && isfinite(seconds);
        if (!numeric) seconds = 0;
    }
    NSDictionary *raw = IKTrackIdentity(externalID,persistentID,title,artist,seconds);
    if (!raw || (!live && !(numeric && seconds == 0))) return raw;
    NSMutableDictionary *stream = [raw mutableCopy];
    stream[@"live"] = @YES;
    return stream;
}

static NSString *IKReliableID(NSDictionary *track, NSString *key) {
    if ([key isEqual:@"persistentID"] && [track[@"unstablePersistentID"] isEqual:@YES]) return nil;
    return IKLyricString(track[key],512);
}

BOOL IKSameRecording(NSDictionary *a, NSDictionary *b) {
    if (!a || !b) return NO;
    for (NSString *key in @[@"externalID", @"persistentID"]) {
        NSString *x = IKReliableID(a,key), *y = IKReliableID(b,key);
        if (x && y) return [x isEqualToString:y];
    }
    NSString *title = IKLyricString(a[@"title"], 512), *artist = IKLyricString(a[@"artist"], 512);
    if (!title || ![title isEqual:b[@"title"]] || !artist || ![artist isEqual:b[@"artist"]]) return NO;
    if (![a[@"duration"] isKindOfClass:NSNumber.class] || ![b[@"duration"] isKindOfClass:NSNumber.class]) return NO;
    double x = [a[@"duration"] doubleValue], y = [b[@"duration"] doubleValue];
    return x > 0 && y > 0 && fabs(x-y) < 1.0;
}

NSString *IKRecordingFile(NSString *bundleID, NSDictionary *track) {
    if (!bundleID.length || [track[@"live"] isEqual:@YES] || !IKSameRecording(track, track)) return nil;
    NSMutableArray *components = [NSMutableArray arrayWithObject:bundleID.lowercaseString];
    for (NSString *key in @[@"externalID", @"persistentID"]) {
        if (IKReliableID(track,key)) { [components addObjectsFromArray:@[key, track[key]]]; break; }
    }
    if (components.count == 1) {
        [components addObjectsFromArray:@[track[@"title"], track[@"artist"], @(llround([track[@"duration"] doubleValue]))]];
    }
    NSData *d = [NSJSONSerialization dataWithJSONObject:components options:0 error:nil];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, hash);
    NSMutableString *name = [NSMutableString string];
    for (NSUInteger i=0; i<sizeof(hash); i++) [name appendFormat:@"%02x", hash[i]];
    return [name stringByAppendingPathExtension:@"plist"];
}

NSArray<NSString *> *IKRecordingFilenames(NSString *bundle, NSDictionary *track) {
    NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSet];
    NSMutableDictionary *candidate = [track mutableCopy];
    NSString *name = IKRecordingFile(bundle, candidate);
    if (name) [names addObject:name];
    for (NSString *key in @[@"externalID", @"persistentID"]) {
        if (![candidate[key] length]) continue;
        [candidate removeObjectForKey:key];
        name = IKRecordingFile(bundle, candidate);
        if (name) [names addObject:name];
    }
    // A local import may have been saved before this ID first changed mid-song.
    if ([track[@"unstablePersistentID"] isEqual:@YES] && [track[@"persistentID"] length]) {
        candidate = [track mutableCopy];
        [candidate removeObjectForKey:@"unstablePersistentID"];
        [candidate removeObjectForKey:@"externalID"];
        name = IKRecordingFile(bundle,candidate);
        if (name) [names addObject:name];
    }
    return names.array;
}

static NSString *IKRawSignature(NSDictionary *raw) {
    if (!raw) return nil;
    NSData *d = [NSJSONSerialization dataWithJSONObject:@[raw[@"title"] ?: @"", raw[@"artist"] ?: @""] options:0 error:nil];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, hash);
    return [[NSData dataWithBytes:hash length:sizeof(hash)] base64EncodedStringWithOptions:0];
}

BOOL IKConflictingRecordingIDs(NSDictionary *a, NSDictionary *b) {
    for (NSString *key in @[@"externalID", @"persistentID"]) {
        NSString *x = IKReliableID(a,key), *y = IKReliableID(b,key);
        if (x && y) return ![x isEqual:y];
    }
    return NO;
}

static NSNumber *IKIndex(id value) {
    return [value isKindOfClass:NSNumber.class] && [value doubleValue] >= 0 ? value : nil;
}

@implementation IKRecordingTracker {
    NSString *_bundle;
    NSArray<NSString *> *_baselineFields, *_lastFields;
    NSDictionary *_raw;
    double _startedAt;
    BOOL _inheritedTitle;
    NSNumber *_index, *_position;
}

- (BOOL)observe:(NSDictionary *)raw album:(NSString *)album queueIndex:(NSNumber *)index
       position:(NSNumber *)position bundle:(NSString *)bundle {
    if (!raw) {
        BOOL changed = _recording != nil;
        _recording = nil; _raw = nil; _lastFields = nil; _baselineFields = nil;
        _carLyric = nil; _lyricField = 0; _index = nil; _position = nil; _bundle = nil;
        _inheritedTitle = NO;
        return changed;
    }
    index = IKIndex(index);
    if (![position isKindOfClass:NSNumber.class] || !isfinite(position.doubleValue) || position.doubleValue < 0) position = nil;
    NSString *title = IKLyricString(raw[@"title"],512), *artist = IKLyricString(raw[@"artist"],512);
    NSArray *fields = @[title ?: @"", artist ?: @"", album ?: @""];
    double duration = [raw[@"duration"] doubleValue], previous = [_recording[@"duration"] doubleValue];
    BOOL sameDuration = previous > 0 && duration > 0 && fabs(previous-duration) < 1;
    BOOL titleChanged = title && [_lastFields[0] length] && ![title isEqual:_lastFields[0]];
    BOOL artistChanged = artist && [_lastFields[1] length] && ![artist isEqual:_lastFields[1]];
    BOOL newApp = bundle.length && _bundle.length && ![_bundle isEqual:bundle];
    BOOL newSlot = index && _index && ![index isEqual:_index];
    BOOL restarted = position && _position.doubleValue > 5 && position.doubleValue <= 2;
    BOOL stream = [raw[@"live"] isEqual:@YES] || (previous <= 0 && duration <= 0) ||
                  ([_recording[@"live"] isEqual:@YES] && duration <= 0);
    BOOL newExternal = [raw[@"externalID"] length] && [_recording[@"externalID"] length] &&
                       ![raw[@"externalID"] isEqual:_recording[@"externalID"]];
    BOOL changedPID = [raw[@"persistentID"] length] && [_recording[@"persistentID"] length] &&
                      ![raw[@"persistentID"] isEqual:_recording[@"persistentID"]];
    BOOL continuous = position && _position && position.doubleValue > 2 && position.doubleValue >= _position.doubleValue;
    // Quarantine only with independent continuity evidence. Never suppress a queue change or a restart.
    BOOL sameSlot = index && _index && [index isEqual:_index];
    BOOL sparseInSlot = sameSlot && (!position || !_position) && previous > 0 && (sameDuration || duration == 0);
    BOOL bothFieldsChanged = titleChanged && artistChanged;
    BOOL unstable = [_recording[@"unstablePersistentID"] isEqual:@YES] ||
        (changedPID && !newSlot && !newExternal &&
         ((sameDuration && continuous && (sameSlot || !bothFieldsChanged)) || (sparseInSlot && !bothFieldsChanged)));
    BOOL sharedID = [raw[@"externalID"] length] && [raw[@"externalID"] isEqual:_recording[@"externalID"]];
    BOOL sharedPID = !unstable && [raw[@"persistentID"] length] && [raw[@"persistentID"] isEqual:_recording[@"persistentID"]];
    BOOL fresh = !_recording || newApp || newSlot || newExternal || (changedPID && !unstable && !sharedID) ||
        (stream && titleChanged) || (previous > 0 && [raw[@"live"] isEqual:@YES] && ![_recording[@"live"] isEqual:@YES]);
    if (!fresh && !sharedID && changedPID && restarted) fresh = YES;
    if (!fresh && !sharedID && !sharedPID) {
        BOOL differentDuration = previous > 0 && duration > 0 && !sameDuration;
        BOOL changedSongTitle = titleChanged && ![title isEqual:_baselineFields[0]] && _lyricField != 1 &&
                                [artist isEqual:_baselineFields[1]];
        BOOL nearEnd = previous > 0 && _position.doubleValue >= previous-2;
        fresh = differentDuration || (restarted && (changedSongTitle || (titleChanged && artistChanged) ||
                                                      (nearEnd && (titleChanged || artistChanged))));
    }
    double now = NSProcessInfo.processInfo.systemUptime;
    if (fresh) {
        _inheritedTitle = !newApp && !stream && title && ([title isEqual:_baselineFields[0]] || [title isEqual:_lastFields[0]]);
        _startedAt = now;
        NSMutableDictionary *base = [raw mutableCopy];
        if (duration <= 0) base[@"live"] = @YES;
        base[@"playSession"] = NSUUID.UUID.UUIDString;
        _recording = [base copy];
        _baselineFields = fields;
        _lastFields = fields;
        _lyricField = 0;
        _index = nil; _position = nil;
    } else {
        // Fill first observations that arrived late without replacing known baseline values.
        NSMutableDictionary *base = [_recording mutableCopy];
        for (NSString *key in @[@"externalID",@"persistentID",@"title",@"artist"]) {
            if (![base[key] length] && [raw[key] length]) base[key] = raw[key];
        }
        if (previous <= 0 && duration > 0) base[@"duration"] = @(duration);
        if ([raw[@"live"] isEqual:@YES]) base[@"live"] = @YES;
        else if (duration > 0) [base removeObjectForKey:@"live"];
        if (unstable) base[@"unstablePersistentID"] = @YES;
        NSMutableArray *baseline = [_baselineFields mutableCopy];
        NSMutableArray *current = [fields mutableCopy];
        for (NSUInteger i=0; i<current.count; i++) {
            if (![current[i] length]) current[i] = _lastFields[i];
            if (![baseline[i] length]) baseline[i] = current[i];
        }
        // The boundary packet can still carry the previous song's title.
        if (_inheritedTitle && now-_startedAt <= 5 && titleChanged && _lyricField != 1) {
            baseline[0] = title;
            base[@"title"] = title;
            base[@"correctedTitle"] = @YES;
            _inheritedTitle = NO;
        }
        if (stream) {
            // A radio station may keep its content ID across programs and never publish a duration.
            base[@"artist"] = current[1];
            baseline = [current mutableCopy];
            _lyricField = 0;
        }
        if (![base isEqual:_recording]) _recording = [base copy];
        NSInteger selected = 0;
        NSMutableArray<NSNumber *> *moved = [NSMutableArray array];
        for (NSNumber *field in @[@2,@1,@3]) {
            NSUInteger i = field.unsignedIntegerValue-1;
            if (![current[i] isEqual:baseline[i]] && ![current[i] isEqual:_lastFields[i]]) [moved addObject:field];
        }
        NSInteger leader = 0;
        if (moved.count >= 2) {
            // 两个字段错开一句滚动：b 现在显示的是 a 上一次显示的那句，a 走在前面，取 a
            for (NSNumber *a in moved) for (NSNumber *b in moved) {
                NSUInteger i = a.unsignedIntegerValue-1, j = b.unsignedIntegerValue-1;
                if (i == j || ![_lastFields[i] length] || [_lastFields[i] isEqual:baseline[i]]) continue;
                NSString *shown = IKLyricFold(current[j]);
                if (shown.length && [shown isEqual:IKLyricFold(_lastFields[i])] && ![IKLyricFold(current[i]) isEqual:IKLyricFold(_lastFields[j])])
                    leader = a.integerValue;
            }
            if (!leader && !_lyricField) {
                // 还没认定字段：车载歌词一打开，播放器常把“歌名 - 歌手”放进另一个字段，那不是歌词
                NSString *song = IKLyricFold(baseline[0]);
                NSMutableArray *lyrics = [NSMutableArray array];
                for (NSNumber *field in moved) {
                    NSString *value = IKLyricFold(current[field.unsignedIntegerValue-1]);
                    if (song.length >= 2 && [value containsString:song]) continue;
                    [lyrics addObject:field];
                }
                if (lyrics.count && lyrics.count < moved.count) moved = lyrics;
            }
        }
        // Prefer the established lyric field. On an ambiguous first update, keep the artist-field cue.
        for (NSNumber *field in moved) {
            if (!selected || _lyricField == field.integerValue) selected = field.integerValue;
        }
        if (leader) selected = leader;
        if (selected) _lyricField = selected;
        if (_lyricField && [current[_lyricField-1] isEqual:baseline[_lyricField-1]]) _lyricField = 0;
        _baselineFields = baseline;
        _lastFields = current;
    }
    NSString *line = _lyricField ? _lastFields[_lyricField-1] : nil;
    if (fresh || ![(line ?: @"") isEqual:(_carLyric ?: @"")]) _lyricUpdatedAt = NSProcessInfo.processInfo.systemUptime;
    _carLyric = line;
    _raw = @{@"title":_lastFields[0], @"artist":_lastFields[1]};
    if (index) _index = index;
    if (position) _position = position;
    if (bundle.length) _bundle = [bundle copy];
    return fresh;
}

- (NSDictionary *)snapshotAtUptime:(double)uptime wall:(double)wall {
    if (!_recording || !_bundle.length) return nil;
    NSMutableDictionary *state = [_recording mutableCopy];
    state[@"bundleID"] = _bundle;
    state[@"observed"] = IKRawSignature(_raw);
    if (_index) state[@"queueIndex"] = _index;
    state[@"uptime"] = @(uptime);
    state[@"wall"] = @(wall);
    if (_carLyric.length) {
        state[@"carLyric"] = _carLyric;
        state[@"lyricField"] = @(_lyricField);
        state[@"lyricUptime"] = @(_lyricUpdatedAt);
    }
    return state;
}

@end

// Pair independent observers even when the settings UI or HUD opens mid-verse.
// Only the live handoff uses session evidence. Persisted timelines still require a strict recording match.
NSDictionary *IKLiveRecording(NSDictionary *s, NSString *bundle, NSDictionary *raw,
                              NSNumber *index, NSString *pairedSession, double uptime, double wall) {
    if (!raw || !bundle.length || ![s[@"bundleID"] isEqual:bundle] || !IKLyricString(s[@"playSession"],64) ||
        ![s[@"uptime"] isKindOfClass:NSNumber.class] || ![s[@"wall"] isKindOfClass:NSNumber.class]) return nil;
    double age = uptime - [s[@"uptime"] doubleValue];
    double wallAge = wall - [s[@"wall"] doubleValue];
    if (!isfinite(age) || !isfinite(wallAge) || age < 0 || age > 10 || fabs(wallAge-age) > 1) return nil;
    if (IKConflictingRecordingIDs(s,raw) || (IKIndex(index) && IKIndex(s[@"queueIndex"]) && ![s[@"queueIndex"] isEqual:index])) return nil;
    NSDictionary *base = IKTrackIdentity(s[@"externalID"],s[@"persistentID"],s[@"title"],s[@"artist"],
                                         [s[@"duration"] isKindOfClass:NSNumber.class] ? [s[@"duration"] doubleValue] : 0);
    double d = [raw[@"duration"] doubleValue], baselineDuration = [base[@"duration"] doubleValue];
    if (!base || (d > 0 && baselineDuration > 0 && fabs(d-baselineDuration) >= 1)) return nil;
    if ([s[@"live"] isEqual:@YES] && ((d > 0 && ![raw[@"live"] isEqual:@YES]) ||
        ([raw[@"title"] length] && ![raw[@"title"] isEqual:base[@"title"]]))) return nil;
    NSMutableDictionary *canonical = [base mutableCopy];
    canonical[@"playSession"] = s[@"playSession"];
    if ([s[@"unstablePersistentID"] isEqual:@YES]) canonical[@"unstablePersistentID"] = @YES;
    if ([s[@"correctedTitle"] isEqual:@YES]) canonical[@"correctedTitle"] = @YES;
    if ([s[@"live"] isEqual:@YES]) canonical[@"live"] = @YES;
    if (!(pairedSession && [s[@"playSession"] isEqual:pairedSession]) && !IKSameRecording(raw,canonical) &&
        ![s[@"observed"] isEqual:IKRawSignature(raw)]) return nil;
    return canonical;
}

NSString *IKFreshPlayerLyric(NSDictionary *snapshot, IKRecordingTracker *local, NSDictionary *raw) {
    NSString *line = IKLyricString(snapshot[@"carLyric"],512);
    if (!line) return nil;
    double change = [snapshot[@"lyricUptime"] isKindOfClass:NSNumber.class] ? [snapshot[@"lyricUptime"] doubleValue] : 0;
    if ([snapshot[@"observed"] isEqual:IKRawSignature(raw)] ||
        (change > 0 && change <= [snapshot[@"uptime"] doubleValue] && change >= local.lyricUpdatedAt)) return line;
    return nil;
}

NSString *IKDecodeLyricText(NSData *d) {
    if (!d.length || d.length > IKMaxLyricBytes) return nil;
    const uint8_t *bytes = d.bytes;
    if (d.length >= 2 && ((bytes[0]==0xff && bytes[1]==0xfe) || (bytes[0]==0xfe && bytes[1]==0xff)))
        return [[NSString alloc] initWithData:d encoding:NSUnicodeStringEncoding];
    if (d.length >= 4 && d.length % 2 == 0) {
        if (bytes[1] == 0 && (bytes[0] == '[' || bytes[0] == '<'))
            return [[NSString alloc] initWithData:d encoding:NSUTF16LittleEndianStringEncoding];
        if (bytes[0] == 0 && (bytes[1] == '[' || bytes[1] == '<'))
            return [[NSString alloc] initWithData:d encoding:NSUTF16BigEndianStringEncoding];
    }
    NSString *utf = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (utf) return utf;
    NSStringEncoding gb = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
    return [[NSString alloc] initWithData:d encoding:gb];
}

NSData *IKReadLyricFile(NSURL *url) {
    NSNumber *regular = nil, *size = nil;
    if (!url.isFileURL || ![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue) return nil;
    if ([url getResourceValue:&size forKey:NSURLFileSizeKey error:nil] && size.unsignedLongLongValue > IKMaxLyricBytes) return nil;
    NSFileHandle *h = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    if (!h) return nil;
    NSData *data = [h readDataUpToLength:IKMaxLyricBytes + 1 error:nil];
    [h closeAndReturnError:nil];
    return data.length && data.length <= IKMaxLyricBytes ? data : nil;
}

static double IKTime(NSDictionary *row, NSArray *keys, BOOL ms, double fallback) {
    for (NSString *key in keys) {
        id v = row[key];
        if (!v) continue;
        double n;
        if ([v isKindOfClass:NSNumber.class]) n = [v doubleValue];
        else if ([v isKindOfClass:NSString.class]) {
            NSScanner *scanner = [NSScanner scannerWithString:v];
            if (![scanner scanDouble:&n] || !scanner.atEnd) return fallback;
        } else return fallback;
        if (!isfinite(n) || n < 0) return fallback;
        return ms || [key hasSuffix:@"Ms"] ? n/1000.0 : n;
    }
    return fallback;
}

// 每个字的时间：和这一行同一个时间单位；位置和长度要落在文字里面；按起点排好。有一项不合格就整组不要
static NSArray *IKNormalizedWords(id value, BOOL ms, NSUInteger textLength) {
    if (![value isKindOfClass:NSArray.class] || [value count] > 400) return nil;
    NSMutableArray *words = [NSMutableArray array];
    double last = -1;
    for (NSDictionary *w in value) {
        if (![w isKindOfClass:NSDictionary.class]) return nil;
        double start = IKTime(w, @[@"startMs",@"start"], ms, -1), end = IKTime(w, @[@"endMs",@"end"], ms, -1);
        if (end <= start) {
            double length = IKTime(w, @[@"durationMs",@"duration"], ms, 0);
            end = length > 0 ? start + length : -1;
        }
        id loc = w[@"location"], len = w[@"length"];
        if (start < 0 || end <= start || start < last || ![loc isKindOfClass:NSNumber.class] || ![len isKindOfClass:NSNumber.class]) return nil;
        NSInteger location = [loc integerValue], length = [len integerValue];
        if (location < 0 || length <= 0 || location + length > (NSInteger)textLength) return nil;
        last = start;
        [words addObject:@{@"start":@(start), @"end":@(end), @"location":@(location), @"length":@(length)}];
    }
    return words;
}

NSUInteger IKKaraokeLineCount(NSArray<NSDictionary *> *lines) {
    NSUInteger count = 0;
    for (NSDictionary *line in lines) if ([line isKindOfClass:NSDictionary.class] && [line[@"words"] count]) count++;
    return count;
}

static NSArray<NSDictionary *> *IKNormalizeLines(NSArray *lines, BOOL milliseconds, double duration, BOOL original) {
    if (![lines isKindOfClass:NSArray.class] || lines.count > 4000) return @[];
    NSMutableArray<NSDictionary *> *cues = [NSMutableArray array];
    for (NSDictionary *item in lines) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        id text = item[@"text"] ?: item[@"lyric"] ?: item[@"line"];
        if (![text isKindOfClass:NSString.class] || [text length] > 2048) continue;
        BOOL ms = item[@"timeUnit"] ? [@[@"ms",@"millisecond",@"milliseconds",@YES] containsObject:item[@"timeUnit"]] : milliseconds;
        double start = IKTime(item, @[@"startMs",@"start",@"timeMs",@"time",@"timestampMs",@"timestamp",@"beginMs",@"begin"], ms, -1);
        if (start < 0 || (duration > 0 && start >= duration)) continue;
        double end = IKTime(item, @[@"endMs",@"end",@"endTimeMs",@"endTime"], ms, -1);
        if (end <= start) {
            double length = IKTime(item, @[@"durationMs",@"duration"], ms, 0);
            end = length > 0 ? start + length : HUGE_VAL;
        }
        // Word locations are UTF-16 offsets into the exact source text.
        NSString *plain = original || [item[@"words"] isKindOfClass:NSArray.class] ? text : (IKLyricString(text, 2048) ?: @"");
        NSMutableDictionary *cue = [@{@"start":@(start), @"end":@(end), @"text":plain,
                                      @"clearAfter":@([item[@"clearAfter"] isEqual:@YES])} mutableCopy];
        NSArray *words = IKNormalizedWords(item[@"words"], ms, plain.length);
        if (words) cue[@"words"] = words;
        [cues addObject:cue];
    }
    [cues sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"start"] compare:b[@"start"]];
    }];
    // Some players put a translation at the same timestamp. Keep the first nonempty original.
    NSMutableArray *unique = [NSMutableArray array];
    for (NSDictionary *cue in cues) {
        if (!original && [unique.lastObject[@"start"] isEqual:cue[@"start"]]) {
            if (![unique.lastObject[@"text"] length]) unique[unique.count-1] = cue;
        } else [unique addObject:cue];
    }
    NSMutableArray *result = [NSMutableArray array];
    for (NSUInteger i=0; i<unique.count; i++) {
        NSDictionary *cue = unique[i];
        double start = [cue[@"start"] doubleValue], end = [cue[@"end"] doubleValue];
        double limit = i+1 < unique.count ? [unique[i+1][@"start"] doubleValue] : duration;
        if (limit > start || (original && i+1 < unique.count)) end = MIN(end, limit);
        if (!isfinite(end)) end = start + 4;
        if (![cue[@"text"] length]) continue;
        NSDictionary *next = i+1 < unique.count ? unique[i+1] : nil;
        BOOL clear = [cue[@"clearAfter"] boolValue] || (next && ![next[@"text"] length]);
        // Keep the completed fill across a short musical breath. An explicit empty cue ends it.
        double displayEnd = next && !clear && limit-end < 2.0 ? limit : end;
        NSMutableDictionary *row = [@{@"text":cue[@"text"], @"start":@(start), @"end":@(end),
                                      @"displayEnd":@(displayEnd), @"clearAfter":@(clear)} mutableCopy];
        if (cue[@"words"]) row[@"words"] = cue[@"words"];
        [result addObject:row];
    }
    return result;
}

NSArray<NSDictionary *> *IKNormalizeLyricLines(NSArray *lines, BOOL milliseconds, double duration) {
    return IKNormalizeLines(lines, milliseconds, duration, NO);
}

NSArray<NSDictionary *> *IKNormalizeOriginalLines(NSArray *lines, double duration) {
    return IKNormalizeLines(lines, NO, duration, YES);
}

@interface IKQRCText : NSObject <NSXMLParserDelegate>
@property(nonatomic, copy) NSString *lyrics;
@end
@implementation IKQRCText
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)name namespaceURI:(NSString *)uri
 qualifiedName:(NSString *)qualified attributes:(NSDictionary *)attrs {
    if (!self.lyrics && attrs[@"LyricContent"]) { self.lyrics = attrs[@"LyricContent"]; [parser abortParsing]; }
}
@end

// 一行卡拉 OK 歌词里每个字的时间。QRC 是“字(起点,时长)”，YRC 是“(起点,时长,0)字”，都是毫秒，起点是整首歌里的绝对时间。
// 返回去掉时间标记的文字；words 里每项 @{start, end（秒）, location, length（在返回文字里的位置）}。
// 行的两端空白会被 IKLyricString 去掉，位置按去掉以后算。0.7.0 以前这些标记直接被删掉，岛只能整句匀速填色（用户 #204）
static NSString *IKKaraokeWords(NSString *line, NSRegularExpression *marker, double shift, NSMutableArray *words) {
    NSArray<NSTextCheckingResult *> *marks = [marker matchesInString:line options:0 range:NSMakeRange(0, line.length)];
    if (!marks.count) return line;
    NSMutableString *plain = [NSMutableString string];
    NSMutableArray *raw = [NSMutableArray array];
    void (^take)(NSTextCheckingResult *, NSRange) = ^(NSTextCheckingResult *mk, NSRange textRange) {
        NSString *piece = [line substringWithRange:textRange];
        NSUInteger location = plain.length;
        [plain appendString:piece];
        double at = [line substringWithRange:[mk rangeAtIndex:1]].doubleValue / 1000 - shift;
        double len = [line substringWithRange:[mk rangeAtIndex:2]].doubleValue / 1000;
        if (piece.length && len > 0 && raw.count < 400)
            [raw addObject:@{@"start":@(at), @"end":@(at + len), @"location":@(location), @"length":@(piece.length)}];
    };
    if (marks.firstObject.range.location == 0) {
        // YRC：标记在字前面，字一直到下一个标记
        for (NSUInteger i = 0; i < marks.count; i++) {
            NSUInteger from = NSMaxRange(marks[i].range), to = i + 1 < marks.count ? marks[i + 1].range.location : line.length;
            take(marks[i], NSMakeRange(from, to - from));
        }
    } else {
        // QRC：标记在字后面，字从上一个标记之后开始
        NSUInteger cursor = 0;
        for (NSTextCheckingResult *mk in marks) {
            take(mk, NSMakeRange(cursor, mk.range.location - cursor));
            cursor = NSMaxRange(mk.range);
        }
        if (cursor < line.length) [plain appendString:[line substringFromIndex:cursor]];
    }
    NSUInteger lead = 0;
    while (lead < plain.length && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[plain characterAtIndex:lead]]) lead++;
    NSUInteger trimmedLength = [plain stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length;
    for (NSDictionary *w in raw) {
        NSInteger location = [w[@"location"] integerValue] - (NSInteger)lead, length = [w[@"length"] integerValue];
        if (location < 0) { length += location; location = 0; }
        if (location >= (NSInteger)trimmedLength) continue;
        length = MIN(length, (NSInteger)trimmedLength - location);
        if (length <= 0) continue;
        [words addObject:@{@"start":w[@"start"], @"end":w[@"end"], @"location":@(location), @"length":@(length)}];
    }
    return [plain stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

NSArray<NSDictionary *> *IKParseTimedLyrics(NSString *input, double duration) {
    NSString *text = IKLyricString(input, IKMaxLyricBytes);
    if (!text) return @[];
    if ([text hasPrefix:@"<"]) {
        IKQRCText *delegate = [IKQRCText new];
        NSXMLParser *parser = [[NSXMLParser alloc] initWithData:[text dataUsingEncoding:NSUTF8StringEncoding]];
        parser.shouldResolveExternalEntities = NO;
        parser.delegate = delegate;
        [parser parse];
        text = delegate.lyrics;
        if (!text) return @[];
    }
    static NSRegularExpression *lrc, *karaoke, *word, *offset;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lrc = [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d{1,3}):([0-5]\\d)(?:[.:](\\d{1,3}))?\\]" options:0 error:nil];
        karaoke = [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d+),(\\d+)\\]([^\\[\\r\\n]*)" options:0 error:nil];
        word = [NSRegularExpression regularExpressionWithPattern:@"\\((\\d+),(\\d+)(?:,\\d+)?\\)" options:0 error:nil];
        offset = [NSRegularExpression regularExpressionWithPattern:@"\\[offset:\\s*([+-]?\\d+)\\]" options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSRange all = NSMakeRange(0, text.length);
    NSTextCheckingResult *offsetTag = [offset firstMatchInString:text options:0 range:all];
    double shift = offsetTag ? [text substringWithRange:[offsetTag rangeAtIndex:1]].doubleValue / 1000 : 0;
    NSMutableArray *rows = [NSMutableArray array];
    [karaoke enumerateMatchesInString:text options:0 range:all usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
        NSString *line = [text substringWithRange:[m rangeAtIndex:3]];
        NSMutableArray *words = [NSMutableArray array];
        NSString *plain = IKKaraokeWords(line, word, shift, words);
        double start = [text substringWithRange:[m rangeAtIndex:1]].doubleValue / 1000 - shift;
        double length = [text substringWithRange:[m rangeAtIndex:2]].doubleValue / 1000;
        if (start + length > 0) {
            NSMutableDictionary *row = [@{@"start":@(MAX(0,start)), @"end":@(start+length), @"text":plain} mutableCopy];
            if (words.count) row[@"words"] = words;
            [rows addObject:row];
        }
        *stop = rows.count > 4000;
    }];
    if (!rows.count) [text enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        NSArray *tags = [lrc matchesInString:line options:0 range:NSMakeRange(0, line.length)];
        NSTextCheckingResult *last = tags.lastObject;
        if (!last) return;
        NSString *plain = [line substringFromIndex:NSMaxRange(last.range)];
        for (NSTextCheckingResult *m in tags) {
            NSRange f = [m rangeAtIndex:3];
            double fraction = f.location == NSNotFound ? 0 : [line substringWithRange:f].doubleValue / pow(10, f.length);
            double start = [line substringWithRange:[m rangeAtIndex:1]].doubleValue * 60
                         + [line substringWithRange:[m rangeAtIndex:2]].doubleValue + fraction - shift;
            [rows addObject:@{@"start":@(MAX(0,start)), @"text":plain}];
            if (rows.count > 4000) { *stop = YES; break; }
        }
    }];
    return IKNormalizeLyricLines(rows, NO, duration);
}

NSUInteger IKNextLyricIndex(NSArray<NSDictionary *> *lines, double position) {
    NSUInteger low = 0, high = lines.count;
    while (low < high) {
        NSUInteger mid = low + (high-low)/2;
        if ([lines[mid][@"start"] doubleValue] <= position) low = mid+1;
        else high = mid;
    }
    return low;
}

NSUInteger IKCurrentLyricIndex(NSArray<NSDictionary *> *lines, double position) {
    NSUInteger next = IKNextLyricIndex(lines, position);
    if (!next) return NSNotFound;
    NSDictionary *line = lines[next-1];
    if (position >= [line[@"displayEnd"] ?: line[@"end"] doubleValue]) return NSNotFound;
    return next-1;
}

BOOL IKPlayerPosition(NSDictionary *sample, NSString *bundle, NSDictionary *track, BOOL playing,
                      double uptime, double wall, double *position, double *rate) {
    if (!sample || ![sample[@"bundleID"] isEqual:bundle] || !IKSameRecording(sample,track)) return NO;
    if (sample[@"playSession"] && track[@"playSession"] && ![sample[@"playSession"] isEqual:track[@"playSession"]]) return NO;
    for (NSString *key in @[@"position", @"rate", @"uptime", @"wall"]) {
        if (![sample[key] isKindOfClass:NSNumber.class] || !isfinite([sample[key] doubleValue])) return NO;
    }
    double age = uptime - [sample[@"uptime"] doubleValue];
    double speed = [sample[@"rate"] doubleValue], base = [sample[@"position"] doubleValue];
    if (age < 0 || age > 8 || fabs((wall-[sample[@"wall"] doubleValue])-age) > 1 ||
        base < 0 || speed < 0 || speed > 8 || (!playing && speed > 0)) return NO;
    if (position) *position = base + age*speed;
    if (rate) *rate = speed;
    return YES;
}

@implementation IKPlaybackClock {
    double _base, _anchor;
    NSNumber *_lastSample;
    NSDate *_lastStamp;
}
- (double)positionAt:(double)uptime { return MAX(0, _base + MAX(0, uptime-_anchor)*_speed); }
- (void)updatePosition:(NSNumber *)sample stamp:(NSDate *)stamp playing:(BOOL)playing
                  rate:(double)rate sameTrack:(BOOL)same wall:(NSDate *)wall uptime:(double)uptime {
    double speed = playing && isfinite(rate) && rate > 0 ? rate : 0;
    BOOL valid = [sample isKindOfClass:NSNumber.class] && isfinite(sample.doubleValue) && sample.doubleValue >= 0;
    BOOL sameSample = [_lastSample isEqual:sample];
    BOOL toggled = same && ((_speed > 0) != (speed > 0));
    BOOL fresh = valid && (!same || !sameSample || (!toggled && stamp && ![stamp isEqual:_lastStamp]));
    if (toggled && sameSample) _lastStamp = stamp;
    double position = same ? [self positionAt:uptime] : 0;
    if (fresh) {
        position = sample.doubleValue;
        if (stamp && speed > 0) position += MAX(0, [wall timeIntervalSinceDate:stamp])*speed;
        _lastSample = sample;
        _lastStamp = stamp;
    } else if (!same) { _lastSample = nil; _lastStamp = nil; }
    _base = position;
    _anchor = uptime;
    _speed = speed;
}
@end
