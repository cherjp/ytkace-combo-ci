#import <Foundation/Foundation.h>
#import "MPCActivity.h"

NS_ASSUME_NONNULL_BEGIN

/// Private Discord Social SDK connection owned by YouTube Plus. Main thread only.
typedef void (^MPCAuthorizeCompletion)(NSString * _Nullable error);

@interface MPCDiscordClient : NSObject

/// Extracts the numeric app id from `discord-<APP_ID>`.
+ (nullable NSString *)applicationIDForURLScheme:(NSString *)scheme;

/// Call with the "discord-<APP_ID>" URL scheme from the patched Info.plist.
/// Returns nil for a missing or malformed scheme; does not start OAuth.
+ (nullable instancetype)sharedClientForScheme:(NSString *)applicationScheme;

@property (nonatomic, copy, readonly) NSString *status;
/// YES while Discord's authorization UI or token exchange is in progress.
@property (nonatomic, readonly, getter=isAuthorizing) BOOL authorizing;
/// Main-thread notification when status changes or sign-out completes.
@property (nonatomic, copy, nullable) void (^statusChanged)(void);

/// Restores a previously authorized session. Opens no browser and never starts OAuth.
- (BOOL)restoreSession;
/// Starts Discord authorization UI. Only call after an explicit settings-UI tap.
- (void)authorizeWithCompletion:(MPCAuthorizeCompletion)completion;
/// Starts OAuth in the external browser (Safari): copies the authorization URL to
/// the pasteboard and opens it. The app must forward the incoming callback URL
/// to handleExternalAuthorizationCallback:.
- (void)beginExternalAuthorizationWithCompletion:(MPCAuthorizeCompletion)completion;
/// Handles the `discord-<APP_ID>:/authorize/callback?...` redirect from Safari.
/// Returns YES when the URL belongs to this client.
- (BOOL)handleExternalAuthorizationCallback:(NSURL *)url;
/// Deletes the Keychain session and clears/disconnects the current Presence.
- (void)signOut;

/// YES only when Discord is Ready. No silent reauthorization on failure.
@property (nonatomic, readonly) BOOL isReady;
/// Returns NO when not Ready. Otherwise queues the latest Activity.
/// Async Discord responses do not block the loopback HTTP server.
- (BOOL)setPresence:(nullable MPCActivity *)activity;
/// Refresh timestamps of the current activity without changing the track.
- (void)refreshPresence:(MPCActivity *)activity;
- (void)clearPresence;

@end

NS_ASSUME_NONNULL_END
