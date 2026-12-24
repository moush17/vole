// shortcut: one thread and one window for each BEAM. Give each window its own `Shared` when a program needs two.
#include "frame.h"
#include "blank.h"
#include "input.h"
#include "queue.h"
#include "thread.h"
#include "vk.h"
#include <array>
#include <condition_variable>
#include <cstddef>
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
    /// The first frame on this swapchain.
    uint64_t first;
    uint64_t spare;
    /// The semaphore that the last use of each image waited for. It is free again when the fence of the image is open.
    std::vector<uint64_t> used;
    /// The frame that each image showed last, if its card times are not in the log yet.
    std::vector<uint64_t> logged;
    /// The images whose list the card got since the last wait. Only their fences will open.
    std::vector<bool> sent;
};

struct Shared {
    std::mutex lock;
    std::condition_variable changed;
    bool started = false, stop = false;
    std::optional<Order> order;
};
// Never destroyed, because the thread lives until the BEAM ends.
Shared& shared = *new Shared;

/// What the thread does now, for the answer of `stop`.
std::atomic<const char*> step{"order"};

uint64_t address(const void* p) { return reinterpret_cast<uint64_t>(p); }

/// {:frame, what, id of the order, result}
void say(const Order& o, const char* what, int32_t result) {
    nif::send(o.to, [&](Env e) { return nif::tuple(e, {nif::atom(e, "frame"), nif::atom(e, what), nif::number(e, o.h.id), nif::integer_term(e, result)}); });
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
void wait_for_all(const Order& o, Chain& c, uint64_t next) {
    step = "last_fences";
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

Shown show(const Order& o, Chain& c, Copy& copy, Blank& blank, uint64_t& next, uint64_t per_second) {
    const Head& h = o.h;
    if (frame::lose.exchange(false)) return {false, LOST};
    step = "refresh";
    if (h.window) blank.wait(h.window);
    const uint64_t awake = frame::now();

    uint32_t index = 0;
    const VkAcquireNextImageInfoKHR a{.sType = 1000060010, .swapchain = h.swapchain, .timeout = PATIENCE, .semaphore = c.spare, .deviceMask = 1};
    step = "acquire";
    const int32_t got = h.acquire(h.device, &a, &index);
    if (got == 1 || got == 2) return {true, 0}; // no image yet
    if (got != 0 && got != SUBOPTIMAL) return {false, got};
    if (index >= o.images.size()) return {false, OUT_OF_DATE};
    const Image& image = o.images[index];
    // From here the image must go to the screen, because the semaphore is in use.
    const uint64_t ready = std::exchange(c.spare, c.used[index]);
    c.used[index] = ready;
    step = "fence";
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
    step = "submit";
    if (const int32_t e = with_queue([&] { return h.submit(h.queue, 1, &s, image.fence); })) return {false, e};
    const uint64_t submitted = frame::now();
    c.sent[index] = true;

    const uint64_t id = next;
    const bool ask = h.stages != 0 && id - c.first < h.log_len;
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
    step = "present";
    const int32_t result = with_queue([&] { return h.present(h.queue, &p); });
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

void run() {
    // Without this priority a full PC wakes the thread up to 100 ms late.
    bool slow = !game_priority();
    const uint64_t per_second = frame::ticks_per_second();
    std::optional<Showing> showing;
    // The number of the next frame. It never starts again, because Vulkan wants rising numbers on a swapchain.
    uint64_t next = 1;
    bool asleep = false;
    Blank blank;
    Copy copy;
    // The swapchain that an error ended, and the error.
    uint64_t ended = 0;
    int32_t ended_by = 0;
    for (;;) {
        std::optional<Order> fresh;
        {
            std::unique_lock lock(shared.lock);
            for (;;) {
                if (shared.stop) {
                    if (showing) {
                        // Without the lock, because this can take as long as the card needs.
                        lock.unlock();
                        wait_for_all(showing->order, showing->chain, next);
                        showing.reset();
                        lock.lock();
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
                if (showing && !asleep) break;
                shared.changed.wait(lock);
            }
        }
        if (fresh) {
            Order& o = *fresh;
            if (o.h.swapchain == ended) {
                // Elixir sent it before it read "stopped".
                say(o, "stopped", ended_by);
                continue;
            }
            asleep = false;
            if (std::exchange(slow, false)) say(o, "slow", 0);
            const size_t n = o.images.size();
            Chain chain{o.h.swapchain, next, o.semaphores.back(), {o.semaphores.begin(), o.semaphores.end() - 1}, std::vector<uint64_t>(n), std::vector<bool>(n)};
            if (showing) {
                wait_for_all(showing->order, showing->chain, next);
                say(showing->order, "released", 0);
                if (showing->chain.swapchain == o.h.swapchain && showing->chain.used.size() == n) chain = std::move(showing->chain);
            }
            copy.take(std::move(o.input), o.h.input_len);
            showing.emplace(std::move(o), std::move(chain));
        }
        const Shown shown = show(showing->order, showing->chain, copy, blank, next, per_second);
        if (shown.error) {
            wait_for_all(showing->order, showing->chain, next);
            say(showing->order, "stopped", shown.error);
            ended = showing->order.h.swapchain;
            ended_by = shown.error;
            showing.reset();
        } else if (!shown.more) {
            asleep = true;
            wait_for_all(showing->order, showing->chain, next);
            say(showing->order, "asleep", 0);
        }
    }
}

/// The thread. When an exception ends it, a later order starts a new one, and `stop` does not wait for the old one.
void run_or_reset() {
    try {
        run();
    } catch (...) {
        std::lock_guard lock(shared.lock);
        shared.started = shared.stop = false;
        shared.order.reset();
        shared.changed.notify_all();
    }
}
} // namespace

uint64_t frame::now() {
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return t.QuadPart;
}
uint64_t frame::ticks_per_second() {
    LARGE_INTEGER t;
    QueryPerformanceFrequency(&t);
    return t.QuadPart;
}

void frame::order(const ErlNifPid& to, Bytes b) {
    if (b.size() % 8 != 0 || b.size() / 8 < HEAD) throw Bad{};
    std::vector<uint64_t> n(b.size() / 8);
    std::memcpy(n.data(), b.data(), b.size());
    Head h;
    std::memcpy(&h, n.data(), sizeof h);
    if (h.images == 0 || h.images > 64 || n.size() != HEAD + h.images * 5 + 1 || !h.acquire || !h.submit || !h.present || !h.wait_for_fences || !h.reset_fences ||
        !h.query_results || (h.log && (h.log_len == 0 || h.log_len > enif_sizeof_resource(const_cast<uint64_t*>(h.log)) / (ROW * 8))))
        throw Bad{};
    // The copy goes to 16 and leaves the write number out.
    if (h.input && (h.input_len < sizeof(Input) || h.input_len > enif_sizeof_resource(h.input) || h.room < 8 || h.input_len > h.room - 8)) throw Bad{};
    std::vector<Image> images(h.images);
    static_assert(sizeof(Image) == 4 * 8);
    std::memcpy(images.data(), &n[HEAD], h.images * sizeof(Image));
    Order fresh{h, std::move(images), {n.begin() + HEAD + h.images * 4, n.end()}, to, keep(const_cast<uint64_t*>(h.log)), keep(h.input)};

    std::lock_guard lock(shared.lock);
    // The thread never saw the old one.
    if (const auto old = std::exchange(shared.order, std::move(fresh))) say(*old, "released", 0);
    if (!shared.started) {
        if (!start(L"frame", run_or_reset)) throw Bad{};
        shared.started = true;
    }
    shared.changed.notify_all();
}

const char* frame::stop() {
    std::unique_lock lock(shared.lock);
    shared.order.reset();
    if (!shared.started) return nullptr;
    shared.stop = true;
    shared.changed.notify_all();
    return shared.changed.wait_for(lock, 2s, [] { return !shared.stop; }) ? nullptr : step.load();
}
