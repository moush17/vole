// Any Vulkan call: the address of the function, its argument pattern and its arguments as bytes that Elixir wrote.
#pragma once
#include "nif.h"
#include <vector>

struct Played {
    std::vector<uint64_t> results;
    /// The memory after the calls. The last bytes of it can be padding.
    std::vector<uint64_t> memory;
};
/// Makes the calls in order. See `Vk.Door.play/3` for the form of the three inputs. A place or an argument outside of `bytes`
/// is an error before the first call, and so is a device that is gone (cards.h). What a call does with a wrong value is up to Vulkan, as in C.
Played play_calls(Env env, Bytes calls, Bytes bytes, Bytes places);

/// Only for tests: functions that keep their arguments, one for each pattern. 0 for an unknown pattern.
uint64_t echo_address(int64_t pattern);
std::vector<uint64_t> echoed();
