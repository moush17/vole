// The tests of the parts that Elixir cannot reach. It is a program of its own. The other tests are in test/door_test.exs.
#include "blank.h"
#include "thread.h"
#include <cstdio>
#include <stdexcept>

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;

static bool failed = false;
static void check(const char* name, bool good) {
    std::printf("test %s ... %s\n", name, good ? "ok" : "FAILED");
    failed |= !good;
}

int main() {
    {
        Blank b([]() -> Blank::Wait { return [](uint64_t) { std::this_thread::sleep_for(60s); }; });
        auto t = Clock::now();
        b.wait(1);
        const bool first = Clock::now() - t >= PATIENCE_FOR_REFRESH - 1ms && b.blind;
        t = Clock::now();
        b.wait(1);
        check("a wait ends when the screen never answers", first && Clock::now() - t < PATIENCE_FOR_REFRESH);
    }
    {
        Blank b([]() -> Blank::Wait { return [](uint64_t) { std::this_thread::sleep_for(20ms); }; });
        const auto t = Clock::now();
        for (int i = 0; i < 3; i++) b.wait(1);
        check("a wait takes as long as the refresh", Clock::now() - t >= 59ms && !b.blind);
    }
    {
        Blank b([]() -> Blank::Wait { throw std::runtime_error("no screen"); });
        b.wait(1);
        check("an exception ends its thread and not the program", b.blind);
    }
    {
        const auto count = std::make_shared<int>(0);
        {
            Blank b([count]() -> Blank::Wait { return [count](uint64_t) { ++*count; }; });
            b.wait(1);
        }
        for (int i = 0; i < 100 && count.use_count() > 1; i++) std::this_thread::sleep_for(10ms);
        check("the thread ends with its Blank", *count == 1 && count.use_count() == 1);
    }
    return failed;
}
