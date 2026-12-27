# The options of an open window. The first tests look at the requests that a made-up compositor gets. The others have real windows.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Code.require_file("support/compositor.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

{:module, client, code, _} = defmodule Vole.WindowStateTest.Client do
  # It runs in a second BEAM as the process `Vole`, with the table of `Vole` and one window.
  alias Vole.{Names, Window, Vk.Door}

  def start do
    me = self()
    spawn(fn ->
      Process.register(self(), Vole)
      :ets.new(Vole, [:named_table, :public])
      made = {hwnd, _} = Door.window_open(self(), "one", 0, 0, 480, 360, 5)
      if hwnd != 0, do: Names.open(:main, hwnd)
      send(me, made)
      loop([])
    end)
    receive do made -> made after 15_000 -> :no_answer end
  end
  def change(hwnd, changes, opts, more \\ %{}) do
    me = self()
    Window.change(changes, Map.merge(%{hwnd: hwnd, opts: Map.merge(opts, changes), focused: nil, last: nil, life: Process.whereis(Vole)}, more), &send(me, {:changed, &1}))
    receive do {:changed, answer} -> answer after 5000 -> :no_answer end
  end
  # A second window, or a popup over `parent`.
  def second, do: Door.window_open(Process.whereis(Vole), "two", 0, 0, 480, 360, 5)
  def popup(parent), do: Door.window_child(Process.whereis(Vole), parent, :popup, <<90::little-32, 90::little-32, 0::64, 9::little-32, 9::little-32, 0::32>>)
  def lock(hwnd, on) do
    {keep, _} = Door.hold(56)
    :persistent_term.put(:block, keep)
    Door.mouse_lock(hwnd, if(on, do: keep, else: 0), Process.whereis(Vole))
  end
  # Many changes, and each window closes at another moment of its change, as far as the change can see. Returns how many files more are open.
  def many(hwnd, changes) do
    files = fn -> length(File.ls!("/proc/self/fd")) end
    before = files.()
    me = self()
    for {change, i} <- Enum.with_index(changes) do
      life = spawn(fn -> receive do :end -> :ok end end)
      Window.change(change, %{hwnd: hwnd, opts: change, focused: nil, last: nil, life: life}, &send(me, {:changed, &1}))
      # A sleep takes 1 ms at least, and most of a change is over then.
      until = System.monotonic_time(:microsecond) + i * 5
      Enum.find(Stream.repeatedly(fn -> System.monotonic_time(:microsecond) end), &(&1 > until))
      Process.exit(life, :kill)
      receive do {:changed, nil} -> :ok after 5000 -> raise "no answer" end
    end
    # The door has a copy of a file until its queue is out, and a busy machine can need some seconds for that.
    Enum.find_value(1..750, files.() - before, fn _ -> files.() == before && 0 || (Process.sleep(20); nil) end)
  end
  # A change that waits for `last`.
  def after_last(hwnd, last, changes), do: Window.change(changes, %{hwnd: hwnd, opts: changes, focused: nil, last: last, life: Process.whereis(Vole)}, fn _ -> :ok end)
  def messages do
    send(Vole, {:all, self()})
    receive do {:all, all} -> all after 5000 -> :no_answer end
  end
  defp loop(all) do
    receive do
      {:all, to} -> send(to, {:all, Enum.reverse(all)}); loop([])
      # As `Vole.Route` does.
      {:wayland, _, _, _, _} = message -> Vole.Screens.event(message, nil); loop([message | all])
      {:window, _, :system, event} -> loop([{:window, event} | all])
      {:window, _, m, w, l} = message -> if(m == 0x8005, do: Names.hear(message)); loop([{m, w, l} | all])
      other -> loop([other | all])
    end
  end
end

defmodule Vole.WindowStateTest do
  use ExUnit.Case
  alias Vole.{Window, Vk.Door}
  alias Vole.WindowStateTest.Client
  alias VoleTest.Compositor
  alias VoleTest.Compositor.Peer
  @client {client, code}
  @least [{"wl_compositor", 4}, {"xdg_wm_base", 1}]
  @all [{"wl_compositor", 6}, {"xdg_wm_base", 6}, {"wl_seat", 9}, {"zxdg_decoration_manager_v1", 1}, {"wp_viewporter", 1}, {"wp_fractional_scale_manager_v1", 1}, {"xdg_activation_v1", 1},
        {"wl_output", 4}, {"wl_output", 4}]
  # One value for each option, and the options that do nothing with each compositor.
  @each %{title: "a", at: {1, 2}, size: {300, 200}, min: {1, 1}, max: {900, 900}, state: :fullscreen, screen: "no", on_top: true, frame: true, attention: true, focus: true, cursor: :hand, icon: {1, 1, "rgba"}, clear: true}

  @moduletag skip: :os.type() != {:unix, :linux}

  setup do
    folder = Path.join(System.tmp_dir!(), "vole-state-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)
    %{folder: folder}
  end

  # A window of 480 x 360 pixels at the scale 1.5, when the compositor has scales.
  defp open(folder, globals) do
    server = Compositor.start(Path.join(folder, "w"), globals)
    peer = Peer.start(@client, folder, "w")
    task = Task.async(fn -> :peer.call(peer, Client, :start, [], 15_000) end)
    assert_receive {:request, "xdg_toplevel", "set_title", ["one"]}, 5000
    assert_receive {:request, "wl_surface", "commit", []}
    if {"wp_fractional_scale_manager_v1", 1} in globals, do: Compositor.event(server, "wp_fractional_scale_v1", "preferred_scale", [180])
    configure(server, 0, 0, [], 7)
    assert_receive {:request, "xdg_surface", "ack_configure", [7]}
    {hwnd, _} = Task.await(task)
    assert hwnd > 0
    {server, peer, hwnd}
  end
  defp configure(server, w, h, states, serial) do
    Compositor.event(server, "xdg_toplevel", "configure", [w, h, for(s <- states, into: <<>>, do: <<s::native-32>>)])
    Compositor.event(server, "xdg_surface", "configure", [serial])
  end
  # An object that is not there is 0 in a request.
  # The requests after `change`, up to the answer.
  defp change(peer, hwnd, changes, opts \\ %{}, more \\ %{}) do
    requests()
    assert :peer.call(peer, Client, :change, [hwnd, changes, opts, more]) == nil
    until_now(peer, hwnd)
  end
  defp until_now(peer, hwnd) do
    # Each request before this one is there when it comes.
    :ok = :peer.call(peer, Door, :wayland, [hwnd, :peer.call(peer, Door, :wayland_objects, [hwnd]).toplevel, "set_app_id", ["last"]])
    assert_receive {:request, "xdg_toplevel", "set_app_id", ["last"]} = last
    send(self(), last)
    for {i, name, args} <- requests(), args != ["last"], do: {i, name, args}
  end
  defp requests, do: (receive do {:request, i, name, args} -> [{i, name, args} | requests()] after 0 -> [] end)
  # Reads the messages of the window until this one comes.
  defp message(peer, wanted, tries \\ 100) do
    cond do
      wanted in :peer.call(peer, Client, :messages, []) -> :ok
      tries == 0 -> flunk("no message #{inspect(wanted)}")
      true -> Process.sleep(20); message(peer, wanted, tries - 1)
    end
  end
  defp top(name, args \\ []), do: {"xdg_toplevel", name, args}
  # The bytes of a file from the client.
  defp bytes(file, size) do
    {^size, bytes} = Vole.Pipe.call("pread", [file, :bytes, size + 1, 0], <<0::size(size * 8 + 8)>>)
    Vole.Pipe.close(file)
    binary_part(bytes, 0, size)
  end
  defp shape(serial, n), do: [{"wp_cursor_shape_device_v1", "set_shape", [serial, n]}]

  test "a request for each option", %{folder: folder} do
    {server, peer, hwnd} = open(folder, @all)
    message(peer, {0x8005, 180, 0})
    assert change(peer, hwnd, %{title: "two é", app_id: "org.example.two"}) == [top("set_app_id", ["org.example.two"]), top("set_title", ["two é"])]
    # A title that is too long ends at a whole character, and one with a 0 ends there.
    assert [{_, "set_title", [long]}] = change(peer, hwnd, %{title: "a" <> String.duplicate("é", 3000)})
    assert byte_size(long) == 3999 and String.valid?(long)
    assert change(peer, hwnd, %{title: "a\0b"}) == [top("set_title", ["a"])]
    # The limits are in units of the scale, never more than the program said, and the picture after them brings them. A picture can come between two of the requests,
    # and a smallest size over the old largest one would end the connection there. So for a moment there is no largest size.
    :peer.call(peer, Client, :messages, [])
    assert change(peer, hwnd, %{min: {301, 0}, max: {601, 302}}) == [top("set_max_size", [0, 0]), top("set_min_size", [201, 0]), top("set_max_size", [400, 201])]
    message(peer, {0x000F, 0, 0})
    assert change(peer, hwnd, %{max: {301, 0}}, %{min: {301, 0}}) == [top("set_max_size", [0, 0]), top("set_min_size", [201, 0]), top("set_max_size", [201, 0])]
    assert change(peer, hwnd, %{frame: false}) == [{"zxdg_toplevel_decoration_v1", "set_mode", [1]}]
    assert change(peer, hwnd, %{frame: true}) == [{"zxdg_toplevel_decoration_v1", "set_mode", [2]}]
    # The compositor has a word for the size only in a state of its own.
    assert change(peer, hwnd, %{size: {600, 300}}) == [{"wp_viewport", "set_destination", [400, 200]}]
    assert :peer.call(peer, Door, :window_size, [hwnd]) == {600, 300}
    message(peer, {0x0005, 0, Bitwise.bor(Bitwise.bsl(300, 16), 600)})
    for {state, all} <- [maximized: ["unset_fullscreen", "set_maximized"], normal: ["unset_fullscreen", "unset_maximized"], minimized: ["set_minimized"]] do
      assert change(peer, hwnd, %{state: state}) == Enum.map(all, &top/1)
    end
    assert change(peer, hwnd, %{state: :fullscreen}) == [top("set_fullscreen", [0])]
    assert change(peer, hwnd, %{at: {1, 2}, on_top: true}) == []
    # A size while the window is maximized counts after that.
    configure(server, 1000, 700, [1], 8)
    message(peer, {0x8008, 1, 0})
    assert_receive {:request, "xdg_surface", "ack_configure", [8]}
    assert change(peer, hwnd, %{size: {450, 360}}) == []
    assert :peer.call(peer, Door, :window_size, [hwnd]) == {1500, 1050}
    configure(server, 0, 0, [], 9)
    message(peer, {0x8008, 0, 0})
    assert_receive {:request, "xdg_surface", "ack_configure", [9]}
    assert :peer.call(peer, Door, :window_size, [hwnd]) == {450, 360}
    :peer.stop(peer)
  end

  test "a size that the program set while the window is maximized wins over the old one of the compositor, one time", %{folder: folder} do
    {server, peer, hwnd} = open(folder, @all)
    message(peer, {0x8005, 180, 0})
    # The compositor names a size of 480 x 360 pixels each time that the window is normal again.
    normal = fn serial ->
      configure(server, 320, 240, [], serial)
      assert_receive {:request, "xdg_surface", "ack_configure", [^serial]}
      :peer.call(peer, Door, :window_size, [hwnd])
    end
    for {state, serial} <- [{1, 10}, {2, 20}] do
      configure(server, 1000, 700, [state], serial)
      assert_receive {:request, "xdg_surface", "ack_configure", [^serial]}
      assert change(peer, hwnd, %{size: {450, 360}}) == []
      assert normal.(serial + 1) == {450, 360}
      # After that the compositor has its word again, and also when the program named no size.
      assert normal.(serial + 2) == {480, 360}
      configure(server, 1000, 700, [state], serial + 3)
      assert normal.(serial + 4) == {480, 360}
    end
    :peer.stop(peer)
  end

  test "a screen by its name", %{folder: folder} do
    {server, peer, hwnd} = open(folder, @all)
    # The two outputs of a call, the newest one last, and then the names.
    names = fn ->
      ids = for _ <- 1..2 do
        assert_receive {:request, "wl_registry", "bind", [_, "wl_output", 4, id]}
        id
      end
      for {id, name} <- Enum.zip(ids, ["A-1", "B-2"]), do: Compositor.event(server, {"wl_output", id}, "name", [name])
      ids
    end
    fullscreen = fn changes, opts, work ->
      task = Task.async(fn -> :peer.call(peer, Client, :change, [hwnd, changes, opts]) end)
      work.(names.())
      assert Task.await(task) == nil
      for _ <- 1..2, do: assert_receive({:request, "wl_output", "release", []})
    end
    fullscreen.(%{state: :fullscreen, screen: "B-2"}, %{}, fn [_, b] -> assert_receive {:request, "xdg_toplevel", "set_fullscreen", [^b]} end)
    fullscreen.(%{screen: "A-1"}, %{state: :fullscreen}, fn [a, _] -> assert_receive {:request, "xdg_toplevel", "set_fullscreen", [^a]} end)
    fullscreen.(%{state: :fullscreen}, %{screen: "no"}, fn _ -> assert_receive {:request, "xdg_toplevel", "set_fullscreen", [0]} end)
    # In another state it waits for the next fullscreen.
    assert change(peer, hwnd, %{screen: "A-1"}) == []
    # `missing` looks for the name too.
    for {name, missing} <- [{"B-2", []}, {"no", [:screen]}] do
      task = Task.async(fn -> :peer.call(peer, Window, :missing, [%{screen: name}, %{state: :fullscreen}, hwnd]) end)
      names.()
      assert Task.await(task) == missing
    end
    :peer.stop(peer)
  end

  test "the focus and a mark", %{folder: folder} do
    {server, peer, hwnd} = open(folder, @all)
    Compositor.event(server, "wl_seat", "capabilities", [1])
    assert_receive {:request, "wl_seat", "get_pointer", _}
    Compositor.event(server, "wl_pointer", "enter", [41, :surface, 10.0, 10.0])
    Compositor.event(server, "wl_pointer", "button", [42, 0, 0x110, 1])
    VoleTest.Look.wait(fn -> :peer.call(peer, Door, :wayland_objects, [hwnd]).serial == 42 end)
    for {changes, asked} <- [{%{focus: true}, true}, {%{attention: true}, false}, {%{focus: true, attention: true}, true}] do
      requests()
      assert :peer.call(peer, Client, :change, [hwnd, changes, %{}]) == nil
      assert_receive {:request, "xdg_activation_token_v1", "commit", []}
      Compositor.event(server, "xdg_activation_token_v1", "done", ["secret"])
      assert_receive {:request, "xdg_activation_v1", "destroy", []}
      all = requests()
      assert match?([_], for({_, "set_serial", [42, _]} = r <- all, do: r)) == asked
      assert match?([_], for({_, "set_surface", [_]} = r <- all, do: r)) == asked
      assert [_] = for({"xdg_activation_v1", "activate", ["secret", _]} = r <- all, do: r)
      assert {"xdg_activation_token_v1", "destroy", []} in all
    end
    assert change(peer, hwnd, %{focus: false, attention: false}) == []
    :peer.stop(peer)
  end

  test "the person holds the window by its inside", %{folder: folder} do
    {server, peer, hwnd} = open(folder, @all)
    Compositor.event(server, "wl_seat", "capabilities", [5])
    assert_receive {:request, "wl_seat", "get_pointer", _}
    assert_receive {:request, "wl_seat", "get_touch", _}
    pressed = &VoleTest.Look.wait(fn -> :peer.call(peer, Door, :wayland_objects, [hwnd]).serial == &1 end)
    Compositor.event(server, "wl_pointer", "enter", [41, :surface, 10.0, 10.0])
    Compositor.event(server, "wl_pointer", "button", [42, 0, 0x110, 1])
    pressed.(42)
    assert [{"xdg_toplevel", "move", [seat, 42]}] = change(peer, hwnd, %{grab: :move})
    # `resize_edge` of xdg-shell.xml.
    for {place, edge} <- [top: 1, bottom: 2, left: 4, top_left: 5, bottom_left: 6, right: 8, top_right: 9, bottom_right: 10], do: assert(change(peer, hwnd, %{grab: place}) == [top("resize", [seat, 42, edge])])
    # The number of a finger.
    Compositor.event(server, "wl_touch", "down", [43, 0, :surface, 7, 10, 20])
    pressed.(43)
    assert change(peer, hwnd, %{grab: :move}) == [top("move", [seat, 43])]
    :peer.stop(peer)
  end

  test "what a compositor lacks", %{folder: folder} do
    {_, peer, hwnd} = open(folder, @least)
    assert change(peer, hwnd, %{grab: :move}) == [] and change(peer, hwnd, %{grab: :top}) == []
    missing = &:peer.call(peer, Window, :missing, [&1, &2, hwnd])
    assert missing.(@each, @each) == [:at, :screen, :on_top, :frame, :attention, :focus, :cursor, :icon, :clear]
    # Only the card knows it, and the compositor hears nothing of it.
    assert :peer.call(peer, Window, :missing, [%{clear: true}, %{}, hwnd, :VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR]) == [] and missing.(%{clear: false}, %{}) == []
    # A window with no frame is there already, and nothing is to do.
    assert missing.(%{frame: false, on_top: false, attention: false, state: :normal, screen: "no"}, %{state: :normal}) == []
    # None of them is an error, and the others go on.
    assert change(peer, hwnd, @each) == [top("set_title", ["a"]), top("set_max_size", [0, 0]), top("set_min_size", [1, 1]), top("set_max_size", [900, 900]), {"xdg_surface", "set_window_geometry", [0, 0, 300, 200]}, top("set_fullscreen", [0])]
    assert :peer.call(peer, Door, :window_size, [hwnd]) == {300, 200}
    # A window that is gone, and the popup.
    :ok = :peer.call(peer, Door, :window_post, [hwnd, 0x8001, 0, 0])
    message(peer, {0x0002, 0, 0})
    assert missing.(Map.delete(@each, :clear), @each) == [] and :peer.call(peer, Client, :change, [hwnd, @each, %{}]) == nil
    assert missing.(@each, %{popup: :main}) == Window.options() -- [:at, :size, :cursor]
    :peer.stop(peer)
    File.rm!(Path.join(folder, "w"))
    {_, peer, hwnd} = open(folder, @all -- [{"wl_output", 4}, {"wl_output", 4}])
    assert :peer.call(peer, Window, :missing, [@each, @each, hwnd]) == [:at, :screen, :on_top, :cursor, :icon, :clear]
    :peer.stop(peer)
  end

  @pointers @all ++ [{"wl_shm", 2}, {"wp_cursor_shape_manager_v1", 1}, {"zwp_relative_pointer_manager_v1", 1}, {"zwp_pointer_constraints_v1", 1}]
  @icons "xdg_toplevel_icon_manager_v1"
  # 2 x 3 pixels. The tip is at the last one.
  @picture {2, 3, <<255, 128, 0, 255, 255, 128, 0, 128, 1, 2, 3, 0, 9, 9, 9, 255, 0::64>>, {1, 2}}

  # The seat has a mouse and a keyboard, and the pointer comes over the newest surface.
  defp mouse(server) do
    Compositor.event(server, "wl_seat", "capabilities", [3])
    assert_receive {:request, "wl_seat", "get_keyboard", _}
    Compositor.event(server, "wl_pointer", "enter", [5, :surface, 10, 20])
  end

  test "the pointer over a window: a name, none, a picture, and the lock of the mouse", %{folder: folder} do
    {server, peer, hwnd} = open(folder, @pointers)
    message(peer, {0x8005, 180, 0})
    # The pointer is not over the window yet.
    assert change(peer, hwnd, %{cursor: :text}) == []
    mouse(server)
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [5, 9]}
    assert change(peer, hwnd, %{cursor: :left_up}) == shape(5, 29)
    # A shape that the protocol does not have ends the connection, so the door drops it.
    requests()
    assert :peer.call(peer, Door, :window_post, [hwnd, 0x800B, 35, 0]) == :ok and until_now(peer, hwnd) == []
    assert change(peer, hwnd, %{cursor: :none}) == [{"wl_pointer", "set_cursor", [5, 0, 0, 0]}]
    # The scale is 1.5, so 3 x 3 pixels are 2 x 2 units.
    assert [{"wl_shm", "create_pool", [_, file, 36]}, {"wl_shm_pool", "create_buffer", [buffer, 0, 3, 3, 12, 0]}, {"wl_shm_pool", "destroy", []}, {"wl_compositor", "create_surface", [surface]},
            {"wp_viewporter", "get_viewport", [_, surface]}, {"wp_viewport", "set_destination", [2, 2]}, {"wl_surface", "attach", [buffer, 0, 0]}, {"wl_surface", "damage", [0, 0, 2, 2]},
            {"wl_surface", "commit", []}, {"wp_viewport", "destroy", []}, {"wl_pointer", "set_cursor", [5, surface, 1, 1]}] = change(peer, hwnd, %{cursor: @picture})
    # Blue, green, red and alpha, with the colors times alpha.
    assert bytes(file, 36) == <<0, 128, 255, 255, 0, 64, 128, 128, 0::32, 0::32, 9, 9, 9, 255, 0::32, 0::96>>
    # The compositor is done with it.
    assert Compositor.objects(server, "wl_buffer") == [buffer]
    Compositor.event(server, {"wl_buffer", buffer}, "release")
    assert_receive {:request, "wl_buffer", "destroy", []}
    # The lock hides the pointer, and a new one waits for its end.
    [window] = Compositor.objects(server, "wl_surface") -- [surface]
    Compositor.event(server, "wl_keyboard", "enter", [6, window, ""])
    message(peer, {0x0007, 0, 0})
    for {next, after_lock} <- [{nil, {"wl_pointer", "set_cursor", [5, surface, 1, 1]}}, {:hand, hd(shape(5, 4))}] do
      :ok = :peer.call(peer, Client, :lock, [hwnd, true])
      assert_receive {:request, "zwp_pointer_constraints_v1", "lock_pointer", _}
      Compositor.event(server, "zwp_locked_pointer_v1", "locked")
      assert_receive {:request, "wl_pointer", "set_cursor", [5, 0, _, _]}
      if next, do: assert([{"wl_pointer", "set_cursor", [5, 0, 0, 0]}, {"wl_surface", "destroy", []}] = change(peer, hwnd, %{cursor: next}))
      :ok = :peer.call(peer, Client, :lock, [hwnd, false])
      assert List.last(until_now(peer, hwnd)) == after_lock
    end
    :peer.stop(peer)
  end

  test "each window has a pointer of its own, and a popup too", %{folder: folder} do
    {server, peer, one} = open(folder, @pointers)
    [first] = Compositor.objects(server, "wl_surface")
    task = Task.async(fn -> :peer.call(peer, Client, :second, []) end)
    assert_receive {:request, "xdg_toplevel", "set_title", ["two"]}, 5000
    assert_receive {:request, "wl_surface", "commit", []}
    configure(server, 0, 0, [], 8)
    {two, _} = Task.await(task)
    # The number of the second window is over that of the first one.
    mouse(server)
    second = Enum.max(Compositor.objects(server, "wl_surface"))
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [5, 1]}
    # That of the window without the pointer waits.
    refute Enum.any?(change(peer, one, %{cursor: @picture}), &match?({"wl_pointer", _, _}, &1))
    [picture] = Compositor.objects(server, "wl_surface") -- [first, second]
    assert change(peer, two, %{cursor: :cross}) == shape(5, 8)
    enter = fn serial, surface -> Compositor.events(server, [{"wl_pointer", "leave", [1, second]}, {"wl_pointer", "enter", [serial, surface, 10, 20]}]) end
    enter.(6, first)
    assert_receive {:request, "wl_pointer", "set_cursor", [6, ^picture, 1, 1]}
    enter.(7, second)
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [7, 8]}

    task = Task.async(fn -> :peer.call(peer, Client, :popup, [two]) end)
    assert_receive {:request, "xdg_surface", "get_popup", _}, 5000
    assert_receive {:request, "wl_surface", "commit", []}
    Compositor.events(server, [{"xdg_popup", "configure", [0, 0, 60, 60]}, {"xdg_surface", "configure", [9]}])
    {popup, _} = Task.await(task)
    enter.(8, Enum.max(Compositor.objects(server, "wl_surface")))
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [8, 1]}
    until_now(peer, two)
    assert :peer.call(peer, Client, :change, [popup, %{cursor: :hand}, %{popup: :main}]) == nil
    assert until_now(peer, two) == shape(8, 4)
    # A window that closes takes its picture with it.
    :ok = :peer.call(peer, Door, :window_post, [one, 0x8001, 0, 0])
    until_now(peer, two)
    left = Compositor.objects(server, "wl_surface")
    assert length(left) == 2 and first not in left and picture not in left
    :peer.stop(peer)
  end

  test "the pointer with a compositor that has no shapes, and with one that takes no pictures", %{folder: folder} do
    {server, peer, hwnd} = open(folder, List.keydelete(@pointers, "wp_cursor_shape_manager_v1", 0))
    missing = &:peer.call(peer, Window, :missing, [%{cursor: &1}, %{}, hwnd])
    assert {missing.(:arrow), missing.(:none), missing.(@picture)} == {[:cursor], [], []}
    mouse(server)
    assert change(peer, hwnd, %{cursor: :hand}) == []
    assert {"wl_pointer", "set_cursor", [5, surface, 1, 1]} = List.last(change(peer, hwnd, %{cursor: @picture}))
    # The old one stays.
    assert surface > 0 and change(peer, hwnd, %{cursor: :arrow}) == []
    assert [{"wl_pointer", "set_cursor", [5, 0, 0, 0]}, {"wl_surface", "destroy", []}] = change(peer, hwnd, %{cursor: :none})
    :peer.stop(peer)
    File.rm!(Path.join(folder, "w"))
    {server, peer, hwnd} = open(folder, List.keydelete(@pointers, "wl_shm", 0))
    mouse(server)
    assert :peer.call(peer, Window, :missing, [%{cursor: @picture}, %{}, hwnd]) == [:cursor]
    assert change(peer, hwnd, %{cursor: @picture}) == [] and change(peer, hwnd, %{cursor: :no}) == shape(5, 15)
    :peer.stop(peer)
  end

  test "the icon of a window", %{folder: folder} do
    {_, peer, hwnd} = open(folder, [{@icons, 1} | @pointers])
    message(peer, {0x8005, 180, 0})
    :peer.call(peer, Client, :messages, [])
    big = :binary.copy(<<8, 7, 6, 255>>, 256 * 256)
    wide = {3, 1, <<1, 2, 3, 255, 4, 5, 6, 255, 255, 0, 255, 51>>}
    # Each buffer is square, and lives longer than the icon.
    assert [{"wl_registry", "bind", _}, {@icons, "create_icon", [icon]},
            {"wl_shm", "create_pool", [_, one, 262_144]}, {"wl_shm_pool", "create_buffer", [a, 0, 256, 256, 1024, 0]}, {"wl_shm_pool", "destroy", []}, {"xdg_toplevel_icon_v1", "add_buffer", [a, 1]},
            {"wl_shm", "create_pool", [_, two, 36]}, {"wl_shm_pool", "create_buffer", [b, 0, 3, 3, 12, 0]}, {"wl_shm_pool", "destroy", []}, {"xdg_toplevel_icon_v1", "add_buffer", [b, 1]},
            {@icons, "set_icon", [window, icon]}, {"xdg_toplevel_icon_v1", "destroy", []}, {"wl_buffer", "destroy", []}, {"wl_buffer", "destroy", []},
            {@icons, "destroy", []}] = change(peer, hwnd, %{icon: [{256, 256, big}, wide]})
    assert bytes(one, 262_144) == :binary.copy(<<6, 7, 8, 255>>, 256 * 256)
    # The picture is in the middle.
    assert bytes(two, 36) == <<0::96, 3, 2, 1, 255, 6, 5, 4, 255, 51, 0, 51, 51, 0::96>>
    # It counts with the next picture.
    message(peer, {0x000F, 0, 0})
    assert [_, {_, "create_icon", _}, {_, _, [_, file, 16]} | _] = change(peer, hwnd, %{icon: {1, 2, "rgbaRGBA"}})
    assert bytes(file, 16) == <<37, 39, 43, 97, 0::32, 17, 18, 21, 65, 0::32>>
    assert [_, {@icons, "set_icon", [^window, 0]}, {_, "destroy", []}] = change(peer, hwnd, %{icon: nil})
    :peer.stop(peer)
    # Without the manager, and without memory for pictures.
    for lost <- [@icons, "wl_shm"] do
      File.rm!(Path.join(folder, "w"))
      {_, peer, hwnd} = open(folder, List.keydelete([{@icons, 1} | @pointers], lost, 0))
      missing = &:peer.call(peer, Window, :missing, [%{icon: &1}, %{}, hwnd])
      assert missing.({1, 1, "rgba"}) == [:icon] and missing.(nil) == []
      refute Enum.any?(change(peer, hwnd, %{icon: {1, 1, "rgba"}}), &match?({_, "set_icon", _}, &1))
      :peer.stop(peer)
    end
  end

  test "a cursor and an icon with no file for their picture raise, the old ones stay, and the other options count", %{folder: folder} do
    {server, peer, hwnd} = open(folder, [{@icons, 1} | @pointers])
    mouse(server)
    both = %{cursor: @picture, icon: {1, 1, "rgba"}}
    # It loads the code too, which needs files.
    change(peer, hwnd, Map.put(both, :title, "a"))
    :peer.call(peer, RuntimeError, :exception, ["a"])
    # RLIMIT_NOFILE. No new file opens then.
    {0, <<_::64, most::binary>> = limit} = :peer.call(peer, Vole.Pipe, :call, ["getrlimit", [7, :bytes], <<0::128>>])
    set = &:peer.call(peer, Vole.Pipe, :call, ["setrlimit", [7, :bytes], &1])
    {0, _} = set.(<<0::64, most::binary>>)
    for {key, v} <- both do
      requests()
      assert {:error, :error, %RuntimeError{message: "the system gave no memory or no file for a picture"}, _} = :peer.call(peer, Client, :change, [hwnd, %{key => v, title: "new"}, %{}])
      all = until_now(peer, hwnd)
      assert top("set_title", ["new"]) in all and not Enum.any?(all, fn {_, name, _} -> name in ["set_cursor", "set_icon"] end)
    end
    {0, _} = set.(limit)
    assert for(i <- [@icons, "xdg_toplevel_icon_v1"], do: Compositor.objects(server, i)) == [[], []]
    assert Enum.any?(change(peer, hwnd, both), &match?({_, "set_icon", _}, &1))
    :peer.stop(peer)
  end

  test "after 200 changes that end at any moment there is no object and no open file more", %{folder: folder} do
    {server, peer, hwnd} = open(folder, [{@icons, 1} | @pointers])
    mouse(server)
    assert :peer.call(peer, Client, :many, [hwnd, List.duplicate(%{cursor: @picture, icon: {1, 2, "rgbaRGBA"}}, 200)], 60_000) == 0
    files = for {"wl_shm", _, [_, file, _]} <- until_now(peer, hwnd), do: Vole.Pipe.close(file)
    # Some of them ended before their first request.
    assert length(files) in 20..400
    # Those of the icons ended with their icon.
    buffers = Compositor.objects(server, "wl_buffer")
    for buffer <- buffers, do: Compositor.event(server, {"wl_buffer", buffer}, "release")
    for _ <- buffers, do: assert_receive({:request, "wl_buffer", "destroy", []})
    assert for(i <- ["wl_shm_pool", "wl_buffer", @icons, "xdg_toplevel_icon_v1"], do: Compositor.objects(server, i)) == [[], [], [], []]
    # The window and one cursor.
    assert length(Compositor.objects(server, "wl_surface")) == 2 and length(Compositor.objects(server, "wp_viewport")) == 1
    :peer.stop(peer)
  end

  # What the compositor says about a screen, with the mode of now between two others.
  defp screen(server, output, version, name, {w, h, rate}, turn, scale) do
    all = [{"geometry", [5, 6, 600, 340, 0, "maker", "model", turn]}, {"mode", [1, w, h, rate]}, {"mode", [2, 640, 480, 60_000]}] ++
      if(version > 1, do: [{"scale", [scale]}], else: []) ++ if(version > 3, do: [{"name", [name]}, {"description", ["a screen"]}], else: []) ++ if(version > 1, do: [{"done", []}], else: [])
    for {what, args} <- all, do: Compositor.event(server, {"wl_output", output}, what, args)
  end
  defp bound(version) do
    assert_receive {:request, "wl_registry", "bind", [_, "wl_output", ^version, output]}
    output
  end
  defp screens(peer), do: :peer.call(peer, Vole.Screens, :screens, [])
  # How often the listeners of `:main` heard about the screens, when all of it had time to come.
  defp told(peer) do
    Process.sleep(300)
    Enum.count(:peer.call(peer, Client, :messages, []), &(&1 == {:window, :screens}))
  end

  test "the screens, and one event for each change", %{folder: folder} do
    {server, peer, _} = open(folder, @all)
    {:ok, _} = :peer.call(peer, GenServer, :start, [Vole.Screens, Vole, [name: Vole.Screens]])
    # The two come in the order of their numbers.
    [a, b] = for _ <- 1..2, do: bound(4)
    task = Task.async(fn -> screens(peer) end)
    screen(server, a, 4, "A-1", {3840, 2160, 59_997}, 0, 2)
    # The answer waits until the compositor said all of both.
    assert Task.yield(task, 200) == nil
    # Turned by 90 degrees, with no rate.
    screen(server, b, 4, "B-2", {1920, 1080, 0}, 1, 1)
    one = %{name: "A-1", at: nil, size: {3840, 2160}, work: nil, scale: 2.0, hz: 59.997, main: nil}
    two = %{name: "B-2", at: nil, size: {1080, 1920}, work: nil, scale: 1.0, hz: nil, main: nil}
    assert Task.await(task) == [one, two]
    assert told(peer) == 0
    # A change of both in one moment. Each one counts when the compositor said all of it.
    for output <- [a, b], do: Compositor.event(server, {"wl_output", output}, "scale", [3])
    assert told(peer) == 0 and screens(peer) == [one, two]
    for output <- [a, b], do: Compositor.event(server, {"wl_output", output}, "done")
    assert told(peer) == 1
    {one, two} = {%{one | scale: 3.0}, %{two | scale: 3.0}}
    assert screens(peer) == [one, two]
    # The same words again are no change.
    screen(server, b, 4, "B-2", {1920, 1080, 0}, 1, 3)
    assert told(peer) == 0
    # A screen comes, and one goes. The registry has the number of each.
    Compositor.event(server, "wl_registry", "global", [90, "wl_output", 4])
    screen(server, bound(4), 4, "C-3", {800, 600, 75_000}, 6, 1)
    assert told(peer) == 1
    three = %{name: "C-3", at: nil, size: {800, 600}, work: nil, scale: 1.0, hz: 75.0, main: nil}
    assert screens(peer) == [one, two, three]
    Compositor.event(server, "wl_registry", "global_remove", [Enum.find_index(@all, &(&1 == {"wl_output", 4})) + 1])
    assert_receive {:request, "wl_output", "release", []}
    assert told(peer) == 1
    assert screens(peer) == [two, three]
    # Another global is no change.
    Compositor.event(server, "wl_registry", "global", [91, "wl_data_device_manager", 3])
    assert told(peer) == 0
    # The compositor is gone, or there is no window.
    :peer.call(peer, Vole.Screens, :window, [nil])
    assert screens(peer) == []
    :peer.stop(peer)
  end

  test "the screens of an old compositor", %{folder: folder} do
    {server, peer, _} = open(folder, @least ++ [{"wl_output", 1}, {"wl_output", 2}])
    {:ok, _} = :peer.call(peer, GenServer, :start, [Vole.Screens, Vole, [name: Vole.Screens]])
    screen(server, one = bound(1), 1, nil, {1024, 768, 60_000}, 0, nil)
    screen(server, bound(2), 2, nil, {1280, 720, 60_000}, 3, 2)
    old = %{name: nil, at: nil, size: {1024, 768}, work: nil, scale: nil, hz: 60.0, main: nil}
    assert screens(peer) == [old, %{old | size: {720, 1280}, scale: 2.0}]
    assert told(peer) == 0
    # Version 1 has no word for the end of a change.
    screen(server, one, 1, nil, {768, 1024, 60_000}, 1, nil)
    screen(server, one, 1, nil, {800, 600, 60_000}, 0, nil)
    assert told(peer) == 1
    assert [%{size: {800, 600}}, _] = screens(peer)
    :peer.stop(peer)
  end

  test "a change waits for the one before it, so the last one wins", %{folder: folder} do
    {_, peer, hwnd} = open(folder, @least)
    slow = :peer.call(peer, :erlang, :spawn, [:timer, :sleep, [300]])
    :peer.call(peer, Client, :after_last, [hwnd, slow, %{title: "later"}])
    refute_receive {:request, "xdg_toplevel", "set_title", ["later"]}, 100
    assert_receive {:request, "xdg_toplevel", "set_title", ["later"]}, 2000
    :peer.stop(peer)
  end
end

defmodule Vole.WindowStateBytesTest do
  # The bytes and the order of the calls for Windows. The bytes are made by hand from the pages of Microsoft.
  use ExUnit.Case, async: true
  alias Vole.Window.Windows

  # WINDOWPLACEMENT: length, flags, showCmd, ptMinPosition, ptMaxPosition, rcNormalPosition. A window at -1900, 50 of 416 x 339 that is maximized.
  @placement <<44, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 7, 0, 0, 0, 9, 0, 0, 0, 0x94, 0xF8, 0xFF, 0xFF, 50, 0, 0, 0, 0x34, 0xFA, 0xFF, 0xFF, 0x85, 1, 0, 0>>

  test "WINDOWPLACEMENT is read and written" do
    assert Windows.normal(@placement) == {-1900, 50, -1484, 389}
    # The length and the two points stay. The flags go.
    assert Windows.placed(@placement, 4, {-2, 1, 256, 3}) ==
             <<44, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 7, 0, 0, 0, 9, 0, 0, 0, 0xFE, 0xFF, 0xFF, 0xFF, 1, 0, 0, 0, 0, 1, 0, 0, 3, 0, 0, 0>>
    # A taskbar on the left with 60 pixels and one at the top with 40, on a monitor that begins at 1920, 0.
    assert Windows.workspace({2000, 100, 2400, 400}, {1920, 0, 3840, 1080}, {1980, 40, 3840, 1080}) == {1940, 60, 2340, 360}
  end

  test "DEVMODEW, FLASHWINFO, a title and two limits" do
    # dmSize is at 68 of 220 bytes, dmPosition at 76, dmPelsWidth and dmPelsHeight at 172.
    assert <<0::544, 220, 0, 0::1200>> = Windows.mode()
    assert byte_size(Windows.mode()) == 220
    answer = fn size -> <<1::608, 0x80, 0xF8, 0xFF, 0xFF, 16, 0, 0, 0, 1::704, size::binary, 1::320>> end
    assert byte_size(answer.(<<0::64>>)) == 220
    assert Windows.mode(answer.(<<0x80, 7, 0, 0, 0x38, 4, 0, 0>>)) == {-1920, 16, 0, 1096}
    assert Windows.mode(answer.(<<0::64>>)) == nil
    # dmDisplayFrequency is at 184.
    for {rate, hz} <- [{<<144, 0, 0, 0>>, 144.0}, {<<1, 0, 0, 0>>, nil}, {<<0::32>>, nil}], do: assert(Windows.hertz(<<1::1472, rate::binary, 1::256>>) == hz)
    # cbSize, 4 bytes of nothing, hwnd, dwFlags, uCount, dwTimeout, 4 bytes of nothing.
    assert Windows.flash(0x102, true) == <<32, 0::56, 2, 1, 0::48, 15, 0::56, 0::64>>
    assert Windows.flash(0x102, false) == <<32, 0::56, 2, 1, 0::48, 0::64, 0::64>>
    # dwFlags, fEnable, hRgnBlur, fTransitionOnMaximized, 4 bytes of nothing.
    assert Windows.behind(true, 0x102) == <<3, 0::24, 1, 0::24, 2, 1, 0::48, 0::64>> and Windows.behind(false, 0x102) == <<3, 0::56, 2, 1, 0::48, 0::64>>
    assert Windows.wide("aé") == <<?a, 0, 0xE9, 0, 0, 0>>
    assert Windows.pair({3, 2}) == 0x2_0000_0003 and Windows.pair(nil) == 0
  end

  test "the bytes of a cursor and of an icon" do
    # The tip, BITMAPINFOHEADER with twice the height, the last row first in blue, green, red and alpha, and a 1 in the mask for the empty pixel.
    assert Windows.resource({2, 2, <<1, 2, 3, 255, 4, 5, 6, 0, 7, 8, 9, 128, 10, 11, 12, 255>>}, {1, 258}) ==
             <<1, 0, 2, 1, 40, 0, 0, 0, 2, 0, 0, 0, 4, 0, 0, 0, 1, 0, 32, 0, 0::192, 9, 8, 7, 128, 12, 11, 10, 255, 3, 2, 1, 255, 0::32, 0::32, 0x40, 0, 0, 0>>
    # In the middle of a square.
    assert Windows.resource({1, 3, "rgbaRGBA1234"}, nil) ==
             <<40, 0, 0, 0, 3, 0, 0, 0, 6, 0, 0, 0, 1, 0, 32, 0, 0::192, 0::32, "3214", 0::64, "BGRA", 0::64, "bgra", 0::32, 0xA0, 0, 0, 0, 0xA0, 0, 0, 0, 0xA0, 0, 0, 0>>
    # A row of the mask has whole 32 bits.
    for {w, row} <- [{1, 4}, {32, 4}, {33, 8}, {256, 32}], do: assert(byte_size(Windows.resource({w, 1, :binary.copy("rgba", w)}, {0, 0})) == 44 + w * 4 + row)
    [a, b, c] = for {w, h} <- [{32, 32}, {8, 16}, {48, 48}], do: {w, h, ""}
    assert for(width <- [10, 16, 17, 40, 64], do: Windows.best([a, b, c], width)) == [b, b, a, c, c]
  end

  test "DISPLAY_DEVICEW, and a screen from all answers" do
    # cb of 840 bytes, 32 characters of DeviceName, 128 of DeviceString, StateFlags at 324, DeviceID and DeviceKey.
    assert <<0x48, 3, 0::6704>> = Windows.device()
    name = <<?\\, 0, ?\\, 0, ?., 0, ?\\, 0, ?D, 0, ?I, 0, ?S, 0, ?P, 0, ?L, 0, ?A, 0, ?Y, 0, ?2, 0>>
    # What comes after the end of the name is false.
    answer = fn flags -> <<0x48, 3, 0, 0, name::binary, 0, 0, 0, 0xD8, 1::288, 1::2048, flags, 0, 0, 8, 1::4096>> end
    assert byte_size(answer.(1)) == 840
    assert Windows.device(answer.(1)) == {"\\\\.\\DISPLAY2", false} and Windows.device(answer.(5)) == {"\\\\.\\DISPLAY2", true}
    # Off, and one that mirrors another one.
    for flags <- [0, 4, 9], do: assert(Windows.device(answer.(flags)) == nil)
    # Left of the main screen, with a taskbar of 60 pixels at the bottom and a scale of 150 %.
    assert Windows.screen({"a", false}, {-2560, 40, 0, 1480}, {-2560, 40, 0, 1420}, 144.0, 144) ==
             %{name: "a", at: {-2560, 40}, size: {2560, 1440}, work: {-2560, 40, 2560, 1380}, scale: 1.5, hz: 144.0, main: false}
  end

  test "the theme from the value of Windows" do
    assert Windows.theme(0, <<0, 0, 0, 0>>) == :dark and Windows.theme(0, <<1, 0, 0, 0>>) == :light
    # ERROR_FILE_NOT_FOUND
    assert Windows.theme(2, <<0, 0, 0, 0>>) == :light
  end

  test "the size with the frame, and the place and the style of a maximized window" do
    # The frame of Windows 11 at 96 DPI.
    assert Windows.grown({400, 300}, {-8, -31, 8, 8}) == {416, 339}
    assert Windows.around({1920, 0, 3840, 1032}, {-8, -31, 8, 8}) == {1912, -8, 3848, 1040}
    # WS_VISIBLE and WS_OVERLAPPEDWINDOW, with WS_MAXIMIZE and without it.
    assert Windows.zoomed(0x10CF0000, true) == 0x11CF0000 and Windows.zoomed(0x11CF0000, true) == 0x11CF0000
    assert Windows.zoomed(0x11CF0000, false) == 0x10CF0000 and Windows.zoomed(0x10CF0000, false) == 0x10CF0000
  end

  test "a call is an address, a count and a place, then its arguments, then its bytes" do
    # As `SetWindowPos` in names_test.exs and `user32` in screen.ex.
    assert Windows.layout(0x1234, [5, -1, 7], "") == {<<0x34, 0x12, 0::48, 3, 0::56>>, <<5, 0::56, -1::64, 7, 0::56>>, ""}
    assert Windows.layout(1, [5, {:at, 0}], "ab") == {<<1, 0::56, 2, 0::56>>, <<5, 0::56, 0::64, "ab">>, <<8, 0, 0, 0, 16, 0, 0, 0>>}
    assert {_, _, <<0, 0, 0, 0, 34, 0, 0, 0, 8, 0, 0, 0, 32, 0, 0, 0>>} = Windows.layout(1, [{:at, 2}, {:at, 0}, 0, 0], "abcd")
  end

  test "the order of the calls for each change of state" do
    steps = &Windows.steps(&1, &2, Map.merge(%{full: false, covers: true, front: false, shown: :normal, tops: []}, &3))
    # The limits come before the size, and the state is last.
    assert steps.(%{state: :maximized, size: {5, 6}, at: {1, 2}, min: {1, 1}, frame: false, title: "a", on_top: true}, %{}, %{}) ==
             [title: "a", on_top: true, frame: false] ++ [:limits, {:at, {1, 2}}, {:size, {5, 6}}, :no_limits, :maximized, :limits]
    # A state that is there already is no call.
    for shown <- [:normal, :maximized, :minimized], do: assert(steps.(%{state: shown}, %{}, %{shown: shown}) == [])
    for shown <- [:maximized, :minimized], do: assert(steps.(%{state: :normal}, %{}, %{shown: shown}) == [:normal])
    assert steps.(%{state: :maximized}, %{}, %{shown: :minimized}) == [:normal, :no_limits, :maximized, :limits]
    assert steps.(%{state: :minimized}, %{}, %{}) == [minimize: false] and steps.(%{state: :minimized}, %{}, %{front: true, full: true}) == [minimize: true]
    # Into fullscreen, one time, and another screen while it is there.
    assert steps.(%{state: :fullscreen}, %{}, %{shown: :maximized}) == [:keep, :no_limits, {:frame, false}, :cover]
    for changes <- [%{state: :fullscreen}, %{screen: "a"}], do: assert(steps.(changes, %{state: :fullscreen}, %{full: true}) == [:cover])
    assert steps.(%{screen: "a"}, %{state: :normal}, %{}) == []
    # In fullscreen the frame and the limits wait for the way back, and the limits are last there.
    assert steps.(%{frame: true, max: {9, 9}, size: {5, 6}}, %{state: :fullscreen}, %{full: true}) == [size: {5, 6}]
    assert steps.(%{state: :maximized}, %{}, %{full: true}) == [{:frame, true}, :maximized, :limits]
    assert steps.(%{state: :normal}, %{frame: false}, %{full: true, shown: :minimized}) == [{:frame, false}, :normal, :limits]
    # The person ended fullscreen, so the window gets its frame and its limits back first, also when the program changes nothing.
    left = [{:frame, true}, :forget, :limits]
    for shown <- [:normal, :maximized] do
      now = %{full: true, covers: false, shown: shown}
      assert steps.(%{}, %{}, now) == left
      assert steps.(%{frame: false, size: {5, 6}}, %{frame: false}, now) == [{:frame, false}, :forget, :limits, {:frame, false}, {:size, {5, 6}}]
      assert steps.(%{state: :fullscreen}, %{}, now) == left ++ [:keep, :no_limits, {:frame, false}, :cover]
    end
    # A minimized one is still in fullscreen, and one that covers its monitor too.
    for now <- [%{full: true, covers: false, shown: :minimized}, %{full: true}, %{covers: false}], do: assert(steps.(%{}, %{}, now) == [])
    # The windows of its family that Windows took down with it.
    assert steps.(%{title: "a", on_top: false, size: {5, 6}}, %{}, %{tops: [7, 8]}) == [title: "a", on_top: false, top: 7, top: 8, size: {5, 6}]
    # A mark is only for a window that is not in front.
    assert steps.(%{attention: true, focus: true}, %{}, %{}) == [{:attention, true}, :focus]
    assert steps.(%{attention: true, focus: false}, %{}, %{front: true}) == [attention: false]
    assert steps.(%{grab: :top_left}, %{}, %{shown: :maximized}) == [grab: :top_left]
    # Each option of a window has a step.
    each = %{title: "a", at: {1, 2}, size: {3, 2}, min: {1, 1}, max: {9, 9}, state: :fullscreen, on_top: true, frame: true, attention: true, focus: true, cursor: :none, icon: nil, clear: true}
    for {key, v} <- each, do: assert(steps.(%{key => v}, %{}, %{}) != [])
    assert Vole.Window.options() -- Map.keys(each) == [:screen]
    # Windows can refuse a picture, and all others are done by then.
    assert Enum.take(steps.(Map.delete(each, :focus), %{}, %{}), -3) == [attention: true, cursor: :none, icon: nil]
  end
end

defmodule Vole.WindowStateWindowTest do
  # The same with the real `Vole` and real windows. No window takes the focus.
  use ExUnit.Case
  import Bitwise
  import VoleTest.Look
  alias Vole.Vk.Door
  @skip !System.get_env("VOLE_SCREEN") || Vole.TestSetup.skip()
  @moduletag skip: @skip
  @windows match?({:win32, _}, :os.type())

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    :ok
  end

  defp start(opts \\ []) do
    {:ok, vole} = Vole.open(Keyword.merge([supervisor: Demo, size: {400, 300}, layer: System.get_env("VOLE_LAYER") == "1"] ++ place(0), opts))
    assert_receive {:vole, {:size, _, _}}, 5000
    vole
  end
  defp open(name, opts \\ []) do
    {:ok, ^name, missing} = Vole.window(name, Keyword.merge([size: {320, 240}] ++ place(3), opts))
    assert_receive {:vole, ^name, {:size, _, _}}, 5000
    missing
  end
  # The place of the window number `n`.
  defp place(n) do
    [x, y | _] = System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)
    [at: {x + 80 + 40 * n, y + 80 + 30 * n}, focus: false]
  end
  defp windows, do: :sys.get_state(Vole).windows
  defp hwnd(name), do: windows()[name].hwnd
  defp size(name), do: if(@windows, do: wide(rect(hwnd(name), "GetClientRect")), else: Door.window_size(hwnd(name)))
  defp event(:main, event), do: {:vole, event}
  defp event(name, event), do: {:vole, name, event}
  # The title bar that Vole draws when the compositor draws none.
  defp bar(name), do: Door.wayland_objects(hwnd(name)).bar
  defp hears(name, event), do: (event = event(name, event); assert_receive(^event, 5000))
  # All events up to now.
  defp events, do: (receive do m when elem(m, 0) == :vole -> [m | events()] after 0 -> [] end)
  # The frames follow the size of the window.
  defp frames(name, size), do: wait(fn -> size(name) == size and windows()[name].chain.size == size end)

  test "the states of :main and of a second window, and each listener hears those of its window" do
    start()
    open(:two)
    for name <- [:main, :two] do
      {:ok, []} = Vole.set(name, size: {360, 270})
      frames(name, {360, 270})
      events()
      for state <- [:maximized, :fullscreen, :maximized, :normal, :fullscreen, :normal] do
        assert Vole.set(name, state: state) == {:ok, []}
        hears(name, {:state, state})
        # Weston does not answer a request for another state that comes before the first frame of the last one, so this waits for the frame.
        if state == :normal, do: frames(name, {360, 270}), else: wait(fn -> elem(size(name), 0) > 1000 and windows()[name].chain.size == size(name) end)
        Process.sleep(100)
        assert windows()[name].opts.state == state
        # One time, and nothing for the other window.
        assert for(e <- events(), not match?({:size, _, _}, elem(e, tuple_size(e) - 1)) or e != event(name, elem(e, tuple_size(e) - 1)), do: e) == []
      end
    end
  end

  test "after a lost card and after a crash each window has its title, size, limits and state, and no mark" do
    vole = start()
    open(:two)
    limits = [min: {200, 150}, max: {900, 700}, cursor: {2, 1, "rgbaRGBA", {1, 0}}, icon: {1, 1, "rgba"}]
    # On Windows `focus: true` takes the focus from the person.
    orders = [attention: true] ++ if(@windows, do: [], else: [focus: true])
    {:ok, _} = Vole.set(:main, [title: "first", size: {500, 350}] ++ limits ++ orders)
    {:ok, _} = Vole.set(:two, [title: "second", size: {330, 250}] ++ limits ++ orders)
    frames(:main, {500, 350})
    frames(:two, {330, 250})
    {:ok, []} = Vole.set(:main, state: :maximized)
    # On Linux the person does it here.
    if @windows, do: Vole.set(:two, state: :fullscreen), else: Door.wayland(hwnd(:two), Door.wayland_objects(hwnd(:two)).toplevel, "set_fullscreen", [nil])
    hears(:main, {:state, :maximized})
    hears(:two, {:state, :fullscreen})
    back = fn ->
      for name <- [:main, :two], do: hears(name, :new_card)
      for {name, title, size, state} <- [{:main, "first", {500, 350}, :maximized}, {:two, "second", {330, 250}, :fullscreen}] do
        opts = windows()[name].opts
        assert %{title: ^title, size: ^size, state: ^state, min: {200, 150}, max: {900, 700}, focus: false, cursor: {2, 1, "rgbaRGBA", {1, 0}}, icon: {1, 1, "rgba"}} = opts
        refute is_map_key(opts, :attention)
        large = fn -> elem(size(name), 0) > 1000 and windows()[name].chain.size == size(name) end
        try do wait(large) rescue _ -> flunk("#{name} is not #{state}: #{inspect({size(name), Map.take(windows()[name], [:state, :chain, :held])}, limit: 40)}") end
      end
    end
    old = {hwnd(:main), hwnd(:two)}
    Vole.TestSetup.lose()
    :ok = Vole.show([{:rect, 0, 0, 10, 10, fill: "ffffff"}])
    back.()
    assert {hwnd(:main), hwnd(:two)} == old
    events()
    icons = if @windows, do: Enum.flat_map(old |> Tuple.to_list(), &icons/1), else: []
    for icon <- icons, do: assert({1, _, {1, 1}, _} = image(icon))
    requests = traced(fn ->
      Process.exit(vole, :kill)
      back.()
      hears(:main, {:state, :maximized})
      hears(:two, {:state, :fullscreen})
    end)
    for {name, last} <- [main: "set_maximized", two: "set_fullscreen"], not @windows do
      all = for {hwnd, request, args} <- requests, hwnd == hwnd(name), do: {request, args}
      assert {"set_min_size", [200, 150 + bar(name)]} in all and {"set_max_size", [900, 700 + bar(name)]} in all and List.keymember?(all, last, 0)
      refute List.keymember?(all, "get_activation_token", 0)
    end
    if @windows do
      assert {title(hwnd(:main)), title(hwnd(:two))} == {"first", "second"}
      # In fullscreen a window has no limits.
      assert limits(hwnd(:main)) == {{200, 150}, {900, 700}}
      for name <- [:main, :two], icon <- icons(hwnd(name)), do: assert({1, _, {1, 1}, _} = image(icon))
      # Those of the windows from before the crash.
      for icon <- icons, do: wait(fn -> image(icon) == nil end)
    end
    for {name, size} <- [main: {500, 350}, two: {330, 250}] do
      {:ok, []} = Vole.set(name, state: :normal)
      hears(name, {:state, :normal})
      frames(name, size)
      if @windows, do: assert(limits(hwnd(name)) == {{200, 150}, {900, 700}})
    end
  end

  # The images of a window that is wider than 600 pixels do not fit into the memory of the card during `work`.
  defp small_card(work) do
    code = File.read!(Path.join(__DIR__, "../lib/vole/screen.ex"))
    small = String.replace(code, "swapchain = ok(Vk.vkCreateSwapchainKHR(", "w <= 600 || raise \"Vulkan says VK_ERROR_OUT_OF_DEVICE_MEMORY\"\n      swapchain = ok(Vk.vkCreateSwapchainKHR(")
    assert small != code
    ExUnit.CaptureIO.capture_io(:stderr, fn -> Code.compile_string(small) end)
    try do
      ExUnit.CaptureLog.capture_log(work)
    after
      :code.purge(Vole.Screen)
      {:module, _} = :code.load_file(Vole.Screen)
    end
  end

  test "a size that the card cannot make keeps the window, and a smaller one draws again" do
    vole = start()
    open(:two)
    log = small_card(fn ->
      for name <- [:main, :two] do
        assert Vole.set(name, size: {700, 500}) == {:ok, []}
        hears(name, {:size, 700, 500})
        assert windows()[name].chain == nil and Vole.read(window: name) == nil
        :ok = Vole.show([{:rect, 0, 0, 700, 500, fill: "ffffff"}], window: name)
        assert Vole.set(name, size: {360, 270}) == {:ok, []}
        frames(name, {360, 270})
        assert {360, 270, <<255, 255, 255, _::binary>>} = Vole.read(window: name)
      end
      assert Vole.set(:two, size: {700, 500}) == {:ok, []}
      hears(:two, {:size, 700, 500})
      # After a lost card it does not hold up the other window.
      :ok = Vole.show([{:rect, 0, 0, 700, 500, fill: "ffffff"}], window: :two)
      Vole.TestSetup.lose()
      :ok = Vole.show([{:rect, 0, 0, 700, 500, fill: "00ff00"}])
      for name <- [:main, :two], do: (new = event(name, :new_card); assert_receive(^new, 15_000))
      assert {360, 270, <<0, 255, 0, _::binary>>} = Vole.read()
      assert windows()[:two].chain == nil
      assert Vole.set(:two, size: {360, 270}) == {:ok, []}
      frames(:two, {360, 270})
      assert {360, 270, <<255, 255, 255, _::binary>>} = Vole.read(window: :two)
    end)
    assert log =~ "VK_ERROR_OUT_OF_DEVICE_MEMORY"
    assert GenServer.whereis(Vole) == vole
  end

  test "after a crash, :main opens as at the start when it cannot open with its last options" do
    vole = start(title: "start")
    open(:two)
    small_card(fn ->
      {:ok, []} = Vole.set(:main, title: "large", size: {700, 500})
      hears(:main, {:size, 700, 500})
      Process.exit(vole, :kill)
      for name <- [:main, :two], do: hears(name, :new_card)
      frames(:main, {400, 300})
      frames(:two, {320, 240})
      assert %{title: "start", size: {400, 300}} = windows().main.opts
      # The first try left no message and no second timer.
      assert {:messages, all} = Process.info(Process.whereis(Vole), :messages)
      assert Enum.count(all, &(&1 == :look_again)) <= 1
    end)
    {:ok, []} = Vole.set(:main, size: {360, 270})
    frames(:main, {360, 270})
  end

  test "a wrong value, the window of another process, limits that do not fit and a name with no window raise in the caller" do
    vole = start()
    open(:two)
    before = for {name, w} <- windows(), do: {name, w.hwnd, w.opts}
    wrong = [title: 1, title: <<255>>, at: {1, 2, 3, 4}, size: {0, 5}, size: 5, min: {-1, 0}, min: {1.5, 1}, max: {20_000, 1}, state: :large, screen: :one, screen: "a\0b", on_top: 1, frame: nil, attention: "yes", focus: :no,
             cursor: :pointer, cursor: nil, cursor: {1, 1, "rgba"}, cursor: {1, 1, "rgba", {1, 0}}, cursor: {1, 1, "rgba", {0, -1}}, cursor: {2, 1, "rgba", {0, 0}}, cursor: {1, 1, <<0::33>>, {0, 0}},
             icon: [], icon: {0, 1, ""}, icon: {257, 1, <<0::size(257 * 32)>>}, icon: {1.0, 1, "rgba"}, icon: [{1, 1, "rgba"} | 1], icon: [{1, 1, "rgba"}, nil], clear: nil]
    # Each option is in the list.
    assert Vole.Window.options() -- Keyword.keys(wrong) == []
    for {key, value} <- wrong do
      for name <- [:main, :two], do: assert_raise(ArgumentError, ~r/^#{key}: is .*, and not /, fn -> Vole.set(name, [{key, value}]) end)
      assert_raise ArgumentError, ~r/^#{key}: is /, fn -> Vole.window(:two, [{key, value}]) end
    end
    for key <- [:parent, :popup, :log, :app_id, :color], do: assert_raise(ArgumentError, ~r/unknown keys/, fn -> Vole.set(:two, [{key, "a"}]) end)
    assert_raise ArgumentError, ~r/^app_id: is /, fn -> Vole.open(app_id: 1) end
    assert_raise ArgumentError, ~r/^min: is /, fn -> Vole.open(min: 1) end
    assert_raise ArgumentError, "min: is larger than max:", fn -> Vole.set(:two, min: {5, 5}, max: {9, 4}) end
    assert_raise ArgumentError, "there is no window :no", fn -> Vole.set(:no, title: "a") end
    other = fn work -> Task.await(Task.async(work)) end
    assert %ArgumentError{message: "the window belongs to another process"} = other.(fn -> catch_error(Vole.set(:two, title: "a")) end)
    # None of them changed something.
    assert before == for({name, w} <- windows(), do: {name, w.hwnd, w.opts})
    # `:main` belongs to all processes.
    assert other.(fn -> Vole.set(:main, title: "b") end) == {:ok, []}
    assert windows().main.opts.title == "b"
    # A limit against one that was there before.
    for name <- [:main, :two] do
      {:ok, []} = Vole.set(name, max: {500, 0})
      assert_raise ArgumentError, "min: is larger than max:", fn -> Vole.set(name, min: {501, 1}) end
      assert Vole.set(name, min: {500, 900}) == {:ok, []}
      assert_raise ArgumentError, "min: is larger than max:", fn -> Vole.set(name, max: {500, 899}) end
      assert %{min: {500, 900}, max: {500, 0}} = windows()[name].opts
    end
    assert_raise ArgumentError, "min: is larger than max:", fn -> Vole.window(:two, max: {499, 0}) end
    assert GenServer.whereis(Vole) == vole
  end

  test "a large icon is one time in the memory, and each message has only its address" do
    start()
    open(:two)
    icon = for size <- [256, 128], do: {size, size, :binary.copy(<<1, 2, 3, 4>>, size * size)}
    for name <- [:main, :two] do
      {:ok, _} = Vole.set(name, icon: icon)
      opts = windows()[name].opts
      assert opts.icon == icon and :erts_debug.flat_size(opts) < 200
    end
    {:binary, all} = Process.info(Process.whereis(Vole), :binary)
    assert Enum.count(Enum.uniq_by(all, &elem(&1, 0)), fn {_, size, _} -> size == 256 * 256 * 4 end) == 1
  end

  test "with window: false there is nothing to change" do
    {:ok, vole} = Vole.open(supervisor: Demo, window: false, size: {40, 30})
    assert_raise ArgumentError, "Vole.open had window: false, so there are no windows", fn -> Vole.set(:main, title: "a") end
    assert_raise ArgumentError, "there is no window :two", fn -> Vole.set(:two, title: "a") end
    assert {40, 30, _} = Vole.read()
    assert Vole.screens() == [] and Vole.theme() == :unknown
    assert GenServer.whereis(Vole) == vole
  end

  test "the options of an open window count when it opens" do
    more = [min: {200, 150}, max: {900, 700}]
    requests = traced(fn ->
      start([app_id: "org.example.one", state: :maximized] ++ more)
      open(:two, [state: :fullscreen] ++ more)
      hears(:main, {:state, :maximized})
      hears(:two, {:state, :fullscreen})
    end)
    for {name, last} <- [main: "set_maximized", two: "set_fullscreen"], not @windows do
      all = for {hwnd, request, args} <- requests, hwnd == hwnd(name), do: {request, args}
      assert {"set_app_id", ["org.example.one"]} in all and {"set_min_size", [200, 150 + bar(name)]} in all and {"set_max_size", [900, 700 + bar(name)]} in all and List.keymember?(all, last, 0)
    end
    for name <- [:main, :two] do
      wait(fn -> elem(size(name), 0) > 1000 end)
      # A listener that comes later hears it too.
      events()
      :ok = Vole.subscribe(self(), window: name)
      hears(name, {:state, if(name == :main, do: :maximized, else: :fullscreen)})
      {:ok, []} = Vole.set(name, state: :normal)
      hears(name, {:state, :normal})
    end
    if @windows, do: for(name <- [:main, :two], do: assert(limits(hwnd(name)) == {{200, 150}, {900, 700}}))
    frames(:two, {320, 240})
    frames(:main, {400, 300})
  end

  # The alpha that each new chain has during `work`.
  defp chains(work) do
    :erlang.trace_pattern({Vole.Vk, :vkCreateSwapchainKHR, 4}, true, [])
    :erlang.trace(:all, true, [:call])
    work.()
    :sys.get_state(Vole)
    :erlang.trace(:all, false, [:call])
    made()
  end
  defp made, do: (receive do {:trace, _, :call, {_, :vkCreateSwapchainKHR, [_, %{compositeAlpha: alpha}, _, _]}} -> [alpha | made()] after 100 -> [] end)

  test "a clear window: the alpha of each item is right, the bytes are those of a window that is not clear, and only its images differ" do
    start()
    assert open(:two) == if(@windows, do: [], else: [:at, :focus])
    half = {:rect, 0, 0, 40, 40, fill: "ff000080"}
    items = [half, {:rect, 100, 0, 40, 40, fill: "0000ff"}, {:group, [at: {100, 0}], [half]}, {:group, [at: {200, 0}, opacity: 0.5], [{:rect, 0, 0, 40, 40, fill: "00ff00"}]},
             {:text, 10, 120, 40, "ffffff", "Hill", []}]
    for name <- [:main, :two], do: :ok = Vole.show(items, window: name)
    {w, _, rgba} = main = Vole.read()
    two = Vole.read(window: :two)
    # Without the option, nothing asks for alpha.
    opaque = :VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
    assert chains(fn -> {:ok, []} = Vole.set(:main, clear: false); Vole.read() end) |> Enum.uniq() == [opaque]
    # `:main` cannot open again.
    assert_raise ArgumentError, ~r/^clear: of :main stays/, fn -> Vole.set(:main, clear: true, title: "no") end
    assert %{clear: false, title: "Elixir"} = windows().main.opts
    alpha = windows().two.alpha || opaque
    came = windows().two.came
    assert chains(fn -> assert Vole.set(:two, clear: true) == {:ok, if(alpha == opaque, do: [:clear], else: [])} end) |> Enum.uniq() == [alpha]
    # A window that opens again can get its old handle.
    assert windows().two.came > came
    assert Vole.read(window: :two) == two
    assert chains(fn -> {:ok, []} = Vole.set(:two, clear: false) end) |> Enum.uniq() == [opaque]
    assert Vole.read(window: :two) == two
    at = fn x, y -> binary_part(rgba, (y * w + x) * 4, 4) end
    assert at.(20, 20) == <<128, 0, 0, 128>> and at.(120, 20) == <<128, 0, 127, 255>> and at.(60, 20) == <<0, 0, 0, 0>>
    assert <<0, g, 0, g>> = at.(220, 20)
    assert g in 127..128
    # A letter in white has the alpha of its colors, on its edges too.
    text = for y <- 80..130, x <- 0..100, do: at.(x, y)
    assert <<255, 255, 255, 255>> in text and Enum.any?(text, fn <<_, _, _, a>> -> a in 1..254 end) and Enum.all?(text, fn <<r, g, b, a>> -> {r, g, b} == {a, a, a} end)
    Vole.close()
    assert chains(fn -> start(clear: true); :ok = Vole.show(items); assert Vole.read() == main end) |> Enum.uniq() == [alpha]
    assert Vole.set(:main, clear: true) == {:ok, if(alpha == opaque, do: [:clear], else: [])}
  end

  # As the person does it, so `Vole` only hears of it.
  defp drag(name, {x, y}, {w, h} = size) do
    hwnd = hwnd(name)
    if @windows, do: ({w, h} = with_frame(size, hwnd); call("SetWindowPos", [hwnd, 0, x, y, w, h, 0x14])), else: Door.window_post(hwnd, 0x8011, w, h)
    frames(name, size)
  end

  test "a window that opens again has the size and the place that it had, and a maximized one has its normal size after that" do
    start()
    open(:two)
    open(:kid, parent: :two)
    [at: {x, y}, focus: false] = place(5)
    drag(:two, {x, y}, {500, 300})
    drag(:kid, {x + 20, y + 40}, {260, 180})
    {:ok, _} = Vole.set(:two, clear: true)
    frames(:two, {500, 300})
    frames(:kid, {260, 180})
    if @windows, do: assert(for(name <- [:two, :kid], {x, y, _, _} = rect(hwnd(name)), do: {x, y}) == [{x, y}, {x + 20, y + 40}])
    # Also when the program does not know the state yet.
    {:ok, []} = Vole.set(:two, state: :maximized)
    for clear <- [false, true] do
      {:ok, _} = Vole.set(:two, clear: clear)
      hears(:two, {:state, :maximized})
      wait(fn -> elem(size(:two), 0) > 1000 end)
    end
    {:ok, []} = Vole.set(:two, state: :normal)
    frames(:two, {500, 300})
    # A size of the program wins, and one of the call before this one too.
    {:ok, _} = Vole.set(:two, size: {330, 250}, clear: false)
    frames(:two, {330, 250})
    {:ok, _} = Vole.set(:two, size: {350, 260})
    {:ok, _} = Vole.set(:two, clear: true)
    frames(:two, {350, 260})
  end

  test "a clear window is clear again after a lost card and after a crash" do
    vole = start(clear: true)
    open(:two, clear: true)
    alpha = windows().two.alpha || :VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
    for work <- [fn -> Vole.TestSetup.lose(); :ok = Vole.show([{:rect, 0, 0, 10, 10, fill: "ffffff"}]) end, fn -> Process.exit(vole, :kill) end] do
      assert Enum.uniq(chains(fn -> work.(); hears(:main, :new_card); hears(:two, :new_card) end)) == [alpha]
      assert windows().main.opts.clear and windows().two.opts.clear
    end
  end

  test "the last of many changes wins, and the frames go on" do
    start(log: 1000)
    open(:two, log: 1000)
    for name <- [:main, :two], do: :ok = Vole.show([{:wave, 0, 50, 100, "ffffff", []}], window: name)
    for name <- [:main, :two] do
      other = if(name == :main, do: :two, else: :main)
      first = wait(fn -> List.last(Vole.log(window: other)) end).id
      requests = traced(fn -> for n <- 1..50, do: {:ok, []} = Vole.set(name, title: "title #{n}", size: {300 + n, 250 + rem(n, 7)}) end)
      if @windows, do: :ok, else: assert(for({_, "set_title", [title]} <- requests, do: title) == for(n <- 1..50, do: "title #{n}"))
      frames(name, {350, 251})
      assert %{title: "title 50", size: {350, 251}} = windows()[name].opts
      assert Enum.count(Vole.log(window: other), &(&1.id > first)) > 5
      now = Vole.now()
      wait(fn -> Enum.count(Vole.log(window: name), &(&1.presented > now)) > 5 end)
      # The program hears the last size at the end.
      assert {:size, 350, 251} = for(e <- events(), elem(e, tuple_size(e) - 1) |> elem(0) == :size, do: elem(e, tuple_size(e) - 1)) |> List.last()
    end
  end

  test "a change of a window that is gone does nothing until the program knows it" do
    start()
    open(:two)
    open(:kid, parent: :two)
    :ok = Vole.close(:two)
    assert Vole.set(:kid, title: "a", state: :maximized) == {:ok, []}
    # Another process never had a message about it.
    assert %ArgumentError{message: "there is no window :kid"} = Task.await(Task.async(fn -> catch_error(Vole.set(:kid, title: "a")) end))
    assert_received {:vole, :kid, :closed}
    assert_raise ArgumentError, "there is no window :kid", fn -> Vole.set(:kid, title: "a") end
    assert Map.keys(windows()) == [:main]
  end

  # A popup takes the keyboard, see `names_test.exs`, and a window with `parent:` takes the focus when it opens.
  @takes_focus if(@windows and !System.get_env("VOLE_POPUP"), do: "VOLE_POPUP=1 runs it: it takes the keyboard from the person", else: false)
  if @takes_focus, do: @tag skip: @takes_focus
  test "only the size counts in a popup, and it opens again for that" do
    start()
    {:ok, :menu, []} = Vole.window(:menu, popup: :main, at: {12, 0, 40, 28}, size: {220, 90})
    old = hwnd(:menu)
    assert Vole.set(:menu, title: "a", min: {1, 1}, state: :fullscreen, on_top: true, attention: true, focus: true, icon: nil) == {:ok, [:title, :min, :state, :on_top, :attention, :focus, :icon]}
    # It has a cursor of its own, and does not open again for that.
    {:ok, _} = Vole.set(:menu, cursor: {1, 1, "rgba", {0, 0}})
    left(:menu, 0x201)
    assert Vole.grab(:menu, :move) == {:ok, [:grab]}
    assert hwnd(:menu) == old
    events()
    assert Vole.set(:menu, size: {100, 60}, frame: false) == {:ok, [:frame]}
    hears(:menu, {:size, 100, 60})
    assert size(:menu) == {100, 60}
    # And for another `clear:`.
    alpha = windows().menu.alpha || :VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
    assert chains(fn -> assert {:ok, missing} = Vole.set(:menu, clear: true); assert missing in [[], [:clear]] end) == [alpha]
    hears(:menu, {:size, 100, 60})
    # `at:` needs the rectangle, and that is for `Vole.window/2`.
    assert_raise ArgumentError, ~r/needs at:/, fn -> Vole.set(:menu, at: {1, 2}) end
    # The person closes it.
    send(Vole, {:window, hwnd(:menu), 0x10, 0, 0})
    :sys.get_state(Vole)
    assert Vole.set(:menu, size: {90, 60}) == {:ok, []}
    assert Map.keys(windows()) == [:main]
    assert_received {:vole, :menu, :closed}
    refute_received {:vole, :menu, :closed}
    assert_raise ArgumentError, "there is no window :menu", fn -> Vole.set(:menu, size: {90, 60}) end
  end

  # Runs the example in the docs of a function of `Vole`.
  defp example(name, arity) do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(Vole)
    [text] = for {{:function, ^name, ^arity}, _, _, %{"en" => text}, _} <- docs, do: text
    parts = for part <- String.split(text, "\n\n"), String.starts_with?(part, "    "), do: part
    elem(Code.eval_string(Enum.join(parts, "\n")), 0)
  end

  test "the examples of Vole.set/2, Vole.theme/0 and Vole.screens/0" do
    start()
    example(:set, 2)
    hears(:main, {:state, :maximized})
    assert %{title: "Letter 2", min: {400, 300}, state: :maximized, cursor: {32, 32, red, {16, 16}}, icon: {32, 32, red}} = windows().main.opts
    assert example(:theme, 0) == :ok
    paper = if(Vole.theme() == :dark, do: <<0x2B, 0x21, 0x18>>, else: <<0xF1, 0xEC, 0xE0>>)
    wait(fn -> match?({_, _, <<^paper::binary-3, _::binary>>}, Vole.read()) end)
    # On Windows it would fill the largest screen of the person.
    if @windows, do: :ok, else: (example(:screens, 0); hears(:main, {:state, :fullscreen}))
  end

  # Messages of the window thread for the left button at 5, 5: 0x201 down and 0x202 up. There is no real button, so the system does nothing for a grab.
  defp left(name, message), do: send(Vole, {:window, hwnd(name), message, 0, 0x5_0005})

  test "grab/2 is for the time that the left button is down, for the owner of the window, and not for each state" do
    start()
    open(:two)
    other = fn work -> Task.await(Task.async(work)) end
    for name <- [:main, :two] do
      assert Vole.grab(name, :move) == {:ok, [:grab]}
      for {press, answer} <- [{0x201, []}, {0x202, [:grab]}, {0x201, []}, {0x215, [:grab]}, {0x204, [:grab]}] do
        left(name, press)
        assert Vole.grab(name, :bottom_right) == {:ok, answer}
      end
      # A finger, and one that the system took.
      for {what, answer} <- [{1, []}, {2, []}, {3, [:grab]}] do
        send(Vole, {:window, hwnd(name), 0x8007, 7 ||| what <<< 32, 0x5_0005})
        assert Vole.grab(name, :top) == {:ok, answer}
      end
      left(name, 0x201)
      for wrong <- [:middle, nil, "move", 2], do: assert_raise(ArgumentError, ~r/^grab: is one of :move, .*, and not /, fn -> Vole.grab(name, wrong) end)
    end
    # The button is down in both. `:main` belongs to all processes.
    assert other.(fn -> Vole.grab(:main, :move) end) == {:ok, []}
    assert %ArgumentError{message: "the window belongs to another process"} = other.(fn -> catch_error(Vole.grab(:two, :move)) end)
    assert_raise ArgumentError, "there is no window :no", fn -> Vole.grab(:no, :move) end
    # The window keeps the mouse for `Vole.mouse/1`.
    for {pid, answer} <- [{self(), [:grab]}, {nil, []}] do
      :sys.replace_state(Vole, &put_in(&1.windows.two.mouse, pid))
      assert Vole.grab(:two, :move) == {:ok, answer}
    end
    {:ok, []} = Vole.set(:two, state: :fullscreen)
    hears(:two, {:state, :fullscreen})
    assert Vole.grab(:two, :move) == {:ok, [:grab]}
    # The person closed it, and the program does not know it yet.
    send(self(), {:vole, :gone, :closed})
    assert Vole.grab(:gone, :move) == {:ok, [:grab]}
    assert example(:grab, 2) == {:ok, []}
  end

  test "the screens and the theme of the system, also after a crash of Vole and of their own process" do
    vole = start()
    assert [%{name: name, size: {w, h}} | _] = all = Vole.screens()
    assert is_binary(name) and w > 0 and h > 0
    if @windows, do: :ok, else: assert([%{size: {1280, 800}, scale: 1.0, at: nil, work: nil, main: nil}] = all)
    # The names are those of `screen:`.
    for %{name: name} <- all, do: assert(Vole.Window.missing(%{screen: name}, %{state: :fullscreen}, hwnd(:main)) == [])
    # A word of the system that brings nothing new. Only `:main` hears a change.
    open(:two)
    events()
    send(Vole, {:window, hwnd(:two), 0x800D, 2, 0})
    refute_receive {:vole, :screens}, 300
    theme = Vole.theme()
    if @windows, do: assert(theme in [:light, :dark]), else: assert(theme == :unknown)
    # What the listeners know is false now, and only the part that changed is an event.
    for {known, event, other} <- [{{[], theme}, :screens, {:theme, theme}}, {{all, :other}, {:theme, theme}, :screens}] do
      :sys.replace_state(Vole.Screens, &%{&1 | known: known})
      send(Vole, {:window, hwnd(:two), 0x800D, 1, 0})
      hears(:main, event)
      refute_receive {:vole, :two, ^event}, 200
      refute_received {:vole, ^other}
    end
    old = Process.whereis(Vole.Screens)
    Process.exit(old, :kill)
    wait(fn -> Process.whereis(Vole.Screens) not in [nil, old] end)
    assert Vole.screens() == all and Vole.theme() == theme
    Process.exit(vole, :kill)
    hears(:main, :new_card)
    assert Vole.screens() == all
    refute_receive {:vole, :screens}, 300
  end

  test "after the person closed :main there is no screen and no theme, also with window: false" do
    # The only listener ends, so nobody answers the person.
    vole = Task.await(Task.async(&start/0))
    wait(fn -> MapSet.size(windows().main.to) == 0 end)
    assert Vole.screens() != []
    ref = Process.monitor(vole)
    :ok = Door.window_post(hwnd(:main), 0x10, 0, 0)
    assert_receive {:DOWN, ^ref, _, _, :normal}, 5000
    assert Vole.screens() == [] and Vole.theme() == :unknown
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {40, 30})
    assert Vole.screens() == [] and Vole.theme() == :unknown
  end

  test "a picture that the system refuses when a window opens is in the log, and the other options count" do
    vole = start()
    {:ok, []} = Vole.set(:main, state: :maximized)
    hears(:main, {:state, :maximized})
    # `set/2` lets no such picture through, so the table gets it here, and the window opens again from that.
    Vole.Names.keep(:main, nil, %{cursor: {1, 1, nil, {0, 0}}})
    log = ExUnit.CaptureLog.capture_log(fn ->
      Process.exit(vole, :kill)
      hears(:main, :new_card)
      hears(:main, {:state, :maximized})
      wait(fn -> not Process.alive?(windows().main.job) end)
    end)
    assert log =~ "the window :main opened without all of its options: "
  end

  test "a change that hangs holds up only the changes of its window" do
    start()
    open(:two)
    hangs = spawn(fn -> Process.sleep(:infinity) end)
    :sys.replace_state(Vole, &put_in(&1.windows.two.job, hangs))
    other = Task.async(fn ->
      wait(fn -> windows().two.job != hangs end)
      assert Vole.set(:main, title: "goes on", size: {410, 310}) == {:ok, []}
      frames(:main, {410, 310})
      :ok = Vole.show([{:rect, 0, 0, 10, 10, fill: "ffffff"}])
      assert Process.alive?(hangs) and size(:two) == {320, 240}
      Process.exit(hangs, :kill)
    end)
    assert Vole.set(:two, title: "late", size: {330, 250}) == {:ok, []}
    assert Task.await(other)
    frames(:two, {330, 250})
  end

  if @takes_focus, do: @tag skip: @takes_focus
  test "a change of on_top: to false knows the parents and children that stay on top" do
    start(on_top: true)
    for {name, parent, on} <- [{:a, :main, true}, {:b, :a, false}, {:c, :b, true}, {:beside, :main, true}], do: open(name, parent: parent, on_top: on)
    {:ok, :menu, _} = Vole.window(:menu, popup: :c, at: {12, 0, 40, 28}, size: {100, 60})
    tops = fn name, on ->
      :erlang.trace_pattern({Vole.Window, :change, 3}, true, [])
      :erlang.trace(Process.whereis(Vole), true, [:call])
      {:ok, _} = Vole.set(name, on_top: on)
      assert_receive {:trace, _, :call, {_, _, [%{on_top: ^on}, %{tops: tops}, _]}}
      :erlang.trace(Process.whereis(Vole), false, [:call])
      tops
    end
    assert tops.(:b, true) == [] and tops.(:b, false) == [hwnd(:main), hwnd(:a), hwnd(:c)]
    assert tops.(:main, false) == [hwnd(:a), hwnd(:c), hwnd(:beside)]
    assert tops.(:a, false) == [hwnd(:c)]
  end

  if @takes_focus, do: @tag skip: @takes_focus
  test "a change that waits ends with its window, its caller gets an answer, and the next window with this handle does not get it" do
    start()
    open(:two)
    me = self()
    other = Task.async(fn ->
      open(:kid, parent: :two)
      send(me, :open)
      receive do :go -> Vole.set(:kid, title: "late", size: {333, 222}) end
    end)
    assert_receive :open, 5000
    hangs = spawn(fn -> Process.sleep(:infinity) end)
    :sys.replace_state(Vole, &put_in(&1.windows.kid.job, hangs))
    send(other.pid, :go)
    wait(fn -> windows().kid.job != hangs end)
    :ok = Vole.close(:two)
    assert Task.await(other) == {:ok, []}
    # Linux mostly gives the handle to one of these.
    for n <- 1..4, do: open({:next, n}, parent: :main)
    requests = traced(fn ->
      Process.exit(hangs, :kill)
      Process.sleep(200)
    end)
    # A title bar of Vole can still draw its first picture.
    refute List.keymember?(requests, "set_title", 1)
    assert for(n <- 1..4, do: size({:next, n})) == List.duplicate({320, 240}, 4)
  end

  if @windows, do: @tag skip: "Linux only: Windows says when a minimized window is back"
  test "a window that opened with state: :minimized is minimized one time" do
    minimized = fn name, work -> for({hwnd, "set_minimized", _} <- traced(work), hwnd == hwnd(name), do: hwnd) |> length() end
    assert minimized.(:main, fn -> start(state: :minimized) end) == 1
    assert minimized.(:two, fn -> open(:two, state: :minimized) end) == 1
    # The person can have it back by now, and the system does not say so.
    assert minimized.(:two, fn ->
      {:ok, :two, []} = Vole.window(:two, parent: :main)
      hears(:two, {:size, 320, 240})
    end) == 0
    for name <- [:main, :two] do
      assert minimized.(name, fn ->
        Process.exit(Process.whereis(Vole), :kill)
        for name <- [:main, :two], do: hears(name, :new_card)
      end) == 0
    end
    # The program can say it again.
    assert minimized.(:two, fn -> {:ok, :two, []} = Vole.window(:two, state: :minimized) end) == 1
  end

  # The tag of a test counts before the one of the module.
  @only_windows if(@windows, do: @skip, else: "Windows only")

  @tag skip: @only_windows
  test "Windows has the title, the place, the size, the limits, the frame and the order that the program set" do
    start()
    open(:two)
    [at: {x, y}, focus: false] = place(5)
    for name <- [:main, :two] do
      hwnd = hwnd(name)
      # The title ends at a 0, as the one of a new window.
      for {title, is} <- [{"é 𝄞 1", "é 𝄞 1"}, {"", ""}, {"a\0b", "a"}] do
        assert Vole.set(name, title: title) == {:ok, []}
        assert title(hwnd) == is
      end
      assert Vole.set(name, at: {x, y}, size: {444, 333}) == {:ok, []}
      assert {^x, ^y, _, _} = rect(hwnd)
      assert size(name) == {444, 333}
      hears(name, {:size, 444, 333})
      # The same size again brings no event.
      events()
      assert Vole.set(name, size: {444, 333}) == {:ok, []}
      :sys.get_state(Vole)
      assert events() == []
      assert Vole.set(name, min: {200, 150}, max: {900, 700}, size: {460, 340}) == {:ok, []}
      assert size(name) == {460, 340} and limits(hwnd) == {{200, 150}, {900, 700}}
      # Limits that the window does not fit change it.
      assert Vole.set(name, max: {450, 700}) == {:ok, []}
      assert size(name) == {450, 340}
      whole = rect(hwnd)
      assert Vole.set(name, frame: false) == {:ok, []}
      assert rect(hwnd) == whole and size(name) == wide(whole)
      assert Vole.set(name, max: {0, 0}, size: {500, 350}) == {:ok, []}
      assert size(name) == {500, 350} and wide(rect(hwnd)) == {500, 350}
      assert Vole.set(name, frame: true, size: {500, 350}) == {:ok, []}
      assert size(name) == {500, 350} and wide(rect(hwnd)) != {500, 350}
      # WS_EX_TOPMOST
      for on <- [true, false] do
        assert Vole.set(name, on_top: on) == {:ok, []}
        assert ((elem(call("GetWindowLongPtrW", [hwnd, -20]), 0) &&& 8) != 0) == on
      end
      # Windows does not say if a window has a mark.
      for on <- [true, false], do: assert(Vole.set(name, attention: on, focus: false) == {:ok, []})
      not_in_front()
    end
    # A window with `parent:` takes the focus when it opens, so this one says it and none opens here.
    assert Vole.Window.missing(%{focus: false, title: "a"}, %{parent: :main}, hwnd(:main)) == [:focus]
  end

  @tag skip: @only_windows
  test "the screens of Windows have the numbers that Windows says for the monitor of a window" do
    start()
    screens = Vole.screens()
    {{x, y, w, h}, work, name} = monitor()
    # The window is on this screen, and it has the scale of that.
    scale = int("GetDpiForWindow", [hwnd(:main)]) / 96
    assert [%{at: {^x, ^y}, size: {^w, ^h}, work: ^work, scale: ^scale, hz: hz}] = Enum.filter(screens, &(&1.name == name))
    assert hz == nil or hz > 1
    # The corner of the main screen is 0, 0. SM_CMONITORS (80) counts the screens that a person can see.
    assert [%{at: {0, 0}}] = Enum.filter(screens, & &1.main)
    assert length(screens) == int("GetSystemMetrics", [80])
  end

  @tag skip: @only_windows
  test "the theme is the one that a program of Windows reads" do
    start()
    {text, _} = System.cmd("reg", ["query", "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", "/v", "AppsUseLightTheme"], stderr_to_stdout: true)
    assert Vole.theme() == if(text =~ ~r/REG_DWORD\s+0x0\s/, do: :dark, else: :light)
  end

  @tag skip: @only_windows
  test "the door of Windows gets the number of each place" do
    start()
    left(:main, 0x201)
    hwnd = hwnd(:main)
    before = rect(hwnd)
    :erlang.trace_pattern({Door, :window_post, 4}, true, [])
    :erlang.trace(:all, true, [:call])
    # The page of WM_NCHITTEST.
    for {place, number} <- [move: 2, left: 10, right: 11, top: 12, top_left: 13, top_right: 14, bottom: 15, bottom_left: 16, bottom_right: 17] do
      assert Vole.grab(:main, place) == {:ok, []}
      assert_receive {:trace, _, :call, {_, _, [^hwnd, 0x8009, ^number, 0]}}
    end
    :erlang.trace(:all, false, [:call])
    # No real button is down in the window, so it stays where it is.
    {:ok, []} = Vole.set(:main, title: "after the grabs")
    assert rect(hwnd) == before
    not_in_front()
  end

  @tag skip: @only_windows
  test "Windows has each state on the screen of the window, and no window comes to the front" do
    start()
    open(:two)
    {all, work, _} = monitor()
    for name <- [:main, :two], frame <- [true, false] do
      hwnd = hwnd(name)
      {:ok, []} = Vole.set(name, frame: frame, size: {360, 270})
      frames(name, {360, 270})
      normal = rect(hwnd)
      events()
      for state <- [:maximized, :fullscreen, :maximized, :normal, :fullscreen, :minimized, :fullscreen, :normal, :minimized, :normal] do
        assert Vole.set(name, state: state) == {:ok, []}
        # When the call is back, the window has the state.
        assert {name, state, state(hwnd, all)} == {name, state, state}
        case state do
          :normal -> assert rect(hwnd) == normal
          :fullscreen -> assert size(name) == wide(all)
          # It goes past the free part by its border, and no more than that.
          :maximized ->
            {x, y, w, h} = rect(hwnd)
            {wx, wy, ww, wh} = work
            assert wx - x in 0..32 and wy - y in 0..32 and x + w - wx - ww in 0..32 and y + h - wy - wh in 0..32
            assert elem(size(name), 0) == ww
          :minimized -> :ok
        end
        hears(name, {:state, state})
        assert for(e <- events(), match?({:state, _}, elem(e, tuple_size(e) - 1)), do: e) == []
        not_in_front()
      end
      # From minimized to maximized, `:normal` comes between them.
      {:ok, []} = Vole.set(name, state: :minimized)
      {:ok, []} = Vole.set(name, state: :maximized)
      assert state(hwnd, all) == :maximized
      {:ok, []} = Vole.set(name, state: :normal)
      assert rect(hwnd) == normal
      not_in_front()
    end
  end

  @tag skip: @only_windows
  test "a place, a size, a frame and limits of a window that is not normal count when it is normal again" do
    start()
    {all, _, _} = monitor()
    hwnd = hwnd(:main)
    for {state, n} <- [maximized: 4, minimized: 5, fullscreen: 6] do
      [at: {x, y}, focus: false] = place(n)
      size = {380 + n, 280 + n}
      {:ok, []} = Vole.set(:main, state: state)
      assert Vole.set(:main, at: {x, y}, size: size, min: {200 + n, 150}, max: {900, 700}) == {:ok, []}
      assert state(hwnd, all) == state
      # Windows itself brings a maximized window back to this place too.
      if state != :fullscreen, do: assert(normal(hwnd) |> wide() == {elem(size, 0), elem(size, 1)} |> with_frame(hwnd))
      {:ok, []} = Vole.set(:main, state: :normal)
      assert {^x, ^y, _, _} = rect(hwnd)
      assert size(:main) == size and limits(hwnd) == {{200 + n, 150}, {900, 700}}
    end
    {:ok, []} = Vole.set(:main, state: :fullscreen)
    {:ok, []} = Vole.set(:main, frame: false, size: {390, 290})
    {:ok, []} = Vole.set(:main, state: :normal)
    assert size(:main) == {390, 290} and wide(rect(hwnd)) == {390, 290}
    not_in_front()
  end

  @tag skip: @only_windows
  test "when the person ends fullscreen on Windows, the window has its frame and its limits again" do
    start()
    open(:two)
    {all, _, _} = monitor()
    [at: {x, y}, focus: false] = place(4)
    for name <- [:main, :two], frame <- [true, false] do
      hwnd = hwnd(name)
      row = fn -> :ets.member(Vole, {:place, hwnd}) end
      {:ok, []} = Vole.set(name, frame: frame, min: {200, 150}, max: {900, 700}, size: {360, 270})
      events()
      {:ok, []} = Vole.set(name, state: :fullscreen)
      hears(name, {:state, :fullscreen})
      # The person minimizes the window and brings it back, without the focus here. It is in fullscreen all the time.
      for {show, state} <- [{7, :minimized}, {4, :fullscreen}] do
        call("ShowWindow", [hwnd, show])
        hears(name, {:state, state})
        {:ok, []} = Vole.set(name, title: "waits for the change before this one")
        assert row.() and state(hwnd, all) == state
      end
      assert size(name) == wide(all)
      # As Windows and an arrow do it.
      call("SetWindowPos", [hwnd, 0, x, y, 500, 400, 0x14])
      hears(name, {:state, :normal})
      wait(fn -> not row.() end)
      {:ok, []} = Vole.set(name, title: "waits too")
      assert (size(name) == wide(rect(hwnd))) == not frame
      assert limits(hwnd, frame) == {{200, 150}, {900, 700}} and windows()[name].opts.state == :normal
      assert Vole.set(name, at: {x + 10, y + 10}, size: {380, 280}) == {:ok, []}
      assert match?({left, top, _, _} when left == x + 10 and top == y + 10, rect(hwnd)) and size(name) == {380, 280}
      not_in_front()
    end
  end

  # WM_DPICHANGED with the rectangle that Windows proposes. GetDpiForWindow says the number of its screen all the time, so the frame has one size.
  @tag skip: @only_windows
  test "on Windows, a window with a scale and one fixed size keeps its units at another scale" do
    start()
    comes = fn name, k ->
      {x, y, _, _} = rect(hwnd(name))
      {w, h} = with_frame({round(320 * k), round(240 * k)}, hwnd(name))
      dpi(name, k, {x, y, w, h})
      :sys.get_state(Vole)
      size(name)
    end
    open(:unit, scale: true, min: {320, 240}, max: {320, 240})
    here = int("GetDpiForWindow", [hwnd(:unit)]) / 96
    assert_receive {:vole, :unit, {:factor, ^here}}, 5000
    for {k, size} <- [{1.5, {480, 360}}, {1.25, {400, 300}}, {2, {640, 480}}, {1, {320, 240}}], k != here do
      assert comes.(:unit, k) == size
      assert_receive {:vole, :unit, {:factor, now}} when now == k, 5000
      # After the scale comes the size in units, which is the same one.
      assert_receive {:vole, :unit, {:size, w, h}}, 5000
      assert {w, h} == {320, 240}
      Process.sleep(100)
      refute_received {:vole, :unit, {:size, _, _}}
      assert size(:unit) == size
    end
    # Without the option the limits are pixels.
    open(:pixel, min: {320, 240}, max: {320, 240})
    assert comes.(:pixel, 1.5) == {320, 240}
  end

  # As Windows does for a window that comes to a screen with this scale. `all` is the whole window after it.
  defp dpi(name, k, all \\ nil) do
    {x, y, w, h} = all || rect(hwnd(name))
    dpi = round(96 * k)
    call("SendMessageW", [hwnd(name), 0x2E0, dpi <<< 16 ||| dpi, {:at, 0}], <<x::little-32, y::little-32, x + w::little-32, y + h::little-32>>)
  end
  # Another scale than the one of the screen.
  defp other_scale(name), do: if(int("GetDpiForWindow", [hwnd(name)]) == 144, do: 2, else: 1.5)
  # `Vole` gets the change before it hears of the scale, and the window has the scale before the change.
  defp in_between(change, scale) do
    :sys.suspend(Vole)
    task = Task.async(change)
    Process.sleep(200)
    scale.()
    :sys.resume(Vole)
    assert Task.await(task) == {:ok, []}
    :sys.get_state(Vole)
  end

  @tag skip: @only_windows
  test "on Windows, a size and a limit in units get the pixels of the scale that the window has at that moment" do
    start(scale: true)
    k = other_scale(:main)
    in_between(fn -> Vole.set(:main, size: {320, 240}) end, fn -> dpi(:main, k) end)
    assert size(:main) == {round(320 * k), round(240 * k)}
    hears(:main, {:size, 320, 240})
    # The way back from fullscreen gives the window its limits last.
    {:ok, []} = Vole.set(:main, min: {320, 240}, state: :fullscreen)
    here = int("GetDpiForWindow", [hwnd(:main)]) / 96
    in_between(fn -> Vole.set(:main, state: :normal) end, fn -> dpi(:main, here) end)
    assert size(:main) == {round(320 * here), round(240 * here)}
  end

  @tag skip: @only_windows
  test "on Windows, a window comes back from fullscreen with its units when the scale of the screen changed" do
    start(scale: true, size: {320, 240})
    here = int("GetDpiForWindow", [hwnd(:main)]) / 96
    k = other_scale(:main)
    for ways <- [[:normal], [:maximized, :normal]] do
      {:ok, []} = Vole.set(:main, state: :fullscreen)
      dpi(:main, k)
      :sys.get_state(Vole)
      for way <- ways, do: {:ok, []} = Vole.set(:main, state: way)
      assert size(:main) == {round(320 * k), round(240 * k)}
      # Back to the scale of the screen. Only there the frame is the one that Windows says for this scale.
      {x, y, _, _} = rect(hwnd(:main))
      {w, h} = with_frame({round(320 * here), round(240 * here)}, hwnd(:main))
      dpi(:main, here, {x, y, w, h})
      :sys.get_state(Vole)
      assert size(:main) == {round(320 * here), round(240 * here)}
    end
    # A size that the program gives in fullscreen is one of the scale of that moment.
    {:ok, []} = Vole.set(:main, state: :fullscreen)
    {:ok, []} = Vole.set(:main, size: {300, 200})
    dpi(:main, k)
    {:ok, []} = Vole.set(:main, state: :normal)
    assert size(:main) == {round(300 * k), round(200 * k)}
  end

  @tag skip: @only_windows
  test "on Windows, a scale that no screen has does not count" do
    vole = start(scale: true, size: {320, 240})
    here = int("GetDpiForWindow", [hwnd(:main)]) / 96
    hears(:main, {:factor, here})
    size = size(:main)
    for k <- [0, 0.1, 20] do
      dpi(:main, k)
      assert :sys.get_state(Vole).windows.main.units == here
      assert size(:main) == size
    end
    assert Process.whereis(Vole) == vole
    refute_received {:vole, {:factor, _}}
  end

  @tag skip: @only_windows
  test "on Windows, a popup keeps the scale of the window under it" do
    start(scale: true, size: {320, 240})
    k = other_scale(:main)
    dpi(:main, k)
    hears(:main, {:factor, k / 1})
    # The screen still has its own scale, as one beside that of the window.
    open(:menu, popup: :main, at: {10, 10, 30, 10}, size: {40, 20})
    all = rect(hwnd(:menu))
    assert {size(:menu), :sys.get_state(Vole).windows.menu.units} == {{round(40 * k), round(20 * k)}, k / 1}
    {x, y, w, h} = all
    dpi(:menu, 3, {x, y, 2 * w, 2 * h})
    assert {rect(hwnd(:menu)), :sys.get_state(Vole).windows.menu.units} == {all, k / 1}
    refute_received {:vole, :menu, {:scale, _}}
  end

  @tag skip: @only_windows
  test "a window of Windows in fullscreen has no border for a new size at the edge of the screen" do
    start()
    hwnd = hwnd(:main)
    # WM_NCHITTEST: 1 is the inside, and 10 and 17 are the left border and the corner at the bottom right.
    hits = fn ->
      {x, y, w, h} = rect(hwnd)
      for {x, y} <- [{x, y + div(h, 2)}, {x + w - 1, y + h - 1}], do: int("SendMessageW", [hwnd, 0x84, 0, (y &&& 0xFFFF) <<< 16 ||| (x &&& 0xFFFF)])
    end
    {:ok, []} = Vole.set(:main, frame: false)
    assert hits.() == [10, 17]
    {:ok, []} = Vole.set(:main, state: :fullscreen)
    assert hits.() == [1, 1]
    {:ok, []} = Vole.set(:main, state: :normal)
    assert hits.() == [10, 17]
    not_in_front()
  end

  @tag skip: @only_windows || @takes_focus
  test "on_top: false of a window of Windows leaves its parent and its child on top" do
    start(on_top: true)
    open(:two, parent: :main)
    open(:kid, parent: :two, on_top: true)
    top = fn name -> (elem(call("GetWindowLongPtrW", [hwnd(name), -20]), 0) &&& 8) != 0 end
    {:ok, []} = Vole.set(:two, on_top: false)
    assert top.(:main) and top.(:kid)
    {:ok, []} = Vole.set(:main, on_top: false)
    assert not top.(:main) and top.(:kid)
  end

  @tag skip: @only_windows
  test "a screen of Windows by its name" do
    start()
    {all, _, device} = monitor()
    assert Vole.set(:main, state: :fullscreen, screen: device) == {:ok, []}
    assert rect(hwnd(:main)) == all
    # A name that is not there leaves the window on its screen.
    assert Vole.set(:main, screen: "\\\\.\\DISPLAY999") == {:ok, [:screen]}
    assert rect(hwnd(:main)) == all
    assert Vole.set(:main, state: :normal) == {:ok, []}
    assert Vole.set(:main, screen: "no") == {:ok, []}
    not_in_front()
  end

  @tag skip: @only_windows
  test "Windows has the icons that the program set, and an old one ends with the next one or with its window" do
    start()
    open(:two)
    many = for side <- [256, 1, 128], do: {side, side, :binary.copy("rgba", side * side)}
    for name <- [:main, :two] do
      hwnd = hwnd(name)
      assert icons(hwnd) == [0, 0]
      assert Vole.set(name, icon: {1, 2, "rgb\xFFRGB\xFF"}) == {:ok, []}
      old = icons(hwnd)
      # The square has empty pixels on the right. With an alpha of 255 Windows cannot give other colors back.
      for icon <- old, do: assert({1, _, {2, 2}, <<"rgb", 0::24, "RGB", 0::24>>} = image(icon))
      # An icon has from 16 pixels at 96 DPI to less than 128 at each usual scale.
      assert Vole.set(name, icon: many) == {:ok, []}
      new = icons(hwnd)
      for icon <- new, do: assert({1, _, {128, 128}, _} = image(icon))
      assert Enum.map(old, &image/1) == [nil, nil]
      assert Vole.set(name, icon: nil) == {:ok, []}
      assert icons(hwnd) == [0, 0] and Enum.map(new, &image/1) == [nil, nil]
    end
    {:ok, []} = Vole.set(:two, icon: many)
    last = icons(hwnd(:two))
    assert Enum.all?(last, &image/1)
    Vole.close(:two)
    for icon <- last, do: wait(fn -> image(icon) == nil end)
  end

  @tag skip: @only_windows
  test "Windows takes each cursor, and 1,000 changes leave no handle" do
    start()
    open(:two)
    bytes = Vole.Window.Windows.resource({2, 2, "rgb\xFFRGB\xFFabc\xFFABC\xFF"}, {1, 0})
    {cursor, _} = call("CreateIconFromResourceEx", [{:at, 0}, byte_size(bytes), 0, 0x00030000, 0, 0, 0], bytes)
    assert image(cursor) == {0, {1, 0}, {2, 2}, "rgbRGBabcABC"}
    assert int("DestroyIcon", [cursor]) != 0
    for name <- [:hand, :text, :cross, :wait, :progress, :help, :no, :move, :left_right, :up_down, :left_up, :right_up, :none, :arrow], do: assert(Vole.set(:two, cursor: name) == {:ok, []})
    # GR_USEROBJECTS of this process. No test can read the cursor of a window while the pointer is at another place, so this one counts.
    count = fn -> int("GetGuiResources", [-1, 1]) end
    pictures = for rgba <- ["rgba", "RGBA"], do: [cursor: {1, 1, rgba, {0, 0}}, icon: {1, 1, rgba}]
    {:ok, []} = Vole.set(:two, List.last(pictures))
    before = count.()
    for _ <- 1..500, picture <- pictures, do: {:ok, []} = Vole.set(:two, picture)
    # Three handles for each change would be 3,000. Other parts of the system can make a few.
    assert count.() - before < 20
  end

  # The color of a pixel of the screen as red, green and blue.
  defp pixel(x, y) do
    {dc, _} = call("GetDC", [0])
    {color, _} = call("GetPixel", [dc, x, y], "", "gdi32")
    call("ReleaseDC", [0, dc])
    {color &&& 0xFF, color >>> 8 &&& 0xFF, color >>> 16 &&& 0xFF}
  end

  # No page of Microsoft promises that Windows takes the alpha of a card that offers only the opaque form in Vulkan. When this fails, `:clear` in `missing` is wrong for this card.
  @tag skip: @only_windows
  test "the screen of Windows shows what is behind a clear window, or :clear is in missing" do
    start()
    # A child is always in front of its parent, and both are in front of the other programs.
    open(:two, on_top: true, frame: false)
    :ok = Vole.show([{:rect, 0, 0, 320, 240, fill: "ff0000"}], window: :two)
    # A window gets its options after it opened, and this waits for them.
    {:ok, []} = Vole.set(:two, title: "waits")
    {x, y, 320, 240} = rect(hwnd(:two))
    wait(fn -> pixel(x + 20, y + 120) == {255, 0, 0} end)
    # A window with `parent:` takes the focus.
    [:focus | missing] = open(:over, parent: :two, clear: true, on_top: true, frame: false)
    :ok = Vole.show([{:rect, 100, 0, 100, 240, fill: "00ff0080"}, {:rect, 200, 0, 120, 240, fill: "0000ff"}], window: :over)
    {:ok, []} = Vole.set(:over, title: "waits")
    {x, y, 320, 240} = rect(hwnd(:over))
    look = fn -> wait(fn -> pixel(x + 260, y + 120) == {0, 0, 255} end); {pixel(x + 50, y + 120), pixel(x + 150, y + 120)} end
    {bare, {red, green, 0}} = look.()
    assert {missing, bare} in [{[], {255, 0, 0}}, {[:clear], {0, 0, 0}}]
    assert green in 127..129 and red in if(missing == [], do: 126..128, else: 0..0)
    assert Vole.set(:over, clear: false) == {:ok, []}
    # `rect/1` of the new window is the same.
    wait(fn -> look.() |> elem(0) == {0, 0, 0} end)
  end

  @tag skip: @only_windows
  test "a window of Windows that is gone holds up nothing" do
    vole = start()
    open(:two)
    old = hwnd(:two)
    each = [title: "a", at: {1, 2}, size: {300, 200}, min: {1, 1}, max: {900, 900}, state: :fullscreen, screen: "no", on_top: true, frame: false, attention: true, cursor: {1, 1, "rgba", {0, 0}}, icon: {1, 1, "rgba"}]
    opts = Map.new(each)
    # Its first frame goes out before that.
    Process.sleep(200)
    # The program and `Vole` do not know it yet.
    :ok = Door.window_post(old, 0x8001, 0, 0)
    wait(fn -> int("IsWindow", [old]) == 0 end)
    assert Vole.Window.Windows.change(old, opts, %{opts: opts, focused: nil, tops: []}) == nil and Vole.Window.Windows.missing(old, opts, opts) == []
    assert Vole.set(:main, title: "still here", size: {420, 320}) == {:ok, []}
    assert title(hwnd(:main)) == "still here" and size(:main) == {420, 320}
    # A new device gives no surface for it, and the other window comes back without it.
    Vole.TestSetup.lose()
    :ok = Vole.show([{:rect, 0, 0, 420, 320, fill: "00ff00"}])
    assert_receive {:vole, :new_card}, 15_000
    assert {420, 320, <<0, 255, 0, _::binary>>} = Vole.read()
    assert GenServer.whereis(Vole) == vole
  end

  # What Windows says about a window. The calls wait for its thread.
  defp call(name, args, bytes \\ "", library \\ "user32") do
    {calls, block, places} = Vole.Window.Windows.layout(Door.symbol(library, name), args, bytes)
    {<<result::little-64>>, block} = Door.play(calls, block, places)
    {result, binary_part(block, length(args) * 8, byte_size(bytes))}
  end
  defp int(name, args), do: elem(call(name, args), 0) &&& 0xFFFFFFFF
  defp title(hwnd) do
    {n, text} = call("GetWindowTextW", [hwnd, {:at, 0}, 100], <<0::1600>>)
    :unicode.characters_to_binary(binary_part(text, 0, 2 * (n &&& 0xFFFFFFFF)), {:utf16, :little})
  end
  defp rect(hwnd, name \\ "GetWindowRect"), do: sides(elem(call(name, [hwnd, {:at, 0}], <<0::128>>), 1))
  defp sides(<<l::little-signed-32, t::little-signed-32, r::little-signed-32, b::little-signed-32>>), do: {l, t, r - l, b - t}
  defp wide({_, _, w, h}), do: {w, h}
  # The last 16 of the 44 bytes of WINDOWPLACEMENT, that count from the free part of the monitor.
  defp normal(hwnd) do
    {_, <<_::binary-28, rect::binary>>} = call("GetWindowPlacement", [hwnd, {:at, 0}], <<44::little-32, 0::320>>)
    sides(rect)
  end
  defp state(hwnd, all) do
    cond do
      int("IsIconic", [hwnd]) != 0 -> :minimized
      rect(hwnd) == all -> :fullscreen
      int("IsZoomed", [hwnd]) != 0 -> :maximized
      true -> :normal
    end
  end
  # WM_GETICON: the small and the large one.
  defp icons(hwnd), do: for(large <- [0, 1], do: elem(call("SendMessageW", [hwnd, 0x7F, large, 0]), 0))
  # ICONINFO is 1 for an icon, the tip, and two bitmaps that the caller deletes. BITMAP has the size at 4 of 32 bytes. The colors begin with the first row here. nil: the handle ended.
  defp image(handle) do
    {ok, <<icon::little-32, x::little-32, y::little-32, _::32, mask::little-64, colors::little-64>>} = call("GetIconInfo", [handle, {:at, 0}], <<0::256>>)
    if (ok &&& 0xFFFFFFFF) != 0 do
      {_, <<_::32, w::little-32, h::little-32, _::binary>>} = call("GetObjectW", [colors, 32, {:at, 0}], <<0::256>>, "gdi32")
      {_, bits} = call("GetBitmapBits", [colors, w * h * 4, {:at, 0}], <<0::size(w * h * 32)>>, "gdi32")
      for bitmap <- [mask, colors], do: call("DeleteObject", [bitmap], "", "gdi32")
      {icon, {x, y}, {w, h}, for(<<b, g, r, _ <- bits>>, into: "", do: <<r, g, b>>)}
    end
  end
  # WM_GETMINMAXINFO: the limits are at 24 and 32 of 40 bytes, with the frame when the window has one.
  defp limits(hwnd, frame \\ true) do
    {_, <<_::192, w::little-32, h::little-32, most_w::little-32, most_h::little-32>>} = call("SendMessageW", [hwnd, 0x24, 0, {:at, 0}], <<0::320>>)
    {fw, fh} = if(frame, do: with_frame({0, 0}, hwnd), else: {0, 0})
    {{w - fw, h - fh}, {most_w - fw, most_h - fh}}
  end
  defp with_frame({w, h}, hwnd) do
    args = [{:at, 0}, int("GetWindowLongPtrW", [hwnd, -16]), 0, int("GetWindowLongPtrW", [hwnd, -20]), int("GetDpiForWindow", [hwnd])]
    {_, _, fw, fh} = sides(elem(call("AdjustWindowRectExForDpi", args, <<0::128>>), 1))
    {w + fw, h + fh}
  end
  # The monitor of the test: all of it, its free part, and its name. MONITORINFOEXW is MONITORINFO and 32 letters.
  defp monitor do
    [x, y, w, h] = System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)
    {monitor, _} = call("MonitorFromRect", [{:at, 0}, 2], <<x::little-signed-32, y::little-signed-32, x + w::little-signed-32, y + h::little-signed-32>>)
    {_, <<_::32, all::binary-16, work::binary-16, _::32, name::binary-64>>} = call("GetMonitorInfoW", [monitor, {:at, 0}], <<104::little-32, 0::800>>)
    {sides(all), sides(work), name |> :unicode.characters_to_binary({:utf16, :little}) |> String.split("\0") |> hd()}
  end
  defp not_in_front, do: refute(elem(call("GetForegroundWindow", [0]), 0) in for({_, w} <- windows(), do: w.hwnd))

  # The requests for the windows of Wayland during `work`.
  defp traced(work) do
    :erlang.trace_pattern({Door, :wayland, 4}, true, [])
    :erlang.trace(:all, true, [:call])
    work.()
    :erlang.trace(:all, false, [:call])
    requests()
  end
  defp requests, do: (receive do {:trace, _, :call, {_, _, [hwnd, _, name, args]}} -> [{hwnd, name, args} | requests()] after 100 -> [] end)
end
