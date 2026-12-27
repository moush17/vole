# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule PaintsTest do
  use ExUnit.Case
  alias Vole.{Drawing, Path, Text}

  @skip Vole.TestSetup.skip()
  @font Elixir.Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  @size {200, 160}
  @line {:line, {0, 0}, {100, 0}}
  @list [from: {5, 60}, line: {100, 70}, line: {20, 100}, line: {80, 50}, line: {60, 105}]

  defp ways(items), do: for(piece <- Drawing.make(items).pieces, do: elem(piece, 0))
  defp grad(shape \\ @line, stops, opts \\ []), do: {:gradient, shape, stops, opts}
  # All that takes a paint, with every way to draw it.
  defp items(paint) do
    [
      box: {:rect, 5, 5, 90, 40, fill: paint},
      round: {:rect, 5, 5, 90, 40, fill: paint, radius: 9, stroke: {4, paint}},
      disc: {:circle, 60, 50, 40, fill: paint},
      path: {:path, Path.new(@list), fill: paint},
      hard: {:path, Path.new([{:from, {10, 10}} | for(i <- 1..90, do: {:line, {10 + rem(i * 37, 80), 10 + rem(i * 53, 90)}})]), fill: paint, rule: :even_odd},
      list: {:path, @list, fill: paint, stroke: {5, paint}},
      line: {:line, {10, 20}, {90, 70}, 9, paint},
      text: {:text, 5, 40, 22, paint, "Wide words", []},
      large: {:text, 5, 60, 60, paint, "Wa", []},
      many: {:many, {:rect, 5, 5, 90, 9, fill: paint, stroke: {2, paint}}, [{0, 0}, {0, 30}, {0, 60}], []},
      clip: {:group, [clip: {:rect, 20, 0, 60, 90, radius: 20}], [{:rect, 5, 5, 90, 80, fill: paint}, {:path, @list, fill: paint}]},
      clear: {:group, [opacity: 0.5], [{:rect, 5, 5, 90, 30, fill: paint}]},
      faint: {:group, [opacity: 0.5], [{:path, @list, fill: paint}]}
    ]
  end
  defp pixels(items), do: for(<<b, g, r, a <- Vole.picture(items, @size)>>, do: {r, g, b, a})

  setup_all do
    if !@skip do
      Vole.TestSetup.no_demo()
      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: PaintsTest.S)
      {:ok, _} = Vole.open(supervisor: PaintsTest.S, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{reg: @font})
      # Before the next file opens it.
      on_exit(fn -> try do Supervisor.stop(PaintsTest.S) catch :exit, _ -> :ok end end)
    end
    :ok
  end

  test "a color can have the name of its space" do
    color = fn c -> [{:plain, <<_::binary-32, r::float-little-32, g::float-little-32, b::float-little-32, a::float-little-32, _::binary>>}] = Drawing.make([{:rect, 0, 0, 9, 9, fill: c}]).pieces; {r, g, b, a} end
    near = fn {r, g, b, a}, {x, y, z, w} -> assert Enum.max([abs(r - x), abs(g - y), abs(b - z), abs(a - w)]) < 0.002 end
    stop = fn c -> <<r::float-little-32, g::float-little-32, b::float-little-32, a::float-little-32, _::binary>> = Drawing.make([{:rect, 0, 0, 9, 9, fill: grad([{0, c}, {1, c}])}]).stops; {r, g, b, a} end
    # The numbers of CSS Color 4 for these colors in sRGB. A gradient keeps them until its colors are mixed.
    near.(stop.({:p3, 1, 0, 0, 1}), {1.0930, -0.2267, -0.1501, 1})
    near.(stop.({:p3, 0, 1, 0, 1}), {-0.5116, 1.0183, -0.3107, 1})
    near.(color.({:p3, 1, 0, 0, 1}), {1, 0, 0, 1})
    near.(color.({:srgb, 4, -1, 0, 0.25}), {0.25, 0, 0, 0.25})
    near.(color.({:linear, 0.5, 0.0, 1.0, 1}), {0.7354, 0, 1, 1})
    near.(color.({:srgb, 0.5, 0.25, 1, 0.5}), {0.25, 0.125, 0.5, 0.5})
    for bad <- [{:p3, 1, 0, 0}, {:srgb, 1, 0, 0, 2}, {:srgb, 1, 0, 0, -1}, {:linear, 1.0e300, 0, 0, 1}, {:srgb, "1", 0, 0, 1}, {:rgb, 1, 0, 0, 1}], do: assert_raise(ArgumentError, fn -> color.(bad) end)
  end

  test "a picture with no paint keeps its ways and its bytes, and equal gradients are there one time" do
    drawing = Drawing.make([{:rect, 0, 0, 9, 9, fill: "ffffff"}, {:path, Path.new(@list), fill: {:srgb, 1, 1, 1, 1}}, {:path, @list, fill: "ffffff"}, {:line, {0, 0}, {9, 9}, 2, "ffffff"}])
    assert {drawing.paints, drawing.stops} == {<<>>, <<>>}
    assert for({way, _} <- drawing.pieces, do: way) == [:plain, :area, :sum, :plain]
    two = grad([{0, "ff0000"}, {1, "0000ff"}])
    assert ways([{:rect, 0, 0, 9, 9, fill: two}, {:path, @list, fill: two}]) == [:full, :dyed]
    drawing = Drawing.make(for(i <- 1..50, do: {:rect, i, 0, 9, 9, fill: two}))
    assert {byte_size(drawing.paints), byte_size(drawing.stops)} == {2 * 64, 2 * 32}
    # One color is no gradient.
    assert ways([{:rect, 0, 0, 9, 9, fill: grad([{0.5, "ff0000"}])}]) == [:plain]
  end

  test "OKLab has white at 1, and the way there and back keeps each color" do
    {l, a, b} = Vole.Paints.lab({1, 1, 1, 1})
    for {x, y} <- [{l, 1}, {a, 0}, {b, 0}], do: assert_in_delta(x, y, 1.0e-4)
    for r <- 0..255//15, g <- 0..255//15, b <- 0..255//15 do
      {x, y, z} = {r / 255, g / 255, b / 255, 1} |> Vole.Paints.lab() |> Vole.Paints.unlab()
      assert Enum.max([abs(x * 255 - r), abs(y * 255 - g), abs(z * 255 - b)]) < 1
    end
  end

  test "mix: :oklab gets stops where the colors bend, and none at a sharp border" do
    count = fn stops -> div(byte_size(Drawing.make([{:rect, 0, 0, 9, 9, fill: grad(@line, stops, mix: :oklab)}]).stops), 32) end
    assert count.([{0, "808080"}, {1, "909090"}]) == 2
    assert count.([{0, "ff0000"}, {0.5, "ff0000"}, {0.5, "0000ff"}, {1, "0000ff"}]) == 4
    assert count.([{0, "0000ff"}, {1, "ffff00"}]) in 9..33
    assert count.(for(i <- 0..255, do: {i / 255, if(rem(i, 2) == 0, do: "0000ff", else: "ffff00")})) == 256
    assert count.(for(i <- 0..20, do: {i / 20, if(rem(i, 2) == 0, do: "0000ff", else: "ffff00")})) in 100..256
    # The weight of letters comes from the stops of the caller.
    mean = fn mix -> Vole.Paints.new(grad(@line, [{0, "000000"}, {1, "ffffff"}], mix: mix)).mean end
    assert mean.(:oklab) == mean.(:srgb)
    huge = {:srgb, 1.0e200, 0, 0, 1}
    <<_::binary-12, alpha::float-little-32, _::binary>> = Drawing.make([{:rect, 0, 0, 9, 9, fill: grad(@line, [{0, "0000ff80"}, {1, "ffff0080"}], mix: :oklab)}]).stops |> binary_part(32, 32)
    assert_in_delta alpha, 128 / 255, 0.001
    assert_raise ArgumentError, fn -> count.([{0, huge}, {1, "ffffff"}]) end
  end

  @tag skip: @skip
  test "mix: :oklab has at most 256 stops, also with equal colors that OKLab does not give back" do
    stops = for i <- 0..99, do: {i / 99, {:srgb, 200, 0, 0, 1}}
    assert byte_size(Drawing.make([{:rect, 0, 0, 9, 9, fill: grad(@line, stops, mix: :oklab)}]).stops) <= 256 * 32
  end

  test "mix: :oklab shows the colors of the formula" do
    for {from, to} <- [{"ffffff", "000000"}, {"0000ff", "ffff00"}, {"ff0000", "00ff00"}] do
      paint = grad({:line, {0, 0}, {200, 0}}, [{0, from}, {1, to}], mix: :oklab)
      row = [{:rect, 0, 0, 200, 160, fill: paint}] |> pixels() |> Enum.slice(80 * 200, 200)
      [a, b] = for c <- [from, to], do: Vole.Paints.lab(Drawing.color(c))
      assert Enum.all?(row, &(elem(&1, 3) == 255))
      for {{r, g, b_, _}, x} <- Enum.with_index(row) do
        t = (x + 0.5) / 200
        want = Vole.Paints.unlab(List.to_tuple(for i <- 0..2, do: elem(a, i) + (elem(b, i) - elem(a, i)) * t))
        for {got, i} <- Enum.with_index([r, g, b_]), do: assert(abs(got - min(max(elem(want, i), 0), 1) * 255) <= 2, "#{from} to #{to} at #{x}: #{inspect({r, g, b_})}")
      end
      if from == "ffffff", do: for(v <- Tuple.to_list(Enum.at(row, 100)) |> Enum.take(3), do: assert_in_delta(v, 0x63, 2))
    end
  end

  test "a wrong paint raises in the caller" do
    stops = [{0, "ff0000"}, {1, "0000ff"}]
    many = for i <- 0..256, do: {i / 256, "ff0000"}
    bad = [grad([]), grad(:no), grad(many), grad([{1, "ff0000"}, {0, "0000ff"}]), grad([{0, "ff0000"}, {1.5, "0000ff"}]), grad([{-1, "ff0000"}]), grad([{0, "ff00zz"}]), grad([{0, "ff0000zz"}]), grad(["ff0000"]), grad([{"0", "ff0000"}, {1, "ff0000"}]),
      grad({:circle, {0, 0}, -1}, stops), grad({:circle, {0, 0}, 1.0e30}, stops), grad({:line, {0, 0}, {1.0e300, 0}}, stops), grad({:line, {0, 0}}, stops), grad({:sweep, {0, 0}, nil}, stops), grad(nil, stops),
      grad(@line, stops, extend: :clamp), grad(@line, stops, mix: :lab), grad(@line, stops, no: 1), grad(@line, stops, scale: 1.0e300), grad(@line, stops, matrix: {1, 2, 3}), grad(@line, stops, matrix: {1, 0, 0, 1, 0, 0}, turn: 1), {:gradient, @line, stops}, {:gradient}, {:image, 1, []}]
    for paint <- bad, item <- [{:rect, 0, 0, 9, 9, fill: paint}, {:path, @list, stroke: {2, paint}}, {:line, {0, 0}, {9, 9}, 2, paint}, {:text, 0, 0, 9, paint, "a", [font: Text.font!(@font)]}] do
      assert_raise ArgumentError, fn -> Drawing.make([item]) end
    end
  end

  test "no program can write the inner form of a paint" do
    for ready <- [{:ready, {:paint, 4_000_000}}, {:ready, make_ref(), {:paint, 4_000_000}}, {:ready, nil, {1, 1, 1, 1}}], item <- [{:rect, 0, 0, 9, 9, fill: ready}, {:circle, 9, 9, 9, stroke: {2, ready}}, {:line, {0, 0}, {9, 9}, 2, ready}, {:text, 0, 0, 9, ready, "a", [font: Text.font!(@font)]}] do
      assert_raise ArgumentError, ~r/not a color/, fn -> Drawing.make([item]) end
    end
  end

  test "the weight of letters stays in its limits with colors outside of 0 to 1" do
    for {v, weight} <- [{3, 0.85}, {-3, 1.3}], c = {:srgb, v, v, v, 1} do
      [{:row, :full, _, _, _, bytes, _, _}] = Drawing.make([{:text, 5, 40, 22, grad([{0, c}, {1, c}]), "ab", [font: Text.font!(@font)]}]).pieces
      for <<_::binary-68, b::float-little-32, _::binary-24 <- bytes>>, do: assert_in_delta(b, weight, 0.001)
    end
  end

  @tag skip: @skip
  test "each way draws an image as a paint, and a free one is clear" do
    # A half clear blue in all pixels is the same as this color.
    half = Vole.Card.image({4, 4, :binary.copy(<<0, 0, 128, 128>>, 16)}, mipmaps: true)
    for opts <- [[], [extend: :repeat, turn: 0.3, scale: 0.4], [extend: :mirror, filter: :nearest, at: {-7, 3}]], {{name, item}, {name, plain}} <- Enum.zip(items({:image, half, opts}), items("0000ff80")) do
      far = for {{a, b, c, d}, {e, f, g, h}} <- Enum.zip(pixels([item]), pixels([plain])), reduce: 0, do: (most -> Enum.max([most, abs(a - e), abs(b - f), abs(c - g), abs(d - h)]))
      # Letters have the weight for a middle gray, and not the one for blue.
      if name not in [:text], do: assert({name, far <= 2} == {name, true}, "#{name} is #{far} away")
    end
    for {name, item} <- items({:image, half, []}) do
      drawing = Drawing.make([item], keep: :picture, size: @size)
      photo = Vole.Card.image({4, 4, :binary.copy(<<255, 0, 0, 255>>, 16)})
      gone = Drawing.make([elem(hd(Keyword.take(items({:image, photo, []}), [name])), 1)], keep: :picture, size: @size)
      Vole.Card.free(photo)
      assert drawing.images != []
      assert for(<<b, g, r, _ <- Vole.ask({:picture, gone, @size, {:bgra8, {0, 0, 0, 0}}})>>, uniq: true, do: {r, g, b}) == [{0, 0, 0}]
    end
  end

  test "a sharp rectangle with a gradient that is too thin is nothing" do
    for scale <- [1.0e-45, {1.0e-45, 1}, {1, 1.0e-45}], do: assert ways([{:rect, 0, 0, 9, 9, fill: grad([{0, "ff0000"}, {1, "0000ff"}]), scale: scale}]) == []
  end

  test "a picture that changes its way too often raises" do
    pairs = fn n -> path = Path.new(@list); for(_ <- 1..n, do: [{:rect, 0, 0, 9, 9, fill: "ffffff"}, {:path, path, fill: "ffffff"}]) end
    assert length(ways(pairs.(8192))) == 16_384
    assert_raise ArgumentError, ~r/asks too much of the card/, fn -> ways(pairs.(8193)) end
    # Rows of letters with the same way go into one draw.
    font = Text.font!(@font)
    assert length(ways(for(i <- 1..16_400, do: {:text, 5, rem(i, 99), 9, "ffffff", "a", [font: font]}))) == 16_400
  end

  @tag skip: @skip
  test "of more stops at one end, the first shows before the start and the last after the end" do
    at = fn paint, x -> [{:rect, 0, 0, 200, 160, fill: paint}] |> pixels() |> Enum.at(80 * 200 + x) end
    {red, green, blue} = {{255, 0, 0, 255}, {0, 255, 0, 255}, {0, 0, 255, 255}}
    line = {:line, {50, 0}, {150, 0}}
    start = [{0, "ff0000"}, {0, "0000ff"}, {1, "00ff00"}]
    stop = [{0, "ff0000"}, {1, "00ff00"}, {1, "0000ff"}]
    assert {at.(grad(line, start), 10), at.(grad(line, start), 190)} == {red, green}
    assert {at.(grad(line, stop), 10), at.(grad(line, stop), 190)} == {red, blue}
    for shape <- [{:line, {5, 5}, {5, 5}}, {:sweep, {5, 5}, 0}], do: assert at.(grad(shape, stop, scale: 0), 100) == blue
    # A line so short that each pixel is far before its start or far after its end.
    short = [at: {100, 0}, scale: 4.0e-5]
    assert {at.(grad({:line, {0, 0}, {2.0e-6, 0}}, start, short), 10), at.(grad({:line, {0, 0}, {2.0e-6, 0}}, start, short), 190)} == {red, green}
  end

  @tag skip: @skip
  test "a color over 1 is cut before its alpha comes in" do
    for c <- [{:srgb, 4, 0, 0, 0.25}, grad([{0, {:srgb, 4, 0, 0, 0.25}}, {1, {:srgb, 4, 0, 0, 0.25}}])] do
      {r, 0, 0, _} = [{:rect, 0, 0, 200, 160, fill: "000000"}, {:rect, 0, 0, 200, 160, fill: c}] |> pixels() |> Enum.at(9999)
      assert r in 63..65
    end
  end

  @tag skip: @skip
  test "each item with a gradient of one color looks as with this color" do
    gradient = grad(@line, [{0, "c0392b"}, {0.4, "c0392b"}, {1, "c0392b"}], extend: :mirror)
    for {{name, a}, {_, b}} <- Enum.zip(items(gradient), items("c0392b")), group <- [[], [at: {30, 10}, turn: 0.4, scale: 1.2]] do
      {a, b} = {pixels([{:group, group, [a]}]), pixels([{:group, group, [b]}])}
      assert length(Enum.uniq(b)) > 1, "#{name} shows"
      far = Enum.zip_reduce(a, b, 0, fn {r, g, b, a}, {x, y, z, w}, most -> Enum.max([most, abs(r - x), abs(g - y), abs(b - z), abs(a - w)]) end)
      # Each layer rounds one time, with the dither before it, and a stroke and its fill are two.
      assert far <= 2, "#{name} is #{far} away"
    end
  end

  @tag skip: @skip
  test "a paint counts from the item, also in a group, in a motion and in a :many" do
    # Red up to 50, then blue.
    paint = grad([{0, "ff0000"}, {0.5, "ff0000"}, {0.5, "0000ff"}, {1, "0000ff"}])
    for {name, item} <- items(paint), {opts, border} <- [{[], &(elem(&1, 0) - 50)}, {[at: {40, 10}], &(elem(&1, 0) - 90)}, {[at: {150, 20}, turn: :math.pi() / 2], &(elem(&1, 1) - 70)}] do
      over = {:move, {0, 0, 0.5}, Vole.now() - 9_000_000, 1000, [item]}
      runs = {:move, {30, 10}, Vole.now() + 60_000_000, 1000, [{:group, [at: {-30, -10}], [item]}]}
      for item <- [item, over, runs] do
        all = [{:group, opts, [item]}] |> pixels() |> Enum.with_index(fn {r, _, b, _}, i -> {r, b, border.({rem(i, 200) + 0.5, div(i, 200) + 0.5})} end) |> Enum.filter(&(elem(&1, 0) + elem(&1, 1) > 0))
        assert Enum.any?(all, &(elem(&1, 2) < -2)) and Enum.any?(all, &(elem(&1, 2) > 2)), "#{name} has both sides"
        for {r, b, d} <- all, do: assert((d > -1 or b == 0) and (d < 1 or r == 0), "#{name} is #{inspect({r, b})} at #{d}")
      end
    end
  end

  @tag skip: @skip
  test "a slow gradient mixes both of its numbers in one row, and never leaves them" do
    rows = {:rect, 0, 0, 200, 160, fill: grad({:line, {0, 0}, {0, 160}}, [{0, "101010"}, {1, "111111"}])} |> List.wrap() |> pixels() |> Enum.chunk_every(200)
    assert rows |> List.flatten() |> Enum.uniq() |> Enum.sort() == [{16, 16, 16, 255}, {17, 17, 17, 255}]
    assert Enum.count(rows, &(length(Enum.uniq(&1)) == 2)) > 100
    # A clear pixel stays clear.
    assert Enum.uniq(pixels([{:rect, 0, 0, 200, 160, fill: grad([{0, "10101000"}, {1, "ffffff00"}])}])) == Enum.uniq(pixels([]))
  end

  @tag skip: @skip
  test "a gradient with only its last color, and one with huge or tiny numbers, does no harm" do
    stops = [{0, "ff0000"}, {1, "00ff00"}]
    green = pixels([{:rect, 0, 0, 200, 160, fill: "00ff00"}])
    for paint <- [grad({:circle, {5, 5}, 0}, stops), grad({:line, {5, 5}, {5, 5}}, stops), grad(@line, stops, scale: {1, 0}), grad(@line, stops, matrix: {1, 1, 1, 1, 0, 0}), grad({:sweep, {5, 5}, 1}, stops, scale: 0)] do
      assert pixels([{:rect, 0, 0, 200, 160, fill: paint}]) == green
    end
    large = 1_048_576
    many = for i <- 0..255, do: {i / 255, if(rem(i, 2) == 0, do: "ff0000", else: "0000ff")}
    for shape <- [{:line, {-large, 0}, {large, large}}, {:line, {large, large}, {large, large - 1.0e-5}}, {:circle, {large, -large}, 1.0e-5}, {:circle, {0, 0}, large}, {:sweep, {100, 80}, large}],
        opts <- [[], [scale: large, at: {-large, large}], [scale: 4.0e-5, turn: large], [matrix: {1.0e-4, 0, large, 1.0e-4, 0, 0}]], extend <- [:pad, :repeat, :mirror] do
      picture = pixels(for({_, item} <- items(grad(shape, many, [extend: extend, mix: :linear] ++ opts)), do: item))
      assert length(picture) == 200 * 160
    end
    assert pixels([{:rect, 0, 0, 200, 160, fill: "00ff00"}]) == green
  end
end
