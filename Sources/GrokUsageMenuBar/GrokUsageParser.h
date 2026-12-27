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
/// Needs no login. Grok Bot only rewrites it when it starts, its window is focused or its account menu is opened, so
/// "stale" is set once Grok Bot itself would treat the reading as expired. Returns nil after the reset.
FOUNDATION_EXPORT NSDictionary * _Nullable GrokUsageStateFromGrokBotCache(NSString *directory, NSDate *now);

/// How old a stale reading is, such as "5h old" or "3d old".
FOUNDATION_EXPORT NSString *GrokReadingAgeText(NSTimeInterval readAt, NSTimeInterval now);

NS_ASSUME_NONNULL_END
