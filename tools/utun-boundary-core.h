#ifndef SRA_UTUN_BOUNDARY_CORE_H
#define SRA_UTUN_BOUNDARY_CORE_H
#include <errno.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <sys/socket.h>

typedef struct {
    uint32_t control, unit, index;
    char name[16];
    bool valid;
} SRAUtunIdentity;
typedef int (*SRAUtunOriginal)(int, int, int, const void *, socklen_t);
typedef SRAUtunIdentity (*SRAUtunInspect)(int);
typedef void (*SRAUtunReport)(unsigned, SRAUtunIdentity, SRAUtunIdentity, int, int, socklen_t);
typedef struct { atomic_uint tickets; unsigned limit; } SRAUtunBudget;

// No optval dereference: malformed caller pointers retain kernel handling.
// Identity is a pair of snapshots, NOT a lease against concurrent fd reuse.
static inline int SRAUtunObserve(SRAUtunBudget *budget, SRAUtunOriginal original,
    SRAUtunInspect inspect, SRAUtunReport report, int fd, int level, int option,
    const void *value, socklen_t length, bool candidate) {
    int incoming = errno;
    if (!candidate) return original(fd, level, option, value, length);
    unsigned ticket = atomic_load(&budget->tickets);
    while (ticket < budget->limit && !atomic_compare_exchange_weak(&budget->tickets, &ticket, ticket + 1)) {}
    if (ticket >= budget->limit) { errno = incoming; return original(fd, level, option, value, length); }
    SRAUtunIdentity before = inspect(fd);
    errno = incoming;
    int result = original(fd, level, option, value, length);
    int saved = errno;
    SRAUtunIdentity after = inspect(fd);
    // Valid pre-identity alone admits a report, including failed post-inspection.
    if (before.valid) report(ticket + 1, before, after, result, result < 0 ? saved : 0, length);
    errno = saved;
    return result;
}
#endif
