defmodule Vole.Exif do
  @moduledoc false
  # How the camera was held when it wrote a JPEG, PNG or WebP file, and the picture the right way up.

  # Exif holds a small TIFF file, and the tag 0x0112 in it says how the camera was held.
  def turn(<<"II", 42::little-16, at::little-32, _::binary>> = tiff), do: turn(tiff, at, :little)
  def turn(<<"MM", 42::16, at::32, _::binary>> = tiff), do: turn(tiff, at, :big)
  def turn(_), do: 1
  defp turn(tiff, at, :big), do: with(<<_::binary-size(^at), n::16, tags::binary>> <- tiff, do: List.first(for(<<0x0112::16, 3::16, 1::32, t::16, _::16 <- tags(tags, n)>>, t in 1..8, do: t), 1), else: (_ -> 1))
  defp turn(tiff, at, :little), do: with(<<_::binary-size(^at), n::little-16, tags::binary>> <- tiff, do: List.first(for(<<0x0112::little-16, 3::little-16, 1::little-32, t::little-16, _::16 <- tags(tags, n)>>, t in 1..8, do: t), 1), else: (_ -> 1))
  defp tags(tags, n), do: binary_part(tags, 0, min(n * 12, byte_size(tags)))

  # Exif counts eight ways to hold a camera. All are made of three steps: the rows the other way around, all pixels the other way around, and the columns as rows.
  # A PNG file can have 100 million rows or columns, so no step has a list of them.
  def turned(turn, w, h, pixels) do
    case turn do
      1 -> {w, h, pixels}
      2 -> {w, h, pixels |> back() |> flip(w)}
      3 -> {w, h, back(pixels)}
      4 -> {w, h, flip(pixels, w)}
      5 -> {h, w, columns(pixels, w)}
      6 -> {h, w, pixels |> flip(w) |> columns(w)}
      7 -> {h, w, pixels |> columns(w) |> back()}
      8 -> {h, w, pixels |> columns(w) |> flip(h)}
    end
  end

  defp flip(pixels, w), do: flip(pixels, byte_size(pixels) - w * 4, w * 4, <<>>)
  defp flip(_, at, _, out) when at < 0, do: out
  defp flip(pixels, at, size, out), do: flip(pixels, at - size, size, <<out::binary, binary_part(pixels, at, size)::binary>>)

  @piece 65_536
  defp back(pixels) do
    all(div(byte_size(pixels) - 4, @piece)..0//-1, fn i -> pixels |> binary_part(i * @piece, min(@piece, byte_size(pixels) - i * @piece)) |> back([]) end)
  end
  defp back(<<p::32, pixels::binary>>, all), do: back(pixels, [p | all])
  defp back(<<>>, all), do: packed(all, <<>>)

  # Some columns and rows at a time are copied first, because the pixels of a column stand far apart in the memory. Clear pixels fill the columns up to a multiple of 8, and the rows of these are cut off.
  @rows 2048
  defp columns(pixels, w) when w == 1 or byte_size(pixels) == w * 4, do: pixels
  defp columns(pixels, w) do
    many = max(16, div(w, 1000) * 8)
    size = w * 4 * @rows
    all(0..(w - 1)//many, fn x ->
      n = min(many, w - x)
      wide = div(n + 7, 8) * 8
      {a, b, c, fill} = {x * 4, n * 4, (w - x - n) * 4, (wide - n) * 32}
      for at <- 0..(byte_size(pixels) - 1)//size do
        strip = for <<_::binary-size(^a), row::binary-size(^b), _::binary-size(^c) <- binary_part(pixels, at, min(size, byte_size(pixels) - at))>>, into: <<>>, do: <<row::binary, 0::size(fill)>>
        for(x <- 0..(wide - 1)//8, line <- eight(strip, x * 4, (wide - x - 8) * 4, [], [], [], [], [], [], [], []), do: line |> Enum.reverse() |> packed(<<>>)) |> Enum.take(n)
      end |> Enum.zip_with(& &1) |> IO.iodata_to_binary()
    end)
  end
  defp eight(<<>>, _, _, a, b, c, d, e, f, g, h), do: [a, b, c, d, e, f, g, h]
  defp eight(strip, left, right, a, b, c, d, e, f, g, h) do
    <<_::binary-size(^left), i::32, j::32, k::32, l::32, m::32, n::32, o::32, p::32, _::binary-size(^right), strip::binary>> = strip
    eight(strip, left, right, [i | a], [j | b], [k | c], [l | d], [m | e], [n | f], [o | g], [p | h])
  end
  defp packed([a, b, c, d | line], out), do: packed(line, <<out::binary, a::32, b::32, c::32, d::32>>)
  defp packed([a | line], out), do: packed(line, <<out::binary, a::32>>)
  defp packed([], out), do: out

  defp all(list, fun), do: list |> Task.async_stream(fun, max_concurrency: min(System.schedulers_online(), 8), timeout: :infinity) |> Enum.map(fn {:ok, piece} -> piece end) |> IO.iodata_to_binary()
end
