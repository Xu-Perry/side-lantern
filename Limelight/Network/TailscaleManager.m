#import "TailscaleManager.h"
#import <UIKit/UIKit.h>

#if !TARGET_OS_TV && __has_include(<TsnetMobile/TsnetMobile.h>)
#import <TsnetMobile/TsnetMobile.h>
#define SIDELANTERN_HAS_TSNET 1
#else
#define SIDELANTERN_HAS_TSNET 0
#endif

NSNotificationName const TailscaleManagerDidUpdateStateNotification = @"SideLanternTailscaleManagerDidUpdateStateNotification";
NSInteger const TailscaleDefaultBasePort = 47989;
static NSString *const kTailscaleEnabledDefaultsKey = @"SideLanternTailscaleEnabled";

static NSString * _Nullable TailscaleStateDirectory(NSError **error) {
    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    if (base == nil) {
        return nil;
    }
    NSURL *dir = [base URLByAppendingPathComponent:@"SideLanternTailscale" isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }
    [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return dir.path;
}

#if SIDELANTERN_HAS_TSNET
@interface TailscaleManager () <SLTsnetTsnetmobileEventListener>
@end
#endif

@implementation TailscaleManager {
    dispatch_queue_t _queue;
    TailscaleState *_state;
    NSString *_activeTargetIP;
    NSString *_activeTargetName;
    NSString *_activeTargetUuid;
    BOOL _enabled;
#if SIDELANTERN_HAS_TSNET
    SLTsnetTsnetmobileClient *_client;
#endif
}

+ (instancetype)sharedManager {
    static TailscaleManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[TailscaleManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("SideLantern.TailscaleManager", DISPATCH_QUEUE_SERIAL);
        _state = [TailscaleState stoppedState];
        _enabled = [NSUserDefaults.standardUserDefaults boolForKey:kTailscaleEnabledDefaultsKey];
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(handleWillEnterForeground)
                                                   name:UIApplicationWillEnterForegroundNotification
                                                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)isAvailable {
#if SIDELANTERN_HAS_TSNET
    return YES;
#else
    return NO;
#endif
}

- (TailscaleState *)state {
    @synchronized(self) {
        return _state;
    }
}

- (BOOL)enabled {
    @synchronized(self) {
        return _enabled;
    }
}

- (NSString *)activeTargetIP {
    @synchronized(self) {
        return _activeTargetIP;
    }
}

- (NSString *)activeTargetName {
    @synchronized(self) {
        return _activeTargetName;
    }
}

- (NSString *)activeTargetUuid {
    @synchronized(self) {
        return _activeTargetUuid;
    }
}

- (void)setActiveTargetUuid:(nullable NSString *)uuid {
    @synchronized(self) {
        _activeTargetUuid = uuid.length > 0 ? [uuid copy] : nil;
    }
}

- (BOOL)isProxyingHostUUID:(nullable NSString *)uuid {
    if (uuid.length == 0) {
        return NO;
    }
    @synchronized(self) {
        return _activeTargetIP.length > 0 &&
               _state.phase == TailscalePhaseRunning &&
               _activeTargetUuid.length > 0 &&
               [_activeTargetUuid isEqualToString:uuid];
    }
}

- (BOOL)isProxiedLoopbackAddress:(nullable NSString *)addressPortString {
    if (!TailscaleIsLoopbackAddress(addressPortString)) {
        return NO;
    }
    @synchronized(self) {
        return _activeTargetIP.length > 0 && _state.phase == TailscalePhaseRunning;
    }
}

- (void)publishState:(TailscaleState *)newState {
    @synchronized(self) {
        _state = newState;
        if (newState.targetIp.length > 0) {
            _activeTargetIP = [newState.targetIp copy];
        } else if (newState.phase == TailscalePhaseStopped || newState.phase == TailscalePhaseNeedsLogin) {
            _activeTargetIP = nil;
            _activeTargetName = nil;
            _activeTargetUuid = nil;
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:TailscaleManagerDidUpdateStateNotification object:self];
    });
}

#if SIDELANTERN_HAS_TSNET
- (void)onStateChanged:(NSString * _Nullable)stateJSON {
    [self publishState:[TailscaleState stateFromJSONString:stateJSON]];
}

- (SLTsnetTsnetmobileClient * _Nullable)ensureClientLocked:(NSError **)error {
    if (_client != nil) {
        return _client;
    }
    NSString *stateDir = TailscaleStateDirectory(error);
    if (stateDir.length == 0) {
        return nil;
    }
    _client = SLTsnetTsnetmobileNewClient(stateDir, TailscaleFormatHostname(UIDevice.currentDevice.name), self, error);
    return _client;
}
#endif

- (void)handleWillEnterForeground {
    if (!self.enabled) {
        return;
    }
    [self refreshPeersWithCompletion:nil];
}

- (void)startIfEnabled {
    if (!self.enabled || !self.isAvailable) {
        return;
    }
    [self setEnabled:YES completion:nil];
}

- (void)setEnabled:(BOOL)enabled completion:(nullable void (^)(NSError * _Nullable error))completion {
    @synchronized(self) {
        _enabled = enabled;
    }
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kTailscaleEnabledDefaultsKey];

    dispatch_async(_queue, ^{
        NSError *error = nil;
#if SIDELANTERN_HAS_TSNET
        if (enabled) {
            SLTsnetTsnetmobileClient *client = [self ensureClientLocked:&error];
            if (client != nil) {
                [client start:&error];
                [self publishState:[TailscaleState stateFromJSONString:[client getStateJSON]]];
            }
        } else {
            if (self->_client != nil) {
                [self->_client setTarget:@"" basePort:(long)TailscaleDefaultBasePort error:nil];
                [self->_client stop:&error];
                [self publishState:[TailscaleState stateFromJSONString:[self->_client getStateJSON]]];
            } else {
                [self publishState:[TailscaleState stoppedState]];
            }
            @synchronized(self) {
                self->_activeTargetIP = nil;
                self->_activeTargetName = nil;
                self->_activeTargetUuid = nil;
            }
        }
#else
        error = [NSError errorWithDomain:@"SideLantern.Tailscale"
                                    code:501
                                userInfo:@{NSLocalizedDescriptionKey: @"Embedded Tailscale framework is not bundled in this build."}];
#endif
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(error);
            });
        }
    });
}

- (void)loginWithCompletion:(nullable void (^)(NSError * _Nullable error))completion {
    dispatch_async(_queue, ^{
        NSError *error = nil;
#if SIDELANTERN_HAS_TSNET
        SLTsnetTsnetmobileClient *client = [self ensureClientLocked:&error];
        if (client != nil) {
            [client login:&error];
            [self publishState:[TailscaleState stateFromJSONString:[client getStateJSON]]];
        }
#else
        error = [NSError errorWithDomain:@"SideLantern.Tailscale"
                                    code:501
                                userInfo:@{NSLocalizedDescriptionKey: @"Embedded Tailscale framework is not bundled in this build."}];
#endif
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(error);
            });
        }
    });
}

- (void)logoutWithCompletion:(nullable void (^)(NSError * _Nullable error))completion {
    dispatch_async(_queue, ^{
        NSError *error = nil;
#if SIDELANTERN_HAS_TSNET
        if (self->_client != nil) {
            [self->_client setTarget:@"" basePort:(long)TailscaleDefaultBasePort error:nil];
            [self->_client logout:&error];
            [self publishState:[TailscaleState stateFromJSONString:[self->_client getStateJSON]]];
        }
        @synchronized(self) {
            self->_activeTargetIP = nil;
            self->_activeTargetName = nil;
            self->_activeTargetUuid = nil;
        }
#endif
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(error);
            });
        }
    });
}

- (void)refreshPeersWithCompletion:(nullable void (^)(NSError * _Nullable error))completion {
    dispatch_async(_queue, ^{
        NSError *error = nil;
#if SIDELANTERN_HAS_TSNET
        if (self->_client != nil) {
            [self->_client refreshPeers:&error];
            [self publishState:[TailscaleState stateFromJSONString:[self->_client getStateJSON]]];
        }
#endif
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(error);
            });
        }
    });
}

- (void)selectPeer:(TailscalePeer *)peer completion:(void (^)(NSString * _Nullable loopbackAddress, NSError * _Nullable error))completion {
    NSString *peerIP = [peer.ip copy];
    NSString *peerName = [peer.displayName copy];
    dispatch_async(_queue, ^{
        NSError *error = nil;
        NSString *loopback = nil;
#if SIDELANTERN_HAS_TSNET
        SLTsnetTsnetmobileClient *client = [self ensureClientLocked:&error];
        if (client != nil && peerIP.length > 0) {
            if ([client setTarget:peerIP basePort:(long)TailscaleDefaultBasePort error:&error]) {
                @synchronized(self) {
                    if (![self->_activeTargetIP isEqualToString:peerIP]) {
                        self->_activeTargetUuid = nil;
                    }
                    self->_activeTargetIP = peerIP;
                    self->_activeTargetName = peerName;
                }
                loopback = @"127.0.0.1";
                [self publishState:[TailscaleState stateFromJSONString:[client getStateJSON]]];
            }
        }
#else
        error = [NSError errorWithDomain:@"SideLantern.Tailscale"
                                    code:501
                                userInfo:@{NSLocalizedDescriptionKey: @"Embedded Tailscale framework is not bundled in this build."}];
#endif
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(loopback, error);
        });
    });
}

- (void)clearTarget {
    dispatch_async(_queue, ^{
#if SIDELANTERN_HAS_TSNET
        if (self->_client != nil) {
            [self->_client setTarget:@"" basePort:(long)TailscaleDefaultBasePort error:nil];
            [self publishState:[TailscaleState stateFromJSONString:[self->_client getStateJSON]]];
        }
#endif
        @synchronized(self) {
            self->_activeTargetIP = nil;
            self->_activeTargetName = nil;
            self->_activeTargetUuid = nil;
        }
    });
}

- (BOOL)openAuthURLIfAvailable {
    NSURL *url = TailscaleValidatedAuthURL(self.state.authUrl);
    if (url == nil) {
        return NO;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    });
    return YES;
}

@end
