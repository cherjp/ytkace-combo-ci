#import <Foundation/Foundation.h>
#import "MPCUpdateParser.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT const uint16_t kMPCPort;

typedef enum : NSUInteger {
    MPCParseNeedMore,
    MPCParseBadRequest,
    MPCParseHealth,
    MPCParseUpdate,
} MPCParseKind;

/// Pure HTTP/1.x request parser. Does not use sockets, dispatch or globals.
/// Returns MPCParseNeedMore until the headers and Content-Length bytes are complete.
FOUNDATION_EXPORT MPCParseKind MPCParseRequest(NSData *request, NSDictionary *_Nullable *_Nullable rawBody);

/// Returns YES only when the update was accepted by an active Discord session.
typedef BOOL (^MPCUpdateSink)(MPCMediaUpdate *update);
/// Returns the JSON object exposed by GET /health. Never include credentials here.
typedef NSDictionary<NSString *, id> * _Nullable (^MPCHealthProvider)(void);

/// Loopback-only HTTP endpoint (127.0.0.1:3000) compatible with YTPlus Discord RPC.
/// Network work never invokes the Discord SDK; sinks run on the main queue.
@interface MPCPhoneServer : NSObject
@property (nonatomic, copy, readonly) NSString *baseURL;
@property (nonatomic, copy, nullable) MPCUpdateSink updateSink;
@property (nonatomic, copy, nullable) MPCHealthProvider healthProvider;

- (BOOL)startWithError:(NSError *_Nullable *_Nullable)error;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
