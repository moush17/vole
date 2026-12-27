Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/compositor.ex", __DIR__)

defmodule Vole.ScaleTest do
  # Without a compositor only the pictures and the border run. With `VOLE_SCREEN`, as in vole_test.exs, and a compositor, a window hears of other scales as a compositor says them.
  use ExUnit.Case
  alias Vole.{Drawing, Units}

  @window System.get_env("WAYLAND_DISPLAY") != nil and System.get_env("VOLE_SCREEN") != nil

  # The same form with all numbers times k.
  defp form(k) do
    layout = Vole.Text.layout("A layout that wraps, with some words in it.", size: 14 * k, width: 130 * k)
    [{:rect, 0, 0, 240 * k, 180 * k, fill: "f1ece0"}, {:rect, 10 * k, 10 * k, 100 * k, 40 * k, fill: "c0392b", radius: 6 * k},
     {:line, {10 * k, 60 * k}, {200 * k, 60 * k}, 1 * k, "2b2118"}, {:text, 12 * k, 36 * k, 16 * k, "ffffff", "Hello", []},
     {:layout, 12 * k, 70 * k, layout, "2b2118", []}, {:rect, 80 * k, 72 * k, 1 * k, 16 * k, fill: "2040c0"},
     {:text, 12 * k, 160 * k, 18 * k, {:gradient, {:line, {0, 0}, {120 * k, 0}}, [{0, "c0392b"}, {1, "2040c0"}], []}, "Gradient", []},
     {:group, [at: {130 * k, 100 * k}, clip: {:rect, 0, 0, 80 * k, 50 * k}], [{:circle, 30 * k, 30 * k, 28 * k, fill: "27ae60"}, {:text, 4 * k, 30 * k, 13 * k, "2b2118", "In a group", []}]}]
  end
  defp picture(items, k, opts) do
    size = {round(240 * k), round(180 * k)}
    # A number, because the words of a test about two unequal pictures take more than 1 GB.
    Vole.ask({:picture, Drawing.make(items, [size: size] ++ opts), size, {:bgra8, {0.0, 0.0, 0.0, 0.0}}}) |> :erlang.term_to_binary() |> :erlang.md5()
  end

  setup_all do
    Vole.TestSetup.no_demo()
    {:ok, supervisor} = Supervisor.start_link([], strategy: :one_for_one)
    {:ok, _} = Vole.open([supervisor: supervisor, size: {240, 180}] ++ if(@window, do: [scale: true], else: [window: false, scale: 1.5]))
    :ok
  end
  setup do: Vole.subscribe()

  test "a picture with a scale is the one with larger numbers" do
    for k <- [1.25, 1.5, 2], do: assert(picture(form(1), k, scale: k) == picture(form(k), k, []))
  end

  test "a text that stands around its place or ends there" do
    words = fn k, aligns ->
      fade = {:gradient, {:line, {60 * k, 0}, {180 * k, 0}}, [{0, "c0392b"}, {1, "2040c0"}], []}
      [{:rect, 0, 0, 240 * k, 180 * k, fill: "f1ece0"} |
        for({align, i} <- Enum.with_index(aligns), {color, x, y} <- [{"2b2118", 121, 30}, {fade, 200, 50}], do: {:text, x * k, (y + 40 * i) * k, 15 * k, color, "Around it", align: align})] ++
        [{:group, [at: {20 * k, 120 * k}, clip: {:rect, 0, 0, 90 * k, 50 * k}], [{:text, 60 * k, 30 * k, 13 * k, "2b2118", "In a group", align: hd(aligns)}]}]
    end
    for k <- [1.25, 1.5, 2], aligns <- [[:center, :right], [:right, :center]], do: assert(picture(words.(1, aligns), k, scale: k) == picture(words.(k, aligns), k, []))
    assert picture(words.(1, [:center]), 1.5, scale: 1.5) != picture(words.(1, [:right]), 1.5, scale: 1.5)
  end

  test "a text that is too large only in pixels" do
    # Both have the font of the system.
    large = Vole.Text.layout("Hi", size: 800)
    {x, y} = Drawing.beside(large, :start, {5, 170})
    for k <- [1.5, 2], do: assert(picture([{:text, 5, 170, 800, "2b2118", "Hi", []}], k, scale: k) == picture([{:layout, x, y, large, "2b2118", []}], k, scale: k))
    assert_raise ArgumentError, ~r/not an item/, fn -> Drawing.make([{:text, 5, 170, 1001, "2b2118", "Hi", []}], scale: 1.5) end
  end

  test "sizes and places go out as they came in" do
    for k <- [1, 1.25, 1.5, 1.75, 2, 2.25], w <- 1..300, do: assert(Units.out(Units.into({w, w}, k), k) == {w, w})
    # A press on each pixel that is whole in an item hits this item.
    for k <- [1.25, 1.5, 2], n <- 0..20 do
      for x <- ceil(30 * n * k)..(floor(30 * (n + 1) * k) - 1) do
        {:mouse, :down, :left, at, 0} = Units.event({:mouse, :down, :left, x, 0}, k)
        assert div(at, 30) == n
      end
    end
    assert Units.event({:drop, :over, 150, 30, [:text]}, 1.5) == {:drop, :over, 100, 20, [:text]}
    assert Units.event({:touch, :down, 3, 150, 30}, 1.5) == {:touch, :down, 3, 100, 20}
    assert Units.event({:wheel, :up_down, 1.0}, 1.5) == {:wheel, :up_down, 1.0}
  end

  test "a layout in many items goes to Vole one time" do
    layout = Vole.Text.layout(Enum.map_join(1..200, "\n", &"Row #{&1}"), size: 12)
    :ok = Vole.show(for(i <- 0..199, do: {:layout, 10, 5, layout, "2b2118", rows: i..i}))
    [{_, _, _, drawing}] = :ets.lookup(Vole, {:pic, :main, self()})
    assert :erts_debug.flat_size(drawing) < 3 * :erts_debug.flat_size(layout)
  end

  test "the options of a window in pixels" do
    # 0 is no limit, and the place on the desktop has pixels already.
    assert Units.into(%{size: {320, 241}, min: {201, 0}, max: {0, 401}, at: {-7, 31}, title: "a"}, 1.5) == %{size: {480, 362}, min: {302, 0}, max: {0, 602}, at: {-7, 31}, title: "a"}
    # The rectangle of a popup is in units.
    assert Units.into(%{at: {10, 20, 31, 11}}, 1.5).at == {15, 30, 47, 17}
  end

  test "the place that a window of Windows comes back to has the same units at another scale" do
    # The frames of a window at 100 % and at 150 %, around an inside of 321 x 241 units.
    {small, large} = {{-8, -31, 8, 8}, {-11, -45, 11, 11}}
    {before, later} = {{100, 50, 100 + 321 + 16, 50 + 241 + 39}, {100, 50, 100 + 482 + 22, 50 + 362 + 56}}
    assert Vole.Window.Windows.rescaled(before, {96, small}, {144, large}) == later
    assert Vole.Window.Windows.rescaled(later, {144, large}, {96, small}) == before
    none = {0, 0, 0, 0}
    assert Vole.Window.Windows.rescaled({-5, 0, 315, 240}, {96, none}, {144, none}) == {-5, 0, 475, 360}
  end

  test "the tree of a reader has pixels" do
    layout = Vole.Text.layout("Hello", size: 16)
    tree = {:window, :root, "w", [], [{:text_field, :a, "a", [box: {10, 20, 31, 10}, layout: {10, 20, layout}, selection: {0, 0}]}]}
    assert {:window, :root, "w", [], [{:text_field, :a, "a", opts}]} = Units.tree(tree, 1.5)
    assert opts[:box] == {15, 30, 47, 15}
    assert {15.0, 30.0, large} = opts[:layout]
    assert_in_delta elem(Vole.Text.size(large), 0), elem(Vole.Text.size(Vole.Text.layout("Hello", size: 24)), 0), 0.001
  end

  if @window do
    # The real compositor says its own scale first.
    defp hears(name, k), do: (Process.sleep(300); send(Vole, {:window, Vole.Names.handle(name), 0x8005, round(k * 120), 0}))
    defp sync, do: :sys.get_state(Vole)
    defp drain, do: (receive do m when elem(m, 0) == :vole -> drain() after 0 -> :ok end)

    test "a window that comes to another scale has its pictures, places and event" do
      Vole.show(form(1))
      hears(:main, 1.5)
      assert_receive {:vole, {:factor, 1.5}}, 5000
      # The helper makes the picture again without the program.
      assert Enum.any?(1..100, fn _ -> Process.sleep(20); sync().windows.main.grows |> Enum.all?(fn {_, {_, _, job}} -> not Process.alive?(job) end) end)
      {w, h, now} = Vole.read()
      Vole.show([])
      Vole.show(form(1))
      assert {w, h, now} == Vole.read()
      drain()
      send(Vole, {:window, Vole.Names.handle(:main), 0x0201, 0, 45 * 65536 + 150})
      assert_receive {:vole, {:mouse, :down, :left, 100, 30}}, 5000
    end

    test "a second window has its own scale, and a popup that of the window under it" do
      {:ok, :two, _} = Vole.window(:two, size: {100, 80}, scale: true)
      {:ok, :plain, _} = Vole.window(:plain, size: {100, 80})
      hears(:two, 2)
      hears(:plain, 2)
      assert_receive {:vole, :two, {:factor, 2.0}}, 5000
      assert_receive {:vole, :plain, {:scale, 2.0}}, 5000
      assert {sync().windows.two.units, sync().windows.plain.units} == {2.0, nil}
      assert_raise ArgumentError, ~r/scale: of an open window/, fn -> Vole.window(:two, scale: false) end
      for name <- [:two, :plain], do: Vole.close(name)
    end
  else
    test "a picture without a window" do
      Vole.show(form(1))
      assert_receive {:vole, {:size, 240, 180}}
      assert {360, 270, _} = Vole.read()
    end
  end

  test "wrong values" do
    assert_raise ArgumentError, ~r/scale: is true or false/, fn -> Vole.window(:wrong, scale: 2) end
  end
end

defmodule Vole.ScaleWindowTest do
  # A whole `Vole` in a BEAM of its own with the made-up compositor, so the test says the scale of the screen at the moment that it wants.
  use ExUnit.Case
  alias VoleTest.Compositor, as: Server

  # The program in that BEAM. It has the windows and hears their events.
  {:module, client, code, _} = defmodule Client do
    def start do
      from = self()
      spawn(fn ->
        Process.register(self(), :program)
        # The reports of a crash that the test wants.
        :logger.set_primary_config(:level, :none)
        {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
        send(from, :started)
        loop([])
      end)
      receive do :started -> :ok end
    end
    def run(m, f, a), do: ask({m, f, a})
    def events, do: ask(:events)
    def crash, do: Process.exit(Process.whereis(Vole), :kill)
    def lose, do: :ok = Vole.Vk.Door.test_lost(:ets.lookup_element(Vole, :window, 2))
    # No helper makes a picture again, and no frame waits.
    def quiet? do
      main = :sys.get_state(Vole).windows.main
      Enum.all?(main.grows, fn {_, {_, _, job}} -> not Process.alive?(job) end) and not :sys.get_state(Vole).windows.main.dirty and Process.info(Process.whereis(Vole), :message_queue_len) == {:message_queue_len, 0}
    end
    defp ask(what) do
      send(:program, {:ask, self(), what})
      receive do {:answer, answer} -> answer end
    end
    defp loop(events) do
      receive do
        {:ask, from, :events} -> send(from, {:answer, Enum.reverse(events)}); loop([])
        {:ask, from, {m, f, a}} -> send(from, {:answer, try do apply(m, f, a) rescue e -> e catch kind, why -> {kind, why} end}); loop(events)
        event when elem(event, 0) == :vole -> loop([event | events])
        _ -> loop(events)
      end
    end
  end
  @client {client, code}
  @globals [{"wl_compositor", 6}, {"wl_shm", 1}, {"xdg_wm_base", 6}, {"wl_seat", 9}, {"zxdg_decoration_manager_v1", 1}, {"wp_viewporter", 1}, {"wp_fractional_scale_manager_v1", 1}, {"zwp_text_input_manager_v3", 1}]
  @skip Vole.TestSetup.skip() || (:os.type() != {:unix, :linux} && "the made-up compositor is for Wayland")
  @moduletag skip: @skip

  # `scale` is what the compositor says before the first size, x 120.
  defp start(scale, opts) do
    folder = Path.join(System.tmp_dir!(), "vole-scale-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)
    server = Server.start(Path.join(folder, "w"), @globals, draws: true, scale: scale)
    peer = Server.Peer.start(@client, folder, "w")
    :ok = :peer.call(peer, Client, :start, [])
    font = Path.join(__DIR__, "fonts/DejaVuSans.ttf")
    {:ok, _} = vole(peer, :open, [[supervisor: Demo, size: {320, 240}, fonts: %{reg: font, bold: font}] ++ opts])
    %{folder: folder, server: server, peer: peer}
  end
  defp vole(peer, call, args), do: :peer.call(peer, Client, :run, [Vole, call, args], 20_000)
  # To all windows.
  defp says(server, scale), do: for(id <- Server.objects(server, "wp_fractional_scale_v1"), do: Server.event(server, {"wp_fractional_scale_v1", id}, "preferred_scale", [scale]))
  # All events up to `last`, and those that wait then.
  defp events(peer, last, all \\ [], tries \\ 250) do
    all = all ++ :peer.call(peer, Client, :events, [])
    cond do
      last in all -> all
      tries == 0 -> flunk("#{inspect(last)} did not come: #{inspect(all)}")
      true -> Process.sleep(20); events(peer, last, all, tries - 1)
    end
  end
  # The requests of this program are all here then, and nobody reads them.
  defp stop(peer) do
    :peer.stop(peer)
    assert_receive :client_ended, 5000
    drain()
  end
  defp drain, do: (receive do {:request, _, _, _} -> drain() after 0 -> :ok end)
  # The arguments of each request with this name up to now.
  defp asked(name, all \\ []), do: (receive do {:request, _, ^name, args} -> asked(name, [args | all]) after 0 -> Enum.reverse(all) end)
  # The size of the surface in units with each picture that went to the compositor.
  defp sizes(at \\ nil, all \\ []) do
    receive do
      {:request, "wp_viewport", "set_destination", size} -> sizes(size, all)
      {:request, "wl_surface", "commit", _} -> sizes(at, if(at, do: [at | all], else: all))
    after
      0 -> all |> Enum.reverse() |> Enum.uniq()
    end
  end
  @form [{:rect, 0, 0, 320, 240, fill: "f1ece0"}, {:rect, 10, 10, 101, 41, fill: "c0392b"}, {:text, 12, 90, 16, "2b2118", "Hello", []}]

  test "a window keeps its size in units, with the scale before its first size and after it" do
    %{peer: peer} = start(180, scale: true)
    assert events(peer, {:vole, {:factor, 1.5}}) == [vole: {:size, 320, 240}, vole: {:factor, 1.5}]
    :ok = vole(peer, :show, [@form])
    assert {480, 360, _} = vole(peer, :read, [])
    assert sizes() == [[320, 240]]
    # A second window has its images right after it opens.
    assert {:ok, :two, []} = vole(peer, :window, [:two, [size: {101, 81}, scale: true]])
    assert events(peer, {:vole, :two, {:factor, 1.5}}) == [{:vole, :two, {:size, 101, 81}}, {:vole, :two, {:factor, 1.5}}]
    :ok = vole(peer, :show, [@form, [window: :two]])
    assert {152, 122, _} = vole(peer, :read, [[window: :two]])
    assert sizes() -- [[320, 240]] == [[101, 81]]
    # It opens again for this change, with the size of now.
    assert {:ok, _} = vole(peer, :set, [:two, [clear: true]])
    assert {:vole, :two, {:size, 101, 81}} in events(peer, {:vole, :two, {:factor, 1.5}})
    stop(peer)

    %{peer: peer, server: server} = start(nil, scale: true)
    assert events(peer, {:vole, {:factor, 1.0}}) == [vole: {:size, 320, 240}, vole: {:factor, 1.0}]
    :ok = vole(peer, :show, [@form])
    assert {320, 240, _} = vole(peer, :read, [])
    says(server, 180)
    assert events(peer, {:vole, {:size, 320, 240}}) == [vole: {:factor, 1.5}, vole: {:size, 320, 240}]
    assert {480, 360, _} = vole(peer, :read, [])
    assert sizes() == [[320, 240]]
    :peer.stop(peer)
  end

  # The picture that `Vole` made again is the one of a new `show/2`.
  defp same(peer, form, size) do
    assert Enum.any?(1..250, fn _ -> Process.sleep(20); :peer.call(peer, Client, :quiet?, []) end)
    {w, h, _} = now = vole(peer, :read, [])
    :ok = vole(peer, :show, [[]])
    :ok = vole(peer, :show, [form])
    alike = now == vole(peer, :read, [])
    assert {{w, h}, alike} == {size, true}
  end

  defp fills(w, h, serial), do: [{"xdg_toplevel", "configure", [w, h, <<2::native-32>>]}, {"xdg_surface", "configure", [serial]}]

  test "text down to the lower edge, on a larger scale and then in a higher window" do
    %{peer: peer, server: server} = start(nil, scale: true)
    # Only a layout leaves out the rows below the window.
    layout = :peer.call(peer, Vole.Text, :layout, [Enum.map_join(1..50, "\n", &"Row #{&1}"), [size: 12]])
    form = @form ++ [{:layout, 130, 10, layout, "2b2118", []}]
    :ok = vole(peer, :show, [form])
    says(server, 240)
    events(peer, {:vole, {:size, 320, 240}})
    same(peer, form, {640, 480})
    says(server, 180)
    events(peer, {:vole, {:factor, 1.5}})
    # The program shows nothing again after either.
    assert Enum.any?(1..250, fn _ -> Process.sleep(20); :peer.call(peer, Client, :quiet?, []) end)
    Server.events(server, fills(320, 600, 2))
    events(peer, {:vole, {:size, 320, 600}})
    same(peer, form, {480, 900})
    :peer.stop(peer)
  end

  test "a picture with a photo has the new scale" do
    %{peer: peer, server: server} = start(nil, scale: true)
    photo = :peer.call(peer, Client, :run, [Vole.Card, :image, [{2, 2, <<255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255>>}]])
    form = @form ++ [{:image, 200, 100, 64, 64, photo, []}, {:rect, 20, 150, 60, 60, fill: {:image, photo, []}}]
    :ok = vole(peer, :show, [form])
    says(server, 180)
    events(peer, {:vole, {:size, 320, 240}})
    same(peer, form, {480, 360})
    :peer.stop(peer)
  end

  test "a scale that comes and goes while a picture is made again" do
    %{peer: peer, server: server} = start(180, scale: true)
    form = @form ++ for(i <- 1..6000, do: {:text, rem(i, 300), rem(i * 7, 240), 9, "2b2118", "#{i}", []})
    :ok = vole(peer, :show, [form])
    events(peer, {:vole, {:factor, 1.5}})
    says(server, 240)
    says(server, 180)
    all = events(peer, {:vole, {:factor, 1.5}})
    assert {:vole, {:factor, 2.0}} in all
    same(peer, form, {480, 360})
    :peer.stop(peer)
  end

  test "a full screen with the same pixels and another scale has another size in units" do
    %{peer: peer, server: server} = start(180, scale: true)
    events(peer, {:vole, {:factor, 1.5}})
    Server.events(server, fills(960, 720, 2))
    events(peer, {:vole, {:size, 960, 720}})
    :ok = vole(peer, :show, [@form])
    Server.events(server, [{"wp_fractional_scale_v1", "preferred_scale", [120]} | fills(1440, 1080, 3)])
    all = events(peer, {:vole, {:size, 1440, 1080}})
    assert hd(all) == {:vole, {:factor, 1.0}}
    # The next `show/2` and `access/3` take the scale from here.
    assert [{_, {1440, 1080}, 1.0}] = :peer.call(peer, :ets, :lookup, [Vole, {:size, :main}])
    same(peer, @form, {1440, 1080})
    :peer.stop(peer)
  end

  # The requests of an earlier change come before the title.
  defp limits(peer) do
    title = "#{System.unique_integer([:positive])}"
    {:ok, []} = vole(peer, :set, [:main, [title: title]])
    assert_receive {:request, "xdg_toplevel", "set_title", [^title]}, 5000
    {Enum.uniq(asked("set_min_size")), Enum.uniq(asked("set_max_size")) -- [[0, 0]]}
  end

  test "the limits of a window stay the same in units, and those of a plain one in pixels" do
    %{peer: peer, server: server} = start(180, scale: true, min: {200, 151}, max: {601, 450})
    events(peer, {:vole, {:factor, 1.5}})
    for scale <- [150, 120, 240], do: (says(server, scale); events(peer, {:vole, {:factor, scale / 120}}))
    assert limits(peer) == {[[200, 151]], [[601, 450]]}
    # New ones, and a new size, while the window is open.
    :ok = vole(peer, :show, [@form])
    says(server, 180)
    events(peer, {:vole, {:size, 320, 240}})
    assert {:ok, []} = vole(peer, :set, [:main, [min: {211, 161}, max: {501, 401}, size: {401, 301}]])
    assert {:vole, {:size, 401, 301}} in events(peer, {:vole, {:size, 401, 301}})
    assert {602, 452, _} = vole(peer, :read, [])
    says(server, 120)
    events(peer, {:vole, {:size, 401, 301}})
    assert {401, 301, _} = vole(peer, :read, [])
    assert limits(peer) == {[[200, 151], [211, 161]], [[601, 450], [501, 401]]}
    assert sizes() == [[320, 240], [401, 301]]
    stop(peer)

    %{peer: peer, server: server} = start(180, min: {300, 150}, max: {600, 450})
    # The first ones can be from before `Vole` heard of the scale.
    {least, most} = limits(peer)
    assert {List.last(least), List.last(most)} == {[200, 100], [400, 300]}
    says(server, 120)
    assert events(peer, {:vole, {:scale, 1.0}}) -- [vole: {:scale, 1.0}, vole: {:size, 320, 240}] == []
    assert limits(peer) == {[[300, 150]], [[600, 450]]}
    :peer.stop(peer)
  end

  test "a popup and the caret are in units" do
    %{peer: peer, server: server} = start(nil, scale: true)
    says(server, 150)
    events(peer, {:vole, {:factor, 1.25}})
    # The compositor says no scale to a new popup here, so it has the one of the window under it.
    popup = fn name, scale ->
      job = Task.async(fn -> vole(peer, :window, [name, [popup: :main, at: {8, 20, 32, 12}, size: {33, 21}]]) end)
      assert_receive {:request, "xdg_positioner", "set_size", [33, 21]}, 5000
      assert_receive {:request, "xdg_positioner", "set_anchor_rect", [8, 20, 32, 12]}, 5000
      assert_receive {:request, "xdg_surface", "get_popup", _}, 5000
      Server.events(server, [{"xdg_popup", "configure", [8, 32, 33, 21]}, {"xdg_surface", "configure", [2]}])
      assert {:ok, ^name, []} = Task.await(job)
      assert events(peer, {:vole, name, {:factor, scale}}) |> Enum.filter(&(elem(&1, 1) == name)) == [{:vole, name, {:size, 33, 21}}, {:vole, name, {:factor, scale}}]
    end
    popup.(:menu, 1.25)
    :ok = vole(peer, :show, [@form, [window: :menu]])
    assert {41, 26, _} = vole(peer, :read, [[window: :menu]])
    says(server, 240)
    events(peer, {:vole, :menu, {:size, 33, 21}})
    assert {66, 42, _} = vole(peer, :read, [[window: :menu]])
    :ok = vole(peer, :close, [:menu])
    popup.(:other, 2.0)
    :ok = vole(peer, :close, [:other])

    Server.event(server, "wl_seat", "capabilities", [2])
    :ok = vole(peer, :typing, [:main, [before: "ab", caret: {32, 20, 4, 20}]])
    assert_receive {:request, "zwp_text_input_manager_v3", "get_text_input", _}, 5000
    [window] = Server.objects(server, "wl_surface")
    Server.event(server, "zwp_text_input_v3", "enter", [window])
    assert_receive {:request, "zwp_text_input_v3", "enable", []}, 5000
    assert_receive {:request, "zwp_text_input_v3", "set_cursor_rectangle", [32, 20, 4, 20]}, 5000
    # The window gets the keyboard back on a screen with another scale, and the program did not give its caret again.
    for scale <- [180, 120, 150] do
      says(server, scale)
      events(peer, {:vole, {:factor, scale / 120}})
      Server.event(server, "zwp_text_input_v3", "leave", [window])
      Server.event(server, "zwp_text_input_v3", "enter", [window])
      assert_receive {:request, "zwp_text_input_v3", "enable", []}, 5000
      assert_receive {:request, "zwp_text_input_v3", "set_cursor_rectangle", [32, 20, 4, 20]}, 5000
    end
    assert Enum.uniq(asked("set_cursor_rectangle")) -- [[32, 20, 4, 20]] == []
    :peer.stop(peer)
  end

  test "after a crash and after a lost card, the picture is the one of a new show at the scale of now" do
    %{peer: peer, folder: folder} = start(180, scale: true)
    layout = :peer.call(peer, Vole.Text, :layout, ["A layout that wraps, with some words in it.", [size: 14, width: 130]])
    form = @form ++ [{:layout, 120, 70, layout, "2b2118", []}]
    :ok = vole(peer, :show, [form])
    events(peer, {:vole, {:factor, 1.5}})
    # The next connection is to a compositor that says 200 %.
    File.rm!(Path.join(folder, "w"))
    server = Server.start(Path.join(folder, "w"), @globals, draws: true, scale: 240)
    :peer.call(peer, Client, :crash, [])
    assert events(peer, {:vole, {:factor, 2.0}}) -- [vole: {:size, 320, 240}] == [vole: :new_card, vole: {:factor, 2.0}]
    same(peer, form, {640, 480})

    # The scale comes while there are no images.
    :peer.call(peer, Client, :lose, [])
    says(server, 150)
    assert events(peer, {:vole, {:factor, 1.25}}) |> Enum.count(&match?({:vole, {:factor, _}}, &1)) == 1
    same(peer, form, {400, 300})

    # The scale changed while the program made its picture, so the table had the old one.
    [row] = :peer.call(peer, :ets, :lookup, [Vole, {:size, :main}])
    true = :peer.call(peer, :ets, :insert, [Vole, put_elem(row, 2, 2.0)])
    :ok = vole(peer, :show, [[]])
    :ok = vole(peer, :show, [form])
    true = :peer.call(peer, :ets, :insert, [Vole, row])
    same(peer, form, {400, 300})
    :peer.stop(peer)
  end
end
