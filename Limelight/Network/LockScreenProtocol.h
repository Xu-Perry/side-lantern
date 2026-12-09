#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LockScreenStatus : NSObject

@property (nonatomic, readonly) BOOL available;
@property (nonatomic, readonly) BOOL locked;
@property (nonatomic, readonly) BOOL unlockSupported;
@property (nonatomic, copy, readonly, nullable) NSString *reason;
@property (nonatomic, copy, readonly, nullable) NSString *platform;
@property (nonatomic, readonly) NSInteger httpStatusCode;

+ (instancetype)statusFromData:(nullable NSData *)data
                httpStatusCode:(NSInteger)httpStatusCode
                         error:(nullable NSError *)error;

@end

@interface LockScreenUnlockResult : NSObject

@property (nonatomic, readonly) BOOL unlocked;
@property (nonatomic, readonly) BOOL locked;
@property (nonatomic, copy, readonly, nullable) NSString *reason;
@property (nonatomic, readonly) NSInteger httpStatusCode;
@property (nonatomic, copy, readonly, nullable) NSError *networkError;

+ (instancetype)resultFromData:(nullable NSData *)data
                httpStatusCode:(NSInteger)httpStatusCode
                         error:(nullable NSError *)error;

@end

NSURLRequest * _Nullable LockScreenStatusRequest(NSURL *baseURL);
NSURLRequest * _Nullable LockScreenUnlockRequest(NSURL *baseURL, NSString *password);
NSString *LockScreenUnlockErrorMessage(LockScreenUnlockResult *result);

NS_ASSUME_NONNULL_END
