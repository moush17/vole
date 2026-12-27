defmodule Vole.Path.Measure do
  @moduledoc false
  # Lengths along a path. A piece is `{length, shape}`, and a shape is `{:line, p, q}`, `{:curve, p, c, q}`, `{:curve, p, c, d, q}` or `{:arc, center, radius, a, b}`. A part is `{pieces, closed?}`.

  # The numbers of Gauss for 5 places, from 0 to 1.
  @gauss [{0.5, 0.28444444444444444}, {0.23076534494715845, 0.23931433524968324}, {0.7692346550528415, 0.23931433524968324}, {0.04691007703066800, 0.11846344252809454}, {0.9530899229693320, 0.11846344252809454}]

  @doc "The parts of a path, each with its pieces that have a length."
  def parts(steps) do
    {parts, part, _, _} = Enum.reduce(steps, {[], [], nil, nil}, &step/2)
    Enum.reverse([{Enum.reverse(part), false} | parts])
  end
  defp step({:from, p}, {parts, part, _, _}), do: {[{Enum.reverse(part), false} | parts], [], p, p}
  defp step(step, {_, _, nil, _}), do: raise(ArgumentError, "the first step of a path is from:, and not #{inspect(step)}")
  defp step({:close, true}, {parts, part, at, start}), do: {[{Enum.reverse(add(part, {:line, at, start})), true} | parts], [], start, start}
  defp step({:line, p}, {parts, part, at, start}), do: {parts, add(part, {:line, at, p}), p, start}
  defp step({:curve, {c, p}}, {parts, part, at, start}), do: {parts, add(part, {:curve, at, c, p}), p, start}
  defp step({:curve, {c, d, p}}, {parts, part, at, start}), do: {parts, add(part, {:curve, at, c, d, p}), p, start}
  defp step({:arc, {center, radius, a, b}}, {parts, part, at, start}) do
    arc = {:arc, center, radius, a, b}
    {parts, part |> add({:line, at, elem(place(arc, 0.0), 0)}) |> add(arc), elem(place(arc, 1.0), 0), start}
  end
  # A circle ends a rounding away from its start. That is no line.
  defp add(part, {:line, {x, y} = p, q} = line), do: (n = far(p, q); if(n > 1.0e-12 * (1 + abs(x) + abs(y)), do: [{n, line} | part], else: part))
  defp add(part, shape), do: (n = long(shape); if(n > 0, do: [{n, shape} | part], else: part))

  def sum(parts), do: for({pieces, _} <- parts, {n, _} <- pieces, reduce: 0.0, do: (sum -> sum + n))

  @doc "The point and the direction at this distance from the start."
  def at(parts, distance) do
    case Enum.flat_map(parts, &elem(&1, 0)) do
      [] -> nil
      pieces -> find(pieces, distance)
    end
  end
  defp find([{n, shape} | rest], distance) when distance <= n or rest == [], do: place(shape, share(shape, n, distance))
  defp find([{n, _} | rest], distance), do: find(rest, distance - n)

  @doc "The steps from one distance to another one."
  def cut(parts, from, to) do
    {steps, _} = Enum.flat_map_reduce(parts, 0.0, fn {pieces, closed}, start ->
      {kept, stop} = Enum.flat_map_reduce(pieces, start, fn {n, shape}, at ->
        {s, t} = {max(from - at, 0.0), min(to - at, n)}
        {if(s < t, do: [between(shape, share(shape, n, s), share(shape, n, t))], else: []), at + n}
      end)
      {case kept do
        [] -> []
        _ when closed and from <= start and to >= stop -> [{:from, first(kept)} | kept |> shut(first(kept)) |> Enum.map(&to_step/1)] ++ [close: true]
        _ -> [{:from, first(kept)} | Enum.map(kept, &to_step/1)]
      end, stop}
    end)
    steps
  end
  # `close: true` draws the last line.
  defp shut(kept, start), do: if(match?({:line, _, ^start}, List.last(kept)), do: Enum.drop(kept, -1), else: kept)
  defp first([shape | _]), do: elem(place(shape, 0.0), 0)
  defp to_step({:line, _, q}), do: {:line, q}
  defp to_step({:curve, _, c, q}), do: {:curve, {c, q}}
  defp to_step({:curve, _, c, d, q}), do: {:curve, {c, d, q}}
  defp to_step({:arc, center, radius, a, b}), do: {:arc, {center, radius, a, b}}

  # ---- One shape

  defp long({:line, p, q}), do: far(p, q)
  defp long({:arc, _, radius, a, b}), do: radius * abs(b - a)
  defp long(curve), do: long(curve, 0.0, 1.0)
  # From `s` to `t`. The sum of Gauss for the whole and for both halves say how good it is. A cusp needs many halves on one side only.
  # A piece under 1.0e-30 is good as it is: the squares of numbers under about 1.0e-150 have few digits in a float, so their halves never fit together.
  defp long(curve, s, t), do: halves(curve, s, t, gauss(curve, s, t), 24)
  defp halves(curve, s, t, whole, deep) do
    m = (s + t) / 2
    {a, b} = {gauss(curve, s, m), gauss(curve, m, t)}
    if abs(a + b - whole) <= 1.0e-9 * (a + b) or a + b < 1.0e-30 or deep == 0, do: a + b, else: halves(curve, s, m, a, deep - 1) + halves(curve, m, t, b, deep - 1)
  end
  defp gauss(curve, s, t), do: gauss(@gauss, curve, s, t - s, 0.0)
  defp gauss([{x, w} | rest], curve, s, long, sum), do: ({u, v} = speed(curve, s + long * x); gauss(rest, curve, s, long, sum + w * :math.sqrt(u * u + v * v)))
  defp gauss([], _, _, long, sum), do: long * sum

  # Which part of the numbers from 0 to 1 is at this distance.
  defp share(_, n, distance) when distance >= n, do: 1.0
  defp share(_, _, distance) when distance <= 0, do: 0.0
  defp share(shape, n, distance) when elem(shape, 0) != :curve, do: distance / n
  defp share(curve, n, distance), do: search(curve, distance, n, {0.0, 0.0}, 1.0, distance / n, 60)
  # `from` is a place before the answer with its distance, and `to` one after it. A step of Newton that leaves this room becomes a half of it.
  defp search(curve, distance, n, {s, before} = from, to, t, left) do
    here = before + long(curve, s, t)
    if left == 0 or abs(here - distance) <= 1.0e-9 * n do
      t
    else
      {u, v} = speed(curve, t)
      {{s, _} = from, to} = if here < distance, do: {{t, here}, to}, else: {from, t}
      next = t + (distance - here) / max(:math.sqrt(u * u + v * v), 1.0e-12 * n)
      if to - s < 1.0e-15, do: t, else: search(curve, distance, n, from, to, if(next > s and next < to, do: next, else: (s + to) / 2), left - 1)
    end
  end

  defp place({:line, {x, y}, {a, b}} = line, t), do: (n = long(line); {on([{x, y}, {a, b}], t), if(n > 0, do: {(a - x) / n, (b - y) / n}, else: {1.0, 0.0})})
  defp place({:arc, {x, y}, radius, a, b}, t) do
    {c, s} = {:math.cos(a + (b - a) * t), :math.sin(a + (b - a) * t)}
    {{x + radius * c, y + radius * s}, if(b < a, do: {s, -c}, else: {-s, c})}
  end
  defp place(curve, t) do
    points = curve |> Tuple.to_list() |> tl()
    p = on(points, t)
    {u, v} = speed(curve, t)
    n = :math.sqrt(u * u + v * v)
    # Where the curve stands still, the direction is the one from a place a little before it, or to one a little after the start.
    {p, if(n > 1.0e-6 * long(curve), do: {u / n, v / n}, else: (e = 1.0e-4; if(t < e, do: toward(p, on(points, t + e)), else: toward(on(points, t - e), p))))}
  end
  defp toward({x, y} = p, {a, b} = q), do: (n = far(p, q); if(n > 0, do: {(a - x) / n, (b - y) / n}, else: {1.0, 0.0}))
  defp far({x, y}, {a, b}), do: :math.sqrt((a - x) * (a - x) + (b - y) * (b - y))

  # The point of a curve with any number of points, and exactly its ends.
  defp on([p], _), do: p
  defp on([p | _], t) when t == 0, do: p
  defp on(points, t) when t == 1, do: List.last(points)
  defp on(points, t), do: points |> Enum.zip_with(tl(points), &mix(&1, &2, t)) |> on(t)
  defp mix({x, y}, {a, b}, t), do: {x + (a - x) * t, y + (b - y) * t}
  defp speed({:curve, {x0, y0}, {x1, y1}, {x2, y2}}, t), do: {2 * ((1 - t) * (x1 - x0) + t * (x2 - x1)), 2 * ((1 - t) * (y1 - y0) + t * (y2 - y1))}
  defp speed({:curve, {x0, y0}, {x1, y1}, {x2, y2}, {x3, y3}}, t) do
    {a, b, c} = {3 * (1 - t) * (1 - t), 6 * t * (1 - t), 3 * t * t}
    {a * (x1 - x0) + b * (x2 - x1) + c * (x3 - x2), a * (y1 - y0) + b * (y2 - y1) + c * (y3 - y2)}
  end

  # The piece of a shape from `s` to `t`, in the same form.
  defp between(shape, s, t) when s == 0 and t == 1, do: shape
  defp between({:line, p, q}, s, t), do: {:line, on([p, q], s), on([p, q], t)}
  defp between({:arc, center, radius, a, b}, s, t), do: {:arc, center, radius, a + (b - a) * s, a + (b - a) * t}
  defp between({:curve, p, c, q}, s, t), do: {:curve, on([p, c, q], s), c |> then(&mix(mix(p, &1, s), mix(&1, q, s), t)), on([p, c, q], t)}
  defp between({:curve, p, c, d, q}, s, t) do
    # Each point of the piece takes `s` or `t` one time for each of the three steps.
    at = fn a, b, e -> {x, y, z} = {mix(p, c, a), mix(c, d, a), mix(d, q, a)}; mix(mix(x, y, b), mix(y, z, b), e) end
    {:curve, on([p, c, d, q], s), at.(s, s, t), at.(s, t, t), on([p, c, d, q], t)}
  end
end
