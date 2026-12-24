#include "call.h"
#include "queue.h"
#include <bit>
#include <mutex>
#include <utility>

namespace {
uint32_t u32_at(Bytes b, size_t at) {
    uint32_t v;
    std::memcpy(&v, &b[at], 4);
    return v;
}
uint64_t u64_at(Bytes b, size_t at) {
    uint64_t v;
    std::memcpy(&v, &b[at], 8);
    return v;
}

template <size_t> using Whole = uint64_t;
template <size_t> using Float = float;

/// Calls `f` with whole numbers and then floats. Each argument has 8 bytes in `a`.
template <size_t... I, size_t... F> uint64_t call_with(uint64_t f, const uint64_t* a, std::index_sequence<I...>, std::index_sequence<F...>) {
    using Function = uint64_t (*)(Whole<I>..., Float<F>...);
    return reinterpret_cast<Function>(f)(a[I]..., std::bit_cast<float>(static_cast<uint32_t>(a[sizeof...(I) + F]))...);
}

std::mutex echo_lock;
std::vector<uint64_t>& last = *new std::vector<uint64_t>;
uint64_t bits(uint64_t v) { return v; }
uint64_t bits(float v) { return std::bit_cast<uint32_t>(v); }
template <class... A> uint64_t echo(A... a) {
    try {
        std::lock_guard lock(echo_lock);
        last = {bits(a)...};
    } catch (...) {
    }
    return 0x1122'3344'5566'7788;
}
template <size_t... I, size_t... F> uint64_t echo_with(std::index_sequence<I...>, std::index_sequence<F...>) {
    return reinterpret_cast<uint64_t>(&echo<Whole<I>..., Float<F>...>);
}

struct Pattern {
    /// The number of whole arguments, plus 256 for each float after them.
    uint32_t id;
    uint64_t (*call)(uint64_t, const uint64_t*);
    uint64_t (*echo)();
};
template <size_t I, size_t F = 0> constexpr Pattern pattern() {
    return {I + 256 * F, [](uint64_t f, const uint64_t* a) { return call_with(f, a, std::make_index_sequence<I>(), std::make_index_sequence<F>()); },
            [] { return echo_with(std::make_index_sequence<I>(), std::make_index_sequence<F>()); }};
}
constexpr Pattern patterns[] = {pattern<1>(), pattern<2>(), pattern<3>(), pattern<4>(), pattern<5>(), pattern<6>(), pattern<7>(), pattern<8>(), pattern<9>(),
                                pattern<10>(), pattern<11>(), pattern<15>(), pattern<1, 1>(), pattern<1, 2>(), pattern<1, 3>(), pattern<2, 1>()};
const Pattern* find(int64_t id) {
    for (const Pattern& p : patterns)
        if (p.id == id) return &p;
    return nullptr;
}
/// In the pattern of a call that uses a queue.
constexpr uint32_t QUEUE = 1 << 16;
} // namespace

Played play_calls(Bytes calls, Bytes bytes, Bytes places) {
    if (calls.size() % 16 != 0 || places.size() % 8 != 0) throw Bad{};
    // Memory of whole uint64_t, so that it starts at a multiple of 8.
    std::vector<uint64_t> memory((bytes.size() + 7) / 8);
    if (!bytes.empty()) std::memcpy(memory.data(), bytes.data(), bytes.size());
    const uint64_t base = reinterpret_cast<uint64_t>(memory.data());
    for (size_t p = 0; p < places.size(); p += 8) {
        const size_t at = u32_at(places, p), target = u32_at(places, p + 4);
        // A target at the end is the address of an empty list.
        if (at % 8 != 0 || at + 8 > bytes.size() || target > bytes.size()) throw Bad{};
        memory[at / 8] = base + target;
    }
    for (size_t c = 0; c < calls.size(); c += 16) {
        const uint32_t id = u32_at(calls, c + 8) & ~QUEUE;
        const size_t at = u32_at(calls, c + 12), count = (id & 0xff) + (id >> 8);
        if (!find(id) || u64_at(calls, c) == 0 || at % 8 != 0 || at + count * 8 > bytes.size()) throw Bad{};
    }
    std::vector<uint64_t> results;
    results.reserve(calls.size() / 16);
    for (size_t c = 0; c < calls.size(); c += 16) {
        const uint32_t id = u32_at(calls, c + 8);
        const auto call = [&] { return find(id & ~QUEUE)->call(u64_at(calls, c), memory.data() + u32_at(calls, c + 12) / 8); };
        results.push_back(id & QUEUE ? with_queue(call) : call());
    }
    return {std::move(results), std::move(memory)};
}

uint64_t echo_address(int64_t id) {
    const Pattern* p = find(id);
    return p ? p->echo() : 0;
}
std::vector<uint64_t> echoed() {
    std::lock_guard lock(echo_lock);
    return last;
}
