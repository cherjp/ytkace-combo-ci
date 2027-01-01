#import <Foundation/Foundation.h>
#import "MPCUpdateParser.h"

NS_ASSUME_NONNULL_BEGIN

/// SDK-independent Activity values. `startTimestamp` and `endTimestamp`
/// are Unix epoch values. The Discord Social SDK expects milliseconds.
@interface MPCActivity : NSObject {
@private
    NSString *_details;
    NSString *_state;
    NSString *_detailsURL;
    NSString *_stateURL;
    NSString *_largeImage;
    NSString *_largeUrl;
    NSString *_largeText;
    NSString *_smallImage;
    NSString *_smallText;
    NSNumber *_startTimestamp;
    NSNumber *_endTimestamp;
    NSArray *_buttons;
    BOOL _useListeningType;
    NSInteger _activityType;
    NSString *_statusDisplayMode;
    NSString *_activityName;
}
@property (nonatomic, copy) NSString *details;
@property (nonatomic, copy) NSString *state;
@property (nonatomic, copy, nullable) NSString *detailsURL;
@property (nonatomic, copy, nullable) NSString *stateURL;
@property (nonatomic, copy) NSString *largeImage;
@property (nonatomic, copy, nullable) NSString *largeUrl;
@property (nonatomic, copy) NSString *largeText;
@property (nonatomic, copy) NSString *smallImage;
@property (nonatomic, copy) NSString *smallText;
@property (nonatomic, strong, nullable) NSNumber *startTimestamp;
@property (nonatomic, strong, nullable) NSNumber *endTimestamp;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *buttons;
/// YES renders the activity as Listening so Discord shows a seekbar.
@property (nonatomic, assign) BOOL useListeningType;
/// Discord ActivityType value: 0 = Playing, 2 = Listening, 3 = Watching.
@property (nonatomic, assign) NSInteger activityType;
/// Status line text choice: "name" (app name), "state", or "details".
@property (nonatomic, copy) NSString *statusDisplayMode;
/// Header / activity name (defaults to "YouTube Plus").
@property (nonatomic, copy) NSString *activityName;
@end

/// Builds the legacy default Watching activity (used by core tests / fallback).
FOUNDATION_EXPORT MPCActivity * _Nullable MPCActivityFromUpdate(MPCMediaUpdate *update, int64_t nowMilliseconds, int64_t positionMilliseconds);

/// Builds an Activity with custom templates, seekbar and button settings.
/// `config == nil` falls back to the legacy default behavior.
FOUNDATION_EXPORT MPCActivity * _Nullable MPCActivityFromUpdateWithConfig(
    MPCMediaUpdate *update,
    int64_t nowMilliseconds,
    int64_t positionMilliseconds,
    NSDictionary<NSString *, id> * _Nullable config,
    NSString * _Nullable channelURL);

/// Reads user settings from NSUserDefaults with current defaults:
/// Details `{title}`, State `{channel}`, seekBar YES, Button 1 enabled.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *MPCActivityConfigFromDefaults(void);

NS_ASSUME_NONNULL_END
