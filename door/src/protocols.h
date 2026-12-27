// Made by gen/wayland.exs from registry/wayland. Do not change it by hand.
// The tables have the layout of `wl_interface` and `wl_message` in wayland-util.h. Include it in one place only.
#pragma once
#include <cstdint>

struct Message {
    const char* name;
    const char* signature;
    const void* const* types;
};
struct Interface {
    const char* name;
    int version;
    int request_count;
    const Message* requests;
    int event_count;
    const Message* events;
    /// The library does not know this one: a bit for each request that ends its object.
    uint32_t last;
};
/// The interface of each argument that is an object, and null for all others. The number of a request or an event is its place in the list.
template <const Interface*... T> constexpr const void* types[sizeof...(T) + 1]{T...};

namespace wl_display { extern const Interface interface; }
namespace wl_registry { extern const Interface interface; }
namespace wl_callback { extern const Interface interface; }
namespace wl_compositor { extern const Interface interface; }
namespace wl_surface { extern const Interface interface; }
namespace wl_seat { extern const Interface interface; }
namespace wl_pointer { extern const Interface interface; }
namespace wl_keyboard { extern const Interface interface; }
namespace wl_touch { extern const Interface interface; }
namespace xdg_wm_base { extern const Interface interface; }
namespace xdg_positioner { extern const Interface interface; }
namespace xdg_surface { extern const Interface interface; }
namespace xdg_toplevel { extern const Interface interface; }
namespace xdg_popup { extern const Interface interface; }
namespace zxdg_decoration_manager_v1 { extern const Interface interface; }
namespace zxdg_toplevel_decoration_v1 { extern const Interface interface; }
namespace wp_viewporter { extern const Interface interface; }
namespace wp_viewport { extern const Interface interface; }
namespace wp_fractional_scale_manager_v1 { extern const Interface interface; }
namespace wp_fractional_scale_v1 { extern const Interface interface; }
namespace wp_cursor_shape_manager_v1 { extern const Interface interface; }
namespace wp_cursor_shape_device_v1 { extern const Interface interface; }
namespace zwp_relative_pointer_manager_v1 { extern const Interface interface; }
namespace zwp_relative_pointer_v1 { extern const Interface interface; }
namespace zwp_pointer_constraints_v1 { extern const Interface interface; }
namespace zwp_locked_pointer_v1 { extern const Interface interface; }
namespace wl_shm { extern const Interface interface; }
namespace wl_shm_pool { extern const Interface interface; }
namespace wl_buffer { extern const Interface interface; }
namespace wl_output { extern const Interface interface; }
namespace wl_data_device_manager { extern const Interface interface; }
namespace wl_data_device { extern const Interface interface; }
namespace wl_data_offer { extern const Interface interface; }
namespace wl_data_source { extern const Interface interface; }
namespace wl_subcompositor { extern const Interface interface; }
namespace wl_subsurface { extern const Interface interface; }
namespace zwp_text_input_manager_v3 { extern const Interface interface; }
namespace zwp_text_input_v3 { extern const Interface interface; }
namespace xdg_activation_v1 { extern const Interface interface; }
namespace xdg_activation_token_v1 { extern const Interface interface; }
namespace xdg_toplevel_icon_manager_v1 { extern const Interface interface; }
namespace xdg_toplevel_icon_v1 { extern const Interface interface; }

namespace wl_display {
struct request { enum : uint32_t { sync, get_registry }; };
struct event { enum : uint32_t { error, delete_id }; };
inline constexpr Message requests[2]{{"sync", "n", types<&wl_callback::interface>}, {"get_registry", "n", types<&wl_registry::interface>}};
inline constexpr Message events[2]{{"error", "ous", types<nullptr, nullptr, nullptr>}, {"delete_id", "u", types<nullptr>}};
constexpr Interface interface{"wl_display", 1, 2, requests, 2, events, 0};
} // namespace wl_display
namespace wl_registry {
struct request { enum : uint32_t { bind }; };
struct event { enum : uint32_t { global, global_remove }; };
inline constexpr Message requests[1]{{"bind", "usun", types<nullptr, nullptr, nullptr, nullptr>}};
inline constexpr Message events[2]{{"global", "usu", types<nullptr, nullptr, nullptr>}, {"global_remove", "u", types<nullptr>}};
constexpr Interface interface{"wl_registry", 1, 1, requests, 2, events, 0};
} // namespace wl_registry
namespace wl_callback {
struct request { enum : uint32_t {  }; };
struct event { enum : uint32_t { done }; };
inline constexpr Message requests[1]{};
inline constexpr Message events[1]{{"done", "u", types<nullptr>}};
constexpr Interface interface{"wl_callback", 1, 0, requests, 1, events, 0};
} // namespace wl_callback
namespace wl_compositor {
struct request { enum : uint32_t { create_surface, create_region }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"create_surface", "n", types<&wl_surface::interface>}, {"create_region", "n", types<nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wl_compositor", 6, 2, requests, 0, events, 0};
} // namespace wl_compositor
namespace wl_surface {
struct request { enum : uint32_t { destroy, attach, damage, frame, set_opaque_region, set_input_region, commit, set_buffer_transform, set_buffer_scale, damage_buffer, offset }; };
struct event { enum : uint32_t { enter, leave, preferred_buffer_scale, preferred_buffer_transform }; };
inline constexpr Message requests[11]{{"destroy", "", types<>}, {"attach", "?oii", types<&wl_buffer::interface, nullptr, nullptr>}, {"damage", "iiii", types<nullptr, nullptr, nullptr, nullptr>}, {"frame", "n", types<&wl_callback::interface>}, {"set_opaque_region", "?o", types<nullptr>}, {"set_input_region", "?o", types<nullptr>}, {"commit", "", types<>}, {"set_buffer_transform", "2i", types<nullptr>}, {"set_buffer_scale", "3i", types<nullptr>}, {"damage_buffer", "4iiii", types<nullptr, nullptr, nullptr, nullptr>}, {"offset", "5ii", types<nullptr, nullptr>}};
inline constexpr Message events[4]{{"enter", "o", types<&wl_output::interface>}, {"leave", "o", types<&wl_output::interface>}, {"preferred_buffer_scale", "6i", types<nullptr>}, {"preferred_buffer_transform", "6u", types<nullptr>}};
constexpr Interface interface{"wl_surface", 6, 11, requests, 4, events, 1};
} // namespace wl_surface
namespace wl_seat {
struct request { enum : uint32_t { get_pointer, get_keyboard, get_touch, release }; };
struct event { enum : uint32_t { capabilities, name }; };
inline constexpr Message requests[4]{{"get_pointer", "n", types<&wl_pointer::interface>}, {"get_keyboard", "n", types<&wl_keyboard::interface>}, {"get_touch", "n", types<&wl_touch::interface>}, {"release", "5", types<>}};
inline constexpr Message events[2]{{"capabilities", "u", types<nullptr>}, {"name", "2s", types<nullptr>}};
constexpr Interface interface{"wl_seat", 10, 4, requests, 2, events, 8};
} // namespace wl_seat
namespace wl_pointer {
struct request { enum : uint32_t { set_cursor, release }; };
struct event { enum : uint32_t { enter, leave, motion, button, axis, frame, axis_source, axis_stop, axis_discrete, axis_value120, axis_relative_direction }; };
inline constexpr Message requests[2]{{"set_cursor", "u?oii", types<nullptr, &wl_surface::interface, nullptr, nullptr>}, {"release", "3", types<>}};
inline constexpr Message events[11]{{"enter", "uoff", types<nullptr, &wl_surface::interface, nullptr, nullptr>}, {"leave", "uo", types<nullptr, &wl_surface::interface>}, {"motion", "uff", types<nullptr, nullptr, nullptr>}, {"button", "uuuu", types<nullptr, nullptr, nullptr, nullptr>}, {"axis", "uuf", types<nullptr, nullptr, nullptr>}, {"frame", "5", types<>}, {"axis_source", "5u", types<nullptr>}, {"axis_stop", "5uu", types<nullptr, nullptr>}, {"axis_discrete", "5ui", types<nullptr, nullptr>}, {"axis_value120", "8ui", types<nullptr, nullptr>}, {"axis_relative_direction", "9uu", types<nullptr, nullptr>}};
constexpr Interface interface{"wl_pointer", 10, 2, requests, 11, events, 2};
} // namespace wl_pointer
namespace wl_keyboard {
struct request { enum : uint32_t { release }; };
struct event { enum : uint32_t { keymap, enter, leave, key, modifiers, repeat_info }; };
inline constexpr Message requests[1]{{"release", "3", types<>}};
inline constexpr Message events[6]{{"keymap", "uhu", types<nullptr, nullptr, nullptr>}, {"enter", "uoa", types<nullptr, &wl_surface::interface, nullptr>}, {"leave", "uo", types<nullptr, &wl_surface::interface>}, {"key", "uuuu", types<nullptr, nullptr, nullptr, nullptr>}, {"modifiers", "uuuuu", types<nullptr, nullptr, nullptr, nullptr, nullptr>}, {"repeat_info", "4ii", types<nullptr, nullptr>}};
constexpr Interface interface{"wl_keyboard", 10, 1, requests, 6, events, 1};
} // namespace wl_keyboard
namespace wl_touch {
struct request { enum : uint32_t { release }; };
struct event { enum : uint32_t { down, up, motion, frame, cancel, shape, orientation }; };
inline constexpr Message requests[1]{{"release", "3", types<>}};
inline constexpr Message events[7]{{"down", "uuoiff", types<nullptr, nullptr, &wl_surface::interface, nullptr, nullptr, nullptr>}, {"up", "uui", types<nullptr, nullptr, nullptr>}, {"motion", "uiff", types<nullptr, nullptr, nullptr, nullptr>}, {"frame", "", types<>}, {"cancel", "", types<>}, {"shape", "6iff", types<nullptr, nullptr, nullptr>}, {"orientation", "6if", types<nullptr, nullptr>}};
constexpr Interface interface{"wl_touch", 10, 1, requests, 7, events, 1};
} // namespace wl_touch
namespace xdg_wm_base {
struct request { enum : uint32_t { destroy, create_positioner, get_xdg_surface, pong }; };
struct event { enum : uint32_t { ping }; };
inline constexpr Message requests[4]{{"destroy", "", types<>}, {"create_positioner", "n", types<&xdg_positioner::interface>}, {"get_xdg_surface", "no", types<&xdg_surface::interface, &wl_surface::interface>}, {"pong", "u", types<nullptr>}};
inline constexpr Message events[1]{{"ping", "u", types<nullptr>}};
constexpr Interface interface{"xdg_wm_base", 7, 4, requests, 1, events, 1};
} // namespace xdg_wm_base
namespace xdg_positioner {
struct request { enum : uint32_t { destroy, set_size, set_anchor_rect, set_anchor, set_gravity, set_constraint_adjustment, set_offset, set_reactive, set_parent_size, set_parent_configure }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[10]{{"destroy", "", types<>}, {"set_size", "ii", types<nullptr, nullptr>}, {"set_anchor_rect", "iiii", types<nullptr, nullptr, nullptr, nullptr>}, {"set_anchor", "u", types<nullptr>}, {"set_gravity", "u", types<nullptr>}, {"set_constraint_adjustment", "u", types<nullptr>}, {"set_offset", "ii", types<nullptr, nullptr>}, {"set_reactive", "3", types<>}, {"set_parent_size", "3ii", types<nullptr, nullptr>}, {"set_parent_configure", "3u", types<nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"xdg_positioner", 7, 10, requests, 0, events, 1};
} // namespace xdg_positioner
namespace xdg_surface {
struct request { enum : uint32_t { destroy, get_toplevel, get_popup, set_window_geometry, ack_configure }; };
struct event { enum : uint32_t { configure }; };
inline constexpr Message requests[5]{{"destroy", "", types<>}, {"get_toplevel", "n", types<&xdg_toplevel::interface>}, {"get_popup", "n?oo", types<&xdg_popup::interface, &xdg_surface::interface, &xdg_positioner::interface>}, {"set_window_geometry", "iiii", types<nullptr, nullptr, nullptr, nullptr>}, {"ack_configure", "u", types<nullptr>}};
inline constexpr Message events[1]{{"configure", "u", types<nullptr>}};
constexpr Interface interface{"xdg_surface", 7, 5, requests, 1, events, 1};
} // namespace xdg_surface
namespace xdg_toplevel {
struct request { enum : uint32_t { destroy, set_parent, set_title, set_app_id, show_window_menu, move, resize, set_max_size, set_min_size, set_maximized, unset_maximized, set_fullscreen, unset_fullscreen, set_minimized }; };
struct event { enum : uint32_t { configure, close, configure_bounds, wm_capabilities }; };
inline constexpr Message requests[14]{{"destroy", "", types<>}, {"set_parent", "?o", types<&xdg_toplevel::interface>}, {"set_title", "s", types<nullptr>}, {"set_app_id", "s", types<nullptr>}, {"show_window_menu", "ouii", types<&wl_seat::interface, nullptr, nullptr, nullptr>}, {"move", "ou", types<&wl_seat::interface, nullptr>}, {"resize", "ouu", types<&wl_seat::interface, nullptr, nullptr>}, {"set_max_size", "ii", types<nullptr, nullptr>}, {"set_min_size", "ii", types<nullptr, nullptr>}, {"set_maximized", "", types<>}, {"unset_maximized", "", types<>}, {"set_fullscreen", "?o", types<&wl_output::interface>}, {"unset_fullscreen", "", types<>}, {"set_minimized", "", types<>}};
inline constexpr Message events[4]{{"configure", "iia", types<nullptr, nullptr, nullptr>}, {"close", "", types<>}, {"configure_bounds", "4ii", types<nullptr, nullptr>}, {"wm_capabilities", "5a", types<nullptr>}};
constexpr Interface interface{"xdg_toplevel", 7, 14, requests, 4, events, 1};
} // namespace xdg_toplevel
namespace xdg_popup {
struct request { enum : uint32_t { destroy, grab, reposition }; };
struct event { enum : uint32_t { configure, popup_done, repositioned }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"grab", "ou", types<&wl_seat::interface, nullptr>}, {"reposition", "3ou", types<&xdg_positioner::interface, nullptr>}};
inline constexpr Message events[3]{{"configure", "iiii", types<nullptr, nullptr, nullptr, nullptr>}, {"popup_done", "", types<>}, {"repositioned", "3u", types<nullptr>}};
constexpr Interface interface{"xdg_popup", 7, 3, requests, 3, events, 1};
} // namespace xdg_popup
namespace zxdg_decoration_manager_v1 {
struct request { enum : uint32_t { destroy, get_toplevel_decoration }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"destroy", "", types<>}, {"get_toplevel_decoration", "no", types<&zxdg_toplevel_decoration_v1::interface, &xdg_toplevel::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"zxdg_decoration_manager_v1", 1, 2, requests, 0, events, 1};
} // namespace zxdg_decoration_manager_v1
namespace zxdg_toplevel_decoration_v1 {
struct request { enum : uint32_t { destroy, set_mode, unset_mode }; };
struct event { enum : uint32_t { configure }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"set_mode", "u", types<nullptr>}, {"unset_mode", "", types<>}};
inline constexpr Message events[1]{{"configure", "u", types<nullptr>}};
constexpr Interface interface{"zxdg_toplevel_decoration_v1", 1, 3, requests, 1, events, 1};
} // namespace zxdg_toplevel_decoration_v1
namespace wp_viewporter {
struct request { enum : uint32_t { destroy, get_viewport }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"destroy", "", types<>}, {"get_viewport", "no", types<&wp_viewport::interface, &wl_surface::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wp_viewporter", 1, 2, requests, 0, events, 1};
} // namespace wp_viewporter
namespace wp_viewport {
struct request { enum : uint32_t { destroy, set_source, set_destination }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"set_source", "ffff", types<nullptr, nullptr, nullptr, nullptr>}, {"set_destination", "ii", types<nullptr, nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wp_viewport", 1, 3, requests, 0, events, 1};
} // namespace wp_viewport
namespace wp_fractional_scale_manager_v1 {
struct request { enum : uint32_t { destroy, get_fractional_scale }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"destroy", "", types<>}, {"get_fractional_scale", "no", types<&wp_fractional_scale_v1::interface, &wl_surface::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wp_fractional_scale_manager_v1", 1, 2, requests, 0, events, 1};
} // namespace wp_fractional_scale_manager_v1
namespace wp_fractional_scale_v1 {
struct request { enum : uint32_t { destroy }; };
struct event { enum : uint32_t { preferred_scale }; };
inline constexpr Message requests[1]{{"destroy", "", types<>}};
inline constexpr Message events[1]{{"preferred_scale", "u", types<nullptr>}};
constexpr Interface interface{"wp_fractional_scale_v1", 1, 1, requests, 1, events, 1};
} // namespace wp_fractional_scale_v1
namespace wp_cursor_shape_manager_v1 {
struct request { enum : uint32_t { destroy, get_pointer, get_tablet_tool_v2 }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"get_pointer", "no", types<&wp_cursor_shape_device_v1::interface, &wl_pointer::interface>}, {"get_tablet_tool_v2", "no", types<&wp_cursor_shape_device_v1::interface, nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wp_cursor_shape_manager_v1", 2, 3, requests, 0, events, 1};
} // namespace wp_cursor_shape_manager_v1
namespace wp_cursor_shape_device_v1 {
struct request { enum : uint32_t { destroy, set_shape }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"destroy", "", types<>}, {"set_shape", "uu", types<nullptr, nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wp_cursor_shape_device_v1", 2, 2, requests, 0, events, 1};
} // namespace wp_cursor_shape_device_v1
namespace zwp_relative_pointer_manager_v1 {
struct request { enum : uint32_t { destroy, get_relative_pointer }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"destroy", "", types<>}, {"get_relative_pointer", "no", types<&zwp_relative_pointer_v1::interface, &wl_pointer::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"zwp_relative_pointer_manager_v1", 1, 2, requests, 0, events, 1};
} // namespace zwp_relative_pointer_manager_v1
namespace zwp_relative_pointer_v1 {
struct request { enum : uint32_t { destroy }; };
struct event { enum : uint32_t { relative_motion }; };
inline constexpr Message requests[1]{{"destroy", "", types<>}};
inline constexpr Message events[1]{{"relative_motion", "uuffff", types<nullptr, nullptr, nullptr, nullptr, nullptr, nullptr>}};
constexpr Interface interface{"zwp_relative_pointer_v1", 1, 1, requests, 1, events, 1};
} // namespace zwp_relative_pointer_v1
namespace zwp_pointer_constraints_v1 {
struct request { enum : uint32_t { destroy, lock_pointer, confine_pointer }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"lock_pointer", "noo?ou", types<&zwp_locked_pointer_v1::interface, &wl_surface::interface, &wl_pointer::interface, nullptr, nullptr>}, {"confine_pointer", "noo?ou", types<nullptr, &wl_surface::interface, &wl_pointer::interface, nullptr, nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"zwp_pointer_constraints_v1", 1, 3, requests, 0, events, 1};
} // namespace zwp_pointer_constraints_v1
namespace zwp_locked_pointer_v1 {
struct request { enum : uint32_t { destroy, set_cursor_position_hint, set_region }; };
struct event { enum : uint32_t { locked, unlocked }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"set_cursor_position_hint", "ff", types<nullptr, nullptr>}, {"set_region", "?o", types<nullptr>}};
inline constexpr Message events[2]{{"locked", "", types<>}, {"unlocked", "", types<>}};
constexpr Interface interface{"zwp_locked_pointer_v1", 1, 3, requests, 2, events, 1};
} // namespace zwp_locked_pointer_v1
namespace wl_shm {
struct request { enum : uint32_t { create_pool, release }; };
struct event { enum : uint32_t { format }; };
inline constexpr Message requests[2]{{"create_pool", "nhi", types<&wl_shm_pool::interface, nullptr, nullptr>}, {"release", "2", types<>}};
inline constexpr Message events[1]{{"format", "u", types<nullptr>}};
constexpr Interface interface{"wl_shm", 2, 2, requests, 1, events, 2};
} // namespace wl_shm
namespace wl_shm_pool {
struct request { enum : uint32_t { create_buffer, destroy, resize }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[3]{{"create_buffer", "niiiiu", types<&wl_buffer::interface, nullptr, nullptr, nullptr, nullptr, nullptr>}, {"destroy", "", types<>}, {"resize", "i", types<nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wl_shm_pool", 2, 3, requests, 0, events, 2};
} // namespace wl_shm_pool
namespace wl_buffer {
struct request { enum : uint32_t { destroy }; };
struct event { enum : uint32_t { release }; };
inline constexpr Message requests[1]{{"destroy", "", types<>}};
inline constexpr Message events[1]{{"release", "", types<>}};
constexpr Interface interface{"wl_buffer", 1, 1, requests, 1, events, 1};
} // namespace wl_buffer
namespace wl_output {
struct request { enum : uint32_t { release }; };
struct event { enum : uint32_t { geometry, mode, done, scale, name, description }; };
inline constexpr Message requests[1]{{"release", "3", types<>}};
inline constexpr Message events[6]{{"geometry", "iiiiissi", types<nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr>}, {"mode", "uiii", types<nullptr, nullptr, nullptr, nullptr>}, {"done", "2", types<>}, {"scale", "2i", types<nullptr>}, {"name", "4s", types<nullptr>}, {"description", "4s", types<nullptr>}};
constexpr Interface interface{"wl_output", 4, 1, requests, 6, events, 1};
} // namespace wl_output
namespace wl_data_device_manager {
struct request { enum : uint32_t { create_data_source, get_data_device }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"create_data_source", "n", types<&wl_data_source::interface>}, {"get_data_device", "no", types<&wl_data_device::interface, &wl_seat::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wl_data_device_manager", 3, 2, requests, 0, events, 0};
} // namespace wl_data_device_manager
namespace wl_data_device {
struct request { enum : uint32_t { start_drag, set_selection, release }; };
struct event { enum : uint32_t { data_offer, enter, leave, motion, drop, selection }; };
inline constexpr Message requests[3]{{"start_drag", "?oo?ou", types<&wl_data_source::interface, &wl_surface::interface, &wl_surface::interface, nullptr>}, {"set_selection", "?ou", types<&wl_data_source::interface, nullptr>}, {"release", "2", types<>}};
inline constexpr Message events[6]{{"data_offer", "n", types<&wl_data_offer::interface>}, {"enter", "uoff?o", types<nullptr, &wl_surface::interface, nullptr, nullptr, &wl_data_offer::interface>}, {"leave", "", types<>}, {"motion", "uff", types<nullptr, nullptr, nullptr>}, {"drop", "", types<>}, {"selection", "?o", types<&wl_data_offer::interface>}};
constexpr Interface interface{"wl_data_device", 3, 3, requests, 6, events, 4};
} // namespace wl_data_device
namespace wl_data_offer {
struct request { enum : uint32_t { accept, receive, destroy, finish, set_actions }; };
struct event { enum : uint32_t { offer, source_actions, action }; };
inline constexpr Message requests[5]{{"accept", "u?s", types<nullptr, nullptr>}, {"receive", "sh", types<nullptr, nullptr>}, {"destroy", "", types<>}, {"finish", "3", types<>}, {"set_actions", "3uu", types<nullptr, nullptr>}};
inline constexpr Message events[3]{{"offer", "s", types<nullptr>}, {"source_actions", "3u", types<nullptr>}, {"action", "3u", types<nullptr>}};
constexpr Interface interface{"wl_data_offer", 3, 5, requests, 3, events, 4};
} // namespace wl_data_offer
namespace wl_data_source {
struct request { enum : uint32_t { offer, destroy, set_actions }; };
struct event { enum : uint32_t { target, send, cancelled, dnd_drop_performed, dnd_finished, action }; };
inline constexpr Message requests[3]{{"offer", "s", types<nullptr>}, {"destroy", "", types<>}, {"set_actions", "3u", types<nullptr>}};
inline constexpr Message events[6]{{"target", "?s", types<nullptr>}, {"send", "sh", types<nullptr, nullptr>}, {"cancelled", "", types<>}, {"dnd_drop_performed", "3", types<>}, {"dnd_finished", "3", types<>}, {"action", "3u", types<nullptr>}};
constexpr Interface interface{"wl_data_source", 3, 3, requests, 6, events, 2};
} // namespace wl_data_source
namespace wl_subcompositor {
struct request { enum : uint32_t { destroy, get_subsurface }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"destroy", "", types<>}, {"get_subsurface", "noo", types<&wl_subsurface::interface, &wl_surface::interface, &wl_surface::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wl_subcompositor", 1, 2, requests, 0, events, 1};
} // namespace wl_subcompositor
namespace wl_subsurface {
struct request { enum : uint32_t { destroy, set_position, place_above, place_below, set_sync, set_desync }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[6]{{"destroy", "", types<>}, {"set_position", "ii", types<nullptr, nullptr>}, {"place_above", "o", types<&wl_surface::interface>}, {"place_below", "o", types<&wl_surface::interface>}, {"set_sync", "", types<>}, {"set_desync", "", types<>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"wl_subsurface", 1, 6, requests, 0, events, 1};
} // namespace wl_subsurface
namespace zwp_text_input_manager_v3 {
struct request { enum : uint32_t { destroy, get_text_input }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[2]{{"destroy", "", types<>}, {"get_text_input", "no", types<&zwp_text_input_v3::interface, &wl_seat::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"zwp_text_input_manager_v3", 2, 2, requests, 0, events, 1};
} // namespace zwp_text_input_manager_v3
namespace zwp_text_input_v3 {
struct request { enum : uint32_t { destroy, enable, disable, set_surrounding_text, set_text_change_cause, set_content_type, set_cursor_rectangle, commit, set_available_actions, show_input_panel, hide_input_panel }; };
struct event { enum : uint32_t { enter, leave, preedit_string, commit_string, delete_surrounding_text, done, action, language, preedit_hint }; };
inline constexpr Message requests[11]{{"destroy", "", types<>}, {"enable", "", types<>}, {"disable", "", types<>}, {"set_surrounding_text", "sii", types<nullptr, nullptr, nullptr>}, {"set_text_change_cause", "u", types<nullptr>}, {"set_content_type", "uu", types<nullptr, nullptr>}, {"set_cursor_rectangle", "iiii", types<nullptr, nullptr, nullptr, nullptr>}, {"commit", "", types<>}, {"set_available_actions", "2a", types<nullptr>}, {"show_input_panel", "2", types<>}, {"hide_input_panel", "2", types<>}};
inline constexpr Message events[9]{{"enter", "o", types<&wl_surface::interface>}, {"leave", "o", types<&wl_surface::interface>}, {"preedit_string", "?sii", types<nullptr, nullptr, nullptr>}, {"commit_string", "?s", types<nullptr>}, {"delete_surrounding_text", "uu", types<nullptr, nullptr>}, {"done", "u", types<nullptr>}, {"action", "2uu", types<nullptr, nullptr>}, {"language", "2s", types<nullptr>}, {"preedit_hint", "2uuu", types<nullptr, nullptr, nullptr>}};
constexpr Interface interface{"zwp_text_input_v3", 2, 11, requests, 9, events, 1};
} // namespace zwp_text_input_v3
namespace xdg_activation_v1 {
struct request { enum : uint32_t { destroy, get_activation_token, activate }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"get_activation_token", "n", types<&xdg_activation_token_v1::interface>}, {"activate", "so", types<nullptr, &wl_surface::interface>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"xdg_activation_v1", 1, 3, requests, 0, events, 1};
} // namespace xdg_activation_v1
namespace xdg_activation_token_v1 {
struct request { enum : uint32_t { set_serial, set_app_id, set_surface, commit, destroy }; };
struct event { enum : uint32_t { done }; };
inline constexpr Message requests[5]{{"set_serial", "uo", types<nullptr, &wl_seat::interface>}, {"set_app_id", "s", types<nullptr>}, {"set_surface", "o", types<&wl_surface::interface>}, {"commit", "", types<>}, {"destroy", "", types<>}};
inline constexpr Message events[1]{{"done", "s", types<nullptr>}};
constexpr Interface interface{"xdg_activation_token_v1", 1, 5, requests, 1, events, 16};
} // namespace xdg_activation_token_v1
namespace xdg_toplevel_icon_manager_v1 {
struct request { enum : uint32_t { destroy, create_icon, set_icon }; };
struct event { enum : uint32_t { icon_size, done }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"create_icon", "n", types<&xdg_toplevel_icon_v1::interface>}, {"set_icon", "o?o", types<&xdg_toplevel::interface, &xdg_toplevel_icon_v1::interface>}};
inline constexpr Message events[2]{{"icon_size", "i", types<nullptr>}, {"done", "", types<>}};
constexpr Interface interface{"xdg_toplevel_icon_manager_v1", 1, 3, requests, 2, events, 1};
} // namespace xdg_toplevel_icon_manager_v1
namespace xdg_toplevel_icon_v1 {
struct request { enum : uint32_t { destroy, set_name, add_buffer }; };
struct event { enum : uint32_t {  }; };
inline constexpr Message requests[3]{{"destroy", "", types<>}, {"set_name", "s", types<nullptr>}, {"add_buffer", "oi", types<&wl_buffer::interface, nullptr>}};
inline constexpr Message events[1]{};
constexpr Interface interface{"xdg_toplevel_icon_v1", 1, 3, requests, 0, events, 1};
} // namespace xdg_toplevel_icon_v1
constexpr const Interface* interfaces[]{&wl_display::interface, &wl_registry::interface, &wl_callback::interface, &wl_compositor::interface, &wl_surface::interface, &wl_seat::interface, &wl_pointer::interface, &wl_keyboard::interface, &wl_touch::interface, &xdg_wm_base::interface, &xdg_positioner::interface, &xdg_surface::interface, &xdg_toplevel::interface, &xdg_popup::interface, &zxdg_decoration_manager_v1::interface, &zxdg_toplevel_decoration_v1::interface, &wp_viewporter::interface, &wp_viewport::interface, &wp_fractional_scale_manager_v1::interface, &wp_fractional_scale_v1::interface, &wp_cursor_shape_manager_v1::interface, &wp_cursor_shape_device_v1::interface, &zwp_relative_pointer_manager_v1::interface, &zwp_relative_pointer_v1::interface, &zwp_pointer_constraints_v1::interface, &zwp_locked_pointer_v1::interface, &wl_shm::interface, &wl_shm_pool::interface, &wl_buffer::interface, &wl_output::interface, &wl_data_device_manager::interface, &wl_data_device::interface, &wl_data_offer::interface, &wl_data_source::interface, &wl_subcompositor::interface, &wl_subsurface::interface, &zwp_text_input_manager_v3::interface, &zwp_text_input_v3::interface, &xdg_activation_v1::interface, &xdg_activation_token_v1::interface, &xdg_toplevel_icon_manager_v1::interface, &xdg_toplevel_icon_v1::interface};
