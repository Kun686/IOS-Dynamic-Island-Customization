#import <Foundation/Foundation.h>

// Only use snapshots validated by NLSReadSnapshot.
NSArray *IKNeteaseDocumentKey(NSDictionary *snapshot);
BOOL IKNeteaseMatchesTrack(NSDictionary *snapshot, NSDictionary *track, NSString *bundleID);
NSDictionary *IKNeteaseTimeline(NSDictionary *snapshot);
NSDictionary *IKNeteaseReadCharacters(NSDictionary *snapshot, NSData *data, NSString **reason);
NSDictionary *IKNeteaseResolveCredit(NSString *rawTitle, NSString *rawArtist, NSDictionary *credit, NSString **line);
NSString *IKNeteaseStateMessage(NSString *state);
