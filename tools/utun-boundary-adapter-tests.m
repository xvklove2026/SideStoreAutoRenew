// Include the actual adapter with injected GET operations. No real socket calls.
#include <sys/socket.h>
#include <net/if.h>
#include <sys/ioctl.h>
#include <stdarg.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>
static unsigned scenario, peers, controls, names, indexes, originals;
static int fakePeer(int fd, struct sockaddr *address, socklen_t *size);
static int fakeIoctl(int fd, unsigned long operation, ...);
static int fakeGet(int fd, int level, int option, void *value, socklen_t *size);
static unsigned fakeIndex(const char *name);
#define getpeername fakePeer
#define ioctl fakeIoctl
#define getsockopt fakeGet
#define if_nametoindex fakeIndex
#include "utun-boundary-adapter.m"
#undef getpeername
#undef ioctl
#undef getsockopt
#undef if_nametoindex
static int fakePeer(int fd, struct sockaddr *address, socklen_t *size) {
    assert(fd == 17 && *size == 32); ++peers;
    struct SRAControlAddress peer = {.sc_len=32, .sc_family=AF_SYSTEM,
        .ss_sysaddr=2, .sc_id=4, .sc_unit=6};
    if (scenario == 1) { errno=EBADF; return -1; }
    if (scenario == 2) *size=31;
    if (scenario == 3) peer.sc_family=AF_INET;
    if (scenario == 4) peer.ss_sysaddr=1;
    if (scenario == 5) peer.sc_unit=0;
    memcpy(address,&peer,sizeof(peer)); return 0;
}
static int fakeIoctl(int fd, unsigned long operation, ...) {
    assert(fd==17 && operation==SRA_CTLIOCGINFO); ++controls;
    va_list args; va_start(args,operation);
    struct SRAControlInfo *info=va_arg(args,struct SRAControlInfo *); va_end(args);
    assert(!strcmp(info->ctl_name,"com.apple.net.utun_control"));
    if(scenario==6) {errno=ENOTTY;return -1;}
    info->ctl_id=scenario==7 ? 5 : 4; return 0;
}
static int fakeGet(int fd, int level, int option, void *value, socklen_t *size) {
    assert(fd==17 && level==2 && option==2 && *size==16); ++names;
    if(scenario==8) {errno=EINVAL;return -1;}
    memcpy(value,"utun5",6); *size=6;
    if(scenario==9)*size=0;
    if(scenario==10)*size=17;
    if(scenario==11){memset(value,'x',16);*size=16;}
    if(scenario==12)memcpy(value,"other",6);
    return 0;
}
static unsigned fakeIndex(const char *name) {
    assert(!strcmp(name,"utun5")); ++indexes; return scenario==13 ? 0 : 19;
}
static int fakeOriginal(int fd,int level,int option,const void *value,socklen_t length) {
    assert(fd==17 && level==2 && option==15 && value==(const void *)1 && length==99);
    assert(errno==EAGAIN); ++originals; errno=EINTR;return 0;
}
int main(void) {
    for(scenario=0;scenario<14;scenario++) {
        peers=controls=names=indexes=originals=0;
        SRAUtunIdentity identity=SRABoundaryInspect(17);
        assert(identity.valid==(scenario==0));
        assert(peers==1);
        assert(controls==(scenario>=1 && scenario<=5 ? 0u : 1u));
        assert(names==(scenario>=1 && scenario<=7 ? 0u : 1u));
        assert(indexes==(scenario==0 || scenario==13 ? 1u : 0u));
        errno=EAGAIN;
        assert(SRAUtunBoundaryTestInvoke(fakeOriginal,17,2,15,(const void *)1,99)==0);
        assert(errno==EINTR && originals==1);
    }
    puts("utun-adapter: 14 identity scenarios and 14 exact-adapter invocations passed; realSocketCalls=0 writes=0");
    return 0;
}
