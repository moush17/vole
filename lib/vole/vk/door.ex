defmodule Vole.Vk.Door do
  @moduledoc """
  The native part (`door/src`): one DLL that this BEAM loads. All numbers are 64-bit, and addresses are plain numbers.
  `mix compile` builds it into `priv` of the build folder. `VOLE_DOOR` names another file (without `.dll`).
  A wrong address ends this BEAM, as in C.
  """
  @on_load :load
  @doc false
  def load do
    case :os.type() do
      {:win32, _} ->
        file = System.get_env("VOLE_DOOR") || Application.app_dir(:vole, "priv/door")
        with {:error, {_, text}} <- :erlang.load_nif(String.to_charlist(file), 0) do
          missing("the native part of Vole did not load: #{text} Build it with \"mix compile --force\", or \"mix deps.compile vole --force\" in a program that uses Vole.")
        end
      # shortcut: the door is for Windows only. Linux needs another window thread, and the rest of Vk works there now.
      _ -> missing("the native part of Vole is for Windows only")
    end
  end
  # An error here would give the callers only "the module is not available". So the module loads, and each call says the reason.
  defp missing(why), do: :persistent_term.put(__MODULE__, why)

  @doc "Loads Vulkan. Returns the address of `vkGetInstanceProcAddr`, or 0 when the PC has no Vulkan."
  def library, do: off()

  @doc """
  Makes calls in order. `calls` holds `<<address::64, pattern::32, place of the arguments::32>>` for each call. The pattern is
  the number of whole arguments, plus 256 for each `float` after them, plus 65536 for a call that uses a queue (`share_queue/1`).
  `places` holds `<<at::32, target::32>>`: the door writes the address of byte `target` at byte `at` first.
  Returns `{results, bytes}`: 8 bytes of result for each call, and the bytes after the calls.
  """
  def play(_calls, _bytes, _places), do: off()

  @doc """
  With 1, the frame thread and the calls of `play/3` that use a queue take turns, because the device has one queue for all of them. With 0, they do not.
  A turn is one call of Vulkan. `Vole.Screen.open/3` sets it.
  """
  def share_queue(_on), do: off()

  @doc "Memory of `size` zero bytes that never moves, 1 GB at most: `{keep, address}`. It is free again when no process holds `keep`."
  def hold(_size), do: off()
  @doc "Reads `size` bytes at an address, for example of mapped memory of the card."
  def peek(_address, _size), do: off()
  @doc "Writes a binary at an address."
  def poke(_address, _bytes), do: off()

  @doc """
  `{user_data, messenger, report, memory}`: addresses for Vulkan's callback fields. The process gets
  `{:vulkan, severity, types, id, text}`, `{:vulkan_report, flags, layer, text}` and `{:vulkan_memory, bytes}`.
  """
  def listen(_pid), do: off()
  @doc "`{ticks, ticks for each second}` of the clock that the frame thread uses."
  def clock, do: off()

  @doc """
  Gives the frame thread an order. The rules are at the top of `door/src/frame.h`. The process gets `{:frame, what, id, result}`:
  `:released` (the lists are free), `:asleep` (the last motion ended), `:slow` (Windows refused the priority of a game) or `:stopped` (a result of Vulkan ended the order).
  """
  def frame_order(_pid, _bytes), do: off()
  @doc "Takes the order away. `:ok` when neither the thread nor the card uses it. After 2 s without that `{:busy, step}`, with what the thread waits for: `:refresh`, `:acquire`, `:fence`, `:submit`, `:present`, `:last_fences` or `:order`."
  def frame_stop, do: off()

  @doc "Opens a window: `{hwnd, hinstance}`. The process gets `{:window, hwnd, message, wparam, lparam}` with the numbers of Windows."
  def window_open(_pid, _title, _x, _y, _w, _h, _show), do: off()
  @doc "Puts a message into the queue of the window. 0x8001 closes the window for real. 0x8002 is not allowed, see `mouse_lock/3`."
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

  # Only for tests.
  def test_echo(_pattern), do: off()
  def test_echoed, do: off()
  def test_layouts, do: off()
  def test_sleep(_ms), do: off()
  def test_mouse(_keep, _dx, _dy, _n), do: off()
  def test_lost, do: off()

  # Not `raise`: the type checker would then warn in each caller.
  defp off, do: :erlang.nif_error(%RuntimeError{message: :persistent_term.get(__MODULE__)})
end
