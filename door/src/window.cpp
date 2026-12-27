#include "thread.h"
#include "window.h"
#include <imm.h>
#include <algorithm>
#include <chrono>
#include <future>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <vector>

namespace {
/// What 0x8008 says.
enum : WPARAM { NORMAL, MAXIMIZED, FULLSCREEN, MINIMIZED };
/// Our own message: close the window for real.
constexpr UINT CLOSE = 0x8001;
/// Our own message to the hidden window of the thread: windows wait to be made, or some are gone.
constexpr UINT LOOK = 0x8000;
constexpr const wchar_t* CLASS = L"ElixirGraphics";
/// How long `make` waits for a thread that does not answer.
constexpr std::chrono::seconds PATIENCE{10};

/// A window that Elixir asks for. It waits in `news`, because a message can be lost and another program can send the same one.
struct New {
    ErlNifPid to;
    std::wstring title;
    int x, y, w, h, show;
    /// For `open_owned`: the owner. The size is then that of the inside.
    HWND owner = nullptr;
    bool popup = false;
    std::promise<HWND> made{};
};
/// A lock of the mouse that `lock_mouse` asks for, or its end. It waits here for the thread of its window, and the message LOCK only says so: another
/// program can send this message too, with any numbers.
struct Ask {
    HWND hwnd;
    Kept block;
    ErlNifPid owner;
};
// What waits for the window thread. The lists are never destroyed, because that thread lives until the BEAM ends.
std::mutex waiting;
std::vector<Ask>& asks = *new std::vector<Ask>;
std::vector<std::shared_ptr<New>>& news = *new std::vector<std::shared_ptr<New>>;

HCURSOR arrow() { return LoadCursorW(nullptr, MAKEINTRESOURCEW(32512)); }

/// Ends an icon or a cursor that Elixir made. It must not be in use then, and the pointer can still show it, also after its window closed.
struct EndImage {
    void operator()(HICON image) const {
        if (GetCursor() == image) SetCursor(arrow());
        DestroyIcon(image);
    }
};
using Image = std::unique_ptr<HICON__, EndImage>;

/// What a window has of its own. Only the window thread uses it. The memory that Windows keeps for a window is no place for it, because another program can
/// write there.
struct Window {
    HWND hwnd = nullptr;
    ErlNifPid to;
    /// The input block of the lock. Null: the mouse is free.
    Kept mouse{};
    /// The process that the lock belongs to.
    ErlNifPid owner{};
    /// For a popup: the window that it belongs to.
    HWND popup_of = nullptr;
    /// Who draws the draft of the IME: Windows, as at the start, or Elixir, which then gets the messages of it. Off: the window has no IME.
    enum class Ime { windows, elixir, off } ime = Ime::windows;
    /// The caret for the IME, in pixels of the inside.
    RECT caret{};
    /// Fingers come as fingers, and not as the mouse.
    bool touch = false;
    /// The fingers that went down as fingers. Each one stays with Elixir until it goes up, also when `touch` changes before that.
    std::vector<UINT32> fingers{};
    /// The last one that Elixir knows.
    WPARAM state = NORMAL;
    /// The smallest and the largest inside. 0 is no limit.
    SIZE least{}, most{};
    /// Those sizes are the pixels of units at this DPI, so they change with it. 0: they are pixels at each scale.
    UINT dpi = 0;
    /// The window gets its size for another DPI now. The last WM_SIZE of that waits here, so Elixir hears the DPI first.
    bool turns = false;
    /// Counts these changes, because one can come inside of another one.
    unsigned turn = 0;
    std::optional<std::pair<WPARAM, LPARAM>> size{};
    /// Null hides the pointer over the inside.
    HCURSOR cursor = arrow();
    /// The cursor when it is a picture of Elixir, and the icons.
    Image picture{}, small_icon{}, large_icon{};
    /// The window has no frame, and all of it is inside.
    bool bare = false;
    /// Takes what a person drags onto the window.
    IDropTarget* drops = nullptr;
};
std::vector<std::shared_ptr<Window>>& windows = *new std::vector<std::shared_ptr<Window>>;
/// The window that Windows makes now. Its first messages come before CreateWindowExW returns.
std::shared_ptr<Window> making;
/// The hidden window of the thread.
HWND helper = nullptr;
/// Windows runs a loop of its own, because someone holds the title bar, a border or a button there. That loop passes on the messages of all windows.
bool held_by_windows = false;

std::shared_ptr<Window> known(HWND hwnd) {
    const auto at = std::ranges::find_if(windows, [&](const auto& w) { return hwnd && w->hwnd == hwnd; });
    return at == windows.end() ? nullptr : *at;
}

bool tell(const Window& window, UINT message, WPARAM w, LPARAM l) {
    return nif::send(window.to, [&](Env e) {
        return nif::tuple(e, {nif::atom(e, "window"), nif::number(e, reinterpret_cast<uint64_t>(window.hwnd)), nif::number(e, message), nif::number(e, w), nif::integer_term(e, l)});
    });
}

/// The input context of a window. It is null when the window has no IME. All windows of a thread share one.
struct Context {
    HWND hwnd;
    HIMC it = ImmGetContext(hwnd);
    explicit Context(HWND of) : hwnd(of) {}
    ~Context() {
        if (it) ImmReleaseContext(hwnd, it);
    }
    Context(const Context&) = delete;
    Context& operator=(const Context&) = delete;
};

/// Says where the list of the IME opens, and where the draft is.
void place_caret(const Window& window) {
    const Context context(window.hwnd);
    if (!context.it) return;
    const RECT& r = window.caret;
    COMPOSITIONFORM draft{CFS_POINT, {r.left, r.top}, {}};
    ImmSetCompositionWindow(context.it, &draft);
    CANDIDATEFORM list{0, CFS_EXCLUDE, {r.left, r.top}, r};
    ImmSetCandidateWindow(context.it, &list);
}

/// Ends the draft: CPS_COMPLETE writes it, and CPS_CANCEL drops it.
void end_draft(HWND hwnd, DWORD how) {
    const Context context(hwnd);
    if (context.it) ImmNotifyIME(context.it, NI_COMPOSITIONSTR, how, 0);
}

/// One part of the draft, or an empty binary.
Term draft_part(Env e, HIMC context, DWORD part) {
    const LONG size = context ? std::max(0l, ImmGetCompositionStringW(context, part, nullptr, 0)) : 0;
    Term t;
    uint8_t* const to = enif_make_new_binary(e, size, &t);
    return size && (!to || ImmGetCompositionStringW(context, part, to, size) != size) ? nif::binary(e, "") : t;
}

/// Sends the finished text and the draft. `flags` can come from another program, so they only choose what Windows is asked for.
void tell_draft(const Window& window, DWORD flags) {
    const Context context(window.hwnd);
    nif::send(window.to, [&](Env e) {
        const auto part = [&](DWORD what, bool wanted) { return draft_part(e, wanted ? context.it : nullptr, what); };
        const bool draft = flags & (GCS_COMPSTR | GCS_COMPATTR | GCS_COMPCLAUSE | GCS_CURSORPOS);
        const LONG cursor = draft && context.it ? std::max(-1l, ImmGetCompositionStringW(context.it, GCS_CURSORPOS, nullptr, 0)) : -1;
        const Term more = nif::tuple(e, {part(GCS_RESULTSTR, flags & GCS_RESULTSTR), part(GCS_COMPSTR, draft), part(GCS_COMPATTR, draft), part(GCS_COMPCLAUSE, draft), nif::integer_term(e, cursor)});
        return nif::tuple(e, {nif::atom(e, "window"), nif::number(e, reinterpret_cast<uint64_t>(window.hwnd)), nif::number(e, WM_IME_COMPOSITION), nif::number(e, flags), nif::number(e, 0), more});
    });
}

/// The message IME of Elixir.
void order_ime(Window& window, WPARAM what, LPARAM l) {
    const HWND hwnd = window.hwnd;
    const bool focus = GetFocus() == hwnd;
    switch (what) {
    case 0:
        // The end of the draft still goes to Elixir.
        if (focus) end_draft(hwnd, CPS_CANCEL);
        ImmAssociateContextEx(hwnd, nullptr, 0);
        window.ime = Window::Ime::off;
        break;
    case 1:
        // Windows began a draft, so Windows writes it. Else its small window stays on the screen.
        if (focus && window.ime == Window::Ime::windows) end_draft(hwnd, CPS_COMPLETE);
        ImmAssociateContextEx(hwnd, nullptr, IACE_DEFAULT);
        window.ime = Window::Ime::elixir;
        if (focus) place_caret(window);
        break;
    case 2:
    case 3:
        // The draft of another window is not for this one to end.
        if (focus) end_draft(hwnd, what == 2 ? CPS_COMPLETE : CPS_CANCEL);
        break;
    case 4: {
        const int x = static_cast<int16_t>(l), y = static_cast<int16_t>(l >> 16);
        window.caret = {x, y, x + static_cast<uint16_t>(l >> 32), y + static_cast<uint16_t>(l >> 48)};
        if (focus) place_caret(window);
        break;
    }
    }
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

/// Tells Elixir what a finger does. False: the message is not about a finger of Elixir, or it is false. Windows looks the number up.
// Microsoft: when only some messages of one finger go on to DefWindowProcW, the result is undefined. So a finger belongs to Elixir from its start to its end, or never.
bool tell_finger(Window& window, UINT message, WPARAM w) {
    POINTER_INFO p;
    if (!GetPointerInfo(GET_POINTERID_WPARAM(w), &p) || p.pointerType != PT_TOUCH) return false;
    const bool down = p.pointerFlags & POINTER_FLAG_INCONTACT, taken = std::ranges::find(window.fingers, p.pointerId) != window.fingers.end();
    if (!taken) {
        // A finger over the glass, and a capture that ends after its finger went up.
        if (message != WM_POINTERDOWN || !window.touch) return window.touch && !down && message != WM_POINTERUP;
        window.fingers.push_back(p.pointerId);
    }
    uint64_t what = message == WM_POINTERDOWN ? 1 : message == WM_POINTERUPDATE ? 2 : 0;
    if (message == WM_POINTERCAPTURECHANGED || (p.pointerFlags & POINTER_FLAG_CANCELED)) what = 3;
    if (what == 2 && !down) return true;
    if (what == 0 || what == 3) std::erase(window.fingers, p.pointerId);
    POINT at = p.ptPixelLocation;
    ScreenToClient(window.hwnd, &at);
    tell(window, TOUCH, p.pointerId | what << 32, MAKELPARAM(at.x, at.y));
    return true;
}

/// Tells Elixir when the window is now maximized, fullscreen, minimized, or none of them. The numbers of WM_SIZE can be false, so Windows says it.
void tell_state(Window& window) {
    const HWND hwnd = window.hwnd;
    MONITORINFO m{sizeof m};
    RECT r;
    const bool all = GetWindowRect(hwnd, &r) && GetMonitorInfoW(MonitorFromRect(&r, MONITOR_DEFAULTTONEAREST), &m) && EqualRect(&r, &m.rcMonitor);
    const WPARAM now = IsIconic(hwnd) ? MINIMIZED : all ? FULLSCREEN : IsZoomed(hwnd) ? MAXIMIZED : NORMAL;
    if (now != window.state) tell(window, STATE, window.state = now, 0);
}

/// Windows moves the window with the pointer, or gives it another size, as if the person holds the title bar or a border.
void grab(const Window& window, WPARAM place) {
    const bool known_place = place == HTCAPTION || (place >= HTLEFT && place <= HTBOTTOMRIGHT);
    // With no button down, the window sticks to the pointer until the next click. A button that went down in another program does not count, and one that went
    // down in this window gave it the mouse (WM_LBUTTONDOWN).
    if (!known_place || window.mouse || held_by_windows || GetCapture() != window.hwnd || GetKeyState(VK_LBUTTON) >= 0) return;
    ReleaseCapture();
    SendMessageW(window.hwnd, WM_NCLBUTTONDOWN, place, static_cast<LPARAM>(GetMessagePos()));
}

/// Two sizes for the inside, each with the width in the low half.
void limit_size(Window& window, uint64_t least, uint64_t most) {
    // More than each screen, and small enough to add a frame.
    const auto size = [](uint64_t v) { return SIZE{static_cast<LONG>(std::min(v & 0xFFFFFFFF, 1ull << 20)), static_cast<LONG>(std::min(v >> 32, 1ull << 20))}; };
    window.least = size(least);
    window.most = size(most);
    RECT r;
    if (IsIconic(window.hwnd) || IsZoomed(window.hwnd) || !GetWindowRect(window.hwnd, &r)) return;
    // Windows asks for the limits again, and changes a size that is out of them.
    SetWindowPos(window.hwnd, nullptr, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
}

/// The answer to WM_GETMINMAXINFO: the limits with the frame.
void give_limits(const Window& window, MINMAXINFO& to) {
    RECT r{};
    const auto style = [&](int which) { return static_cast<DWORD>(GetWindowLongPtrW(window.hwnd, which)); };
    if (!window.bare) AdjustWindowRectExForDpi(&r, style(GWL_STYLE), FALSE, style(GWL_EXSTYLE), GetDpiForWindow(window.hwnd));
    const LONG w = r.right - r.left, h = r.bottom - r.top;
    if (window.least.cx) to.ptMinTrackSize.x = window.least.cx + w;
    if (window.least.cy) to.ptMinTrackSize.y = window.least.cy + h;
    if (window.most.cx) to.ptMaxTrackSize.x = window.most.cx + w;
    if (window.most.cy) to.ptMaxTrackSize.y = window.most.cy + h;
}

/// The part of a window with no frame at a place on the screen: a border for a new size, or the inside.
LRESULT place_at(const Window& window, LPARAM l) {
    const HWND hwnd = window.hwnd;
    RECT r;
    if (window.mouse || window.state == FULLSCREEN || IsZoomed(hwnd) || !(GetWindowLongPtrW(hwnd, GWL_STYLE) & WS_THICKFRAME) || !GetWindowRect(hwnd, &r)) return HTCLIENT;
    const UINT dpi = GetDpiForWindow(hwnd);
    const int edge = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
    const int x = static_cast<int16_t>(l), y = static_cast<int16_t>(l >> 16);
    const int column = x < r.left + edge ? 0 : x >= r.right - edge ? 2 : 1, row = y < r.top + edge ? 0 : y >= r.bottom - edge ? 2 : 1;
    constexpr LRESULT places[3][3] = {{HTTOPLEFT, HTTOP, HTTOPRIGHT}, {HTLEFT, HTCLIENT, HTRIGHT}, {HTBOTTOMLEFT, HTBOTTOM, HTBOTTOMRIGHT}};
    return places[row][column];
}

/// Shows the kept cursor at once when the pointer is over the inside. At other times WM_SETCURSOR does it.
void show_cursor(const Window& window) {
    POINT p;
    if (!window.mouse && GetCursorPos(&p) && WindowFromPoint(p) == window.hwnd && SendMessageW(window.hwnd, WM_NCHITTEST, 0, MAKELPARAM(p.x, p.y)) == HTCLIENT) SetCursor(window.cursor);
}

/// Starts the lock with this block, or ends it. Only a lock of this window is ended, because another program can have one too.
// All windows share one setting for the raw moves. A lock needs the focus, so the one of another window ended before this one starts.
void lock(Window& window, Kept block) {
    const HWND hwnd = window.hwnd;
    const bool on = block && !held_by_windows && in_front(hwnd) && raw_moves(hwnd);
    if (on) {
        clip(hwnd);
        SetCursor(nullptr);
    } else if (window.mouse) {
        raw_moves(nullptr);
        ClipCursor(nullptr);
        SetCursor(window.cursor);
    }
    if (!on) block.reset();
    window.mouse = std::move(block);
    tell(window, LOCK, on, 0);
}

/// Takes the oldest ask for this window.
std::optional<Ask> next_ask(HWND hwnd) {
    std::lock_guard guard(waiting);
    const auto a = std::ranges::find(asks, hwnd, &Ask::hwnd);
    if (a == asks.end()) return {};
    std::optional<Ask> taken(std::move(*a));
    asks.erase(a);
    return taken;
}

LRESULT CALLBACK on_message(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
    // It stays in memory until this call ends, also when a loop of Windows in here closes the window.
    std::shared_ptr<Window> window = known(hwnd);
    if (!window && making) {
        window = std::move(making);
        window->hwnd = hwnd;
    }
    if (!window) return DefWindowProcW(hwnd, message, w, l);
    Kept& mouse = window->mouse;
    const bool ime = window->ime == Window::Ime::elixir;
    switch (message) {
    case WM_CLOSE:
        // Also when Elixir is stuck or asks a question first.
        if (mouse) lock(*window, nullptr);
        // Elixir decides, and answers with CLOSE. When that process is gone, the window closes by itself.
        if (!tell(*window, message, w, l)) DestroyWindow(hwnd);
        return 0;
    case CLOSE:
        DestroyWindow(hwnd);
        return 0;
    case LOCK:
        if (std::optional<Ask> a = next_ask(hwnd)) {
            window->owner = a->owner;
            lock(*window, std::move(a->block));
        }
        return 0;
    case WM_KILLFOCUS:
        if (mouse) lock(*window, nullptr);
        // Or the next window goes on with this draft.
        if (ime) end_draft(hwnd, CPS_CANCEL);
        break;
    case WM_SETFOCUS:
        if (ime) place_caret(*window);
        access_focused(hwnd);
        break;
    case WM_GETOBJECT:
        if (const std::optional<int64_t> given = give_access(hwnd, w, l)) return *given;
        break;
    case IME:
        order_ime(*window, w, l);
        return 0;
    case TOUCH:
        window->touch = w == 1;
        return 0;
    case WM_POINTERDOWN:
    case WM_POINTERUPDATE:
    case WM_POINTERUP:
    case WM_POINTERCAPTURECHANGED:
        if (tell_finger(*window, message, w)) return 0;
        break;
    case WM_IME_SETCONTEXT:
        // Elixir draws the draft, and Windows keeps the list to choose from.
        if (ime) l &= ~static_cast<LPARAM>(ISC_SHOWUICOMPOSITIONWINDOW);
        break;
    // Without the 0, Windows draws the draft too, and the text comes a second time as WM_CHAR.
    case WM_IME_STARTCOMPOSITION:
    case WM_IME_ENDCOMPOSITION:
        if (!ime) break;
        if (message == WM_IME_STARTCOMPOSITION) place_caret(*window);
        tell(*window, message, 0, 0);
        return 0;
    case WM_IME_COMPOSITION:
        if (!ime) break;
        tell_draft(*window, static_cast<DWORD>(l));
        return 0;
    case WM_SIZE:
    case WM_MOVE:
        if (mouse && in_front(hwnd)) clip(hwnd);
        else if (mouse) lock(*window, nullptr);
        break;
    // Before WM_SIZE and WM_MOVE, which Windows leaves out when the inside stays as it is: from a maximized window with no frame to fullscreen.
    case WM_WINDOWPOSCHANGED:
        tell_state(*window);
        break;
    case WM_SETCURSOR:
        if (LOWORD(l) != HTCLIENT) break;
        SetCursor(mouse ? nullptr : window->cursor);
        return TRUE;
    case CURSOR:
        window->cursor = reinterpret_cast<HCURSOR>(w);
        show_cursor(*window);
        // The new one shows before the old one ends.
        window->picture.reset(l ? window->cursor : nullptr);
        return 1;
    case ICON:
        DefWindowProcW(hwnd, WM_SETICON, l ? ICON_BIG : ICON_SMALL, static_cast<LPARAM>(w));
        (l ? window->large_icon : window->small_icon).reset(reinterpret_cast<HICON>(w));
        return 1;
    case GRAB:
        grab(*window, w);
        return 0;
    case LIMITS:
        limit_size(*window, w, l);
        return 0;
    case UNITS:
        if (!w) window->dpi = GetDpiForWindow(hwnd);
        return window->dpi;
    // Windows refuses to post the next two, because they hold an address, and it copies the data of a sent one. So the address is good.
    case WM_GETMINMAXINFO:
        if (l) give_limits(*window, *reinterpret_cast<MINMAXINFO*>(l));
        return 0;
    case WM_NCCALCSIZE:
        // A minimized window has no inside, and Windows says so.
        if (!window->bare || IsIconic(hwnd)) break;
        // Both forms of the message begin with the rectangle of the window. A maximized one goes past the screen by its frame, or is smaller by its limits.
        // shortcut: a taskbar that hides itself cannot come out over the window. Leave one line free for it when someone needs it.
        if (l && IsZoomed(hwnd)) {
            RECT& r = *reinterpret_cast<RECT*>(l);
            MONITORINFO m{sizeof m};
            if (GetMonitorInfoW(MonitorFromRect(&r, MONITOR_DEFAULTTONEAREST), &m) && !EqualRect(&r, &m.rcMonitor)) {
                const RECT whole = r;
                IntersectRect(&r, &whole, &m.rcWork);
            }
        }
        return 0;
    case WM_NCHITTEST:
        if (!window->bare) break;
        return place_at(*window, l);
    case BARE:
        window->bare = w == 1;
        SetWindowPos(hwnd, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        return 0;
    case WM_SETTINGCHANGE:
    case WM_DISPLAYCHANGE:
        tell(*window, CHANGED, message == WM_SETTINGCHANGE ? 1 : 2, 0);
        break;
    case WM_INPUT: {
        // A program that died cannot end its lock. Null is allowed here: erl_nif.c of OTP 29 does not use the environment for this answer.
        if (mouse && !enif_is_process_alive(nullptr, &window->owner)) lock(*window, nullptr);
        RAWINPUT in;
        UINT size = sizeof in;
        // shortcut: a device that sends places and not moves is ignored (some remote desktops). Take the difference when one needs it.
        if (mouse && GetRawInputData(reinterpret_cast<HRAWINPUT>(l), RID_INPUT, &in, &size, sizeof(RAWINPUTHEADER)) != UINT_MAX && in.header.dwType == RIM_TYPEMOUSE &&
            (in.data.mouse.usFlags & MOUSE_MOVE_ABSOLUTE) == 0)
            add_move(*static_cast<Input*>(mouse.get()), in.data.mouse.lLastX, in.data.mouse.lLastY);
        break;
    }
    case ACCEPT:
        accept_drop(hwnd, w, l);
        return 0;
    case TEST_DROP:
        test_drop(window->drops, w, l);
        return 0;
    case WM_DESTROY:
        // Another program can send it too. Then nothing falls onto this window any more.
        end_drops(hwnd, std::exchange(window->drops, nullptr));
        end_access(hwnd);
        if (mouse) lock(*window, nullptr);
        return 0;
    case WM_NCDESTROY:
        // The last message, also when the window ends with its owner. Another program can send it too, so `forget_closed` looks if it is true.
        PostMessageW(helper, LOOK, 0, 0);
        break;
    case WM_NCACTIVATE:
        // While its popup has the focus, or a popup of that one, a window looks as if it has it.
        for (auto of = known(window->popup_of); of; of = known(of->popup_of)) DefWindowProcW(of->hwnd, message, w, of->bare ? -1 : 0);
        // -1: Windows paints no title bar.
        if (window->bare) l = -1;
        break;
    case WM_ERASEBKGND:
        // Vulkan paints all of it.
        return 1;
    case WM_DPICHANGED: {
        // A popup has the units of the window under it for its whole life, and so it keeps its pixels.
        if (window->popup_of && window->dpi) return 0;
        // Another program can send this message too, with a DPI of no screen, or with a number that is no address. So Windows reads the place, and a wrong one changes nothing.
        int now = LOWORD(w);
        if (now < 48 || now > 960) now = static_cast<int>(GetDpiForWindow(hwnd));
        // Windows asks for the limits while the window gets its new size.
        if (const int old = static_cast<int>(window->dpi)) {
            for (LONG* v : {&window->least.cx, &window->least.cy, &window->most.cx, &window->most.cy}) *v = MulDiv(*v, now, old);
            window->dpi = now;
        }
        RECT r;
        const unsigned turn = ++window->turn;
        window->turns = true;
        if (ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<const void*>(l), &r, sizeof r, nullptr))
            SetWindowPos(hwnd, nullptr, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
        // The window came to one more screen in that call, and the message about it told all.
        if (window->turn != turn) return 0;
        window->turns = false;
        tell(*window, message, MAKEWPARAM(now, now), 0);
        // The same pixels are another size in units, so the size comes also when it did not change, as in fullscreen.
        RECT inside;
        if (const auto size = std::exchange(window->size, std::nullopt)) tell(*window, WM_SIZE, size->first, size->second);
        else if (!IsIconic(hwnd) && GetClientRect(hwnd, &inside)) tell(*window, WM_SIZE, SIZE_RESTORED, MAKELPARAM(inside.right, inside.bottom));
        return 0;
    }
    // While a button is down, the mouse belongs to the window, also outside of it.
    case WM_LBUTTONDOWN:
    case WM_RBUTTONDOWN:
    case WM_MBUTTONDOWN:
    case WM_XBUTTONDOWN:
        // The text of the draft belongs to the place before this click, so it goes out first.
        if (ime && GetFocus() == hwnd) end_draft(hwnd, CPS_COMPLETE);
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
        if (message == WM_SIZE && window->turns) window->size = {w, l};
        else if (!tell(*window, message, w, l) && mouse) lock(*window, nullptr);
    }
    // During a lock, Alt and F10 are keys of the program and open no menu. Alt+F4 always closes.
    if (mouse && (message == WM_SYSKEYDOWN || message == WM_SYSKEYUP || message == WM_SYSCHAR) && !(message == WM_SYSKEYDOWN && w == VK_F4)) return 0;
    // F10, Alt and Alt with a letter are keys of the program. Windows starts a menu that nobody sees for them, and it takes the next arrow. Alt+Space opens the menu of the title bar.
    if (message == WM_SYSCOMMAND && (w & 0xFFF0) == SC_KEYMENU && l != L' ') return 0;
    const bool before = held_by_windows;
    if (message == WM_NCLBUTTONDOWN || message == WM_NCRBUTTONDOWN || message == WM_SYSCOMMAND) held_by_windows = true;
    const LRESULT result = DefWindowProcW(hwnd, message, w, l);
    held_by_windows = before;
    return result;
}
/// Forgets the windows that are gone.
void forget_closed() {
    std::erase_if(windows, [](const auto& window) {
        if (!window->hwnd || IsWindow(window->hwnd)) return false;
        // No new ask for it can come. Nobody takes the ones that still wait.
        while (next_ask(window->hwnd)) {
        }
        forget_access(window->hwnd);
        tell(*window, WM_DESTROY, 0, 0);
        return true;
    });
}

HWND make_window(const New& n) {
    if (n.owner && !known(n.owner)) return nullptr;
    const auto window = std::make_shared<Window>();
    window->to = n.to;
    if (n.popup) window->popup_of = n.owner;
    windows.push_back(window);
    making = window;
    const DWORD style = n.popup ? WS_POPUP : WS_OVERLAPPEDWINDOW;
    const HWND hwnd = CreateWindowExW(0, CLASS, n.title.c_str(), style, n.x, n.y, n.w, n.h, n.owner, nullptr, GetModuleHandleW(nullptr), nullptr);
    making.reset();
    if (!hwnd) {
        // A reader can ask while the window is made.
        if (window->hwnd) forget_access(window->hwnd);
        std::erase(windows, window);
        return nullptr;
    }
    window->drops = take_drops(hwnd, n.to);
    RECT r{0, 0, n.w, n.h};
    if (n.owner && AdjustWindowRectExForDpi(&r, style, FALSE, 0, GetDpiForWindow(hwnd)))
        SetWindowPos(hwnd, nullptr, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    // Windows can use the hidden state of the program that started the BEAM for the first call, so there are two.
    ShowWindow(hwnd, n.show);
    ShowWindow(hwnd, n.show);
    return hwnd;
}

/// Takes the oldest window that waits, or null.
std::shared_ptr<New> next_new() {
    std::lock_guard guard(waiting);
    if (news.empty()) return nullptr;
    const auto n = news.front();
    news.erase(news.begin());
    return n;
}

/// The hidden window. It lives until the BEAM ends.
LRESULT CALLBACK on_look(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
    if (message == WM_CLOSE) return 0;
    if (message != LOOK) return DefWindowProcW(hwnd, message, w, l);
    forget_closed();
    while (const auto n = next_new()) {
        HWND made = nullptr;
        try {
            made = make_window(*n);
        } catch (...) {
        }
        n->made.set_value(made);
    }
    return 0;
}

/// Starts the window thread and gives its hidden window.
HWND start_thread() {
    std::promise<HWND> made;
    auto answer = made.get_future();
    const bool started = start(L"window", [made = std::move(made)]() mutable {
        // Windows does not scale the windows.
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        WNDCLASSW c{};
        c.lpfnWndProc = on_message;
        c.hInstance = GetModuleHandleW(nullptr);
        c.hCursor = arrow();
        c.lpszClassName = CLASS;
        // A second registration of the same class fails, and the first one stays.
        RegisterClassW(&c);
        c.lpfnWndProc = on_look;
        c.lpszClassName = L"ElixirGraphicsHelper";
        RegisterClassW(&c);
        helper = CreateWindowExW(0, c.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, c.hInstance, nullptr);
        made.set_value(helper);
        if (!helper) return;
        // Another program can send WM_QUIT, and it ends nothing here.
        for (MSG m;;) {
            if (GetMessageW(&m, nullptr, 0, 0) <= 0) continue;
            TranslateMessage(&m);
            DispatchMessageW(&m);
        }
    });
    // With an exception, the next call tries it again.
    const HWND hwnd = started ? answer.get() : nullptr;
    if (!hwnd) throw std::runtime_error("no window thread");
    return hwnd;
}

/// Lets the window thread make a window: its handle and the program's, or 0 and 0.
std::pair<uint64_t, uint64_t> make(New n) {
    HWND thread = nullptr;
    try {
        static const HWND once = start_thread();
        thread = once;
    } catch (const std::exception&) {
        return {0, 0};
    }
    const auto wanted = std::make_shared<New>(std::move(n));
    auto made = wanted->made.get_future();
    {
        std::lock_guard guard(waiting);
        news.push_back(wanted);
    }
    if (!PostMessageW(thread, LOOK, 0, 0) || made.wait_for(PATIENCE) == std::future_status::timeout) {
        // When the thread took it by now, the answer comes.
        std::lock_guard guard(waiting);
        if (std::erase(news, wanted)) return {0, 0};
    }
    const HWND hwnd = made.get();
    return {reinterpret_cast<uint64_t>(hwnd), hwnd ? reinterpret_cast<uint64_t>(GetModuleHandleW(nullptr)) : 0};
}

/// True for a window of this program. It is false for the numbers that mean all windows.
bool ours(HWND hwnd) {
    DWORD process = 0;
    return GetWindowThreadProcessId(hwnd, &process) && process == GetCurrentProcessId();
}
} // namespace

std::pair<uint64_t, uint64_t> open_window(const ErlNifPid& to, std::wstring title, int x, int y, int w, int h, int show) {
    return make({to, std::move(title), x, y, w, h, show});
}

std::pair<uint64_t, uint64_t> open_owned(const ErlNifPid& to, uint64_t owner, bool popup, std::wstring title, int x, int y, int w, int h) {
    return make({to, std::move(title), x, y, w, h, SW_SHOW, reinterpret_cast<HWND>(owner), popup});
}

bool has_window(uint64_t hwnd) { return ours(reinterpret_cast<HWND>(hwnd)); }

bool post_to_window(uint64_t hwnd, uint32_t message, uint64_t w, int64_t l) {
    const HWND h = reinterpret_cast<HWND>(hwnd);
    return ours(h) && PostMessageW(h, message, w, l);
}

bool lock_mouse(uint64_t hwnd, Kept block, const ErlNifPid& pid) {
    const HWND h = reinterpret_cast<HWND>(hwnd);
    std::lock_guard guard(waiting);
    // A window of another program would never take the ask.
    if (!ours(h)) return false;
    asks.push_back({h, std::move(block), pid});
    if (PostMessageW(h, LOCK, 0, 0)) return true;
    asks.pop_back();
    return false;
}
