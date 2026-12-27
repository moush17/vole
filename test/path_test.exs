defmodule Vole.PathTest do
  use ExUnit.Case, async: true
  alias Vole.Path

  @far 1_048_576
  @turn 2 * :math.pi()

  # ---- The other way to know what is inside: each step becomes many short lines, and a level line from the point to the left counts those that it crosses.

  defp fine(steps) do
    {parts, part} = Enum.reduce(steps, {[], []}, fn
      {:from, p}, {parts, part} -> {[part | parts], [p]}
      {:close, true}, {parts, part} -> {[part | parts], [List.last(part)]}
      {:line, p}, {parts, part} -> {parts, [p | part]}
      {:curve, {{a, b}, {c, d}}}, {parts, [{x, y} | _] = part} -> {parts, points(part, fn t -> {(1 - t) ** 2 * x + 2 * t * (1 - t) * a + t * t * c, (1 - t) ** 2 * y + 2 * t * (1 - t) * b + t * t * d} end)}
      {:curve, {{a, b}, {c, d}, {e, f}}}, {parts, [{x, y} | _] = part} ->
        {parts, points(part, fn t -> {s, u, v, w} = {(1 - t) ** 3, 3 * t * (1 - t) ** 2, 3 * t * t * (1 - t), t ** 3}; {s * x + u * a + v * c + w * e, s * y + u * b + v * d + w * f} end)}
      {:arc, {{x, y}, r, a, b}}, {parts, part} -> {parts, points(part, fn t -> {x + r * :math.cos(a + (b - a) * t), y + r * :math.sin(a + (b - a) * t)} end)}
    end)
    for [first | _] = part <- [part | parts], line <- Enum.zip(part, tl(part) ++ [first]), do: line
  end
  defp points(part, at), do: Enum.reduce(0..300, part, &[at.(&1 / 300) | &2])
  defp winding(lines, {x, y}) do
    for {{a, b}, {c, d}} <- lines, b <= y != d <= y, a + (c - a) * (y - b) / (d - b) < x, reduce: 0, do: (n -> if(d > b, do: n + 1, else: n - 1))
  end
  defp apart({x, y}, lines) do
    lines |> Enum.map(fn {{a, b}, {c, d}} ->
      {u, v} = {c - a, d - b}
      t = max(0, min(1, ((x - a) * u + (y - b) * v) / max(u * u + v * v, 1.0e-9)))
      :math.sqrt((a + u * t - x) ** 2 + (b + v * t - y) ** 2)
    end) |> Enum.min()
  end

  # ---- What the card reads: the winding number of a point from the rows of one level.

  defp read(<<l::float-little-32, t::float-little-32, r::float-little-32, b::float-little-32, curves::little-32, rows::little-32, levels::little-32, flags::little-32, 0::128, rest::binary>>) do
    {c, r8} = {curves * 24, rows * 8}
    <<cs::binary-size(^c), rs::binary-size(^r8), entries::binary>> = rest
    %{box: {l, t, r, b}, flags: flags, levels: levels, curves: for(<<c::binary-size(24) <- cs>>, do: for(<<v::float-little-32 <- c>>, do: v)) |> List.to_tuple(),
      rows: for(<<at::little-32, n::little-32 <- rs>>, do: {at, n}) |> List.to_tuple(), entries: for(<<e::little-32 <- entries>>, do: e) |> List.to_tuple()}
  end
  defp in_block(%{box: {_, top, _, bottom}} = b, level, {x, y}) do
    n = 2 ** level
    {at, count} = elem(b.rows, n - 1 + floor((y - top) / (bottom - top) * n))
    for i <- at..(at + count - 1)//1, [_, a, _, _, _, d] = c = elem(b.curves, div(elem(b.entries, i), 2)), a <= y != d <= y, at(c, y) < x, reduce: 0, do: (n -> if(d > a, do: n + 1, else: n - 1))
  end
  # The place on a curve that goes one way, by halves.
  defp at([x0, y0, x1, y1, x2, y2], y) do
    on = fn a, b, c, t -> (1 - t) ** 2 * a + 2 * t * (1 - t) * b + t * t * c end
    {s, t} = Enum.reduce(1..40, {0.0, 1.0}, fn _, {s, t} -> m = (s + t) / 2; if(on.(y0, y1, y2, m) > y == y2 > y0, do: {s, m}, else: {m, t}) end)
    on.(x0, x1, x2, (s + t) / 2)
  end

  defp random(a, b), do: a + :rand.uniform() * (b - a)
  defp spot, do: {random(0, 100), random(0, 100)}
  defp steps do
    Enum.flat_map(1..:rand.uniform(3), fn _ ->
      [from: spot()] ++ for(_ <- 1..(1 + :rand.uniform(4)), do: Enum.random([line: spot(), curve: {spot(), spot()}, curve: {spot(), spot(), spot()}, arc: {spot(), random(1, 30), random(-7, 7), random(-7, 7)}])) ++ Enum.random([[], [close: true], [close: true, line: spot(), line: spot()]])
    end)
  end

  test "1,000 points in 50 paths are inside where many short lines say so, also in the bytes for the card" do
    :rand.seed(:exsss, {1, 2, 3})
    for _ <- 1..50 do
      steps = steps()
      {path, lines} = {Path.new(steps), fine(steps)}
      even = Path.fit(path, 4, :even_odd)
      assert path.clean and even.clean
      {one, two} = {read(path.block), read(even.block)}
      assert {one.flags, two.flags, tuple_size(one.curves), one.box |> elem(3) |> round()} == {0, 0, path.count, path |> Path.box() |> elem(3) |> round()}
      for p <- Stream.repeatedly(&spot/0) |> Stream.filter(&(apart(&1, lines) > 0.1)) |> Enum.take(20) do
        n = winding(lines, p)
        assert Path.inside?(path, p) == (n != 0)
        assert Path.inside?(path, p, :even_odd) == (rem(n, 2) != 0)
        for {b, inside} <- [{one, n != 0}, {two, rem(n, 2) != 0}], level <- 0..(b.levels - 1), {l, t, r, d} = b.box, {x, y} = p do
          assert if(x > l and x < r and y > t and y < d, do: in_block(b, level, p), else: 0) == if(inside, do: 1, else: 0)
        end
      end
    end
  end

  test "the bytes of a rectangle" do
    path = Path.new(from: {0, 0}, line: {8, 0}, line: {8, 4}, line: {0, 4})
    assert {path.clean, path.count, path.fullest, path.box} == {true, 4, 3, {0.0, 0.0, 8.0, 4.0}}
    assert <<shape::binary-size(48), curves::binary-size(96), rows::binary-size(24), entries::binary-size(40)>> = path.block
    assert shape == <<0::64, 8.0::float-little-32, 4.0::float-little-32, 4::little-32, 3::little-32, 2::little-32, 0::little-32, 0::128>>
    # Left, bottom, right, top: the way with the winding number 1.
    assert curves == for(v <- [0, 0, 0, 2, 0, 4, 0, 4, 4, 4, 8, 4, 8, 4, 8, 2, 8, 0, 8, 0, 4, 0, 0, 0], into: "", do: <<v::float-little-32>>)
    # Two levels with 1 and 2 rows. The smallest left side comes first, and the odd numbers say where a curve starts.
    assert for(<<v::little-32 <- rows>>, do: v) == [0, 4, 4, 3, 7, 3]
    assert for(<<v::little-32 <- entries>>, do: v) == [1, 3, 7, 5] ++ [1, 7, 5] ++ [0, 3, 4]
    assert Path.new(from: {0, 0}, line: {0, 4}, line: {8, 4}, line: {8, 0}).block == path.block
  end

  test "a path with nothing inside" do
    there_and_back = [from: {0, 0}, line: {9, 9}]
    ring = [from: {30, 10}, arc: {{20, 10}, 10, 0, @turn}, close: true]
    back = [from: {30, 10}, arc: {{20, 10}, 10, @turn, 0}, close: true]
    for steps <- [[], [from: {5, 5}], there_and_back, [from: {0, 3}, line: {9, 3}, line: {4, 3}, close: true], [from: {2, 2}, close: true], ring ++ back, [from: {7, 7}, arc: {{7, 7}, 0, 0, 3}]] do
      path = Path.new(steps)
      assert {Path.box(path), path.count, path.block, path.clean} == {{0.0, 0.0, 0.0, 0.0}, 0, "", true}
      refute Path.inside?(path, {20, 10})
      refute Path.inside?(path, {0, 0})
    end
    assert Path.points([]).block == ""
    assert Path.points([{0, 0}, {4, 0}, {0, 4}]).block == Path.new(from: {0, 0}, line: {4, 0}, line: {0, 4}).block
  end

  test "curves are within 0.05 pixels at the scale of the step" do
    for steps <- [[from: {90, 50}, arc: {{50, 50}, 40, 0, @turn}, close: true], [from: {0, 0}, curve: {{0, 150}, {100, 150}, {100, 0}}]], lines = fine(steps), path = Path.new(steps), {step, most} <- [{1, 20}, {16, 40}] do
      made = Path.fit(path, step, :nonzero)
      assert made.clean and made.count in 6..most
      for [a, b, c, d, e, f] <- Tuple.to_list(read(made.block).curves), p <- [{a, b}, {(a + 2 * c + e) / 4, (b + 2 * d + f) / 4}], do: assert(apart(p, lines) < 0.053 / step + 0.001)
    end
  end

  test "each limit has an error" do
    for {steps, text} <- [
      {[from: {0, 0}, line: {@far + 1, 0}], "at most 1048576 from 0"}, {[from: {0, -1.1 * @far}], "at most"}, {[from: {0, 0}, line: {10 ** 400, 0}], "at most"}, {[from: {0, 0}, arc: {{0, 0}, 5, 0, 1.0e300}], "at most"},
      {[from: {0, 0}, arc: {{0, 0}, -1, 0, 1}], "radius"}, {[from: {0, 0}, arc: {{0, 0}, @far, -@far, @far}], "at most 65536 curves"},
      {[{:from, {0, 0}} | for(i <- 1..65_537, do: {:line, {rem(i, 100), i}})], "at most 65536 curves"},
      {[{:from, {0, 0}} | for(i <- 1..40_000, do: {:curve, {{rem(i, 2) * 100, i}, {50, i + 1}}})], "at most 65536 curves"},
      {[line: {1, 1}], "first step"}, {[close: true], "first step"}, {[from: {0, 0}, close: false], "not a step"}, {[from: {0, nil}], "not a number"}, {[from: {:line, {1, 2}}], "not a number"},
      {[from: 5], "not a point"}, {[from: {1, 2, 3}], "not a point"}, {[from: {0, 0}, curve: {1, 2}], "not a point"}, {[{5, 6}], "not a step"}, {[:from], "not a step"}, {"M 0 0", "the steps of a path are a list"}, {%{}, "the steps of a path are a list"}
    ] do
      assert Exception.message(assert_raise(ArgumentError, fn -> Path.new(steps) end)) =~ text
    end
    # The largest numbers and the most curves are right.
    assert Path.box(Path.new(from: {-@far, -@far}, line: {@far, -@far}, line: {@far, @far}, line: {-@far, @far})) == {-1.0 * @far, -1.0 * @far, 1.0 * @far, 1.0 * @far}
    most = Path.new(for i <- 0..16_383, {x, y} = {rem(i, 128) * 2, div(i, 128) * 2}, step <- [from: {x, y}, line: {x + 1, y}, line: {x + 1, y + 1}, line: {x, y + 1}], do: step)
    assert {most.clean, most.count} == {true, 65_536}
    assert_raise ArgumentError, fn -> Path.points([{0, 0}, 5]) end
  end

  test "a path over a limit of the cleaning stays as it was, and the card counts its points" do
    :rand.seed(:exsss, {7, 8, 9})
    # 100 long spikes give too many curves with :even_odd, and 3,000 long lines are too much work.
    spikes = for i <- 1..100, do: if(rem(i, 2) == 0, do: {100, i + i * i / 200}, else: {0, 100 - i})
    for {points, rule, flags} <- [{spikes, :even_odd, 3}, {for(_ <- 1..3000, do: spot()), :nonzero, 2}] do
      path = Path.fit(Path.points(points), 1, rule)
      block = read(path.block)
      assert {path.clean, path.count, block.flags} == {false, length(points), flags}
      lines = Enum.zip(points, tl(points) ++ [hd(points)])
      for p <- Enum.take(Stream.repeatedly(&spot/0), 50), {l, t, r, b} = path.box, {x, y} = p, x > l and x < r and y > t and y < b, n = winding(lines, p) do
        assert {in_block(block, block.levels - 1, p), Path.inside?(path, p, rule)} == {n, if(rule == :even_odd, do: rem(n, 2) != 0, else: n != 0)}
      end
    end
  end

  test "40 hostile paths raise or give a path, and none takes 5 s" do
    :rand.seed(:exsss, {4, 5, 6})
    for size <- [30, 300, 1000, 5000, 20_000, 60_000, 65_000, 200_000], kind <- [:lines, :mixed, :coarse, :tall, :wrong] do
      steps = hostile(kind, size)
      {us, made} = :timer.tc(fn -> try do Path.fit(%Path{steps: steps}, Enum.random([1, 64, @far]), Enum.random([:nonzero, :even_odd])) rescue ArgumentError -> :raised end end)
      # 60,000 lines take about 2 s on a busy computer. Time that grows with the square is far over the limit.
      assert us < 5_000_000, "#{size} of #{kind} took #{div(us, 1000)} ms"
      assert made == :raised or (made.count <= 5 * 65_536 and byte_size(made.block) < 40_000_000)
      if size == 200_000 or kind == :wrong, do: assert(made == :raised)
    end
  end
  defp wide(most), do: {random(-most, most), random(-most, most)}
  defp hostile(:lines, n), do: [from: wide(@far)] ++ for(_ <- 1..n, do: {:line, wide(@far)})
  defp hostile(:mixed, n) do
    most = Enum.random([1.0e-6, 100, @far])
    [from: wide(most)] ++ for(_ <- 1..n, do: Enum.random([from: wide(most), close: true, curve: {wide(most), wide(most)}, curve: {wide(most), wide(most), wide(most)}, arc: {wide(most), random(0, most), random(-9, 9), random(-9, 9)}]))
  end
  # Many points and many lines lie on each other.
  defp hostile(:coarse, n), do: [from: {0, 0}] ++ for(_ <- 1..n, do: {:line, {:rand.uniform(30), :rand.uniform(30)}})
  # All lines are high, and all start in one place.
  defp hostile(:tall, n), do: [from: {0, 0}] ++ for(i <- 1..n, do: {:line, if(rem(i, 2) == 0, do: {0, 0}, else: {i, @far - i})})
  defp hostile(:wrong, n), do: List.insert_at(hostile(:mixed, n), n, Enum.random([:close, {:line, {0, 2 ** 5000}}, {:line, {"0", 0}}, {:curve, {}}, {:arc, {{0, 0}, 1, 0, 1.0e308}}]))
end
