// The frame thread. It shows the prepared command lists of one window, and no Elixir runs in a frame.
// Elixir makes the swapchain, the lists and the locks, and hands them over as an order. It owns them all the time.
//
// The rules for Elixir:
// - One process gives orders and stops. An order between a stop and `vkDeviceWaitIdle` would break Vulkan's rules.
// - An order for the same swapchain has the same semaphores and fences. The thread goes on with the ones it knows.
// - "released" means that the card is done with the lists of an order. The screen can still use the swapchain and `drawn`:
//   before one of them is destroyed or replaced, stop the thread (also after "stopped") and call `vkQueueWaitIdle`.
// - After "stopped", the swapchain, the semaphores and the fences must be new.
// - Two frames can overlap on the card, because each image has its own list. So a list that writes to a buffer or an image that the
//   lists share begins with a barrier.
// - `input` of an order is an input block (input.h). The thread copies it into the time block of the image in each frame: the time is at
//   0, the sums at 16, the limits at 32 and the program's part at 64. While Elixir changes the block, the thread uses its last good copy of
//   all but the sums.
// - While the thread runs, it alone uses its queue, unless `queue_shared` is on (queue.h).
// - While the thread runs, it alone uses the swapchain. Read the times of VK_EXT_present_timing after a stop.
#pragma once
#include "nif.h"
#include <atomic>

namespace frame {
uint64_t now();
uint64_t ticks_per_second();
/// Gives the thread a new order. It takes the order at the next frame.
void order(const ErlNifPid& to, Bytes numbers);
/// Takes the order away, and returns null when neither the thread nor the card uses it. After 2 s with no answer: what the thread waits for.
const char* stop();
/// Only for tests: the next frame says that the device is lost.
inline std::atomic<bool> lose{false};
} // namespace frame
