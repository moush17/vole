// The clock of the frame thread. Vole.now/0 uses it too.
#pragma once
#include <cstdint>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <ctime>
#endif

namespace frame {
#ifdef _WIN32
inline uint64_t now() {
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return t.QuadPart;
}
inline uint64_t ticks_per_second() {
    LARGE_INTEGER t;
    QueryPerformanceFrequency(&t);
    return t.QuadPart;
}
#else
// The clock that Wayland and the drivers of Linux name for the times on the screen.
inline uint64_t ticks_per_second() { return 1'000'000'000; }
inline uint64_t now() {
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return static_cast<uint64_t>(t.tv_sec) * ticks_per_second() + static_cast<uint64_t>(t.tv_nsec);
}
#endif
} // namespace frame
