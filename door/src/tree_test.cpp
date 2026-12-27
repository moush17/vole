// The tests of tree.h, a program of its own: random texts and trees beside a slow and simple version, and bytes that are no tree. test/access_windows_test.exs builds and runs it on Linux.
#include "tree.h"
#include <cstdio>
#include <cstdlib>
#include <map>
#include <random>
#include <set>

using namespace reader;

static std::mt19937_64 dice;
static uint64_t seed;
static size_t any(size_t n) { return dice() % n; }
static void check(bool good, const char* what) {
    if (good) return;
    std::printf("FAILED: %s (seed %llu)\n", what, static_cast<unsigned long long>(seed));
    std::exit(1);
}

// ---- Texts

static const char* const LETTERS[] = {"a", "b", " ", "  ", "\n", ".", "é", "م", "حبا", "\U0001F44D\U0001F3FD", "\U0001F468\u200D\U0001F469\u200D\U0001F467", "日", "e\u0301", "\r\n"};
constexpr Unit UNITS[] = {Unit::letter, Unit::word, Unit::line, Unit::paragraph, Unit::all};

/// The places where each unit starts, as a list.
struct Slow {
    Text text;
    std::map<Unit, std::set<size_t>> starts;
};
static Slow random_text() {
    Slow s;
    std::set<size_t>&letters = s.starts[Unit::letter], &words = s.starts[Unit::word], &lines = s.starts[Unit::line], &paragraphs = s.starts[Unit::paragraph];
    bool space = false;
    s.starts[Unit::all] = {0};
    words = lines = paragraphs = {0};
    std::string& b = s.text.bytes;
    for (size_t n = any(30); n > 0; n--) {
        const std::string letter = LETTERS[any(std::size(LETTERS))];
        letters.insert(b.size());
        if (letter[0] != ' ' && space) words.insert(b.size());
        if (any(8) == 0) lines.insert(b.size());
        space = letter[0] == ' ';
        b += letter;
        if (b.back() == '\n') lines.insert(b.size()), paragraphs.insert(b.size());
    }
    s.text.marks.assign(b.size(), '\0');
    for (const size_t at : letters) s.text.marks[at] |= 1;
    for (const size_t at : words)
        if (at < b.size()) s.text.marks[at] |= 2;
    s.text.rows.assign(lines.begin(), lines.end());
    s.text.first = static_cast<int64_t>(any(3) * 1000);
    std::vector<uint8_t> rows(s.text.rows.size() * 4);
    std::memcpy(rows.data(), s.text.rows.data(), rows.size());
    s.text = make_text(s.text.first, b, s.text.marks, rows);
    return s;
}
/// One step in the list of starts, or the same place.
static size_t slow_step(const Slow& s, size_t at, Unit unit, bool ahead) {
    size_t best = ahead ? s.text.size() : 0;
    for (const size_t p : s.starts.at(unit)) {
        if (ahead && p > at) return p;
        if (!ahead && p < at) best = p;
    }
    return best;
}
static size_t slow_floor(const Slow& s, size_t at, Unit unit) {
    size_t best = 0;
    for (const size_t p : s.starts.at(unit))
        if (p <= at) best = p;
    return best;
}
static size_t slow_steps(const Slow& s, size_t at, Unit unit, int count, int& moved) {
    moved = 0;
    for (int i = 0; i < std::abs(count); i++) {
        const size_t next = slow_step(s, at, unit, count > 0);
        if (next == at) break;
        at = next;
        moved += count > 0 ? 1 : -1;
    }
    return at;
}

static void texts() {
    const Slow s = random_text();
    const Text& t = s.text;
    std::vector<size_t> places;
    for (size_t p = 0; p <= t.size(); p++) {
        const size_t snapped = t.place(t.first + static_cast<int64_t>(p));
        check(snapped <= p && t.border(snapped) && (snapped == p) == t.border(p), "a place is where a character starts");
        if (snapped == p) places.push_back(p);
    }
    check(t.place(INT64_MIN) == 0 && t.place(INT64_MAX) == t.size() && t.place(t.first - 1) == 0, "places far away");
    for (int i = 0; i < 60; i++) {
        size_t a = places[any(places.size())], b = places[any(places.size())];
        if (a > b) std::swap(a, b);
        const Unit unit = UNITS[any(std::size(UNITS))];
        const Range r{a, b};
        const Range e = expand(t, r, unit);
        if (unit == Unit::letter && a == t.size()) check(e == r, "no letter at the end");
        else {
            const size_t from = slow_floor(s, a, unit);
            check(e == Range{from, slow_step(s, from, unit, true)}, "expand");
        }
        check(expand(t, e, unit) == e, "expand two times");
        const int count = any(20) ? static_cast<int>(any(9)) - 4 : any(2) ? INT32_MAX : INT32_MIN;
        int moved = 0, slow = 0;
        const Range m = move(t, r, unit, count, moved);
        if (a == b) {
            const size_t at = slow_steps(s, a, unit, count == INT32_MIN ? -1000 : std::min(count, 1000), slow);
            check(m == Range{at, at} && moved == slow, "move of a caret");
        } else {
            // One unit after the other, as long as one starts there.
            const auto& starts = s.starts.at(unit);
            size_t at = slow_floor(s, a, unit);
            for (int n = 0; n < std::min(std::abs(static_cast<int64_t>(count)), int64_t{1000}); n++) {
                const size_t next = slow_step(s, at, unit, count > 0);
                if (next == at || (count > 0 && !starts.contains(next))) break;
                at = next;
                slow += count > 0 ? 1 : -1;
            }
            check(moved == slow && m == (slow ? Range{at, slow_step(s, at, unit, true)} : r), "move of a range");
        }
        const size_t at = step(t, a, unit, count, moved);
        check(at == slow_steps(s, a, unit, count == INT32_MIN ? -1000 : std::min(count, 1000), slow) && moved == slow, "a step of one end");
        const Range up = set_end(r, true, at), down = set_end(r, false, at);
        check(up.from == at && up.to == std::max(at, b) && down.to == at && down.from == std::min(at, a), "the other end");

        // UTF-16
        const std::string_view part = std::string_view(t.bytes).substr(a, b - a);
        const std::u16string wide = utf16(part);
        check(utf8(wide) == std::string(part), "UTF-16 and back");
        const size_t most = any(wide.size() + 2);
        const std::u16string cut = utf16(part, most);
        check(cut.size() <= most && wide.starts_with(cut) && utf8(cut).has_value() && (cut.size() + 1 >= std::min(most, wide.size())), "UTF-16 with a limit");
        check(utf16(part.substr(0, bytes_of(part, cut.size()))) == cut, "bytes of units");
    }
}

/// Bytes and units that are no text. The sanitizer looks at the rest.
static void bad_text() {
    std::string b(any(12), ' ');
    for (char& c : b) c = static_cast<char>(any(3) ? 0x80 | any(128) : any(256));
    const std::u16string wide = utf16(b);
    check(utf8(wide).has_value(), "wrong bytes give right UTF-16");
    check(bytes_of(b, SIZE_MAX) == b.size(), "all bytes of a wrong text");
    std::u16string units(any(6), u' ');
    for (char16_t& c : units) c = static_cast<char16_t>(0xD700 + any(0xA00));
    if (const auto back = utf8(units)) check(utf16(*back) == units, "half a character gives nothing");
    // Marks at any byte: a step always goes on.
    Text t{0, b, std::string(b.size(), '\0'), {0}};
    for (char& m : t.marks) m = static_cast<char>(any(4));
    for (const Unit unit : UNITS) {
        int moved;
        const Range r{t.place(static_cast<int64_t>(any(14))), t.size()};
        const Range m = move(t, r, unit, any(2) ? INT32_MAX : INT32_MIN, moved), e = expand(t, r, unit);
        check(m.from <= m.to && m.to <= t.size() && e.from <= e.to && e.to <= t.size(), "ranges of a wrong text");
    }
}

static void letters() {
    // A line of two parts with a hole, and a line from right to left.
    const Letters all{{0, 1, 0, 0, 10, 20}, {1, 3, 10, 0, 10, 20}, {3, 4, 40, 0, 10, 20}, {4, 6, 90, 20, 10, 20}, {6, 8, 80, 20, 10, 20}};
    check(boxes(all, {0, 8}) == std::vector<Box>{{0, 0, 20, 20}, {40, 0, 10, 20}, {80, 20, 20, 20}}, "boxes");
    check(boxes(all, {1, 2}) == std::vector<Box>{{10, 0, 10, 20}} && boxes(all, {3, 3}).empty(), "boxes of a part and of nothing");
    check(nearest(all, 12, 5) == 1 && nearest(all, 1000, -50) == 3 && nearest(all, 0, 1000) == 6 && nearest({}, 1, 1) == 0, "the nearest letter");
}

// ---- Trees

struct Writer {
    std::vector<uint8_t> out;
    template <class T> Writer& put(T v) {
        const auto* p = reinterpret_cast<const uint8_t*>(&v);
        out.insert(out.end(), p, p + sizeof v);
        return *this;
    }
};
struct Simple {
    uint64_t parent = 0;
    std::vector<uint64_t> children;
    uint32_t flags = 0;
    Box box{};
    std::string name;
};
using Simples = std::map<uint64_t, Simple>;

static void put_node(Writer& w, uint64_t number, const Simple& n) {
    w.put<uint8_t>(1).put(number).put<uint8_t>(static_cast<uint8_t>(Role::item)).put(n.flags).put(n.box.x).put(n.box.y).put(n.box.w).put(n.box.h);
    w.put(0.0).put(0.0).put(0.0).put(int64_t{0}).put(int64_t{0}).put(static_cast<uint32_t>(n.name.size())).put(uint32_t{0});
    w.out.insert(w.out.end(), n.name.begin(), n.name.end());
}
static void put_children(Writer& w, uint64_t number, const Simple& n) {
    w.put<uint8_t>(2).put(number).put(static_cast<uint32_t>(n.children.size()));
    for (const uint64_t c : n.children) w.put(c);
}
static Simple random_node(uint64_t parent) {
    Simple n{parent, {}, static_cast<uint32_t>(any(4) ? BOX : 0u) | (any(3) ? 0 : SELECTABLE | SELECTED), {double(any(50)), double(any(50)), double(any(50)), double(any(50))}, std::string(any(5), 'x')};
    return n;
}
static uint64_t slow_at(const Simples& all, uint64_t number, double x, double y) {
    const Simple& n = all.at(number);
    for (auto c = n.children.rbegin(); c != n.children.rend(); ++c)
        if (const uint64_t hit = slow_at(all, *c, x, y)) return hit;
    return (n.flags & BOX) && x >= n.box.x && y >= n.box.y && x < n.box.x + n.box.w && y < n.box.y + n.box.h ? number : 0;
}
static void slow_selected(const Simples& all, uint64_t number, std::vector<uint64_t>& out) {
    for (const uint64_t c : all.at(number).children) {
        if (all.at(c).flags & SELECTED) out.push_back(c);
        slow_selected(all, c, out);
    }
}
static void same(const Tree& tree, const Simples& all) {
    using Way = Tree::Way;
    for (const auto& [number, n] : all) {
        const Found f = tree.find(number);
        check(f && f->name == n.name && f->flags == n.flags, "a node");
        check(tree.go(number, Way::parent) == n.parent, "a parent");
        check(tree.go(number, Way::first) == (n.children.empty() ? 0 : n.children.front()) && tree.go(number, Way::last) == (n.children.empty() ? 0 : n.children.back()), "the ends of the children");
        for (size_t i = 0; i < n.children.size(); i++) {
            check(tree.go(n.children[i], Way::next) == (i + 1 < n.children.size() ? n.children[i + 1] : 0), "the next one");
            check(tree.go(n.children[i], Way::before) == (i ? n.children[i - 1] : 0), "the one before");
        }
    }
    for (int i = 0; i < 10; i++) {
        const double x = double(any(100)), y = double(any(100));
        const uint64_t slow = slow_at(all, tree.root, x, y);
        check(tree.at(x, y) == (slow ? slow : tree.root), "the node at a point");
    }
    std::vector<uint64_t> selected;
    slow_selected(all, tree.root, selected);
    check(tree.selected(tree.root) == selected, "what is selected");
}

static void trees() {
    Simples all;
    uint64_t last = 1;
    all[1] = random_node(0);
    const auto some = [&] { return std::next(all.begin(), static_cast<long>(any(all.size())))->first; };
    const auto add = [&](uint64_t parent) {
        all[++last] = random_node(parent);
        auto& c = all[parent].children;
        c.insert(c.begin() + static_cast<long>(any(c.size() + 1)), last);
        return last;
    };
    for (size_t n = any(30); n > 0; n--) add(some());
    Writer w;
    w.put<uint8_t>(1).put(uint64_t{1}).put(uint64_t{0});
    for (const auto& [number, n] : all) put_node(w, number, n);
    for (const auto& [number, n] : all) put_children(w, number, n);
    Tree tree;
    tree.apply(parse(w.out));
    same(tree, all);
    for (int round = 0; round < 10; round++) {
        Writer c;
        c.put<uint8_t>(0).put(uint64_t{1}).put(some());
        std::set<uint64_t> changed, lists, gone;
        for (size_t n = any(5); n > 0; n--) {
            const uint64_t it = some();
            all[it].name += 'y';
            changed.insert(it);
        }
        for (size_t n = any(4); n > 0; n--) {
            const uint64_t parent = some();
            changed.insert(add(parent));
            lists.insert(parent);
        }
        // A node moves, but not under itself.
        for (size_t n = any(3); n > 0; n--) {
            const uint64_t it = some(), to = some();
            bool below = it == 1;
            for (uint64_t up = to; up; up = all[up].parent) below |= up == it;
            if (below) continue;
            std::erase(all[all[it].parent].children, it);
            lists.insert({all[it].parent, to});
            all[it].parent = to;
            all[to].children.push_back(it);
        }
        // One goes, with all below it.
        if (const uint64_t it = some(); it != 1 && any(2)) {
            std::erase(all[all[it].parent].children, it);
            lists.insert(all[it].parent);
            std::vector<uint64_t> out{it};
            while (!out.empty()) {
                const uint64_t n = out.back();
                out.pop_back();
                out.insert(out.end(), all[n].children.begin(), all[n].children.end());
                all.erase(n);
                gone.insert(n);
            }
        }
        for (const uint64_t n : changed)
            if (all.contains(n)) put_node(c, n, all[n]);
        for (const uint64_t n : lists)
            if (all.contains(n)) put_children(c, n, all[n]);
        for (const uint64_t n : gone) c.put<uint8_t>(3).put(n);
        Tree before = tree;
        tree.apply(parse(c.out));
        same(tree, all);
        for (const uint64_t n : gone) check(!tree.find(n) && !tree.go(n, Tree::Way::parent), "a node that is gone");
        // The same bytes with wrong ones in them. All calls must come back.
        for (int i = 0; i < 4; i++) {
            auto bad = c.out;
            for (size_t n = 1 + any(4); n > 0; n--) bad[any(bad.size())] = static_cast<uint8_t>(any(3) ? any(8) : any(256));
            if (any(2)) bad.resize(any(bad.size() + 1));
            try {
                Tree other = before;
                other.apply(parse(bad));
                for (uint64_t n = 0; n <= last; n++) {
                    for (const auto way : {Tree::Way::parent, Tree::Way::next, Tree::Way::before, Tree::Way::first, Tree::Way::last})
                        if (const uint64_t to = other.go(n, way)) check(other.find(to) != nullptr, "a way leads to a node");
                    other.holder(n);
                    other.selected(n);
                }
                other.at(10, 10);
            } catch (const Wrong&) {
            }
        }
    }
}

/// A text stays when its node changes, and goes when the node has none.
static void texts_of_nodes() {
    const auto node = [](uint32_t flags) {
        Writer w;
        w.put<uint8_t>(0).put(uint64_t{1}).put(uint64_t{0});
        put_node(w, 1, {0, {}, flags, {}, "n"});
        return parse(w.out);
    };
    Tree tree;
    Change c = node(TEXT);
    const auto text = std::make_shared<const Text>(Text{0, "a", "\3", {0}});
    c.texts[1] = text;
    c.letters[1] = std::make_shared<const Letters>();
    tree.apply(std::move(c));
    tree.apply(node(TEXT | DISABLED));
    check(tree.find(1)->text == text && tree.find(1)->letters && tree.find(1)->has(DISABLED), "the text stays");
    tree.apply(node(0));
    check(!tree.find(1)->text && !tree.find(1)->letters, "the text goes");
    tree.apply(node(TEXT));
    check(!tree.find(1)->has(TEXT), "no text came");
    for (const std::vector<uint32_t>& rows : {std::vector<uint32_t>{}, {1}, {0, 0}, {0, 2}, {0, 1, 1}}) {
        bool wrong = false;
        try {
            make_text(0, "a", "\3", {reinterpret_cast<const uint8_t*>(rows.data()), rows.size() * 4});
        } catch (const Wrong&) {
            wrong = true;
        }
        check(wrong, "wrong rows");
    }
}
/// Two nodes that are each the child of the other, and one that is its own child many times.
static void circles() {
    Writer w;
    w.put<uint8_t>(1).put(uint64_t{1}).put(uint64_t{0});
    for (uint64_t n = 1; n <= 2; n++) put_node(w, n, {0, {}, SELECTED, {}, ""});
    put_children(w, 1, {0, {2, 2, 2, 1}, 0, {}, ""});
    put_children(w, 2, {0, {1, 1, 2}, 0, {}, ""});
    Tree tree;
    tree.apply(parse(w.out));
    tree.at(1, 1);
    check(tree.selected(1).size() <= 10'000 && tree.holder(2) == 0, "a circle has an end");
}

int main(int count, char** words) {
    const uint64_t first = count > 1 ? std::strtoull(words[1], nullptr, 10) : std::random_device{}();
    const int rounds = count > 2 ? std::atoi(words[2]) : 3000;
    letters();
    texts_of_nodes();
    circles();
    for (int i = 0; i < rounds; i++) {
        dice.seed(seed = first + static_cast<uint64_t>(i));
        texts();
        bad_text();
        trees();
    }
    std::printf("ok, %d rounds from the seed %llu\n", rounds, static_cast<unsigned long long>(first));
}
