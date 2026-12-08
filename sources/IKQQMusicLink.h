#import <Foundation/Foundation.h>

// Convert one validated atomic snapshot. Timings remain absolute song seconds.
NSDictionary *IKQQMusicTimeline(NSDictionary *snapshot);
BOOL IKQQMusicMatchesTrack(NSDictionary *snapshot, NSDictionary *track, NSString *bundleID);
