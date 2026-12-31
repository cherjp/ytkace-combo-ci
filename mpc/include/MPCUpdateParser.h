#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A validated update from YTLite's existing local Discord RPC client.
/// `currentTime` and `totalTime` are in seconds, `stopped` carries no media.
@interface MPCMediaUpdate : NSObject {
@private
    BOOL _stopped;
    BOOL _playing;
    NSString *_title;
    NSString *_channel;
    NSString *_videoID;
    NSString *_thumbnailURL;
    NSTimeInterval _currentTime;
    NSTimeInterval _totalTime;
}
@property (nonatomic, assign, readonly) BOOL stopped;
@property (nonatomic, assign, readonly) BOOL playing;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *channel;
@property (nonatomic, copy, readonly) NSString *videoID;
@property (nonatomic, copy, readonly) NSString *thumbnailURL;
@property (nonatomic, assign, readonly) NSTimeInterval currentTime;
@property (nonatomic, assign, readonly) NSTimeInterval totalTime;

- (instancetype)initWithStopped:(BOOL)stopped
                        playing:(BOOL)playing
                          title:(NSString *)title
                        channel:(NSString *)channel
                        videoID:(NSString *)videoID
                   thumbnailURL:(NSString *)thumbnailURL
                    currentTime:(NSTimeInterval)currentTime
                      totalTime:(NSTimeInterval)totalTime NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

/// Parses the wire format understood by dayanch96/YTPlus-Discord-RPC:
/// POST /update with JSON fields state, title, channel, video_id, thumbnail_url,
/// current_time and total_time. An empty object is treated as stopped, as on PC.
FOUNDATION_EXPORT MPCMediaUpdate * _Nullable MPCParseMediaUpdate(NSDictionary<NSString *, id> *body);

NS_ASSUME_NONNULL_END
