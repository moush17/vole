defmodule Vole.Png do
  @moduledoc "Reads and writes PNG files."
  import Bitwise
  import Vole.Pixels, only: [add: 2, half: 2]
  alias Vole.{Exif, Paints, Profile}

  # A few bytes can say that they are 65,535 x 65,535 pixels, and these take 17 GB.
  @most 100_000_000
  # A color profile is not larger than this, or it is taken as a broken one.
  @profile 4_000_000
  # A strip has at least so many pixels and at most so many, and a piece has about so many bytes of the file.
  @narrow 256
  @wide 65_536
  @piece 400_000
  @compile {:inline, nearest: 3, one: 3, color: 2}

  @doc """
  Writes a picture file: `pixels` holds red, green, blue and one more byte for each pixel, from the top left. With `alpha: true` this byte is the alpha, and the colors have it in them, as in `Vole.read/1`.
  Without it, the file has no alpha.
  """
  def write(path, width, pixels, opts \\ []) do
    opts = Vole.Options.check!(opts, alpha: false)
    File.write!(path, if(opts[:alpha], do: pack(width, straight(pixels)), else: file(2, width, for(row <- rows(width, pixels), do: [0, for(<<rgb::binary-3, _ <- row>>, into: <<>>, do: rgb)]), pixels)))
  end

  @doc "The bytes of a picture file: `pixels` holds red, green, blue and alpha for each pixel, from the top left. The alpha is beside the color, see `straight/1`."
  def pack(width, pixels), do: IO.iodata_to_binary(file(6, width, for(row <- rows(width, pixels), do: [0, row]), pixels))

  # A width of 0 would cut rows with no end.
  defp rows(width, pixels) do
    is_integer(width) and width in 1..0x7FFFFFFF || raise ArgumentError, "the width of a picture is a whole number of pixels over 0, and not #{inspect(width, limit: 5)}"
    is_binary(pixels) and pixels != "" and rem(byte_size(pixels), width * 4) == 0 || raise ArgumentError, "the pixels of a picture are bytes, 4 for each pixel in whole rows of #{width} pixels, and not #{if(is_binary(pixels), do: "#{byte_size(pixels)} bytes", else: inspect(pixels, limit: 5))}"
    for <<row::binary-size(^width * 4) <- pixels>>, do: row
  end

  defp file(kind, width, raw, pixels) do
    part = fn name, data -> [<<byte_size(data)::32>>, name, data, <<:erlang.crc32([name, data])::32>>] end
    height = div(byte_size(pixels), width * 4)
    [<<137, "PNG\r\n", 26, 10>>, part.("IHDR", <<width::32, height::32, 8, kind, 0, 0, 0>>), part.("IDAT", :zlib.compress(raw)), part.("IEND", "")]
  end

  @doc """
  Reads a picture file: `{width, height, pixels}` with red, green, blue and alpha for each pixel, from the top left. When the program has the bytes of the file already, they can come second.

  It takes each kind of PNG file with at most 100 million pixels: 1 to 16 bits for each number, gray, color or a palette, with or without alpha, also interlaced. 16 bits become 8.
  A wide picture is read by more than one process.
  While it is read, a file takes up to 17 bytes of memory for each pixel, and 4 of them stay.
  The alpha is beside the color, see `multiply/2`. When the file has Exif data, the turn that the camera wrote into them is done.
  The colors become those of sRGB when the file has a color profile with a matrix and curves, or one for gray. With `profile: false` the numbers stay as they are in the file, for a normal map, heights or other data.
  The parts `cICP`, `gAMA`, `cHRM` and `sRGB`, which also say something about the colors, are not used.
  With `turn: false` the turn is not done.
  """
  def read(path, file \\ nil, opts \\ []) do
    opts = Vole.Options.check!(opts, profile: true, turn: true)
    with <<137, "PNG\r\n", 26, 10, 13::32, "IHDR", w::32, h::32, bits, kind, 0, 0, lace, _::binary>> = file when w > 0 and h > 0 and lace in [0, 1] <- file || File.read!(path),
         true <- bits in Map.get(%{0 => [1, 2, 4, 8, 16], 2 => [8, 16], 3 => [1, 2, 4, 8], 4 => [8, 16], 6 => [8, 16]}, kind, []),
         :ok <- if(w * h <= @most, do: :ok, else: {:large, w, h}),
         [_ | _] = parts <- parts(binary_part(file, 8, byte_size(file) - 8), []),
         more = more(kind, bits, parts),
         true <- kind != 3 or more != nil,
         n = %{0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4}[kind] * bits,
         passes = passes(lace, w, h),
         size = Enum.sum_by(passes, fn {w, h} -> (up(w * n, 8) + 1) * h end),
         data when byte_size(data) == size <- inflate(for({"IDAT", data} <- parts, do: data), size),
         [_ | _] = all <- pictures(passes, data, n, how(kind, bits, more)) do
      pixels = if(lace == 0, do: hd(all), else: woven(all, passes)) |> Profile.srgb(opts[:profile] && profile(parts), kind in [0, 4], path)
      if(opts[:turn], do: parts |> List.keyfind("eXIf", 0, {nil, ""}) |> elem(1) |> Exif.turn(), else: 1) |> Exif.turned(w, h, pixels)
    else
      {:large, w, h} -> raise ArgumentError, "#{path} has #{w} x #{h} pixels, and Vole reads a PNG file of at most #{@most} pixels"
      _ -> raise ArgumentError, "#{path} is no PNG file, or it is broken"
    end
  end
  defp up(a, b), do: div(a + b - 1, b)

  @doc "The same pixels with the alpha multiplied into the color. With `light` the card turns the color into light before it mixes (`:srgba8`), so the light is multiplied."
  def multiply(pixels, light \\ false) do
    cond do
      !clear?(pixels) -> pixels
      light ->
        all = for(a <- 0..255, c <- 0..255, do: round(Paints.curve(Paints.light(c / 255) * a / 255) * 255)) |> List.to_tuple()
        for <<r, g, b, a <- pixels>>, into: <<>>, do: <<elem(all, a * 256 + r), elem(all, a * 256 + g), elem(all, a * 256 + b), a>>
      true -> for <<r, g, b, a <- pixels>>, into: <<>>, do: <<div(r * a + 127, 255), div(g * a + 127, 255), div(b * a + 127, 255), a>>
    end
  end
  @doc "The way back of `multiply/1`: the same pixels with the alpha beside the color. A pixel with the alpha 0 becomes 0, 0, 0, 0. `multiply/1` of the result gives the same bytes again, when no color is over its alpha."
  def straight(pixels) do
    if clear?(pixels), do: for(<<rgb::24, a <- pixels>>, into: <<>>, do: apart(rgb, a)), else: pixels
  end
  defp apart(_, 0), do: <<0::32>>
  defp apart(rgb, 255), do: <<rgb::24, 255>>
  defp apart(rgb, a), do: <<part(rgb >>> 16, a), part(rgb >>> 8 &&& 255, a), part(rgb &&& 255, a), a>>
  defp part(c, a), do: min(div(c * 255 + div(a, 2), a), 255)
  @doc "True when a pixel is not whole."
  def clear?(<<_::binary-3, 255, rest::binary>>), do: clear?(rest)
  def clear?(rest), do: rest != ""

  # The parts that say something about the pixels, when all of them are whole and the file has its end.
  defp parts(<<_::32, "IEND", _::binary>>, all), do: Enum.reverse(all)
  defp parts(<<n::32, name::binary-4, data::binary-size(n), crc::32, rest::binary>>, all) when name in ["IHDR", "PLTE", "tRNS", "IDAT"], do: if(crc == :erlang.crc32([name, data]), do: parts(rest, [{name, data} | all]))
  # A profile or a turn that is broken is no reason to leave the picture out. Without its data the profile says that it is broken.
  defp parts(<<n::32, name::binary-4, data::binary-size(n), crc::32, rest::binary>>, all) when name in ["iCCP", "eXIf"], do: parts(rest, [{name, if(crc == :erlang.crc32([name, data]), do: data, else: "")} | all])
  # A small first letter says that a reader can leave this part out. The pixels of a file with another one can mean something else.
  defp parts(<<n::32, _::2, 1::1, _::5, _::binary-3, _::binary-size(n), _::32, rest::binary>>, all), do: parts(rest, all)
  defp parts(_, _), do: nil

  # The color profile: a name, a 0, the way it was made smaller, and the data.
  defp profile(parts) do
    with {_, data} <- List.keyfind(parts, "iCCP", 0), [_, <<0, data::binary>>] <- :binary.split(data, <<0>>), data when byte_size(data) <= @profile <- inflate(data, @profile), do: data, else: (nil -> nil; _ -> "")
  end

  # A small file can hold more than the memory, so this stops after `size` bytes.
  defp inflate(data, size) do
    z = :zlib.open()
    try do
      :zlib.inflateInit(z)
      unpack(z, :zlib.safeInflate(z, data), [], size)
    rescue
      _ in ErlangError -> nil
    after
      :zlib.close(z)
    end
  end
  defp unpack(z, {:continue, out}, all, left) when left >= 0, do: unpack(z, :zlib.safeInflate(z, []), [all | out], left - IO.iodata_length(out))
  defp unpack(_, {_, out}, all, _), do: IO.iodata_to_binary([all | out])

  # An interlaced file is seven small pictures: each has the pixels from `x` and `y` on, in steps.
  defp passes(0, w, h), do: [{w, h}]
  defp passes(1, w, h), do: for({x, y, across, down} <- [{0, 0, 8, 8}, {4, 0, 8, 8}, {0, 4, 4, 8}, {2, 0, 4, 4}, {0, 2, 2, 4}, {1, 0, 2, 2}, {0, 1, 1, 2}], do: if(w > x and h > y, do: {up(w - x, across), up(h - y, down)}, else: {0, 0}))

  # For each pass its pixels with 4 bytes for each, or nil when a row has a filter that PNG does not have. `n` is the number of bits of a pixel.
  defp pictures(passes, data, n, how) do
    {all, _} = Enum.map_reduce(passes, data, fn {w, h}, data ->
      size = up(w * n, 8)
      <<now::binary-size(^h * (^size + 1)), data::binary>> = data
      if(h > 0 and !filters?(now, size), do: throw(:filter))
      {rows(now, w, h, size, n, how), data}
    end)
    all
  catch
    :filter -> nil
  end
  defp filters?(<<filter, data::binary>>, size) when filter < 5, do: filters?(binary_part(data, size, byte_size(data) - size), size)
  defp filters?(data, _), do: data == ""

  # The passes 2, 4 and 6 have the odd columns of all passes before them together, and the passes 3, 5 and 7 have the odd rows.
  defp woven(all, passes) do
    [first | more] = Enum.zip_with(all, passes, fn pixels, {w, _} -> {pixels, w} end)
    {pixels, _} = more |> Enum.with_index() |> Enum.reduce(first, fn {{b, n}, i}, {a, w} -> if(rem(i, 2) == 0, do: {columns(a, b, w + n, 0, <<>>), w + n}, else: {lines(a, b, w * 4, <<>>), w}) end)
    pixels
  end
  defp columns(a, b, w, x, out) when x == w, do: columns(a, b, w, 0, out)
  defp columns(<<p::32, a::binary>>, b, w, x, out) when x + 1 == w, do: columns(a, b, w, w, <<out::binary, p::32>>)
  defp columns(<<p::32, a::binary>>, <<q::32, b::binary>>, w, x, out), do: columns(a, b, w, x + 2, <<out::binary, p::32, q::32>>)
  defp columns(<<>>, <<>>, _, _, out), do: out
  defp lines(a, <<>>, _, out), do: <<out::binary, a::binary>>
  defp lines(a, b, size, out) do
    <<one::binary-size(^size), a::binary>> = a
    <<two::binary-size(^size), b::binary>> = b
    lines(a, b, size, <<out::binary, one::binary, two::binary>>)
  end

  # Each row begins with its filter: what its bytes were taken from. This is never something on the right, so the picture falls into strips from top to bottom,
  # and each strip is one process. It needs the last pixel of each row from the strip on its left, and gets them for `lines` rows at once.
  # A strip has at most @wide pixels, because a row is a list there. A picture can have 100 million rows, so there is no list of them.
  defp rows(_, _, 0, _, _, _), do: ""
  defp rows(data, w, _, size, n, how) do
    unit = up(n, 8)
    units = div(size, unit)
    count = units |> div(@narrow) |> min(min(System.schedulers_online(), 8)) |> max(up(units, @wide))
    lines = max(div(@piece, size), 1)
    strips = for i <- 0..(count - 1) do
      {from, to} = {div(units * i, count), div(units * (i + 1), count)}
      # Pixels of less than a byte: a strip has whole bytes, and the last byte of the row can have fewer pixels.
      pixels = if(n < 8, do: min(to * div(8, n), w) - from * div(8, n), else: to - from)
      %{skip: from * unit, size: (to - from) * unit, rest: (units - to) * unit, bits: unit * 8, pixels: pixels, lines: lines, how: how, first: i == 0, wide: units > @wide}
    end
    case strips do
      [one] -> strip(one, data, nil)
      _ ->
        {tasks, _} = strips |> Enum.reverse() |> Enum.map_reduce(nil, fn s, next -> task = Task.async(fn -> strip(s, data, next) end); {task, task.pid} end)
        parts = try do tasks |> Enum.reverse() |> Task.await_many(:infinity) |> Enum.zip_with(& &1) after Vole.Pixels.stop(tasks) end
        IO.iodata_to_binary(beside(parts, Enum.map(strips, &(&1.pixels * 4))))
    end
  end
  # The pieces of all strips, row by row.
  defp beside(parts, sizes), do: Enum.map(parts, fn [one | _] = pieces -> for(y <- 0..(div(byte_size(one), hd(sizes)) - 1), do: Enum.zip_with(pieces, sizes, &binary_part(&1, y * &2, &2))) end)

  # The pixels of a strip: one binary, or a list of pieces with `lines` rows when other strips stand beside it.
  defp strip(s, data, next) do
    zero = :binary.copy(<<0>>, s.size)
    if(s.first and next == nil, do: elem(unfilter(data, -1, s, list(s.bits, zero), {0, 0}, nil, nil, <<>>), 0), else: pieces(data, s, zero, {0, 0}, next))
  end
  defp pieces("", _, _, _, _), do: []
  defp pieces(data, s, above, corner, next) do
    lefts = if(!s.first, do: receive(do: ({:lefts, lefts} -> lefts)))
    above = if(is_binary(above), do: list(s.bits, above), else: above)
    {out, data, above, corner, lasts} = unfilter(data, s.lines, s, above, corner, lefts, if(next, do: []), <<>>)
    next && send(next, {:lefts, Enum.reverse(lasts)})
    out = :binary.copy(out)
    # Many strips stand in one wide row. So a strip that waits holds its row as bytes.
    above = if(s.wide, do: packed(above, s.bits), else: above)
    s.wide && :erlang.garbage_collect()
    [out | pieces(data, s, above, corner, next)]
  end

  # `above` is the row before as a list of numbers, one for each pixel. A pixel of 6 or 8 bytes has two of them. `corner` is the pixel on the left of it.
  defp unfilter(data, count, _, above, corner, _, lasts, out) when count == 0 or data == "", do: {out, data, above, corner, lasts}
  defp unfilter(data, count, s, above, {c, d} = corner, lefts, lasts, out) do
    %{skip: skip, size: size, rest: rest, bits: n} = s
    <<filter, _::binary-size(^skip), row::binary-size(^size), _::binary-size(^rest), data::binary>> = data
    {{a, b} = left, lefts} = case lefts do nil -> {corner, nil}; [left | lefts] -> {left, lefts} end
    row = case filter do
      0 -> list(n, row)
      1 -> left(n, row, a, b)
      2 -> above(n, row, above)
      3 -> middle(n, row, above, a, b)
      4 -> near(n, row, above, a, b, c, d)
    end
    unfilter(data, count - 1, s, row, left, lefts, lasts && [last(row, n) | lasts], paint(row, s.how, s.pixels, out))
  end
  defp last(row, n) when n <= 32, do: {List.last(row), 0}
  defp last([a, b], _), do: {a, b}
  defp last([_, _ | row], n), do: last(row, n)
  defp packed(row, n), do: (n = if(n > 32, do: div(n, 2), else: n); for(v <- row, into: <<>>, do: <<v::size(n)>>))

  # One function for each filter, with 1 to 4 bytes in a number. They make four numbers at a time where the format lets them, because the end of a step costs more than the numbers in it.
  # `a` is the pixel on the left, `b` the one above and `c` the one between them.
  for n <- [8, 16, 24, 32] do
    defp list(unquote(n), <<x::unquote(n), y::unquote(n), z::unquote(n), w::unquote(n), row::binary>>), do: [x, y, z, w | list(unquote(n), row)]
    defp list(unquote(n), <<x::unquote(n), row::binary>>), do: [x | list(unquote(n), row)]

    defp above(unquote(n), <<x::unquote(n), y::unquote(n), z::unquote(n), w::unquote(n), row::binary>>, [b, c, d, e | above]), do: [add(x, b), add(y, c), add(z, d), add(w, e) | above(unquote(n), row, above)]
    defp above(unquote(n), <<x::unquote(n), row::binary>>, [b | above]), do: [add(x, b) | above(unquote(n), row, above)]

    defp left(unquote(n), <<x::unquote(n), y::unquote(n), z::unquote(n), w::unquote(n), row::binary>>, a, b) do
      x = add(a, x); y = add(x, y); z = add(y, z); w = add(z, w)
      [x, y, z, w | left(unquote(n), row, w, b)]
    end
    defp left(unquote(n), <<x::unquote(n), row::binary>>, a, b), do: (x = add(a, x); [x | left(unquote(n), row, x, b)])

    defp middle(unquote(n), <<x::unquote(n), y::unquote(n), z::unquote(n), w::unquote(n), row::binary>>, [b, c, d, e | above], a, o) do
      x = add(half(a, b), x); y = add(half(x, c), y); z = add(half(y, d), z); w = add(half(z, e), w)
      [x, y, z, w | middle(unquote(n), row, above, w, o)]
    end
    defp middle(unquote(n), <<x::unquote(n), row::binary>>, [b | above], a, o), do: (x = add(half(a, b), x); [x | middle(unquote(n), row, above, x, o)])

    defp near(unquote(n), <<x::unquote(n), y::unquote(n), row::binary>>, [b, d | above], a, o, c, p) do
      x = add(x, nearest(a, b, c)); y = add(y, nearest(x, d, b))
      [x, y | near(unquote(n), row, above, y, o, d, p)]
    end
    defp near(unquote(n), <<x::unquote(n), row::binary>>, [b | above], a, o, c, p), do: (x = add(x, nearest(a, b, c)); [x | near(unquote(n), row, above, x, o, b, p)])
  end
  # A pixel of 6 or 8 bytes is two numbers, so the one on the left is two numbers back.
  for n <- [24, 32] do
    defp list(unquote(n * 2), row), do: list(unquote(n), row)
    defp above(unquote(n * 2), row, above), do: above(unquote(n), row, above)
    defp left(unquote(n * 2), <<x::unquote(n), y::unquote(n), row::binary>>, a, b), do: (x = add(a, x); y = add(b, y); [x, y | left(unquote(n * 2), row, x, y)])
    defp middle(unquote(n * 2), <<x::unquote(n), y::unquote(n), row::binary>>, [c, d | above], a, b), do: (x = add(half(a, c), x); y = add(half(b, d), y); [x, y | middle(unquote(n * 2), row, above, x, y)])
    defp near(unquote(n * 2), <<x::unquote(n), y::unquote(n), row::binary>>, [e, f | above], a, b, c, d) do
      x = add(x, nearest(a, e, c)); y = add(y, nearest(b, f, d))
      [x, y | near(unquote(n * 2), row, above, x, y, e, f)]
    end
  end
  defp list(_, <<>>), do: []
  defp above(_, <<>>, _), do: []
  defp left(_, <<>>, _, _), do: []
  defp middle(_, <<>>, _, _, _), do: []
  defp near(_, <<>>, _, _, _, _, _), do: []

  # Of the three pixels the one that is nearest to a + b - c, for each byte.
  defp nearest(a, c, c), do: a
  defp nearest(c, b, c), do: b
  defp nearest(a, b, c), do: one(a >>> 24, b >>> 24, c >>> 24) <<< 24 ||| one(a >>> 16 &&& 255, b >>> 16 &&& 255, c >>> 16 &&& 255) <<< 16 ||| one(a >>> 8 &&& 255, b >>> 8 &&& 255, c >>> 8 &&& 255) <<< 8 ||| one(a &&& 255, b &&& 255, c &&& 255)
  # The same as the three distances of the specification, with two comparisons.
  defp one(a, b, c) when a < b, do: (t = 3 * c - a - b; cond do t >= b -> a; t <= a -> b; true -> c end)
  defp one(a, b, c), do: (t = 3 * c - a - b; cond do t >= a -> b; t <= b -> a; true -> c end)

  # What the colors need from the other parts: the palette with its alpha, or the one color that means "see through". Of its 16 bits only the last `bits` count.
  defp more(kind, bits, parts) do
    low = &(&1 &&& (1 <<< bits) - 1)
    at = fn name -> with(nil <- List.keyfind(parts, name, 0), do: {name, ""}) |> elem(1) end
    case {kind, at.("tRNS"), at.("PLTE")} do
      {3, _, ""} -> nil
      # A number that the palette does not have is black.
      {3, alphas, rgb} -> for({<<r, g, b>>, i} <- Enum.with_index(for <<rgb::binary-3 <- binary_part(rgb <> <<0::6144>>, 0, 768)>>, do: rgb), do: r <<< 24 ||| g <<< 16 ||| b <<< 8 ||| if(i < byte_size(alphas), do: :binary.at(alphas, i), else: 255)) |> List.to_tuple()
      {0, <<g::16>>, _} -> low.(g)
      {2, <<r::16, g::16, b::16>>, _} -> if(bits == 8, do: low.(r) <<< 16 ||| low.(g) <<< 8 ||| low.(b), else: {r, g, b})
      _ -> nil
    end
  end

  # What `paint/4` needs. With less than 8 bits, all pixels of each byte are made before.
  defp how(kind, bits, more) when bits < 8 do
    most = (1 <<< bits) - 1
    one = fn v -> if(kind == 3, do: elem(more, v), else: div(v * 255, most) * 0x1010100 + if(v == more, do: 0, else: 255)) end
    {:small, for(i <- 0..255, do: for(<<v::size(^bits) <- <<i>> >>, into: <<>>, do: <<one.(v)::32>>)) |> List.to_tuple(), div(8, bits)}
  end
  defp how(kind, bits, more), do: {kind, bits, more}

  # Adds a row of `w` pixels with 4 bytes for each to `out`. The clear color is compared with all its bits.
  defp paint([a, b, c, d | row], {2, 8, nil} = how, w, out), do: paint(row, how, w, <<out::binary, a::24, 255, b::24, 255, c::24, 255, d::24, 255>>)
  defp paint([a, b, c, d | row], {6, 8, _} = how, w, out), do: paint(row, how, w, <<out::binary, a::32, b::32, c::32, d::32>>)
  defp paint([a, b | row], {2, 16, clear} = how, w, out) do
    {r, g, b} = {a >>> 8, (a &&& 255) <<< 8 ||| b >>> 16, b &&& 0xFFFF}
    paint(row, how, w, <<out::binary, byte(r), byte(g), byte(b), if({r, g, b} == clear, do: 0, else: 255)>>)
  end
  defp paint([a, b | row], {6, 16, _} = how, w, out), do: paint(row, how, w, <<out::binary, byte(a >>> 16), byte(a &&& 0xFFFF), byte(b >>> 16), byte(b &&& 0xFFFF)>>)
  # Pixels of less than a byte: `all` has the pixels of each byte.
  defp paint([a], {:small, all, n}, w, out), do: <<out::binary, binary_part(elem(all, a), 0, (rem(w - 1, n) + 1) * 4)::binary>>
  defp paint([a | row], {:small, all, _} = how, w, out), do: paint(row, how, w, <<out::binary, elem(all, a)::binary>>)
  defp paint([a, b, c, d | row], how, w, out), do: paint(row, how, w, <<out::binary, color(a, how)::32, color(b, how)::32, color(c, how)::32, color(d, how)::32>>)
  defp paint([a | row], how, w, out), do: paint(row, how, w, <<out::binary, color(a, how)::32>>)
  defp paint([], _, _, out), do: out

  # A pixel of one number as red, green, blue and alpha.
  defp color(v, {2, 8, clear}), do: v <<< 8 ||| if(v == clear, do: 0, else: 255)
  defp color(v, {6, 8, _}), do: v
  defp color(v, {3, 8, all}), do: elem(all, v)
  defp color(v, {0, 8, clear}), do: v * 0x1010100 + if(v == clear, do: 0, else: 255)
  defp color(v, {4, 8, _}), do: (v >>> 8) * 0x1010100 + (v &&& 255)
  defp color(v, {0, 16, clear}), do: byte(v) * 0x1010100 + if(v == clear, do: 0, else: 255)
  defp color(v, {4, 16, _}), do: byte(v >>> 16) * 0x1010100 + byte(v &&& 0xFFFF)
  # 16 bits as 8, to the nearest.
  # shortcut: a color profile comes after this, so the dark parts of a file with 16 bits and a linear profile show steps. Give the profile all 16 bits when that matters.
  defp byte(v), do: (v * 255 + 32_895) >>> 16
end
