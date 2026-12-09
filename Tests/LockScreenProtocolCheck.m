#import <Foundation/Foundation.h>
#import "LockScreenProtocol.h"
#include <assert.h>

static NSData *JSONData(id object) {
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
}

int main(void) {
    @autoreleasepool {
        // Status request builder checks
        NSURLRequest *statusReq = LockScreenStatusRequest([NSURL URLWithString:@"https://[::1]:47984/?legacy=1#frag"]);
        assert(statusReq != nil);
        assert([statusReq.HTTPMethod isEqualToString:@"GET"]);
        assert([statusReq.URL.absoluteString isEqualToString:@"https://[::1]:47984/sidelantern/v1/lock-screen"]);
        assert(statusReq.cachePolicy == NSURLRequestReloadIgnoringLocalCacheData);
        assert(LockScreenStatusRequest([NSURL URLWithString:@"http://192.168.1.10:47989"]) == nil);
        assert(LockScreenStatusRequest([NSURL URLWithString:@"https://"]) == nil);

        // Unlock request builder checks
        NSURLRequest *unlockReq = LockScreenUnlockRequest([NSURL URLWithString:@"https://192.168.1.10:47984"], @"p@ss\"w0rd!中文");
        assert(unlockReq != nil);
        assert([unlockReq.HTTPMethod isEqualToString:@"POST"]);
        assert([unlockReq.URL.absoluteString isEqualToString:@"https://192.168.1.10:47984/sidelantern/v1/lock-screen/unlock"]);
        assert([[unlockReq valueForHTTPHeaderField:@"Content-Type"] isEqualToString:@"application/json"]);
        NSDictionary *unlockBody = [NSJSONSerialization JSONObjectWithData:unlockReq.HTTPBody options:0 error:nil];
        assert([unlockBody isKindOfClass:NSDictionary.class]);
        assert([unlockBody[@"password"] isEqualToString:@"p@ss\"w0rd!中文"]);
        assert(LockScreenUnlockRequest([NSURL URLWithString:@"https://192.168.1.10:47984"], @"") == nil);
        assert(LockScreenUnlockRequest([NSURL URLWithString:@"http://192.168.1.10:47984"], @"secret") == nil);

        // Status response parsing
        LockScreenStatus *lockedSupported = [LockScreenStatus statusFromData:JSONData(@{
            @"locked": @YES,
            @"unlockSupported": @YES,
            @"reason": @"ok",
            @"platform": @"macos"
        }) httpStatusCode:200 error:nil];
        assert(lockedSupported.available);
        assert(lockedSupported.locked);
        assert(lockedSupported.unlockSupported);
        assert([lockedSupported.reason isEqualToString:@"ok"]);
        assert([lockedSupported.platform isEqualToString:@"macos"]);

        LockScreenStatus *lockedUnsupported = [LockScreenStatus statusFromData:JSONData(@{
            @"locked": @YES,
            @"unlockSupported": @NO,
            @"reason": @"screen_sharing_disabled",
            @"platform": @"macos"
        }) httpStatusCode:200 error:nil];
        assert(lockedUnsupported.available);
        assert(lockedUnsupported.locked);
        assert(!lockedUnsupported.unlockSupported);
        assert([lockedUnsupported.reason isEqualToString:@"screen_sharing_disabled"]);

        LockScreenStatus *unlocked = [LockScreenStatus statusFromData:JSONData(@{
            @"locked": @NO,
            @"unlockSupported": @YES,
            @"reason": @"ok",
            @"platform": @"macos"
        }) httpStatusCode:200 error:nil];
        assert(unlocked.available);
        assert(!unlocked.locked);

        // Graceful fallback for older hosts (404), network failures, and invalid JSON
        LockScreenStatus *legacy404 = [LockScreenStatus statusFromData:[@"Not Found" dataUsingEncoding:NSUTF8StringEncoding]
                                                        httpStatusCode:404
                                                                 error:nil];
        assert(!legacy404.available && !legacy404.locked && !legacy404.unlockSupported);

        NSError *netErr = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
        LockScreenStatus *networkFailed = [LockScreenStatus statusFromData:nil httpStatusCode:0 error:netErr];
        assert(!networkFailed.available && !networkFailed.locked);

        LockScreenStatus *malformed = [LockScreenStatus statusFromData:[@"{\"locked\":\"yes\"}" dataUsingEncoding:NSUTF8StringEncoding]
                                                        httpStatusCode:200
                                                                 error:nil];
        assert(!malformed.available && !malformed.locked);

        // Unlock result parsing
        LockScreenUnlockResult *okResult = [LockScreenUnlockResult resultFromData:JSONData(@{
            @"unlocked": @YES,
            @"locked": @NO,
            @"reason": @"ok"
        }) httpStatusCode:200 error:nil];
        assert(okResult.unlocked && !okResult.locked && [okResult.reason isEqualToString:@"ok"]);

        LockScreenUnlockResult *alreadyUnlocked = [LockScreenUnlockResult resultFromData:JSONData(@{
            @"unlocked": @YES,
            @"locked": @NO,
            @"reason": @"already_unlocked"
        }) httpStatusCode:200 error:nil];
        assert(alreadyUnlocked.unlocked && !alreadyUnlocked.locked && [alreadyUnlocked.reason isEqualToString:@"already_unlocked"]);

        LockScreenUnlockResult *invalidCreds = [LockScreenUnlockResult resultFromData:JSONData(@{
            @"unlocked": @NO,
            @"locked": @YES,
            @"reason": @"invalid_credentials"
        }) httpStatusCode:401 error:nil];
        assert(!invalidCreds.unlocked && invalidCreds.locked && [invalidCreds.reason isEqualToString:@"invalid_credentials"]);
        assert(LockScreenUnlockErrorMessage(invalidCreds).length > 0);

        LockScreenUnlockResult *stillLocked = [LockScreenUnlockResult resultFromData:JSONData(@{
            @"unlocked": @NO,
            @"locked": @YES,
            @"reason": @"still_locked"
        }) httpStatusCode:409 error:nil];
        assert(!stillLocked.unlocked && stillLocked.locked && [stillLocked.reason isEqualToString:@"still_locked"]);
        assert(LockScreenUnlockErrorMessage(stillLocked).length > 0);

        LockScreenUnlockResult *sharingDisabled = [LockScreenUnlockResult resultFromData:JSONData(@{
            @"unlocked": @NO,
            @"locked": @YES,
            @"reason": @"screen_sharing_disabled"
        }) httpStatusCode:503 error:nil];
        assert(!sharingDisabled.unlocked && sharingDisabled.locked && [sharingDisabled.reason isEqualToString:@"screen_sharing_disabled"]);
        assert(LockScreenUnlockErrorMessage(sharingDisabled).length > 0);

        LockScreenUnlockResult *badRequest = [LockScreenUnlockResult resultFromData:nil httpStatusCode:400 error:nil];
        assert(!badRequest.unlocked && badRequest.locked && [badRequest.reason isEqualToString:@"invalid_request"]);
        assert(LockScreenUnlockErrorMessage(badRequest).length > 0);

        LockScreenUnlockResult *unlockNetErr = [LockScreenUnlockResult resultFromData:nil httpStatusCode:0 error:netErr];
        assert(!unlockNetErr.unlocked && unlockNetErr.locked && unlockNetErr.networkError != nil);
        assert(LockScreenUnlockErrorMessage(unlockNetErr).length > 0);

        puts("Lock screen protocol checks passed");
    }
    return 0;
}
