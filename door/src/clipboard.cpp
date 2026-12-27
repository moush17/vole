// The clipboard of Windows, and what falls onto a window. All bytes go to Elixir as they are, because they come from another program: lib/vole/clipboard/windows.ex checks them.
#include "thread.h"
#include "window.h"
#include <ole2.h>
#include <algorithm>
#include <vector>

namespace {
/// Vole.Clipboard takes only the first names of a program that has thousands.
constexpr size_t NAMES = 64;

/// Holds the clipboard open. Another program can have it for a moment.
struct Open {
    bool it = false;
    explicit Open(HWND hwnd) {
        for (int i = 0; i < 20 && !it; i++) {
            if (i) Sleep(10);
            it = OpenClipboard(hwnd) != 0;
        }
    }
    ~Open() {
        if (it) CloseClipboard();
    }
    Open(const Open&) = delete;
    Open& operator=(const Open&) = delete;
};

/// A format as {number, name}. Only a registered one has a name, and the number of such a format is another one after each start of Windows.
Term format_term(Env env, UINT id) {
    wchar_t name[256];
    char utf8[1024];
    const int n = id >= 0xC000 ? GetClipboardFormatNameW(id, name, 256) : 0;
    const int size = n > 0 ? WideCharToMultiByte(CP_UTF8, 0, name, n, utf8, sizeof utf8, nullptr, nullptr) : 0;
    return nif::tuple(env, {nif::number(env, id), nif::binary(env, utf8, size)});
}
/// A number of the four formats that hold plain memory, or a name.
UINT format_of(Env env, Term t) {
    int64_t id;
    if (enif_get_int64(env, t, &id)) {
        if (id != CF_DIB && id != CF_UNICODETEXT && id != CF_HDROP && id != CF_DIBV5) throw Bad{};
        return static_cast<UINT>(id);
    }
    const UINT made = RegisterClipboardFormatW(wide(nif::bytes(env, t)).c_str());
    if (!made) throw Bad{};
    return made;
}

/// The bytes of a memory of Windows, or the name of what is wrong with it. Windows can say a size that is a little larger than what the program wrote.
Term bytes_of(Env env, HGLOBAL memory, uint64_t limit) {
    const SIZE_T size = GlobalSize(memory);
    if (size > limit) return nif::atom(env, "too_large");
    const void* const from = size ? GlobalLock(memory) : nullptr;
    if (!from) return nif::atom(env, "empty");
    const Term t = nif::binary(env, from, size);
    GlobalUnlock(memory);
    return t;
}

// The window thread only uses these. A person drags one thing at a time.
/// The window that the thing is over.
HWND over = nullptr;
/// The format that Elixir wants from it, 0 for none, and how much of it.
UINT wanted = 0;
uint64_t most = 0;
/// The largest limit of Vole.Clipboard. `wanted` and `most` come as a message, which any program can send.
constexpr int64_t MOST = 256'000'000;

/// The formats of a thing that a person drags.
Term formats_of(Env env, IDataObject* data) {
    std::vector<Term> all;
    IEnumFORMATETC* list = nullptr;
    if (data && SUCCEEDED(data->EnumFormatEtc(DATADIR_GET, &list)) && list) {
        FORMATETC f{};
        for (size_t i = 0; i < NAMES && list->Next(1, &f, nullptr) == S_OK; i++) {
            if (f.ptd) CoTaskMemFree(f.ptd);
            if (f.tymed & TYMED_HGLOBAL) all.push_back(format_term(env, f.cfFormat));
        }
        list->Release();
    }
    return enif_make_list_from_array(env, all.data(), static_cast<unsigned>(all.size()));
}

/// Where a window takes what falls. Windows calls it on the window thread.
// shortcut: the program that the thing comes from answers some of these calls, and when it hangs, the window thread waits for it. Frames go on, but no window gets a message.
// An own thread for the data needs IDataObjectAsyncCapability: use it when this happens to someone.
class Target final : public IDropTarget {
    std::atomic<ULONG> count{1};
    const HWND hwnd;
    const ErlNifPid to;
    POINTL last{};

    DWORD answer(DWORD allowed) const { return over == hwnd && wanted ? allowed & DROPEFFECT_COPY : DROPEFFECT_NONE; }
    /// 0 it left, 1 it came, 2 it moved, 3 it fell. The place is that of the inside.
    template <class F> void tell(WPARAM what, POINTL at, F more) const {
        POINT p{at.x, at.y};
        ScreenToClient(hwnd, &p);
        nif::send(to, [&](Env e) {
            return nif::tuple(e, {nif::atom(e, "window"), nif::number(e, reinterpret_cast<uint64_t>(hwnd)), nif::number(e, DROP), nif::number(e, what), nif::integer_term(e, MAKELPARAM(p.x, p.y)), more(e)});
        });
    }
    static Term nothing(Env e) { return nif::number(e, 0); }

public:
    Target(HWND of, const ErlNifPid& process) : hwnd(of), to(process) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** it) override {
        if (!it) return E_POINTER;
        *it = id == IID_IUnknown || id == IID_IDropTarget ? this : nullptr;
        if (!*it) return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++count; }
    ULONG STDMETHODCALLTYPE Release() override {
        const ULONG left = --count;
        if (!left) delete this;
        return left;
    }
    HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD, POINTL at, DWORD* effect) override {
        over = hwnd;
        wanted = 0;
        last = at;
        tell(1, at, [&](Env e) { return formats_of(e, data); });
        *effect = DROPEFFECT_NONE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL at, DWORD* effect) override {
        // Windows also calls it when nothing moved.
        if (at.x != last.x || at.y != last.y) tell(2, last = at, nothing);
        *effect = answer(*effect);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragLeave() override {
        over = nullptr;
        tell(0, last, nothing);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD, POINTL at, DWORD* effect) override {
        *effect = answer(*effect);
        FORMATETC f{static_cast<CLIPFORMAT>(wanted), nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
        STGMEDIUM m{};
        const bool got = *effect && data && SUCCEEDED(data->GetData(&f, &m));
        tell(3, at, [&](Env e) { return got && m.tymed == TYMED_HGLOBAL ? nif::tuple(e, {nif::number(e, wanted), bytes_of(e, m.hGlobal, most)}) : nothing(e); });
        if (got) ReleaseStgMedium(&m);
        else *effect = DROPEFFECT_NONE;
        over = nullptr;
        return S_OK;
    }
};

/// The window station of this process is that of the person, or nobody knows.
bool station_of_person() {
    wchar_t name[256]{};
    return !GetUserObjectInformationW(GetProcessWindowStation(), UOI_NAME, name, sizeof name - sizeof *name, nullptr) || _wcsicmp(name, L"WinSta0") == 0;
}
} // namespace

IDropTarget* take_drops(HWND hwnd, const ErlNifPid& to) {
    // It starts COM for the window thread, which lives until the BEAM ends.
    static const HRESULT ole = OleInitialize(nullptr);
    if (FAILED(ole)) return nullptr;
    Target* const target = new Target(hwnd, to);
    if (SUCCEEDED(RegisterDragDrop(hwnd, target))) return target;
    target->Release();
    return nullptr;
}
void end_drops(HWND hwnd, IDropTarget* target) {
    if (!target) return;
    RevokeDragDrop(hwnd);
    target->Release();
}
void accept_drop(HWND hwnd, uint64_t format, int64_t limit) {
    if (over != hwnd) return;
    wanted = format <= 0xFFFF ? static_cast<UINT>(format) : 0;
    most = static_cast<uint64_t>(std::clamp<int64_t>(limit, 0, MOST));
}
void test_drop(IDropTarget* target, uint64_t step, int64_t place) {
    // Never the clipboard of a person.
    if (!target || station_of_person()) return;
    const POINTL at{static_cast<int16_t>(place), static_cast<int16_t>(place >> 16)};
    DWORD effect = DROPEFFECT_COPY;
    IDataObject* data = nullptr;
    if (step == 0) target->DragLeave();
    if (step == 2) target->DragOver(0, at, &effect);
    if ((step == 1 || step == 3) && SUCCEEDED(OleGetClipboard(&data)) && data) {
        if (step == 1) target->DragEnter(data, 0, at, &effect);
        else target->Drop(data, 0, at, &effect);
        data->Release();
    }
}

std::wstring wide(Bytes utf8) {
    if (utf8.empty()) return {};
    if (utf8.size() > INT32_MAX) throw Bad{};
    const char* from = reinterpret_cast<const char*>(utf8.data());
    const int size = static_cast<int>(utf8.size()), n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, from, size, nullptr, 0);
    if (n <= 0) throw Bad{};
    std::wstring s(n, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, from, size, s.data(), n);
    return s;
}

Term clipboard_formats(Env env, const Term*) {
    // Without opening it, so nobody waits.
    std::vector<UINT> ids(std::clamp(CountClipboardFormats() + 8, 8, 0x10000));
    UINT n = 0;
    if (!GetUpdatedClipboardFormats(ids.data(), static_cast<UINT>(ids.size()), &n)) n = 0;
    std::vector<Term> all;
    for (size_t i = 0; i < std::min<size_t>(n, NAMES); i++) all.push_back(format_term(env, ids[i]));
    return enif_make_list_from_array(env, all.data(), static_cast<unsigned>(all.size()));
}

Term clipboard_read(Env env, const Term* a) {
    const HWND hwnd = reinterpret_cast<HWND>(nif::positive(env, a[0]));
    const uint64_t limit = nif::positive(env, a[2]);
    std::vector<std::pair<UINT, Term>> formats;
    Term one, rest = a[1];
    while (enif_get_list_cell(env, rest, &one, &rest)) formats.emplace_back(format_of(env, one), one);
    const Open open(hwnd);
    if (!open.it) return nif::atom(env, "busy");
    for (const auto& [format, name] : formats) {
        // Another program can make its bytes only now. Windows waits 30 s for it.
        const HANDLE memory = IsClipboardFormatAvailable(format) ? GetClipboardData(format) : nullptr;
        if (!memory) continue;
        const Term t = bytes_of(env, memory, limit);
        return enif_is_binary(env, t) ? nif::tuple(env, {name, t}) : t;
    }
    return nif::atom(env, "empty");
}

Term clipboard_write(Env env, const Term* a) {
    struct Free {
        void operator()(void* memory) const { GlobalFree(memory); }
    };
    const HWND hwnd = reinterpret_cast<HWND>(nif::positive(env, a[0]));
    std::vector<std::pair<UINT, std::unique_ptr<void, Free>>> all;
    Term one, rest = a[1];
    while (enif_get_list_cell(env, rest, &one, &rest)) {
        const Term* pair;
        int n;
        if (!enif_get_tuple(env, one, &n, &pair) || n != 2) throw Bad{};
        const UINT format = format_of(env, pair[0]);
        const Bytes b = nif::bytes(env, pair[1]);
        std::unique_ptr<void, Free> memory(GlobalAlloc(GMEM_MOVEABLE, std::max<size_t>(b.size(), 1)));
        void* const to = memory ? GlobalLock(memory.get()) : nullptr;
        if (!to) return nif::atom(env, "no_memory");
        std::copy(b.begin(), b.end(), static_cast<uint8_t*>(to));
        GlobalUnlock(memory.get());
        all.emplace_back(format, std::move(memory));
    }
    if (all.empty()) throw Bad{};
    const Open open(hwnd);
    if (!open.it || !EmptyClipboard()) return nif::atom(env, "busy");
    for (auto& [format, memory] : all) {
        if (!SetClipboardData(format, memory.get())) return nif::atom(env, "no_memory");
        // It belongs to Windows now.
        (void)memory.release();
    }
    return nif::atom(env, "ok");
}
