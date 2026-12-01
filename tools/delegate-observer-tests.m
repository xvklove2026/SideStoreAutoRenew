#import "delegate-observer-core.h"
#include <stdio.h>
#include <stdlib.h>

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
        printf("delegate-core failures=%u scenarios=9 signatureChecks=4\n",failures);
        return failures ? EXIT_FAILURE : EXIT_SUCCESS;
    }
}
