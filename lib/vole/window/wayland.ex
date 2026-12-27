defmodule Vole.Window.Wayland do
  @moduledoc false
  # The state of a window as requests of `xdg_toplevel`, and of the protocols that a compositor can lack.
  alias Vole.{Pipe, Vk.Door, Window}

  @activation "xdg_activation_v1"
  @token "xdg_activation_token_v1"
  @icons "xdg_toplevel_icon_manager_v1"
  # `shape` of `wp_cursor_shape_device_v1`, and 0 for no pointer.
  @shapes %{none: 0, arrow: 1, help: 3, hand: 4, progress: 5, wait: 6, cross: 8, text: 9, move: 13, no: 15, left_right: 26, up_down: 27, right_up: 28, left_up: 29}
  # Milliseconds for an answer of the compositor.
  @wait 2000
  # `resize_edge` of `xdg_toplevel`. Another number ends the connection.
  @edges %{top: 1, bottom: 2, left: 4, top_left: 5, bottom_left: 6, right: 8, top_right: 9, bottom_right: 10}

  def missing(window, new, opts) do
    case Door.wayland_objects(window) do
      :gone -> []
      o ->
        active = List.keymember?(o.globals, @activation, 1)
        for {key, v} <- new, (case {key, v} do
          {:at, _} -> true
          {:on_top, on} -> on
          {:frame, on} -> on and o.decoration == nil and not Vole.TitleBar.possible?(o)
          {:attention, on} -> on and not active
          {:focus, on} -> not on or not active
          {:cursor, cursor} -> no_cursor?(o, cursor)
          {:icon, icon} -> icon != nil and (o.shm == nil or not List.keymember?(o.globals, @icons, 1))
          {:screen, name} -> opts[:state] == :fullscreen and on_output(window, o, name, &(&1 == nil))
          _ -> false
        end), do: key
    end
  end

  @doc "The number of an edge or a corner for `resize`, and of a pointer for `set_shape`."
  def edge(place), do: @edges[place]
  def shape(name), do: @shapes[name]

  @doc "See `Vole.Window.now/1`."
  def now(window), do: with({w, h} when w > 0 <- Door.window_size(window), do: %{size: {w, h}}, else: (_ -> %{}))

  def change(window, changes, %{opts: opts, focused: focused, life: life}) do
    o = Door.wayland_objects(window)
    with %{toplevel: top} when top != nil <- o do
      ask = fn name, args -> Door.wayland(window, top, name, args) end
      with %{app_id: id} <- changes, do: ask.("set_app_id", [id])
      with %{title: title} <- changes, do: ask.("set_title", [title(title)])
      if is_map_key(changes, :min) or is_map_key(changes, :max) do
        {least, most} = limits(opts, if(opts[:scale], do: 120, else: Window.scale(window)), o.bar)
        # A picture can come between two of these, and the smallest size must not be over the old largest one then.
        ask.("set_max_size", [0, 0])
        ask.("set_min_size", least)
        ask.("set_max_size", most)
        # They count with the next picture.
        Window.draw(window)
      end
      if o.decoration && is_map_key(changes, :frame), do: Door.wayland(window, o.decoration, "set_mode", [if(changes.frame, do: 2, else: 1)])
      with %{size: {w, h}} <- changes, do: Door.window_post(window, 0x8011, w, h)
      state(changes[:state] || (is_map_key(changes, :screen) && opts[:state] == :fullscreen && :fullscreen), ask, &on_output(window, o, opts[:screen], &1))
      # The number of the last press. The seat can go in this moment.
      if place = o.seat && changes[:grab], do: if(place == :move, do: ask.("move", [o.seat, o.serial]), else: ask.("resize", [o.seat, o.serial, @edges[place]]))
      # The answer of the compositor must not hold up the next change.
      if changes[:focus] || changes[:attention], do: spawn(fn -> Window.with_window(life); activate(window, o, if(changes[:focus], do: focused || window)) end)
    end
    # The pictures are last, because each one raises when the system gives no memory. A popup has a cursor too, and has no toplevel.
    with %{cursor: cursor} <- changes, %{} <- o, false <- no_cursor?(o, cursor), do: cursor(window, o, cursor)
    with %{icon: icon} <- changes, %{toplevel: top} when top != nil <- o, do: icon(window, o, icon)
  end

  defp state(:normal, ask, _), do: (ask.("unset_fullscreen", []); ask.("unset_maximized", []))
  defp state(:maximized, ask, _), do: (ask.("unset_fullscreen", []); ask.("set_maximized", []))
  defp state(:minimized, ask, _), do: ask.("set_minimized", [])
  defp state(:fullscreen, ask, on), do: on.(&ask.("set_fullscreen", [&1]))
  defp state(_, _, _), do: :ok

  # A compositor without shapes keeps the pointer that it shows.
  defp no_cursor?(o, cursor), do: if(is_tuple(cursor), do: o.shm == nil, else: cursor != :none and not List.keymember?(o.globals, "wp_cursor_shape_manager_v1", 1))

  defp cursor(window, _, name) when is_atom(name), do: Door.window_post(window, 0x800B, @shapes[name], 0)
  defp cursor(window, o, {w, h, _, {x, y}} = picture) do
    scale = Window.scale(window)
    # The size in units must be whole, so the picture gets empty pixels to the right and below.
    step = div(scale, Integer.gcd(scale, 120))
    [to_w, to_h] = for side <- [w, h], do: div(side + step - 1, step) * step
    <<place::64>> = for v <- [to_h * 120 / scale, to_w * 120 / scale, y * 120 / scale, x * 120 / scale], into: <<>>, do: <<round(v)::16>>
    # The door ends the buffer.
    made = Window.to_end(fn -> with buffer when buffer != nil <- buffer(window, o, picture, {to_w, to_h}, {0, 0}), do: Door.window_post(window, 0x800B, buffer, place) end)
    if made == nil, do: failed(window)
  end

  defp icon(window, o, icon) do
    made = Window.to_end(fn ->
      with {number, _, _} <- List.keyfind(o.globals, @icons, 1), {:ok, manager} <- Door.wayland(window, o.registry, "bind", [number, @icons, 1, {:new, @icons}]) do
        made = if icon == nil, do: Door.wayland(window, manager, "set_icon", [o.toplevel, nil]), else: o.shm && pictures(window, o, manager, List.wrap(icon))
        Door.wayland(window, manager, "destroy", [])
        made
      end
    end)
    if made == :failed, do: failed(window)
    # It counts with the next picture.
    Window.draw(window)
  end
  defp pictures(window, o, manager, all) do
    with {:ok, icon} <- Door.wayland(window, manager, "create_icon", [{:new, "xdg_toplevel_icon_v1"}]) do
      # Another buffer than a square one ends the connection.
      buffers = for {w, h, _} = picture <- all, side = max(w, h) do
        buffer = buffer(window, o, picture, {side, side}, {div(side - w, 2), div(side - h, 2)})
        if buffer, do: Door.wayland(window, icon, "add_buffer", [buffer, 1])
        buffer
      end
      # An icon with no picture would take the old one away.
      made = if nil in buffers, do: :failed, else: Door.wayland(window, manager, "set_icon", [o.toplevel, icon])
      # The buffers must live longer than the icon.
      for object <- [icon | buffers], object != nil, do: Door.wayland(window, object, "destroy", [])
      made
    end
  end
  # A window that is gone needs no picture.
  defp failed(window), do: Door.wayland_objects(window) == :gone || raise("the system gave no memory or no file for a picture")

  # shortcut: the pool or the buffer stays until the last window closes when this window closes between two of these requests, as in `activate/3`.
  # A buffer of this size with the picture at the place `{left, top}` and empty pixels around it, or nil.
  defp buffer(window, o, picture, size, place), do: buffer(window, o.shm, argb(picture, size, place), size)
  @doc "A buffer with these bytes, which are those of `Vole.picture/3`, or nil."
  def buffer(window, shm, bytes, {w, h}) do
    size = byte_size(bytes)
    # 1 is MFD_CLOEXEC.
    {file, _} = Pipe.call("memfd_create", [:bytes, 1], "vole\0")
    if file >= 0 do
      try do
        # A file that is too short ends the connection.
        with {^size, _} <- Pipe.call("write", [file, :bytes, size], bytes), {:ok, pool} <- Door.wayland(window, shm, "create_pool", [{:new, "wl_shm_pool"}, {:fd, file}, size]) do
          # Format 0 is ARGB8888.
          made = Door.wayland(window, pool, "create_buffer", [{:new, "wl_buffer"}, 0, w, h, w * 4, 0])
          Door.wayland(window, pool, "destroy", [])
          with {:ok, buffer} <- made, do: buffer, else: (_ -> nil)
        else
          _ -> nil
        end
      after
        Pipe.close(file)
      end
    end
  end

  # Blue, green, red and alpha, and the colors times alpha.
  defp argb(picture, {to_w, to_h}, {left, top}) do
    {w, h, rgba} = {elem(picture, 0), elem(picture, 1), elem(picture, 2)}
    rows = for y <- 0..(h - 1) do
      row = for <<r, g, b, a <- binary_part(rgba, y * w * 4, w * 4)>>, into: "", do: <<div(b * a + 127, 255), div(g * a + 127, 255), div(r * a + 127, 255), a>>
      [<<0::size(left * 32)>>, row, <<0::size((to_w - left - w) * 32)>>]
    end
    IO.iodata_to_binary([<<0::size(top * to_w * 32)>>, rows, <<0::size((to_h - top - h) * to_w * 32)>>])
  end

  # In units of the surface, as those of a window with `scale:` are already. A limit never gets smaller than the least one, and never 0, which is no limit. The compositor counts the title bar too.
  defp limits(opts, scale, bar) do
    least = for v <- Tuple.to_list(opts[:min] || {0, 0}), do: div(v * 120 + scale - 1, scale)
    most = for {v, low} <- Enum.zip(Tuple.to_list(opts[:max] || {0, 0}), least), do: if(v == 0, do: 0, else: max(div(v * 120, scale), max(low, 1)))
    {barred(least, bar), barred(most, bar)}
  end
  defp barred([w, h], bar), do: [w, if(h == 0, do: 0, else: h + bar)]

  # A message has room for 4096 bytes, and a text ends at its first 0. The title ends at a whole character, see `open` in door/src/wayland.cpp.
  defp title(text), do: text |> String.split("\0") |> hd() |> cut()
  defp cut(text) when byte_size(text) <= 4000, do: text
  defp cut(text) do
    <<part::binary-4000, _::binary>> = text
    Enum.find_value(0..3, &(String.valid?(binary_part(part, 0, 4000 - &1)) && binary_part(part, 0, 4000 - &1)))
  end

  # Calls `work` with the output of this name, or with nil. The outputs of the door are only for this call.
  defp on_output(_, _, nil, work), do: work.(nil)
  defp on_output(window, o, name, work) do
    all = for {n, "wl_output", version} when version >= 4 <- o.globals, {:ok, output} <- [Door.wayland(window, o.registry, "bind", [n, "wl_output", 4, {:new, "wl_output"}])], do: output
    until = System.monotonic_time(:millisecond) + @wait
    result = work.(Enum.find(all, fn output ->
      receive do {:wayland, ^output, _, "name", [is]} -> is == name after max(until - System.monotonic_time(:millisecond), 0) -> false end
    end))
    for output <- all, do: Door.wayland(window, output, "release", [])
    result
  end

  # shortcut: the token and the manager stay until the last window closes when this window closes before the answer. Let the door end the objects of a process that is gone when a program
  # opens and closes windows with a mark for days.
  # Asks for the focus, or with nil for a mark only. The compositor looks for the last press of the person, in the window that has the keyboard.
  defp activate(window, o, from) do
    with {number, _, _} <- List.keyfind(o.globals, @activation, 1), {:ok, manager} <- Door.wayland(window, o.registry, "bind", [number, @activation, 1, {:new, @activation}]) do
      with {:ok, token} <- Door.wayland(window, manager, "get_activation_token", [{:new, @token}]) do
        if from && o.seat && o.serial > 0, do: Door.wayland(window, token, "set_serial", [o.serial, o.seat])
        if from, do: Door.wayland(window, token, "set_surface", [from])
        Door.wayland(window, token, "commit", [])
        receive do {:wayland, ^token, _, "done", [text]} -> Door.wayland(window, manager, "activate", [text, window]) after @wait -> :ok end
        Door.wayland(window, token, "destroy", [])
      end
      Door.wayland(window, manager, "destroy", [])
    end
  end
end
