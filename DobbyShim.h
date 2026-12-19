// ============================================================
//  DobbyShim.h - thin wrapper around Dobby (https://github.com/jmpews/Dobby)
//
//  Dobby is only linked when the Makefile finds ./dobby/libdobby.a (it then passes -DUSE_DOBBY=1).
//  Without it every call below fails cleanly and the project keeps using its vtable hook.
//  The prototypes are declared here with plain void* so no dobby.h (and no Dobby version) is needed.
//  Include OUTSIDE namespace ArssMenu, after the system headers.
// ============================================================
#pragma once
#include <stdint.h>
#include <stddef.h>
#include <unistd.h>
#include <sys/types.h>

#if defined(USE_DOBBY) && USE_DOBBY
extern "C" int DobbyHook(void* address, void* replace_func, void** origin_func);   // 0 = success
extern "C" int DobbyDestroy(void* address);                                         // 0 = success
#endif
extern "C" int csops(pid_t pid, unsigned int ops, void* useraddr, size_t usersize); // libSystem, not in the public SDK headers

namespace DobbyShim {

constexpr bool kCompiledIn =
#if defined(USE_DOBBY) && USE_DOBBY
    true;
#else
    false;
#endif

// Inline hooks rewrite executable pages. On a non-jailbroken device that only works while the process
// has CS_DEBUGGED (a debugger / JIT enabler is attached); without it the kernel can kill the process.
inline bool CodePatchingAllowed() {
    constexpr unsigned kCsOpsStatus = 0;           // CS_OPS_STATUS
    constexpr uint32_t kCsDebugged  = 0x10000000;  // CS_DEBUGGED
    uint32_t flags = 0;
    if (csops(getpid(), kCsOpsStatus, &flags, sizeof(flags)) != 0) return false;
    return (flags & kCsDebugged) != 0;
}

// 0 = hooked. *origin receives the trampoline that runs the original function.
inline int Hook(void* target, void* replacement, void** origin) {
#if defined(USE_DOBBY) && USE_DOBBY
    if (!target || !replacement || !origin) return -2;
    return DobbyHook(target, replacement, origin);
#else
    (void)target; (void)replacement; (void)origin;
    return -1;
#endif
}

inline int Unhook(void* target) {
#if defined(USE_DOBBY) && USE_DOBBY
    return target ? DobbyDestroy(target) : -2;
#else
    (void)target;
    return -1;
#endif
}

} // namespace DobbyShim
