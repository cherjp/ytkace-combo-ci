#import "MPCDiscordClient.h"
#import <Security/Security.h>
#import <UIKit/UIKit.h>

// discordpp implementation must live in exactly one translation unit.
#define DISCORDPP_IMPLEMENTATION
#import <discord_partner_sdk/discordpp.h>

#include <memory>
#include <string>

static NSString *MPCStd(const std::string &value) {
    return [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding] ?: @"";
}

static std::string MPCC(NSString *value) {
    return value.length ? std::string([value UTF8String]) : std::string();
}

static NSError *MPCFailure(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"YouTubePlusMobileRPC" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSString *MPCResultError(const std::string &error, NSString *fallback) {
    NSString *message = MPCStd(error);
    return message.length ? message : fallback;
}

static void MPCOnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block(); else dispatch_async(dispatch_get_main_queue(), block);
}

// Lightweight on-device diagnostic log. Kept in NSUserDefaults and shown at the
// bottom of the Mobile Discord RPC settings screen so freezes can be diagnosed
// without a Console.
extern "C" void MPCLogMessage(NSString *message) {
    NSLog(@"[YouTubePlus RPC] %@", message);
    static NSDateFormatter *formatter;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [formatter stringFromDate:[NSDate date]], message];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *existing = [defaults stringForKey:@"mpcDebugLog"] ?: @"";
    NSString *updated = [existing stringByAppendingString:line];
    NSArray<NSString *> *lines = [updated componentsSeparatedByString:@"\n"];
    if (lines.count > 40) {
        updated = [[lines subarrayWithRange:NSMakeRange(lines.count - 40, 40)] componentsJoinedByString:@"\n"];
    }
    [defaults setObject:updated forKey:@"mpcDebugLog"];
}

static NSString *MPCStatusName(discordpp::Client::Status status) {
    switch (status) {
        case discordpp::Client::Status::Disconnected: return @"disconnected";
        case discordpp::Client::Status::Connecting: return @"connecting";
        case discordpp::Client::Status::Connected: return @"connected";
        case discordpp::Client::Status::Ready: return @"ready";
        case discordpp::Client::Status::Reconnecting: return @"reconnecting";
        case discordpp::Client::Status::Disconnecting: return @"disconnecting";
        case discordpp::Client::Status::HttpWait: return @"http_wait";
        default: return @"unknown";
    }
}

static NSDictionary<NSString *, id> *MPCKeychainQuery(void) {
    return @{
        (__bridge NSString *)kSecClass: (__bridge NSString *)kSecClassGenericPassword,
        (__bridge NSString *)kSecAttrService: @"YTLiteMobileRPC",
        (__bridge NSString *)kSecAttrAccount: @"discord-oauth",
        (__bridge NSString *)kSecAttrAccessible: (__bridge NSString *)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
}

static NSError *MPCReadToken(NSData * _Nullable *out) {
    NSMutableDictionary *query = [MPCKeychainQuery() mutableCopy];
    query[(__bridge NSString *)kSecReturnData] = @YES;
    query[(__bridge NSString *)kSecMatchLimit] = (__bridge NSString *)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) { *out = nil; return nil; }
    if (status == errSecSuccess && result && CFGetTypeID(result) == CFDataGetTypeID()) {
        *out = CFBridgingRelease(result);
        return nil;
    }
    if (result) CFRelease(result);
    return MPCFailure(status, @"DiscordのトークンをKeychainから読み込めません。");
}

static NSError *MPCWriteToken(NSData *data) {
    NSDictionary *query = MPCKeychainQuery();
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, NULL);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        item[(__bridge NSString *)kSecValueData] = data;
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    } else if (status == errSecSuccess) {
        status = SecItemUpdate((__bridge CFDictionaryRef)query,
                               (__bridge CFDictionaryRef)@{(__bridge NSString *)kSecValueData: data});
    }
    return status == errSecSuccess ? nil : MPCFailure(status, @"DiscordのトークンをKeychainへ保存できません。");
}

static void MPCClearToken(void) {
    SecItemDelete((__bridge CFDictionaryRef)MPCKeychainQuery());
}

static BOOL MPCValidToken(NSString *access, NSString *refresh) {
    return access.length > 0 && refresh.length > 0 &&
           [access rangeOfString:@"\n"].location == NSNotFound &&
           [refresh rangeOfString:@"\n"].location == NSNotFound;
}

@interface MPCDiscordClient ()
@property (nonatomic, copy, readwrite) NSString *status;
@property (nonatomic, assign) BOOL ready;
@property (nonatomic, assign, readwrite, getter=isAuthorizing) BOOL authorizing;
@property (nonatomic, assign) BOOL hasSession;
@property (nonatomic, assign) BOOL needsPublish;
@property (nonatomic, assign) BOOL publishing;
@property (nonatomic, assign) NSTimeInterval publishingSince;
@property (nonatomic, assign) BOOL needsClear;
@property (nonatomic, assign) BOOL refreshing;
@property (nonatomic, strong, nullable) MPCActivity *currentActivity;
@property (nonatomic, copy, nullable) MPCAuthorizeCompletion authorizationCompletion;
@property (nonatomic, strong, nullable) NSUUID *session;
@end

@implementation MPCDiscordClient {
    std::shared_ptr<discordpp::Client> _discord;
    uint64_t _appID;
    std::string _refreshToken;
    NSTimer *_pumpTimer;
}

static MPCDiscordClient *MPCSharedClient;

+ (nullable NSString *)applicationIDForURLScheme:(NSString *)scheme {
    if (![scheme isKindOfClass:NSString.class] || ![scheme hasPrefix:@"discord-"]) return nil;
    NSString *number = [scheme substringFromIndex:8];
    NSCharacterSet *nonDigits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    if (number.length < 15 || number.length > 21 ||
        [number rangeOfCharacterFromSet:nonDigits].location != NSNotFound ||
        strtoull(number.UTF8String, NULL, 10) == 0) return nil;
    return number;
}

+ (nullable instancetype)sharedClientForScheme:(NSString *)applicationScheme {
    NSString *applicationID = [self applicationIDForURLScheme:applicationScheme];
    if (!applicationID) return nil;
    @synchronized (self) {
        if (!MPCSharedClient) MPCSharedClient = [[self alloc] initWithApplicationID:applicationID];
        return MPCSharedClient;
    }
}

- (instancetype)initWithApplicationID:(NSString *)applicationID {
    self = [super init];
    if (self) {
        _appID = strtoull(applicationID.UTF8String, NULL, 10);
        _status = @"disconnected";
        _discord = std::make_shared<discordpp::Client>();
        _discord->SetApplicationId(_appID);
        _discord->SetEngineManagedAudioSession(true);
        __weak MPCDiscordClient *weak = self;
        _discord->AddLogCallback([](std::string message, discordpp::LoggingSeverity severity) {
            if (severity <= discordpp::LoggingSeverity::Warning) {
                MPCLogMessage([NSString stringWithFormat:@"sdk: %@", MPCStd(message)]);
            }
        }, discordpp::LoggingSeverity::Warning);
        _discord->SetStatusChangedCallback([weak](discordpp::Client::Status state,
                                                 discordpp::Client::Error error, int32_t detail) {
            NSString *name = MPCStatusName(state);
            NSString *reason = error == discordpp::Client::Error::None ? nil :
                [NSString stringWithFormat:@"Discord接続エラー: %@ (%d)",
                 MPCResultError(discordpp::Client::ErrorToString(error), @"unknown"), detail];
            MPCOnMain(^{ [weak connectionStatus:name error:reason]; });
        });
        _discord->SetTokenExpirationCallback([weak] {
            MPCOnMain(^{ [weak renewSession]; });
        });
        // The Discord Social SDK is single-threaded: discordpp::RunCallbacks() must
        // be pumped from the main run loop, and every SDK call is made on the main
        // thread (the SDK's async work happens on its own threads). Running the
        // pump on a background queue or calling the SDK from another thread caused
        // GetToken callbacks to never be delivered and the UI to hang.
        _pumpTimer = [NSTimer timerWithTimeInterval:0.1 target:self selector:@selector(pumpCallbacks) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_pumpTimer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)pumpCallbacks {
    discordpp::RunCallbacks();
}

- (void)setStatus:(NSString *)status notify:(BOOL)notify {
    if ([_status isEqualToString:status]) return;
    self.status = status;
    if (notify && self.statusChanged) self.statusChanged();
}

- (void)connectionStatus:(NSString *)status error:(nullable NSString *)error {
    if (!NSThread.isMainThread) return;
    BOOL ready = [status isEqualToString:@"ready"] && self.session != nil;
    self.ready = ready;
    [self setStatus:status notify:NO];
    MPCLogMessage([NSString stringWithFormat:@"status=%@ ready=%d%@%@", status, ready, error ? @" err=" : @"", error ?: @""]);
    if (error) NSLog(@"[YouTubePlus RPC] %@", error);
    if (ready) {
        self.needsPublish = self.currentActivity != nil;
        [self publishNext];
        MPCAuthorizeCompletion finished = self.authorizationCompletion;
        self.authorizationCompletion = nil;
        self.authorizing = NO;
        if (finished) finished(nil);
    }
    if (self.statusChanged) self.statusChanged();
}

- (void)failAuthorization:(nullable NSString *)error {
    MPCAuthorizeCompletion completion = self.authorizationCompletion;
    self.authorizationCompletion = nil;
    self.authorizing = NO;
    if (completion) completion(error);
}

- (void)authorizeWithCompletion:(MPCAuthorizeCompletion)completion {
    MPCOnMain(^{
        if (self.isReady) {
            if (completion) completion(nil);
            return;
        }
        if (self.authorizing) {
            if (completion) completion(@"Discordの認可画面はすでに開いています。");
            return;
        }
        self.authorizing = YES;
        self.authorizationCompletion = [completion copy];
        std::shared_ptr<discordpp::Client> discord = self->_discord;
        uint64_t appID = self->_appID;
        auto verifier = discord->CreateAuthorizationCodeVerifier();
        std::string codeSecret = verifier.Verifier();
        discordpp::AuthorizationArgs args{};
        args.SetClientId(appID);
        args.SetScopes(discordpp::Client::GetDefaultPresenceScopes());
        args.SetCodeChallenge(verifier.Challenge());
        __weak MPCDiscordClient *weak = self;

        discord->Authorize(args, [weak, discord, appID, codeSecret](discordpp::ClientResult result,
                                                                  std::string code, std::string redirectURI) {
            if (!result.Successful()) {
                NSString *message = MPCResultError(result.Error(), @"Discordの認可がキャンセルされたか失敗しました。");
                MPCOnMain(^{ [weak failAuthorization:message]; });
                return;
            }
            // Private app with Public Client enabled; the PKCE verifier stays on-device.
            discord->GetToken(appID, code, codeSecret, redirectURI,
                [weak, discord](discordpp::ClientResult tokenResult, std::string access,
                                std::string refresh, discordpp::AuthorizationTokenType type,
                                int32_t expiresIn, std::string scopes) {
                    NSString *accessText = MPCStd(access);
                    NSString *refreshText = MPCStd(refresh);
                    if (!tokenResult.Successful() || type != discordpp::AuthorizationTokenType::Bearer ||
                        expiresIn <= 0 || !MPCValidToken(accessText, refreshText)) {
                        NSString *message = MPCResultError(tokenResult.Error(), @"Discordのトークン取得に失敗しました。Public ClientとRedirect URIを確認してください。");
                        MPCOnMain(^{ [weak failAuthorization:message]; });
                        return;
                    }
                    NSString *tokenPair = [NSString stringWithFormat:@"%@\n%@", accessText, refreshText];
                    NSError *error = MPCWriteToken([tokenPair dataUsingEncoding:NSUTF8StringEncoding]);
                    if (error) {
                        MPCOnMain(^{ [weak failAuthorization:error.localizedDescription]; });
                        return;
                    }
                    std::string bearer = access;
                    std::string refreshed = refresh;
                    MPCOnMain(^{
                        MPCDiscordClient *strong = weak;
                        if (!strong.authorizing) return;
                        strong.session = [NSUUID UUID];
                        strong.hasSession = YES;
                        strong.needsClear = YES;
                        strong.publishing = NO;
                        strong->_refreshToken = refreshed;
                        [strong setStatus:@"connecting" notify:YES];
                        discord->UpdateToken(discordpp::AuthorizationTokenType::Bearer, bearer,
                            [weak, discord](discordpp::ClientResult r) {
                                MPCOnMain(^{
                                    MPCDiscordClient *current = weak;
                                    if (!r.Successful()) {
                                        [current failAuthorization:MPCResultError(r.Error(), @"トークン設定に失敗しました。")];
                                        return;
                                    }
                                    current.publishing = NO;
                                    if (current.hasSession) discord->Connect();
                                });
                            });
                    });
                });
        });
    });
}

static NSString *MPCPercentEncode(NSString *value) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

- (void)beginExternalAuthorizationWithCompletion:(MPCAuthorizeCompletion)completion {
    MPCOnMain(^{
        if (self.isReady) {
            if (completion) completion(nil);
            return;
        }
        if (self.authorizing) {
            if (completion) completion(@"Discordの認可画面はすでに開いています。");
            return;
        }
        self.authorizing = YES;
        self.authorizationCompletion = [completion copy];
        MPCLogMessage(@"beginExternal: start");
        std::shared_ptr<discordpp::Client> discord = self->_discord;
        uint64_t appID = self->_appID;
        auto verifier = discord->CreateAuthorizationCodeVerifier();
        std::string verifierSecret = verifier.Verifier();
        std::string challenge = verifier.Challenge().Challenge();
        std::string scopes = discordpp::Client::GetDefaultPresenceScopes();
        NSString *state = [NSUUID UUID].UUIDString;
        NSString *redirect = [NSString stringWithFormat:@"discord-%llu:/authorize/callback", appID];
        NSString *urlText = [NSString stringWithFormat:
            @"https://discord.com/oauth2/authorize?client_id=%llu&response_type=code&redirect_uri=%@&scope=%@&code_challenge=%@&code_challenge_method=S256&state=%@",
            appID,
            MPCPercentEncode(redirect),
            MPCPercentEncode(MPCStd(scopes)),
            MPCPercentEncode(MPCStd(challenge)),
            MPCPercentEncode(state)];
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        [defaults setObject:MPCStd(verifierSecret) forKey:@"mpcExternalCodeVerifier"];
        [defaults setObject:state forKey:@"mpcExternalState"];
        [defaults synchronize];
        UIPasteboard.generalPasteboard.string = urlText;
        MPCLogMessage(@"beginExternal: opening Safari");
        NSLog(@"[YouTubePlus RPC] Opening Discord authorization in Safari: %@", urlText);
        NSURL *url = [NSURL URLWithString:urlText];
        if (!url) {
            [self failAuthorization:@"Discordの認可URLを作成できませんでした。"];
            return;
        }
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    });
}

- (BOOL)handleExternalAuthorizationCallback:(NSURL *)url {
    if (![url isKindOfClass:NSURL.class]) return NO;
    uint64_t appID = self->_appID;
    NSString *expectedScheme = [NSString stringWithFormat:@"discord-%llu", appID].lowercaseString;
    if (![url.scheme.lowercaseString isEqualToString:expectedScheme]) return NO;
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString *code = nil;
    NSString *state = nil;
    NSString *error = nil;
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"code"]) code = item.value;
        else if ([item.name isEqualToString:@"state"]) state = item.value;
        else if ([item.name isEqualToString:@"error"]) error = item.value;
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *savedState = [defaults stringForKey:@"mpcExternalState"];
    NSString *verifier = [defaults stringForKey:@"mpcExternalCodeVerifier"];
    MPCLogMessage([NSString stringWithFormat:@"handleExternal: code=%@ state=%@ verifier=%@", code.length ? @"yes" : @"no", state ?: @"", verifier.length ? @"yes" : @"no"]);
    if (error.length) {
        MPCOnMain(^{ [self failAuthorization:[NSString stringWithFormat:@"Discordの認可が失敗しました: %@", error]]; });
        return YES;
    }
    if (!code.length || !verifier.length) {
        MPCOnMain(^{ [self failAuthorization:@"Discordの認可コードを取得できませんでした。"]; });
        return YES;
    }
    if (savedState.length && state.length && ![savedState isEqualToString:state]) {
        MPCOnMain(^{ [self failAuthorization:@"Discordの認可stateが一致しません。"]; });
        return YES;
    }
    [defaults removeObjectForKey:@"mpcExternalCodeVerifier"];
    [defaults removeObjectForKey:@"mpcExternalState"];
    NSString *redirect = [NSString stringWithFormat:@"discord-%llu:/authorize/callback", appID];
    std::string codeText = MPCC(code);
    std::string verifierText = MPCC(verifier);
    std::string redirectText = MPCC(redirect);
    std::shared_ptr<discordpp::Client> discord = self->_discord;
    uint64_t app = self->_appID;
    __weak MPCDiscordClient *weak = self;
    MPCOnMain(^{
        if (!self.authorizing) self.authorizing = YES;
        MPCLogMessage(@"handleExternal: GetToken calling");
        discord->GetToken(app, codeText, verifierText, redirectText,
            [weak, discord](discordpp::ClientResult tokenResult, std::string access,
                            std::string refresh, discordpp::AuthorizationTokenType type,
                            int32_t expiresIn, std::string scopes) {
                MPCLogMessage([NSString stringWithFormat:@"handleExternal: GetToken success=%d", tokenResult.Successful()]);
                NSString *accessText = MPCStd(access);
                NSString *refreshText = MPCStd(refresh);
                if (!tokenResult.Successful() || type != discordpp::AuthorizationTokenType::Bearer ||
                    expiresIn <= 0 || !MPCValidToken(accessText, refreshText)) {
                    NSString *message = MPCResultError(tokenResult.Error(), @"Discordのトークン取得に失敗しました。Public ClientとRedirect URIを確認してください。");
                    MPCOnMain(^{ [weak failAuthorization:message]; });
                    return;
                }
                NSString *tokenPair = [NSString stringWithFormat:@"%@\n%@", accessText, refreshText];
                NSError *saveError = MPCWriteToken([tokenPair dataUsingEncoding:NSUTF8StringEncoding]);
                if (saveError) {
                    MPCOnMain(^{ [weak failAuthorization:saveError.localizedDescription]; });
                    return;
                }
                std::string bearer = access;
                std::string refreshed = refresh;
                MPCOnMain(^{
                    MPCDiscordClient *strong = weak;
                    if (!strong) return;
                    strong.session = [NSUUID UUID];
                    strong.hasSession = YES;
                    strong.needsClear = YES;
                    strong.publishing = NO;
                    strong->_refreshToken = refreshed;
                    [strong setStatus:@"connecting" notify:YES];
                    discord->UpdateToken(discordpp::AuthorizationTokenType::Bearer, bearer,
                        [weak, discord](discordpp::ClientResult r) {
                            MPCOnMain(^{
                                MPCDiscordClient *current = weak;
                                if (!current) return;
                                if (!r.Successful()) {
                                    [current failAuthorization:MPCResultError(r.Error(), @"トークン設定に失敗しました。")];
                                    return;
                                }
                                current.publishing = NO;
                                if (current.hasSession) discord->Connect();
                            });
                        });
                });
            });
    });
    return YES;
}

- (BOOL)restoreSession {
    if (![NSThread isMainThread] || self.hasSession || self.authorizing) return NO;
    MPCLogMessage(@"restoreSession: begin");
    NSData *data = nil;
    if (MPCReadToken(&data) != nil || !data) { MPCLogMessage(@"restoreSession: no token"); return NO; }
    NSArray<NSString *> *parts = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"];
    if (parts.count != 2 || !parts[0].length || !parts[1].length) {
        MPCClearToken();
        MPCLogMessage(@"restoreSession: invalid token");
        return NO;
    }
    self.session = [NSUUID UUID];
    self.hasSession = YES;
    self.needsClear = YES;
    [self setStatus:@"connecting" notify:YES];
    std::string access = MPCC(parts[0]);
    _refreshToken = MPCC(parts[1]);
    std::shared_ptr<discordpp::Client> discord = _discord;
    __weak MPCDiscordClient *weak = self;
    MPCLogMessage(@"restoreSession: token found, UpdateToken calling");
    discord->UpdateToken(discordpp::AuthorizationTokenType::Bearer, access,
        [weak, discord](discordpp::ClientResult result) {
            MPCLogMessage([NSString stringWithFormat:@"restoreSession: UpdateToken success=%d", result.Successful()]);
            if (!result.Successful()) return;
            MPCOnMain(^{
                if (weak.hasSession) {
                    MPCLogMessage(@"restoreSession: Connect calling");
                    discord->Connect();
                }
            });
        });
    return YES;
}

- (void)renewSession {
    if (!NSThread.isMainThread || !self.hasSession || self.authorizing || self.refreshing) return;
    self.refreshing = YES;
    NSUUID *session = self.session;
    std::shared_ptr<discordpp::Client> discord = _discord;
    __weak MPCDiscordClient *weak = self;
    discord->RefreshToken(_appID, _refreshToken,
        [weak, discord, session](discordpp::ClientResult result, std::string access, std::string refresh,
                                 discordpp::AuthorizationTokenType type, int32_t expiresIn, std::string scopes) {
            NSString *accessText = MPCStd(access);
            NSString *refreshText = MPCStd(refresh);
            if (!result.Successful() || type != discordpp::AuthorizationTokenType::Bearer ||
                expiresIn <= 0 || !MPCValidToken(accessText, refreshText)) {
                MPCOnMain(^{
                    if (![weak.session isEqual:session]) return;
                    weak.refreshing = NO;
                    MPCClearToken();
                    weak.session = nil;
                    weak.hasSession = NO;
                    weak.ready = NO;
                    weak.currentActivity = nil;
                    weak.needsPublish = NO;
                    weak.needsClear = NO;
                    [weak setStatus:@"auth_expired" notify:YES];
                    discord->Disconnect();
                });
                return;
            }
            NSString *pair = [NSString stringWithFormat:@"%@\n%@", accessText, refreshText];
            NSError *saveError = MPCWriteToken([pair dataUsingEncoding:NSUTF8StringEncoding]);
            std::string bearer = access;
            std::string rotated = refresh;
            MPCOnMain(^{
                if (![weak.session isEqual:session]) return;
                MPCDiscordClient *strong = weak;
                if (!strong) return;
                strong.refreshing = NO;
                strong->_refreshToken = rotated;
                if (saveError) {
                    weak.ready = NO;
                    [weak setStatus:@"auth_error" notify:YES];
                    return;
                }
                weak.ready = NO;
                [weak setStatus:@"connecting" notify:NO];
                discord->UpdateToken(type, bearer, [weak, discord, session](discordpp::ClientResult r) {
                    if (!r.Successful()) return;
                    MPCOnMain(^{
                        if ([weak.session isEqual:session]) discord->Connect();
                    });
                });
            });
        });
}

- (void)signOut {
    MPCOnMain(^{
        MPCClearToken();
        self.session = nil;
        self.hasSession = NO;
        self.ready = NO;
        self.currentActivity = nil;
        self.needsPublish = NO;
        self.needsClear = NO;
        self.publishing = NO;
        self.refreshing = NO;
        self.authorizationCompletion = nil;
        self.authorizing = NO;
        self->_refreshToken.clear();
        self->_discord->ClearRichPresence();
        self->_discord->Disconnect();
        [self setStatus:@"disconnected" notify:YES];
    });
}

- (BOOL)isReady {
    return NSThread.isMainThread && _ready && self.hasSession;
}

- (BOOL)isSafeDiscordURL:(NSString *)value {
    if (![value isKindOfClass:NSString.class] || value.length == 0) return NO;
    NSString *s = value.lowercaseString;
    return [s hasPrefix:@"https://"] || [s hasPrefix:@"http://"];
}

- (discordpp::Activity)activityFor:(MPCActivity *)model {
    discordpp::Activity sdk{};
    discordpp::ActivityTypes type = discordpp::ActivityTypes::Watching;
    if (model.activityType == 0) type = discordpp::ActivityTypes::Playing;
    else if (model.activityType == 2) type = discordpp::ActivityTypes::Listening;
    sdk.SetType(type);
    if ([model.statusDisplayMode isEqualToString:@"details"]) sdk.SetStatusDisplayType(discordpp::StatusDisplayTypes::Details);
    else if ([model.statusDisplayMode isEqualToString:@"state"]) sdk.SetStatusDisplayType(discordpp::StatusDisplayTypes::State);
    else sdk.SetStatusDisplayType(discordpp::StatusDisplayTypes::Name);
    sdk.SetName(MPCC(model.activityName.length ? model.activityName : @"YouTube Plus"));
    sdk.SetDetails(MPCC(model.details.length >= 2 ? model.details : @"Unknown video"));
    if (model.state.length) sdk.SetState(MPCC(model.state));
    if ([self isSafeDiscordURL:model.detailsURL] && model.detailsURL.length <= 240) sdk.SetDetailsUrl(MPCC(model.detailsURL));
    if ([self isSafeDiscordURL:model.stateURL] && model.stateURL.length <= 240) sdk.SetStateUrl(MPCC(model.stateURL));
    discordpp::ActivityAssets assets{};
    assets.SetLargeImage(MPCC(model.largeImage.length ? model.largeImage : @"youtube_logo"));
    if ([self isSafeDiscordURL:model.largeUrl] && model.largeUrl.length <= 240) assets.SetLargeUrl(MPCC(model.largeUrl));
    if (model.largeText.length) assets.SetLargeText(MPCC(model.largeText));
    if (model.smallImage.length) {
        assets.SetSmallImage(MPCC(model.smallImage));
        if (model.smallText.length) assets.SetSmallText(MPCC(model.smallText));
    }
    sdk.SetAssets(assets);
    if (model.startTimestamp && model.endTimestamp) {
        discordpp::ActivityTimestamps t{};
        // MPCActivity timestamps are Unix milliseconds, as are discordpp's.
        t.SetStart(model.startTimestamp.unsignedLongLongValue);
        t.SetEnd(model.endTimestamp.unsignedLongLongValue);
        sdk.SetTimestamps(t);
    }
    for (NSDictionary<NSString *, NSString *> *button in model.buttons) {
        discordpp::ActivityButton b{};
        b.SetLabel(MPCC(button[@"label"]));
        b.SetUrl(MPCC(button[@"url"]));
        sdk.AddButton(b);
    }
    return sdk;
}

- (BOOL)setPresence:(nullable MPCActivity *)activity {
    if (!NSThread.isMainThread || !self.isReady) return NO;
    if (!activity) {
        [self clearPresence];
        return YES;
    }
    self.needsClear = NO;
    self.currentActivity = activity;
    self.needsPublish = YES;
    [self publishNext];
    return YES;
}

- (void)publishNext {
    if (!self.isReady) return;
    if (self.publishing) {
        // Watchdog: if an UpdateRichPresence callback never arrived, release the lock after 5s.
        if (NSDate.date.timeIntervalSince1970 - self.publishingSince < 5.0) return;
        self.publishing = NO;
        MPCLogMessage(@"UpdateRichPresence timed out; releasing publish lock");
    }
    // Serialize strictly: never issue ClearRichPresence and UpdateRichPresence together.
    // UpdateRichPresence alone replaces any prior activity atomically on Discord.
    if (self.needsClear && !self.currentActivity) {
        self.needsClear = NO;
        _discord->ClearRichPresence();
        return;
    }
    if (!self.needsPublish || !self.currentActivity) {
        self.needsClear = NO;
        return;
    }
    self.needsClear = NO;
    self.needsPublish = NO;
    self.publishing = YES;
    self.publishingSince = NSDate.date.timeIntervalSince1970;
    MPCActivity *media = self.currentActivity;
    discordpp::Activity sdk = [self activityFor:media];
    std::shared_ptr<discordpp::Client> discord = _discord;
    __weak MPCDiscordClient *weak = self;
    NSString *detailsLog = [media.details copy];
    NSString *smallLog = [media.smallImage copy];
    discord->UpdateRichPresence(sdk, [weak, detailsLog, smallLog](discordpp::ClientResult result) {
        NSString *error = result.Successful() ? nil : MPCResultError(result.Error(), @"UpdateRichPresence failed");
        MPCOnMain(^{
            if (!weak) return;
            weak.publishing = NO;
            if (error) {
                MPCLogMessage([NSString stringWithFormat:@"RPC send error: %@", error]);
                NSLog(@"[YouTubePlus RPC] %@", error);
            } else if (detailsLog.length) {
                MPCLogMessage([NSString stringWithFormat:@"RPC send ok: %@ (smallImg=%@)", detailsLog, smallLog ?: @"none"]);
            }
            [weak publishNext];
        });
    });
}

- (void)refreshPresence:(MPCActivity *)activity {
    if (!NSThread.isMainThread || !self.isReady || !self.currentActivity) return;
    self.currentActivity = activity;
    self.needsPublish = YES;
    [self publishNext];
}

- (void)clearPresence {
    if (!NSThread.isMainThread || !self.isReady) return;
    self.currentActivity = nil;
    self.needsPublish = NO;
    self.needsClear = YES;
    [self publishNext];
}

@end
