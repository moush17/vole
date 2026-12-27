#include "frame.h"
#include "blank.h"
#include "cards.h"
#include "input.h"
#include "queue.h"
#include "thread.h"
#include "vk.h"
#include "window.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <iterator>
#include <map>
#include <mutex>
#include <optional>
#include <vector>

using namespace std::chrono_literals;

namespace {
constexpr int32_t LOST = -4;
constexpr int32_t OUT_OF_DATE = -1000001004;
constexpr int32_t SUBOPTIMAL = 1000001003;
/// How long one wait for an image can take, in ns. After it the thread looks for a new order or a stop.
constexpr uint64_t PATIENCE = 100'000'000;
/// How often a thread that is stopped looks if its window is still there.
constexpr auto REST = 1s;
constexpr uint64_t COLOR_OUTPUT = 0x400;
constexpr uint64_t ALL_COMMANDS = 0x10000;

/// The numbers of an order, 8 bytes each, in this order. After them: 4 for each image, and a semaphore for each image and one more.
struct Head {
    uint64_t id;
    uint64_t device;
    uint64_t queue;
    uint64_t swapchain;
    int32_t (*acquire)(uint64_t, const VkAcquireNextImageInfoKHR*, uint32_t*);
    int32_t (*submit)(uint64_t, uint32_t, const VkSubmitInfo2*, uint64_t);
    int32_t (*present)(uint64_t, const VkPresentInfoKHR*);
    int32_t (*wait_for_fences)(uint64_t, uint32_t, const uint64_t*, uint32_t, uint64_t);
    int32_t (*reset_fences)(uint64_t, uint32_t, const uint64_t*);
    int32_t (*query_results)(uint64_t, uint64_t, uint32_t, uint32_t, size_t, uint64_t*, uint64_t, uint32_t);
    /// The window. The thread draws one frame after each refresh of its screen. 0: the free images set the pace.
    uint64_t window;
    /// The clock tick after which nothing moves. The first frame after it is the last one. 0: no end.
    uint64_t end;
    /// The clock tick that is time 0 for the shaders.
    uint64_t zero;
    /// Two timestamps for each image, or 0.
    uint64_t pool;
    /// The stages that VK_EXT_present_timing reports, or 0, and the id of its clock.
    uint64_t stages;
    uint64_t domain;
    /// Memory for the last `log_len` frames, `ROW` numbers for each: id, awake, submitted, presented, start and end on the
    /// card, the moment when the image and its list were free, result, and the two sums of the mouse in the frame. Or 0. It is an address from `hold`, and the order keeps that memory.
    /// The first `log_len` frames of a swapchain also ask for `stages`, so its queue for times needs `log_len` places.
    volatile uint64_t* log;
    uint64_t log_len;
    /// The input block and its size, or 0. It is an address from `hold`, and the order keeps that memory.
    Input* input;
    uint64_t input_len;
    /// The size of the time block of one image.
    uint64_t room;
    /// The stages of the list that wait for the image. 0: color output.
    uint64_t stage;
    /// 1: each frame gets a number (VK_KHR_present_id2). `stages` needs it.
    uint64_t ids;
    uint64_t images;
};
constexpr size_t HEAD = sizeof(Head) / 8;
static_assert(sizeof(Head) == 24 * 8);
constexpr size_t ROW = 10;

struct Image {
    uint64_t list;
    /// The time block of this image, or null.
    volatile uint32_t* time;
    /// The card opens it when the image is drawn, and the screen waits for it.
    uint64_t drawn;
    /// Open when the card does not use the list.
    uint64_t fence;
};

struct Order {
    Head h;
    std::vector<Image> images;
    std::vector<uint64_t> semaphores;
    ErlNifPid to;
    Kept log;
    Kept input;
    Queues* queues;
};

/// The last good copy of an input block, without the write number and the sums. It lives across orders and stops, because Elixir can be
/// in the middle of a change then. It keeps its block, so no other block gets the same address.
struct Copy {
    Kept input;
    std::vector<uint8_t> good, fresh;

    /// Takes the block of a new order.
    void take(Kept block, size_t len) {
        const size_t size = block ? len - offsetof(Input, limit) : 0;
        if (block.get() != input.get() || size != good.size()) good.assign(size, 0);
        input = std::move(block);
        fresh.resize(size);
    }
    /// Puts the newest sums and the last good copy of the rest into a time block. Returns the sums.
    std::array<int64_t, 2> put(volatile uint32_t* time) {
        if (!input) return {};
        Input& from = *static_cast<Input*>(input.get());
        const std::atomic_ref writes(from.writes);
        const uint64_t before = writes.load(std::memory_order_acquire);
        std::memcpy(fresh.data(), from.limit, fresh.size());
        std::atomic_thread_fence(std::memory_order_acquire);
        if (before % 2 == 0 && writes.load(std::memory_order_relaxed) == before) std::swap(good, fresh);
        const std::array<int64_t, 2> sums{std::atomic_ref(from.sum[0]).load(), std::atomic_ref(from.sum[1]).load()};
        if (time) {
            uint8_t* at = const_cast<uint8_t*>(reinterpret_cast<volatile uint8_t*>(time)) + 16;
            std::memcpy(at, sums.data(), sizeof sums);
            std::memcpy(at + sizeof sums, good.data(), good.size());
        }
        return sums;
    }
};

/// What the thread knows about a swapchain across orders.
struct Chain {
    uint64_t swapchain;
    uint64_t spare;
    /// The semaphore that the last use of each image waited for. It is free again when the fence of the image is open.
    std::vector<uint64_t> used;
    /// The frame that each image showed last, if its card times are not in the log yet.
    std::vector<uint64_t> logged;
    /// The images whose list the card got since the last wait. Only their fences will open.
    std::vector<bool> sent;
};

/// A process that waits for the next refresh.
struct Beat {
    struct Free {
        void operator()(ErlNifEnv* e) const { enif_free_env(e); }
    };
    ErlNifPid to;
    /// It holds the name of the window.
    std::unique_ptr<ErlNifEnv, Free> memory;
    Term name;
    /// Erlang's monotonic time minus the clock of the frames, in ns.
    int64_t offset;
};

/// The time between two refreshes, in microseconds. A time can be too long, when the thread did not wait for each refresh, or too short, after one that it saw late. So the middle one
/// of the last times counts, and the rate of a screen that is next to it.
class Period {
    std::array<uint64_t, 8> times{};
    size_t n = 0;
    uint64_t last = 0;

public:
    void saw(uint64_t now) {
        times[n++ % times.size()] = now - std::exchange(last, now);
    }
    uint64_t micros(const std::vector<uint64_t>& known, uint64_t per_second) const {
        auto sorted = times;
        std::ranges::sort(sorted);
        // The first one began at 0, and one of a second or more was a sleep.
        const auto from = std::ranges::upper_bound(sorted, 0u), to = std::ranges::lower_bound(sorted, per_second);
        const uint64_t middle = from < to ? from[(to - from - 1) / 2] * 1'000'000 / per_second : UINT64_MAX;
        if (known.empty()) return middle == UINT64_MAX ? 16'667 : middle;
        const auto gap = [&](uint64_t p) { return p > middle ? p - middle : middle - p; };
        return *std::ranges::min_element(known, {}, gap);
    }
};

/// What the thread of one window shares with the calls of Elixir. `threads_lock` is for `stop` and `order`.
struct Shared {
    std::condition_variable changed;
    bool stop = false;
    std::optional<Order> order;
    /// Of the last order.
    uint64_t device = 0;
    /// What the thread does now, for the answer of `stop`.
    std::atomic<const char*> step{"order"};
    std::atomic<bool> lose{false};
    /// The processes that wait for a refresh, and the periods of the screens in microseconds.
    std::vector<Beat> beats;
    std::vector<uint64_t> periods;
    /// Those whose refresh came and who have no message yet. Only the thread changes it, with the lock. And only for the thread: that refresh in ns, and the period.
    std::vector<Beat> told;
    uint64_t told_at = 0, told_step = 0;
    /// Set while an order or a stop waits for the thread. It ends the wait for a refresh when only a beat needs it.
    std::atomic<bool> woken{false};
    std::shared_ptr<Blank> blank;
    void wake(uint64_t window) {
        woken = true;
        if (blank) blank->wake(window);
        changed.notify_all();
    }
};
std::mutex threads_lock;
/// The windows that have a thread. Never destroyed, because the threads can live until the BEAM ends.
std::map<uint64_t, std::shared_ptr<Shared>>& threads = *new std::map<uint64_t, std::shared_ptr<Shared>>;
/// The caller has the lock.
std::shared_ptr<Shared> find(uint64_t window) {
    const auto i = threads.find(window);
    return i == threads.end() ? nullptr : i->second;
}

uint64_t address(const void* p) { return reinterpret_cast<uint64_t>(p); }

/// {:frame, what, id of the order, result}
void say(const Order& o, const char* what, int32_t result) {
    nif::send(o.to, [&](Env e) { return nif::tuple(e, {nif::atom(e, "frame"), nif::atom(e, what), nif::number(e, o.h.id), nif::integer_term(e, result)}); });
}

uint64_t to_ns(uint64_t ticks, uint64_t per_second) { return ticks / per_second * 1'000'000'000 + ticks % per_second * 1'000'000'000 / per_second; }

/// Takes the processes that wait for the refresh at the tick `now`. One that asks later gets the next refresh. The caller has no lock.
void take(Shared& shared, const Period& period, uint64_t now, uint64_t per_second) {
    std::lock_guard guard(threads_lock);
    if (shared.beats.empty()) return;
    std::ranges::move(shared.beats, std::back_inserter(shared.told));
    shared.beats.clear();
    shared.told_at = to_ns(now, per_second);
    shared.told_step = period.micros(shared.periods, per_second);
}
/// Tells them. The caller has no lock. The messages go out with it, so a second call of a process comes before its message and adds none, or after it.
void answer(Shared& shared) {
    // Only this thread changes it.
    if (shared.told.empty()) return;
    std::lock_guard guard(threads_lock);
    for (const Beat& b : std::exchange(shared.told, {})) {
        const int64_t at = (static_cast<int64_t>(shared.told_at) + b.offset) / 1000;
        const uint64_t step = shared.told_step;
        nif::send(b.to, [&](Env e) {
            const Term vole = nif::atom(e, "vole"), beat = nif::tuple(e, {nif::atom(e, "beat"), nif::integer_term(e, at), nif::number(e, step)});
            return enif_is_identical(b.name, nif::atom(b.memory.get(), "main")) ? nif::tuple(e, {vole, beat}) : nif::tuple(e, {vole, enif_make_copy(e, b.name), beat});
        });
    }
}

/// Waits as long as the card needs. A frame can wait for a screen that stands still, so there is no limit here.
int32_t wait_for_card(const Head& h, const Image& image) { return h.wait_for_fences(h.device, 1, &image.fence, 1, UINT64_MAX); }

/// Writes the card's times of the last frame of image `i` into the log. Its fence is open.
void log_card(const Head& h, Chain& c, size_t i, uint64_t next) {
    const uint64_t id = std::exchange(c.logged[i], 0);
    if (id == 0 || h.pool == 0 || !h.log || next - id > h.log_len) return;
    uint64_t* at = const_cast<uint64_t*>(h.log) + (id - 1) % h.log_len * ROW + 4;
    h.query_results(h.device, h.pool, static_cast<uint32_t>(i) * 2, 2, 16, at, 8, 1);
}

/// Waits until the card is done with each list that it got, and writes the last times. It takes as long as the card needs: a card
/// that hangs is reset by Windows after some seconds, and then the wait ends with "lost".
void wait_for_all(Shared& shared, const Order& o, Chain& c, uint64_t next) {
    shared.step = "last_fences";
    for (size_t i = 0; i < o.images.size(); i++) {
        if (!c.sent[i]) continue;
        c.sent[i] = false;
        wait_for_card(o.h, o.images[i]);
        log_card(o.h, c, i, next);
    }
}

/// How a frame ended. `error` is a result of Vulkan that ends the order, or 0. `more` is false after the last frame.
struct Shown {
    bool more;
    int32_t error;
};

Shown show(Shared& shared, const Order& o, Chain& c, Copy& copy, Blank& blank, uint64_t& next, uint64_t per_second, uint64_t awake) {
    const Head& h = o.h;
    if (shared.lose.exchange(false)) return {false, LOST};

    uint32_t index = 0;
    const VkAcquireNextImageInfoKHR a{.sType = 1000060010, .swapchain = h.swapchain, .timeout = PATIENCE, .semaphore = c.spare, .deviceMask = 1};
    shared.step = "acquire";
    const int32_t got = h.acquire(h.device, &a, &index);
    if (got == 1 || got == 2) return {true, 0}; // no image yet
    if (got != 0 && got != SUBOPTIMAL) return {false, got};
    if (index >= o.images.size()) return {false, OUT_OF_DATE};
    const Image& image = o.images[index];
    // From here the image must go to the screen, because the semaphore is in use.
    const uint64_t ready = std::exchange(c.spare, c.used[index]);
    c.used[index] = ready;
    shared.step = "fence";
    if (const int32_t e = wait_for_card(h, image)) return {false, e};
    log_card(h, c, index, next);
    c.sent[index] = false;
    if (const int32_t e = h.reset_fences(h.device, 1, &image.fence)) return {false, e};

    // The card is done with this block, so a plain write is safe.
    const uint64_t t = frame::now();
    if (image.time) {
        const uint64_t passed = t - h.zero;
        // In two parts, because the product of the whole number does not fit in 64 bits after 21 days.
        *image.time = static_cast<uint32_t>(passed / per_second * 1'000'000 + passed % per_second * 1'000'000 / per_second);
    }
    const auto sums = copy.put(image.time);

    const VkSemaphoreSubmitInfo wait{.sType = 1000314005, .semaphore = ready, .stageMask = h.stage ? h.stage : COLOR_OUTPUT};
    const VkSemaphoreSubmitInfo signal{.sType = 1000314005, .semaphore = image.drawn, .stageMask = ALL_COMMANDS};
    const VkCommandBufferSubmitInfo list{.sType = 1000314006, .commandBuffer = image.list};
    const VkSubmitInfo2 s{.sType = 1000314004,
                          .waitSemaphoreInfoCount = 1,
                          .pWaitSemaphoreInfos = address(&wait),
                          .commandBufferInfoCount = 1,
                          .pCommandBufferInfos = address(&list),
                          .signalSemaphoreInfoCount = 1,
                          .pSignalSemaphoreInfos = address(&signal)};
    shared.step = "submit";
    if (const int32_t e = with_queue(*o.queues, h.queue, [&] { return h.submit(h.queue, 1, &s, image.fence); })) return {false, e};
    const uint64_t submitted = frame::now();
    c.sent[index] = true;

    const uint64_t id = next;
    // The log is as old as the swapchain, and `stop` does not clear it. So an empty row means that the queue for times has a place.
    const bool ask = h.stages != 0 && h.log && h.log[(id - 1) % h.log_len * ROW] == 0;
    const VkPresentTimingInfoEXT timing{.sType = 1000208004, .timeDomainId = h.domain, .presentStageQueries = static_cast<uint32_t>(h.stages)};
    const VkPresentTimingsInfoEXT timings{.sType = 1000208003, .swapchainCount = 1, .pTimingInfos = address(&timing)};
    const VkPresentId2KHR ids{.sType = 1000479001, .pNext = ask ? address(&timings) : 0, .swapchainCount = 1, .pPresentIds = address(&id)};
    const VkPresentInfoKHR p{.sType = 1000001001,
                             .pNext = h.ids ? address(&ids) : 0,
                             .waitSemaphoreCount = 1,
                             .pWaitSemaphores = address(&image.drawn),
                             .swapchainCount = 1,
                             .pSwapchains = address(&h.swapchain),
                             .pImageIndices = address(&index)};
    shared.step = "present";
    if (h.window) blank.ask(h.window);
    const int32_t result = with_queue(*o.queues, h.queue, [&] { return h.present(h.queue, &p); });
    next++;
    if (h.log) {
        volatile uint64_t* at = h.log + (id - 1) % h.log_len * ROW;
        const uint64_t row[ROW] = {id, awake, submitted, frame::now(), 0, 0, t, static_cast<uint64_t>(static_cast<int64_t>(result)), static_cast<uint64_t>(sums[0]), static_cast<uint64_t>(sums[1])};
        for (size_t k = 0; k < ROW; k++) at[k] = row[k];
        c.logged[index] = id;
    }
    if (result) return {false, result};
    return {h.end == 0 || t < h.end, 0};
}

struct Showing {
    Order order;
    Chain chain;
};

void run(uint64_t window, Shared& shared) {
    // Without this priority a full PC wakes the thread up to 100 ms late.
    const GamePriority game{};
    bool slow = !game;
    const uint64_t per_second = frame::ticks_per_second();
    std::optional<Showing> showing;
    // The number of the next frame. It never starts again, because Vulkan wants rising numbers on a swapchain.
    uint64_t next = 1;
    bool asleep = false;
    const auto own = std::make_shared<Blank>();
    Blank& blank = *own;
    {
        std::lock_guard guard(threads_lock);
        shared.blank = own;
    }
    Period period;
    // The tick of the last refresh, or 0 when a frame used it.
    uint64_t awake = 0;
    // When the next beat is due while there are no images.
    auto due = std::chrono::steady_clock::now() + PATIENCE_FOR_REFRESH;
    Copy copy;
    // The swapchain that an error ended, and the error.
    uint64_t ended = 0;
    int32_t ended_by = 0;
    for (;;) {
        std::optional<Order> fresh;
        {
            std::unique_lock guard(threads_lock);
            for (;;) {
                shared.woken = false;
                if (shared.stop) {
                    if (showing) {
                        // Without the lock, because this can take as long as the card needs.
                        guard.unlock();
                        answer(shared);
                        wait_for_all(shared, showing->order, showing->chain, next);
                        showing.reset();
                        due = std::chrono::steady_clock::now() + PATIENCE_FOR_REFRESH;
                        guard.lock();
                    }
                    // Elixir can destroy it now, and a new one can have the same number.
                    ended = 0;
                    ended_by = 0;
                    shared.stop = false;
                    shared.changed.notify_all();
                }
                if (shared.order) {
                    fresh = std::exchange(shared.order, std::nullopt);
                    break;
                }
                if (showing && (!asleep || !shared.beats.empty())) break;
                if (!shared.beats.empty()) {
                    if (shared.changed.wait_until(guard, due) == std::cv_status::timeout && !shared.beats.empty()) {
                        guard.unlock();
                        take(shared, period, frame::now(), per_second);
                        answer(shared);
                        due = std::chrono::steady_clock::now() + PATIENCE_FOR_REFRESH;
                        guard.lock();
                    }
                    continue;
                }
                // After an error only a stop says that Elixir knows of it.
                if (showing || ended) {
                    shared.changed.wait(guard);
                } else if (shared.changed.wait_for(guard, REST) == std::cv_status::timeout && !shared.stop && !shared.order && shared.beats.empty() && !has_window(window)) {
                    threads.erase(window);
                    return;
                }
            }
        }
        if (fresh) {
            Order& o = *fresh;
            if (o.h.swapchain == ended) {
                // Elixir sent it before it read "stopped".
                say(o, "stopped", ended_by);
                continue;
            }
            // The thread slept after that refresh, so the frame begins now.
            if (awake && (asleep || !showing)) awake = frame::now();
            asleep = false;
            if (std::exchange(slow, false)) say(o, "slow", 0);
            const size_t n = o.images.size();
            Chain chain{o.h.swapchain, o.semaphores.back(), {o.semaphores.begin(), o.semaphores.end() - 1}, std::vector<uint64_t>(n), std::vector<bool>(n)};
            if (showing) {
                wait_for_all(shared, showing->order, showing->chain, next);
                say(showing->order, "released", 0);
                if (showing->chain.swapchain == o.h.swapchain && showing->chain.used.size() == n) chain = std::move(showing->chain);
            }
            copy.take(std::move(o.input), o.h.input_len);
            showing.emplace(std::move(o), std::move(chain));
        }
        if (asleep || (showing->order.h.window && !awake)) {
            shared.step = "refresh";
            if (asleep) blank.ask_alone(window);
            // An order can use the last refresh at once when no frame did.
            if (blank.wait(window, asleep && awake ? &shared.woken : nullptr)) {
                awake = frame::now();
                period.saw(awake);
                take(shared, period, awake, per_second);
                if (asleep) answer(shared);
            }
            // A newer order can be there.
            continue;
        }
        const Shown shown = show(shared, showing->order, showing->chain, copy, blank, next, per_second, awake ? awake : frame::now());
        awake = 0;
        // After the frame, because a message that wakes the BEAM can take 0.1 ms.
        answer(shared);
        if (shown.error) {
            wait_for_all(shared, showing->order, showing->chain, next);
            say(showing->order, "stopped", shown.error);
            ended = showing->order.h.swapchain;
            ended_by = shown.error;
            showing.reset();
        } else if (!shown.more) {
            asleep = true;
            wait_for_all(shared, showing->order, showing->chain, next);
            say(showing->order, "asleep", 0);
        }
    }
}

/// The thread. When an exception ends it, a later order starts a new one, and `stop` does not wait for the old one.
void run_or_reset(uint64_t window, Shared& shared) {
    try {
        run(window, shared);
    } catch (...) {
        {
            std::lock_guard guard(threads_lock);
            threads.erase(window);
            shared.stop = false;
            shared.order.reset();
            shared.changed.notify_all();
        }
        // After the list, because nobody can ask a thread that is not in it.
        take(shared, {}, frame::now(), frame::ticks_per_second());
        answer(shared);
    }
}

/// The thread of a window, and a new one when it has none. The caller has the lock, and the new thread waits for it, so it finds what the caller leaves.
std::shared_ptr<Shared> thread_of(uint64_t window) {
    std::shared_ptr<Shared> shared = find(window);
    if (shared) return shared;
    shared = std::make_shared<Shared>();
    threads.emplace(window, shared);
    if (!start(L"frame", [window, shared] { run_or_reset(window, *shared); })) {
        threads.erase(window);
        throw Bad{};
    }
    return shared;
}
} // namespace

void frame::order(uint64_t window, const ErlNifPid& to, Bytes b) {
    if (b.size() % 8 != 0 || b.size() / 8 < HEAD) throw Bad{};
    std::vector<uint64_t> n(b.size() / 8);
    std::memcpy(n.data(), b.data(), b.size());
    Head h;
    std::memcpy(&h, n.data(), sizeof h);
    // The thread waits for the refreshes of its own window, or for none.
    if (h.window != 0 && h.window != window) throw Bad{};
    if (h.images == 0 || h.images > 64 || n.size() != HEAD + h.images * 5 + 1 || !h.acquire || !h.submit || !h.present || !h.wait_for_fences || !h.reset_fences ||
        !h.query_results || (h.log && (h.log_len == 0 || h.log_len > enif_sizeof_resource(const_cast<uint64_t*>(h.log)) / (ROW * 8))))
        throw Bad{};
    // The copy goes to 16 and leaves the write number out.
    if (h.input && (h.input_len < sizeof(Input) || h.input_len > enif_sizeof_resource(h.input) || h.room < 8 || h.input_len > h.room - 8)) throw Bad{};
    std::vector<Image> images(h.images);
    static_assert(sizeof(Image) == 4 * 8);
    std::memcpy(images.data(), &n[HEAD], h.images * sizeof(Image));
    Order fresh{h, std::move(images), {n.begin() + HEAD + h.images * 4, n.end()}, to, keep(const_cast<uint64_t*>(h.log)), keep(h.input), queues};

    std::lock_guard guard(threads_lock);
    // After the order took `queues` (queue.h).
    if (cards::gone(h.device)) throw Bad{};
    const std::shared_ptr<Shared> shared = thread_of(window);
    shared->device = h.device;
    // The thread never saw the old one.
    if (const auto old = std::exchange(shared->order, std::move(fresh))) say(*old, "released", 0);
    shared->wake(window);
}

bool frame::beat(uint64_t window, const ErlNifPid& to, Term name, Bytes periods) {
    if (periods.size() % 8 != 0) throw Bad{};
    if (!has_window(window)) return false;
    Beat fresh{to, std::unique_ptr<ErlNifEnv, Beat::Free>(enif_alloc_env()), 0, enif_monotonic_time(ERL_NIF_NSEC) - static_cast<int64_t>(to_ns(now(), ticks_per_second()))};
    if (!fresh.memory) throw Bad{};
    fresh.name = enif_make_copy(fresh.memory.get(), name);

    std::lock_guard guard(threads_lock);
    const std::shared_ptr<Shared> shared = thread_of(window);
    shared->periods.resize(periods.size() / 8);
    if (!periods.empty()) std::memcpy(shared->periods.data(), periods.data(), periods.size());
    const auto same = [&](const Beat& b) { return enif_compare_pids(&b.to, &to) == 0; };
    if (std::ranges::any_of(shared->beats, same) || std::ranges::any_of(shared->told, same)) return true;
    shared->beats.push_back(std::move(fresh));
    shared->changed.notify_all();
    return true;
}

const char* frame::stop(uint64_t window) {
    std::unique_lock guard(threads_lock);
    const std::shared_ptr<Shared> shared = find(window);
    if (!shared) return nullptr;
    shared->order.reset();
    shared->stop = true;
    shared->wake(window);
    return shared->changed.wait_for(guard, 2s, [&] { return !shared->stop; }) ? nullptr : shared->step.load();
}

const char* frame::stop_all(uint64_t device) {
    std::vector<uint64_t> windows;
    {
        std::lock_guard guard(threads_lock);
        for (const auto& [window, shared] : threads)
            if (shared->device == device) windows.push_back(window);
    }
    for (const uint64_t window : windows)
        if (const char* step = stop(window)) return step;
    return nullptr;
}

bool frame::lose(uint64_t window) {
    std::lock_guard guard(threads_lock);
    const std::shared_ptr<Shared> shared = find(window);
    if (shared) shared->lose = true;
    return shared != nullptr;
}
