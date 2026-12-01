#import "delegate-observer-core.h"
#include <stdio.h>
#include <stdlib.h>
#import <dispatch/dispatch.h>

@interface SRADelegateTestHost : NSObject
- (void)setDelegateInterfaceName:(id)value;
- (int)wrongReturn:(id)value;
- (void)wrongArgument:(int)value;
@end
@implementation SRADelegateTestHost
- (void)setDelegateInterfaceName:(__unused id)value {}
- (int)wrongReturn:(__unused id)value { return 0; }
- (void)wrongArgument:(__unused int)value {}
@end
@interface SRADelegateThrowingArgument : NSObject
@end
@implementation SRADelegateThrowingArgument
- (BOOL)isKindOfClass:(__unused Class)cls { @throw [NSException exceptionWithName:@"TestClassification" reason:nil userInfo:nil]; }
@end

static id expectedReceiver, expectedArgument;
static SEL expectedSelector;
static unsigned calls, events, failures;
static BOOL throwEvent, throwOriginal;
static const char *expectedKind;
static void Check(BOOL value) { if (!value) failures++; }
static void Original(id receiver, SEL selector, id argument) {
    calls++;
    Check(receiver == expectedReceiver && selector == expectedSelector && argument == expectedArgument);
    Check(errno == EAGAIN);
    errno = ECONNREFUSED;
    if (throwOriginal) @throw [NSException exceptionWithName:@"OriginalException" reason:nil userInfo:nil];
}
static void Event(unsigned ticket, BOOL returning, const char *kind) {
    events++;
    Check(ticket >= 1 && ticket <= 2);
    Check(returning == (events % 2 == 0));
    Check(strcmp(kind, expectedKind) == 0);
    errno = EIO;
    if (throwEvent) @throw [NSException exceptionWithName:@"EventException" reason:nil userInfo:nil];
}
static void Scenario(id argument, const char *kind, BOOL throwing) {
    SRADelegateObserver state = {.limit=2, .event=Event};
    atomic_init(&state.tickets, 0);
    calls=0; events=0; expectedArgument=argument; expectedKind=kind; throwEvent=throwing;
    for (unsigned i=0; i<5; i++) {
        errno=EAGAIN;
        SRADelegateInvoke(&state, Original, expectedReceiver, expectedSelector, argument);
        Check(errno==ECONNREFUSED);
    }
    Check(calls==5 && events==4 && atomic_load(&state.tickets)==2);
}
static atomic_uint parallelCalls, parallelFailures;
static atomic_uint entries[32], returns[32];
static void ParallelOriginal(id receiver, SEL selector, id argument) {
    atomic_fetch_add(&parallelCalls,1);
    if (receiver!=expectedReceiver || selector!=expectedSelector || argument || errno!=EAGAIN)
        atomic_fetch_add(&parallelFailures,1);
    errno=ECONNREFUSED;
}
static void ParallelEvent(unsigned ticket, BOOL returning, const char *kind) {
    if (ticket<1 || ticket>32 || strcmp(kind,"nil")) {
        atomic_fetch_add(&parallelFailures,1);
        return;
    }
    if (returning) {
        if (atomic_load(&entries[ticket-1])!=1) atomic_fetch_add(&parallelFailures,1);
        atomic_fetch_add(&returns[ticket-1],1);
    } else atomic_fetch_add(&entries[ticket-1],1);
    errno=EIO;
}
static void ParallelScenario(void) {
    SRADelegateObserver state={.limit=32,.event=ParallelEvent};
    atomic_init(&state.tickets,0);
    atomic_init(&parallelCalls,0);atomic_init(&parallelFailures,0);
    for(unsigned i=0;i<32;i++){atomic_init(&entries[i],0);atomic_init(&returns[i],0);}
    // A pointer is captured because copying a struct containing atomics is not
    // a synchronization operation. The apply call joins before state goes away.
    SRADelegateObserver *shared=&state;
    dispatch_apply(8,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^(size_t worker){
        (void)worker;
        @autoreleasepool {
            for(unsigned i=0;i<1000;i++) {
                errno=EAGAIN;
                SRADelegateInvoke(shared,ParallelOriginal,expectedReceiver,expectedSelector,nil);
                if(errno!=ECONNREFUSED)atomic_fetch_add(&parallelFailures,1);
            }
        }
    });
    Check(atomic_load(&parallelCalls)==8000 && atomic_load(&parallelFailures)==0);
    Check(atomic_load(&state.tickets)==32);
    for(unsigned i=0;i<32;i++)Check(atomic_load(&entries[i])==1 && atomic_load(&returns[i])==1);
}
@interface SRADelegateDispatchHost : NSObject
- (void)setDelegateInterfaceName:(id)value;
@end
static unsigned dispatchOriginalCalls, dispatchPriorCalls, dispatchObserverCalls;
static BOOL dispatchArgumentOK;
static IMP dispatchBase;
static SRADelegateOriginal dispatchPrevious;
static SRADelegateObserver dispatchState;
@implementation SRADelegateDispatchHost
- (void)setDelegateInterfaceName:(id)value {
    dispatchOriginalCalls++;
    dispatchArgumentOK=(value==expectedArgument && errno==EAGAIN);
    errno=ECONNREFUSED;
}
@end
static void PriorHook(id receiver,SEL selector,id argument) {
    dispatchPriorCalls++;
    ((SRADelegateOriginal)dispatchBase)(receiver,selector,argument);
}
static void ObserverHook(id receiver,SEL selector,id argument) {
    dispatchObserverCalls++;
    SRADelegateInvoke(&dispatchState,dispatchPrevious,receiver,selector,argument);
}
static void DispatchScenario(void) {
    SEL selector=@selector(setDelegateInterfaceName:);
    Method method=class_getInstanceMethod([SRADelegateDispatchHost class],selector);
    Check(SRADelegateMethodMatches(method));
    dispatchBase=method_setImplementation(method,(IMP)PriorHook);
    dispatchPrevious=(SRADelegateOriginal)method_setImplementation(method,(IMP)ObserverHook);
    atomic_init(&dispatchState.tickets,0);
    dispatchState.limit=0;dispatchState.event=NULL;
    expectedArgument=@"en0";
    SRADelegateDispatchHost *host=[SRADelegateDispatchHost new];
    errno=EAGAIN;
    [host setDelegateInterfaceName:expectedArgument];
    Check(dispatchOriginalCalls==1 && dispatchPriorCalls==1 && dispatchObserverCalls==1);
    Check(dispatchArgumentOK && errno==ECONNREFUSED);
    // Restore the exact previous chain in reverse order in this isolated host.
    Check(method_setImplementation(method,(IMP)dispatchPrevious)==(IMP)ObserverHook);
    Check(method_setImplementation(method,dispatchBase)==(IMP)PriorHook);
}
static void InstallAdmissionScenario(void) {
    atomic_bool attempted;atomic_init(&attempted,false);
    atomic_uint winners;atomic_init(&winners,0);
    atomic_bool *sharedAttempt=&attempted;atomic_uint *sharedWinners=&winners;
    dispatch_apply(64,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^(size_t i){
        (void)i;
        if(SRADelegateBeginInstall(sharedAttempt))atomic_fetch_add(sharedWinners,1);
    });
    Check(atomic_load(&winners)==1 && !SRADelegateBeginInstall(&attempted));
}
static SRADelegateObserver contextState;
static id contextReceivers[2];
static uintptr_t contextSeen[32];
static atomic_uint contextEntries[32],contextReturns[32],contextCalls,contextErrors;
static atomic_bool contextNested;
static void ContextOriginal(id receiver,SEL selector,id argument) {
    if((receiver!=contextReceivers[0] && receiver!=contextReceivers[1]) ||
       selector!=@selector(setDelegateInterfaceName:) || argument || errno!=EAGAIN)
        atomic_fetch_add(&contextErrors,1);
    atomic_fetch_add(&contextCalls,1);errno=ECONNREFUSED;
}
static void ContextEvent(unsigned ticket,BOOL returning,const char *kind,id receiver,SEL selector) {
    if(ticket<1 || ticket>32){atomic_fetch_add(&contextErrors,1);return;}
    unsigned i=ticket-1;
    if(strcmp(kind,"nil") || selector!=@selector(setDelegateInterfaceName:))atomic_fetch_add(&contextErrors,1);
    uintptr_t identity=(uintptr_t)(__bridge void *)receiver;
    if(returning) {
        if(contextSeen[i]!=identity || atomic_load(&contextEntries[i])!=1)atomic_fetch_add(&contextErrors,1);
        atomic_fetch_add(&contextReturns[i],1);
    } else {
        contextSeen[i]=identity;atomic_fetch_add(&contextEntries[i],1);
        if(!atomic_exchange(&contextNested,true)) {
            errno=EAGAIN;
            SRADelegateInvoke(&contextState,ContextOriginal,contextReceivers[1],selector,nil);
            if(errno!=ECONNREFUSED)atomic_fetch_add(&contextErrors,1);
        }
    }
    errno=EIO;
}
static void ContextScenario(void) {
    contextReceivers[0]=[NSObject new];contextReceivers[1]=[NSObject new];
    contextState.limit=32;contextState.contextEvent=ContextEvent;
    atomic_init(&contextState.tickets,0);
    dispatch_apply(8,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^(size_t worker){
        @autoreleasepool { for(unsigned i=0;i<1000;i++) {
            errno=EAGAIN;
            SRADelegateInvoke(&contextState,ContextOriginal,contextReceivers[worker%2],@selector(setDelegateInterfaceName:),nil);
            if(errno!=ECONNREFUSED)atomic_fetch_add(&contextErrors,1);
        }}
    });
    Check(atomic_load(&contextCalls)==8001 && atomic_load(&contextErrors)==0);
    Check(atomic_load(&contextState.tickets)==32);
    for(unsigned i=0;i<32;i++)Check(atomic_load(&contextEntries[i])==1 && atomic_load(&contextReturns[i])==1);
}
int main(void) {
    @autoreleasepool {
        expectedReceiver=[SRADelegateTestHost new];
        expectedSelector=@selector(setDelegateInterfaceName:);
        Class cls=[SRADelegateTestHost class];
        Check(SRADelegateMethodMatches(class_getInstanceMethod(cls, expectedSelector)));
        Check(!SRADelegateMethodMatches(class_getInstanceMethod(cls, @selector(wrongReturn:))));
        Check(!SRADelegateMethodMatches(class_getInstanceMethod(cls, @selector(wrongArgument:))));
        Check(!SRADelegateMethodMatches(NULL));
        Scenario(nil,"nil",NO);
        Scenario(@"en0","wifi",NO);
        Scenario(@"pdp_ip0","cellular",NO);
        Scenario(@"utun5","other",NO);
        Scenario([NSObject new],"non-string",NO);
        Scenario(@"en0","wifi",YES);
        Scenario([SRADelegateThrowingArgument new],"classification-exception",NO);
        SRADelegateObserver disabled={.limit=0,.event=Event}; atomic_init(&disabled.tickets,0);
        calls=0;events=0;expectedArgument=nil;errno=EAGAIN;
        SRADelegateInvoke(&disabled,Original,expectedReceiver,expectedSelector,nil);
        Check(calls==1 && events==0 && errno==ECONNREFUSED);
        throwOriginal=YES;calls=0;errno=EAGAIN;BOOL caught=NO;
        @try { SRADelegateInvoke(&disabled,Original,expectedReceiver,expectedSelector,nil); }
        @catch (NSException *e) { caught=[e.name isEqualToString:@"OriginalException"]; }
        Check(caught && calls==1);
        ParallelScenario();
        DispatchScenario();
        InstallAdmissionScenario();
        ContextScenario();
        printf("delegate-core failures=%u sequentialScenarios=9 signatureChecks=4 parallelCalls=8000 contextCalls=8001 contextNested=1 objcDispatchChain=1 installAdmissionAttempts=64 substrateInstallationTested=0\n",failures);
        return failures ? EXIT_FAILURE : EXIT_SUCCESS;
    }
}
