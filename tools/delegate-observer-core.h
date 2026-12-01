#ifndef SRA_DELEGATE_OBSERVER_CORE_H
#define SRA_DELEGATE_OBSERVER_CORE_H
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <errno.h>
#include <string.h>
#include <stdbool.h>

static inline BOOL SRADelegateBeginInstall(atomic_bool *attempted) {
    bool expected=false;
    return atomic_compare_exchange_strong_explicit(attempted,&expected,true,
        memory_order_acq_rel,memory_order_acquire);
}

typedef void (*SRADelegateOriginal)(id, SEL, id);
typedef void (*SRADelegateEvent)(unsigned, BOOL, const char *);
// Borrowed receiver/selector are valid only for this synchronous notification.
// No global or thread-local context: nested calls keep their own arguments.
typedef void (*SRADelegateContextEvent)(unsigned, BOOL, const char *, id, SEL);
typedef struct {
    atomic_uint tickets;
    unsigned limit;
    SRADelegateEvent event;
    SRADelegateContextEvent contextEvent;
} SRADelegateObserver;

static inline BOOL SRADelegateMethodMatches(Method method) {
    if (!method || method_getNumberOfArguments(method) != 3) return NO;
    char result[16] = {0}, selfType[16] = {0}, selectorType[16] = {0}, argument[128] = {0};
    method_getReturnType(method, result, sizeof(result));
    method_getArgumentType(method, 0, selfType, sizeof(selfType));
    method_getArgumentType(method, 1, selectorType, sizeof(selectorType));
    method_getArgumentType(method, 2, argument, sizeof(argument));
    return strcmp(result, "v") == 0 && strcmp(selfType, "@") == 0 &&
        strcmp(selectorType, ":") == 0 && argument[0] == '@' && argument[1] != '?';
}

static inline unsigned SRADelegateTicket(SRADelegateObserver *state) {
    unsigned count = atomic_load_explicit(&state->tickets, memory_order_relaxed);
    while (count < state->limit) {
        if (atomic_compare_exchange_weak_explicit(&state->tickets, &count, count + 1,
            memory_order_relaxed, memory_order_relaxed)) return count + 1;
    }
    return 0;
}

static inline const char *SRADelegateKind(id argument) {
    if (!argument) return "nil";
    if (![argument isKindOfClass:[NSString class]]) return "non-string";
    NSString *name = argument;
    if ([name isEqualToString:@"en0"]) return "wifi";
    if ([name hasPrefix:@"pdp_ip"]) return "cellular";
    return "other";
}

static inline void SRADelegateEmit(SRADelegateObserver *state, unsigned ticket, BOOL returning,
    const char *kind, id receiver, SEL selector) {
    @try { if (state->event) state->event(ticket, returning, kind); }
    @catch (__unused NSException *exception) { /* Preserve original dispatch. */ }
    @try { if (state->contextEvent) state->contextEvent(ticket, returning, kind, receiver, selector); }
    @catch (__unused NSException *exception) { /* Preserve original dispatch. */ }
}

// Preconditions: state and original are valid; caller owns installation and lifetime.
static inline void SRADelegateInvoke(SRADelegateObserver *state, SRADelegateOriginal original,
    id receiver, SEL selector, id argument) {
    const int incoming = errno;
    const unsigned ticket = (state->event || state->contextEvent) ? SRADelegateTicket(state) : 0;
    const char *kind = "unclassified";
    if (ticket) {
        @try { kind = SRADelegateKind(argument); }
        @catch (__unused NSException *exception) { kind = "classification-exception"; }
        SRADelegateEmit(state, ticket, NO, kind, receiver, selector);
    }
    errno = incoming;
    original(receiver, selector, argument);
    const int outgoing = errno;
    if (ticket) SRADelegateEmit(state, ticket, YES, kind, receiver, selector);
    errno = outgoing;
}
#endif
