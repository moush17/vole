// The window thread. It makes one window and passes its messages on as {:window, hwnd, message, wparam, lparam}.
// It never waits for the frame thread or for Elixir. While someone drags or resizes the window, Windows holds this thread.
#pragma once
#include "input.h"
#include "nif.h"
#include <string>
#include <utility>

/// Opens a window (outer size, in real pixels) and returns its handle and the program's. `show` is the number for ShowWindow:
/// 4 shows it and takes no focus. Returns 0 for the handle when Windows refuses.
std::pair<uint64_t, uint64_t> open_window(const ErlNifPid& to, std::wstring title, int x, int y, int w, int h, int show);
/// Puts a message into the queue of a window. It does not wait.
bool post_to_window(uint64_t hwnd, uint32_t message, uint64_t w, int64_t l);

/// Gives the mouse to the window: the pointer hides and stays inside, and each move goes into the input block `block`. Null ends it. It
/// does not wait: Elixir gets {:window, hwnd, 0x8002, 1 or 0, 0} at each start and each end. The lock starts only when the window is in
/// front, and it ends by itself when the window loses the focus or closes, and at the next move after the process `pid` ended. False when this program has no such window.
bool lock_mouse(uint64_t hwnd, Kept block, const ErlNifPid& pid);
/// The message of `lock_mouse`. It has no numbers: the window thread takes the block and the owner from a list, and ignores the message when nothing waits there.
constexpr uint32_t LOCK = 0x8002;
/// Adds one move of the mouse, and keeps the sums inside their limits. So a push past a limit does not have to be undone.
void add_move(Input& block, int32_t dx, int32_t dy);
