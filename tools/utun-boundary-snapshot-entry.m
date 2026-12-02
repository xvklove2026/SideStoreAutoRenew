// Preparation entry for a separately reviewed snapshot diagnostic product.
// Not in the current package build. No hook or interface mutation.
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#include "utun-boundary-scan.m"
#ifndef APELIN_BUILD_ID
#error Reviewed build identifier required
#endif
__attribute__((constructor)) static void SRAUtunSnapshotStart(void) {
    const char *process = getprogname();
    if (!process || strcmp(process, "nesessionmanager")) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int matches = SRAUtunScanCurrentProcess();
        os_log(OS_LOG_DEFAULT, "UtunSnapshotBuild %{public}s matches=%d readOnly=1 profileAttributed=0", APELIN_BUILD_ID, matches);
    });
}
