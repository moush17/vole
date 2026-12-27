# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule SumsTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Drawing, Path, Sums}

  @skip Vole.TestSetup.skip()
  @red "c0392b80"
  defp ways(items), do: for(piece <- Drawing.make(items).pieces, do: elem(piece, 0))
  # The largest difference of one byte.
  defp far(a, b), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(abs(&1 - &2), &3))
  defp same(items, other, size, most) do
    {a, b} = {Vole.picture(items, size), Vole.picture(other, size)}
    assert Enum.uniq(for <<p::32 <- b>>, do: p) |> length() > 1
    assert far(a, b) <= most
  end
  defp ring(n, r), do: [{:from, {r, 0}} | for(i <- 1..(n - 1), do: {:line, {r * :math.cos(i * 6.283185 / n), r * :math.sin(i * 6.283185 / n)}})]
  defp spikes(n, w, h), do: [{:from, {0, h}} | Enum.flat_map(0..(n - 1), &[line: {w * (&1 + 0.5) / n, 0}, line: {w * (&1 + 1) / n, h}])]
  # A clean path with 600 curves in one row.
  defp comb(w, h), do: Path.new(spikes(300, w, h))
  # 40 half transparent shapes, each over the ones before, some turned and one partly outside.
  defp pile(make, r), do: for(i <- 0..39, do: {:path, make.(ring(5 + rem(i, 7), r)), fill: Enum.at([@red, "0a5a6180", "8e6c1f80"], rem(i, 3)), at: {20 + 4 * i, 60 + 9 * rem(i, 5)}, turn: i / 7, scale: {1, 0.8}})

  setup_all do
    if !@skip do
      Vole.TestSetup.no_demo()
      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: SumsTest.S)
      {:ok, _} = Vole.open(supervisor: SumsTest.S, window: false, size: {300, 200}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
      # Before the next file opens it.
      on_exit(fn -> try do Supervisor.stop(SumsTest.S) catch :exit, _ -> :ok end end)
    end
    :ok
  end

  test "a list of steps takes the way :sum, and a path takes it over the border when that costs less" do
    list = ring(9, 20)
    assert ways([{:path, list, fill: @red}, {:path, Path.new(list), fill: @red}, {:path, list, stroke: {2, @red}}]) == [:sum, :area, :sum]
    assert ways([{:group, [clip: {:rect, 0, 0, 9, 9}], [{:path, list, fill: @red}]}]) == [:sum]
    assert [{:area, _, _}] = Drawing.make([{:many, {:path, list, fill: @red}, [{0, 0}], []}]).pieces
    assert comb(400, 300).fullest > Sums.border()
    assert ways([{:path, comb(400, 300), fill: @red}]) == [:sum]
    # Large frames inside of each other cost more in this way.
    frames = Path.new(for n <- 0..299, i = n / 5, {a, b} = if(rem(n, 2) == 0, do: {i, 900 - i}, else: {900 - i, i}), step <- [from: {a, i}, line: {b, i}, line: {b, 900 - i}, line: {a, 900 - i}, close: true], do: step)
    assert frames.fullest > Sums.border()
    assert ways([{:path, frames, fill: @red}]) == [:area]
    assert ways([{:path, [from: {0, 0}, line: {9, 0}], fill: @red}]) == []
  end

  test "a path of 65,537 curves raises, a wrong list raises, and so do too many curves in one picture" do
    assert_raise ArgumentError, ~r/at most 65536 curves/, fn -> Drawing.make([{:path, ring(65_537, 500), fill: @red}]) end
    assert [{:sum, _}] = Drawing.make([{:path, ring(65_536, 500), fill: @red}]).pieces
    assert_raise ArgumentError, ~r/lists of steps/, fn -> Drawing.make(for(_ <- 1..17, do: {:path, ring(65_536, 5), fill: @red})) end
    for bad <- [[line: {0, 0}], [from: {0, 0}, line: {2_000_000, 0}], [:no]], do: assert_raise(ArgumentError, fn -> Drawing.make([{:path, bad, fill: @red}]) end)
    assert_raise ArgumentError, ~r/rule:/, fn -> Drawing.make([{:path, ring(5, 5), fill: @red, rule: :no}]) end
  end

  # How often the curves go around a point, from the ways that they cross its row on the left.
  defp winding(curves, {x, y}) do
    Enum.sum_by(curves, fn {a, b, c, d, e, f} ->
      if min(b, f) <= y and y < max(b, f) do
        # Where the height is `y`: each curve goes only up or only down.
        t = Enum.reduce(1..40, {0.0, 1.0}, fn _, {low, high} -> with(m <- (low + high) / 2, v <- (1 - m) ** 2 * b + 2 * m * (1 - m) * d + m * m * f, do: if((v <= y) == (f > b), do: {m, high}, else: {low, m})) end) |> elem(0)
        if((1 - t) ** 2 * a + 2 * t * (1 - t) * c + t * t * e < x, do: if(f > b, do: 1, else: -1), else: 0)
      else
        0
      end
    end)
  end
  defp curves({{:sum, <<_::binary-16, edges::binary>>}, _}), do: for(<<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32, e::float-little-32, f::float-little-32, _::binary-4 <- edges>>, do: {a, b, c, d, e, f})

  test "a long outline is cut into short parts, and no winding number changes" do
    :rand.seed(:exsss, {1, 2, 3})
    at = fn -> {200 * :rand.uniform(), 200 * :rand.uniform()} end
    wild = fn close -> [{:from, at.()} | for(i <- 1..30, do: if(rem(i, 5) == 0, do: {:curve, {at.(), at.(), at.()}}, else: {:line, at.()}))] ++ close end
    # The same outline in one piece.
    whole = fn steps, stroke -> %Path{steps: if(stroke, do: Path.Stroke.new(steps, stroke, 0.05), else: steps)} |> Path.parts(nil, 1) |> Enum.concat() end
    for close <- [[], [close: true]], stroke <- [nil, {9, []}, {3, join: :round, cap: :round}, {12, join: :bevel, start_cap: :square}, {5, join: :miter, dash: [70, 9]}, {40, join: :round, dash: [70, 9]}] do
      steps = wild.(close)
      made = %Path{steps: steps} |> Path.parts(stroke, 1) |> Sums.new() |> curves()
      for p <- for(_ <- 1..300, do: at.()), do: assert({stroke, close, p, winding(made, p)} == {stroke, close, p, winding(whole.(steps, stroke), p)})
    end
    # Also from the block of a clean path with a hole.
    path = Path.new(ring(200, 90) ++ [close: true] ++ Enum.map(ring(90, 40), fn {k, {x, y}} -> {k, {x, -y}} end))
    for {x, n} <- [{0.5, 0}, {60.5, 1}, {99.5, 0}], do: assert(abs(winding(curves(Sums.block(path.block)), {x, 3.3})) == n)
    # A line over the whole window fills few pixels.
    {_, {_, area, _, _}} = %Path{steps: [{:from, {0, 0}} | for(i <- 1..1000, do: {:line, {2 * i, 100 * rem(i, 2)}})]} |> Path.parts({3, []}, 1) |> Sums.new()
    assert area < 2_000_000
  end

  test "an item in a motion counts its whole way, and lists that fill more than 32 images raise" do
    size = {1920, 1080}
    move = fn items -> {:move, {1900, 1000}, Vole.now(), 1000, items} end
    small = {:path, ring(3, 5), fill: @red, at: {9, 9}}
    assert_raise ArgumentError, ~r/too much of the card.* 33 images/, fn -> Drawing.make(List.duplicate(move.([small]), 33), size: size) end
    assert [{:sum, _}] = Drawing.make(List.duplicate(move.([small]), 32), size: size).pieces
    # These cover few pixels, but no two pairs share an image.
    box = &{:path, [from: {0.1, 0.1}, line: {&1 - 0.1, 0.1}, line: {&1 - 0.1, &2 - 0.1}, line: {0.1, &2 - 0.1}], fill: @red}
    assert_raise ArgumentError, ~r/too much of the card/, fn -> Drawing.make(List.duplicate([box.(961, 1), box.(1, 1080)], 40), size: size) end
    # A clean path has the other way.
    {path, small} = {{:path, comb(400, 300), fill: @red}, {:path, comb(40, 30), fill: @red}}
    ways = fn items, size -> for(piece <- Drawing.make(items, size: size).pieces, do: {elem(piece, 0), div(byte_size(elem(piece, 1)), Vole.Shader.size(Vole.ItemShaders.Item))}) end
    assert {ways.([small], size), ways.([move.([small])], size)} == {[sum: 1], [area: 1]}
    assert ways.(List.duplicate(path, 40), {420, 300}) == [sum: 32, area: 8]
    # The lists alone fill 1 image, and the paths alone too. One after the other they fill two for each pair.
    thin = {:path, comb(400, 300), fill: @red, scale: {0.002, 1}}
    assert [{:sum, _}] = Drawing.make(List.duplicate(thin, 40), size: {420, 300}).pieces
    assert ways.(List.duplicate([box.(419, 1), thin], 40), {420, 300}) |> Keyword.get_values(:area) |> Enum.sum() == 40
  end

  test "a picture has at most 1,024 lists of steps, and a clean path over it takes the way :area" do
    list = {:path, ring(3, 5), fill: @red, at: {9, 9}}
    assert_raise ArgumentError, ~r/at most 1024 lists.* 1025/, fn -> Drawing.make(List.duplicate(list, 1025)) end
    assert ways(List.duplicate(list, 1024)) == [:sum]
    path = {:path, comb(400, 300), fill: @red, scale: 0.1}
    assert ways([path]) == [:sum]
    assert ways([List.duplicate(list, 1023), path, path]) == [:sum, :area]
  end

  test "each place in the image stands alone, and a full image begins again" do
    {places, _} = Enum.map_reduce([{60, 40}, {40, 90}, {1, 5}, {100, 10}, {100, 100}, {0, 0}], {0, 0, 0, 0}, fn size, shelf -> with({n, to, shelf} <- Sums.place(shelf, size, {100, 100}), do: {{n, to}, shelf}) end)
    assert places == [{0, {0, 0}}, {0, {60, 0}}, {0, {0, 90}}, {1, {0, 0}}, {2, {0, 0}}, {2, {100, 0}}]
    assert Sums.pixels({-3.5, 2.2, 7.1, 400}, {50, 60}) == {0, 2, 8, 58}
    assert Sums.pixels({60, 0, 70, 9}, {50, 60}) == {0, 0, 0, 0}
    assert {Sums.grid({1920, 1080}, 16_384), Sums.grid({5120, 1440}, 16_384), Sums.grid({9000, 20}, 16_384)} == {4, 2, 1}
  end

  @tag skip: @skip
  test "40 half transparent paths over each other are as in the way :area, also when the image is full two times" do
    # The letters beside them and the wave are drawn too, so each part of the picture comes back in its order.
    around = fn pile -> [{:rect, 0, 0, 300, 90, fill: "f1ece0"}, Enum.take(pile, 20), {:circle, 90, 80, 30, fill: "2b2118"}, Enum.drop(pile, 20), {:rect, 60, 60, 40, 9, fill: "ffffff80"}] end
    for {r, images} <- [{9, 1}, {48, 3}] do
      {list, path} = {around.(pile(& &1, r)), around.(pile(&Path.new/1, r))}
      {all, _} = Enum.map_reduce(Drawing.make(list).sums, {0, 0, 0, 0}, fn {box, _}, shelf -> with({_, _, _, w, h} <- Tuple.insert_at(Sums.pixels(box, {240, 160}), 0, 0), {n, _, shelf} <- Sums.place(shelf, {w, h}, {240, 160}), do: {n, shelf}) end)
      assert if(images == 1, do: Enum.max(all) == 0, else: Enum.max(all) >= 2)
      same(list, path, {240, 160}, 32)
    end
  end

  @tag skip: @skip
  test "a path of 1,000 spikes, strokes, holes, a clip, an opacity and a very wide picture are as in the other ways" do
    same([{:path, spikes(1000, 200, 100), fill: "ffffff"}], [{:path, Path.new(spikes(1000, 200, 100)), fill: "ffffff"}], {200, 100}, 32)
    star = [{:from, {50, 0}} | for(i <- 1..4, do: {:line, {50 + 50 * :math.sin(i * 2.5133), 50 - 50 * :math.cos(i * 2.5133)}})]
    wave = [from: {5, 40}, curve: {{40, -30}, {60, 60}}, curve: {{70, 90}, {20, 90}, {95, 20}}]
    for {list, o} <- [{star, fill: "ffffff"}, {star, fill: "ffffff", rule: :even_odd}, {wave, stroke: {7, "ffffff", join: :round, cap: :round}}, {star ++ [close: true], stroke: {5, @red, dash: [9, 4]}, turn: 0.3, scale: 1.4}] do
      same([{:path, list, [at: {20, 10}] ++ o}], [{:path, Path.new(list), [at: {20, 10}] ++ o}], {160, 140}, 32)
    end
    group = &[{:group, [opacity: 0.5, clip: {:rect, 10, 10, 60, 50, radius: 9}, turn: 0.2], [{:path, &1, fill: "ffffff"}]}]
    same(group.(ring(30, 60)), group.(Path.new(ring(30, 60))), {90, 90}, 32)
    # The card has no image of 4 times this width.
    same([{:path, ring(30, 30), fill: @red, at: {4900, 31}}], [{:path, Path.new(ring(30, 30)), fill: @red, at: {4900, 31}}], {5000, 60}, 32)
  end

  @tag skip: @skip
  test "a picture with 40 changes of the way, some half transparent, is as with one draw" do
    # Each item covers a part of the ones before, so the order shows. In the group each path and rectangle has the way :full.
    path = &{:path, &2.([from: {0, 0}, line: {90, 9}, line: {40, 70}]), fill: Enum.at([@red, "0a5a6180", "8e6c1f"], rem(&1, 3)), at: {rem(&1 * 37, 140), rem(&1 * 23, 90)}, turn: &1 / 5}
    items = fn list -> for(i <- 0..39, do: case(rem(i, 4), do: (0 -> path.(i, list); 2 -> {:rect, rem(i * 31, 150), rem(i * 17, 100), 60, 30, fill: "2b211880", radius: 6}; _ -> path.(i, &Path.new/1)))) end
    changes = [{:rect, 0, 0, 240, 160, fill: "f1ece0"} | items.(& &1)]
    assert length(ways(changes)) == 41 and Enum.uniq(ways(changes)) |> Enum.sort() == [:area, :plain, :sum]
    one = [{:group, [clip: {:rect, 0, 0, 240, 160}], [{:rect, 0, 0, 240, 160, fill: "f1ece0"} | items.(&Path.new/1)]}]
    assert ways(one) == [:full]
    same(changes, one, {240, 160}, 4)
  end

  @tag skip: @skip
  test "1,000 changes of the way cost little more than one" do
    path = Path.new(ring(3, 5))
    # The time of `Vole` for a new picture, with the lists for the card. The best of 9, because the computer has other work too.
    cost = fn items ->
      Vole.show(items)
      Enum.min(for _ <- 1..9, do: elem(:timer.tc(fn -> send(Vole, {:draw, :main}); Vole.Card.stats() end), 0))
    end
    items = for i <- 1..1000, do: if(rem(i, 2) == 0, do: {:rect, rem(i, 280), 9, 9, 9, fill: @red}, else: {:path, path, fill: @red, at: {rem(i, 280), 50}})
    assert length(ways(items)) == 1000
    {one, all} = {cost.([hd(items)]), cost.(items)}
    # 1.5 ms on the computer that made it, and 5 ms with the validation layer.
    assert all - one < 25_000
  end

  @tag skip: @skip
  test "a window with a list of steps that moves, and the image goes with it" do
    Vole.show([{:move, {40, 0, 1.0}, Vole.now() - 100_000, 200, [{:path, ring(9, 30), fill: "ffffff", at: {60, 60}}]}])
    {_, _, shown} = Vole.read()
    assert for(<<p::32 <- shown>>, uniq: true, do: p) |> length() > 1
    # 300 x 200 pixels with 4 numbers in each direction, in steps of 256.
    assert paint().sums_size == {1280, 1024}
    Vole.show([{:circle, 9, 9, 5, fill: "ffffff"}])
    assert paint().sums_size == {4, 4}
  end

  @tag skip: @skip
  test "Vole.picture/2 does not change the image of the windows, and it checks the size first" do
    list = [{:path, ring(9, 30), fill: "ffffff", at: {60, 60}}]
    # The first path of all makes the buffer of the paths, which stays.
    Vole.picture([{:path, Path.new(ring(9, 30)), fill: "ffffff"}], {9, 9})
    images = fn -> with(st <- :sys.get_state(Vole), do: {st.paint.sums, st.paint.sums_size, st.card.inner |> Map.keys() |> Enum.sort()}) end
    for shown <- [list, []] do
      Vole.show(shown)
      # After it, the image from before has no order.
      Vole.read()
      before = images.()
      same(list, [{:path, Path.new(ring(9, 30)), fill: "ffffff", at: {60, 60}}], {900, 700}, 32)
      assert images.() == before
      for size <- [{0, 0}, {100_000, 1}], do: assert_raise(ArgumentError, ~r/not a size for a picture/, fn -> Vole.picture(list, size) end)
      assert images.() == before
    end
  end

  @tag skip: @skip
  test "with no room for a larger image the old one stays, a window that fits in it draws, and the log has one line" do
    Vole.show([{:path, ring(9, 30), fill: "ffffff", at: {60, 60}}])
    {_, _, shown} = Vole.read()
    old = paint().sums
    # From now on the card has 8 MB, and the image of a second window of 900 x 700 needs 21 MB. The state has only what the size needs.
    {memory, windows} = with(st <- :sys.get_state(Vole), do: {st.screen.memory, st.windows})
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for(m <- memory, do: %{m | room: 8_388_608})) |> put_in([Access.key(:windows), :large], %{windows.main | chain: %{windows.main.chain | size: {900, 700}}}) end)
    log = capture_log(fn -> for _ <- 1..3, do: assert(Vole.read() == {300, 200, shown}) end)
    :sys.replace_state(Vole, fn st -> %{put_in(st.screen.memory, memory) | windows: Map.delete(st.windows, :large)} end)
    assert log |> String.split("no room for the sums") |> length() == 2
    assert paint().sums == old
    Vole.show([])
  end
  defp paint, do: :sys.get_state(Vole).paint
end
