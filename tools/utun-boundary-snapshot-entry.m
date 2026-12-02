// Bounded GET-only diagnostic. No hooks or interface mutation.
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#include <notify.h>
#include "utun-boundary-scan.m"
#ifndef APELIN_BUILD_ID
#error Reviewed build identifier required
#endif
static os_log_t SRASnapshotLog;
static unsigned SRASnapshotRequests;
static int SRASnapshotToken;
static dispatch_queue_t SRASnapshotQueue;
static void SRASnapshotRequest(void) {
    if (SRASnapshotRequests >= 8) return;
    unsigned sequence = ++SRASnapshotRequests;
    os_log(SRASnapshotLog, "ApelinLoaded %{public}s snapshotRequest=%u readOnly=1", APELIN_BUILD_ID, sequence);
    int matches = SRAUtunScanCurrentProcess();
    os_log(SRASnapshotLog, "UtunSnapshotComplete build=%{public}s sequence=%u matches=%d profileAttributed=0", APELIN_BUILD_ID, sequence, matches);
}
__attribute__((constructor)) static void SRAUtunSnapshotStart(void) {
    const char *process = getprogname();
    if (!process || strcmp(process, "nesessionmanager")) return;
    SRASnapshotLog = os_log_create("com.xx.autosidestore.lockdiag", "utun-snapshot");
    SRASnapshotQueue = dispatch_queue_create("com.xx.autosidestore.lockdiag.snapshot", DISPATCH_QUEUE_SERIAL);
    int status = notify_register_dispatch("com.xx.autosidestore.lockdiag/snapshot", &SRASnapshotToken, SRASnapshotQueue, ^(int token) {
        (void)token;
        SRASnapshotRequest();
    });
    os_log(SRASnapshotLog, "ApelinLoaded %{public}s notifyStatus=%d maxSnapshots=8 readOnly=1", APELIN_BUILD_ID, status);
    // Repeated marker covers listener startup skew; only the initial item scans.
    for (unsigned i = 0; i < 6; ++i) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)i * 5 * NSEC_PER_SEC), SRASnapshotQueue, ^{
            os_log(SRASnapshotLog, "ApelinLoaded %{public}s boundedMarker=1 readOnly=1", APELIN_BUILD_ID);
            if (i == 0) SRASnapshotRequest();
        });
    }
}
