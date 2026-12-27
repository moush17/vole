defmodule Vole.Font.Glyf do
  @moduledoc false
  # The outlines of a TrueType font: the tables `glyf` and `loca`, and `gvar` when the font is not at the default of its axes.
  # A wrong glyph raises here, and `Vole.Font.curves/2` turns that into the empty box.
  import Bitwise
  alias Vole.Font.Vary

  # A letter can be made of other letters. The format says at most 16 levels. A wrong font can name a letter inside of itself.
  @levels 16
  @parts 1000
  @points 100_000
  # The work for the changes of a glyph at a place of the axes: each change counts its points and axes. A part that a point holds counts all points before it.
  @steps 500_000

  @doc "The contours of a glyph, in the form of `Vole.Font.curves/2`."
  def contours(f, g) do
    {contours, {start, _}, _} = points(f, g, @levels, {@parts, @points, @steps})
    contours = if start == 0, do: contours, else: each(contours, fn {on, x, y} -> {on, x - start, y} end)
    Enum.map(contours, &curve/1)
  end

  @doc "The width of a glyph from `gvar`, for a font that has no other table with the changes of its widths."
  def width(f, g) do
    {_, {start, stop}, _} = points(f, g, @levels, {@parts, @points, @steps})
    max(round(stop - start), 0)
  end

  # `{contours, {start, end} of the width, {parts, points, steps} that are still allowed}`. A contour is a list of `{1 on the curve or 0 beside it, x, y}`.
  defp points(%{glyphs: glyphs, tables: %{"head" => <<_::binary-50, long::16, _::binary>>, "loca" => loca, "glyf" => glyf}} = f, g, levels, left) when g < glyphs do
    {a, b} = if long == 1, do: (<<a::32, b::32>> = binary_part(loca, g * 4, 8); {a, b}), else: (<<a::16, b::16>> = binary_part(loca, g * 2, 4); {a * 2, b * 2})
    <<n::16-signed, least::16-signed, _::48, r::binary>> = if(a >= b, do: <<0::80>>, else: binary_part(glyf, a, b - a))
    # The width starts where the letter says that it does, and not at 0.
    start = least - bearing(f, g, least)
    width = [{0, start, 0}, {0, start + elem(f.advances, g), 0}, {0, 0, 0}, {0, 0, 0}]
    case n do
      -1 ->
        list = list(r, elem(left, 0))
        {moved, left} = moved(f, g, for({_, _, x, y, _} <- list, do: {0, x, y}) ++ width, [], left)
        {ways, width} = Enum.split(moved, length(list))
        parts(f, Enum.zip(list, ways), levels, left, [], width(width))
      0 -> {moved, left} = moved(f, g, width, [], left); {[], width(moved), left}
      _ when n > 0 ->
        <<ends::binary-size(^n)-unit(16), l::16, _::binary-size(l), r::binary>> = r
        glyph(f, g, for(<<e::16 <- ends>>, do: e), r, width, left)
    end
  end
  # How far the letter starts behind the start of its width. The glyphs after the last width have only this number.
  defp bearing(%{wide: wide, tables: %{"hmtx" => b}}, g, none) do
    o = if g < wide, do: g * 4 + 2, else: wide * 4 + (g - wide) * 2
    if o + 2 <= byte_size(b), do: (<<v::16-signed>> = binary_part(b, o, 2); v), else: none
  end
  defp width([{_, start, _}, {_, stop, _} | _]), do: {start, stop}
  # The points at the place of the font's axes.
  defp moved(f, g, points, ends, {parts, count, steps}) do
    case Vary.move(f.gvar, g, points, ends, steps) do
      {nil, steps} -> {points, {parts, count, steps}}
      {ways, steps} -> {Enum.zip_with(points, ways, fn {on, x, y}, {dx, dy} -> {on, x + dx, y + dy} end), {parts, count, steps}}
    end
  end

  defp glyph(f, g, ends, r, width, {parts, points, steps}) do
    count = List.last(ends) + 1
    count > points && raise ArgumentError, "a letter of the font has too many points"
    {flags, r} = flags(r, count, [])
    {xs, r} = coords(flags, r, 2, 16, 0, []); {ys, _} = coords(flags, r, 4, 32, 0, [])
    all = Enum.zip_with([flags, xs, ys], fn [fl, x, y] -> {fl &&& 1, x, y} end)
    {all, left} = moved(f, g, all ++ width, ends, {parts, points - count, steps})
    {contours, {width, _}} = Enum.map_reduce(ends, {all, 0}, fn e, {p, s} when e >= s - 1 -> {c, p} = Enum.split(p, e - s + 1); {c, {p, e + 1}} end)
    {Enum.reject(contours, &(&1 == [])), width(width), left}
  end

  # The parts of a glyph as `{flags, glyph, a, b, scale}`. `a` and `b` are how far the part moves, or (without 2) a point of the letter and the point of the part that comes onto it.
  defp list(_, 0), do: too_many()
  defp list(<<fl::16, g::16, r::binary>>, left) do
    {a, b, r} = case {fl &&& 3, r} do
      {3, <<a::16-signed, b::16-signed, r::binary>>} -> {a, b, r}
      {2, <<a::8-signed, b::8-signed, r::binary>>} -> {a, b, r}
      {1, <<a::16, b::16, r::binary>>} -> {a, b, r}
      {0, <<a, b, r::binary>>} -> {a, b, r}
    end
    {m, r} = cond do
      (fl &&& 8) != 0 -> <<s::16-signed, r::binary>> = r; {{s, 0, 0, s}, r}
      (fl &&& 64) != 0 -> <<x::16-signed, y::16-signed, r::binary>> = r; {{x, 0, 0, y}, r}
      (fl &&& 128) != 0 -> <<xx::16-signed, xy::16-signed, yx::16-signed, yy::16-signed, r::binary>> = r; {{xx, xy, yx, yy}, r}
      true -> {nil, r}
    end
    [{fl, g, a, b, m} | if((fl &&& 32) != 0, do: list(r, left - 1), else: [])]
  end
  defp too_many, do: raise(ArgumentError, "a letter of the font has too many parts, or it is a part of itself")

  # `done` has the contours of the parts before this one, the last part first.
  defp parts(_, [], _, left, done, width), do: {done |> Enum.reverse() |> Enum.concat(), width, left}
  defp parts(_, _, levels, {left, _, steps}, _, _) when levels == 0 or left == 0 or steps < 0, do: too_many()
  defp parts(f, [{{fl, g, a, b, m}, {_, x, y}} | r], levels, {left, points, steps}, done, width) do
    steps = if (fl &&& 2) == 0, do: steps - (@points - points), else: steps
    {contours, own, left} = points(f, g, levels - 1, {left - 1, points, steps})
    contours = each(contours, &scale(&1, m))
    {_, dx, dy} = cond do
      (fl &&& 2) == 0 -> {_, x, y} = at(Enum.reverse(done), a); {_, p, q} = at([contours], b); {0, x - p, y - q}
      # The font says if its scale counts for the way too.
      (fl &&& 0x1800) == 0x800 -> scale({0, x, y}, m)
      true -> {0, x, y}
    end
    # 512 says that the letter has the width of this part.
    parts(f, r, levels, left, [each(contours, fn {on, x, y} -> {on, x + dx, y + dy} end) | done], if((fl &&& 512) != 0, do: own, else: width))
  end
  defp each(contours, fun), do: for(c <- contours, do: Enum.map(c, fun))
  defp at(parts, i), do: parts |> Enum.concat() |> Enum.concat() |> Enum.at(i)
  defp scale(p, nil), do: p
  defp scale({on, x, y}, {xx, xy, yx, yy}), do: {on, (x * xx + y * yx) / 16384, (x * xy + y * yy) / 16384}

  defp flags(r, 0, acc), do: {Enum.reverse(acc), r}
  defp flags(<<b, k, r::binary>>, n, acc) when (b &&& 8) != 0, do: (k = min(k + 1, n); flags(r, n - k, List.duplicate(b, k) ++ acc))
  defp flags(<<b, r::binary>>, n, acc), do: flags(r, n - 1, [b | acc])

  defp coords([], r, _, _, _, acc), do: {Enum.reverse(acc), r}
  defp coords([f | fs], r, short, same, v, acc) do
    {s, m} = {(f &&& short) != 0, (f &&& same) != 0}
    {d, r} = cond do
      s -> <<d, r::binary>> = r; {if(m, do: d, else: -d), r}
      m -> {0, r}
      true -> <<d::16-signed, r::binary>> = r; {d, r}
    end
    coords(fs, r, short, same, v + d, [v + d | acc])
  end

  # Between two points beside the curve, the point in their middle is on it.
  defp curve(pts) do
    full = Enum.zip(pts, tl(pts) ++ [hd(pts)]) |> Enum.flat_map(fn
      {{0, x, y} = p, {0, a, b}} -> [p, {1, (x + a) / 2, (y + b) / 2}]
      {p, _} -> [p]
    end)
    {a, [{1, x, y} = start | _] = b} = Enum.split_while(full, &(elem(&1, 0) == 0))
    {{x, y}, lines(b ++ a ++ [start])}
  end
  defp lines([_, {0, cx, cy}, {1, x, y} = p | r]), do: [{:quad, {cx, cy}, {x, y}} | lines([p | r])]
  defp lines([_, {1, x, y} = p | r]), do: [{:line, {x, y}} | lines([p | r])]
  defp lines([_]), do: []
end
