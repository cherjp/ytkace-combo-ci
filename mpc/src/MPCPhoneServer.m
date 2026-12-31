#import "MPCPhoneServer.h"
#import <arpa/inet.h>
#import <errno.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

const uint16_t kMPCPort = 3000;
static const NSUInteger kMPCHeaderLimit = 32 * 1024;
static const NSUInteger kMPCBodyLimit = 64 * 1024;

static NSData *MPCJSON(NSDictionary *object) {
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil] ?: [@"{\"ok\":false}" dataUsingEncoding:NSUTF8StringEncoding];
}

static BOOL MPCAllDigits(NSString *value) {
    if (!value.length) return NO;
    NSCharacterSet *invalid = [NSCharacterSet decimalDigitCharacterSet].invertedSet;
    return [value rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

static NSString *MPCHeaderText(NSData *request, NSRange *headerRange) {
    *headerRange = [request rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding]
                                options:0 range:NSMakeRange(0, request.length)];
    if (headerRange->location == NSNotFound) return nil;
    NSData *headers = [request subdataWithRange:NSMakeRange(0, headerRange->location)];
    return [[NSString alloc] initWithData:headers encoding:NSISOLatin1StringEncoding];
}

static NSInteger MPCContentLength(NSArray<NSString *> *lines, BOOL *valid) {
    NSInteger result = -1;
    *valid = YES;
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSRange colon = [lines[i] rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *name = [[lines[i] substringToIndex:colon.location] lowercaseString];
        NSString *value = [[lines[i] substringFromIndex:NSMaxRange(colon)]
                           stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([name isEqualToString:@"transfer-encoding"]) {
            *valid = NO; // The upstream client sends a normal JSON body.
            return result;
        }
        if ([name isEqualToString:@"content-length"]) {
            if (result != -1 || !MPCAllDigits(value) || value.length > 8) {
                *valid = NO;
                return result;
            }
            result = (NSInteger)value.integerValue;
        }
    }
    return result;
}

MPCParseKind MPCParseRequest(NSData *request, NSDictionary *_Nullable *_Nullable rawBody) {
    if (rawBody) *rawBody = nil;
    if (![request isKindOfClass:NSData.class]) return MPCParseBadRequest;
    NSRange headerRange = NSMakeRange(0, 0);
    NSString *headers = MPCHeaderText(request, &headerRange);
    if (!headers) return request.length <= kMPCHeaderLimit ? MPCParseNeedMore : MPCParseBadRequest;
    if (!headers.length) return MPCParseBadRequest;
    NSArray<NSString *> *lines = [headers componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *start = [lines.firstObject componentsSeparatedByString:@" "];
    if (start.count != 3) return MPCParseBadRequest;
    NSString *method = start[0];
    NSString *path = start[1];
    BOOL valid = NO;
    NSInteger declaredLength = MPCContentLength(lines, &valid);
    if (!valid || declaredLength > (NSInteger)kMPCBodyLimit) return MPCParseBadRequest;
    NSUInteger bodyStart = NSMaxRange(headerRange);
    NSUInteger bodyLength = declaredLength < 0 ? 0 : (NSUInteger)declaredLength;
    if (request.length < bodyStart + bodyLength) return MPCParseNeedMore;

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/health"]) return MPCParseHealth;
    if (![method isEqualToString:@"POST"] || ![path isEqualToString:@"/update"]) return MPCParseBadRequest;
    NSData *body = [request subdataWithRange:NSMakeRange(bodyStart, bodyLength)];
    NSDictionary *object = body.length ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil;
    if (![object isKindOfClass:NSDictionary.class] || !MPCParseMediaUpdate(object)) return MPCParseBadRequest;
    if (rawBody) *rawBody = object;
    return MPCParseUpdate;
}

@implementation MPCPhoneServer {
    int _listenSocket;
    dispatch_source_t _listener;
    dispatch_queue_t _acceptQueue;
    dispatch_queue_t _clientQueue;
    NSObject *_lock;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenSocket = -1;
        _acceptQueue = dispatch_queue_create("YTLiteMobileRPC.accept", DISPATCH_QUEUE_SERIAL);
        _clientQueue = dispatch_queue_create("YTLiteMobileRPC.http", DISPATCH_QUEUE_CONCURRENT);
        _lock = [NSObject new];
    }
    return self;
}

- (NSString *)baseURL {
    return [@"http://127.0.0.1:" stringByAppendingFormat:@"%u", kMPCPort];
}

- (void)acceptConnections {
    while (YES) {
        struct sockaddr_in peer = {0};
        socklen_t length = sizeof(peer);
        int client = accept(_listenSocket, (struct sockaddr *)&peer, &length);
        if (client < 0) return;
        if (peer.sin_family != AF_INET || peer.sin_addr.s_addr != htonl(INADDR_LOOPBACK)) {
            close(client);
            continue;
        }
        dispatch_async(_clientQueue, ^{ [self serveClient:client]; });
    }
}

- (void)sendStatus:(NSInteger)status body:(NSData *)body to:(int)client {
    NSString *reason = status == 200 ? @"OK" : status == 503 ? @"Service Unavailable" : @"Bad Request";
    NSString *head = [NSString stringWithFormat:@"HTTP/1.1 %ld %@\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: %lu\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
                      (long)status, reason, (unsigned long)body.length];
    NSMutableData *response = [NSMutableData dataWithData:[head dataUsingEncoding:NSASCIIStringEncoding]];
    [response appendData:body];
    const uint8_t *bytes = response.bytes;
    NSUInteger remaining = response.length;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (remaining > 0 && deadline.timeIntervalSinceNow > 0) {
        ssize_t count = send(client, bytes, remaining, MSG_NOSIGNAL);
        if (count > 0) {
            bytes += count;
            remaining -= (NSUInteger)count;
        } else if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
            usleep(2000);
        } else {
            break;
        }
    }
}

- (void)serveClient:(int)client {
    @autoreleasepool {
        struct timeval timeout = {2, 0};
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        NSMutableData *request = [NSMutableData data];
        BOOL complete = NO;
        while (!complete) {
            uint8_t buffer[4096];
            ssize_t count = recv(client, buffer, sizeof(buffer), 0);
            if (count <= 0) {
                close(client);
                return;
            }
            [request appendBytes:buffer length:(NSUInteger)count];
            if (request.length > kMPCHeaderLimit + kMPCBodyLimit) {
                [self sendStatus:400 body:MPCJSON(@{@"ok": @NO}) to:client];
                close(client);
                return;
            }
            NSDictionary *payload = nil;
            MPCParseKind kind = MPCParseRequest(request, &payload);
            if (kind == MPCParseNeedMore) continue;
            complete = YES;
            if (kind == MPCParseBadRequest) {
                [self sendStatus:400 body:MPCJSON(@{@"ok": @NO}) to:client];
            } else if (kind == MPCParseHealth) {
                __block NSDictionary *health = nil;
                dispatch_sync(dispatch_get_main_queue(), ^{
                    health = self.healthProvider ? self.healthProvider() : @{@"ok": @YES, @"rpc": @NO};
                });
                [self sendStatus:200 body:MPCJSON(health) to:client];
            } else if (kind == MPCParseUpdate) {
                MPCMediaUpdate *update = MPCParseMediaUpdate(payload);
                __block BOOL accepted = NO;
                dispatch_sync(dispatch_get_main_queue(), ^{
                    accepted = update != nil && self.updateSink != nil && self.updateSink(update);
                });
                [self sendStatus:accepted ? 200 : 503
                            body:MPCJSON(@{@"ok": @(accepted), @"rpc": @(accepted)}) to:client];
            }
        }
        close(client);
    }
}

- (BOOL)startWithError:(NSError *_Nullable *_Nullable)error {
    if (![NSThread isMainThread]) {
        __block BOOL started = NO;
        __block NSError *localError = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{ started = [self startWithError:&localError]; });
        if (error) *error = localError;
        return started;
    }
    @synchronized (_lock) {
        if (_listenSocket >= 0) return YES;
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) {
            if (error) *error = [NSError errorWithDomain:@"YouTubePlusMobileRPC" code:1 userInfo:@{NSLocalizedDescriptionKey: @"ループバックソケットを作成できません"}];
            return NO;
        }
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        struct sockaddr_in address = {0};
        address.sin_len = sizeof(address);
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.sin_port = htons(kMPCPort);
        if (bind(fd, (const struct sockaddr *)&address, sizeof(address)) != 0 || listen(fd, 16) != 0) {
            close(fd);
            if (error) *error = [NSError errorWithDomain:@"YouTubePlusMobileRPC" code:1 userInfo:@{NSLocalizedDescriptionKey: @"127.0.0.1:3000 で待ち受けできません"}];
            return NO;
        }
        _listenSocket = fd;
        _listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _acceptQueue);
        __weak MPCPhoneServer *weak = self;
        dispatch_source_set_event_handler(_listener, ^{ [weak acceptConnections]; });
        dispatch_source_set_cancel_handler(_listener, ^{ close(fd); });
        dispatch_resume(_listener);
        return YES;
    }
}

- (void)stop {
    dispatch_source_t listener = nil;
    @synchronized (_lock) {
        if (_listenSocket < 0) return;
        _listenSocket = -1;
        listener = _listener;
        _listener = nil;
    }
    if (listener) dispatch_source_cancel(listener);
}

@end
