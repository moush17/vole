// The cards that end with a process. An instance that an owner made (`own`) and its devices, with each object that is still on them, end in `finish`, also when
// the owner was killed in the middle of a call. Only `play_calls` tells what a call makes and ends, so nothing here depends on what Elixir remembers.
//
// Why no call can touch a device that is gone:
// - A process that is killed is dead for the BEAM while its call still runs on a dirty scheduler. So each call has a `Running`. It says first that it runs, and then
//   looks if its process is alive. `finish` starts when the owner and all users are dead, and waits until each call that runs then is over. It does not wait for a list of calls that is
//   for another card only, because a program can wait there for ever. A call that names no card, for example one with a command buffer, counts as one for this card.
// - A call for a device, a queue or an instance that is gone is an error (`check`). It looks after it said that it runs, and `finish` first marks them and then waits.
// - A number can come again for a new device. So the users of the old one must be dead, and not only refused.
// - What this does not see: a process that is no user and calls Vulkan with an old command buffer, card or address of memory, and a device that a process other than the owner made on an
//   instance of the owner. That is as in C.
//
// An object ends once. After a lost card, `Vole` ends all that its last whole state names, and the work that failed can have ended a part of that. The driver would free such an object a
// second time, which ends the BEAM. So the end of an object that is not on its card is no call. It makes no line in a log, because after a lost card it is as it must be, and there can be hundreds.
// A card that is not in the list is up to its program. What was made on a card in the list with no word here (another library, a call with no `MAKES`) must also end there.
//
// A driver that hangs: `finish` says "busy" for ever, or does not return. Then `leave` takes the card out of the way of the next one. It stays in memory, and nobody may close its windows,
// because the call that hangs can come back and go on: `finish` then ends the card late.
//
// The rules of the locks: `cards_lock` in cards.cpp is only for its lists. Nobody has it in a call of Vulkan or together with another lock, but frame.cpp asks `gone` with its own
// lock, and `gone` takes none. Only a call that makes or ends an object takes `cards_lock`.
#pragma once
#include "nif.h"
#include <atomic>
#include <vector>

namespace cards {
// The bits of a pattern beside the numbers of arguments and the one of the queue. `Vole.Vk.Call` sets them.
/// The call makes objects, and its last argument is the address for them.
constexpr uint32_t MAKES = 1 << 17;
/// The call ends the object in its second argument, or the device or instance in its first one.
constexpr uint32_t ENDS = 1 << 18;
/// The call is one of Vulkan.
constexpr uint32_t VULKAN = 1 << 19;
/// The place of the argument with the number of objects. 0 is one object.
constexpr uint32_t COUNT_AT = 20, COUNT = 7;
/// The first argument is a device, a queue or an instance.
constexpr uint32_t OWNED = 1 << 23;
/// What the call makes or ends: a place in the list of `ends`.
constexpr uint32_t KIND_AT = 24;
/// The kinds with a meaning here. The place of a queue has `vkDeviceWaitIdle`, because nothing ends a queue.
enum Kind : uint32_t { INSTANCE, DEVICE, QUEUE, MEMORY };

/// One for each thread that made a call. A line of the cache for each, so that no thread waits for another one.
struct alignas(64) Turn {
    /// Odd while a call runs.
    std::atomic<uint64_t> n{0};
    /// The device, queue or instance that the call is for, or 0 when that is not known. It is 0 before `n` changes, so a number here is that of the call of `n` or of a later one.
    std::atomic<uint64_t> card{0};
    /// The rest of the line. Visual C++ warns when it must add this itself.
    uint64_t rest[6]{};
};
static_assert(sizeof(Turn) == 64);

/// Says that a call runs on this thread, for as long as it lives. `Bad` when the process is dead. Only for a NIF on a dirty scheduler.
class Running {
    Turn& turn;
    void over() {
        turn.card.store(0, std::memory_order_relaxed);
        turn.n.store(turn.n.load(std::memory_order_relaxed) + 1, std::memory_order_release);
    }

public:
    explicit Running(Env env);
    ~Running() { over(); }
    /// The calls are for this device, queue or instance only. 0: not known.
    void on(uint64_t card) { turn.card.store(card, std::memory_order_release); }
    Running(const Running&) = delete;
    Running& operator=(const Running&) = delete;
};

/// Is this device, queue or instance one that `finish` ended, with no new one that has its number?
bool gone(uint64_t handle) noexcept;
/// After a call with `MAKES`. `first` is its first argument.
void made(uint32_t kind, uint64_t first, const uint64_t* handles, size_t count);
/// Before a call with `ENDS`, because another thread can get the same number right after it. False when the driver must not get the call: the card is in the list, and the object is not on it.
bool ends(uint32_t kind, uint64_t first, uint64_t handle);

/// Each instance that this process makes from now on ends with it. `loader` is `vkGetInstanceProcAddr`.
void own(const ErlNifPid& self, uint64_t loader);
/// The functions that end each kind, for an instance and its next devices, or for a device.
void functions(uint64_t card, std::vector<uint64_t> list);
/// The caller works on the cards of `owner`, so they do not end before it. False when they are gone or end now.
bool use(Env env, const ErlNifPid& owner, const ErlNifPid& self);
/// The owners that are dead and still have something here, without those of `leave`.
std::vector<ErlNifPid> left(Env env);

struct Finished {
    /// The users that are alive. Kill them and ask again.
    std::vector<ErlNifPid> users;
    /// What it waits for after 2 s, or null.
    const char* busy = nullptr;
    /// `leave` was here.
    bool left = false;
};
/// Ends all cards of an owner that is dead, or of the caller itself. `Bad` when another process is the owner and lives.
Finished finish(Env env, const ErlNifPid& owner, const ErlNifPid& self);
/// Gives up the cards of an owner that is dead, so that they hold up no new card. False when there are none. `Bad` when the owner lives.
bool leave(Env env, const ErlNifPid& owner);
} // namespace cards
