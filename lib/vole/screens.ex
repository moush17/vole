defmodule Vole.Screens do
  @moduledoc false
  # What `Vole.screens/0` and `Vole.theme/0` say, and the events about them. The system can take its time for an answer, so this is a process of its own. It lives on when `Vole` crashes.
  # On Linux it keeps an object for each screen, and the compositor sends the news of the screen to that. `Vole` hears that a screen comes or goes, because it has the windows.
  # The theme of Linux comes over D-Bus, and `Vole.Window.Portal` knows how. This process never waits for it, but for the first answer the programs that ask do.
  # On Windows each window hears that something changed, and the calls of `Vole.Window.Windows` say what is there now.
  use GenServer
  import Bitwise
  alias Vole.{Names, Window}
  alias Vole.Window.Portal
  alias Vole.Vk.Door

  # Milliseconds for the first words of the compositor about its screens.
  @wait 2000
  # One change can be many messages, one for each screen and each window. Milliseconds from the first one to the look.
  @soon 100
  # Milliseconds for the first word of the desktop about the theme.
  @first 1000

  def screens, do: Vole.helper(__MODULE__, :screens)
  def theme, do: Vole.helper(__MODULE__, :theme)

  @doc "`Vole` has a new `:main`, or nil when it has none any more. All windows share one connection, so one of them is enough."
  def window(hwnd), do: GenServer.cast(__MODULE__, {:window, hwnd})

  @doc "See `Vole.Route`."
  def event({:window, _, :system, event}, _), do: {:done, [{:main, event}]}
  # A setting of Windows or a screen changed, and then the scale of the screen with a window, which that window hears too.
  def event({:window, _, 0x800D, _, _}, _), do: (GenServer.cast(__MODULE__, :changed); {:done, []})
  def event({:window, _, 0x02E0, _, _}, _), do: (GenServer.cast(__MODULE__, :changed); :pass)
  def event({:wayland, _, "wl_registry", _, _}, _), do: (GenServer.cast(__MODULE__, :changed); :pass)
  def event(_, _), do: :pass

  @doc "`to` gets the events."
  def start_link(to), do: GenServer.start_link(__MODULE__, to, name: __MODULE__)

  # `outputs` has `%{number:, version:, next:, now:}` for each `wl_output`: the last arguments of each event, first in `next`, and in `now` when the compositor said all of a change.
  # `known` is what the listeners know, `{screens, theme}`, and nil at the start. `soon`: a look is on its way.
  # `theme` is that of Linux, and nil while the desktop did not answer yet. `asks` has the callers that wait for it. `portal` is the state of `Vole.Window.Portal`.
  @impl true
  def init(to), do: {:ok, %{to: to, window: nil, outputs: %{}, known: nil, soon: false, theme: nil, asks: [], portal: nil}, {:continue, :start}}
  @impl true
  # After a crash of this process the window is there.
  def handle_continue(:start, st), do: handle_cast({:window, elem(Names.handles(), 0)}, st)

  @impl true
  def handle_call(:screens, _, st), do: {:reply, read(st), st}
  def handle_call(:theme, from, st), do: (case theme(st) do nil -> {:noreply, %{st | asks: [from | st.asks]}}; theme -> {:reply, theme, st} end)

  @impl true
  # The connection of the old window is gone, with all of its objects.
  def handle_cast({:window, nil}, st), do: {:noreply, %{st | window: nil, outputs: %{}, known: nil}}
  def handle_cast({:window, hwnd}, st), do: {:noreply, %{st | window: hwnd, outputs: %{}} |> portal() |> outputs() |> look()}
  def handle_cast(:changed, st), do: {:noreply, st |> outputs() |> soon()}

  @impl true
  def handle_info({:wayland, output, _, what, args}, st) when is_map_key(st.outputs, output) do
    st = hear(st, output, what, args)
    {:noreply, if(what == "done" or st.outputs[output].version == 1, do: soon(st), else: st)}
  end
  def handle_info(:look, st), do: {:noreply, look(%{st | soon: false})}
  def handle_info({:dbus, _, message}, %{portal: portal} = st) when portal != nil do
    {theme, portal} = Portal.event(portal, message)
    {:noreply, desktop(%{st | portal: portal}, theme)}
  end
  def handle_info(:first, st), do: {:noreply, desktop(st, :none)}
  def handle_info(_, st), do: {:noreply, st}

  defp soon(st) do
    st.soon || Process.send_after(self(), :look, @soon)
    %{st | soon: true}
  end
  defp look(%{window: nil} = st), do: st
  defp look(st) do
    {screens, theme} = now = {read(st), theme(st)}
    # For `Vole.beat/1`, which cannot wait for this process.
    if :ets.whereis(Vole) != :undefined, do: :ets.insert(Vole, {:periods, for(%{hz: hz} when hz != nil <- screens, into: "", do: <<round(1_000_000 / hz)::little-64>>)})
    {old, was} = st.known || now
    # The first word about the theme is no change.
    for {true, event} <- [{old != screens, :screens}, {was not in [nil, theme], {:theme, theme}}], pid = GenServer.whereis(st.to), do: send(pid, {:window, st.window, :system, event})
    %{st | known: now}
  end

  defp read(%{window: nil}), do: []
  defp read(st) do
    if Window.wayland?(), do: for({_, o} <- Enum.sort_by(st.outputs, &elem(&1, 1).number), screen = screen(o.now, o.version), do: screen), else: Window.Windows.screens()
  end
  defp theme(%{window: nil}), do: :unknown
  defp theme(st), do: if(Window.wayland?(), do: st.theme, else: Window.Windows.theme())

  # A program has a window, so it wants the theme.
  defp portal(st), do: if(st.portal == nil and Window.wayland?(), do: (Process.send_after(self(), :first, @first); %{st | portal: Portal.new()}), else: st)
  # What the desktop said: a theme, nil for nothing yet, or `:none` when it does not say one, and then the last one stays.
  defp desktop(st, nil), do: st
  defp desktop(st, :none), do: desktop(st, st.theme || :unknown)
  defp desktop(st, theme) do
    for from <- st.asks, do: GenServer.reply(from, theme)
    look(%{st | theme: theme, asks: []})
  end

  @doc "A screen from the last arguments of each event of `wl_output`, or nil when the compositor did not say its size yet. The size there is that of the screen before it is turned."
  def screen(%{"mode" => [_, w, h, rate]} = now, version) do
    turned = (List.last(now["geometry"] || [0]) &&& 1) == 1
    %{name: with([name] <- now["name"], do: name), at: nil, size: if(turned, do: {h, w}, else: {w, h}), work: nil, scale: if(version > 1, do: hd(now["scale"] || [1]) / 1), hz: if(rate > 0, do: rate / 1000), main: nil}
  end
  def screen(_, _), do: nil

  # An object for each screen that the compositor offers now, and none for the others.
  defp outputs(st) do
    with true <- Window.wayland?(), %{registry: registry, globals: globals} <- Door.wayland_objects(st.window) do
      there = for {number, "wl_output", version} <- globals, into: %{}, do: {number, min(version, 4)}
      {old, gone} = Map.split_with(st.outputs, fn {_, o} -> is_map_key(there, o.number) end)
      for {output, o} <- gone do
        # Before version 3 there is no request for the end.
        if o.version >= 3, do: Door.wayland(st.window, output, "release", [])
        forget(output)
      end
      new = for {number, version} <- Map.drop(there, for({_, o} <- old, do: o.number)), {:ok, output} <- [Door.wayland(st.window, registry, "bind", [number, "wl_output", version, {:new, "wl_output"}])],
                into: %{}, do: {output, %{number: number, version: version, next: %{}, now: %{}}}
      until = System.monotonic_time(:millisecond) + @wait
      Enum.reduce(Map.keys(new), %{st | outputs: Map.merge(old, new)}, &first(&2, &1, until))
    else
      _ -> st
    end
  end
  # A new object can get the number of this one.
  defp forget(output), do: (receive do {:wayland, ^output, _, _, _} -> forget(output) after 0 -> :ok end)

  # The first words about a new screen, so a program that asks at the start gets them.
  defp first(st, output, until) do
    if st.outputs[output].now != %{} do
      st
    else
      receive do {:wayland, ^output, _, what, args} -> st |> hear(output, what, args) |> first(output, until) after max(until - System.monotonic_time(:millisecond), 0) -> st end
    end
  end
  defp hear(st, output, what, args) do
    update_in(st.outputs[output], fn o ->
      case {what, args} do
        {"done", _} -> %{o | now: o.next}
        # A mode that is not the one of now (1).
        {"mode", [flags | _]} when (flags &&& 1) == 0 -> o
        _ -> next = Map.put(o.next, what, args); %{o | next: next, now: if(o.version == 1 and is_map_key(next, "mode"), do: next, else: o.now)}
      end
    end)
  end
end
