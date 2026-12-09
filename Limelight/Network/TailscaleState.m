#import "TailscaleState.h"

static NSString *TailscaleStringField(NSDictionary *dict, NSString *key) {
    id value = dict[key];
    return [value isKindOfClass:NSString.class] ? (NSString *)value : @"";
}

static BOOL TailscaleBoolField(NSDictionary *dict, NSString *key) {
    id value = dict[key];
    return [value isKindOfClass:NSNumber.class] ? [(NSNumber *)value boolValue] : NO;
}

static NSInteger TailscaleIntField(NSDictionary *dict, NSString *key, NSInteger fallback) {
    id value = dict[key];
    return [value isKindOfClass:NSNumber.class] ? [(NSNumber *)value integerValue] : fallback;
}

static TailscalePhase TailscalePhaseFromString(NSString *phase) {
    if ([phase isEqualToString:@"starting"]) return TailscalePhaseStarting;
    if ([phase isEqualToString:@"needs_login"]) return TailscalePhaseNeedsLogin;
    if ([phase isEqualToString:@"needs_machine_auth"]) return TailscalePhaseNeedsMachineAuth;
    if ([phase isEqualToString:@"running"]) return TailscalePhaseRunning;
    if ([phase isEqualToString:@"error"]) return TailscalePhaseError;
    return TailscalePhaseStopped;
}

BOOL TailscaleIsValidAuthURLString(NSString * _Nullable urlString) {
    return TailscaleValidatedAuthURL(urlString) != nil;
}

NSURL * _Nullable TailscaleValidatedAuthURL(NSString * _Nullable urlString) {
    if (urlString.length == 0) {
        return nil;
    }
    NSURLComponents *components = [NSURLComponents componentsWithString:urlString];
    if (components == nil) {
        return nil;
    }
    if (![[components.scheme lowercaseString] isEqualToString:@"https"]) {
        return nil;
    }
    NSString *host = [components.host lowercaseString];
    if (host.length == 0) {
        return nil;
    }
    if ([host isEqualToString:@"tailscale.com"] || [host hasSuffix:@".tailscale.com"]) {
        return components.URL;
    }
    return nil;
}

BOOL TailscaleIsLoopbackAddress(NSString * _Nullable addressPortString) {
    if (addressPortString.length == 0) {
        return NO;
    }
    NSString *trimmed = [addressPortString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([trimmed hasPrefix:@"["]) {
        NSRange close = [trimmed rangeOfString:@"]"];
        if (close.location != NSNotFound) {
            NSString *host = [trimmed substringWithRange:NSMakeRange(1, close.location - 1)];
            return [host isEqualToString:@"::1"];
        }
        return NO;
    }
    NSRange colon = [trimmed rangeOfString:@":"];
    NSString *host = colon.location == NSNotFound ? trimmed : [trimmed substringToIndex:colon.location];
    return [host isEqualToString:@"127.0.0.1"] || [host.lowercaseString isEqualToString:@"localhost"];
}

NSString *TailscaleFormatHostname(NSString * _Nullable deviceName) {
    static NSString *const kSuffix = @"-sl-ios";
    static const NSUInteger kMaxTotalLength = 63;
    const NSUInteger maxPrefixLength = kMaxTotalLength - kSuffix.length;

    NSString *raw = [deviceName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if ([raw.lowercaseString hasSuffix:@".local"]) {
        raw = [raw substringToIndex:raw.length - 6];
    }

    NSMutableString *clean = [NSMutableString string];
    BOOL lastWasHyphen = NO;
    for (NSUInteger i = 0; i < raw.length; i++) {
        unichar c = [raw characterAtIndex:i];
        if (c >= 'A' && c <= 'Z') {
            c = (unichar)(c - 'A' + 'a');
        }
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [clean appendFormat:@"%c", (char)c];
            lastWasHyphen = NO;
        } else if (clean.length > 0 && !lastWasHyphen) {
            [clean appendString:@"-"];
            lastWasHyphen = YES;
        }
    }

    NSCharacterSet *hyphens = [NSCharacterSet characterSetWithCharactersInString:@"-"];
    NSString *prefix = [clean stringByTrimmingCharactersInSet:hyphens];
    if (prefix.length > maxPrefixLength) {
        prefix = [[prefix substringToIndex:maxPrefixLength] stringByTrimmingCharactersInSet:hyphens];
    }
    if (prefix.length == 0) {
        prefix = @"sidelantern";
    }
    return [prefix stringByAppendingString:kSuffix];
}

@implementation TailscalePeer

- (instancetype)initWithPeerID:(NSString *)peerID
                      hostname:(NSString *)hostname
                       dnsName:(NSString *)dnsName
                            ip:(NSString *)ip
                            os:(NSString *)os
                        online:(BOOL)online
                 isSideLantern:(BOOL)isSideLantern
                connectionMode:(NSString *)connectionMode
                         relay:(NSString *)relay {
    if ((self = [super init])) {
        _peerID = [peerID copy];
        _hostname = [hostname copy];
        _dnsName = [dnsName copy];
        _ip = [ip copy];
        _os = [os copy];
        _online = online;
        _isSideLantern = isSideLantern;
        _connectionMode = connectionMode.length > 0 ? [connectionMode copy] : @"idle";
        _relay = [relay copy] ?: @"";
    }
    return self;
}

- (NSString *)displayName {
    if (_hostname.length > 0) {
        return _hostname;
    }
    if (_dnsName.length > 0) {
        return [_dnsName stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"."]];
    }
    return _ip;
}

@end

@implementation TailscaleState

- (instancetype)initWithPhase:(TailscalePhase)phase
                  phaseString:(NSString *)phaseString
                           ip:(NSString *)ip
                      dnsName:(NSString *)dnsName
                     hostname:(NSString *)hostname
                      authUrl:(nullable NSString *)authUrl
                     targetIp:(NSString *)targetIp
               targetBasePort:(NSInteger)targetBasePort
               connectionMode:(NSString *)connectionMode
                        relay:(NSString *)relay
                 errorMessage:(nullable NSString *)errorMessage
                        peers:(NSArray<TailscalePeer *> *)peers {
    if ((self = [super init])) {
        _phase = phase;
        _phaseString = [phaseString copy];
        _ip = [ip copy];
        _dnsName = [dnsName copy];
        _hostname = [hostname copy];
        _authUrl = [authUrl copy];
        _targetIp = [targetIp copy];
        _targetBasePort = targetBasePort;
        _connectionMode = [connectionMode copy] ?: @"";
        _relay = [relay copy] ?: @"";
        _errorMessage = [errorMessage copy];
        _peers = [peers copy];
    }
    return self;
}

+ (instancetype)stoppedState {
    return [[self alloc] initWithPhase:TailscalePhaseStopped
                           phaseString:@"stopped"
                                    ip:@""
                               dnsName:@""
                              hostname:@""
                               authUrl:nil
                              targetIp:@""
                        targetBasePort:47989
                        connectionMode:@""
                                 relay:@""
                          errorMessage:nil
                                 peers:@[]];
}

+ (instancetype)stateFromJSONString:(nullable NSString *)jsonString {
    if (jsonString.length == 0) {
        return [self stoppedState];
    }
    NSData *data = [jsonString dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) {
        return [self stoppedState];
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![parsed isKindOfClass:NSDictionary.class]) {
        return [self stoppedState];
    }
    NSDictionary *dict = (NSDictionary *)parsed;
    NSString *phaseStr = TailscaleStringField(dict, @"phase");
    if (phaseStr.length == 0) {
        phaseStr = @"stopped";
    }
    TailscalePhase phase = TailscalePhaseFromString(phaseStr);
    NSString *ip = TailscaleStringField(dict, @"ip");
    NSString *dnsName = TailscaleStringField(dict, @"dnsName");
    NSString *hostname = TailscaleStringField(dict, @"hostname");
    NSString *rawAuthUrl = TailscaleStringField(dict, @"authUrl");
    NSString *validatedAuthUrl = TailscaleValidatedAuthURL(rawAuthUrl).absoluteString;
    NSString *targetIp = TailscaleStringField(dict, @"targetIp");
    NSInteger targetBasePort = TailscaleIntField(dict, @"targetBasePort", 47989);
    if (targetBasePort <= 0) {
        targetBasePort = 47989;
    }
    NSString *stateConnectionMode = TailscaleStringField(dict, @"connectionMode");
    NSString *stateRelay = TailscaleStringField(dict, @"relay");
    NSString *rawError = TailscaleStringField(dict, @"error");
    NSString *errorMessage = rawError.length > 0 ? rawError : nil;

    NSMutableArray<TailscalePeer *> *peers = [NSMutableArray array];
    id rawPeers = dict[@"peers"];
    if ([rawPeers isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)rawPeers) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *peerDict = (NSDictionary *)item;
            NSString *peerIP = TailscaleStringField(peerDict, @"ip");
            NSString *peerHost = TailscaleStringField(peerDict, @"hostname");
            if (peerIP.length == 0 && peerHost.length == 0) continue;
            BOOL isSideLantern = TailscaleBoolField(peerDict, @"isSideLantern");
            if (!isSideLantern && [peerHost.lowercaseString hasSuffix:@"-sl-server"]) {
                isSideLantern = YES;
            }
            NSString *peerConnectionMode = TailscaleStringField(peerDict, @"connectionMode");
            if (peerConnectionMode.length == 0) {
                peerConnectionMode = @"idle";
            }
            NSString *peerRelay = TailscaleStringField(peerDict, @"relay");
            TailscalePeer *peer = [[TailscalePeer alloc] initWithPeerID:TailscaleStringField(peerDict, @"id")
                                                               hostname:peerHost
                                                                dnsName:TailscaleStringField(peerDict, @"dnsName")
                                                                     ip:peerIP
                                                                     os:TailscaleStringField(peerDict, @"os")
                                                                 online:TailscaleBoolField(peerDict, @"online")
                                                          isSideLantern:isSideLantern
                                                         connectionMode:peerConnectionMode
                                                                  relay:peerRelay];
            [peers addObject:peer];
        }
    }

    [peers sortUsingComparator:^NSComparisonResult(TailscalePeer *a, TailscalePeer *b) {
        if (a.isSideLantern != b.isSideLantern) {
            return a.isSideLantern ? NSOrderedAscending : NSOrderedDescending;
        }
        if (a.online != b.online) {
            return a.online ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];

    return [[self alloc] initWithPhase:phase
                           phaseString:phaseStr
                                    ip:ip
                               dnsName:dnsName
                              hostname:hostname
                               authUrl:validatedAuthUrl
                              targetIp:targetIp
                        targetBasePort:targetBasePort
                        connectionMode:stateConnectionMode
                                 relay:stateRelay
                          errorMessage:errorMessage
                                 peers:peers];
}

@end
