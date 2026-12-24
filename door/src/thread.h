// Threads of the door. They live until the BEAM ends, so nobody waits for them.
#pragma once
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <thread>
#include <utility>

/// Starts a thread. An exception in it ends that thread, and never the BEAM. False when Windows gives no thread.
template <class F> bool start(const wchar_t* name, F body) {
    try {
        std::thread([name, body = std::move(body)]() mutable {
            try {
                SetThreadDescription(GetCurrentThread(), name);
                body();
            } catch (...) {
            }
        }).detach();
        return true;
    } catch (...) {
        return false;
    }
}
