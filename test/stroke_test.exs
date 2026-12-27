defmodule Vole.StrokeTest do
  use ExUnit.Case, async: true
  alias Vole.Path

  @far 1_048_576
  @turn 2 * :math.pi()

  defp random(a, b), do: a + :rand.uniform() * (b - a)
  defp spot, do: {random(0, 100), random(0, 100)}
  # Which of these x are inside, at one height.
  defp row(path, y, xs), do: for(x <- xs, Path.inside?(path, {x, y}), do: x)

  # ---- The other way to know what is inside: the distance to many short lines. A corner is an end of a step.

  defp steps do
    Enum.flat_map(1..:rand.uniform(2), fn _ ->
      [from: spot()] ++ for(_ <- 1..:rand.uniform(4), do: Enum.random([line: spot(), curve: {spot(), spot()}, curve: {spot(), spot(), spot()}, arc: {spot(), random(1, 30), random(-4, 4), random(-4, 4)}])) ++ Enum.random([[], [close: true]])
    end)
  end
  # The points of each part from the last to the first, and all corners.
  defp fine(steps) do
    {parts, part, corners} = Enum.reduce(steps, {[], [], []}, fn
      {:from, p}, {parts, part, corners} -> {[part | parts], [p], [p | corners]}
      {:close, true}, {parts, part, corners} -> {[[List.last(part) | part] | parts], [], corners}
      step, {parts, [from | _] = part, corners} ->
        {start, at} = curve(step, from)
        part = Enum.reduce(1..300, [start | part], &[at.(&1 / 300) | &2])
        {parts, part, [start, hd(part) | corners]}
    end)
    {for([_ | rest] = part <- [part | parts], line <- Enum.zip(part, rest), do: line), corners}
  end
  defp curve({:line, p}, from), do: curve({:curve, {from, p}}, from)
  defp curve({:curve, {{a, b}, {c, d}}}, {x, y} = from), do: {from, fn t -> {(1 - t) ** 2 * x + 2 * t * (1 - t) * a + t * t * c, (1 - t) ** 2 * y + 2 * t * (1 - t) * b + t * t * d} end}
  defp curve({:curve, {{a, b}, {c, d}, {e, f}}}, {x, y} = from) do
    {from, fn t -> {s, u, v, w} = {(1 - t) ** 3, 3 * t * (1 - t) ** 2, 3 * t * t * (1 - t), t ** 3}; {s * x + u * a + v * c + w * e, s * y + u * b + v * d + w * f} end}
  end
  defp curve({:arc, {{x, y}, r, a, b}}, _), do: (at = fn t -> {x + r * :math.cos(a + (b - a) * t), y + r * :math.sin(a + (b - a) * t)} end; {at.(0), at})
  defp apart({x, y}, lines) do
    lines |> Enum.map(fn {{a, b}, {c, d}} ->
      {u, v} = {c - a, d - b}
      t = max(0, min(1, ((x - a) * u + (y - b) * v) / max(u * u + v * v, 1.0e-9)))
      (a + u * t - x) ** 2 + (b + v * t - y) ** 2
    end) |> Enum.min() |> :math.sqrt()
  end

  test "a line along a circle is two circles, also in a picture, and a wide one is a disk" do
    block = fn r, stroke -> [{_, block}] = Vole.Drawing.make([{:circle, 0, 0, r, stroke: stroke}]).shapes; block end
    <<l::float-little-32, t::float-little-32, r::float-little-32, b::float-little-32, ring::little-32, _::binary>> = block.(20, {4, "ffffff"})
    assert Enum.all?([l + 22, t + 22, r - 22, b - 22], &(abs(&1) < 0.05))
    <<_::binary-16, disk::little-32, _::binary>> = block.(3, {8, "ffffff"})
    <<_::binary-16, general::little-32, _::binary>> = block.(20, {4, "ffffff", join: :miter})
    assert disk < ring and ring < general
    # A ring that grows from 0 starts with nothing, as each other line along no way.
    assert Vole.Drawing.make([{:circle, 0, 0, 0, stroke: {4, "ffffff"}}]).shapes == []
  end

  test "the two circles of a ring are the same path with and without the cleaning" do
    :rand.seed(:exsss, {4, 5, 6})
    for i <- 1..600 do
      # From less than a step of the grid to the largest sizes, with thin rings and small holes.
      {r, step} = {:math.exp(random(-6, 13)), :math.exp(random(-4, 5))}
      width = Enum.random([r * :math.exp(random(-12, 0)) * 2, :math.exp(random(-6, 3)), r * 2 * (1 - :math.exp(random(-12, 0)))])
      {out, inner} = {r + width / 2, r - width / 2}
      {hole, thin} = if inner > 0, do: {[from: {inner, 0}, arc: {{0, 0}, inner, 0, @turn}, close: true], min(width, inner)}, else: {[], out}
      steps = [from: {out, 0}, arc: {{0, 0}, out, @turn, 0}, close: true] ++ hole
      path = %Path{steps: steps, key: ""}
      assert Path.rings(path, step, thin) == Path.fit(path, step, :nonzero), "#{i}: radius #{r}, width #{width}, step #{step}"
      if i <= 200 and r < 10_000 do
        block = for {_, block} <- Vole.Drawing.make([{:circle, 0, 0, r, stroke: {width, "ffffff"}}]).shapes, do: block
        assert block == for(%{block: b} when b != "" <- [Path.fit(path, 1, :nonzero)], do: b)
      end
    end
  end

  test "a point is inside of 60 strokes exactly when its distance to the line is under half of the width" do
    :rand.seed(:exsss, {1, 2, 3})
    counts = for i <- 1..60 do
      steps = steps()
      {{lines, corners}, half} = {fine(steps), random(0.5, 15)}
      # Every second one is round, so its corners and ends have an exact distance too.
      {join, cap} = if rem(i, 2) == 0, do: {:round, :round}, else: {Enum.random([:miter, :bevel]), Enum.random([:butt, :square])}
      path = Path.stroke(Path.new(steps), {2 * half, join: join, cap: cap, miter: 1.5})
      # Most points are near an edge.
      points = for _ <- 1..60, {{x, y}, _} = Enum.random(lines), {a, r} = {random(0, @turn), half + random(-1, 1)}, do: Enum.random([{x + r * :math.cos(a), y + r * :math.sin(a)}, spot()])
      Enum.count(points, fn p ->
        away = apart(p, lines)
        # A square cap goes 1.42 times as far as half of the width, and the longest corner here 1.5 times.
        judged = abs(away - half) > 0.1 and (join == :round or apart(p, Enum.map(corners, &{&1, &1})) > 1.5 * half + 0.1)
        if judged, do: assert(Path.inside?(path, p) == away < half, "stroke #{i} at #{inspect(p)}: #{away} from the line, and half of the width is #{half}")
        judged
      end)
    end
    assert Enum.sum(counts) > 2000 and Enum.count(counts, &(&1 > 0)) >= 55
  end

  test "each cap" do
    line = Path.points([{10, 50}, {50, 50}])
    for {opts, left, right, corner} <- [{[], 10.0, 50.0, false}, {[cap: :butt], 10.0, 50.0, false}, {[cap: :round], 5.0, 55.0, false}, {[cap: :square], 5.0, 55.0, true}, {[start_cap: :round, end_cap: :square], 5.0, 55.0, true}, {[cap: :round, end_cap: :butt], 5.0, 50.0, false}] do
      path = Path.stroke(line, {10, opts})
      assert Path.box(path) == {left, 45.0, right, 55.0}
      assert Path.inside?(path, {54.5, 45.5}) == corner
    end
    round = Path.stroke(line, {10, cap: :round})
    for {r, inside} <- [{4.9, true}, {5.1, false}], a <- [-1.5, -0.7, 0, 0.7, 1.5], x <- [10 - r * :math.cos(a), 50 + r * :math.cos(a)], do: assert(Path.inside?(round, {x, 50 + r * :math.sin(a)}) == inside)
  end

  test "each join, and the limit of a sharp corner" do
    corner = Path.points([{10, 10}, {50, 10}, {50, 50}])
    # The places on the line from the corner to the outside, by their distance: the end of a corner is at 7.07, 5 and 3.54.
    for {join, far} <- [miter: 7.07, round: 5.0, bevel: 3.54], {line, sign} <- [{corner, 1}, {Path.points([{50, 50}, {50, 10}, {10, 10}]), 1}, {Path.points([{10, 50}, {10, 10}, {50, 10}]), -1}], path = Path.stroke(line, {10, join: join}), {r, inside} <- [{far - 0.05, true}, {far + 0.05, false}] do
      x = if sign == 1, do: 50, else: 10
      assert Path.inside?(path, {x + sign * r * :math.sqrt(0.5), 10 - r * :math.sqrt(0.5)}) == inside
      # The inner side is a sharp corner with each join.
      assert Path.inside?(path, {x - sign * 4.9, 14.9}) and not Path.inside?(path, {x - sign * 5.1, 15.1})
    end
    assert Path.stroke(corner, {10, []}) == Path.stroke(corner, {10, join: :miter, miter: 4, cap: :butt, dash: [], offset: 0})
    # A corner is 1 / sin(half of its angle) widths long. For 90 degrees that is 1.4142.
    assert Path.box(Path.stroke(corner, {10, miter: 1.415})) == {10.0, 5.0, 55.0, 50.0}
    refute Path.inside?(Path.stroke(corner, {10, miter: 1.414}), {54, 6})
    # The default 4 is for 28.96 degrees. With 29 degrees the tip is 5 / sin(14.5) = 19.97 away.
    for {angle, tip} <- [{29, 19.97}, {28.9, 5 * :math.sin(14.45 * @turn / 360)}] do
      a = angle / 2 * @turn / 360
      {_, top, _, _} = Path.box(Path.stroke(Path.points([{50 - 80 * :math.sin(a), 80 * :math.cos(a)}, {50, 0}, {50 + 80 * :math.sin(a), 80 * :math.cos(a)}]), {10, []}))
      assert_in_delta top, -tip, 0.01
    end
    # A line that goes back.
    back = Path.points([{10, 10}, {50, 10}, {20, 10}])
    assert for(join <- [:miter, :round, :bevel], do: Path.box(Path.stroke(back, {10, join: join}))) == [{10.0, 5.0, 50.0, 15.0}, {10.0, 5.0, 55.0, 15.0}, {10.0, 5.0, 50.0, 15.0}]
  end

  test "a closed part has two rings, and a dot has only caps" do
    square = [from: {20, 20}, line: {60, 20}, line: {60, 60}, line: {20, 60}]
    for steps <- [square ++ [close: true], square ++ [line: {20, 20}, close: true], [from: {20, 20}, line: {20, 60}, line: {60, 60}, line: {60, 20}, close: true]] do
      ring = Path.stroke(Path.new(steps), {10, []})
      assert {ring.count, Path.box(ring), row(ring, 40, [14, 16, 24, 26, 54, 56, 64, 66]), row(ring, 15.5, [15.5, 40, 64.5])} == {8, {15.0, 15.0, 65.0, 65.0}, [16, 24, 56, 64], [15.5, 40, 64.5]}
    end
    # Without close: true the corner at the start stays open.
    open = Path.stroke(Path.new(square ++ [line: {20, 20}]), {10, []})
    assert row(open, 15.5, [15.5, 40, 64.5]) == [40, 64.5]
    # A line that is wider than the circle has no hole.
    circle = fn r -> Path.new(from: {50 + r, 50}, arc: {{50, 50}, r, 0, @turn}, close: true) end
    assert row(Path.stroke(circle.(20), {10, []}), 50, [24, 26, 34, 36, 50, 64, 66, 74, 76]) == [26, 34, 66, 74]
    assert row(Path.stroke(circle.(5), {30, []}), 50, [29, 31, 45, 50, 69, 71]) == [31, 45, 50, 69]

    for steps <- [[from: {30, 30}], [from: {30, 30}, line: {30, 30}], [from: {30, 30}, close: true], [from: {30, 30}, curve: {{30, 30}, {30, 30.0001}}, close: true]] do
      assert for(cap <- [:butt, :round, :square], path = Path.stroke(Path.new(steps), {10, cap: cap}), do: {Path.box(path), Path.inside?(path, {34.5, 25.5})}) ==
        [{{0.0, 0.0, 0.0, 0.0}, false}, {{25.0, 25.0, 35.0, 35.0}, false}, {{25.0, 25.0, 35.0, 35.0}, true}]
    end
    # Nothing is drawn after close: true. A next line without from: starts there.
    assert Path.stroke(Path.new(square ++ [close: true, line: {100, 20}]), {10, []}) |> Path.box() == {15.0, 15.0, 100.0, 65.0}
    for path <- [Path.new([]), Path.new(square)], stroke <- [{0, cap: :round, join: :round}], do: assert(Path.stroke(path, stroke).block == "")
  end

  test "dashes and their offset" do
    line = Path.points([{0, 10}, {30, 10}, {70, 10}, {100, 10}])
    xs = for x <- 0..99, do: x + 0.5
    for {dash, offset, on} <- [
      {[12, 6], 0, &(rem(&1, 18) < 12)}, {[12, 6], 4, &(rem(&1 + 4, 18) < 12)}, {[12, 6], 12, &(rem(&1 + 12, 18) < 12)}, {[12, 6], -5, &(rem(&1 + 13, 18) < 12)}, {[12, 6], 180_013, &(rem(&1 + 180_013, 18) < 12)},
      # A list with an odd length goes two times.
      {[5], 0, &(rem(&1, 10) < 5)}, {[7, 3, 2], 0, &(rem(&1, 24) in [0, 1, 2, 3, 4, 5, 6, 10, 11, 19, 20, 21])}, {[20, 5, 3, 5], 7, &(rem(&1 + 7, 33) in Enum.concat(0..19, 25..27))},
      {[10, 0], 0, fn _ -> true end}, {[0, 10], 0, fn _ -> false end}, {[200, 1], 0, fn _ -> true end}, {[1, 200], 50, fn _ -> false end}, {[], 7, fn _ -> true end}
    ] do
      path = Path.stroke(line, {4, dash: dash, offset: offset})
      assert row(path, 10, xs) == Enum.filter(xs, &on.(trunc(&1))), inspect({dash, offset})
      assert row(path, 12.1, xs) == []
    end
    # Dots, also with caps that go along the line.
    dots = Path.stroke(line, {6, dash: [0, 20], cap: :round})
    # No dash starts at the last point.
    assert row(dots, 10, xs) == Enum.filter(xs, &(&1 < 90 and rem(trunc(&1) + 3, 20) < 6))
    refute Path.inside?(dots, {22.5, 12.5})
    assert Path.inside?(Path.stroke(Path.points([{0, 0}, {40, 40}]), {6, dash: [0, 20], cap: :square}), {4, 0})
    # A dash goes around a corner with its join. A dash that ends in the corner has no join.
    corner = Path.points([{0, 10}, {30, 10}, {30, 50}])
    assert Path.inside?(Path.stroke(corner, {8, dash: [35, 9]}), {33.5, 6.5})
    refute Path.inside?(Path.stroke(corner, {8, dash: [30, 9]}), {31, 9})
    # Each part starts the list again.
    assert row(Path.stroke(Path.new(from: {0, 10}, line: {25, 10}, from: {50, 10}, line: {75, 10}), {4, dash: [10, 100]}), 10, xs) == Enum.filter(xs, &(&1 < 10 or (&1 > 50 and &1 < 60)))
  end

  test "dashes of a closed part and of a curve" do
    square = Path.new(from: {20, 20}, line: {60, 20}, line: {60, 60}, line: {20, 60}, close: true)
    # The way around is 160. With 0 and 10 a dash is at the end and at the start, so the corner there is whole. With 25 a gap is at the end, with 45 at the start, and with 30 at both.
    for {offset, whole} <- [{0, true}, {10, true}, {25, false}, {45, false}, {30, false}], do: assert(Path.inside?(Path.stroke(square, {10, dash: [30, 20], offset: offset}), {15.5, 15.5}) == whole)
    assert Path.stroke(square, {10, dash: [160, 5]}).block == Path.stroke(square, {10, []}).block
    # 16 pieces of a circle, 8 of them are dashes. The angle shows if the length along the curve is right.
    circle = Path.stroke(Path.new(from: {90, 50}, arc: {{50, 50}, 40, 0, @turn}, close: true), {6, dash: [@turn * 40 / 16]})
    for i <- 0..15, part <- [0.02, 0.5, 0.98], a = (i + part) * @turn / 16, do: assert(Path.inside?(circle, {50 + 40 * :math.cos(a), 50 + 40 * :math.sin(a)}) == (rem(i, 2) == 0))
  end

  # The last straight line of a curve has a small turn against the curve. A wide end that follows it is off by up to half of a pixel here.
  test "the ends, the dashes and the corners of a wide curve have the direction of the curve" do
    arc = {:arc, {{0, 0}, 50, 0, @turn / 4}}
    near = fn steps, stroke, corners ->
      points = for {k, p} when k in [:from, :line] <- Path.Stroke.new(steps, stroke, 0.05), do: p
      for {x, y} = corner <- corners, do: assert(points |> Enum.map(fn {a, b} -> :math.sqrt((a - x) ** 2 + (b - y) ** 2) end) |> Enum.min() < 0.05, "no point at #{inspect(corner)}")
    end
    near.([{:from, {50, 0}}, arc], {40, []}, [{30, 0}, {70, 0}, {0, 30}, {0, 70}])
    near.([{:from, {50, 0}}, arc], {40, dash: [9, 5]}, for(at <- [9, 14, 23, 28, 37], r <- [30, 70], do: {r * :math.cos(at / 50), r * :math.sin(at / 50)}))
    near.([{:from, {50, 0}}, arc, {:line, {0, 100}}], {40, []}, [{-20, 30}])
  end

  # Half of the width is more than the radius, so the lines across the curve go on behind the middle of the circle.
  test "a short dash on a curve tighter than half of its width ends straight across the curve" do
    path = Path.stroke(Path.new(from: {26, 20}, arc: {{20, 20}, 6, 0, 3}), {14, dash: [9, 100]})
    exact = fn x, y -> {a, r} = {:math.atan2(y, x), :math.sqrt(x * x + y * y)}; (r < 13 and a > 0 and a < 1.5) or (r < 1 and a < 1.5 - @turn / 2) end
    judged = for i <- -30..140, j <- -30..140, {x, y} = {i / 10, j / 10}, {inside} = {exact.(x, y)}, Enum.all?(0..7, &(exact.(x + 0.15 * :math.cos(&1 * @turn / 8), y + 0.15 * :math.sin(&1 * @turn / 8)) == inside)), do: assert({x, y, Path.inside?(path, {20 + x, 20 + y})} == {x, y, inside})
    assert length(judged) > 20_000
  end

  test "the outline for a larger scale is as exact there" do
    steps = [from: {10, 90}, curve: {{20, -30}, {90, -10}, {95, 90}}]
    {lines, _} = fine(steps)
    for {step, most} <- [{1, 0.06}, {16, 0.005}] do
      path = Path.stroke(Path.new(steps), {8, []}, step)
      assert path.clean and path.step == step
      for a <- [0.2, 0.4, 0.6, 0.8], {{x, y}, {u, v}} = Enum.at(lines, round(a * 300)), l = :math.sqrt((u - x) ** 2 + (v - y) ** 2), {side, r} <- [{1, 4 - most}, {-1, 4 - most}, {1, 4 + most}, {-1, 4 + most}] do
        assert Path.inside?(path, {x + side * r * (v - y) / l, y - side * r * (u - x) / l}) == r < 4
      end
    end
  end

  test "each limit has an error" do
    line = Path.points([{0, 0}, {100_000, 0}, {0, 100}])
    for {stroke, text} <- [
      {{@far + 1, []}, "at most 1048576 from 0"}, {{10 ** 400, []}, "at most"}, {{-1, []}, "width"}, {{"3", []}, "not a number"}, {{3, miter: 0.9}, "miter:"}, {{3, miter: -4}, "miter:"}, {{3, miter: 2 * @far}, "at most"},
      {{3, join: :sharp}, "join:"}, {{3, cap: :flat}, "cap:"}, {{3, start_cap: nil}, "start_cap:"}, {{3, end_cap: "round"}, "end_cap:"}, {{3, width: 4}, "width"}, {{3, cap: :flat, start_cap: :butt, end_cap: :butt}, "cap:"},
      {{3, dash: List.duplicate(1, 17)}, "at most 16 numbers"}, {{3, dash: [4, -1]}, "not under 0"}, {{3, dash: 5}, "list of numbers"}, {{3, dash: [0, 0]}, "over 0"}, {{3, dash: [@far + 1]}, "at most"}, {{3, dash: [4, nil]}, "not a number"}, {{3, dash: [4], offset: 1.0e300}, "at most"}, {{3, offset: :a}, "not a number"},
      {{3, dash: [0.0001]}, "at most 65536 dashes"}, {{3, dash: [0, 5.0e-324]}, "at most 65536 dashes"}, {{3, dash: [1.0e-300, 0], cap: :round}, "at most 65536 dashes"},
      {3, "{width, options}"}, {{3, :round}, "{width, options}"}, {{3, [:round]}, "round"},
      # Four curves for each dash.
      {{3, dash: [3]}, "at most 65536 curves"}
    ] do
      assert Exception.message(assert_raise(ArgumentError, fn -> Path.stroke(line, stroke) end)) =~ text
    end
    # The dashes of all parts count together: 41,000 and 41,000. With :butt a dash of the length 0 is nothing.
    parts = fn n -> Path.new(from: {0, 0}, line: {n, 0}, from: {0, 9}, line: {n, 9}) end
    assert_raise ArgumentError, ~r/dashes/, fn -> Path.stroke(parts.(41_000), {3, dash: [0, 1]}) end
    # The outline has the limits of a path: a wide line at the border, and a curve with too many lines.
    assert_raise ArgumentError, ~r/a path or a stroke is at most/, fn -> Path.stroke(Path.points([{0, 0}, {@far, 0}]), {10, cap: :square}) end
    assert_raise ArgumentError, ~r/at most 65536 curves/, fn -> Path.stroke(Path.new([{:from, {0, 0}} | for(i <- 1..100, do: {:curve, {{0, @far / 2}, {rem(i, 2) * @far / 2, 0}}})]), {1, []}) end
    # The largest width, and a very sharp corner with a high limit.
    assert Path.box(Path.stroke(Path.points([{-9, 0}, {9, 0}]), {@far, []})) == {-9.0, -524_288.0, 9.0, 524_288.0}
    sharp = Path.points([{0, 0}, {1000, 0}, {0, 0.1}])
    assert {_, _, right, _} = Path.box(Path.stroke(sharp, {4, join: :round}))
    assert_in_delta right, 1002, 0.05
    assert {_, _, 1000.0, _} = Path.box(Path.stroke(sharp, {4, []}))
    assert {_, _, right, _} = Path.box(Path.stroke(sharp, {4, miter: 100_000}))
    assert_in_delta right, 41_000, 1
  end

  test "50 hostile strokes raise or give an outline, and none takes 5 s" do
    :rand.seed(:exsss, {4, 5, 6})
    for n <- [3, 100, 2000, 20_000, 65_000], kind <- [:wide, :same, :sharp, :bent, :dash], round <- [:round, :miter] do
      most = Enum.random([1.0e-3, 100, @far / 2])
      at = fn -> {random(-most, most), random(-most, most)} end
      {steps, width, opts} = case kind do
        :wide -> {[{:from, at.()} | for(_ <- 1..n, do: {:line, at.()})], @far / 2, []}
        :same -> {[{:from, {5, 5}} | for(i <- 1..n, do: {:line, {5 + rem(i, 3) * Enum.random([0, 1.0e-300, 1.0e-4]), 5}})] ++ [close: true], 40, cap: :round}
        :sharp -> {[{:from, {0, 0}} | for(i <- 1..n, do: {:line, {rem(i, 2) * most, i * 1.0e-3}})], 30, miter: Enum.random([4, @far])}
        :bent -> {[{:from, at.()} | for(_ <- 1..n, do: Enum.random(curve: {at.(), at.()}, curve: {at.(), at.(), at.()}, arc: {at.(), random(0, most), -9, 9}))], random(0, most), []}
        :dash -> {[{:from, at.()} | for(_ <- 1..n, do: {:line, at.()})], 3, dash: Enum.random([[most / 9, 0], [most * 9, 1], [0, most / 40]]), cap: :round, offset: -7}
      end
      {us, made} = :timer.tc(fn -> try do Path.stroke(%Path{steps: steps}, {width, [{:join, round} | opts]}, Enum.random([1, 16])) rescue ArgumentError -> :raised end end)
      assert us < 5_000_000, "#{n} of #{kind} took #{div(us, 1000)} ms"
      assert made == :raised or (made.count <= 5 * 65_536 and byte_size(made.block) < 40_000_000)
    end
  end
end
