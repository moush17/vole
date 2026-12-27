defmodule Vole.Typing do
  @moduledoc false
  # The input method (IME) of the windows, for `Vole.typing/2`. It is no process: its state is `st.route[Vole.Typing]`, `{all, each}`.
  # `each` has the part of each window by its handle, with the keys of `@module.own/0`, and `all` has the rest. The two modules below see both as one map, with `window:`.
  # `Vole.Typing.Windows` and `Vole.Typing.Wayland` turn the messages of the system into changes, and give the requests for it. They call no system in `set/2` and `event/3`.
  # Text and places come from another program. So `change/2` checks each of them before a listener gets it.
  import Bitwise
  alias Vole.Typing.{Wayland, Windows}

  @module if match?({:win32, _}, :os.type()), do: Windows, else: Wayland
  @kinds [:text, :password, :number, :url, :email]
  # One text of a request of Wayland has 4000 bytes at most.
  @side 1900
  @most 4000
  @nothing %{delete: {0, 0}, insert: "", draft: "", marks: [], caret: {0, 0}}

  def nothing, do: @nothing

  @doc "The options as a map, or nil. It runs in the process of the caller, so a mistake raises there, and only short copies of the text go to `Vole`."
  def check(nil), do: nil
  def check(opts) do
    opts = Vole.Options.check!(opts, [:caret, :before, :after, :selected, kind: :text, lines: false])
    opts[:kind] in @kinds || raise ArgumentError, "kind: is one of #{inspect(@kinds)}, and not #{inspect(opts[:kind])}"
    is_boolean(opts[:lines]) || raise ArgumentError, "lines: is true or false, and not #{inspect(opts[:lines])}"
    %{kind: opts[:kind], lines: opts[:lines], caret: caret(opts[:caret]), text: if(opts[:kind] != :password, do: text(opts[:before], opts[:after], opts[:selected]))}
  end

  # Whole pixels around the caret. Windows takes 16 bits for each number.
  defp caret(nil), do: nil
  defp caret({x, y, w, h}) when is_number(x) and is_number(y) and is_number(w) and is_number(h) and w >= 0 and h >= 0 do
    place = &(&1 |> floor() |> max(-0x8000) |> min(0x7FFF))
    {place.(x), place.(y), min(ceil(w), 0xFFFF), min(ceil(h), 0xFFFF)}
  end
  defp caret(other), do: raise(ArgumentError, "caret: is {x, y, width, height}, and not #{inspect(other)}")

  # The text near the caret, or nil when the program does not say it. A zero byte ends a text of Wayland, so nothing on the other side of it goes out.
  defp text(nil, nil, nil), do: nil
  defp text(before, later, selected) do
    for {key, t} <- [before: before, after: later, selected: selected], t != nil and not is_binary(t), do: raise(ArgumentError, "#{key}: is the text near the caret as UTF-8, or nil")
    before = (before || "") |> last() |> :binary.split(<<0>>, [:global]) |> List.last()
    later = (later || "") |> first() |> :binary.split(<<0>>) |> hd()
    selected = selected || ""
    fits = byte_size(selected) <= @most - byte_size(before) - byte_size(later) and :binary.match(selected, <<0>>) == :nomatch
    text = {:binary.copy(before), :binary.copy(later), if(fits, do: :binary.copy(selected), else: "")}
    for t <- Tuple.to_list(text), !String.valid?(t), do: raise(ArgumentError, "the text near the caret is not UTF-8")
    text
  end

  # At most `@side` bytes from the start or the end of a text, with whole characters.
  defp first(text), do: binary_part(text, 0, edge(text, min(byte_size(text), @side), -1))
  defp last(text) do
    from = edge(text, max(byte_size(text) - @side, 0), 1)
    binary_part(text, from, byte_size(text) - from)
  end
  defp edge(text, at, step), do: Enum.find([at, at + step, at + 2 * step, at + 3 * step], at, &place?(text, &1))

  # Is this place between two characters?
  defp place?(text, at), do: at >= 0 and (at == byte_size(text) or (at < byte_size(text) and (:binary.at(text, at) &&& 0xC0) != 0x80))

  @doc "The options that the window `name` has now, or nil."
  def opts(name, st), do: with({_, each} <- parts(st), %{opts: opts} <- each[st.windows[name].hwnd], do: opts, else: (_ -> nil))

  @doc "New options from the program for the window `name`: `{answer, events, route}`, with events as in `Vole.Route`."
  def set(name, opts, st) do
    hwnd = st.windows[name].hwnd
    case hwnd && @module.ready(state(st, hwnd), opts, hwnd) do
      nil -> {{:error, :no_ime}, [], st.route}
      state ->
        {events, state} = state |> @module.set(opts) |> run(hwnd)
        {all, each} = split(st, state)
        # Only Wayland has a seat. With a new one, the draft of each window is over, and the system does not say so.
        {over, each} = if(all[:seat] == elem(parts(st), 0)[:seat], do: {[], each}, else: Enum.flat_map_reduce(st.windows, each, &over/2))
        {:ok, over ++ for(e <- events, do: {name, e}), Map.put(st.route, __MODULE__, {all, each})}
    end
  end

  defp over({name, %{hwnd: hwnd}}, each) when is_map_key(each, hwnd) do
    {events, part} = change(each[hwnd], @nothing)
    {for(e <- events, do: {name, e}), %{each | hwnd => part}}
  end
  defp over(_, each), do: {[], each}

  @doc "A message of the window thread, see `Vole.Route`."
  def event(message, st) do
    hwnd = @module.window(message, elem(parts(st), 0))
    {name, hwnd} = Enum.find_value(st.windows, {nil, nil}, fn {name, w} -> if(w.hwnd == hwnd and hwnd != nil, do: {name, hwnd}) end)
    case @module.event(state(st, hwnd), message, hwnd) do
      :pass -> :pass
      # It is for no window of ours, so it changes only the part of all windows.
      {_, _, state} when hwnd == nil -> {:done, [], split(st, state)}
      result -> {events, state} = run(result, hwnd); {:done, for(e <- events, do: {name, e}), split(st, state)}
    end
  end

  @doc "The window closes, and its part goes: `{events, route}`. An open draft ends, because `Vole.window/2` can open the window again."
  def closed(name, st) do
    hwnd = st.windows[name].hwnd
    case parts(st) do
      {all, %{^hwnd => part} = each} ->
        {if(elem(part.shown, 0) != "", do: [{name, {:typing, @nothing}}], else: []), Map.put(st.route, __MODULE__, {@module.closed(all, hwnd), Map.delete(each, hwnd)})}
      _ -> {[], st.route}
    end
  end

  defp parts(st), do: st.route[__MODULE__] || {%{}, %{}}
  defp state(st, hwnd) do
    {all, each} = parts(st)
    @module.new() |> Map.merge(all) |> Map.merge(Map.get(each, hwnd, %{})) |> Map.put(:window, hwnd)
  end
  defp split(st, %{window: hwnd} = state) do
    {_, each} = parts(st)
    {own, all} = state |> Map.delete(:window) |> Map.split(@module.own())
    {all, if(hwnd, do: Map.put(each, hwnd, own), else: each)}
  end
  defp run({events, requests, state}, hwnd) do
    if requests != [], do: @module.run(requests, state, hwnd)
    {events, state}
  end

  @doc """
  `{events, state}` for one change of the input method. A change that is the same as the last one, with no new text, is no event.
  A change with a wrong text or a wrong place is dropped, and only an open draft ends then.
  """
  def change(state, new) do
    {before, later, _} = near(state.opts)
    new = if good?(new, before, later), do: tidy(new), else: @nothing
    shown = {new.draft, new.marks, new.caret}
    if new.insert == "" and new.delete == {0, 0} and shown == state.shown, do: {[], state}, else: {[{:typing, new}], %{state | shown: shown, opts: follow(state.opts, new)}}
  end

  defp near(%{text: {_, _, _} = text}), do: text
  defp near(_), do: {"", "", ""}

  defp good?(%{delete: {b, a}, caret: caret} = new, before, later) do
    places = for({from, to, _} <- new.marks, n <- [from, to], do: n) ++ if(caret, do: Tuple.to_list(caret), else: [])
    String.valid?(new.insert) and String.valid?(new.draft) and place?(before, byte_size(before) - b) and place?(later, a) and Enum.all?(places, &place?(new.draft, &1))
  end

  defp tidy(%{draft: ""} = new), do: %{new | marks: [], caret: {0, 0}}
  defp tidy(new), do: %{new | marks: for({from, to, _} = m when from < to <- new.marks, do: m) |> Enum.sort(), caret: new.caret && {Enum.min(Tuple.to_list(new.caret)), Enum.max(Tuple.to_list(new.caret))}}

  # The next change can come before the program says its new text. So the text follows here, and the next `delete` is checked against the right one.
  defp follow(%{text: {before, later, _}} = opts, %{delete: {b, a}, insert: insert}) do
    before = last(binary_part(before, 0, byte_size(before) - b) <> insert)
    %{opts | text: {:binary.copy(before), binary_part(later, a, byte_size(later) - a), ""}}
  end
  defp follow(opts, _), do: opts
end
