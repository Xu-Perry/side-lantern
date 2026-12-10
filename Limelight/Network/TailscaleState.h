#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, TailscalePhase) {
    TailscalePhaseStopped = 0,
    TailscalePhaseStarting,
    TailscalePhaseNeedsLogin,
    TailscalePhaseNeedsMachineAuth,
    TailscalePhaseRunning,
    TailscalePhaseRecovering,
    TailscalePhaseError,
};

typedef NS_ENUM(NSInteger, TailscaleHostRoute) {
    TailscaleHostRouteNone = 0,
    TailscaleHostRouteLAN,
    TailscaleHostRouteTailscaleDirect,
    TailscaleHostRouteTailscaleRelay,
    TailscaleHostRouteWAN,
};

@interface TailscalePeer : NSObject

@property (nonatomic, copy, readonly) NSString *peerID;
@property (nonatomic, copy, readonly) NSString *hostname;
@property (nonatomic, copy, readonly) NSString *dnsName;
@property (nonatomic, copy, readonly) NSString *ip;
@property (nonatomic, copy, readonly) NSString *os;
@property (nonatomic, readonly) BOOL online;
@property (nonatomic, readonly) BOOL isSideLantern;
@property (nonatomic, copy, readonly) NSString *connectionMode;
@property (nonatomic, copy, readonly) NSString *relay;

- (instancetype)initWithPeerID:(NSString *)peerID
                      hostname:(NSString *)hostname
                       dnsName:(NSString *)dnsName
                            ip:(NSString *)ip
                            os:(NSString *)os
                        online:(BOOL)online
                 isSideLantern:(BOOL)isSideLantern
                connectionMode:(NSString *)connectionMode
                         relay:(NSString *)relay;

- (NSString *)displayName;

@end

@interface TailscaleState : NSObject

@property (nonatomic, readonly) TailscalePhase phase;
@property (nonatomic, copy, readonly) NSString *phaseString;
@property (nonatomic, copy, readonly) NSString *ip;
@property (nonatomic, copy, readonly) NSString *dnsName;
@property (nonatomic, copy, readonly) NSString *hostname;
@property (nonatomic, copy, readonly, nullable) NSString *authUrl;
@property (nonatomic, copy, readonly) NSString *targetIp;
@property (nonatomic, readonly) NSInteger targetBasePort;
@property (nonatomic, copy, readonly) NSString *connectionMode;
@property (nonatomic, copy, readonly) NSString *relay;
@property (nonatomic, copy, readonly, nullable) NSString *errorMessage;
@property (nonatomic, copy, readonly) NSArray<TailscalePeer *> *peers;

+ (instancetype)stoppedState;
+ (instancetype)stateFromJSONString:(nullable NSString *)jsonString;
- (instancetype)stateWithPhase:(TailscalePhase)phase phaseString:(NSString *)phaseString;

@end

BOOL TailscaleIsValidAuthURLString(NSString * _Nullable urlString);
NSURL * _Nullable TailscaleValidatedAuthURL(NSString * _Nullable urlString);
BOOL TailscaleIsLoopbackAddress(NSString * _Nullable addressPortString);
BOOL TailscaleIsCGNATAddress(NSString * _Nullable addressPortString);
BOOL TailscaleIsPrivateLANAddress(NSString * _Nullable addressPortString);
NSString *TailscaleStripPortFromAddress(NSString * _Nullable addressPortString);
NSString *TailscaleFormatHostname(NSString * _Nullable deviceName);

NS_ASSUME_NONNULL_END
