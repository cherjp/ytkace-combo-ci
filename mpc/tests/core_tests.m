#import <Foundation/Foundation.h>
#import "MPCActivity.h"
#import "MPCUpdateParser.h"

static int failures = 0;

static void check(BOOL condition, NSString *message) {
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    }
}

static NSDictionary *playing(void) {
    return @{
        @"state": @"playing",
        @"title": @"A test video",
        @"channel": @"Test channel",
        @"video_id": @"dQw4w9WgXcQ",
        @"thumbnail_url": @"https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg",
        @"current_time": @42.5,
        @"total_time": @213.0,
    };
}

int main(void) {
    @autoreleasepool {
        MPCMediaUpdate *update = MPCParseMediaUpdate(playing());
        check(update != nil, @"playing payload parses");
        check(!update.stopped && update.playing, @"playing state");
        check([update.title isEqualToString:@"A test video"], @"title");
        check([update.channel isEqualToString:@"Test channel"], @"channel");
        check([update.videoID isEqualToString:@"dQw4w9WgXcQ"], @"video id");
        check(update.currentTime == 42.5 && update.totalTime == 213.0, @"time values");

        MPCActivity *activity = MPCActivityFromUpdate(update, 100000, 42500);
        check([activity.details isEqualToString:@"A test video"], @"details");
        check([activity.state isEqualToString:@"Test channel"], @"state");
        check([activity.largeImage containsString:@"maxresdefault.jpg"], @"thumbnail");
        check([activity.smallImage isEqualToString:@"play"], @"playing icon");
        check([activity.smallText isEqualToString:@"Playing"], @"playing label");
        check(activity.startTimestamp.longLongValue == 57500, @"start timestamp in ms");
        check(activity.endTimestamp.longLongValue == 270500, @"end timestamp in ms");
        check(activity.buttons.count == 1, @"button present");
        check([[activity.buttons.firstObject objectForKey:@"url"] isEqualToString:@"https://youtu.be/dQw4w9WgXcQ"], @"button URL");

        NSMutableDictionary *pausedBody = [playing() mutableCopy];
        [pausedBody setObject:@"paused" forKey:@"state"];
        MPCMediaUpdate *paused = MPCParseMediaUpdate(pausedBody);
        check(paused != nil && !paused.playing && !paused.stopped, @"paused state");
        MPCActivity *pausedActivity = MPCActivityFromUpdate(paused, 100000, 42500);
        check([pausedActivity.smallImage isEqualToString:@"pause"], @"pause icon");
        check(pausedActivity.startTimestamp == nil && pausedActivity.endTimestamp == nil, @"paused has no timer");

        check(MPCParseMediaUpdate(@{@"state": @"stopped"}) != nil, @"stopped parses");
        check(MPCActivityFromUpdate(MPCParseMediaUpdate(@{@"state": @"stopped"}), 0, 0) == nil, @"stopped clears");
        check(MPCParseMediaUpdate(@{}) == nil, @"empty body is not stopped");
        check(MPCParseMediaUpdate(@{@"state": @"bogus"}) == nil, @"unknown state rejected");
        check(MPCParseMediaUpdate((NSDictionary *)@[]) == nil, @"non-dictionary rejected");

        NSMutableDictionary *odd = [playing() mutableCopy];
        [odd setObject:@17 forKey:@"title"];
        [odd setObject:@"x" forKey:@"channel"];
        [odd setObject:@"bad/id?x=1" forKey:@"video_id"];
        [odd setObject:@(YES) forKey:@"current_time"];
        [odd setObject:@0 forKey:@"total_time"];
        [odd setObject:@"" forKey:@"thumbnail_url"];
        MPCMediaUpdate *oddUpdate = MPCParseMediaUpdate(odd);
        check(oddUpdate.title.length == 0, @"non-string title becomes empty");
        check(oddUpdate.currentTime == 0, @"boolean time ignored");
        MPCActivity *oddActivity = MPCActivityFromUpdate(oddUpdate, 100000, 0);
        check([oddActivity.details isEqualToString:@"Unknown video"], @"missing title fallback");
        check(oddActivity.state == nil, @"one-character state omitted");
        check([oddActivity.largeImage isEqualToString:@"youtube_logo"], @"thumbnail fallback");
        check(oddActivity.buttons.count == 0, @"unsafe video id creates no button");
        check(oddActivity.startTimestamp == nil, @"zero duration has no timer");

        NSMutableDictionary *oneCharTitle = [playing() mutableCopy];
        [oneCharTitle setObject:@"x" forKey:@"title"];
        [oneCharTitle setObject:@(-1) forKey:@"total_time"];
        MPCMediaUpdate *oneUpdate = MPCParseMediaUpdate(oneCharTitle);
        MPCActivity *oneActivity = MPCActivityFromUpdate(oneUpdate, 100000, 0);
        check([oneActivity.details isEqualToString:@"x "], @"one-char title padded");
        check(oneActivity.startTimestamp == nil, @"negative duration has no timer");

        NSDictionary *cfg = @{
            @"detailsTemplate": @"再生中: {title} ({current_time} / {total_time})",
            @"stateTemplate": @"ch: {channel}",
            @"seekBar": @(YES),
            @"buttons": @[
                @{@"enabled": @(YES), @"label": @"動画を開く", @"url": @"{video_url}"},
                @{@"enabled": @(YES), @"label": @"チャンネル", @"url": @"{channel_url}"},
                @{@"enabled": @(YES), @"label": @"third", @"url": @"https://example.com/extra"},
            ],
        };
        MPCActivity *custom = MPCActivityFromUpdateWithConfig(update, 100000, 42500, cfg, @"https://www.youtube.com/channel/UCabc123");
        check([custom.details isEqualToString:@"再生中: A test video (0:42 / 3:33)"], @"custom details template");
        check([custom.state isEqualToString:@"ch: Test channel"], @"custom state template");
        check(custom.useListeningType, @"seekbar uses listening type");
        check(custom.activityType == 2, @"missing activityType falls back to listening when seekbar enabled");

        NSMutableDictionary *typeCfg = [NSMutableDictionary dictionaryWithDictionary:cfg];
        [typeCfg setObject:@"playing" forKey:@"activityType"];
        [typeCfg setObject:@"details" forKey:@"statusDisplayMode"];
        MPCActivity *playingAct = MPCActivityFromUpdateWithConfig(update, 100000, 42500, typeCfg, nil);
        check(playingAct.activityType == 0, @"playing activityType maps to 0");
        check([playingAct.statusDisplayMode isEqualToString:@"details"], @"statusDisplayMode preserved");
        check([playingAct.largeText isEqualToString:playingAct.details], @"default largeText stays equal to details");

        NSMutableDictionary *ltCfg = [NSMutableDictionary dictionaryWithDictionary:cfg];
        [ltCfg setObject:@"視聴中のチャンネル: {channel}" forKey:@"largeTextTemplate"];
        MPCActivity *ltAct = MPCActivityFromUpdateWithConfig(update, 100000, 42500, ltCfg, nil);
        check([ltAct.largeText isEqualToString:@"視聴中のチャンネル: Test channel"], @"custom largeText template");
        [ltCfg setObject:@"" forKey:@"largeTextTemplate"];
        MPCActivity *ltEmpty = MPCActivityFromUpdateWithConfig(update, 100000, 42500, ltCfg, nil);
        check(ltEmpty.largeText == nil || ltEmpty.largeText.length == 0, @"empty largeText template hides 3rd line");
        check([playingAct.activityName isEqualToString:@"YouTube Plus"], @"default activityName is YouTube Plus");
        [typeCfg setObject:@"Custom App Name" forKey:@"activityName"];
        MPCActivity *nameAct = MPCActivityFromUpdateWithConfig(update, 100000, 42500, typeCfg, nil);
        check([nameAct.activityName isEqualToString:@"Custom App Name"], @"custom activityName applied");
        check(custom.startTimestamp != nil && custom.endTimestamp != nil, @"seekbar timestamps set while playing");
        check(custom.buttons.count == 2, @"Discord buttons capped at 2");
        check([[custom.buttons.firstObject objectForKey:@"url"] isEqualToString:@"https://youtu.be/dQw4w9WgXcQ"], @"expanded {video_url} in button");

        MPCActivity *pausedSeek = MPCActivityFromUpdateWithConfig(paused, 100000, 42500, cfg, @"https://www.youtube.com/channel/UCabc123");
        check(pausedSeek.startTimestamp != nil && pausedSeek.endTimestamp != nil, @"seekbar keeps bar while paused");

        NSDictionary *btnCfg = @{
            @"detailsTemplate": @"{title}",
            @"stateTemplate": @"{channel}",
            @"seekBar": @(NO),
            @"buttons": @[
                @{@"enabled": @(YES), @"label": @"Site", @"url": @"https://example.com/path?a=1"},
                @{@"enabled": @(YES), @"label": @"Bad", @"url": @"javascript:alert(1)"},
                @{@"enabled": @(NO), @"label": @"Off", @"url": @"https://example.com/off"},
            ],
        };
        MPCActivity *btnAct = MPCActivityFromUpdateWithConfig(update, 100000, 42500, btnCfg, nil);
        check(!btnAct.useListeningType, @"non-seekbar keeps non-listening type");
        check(btnAct.buttons.count == 1, @"unsafe and disabled buttons skipped");
        check([[btnAct.buttons.firstObject objectForKey:@"label"] isEqualToString:@"Site"], @"custom button label");
    }
    if (failures) {
        fprintf(stderr, "%d test(s) failed\n", failures);
        return 1;
    }
    printf("All MPC core tests passed\n");
    return 0;
}
