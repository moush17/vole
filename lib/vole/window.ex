defmodule Vole.Window do
  @moduledoc false
  # The options that change a window of the system while it is open. `Vole.Names` has those that open one. `Vole` keeps the options, and `change/2` brings them to the system.
  # The order of `missing`.
  @options [:title, :at, :size, :min, :max, :state, :screen, :on_top, :frame, :attention, :focus, :cursor, :icon, :clear]
  # What `Vole.open/1` and `Vole.window/2` got with this part.
  @more @options -- [:title, :at, :size, :focus]
  # Orders of one moment. They do not come back with a window that opens again.
  @orders [:attention, :focus]
  # All that counts for a popup, but for `cursor:`, which does not open it again.
  @popup [:popup, :at, :side, :size, :log, :clear]
  # What a window has when it opens, so nothing brings it there.
  @nothing [state: :normal, on_top: false, frame: true, cursor: :arrow, icon: nil, clear: false]

  @places [:move, :top, :left, :right, :bottom, :top_left, :top_right, :bottom_left, :bottom_right]
  @cursors [:arrow, :hand, :text, :cross, :wait, :progress, :help, :no, :move, :left_right, :up_down, :left_up, :right_up, :none]
  @picture "{width, height, rgba} with sizes from 1 to 256 and 4 bytes for each pixel"

  def options, do: @options
  def more, do: @more

  @doc "What is wrong with the value of an option, or nil."
  def wrong(key, size) when key in [:min, :max], do: if(not match?({w, h} when w in 0..16384 and h in 0..16384, size), do: "{width, height} with whole numbers from 0 to 16384, and 0 is no limit")
  def wrong(:state, state), do: if(state not in [:normal, :minimized, :maximized, :fullscreen], do: ":normal, :minimized, :maximized or :fullscreen")
  def wrong(key, text) when key in [:screen, :app_id], do: if(not (is_binary(text) and byte_size(text) <= 1000 and String.valid?(text) and not String.contains?(text, "\0")), do: "a text of at most 1000 bytes")
  def wrong(:grab, place), do: if(place not in @places, do: "one of #{Enum.map_join(@places, ", ", &inspect/1)}")
  def wrong(key, v) when key in [:on_top, :frame, :attention, :focus, :clear], do: if(not is_boolean(v), do: "true or false")
  def wrong(:cursor, {w, h, rgba, {x, y}}), do: if(not (picture?({w, h, rgba}) and x in 0..(w - 1) and y in 0..(h - 1)), do: "#{@picture}, and then the place {x, y} of its tip")
  def wrong(:cursor, name), do: if(name not in @cursors, do: "one of #{Enum.map_join(@cursors, ", ", &inspect/1)}, or {width, height, rgba, {x, y}}")
  def wrong(:icon, icon), do: if(not (icon == nil or picture?(icon) or (match?([_ | _], icon) and not List.improper?(icon) and Enum.all?(icon, &picture?/1))), do: "#{@picture}, a list of them, or nil")
  defp picture?({w, h, rgba}) when w in 1..256 and h in 1..256 and is_binary(rgba) and byte_size(rgba) == w * h * 4, do: true
  defp picture?(_), do: false

  @doc "What is wrong with the options of a window together, or nil. Wayland ends the connection for such limits."
  def clash(opts) do
    over? = fn i -> least = elem(opts[:min] || {0, 0}, i); most = elem(opts[:max] || {0, 0}, i); most > 0 and least > most end
    if over?.(0) or over?.(1), do: "min: is larger than max:"
  end

  @doc "The options of `new` that come back after a crash. Linux does not say when a minimized window is back, so that is an order of one moment there."
  def kept(new), do: new |> Map.drop(@orders) |> Map.reject(&(&1 == {:state, :minimized} and wayland?()))
  @doc "The options of `new` that a call must bring to a window with the options `old`."
  def news(new, old), do: Map.filter(new, fn {key, v} -> if(key in @orders, do: v, else: Map.fetch(old, key) != {:ok, v}) end)
  @doc "Does a window with the options `old` have to open again for these?"
  def again?(old, opts), do: if(is_map_key(opts, :popup), do: Map.take(old, @popup) != Map.take(opts, @popup), else: Map.take(old, [:parent, :clear]) != Map.take(opts, [:parent, :clear]))

  @doc "The changes for a window that opened with these options, for what its opening does not know."
  def opening(%{popup: _} = opts, _), do: opts |> Map.take([:cursor, :clear]) |> Map.reject(&(&1 in @nothing))
  def opening(opts, app_id) do
    opts
    |> Map.take(if(wayland?(), do: @more, else: [:size | @more]) -- @orders)
    |> Map.reject(&(&1 in @nothing))
    |> Map.merge(if(app_id && wayland?(), do: %{app_id: app_id}, else: %{}))
  end

  @doc "The size of a window of `Vole` as an option, and on Windows its place, because the person can have changed them. Nothing for a popup, and for a window that is not normal, which keeps its options."
  def now(%{state: state, opts: opts, hwnd: hwnd}) do
    # The state of the options can be one that the system did not say yet.
    if state == :normal and Map.get(opts, :state, :normal) == :normal and not is_map_key(opts, :popup), do: system().now(hwnd), else: %{}
  end

  @doc "The changes that a popup takes while it is open."
  def for_popup(changes), do: Map.take(changes, [:cursor])
  @doc "The options of a window that are in units of the scale."
  def scaled(opts), do: opts |> Map.take([:min, :max, :cursor]) |> Map.reject(fn {key, v} -> key == :cursor and is_atom(v) end)

  @doc "The size for `Vole.Screen.window/4`, which is that of the whole window for one with no parent on Windows."
  def whole(size, opts), do: if(wayland?() or opts[:frame] == false, do: size, else: Vole.Window.Windows.whole(size, opts.at))

  @doc """
  Brings `changes` to the window in a process of its own, because a window that hangs can hold it for ever. They are options, or `grab:` with the place of `Vole.grab/2`. `job` has the handle, the options `opts` of now, the window with the focus, and
  in `last` the process of the change before this one, so the last change wins, and in `tops` the windows that stay on top when this one goes down. At the end it calls `answer` with nil or `{:error, kind, error, trace}`.
  The change ends when the window closes, which `life` says. Then `answer` gets nil.
  """
  def change(changes, %{hwnd: hwnd, last: last, life: life} = job, answer) do
    spawn(fn ->
      me = self()
      {work, ref} = spawn_monitor(fn ->
        with_window(life)
        if last, do: (ref = Process.monitor(last); receive do {:DOWN, ^ref, _, _, _} -> :ok end)
        send(me, {self(), try do
          system().change(hwnd, changes, job)
          nil
        catch
          kind, e -> {:error, kind, e, __STACKTRACE__}
        end})
      end)
      answer.(receive do {^work, result} -> result; {:DOWN, ^ref, _, _, _} -> nil end)
    end)
  end
  @doc "The `life` of a window of the calling process. All that still works on the window is linked to it, because the next window can have the same handle. It ends with the process too."
  def life do
    vole = self()
    spawn(fn -> ref = Process.monitor(vole); receive do {:DOWN, ^ref, _, _, _} -> exit(:shutdown) end end)
  end
  @doc "The calling process ends with the window from now on, also when that is gone already."
  def with_window(life), do: (try do Process.link(life) catch :error, _ -> exit(:shutdown) end)

  @doc "Does `work` to its end also when the window closes, because an open file stays when its process dies. The calling process ends after it then."
  def to_end(work) do
    Process.flag(:trap_exit, true)
    result = work.()
    Process.flag(:trap_exit, false)
    # Not `exit/1`, because `change/3` would take that for an error of the change.
    receive do {:EXIT, _, why} -> Process.exit(self(), why) after 0 -> result end
  end

  @doc "The options of `new` that have no effect on this system for a window with the options `opts`. It can wait for the window thread. A popup that did not open has the handle nil. `alpha` is that of `Vole.Screen.capabilities/2`."
  def missing(new, opts, hwnd, alpha \\ nil) do
    {asked, none} = if(is_map_key(opts, :popup), do: {for_popup(new), Map.keys(new) -- [:cursor | @popup]}, else: {new, []})
    none = none ++ if(hwnd, do: system().missing(hwnd, asked, opts) ++ if(new[:clear] && alpha == nil, do: [:clear], else: []), else: [])
    for key <- @options, key in none, do: key
  end

  defp system, do: if(wayland?(), do: Vole.Window.Wayland, else: Vole.Window.Windows)
  def wayland?, do: match?({:unix, _}, :os.type())

  @doc "The scale of a window of Wayland x 120."
  def scale(hwnd), do: with([{_, _, {_, _, _, scale, _}}] when scale > 0 <- :ets.lookup(Vole, {:heard, hwnd, :scale}), do: scale, else: (_ -> 120))
  @doc "The pixels of one unit in a window that `Vole`, the calling process, just opened: 1.5 for a screen with 150 %. The message of a compositor can still wait."
  def factor(hwnd) do
    if wayland?() do
      {:messages, all} = Process.info(self(), :messages)
      List.last(for({:window, ^hwnd, 0x8005, scale, _} <- all, do: scale), scale(hwnd)) / 120
    else
      Vole.Window.Windows.factor(hwnd)
    end
  end
  @doc "The sizes that `Vole` gives this window are units, so they change with the scale."
  def in_units(hwnd) do
    # The second call waits for the first one, so the first images have the right size.
    if wayland?(), do: (Vole.Vk.Door.window_post(hwnd, 0x8014, 0, 0); Vole.Vk.Door.wayland_objects(hwnd)), else: Vole.Window.Windows.in_units(hwnd)
  end
  @doc "The same for a window that will open at this place. A compositor says it when the window is there."
  def expected(at), do: if(wayland?(), do: 1.0, else: Vole.Window.Windows.expected(at))
  @doc "Asks `Vole` for a new picture, as the compositor does."
  def draw(hwnd), do: send(Vole, {:window, hwnd, 0x000F, 0, 0})
end
