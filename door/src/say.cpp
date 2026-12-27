#include "say.h"

namespace {
/// The start of VkDebugUtilsMessengerCallbackDataEXT.
struct Data {
    uint32_t type;
    const void* next;
    uint32_t flags;
    const char* id_name;
    int32_t id_number;
    const char* message;
};
/// The size of VkDeviceMemoryReportCallbackDataEXT. Elixir reads the fields.
constexpr size_t MEMORY_REPORT = 64;

std::string_view text(const char* p) { return p ? std::string_view(p) : std::string_view(); }
const ErlNifPid& process(void* user) { return hears_instead ? *hears_instead : *static_cast<const ErlNifPid*>(user); }

/// {:vulkan, severity, types, id, text}. 0 tells Vulkan to go on with the call.
uint32_t utils(uint32_t severity, uint32_t types, const Data* d, void* user) {
    nif::send(process(user), [&](Env e) {
        return nif::tuple(e, {nif::atom(e, "vulkan"), nif::number(e, severity), nif::number(e, types), nif::binary(e, text(d->id_name)), nif::binary(e, text(d->message))});
    });
    return 0;
}

/// The older form of the same: {:vulkan_report, flags, layer, text}.
uint32_t report(uint32_t flags, int32_t, uint64_t, size_t, int32_t, const char* layer, const char* message, void* user) {
    nif::send(process(user), [&](Env e) { return nif::tuple(e, {nif::atom(e, "vulkan_report"), nif::number(e, flags), nif::binary(e, text(layer)), nif::binary(e, text(message))}); });
    return 0;
}

/// {:vulkan_memory, bytes of VkDeviceMemoryReportCallbackDataEXT}.
void memory(const uint8_t* data, void* user) {
    nif::send(process(user), [&](Env e) { return nif::tuple(e, {nif::atom(e, "vulkan_memory"), nif::binary(e, data, MEMORY_REPORT)}); });
}
} // namespace

// shortcut: 8 bytes stay for each call, because Vulkan can send as long as the instance lives. A program calls it once.
std::array<uint64_t, 4> listen_for(const ErlNifPid& to) {
    return {reinterpret_cast<uint64_t>(new ErlNifPid(to)), reinterpret_cast<uint64_t>(&utils), reinterpret_cast<uint64_t>(&report), reinterpret_cast<uint64_t>(&memory)};
}
