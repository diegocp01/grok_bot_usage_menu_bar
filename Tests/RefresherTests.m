#import "GrokBotRefresher.h"

static void Assert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

// Only the decision is tested: these tests never start or quit Grok Bot.
int main(void) {
    @autoreleasepool {
        NSTimeInterval now = 100000;
        NSDictionary *(^saved)(NSTimeInterval) = ^(NSTimeInterval age) {
            return @{@"ok": @YES, @"saved_reading": @YES, @"fetched_at": @(now - age)};
        };
        NSDictionary *error = @{@"ok": @NO, @"error": @"Cursor login expired."};
        NSDictionary *live = @{@"ok": @YES, @"fetched_at": @(now - 9000)};

        Assert(GrokShouldStartGrokBot(saved(3600), now, 0, NO, 5), @"an hour-old reading is updated");
        Assert(!GrokShouldStartGrokBot(saved(3599), now, 0, NO, 5), @"a newer reading is kept");
        Assert(GrokShouldStartGrokBot(error, now, 0, NO, 5), @"a missing reading is fetched");
        Assert(!GrokShouldStartGrokBot(live, now, 0, NO, 5), @"Cursor's live answer needs no Grok Bot");
        Assert(!GrokShouldStartGrokBot(saved(9000), now, 0, YES, 5), @"an open Grok Bot is left alone");
        Assert(!GrokShouldStartGrokBot(error, now, now + 1, NO, 5), @"attempts are spaced out");
        Assert(!GrokShouldStartGrokBot(saved(9000), now, 0, NO, 601), @"nothing starts while the user is away");
        puts("Refresher tests passed");
    }
    return 0;
}
