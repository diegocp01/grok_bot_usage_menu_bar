#import "GrokUsageParser.h"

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

/// Grok Bot names each cache file with the unpadded, lowercase base32 of its key.
static NSString *KeyFromCacheFileName(NSString *fileName) {
    if (![fileName.pathExtension isEqualToString:@"blob"]) return nil;
    NSString *encoded = fileName.stringByDeletingPathExtension;
    NSMutableData *decoded = [NSMutableData data];
    uint32_t buffer = 0;
    int bits = 0;
    for (NSUInteger index = 0; index < encoded.length; index++) {
        unichar character = [encoded characterAtIndex:index];
        uint32_t value;
        if (character >= 'a' && character <= 'z') value = character - 'a';
        else if (character >= '2' && character <= '7') value = character - '2' + 26;
        else return nil;
        buffer = (buffer << 5) | value;
        bits += 5;
        if (bits >= 8) {
            bits -= 8;
            uint8_t byte = (uint8_t)(buffer >> bits);
            [decoded appendBytes:&byte length:1];
            buffer &= (1u << bits) - 1;
        }
    }
    return [[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding];
}

static id CacheValue(NSString *path, NSInteger schemaVersion) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    id envelope = data == nil ? nil : [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![envelope isKindOfClass:NSDictionary.class]) return nil;
    id version = envelope[@"schemaVersion"];
    if (![version isKindOfClass:NSNumber.class] || [version integerValue] != schemaVersion) return nil;
    return envelope[@"value"];
}

NSDictionary *GrokUsageStateFromGrokBotCache(NSString *directory, NSDate *now) {
    NSMutableDictionary<NSString *, NSString *> *paths = [NSMutableDictionary dictionary];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
        NSString *key = KeyFromCacheFileName(name);
        if (key != nil) paths[key] = [directory stringByAppendingPathComponent:name];
    }

    NSString *slotPath = paths[@"sand.client.slice.client-meta.account-slot"];
    id slot = slotPath == nil ? nil : CacheValue(slotPath, 1);
    if (![slot isKindOfClass:NSString.class] || [slot length] == 0) return nil;
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"];
    NSString *account = [slot stringByAddingPercentEncodingWithAllowedCharacters:allowed];
    NSString *usagePath = paths[[NSString stringWithFormat:
        @"sand.client.slice.account.%@.weekly-usage.cache", account]];
    id value = usagePath == nil ? nil : CacheValue(usagePath, 3);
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
    if ([reset doubleValue] <= nowMs || [expires doubleValue] <= nowMs) return nil;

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
        @"source": @"Grok Bot app (last saved reading)"
    };
}
