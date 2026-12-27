defmodule Vole.Typing.Windows do
  @moduledoc false
  # The input method of Windows (IMM32). `Vole.Vk.Door.window_post/4` has the message 0x8006 and what comes back.
  import Bitwise
  alias Vole.{Event, Typing}
  alias Vole.Vk.Door

  # GCS_COMPSTR, GCS_COMPATTR, GCS_COMPCLAUSE and GCS_CURSORPOS. GCS_RESULTSTR.
  @draft 0xB8
  @result 0x800
  # A longer part is not from a person.
  @most 0x10000

  # `on`: does the program draw the draft? nil: Windows draws it, as at the start. `taken`: the scan codes of the keys that went down for the input method.
  def new, do: %{opts: nil, shown: {"", [], {0, 0}}, on: nil, caret: nil, taken: MapSet.new()}

  # Each window has an input method of its own.
  def own, do: Map.keys(new())
  def window(message, _), do: elem(message, 1)
  def closed(all, _), do: all

  def ready(state, _, _), do: state

  # shortcut: Windows gets no text and no kind, because only the newer interface of it (TSF) takes them. A password has no input method, as in the fields of Windows.
  def set(state, opts) do
    on = opts != nil and opts.kind != :password
    caret = if on and opts.caret, do: opts.caret, else: state.caret
    {[], if(on != state.on, do: [{if(on, do: 1, else: 0), 0}], else: []) ++ if(caret != state.caret, do: [{4, pack(caret)}], else: []), %{state | opts: opts, on: on, caret: caret}}
  end

  defp pack({x, y, w, h}) do
    <<l::signed-64>> = <<h::16, w::16, y::16, x::16>>
    l
  end

  def run(requests, _, hwnd), do: for({w, l} <- requests, do: Door.window_post(hwnd, 0x8006, w, l))

  def event(state, {:window, hwnd, 0x010D, _, _}, hwnd), do: {[], [], state}
  def event(state, {:window, hwnd, 0x010E, _, _}, hwnd), do: change(state, Typing.nothing())
  def event(state, {:window, hwnd, 0x010F, flags, _, {result, draft, attributes, clauses, cursor}}, hwnd) do
    cond do
      # Only the reading of the text changed, or how Windows wants to draw it.
      flags != 0 and (flags &&& (@draft ||| @result)) == 0 -> {[], [], state}
      Enum.any?([result, draft, attributes, clauses], &(byte_size(&1) > @most)) -> change(state, Typing.nothing())
      true -> change(state, %{delete: {0, 0}, insert: utf8(result), draft: utf8(draft), marks: marks(draft, attributes, clauses), caret: caret(draft, cursor)})
    end
  end
  # A key that the input method takes is VK_PROCESSKEY (229) when it goes down, and has its own number when it goes up. The program gets none of the two.
  def event(state, {:window, hwnd, m, w, l}, hwnd) when m in [0x100, 0x101, 0x104, 0x105] do
    scan = l >>> 16 &&& 0x1FF
    down = m in [0x100, 0x104]
    cond do
      w == 229 and down -> {[], [], %{state | taken: MapSet.put(state.taken, scan)}}
      w != 229 and scan not in state.taken -> :pass
      # It went up while another window had the focus.
      w != 229 and down -> {event, _} = Event.decode(m, w, l); {[event | List.wrap(Event.key_at(m, w, l))], [], %{state | taken: MapSet.delete(state.taken, scan)}}
      true -> {[], [], %{state | taken: MapSet.delete(state.taken, scan)}}
    end
  end
  def event(_, _, _), do: :pass

  defp change(state, new) do
    {events, state} = Typing.change(state, new)
    {events, [], state}
  end

  # Half of a surrogate pair, and a byte too many, become U+FFFD.
  defp utf8(text), do: for(c <- units(text), into: "", do: <<c::utf8>>)
  defp units(<<c::utf16-little, rest::binary>>), do: [c | units(rest)]
  defp units(<<_::16, rest::binary>>), do: [0xFFFD | units(rest)]
  defp units(""), do: []
  defp units(_), do: [0xFFFD]

  # Places are 16 bit units of the draft. One in the middle of a pair ends in the middle of a character of UTF-8, or behind the end, and `Typing.change/2` drops it.
  defp caret(_, cursor) when cursor < 0, do: nil
  defp caret(draft, cursor) when cursor * 2 > byte_size(draft), do: {-1, -1}
  defp caret(draft, cursor) do
    at = byte_size(utf8(binary_part(draft, 0, cursor * 2)))
    {at, at}
  end

  # The clauses are the places where a part starts, and the end of the last one. Each unit has an attribute.
  # ATTR_TARGET_CONVERTED (1) and ATTR_TARGET_NOTCONVERTED (3) are the part that the person chooses now.
  defp marks(draft, attributes, clauses) do
    size = div(byte_size(draft), 2)
    starts = for <<at::little-32 <- clauses>>, do: at
    # Some input methods have no table, and a table with a wrong length counts as none.
    starts = if rem(byte_size(clauses), 4) == 0 and List.first(starts) == 0 and List.last(starts) == size and starts == Enum.sort(starts), do: starts, else: [0, size]
    {marks, _} = Enum.zip(starts, tl(starts)) |> Enum.map_reduce(0, fn {from, to}, at ->
      strong = from < byte_size(attributes) and :binary.at(attributes, from) in [1, 3]
      next = at + byte_size(utf8(binary_part(draft, from * 2, (to - from) * 2)))
      {{at, next, if(strong, do: :strong, else: :line)}, next}
    end)
    marks
  end
end
