// Read-only in-process snapshot. No constructor, fd transfer or interface writes.
#include "utun-boundary-adapter.m"
#include "probe-proc-info.h"
#include <stdlib.h>
#include <stdio.h>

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
    unsigned sockets = 0, readFailures = 0, controls = 0;
    int firstReadError = 0, firstReadSize = 0;
    for (size_t i = 0; i < (size_t)count / sizeof(*fds); i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo info = {0};
        int fd = (int)fds[i].proc_fd;
        ++sockets;
        errno = 0;
        int got = proc_pidfdinfo(getpid(), fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info));
        if (got != sizeof(info)) {
            if (!readFailures) { firstReadError = errno; firstReadSize = got; }
            ++readFailures;
            continue;
        }
        if (info.psi.soi_kind != SOCKINFO_KERN_CTL || info.psi.soi_family != AF_SYSTEM) continue;
        ++controls;
        const char expected[] = "com.apple.net.utun_control";
        if (memcmp(info.psi.soi_proto.kern_ctl.kcsi_name, expected, sizeof(expected))) continue;
        ++candidates;
        SRAUtunIdentity identity = SRABoundaryInspect(fd);
        if (!identity.valid) { ++invalid; continue; }
        ++matches;
        os_log(log, "UtunSnapshot pid=%d fd=%d interface=%{public}s index=%u control=%u unit=%u profileAttributed=0 readOnly=1", getpid(), fd, identity.name, identity.index, identity.control, identity.unit);
    }
    os_log(log, "UtunSnapshotSummary pid=%d fdCount=%u sockets=%u readFailures=%u firstReadSize=%d firstReadErrno=%d controls=%u candidates=%u valid=%u invalid=%u readOnly=1", getpid(), (unsigned)((size_t)count / sizeof(*fds)), sockets, readFailures, firstReadSize, firstReadError, controls, candidates, matches, invalid);
    free(fds); errno = incoming; return (int)matches;
}
#ifdef SRA_UTUN_SCAN_HOST
int main(void) {
    int result = SRAUtunScanCurrentProcess();
    printf("utun-scan currentProcess=%d valid=%d interfaceWrites=0 foreignDescriptors=0\n", getpid(), result);
    return result < 0 ? 1 : 0;
}
#endif
