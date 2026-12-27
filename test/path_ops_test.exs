defmodule Vole.PathOpsTest do
  use ExUnit.Case, async: true
  alias Vole.{Font, Path}

  @turn 2 * :math.pi()
  @ops [union: 1, intersection: 1, difference: 1, xor: 1]

  # ---- The other way to know the answer: points, asked one by one in the first two paths.

  defp area(%Path{steps: steps}) do
    {sum, _, _} = Enum.reduce(steps, {0.0, nil, nil}, fn
      {:from, p}, {sum, _, _} -> {sum, p, p}
      {:line, p}, {sum, at, start} -> {sum + cross(at, p) / 2, p, start}
      {:curve, {c, p}}, {sum, at, start} -> {sum + (2 * cross(at, c) + 2 * cross(c, p) + cross(at, p)) / 6, p, start}
      {:close, true}, {sum, at, start} -> {sum + cross(at, start) / 2, start, start}
    end)
    abs(sum)
  end
  defp cross({a, b}, {c, d}), do: a * d - c * b
  defp all(a, b, rule \\ :nonzero), do: Map.new(@ops, fn {op, _} -> {op, apply(Path, op, [a, b, rule])} end)
  defp truth(:union, a, b), do: a or b
  defp truth(:intersection, a, b), do: a and b
  defp truth(:difference, a, b), do: a and not b
  defp truth(:xor, a, b), do: a != b

  defp check(a, b, rule) do
    paths = all(a, b, rule)
    {one, two, long} = {area(Path.simplify(a, rule)), area(Path.simplify(b, rule)), Path.length(a) + Path.length(b)}
    [u, i, d, x] = for op <- [:union, :intersection, :difference, :xor], do: area(paths[op])
    for {left, right} <- [{u + i, one + two}, {u - i, x}, {d + i, one}], do: assert_in_delta(left, right, 0.004 * long + 1.0e-9)
    {l, t, r, b2} = Path.box(Path.union(a, b, rule))
    for _ <- 1..12 do
      p = {l + :rand.uniform() * (r - l), t + :rand.uniform() * (b2 - t)}
      # A point beside an edge can go to each side.
      unless Enum.any?([a, b], &beside?(&1, p, max(r - l, b2 - t) / 5_000)) do
        for {op, path} <- paths, rule2 <- [:nonzero, :even_odd], Path.inside?(path, p, rule2) != truth(op, Path.inside?(a, p, rule), Path.inside?(b, p, rule)), do: flunk("#{op} #{rule} at #{inspect(p)}: #{inspect({a.steps, b.steps}, limit: :infinity)}")
      end
    end
  end
  defp beside?(path, {x, y}, e), do: (for(u <- [-e, e], v <- [-e, e], rule <- [:nonzero, :even_odd], uniq: true, do: {rule, Path.inside?(path, {x + u, y + v}, rule)}) |> length()) > 2

  defp rect(x, y, w, h), do: Path.new(from: {x, y}, line: {x + w, y}, line: {x + w, y + h}, line: {x, y + h}, close: true)
  defp circle(x, y, r, b \\ @turn), do: Path.new(from: {x + r, y}, arc: {{x, y}, r, 0, b}, close: true)
  defp points(path), do: for({kind, _} <- path.steps, kind in [:from, :line, :curve], do: kind) |> length()

  test "equal edges are one edge, and the points of the paths stay as they are" do
    a = rect(0.1, 0, 40, 40)
    b = rect(40.1, 0, 20, 40)
    r = all(a, b)
    assert Enum.sort(Keyword.values(Keyword.delete(r.union.steps, :close))) == [{0.1, 0}, {0.1, 40}, {60.1, 0}, {60.1, 40}]
    assert r.intersection.steps == []
    assert area(r.difference) == 1600.0 and points(r.difference) == 4
    # The same path two times, and the other way around.
    back = Path.new(from: {0.1, 40}, line: {40.1, 40}, line: {40.1, 0}, line: {0.1, 0}, close: true)
    for b <- [a, back], r = all(a, b) do
      assert {points(r.union), points(r.intersection), r.difference.steps, r.xor.steps} == {4, 4, [], []}
    end
  end

  test "touching" do
    # An edge inside of an edge, a corner on an edge, a corner on a corner, a circle that touches a line and a circle in a circle that touches it.
    a = rect(0, 0, 40, 40)
    assert points(Path.union(a, rect(40, 10, 20, 20))) == 8
    r = all(a, Path.points([{40, 20}, {60, 10}, {60, 30}]))
    assert {r.intersection.steps, area(r.union), area(r.difference)} == {[], 1800.0, 1600.0}
    r = all(a, rect(40, 40, 10, 10))
    assert {r.intersection.steps, area(r.union), Keyword.get_values(r.union.steps, :close)} == {[], 1700.0, [true, true]}
    r = all(a, circle(60, 20, 20))
    assert r.intersection.steps == []
    assert_in_delta area(r.xor), 1600 + 400 * :math.pi(), 0.1
    r = all(circle(60, 20, 20), circle(70, 20, 10))
    assert_in_delta area(r.difference), 300 * :math.pi(), 0.1
    assert_in_delta area(r.union), 400 * :math.pi(), 0.1
    refute Path.inside?(r.difference, {70, 20})
  end

  test "almost equal edges leave no thin parts" do
    a = rect(0, 0, 40, 40)
    c = circle(40, 20, 15)
    cut = Path.difference(a, c)
    assert Path.intersection(cut, c).steps == []
    assert Path.difference(cut, a).steps == []
    again = Path.union(cut, c)
    assert Keyword.get_values(again.steps, :close) == [true]
    assert_in_delta area(again), area(Path.union(a, c)), 0.001
    # The same shape a very small way off.
    for off <- [1.0e-12, 1.0e-9, 1.0e-6, 1.0e-5], b = Path.new(from: {off, 0}, line: {40, off}, line: {40 - off, 40}, line: {0, 40}, close: true) do
      assert Path.xor(a, b).steps == []
      assert points(Path.union(a, b)) == 4
    end
  end

  test "simplify" do
    star = Path.points([{50, 0}, {80, 90}, {0, 35}, {100, 35}, {20, 90}])
    assert points(Path.simplify(star)) == 10
    # Five triangles that touch in their corners. No part goes across another one.
    odd = Path.simplify(star, :even_odd)
    assert length(Keyword.get_values(odd.steps, :close)) == 5 and points(odd) == 15
    assert Path.simplify(odd).steps |> length() == length(odd.steps)
    line = star |> Path.stroke({6, join: :round}) |> Path.simplify()
    assert Path.inside?(line, {65, 45}) and not Path.inside?(line, {50, 60})
    assert Path.simplify(Path.new([])).steps == []
    assert Path.simplify(Path.points([{0, 0}, {40, 10}])).steps == []
    # A hole with the rule of the first path goes the other way in the result.
    ring = Path.new(from: {70, 50}, arc: {{50, 50}, 20, 0, @turn}, close: true, from: {60, 50}, arc: {{50, 50}, 10, 0, @turn}, close: true)
    assert Path.inside?(ring, {50, 50}) and not Path.inside?(Path.simplify(ring, :even_odd), {50, 50})
  end

  test "the unit and the place of the paths do not count" do
    {a, b} = {rect(0, 0, 3, 2), circle(3, 1, 1)}
    want = area(Path.union(a, b))
    for s <- [0.001, 1, 1000], {u, v} <- [{0, 0}, {40_000, -300}] do
      at = fn {x, y} -> {x * s + u, y * s + v} end
      [a, b] = for p <- [a, b], do: Path.new(Enum.map(p.steps, fn {:arc, {c, r, x, y}} -> {:arc, {at.(c), r * s, x, y}}; {:close, _} = c -> c; {k, p} -> {k, at.(p)} end))
      {l, t, r, bottom} = box(Path.union(a, b))
      assert_in_delta (r - l) / s, 4, 0.001
      assert_in_delta (bottom - t) / s, 2, 0.001
      if u == 0, do: assert_in_delta(area(Path.union(a, b)) / s / s, want, 0.001)
    end
  end
  # The box of the steps. `Path.box/1` has the grid of the card.
  defp box(path) do
    ps = Enum.flat_map(path.steps, fn {:curve, {_, p}} -> [p]; {k, p} when k in [:from, :line] -> [p]; _ -> [] end)
    {{l, r}, {t, b}} = {ps |> Enum.map(&elem(&1, 0)) |> Enum.min_max(), ps |> Enum.map(&elem(&1, 1)) |> Enum.min_max()}
    {l, t, r, b}
  end

  test "random paths, letters and what comes out of an operation: the areas fit together, and points are on the right side" do
    {:ok, font} = Font.load("test/fonts/DejaVuSans.ttf")
    :rand.seed(:exsss, {4, 26, 12})
    i = fn a, b -> a + :rand.uniform(b - a + 1) - 1 end
    grid = fn -> {i.(0, 8) * 24, i.(0, 8) * 24} end
    step = fn -> (case i.(0, 3) do 0 -> {:curve, {grid.(), grid.()}}; 1 -> {:curve, {grid.(), grid.(), grid.()}}; _ -> {:line, grid.()} end) end
    ring = fn -> Path.new([{:from, grid.()} | for(_ <- 1..i.(2, 6), do: step.())] ++ [close: true]) end
    letter = fn -> (z = i.(80, 200) / font.upm; Path.new(Font.steps(Font.contours(font, Font.gid(font, i.(?!, ?~))), fn {x, y} -> {40 + x * z, 180 - y * z} end))) end
    round = fn -> circle(i.(2, 8) * 20, i.(2, 8) * 20, i.(1, 5) * 20, i.(1, 4) / 4 * @turn) end
    make = fn -> Enum.random([ring, ring, letter, round]).() end
    for n <- 1..60, a = make.(), b = make.(), rule = Enum.at([:nonzero, :even_odd], rem(n, 2)) do
      check(a, b, rule)
      if rem(n, 3) == 0, do: check(apply(Path, Enum.random(Keyword.keys(@ops)), [a, b, rule]), b, :nonzero)
    end
  end

  test "wrong arguments raise" do
    a = rect(0, 0, 1, 1)
    assert_raise ArgumentError, ~r/the rule of a path/, fn -> Path.union(a, a, :odd) end
    assert_raise ArgumentError, ~r/not a number/, fn -> Path.at(a, nil) end
    assert_raise ArgumentError, ~r/no length/, fn -> Path.at(Path.new([]), 1) end
    # Too much work ends in a sentence, and in limited time.
    many = Path.points(for n <- 1..3000, do: {rem(n * 7919, 5003), rem(n * 104_729, 4999)})
    assert_raise ArgumentError, ~r/too much work/, fn -> Path.simplify(many) end
    # A circle has about 40 pieces, so the limit of an operation is not the one of the path.
    dots = Path.new(for n <- 1..1700, p <- [from: {n * 5 + 1, 0}, arc: {{n * 5, 0}, 1, 0, @turn}], do: p)
    assert_raise ArgumentError, ~r/an operation on paths has at most 65536 pieces/, fn -> Path.simplify(dots) end
    # A struct made by hand.
    for {steps, text} <- [{nil, "list of steps"}, {[from: {0, nil}], "not a number"}, {[from: {0, 0}, line: {10 ** 400, 0}], "at most"}, {[from: {0, 0}, curve: {1, 2}], "not a point"}, {[line: {1, 1}], "first step"}, {[5], "not a step"}],
        run <- [&Path.length/1, &Path.at(&1, 0), &Path.part(&1, 0, 1), &Path.simplify/1, &Path.union(a, &1), &Path.union(&1, a)] do
      assert Exception.message(assert_raise(ArgumentError, fn -> run.(%Path{steps: steps}) end)) =~ text
    end
  end

  test "a result is never outside of the largest numbers" do
    far = 1_048_576
    assert_raise ArgumentError, ~r/an arc is at most/, fn -> Path.new(from: {0, 0}, arc: {{far, 0}, 1, 0, 1}) end
    for r <- [1, 7, 1000], x = far - r do
      assert {_, _, right, down} = Path.box(Path.xor(circle(x, x, r), Path.points([{x, x}, {x, x + r}, {x - r, x}])))
      assert_in_delta right, far, 0.1
      assert_in_delta down, far, 0.1
    end
  end

  test "no path takes long: many points in one place, many curves between two points, tiny curves" do
    :rand.seed(:exsss, {1, 2, 3})
    spot = fn size -> {size * :rand.uniform(), size * :rand.uniform()} end
    # 65,000 points in 16 pixels and one far away stand in a few of the first tiles.
    cluster = [{:from, {4096, 4096}} | for(_ <- 1..65_000, do: {:line, spot.(16)})]
    # Each curve has the same two ends and another middle.
    fro = [{:from, {0, 0}} | for(n <- 1..65_000, do: {:curve, {spot.(100), if(rem(n, 2) == 1, do: {100, 100}, else: {0, 0})}})]
    for steps <- [cluster, fro], do: assert(fast(fn -> assert_raise ArgumentError, ~r/too much work/, fn -> Path.simplify(%Path{steps: steps}) end end))
    # Points close together are no reason to raise: 1,000 small squares in 10 pixels beside a large rectangle.
    dots = for n <- 0..999, {x, y} = {rem(n, 32) * 0.3, div(n, 32) * 0.3}, step <- [from: {x, y}, line: {x + 0.1, y}, line: {x + 0.1, y + 0.1}, line: {x, y + 0.1}, close: true], do: step
    assert fast(fn -> assert points(Path.union(%Path{steps: dots}, rect(50, 0, 4000, 4000))) == 4004 end)
    # The squares of these numbers have few digits in a float.
    tiny = Path.new(from: {0, 0}, curve: {{1.0e-160, 2.0e-160}, {3.0e-160, 0}, {4.0e-160, 1.0e-160}})
    assert fast(fn -> assert_in_delta Path.length(tiny) * 1.0e160, 4.48, 0.01; Path.at(tiny, 2.0e-160); Path.part(tiny, 1.0e-160, 2.0e-160) end)
  end
  defp fast(run), do: (run |> :timer.tc() |> elem(0)) < 5_000_000

  test "the length, a place and a part" do
    road = Path.new(from: {0, 0}, line: {100, 0}, curve: {{150, 0}, {150, 50}}, from: {0, 80}, line: {0, 180})
    assert Path.length(rect(0, 0, 30, 40)) == 140.0
    assert Path.length(Path.new(from: {0, 0}, line: {30, 0}, line: {30, 40})) == 70.0
    assert_in_delta Path.length(circle(50, 50, 20)), 20 * @turn, 1.0e-9
    # A quadratic curve has a formula: the one for this quarter of a parabola.
    assert_in_delta Path.length(road), 200 + 50 * (1 + :math.log(1 + :math.sqrt(2)) / :math.sqrt(2)), 1.0e-6
    # A cubic curve with a cusp goes there and back.
    cusp = Path.new(from: {0, 0}, curve: {{100, 100}, {0, 100}, {100, 0}})
    many = for t <- 0..20_000, t = t / 20_000, s = 1 - t, do: {300 * s * s * t + 100 * t * t * t, 300 * s * s * t + 300 * s * t * t}
    assert_in_delta Path.length(cusp), many |> Enum.zip(tl(many)) |> Enum.map(fn {{a, b}, {c, d}} -> :math.sqrt((c - a) ** 2 + (d - b) ** 2) end) |> Enum.sum(), 1.0e-3

    assert Path.at(road, 60) == {{60.0, 0.0}, {1.0, 0.0}}
    assert Path.at(road, -5) == {{0, 0}, {1.0, 0.0}}
    assert Path.at(road, 1.0e6) == {{0, 180}, {0.0, 1.0}}
    # A path can be longer than the largest number of a point, and each distance is right.
    chart = Path.points(for n <- 0..5000, do: {n, rem(n, 2) * 300})
    long = Path.length(chart)
    assert long > 1.4e6 and Path.at(chart, long * 2) == Path.at(chart, 10 ** 400)
    assert {elem(Path.at(chart, 10 ** 400), 0), Path.part(chart, -(10 ** 400), 10 ** 400).steps} == {{5000, 0}, chart.steps}
    assert_in_delta Path.length(Path.part(chart, 0, long * 0.9)), long * 0.9, 1.0e-3
    assert {{x, y}, {u, v}} = Path.at(circle(50, 50, 20), 5 * @turn)
    for {got, want} <- [{x, 50}, {y, 70}, {u, -1}, {v, 0}], do: assert_in_delta(got, want, 1.0e-9)
    # A curve that starts in its own pull point.
    assert {_, {u, v}} = Path.at(Path.new(from: {0, 0}, curve: {{0, 0}, {0, 50}, {50, 50}}), 0)
    assert_in_delta u, 0, 0.001
    assert_in_delta v, 1, 0.001

    for path <- [road, cusp, circle(50, 50, 20)], long = Path.length(path), {a, b} <- [{0, 0.3}, {0.2, 0.9}, {0.5, 1}], part = Path.part(path, a * long, b * long) do
      assert_in_delta Path.length(part), (b - a) * long, 1.0e-6 * long
      for t <- [0.1, 0.5, 0.8] do
        {{{x, y}, _}, {{c, d}, _}} = {Path.at(path, (a + t * (b - a)) * long), Path.at(part, t * (b - a) * long)}
        assert abs(x - c) + abs(y - d) < 1.0e-4 * long
      end
    end
    assert Path.part(road, 0, 1000).steps == road.steps
    assert Path.part(rect(0, 0, 30, 40), 0, 1000).steps == rect(0, 0, 30, 40).steps
    assert Path.part(road, 50, 50).steps == []
  end
end
