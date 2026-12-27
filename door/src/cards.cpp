#include "cards.h"
#include "frame.h"
#include "queue.h"
#include <algorithm>
#include <chrono>
#include <deque>
#include <map>
#include <mutex>
#include <ranges>
#include <thread>
#include <utility>
#ifdef __GLIBC__
#include <malloc.h>
#endif

namespace {
using cards::Kind;
using cards::Turn;

struct Object {
    /// Vulkan can give the same number two times.
    uint32_t count;
    /// Which one came first.
    uint64_t order;
};
/// An instance or a device.
struct Card {
    uint64_t handle;
    /// Of a device, or 0.
    uint64_t instance;
    /// The function that ends each kind.
    std::vector<uint64_t> functions;
    /// By kind and number, because two kinds can have the same number.
    std::map<std::pair<uint32_t, uint64_t>, Object> objects;
    std::vector<uint64_t> queues;
};
struct Owner {
    ErlNifPid pid;
    uint64_t loader;
    /// No new users.
    bool over = false;
    /// A `finish` works on it.
    bool busy = false;
    /// After `leave`. It stays in the list until a `finish` that hangs comes back.
    bool left = false;
    std::vector<ErlNifPid> users;
    std::vector<Card> cards;
};

std::mutex cards_lock;
// Never destroyed, because calls can run until the BEAM ends.
std::deque<Turn>& turns = *new std::deque<Turn>;
std::vector<std::shared_ptr<Owner>>& owners = *new std::vector<std::shared_ptr<Owner>>;
uint64_t orders = 0;

// shortcut: the last 64 numbers that are gone, which is 16 cards or more. An older one is a number as any other.
constexpr size_t MOST = 64;
std::atomic<uint64_t> gone_ones[MOST];
/// How many of them a call must look at. 0 until the first card ends.
std::atomic<size_t> gone_count{0};
size_t gone_next = 0;

bool same(const ErlNifPid& a, const ErlNifPid& b) { return enif_compare_pids(&a, &b) == 0; }
bool alive(Env env, ErlNifPid pid) { return enif_is_process_alive(env, &pid) != 0; }

// The caller of these has the lock.
std::shared_ptr<Owner> owner_of(const ErlNifPid& pid) {
    const auto i = std::ranges::find_if(owners, [&](const auto& o) { return same(o->pid, pid); });
    return i == owners.end() ? nullptr : *i;
}
Card* card_of(uint64_t handle) {
    for (const auto& o : owners)
        for (Card& c : o->cards)
            if (c.handle == handle) return &c;
    return nullptr;
}
void add_gone(uint64_t handle) {
    if (cards::gone(handle)) return;
    gone_ones[gone_next++ % MOST] = handle;
    gone_count = std::min(gone_next, MOST);
}
/// A new device or queue has this number now.
void drop_gone(uint64_t handle) {
    for (auto& g : gone_ones)
        if (g == handle) g = 0;
}
void add_gone(const Card& c) {
    add_gone(c.handle);
    for (const uint64_t q : c.queues) add_gone(q);
}

/// Is this device, queue or instance one of the owner? The caller does not have the lock.
bool belongs(const Owner& o, uint64_t handle) {
    std::lock_guard guard(cards_lock);
    return std::ranges::any_of(o.cards, [&](const Card& c) { return c.handle == handle || std::ranges::find(c.queues, handle) != c.queues.end(); });
}

/// Waits until each call that runs now is over, but for those that are only for other cards. False after 2 s.
bool wait_for_calls(const Owner& o) {
    std::vector<std::pair<const Turn*, uint64_t>> running;
    {
        std::lock_guard guard(cards_lock);
        for (const Turn& t : turns)
            if (const uint64_t n = t.n; n % 2 == 1) running.emplace_back(&t, n);
    }
    const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(2);
    for (const auto& [t, n] : running)
        while (t->n == n) {
            if (const uint64_t card = t->card.load(std::memory_order_acquire); card && !belongs(o, card)) break;
            if (std::chrono::steady_clock::now() > end) return false;
            std::this_thread::sleep_for(std::chrono::microseconds(200));
        }
    return true;
}

using EndObject = void (*)(uint64_t card, uint64_t object, const void* allocator);
using EndCard = void (*)(uint64_t card, const void* allocator);
using WaitIdle = int32_t (*)(uint64_t device);
using Lookup = uint64_t (*)(uint64_t instance, const char* name);

/// Nobody else uses the card, and it is out of the lists.
void destroy(const Card& c, uint64_t loader) {
    const auto function = [&](uint32_t kind) { return kind < c.functions.size() ? c.functions[kind] : 0; };
    // A lost device has no work, so the answer does not matter.
    if (const uint64_t f = c.instance ? function(cards::QUEUE) : 0) reinterpret_cast<WaitIdle>(f)(c.handle);
    std::vector<std::pair<std::pair<uint32_t, uint64_t>, Object>> all(c.objects.begin(), c.objects.end());
    // From the newest to the oldest, so a view goes before its image. The memory goes last.
    std::ranges::sort(all, [](const auto& a, const auto& b) { return std::pair(a.first.first == cards::MEMORY, b.second.order) < std::pair(b.first.first == cards::MEMORY, a.second.order); });
    for (const auto& [key, object] : all)
        if (const uint64_t f = function(key.first))
            for (uint32_t i = 0; i < object.count; i++) reinterpret_cast<EndObject>(f)(c.handle, key.second, nullptr);
    uint64_t end = function(c.instance ? cards::DEVICE : cards::INSTANCE);
    // The owner died right after it made the instance.
    if (!end && !c.instance && loader) end = reinterpret_cast<Lookup>(loader)(c.handle, "vkDestroyInstance");
    if (end) reinterpret_cast<EndCard>(end)(c.handle, nullptr);
}
} // namespace

cards::Running::Running(Env env)
    : turn([]() -> Turn& {
          thread_local Turn* const mine = [] {
              std::lock_guard guard(cards_lock);
              return &turns.emplace_back();
          }();
          return *mine;
      }()) {
    turn.n.store(turn.n.load(std::memory_order_relaxed) + 1);
    // The look at the process is a plain read of the BEAM. Without this, ARM can read first and store later, and then `finish` does not see the call of a process that just died.
    std::atomic_thread_fence(std::memory_order_seq_cst);
    if (!enif_is_current_process_alive(env)) {
        over();
        throw Bad{};
    }
}

bool cards::gone(uint64_t handle) noexcept {
    const size_t n = gone_count;
    if (n == 0 || handle == 0) return false;
    for (size_t i = 0; i < n; i++)
        if (gone_ones[i] == handle) return true;
    return false;
}

void cards::made(uint32_t kind, uint64_t first, const uint64_t* handles, size_t count) {
    std::lock_guard guard(cards_lock);
    if (kind <= QUEUE) drop_gone(handles[0]);
    if (kind <= DEVICE) {
        ErlNifPid self;
        const auto o = nif::caller && enif_self(nif::caller, &self) ? owner_of(self) : nullptr;
        if (!o) return;
        if (kind == INSTANCE) {
            o->cards.push_back({.handle = handles[0]});
            return;
        }
        // shortcut: Vulkan does not say which instance a physical device is of, so it is the last one of this process. That is wrong for a process that makes two instances first and then the devices.
        const auto i = std::ranges::find_if(o->cards.rbegin(), o->cards.rend(), [](const Card& c) { return c.instance == 0; });
        if (i != o->cards.rend()) o->cards.push_back({.handle = handles[0], .instance = i->handle, .functions = std::vector(i->functions)});
        return;
    }
    Card* const c = card_of(first);
    if (!c) return;
    if (kind == QUEUE) {
        if (std::ranges::find(c->queues, handles[0]) == c->queues.end()) c->queues.push_back(handles[0]);
        return;
    }
    for (size_t i = 0; i < count; i++) {
        if (handles[i] == 0) continue;
        Object& o = c->objects[{kind, handles[i]}];
        if (o.count++ == 0) o.order = ++orders;
    }
}

bool cards::ends(uint32_t kind, uint64_t first, uint64_t handle) {
    // Vulkan allows the end of nothing. Each instance has 0 as its `instance`, so it would match all of them.
    if (first == 0) return true;
    std::lock_guard guard(cards_lock);
    if (kind <= DEVICE) {
        for (const auto& o : owners) {
            for (const Card& c : o->cards)
                if (c.handle == first || c.instance == first) add_gone(c);
            std::erase_if(o->cards, [&](const Card& c) { return c.handle == first || c.instance == first; });
        }
        add_gone(first);
        return true;
    }
    Card* const c = card_of(first);
    if (!c) return true;
    const auto i = c->objects.find({kind, handle});
    if (i == c->objects.end()) return false;
    if (--i->second.count == 0) c->objects.erase(i);
    return true;
}

void cards::own(const ErlNifPid& self, uint64_t loader) {
    std::lock_guard guard(cards_lock);
    // After an end that failed, the process opens a new card and has users again. Nobody else can end its cards while it lives.
    if (const auto o = owner_of(self)) o->over = false;
    else owners.push_back(std::make_shared<Owner>(Owner{.pid = self, .loader = loader}));
}

void cards::functions(uint64_t card, std::vector<uint64_t> list) {
    std::lock_guard guard(cards_lock);
    if (Card* const c = card_of(card)) c->functions = std::move(list);
}

bool cards::use(Env env, const ErlNifPid& owner, const ErlNifPid& self) {
    std::lock_guard guard(cards_lock);
    const auto o = owner_of(owner);
    if (!o || o->over || !alive(env, owner)) return false;
    std::erase_if(o->users, [&](const ErlNifPid& u) { return same(u, self) || !alive(env, u); });
    o->users.push_back(self);
    return true;
}

std::vector<ErlNifPid> cards::left(Env env) {
    std::lock_guard guard(cards_lock);
    std::vector<ErlNifPid> dead;
    for (const auto& o : owners)
        if (!o->left && !alive(env, o->pid)) dead.push_back(o->pid);
    return dead;
}

cards::Finished cards::finish(Env env, const ErlNifPid& owner, const ErlNifPid& self) {
    std::shared_ptr<Owner> o;
    {
        std::lock_guard guard(cards_lock);
        o = owner_of(owner);
        if (!o) return {};
        if (!same(owner, self) && alive(env, owner)) throw Bad{};
        if (o->left) return {.left = true};
        o->over = true;
        std::erase_if(o->users, [&](const ErlNifPid& u) { return same(u, self) || !alive(env, u); });
        if (!o->users.empty()) return {.users = o->users};
        if (o->busy) return {.busy = "another_end"};
        o->busy = true;
        for (const Card& c : o->cards) add_gone(c);
    }
    const auto let_go = [&](Owner*) {
        std::lock_guard guard(cards_lock);
        o->busy = false;
    };
    const std::unique_ptr<Owner, decltype(let_go)> working(o.get(), let_go);

    if (!wait_for_calls(*o)) return {.busy = "call"};
    std::vector<uint64_t> devices;
    {
        std::lock_guard guard(cards_lock);
        // Again, because the last call of a dead owner can have made one more.
        for (const Card& c : o->cards) {
            add_gone(c);
            if (c.instance) devices.push_back(c.handle);
        }
    }
    for (const uint64_t d : devices)
        if (const char* step = frame::stop_all(d)) return {.busy = step};
    // From here nothing uses them, and an error can only leave memory behind. The owner stays in the list, so another caller waits until all is gone.
    std::vector<Card> cards;
    {
        std::lock_guard guard(cards_lock);
        cards = std::exchange(o->cards, {});
    }
    // A device goes before its instance.
    for (const Card& c : cards | std::views::reverse) destroy(c, o->loader);
#ifdef __GLIBC__
    // What the driver freed stays with glibc else, in an arena for each thread: 100 to 400 MB with the software driver after some crashes.
    // It takes the lock of each arena, so a program that closes its card itself does not pay for it.
    if (!cards.empty() && !same(owner, self)) malloc_trim(0);
#endif
    std::lock_guard guard(cards_lock);
    std::erase(owners, o);
    return {};
}

bool cards::leave(Env env, const ErlNifPid& owner) {
    std::lock_guard guard(cards_lock);
    const auto o = owner_of(owner);
    if (!o) return false;
    if (alive(env, owner)) throw Bad{};
    if (o->left) return true;
    Queues* const fresh = new Queues;
    o->left = true;
    // First no new call and no order for it, and then the new lock.
    for (const Card& c : o->cards) add_gone(c);
    queues = fresh;
    return true;
}
