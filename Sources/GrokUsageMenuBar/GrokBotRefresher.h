#import <Cocoa/Cocoa.h>
#import "GrokUsageParser.h"

static NSString * const GrokBotBundleID = @"com.anysphere.sand";
static NSTimeInterval const GrokBotReadingMaxAge = 3600.0;
static NSTimeInterval const GrokBotRetryAfterFailure = 6.0 * 3600.0;
static NSTimeInterval const GrokBotUserAwayAfter = 600.0;
static NSTimeInterval const GrokBotReadingTimeout = 45.0;

/// Whether to start Grok Bot by itself for a new reading. Never when Cursor answered, when Grok Bot
/// is already open (it only saves a reading when it starts or its window is focused), or when
/// nobody is using the Mac.
static inline BOOL GrokShouldStartGrokBot(NSDictionary *state, NSTimeInterval now, NSTimeInterval nextAttempt,
                                          BOOL running, NSTimeInterval idle) {
    if (running || now < nextAttempt || idle > GrokBotUserAwayAfter) return NO;
    if (![state[@"ok"] boolValue]) return YES;
    return [state[@"saved_reading"] boolValue] && now - [state[@"fetched_at"] doubleValue] >= GrokBotReadingMaxAge;
}

/// Starts Grok Bot in the background, waits until it saves a new reading, then quits it, unless the
/// user opened it in the meantime. Main thread only.
@interface GrokBotRefresher : NSObject
@property(nonatomic, copy) NSString *cacheDirectory;
@property(nonatomic, copy) void (^onNewReading)(void);
@property(nonatomic, readonly) BOOL refreshing;
- (void)refreshIfNeeded:(NSDictionary *)state;
/// The user asked: start Grok Bot now, or bring it to the front if it is already open.
- (void)refreshNow;
@end

@implementation GrokBotRefresher {
    NSTimeInterval _nextAttempt;
    NSTimeInterval _startedAt;
    NSRunningApplication *_launched;
    BOOL _startedByUs;
    BOOL _usedByUser;
    id _activationObserver;
}

- (NSRunningApplication *)runningGrokBot {
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:GrokBotBundleID].firstObject;
}

- (NSURL *)grokBotURL {
    return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:GrokBotBundleID];
}

- (void)refreshIfNeeded:(NSDictionary *)state {
    if (self.refreshing) return;
    CFTimeInterval idle = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
    if (GrokShouldStartGrokBot(state, NSDate.date.timeIntervalSince1970, _nextAttempt, self.runningGrokBot != nil, idle)) {
        [self start];
    }
}

- (void)refreshNow {
    if (self.refreshing) return;
    if (self.runningGrokBot == nil) {
        [self start];
    } else {
        NSWorkspaceOpenConfiguration *configuration = NSWorkspaceOpenConfiguration.configuration;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:self.grokBotURL configuration:configuration completionHandler:nil];
        [self waitForReading];
    }
}

- (void)start {
    NSURL *url = self.grokBotURL;
    if (url == nil) return;
    _startedByUs = YES;
    _usedByUser = NO;
    __weak typeof(self) weakSelf = self;
    _activationObserver = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *notification) {
        NSRunningApplication *app = notification.userInfo[NSWorkspaceApplicationKey];
        if ([app.bundleIdentifier isEqualToString:GrokBotBundleID]) [weakSelf noteUsedByUser];
    }];

    NSWorkspaceOpenConfiguration *configuration = NSWorkspaceOpenConfiguration.configuration;
    configuration.activates = NO;
    configuration.hides = YES;
    configuration.addsToRecentItems = NO;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:configuration
                                    completionHandler:^(NSRunningApplication *app, NSError *error) {
        (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf noteLaunched:app]; });
    }];
    [self waitForReading];
}

- (void)noteUsedByUser { _usedByUser = YES; }

- (void)noteLaunched:(NSRunningApplication *)app {
    if (self.refreshing) _launched = app;
}

- (void)waitForReading {
    _refreshing = YES;
    _startedAt = NSDate.date.timeIntervalSince1970;
    [self checkForReading];
}

- (void)checkForReading {
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSDictionary *state = GrokUsageStateFromGrokBotCache(self.cacheDirectory, NSDate.date);
    BOOL found = [state[@"fetched_at"] doubleValue] >= _startedAt;
    if (!found && now - _startedAt < GrokBotReadingTimeout) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self checkForReading];
        });
        return;
    }

    _nextAttempt = now + (found ? GrokBotReadingMaxAge : GrokBotRetryAfterFailure);
    if (_activationObserver != nil) {
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:_activationObserver];
        _activationObserver = nil;
    }
    NSRunningApplication *app = _launched ?: self.runningGrokBot;
    if (_startedByUs && !_usedByUser && !app.active) [app terminate];
    _startedByUs = NO;
    _launched = nil;
    _refreshing = NO;
    if (self.onNewReading != nil) self.onNewReading();
}

@end
