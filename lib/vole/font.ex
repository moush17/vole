defmodule Vole.Font do
  @moduledoc """
  Reads a TrueType file: letter outlines (`glyf`), widths (`hmtx`) and the character table (`cmap` format 4).
  A character that the font does not have gives letter 0, the empty box.
  """
  # A letter can be made of other letters. The format says at most 16 levels. A wrong font can name a letter inside of itself.
  @levels 16
  @parts 1000

  # shortcut: no kerning, no right-to-left text, no parts that a font scales, and no character over 0xFFFF.
  def load(path) do
    f = File.read!(path)
    <<_::32, n::16, _::48, dir::binary>> = f
    t = for i <- 0..(n - 1), into: %{} do
      <<tag::binary-4, _::32, o::32, l::32>> = binary_part(dir, i * 16, 16); {tag, binary_part(f, o, l)}
    end
    <<_::binary-18, upm::16, _::binary-30, long::16, _::binary>> = t["head"]
    <<_::binary-34, nh::16>> = binary_part(t["hhea"], 0, 36)
    <<_::16, nt::16, _::binary>> = t["cmap"]
    sub = Enum.find_value(0..(nt - 1)//1, fn i ->
      <<p::16, e::16, o::32>> = binary_part(t["cmap"], 4 + i * 8, 8)
      s = binary_part(t["cmap"], o, byte_size(t["cmap"]) - o)
      if {p, e} == {3, 1} and match?(<<4::16, _::binary>>, s), do: s
    end) || raise ArgumentError, "the font #{path} has no Unicode table for Windows (cmap 3, 1 in format 4)"
    f = %{glyf: t["glyf"], loca: t["loca"], hmtx: t["hmtx"], upm: upm, long: long, nh: nh, cmap: sub}
    top = fn ch -> f |> outline(gid(f, ch)) |> Enum.concat() |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> upm end) end
    Map.merge(f, %{small: top.(?x), capital: top.(?H)})
  end

  @doc """
  A function from a height in the font to a height in pixels. The tops of small and capital letters go to whole pixels, so they are
  sharp, as in Windows. In small text, the round letters that stand out by a part of a pixel go to the same line.
  """
  def fit(f, size) do
    k = size / f.upm
    {small, capital} = {f.small, f.capital}
    {small_px, capital_px} = {round(small * k), round(capital * k)}
    out = if size < 25, do: f.upm * 0.02, else: 0
    fn y ->
      cond do
        y < -out -> (y + out) * k
        y <= 0 -> 0.0
        y <= small -> y * small_px / small
        y <= small + out -> small_px
        y < capital -> small_px + (y - small - out) * (capital_px - small_px) / (capital - small - out)
        y <= capital + out -> capital_px
        true -> capital_px + (y - capital - out) * k
      end
    end
  end
  defp u16(b, o), do: :binary.decode_unsigned(binary_part(b, o, 2))
  def gid(_, ch) when ch > 0xFFFF, do: 0
  def gid(%{cmap: c}, ch) do
    sc = u16(c, 6)
    i = Enum.find(0..(div(sc, 2) - 1), &(u16(c, 14 + &1 * 2) >= ch)) * 2
    {s, d, ro} = {u16(c, 16 + sc + i), u16(c, 16 + 2 * sc + i), u16(c, 16 + 3 * sc + i)}
    cond do
      ch < s -> 0
      ro == 0 -> rem(ch + d, 65536)
      true -> rem(u16(c, 16 + 3 * sc + i + ro + (ch - s) * 2) + d, 65536)
    end
  end
  @doc "The width of a letter, as a part of the size of the text."
  def advance(f, g), do: u16(f.hmtx, min(g, f.nh - 1) * 4) / f.upm
  # Contours in font units, curves already cut into lines.
  def outline(f, g), do: f |> outline(g, @levels, @parts) |> elem(0)
  # `{contours, parts that are still allowed}`
  defp outline(f, g, levels, left) do
    [a, b] = for i <- [g, g + 1], do: if(f.long == 1, do: :binary.decode_unsigned(binary_part(f.loca, i * 4, 4)), else: u16(f.loca, i * 2) * 2)
    case if(a == b, do: <<0::80>>, else: binary_part(f.glyf, a, b - a)) do
      <<-1::16-signed, _::64, r::binary>> -> parts(f, r, levels, left)
      <<n::16-signed, _::64, r::binary>> -> {glyph(n, r), left}
    end
  end
  defp glyph(0, _), do: []
  defp glyph(n, r) do
    ends = for i <- 0..(n - 1), do: u16(r, i * 2)
    np = List.last(ends) + 1; il = u16(r, n * 2); o = n * 2 + 2 + il
    {flags, r} = flags(binary_part(r, o, byte_size(r) - o), np, [])
    {xs, r} = coords(flags, r, 2, 16, 0, []); {ys, _} = coords(flags, r, 4, 32, 0, [])
    pts = Enum.zip_with([flags, xs, ys], fn [fl, x, y] -> {Bitwise.band(fl, 1), x, y} end)
    {cs, _} = Enum.map_reduce(ends, {pts, 0}, fn e, {p, s} -> {c, p} = Enum.split(p, e - s + 1); {curve(c), {p, e + 1}} end)
    cs
  end
  defp parts(_, _, levels, left) when levels == 0 or left == 0, do: raise(ArgumentError, "a letter of the font has too many parts, or it is a part of itself")
  defp parts(f, <<fl::16, g::16, r::binary>>, levels, left) do
    has = &(Bitwise.band(fl, &1) != 0)
    {dx, dy, r} = if has.(1), do: (<<x::16-signed, y::16-signed, r::binary>> = r; {x, y, r}), else: (<<x::8-signed, y::8-signed, r::binary>> = r; {x, y, r})
    skip = cond do has.(8) -> 2; has.(64) -> 4; has.(128) -> 8; true -> 0 end # shortcut: scaled parts are drawn unscaled
    {cs, left} = outline(f, g, levels - 1, left - 1)
    here = for c <- cs, do: for({x, y} <- c, do: {x + dx, y + dy})
    {more, left} = if has.(32), do: parts(f, binary_part(r, skip, byte_size(r) - skip), levels, left), else: {[], left}
    {here ++ more, left}
  end
  defp flags(r, 0, acc), do: {Enum.reverse(acc), r}
  defp flags(<<b, r::binary>>, n, acc) do
    if Bitwise.band(b, 8) != 0, do: (<<k, r::binary>> = r; flags(r, n - 1 - k, List.duplicate(b, k + 1) ++ acc)), else: flags(r, n - 1, [b | acc])
  end
  defp coords([], r, _, _, _, acc), do: {Enum.reverse(acc), r}
  defp coords([f | fs], r, short, same, v, acc) do
    {s, m} = {Bitwise.band(f, short) != 0, Bitwise.band(f, same) != 0}
    {d, r} = cond do
      s -> <<d, r::binary>> = r; {if(m, do: d, else: -d), r}
      m -> {0, r}
      true -> <<d::16-signed, r::binary>> = r; {d, r}
    end
    coords(fs, r, short, same, v + d, [v + d | acc])
  end
  defp curve(pts) do
    full = Enum.zip(pts, tl(pts) ++ [hd(pts)]) |> Enum.flat_map(fn
      {{0, x, y} = p, {0, a, b}} -> [p, {1, (x + a) / 2, (y + b) / 2}]
      {p, _} -> [p]
    end)
    i = Enum.find_index(full, &(elem(&1, 0) == 1)); {a, b} = Enum.split(full, i)
    walk(b ++ a ++ [hd(b)], [])
  end
  defp walk([{1, x, y}, {0, cx, cy}, {1, a, b} = e | r], acc) do
    p = for i <- 0..7, t = i / 8, u = 1 - t, do: {u * u * x + 2 * u * t * cx + t * t * a, u * u * y + 2 * u * t * cy + t * t * b}
    walk([e | r], [p | acc])
  end
  defp walk([{1, x, y} | r], acc), do: walk(r, [[{x, y}] | acc])
  defp walk([], acc), do: acc |> Enum.reverse() |> tl_last() |> Enum.concat()
  defp tl_last(l), do: Enum.drop(l, -1)
end
