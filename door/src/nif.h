// The small part around Erlang's NIF interface that the door uses.
#pragma once
#include <erl_nif.h>
#include <cstdint>
#include <cstring>
#include <initializer_list>
#include <memory>
#include <span>
#include <string_view>

using Env = ErlNifEnv*;
using Term = ERL_NIF_TERM;
using Bytes = std::span<const uint8_t>;

/// A wrong argument. The caller gets `ArgumentError`.
struct Bad {};

/// Keeps memory of `hold` alive, also when no process holds it.
struct Release {
    void operator()(void* p) const { enif_release_resource(p); }
};
using Kept = std::unique_ptr<void, Release>;
inline Kept keep(void* p) {
    if (p) enif_keep_resource(p);
    return Kept(p);
}

namespace nif {
inline int64_t integer(Env env, Term t) {
    ErlNifSInt64 v;
    if (!enif_get_int64(env, t, &v)) throw Bad{};
    return v;
}
/// An address or a size: more than 0.
inline uint64_t positive(Env env, Term t) {
    const int64_t v = integer(env, t);
    if (v <= 0) throw Bad{};
    return static_cast<uint64_t>(v);
}
/// The bytes of a binary. They live as long as the call that got the term.
inline Bytes bytes(Env env, Term t) {
    ErlNifBinary b;
    if (!enif_inspect_binary(env, t, &b)) throw Bad{};
    return {b.data, b.size};
}
inline ErlNifPid pid(Env env, Term t) {
    ErlNifPid p;
    if (!enif_get_local_pid(env, t, &p)) throw Bad{};
    return p;
}
/// As `enif_make_pid`, which gives a warning in C++.
inline Term pid_term(const ErlNifPid& p) { return p.pid; }
inline Term integer_term(Env env, int64_t v) { return enif_make_int64(env, v); }
inline Term number(Env env, uint64_t v) { return enif_make_uint64(env, v); }
/// Only for names that stand in this source: an atom is never freed.
inline Term atom(Env env, const char* name) { return enif_make_atom(env, name); }
inline Term tuple(Env env, std::initializer_list<Term> items) { return enif_make_tuple_from_array(env, items.begin(), static_cast<unsigned>(items.size())); }
/// A new binary with a copy of `size` bytes.
inline Term binary(Env env, const void* from, size_t size) {
    Term t;
    uint8_t* p = enif_make_new_binary(env, size, &t);
    // The pointer of an empty binary can be null.
    if (size) {
        if (!p) throw Bad{};
        std::memcpy(p, from, size);
    }
    return t;
}
inline Term binary(Env env, std::string_view s) { return binary(env, s.data(), s.size()); }

/// The environment of the call that runs on this thread, or null on a thread of our own or of the driver.
inline thread_local Env caller = nullptr;
/// Names the running call for as long as it lives, because Vulkan can send a message in the middle of it.
class Calling {
    Env before;

public:
    explicit Calling(Env env) : before(caller) { caller = env; }
    ~Calling() { caller = before; }
    Calling(const Calling&) = delete;
    Calling& operator=(const Calling&) = delete;
};

/// Sends the message that `make` builds. False: the process is gone. It never throws, because Windows and Vulkan call it.
template <class F> bool send(const ErlNifPid& to, F make) noexcept {
    Env env = enif_alloc_env();
    bool sent = false;
    try {
        sent = enif_send(caller, &to, env, make(env)) != 0;
    } catch (...) {
    }
    enif_free_env(env);
    return sent;
}
} // namespace nif
