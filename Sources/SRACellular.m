#import "SRACellular.h"
#import "SRACommon.h"
#import <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <errno.h>

extern void MSHookFunction(void *, void *, void **);

// Hook Network.framework's C entry point instead of the Swift value-type
// wrapper. Its ABI is nw_path_t + nw_interface_type_t -> bool, which avoids
// calling NWPath's Swift thunk with an incorrectly guessed struct convention.
typedef bool (*SRANWPathUsesInterfaceType)(void *path, uint32_t type);
static SRANWPathUsesInterfaceType SRAOriginalNWPathUsesInterfaceType;
static unsigned long long SRAPathQueries, SRAPathOverrides;
static __thread bool SRAInsidePathReport;
static unsigned SRAHookState; // 0: pending, 1: symbol missing, 2: no trampoline, 3: ready

static void SRAPathSummary(void) {
    int saved = errno;
    unsigned long long queries = __atomic_load_n(&SRAPathQueries, __ATOMIC_RELAXED);
    unsigned long long overrides = __atomic_load_n(&SRAPathOverrides, __ATOMIC_RELAXED);
    os_log(SRALog(), "Wi-Fi hook state=%u queries=%llu overrides=%llu build=%{public}s",
           SRAHookState, queries, overrides, APELIN_BUILD_ID);
    fprintf(stderr, "[SRA wifi] state=%u queries=%llu overrides=%llu build=%s\n",
            SRAHookState, queries, overrides, APELIN_BUILD_ID);
    errno = saved;
}

static bool SRAHookedNWPathUsesInterfaceType(void *path, uint32_t type) {
    if (!SRAOriginalNWPathUsesInterfaceType) return false;
    if (SRAInsidePathReport) return SRAOriginalNWPathUsesInterfaceType(path, type);
    const bool original = SRAOriginalNWPathUsesInterfaceType(path, type);
    int originalError = errno;
    const uint32_t wifiType = 1, cellularType = 2;
    const bool cellular = SRAOriginalNWPathUsesInterfaceType(path, cellularType);
    const bool wifi = SRAOriginalNWPathUsesInterfaceType(path, wifiType);
    bool result = original;
    if (cellular && !wifi) {
        if (type == wifiType) result = true;
        if (type == cellularType) result = false;
    }
    unsigned long long sequence = __atomic_add_fetch(&SRAPathQueries, 1, __ATOMIC_RELAXED);
    unsigned long long changed = __atomic_load_n(&SRAPathOverrides, __ATOMIC_RELAXED);
    if (result != original) changed = __atomic_add_fetch(&SRAPathOverrides, 1, __ATOMIC_RELAXED);
    // Bound detailed reporting; counters remain available in delayed summaries.
    if (sequence <= 12 || (result != original && changed <= 12)) {
        SRAInsidePathReport = true;
        os_log(SRALog(), "Wi-Fi query seq=%llu type=%u rawWiFi=%d rawCellular=%d original=%d returned=%d build=%{public}s",
               sequence, type, wifi, cellular, original, result, APELIN_BUILD_ID);
        fprintf(stderr, "[SRA wifi] seq=%llu type=%u rawWiFi=%d rawCellular=%d original=%d returned=%d build=%s\n",
                sequence, type, wifi, cellular, original, result, APELIN_BUILD_ID);
        SRAInsidePathReport = false;
    }
    errno = originalError;
    return result;
}

void SRAInstallCellularClient(void) {
    if (![[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleExecutable"] isEqualToString:@"SideStore"]) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Emit after the host begins stderr capture, even if installation fails.
        const int delays[] = {8, 20, 45};
        for (unsigned i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)delays[i] * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{ SRAPathSummary(); });
        }
        // Retain the system framework for the lifetime of this process.
        void *symbol = dlsym(RTLD_DEFAULT, "nw_path_uses_interface_type");
        if (!symbol) {
            void *framework = dlopen("/System/Library/Frameworks/Network.framework/Network", RTLD_LAZY | RTLD_LOCAL);
            if (framework) symbol = dlsym(framework, "nw_path_uses_interface_type");
        }
        if (!symbol) {
            SRAHookState = 1;
            SRAPathSummary();
            return;
        }
        MSHookFunction(symbol, (void *)SRAHookedNWPathUsesInterfaceType,
                       (void **)&SRAOriginalNWPathUsesInterfaceType);
        SRAHookState = SRAOriginalNWPathUsesInterfaceType ? 3 : 2;
        SRAPathSummary();
    });
}
