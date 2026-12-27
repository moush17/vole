defmodule Vole.Path.Stroke do
  @moduledoc false
  # The outline of a line with a width, as the steps of a path for the rule `:nonzero`.
  #
  # 1. Each part of the path becomes straight lines, by equal steps on each curve. A joint inside of a curve is always round.
  # 2. The dashes cut these straight lines. So a dash is never cut on a curve.
  # 3. An open part gives one ring: its left side, the end cap, its right side on the way back, and the start cap. A closed part gives a ring for each side.
  #
  # The rings are the sum of a rectangle for each line, the outer side of each join and the caps, all with the same direction. So nothing can become a hole, and `Vole.Path` makes the overlaps clean.
  #
  # A line is `{from, to, direction, length, join at its start, {direction of the curve at from, in the middle, at to}}`. The directions have the length 1, and they stay when a dash cuts the line into a point.
  # The ends and the corners take the direction of the curve: a wide line shows the small turn between the curve and its last straight line.
  # Where the curve is tighter than half of the width, the inner side takes the directions of the curve too (`half`). The inner corners of the rectangles would reach past the end of a short dash there.
  alias Vole.Path

  @dashes 65_536

  @doc "The steps of the outline. `near` is how far a line can be from its curve. With `lines`, no ring is longer than so many lines: a longer part is cut across, and the sum of the rings stays the same."
  def new(steps, stroke, near, lines \\ nil)
  def new(steps, {width, opts}, near, most) when is_list(opts) do
    o = opts |> Vole.Options.check!([:start_cap, :end_cap, join: :miter, miter: 4, cap: :butt, dash: [], offset: 0]) |> Map.new()
    [_, start_cap, end_cap] = for key <- [:cap, :start_cap, :end_cap], do: one_of(Map.get(o, key, o.cap), key, [:butt, :round, :square])
    one_of(o.join, :join, [:miter, :round, :bevel])
    Path.number(o.miter)
    o.miter >= 1 || raise ArgumentError, "miter: is 1 or more, and not #{inspect(o.miter)}"
    Path.number(width) == width || raise ArgumentError, "the width of a stroke is not under 0"
    dash = dash(o.dash, o.offset)
    {parts, _} = steps |> lines(o.join, near) |> Enum.flat_map_reduce(0, &cut(&1, dash, &2))
    for part <- parts, {part, caps} <- across(part, most, {start_cap, end_cap}), step <- outline(part, width / 2, o.miter, caps), do: step
  end
  def new(_, other, _, _), do: raise(ArgumentError, "a stroke is {width, options}, and not #{inspect(other)}")
  defp one_of(v, key, all), do: if(v in all, do: v, else: raise(ArgumentError, "#{key}: is one of #{inspect(all)}, and not #{inspect(v)}"))

  # ---- 1. The lines of each part: `{lines, closed?}`

  # A part is its points from the last to the first, each with its join, and the directions of the curve at both ends of the line that comes to it. A straight line has nil there.
  # A joint inside of a curve is `:bend`. A part is nil after `close: true`, when no step came yet.
  defp lines(steps, join, near) do
    # An arc starts with a straight line, and their joint is a corner.
    steps = Enum.flat_map(steps, fn {:arc, {{x, y}, radius, a, _}} = arc -> [{:line, {x + radius * :math.cos(a), y + radius * :math.sin(a)}}, arc]; step -> [step] end)
    {parts, part, _} = Enum.reduce(steps, {[], nil, {nil, nil, 0}}, fn step, {parts, part, {at, start, n}} ->
      # Half of the distance is for the curves of `Vole.Path`, and half for the lines here.
      {_, curves, to, start, _} = Path.step(step, {[], [], at, start, n}, near / 2)
      case step do
        {:from, p} -> {[{part, false} | parts], [{p, join, nil}], {to, start, n}}
        {:close, true} -> {[{part, true} | parts], nil, {to, start, n}}
        _ -> {part, n} = curves |> Enum.reverse() |> Enum.reduce({part || [{at, join, nil}], n}, &flat(&1, &2, near)); {parts, corner(part, join), {to, start, n}}
      end
    end)
    for {part, closed} when part != nil <- Enum.reverse([{part, false} | parts]), do: part |> Enum.reverse() |> join_up(closed, near)
  end
  defp flat({x0, y0, x1, y1, x2, y2}, {part, n}, near) do
    # With `count` equal steps, a line is a quarter of the second difference away, divided by the second power of `count`.
    count = max(ceil(:math.sqrt(size(x0 - 2 * x1 + x2, y0 - 2 * y1 + y2) / 2 / near)), 1)
    n = Path.more(n, count)
    at = fn t, a, b, c -> (1 - t) * (1 - t) * a + 2 * t * (1 - t) * b + t * t * c end
    along = fn t -> {(1 - t) * (x1 - x0) + t * (x2 - x1), (1 - t) * (y1 - y0) + t * (y2 - y1)} end
    {Enum.reduce(1..count, part, fn i, part ->
      p = if i == count, do: {x2, y2}, else: {at.(i / count, x0, x1, x2), at.(i / count, y0, y1, y2)}
      add(part, p, {along.((i - 1) / count), along.(i / count)}, near)
    end), n}
  end
  # Points on the same place are one point, because a line between them has no direction.
  defp add([{p, _, _} | _] = part, q, bend, near), do: if(same?(p, q, near), do: part, else: [{q, :bend, bend} | part])
  defp corner([{p, _, bend} | part], join), do: [{p, join, bend} | part]
  defp same?({x, y}, {a, b}, near), do: abs(a - x) < near / 64 and abs(b - y) < near / 64
  defp size(x, y), do: :math.sqrt(x * x + y * y)

  # A part with one point is a line of the length 0 to the right. So its caps make a dot.
  defp join_up([{p, join, _}], _, _), do: {[{p, p, {1.0, 0.0}, 0.0, join, straight({1.0, 0.0})}], false}
  defp join_up([{p, _, _} = first | rest] = points, closed, near) do
    ends = if closed and not same?(p, elem(List.last(rest), 0), near), do: rest ++ [first], else: rest
    {Enum.zip_with(points, ends, fn {{x, y} = p, join, _}, {{a, b} = q, _, bend} ->
      l = size(a - x, b - y)
      d = {(a - x) / l, (b - y) / l}
      {p, q, d, l, join, bend(bend, d)}
    end), closed}
  end
  defp straight(d), do: {d, d, d}
  defp bend(nil, d), do: straight(d)
  defp bend({s, e}, d), do: {unit(s, d), d, unit(e, d)}
  # The direction with the length 1, or `d` when it has none or goes back.
  defp unit({x, y}, {u, v} = d), do: if(x * u + y * v > 0, do: (l = size(x, y); {x / l, y / l}), else: d)
  # The sine of the turn from `d` to `e`. Over 0 is a turn to the right.
  defp turn({u, v}, {s, t}), do: u * t - v * s

  # ---- 2. The dashes

  # The lengths, and where the first dash starts: `{number, what is left of it}`. The even numbers are dashes, and the odd ones are gaps.
  defp dash([], offset), do: (Path.number(offset); nil)
  defp dash(list, offset) when is_list(list) do
    length(Vole.Options.proper!(list, "dash: is a list of numbers")) <= 16 || raise ArgumentError, "dash: has at most 16 numbers"
    Enum.each(list, &(Path.number(&1) == &1 || raise ArgumentError, "a number of dash: is not under 0, and not #{inspect(&1)}"))
    Path.number(offset)
    list = if rem(length(list), 2) == 0, do: list, else: list ++ list
    sum = Enum.sum(list)
    sum > 0 || raise ArgumentError, "the sum of dash: is over 0"
    left = :math.fmod(offset, sum)
    {List.to_tuple(list), skip(List.to_tuple(list), 0, if(left < 0, do: left + sum, else: left))}
  end
  defp dash(other, _), do: raise(ArgumentError, "dash: is a list of numbers, and not #{inspect(other)}")
  defp skip(dash, i, left) when left > 0 and left >= elem(dash, i), do: skip(dash, next(dash, i), left - elem(dash, i))
  defp skip(dash, i, left), do: {i, elem(dash, i) - left}
  defp next(dash, i), do: rem(i + 1, tuple_size(dash))

  # Cuts one part into its dashes. `n` is the number of dashes of all parts so far.
  defp cut(part, nil, n), do: {[part], n}
  defp cut({lines, closed}, {dash, {i, _} = from}, n) do
    {last, dashes, n} = walk(lines, from, [], [], dash, n)
    parts = cond do
      last == [] -> dashes
      # The dash at the end of a closed part goes on into the one at its start. One dash can also be the whole part.
      closed and rem(i, 2) == 0 and dashes == [] -> [{lines, true}]
      closed and rem(i, 2) == 0 -> {others, [first]} = Enum.split(dashes, -1); others ++ [first ++ last]
      true -> [last | dashes]
    end
    {Enum.map(parts, fn {_, _} = whole -> whole; lines -> {Enum.reverse(lines), false} end), n}
  end

  # `now` has the lines of this dash from the last to the first. When a dash ends where a line ends, the next one starts on the next line.
  defp walk([], _, now, done, _, n), do: {now, done, n}
  defp walk([{_, _, _, l, _, _} = line | rest], {i, left}, now, done, dash, n) when left >= l, do: walk(rest, {i, left - l}, if(rem(i, 2) == 0, do: [line | now], else: []), done, dash, n)
  defp walk([{{x, y} = a, b, {u, v} = d, l, join, {{s, t} = from, _, {e, f} = to}} | rest], {i, left}, now, done, dash, n) do
    n < @dashes || raise ArgumentError, "a stroke has at most #{@dashes} dashes, and this one has more"
    middle = {x + u * left, y + v * left}
    there = unit({s + (e - s) * left / l, t + (f - t) * left / l}, d)
    now = if left == 0 and now != [], do: now, else: [{a, middle, d, left, join, turned(from, there, d)} | now]
    {done, n} = if rem(i, 2) == 0, do: {[now | done], n + 1}, else: {done, n}
    i = next(dash, i)
    walk([{middle, b, d, l - left, join, turned(there, to, d)} | rest], {i, elem(dash, i)}, [], done, dash, n)
  end
  defp turned({s, t} = from, {e, f} = to, d), do: {from, unit({s + e, t + f}, d), to}

  # ---- 3. The outline

  # A joint needs at most half of each line at it, so a cut in the middle of a line changes nothing. Both sides of the cut have the direction of the middle, and the length stays for the joints.
  defp across({lines, closed} = part, most, {start_cap, end_cap} = caps) do
    if most == nil or Enum.drop(lines, most) == [] do
      [{part, caps}]
    else
      {lines, start_cap, end_cap} = if(closed, do: (with({a, b} <- halves(hd(lines)), do: {[b] ++ tl(lines) ++ [a], :butt, :butt})), else: {lines, start_cap, end_cap})
      pieces(lines, most, start_cap, end_cap)
    end
  end
  defp pieces(lines, most, start_cap, end_cap) do
    case Enum.split(lines, most) do
      {_, []} -> [{{lines, false}, {start_cap, end_cap}}]
      {now, rest} -> with({a, b} <- halves(List.last(now)), do: [{{List.replace_at(now, -1, a), false}, {start_cap, :butt}} | pieces([b | rest], most, :butt, end_cap)])
    end
  end
  defp halves({{x, y} = a, {u, v} = b, d, l, join, {from, c, to}}), do: with(m <- {(x + u) / 2, (y + v) / 2}, do: {{a, m, d, l, join, {from, c, c}}, {m, b, d, l, join, {c, c, to}}})

  defp outline({[first | rest] = lines, closed}, r, miter, {start_cap, end_cap}) do
    joints = Enum.zip(lines, if(closed, do: rest ++ [first], else: rest))
    left = Enum.flat_map(joints, fn {a, b} -> side(a, b, elem(b, 4), r, miter) end)
    right = joints |> Enum.reverse() |> Enum.flat_map(fn {a, b} -> side(turned(b), turned(a), elem(b, 4), r, miter) end)
    if closed do
      Enum.flat_map([left, right], fn [{:line, p} | rest] -> [{:from, p} | rest] end)
    else
      # Each side goes from the end of a line to its middle and back.
      {last, {a, _, _, _, _, {d, _, _}}} = {List.last(lines), first}
      {_, b, _, _, _, {_, _, e}} = last
      [{:from, beside(a, d, r)}] ++ from(first, r) ++ left ++ to(last, r) ++ [{:line, beside(b, e, r)}] ++ cap(end_cap, b, e, r) ++
        from(turned(last), r) ++ right ++ to(turned(first), r) ++ [{:line, beside(a, back(d), r)}] ++ cap(start_cap, a, back(d), r)
    end
  end
  # The same line for one who walks it back.
  defp turned({a, b, d, l, join, {s, c, e}}), do: {b, a, back(d), l, join, {back(e), back(c), back(s)}}

  # The left side of a joint, between the lines that come to it and go from it. A side starts with a line.
  defp side({_, {x, y} = b, d, l, _, {_, _, to}} = now, {_, _, e, m, _, {from, _, _}} = next, join, r, miter) do
    {into, out} = {to(now, r), from(next, r)}
    {{u, v} = d, {s, t} = e, join} = if(join == :bend, do: {d, e, :round}, else: {to, from, join})
    # The sine and the cosine of the turn. In a turn to the right, the left side is the outer one. A line that goes back has two outer sides.
    {turn, along} = {turn(d, e), u * s + v * t}
    outer = turn > 0 or (turn == 0 and along < 0)
    cond do
      # Both sides of the turn meet in one point. On the inner side the two lines must be long enough for it.
      into == [] and out == [] and if(outer, do: join == :miter and 2 <= miter * miter * (1 + along), else: -turn * r <= min(l, m) / 2 * (1 + along)) -> [line: {x + (v + t) * r / (1 + along), y - (u + s) * r / (1 + along)}]
      not outer -> into ++ [line: beside(b, to, r), line: b, line: beside(b, from, r)] ++ out
      join == :round -> into ++ [line: beside(b, d, r), arc: {b, r, :math.atan2(-u, v), :math.atan2(-u, v) + :math.atan2(abs(turn), along)}] ++ out
      true -> into ++ [line: beside(b, d, r), line: beside(b, e, r)] ++ out
    end
  end

  # What the left side of a line needs between its end and its middle, when the lines across it at both places meet closer than `r`: behind that point the side runs back.
  # The two triangles there are drawn one after the other with the same direction, so they make no hole.
  defp from({a, _, d, l, _, {s, c, _}}, r), do: half(a, s, d, l / 2, c, r)
  defp to({_, b, d, l, _, {_, c, e}}, r), do: b |> half(e, d, -l / 2, c, r) |> Enum.reverse()
  defp half({x, y} = p, {s, t} = n, {u, v}, l, {g, h} = c, r) do
    {room, reach} = {l * (u * g + v * h), r * (t * g - s * h)}
    if room * reach > 0 and abs(reach) > abs(room) do
      {meet, middle} = {{:line, beside(p, n, r * room / reach)}, {:line, beside({x + u * l, y + v * l}, c, r)}}
      [meet, middle, {:line, beside(p, n, r)}, meet, middle]
    else
      []
    end
  end

  # From the left side of `p` around its end to the right side.
  defp cap(:butt, p, d, r), do: [line: beside(p, back(d), r)]
  defp cap(:square, {x, y}, {u, v} = d, r), do: [line: beside({x + u * r, y + v * r}, d, r), line: beside({x + u * r, y + v * r}, back(d), r)]
  defp cap(:round, p, {u, v}, r), do: [arc: {p, r, :math.atan2(-u, v), :math.atan2(-u, v) + :math.pi()}]

  # The point `r` to the left of `p`, for one who looks along the direction.
  defp beside({x, y}, {u, v}, r), do: {x + v * r, y - u * r}
  defp back({u, v}), do: {-u, -v}
end
