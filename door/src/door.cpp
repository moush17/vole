// The door between Elixir and Vulkan: one library that the BEAM loads (see lib/vole/vk/door.ex).
#include "call.h"
#include "cards.h"
#include "clock.h"
#include "queue.h"
#include "say.h"
#include "vk.h"
#include <algorithm>
#include <chrono>
#include <string>
#include <string_view>
#include <thread>
#include "blank.h"
#include "frame.h"
#include "thread.h"
#include "window.h"
#ifndef _WIN32
#include <dlfcn.h>
#endif

namespace {
/// The kind of memory that `hold` gives. Erlang's garbage collector frees it when no process holds it.
ErlNifResourceType* held = nullptr;

using nif::positive;
Term ok(Env env) { return nif::atom(env, "ok"); }
Term numbers(Env env, std::span<const uint64_t> v) {
    std::vector<Term> t;
    for (const uint64_t n : v) t.push_back(nif::number(env, n));
    return enif_make_tuple_from_array(env, t.data(), static_cast<unsigned>(t.size()));
}
Term library(Env env, const Term*) {
#ifdef _WIN32
    const HMODULE l = LoadLibraryW(L"vulkan-1.dll");
    return nif::number(env, l ? reinterpret_cast<uint64_t>(GetProcAddress(l, "vkGetInstanceProcAddr")) : 0);
#else
    void* const l = dlopen("libvulkan.so.1", RTLD_NOW);
    return nif::number(env, l ? reinterpret_cast<uint64_t>(dlsym(l, "vkGetInstanceProcAddr")) : 0);
#endif
}
/// The address of a function of the system, or 0. The names of the libraries are fixed, so a program loads no file by this.
Term symbol(Env env, const Term* a) {
    const auto text = [&](Term t) {
        const Bytes b = nif::bytes(env, t);
        std::string s(b.begin(), b.end());
        if (s.find('\0') != std::string::npos) throw Bad{};
        return s;
    };
    const std::string from = text(a[0]), name = text(a[1]);
#ifdef _WIN32
    for (const char* known : {"user32", "shell32", "dwmapi", "shcore", "advapi32", "gdi32", "xinput1_4", "xinput9_1_0", "winmm"}) {
        if (from != known) continue;
        const HMODULE l = LoadLibraryExA((from + ".dll").c_str(), nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return nif::number(env, l ? reinterpret_cast<uint64_t>(GetProcAddress(l, name.c_str())) : 0);
    }
#else
    if (from == "libc") {
        void* const l = dlopen("libc.so.6", RTLD_NOW);
        return nif::number(env, l ? reinterpret_cast<uint64_t>(dlsym(l, name.c_str())) : 0);
    }
#endif
    throw Bad{};
}
Term play(Env env, const Term* a) {
    const Bytes calls = nif::bytes(env, a[0]), block = nif::bytes(env, a[1]), places = nif::bytes(env, a[2]);
    const nif::Calling calling(env);
    const Played p = play_calls(env, calls, block, places);
    return nif::tuple(env, {nif::binary(env, p.results.data(), p.results.size() * 8), nif::binary(env, p.memory.data(), block.size())});
}

Term share_queue(Env env, const Term* a) {
    const int64_t on = nif::integer(env, a[0]), alone = nif::integer(env, a[1]);
    Queues& q = *queues;
    q.shared = on != 0;
    q.alone = static_cast<uint64_t>(alone);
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
/// The size of the memory of `hold` at an address.
Term held_size(Env env, const Term* a) { return nif::number(env, enif_sizeof_resource(reinterpret_cast<void*>(positive(env, a[0])))); }
Term peek(Env env, const Term* a) {
    const uint64_t at = positive(env, a[0]), size = positive(env, a[1]);
    // The address can be memory of a card.
    const cards::Running running(env);
    return nif::binary(env, reinterpret_cast<const void*>(at), size);
}
Term poke(Env env, const Term* a) {
    const uint64_t at = positive(env, a[0]);
    const Bytes b = nif::bytes(env, a[1]);
    const cards::Running running(env);
    if (!b.empty()) std::memcpy(reinterpret_cast<void*>(at), b.data(), b.size());
    return ok(env);
}

ErlNifPid self(Env env) {
    ErlNifPid p;
    if (!enif_self(env, &p)) throw Bad{};
    return p;
}
Term pids(Env env, const std::vector<ErlNifPid>& all) {
    std::vector<Term> t;
    for (const ErlNifPid& p : all) t.push_back(nif::pid_term(p));
    return enif_make_list_from_array(env, t.data(), static_cast<unsigned>(t.size()));
}
Term card_own(Env env, const Term* a) {
    cards::own(self(env), positive(env, a[0]));
    return ok(env);
}
Term card_functions(Env env, const Term* a) {
    const Bytes b = nif::bytes(env, a[1]);
    if (b.size() % 8 != 0) throw Bad{};
    std::vector<uint64_t> list(b.size() / 8);
    if (!b.empty()) std::memcpy(list.data(), b.data(), b.size());
    cards::functions(positive(env, a[0]), std::move(list));
    return ok(env);
}
Term card_use(Env env, const Term* a) {
    if (!cards::use(env, nif::pid(env, a[0]), self(env))) throw Bad{};
    return ok(env);
}
Term card_left(Env env, const Term*) { return pids(env, cards::left(env)); }
Term card_end(Env env, const Term* a) {
    const ErlNifPid me = self(env);
    const nif::Calling calling(env);
    const struct Hears {
        explicit Hears(const ErlNifPid* p) { hears_instead = p; }
        ~Hears() { hears_instead = nullptr; }
    } hears(&me);
    const cards::Finished f = cards::finish(env, nif::pid(env, a[0]), me);
    if (f.left) return nif::atom(env, "left");
    if (!f.users.empty()) return nif::tuple(env, {nif::atom(env, "users"), pids(env, f.users)});
    return f.busy ? nif::tuple(env, {nif::atom(env, "busy"), nif::atom(env, f.busy)}) : ok(env);
}
Term card_leave(Env env, const Term* a) { return nif::atom(env, cards::leave(env, nif::pid(env, a[0])) ? "true" : "false"); }

Term listen(Env env, const Term* a) { return numbers(env, listen_for(nif::pid(env, a[0]))); }
Term clock(Env env, const Term*) { return nif::tuple(env, {nif::number(env, frame::now()), nif::number(env, frame::ticks_per_second())}); }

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
int small(Env env, Term t) {
    const int64_t v = nif::integer(env, t);
    if (v < INT32_MIN || v > INT32_MAX) throw Bad{};
    return static_cast<int>(v);
}
/// The input block in a term of `hold`.
Input* input(Env env, Term t) {
    void* p;
    if (!enif_get_resource(env, t, held, &p) || enif_sizeof_resource(p) < sizeof(Input)) throw Bad{};
    return static_cast<Input*>(p);
}

Term frame_order(Env env, const Term* a) {
    const uint64_t window = positive(env, a[0]);
    const ErlNifPid to = nif::pid(env, a[1]);
    const Bytes b = nif::bytes(env, a[2]);
    const nif::Calling calling(env);
    frame::order(window, to, b);
    return ok(env);
}
Term frame_beat(Env env, const Term* a) {
    return nif::atom(env, frame::beat(positive(env, a[0]), nif::pid(env, a[1]), a[2], nif::bytes(env, a[3])) ? "ok" : "gone");
}
Term frame_stop(Env env, const Term* a) {
    const char* step = frame::stop(positive(env, a[0]));
    return step ? nif::tuple(env, {nif::atom(env, "busy"), nif::atom(env, step)}) : ok(env);
}

#ifdef _WIN32
Term window_open(Env env, const Term* a) {
    const auto [hwnd, instance] = open_window(nif::pid(env, a[0]), wide(nif::bytes(env, a[1])), small(env, a[2]), small(env, a[3]), small(env, a[4]), small(env, a[5]), small(env, a[6]));
    return nif::tuple(env, {nif::number(env, hwnd), nif::number(env, instance)});
}
Term window_child(Env env, const Term* a) {
    const bool popup = enif_is_identical(a[2], nif::atom(env, "popup"));
    if (!popup && !enif_is_identical(a[2], nif::atom(env, "child"))) throw Bad{};
    const Bytes b = nif::bytes(env, a[3]);
    // The width, the height, x and y. The three after them count on Wayland only.
    int32_t v[7];
    if (b.size() < sizeof v) throw Bad{};
    std::memcpy(v, b.data(), sizeof v);
    if (v[0] < 1 || v[1] < 1 || v[0] > 0xFFFF || v[1] > 0xFFFF) throw Bad{};
    const auto [hwnd, instance] = open_owned(nif::pid(env, a[0]), positive(env, a[1]), popup, wide(b.subspan(sizeof v)), v[2], v[3], v[0], v[1]);
    return nif::tuple(env, {nif::number(env, hwnd), nif::number(env, instance)});
}
#else
Term size_of_window(Env env, const Term* a) {
    const auto [w, h] = window_size(positive(env, a[0]));
    return nif::tuple(env, {nif::number(env, w), nif::number(env, h)});
}
#endif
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
Term test_lost(Env env, const Term* a) { return nif::atom(env, frame::lose(positive(env, a[0])) ? "ok" : "gone"); }

/// Runs when the module loads. The library stays in memory until the BEAM ends, because its threads and Vulkan hold addresses in it.
int load(Env env, void** mine, Term) {
    *mine = &held;
    held = enif_open_resource_type(env, nullptr, "hold", nullptr, static_cast<ErlNifResourceFlags>(ERL_NIF_RT_CREATE | ERL_NIF_RT_TAKEOVER), nullptr);
#ifdef _WIN32
    // Vulkan asks for the size of the window on threads that are not ours, and on a scaled screen it gets a smaller size without
    // this. Windows then stretches the images.
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    // No crash report. It keeps a crashed BEAM for 2 to 3 s, and a program that starts the BEAM again waits for its end.
    SetErrorMode(GetErrorMode() | SEM_NOGPFAULTERRORBOX);
    HMODULE module;
    const BOOL pinned = GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN, reinterpret_cast<const wchar_t*>(&held), &module);
    return pinned && held ? 0 : 1;
#else
    // The linker pinned it (-z nodelete in mix.exs).
    return held ? 0 : 1;
#endif
}

/// Runs when the module loads while an older one of it is there. The same file is the same library, so its windows and cards stay. A new file knows none of them, so it does not load.
int upgrade(Env env, void** mine, void** old, Term info) { return *old == &held ? load(env, mine, info) : 1; }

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
    {"symbol", 2, guarded<symbol>, SLOW},
    {"play", 3, guarded<play>, SLOW},
    {"share_queue", 2, guarded<share_queue>, 0},
    {"hold", 1, guarded<hold>, SLOW},
    {"held", 1, guarded<held_size>, 0},
    {"peek", 2, guarded<peek>, SLOW},
    {"poke", 2, guarded<poke>, SLOW},
    {"card_own", 1, guarded<card_own>, 0},
    {"card_functions", 2, guarded<card_functions>, 0},
    {"card_use", 1, guarded<card_use>, 0},
    {"card_left", 0, guarded<card_left>, 0},
    {"card_end", 1, guarded<card_end>, SLOW},
    {"card_leave", 1, guarded<card_leave>, 0},
    {"listen", 1, guarded<listen>, 0},
    {"clock", 0, guarded<clock>, 0},
    {"test_echo", 1, guarded<test_echo>, 0},
    {"test_echoed", 0, guarded<test_echoed>, 0},
    {"test_layouts", 0, guarded<test_layouts>, 0},
    // On a normal scheduler on purpose: the test stops all of them.
    {"test_sleep", 1, guarded<test_sleep>, 0},
    {"frame_order", 3, guarded<frame_order>, 0},
    {"frame_beat", 4, guarded<frame_beat>, 0},
    {"frame_stop", 1, guarded<frame_stop>, SLOW},
    {"window_open", 7, guarded<window_open>, SLOW},
    {"window_post", 4, guarded<window_post>, 0},
    {"mouse_lock", 3, guarded<mouse_lock>, 0},
    {"test_mouse", 4, guarded<test_mouse>, SLOW},
    {"test_lost", 1, guarded<test_lost>, 0},
#ifdef _WIN32
    {"window_child", 4, guarded<window_child>, SLOW},
    {"clipboard_formats", 0, guarded<clipboard_formats>, SLOW},
    {"clipboard_read", 3, guarded<clipboard_read>, SLOW},
    {"clipboard_write", 2, guarded<clipboard_write>, SLOW},
    {"access_open", 2, guarded<access_open>, 0},
    {"access_close", 1, guarded<access_close>, SLOW},
    {"access_update", 5, guarded<access_update>, SLOW},
    {"access_say", 2, guarded<access_say>, SLOW},
    {"access_quiet", 1, guarded<access_quiet>, SLOW},
    {"test_access", 3, guarded<test_access>, SLOW},
#else
    {"window_size", 1, guarded<size_of_window>, 0},
    {"window_child", 4, guarded<window_child>, SLOW},
    {"wayland", 4, guarded<wayland>, SLOW},
    {"wayland_objects", 1, guarded<wayland_objects>, SLOW},
#endif
};
} // namespace

ERL_NIF_INIT(Elixir.Vole.Vk.Door, functions, load, nullptr, upgrade, nullptr)
