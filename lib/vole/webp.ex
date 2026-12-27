defmodule Vole.Webp do
  @moduledoc "Reads WebP files: lossy and lossless, with and without alpha, and the first picture of an animation."
  import Bitwise
  alias Vole.Webp.{Lossless, Lossy}

  # A few bytes can say that they are 16,384 x 16,384 pixels.
  @most 100_000_000

  @doc """
  Reads a picture file: `{width, height, pixels}` with red, green, blue and alpha for each pixel, from the top left. When the program has the bytes of the file already, they can come second.

  It takes at most 100 million pixels. Of an animation it takes the first picture, on a clear ground of the size of the whole animation.
  When the file has Exif data, the turn that the camera wrote into them is done, also when they stand behind the picture. Browsers do not turn such a file.
  The alpha is beside the color, see `Vole.Png.multiply/2`. A file of a stranger can take minutes, see `Vole.Card.image/2`.
  The colors become those of sRGB when the file has a color profile with a matrix and curves. With `profile: false` the numbers stay as they are in the file, for a normal map, heights or other data.
  """
  def read(path, file \\ nil, opts \\ []) do
    opts = Vole.Options.check!(opts, profile: true)
    case file || File.read!(path) do
      <<"RIFF", _::little-32, "WEBP", rest::binary>> ->
        all = parts(rest, %{})
        {w, h, pixels} = picture(all)
        Vole.Exif.turned(turn(all["EXIF"]), w, h, Vole.Profile.srgb(pixels, opts[:profile] && all["ICCP"], false, path))
      _ -> wrong("is no WebP file")
    end
  catch
    {__MODULE__, why} -> raise ArgumentError, "#{path} #{why}"
  end

  @doc false
  # The width and the height that the head of a file says, or nil. It reads no pixel.
  def size(<<"RIFF", _::little-32, "WEBP", rest::binary>>) do
    case parts(rest, %{}) do
      %{"ANMF" => _, "VP8X" => <<_, _::24, w::little-24, h::little-24, _::binary>>} -> {w + 1, h + 1}
      all -> area(all)
    end
  catch
    {__MODULE__, _} -> nil
  end
  def size(_), do: nil

  defp wrong(why), do: throw({__MODULE__, why})
  defp broken(why), do: wrong("is a broken WebP file: #{why}")

  # The file is a row of parts: a name, a size and the data, with one byte more when the size is odd. The first part of each name counts. Only the names that are used are kept, because a file can have millions of others.
  # Behind the picture stands only the turn, and a file that ends there has none. Browsers leave a turn out that stands there, because they show the first lines before they have the last ones.
  defp parts(<<name::binary-4, n::little-32, data::binary-size(n), rest::binary>>, all) do
    all = if(name in ["VP8 ", "VP8L", "VP8X", "ALPH", "ANMF", "ICCP", "EXIF"], do: Map.put_new(all, name, data), else: all)
    if(name in ["VP8 ", "VP8L", "ANMF"], do: rest |> even(n) |> behind(all), else: rest |> even(n) |> parts(all))
  end
  defp parts(_, _), do: broken("it ends too early")
  defp behind(<<"EXIF", n::little-32, data::binary-size(n), _::binary>>, all), do: Map.put_new(all, "EXIF", data)
  defp behind(<<_::binary-4, n::little-32, _::binary-size(n), rest::binary>>, all), do: rest |> even(n) |> behind(all)
  defp behind(_, all), do: all
  # Some programs write the head of the Exif data of a JPEG file too.
  defp turn(<<"Exif", 0, 0, tiff::binary>>), do: turn(tiff)
  defp turn(tiff), do: Vole.Exif.turn(tiff)
  defp even(<<_, rest::binary>>, n) when rem(n, 2) == 1, do: rest
  defp even(rest, _), do: rest

  defp picture(%{"ANMF" => frame} = all) do
    with <<_, _::24, w::little-24, h::little-24>> <- all["VP8X"], <<x::little-24, y::little-24, fw::little-24, fh::little-24, _::24, _, data::binary>> <- frame,
         {w, h, x, y, fw, fh} = {w + 1, h + 1, x * 2, y * 2, fw + 1, fh + 1}, true <- x + fw <= w and y + fh <= h do
      limit(w, h)
      first = data |> parts(%{}) |> Map.delete("ANMF")
      area(first) == {fw, fh} || broken("its first picture has another size")
      {^fw, ^fh, pixels} = picture(first)
      {left, right} = {:binary.copy(<<0>>, x * 4), :binary.copy(<<0>>, (w - x - fw) * 4)}
      rows = for <<row::binary-size(^fw * 4) <- pixels>>, do: [left, row, right]
      {w, h, IO.iodata_to_binary([:binary.copy(<<0>>, y * w * 4), rows, :binary.copy(<<0>>, (h - y - fh) * w * 4)])}
    else
      _ -> broken("its animation has no right head")
    end
  end
  defp picture(%{"VP8L" => data} = all) do
    {w, h} = area(all)
    check(all, w, h)
    {w, h, data |> binary_part(5, byte_size(data) - 5) |> Lossless.read(w, h)}
  end
  defp picture(%{"VP8 " => data} = all) do
    {w, h} = area(all)
    check(all, w, h)
    {w, h, Lossy.read(data, w, h, all["ALPH"] && alpha(all["ALPH"], w, h))}
  end

  defp area(%{"VP8L" => data}), do: Lossless.size(data)
  defp area(%{"VP8 " => data}), do: Lossy.size(data)
  defp area(_), do: broken("it has no picture")

  defp check(all, w, h) do
    limit(w, h)
    with(<<_, _::24, a::little-24, b::little-24>> when {a + 1, b + 1} != {w, h} <- all["VP8X"], do: broken("its picture has another size than the file says"))
  end
  defp limit(w, h), do: w * h > @most && wrong("has #{w} x #{h} pixels, and Vole reads a WebP file of at most #{@most} pixels")

  # The alpha of a lossy picture is a part of its own: one byte for each pixel, plain or as the green of a lossless picture.
  defp alpha(<<_::4, filter::2, 0::2, data::binary>>, w, h) when byte_size(data) >= w * h, do: data |> binary_part(0, w * h) |> steps(filter, w)
  defp alpha(<<_::4, filter::2, 1::2, data::binary>>, w, h), do: for(<<_, g, _::16 <- Lossless.read(data, w, h)>>, into: <<>>, do: <<g>>) |> steps(filter, w)
  defp alpha(_, _, _), do: broken("its alpha is wrong")

  # Each value can be the step from the one on the left, from the one above, or from left + above - corner.
  defp steps(data, 0, _), do: data
  defp steps(data, filter, w) do
    {rows, _} = for(<<row::binary-size(^w) <- data>>, do: row) |> Enum.map_reduce(nil, fn <<a, row::binary>>, above ->
      row = case above do
        nil -> across(row, a, <<a>>)
        <<b, above::binary>> ->
          a = a + b &&& 255
          case filter do 1 -> across(row, a, <<a>>); 2 -> down(row, above, <<a>>); 3 -> both(row, above, a, b, <<a>>) end
      end
      {row, row}
    end)
    IO.iodata_to_binary(rows)
  end
  defp across(<<v, row::binary>>, a, out), do: (a = v + a &&& 255; across(row, a, <<out::binary, a>>))
  defp across(<<>>, _, out), do: out
  defp down(<<v, row::binary>>, <<b, above::binary>>, out), do: down(row, above, <<out::binary, v + b>>)
  defp down(<<>>, <<>>, out), do: out
  defp both(<<v, row::binary>>, <<b, above::binary>>, a, c, out), do: (a = v + ((a + b - c) |> max(0) |> min(255)) &&& 255; both(row, above, a, b, <<out::binary, a>>))
  defp both(<<>>, <<>>, _, _, out), do: out
end
