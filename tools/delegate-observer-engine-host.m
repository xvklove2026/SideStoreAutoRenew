#import "delegate-observer-install.h"
#import <dispatch/dispatch.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <limits.h>

// Resolve only the bootstrap containing this executable; never cache to disk.
static NSString *EnginePath(void) {
    static const char anchor=0;
    Dl_info info={0};
    if (!dladdr(&anchor,&info) || !info.dli_fname) return nil;
    char resolved[PATH_MAX];
    if(!realpath(info.dli_fname,resolved))return nil;
    NSArray<NSString *> *parts=[@(resolved) componentsSeparatedByString:@"/"];
    for(NSUInteger i=0;i<parts.count;i++) {
        if([parts[i] hasPrefix:@".jbroot-"]) {
            NSString *root=[[parts subarrayWithRange:NSMakeRange(0,i+1)] componentsJoinedByString:@"/"];
            // The device's compatibility libsubstrate symlink has an absolute
            // /usr/lib target. Load the observed engine file directly so dyld
            // does not resolve that symlink against the system root.
            return [root stringByAppendingString:@"/usr/lib/libellekit.dylib"];
        }
    }
    return nil; // This diagnostic targets roothide only, no path guessing.
}
static atomic_uint baseCalls, priorCalls, observerCalls, badCalls;
static atomic_uint entryEvents, returnEvents;
static id expectedArgument;
static void TestEvent(unsigned ticket, BOOL returning, const char *kind) {
    if(ticket<1 || ticket>32 || strcmp(kind,"cellular")!=0)
        atomic_fetch_add(&badCalls,1);
    if(returning)atomic_fetch_add(&returnEvents,1);
    else atomic_fetch_add(&entryEvents,1);
    // Deliberately clobber errno: the wrapper must restore it on both sides.
    errno=EIO;
}
static SRADelegateOriginal baseOriginal;
static SRADelegateInstallation installation;
static SRADelegateInstallation failedInstallations[3];
static Class failureClasses[3];
static unsigned failureMode;
static SRADelegateEngine realEngine;
static id testHost;
static SRADelegateObserver state;
static atomic_uint contextEntries,contextReturns;
static void HostContextEvent(unsigned ticket,BOOL returning,const char *kind,id receiver,SEL selector) {
    if(ticket<1 || ticket>32 || strcmp(kind,"cellular") || receiver!=testHost ||
       selector!=@selector(setDelegateInterfaceName:))atomic_fetch_add(&badCalls,1);
    if(returning)atomic_fetch_add(&contextReturns,1);
    else atomic_fetch_add(&contextEntries,1);
    errno=EIO;
}
@interface SRAEngineHost : NSObject
- (void)setDelegateInterfaceName:(id)value;
@end
@implementation SRAEngineHost
- (void)setDelegateInterfaceName:(id)value {
    atomic_fetch_add(&baseCalls,1);
    if(value!=expectedArgument || errno!=EAGAIN)atomic_fetch_add(&badCalls,1);
    errno=ECONNREFUSED;
}
@end
static void Prior(id self,SEL cmd,id arg) {
    atomic_fetch_add(&priorCalls,1);
    baseOriginal(self,cmd,arg);
}
static void Observer(id self,SEL cmd,id arg) {
    atomic_fetch_add(&observerCalls,1);
    SRADelegateInvoke(&state,SRADelegateLoadOriginal(&installation),self,cmd,arg);
}
static unsigned missingEngineCalls;
static void MissingResultEngine(Class cls,SEL sel,IMP replacement,IMP *result) {
    missingEngineCalls++;
    IMP ignored=NULL;
    realEngine(cls,sel,replacement,&ignored);
    if(failureMode==2) @throw [NSException exceptionWithName:@"SRAEngineFixture" reason:nil userInfo:nil];
    *result=failureMode==1 ? replacement : NULL;
}
@interface SRAEngineFailureHost : NSObject
- (void)setDelegateInterfaceName:(id)value;
@end
@implementation SRAEngineFailureHost
- (void)setDelegateInterfaceName:(id)value {
    if(value!=expectedArgument || errno!=EAGAIN)atomic_fetch_add(&badCalls,1);
    atomic_fetch_add(&baseCalls,1);errno=ECONNREFUSED;
}
@end
static void FailureObserver(id self,SEL cmd,id arg) {
    atomic_fetch_add(&observerCalls,1);
    for(unsigned i=0;i<3;i++) if(object_getClass(self)==failureClasses[i]) {
        SRADelegateInvoke(&state,SRADelegateLoadOriginal(&failedInstallations[i]),self,cmd,arg);
        return;
    }
    atomic_fetch_add(&badCalls,1);
}
static void FailureScenario(unsigned mode) {
    const char *names[]={"SRAFailureNil","SRAFailureSelf","SRAFailureThrow"};
    Class cls=objc_allocateClassPair([NSObject class],names[mode],0);
    SEL sel=@selector(setDelegateInterfaceName:);
    Method template=class_getInstanceMethod([SRAEngineFailureHost class],sel);
    if(!cls || !class_addMethod(cls,sel,method_getImplementation(template),method_getTypeEncoding(template))) {
        atomic_fetch_add(&badCalls,1);return;
    }
    objc_registerClassPair(cls);failureClasses[mode]=cls;failureMode=mode;
    BOOL caught=NO;
    @try {
        if(SRADelegateInstall(&failedInstallations[mode],MissingResultEngine,cls,sel,(IMP)FailureObserver))
            atomic_fetch_add(&badCalls,1);
    } @catch(NSException *exception) {
        caught=[exception.name isEqualToString:@"SRAEngineFixture"];
        if(!caught)atomic_fetch_add(&badCalls,1);
    }
    if(caught!=(mode==2))atomic_fetch_add(&badCalls,1);
    if(SRADelegateInstall(&failedInstallations[mode],MissingResultEngine,cls,sel,(IMP)FailureObserver))
        atomic_fetch_add(&badCalls,1);
    errno=EAGAIN;[(id)[cls new] setDelegateInterfaceName:expectedArgument];
    if(errno!=ECONNREFUSED)atomic_fetch_add(&badCalls,1);
}
static void DelayedResultEngine(Class cls,SEL sel,IMP replacement,IMP *result) {
    IMP local=NULL;
    realEngine(cls,sel,replacement,&local);
    // Deterministically exercise the publication window, including same-thread
    // reentry. A waiting callback would deadlock here and hit the outer timeout.
    errno=EAGAIN;
    [testHost setDelegateInterfaceName:expectedArgument];
    if(errno!=ECONNREFUSED)atomic_fetch_add(&badCalls,1);
    dispatch_apply(8,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^(size_t i){
        (void)i;
        @autoreleasepool {for(unsigned j=0;j<1000;j++) {
            errno=EAGAIN;[testHost setDelegateInterfaceName:expectedArgument];
            if(errno!=ECONNREFUSED)atomic_fetch_add(&badCalls,1);
        }}
    });
    *result=local;
}
// Deterministic competing-installer interleavings, not a stress test or fix.
static SRADelegateInstallation raceInstallations[2];
static SRADelegateOriginal racePrior[2];
static Class raceClasses[2];
static id raceHost;
static unsigned raceMode,raceBase[2],raceThird[2],raceObserver[2],raceErrors;
static void RaceBase(id receiver,SEL selector,id argument) {
    if(receiver!=raceHost || selector!=@selector(setDelegateInterfaceName:) ||
       argument!=expectedArgument || errno!=EAGAIN)raceErrors++;
    raceBase[raceMode]++;errno=ECONNREFUSED;
}
static void RaceThird(id receiver,SEL selector,id argument) {
    raceThird[raceMode]++;racePrior[raceMode](receiver,selector,argument);
}
static void RaceObserver(id receiver,SEL selector,id argument) {
    raceObserver[raceMode]++;
    SRADelegateLoadOriginal(&raceInstallations[raceMode])(receiver,selector,argument);
}
static void RaceCall(void) {
    errno=EAGAIN;[raceHost setDelegateInterfaceName:expectedArgument];
    if(errno!=ECONNREFUSED)raceErrors++;
}
static void RaceEngine(Class cls,SEL selector,IMP replacement,IMP *result) {
    IMP prior=NULL,local=NULL;
    if(raceMode==0) {
        // Our wrapper has already published base. B installs before our engine.
        realEngine(cls,selector,(IMP)RaceThird,&prior);
        racePrior[0]=(SRADelegateOriginal)prior;
        if(!prior){raceErrors++;return;}
        realEngine(cls,selector,replacement,&local);
        if(local!=(IMP)RaceThird)raceErrors++;
    } else {
        // B installs after our replacement but before our result publication.
        realEngine(cls,selector,replacement,&local);
        realEngine(cls,selector,(IMP)RaceThird,&prior);
        racePrior[1]=(SRADelegateOriginal)prior;
        if(prior!=replacement){raceErrors++;return;}
    }
    // Invoke while shared original still holds the pre-engine snapshot.
    RaceCall();
    if(raceBase[raceMode]!=1 || raceObserver[raceMode]!=1 ||
       raceThird[raceMode]!=(raceMode==0 ? 0u : 1u))raceErrors++;
    *result=local;
}
static BOOL RaceScenarios(void) {
    for(unsigned mode=0;mode<2;mode++) {
        raceMode=mode;
        Class cls=objc_allocateClassPair([NSObject class],mode==0 ? "SRARaceBefore" : "SRARaceAfter",0);
        if(!cls || !class_addMethod(cls,@selector(setDelegateInterfaceName:),(IMP)RaceBase,"v@:@"))return NO;
        objc_registerClassPair(cls);raceClasses[mode]=cls;raceHost=[cls new];
        if(!SRADelegateInstall(&raceInstallations[mode],RaceEngine,cls,@selector(setDelegateInterfaceName:),(IMP)RaceObserver))return NO;
        RaceCall();
        BOOL intact=raceBase[mode]==2 && raceObserver[mode]==2 && raceThird[mode]==(mode==0 ? 1u : 2u);
        if(!intact)raceErrors++;
        printf("competition-fixture mode=%u base=%u observer=%u third=%u earlyThirdSkipped=%u finalCountsExpected=%d\n",mode,raceBase[mode],raceObserver[mode],raceThird[mode],mode==0 ? 1u : 0u,intact);
    }
    printf("competition-fixture errors=%u controlledInterleavings=2 concurrentStress=0 systemTargets=0\n",raceErrors);
    return raceErrors==0;
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if(argc>2)return 2;
        NSString *path=argc==2 ? [NSString stringWithUTF8String:argv[1]] : EnginePath();
        if(path && !path.isAbsolutePath)return 2;
        if(!path){fprintf(stderr,"engine-host: bootstrap unresolved\n");return 2;}
        void *handle=dlopen(path.fileSystemRepresentation,RTLD_NOW|RTLD_LOCAL);
        if(!handle){const char *error=dlerror();fprintf(stderr,"engine-host: engine load failed: %s\n",error ? error : "unknown dyld error");return 3;}
        typedef void (*Hook)(Class,SEL,IMP,IMP *);
        Hook hook=(Hook)dlsym(handle,"MSHookMessageEx");
        if(!hook){fprintf(stderr,"engine-host: hook symbol absent\n");return 4;}
        Class cls=[SRAEngineHost class];SEL selector=@selector(setDelegateInterfaceName:);
        Method method=class_getInstanceMethod(cls,selector);
        if(!SRADelegateMethodMatches(method))return 5;
        expectedArgument=@"pdp_ip_test";
        atomic_init(&state.tickets,0);state.limit=32;state.event=TestEvent;state.contextEvent=HostContextEvent;
        hook(cls,selector,(IMP)Prior,(IMP *)&baseOriginal);
        if(!baseOriginal)return 6;
        SRAEngineHost *host=[SRAEngineHost new];
        testHost=host;realEngine=hook;
        if(!SRADelegateInstall(&installation,DelayedResultEngine,cls,selector,(IMP)Observer))return 7;
        if(SRADelegateInstall(&installation,DelayedResultEngine,cls,selector,(IMP)Observer))return 8;
        dispatch_apply(8,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^(size_t i){
            (void)i;
            @autoreleasepool {for(unsigned j=0;j<1000;j++) {
                errno=EAGAIN;[host setDelegateInterfaceName:expectedArgument];
                if(errno!=ECONNREFUSED)atomic_fetch_add(&badCalls,1);
            }}
        });
        for(unsigned i=0;i<3;i++)FailureScenario(i);
        unsigned b=atomic_load(&baseCalls),p=atomic_load(&priorCalls),o=atomic_load(&observerCalls),e=atomic_load(&badCalls);
        unsigned entries=atomic_load(&entryEvents),returns=atomic_load(&returnEvents);
        BOOL passed=(b==16004 && p==16001 && o==16004 && e==0 && entries==32 && returns==32 && missingEngineCalls==3 && atomic_load(&contextEntries)==32 && atomic_load(&contextReturns)==32);
        printf("engine-host passed=%d base=%u prior=%u observer=%u errors=%u entries=%u returns=%u nonNilArgument=1 delayedPublicationTested=1 synchronousReentryTested=1 failureFixtures=3 engineExceptionPropagationTested=1 failureEngineCalls=%u engineInternalWindowTested=0 competingInstallerTested=0 systemTargets=0\n",passed,b,p,o,e,entries,returns,missingEngineCalls);
        printf("context-events entries=%u returns=%u receiverAndSelectorChecked=1\n",atomic_load(&contextEntries),atomic_load(&contextReturns));
        passed=RaceScenarios() && passed;
        // Do not dlclose a hook engine with active trampolines. Process exit retires this host.
        return passed ? 0 : 1;
    }
}
