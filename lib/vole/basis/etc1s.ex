defmodule Vole.Basis.Etc1s do
  @moduledoc false
  # ETC1S of Basis Universal, packed with BasisLZ: to blocks of BC7 or to plain pixels. The rules are those of the appendixes C and D of the KTX File Format Specification 2.0.
  # A file has a book of ends (a color and one of eight intensities) and a book of selectors (2 bits for each of 16 pixels), and a block is a number in each. A picture with alpha has a second slice of blocks, and its green is the alpha.
  # The numbers in a block depend on those before it, so a slice goes from its start to its end in one task.
  # `rest, buf, n` is the place in the bits: the bytes that are left, and `n` bits in the small number `buf`, the next one the lowest.
  import Bitwise
  alias Vole.Ktx2

  # What the selectors 1 and 0 take from a color, and 2 and 3 add to it.
  @steps {{2, 8}, {5, 17}, {9, 29}, {13, 42}, {18, 60}, {24, 80}, {33, 106}, {47, 183}}
  @order [17, 18, 19, 20, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15, 16]
  # No end has this number, because a file has at most 65535.
  @none 0xFFFF

  # The weights of BC7 with 4 and with 2 bits, and the nearest one for each of 0 to 64.
  @w4 {0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64}
  @w2 {0, 21, 43, 64}
  near = fn w -> for(at <- 0..64, do: Enum.min_by(0..(tuple_size(w) - 1), &abs(elem(w, &1) - at))) |> List.to_tuple() end
  @near4 near.(@w4)
  @near2 near.(@w2)
  # The four colors of an intensity do not lie on weights of BC7 when its ends are the outer two. So the ends go further out: `{out, i, j}` has the smallest error, with the weight i for the outer color and j for the inner one.
  @wide (for {inner, outer} <- Tuple.to_list(@steps) do
    all = for out <- outer..(outer * 2), i <- 0..6, j <- (i + 1)..7 do
      far = fn i, want -> (out * (32 - elem(@w4, i)) / 32 - want) ** 2 end
      {far.(i, outer) + far.(j, inner), {out, i, j}}
    end
    all |> Enum.min() |> elem(1)
  end) |> List.to_tuple()
  # Which of the 4 pixels in a byte of selectors have the selector 1, 2 and 3, as a 1 in each 4 bits.
  @spread (for byte <- 0..255 do
    for(k <- 1..3, do: Enum.sum(for(i <- 0..3, (byte >>> (2 * i) &&& 3) == k, do: 1 <<< (4 * i)))) |> List.to_tuple()
  end) |> List.to_tuple()

  @doc "The levels as BC7, or as RGBA rows for `:pixels`. `levels` has `{bytes, {width, height}}` for each one, and `global` is the global data of the file."
  def read(global, levels, alpha, to) do
    size = 20 * length(levels)
    case global do
      <<ends::little-16, sels::little-16, en::little-32, sn::little-32, tn::little-32, 0::32, places::binary-size(^size), e::binary-size(en), s::binary-size(sn), t::binary-size(tn)>> when ends > 0 and sels > 0 ->
        book = book(to, alpha, ends(e, ends), selectors(s, sels))
        tables = tables(t, ends, sels)
        # Each number is checked here, so a broken file ends before a task starts.
        jobs = for {<<flags::little-32, at::little-32, n::little-32, a::little-32, an::little-32>>, {bytes, size}} <- Enum.zip(for(<<p::binary-20 <- places>>, do: p), levels) do
          (flags &&& 2) == 0 || Ktx2.wrong("is a video (it has P frames), and Vole takes one picture")
          alpha or {a, an} == {0, 0} || Ktx2.broken("it has alpha that its data format descriptor does not name")
          {size, cut(bytes, at, n), if(alpha, do: cut(bytes, a, an))}
        end
        # The first level is larger than all others together, and each task gets a copy of the books.
        jobs |> Task.async_stream(&level(&1, tables, book), timeout: :infinity, max_concurrency: 2) |> Enum.map(fn {:ok, {Ktx2, _} = why} -> throw(why); {:ok, level} -> level end)
      _ -> Ktx2.broken("its global data is wrong")
    end
  end

  defp cut(bytes, at, n) when n > 0 and at + n <= byte_size(bytes), do: binary_part(bytes, at, n)
  defp cut(_, _, _), do: Ktx2.broken("a slice is not in its level")

  defp level({{w, h} = size, color, alpha}, tables, {to, book}) do
    blocks = {div(w + 3, 4), div(h + 3, 4)}
    color = slice(color, blocks, tables)
    to.(color, alpha && slice(alpha, blocks, tables), size, book)
  catch
    # A throw does not leave a task.
    {Ktx2, _} = why -> why
  end

  # --- bits and codes ---

  # A code has at most 16 bits. The zeros after the data are more than one can take, so to be out of them is to be out of the data.
  @compile {:inline, fill: 3, bits: 4, code: 4}
  defp fill(rest, buf, n) when n >= 16, do: {rest, buf, n}
  defp fill(<<v::little-32, rest::binary>>, buf, n), do: {rest, v <<< n ||| buf, n + 32}
  defp fill(_, _, _), do: early()
  defp bits(k, rest, buf, n) do
    {rest, buf, n} = fill(rest, buf, n)
    {buf &&& (1 <<< k) - 1, rest, buf >>> k, n - k}
  end
  # A table has each number of its longest code, with the symbol and the length of the code that starts so.
  defp code(table, rest, buf, n) do
    {rest, buf, n} = fill(rest, buf, n)
    one = elem(table, buf &&& tuple_size(table) - 1)
    {one >>> 5, rest, buf >>> (one &&& 31), n - (one &&& 31)}
  end
  defp early, do: Ktx2.broken("its data ends too early")

  defp zeros(data), do: 32 + 8 * rem(4 - rem(byte_size(data), 4), 4)
  defp padded(data), do: <<data::binary, 0::size(zeros(data))>>
  defp ended!(data, rest, n), do: bit_size(rest) + n >= zeros(data) || early()

  # Chunks of k bits, each with one more that says if another one comes.
  defp chunks(k, rest, buf, n, v \\ 0, at \\ 0) do
    {c, rest, buf, n} = bits(k + 1, rest, buf, n)
    v = v ||| (c &&& (1 <<< k) - 1) <<< at
    cond do c >>> k == 0 -> {v, rest, buf, n}; at + k < 32 -> chunks(k, rest, buf, n, v, at + k); true -> Ktx2.broken("a run in it has no end") end
  end

  # A table of codes: the lengths of the codes, packed with codes of their own.
  defp table(rest, buf, n) do
    {total, rest, buf, n} = bits(14, rest, buf, n)
    {many, rest, buf, n} = bits(5, rest, buf, n)
    total > 0 and many in 1..21 || Ktx2.broken("a table of its codes is empty")
    {short, {rest, buf, n}} = Enum.map_reduce(Enum.take(@order, many), {rest, buf, n}, fn sym, {rest, buf, n} -> ({l, rest, buf, n} = bits(3, rest, buf, n); {{l, sym}, {rest, buf, n}}) end)
    {lengths, rest, buf, n} = lengths(total, [], codes(short), rest, buf, n)
    {codes(Enum.zip(lengths, 0..(total - 1))), rest, buf, n}
  end
  defp lengths(0, all, _, rest, buf, n), do: {Enum.reverse(all), rest, buf, n}
  defp lengths(left, all, table, rest, buf, n) do
    {sym, rest, buf, n} = code(table, rest, buf, n)
    {length, k, least} = case {sym, all} do {17, _} -> {0, 3, 3}; {18, _} -> {0, 7, 11}; {19, [l | _]} when l > 0 -> {l, 2, 3}; {20, [l | _]} when l > 0 -> {l, 7, 7}; {l, _} when l <= 16 -> {l, 0, 1}; _ -> wrong_codes() end
    {more, rest, buf, n} = bits(k, rest, buf, n)
    least + more <= left || wrong_codes()
    lengths(left - least - more, List.duplicate(length, least + more) ++ all, table, rest, buf, n)
  end
  defp wrong_codes, do: Ktx2.broken("a table of its codes is wrong")

  # From `{length, symbol}` for each one. A short code fills all places that start with it, so the places are full or the lengths are wrong. Only a single code can leave some empty.
  defp codes(all) do
    all = all |> Enum.filter(&(elem(&1, 0) > 0)) |> Enum.sort()
    long = all |> List.last({0, 0}) |> elem(0)
    places = 1 <<< long
    all = case all do
      [{l, sym}] -> List.duplicate(sym <<< 5 ||| l, places)
      _ -> (all != [] and Enum.sum_by(all, fn {l, _} -> places >>> l end) == places || wrong_codes(); Enum.flat_map(all, fn {l, sym} -> List.duplicate(sym <<< 5 ||| l, places >>> l) end))
    end |> List.to_tuple()
    # The first bit of a code is its highest one, and the lowest one in the data.
    turned = Enum.reduce(1..long, [0], fn _, some -> for(i <- some, do: 2 * i) ++ for(i <- some, do: 2 * i + 1) end)
    List.to_tuple(for i <- turned, do: elem(all, i))
  end
  defp many_tables(many, rest, buf, n), do: Enum.map_reduce(1..many, {rest, buf, n}, fn _, {rest, buf, n} -> ({t, rest, buf, n} = table(rest, buf, n); {t, {rest, buf, n}}) end)

  # --- the global data ---

  # `{r, g, b, intensity}` with 5 bits for a color.
  defp ends(data, count) do
    {[low, middle, high, steps], {rest, buf, n}} = many_tables(4, padded(data), 0, 0)
    {gray, rest, buf, n} = bits(1, rest, buf, n)
    # The table depends on the value before.
    near = List.to_tuple(for v <- 0..31, do: if(v < 10, do: low, else: if(v < 22, do: middle, else: high)))
    next = fn v, rest, buf, n -> ({d, rest, buf, n} = code(elem(near, v), rest, buf, n); {v + d &&& 31, rest, buf, n}) end
    {all, {_, rest, buf, n}} = Enum.map_reduce(1..count, {{16, 16, 16, 0}, rest, buf, n}, fn _, {{r, g, b, i}, rest, buf, n} ->
      {d, rest, buf, n} = code(steps, rest, buf, n)
      {r, rest, buf, n} = next.(r, rest, buf, n)
      {g, rest, buf, n} = if gray == 1, do: {r, rest, buf, n}, else: next.(g, rest, buf, n)
      {b, rest, buf, n} = if gray == 1, do: {r, rest, buf, n}, else: next.(b, rest, buf, n)
      one = {r, g, b, i + d &&& 7}
      {one, {one, rest, buf, n}}
    end)
    _ = buf
    ended!(data, rest, n)
    all
  end

  # The selectors of a block as one number, with the first pixel in the lowest 2 bits.
  defp selectors(data, count) do
    {plain, rest, buf, n} = bits(3, padded(data), 0, 0)
    {table, rest, buf, n} = case plain do 0 -> table(rest, buf, n); 4 -> {nil, rest, buf, n}; _ -> Ktx2.broken("its book of selectors is of a kind that does not exist") end
    byte = fn table, {rest, buf, n} -> ({v, rest, buf, n} = if(table, do: code(table, rest, buf, n), else: bits(8, rest, buf, n)); v < 256 || wrong_codes(); {v, {rest, buf, n}}) end
    {all, {_, {rest, _, n}}} = Enum.map_reduce(1..count, {nil, {rest, buf, n}}, fn _, {last, at} ->
      # The first one is always plain, and each other one is the difference to the one before.
      now = last && table
      {a, at} = byte.(now, at)
      {b, at} = byte.(now, at)
      {c, at} = byte.(now, at)
      {d, at} = byte.(now, at)
      s = bxor(a ||| b <<< 8 ||| c <<< 16 ||| d <<< 24, if(now, do: last, else: 0))
      {s, {s, at}}
    end)
    ended!(data, rest, n)
    all
  end

  defp tables(data, ends, sels) do
    {[_, _, _, _] = all, {rest, buf, n}} = many_tables(4, padded(data), 0, 0)
    {size, rest, _, n} = bits(13, rest, buf, n)
    ended!(data, rest, n)
    size > 0 || Ktx2.broken("its history of selectors is empty")
    List.to_tuple(all ++ [ends, sels, size])
  end

  # --- a slice ---

  # The two numbers of each block, with 16 bits each.
  defp slice(data, {w, h}, tables) do
    last = :atomics.new(elem(tables, 6), [])
    {rows, rest, n} = rows(h, w, h, tables, last, [:binary.copy(<<@none::32>>, w)], <<>>, 0, padded(data), 0, 0, 0, 0, 0, div(elem(tables, 6), 2))
    ended!(data, rest, n)
    IO.iodata_to_binary(rows)
  end
  defp rows(0, _, _, _, _, rows, _, _, rest, _, n, _, _, _, _), do: {rows |> Enum.reverse() |> tl(), rest, n}
  defp rows(left, w, h, t, last, [above | _] = rows, pairs, e, rest, buf, n, again, pair, run, at) do
    {row, pairs, e, rest, buf, n, again, pair, run, at} = row(above, 0, w * h, t, last, pairs, <<>>, 0, e, @none, <<>>, rest, buf, n, again, pair, run, at)
    rows(left - 1, w, h, t, last, [row | rows], pairs, e, rest, buf, n, again, pair, run, at)
  end

  # `how` says for this block and the next one where its end comes from, 2 bits for each: from the left, from above, from the corner between them, or as a step from the last one.
  # One symbol has it for 2 x 2 blocks, so every second row (`pairs` is not empty) has it from the row above, which leaves it in `next`. `again` counts how often the last one, `pair`, comes again.
  # `last` has the last selectors, `at` is where the next one goes, and `run` counts how often the first of them comes again.
  defp row(<<up::16, _::16, above::binary>>, x, total, t, last, pairs, next, how, e, corner, row, rest, buf, n, again, pair, run, at) do
    {how, pairs, next, rest, buf, n, again, pair} = cond do
      (x &&& 1) == 1 -> {how, pairs, next, rest, buf, n, again, pair}
      pairs != <<>> -> (<<how, pairs::binary>> = pairs; {how, pairs, next, rest, buf, n, again, pair})
      again > 0 -> {pair, pairs, <<next::binary, pair >>> 4>>, rest, buf, n, again - 1, pair}
      true ->
        {how, rest, buf, n} = code(elem(t, 0), rest, buf, n)
        cond do
          how < 256 -> {how, pairs, <<next::binary, how >>> 4>>, rest, buf, n, 0, how}
          how == 256 -> ({more, rest, buf, n} = chunks(4, rest, buf, n); {pair, pairs, <<next::binary, pair >>> 4>>, rest, buf, n, more + 2, pair})
          true -> wrong_codes()
        end
    end
    {e, rest, buf, n} = case how &&& 3 do
      0 when x > 0 -> {e, rest, buf, n}
      0 -> {@none, rest, buf, n}
      1 -> {up, rest, buf, n}
      2 -> {corner, rest, buf, n}
      3 ->
        {step, rest, buf, n} = code(elem(t, 1), rest, buf, n)
        e = e + step
        {if(e >= elem(t, 4), do: e - elem(t, 4), else: e), rest, buf, n}
    end
    e < elem(t, 4) || Ktx2.broken("a block has a color that is not there")
    sels = elem(t, 5)
    {s, rest, buf, n, run, at} = if run > 0 do
      {:atomics.get(last, 1), rest, buf, n, run - 1, at}
    else
      {s, rest, buf, n} = code(elem(t, 2), rest, buf, n)
      i = s - sels
      cond do
        i < 0 ->
          :atomics.put(last, at + 1, s)
          {s, rest, buf, n, 0, if(at + 1 == elem(t, 6), do: div(at + 1, 2), else: at + 1)}
        i < elem(t, 6) ->
          # It changes its place with the one at half of its number.
          s = :atomics.get(last, i + 1)
          i > 0 && (:atomics.put(last, i + 1, :atomics.get(last, div(i, 2) + 1)); :atomics.put(last, div(i, 2) + 1, s))
          {s, rest, buf, n, 0, at}
        i == elem(t, 6) ->
          {run, rest, buf, n} = code(elem(t, 3), rest, buf, n)
          {more, rest, buf, n} = if run == 63, do: chunks(7, rest, buf, n), else: {run, rest, buf, n}
          more + 3 <= total || Ktx2.broken("a run in it is longer than the picture")
          {:atomics.get(last, 1), rest, buf, n, more + 2, at}
        true -> Ktx2.broken("a block has selectors that are not there")
      end
    end
    row(above, x + 1, total, t, last, pairs, next, how >>> 2, e, up, <<row::binary, e::16, s::16>>, rest, buf, n, again, pair, run, at)
  end
  defp row(<<>>, _, _, _, _, _, next, _, e, _, row, rest, buf, n, again, pair, run, at), do: {row, next, e, rest, buf, n, again, pair, run, at}

  # --- the books, as each form needs them ---

  defp book(:pixels, _, ends, sels), do: {&pixels/4, {map(ends, &colors/1), List.to_tuple(sels)}}
  defp book(:bc7, alpha, ends, sels), do: {&bc7/4, {map(ends, &six/1), map(sels, &masks/1), if(alpha, do: {map(ends, &five/1), map(ends, &alpha/1)})}}
  defp map(all, fun), do: all |> Enum.map(fun) |> List.to_tuple()

  # A channel with the four selectors.
  defp channel(v, i) do
    {v, {inner, outer}} = {eight(v), elem(@steps, i)}
    {max(v - outer, 0), max(v - inner, 0), min(v + inner, 255), min(v + outer, 255)}
  end
  defp eight(v), do: v <<< 3 ||| v >>> 2

  # --- to pixels ---

  # The four colors, with 0 for alpha, and the four alphas.
  defp colors({r, g, b, i}) do
    {{r0, r1, r2, r3}, {g0, g1, g2, g3} = g, {b0, b1, b2, b3}} = {channel(r, i), channel(g, i), channel(b, i)}
    {{<<r0, g0, b0, 0>>, <<r1, g1, b1, 0>>, <<r2, g2, b2, 0>>, <<r3, g3, b3, 0>>} |> Tuple.to_list() |> Enum.map(&:binary.decode_unsigned/1) |> List.to_tuple(), g}
  end

  # shortcut: as in `Vole.Basis.Uastc.pixels/2`, an image that is 1 pixel high has all four rows of its blocks in memory at first.
  defp pixels(color, alpha, {w, h}, {ends, sels}) do
    row = div(w + 3, 4) * 4
    all = for y <- 0..(div(h + 3, 4) - 1), do: four(binary_part(color, y * row, row), if(alpha, do: binary_part(alpha, y * row, row), else: <<>>), ends, sels, w * 4, <<>>, <<>>, <<>>, <<>>)
    all |> IO.iodata_to_binary() |> binary_part(0, w * h * 4)
  end
  defp four(<<e::16, s::16, color::binary>>, alpha, ends, sels, w, a, b, c, d) do
    {{colors, _}, s} = {elem(ends, e), elem(sels, s)}
    {alphas, o, alpha} = case alpha do <<e::16, o::16, alpha::binary>> -> {elem(elem(ends, e), 1), elem(sels, o), alpha}; <<>> -> {{255, 255, 255, 255}, 0, alpha} end
    one = fn i -> elem(colors, s >>> i &&& 3) ||| elem(alphas, o >>> i &&& 3) end
    four(color, alpha, ends, sels, w, <<a::binary, one.(0)::32, one.(2)::32, one.(4)::32, one.(6)::32>>, <<b::binary, one.(8)::32, one.(10)::32, one.(12)::32, one.(14)::32>>,
      <<c::binary, one.(16)::32, one.(18)::32, one.(20)::32, one.(22)::32>>, <<d::binary, one.(24)::32, one.(26)::32, one.(28)::32, one.(30)::32>>)
  end
  defp four(<<>>, _, _, _, w, a, b, c, d), do: [binary_part(a, 0, w), binary_part(b, 0, w), binary_part(c, 0, w), binary_part(d, 0, w)]

  # --- to BC7 ---

  # The mode 6 has both ends exact but for the last bit, and 4 bits for a weight. An alpha that is not 255 needs the mode 5, with weights of its own for it.
  # The weights of a block are a sum: the weight of the selector 0 for each pixel, and for each other selector the difference to it, times the mask of its pixels. The first weight has one bit less. When it is too large, the ends change their places.
  # A block with one or two selectors has these colors as its ends, the one of its first pixel first.
  defp bc7(color, nil, _, {six, masks, _}), do: for(<<e::16, s::16 <- color>>, into: <<>>, do: block6(elem(six, e), elem(masks, s)))
  defp bc7(color, alpha, _, book), do: both(color, alpha, book, <<>>)
  defp both(<<e::16, s::16, color::binary>>, <<f::16, o::16, alpha::binary>>, {six, masks, {five, alphas}} = book, all) do
    {a, o, s} = {elem(alphas, f), elem(masks, o), elem(masks, s)}
    block = if (elem(o, 9) &&& elem(a, 6)) == 0, do: block6(elem(six, e), s), else: block5(elem(five, e), s, a, o)
    both(color, alpha, book, <<all::binary, block::binary>>)
  end
  defp both(<<>>, <<>>, _, all), do: all

  # The masks of the selectors 1, 2 and 3 with 4 bits for a pixel (each one in two halves), then with 2 bits, then which selectors are there.
  # When only one or two are there: the first one, the other one, and its masks. The first one is -1 when there are more.
  defp masks(s) do
    {{a1, a2, a3}, {b1, b2, b3}, {c1, c2, c3}, {d1, d2, d3}} = {elem(@spread, s &&& 255), elem(@spread, s >>> 8 &&& 255), elem(@spread, s >>> 16 &&& 255), elem(@spread, s >>> 24)}
    {l1, h1, l2, h2, l3, h3} = {a1 ||| b1 <<< 16, c1 ||| d1 <<< 16, a2 ||| b2 <<< 16, c2 ||| d2 <<< 16, a3 ||| b3 <<< 16, c3 ||| d3 <<< 16}
    {low, high} = {s &&& 0x55555555, s >>> 1 &&& 0x55555555}
    {m1, m2, m3} = {low - (low &&& high), high - (low &&& high), low &&& high}
    all = [{0x11111111 - l1 - l2 - l3, 0x11111111 - h1 - h2 - h3, 0x55555555 - m1 - m2 - m3}, {l1, h1, m1}, {l2, h2, m2}, {l3, h3, m3}]
    there = for {{_, _, m}, k} <- Enum.with_index(all), m > 0, do: k
    {first, other, l, h, m} = case there -- [s &&& 3] do [] -> {s &&& 3, s &&& 3, 0, 0, 0}; [k] -> {l, h, m} = Enum.at(all, k); {s &&& 3, k, l, h, m}; _ -> {-1, 0, 0, 0, 0} end
    {l1, h1, l2, h2, l3, h3, m1, m2, m3, Enum.sum_by(there, &(1 <<< &1)), first, other, l, h, m}
  end

  defp block6({i, j1, j2, j3, a, b, _}, {l1, h1, l2, h2, l3, h3, _, _, _, _, -1, _, _, _, _}) do
    low = i * 0x11111111 + j1 * l1 + j2 * l2 + j3 * l3
    high = i * 0x11111111 + j1 * h1 + j2 * h2 + j3 * h3
    if (low &&& 8) == 0, do: mode6(a, b, low, high), else: mode6(b, a, bxor(low, 0xFFFFFFFF), bxor(high, 0xFFFFFFFF))
  end
  defp block6(six, {_, _, _, _, _, _, _, _, _, _, first, other, l, h, _}) do
    colors = elem(six, 6)
    mode6(elem(colors, first), elem(colors, other), 15 * l, 15 * h)
  end
  # Black needs the last bit 0. For all others 1 is as good, and only it makes alpha 255 and not 254.
  defp mode6({r0, g0, b0}, {r1, g1, b1}, low, high) do
    {p, q} = {(r0 ||| g0 ||| b0) &&& 1, (r1 ||| g1 ||| b1) &&& 1}
    g = g1 >>> 1
    <<(64 ||| r0 >>> 1 <<< 7 ||| r1 >>> 1 <<< 14 ||| g0 >>> 1 <<< 21 ||| (g &&& 15) <<< 28)::little-32, (g >>> 4 ||| b0 >>> 1 <<< 3 ||| b1 >>> 1 <<< 10 ||| 0x3FFF <<< 17 ||| p <<< 31)::little-32,
      low + (low &&& 7) + q::little-32, high::little-32>>
  end

  # The weights of the selectors, the ends, and all four colors.
  defp six({r, g, b, i}) do
    {out, far, near} = elem(@wide, i)
    {r8, g8, b8} = {eight(r), eight(g), eight(b)}
    {colors, one, two} = between(r, g, b, i)
    if min(r8, min(g8, b8)) >= out and max(r8, max(g8, b8)) + out <= 255 do
      {far, near - far, 15 - near - far, 15 - 2 * far, {r8 - out, g8 - out, b8 - out}, {r8 + out, g8 + out, b8 + out}, colors}
    else
      # A color that reaches 0 or 255 leaves the line. Then the ends are the outer two colors, and the inner two have the nearest weight.
      {0, elem(@near4, one), elem(@near4, two), 15, elem(colors, 0), elem(colors, 3), colors}
    end
  end

  # The four colors, and where the inner two are between the others, from 0 to 64.
  defp between(r, g, b, i) do
    {{r0, r1, r2, r3}, {g0, g1, g2, g3}, {b0, b1, b2, b3}} = {channel(r, i), channel(g, i), channel(b, i)}
    {x, y, z} = {r3 - r0, g3 - g0, b3 - b0}
    at = fn r, g, b -> div(64 * ((r - r0) * x + (g - g0) * y + (b - b0) * z), x * x + y * y + z * z) end
    {{{r0, g0, b0}, {r1, g1, b1}, {r2, g2, b2}, {r3, g3, b3}}, at.(r1, g1, b1), at.(r2, g2, b2)}
  end

  # The weights of the selectors 1 and 2, and the four colors.
  defp five({r, g, b, i}) do
    {colors, one, two} = between(r, g, b, i)
    {elem(@near2, one), elem(@near2, two), colors}
  end
  # The same for alpha, and which selectors are not 255.
  defp alpha({_, g, _, i}) do
    {a0, a1, a2, a3} = channel(g, i)
    at = fn a -> elem(@near2, div(64 * (a - a0), a3 - a0)) end
    {at.(a1), at.(a2), a0, a1, a2, a3, for({a, k} <- [{a0, 1}, {a1, 2}, {a2, 4}, {a3, 8}], a < 255, reduce: 0, do: (all -> all + k))}
  end

  defp block5({i1, i2, colors}, s, {j1, j2, a0, a1, a2, a3, _}, o) do
    {k, a, b} = plane(s, i1, i2, colors)
    {l, c, d} = plane(o, j1, j2, {a0, a1, a2, a3})
    {{r0, g0, b0}, {r1, g1, b1}} = {a, b}
    ends = 32 ||| seven(r0) <<< 8 ||| seven(r1) <<< 15 ||| seven(g0) <<< 22 ||| seven(g1) <<< 29 ||| seven(b0) <<< 36 ||| seven(b1) <<< 43
    <<ends::little-32, (ends >>> 32 ||| c <<< 18 ||| (d &&& 63) <<< 26)::little-32, (d >>> 6 ||| (k &&& 0x3FFFFFFF) <<< 2)::little-32, (k >>> 30 ||| l <<< 1)::little-32>>
  end
  # The weights of a plane with 2 bits, the first one with 1, and its ends.
  defp plane({_, _, _, _, _, _, m1, m2, m3, _, -1, _, _, _, _}, i1, i2, {a, _, _, b}) do
    k = i1 * m1 + i2 * m2 + 3 * m3
    if (k &&& 2) == 0, do: {short(k), a, b}, else: {short(bxor(k, 0xFFFFFFFF)), b, a}
  end
  defp plane({_, _, _, _, _, _, _, _, _, _, first, other, _, _, m}, _, _, all), do: {short(3 * m), elem(all, first), elem(all, other)}
  defp short(k), do: k >>> 2 <<< 1 ||| (k &&& 1)
  defp seven(v), do: div(v * 127 + 127, 255)
end
