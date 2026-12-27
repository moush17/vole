// The window thread and the frame clock of Linux, for Wayland. The other systems have window.cpp and blank.cpp.
// All windows of a program share one thread and one connection. The connection starts with the first window and ends with the last one.
// libwayland-client and libxkbcommon load with the first window, so a program without a window needs neither.
//
// - Vulkan uses the same connection with event queues of its own, on the frame threads. The queue here is the default one, and only the window thread empties it.
// - After the first size, only the driver commits the surface: a commit from here could fall between two of its requests. So each answer to the
//   compositor ends with a message to Elixir that asks for a new frame. `Blank::ask_alone` is the exception, on the thread that presents, after the driver is done.
// - Other threads post functions to the window thread. The order of the locks: the lock of a window, then the one of libwayland. The three other locks here
//   (`posts_lock`, `windows_lock` and the one of an `Answer`) come last: nobody takes another lock or calls a library while they are held.
//   The lock of a job in `on_thread` comes before all of them: nobody holds another lock when it is taken.
#include "blank.h"
#include "protocols.h"
#include "thread.h"
#include "window.h"
#include <array>
#include <atomic>
#include <cerrno>
#include <climits>
#include <cmath>
#include <condition_variable>
#include <dlfcn.h>
#include <fcntl.h>
#include <functional>
#include <list>
#include <map>
#include <mutex>
#include <optional>
#include <poll.h>
#include <sys/eventfd.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

namespace {
struct Proxy;
/// As `wl_argument` in wayland-util.h.
union Argument {
    int32_t i;
    uint32_t u;
    const char* s;
    const void* o;
};
using Dispatcher = int (*)(const void*, void*, uint32_t, const Message*, Argument*);

// The functions of the two libraries: the result, the name and the arguments.
#define WAYLAND(F) \
    F(Proxy*, wl_display_connect, const char*) F(void, wl_display_disconnect, Proxy*) F(int, wl_display_get_fd, Proxy*) F(int, wl_display_prepare_read, Proxy*) \
    F(int, wl_display_read_events, Proxy*) F(void, wl_display_cancel_read, Proxy*) F(int, wl_display_dispatch_pending, Proxy*) F(int, wl_display_flush, Proxy*) \
    F(int, wl_display_get_error, Proxy*) F(uint32_t, wl_display_get_protocol_error, Proxy*, const void**, uint32_t*) \
    F(Proxy*, wl_proxy_marshal_array_flags, Proxy*, uint32_t, const Interface*, uint32_t, uint32_t, Argument*) F(uint32_t, wl_proxy_get_version, Proxy*) \
    F(int, wl_proxy_add_dispatcher, Proxy*, Dispatcher, const void*, void*) F(void*, wl_proxy_get_user_data, Proxy*) F(void, wl_proxy_destroy, Proxy*)
#define KEYBOARD(F) \
    F(void*, xkb_context_new, int) F(void*, xkb_keymap_new_from_string, void*, const char*, int, int) F(void*, xkb_state_new, void*) F(void, xkb_keymap_unref, void*) F(void, xkb_state_unref, void*) \
    F(int, xkb_state_update_mask, void*, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t) F(uint32_t, xkb_state_key_get_one_sym, void*, uint32_t) \
    F(uint32_t, xkb_state_key_get_utf32, void*, uint32_t) F(uint32_t, xkb_state_key_get_layout, void*, uint32_t) F(uint32_t, xkb_keymap_num_layouts_for_key, void*, uint32_t) F(int, xkb_state_mod_name_is_active, void*, const char*, int) \
    F(int, xkb_keymap_key_get_syms_by_level, void*, uint32_t, uint32_t, uint32_t, const uint32_t**) F(int, xkb_keymap_key_repeats, void*, uint32_t) F(uint32_t, xkb_keysym_to_utf32, uint32_t) \
    F(void*, xkb_compose_table_new_from_locale, void*, const char*, int) F(void*, xkb_compose_state_new, void*, int) F(int, xkb_compose_state_feed, void*, uint32_t) \
    F(int, xkb_compose_state_get_status, void*) F(uint32_t, xkb_compose_state_get_one_sym, void*) F(void, xkb_compose_state_reset, void*) F(void, xkb_compose_table_unref, void*) F(void, xkb_compose_state_unref, void*) \
    F(void, xkb_context_unref, void*)
#define DECLARE(result, name, ...) result (*name)(__VA_ARGS__);
WAYLAND(DECLARE)
KEYBOARD(DECLARE)
#undef DECLARE

/// Loads both libraries once. Returns null, or what is missing.
const char* load() {
    static const char* const missing = []() -> const char* {
        void* const w = dlopen("libwayland-client.so.0", RTLD_NOW);
        if (!w) return "libwayland-client.so.0 is not on this computer";
        void* const k = dlopen("libxkbcommon.so.0", RTLD_NOW);
        if (!k) return "libxkbcommon.so.0 is not on this computer";
#define FIND(result, name, ...) \
    if (!(name = reinterpret_cast<decltype(name)>(dlsym(from, #name)))) return "a library is too old, it has no " #name;
        void* from = w;
        WAYLAND(FIND)
        from = k;
        KEYBOARD(FIND)
#undef FIND
        return nullptr;
    }();
    return missing;
}

/// A file number that closes itself.
struct File {
    int fd;
    explicit File(int from) : fd(from) {}
    ~File() {
        if (fd >= 0) close(fd);
    }
    File(const File&) = delete;
    File& operator=(const File&) = delete;
};

/// What the window thread gives to a call that waits for it, for a limited time.
template <class T> class Answer {
    std::mutex lock;
    std::condition_variable came;
    std::optional<T> value;
    bool left = false;

public:
    /// False when nobody waits any more.
    bool give(T v) {
        std::lock_guard guard(lock);
        if (left) return false;
        value = std::move(v);
        came.notify_all();
        return true;
    }
    std::optional<T> wait(std::chrono::seconds time) {
        std::unique_lock guard(lock);
        left = !came.wait_for(guard, time, [&] { return value.has_value(); });
        return std::move(value);
    }
};
/// A new window, or why there is none.
struct Opened {
    uint64_t surface, display;
    std::string why;
};

struct Window;
/// The connection to the compositor, with all that the windows share.
struct Connection {
    Proxy *display = nullptr, *registry = nullptr, *compositor = nullptr, *base = nullptr, *decorations = nullptr, *viewporter = nullptr, *scales = nullptr;
    Proxy *seat = nullptr, *pointer = nullptr, *keyboard = nullptr, *touch = nullptr, *shapes = nullptr, *shape = nullptr, *relatives = nullptr, *constraints = nullptr, *shm = nullptr;
    /// The answer that comes after the first globals, and null from then on.
    Proxy* ready = nullptr;
    struct Global {
        uint32_t number;
        std::string name;
        uint32_t version;
    };
    std::vector<Global> globals;
    /// An object that Elixir made, and the process that gets its events.
    struct Object {
        const Interface* interface;
        ErlNifPid to;
        /// The buffer of a cursor. The door ends it when the compositor is done with it.
        bool taken = false;
    };
    std::map<const void*, Object> objects;

    void *context = nullptr, *keymap = nullptr, *state = nullptr, *compose = nullptr;
    int32_t rate = 25, delay = 600;
    /// The key that repeats (0: none), its last character, and the time of the next one.
    uint32_t key = 0, letter = 0;
    Clock::time_point next_repeat;

    /// The number of the seat in the registry.
    uint32_t seat_id = 0;
    /// The number of the event that brought the pointer, and the one of the last press of a key, a button or a finger.
    uint32_t entered = 0, serial = 0;
    /// The windows with the keyboard and with the pointer.
    Window *focus = nullptr, *over = nullptr;
    /// The process that made the surface under the pointer, when that is one of Elixir.
    std::optional<ErlNifPid> guest;
    /// The wheel since the last frame of events: up and down, then left and right. In 1/120 of a step, and in the units of `axis`.
    double steps[2]{}, ways[2]{};
    /// A finger on the screen, and its last place.
    struct Finger {
        Window* window;
        int64_t at;
    };
    std::map<int32_t, Finger> fingers;

    Connection() = default;
    Connection(const Connection&) = delete;
    Connection& operator=(const Connection&) = delete;
    /// Nobody else uses the connection any more: Elixir stopped the frame thread of a window before it closed the window.
    ~Connection() {
        if (display) {
            for (const auto& [p, o] : objects) wl_proxy_destroy(static_cast<Proxy*>(const_cast<void*>(p)));
            for (Proxy* p : {ready, shape, pointer, keyboard, touch, seat, shapes, relatives, constraints, shm, decorations, viewporter, scales, base, compositor, registry})
                if (p) wl_proxy_destroy(p);
            wl_display_disconnect(display);
        }
        if (state) xkb_state_unref(state);
        if (keymap) xkb_keymap_unref(keymap);
        if (compose) xkb_compose_state_unref(compose);
        if (context) xkb_context_unref(context);
    }
};

/// Only the window thread uses it, except `size` and what `lock` guards.
struct Window {
    ErlNifPid to{};
    std::string title;
    /// A popup or a child, and the window that it belongs to. Null when that one closed.
    bool is_popup = false, is_child = false;
    Window* parent = nullptr;
    /// The place of a popup: the rectangle of the parent that it belongs to, in real pixels, and its side (0 below, 1 above, 2 right, 3 left).
    int64_t at[4]{};
    uint32_t side = 0;
    /// The popup has all input of the program, so a press somewhere else closes it.
    bool grabs = false;

    /// The scale x 120, and the size that the program asked for in real pixels, or in units after the message UNITS. It counts until the compositor gives a size.
    uint32_t scale = 120;
    int wanted[2]{};
    bool in_units = false;
    int32_t asked[2]{}, units[2]{};
    /// The size from before the window was maximized or fullscreen, because a compositor can leave it to the program after that. 0 for none.
    int32_t before[2]{};
    /// The program asked for the size in `before`, so that of the compositor does not count one time.
    bool chosen = false;
    bool given = false, open = false;
    std::atomic<uint64_t> size{0};
    /// 0 normal, 1 maximized, 2 fullscreen.
    uint64_t state = 0;
    /// The height of the title bar of Elixir, and -1 while the compositor always drew the frame. `bare` and `can` are the numbers of the message BAR.
    int32_t bar = -1;
    uint32_t bare = 0, can = 15;

    /// It stays after the end of the connection, because Vulkan can still use it. Null when the window closed.
    std::shared_ptr<Connection> connection;
    Proxy *surface = nullptr, *role = nullptr, *toplevel = nullptr, *popup = nullptr, *decoration = nullptr, *viewport = nullptr, *fraction = nullptr;
    /// The call that waits for the first size, until `limit`.
    std::shared_ptr<Answer<Opened>> answer;
    Clock::time_point limit;

    uint32_t buttons = 0;
    int32_t x = 0, y = 0;

    /// The block that waits for the lock, or has it. Its owner, and what is left of a move that is not a whole count.
    std::shared_ptr<void> mouse;
    ErlNifPid owner{};
    double rest[2]{};
    bool holds = false;
    Clock::time_point give_up;
    Proxy *relative = nullptr, *locked = nullptr;
    /// The pointer over the window: a surface with a picture and its tip, or without one a shape of `wp_cursor_shape_device_v1`, and 0 for none.
    Proxy* picture = nullptr;
    int32_t tip[2]{};
    uint32_t shape = 1;

    /// For the end of `surface`, for `waits` and for the answer to a new size, because the frame thread uses `surface` and `waits` too, and commits.
    std::mutex lock;
    std::condition_variable changed;
    /// The last request for a frame, until the compositor answers it.
    Proxy* waits = nullptr;
    /// The one of `connection`, for the frame thread. It is good while there is a surface.
    Proxy* display = nullptr;
};

// These and the maps below are never destroyed, because the threads live until the BEAM ends.
std::mutex windows_lock;
/// The open windows, for the other threads.
std::map<uint64_t, std::shared_ptr<Window>>& windows = *new std::map<uint64_t, std::shared_ptr<Window>>;
std::shared_ptr<Window> find(uint64_t window) {
    std::lock_guard guard(windows_lock);
    const auto i = windows.find(window);
    return i == windows.end() ? nullptr : i->second;
}
/// Only for the window thread: all windows, the oldest one first, and the connection. It is null without a window, and after its end.
std::vector<std::shared_ptr<Window>>& all = *new std::vector<std::shared_ptr<Window>>;
std::shared_ptr<Connection>& live = *new std::shared_ptr<Connection>;

int dispatch(const void*, void*, uint32_t, const Message*, Argument*);

Argument argument(int32_t v) { return {.i = v}; }
Argument argument(uint32_t v) { return {.u = v}; }
Argument argument(const char* v) { return {.s = v}; }
Argument argument(Proxy* v) { return {.o = v}; }
/// The place of a new object in the arguments. The library fills it.
constexpr Proxy* NEW = nullptr;

template <class... A> void ask(Proxy* p, uint32_t request, A... a) {
    Argument args[]{argument(a)..., {}};
    wl_proxy_marshal_array_flags(p, request, nullptr, wl_proxy_get_version(p), 0, args);
}
/// `w` is the window of the new object, or null for an object that all windows share.
template <class... A> Proxy* make_version(Window* w, uint32_t version, Proxy* p, uint32_t request, const Interface& i, A... a) {
    Argument args[]{argument(a)..., {}};
    Proxy* const made = wl_proxy_marshal_array_flags(p, request, &i, version, 0, args);
    // Null after the end of the connection.
    if (made) wl_proxy_add_dispatcher(made, dispatch, &i, w);
    return made;
}
template <class... A> Proxy* make(Window* w, Proxy* p, uint32_t request, const Interface& i, A... a) { return make_version(w, wl_proxy_get_version(p), p, request, i, a...); }
/// Ends an object with its last request.
void end(Proxy*& p, uint32_t request) {
    Argument none[1]{};
    if (p) wl_proxy_marshal_array_flags(p, request, nullptr, wl_proxy_get_version(p), 1, none);
    p = nullptr;
}

uint64_t name(const Window& w) { return reinterpret_cast<uint64_t>(w.surface); }
/// False when the process is gone, or does not know the window yet.
bool tell(Window& w, uint32_t message, uint64_t a, int64_t b) {
    return w.open && nif::send(w.to, [&](Env e) {
        return nif::tuple(e, {nif::atom(e, "window"), nif::number(e, name(w)), nif::number(e, message), nif::number(e, a), nif::integer_term(e, b)});
    });
}
/// Two numbers of 16 bits, as Windows packs a place.
int64_t pack(int32_t x, int32_t y) { return static_cast<int64_t>(static_cast<uint32_t>(y) << 16 | (static_cast<uint32_t>(x) & 0xFFFF)); }

// ---------- size ----------

/// Tells the new size, and asks for a frame, because the compositor waits for a commit.
void resized(Window& w) {
    uint32_t p[2];
    for (int i = 0; i < 2; i++) p[i] = static_cast<uint32_t>(std::clamp<int64_t>((static_cast<int64_t>(w.units[i]) * w.scale + 60) / 120, 1, 16384));
    const uint64_t now = static_cast<uint64_t>(p[0]) << 32 | p[1];
    if (w.size.exchange(now) != now) tell(w, 0x0005, 0, pack(static_cast<int32_t>(p[0]), static_cast<int32_t>(p[1])));
    tell(w, REDRAW, 0, 0);
}
/// The height of the title bar in units. `units` are the inside, and the compositor counts the bar too.
int32_t bar(const Window& w) { return w.state == 2 ? 0 : std::max(0, w.bar); }
void fill(Window& w) {
    if (w.viewport) ask(w.viewport, wp_viewport::request::set_destination, w.units[0], w.units[1]);
    if (w.bar >= 0 && w.role) ask(w.role, xdg_surface::request::set_window_geometry, 0, -bar(w), w.units[0], w.units[1] + bar(w));
}
int32_t wanted(const Window& w, int i) { return w.in_units ? w.wanted[i] : std::max(1, static_cast<int32_t>(std::lround(w.wanted[i] * 120.0 / w.scale))); }
void set_units(Window& w) {
    const bool chosen = !w.state && std::exchange(w.chosen, false);
    for (int i = 0; i < 2; i++) {
        const int32_t before = w.state ? 0 : std::exchange(w.before[i], 0);
        if (chosen) w.asked[i] = 0;
        if (w.asked[i] > 0) w.units[i] = std::max(1, w.asked[i] - (i ? bar(w) : 0));
        else if (before) w.units[i] = before;
        else if (!w.given) w.units[i] = wanted(w, i);
    }
    fill(w);
}

// ---------- keyboard ----------

void character(Connection& c, uint32_t letter) {
    if (letter && c.focus) tell(*c.focus, 0x0102, letter, 0);
}
/// Is this keysym a letter of another script, such as Greek, Russian or Arabic? The Latin ones end before 0x370 and go on at 0x1E00, and from 0x2000 come signs.
bool foreign(uint32_t sym) {
    const uint32_t c = xkb_keysym_to_utf32(sym);
    return c >= 0x370 && (c < 0x1E00 || (c >= 0x1F00 && c < 0x2000) || c >= 0x2C00);
}
/// The Latin letter at the place of a key on most keyboards, or 0.
uint32_t latin(uint32_t code) {
    constexpr std::string_view rows[]{"qwertyuiop", "asdfghjkl", "zxcvbnm"};
    constexpr uint32_t first[]{24, 38, 52};
    for (size_t i = 0; i < 3; i++)
        if (code >= first[i] && code < first[i] + rows[i].size()) return static_cast<uint8_t>(rows[i][code - first[i]]);
    return 0;
}
/// `what`: 0 up, 1 down, 2 repeat. The keysym without Shift goes out with the one with Shift above it.
void tell_key(Connection& c, uint32_t code, int64_t what) {
    uint32_t layout = xkb_state_key_get_layout(c.state, code);
    const auto level = [&](uint32_t n) -> uint32_t {
        const uint32_t* s = nullptr;
        return xkb_keymap_key_get_syms_by_level(c.keymap, code, layout, n, &s) == 1 ? s[0] : 0;
    };
    uint64_t sym = level(0);
    if (foreign(level(0))) {
        // As on Windows, Ctrl and the key of С copies on a Russian keyboard. The other keyboards of the person come first, and then the place of the key.
        const uint32_t own = layout, all = xkb_keymap_num_layouts_for_key(c.keymap, code);
        for (layout = 0; layout < all && (!level(0) || foreign(level(0)));) layout++;
        const uint32_t there = layout < all ? 0 : latin(code);
        if (layout == all) layout = own;
        sym = there ? there : level(0);
    }
    // The keypad follows Num Lock.
    const uint32_t now = xkb_state_key_get_one_sym(c.state, code);
    if (c.focus) tell(*c.focus, KEY, (now >= 0xFF80 && now <= 0xFFBD ? now : sym) | uint64_t{level(1)} << 32, what | static_cast<int64_t>(code - 8) << 8);
}
/// The character of a key, or 0. Dead keys come together here.
uint32_t letter(Connection& c, uint32_t code) {
    // Effective modifiers: 8. A key with one of these is a command, as on Windows. AltGr is another one.
    for (const char* mod : {"Control", "Mod1", "Mod4"})
        if (xkb_state_mod_name_is_active(c.state, mod, 8) > 0) return 0;
    const uint32_t sym = xkb_state_key_get_one_sym(c.state, code);
    if (c.compose && xkb_compose_state_feed(c.compose, sym) == 1) {
        const int status = xkb_compose_state_get_status(c.compose);
        if (status == 2) return xkb_keysym_to_utf32(xkb_compose_state_get_one_sym(c.compose));
        if (status != 0) return 0;
    }
    return xkb_state_key_get_utf32(c.state, code);
}
void new_keymap(Connection& c, uint32_t format, const File& file, uint32_t size) {
    // The compositor can make the file shorter at any time, and a look at a mapped file past its end would end the BEAM. So this reads a copy.
    struct stat about{};
    if (format != 1 || size == 0 || size > 16u << 20 || fstat(file.fd, &about) != 0 || !S_ISREG(about.st_mode) || about.st_size < size) return;
    std::string text(size, '\0');
    for (size_t done = 0; done < size;) {
        const ssize_t n = pread(file.fd, text.data() + done, size - done, static_cast<off_t>(done));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return;
        done += static_cast<size_t>(n);
    }
    void* const k = xkb_keymap_new_from_string(c.context, text.c_str(), 1, 0);
    void* const s = k ? xkb_state_new(k) : nullptr;
    if (!s) return;
    if (c.state) xkb_state_unref(c.state);
    if (c.keymap) xkb_keymap_unref(c.keymap);
    c.key = 0;
    c.keymap = k;
    c.state = s;
}

// ---------- mouse ----------

/// The pointer of the window that it is over: hidden during a lock.
void cursor(Connection& c) {
    if (!c.over) return;
    const Window& w = *c.over;
    // Without shapes a hidden pointer with a name cannot come back, so it stays as it is.
    if (w.picture || !w.shape || (w.holds && c.shape)) ask(c.pointer, wl_pointer::request::set_cursor, c.entered, w.holds ? nullptr : w.picture, w.tip[0], w.tip[1]);
    else if (c.shape) ask(c.shape, wp_cursor_shape_device_v1::request::set_shape, c.entered, w.shape);
}
/// The message CURSOR.
void set_cursor(Window& w, uint64_t what, int64_t l) {
    Connection& c = *w.connection;
    const auto part = [&](int i) { return static_cast<int32_t>(l >> (16 * i) & 0xFFFF); };
    Proxy* made = nullptr;
    // The last shape of version 1. The compositor ends the connection for a shape that it does not know.
    if (what > 34 && what <= 0xFFFF) return;
    if (what > 0xFFFF) {
        const auto o = c.objects.find(reinterpret_cast<const void*>(what));
        if (o == c.objects.end() || o->second.interface != &wl_buffer::interface || !part(2) || !part(3)) return;
        made = make(nullptr, c.compositor, wl_compositor::request::create_surface, wl_surface::interface, NEW);
        // Null after the end of the connection.
        if (!made) return;
        o->second.taken = true;
        Proxy* size = c.viewporter ? make(nullptr, c.viewporter, wp_viewporter::request::get_viewport, wp_viewport::interface, NEW, made) : nullptr;
        if (size) ask(size, wp_viewport::request::set_destination, part(2), part(3));
        ask(made, wl_surface::request::attach, static_cast<Proxy*>(const_cast<void*>(o->first)), 0, 0);
        ask(made, wl_surface::request::damage, 0, 0, part(2), part(3));
        ask(made, wl_surface::request::commit);
        // The size stays, because the end of a viewport counts only with the next commit, and none comes.
        end(size, wp_viewport::request::destroy);
    }
    Proxy* old = std::exchange(w.picture, made);
    w.shape = made ? 0 : static_cast<uint32_t>(what);
    for (int i = 0; i < 2; i++) w.tip[i] = made ? part(i) : 0;
    if (c.over == &w) cursor(c);
    end(old, wl_surface::request::destroy);
}
/// Ends a lock or the wait for one, and says so.
void unlock(Window& w) {
    end(w.locked, zwp_locked_pointer_v1::request::destroy);
    end(w.relative, zwp_relative_pointer_v1::request::destroy);
    w.mouse.reset();
    if (std::exchange(w.holds, false)) cursor(*w.connection);
    tell(w, LOCK, 0, 0);
}
void lock(Window& w, std::shared_ptr<void> block, const ErlNifPid& owner) {
    const Connection& c = *w.connection;
    w.owner = owner;
    if (!block || c.focus != &w || !c.pointer || !c.relatives || !c.constraints) return unlock(w);
    const bool before = w.mouse != nullptr;
    w.mouse = std::move(block);
    if (before) {
        if (w.holds) tell(w, LOCK, 1, 0);
        return;
    }
    w.rest[0] = w.rest[1] = 0;
    w.give_up = Clock::now() + 500ms;
    w.relative = make(&w, c.relatives, zwp_relative_pointer_manager_v1::request::get_relative_pointer, zwp_relative_pointer_v1::interface, NEW, c.pointer);
    // 1: the lock is over when the compositor ends it.
    w.locked = make(&w, c.constraints, zwp_pointer_constraints_v1::request::lock_pointer, zwp_locked_pointer_v1::interface, NEW, w.surface, c.pointer, NEW, 1u);
}
/// A place in the window in real pixels.
int32_t real(const Window& w, int32_t v) {
    // Units of 1/256, and floor, because a place left of the window is negative.
    return static_cast<int32_t>(std::clamp(std::floor(v * static_cast<double>(w.scale) / (256 * 120)), -32768.0, 32767.0));
}
void place(Window& w, int32_t x, int32_t y) {
    w.x = real(w, x);
    w.y = real(w, y);
    tell(w, 0x0200, 0, pack(w.x, w.y));
}
void click(Window& w, uint32_t button, bool down) {
    struct Button {
        uint32_t code, bit, message, high;
    };
    constexpr Button all[]{{0x110, 1, 0x201, 0}, {0x111, 2, 0x204, 0}, {0x112, 4, 0x207, 0}, {0x113, 8, 0x20B, 1}, {0x114, 16, 0x20B, 2}, {0x116, 8, 0x20B, 1}, {0x115, 16, 0x20B, 2}};
    for (const Button& b : all) {
        if (b.code != button) continue;
        w.buttons = down ? w.buttons | b.bit : w.buttons & ~b.bit;
        // Windows also says "free" before the last "up".
        if (!down && !w.buttons) tell(w, 0x0215, 0, 0);
        tell(w, b.message + !down, static_cast<uint64_t>(b.high) << 16, pack(w.x, w.y));
    }
}
/// The end of a group of events. A device without steps gives ways, and 10 units are one step.
void wheel(Connection& c) {
    for (int i = 0; i < 2; i++) {
        const double n = std::exchange(c.steps[i], 0), way = std::exchange(c.ways[i], 0);
        const long turn = std::lround(n != 0 ? n : way * 12);
        // Wayland counts down as more, and Windows up.
        if (turn && c.over) tell(*c.over, i == 0 ? 0x020A : 0x020E, static_cast<uint64_t>(static_cast<uint16_t>(i == 0 ? -turn : turn)) << 16, 0);
    }
}
/// The mouse left while a button is down, and no "up" comes.
void let_go(Window& w) {
    if (std::exchange(w.buttons, 0)) tell(w, 0x0215, 0, 0);
}
/// The compositor uses the fingers for something else, and no "up" comes.
void fingers_gone(Connection& c) {
    for (const auto& w : all)
        if (std::erase_if(c.fingers, [&](const auto& f) { return f.second.window == w.get(); })) tell(*w, TOUCH, 3ull << 32, 0);
}

// ---------- windows ----------

/// Takes the window from the screen. Its surface stays, because the frame thread can still use it.
void hide(Window& w) {
    end(w.decoration, zxdg_toplevel_decoration_v1::request::destroy);
    end(w.toplevel, xdg_toplevel::request::destroy);
    end(w.popup, xdg_popup::request::destroy);
    end(w.role, xdg_surface::request::destroy);
}
/// `p` is a popup over `w`, or over another popup over it.
bool is_over(const Window& p, const Window& w) {
    for (const Window* q = &p; q && q->popup; q = q->parent)
        if (q->parent == &w) return true;
    return false;
}
/// Takes some popups from the screen. Elixir hears it as a close, and answers with CLOSE. The topmost one goes first, or the compositor ends the connection.
template <class F> void dismiss(F which) {
    for (size_t i = all.size(); i-- > 0;) {
        Window& p = *all[i];
        if (!p.popup || !which(p)) continue;
        if (p.mouse) unlock(p);
        tell(p, 0x0010, 0, 0);
        hide(p);
    }
}
/// The frame is due, or no answer will come any more.
void answered(Window& w) {
    std::lock_guard guard(w.lock);
    if (w.waits) wl_proxy_destroy(std::exchange(w.waits, nullptr));
    w.changed.notify_all();
}
/// Frees all of the window. The connection ends with its last window.
void close_window(std::shared_ptr<Window> w) {
    dismiss([&](const Window& p) { return is_over(p, *w); });
    const std::shared_ptr<Connection> c = std::move(w->connection);
    if (c->focus == w.get()) c->focus = nullptr, c->key = 0;
    if (c->over == w.get()) c->over = nullptr;
    std::erase_if(c->fingers, [&](const auto& f) { return f.second.window == w.get(); });
    std::erase(all, w);
    for (const auto& other : all)
        if (other->parent == w.get()) other->parent = nullptr;
    {
        std::lock_guard guard(windows_lock);
        windows.erase(name(*w));
    }
    w->size = 0;
    w->mouse.reset();
    end(w->locked, zwp_locked_pointer_v1::request::destroy);
    end(w->relative, zwp_relative_pointer_v1::request::destroy);
    hide(*w);
    // The next window can get the same address as its name. So Elixir drops all messages with this name up to this one.
    tell(*w, CLOSED, 0, 0);
    std::lock_guard guard(w->lock);
    if (w->waits) wl_proxy_destroy(std::exchange(w->waits, nullptr));
    end(w->viewport, wp_viewport::request::destroy);
    end(w->fraction, wp_fractional_scale_v1::request::destroy);
    end(w->surface, wl_surface::request::destroy);
    end(w->picture, wl_surface::request::destroy);
    w->changed.notify_all();
}

// ---------- the objects of Elixir ----------

/// As `wl_array` in wayland-util.h.
struct Array {
    size_t size, alloc;
    const void* data;
};
/// Calls `f` with the letter, the value and the interface of each argument. The digits and "?" in a signature are no arguments.
template <class F> void each_argument(const Message& m, const Argument* a, F f) {
    size_t n = 0;
    for (const char* s = m.signature; *s; s++) {
        if (*s < 'a') continue;
        f(*s, a[n], static_cast<const Interface*>(m.types[n]));
        n++;
    }
}
/// `{:wayland, object, interface, event, arguments}`. False when the process is gone.
bool pass_on(const ErlNifPid& to, const void* object, const Interface& i, const Message& m, const Argument* a) {
    return nif::send(to, [&](Env e) {
        std::vector<Term> terms;
        each_argument(m, a, [&](char kind, const Argument& v, const Interface*) {
            const Array* const bytes = static_cast<const Array*>(v.o);
            switch (kind) {
            case 'u': terms.push_back(nif::number(e, v.u)); break;
            case 'f': terms.push_back(enif_make_double(e, v.i / 256.0)); break;
            case 's': terms.push_back(v.s ? nif::binary(e, v.s) : nif::atom(e, "nil")); break;
            case 'a': terms.push_back(nif::binary(e, bytes->data, bytes->size)); break;
            case 'o':
            case 'n': terms.push_back(v.o ? nif::number(e, reinterpret_cast<uint64_t>(v.o)) : nif::atom(e, "nil")); break;
            default: terms.push_back(nif::integer_term(e, v.i));
            }
        });
        const Term list = enif_make_list_from_array(e, terms.data(), static_cast<unsigned>(terms.size()));
        return nif::tuple(e, {nif::atom(e, "wayland"), nif::number(e, reinterpret_cast<uint64_t>(object)), nif::binary(e, i.name), nif::binary(e, m.name), list});
    });
}
/// Ends an object of Elixir, with the request that its protocol has for that.
void finish(Connection& c, const void* object) {
    const auto o = c.objects.find(object);
    if (o == c.objects.end()) return;
    const Interface& i = *o->second.interface;
    c.objects.erase(o);
    Proxy* p = static_cast<Proxy*>(const_cast<void*>(object));
    for (int r = 0; r < i.request_count; r++) {
        // The signature has only the first version of the request, or nothing.
        const char* const s = i.requests[r].signature;
        if ((i.last >> r & 1) && s[std::strspn(s, "0123456789")] == '\0' && std::strtoul(s, nullptr, 10) <= wl_proxy_get_version(p)) return end(p, static_cast<uint32_t>(r));
    }
    wl_proxy_destroy(p);
}
/// Passes an event of an object of Elixir on.
int forward(const void* interface, void* proxy, uint32_t, const Message* m, Argument* a) {
    // The library is C, so no exception can go through it.
    try {
        const Interface& i = *static_cast<const Interface*>(interface);
        Connection& c = *live;
        const auto [_, to, taken] = c.objects.at(proxy);
        // A new object needs its dispatcher before the next event.
        each_argument(*m, a, [&](char kind, const Argument& v, const Interface* made) {
            if (kind != 'n' || !v.o) return;
            c.objects.insert_or_assign(v.o, Connection::Object{made, to});
            wl_proxy_add_dispatcher(static_cast<Proxy*>(const_cast<void*>(v.o)), forward, made, nullptr);
        });
        const bool heard = pass_on(to, proxy, i, *m, a);
        if (!heard) {
            each_argument(*m, a, [&](char kind, const Argument& v, const Interface*) {
                if (kind == 'h') close(v.i);
                if (kind == 'n') finish(c, v.o);
            });
        }
        // Nobody else ends an object of a process that is gone, and a callback ends by itself.
        if (!heard || taken || &i == &wl_callback::interface) finish(c, proxy);
    } catch (...) {
    }
    return 0;
}
/// The window with this name, when its connection lives.
std::shared_ptr<Window> living(uint64_t window) {
    for (const auto& w : all)
        if (w->open && w->connection == live && name(*w) == window) return w;
    return nullptr;
}
/// The objects of the door that Elixir can name.
struct Own {
    const char* key;
    const Proxy* proxy;
    const Interface* interface;
};
std::array<Own, 11> own(const Connection& c, const Window& w) {
    return {{{"registry", c.registry, &wl_registry::interface}, {"compositor", c.compositor, &wl_compositor::interface}, {"base", c.base, &xdg_wm_base::interface}, {"seat", c.seat, &wl_seat::interface},
             {"pointer", c.pointer, &wl_pointer::interface}, {"keyboard", c.keyboard, &wl_keyboard::interface}, {"surface", w.surface, &wl_surface::interface}, {"role", w.role, &xdg_surface::interface},
             {"toplevel", w.toplevel, &xdg_toplevel::interface}, {"decoration", w.decoration, &zxdg_toplevel_decoration_v1::interface}, {"shm", c.shm, &wl_shm::interface}}};
}
/// The interface of an object that Elixir can use, or null. It only compares addresses, so any number is safe.
const Interface* interface_of(const Connection& c, int64_t object) {
    const void* const p = reinterpret_cast<const void*>(object);
    if (!p) return nullptr;
    if (const auto o = c.objects.find(p); o != c.objects.end()) return o->second.interface;
    for (const auto& w : all) {
        if (w->connection.get() != &c) continue;
        for (const Own& o : own(c, *w))
            if (p == o.proxy) return o.interface;
    }
    return nullptr;
}
const Interface* interface_named(Bytes name) {
    const std::string_view n(reinterpret_cast<const char*>(name.data()), name.size());
    for (const Interface* i : interfaces)
        if (n == i->name) return i;
    throw Bad{};
}
/// No request has more arguments.
constexpr size_t MOST = 20;
/// The answer to a request: a new object, 0 without one, or null when an object is gone.
using Reply = std::optional<uint64_t>;

/// Sends a request of Elixir. It throws `Bad` for all that the library or the compositor would answer with the end of the connection, as far as the tables know it.
Reply request(uint64_t window, uint64_t object, std::string_view what, Env env, const std::vector<Term>& values, const ErlNifPid& to) {
    const auto need = [](bool good) {
        if (!good) throw Bad{};
    };
    if (!living(window)) return {};
    Connection& c = *live;
    Proxy* const p = reinterpret_cast<Proxy*>(object);
    const Interface* const i = interface_of(c, static_cast<int64_t>(object));
    if (!i) return {};
    uint32_t r = 0;
    while (r < static_cast<uint32_t>(i->request_count) && what != i->requests[r].name) r++;
    need(r < static_cast<uint32_t>(i->request_count));
    const Message& m = i->requests[r];
    const bool last = i->last >> r & 1;
    // The door ends its own objects, and only the driver commits a window.
    if (!c.objects.contains(p)) need(!last && !(i == &wl_surface::interface && r == wl_surface::request::commit));

    uint32_t version = wl_proxy_get_version(p);
    // The digits before a signature are the first version that has the request.
    need(std::strtoul(m.signature, nullptr, 10) <= version);
    Argument args[MOST]{};
    Array arrays[MOST]{};
    // What the arguments point to.
    std::list<std::string> texts;
    std::list<File> files;
    const Interface* made = nullptr;
    size_t n = 0, size = 8;
    for (const char* s = m.signature; *s; s++) {
        if (*s < 'a') continue;
        need(n < values.size());
        const Term t = values[n];
        // The value of `{kind, value}`.
        const auto of = [&](const char* kind) {
            const Term* pair;
            int parts;
            need(enif_get_tuple(env, t, &parts, &pair) && parts == 2 && enif_is_identical(pair[0], nif::atom(env, kind)));
            return pair[1];
        };
        Argument& to_send = args[n++];
        size += 4;
        if (enif_is_identical(t, nif::atom(env, "nil"))) {
            need(s != m.signature && s[-1] == '?');
            continue;
        }
        switch (*s) {
        case 'i':
        case 'u': {
            const int64_t v = nif::integer(env, t);
            need(*s == 'i' ? v >= INT32_MIN && v <= INT32_MAX : v >= 0 && v <= UINT32_MAX);
            to_send.u = static_cast<uint32_t>(v);
            break;
        }
        case 'f': {
            const Term v = of("fixed");
            double f;
            if (!enif_get_double(env, v, &f)) f = static_cast<double>(nif::integer(env, v));
            // 24 bits before the point and 8 behind it.
            need(f >= -8388608 && f < 8388607.99);
            to_send.i = static_cast<int32_t>(std::lround(f * 256));
            break;
        }
        case 's': {
            const Bytes b = nif::bytes(env, t);
            const std::string& text = texts.emplace_back(b.begin(), b.end());
            need(text.find('\0') == std::string::npos);
            to_send.s = text.c_str();
            size += (text.size() + 4) / 4 * 4;
            break;
        }
        case 'a': {
            const Bytes b = nif::bytes(env, t);
            arrays[n - 1] = {b.size(), 0, b.data()};
            to_send.o = &arrays[n - 1];
            size += (b.size() + 3) / 4 * 4;
            break;
        }
        case 'o': {
            const int64_t other = nif::integer(env, t);
            const Interface* const its = interface_of(c, other);
            if (!its) return {};
            need(its == m.types[n - 1]);
            to_send.o = reinterpret_cast<const void*>(other);
            break;
        }
        case 'n':
            // Only `bind` has no interface in the tables. An object whose interface is not there cannot be made.
            made = interface_named(nif::bytes(env, of("new")));
            need(i == &wl_registry::interface || made == m.types[n - 1]);
            break;
        case 'h': {
            const int64_t fd = nif::integer(env, of("fd"));
            need(fd >= 0 && fd <= INT_MAX);
            // A copy, because a wrong number would end the connection, and another process can close it at any time.
            to_send.i = files.emplace_back(fcntl(static_cast<int>(fd), F_DUPFD_CLOEXEC, 0)).fd;
            need(to_send.i >= 0);
            break;
        }
        }
    }
    // The library ends the connection at a longer message.
    need(n == values.size() && size <= 4096);
    if (i == &wl_registry::interface) {
        const auto g = std::ranges::find(c.globals, args[0].u, &Connection::Global::number);
        if (g == c.globals.end()) return {};
        version = args[2].u;
        // A higher version could bring events that the tables do not know, and that ends the connection.
        need(g->name == args[1].s && g->name == made->name && version >= 1 && version <= std::min(g->version, static_cast<uint32_t>(made->version)));
    }
    Proxy* const fresh = wl_proxy_marshal_array_flags(p, r, made, version, last, args);
    if (last) c.objects.erase(p);
    // The connection ended.
    if (made && !fresh) return {};
    if (!fresh) return 0;
    c.objects.insert_or_assign(fresh, Connection::Object{made, to});
    wl_proxy_add_dispatcher(fresh, forward, made, nullptr);
    return reinterpret_cast<uint64_t>(fresh);
}

// ---------- events ----------

/// The window of a surface in an event. Null for one that is gone or that Elixir made.
Window* window_of(const Argument& surface) { return surface.o ? static_cast<Window*>(wl_proxy_get_user_data(static_cast<Proxy*>(const_cast<void*>(surface.o)))) : nullptr; }

void on_global(Connection& c, uint32_t id, std::string_view what, uint32_t version) {
    const auto bind = [&](Proxy*& to, const Interface& i, uint32_t most) {
        if (to || what != i.name) return;
        const uint32_t v = std::min(version, most);
        to = make_version(nullptr, v, c.registry, wl_registry::request::bind, i, id, i.name, v, NEW);
    };
    bind(c.compositor, wl_compositor::interface, 4);
    bind(c.base, xdg_wm_base::interface, 5);
    // Version 5 brought the end of a group of wheel events. With version 10 the compositor can repeat the keys.
    // shortcut: an older compositor gives no keys and no mouse.
    if (version >= 5 && !c.seat) {
        bind(c.seat, wl_seat::interface, 9);
        if (c.seat) c.seat_id = id;
    }
    bind(c.decorations, zxdg_decoration_manager_v1::interface, 1);
    bind(c.viewporter, wp_viewporter::interface, 1);
    bind(c.scales, wp_fractional_scale_manager_v1::interface, 1);
    bind(c.shapes, wp_cursor_shape_manager_v1::interface, 1);
    bind(c.relatives, zwp_relative_pointer_manager_v1::interface, 1);
    bind(c.constraints, zwp_pointer_constraints_v1::interface, 1);
    bind(c.shm, wl_shm::interface, 1);
}
void focus_lost(Connection& c) {
    c.key = 0;
    // A dead key does not join a letter in another window.
    if (c.compose) xkb_compose_state_reset(c.compose);
    Window* const w = std::exchange(c.focus, nullptr);
    if (!w) return;
    if (w->mouse) unlock(*w);
    tell(*w, 0x0008, 0, 0);
}
void on_seat(Connection& c, uint32_t has) {
    if ((has & 1) && !c.pointer) {
        c.pointer = make(nullptr, c.seat, wl_seat::request::get_pointer, wl_pointer::interface, NEW);
        if (c.shapes) c.shape = make(nullptr, c.shapes, wp_cursor_shape_manager_v1::request::get_pointer, wp_cursor_shape_device_v1::interface, NEW, c.pointer);
    } else if (!(has & 1) && c.pointer) {
        for (const auto& w : all)
            if (w->connection.get() == &c && w->mouse) unlock(*w);
        if (Window* const w = std::exchange(c.over, nullptr)) let_go(*w);
        end(c.shape, wp_cursor_shape_device_v1::request::destroy);
        end(c.pointer, wl_pointer::request::release);
    }
    if ((has & 2) && !c.keyboard) {
        c.keyboard = make(nullptr, c.seat, wl_seat::request::get_keyboard, wl_keyboard::interface, NEW);
    } else if (!(has & 2) && c.keyboard) {
        focus_lost(c);
        end(c.keyboard, wl_keyboard::request::release);
    }
    if ((has & 4) && !c.touch) {
        c.touch = make(nullptr, c.seat, wl_seat::request::get_touch, wl_touch::interface, NEW);
    } else if (!(has & 4) && c.touch) {
        fingers_gone(c);
        end(c.touch, wl_touch::request::release);
    }
}
void on_registry(Connection& c, uint32_t event, const Argument* a) {
    if (event == wl_registry::event::global) {
        c.globals.push_back({a[0].u, a[1].s, a[2].u});
        on_global(c, a[0].u, a[1].s, a[2].u);
    } else {
        std::erase_if(c.globals, [&](const Connection::Global& g) { return g.number == a[0].u; });
        if (c.seat && a[0].u == c.seat_id) {
            on_seat(c, 0);
            end(c.seat, wl_seat::request::release);
        }
    }
    // Each process with a window hears it one time. Before the first window is there, `wayland_objects` has the list.
    std::vector<ErlNifPid> told;
    for (const auto& w : all) {
        if (!w->open || w->connection.get() != &c || std::ranges::any_of(told, [&](const ErlNifPid& t) { return enif_compare_pids(&t, &w->to) == 0; })) continue;
        told.push_back(w->to);
        pass_on(w->to, c.registry, wl_registry::interface, wl_registry::interface.events[event], a);
    }
}
void on_pointer(Connection& c, uint32_t event, const Argument* a) {
    using E = wl_pointer::event;
    if (event == E::enter) {
        const auto o = c.objects.find(a[1].o);
        c.guest = o == c.objects.end() ? std::nullopt : std::optional(o->second.to);
    }
    if (c.guest) pass_on(*c.guest, c.pointer, wl_pointer::interface, wl_pointer::interface.events[event], a);
    switch (event) {
    case E::enter:
        c.entered = a[0].u;
        c.over = window_of(a[1]);
        cursor(c);
        if (c.over) place(*c.over, a[2].i, a[3].i);
        break;
    case E::leave:
        if (Window* const w = std::exchange(c.over, nullptr)) let_go(*w);
        break;
    case E::motion:
        if (c.over) place(*c.over, a[1].i, a[2].i);
        break;
    case E::button:
        if (a[3].u) c.serial = a[0].u;
        if (c.over) click(*c.over, a[2].u, a[3].u != 0);
        break;
    case E::axis:
        if (a[1].u <= 1) c.ways[a[1].u] += a[2].i / 256.0;
        break;
    case E::axis_discrete:
        if (a[0].u <= 1) c.steps[a[0].u] += a[1].i * 120.0;
        break;
    case E::axis_value120:
        if (a[0].u <= 1) c.steps[a[0].u] += a[1].i;
        break;
    case E::frame: wheel(c); break;
    }
}
void on_keyboard(Connection& c, uint32_t event, const Argument* a) {
    using E = wl_keyboard::event;
    switch (event) {
    case E::keymap: new_keymap(c, a[0].u, File(a[1].i), a[2].u); break;
    case E::enter:
        focus_lost(c);
        c.focus = window_of(a[1]);
        if (c.focus) tell(*c.focus, 0x0007, 0, 0);
        break;
    case E::leave: focus_lost(c); break;
    case E::key: {
        if (a[3].u) c.serial = a[0].u;
        if (!c.state) break;
        // The numbers of X are 8 higher than those of Linux.
        const uint32_t code = a[2].u + 8;
        if (a[3].u == 0) {
            if (c.key == code) c.key = 0;
            tell_key(c, code, 0);
            break;
        }
        tell_key(c, code, 1);
        const uint32_t l = letter(c, code);
        character(c, l);
        if (c.focus && c.rate > 0 && xkb_keymap_key_repeats(c.keymap, code)) {
            c.key = code;
            c.letter = l;
            c.next_repeat = Clock::now() + std::chrono::milliseconds(c.delay);
        }
        break;
    }
    case E::modifiers:
        if (c.state) xkb_state_update_mask(c.state, a[1].u, a[2].u, a[3].u, 0, 0, a[4].u);
        break;
    case E::repeat_info:
        c.rate = std::min(a[0].i, 1000);
        c.delay = a[1].i;
        if (c.rate <= 0) c.key = 0;
        break;
    }
}
void on_touch(Connection& c, uint32_t event, const Argument* a) {
    using E = wl_touch::event;
    using Finger = Connection::Finger;
    // `how`: 0 up, 1 down, 2 move.
    const auto say = [](int32_t id, const Finger& f, uint64_t how) { tell(*f.window, TOUCH, how << 32 | static_cast<uint32_t>(id), f.at); };
    switch (event) {
    case E::down: {
        c.serial = a[0].u;
        Window* const w = window_of(a[2]);
        if (!w || c.fingers.size() >= 64 || c.fingers.contains(a[3].i)) break;
        const Finger f{w, pack(real(*w, a[4].i), real(*w, a[5].i))};
        c.fingers.emplace(a[3].i, f);
        say(a[3].i, f, 1);
        break;
    }
    case E::motion:
        if (const auto i = c.fingers.find(a[1].i); i != c.fingers.end()) {
            Finger& f = i->second;
            f.at = pack(real(*f.window, a[2].i), real(*f.window, a[3].i));
            say(i->first, f, 2);
        }
        break;
    case E::up:
        if (const auto i = c.fingers.find(a[2].i); i != c.fingers.end()) {
            say(i->first, i->second, 0);
            c.fingers.erase(i);
        }
        break;
    case E::cancel: fingers_gone(c); break;
    }
}
void on_move(Window& w, const Argument* a) {
    if (!w.holds) return;
    // A program that died cannot end its lock, see window.cpp.
    if (!enif_is_process_alive(nullptr, &w.owner)) return unlock(w);
    int32_t move[2];
    for (int i = 0; i < 2; i++) {
        // The counts of the device, before the compositor makes them faster.
        w.rest[i] += a[4 + i].i / 256.0;
        move[i] = static_cast<int32_t>(w.rest[i]);
        w.rest[i] -= move[i];
    }
    if (move[0] || move[1]) add_move(*static_cast<Input*>(w.mouse.get()), move[0], move[1]);
}
/// Calls `f` with each number of an array of the compositor.
template <class F> void each_number(const Argument& a, F f) {
    const Array& all_of_it = *static_cast<const Array*>(a.o);
    for (size_t at = 0; at + 4 <= all_of_it.size; at += 4) {
        uint32_t n;
        std::memcpy(&n, static_cast<const char*>(all_of_it.data) + at, 4);
        f(n);
    }
}
void on_toplevel(Window& w, uint32_t event, const Argument* a) {
    if (event == xdg_toplevel::event::close) {
        if (w.mouse) unlock(w);
        // Elixir decides, and answers with CLOSE. When nobody hears it, the window leaves the screen.
        if (!tell(w, 0x0010, 0, 0)) {
            dismiss([&](const Window& p) { return is_over(p, w); });
            hide(w);
        }
    } else if (event == xdg_toplevel::event::configure) {
        w.asked[0] = a[0].i;
        w.asked[1] = a[1].i;
        uint64_t state = 0;
        each_number(a[2], [&](uint32_t s) { state = s == 1 || s == 2 ? std::max<uint64_t>(state, s) : state; });
        if (state && !w.state)
            for (int i = 0; i < 2; i++) w.before[i] = w.units[i];
        if (std::exchange(w.state, state) != state) tell(w, STATE, state, 0);
    } else if (event == xdg_toplevel::event::wm_capabilities) {
        w.can = 0;
        each_number(a[0], [&](uint32_t can) { w.can |= can >= 1 && can <= 4 ? 1u << (can - 1) : 0; });
        if (w.bare) tell(w, BAR, w.bare, w.can);
    }
}

/// The message UNITS. The scale can be there already, and then the size was made with it.
void count_in_units(Window& w) {
    w.in_units = true;
    if (w.is_popup || w.given || w.state || !w.units[0]) return;
    set_units(w);
    resized(w);
}

/// The message SIZE. A maximized window gets this size when it is normal again.
void want_size(Window& w, uint64_t width, int64_t height) {
    if (w.is_popup) return;
    const int64_t size[2]{static_cast<int64_t>(std::min<uint64_t>(width, 16384)), height};
    w.chosen = w.state != 0;
    for (int i = 0; i < 2; i++) {
        w.wanted[i] = static_cast<int>(std::clamp<int64_t>(size[i], 1, 16384));
        const int32_t units = wanted(w, i);
        if (w.state) {
            w.before[i] = units;
        } else {
            w.asked[i] = 0;
            w.units[i] = units;
        }
    }
    if (w.state) return;
    fill(w);
    resized(w);
}
/// The message BAR. `keeps`: a size of the compositor from before does not count for the height, but a maximized window keeps its outside.
void set_bar(Window& w, uint64_t height, bool keeps) {
    if (w.is_popup) return;
    if (keeps && !w.state) w.asked[1] = 0;
    w.bar = static_cast<int32_t>(std::min<uint64_t>(height, 256));
    set_units(w);
    resized(w);
}

int dispatch(const void* interface, void* proxy, uint32_t event, const Message*, Argument* a) {
    Proxy* const p = static_cast<Proxy*>(proxy);
    Window* const window = static_cast<Window*>(wl_proxy_get_user_data(p));
    Connection& c = *live;
    const auto is = [&](const Interface& i) { return interface == &i; };
    // The library is C, so no exception can go through it.
    try {
        // The objects that all windows share.
        if (p == c.ready) {
            wl_proxy_destroy(std::exchange(c.ready, nullptr));
        } else if (is(wl_registry::interface)) {
            on_registry(c, event, a);
        } else if (is(wl_seat::interface)) {
            if (event == wl_seat::event::capabilities) on_seat(c, a[0].u);
        } else if (is(wl_pointer::interface)) {
            on_pointer(c, event, a);
        } else if (is(wl_keyboard::interface)) {
            on_keyboard(c, event, a);
        } else if (is(wl_touch::interface)) {
            on_touch(c, event, a);
        } else if (is(xdg_wm_base::interface)) {
            ask(c.base, xdg_wm_base::request::pong, a[0].u);
        }
        if (!window) return 0;
        Window& w = *window;
        if (is(wl_callback::interface)) {
            // The library holds no lock of its own now, so the order of the locks is that of `Blank::ask`.
            answered(w);
        } else if (is(zwp_relative_pointer_v1::interface)) {
            on_move(w, a);
        } else if (is(xdg_toplevel::interface)) {
            on_toplevel(w, event, a);
        } else if (is(zxdg_toplevel_decoration_v1::interface)) {
            w.bare = a[0].u == 1;
            // Without a geometry the compositor counts the surfaces of the bar by itself.
            if (w.bare) w.bar = std::max(0, w.bar);
            tell(w, BAR, w.bare, w.can);
        } else if (is(xdg_popup::interface)) {
            if (event == xdg_popup::event::configure) {
                w.asked[0] = a[2].i;
                w.asked[1] = a[3].i;
            } else if (event == xdg_popup::event::popup_done) {
                dismiss([&](const Window& other) { return &other == &w || is_over(other, w); });
            }
        } else if (is(xdg_surface::interface)) {
            {
                // A frame thread can commit between the new size and the answer. While the last answer says maximized, each commit must have exactly that size, or the
                // compositor ends the connection (`invalid_surface_state`). So the size comes first on the way to maximized, and the answer first on the way out of it.
                // shortcut: from one maximized size to another both ways are wrong. The lock keeps `Blank::ask_alone` out, but not the driver.
                std::lock_guard guard(w.lock);
                const auto answer = [&] { ask(w.role, xdg_surface::request::ack_configure, a[0].u); };
                if (w.state != 1) answer();
                set_units(w);
                if (w.state == 1) answer();
                // From here on the size stays when the compositor names none. The one of a maximized window does not count.
                w.given |= !w.state && (w.asked[0] > 0 || w.asked[1] > 0);
            }
            resized(w);
        } else if (is(wp_fractional_scale_v1::interface)) {
            if (a[0].u > 0 && std::exchange(w.scale, a[0].u) != a[0].u) {
                tell(w, SCALE, w.scale, 0);
                if (w.units[0]) set_units(w), resized(w);
            }
        } else if (is(zwp_locked_pointer_v1::interface)) {
            if (event == zwp_locked_pointer_v1::event::locked) {
                w.holds = true;
                cursor(c);
                tell(w, LOCK, 1, 0);
            } else {
                unlock(w);
            }
        }
    } catch (...) {
    }
    return 0;
}

// ---------- the thread ----------

std::mutex posts_lock;
std::vector<std::function<void()>>& posts = *new std::vector<std::function<void()>>;
/// The window thread sleeps on it. -1 before the first post.
int wake = -1;

/// Waits for events until `until` or a post, and handles them. False when the connection ended.
bool turn(Connection& c, int posted, std::optional<Clock::time_point> until) {
    while (wl_display_prepare_read(c.display) != 0)
        if (wl_display_dispatch_pending(c.display) < 0) return false;
    // When the compositor closed the socket, the error comes with the next reading, together with the last words of the compositor.
    const bool full = wl_display_flush(c.display) < 0 && errno == EAGAIN;
    // A request that failed inside the library ends the connection too. The socket stays open then, so nothing would wake `poll`.
    if (wl_display_get_error(c.display) != 0) {
        wl_display_cancel_read(c.display);
        return false;
    }
    const int ms = until ? static_cast<int>(std::max<int64_t>(0, std::chrono::ceil<std::chrono::milliseconds>(*until - Clock::now()).count())) : -1;
    pollfd fds[2]{{wl_display_get_fd(c.display), static_cast<short>(full ? POLLIN | POLLOUT : POLLIN), 0}, {posted, POLLIN, 0}};
    if (poll(fds, 2, ms) > 0 && (fds[0].revents & ~POLLOUT)) {
        if (wl_display_read_events(c.display) < 0) return false;
    } else {
        wl_display_cancel_read(c.display);
    }
    return wl_display_dispatch_pending(c.display) >= 0;
}

/// Starts a connection. Returns null, or why there is none.
const char* connect() {
    if (const char* missing = load()) return missing;
    auto made = std::make_shared<Connection>();
    Connection& c = *made;
    c.display = wl_display_connect(nullptr);
    if (!c.display) return "there is no Wayland compositor (WAYLAND_DISPLAY and XDG_RUNTIME_DIR name its socket)";
    c.context = xkb_context_new(0);
    if (!c.context) return "libxkbcommon does not start";
    const char* locale = nullptr;
    for (const char* n : {"LC_ALL", "LC_CTYPE", "LANG"})
        if (!locale || !*locale) locale = std::getenv(n);
    // Null when the locale has no dead keys.
    if (void* table = xkb_compose_table_new_from_locale(c.context, locale && *locale ? locale : "C", 0)) {
        c.compose = xkb_compose_state_new(table, 0);
        xkb_compose_table_unref(table);
    }
    c.registry = make(nullptr, c.display, wl_display::request::get_registry, wl_registry::interface, NEW);
    c.ready = make(nullptr, c.display, wl_display::request::sync, wl_callback::interface, NEW);
    live = std::move(made);
    return nullptr;
}

/// Makes the popup of a window that has its `xdg_surface`.
void begin_popup(Window& w) {
    Connection& c = *w.connection;
    const Window& p = *w.parent;
    const auto units = [&](int64_t real) { return std::lround(static_cast<double>(real) * 120 / p.scale); };
    // The compositor ends the connection when a popup is not over the topmost one.
    dismiss([&](const Window& other) { return &other != &p && !is_over(p, other); });
    Proxy* rules = make(nullptr, c.base, xdg_wm_base::request::create_positioner, xdg_positioner::interface, NEW);
    using R = xdg_positioner::request;
    ask(rules, R::set_size, std::max(1, static_cast<int32_t>(units(w.wanted[0]))), std::max(1, static_cast<int32_t>(units(w.wanted[1]))));
    // The rectangle must be inside of the parent, and not empty.
    int32_t from[2], size[2];
    for (int i = 0; i < 2; i++) {
        const int64_t all_of_it = std::max(1, p.units[i]);
        from[i] = static_cast<int32_t>(std::clamp<int64_t>(units(w.at[i]), 0, all_of_it - 1));
        size[i] = static_cast<int32_t>(std::clamp<int64_t>(units(w.at[i + 2]), 1, all_of_it - from[i]));
    }
    ask(rules, R::set_anchor_rect, from[0], from[1] + bar(p), size[0], size[1]);
    // For each side: the corner of the rectangle, the direction from there, and what the compositor can do without enough space (slide 1 and 2, turn 4 and 8).
    constexpr uint32_t sides[4][3]{{6, 8, 11}, {5, 7, 11}, {7, 8, 7}, {5, 6, 7}};
    ask(rules, R::set_anchor, sides[w.side][0]);
    ask(rules, R::set_gravity, sides[w.side][1]);
    ask(rules, R::set_constraint_adjustment, sides[w.side][2]);
    w.popup = make(&w, w.role, xdg_surface::request::get_popup, xdg_popup::interface, NEW, p.role, rules);
    end(rules, R::destroy);
    // A popup over one that has not all input must not ask for it.
    w.grabs = c.seat && c.serial && (!p.is_popup || p.grabs);
    if (w.grabs) ask(w.popup, xdg_popup::request::grab, c.seat, c.serial);
}
/// Makes the window. Returns null, or why there is none.
const char* begin(Window& w) {
    Connection& c = *w.connection;
    if (!c.compositor) return "the compositor has no wl_compositor";
    if (!c.base) return "the compositor has no xdg_wm_base";
    if (w.is_popup && !(w.parent && w.parent->role)) return "the window under the popup is closed";
    w.surface = make(&w, c.compositor, wl_compositor::request::create_surface, wl_surface::interface, NEW);
    // Null after the end of the connection. The thread sees that end next.
    if (!w.surface) return nullptr;
    // With it, an image of the old size fills a new size, and a full screen needs the exact size.
    if (c.viewporter) w.viewport = make(&w, c.viewporter, wp_viewporter::request::get_viewport, wp_viewport::interface, NEW, w.surface);
    // shortcut: without both the scale is 1, and the compositor stretches the window.
    if (w.viewport && c.scales) {
        w.fraction = make(&w, c.scales, wp_fractional_scale_manager_v1::request::get_fractional_scale, wp_fractional_scale_v1::interface, NEW, w.surface);
    }
    w.role = make(&w, c.base, xdg_wm_base::request::get_xdg_surface, xdg_surface::interface, NEW, w.surface);
    if (w.is_popup) {
        begin_popup(w);
    } else {
        w.toplevel = make(&w, w.role, xdg_surface::request::get_toplevel, xdg_toplevel::interface, NEW);
        if (w.parent && w.parent->toplevel) ask(w.toplevel, xdg_toplevel::request::set_parent, w.parent->toplevel);
        ask(w.toplevel, xdg_toplevel::request::set_title, w.title.c_str());
        ask(w.toplevel, xdg_toplevel::request::set_app_id, "vole");
        // Without this protocol Elixir draws the title bar.
        w.bare = c.decorations ? 0 : 2;
        if (w.bare) w.bar = 0;
        if (c.decorations) {
            w.decoration = make(&w, c.decorations, zxdg_decoration_manager_v1::request::get_toplevel_decoration, zxdg_toplevel_decoration_v1::interface, NEW, w.toplevel);
            // 2: the compositor draws them.
            ask(w.decoration, zxdg_toplevel_decoration_v1::request::set_mode, 2u);
        }
    }
    ask(w.surface, wl_surface::request::commit);
    return nullptr;
}

void refuse(const std::shared_ptr<Window>& w, const char* why) {
    w->answer->give({0, 0, why});
    close_window(w);
}
/// Takes a new window one step further, until it has a size.
void go_on(const std::shared_ptr<Window>& w) {
    if (!w->surface && !w->connection->ready)
        if (const char* error = begin(*w)) return refuse(w, error);
    // The end can come together with the first size.
    if (w->surface && !w->role) {
        refuse(w, w->is_popup ? "the compositor closed the popup at once" : "the compositor closed the window at once");
    } else if (w->size != 0) {
        w->open = true;
        {
            std::lock_guard guard(windows_lock);
            windows[name(*w)] = w;
        }
        // What the compositor said before now.
        if (w->scale != 120) tell(*w, SCALE, w->scale, 0);
        if (w->state) tell(*w, STATE, w->state, 0);
        if (w->bare) tell(*w, BAR, w->bare, w->can);
        if (!w->answer->give({name(*w), reinterpret_cast<uint64_t>(w->connection->display), {}})) close_window(w);
    } else if (Clock::now() >= w->limit) {
        refuse(w, "the Wayland compositor gave no answer in 10 s");
    }
}
/// The connection ended. The windows keep it until Elixir closes them, because Vulkan can still use it. A new window gets a new one.
void lost() {
    const std::shared_ptr<Connection> c = std::move(live);
    const void* interface = nullptr;
    uint32_t id = 0;
    const int error = wl_display_get_error(c->display);
    const uint32_t code = error == EPROTO ? wl_display_get_protocol_error(c->display, &interface, &id) : 0;
    c->fingers.clear();
    c->key = 0;
    for (const auto windows_now = all; const auto& w : windows_now) {
        if (w->connection != c) continue;
        if (!w->open) {
            refuse(w, "the Wayland compositor ended the connection");
            continue;
        }
        w->size = 0;
        answered(*w);
        if (w->mouse) unlock(*w);
        tell(*w, GONE, static_cast<uint64_t>(error), code);
    }
}

/// One round of the window thread.
void step(int posted) {
    if (live) {
        std::optional<Clock::time_point> until;
        const auto by = [&](Clock::time_point t) { until = until ? std::min(*until, t) : t; };
        if (live->key) by(live->next_repeat);
        for (const auto& w : all) {
            if (w->connection != live) continue;
            if (w->mouse && !w->holds) by(w->give_up);
            if (!w->open) by(w->limit);
        }
        const bool alive = turn(*live, posted, until);
        const auto now = Clock::now();
        if (!alive) {
            lost();
        } else if (live->key && now >= live->next_repeat) {
            tell_key(*live, live->key, 2);
            character(*live, live->letter);
            // A late thread does not send all that it missed.
            live->next_repeat = std::max(live->next_repeat + 1'000'000us / live->rate, now);
        }
        // The compositor gave no lock, for example because the pointer is somewhere else.
        for (const auto& w : all)
            if (w->connection == live && w->mouse && !w->holds && now >= w->give_up) unlock(*w);
    } else {
        pollfd one{posted, POLLIN, 0};
        poll(&one, 1, -1);
    }

    uint64_t count;
    std::vector<std::function<void()>> now;
    if (read(posted, &count, sizeof count) > 0) {
        std::lock_guard guard(posts_lock);
        now.swap(posts);
    }
    for (const auto& f : now) {
        try {
            f();
        } catch (...) {
        }
    }
    for (const auto windows_now = all; const auto& w : windows_now)
        if (!w->open && w->connection) go_on(w);
    if (live && std::ranges::none_of(all, [](const auto& w) { return w->connection == live; })) live.reset();
}

/// Gives the window thread a function to run. It does not wait. False when the system gives no thread.
bool post(std::function<void()> f) {
    std::lock_guard guard(posts_lock);
    if (wake < 0) {
        const int made = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
        if (made < 0) return false;
        const bool started = start(L"window", [made] {
            for (;;) {
                try {
                    step(made);
                } catch (...) {
                }
            }
        });
        if (!started) {
            close(made);
            return false;
        }
        wake = made;
    }
    posts.push_back(std::move(f));
    const uint64_t one = 1;
    return write(wake, &one, sizeof one) == sizeof one;
}
/// Runs `make` on the window thread and waits for its end, so it can use all that the caller has. When the thread does not begin in 2 s, it never runs.
template <class F> void on_thread(F make) {
    struct Job {
        std::mutex lock;
        std::condition_variable ended;
        bool done = false, left = false;
    };
    const auto job = std::make_shared<Job>();
    const bool posted = post([job, &make] {
        // `make` never waits for the compositor. The caller needs this lock to leave, also after its 2 s.
        std::lock_guard guard(job->lock);
        if (job->left) return;
        try {
            make();
        } catch (...) {
        }
        job->done = true;
        job->ended.notify_all();
    });
    std::unique_lock guard(job->lock);
    if (posted) job->ended.wait_for(guard, 2s, [&] { return job->done; });
    job->left = true;
}

/// Opens a window that has its kind. `parent` is 0 for a window of its own. The answer is `{surface, display}` or `{0, why}`.
Term open(Env env, std::shared_ptr<Window> w, Term pid, Bytes title, int64_t width, int64_t height, uint64_t parent) {
    w->to = nif::pid(env, pid);
    w->title.assign(title.begin(), title.end());
    w->wanted[0] = static_cast<int>(std::clamp<int64_t>(width, 1, 16384));
    w->wanted[1] = static_cast<int>(std::clamp<int64_t>(height, 1, 16384));
    // A longer message would end the connection. The title ends at a whole character.
    if (w->title.size() > 4000) {
        size_t n = 4000;
        while (n > 0 && (w->title[n] & 0xC0) == 0x80) n--;
        w->title.resize(n);
    }
    w->answer = std::make_shared<Answer<Opened>>();
    const bool posted = post([w, parent] {
        if (parent) {
            const auto p = living(parent);
            if (!p || !p->role) return void(w->answer->give({0, 0, "the parent of the window is closed"}));
            w->parent = p.get();
            w->scale = p->scale;
        }
        if (!live)
            if (const char* error = connect()) return void(w->answer->give({0, 0, error}));
        w->connection = live;
        w->display = live->display;
        w->limit = Clock::now() + 10s;
        all.push_back(w);
    });
    // The thread answers after 10 s at the latest. Only a compositor that takes no connection holds it longer.
    const std::optional<Opened> made = posted ? w->answer->wait(12s) : std::nullopt;
    if (made && made->surface) return nif::tuple(env, {nif::number(env, made->surface), nif::number(env, made->display)});
    const std::string_view why = made ? std::string_view(made->why) : posted ? "the Wayland compositor takes no connection" : "the system gave no thread";
    return nif::tuple(env, {nif::number(env, 0), nif::binary(env, why)});
}
} // namespace

std::pair<uint32_t, uint32_t> window_size(uint64_t window) {
    const auto w = find(window);
    const uint64_t s = w ? w->size.load() : 0;
    return {static_cast<uint32_t>(s >> 32), static_cast<uint32_t>(s)};
}

bool has_window(uint64_t window) { return find(window) != nullptr; }
bool post_to_window(uint64_t window, uint32_t message, uint64_t a, int64_t b) {
    return find(window) && post([=] {
        const auto w = std::ranges::find_if(all, [&](const auto& other) { return other->open && name(*other) == window; });
        if (w == all.end()) return;
        if (message == CLOSE) close_window(*w);
        else if (message == SIZE && (*w)->connection == live) want_size(**w, a, b);
        else if (message == UNITS && (*w)->connection == live) count_in_units(**w);
        else if (message == BAR && (*w)->connection == live) set_bar(**w, a, b == 1);
        else if (message == CURSOR && (*w)->connection == live) set_cursor(**w, a, b);
        // The fingers always come as touch, so there is nothing to change.
        else if (message != TOUCH && (*w)->connection == live) tell(**w, message, a, b);
    });
}
bool lock_mouse(uint64_t window, Kept block, const ErlNifPid& pid) {
    return find(window) && post([window, pid, block = std::shared_ptr<void>(std::move(block))] {
        if (const auto w = living(window)) lock(*w, block, pid);
    });
}

// ---------- calls of Elixir ----------

Term window_open(Env env, const Term* a) {
    // Wayland gives a program no say in its place and its focus.
    return open(env, std::make_shared<Window>(), a[0], nif::bytes(env, a[1]), nif::integer(env, a[4]), nif::integer(env, a[5]), 0);
}

Term window_child(Env env, const Term* a) {
    const uint64_t parent = nif::positive(env, a[1]);
    const bool popup = enif_is_identical(a[2], nif::atom(env, "popup"));
    if (!popup && !enif_is_identical(a[2], nif::atom(env, "child"))) throw Bad{};
    const Bytes b = nif::bytes(env, a[3]);
    if (b.size() < 28) throw Bad{};
    uint32_t n[7];
    std::memcpy(n, b.data(), sizeof n);
    if (n[6] > 3) throw Bad{};
    auto w = std::make_shared<Window>();
    w->is_popup = popup;
    for (int i = 0; i < 4; i++) w->at[i] = i < 2 ? static_cast<int64_t>(static_cast<int32_t>(n[2 + i])) : static_cast<int64_t>(n[2 + i]);
    w->side = n[6];
    return open(env, std::move(w), a[0], b.subspan(sizeof n), n[0], n[1], parent);
}

Term wayland(Env env, const Term* a) {
    const uint64_t window = nif::positive(env, a[0]), object = nif::positive(env, a[1]);
    const Bytes what = nif::bytes(env, a[2]);
    // A copy, because only this thread can read the terms of a call. A shared part of a term counts each time in a copy, so only small and flat terms go into it.
    const std::unique_ptr<ErlNifEnv, decltype(&enif_free_env)> copy(enif_alloc_env(), enif_free_env);
    const auto small = [&](Term t) {
        ErlNifBinary b;
        return enif_is_atom(env, t) || enif_is_number(env, t) || (enif_inspect_binary(env, t, &b) && b.size <= 4096);
    };
    std::vector<Term> values;
    Term first, rest = a[3];
    while (enif_get_list_cell(env, rest, &first, &rest)) {
        const Term* pair;
        int parts;
        // The list can be endless.
        if (values.size() == MOST || !(small(first) || (enif_get_tuple(env, first, &parts, &pair) && parts == 2 && small(pair[0]) && small(pair[1])))) throw Bad{};
        values.push_back(enif_make_copy(copy.get(), first));
    }
    ErlNifPid self;
    if (!enif_is_empty_list(env, rest) || !enif_self(env, &self)) throw Bad{};
    bool bad = false;
    Reply reply;
    if (find(window)) {
        on_thread([&] {
            try {
                reply = request(window, object, {reinterpret_cast<const char*>(what.data()), what.size()}, copy.get(), values, self);
            } catch (...) {
                bad = true;
            }
        });
    }
    if (bad) throw Bad{};
    if (!reply) return nif::atom(env, "gone");
    return *reply ? nif::tuple(env, {nif::atom(env, "ok"), nif::number(env, *reply)}) : nif::atom(env, "ok");
}

Term wayland_objects(Env env, const Term* a) {
    const uint64_t window = nif::positive(env, a[0]);
    std::optional<std::array<Own, 11>> objects;
    uint32_t serial = 0;
    int32_t height = 0;
    std::vector<Connection::Global> offers;
    if (find(window)) {
        on_thread([&] {
            const auto w = living(window);
            if (!w) return;
            serial = live->serial;
            height = std::max(0, w->bar);
            offers = live->globals;
            objects = own(*live, *w);
        });
    }
    if (!objects) return nif::atom(env, "gone");
    Term map = enif_make_new_map(env);
    const auto put = [&](const char* key, Term v) { enif_make_map_put(env, map, nif::atom(env, key), v, &map); };
    for (const Own& o : *objects) put(o.key, o.proxy ? nif::number(env, reinterpret_cast<uint64_t>(o.proxy)) : nif::atom(env, "nil"));
    put("serial", nif::number(env, serial));
    put("bar", nif::integer_term(env, height));
    std::vector<Term> globals;
    for (const auto& g : offers) globals.push_back(nif::tuple(env, {nif::number(env, g.number), nif::binary(env, g.name), nif::number(env, g.version)}));
    put("globals", enif_make_list_from_array(env, globals.data(), static_cast<unsigned>(globals.size())));
    return map;
}

// ---------- the frame clock ----------

void Blank::ask(uint64_t window) {
    const auto w = find(window);
    if (!w) return;
    std::lock_guard guard(w->lock);
    // The window can close in this moment. A hidden window gets no answer, and one open request is enough.
    if (w->surface && !w->waits) w->waits = make(w.get(), w->surface, wl_surface::request::frame, wl_callback::interface, NEW);
}
void Blank::ask_alone(uint64_t window) {
    const auto w = find(window);
    if (!w) return;
    std::lock_guard guard(w->lock);
    // The driver is at rest: an answer comes only after the commit of its last frame, and no request is open now.
    if (!w->surface || w->waits) return;
    w->waits = make(w.get(), w->surface, wl_surface::request::frame, wl_callback::interface, NEW);
    if (!w->waits) return;
    // Without a viewport the last image can have another size than the one that the window thread agreed to. Then only the next frame commits, and a still window has a slow beat.
    if (w->viewport) ::ask(w->surface, wl_surface::request::commit);
    // The connection lives as long as the surface.
    wl_display_flush(w->display);
}
bool Blank::wait(uint64_t window, const std::atomic<bool>* until) {
    const auto w = find(window);
    if (!w) {
        sleep_exactly(8ms);
        return true;
    }
    std::unique_lock guard(w->lock);
    w->changed.wait_for(guard, PATIENCE_FOR_REFRESH, [&] { return !w->waits || (until && *until); });
    return !(w->waits && until && *until);
}
void Blank::wake(uint64_t window) {
    const auto w = find(window);
    if (!w) return;
    // The lock, so the waiting thread does not look just before the change and sleep just after it.
    { std::lock_guard guard(w->lock); }
    w->changed.notify_all();
}
