// The refreshes of the screen that a window is on. The part for Linux is at the end, and wayland.cpp has its functions.
// It works on real screens and on virtual ones that have a refresh.
// Windows gives this wait no time limit, so a thread of its own does it, and the frame thread waits for that one.
#pragma once
#include <atomic>
#include <chrono>
#include <cstdint>
#include <functional>
#include <memory>
#ifndef _WIN32
#include <thread>
#endif

/// How long the first wait can take before the screen counts as one with no refresh.
constexpr std::chrono::milliseconds PATIENCE_FOR_REFRESH{100};

#ifdef _WIN32
/// Sleeps for less than 1 s. `sleep_for` follows the tick of the system, and that can take 15.6 ms.
void sleep_exactly(std::chrono::nanoseconds time);

/// Gives this thread the priority of a game for as long as it lives. False when Windows refuses.
class GamePriority {
    void* on;

public:
    GamePriority();
    ~GamePriority();
    GamePriority(const GamePriority&) = delete;
    GamePriority& operator=(const GamePriority&) = delete;
    explicit operator bool() const { return on != nullptr; }
};

class Blank {
    struct Asked;
    std::shared_ptr<Asked> asked;

public:
    using Wait = std::function<void(uint64_t window)>;
    Blank();
    /// `make` runs in the new thread and gives the function that waits for one refresh.
    explicit Blank(std::function<Wait()> make);
    /// The thread ends too, but nobody waits for its end.
    ~Blank();
    Blank(const Blank&) = delete;
    Blank& operator=(const Blank&) = delete;
    /// Waits for the next refresh of the screen that shows most of the window. It always ends: after 100 ms with no refresh, and
    /// after 8 ms from then on, until a refresh comes. With `until`, it also ends when that is true at a `wake`, and then it returns false.
    bool wait(uint64_t window, const std::atomic<bool>* until = nullptr);
    void wake(uint64_t window);
    /// Only Wayland has to be asked.
    void ask(uint64_t) {}
    void ask_alone(uint64_t) {}
    /// The last wait ended with no refresh.
    bool blind = false;
};
#else
inline void sleep_exactly(std::chrono::nanoseconds time) { std::this_thread::sleep_for(time); }
/// Linux wakes a waiting thread in time without it, and a normal user has no right to it.
struct GamePriority {
    explicit operator bool() const { return true; }
};

/// The compositor says when the next frame is due (`wl_surface.frame`), and the window thread hears it.
class Blank {
public:
    /// Asks for the answer to the frame that goes out next. Call it right before the present.
    void ask(uint64_t window);
    /// The same when no frame goes out. Only for a window that shows something and whose last present is over.
    void ask_alone(uint64_t window);
    /// Waits for that answer. It ends after 100 ms, because a hidden window gets none. With `until`, it also ends when that is true at a `wake`, and then it returns false.
    bool wait(uint64_t window, const std::atomic<bool>* until = nullptr);
    void wake(uint64_t window);
};
#endif
