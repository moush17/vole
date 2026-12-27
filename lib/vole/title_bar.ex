defmodule Vole.TitleBar do
  @moduledoc false
  # The title bar of a window of Linux when the compositor draws none, and an invisible border around it for its size. Each such window has one process of this module.
  # The bar is a `wl_subsurface` over the inside of the window, and the border is one below it. The door counts the bar into the sizes (the message 0x8013).
  # The picture comes from `Vole.picture/3`, so `Vole` never waits for this process, but for its first bar, which has one color.
  alias Vole.{Window, Window.Wayland, Vk.Door}

  # In units of the surface: the height of the bar, the width of a button and of the border, and how far a corner reaches along the edge.
  @high 32
  @button 40
  @border 8
  @corner 16
  # The way of a press that moves the window, and the time and the way between the presses of a double click, in units and milliseconds.
  @way 4
  @double 400
  # Milliseconds for the end of a bar.
  @wait 3000
  @bar 0x8013
  # BTN_LEFT and BTN_RIGHT of Linux.
  @left 0x110
  @right 0x111

  @doc """
  Starts the bar of a window of the calling process, which is `Vole`. `can` is that of the message 0x8013, and `now` has `title:`, `max:`, `focus:` and `state:`. After each change of its height, `Vole` gets `{:bar, window}`.
  At its end `Vole` gets `{{:bar, window}, reference, :process, pid, reason}`. The reason is `:normal` when no bar can be there, or when the window closed.
  It takes the events of the window from `Vole.tell/3`, `{:options, map}` for a new `title:` or `max:`, and `{:shows, on, can, keeps}`. With `keeps`, the program asked for it, and the inside keeps its size.
  """
  def start(window, life, can, now) do
    vole = self()
    # The window before this one can have had the same handle.
    empty(window)
    {bar, _} = :erlang.spawn_opt(fn ->
      # No link, because a bar that crashes must not end the other work on the window.
      run(Map.merge(%{window: window, life: Process.monitor(life), vole: vole, can: can, theme: :unknown, on: true, keeps: false, height: 0, shown: nil, around: nil, drawn: nil, job: nil, buffers: MapSet.new(),
                      over: nil, at: {0, 0}, serial: 0, device: nil, shape: nil, down: nil, last: nil}, now))
    end, [monitor: [tag: {:bar, window}]])
    :ets.insert(Vole, {{:bar, window}, bar})
    bar
  end
  defp empty(window) do
    receive do
      {:bar, ^window} -> empty(window)
      {:bar, ^window, :press} -> empty(window)
    after
      0 -> :ok
    end
  end

  @doc "Waits until the first bar is there, or none can be."
  def wait(window), do: (receive do {:bar, ^window} -> :ok after @wait -> :ok end)

  @doc "Closes a window for real, after its bar freed its surfaces."
  def close(window) do
    case bar(window) do
      nil -> Door.window_post(window, 0x8001, 0, 0)
      bar -> spawn(fn -> close(window, bar) end); :ok
    end
  end
  @doc "The same for all of these windows. The answer comes after it."
  def close_all(windows) do
    refs = for window <- windows do
      bar = bar(window)
      elem(spawn_monitor(fn -> close(window, bar) end), 1)
    end
    for ref <- refs, do: (receive do {:DOWN, ^ref, _, _, _} -> :ok end)
  end
  defp bar(window), do: (case if(:ets.whereis(Vole) == :undefined, do: [], else: :ets.take(Vole, {:bar, window})) do [{_, bar}] -> bar; [] -> nil end)
  defp close(window, bar) do
    if bar do
      ref = Process.monitor(bar)
      send(bar, :end)
      receive do {:DOWN, ^ref, _, _, _} -> :ok after @wait -> Process.exit(bar, :kill) end
    end
    Door.window_post(window, 0x8001, 0, 0)
  end

  @doc "Has the compositor all that a bar needs?"
  def possible?(o), do: o.shm != nil and List.keymember?(o.globals, "wl_subcompositor", 1)

  defp run(st) do
    try do
      with %{} = o <- Door.wayland_objects(st.window), true <- possible?(o), do: made(st, o), else: (_ -> :normal)
    catch
      :gone -> :gone
    end
    |> case do
      why when is_atom(why) -> send(st.vole, {:bar, st.window}); exit(why)
      st ->
        # It can take its time.
        me = self()
        spawn(fn -> send(me, {:theme, Vole.theme()}) end)
        st |> safe(&update/1) |> loop()
    end
  end

  # The surfaces, with nothing in them yet.
  defp made(st, o) do
    st = Map.merge(st, %{shm: o.shm, viewer: bind(st, o, "wp_viewporter")})
    under = bind(st, o, "wl_subcompositor")
    bar = part(st, o, under, {0, -@high})
    # One empty pixel fills it, so it needs the viewport.
    border = st.viewer && part(st, o, under, {-@border, -@high - @border})
    if border, do: ask(st, border.sub, "place_below", [o.surface])
    for object <- [under, st.viewer], object != nil, do: ask(st, object, "destroy")
    Map.merge(st, %{bar: bar, border: border})
  end
  defp bind(st, o, name), do: with({number, _, _} <- List.keyfind(o.globals, name, 1), do: make(st, o.registry, "bind", [number, name, 1, {:new, name}]))
  defp part(st, o, under, {x, y}) do
    surface = make(st, o.compositor, "create_surface", [{:new, "wl_surface"}])
    sub = make(st, under, "get_subsurface", [{:new, "wl_subsurface"}, surface, o.surface])
    ask(st, sub, "set_position", [x, y])
    ask(st, sub, "set_desync")
    %{surface: surface, sub: sub, view: st.viewer && make(st, st.viewer, "get_viewport", [{:new, "wp_viewport"}, surface])}
  end
  defp make(st, object, request, args), do: (case ask(st, object, request, args) do {:ok, made} -> made; :gone -> throw(:gone) end)
  # The door refuses a number that belongs to another object now, for example that of a mouse that went.
  defp ask(st, object, request, args \\ []) do
    Door.wayland(st.window, object, request, args)
  rescue
    ArgumentError -> :gone
  end

  # All that waits comes before the next picture, so a drag of the edge draws only the last size.
  defp loop(st), do: st |> safe(&(&1 |> hear(receive do message -> message end) |> rest() |> update())) |> loop()
  defp rest(st), do: (receive do message -> st |> hear(message) |> rest() after 0 -> st end)

  # The surfaces of a bar that crashed would stay on the screen, beside those of the next one.
  defp safe(st, work) do
    work.(st)
  rescue
    e -> free(st); reraise e, __STACKTRACE__
  end

  defp hear(st, :end), do: finish(st)
  defp hear(%{life: ref} = st, {:DOWN, ref, _, _, _}), do: finish(st)
  defp hear(st, {:focus, focus}), do: %{st | focus: focus}
  defp hear(st, {:state, state}), do: %{st | state: state}
  defp hear(st, {:theme, theme}), do: %{st | theme: theme}
  defp hear(st, {:options, new}), do: Map.merge(st, new)
  defp hear(st, {:shows, on, can, keeps}), do: %{st | on: on, can: can, keeps: st.keeps or keeps}
  # A picture that failed gets one more try.
  defp hear(%{drawn: {:failed, _}} = st, :new_card), do: %{st | drawn: nil}
  defp hear(%{job: {_, ref, key}} = st, {:DOWN, ref, _, _, result}), do: drawn(%{st | job: nil}, key, result)
  defp hear(st, {:wayland, buffer, "wl_buffer", "release", _}) do
    ask(st, buffer, "destroy")
    %{st | buffers: MapSet.delete(st.buffers, buffer)}
  end
  defp hear(st, {:wayland, pointer, "wl_pointer", event, args}), do: pointer(st, pointer, event, args)
  # The other events of the window say that it has another size or scale, and `update/1` asks for both.
  defp hear(st, _), do: st

  # Gives the bar and the border what fits to the window now.
  defp update(st) do
    case units(st.window) do
      nil -> st
      {w, h} ->
        shows = st.on and st.state != :fullscreen
        st = st |> bar(shows && w) |> height() |> border(if(shows and st.state != :maximized, do: {w + 2 * @border, h + @high + 2 * @border}))
        if(shows, do: draw(st, key(st, w)), else: st)
    end
  end
  defp units(window), do: with({w, h} when w > 0 <- Door.window_size(window), scale = Window.scale(window), do: {units(w, scale), units(h, scale)}, else: (_ -> nil))
  # The scale can be an old one. A size of 0 ends the connection.
  defp units(size, scale), do: max(1, round(size * 120 / scale))

  # `shown` is nil, `{:plain, width}` for a bar of one color, and `{:drawn, width}`. A new bar is plain first, because a picture has to wait for `Vole`.
  defp bar(%{shown: nil} = st, false), do: st
  defp bar(st, false), do: (nothing(st, st.bar); %{st | shown: nil, drawn: nil, over: nil, down: nil})
  defp bar(%{shown: {_, w}} = st, w), do: st
  # Until the next picture is there, the old one gets the new width. Without a viewport it stays as it is.
  defp bar(%{shown: {:drawn, _}, viewer: nil} = st, _), do: st
  defp bar(%{shown: {:drawn, _}} = st, w), do: (wide(st, st.bar, {w, @high}); %{st | shown: {:drawn, w}})
  defp bar(st, w) do
    <<color::binary-4>> = pixel(colors(st.theme, st.focus).back)
    # Without a viewport the buffer has the size of the bar.
    size = {to_w, to_h} = if(st.viewer, do: {1, 1}, else: {w, @high})
    plain = %{show(st, st.bar, :binary.copy(color, to_w * to_h), size, {w, @high}) | shown: {:plain, w}}
    # After fullscreen the window can be there before the bar. The compositor counts the bar with the next picture of the window.
    if st.shown == nil, do: send(st.vole, {:window, st.window, 0x000F, 0, 0})
    plain
  end
  # The inside and the limits of the window follow. The bar must be there first, because the next picture of the window shows it.
  defp height(st) do
    case if(st.on, do: @high, else: 0) do
      high when high == st.height -> %{st | keeps: false}
      high ->
        Door.window_post(st.window, @bar, high, if(st.keeps, do: 1, else: 0))
        send(st.vole, {:bar, st.window})
        %{st | height: high, keeps: false}
    end
  end
  defp border(st, size) when st.border == nil or size == st.around, do: st
  defp border(st, nil), do: (nothing(st, st.border); %{st | around: nil, shape: nil})
  defp border(%{around: nil} = st, size), do: %{show(st, st.border, <<0::32>>, {1, 1}, size) | around: size}
  defp border(st, size), do: (wide(st, st.border, size); %{st | around: size})

  defp wide(st, part, {w, h}), do: (ask(st, part.view, "set_destination", [w, h]); ask(st, part.surface, "commit"))
  defp nothing(st, part), do: (ask(st, part.surface, "attach", [nil, 0, 0]); ask(st, part.surface, "commit"))
  defp show(st, part, bytes, size, {w, h}) do
    buffer = try do Wayland.buffer(st.window, st.shm, bytes, size) rescue ArgumentError -> nil end
    case buffer do
      # Without memory, or without a free number for its file, the old picture stays.
      nil -> st
      buffer ->
        ask(st, part.surface, "attach", [buffer, 0, 0])
        ask(st, part.surface, "damage", [0, 0, 0x7FFFFFFF, 0x7FFFFFFF])
        if part.view, do: ask(st, part.view, "set_destination", [w, h])
        ask(st, part.surface, "commit")
        # The compositor can read it until its event "release".
        %{st | buffers: MapSet.put(st.buffers, buffer)}
    end
  end

  # All that the picture depends on.
  defp key(st, w) do
    hot = hit(st, w)
    %{w: w, scale: Window.scale(st.window), title: st.title, theme: st.theme, focus: st.focus, zoomed: st.state == :maximized, buttons: buttons(st),
      hot: if(hot != :bar and st.down in [nil, hot], do: hot), down: if(hot != :bar and st.down == hot, do: hot)}
  end
  # Another process waits for `Vole`, so this one still hears the pointer and the end.
  defp draw(st, key) when st.job != nil or st.drawn == key or st.drawn == {:failed, key}, do: st
  defp draw(st, key) do
    {pid, ref} = spawn_monitor(fn -> exit({:drawn, picture(key)}) end)
    %{st | job: {pid, ref, key}}
  end
  defp drawn(st, _, _) when st.shown == nil, do: st
  defp drawn(%{shown: {_, w}} = st, key, {:drawn, {bytes, size}}) do
    # A picture of another scale has a wrong size.
    if(key.scale == Window.scale(st.window), do: %{show(st, st.bar, bytes, size, {w, @high}) | shown: {:drawn, w}, drawn: key}, else: st)
  end
  defp drawn(st, key, _), do: %{st | drawn: {:failed, key}}

  @doc "The picture of a bar, `{bytes, size}`. With a title that nothing can draw it has none, and `:failed` is an error of the card."
  def picture(key) do
    size = {round(key.w * key.scale / 120), round(@high * key.scale / 120)}
    # The second try is for a card that was lost in the first one.
    Enum.find_value([key, key, %{key | title: ""}], :failed, fn key ->
      try do
        bytes = Vole.picture(items(key), size, clear: colors(key.theme, key.focus).back)
        is_binary(bytes) && {bytes, size}
      catch
        _, _ -> nil
      end
    end)
  end

  @doc "The items of `picture/1`."
  def items(key) do
    s = key.scale / 120
    c = colors(key.theme, key.focus)
    n = length(key.buttons)
    buttons = for {button, i} <- Enum.with_index(key.buttons) do
      x = key.w - (n - i) * @button
      {back, line} = cond do
        key.hot != button -> {nil, c.line}
        button == :close -> {if(key.down == button, do: "b3271e", else: "c42b1c"), "ffffff"}
        true -> {if(key.down == button, do: c.down, else: c.hot), c.line}
      end
      [if(back, do: {:rect, x * s, 0, @button * s, @high * s, fill: back}, else: []), sign(button, key.zoomed, (x + @button / 2) * s, @high / 2 * s, s, line)]
    end
    [buttons, title(key.title, key.w - n * @button - 24, key, s, c.line)]
  end
  defp sign(:minimize, _, x, y, s, color), do: {:line, {x - 5 * s, y}, {x + 5 * s, y}, 1.2 * s, color}
  defp sign(:maximize, zoomed, x, y, s, color) do
    # Filled rectangles and no `stroke:`, because the first outline takes 4 MB on the card.
    for {l, t, w, h} <- if(zoomed, do: [{-5, -3, 8, 1}, {-5, 4, 8, 1}, {-5, -3, 1, 8}, {2, -3, 1, 8}, {-3, -5, 8, 1}, {4, -5, 1, 8}], else: [{-5, -5, 10, 1}, {-5, 4, 10, 1}, {-5, -5, 1, 10}, {4, -5, 1, 10}]) do
      {:rect, x + l * s, y + t * s, w * s, h * s, fill: color}
    end
  end
  defp sign(:close, _, x, y, s, color), do: for(d <- [-5 * s, 5 * s], do: {:line, {x - 5 * s, y - d}, {x + 5 * s, y + d}, 1.2 * s, color})

  # In the middle of the bar, or as near to it as the buttons permit. `room` is its largest width in units.
  defp title(text, room, _, _, _) when text == "" or room < 16, do: []
  defp title(text, room, key, s, color) do
    text = text |> String.slice(0, 500) |> String.replace(~r/[\p{Cc}\p{Zl}\p{Zp}]/u, " ")
    layout = Vole.Text.layout(text, size: 14 * s, width: room * s, rows: 1, cut: "…", align: :left)
    [%{width: width}] = Tuple.to_list(layout.rows)
    x = max(12 * s, min((key.w * s - width) / 2, (12 + room) * s - width))
    {:layout, round(x), (@high * s - layout.height) / 2, layout, color, []}
  end

  @doc "The colors of a theme, with the focus and without it."
  def colors(:dark, true), do: %{back: "303030", line: "f2f2f2", hot: "454545", down: "555555"}
  def colors(:dark, false), do: %{back: "242424", line: "8c8c8c", hot: "383838", down: "484848"}
  def colors(_, true), do: %{back: "e4e4e4", line: "2b2b2b", hot: "d0d0d0", down: "bcbcbc"}
  def colors(_, false), do: %{back: "f4f4f4", line: "9a9a9a", hot: "e2e2e2", down: "d0d0d0"}
  defp pixel(<<r::binary-2, g::binary-2, b::binary-2>>), do: Base.decode16!(b <> g <> r <> "ff", case: :lower)

  # What the compositor cannot do has no button. A window with a largest size does not get as large as the screen.
  defp buttons(st) do
    for {button, true} <- [minimize: Bitwise.band(st.can, 8) != 0, maximize: st.state == :maximized or (Bitwise.band(st.can, 2) != 0 and st.max in [nil, {0, 0}]), close: true], do: button
  end

  # ---------- the pointer ----------

  # What is under the pointer: a button, `:bar` for the rest of the bar, or nil. While a button of the mouse is down, the places can be outside.
  defp hit(%{over: :bar, at: {x, y}} = st, w) when x >= 0 and x < w and y >= 0 and y < @high, do: st |> buttons() |> Enum.reverse() |> Enum.at(floor((w - x) / @button - 1.0e-6), :bar)
  defp hit(_, _), do: nil
  defp hit(st), do: with({w, _} <- units(st.window), do: hit(st, w))

  defp pointer(st, pointer, "enter", [serial, surface, x, y]) do
    over = cond do
      surface == st.bar.surface -> :bar
      st.border && surface == st.border.surface -> :border
      true -> nil
    end
    device(%{st | over: over, at: {x, y}, serial: serial, shape: nil, down: nil}, pointer) |> cursor()
  end
  defp pointer(st, _, "leave", _), do: %{st | over: nil, down: nil}
  defp pointer(st, _, "motion", [_, x, y]) do
    st = %{st | at: {x, y}}
    case st.down do
      {:bar, from, serial} -> if(near?(from, st.at), do: st, else: (top(st, "move", [:seat, serial]); %{st | down: nil, last: nil}))
      _ -> cursor(st)
    end
  end
  defp pointer(%{over: over} = st, _, "button", [serial, time, button, 1]) when over != nil do
    # A popup closes when the person presses outside of it.
    send(st.vole, {:bar, st.window, :press})
    case over == :bar && hit(st) do
      false -> with(place when place != nil and button == @left <- place(st), do: top(st, "resize", [:seat, serial, Wayland.edge(place)])); st
      :bar when button == @left -> press(st, serial, time)
      :bar when button == @right ->
        {x, y} = st.at
        # The place counts from the inside of the window.
        if Bitwise.band(st.can, 1) != 0, do: top(st, "show_window_menu", [:seat, serial, floor(x), floor(y) - @high])
        st
      hit when button == @left -> %{st | down: hit, last: nil}
      _ -> st
    end
  end
  defp pointer(%{down: down} = st, _, "button", [_, _, @left, 0]) when down != nil do
    if hit(st) == down, do: act(st, down)
    %{st | down: nil}
  end
  defp pointer(st, _, _, _), do: st

  defp press(%{last: {before, at}} = st, serial, time) do
    if time - before in 0..@double and near?(at, st.at) do
      if :maximize in buttons(st), do: act(st, :maximize)
      %{st | last: nil}
    else
      press(%{st | last: nil}, serial, time)
    end
  end
  defp press(st, serial, time), do: %{st | down: {:bar, st.at, serial}, last: {time, st.at}}
  defp near?({a, b}, {x, y}), do: abs(a - x) <= @way and abs(b - y) <= @way

  defp act(st, :close), do: send(st.vole, {:window, st.window, 0x0010, 0, 0})
  defp act(st, :minimize), do: top(st, "set_minimized", [])
  defp act(st, :maximize), do: top(st, if(st.state == :maximized, do: "unset_maximized", else: "set_maximized"), [])
  # The seat can be gone.
  defp top(st, request, args) do
    with %{toplevel: top, seat: seat} when top != nil <- Door.wayland_objects(st.window), true <- seat != nil or :seat not in args, do: ask(st, top, request, Enum.map(args, &if(&1 == :seat, do: seat, else: &1)))
  end

  # The place in the border, as in `Vole.grab/2`.
  defp place(%{at: {x, y}, around: {w, h}}) do
    [left, right, top, bottom] = near = [x < @border, x >= w - @border, y < @border, y >= h - @border]
    corner = @border + @corner
    [left, right] = if(top or bottom, do: [x < corner, x >= w - corner], else: [left, right])
    [top, bottom] = if(Enum.any?(Enum.take(near, 2)), do: [y < corner, y >= h - corner], else: [top, bottom])
    cond do
      top and left -> :top_left
      top and right -> :top_right
      bottom and left -> :bottom_left
      bottom and right -> :bottom_right
      top -> :top
      bottom -> :bottom
      left -> :left
      right -> :right
      true -> nil
    end
  end
  defp place(_), do: nil

  @cursors %{left: :left_right, right: :left_right, top: :up_down, bottom: :up_down, top_left: :left_up, bottom_right: :left_up, top_right: :right_up, bottom_left: :right_up}
  # Each shape goes to the compositor one time.
  defp cursor(%{device: device, over: over} = st) when device != nil and over != nil do
    case Map.get(@cursors, over == :border && place(st), :arrow) do
      shape when shape == st.shape -> st
      shape -> ask(st, device, "set_shape", [st.serial, Wayland.shape(shape)]); %{st | shape: shape}
    end
  end
  defp cursor(st), do: st
  # A new one each time, because a mouse that went and came back is another object, and it can have the same number.
  defp device(st, pointer) do
    st = no_device(st)
    with %{} = o <- Door.wayland_objects(st.window), manager when manager != nil <- bind(st, o, "wp_cursor_shape_manager_v1") do
      made = ask(st, manager, "get_pointer", [{:new, "wp_cursor_shape_device_v1"}, pointer])
      ask(st, manager, "destroy")
      with({:ok, device} <- made, do: %{st | device: device}, else: (_ -> st))
    else
      _ -> st
    end
  catch
    :gone -> %{st | device: nil}
  end
  defp no_device(st), do: (if(st.device, do: ask(st, st.device, "destroy")); %{st | device: nil})

  defp finish(st) do
    free(st)
    exit(:normal)
  end
  defp free(st) do
    with {pid, _, _} <- st.job, do: Process.exit(pid, :kill)
    no_device(st)
    # A surface goes after its role.
    for part when part != nil <- [st.border, st.bar], object <- [part.view, part.sub, part.surface], object != nil, do: ask(st, object, "destroy")
    for buffer <- st.buffers, do: ask(st, buffer, "destroy")
  end
end
