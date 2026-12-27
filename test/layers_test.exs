# Groups that the card draws into an image of their own: opacity, masks, blends and a depth. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule LayersTest.Ground do
  use Vole.Shader
  defshader :vertex, all(), do: vec4(vec2(vertex_index() &&& 1, vertex_index() >>> 1) * 4 - 1, 0.5, 1)
  defshader :fragment, left(size :: push(vec2)), do: if(frag_coord().x < size.x / 2, do: vec4(0, 1, 0, 1), else: vec4(0, 0, 1, 1))
end

defmodule LayersTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Drawing, Path, Sums}

  @skip Vole.TestSetup.skip()
  @size {240, 160}
  # Two that touch, so an opacity of their group needs a layer.
  @pair [{:rect, 10, 10, 60, 40, fill: "ffffff"}, {:rect, 40, 20, 60, 40, fill: "ffffff"}]
  @half {:group, [opacity: 0.5], @pair}

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: S, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: LayersTest.S]]}, type: :supervisor})
    if !@skip, do: {:ok, _} = Vole.open(supervisor: LayersTest.S, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    :ok
  end

  # The log of `work`. The validation layer must say nothing in it.
  defp quiet(work) do
    log = capture_log(fn -> work.(); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
    log
  end
  # The alpha of a pixel, and all four bytes of it.
  # A card can round the half of 255 up or down.
  defp alpha(bytes, w, x, y), do: with(127 <- :binary.at(bytes, (y * w + x) * 4 + 3), do: 128)
  defp pixel(bytes, w, x, y), do: bytes |> binary_part((y * w + x) * 4, 4) |> :binary.bin_to_list()
  # The largest difference of one byte.
  defp far(a, b), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(abs(&1 - &2), &3))
  defp same(items, other, most, size \\ @size) do
    {a, b} = {Vole.picture(items, size), Vole.picture(other, size)}
    assert Enum.uniq(for <<p::32 <- b>>, do: p) |> length() > 1
    assert far(a, b) <= most
  end
  defp paint, do: :sys.get_state(Vole).paint
  # The plane turned by `a` around the line x = 128, seen from 300 pixels away.
  defp tilt(a) do
    {c, s} = {:math.cos(a), :math.sin(a) / 300}
    {128 * s + c, 0, 0, 128 - 16384 * s - 128 * c, 128 * s, 1, 0, -16384 * s, 0, 0, 1, 0, s, 0, 0, 1 - 128 * s}
  end
  defp ring(n, r), do: [{:from, {r, 0}} | for(i <- 1..(n - 1), do: {:line, {r * :math.cos(i * 6.283185 / n), r * :math.sin(i * 6.283185 / n)}})]
  defp pile(make, r), do: for(i <- 0..39, do: {:path, make.(ring(5 + rem(i, 7), r)), fill: Enum.at(["c0392b80", "0a5a6180", "8e6c1f80"], rem(i, 3)), at: {20 + 4 * i, 60 + 9 * rem(i, 5)}, turn: i / 7})

  # With `window: false` each window has the size of `:main`. A scene with another input block makes new images, as a new size of a window does.
  defp sized(name, {w, h} = size) do
    {keep, at} = Vole.Vk.Door.hold(56 + w)
    :sys.replace_state(Vole, &put_in(&1.opts[:size], size))
    :ok = Vole.scene(fn _ -> [] end, window: name, input: {keep, at, 56 + w})
    :ok = Vole.scene(nil, window: name)
    assert :sys.get_state(Vole).windows[name].chain.size == {w, h}
  end
  # What `Vole.window/2` makes. That call needs a window of the system.
  defp window(name, size) do
    w = %{owner: self(), came: System.unique_integer([:monotonic]), opts: %{Vole.Names.start() | size: size}}
    :sys.replace_state(Vole, fn st -> put_in(st.windows[name], Map.merge(%{st.windows.main | chain: nil, orders: %{}, pics: %{}, scene: nil, to: MapSet.new([self()])}, w)) end)
    Vole.Names.put(name, w)
    :ets.insert(Vole, {{:to, name, self()}})
    sized(name, size)
  end

  @tag skip: @skip
  test "an opacity, a mask and the two blends give the numbers of a hand" do
    quiet(fn ->
      a = Vole.picture([@half], @size)
      assert for({x, y} <- [{20, 15}, {50, 30}, {90, 55}, {5, 5}], do: alpha(a, 240, x, y)) == [128, 128, 128, 0]
      b = Vole.picture([{:group, [opacity: 0.5, mask: [{:rect, 0, 0, 50, 100, fill: "00000080"}]], @pair}], @size)
      assert for(x <- [30, 45, 60], do: alpha(b, 240, x, 30)) == [64, 64, 0]
      red = {:rect, 0, 0, 240, 160, fill: "804020"}
      for {blend, want} <- [add: [0x30, 0x60, 0xB0, 255], screen: [0x2E, 0x58, 0x98, 255]] do
        c = Vole.picture([red, {:group, [blend: blend], [{:rect, 0, 0, 20, 20, fill: "ff0000"}, {:rect, 10, 0, 20, 20, fill: "302010"}]}], @size)
        # The second rectangle lies over the first one inside of the group, and only then the group mixes with what is below.
        assert Enum.zip_with(pixel(c, 240, 15, 9), want, &abs(&1 - &2)) |> Enum.max() <= 1
      end
    end)
  end

  @tag skip: @skip
  test "the edges of a tilted rectangle stand where the matrix brings them" do
    quiet(fn ->
      a = Vole.picture([{:group, [matrix: tilt(0.8)], [{:rect, 60, 60, 136, 136, fill: "ffffff"}]}], {256, 256})
      # The corners by hand: 128 + (x - 128) * cos 0.8 / w and 128 + (y - 128) / w with w = 1 + (x - 128) * sin 0.8 / 300.
      {{l, bl}, {r, br}} = {{71.425, 209.204}, {168.750, 186.490}}
      sum = fn points -> Enum.sum_by(points, fn {x, y} -> alpha(a, 256, x, y) end) / 255 end
      mean = fn all -> Enum.sum(all) / length(all) end
      left = for y <- 80..175, do: 120 - sum.(for x <- 0..119, do: {x, y}) - l
      right = for y <- 80..175, do: 120 + sum.(for x <- 120..255, do: {x, y}) - r
      edge = fn x -> bl + (br - bl) * (x + 0.5 - l) / (r - l) end
      low = for x <- 75..165, do: 128 + sum.(for y <- 128..255, do: {x, y}) - edge.(x)
      high = for x <- 75..165, do: 128 - sum.(for y <- 0..127, do: {x, y}) - (256 - edge.(x))
      # The whole edge stands within 0.03 pixels. The card reads few points for each pixel, so one pixel of an edge that is not straight can be a little more away.
      for side <- [left, right, low, high], do: assert(abs(mean.(side)) < 0.03 and side |> Enum.map(&abs/1) |> Enum.max() < 0.1)
    end)
  end

  @tag skip: @skip
  test "lists of steps in and beside layers keep their order, also when their image starts again" do
    around = fn pile ->
      {a, b} = Enum.split(pile, 10)
      {b, c} = Enum.split(b, 10)
      {c, d} = Enum.split(c, 10)
      [{:rect, 0, 0, 240, 90, fill: "f1ece0"}, a, {:group, [opacity: 0.6], [b, {:circle, 90, 80, 30, fill: "2b2118"}, {:group, [mask: [{:rect, 60, 20, 120, 90, fill: "000000c0"} | Enum.take(b, 3)]], c}, Enum.take(a, 4)]}, d]
    end
    for {r, images} <- [{9, 0}, {48, 3}] do
      list = around.(pile(& &1, r))
      drawing = Drawing.make(list, size: @size)
      {all, _} = Enum.map_reduce(drawing.sums, {0, 0, 0, 0}, fn {box, _}, shelf -> with({_, _, w, h} <- Sums.pixels(box, @size), {n, _, shelf} <- Sums.place(shelf, {w, h}, @size), do: {n, shelf}) end)
      assert length(drawing.layers) == 2 and Enum.max(all) >= images
      quiet(fn -> same(list, around.(pile(&Path.new/1, r)), 32) end)
    end
  end

  @tag skip: @skip
  test "the images for groups are as large as the largest window needs, and they follow a new size and a window that closes" do
    quiet(fn ->
      :ok = Vole.show([@half])
      {_, _, shown} = Vole.read()
      assert alpha(shown, 240, 50, 30) == 128
      assert {{256, 256}, 1} = paint().layers_size
      window(:b, {600, 300})
      deep = {:group, [opacity: 0.5], [@pair, {:group, [opacity: 0.5], @pair}]}
      :ok = Vole.show([deep], window: :b)
      assert {600, 300, b} = Vole.read(window: :b)
      assert paint().layers_size == {{768, 512}, 2}
      # The first window draws again with the new images.
      assert Vole.read() == {240, 160, shown}
      :ok = Vole.show([@half])
      assert Vole.read() == {240, 160, shown}
      sized(:b, {100, 80})
      assert {100, 80, small} = Vole.read(window: :b)
      assert alpha(small, 100, 50, 30) == alpha(b, 600, 50, 30)
      assert paint().layers_size == {{256, 256}, 2}
      :ok = Vole.close(:b)
      :ok = Vole.show([@half])
      assert paint().layers_size == {{256, 256}, 1}
      :ok = Vole.show([])
      assert %{layers: {}, layers_size: {_, 0}, needs: needs} = paint()
      assert needs == %{}
      assert {_, _, <<0::32, _::binary>>} = Vole.read()
    end)
  end

  @tag skip: @skip
  test "with no room for the images a picture comes without these groups, the log has one line, and other windows go on" do
    :ok = Vole.show([@half])
    {_, _, shown} = Vole.read()
    window(:b, {2000, 1200})
    memory = :sys.get_state(Vole).screen.memory
    # An image of 2048 x 1280 pixels needs 10 MB.
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for(m <- memory, do: %{m | room: 4_194_304})) end)
    dot = {:rect, 200, 100, 9, 9, fill: "ffffff"}
    log = quiet(fn ->
      for _ <- 1..3 do
        :ok = Vole.show([@half, dot], window: :b)
        {2000, 1200, b} = Vole.read(window: :b)
        assert {alpha(b, 2000, 50, 30), alpha(b, 2000, 204, 104)} == {0, 255}
        assert Vole.read() == {240, 160, shown}
      end
      :ok = Vole.show([@half])
      assert Vole.read() == {240, 160, shown}
    end)
    assert log |> String.split("no room for 1 layers") |> length() == 2
    # Each call of `picture/2` has its line.
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for(m <- memory, do: %{m | room: 100})) end)
    log = quiet(fn -> for _ <- 1..2, do: Vole.picture([@half, dot], @size) end)
    assert log |> String.split("no room for 1 layers") |> length() == 3
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, memory) end)
  end

  @tag skip: @skip
  test "groups with a layer come back after a lost card" do
    :ok = Vole.subscribe(self())
    :ok = Vole.show([@half, {:group, [matrix: tilt(0.5)], @pair}])
    before = Vole.read()
    quiet(fn ->
      send(Vole, {:frame, :stopped, :sys.get_state(Vole).windows.main.id, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      assert Vole.read() == before
    end)
  end

  # A scene that is green on the left and blue on the right, in passes. A blend inverts the colors above y = 80, and a white line stands from 60 to 100.
  @ground [{:render, [{:draw, LayersTest.Ground.all(), LayersTest.Ground.left(), count: 3, push: [:size]}], depth: true, clear: {0.0, 0.0, 0.0, 1.0}}]
  @line {:rect, 0, 60, 4000, 40, fill: "ffffff"}
  @turned [@line, {:group, [blend: :difference, clip: {:rect, 0, 0, 4000, 80}], [{:rect, 0, 0, 4000, 2000, fill: "ffffff"}]}]
  defp colors(name) do
    {w, _, bytes} = Vole.read(window: name)
    for {x, y} <- [{10, 20}, {w - 10, 20}, {10, 70}, {w - 10, 90}, {10, 110}, {w - 10, 110}], do: pixel(bytes, w, x, y) |> Enum.take(3) |> Enum.map(&div(&1, 255))
  end
  @over_scene [[1, 0, 1], [1, 1, 0], [0, 0, 0], [1, 1, 1], [0, 1, 0], [0, 0, 1]]
  @over_nothing [[1, 1, 1], [1, 1, 1], [0, 0, 0], [1, 1, 1], [0, 0, 0], [0, 0, 0]]
  @plain_scene [[0, 1, 0], [0, 0, 1], [1, 1, 1], [1, 1, 1], [0, 1, 0], [0, 0, 1]]

  @tag skip: @skip
  test "a blend over a scene stays right in two windows of different size, with each new size and when a window closes" do
    quiet(fn ->
      :ok = Vole.scene(@ground)
      :ok = Vole.show(@turned)
      assert {colors(:main), paint().layers_size} == {@over_scene, {{256, 256}, 3}}
      window(:b, {600, 300})
      :ok = Vole.show(@turned, window: :b)
      assert {colors(:b), colors(:main), paint().layers_size} == {@over_nothing, @over_scene, {{768, 512}, 3}}
      :ok = Vole.scene(@ground, window: :b)
      assert {colors(:b), colors(:main)} == {@over_scene, @over_scene}
      for {size, images} <- [{{100, 140}, {256, 256}}, {{900, 500}, {1024, 512}}, {{256, 256}, {256, 256}}, {{257, 200}, {512, 256}}] do
        # A picture with a blend is there while the size changes.
        capture_log(fn -> sized(:b, size) end)
        assert colors(:b) == @over_nothing
        :ok = Vole.scene(@ground, window: :b)
        assert {size, colors(:b), colors(:main), paint().layers_size} == {size, @over_scene, @over_scene, {images, 3}}
      end
      :ok = Vole.close(:b)
      assert {colors(:main), paint().layers_size} == {@over_scene, {{256, 256}, 3}}
      :ok = Vole.show([@line])
      assert {colors(:main), paint().layers_size |> elem(1)} == {@plain_scene, 0}
    end)
  end

  @tag skip: @skip
  test "with no room for the images of a blend, the scene and the other items are there" do
    :ok = Vole.scene(@ground)
    :ok = Vole.show(@turned)
    window(:b, {2000, 1200})
    :ok = Vole.scene(@ground, window: :b)
    memory = :sys.get_state(Vole).screen.memory
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for(m <- memory, do: %{m | room: 4_194_304})) end)
    log = quiet(fn ->
      for _ <- 1..2 do
        :ok = Vole.show(@turned, window: :b)
        assert {colors(:b), colors(:main)} == {@plain_scene, @over_scene}
      end
    end)
    assert log =~ "no room for 3 layers"
    # The same picture draws when there is room again.
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, memory) |> put_in([:paint, :refused], %{}) end)
    quiet(fn ->
      :ok = Vole.show(@turned, window: :b)
      assert {colors(:b), colors(:main)} == {@over_scene, @over_scene}
    end)
  end

  @tag skip: @skip
  test "a blend comes back after a lost card, over a scene and over items" do
    :ok = Vole.subscribe(self())
    window(:b, {600, 300})
    :ok = Vole.scene(@ground)
    for name <- [:main, :b], do: :ok = Vole.show(@turned, window: name)
    assert {colors(:main), colors(:b)} == {@over_scene, @over_nothing}
    quiet(fn ->
      send(Vole, {:frame, :stopped, :sys.get_state(Vole).windows.main.id, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      # A scene with shaders comes back a moment later, when its pipelines are made.
      Enum.find(1..100, fn _ -> colors(:main) == @over_scene or (Process.sleep(50) && false) end)
      assert {colors(:main), colors(:b), paint().layers_size} == {@over_scene, @over_nothing, {{768, 512}, 3}}
    end)
  end

  @tag skip: @skip
  test "a motion around a layer, in a layer and around a depth moves it as its place does" do
    # Before the start of a motion its items stand still at their first place.
    move = &{:move, &1, Vole.now() + 60_000_000, 1000, &2}
    depth = &{:group, [matrix: tilt(0.8)], &1}
    quiet(fn ->
      same([move.({40, 20}, [@half])], [{:group, [at: {40, 20}], [@half]}], 2)
      same([move.({0, 0, 0.5}, [{:group, [opacity: 0.5, around: {0, 0}], @pair}])], [{:group, [turn: 0.5], [@half]}], 2)
      same([{:group, [opacity: 0.5], [move.({40, 20}, @pair), {:rect, 0, 0, 90, 30, fill: "c0392b"}]}], [{:group, [opacity: 0.5], [{:group, [at: {40, 20}], @pair}, {:rect, 0, 0, 90, 30, fill: "c0392b"}]}], 2)
      # A depth moves on the screen, and not in its plane.
      {a, b} = {Vole.picture([depth.(@pair)], @size), Vole.picture([move.({40, 20}, [depth.(@pair)])], @size)}
      assert alpha(a, 240, 60, 30) == 255
      assert Enum.all?(20..159, fn y -> far(binary_part(b, (y * 240 + 40) * 4, 800), binary_part(a, (y - 20) * 960, 800)) <= 2 end)
    end)
  end

  @tag skip: @skip
  test "a window that gets smaller shows all of its last picture that has room, also far to the right in the world of a depth" do
    # The bright shapes stand beyond the size of the small window in their world, and the matrix brings them into it. The last one is a layer in this world.
    items = [{:group, [matrix: tilt(1.2)], [{:rect, -140, 20, 900, 300, fill: "ffffff"}, {:path, ring(9, 60), fill: "c0392b", at: {600, 200}}, {:group, [opacity: 0.5], [{:rect, 300, 60, 200, 90, fill: "000000"}, {:circle, 400, 90, 60, fill: "000000"}]}]}]
    quiet(fn ->
      window(:b, {900, 600})
      :ok = Vole.show(items, window: :b)
      sized(:b, {240, 160})
      {_, _, old} = Vole.read(window: :b)
      :ok = Vole.show(items, window: :b)
      {_, _, new} = Vole.read(window: :b)
      # The world from before is finer than the new one, so the soft edges differ by up to 63. A shape that is missing makes 200.
      assert far(old, new) <= 80
    end)
  end

  @tag skip: @skip
  test "a clip inside of a group with a clip and a mask cuts, also inside of the mask" do
    {big, small} = {{:rect, 0, 0, 60, 60}, {:rect, 0, 0, 30, 60}}
    all = [{:rect, 0, 0, 240, 160, fill: "ffffff"}]
    inside = [{:group, [clip: small], all}]
    quiet(fn ->
      for items <- [[{:group, [clip: big, mask: all], inside}], [{:group, [clip: big], [{:group, [mask: all], inside}]}], [{:group, [clip: big, mask: inside], all}], [{:group, [clip: big], inside}]] do
        a = Vole.picture(items, @size)
        assert {items, for({x, y} <- [{20, 20}, {45, 20}, {20, 70}], do: alpha(a, 240, x, y))} == {items, [255, 0, 0]}
      end
    end)
  end

  @tag skip: @skip
  test "a blend stays in a group with opacity, also when it is the only thing there" do
    one = {:rect, 0, 0, 40, 40, fill: "ff0000"}
    # A group with opacity makes half of FF0000 over 804020. With no such group the blend adds to it. Blue is the first byte.
    {held, free} = {[0x10, 0x20, 0xC0, 255], [0x20, 0x40, 0xFF, 255]}
    quiet(fn ->
      for inner <- [[one], [one, {:rect, 10, 10, 9, 9, fill: "ff0000"}]], add = {:group, [blend: :add], inner},
          {items, want} <- [{{:group, [opacity: 0.5], [add]}, held}, {{:group, [opacity: 0.5], [{:group, [at: {1, 1}], [add]}]}, held}, {{:group, [opacity: 0.5], [add, {:rect, 90, 90, 9, 9, fill: "ffffff"}]}, held}, {{:group, [at: {1, 1}], [add]}, free}] do
        a = Vole.picture([{:rect, 0, 0, 240, 160, fill: "804020"}, items], @size)
        assert Enum.zip_with(pixel(a, 240, 15, 15), want, &abs(&1 - &2)) |> Enum.max() <= 1, inspect({items, pixel(a, 240, 15, 15)})
      end
    end)
  end

  @tag skip: @skip
  test "in a depth, a turn and a scale of the item of a :many do the same as those of its places" do
    many = fn opts, places -> [{:group, [matrix: tilt(0.8)], [{:many, {:rect, -20, -10, 40, 20, [fill: "ffffff"] ++ opts}, places, []}]}] end
    quiet(fn -> same(many.([turn: 0.5, scale: 1.5, at: {5, 3}], [{70, 50}, {130, 90}]), many.([], [{75, 53, 0.5, 1.5}, {135, 93, 0.5, 1.5}]), 4) end)
  end

  test "a text in a depth has no pictures of letters, also with the scale 1" do
    text = [{:text, 20, 60, 20, "ffffff", "Vole", font: Vole.Text.font!(Elixir.Path.join(__DIR__, "fonts/DejaVuSans.ttf"))}]
    assert Drawing.make(text, size: @size).letters != %{}
    assert Drawing.make([{:group, [matrix: {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}], text}], size: @size).letters == %{}
  end

  # Groups inside of each other, each with something before the next one.
  defp deep(n, before, last), do: Enum.reduce(1..n, last, fn _, items -> [{:group, [opacity: 0.9], [before, items]}] end)

  @tag skip: @skip
  test "the limit of the layers counts the images that the card will need" do
    size = {1920, 1080}
    small = {:rect, 0, 0, 50, 50, fill: "ffffff"}
    steps = {:path, [from: {0, 0}, line: {1920, 0}, line: {1920, 1080}], fill: "c0392b"}
    # The second list of steps needs a new image of the sums, so each open group gives its first items to an image of its own.
    assert_raise ArgumentError, ~r/its groups need 60 layers/, fn -> Drawing.make(deep(60, small, [steps, steps]), size: size) end
    assert length(Drawing.make(deep(60, small, [steps]), size: size).layers) == 60
    assert length(Drawing.make(deep(20, small, [steps, steps]), size: size).layers) == 20
    :ok = Vole.show(deep(12, small, [steps, steps]))
    assert paint().layers_size == {{256, 256}, 12}
    # An image is 2048 x 1280 pixels then, and 25 of them have 256 MB.
    assert_raise ArgumentError, ~r/its groups need 28 layers/, fn -> Drawing.make(deep(27, @half, [small]), size: size) end
    assert length(Drawing.make(deep(24, @half, [small]), size: size).layers) == 48
  end

  @tag skip: @skip
  test "a picture that needs too many images at its size comes without these groups" do
    memory = :sys.get_state(Vole).screen.memory
    # So the test fills no card when the limit is wrong.
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for(m <- memory, do: %{m | room: 100})) end)
    drawing = Drawing.make([deep(30, @half, @pair), {:rect, 200, 100, 9, 9, fill: "ffffff"}], size: {240, 160})
    log = quiet(fn ->
      {:ok, a} = GenServer.call(Vole, {:picture, drawing, {2000, 1200}, {:bgra8, {0, 0, 0, 0}}})
      assert {alpha(a, 2000, 50, 30), alpha(a, 2000, 204, 104)} == {0, 255}
    end)
    assert log =~ "all layers together have a limit"
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, memory) end)
  end

  @tag skip: @skip
  test "old images for groups and sums go when another window needs larger ones, and the last ones when their window closes" do
    # What stands on the card for groups and sums, and what `Vole` uses of it.
    images = fn -> with(st <- :sys.get_state(Vole), do: {for({id, %{format: f}} <- st.card.inner, f in [:screen, :r16f], do: id) |> Enum.sort(), Enum.sort([st.paint.sums.id | for(i <- Tuple.to_list(st.paint.layers), do: i.id)])}) end
    settled = fn ->
      # The messages to draw again are in the mailbox of `Vole` before the first of these calls.
      for _ <- 1..3, do: :sys.get_state(Vole)
      {all, used} = images.()
      assert all == used
    end
    items = [@half, {:path, ring(7, 40), fill: "c0392b", at: {60, 60}}]
    quiet(fn ->
      :ok = Vole.show(items)
      {_, _, shown} = Vole.read()
      for {name, size} <- [b: {600, 300}, c: {900, 600}] do
        window(name, size)
        :ok = Vole.show(items, window: name)
        settled.()
      end
      assert %{layers_size: {{1024, 768}, 1}, sums_size: {3840, 2560}} = paint()
      sized(:c, {1100, 600})
      settled.()
      assert Vole.read() == {240, 160, shown}
      :ok = Vole.show([])
      :ok = Vole.close(:c)
      assert %{layers_size: {{768, 512}, 1}, sums_size: {2560, 1280}, needs: needs} = paint()
      assert Map.keys(needs) == [:b]
      settled.()
      :ok = Vole.close(:b)
      assert %{layers: {}, needs: needs, sums_size: {4, 4}} = paint()
      assert needs == %{}
      settled.()
    end)
  end

  @tag skip: @skip, timeout: 60_000
  test "no group of a stranger ends Vole: it draws, or it raises in the caller" do
    vole = Process.whereis(Vole)
    :rand.seed(:exsss, {1, 2, 3})
    wrong = fn items -> assert_raise(ArgumentError, fn -> Vole.picture(items, @size) end) end
    nest = fn n, opts -> Enum.reduce(1..n, @pair, fn _, items -> [{:group, opts, [items, {:rect, 9, 9, 50, 9, fill: "c0392b80"}]}] end) end
    number = fn -> Enum.random([0, 0, 1, -1, :rand.normal(), :rand.normal() * 100, :rand.normal() / 100, 1.0e-300, -1_048_576, 1_048_576]) end
    quiet(fn ->
      results = for i <- 1..150 do
        matrix = List.to_tuple(for _ <- 1..16, do: number.())
        inner = if(rem(i, 3) == 0, do: [{:group, [matrix: tilt(:rand.uniform() * 6), opacity: 0.5], @pair}], else: @pair)
        try do
          byte_size(Vole.picture([{:group, [matrix: matrix], inner}], {64, 48}))
        rescue
          ArgumentError -> :raised
        end
      end
      # Most of them draw.
      assert Enum.count(results, &(&1 == 64 * 48 * 4)) > 75
      for bad <- [Tuple.duplicate(1, 15), Tuple.duplicate(:a, 16), put_elem(tilt(1), 3, 2_000_000)], do: wrong.([{:group, [matrix: bad], @pair}])
      for bad <- [[mask: 1], [mask: [:no]], [blend: :no], [opacity: -1], [matrix: tilt(1), at: {1, 1}]], do: wrong.([{:group, bad, @pair}])
      mask = Enum.reduce(1..20, @pair, fn _, mask -> [{:group, [mask: mask], @pair}] end)
      for items <- [nest.(64, opacity: 0.99), nest.(40, matrix: tilt(0.01)), mask, nest.(30, blend: :screen)], do: assert(byte_size(Vole.picture(items, @size)) == 240 * 160 * 4)
      wrong.(nest.(65, opacity: 0.99))
      wrong.(List.duplicate(@half, 1025))
      # So many large ones cost the card too much time.
      deep = &Drawing.make(List.duplicate({:group, [matrix: tilt(0)], [{:rect, 0, 0, 1920, 1080, fill: "ffffff"}]}, &1), size: {1920, 1080})
      assert length(deep.(50).layers) == 50
      assert_raise ArgumentError, ~r/asks too much/, fn -> deep.(60) end
    end)
    assert Process.whereis(Vole) == vole
  end
end
