// Threads of the door. Some end with their window and some live until the BEAM ends, and nobody waits for the end of one.
#pragma once
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <pthread.h>
#include <string>
#endif
#include <thread>
#include <utility>

/// Starts a thread. An exception in it ends that thread, and never the BEAM. False when the system gives no thread.
template <class F> bool start(const wchar_t* name, F body) {
    try {
        std::thread([name, body = std::move(body)]() mutable {
            try {
#ifdef _WIN32
                SetThreadDescription(GetCurrentThread(), name);
#else
                // The names here have no other letters than those of ASCII.
                const std::wstring_view wide(name);
                pthread_setname_np(pthread_self(), std::string(wide.begin(), wide.end()).c_str());
#endif
                body();
            } catch (...) {
            }
        }).detach();
        return true;
    } catch (...) {
        return false;
    }
}
