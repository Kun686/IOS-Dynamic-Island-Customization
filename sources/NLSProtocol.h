#import <Foundation/Foundation.h>

#define NCLExternalPort 57414
#define NCLLiveSchema @"netease_live_v1"
#define NLSBodyLimit (2 * 1024 * 1024)

NS_ASSUME_NONNULL_BEGIN
NSDictionary *NLSDirectConnection(void);
NSDictionary * _Nullable NLSReadSnapshot(NSData *data, NSError * _Nullable * _Nullable error);
NSDictionary *NLSPresentation(NSDictionary * _Nullable snapshot, double uptime);
NSDictionary * _Nullable NLSCueAtPosition(NSArray *lines, double position, BOOL next);
NS_ASSUME_NONNULL_END
