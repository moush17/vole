// The door between Elixir and Vulkan: one DLL that the BEAM loads (see lib/vole/vk/door.ex).
#include "blank.h"
#include "call.h"
#include "frame.h"
#include "queue.h"
#include "say.h"
#include "thread.h"
#include "vk.h"
#include "window.h"

namespace {
/// The kind of memory that `hold` gives. Erlang's garbage collector frees it when no process holds it.
ErlNifResourceType* held = nullptr;

int small(Env env, Term t) {
    const int64_t v = nif::integer(env, t);
    if (v < INT32_MIN || v > INT32_MAX) throw Bad{};
    return static_cast<int>(v);
}
/// An address or a size: more than 0.
uint64_t positive(Env env, Term t) {
    const int64_t v = nif::integer(env, t);
    if (v <= 0) throw Bad{};
    return static_cast<uint64_t>(v);
}
/// The input block in a term of `hold`.
Input* input(Env env, Term t) {
    void* p;
    if (!enif_get_resource(env, t, held, &p) || enif_sizeof_resource(p) < sizeof(Input)) throw Bad{};
    return static_cast<Input*>(p);
}
Term ok(Env env) { return nif::atom(env, "ok"); }
Term numbers(Env env, std::span<const uint64_t> v) {
    std::vector<Term> t;
    for (const uint64_t n : v) t.push_back(nif::number(env, n));
    return enif_make_tuple_from_array(env, t.data(), static_cast<unsigned>(t.size()));
}
std::wstring wide(Bytes utf8) {
    if (utf8.empty()) return {};
    if (utf8.size() > INT32_MAX) throw Bad{};
    const char* from = reinterpret_cast<const char*>(utf8.data());
    const int size = static_cast<int>(utf8.size()), n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, from, size, nullptr, 0);
    if (n <= 0) throw Bad{};
    std::wstring s(n, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, from, size, s.data(), n);
    return s;
}

Term library(Env env, const Term*) {
    const HMODULE l = LoadLibraryW(L"vulkan-1.dll");
    return nif::number(env, l ? reinterpret_cast<uint64_t>(GetProcAddress(l, "vkGetInstanceProcAddr")) : 0);
}
Term play(Env env, const Term* a) {
    const Bytes calls = nif::bytes(env, a[0]), block = nif::bytes(env, a[1]), places = nif::bytes(env, a[2]);
    const nif::Calling calling(env);
    const Played p = play_calls(calls, block, places);
    return nif::tuple(env, {nif::binary(env, p.results.data(), p.results.size() * 8), nif::binary(env, p.memory.data(), block.size())});
}

Term share_queue(Env env, const Term* a) {
    queue_shared = nif::integer(env, a[0]) != 0;
    return ok(env);
}

Term hold(Env env, const Term* a) {
    const uint64_t size = positive(env, a[0]);
    // An allocation that fails can end the BEAM.
    if (size > 1ull << 30) throw Bad{};
    void* p = enif_alloc_resource(held, size);
    if (!p) throw Bad{};
    std::memset(p, 0, size);
    const Term t = enif_make_resource(env, p);
    enif_release_resource(p);
    return nif::tuple(env, {t, nif::number(env, reinterpret_cast<uint64_t>(p))});
}
Term peek(Env env, const Term* a) {
    const uint64_t at = positive(env, a[0]), size = positive(env, a[1]);
    return nif::binary(env, reinterpret_cast<const void*>(at), size);
}
Term poke(Env env, const Term* a) {
    const uint64_t at = positive(env, a[0]);
    const Bytes b = nif::bytes(env, a[1]);
    if (!b.empty()) std::memcpy(reinterpret_cast<void*>(at), b.data(), b.size());
    return ok(env);
}

Term listen(Env env, const Term* a) { return numbers(env, listen_for(nif::pid(env, a[0]))); }
Term clock(Env env, const Term*) { return nif::tuple(env, {nif::number(env, frame::now()), nif::number(env, frame::ticks_per_second())}); }

Term frame_order(Env env, const Term* a) {
    const ErlNifPid to = nif::pid(env, a[0]);
    const Bytes b = nif::bytes(env, a[1]);
    const nif::Calling calling(env);
    frame::order(to, b);
    return ok(env);
}
Term frame_stop(Env env, const Term*) {
    const char* step = frame::stop();
    return step ? nif::tuple(env, {nif::atom(env, "busy"), nif::atom(env, step)}) : ok(env);
}

Term window_open(Env env, const Term* a) {
    const auto [hwnd, instance] = open_window(nif::pid(env, a[0]), wide(nif::bytes(env, a[1])), small(env, a[2]), small(env, a[3]), small(env, a[4]), small(env, a[5]), small(env, a[6]));
    return nif::tuple(env, {nif::number(env, hwnd), nif::number(env, instance)});
}
Term window_post(Env env, const Term* a) {
    const uint32_t message = static_cast<uint32_t>(small(env, a[1]));
    if (message == LOCK) throw Bad{};
    const bool sent = post_to_window(static_cast<uint64_t>(nif::integer(env, a[0])), message, static_cast<uint64_t>(nif::integer(env, a[2])), nif::integer(env, a[3]));
    return nif::atom(env, sent ? "ok" : "gone");
}
Term mouse_lock(Env env, const Term* a) {
    const uint64_t hwnd = positive(env, a[0]);
    int64_t end;
    Input* to = enif_get_int64(env, a[1], &end) && end == 0 ? nullptr : input(env, a[1]);
    return nif::atom(env, lock_mouse(hwnd, keep(to), nif::pid(env, a[2])) ? "ok" : "gone");
}

Term test_echo(Env env, const Term* a) {
    const uint64_t f = echo_address(nif::integer(env, a[0]));
    if (!f) throw Bad{};
    return nif::number(env, f);
}
Term test_echoed(Env env, const Term*) { return numbers(env, echoed()); }
Term test_layouts(Env env, const Term*) { return nif::binary(env, layouts()); }
Term test_sleep(Env env, const Term* a) {
    const int64_t ms = nif::integer(env, a[0]);
    if (ms < 0) throw Bad{};
    std::this_thread::sleep_for(std::chrono::milliseconds(ms));
    return nif::integer_term(env, 0);
}
/// `n` moves, 1 ms apart, as the window thread adds them. No window and no pointer has a part in it.
Term test_mouse(Env env, const Term* a) {
    Input* to = input(env, a[0]);
    const int dx = small(env, a[1]), dy = small(env, a[2]), n = small(env, a[3]);
    auto due = std::chrono::steady_clock::now();
    for (int i = 0; i < n; i++) {
        add_move(*to, dx, dy);
        due += std::chrono::milliseconds(1);
        sleep_exactly(due - std::chrono::steady_clock::now());
    }
    return ok(env);
}
Term test_lost(Env env, const Term*) {
    frame::lose = true;
    return ok(env);
}

/// Runs when the module loads. The DLL stays in memory until the BEAM ends, because its threads and Vulkan hold addresses in it.
int load(Env env, void**, Term) {
    held = enif_open_resource_type(env, nullptr, "hold", nullptr, ERL_NIF_RT_CREATE, nullptr);
    // Vulkan asks for the size of the window on threads that are not ours, and on a scaled screen it gets a smaller size without
    // this. Windows then stretches the images.
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    // No crash report. It keeps a crashed BEAM for 2 to 3 s, and a program that starts the BEAM again waits for its end.
    SetErrorMode(GetErrorMode() | SEM_NOGPFAULTERRORBOX);
    HMODULE module;
    const BOOL pinned = GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN, reinterpret_cast<const wchar_t*>(&held), &module);
    return pinned && held ? 0 : 1;
}

/// The only way from the BEAM to a function above: a wrong argument and any other exception become `ArgumentError` in Elixir.
template <Term (*F)(Env, const Term*)> Term guarded(Env env, int, const Term argv[]) {
    try {
        return F(env, argv);
    } catch (...) {
        return enif_make_badarg(env);
    }
}
/// On a dirty scheduler for waits: a slow call does not stop other processes.
constexpr unsigned SLOW = ERL_NIF_DIRTY_JOB_IO_BOUND;
ErlNifFunc functions[] = {
    {"library", 0, guarded<library>, SLOW},
    {"play", 3, guarded<play>, SLOW},
    {"share_queue", 1, guarded<share_queue>, 0},
    {"hold", 1, guarded<hold>, SLOW},
    {"peek", 2, guarded<peek>, SLOW},
    {"poke", 2, guarded<poke>, SLOW},
    {"listen", 1, guarded<listen>, 0},
    {"clock", 0, guarded<clock>, 0},
    {"frame_order", 2, guarded<frame_order>, 0},
    {"frame_stop", 0, guarded<frame_stop>, SLOW},
    {"window_open", 7, guarded<window_open>, SLOW},
    {"window_post", 4, guarded<window_post>, 0},
    {"mouse_lock", 3, guarded<mouse_lock>, 0},
    {"test_echo", 1, guarded<test_echo>, 0},
    {"test_echoed", 0, guarded<test_echoed>, 0},
    {"test_layouts", 0, guarded<test_layouts>, 0},
    // On a normal scheduler on purpose: the test stops all of them.
    {"test_sleep", 1, guarded<test_sleep>, 0},
    {"test_mouse", 4, guarded<test_mouse>, SLOW},
    {"test_lost", 0, guarded<test_lost>, 0},
};
} // namespace

ERL_NIF_INIT(Elixir.Vole.Vk.Door, functions, load, nullptr, nullptr, nullptr)
