#include "utun-boundary-core.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
static unsigned calls, inspections, reports;
static int expectedErrno, returnValue, returnErrno;
static bool beforeValid, afterValid;
static const void *pointer = (const void *)(uintptr_t)1;
static int original(int fd, int level, int option, const void *value, socklen_t length) {
    assert(fd == 7 && level == 2 && option == 15 && value == pointer && length == 99);
    assert(errno == expectedErrno); ++calls; errno = returnErrno; return returnValue;
}
static SRAUtunIdentity inspect(int fd) {
    assert(fd == 7); ++inspections;
    SRAUtunIdentity identity = {.valid = inspections % 2 ? beforeValid : afterValid};
    errno = EIO; return identity;
}
static void report(unsigned ticket, SRAUtunIdentity before, SRAUtunIdentity after, int result, int error, socklen_t length) {
    assert(ticket <= 2 && before.valid && after.valid == afterValid);
    assert(result == returnValue && error == (returnValue < 0 ? returnErrno : 0) && length == 99);
    ++reports; errno = EBUSY;
}
static void run(bool candidate) {
    SRAUtunBudget budget = {.tickets = ATOMIC_VAR_INIT(0), .limit = 2};
    calls = inspections = reports = 0;
    for (unsigned i = 0; i < 4; ++i) {
        errno = expectedErrno;
        int result = SRAUtunObserve(&budget, original, inspect, report, 7, 2, 15, pointer, 99, candidate);
        assert(result == returnValue && errno == returnErrno);
    }
    assert(calls == 4 && inspections == (candidate ? 4u : 0u));
    assert(reports == (candidate && beforeValid ? 2u : 0u));
}
int main(void) {
    expectedErrno = EAGAIN;
    for (unsigned mode = 0; mode < 16; ++mode) {
        beforeValid = (mode & 1) != 0; afterValid = (mode & 2) != 0;
        returnValue = mode & 4 ? -1 : 0; returnErrno = mode & 4 ? EINVAL : EINTR;
        run((mode & 8) != 0);
    }
    puts("utun-boundary: 16 scenarios passed; no real socket calls or writes");
    return 0;
}
