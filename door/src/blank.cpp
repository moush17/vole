#include "blank.h"
#include "thread.h"
#include <winternl.h>
#include <d3dkmthk.h>
#include <avrt.h>
#include <condition_variable>
#include <mutex>

using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

namespace {
/// How long one wait takes when the screen has no refresh.
constexpr auto BLIND = 8ms;
/// No screen is faster than this. Windows returns at once from a wait for a screen that is off.
constexpr auto TOO_SOON = 1ms;

class Screen {
    HMONITOR monitor = nullptr;
    D3DKMT_HANDLE adapter = 0;
    D3DDDI_VIDEO_PRESENT_SOURCE_ID source = 0;
    Clock::time_point last = Clock::now();
    /// How many waits in a row ended too soon. One is normal after a late wake-up.
    uint32_t soon = 0;

    void open(HMONITOR m) {
        MONITORINFOEXW i{};
        i.cbSize = sizeof i;
        if (!GetMonitorInfoW(m, &i)) return;
        D3DKMT_OPENADAPTERFROMGDIDISPLAYNAME o{};
        static_assert(sizeof o.DeviceName == sizeof i.szDevice);
        std::memcpy(o.DeviceName, i.szDevice, sizeof o.DeviceName);
        if (D3DKMTOpenAdapterFromGdiDisplayName(&o) != 0) return;
        monitor = m;
        adapter = o.hAdapter;
        source = o.VidPnSourceId;
    }
    void close() {
        if (!adapter) return;
        const D3DKMT_CLOSEADAPTER c{adapter};
        D3DKMTCloseAdapter(&c);
        adapter = 0;
    }

public:
    Screen() = default;
    /// Only the last copy opened an adapter.
    Screen(const Screen&) = default;
    Screen& operator=(const Screen&) = delete;
    ~Screen() { close(); }
    /// Waits for one refresh, or 8 ms when Windows says that it cannot.
    void wait(uint64_t hwnd) {
        // Also for a minimized window.
        const HMONITOR m = MonitorFromWindow(reinterpret_cast<HWND>(hwnd), MONITOR_DEFAULTTONEAREST);
        if (m != monitor || !adapter) {
            close();
            open(m);
        }
        const D3DKMT_WAITFORVERTICALBLANKEVENT w{adapter, 0, source};
        const bool good = adapter && D3DKMTWaitForVerticalBlankEvent(&w) == 0;
        soon = Clock::now() - last < TOO_SOON ? soon + 1 : 0;
        // The card or the mode of the screen changed. The next wait opens it again.
        if (!good) close();
        if (!good || soon > 1) sleep_exactly(BLIND);
        last = Clock::now();
    }
};
} // namespace

void sleep_exactly(std::chrono::nanoseconds time) {
    struct Timer {
        HANDLE handle = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
        ~Timer() {
            if (handle) CloseHandle(handle);
        }
    };
    // Each thread has its own, because a second wait would set the timer of the first one again.
    thread_local const Timer own{};
    const HANDLE timer = own.handle;
    LARGE_INTEGER due;
    due.QuadPart = -time.count() / 100;
    if (due.QuadPart >= 0) return;
    if (!timer || !SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE) || WaitForSingleObject(timer, 1000) != WAIT_OBJECT_0) std::this_thread::sleep_for(time);
}

GamePriority::GamePriority() {
    DWORD index = 0;
    on = AvSetMmThreadCharacteristicsW(L"Games", &index);
}
GamePriority::~GamePriority() {
    if (on) AvRevertMmThreadCharacteristics(on);
}

/// What the two threads share: the window whose refresh the frame thread wants (0: none), how many refreshes came, and if
/// the frame thread is gone.
struct Blank::Asked {
    std::mutex lock;
    std::condition_variable changed;
    uint64_t window = 0, came = 0;
    bool over = false;
};

Blank::Blank()
    : Blank([]() -> Wait {
          return [screen = Screen()](uint64_t window) mutable { screen.wait(window); };
      }) {}

Blank::Blank(std::function<Wait()> make) : asked(std::make_shared<Asked>()) {
    // When Windows gives no thread, each wait ends after its time limit.
    start(L"refresh", [make = std::move(make), asked = asked] {
        const GamePriority game{};
        const Wait wait = make();
        for (;;) {
            uint64_t window;
            {
                std::unique_lock lock(asked->lock);
                asked->changed.wait(lock, [&] { return asked->window != 0 || asked->over; });
                if (asked->over) return;
                window = std::exchange(asked->window, 0);
            }
            wait(window);
            {
                std::lock_guard lock(asked->lock);
                asked->came++;
            }
            asked->changed.notify_all();
        }
    });
}

Blank::~Blank() {
    {
        std::lock_guard lock(asked->lock);
        asked->over = true;
    }
    asked->changed.notify_all();
}

bool Blank::wait(uint64_t window, const std::atomic<bool>* until) {
    std::unique_lock lock(asked->lock);
    asked->window = window;
    const uint64_t before = asked->came;
    asked->changed.notify_all();
    const auto woken = [&] { return asked->came == before && until && *until; };
    const bool ended = asked->changed.wait_for(lock, blind ? BLIND : PATIENCE_FOR_REFRESH, [&] { return asked->came != before || woken(); });
    // The refresh of this wait counts for the next one then.
    if (woken()) return false;
    blind = !ended;
    return true;
}
void Blank::wake(uint64_t) {
    // The lock, so the waiting thread does not look just before the change and sleep just after it.
    { std::lock_guard lock(asked->lock); }
    asked->changed.notify_all();
}
