#import <Foundation/Foundation.h>
#import "TailscaleState.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const TailscaleManagerDidUpdateStateNotification;
FOUNDATION_EXPORT NSInteger const TailscaleDefaultBasePort;

@interface TailscaleManager : NSObject

@property (nonatomic, readonly) TailscaleState *state;
@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL isAvailable;
@property (nonatomic, copy, readonly, nullable) NSString *activeTargetIP;
@property (nonatomic, copy, readonly, nullable) NSString *activeTargetName;
@property (nonatomic, copy, readonly, nullable) NSString *activeTargetUuid;

+ (instancetype)sharedManager;

- (void)startIfEnabled;
- (void)setEnabled:(BOOL)enabled completion:(nullable void (^)(NSError * _Nullable error))completion;
- (void)loginWithCompletion:(nullable void (^)(NSError * _Nullable error))completion;
- (void)logoutWithCompletion:(nullable void (^)(NSError * _Nullable error))completion;
- (void)refreshPeersWithCompletion:(nullable void (^)(NSError * _Nullable error))completion;
- (void)selectPeer:(TailscalePeer *)peer completion:(void (^)(NSString * _Nullable loopbackAddress, NSError * _Nullable error))completion;
- (void)setActiveTargetUuid:(nullable NSString *)uuid;
- (BOOL)isProxyingHostUUID:(nullable NSString *)uuid;
- (void)clearTarget;
- (BOOL)openAuthURLIfAvailable;
- (BOOL)isProxiedLoopbackAddress:(nullable NSString *)addressPortString;

@end

NS_ASSUME_NONNULL_END
