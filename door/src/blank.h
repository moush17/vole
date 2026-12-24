// The refreshes of the screen that a window is on. It works on real screens and on virtual ones that have a refresh.
// Windows gives this wait no time limit, so a thread of its own does it, and the frame thread waits for that one.
#pragma once
#include <chrono>
#include <cstdint>
#include <functional>
#include <memory>

/// How long the first wait can take before the screen counts as one with no refresh.
constexpr std::chrono::milliseconds PATIENCE_FOR_REFRESH{100};

/// Sleeps for less than 1 s. `sleep_for` follows the tick of the system, and that can take 15.6 ms.
void sleep_exactly(std::chrono::nanoseconds time);

/// Gives this thread the priority of a game. False when Windows refuses.
bool game_priority();

class Blank {
    struct Asked;
    std::shared_ptr<Asked> asked;

public:
    using Wait = std::function<void(uint64_t window)>;
    Blank();
    /// `make` runs in the new thread and gives the function that waits for one refresh.
    explicit Blank(std::function<Wait()> make);
    /// Waits for the next refresh of the screen that shows most of the window. It always ends: after 100 ms with no refresh, and
    /// after 8 ms from then on, until a refresh comes.
    void wait(uint64_t window);
    /// The last wait ended with no refresh.
    bool blind = false;
};
