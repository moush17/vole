defmodule Vole.Vk.Door do
  @moduledoc """
  The native part (`door/src`): one library that this BEAM loads. All numbers are 64-bit, and addresses are plain numbers.
  `mix compile` puts it into `priv` of the build folder. `VOLE_DOOR` names another file (without `.dll` or `.so`).
  A wrong address ends this BEAM, as in C.
  """
  @on_load :load
  @elsewhere "this call is not for this system"
  @ext if match?({:win32, _}, :os.type()), do: ".dll", else: ".so"
  @again "Make it again with \"mix compile --force\", or with \"mix deps.compile vole --force\" in a program that uses Vole. Then make the release again, if this is one."
  @doc false
  def load do
    if :os.type() in [{:win32, :nt}, {:unix, :linux}] do
      own = System.get_env("VOLE_DOOR")
      file = own || Application.app_dir(:vole, "priv/door")
      again = if own, do: "VOLE_DOOR names this file.", else: @again
      case damaged?(file) || :erlang.load_nif(String.to_charlist(file), 0) do
        true -> missing("the native part of Vole is damaged, so it was not loaded: #{file}. " <> again)
        # Only the calls for Wayland stay the ones below, on Windows.
        :ok -> missing(@elsewhere)
        {:error, {_, text}} ->
          # With an error the module does not load, and the old one goes on.
          if :persistent_term.get(__MODULE__, nil) == @elsewhere, do: {:error, "this BEAM works with another native part of Vole. Start the program again. #{text}"}, else: missing("the native part of Vole did not load: #{text}. " <> again)
      end
    else
      missing("the native part of Vole is for Windows and Linux only")
    end
  end
  # A built door (door/built.exs) has its MD5 beside it. The build compared the SHA-256, so this finds only a file that changed on this disk.
  # It is MD5 because that is in the BEAM itself. In a release, :crypto can load after this module.
  defp damaged?(file) do
    with {:ok, md5} <- File.read(file <> @ext <> ".md5"), {:ok, bytes} <- File.read(file <> @ext), do: :erlang.md5(bytes) != md5, else: (_ -> false)
  end
  # An error here would give the callers only "the module is not available". So the module loads, and each call says the reason.
  defp missing(why), do: :persistent_term.put(__MODULE__, why)

  @doc "Loads Vulkan. Returns the address of `vkGetInstanceProcAddr`, or 0 when the PC has no Vulkan."
  def library, do: off()

  @doc """
  The address of a function of the system for `play/3`, or 0. The libraries are `user32 shell32 dwmapi shcore advapi32 gdi32 xinput1_4 xinput9_1_0 winmm` on Windows and `libc` on Linux,
  so no program loads a file by this. A function with no argument gets one extra 0, which is right for the calling rules of x64 only. A result of the kind `int` fills only the low 32 bits.
  """
  def symbol(_library, _name), do: off()

  @doc """
  Makes calls in order. `calls` holds `<<address::64, pattern::32, place of the arguments::32>>` for each call. The pattern is
  the number of whole arguments, plus 256 for each `float` after them, plus 65536 for a call that uses a queue (`share_queue/2`),
  plus the bits of `door/src/cards.h` that say what a call of Vulkan makes and ends. With them, a call for a device, a queue or an instance that is gone is an `ArgumentError`, and no call of the list runs.
  `places` holds `<<at::32, target::32>>`: the door writes the address of byte `target` at byte `at` first.
  Returns `{results, bytes}`: 8 bytes of result for each call, and the bytes after the calls.

  On a card of `card_own/1`, such as the one of `Vole`, an object ends once: a second `vkDestroy...` or `vkFreeMemory` for it is no call, has the result 0, and no log says it. The validation layer does not see it either.
  The door knows an object from the call that made it, in each process. It does not know what another library made on this device, what a call without these bits made, or a pipeline whose
  `vkCreateRayTracingPipelinesKHR` was deferred. Their end does nothing here, so they stay until the device goes, or that library ends them itself.
  """
  def play(_calls, _bytes, _places), do: off()

  @doc """
  With 1, the frame threads and the calls of `play/3` that use a queue take turns, because they share one queue. With 0, they do not.
  A turn is one call of Vulkan. The calls for the queue `alone` take no turns: no frame thread uses that one. 0 is no such queue. `Vole.Screen.open/1` sets both.
  """
  def share_queue(_on, _alone), do: off()

  @doc """
  Each instance that the calling process makes from now on belongs to it, with its devices and all that is made on them. `loader` is what `library/0` gave.
  When the process is dead, or when it asks for it, `card_end/1` ends all of that.
  """
  def card_own(_loader), do: off()
  @doc "The functions that end what the calls on an instance or a device make: 8 bytes for each, in the order of `Vole.Vk.Call.ends/0`. `Vole.Vk.Call.bind/2` sets them."
  def card_functions(_card, _bytes), do: off()
  @doc "The calling process works on the cards of the process `owner`, which do not end before it is dead. An `ArgumentError` when they are gone, or when their end began."
  def card_use(_owner), do: off()
  @doc "The processes that are dead and whose cards are still there, without those of `card_leave/1`."
  def card_left, do: off()
  @doc """
  Ends the cards of the process `owner`, which is dead or the caller. `:ok` when nothing is left. `{:users, pids}` are the processes of `card_use/1` that are alive: end them and ask again.
  After 2 s without an end `{:busy, step}`, with what it waits for: `:call` (a call of Vulkan that runs), a step of `frame_stop/1`, or at once `:another_end`. Then ask again too.
  `:left` after `card_leave/1`. It does not wait for a list of calls that is only for a device of somebody else. When the driver hangs, it can take for ever.
  While it runs, the caller gets the messages of `listen/1`.
  """
  def card_end(_owner), do: off()
  @doc """
  Gives up the cards of the process `owner`, which is dead: they stay in memory and hold up no new card. False when nothing is there any more.
  Do not close their windows after it, because a `card_end/1` that hangs can go on later.
  """
  def card_leave(_owner), do: off()

  @doc "Memory of `size` zero bytes that never moves, 1 GB at most: `{keep, address}`. It is free again when no process holds `keep`."
  def hold(_size), do: off()
  @doc "The size of the memory of `hold/1` that starts at this address. Another address ends the BEAM."
  def held(_address), do: off()
  @doc "Reads `size` bytes at an address, for example of mapped memory of the card."
  def peek(_address, _size), do: off()
  @doc "Writes a binary at an address."
  def poke(_address, _bytes), do: off()

  @doc """
  `{user_data, messenger, report, memory}`: addresses for Vulkan's callback fields. The process gets
  `{:vulkan, severity, types, id, text}`, `{:vulkan_report, flags, layer, text}` and `{:vulkan_memory, bytes}`.
  """
  def listen(_pid), do: off()
  @doc "`{ticks, ticks for each second}` of the clock that the frame threads use."
  def clock, do: off()

  @doc """
  Gives the frame thread of the window an order. Each window has a thread of its own, and its first order starts it. A second order takes the place of the first one.
  The rules are at the top of `door/src/frame.h`. The door does not look if the window is there. The process gets `{:frame, what, id, result}`:
  `:released` (the lists are free), `:asleep` (the last motion ended), `:slow` (Windows refused the priority of a game) or `:stopped` (a result of Vulkan ended the order).
  `id` is the number in the order, and nothing else names the window. So a process gives each order for any of its windows another number.
  """
  def frame_order(_hwnd, _pid, _bytes), do: off()
  @doc "Asks the frame thread of an open window for one beat, see `Vole.beat/1` and `door/src/frame.h`: `:ok`, or `:gone` when the window is not open. `periods` has the microseconds of a refresh for each screen, 64 bits each."
  def frame_beat(_hwnd, _pid, _name, _periods), do: off()
  @doc "Takes the order of the window away. `:ok` when neither its thread nor the card uses it, also when the window is gone or never had an order. After 2 s without that `{:busy, step}`, with what the thread waits for: `:refresh`, `:acquire`, `:fence`, `:submit`, `:present`, `:last_fences` or `:order`."
  def frame_stop(_hwnd), do: off()

  @doc """
  Opens a window: `{hwnd, hinstance}`. The process gets `{:window, hwnd, message, wparam, lparam}` with the numbers of Windows.
  On Linux it is `{wl_surface, wl_display}` of a window with Wayland, or `{0, why}` with a text. The place and `show` count for nothing there, and `door/src/window.h` has the messages that Windows does not have.
  """
  def window_open(_pid, _title, _x, _y, _w, _h, _show), do: off()
  @doc """
  Opens a window that belongs to the window `parent` of this BEAM: it stays in front of it, and it ends with it. The answer is that of `window_open/7`.
  `kind` is `:popup` (no frame, for a menu) or `:child`. `bytes` are `<<w::32, h::32, x::signed-32, y::signed-32, aw::32, ah::32, side::32, title::binary>>`, little-endian.
  The size is that of the inside, in real pixels. On Windows x and y are the place on the screen, and `aw`, `ah` and `side` count for nothing.
  On Linux x and y count from the inside of `parent`. A popup goes beside the rectangle x, y, aw, ah there: `side` is 0 below, 1 above, 2 right, 3 left.
  A press outside of the popup closes it on Linux: the process gets the message 0x0010, and answers with 0x8001.
  """
  def window_child(_pid, _parent, _kind, _bytes), do: off()
  @doc "Only on Linux: `{width, height}` of the inside of the window in real pixels, `{0, 0}` when the window or the compositor is gone."
  def window_size(_window), do: off()
  @doc """
  Only on Linux: the objects of Wayland that belong to the door, and what the compositor offers. `:gone` when the window or the compositor is gone.
  `%{registry:, compositor:, base:, surface:, toplevel:, decoration:, role:, seat:, pointer:, keyboard:, shm:, serial:, bar:, globals: [{number, name, version}]}`. An object that is not there is nil.
  `serial` is the number of the last press of a key, a button or a finger, and `bar` the height of the title bar of 0x8013.
  """
  def wayland_objects(_window), do: off()

  @doc """
  Only on Linux: sends a request of a Wayland protocol. `door/src/protocols.h` has the protocols. All windows share one connection, and `window` only names it.
  `arguments` has whole numbers, objects, binaries for text and arrays, nil, `{:fixed, number}`, `{:fd, number}` and `{:new, interface}`. The descriptor stays yours: close it after the call.
  `wl_registry.bind` takes `[number, name, version, {:new, name}]`.

  The answer is `:ok`, `{:ok, new_object}`, or `:gone` when an object, the window or the compositor is gone, or the window thread takes longer than 2 s.
  A request that does not fit its protocol is an `ArgumentError`, because the compositor would end the connection. The door does not know the order that a protocol asks for: an error there ends all windows.
  It is also an `ArgumentError` to end an object of the door, or to commit the surface of a window.

  The process that made an object gets its events as `{:wayland, object, interface, event, arguments}`, and so does the process of each window for `wl_registry`.
  The process that made the `wl_surface` under the pointer gets the events of `wl_pointer` there too, and the window hears nothing of them.
  There a fixed number is a float, a missing object or text is nil, and a descriptor is a number that this process must close.
  When the process ends before it reads such an event, the descriptor stays open until the BEAM ends.
  The door ends an object of a process that is gone at its next event. After you end an object, remove its events that still wait in your mailbox, because a new object can get its number.
  """
  def wayland(_window, _object, _request, _arguments), do: off()

  @doc """
  Puts a message into the queue of the window. 0x8001 closes the window for real. 0x8002 is not allowed, see `mouse_lock/3`.
  The last message of a window is 0x0002. A new window can have the same name, so drop each message of a window that you closed until that one comes, and close it only one time.

  On Linux, 0x8011 gives the inside of the window the width `wparam` and the height `lparam` in real pixels.
  0x8013 gives it a title bar of `wparam` units, at most 256, which the program draws in a surface of its own over the inside. The compositor then takes the bar as a part of the window, and the sizes here stay those of the inside. 0 is none.
  With 1 in `lparam` the inside of a normal window keeps its height. With 0, the last size of the compositor counts again, with the new bar in it.
  From the window, 0x8013 says that the compositor draws no frame (`wparam` 1, or 2 when it never will) or that it does (0). `lparam` is the sum of what it can do: 1 a menu for the window, 2 maximize, 4 fullscreen, 8 minimize.
  0x800B gives it another pointer. `wparam` is 0 for none, up to 34 a `shape` of `wp_cursor_shape_device_v1`, and above 0xFFFF a `wl_buffer` that the caller made. The door then ends the buffer. It ignores the numbers between them.
  For a buffer, `lparam` is `<<h::16, w::16, y::16, x::16>>` as a number: the size and the tip x, y in units of the surface.

  On Windows, `door/src/window.h` has the numbers that Windows does not have. Those that a program sends:

  | Message | What |
  |---|---|
  | 0x8006 | the IME. `wparam`: 1 the program draws the draft, 0 no IME, 2 write the draft, 3 drop it, 4 the caret is at `lparam`, `<<h::16, w::16, y::16, x::16>>` as a number |
  | 0x8007 | `wparam`: 1 a finger comes as a finger, 0 as the mouse |
  | 0x8009 | the person moves the window (`wparam` 2) or changes its size (10 to 17, the places of `WM_NCHITTEST`), while the left button is down that went down in this window |
  | 0x800A | the smallest inside in `wparam` and the largest in `lparam`, `<<h::32, w::32>>` as a number. 0 is no limit. Not for a popup |
  | 0x800B | the handle of the cursor over the inside, 0 hides the pointer. `lparam`: 1 the window ends the cursor later, 0 it does not |
  | 0x800C | 1 no frame, 0 a frame |
  | 0x800F | after 0x800E with 1: the number of the format that may fall here, 0 for none, and in `lparam` the largest number of bytes, 256 MB at most |
  | 0x8012 | the handle of the small icon, or with 1 in `lparam` of the large one, 0 for that of the system. The window ends it later |

  With `SendMessageW`, the answer of 0x800B and 0x8012 is 1. When it is 0, the window is gone and the handle still belongs to the caller.

  After 0x8006 with 1, the process gets the start (0x010D) and the end (0x010E) of a draft, and `{:window, hwnd, 0x010F, flags, 0, {text, draft, attributes, clauses, cursor}}`:
  the bytes of `ImmGetCompositionStringW`, with the texts in UTF-16. `cursor` is -1 when there is none.
  A button that goes down writes an open draft first.
  After 0x8007 with 1, it gets 0x8007 for a finger. `wparam` is its number, plus 2^32 times 0 up, 1 down, 2 move or 3 taken away by the system. `lparam` is the place, as for the mouse.
  It always gets 0x8008 when the window is now normal (`wparam` 0), maximized (1), fullscreen (2) or minimized (3), and 0x800D when a setting of Windows (1) or the monitors (2) changed.
  When a person drags something over the window, it gets `{:window, hwnd, 0x800E, what, place, more}`: 1 it came, with the formats as in `clipboard_formats/0`, 2 it moved, 0 it left,
  3 it fell, with `{format, bytes}`. In place of the bytes is `:too_large` or `:empty`, and `more` is 0 when nothing came.
  """
  def window_post(_hwnd, _message, _wparam, _lparam), do: off()

  @doc """
  Gives the mouse to the window: the pointer hides and stays inside, and the moves of the mouse go into the input block, as sums of whole counts.
  `keep` is the term of `hold/1`, with at least 56 bytes, or 0 to end it. `pid` is the owner of the lock. All numbers are little-endian, and only the sums are not Elixir's:

  | Place | What |
  |---|---|
  | 0 | the write number: add 1 before you change something from place 24 on, and add 1 after it. Odd is "in work". Never go back to an old number |
  | 8, 16 | the sum in x and in y, signed. Read them with `peek/2` |
  | 24, 32 | the lowest and the highest sum of x, signed. The sum stops there. With the lowest one above the highest one, nothing stops it. New limits count from the next move on |
  | 40, 48 | the same for y |
  | 56 | the program's part: any numbers that its shaders need |

  An order for the frame thread can name the block, and then each frame gets its numbers with no Elixir in it (`Vole.Screen.show/4`).
  New memory holds zeros, and with the limits 0 and 0 the sums stay 0. So write the limits first, and one process only writes the block.
  The process of the window gets `{:window, hwnd, 0x8002, 1 or 0, 0}` at each start and each end. The lock starts only when the window is in front,
  and not while someone holds the title bar or a border. It ends when the window loses the focus or closes, and at the next move after its owner ended. `:gone` when this BEAM has no such window.
  """
  def mouse_lock(_hwnd, _keep, _pid), do: off()

  @doc "Only on Windows: the first 64 formats of the clipboard, as `{number, name}`. The name is empty for a format of Windows itself. It never waits."
  def clipboard_formats, do: off()
  @doc """
  Only on Windows: `{format, bytes}` of the first of these formats that the clipboard has, or `:empty`, `:too_large` (more than `limit` bytes) or `:busy`.
  A format is the number 8, 13, 15 or 17 (`CF_DIB`, `CF_UNICODETEXT`, `CF_HDROP`, `CF_DIBV5`), or a name. It can wait 30 s for the program that has the bytes. The end of the bytes can be zeros that Windows added.
  """
  def clipboard_read(_hwnd, _formats, _limit), do: off()
  @doc "Only on Windows: puts a list of `{format, bytes}` into the clipboard, in place of what was there. `:ok`, `:busy` when another program holds the clipboard, or `:no_memory` when Windows has no room for the bytes."
  def clipboard_write(_hwnd, _all), do: off()

  @doc """
  Only on Windows: the screen readers. The window has a copy of its tree in the door from now on, and `pid` hears the door:
  `{:access, :asked}` when a reader asks and no tree is there, and `{:access, number, what}` when it wants something from the node with this number.
  `what` is `:press`, `:focus`, `:show`, `{:value, number}`, `{:select, {from, to}}` or `{:text, text}`. All of it comes from another program.
  """
  def access_open(_hwnd, _pid), do: off()
  @doc "Only on Windows: the tree of the window goes, and a reader hears that the window is gone."
  def access_close(_hwnd), do: off()
  @doc """
  Only on Windows: a new tree, or what changed in it. `nodes` are the bytes for `parse` in `door/src/tree.h`. `texts` has `{number, first, text, marks, rows}` with 32 bits for each row,
  `letters` has `{number, bytes}` with `<<from::32, to::32, x::float-32, y::float-32, w::float-32, h::float-32>>` for each letter, both counted from the start of the part.
  `events` has `<<kind::8, number::64>>` for each, with the kinds of `Tell` in `door/src/access.cpp`. All numbers are little-endian. `:gone` when the window has no copy.
  """
  def access_update(_hwnd, _nodes, _texts, _letters, _events), do: off()
  @doc "Only on Windows: a reader says this text."
  def access_say(_hwnd, _text), do: off()
  @doc "Only on Windows: true when no reader asked for `ms` milliseconds and none listens. Then all trees go, and the next question sends `{:access, :asked}` again."
  def access_quiet(_ms), do: off()

  # Only for tests.
  # With 0, the number of objects that readers and the door hold, for any window (with 1 as the number, only the ranges). With 1, `SetFocus` of a node. With 2, the window acts as if it has the keyboard (1) or not (0). With 3, four threads call all methods so many times. With 4, the door acts as if nobody listens (1) or not (0). With 5, the name of the desktop of this program.
  def test_access(_hwnd, _what, _number), do: off()
  def test_echo(_pattern), do: off()
  def test_echoed, do: off()
  def test_layouts, do: off()
  def test_sleep(_ms), do: off()
  def test_mouse(_keep, _dx, _dy, _n), do: off()
  # `:gone` when the window has no frame thread.
  def test_lost(_hwnd), do: off()

  # Not `raise`: the type checker would then warn in each caller.
  defp off, do: :erlang.nif_error(%RuntimeError{message: :persistent_term.get(__MODULE__)})
end
