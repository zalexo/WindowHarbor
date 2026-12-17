#import <AppKit/AppKit.h>
#import <Sparkle/Sparkle.h>

// An isolated, non-interactive A -> B installer fixture. Never uses WindowHarbor's
// bundle identifier, profile store, AX registry, windows or signing key.
@interface Probe : NSObject <NSApplicationDelegate, SPUUserDriver, SPUUpdaterDelegate>
@property SPUUpdater *updater;
@property NSString *root;
@property BOOL terminationPending;
- (void)record:(NSString *)event;
@end

@implementation Probe
- (void)record:(NSString *)event {
    NSString *line = [NSString stringWithFormat:@"%d %@\n", getpid(), event];
    NSFileHandle *log = [NSFileHandle fileHandleForWritingAtPath:[self.root stringByAppendingPathComponent:@"events.log"]];
    [log seekToEndOfFile];
    [log writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [log closeFile];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSBundle *bundle = NSBundle.mainBundle;
    self.root = [bundle objectForInfoDictionaryKey:@"ProbeRoot"];
    if (![bundle.bundleIdentifier hasPrefix:@"info.mind-tech.mac.windowharbor.install-probe.r"] ||
        ![self.root.lastPathComponent hasPrefix:@"windowharbor-sparkle-update."]) {
        exit(2);
    }
    NSString *version = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    [self record:[@"launched-" stringByAppendingString:version]];
    if ([version isEqualToString:@"2"]) {
        [NSApp terminate:nil];
        return;
    }
    self.updater = [[SPUUpdater alloc] initWithHostBundle:bundle applicationBundle:bundle
                                            userDriver:self delegate:self];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) {
        [self record:[@"startup-error " stringByAppendingString:error.description]];
        exit(3);
    }
    [self.updater checkForUpdates];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self record:@"timeout"];
        exit(4);
    });
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [self record:@"termination-request"];
    if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] isEqualToString:@"2"]) {
        return NSTerminateNow;
    }
    if (!self.terminationPending) {
        self.terminationPending = YES;
        [self record:@"termination-delayed"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{
            [self record:@"termination-approved"];
            [NSApp replyToApplicationShouldTerminate:YES];
        });
    }
    return NSTerminateLater;
}
- (BOOL)updaterShouldPromptForPermissionToCheckForUpdates:(SPUUpdater *)updater { return NO; }
- (NSArray *)allowedSystemProfileKeysForUpdater:(SPUUpdater *)updater { return @[]; }
- (BOOL)updater:(SPUUpdater *)updater mayPerformUpdateCheck:(SPUUpdateCheck)check error:(NSError **)error {
    return check == SPUUpdateCheckUpdates;
}
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply {
    reply([[SUUpdatePermissionResponse alloc] initWithAutomaticUpdateChecks:NO sendSystemProfile:NO]);
}
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation { [self record:@"checking"]; }
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    [self record:[@"found-" stringByAppendingString:item.versionString]];
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {}
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    [self record:[@"not-found " stringByAppendingString:error.description]];
    acknowledgement(); exit(5);
}
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    [self record:[@"updater-error " stringByAppendingString:error.description]];
    acknowledgement(); exit(6);
}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation { [self record:@"downloading"]; }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { [self record:@"extracting"]; }
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply {
    [self record:@"ready-to-install"]; reply(SPUUserUpdateChoiceInstall);
}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {
    [self record:terminated ? @"installing-terminated" : @"installing-running"];
}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))acknowledgement {
    [self record:relaunched ? @"installed-relaunched" : @"installed"];
    acknowledgement();
}
- (void)dismissUpdateInstallation { [self record:@"dismissed"]; }
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
        Probe *probe = [Probe new];
        app.delegate = probe;
        [app run];
    }
    return 0;
}
