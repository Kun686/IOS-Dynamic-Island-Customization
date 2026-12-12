#import <Foundation/Foundation.h>

// Requires a snapshot validated by QLSReadSnapshot. Snapshot supplies sentence timing only. Full character file is fetched separately.
NSDictionary *IKQQMusicTimeline(NSDictionary *snapshot);
NSDictionary *IKQQMusicTimelineWithCharacters(NSDictionary *snapshot, NSData *data);
NSDictionary *IKQQMusicReadCharacters(NSDictionary *snapshot, NSData *data, NSString **reason);
// [score identity including capture, original document ID and contents, binding ID].
// File requests require the whole key. An already confirmed score may survive a new binding.
NSArray *IKQQMusicDocumentKey(NSDictionary *snapshot);
BOOL IKQQMusicMatchesTrack(NSDictionary *snapshot, NSDictionary *track, NSString *bundleID);
