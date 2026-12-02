// Preparation only: no constructor, filter, deployment or mutation entry.
#include "utun-boundary-core.h"
#include <stddef.h>
// xnu-8792.81.2 bsd/sys/kern_control.h; SDK omits this header.
struct SRAControlAddress {
    uint8_t sc_len, sc_family; uint16_t ss_sysaddr;
    uint32_t sc_id, sc_unit, sc_reserved[5];
};
struct SRAControlInfo { uint32_t ctl_id; char ctl_name[96]; };
#define SRA_CTLIOCGINFO _IOWR('N', 3, struct SRAControlInfo)
#define SRA_AF_SYS_CONTROL 2
#include <sys/ioctl.h>
#include <net/if.h>
#include <string.h>
#include <unistd.h>
#include <os/log.h>
#include <dlfcn.h>

#ifndef SYSPROTO_CONTROL
#define SYSPROTO_CONTROL 2
#endif
_Static_assert(sizeof(struct SRAControlAddress) == 32, "Darwin sockaddr_ctl ABI");
_Static_assert(sizeof(struct SRAControlInfo) == 100, "Darwin ctl_info ABI");
_Static_assert(offsetof(struct SRAControlAddress, sc_id) == 4 && offsetof(struct SRAControlAddress, sc_unit) == 8, "Darwin control offsets");
_Static_assert(IFNAMSIZ == 16, "Darwin interface name ABI");
static SRAUtunBudget SRABoundaryBudget;
static SRAUtunOriginal SRABoundaryOriginal;
static os_log_t SRABoundaryLog;
static _Thread_local bool SRABoundaryInside;

static SRAUtunIdentity SRABoundaryInspect(int fd) {
    SRAUtunIdentity out = {0};
    struct SRAControlAddress peer = {0}; socklen_t size = sizeof(peer);
    if (getpeername(fd, (struct sockaddr *)&peer, &size) || size != sizeof(peer) ||
        peer.sc_family != AF_SYSTEM || peer.ss_sysaddr != SRA_AF_SYS_CONTROL || !peer.sc_unit) return out;
    struct SRAControlInfo info = {0};
    strlcpy(info.ctl_name, "com.apple.net.utun_control", sizeof(info.ctl_name));
    if (ioctl(fd, SRA_CTLIOCGINFO, &info) || info.ctl_id != peer.sc_id) return out;
    // xnu if_utun.h: UTUN_OPT_IFNAME=2, read-only on this same control fd.
    size = sizeof(out.name);
    if (getsockopt(fd, SYSPROTO_CONTROL, 2, out.name, &size) || !size || size > sizeof(out.name) ||
        !memchr(out.name, 0, size) || strncmp(out.name, "utun", 4)) return out;
    out.index = if_nametoindex(out.name);
    if (!out.index) return out;
    out.control = peer.sc_id; out.unit = peer.sc_unit; out.valid = true;
    return out;
}
static void SRABoundaryReport(unsigned ticket, SRAUtunIdentity before, SRAUtunIdentity after,
    int result, int error, socklen_t length) {
    bool stable = after.valid && before.control == after.control && before.unit == after.unit &&
        before.index == after.index && !strcmp(before.name, after.name);
    os_log(SRABoundaryLog, "UtunBoundary seq=%u interface=%{public}s index=%u control=%u unit=%u postValid=%d snapshotsMatch=%d result=%d errno=%d optionLength=%u profileAttributed=0",
        ticket, before.name, before.index, before.control, before.unit, after.valid, stable, result, error, (unsigned)length);
}
static int SRABoundaryHook(int fd, int level, int option, const void *value, socklen_t length) {
    if (SRABoundaryInside) return SRABoundaryOriginal(fd, level, option, value, length);
    int incoming = errno;
    SRABoundaryInside = true;
    errno = incoming;
    int result = SRAUtunObserve(&SRABoundaryBudget, SRABoundaryOriginal, SRABoundaryInspect,
        SRABoundaryReport, fd, level, option, value, length, level == SYSPROTO_CONTROL && option == 15);
    int saved = errno; SRABoundaryInside = false; errno = saved; return result;
}
// Test-only entry takes an explicit original; this is NOT a hook installer.
// Publication of a production original pointer requires separate engine tests.
int SRAUtunBoundaryTestInvoke(SRAUtunOriginal original, int fd, int level, int option,
    const void *value, socklen_t length);
int SRAUtunBoundaryTestInvoke(SRAUtunOriginal original, int fd, int level, int option,
    const void *value, socklen_t length) {
    if (!original || SRABoundaryOriginal) { errno = EINVAL; return -1; }
    int incoming = errno;
    SRABoundaryLog = os_log_create("com.xx.autosidestore.lockdiag", "utun-boundary");
    atomic_init(&SRABoundaryBudget.tickets, 0); SRABoundaryBudget.limit = 32;
    SRABoundaryOriginal = original;
    errno = incoming;
    int result = SRABoundaryHook(fd, level, option, value, length);
    int saved = errno; SRABoundaryOriginal = NULL; errno = saved;
    return result;
}
