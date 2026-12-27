# The title bar that Vole draws on Linux. The first tests have a made-up compositor with a mouse and a process in place of `Vole`. The others have the real `Vole` in a real compositor, where the test sends the events of the mouse.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Code.require_file("support/compositor.ex", __DIR__)
Code.require_file("support/bus.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

{:module, client, code, _} = defmodule Vole.TitleBarTest.Client do
  # It runs in a second BEAM as the process `Vole`, with the table of `Vole`, one window and its bar. It keeps each message, and the key of each picture.
  alias Vole.{Names, Pipe, TitleBar, Window, Vk.Door}

  def start(now) do
    me = self()
    spawn(fn -> Process.register(self(), Vole.Screens); theme() end)
    spawn(fn ->
      Process.register(self(), Vole)
      :ets.new(Vole, [:named_table, :public])
      {:module, _} = Code.ensure_loaded(TitleBar)
      for name <- [:picture, :items], do: :erlang.trace_pattern({TitleBar, name, 1}, true, [:local])
      :erlang.trace(:new, true, [:call])
      {hwnd, _} = Door.window_open(self(), "one", 0, 0, 480, 360, 5)
      send(me, {:made, hwnd})
      loop(%{hwnd: hwnd, life: Window.life(), now: now, bare: nil, bar: nil, all: [], fails: 0})
    end)
    receive do {:made, hwnd} -> hwnd after 15_000 -> :no_answer end
  end
  def popup(parent, at), do: Door.window_child(Process.whereis(Vole), parent, :popup, <<90::little-32, 90::little-32, at::binary, 0::32>>)
  @doc "The state of the process in place of `Vole`, with all messages since the last call."
  def look do
    send(Vole, {:look, self()})
    receive do {:look, st} -> st after 5000 -> :no_answer end
  end
  def tell(message), do: send(Vole, message)
  # The next file gets the last number that this process can have, so the door has none for its copy.
  def full do
    # 7 is RLIMIT_NOFILE.
    {0, _} = Pipe.call("setrlimit", [7, :bytes], <<300::native-64, 300::native-64>>)
    file = fn -> elem(Pipe.call("memfd_create", [:bytes, 1], "full\0"), 0) end
    Stream.repeatedly(file) |> Enum.take_while(&(&1 >= 0)) |> List.last() |> Pipe.close()
  end
  @doc "The messages of a process that had some of an old bar when it started the next one. There is no such window, so the new bar says nothing."
  def stale do
    for message <- [{:bar, 0}, {:bar, 0, :press}], do: send(self(), message)
    ref = 0 |> TitleBar.start(Window.life(), 15, %{}) |> Process.monitor()
    receive do {:DOWN, ^ref, _, _, _} -> :ok end
    {:messages, all} = Process.info(self(), :messages)
    for message <- all, elem(message, 0) == :bar, do: message
  end
  # The connection stays as long as it has a window.
  def second, do: Door.window_open(Process.whereis(Vole), "two", 0, 0, 480, 360, 5)

  defp theme, do: (receive do {:"$gen_call", from, :theme} -> GenServer.reply(from, :light) end; theme())
  defp loop(st) do
    hwnd = st.hwnd
    st = receive do
      {:look, to} -> send(to, {:look, %{st | all: Enum.reverse(st.all)}}); %{st | all: []}
      # A message for the bar, as `Vole` sends it.
      {:to_bar, message} -> send(st.bar, message); st
      # The next pictures fail, or with `:all` nobody answers.
      {:fails, n} -> %{st | fails: n}
      :close -> TitleBar.close(hwnd); st
      {:"$gen_call", _, _} when st.fails == :all -> st
      {:"$gen_call", from, {_, nil, {:picture, _, {w, h}, _}}} ->
        GenServer.reply(from, if(st.fails == 0, do: {:ok, :binary.copy("bgra", w * h)}, else: {:error, :new_card}))
        %{st | fails: max(st.fails - 1, 0)}
      {:trace, _, :call, {_, :picture, [key]}} -> keep(st, {:key, key})
      # One for each try.
      {:trace, _, :call, {_, :items, [key]}} -> keep(st, {:title, key.title})
      {:window, ^hwnd, m, w, l} ->
        case m do
          0x8005 -> Names.hear({:window, hwnd, m, w, l}); bar(st, {:scale, w})
          0x0005 -> bar(st, {:size, Bitwise.band(l, 0xFFFF), Bitwise.bsr(l, 16)})
          0x8008 -> bar(st, {:state, elem({:normal, :maximized, :fullscreen}, w)})
          0x0007 -> bar(st, {:focus, true})
          0x0008 -> bar(st, {:focus, false})
          0x8013 when st.bar == nil and w != 0 -> %{st | bar: TitleBar.start(hwnd, st.life, l, st.now)}
          0x8013 -> bar(st, {:shows, w != 0, l, false})
          _ -> st
        end
        |> keep({m, w, l})
      other -> keep(st, other)
    end
    loop(st)
  end
  defp keep(st, message), do: %{st | all: [message | st.all]}
  defp bar(st, message), do: (if(st.bar, do: send(st.bar, message)); st)
end

defmodule Vole.TitleBarTest do
  use ExUnit.Case
  import VoleTest.Look, only: [wait: 1]
  alias Vole.{TitleBar, Vk.Door}
  alias Vole.TitleBarTest.Client
  alias VoleTest.Compositor
  alias VoleTest.Compositor.Peer
  @client {client, code}
  @all [{"wl_compositor", 6}, {"wl_subcompositor", 1}, {"wl_shm", 2}, {"xdg_wm_base", 6}, {"wl_seat", 9}, {"wp_viewporter", 1}, {"wp_fractional_scale_manager_v1", 1}, {"wp_cursor_shape_manager_v1", 1}]
  @left 0x110
  @right 0x111

  @moduletag skip: :os.type() != {:unix, :linux}

  setup do
    folder = Path.join(System.tmp_dir!(), "vole-bar-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)
    %{folder: folder}
  end

  # A window of 480 x 360 pixels, which are 320 x 240 units at the scale 1.5, with its bar. `bar`, `border` and `inside` are the surfaces, and `made` the requests that made the bar.
  defp open(folder, now \\ %{}, globals \\ @all) do
    server = Compositor.start(Path.join(folder, "w"), globals)
    peer = Peer.start(@client, folder, "w")
    on_exit(fn -> Process.alive?(peer) && Process.exit(peer, :kill) end)
    now = Map.merge(%{title: "one", max: nil, focus: true, state: :normal}, now)
    task = Task.async(fn -> :peer.call(peer, Client, :start, [now], 15_000) end)
    assert_receive {:request, "wl_compositor", "create_surface", [inside]}, 5000
    assert_receive {:request, "wl_surface", "commit", []}, 5000
    if List.keymember?(globals, "wp_fractional_scale_manager_v1", 0), do: Compositor.event(server, "wp_fractional_scale_v1", "preferred_scale", [180])
    st = %{server: server, peer: peer, inside: inside}
    # "client side"
    if List.keymember?(globals, "zxdg_decoration_manager_v1", 0), do: Compositor.event(server, "zxdg_toplevel_decoration_v1", "configure", [1])
    configure(st, 0, 0, [], 7)
    assert_receive {:request, "xdg_surface", "ack_configure", [7]}
    st = Map.merge(st, %{hwnd: Task.await(task)})
    made = until(&match?({_, "set_window_geometry", [0, -32 | _]}, &1))
    [bar | more] = for {_, "create_surface", [id]} <- made, do: id
    if List.keymember?(globals, "wl_seat", 0) do
      Compositor.event(server, "wl_seat", "capabilities", [3])
      assert_receive {:request, "wl_seat", "get_keyboard", _}
    end
    st = Map.merge(st, %{bar: bar, border: List.first(more), made: made})
    # The first picture.
    drawn(st)
    st
  end
  defp configure(st, w, h, states, serial) do
    Compositor.event(st.server, "xdg_toplevel", "configure", [w, h, for(s <- states, into: <<>>, do: <<s::native-32>>)])
    Compositor.event(st.server, "xdg_surface", "configure", [serial])
  end
  # The requests up to the first one that `last` finds.
  defp until(last) do
    receive do
      {:request, i, name, args} -> if(last.({i, name, args}), do: [{i, name, args}], else: [{i, name, args} | until(last)])
    after
      5000 -> flunk("a request did not come")
    end
  end
  defp requests, do: (receive do {:request, i, name, args} -> [{i, name, args} | requests()] after 0 -> [] end)
  defp look(st), do: :peer.call(st.peer, Client, :look, [])
  defp tell(st, message), do: :peer.call(st.peer, Client, :tell, [message])
  defp size(st), do: :peer.call(st.peer, Door, :window_size, [st.hwnd])
  defp objects(st), do: :peer.call(st.peer, Door, :wayland_objects, [st.hwnd])
  # Waits until the bar has nothing more to do, and gives the keys of the pictures since the last call, or the title of each try.
  defp drawn(st, what \\ :key) do
    wait(fn ->
      bar = look_bar(st)
      Process.sleep(30)
      info = :peer.call(st.peer, Process, :info, [bar, [:message_queue_len, :status, :monitors]])
      # The one that stays is that of the window, and the other one that of a picture.
      info == nil or match?([message_queue_len: 0, status: :waiting, monitors: [_]], info)
    end)
    keys = for {^what, key} <- all(st), do: key
    # Each request of the bar is in the mailbox after this one, and stays there.
    :ok = :peer.call(st.peer, Door, :wayland, [st.hwnd, objects(st).toplevel, "set_app_id", ["last"]])
    for {i, name, args} <- until(&(&1 == {"xdg_toplevel", "set_app_id", ["last"]})), args != ["last"], do: send(self(), {:request, i, name, args})
    keys
  end
  defp look_bar(st), do: (now = look(st); Process.put(:all, Process.get(:all, []) ++ now.all); now.bar)
  defp all(st), do: (look_bar(st); Process.delete(:all))

  defp mouse(st, name, args), do: Compositor.event(st.server, "wl_pointer", name, args)
  defp enter(st, serial, surface, x, y), do: mouse(st, "enter", [serial, surface, x, y])
  defp down(st, serial, time \\ 0, button \\ @left), do: mouse(st, "button", [serial, time, button, 1])
  defp up(st, serial, time \\ 0, button \\ @left), do: mouse(st, "button", [serial, time, button, 0])
  defp move(st, x, y), do: mouse(st, "motion", [0, x, y])
  defp seat(st), do: (requests(); enter(st, 2, st.bar, 20, 10); down(st, 3, 0, @right); {_, _, [seat | _]} = List.last(until(&match?({_, "show_window_menu", _}, &1))); seat)
  # The requests to the window during `work`. The menu is the last one, so all before it is there.
  defp asked(st, work) do
    requests()
    work.()
    enter(st, 900, st.bar, 20, 10)
    down(st, 901, 0, @right)
    up(st, 902, 0, @right)
    for {"xdg_toplevel", name, args} <- until(&match?({_, "show_window_menu", [_, 901, _, _]}, &1)), not match?([_, 901, _, _], args), do: {name, args}
  end

  test "the bar and the border: their places, and the sizes that the compositor and the window have", %{folder: folder} do
    st = open(folder)
    %{bar: bar, border: border, inside: inside} = st
    # The window has its geometry before the bar is there, and does not count the bar yet.
    assert [{"xdg_surface", "set_window_geometry", [0, 0, 320, 240]}, {"wl_registry", "bind", [_, "wp_viewporter", 1, _]}, {"wl_registry", "bind", [_, "wl_subcompositor", 1, _]},
            {_, "create_surface", [^bar]}, {_, "get_subsurface", [above, ^bar, ^inside]}, {_, "set_position", [0, -32]}, {_, "set_desync", []}, {_, "get_viewport", [_, ^bar]},
            {_, "create_surface", [^border]}, {_, "get_subsurface", [below, ^border, ^inside]}, {_, "set_position", [-8, -40]}, {_, "set_desync", []}, {_, "get_viewport", [_, ^border]},
            {"wl_subsurface", "place_below", [^inside]}, {"wl_subcompositor", "destroy", []}, {"wp_viewporter", "destroy", []} | shown] = st.made |> Enum.drop_while(&(&1 != {"wp_viewport", "set_destination", [320, 240]})) |> tl()
    assert above != below
    # The bar is there with one color before its height counts.
    assert [{_, "create_pool", [_, _, 4]}, {_, "create_buffer", [one, 0, 1, 1, 4, 0]}, {_, "destroy", []}, {"wl_surface", "attach", [one, 0, 0]}, {_, "damage", _}, {"wp_viewport", "set_destination", [320, 32]},
            {"wl_surface", "commit", []} | _] = shown
    assert List.last(st.made) == {"xdg_surface", "set_window_geometry", [0, -32, 320, 272]}
    assert size(st) == {480, 360} and objects(st).bar == 32
    assert Enum.sort(Compositor.objects(st.server, "wl_surface")) == Enum.sort([inside, bar, border])

    # The compositor names a size with the bar. Each part gets the new width.
    parts = fn work ->
      requests()
      work.()
      keys = drawn(st)
      {keys, requests()}
    end
    {keys, asked} = parts.(fn -> configure(st, 500, 432, [], 8) end)
    assert size(st) == {750, 600} and List.last(keys).w == 500
    for wanted <- [{"xdg_surface", "set_window_geometry", [0, -32, 500, 432]}, {"wp_viewport", "set_destination", [500, 32]}, {"wp_viewport", "set_destination", [516, 448]}], do: assert(wanted in asked)
    # The picture is in real pixels.
    assert Enum.any?(asked, &match?({_, "create_buffer", [_, 0, 750, 48, 3000, 0]}, &1))

    # Maximized it has no border.
    {keys, asked} = parts.(fn -> configure(st, 1000, 700, [1], 9) end)
    assert size(st) == {1500, 1002} and match?(%{w: 1000, zoomed: true}, List.last(keys))
    assert {"xdg_surface", "set_window_geometry", [0, -32, 1000, 700]} in asked and Enum.count(asked, &(&1 == {"wl_surface", "attach", [0, 0, 0]})) == 1
    # In fullscreen it has no bar, and nobody makes a picture of it.
    {keys, asked} = parts.(fn -> configure(st, 1000, 700, [2], 10) end)
    assert size(st) == {1500, 1050} and keys == []
    assert {"xdg_surface", "set_window_geometry", [0, 0, 1000, 700]} in asked and Enum.count(asked, &(&1 == {"wl_surface", "attach", [0, 0, 0]})) == 1
    # Both come back.
    {keys, asked} = parts.(fn -> configure(st, 0, 0, [], 11) end)
    assert size(st) == {750, 600} and match?(%{w: 500, zoomed: false}, List.last(keys))
    for wanted <- [{"xdg_surface", "set_window_geometry", [0, -32, 500, 432]}, {"wp_viewport", "set_destination", [500, 32]}, {"wp_viewport", "set_destination", [516, 448]}], do: assert(wanted in asked)
    refute {"wl_surface", "attach", [0, 0, 0]} in asked
    # The window draws once more after the bar is there, because the compositor can have counted the window without it.
    configure(st, 1000, 700, [2], 12)
    drawn(st)
    configure(st, 0, 0, [], 13)
    wait(fn -> look_bar(st); Enum.count(Process.get(:all), &(&1 == {0x000F, 0, 0})) == 2 end)
    :peer.stop(st.peer)
  end

  test "a drag moves the window, and a double click maximizes it or brings it back", %{folder: folder} do
    st = open(folder)
    seat = seat(st)
    click = fn serial, time -> down(st, serial, time); up(st, serial + 1, time + 50) end
    # The first few units are no drag.
    assert asked(st, fn -> enter(st, 10, st.bar, 100, 10); down(st, 11); move(st, 104, 14); up(st, 12) end) == []
    assert asked(st, fn -> enter(st, 13, st.bar, 100, 10); down(st, 14, 600); move(st, 103, 10); move(st, 105, 10); move(st, 150, 10); mouse(st, "leave", [15, st.bar]) end) == [{"move", [seat, 14]}]
    # Only the left button drags.
    assert asked(st, fn -> enter(st, 16, st.bar, 100, 10); down(st, 17, 0, 0x112); move(st, 150, 10); up(st, 18, 0, 0x112); move(st, 100, 10) end) == []

    assert asked(st, fn -> enter(st, 20, st.bar, 100, 10); click.(21, 1000); click.(23, 1300) end) == [{"set_maximized", []}]
    # A third press is no second double click, and the next two are one again.
    assert asked(st, fn -> enter(st, 30, st.bar, 100, 10); for(i <- 0..3, do: click.(31 + 2 * i, 2000 + 200 * i)) end) == [{"set_maximized", []}, {"set_maximized", []}]
    # Too late, at another place, and after a drag.
    assert asked(st, fn -> enter(st, 40, st.bar, 100, 10); click.(41, 5000); click.(43, 5401) end) == []
    assert asked(st, fn -> enter(st, 50, st.bar, 100, 10); click.(51, 6000); move(st, 105, 10); click.(53, 6100) end) == []
    assert asked(st, fn -> enter(st, 60, st.bar, 100, 10); down(st, 61, 7000); move(st, 110, 10); up(st, 62, 7050); move(st, 100, 10); click.(63, 7100) end) == [{"move", [seat, 61]}]
    configure(st, 1000, 700, [1], 8)
    drawn(st)
    assert asked(st, fn -> enter(st, 70, st.bar, 100, 10); click.(71, 8000); click.(73, 8100) end) == [{"unset_maximized", []}]
    # The clock of the compositor begins again after 49 days.
    assert asked(st, fn -> enter(st, 80, st.bar, 100, 10); click.(81, 0xFFFFFFF0); click.(83, 100); click.(85, 300) end) == [{"unset_maximized", []}]
    :peer.stop(st.peer)
  end

  test "each button acts when it goes up over the button where it went down", %{folder: folder} do
    st = open(folder)
    # The buttons are 40 units wide, and the last one ends at 320.
    press = fn from, to -> asked(st, fn -> enter(st, 10, st.bar, elem(from, 0), elem(from, 1)); down(st, 11); move(st, elem(to, 0), elem(to, 1)); up(st, 12) end) end
    closes = fn -> Enum.count(all(st), &(&1 == {0x0010, 0, 0})) end
    drawn(st)
    for {places, wanted, closed} <- [{[{200, 0}, {239.99, 31.99}, {220, 16}], [{"set_minimized", []}], 0}, {[{240, 0}, {279.99, 31.99}], [{"set_maximized", []}], 0}, {[{280, 0}, {319.99, 31.99}], [], 1}],
        place <- places, to <- places do
      assert press.(place, to) == wanted
      assert closes.() == closed
    end
    # Over another button, under the bar, and outside of the window. The bar itself is no button.
    for {from, to} <- [{{220, 16}, {260, 16}}, {{260, 16}, {300, 16}}, {{300, 16}, {220, 16}}, {{300, 16}, {300, 32}}, {{300, 16}, {320, 16}}, {{300, 16}, {300, -1}}, {{199.5, 16}, {202, 16}}, {{202, 16}, {199, 16}}] do
      assert press.(from, to) == []
      assert closes.() == 0
    end
    # Out and back is fine.
    assert asked(st, fn -> enter(st, 20, st.bar, 220, 16); down(st, 21); move(st, 220, 60); move(st, 221, 16); up(st, 22) end) == [{"set_minimized", []}]
    # Another button of the mouse does nothing, and a press that began somewhere else too.
    assert asked(st, fn -> enter(st, 30, st.bar, 300, 16); down(st, 31, 0, @right); up(st, 32, 0, @right); down(st, 33, 0, 0x112); up(st, 34, 0, 0x112); up(st, 35) end) == []
    assert closes.() == 0
    # The third button brings a maximized window back.
    configure(st, 1000, 700, [1], 8)
    drawn(st)
    assert press.({940, 16}, {940, 16}) == [{"unset_maximized", []}]

    # The look of the button under the pointer, and of the one that is down.
    enter(st, 40, st.bar, 990, 16)
    assert %{hot: :close, down: nil} = List.last(drawn(st))
    down(st, 41)
    assert %{hot: :close, down: :close} = List.last(drawn(st))
    move(st, 950, 16)
    assert %{hot: nil, down: nil} = List.last(drawn(st))
    up(st, 42)
    assert %{hot: :maximize, down: nil} = List.last(drawn(st))
    mouse(st, "leave", [43, st.bar])
    assert %{hot: nil, down: nil} = List.last(drawn(st))
    :peer.stop(st.peer)
  end

  test "a button that would do nothing is not there, and the menu is that of the compositor", %{folder: folder} do
    st = open(folder)
    seat = seat(st)
    can = fn all -> Compositor.event(st.server, "xdg_toplevel", "wm_capabilities", [for(n <- all, into: <<>>, do: <<n::native-32>>)]) end
    assert Enum.all?([%{max: nil}, %{max: {0, 0}}], fn new -> tell(st, {:to_bar, {:options, new}}); drawn(st) == [] end)
    tell(st, {:to_bar, {:options, %{max: {0, 500}}}})
    assert %{buttons: [:minimize, :close]} = List.last(drawn(st))
    # The next button has its place, and a double click does nothing.
    assert asked(st, fn -> enter(st, 10, st.bar, 260, 16); down(st, 11); up(st, 12) end) == [{"set_minimized", []}]
    assert asked(st, fn -> enter(st, 20, st.bar, 100, 16); for(i <- 0..1, do: (down(st, 21 + 2 * i, i * 100); up(st, 22 + 2 * i, i * 100))) end) == []
    # The compositor can maximize it all the same, and then there is a way back.
    configure(st, 1000, 700, [1], 8)
    assert %{buttons: [:minimize, :maximize, :close]} = List.last(drawn(st))
    configure(st, 0, 0, [], 9)
    tell(st, {:to_bar, {:options, %{max: nil}}})
    drawn(st)
    # 1 is the menu, 2 maximize, 3 fullscreen, 4 minimize.
    for {all, buttons} <- [{[4], [:minimize, :close]}, {[2, 3], [:maximize, :close]}, {[], [:close]}] do
      can.(all)
      assert List.last(drawn(st)).buttons == buttons
    end
    requests()
    enter(st, 30, st.bar, 20, 10)
    down(st, 31, 0, @right)
    can.([1, 2, 3, 4])
    drawn(st)
    refute List.keymember?(requests(), "show_window_menu", 1)
    # Its place counts from the first pixel under the bar.
    enter(st, 32, st.bar, 30.7, 10.5)
    down(st, 33, 0, @right)
    assert_receive {:request, "xdg_toplevel", "show_window_menu", [^seat, 33, 30, -22]}, 5000
    :peer.stop(st.peer)
  end

  test "each edge of the border changes the size, with its pointer", %{folder: folder} do
    st = open(folder)
    seat = seat(st)
    # The border is 336 x 288 units, and a corner reaches 24 units along both of its edges. The names are those of `resize_edge`, and the last number that of `set_shape`.
    for {{places, edge, shape}, i} <- Enum.with_index([
          {[{168, 0}, {24, 7.99}, {311.99, 3}], 1, 27}, {[{168, 280}, {24, 287.99}, {311.99, 284}], 2, 27}, {[{0, 100}, {7.99, 24}, {3, 263.99}], 4, 26}, {[{328, 100}, {335.99, 24}, {330, 263.99}], 8, 26},
          {[{0, 0}, {23.99, 7}, {7, 23.99}], 5, 29}, {[{335.99, 0}, {312, 7}, {328, 23.99}], 9, 28}, {[{0, 287.99}, {23.99, 280}, {7, 264}], 6, 28}, {[{335.99, 287.99}, {312, 280}, {328, 264}], 10, 29}]),
        {{x, y}, j} <- Enum.with_index(places) do
      serial = 100 + 10 * i + 2 * j
      requests()
      enter(st, serial, st.border, x, y)
      assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [^serial, ^shape]}, 5000
      down(st, serial + 1)
      assert_receive {:request, "xdg_toplevel", "resize", [^seat, pressed, ^edge]}, 5000
      assert pressed == serial + 1
    end
    # Each shape goes out one time, and the bar has the arrow.
    shapes = fn work -> asked(st, fn -> work.(); drawn(st); send(self(), {:shapes, for({_, "set_shape", args} <- requests(), do: args)}) end); receive do {:shapes, all} -> all end end
    assert shapes.(fn -> enter(st, 200, st.border, 100, 3); for(x <- [110, 120, 15, 3], do: move(st, x, 3)); move(st, 3, 100) end) == [[200, 27], [200, 29], [200, 26]]
    assert shapes.(fn -> enter(st, 201, st.bar, 100, 3); for(x <- [110, 260, 300], do: move(st, x, 3)) end) == [[201, 1]]
    # Only the left button, and not when the pointer is gone.
    assert asked(st, fn -> enter(st, 210, st.border, 3, 100); down(st, 211, 0, @right); up(st, 212, 0, @right); mouse(st, "leave", [213, st.border]) end) == []
    # A new size moves the edges.
    configure(st, 500, 432, [], 8)
    drawn(st)
    assert asked(st, fn -> enter(st, 220, st.border, 332, 3); down(st, 221); up(st, 222); enter(st, 223, st.border, 510, 100); down(st, 224); up(st, 225) end) == [{"resize", [seat, 221, 1]}, {"resize", [seat, 224, 8]}]
    # A maximized window has none. Such an event can be on its way.
    configure(st, 1000, 700, [1], 9)
    drawn(st)
    assert asked(st, fn -> enter(st, 230, st.border, 3, 100); down(st, 231); up(st, 232) end) == []
    :peer.stop(st.peer)
  end

  test "the program hears nothing of the mouse over the bar and the border, and its own places count from under the bar", %{folder: folder} do
    st = open(folder)
    all(st)
    for {surface, serial} <- [{st.bar, 10}, {st.border, 20}] do
      asked(st, fn -> enter(st, serial, surface, 3, 3); down(st, serial + 1); up(st, serial + 2); mouse(st, "axis", [0, 0, 10]); mouse(st, "frame", []); move(st, 4, 4); mouse(st, "leave", [serial + 3, surface]) end)
      # `Vole` closes the popups then. The second press is that of `asked/2`.
      assert all(st) |> Enum.reject(&(elem(&1, 0) in [:key, :title])) == [{:bar, st.hwnd, :press}, {:bar, st.hwnd, :press}]
    end
    enter(st, 30, st.inside, 0, 0)
    move(st, 10, 20)
    down(st, 31)
    wait(fn -> objects(st).serial == 31 end)
    # WM_MOUSEMOVE and WM_LBUTTONDOWN at 15, 30 in real pixels.
    assert [{0x0200, _, 0}, {0x0200, _, 0x1E000F}, {0x0201, _, 0x1E000F}] = for({m, _, _} = message when m in [0x0200, 0x0201] <- all(st), do: message)
    :peer.stop(st.peer)
  end

  test "a request that the door refuses does not end the bar", %{folder: folder} do
    st = open(folder)
    bar = look_bar(st)
    # The pointer went, and another object has its number.
    tell(st, {:to_bar, {:wayland, objects(st).toplevel, "wl_pointer", "enter", [10, st.bar, 20.0, 10.0]}})
    drawn(st)
    :peer.call(st.peer, Client, :full, [])
    tell(st, {:to_bar, {:options, %{title: "two"}}})
    assert [%{title: "two"}] = drawn(st)
    assert asked(st, fn -> enter(st, 20, st.bar, 220, 16); down(st, 21); up(st, 22) end) == [{"set_minimized", []}]
    assert look_bar(st) == bar and :peer.call(st.peer, Process, :alive?, [bar])
    :peer.stop(st.peer)
  end

  test "a bar that crashes frees all that it made, and leaves no message for the next one", %{folder: folder} do
    st = open(folder)
    enter(st, 10, st.bar, 20, 10)
    drawn(st)
    tell(st, {:to_bar, {:options, :wrong}})
    wait(fn -> Compositor.objects(st.server, "wl_surface") == [st.inside] end)
    for i <- ["wl_buffer", "wl_subsurface"], do: assert(Compositor.objects(st.server, i) == [])
    assert :peer.call(st.peer, Client, :stale, []) == []
    :peer.stop(st.peer)
  end

  test "a new width stretches the old picture at once, and no width is 0", %{folder: folder} do
    st = open(folder)
    tell(st, {:fails, :all})
    requests()
    configure(st, 500, 432, [], 8)
    until(&(&1 == {"wp_viewport", "set_destination", [500, 32]}))
    assert_receive {:request, "wl_surface", "commit", []}, 5000
    # `Vole` hears the scale after the size changed.
    Compositor.event(st.server, "wp_fractional_scale_v1", "preferred_scale", [120])
    configure(st, 1, 33, [], 9)
    wait(fn -> size(st) == {1, 1} end)
    requests()
    :peer.call(st.peer, Vole.Names, :hear, [{:window, st.hwnd, 0x8005, 360, 0}])
    tell(st, {:to_bar, :look})
    enter(st, 10, st.bar, 0.5, 10)
    for {"wp_viewport", "set_destination", size} <- until(&(&1 == {"wp_cursor_shape_device_v1", "set_shape", [10, 1]})), do: assert(0 not in size)
    :peer.stop(st.peer)
  end

  test "a mouse that goes and comes back has its pointer over the bar again", %{folder: folder} do
    st = open(folder)
    enter(st, 10, st.bar, 100, 10)
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [10, 1]}, 5000
    for serial <- 11..14 do
      requests()
      Compositor.event(st.server, "wl_seat", "capabilities", [2])
      assert_receive {:request, "wl_pointer", "release", []}, 5000
      Compositor.event(st.server, "wl_seat", "capabilities", [3])
      assert_receive {:request, "wl_seat", "get_pointer", [pointer]}, 5000
      # One of the door, and one of the bar.
      assert_receive {:request, "wp_cursor_shape_manager_v1", "get_pointer", [_, ^pointer]}, 5000
      enter(st, serial, st.bar, 100, 10)
      assert_receive {:request, "wp_cursor_shape_manager_v1", "get_pointer", [_, ^pointer]}, 5000
      assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [^serial, 1]}, 5000
    end
    drawn(st)
    # No old one stays: one of the door, and one of the bar.
    assert length(Compositor.objects(st.server, "wp_cursor_shape_device_v1")) == 2 and Compositor.objects(st.server, "wp_cursor_shape_manager_v1") |> length() == 1
    :peer.stop(st.peer)
  end

  test "a new picture only when something in it changed, and the compositor keeps no old one", %{folder: folder} do
    st = open(folder)
    enter(st, 10, st.bar, 20, 10)
    for x <- 21..60, do: move(st, x, 10)
    tell(st, {:to_bar, {:options, %{title: "one"}}})
    tell(st, {:window, st.hwnd, 0x000F, 0, 0})
    configure(st, 0, 0, [], 8)
    assert drawn(st) == []
    tell(st, {:to_bar, {:options, %{title: "two"}}})
    assert [%{title: "two", focus: true, theme: :light}] = drawn(st)
    tell(st, {:to_bar, {:theme, :dark}})
    assert [%{theme: :dark}] = drawn(st)
    Compositor.event(st.server, "wl_keyboard", "enter", [11, st.inside, <<>>])
    Compositor.event(st.server, "wl_keyboard", "leave", [12, st.inside])
    assert %{focus: false} = List.last(drawn(st))
    requests()
    Compositor.event(st.server, "wp_fractional_scale_v1", "preferred_scale", [240])
    configure(st, 0, 0, [], 9)
    assert %{scale: 240, w: 240} = List.last(drawn(st))
    assert Enum.any?(requests(), &match?({_, "create_buffer", [_, 0, 480, 64, 1920, 0]}, &1))

    # The compositor is done with all but the last one.
    old = st.server |> Compositor.objects("wl_buffer") |> Enum.sort()
    for buffer <- Enum.drop(old, -1), do: Compositor.event(st.server, {"wl_buffer", buffer}, "release")
    drawn(st)
    assert Compositor.objects(st.server, "wl_buffer") == [List.last(old)]
    :peer.stop(st.peer)
  end

  test "a card that was lost gets the picture again, and a bar without its title is better than none", %{folder: folder} do
    st = open(folder)
    tries = fn fails, title ->
      requests()
      tell(st, {:fails, fails})
      tell(st, {:to_bar, {:options, %{title: title}}})
      {drawn(st, :title), List.keymember?(requests(), "create_buffer", 1)}
    end
    assert tries.(1, "two") == {["two", "two"], true}
    assert tries.(2, "three") == {["three", "three", ""], true}
    # The old picture stays, and nobody tries again and again.
    assert tries.(3, "four") == {["four", "four", ""], false}
    tell(st, {:window, st.hwnd, 0x0005, 0, 0})
    assert drawn(st, :title) == [] and requests() == []
    tell(st, {:to_bar, :new_card})
    assert drawn(st, :title) == ["four"] and List.keymember?(requests(), "create_buffer", 1)
    :peer.stop(st.peer)
  end

  test "frame: takes the bar away and brings it back, and the inside keeps its size", %{folder: folder} do
    st = open(folder)
    for _ <- 1..2 do
      requests()
      all(st)
      tell(st, {:to_bar, {:shows, false, 15, true}})
      drawn(st)
      asked = requests()
      assert Enum.count(asked, &(&1 == {"wl_surface", "attach", [0, 0, 0]})) == 2 and {"xdg_surface", "set_window_geometry", [0, 0, 320, 240]} in asked
      assert size(st) == {480, 360} and objects(st).bar == 0
      tell(st, {:to_bar, {:shows, true, 15, true}})
      wait(fn -> objects(st).bar == 32 end)
      assert [%{w: 320}] = drawn(st)
      asked = requests()
      for wanted <- [{"xdg_surface", "set_window_geometry", [0, -32, 320, 272]}, {"wp_viewport", "set_destination", [320, 32]}, {"wp_viewport", "set_destination", [336, 288]}], do: assert(wanted in asked)
      assert size(st) == {480, 360}
    end
    # Also after a size of the compositor. The outside of a maximized window stays.
    for {states, sizes} <- [{[], [{{750, 600}, [0, 0, 500, 400]}, {{750, 600}, [0, -32, 500, 432]}]}, {[1], [{{750, 648}, [0, 0, 500, 432]}, {{750, 600}, [0, -32, 500, 432]}]}] do
      configure(st, 500, 432, states, 8)
      drawn(st)
      for {{size, geometry}, on} <- Enum.zip(sizes, [false, true]) do
        requests()
        tell(st, {:to_bar, {:shows, on, 15, true}})
        assert {_, _, ^geometry} = List.last(until(&match?({_, "set_window_geometry", _}, &1)))
        assert size(st) == size
        drawn(st)
      end
    end
    :peer.stop(st.peer)
  end

  test "a compositor that draws a frame itself gets no bar, and one that changes its mind", %{folder: folder} do
    st = open(folder, %{}, [{"zxdg_decoration_manager_v1", 1} | @all])
    assert objects(st).bar == 32
    Compositor.event(st.server, "zxdg_toplevel_decoration_v1", "configure", [2])
    configure(st, 0, 0, [], 8)
    wait(fn -> objects(st).bar == 0 end)
    assert size(st) == {480, 360}
    # A size that comes with such a change counts for the frame that the compositor chose.
    Compositor.event(st.server, "zxdg_toplevel_decoration_v1", "configure", [1])
    configure(st, 500, 432, [], 9)
    wait(fn -> objects(st).bar == 32 end)
    assert size(st) == {750, 600}
    Compositor.event(st.server, "zxdg_toplevel_decoration_v1", "configure", [2])
    configure(st, 500, 400, [], 10)
    wait(fn -> objects(st).bar == 0 end)
    assert size(st) == {750, 600}
    :peer.stop(st.peer)
  end

  test "without a viewport the picture has the size of the bar, and there is no border", %{folder: folder} do
    st = open(folder, %{}, for({name, _} = g <- @all, name not in ["wp_viewporter", "wp_fractional_scale_manager_v1", "wp_cursor_shape_manager_v1"], do: g))
    assert st.border == nil and size(st) == {480, 360}
    assert Enum.any?(st.made, &match?({_, "create_buffer", [_, 0, 480, 32, 1920, 0]}, &1))
    # No pointer of its own, and all else works.
    assert asked(st, fn -> enter(st, 10, st.bar, 380, 16); down(st, 11); up(st, 12) end) == [{"set_minimized", []}]
    configure(st, 500, 432, [], 8)
    assert %{w: 500} = List.last(drawn(st))
    assert size(st) == {500, 400}
    :peer.stop(st.peer)
  end

  test "a popup counts from the window under the bar", %{folder: folder} do
    st = open(folder)
    popup = fn ->
      task = Task.async(fn -> :peer.call(st.peer, Client, :popup, [st.hwnd, <<12::little-32, 9::little-32, 30::little-32, 18::little-32>>]) end)
      assert_receive {:request, "xdg_positioner", "set_anchor_rect", place}, 5000
      assert_receive {:request, "xdg_surface", "get_popup", _}, 5000
      Compositor.events(st.server, [{"xdg_popup", "configure", [0, 0, 60, 60]}, {"xdg_surface", "configure", [9]}])
      {hwnd, _} = Task.await(task)
      :ok = :peer.call(st.peer, Door, :window_post, [hwnd, 0x8001, 0, 0])
      place
    end
    assert popup.() == [8, 6 + 32, 20, 12]
    configure(st, 1000, 700, [2], 8)
    drawn(st)
    assert popup.() == [8, 6, 20, 12]
    :peer.stop(st.peer)
  end

  test "a window that closes ends its bar first, also while a picture is on its way", %{folder: folder} do
    st = open(folder)
    enter(st, 10, st.bar, 20, 10)
    drawn(st)
    bar = look_bar(st)
    tell(st, {:fails, :all})
    tell(st, {:to_bar, {:options, %{title: "two"}}})
    wait(fn -> Enum.any?(all(st), &match?({:key, %{title: "two"}}, &1)) end)
    # It hears the mouse all the time.
    assert asked(st, fn -> enter(st, 20, st.bar, 220, 16); down(st, 21); up(st, 22) end) == [{"set_minimized", []}]
    task = Task.async(fn -> :peer.call(st.peer, Client, :second, []) end)
    assert_receive {:request, "xdg_toplevel", "set_title", ["two"]}, 5000
    assert_receive {:request, "wl_surface", "commit", []}, 5000
    configure(st, 0, 0, [], 8)
    Task.await(task)
    requests()
    tell(st, :close)
    wait(fn -> length(Compositor.objects(st.server, "wl_surface")) == 1 end)
    ends = for {i, "destroy", _} <- requests(), i in ["wl_subsurface", "wl_surface", "xdg_toplevel", "xdg_surface"], do: i
    assert ends == ["wl_subsurface", "wl_surface", "wl_subsurface", "wl_surface", "xdg_toplevel", "xdg_surface", "wl_surface"]
    for i <- ["wl_buffer", "wl_subsurface"], do: assert(Compositor.objects(st.server, i) == [])
    assert length(Compositor.objects(st.server, "wp_cursor_shape_device_v1")) <= 1
    refute :peer.call(st.peer, Process, :alive?, [bar])
    :peer.stop(st.peer)
  end

  test "after a crash of Vole the bar frees all that it made", %{folder: folder} do
    st = open(folder)
    enter(st, 10, st.bar, 20, 10)
    drawn(st)
    bar = look_bar(st)
    vole = :peer.call(st.peer, Process, :whereis, [Vole])
    :peer.call(st.peer, Process, :exit, [vole, :kill])
    wait(fn -> Compositor.objects(st.server, "wl_surface") == [st.inside] end)
    for i <- ["wl_buffer", "wl_subsurface"], do: assert(Compositor.objects(st.server, i) == [])
    wait(fn -> not :peer.call(st.peer, Process, :alive?, [bar]) end)
    :peer.stop(st.peer)
  end
end

defmodule Vole.TitleBarWindowTest do
  # The real `Vole` in a real compositor that draws no frame, such as Weston. The test sends the events of a mouse as the door does.
  use ExUnit.Case
  import VoleTest.Look, only: [wait: 1]
  alias Vole.{TitleBar, Vk.Door}
  @card Vole.TestSetup.skip()
  @moduletag skip: @card || :os.type() != {:unix, :linux}
  @window !System.get_env("VOLE_SCREEN") && "no screen for windows"

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    :ok
  end

  defp start(opts \\ []) do
    {:ok, vole} = Vole.open(Keyword.merge([supervisor: Demo, size: {400, 300}, layer: System.get_env("VOLE_LAYER") == "1"], opts))
    vole
  end
  defp windows, do: :sys.get_state(Vole).windows
  defp hwnd(name), do: windows()[name].hwnd
  defp size(name), do: Door.window_size(hwnd(name))
  defp height(name), do: Door.wayland_objects(hwnd(name)).bar
  defp hears(name, event), do: (event = if(name == :main, do: {:vole, event}, else: {:vole, name, event}); assert_receive(^event, 5000))
  defp gone(pid), do: wait(fn -> not Process.alive?(pid) end)

  # All requests during `work` as `{process, window, name, arguments, answer}`, and the messages that close a window.
  defp traced(work) do
    for name <- [:wayland, :window_post], do: :erlang.trace_pattern({Door, name, 4}, [{:_, [], [{:return_trace}]}], [])
    :erlang.trace(:all, true, [:call])
    work.()
    # The requests of a bar that still draws.
    Process.sleep(300)
    :erlang.trace(:all, false, [:call])
    calls(%{})
  end
  defp calls(open) do
    receive do
      {:trace, pid, :call, {Door, _, args}} -> calls(Map.put(open, pid, args))
      {:trace, pid, :return_from, {Door, _, 4}, answer} ->
        [window, object, name, args] = open[pid]
        [{pid, window, if(is_binary(name), do: name, else: object), args, answer} | calls(open)]
    after
      100 -> []
    end
  end
  # The surface of the bar of a window that opened during `calls`.
  defp surface(calls, name) do
    %{hwnd: hwnd, bar: bar} = windows()[name]
    Enum.find_value(calls, fn call -> with {^bar, ^hwnd, "create_surface", _, {:ok, surface}} <- call, do: surface, else: (_ -> nil) end)
  end
  # The left button goes down and up on the bar, `right` units from its right end.
  defp press(name, surface, right) do
    {w, _} = size(name)
    for {event, args} <- [{"enter", [1, surface, w - right + 0.0, 16.0]}, {"button", [2, 0, 0x110, 1]}, {"button", [3, 0, 0x110, 0]}, {"leave", [4, surface]}], do: send(windows()[name].bar, {:wayland, 1, "wl_pointer", event, args})
  end

  @tag skip: @window
  test "the buttons of a real window minimize, maximize, restore and close it" do
    calls = traced(fn ->
      start()
      {:ok, :two, []} = Vole.window(:two, size: {320, 240}, frame: true)
    end)
    for {name, size} <- [main: {400, 300}, two: {320, 240}] do
      surface = surface(calls, name)
      wait(fn -> size(name) == size and height(name) == 32 end)
      press(name, surface, 60)
      hears(name, {:state, :maximized})
      wait(fn -> elem(size(name), 0) > 1000 end)
      wait(fn -> windows()[name].chain.size == size(name) end)
      press(name, surface, 60)
      hears(name, {:state, :normal})
      wait(fn -> size(name) == size end)
      hwnd = hwnd(name)
      assert [{_, ^hwnd, "set_minimized", [], :ok}] = for({_, _, "set_minimized", _, _} = call <- traced(fn -> press(name, surface, 100) end), do: call)
      # The program answers, as with a bar of the system.
      press(name, surface, 20)
      hears(name, :close)
      assert hwnd(name) == hwnd
    end
    # The bar goes before the window.
    %{hwnd: hwnd, bar: bar} = windows().two
    ends = for {_, ^hwnd, what, _, _} <- traced(fn -> :ok = Vole.close(:two) end), what in ["destroy", 0x8001], do: what
    assert [0x8001 | [_, _, _, _, _, _ | _] = more] = Enum.reverse(ends)
    assert Enum.uniq(more) == ["destroy"]
    gone(bar)
    bar = windows().main.bar
    :ok = Vole.close()
    gone(bar)
  end

  @tag skip: @window
  test "a press on the bar closes the popups, and frame: takes the bar away and brings it back" do
    calls = traced(fn -> start(min: {200, 150}, max: {900, 700}) end)
    surface = surface(calls, :main)
    {:ok, :menu, []} = Vole.window(:menu, popup: :main, at: {12, 0, 40, 28}, side: :below, size: {220, 90})
    assert windows().menu.bar == nil
    press(:main, surface, 300)
    hears(:menu, :closed)
    least = fn work -> for({_, _, "set_min_size", [_, h], _} <- traced(work), do: h) |> List.last() end
    for {frame, height} <- [{false, 0}, {true, 32}, {false, 0}] do
      assert least.(fn -> assert Vole.set(:main, frame: frame) == {:ok, []} end) == 150 + height
      assert height(:main) == height and size(:main) == {400, 300}
    end
    # A window that opens without it has no process for it.
    {:ok, :two, []} = Vole.window(:two, size: {320, 240}, frame: false)
    assert windows().two.bar == nil and height(:two) == 0
    assert Vole.set(:two, frame: true) == {:ok, []}
    wait(fn -> height(:two) == 32 end)
    assert size(:two) == {320, 240}
  end

  @tag skip: @window || VoleTest.Bus.skip()
  test "the bars of all windows follow the theme of the desktop, and only :main hears of it" do
    folder = Path.join(System.tmp_dir!(), "vole-bar-bus-#{System.pid()}")
    File.mkdir_p!(folder)
    on_exit(fn -> System.put_env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nowhere"); File.rm_rf!(folder) end)
    {address, _} = bus = VoleTest.Bus.start(folder)
    System.put_env("DBUS_SESSION_BUS_ADDRESS", address)
    portal = VoleTest.Bus.portal(address, 2)
    start()
    {:ok, :two, []} = Vole.window(:two, size: {320, 240})
    assert Vole.theme() == :light
    :erlang.trace_pattern({TitleBar, :picture, 1}, true, [:local])
    for name <- [:main, :two], do: :erlang.trace(windows()[name].bar, true, [:call, :set_on_spawn])
    for {number, theme} <- [{1, :dark}, {2, :light}] do
      send(portal, {:set, number})
      hears(:main, {:theme, theme})
      for w <- [400, 320], do: assert_receive({:trace, _, :call, {TitleBar, :picture, [%{theme: ^theme, w: ^w}]}}, 5000)
    end
    refute_received {:vole, :two, {:theme, _}}
    :erlang.trace_pattern({TitleBar, :picture, 1}, false, [:local])
    :ok = Vole.close()
    Process.unlink(portal)
    Process.exit(portal, :kill)
    VoleTest.Bus.stop(bus)
  end

  @tag skip: @window
  test "after a lost card and after a crash each window has a bar that works" do
    calls = traced(fn ->
      start()
      {:ok, :two, []} = Vole.window(:two, size: {320, 240})
    end)
    both = [:main, :two]
    works = fn calls ->
      for name <- both, state <- [:maximized, :normal] do
        press(name, surface(calls, name), 60)
        hears(name, {:state, state})
      end
    end
    bars = for name <- both, do: windows()[name].bar
    Vole.TestSetup.lose()
    :ok = Vole.show([{:rect, 0, 0, 10, 10, fill: "ffffff"}])
    for name <- both, do: hears(name, :new_card)
    assert bars == for(name <- both, do: windows()[name].bar)
    works.(calls)
    old = for name <- both, do: hwnd(name)
    calls = traced(fn ->
      # A bar that is late with its end.
      for bar <- bars, do: :erlang.suspend_process(bar)
      Process.exit(Process.whereis(Vole), :kill)
      Process.sleep(1500)
      for bar <- bars, do: :erlang.resume_process(bar)
      for name <- both, do: hears(name, :new_card)
    end)
    for bar <- bars, do: gone(bar)
    # The old windows close before a new one opens, so their connection ends.
    assert [0x8001, 0x8001, "create_surface" | _] = for({_, _, what, _, _} when what in [0x8001, "create_surface"] <- calls, do: what)
    # Each old window closed after its bar.
    for {hwnd, bar} <- Enum.zip(old, bars) do
      ends = for {pid, ^hwnd, what, _, _} <- calls, (pid == bar and what == "destroy") or what == 0x8001, do: what
      assert [0x8001 | [_, _, _, _, _, _ | _] = more] = Enum.reverse(ends)
      assert Enum.uniq(more) == ["destroy"]
    end
    for name <- both, do: assert(height(name) == 32)
    works.(calls)
  end

  @tag skip: @window
  test "a bar that crashes gets a new one, three in a minute at most, and frame: true starts it again" do
    start(min: {200, 150})
    crash = fn -> bar = windows().main.bar; send(bar, {:options, :wrong}); wait(fn -> windows().main.bar != bar end) end
    log = ExUnit.CaptureLog.capture_log(fn ->
      for state <- [:maximized, :normal, :maximized] do
        calls = traced(crash)
        press(:main, surface(calls, :main), 60)
        hears(:main, {:state, state})
      end
      wait(fn -> windows().main.chain.size == size(:main) and elem(size(:main), 0) > 1000 end)
      {:ok, []} = Vole.set(:main, state: :normal)
      hears(:main, {:state, :normal})
      wait(fn -> size(:main) == {400, 300} end)
      crash.()
    end)
    assert windows().main.bar == nil and log =~ "title bar"
    wait(fn -> height(:main) == 0 end)
    assert size(:main) == {400, 300}
    assert Vole.set(:main, frame: true) == {:ok, []}
    wait(fn -> height(:main) == 32 end)
    assert size(:main) == {400, 300}
  end

  test "the picture: its size, its colors, the button under the pointer, and a title of any letters" do
    start(window: false)
    assert windows().main.bar == nil
    key = %{w: 320, scale: 180, title: "", theme: :light, focus: true, zoomed: false, buttons: [:minimize, :maximize, :close], hot: nil, down: nil}
    look = fn more ->
      {bytes, {480, 48}} = TitleBar.picture(Map.merge(key, more))
      assert byte_size(bytes) == 480 * 48 * 4
      fn x, y -> <<b, g, r, 255>> = binary_part(bytes, (y * 480 + x) * 4, 4); {r, g, b} end
    end
    # A corner, and the middle of each button: the line of minimize, the empty inside of maximize, and the cross.
    points = fn at -> for {x, y} <- [{0, 0}, {330, 24}, {390, 24}, {450, 24}, {470, 2}], do: at.(x, y) end
    {back, line} = {{0xE4, 0xE4, 0xE4}, {0x2B, 0x2B, 0x2B}}
    # The line of minimize has soft edges.
    assert [^back, {soft, _, _}, ^back, ^line, ^back] = points.(look.(%{}))
    assert soft < 0x60
    assert [^back, _, ^back, {255, 255, 255}, {0xC4, 0x2B, 0x1C}] = points.(look.(%{hot: :close}))
    assert [_, _, {0xBC, 0xBC, 0xBC}, _, _] = points.(look.(%{hot: :maximize, down: :maximize, zoomed: true}))
    assert [{0x24, 0x24, 0x24}, _, {0x24, 0x24, 0x24}, {0x8C, 0x8C, 0x8C} | _] = points.(look.(%{theme: :dark, focus: false}))
    # The places in the bar with another color than its own, and never one of the title under a button.
    title = fn text -> at = look.(%{title: text}); for(x <- 0..479, Enum.any?(0..47, &(at.(x, &1) != back)), do: x) |> Enum.split_with(&(&1 < 300)) end
    {none, buttons} = title.("")
    assert none == [] and title.("\n\t") == {[], buttons}
    {short, ^buttons} = title.("Title")
    assert_in_delta (List.first(short) + List.last(short)) / 2, 240, 4
    for text <- [String.duplicate("A long title é ", 50), "שלום 👋🏽 \u202E", "\uFFFF", "a\0b"], do: assert({[_ | _], ^buttons} = title.(text))
    # These two are no spaces, because letters and emoji need them.
    for joiner <- ["\u200C", "\u200D"], do: assert(length(elem(title.("a#{joiner}b"), 0)) == length(elem(title.("ab"), 0)))
  end
end
