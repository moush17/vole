defmodule Vole.Font.Subset do
  @moduledoc false
  # A new TrueType font with some glyphs of another font, for a file that has its letters as text.
  #
  # No table is copied. Each glyph is written again from its path, with no part of another glyph and with curves of one control point. So a font with `CFF ` or `CFF2` outlines and one that varies need no way of their own,
  # and nothing that a wrong font has in its other tables goes into the file. The glyphs keep their numbers.
  # The tables are those that ISO 32000-1, 9.9 asks for: there is no `cmap`, because the file says which glyph it wants.
  import Bitwise

  # A cubic curve is at most this part of the size away from the curves in its place, and becomes at most so many of them.
  @near 0.0005
  @parts 16
  # Some programs count the points of a glyph with 15 bits.
  @points 32_767

  @doc "The units in the size of the new font."
  def upm(font), do: if(font.upm in 1000..4096, do: font.upm, else: 2048)

  @doc """
  A glyph as the bytes of `glyf` and its box `{left, top, right, bottom}`, or `{"", nil}` when it has nothing to see. `steps` are those of its path, with y down and `size` as the size of the text.
  `:large` when the numbers of the format cannot hold it.
  """
  def glyph(steps, size, upm) do
    k = upm / size
    contours = steps |> contours(k, upm * @near) |> Enum.reject(&match?([_], &1))
    points = Enum.concat(contours)
    {xs, ys} = {Enum.map(points, &elem(&1, 1)), Enum.map(points, &elem(&1, 2))}
    {dx, dy} = {steps(xs), steps(ys)}
    cond do
      points == [] -> {"", nil}
      length(points) > @points or Enum.any?([xs, ys, dx, dy], fn list -> with({a, b} <- Enum.min_max(list), do: a < -32_768 or b > 32_767) end) -> :large
      true ->
        {{l, r}, {b, t}} = {Enum.min_max(xs), Enum.min_max(ys)}
        ends = contours |> Enum.scan(-1, &(length(&1) + &2)) |> Enum.map(&<<&1::16>>)
        flags = Enum.zip_with([points, dx, dy], fn [{on, _, _}, x, y] -> on ||| flag(x, 2, 16) ||| flag(y, 4, 32) end)
        bytes = IO.iodata_to_binary([<<length(contours)::16, l::16, b::16, r::16, t::16>>, ends, <<0::16>>, flags, Enum.map(dx, &step/1), Enum.map(dy, &step/1)])
        {bytes <> <<0::size(rem(-byte_size(bytes), 4) + 4 &&& 3)-unit(8)>>, {l / k, -t / k, r / k, -b / k}}
    end
  end
  # From each point to the next one, the first from 0.
  defp steps(list), do: Enum.zip_with(list, [0 | list], &(&1 - &2))
  # One byte with its sign in the flag, no byte for no step, or two bytes.
  defp flag(0, _, same), do: same
  defp flag(v, short, same) when abs(v) < 256, do: if(v > 0, do: short ||| same, else: short)
  defp flag(_, _, _), do: 0
  defp step(0), do: ""
  defp step(v) when abs(v) < 256, do: <<abs(v)>>
  defp step(v), do: <<v::16>>

  # Lists of `{1 on the curve or 0 beside it, x, y}` with y up.
  defp contours([], _, _), do: []
  defp contours([{:from, p} | rest], k, near) do
    {steps, rest} = Enum.split_while(rest, &(elem(&1, 0) != :from))
    at = fn {x, y} -> {x * k, -y * k} end
    first = at.(p)
    {points, _} = Enum.flat_map_reduce(steps, first, fn
      {:close, true}, p -> {[], p}
      {:line, q}, _ -> with(q <- at.(q), do: {[{1, q}], q})
      {:curve, {c, q}}, _ -> with({c, q} <- {at.(c), at.(q)}, do: {[{0, c}, {1, q}], q})
      {:curve, {c, d, q}}, p -> with({c, d, q} <- {at.(c), at.(d), at.(q)}, do: {parts(p, c, d, q, near), q})
    end)
    [[{1, first} | points] |> free() |> closed() |> Enum.map(fn {on, {x, y}} -> {on, round(x), round(y)} end) | contours(rest, k, near)]
  end
  # Between two control points, the format knows the point in the middle.
  defp free([{0, {a, b}} = c, {1, {x, y}}, {0, {u, v}} = d | rest]) when abs(a + u - 2 * x) < 0.01 and abs(b + v - 2 * y) < 0.01, do: [c | free([d | rest])]
  defp free([point | rest]), do: [point | free(rest)]
  defp free([]), do: []
  # The last point goes to the first one by itself.
  defp closed([first | _] = points), do: if(length(points) > 1 and List.last(points) == first, do: Enum.drop(points, -1), else: points)

  # A cubic curve as `n` ones with one control point. Such a curve is `0.0481 * |q - 3d + 3c - p| / n^3` away.
  defp parts({px, py} = p, {cx, cy}, {dx, dy}, {qx, qy} = q, near) do
    {ax, ay} = {qx - 3 * dx + 3 * cx - px, qy - 3 * dy + 3 * cy - py}
    n = (0.0481 * :math.sqrt(ax * ax + ay * ay) / near) |> :math.pow(1 / 3) |> ceil() |> max(1) |> min(@parts)
    {bx, by} = {3 * (dx - 2 * cx + px), 3 * (dy - 2 * cy + py)}
    {ex, ey} = {3 * (cx - px), 3 * (cy - py)}
    on = fn t -> {((ax * t + bx) * t + ex) * t + px, ((ay * t + by) * t + ey) * t + py} end
    way = fn t -> {(3 * ax * t + 2 * bx) * t + ex, (3 * ay * t + 2 * by) * t + ey} end
    # The control point of a part is the mean of the two that its ends pull to.
    Enum.flat_map(1..n, fn i ->
      {s, t} = {(i - 1) / n, i / n}
      {{x, y}, {u, v}} = {if(i == 1, do: p, else: on.(s)), if(i == n, do: q, else: on.(t))}
      {{gx, gy}, {hx, hy}} = {way.(s), way.(t)}
      [{0, {(x + u) / 2 + (gx - hx) / (4 * n), (y + v) / 2 + (gy - hy) / (4 * n)}}, {1, {u, v}}]
    end)
  end

  @doc "The bytes of the new font. `glyphs` is a map from a glyph to its bytes. The others up to the largest one are empty."
  def write(font, glyphs), do: font |> tables(glyphs) |> file()

  @doc "The same as a map from a tag to bytes."
  def tables(font, glyphs) do
    upm = upm(font)
    last = glyphs |> Map.keys() |> Enum.max(fn -> 0 end)
    all = for g <- 0..last, do: Map.get(glyphs, g, "")
    boxes = for <<_::16, l::16-signed, b::16-signed, r::16-signed, t::16-signed, _::binary>> <- all, do: {l, b, r, t}
    [l, b, r, t] = for {i, pick} <- [{0, &Enum.min/2}, {1, &Enum.min/2}, {2, &Enum.max/2}, {3, &Enum.max/2}], do: boxes |> Enum.map(&elem(&1, i)) |> pick.(fn -> 0 end)
    wide = for {bytes, g} <- Enum.with_index(all), do: {if(is_map_key(glyphs, g), do: min(round(Vole.Font.advance(font, g) * upm), 65_535), else: 0), with(<<_::16, l::16-signed, _::binary>> <- bytes, do: l, else: (_ -> 0))}
    {up, down, _} = font.heights
    [up, down] = for v <- [up, -down], do: (v * upm / font.upm) |> round() |> max(-32_768) |> min(32_767)
    glyf = IO.iodata_to_binary(all)
    {points, parts} = {all |> Enum.map(&points/1) |> Enum.max(), all |> Enum.map(fn <<n::16, _::binary>> -> n; "" -> 0 end) |> Enum.max()}
    %{"glyf" => if(glyf == "", do: <<0::32>>, else: glyf),
      # The left end of a glyph is that of its box, so no program moves it.
      "head" => <<1::16, 0::16, 1::16, 0::16, 0::32, 0x5F0F3CF5::32, 1::16, upm::16, 0::128, l::16, b::16, r::16, t::16, 0::16, 8::16, 2::16, 1::16, 0::16>>,
      "hhea" => <<1::16, 0::16, up::16, down::16, 0::16, wide |> Enum.map(&elem(&1, 0)) |> Enum.max()::16, l::16, 0::16, r::16, 1::16, 0::16, 0::16, 0::64, 0::16, last + 1::16>>,
      "hmtx" => for({w, l} <- wide, into: <<>>, do: <<w::16, l::16>>),
      "loca" => for(at <- Enum.scan([0 | all], fn bytes, at -> at + byte_size(bytes) end), into: <<>>, do: <<at::32>>),
      "maxp" => <<1::16, 0::16, last + 1::16, points::16, parts::16, 0::32, 1::16, 0::128>>}
  end
  defp points(""), do: 0
  defp points(<<n::16, _::64, r::binary>>), do: with(<<last::16>> <- binary_part(r, (n - 1) * 2, 2), do: last + 1)

  @doc "A font file with these tables."
  def file(tables) do
    n = map_size(tables)
    power = n |> :math.log2() |> floor()
    {list, {bodies, _}} = tables |> Enum.sort() |> Enum.map_reduce({[], 12 + 16 * n}, fn {tag, bytes}, {bodies, at} ->
      full = bytes <> <<0::size(rem(-byte_size(bytes), 4) + 4 &&& 3)-unit(8)>>
      {<<tag::binary, sum(full)::32, at::32, byte_size(bytes)::32>>, {[bodies, full], at + byte_size(full)}}
    end)
    bytes = IO.iodata_to_binary([<<1::16, 0::16, n::16, 16 <<< power::16, power::16, (n <<< 4) - (16 <<< power)::16>>, list, bodies])
    # The sum of the whole file goes into `head`, which has 0 there until then.
    [at] = for <<"head", _::32, at::32, _::32>> <- list, do: at
    <<before::binary-size(^at), start::binary-8, _::32, rest::binary>> = bytes
    <<before::binary, start::binary, 0xB1B0AFBA - sum(bytes)::32, rest::binary>>
  end
  defp sum(bytes), do: for(<<v::32 <- bytes>>, reduce: 0, do: (n -> n + v &&& 0xFFFFFFFF))
end
