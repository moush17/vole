defmodule Vole.Path.Clean do
  @moduledoc false
  # Makes a path clean: no part of it lies over another part. The new path has the same boundary, the rule `:nonzero`, and only the winding numbers 0 and 1.
  #
  # 1. The ends of all curves go onto a fine grid. For each pair of curves whose boxes touch, the curves become short lines between points of the grid.
  # 2. The lines give the places where curves cross, touch or lie on each other. A place is a fraction of whole numbers, so it is exact, and no test of a side can be wrong.
  # 3. The places cut the path into runs. Nothing touches the inside of a run, so one winding number on each side holds for all of the run.
  # 4. A run stays when one side is inside and the other is outside. Runs that lie on each other count as one. The runs that stay are linked to closed parts.
  # 5. The result has pieces of the old curves, not the short lines. So the short lines decide only where to cut.
  #
  # The own check draws some lines through the old path and through the new one, with other code than above, and compares what is inside.

  # How far a short line can be from its curve, in steps of the grid, and how thick a wrong place can be. Two such distances and the rounding stay under `@thick`, which is 0.05 pixels.
  @bend 3
  @thick 12.8
  # The own check: the number of lines.
  @checks 64
  # The limit of the work. It counts steps of about 10 ns and does not look at a clock, so a path gives the same result on each computer.
  # One look at the boxes of two curves is 1 step. The others were measured against it: a short line, half of the lines of a curve, two lines that cross with the runs that come from it, a curve beside a run, and a curve and one place of it in the own check.
  @most 50_000_000
  @line 60
  @half 10
  @cross 480
  @look 4
  @scan 20
  @check 100
  # A path has less than half as many curves, so two winding numbers fit into one number.
  @other 1_048_576

  @doc "The clean curves for the curves of closed parts. An empty list says that nothing is inside. The answer is `:hard` when the work or the result is too large, or when the own check fails."
  def new(parts, grid, rule) do
    work = :counters.new(1, [])
    {closed, _} = Enum.map_reduce(parts, 0, &on_grid(&1, &2, grid))
    case Enum.concat(closed) do
      [] -> []
      all ->
        rows = rows(all)
        {lines, hits} = pairs(rows, work)
        runs = for part <- closed, run <- runs(part, hits), reduce: %{}, do: (runs -> ({key, run} = side(run, lines); Map.update(runs, key, [run], &[run | &1])))
        # The runs that lie on each other, with the winding numbers on both sides.
        sides = for {_, [{_, _, point} | _] = same} <- runs, left = winding(rows, lines, point, work), do: {left, left + (same |> Enum.map(&elem(&1, 1)) |> Enum.sum()), same}
        # Most paths touch nothing, and then all of it stays.
        case hits == %{} and sides |> Enum.map(fn {left, right, _} -> {min(left, right), max(left, right)} end) |> Enum.uniq() do
          [{0, 1}] -> Enum.concat(parts)
          [{-1, 0}] -> for part <- parts, {a, b, x, y, c, d} <- part, reduce: [], do: (all -> [{c, d, x, y, a, b} | all])
          _ -> linked(sides, Enum.concat(parts), grid, rule, work)
        end
    end
  catch
    :hard -> :hard
  end
  defp linked(sides, old, grid, rule, work) do
    new = sides |> Enum.flat_map(&keep(&1, rule)) |> link() |> Enum.flat_map(&part(&1, grid)) |> Enum.flat_map(&Vole.Path.one_way/1)
    if length(new) <= 4 * length(old) + 1024 and same?([{old, 1}], new, rule, @thick / grid, work), do: new, else: :hard
  end

  @doc """
  The clean parts of an operation on two shapes: a list of lists of curves, or `:hard` as in `new/3`. `a` and `b` are their closed parts in steps of the grid, after `Vole.Path.Weld`. `old` is the same two before it, for the own check.
  `op` gets two booleans, inside of the first shape and inside of the second one, and says if the place is inside of the result. A part whose area is that of a line with the width `thin` goes away, and `thick` is how thick a wrong place can be.
  """
  def both(a, b, old, op, rule, {thin, thick}, work) do
    {first, n} = Enum.map_reduce(a, 0, &on_grid(&1, &2, 1))
    {second, _} = Enum.map_reduce(b, n, &on_grid(&1, &2, 1))
    [one, two, all] = for closed <- [first, second, first ++ second], do: closed |> Enum.concat() |> rows()
    {lines, hits} = pairs(all, work)
    runs = for part <- first ++ second, run <- runs(part, hits), reduce: %{}, do: (runs -> ({key, run} = side(run, lines); Map.update(runs, key, [run], &[run | &1])))
    # Both winding numbers are one number: the one of the first shape plus @other times the one of the second shape.
    sides = for {_, [{_, _, point} | _] = same} <- runs, left = winding(one, lines, point, work) + @other * winding(two, lines, point, work) do
      {left, left + (same |> Enum.map(fn {[{curve, _, _} | _], way, _} -> if(elem(curve, 0) < n, do: way, else: way * @other) end) |> Enum.sum()), same}
    end
    rule = {op, rule}
    parts = sides |> Enum.flat_map(&keep(&1, rule)) |> link_beside(lines) |> Enum.map(fn part -> part |> part(1) |> Enum.flat_map(&Vole.Path.one_way/1) end)
    if same?(old, Enum.concat(parts), rule, thick, work), do: Enum.reject(parts, &thin?(&1, thin)), else: :hard
  catch
    :hard -> :hard
  end
  defp thin?(part, thin) do
    {area, long} = for {a, b, x, y, c, d} <- part, reduce: {0, 0} do
      {area, long} -> {area + 2 * ((a - c) * (y - b) - (x - a) * (b - d)) / 6 + (a * d - c * b) / 2, long + abs(c - a) + abs(d - b)}
    end
    abs(area) <= thin / 2 * long
  end

  @doc "The smallest and the largest x and y of curves that go one way."
  def box(curves), do: {curves |> Enum.flat_map(fn {a, _, _, _, b, _} -> [a, b] end) |> Enum.min_max(), curves |> Enum.flat_map(fn {_, a, _, _, _, b} -> [a, b] end) |> Enum.min_max()}

  @doc false
  def work(work, n) do
    :counters.add(work, 1, n)
    if :counters.get(work, 1) > @most, do: throw(:hard)
  end

  # ---- 1. The grid. A curve is `{number, number of the next one, x0, y0, x1, y1, x2, y2}`, with the ends as whole numbers.

  defp on_grid(part, first, grid) do
    cs = for {x0, y0, x1, y1, x2, y2} <- part, {a, b, c, d} = {round(x0 * grid), round(y0 * grid), round(x2 * grid), round(y2 * grid)}, a != c or b != d, do: {a, b, between(x1 * grid, a, c), between(y1 * grid, b, d), c, d}
    last = first + length(cs) - 1
    {for({{a, b, x, y, c, d}, i} <- Enum.with_index(cs, first), do: {i, if(i == last, do: first, else: i + 1), a, b, x, y, c, d}), last + 1}
  end
  def between(v, a, b) when a <= b, do: v |> max(a) |> min(b)
  def between(v, a, b), do: v |> max(b) |> min(a)

  # How many rows are useful for curves with this height in all. With more, high curves stand in very many rows, and no row gets much shorter.
  def how_many(count, high, spans, most), do: min(most, count / 2) |> min(8 * count * high / max(spans, high)) |> max(1)

  # The curves in rows, each row with the smallest left side first. An item is `{left, right, top, bottom, curve}`.
  defp rows([]), do: {0, 1, %{}}
  defp rows(all) do
    boxes = for {_, _, a, b, _, _, c, d} = curve <- all, do: {min(a, c), max(a, c), min(b, d), max(b, d), curve}
    {top, bottom} = {boxes |> Enum.map(&elem(&1, 2)) |> Enum.min(), boxes |> Enum.map(&elem(&1, 3)) |> Enum.max()}
    spans = boxes |> Enum.map(&(elem(&1, 3) - elem(&1, 2))) |> Enum.sum()
    high = if top == bottom, do: 1, else: div(bottom - top, trunc(how_many(length(all), bottom - top, spans, 1024))) + 1
    {top, high, boxes |> Enum.sort(:desc) |> Enum.reduce(%{}, fn {_, _, a, b, _} = box, rows ->
      Enum.reduce(div(a - top, high)..div(b - top, high), rows, fn r, rows -> Map.update(rows, r, [box], &[box | &1]) end)
    end)}
  end

  # Looks at the pairs of curves whose boxes touch, each pair one time: in the row where the lower one of the two starts.
  # Gives the short lines of these curves by number, and the places where the curves meet by number.
  defp pairs({top, high, rows}, work), do: Enum.reduce(rows, {%{}, %{}}, fn {r, row}, out -> in_row(row, top + r * high, high, work, out) end)
  defp in_row([], _, _, _, out), do: out
  defp in_row([a | rest], y, high, work, out), do: in_row(rest, y, high, work, with_one(a, rest, y, high, work, 1, out))
  defp with_one({_, right, top, bottom, a} = box, [{left, r, t, b, c} | rest], y, high, work, n, out) when left <= right do
    {from, to} = {max(top, t), min(bottom, b)}
    # Two neighbors whose boxes have only their common end do not count.
    apart = from == to and left == min(right, r) and (elem(a, 1) == elem(c, 0) or elem(c, 1) == elem(a, 0))
    out = if from <= to and from >= y and from < y + high and not apart, do: meet(a, c, out, work), else: out
    with_one(box, rest, y, high, work, n + 1, out)
  end
  defp with_one(_, _, _, _, work, n, out), do: (work(work, n); out)

  # The short lines of a curve as a tuple: `{number, t0, t1, x0, y0, x1, y1}`.
  defp lines({_, _, a, b, x, y, c, d}, work) do
    n = ceil(:math.sqrt(max(abs(a - 2 * x + c), abs(b - 2 * y + d)) / 4 / @bend))
    work(work, n * @line)
    {points, _} = Enum.flat_map_reduce(1..(n - 1)//1, {a, b}, fn i, {u, v} = last ->
      t = i / n
      # Also after rounding, the points go one way.
      p = {on(a, x, c, t) |> round() |> between(u, c), on(b, y, d, t) |> round() |> between(v, d)}
      if p == last or p == {c, d}, do: {[], last}, else: {[{t, p}], p}
    end)
    points = [{0.0, {a, b}} | points] ++ [{1.0, {c, d}}]
    points |> Enum.zip(tl(points)) |> Enum.with_index(fn {{s, {a, b}}, {t, {c, d}}}, i -> {i, s, t, a, b, c, d} end) |> List.to_tuple()
  end
  defp on(a, b, c, t), do: mixed(a, b, c, t, t)
  def mixed(a, b, c, s, t), do: (u = a + (b - a) * s; v = b + (c - b) * s; u + (v - u) * t)

  # ---- 2. Where two curves meet. A place is `{line, part, whole, t, point}`. It lies `part / whole` along its line. A point is `{x, y, under}`, as small as possible.

  defp meet(a, b, {lines, hits}, work) do
    {i, j, next, before} = {elem(a, 0), elem(b, 0), elem(a, 1) == elem(b, 0), elem(b, 1) == elem(a, 0)}
    lines = for c <- [a, b], not is_map_key(lines, elem(c, 0)), reduce: lines, do: (lines -> Map.put(lines, elem(c, 0), lines(c, work)))
    {ps, qs} = {Map.fetch!(lines, i), Map.fetch!(lines, j)}
    hits = for {p, q} <- near(ps, 0, tuple_size(ps) - 1, qs, 0, tuple_size(qs) - 1, work, []), {over, u, v} <- cross(p, q),
      over or not ((next and elem(u, 3) == 1.0 and elem(v, 3) == 0.0) or (before and elem(u, 3) == 0.0 and elem(v, 3) == 1.0)), {k, place} <- [{i, u}, {j, v}], reduce: hits do
        hits -> Map.update(hits, k, [place], &[place | &1])
    end
    {lines, hits}
  end
  # The pairs of lines whose boxes touch, from line `i` to `m` and from `j` to `n`. The lines of a curve go one way, so the first and the last point are the corners of the box of all lines between them. Halves that do not touch go away at once.
  defp near(ps, i, m, qs, j, n, work, out) do
    {{_, _, _, ax, ay, _, _}, {_, _, _, _, _, bx, by}, {_, _, _, cx, cy, _, _}, {_, _, _, _, _, dx, dy}} = {elem(ps, i), elem(ps, m), elem(qs, j), elem(qs, n)}
    cond do
      max(ax, bx) < min(cx, dx) or min(ax, bx) > max(cx, dx) or max(ay, by) < min(cy, dy) or min(ay, by) > max(cy, dy) -> work(work, @half); out
      i == m and j == n -> work(work, @cross); [{elem(ps, i), elem(qs, j)} | out]
      m - i >= n - j -> work(work, @half); k = div(i + m, 2); near(ps, i, k, qs, j, n, work, near(ps, k + 1, m, qs, j, n, work, out))
      true -> work(work, @half); k = div(j + n, 2); near(ps, i, m, qs, j, k, work, near(ps, i, m, qs, k + 1, n, work, out))
    end
  end

  # `{do they lie on each other, the place on p, the place on q}`
  defp cross({_, _, _, ax, ay, cx, cy} = p, {_, _, _, bx, by, dx, dy} = q) do
    {rx, ry, sx, sy, wx, wy} = {cx - ax, cy - ay, dx - bx, dy - by, bx - ax, by - ay}
    {under, u, v} = {rx * sy - ry * sx, wx * sy - wy * sx, wx * ry - wy * rx}
    {under, u, v} = if under < 0, do: {-under, -u, -v}, else: {under, u, v}
    cond do
      under > 0 and u >= 0 and u <= under and v >= 0 and v <= under ->
        point = cond do
          u == 0 -> {ax, ay, 1}
          u == under -> {cx, cy, 1}
          v == 0 -> {bx, by, 1}
          v == under -> {dx, dy, 1}
          true -> least(ax * under + rx * u, ay * under + ry * u, under)
        end
        [{false, place(p, u, under, point), place(q, v, under, point)}]
      under == 0 and v == 0 ->
        # The ends of one line on the other one.
        {long, wide, b0, a0} = {rx * rx + ry * ry, sx * sx + sy * sy, wx * rx + wy * ry, -(wx * sx + wy * sy)}
        {b1, a1} = {b0 + sx * rx + sy * ry, a0 + rx * sx + ry * sy}
        over = max(min(b0, b1), 0) < min(max(b0, b1), long)
        for({at, end_, point} <- [{b0, 0, {bx, by, 1}}, {b1, 1, {dx, dy, 1}}], at >= 0 and at <= long, do: {over, place(p, at, long, point), place(q, end_, 1, point)}) ++
          for({at, end_, point} <- [{a0, 0, {ax, ay, 1}}, {a1, 1, {cx, cy, 1}}], at >= 0 and at <= wide, do: {over, place(p, end_, 1, point), place(q, at, wide, point)})
      true -> []
    end
  end
  defp least(x, y, under), do: (g = x |> Integer.gcd(under) |> Integer.gcd(y); {div(x, g), div(y, g), div(under, g)})
  defp place({i, s, _, _, _, _, _}, 0, _, point), do: {i, 0, 1, s, point}
  defp place({i, _, t, _, _, _, _}, n, n, point), do: {i + 1, 0, 1, t, point}
  defp place({i, s, t, _, _, _, _}, u, n, point), do: {i, u, n, s + (t - s) * (u / n), point}

  # ---- 3. The runs. A run is a list of `{curve, place, place}`.

  defp runs(closed, hits) do
    all = Enum.flat_map(closed, fn {i, _, a, b, _, _, c, d} = curve ->
      hs = hits |> Map.get(i, []) |> Enum.sort(&before?/2) |> Enum.dedup_by(&elem(&1, 4))
      cuts(curve, {0, 0, 1, 0.0, {a, b, 1}}, hs, {-1, 0, 1, 1.0, {c, d, 1}})
    end)
    case Enum.split_while(all, &(&1 != :cut)) do
      {[], []} -> []
      {all, []} -> [all]
      {head, tail} -> tail ++ head |> Enum.chunk_by(&(&1 == :cut)) |> Enum.reject(&(hd(&1) == :cut))
    end
  end
  defp before?({i, a, m, _, _}, {j, b, n, _, _}), do: i < j or (i == j and a * n <= b * m)
  defp cuts(curve, {_, _, _, _, p}, [{_, _, _, _, p} = hit | rest], last), do: [:cut | cuts(curve, hit, rest, last)]
  defp cuts(curve, from, [hit | rest], last), do: [{curve, from, hit}, :cut | cuts(curve, hit, rest, last)]
  defp cuts(_, {_, _, _, _, p}, [], {_, _, _, _, p}), do: []
  defp cuts(curve, from, [], last), do: [{curve, from, last}]

  # `{key, {run, direction, point}}`: runs that lie on each other have the same key. They are one part of one line, because each point where a line ends cuts all that lies on it.
  # The direction is 1 when y grows, or x on a level line. The point is in the middle of the first short line of the run.
  defp side([{{i, _, a, b, _, _, c, d}, {k, _, _, _, p}, {l, part, _, _, q}} | rest] = run, lines) do
    # A curve with no lines touches no other box. So the winding number is the same in all of its box, and the straight line between its ends does.
    {a, b, c, d, whole} = case lines do %{^i => ls} -> {_, _, _, a, b, c, d} = elem(ls, k); {a, b, c, d, false}; _ -> {a, b, c, d, true} end
    one = not whole and rest == [] and (l == k or (l == k + 1 and part == 0))
    {x, y, m} = p
    {u, v, n} = to = if one, do: q, else: {c, d, 1}
    {if(one, do: {min(p, to), max(p, to)}, else: {i, k, p}), {run, if(d > b or (d == b and c > a), do: 1, else: -1), {x * n + u * m, y * n + v * m, 2 * m * n}}}
  end

  # ---- 4. What stays

  # Over a line whose y grows, from left to right, the winding number grows by 1. On a level line `winding` gives the side with the larger y, which is the same side of the direction.
  defp keep({left, right, [{run, way, _} | more]}, rule) do
    case {inside?(left, rule), inside?(right, rule)} do
      {same, same} -> []
      {_, right} ->
        want = if right, do: 1, else: -1
        case Enum.find(more, &(elem(&1, 1) == want)) do
          _ when way == want -> [run]
          {run, _, _} -> [run]
          nil -> [run |> Enum.reverse() |> Enum.map(fn {c, from, to} -> {c, to, from} end)]
        end
    end
  end
  def inside?(n, :nonzero), do: n != 0
  def inside?(n, :even_odd), do: rem(n, 2) != 0
  def inside?(n, {op, rule}) do
    second = Integer.floor_div(n + div(@other, 2), @other)
    op.(inside?(n - second * @other, rule), inside?(second, rule))
  end

  # The winding number left of the point, a very small step below it. Lines through the point do not count.
  # A whole number is over `y / n` when it is over the whole part. So only `left?` needs the exact point.
  defp winding({top, high, rows}, lines, {x, y, n} = point, work) do
    {left, down} = {-Integer.floor_div(-x, n), Integer.floor_div(y, n)}
    row = Map.get(rows, div(down - top, high), [])
    work(work, length(row) * @look)
    count(row, lines, left, down, {x / n, y / n, point}, 0)
  end
  defp count([{left, right, top, bottom, {i, _, _, b, _, _, _, d}} | rest], lines, x, y, point, sum) when left < x do
    way = if d > b, do: 1, else: -1
    cond do
      top > y or bottom <= y -> count(rest, lines, x, y, point, sum)
      right < x or left?(lines[i], y, point, way) -> count(rest, lines, x, y, point, sum + way)
      true -> count(rest, lines, x, y, point, sum)
    end
  end
  defp count(_, _, _, _, _, sum), do: sum
  # A curve with no lines touches no other box. So the point is on this curve.
  defp left?(nil, _, _, _), do: false
  defp left?(ls, down, {u, v, {x, y, n}}, way) do
    {_, _, _, a, b, c, d} = at(ls, 0, tuple_size(ls) - 1, down, way)
    # With at most 25 bits in each number, this is less than 1 wrong. Whole numbers are slow when they need more than 60 bits.
    side = (c - a) * (v - b) - (d - b) * (u - a)
    side = if abs(side) > 1, do: side, else: (c - a) * (y - b * n) - (d - b) * (x - a * n)
    if way > 0, do: side < 0, else: side > 0
  end
  # The line with the height `y`: the first one that ends after it.
  defp at(ls, i, i, _, _), do: elem(ls, i)
  defp at(ls, i, m, y, way) do
    k = div(i + m, 2)
    d = elem(elem(ls, k), 6)
    if (way > 0 and d > y) or (way < 0 and d <= y), do: at(ls, i, k, y, way), else: at(ls, k + 1, m, y, way)
  end

  # Links the runs to closed parts. When all sides are right, as many runs start in a point as end there. So a run without a next one shows an error.
  defp link(runs), do: runs |> Enum.map(&from/1) |> Enum.uniq() |> link(Enum.group_by(runs, &from/1), [])
  defp link([], _, parts), do: parts
  defp link([start | rest] = all, from, parts) do
    case from[start] do
      [] -> link(rest, from, parts)
      [run | more] -> ({part, from} = follow(run, start, %{from | start => more}, []); link(all, from, [part | parts]))
    end
  end
  defp follow(run, start, from, done) do
    done = Enum.reverse(run, done)
    [{{i, _, _, _, _, _, _, _}, _, {_, _, _, _, p}} | _] = done
    if p == start do
      {Enum.reverse(done), from}
    else
      # A run that goes on along the same curve comes first, so the curve stays in one piece.
      case Enum.split_with(from[p] || [], fn [{c, _, _} | _] -> elem(c, 0) == i end) do
        {[], []} -> throw(:hard)
        {same, other} -> ([run | more] = same ++ other; follow(run, start, %{from | p => more}, done))
      end
    end
  end
  defp from([{_, {_, _, _, _, p}, _} | _]), do: p

  # As `link/1`, with no part that goes across itself or another one where edges touch. In a point with more than one way on, the part takes the first run that borders the same piece of the inside.
  defp link_beside(runs, lines) do
    from = Enum.group_by(runs, &from/1)
    next = for run <- runs, into: %{} do
      last = List.last(run)
      {run, case from[to(run)] do
        nil -> throw(:hard)
        [one] -> one
        more -> (back = ray(turned(last), lines); Enum.min_by(more, &turn(ray(hd(&1), lines) - back)))
      end}
    end
    rings(runs, next, [])
  end
  defp rings([], _, parts), do: parts
  defp rings([run | rest], next, parts) do
    case next do
      %{^run => _} -> ({part, next} = ring(run, next, []); rings(rest, next, [Enum.concat(part) | parts]))
      _ -> rings(rest, next, parts)
    end
  end
  # Each run is the next one of one other run, so the way ends where it began.
  defp ring(run, next, done) do
    case Map.pop(next, run) do
      {nil, next} -> if(to(hd(done)) == from(run), do: {Enum.reverse(done), next}, else: throw(:hard))
      {to, next} -> ring(to, next, [run | done])
    end
  end
  defp turned({c, from, to}), do: {c, to, from}
  defp turn(angle), do: if(angle > 0, do: angle, else: angle + 2 * :math.pi())
  defp to(run), do: run |> List.last() |> turned() |> List.wrap() |> from()
  # The angle in which a piece of a run leaves its first point.
  defp ray({{i, _, a, b, _, _, c, d}, {k, part, _, _, _} = from, to}, lines) do
    forward = after?(to, from)
    {_, _, _, a, b, c, d} = case lines do
      %{^i => ls} -> elem(ls, cond do k == -1 -> tuple_size(ls) - 1; forward or part > 0 -> k; true -> k - 1 end)
      _ -> {0, 0, 1, a, b, c, d}
    end
    if forward, do: :math.atan2(d - b, c - a), else: :math.atan2(b - d, a - c)
  end
  # The end of a curve has the number -1.
  defp after?({-1, _, _, _, _}, _), do: true
  defp after?(_, {-1, _, _, _, _}), do: false
  defp after?(a, b), do: not before?(a, b)

  # The curves of one closed part.
  defp part(pieces, grid) do
    [first | rest] = pieces |> Enum.reduce([], &joined/2) |> Enum.reverse()
    pieces = case rest != [] && joined(first, [List.last(rest)]) do
      [one] -> [one | Enum.drop(rest, -1)]
      _ -> [first | rest]
    end
    curves = for {{_, _, a, b, x, y, c, d}, {_, _, _, s, p}, {_, _, _, t, q}} <- pieces, {{u, v}, {g, h}} = {out(p, grid), out(q, grid)}, u != g or v != h do
      if abs(a - 2 * x + c) < 1 and abs(b - 2 * y + d) < 1,
        do: {true, {u, v, (u + g) / 2, (v + h) / 2, g, h}},
        else: {false, {u, v, between(mixed(a, x, c, s, t) / grid, u, g), between(mixed(b, y, d, s, t) / grid, v, h), g, h}}
    end
    # Two straight lines are there and back.
    if length(curves) < 3 and Enum.all?(curves, &elem(&1, 0)), do: [], else: Enum.map(curves, &elem(&1, 1))
  end
  defp joined({c, {_, _, _, s, p}, {_, _, _, t, _} = to}, [{c, {_, _, _, u, _} = from, {_, _, _, v, p}} | rest]) when (t - s) * (v - u) > 0, do: [{c, from, to} | rest]
  defp joined(piece, rest), do: [piece | rest]
  defp out({x, y, n}, grid), do: {round(x / n) / grid, round(y / n) / grid}

  # ---- 5. The own check

  # `old` is a list of `{curves, how much each one counts}`.
  defp same?(old, new, rule, thick, work) do
    {top, bottom} = old |> Enum.flat_map(&elem(&1, 0)) |> Enum.flat_map(fn {_, y, _, _, _, z} -> [y, z] end) |> Enum.min_max()
    step = (bottom - top) / @checks
    # Not at round numbers, because level lines often lie there. A level line can still be so near that the two paths differ only there. So a line counts when a second one near it is wrong too.
    first = top + 0.5137 * step
    step == 0 or (case wrong(old, new, first, step, rule, thick, work) do
      [] -> true
      bad -> bad -- wrong(old, new, first + thick, step, rule, thick, work) == bad
    end)
  end
  # The numbers of the lines where the two paths do not agree.
  defp wrong(old, new, first, step, rule, thick, work) do
    all = [{new, :new} | old]
    work(work, (all |> Enum.map(&length(elem(&1, 0))) |> Enum.sum()) * @scan)
    lines = for {cs, kind} <- all, {_, y, _, _, _, z} = c <- cs, {a, b} = {ceil((min(y, z) - first) / step), ceil((max(y, z) - first) / step)}, work(work, (b - a) * @check) == nil, k <- a..(b - 1)//1, reduce: %{} do
      lines -> Map.update(lines, k, [{kind, c}], &[{kind, c} | &1])
    end
    for {k, line} <- lines, not (line |> Enum.map(fn {kind, c} -> {on_line(c, first + k * step), kind, c} end) |> Enum.sort() |> agree?(0, 0, rule, thick)), do: k
  end
  defp agree?([{{x, t}, kind, {_, y, _, _, _, z} = c} | rest], a, b, rule, thick) do
    way = if z > y, do: 1, else: -1
    {a, b} = if kind == :new, do: {a, b + way}, else: {a + way * kind, b}
    case rest do
      [] -> true
      [{{x1, t1}, _, c1} | _] -> (b == if(inside?(a, rule), do: 1, else: 0) or (x1 - x) * min(steep(c, t), steep(c1, t1)) <= thick) and agree?(rest, a, b, rule, thick)
    end
  end
  # Where a curve that goes one way has the height `y`: `{x, t}`.
  def on_line({x0, y0, x1, y1, x2, y2}, y) do
    {b, c} = {y0 - y1, y0 - y}
    r = :math.sqrt(max(b * b - (b - (y1 - y2)) * c, 0.0))
    under = if y0 > y2, do: b + r, else: b - r
    t = if under == 0, do: 0.0, else: c / under
    {on(x0, x1, x2, t), t}
  end
  # The sine of the angle between a curve and a level line.
  defp steep({x0, y0, x1, y1, x2, y2}, t) do
    {x, y} = {(x1 - x0) * (1 - t) + (x2 - x1) * t, (y1 - y0) * (1 - t) + (y2 - y1) * t}
    if x == 0 and y == 0, do: 1.0, else: abs(y) / :math.sqrt(x * x + y * y)
  end
end
