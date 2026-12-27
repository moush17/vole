defmodule Vole.Webp.Lossless do
  @moduledoc false
  # The lossless pictures of WebP, from RFC 9649. A pixel is one number everywhere here: red, green, blue and alpha with 8 bits each, from the highest bits down.
  import Bitwise
  import Vole.Pixels, only: [add: 2, half: 2]
  alias Vole.Webp.Tables

  # So many bits choose a code at once. Longer codes go on in a second table.
  @look 8
  # Pixels are kept in pieces of 256, so a copy finds its place at once. A copy reaches at most 2^20 pixels back.
  @piece 256
  @pieces 4097
  # Each group of codes takes memory that its few bytes in the file do not show. The programs of libwebp write at most 2,600. So a file has at most @groups, and at most @kept that the picture uses.
  @groups 16_384
  @kept 4096
  @order {17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}

  @doc "The size of a picture from its first 5 bytes. The bit that says if it has alpha is only a hint."
  def size(<<0x2F, bits::little-32, _::binary>>) when bits >>> 29 == 0, do: {(bits &&& 0x3FFF) + 1, (bits >>> 14 &&& 0x3FFF) + 1}
  def size(_), do: broken("its lossless part has no start that Vole knows")

  @doc "The pixels of a picture of `w` x `h`, without the 5 bytes of its start."
  def read(data, w, h) do
    {changes, wide, s} = changes({data, 0, 0}, w, h, [], [])
    s |> image(wide, h, true) |> elem(0) |> back(changes, h)
  end

  defp broken(why), do: throw({Vole.Webp, "is a broken WebP file: #{why}"})

  ## The bits, from the lowest one up. The state is the bytes that are left, the next bits and their count.

  defp bits({rest, acc, n}, count) when n < count, do: rest |> fill(acc, n) |> bits(count)
  defp bits({rest, acc, n}, count), do: {acc &&& (1 <<< count) - 1, {rest, acc >>> count, n - count}}
  defp fill(<<x::little-40, rest::binary>>, acc, n), do: {rest, acc ||| x <<< n, n + 40}
  # The reader looks further than the data goes, so zeros come behind it, and then the first element counts them. They are never used in a whole file.
  defp fill(rest, acc, n) when is_binary(rest), do: (size = bit_size(rest); <<x::little-size(^size)>> = rest; {40 - size, acc ||| x <<< n, n + 40})
  defp fill(zeros, acc, n), do: (whole(zeros, n); {zeros + 40, acc, n + 40})
  defp whole(zeros, n), do: is_integer(zeros) and n < zeros and broken("it ends too early")

  ## What was done to the pixels before they were written, the last step first

  defp changes(s, w, h, all, kinds) do
    case bits(s, 1) do
      {0, s} -> {all, w, s}
      {1, s} ->
        {kind, s} = bits(s, 2)
        kind in kinds && broken("it has a change of the pixels twice")
        {change, wide, s} = change(kind, s, w, h)
        changes(s, wide, h, [change | all], [kind | kinds])
    end
  end
  defp change(2, s, w, _), do: {{:green, w}, w, s}
  defp change(3, s, w, _) do
    {n, s} = bits(s, 8)
    {colors, s} = image(s, n + 1, 1, false)
    {colors, _} = for(<<p::32 <- colors>>, do: p) |> Enum.map_reduce(0, fn p, before -> (p = add(p, before); {p, p}) end)
    # With few colors one pixel holds more than one of them.
    pack = cond do n < 2 -> 3; n < 4 -> 2; n < 16 -> 1; true -> 0 end
    size = 8 >>> pack
    colors = List.to_tuple(colors)
    all = for v <- 0..255, do: for(i <- 0..((1 <<< pack) - 1), i = v >>> (i * size) &&& (1 <<< size) - 1, into: <<>>, do: <<if(i <= n, do: elem(colors, i), else: 0)::32>>)
    {{:colors, w, List.to_tuple(all)}, up(w, pack), s}
  end
  defp change(kind, s, w, h) do
    {size, s} = bits(s, 3)
    wide = up(w, size + 2)
    {tiles, s} = image(s, wide, up(h, size + 2), false)
    tiles = for(<<row::binary-size(^wide * 4) <- tiles>>, do: for(<<p::32 <- row>>, do: p)) |> List.to_tuple()
    {{elem({:near, :cross}, kind), w, size + 2, tiles}, w, s}
  end
  defp up(a, bits), do: (a + (1 <<< bits) - 1) >>> bits

  ## A picture of codes

  defp image(s, w, h, main) do
    {cache, s} = case bits(s, 1) do {0, s} -> {0, s}; {1, s} -> bits(s, 4) end
    {on, s} = if(main, do: bits(s, 1), else: {0, s})
    cache in 0..11 || broken("its color cache has a wrong size")
    {{size, tiles, count, used}, s} = if on == 1 do
      {size, s} = bits(s, 3)
      wide = up(w, size + 2)
      {tiles, s} = image(s, wide, up(h, size + 2), false)
      numbers = for <<r, g, _, _ <- tiles>>, do: r <<< 8 ||| g
      {{size + 2, numbers |> Enum.chunk_every(wide) |> Enum.map(&List.to_tuple/1) |> List.to_tuple(), Enum.max(numbers) + 1, MapSet.new(numbers)}, s}
    else
      {{31, {{0}}, 1, MapSet.new([0])}, s}
    end
    for {n, most} <- [{count, @groups}, {MapSet.size(used), @kept}], n > most, do: throw({Vole.Webp, "is a WebP file with #{n} groups of codes, and Vole reads at most #{most}"})
    # A group that no tile names is read, because the next one stands behind it, and not kept.
    {groups, s} = Enum.map_reduce(0..(count - 1), s, fn i, s ->
      kept = i in used
      {codes, s} = Enum.map_reduce([280 + if(cache > 0, do: 1 <<< cache, else: 0), 256, 256, 256, 40], s, &code(&2, &1, kept))
      {kept && List.to_tuple(codes), s}
    end)
    st = %{w: w, all: w * h, size: size, tiles: tiles, groups: List.to_tuple(groups), cache: cache > 0 && {:atomics.new(1 <<< cache, signed: false), 32 - cache}}
    {rest, acc, n} = s
    next(rest, acc, n, <<>>, 0, 0, st, %{}, [])
  end

  # One code: its lengths, and then a table with a number for each of the next bits: the symbol times 16 and the length. There is no table when the code is not `kept`.
  defp code(s, most, kept) do
    case bits(s, 1) do
      {1, s} ->
        {two, s} = bits(s, 1)
        {wide, s} = bits(s, 1)
        {a, s} = bits(s, if(wide == 1, do: 8, else: 1))
        {b, s} = if(two == 1, do: bits(s, 8), else: {a, s})
        max(a, b) < most || broken("a code has a wrong symbol")
        {table(for(symbol <- Enum.uniq([min(a, b), max(a, b)]), do: {symbol, 1})), s}
      {0, s} ->
        {n, s} = bits(s, 4)
        {lengths, s} = Enum.map_reduce(0..(n + 3), s, fn i, s -> {v, s} = bits(s, 3); {{elem(@order, i), v}, s} end)
        first = lengths |> Enum.reject(&(elem(&1, 1) == 0)) |> Enum.sort() |> table()
        {left, s} = case bits(s, 1) do
          {0, s} -> {most, s}
          {1, s} -> {n, s} = bits(s, 3); {v, s} = bits(s, 2 + 2 * n); {v + 2, s}
        end
        left > most && broken("a code has too many symbols")
        {lengths, s} = lengths(s, first, left, 0, most, 8, [])
        {kept && table(lengths), s}
    end
  end

  defp lengths(s, _, left, i, most, _, all) when left == 0 or i == most, do: {Enum.reverse(all), s}
  defp lengths(s, first, left, i, most, before, all) do
    {v, s} = symbol(s, first)
    case v do
      0 -> lengths(s, first, left - 1, i + 1, most, before, all)
      v when v < 16 -> lengths(s, first, left - 1, i + 1, most, v, [{i, v} | all])
      _ ->
        {bits, least, v} = elem({{2, 3, before}, {3, 3, 0}, {7, 11, 0}}, v - 16)
        {more, s} = bits(s, bits)
        n = more + least
        i + n > most && broken("a code has too many symbols")
        lengths(s, first, left - 1, i + n, most, before, if(v == 0, do: all, else: Enum.reduce(i..(i + n - 1), all, &[{&1, v} | &2])))
    end
  end

  defp symbol({rest, acc, n}, code) when n < 15, do: rest |> fill(acc, n) |> symbol(code)
  defp symbol({rest, acc, n}, {mask, all}) do
    case elem(all, acc &&& mask) do
      {mask, all} -> (e = elem(all, acc >>> @look &&& mask); {e >>> 4, {rest, acc >>> (e &&& 15), n - (e &&& 15)}})
      e -> {e >>> 4, {rest, acc >>> (e &&& 15), n - (e &&& 15)}}
    end
  end

  # `lengths` has `{symbol, length}` in the order of the symbols. A single symbol needs no bits.
  defp table([]), do: broken("a code has no symbols")
  defp table([{symbol, _}]), do: {0, {symbol <<< 4}}
  defp table(lengths) do
    long = lengths |> Enum.map(&elem(&1, 1)) |> Enum.max()
    {codes, {next, _}} = lengths |> Enum.sort_by(&elem(&1, 1)) |> Enum.map_reduce({0, 0}, fn {symbol, n}, {code, before} ->
      code = code <<< (n - before)
      {{reverse(code, n), symbol <<< 4 ||| n, n}, {code + 1, n}}
    end)
    next == 1 <<< long || broken("a code has gaps or too many symbols")
    {short, more} = Enum.split_with(codes, &(elem(&1, 2) <= @look))
    look = min(long, @look)
    seconds = for {start, all} <- Enum.group_by(more, &(elem(&1, 0) &&& (1 <<< @look) - 1)) do
      most = (all |> Enum.map(&elem(&1, 2)) |> Enum.max()) - @look
      {start, {(1 <<< most) - 1, spread(for({code, e, n} <- all, do: {code >>> @look, e, n - @look}), most)}, look}
    end
    {(1 <<< look) - 1, spread(short ++ seconds, look)}
  end
  # A code stands at each place whose lowest bits are the code.
  defp spread(codes, look), do: for({code, e, n} <- codes, high <- 0..((1 <<< (look - n)) - 1), do: {high <<< n ||| code, e}) |> List.keysort(0) |> Enum.map(&elem(&1, 1)) |> List.to_tuple()
  defp reverse(code, n), do: reverse(code, n, 0)
  defp reverse(_, 0, out), do: out
  defp reverse(code, n, out), do: reverse(code >>> 1, n - 1, out <<< 1 ||| (code &&& 1))

  ## The pixels

  # `out` is the piece that grows, `at` the count of all pixels before `out` ends, and `last` the last pixel. The loops below run up to the end of a tile or of a piece, and then come here for the next codes.
  defp next(rest, acc, n, out, at, last, st, old, all) when byte_size(out) == @piece * 4 do
    next(rest, acc, n, <<>>, at, last, st, Map.put(old, rem(div(at, @piece) - 1, @pieces), out), [out | all])
  end
  defp next(rest, acc, n, out, at, _, %{all: at}, _, all) do
    whole(rest, n)
    {IO.iodata_to_binary(Enum.reverse(all, [out])), {rest, acc, n}}
  end
  defp next(rest, acc, n, out, at, last, st, old, all) do
    {x, y} = {rem(at, st.w), div(at, st.w)}
    tile = x >>> st.size
    codes = elem(st.groups, st.tiles |> elem(y >>> st.size) |> elem(tile))
    left = min(min((tile + 1) <<< st.size, st.w) - x, @piece - div(byte_size(out), 4))
    green(rest, acc, n, out, left, last, codes, st.cache, {at + left, st, old, all})
  end

  # A symbol of the first code is green, or the length of a copy, or a place in the cache of colors.
  defp green(rest, acc, n, out, 0, last, _, _, {at, st, old, all}), do: next(rest, acc, n, out, at, last, st, old, all)
  defp green(rest, acc, n, out, left, last, codes, cache, more) when n < 15 do
    {rest, acc, n} = fill(rest, acc, n)
    green(rest, acc, n, out, left, last, codes, cache, more)
  end
  defp green(rest, acc, n, out, left, last, codes, cache, more) do
    {mask, all} = elem(codes, 0)
    e = case elem(all, acc &&& mask) do {mask, all} -> elem(all, acc >>> @look &&& mask); e -> e end
    {acc, n} = {acc >>> (e &&& 15), n - (e &&& 15)}
    cond do
      e < 256 <<< 4 -> red(rest, acc, n, out, left, e >>> 4, codes, cache, more)
      e < 280 <<< 4 -> copy(rest, acc, n, out, left, last, codes, (e >>> 4) - 256, more)
      true ->
        p = :atomics.get(elem(cache, 0), (e >>> 4) - 279)
        # Each pixel goes into the cache. Only one from an empty place, which is 0, was not at its own place before.
        p == 0 && keep(p, cache)
        green(rest, acc, n, <<out::binary, p::32>>, left - 1, p, codes, cache, more)
    end
  end
  defp red(rest, acc, n, out, left, g, codes, cache, more) when n < 15 do
    {rest, acc, n} = fill(rest, acc, n)
    red(rest, acc, n, out, left, g, codes, cache, more)
  end
  defp red(rest, acc, n, out, left, g, codes, cache, more) do
    {mask, all} = elem(codes, 1)
    e = case elem(all, acc &&& mask) do {mask, all} -> elem(all, acc >>> @look &&& mask); e -> e end
    blue(rest, acc >>> (e &&& 15), n - (e &&& 15), out, left, g <<< 16 ||| e >>> 4 <<< 24, codes, cache, more)
  end
  defp blue(rest, acc, n, out, left, p, codes, cache, more) when n < 15 do
    {rest, acc, n} = fill(rest, acc, n)
    blue(rest, acc, n, out, left, p, codes, cache, more)
  end
  defp blue(rest, acc, n, out, left, p, codes, cache, more) do
    {mask, all} = elem(codes, 2)
    e = case elem(all, acc &&& mask) do {mask, all} -> elem(all, acc >>> @look &&& mask); e -> e end
    alpha(rest, acc >>> (e &&& 15), n - (e &&& 15), out, left, p ||| e >>> 4 <<< 8, codes, cache, more)
  end
  defp alpha(rest, acc, n, out, left, p, codes, cache, more) when n < 15 do
    {rest, acc, n} = fill(rest, acc, n)
    alpha(rest, acc, n, out, left, p, codes, cache, more)
  end
  defp alpha(rest, acc, n, out, left, p, codes, cache, more) do
    {mask, all} = elem(codes, 3)
    e = case elem(all, acc &&& mask) do {mask, all} -> elem(all, acc >>> @look &&& mask); e -> e end
    p = p ||| e >>> 4
    cache && keep(p, cache)
    green(rest, acc >>> (e &&& 15), n - (e &&& 15), <<out::binary, p::32>>, left - 1, p, codes, cache, more)
  end

  # The place is the highest bits of alpha, red, green, blue times 0x1E35A7BD. The two halves are multiplied alone, so no number needs more than a machine word.
  defp keep(p, {all, down}) do
    v = p >>> 8 ||| (p &&& 255) <<< 24
    :atomics.put(all, (((((v >>> 16) * 0x1E35A7BD &&& 0xFFFF) <<< 16) + (v &&& 0xFFFF) * 0x1E35A7BD &&& 0xFFFFFFFF) >>> down) + 1, p)
  end

  defp copy(rest, acc, n, out, left, last, codes, length, {at, st, old, all}) do
    {count, s} = far({rest, acc, n}, length)
    {code, s} = symbol(s, elem(codes, 4))
    {far, {rest, acc, n}} = far(s, code)
    far = if far > 120 do
      far - 120
    else
      {x, y} = elem(Tables.near(), far - 1)
      max(x + y * st.w, 1)
    end
    at = at - left
    if(far > at or count > st.all - at, do: broken("a copy goes over the edge"))
    {out, old, all} = copies(out, at, far, count, last, st.cache, old, all)
    at = at + count
    <<last::32>> = binary_part(out, byte_size(out) - 4, 4)
    next(rest, acc, n, out, at, last, st, old, all)
  end
  defp far(s, code) when code < 4, do: {code + 1, s}
  defp far(s, code) do
    more = (code - 2) >>> 1
    {v, s} = bits(s, more)
    {((2 + (code &&& 1)) <<< more) + v + 1, s}
  end

  # Up to the end of a piece at once, of the one that grows and of the one that is read. `out` is not empty after it, and it can be full.
  defp copies(out, _, _, 0, _, _, old, all), do: {out, old, all}
  defp copies(out, at, far, count, last, cache, old, all) when byte_size(out) == @piece * 4 do
    copies(<<>>, at, far, count, last, cache, Map.put(old, rem(div(at, @piece) - 1, @pieces), out), [out | all])
  end
  defp copies(out, at, 1, count, last, cache, old, all) do
    n = min(count, @piece - div(byte_size(out), 4))
    cache && keep(last, cache)
    copies(<<out::binary, :binary.copy(<<last::32>>, n)::binary>>, at + n, 1, count - n, last, cache, old, all)
  end
  defp copies(out, at, far, count, last, cache, old, all) do
    {from, room} = {at - far, @piece - div(byte_size(out), 4)}
    {piece, x} = {div(from, @piece), rem(from, @piece)}
    n = min(min(count, far), min(room, @piece - x))
    part = binary_part(if(piece == div(at, @piece), do: out, else: Map.fetch!(old, rem(piece, @pieces))), x * 4, n * 4)
    cache && for(<<p::32 <- part>>, do: keep(p, cache))
    copies(<<out::binary, part::binary>>, at + n, far, count - n, last, cache, old, all)
  end

  ## The way back to the first pixels

  defp back(pixels, [], _), do: pixels
  defp back(pixels, [{:green, w} | more], h), do: pixels |> each(w, fn row, _ -> greens(row, <<>>) end) |> back(more, h)
  defp back(pixels, [{:colors, w, all} | more], h) do
    pixels |> each(div(byte_size(pixels), h * 4), fn row, _ -> binary_part(for(<<_, v, _::16 <- row>>, into: <<>>, do: elem(all, v)), 0, w * 4) end) |> back(more, h)
  end
  defp back(pixels, [{:cross, w, size, tiles} | more], h) do
    pixels |> each(w, fn row, y -> crossed(row, elem(tiles, y >>> size), 1 <<< size, <<>>) end) |> back(more, h)
  end
  defp back(pixels, [{:near, w, size, tiles} | more], h) do
    {rows, _} = for(<<row::binary-size(^w * 4) <- pixels>>, do: row) |> Enum.with_index() |> Enum.map_reduce(nil, fn
      {<<p::32, row::binary>>, 0}, _ ->
        p = add(p, 255)
        row = [p | first(row, p)]
        {packed(row, <<>>), row}
      {<<p::32, row::binary>>, y}, [up | above] ->
        p = add(p, up)
        [t | above] = above ++ [p]
        row = [p | near(row, above, elem(tiles, y >>> size), 1 <<< size, p, up, t)]
        {packed(row, <<>>), row}
    end)
    rows |> IO.iodata_to_binary() |> back(more, h)
  end

  # Rows that need no other row, in more than one process.
  defp each(pixels, w, fun) do
    size = max(div(65_536, w), 1)
    part = size * w * 4
    0..(div(byte_size(pixels) - 1, part)) |> Task.async_stream(fn i ->
      rows = binary_part(pixels, i * part, min(part, byte_size(pixels) - i * part))
      for({row, y} <- Enum.with_index(for(<<row::binary-size(^w * 4) <- rows>>, do: row), i * size), do: fun.(row, y)) |> IO.iodata_to_binary()
    end, max_concurrency: min(System.schedulers_online(), 8), timeout: :infinity) |> Enum.map(fn {:ok, part} -> part end) |> IO.iodata_to_binary()
  end

  defp greens(<<p::32, row::binary>>, out), do: greens(row, <<out::binary, add(p, (p >>> 16 &&& 255) * 0x01000100)::32>>)
  defp greens(<<>>, out), do: out

  # Red and blue have a part of green and of red in them, with other parts for each tile.
  defp crossed(<<>>, _, _, out), do: out
  defp crossed(row, [p | tiles], wide, out) do
    <<red::signed-8, green::signed-8, blue::signed-8, _>> = <<p::32>>
    {tile, row} = cut(row, wide * 4)
    crossed(row, tiles, wide, for(<<r, g, b, a <- tile>>, s = signed(g), r = (r + ((blue * s) >>> 5)) &&& 255, into: out, do: <<r, g, b + ((green * s) >>> 5) + ((red * signed(r)) >>> 5), a>>))
  end
  defp cut(row, n) when byte_size(row) <= n, do: {row, <<>>}
  defp cut(row, n), do: (<<a::binary-size(^n), b::binary>> = row; {a, b})
  defp signed(v) when v < 128, do: v
  defp signed(v), do: v - 256

  # Each pixel is the step from what its neighbours say. The first row knows only the pixel on the left.
  # The row above and the new one are lists, because a loop that reads two binaries and writes a third one takes several times as long.
  defp first(<<p::32, row::binary>>, left), do: (p = add(p, left); [p | first(row, p)])
  defp first(<<>>, _), do: []
  # The first pixel of a row is done, so the first tile has one less.
  defp near(row, above, [p | tiles], wide, left, corner, top), do: near(p >>> 16 &&& 15, row, above, wide - 1, left, corner, top, tiles, wide)
  defp near(_, <<>>, _, _, _, _, _, _, _), do: []
  defp near(_, row, above, 0, left, corner, top, [p | tiles], wide), do: near(p >>> 16 &&& 15, row, above, wide, left, corner, top, tiles, wide)
  for {way, value} <- [{1, "l"}, {2, "t"}, {3, "r"}, {4, "c"}, {5, "half(half(l, r), t)"}, {6, "half(l, c)"}, {7, "half(l, t)"}, {8, "half(c, t)"}, {9, "half(t, r)"},
                       {10, "half(half(l, c), half(t, r))"}, {11, "pick(l, t, c)"}, {12, "full(l, t, c)"}, {13, "more(half(l, t), c)"}, {"_", "255"}], value = Code.string_to_quoted!(value) do
    # `l` is the pixel on the left, `t` the one above, `c` and `r` those beside `t`.
    defp near(unquote(if(way == "_", do: quote(do: _), else: way)) = way, <<p::32, row::binary>>, [r | above], n, l, c, t, tiles, wide) do
      _ = {l, r, c}
      p = add(p, unquote(value))
      [p | near(way, row, above, n - 1, p, t, r, tiles, wide)]
    end
  end
  defp packed([a, b, c, d | row], out), do: packed(row, <<out::binary, a::32, b::32, c::32, d::32>>)
  defp packed([a | row], out), do: packed(row, <<out::binary, a::32>>)
  defp packed([], out), do: out

  @compile {:inline, signed: 1, keep: 2, byte: 1, lane: 4, apart: 2, further: 3}
  defp pick(l, t, c), do: if(apart(l, c) <= apart(t, c), do: t, else: l)
  defp apart(a, b), do: abs((a >>> 24) - (b >>> 24)) + abs((a >>> 16 &&& 255) - (b >>> 16 &&& 255)) + abs((a >>> 8 &&& 255) - (b >>> 8 &&& 255)) + abs((a &&& 255) - (b &&& 255))
  defp full(l, t, c) when t == c, do: l
  defp full(l, t, c) when l == c, do: t
  defp full(l, t, c), do: lane(l, t, c, 24) ||| lane(l, t, c, 16) ||| lane(l, t, c, 8) ||| lane(l, t, c, 0)
  defp lane(l, t, c, at), do: byte((l >>> at &&& 255) + (t >>> at &&& 255) - (c >>> at &&& 255)) <<< at
  defp more(a, c) when a == c, do: a
  defp more(a, c), do: further(a, c, 24) ||| further(a, c, 16) ||| further(a, c, 8) ||| further(a, c, 0)
  defp further(a, c, at), do: (a = a >>> at &&& 255; byte(a + div(a - (c >>> at &&& 255), 2)) <<< at)
  defp byte(v), do: v |> max(0) |> min(255)
end
