#import <Foundation/Foundation.h>
#import "GrokUsageParser.h"
#import <math.h>

static void Assert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static NSData *JSON(NSString *string) {
    return [string dataUsingEncoding:NSUTF8StringEncoding];
}

static void WriteCache(NSString *directory, NSString *encodedKey, NSString *json) {
    [JSON(json) writeToFile:[directory stringByAppendingPathComponent:[encodedKey stringByAppendingString:@".blob"]]
                 atomically:YES];
}

static void SetModified(NSString *path, NSTimeInterval seconds) {
    [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:seconds]}
                                   ofItemAtPath:path error:nil];
}

static void TestGrokBotCache(void) {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:2000];
    // base32 of sand.client.slice.client-meta.account-slot
    NSString *slotKey = @"onqw4zbomnwgszlooqxhg3djmnss4y3mnfsw45bnnvsxiyjomfrwg33vnz2c243mn52a";
    // base32 of sand.client.slice.account.google-oauth2%7Cuser_A.weekly-usage.cache
    NSString *usageKey = @"onqw4zbomnwgszlooqxhg3djmnss4yldmnxxk3tufztw633hnrss233bov2gqmrfg5bxk43fojpucltxmvsww3dzfv2xgylhmuxggyldnbsq";
    NSString *(^usage)(long, long) = ^(long resetMs, long expiresMs) {
        return [NSString stringWithFormat:@"{\"schemaVersion\":3,\"value\":{\"kind\":\"present\",\"reading\":{\"usage\":{\"percentUsed\":7.5,\"nextResetMs\":%ld,\"hasNonZeroIncludedLimit\":true},\"readAtMs\":1500000},\"expiresAtMs\":%ld}}", resetMs, expiresMs];
    };

    Assert(GrokUsageStateFromGrokBotCache(directory, now) == nil, @"an empty cache has no reading");
    WriteCache(directory, slotKey, @"{\"schemaVersion\":1,\"value\":\"google-oauth2|user_A\"}");
    WriteCache(directory, usageKey, usage(3000000, 4000000));
    NSDictionary *state = GrokUsageStateFromGrokBotCache(directory, now);
    Assert([state[@"used_percent"] doubleValue] == 7.5 && [state[@"left_percent"] doubleValue] == 92.5, @"cached usage is read");
    Assert([state[@"resets_at"] doubleValue] == 3000 && [state[@"fetched_at"] doubleValue] == 1500, @"cached times are in seconds");
    Assert(![state[@"stale"] boolValue], @"a current reading is not stale");

    WriteCache(directory, usageKey, usage(1900000, 4000000));
    Assert(GrokUsageStateFromGrokBotCache(directory, now) == nil, @"a reading from before the reset is rejected");
    WriteCache(directory, usageKey, usage(3000000, 1900000));
    state = GrokUsageStateFromGrokBotCache(directory, now);
    Assert([state[@"stale"] boolValue] && [state[@"used_percent"] doubleValue] == 7.5, @"an expired reading is marked stale");
    WriteCache(directory, usageKey, @"{\"schemaVersion\":4,\"value\":{}}");
    Assert(GrokUsageStateFromGrokBotCache(directory, now) == nil, @"an unknown cache version is rejected");

    WriteCache(directory, usageKey, usage(3000000, 4000000));
    WriteCache(directory, slotKey, @"{\"schemaVersion\":1,\"value\":\"google-oauth2|user_B\"}");
    Assert(GrokUsageStateFromGrokBotCache(directory, now) == nil, @"another account's reading is not shown");

    // Grok Bot 1.15: base32 of the SHA-256 of the user_A usage key, with the key on the first line.
    WriteCache(directory, slotKey, @"{\"schemaVersion\":1,\"value\":\"google-oauth2|user_A\"}");
    NSString *plainPath = [directory stringByAppendingPathComponent:[usageKey stringByAppendingString:@".blob"]];
    NSString *keyedPath = [directory stringByAppendingPathComponent:@"i4jmp3f6wjyelf6rkc5kzklxsogghf4icern52izxbcp2w6ohr2a.kblob"];
    NSString *header = @"\"sand.client.slice.account.google-oauth2%7Cuser_A.weekly-usage.cache\"\n";
    NSString *newer = [usage(3000000, 4000000) stringByReplacingOccurrencesOfString:@"7.5" withString:@"20"];
    [JSON([header stringByAppendingString:newer]) writeToFile:keyedPath atomically:YES];
    SetModified(plainPath, 1000);
    SetModified(keyedPath, 1100);
    Assert([GrokUsageStateFromGrokBotCache(directory, now)[@"used_percent"] doubleValue] == 20, @"a newer .kblob file wins");
    SetModified(plainPath, 1200);
    Assert([GrokUsageStateFromGrokBotCache(directory, now)[@"used_percent"] doubleValue] == 7.5, @"a newer .blob file wins");
    [NSFileManager.defaultManager removeItemAtPath:plainPath error:nil];
    Assert([GrokUsageStateFromGrokBotCache(directory, now)[@"used_percent"] doubleValue] == 20, @"a .kblob file is read on its own");
    [JSON([@"\"another.key\"\n" stringByAppendingString:newer]) writeToFile:keyedPath atomically:YES];
    Assert(GrokUsageStateFromGrokBotCache(directory, now) == nil, @"a .kblob file for another key is rejected");
    [JSON(newer) writeToFile:keyedPath atomically:YES];
    Assert(GrokUsageStateFromGrokBotCache(directory, now) == nil, @"a .kblob file without a key line is rejected");
    [NSFileManager.defaultManager removeItemAtPath:directory error:nil];

    Assert([GrokReadingAgeText(0, 5 * 3600 + 60) isEqualToString:@"5h old"], @"a reading's age is in hours at first");
    Assert([GrokReadingAgeText(0, 95 * 3600) isEqualToString:@"3d old"], @"then in whole days");
}

int main(void) {
    @autoreleasepool {
        NSError *error = nil;
        NSDate *fetched = [NSDate dateWithTimeIntervalSince1970:1000];
        NSDictionary *camel = GrokUsageStateFromData(JSON(@"{\"usagePercent\":47.708223,\"currentPeriodStart\":\"2026-08-27T01:57:34.980Z\",\"nextResetTimestampUtc\":\"2026-09-03T01:57:34.980Z\",\"hasNonZeroIncludedLimit\":true}"), fetched, &error);
        Assert(camel != nil && error == nil, @"camelCase payload should parse");
        Assert(fabs([camel[@"used_percent"] doubleValue] - 47.708223) < 0.000001, @"used percentage is preserved");
        Assert(fabs([camel[@"left_percent"] doubleValue] - 52.291777) < 0.000001, @"left percentage is derived");
        Assert([camel[@"has_included_limit"] boolValue], @"included-limit flag is preserved");

        error = nil;
        NSDictionary *snake = GrokUsageStateFromData(JSON(@"{\"usage_percent\":101.25,\"next_reset_timestamp_utc\":1788400654980}"), fetched, &error);
        Assert(snake != nil && error == nil, @"snake_case payload should parse");
        Assert([snake[@"used_percent"] doubleValue] == 100.0, @"percentage is clamped");
        Assert([snake[@"left_percent"] doubleValue] == 0.0, @"left percentage is clamped");

        error = nil;
        NSDictionary *missing = GrokUsageStateFromData(JSON(@"{\"usagePercent\":12}"), fetched, &error);
        Assert(missing == nil && error != nil, @"missing reset should fail closed");

        error = nil;
        NSDictionary *remoteError = GrokUsageStateFromData(JSON(@"{\"error\":\"Invalid origin\"}"), fetched, &error);
        Assert(remoteError == nil && [error.localizedDescription isEqualToString:@"Invalid origin"], @"server error should be surfaced");

        Assert(GrokResponseIsSignInPage(@"text/html"), @"an HTML response is an expired-login page");
        Assert(!GrokResponseIsSignInPage(@"application/json"), @"a JSON response is not a sign-in page");
        Assert(!GrokResponseIsSignInPage(nil), @"a missing content type is not a sign-in page");

        TestGrokBotCache();

        puts("Parser tests passed");
    }
    return 0;
}
