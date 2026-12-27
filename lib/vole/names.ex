defmodule Vole.Names do
  @moduledoc false
  # The names of the windows, and what the table `Vole` has for each one. The table stays when `Vole` crashes, and `init` opens the windows again from it.
  #
  # - `{{:name, name}, came, owner, opts}`: a window of `Vole.window/2`. `:main` has no such row, because its options come with each start.
  # - `{:main, opts}`: what `Vole.set/2` and the person changed on `:main` since the start.
  # - `{:window, hwnd}` for `:main` and `{{:window, name}, hwnd}` for another one, while the window is open.
  # - `{{:place, hwnd}, {bytes, dpi}}`: where a window of Windows was before it got the whole screen.
  # - `{{:bar, hwnd}, pid}`: the process of its title bar, see `Vole.TitleBar`.
  # - `{{:heard, hwnd, :scale | :focus}, order, message}`: see `hear/1`, while the window is open.
  # - `{:periods, bytes}`: the microseconds of a refresh for each screen, 64 bits each, from `Vole.Screens`.
  # - `{{:pic, name, pid}, came, layer, drawing}`, `{{:to, name, pid}}`, `{{:size, name}, size}` and `{{:scene, name}, scene}`.
  #
  # A name is any term, also `:_`. So no name stands in a pattern for `:ets`.
  alias Vole.Window
  @most 64
  @start %{title: "Elixir", size: {1280, 800}, at: {-0x80000000, -0x80000000}, focus: true, log: 0, clear: false}

  def most, do: @most
  @doc "The options of a window that the program did not say."
  def start, do: @start

  @doc "The options of `Vole.window/2` as a map. It runs in the process of the caller, because a wrong option in the table would end each new start of `Vole`."
  def check!(name, opts) do
    name != :main || raise ArgumentError, ":main is the window of Vole.open/1, so Vole.window/2 does not open or change it. Vole.set/2 changes it"
    opts = Vole.Options.check!(opts, [:parent, :popup, :side, :scale] ++ Map.keys(@start) ++ Window.more())
    popup = Keyword.has_key?(opts, :popup)
    popup and Keyword.has_key?(opts, :parent) && raise ArgumentError, "a window has popup: or parent:, and not both"
    popup or not Keyword.has_key?(opts, :side) || raise ArgumentError, "side: needs popup:"
    values(opts, popup)
  end
  @doc "The options of `Vole.set/2` as a map, or some of those of `Vole.open/1`."
  def values(opts, popup \\ false) do
    all = for {key, value} <- opts, into: %{} do
      why = wrong(if(popup and key == :at, do: :rectangle, else: key), value)
      why && raise ArgumentError, "#{key}: is #{why}, and not #{inspect(value)}"
      {key, value}
    end
    why = Window.clash(all)
    why && raise ArgumentError, why
    all
  end
  defp wrong(:title, t), do: if(not (is_binary(t) and String.valid?(t)), do: "a text")
  defp wrong(:size, size), do: if(not match?({w, h} when w in 1..16384 and h in 1..16384, size), do: "{width, height} with whole numbers from 1 to 16384")
  defp wrong(:at, at), do: if(not match?({x, y} when x in -0x80000000..0x7FFFFFFF and y in -0x80000000..0x7FFFFFFF, at), do: "{x, y} with whole numbers")
  defp wrong(:rectangle, at), do: if(not match?({x, y, w, h} when x in -0x80000000..0x7FFFFFFF and y in -0x80000000..0x7FFFFFFF and w in 0..0x7FFFFFFF and h in 0..0x7FFFFFFF, at), do: "{x, y, width, height} with whole numbers for a popup")
  defp wrong(:side, side), do: if(side not in [:below, :above, :right, :left], do: ":below, :above, :right or :left")
  defp wrong(:log, n), do: if(n != 0 and n not in 16..1_000_000, do: "a number of frames from 16 to 1000000, or 0")
  defp wrong(key, _) when key in [:parent, :popup], do: nil
  defp wrong(:scale, scale), do: Vole.Units.wrong(scale, true)
  defp wrong(key, value), do: Window.wrong(key, value)

  def put(name, w), do: :ets.insert(Vole, {{:name, name}, w.came, w.owner, w.opts})
  @doc "Keeps new options of a window, which has all of them in `w`."
  def keep(:main, _, new), do: :ets.insert(Vole, {:main, Map.merge(main(), new)})
  def keep(name, w, _), do: put(name, w)
  @doc "The options of `:main` that changed since the start."
  def main, do: (case :ets.lookup(Vole, :main) do [{_, opts}] -> opts; [] -> %{} end)

  @doc "The window has this handle now."
  def open(name, hwnd), do: :ets.insert(Vole, {if(name == :main, do: :window, else: {:window, name}), hwnd})
  @doc "The handle of a window: `:closed` while it opens again, and nil when there is no window with this name. For `:main` it is always nil while it has none."
  def handle(:main), do: elem(handles(), 0)
  def handle(name) do
    with true <- :ets.whereis(Vole) != :undefined, [] <- :ets.lookup(Vole, {:window, name}) do
      if :ets.member(Vole, {:name, name}), do: :closed
    else
      [{_, hwnd}] -> hwnd
      false -> nil
    end
  end
  @doc "`{handle of :main or nil, handles of the other windows}`."
  def handles do
    if :ets.whereis(Vole) == :undefined do
      {nil, []}
    else
      {:ets.lookup(Vole, :window) |> Enum.map(&elem(&1, 1)) |> List.first(), for([hwnd] <- :ets.match(Vole, {{:window, :_}, :"$1"}), do: hwnd)}
    end
  end
  @doc "`{name, handle}` of each open window, `:main` first."
  def windows do
    if :ets.whereis(Vole) == :undefined, do: [], else: for({:window, hwnd} <- :ets.lookup(Vole, :window), do: {:main, hwnd}) ++ for([name, hwnd] <- :ets.match(Vole, {{:window, :"$1"}, :"$2"}), do: {name, hwnd})
  end
  @doc "Keeps the last message of the system about the scale and about the focus of a window. It comes one time, and `Vole.Clipboard` needs it again after a crash."
  def hear({:window, hwnd, m, _, _} = message), do: :ets.insert(Vole, {{:heard, hwnd, if(m == 0x8005, do: :scale, else: :focus)}, System.unique_integer([:monotonic]), message})
  @doc "These messages of all windows, in the order in which they came."
  def heard, do: if(:ets.whereis(Vole) == :undefined, do: [], else: for({_, _, message} <- Enum.sort_by(:ets.match_object(Vole, {{:heard, :_, :_}, :_, :_}), &elem(&1, 1)), do: message))
  @doc "Has this window the keyboard?"
  def focused?(hwnd), do: :ets.whereis(Vole) != :undefined and match?([{_, _, {_, _, 0x0007, _, _}}], :ets.lookup(Vole, {:heard, hwnd, :focus}))
  defp unhear(hwnd), do: (:ets.match_delete(Vole, {{:heard, hwnd, :_}, :_, :_}); :ets.match_delete(Vole, {{:place, hwnd}, :_}))

  @doc "The window has no handle now."
  def closed(name), do: for({_, hwnd} <- :ets.take(Vole, if(name == :main, do: :window, else: {:window, name})), do: unhear(hwnd))
  @doc "Takes the handles of all windows out of the table."
  def closed do
    unhear(:_)
    :ets.take(Vole, :window) ++ Enum.flat_map(:ets.match_object(Vole, {{:window, :_}, :_}), fn {key, _} -> :ets.take(Vole, key) end)
  end

  @doc "The same, and each name but `:main` goes, with the changes of `:main`. Nobody hears it."
  def lost do
    all = closed()
    :ets.delete(Vole, :main)
    for [name] <- :ets.match(Vole, {{:name, :"$1"}, :_, :_, :_}), do: forget(name, :all)
    all
  end

  @doc "The windows that come back after a crash, with `came`, `owner` and `opts`. One whose owner or whose parent is gone does not, and no popup."
  def kept do
    for {{_, name}, came, owner, opts} <- Enum.sort_by(:ets.match_object(Vole, {{:name, :_}, :_, :_, :_}), &elem(&1, 1)), reduce: %{} do
      kept ->
        if Process.alive?(owner) and not is_map_key(opts, :popup) and (Map.get(opts, :parent, :main) == :main or is_map_key(kept, opts.parent)) do
          Map.put(kept, name, %{came: came, owner: owner, opts: opts})
        else
          forget(name)
          kept
        end
    end
  end

  @doc "The window is gone. Its listeners hear it, but not the process `but`, which closed it. With `:all` in its place, nobody hears it."
  def forget(name, but \\ nil) do
    keys = :ets.select(Vole, [{{{:pic, :"$1", :"$2"}, :_, :_, :_}, [], [{{:pic, :"$1", :"$2"}}]}, {{{:to, :"$1", :"$2"}}, [], [{{:to, :"$1", :"$2"}}]}])
    for {kind, ^name, pid} = key <- keys do
      :ets.delete(Vole, key)
      if kind == :to and but not in [pid, :all], do: send(pid, {:vole, name, :closed})
    end
    for kind <- [:name, :window, :size, :scene], do: :ets.delete(Vole, {kind, name})
  end
end
