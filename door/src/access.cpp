// The screen readers of Windows (UI Automation). Each window has a copy of its tree here (tree.h), and all questions get their answer from it. So a reader never waits for Elixir,
// and Elixir never waits for a reader. Windows asks on threads of its own, many at the same time, and the events go out on a thread of the door.
// All that comes from a reader is untrusted. No exception leaves a method, because Windows calls it.
#include "thread.h"
#include "tree.h"
#include "window.h"
#include <ole2.h>
#include <uiautomation.h>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <limits>
#include <mutex>
#include <random>
#include <set>
#include <shared_mutex>
#include <tuple>

namespace {
using reader::Found, reader::Node, reader::Role, reader::Unit;
using Way = reader::Tree::Way;

constexpr HRESULT NOT_ENABLED = static_cast<HRESULT>(UIA_E_ELEMENTNOTENABLED), GONE = static_cast<HRESULT>(UIA_E_ELEMENTNOTAVAILABLE), NOT_NOW = static_cast<HRESULT>(UIA_E_INVALIDOPERATION);
/// UIA_IsReadOnlyAttributeId, which not all headers have.
constexpr TEXTATTRIBUTEID READ_ONLY = 40015;
/// So many units of a new text for a field at most.
constexpr size_t LONGEST = 1 << 20;
/// What a method answers when something is wrong.
struct Failed {
    HRESULT why;
};

// ---- The library of Windows

/// It loads with the first question of a reader, and stays. An older Windows does not have all of it.
struct Library {
    decltype(&UiaReturnRawElementProvider) give;
    decltype(&UiaHostProviderFromHwnd) host;
    decltype(&UiaGetReservedNotSupportedValue) not_supported;
    BOOL(WINAPI* listening)();
    decltype(&UiaRaiseAutomationEvent) event;
    decltype(&UiaRaiseAutomationPropertyChangedEvent) changed;
    decltype(&UiaRaiseStructureChangedEvent) structure;
    /// Null before Windows 10 1709.
    decltype(&UiaRaiseNotificationEvent) notify;

    Library() {
        const HMODULE from = LoadLibraryExW(L"uiautomationcore.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        const auto find = [&](auto& to, const char* name) {
            to = from ? reinterpret_cast<std::remove_reference_t<decltype(to)>>(reinterpret_cast<void*>(GetProcAddress(from, name))) : nullptr;
            return to != nullptr;
        };
        const bool all[] = {find(give, "UiaReturnRawElementProvider"), find(host, "UiaHostProviderFromHwnd"), find(not_supported, "UiaGetReservedNotSupportedValue"), find(listening, "UiaClientsAreListening"),
                            find(event, "UiaRaiseAutomationEvent"), find(changed, "UiaRaiseAutomationPropertyChangedEvent"), find(structure, "UiaRaiseStructureChangedEvent")};
        find(notify, "UiaRaiseNotificationEvent");
        if (!std::ranges::all_of(all, [](bool b) { return b; })) give = nullptr;
    }
};
/// Null until a reader asked, and when Windows has no such library.
std::atomic<const Library*> loaded{nullptr};
const Library* load_library() {
    static const Library it;
    if (it.give) loaded = &it;
    return loaded;
}

// ---- What the door knows

/// Ends the hold on an object.
struct Let {
    template <class T> void operator()(T* p) const { p->Release(); }
};
template <class T> using Com = std::unique_ptr<T, Let>;

/// One window. The objects of a reader hold it and not the handle, so a new window with the same handle is another one.
struct Space {
    const HWND hwnd;
    std::shared_mutex lock{};
    /// The tree is empty before the first one of Elixir.
    reader::Tree tree{};
    bool closed = false;
    /// The object of the window itself, from the first question until the window closes. Windows keeps each one that it got for `WM_GETOBJECT`, also after the window is gone, so it always gets this one there.
    Com<IRawElementProviderSimple> root{};
    /// For tests: act as if the window has the keyboard.
    std::atomic<bool> pretend{false};
    explicit Space(HWND of) : hwnd(of) {}
};
using Held = std::shared_ptr<Space>;

// They are never destroyed, because threads of Windows can use them until the BEAM ends.
std::mutex& spaces_lock = *new std::mutex;
std::vector<Held>& spaces = *new std::vector<Held>;
/// Vole.Access, which hears what a reader asks for.
std::optional<ErlNifPid> listener;
/// A reader is there, and Vole.Access knows it.
std::atomic<bool> asked{false};
/// The time of the last question, of GetTickCount64.
std::atomic<uint64_t> last_question{0};
/// For tests: act as if no program listens to events.
std::atomic<bool> nobody_listens{false};
/// All objects that Windows, a reader or a `Space` holds. For tests.
std::atomic<int64_t> objects{0};
/// How many of them are ranges.
std::atomic<int64_t> ranges{0};

template <class F> void tell(F more) {
    std::optional<ErlNifPid> to;
    {
        std::lock_guard guard(spaces_lock);
        to = listener;
    }
    if (to) nif::send(*to, more);
}
void tell_asked() {
    tell([](Env e) { return nif::tuple(e, {nif::atom(e, "access"), nif::atom(e, "asked")}); });
}
/// Each question of a reader begins here.
void question() {
    last_question = GetTickCount64();
    if (!asked && !asked.exchange(true)) tell_asked();
}
Held space_of(HWND hwnd, bool make) {
    std::lock_guard guard(spaces_lock);
    const auto at = std::ranges::find(spaces, hwnd, [](const Held& s) { return s->hwnd; });
    if (at != spaces.end()) return *at;
    return make ? spaces.emplace_back(std::make_shared<Space>(hwnd)) : nullptr;
}
bool has_keyboard(const Space& space) {
    GUITHREADINFO info{sizeof info};
    return space.pretend || (GetGUIThreadInfo(GetWindowThreadProcessId(space.hwnd, nullptr), &info) && info.hwndFocus == space.hwnd);
}

// ---- Small parts of COM

BSTR bstr(const std::u16string& s) {
    const BSTR b = SysAllocStringLen(reinterpret_cast<const wchar_t*>(s.data()), static_cast<UINT>(s.size()));
    if (!b) throw std::bad_alloc();
    return b;
}
struct Variant {
    VARIANT it{};
    Variant() = default;
    explicit Variant(int v) { it.vt = VT_I4, it.lVal = v; }
    explicit Variant(bool v) { it.vt = VT_BOOL, it.boolVal = v ? VARIANT_TRUE : VARIANT_FALSE; }
    explicit Variant(double v) { it.vt = VT_R8, it.dblVal = v; }
    explicit Variant(const std::u16string& v) { it.bstrVal = bstr(v), it.vt = VT_BSTR; }
    explicit Variant(SAFEARRAY* numbers) { it.vt = VT_ARRAY | VT_R8, it.parray = numbers; }
    Variant(Variant&& other) noexcept : it(std::exchange(other.it, VARIANT{})) {}
    Variant& operator=(Variant&&) = delete;
    ~Variant() { VariantClear(&it); }
    VARIANT release() { return std::exchange(it, VARIANT{}); }
};
template <class T> SAFEARRAY* array_of(VARTYPE type, const std::vector<T>& all) {
    SAFEARRAY* const a = SafeArrayCreateVector(type, 0, static_cast<ULONG>(all.size()));
    if (!a) throw std::bad_alloc();
    for (LONG i = 0; i < static_cast<LONG>(all.size()); i++) {
        const void* item = &all[i];
        // Of an object, the array takes the pointer itself, and holds it.
        if constexpr (std::is_pointer_v<T>) item = all[i];
        if (SUCCEEDED(SafeArrayPutElement(a, &i, const_cast<void*>(item)))) continue;
        SafeArrayDestroy(a);
        throw std::bad_alloc();
    }
    return a;
}
/// Runs a method. `to` is where its answer goes, and it is empty when the method fails.
template <class T, class F> HRESULT answer(T* to, F make) noexcept {
    if (!to) return E_POINTER;
    *to = T{};
    try {
        question();
        *to = make();
        return S_OK;
    } catch (const Failed& f) {
        return f.why;
    } catch (const std::bad_alloc&) {
        return E_OUTOFMEMORY;
    } catch (...) {
        return E_FAIL;
    }
}
/// The same for a method without an answer.
template <class F> HRESULT order(F make) noexcept {
    int none;
    return answer(&none, [&] { return make(), 0; });
}
/// QueryInterface for the interfaces `As` of an object.
template <class... As, class T> HRESULT look_up(T* self, REFIID id, void** to) {
    if (!to) return E_POINTER;
    *to = nullptr;
    ((id == __uuidof(As) ? (*to = static_cast<As*>(self), true) : false) || ...);
    if (!*to) return E_NOINTERFACE;
    self->AddRef();
    return S_OK;
}

// ---- What a node is for Windows

/// Before the first tree, a window is a window without children.
const Found& nothing_yet = *new const Found(std::make_shared<const Node>());

/// The control type of a role. An item depends on what holds it.
int kind_of(const Node& n, const reader::Tree& tree) {
    switch (n.role) {
    case Role::window:
    case Role::dialog: return UIA_WindowControlTypeId;
    case Role::group: return UIA_GroupControlTypeId;
    case Role::text: return UIA_TextControlTypeId;
    case Role::button: return UIA_ButtonControlTypeId;
    case Role::check: return UIA_CheckBoxControlTypeId;
    case Role::radio: return UIA_RadioButtonControlTypeId;
    case Role::link: return UIA_HyperlinkControlTypeId;
    case Role::text_field: return UIA_EditControlTypeId;
    case Role::list: return UIA_ListControlTypeId;
    case Role::item: {
        const Found holder = tree.find(tree.holder(n.number));
        return holder && holder->role == Role::tree ? UIA_TreeItemControlTypeId : UIA_ListItemControlTypeId;
    }
    case Role::tree: return UIA_TreeControlTypeId;
    case Role::menu: return UIA_MenuControlTypeId;
    case Role::menu_item: return UIA_MenuItemControlTypeId;
    case Role::tab: return UIA_TabItemControlTypeId;
    case Role::slider: return UIA_SliderControlTypeId;
    case Role::progress: return UIA_ProgressBarControlTypeId;
    case Role::image: return UIA_ImageControlTypeId;
    case Role::table: return UIA_TableControlTypeId;
    case Role::row:
    case Role::cell: return UIA_DataItemControlTypeId;
    case Role::status: return UIA_StatusBarControlTypeId;
    }
    return UIA_GroupControlTypeId;
}
bool press_does_something(Role r) {
    switch (r) {
    case Role::button:
    case Role::check:
    case Role::radio:
    case Role::link:
    case Role::item:
    case Role::menu:
    case Role::menu_item:
    case Role::tab:
    case Role::row:
    case Role::cell: return true;
    default: return false;
    }
}
bool takes_keys(Role r) { return r == Role::text_field || r == Role::list || r == Role::tree || r == Role::slider || press_does_something(r); }
bool holds_selection(Role r) { return r == Role::list || r == Role::tree || r == Role::table; }
// Each way to press exists one time, so a reader does not say two of them.
bool toggles(const Node& n) { return n.has(reader::CHECKABLE) && n.role != Role::radio; }
bool selects(const Node& n) { return n.has(reader::SELECTABLE) || (n.role == Role::radio && n.has(reader::CHECKABLE)); }
bool is_selected(const Node& n) { return n.has(reader::SELECTABLE) ? n.has(reader::SELECTED) : n.has(reader::CHECKED); }
bool invokes(const Node& n) { return press_does_something(n.role) && !toggles(n) && !selects(n) && !n.has(reader::CAN_OPEN); }
ToggleState toggle_of(const Node& n) { return n.has(reader::MIXED) ? ToggleState_Indeterminate : n.has(reader::CHECKED) ? ToggleState_On : ToggleState_Off; }
ExpandCollapseState open_of(const Node& n) { return !n.has(reader::CAN_OPEN) ? ExpandCollapseState_LeafNode : n.has(reader::OPEN) ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed; }
/// Can a reader give it another text or value?
bool read_only(const Node& n) { return n.has(reader::DISABLED) || (n.role != Role::text_field && n.role != Role::slider); }

/// The states that an event can also tell. Only these need the value of before.
Variant state_of(const Node& n, PROPERTYID id, HWND hwnd) {
    switch (id) {
    // Without a name, Windows takes the title of the window.
    case UIA_NamePropertyId: return n.name.empty() ? Variant() : Variant(reader::utf16(n.name));
    case UIA_HelpTextPropertyId: return n.help.empty() ? Variant() : Variant(reader::utf16(n.help));
    case UIA_IsEnabledPropertyId: return Variant(!n.has(reader::DISABLED));
    case UIA_IsPasswordPropertyId: return Variant(n.has(reader::PASSWORD));
    case UIA_ToggleToggleStatePropertyId: return Variant(static_cast<int>(toggle_of(n)));
    case UIA_SelectionItemIsSelectedPropertyId: return Variant(is_selected(n));
    case UIA_ExpandCollapseExpandCollapseStatePropertyId: return Variant(static_cast<int>(open_of(n)));
    case UIA_RangeValueValuePropertyId: return Variant(n.now);
    // A person does not want to hear a whole book again.
    case UIA_ValueValuePropertyId: return n.text ? Variant(reader::utf16(n.text->bytes, 4096)) : Variant();
    case UIA_BoundingRectanglePropertyId: {
        POINT at{};
        ClientToScreen(hwnd, &at);
        return Variant(array_of<double>(VT_R8, {n.box.x + at.x, n.box.y + at.y, n.box.w, n.box.h}));
    }
    default: return Variant();
    }
}

// ---- The objects of a reader

/// Asks Elixir for something. The program does it or not, and a reader sees that in the next tree.
template <class F> void ask(uint64_t number, F what) {
    tell([&](Env e) { return nif::tuple(e, {nif::atom(e, "access"), nif::number(e, number), what(e)}); });
}
void ask(uint64_t number, const char* what) {
    ask(number, [&](Env e) { return nif::atom(e, what); });
}

/// A node of a window. `own` is its number, and 0 is the first node, whatever number that one has.
struct Place {
    Held space;
    uint64_t own;

    /// Runs with the tree and the number of the node, or fails when the window or the node is gone.
    template <class F> auto look(F f) const {
        std::shared_lock guard(space->lock);
        if (space->closed || (own && !space->tree.find(own))) throw Failed{GONE};
        return f(space->tree, own ? own : space->tree.root);
    }
    Found node() const {
        return look([](const reader::Tree& tree, uint64_t number) {
            const Found n = tree.find(number);
            return n ? n : nothing_yet;
        });
    }
    Found enabled() const {
        const Found n = node();
        if (n->has(reader::DISABLED)) throw Failed{NOT_ENABLED};
        return n;
    }
    /// The place of the inside of the window on the screen.
    POINT corner() const {
        POINT at{};
        if (!ClientToScreen(space->hwnd, &at)) throw Failed{GONE};
        return at;
    }
};

class Element;
IRawElementProviderSimple* simple(const Held& space, uint64_t own);

/// Counts the holds on an object, and ends it with the last one.
class Counted {
    std::atomic<ULONG> holds{1};

protected:
    Counted() { objects++; }
    virtual ~Counted() { objects--; }
    ULONG more() { return ++holds; }
    ULONG less() {
        const ULONG left = --holds;
        if (!left) delete this;
        return left;
    }

public:
    Counted(const Counted&) = delete;
    Counted& operator=(const Counted&) = delete;
};

/// The interface id with which a range knows another one of this door. Windows has no way to bring it to another program.
constexpr GUID OURS{0x5d0c6b0e, 0x6f0b, 0x4a5e, {0x9b, 0x1d, 0x2f, 0x64, 0x8e, 0x3a, 0x71, 0xc4}};

/// A range of a text. It holds two places in the text of the program, and clips them to the text of now.
class Span final : public ITextRangeProvider, Counted {
    const Place place;
    /// For `from` and `to`, because a reader can have many threads.
    mutable std::mutex lock{};
    int64_t from, to;

    struct Now {
        Found node;
        const reader::Text& text;
        reader::Range range;
    };
    /// Only with `lock`.
    Now now() const {
        Found n = place.node();
        if (!n->text) throw Failed{GONE};
        const reader::Text& t = *n->text;
        const size_t a = t.place(from), b = t.place(to);
        return {std::move(n), t, {a, std::max(a, b)}};
    }
    Now read() const {
        std::lock_guard guard(lock);
        return now();
    }
    void set(const Now& n, reader::Range r) { from = n.text.first + static_cast<int64_t>(r.from), to = n.text.first + static_cast<int64_t>(r.to); }
    static Unit unit_of(TextUnit unit) {
        switch (unit) {
        case TextUnit_Character: return Unit::letter;
        case TextUnit_Word: return Unit::word;
        case TextUnit_Line: return Unit::line;
        case TextUnit_Paragraph: return Unit::paragraph;
        case TextUnit_Format:
        case TextUnit_Page:
        case TextUnit_Document: return Unit::all;
        }
        throw Failed{E_INVALIDARG};
    }
    /// One end of a range that a reader gave, as a place in the text of the program. It must be a range of the same text.
    int64_t end_of(ITextRangeProvider* range, TextPatternRangeEndpoint which) const {
        void* it = nullptr;
        if (!range || FAILED(range->QueryInterface(OURS, &it)) || !it) throw Failed{E_INVALIDARG};
        const Com<Span> other(static_cast<Span*>(it));
        if (other->place.space != place.space || other->place.own != place.own) throw Failed{E_INVALIDARG};
        const Now n = other->read();
        return n.text.first + static_cast<int64_t>(start(which) ? n.range.from : n.range.to);
    }
    static bool start(TextPatternRangeEndpoint which) {
        if (which != TextPatternRangeEndpoint_Start && which != TextPatternRangeEndpoint_End) throw Failed{E_INVALIDARG};
        return which == TextPatternRangeEndpoint_Start;
    }

public:
    Span(Place of, int64_t a, int64_t b) : place(std::move(of)), from(a), to(b) { ranges++; }
    ~Span() override { ranges--; }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** it) override {
        if (id != OURS || !it) return look_up<IUnknown, ITextRangeProvider>(this, id, it);
        AddRef();
        *it = this;
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return more(); }
    ULONG STDMETHODCALLTYPE Release() override { return less(); }

    HRESULT STDMETHODCALLTYPE Clone(ITextRangeProvider** it) override {
        return answer(it, [&]() -> ITextRangeProvider* {
            std::lock_guard guard(lock);
            (void)now();
            return new Span(place, from, to);
        });
    }
    HRESULT STDMETHODCALLTYPE Compare(ITextRangeProvider* range, BOOL* same) override {
        return answer(same, [&]() -> BOOL {
            const Now n = read();
            const int64_t a = n.text.first + static_cast<int64_t>(n.range.from), b = n.text.first + static_cast<int64_t>(n.range.to);
            return a == end_of(range, TextPatternRangeEndpoint_Start) && b == end_of(range, TextPatternRangeEndpoint_End);
        });
    }
    HRESULT STDMETHODCALLTYPE CompareEndpoints(TextPatternRangeEndpoint mine, ITextRangeProvider* range, TextPatternRangeEndpoint its, int* difference) override {
        return answer(difference, [&] {
            const Now n = read();
            const int64_t a = n.text.first + static_cast<int64_t>(start(mine) ? n.range.from : n.range.to), b = end_of(range, its);
            return a < b ? -1 : a > b ? 1 : 0;
        });
    }
    HRESULT STDMETHODCALLTYPE ExpandToEnclosingUnit(TextUnit unit) override {
        return order([&] {
            std::lock_guard guard(lock);
            const Now n = now();
            set(n, reader::expand(n.text, n.range, unit_of(unit)));
        });
    }
    // Vole knows no attributes of a part of a text.
    HRESULT STDMETHODCALLTYPE FindAttribute(TEXTATTRIBUTEID, VARIANT, BOOL, ITextRangeProvider** it) override {
        return answer(it, [&]() -> ITextRangeProvider* { return (void)read(), nullptr; });
    }
    HRESULT STDMETHODCALLTYPE FindText(BSTR what, BOOL backward, BOOL any_case, ITextRangeProvider** it) override {
        return answer(it, [&]() -> ITextRangeProvider* {
            const Now n = read();
            const std::u16string in = reader::utf16(std::string_view(n.text.bytes).substr(n.range.from, n.range.to - n.range.from));
            const UINT size = SysStringLen(what);
            // Half a character is in no text.
            if (!size || size > in.size() || !reader::utf8({reinterpret_cast<const char16_t*>(what), size})) return nullptr;
            const int at = FindStringOrdinal(backward ? FIND_FROMEND : FIND_FROMSTART, reinterpret_cast<const wchar_t*>(in.data()), static_cast<int>(in.size()), what, static_cast<int>(size), any_case ? TRUE : FALSE);
            if (at < 0) return nullptr;
            const std::string_view rest = std::string_view(n.text.bytes).substr(n.range.from);
            const size_t a = reader::bytes_of(rest, at), b = a + reader::bytes_of(rest.substr(a), size);
            const int64_t base = n.text.first + static_cast<int64_t>(n.range.from);
            return new Span(place, base + static_cast<int64_t>(a), base + static_cast<int64_t>(b));
        });
    }
    HRESULT STDMETHODCALLTYPE GetAttributeValue(TEXTATTRIBUTEID id, VARIANT* value) override {
        return answer(value, [&] {
            const Now n = read();
            if (id == READ_ONLY) return Variant(read_only(*n.node)).release();
            VARIANT v{};
            const Library* const l = loaded;
            if (l && SUCCEEDED(l->not_supported(&v.punkVal))) v.vt = VT_UNKNOWN;
            return v;
        });
    }
    HRESULT STDMETHODCALLTYPE GetBoundingRectangles(SAFEARRAY** all) override {
        return answer(all, [&] {
            const Now n = read();
            std::vector<reader::Box> boxes;
            if (n.node->letters) boxes = reader::boxes(*n.node->letters, n.range);
            // Without the places of the letters, the place of the text is all that is known.
            if ((!n.node->letters || n.node->letters->empty()) && n.node->has(reader::BOX) && n.range.from < n.range.to) boxes.push_back(n.node->box);
            const POINT at = place.corner();
            std::vector<double> numbers;
            for (const reader::Box& b : boxes) numbers.insert(numbers.end(), {b.x + at.x, b.y + at.y, b.w, b.h});
            return array_of(VT_R8, numbers);
        });
    }
    HRESULT STDMETHODCALLTYPE GetEnclosingElement(IRawElementProviderSimple** it) override {
        return answer(it, [&] { return (void)read(), simple(place.space, place.own); });
    }
    HRESULT STDMETHODCALLTYPE GetText(int most, BSTR* text) override {
        return answer(text, [&] {
            if (most < -1) throw Failed{E_INVALIDARG};
            const Now n = read();
            return bstr(reader::utf16(std::string_view(n.text.bytes).substr(n.range.from, n.range.to - n.range.from), most < 0 ? SIZE_MAX : static_cast<size_t>(most)));
        });
    }
    HRESULT STDMETHODCALLTYPE Move(TextUnit unit, int count, int* moved) override {
        return answer(moved, [&] {
            std::lock_guard guard(lock);
            const Now n = now();
            int steps = 0;
            set(n, reader::move(n.text, n.range, unit_of(unit), count, steps));
            return steps;
        });
    }
    HRESULT STDMETHODCALLTYPE MoveEndpointByUnit(TextPatternRangeEndpoint which, TextUnit unit, int count, int* moved) override {
        return answer(moved, [&] {
            std::lock_guard guard(lock);
            const Now n = now();
            const bool first = start(which);
            int steps = 0;
            const size_t at = reader::step(n.text, first ? n.range.from : n.range.to, unit_of(unit), count, steps);
            set(n, reader::set_end(n.range, first, at));
            return steps;
        });
    }
    HRESULT STDMETHODCALLTYPE MoveEndpointByRange(TextPatternRangeEndpoint which, ITextRangeProvider* range, TextPatternRangeEndpoint its) override {
        return order([&] {
            // Before the lock, because it can be the same range.
            const int64_t at = end_of(range, its);
            std::lock_guard guard(lock);
            const Now n = now();
            set(n, reader::set_end(n.range, start(which), n.text.place(at)));
        });
    }
    HRESULT STDMETHODCALLTYPE Select() override {
        return order([&] {
            const Now n = read();
            if (!n.node->has(reader::SELECTION)) throw Failed{NOT_NOW};
            ask(n.node->number, [&](Env e) {
                const auto at = [&](size_t p) { return nif::integer_term(e, n.text.first + static_cast<int64_t>(p)); };
                return nif::tuple(e, {nif::atom(e, "select"), nif::tuple(e, {at(n.range.from), at(n.range.to)})});
            });
        });
    }
    // A text of Vole has one selection.
    HRESULT STDMETHODCALLTYPE AddToSelection() override {
        const HRESULT there = order([&] { (void)read(); });
        return FAILED(there) ? there : NOT_NOW;
    }
    HRESULT STDMETHODCALLTYPE RemoveFromSelection() override { return AddToSelection(); }
    // shortcut: the program hears only which text a reader wants to see, and not the place in it.
    HRESULT STDMETHODCALLTYPE ScrollIntoView(BOOL) override {
        return order([&] { ask(read().node->number, "show"); });
    }
    HRESULT STDMETHODCALLTYPE GetChildren(SAFEARRAY** all) override {
        return answer(all, [&] { return (void)read(), array_of<IUnknown*>(VT_UNKNOWN, {}); });
    }
};

/// A node of a tree. It has all interfaces in one object, and `GetPatternProvider` says which of them count now.
class Element final : public IRawElementProviderSimple,
                      public IRawElementProviderFragment,
                      public IRawElementProviderFragmentRoot,
                      public IInvokeProvider,
                      public IToggleProvider,
                      public IValueProvider,
                      public IRangeValueProvider,
                      public IExpandCollapseProvider,
                      public ISelectionProvider,
                      public ISelectionItemProvider,
                      public IScrollItemProvider,
                      public ITextProvider,
                      Counted {
    const Place place;

    IRawElementProviderFragment* fragment(uint64_t number) const { return number ? new Element(place.space, number) : nullptr; }
    ITextRangeProvider* span(int64_t a, int64_t b) const { return new Span(place, std::min(a, b), std::max(a, b)); }
    Found with_text() const {
        Found n = place.node();
        if (!n->text) throw Failed{NOT_NOW};
        return n;
    }
    /// A press, when the state is not the one that a reader wants.
    HRESULT press(bool (*needed)(const Node&)) const {
        return order([&] {
            const Found n = place.enabled();
            if (needed(*n)) ask(n->number, "press");
        });
    }

public:
    Element(Held space, uint64_t own) : place{std::move(space), own} {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** it) override {
        if (id == __uuidof(IUnknown)) return look_up<IRawElementProviderSimple>(this, __uuidof(IRawElementProviderSimple), it);
        if (id == __uuidof(IRawElementProviderFragmentRoot) && place.own) return it ? *it = nullptr, E_NOINTERFACE : E_POINTER;
        return look_up<IRawElementProviderSimple, IRawElementProviderFragment, IRawElementProviderFragmentRoot, IInvokeProvider, IToggleProvider, IValueProvider, IRangeValueProvider, IExpandCollapseProvider,
                       ISelectionProvider, ISelectionItemProvider, IScrollItemProvider, ITextProvider>(this, id, it);
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return more(); }
    ULONG STDMETHODCALLTYPE Release() override { return less(); }

    // -- IRawElementProviderSimple
    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions* options) override {
        // Without UseComThreading, a question comes on a thread of Windows and not on the window thread.
        return answer(options, [] { return ProviderOptions_ServerSideProvider; });
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID id, IUnknown** it) override {
        return answer(it, [&]() -> IUnknown* {
            const Found found = place.node();
            const Node& n = *found;
            const auto when = [&](bool there, IUnknown* p) { return there ? AddRef(), p : nullptr; };
            switch (id) {
            case UIA_InvokePatternId: return when(invokes(n), static_cast<IInvokeProvider*>(this));
            case UIA_TogglePatternId: return when(toggles(n), static_cast<IToggleProvider*>(this));
            case UIA_ValuePatternId: return when(n.text && n.role == Role::text_field, static_cast<IValueProvider*>(this));
            case UIA_RangeValuePatternId: return when(n.has(reader::VALUE), static_cast<IRangeValueProvider*>(this));
            case UIA_ExpandCollapsePatternId: return when(n.has(reader::CAN_OPEN), static_cast<IExpandCollapseProvider*>(this));
            case UIA_SelectionPatternId: return when(holds_selection(n.role), static_cast<ISelectionProvider*>(this));
            case UIA_SelectionItemPatternId: return when(selects(n), static_cast<ISelectionItemProvider*>(this));
            case UIA_ScrollItemPatternId: return when(place.own != 0, static_cast<IScrollItemProvider*>(this));
            case UIA_TextPatternId: return when(n.text != nullptr, static_cast<ITextProvider*>(this));
            default: return nullptr;
            }
        });
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID id, VARIANT* value) override {
        return answer(value, [&] {
            const Found found = place.node();
            const Node& n = *found;
            switch (id) {
            case UIA_NamePropertyId:
            case UIA_HelpTextPropertyId:
            case UIA_IsEnabledPropertyId:
            case UIA_IsPasswordPropertyId: return state_of(n, id, place.space->hwnd).release();
            case UIA_ControlTypePropertyId: return Variant(place.look([&](const reader::Tree& tree, uint64_t) { return kind_of(n, tree); })).release();
            case UIA_IsKeyboardFocusablePropertyId:
            case UIA_HasKeyboardFocusPropertyId: {
                const bool focus = n.number && place.look([&](const reader::Tree& tree, uint64_t) { return tree.focus == n.number; });
                return Variant(id == UIA_HasKeyboardFocusPropertyId ? focus && has_keyboard(*place.space) : focus || takes_keys(n.role) || !place.own).release();
            }
            case UIA_IsOffscreenPropertyId: return place.own ? Variant(!n.has(reader::BOX)).release() : VARIANT{};
            case UIA_LiveSettingPropertyId: return n.has(reader::LIVE) ? Variant(static_cast<int>(Polite)).release() : VARIANT{};
            case UIA_IsDialogPropertyId: return n.role == Role::dialog ? Variant(true).release() : VARIANT{};
            // Windows looks for it somewhere else, or takes its own.
            default: return VARIANT{};
            }
        });
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple** it) override {
        return answer(it, [&]() -> IRawElementProviderSimple* {
            (void)place.node();
            const Library* const l = loaded;
            IRawElementProviderSimple* host = nullptr;
            if (!place.own && l && FAILED(l->host(place.space->hwnd, &host))) throw Failed{GONE};
            return host;
        });
    }

    // -- IRawElementProviderFragment
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment** it) override {
        return answer(it, [&]() -> IRawElementProviderFragment* {
            // `static`, because Visual C++ 2022 does not let the lambda below read it without that.
            static constexpr Way ways[] = {Way::parent, Way::next, Way::before, Way::first, Way::last};
            if (direction < NavigateDirection_Parent || direction > NavigateDirection_LastChild) throw Failed{E_INVALIDARG};
            const auto [there, root] = place.look([&](const reader::Tree& tree, uint64_t number) { return std::pair{tree.go(number, ways[direction]), tree.root}; });
            return there && there == root ? new Element(place.space, 0) : fragment(there);
        });
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY** id) override {
        return answer(id, [&]() -> SAFEARRAY* {
            (void)place.node();
            // The one of the window comes from Windows.
            if (!place.own) return nullptr;
            return array_of<int>(VT_I4, {UiaAppendRuntimeId, static_cast<int>(place.own), static_cast<int>(place.own >> 32)});
        });
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect* r) override {
        return answer(r, [&] {
            const Found n = place.node();
            RECT all;
            if (!place.own) {
                if (!GetWindowRect(place.space->hwnd, &all)) throw Failed{GONE};
                return UiaRect{static_cast<double>(all.left), static_cast<double>(all.top), static_cast<double>(all.right - all.left), static_cast<double>(all.bottom - all.top)};
            }
            if (!n->has(reader::BOX)) return UiaRect{};
            const POINT at = place.corner();
            return UiaRect{n->box.x + at.x, n->box.y + at.y, n->box.w, n->box.h};
        });
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY** all) override {
        return answer(all, [&]() -> SAFEARRAY* { return nullptr; });
    }
    HRESULT STDMETHODCALLTYPE SetFocus() override {
        return order([&] {
            const Found n = place.enabled();
            if (place.own) ask(n->number, "focus");
        });
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot** it) override {
        return answer(it, [&]() -> IRawElementProviderFragmentRoot* { return (void)place.node(), new Element(place.space, 0); });
    }

    // -- IRawElementProviderFragmentRoot
    HRESULT STDMETHODCALLTYPE ElementProviderFromPoint(double x, double y, IRawElementProviderFragment** it) override {
        return answer(it, [&]() -> IRawElementProviderFragment* {
            const POINT at = place.corner();
            const uint64_t there = place.look([&](const reader::Tree& tree, uint64_t root) { return std::isfinite(x) && std::isfinite(y) ? tree.at(x - at.x, y - at.y) : root; });
            return there == place.node()->number ? nullptr : fragment(there);
        });
    }
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment** it) override {
        return answer(it, [&]() -> IRawElementProviderFragment* {
            const uint64_t focus = place.look([](const reader::Tree& tree, uint64_t root) { return tree.focus != root && tree.find(tree.focus) ? tree.focus : 0; });
            return fragment(focus);
        });
    }

    // -- What a reader does with a node
    HRESULT STDMETHODCALLTYPE Invoke() override {
        return press([](const Node&) { return true; });
    }
    HRESULT STDMETHODCALLTYPE Toggle() override {
        return press([](const Node&) { return true; });
    }
    HRESULT STDMETHODCALLTYPE get_ToggleState(ToggleState* state) override {
        return answer(state, [&] { return toggle_of(*place.node()); });
    }
    HRESULT STDMETHODCALLTYPE Expand() override {
        return press([](const Node& n) { return n.has(reader::CAN_OPEN) && !n.has(reader::OPEN); });
    }
    HRESULT STDMETHODCALLTYPE Collapse() override {
        return press([](const Node& n) { return n.has(reader::OPEN); });
    }
    HRESULT STDMETHODCALLTYPE get_ExpandCollapseState(ExpandCollapseState* state) override {
        return answer(state, [&] { return open_of(*place.node()); });
    }
    HRESULT STDMETHODCALLTYPE Select() override {
        return press([](const Node& n) { return !is_selected(n); });
    }
    HRESULT STDMETHODCALLTYPE AddToSelection() override { return Select(); }
    // A program has no event for "not selected any more".
    HRESULT STDMETHODCALLTYPE RemoveFromSelection() override {
        return press([](const Node& n) { return is_selected(n) ? throw Failed{NOT_NOW} : false; });
    }
    HRESULT STDMETHODCALLTYPE get_IsSelected(BOOL* it) override {
        return answer(it, [&]() -> BOOL { return is_selected(*place.node()); });
    }
    HRESULT STDMETHODCALLTYPE get_SelectionContainer(IRawElementProviderSimple** it) override {
        return answer(it, [&]() -> IRawElementProviderSimple* {
            const uint64_t holder = place.look([](const reader::Tree& tree, uint64_t number) { return tree.holder(number); });
            return holder ? new Element(place.space, holder) : nullptr;
        });
    }
    // shortcut: a list says this only while more than one is selected. A program needs an option for it if a reader must know it before.
    HRESULT STDMETHODCALLTYPE get_CanSelectMultiple(BOOL* it) override {
        return answer(it, [&]() -> BOOL {
            return place.look([](const reader::Tree& tree, uint64_t number) { return tree.selected(number).size() > 1; });
        });
    }
    HRESULT STDMETHODCALLTYPE get_IsSelectionRequired(BOOL* it) override {
        return answer(it, [&]() -> BOOL { return (void)place.node(), FALSE; });
    }
    HRESULT STDMETHODCALLTYPE ScrollIntoView() override {
        return order([&] { ask(place.node()->number, "show"); });
    }

    // -- IValueProvider and IRangeValueProvider
    HRESULT STDMETHODCALLTYPE SetValue(LPCWSTR text) override {
        return order([&] {
            const Found n = place.enabled();
            if (n->role != Role::text_field) throw Failed{NOT_NOW};
            const size_t size = text ? wcsnlen(text, LONGEST + 1) : LONGEST + 1;
            const std::optional<std::string> bytes = size > LONGEST ? std::nullopt : reader::utf8({reinterpret_cast<const char16_t*>(text), size});
            if (!bytes) throw Failed{E_INVALIDARG};
            ask(n->number, [&](Env e) { return nif::tuple(e, {nif::atom(e, "text"), nif::binary(e, *bytes)}); });
        });
    }
    HRESULT STDMETHODCALLTYPE get_Value(BSTR* text) override {
        return answer(text, [&] { return bstr(reader::utf16(with_text()->text->bytes)); });
    }
    HRESULT STDMETHODCALLTYPE get_IsReadOnly(BOOL* it) override {
        return answer(it, [&]() -> BOOL { return read_only(*place.node()); });
    }
    HRESULT STDMETHODCALLTYPE SetValue(double value) override {
        return order([&] {
            const Found n = place.enabled();
            if (!n->has(reader::VALUE) || read_only(*n)) throw Failed{NOT_NOW};
            if (!std::isfinite(value) || value < n->least || value > n->most) throw Failed{E_INVALIDARG};
            ask(n->number, [&](Env e) { return nif::tuple(e, {nif::atom(e, "value"), enif_make_double(e, value)}); });
        });
    }
    HRESULT STDMETHODCALLTYPE get_Value(double* value) override {
        return answer(value, [&] { return place.node()->now; });
    }
    HRESULT STDMETHODCALLTYPE get_Maximum(double* value) override {
        return answer(value, [&] { return place.node()->most; });
    }
    HRESULT STDMETHODCALLTYPE get_Minimum(double* value) override {
        return answer(value, [&] { return place.node()->least; });
    }
    // The program does not say it.
    HRESULT STDMETHODCALLTYPE get_LargeChange(double* value) override {
        return answer(value, [&] { return (void)place.node(), std::numeric_limits<double>::quiet_NaN(); });
    }
    HRESULT STDMETHODCALLTYPE get_SmallChange(double* value) override { return get_LargeChange(value); }

    // -- ITextProvider
    /// It is the same method for ISelectionProvider. A list has no text, so the node says which one it is.
    HRESULT STDMETHODCALLTYPE GetSelection(SAFEARRAY** all) override {
        return answer(all, [&]() -> SAFEARRAY* {
            const Found n = place.node();
            if (n->text) {
                if (!n->has(reader::SELECTION)) return nullptr;
                const Com<ITextRangeProvider> one(span(n->from, n->to));
                return array_of<IUnknown*>(VT_UNKNOWN, {one.get()});
            }
            std::vector<Com<IRawElementProviderSimple>> items;
            for (const uint64_t number : place.look([](const reader::Tree& tree, uint64_t of) { return tree.selected(of); })) items.emplace_back(new Element(place.space, number));
            std::vector<IUnknown*> plain;
            for (const auto& i : items) plain.push_back(i.get());
            return array_of(VT_UNKNOWN, plain);
        });
    }
    HRESULT STDMETHODCALLTYPE GetVisibleRanges(SAFEARRAY** all) override {
        return answer(all, [&] {
            const Found n = with_text();
            const reader::Text& t = *n->text;
            size_t a = 0, b = n->has(reader::BOX) ? t.size() : 0;
            if (n->letters && !n->letters->empty()) {
                a = std::ranges::min_element(*n->letters, {}, &reader::Letter::from)->from;
                b = std::ranges::max_element(*n->letters, {}, &reader::Letter::to)->to;
            }
            const Com<ITextRangeProvider> one(span(t.first + static_cast<int64_t>(a), t.first + static_cast<int64_t>(b)));
            return array_of<IUnknown*>(VT_UNKNOWN, {one.get()});
        });
    }
    // Nothing stands inside of a text.
    HRESULT STDMETHODCALLTYPE RangeFromChild(IRawElementProviderSimple*, ITextRangeProvider** it) override {
        const HRESULT there = answer(it, [&]() -> ITextRangeProvider* { return (void)with_text(), nullptr; });
        return FAILED(there) ? there : E_INVALIDARG;
    }
    HRESULT STDMETHODCALLTYPE RangeFromPoint(UiaPoint p, ITextRangeProvider** it) override {
        return answer(it, [&] {
            const Found n = with_text();
            const POINT at = place.corner();
            const int64_t there = n->text->first + static_cast<int64_t>(n->letters && std::isfinite(p.x) && std::isfinite(p.y) ? reader::nearest(*n->letters, p.x - at.x, p.y - at.y) : 0);
            return span(there, there);
        });
    }
    HRESULT STDMETHODCALLTYPE get_DocumentRange(ITextRangeProvider** it) override {
        return answer(it, [&] {
            const Found n = with_text();
            return span(n->text->first, n->text->first + static_cast<int64_t>(n->text->size()));
        });
    }
    HRESULT STDMETHODCALLTYPE get_SupportedTextSelection(SupportedTextSelection* it) override {
        return answer(it, [&] { return with_text()->has(reader::SELECTION) ? SupportedTextSelection_Single : SupportedTextSelection_None; });
    }
};
IRawElementProviderSimple* simple(const Held& space, uint64_t own) { return new Element(space, own); }

// ---- The events

/// The order of lib/vole/access/windows.ex, and `say`, which only the door uses.
enum class Tell : uint8_t { focus, children, name, help, enabled, checked, selected, open, value, text, selection, live, box, say };
constexpr uint8_t TELLS = 13;
/// So many wait at most for a slow reader.
constexpr size_t WAITING = 1000;

struct News {
    Held space;
    Tell what;
    uint64_t number;
    /// The node as the reader knows it.
    Found before{};
    std::u16string words{};
};
/// What waits. One event of a kind for a node is enough, with the oldest node of before.
struct Queue {
    std::mutex lock{};
    std::condition_variable more{};
    std::deque<News> all{};
    std::set<std::tuple<const Space*, Tell, uint64_t>> known{};
    bool started = false;

    // Only with `lock`.
    void add(News n) {
        if (n.what != Tell::say && !known.emplace(n.space.get(), n.what, n.number).second) return;
        all.push_back(std::move(n));
        if (all.size() <= WAITING) return;
        // The reader is too slow, or a large part of the tree is new. It reads the windows again.
        std::vector<Held> which;
        for (const News& old : all)
            if (std::ranges::find(which, old.space) == which.end()) which.push_back(old.space);
        std::erase_if(all, [](const News& old) { return old.what != Tell::say; });
        if (all.size() > WAITING / 2) all.erase(all.begin(), all.end() - WAITING / 2);
        known.clear();
        for (const Held& space : which)
            for (const Tell what : {Tell::children, Tell::focus}) {
                known.emplace(space.get(), what, 0);
                all.push_back({space, what, 0});
            }
    }
};
Queue& queue = *new Queue;

/// Tells Windows one event. It can wait for a reader.
void raise(const Library& l, const News& n) {
    if (!l.listening()) return;
    Held space = n.space;
    uint64_t number = n.number;
    Found now;
    // Is another node of the same list selected too?
    bool beside = false;
    {
        std::shared_lock guard(space->lock);
        if (space->closed) return;
        const reader::Tree& tree = space->tree;
        if (n.what == Tell::focus) number = tree.focus ? tree.focus : tree.root;
        if (number == 0) number = tree.root;
        now = tree.find(number);
        if (now && (n.what == Tell::checked || n.what == Tell::selected))
            if (const uint64_t holder = tree.holder(number)) beside = tree.selected(holder).size() > 1;
        if (number == tree.root) number = 0;
    }
    // Without a tree, the program can still say something. `number` is 0 then, the window itself.
    if (!now && n.what != Tell::say) return;
    const Com<Element> element(new Element(space, number));
    const auto event = [&](EVENTID id) { l.event(element.get(), id); };
    const auto changed = [&](PROPERTYID id) {
        const Variant before = n.before ? state_of(*n.before, id, space->hwnd) : Variant(), after = state_of(*now, id, space->hwnd);
        l.changed(element.get(), id, before.it, after.it);
    };
    switch (n.what) {
    case Tell::focus:
        if (has_keyboard(*space)) event(UIA_AutomationFocusChangedEventId);
        break;
    case Tell::children: l.structure(element.get(), StructureChangeType_ChildrenInvalidated, nullptr, 0); break;
    case Tell::name: changed(UIA_NamePropertyId); break;
    case Tell::help: changed(UIA_HelpTextPropertyId); break;
    case Tell::enabled: changed(UIA_IsEnabledPropertyId); break;
    case Tell::checked:
        if (toggles(*now)) changed(UIA_ToggleToggleStatePropertyId);
        if (now->role != Role::radio) break;
        [[fallthrough]];
    case Tell::selected:
        if (!selects(*now) || (n.before && is_selected(*n.before) == is_selected(*now))) break;
        changed(UIA_SelectionItemIsSelectedPropertyId);
        event(!is_selected(*now) ? UIA_SelectionItem_ElementRemovedFromSelectionEventId : beside ? UIA_SelectionItem_ElementAddedToSelectionEventId : UIA_SelectionItem_ElementSelectedEventId);
        break;
    case Tell::open: changed(UIA_ExpandCollapseExpandCollapseStatePropertyId); break;
    case Tell::value:
        if (now->has(reader::VALUE)) changed(UIA_RangeValueValuePropertyId);
        break;
    case Tell::text:
        event(UIA_Text_TextChangedEventId);
        if (now->role == Role::text_field) changed(UIA_ValueValuePropertyId);
        break;
    case Tell::selection: event(UIA_Text_TextSelectionChangedEventId); break;
    case Tell::live: event(UIA_LiveRegionChangedEventId); break;
    case Tell::box: changed(UIA_BoundingRectanglePropertyId); break;
    case Tell::say:
        if (l.notify) {
            const Variant words(n.words), activity(std::u16string(u"Vole.say"));
            l.notify(element.get(), NotificationKind_Other, NotificationProcessing_All, words.it.bstrVal, activity.it.bstrVal);
        }
    }
}
void raise_all() {
    // Without it, the calls of Windows below have no COM. The thread lives until the BEAM ends.
    if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return;
    for (;;) {
        std::unique_lock guard(queue.lock);
        queue.more.wait(guard, [] { return !queue.all.empty(); });
        const News n = std::move(queue.all.front());
        queue.all.pop_front();
        queue.known.erase({n.space.get(), n.what, n.number});
        guard.unlock();
        const Library* const l = loaded;
        // A lack of memory costs one event, and not all that come after it.
        try {
            if (l) raise(*l, n);
        } catch (...) {
        }
    }
}
void post(std::vector<News> all) {
    // Without a question, nobody can listen.
    if (all.empty() || !loaded) return;
    std::lock_guard guard(queue.lock);
    if (!queue.started && !(queue.started = start(L"access", raise_all))) return;
    for (News& n : all) queue.add(std::move(n));
    queue.more.notify_one();
}

HWND window_of(Env env, Term t) { return reinterpret_cast<HWND>(nif::positive(env, t)); }
} // namespace

// ---- For the window thread

std::optional<int64_t> give_access(HWND hwnd, uint64_t w, int64_t l) {
    // The upper half of `l` can be anything.
    const LONG id = static_cast<LONG>(l);
    if (id != UiaRootObjectId && id != OBJID_CLIENT) return {};
    try {
        const Library* const library = load_library();
        if (!library) return {};
        question();
        const Held space = space_of(hwnd, true);
        Com<IRawElementProviderSimple> root;
        {
            std::shared_lock guard(space->lock);
            if (space->root) space->root->AddRef(), root.reset(space->root.get());
        }
        if (!root) {
            std::lock_guard guard(space->lock);
            // The object holds the space, and `forget_access` ends that circle.
            if (!space->root && !space->closed) space->root.reset(simple(space, 0));
            if (space->root) space->root->AddRef(), root.reset(space->root.get());
        }
        // The window closed in this moment.
        if (!root) return {};
        return library->give(hwnd, w, l, root.get());
    } catch (...) {
        return {};
    }
}
void access_focused(HWND hwnd) {
    try {
        if (!loaded) return;
        if (const Held space = space_of(hwnd, false)) post({{space, Tell::focus, 0}});
    } catch (...) {
    }
}
void end_access(HWND hwnd) {
    // Windows lets go of what it keeps for the window.
    if (const Library* const l = loaded) l->give(hwnd, 0, 0, nullptr);
}
void forget_access(HWND hwnd) {
    Held space;
    {
        std::lock_guard guard(spaces_lock);
        const auto at = std::ranges::find(spaces, hwnd, [](const Held& s) { return s->hwnd; });
        if (at == spaces.end()) return;
        space = std::move(*at);
        spaces.erase(at);
    }
    // The nodes and the object of the window end after the lock.
    reader::Tree old;
    Com<IRawElementProviderSimple> root;
    std::lock_guard guard(space->lock);
    space->closed = true;
    std::swap(old, space->tree);
    std::swap(root, space->root);
}

// ---- For Elixir

Term access_open(Env env, const Term* a) {
    const HWND hwnd = window_of(env, a[0]);
    const ErlNifPid to = nif::pid(env, a[1]);
    space_of(hwnd, true);
    {
        std::lock_guard guard(spaces_lock);
        listener = to;
    }
    const nif::Calling calling(env);
    if (asked) tell_asked();
    return nif::atom(env, "ok");
}
Term access_close(Env env, const Term* a) {
    forget_access(window_of(env, a[0]));
    return nif::atom(env, "ok");
}
Term access_update(Env env, const Term* a) {
    const Held space = space_of(window_of(env, a[0]), false);
    if (!space) return nif::atom(env, "gone");
    reader::Change change = reader::parse(nif::bytes(env, a[1]));
    const auto items = [&](Term list, int size, auto take) {
        Term one;
        const Term* t;
        int n;
        while (enif_get_list_cell(env, list, &one, &list)) {
            if (!enif_get_tuple(env, one, &n, &t) || n != size) throw Bad{};
            take(nif::positive(env, t[0]), t);
        }
        if (!enif_is_empty_list(env, list)) throw Bad{};
    };
    const auto view = [&](Term t) {
        const Bytes b = nif::bytes(env, t);
        return std::string_view(reinterpret_cast<const char*>(b.data()), b.size());
    };
    items(a[2], 5, [&](uint64_t number, const Term* t) { change.texts[number] = std::make_shared<const reader::Text>(reader::make_text(nif::integer(env, t[1]), view(t[2]), view(t[3]), nif::bytes(env, t[4]))); });
    items(a[3], 2, [&](uint64_t number, const Term* t) { change.letters[number] = std::make_shared<const reader::Letters>(reader::make_letters(nif::bytes(env, t[1]))); });
    std::vector<News> news;
    for (reader::Bytes b(nif::bytes(env, a[4])); !b.empty();) {
        const uint8_t what = b.number<uint8_t>();
        if (what >= TELLS) throw Bad{};
        news.push_back({space, static_cast<Tell>(what), b.number<uint64_t>()});
    }
    // A whole tree is made outside of the lock, and the old one ends there too.
    reader::Tree fresh;
    const bool all = change.fresh;
    if (all) fresh.apply(std::move(change));
    {
        std::lock_guard guard(space->lock);
        if (space->closed) return nif::atom(env, "gone");
        for (News& n : news) n.before = space->tree.find(n.number);
        if (all) std::swap(space->tree, fresh);
        else space->tree.apply(std::move(change));
    }
    post(std::move(news));
    return nif::atom(env, "ok");
}
Term access_say(Env env, const Term* a) {
    const Held space = space_of(window_of(env, a[0]), false);
    const Bytes b = nif::bytes(env, a[1]);
    if (space) post({{space, Tell::say, 0, nullptr, reader::utf16({reinterpret_cast<const char*>(b.data()), b.size()})}});
    return nif::atom(env, space ? "ok" : "gone");
}
Term access_quiet(Env env, const Term* a) {
    const uint64_t ms = nif::positive(env, a[0]);
    const Library* const l = loaded;
    // First the older time, so the difference is never below 0.
    const uint64_t last = last_question;
    if (!asked || GetTickCount64() - last < ms || (l && !nobody_listens && l->listening())) return nif::atom(env, "false");
    asked = false;
    std::vector<Held> all;
    {
        std::lock_guard guard(spaces_lock);
        all = spaces;
    }
    for (const Held& space : all) {
        reader::Tree old;
        std::lock_guard guard(space->lock);
        std::swap(old, space->tree);
    }
    return nif::atom(env, "true");
}

// ---- For tests

namespace {
/// Calls all methods of the objects of a window in a random order with random arguments, also wrong ones.
void hammer(Held space, uint32_t seed, int64_t rounds) {
    std::mt19937 random(seed);
    const auto any = [&](int n) { return static_cast<int>(random() % n); };
    std::vector<Com<IRawElementProviderFragment>> nodes;
    std::vector<Com<ITextRangeProvider>> spans;
    // Of the objects, only some stay.
    const auto keep = [&](auto& all, auto* p) {
        if (!p) return;
        typename std::remove_reference_t<decltype(all)>::value_type one(p);
        if (all.size() < 32) all.push_back(std::move(one));
        else all[any(32)] = std::move(one);
    };
    const auto drop = [](SAFEARRAY* a) { SafeArrayDestroy(a); };
    for (int64_t i = 0; i < rounds; i++) {
        if (nodes.empty() || any(50) == 0) keep(nodes, static_cast<IRawElementProviderFragment*>(new Element(space, 0)));
        IRawElementProviderFragment* const f = nodes[any(static_cast<int>(nodes.size()))].get();
        // `keep` can put another one in its place.
        f->AddRef();
        const Com<IRawElementProviderFragment> stays(f);
        IRawElementProviderFragment* next = nullptr;
        SAFEARRAY* list = nullptr;
        BSTR text = nullptr;
        UiaRect rect;
        int number = 0;
        BOOL yes;
        f->Navigate(static_cast<NavigateDirection>(any(7) - 1), &next);
        keep(nodes, next);
        f->GetRuntimeId(&list), drop(list);
        f->get_BoundingRectangle(any(20) ? &rect : nullptr);
        if (any(20) == 0) f->SetFocus();
        IRawElementProviderSimple* s = nullptr;
        if (FAILED(f->QueryInterface(__uuidof(IRawElementProviderSimple), reinterpret_cast<void**>(&s)))) continue;
        const Com<IRawElementProviderSimple> simple(s);
        Variant value;
        s->GetPropertyValue(any(5) ? 30000 + any(180) : static_cast<int>(random()), &value.it);
        IRawElementProviderFragmentRoot* r = nullptr;
        f->get_FragmentRoot(&r);
        if (const Com<IRawElementProviderFragmentRoot> root{r}) {
            next = nullptr;
            any(2) ? r->GetFocus(&next) : r->ElementProviderFromPoint(any(9) ? any(3000) : std::nan(""), any(3000), &next);
            keep(nodes, next);
        }
        const int pattern = 10000 + any(20);
        IUnknown* u = nullptr;
        s->GetPatternProvider(pattern, &u);
        if (const Com<IUnknown> held{u}) {
            Element* const e = static_cast<Element*>(s);
            const int what = any(20);
            double d;
            list = nullptr;
            if (pattern == UIA_TextPatternId) {
                ITextRangeProvider* one = nullptr;
                any(2) ? e->get_DocumentRange(&one) : e->RangeFromPoint({static_cast<double>(any(3000)), static_cast<double>(any(3000))}, &one);
                keep(spans, one);
                e->GetVisibleRanges(&list), drop(list);
            }
            list = nullptr;
            e->GetSelection(&list), drop(list);
            e->get_Value(&text), SysFreeString(text), text = nullptr;
            e->get_Value(&d), e->get_IsReadOnly(&yes), e->get_IsSelected(&yes), e->get_CanSelectMultiple(&yes);
            IRawElementProviderSimple* holder = nullptr;
            e->get_SelectionContainer(&holder);
            const Com<IRawElementProviderSimple> hold(holder);
            if (what == 0) e->Invoke();
            if (what == 1) e->Toggle();
            if (what == 2) e->Expand(), e->Collapse();
            if (what == 3) e->Select(), e->RemoveFromSelection();
            if (what == 4) e->SetValue(any(3) ? static_cast<double>(any(200) - 50) : std::nan(""));
            if (what == 5) e->SetValue(any(3) ? L"a \xD83D\xDE00" : any(2) ? L"\xD83D" : nullptr);
            if (what == 6) e->ScrollIntoView();
        }
        if (spans.empty()) continue;
        ITextRangeProvider* const a = spans[any(static_cast<int>(spans.size()))].get();
        ITextRangeProvider* const b = any(20) ? spans[any(static_cast<int>(spans.size()))].get() : nullptr;
        const auto unit = static_cast<TextUnit>(any(9) - 1);
        const auto end = static_cast<TextPatternRangeEndpoint>(any(20) ? any(2) : 2);
        const int count = any(5) ? any(9) - 4 : static_cast<int>(random());
        ITextRangeProvider* more = nullptr;
        Variant attribute;
        list = nullptr;
        switch (any(13)) {
        case 0: a->Clone(&more); break;
        case 1: a->Compare(b, &yes); break;
        case 2: a->CompareEndpoints(end, b, static_cast<TextPatternRangeEndpoint>(any(2)), &number); break;
        case 3: a->ExpandToEnclosingUnit(unit); break;
        case 4: a->Move(unit, count, &number); break;
        case 5: a->MoveEndpointByUnit(end, unit, count, &number); break;
        case 6: a->MoveEndpointByRange(end, b, static_cast<TextPatternRangeEndpoint>(any(2))); break;
        case 7: a->GetBoundingRectangles(&list), drop(list); break;
        case 8: a->GetText(any(300) - 2, &text); break;
        case 9: a->GetAttributeValue(any(2) ? READ_ONLY : 40000 + any(40), &attribute.it); break;
        case 10: {
            const Variant what(reader::utf16(any(2) ? "a" : "\xD9\x85"));
            a->FindText(what.it.bstrVal, any(2), any(2), &more);
            break;
        }
        case 11: a->GetChildren(&list), drop(list); break;
        case 12: any(2) ? a->Select() : a->ScrollIntoView(TRUE); break;
        }
        SysFreeString(text);
        keep(spans, more);
    }
}
} // namespace

Term test_access(Env env, const Term* a) {
    const int64_t what = nif::integer(env, a[1]), number = nif::integer(env, a[2]);
    if (what == 5) {
        wchar_t name[256]{};
        if (!GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()), UOI_NAME, name, sizeof name - sizeof *name, nullptr)) return nif::atom(env, "gone");
        return nif::binary(env, reader::utf8(reinterpret_cast<const char16_t*>(name)).value_or(""));
    }
    // Without a window, only the count.
    const Held space = what ? space_of(window_of(env, a[0]), false) : nullptr;
    if (what && !space) return nif::atom(env, "gone");
    const nif::Calling calling(env);
    if (what == 1) return nif::integer_term(env, Com<Element>(new Element(space, static_cast<uint64_t>(number)))->SetFocus());
    if (what == 2) {
        space->pretend = number != 0;
        access_focused(space->hwnd);
    }
    if (what == 4) nobody_listens = number != 0;
    if (what == 3) {
        std::vector<std::jthread> all;
        for (int i = 0; i < 4; i++) all.emplace_back([=] {
            try {
                hammer(space, static_cast<uint32_t>(i + number), number);
            } catch (...) {
            }
        });
    }
    return nif::integer_term(env, what == 0 && number == 1 ? ranges : objects);
}
