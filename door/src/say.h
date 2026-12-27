// Messages that Vulkan sends to a program: from the validation layer, and about its memory. They go to an Elixir process.
#pragma once
#include "nif.h"
#include <array>

/// While it is not null, the messages that Vulkan sends on this thread go to this process.
inline thread_local const ErlNifPid* hears_instead = nullptr;

/// Addresses for Vulkan: the user data that names the process, and the three functions.
std::array<uint64_t, 4> listen_for(const ErlNifPid& to);
