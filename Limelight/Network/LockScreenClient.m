#import "LockScreenClient.h"
#import "HttpManager.h"
#import "TemporaryHost.h"

@implementation LockScreenClient {
    TemporaryHost *_host;
    dispatch_queue_t _queue;
    NSURLSession *_activeSession;
    BOOL _cancelled;
}

- (instancetype)initWithHost:(TemporaryHost *)host {
    if ((self = [super init])) {
        _host = host;
        _queue = dispatch_queue_create("SideLantern.LockScreenClient", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)cancel {
    dispatch_async(_queue, ^{
        self->_cancelled = YES;
        [self->_activeSession invalidateAndCancel];
        self->_activeSession = nil;
    });
}

- (void)dealloc {
    [_activeSession invalidateAndCancel];
}

- (void)performRequestBuilder:(NSURLRequest * _Nullable (^)(NSURL *baseURL))requestBuilder
                   completion:(void (^)(NSData * _Nullable data, NSInteger httpStatusCode, NSError * _Nullable error))completion {
    dispatch_async(_queue, ^{
        if (self->_cancelled) {
            return;
        }
        NSString *address = self->_host.activeAddress;
        NSData *cert = self->_host.serverCert;
        if (address.length == 0 || cert.length == 0) {
            completion(nil, 0, [NSError errorWithDomain:@"SideLantern.LockScreen" code:EHOSTDOWN userInfo:nil]);
            return;
        }

        HttpManager *http = [[HttpManager alloc] initWithAddress:address httpsPort:self->_host.httpsPort serverCert:cert];
        NSURL *baseURL = [http lockScreenBaseURL];
        NSURLRequest *request = baseURL ? requestBuilder(baseURL) : nil;
        if (request == nil) {
            completion(nil, 0, [NSError errorWithDomain:@"SideLantern.LockScreen" code:400 userInfo:nil]);
            return;
        }

        [self->_activeSession invalidateAndCancel];
        NSURLSession *session = [http newLockScreenSession];
        self->_activeSession = session;

        [[session dataTaskWithRequest:request completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
            NSInteger statusCode = [response isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)response statusCode] : 0;
            dispatch_async(self->_queue, ^{
                if (self->_activeSession == session) {
                    self->_activeSession = nil;
                }
                [session finishTasksAndInvalidate];
                if (self->_cancelled) {
                    return;
                }
                completion(data, statusCode, error);
            });
        }] resume];
    });
}

- (void)fetchStatusWithCompletion:(void (^)(LockScreenStatus *status))completion {
    [self performRequestBuilder:^NSURLRequest * _Nullable(NSURL *baseURL) {
        return LockScreenStatusRequest(baseURL);
    } completion:^(NSData * _Nullable data, NSInteger httpStatusCode, NSError * _Nullable error) {
        LockScreenStatus *status = [LockScreenStatus statusFromData:data httpStatusCode:httpStatusCode error:error];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(status);
        });
    }];
}

- (void)unlockWithPassword:(NSString *)password completion:(void (^)(LockScreenUnlockResult *result))completion {
    NSString *passwordCopy = [password copy];
    [self performRequestBuilder:^NSURLRequest * _Nullable(NSURL *baseURL) {
        return LockScreenUnlockRequest(baseURL, passwordCopy);
    } completion:^(NSData * _Nullable data, NSInteger httpStatusCode, NSError * _Nullable error) {
        LockScreenUnlockResult *result = [LockScreenUnlockResult resultFromData:data httpStatusCode:httpStatusCode error:error];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(result);
        });
    }];
}

@end
