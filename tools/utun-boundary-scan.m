// Read-only in-process snapshot. No constructor, fd transfer or interface writes.
#include "utun-boundary-adapter.m"
#include "probe-proc-info.h"
#include <stdlib.h>
#include <stdio.h>

// Caller schedules off the main thread. This scans only the current process.
// Metadata snapshots are not fd ownership or VPN profile attribution.
int SRAUtunScanCurrentProcess(void);
int SRAUtunScanCurrentProcess(void) {
    int incoming = errno;
    os_log_t log = os_log_create("com.xx.autosidestore.lockdiag", "utun-snapshot");
    const int capacity = 65536;
    struct proc_fdinfo *fds = calloc(1, capacity);
    if (!fds) { errno = incoming; return -1; }
    int count = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, fds, capacity);
    if (count <= 0 || count >= capacity || count % sizeof(*fds)) {
        os_log_error(log, "UtunSnapshotError stage=list count=%d errno=%d", count, errno);
        free(fds); errno = incoming; return -1;
    }
    unsigned matches = 0, candidates = 0, invalid = 0;
    for (size_t i = 0; i < (size_t)count / sizeof(*fds); i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo info = {0};
        int fd = (int)fds[i].proc_fd;
        int got = proc_pidfdinfo(getpid(), fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info));
        if (got != sizeof(info) || info.psi.soi_kind != 6 || info.psi.soi_family != AF_SYSTEM) continue;
        // proc_info kern_ctl_info: six u32 fields followed by controller name.
        const char expected[] = "com.apple.net.utun_control";
        char name[sizeof(expected)] = {0};
        memcpy(name, (const char *)&info.psi.soi_proto + 6 * sizeof(uint32_t), sizeof(name));
        if (memcmp(name, expected, sizeof(expected))) continue;
        ++candidates;
        SRAUtunIdentity identity = SRABoundaryInspect(fd);
        if (!identity.valid) { ++invalid; continue; }
        ++matches;
        os_log(log, "UtunSnapshot pid=%d fd=%d interface=%{public}s index=%u control=%u unit=%u profileAttributed=0 readOnly=1", getpid(), fd, identity.name, identity.index, identity.control, identity.unit);
    }
    os_log(log, "UtunSnapshotSummary pid=%d candidates=%u valid=%u invalid=%u readOnly=1", getpid(), candidates, matches, invalid);
    free(fds); errno = incoming; return (int)matches;
}
#ifdef SRA_UTUN_SCAN_HOST
int main(void) {
    int result = SRAUtunScanCurrentProcess();
    printf("utun-scan currentProcess=%d valid=%d interfaceWrites=0 foreignDescriptors=0\n", getpid(), result);
    return result < 0 ? 1 : 0;
}
#endif
