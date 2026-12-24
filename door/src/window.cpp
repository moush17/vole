#include "thread.h"
#include "window.h"
#include <algorithm>
#include <atomic>
#include <future>
#include <mutex>
#include <optional>
#include <vector>

namespace {
/// Our own message: close the window for real.
constexpr UINT CLOSE = 0x8001;
/// A lock of the mouse that `lock_mouse` asks for, or its end. It waits here for the thread of its window, and the message LOCK only says so: another
/// program can send this message too, with any numbers.
struct Ask {
    HWND hwnd;
    Kept block;
    ErlNifPid owner;
};
std::mutex asks_lock;
// Never destroyed, because the window threads live until the BEAM ends.
std::vector<Ask>& asks = *new std::vector<Ask>;
thread_local ErlNifPid to;
/// The input block of the lock. Null: the mouse is free.
thread_local Kept mouse;
/// The process that the lock belongs to.
thread_local ErlNifPid owner;
/// Windows runs a loop of its own, because someone holds the title bar, a border or a button there.
thread_local bool held_by_windows = false;

HCURSOR arrow() { return LoadCursorW(nullptr, MAKEINTRESOURCEW(32512)); }

bool tell(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
    return nif::send(to, [&](Env e) {
        return nif::tuple(e, {nif::atom(e, "window"), nif::number(e, reinterpret_cast<uint64_t>(hwnd)), nif::number(e, message), nif::number(e, w), nif::integer_term(e, l)});
    });
}

/// Asks Windows for the moves of the mouse itself (WM_INPUT), or with null for no more of them.
bool raw_moves(HWND hwnd) {
    const RAWINPUTDEVICE d{1, 2, hwnd ? 0ul : RIDEV_REMOVE, hwnd};
    return RegisterRawInputDevices(&d, 1, sizeof d) != 0;
}

/// Only then WM_KILLFOCUS is sure to come and to end the lock.
bool in_front(HWND hwnd) { return GetForegroundWindow() == hwnd && GetFocus() == hwnd && !IsIconic(hwnd); }

/// Keeps the pointer inside of the window.
void clip(HWND hwnd) {
    RECT r;
    if (!GetClientRect(hwnd, &r)) return;
    MapWindowPoints(hwnd, nullptr, reinterpret_cast<POINT*>(&r), 2);
    ClipCursor(&r);
}

/// Starts the lock with this block, or ends it. Only a lock of this window is ended, because another program can have one too.
// shortcut: a BEAM with two windows has one setting for raw moves, so an old window that ends its lock also ends the one of a new window.
void lock(HWND hwnd, Kept block) {
    const bool on = block && !held_by_windows && in_front(hwnd) && raw_moves(hwnd);
    if (on) {
        clip(hwnd);
        SetCursor(nullptr);
    } else if (mouse) {
        raw_moves(nullptr);
        ClipCursor(nullptr);
        SetCursor(arrow());
    }
    if (!on) block.reset();
    mouse = std::move(block);
    tell(hwnd, LOCK, on, 0);
}

/// Takes the oldest ask for this window.
std::optional<Ask> next_ask(HWND hwnd) {
    std::lock_guard guard(asks_lock);
    const auto a = std::ranges::find(asks, hwnd, &Ask::hwnd);
    if (a == asks.end()) return {};
    std::optional<Ask> taken(std::move(*a));
    asks.erase(a);
    return taken;
}

LRESULT CALLBACK on_message(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
    switch (message) {
    case WM_CLOSE:
        // Also when Elixir is stuck or asks a question first.
        if (mouse) lock(hwnd, nullptr);
        // Elixir decides, and answers with CLOSE. When that process is gone, the window closes by itself.
        if (!tell(hwnd, message, w, l)) DestroyWindow(hwnd);
        return 0;
    case CLOSE:
        DestroyWindow(hwnd);
        return 0;
    case LOCK:
        if (std::optional<Ask> a = next_ask(hwnd)) {
            owner = a->owner;
            lock(hwnd, std::move(a->block));
        }
        return 0;
    case WM_KILLFOCUS:
        if (mouse) lock(hwnd, nullptr);
        break;
    case WM_SIZE:
    case WM_MOVE:
        if (mouse && in_front(hwnd)) clip(hwnd);
        else if (mouse) lock(hwnd, nullptr);
        break;
    case WM_SETCURSOR:
        if (!mouse || LOWORD(l) != HTCLIENT) break;
        SetCursor(nullptr);
        return TRUE;
    case WM_INPUT: {
        // A program that died cannot end its lock. Null is allowed here: erl_nif.c of OTP 29 does not use the environment for this answer.
        if (mouse && !enif_is_process_alive(nullptr, &owner)) lock(hwnd, nullptr);
        RAWINPUT in;
        UINT size = sizeof in;
        // shortcut: a device that sends places and not moves is ignored (some remote desktops). Take the difference when one needs it.
        if (mouse && GetRawInputData(reinterpret_cast<HRAWINPUT>(l), RID_INPUT, &in, &size, sizeof(RAWINPUTHEADER)) != UINT_MAX && in.header.dwType == RIM_TYPEMOUSE &&
            (in.data.mouse.usFlags & MOUSE_MOVE_ABSOLUTE) == 0)
            add_move(*static_cast<Input*>(mouse.get()), in.data.mouse.lLastX, in.data.mouse.lLastY);
        break;
    }
    case WM_DESTROY:
        if (mouse) lock(hwnd, nullptr);
        tell(hwnd, message, 0, 0);
        PostQuitMessage(0);
        return 0;
    case WM_ERASEBKGND:
        // Vulkan paints all of it.
        return 1;
    case WM_DPICHANGED: {
        // Another program can send this message too, with a number that is no address. So Windows reads the place, and a wrong one changes nothing.
        RECT r;
        if (ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<const void*>(l), &r, sizeof r, nullptr))
            SetWindowPos(hwnd, nullptr, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
        tell(hwnd, message, w, 0);
        return 0;
    }
    // While a button is down, the mouse belongs to the window, also outside of it.
    case WM_LBUTTONDOWN:
    case WM_RBUTTONDOWN:
    case WM_MBUTTONDOWN:
    case WM_XBUTTONDOWN:
        SetCapture(hwnd);
        break;
    case WM_LBUTTONUP:
    case WM_RBUTTONUP:
    case WM_MBUTTONUP:
    case WM_XBUTTONUP:
        // The low bits of w name the buttons that are still down.
        if ((w & (MK_LBUTTON | MK_RBUTTON | MK_MBUTTON | MK_XBUTTON1 | MK_XBUTTON2)) == 0) ReleaseCapture();
        break;
    }
    if (message == WM_SIZE || message == WM_SETFOCUS || message == WM_KILLFOCUS || message == WM_CAPTURECHANGED || (message >= WM_KEYDOWN && message <= WM_KEYLAST) ||
        (message >= WM_MOUSEMOVE && message <= WM_MOUSELAST)) {
        // The process of the window is gone.
        if (!tell(hwnd, message, w, l) && mouse) lock(hwnd, nullptr);
    }
    // During a lock, Alt and F10 are keys of the program and open no menu. Alt+F4 always closes.
    if (mouse && (message == WM_SYSKEYDOWN || message == WM_SYSKEYUP || message == WM_SYSCHAR) && !(message == WM_SYSKEYDOWN && w == VK_F4)) return 0;
    const bool before = held_by_windows;
    if (message == WM_NCLBUTTONDOWN || message == WM_NCRBUTTONDOWN || message == WM_SYSCOMMAND) held_by_windows = true;
    const LRESULT result = DefWindowProcW(hwnd, message, w, l);
    held_by_windows = before;
    return result;
}
} // namespace

std::pair<uint64_t, uint64_t> open_window(const ErlNifPid& pid, std::wstring title, int x, int y, int w, int h, int show) {
    std::promise<std::pair<uint64_t, uint64_t>> made;
    auto answer = made.get_future();
    const bool started = start(L"window", [=, title = std::move(title), made = std::move(made)]() mutable {
        to = pid;
        // Windows does not scale the window.
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        WNDCLASSW c{};
        c.lpfnWndProc = on_message;
        c.hInstance = GetModuleHandleW(nullptr);
        c.hCursor = arrow();
        c.lpszClassName = L"ElixirGraphics";
        // A second registration of the same class fails, and the first one stays.
        RegisterClassW(&c);
        const HWND hwnd = CreateWindowExW(0, c.lpszClassName, title.c_str(), WS_OVERLAPPEDWINDOW, x, y, w, h, nullptr, nullptr, c.hInstance, nullptr);
        if (!hwnd) {
            made.set_value({0, 0});
            return;
        }
        // Windows can use the hidden state of the program that started the BEAM for the first call, so there are two.
        ShowWindow(hwnd, show);
        ShowWindow(hwnd, show);
        made.set_value({reinterpret_cast<uint64_t>(hwnd), reinterpret_cast<uint64_t>(c.hInstance)});
        MSG m;
        while (GetMessageW(&m, nullptr, 0, 0) > 0) {
            TranslateMessage(&m);
            DispatchMessageW(&m);
        }
        // The window is gone, so no new ask for it can come. Nobody takes the ones that still wait.
        while (next_ask(hwnd)) {
        }
    });
    if (!started) return {0, 0};
    try {
        return answer.get();
    } catch (const std::future_error&) {
        // The thread ended before it answered.
        return {0, 0};
    }
}

bool post_to_window(uint64_t hwnd, uint32_t message, uint64_t w, int64_t l) { return PostMessageW(reinterpret_cast<HWND>(hwnd), message, w, l) != 0; }

bool lock_mouse(uint64_t hwnd, Kept block, const ErlNifPid& pid) {
    const HWND h = reinterpret_cast<HWND>(hwnd);
    DWORD process = 0;
    std::lock_guard guard(asks_lock);
    // A window of another program would never take the ask.
    if (!GetWindowThreadProcessId(h, &process) || process != GetCurrentProcessId()) return false;
    asks.push_back({h, std::move(block), pid});
    if (PostMessageW(h, LOCK, 0, 0)) return true;
    asks.pop_back();
    return false;
}

void add_move(Input& block, int32_t dx, int32_t dy) {
    const int32_t move[2] = {dx, dy};
    for (int i = 0; i < 2; i++) {
        const int64_t low = std::atomic_ref(block.limit[i][0]).load(), high = std::atomic_ref(block.limit[i][1]).load();
        // The test writes from a thread of its own, so another move can come in between.
        std::atomic_ref sum(block.sum[i]);
        int64_t old = sum.load(), next;
        do {
            next = old + move[i];
            if (low <= high) next = std::clamp(next, low, high);
        } while (!sum.compare_exchange_weak(old, next));
    }
}
