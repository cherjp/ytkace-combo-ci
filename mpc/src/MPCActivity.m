#import "MPCActivity.h"
#import <math.h>

@implementation MPCActivity

@synthesize details = _details;
@synthesize state = _state;
@synthesize detailsURL = _detailsURL;
@synthesize stateURL = _stateURL;
@synthesize largeImage = _largeImage;
@synthesize largeUrl = _largeUrl;
@synthesize largeText = _largeText;
@synthesize smallImage = _smallImage;
@synthesize smallText = _smallText;
@synthesize startTimestamp = _startTimestamp;
@synthesize endTimestamp = _endTimestamp;
@synthesize buttons = _buttons;
@synthesize useListeningType = _useListeningType;
@synthesize activityType = _activityType;
@synthesize statusDisplayMode = _statusDisplayMode;
@synthesize activityName = _activityName;

@end

// Discord limits activity text fields to 128 UTF-8 bytes. Truncate without
// splitting multi-byte characters or grapheme clusters.
static NSString *MPCLimitBytes(NSString *text, NSUInteger limit) {
    if (text.length == 0) return text;
    if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= limit) return text;
    NSMutableString *out = [NSMutableString string];
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
                             options:NSStringEnumerationByComposedCharacterSequences
                          usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
        NSUInteger current = [out lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        NSUInteger addition = [substring lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (current + addition > limit) {
            *stop = YES;
            return;
        }
        [out appendString:substring];
    }];
    return out;
}

static BOOL MPCValidID(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSMutableCharacterSet *valid = [NSMutableCharacterSet alphanumericCharacterSet];
    [valid addCharactersInString:@"_-"];
    return [identifier rangeOfCharacterFromSet:[valid invertedSet]].location == NSNotFound;
}

static BOOL MPCSafeHTTPURL(NSString *value, NSUInteger maxBytes) {
    if (![value isKindOfClass:NSString.class] || value.length == 0) return NO;
    if ([value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > maxBytes) return NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c < 0x20) return NO;
    }
    NSURL *url = [NSURL URLWithString:value];
    if (!url) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return NO;
    return url.host.length > 0;
}

static NSString *MPCPercentEncodeQuery(NSString *value) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *MPCFormatClock(NSTimeInterval seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    long long total = (long long)floor(seconds);
    long long hours = total / 3600;
    long long minutes = (total % 3600) / 60;
    long long secs = total % 60;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%lld:%02lld:%02lld", hours, minutes, secs];
    }
    return [NSString stringWithFormat:@"%lld:%02lld", minutes, secs];
}

static NSString *MPCExpandTemplate(NSString *fmt, MPCMediaUpdate *update, NSString *channelURL) {
    if (![fmt isKindOfClass:NSString.class]) return @"";
    NSString *videoURL = MPCValidID(update.videoID) ? [@"https://youtu.be/" stringByAppendingString:update.videoID] : @"https://www.youtube.com";
    NSString *chURL = channelURL;
    if (chURL.length == 0 && update.channel.length > 0) {
        chURL = [@"https://www.youtube.com/results?search_query=" stringByAppendingString:MPCPercentEncodeQuery(update.channel)];
    }
    if (chURL.length == 0) chURL = @"https://www.youtube.com";

    NSTimeInterval total = isfinite(update.totalTime) ? update.totalTime : 0;
    NSTimeInterval cur = isfinite(update.currentTime) ? update.currentTime : 0;
    NSTimeInterval remaining = total > cur ? total - cur : 0;

    NSString *out = fmt;
    NSDictionary *pairs = @{
        @"{title}": update.title ?: @"",
        @"{channel}": update.channel ?: @"",
        @"{video_id}": update.videoID ?: @"",
        @"{video_url}": videoURL,
        @"{channel_url}": chURL,
        @"{current_time}": MPCFormatClock(cur),
        @"{total_time}": total > 0 ? MPCFormatClock(total) : @"--:--",
        @"{remaining_time}": total > 0 ? MPCFormatClock(remaining) : @"--:--",
        @"{time}": [NSString stringWithFormat:@"%@ / %@", MPCFormatClock(cur), total > 0 ? MPCFormatClock(total) : @"--:--"],
    };
    for (NSString *key in pairs) {
        out = [out stringByReplacingOccurrencesOfString:key withString:[pairs objectForKey:key]];
    }
    return out;
}

NSDictionary<NSString *, id> *MPCActivityConfigFromDefaults(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *details = [defaults objectForKey:@"mpcDetailsTemplate"] ?: @"{title}";
    NSString *state = [defaults objectForKey:@"mpcStateTemplate"] ?: @"{channel}";
    id seekObj = [defaults objectForKey:@"mpcSeekBarEnabled"];
    BOOL seek = seekObj ? [defaults boolForKey:@"mpcSeekBarEnabled"] : YES;

    id b1Obj = [defaults objectForKey:@"mpcButton1Enabled"];
    BOOL b1Enabled = b1Obj ? [defaults boolForKey:@"mpcButton1Enabled"] : YES;
    NSString *b1Label = [defaults objectForKey:@"mpcButton1Label"] ?: @"Watch on YouTube";
    NSString *b1URL = [defaults objectForKey:@"mpcButton1URL"] ?: @"{video_url}";

    id b2Obj = [defaults objectForKey:@"mpcButton2Enabled"];
    BOOL b2Enabled = b2Obj ? [defaults boolForKey:@"mpcButton2Enabled"] : NO;
    NSString *b2Label = [defaults objectForKey:@"mpcButton2Label"] ?: @"チャンネル";
    NSString *b2URL = [defaults objectForKey:@"mpcButton2URL"] ?: @"{channel_url}";
    NSString *actType = [defaults objectForKey:@"mpcActivityType"] ?: (seek ? @"listening" : @"watching");
    NSString *statusMode = [defaults objectForKey:@"mpcStatusDisplay"] ?: @"name";
    NSString *largeTextTemplate = [defaults objectForKey:@"mpcLargeTextTemplate"] ?: @"{title}";
    NSString *actName = [defaults objectForKey:@"mpcActivityName"] ?: @"YouTube Plus";

    return @{
        @"activityName": actName,
        @"detailsTemplate": details,
        @"stateTemplate": state,
        @"largeTextTemplate": largeTextTemplate,
        @"seekBar": @(seek),
        @"activityType": actType,
        @"statusDisplayMode": statusMode,
        @"buttons": @[
            @{@"enabled": @(b1Enabled), @"label": b1Label, @"url": b1URL},
            @{@"enabled": @(b2Enabled), @"label": b2Label, @"url": b2URL},
        ],
    };
}

MPCActivity *MPCActivityFromUpdateWithConfig(MPCMediaUpdate *update, int64_t nowMilliseconds, int64_t positionMilliseconds, NSDictionary<NSString *, id> *config, NSString *channelURL) {
    if (update.stopped) return nil;
    MPCActivity *activity = [MPCActivity new];
    BOOL useSeekBar = [[config objectForKey:@"seekBar"] boolValue];
    BOOL custom = (config != nil);

    NSString *details;
    NSString *state;
    if (custom) {
        NSString *title = update.title.length ? update.title : @"Unknown video";
        NSString *detFmt = [config objectForKey:@"detailsTemplate"];
        if (![detFmt isKindOfClass:NSString.class]) detFmt = @"{title}";
        details = MPCLimitBytes(MPCExpandTemplate(detFmt, update, channelURL), 128);
        if (details.length == 0) details = MPCLimitBytes(title, 128);
        details = [details stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (details.length == 0) details = @"Unknown video";

        NSString *stFmt = [config objectForKey:@"stateTemplate"];
        if (![stFmt isKindOfClass:NSString.class]) stFmt = @"{channel}";
        state = MPCLimitBytes(MPCExpandTemplate(stFmt, update, channelURL), 128);
        state = [state stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    } else {
        NSString *title = update.title.length ? update.title : @"Unknown video";
        details = MPCLimitBytes(title, 128);
        state = MPCLimitBytes(update.channel, 128);
    }

    activity.details = details.length < 2 ? [details stringByAppendingString:@" "] : details;
    activity.state = state.length >= 2 ? state : nil;

    activity.largeImage = update.thumbnailURL.length ? update.thumbnailURL : @"youtube_logo";
    if (custom && [config objectForKey:@"largeTextTemplate"] != nil) {
        NSString *ltFmt = [config objectForKey:@"largeTextTemplate"];
        NSString *lt = MPCLimitBytes(MPCExpandTemplate(ltFmt, update, channelURL), 128);
        lt = [lt stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        activity.largeText = lt.length > 0 ? lt : nil;
    } else {
        activity.largeText = activity.details;
    }
    activity.smallImage = update.playing ? @"play" : @"pause";
    activity.smallText = update.playing ? @"Playing" : @"Paused";
    activity.useListeningType = custom ? useSeekBar : NO;
    activity.activityType = 3; // default Watching
    activity.statusDisplayMode = @"name";
    if (custom) {
        NSString *t = [config objectForKey:@"activityType"];
        if (![t isKindOfClass:NSString.class]) t = @"";
        if ([t isEqualToString:@"playing"]) activity.activityType = 0;
        else if ([t isEqualToString:@"listening"]) activity.activityType = 2;
        else if ([t isEqualToString:@"watching"]) activity.activityType = 3;
        else activity.activityType = useSeekBar ? 2 : 3;

        NSString *sm = [config objectForKey:@"statusDisplayMode"];
        activity.statusDisplayMode = [sm isKindOfClass:NSString.class] ? sm : @"name";
        NSString *rawName = [config objectForKey:@"activityName"];
        NSString *an = [rawName isKindOfClass:NSString.class] ? MPCLimitBytes(rawName, 128) : @"";
        an = [an stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        activity.activityName = an.length > 0 ? an : @"YouTube Plus";
    } else {
        activity.activityName = @"YouTube Plus";
    }

    if (isfinite(update.totalTime) && update.totalTime > 0 &&
        isfinite((double)positionMilliseconds) &&
        (update.playing || useSeekBar)) {
        int64_t position = MAX((int64_t)0, MIN(positionMilliseconds, (int64_t)LLONG_MAX / 2));
        int64_t start = nowMilliseconds - position;
        double durationMs = fmin(update.totalTime * 1000.0, (double)LLONG_MAX / 4);
        int64_t end = start + (int64_t)durationMs;
        if (end > start) {
            activity.startTimestamp = @(start);
            activity.endTimestamp = @(end);
        }
    }

    NSArray *configButtons = custom ? [config objectForKey:@"buttons"] : nil;
    if ([configButtons isKindOfClass:NSArray.class]) {
        NSMutableArray *outButtons = [NSMutableArray array];
        for (NSDictionary *btn in configButtons) {
            if (![btn isKindOfClass:NSDictionary.class]) continue;
            if (![[btn objectForKey:@"enabled"] boolValue]) continue;
            NSString *labelFmt = [btn objectForKey:@"label"];
            NSString *label = MPCLimitBytes(MPCExpandTemplate(labelFmt, update, channelURL), 32);
            label = [label stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (label.length == 0) label = @"Watch on YouTube";
            NSString *urlFmt = [btn objectForKey:@"url"];
            NSString *urlStr = MPCExpandTemplate(urlFmt, update, channelURL);
            if (!MPCSafeHTTPURL(urlStr, 512)) continue;
            [outButtons addObject:@{@"label": label, @"url": urlStr}];
            if (outButtons.count >= 2) break; // Discord shows at most 2 buttons.
        }
        activity.buttons = outButtons;
    } else {
        NSString *identifier = update.videoID;
        if (MPCValidID(identifier)) {
            activity.buttons = @[@{@"label": @"Watch on YouTube", @"url": [@"https://youtu.be/" stringByAppendingString:identifier]}];
        } else {
            activity.buttons = @[];
        }
    }
    return activity;
}

MPCActivity *MPCActivityFromUpdate(MPCMediaUpdate *update, int64_t nowMilliseconds, int64_t positionMilliseconds) {
    return MPCActivityFromUpdateWithConfig(update, nowMilliseconds, positionMilliseconds, nil, nil);
}
