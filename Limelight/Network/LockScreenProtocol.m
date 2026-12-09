#import "LockScreenProtocol.h"

static const NSTimeInterval kLockScreenStatusTimeout = 3.0;
static const NSTimeInterval kLockScreenLoopbackStatusTimeout = 6.0;
static const NSTimeInterval kLockScreenUnlockTimeout = 15.0;

static BOOL LockScreenIsBooleanNumber(id value) {
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static NSString * _Nullable LockScreenStringValue(id value) {
    return [value isKindOfClass:NSString.class] && [(NSString *)value length] > 0 ? (NSString *)value : nil;
}

static NSDictionary * _Nullable LockScreenParseJSONObject(NSData * _Nullable data) {
    if (data.length == 0) {
        return nil;
    }
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [object isKindOfClass:NSDictionary.class] ? (NSDictionary *)object : nil;
}

@implementation LockScreenStatus

- (instancetype)initWithAvailable:(BOOL)available
                           locked:(BOOL)locked
                  unlockSupported:(BOOL)unlockSupported
                           reason:(nullable NSString *)reason
                         platform:(nullable NSString *)platform
                   httpStatusCode:(NSInteger)httpStatusCode {
    if ((self = [super init])) {
        _available = available;
        _locked = locked;
        _unlockSupported = unlockSupported;
        _reason = [reason copy];
        _platform = [platform copy];
        _httpStatusCode = httpStatusCode;
    }
    return self;
}

+ (instancetype)statusFromData:(nullable NSData *)data
                httpStatusCode:(NSInteger)httpStatusCode
                         error:(nullable NSError *)error {
    if (error != nil || httpStatusCode != 200) {
        return [[self alloc] initWithAvailable:NO
                                        locked:NO
                               unlockSupported:NO
                                        reason:nil
                                      platform:nil
                                httpStatusCode:httpStatusCode];
    }

    NSDictionary *json = LockScreenParseJSONObject(data);
    id lockedValue = json[@"locked"];
    id unlockSupportedValue = json[@"unlockSupported"];
    if (!LockScreenIsBooleanNumber(lockedValue)) {
        return [[self alloc] initWithAvailable:NO
                                        locked:NO
                               unlockSupported:NO
                                        reason:nil
                                      platform:nil
                                httpStatusCode:httpStatusCode];
    }

    BOOL locked = [lockedValue boolValue];
    BOOL unlockSupported = LockScreenIsBooleanNumber(unlockSupportedValue) ? [unlockSupportedValue boolValue] : NO;
    NSString *reason = LockScreenStringValue(json[@"reason"]);
    NSString *platform = LockScreenStringValue(json[@"platform"]);

    return [[self alloc] initWithAvailable:YES
                                    locked:locked
                           unlockSupported:unlockSupported
                                    reason:reason
                                  platform:platform
                            httpStatusCode:httpStatusCode];
}

@end

@implementation LockScreenUnlockResult

- (instancetype)initWithUnlocked:(BOOL)unlocked
                          locked:(BOOL)locked
                          reason:(nullable NSString *)reason
                  httpStatusCode:(NSInteger)httpStatusCode
                    networkError:(nullable NSError *)networkError {
    if ((self = [super init])) {
        _unlocked = unlocked;
        _locked = locked;
        _reason = [reason copy];
        _httpStatusCode = httpStatusCode;
        _networkError = [networkError copy];
    }
    return self;
}

+ (instancetype)resultFromData:(nullable NSData *)data
                httpStatusCode:(NSInteger)httpStatusCode
                         error:(nullable NSError *)error {
    if (error != nil) {
        return [[self alloc] initWithUnlocked:NO
                                       locked:YES
                                       reason:nil
                               httpStatusCode:httpStatusCode
                                 networkError:error];
    }

    NSDictionary *json = LockScreenParseJSONObject(data);
    id unlockedValue = json[@"unlocked"];
    id lockedValue = json[@"locked"];
    NSString *reason = LockScreenStringValue(json[@"reason"]);

    BOOL unlocked = (httpStatusCode == 200) &&
                    LockScreenIsBooleanNumber(unlockedValue) &&
                    [unlockedValue boolValue];
    BOOL locked = LockScreenIsBooleanNumber(lockedValue) ? [lockedValue boolValue] : !unlocked;

    if (reason == nil && !unlocked) {
        switch (httpStatusCode) {
            case 401: reason = @"invalid_credentials"; break;
            case 409: reason = @"still_locked"; break;
            case 503: reason = @"screen_sharing_disabled"; break;
            case 400: reason = @"invalid_request"; break;
            default: break;
        }
    }

    return [[self alloc] initWithUnlocked:unlocked
                                   locked:locked
                                   reason:reason
                           httpStatusCode:httpStatusCode
                             networkError:nil];
}

@end

NSURLRequest * _Nullable LockScreenStatusRequest(NSURL *baseURL) {
    if (![baseURL.scheme isEqualToString:@"https"] || baseURL.host.length == 0) {
        return nil;
    }
    NSURLComponents *components = [NSURLComponents componentsWithURL:baseURL resolvingAgainstBaseURL:NO];
    components.path = @"/sidelantern/v1/lock-screen";
    components.queryItems = nil;
    components.fragment = nil;
    if (components.URL == nil) {
        return nil;
    }
    BOOL isLoopback = [baseURL.host isEqualToString:@"127.0.0.1"] || [baseURL.host.lowercaseString isEqualToString:@"localhost"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:(isLoopback ? kLockScreenLoopbackStatusTimeout : kLockScreenStatusTimeout)];
    request.HTTPMethod = @"GET";
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    return request;
}

NSURLRequest * _Nullable LockScreenUnlockRequest(NSURL *baseURL, NSString *password) {
    if (![baseURL.scheme isEqualToString:@"https"] || baseURL.host.length == 0 || password.length == 0) {
        return nil;
    }
    NSURLComponents *components = [NSURLComponents componentsWithURL:baseURL resolvingAgainstBaseURL:NO];
    components.path = @"/sidelantern/v1/lock-screen/unlock";
    components.queryItems = nil;
    components.fragment = nil;
    if (components.URL == nil) {
        return nil;
    }
    NSData *body = [NSJSONSerialization dataWithJSONObject:@{@"password": password} options:0 error:nil];
    if (body.length == 0) {
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:kLockScreenUnlockTimeout];
    request.HTTPMethod = @"POST";
    request.HTTPBody = body;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    return request;
}

NSString *LockScreenUnlockErrorMessage(LockScreenUnlockResult *result) {
    NSString *reason = result.reason;
    if ([reason isEqualToString:@"invalid_credentials"] || result.httpStatusCode == 401) {
        return NSLocalizedStringFromTable(@"lock_screen.error.invalid_credentials", @"StreamTarget", nil);
    }
    if ([reason isEqualToString:@"screen_sharing_disabled"] || result.httpStatusCode == 503) {
        return NSLocalizedStringFromTable(@"lock_screen.error.screen_sharing_disabled", @"StreamTarget", nil);
    }
    if ([reason isEqualToString:@"still_locked"] || result.httpStatusCode == 409) {
        return NSLocalizedStringFromTable(@"lock_screen.error.still_locked", @"StreamTarget", nil);
    }
    if ([reason isEqualToString:@"unsupported_platform"]) {
        return NSLocalizedStringFromTable(@"lock_screen.error.unsupported_platform", @"StreamTarget", nil);
    }
    if ([reason isEqualToString:@"invalid_request"] || result.httpStatusCode == 400) {
        return NSLocalizedStringFromTable(@"lock_screen.error.invalid_request", @"StreamTarget", nil);
    }
    return NSLocalizedStringFromTable(@"lock_screen.error.connection", @"StreamTarget", nil);
}
