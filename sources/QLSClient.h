#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface QLSClient : NSObject
@property(nonatomic,copy) void (^onSnapshot)(NSDictionary *snapshot);
@property(nonatomic,readonly) BOOL running;
- (void)start:(NSDictionary *)profile;
- (void)fetchCurrentLyrics:(void (^)(NSData * _Nullable data, NSError * _Nullable error))completion;
- (void)stop;
@end
NS_ASSUME_NONNULL_END
