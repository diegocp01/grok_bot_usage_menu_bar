#import "GrokUsageParser.h"
#import <CommonCrypto/CommonDigest.h>

static id FirstValue(NSDictionary *dictionary, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        id value = dictionary[key];
        if (value != nil && value != NSNull.null) {
            return value;
        }
    }
    return nil;
}

static NSDate *DateFromValue(id value) {
    if ([value isKindOfClass:[NSNumber class]]) {
        double seconds = [value doubleValue];
        if (seconds > 100000000000.0) {
            seconds /= 1000.0;
        }
        return [NSDate dateWithTimeIntervalSince1970:seconds];
    }
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }

    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *date = [formatter dateFromString:value];
    if (date != nil) {
        return date;
    }
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    return [formatter dateFromString:value];
}

NSDictionary *GrokUsageStateFromData(NSData *data, NSDate *fetchedAt, NSError **error) {
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    if (![object isKindOfClass:[NSDictionary class]]) {
        if (error != NULL && *error == nil) {
            *error = [NSError errorWithDomain:@"GrokUsageParser"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Cursor returned an unexpected response."}];
        }
        return nil;
    }

    NSDictionary *payload = object;
    id remoteError = payload[@"error"];
    if ([remoteError isKindOfClass:[NSString class]] && [remoteError length] > 0) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"GrokUsageParser"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: remoteError}];
        }
        return nil;
    }

    id percentValue = FirstValue(payload, @[@"usagePercent", @"usage_percent"]);
    if (![percentValue respondsToSelector:@selector(doubleValue)]) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"GrokUsageParser"
                                         code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"Cursor omitted the Grok usage percentage."}];
        }
        return nil;
    }

    double used = [percentValue doubleValue];
    if (!isfinite(used)) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"GrokUsageParser"
                                         code:4
                                     userInfo:@{NSLocalizedDescriptionKey: @"Cursor returned an invalid Grok usage percentage."}];
        }
        return nil;
    }
    used = MAX(0.0, MIN(100.0, used));

    NSDate *periodStart = DateFromValue(FirstValue(payload, @[@"currentPeriodStart", @"current_period_start"]));
    NSDate *reset = DateFromValue(FirstValue(payload, @[@"nextResetTimestampUtc", @"next_reset_timestamp_utc"]));
    if (reset == nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"GrokUsageParser"
                                         code:5
                                     userInfo:@{NSLocalizedDescriptionKey: @"Cursor omitted the Grok reset time."}];
        }
        return nil;
    }

    id includedValue = FirstValue(payload, @[@"hasNonZeroIncludedLimit", @"has_non_zero_included_limit"]);
    BOOL hasIncludedLimit = [includedValue respondsToSelector:@selector(boolValue)] ? [includedValue boolValue] : YES;

    NSMutableDictionary *state = [@{
        @"ok": @YES,
        @"used_percent": @(used),
        @"left_percent": @(100.0 - used),
        @"resets_at": @(reset.timeIntervalSince1970),
        @"fetched_at": @(fetchedAt.timeIntervalSince1970),
        @"has_included_limit": @(hasIncludedLimit),
        @"source": @"Cursor Grok Bot weekly usage"
    } mutableCopy];
    if (periodStart != nil) {
        state[@"period_started_at"] = @(periodStart.timeIntervalSince1970);
    }
    return state;
}

BOOL GrokResponseIsSignInPage(NSString *mimeType) {
    return mimeType != nil && [mimeType caseInsensitiveCompare:@"text/html"] == NSOrderedSame;
}

/// Unpadded, lowercase base32, which Grok Bot uses for its cache file names.
static NSString *Base32(NSData *data) {
    static const char alphabet[] = "abcdefghijklmnopqrstuvwxyz234567";
    NSMutableString *encoded = [NSMutableString string];
    const uint8_t *bytes = data.bytes;
    uint32_t buffer = 0;
    int bits = 0;
    for (NSUInteger index = 0; index < data.length; index++) {
        buffer = (buffer << 8) | bytes[index];
        bits += 8;
        while (bits >= 5) {
            bits -= 5;
            [encoded appendFormat:@"%c", alphabet[(buffer >> bits) & 31]];
        }
        buffer &= (1u << bits) - 1;
    }
    if (bits > 0) [encoded appendFormat:@"%c", alphabet[(buffer << (5 - bits)) & 31]];
    return encoded;
}

/// The JSON after a .kblob file's first line, which must hold the expected key as a JSON string.
static NSData *KeyedBlobBody(NSData *data, NSString *key) {
    NSRange newline = [data rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, data.length)];
    if (newline.location == NSNotFound) return nil;
    id header = [NSJSONSerialization JSONObjectWithData:[data subdataWithRange:NSMakeRange(0, newline.location)]
                                                options:NSJSONReadingFragmentsAllowed error:nil];
    if (![header isKindOfClass:NSString.class] || ![header isEqualToString:key]) return nil;
    return [data subdataWithRange:NSMakeRange(NSMaxRange(newline), data.length - NSMaxRange(newline))];
}

/// Grok Bot saves a key in one of two files: <base32 of the key>.blob holds only the JSON, and
/// <base32 of the key's SHA-256>.kblob (Grok Bot 1.15) has the key on a first line. An old file can
/// outlive the switch, so the most recently written one wins.
static id CacheValue(NSString *directory, NSString *key, NSInteger schemaVersion) {
    NSData *keyData = [key dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *digest = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(keyData.bytes, (CC_LONG)keyData.length, digest.mutableBytes);
    NSString *plainPath = [directory stringByAppendingPathComponent:[Base32(keyData) stringByAppendingString:@".blob"]];
    NSString *keyedPath = [directory stringByAppendingPathComponent:[Base32(digest) stringByAppendingString:@".kblob"]];

    NSDate *plainDate = [NSFileManager.defaultManager attributesOfItemAtPath:plainPath error:nil].fileModificationDate;
    NSDate *keyedDate = [NSFileManager.defaultManager attributesOfItemAtPath:keyedPath error:nil].fileModificationDate;
    BOOL keyed = keyedDate != nil && (plainDate == nil || [keyedDate compare:plainDate] != NSOrderedAscending);
    NSData *data = [NSData dataWithContentsOfFile:keyed ? keyedPath : plainPath];
    if (keyed && data != nil) data = KeyedBlobBody(data, key);

    id envelope = data == nil ? nil : [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![envelope isKindOfClass:NSDictionary.class]) return nil;
    id version = envelope[@"schemaVersion"];
    if (![version isKindOfClass:NSNumber.class] || [version integerValue] != schemaVersion) return nil;
    return envelope[@"value"];
}

NSString *GrokReadingAgeText(NSTimeInterval readAt, NSTimeInterval now) {
    NSInteger hours = MAX(1, (NSInteger)floor((now - readAt) / 3600.0));
    return hours < 24 ? [NSString stringWithFormat:@"%ldh old", (long)hours]
                      : [NSString stringWithFormat:@"%ldd old", (long)(hours / 24)];
}

NSDictionary *GrokUsageStateFromGrokBotCache(NSString *directory, NSDate *now) {
    id slot = CacheValue(directory, @"sand.client.slice.client-meta.account-slot", 1);
    if (![slot isKindOfClass:NSString.class] || [slot length] == 0) return nil;
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"];
    NSString *account = [slot stringByAddingPercentEncodingWithAllowedCharacters:allowed];
    id value = CacheValue(directory, [NSString stringWithFormat:
        @"sand.client.slice.account.%@.weekly-usage.cache", account], 3);
    if (![value isKindOfClass:NSDictionary.class] || ![value[@"kind"] isEqual:@"present"]) return nil;

    id reading = value[@"reading"];
    id usage = [reading isKindOfClass:NSDictionary.class] ? reading[@"usage"] : nil;
    if (![usage isKindOfClass:NSDictionary.class]) return nil;
    id used = usage[@"percentUsed"];
    id reset = usage[@"nextResetMs"];
    id readAt = reading[@"readAtMs"];
    id expires = value[@"expiresAtMs"];
    for (id number in @[used ?: NSNull.null, reset ?: NSNull.null, readAt ?: NSNull.null, expires ?: NSNull.null]) {
        if (![number isKindOfClass:NSNumber.class] || !isfinite([number doubleValue])) return nil;
    }
    double nowMs = now.timeIntervalSince1970 * 1000.0;
    if ([reset doubleValue] <= nowMs) return nil;

    double usedPercent = MAX(0.0, MIN(100.0, [used doubleValue]));
    id included = usage[@"hasNonZeroIncludedLimit"];
    return @{
        @"ok": @YES,
        @"used_percent": @(usedPercent),
        @"left_percent": @(100.0 - usedPercent),
        @"resets_at": @([reset doubleValue] / 1000.0),
        @"fetched_at": @([readAt doubleValue] / 1000.0),
        @"has_included_limit": @([included isKindOfClass:NSNumber.class] ? [included boolValue] : YES),
        @"saved_reading": @YES,
        @"stale": @([expires doubleValue] <= nowMs),
        @"source": @"Grok Bot app (last saved reading)"
    };
}
