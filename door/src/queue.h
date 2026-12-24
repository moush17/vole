// Vulkan allows one user of a queue at a time. On a card with one queue, the frame thread and the calls of Elixir share it, and this lock
// is for them. It holds for one call of Vulkan, so no Elixir runs while a thread has it. With two queues nobody takes it.
#pragma once
#include <atomic>
#include <mutex>

inline std::atomic<bool> queue_shared{false};
inline std::mutex queue_lock;

/// Runs one call that uses a queue.
template <class F> auto with_queue(F call) {
    std::unique_lock lock(queue_lock, std::defer_lock);
    if (queue_shared) lock.lock();
    return call();
}
