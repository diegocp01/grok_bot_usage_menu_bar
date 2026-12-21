#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSDictionary * _Nullable GrokUsageStateFromData(
    NSData *data,
    NSDate *fetchedAt,
    NSError **error
);

/// Cursor answers an expired login with HTTP 200 and an HTML sign-in page instead of a 401.
FOUNDATION_EXPORT BOOL GrokResponseIsSignInPage(NSString * _Nullable mimeType);

NS_ASSUME_NONNULL_END
