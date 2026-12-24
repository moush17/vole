// The structs of the frame thread, as in vulkan_core.h. The test compares them with the layouts that Elixir made.
#pragma once
#include <cstddef>
#include <cstdint>
#include <string>

using Ptr = uint64_t;

// One list for the structs and for `layouts`, so a field cannot be missing in one of them.
#define DOOR_STRUCTS(BEGIN, FIELD, END) \
    BEGIN(VkAcquireNextImageInfoKHR) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint64_t, swapchain) FIELD(uint64_t, timeout) FIELD(uint64_t, semaphore) FIELD(uint64_t, fence) \
    FIELD(uint32_t, deviceMask) \
    END \
    BEGIN(VkSemaphoreSubmitInfo) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint64_t, semaphore) FIELD(uint64_t, value) FIELD(uint64_t, stageMask) FIELD(uint32_t, deviceIndex) \
    END \
    BEGIN(VkCommandBufferSubmitInfo) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint64_t, commandBuffer) FIELD(uint32_t, deviceMask) \
    END \
    BEGIN(VkSubmitInfo2) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint32_t, flags) FIELD(uint32_t, waitSemaphoreInfoCount) FIELD(Ptr, pWaitSemaphoreInfos) \
    FIELD(uint32_t, commandBufferInfoCount) FIELD(Ptr, pCommandBufferInfos) FIELD(uint32_t, signalSemaphoreInfoCount) FIELD(Ptr, pSignalSemaphoreInfos) \
    END \
    BEGIN(VkPresentInfoKHR) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint32_t, waitSemaphoreCount) FIELD(Ptr, pWaitSemaphores) FIELD(uint32_t, swapchainCount) \
    FIELD(Ptr, pSwapchains) FIELD(Ptr, pImageIndices) FIELD(Ptr, pResults) \
    END \
    BEGIN(VkPresentId2KHR) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint32_t, swapchainCount) FIELD(Ptr, pPresentIds) \
    END \
    BEGIN(VkPresentTimingInfoEXT) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint32_t, flags) FIELD(uint64_t, targetTime) FIELD(uint64_t, timeDomainId) \
    FIELD(uint32_t, presentStageQueries) FIELD(uint32_t, targetTimeDomainPresentStage) \
    END \
    BEGIN(VkPresentTimingsInfoEXT) \
    FIELD(uint32_t, sType) FIELD(Ptr, pNext) FIELD(uint32_t, swapchainCount) FIELD(Ptr, pTimingInfos) \
    END

#define DOOR_BEGIN(name) struct name {
#define DOOR_FIELD(type, field) type field;
#define DOOR_END };
DOOR_STRUCTS(DOOR_BEGIN, DOOR_FIELD, DOOR_END)
#undef DOOR_BEGIN
#undef DOOR_FIELD
#undef DOOR_END

/// "name size field place field place ..." on a line for each struct.
inline std::string layouts() {
    std::string s;
#define DOOR_BEGIN(name) { using T = name; s += #name " " + std::to_string(sizeof(T));
#define DOOR_FIELD(type, field) s += " " #field " " + std::to_string(offsetof(T, field));
#define DOOR_END s += "\n"; }
    DOOR_STRUCTS(DOOR_BEGIN, DOOR_FIELD, DOOR_END)
#undef DOOR_BEGIN
#undef DOOR_FIELD
#undef DOOR_END
    return s;
}
