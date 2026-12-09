#import "LockScreenProtocol.h"

@class TemporaryHost;

NS_ASSUME_NONNULL_BEGIN

@interface LockScreenClient : NSObject

- (instancetype)initWithHost:(TemporaryHost *)host;

- (void)fetchStatusWithCompletion:(void (^)(LockScreenStatus *status))completion;
- (void)unlockWithPassword:(NSString *)password completion:(void (^)(LockScreenUnlockResult *result))completion;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
