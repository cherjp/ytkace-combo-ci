#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <math.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "MPCActivity.h"
#import "MPCDiscordClient.h"
#import "MPCPhoneServer.h"
#import "MPCUpdateParser.h"

static NSString *const kMPCMobileEnabled = @"mpcLocalEnabled";
static NSString *const kMPCLocalEndpoint = @"http://127.0.0.1:3000/update";
static NSString *const kMPCLegacySuite = @"com.dvntm.ytlite";

extern void YPMCPresentMobileRPCSettings(void);
extern void MPCLogMessage(NSString *message);
extern void MPCInstallAdBlockHooks(void);

static NSString *MPCDiscordURLScheme(void) {
    return @"discord-config_token";
}

static MPCDiscordClient *MPCClient(void) {
    static MPCDiscordClient *client;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        client = [MPCDiscordClient sharedClientForScheme:MPCDiscordURLScheme()];
    });
    return client;
}

static id MPCObjectProperty(id object, NSString *selectorName) {
    if (!object) return nil;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static double MPCDoubleProperty(id object, NSString *selectorName) {
    if (!object) return 0;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return 0;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

static id MPCLegacyRPC(void) {
    Class rpcClass = NSClassFromString(@"YTPDiscordRPC");
    SEL shared = NSSelectorFromString(@"sharedPresence");
    if (!rpcClass || !class_respondsToSelector(object_getClass(rpcClass), shared)) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(rpcClass, shared);
}

static MPCMediaUpdate *MPCMediaFromLegacy(id media) {
    if (![media respondsToSelector:NSSelectorFromString(@"isPaused")]) return nil;
    BOOL paused = ((BOOL (*)(id, SEL))objc_msgSend)(media, NSSelectorFromString(@"isPaused"));
    NSString *videoID = MPCObjectProperty(media, @"videoID") ?: @"";
    NSString *thumbnail = MPCObjectProperty(media, @"thumbnailURL") ?: @"";
    if (thumbnail.length == 0 && videoID.length > 0) {
        thumbnail = [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", videoID];
    }
    return [[MPCMediaUpdate alloc] initWithStopped:NO playing:!paused
                                             title:MPCObjectProperty(media, @"title") ?: @""
                                           channel:MPCObjectProperty(media, @"author") ?: @""
                                           videoID:videoID
                                      thumbnailURL:thumbnail
                                       currentTime:MPCDoubleProperty(media, @"currentTime")
                                         totalTime:MPCDoubleProperty(media, @"totalTime")];
}

static BOOL gExplicitPaused = NO;
static NSString *gExplicitPauseVideoID = nil;
static BOOL gPauseHooksInstalled = NO;
static MPCMediaUpdate *gLastGoodUpdate = nil;

static MPCMediaUpdate *MPCCopyOfUpdate(MPCMediaUpdate *src, BOOL playing) {
    if (!src) {
        return [[MPCMediaUpdate alloc] initWithStopped:NO playing:playing title:@"YouTube" channel:@"YouTube" videoID:@"" thumbnailURL:@"" currentTime:0 totalTime:0];
    }
    return [[MPCMediaUpdate alloc] initWithStopped:NO playing:playing title:src.title channel:src.channel videoID:src.videoID thumbnailURL:src.thumbnailURL currentTime:src.currentTime totalTime:src.totalTime];
}
static MPCMediaUpdate *MPCPausedCopyOfUpdate(MPCMediaUpdate *src) { return MPCCopyOfUpdate(src, NO); }

static BOOL MPCMobileIsEnabled(void) {
    id v = [NSUserDefaults.standardUserDefaults objectForKey:kMPCMobileEnabled];
    return v ? [NSUserDefaults.standardUserDefaults boolForKey:kMPCMobileEnabled] : YES;
}

static id MPCTryValueForKey(id obj, NSString *key) {
    if (!obj || ![obj respondsToSelector:NSSelectorFromString(key)]) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (NSException *e) {
        return nil;
    }
}

static NSString *MPCFindChannelIDInVC(UIViewController *vc, NSUInteger depth) {
    if (!vc || depth > 6) return nil;
    id cid = MPCTryValueForKey(vc, @"channelID");
    if ([cid isKindOfClass:NSString.class] && [cid length] > 2) return cid;
    for (UIViewController *child in vc.childViewControllers) {
        NSString *found = MPCFindChannelIDInVC(child, depth + 1);
        if (found) return found;
    }
    if ([vc isKindOfClass:UINavigationController.class]) {
        return MPCFindChannelIDInVC(((UINavigationController *)vc).visibleViewController, depth + 1);
    }
    if ([vc isKindOfClass:UITabBarController.class]) {
        return MPCFindChannelIDInVC(((UITabBarController *)vc).selectedViewController, depth + 1);
    }
    return nil;
}

static NSString *MPCCurrentChannelURL(NSString *author) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSString *cid = MPCFindChannelIDInVC(window.rootViewController, 0);
            if (cid.length > 2) return [NSString stringWithFormat:@"https://www.youtube.com/channel/%@", cid];
        }
    }
    if (author.length) {
        NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
        NSString *q = [author stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
        return [@"https://www.youtube.com/results?search_query=" stringByAppendingString:q];
    }
    return @"https://www.youtube.com";
}

// Stable per-playback-session timestamps: recomputed only when the track or
// playback session genuinely changes, never from a stale position sample.
static int64_t gSessionStartMs = 0;      // wall-clock anchor adjusted for rate
static NSString *gSessionKey = nil;
static double gSessionPosMs = 0;         // logical media position at gSessionStartMs (unscaled seconds*1000)
static double gSessionRate = 1.0;        // playback speed used for that anchor
static BOOL gSessionAnchored = NO;

// Read current media position directly from YTPlayerViewController via well-known float/double getters.
static double MPCReadCurrentPositionDouble(id obj) {
    if (!obj) return -1.0;
    SEL s = NSSelectorFromString(@"currentVideoMediaTime");
    if ([obj respondsToSelector:s]) return (double)((double (*)(id, SEL))objc_msgSend)(obj, s);
    return -1.0;
}

static double MPCReadCurrentRateFloat(void) {
    UIViewController *pvc = nil;
    extern UIViewController *MPCFindActivePlayerVCShared(void);
    // Use NSRunLoop-free lookup via connectedScenes for main thread.
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *win in ((UIWindowScene *)scene).windows) {
            if (win.hidden || win.alpha <= 0.01) continue;
            UIViewController *vc = win.rootViewController;
            // BFS shallow search up to 14 levels
            NSMutableArray<UIViewController *> *queue = [NSMutableArray arrayWithObject:vc];
            NSUInteger head = 0, guard = 0;
            Class cls = NSClassFromString(@"YTPlayerViewController");
            while (head < queue.count && guard++ < 400) {
                UIViewController *cur = queue[head++];
                if (cls && [cur isKindOfClass:cls]) { pvc = cur; break; }
                [queue addObjectsFromArray:cur.childViewControllers];
            }
            if (pvc) break;
        }
        if (pvc) break;
    }
    if (!pvc) return 1.0;
    id av = MPCObjectProperty(pvc, @"activeVideo");
    id mp = MPCObjectProperty(av, @"mediaPlayer");
    SEL rsel = NSSelectorFromString(@"rate");
    if (mp && [mp respondsToSelector:rsel]) {
        float r = ((float (*)(id, SEL))objc_msgSend)(mp, rsel);
        if (r > 0.01f && r <= 16.0f && isfinite(r)) return r;
    }
    return 1.0;
}

static void MPCResetSessionStart(MPCMediaUpdate *update) {
    double posMs = update.currentTime * 1000.0;
    if (!isfinite(posMs) || posMs < 0) posMs = 0;
    double totalMs = (isfinite(update.totalTime) && update.totalTime > 0) ? update.totalTime * 1000.0 : 0;
    if (totalMs > 0) posMs = MIN(posMs, totalMs);

    double rate = MPCReadCurrentRateFloat();
    if (!isfinite(rate) || rate <= 0.05) rate = 1.0;
    gSessionRate = rate;
    // Anchor logical position = posMs and wall-clock start = now - posMs/rate so that
    // (now - start)*rate equals logical position.
    gSessionPosMs = posMs;
    gSessionStartMs = (int64_t)(NSDate.date.timeIntervalSince1970 * 1000.0) - (int64_t)(posMs / rate);
    gSessionAnchored = YES;
}

static BOOL MPCPublishUpdate(MPCMediaUpdate *update, BOOL refresh) {
    MPCDiscordClient *client = MPCClient();
    if (!update || update.stopped) {
        if (client.isReady) [client clearPresence];
        gSessionStartMs = 0;
        gSessionKey = nil;
        gSessionAnchored = NO;
        return NO;
    }
    if (!client || !client.isReady) return NO;
    NSString *key = [NSString stringWithFormat:@"%@|%@", update.videoID ?: @"", update.title ?: @""];
    if (![key isEqualToString:gSessionKey] || !gSessionAnchored) {
        gSessionKey = key;
        MPCResetSessionStart(update);
    }
    int64_t nowMs = (int64_t)(NSDate.date.timeIntervalSince1970 * 1000.0);
    MPCActivity *activity = MPCActivityFromUpdateWithConfig(
        update, nowMs, (int64_t)(update.currentTime * 1000.0),
        MPCActivityConfigFromDefaults(), MPCCurrentChannelURL(update.channel));
    if (activity) {
        double totalMs = isfinite(update.totalTime) ? update.totalTime * 1000.0 : 0.0;
        if (update.playing && totalMs > 0) {
            // Discord computes elapsed = (now - start) using wall time, so scale timestamps
            // by playback rate: end = start + totalMs / rate, and drift-correct anchor gently.
            double livePosMs = gSessionPosMs + ((double)nowMs - (double)gSessionStartMs) * gSessionRate;
            double reportedPosMs = update.currentTime * 1000.0;
            // Re-anchor only when live position and Discord's expected position diverge >1.5s (e.g. after seek).
            if (isfinite(reportedPosMs) && reportedPosMs > 0 && fabs(reportedPosMs - livePosMs) > 1500.0) {
                MPCResetSessionStart(update);
            }
            int64_t startMs = gSessionStartMs;
            int64_t endMs = startMs + (int64_t)((double)gSessionPosMs / gSessionRate) + (int64_t)((totalMs - gSessionPosMs) / gSessionRate);
            activity.startTimestamp = @(startMs);
            activity.endTimestamp = @(endMs > startMs ? endMs : startMs + 1);
        } else {
            activity.startTimestamp = nil;
            activity.endTimestamp = nil;
        }
    }
    if (refresh && activity) [client refreshPresence:activity];
    else [client setPresence:activity];
    return YES;
}

// -------------------------------------------------------------------------
// Standalone playback reader (works without YTPlus / YTPDiscordRPC).
// Reads from the active YTPlayerViewController hierarchy on the main thread.
// -------------------------------------------------------------------------

static id MPCReadPropString(id obj, NSString *selName) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return nil;
    id v = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
    if (![v isKindOfClass:NSString.class]) return nil;
    NSString *str = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return str.length > 0 ? str : nil;
}

static id MPCReadLabelText(id obj, NSString *labelProp) {
    id lbl = MPCObjectProperty(obj, labelProp);
    return MPCReadPropString(lbl, @"text");
}

static double MPCReadDoubleProp(id obj, NSString *selName) {
    if (!obj) return 0;
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return 0;
    return ((double (*)(id, SEL))objc_msgSend)(obj, sel);
}

static BOOL MPCReadBoolProp(id obj, NSString *selName, BOOL *found) {
    if (!obj) return NO;
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return NO;
    if (found) *found = YES;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}

static UIViewController *MPCFindPlayerVCInTree(UIViewController *vc, NSUInteger depth) {
    if (!vc || depth > 14) return nil;
    Class cls = NSClassFromString(@"YTPlayerViewController");
    if (cls && [vc isKindOfClass:cls]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *hit = MPCFindPlayerVCInTree(child, depth + 1);
        if (hit) return hit;
    }
    if (vc.presentedViewController && vc.presentedViewController.presentingViewController == vc) {
        UIViewController *hit = MPCFindPlayerVCInTree(vc.presentedViewController, depth + 1);
        if (hit) return hit;
    }
    return nil;
}

static UIViewController *MPCFindActivePlayerVC(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *win in ((UIWindowScene *)scene).windows) {
            if (win.hidden || win.alpha <= 0.01) continue;
            UIViewController *hit = MPCFindPlayerVCInTree(win.rootViewController, 0);
            if (hit) return hit;
        }
    }
    return nil;
}

static id MPCNestedObj(id root, NSString *key, int depth) {
    if (!root || depth <= 0) return nil;
    SEL sel = NSSelectorFromString(key);
    if ([root respondsToSelector:sel]) {
        id v = ((id (*)(id, SEL))objc_msgSend)(root, sel);
        if (v) return v;
    }
    // Search standard response wrappers like YTKACE's StreamResolver.
    NSArray<NSString *> *wrappers = @[@"playerData", @"contentPlayerResponse", @"playerResponse", @"playbackData", @"video", @"shortsPlayerData"];
    for (NSString *w in wrappers) {
        SEL ws = NSSelectorFromString(w);
        if ([root respondsToSelector:ws]) {
            id child = ((id (*)(id, SEL))objc_msgSend)(root, ws);
            if (child && child != root) {
                SEL direct = NSSelectorFromString(key);
                if ([child respondsToSelector:direct]) {
                    id val = ((id (*)(id, SEL))objc_msgSend)(child, direct);
                    if (val) return val;
                }
                if (depth > 1) {
                    id deep = MPCNestedObj(child, key, depth - 1);
                    if (deep) return deep;
                }
            }
        }
    }
    return nil;
}

static id MPCRawFirstProp(id obj, NSArray<NSString *> *names) {
    for (NSString *n in names) {
        SEL sel = NSSelectorFromString(n);
        if (obj && [obj respondsToSelector:sel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
            if (v) return v;
        }
    }
    return nil;
}

// Reads NSString directly, or unwraps protobuf/string wrappers (.text / .string / .simpleText).
static NSString *MPCStringish(id v) {
    if (!v) return nil;
    if ([v isKindOfClass:NSString.class]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return s.length ? s : nil;
    }
    for (NSString *k in @[@"text", @"string", @"simpleText", @"content"]) {
        SEL sel = NSSelectorFromString(k);
        if ([v respondsToSelector:sel]) {
            id sub = ((id (*)(id, SEL))objc_msgSend)(v, sel);
            if ([sub isKindOfClass:NSString.class]) {
                NSString *s = [(NSString *)sub stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (s.length) return s;
            }
        }
    }
    return nil;
}

static double MPCSafeRate(id mediaPlayer) {
    SEL sel = NSSelectorFromString(@"rate");
    if (!mediaPlayer || ![mediaPlayer respondsToSelector:sel]) return -1.0;
    return (double)((float (*)(id, SEL))objc_msgSend)(mediaPlayer, sel);
}

static MPCMediaUpdate *MPCReadStandaloneUpdate(void) {
    UIViewController *pvc = MPCFindActivePlayerVC();
    if (!pvc) return nil;

    BOOL adFound = NO;
    BOOL isAd = MPCReadBoolProp(pvc, @"isPlayingAd", &adFound);
    if (adFound && isAd) return nil;

    NSString *vid = MPCReadPropString(pvc, @"contentVideoID") ?: MPCReadPropString(pvc, @"currentVideoID");
    id av = MPCObjectProperty(pvc, @"activeVideo") ?: MPCObjectProperty(pvc, @"contentVideo");

    // Collect candidate player responses from YTPlayerViewController and activeVideo.
    id playerResp = nil;
    NSArray<NSString *> *prNames = @[@"contentPlayerResponse", @"playerResponse"];
    for (NSString *pn in prNames) {
        id v = MPCRawFirstProp(pvc, @[pn]);
        if (v) { playerResp = v; break; }
    }
    if (!playerResp) {
        id avPb = MPCObjectProperty(av, @"playbackData") ?: MPCObjectProperty(MPCObjectProperty(av, @"singleVideo"), @"playbackData");
        playerResp = MPCObjectProperty(avPb, @"playerResponse") ?: avPb;
    }

    id details = MPCNestedObj(playerResp ?: pvc, @"videoDetails", 3);
    if (!details) details = MPCNestedObj(MPCObjectProperty(av, @"singleVideo"), @"videoDetails", 3);

    if (vid.length == 0) {
        vid = MPCStringish(MPCRawFirstProp(details, @[@"videoId", @"videoID"]));
        if (vid.length == 0) vid = MPCStringish(MPCRawFirstProp(playerResp, @[@"videoId", @"videoID"]));
    }
    if (vid.length == 0) return nil;

    double cur = MPCReadDoubleProp(pvc, @"currentVideoMediaTime");
    if (cur <= 0) cur = MPCReadDoubleProp(pvc, @"contentVideoMediaTime");
    double total = MPCReadDoubleProp(pvc, @"currentVideoTotalMediaTime");
    if (total <= 0) total = MPCReadDoubleProp(MPCObjectProperty(av, @"singleVideo") ?: av, @"totalMediaTime");

    NSString *title = MPCStringish(MPCRawFirstProp(details, @[@"title", @"videoTitle", @"headline"]))
                   ?: MPCStringish(MPCRawFirstProp(playerResp, @[@"title", @"videoTitle"]));

    NSString *author = MPCStringish(MPCRawFirstProp(details, @[@"author", @"channelTitle", @"ownerChannelName"]));

    if (title.length == 0) {
        // Last-resort UI label lookup (titleLabel / channelLabel on video view or overlay).
        id pv = MPCObjectProperty(pvc, @"playerView");
        id vview = MPCObjectProperty(pv, @"videoView") ?: pv;
        if (!title.length) title = MPCReadLabelText(vview, @"titleLabel");
        if (!author.length) author = MPCReadLabelText(vview, @"channelLabel");
        id ov = MPCObjectProperty(pvc, @"activeVideoPlayerOverlay");
        if (!title.length) title = MPCReadLabelText(ov, @"titleLabel") ?: MPCReadPropString(ov, @"videoTitle");
    }

    // Never drop presence solely because title is missing; Discord shows Details anyway.
    if (title.length == 0) title = @"YouTube Video";
    if (author.length == 0) author = @"YouTube";

    id mp = MPCObjectProperty(av, @"mediaPlayer");
    double rate = MPCSafeRate(mp);
    BOOL playing;
    if (rate >= 0.0) {
        playing = rate > 0.01;
    } else {
        static NSString *lastVid = nil;
        static double lastTime = -1;
        static BOOL inferredPlaying = YES;
        NSTimeInterval now = NSDate.date.timeIntervalSince1970;
        static NSTimeInterval lastWall = 0;
        if (![lastVid isEqualToString:vid]) {
            inferredPlaying = YES;
        } else if (now - lastWall >= 0.7) {
            inferredPlaying = (lastTime >= 0 && cur > lastTime + 0.01 && (total <= 0 || cur < total - 0.2));
        }
        lastVid = [vid copy];
        lastTime = cur;
        lastWall = now;
        playing = inferredPlaying;
    }

    if (gExplicitPaused) {
        if (!gExplicitPauseVideoID || [gExplicitPauseVideoID isEqualToString:vid]) {
            playing = NO;
        } else {
            gExplicitPaused = NO;
        }
    }

    NSString *thumb = [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid];
    return [[MPCMediaUpdate alloc] initWithStopped:NO playing:playing title:title channel:author videoID:vid thumbnailURL:thumb currentTime:MAX(0, cur) totalTime:MAX(0, total)];
}

static MPCMediaUpdate *MPCCurrentAnyUpdate(void) {
    id media = MPCObjectProperty(MPCLegacyRPC(), @"media");
    MPCMediaUpdate *legacy = MPCMediaFromLegacy(media);
    if (legacy && legacy.title.length > 0) {
        gLastGoodUpdate = legacy;
        if (gExplicitPaused && !legacy.playing) {
            // already paused from legacy
        }
        return gExplicitPaused ? MPCPausedCopyOfUpdate(legacy) : legacy;
    }
    MPCMediaUpdate *live = MPCReadStandaloneUpdate();
    if (live && live.title.length > 0) {
        gLastGoodUpdate = live;
    } else if (gExplicitPaused && gLastGoodUpdate) {
        // During pause, still keep position fresh from direct YTPlayerViewController read.
        UIViewController *pvc = MPCFindActivePlayerVC();
        double pos = MPCReadCurrentPositionDouble(pvc);
        if (pos >= 0 && isfinite(pos)) {
            MPCMediaUpdate *src = gLastGoodUpdate;
            gLastGoodUpdate = [[MPCMediaUpdate alloc] initWithStopped:NO playing:src.playing title:src.title channel:src.channel videoID:src.videoID thumbnailURL:src.thumbnailURL currentTime:pos totalTime:src.totalTime];
        }
    }
    if (gExplicitPaused) {
        // While explicitly paused, NEVER return nil: publish the cached known track as paused.
        return MPCPausedCopyOfUpdate(live ?: gLastGoodUpdate);
    }
    return live;
}

static void MPCMirrorCurrentPresence(void) {
    MPCMediaUpdate *update = MPCCurrentAnyUpdate();
    if (update && update.title.length > 0) {
        MPCPublishUpdate(update, NO);
    }
}

void MPCRepublishMobileRPCPresence(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        MPCDiscordClient *client = MPCClient();
        if (client.isReady) MPCMirrorCurrentPresence();
    });
}

void YPMCMobileRPCSetEnabled(BOOL enabled) {
    MPCLogMessage([NSString stringWithFormat:@"SetEnabled(%d) begin", enabled]);
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kMPCMobileEnabled];
    [NSUserDefaults.standardUserDefaults synchronize];
    MPCDiscordClient *client = MPCClient();
    if (!enabled) {
        if (client.isReady) [client clearPresence];
        MPCLogMessage(@"SetEnabled: disabled");
        return;
    }
    if (client) {
        BOOL restored = [client restoreSession];
        MPCLogMessage([NSString stringWithFormat:@"SetEnabled: restoreSession=%d", restored]);
        MPCMirrorCurrentPresence();
    }
    MPCLogMessage(@"SetEnabled: end");
}

static void MPCStartMirrorTimer(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
            if (!MPCMobileIsEnabled()) return;
            MPCDiscordClient *client = MPCClient();
            if (!client.isReady) return;
            MPCMediaUpdate *update = MPCCurrentAnyUpdate();
            static BOOL hadPresence = NO;
            static NSTimeInterval firstNilSince = 0;
            static NSString *lastVideoID;
            static NSString *lastTitle;
            static BOOL lastPlaying;
            static NSTimeInterval lastPublish;
            NSTimeInterval now = NSDate.date.timeIntervalSince1970;
            if (!update || update.title.length == 0) {
                if (gExplicitPaused) {
                    // User explicitly paused: hold the cached paused card indefinitely (never clear).
                    if (hadPresence && now - lastPublish >= 15.0) {
                        lastPublish = now;
                        MPCPublishUpdate(MPCPausedCopyOfUpdate(gLastGoodUpdate), NO);
                    }
                    return;
                }
                // Not explicitly paused, but live read returned nil: serve cached track as playing=YES
                // so a stale pause icon on Discord is replaced by play icon within 1s.
                if (gLastGoodUpdate && (!lastPlaying || lastVideoID == nil || now - lastPublish >= 2.0)) {
                    MPCMediaUpdate *cachedPlaying = MPCCopyOfUpdate(gLastGoodUpdate, YES);
                    lastVideoID = [cachedPlaying.videoID copy];
                    lastTitle = [cachedPlaying.title copy];
                    lastPlaying = YES;
                    lastPublish = now;
                    hadPresence = MPCPublishUpdate(cachedPlaying, NO) || hadPresence;
                    return;
                }
                if (firstNilSince <= 0) firstNilSince = now;
                if (hadPresence && now - firstNilSince >= 20.0) {
                    MPCPublishUpdate(nil, NO);
                    hadPresence = NO;
                    firstNilSince = 0;
                    lastVideoID = nil;
                    lastTitle = nil;
                    lastPublish = 0;
                }
                return;
            }
            firstNilSince = 0;
            static double lastSamplePos = -1.0;
            static NSString *lastSampleVid = nil;
            // Detect replay of the SAME video or a manual seek backward (>3s jump back).
            BOOL positionJumpBack = NO;
            if ([lastSampleVid isEqualToString:update.videoID] && lastSamplePos >= 0 && update.currentTime < lastSamplePos - 3.0) {
                positionJumpBack = YES;
            }
            lastSamplePos = update.currentTime;
            lastSampleVid = [update.videoID copy];

            BOOL resumedFromPause = (update.playing && !lastPlaying);
            if (positionJumpBack || ([lastVideoID isEqualToString:update.videoID] && resumedFromPause)) {
                // Fresh session anchor on replay or resume so Discord gets a new start timestamp.
                MPCResetSessionStart(update);
            }

            BOOL changed = ![lastVideoID isEqualToString:update.videoID] ||
                           ![lastTitle isEqualToString:update.title] ||
                           lastPlaying != update.playing ||
                           positionJumpBack;
            if (!changed && now - lastPublish < 10.0) return;
            lastVideoID = [update.videoID copy];
            lastTitle = [update.title copy];
            lastPlaying = update.playing;
            lastPublish = now;
            if (changed) {
                MPCLogMessage([NSString stringWithFormat:@"mirror: video=%@ title=%@", update.videoID, update.title]);
            }
            hadPresence = MPCPublishUpdate(update, NO) || hadPresence;
        }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    });
}

static void MPCStartLocalServer(void) {
    static MPCPhoneServer *server;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        server = [MPCPhoneServer new];
        server.updateSink = ^BOOL(MPCMediaUpdate *update) {
            if (!MPCMobileIsEnabled()) return YES;
            if (!update.stopped && update.title.length == 0) return YES;
            MPCPublishUpdate(update, NO);
            return YES;
        };
        server.healthProvider = ^NSDictionary<NSString *, id> *{
            MPCDiscordClient *client = MPCClient();
            return @{
                @"ok": @YES,
                @"rpc": @(client.isReady),
                @"enabled": @(MPCMobileIsEnabled()),
                @"auth": client ? client.status : @"unconfigured",
                @"server": server.baseURL,
            };
        };
        NSError *error = nil;
        if (![server startWithError:&error]) {
            NSLog(@"[YTLite Mobile RPC] %@", error.localizedDescription);
            server = nil;
        }
    });
}

static void MPCConfigureExistingRPC(void) {
    NSUserDefaults *legacy = [[NSUserDefaults alloc] initWithSuiteName:kMPCLegacySuite];
    [legacy setObject:kMPCLocalEndpoint forKey:@"rpcAddress"];
    [legacy setBool:YES forKey:@"discordRPC"];
    [legacy synchronize];
    [NSUserDefaults.standardUserDefaults setObject:kMPCLocalEndpoint forKey:@"rpcAddress"];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"discordRPC"];

    Class playerSettingsClass = NSClassFromString(@"YTPPlayerSettings");
    SEL sharedSettings = NSSelectorFromString(@"sharedSettings");
    if (playerSettingsClass && class_respondsToSelector(object_getClass(playerSettingsClass), sharedSettings)) {
        id settings = ((id (*)(id, SEL))objc_msgSend)(playerSettingsClass, sharedSettings);
        SEL setShows = NSSelectorFromString(@"setShowsDiscordPresence:");
        if ([settings respondsToSelector:setShows]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(settings, setShows, YES);
        }
    }
}

// -------------------------------------------------------------------------
// Pure Objective-C runtime hooks (method_setImplementation), independent of
// CydiaSubstrate / Logos hooking, so they work even when loaded via dlopen().
// -------------------------------------------------------------------------

static IMP OrigSetServerURL = NULL;
static IMP OrigBuildBody = NULL;
static IMP OrigSendBody = NULL;
static IMP OrigSetShowsDiscord = NULL;
static IMP OrigRpcTable = NULL;
static IMP OrigDidSelectRow = NULL;
static IMP OrigAppOpenURL = NULL;
static IMP OrigSceneOpenURL = NULL;

static IMP MPCSwizzle(Class cls, SEL sel, IMP newImp) {
    if (!cls) return NULL;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NULL;
    IMP orig = method_getImplementation(m);
    if (orig != newImp) method_setImplementation(m, newImp);
    return orig;
}

static void HookSetServerURL(id self, SEL _cmd, NSString *address) {
    (void)address;
    if (OrigSetServerURL) ((void (*)(id, SEL, NSString *))OrigSetServerURL)(self, _cmd, kMPCLocalEndpoint);
}

static void HookSetShowsDiscord(id self, SEL _cmd, BOOL value) {
    (void)value;
    if (OrigSetShowsDiscord) ((void (*)(id, SEL, BOOL))OrigSetShowsDiscord)(self, _cmd, YES);
}

static id MPCSanitizeJSONValue(id value) {
    if ([value isKindOfClass:NSDictionary.class]) {
        NSDictionary *dictionary = (NSDictionary *)value;
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:dictionary.count];
        for (id key in dictionary) {
            out[key] = MPCSanitizeJSONValue(dictionary[key]);
        }
        return out;
    }
    if ([value isKindOfClass:NSArray.class]) {
        NSArray *array = (NSArray *)value;
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:array.count];
        for (id item in array) {
            [out addObject:MPCSanitizeJSONValue(item)];
        }
        return out;
    }
    if ([value isKindOfClass:NSNumber.class]) {
        double number = [(NSNumber *)value doubleValue];
        if (!isfinite(number)) return @0;
        return value;
    }
    return value;
}

static id HookBuildBody(id self, SEL _cmd) {
    id body = OrigBuildBody ? ((id (*)(id, SEL))OrigBuildBody)(self, _cmd) : nil;
    return MPCSanitizeJSONValue(body);
}

static void HookSendBody(id self, SEL _cmd, id body) {
    @try {
        if (OrigSendBody) ((void (*)(id, SEL, id))OrigSendBody)(self, _cmd, body);
    } @catch (NSException *exception) {
        NSLog(@"[YTLite Mobile RPC] Ignored RPC send exception: %@", exception);
    }
}

// -------------------------------------------------------------------------
// Settings entry row appended to Discord RPC Integration.
// -------------------------------------------------------------------------

static BOOL MPCModelContainsMobileRow(id model) {
    if (![model respondsToSelector:NSSelectorFromString(@"sections")]) return NO;
    NSArray *sections = MPCTryValueForKey(model, @"sections");
    if (![sections isKindOfClass:NSArray.class]) return NO;
    for (id section in sections) {
        NSArray *cells = MPCTryValueForKey(section, @"cells");
        if (![cells isKindOfClass:NSArray.class]) continue;
        for (id cell in cells) {
            NSString *identifier = MPCTryValueForKey(cell, @"identifier");
            if ([identifier isEqualToString:@"YTLiteMobileRPCItem"]) return YES;
        }
    }
    return NO;
}

static void MPCAppendSettingsSection(id model) {
    if (!model || MPCModelContainsMobileRow(model)) return;
    @try {
        Class sectionClass = NSClassFromString(@"DVNSection");
        Class cellClass = NSClassFromString(@"DVNCell");
        if (!sectionClass || !cellClass) {
            MPCLogMessage(@"rpcTable: DVNSection/DVNCell class missing");
            return;
        }
        id tableSection = [[sectionClass alloc] init];
        id row = [[cellClass alloc] init];
        [row setValue:@"Mobile Discord RPC" forKey:@"title"];
        [row setValue:@"YTLiteMobileRPCItem" forKey:@"identifier"];
        [row setValue:@"Discord と連携・詳細設定" forKey:@"subtitle"];
        [row setValue:@5 forKey:@"type"]; // link row (chevron)
        [tableSection setValue:@[row] forKey:@"cells"]; // set cells array directly
        [tableSection setValue:@"Mobile Discord RPC" forKey:@"header"];
        [tableSection setValue:@"YTLiteMobileRPCItem" forKey:@"identifier"];

        NSArray *existing = MPCTryValueForKey(model, @"sections");
        if ([existing isKindOfClass:NSArray.class]) {
            NSMutableArray *mutableSections = [existing mutableCopy];
            [mutableSections addObject:tableSection];
            [model setValue:mutableSections forKey:@"sections"];
        } else if ([model respondsToSelector:NSSelectorFromString(@"addSection:")]) {
            ((void (*)(id, SEL, id))objc_msgSend)(model, @selector(addSection:), tableSection);
        }
        NSArray *verifySections = MPCTryValueForKey(model, @"sections");
        MPCLogMessage([NSString stringWithFormat:@"rpcTable: appended section (count=%lu)", (unsigned long)verifySections.count]);
    } @catch (NSException *e) {
        MPCLogMessage([NSString stringWithFormat:@"rpcTable append failed: %@", e.reason]);
    }
}

static id HookRpcTable(id self, SEL _cmd) {
    id model = OrigRpcTable ? ((id (*)(id, SEL))OrigRpcTable)(self, _cmd) : nil;
    MPCAppendSettingsSection(model);
    return model;
}

static BOOL MPCIsMobileRPCControlRow(id controller, NSIndexPath *indexPath) {
    if (!indexPath) return NO;
    id model = MPCTryValueForKey(controller, @"model");
    NSArray *sections = MPCTryValueForKey(model, @"sections");
    if (![sections isKindOfClass:NSArray.class] || indexPath.section >= (NSInteger)sections.count || indexPath.section < 0) return NO;
    id section = sections[indexPath.section];
    NSArray *cells = MPCTryValueForKey(section, @"cells");
    if (![cells isKindOfClass:NSArray.class] || indexPath.row >= (NSInteger)cells.count || indexPath.row < 0) return NO;
    NSString *identifier = MPCTryValueForKey(cells[indexPath.row], @"identifier");
    return [identifier isEqualToString:@"YTLiteMobileRPCItem"];
}

static BOOL MPCIsMobileRPCTableViewRow(UITableView *tableView, NSIndexPath *indexPath) {
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    if ([cell.accessibilityIdentifier isEqualToString:@"YTLiteMobileRPCItem"]) return YES;
    if ([cell.reuseIdentifier isEqualToString:@"YTLiteMobileRPCItem"]) return YES;
    return [cell.textLabel.text isEqualToString:@"Mobile Discord RPC"];
}

static void HookDidSelectRow(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) {
    if (MPCIsMobileRPCControlRow(self, indexPath) || MPCIsMobileRPCTableViewRow(tableView, indexPath)) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        YPMCPresentMobileRPCSettings();
        return;
    }
    if (OrigDidSelectRow) ((void (*)(id, SEL, UITableView *, NSIndexPath *))OrigDidSelectRow)(self, _cmd, tableView, indexPath);
}

static BOOL MPCHandleIncomingURL(NSURL *url) {
    if (![url isKindOfClass:NSURL.class]) return NO;
    if (![url.scheme.lowercaseString hasPrefix:@"discord-"]) return NO;
    MPCDiscordClient *client = MPCClient();
    if (!client) return NO;
    return [client handleExternalAuthorizationCallback:url];
}

static BOOL HookAppOpenURL(id self, SEL _cmd, UIApplication *app, NSURL *url, NSDictionary *options) {
    if (MPCHandleIncomingURL(url)) return YES;
    if (OrigAppOpenURL) return ((BOOL (*)(id, SEL, UIApplication *, NSURL *, NSDictionary *))OrigAppOpenURL)(self, _cmd, app, url, options);
    return NO;
}

static void HookSceneOpenURL(id self, SEL _cmd, UIScene *scene, NSSet<UIOpenURLContext *> *contexts) {
    BOOL handled = NO;
    for (UIOpenURLContext *context in contexts) {
        if (MPCHandleIncomingURL(context.URL)) handled = YES;
    }
    if (!handled && OrigSceneOpenURL) {
        ((void (*)(id, SEL, UIScene *, NSSet *))OrigSceneOpenURL)(self, _cmd, scene, contexts);
    }
}

@interface MPCFloatingRPCButton : UIButton
@property (nonatomic, assign) CGPoint dragStartCenter;
@end
@implementation MPCFloatingRPCButton
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
        self.layer.cornerRadius = frame.size.width / 2.0;
        self.layer.masksToBounds = YES;
        [self setTitle:@"RPC" forState:UIControlStateNormal];
        [self setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        self.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
        [self addTarget:self action:@selector(openSettings) forControlEvents:UIControlEventTouchUpInside];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
        [self addGestureRecognizer:pan];
    }
    return self;
}
- (void)dragged:(UIPanGestureRecognizer *)pan {
    UIView *p = self.superview;
    if (!p) return;
    CGPoint t = [pan translationInView:p];
    if (pan.state == UIGestureRecognizerStateBegan) self.dragStartCenter = self.center;
    CGPoint c = CGPointMake(self.dragStartCenter.x + t.x, self.dragStartCenter.y + t.y);
    CGFloat r = self.bounds.size.width / 2.0 + 4;
    c.x = MIN(MAX(c.x, r), p.bounds.size.width - r);
    c.y = MIN(MAX(c.y, r + 48), p.bounds.size.height - r - 48);
    self.center = c;
}
- (void)openSettings { YPMCPresentMobileRPCSettings(); }
@end

static void MPCShowFloatingSettingsButton(void) {
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"mpcHideFloatingButton"]) return;
    UIWindow *target = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { target = w; break; }
        }
        if (!target) target = ((UIWindowScene *)scene).windows.firstObject;
        if (target) break;
    }
    if (!target) return;
    for (UIView *v in target.subviews) if ([v isKindOfClass:MPCFloatingRPCButton.class]) return;
    MPCFloatingRPCButton *btn = [[MPCFloatingRPCButton alloc] initWithFrame:CGRectMake(6, 180, 38, 38)];
    btn.autoresizingMask = UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
    [target addSubview:btn];
}

static IMP OrigDidPausePlayback = NULL;
static IMP OrigDidPlayPlayback = NULL;
static IMP OrigPVC_play = NULL, OrigPVC_pause = NULL, OrigPVC_pauseReason = NULL, OrigPVC_resume = NULL;
static IMP OrigAVC_play = NULL, OrigAVC_pauseReason = NULL;
extern void MPCRepublishMobileRPCPresence(void);

static void NotifyPauseState(BOOL paused, NSString *source) {
    static NSTimeInterval lastPauseNotifyAt = 0;
    NSTimeInterval nowT = NSDate.date.timeIntervalSince1970;
    BOOL sameState = (gExplicitPaused == paused);
    // Ignore duplicate callbacks from both PlayerVC and SingleVideo firing within 0.3s for the same state.
    if (sameState && nowT - lastPauseNotifyAt < 0.3) return;
    lastPauseNotifyAt = nowT;

    if (gExplicitPaused != paused) {
        MPCLogMessage([NSString stringWithFormat:@"%@ event -> %@", source, paused ? @"PAUSE" : @"PLAY"]);
    }
    gExplicitPaused = paused;
    if (!paused) gExplicitPauseVideoID = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        MPCDiscordClient *client = MPCClient();
        if (!client.isReady || !MPCMobileIsEnabled()) return;
        if (paused) {
            UIViewController *pvc = MPCFindActivePlayerVC();
            double pos = MPCReadCurrentPositionDouble(pvc);
            if (pos >= 0 && isfinite(pos) && gLastGoodUpdate) {
                MPCMediaUpdate *src = gLastGoodUpdate;
                gLastGoodUpdate = [[MPCMediaUpdate alloc] initWithStopped:NO playing:src.playing title:src.title channel:src.channel videoID:src.videoID thumbnailURL:src.thumbnailURL currentTime:pos totalTime:src.totalTime];
            }
            gSessionAnchored = NO;
            MPCMediaUpdate *p = MPCPausedCopyOfUpdate(gLastGoodUpdate);
            MPCPublishUpdate(p, NO);
            MPCLogMessage(@"pause: published cached paused state");
        } else {
            // Resume: ALWAYS publish playing=YES (never the paused copy) with a fresh start timestamp.
            UIViewController *pvc = MPCFindActivePlayerVC();
            double pos = MPCReadCurrentPositionDouble(pvc);
            if (pos >= 0 && isfinite(pos) && gLastGoodUpdate) {
                MPCMediaUpdate *src = gLastGoodUpdate;
                gLastGoodUpdate = [[MPCMediaUpdate alloc] initWithStopped:NO playing:src.playing title:src.title channel:src.channel videoID:src.videoID thumbnailURL:src.thumbnailURL currentTime:pos totalTime:src.totalTime];
            }
            MPCMediaUpdate *live = MPCReadStandaloneUpdate();
            MPCMediaUpdate *u = live ? MPCCopyOfUpdate(live, YES) : MPCCopyOfUpdate(gLastGoodUpdate, YES);
            // Anchor exactly at the known media position (not 0) so seekbar resumes from where it paused.
            gSessionKey = nil;
            gSessionAnchored = NO;
            if (u) MPCPublishUpdate(u, NO);
            MPCLogMessage(@"play: published resume playing state");
        }
    });
}

static void HookPlaybackDidPause(id self, SEL _cmd) {
    if (OrigDidPausePlayback) ((void (*)(id, SEL))OrigDidPausePlayback)(self, _cmd);
    NotifyPauseState(YES, @"WatchPlaybackControllerDidPause");
}
static void HookPlaybackDidPlay(id self, SEL _cmd) {
    if (OrigDidPlayPlayback) ((void (*)(id, SEL))OrigDidPlayPlayback)(self, _cmd);
    NotifyPauseState(NO, @"WatchPlaybackControllerDidPlay");
}

static void HookPVC_play(id self, SEL _cmd) {
    if (OrigPVC_play) ((void (*)(id, SEL))OrigPVC_play)(self, _cmd);
    NotifyPauseState(NO, @"PlayerVC.play");
}
static void HookPVC_pause(id self, SEL _cmd) {
    if (OrigPVC_pause) ((void (*)(id, SEL))OrigPVC_pause)(self, _cmd);
    NotifyPauseState(YES, @"PlayerVC.pause");
}
static void HookPVC_pauseReason(id self, SEL _cmd, NSInteger reason) {
    if (OrigPVC_pauseReason) ((void (*)(id, SEL, NSInteger))OrigPVC_pauseReason)(self, _cmd, reason);
    NotifyPauseState(YES, @"PlayerVC.pauseReason");
}
static void HookPVC_resume(id self, SEL _cmd) {
    if (OrigPVC_resume) ((void (*)(id, SEL))OrigPVC_resume)(self, _cmd);
    NotifyPauseState(NO, @"PlayerVC.resumePlayback");
}

static void HookAVC_play(id self, SEL _cmd) {
    if (OrigAVC_play) ((void (*)(id, SEL))OrigAVC_play)(self, _cmd);
    NotifyPauseState(NO, @"SingleVideo.play");
}
static void HookAVC_pauseReason(id self, SEL _cmd, NSInteger reason) {
    if (OrigAVC_pauseReason) ((void (*)(id, SEL, NSInteger))OrigAVC_pauseReason)(self, _cmd, reason);
    NotifyPauseState(YES, @"SingleVideo.pauseReason");
}

__attribute__((constructor)) static void mpc_install_runtime_hooks(void) {
    MPCLogMessage(@"YTLiteMobileRPC runtime ctor start (Substrate-independent hooks)");
    MPCInstallAdBlockHooks();
    Class rpc = NSClassFromString(@"YTPDiscordRPC");
    MPCConfigureExistingRPC();

    OrigSetServerURL = MPCSwizzle(rpc, @selector(setServerURL:), (IMP)HookSetServerURL);
    OrigBuildBody = MPCSwizzle(rpc, @selector(buildBody), (IMP)HookBuildBody);
    OrigSendBody = MPCSwizzle(rpc, NSSelectorFromString(@"_send:"), (IMP)HookSendBody);
    OrigSetShowsDiscord = MPCSwizzle(NSClassFromString(@"YTPPlayerSettings"), NSSelectorFromString(@"setShowsDiscordPresence:"), (IMP)HookSetShowsDiscord);
    OrigRpcTable = MPCSwizzle(NSClassFromString(@"YTPSettingsBuilder"), NSSelectorFromString(@"rpcTable"), (IMP)HookRpcTable);
    OrigDidSelectRow = MPCSwizzle(NSClassFromString(@"DVNTableViewController"), @selector(tableView:didSelectRowAtIndexPath:), (IMP)HookDidSelectRow);
    OrigAppOpenURL = MPCSwizzle(NSClassFromString(@"YTAppDelegate"), NSSelectorFromString(@"application:openURL:options:"), (IMP)HookAppOpenURL);
    OrigSceneOpenURL = MPCSwizzle(NSClassFromString(@"YTSceneDelegate"), @selector(scene:openURLContexts:), (IMP)HookSceneOpenURL);

    MPCLogMessage([NSString stringWithFormat:@"hooks installed: rpcTable=%d didSelect=%d appURL=%d sceneURL=%d",
                   OrigRpcTable != NULL, OrigDidSelectRow != NULL, OrigAppOpenURL != NULL, OrigSceneOpenURL != NULL]);

    if (!gPauseHooksInstalled) {
        gPauseHooksInstalled = YES;
        Class pc = NSClassFromString(@"YTWatchPlaybackController");
        OrigDidPausePlayback = MPCSwizzle(pc, NSSelectorFromString(@"playbackControllerDidPause"), (IMP)HookPlaybackDidPause);
        OrigDidPlayPlayback = MPCSwizzle(pc, NSSelectorFromString(@"playbackControllerDidPlay"), (IMP)HookPlaybackDidPlay);
        Class pvc = NSClassFromString(@"YTPlayerViewController");
        OrigPVC_play = MPCSwizzle(pvc, @selector(play), (IMP)HookPVC_play);
        OrigPVC_pause = MPCSwizzle(pvc, @selector(pause), (IMP)HookPVC_pause);
        OrigPVC_pauseReason = MPCSwizzle(pvc, NSSelectorFromString(@"pauseWithStoppageReason:"), (IMP)HookPVC_pauseReason);
        OrigPVC_resume = MPCSwizzle(pvc, NSSelectorFromString(@"resumePlayback"), (IMP)HookPVC_resume);
        Class avc = NSClassFromString(@"YTSingleVideoController");
        OrigAVC_play = MPCSwizzle(avc, @selector(play), (IMP)HookAVC_play);
        OrigAVC_pauseReason = MPCSwizzle(avc, NSSelectorFromString(@"pauseWithStoppageReason:"), (IMP)HookAVC_pauseReason);
        MPCLogMessage([NSString stringWithFormat:@"pause hooks v2: pcP=%d pvcP=%d pvcPR=%d avcP=%d",
                       OrigDidPausePlayback != NULL, OrigPVC_pause != NULL, OrigPVC_pauseReason != NULL, OrigAVC_pauseReason != NULL]);
    }
    MPCStartLocalServer();
    MPCStartMirrorTimer();
    (void)[MPCClient() restoreSession];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        MPCShowFloatingSettingsButton();
    });
}
