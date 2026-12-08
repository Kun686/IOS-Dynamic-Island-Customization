#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
#define QLSVersion @"1.5.0"
#define QLSBodyLimit (2 * 1024 * 1024)
NSDictionary *QLSDirectConnection(void);
NSDictionary * _Nullable QLSReadSnapshot(NSData *data, NSError **error);
BOOL QLSValidateCharacterFile(NSData *data, NSError **error);
NSDictionary *QLSPresentation(NSDictionary * _Nullable snapshot, double uptime);
NSDictionary * _Nullable QLSCueAtPosition(NSArray *lines, double position, BOOL next);
NSString *QLSTime(double milliseconds);
NSString *QLSStateMessage(NSString *state);
NSError *QLSError(NSString *message);
NS_ASSUME_NONNULL_END
