# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule ShapesTest do
  use ExUnit.Case
  alias Vole.{Arena, Drawing, Path}

  @skip Vole.TestSetup.skip()
  @square [from: {0, 0}, line: {40, 0}, line: {40, 40}, line: {0, 40}, close: true]
  defp star(n), do: Path.points(for i <- 0..(n - 1), do: {100 + 90 * :math.cos(i * 2.4), 100 + 90 * :math.sin(i * 2.4)})
  defp ways(items), do: for({way, _} <- Drawing.make(items).pieces, do: way)

  test "each shape takes its way, and neighbors of one way are one piece" do
    assert ways([{:rect, 0, 0, 9, 9, fill: "000000"}, {:circle, 0, 0, 2, fill: "000000"}, {:rect, 0, 0, 9, 9, fill: "000000", radius: 3, turn: 1, scale: 2}]) == [:plain]
    path = {:path, Path.new(@square), fill: "000000"}
    assert ways([path, {:line, {0, 0}, {1, 1}, 1, "000000"}, path, {:rect, 0, 0, 9, 9, fill: "000000", turn: 1}, {:circle, 0, 0, 1.9, fill: "000000"}, {:ellipse, 0, 0, 5, 9, fill: "000000"}, {:circle, 0, 0, 9, fill: "000000", scale: {1, 2}}]) == [:area, :plain, :area]
    # The fill is below the stroke. With no width nothing is drawn.
    assert ways([{:circle, 0, 0, 9, stroke: {2, "ffffff"}, fill: "000000"}]) == [:plain, :area]
    assert ways([{:path, Path.new(@square), fill: "000000", scale: {1, 0}}]) == []
    assert %{pieces: [plain: <<-14.0::float-little-32, -29.0::float-little-32, _::binary>>]} = Drawing.make([{:circle, -5, -20, 9, fill: "000000"}])
    # Two of the same size are one path.
    assert %{shapes: [_]} = Drawing.make(for i <- 1..5, do: {:rect, i * 50, 0, 40, 40, fill: "000000", turn: i})
  end

  test "a list inside of a list is the same picture as a flat one" do
    [a, b, c] = for i <- 1..3, do: {:rect, i * 20, 0, 9, 9, fill: "000000"}
    move = &{:move, {9, 0}, 1000, 100, &1}
    assert Drawing.make([a, [], [[b], c], move.([a, [b, [c]]])], now: 0) == Drawing.make([a, b, c, move.([a, b, c])], now: 0)
    assert %ArgumentError{} = catch_error(Drawing.make([[a, [:wrong]]]))
  end

  test "a triangle has a record for itself and one for each edge that no other triangle has" do
    [a, b, c, d] = for p <- [{0, 0}, {9, 0}, {0, 9}, {9, 9}], do: {p, "ff0000"}
    count = fn items -> div(byte_size(Drawing.make(items).pieces[:plain]), Vole.Shader.size(Vole.ItemShaders.Item)) end
    assert count.([{:triangles, [a, b, c], []}]) == 4
    assert count.([{:triangles, [a, b, c, d, c, b], []}]) == 6
    assert %{pieces: [], stops: ""} = Drawing.make([{:triangles, [], []}])
    assert byte_size(Drawing.make([{:triangles, [a, b, c], []}, {:triangles, [a, b, c], at: {5, 5}}]).stops) == 6 * 32
    for {points, opts} <- [{[a, b], []}, {[a, b, {{0, 9}, "red"}], []}, {[a, b, {{0, 1_048_577}, "ff0000"}], []}, {[a, b, {0, 9}], []}, {[a, b, c], [fill: "ff0000"]}, {[a, b, c], [scale: nil]}] do
      assert %ArgumentError{} = catch_error(Drawing.make([{:triangles, points, opts}])), inspect({points, opts})
    end
    assert_raise ArgumentError, ~r/at most 1048576 items/, fn -> Drawing.make([{:triangles, List.duplicate(a, 3 * 1_048_576), []}]) end
  end

  test "wrong and huge items raise in the caller" do
    path = Path.new(@square)
    far = 1_048_577
    for item <- [{:path, path, []}, {:path, [:no], fill: "000000"}, {:path, path, fill: "red"}, {:path, path, fill: "000000", rule: :other}, {:path, path, fill: "000000", round: 1}, {:path, path, stroke: {1, "000000", dash: [0]}},
                 {:path, path, stroke: {far, "000000"}}, {:path, path, fill: "000000", at: {far, 0}}, {:path, path, fill: "000000", scale: far}, {:path, path, fill: "000000", turn: nil}, {:rect, far, 0, 1, 1, fill: "000000"},
                 {:rect, 0, 0, -1, 1, fill: "000000"}, {:circle, 0, 0, -1, fill: "000000"}, {:circle, 0, far, 1, stroke: {1, "000000"}}, {:move, {0, 0}, 0, 900_001, []}, {:rect, 0, 0, 9, 9, fill: "000000", shadow: [{{0, 1}, -1, "000000"}]}, {:rect, 0, 0, 9, 9, fill: "000000", shadow: [{{0, far}, 1, "000000"}]},
                 {:circle, 0, 0, 9, fill: "000000", shadow: [{{0, 1}, 1, "red"}]}, {:circle, 0, 0, 9, fill: "000000", shadow: {{0, 1}, 1, "000000"}}, {:circle, 0, 0, 9, shadow: [{{0, 1}, 1, "000000"}]},
                 {:path, path, fill: "000000", shadow: [{{0, 1}, 1, "000000"}]}, {:move, {0, 0, "1"}, 0, 1, []}, {:move, {0, far}, 0, 1, []}, {:move, {0, 0}, Vole.now() + 900_000_000, 1000, []}] do
      assert %ArgumentError{} = catch_error(Drawing.make([item])), inspect(item)
    end
    # An error of a task raises here too, and the caller lives.
    many = for i <- 1..20, do: {:path, path, stroke: {i, "000000", if(i == 20, do: [join: :none], else: [])}}
    assert %ArgumentError{} = catch_error(Drawing.make(many))
    assert %{shapes: shapes} = Drawing.make(Enum.take(many, 19))
    assert length(shapes) == 19
  end

  test "a path with foreign bytes raises" do
    path = Path.new(@square)
    <<box::binary-16, count::little-32, rows::little-32, levels::little-32, rest::binary>> = path.block
    whole = byte_size(path.block)
    bad = [<<box::binary, count + 1::little-32, rows::little-32, levels::little-32, rest::binary>>, <<box::binary, count::little-32, rows::little-32, 40::little-32, rest::binary>>,
      binary_part(path.block, 0, whole - 4), binary_part(path.block, 0, whole - 4) <> <<0xFFFFFFFF::32>>, "short"]
    for block <- bad, do: assert_raise(ArgumentError, ~r/wrong bytes/, fn -> Drawing.make([{:path, %{path | block: block}, fill: "000000"}]) end)
  end

  test "a picture that asks too much of the card raises" do
    path = star(1000)
    assert %{shapes: [_]} = Drawing.make([{:path, path, fill: "000000"}], size: {200, 200})
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(for(_ <- 1..5000, do: {:path, path, fill: "000000", scale: 40}), size: {4000, 4000}) end
    # A formula counts too: each item is as large as the picture, and it comes there by its numbers, its scale or its motion.
    size = {1000, 1000}
    huge = {:rect, 0, 0, 5000, 5000, fill: "00000001"}
    small = {:rect, 0, 0, 9, 9, fill: "000000"}
    for item <- [huge, {:rect, 0, 0, 5, 5, fill: "00000001", scale: 1000}, {:move, {2000, 0}, Vole.now(), 60_000, [{:rect, 5000, 0, 1000, 1000, fill: "00000001"}]}, {:line, {0, 0}, {1000, 1000}, 2, "000000"},
                 {:wave, 0, 500, 1000, "000000", height: 500}, {:triangles, [{{0, 0}, "000000"}, {{1000, 0}, "000000"}, {{0, 1000}, "000000"}], []}] do
      assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(List.duplicate(item, 10_100), size: size) end
      assert Drawing.make(List.duplicate(item, 9000), size: size)
    end
    assert Drawing.make(List.duplicate({:rect, 5000, 0, 5000, 5000, fill: "000000"}, 10_100) ++ List.duplicate(small, 100_000), size: size)
  end

  test "the caller keeps the paths of its last picture" do
    items = [{:path, star(5), stroke: {3, "000000", join: :bevel, cap: :round}}]
    same = [{:path, star(5), stroke: {3, "ff0000", cap: :round, join: :bevel}}]
    [{_, bytes}] = Drawing.make(items, keep: :test).shapes
    [{_, again}] = Drawing.make(same, keep: :test).shapes
    assert :erts_debug.same(bytes, again)
    catch_error(Drawing.make([:wrong], keep: :test))
    assert map_size(Process.get({Drawing, :test})) == 1
    Drawing.make([], keep: :test)
    assert Process.get({Drawing, :test}) == %{}
  end

  @tag skip: @skip
  test "the card draws them, and the paths go with the last picture" do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: ShapesTest.S)
    {:ok, _} = Vole.open(supervisor: ShapesTest.S, window: false, size: {100, 100}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    log = ExUnit.CaptureLog.capture_log(fn ->
      at = fn bytes, x, y -> binary_part(bytes, (y * 100 + x) * 4, 3) end
      square = Path.new(@square)
      # The order of the items is the order on the screen, also over a change of the way.
      items = [{:path, square, fill: "ff0000"}, {:rect, 20, 0, 40, 40, fill: "00ff00"}, {:path, square, fill: "0000ff", at: {40, 0}}, {:rect, 0, 60, 30.5, 20, fill: "ffffff"}]
      bytes = Vole.picture(items, {100, 100})
      assert {at.(bytes, 10, 10), at.(bytes, 30, 10), at.(bytes, 50, 10), at.(bytes, 90, 10)} == {<<0, 0, 255>>, <<0, 255, 0>>, <<255, 0, 0>>, <<0, 0, 0>>}
      assert_in_delta :binary.first(at.(bytes, 30, 70)), 128, 1
      assert :sys.get_state(Vole).arena.blocks == %{}

      # The card mixes the colors. Two triangles with a side in common have no line between them, and the outer sides are soft.
      corners = [{{0, 0}, "ff0000"}, {{90, 0}, "00ff00"}, {{0, 90}, "0000ff"}]
      for {a, b} <- Enum.zip(:binary.bin_to_list(at.(Vole.picture([{:triangles, corners, []}], {100, 100}), 29, 29)), [83, 83, 88]), do: assert_in_delta(a, b, 1)
      [a, b, c, d] = for p <- [{0, 0}, {60, 3}, {4, 60}, {63, 63}], do: {p, "ffffff80"}
      two = Vole.picture([{:triangles, [a, b, c, d, c, b], at: {20, 10}, turn: 0.1}], {100, 100})
      assert for(x <- 30..65, y <- 25..60, uniq: true, do: at.(two, x, y)) == [<<128, 128, 128>>]
      half = Vole.picture([{:triangles, [{{10, 10}, "ffffff"}, {{90, 10}, "ffffff"}, {{10, 90}, "ffffff"}], at: {0.25, 0}}], {100, 100})
      assert [0, 191, 255] = for(x <- 9..11, do: :binary.first(at.(half, x, 40)))

      # A shadow stands beside its shape here. Half a pixel inside of its edge it has 55 of 100, as a curve of the bell with a deviation of 4 pixels, also when the scale is not in its numbers.
      shadow = &Vole.picture([{:rect, 0, 0, 40, 40, fill: "000000", shadow: [{{100, 0}, 4, "ffffff"}], at: {-80, 20}, scale: &1, around: {100, 0}}], {100, 100})
      for scale <- [1, {1, 1.001}], {x, want} <- [{8, 0}, {20, 140}, {40, 255}, {59, 140}], do: assert_in_delta(:binary.first(at.(shadow.(scale), x, 40)), want, 2)

      :ok = Vole.show(items)
      first = Vole.read()
      assert [{_, _, place}] = Map.values(:sys.get_state(Vole).arena.blocks)
      assert place != nil
      assert catch_error(Vole.show([{:circle, 0, 0, -1, fill: "000000"}]))
      assert Vole.read() == first
      # More than 4 MB, so a larger buffer comes, and the picture stays right. These paths stand outside, because the software driver is slow.
      large = for i <- 1..30, do: {:path, Path.new(for(j <- 1..2500, do: {if(j == 1, do: :from, else: :line), {j * 0.04, 50 + rem(j * i, 7) + rem(j, 2) * i}})), fill: "101010", at: {500, 0}}
      :ok = Vole.show(large ++ items)
      assert %{size: size, blocks: blocks} = :sys.get_state(Vole).arena
      assert size > 4_194_240 and map_size(blocks) == 31
      assert at.(elem(Vole.read(), 2), 10, 10) == <<255, 0, 0>>
      # A crash brings the same picture again.
      now = Vole.read()
      pid = GenServer.whereis(Vole)
      Process.exit(pid, :kill)
      until(fn -> GenServer.whereis(Vole) not in [nil, pid] and :sys.get_state(Vole).card.making == 0 end)
      assert Vole.read() == now
      :ok = Vole.show([])
      Vole.read()
      until(fn -> :sys.get_state(Vole).arena.blocks == %{} end)
    end)
    refute log =~ "Vulkan's test layer"
    Vole.close()
  end

  @tag skip: @skip
  test "the turn of a motion: at three times, the picture is the same as with this turn in each item" do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: ShapesTest.T)
    {:ok, _} = Vole.open(supervisor: ShapesTest.T, window: false, size: {16, 16}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{reg: Elixir.Path.join(__DIR__, "fonts/DejaVuSans.ttf")})
    size = {300, 200}
    items = fn turn, {dx, dy} ->
      at = &[at: {&1 + dx, &2 + dy}, turn: &3 + turn]
      [{:rect, 0, 0, 60, 30, [fill: "c0392b", shadow: [{{5, 9}, 3, "ffffff80"}]] ++ at.(40, 30, 0)}, {:rect, 0, 0, 50, 40, [fill: "2f80ed", radius: 9, stroke: {3, "ffffff"}, shadow: [{{0, 9}, 2, "ff00ff"}], around: {25, 20}] ++ at.(150, 40, 0.3)},
       {:path, star(5), [fill: "f1c40f", scale: {0.5, 0.3}, around: {100, 100}] ++ at.(100, 60, 0.2)}, {:ellipse, 5, 0, 30, 15, [stroke: {4, "27ae60"}] ++ at.(60, 120, -1)}]
    end
    move = fn from, rest, items -> {:move, from, Vole.now() - round((1 - rest) * 900_000_000), 900_000, items} end
    log = ExUnit.CaptureLog.capture_log(fn ->
      for rest <- [1, 0.75, 0.3], k = rest ** 3 do
        a = Vole.picture([move.({40, -20, 2}, rest, items.(0, {0, 0}))], size)
        b = Vole.picture(items.(2 * k, {40 * k, -20 * k}), size)
        assert most(a, b) <= 3
      end
      # With nearly no turn, all other items stand as with none. The text is over 40 pixels, because a smaller one has pictures of its letters when it does not turn.
      photo = Vole.Card.image({4, 4, :binary.copy(<<0, 128, 128, 128>>, 16)})
      others = [{:text, 20.25, 61, 60, "ffffff", "Vole", []}, {:line, {20, 80}, {90, 70}, 3, "ff0000"}, {:image, 150, 50, 60, 60, photo, []}, {:wave, 20, 120, 0, "00ff00", []}, {:rect, 100, 100, 40.5, 40, fill: "0000ff"}]
      assert most(Vole.picture(others, size), Vole.picture([move.({0, 0, 1.0e-7}, 1, others)], size)) <= 1
      Vole.picture([move.({40, 30, 0.4}, 1, others)], size) |> save(size, "turned.png")
    end)
    refute log =~ "Vulkan's test layer"
    Vole.close()
  end

  # The rectangle {15, 20, 60, 40} with the radii {20, 0, 8, 0}, written corner by corner.
  @tab [from: {35, 20}, line: {75, 20}, line: {75, 52}, arc: {{67, 52}, 8, 0, :math.pi() / 2}, line: {15, 60}, line: {15, 40}, arc: {{35, 40}, 20, :math.pi(), :math.pi() * 1.5}, close: true]
  @four {20, 0, 8, 0}

  test "four radii: equal ones are one, two without room make all smaller, and wrong ones raise" do
    white = [fill: "ffffff"]
    of = fn r, {w, h} -> Drawing.make([{:rect, 5, 9, w, h, [radius: r, stroke: {2, "ff0000"}, shadow: [{{0, 3}, 4, "00000080"}]] ++ white}, {:group, [clip: {:rect, 5, 9, w, h, radius: r}], [{:rect, 0, 0, 99, 99, white}]}], now: 0) end
    assert of.({12, 12, 12, 12}, {60, 40}) == of.(12, {60, 40})
    assert of.({0, 0, 0, 0}, {60, 40}) == of.(0, {60, 40})
    assert of.({90, 90, 90, 90}, {60, 40}) == of.(20, {60, 40})
    # The left side has room for half of 30 and 10.
    assert of.({30, 30, 0, 10}, {40, 20}) == of.({15.0, 15.0, 0.0, 5.0}, {40, 20})
    refute of.({12, 12, 12, 0}, {60, 40}) == of.(12, {60, 40})
    assert Drawing.make([{:rect, 5, 9, 0, 40, [radius: @four] ++ white}]).pieces == []
    for r <- [{1, 2, 3}, {}, {1, 2, 3, -4}, {1, 2, 3, nil}, {1, 2, 3, 4, 5}], item <- [{:rect, 0, 0, 9, 9, [radius: r] ++ white}, {:group, [clip: {:rect, 0, 0, 9, 9, radius: r}], []}] do
      assert %ArgumentError{} = catch_error(Drawing.make([item])), inspect(item)
    end
    # At opacity 0 the clip is a mask, which this blend cannot have beside a mask. The text fits to a rectangle too.
    frost = [behind: {:blur, 2}, mask: [{:rect, 0, 0, 9, 9, white}], blend: :src_in, opacity: 0, clip: {:rect, 0, 0, 9, 9, radius: @four}]
    assert_raise ArgumentError, ~r/cannot have this clip:. Take a rectangle with one radius/, fn -> Drawing.make([{:group, frost, []}]) end
  end

  @tag skip: @skip
  test "a rectangle with four radii is its path, as a fill and as a clip, and each quarter of its shadow has its radius" do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: ShapesTest.C)
    {:ok, _} = Vole.open(supervisor: ShapesTest.C, window: false, size: {16, 16}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    size = {100, 80}
    all = {:rect, -500, -500, 1000, 1000, fill: "ffffff"}
    log = ExUnit.CaptureLog.capture_log(fn ->
      for stand <- [[], [at: {30.3, -12.6}, turn: 0.4], [scale: {1.3, -0.7}, at: {0, 70}], [opacity: 0.5]] do
        path = Vole.picture([{:group, stand, [{:path, @tab, fill: "ffffff"}]}], size)
        assert most(path, Vole.picture([{:group, stand, [{:rect, 15, 20, 60, 40, fill: "ffffff", radius: @four}]}], size)) <= 2, inspect(stand)
        assert most(path, Vole.picture([{:group, stand ++ [clip: {:rect, 15, 20, 60, 40, radius: @four}], [all]}], size)) <= 2, inspect(stand)
      end
      # In a depth. The item stands inside of the box, so both flat worlds have the same size.
      deep = &Vole.picture([{:group, [matrix: {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0.002, 0, 0, 1}], [{:group, [&1], [{:rect, 16, 21, 58, 38, fill: "ffffff"}]}]}], size)
      assert most(deep.({:mask, [{:path, @tab, fill: "ffffff"}]}), deep.({:clip, {:rect, 15, 20, 60, 40, radius: @four}})) <= 2
      line = &Vole.picture([&1], size)
      assert most(line.({:path, @tab, stroke: {5, "ffffff", dash: [9, 4]}}), line.({:rect, 15, 20, 60, 40, stroke: {5, "ffffff", dash: [9, 4]}, radius: @four})) <= 2

      # The shape stands outside, so only the shadow shows. The middle of the box is {50, 40}.
      shadow = fn r, blur -> Vole.picture([{:rect, 20, 220, 60, 40, fill: "ffffff", radius: r, shadow: [{{0, -200}, blur, "ffffff"}]}], size) end
      at = fn bytes, x, y -> :binary.at(bytes, (y * 100 + x) * 4) end
      {four, [a, b, c, d]} = {shadow.({16, 0, 8, 4}, 2), for(r <- [16, 0, 8, 4], do: shadow.(r, 2))}
      for x <- 0..99, y <- 0..79 do
        one = if(y < 40, do: if(x < 50, do: a, else: b), else: if(x < 50, do: d, else: c))
        assert_in_delta at.(four, x, y), at.(one, x, y), 1, "#{x}, #{y}"
      end
      # Three pixels inside of the corner: outside of the round one, and in the sharp one.
      assert at.(four, 22, 22) < 40 and at.(four, 77, 22) > 120
      # With this blur, the radius 20 comes to 26, over half of the side. The quarters still meet: no step shows on the two lines between them.
      wide = shadow.({20, 0, 0, 0}, 10)
      assert Enum.max(for(y <- 0..79, do: abs(at.(wide, 49, y) - at.(wide, 50, y))) ++ for(x <- 0..99, do: abs(at.(wide, x, 39) - at.(wide, x, 40)))) <= 1
    end)
    refute log =~ "Vulkan's test layer", log
    Vole.close()
  end
  defp most(a, b), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, fn a, b, m -> max(m, abs(a - b)) end)
  defp save(bytes, {w, _}, name), do: Vole.Png.write(Vole.TestSetup.out(name), w, for(<<b, g, r, a <- bytes>>, into: <<>>, do: <<r, g, b, a>>))
  defp until(f), do: f.() || (Process.sleep(20); until(f))

  test "a block has one place for all that use it" do
    a = %Arena{} |> Arena.hold([{1, "a"}]) |> Arena.hold([{1, "a"}, {2, "b"}]) |> Arena.release([{1, "a"}])
    assert Map.keys(a.blocks) == [1, 2]
    assert Arena.release(a, [{1, "a"}, {2, "b"}]).blocks == %{}
  end
end
