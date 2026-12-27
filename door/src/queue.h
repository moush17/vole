// Vulkan allows one user of a queue at a time. The frame threads of all windows share one queue, on many cards also with the calls of Elixir, and this
// lock is for them. It holds for one call of Vulkan, so no Elixir runs while a thread has it. A present has it, and so does a wait for the queue: the
// other windows can miss a frame then. A thread that has it takes no other lock of the door.
#pragma once
#include <atomic>
#include <cstdint>
#include <mutex>

struct Queues {
    std::mutex lock;
    std::atomic<bool> shared{false};
    /// A queue that no frame thread uses, or 0. Its calls take no turns, so a wait for the uploads of a program holds up no frame.
    std::atomic<uint64_t> alone{0};
};
/// Those of the card of now. A call that hangs can have the lock for ever, so `cards::leave` puts new ones here, and all users of the old card stay with the old ones: who
/// makes calls takes the pointer first, and then asks if the card is gone. Never destroyed, because threads can run until the BEAM ends.
inline std::atomic<Queues*> queues{new Queues};

/// Runs one call that uses `queue`. A device in its place stands for all of its queues.
template <class F> auto with_queue(Queues& q, uint64_t queue, F call) {
    std::unique_lock lock(q.lock, std::defer_lock);
    if (q.shared && queue != q.alone) lock.lock();
    return call();
}
