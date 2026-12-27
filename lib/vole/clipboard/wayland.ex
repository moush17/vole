defmodule Vole.Clipboard.Wayland do
  @moduledoc false
  # The clipboard and the drops of Wayland (`wl_data_device`, version 1 to 3).
  alias Vole.{Clipboard, Pipe, Png}
  alias Vole.Vk.Door

  @manager "wl_data_device_manager"
  @table [text: ["text/plain;charset=utf-8", "UTF8_STRING", "text/plain"], image: ["image/png"], files: ["text/uri-list"]]
  # The action "copy" of wl_data_device_manager.
  @copy 1

  # `seat` says for which seat the device is. `loose` is the newest offer {object, names}, until an event says what it is for. `selection` is that of the clipboard.
  # `source` is what Vole copied: {object, bytes of each name}. `fallen` is the offer that a process reads now.
  # `window` is `:main`, for the requests. `windows` has the scale x 120 of each window, and `focus` is the one with the keyboard, false for none and nil when nobody said it yet.
  def new, do: %{window: nil, windows: %{}, seat: nil, version: 1, manager: nil, device: nil, focus: nil, loose: nil, selection: nil, drag: nil, fallen: nil, source: nil}

  # The pipe has its own limits.
  def patience, do: 65_000

  def encode(:text, text), do: for(name <- @table[:text], do: {name, text})
  def encode(:image, {w, _, pixels}), do: [{"image/png", Png.pack(w, pixels)}]
  def encode({:type, name}, bytes), do: [{name, bytes}]

  # The connection of an old window is gone, with all of its objects.
  def window(hwnd) do
    forget(:all)
    ready(%{new() | window: hwnd, windows: %{hwnd => 120}})
  end
  def open(s, hwnd), do: %{s | windows: Map.put_new(s.windows, hwnd, 120)}
  # The compositor says nothing more about the focus of this window, and what it says about its drag is late.
  def closed(s, hwnd) do
    over = match?(%{window: ^hwnd}, s.drag)
    if over, do: destroy(s, s.drag.offer)
    %{s | windows: Map.delete(s.windows, hwnd), focus: if(s.focus == hwnd, do: false, else: s.focus), drag: if(over, do: nil, else: s.drag)}
  end

  # The state with a device for the seat of now. Without a window, a seat or the protocol, there is none.
  # shortcut: a new seat counts from the next call or the next focus on. Look at the events of `wl_registry` when a program needs it before.
  defp ready(%{window: nil} = s), do: s
  defp ready(s) do
    with %{seat: seat} = o when seat != nil <- Door.wayland_objects(s.window), {number, _, version} <- List.keyfind(o.globals, @manager, 1) do
      # A new seat can get the number of the old object.
      key = {seat, for({n, "wl_seat", _} <- o.globals, do: n)}
      if s.device && s.seat == key, do: s, else: renew(s, key, o, number, min(version, 3))
    else
      _ -> %{s | device: nil}
    end
  end
  defp renew(s, {seat, _} = key, o, number, version) do
    if s.device && s.version > 1, do: ask(s, s.device, "release")
    for object <- [s.loose, s.selection, s.source], object, do: destroy(s, elem(object, 0))
    if s.drag, do: destroy(s, s.drag.offer)
    if s.device, do: forget(s.device)
    s = %{new() | window: s.window, windows: s.windows, focus: s.focus, fallen: s.fallen}
    # The protocol has no request that ends a manager.
    with {:ok, manager} <- ask(s, o.registry, "bind", [number, @manager, version, {:new, @manager}]), {:ok, device} <- ask(s, manager, "get_data_device", [{:new, "wl_data_device"}, seat]) do
      %{s | manager: manager, device: device, seat: key, version: version}
    else
      _ -> s
    end
  end

  defp ask(s, object, request, args \\ []), do: Door.wayland(s.window, object, request, args)
  defp destroy(s, object) do
    ask(s, object, "destroy")
    forget(object)
  end
  # A new object can get the number of an old one, so its events must not wait here. A descriptor in them is ours.
  defp forget(object) do
    receive do
      {:wayland, o, _, name, args} when o == object or object == :all -> if(name == "send", do: Pipe.close(List.last(args))); forget(object)
    after
      0 -> :ok
    end
  end

  def kinds(s), do: s |> names() |> Clipboard.kinds(@table)
  defp names(%{source: {_, data}}), do: for({name, _} <- data, do: name)
  defp names(%{selection: {_, names}, focus: focus}) when focus != false, do: Enum.reverse(names)
  defp names(_), do: []

  def copy(s, all) do
    s = ready(s)
    with {:device, true} <- {:device, s.device != nil}, {:focus, true} <- {:focus, s.focus != false},
         %{serial: serial} when serial != 0 <- Door.wayland_objects(s.window), {:ok, source} <- ask(s, s.manager, "create_data_source", [{:new, "wl_data_source"}]) do
      for {name, _} <- all, do: ask(s, source, "offer", [name])
      if ask(s, s.device, "set_selection", [source, serial]) == :ok do
        if s.source, do: destroy(s, elem(s.source, 0))
        {:ok, %{s | source: {source, all}}}
      else
        destroy(s, source)
        {{:error, :no_clipboard}, s}
      end
    else
      {:focus, _} -> {{:error, :no_focus}, s}
      %{} -> {{:error, :no_input}, s}
      _ -> {{:error, :no_clipboard}, s}
    end
  end

  def paste(s, kind, limit) do
    s = ready(s)
    name = s |> names() |> Clipboard.pick(kind, @table)
    cond do
      s.device == nil -> {{:error, :no_clipboard}, s}
      s.focus == false -> {{:error, :no_focus}, s}
      name == nil -> {{:error, :empty}, s}
      # The compositor can still have the text from before the last `Vole.copy/1`.
      s.source -> {_, bytes} = List.keyfind(elem(s.source, 1), name, 0); {{:work, fn -> if(byte_size(bytes) > limit, do: {:error, :too_large}, else: decode(kind, bytes)) end}, s}
      true -> {receive_from(s, elem(s.selection, 0), name, kind, limit), s}
    end
  end

  # The other program writes into our pipe.
  defp receive_from(s, offer, name, kind, limit) do
    with {read, write} <- Pipe.open() do
      # The door sends a copy of the descriptor, and raises when the program has too many files. The pipe never ends when our own end stays.
      sent = try do ask(s, offer, "receive", [name, {:fd, write}]) rescue ArgumentError -> :busy after Pipe.close(write) end
      if sent == :ok, do: {:work, fn -> with({:ok, bytes} <- Pipe.read(read, limit), do: decode(kind, bytes)) end}, else: (Pipe.close(read); {:error, if(sent == :busy, do: :busy, else: :empty)})
    else
      nil -> {:error, :busy}
    end
  end

  @doc "The bytes of another program as the value for this one."
  def decode(:text, bytes), do: Clipboard.text(bytes)
  def decode(:image, bytes), do: Clipboard.png(bytes)
  def decode(:files, bytes) do
    files = for line <- String.split(bytes, ["\r\n", "\n"]), file = file(line), do: file
    if files == [], do: {:error, :bad_data}, else: {:ok, files}
  end
  def decode({:type, _}, bytes), do: {:ok, bytes}

  # Only a file of this computer. The host is empty or localhost.
  defp file("file://localhost/" <> path), do: file("file:///" <> path)
  defp file("file:///" <> path) do
    path = "/" <> URI.decode(path)
    if :binary.match(path, <<0>>) == :nomatch, do: path
  end
  defp file(_), do: nil

  def accept(%{drag: %{kind: old} = drag} = s, kind) when old != kind do
    name = kind && Clipboard.pick(drag.names, kind, @table)
    ask(s, drag.offer, "accept", [drag.serial, name])
    if s.version > 2, do: ask(s, drag.offer, "set_actions", if(name, do: [@copy, @copy], else: [0, 0]))
    %{s | drag: %{drag | kind: kind, name: name}}
  end
  def accept(s, _), do: s

  def dropped(%{fallen: offer} = s, offer, good) do
    # Without it, the other program learns that nothing came.
    if good and s.version > 2, do: ask(s, offer, "finish")
    destroy(s, offer)
    %{s | fallen: nil}
  end
  def dropped(s, _, _), do: s

  def event(%{device: device} = s, {:wayland, device, "wl_data_device", name, args}), do: device(name, args, s)
  def event(%{loose: {offer, names}} = s, {:wayland, offer, _, "offer", [name]}), do: {[], %{s | loose: {offer, Clipboard.name(names, name)}}}
  def event(%{drag: %{offer: offer}} = s, {:wayland, offer, _, "action", [action]}), do: {[], put_in(s.drag.action, action)}
  # shortcut: a write that waits keeps its bytes, also after the next copy. At most 6 of them, for 60 s.
  def event(s, {:wayland, object, "wl_data_source", "send", [name, fd]}) do
    bytes = with({^object, all} <- s.source, {_, bytes} <- List.keyfind(all, name, 0), do: bytes, else: (_ -> nil))
    {[{:write, &if(&1 && bytes, do: Pipe.write(fd, bytes), else: Pipe.close(fd))}], s}
  end
  # Another program copied something.
  def event(%{source: {source, _}} = s, {:wayland, source, _, "cancelled", _}) do
    destroy(s, source)
    {[], %{s | source: nil}}
  end
  def event(s, {:window, window, 0x0007, _, _}) when is_map_key(s.windows, window), do: {[], ready(%{s | focus: window})}
  def event(%{focus: focus} = s, {:window, window, 0x0008, _, _}) when focus in [window, nil], do: {[], %{s | focus: false}}
  def event(s, {:window, window, 0x8005, scale, _}) when is_map_key(s.windows, window), do: {[], put_in(s.windows[window], max(scale, 1))}
  def event(s, _), do: {[], s}

  # The names of an offer come right after it.
  defp device("data_offer", [offer], s) do
    if s.loose, do: destroy(s, elem(s.loose, 0))
    {[], %{s | loose: {offer, []}}}
  end
  defp device("selection", [offer], s) do
    if s.selection, do: destroy(s, elem(s.selection, 0))
    if s.loose && elem(s.loose, 0) == offer, do: {[], %{s | selection: s.loose, loose: nil}}, else: {[], %{s | selection: nil}}
  end
  defp device("enter", [serial, surface, x, y, offer], %{loose: {offer, names}} = s) do
    s = %{s | loose: nil}
    if is_map_key(s.windows, surface) do
      names = Enum.reverse(names)
      over(%{s | drag: %{window: surface, offer: offer, serial: serial, names: names, kinds: Clipboard.kinds(names, @table), kind: nil, name: nil, action: 0, at: {x, y}}})
    else
      destroy(s, offer)
      {[], s}
    end
  end
  defp device("motion", [_, x, y], %{drag: %{}} = s), do: over(put_in(s.drag.at, {x, y}))
  defp device("leave", _, %{drag: %{offer: offer}} = s) do
    destroy(s, offer)
    {[{:say, s.drag.window, {:drop, :leave}}], %{s | drag: nil}}
  end
  defp device("drop", _, %{drag: %{offer: offer, kind: kind} = drag} = s) do
    s = %{s | drag: nil}
    # One at a time. The compositor also ends the connection when a drop with no action gets its "finish".
    work = if drag.name && s.fallen == nil && (drag.action != 0 or s.version < 3), do: receive_from(s, offer, drag.name, kind, Clipboard.limit(kind))
    case work do
      {:work, work} -> {[{:drop, drag.window, kind, place(s, drag), offer, work}], %{s | fallen: offer}}
      _ -> destroy(s, offer); {[{:say, drag.window, {:drop, :leave}}], s}
    end
  end
  defp device(_, _, s), do: {[], s}

  defp over(%{drag: drag} = s) do
    {x, y} = place(s, drag)
    {[{:say, drag.window, {:drop, :over, x, y, drag.kinds}}], s}
  end
  defp place(s, %{window: window, at: {x, y}}), do: {floor(x * s.windows[window] / 120), floor(y * s.windows[window] / 120)}
end
