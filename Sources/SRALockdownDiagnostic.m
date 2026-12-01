// Independent VPN delegate diagnostic. Uses the tested observation/installation code.
// Deployment still requires exclusion against competing method installers.
#define SRA_DELEGATE_LOG_SUBSYSTEM "com.xx.autosidestore.lockdiag"
#import "../tools/delegate-observer-adapter.m"

#ifndef APELIN_BUILD_ID
#error APELIN_BUILD_ID must identify the reviewed diagnostic build
#endif

__attribute__((constructor)) static void SRAInstallVPNDelegateDiagnostic(void) {
    @autoreleasepool {
        BOOL confirmed=SRADelegateObserverInstall();
        os_log(SRADelegateLog,"ApelinLoaded %{public}s vpn-delegate installConfirmed=%d dispatchVerified=0 maxReports=32",APELIN_BUILD_ID,confirmed);
    }
}
