# The names of the windows. The first tests have no window of the system: a second window with a name stands in the state, and its picture goes into an image.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Code.require_file("support/card_shaders.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule NamesTest.Mirror do
  use Vole.Shader
  alias Vole.Filter
  defshader :fragment, mirror(at :: Filter.At, values :: push(Filter.Values)), do: Filter.color(at, values, vec2(Filter.value(values, 0) - at.p.x, at.p.y))
end

defmodule Vole.NamesTest do
  use ExUnit.Case
  import VoleTest.Look
  alias Vole.Names
  @moduletag skip: Vole.TestSetup.skip()
  @white [{:rect, 0, 0, 100, 100, fill: "ffffff"}]
  # A name that means "each one" in a pattern of the table.
  @name :_

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    {:ok, vole} = Vole.open(supervisor: Demo, window: false, size: {100, 100}, layer: System.get_env("VOLE_LAYER") == "1")
    %{vole: vole}
  end

  # shortcut: `Vole.window/2` needs a window of the system, so this puts what it makes into the state.
  defp put(name, owner, more \\ %{}) do
    w = %{owner: owner, came: System.unique_integer([:monotonic]), opts: Map.merge(%{Names.start() | size: {100, 100}}, more)}
    :sys.replace_state(Vole, fn st ->
      Process.monitor(owner)
      put_in(st.windows[name], Map.merge(%{st.windows.main | chain: nil, orders: %{}, pics: %{}, scene: nil, to: MapSet.new([owner])}, w))
    end)
    Names.put(name, w)
    :ets.insert(Vole, {{:to, name, owner}})
    # The images of the window.
    :ok = Vole.scene(fn _ -> [] end, window: name)
    :ok = Vole.scene(nil, window: name)
  end
  defp windows, do: :sys.get_state(Vole).windows
  defp owner, do: spawn(fn -> Process.sleep(:infinity) end)
  defp white?({_, _, <<r, _, _, _, _::binary>>}), do: r == 255

  test "each call names its window, and a name that is not there raises in the caller", %{vole: vole} do
    for call <- [&Vole.show(@white, window: &1), &Vole.scene(nil, window: &1), &Vole.scene([{:render, []}], window: &1), &Vole.mouse(nil, window: &1), &Vole.read(window: &1), &Vole.log(window: &1),
          &Vole.subscribe(self(), window: &1), &Vole.close/1, &Vole.typing(&1, []), &Vole.accept(&1, :text)] do
      assert_raise ArgumentError, "there is no window {:no, 1}", fn -> call.({:no, 1}) end
    end
    put(@name, self())
    :ok = Vole.show(@white, window: @name)
    assert white?(Vole.read(window: @name)) and not white?(Vole.read())
    :ok = Vole.subscribe(self(), window: @name)
    assert_receive {:vole, @name, {:size, 100, 100}}
    assert_raise ArgumentError, "Vole.window had no log:", fn -> Vole.log(window: @name) end
    # The options are checked in the caller, and a program with no window opens none.
    for wrong <- [[title: 1], [title: <<255>>], [size: {0, 1}], [size: {1, 16385}], [at: 1], [focus: 1], [log: 5]], do: assert_raise(ArgumentError, ~r/, and not /, fn -> Vole.window(:b, wrong) end)
    assert_raise ArgumentError, fn -> Vole.window(:b, state: :normal) end
    menu = [popup: :main, at: {1, 2, 3, 4}]
    for wrong <- [[side: :below], menu ++ [parent: :main], menu ++ [side: :middle], [popup: :main, at: {1, 2}], [popup: :main, at: {1, 2, -3, 4}], [popup: :main, at: {1, 2, 3, 4.0}], [at: {1, 2, 3, 4}]],
      do: assert_raise(ArgumentError, fn -> Vole.window(:b, wrong) end)
    assert_raise ArgumentError, ~r/had window: false/, fn -> Vole.window(:b, menu) end
    assert_raise ArgumentError, ~r/window of Vole.open/, fn -> Vole.window(:main, title: "a") end
    assert_raise ArgumentError, ~r/had window: false/, fn -> Vole.window(:b, title: "a") end
    assert GenServer.whereis(Vole) == vole
  end

  test "only the owner closes a window, a child goes with its parent, and late messages do nothing", %{vole: vole} do
    other = owner()
    put(:a, self())
    put({:child, 1}, other, %{parent: :a})
    put(:c, other)
    :ok = Vole.subscribe(self(), window: {:child, 1})
    :ok = Vole.show(@white, window: :a)
    assert_raise ArgumentError, "the window belongs to another process", fn -> Vole.close(:c) end
    %{id: id, pics: pics} = windows().a
    mark = pics[self()].mark
    :ok = Vole.close(:a)
    assert Enum.sort(Map.keys(windows())) == [:c, :main]
    assert_receive {:vole, {:child, 1}, :closed}
    refute_received {:vole, :a, :closed}
    for m <- [{:draw, :a}, {:over, :a, self(), mark}, {:frame, :released, id, 0}, {:frame, :stopped, id, :VK_ERROR_DEVICE_LOST}, {:window, 12345, 0x10, 0, 0}], do: send(vole, m)
    assert Map.keys(windows()) |> length() == 2 and GenServer.whereis(Vole) == vole
    assert :ets.lookup(Vole, {:pic, :a, self()}) == [] and :ets.lookup(Vole, {:name, :a}) == [] and :ets.lookup(Vole, {:size, :a}) == []
  end

  test "a window ends with its owner, and a picture with the process that showed it" do
    owner = owner()
    put(:a, owner)
    guest = spawn(fn -> Vole.show(@white, window: :a); Process.sleep(:infinity) end)
    wait(fn -> map_size(windows().a.pics) == 1 end)
    Process.exit(guest, :kill)
    wait(fn -> windows().a.pics == %{} end)
    :ok = Vole.subscribe(self(), window: :a)
    Process.exit(owner, :kill)
    assert_receive {:vole, :a, :closed}, 5000
    assert Map.keys(windows()) == [:main]
  end

  # Its size is that of `:main`, so a new size of one of both would end the scene later.
  test "a pass of another window does not draw into :screen together with an image of the size of the screen" do
    put(:b, self())
    [image, depth, own] = [Vole.Card.image(:screen), Vole.Card.image(:screen, format: :depth), Vole.Card.image({100, 100})]
    for pass <- [{:render, [], to: [:screen, image]}, {:render, [], depth: depth}] do
      assert_raise ArgumentError, ~r/has the size of the window :main/, fn -> Vole.scene([pass], window: :b) end
      assert Vole.scene([pass]) == :ok
    end
    assert Vole.scene([{:render, [], to: image}, {:render, [], to: [:screen, own]}], window: :b) == :ok
  end

  # `{:drop, :over, ...}` stands before `:closed` in the mailbox of the program.
  test "accept/2 for a window that closed during a drag does nothing until the program knows it" do
    owner = owner()
    put(:a, owner)
    :ok = Vole.subscribe(self(), window: :a)
    Process.exit(owner, :kill)
    wait(fn -> not is_map_key(windows(), :a) end)
    assert Vole.accept(:a, :text) == :ok
    assert_received {:vole, :a, :closed}
    assert_raise ArgumentError, "there is no window :a", fn -> Vole.accept(:a, :text) end
  end

  test "the process that calls close/0 hears no end of a window, and other listeners do" do
    put(:a, self())
    put(:b, owner())
    me = self()
    spawn_link(fn -> :ok = Vole.subscribe(self(), window: :a); send(me, :ready); receive(do: ({:vole, :a, :closed} = m -> send(me, {:other, m}))) end)
    assert_receive :ready
    :ok = Vole.subscribe(self(), window: :b)
    :ok = Vole.close()
    assert_receive {:other, {:vole, :a, :closed}}
    refute_received {:vole, _, :closed}
  end

  test "what show/2 keeps for a window goes when the window is gone" do
    owner = owner()
    for n <- 1..3, do: (put({:w, n}, owner); :ok = Vole.show(@white, window: {:w, n}))
    put(:mine, self())
    for name <- [:mine, :main], do: :ok = Vole.show(@white, window: name)
    Process.exit(owner, :kill)
    wait(fn -> map_size(windows()) == 2 end)
    # There is no window of the system here, but the call looks at the names before that.
    assert_raise ArgumentError, fn -> Vole.window(:b, []) end
    kept = for {{module, {:show, name}}, _} when module in [Vole, Vole.Drawing, Vole.Letters] <- Process.get(), do: {module, name}
    assert Enum.sort(kept) == for(module <- [Vole, Vole.Drawing, Vole.Letters], name <- [:main, :mine], do: {module, name})
  end

  # Does this show/2 make a new picture?
  defp draws?(items, opts \\ []) do
    mark = fn -> get_in(windows(), [opts[:window] || :main, :pics, self(), :mark]) end
    old = mark.()
    :ok = Vole.show(items, opts)
    mark.() != old
  end
  defp first({_, _, <<r, g, b, _::binary>>}), do: {r, g, b}

  test "the same items draw nothing, and another picture, layer or size does" do
    font = Path.expand("fonts/DejaVuSans.ttf", __DIR__)
    line = fn -> Vole.Text.layout("one", font: elem(Vole.Text.font(font), 1), size: 14) end
    {a, b} = {line.(), line.()}
    items = fn layout -> [@white, {:layout, 5, 5, layout, "000000", []}] end
    assert draws?(items.(a)) and not draws?(items.(a)) and draws?(items.(b)) and not draws?(items.(b))
    assert draws?([]) and not draws?([]) and draws?(items.(b))
    assert draws?(items.(b), layer: 1) and not draws?(items.(b), layer: 1)
    # 1 and 1.0 are the same for ==.
    assert draws?(items.(b), layer: 1.0)
    # After an error the old picture stays, and the next call draws.
    assert_raise ArgumentError, fn -> Vole.show([{:rect, 0, 0, 1, 1, fill: "no"}], layer: 1.0) end
    assert draws?(items.(b), layer: 1.0) and white?(Vole.read())
    # What an open window with a new size writes.
    :ets.insert(Vole, {{:size, :main}, {100, 5000}})
    assert draws?(items.(b), layer: 1.0) and not draws?(items.(b), layer: 1.0)
  end

  test "the same items draw in a new window with the name of the old one, and each window and each process has its own" do
    put(:a, self())
    assert draws?(@white) and draws?(@white, window: :a) and not draws?(@white, window: :a) and not draws?(@white)
    assert Task.await(Task.async(fn -> draws?(@white) end))
    assert not draws?(@white)
    :ok = Vole.close(:a)
    put(:a, self())
    assert draws?(@white, window: :a) and white?(Vole.read(window: :a))
  end

  test "the same items after a lost card and after a crash", %{vole: vole} do
    :ok = Vole.show(@white)
    :ok = Vole.subscribe()
    send(vole, {:frame, :stopped, windows().main.id, :VK_ERROR_DEVICE_LOST})
    assert_receive {:vole, :new_card}, 10_000
    assert :ok = Vole.show(@white)
    assert white?(Vole.read())
    Process.exit(vole, :kill)
    assert_receive {:vole, :new_card}, 10_000
    assert draws?(@white) and white?(Vole.read()) and not draws?(@white)
  end

  test "an image, a buffer and a shader of the program draw with the same items" do
    pixels = fn color -> String.duplicate(color, 100) end
    image = Vole.Card.image({10, 10, pixels.(<<255, 0, 0, 255>>)})
    items = [{:image, 0, 0, 10, 10, image, []}]
    :ok = Vole.show(items)
    assert first(Vole.read()) == {255, 0, 0}
    :ok = Vole.Card.write(image, pixels.(<<0, 0, 255, 255>>))
    assert draws?(items) and first(Vole.read()) == {0, 0, 255}
    place = fn x -> for(n <- [x, 0, 0, 1], into: <<>>, do: <<n::float-little-32>>) end
    buffer = Vole.Card.buffer(place.(50))
    items = [{:many, {:rect, 0, 0, 10, 10, fill: "ffffff"}, {buffer, 1}, []}]
    assert draws?(items) and first(Vole.read()) == {0, 0, 0}
    :ok = Vole.Card.write(buffer, place.(0))
    assert draws?(items) and first(Vole.read()) == {255, 255, 255}
    items = [{:group, [filter: [{:shader, NamesTest.Mirror.mirror(), [20]}], clip: {:rect, 0, 0, 60, 60}], [{:circle, 10, 10, 5, fill: "ffffff"}]}]
    assert draws?(items) and draws?(items)
  end

  test "a motion goes on when the same items come again" do
    items = [{:move, {60, 0}, Vole.now() + 300_000, 400, [@white]}]
    assert draws?(items) and not draws?(items) and not white?(Vole.read())
    wait(fn -> white?(Vole.read()) end)
    assert not draws?(items) and white?(Vole.read())
  end

  test "what comes back after a crash: not a window whose owner or parent is gone" do
    dead = spawn(fn -> :ok end)
    wait(fn -> not Process.alive?(dead) end)
    for {name, owner, more} <- [{@name, self(), %{}}, {:child, self(), %{parent: @name}}, {:dead, dead, %{}}, {:orphan, self(), %{parent: :dead}}, {:menu, self(), %{popup: @name}}] do
      Names.put(name, %{owner: owner, came: System.unique_integer([:monotonic]), opts: Map.merge(Names.start(), more)})
      :ets.insert(Vole, {{:to, name, self()}})
    end
    assert Enum.sort(Map.keys(Names.kept())) == [@name, :child]
    assert_received {:vole, :dead, :closed}
    assert_received {:vole, :orphan, :closed}
    assert_received {:vole, :menu, :closed}
    refute_received {:vole, :child, :closed}
    assert length(:ets.match_object(Vole, {{:name, :_}, :_, :_, :_})) == 2
  end

  test "an image of the size of the screen has the size of :main, and two scenes of two sizes keep their targets" do
    size = fn size -> :sys.replace_state(Vole, &put_in(&1.opts[:size], size)) end
    targets = fn -> for {{:own, _, size, _, _, _}, o} <- :sys.get_state(Vole).card.own, into: %{}, do: {size, o.vk} end
    scene = fn name -> :ok = Vole.scene([{:render, [], depth: true, clear: {1.0, 1.0, 1.0, 1.0}}], window: name, live: [1.0]) end
    image = Vole.Card.image(:screen)
    size.({60, 40})
    put(:b, self())
    scene.(:b)
    assert {60, 40, _} = Vole.read(window: :b)
    assert {100, 100, _} = Vole.Card.read(image)
    size.({100, 100})
    scene.(:main)
    before = targets.()
    assert before |> Map.keys() |> Enum.sort() == [{60, 40}, {100, 100}]
    for name <- [:main, :b, :main, :b], do: Vole.read(window: name)
    assert targets.() == before
    # While :main is minimized, a new size of another window changes nothing.
    chain = :sys.get_state(Vole).windows.main.chain
    :sys.replace_state(Vole, &put_in(&1.windows.main.chain, nil))
    size.({30, 20})
    :ok = Vole.scene([{:render, [], depth: true}], window: :b)
    assert {100, 100, _} = Vole.Card.read(image)
    :sys.replace_state(Vole, &put_in(&1.windows.main.chain, chain))
    :ok = Vole.close(:b)
    assert targets.() |> Map.keys() == [{100, 100}]
    assert_raise ArgumentError, "there is no window :c", fn -> Vole.Card.times(window: :c) end
  end

  test "a list has a barrier for the lists of the other windows only when one of both writes what they share", %{vole: vole} do
    put(:b, self())
    [a, free] = for _ <- 1..2, do: Vole.Card.buffer(<<0::256>>)
    many = fn buffer -> [{:many, {:rect, 0, 0, 9, 9, fill: "ffffff"}, {buffer, 2}, []}] end
    write = [{:compute, Vole.CardShaders.Numbers.double(), groups: {1, 1, 1}, push: [a, 1], writes: [a]}, {:render, []}]
    for f <- [play: 1, play_each: 3], do: :erlang.trace_pattern({Vole.Vk.Call, elem(f, 0), elem(f, 1)}, true)
    # The number of the barriers of this kind in the new list of a window.
    barriers = fn name ->
      # A picture before it brings a list of its own.
      :sys.get_state(vole)
      :erlang.trace(vole, true, [:call])
      Vole.read(window: name)
      :erlang.trace(vole, false, [:call])
      Enum.count(played(), &match?({:vkCmdPipelineBarrier2, [_, %{pMemoryBarriers: [%{srcStageMask: [:VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT]}]}]}, &1))
    end
    :ok = Vole.scene(write)
    assert barriers.(:main) == 0
    :ok = Vole.show(many.(free), window: :b)
    assert {barriers.(:b), barriers.(:main)} == {0, 0}
    # One writes and the other reads, in both directions.
    :ok = Vole.show(many.(a), window: :b)
    assert {barriers.(:b), barriers.(:main)} == {2, 2}
    :ok = Vole.scene(nil)
    :ok = Vole.scene(write, window: :b)
    :ok = Vole.show([], window: :b)
    :ok = Vole.show(many.(a))
    assert {barriers.(:main), barriers.(:b)} == {2, 2}
    # Two that only read need none.
    :ok = Vole.scene(nil, window: :b)
    :ok = Vole.show(many.(a), window: :b)
    assert barriers.(:b) == 0 and barriers.(:main) == 0
  end
  defp played, do: receive(do: ({:trace, _, :call, {_, _, [calls | _]}} -> List.flatten(calls) ++ played()), after: (0 -> []))

  test "a lost card counts one time, and each listener hears it for its window", %{vole: vole} do
    put(:a, self())
    :ok = Vole.show(@white, window: :a)
    for {_, w} <- windows(), do: send(vole, {:frame, :stopped, w.id, :VK_ERROR_DEVICE_LOST})
    assert_receive {:vole, :a, :new_card}, 10_000
    assert_receive {:vole, :new_card}
    assert white?(Vole.read(window: :a)) and length(:ets.lookup_element(Vole, :losses, 2)) == 1
    log = ExUnit.CaptureLog.capture_log(fn -> Vole.close() end)
    refute log =~ "Vulkan's test layer"
    # This process closed it.
    refute_received {:vole, :a, :closed}
  end
end

# The place of a popup on Windows. On Linux the compositor finds it with the same rule.
defmodule Vole.PopupPlaceTest do
  use ExUnit.Case, async: true
  # The inside of the parent is at 100, 200 on a second screen, whose work area is 1000 x 700 and starts at 50, 100.
  defp place(at, side, size \\ {200, 120}), do: Vole.Screen.place(at, side, size, {100, 200, 400, 300}, {50, 100, 1050, 800})

  test "beside the rectangle, on each side" do
    assert for(side <- [:below, :above, :right, :left], do: place({210, 60, 40, 30}, side)) == [{310, 290}, {310, 140}, {350, 260}, {110, 260}]
  end

  test "with no room it goes to the other side, and then it slides" do
    # Up it has 110 lines and down 510, so 120 lines go down.
    assert place({10, 10, 40, 30}, :above) == {110, 240}
    assert place({10, 270, 40, 30}, :below, {200, 350}) == {110, 120}
    assert place({10, 10, 40, 30}, :left) == {150, 210}
    assert place({350, 10, 40, 30}, :right, {700, 120}) == {350, 210}
    # The other side has no room too, so it stays on its side and slides.
    assert place({10, 100, 40, 30}, :below, {200, 600}) == {110, 200}
    assert place({10, 100, 40, 30}, :above, {200, 600}) == {110, 100}
    # The other direction only slides.
    assert place({300, 10, 40, 30}, :below, {700, 120}) == {350, 240}
    assert place({10, 250, 40, 30}, :right, {200, 400}) == {150, 400}
    # One larger than the screen shows its start.
    assert place({0, 0, 10, 10}, :below, {2000, 2000}) == {50, 100}
  end

  test "in the corners of a screen with negative places" do
    screen = {-1920, -200, 0, 840}
    all = fn at, size, inside -> for(side <- [:below, :above, :right, :left], do: Vole.Screen.place(at, side, size, inside, screen)) end
    # The rectangle is at -50, 760, and the parent goes on over the right edge.
    assert all.({250, 260, 40, 30}, {200, 120}, {-300, 500, 400, 300}) == [{-200, 640}, {-200, 640}, {-250, 720}, {-250, 720}]
    # The rectangle is in the top left corner.
    assert all.({0, 0, 10, 10}, {200, 120}, {-1920, -200, 400, 300}) == [{-1920, -190}, {-1920, -190}, {-1910, -200}, {-1910, -200}]
    assert all.({250, 260, 40, 30}, {2000, 1100}, {-300, 500, 400, 300}) == List.duplicate({-1920, -200}, 4)
  end

  test "a rectangle outside of the parent counts as its nearest part" do
    assert place({-50, 10, 60, 30}, :below) == {100, 240}
    assert place({390, 290, 500, 500}, :below, {20, 20}) == {490, 500}
    assert place({900, 900, 0, 0}, :below, {20, 20}) == {499, 500}
  end
end

# The same with windows of the system. They need `VOLE_SCREEN`, as in vole_test.exs.
defmodule Vole.NamesWindowTest do
  use ExUnit.Case
  import VoleTest.Look
  import Bitwise
  alias Vole.{Names, Vk, Vk.Door}
  @moduletag skip: !System.get_env("VOLE_SCREEN") || Vole.TestSetup.skip()
  @windows match?({:win32, _}, :os.type())
  @white [{:rect, 0, 0, 2000, 2000, fill: "ffffff"}]
  @wave [{:wave, 0, 50, 100, "ffffff", []}]

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    {:ok, vole} = Vole.open([supervisor: Demo, size: {400, 300}, log: 20_000, layer: System.get_env("VOLE_LAYER") == "1"] ++ place(0))
    assert_receive {:vole, {:size, _, _}}
    %{vole: vole}
  end

  # The place of the window number `n`. No window takes the focus.
  defp place(n) do
    [x, y | _] = System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)
    [at: {x + 80 + 40 * n, y + 80 + 30 * n}, focus: false]
  end
  # Opens or changes a window of the calling process, and gives the size of its inside. On a screen with another scale, Windows says a wrong size before the right one.
  defp open(name, opts \\ []) do
    mailbox()
    opts = Keyword.merge([size: {320, 240}] ++ place(3), opts)
    {:ok, ^name, _} = Vole.window(name, opts)
    sized(name, if(@windows, do: opts[:size]))
  end
  defp sized(name, size), do: (receive do {:vole, ^name, {:size, w, h}} when size in [nil, {w, h}] -> {w, h} after 5000 -> flunk("no size") end)
  defp windows, do: :sys.get_state(Vole).windows
  defp hwnd(name), do: windows()[name].hwnd
  defp white?({_, _, <<r, _, _, _, _::binary>>}), do: r == 255
  defp mailbox, do: (receive do {:vole, _, _} = m -> [m | mailbox()]; {:vole, _} = m -> [m | mailbox()] after 0 -> [] end)
  # An owner that lives until the test ends it. It opens windows with these names.
  defp owner(names, opts) do
    me = self()
    owner = spawn(fn -> for(name <- names, do: open(name, opts)); send(me, :open); Process.sleep(:infinity) end)
    assert_receive :open, 15_000
    owner
  end

  # The person changes the size. The number `n` gives another one than `n - 1`.
  if @windows do
    defp person(name, n), do: Door.play(<<Door.symbol("user32", "SetWindowPos")::little-64, 7::little-32, 0::32>>, for(v <- [hwnd(name), 0, 0, 0, 330 + rem(n, 2) * 200, 260 + rem(n, 2) * 100, 0x16], into: <<>>, do: <<v::little-64>>), <<>>)
  else
    # The compositor has no person here, so the window asks for a part of the screen or for all of it.
    defp person(name, n) do
      hwnd = hwnd(name)
      ask = &(:ok = Door.wayland(hwnd, Door.wayland_objects(hwnd).toplevel, &1, &2))
      if rem(n, 2) == 1, do: (ask.("unset_fullscreen", []); ask.("set_maximized", [])), else: ask.("set_fullscreen", [nil])
    end
  end

  # What this program has: bytes of memory, and open files or handles.
  if @windows do
    defp used do
      {text, 0} = System.cmd("powershell", ["-NoProfile", "-Command", "$p = Get-Process -Id #{System.pid()}; '{0} {1}' -f $p.PrivateMemorySize64, $p.HandleCount"])
      [memory, files] = text |> String.split() |> Enum.map(&String.to_integer/1)
      %{memory: memory, files: files}
    end
  else
    defp used do
      [_, kb] = Regex.run(~r/RssAnon:\s+(\d+)/, File.read!("/proc/self/status"))
      %{memory: String.to_integer(kb) * 1024, files: length(File.ls!("/proc/self/fd"))}
    end
  end

  test "a second window opens, changes and closes, and only for its owner", %{vole: vole} do
    all = [title: "two", size: {320, 240}] ++ place(1)
    assert Vole.window(:two, all) == {:ok, :two, if(@windows, do: [], else: [:at, :focus])}
    {w, h} = sized(:two, if(@windows, do: {320, 240}))
    assert w in 200..320 and h in 150..240
    :ok = Vole.show(@white, window: :two)
    assert white?(Vole.read(window: :two)) and not white?(Vole.read())
    old = hwnd(:two)
    # With no new value, nothing happens.
    assert Vole.window(:two, title: "two") == {:ok, :two, []}
    assert hwnd(:two) == old
    assert Vole.window(:two, title: "other") == {:ok, :two, []}
    assert hwnd(:two) == old
    assert %{title: "other", size: {320, 240}} = windows().two.opts
    assert white?(Vole.read(window: :two))
    assert {more, _} = open(:two, size: {420, 240})
    assert more == w + 100
    # Only another parent opens it again. The size is that of the inside then.
    {:ok, :two, []} = Vole.window(:two, parent: :main)
    assert_receive {:vole, :two, {:size, 420, 240}}
    assert white?(Vole.read(window: :two))
    # And another `clear:`, also with `set/2`.
    for {change, n} <- [{fn on -> Vole.window(:two, clear: on) end, 2}, {fn on -> Vole.set(:two, clear: on) end, 1}], on <- [true, false] do
      # Its handle can be the old one.
      came = windows().two.came
      assert elem(change.(on), n) in [[], [:clear]]
      assert_receive {:vole, :two, {:size, 420, 240}}
      new = windows().two.came
      assert new > came and white?(Vole.read(window: :two))
      assert elem(change.(on), n) in [[], [:clear]]
      assert windows().two.came == new and windows().two.opts.clear == on
    end
    assert_raise ArgumentError, ~r/cannot belong to itself/, fn -> Vole.window(:two, parent: :two) end
    assert_raise ArgumentError, ~r/parent of the window is not there/, fn -> Vole.window(:three, parent: :no) end
    for call <- [fn -> Vole.window(:two, title: "b") end, fn -> Vole.close(:two) end] do
      assert %ArgumentError{message: "the window belongs to another process"} = Task.await(Task.async(fn -> catch_error(call.()) end))
    end
    :ok = Vole.close(:two)
    assert Map.keys(windows()) == [:main] and GenServer.whereis(Vole) == vole
    refute_received {:vole, :two, :closed}
  end

  test "a child has the size of its inside, opens again with its parent and ends with it" do
    open(:two)
    assert open(:kid, parent: :two, size: {200, 100}) == {200, 100}
    assert open({:kid, 2}, parent: :kid, size: {210, 90}) == {210, 90}
    :ok = Vole.show(@white, window: {:kid, 2})
    {:ok, :two, []} = Vole.window(:two, parent: :main)
    assert_receive {:vole, :kid, {:size, 200, 100}}
    assert_receive {:vole, {:kid, 2}, {:size, 210, 90}}
    assert white?(Vole.read(window: {:kid, 2}))
    mailbox()
    :ok = Vole.close(:two)
    assert Enum.sort(for {:vole, name, :closed} <- mailbox(), do: name) == [:kid, {:kid, 2}]
    assert Map.keys(windows()) == [:main]
  end

  test "64 windows, and all of an owner close when it ends", %{vole: vole} do
    owner = owner(1..63, size: {160, 120})
    assert_raise ArgumentError, "there are 64 windows, and Vole opens no more", fn -> Vole.window(:more, []) end
    assert map_size(windows()) == 64 and Enum.all?(windows(), fn {_, w} -> w.chain != nil end)
    :ok = Vole.subscribe(self(), window: 63)
    Process.exit(owner, :kill)
    assert_receive {:vole, 63, :closed}, 10_000
    assert Map.keys(windows()) == [:main]
    # The system closed them all, and said so.
    wait(fn -> :sys.get_state(Vole).route[:closing] == [] end)
    open(:more)
    assert GenServer.whereis(Vole) == vole
  end

  test "a crash of Vole: each window is there again, but not the one of a process that is gone", %{vole: vole} do
    size = open(:two, title: "two")
    open(:kid, parent: :two, size: {200, 100})
    owner = owner([:gone], [])
    :ok = Vole.subscribe(self(), window: :gone)
    :ok = Vole.show(@white, window: :two)
    mailbox()
    :sys.suspend(vole)
    Process.exit(owner, :kill)
    Process.exit(vole, :kill)
    for name <- [:two, :kid], do: assert_receive({:vole, ^name, :new_card}, 10_000)
    assert_receive {:vole, :new_card}
    assert_receive {:vole, :gone, :closed}
    new = windows()
    assert Enum.sort(Map.keys(new)) == [:kid, :main, :two] and Enum.all?(new, fn {_, w} -> w.hwnd != nil end)
    assert new.two.chain.size == size and new.kid.chain.size == {200, 100} and new.two.opts.title == "two"
    assert white?(Vole.read(window: :two)) and not white?(Vole.read())
    # The owner is still the owner.
    :ok = Vole.close(:two)
    assert_receive {:vole, :kid, :closed}
    assert Map.keys(windows()) == [:main]
  end

  test "a crash of Vole: a window that does not open again closes with its child, a picture that fails goes, and all else is there", %{vole: vole} do
    open(:bad)
    open(:kid, parent: :bad, size: {200, 100})
    open(:two)
    :ok = Vole.show(@white, window: :two)
    other = spawn(fn -> :ok = Vole.show(@white, window: :two, layer: 1); Process.sleep(:infinity) end)
    wait(fn -> map_size(windows().two.pics) == 2 end)
    mailbox()
    :sys.suspend(vole)
    # The system cannot open a window with this title, and no picture has such pieces.
    %{came: came, owner: me, opts: opts} = Names.kept().bad
    Names.put(:bad, %{came: came, owner: me, opts: %{opts | title: 1}})
    [{key, came, layer, drawing}] = :ets.lookup(Vole, {:pic, :two, other})
    :ets.insert(Vole, {key, came, layer, %{drawing | pieces: :none}})
    log = ExUnit.CaptureLog.capture_log(fn ->
      Process.exit(vole, :kill)
      assert_receive {:vole, :two, :new_card}, 10_000
    end)
    assert_receive {:vole, :new_card}
    assert Enum.sort(for {:vole, name, :closed} <- mailbox(), do: name) == [:bad, :kid]
    assert Enum.sort(Map.keys(windows())) == [:main, :two]
    assert Map.keys(windows().two.pics) == [self()] and white?(Vole.read(window: :two))
    assert :ets.lookup(Vole, key) == []
    assert log =~ "a window did not open again" and log =~ "a picture did not come back"
    Process.exit(other, :kill)
  end

  test "the events of a second window, and none after its end", %{vole: vole} do
    {w, h} = open(:two)
    old = hwnd(:two)
    person(:two, 1)
    assert_receive {:vole, :two, {:size, w2, h2}} when {w2, h2} != {w, h}, 5000
    wait(fn -> windows().two.chain.size == {w2, h2} end)
    # The person wants to close it. That is the word of the program.
    :ok = Door.window_post(old, 0x10, 0, 0)
    assert_receive {:vole, :two, :close}, 5000
    assert hwnd(:two) == old
    for _ <- 1..20, do: Door.window_post(old, 0x10, 0, 0)
    :ok = Vole.close(:two)
    mailbox()
    open(:two)
    send(vole, {:window, old, 0x5, 0, 0x00100010})
    wait(fn -> :sys.get_state(Vole).route[:closing] == [] end)
    refute_received {:vole, :two, :close}
    assert GenServer.whereis(Vole) == vole
  end

  test "a window that opens again has no focus and no mouse, and its listeners hear that", %{vole: vole} do
    open(:two)
    say(:two, 0x7)
    assert_receive {:vole, :two, {:focus, true}}
    # No test takes the real mouse.
    :sys.replace_state(vole, &put_in(&1.windows.two.mouse, self()))
    {:ok, :two, []} = Vole.window(:two, parent: :main)
    events = for {:vole, :two, {kind, _} = event} when kind in [:mouse, :focus] <- mailbox(), do: event
    # On Windows a window with `parent:` takes the focus when it opens, if the system lets it.
    real = if @windows, do: [[], [{:focus, true}]], else: [[]]
    assert events in for(r <- real, do: [{:mouse, :unlocked}, {:focus, false}] ++ r)
    # It has nothing now, so the next time says nothing.
    say(:two, 0x8)
    open(:next)
    mailbox()
    # This parent is younger.
    {:ok, :two, []} = Vole.window(:two, parent: :next)
    assert for({:vole, :two, {kind, _} = event} when kind in [:mouse, :focus] <- mailbox(), do: event) in real
  end

  # The compositor of the tests has no input method, so the state says that this window has one. `text` is the draft.
  if @windows do
    defp draft(hwnd, text), do: send(Vole, {:window, hwnd, 0x010F, 0x8, 0, {"", :unicode.characters_to_binary(text, :utf8, {:utf16, :little}), "", "", -1}})
  else
    defp draft(hwnd, text) do
      new = Vole.Typing.Wayland.new()
      :sys.replace_state(Vole, fn st ->
        {_, each} = st.route[Vole.Typing] || {nil, %{}}
        put_in(st.route[Vole.Typing], {%{Map.drop(new, Vole.Typing.Wayland.own() ++ [:window]) | input: 9, focus: hwnd}, Map.put_new(each, hwnd, %{Map.take(new, Vole.Typing.Wayland.own()) | opts: Vole.Typing.check([])})})
      end)
      for {name, args} <- [{"preedit_string", [text, 0, 0]}, {"done", [0]}], do: send(Vole, {:wayland, 9, "zwp_text_input_v3", name, args})
    end
  end
  defp known, do: :sys.get_state(Vole.Clipboard).sys.windows |> Enum.map(&if(is_tuple(&1), do: elem(&1, 0), else: &1)) |> Enum.sort()

  test "a draft and a drop go to the listeners of their window, and the clipboard knows each window, also after a crash" do
    open(:two)
    open(:kid, parent: :two, size: {200, 100})
    all = fn -> Enum.sort(for {_, w} <- windows(), do: w.hwnd) end
    assert known() == all.()
    me = self()
    other = spawn_link(fn -> :ok = Vole.subscribe(self(), window: :two); send(me, :ready); (fn f -> receive do {:vole, :two, {kind, _}} = m when kind in [:typing, :drop] -> send(me, {:other, m}) end; f.(f) end) |> then(& &1.(&1)) end)
    assert_receive :ready
    old = hwnd(:two)
    draft(old, "a")
    assert_receive {:vole, :two, {:typing, %{draft: "a"}}}
    assert_receive {:other, {:vole, :two, {:typing, %{draft: "a"}}}}
    draft(hwnd(:main), "b")
    assert_receive {:vole, {:typing, %{draft: "b"}}}
    send(Vole, {:window, old, :drop, {:drop, :leave}})
    assert_receive {:vole, :two, {:drop, :leave}}
    assert Vole.accept(:two, :text) == :ok

    # The window opens again: its draft ends, and nothing of the old one stays.
    {:ok, :two, []} = Vole.window(:two, parent: :main)
    assert_receive {:vole, :two, {:typing, %{draft: "", insert: ""}}}
    refute_received {:vole, {:typing, _}}
    assert known() == all.()
    if hwnd(:two) != old, do: assert(not is_map_key(elem(:sys.get_state(Vole).route[Vole.Typing], 1), old))
    pid = Process.whereis(Vole.Clipboard)
    Process.exit(pid, :kill)
    wait(fn -> Process.whereis(Vole.Clipboard) not in [nil, pid] end)
    assert known() == all.()
    assert :sys.get_state(Vole.Clipboard).sys.window == hwnd(:main)
    # The child goes too.
    Vole.close(:two)
    assert known() == [hwnd(:main)]
    assert :ets.match(Vole, {{:window, :_}, :"$1"}) == []
    Process.unlink(other)
    Process.exit(other, :kill)
  end

  test "an error while a window opens goes to the caller, and a card that is lost then comes back", %{vole: vole} do
    open(:old)
    open(:kid, parent: :old)
    calls = :persistent_term.get(Vk)
    :persistent_term.put(Vk, Map.put(calls, :vkCreateSwapchainKHR, Door.test_echo(4)))
    assert %{__exception__: true} = catch_error(Vole.window(:two, place(1)))
    assert Enum.sort(Map.keys(windows())) == [:kid, :main, :old]
    # A change that fails takes the window along, with its child.
    assert %{__exception__: true} = catch_error(Vole.window(:old, parent: :main))
    :persistent_term.put(Vk, calls)
    assert_receive {:vole, :kid, :closed}
    # The messages of the window that failed are dropped too.
    assert is_list(:sys.get_state(Vole).route[:closing])
    assert Map.keys(windows()) == [:main]
    # This card has no number, so the call for the new window finds a name with _LOST in it.
    lose = fn -> :sys.replace_state(Vole, fn st -> put_in(st.screen.card, :A_LOST) end) end
    lose.()
    open(:two)
    assert_receive {:vole, :new_card}
    assert GenServer.whereis(Vole) == vole
    # At the 4th loss `Vole` ends, also in this call.
    now = System.monotonic_time(:second)
    :ets.insert(Vole, {:losses, [now, now, now]})
    lose.()
    assert {{:shutdown, :device_lost_again_and_again}, _} = catch_exit(Vole.window(:three, place(1)))
    assert_receive {:vole, :two, :lost}
  end

  # The system does not know the window any more.
  defp gone(hwnd), do: wait(fn -> Door.window_post(hwnd, 0, 0, 0) != :ok end)

  test "a window closes also when the last message of an older one with its handle still waits" do
    open(:two)
    hwnd = hwnd(:two)
    :sys.replace_state(Vole, &put_in(&1.route[:closing], [hwnd]))
    :ok = Vole.close(:two)
    gone(hwnd)
    # Each of the two has its own last message.
    wait(fn -> :sys.get_state(Vole).route[:closing] == [hwnd] end)
  end

  test "at the 4th lost card, a window that opens in this moment closes too, and no name comes back with the next open/1" do
    open(:two)
    :ok = Vole.show(@white, window: :two)
    now = System.monotonic_time(:second)
    :ets.insert(Vole, {:losses, [now, now, now]})
    me = self()
    spawn_link(fn -> send(me, {:three, (fn f -> with(h when not is_integer(h) <- Names.handle(:three), do: f.(f)) end) |> then(& &1.(&1))}) end)
    # The window of the system is open when its images fail. The next start finds the real calls again.
    :persistent_term.put(Vk, Map.put(:persistent_term.get(Vk), :vkCreateSwapchainKHR, :A_LOST))
    all = for {_, w} <- windows(), do: w.hwnd
    assert {{:shutdown, :device_lost_again_and_again}, _} = catch_exit(Vole.window(:three, place(1)))
    assert_receive {:three, three}
    for hwnd <- [three | all], do: gone(hwnd)
    for name <- [:two, :three], do: assert_receive({:vole, ^name, :lost})
    refute_received {:vole, _, :closed}
    :ets.delete(Vole, :losses)
    {:ok, _} = Vole.open([supervisor: Demo, size: {400, 300}] ++ place(0))
    assert Map.keys(windows()) == [:main]
    for kind <- [:to, :pic, :size, :name], do: refute(Enum.any?(:ets.tab2list(Vole), &(is_tuple(elem(&1, 0)) and elem(elem(&1, 0), 0) == kind and elem(elem(&1, 0), 1) in [:two, :three])))
  end

  test "at the 4th lost card, a start after a crash leaves no window behind", %{vole: vole} do
    open(:two)
    all = for {_, w} <- windows(), do: w.hwnd
    now = System.monotonic_time(:second)
    :sys.suspend(vole)
    :ets.insert(Vole, {:losses, [now, now, now]})
    # The card is lost when the window with this title opens, and by then `:main` is there.
    %{came: came, owner: me, opts: opts} = Names.kept().two
    Names.put(:two, %{came: came, owner: me, opts: Map.merge(opts, %{parent: :main, title: :A_LOST})})
    row = fn -> try do :ets.lookup(Vole, :window) rescue ArgumentError -> :none end end
    until = fn f, check -> v = row.(); if(check.(v), do: v, else: f.(f, check)) end
    spawn_link(fn -> until.(until, &(&1 == [])); send(me, {:main, until.(until, &(&1 != []))}) end)
    ExUnit.CaptureLog.capture_log(fn ->
      Process.exit(vole, :kill)
      assert_receive {:vole, :lost}, 10_000
      assert_receive {:main, [window: main]}
      for hwnd <- [main | all], do: gone(hwnd)
    end)
  end

  test "the same items after a new size, and below a scene that moves" do
    open(:two, log: 1000)
    mark = fn -> windows()[:two].pics[self()].mark end
    :ok = Vole.show(@white, window: :two)
    old = mark.()
    :ok = Vole.show(@white, window: :two)
    assert mark.() == old
    {:ok, []} = Vole.set(:two, size: {400, 300})
    {400, 300} = sized(:two, {400, 300})
    :ok = Vole.show(@white, window: :two)
    new = mark.()
    assert new != old and match?({400, 300, _}, Vole.read(window: :two)) and white?(Vole.read(window: :two))
    :ok = Vole.scene(fn _ -> [] end, window: :two)
    last = fn -> List.last(Vole.log(window: :two)).id end
    from = wait(fn -> List.last(Vole.log(window: :two)) end).id
    for _ <- 1..20, do: (:ok = Vole.show(@white, window: :two); Process.sleep(10))
    wait(fn -> last.() > from + 20 end)
    assert mark.() == new and white?(Vole.read(window: :two))
  end

  test "two windows draw frames at the same time" do
    open(:two, log: 1000)
    :ok = Vole.show(@wave)
    :ok = Vole.show(@wave, window: :two)
    logs = fn -> for(name <- [:main, :two], do: Vole.log(window: name)) end
    wait(fn -> Enum.all?(logs.(), &(length(&1) > 30)) end)
    [a, b] = logs.()
    for {one, other} <- [{a, b}, {b, a}], do: assert(Enum.count(one, &(&1.presented > hd(other).presented)) > 10)
    for name <- [:main, :two], do: assert({_, _, _} = Vole.read(window: name))
  end

  @tag timeout: 60_000
  test "200 times open and close leave nothing behind" do
    times = fn n -> for _ <- 1..n, do: (open(:two); :ok = Vole.close(:two)) end
    settle = fn -> wait(fn -> :sys.get_state(Vole).route[:closing] == [] end); for(p <- [self(), Process.whereis(Vole)], do: :erlang.garbage_collect(p)); Process.sleep(200); used() end
    # The memory that the start of `Vole` needed goes back first.
    times.(200)
    before = settle.()
    # The allocators give memory back at times of their own, up to 13 MB after other tests. But a leak grows in each round.
    more = fn before ->
      times.(200)
      after_all = settle.()
      IO.puts("200 windows: #{div(after_all.memory - before.memory, 1024)} KB more, #{before.files} open files or handles before and #{after_all.files} after")
      if !@windows, do: assert(after_all.files == before.files)
      after_all
    end
    # The driver of Windows opens and closes some handles by itself, up to 156 in one round. One for each window would be 200 in each round.
    Enum.reduce_while(1..3, before, fn _, before -> with(now <- more.(before), do: if(now.memory - before.memory < 8_000_000 and now.files - before.files < 100, do: {:halt, :ok}, else: {:cont, now})) end) == :ok || flunk("200 windows left over 8 MB or 100 handles behind, three times")
  end

  test "100 sizes of one window while the frames of the other go on" do
    :ok = Vole.show(@wave)
    open(:two)
    :ok = Vole.show(@wave, window: :two)
    # The start of the second window holds up the first one for a moment. After hundreds of windows, Windows also does it for 3 to 9 s.
    # This test is about the sizes, so it waits for a second with no stop.
    distances = fn frames -> Enum.zip_with(frames, tl(frames), &(&2 - &1)) end
    calm = fn _ ->
      from = List.last(Vole.log()).id
      Process.sleep(1000)
      Enum.max(distances.(for(f <- Vole.log(), f.id >= from, do: f.presented))) < 15_000
    end
    if(Vole.TestSetup.skip(["hardware"]), do: Process.sleep(1000), else: Enum.find(1..15, calm))
    start = wait(fn -> List.last(Vole.log()) end).id
    for n <- 1..100 do
      person(:two, n)
      assert_receive {:vole, :two, {:size, _, _}}, 5000
    end
    all = for f <- Vole.log(), f.id >= start, do: f.presented
    gaps = all |> distances.() |> Enum.sort()
    middle = Enum.at(gaps, div(length(gaps), 2))
    long = Enum.count(gaps, &(&1 > 2 * middle))
    stops = Enum.count(gaps, &(&1 > 4 * middle))
    IO.puts("100 sizes: #{length(all)} frames of the other window, the middle time between two #{middle} us, #{long} over 2 times that, #{stops} over 4 times, the longest #{List.last(gaps)} us")
    # A window of any program that opens or closes can stop the frames of Windows a few times, so a few stops are not from the sizes.
    # The software driver and these sizes share the processors, so there the numbers say nothing.
    if !Vole.TestSetup.skip(["hardware"]), do: assert(long <= 100 and stops <= 5)
  end

  # One list draws into the image, and the other one makes its small levels, so no list has a barrier for the calls of the other one.
  test "two windows use one image, and one of them writes it" do
    open(:two, log: 1000)
    image = Vole.Card.image({64, 64}, mipmaps: true)
    log = ExUnit.CaptureLog.capture_log(fn ->
      for {one, other} <- [{:main, :two}, {:two, :main}] do
        :ok = Vole.scene([{:render, [], to: image}, {:render, []}], window: one)
        :ok = Vole.scene([{:mipmaps, image}, {:render, []}], window: other)
        for name <- [:main, :two] do
          now = Vole.now()
          wait(fn -> Enum.count(Vole.log(window: name), &(&1.presented > now)) > 5 end)
        end
        for name <- [:main, :two], do: :ok = Vole.scene(nil, window: name)
      end
      Vole.close()
    end)
    refute log =~ "Vulkan's test layer"
  end

  # The lists of :two have the image in them, so each new image needs new lists. The layer of Vulkan does not say that a list has an image that is gone.
  test "a second window shows an image of the size of :main, and both keep their targets, while :main gets new sizes" do
    open(:two)
    image = Vole.Card.image(:screen)
    log = ExUnit.CaptureLog.capture_log(fn ->
      :ok = Vole.scene([{:render, [], to: image, depth: true, clear: {1.0, 1.0, 1.0, 1.0}}, {:render, [], name: "two", depth: true}], window: :two)
      :ok = Vole.scene([{:render, [], name: "main", depth: true}])
      for n <- 1..20 do
        id = windows().two.id
        person(:main, n)
        receive do {:vole, {:size, _, _}} -> :ok after 2000 -> flunk("no new size") end
        wait(fn -> windows().main.chain && Vole.Card.Desk.object(image).size == windows().main.chain.size and windows().two.id > id end)
      end
      wait(fn -> match?([{_, _}, {"two", _}], Vole.Card.times(window: :two)) and match?([{"main", _}], Vole.Card.times()) end)
      targets = fn -> for {_, o} <- :sys.get_state(Vole).card.own, do: o.vk end
      before = targets.()
      for name <- [:main, :two, :main, :two], do: Vole.show(@white, window: name)
      assert length(before) >= 2 and targets.() == before
      {w, h} = windows().main.chain.size
      assert {^w, ^h, <<255, 255, 255, 255, _::binary>>} = Vole.Card.read(image)
      Vole.close()
    end)
    refute log =~ "Vulkan's test layer"
  end

  if not @windows do
    test "a window that was maximized gets the size of before" do
      size = open(:two)
      for {request, args} <- [{"set_maximized", []}, {"unset_maximized", []}, {"set_fullscreen", [nil]}, {"unset_fullscreen", []}] do
        # The compositor compares it with the last frame that it has.
        Process.sleep(200)
        :ok = Door.wayland(hwnd(:two), Door.wayland_objects(hwnd(:two)).toplevel, request, args)
        receive do {:vole, :two, {:size, w, h}} -> assert(({w, h} == size) == (request =~ "unset")) after 2000 -> flunk("no new size after #{request}") end
      end
    end
  end

  test "two windows that stand still need under 1 of 100 of a processor" do
    open(:two)
    :ok = Vole.show(@white)
    :ok = Vole.show(@white, window: :two)
    Process.sleep(1000)
    # The rest of the start of the BEAM can come into one of these parts, but not into all.
    all = for _ <- 1..3, do: (before = elem(:erlang.statistics(:runtime), 0); Process.sleep(3000); elem(:erlang.statistics(:runtime), 0) - before)
    IO.puts("two still windows: #{inspect(all, charlists: :as_lists)} ms of a processor in 3 s each")
    assert Enum.min(all) < 30
  end

  # The examples in the docs of Vole.window/2, as code.
  defp examples do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(Vole)
    [text] = for {{:function, :window, 2}, _, _, %{"en" => text}, _} <- docs, do: text
    for part <- String.split(text, "\n\n"), String.starts_with?(part, "    "), do: part
  end

  # A popup takes the keyboard, so on Windows these tests run only when someone asks for them.
  @popup if @windows and !System.get_env("VOLE_POPUP"), do: [skip: "VOLE_POPUP=1 runs it: a popup takes the keyboard"], else: [popup: true]
  # Opens a popup of the calling process with a white picture.
  defp popup(name, under, opts \\ []) do
    {:ok, ^name, missing} = Vole.window(name, Keyword.merge([popup: under, at: {12, 0, 40, 28}, side: :below, size: {220, 90}], opts))
    assert missing == []
    assert_receive {:vole, ^name, {:size, _, _}}
    :ok = Vole.show(@white, window: name)
  end
  # A message of the system, as the window thread sends it.
  defp say(name, message, w \\ 0, l \\ 0), do: send(Vole, {:window, hwnd(name), message, w, l})
  defp ends, do: for({:vole, name, :closed} <- mailbox(), do: name)

  @tag @popup
  test "a popup and a popup over it: the topmost one goes first, and one beside it closes both" do
    {:ok, :menu, [:title]} = Vole.window(:menu, popup: :main, at: {12, 0, 40, 28}, size: {220, 90}, title: "none")
    popup(:menu, :main)
    assert windows().menu.chain.size == {220, 90} and white?(Vole.read(window: :menu)) and not white?(Vole.read())
    popup({:sub, 1}, :menu, at: {0, 30, 220, 30}, side: :right, size: {100, 60})
    assert windows()[{:sub, 1}].chain.size == {100, 60}
    mailbox()
    popup(:other, :main, side: :above)
    assert ends() == [{:sub, 1}, :menu]
    popup(:sub, :other)
    mailbox()
    :ok = Vole.close(:other)
    assert ends() == [:sub]
    # With its parent.
    open(:two)
    popup(:menu, :two)
    popup(:sub, :menu)
    mailbox()
    :ok = Vole.close(:two)
    assert ends() == [:sub, :menu]
    # When the window under it opens again.
    open(:two)
    popup(:menu, :two)
    mailbox()
    {:ok, :two, []} = Vole.window(:two, parent: :main)
    assert ends() == [:menu]
    # A new place opens it again, without the one over it.
    popup(:menu, :two)
    popup(:sub, :menu)
    mailbox()
    {:ok, :menu, []} = Vole.window(:menu, side: :right, popup: :two)
    assert ends() == [:sub]
    assert windows().menu.opts.side == :right and white?(Vole.read(window: :menu))
    assert Enum.sort(Map.keys(windows())) == [:main, :menu, :two]
  end

  @tag @popup
  test "wrong options of a popup" do
    assert_raise ArgumentError, ~r/window under the popup is not there/, fn -> Vole.window(:menu, popup: :no, at: {0, 0, 1, 1}) end
    assert_raise ArgumentError, ~r/needs at:/, fn -> Vole.window(:menu, popup: :main) end
    open(:two)
    popup(:menu, :main)
    for {name, opts} <- [{:menu, [at: {1, 2}]}, {:menu, [popup: :two, at: {0, 0, 1, 1}]}, {:menu, [parent: :main]}, {:two, [popup: :main, at: {0, 0, 1, 1}]}, {:kid, [parent: :menu]}], do: assert_raise(ArgumentError, fn -> Vole.window(name, opts) end)
    assert Enum.sort(Map.keys(windows())) == [:main, :menu, :two]
    :ok = Vole.close(:menu)
    assert [] == ends()
  end

  # The messages come by hand, because this compositor has no keyboard. On Windows the real ones come too.
  @tag @popup
  test "the focus: a window keeps it while a popup over it has it" do
    say(:main, 0x7)
    assert_receive {:vole, {:focus, true}}
    popup(:menu, :main)
    say(:main, 0x8)
    say(:menu, 0x7)
    assert_receive {:vole, :menu, {:focus, true}}
    popup(:sub, :menu)
    say(:menu, 0x8)
    say(:sub, 0x7)
    assert_receive {:vole, :sub, {:focus, true}}
    refute_receive {:vole, {:focus, _}}, 300
    refute_received {:vole, :menu, {:focus, _}}
    # The popups go one after the other, and the focus comes back.
    say(:sub, 0x10)
    assert_receive {:vole, :sub, :closed}
    say(:menu, 0x7)
    say(:menu, 0x10)
    assert_receive {:vole, :menu, :closed}
    say(:main, 0x7)
    refute_receive {:vole, {:focus, _}}, 300
    refute_received {:vole, _, :close}
    # The person goes to another program, so all of it closes.
    popup(:menu, :main)
    popup(:sub, :menu)
    for {name, m} <- [main: 0x8, menu: 0x7, menu: 0x8, sub: 0x7, sub: 0x8], do: say(name, m)
    assert_receive {:vole, :sub, :closed}
    # The other two wait 100 ms, one after the other, because the focus can come back.
    assert_receive {:vole, :menu, :closed}, 1000
    assert_receive {:vole, {:focus, false}}, 1000
    refute_received {:vole, {:focus, _}}
  end

  @tag @popup
  test "a press outside and Escape close a popup" do
    press = fn name, m -> say(name, m, 1, 0x0005_0005) end
    popup(:menu, :main)
    popup(:sub, :menu)
    press.(:sub, 0x201)
    assert_receive {:vole, :sub, {:mouse, :down, :left, 5, 5}}
    press.(:menu, 0x204)
    assert_receive {:vole, :menu, {:mouse, :down, :right, 5, 5}}
    assert ends() == [:sub]
    popup(:sub, :menu)
    mailbox()
    # The close comes before the press, as on Windows.
    press.(:main, 0x201)
    assert_receive {:vole, {:mouse, :down, :left, 5, 5}}
    assert ends() == [:sub, :menu]
    popup(:menu, :main)
    # The first finger is the mouse.
    say(:main, 0x8007, 1 <<< 32 ||| 7, 0x0005_0005)
    assert_receive {:vole, :menu, :closed}
    popup(:menu, :main)
    popup(:sub, :menu)
    {m, w, l} = if @windows, do: {0x100, 27, 0}, else: {0x8004, 0xFF1B, 1}
    say(:sub, m, w, l)
    assert_receive {:vole, :sub, {:key, :down, :escape}}
    assert_receive {:vole, :sub, :closed}
    # In another window it is only a key.
    say(:main, m, w, l)
    assert_receive {:vole, {:key, :down, :escape}}
    refute_received {:vole, :menu, :closed}
    assert Enum.sort(Map.keys(windows())) == [:main, :menu]
  end

  @tag @popup
  test "a popup after a crash, a lost card and the end of its owner", %{vole: vole} do
    open(:two)
    popup(:menu, :two)
    :ok = Vole.subscribe(self(), window: :menu)
    # The card is lost: the popup stays, as each window.
    old = hwnd(:menu)
    send(vole, {:frame, :stopped, windows().menu.id, :VK_ERROR_DEVICE_LOST})
    assert_receive {:vole, :menu, :new_card}, 10_000
    assert hwnd(:menu) == old and white?(Vole.read(window: :menu))
    mailbox()
    Process.exit(vole, :kill)
    assert_receive {:vole, :two, :new_card}, 10_000
    assert_receive {:vole, :menu, :closed}
    assert Enum.sort(Map.keys(windows())) == [:main, :two]
    me = self()
    owner = spawn(fn -> popup(:menu, :main); send(me, :open); Process.sleep(:infinity) end)
    assert_receive :open, 5000
    :ok = Vole.subscribe(self(), window: :menu)
    popup(:sub, :menu)
    mailbox()
    Process.exit(owner, :kill)
    assert_receive {:vole, :menu, :closed}, 5000
    assert_received {:vole, :sub, :closed}
    assert Enum.sort(Map.keys(windows())) == [:main, :two]
  end

  @tag @popup
  test "a popup that the system does not open is closed, and the calls for it do nothing", %{vole: vole} do
    popup(:menu, :main)
    # The system knows no window with this handle, so it opens none over it.
    old = hwnd(:menu)
    under = fn hwnd -> :sys.replace_state(vole, &put_in(&1.windows.menu.hwnd, hwnd)) end
    under.(1)
    assert Vole.window(:sub, popup: :menu, at: {0, 0, 9, 9}) == {:ok, :sub, []}
    under.(old)
    assert [Vole.show(@white, window: :sub), Vole.scene(nil, window: :sub), Vole.mouse(nil, window: :sub), Vole.typing(:sub, nil)] == [:ok, :ok, :ok, :ok]
    assert_received {:vole, :sub, :closed}
    refute_received {:vole, :sub, _}
    # Now the program knows it.
    assert_raise ArgumentError, "there is no window :sub", fn -> Vole.show(@white, window: :sub) end
    assert GenServer.whereis(Vole) == vole and not is_map_key(windows(), :sub)
    # The program closes it at the same time as the person: that is no error, and no old message stays.
    say(:menu, 0x10)
    :sys.get_state(vole)
    assert Vole.close(:menu) == :ok
    refute_received {:vole, :menu, :closed}
    assert_raise ArgumentError, "there is no window :menu", fn -> Vole.close(:menu) end
  end

  # The person closes the popup `:menu` before the call, or in the middle of it.
  defp late(call) do
    say(:menu, 0x10)
    :sys.get_state(Vole)
    call.()
  end
  defp late_too(call) do
    hwnd = hwnd(:menu)
    :sys.suspend(Vole)
    send(Vole, {:window, hwnd, 0x10, 0, 0})
    spawn(fn -> wait(fn -> Enum.any?(elem(Process.info(Process.whereis(Vole), :messages), 1), &match?({:"$gen_call", _, _}, &1)) end); :sys.resume(Vole) end)
    call.()
  end

  @tag @popup
  test "a menu that opens again leaves no old :closed" do
    for order <- [&late/1, &late_too/1] do
      popup(:menu, :main)
      assert order.(fn -> Vole.window(:menu, popup: :main, at: {50, 0, 40, 28}, size: {220, 90}) end) == {:ok, :menu, []}
      assert is_map_key(windows(), :menu)
      assert ends() == []
    end
  end

  @tag @popup
  test "a change of a menu that the person closed opens no window" do
    for order <- [&late/1, &late_too/1] do
      popup(:menu, :main)
      assert order.(fn -> Vole.window(:menu, size: {100, 60}) end) == {:ok, :menu, []}
      assert Map.keys(windows()) == [:main]
      assert ends() == [:menu]
    end
  end

  @tag @popup
  test "a submenu of a menu that the person closed is closed too" do
    for order <- [&late/1, &late_too/1] do
      popup(:menu, :main)
      assert order.(fn -> Vole.window(:sub, popup: :menu, at: {0, 0, 9, 9}, title: "a") end) == {:ok, :sub, [:title]}
      assert Map.keys(windows()) == [:main]
      assert Vole.show(@white, window: :sub) == :ok
      assert ends() == [:menu, :sub]
      assert_raise ArgumentError, ~r/window under the popup is not there/, fn -> Vole.window(:sub, popup: :menu, at: {0, 0, 9, 9}) end
    end
  end

  test "a window whose owner is gone goes to the next process, which hears no end of it" do
    size = open(:two)
    dead = spawn(fn -> :ok end)
    wait(fn -> not Process.alive?(dead) end)
    # The message about the end of the owner did not come yet.
    :sys.replace_state(Vole, &put_in(&1.windows.two.owner, dead))
    assert open(:two, title: "mine") == size
    refute_received {:vole, :two, :closed}
    assert windows().two.owner == self()
  end

  test "after close/0 and open/1 a window with the name of before opens" do
    open(:two)
    :ok = Vole.close()
    {:ok, _} = Vole.open([supervisor: Demo, size: {400, 300}] ++ place(0))
    # Not with the mailbox emptied before.
    assert {:ok, :two, _} = Vole.window(:two, place(3))
    assert is_map_key(windows(), :two)
  end

  @tag @popup
  test "the example of a menu in Vole.window/2" do
    code = Enum.find(examples(), &(&1 =~ "popup: :main"))
    for {last, answer} <- [{fn -> say(:menu, 0x202, 0, 40 <<< 16 ||| 9) end, :close}, {fn -> say(:menu, 0x10) end, nil}] do
      task = Task.async(fn -> elem(Code.eval_string(code), 0) end)
      wait(fn -> match?(%{menu: %{pics: pics}} when map_size(pics) == 1, windows()) end)
      last.()
      assert Task.await(task) == answer
      assert Map.keys(windows()) == [:main]
    end
  end

  @tag @popup
  test "the menu in the docs of Vole.window/2 closes with a press on its title, and opens with the next one" do
    Code.eval_string(Enum.find(examples(), &(&1 =~ "defmodule Menu")))
    {test, main} = {self(), hwnd(:main)}
    # What the window says to the program goes to it in the order of Vole.
    menu = spawn_link(fn -> :ok = Vole.subscribe(); send(test, :ready); apply(Menu, :loop, [false]) end)
    assert_receive :ready
    # Vole did all that was sent to it, and the program did all that it got.
    open? = fn -> :sys.get_state(Vole); Process.sleep(150); is_map_key(windows(), :menu) end
    press = fn place -> send(Vole, {:window, main, 0x201, 1, place}); send(Vole, {:window, main, 0x202, 0, place}); open?.() end
    title = 0x0005_0014
    assert for(_ <- 1..4, do: press.(title)) == [true, false, true, false]
    # Escape, and then the title without a move of the mouse.
    assert press.(title)
    {m, w, l} = if @windows, do: {0x100, 27, 0}, else: {0x8004, 0xFF1B, 1}
    say(:menu, m, w, l)
    refute open?.()
    assert press.(title)
    # A press beside the title only closes it.
    refute press.(0x0050_0060)
    assert press.(title)
    send(menu, {:vole, :lost})
    Process.unlink(menu)
    Process.exit(menu, :kill)
  end

  test "groups with a layer and with a depth draw in two windows at the same time, and old images for them go" do
    {c, s} = {:math.cos(0.6), :math.sin(0.6) / 300}
    depth = {c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, s, 0, 0, 1}
    pair = [{:rect, 0, 0, 60, 60, fill: "ffffff"}, {:rect, 40, 20, 60, 60, fill: "ffffff"}]
    # The last group moves, so both windows draw many frames with the same images.
    items = fn -> [{:group, [opacity: 0.5, at: {10, 10}], pair}, {:group, [matrix: depth], [{:rect, 20, 120, 100, 60, fill: "ffffff"}]}, {:move, {30, 0}, Vole.now(), 400, [{:group, [opacity: 0.5, at: {160, 20}], [pair, {:path, [from: {0, 0}, line: {90, 40}, line: {0, 90}], fill: "ffffff"}]}]}] end
    # A card can round the half of 255 up or down.
    grey = fn {w, _, bytes}, x, y -> with(127 <- :binary.at(bytes, (y * w + x) * 4 + 1), do: 128) end
    log = ExUnit.CaptureLog.capture_log(fn ->
      open(:two, size: {600, 500})
      for name <- [:main, :two], do: :ok = Vole.show(items.(), window: name)
      Process.sleep(500)
      for name <- [:main, :two] do
        a = Vole.read(window: name)
        assert {name, for({x, y} <- [{20, 20}, {60, 40}, {60, 150}, {170, 30}, {5, 5}], do: grey.(a, x, y))} == {name, [128, 128, 255, 128, 0]}
      end
      assert map_size(:sys.get_state(Vole).paint.needs) == 2
      :ok = Vole.close(:two)
      # The frames end first, and then the images that they had go.
      wait(fn ->
        st = :sys.get_state(Vole)
        length(for({_, %{format: f}} <- st.card.inner, f in [:screen, :r16f], do: f)) == tuple_size(st.paint.layers) + 1
      end)
      assert Map.keys(:sys.get_state(Vole).paint.needs) == [:main]
      Vole.close()
    end)
    refute log =~ "Vulkan's test layer", log
  end

  test "blends over a scene and over items, and clips by a path, draw in two windows, with new sizes and after a lost card" do
    :ok = Vole.subscribe(self())
    steps = fn x -> [from: {x, 180}, line: {x + 100, 180}, line: {x, 210}, close: true] end
    items = fn -> [
      {:group, [blend: :difference, clip: {:rect, 0, 0, 2000, 80}], @white},
      {:rect, 0, 100, 200, 60, fill: "ff00ff"}, {:group, [blend: :multiply], [{:rect, 0, 100, 100, 60, fill: "00ffff"}]},
      {:group, [clip: {:path, Vole.Path.new(steps.(0)), []}], @white}, {:group, [blend: :src, clip: {:path, steps.(150), []}], []},
      # This one moves, so both windows draw many frames with the same images.
      {:move, {30, 0}, Vole.now(), 400, [{:group, [blend: :xor, at: {260, 100}], [{:rect, 0, 0, 40, 40, fill: "0000ff"}, {:rect, 20, 20, 40, 40, fill: "0000ff"}]}]}
    ] end
    look = fn name -> with({w, _, a} <- Vole.read(window: name), do: for({x, y} <- [{20, 20}, {20, 90}, {20, 120}, {150, 120}, {20, 190}, {95, 205}, {160, 190}, {245, 205}], do: for(<<v <- binary_part(a, (y * w + x) * 4, 3)>>, do: div(v, 255)))) end
    all = fn above, below -> [above, below, [0, 0, 1], [1, 0, 1], [1, 1, 1], below, [0, 0, 0], below] end
    {scene, none} = {all.([1, 0, 1], [0, 1, 0]), all.([1, 1, 1], [0, 0, 0])}
    log = ExUnit.CaptureLog.capture_log(fn ->
      open(:two, size: {600, 500})
      :ok = Vole.scene([{:render, [], depth: true, clear: {0.0, 1.0, 0.0, 1.0}}])
      for name <- [:main, :two], do: :ok = Vole.show(items.(), window: name)
      assert {look.(:main), look.(:two)} == {scene, none}
      for n <- 1..8 do
        :ok = Vole.show(items.(), window: :main)
        mailbox()
        person(:two, n)
        assert_receive {:vole, :two, {:size, w, h}}, 5000
        wait(fn -> match?(%{chain: %{size: {^w, ^h}}}, windows().two) end)
        assert {look.(:main), look.(:two)} == {scene, none}
      end
      send(Vole, {:frame, :stopped, windows().main.id, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      assert {look.(:main), look.(:two)} == {scene, none}
      :ok = Vole.close(:two)
      assert look.(:main) == scene
      Vole.close()
    end)
    refute log =~ "Vulkan's test layer", log
  end

  test "filters draw in two windows as in a picture of their size, with new sizes and after a lost card" do
    :ok = Vole.subscribe(self())
    blur = {:group, [filter: [blur: 6]], [{:circle, 110, 60, 30, fill: "f2994a"}]}
    still = [
      {:rect, 0, 0, 2000, 200, fill: "dfe6e9"}, {:rect, 0, 90, 200, 20, fill: "2b2118"}, blur,
      {:group, [filter: [{:shadow, {8, 6}, 4, "000000"}], opacity: 0.5], [{:rect, 170, 40, 60, 60, fill: "c0392b"}]},
      {:group, [filter: [{:colors, [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0]}], blend: :difference], [{:circle, 40, 150, 30, fill: "ff0000"}]},
      {:group, [filter: [{:shader, NamesTest.Mirror.mirror(), [200]}], clip: {:rect, 0, 0, 60, 60}], [{:circle, 170, 30, 20, fill: "2f80ed"}]},
      {:group, [behind: {:blur, 5}, clip: {:rect, 100, 70, 90, 100, radius: 12}, opacity: 0.75], [{:rect, 100, 70, 90, 100, fill: "ffffff40"}]}
    ]
    # Under the rows that the test reads something moves, so both windows draw many frames with the same images.
    show = fn name -> :ok = Vole.show([still, {:move, {30, 0}, Vole.now(), 400, [{:group, [at: {0, 220}], [blur]}]}], window: name) end
    away = fn name ->
      {w, h, seen} = Vole.read(window: name)
      want = Vole.picture(still, {w, h})
      Enum.max(for i <- 0..(w * 200 - 1)//3, <<r, g, b, a>> = binary_part(seen, i * 4, 4), <<z, y, x, c>> = binary_part(want, i * 4, 4), do: Enum.max([abs(r - x), abs(g - y), abs(b - z), abs(a - c)]))
    end
    log = ExUnit.CaptureLog.capture_log(fn ->
      open(:two, size: {600, 500})
      Enum.each([:main, :two], show)
      assert {away.(:main) <= 1, away.(:two) <= 1} == {true, true}
      for n <- 1..4 do
        show.(:main)
        mailbox()
        person(:two, n)
        assert_receive {:vole, :two, {:size, w, h}}, 5000
        wait(fn -> match?(%{chain: %{size: {^w, ^h}}}, windows().two) end)
        assert {away.(:main) <= 1, away.(:two) <= 1} == {true, true}
      end
      send(Vole, {:frame, :stopped, windows().main.id, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      # Until then a group with a shader does not show.
      wait(fn -> :sys.get_state(Vole).card.making == 0 end)
      assert {away.(:main) <= 1, away.(:two) <= 1} == {true, true}
      :ok = Vole.close(:two)
      assert away.(:main) <= 1
      Vole.close()
    end)
    refute log =~ "Vulkan's test layer", log
  end

  test "the example of Vole.window/2" do
    code = Enum.find(examples(), &(&1 =~ "parent: :main"))
    task = Task.async(fn -> Code.eval_string(code) end)
    wait(fn -> match?(%{settings: %{pics: pics}} when map_size(pics) == 1, windows()) end)
    assert windows().settings.chain.size == {480, 360}
    :ok = Door.window_post(hwnd(:settings), 0x10, 0, 0)
    Task.await(task)
    assert Map.keys(windows()) == [:main]
  end
end
