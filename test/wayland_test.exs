Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/compositor.ex", __DIR__)

# The window of Linux with a made-up compositor: the server of support/compositor.ex, on a socket in a scrap folder. It needs no card and no display, only libwayland-client and libxkbcommon.
# The window opens in a second BEAM, because the C library reads WAYLAND_DISPLAY from the environment that its program started with.
# The process of the window in the second BEAM.
{:module, client, code, _} = defmodule Vole.WaylandTest.Client do
  alias Vole.Vk.Door
  def start do
    from = self()
    spawn(fn ->
      Process.register(self(), __MODULE__)
      window = Door.window_open(self(), "Hello é", 0, 0, 640, 480, 5)
      send(from, {:window, window})
      loop(elem(window, 0), nil, [])
    end)
    receive do {:window, window} -> window end
  end
  def child(parent, kind, bytes), do: Door.window_child(Process.whereis(__MODULE__), parent, kind, bytes)
  def second(title, w, h), do: Door.window_open(Process.whereis(__MODULE__), title, 0, 0, w, h, 5)
  @doc "`Door.wayland/4` in the process of the window, so that one gets the events. A wrong argument gives `:bad`."
  def wayland(window, object, request, arguments) do
    send(__MODULE__, {:wayland, self(), [window, object, request, arguments]})
    receive do {:answer, answer} -> answer end
  end
  @doc "`Vole.typing/2` with the part of `Vole` that it needs. From then on the events go through `Vole.Route`."
  def typing(name, opts) do
    send(__MODULE__, {:typing, self(), name, Vole.Typing.check(opts)})
    receive do {:typing_answer, answer} -> answer end
  end
  @doc "Gives one more window its name, with the parts of `Vole` that belong to it. From then on its events come as `{name, event}`."
  def name(name, window) do
    send(__MODULE__, {:name, self(), name, window})
    receive do :named -> :ok end
  end
  @doc "Closes a window with a name, as `Vole.closed/2`."
  def close(name) do
    send(__MODULE__, {:close, self(), name})
    receive do :closed -> :ok end
  end
  @doc "Starts `Vole.Clipboard` for the window. What falls comes to this process, as it comes to `Vole`."
  def clipboard do
    send(__MODULE__, {:clipboard, self()})
    receive do :clipboard -> :ok end
  end
  @doc "`Vole.Clipboard` crashes and starts again, and nobody tells it the windows."
  def crash do
    ref = Process.monitor(Vole.Clipboard)
    Process.exit(Process.whereis(Vole.Clipboard), :kill)
    receive do {:DOWN, ^ref, _, _, _} -> {:ok, _} = GenServer.start(Vole.Clipboard, __MODULE__, name: Vole.Clipboard); :ok end
  end
  @doc "`Vole.paste/2`, with the size and the hash in place of a large text."
  def paste(kind, opts \\ []) do
    case Vole.paste(kind, opts) do
      {:ok, bytes} when byte_size(bytes) > 1000 -> {:ok, byte_size(bytes), :erlang.md5(bytes)}
      other -> other
    end
  end
  def copy(n), do: Vole.copy(text: :binary.copy("a", n))
  @doc "Calls the C library. `bytes` comes after the arguments, and `:bytes` is its address. Returns the low 32 bits of the result and the bytes."
  def libc(name, args, bytes \\ "") do
    n = length(args)
    places = for {:bytes, i} <- Enum.with_index(args), into: "", do: <<i * 8::native-32, n * 8::native-32>>
    block = for(a <- args, into: "", do: <<if(a == :bytes, do: 0, else: a)::native-64>>) <> bytes
    {<<result::native-signed-32, _::32>>, block} = Door.play(<<Door.symbol("libc", name)::native-64, n::native-32, 0::native-32>>, block, places)
    {result, binary_part(block, n * 8, byte_size(bytes))}
  end
  def pipe do
    # O_CLOEXEC
    {0, <<read::native-32, write::native-32>>} = libc("pipe2", [:bytes, 0x80000], <<0::64>>)
    {read, write}
  end
  @doc "Arguments that become very large in a copy, and one text that does not start at a whole byte."
  def large(window, object) do
    big = :binary.copy("a", 100_000_000)
    shared = Enum.reduce(1..40, 1, fn _, t -> {t, t} end)
    <<_::1, text::binary-size(100), _::7>> = :binary.copy(<<0b00110000>>, 101)
    for list <- [List.duplicate(big, 20), [1, {:new, big}], [1, shared], [1, [shared]], [1, text]], do: (try do Door.wayland(window, object, "accept", list) rescue ArgumentError -> :bad end)
  end
  @doc "`Vole.Clipboard` has an object for the clipboard that is gone."
  def no_device, do: :sys.replace_state(Vole.Clipboard, &put_in(&1.sys.device, 12345))
  @doc "The BEAM can open `n` more files."
  def files_left(n) do
    most = File.ls!("/proc/self/fd") |> Enum.map(&String.to_integer/1) |> Enum.max()
    # 7 is RLIMIT_NOFILE.
    {0, limits} = libc("getrlimit", [7, :bytes], <<0::128>>)
    {0, _} = libc("setrlimit", [7, :bytes], <<most + n::native-64, binary_part(limits, 8, 8)::binary>>)
    fds = Stream.repeatedly(fn -> elem(libc("dup", [0]), 0) end) |> Enum.take_while(&(&1 >= 0))
    for fd <- Enum.take(fds, n), do: {0, _} = libc("close", [fd])
    :ok
  end
  @doc "Starts the frames of `Vole.TestSetup.order/4`. `log/1` is memory for them, and `frame/1` is the number of the last one."
  def frames(window, order), do: Door.frame_order(window, Process.whereis(__MODULE__), order)
  def log(id) do
    :persistent_term.put({:log, id}, Door.hold(80))
    elem(:persistent_term.get({:log, id}), 1)
  end
  def frame(id), do: Door.peek(elem(:persistent_term.get({:log, id}), 1), 8) |> :binary.decode_unsigned(:little)
  def quit do
    pid = Process.whereis(__MODULE__)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    receive do {:DOWN, ^ref, _, _, _} -> true end
  end
  def lock(window, on) do
    {keep, at} = Door.hold(56)
    # No limits: the lowest sum is above the highest.
    Door.poke(at + 24, <<1::little-64, 0::64, 1::little-64, 0::64>>)
    :persistent_term.put(:block, {keep, at})
    Door.mouse_lock(window, if(on, do: keep, else: 0), Process.whereis(__MODULE__))
  end
  def sums, do: Door.peek(elem(:persistent_term.get(:block), 1) + 8, 16)
  def events do
    send(__MODULE__, {:events, self()})
    receive do {:events, all} -> all end
  end

  # The part of the state of `Vole` that its modules for typing and for the clipboard need.
  defp vole(window), do: Process.get(:vole, %{windows: %{main: %{hwnd: window}}, route: %{}})
  defp loop(window, half, all) do
    receive do
      {:events, to} -> send(to, {:events, Enum.reverse(all)}); loop(window, half, [])
      :touch -> Process.put(:touch, true); loop(window, half, all)
      {:clipboard, from} ->
        :ets.whereis(Vole) != :undefined || :ets.new(Vole, [:named_table, :public])
        {:ok, _} = GenServer.start(Vole.Clipboard, __MODULE__, name: Vole.Clipboard)
        Vole.Clipboard.window(window)
        send(from, :clipboard)
        loop(window, half, all)
      {:window, ^window, :drop, event} -> loop(window, half, [event | all])
      {:name, from, name, w} ->
        :ets.whereis(Vole) != :undefined || :ets.new(Vole, [:named_table, :public])
        for {n, hwnd} <- [main: window] ++ [{name, w}], do: Vole.Names.open(n, hwnd)
        Vole.Names.put(name, %{came: 1, owner: from, opts: %{}})
        if Process.whereis(Vole.Clipboard), do: Vole.Clipboard.open(w)
        Process.put(:vole, put_in(vole(window).windows[name], %{hwnd: w}))
        send(from, :named)
        loop(window, half, all)
      {:close, from, name} ->
        %{windows: %{^name => %{hwnd: w}}} = st = vole(window)
        Vole.Names.closed(name)
        Vole.Clipboard.closed(w)
        {events, route} = Vole.Typing.closed(name, st)
        Process.put(:vole, put_in(Vole.Route.close(w, %{st | route: route}).windows[name].hwnd, nil))
        send(from, :closed)
        loop(window, half, Enum.reverse(events) ++ all)
      {:window, from, 0x8007, w, l} ->
        {events, down} = if Process.get(:touch), do: {[elem(Vole.Event.decode(0x8007, w, l), 0)], nil}, else: Vole.Event.finger(w, l, Process.get(from, %{}))
        Process.put(from, down)
        loop(window, half, Enum.reverse(if from == window, do: events, else: for(e <- events, do: {from, e})) ++ all)
      {:window, ^window, message, w, l} ->
        if Process.whereis(Vole.Clipboard), do: Vole.Clipboard.event({:window, window, message, w, l}, nil)
        {event, half} = Vole.Event.decode(message, w, l, half)
        loop(window, half, [event || {message, w, l} | all])
      # Another window. One with a name goes through `Vole.Route`.
      message when elem(message, 0) == :window ->
        st = vole(window)
        other = elem(message, 1)
        name = Enum.find_value(st.windows, other, fn {name, w} -> if(w.hwnd == other, do: name) end)
        plain = fn {:window, _, m, w, l} -> [{name, elem(Vole.Event.decode(m, w, l), 0) || {m, w, l}}] end
        {events, route} = case if(name == other and other not in (st.route[:closing] || []), do: :pass, else: Vole.Route.event(message, st)) do
          :pass -> {plain.(message), st.route}
          {:done, events} -> {events, st.route}
          {:done, events, route} -> {events, route}
        end
        if Process.get(:vole), do: Process.put(:vole, %{st | route: route})
        loop(window, half, Enum.reverse(events) ++ all)
      {:wayland, from, args} when is_pid(from) ->
        send(from, {:answer, try do apply(Door, :wayland, args) rescue ArgumentError -> :bad end})
        loop(window, half, all)
      {:typing, from, name, opts} ->
        st = vole(window)
        {answer, events, route} = Vole.Typing.set(name, opts, st)
        Process.put(:vole, %{st | route: route})
        send(from, {:typing_answer, answer})
        loop(window, half, Enum.reverse(events) ++ all)
      event when elem(event, 0) == :wayland ->
        case (st = Process.get(:vole)) && Vole.Route.event(event, st) do
          {:done, events, route} -> Process.put(:vole, %{st | route: route}); loop(window, half, Enum.reverse(events) ++ all)
          _ -> loop(window, half, [event | all])
        end
    end
  end
end

defmodule Vole.WaylandTest do
  use ExUnit.Case
  alias Vole.WaylandTest.Client
  alias VoleTest.Compositor, as: Server
  alias VoleTest.Compositor.Peer
  alias Vole.Vk.Door
  @client {client, code}
  @all [{"wl_compositor", 6}, {"xdg_wm_base", 6}, {"wl_seat", 9}, {"zxdg_decoration_manager_v1", 1}, {"wp_viewporter", 1}, {"wp_fractional_scale_manager_v1", 1},
        {"wp_cursor_shape_manager_v1", 1}, {"zwp_relative_pointer_manager_v1", 1}, {"zwp_pointer_constraints_v1", 1}]

  # Without a library, the text comes before a look at the socket.
  @missing if :os.type() == {:unix, :linux}, do: (
    peer = Peer.start({client, code}, System.tmp_dir!(), "vole-no-compositor")
    {0, why} = :peer.call(peer, Client, :start, [])
    :peer.stop(peer)
    why), else: "Wayland is on Linux only"
  @skip if @missing =~ "there is no Wayland compositor", do: false, else: (IO.puts("skipped: the tests with a made-up compositor, because #{@missing}"); @missing)
  @moduletag skip: @skip

  # The keys of the tests, with the numbers of Linux + 8. Mod2 is Num Lock.
  @keymap """
  xkb_keymap {
    xkb_keycodes { minimum = 8; maximum = 255; <A> = 38; <E> = 26; <DEAD> = 34; <SEMI> = 47; <ENTER> = 36; <KP1> = 87; <KPP> = 86; <SHIFT> = 50; <F5> = 71; <CTRL> = 37; <HASH> = 51; };
    xkb_types {
      type "ONE_LEVEL" { modifiers = none; level_name[Level1] = "Any"; };
      type "TWO_LEVEL" { modifiers = Shift; map[Shift] = Level2; level_name[Level1] = "Base"; level_name[Level2] = "Shift"; };
      type "PAD" { modifiers = Mod2; map[Mod2] = Level2; level_name[Level1] = "Base"; level_name[Level2] = "Number"; };
    };
    xkb_compatibility { interpret Any+AnyOf(all) { action = SetMods(modifiers=modMapMods,clearLocks); }; };
    xkb_symbols {
      key <A> { type = "TWO_LEVEL", [ a, A ] }; key <E> { type = "TWO_LEVEL", [ e, E ] }; key <DEAD> { type = "TWO_LEVEL", [ dead_acute, dead_acute ] };
      key <SEMI> { type = "TWO_LEVEL", [ semicolon, colon ] }; key <ENTER> { type = "ONE_LEVEL", [ Return ] }; key <KP1> { type = "PAD", [ KP_End, KP_1 ] };
      key <KPP> { type = "ONE_LEVEL", [ KP_Add ] }; key <SHIFT> { type = "ONE_LEVEL", repeat = No, [ Shift_L ] }; key <F5> { type = "ONE_LEVEL", [ F5 ] };
      key <CTRL> { type = "ONE_LEVEL", repeat = No, [ Control_L ] }; key <HASH> { type = "TWO_LEVEL", [ numbersign, bar ] };
    };
  };
  """

  setup do
    folder = Path.join(System.tmp_dir!(), "vole-wayland-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)
    %{folder: folder}
  end

  # A window with its first size, 320 x 240 units at the scale 1.5.
  defp open(folder, globals \\ @all) do
    server = Server.start(Path.join(folder, "w"), globals)
    peer = Peer.start(@client, folder, "w")
    task = Task.async(fn -> :peer.call(peer, Client, :start, [], 15_000) end)
    assert_receive {:request, "xdg_toplevel", "set_title", ["Hello é"]}, 5000
    assert_receive {:request, "wl_surface", "commit", []}
    if {"wp_fractional_scale_manager_v1", 1} in globals, do: Server.event(server, "wp_fractional_scale_v1", "preferred_scale", [180])
    configure(server, 320, 240, 7)
    assert_receive {:request, "xdg_surface", "ack_configure", [7]}
    {window, display} = Task.await(task)
    assert window > 0 and display > 0
    {server, peer, window}
  end
  defp configure(server, w, h, serial) do
    Server.event(server, "xdg_toplevel", "configure", [w, h, ""])
    Server.event(server, "xdg_surface", "configure", [serial])
  end
  # All events up to the one that `last` finds, at most 5 s.
  defp events(peer, last, all \\ [], tries \\ 250) do
    all = all ++ :peer.call(peer, Client, :events, [])
    cond do
      Enum.any?(all, last) -> all
      tries == 0 -> flunk("not all events came: #{inspect(all)}")
      true -> Process.sleep(20); events(peer, last, all, tries - 1)
    end
  end
  defp keymap(server, folder, text \\ @keymap, more \\ 0) do
    file = Path.join(folder, "keymap#{System.unique_integer([:positive])}")
    File.write!(file, text <> <<0>>)
    Server.event(server, "wl_keyboard", "keymap", [1, 0, byte_size(text) + 1 + more], file)
  end
  defp keyboard(server, folder) do
    Server.event(server, "wl_seat", "capabilities", [3])
    assert_receive {:request, "wl_seat", "get_keyboard", _}
    keymap(server, folder)
    Server.event(server, "wl_keyboard", "repeat_info", [50, 100])
    Server.event(server, "wl_keyboard", "enter", [1, :surface, ""])
  end
  defp key(server, code, down), do: Server.event(server, "wl_keyboard", "key", [1, 0, code, down])
  defp type(server, code), do: (key(server, code, 1); key(server, code, 0))
  defp modifiers(server, down, locked \\ 0), do: Server.event(server, "wl_keyboard", "modifiers", [1, down, 0, locked, 0])

  test "the sizes, the scale and a close", %{folder: folder} do
    {server, peer, window} = open(folder)
    # The compositor draws the title bar, and the images fill 320 x 240 units.
    assert_received {:request, "zxdg_toplevel_decoration_v1", "set_mode", [2]}
    assert_received {:request, "wp_viewport", "set_destination", [320, 240]}
    assert :peer.call(peer, Door, :window_size, [window]) == {480, 360}
    assert events(peer, fn _ -> true end, [:none]) == [:none, {:scale, 1.5}]
    # A new size, and then the same one again: each one asks for a frame.
    configure(server, 400, 300, 8)
    configure(server, 400, 300, 9)
    assert_receive {:request, "xdg_surface", "ack_configure", [9]}
    assert events(peer, &(&1 == {0xF, 0, 0})) ++ events(peer, fn _ -> true end, [:rest]) |> Enum.reject(&(&1 == :rest)) == [{:size, 600, 450}, {0xF, 0, 0}, {0xF, 0, 0}]
    # After the large size of a maximized window (1) and a fullscreen one (2), a compositor can name no size.
    for {w, h, states, serial} <- [{800, 600, <<1::native-32>>, 20}, {900, 700, <<2::native-32>>, 21}, {0, 0, "", 22}] do
      Server.event(server, "xdg_toplevel", "configure", [w, h, states])
      Server.event(server, "xdg_surface", "configure", [serial])
    end
    assert_receive {:request, "xdg_surface", "ack_configure", [22]}
    assert for({:size, _, _} = e <- events(peer, &(&1 == {:size, 600, 450})), do: e) == [{:size, 1200, 900}, {:size, 1350, 1050}, {:size, 600, 450}]
    # No size keeps the last one.
    configure(server, 0, 0, 10)
    Server.event(server, "wp_fractional_scale_v1", "preferred_scale", [120])
    assert events(peer, &match?({:size, _, _}, &1)) |> Enum.reject(&(&1 == {0xF, 0, 0})) == [{:scale, 1.0}, {:size, 400, 300}]
    assert :peer.call(peer, Door, :window_size, [window]) == {400, 300}
    Server.event(server, "xdg_wm_base", "ping", [77])
    assert_receive {:request, "xdg_wm_base", "pong", [77]}
    Server.event(server, "xdg_toplevel", "close")
    events(peer, &(&1 == :close))
    # After the first size only the driver commits.
    refute_received {:request, "wl_surface", "commit", _}
    :ok = :peer.call(peer, Door, :window_post, [window, 0x8001, 0, 0])
    assert_receive :client_ended
    assert :peer.call(peer, Door, :window_size, [window]) == {0, 0}
    :peer.stop(peer)
  end

  test "a compositor with the least that Vole needs, and one without that", %{folder: folder} do
    {_, peer, window} = open(folder, [{"wl_compositor", 4}, {"xdg_wm_base", 1}])
    assert :peer.call(peer, Door, :window_size, [window]) == {320, 240}
    :peer.stop(peer)
    # Without a scale, the images still fill the window at each moment. A size that no card has is cut.
    File.rm!(Path.join(folder, "w"))
    {server, peer, window} = open(folder, [{"wl_compositor", 4}, {"xdg_wm_base", 1}, {"wp_viewporter", 1}])
    assert_received {:request, "wp_viewport", "set_destination", [320, 240]}
    configure(server, 100_000, 300, 8)
    assert_receive {:request, "wp_viewport", "set_destination", [100_000, 300]}
    # The first message says that this compositor draws no frame.
    assert events(peer, &(&1 == {0xF, 0, 0})) == [{0x8013, 2, 15}, {:size, 16384, 300}, {0xF, 0, 0}]
    assert :peer.call(peer, Door, :window_size, [window]) == {16384, 300}
    :peer.stop(peer)
    File.rm!(Path.join(folder, "w"))
    Server.start(Path.join(folder, "w"), [{"wl_compositor", 4}])
    peer = Peer.start(@client, folder, "w")
    assert {0, "the compositor has no xdg_wm_base"} = :peer.call(peer, Client, :start, [])
    :peer.stop(peer)
  end

  test "keys", %{folder: folder} do
    {server, peer, _} = open(folder)
    keyboard(server, folder)
    events(peer, &(&1 == {:focus, true}))
    type(server, 30)
    modifiers(server, 1)
    type(server, 30)
    type(server, 39)
    modifiers(server, 0)
    type(server, 28)
    # A dead key and its letter are one character.
    type(server, 26)
    type(server, 18)
    # Ctrl+A is a command.
    modifiers(server, 4)
    type(server, 30)
    modifiers(server, 0)
    # The keypad follows Num Lock.
    type(server, 79)
    modifiers(server, 0, 16)
    type(server, 79)
    type(server, 78)
    modifiers(server, 0)
    # The number of this keysym is the one of End on Windows.
    type(server, 43)
    type(server, 63)
    pair = fn key, text -> [{:key, :down, key}] ++ List.wrap(text && {:char, text}) ++ [{:key, :up, key}] end
    all = events(peer, &(&1 == {:key, :up, {:f, 5}}))
    dead = Enum.find_index(all, &(&1 == {:char, "é"}))
    assert dead, "no é: #{inspect(all)}"
    # A character below a space (here Enter) is no event.
    assert Enum.reject(all, &match?({0x102, _, _}, &1)) == pair.("A", "a") ++ pair.("A", "A") ++ pair.({:code, 0xBA}, ":") ++ pair.(:enter, nil) ++ pair.({:code, 0xFE51}, nil) ++ pair.("E", "é") ++
      pair.("A", nil) ++ pair.(:end, nil) ++ pair.({:pad, "1"}, "1") ++ pair.({:pad, "+"}, "+") ++ pair.({:code, 0x23}, "#") ++ pair.({:f, 5}, nil)

    # The first repeat comes after 100 ms, then one each 20 ms, and none after the focus is gone.
    key(server, 30, 1)
    Process.sleep(300)
    Server.event(server, "wl_keyboard", "leave", [1, :surface])
    all = events(peer, &(&1 == {:focus, false}))
    repeats = Enum.count(all, &(&1 == {:key, :repeat, "A"}))
    assert repeats in 5..12 and Enum.count(all, &(&1 == {:char, "a"})) == repeats + 1
    Process.sleep(100)
    assert :peer.call(peer, Client, :events, []) == []
    :peer.stop(peer)
  end

  test "the pointer, the buttons, the wheel and the lock", %{folder: folder} do
    {server, peer, window} = open(folder)
    keyboard(server, folder)
    pointer = &Server.event(server, "wl_pointer", &1, &2)
    pointer.("enter", [5, :surface, 10, 20])
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [5, 1]}
    pointer.("motion", [0, -2.5, 100.5])
    for {button, down} <- [{0x110, 1}, {0x111, 1}, {0x110, 0}, {0x111, 0}, {0x113, 1}, {0x113, 0}], do: pointer.("button", [1, 0, button, down])
    # One step to the hand, a half step to the right, and a way of 10 units on a pad.
    pointer.("axis", [0, 0, 15]); pointer.("axis_value120", [0, 120]); pointer.("frame", [])
    pointer.("axis", [0, 1, 7]); pointer.("axis_value120", [1, 60]); pointer.("frame", [])
    pointer.("axis", [0, 0, -10]); pointer.("frame", [])
    all = events(peer, &(&1 == {:wheel, :up_down, 1.0}))
    assert Enum.drop_while(all, &(not match?({:mouse, _, _, _}, &1))) == [{:mouse, :move, 15, 30}, {:mouse, :move, -4, 150}, {:mouse, :down, :left, -4, 150}, {:mouse, :down, :right, -4, 150},
      {:mouse, :up, :left, -4, 150}, {:mouse, :free}, {:mouse, :up, :right, -4, 150}, {:mouse, :down, :x1, -4, 150}, {:mouse, :free}, {:mouse, :up, :x1, -4, 150},
      {:wheel, :up_down, -1.0}, {:wheel, :left_right, 0.5}, {:wheel, :up_down, 1.0}]

    lock = fn on -> :ok = :peer.call(peer, Client, :lock, [window, on]) end
    move = fn x, y -> Server.event(server, "zwp_relative_pointer_v1", "relative_motion", [0, 0, 0, 0, x, y]) end
    lock.(true)
    assert_receive {:request, "zwp_pointer_constraints_v1", "lock_pointer", [_, _, _, 0, 1]}
    Server.event(server, "zwp_locked_pointer_v1", "locked")
    events(peer, &(&1 == {:mouse, :locked}))
    assert_receive {:request, "wl_pointer", "set_cursor", [5, 0, 0, 0]}
    # Parts of a count come together.
    move.(3, -7); move.(0.5, 0); move.(0.5, -0.25)
    lock.(false)
    events(peer, &(&1 == {:mouse, :unlocked}))
    assert_receive {:request, "zwp_locked_pointer_v1", "destroy", []}
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [5, 1]}
    # The compositor gives no lock: the answer comes after 500 ms.
    lock.(true)
    events(peer, &(&1 == {:mouse, :unlocked}))
    # The lock ends with the focus, and the program hears it first.
    lock.(true)
    assert_receive {:request, "zwp_pointer_constraints_v1", "lock_pointer", _}
    assert_receive {:request, "zwp_pointer_constraints_v1", "lock_pointer", _}
    Server.event(server, "zwp_locked_pointer_v1", "locked")
    move.(4, 5)
    events(peer, &(&1 == {:mouse, :locked}))
    Server.event(server, "wl_keyboard", "leave", [1, :surface])
    assert events(peer, &(&1 == {:focus, false})) == [{:mouse, :unlocked}, {:focus, false}]
    assert :peer.call(peer, Client, :sums, []) == <<4::little-signed-64, 5::little-signed-64>>
    # Without the focus there is no lock.
    lock.(true)
    events(peer, &(&1 == {:mouse, :unlocked}))
    refute_receive {:request, "zwp_pointer_constraints_v1", "lock_pointer", _}, 100
    :peer.stop(peer)
  end

  test "without cursor shapes a lock leaves the pointer as it is", %{folder: folder} do
    {server, peer, window} = open(folder, List.keydelete(@all, "wp_cursor_shape_manager_v1", 0))
    keyboard(server, folder)
    Server.event(server, "wl_pointer", "enter", [5, :surface, 10, 20])
    events(peer, &match?({:mouse, :move, _, _}, &1))
    :ok = :peer.call(peer, Client, :lock, [window, true])
    assert_receive {:request, "zwp_pointer_constraints_v1", "lock_pointer", _}
    Server.event(server, "zwp_locked_pointer_v1", "locked")
    events(peer, &(&1 == {:mouse, :locked}))
    :ok = :peer.call(peer, Client, :lock, [window, false])
    events(peer, &(&1 == {:mouse, :unlocked}))
    # The answer to a ping comes after all requests from before it.
    Server.event(server, "xdg_wm_base", "ping", [78])
    assert_receive {:request, "xdg_wm_base", "pong", [78]}
    refute_received {:request, "wl_pointer", "set_cursor", _}
    :peer.stop(peer)
  end

  test "the keys of a keyboard that is not Latin have Latin names, and its letters stay", %{folder: folder} do
    {server, peer, _} = open(folder)
    keyboard(server, folder)
    # The first key has only a Russian letter. The others stand on a second keyboard too, one of them at another place than on most.
    text = Enum.reduce([{"[ a, A ]", "[ Cyrillic_ef, Cyrillic_EF ]"}, {"[ e, E ]", "symbols[Group1] = [ Greek_epsilon, Greek_EPSILON ], symbols[Group2] = [ z, Z ]"},
      {"[ semicolon, colon ]", "symbols[Group1] = [ Cyrillic_zhe, Cyrillic_ZHE ], symbols[Group2] = [ semicolon, colon ]"}], @keymap, fn {old, new}, text -> String.replace(text, old, new) end)
    keymap(server, folder, text)
    for code <- [30, 18, 39], do: type(server, code)
    # With Ctrl, no letter comes.
    modifiers(server, 4)
    type(server, 30)
    type(server, 43)
    all = events(peer, &(&1 == {:key, :up, {:code, ?#}}))
    assert for({:key, :down, key} <- all, do: key) == ["A", "Z", {:code, 0xBA}, "A", {:code, ?#}], inspect(all)
    assert for({:char, letter} <- all, do: letter) == ["ф", "ε", "ж"]
    :peer.stop(peer)
  end

  test "another keymap, and a mouse and a keyboard that go away and come back", %{folder: folder} do
    {server, peer, window} = open(folder)
    keyboard(server, folder)
    # The key that is down stops its repeat, because its number can be another key now.
    key(server, 30, 1)
    events(peer, &(&1 == {:key, :repeat, "A"}))
    keymap(server, folder, String.replace(@keymap, "[ a, A ]", "[ b, B ]"))
    # A file that is shorter than its size changes nothing.
    keymap(server, folder, @keymap, 100_000)
    type(server, 30)
    assert events(peer, &(&1 == {:key, :up, "B"})) |> Enum.reject(&(&1 in [{:key, :repeat, "A"}, {:char, "a"}])) == [{:key, :down, "B"}, {:char, "b"}, {:key, :up, "B"}]
    Process.sleep(150)
    assert :peer.call(peer, Client, :events, []) == []

    Server.event(server, "wl_pointer", "enter", [5, :surface, 10, 20])
    :ok = :peer.call(peer, Client, :lock, [window, true])
    assert_receive {:request, "zwp_pointer_constraints_v1", "lock_pointer", _}
    Server.event(server, "zwp_locked_pointer_v1", "locked")
    Server.event(server, "wl_pointer", "button", [1, 0, 0x110, 1])
    events(peer, &(&1 == {:mouse, :down, :left, 15, 30}))
    # Without the mouse, then without the keyboard too.
    Server.event(server, "wl_seat", "capabilities", [2])
    assert_receive {:request, "wl_pointer", "release", []}
    assert_received {:request, "zwp_locked_pointer_v1", "destroy", []}
    key(server, 30, 1)
    Server.event(server, "wl_seat", "capabilities", [0])
    assert_receive {:request, "wl_keyboard", "release", []}
    assert events(peer, &(&1 == {:focus, false})) == [{:mouse, :unlocked}, {:mouse, :free}, {:key, :down, "B"}, {:char, "b"}, {:focus, false}]
    Process.sleep(150)
    assert :peer.call(peer, Client, :events, []) == []
    keyboard(server, folder)
    type(server, 30)
    assert events(peer, &(&1 == {:key, :up, "A"})) == [{:focus, true}, {:key, :down, "A"}, {:char, "a"}, {:key, :up, "A"}]
    # The seat goes, and another one comes.
    Server.event(server, "wl_registry", "global_remove", [3])
    assert_receive {:request, "wl_seat", "release", []}
    Server.event(server, "wl_registry", "global", [20, "wl_seat", 9])
    assert_receive {:request, "wl_registry", "bind", [20, "wl_seat", 9, _]}
    keyboard(server, folder)
    # The program also hears about the globals.
    assert events(peer, &(&1 == {:focus, true})) |> Enum.reject(&(elem(&1, 0) == :wayland)) == [{:focus, false}, {:focus, true}]
    :peer.stop(peer)
  end

  test "a compositor that hangs", %{folder: folder} do
    # The system takes the connection, and nobody answers.
    {:ok, socket} = :socket.open(:local, :stream)
    :ok = :socket.bind(socket, %{family: :local, path: Path.join(folder, "w")})
    :ok = :socket.listen(socket)
    peer = Peer.start(@client, folder, "w")
    assert {0, "the Wayland compositor gave no answer in 10 s"} = :peer.call(peer, Client, :start, [], 15_000)
    :peer.stop(peer)
  end

  test "a compositor with old seats: steps of the wheel as whole numbers, and no seat below version 5", %{folder: folder} do
    {server, peer, _} = open(folder, [{"wl_compositor", 4}, {"xdg_wm_base", 1}, {"wl_seat", 4}, {"wl_seat", 7}])
    assert_received {:request, "wl_registry", "bind", [4, "wl_seat", 7, _]}
    Server.event(server, "wl_seat", "capabilities", [1])
    assert_receive {:request, "wl_seat", "get_pointer", _}
    pointer = &Server.event(server, "wl_pointer", &1, &2)
    pointer.("enter", [5, :surface, 10, 20])
    # Two steps to the hand. The way of 30 units is the same move, so it does not count.
    pointer.("axis_discrete", [0, 2]); pointer.("axis", [0, 0, 30]); pointer.("frame", [])
    assert events(peer, &(&1 == {:wheel, :up_down, -2.0})) == [{0x8013, 2, 15}, {:mouse, :move, 10, 20}, {:wheel, :up_down, -2.0}]
    :peer.stop(peer)
  end

  test "the height of a title bar that Elixir draws, and the pointer over it", %{folder: folder} do
    {server, peer, window} = open(folder, @all ++ [{"wl_subcompositor", 1}])
    door = &:peer.call(peer, Door, &1, [window | &2])
    size = fn w, h -> assert_receive {:request, "wp_viewport", "set_destination", [^w, ^h]} end
    # Nobody said "client side" yet.
    refute_received {:request, "xdg_surface", "set_window_geometry", _}
    # A size of the compositor loses the bar, and a size of the program does not.
    assert door.(:window_post, [0x8013, 32, 0]) == :ok
    size.(320, 208)
    assert_receive {:request, "xdg_surface", "set_window_geometry", [0, -32, 320, 240]}
    configure(server, 400, 332, 8)
    size.(400, 300)
    door.(:window_post, [0x8011, 300, 150])
    size.(200, 100)
    assert_receive {:request, "xdg_surface", "set_window_geometry", [0, -32, 200, 132]}
    assert door.(:wayland_objects, []).bar == 32
    # Fullscreen has none, and after it the size from before counts.
    Server.event(server, "xdg_toplevel", "configure", [1280, 800, <<2::native-32>>])
    Server.event(server, "xdg_surface", "configure", [9])
    size.(1280, 800)
    assert_receive {:request, "xdg_surface", "set_window_geometry", [0, 0, 1280, 800]}
    configure(server, 0, 0, 10)
    size.(200, 100)
    door.(:window_post, [0x8013, 0, 0])
    assert_receive {:request, "xdg_surface", "set_window_geometry", [0, 0, 200, 100]}

    # What the compositor says about frames. 1 is "client side", and 2 "server side".
    Server.event(server, "zxdg_toplevel_decoration_v1", "configure", [1])
    Server.event(server, "xdg_toplevel", "wm_capabilities", [<<2::native-32, 4::native-32, 9::native-32>>])
    Server.event(server, "zxdg_toplevel_decoration_v1", "configure", [2])
    assert for({0x8013, bare, can} <- events(peer, &match?({0x8013, 0, _}, &1)), do: {bare, can}) == [{1, 15}, {1, 10}, {0, 10}]

    # The process that made a surface gets the pointer over it, and the window does not.
    Server.event(server, "wl_seat", "capabilities", [1])
    assert_receive {:request, "wl_seat", "get_pointer", _}
    %{compositor: compositor, pointer: pointer} = door.(:wayland_objects, [])
    {:ok, surface} = :peer.call(peer, Client, :wayland, [window, compositor, "create_surface", [{:new, "wl_surface"}]])
    Server.event(server, "wl_pointer", "enter", [5, :surface, 10, 20])
    Server.event(server, "wl_pointer", "button", [6, 1000, 0x110, 1])
    Server.event(server, "wl_pointer", "leave", [7, :surface])
    heard = events(peer, &match?({:wayland, _, _, "leave", _}, &1))
    assert for({:wayland, ^pointer, "wl_pointer", name, args} <- heard, do: {name, args}) == [{"enter", [5, surface, 10.0, 20.0]}, {"button", [6, 1000, 0x110, 1]}, {"leave", [7, surface]}]
    refute Enum.any?(heard, &match?({:mouse, _, _, _}, &1) or match?({:mouse, _, _, _, _}, &1))
    :peer.stop(peer)
  end

  test "the compositor ends, and a window whose process is gone closes", %{folder: folder} do
    {server, peer, window} = open(folder)
    Server.stop(server)
    assert {0x8003, error, 0} = events(peer, &match?({0x8003, _, _}, &1)) |> List.last()
    assert error in [32, 104]
    assert :peer.call(peer, Door, :window_size, [window]) == {0, 0}
    :ok = :peer.call(peer, Door, :window_post, [window, 0x8001, 0, 0])
    :peer.stop(peer)
    File.rm!(Path.join(folder, "w"))

    {server, peer, window} = open(folder)
    {over, _} = more(server, peer, :popup, [100, 50], popup(window))
    requests()
    true = :peer.call(peer, Client, :quit, [])
    Server.event(server, "xdg_toplevel", "close")
    # The window leaves the screen, the popup over it first, and the connection stays for the driver.
    assert for({interface, "destroy", _} <- requests(), do: interface) == ["xdg_popup", "xdg_surface", "zxdg_toplevel_decoration_v1", "xdg_toplevel", "xdg_surface"]
    assert :peer.call(peer, Door, :window_size, [window]) == {480, 360}
    for w <- [over, window], do: :ok = :peer.call(peer, Door, :window_post, [w, 0x8001, 0, 0])
    assert_receive :client_ended
    :peer.stop(peer)
  end

  # All requests that came so far, without the ones of other interfaces when `only` is a list.
  defp requests(all \\ []) do
    receive do {:request, interface, name, args} -> requests([{interface, name, args} | all]) after 100 -> Enum.reverse(all) end
  end
  # Opens one more window, and gives it a size: a popup or a normal one.
  defp more(server, peer, kind, size, call) do
    task = Task.async(fn -> apply(:peer, :call, [peer | call] ++ [15_000]) end)
    # The answers of the made-up compositor go to the newest objects, so all of the window must be there.
    assert_receive {:request, "wl_surface", "commit", []}, 5000
    if kind == :popup, do: Server.event(server, "xdg_popup", "configure", [0, 0 | size]), else: Server.event(server, "xdg_toplevel", "configure", size ++ [""])
    Server.event(server, "xdg_surface", "configure", [9])
    {window, _} = opened = Task.await(task)
    assert window > 0
    opened
  end
  defp popup(parent, side \\ 0), do: [Client, :child, [parent, :popup, <<150::little-32, 75::little-32, 30::little-32, 15::little-32, 60::little-32, 30::little-32, side::little-32>>]]

  test "two windows and popups share one connection", %{folder: folder} do
    {server, peer, a} = open(folder)
    {b, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    assert :peer.call(peer, Door, :window_size, [b]) == {200, 100}
    all = requests()
    assert Enum.sort(for {"wl_registry", "bind", [_, name | _]} <- all, do: name) == Enum.sort(for {name, _} <- @all, do: name)
    [role, _] = for {"xdg_wm_base", "get_xdg_surface", [id, _]} <- all, do: id
    [surface, _] = for {"wl_compositor", "create_surface", [id]} <- all, do: id

    # A press gives the number that a popup needs to get all input.
    Server.event(server, "wl_seat", "capabilities", [1])
    assert_receive {:request, "wl_seat", "get_pointer", _}
    Server.event(server, "wl_pointer", "enter", [5, surface, 1, 1])
    Server.event(server, "wl_pointer", "button", [9, 0, 0x110, 1])
    events(peer, &match?({:mouse, :down, :left, _, _}, &1))
    {p, _} = more(server, peer, :popup, [100, 50], popup(a))
    assert :peer.call(peer, Door, :window_size, [p]) == {150, 75}
    all = requests()
    # 1.5 pixels are one unit.
    assert for({"xdg_positioner", name, args} <- all, do: {name, args}) ==
      [{"set_size", [100, 50]}, {"set_anchor_rect", [20, 10, 40, 20]}, {"set_anchor", [6]}, {"set_gravity", [8]}, {"set_constraint_adjustment", [11]}, {"destroy", []}]
    assert [[_, ^role, _]] = for {"xdg_surface", "get_popup", args} <- all, do: args
    assert [[_, 9]] = for {"xdg_popup", "grab", args} <- all, do: args
    # The mouse goes from the window to the popup.
    Server.event(server, "wl_pointer", "leave", [1, surface])
    Server.event(server, "wl_pointer", "enter", [6, :surface, 2, 4])
    assert [{:mouse, :free}, {^p, {:mouse, :move, 3, 6}}] = events(peer, &match?({^p, {:mouse, _, _, _}}, &1)) |> Enum.reject(&match?({^b, _}, &1)) |> Enum.reject(&match?({^p, {:scale, _}}, &1)) |> Enum.reject(&(&1 == {0xF, 0, 0}))

    # A popup over the popup. Then a new one over the window closes both, the topmost one first.
    {q, _} = more(server, peer, :popup, [100, 50], popup(p, 2))
    requests()
    {r, _} = more(server, peer, :popup, [100, 50], popup(a, 1))
    ends = fn all -> for {interface, "destroy", _} <- all, interface != "xdg_positioner", do: interface end
    assert ends.(requests()) == ["xdg_popup", "xdg_surface", "xdg_popup", "xdg_surface"]
    assert for({w, :close} <- events(peer, &(&1 == {p, :close})), do: w) == [q, p]
    for w <- [q, p], do: :ok = :peer.call(peer, Door, :window_post, [w, 0x8001, 0, 0])
    assert ends.(requests()) == List.flatten(List.duplicate(["wp_viewport", "wp_fractional_scale_v1", "wl_surface"], 2))
    # The window under a popup closes: the popup goes first.
    :ok = :peer.call(peer, Door, :window_post, [a, 0x8001, 0, 0])
    assert ends.(requests()) == ["xdg_popup", "xdg_surface", "zxdg_toplevel_decoration_v1", "xdg_toplevel", "xdg_surface", "wp_viewport", "wp_fractional_scale_v1", "wl_surface"]
    assert {r, :close} in events(peer, &(&1 == {r, :close}))
    assert {0, "the parent of the window is closed"} = :peer.call(peer, Client, :child, [a, :child, <<0::224>>])
    assert {0, "the parent of the window is closed"} = :peer.call(peer, Client, :child, [r, :popup, <<0::224>>])
    :ok = :peer.call(peer, Door, :window_post, [r, 0x8001, 0, 0])

    # The other window lives. Its child gets a title that is too long, and that ends at a whole character.
    {c, _} = more(server, peer, :normal, [50, 50], [Client, :child, [b, :child, <<50::little-32, 50::little-32, 0::160, "a", String.duplicate("é", 3000)::binary>>]])
    all = requests()
    assert [[_]] = for {"xdg_toplevel", "set_parent", args} <- all, do: args
    assert ["a" <> String.duplicate("é", 1999)] == for({"xdg_toplevel", "set_title", [title]} <- all, do: title)
    # The compositor refuses a popup before it has a size.
    task = Task.async(fn -> apply(:peer, :call, [peer | popup(b)]) end)
    assert_receive {:request, "xdg_surface", "get_popup", _}
    Server.event(server, "xdg_popup", "popup_done")
    assert Task.await(task) == {0, "the compositor closed the popup at once"}
    # The same with the size and the end in one go.
    task = Task.async(fn -> apply(:peer, :call, [peer | popup(b)]) end)
    assert_receive {:request, "xdg_surface", "get_popup", _}
    assert_receive {:request, "wl_surface", "commit", []}
    Server.events(server, [{"xdg_popup", "configure", [0, 0, 100, 50]}, {"xdg_surface", "configure", [9]}, {"xdg_popup", "popup_done", []}])
    assert Task.await(task) == {0, "the compositor closed the popup at once"}
    Server.event(server, "xdg_wm_base", "ping", [79])
    assert_receive {:request, "xdg_wm_base", "pong", [79]}
    for {kind, bytes} <- [{:other, <<0::224>>}, {:popup, <<0::216>>}, {:popup, <<0::192, 4::little-32>>}], do: assert {:badarg, _} = catch_error(:peer.call(peer, Client, :child, [b, kind, bytes])) |> reason()
    :ok = :peer.call(peer, Door, :window_post, [b, 0x8001, 0, 0])
    refute_receive :client_ended, 100
    :ok = :peer.call(peer, Door, :window_post, [c, 0x8001, 0, 0])
    assert_receive :client_ended

    # A new window gets a new connection. When that one ends, the next window gets one too, also with the old window still there.
    for close_first <- [true, false] do
      requests()
      File.rm!(Path.join(folder, "w"))
      server = Server.start(Path.join(folder, "w"), @all)
      {w, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["again", 300, 200]])
      :peer.call(peer, Client, :events, [])
      if close_first do
        :ok = :peer.call(peer, Door, :window_post, [w, 0x8001, 0, 0])
        assert_receive :client_ended
        Server.stop(server)
      else
        Server.stop(server)
        events(peer, &match?({^w, {0x8003, _, 0}}, &1))
        File.rm!(Path.join(folder, "w"))
        server = Server.start(Path.join(folder, "w"), @all)
        {next, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["next", 300, 200]])
        :ok = :peer.call(peer, Door, :window_post, [w, 0x8001, 0, 0])
        Server.event(server, "xdg_toplevel", "configure", [40, 30, <<2::native-32>>])
        Server.event(server, "xdg_surface", "configure", [10])
        assert {next, {:state, :fullscreen}} in events(peer, &(&1 == {next, {:size, 40, 30}}))
      end
    end
    :peer.stop(peer)
  end

  test "a window that closes while its frame thread waits, and the other one goes on", %{folder: folder} do
    {server, peer, a} = open(folder)
    {b, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    zero = :peer.call(peer, Door, :symbol, ["libc", "abs"])
    for {w, id} <- [{a, 1}, {b, 2}], do: assert(:peer.call(peer, Client, :frames, [w, Vole.TestSetup.order(w, id, :peer.call(peer, Client, :log, [id]), zero)]) == :ok)
    # Each thread asks for its own refresh. This compositor gives no answer, so after the first frame each frame waits 100 ms.
    Process.sleep(250)
    for id <- [1, 2], do: assert(:peer.call(peer, Client, :frame, [id]) > 0)
    :ok = :peer.call(peer, Door, :window_post, [b, 0x8001, 0, 0])
    events(peer, &match?({^b, {2, 0, 0}}, &1))
    n = :peer.call(peer, Client, :frame, [1])
    Process.sleep(500)
    assert :peer.call(peer, Client, :frame, [1]) > n + 1
    assert for(w <- [b, b, a], do: :peer.call(peer, Door, :frame_stop, [w])) == [:ok, :ok, :ok]
    # The thread of the window that is gone ends. The other one waits for the next order.
    Process.sleep(1500)
    assert for(w <- [a, b], do: :peer.call(peer, Door, :test_lost, [w])) == [:ok, :gone]
    :peer.stop(peer)
  end

  test "the last message of a window says that its name is free", %{folder: folder} do
    {server, peer, window} = open(folder)
    # The compositor closes the popup, and Elixir opens the next one before it reads that. The next one can get the same name.
    names = for _ <- 1..5 do
      {p, _} = more(server, peer, :popup, [100, 50], popup(window))
      Server.event(server, "xdg_popup", "popup_done")
      Server.event(server, "xdg_wm_base", "ping", [81])
      assert_receive {:request, "xdg_wm_base", "pong", [81]}
      :ok = :peer.call(peer, Door, :window_post, [p, 0x8001, 0, 0])
      p
    end
    :ok = :peer.call(peer, Door, :window_post, [window, 0x8001, 0, 0])
    all = events(peer, &(&1 == {2, 0, 0}))
    assert for({p, what} when what in [:close, {2, 0, 0}] <- all, do: {p, what}) == Enum.flat_map(names, &[{&1, :close}, {&1, {2, 0, 0}}])
    # A popup starts with the scale of its window, and says so.
    assert for({p, {:scale, 1.5}} <- all, do: p) == names
    assert List.last(all) == {2, 0, 0}
    :peer.stop(peer)
  end

  test "a finger and a dead key count only for their window", %{folder: folder} do
    {server, peer, _} = open(folder)
    assert_receive {:request, "wl_compositor", "create_surface", [surface]}
    {b, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    Server.event(server, "wl_seat", "capabilities", [6])
    assert_receive {:request, "wl_seat", "get_touch", _}
    Server.event(server, "wl_touch", "down", [1, 0, surface, 7, 10, 20])
    Server.event(server, "wl_touch", "down", [2, 0, :surface, 8, 2, 4])
    assert events(peer, &match?({^b, {:mouse, :down, _, _, _}}, &1)) |> Enum.take(-4) == [{:mouse, :move, 15, 30}, {:mouse, :down, :left, 15, 30}, {b, {:mouse, :move, 2, 4}}, {b, {:mouse, :down, :left, 2, 4}}]
    keymap(server, folder)
    Server.event(server, "wl_keyboard", "enter", [1, surface, ""])
    type(server, 26)
    Server.event(server, "wl_keyboard", "leave", [1, surface])
    Server.event(server, "wl_keyboard", "enter", [1, :surface, ""])
    type(server, 18)
    assert {b, {:char, "e"}} in events(peer, &match?({^b, {:key, :up, "E"}}, &1))
    :peer.stop(peer)
  end

  test "a request that fails inside the library ends the connection", %{folder: folder} do
    {server, peer, window} = open(folder, @all ++ [{"wl_data_device_manager", 3}])
    ask = fn object, request, args -> :peer.call(peer, Client, :wayland, [window, object, request, args]) end
    o = :peer.call(peer, Door, :wayland_objects, [window])
    {:ok, manager} = ask.(o.registry, "bind", [10, "wl_data_device_manager", 3, {:new, "wl_data_device_manager"}])
    {:ok, device} = ask.(manager, "get_data_device", [{:new, "wl_data_device"}, o.seat])
    assert_receive {:request, "wl_data_device_manager", "get_data_device", _}
    Server.event(server, "wl_data_device", "data_offer", [{:new, "wl_data_offer"}])
    assert {:wayland, ^device, _, _, [offer]} = events(peer, &match?({:wayland, _, _, "data_offer", _}, &1)) |> List.last()
    # Room for one more descriptor: the door makes its copy, and the library cannot make its own. The compositor says nothing.
    :peer.call(peer, Client, :files_left, [1])
    ask.(offer, "receive", ["text/plain", {:fd, 0}])
    # 24 is EMFILE.
    assert {0x8003, 24, 0} in events(peer, &match?({0x8003, _, _}, &1))
    :peer.stop(peer)
  end
  defp reason({:exception, reason, _}), do: {reason, nil}
  defp reason({reason, stack}) when is_list(stack), do: {reason, nil}
  defp reason(other), do: {other, nil}

  test "touch, as the mouse and as fingers", %{folder: folder} do
    {server, peer, window} = open(folder)
    Server.event(server, "wl_seat", "capabilities", [4])
    assert_receive {:request, "wl_seat", "get_touch", _}
    touch = &Server.event(server, "wl_touch", &1, &2)
    events(peer, &(&1 == {0xF, 0, 0}) or match?({:scale, _}, &1))
    # The first finger is the left button. A second one, and one that is not there, are nothing.
    touch.("down", [1, 0, :surface, 7, 10, 20]); touch.("down", [2, 0, :surface, 8, 30, 40]); touch.("motion", [0, 7, 12, 20]); touch.("motion", [0, 9, 1, 1])
    touch.("up", [3, 0, 8]); touch.("up", [3, 0, 9]); touch.("up", [4, 0, 7])
    touch.("down", [5, 0, :surface, 7, 10, 20]); touch.("cancel", []); touch.("up", [6, 0, 7])
    touch.("down", [6, 0, :surface, 5, 2, 4]); touch.("up", [6, 0, 5])
    assert events(peer, &(&1 == {:mouse, :up, :left, 3, 6})) == [{:mouse, :move, 15, 30}, {:mouse, :down, :left, 15, 30}, {:mouse, :move, 18, 30}, {:mouse, :free},
      {:mouse, :up, :left, 18, 30}, {:mouse, :move, 15, 30}, {:mouse, :down, :left, 15, 30}, {:mouse, :free},
      {:mouse, :move, 3, 6}, {:mouse, :down, :left, 3, 6}, {:mouse, :free}, {:mouse, :up, :left, 3, 6}]
    :peer.call(peer, Kernel, :send, [Client, :touch])
    :ok = :peer.call(peer, Door, :window_post, [window, 0x8007, 1, 0])
    # The answer to this call comes after the post before it.
    %{serial: 6} = :peer.call(peer, Door, :wayland_objects, [window])
    touch.("down", [7, 0, :surface, 7, 10, 20]); touch.("down", [8, 0, :surface, 8, -2, 40]); touch.("motion", [0, 8, 30, 40]); touch.("up", [9, 0, 7]); touch.("cancel", []); touch.("up", [9, 0, 8])
    assert events(peer, &(&1 == {:touch, :cancel})) == [{:touch, :down, 7, 15, 30}, {:touch, :down, 8, -3, 60}, {:touch, :move, 8, 45, 60}, {:touch, :up, 7, 15, 30}, {:touch, :cancel}]
    # The screen for touch goes away with a finger on it.
    touch.("down", [10, 0, :surface, 1, 0, 0])
    Server.event(server, "wl_seat", "capabilities", [0])
    assert_receive {:request, "wl_touch", "release", []}
    assert events(peer, &(&1 == {:touch, :cancel})) == [{:touch, :down, 1, 0, 0}, {:touch, :cancel}]
    :peer.stop(peer)
  end

  test "protocols for Elixir", %{folder: folder} do
    {server, peer, window} = open(folder, @all ++ [{"wl_data_device_manager", 9}, {"wl_output", 2}])
    Server.event(server, "wl_seat", "capabilities", [1])
    assert_receive {:request, "wl_seat", "get_pointer", _}
    files = fn -> length(:peer.call(peer, File, :ls!, ["/proc/self/fd"])) end
    count = files.()
    ask = fn object, request, args -> :peer.call(peer, Client, :wayland, [window, object, request, args]) end
    come = fn last -> events(peer, last) |> Enum.filter(&(elem(&1, 0) == :wayland)) |> Enum.map(&Tuple.delete_at(&1, 0)) end
    o = :peer.call(peer, Door, :wayland_objects, [window])
    assert {window, nil, 0} == {o.surface, o.keyboard, o.serial}
    assert {10, "wl_data_device_manager", 9} in o.globals and length(o.globals) == 11
    {:ok, manager} = ask.(o.registry, "bind", [10, "wl_data_device_manager", 3, {:new, "wl_data_device_manager"}])
    {:ok, device} = ask.(manager, "get_data_device", [{:new, "wl_data_device"}, o.seat])
    assert_receive {:request, "wl_data_device_manager", "get_data_device", _}
    Server.event(server, "wl_data_device", "data_offer", [{:new, "wl_data_offer"}])
    for name <- ["text/plain", "é"], do: Server.event(server, "wl_data_offer", "offer", [name])
    Server.event(server, "wl_data_device", "enter", [3, :surface, 1.5, -2, 0xFF000000])
    Server.event(server, "wl_data_device", "selection", [0])
    assert [{^device, "wl_data_device", "data_offer", [offer]}, {offer, "wl_data_offer", "offer", ["text/plain"]}, {offer, "wl_data_offer", "offer", ["é"]},
            {^device, "wl_data_device", "enter", [3, ^window, 1.5, -2.0, offer]}, {^device, "wl_data_device", "selection", [nil]}] = come.(&match?({:wayland, _, _, "selection", _}, &1))

    # A pipe goes to the other program, and its bytes come back.
    {read, write} = :peer.call(peer, Client, :pipe, [])
    assert ask.(offer, "receive", ["text/plain", {:fd, write}]) == :ok
    {0, ""} = :peer.call(peer, Client, :libc, ["close", [write]])
    assert_receive {:request, "wl_data_offer", "receive", ["text/plain", theirs]}
    File.write!("/proc/self/fd/#{theirs}", "from the other program")
    Client.libc("close", [theirs])
    assert :peer.call(peer, File, :read!, ["/proc/self/fd/#{read}"]) == "from the other program"
    {0, ""} = :peer.call(peer, Client, :libc, ["close", [read]])
    # A descriptor in an event is a number that Elixir closes.
    {:ok, source} = ask.(manager, "create_data_source", [{:new, "wl_data_source"}])
    assert_receive {:request, "wl_data_device_manager", "create_data_source", _}
    File.write!(Path.join(folder, "file"), "from a file")
    Server.event(server, "wl_data_source", "send", ["text/plain", 0], Path.join(folder, "file"))
    assert [{^source, "wl_data_source", "send", ["text/plain", fd]}] = come.(&match?({:wayland, _, _, "send", _}, &1))
    assert :peer.call(peer, File, :read!, ["/proc/self/fd/#{fd}"]) == "from a file"
    {0, ""} = :peer.call(peer, Client, :libc, ["close", [fd]])
    # Text that can be nil, and a number with a part behind the point.
    assert ask.(offer, "accept", [3, nil]) == :ok
    assert_receive {:request, "wl_data_offer", "accept", [3, nil]}
    {:ok, output} = ask.(o.registry, "bind", [11, "wl_output", 2, {:new, "wl_output"}])
    # The callback ends by itself.
    {:ok, callback} = ask.(window, "frame", [{:new, "wl_callback"}])
    assert_receive {:request, "wl_surface", "frame", _}
    Server.event(server, "wl_callback", "done", [12])
    assert come.(&match?({:wayland, _, _, "done", _}, &1)) == [{callback, "wl_callback", "done", [12]}]
    # A new global, and one that goes.
    Server.event(server, "wl_registry", "global", [30, "wl_output", 2])
    Server.event(server, "wl_registry", "global_remove", [11])
    assert come.(&match?({:wayland, _, _, "global_remove", _}, &1)) == [{o.registry, "wl_registry", "global", [30, "wl_output", 2]}, {o.registry, "wl_registry", "global_remove", [11]}]

    # What the compositor would answer with the end of the connection.
    {:ok, constraint} = ask.(o.registry, "bind", [9, "zwp_pointer_constraints_v1", 1, {:new, "zwp_pointer_constraints_v1"}])
    {:ok, locked} = ask.(constraint, "lock_pointer", [{:new, "zwp_locked_pointer_v1"}, window, o.pointer, nil, 1])
    assert ask.(locked, "set_cursor_position_hint", [{:fixed, 1.5}, {:fixed, -2}]) == :ok
    assert_receive {:request, "zwp_locked_pointer_v1", "set_cursor_position_hint", [384, 0xFFFFFE00]}
    requests()
    bad = [
      {offer, "nothing", []}, {offer, "receive", ["text/plain"]}, {offer, "receive", ["text/plain", {:fd, write}, 1]}, {offer, "receive", ["text/plain", 1]}, {offer, "receive", ["text/plain", {:fd, 9999}]},
      {offer, "receive", ["text/plain", {:fd, -1}]}, {offer, "accept", [-1, nil]}, {offer, "accept", [0x100000000, nil]}, {offer, "accept", [nil, nil]}, {offer, "accept", [1, "a\0b"]}, {offer, "accept", [1, String.duplicate("a", 4080)]},
      {offer, "accept", :no_list}, {offer, "accept", [1 | 2]}, {offer, "accept", [1, {:other, 1}]}, {offer, "accept", [1, 1.5]}, {offer, "accept", List.duplicate(1, 10_000)}, {locked, "set_cursor_position_hint", [{:fixed, 1.0e300}, {:fixed, 0}]},
      {manager, "get_data_device", [{:new, "wl_data_device"}, window]}, {manager, "get_data_device", [{:new, "wl_data_offer"}, o.seat]}, {manager, "get_data_device", [{:new, "wl_nothing"}, o.seat]},
      # `release` came with version 3 of the output.
      {output, "release", []},
      {o.registry, "bind", [10, "wl_data_device_manager", 4, {:new, "wl_data_device_manager"}]}, {o.registry, "bind", [10, "wl_data_device_manager", 0, {:new, "wl_data_device_manager"}]},
      {o.registry, "bind", [30, "wl_output", 3, {:new, "wl_output"}]}, {o.registry, "bind", [30, "wl_seat", 1, {:new, "wl_seat"}]},
      {window, "commit", []}, {window, "destroy", []}, {o.toplevel, "destroy", []}, {o.seat, "release", []}, {0, "destroy", []}, {:no, "destroy", []}]
    for {object, request, args} <- bad, do: assert {request, args, ask.(object, request, args)} == {request, args, :bad}
    assert :peer.call(peer, Client, :large, [window, offer]) == [:bad, :bad, :bad, :bad, :ok]
    assert requests() == [{"wl_data_offer", "accept", [1, String.duplicate("`", 100)]}]
    assert ask.(12345, "destroy", []) == :gone
    assert ask.(manager, "get_data_device", [{:new, "wl_data_device"}, 12345]) == :gone
    assert ask.(o.registry, "bind", [11, "wl_output", 1, {:new, "wl_output"}]) == :gone
    assert :peer.call(peer, Client, :wayland, [12345, offer, "destroy", []]) == :gone
    assert :peer.call(peer, Door, :wayland_objects, [12345]) == :gone
    assert ask.(offer, "destroy", []) == :ok
    assert ask.(offer, "destroy", []) == :gone
    assert requests() == [{"wl_data_offer", "destroy", []}]
    # A process that is gone: the door closes the descriptor of its event.
    true = :peer.call(peer, Client, :quit, [])
    Server.event(server, "wl_data_source", "send", ["text/plain", 0], Path.join(folder, "file"))
    Server.event(server, "xdg_wm_base", "ping", [80])
    # Its objects end too, so the clipboard is free again, and an offer that comes later does not stay.
    Server.event(server, "wl_data_device", "data_offer", [{:new, "wl_data_offer"}])
    assert requests() == [{"wl_data_source", "destroy", []}, {"xdg_wm_base", "pong", [80]}, {"wl_data_offer", "destroy", []}, {"wl_data_device", "release", []}]
    assert files.() == count
    Server.stop(server)
    Process.sleep(100)
    assert :peer.call(peer, Door, :wayland_objects, [window]) == :gone
    :ok = :peer.call(peer, Door, :window_post, [window, 0x8001, 0, 0])
    :peer.stop(peer)
  end

  test "an input method", %{folder: folder} do
    {server, peer, _} = open(folder, @all ++ [{"zwp_text_input_manager_v3", 9}])
    typing = &:peer.call(peer, Client, :typing, [:main, &1])
    say = &Server.event(server, "zwp_text_input_v3", &1, &2)
    typed = fn last -> for {:main, {:typing, change}} <- events(peer, last), do: change end
    # No seat has a keyboard yet, and Vole takes version 2 of the protocol.
    assert typing.(nil) == :ok
    refute_received {:request, "wl_registry", "bind", [_, "zwp_text_input_manager_v3", _, _]}
    assert typing.(caret: {16, 30, 2, 30}, before: "aé") == :ok
    assert_receive {:request, "wl_registry", "bind", [10, "zwp_text_input_manager_v3", 2, _]}
    assert_receive {:request, "zwp_text_input_manager_v3", "get_text_input", _}
    requests()
    say.("enter", [:surface])
    assert_receive {:request, "zwp_text_input_v3", "commit", []}
    assert requests() == [{"zwp_text_input_v3", "enable", []}, {"zwp_text_input_v3", "set_surrounding_text", ["aé", 3, 3]}, {"zwp_text_input_v3", "set_content_type", [0x1000, 0]},
      {"zwp_text_input_v3", "set_cursor_rectangle", [16, 30, 2, 30]}]
    # The rectangle needs a new picture.
    assert {0xF, 0, 0} in events(peer, &(&1 == {0xF, 0, 0}))
    say.("preedit_string", ["にほ", 6, 6]); say.("preedit_hint", [3, 6, 2]); say.("done", [1])
    assert typed.(&match?({:main, _}, &1)) == [%{delete: {0, 0}, insert: "", draft: "にほ", marks: [{3, 6, :strong}], caret: {6, 6}}]
    say.("commit_string", ["日本"]); say.("preedit_string", [nil, 0, 0]); say.("delete_surrounding_text", [2, 0]); say.("done", [1])
    assert typed.(&match?({:main, _}, &1)) == [%{delete: {2, 0}, insert: "日本", draft: "", marks: [], caret: {0, 0}}]
    assert typing.(caret: {30, 30, 2, 30}, before: "a日本") == :ok
    assert_receive {:request, "zwp_text_input_v3", "commit", []}
    assert requests() == [{"zwp_text_input_v3", "set_surrounding_text", ["a日本", 7, 7]}, {"zwp_text_input_v3", "set_cursor_rectangle", [30, 30, 2, 30]}]
    # Text that is not UTF-8, and a place inside of a character.
    say.("commit_string", [<<0xFF>>]); say.("done", [2]); say.("preedit_string", ["é", 1, 1]); say.("done", [2]); say.("commit_string", ["!"]); say.("done", [2])
    assert typed.(&match?({:main, _}, &1)) == [%{delete: {0, 0}, insert: "!", draft: "", marks: [], caret: {0, 0}}]
    # The seat goes and another one comes. The object of the old one ends.
    Server.event(server, "wl_registry", "global_remove", [3])
    assert_receive {:request, "wl_seat", "release", []}
    assert typing.(caret: {30, 30, 2, 30}) == {:error, :no_ime}
    Server.event(server, "wl_registry", "global", [40, "wl_seat", 9])
    assert_receive {:request, "wl_registry", "bind", [40, "wl_seat", _, _]}
    assert typing.(caret: {30, 30, 2, 30}) == :ok
    assert_receive {:request, "zwp_text_input_v3", "destroy", []}
    assert_receive {:request, "zwp_text_input_manager_v3", "get_text_input", _}
    say.("enter", [:surface])
    assert_receive {:request, "zwp_text_input_v3", "commit", []}
    assert typing.(nil) == :ok
    assert_receive {:request, "zwp_text_input_v3", "disable", []}
    Server.stop(server)
    events(peer, &match?({0x8003, _, _}, &1))
    assert typing.([]) == {:error, :no_ime}
    :peer.stop(peer)
  end

  test "an input method with two windows", %{folder: folder} do
    {server, peer, _} = open(folder, @all ++ [{"zwp_text_input_manager_v3", 1}])
    assert_receive {:request, "wl_compositor", "create_surface", [a]}
    {window, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    assert_receive {:request, "wl_compositor", "create_surface", [b]}
    :ok = :peer.call(peer, Client, :name, [:b, window])
    typing = &:peer.call(peer, Client, :typing, [&1, &2])
    say = fn all -> for {name, args} <- all, do: Server.event(server, "zwp_text_input_v3", name, args) end
    draft = fn text, serial -> say.([{"preedit_string", [text, 0, 0]}, {"done", [serial]}]) end
    # The texts and the drafts that came for each window.
    typed = fn all -> for {name, {:typing, %{insert: insert, draft: draft}}} <- all, do: {name, insert, draft} end
    until = fn last -> typed.(events(peer, fn event -> typed.([event]) == [last] end)) end
    input = fn -> for {"zwp_text_input_v3", name, args} <- requests(), do: {name, args} end
    # The second window has a scale of its own.
    Server.event(server, "wp_fractional_scale_v1", "preferred_scale", [240])
    events(peer, &(&1 == {:b, {:scale, 2.0}}))
    assert typing.(:main, before: "a", caret: {10, 20, 2, 20}) == :ok
    assert typing.(:b, before: "b", caret: {10, 20, 2, 20}) == :ok
    say.([{"enter", [a]}])
    assert input.() == [{"enable", []}, {"set_surrounding_text", ["a", 1, 1]}, {"set_content_type", [0, 0]}, {"set_cursor_rectangle", [10, 20, 2, 20]}, {"commit", []}]
    draft.("x", 1)
    assert until.({:main, "", "x"}) == [{:main, "", "x"}]
    # The new text of a window with no input method goes out when it gets that.
    assert typing.(:b, before: "bb", caret: {10, 20, 2, 20}) == :ok
    assert input.() == []
    # The draft of the first window ends. Its late text does not come to the second one.
    say.([{"leave", [a]}, {"enter", [b]}])
    assert input.() == [{"enable", []}, {"set_surrounding_text", ["bb", 2, 2]}, {"set_content_type", [0, 0]}, {"set_cursor_rectangle", [5, 10, 1, 10]}, {"commit", []}]
    say.([{"commit_string", ["old"]}, {"done", [1]}, {"commit_string", ["new"]}, {"done", [2]}])
    assert until.({:b, "new", ""}) == [{:main, "", ""}, {:b, "new", ""}]
    # nil for one window is no word about the other one.
    assert typing.(:main, nil) == :ok
    draft.("y", 2)
    assert until.({:b, "", "y"}) == [{:b, "", "y"}]
    assert input.() == []

    # The window closes during the draft. What comes late is for nobody.
    :ok = :peer.call(peer, Client, :close, [:b])
    assert until.({:b, "", ""}) == [{:b, "", ""}]
    say.([{"commit_string", ["late"]}, {"done", [2]}])
    draft.("late", 2)
    say.([{"leave", [b]}])
    assert typing.(:main, before: "a") == :ok
    requests()
    say.([{"enter", [a]}])
    assert [{"enable", []}, {"set_surrounding_text", ["a", 1, 1]} | _] = input.()
    say.([{"commit_string", ["late"]}, {"done", [2]}, {"commit_string", ["z"]}, {"done", [3]}])
    assert until.({:main, "z", ""}) == [{:main, "z", ""}]
    say.([{"leave", [a]}])
    # The next window with this name, and maybe with the same handle, starts with nothing.
    {window, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    assert_receive {:request, "wl_compositor", "create_surface", [b]}
    :ok = :peer.call(peer, Client, :name, [:b, window])
    requests()
    say.([{"enter", [b]}])
    assert input.() == [{"disable", []}, {"commit", []}]
    draft.("no", 4)
    assert typing.(:b, before: "c") == :ok
    assert [{"enable", []}, {"set_surrounding_text", ["c", 1, 1]} | _] = input.()
    draft.("d", 5)
    assert until.({:b, "", "d"}) == [{:b, "", "d"}]
    :peer.stop(peer)
  end

  test "a new seat ends the draft of each window, also of one that the program says nothing about", %{folder: folder} do
    {server, peer, _} = open(folder, @all ++ [{"zwp_text_input_manager_v3", 1}])
    assert_receive {:request, "wl_compositor", "create_surface", [_]}
    {window, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    assert_receive {:request, "wl_compositor", "create_surface", [b]}
    :ok = :peer.call(peer, Client, :name, [:b, window])
    typing = &:peer.call(peer, Client, :typing, [&1, &2])
    say = fn all -> for {name, args} <- all, do: Server.event(server, "zwp_text_input_v3", name, args) end
    typed = fn all -> for {name, {:typing, %{insert: "", draft: draft}}} <- all, do: {name, draft} end
    assert typing.(:b, before: "b") == :ok
    say.([{"enter", [b]}, {"preedit_string", ["x", 0, 0]}, {"done", [1]}])
    assert typed.(events(peer, &(typed.([&1]) != []))) == [{:b, "x"}]
    # The compositor sends no "leave" for the old seat.
    Server.event(server, "wl_registry", "global_remove", [3])
    assert_receive {:request, "wl_seat", "release", []}
    Server.event(server, "wl_registry", "global", [40, "wl_seat", 9])
    assert_receive {:request, "wl_registry", "bind", [40, "wl_seat", _, _]}
    assert typing.(:main, before: "a") == :ok
    assert_receive {:request, "zwp_text_input_v3", "destroy", []}
    assert typed.(:peer.call(peer, Client, :events, [])) == [{:b, ""}]
    # It ends one time, and the next draft comes as usual.
    assert typing.(:b, before: "b") == :ok
    assert typed.(:peer.call(peer, Client, :events, [])) == []
    say.([{"enter", [b]}, {"preedit_string", ["x", 0, 0]}, {"done", [1]}])
    assert typed.(events(peer, &(typed.([&1]) != []))) == [{:b, "x"}]
    :peer.stop(peer)
  end

  test "a popup with a grab gets the keys, and the draft of the window under it ends one time", %{folder: folder} do
    {server, peer, window} = open(folder, @all ++ [{"zwp_text_input_manager_v3", 1}])
    assert_receive {:request, "wl_compositor", "create_surface", [a]}
    say = fn all -> for {name, args} <- all, do: Server.event(server, "zwp_text_input_v3", name, args) end
    keys = fn all -> for {name, args} <- all, do: Server.event(server, "wl_keyboard", name, args) end
    input = fn all -> for {"zwp_text_input_v3", name, args} <- all, do: {name, args} end
    # Without the sizes and the pictures. An event of :main has no name, but its typing has one.
    until = fn last -> for e <- events(peer, &(&1 == last)), not match?({0xF, _, _}, e), not match?({_, {0xF, _, _}}, e), not match?({_, {:scale, _}}, e), do: e end
    typed = fn name, insert, draft -> {name, {:typing, %{delete: {0, 0}, insert: insert, draft: draft, marks: if(draft == "", do: [], else: [{0, 1, :line}]), caret: {0, 0}}}} end
    assert :peer.call(peer, Client, :typing, [:main, [before: "a", caret: {30, 30, 3, 30}]]) == :ok
    keyboard(server, folder)
    say.([{"enter", [a]}, {"preedit_string", ["x", 0, 0]}, {"done", [1]}])
    until.(typed.(:main, "", "x"))
    assert_receive {:request, "wl_seat", "get_pointer", _}
    Server.event(server, "wl_pointer", "enter", [5, a, 1, 1])
    Server.event(server, "wl_pointer", "button", [9, 0, 0x110, 1])
    until.({:mouse, :down, :left, 1, 1})
    sent = input.(requests())
    assert {"set_surrounding_text", ["a", 1, 1]} in sent

    {menu, _} = more(server, peer, :popup, [100, 50], popup(window))
    all = requests()
    assert [[p]] = for {"wl_compositor", "create_surface", args} <- all, do: args
    assert [[_, 9]] = for {"xdg_popup", "grab", args} <- all, do: args
    # The draft goes on until the compositor takes the keyboard away.
    assert input.(all) == []
    :ok = :peer.call(peer, Client, :name, [:menu, menu])
    keys.([{"leave", [10, a]}, {"enter", [11, p, ""]}])
    say.([{"leave", [a]}, {"enter", [p]}, {"commit_string", ["old"]}, {"done", [1]}])
    type(server, 30)
    assert until.({:menu, {:key, :up, "A"}}) == [{:focus, false}, {:menu, {:focus, true}}, typed.(:main, "", ""), {:menu, {:key, :down, "A"}}, {:menu, {:char, "a"}}, {:menu, {:key, :up, "A"}}]
    # The popup has no text field.
    assert input.(requests()) == [{"disable", []}, {"commit", []}]

    # The person presses outside of the program.
    Server.event(server, "xdg_popup", "popup_done")
    assert until.({:menu, :close}) == [{:menu, :close}]
    assert for({interface, "destroy", _} <- requests(), do: interface) == ["xdg_popup", "xdg_surface"]
    :ok = :peer.call(peer, Client, :close, [:menu])
    assert for({interface, "destroy", _} <- requests(), do: interface) == ["wp_viewport", "wp_fractional_scale_v1", "wl_surface"]
    keys.([{"leave", [12, p]}, {"enter", [13, a, ""]}])
    # The options of the window under it go out again, and what comes late does nothing.
    say.([{"leave", [p]}, {"enter", [a]}, {"commit_string", ["late"]}, {"done", [2]}])
    assert input.(requests()) == sent
    say.([{"preedit_string", ["y", 0, 0]}, {"done", [3]}])
    assert until.(typed.(:main, "", "y")) == [{:focus, true}, typed.(:main, "", "y")]
    type(server, 30)
    assert until.({:key, :up, "A"}) == [{:key, :down, "A"}, {:char, "a"}, {:key, :up, "A"}]
    :peer.stop(peer)
  end

  test "a compositor with no input method", %{folder: folder} do
    {_, peer, _} = open(folder)
    assert :peer.call(peer, Client, :typing, [:main, []]) == {:error, :no_ime}
    assert :peer.call(peer, Client, :typing, [:main, nil]) == :ok
    :peer.stop(peer)
  end

  # A window with the clipboard and a pressed key, so that there is a focus and a serial. `paste` and `copy` run beside the test.
  defp clipboard(folder, version \\ 3) do
    {server, peer, window} = open(folder, @all ++ [{"wl_data_device_manager", version}])
    keyboard(server, folder)
    type(server, 30)
    events(peer, &(&1 == {:key, :up, "A"}))
    :ok = :peer.call(peer, Client, :clipboard, [])
    assert_receive {:request, "wl_data_device_manager", "get_data_device", _}
    {server, peer, window}
  end
  defp paste(peer, kind, opts \\ []), do: Task.async(fn -> :peer.call(peer, Client, :paste, [kind, opts], 20_000) end)
  defp files(peer), do: length(:peer.call(peer, File, :ls!, ["/proc/self/fd"]))
  # The next offer of the compositor. `n` is how many objects the server made before it.
  defp offer(server, n, names, event, args) do
    Server.event(server, "wl_data_device", "data_offer", [{:new, "wl_data_offer"}])
    for name <- names, do: Server.event(server, "wl_data_offer", "offer", [name])
    Server.event(server, "wl_data_device", event, args ++ [0xFF000000 + n])
  end
  defp kinds(peer, kinds, tries \\ 100) do
    case :peer.call(peer, Vole.Clipboard, :kinds, []) do
      ^kinds -> :ok
      other when tries == 0 -> flunk("the clipboard has #{inspect(other)}, and not #{inspect(kinds)}")
      _ -> Process.sleep(10); kinds(peer, kinds, tries - 1)
    end
  end
  # What Vole writes for this name.
  defp sent(server, name, limit \\ 100_000_000) do
    {read, write} = Vole.Pipe.open()
    Server.event(server, "wl_data_source", "send", [name, 0], write)
    Vole.Pipe.read(read, limit)
  end

  test "paste", %{folder: folder} do
    {server, peer, _} = clipboard(folder)
    count = files(peer)
    assert Task.await(paste(peer, :text)) == {:error, :empty}
    offer(server, 0, ["text/plain", "text/html", "UTF8_STRING", "text/plain;charset=utf-8"], "selection", [])
    kinds(peer, [:text, {:type, "text/html"}])
    give = fn kind, name, bytes, opts ->
      task = paste(peer, kind, opts)
      assert_receive {:request, "wl_data_offer", "receive", [^name, fd]}
      wrote = Vole.Pipe.write(fd, bytes, {1000, 20_000})
      {Task.await(task, 20_000), wrote}
    end
    text = fn bytes, opts -> give.(:text, "text/plain;charset=utf-8", bytes, opts) end
    assert text.("a", []) == {{:ok, "a"}, :ok}
    assert text.("é\r\nb\n", []) == {{:ok, "é\nb\n"}, :ok}
    for n <- [1_000_000, 60_000_000] do
      bytes = :binary.copy("a", n)
      assert text.(bytes, []) == {{:ok, n, :erlang.md5(bytes)}, :ok}
    end
    assert {{:error, :too_large}, _} = text.(:binary.copy("a", 1_000_000), limit: 999_999)
    assert text.(<<0xFF>>, []) == {{:error, :bad_data}, :ok}
    assert give.({:type, "text/html"}, "text/html", "<b>", []) == {{:ok, "<b>"}, :ok}
    # One at a time. A program that closes at once gives an empty text.
    task = paste(peer, :text)
    assert_receive {:request, "wl_data_offer", "receive", [_, fd]}
    assert Task.await(paste(peer, :text)) == {:error, :busy}
    # Nothing waits for the other program meanwhile.
    {time, :ok} = :timer.tc(fn -> kinds(peer, [:text, {:type, "text/html"}]) end)
    assert time < 1_000_000
    Vole.Pipe.close(fd)
    assert Task.await(task) == {:ok, ""}

    # A new text in the clipboard ends the old offer.
    png = Vole.Png.pack(2, <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16>>)
    offer(server, 1, ["image/png"], "selection", [])
    assert_receive {:request, "wl_data_offer", "destroy", []}
    kinds(peer, [:image])
    assert give.(:image, "image/png", png, []) == {{:ok, png}, :ok}
    assert give.(:image, "image/png", "GIF89a", []) == {{:error, :bad_data}, :ok}
    assert Task.await(paste(peer, :text)) == {:error, :empty}
    # The names of a stranger that is after more memory.
    offer(server, 2, for(n <- 1..1000, do: "x/#{n}") ++ [String.duplicate("a", 257)], "selection", [])
    kinds(peer, for(n <- 1..64, do: {:type, "x/#{n}"}))
    offer(server, 3, [String.duplicate("a", 257), String.duplicate("b", 256)], "selection", [])
    kinds(peer, [{:type, String.duplicate("b", 256)}])
    Server.event(server, "wl_keyboard", "leave", [2, :surface])
    kinds(peer, [])
    assert Task.await(paste(peer, :text)) == {:error, :no_focus}
    Server.event(server, "wl_data_device", "selection", [0])
    assert_receive {:request, "wl_data_offer", "destroy", []}
    assert files(peer) == count
    Server.stop(server)
    events(peer, &match?({0x8003, _, _}, &1))
    assert Task.await(paste(peer, :text)) == {:error, :no_clipboard}
    :peer.stop(peer)
  end

  test "copy", %{folder: folder} do
    {server, peer, _} = clipboard(folder)
    count = files(peer)
    copy = &:peer.call(peer, Vole, :copy, [&1])
    assert copy.(text: "é\n") == :ok
    assert_receive {:request, "wl_data_device", "set_selection", [_, 1]}
    assert (for {"wl_data_source", "offer", [name]} <- requests(), do: name) == ["text/plain;charset=utf-8", "UTF8_STRING", "text/plain"]
    for name <- ["text/plain", "UTF8_STRING"], do: assert sent(server, name) == {:ok, "é\n"}
    # A name that Vole did not offer.
    assert sent(server, "image/png") == {:ok, ""}
    # What Vole copied last counts, also while the compositor still has something else.
    offer(server, 0, ["image/png"], "selection", [])
    kinds(peer, [:text])
    assert Task.await(paste(peer, :text)) == {:ok, "é\n"}
    assert Task.await(paste(peer, :text, limit: 2)) == {:error, :too_large}
    for n <- [1, 1_000_000, 60_000_000] do
      assert :peer.call(peer, Client, :copy, [n]) == :ok
      assert_receive {:request, "wl_data_source", "destroy", []}
      assert_receive {:request, "wl_data_device", "set_selection", _}
      assert sent(server, "UTF8_STRING") == {:ok, :binary.copy("a", n)}
    end
    # More readers than Vole serves at one time. The last one gets nothing.
    pipes = for _ <- 1..7 do
      {read, write} = Vole.Pipe.open()
      Server.event(server, "wl_data_source", "send", ["text/plain", 0], write)
      read
    end
    got = for read <- Enum.reverse(pipes), do: Vole.Pipe.read(read, 10)
    assert got == [{:ok, ""} | List.duplicate({:error, :too_large}, 6)]
    # They closed early, so their places are free again.
    Process.sleep(100)

    pixels = <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16>>
    assert copy.([{:image, {2, 2, pixels}}, {{:type, "x/y"}, <<0, 255>>}]) == :ok
    assert_receive {:request, "wl_data_device", "set_selection", _}
    kinds(peer, [:image, {:type, "x/y"}])
    assert sent(server, "image/png") == {:ok, Vole.Png.pack(2, pixels)}
    assert sent(server, "x/y") == {:ok, <<0, 255>>}
    # Another program copied something.
    Server.event(server, "wl_data_source", "cancelled")
    kinds(peer, [:image])
    Server.event(server, "wl_keyboard", "leave", [2, :surface])
    kinds(peer, [])
    assert copy.(text: "a") == {:error, :no_focus}
    assert files(peer) == count
    :peer.stop(peer)
  end

  test "a copy that does not reach the compositor", %{folder: folder} do
    {_, peer, _} = clipboard(folder)
    requests()
    :peer.call(peer, Client, :no_device, [])
    assert :peer.call(peer, Vole, :copy, [[{{:type, "x/y"}, "a"}]]) == {:error, :no_clipboard}
    assert [{"wl_data_device_manager", "create_data_source", [_]}, {"wl_data_source", "offer", ["x/y"]}, {"wl_data_source", "destroy", []}] = requests()
    :peer.stop(peer)
  end

  test "a paste from a slow program, and one with no file left", %{folder: folder} do
    {server, peer, _} = clipboard(folder)
    offer(server, 0, ["text/plain"], "selection", [])
    kinds(peer, [:text])
    count = files(peer)
    caller = :peer.call(peer, :erlang, :spawn, [Vole, :paste, [:text]])
    assert_receive {:request, "wl_data_offer", "receive", [_, fd]}
    assert Task.await(paste(peer, :text)) == {:error, :busy}
    :peer.call(peer, Process, :exit, [caller, :kill])
    Process.sleep(100)
    assert files(peer) == count
    Vole.Pipe.close(fd)
    task = paste(peer, :text)
    assert_receive {:request, "wl_data_offer", "receive", [_, fd]}
    # A copy does not wait for it.
    assert :peer.call(peer, Vole, :copy, [[text: "new"]]) == :ok
    assert Task.await(paste(peer, :text)) == {:error, :busy}
    :ok = Vole.Pipe.write(fd, "old")
    assert Task.await(task) == {:ok, "old"}
    assert Task.await(paste(peer, :text)) == {:ok, "new"}
    Server.event(server, "wl_data_source", "cancelled")
    assert_receive {:request, "wl_data_source", "destroy", []}
    # Enough for the pipe, and not for the copy of its end that goes to the compositor.
    :peer.call(peer, Client, :files_left, [2])
    count = files(peer)
    assert Task.await(paste(peer, :text)) == {:error, :busy}
    assert files(peer) == count
    kinds(peer, [:text])
    :peer.stop(peer)
  end

  test "copy before the first input, and a compositor with no clipboard", %{folder: folder} do
    {server, peer, _} = open(folder, @all ++ [{"wl_data_device_manager", 1}])
    :ok = :peer.call(peer, Client, :clipboard, [])
    assert_receive {:request, "wl_data_device_manager", "get_data_device", _}
    assert :peer.call(peer, Vole, :copy, [[text: "a"]]) == {:error, :no_input}
    Server.stop(server)
    :peer.stop(peer)
    File.rm!(Path.join(folder, "w"))
    {_, peer, _} = open(folder)
    :ok = :peer.call(peer, Client, :clipboard, [])
    assert :peer.call(peer, Vole.Clipboard, :kinds, []) == []
    assert :peer.call(peer, Vole, :copy, [[text: "a"]]) == {:error, :no_clipboard}
    assert :peer.call(peer, Vole, :paste, [:text]) == {:error, :no_clipboard}
    :peer.stop(peer)
  end

  test "a drop", %{folder: folder} do
    {server, peer, _} = clipboard(folder)
    count = files(peer)
    Server.event(server, "wp_fractional_scale_v1", "preferred_scale", [240])
    events(peer, &(&1 == {:scale, 2.0}))
    requests()
    device = &Server.event(server, "wl_data_device", &1, &2)
    enter = fn n, names ->
      device.("data_offer", [{:new, "wl_data_offer"}])
      for name <- names, do: Server.event(server, "wl_data_offer", "offer", [name])
      Server.event(server, "wl_data_offer", "source_actions", [1])
      device.("enter", [5, :surface, 10.5, 20, 0xFF000000 + n])
    end
    drops = fn last -> for({:drop, _, _, _, _} = e <- events(peer, last), do: e) end
    accept = &:peer.call(peer, Vole, :accept, [:main, &1])
    left? = &(&1 == {:drop, :leave})

    enter.(0, ["text/uri-list", "text/plain"])
    assert drops.(&match?({:drop, :over, _, _, _}, &1)) == [{:drop, :over, 21, 40, [:text, :files]}]
    accept.(:files)
    assert requests() == [{"wl_data_offer", "accept", [5, "text/uri-list"]}, {"wl_data_offer", "set_actions", [1, 1]}]
    # The same answer again sends nothing.
    accept.(:files)
    Server.event(server, "wl_data_offer", "action", [1])
    device.("motion", [0, 30, 40.25])
    assert drops.(&match?({:drop, :over, _, _, _}, &1)) == [{:drop, :over, 60, 80, [:text, :files]}]
    device.("drop", [])
    assert_receive {:request, "wl_data_offer", "receive", ["text/uri-list", fd]}
    # The compositor says that the pointer is gone, and the bytes come after that.
    device.("leave", [])
    :ok = Vole.Pipe.write(fd, "# a comment\r\nfile:///tmp/a%20b.txt\r\nfile://other-computer/x\r\nfile://localhost/c\r\n")
    assert events(peer, &match?({:drop, :files, _, _, _}, &1)) == [{:drop, :files, 60, 80, ["/tmp/a b.txt", "/c"]}]
    assert requests() == [{"wl_data_offer", "finish", []}, {"wl_data_offer", "destroy", []}]

    # Wrong bytes: the other program learns that nothing came.
    enter.(1, ["text/uri-list"])
    drops.(&match?({:drop, :over, _, _, _}, &1))
    accept.(:files)
    Server.event(server, "wl_data_offer", "action", [1])
    device.("drop", [])
    assert_receive {:request, "wl_data_offer", "receive", ["text/uri-list", fd]}
    :ok = Vole.Pipe.write(fd, "http://example.com/")
    assert events(peer, left?) == [{:drop, :leave}]
    assert requests() == [{"wl_data_offer", "accept", [5, "text/uri-list"]}, {"wl_data_offer", "set_actions", [1, 1]}, {"wl_data_offer", "destroy", []}]

    # Nobody accepted it, accept(nil), a kind that is not there, and a pointer that goes away.
    for {n, kinds, last} <- [{2, [], "drop"}, {3, [:text, nil], "drop"}, {4, [:image], "drop"}, {5, [:text], "leave"}] do
      enter.(n, ["text/plain"])
      drops.(&match?({:drop, :over, _, _, _}, &1))
      for kind <- kinds, do: accept.(kind)
      device.(last, [])
      assert events(peer, left?) == [{:drop, :leave}]
      wanted = for kind <- kinds, request <- [{"wl_data_offer", "accept", [5, if(kind == :text, do: "text/plain")]}, {"wl_data_offer", "set_actions", if(kind == :text, do: [1, 1], else: [0, 0])}], do: request
      assert requests() == wanted ++ [{"wl_data_offer", "destroy", []}]
    end
    # A drop does not touch the clipboard.
    assert :peer.call(peer, Vole.Clipboard, :kinds, []) == []
    assert files(peer) == count
    :peer.stop(peer)
  end

  test "a drop for the old window does not come to the new one", %{folder: folder} do
    {server, peer, window} = clipboard(folder)
    offer(server, 0, ["text/plain"], "enter", [5, :surface, 10, 20])
    events(peer, &match?({:drop, :over, _, _, _}, &1))
    :peer.call(peer, Vole, :accept, [:main, :text])
    Server.event(server, "wl_data_offer", "action", [1])
    Server.event(server, "wl_data_device", "drop")
    assert_receive {:request, "wl_data_offer", "receive", ["text/plain", fd]}
    # `Vole` crashed and has a new window, which can have the name of the old one.
    :peer.call(peer, Vole.Clipboard, :window, [window])
    :ok = Vole.Pipe.write(fd, "a")
    Process.sleep(100)
    kinds(peer, [])
    assert for({:drop, _, _, _, _} = e <- :peer.call(peer, Client, :events, []), do: e) == []
    :peer.stop(peer)
  end

  # The clipboard with a second window, `:b`, at the scale 2. The first one, with the scale 1 for the clipboard, has the focus. `a` and `b` are the surfaces.
  defp two(folder) do
    {server, peer, _} = clipboard(folder)
    assert_receive {:request, "wl_compositor", "create_surface", [a]}
    {window, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    assert_receive {:request, "wl_compositor", "create_surface", [b]}
    :ok = :peer.call(peer, Client, :name, [:b, window])
    Server.event(server, "wp_fractional_scale_v1", "preferred_scale", [240])
    events(peer, &(&1 == {:b, {:scale, 2.0}}))
    requests()
    {server, peer, a, b}
  end
  defp focus(server, peer, from, to) do
    if from, do: Server.event(server, "wl_keyboard", "leave", [2, from])
    if to, do: (Server.event(server, "wl_keyboard", "enter", [3, to, ""]); events(peer, &(&1 in [{:focus, true}, {:b, {:focus, true}}])))
  end
  # The events of drops for each window that came until now.
  defp drops(all), do: for(e <- all, match?({:drop, _}, e) or match?({:drop, :over, _, _, _}, e) or match?({:drop, _, _, _, _}, e) or match?({:b, {:drop, _}}, e) or match?({:b, {:drop, _, _, _, _}}, e), do: e)
  defp dropped(peer), do: drops(events(peer, &(drops([&1]) != [])))

  test "the clipboard with two windows, and after a crash of its process", %{folder: folder} do
    {server, peer, a, b} = two(folder)
    text = fn n, bytes ->
      offer(server, n, ["text/plain"], "selection", [])
      kinds(peer, [:text])
      task = paste(peer, :text)
      assert_receive {:request, "wl_data_offer", "receive", ["text/plain", fd]}
      :ok = Vole.Pipe.write(fd, bytes)
      assert Task.await(task) == {:ok, bytes}
    end
    text.(0, "a")
    # The word about the end of the old focus can come after the new one.
    focus(server, peer, a, b)
    text.(1, "b")
    assert :peer.call(peer, Client, :copy, [3]) == :ok
    assert sent(server, "text/plain") == {:ok, "aaa"}
    Server.event(server, "wl_data_source", "cancelled")
    kinds(peer, [:text])
    focus(server, peer, b, a)
    text.(2, "c")
    focus(server, peer, a, nil)
    kinds(peer, [])
    assert Task.await(paste(peer, :text)) == {:error, :no_focus}
    assert :peer.call(peer, Client, :copy, [3]) == {:error, :no_focus}

    # The second window has the focus, and nobody tells the new process a window.
    focus(server, peer, nil, b)
    requests()
    :ok = :peer.call(peer, Client, :crash, [])
    assert_receive {:request, "wl_data_device_manager", "get_data_device", _}
    text.(3, "d")
    assert :peer.call(peer, Client, :copy, [4]) == :ok
    assert sent(server, "text/plain") == {:ok, "aaaa"}
    Server.event(server, "wl_data_source", "cancelled")
    offer(server, 4, ["text/plain"], "enter", [5, b, 10, 20])
    assert dropped(peer) == [{:b, {:drop, :over, 20, 40, [:text]}}]
    Server.event(server, "wl_data_device", "leave")
    assert dropped(peer) == [{:b, {:drop, :leave}}]
    focus(server, peer, b, nil)
    kinds(peer, [])

    # The window with the focus closes during a paste. The door says no word about its focus then. The caller gets its text, and nothing stays.
    focus(server, peer, nil, b)
    count = files(peer)
    kinds(peer, [:text])
    task = paste(peer, :text)
    assert_receive {:request, "wl_data_offer", "receive", ["text/plain", fd]}
    :ok = :peer.call(peer, Client, :close, [:b])
    kinds(peer, [])
    assert Task.await(paste(peer, :text)) == {:error, :busy}
    :ok = Vole.Pipe.write(fd, "e")
    assert Task.await(task) == {:ok, "e"}
    assert Task.await(paste(peer, :text)) == {:error, :no_focus}
    assert files(peer) == count
    # Its handle does not come back after a crash.
    focus(server, peer, nil, a)
    :ok = :peer.call(peer, Client, :crash, [])
    text.(5, "f")
    offer(server, 6, ["text/plain"], "enter", [5, a, 10, 20])
    assert dropped(peer) == [{:drop, :over, 10, 20, [:text]}]
    :peer.stop(peer)
  end

  test "after a crash the clipboard knows the scale and the focus of each window", %{folder: folder} do
    {server, peer, a, b} = two(folder)
    offer(server, 0, ["text/plain"], "selection", [])
    kinds(peer, [:text])
    # No window has the focus.
    focus(server, peer, a, nil)
    kinds(peer, [])
    :ok = :peer.call(peer, Client, :crash, [])
    assert :peer.call(peer, Client, :copy, [3]) == {:error, :no_focus}
    # The second window has it, and the word about the end of the old focus came after the new one.
    focus(server, peer, nil, a)
    focus(server, peer, a, b)
    requests()
    :ok = :peer.call(peer, Client, :crash, [])
    assert_receive {:request, "wl_data_device_manager", "get_data_device", _}
    offer(server, 1, ["text/plain"], "enter", [5, b, 10, 20])
    assert dropped(peer) == [{:b, {:drop, :over, 20, 40, [:text]}}]
    assert :peer.call(peer, Client, :copy, [3]) == :ok
    # The next window can have the same handle, so nothing of a closed one stays.
    heard = fn -> for [window] <- :peer.call(peer, :ets, :match, [Vole, {{:heard, :"$1", :_}, :_, :_}]), uniq: true, do: window end
    assert length(heard.()) == 2
    :ok = :peer.call(peer, Client, :close, [:b])
    assert length(heard.()) == 1
    :peer.stop(peer)
  end

  test "a drop with two windows, and one that closes", %{folder: folder} do
    {server, peer, a, b} = two(folder)
    count = files(peer)
    accept = &:peer.call(peer, Vole, :accept, [&1, &2])
    device = &Server.event(server, "wl_data_device", &1, &2)
    fall = fn ->
      Server.event(server, "wl_data_offer", "action", [1])
      device.("drop", [])
      assert_receive {:request, "wl_data_offer", "receive", ["text/plain", fd]}
      fd
    end
    offer(server, 0, ["text/plain"], "enter", [5, b, 10, 20])
    assert dropped(peer) == [{:b, {:drop, :over, 20, 40, [:text]}}]
    # Only the window below the pointer has a say.
    accept.(:main, :text)
    assert requests() == []
    accept.(:b, :text)
    assert requests() == [{"wl_data_offer", "accept", [5, "text/plain"]}, {"wl_data_offer", "set_actions", [1, 1]}]
    # From one window to the other: the answer of the first one does not count there.
    device.("leave", [])
    offer(server, 1, ["text/plain"], "enter", [6, a, 10, 20])
    assert drops(events(peer, &match?({:drop, :over, _, _, _}, &1))) == [{:b, {:drop, :leave}}, {:drop, :over, 10, 20, [:text]}]
    requests()
    accept.(:b, :text)
    assert requests() == []
    device.("leave", [])
    assert dropped(peer) == [{:drop, :leave}]
    offer(server, 2, ["text/plain"], "enter", [7, b, 10, 20])
    dropped(peer)
    accept.(:b, :text)
    fd = fall.()
    :ok = Vole.Pipe.write(fd, "b")
    assert dropped(peer) == [{:b, {:drop, :text, 20, 40, "b"}}]
    assert_raise ArgumentError, "there is no window :no", fn -> :peer.call(peer, Vole, :accept, [:no, :text]) end

    # The window closes while the bytes of a drop come. They come to nobody, and the next drop goes on.
    offer(server, 3, ["text/plain"], "enter", [8, b, 10, 20])
    dropped(peer)
    accept.(:b, :text)
    fd = fall.()
    requests()
    :ok = :peer.call(peer, Client, :close, [:b])
    assert {"wl_data_offer", "destroy", []} in requests()
    Vole.Pipe.write(fd, "late")
    Server.event(server, "wl_data_device", "leave")
    offer(server, 4, ["text/plain"], "enter", [9, a, 10, 20])
    assert dropped(peer) == [{:drop, :over, 10, 20, [:text]}]
    accept.(:main, :text)
    fd = fall.()
    :ok = Vole.Pipe.write(fd, "a")
    assert dropped(peer) == [{:drop, :text, 10, 20, "a"}]

    # It closes below the pointer.
    {window, _} = more(server, peer, :normal, [200, 100], [Client, :second, ["B", 300, 200]])
    assert_receive {:request, "wl_compositor", "create_surface", [b]}
    :ok = :peer.call(peer, Client, :name, [:b, window])
    offer(server, 5, ["text/plain"], "enter", [10, b, 10, 20])
    dropped(peer)
    accept.(:b, :text)
    requests()
    :ok = :peer.call(peer, Client, :close, [:b])
    assert {"wl_data_offer", "destroy", []} in requests()
    accept.(:b, nil)
    for {name, args} <- [{"motion", [0, 11, 21]}, {"drop", []}, {"leave", []}], do: device.(name, args)
    assert requests() == []
    assert drops(:peer.call(peer, Client, :events, [])) == []
    # The process still lives.
    kinds(peer, [])
    assert files(peer) == count
    :peer.stop(peer)
  end

  test "a drop with version 1 of the protocol, and another seat", %{folder: folder} do
    {server, peer, _} = clipboard(folder, 1)
    # The first message about the scale came before the clipboard was there.
    Server.event(server, "wp_fractional_scale_v1", "preferred_scale", [240])
    events(peer, &(&1 == {:scale, 2.0}))
    requests()
    offer(server, 0, ["text/plain"], "enter", [5, :surface, 10, 20])
    events(peer, &match?({:drop, :over, _, _, _}, &1))
    :peer.call(peer, Vole, :accept, [:main, :text])
    assert_receive {:request, "wl_data_offer", "accept", [5, "text/plain"]}
    Server.event(server, "wl_data_device", "drop")
    assert_receive {:request, "wl_data_offer", "receive", ["text/plain", fd]}
    :ok = Vole.Pipe.write(fd, "é")
    assert events(peer, &match?({:drop, :text, _, _, _}, &1)) == [{:drop, :text, 20, 40, "é"}]
    assert requests() == [{"wl_data_offer", "destroy", []}]
    offer(server, 1, ["text/plain"], "selection", [])
    kinds(peer, [:text])
    # The old seat takes its clipboard with it.
    Server.event(server, "wl_registry", "global_remove", [3])
    assert_receive {:request, "wl_seat", "release", []}
    assert Task.await(paste(peer, :text)) == {:error, :no_clipboard}
    Server.event(server, "wl_registry", "global", [40, "wl_seat", 9])
    assert_receive {:request, "wl_registry", "bind", [40, "wl_seat", _, _]}
    # The focus went with the old keyboard.
    assert Task.await(paste(peer, :text)) == {:error, :no_focus}
    keyboard(server, folder)
    assert_receive {:request, "wl_data_offer", "destroy", []}
    assert_receive {:request, "wl_data_device_manager", "get_data_device", _}
    offer(server, 2, ["text/plain"], "selection", [])
    kinds(peer, [:text])
    :peer.stop(peer)
  end

  test "functions of the system" do
    assert Door.symbol("libc", "pipe2") > 0
    assert Door.symbol("libc", "no_such_function") == 0
    for {library, name} <- [{"libm", "sin"}, {"/etc/passwd", "x"}, {"libc", "a\0b"}, {:libc, "pipe2"}], do: assert_raise(ArgumentError, fn -> Door.symbol(library, name) end)
  end

  test "a compositor that makes the file of the keys shorter", %{folder: folder} do
    {server, peer, _} = open(folder)
    keyboard(server, folder)
    file = Path.join(folder, "short")
    text = @keymap <> <<0>>
    File.write!(file, text)
    other = Task.async(fn -> for _ <- 1..3000, do: (File.write!(file, text); File.write!(file, "")) end)
    for _ <- 1..500, do: Server.event(server, "wl_keyboard", "keymap", [1, 0, byte_size(text)], file)
    Task.await(other, 30_000)
    keymap(server, folder)
    type(server, 30)
    events(peer, &(&1 == {:key, :up, "A"}))
    :peer.stop(peer)
  end
end
