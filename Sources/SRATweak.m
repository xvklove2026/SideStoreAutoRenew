#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "SRACommon.h"
#import "SRADirect.h"
#import "SRARelay.h"
#import "SRACellular.h"

// Enable the Wi-Fi relay while preserving SideStore's native cellular classification.
static const BOOL SRANativeTransportTrial = NO;
static int SRARequestToken, SRAStatusToken, SRADiagnosticToken, SRAPhaseToken, SRAModeToken;
static BOOL SRASilentRequest(void) {
    uint64_t mode = 0;
    notify_get_state(SRAModeToken, &mode);
    uint64_t request = 0;
    notify_get_state(SRARequestToken, &request);
    return request != 0 && mode == request;
}
static void SRAPublishPhase(SRARefreshPhase phase, NSInteger code) {
    uint64_t value = ((uint64_t)(uint32_t)(int32_t)code << 32) | phase;
    notify_set_state(SRAPhaseToken, value);
    notify_post(SRA_PHASE);
    os_log(SRALog(), "Refresh phase=%u code=%ld build=%{public}s", (unsigned)phase, (long)code, APELIN_BUILD_ID);
}
static BOOL SRABusy;
static uint64_t SRAHandled;
static NSDate *SRAStarted;
static UIBackgroundTaskIdentifier SRABackground;
static NSTimer *SRATimer;
static uint64_t SRAActiveRequest;
static NSTimeInterval SRAForegroundSince;
static uint64_t SRAWaitingRequest;
static NSTimeInterval SRAWaitStarted;
static BOOL SRAWaitScheduled;
static void SRAHandleRequest(void);

// SideStore's Refresh All UI action lives on MyAppsViewController.
static UIViewController *SRAFindViewController(UIViewController *root, NSString *className) {
    if ([NSStringFromClass(root.class) isEqualToString:className]) return root;
    UIViewController *presented = root.presentedViewController;
    if (presented) {
        UIViewController *found = SRAFindViewController(presented, className);
        if (found) return found;
    }
    for (UIViewController *child in root.childViewControllers) {
        UIViewController *found = SRAFindViewController(child, className);
        if (found) return found;
    }
    return nil;
}
static UIViewController *SRAMyAppsController(UIApplication *application) {
    for (UIScene *scene in application.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha <= 0) continue;
            UIViewController *root = window.rootViewController;
            if (!root) continue;
            UIViewController *found = SRAFindViewController(root, @"MyAppsViewController");
            if (found) return found;
        }
    }
    return nil;
}
static void SRASelectMyApps(UIViewController *controller) {
    UITabBarController *tabs = controller.tabBarController;
    if (!tabs) return;
    UIViewController *destination = controller;
    while (destination.parentViewController && destination.parentViewController != tabs)
        destination = destination.parentViewController;
    if (![tabs.viewControllers containsObject:destination]) return;
    if (tabs.selectedViewController != destination) tabs.selectedViewController = destination;
    UINavigationController *navigation = controller.navigationController;
    if ([navigation.viewControllers containsObject:controller])
        [navigation popToViewController:controller animated:NO];
}

// A foreground grace period prevents calling the UI action during cold launch.
// This is a timing guard, not proof that Minimuxer or its tunnel is ready.
static void SRARetryAfterLaunch(void) {
    if (SRAWaitScheduled) return;
    SRAWaitScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        SRAWaitScheduled = NO;
        SRAHandleRequest();
    });
}

static BOOL SRAIsSideStoreProcess(void) {
    // Match the executable selected by our injection filter, independent of signing ID.
    return [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleExecutable"] isEqualToString:@"SideStore"];
}

static void SRAReport(SRAStatus status) {
    notify_set_state(SRAStatusToken, status);
    notify_post(SRA_STATUS);
    os_log(SRALog(), "Renewal state=%llu build=%{public}s", (unsigned long long)status, APELIN_BUILD_ID);
}
static void SRAFinish(SRAStatus status) {
    SRAReport(status);
    SRABusy = NO;
    if (SRABackground != UIBackgroundTaskInvalid) {
        [UIApplication.sharedApplication endBackgroundTask:SRABackground];
        SRABackground = UIBackgroundTaskInvalid;
    }
}
static void SRAHandleRequest(void) {
    uint64_t request = 0;
    notify_get_state(SRARequestToken, &request);
    NSTimeInterval age = NSDate.date.timeIntervalSince1970 - request / 1000.0;
    uint64_t persisted = (uint64_t)[[NSUserDefaults.standardUserDefaults objectForKey:@"SRAAutoRenew.lastRequest"] unsignedLongLongValue];
    if (!request || request <= MAX(SRAHandled, persisted) || age < -60 || age > 600 || SRABusy) return;
    NSTimeInterval uptime = NSProcessInfo.processInfo.systemUptime;
    if (SRAWaitingRequest != request) {
        SRAWaitingRequest = request;
        SRAWaitStarted = uptime;
        SRAPublishPhase(SRARefreshPhaseLaunchWaiting, -1);
    }
    UIApplication *application = UIApplication.sharedApplication;
    if (SRASilentRequest()) {
        if (!application.delegate) {
            if (uptime - SRAWaitStarted < 20.0) { SRARetryAfterLaunch(); return; }
            SRAHandled = request;
            [NSUserDefaults.standardUserDefaults setObject:@(request) forKey:@"SRAAutoRenew.lastRequest"];
            SRAPublishPhase(SRARefreshPhaseUnsupported, -1);
            SRAReport(SRAStatusUnsupported);
            return;
        }
        SEL fetch = @selector(application:performFetchWithCompletionHandler:);
        if (![application.delegate respondsToSelector:fetch]) {
            SRAHandled = request;
            [NSUserDefaults.standardUserDefaults setObject:@(request) forKey:@"SRAAutoRenew.lastRequest"];
            SRAPublishPhase(SRARefreshPhaseUnsupported, -1);
            SRAReport(SRAStatusUnsupported);
            return;
        }
        SRAHandled = request;
        [NSUserDefaults.standardUserDefaults setObject:@(request) forKey:@"SRAAutoRenew.lastRequest"];
        SRAActiveRequest = request;
        SRABusy = YES;
        SRAReport(SRAStatusRunning);
        SRABackground = [application beginBackgroundTaskWithName:@"SRASilentFetch" expirationHandler:^{
            if (SRABusy && SRAActiveRequest == request) {
                SRAPublishPhase(SRARefreshPhaseTimedOut, -1);
                SRAFinish(SRAStatusUnconfirmed);
            }
        }];
        if (SRABackground == UIBackgroundTaskInvalid) {
            SRAPublishPhase(SRARefreshPhaseTimedOut, -1);
            SRAFinish(SRAStatusUnconfirmed);
            return;
        }
        SRAPublishPhase(SRARefreshPhaseSilentInvoked, -1);
        os_log(SRALog(), "Silent background fetch invoked state=%ld build=%{public}s", (long)application.applicationState, APELIN_BUILD_ID);
        [application.delegate application:application performFetchWithCompletionHandler:^(UIBackgroundFetchResult result) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!SRABusy || SRAActiveRequest != request) return;
                // SideStore calls this for source fetching, before app renewal finishes.
                // Keep the background budget until expiration/deadline; never claim renewal success.
                SRAPublishPhase(SRARefreshPhaseSilentFetchReturned, result);
                os_log(SRALog(), "Silent fetch callback=%ld is not renewal completion build=%{public}s", (long)result, APELIN_BUILD_ID);
            });
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (SRABusy && SRAActiveRequest == request) {
                SRAPublishPhase(SRARefreshPhaseTimedOut, -1);
                SRAFinish(SRAStatusUnconfirmed);
            }
        });
        return;
    }
    BOOL active = application.applicationState == UIApplicationStateActive;
    if (active && SRAForegroundSince == 0) SRAForegroundSince = uptime;
    if (!active) SRAForegroundSince = 0;
    BOOL settled = active && application.delegate != nil && SRAForegroundSince > 0 &&
        uptime - SRAForegroundSince >= 12.0;
    if (!settled) {
        if (uptime - SRAWaitStarted < 60.0) {
            SRARetryAfterLaunch();
            return;
        }
        SRAHandled = request;
        [NSUserDefaults.standardUserDefaults setObject:@(request) forKey:@"SRAAutoRenew.lastRequest"];
        SRAPublishPhase(SRARefreshPhaseLaunchTimedOut, -1);
        SRAReport(SRAStatusUnconfirmed);
        return;
    }
    SRAPublishPhase(SRARefreshPhaseReceived, -1);
    UIViewController *myAppsController = SRAMyAppsController(application);
    SEL refreshAll = NSSelectorFromString(@"refreshAllApps:");
    if (!myAppsController || ![myAppsController respondsToSelector:refreshAll]) {
        if (uptime - SRAWaitStarted < 60.0) {
            SRARetryAfterLaunch();
            return;
        }
        SRAHandled = request;
        [NSUserDefaults.standardUserDefaults setObject:@(request) forKey:@"SRAAutoRenew.lastRequest"];
        SRAPublishPhase(SRARefreshPhaseUnsupported, -1);
        SRAReport(SRAStatusUnsupported);
        return;
    }

    SRASelectMyApps(myAppsController);
    [myAppsController loadViewIfNeeded];
    BOOL visible = myAppsController.viewIfLoaded.window != nil &&
        (!myAppsController.navigationController || myAppsController.navigationController.topViewController == myAppsController);
    for (UIViewController *ancestor = myAppsController; ancestor; ancestor = ancestor.parentViewController) {
        if (ancestor.presentedViewController || ancestor.isBeingPresented || ancestor.isBeingDismissed || ancestor.transitionCoordinator)
            visible = NO;
    }
    if (!visible) {
        if (uptime - SRAWaitStarted < 60.0) { SRARetryAfterLaunch(); return; }
        SRAHandled = request;
        [NSUserDefaults.standardUserDefaults setObject:@(request) forKey:@"SRAAutoRenew.lastRequest"];
        SRAPublishPhase(SRARefreshPhaseLaunchTimedOut, -1);
        SRAReport(SRAStatusUnconfirmed);
        return;
    }
    SRAHandled = request;
    [NSUserDefaults.standardUserDefaults setObject:@(request) forKey:@"SRAAutoRenew.lastRequest"];
    SRAActiveRequest = request;
    SRABusy = YES;
    SRAReport(SRAStatusRunning);
    SRABackground = [application beginBackgroundTaskWithName:@"SRARefreshAllUI" expirationHandler:^{
        if (SRABusy && SRAActiveRequest == request) SRAFinish(SRAStatusUnconfirmed);
    }];
    SRAPublishPhase(SRARefreshPhaseHandling, -1);
    UIBarButtonItem *sender = [[UIBarButtonItem alloc] initWithTitle:@"Refresh All" style:UIBarButtonItemStylePlain target:nil action:nil];
    ((void (*)(id, SEL, id))objc_msgSend)(myAppsController, refreshAll, sender);
    SRAPublishPhase(SRARefreshPhaseUIInvoked, -1);
    os_log(SRALog(), "SideStore My Apps Refresh All action invoked build=%{public}s", APELIN_BUILD_ID);
    // The UI action owns its refresh group and presents its own errors. This
    // tweak has no completion callback for that operation, so never report success here.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (SRABusy && SRAActiveRequest == request) SRAFinish(SRAStatusUnconfirmed);
    });
}

static BOOL SRAIsLocked(void) {
    Class lockClass = NSClassFromString(@"SBLockScreenManager");
    SEL shared = NSSelectorFromString(@"sharedInstance");
    SEL locked = NSSelectorFromString(@"isUILocked");
    if (![lockClass respondsToSelector:shared]) return YES;
    id manager = ((id (*)(id, SEL))objc_msgSend)(lockClass, shared);
    if (![manager respondsToSelector:locked]) return YES;
    return ((BOOL (*)(id, SEL))objc_msgSend)(manager, locked);
}
static void SRAStartRequest(NSDate *slot) {
    if (SRAStarted && -SRAStarted.timeIntervalSinceNow < 240) return;
    if (SRAIsLocked()) {
        if ([SRARead(@"lastStatus", @0) unsignedLongLongValue] != SRAStatusLocked)
            SRAWrite(@"lastStatus", @(SRAStatusLocked));
        return;
    }
    if (!SRANativeTransportTrial) SRAStartRelayServer();
    uint64_t request = (uint64_t)(NSDate.date.timeIntervalSince1970 * 1000);
    SRAStarted = NSDate.date;
    SRAWrite(@"lastStatus", @(SRAStatusRequested));
    SRAWrite(@"lastRefreshPhase", @(SRARefreshPhaseWaiting));
    SRAWrite(@"lastRefreshCode", @(-1));
    SRAWrite(@"lastPhaseTime", @(NSDate.date.timeIntervalSince1970));
    notify_set_state(SRAPhaseToken, ((uint64_t)UINT32_MAX << 32) | SRARefreshPhaseWaiting);
    SRAWrite(@"lastConnectionError", nil);
    SRAWrite(@"lastConnectionStage", nil);
    notify_set_state(SRADiagnosticToken, 0);
    SRAWrite(@"lastAttempt", @(NSDate.date.timeIntervalSince1970));
    if (slot) SRAWrite(@"lastSlot", @(slot.timeIntervalSince1970));
    BOOL silent = [SRARead(@"silentMode", @NO) boolValue];
    notify_set_state(SRAModeToken, silent ? request : 0);
    notify_set_state(SRARequestToken, request);
    notify_set_state(SRAStatusToken, SRAStatusRequested);
    if (silent) {
        Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
        SEL shared = NSSelectorFromString(@"defaultWorkspace");
        SEL find = NSSelectorFromString(@"applicationsAvailableForHandlingURLScheme:");
        id workspace = [workspaceClass respondsToSelector:shared] ? ((id (*)(id, SEL))objc_msgSend)(workspaceClass, shared) : nil;
        NSArray *apps = [workspace respondsToSelector:find] ? ((id (*)(id, SEL, id))objc_msgSend)(workspace, find, @"sidestore") : nil;
        id proxy = apps.count == 1 ? apps.firstObject : nil;
        SEL bundleURLSelector = NSSelectorFromString(@"bundleURL");
        SEL identifierSelector = NSSelectorFromString(@"applicationIdentifier");
        NSURL *bundleURL = [proxy respondsToSelector:bundleURLSelector] ? ((id (*)(id, SEL))objc_msgSend)(proxy, bundleURLSelector) : nil;
        NSBundle *bundle = bundleURL ? [NSBundle bundleWithURL:bundleURL] : nil;
        NSString *identifier = [proxy respondsToSelector:identifierSelector] ? ((id (*)(id, SEL))objc_msgSend)(proxy, identifierSelector) : nil;
        SEL launch = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
        UIApplication *application = UIApplication.sharedApplication;
        NSMethodSignature *signature = [application methodSignatureForSelector:launch];
        BOOL compatible = signature.numberOfArguments == 4 && signature.methodReturnLength == sizeof(BOOL);
        if (![[bundle objectForInfoDictionaryKey:@"CFBundleExecutable"] isEqualToString:@"SideStore"] ||
            !identifier.length || ![application respondsToSelector:launch] || !compatible) {
            SRAWrite(@"lastStatus", @(SRAStatusOpenFailed));
            return;
        }
        BOOL launched = ((BOOL (*)(id, SEL, id, BOOL))objc_msgSend)(application, launch, identifier, YES);
        os_log(SRALog(), "Silent background launch accepted=%d build=%{public}s", launched, APELIN_BUILD_ID);
        if (!launched) {
            SRAWrite(@"lastStatus", @(SRAStatusOpenFailed));
            return;
        }
        notify_post(SRA_REQUEST);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ notify_post(SRA_REQUEST); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            uint64_t current = 0; notify_get_state(SRARequestToken, &current);
            NSInteger status = [SRARead(@"lastStatus", @0) integerValue];
            if (current == request && (status == SRAStatusRequested || status == SRAStatusRunning))
                SRAWrite(@"lastStatus", @(SRAStatusUnconfirmed));
        });
        return;
    }
    // LaunchServices chooses the app currently registered for this scheme.
    SEL open = NSSelectorFromString(@"openURL:options:completionHandler:");
    NSURL *url = [NSURL URLWithString:@"sidestore://sra-refresh"];
    if (![UIApplication.sharedApplication respondsToSelector:open]) {
        SRAWrite(@"lastStatus", @(SRAStatusOpenFailed)); return;
    }
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
        if (!success) { SRAWrite(@"lastStatus", @(SRAStatusOpenFailed)); return; }
        notify_post(SRA_REQUEST);
        // Cold launch: the SideStore constructor also reads pending notify state.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            notify_post(SRA_REQUEST);
        });
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        uint64_t current = 0; notify_get_state(SRARequestToken, &current);
        NSInteger status = [SRARead(@"lastStatus", @0) integerValue];
        if (current == request && (status == SRAStatusRequested || status == SRAStatusRunning))
            SRAWrite(@"lastStatus", @(SRAStatusUnconfirmed));
    });
}
static void SRATick(void) {
    if (![SRARead(@"enabled", @NO) boolValue]) return;
    NSDate *now = NSDate.date;
    NSDate *slot = SRAScheduledDate(now, -1, YES);
    NSTimeInterval enabledAt = [SRARead(@"scheduleChangedAt", @(now.timeIntervalSince1970)) doubleValue];
    NSTimeInterval consumed = [SRARead(@"lastSlot", @0) doubleValue];
    if (!slot || [now timeIntervalSinceDate:slot] > 86400 || slot.timeIntervalSince1970 < enabledAt || slot.timeIntervalSince1970 <= consumed) return;
    SRAStartRequest(slot);
}
__attribute__((constructor)) static void SRAInitialize(void) {
    SRABackground = UIBackgroundTaskInvalid;
    if (SRAIsSideStoreProcess()) {
        // Keep real network classification, but use the ordinary in-app refresh
        // path instead of CellularRefreshManager's external data-toggle shortcuts.
        SRAInstallNoShortcutClient();
        SRAInstallDirectConnection();
        os_log(SRALog(), "Wi-Fi relay/in-app no-shortcut policy initialized build=%{public}s", APELIN_BUILD_ID);
    }
    os_log(SRALog(), "ApelinLoaded %{public}s", APELIN_BUILD_ID);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        BOOL springboard = [bundle isEqualToString:@"com.apple.springboard"];
        notify_register_check(SRA_REQUEST, &SRARequestToken);
        notify_register_check(SRA_DIAGNOSTIC, &SRADiagnosticToken);
        notify_register_check(SRA_PHASE, &SRAPhaseToken);
        notify_register_check(SRA_MODE, &SRAModeToken);
        if (springboard) {
            if (!SRANativeTransportTrial) SRAStartRelayServer();
            static int phaseListener;
            notify_register_dispatch(SRA_PHASE, &phaseListener, dispatch_get_main_queue(), ^(int token) {
                uint64_t phase = 0; notify_get_state(SRAPhaseToken, &phase);
                SRAWrite(@"lastRefreshPhase", @((uint32_t)phase));
                SRAWrite(@"lastRefreshCode", @((int32_t)(phase >> 32)));
                SRAWrite(@"lastPhaseTime", @(NSDate.date.timeIntervalSince1970));
            });
            notify_register_dispatch(SRA_STATUS, &SRAStatusToken, dispatch_get_main_queue(), ^(int token) {
                uint64_t status = 0; notify_get_state(token, &status);
                if (status == SRAStatusDirectUnavailable) {
                    uint64_t diagnostic = 0; notify_get_state(SRADiagnosticToken, &diagnostic);
                    SRAWrite(@"lastConnectionError", @((uint32_t)diagnostic));
                    SRAWrite(@"lastConnectionStage", @((uint32_t)(diagnostic >> 32)));
                }
                SRAWrite(@"lastStatus", @(status));
                SRAWrite(@"lastResponse", @(NSDate.date.timeIntervalSince1970));
            });
            static int changedToken, manualToken;
            notify_register_dispatch(SRA_CHANGED, &changedToken, dispatch_get_main_queue(), ^(int token) { SRATick(); });
            notify_register_dispatch(SRA_MANUAL, &manualToken, dispatch_get_main_queue(), ^(int token) { SRAStartRequest(nil); });
            SRATimer = [NSTimer scheduledTimerWithTimeInterval:20 repeats:YES block:^(NSTimer *timer) { SRATick(); }];
            SRATimer.tolerance = 2;
            [NSRunLoop.mainRunLoop addTimer:SRATimer forMode:NSRunLoopCommonModes];
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationSignificantTimeChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { SRATick(); }];
            SRATick();
        } else if (SRAIsSideStoreProcess()) {
            notify_register_check(SRA_STATUS, &SRAStatusToken);
            // Observe the same signal with a separate token: keep the state token.
            static int listenerToken;
            notify_register_dispatch(SRA_REQUEST, &listenerToken, dispatch_get_main_queue(), ^(int token) { SRAHandleRequest(); });
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                SRAForegroundSince = NSProcessInfo.processInfo.systemUptime;
                SRAHandleRequest();
            }];
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                SRAForegroundSince = 0;
            }];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SRAHandleRequest(); });
        }
    });
}
