// The window thread. It passes the messages of a window on as {:window, hwnd, message, wparam, lparam}, each to the process of its window. All windows share one thread.
// It never waits for the frame thread or for Elixir. On Windows it starts with the first window and lives until the BEAM ends. While someone drags or
// resizes a window, Windows holds this thread in a loop of its own, and that loop passes on the messages of all windows.
#pragma once
#include "input.h"
#include "nif.h"
#include <algorithm>
#include <atomic>
#include <optional>
#include <string>
#include <utility>

#ifdef _WIN32
struct HWND__;
using HWND = HWND__*;
struct IDropTarget;

/// Opens a window (outer size, in real pixels) and returns its handle and the program's. `show` is the number for ShowWindow:
/// 4 shows it and takes no focus. Returns 0 for the handle when Windows refuses.
std::pair<uint64_t, uint64_t> open_window(const ErlNifPid& to, std::wstring title, int x, int y, int w, int h, int show);
/// The same for a window that belongs to `owner`, another window of this door: it stays in front of it and ends with it. The place is that on the screen, and
/// the size is that of the inside. A popup has no frame, and its owner keeps the look of a window with the focus.
std::pair<uint64_t, uint64_t> open_owned(const ErlNifPid& to, uint64_t owner, bool popup, std::wstring title, int x, int y, int w, int h);

// Messages that Windows does not have. Another program can send them too, so each number in them can be false.
/// To the window, the IME: 1 gives its draft to Elixir, 0 switches it off, 2 writes the draft, 3 drops it. 4 says where the caret is: x, y, width and height,
/// 16 bits each, x in the lowest ones. Before the first 1, Windows draws the draft and the text comes as WM_CHAR.
/// After it, the window sends WM_IME_STARTCOMPOSITION, WM_IME_ENDCOMPOSITION, and WM_IME_COMPOSITION with the flags in w and a sixth element
/// {finished text, draft, attributes, clauses, cursor}, with the bytes of ImmGetCompositionStringW. The cursor is -1 when there is none.
constexpr uint32_t IME = 0x8006;
/// To the window: 1, a finger comes as a finger, 0, as the mouse (at the start). From the window: the number of the finger, and 32 bits higher 0 up, 1 down,
/// 2 move, 3 the system took the finger away. Then the place, as for the mouse.
constexpr uint32_t TOUCH = 0x8007;
/// From the window, when it changes: 0 normal, 1 maximized, 2 fullscreen (the window is as large as its monitor), 3 minimized.
constexpr uint32_t STATE = 0x8008;
/// To the window: the person moves it (2) or changes its size (10 to 17), with the place number of WM_NCLBUTTONDOWN. It counts only while the left button is down that went down in this window.
constexpr uint32_t GRAB = 0x8009;
/// To the window: the smallest size of the inside in w and the largest in l, each with the width in the low 32 bits and the height in the high ones. 0 is no limit. Not for a popup.
constexpr uint32_t LIMITS = 0x800A;
/// To the window: the LIMITS are pixels of units from now on, so they change with the DPI. The answer is this DPI. 1 in w changes nothing and only asks, and 0 says that the window has no units.
constexpr uint32_t UNITS = 0x8014;
/// To the window: the handle of the cursor over the inside. 0 hides the pointer there. With 1 in l the window ends the cursor when another one comes or when
/// it closes. The answer is 1, and 0 when the window is gone. Then the handle still belongs to the caller.
constexpr uint32_t CURSOR = 0x800B;
/// To the window: the handle of its small icon, or with 1 in l of its large one. 0 is the icon of the system. The window ends the handle, and the answer is
/// that of CURSOR. It is not WM_SETICON, because another program can send that with an icon of its own, and wants the old one as the answer.
constexpr uint32_t ICON = 0x8012;
/// To the window: 1 takes the frame away, and all of the window is then the inside. 0 gives it back.
constexpr uint32_t BARE = 0x800C;
/// From the window: 1 a setting of Windows changed, for example the theme, 2 the monitors changed.
constexpr uint32_t CHANGED = 0x800D;
/// From the window, with a sixth element: a person drags something over it. 1 it came, with a list of {format, name}, 2 it moved, 0 it left, 3 it fell, with
/// {format, bytes} or the name of what is wrong in place of the bytes, or 0. Then the place, as for the mouse.
constexpr uint32_t DROP = 0x800E;
/// To the window, after 1 of DROP: the format that may fall here, 0 for none, and the largest number of bytes.
constexpr uint32_t ACCEPT = 0x800F;
/// To the window, for tests: `test_drop` with this step and this place on the screen.
constexpr uint32_t TEST_DROP = 0x8010;

// door/src/clipboard.cpp. The first four belong to the window thread.
/// Starts the messages DROP for a window. Null when Windows refuses. `end_drops` must come before the window ends.
IDropTarget* take_drops(HWND hwnd, const ErlNifPid& to);
void end_drops(HWND hwnd, IDropTarget* target);
/// The message ACCEPT.
void accept_drop(HWND hwnd, uint64_t format, int64_t limit);
/// Drags what the clipboard holds: 1 it comes, 2 it moves, 0 it leaves, 3 it falls. It does nothing in the window station of a person.
void test_drop(IDropTarget* target, uint64_t step, int64_t place);
/// The calls of lib/vole/vk/door.ex. `clipboard_read` and `clipboard_write` can wait for another program.
Term clipboard_formats(Env env, const Term* a);
Term clipboard_read(Env env, const Term* a);
Term clipboard_write(Env env, const Term* a);
// door/src/access.cpp: the screen readers. The first four belong to the window thread.
/// The answer to WM_GETOBJECT with these numbers, or nothing when it is not for UI Automation.
std::optional<int64_t> give_access(HWND hwnd, uint64_t w, int64_t l);
/// The keyboard came to the window.
void access_focused(HWND hwnd);
/// At WM_DESTROY, which another program can send too.
void end_access(HWND hwnd);
/// The window is gone. What a reader still holds of it answers so.
void forget_access(HWND hwnd);
/// The calls of lib/vole/vk/door.ex.
Term access_open(Env env, const Term* a);
Term access_close(Env env, const Term* a);
Term access_update(Env env, const Term* a);
Term access_say(Env env, const Term* a);
Term access_quiet(Env env, const Term* a);
Term test_access(Env env, const Term* a);
/// UTF-8 as text of Windows. It throws `Bad` for other bytes.
std::wstring wide(Bytes utf8);
#else
/// The size of the inside in real pixels, because Vulkan does not know it. 0 and 0 when the window or the compositor is gone.
std::pair<uint32_t, uint32_t> window_size(uint64_t window);
// The calls of Elixir to the windows of Wayland. lib/vole/vk/door.ex describes them.
Term window_open(Env env, const Term* a);
Term window_child(Env env, const Term* a);
Term wayland(Env env, const Term* a);
Term wayland_objects(Env env, const Term* a);

// Messages that Windows does not have. Those with the same meaning have the number of Windows.
/// The compositor waits for a new frame (WM_PAINT).
constexpr uint32_t REDRAW = 0x000F;
/// The last message of a window (WM_DESTROY). After it, a new window can have the same name.
constexpr uint32_t CLOSED = 0x0002;
/// Elixir closes the window for real.
constexpr uint32_t CLOSE = 0x8001;
/// The connection ended: errno, and the number of a protocol error.
constexpr uint32_t GONE = 0x8003;
/// A key: its keysym without Shift, and the one with Shift 32 bits higher. Then 0 up, 1 down, 2 repeat, and 8 bits higher
/// the number of its place (input-event-codes.h), or 0.
constexpr uint32_t KEY = 0x8004;
/// The scale x 120. It comes when it changes, and at the start when it is not 120.
constexpr uint32_t SCALE = 0x8005;
/// From the window: a finger. Its number, and 32 bits higher 0 up, 1 down, 2 move, 3 all fingers are gone. Then the place, packed as for the mouse.
/// To the window it does nothing. `Vole.Event.finger/3` makes the first finger the left mouse button.
constexpr uint32_t TOUCH = 0x8007;
/// The state of the window: 0 normal, 1 maximized, 2 fullscreen. It comes when it changes.
constexpr uint32_t STATE = 0x8008;
/// To the window: the width and the height of its inside in real pixels, from 1 to 16384. Not for a popup. A compositor that places the windows side by side can name another size.
constexpr uint32_t SIZE = 0x8011;
/// To the window: SIZE and the size of its start are in units of the surface from now on, so they stay the same at another scale.
constexpr uint32_t UNITS = 0x8014;
/// To the window: 0 hides the pointer over it, up to 0xFFFF it is a `shape` of `wp_cursor_shape_device_v1`, and else a `wl_buffer` that Elixir made and the door ends.
/// For a buffer there are four numbers of 16 bits, from the low bits up: its tip in x and y, its width and its height, in units of the surface.
constexpr uint32_t CURSOR = 0x800B;
/// From the window: 1 or 2 when the compositor draws no frame, and 2 also says that it never will. Then what it can do, as a sum: 1 a menu for the window, 2 maximize, 4 fullscreen, 8 minimize.
/// It comes at the start when it is not 0, and with each answer of the compositor. Never for a popup.
/// To the window: the height of the title bar that Elixir puts over the inside, in units of the surface, and 0 for none. In fullscreen it does not count.
constexpr uint32_t BAR = 0x8013;
#endif
/// Is this a window of this program that did not close yet?
bool has_window(uint64_t hwnd);
/// Puts a message into the queue of a window of this program. It does not wait. False when there is no such window.
bool post_to_window(uint64_t hwnd, uint32_t message, uint64_t w, int64_t l);

/// Gives the mouse to the window: the pointer hides and stays inside, and each move goes into the input block `block`. Null ends it. It
/// does not wait: Elixir gets {:window, hwnd, 0x8002, 1 or 0, 0} at each start and each end. The lock starts only when the window is in
/// front, and it ends by itself when the window loses the focus or closes, and at the next move after the process `pid` ended. False when this program has no such window.
bool lock_mouse(uint64_t hwnd, Kept block, const ErlNifPid& pid);
/// The message of `lock_mouse`. It has no numbers: the window thread takes the block and the owner from a list, and ignores the message when nothing waits there.
constexpr uint32_t LOCK = 0x8002;
/// Adds one move of the mouse, and keeps the sums inside their limits. So a push past a limit does not have to be undone.
inline void add_move(Input& block, int32_t dx, int32_t dy) {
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
