#ifndef SRA_DELEGATE_OBSERVER_INSTALL_H
#define SRA_DELEGATE_OBSERVER_INSTALL_H
#import "delegate-observer-core.h"

typedef void (*SRADelegateEngine)(Class, SEL, IMP, IMP *);
typedef struct {
    _Atomic(SRADelegateOriginal) original;
    atomic_bool attempted;
} SRADelegateInstallation;

// Preconditions: no other installer changes this class/selector during this
// operation; state has static lifetime and only this function installs it.
// This admission guard covers our installer only, not third-party installers.
// Before replacement, publish a callable snapshot. Engine output is local:
// callbacks never read storage that the engine writes non-atomically.
static inline BOOL SRADelegateInstall(SRADelegateInstallation *state,
    SRADelegateEngine engine, Class cls, SEL selector, IMP replacement) {
    if (!engine || !cls || !replacement || !atomic_is_lock_free(&state->original)) return NO;
    Method method=class_getInstanceMethod(cls,selector);
    if (!SRADelegateMethodMatches(method)) return NO;
    if (!SRADelegateBeginInstall(&state->attempted)) return NO;
    SRADelegateOriginal snapshot=(SRADelegateOriginal)method_getImplementation(method);
    if (!snapshot || (IMP)snapshot==replacement) return NO;
    atomic_store_explicit(&state->original,snapshot,memory_order_release);
    IMP chained=NULL;
    engine(cls,selector,replacement,&chained);
    // A missing result is not proof of successful installation. Leave the
    // prepublished snapshot callable, but report failure; never unhook blindly.
    if (!chained || chained==replacement) return NO;
    atomic_store_explicit(&state->original,(SRADelegateOriginal)chained,memory_order_release);
    return YES;
}
static inline SRADelegateOriginal SRADelegateLoadOriginal(SRADelegateInstallation *state) {
    return atomic_load_explicit(&state->original,memory_order_acquire);
}
#endif
