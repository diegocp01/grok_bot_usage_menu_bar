#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSDictionary * _Nullable GrokUsageStateFromData(
    NSData *data,
    NSDate *fetchedAt,
    NSError **error
);

/// Cursor answers an expired login with HTTP 200 and an HTML sign-in page instead of a 401.
FOUNDATION_EXPORT BOOL GrokResponseIsSignInPage(NSString * _Nullable mimeType);

/// Reads the weekly usage that the Grok Bot desktop app last saved for its active account.
/// Needs no login. Grok Bot only rewrites it when its account menu or usage page is opened, so
/// this returns nil once Grok Bot itself would treat the reading as expired, or after the reset.
FOUNDATION_EXPORT NSDictionary * _Nullable GrokUsageStateFromGrokBotCache(NSString *directory, NSDate *now);

NS_ASSUME_NONNULL_END
