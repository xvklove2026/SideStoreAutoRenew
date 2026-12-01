// Isolated executable: compile the exact preparation adapter logger into this TU.
// Never calls SRADelegateObserverInstall and never loads a hook engine.
#import "delegate-observer-adapter.m"
#include <stdio.h>

static unsigned calls,errors;
static id receivers[2];
static void LogHostOriginal(id receiver,SEL selector,id argument) {
    if((receiver!=receivers[0] && receiver!=receivers[1]) ||
       selector!=@selector(setDelegateInterfaceName:) || argument || errno!=EAGAIN)errors++;
    calls++;errno=ECONNREFUSED;
}
int main(void) {
    @autoreleasepool {
        receivers[0]=[NSObject new];receivers[1]=[NSObject new];
        SRADelegateLog=os_log_create("local.diagnostic.delegate-observer","delegate-call");
        arc4random_buf(&SRADelegateReceiverMask,sizeof(SRADelegateReceiverMask));
        atomic_init(&SRADelegateState.tickets,0);
        SRADelegateState.limit=32;SRADelegateState.contextEvent=SRADelegateLogEvent;
        printf("log-host ready pid=%d delaySeconds=3 systemTargets=0\n",getpid());fflush(stdout);
        sleep(3);
        for(unsigned i=0;i<40;i++) {
            errno=EAGAIN;
            SRADelegateInvoke(&SRADelegateState,LogHostOriginal,receivers[i%2],@selector(setDelegateInterfaceName:),nil);
            if(errno!=ECONNREFUSED)errors++;
            usleep(20000);
        }
        unsigned tickets=atomic_load(&SRADelegateState.tickets);
        BOOL passed=calls==40 && errors==0 && tickets==32;
        printf("log-host passed=%d calls=%u errors=%u tickets=%u receivers=2 systemTargets=0\n",passed,calls,errors,tickets);
        return passed ? 0 : 1;
    }
}
