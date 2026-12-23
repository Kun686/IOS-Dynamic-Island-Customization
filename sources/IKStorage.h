#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <errno.h>

NS_ASSUME_NONNULL_BEGIN

// Through 0.7.88 the on-disk names were Library/IslandKit and com.islandkit.*.
// Keep the old namespace for existing files only. Nothing is copied or deleted
// by either process. New installs use YcLDD and both processes prefer new data.
static inline NSString *IKLegacyStorageName(void) {
    return [@"Island" stringByAppendingString:@"Kit"];
}

static inline NSString *IKExistingPath(NSString *current, NSString *legacy, BOOL directory) {
    struct stat entry;
    if (lstat(current.fileSystemRepresentation, &entry) == 0 || errno != ENOENT) return current;
    if (lstat(legacy.fileSystemRepresentation, &entry) != 0) return current;
    return (directory ? S_ISDIR(entry.st_mode) : S_ISREG(entry.st_mode)) ? legacy : current;
}

static inline NSString *IKDataPathInLibrary(NSString *library) {
    return IKExistingPath([library stringByAppendingPathComponent:@"YcLDD"],
                          [library stringByAppendingPathComponent:IKLegacyStorageName()], YES);
}

static inline NSString *IKPreferencePathInLibrary(NSString *library, NSString *key) {
    NSString *root = [library stringByAppendingPathComponent:@"Preferences"];
    NSString *current = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"com.ycldd.%@.plist", key]];
    NSString *legacy = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"com.%@.%@.plist",
                        IKLegacyStorageName().lowercaseString, key]];
    return IKExistingPath(current, legacy, NO);
}

static inline NSString *IKAppDataDirectory(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ path = IKDataPathInLibrary(@"/var/mobile/Library"); });
    return path;
}

static inline NSString *IKSettingsFile(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ path = IKPreferencePathInLibrary(@"/var/mobile/Library", @"prefs"); });
    return path;
}

NS_ASSUME_NONNULL_END
