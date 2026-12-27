// The door's own copy of a tree of lib/vole/access.ex, for the screen readers of Windows, and the places in its texts. access.cpp answers Windows from it.
// Nothing here knows Windows, so tree_test.cpp runs on each system. The bytes come from lib/vole/access/windows.ex, and all numbers in them are little-endian.
#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

namespace reader {
/// The bytes are not a tree.
struct Wrong {};

// ---- Text

/// The kinds of steps in a text. A page and a run of one format are all of the text, because Vole knows neither.
enum class Unit { letter, word, line, paragraph, all };

/// A text, or the part of it that Vole gives. `first` is the place of its first byte in the text of the program. All places in this file are bytes, and those of `rows`, `marks` and `Letter` count from the start of the part.
struct Text {
    int64_t first = 0;
    std::string bytes;
    /// One for each byte: 1 a letter starts here, 2 a word. So nothing here has rules of Unicode.
    std::string marks;
    /// Where a line starts. The first one is 0, and the last one is the end when the text ends with a line end.
    std::vector<uint32_t> rows;

    size_t size() const { return bytes.size(); }
    bool border(size_t at) const { return at >= size() || (static_cast<uint8_t>(bytes[at]) & 0xC0) != 0x80; }
    /// A place of the program as one of the part, and never inside of a character. The text can be another one than when a reader got the place.
    size_t place(int64_t at) const {
        size_t p = at <= first ? 0 : static_cast<size_t>(std::min<uint64_t>(static_cast<uint64_t>(at) - static_cast<uint64_t>(first), size()));
        while (p > 0 && !border(p)) p--;
        return p;
    }
    /// The next start of a unit, or the end.
    size_t after(size_t at, Unit unit) const {
        if (at >= size()) return size();
        switch (unit) {
        case Unit::letter:
        case Unit::word: {
            const uint8_t mark = unit == Unit::word ? 2 : 1;
            do at++;
            while (at < size() && !(marks[at] & mark));
            return at;
        }
        case Unit::line: {
            const auto next = std::ranges::upper_bound(rows, at);
            return next == rows.end() ? size() : *next;
        }
        case Unit::paragraph: {
            const size_t end = bytes.find('\n', at);
            return end == std::string::npos ? size() : end + 1;
        }
        default: return size();
        }
    }
    /// The start of a unit before this place, or the start of the text.
    size_t before(size_t at, Unit unit) const {
        if (at == 0) return 0;
        switch (unit) {
        case Unit::letter:
        case Unit::word: {
            const uint8_t mark = unit == Unit::word ? 2 : 1;
            do at--;
            while (at > 0 && !(marks[at] & mark));
            return at;
        }
        case Unit::line: return *std::prev(std::ranges::lower_bound(rows, at));
        case Unit::paragraph: {
            const size_t end = at < 2 ? std::string::npos : bytes.rfind('\n', at - 2);
            return end == std::string::npos ? 0 : end + 1;
        }
        default: return 0;
        }
    }
    /// The end of the text starts nothing, but an empty last line.
    bool starts(size_t at, Unit unit) const {
        if (at == 0) return true;
        switch (unit) {
        case Unit::letter: return at < size() && (marks[at] & 1);
        case Unit::word: return at < size() && (marks[at] & 2);
        case Unit::line: return std::ranges::binary_search(rows, at);
        case Unit::paragraph: return bytes[at - 1] == '\n';
        default: return false;
        }
    }
    size_t start_of(size_t at, Unit unit) const { return starts(at, unit) ? at : before(at, unit); }
};

inline Text make_text(int64_t first, std::string_view bytes, std::string_view marks, std::span<const uint8_t> rows) {
    if (first < 0 || first > INT64_MAX - static_cast<int64_t>(bytes.size()) || bytes.size() > UINT32_MAX || marks.size() != bytes.size() || rows.size() < 4 || rows.size() % 4) throw Wrong{};
    Text t{first, std::string(bytes), std::string(marks), std::vector<uint32_t>(rows.size() / 4)};
    std::memcpy(t.rows.data(), rows.data(), rows.size());
    if (t.rows.front() != 0 || t.rows.back() > t.size() || std::ranges::adjacent_find(t.rows, std::greater_equal<>()) != t.rows.end()) throw Wrong{};
    return t;
}

/// Two places in the part, the first one not after the second.
struct Range {
    size_t from, to;
    bool operator==(const Range&) const = default;
};

/// `count` steps of a unit from a place, or fewer at an end of the text. `moved` gets how many.
inline size_t step(const Text& t, size_t at, Unit unit, int count, int& moved) {
    moved = 0;
    for (; count > 0 && at < t.size(); count--, moved++) at = t.after(at, unit);
    for (; count < 0 && at > 0; count++, moved--) at = t.before(at, unit);
    return at;
}
/// The unit around the start of a range. At the end of the text there is no letter.
inline Range expand(const Text& t, Range r, Unit unit) {
    if (unit == Unit::letter && r.from == t.size()) return r;
    const size_t from = t.start_of(r.from, unit);
    return {from, t.after(from, unit)};
}
/// An empty range moves as a caret does. Another one is one unit after the move, so it does not go to the end of the text, where no unit starts.
inline Range move(const Text& t, Range r, Unit unit, int count, int& moved) {
    if (r.from == r.to) {
        const size_t at = step(t, r.from, unit, count, moved);
        return {at, at};
    }
    size_t at = step(t, t.start_of(r.from, unit), unit, count, moved);
    if (count > 0 && moved > 0 && at == t.size() && !t.starts(at, unit)) {
        at = t.before(at, unit);
        moved--;
    }
    return moved ? Range{at, t.after(at, unit)} : r;
}
/// One end of a range moves. The other one goes with it when they meet.
inline Range set_end(Range r, bool start, size_t at) { return start ? Range{at, std::max(at, r.to)} : Range{std::min(r.from, at), at}; }

// ---- UTF-16

/// The character at a place, and the place after it. Bytes that are no UTF-8 give U+FFFD.
inline char32_t character(std::string_view s, size_t& at) {
    const auto byte = [&](size_t i) { return static_cast<uint8_t>(s[i]); };
    const uint8_t lead = byte(at++);
    if (lead < 0x80) return lead;
    const int more = lead >= 0xF0 && lead < 0xF5 ? 3 : lead >= 0xE0 && lead < 0xF0 ? 2 : lead >= 0xC2 && lead < 0xE0 ? 1 : 0;
    char32_t c = more ? lead & (0x3F >> more) : 0xFFFD;
    for (int i = 0; i < more; i++, at++) {
        if (at >= s.size() || (byte(at) & 0xC0) != 0x80) return 0xFFFD;
        c = c << 6 | (byte(at) & 0x3F);
    }
    const bool good = c <= 0x10FFFF && (c < 0xD800 || c > 0xDFFF) && c >= (more == 3 ? 0x10000u : more == 2 ? 0x800u : 0u);
    return good ? c : 0xFFFD;
}
/// UTF-8 as UTF-16 with `most` units at most, and never half a character.
inline std::u16string utf16(std::string_view s, size_t most = SIZE_MAX) {
    std::u16string out;
    out.reserve(std::min(s.size(), most));
    for (size_t at = 0; at < s.size();) {
        const char32_t c = character(s, at);
        if (out.size() + (c > 0xFFFF ? 2 : 1) > most) break;
        if (c > 0xFFFF) out += static_cast<char16_t>(0xD7C0 + (c >> 10));
        out += static_cast<char16_t>(c > 0xFFFF ? 0xDC00 | (c & 0x3FF) : c);
    }
    return out;
}
/// Nothing for half a character, which another program can send.
inline std::optional<std::string> utf8(std::u16string_view s) {
    std::string out;
    out.reserve(s.size());
    for (size_t i = 0; i < s.size(); i++) {
        char32_t c = s[i];
        if (c >= 0xD800 && c <= 0xDFFF) {
            if (c >= 0xDC00 || i + 1 >= s.size() || (s[i + 1] & 0xFC00) != 0xDC00) return {};
            c = 0x10000 + ((c & 0x3FF) << 10 | (s[++i] & 0x3FF));
        }
        const int more = c < 0x80 ? 0 : c < 0x800 ? 1 : c < 0x10000 ? 2 : 3;
        constexpr uint8_t leads[] = {0, 0xC0, 0xE0, 0xF0};
        out += static_cast<char>(leads[more] | c >> (6 * more));
        for (int n = more - 1; n >= 0; n--) out += static_cast<char>(0x80 | (c >> (6 * n) & 0x3F));
    }
    return out;
}
/// How many bytes of a text have this many units of UTF-16.
inline size_t bytes_of(std::string_view s, size_t units) {
    size_t at = 0;
    for (size_t n = 0; at < s.size() && n < units;) n += character(s, at) > 0xFFFF ? 2 : 1;
    return at;
}

// ---- Where the letters are

/// A letter that shows, in pixels of the window.
struct Letter {
    uint32_t from, to;
    float x, y, w, h;
};
using Letters = std::vector<Letter>;

inline Letters make_letters(std::span<const uint8_t> bytes) {
    if (bytes.size() % sizeof(Letter)) throw Wrong{};
    Letters all(bytes.size() / sizeof(Letter));
    if (!all.empty()) std::memcpy(all.data(), bytes.data(), bytes.size());
    if (std::ranges::any_of(all, [](const Letter& l) { return l.from > l.to; })) throw Wrong{};
    return all;
}
struct Box {
    double x, y, w, h;
    bool operator==(const Box&) const = default;
};
/// The places of a range, one for each line, or more where the direction of the writing changes.
inline std::vector<Box> boxes(const Letters& letters, Range r) {
    std::vector<Box> all;
    for (const Letter& l : letters) {
        if (l.to <= r.from || l.from >= r.to) continue;
        Box* const last = all.empty() ? nullptr : &all.back();
        const double right = static_cast<double>(l.x) + l.w;
        // Rounding of floats, so not the same number.
        const auto meet = [](double a, double b) { return a - b < 0.5 && b - a < 0.5; };
        if (last && last->y == l.y && last->h == l.h && (meet(last->x + last->w, l.x) || meet(last->x, right))) {
            const double x = std::min<double>(last->x, l.x);
            last->w = std::max(last->x + last->w, right) - x;
            last->x = x;
        } else all.push_back({l.x, l.y, l.w, l.h});
    }
    return all;
}
/// The start of the letter that is nearest to a point: first the line, then the letter in it. 0 when no letter shows.
inline size_t nearest(const Letters& letters, double x, double y) {
    const auto away = [](double at, double from, double size) { return std::max({from - at, at - from - size, 0.0}); };
    const Letter* best = nullptr;
    std::pair<double, double> least{};
    for (const Letter& l : letters) {
        const std::pair d{away(y, l.y, l.h), away(x, l.x, l.w)};
        if (!best || d < least) best = &l, least = d;
    }
    return best ? best->from : 0;
}

// ---- The tree

/// The order of lib/vole/access/windows.ex.
enum class Role : uint8_t { window, group, text, button, check, radio, link, text_field, list, item, tree, menu, menu_item, tab, slider, progress, image, table, row, cell, dialog, status };
constexpr uint8_t ROLES = 22;
/// What a node has. Three of them say that the state after them counts.
enum : uint32_t { BOX = 1, VALUE = 2, CHECKABLE = 4, CHECKED = 8, MIXED = 16, SELECTABLE = 32, SELECTED = 64, CAN_OPEN = 128, OPEN = 256, DISABLED = 512, LIVE = 1024, SELECTION = 2048, TEXT = 4096, PASSWORD = 8192 };

struct Node {
    uint64_t number = 0;
    Role role = Role::window;
    uint32_t flags = 0;
    /// Pixels of the window.
    Box box{};
    double now = 0, least = 0, most = 0;
    /// Places in the text of the program.
    int64_t from = 0, to = 0;
    std::string name, help;
    std::shared_ptr<const Text> text;
    std::shared_ptr<const Letters> letters;
    bool has(uint32_t flag) const { return flags & flag; }
};
using Found = std::shared_ptr<const Node>;

struct Slot {
    Found node;
    std::vector<uint64_t> children;
    /// 0 for the root.
    uint64_t parent = 0;
    uint32_t index = 0;
};

/// All that one update has: new nodes, and nodes in place of old ones.
struct Change {
    /// Nothing of the old tree stays.
    bool fresh = false;
    uint64_t root = 0, focus = 0;
    std::vector<std::shared_ptr<Node>> nodes;
    std::vector<std::pair<uint64_t, std::vector<uint64_t>>> children;
    std::vector<uint64_t> gone;
    /// Only those that are new. A node keeps the text and the letters that it had.
    std::unordered_map<uint64_t, std::shared_ptr<const Text>> texts;
    std::unordered_map<uint64_t, std::shared_ptr<const Letters>> letters;
};

class Bytes {
    std::span<const uint8_t> rest;

public:
    explicit Bytes(std::span<const uint8_t> all) : rest(all) {}
    bool empty() const { return rest.empty(); }
    std::span<const uint8_t> take(size_t n) {
        if (n > rest.size()) throw Wrong{};
        const auto taken = rest.first(n);
        rest = rest.subspan(n);
        return taken;
    }
    template <class T> T number() {
        T v;
        std::memcpy(&v, take(sizeof v).data(), sizeof v);
        return v;
    }
    std::string string(size_t n) {
        const auto b = take(n);
        return {b.begin(), b.end()};
    }
};

/// The nodes and lists of children. Texts and letters come beside them.
inline Change parse(std::span<const uint8_t> all) {
    Bytes b(all);
    Change c;
    c.fresh = b.number<uint8_t>() != 0;
    c.root = b.number<uint64_t>();
    c.focus = b.number<uint64_t>();
    while (!b.empty()) {
        const uint8_t what = b.number<uint8_t>();
        const uint64_t number = b.number<uint64_t>();
        if (!number) throw Wrong{};
        if (what == 1) {
            const auto n = std::make_shared<Node>();
            n->number = number;
            const uint8_t role = b.number<uint8_t>();
            if (role >= ROLES) throw Wrong{};
            n->role = static_cast<Role>(role);
            n->flags = b.number<uint32_t>();
            for (double* v : {&n->box.x, &n->box.y, &n->box.w, &n->box.h, &n->now, &n->least, &n->most}) *v = b.number<double>();
            n->from = b.number<int64_t>();
            n->to = b.number<int64_t>();
            const uint32_t name = b.number<uint32_t>(), help = b.number<uint32_t>();
            n->name = b.string(name);
            n->help = b.string(help);
            c.nodes.push_back(n);
        } else if (what == 2) {
            const uint32_t count = b.number<uint32_t>();
            const auto from = b.take(count * size_t{8});
            std::vector<uint64_t> children(count);
            if (count) std::memcpy(children.data(), from.data(), from.size());
            c.children.emplace_back(number, std::move(children));
        } else if (what == 3) c.gone.push_back(number);
        else throw Wrong{};
    }
    return c;
}

/// The tree of a window. It takes false numbers too: a child that is not there, one with two parents, or a circle.
class Tree {
    std::unordered_map<uint64_t, Slot> slots;

    const Slot* slot(uint64_t number) const {
        const auto at = slots.find(number);
        return at == slots.end() || !at->second.node ? nullptr : &at->second;
    }
    /// Goes through a node and all below it, the last child first. `f` gets each node after its children, and stops the walk with true. A right tree has 10,000 nodes and 64 levels at most.
    template <class F> bool walk(uint64_t number, F& f, int& left, int deep = 0) const {
        const Slot* const s = slot(number);
        if (!s || deep > 64 || --left < 0) return false;
        for (size_t i = s->children.size(); i-- > 0;)
            if (walk(s->children[i], f, left, deep + 1)) return true;
        return f(*s->node);
    }
    template <class F> void walk(uint64_t number, F f) const {
        int left = 10'000;
        walk(number, f, left);
    }

public:
    uint64_t root = 0, focus = 0;

    Found find(uint64_t number) const {
        const Slot* const s = slot(number);
        return s ? s->node : nullptr;
    }
    /// It takes time only for what is in the change. Nothing can throw but a lack of memory.
    void apply(Change&& c) {
        if (c.fresh) slots.clear();
        root = c.root;
        focus = c.focus;
        for (auto& n : c.nodes) {
            Slot& s = slots[n->number];
            const auto text = c.texts.find(n->number);
            const auto letters = c.letters.find(n->number);
            if (n->has(TEXT)) n->text = text != c.texts.end() ? text->second : s.node ? s.node->text : nullptr;
            if (!n->text) n->flags &= ~TEXT;
            else n->letters = letters != c.letters.end() ? letters->second : s.node ? s.node->letters : nullptr;
            s.node = std::move(n);
        }
        for (auto& [number, children] : c.children) {
            for (size_t i = 0; i < children.size(); i++) {
                const auto child = slots.find(children[i]);
                if (child == slots.end()) continue;
                child->second.parent = number;
                child->second.index = static_cast<uint32_t>(i);
            }
            const auto s = slots.find(number);
            if (s != slots.end()) s->second.children = std::move(children);
        }
        for (const uint64_t number : c.gone) slots.erase(number);
    }

    enum class Way { parent, next, before, first, last };
    /// The number of the node there, or 0.
    uint64_t go(uint64_t number, Way way) const {
        const Slot* const s = slot(number);
        if (!s) return 0;
        const auto there = [&](uint64_t n) { return slot(n) ? n : 0; };
        if (way == Way::first || way == Way::last) return s->children.empty() ? 0 : there(way == Way::first ? s->children.front() : s->children.back());
        const Slot* const parent = number == root ? nullptr : slot(s->parent);
        if (!parent) return 0;
        if (way == Way::parent) return s->parent;
        const auto& all = parent->children;
        if (s->index >= all.size() || all[s->index] != number) return 0;
        if (way == Way::next) return s->index + 1 < all.size() ? there(all[s->index + 1]) : 0;
        return s->index ? there(all[s->index - 1]) : 0;
    }
    /// The nearest list, tree or table around a node, or 0.
    uint64_t holder(uint64_t number) const {
        for (int i = 0; i < 64; i++) {
            number = go(number, Way::parent);
            if (!number) return 0;
            const Role role = find(number)->role;
            if (role == Role::list || role == Role::tree || role == Role::table) return number;
        }
        return 0;
    }
    /// The deepest node with this point, the one in front first, or the root.
    uint64_t at(double x, double y) const {
        uint64_t hit = root;
        walk(root, [&](const Node& n) {
            const bool in = n.has(BOX) && x >= n.box.x && y >= n.box.y && x < n.box.x + n.box.w && y < n.box.y + n.box.h;
            if (in) hit = n.number;
            return in;
        });
        return hit;
    }
    /// The nodes below this one that are selected, in the order of the tree.
    std::vector<uint64_t> selected(uint64_t number) const {
        std::vector<uint64_t> all;
        walk(number, [&](const Node& n) {
            if (n.number != number && n.has(SELECTED)) all.push_back(n.number);
            return false;
        });
        std::ranges::reverse(all);
        return all;
    }
};
} // namespace reader
