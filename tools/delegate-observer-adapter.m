// Preparation source only: no constructor, package filter or automatic installation.
#import "delegate-observer-install.h"
#import <os/log.h>
#include <dlfcn.h>
#include <unistd.h>
#include <stdlib.h>
#include <execinfo.h>
#include <mach/mach_time.h>
#include <stdint.h>

#ifndef SRA_DELEGATE_LOG_SUBSYSTEM
#define SRA_DELEGATE_LOG_SUBSYSTEM "local.diagnostic.delegate-observer"
#endif

static SRADelegateInstallation SRADelegateInstallationState;
static SRADelegateObserver SRADelegateState;
static os_log_t SRADelegateLog;
// Separate initialization admission protects log/event state from repeated
// initialization after callbacks become active. It is not an installed flag
// and does not serialize other libraries' method installers.
static atomic_bool SRADelegateInitializationAttempted = ATOMIC_VAR_INIT(false);

static uintptr_t SRADelegateReceiverMask;
// Process-local address token only: address reuse may reuse a token after dealloc.
// This does not identify a VPN profile or a persistent session.
static void SRADelegateLogEvent(unsigned ticket, BOOL returning, const char *kind, id receiver, SEL selector) {
    (void)selector;
    const unsigned long long token=(unsigned long long)((uintptr_t)(__bridge void *)receiver ^ SRADelegateReceiverMask);
    os_log(SRADelegateLog, "DelegateObservation seq=%u receiverToken=%llu returning=%d kind=%{public}s ticks=%llu", ticket, token, returning, kind, (unsigned long long)mach_absolute_time());
    if (returning || ticket>4) return;
    void *frames[8];
    const int count=backtrace(frames,8);
    for (int i=0;i<count;i++) {
        Dl_info info={0};
        if (!dladdr(frames[i],&info) || !info.dli_fbase || !info.dli_fname) continue;
        const char *slash=strrchr(info.dli_fname,'/');
        const char *image=slash ? slash+1 : info.dli_fname;
        const uintptr_t address=(uintptr_t)frames[i], base=(uintptr_t)info.dli_fbase;
        if(address<base)continue;
        os_log(SRADelegateLog,"DelegateFrame seq=%u receiverToken=%llu frame=%d image=%{public}s offset=%llu",ticket,token,i,image,(unsigned long long)(address-base));
    }
}
static void SRADelegateHook(id receiver, SEL selector, id argument) {
    SRADelegateInvoke(&SRADelegateState, SRADelegateLoadOriginal(&SRADelegateInstallationState), receiver, selector, argument);
}

// Must be called once on a serialized initialization path by a reviewed diagnostic
// product. An adapter object file by itself never enables observation.
BOOL SRADelegateObserverInstall(void);
BOOL SRADelegateObserverInstall(void) {
    if (!SRADelegateBeginInstall(&SRADelegateInitializationAttempted)) return NO;
    SRADelegateLog=os_log_create(SRA_DELEGATE_LOG_SUBSYSTEM, "delegate-call");
    const char *process=getprogname();
    if (!process || strcmp(process,"nesessionmanager")!=0) {
        os_log(SRADelegateLog,"DelegateObserver skipped: wrong process");
        return NO;
    }
    Class cls=objc_getClass("NESMVPNSession");
    SEL selector=sel_registerName("setDelegateInterfaceName:");
    Method method=cls ? class_getInstanceMethod(cls,selector) : NULL;
    if (!SRADelegateMethodMatches(method)) {
        os_log(SRADelegateLog,"DelegateObserver skipped: method signature mismatch");
        return NO;
    }
    typedef void (*SRAInstallHook)(Class, SEL, IMP, IMP *);
    SRAInstallHook hook=(SRAInstallHook)dlsym(RTLD_DEFAULT,"MSHookMessageEx");
    if (!hook) {
        os_log(SRADelegateLog,"DelegateObserver skipped: hook API unavailable");
        return NO;
    }
    arc4random_buf(&SRADelegateReceiverMask,sizeof(SRADelegateReceiverMask));
    atomic_init(&SRADelegateState.tickets,0);
    SRADelegateState.limit=32;
    SRADelegateState.contextEvent=SRADelegateLogEvent;
    // Deployment must serialize this target against other installers for the
    // snapshot-to-engine-return interval. Our admission is not a process-wide lock.
    if (!SRADelegateInstall(&SRADelegateInstallationState,hook,cls,selector,(IMP)SRADelegateHook)) {
        os_log_error(SRADelegateLog,"DelegateObserver install unconfirmed; replacement may be active; deployment must stop");
        return NO;
    }
    os_log(SRADelegateLog,"DelegateObserver installed; dispatch unverified; maxEvents=32");
    return YES;
}
