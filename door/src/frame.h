// The frame threads, one for each window. A thread shows the prepared command lists of its window, and no Elixir runs in a frame.
// Elixir makes the swapchain, the lists and the locks, and hands them over as an order. It owns them all the time.
//
// The rules for Elixir:
// - One process gives orders and stops for a window. An order between a stop and `vkDeviceWaitIdle` would break Vulkan's rules.
// - Before `vkDeviceWaitIdle` and the end of a device, stop the threads of all windows. A lost card gives each thread its own "stopped".
// - An order for the same swapchain has the same semaphores and fences. The thread goes on with the ones it knows.
// - "released" means that the card is done with the lists of an order. The screen can still use the swapchain and `drawn`:
//   before one of them is destroyed or replaced, stop the thread (also after "stopped") and call `vkQueueWaitIdle`.
// - After "stopped", the swapchain, the semaphores and the fences must be new.
// - Two frames can overlap on the card, because each image has its own list. So a list that writes to a buffer or an image that the
//   lists share begins with a barrier.
// - `input` of an order is an input block (input.h). The thread copies it into the time block of the image in each frame: the time is at
//   0, the sums at 16, the limits at 32 and the program's part at 64. While Elixir changes the block, the thread uses its last good copy of
//   all but the sums.
// - All threads use one queue, so `Queues::shared` is on while a window is open (queue.h).
// - While the thread runs, it alone uses the swapchain. Read the times of VK_EXT_present_timing after a stop.
// - A thread does not see that its window closed. Stop it before the window closes, or after it when the window closed by itself.
//
// The beat: a program asks for the moment of the next refresh, also when no frame is drawn. The thread takes the newest order after each refresh, and it draws at once when it slept and
// no frame used the last refresh yet. So a picture that a program shows after a beat goes to the system at once, and after the next refresh when frames go on. There the beat goes out after the present, so no frame waits for it.
//
// The rules of the locks in frame.cpp:
// - One lock, `threads_lock`, is for the list of the windows and for the order and the stop of each one. Each window has its own `changed`.
// - A thread takes it in each frame, and has it only to look and to send the beats. It never has it in a call of Vulkan, in a wait for the card or for a refresh,
//   or together with the lock of the queue. So a window that waits holds up no other one.
// - An order for a device that is gone (cards.h) is an error. It asks with this lock, so `stop_all` finds each order that came before.
// - With this lock, only `has_window` (the list of the open windows) and `Blank::wake` take another one. The window thread never calls frame.cpp.
// - A thread starts with the first order for its window. It ends 1 to 2 s after a stop, when the window is gone. It takes its window from the list with
//   the lock, in the moment when it sees that there is no order and no stop. So an order finds a thread that takes it, or starts a new one.
// - The thread and each `stop` that waits hold their `Shared`. So it does not matter which of them ends first.
// - Two stops of one window at the same time wait for the same answer. Stops of two windows do not wait for each other.
// - The list is never destroyed, and the library stays in memory until the BEAM ends. So the end of the BEAM waits for no thread.
#pragma once
#include "clock.h"
#include "nif.h"

namespace frame {
/// Gives the thread of a window a new order, in place of the one before. It takes the order at the next frame. The first order starts the thread.
void order(uint64_t window, const ErlNifPid& to, Bytes numbers);
/// Takes the order away, and returns null when neither the thread nor the card uses it, also when the window has no thread. After 2 s with no
/// answer: what the thread waits for.
const char* stop(uint64_t window);
/// The same for each window whose last order is for this device.
const char* stop_all(uint64_t device);
/// Only for tests: the next frame of this window says that the device is lost. False when the window has no thread.
bool lose(uint64_t window);
/// Sends one `{:vole, {:beat, at, step}}` to `to` at the next refresh of this window, or `{:vole, name, ...}` when `name` is not `:main`. `at` is that refresh in microseconds of Erlang's
/// monotonic time, and `step` the microseconds between two refreshes. With no images, or on Linux when the window is hidden, it takes 0.1 s. It always comes, also when the
/// window closes first. A process has at most one for each window, so a second call before it changes nothing. `periods` are the microseconds of a refresh
/// for each screen, 8 bytes each. Only a thread of the BEAM can call it. False when the window is not open.
bool beat(uint64_t window, const ErlNifPid& to, Term name, Bytes periods);
} // namespace frame
