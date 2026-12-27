defmodule Vole.Webp.Lossy do
  @moduledoc false
  # The lossy pictures of WebP: one key frame of VP8, from RFC 6386.
  # Three steps work at the same time, each on a row of macroblocks (16 x 16 pixels): `parse` reads the codes, `build` makes the pixels, and `smooth` takes the edges of the blocks away. Then the colors come, in more than one process.
  import Bitwise
  alias Vole.Webp.Tables

  # How many bits a range of 0 to 255 lacks to 128.
  @lack List.to_tuple([0 | for(r <- 1..255, do: 8 - length(Integer.digits(r, 2)))])
  # How many rows a step can be ahead of the next one.
  @ahead 4

  @doc "The size of a picture from its first 10 bytes."
  def size(<<a::little-24, 0x9D, 0x01, 0x2A, w::little-16, h::little-16, _::binary>>) do
    {w, h} = {w &&& 0x3FFF, h &&& 0x3FFF}
    if((a &&& 1) == 1 or (a >>> 1 &&& 7) > 3 or (a >>> 4 &&& 1) == 0 or w == 0 or h == 0, do: broken("its frame is wrong"), else: {w, h})
  end
  def size(_), do: broken("its frame is wrong")

  @doc "The pixels of a picture of `w` x `h`. `alpha` has a byte for each pixel, or is nil."
  def read(<<a::little-24, _::binary-7, data::binary>>, w, h, alpha) do
    n = a >>> 5
    byte_size(data) >= n || early()
    <<first::binary-size(^n), rest::binary>> = data
    {f, s} = first |> open() |> head()
    f = Map.merge(f, %{wide: up(w, 16), high: up(h, 16), parts: rest |> parts(f.count) |> List.to_tuple()})
    planes = f |> parse(s) |> ahead() |> build(f) |> ahead() |> smooth(f) |> Enum.reduce({<<>>, <<>>, <<>>}, fn {a, b, c}, {y, u, v} -> {<<y::binary, a::binary>>, <<u::binary, b::binary>>, <<v::binary, c::binary>>} end)
    colors(planes, f.wide * 16, w, h, alpha)
  end

  defp up(a, b), do: div(a + b - 1, b)
  defp broken(why), do: throw({Vole.Webp, "is a broken WebP file: #{why}"})
  defp early, do: broken("it ends too early")

  # The items of a stream, made by a process of its own that is a few items ahead.
  defp ahead(stream) do
    Stream.resource(fn ->
      {me, ref} = {self(), make_ref()}
      {pid, watch} = spawn_monitor(fn ->
        # It ends with the process that reads, also when that one is killed.
        watch = Process.monitor(me)
        wait = fn -> receive do {^ref, :more} -> :ok; {:DOWN, ^watch, _, _, _} -> exit(:normal) end end
        last = try do
          Enum.each(stream, fn item -> wait.(); send(me, {ref, :item, item}) end)
          :done
        catch
          kind, why -> {kind, why}
        end
        send(me, {ref, last})
      end)
      for _ <- 1..@ahead, do: send(pid, {ref, :more})
      {pid, watch, ref}
    end, fn {pid, watch, ref} = s ->
      receive do
        {^ref, :item, item} -> send(pid, {ref, :more}); {[item], s}
        {^ref, :done} -> {:halt, s}
        {^ref, {kind, why}} -> :erlang.raise(kind, why, [])
        # It goes back for the function below, which waits for it too.
        {:DOWN, ^watch, _, _, why} = down -> send(self(), down); exit(why)
      end
    end, fn {pid, watch, ref} ->
      Process.exit(pid, :kill)
      receive do {:DOWN, ^watch, _, _, _} -> :ok after 5000 -> :ok end
      flush(ref)
    end)
  end
  defp flush(ref), do: (receive do {^ref, _} -> flush(ref); {^ref, _, _} -> flush(ref) after 0 -> :ok end)

  ## The bits. Each comes with how likely a 0 is, from 1 to 255. The state is the bytes that are left, the value, the range from 128 to 255, and how many bits of the value are below the 8 that count.

  defp open(data), do: fill(data, 0, 255, -8)

  defp fill(<<x::32, rest::binary>>, v, r, n), do: {rest, v <<< 32 ||| x, r, n + 32}
  # The reader looks further than the data goes, so zeros come behind it, and then the first element counts them. The last bit of a whole file can shift up to 7 of them in.
  defp fill(rest, v, r, n) when is_binary(rest), do: (size = bit_size(rest); <<x::size(^size)>> = rest; {32 - size, v <<< 32 ||| x <<< (32 - size), r, n + 32})
  defp fill(zeros, v, r, n), do: (whole({zeros, v, r, n}); {zeros + 32, v <<< 32, r, n + 32})
  defp whole({zeros, _, _, n}), do: is_integer(zeros) and n < zeros - 7 and early()

  # The code for one bit: it changes `v`, `r` and `n` of the caller.
  defmacrop bit(likely, no, yes) do
    quote do
      split = 1 + (((var!(r) - 1) * unquote(likely)) >>> 8)
      at = split <<< var!(n)
      if var!(v) < at do
        lack = elem(@lack, split)
        {var!(r), var!(n)} = {split <<< lack, var!(n) - lack}
        unquote(no)
      else
        {var!(v), range} = {var!(v) - at, var!(r) - split}
        lack = elem(@lack, range)
        {var!(r), var!(n)} = {range <<< lack, var!(n) - lack}
        unquote(yes)
      end
    end
  end

  defp get({rest, v, r, n}, likely) when n < 0, do: rest |> fill(v, r, n) |> get(likely)
  defp get({rest, v, r, n}, likely), do: bit(likely, {0, {rest, v, r, n}}, {1, {rest, v, r, n}})
  defp number(s, count), do: Enum.reduce(1..count, {0, s}, fn _, {all, s} -> ({b, s} = get(s, 128); {all * 2 + b, s}) end)
  defp signed(s, count), do: (({v, s} = number(s, count)); {b, s} = get(s, 128); {if(b == 1, do: -v, else: v), s})
  # A number that is only there after a 1.
  defp maybe(s, other, fun), do: (case get(s, 128) do {1, s} -> fun.(s); {0, s} -> {other, s} end)

  ## The head of the frame

  defp head(s) do
    {_, s} = number(s, 2)
    {on, s} = get(s, 128)
    {segments, s} = if(on == 1, do: segments(s), else: {%{map: nil, exact: 0, q: [0, 0, 0, 0], level: [0, 0, 0, 0]}, s})
    {simple, s} = get(s, 128)
    {level, s} = number(s, 6)
    {sharp, s} = number(s, 3)
    {more, s} = maybe(s, {0, 0}, fn s ->
      {all, s} = maybe(s, List.duplicate(0, 8), fn s -> Enum.map_reduce(1..8, s, fn _, s -> maybe(s, 0, &signed(&1, 6)) end) end)
      {{hd(all), Enum.at(all, 4)}, s}
    end)
    {count, s} = number(s, 2)
    {q, s} = number(s, 7)
    {[y1, y2, y2_more, c, c_more], s} = Enum.map_reduce(1..5, s, fn _, s -> maybe(s, 0, &signed(&1, 4)) end)
    {_, s} = get(s, 128)
    {likely, s} = Enum.zip(Tables.likely(), Tables.changed()) |> Enum.map_reduce(s, fn {p, changed}, s -> (case get(s, changed) do {0, s} -> {p, s}; {1, s} -> number(s, 8) end) end)
    {skip, s} = maybe(s, nil, &number(&1, 8))
    at = fn table, q, most -> elem(table, q |> max(0) |> min(most)) end
    steps = for own <- segments.q do
      q = if(segments.exact == 1, do: own, else: q + own)
      {at.(Tables.dc(), q + y1, 127), at.(Tables.ac(), q, 127), at.(Tables.dc(), q + y2, 127) * 2, max(div(at.(Tables.ac(), q + y2_more, 127) * 155, 100), 8), at.(Tables.dc(), q + c, 117), at.(Tables.ac(), q + c_more, 127)}
    end
    edges = for own <- segments.level, do: (own = if(segments.exact == 1, do: own, else: level + own); {edge(own + elem(more, 0), sharp), edge(own + elem(more, 0) + elem(more, 1), sharp)})
    {%{map: segments.map, count: 1 <<< count, likely: likely(likely), skip: skip, steps: List.to_tuple(steps), edges: List.to_tuple(edges), filter: cond do level == 0 -> nil; simple == 1 -> :simple; true -> :normal end}, s}
  end

  defp segments(s) do
    {map, s} = get(s, 128)
    {{exact, q, level}, s} = maybe(s, {0, [0, 0, 0, 0], [0, 0, 0, 0]}, fn s ->
      {exact, s} = get(s, 128)
      {q, s} = Enum.map_reduce(1..4, s, fn _, s -> maybe(s, 0, &signed(&1, 7)) end)
      {level, s} = Enum.map_reduce(1..4, s, fn _, s -> maybe(s, 0, &signed(&1, 6)) end)
      {{exact, q, level}, s}
    end)
    {map, s} = if(map == 1, do: Enum.map_reduce(1..3, s, fn _, s -> maybe(s, 255, &number(&1, 8)) end), else: {nil, s})
    {%{map: map && List.to_tuple(map), exact: exact, q: q, level: level}, s}
  end

  # What an edge needs to be smooth: the limit of its step, the one of the steps beside it, and where an edge counts as sharp. Nil leaves it.
  defp edge(level, sharp) do
    level = level |> max(0) |> min(63)
    inner = max(if(sharp > 0, do: min(level >>> if(sharp > 4, do: 2, else: 1), 9 - sharp), else: level), 1)
    if(level > 0, do: {2 * level + inner, inner, cond do level >= 40 -> 2; level >= 15 -> 1; true -> 0 end})
  end

  # For each kind of block and each of its 16 places the steps for the three neighbours. The place 16 ends a block.
  defp likely(all) do
    for kind <- all |> Enum.chunk_every(11) |> Enum.map(&List.to_tuple/1) |> Enum.chunk_every(3) |> Enum.map(&List.to_tuple/1) |> Enum.chunk_every(8) do
      List.to_tuple(for(band <- [0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7], do: Enum.at(kind, band)) ++ [nil])
    end |> List.to_tuple()
  end

  defp parts(data, count) do
    n = 3 * (count - 1)
    byte_size(data) >= n || early()
    <<sizes::binary-size(^n), data::binary>> = data
    # The last part goes up to the end.
    {all, last} = for(<<n::little-24 <- sizes>>, do: n) |> Enum.map_reduce(data, fn n, data -> (n <= byte_size(data) || early(); <<part::binary-size(^n), data::binary>> = data; {part, data}) end)
    Enum.map(all ++ [last], &open/1)
  end

  ## The codes

  # A row is a list of macroblocks: `{ways, edges, luma, blue, red}`. The ways are one number, or 16 for the small blocks, and the one of the colors.
  # A block is 0 for nothing, a number when it has only the first one, or `{first, others}` with 16 bits for each number in the order of the file.
  defp parse(f, s) do
    above = List.duplicate({{0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0}, {0, 0}, 0}, f.wide)
    Stream.unfold({0, s, f.parts, above}, fn
      {y, _, _, _} when y == f.high -> nil
      {y, s, parts, above} ->
        i = rem(y, f.count)
        {row, above, s, bits} = row(above, {{0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0}, {0, 0}, 0}, s, elem(parts, i), f, [], [])
        whole(s)
        whole(bits)
        {row, {y + 1, s, put_elem(parts, i, bits), above}}
    end)
  end

  # Above and on the left count the ways of the small blocks, and which blocks had numbers: luma, blue, red, and the block of first numbers.
  defp row([], _, s, bits, _, out, above), do: {Enum.reverse(out), Enum.reverse(above), s, bits}
  defp row([up | more], left, s, bits, f, out, above) do
    {segment, s} = if f.map do
      case get(s, elem(f.map, 0)) do {0, s} -> get(s, elem(f.map, 1)); {1, s} -> ({b, s} = get(s, elem(f.map, 2)); {b + 2, s}) end
    else
      {0, s}
    end
    {skip, s} = if(f.skip, do: get(s, f.skip), else: {0, s})
    {{ys, small_up, small_left}, s} = case get(s, 145) do
      {0, s} -> small(elem(up, 0), elem(left, 0), s)
      {1, s} ->
        {way, s} = case get(s, 156) do {0, s} -> ({b, s} = get(s, 163); {b * 2, s}); {1, s} -> ({b, s} = get(s, 128); {3 - b * 2, s}) end
        {{way, {way, way, way, way}, {way, way, way, way}}, s}
    end
    {cs, s} = case get(s, 142) do {0, s} -> {0, s}; {1, s} -> (case get(s, 114) do {0, s} -> {2, s}; {1, s} -> ({b, s} = get(s, 183); {3 - b * 2, s}) end) end
    edges = f.filter && elem(elem(f.edges, segment), if(is_tuple(ys), do: 1, else: 0))
    if skip == 1 do
      # The block of first numbers keeps its neighbours when the macroblock has none.
      none = fn {_, _, _, _, first}, ways -> {ways, {0, 0, 0, 0}, {0, 0}, {0, 0}, if(is_tuple(ys), do: first, else: 0)} end
      row(more, none.(left, small_left), s, bits, f, [{ys, cs, edges && {edges, is_tuple(ys)}, nil, nil, nil} | out], [none.(up, small_up) | above])
    else
      {y1, y1_more, y2, y2_more, c, c_more} = elem(f.steps, segment)
      {_, up_y, up_b, up_r, up_first} = up
      {_, left_y, left_b, left_r, left_first} = left
      {firsts, kind, up_first, left_first, bits} = if is_tuple(ys) do
        {nil, 3, up_first, left_first, bits}
      else
        {block, bits} = codes(bits, elem(f.likely, 1), 0, up_first + left_first, y2, y2_more)
        on = if(block == <<>>, do: 0, else: 1)
        {firsts(block), 0, on, on, bits}
      end
      {luma, up_y, left_y, bits} = blocks(bits, elem(f.likely, kind), firsts, up_y, left_y, y1, y1_more)
      {blue, up_b, left_b, bits} = blocks(bits, elem(f.likely, 2), nil, up_b, left_b, c, c_more)
      {red, up_r, left_r, bits} = blocks(bits, elem(f.likely, 2), nil, up_r, left_r, c, c_more)
      full = is_tuple(ys) or Enum.any?(luma, & &1 != 0) or Enum.any?(blue, & &1 != 0) or Enum.any?(red, & &1 != 0)
      row(more, {small_left, left_y, left_b, left_r, left_first}, s, bits, f, [{ys, cs, edges && {edges, full}, luma, blue, red} | out], [{small_up, up_y, up_b, up_r, up_first} | above])
    end
  end

  defp small(up, left, s) do
    {rows, {up, s}} = left |> Tuple.to_list() |> Enum.map_reduce({up, s}, fn left, {{a, b, c, d}, s} ->
      {a, s} = way(s, elem(elem(Tables.ways(), a), left))
      {b, s} = way(s, elem(elem(Tables.ways(), b), a))
      {c, s} = way(s, elem(elem(Tables.ways(), c), b))
      {d, s} = way(s, elem(elem(Tables.ways(), d), c))
      {{a, b, c, d}, {{a, b, c, d}, s}}
    end)
    {{List.to_tuple(rows), up, rows |> Enum.map(&elem(&1, 3)) |> List.to_tuple()}, s}
  end

  # The ways are 0 flat, 1 slope, 2 from above, 3 from the left, and for small blocks 4 to 9 for the slanted ones, in the order of the text.
  tree = fn tree, at -> case tree do
    n when is_integer(n) -> quote(do: {unquote(n), var!(s)})
    {i, no, yes} -> quote(do: (case get(var!(s), elem(var!(p), unquote(i))) do {0, var!(s)} -> unquote(at.(no, at)); {1, var!(s)} -> unquote(at.(yes, at)) end))
  end end
  defp way(s, p), do: unquote(tree.({0, 0, {1, 1, {2, 2, {3, {4, 3, {5, 5, 6}}, {6, 4, {7, 7, {8, 8, 9}}}}}}}, tree))

  defp blocks(bits, likely, firsts, {a, b, c, d}, left, first, more) do
    {rows, {{a, b, c, d}, bits, _}} = left |> Tuple.to_list() |> Enum.map_reduce({{a, b, c, d}, bits, firsts}, fn left, {{a, b, c, d}, bits, firsts} ->
      {dc, firsts} = if(firsts, do: Enum.split(firsts, 4), else: {[nil, nil, nil, nil], nil})
      [e, f, g, h] = dc
      {i, a, bits} = block(bits, likely, e, a + left, first, more)
      {j, b, bits} = block(bits, likely, f, b + a, first, more)
      {k, c, bits} = block(bits, likely, g, c + b, first, more)
      {l, d, bits} = block(bits, likely, h, d + c, first, more)
      {{[i, j, k, l], d}, {{a, b, c, d}, bits, firsts}}
    end)
    {Enum.flat_map(rows, &elem(&1, 0)), {a, b, c, d}, rows |> Enum.map(&elem(&1, 1)) |> List.to_tuple(), bits}
  end
  defp blocks(bits, likely, nil, {a, b}, {l, m}, first, more) do
    {i, a, bits} = block(bits, likely, nil, a + l, first, more)
    {j, b, bits} = block(bits, likely, nil, b + a, first, more)
    l = b
    {k, a, bits} = block(bits, likely, nil, a + m, first, more)
    {n, b, bits} = block(bits, likely, nil, b + a, first, more)
    {[i, j, k, n], {a, b}, {l, b}, bits}
  end

  # A block, if it has numbers, and the bits. `dc` is its first number when that comes from the block of first numbers.
  defp block(bits, likely, dc, near, first, more) do
    {out, bits} = codes(bits, likely, if(dc, do: 1, else: 0), near, first, more)
    on = if(out == <<>>, do: 0, else: 1)
    cond do
      dc && out == <<>> -> {dc, on, bits}
      dc -> {{dc, out}, on, bits}
      on == 0 -> {0, on, bits}
      true -> <<dc::signed-16, out::binary>> = out; {if(out == <<>>, do: dc, else: {dc, out}), on, bits}
    end
  end
  defp codes({rest, v, r, n}, likely, at, near, first, more) do
    # The first number has a step of its own, so it is read alone.
    q = if(at == 0, do: first, else: more)
    {rest, v, r, n, out} = numbers(rest, v, r, n, at, elem(elem(likely, at), near), likely, q, more, <<>>)
    {out, {rest, v, r, n}}
  end

  # The numbers of a block from the place `i` on. First comes a bit that ends the block, but not after a 0.
  defp numbers(rest, v, r, n, 16, _, _, _, _, out), do: {rest, v, r, n, out}
  defp numbers(rest, v, r, n, i, p, likely, q, more, out) when n < 20 do
    {rest, v, r, n} = fill(rest, v, r, n)
    numbers(rest, v, r, n, i, p, likely, q, more, out)
  end
  defp numbers(rest, v, r, n, i, p, likely, q, more, out) do
    bit(elem(p, 0), {rest, v, r, n, out},
      bit(elem(p, 1), zeros(rest, v, r, n, i + 1, likely, more, <<out::binary, 0::16>>),
        bit(elem(p, 2), sign(rest, v, r, n, i, 1, 1, likely, q, more, out), large(rest, v, r, n, i, p, likely, q, more, out))))
  end
  defp zeros(rest, v, r, n, 16, _, _, out), do: {rest, v, r, n, out}
  defp zeros(rest, v, r, n, i, likely, more, out) when n < 20 do
    {rest, v, r, n} = fill(rest, v, r, n)
    zeros(rest, v, r, n, i, likely, more, out)
  end
  defp zeros(rest, v, r, n, i, likely, more, out) do
    p = elem(elem(likely, i), 0)
    bit(elem(p, 1), zeros(rest, v, r, n, i + 1, likely, more, <<out::binary, 0::16>>),
      bit(elem(p, 2), sign(rest, v, r, n, i, 1, 1, likely, more, more, out), large(rest, v, r, n, i, p, likely, more, more, out)))
  end
  defp sign(rest, v, r, n, i, x, near, likely, q, more, out) when n < 0 do
    {rest, v, r, n} = fill(rest, v, r, n)
    sign(rest, v, r, n, i, x, near, likely, q, more, out)
  end
  defp sign(rest, v, r, n, i, x, near, likely, q, more, out) do
    next = if(i == 15, do: nil, else: elem(elem(likely, i + 1), near))
    bit(128, numbers(rest, v, r, n, i + 1, next, likely, more, more, <<out::binary, x * q::16>>), numbers(rest, v, r, n, i + 1, next, likely, more, more, <<out::binary, -x * q::16>>))
  end
  # Numbers from 2 on: 2, 3 and 4 have codes of their own, and the others a start and more bits.
  defp large(rest, v, r, n, i, p, likely, q, more, out) do
    s = {rest, v, r, n}
    {x, {rest, v, r, n}} = case get(s, elem(p, 3)) do
      {0, s} -> case get(s, elem(p, 4)) do {0, s} -> {2, s}; {1, s} -> ({b, s} = get(s, elem(p, 5)); {3 + b, s}) end
      {1, s} -> case get(s, elem(p, 6)) do
        {0, s} -> case get(s, elem(p, 7)) do {0, s} -> bits(s, [159], 5); {1, s} -> bits(s, [165, 145], 7) end
        {1, s} -> case get(s, elem(p, 8)) do
          {0, s} -> case get(s, elem(p, 9)) do {0, s} -> bits(s, [173, 148, 140], 11); {1, s} -> bits(s, [176, 155, 140, 135], 19) end
          {1, s} -> case get(s, elem(p, 10)) do {0, s} -> bits(s, [180, 157, 141, 134, 130], 35); {1, s} -> bits(s, [254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129], 67) end
        end
      end
    end
    sign(rest, v, r, n, i, x, 2, likely, q, more, out)
  end
  defp bits(s, likely, start), do: (({v, s} = Enum.reduce(likely, {0, s}, fn p, {v, s} -> ({b, s} = get(s, p); {v * 2 + b, s}) end)); {start + v, s})

  # The first numbers of the 16 blocks are a block of their own.
  defp firsts(<<>>), do: List.duplicate(0, 16)
  defp firsts(<<x::signed-16>>), do: List.duplicate((x + 3) >>> 3, 16)
  defp firsts(block) do
    <<a::signed-16, b::signed-16, e::signed-16, i::signed-16, f::signed-16, c::signed-16, d::signed-16, g::signed-16, j::signed-16, m::signed-16, n::signed-16, k::signed-16, h::signed-16, l::signed-16, o::signed-16, p::signed-16>> = fill(block)
    [{a, e, i, m}, {b, f, j, n}, {c, g, k, o}, {d, h, l, p}] |> Enum.map(fn {a, b, c, d} -> {a + d + b + c, a - d + b - c, a + d - b - c, a - d - b + c} end) |> Enum.map(&Tuple.to_list/1) |> Enum.zip_with(fn [a, b, c, d] ->
      a = a + 3
      [(a + d + b + c) >>> 3, (a - d + b - c) >>> 3, (a + d - b - c) >>> 3, (a - d - b + c) >>> 3]
    end) |> Enum.concat()
  end
  defp fill(block), do: <<block::binary, 0::size(256 - bit_size(block))>>

  ## The pixels before the edges are smooth. Four pixels beside each other are one number here, and a small block is four of them.

  # A row of macroblocks becomes a list of `{edges, luma, blue, red}` with the lines of each. The lowest line of the row above and the pixels on its left say what a block is about.
  defp build(rows, f) do
    line = fn n -> List.duplicate(0x7F7F7F7F, n) end
    Stream.transform(rows, {line.(f.wide * 4), line.(f.wide * 2), line.(f.wide * 2), 0x7F}, fn row, {y, b, r, corner} ->
      side = {0x81818181, 0x81818181, 0x81818181, 0x81818181}
      left = {side, {0x81818181, 0x81818181}, {0x81818181, 0x81818181}, corner, corner, corner}
      {row, above} = made(row, y, b, r, left, corner == 0x7F, true, [], [], [], [])
      {[row], Tuple.insert_at(above, 3, 0x81)}
    end)
  end

  defp made([], _, _, _, _, _, _, out, ys, bs, rs), do: {Enum.reverse(out), {Enum.reverse(ys), Enum.reverse(bs), Enum.reverse(rs)}}
  defp made([{way, c, edges, luma, blue, red} | row], [y0, y1, y2, y3 | y], [b0, b1 | b], [r0, r1 | r], {left, left_b, left_r, corner, corner_b, corner_r}, top, side, out, ys, bs, rs) do
    {luma, bottom, left} = if is_tuple(way) do
      # The pixels above on the right are those of the next macroblock, also for the lower blocks. The last one repeats its last pixel.
      next = case y do [next | _] -> next; [] -> if(top, do: y3, else: (y3 &&& 255) * 0x01010101) end
      smalls(way, luma, {y0, y1, y2, y3}, next, left, corner)
    else
      large(way, luma, [y0, y1, y2, y3], Tuple.to_list(left), corner, top, side)
    end
    {blue, [b0_, b1_], left_b} = large(c, blue, [b0, b1], Tuple.to_list(left_b), corner_b, top, side)
    {red, [r0_, r1_], left_r} = large(c, red, [r0, r1], Tuple.to_list(left_r), corner_r, top, side)
    [a, d, e, g] = bottom
    made(row, y, b, r, {left, left_b, left_r, y3 &&& 255, b1 &&& 255, r1 &&& 255}, top, false, [{edges, luma, blue, red} | out], [g, e, d, a | ys], [b1_, b0_ | bs], [r1_, r0_ | rs])
  end

  # A macroblock with one way. `above` and `left` have a number for each small block.
  defp large(way, blocks, above, left, corner, top, side) do
    flat = if way == 0 do
      n = length(above) * 4
      cond do top and side -> 128; top -> div(Enum.sum_by(left, &sum/1) + div(n, 2), n); side -> div(Enum.sum_by(above, &sum/1) + div(n, 2), n); true -> div(Enum.sum_by(above, &sum/1) + Enum.sum_by(left, &sum/1) + n, 2 * n) end * 0x01010101
    end
    {stripes, {bottom, _}} = Enum.map_reduce(left, {above, blocks}, fn side, {_, blocks} ->
      {now, blocks} = if(blocks, do: Enum.split(blocks, length(above)), else: {List.duplicate(0, length(above)), nil})
      made = if way == 1 do
        <<i, j, k, l>> = <<side::32>>
        Enum.zip_with(above, now, fn a, block -> added({slope(a, i - corner), slope(a, j - corner), slope(a, k - corner), slope(a, l - corner)}, block) end)
      else
        four = case way do 0 -> {flat, flat, flat, flat}; 3 -> <<i, j, k, l>> = <<side::32>>; {i * 0x01010101, j * 0x01010101, k * 0x01010101, l * 0x01010101}; 2 -> nil end
        Enum.zip_with(above, now, fn a, block -> added(four || {a, a, a, a}, block) end)
      end
      {{stripe(made), made |> List.last() |> side()}, {Enum.map(made, &elem(&1, 3)), blocks}}
    end)
    {stripes |> Enum.map(&elem(&1, 0)) |> IO.iodata_to_binary(), bottom, stripes |> Enum.map(&elem(&1, 1)) |> List.to_tuple()}
  end
  defp sum(v), do: (v >>> 24) + (v >>> 16 &&& 255) + (v >>> 8 &&& 255) + (v &&& 255)
  defp slope(a, d), do: byte((a >>> 24) + d) <<< 24 ||| byte((a >>> 16 &&& 255) + d) <<< 16 ||| byte((a >>> 8 &&& 255) + d) <<< 8 ||| byte((a &&& 255) + d)
  defp side({a, b, c, d}), do: (a &&& 255) <<< 24 ||| (b &&& 255) <<< 16 ||| (c &&& 255) <<< 8 ||| (d &&& 255)
  defp stripe([{a, b, c, d}, {e, f, g, h}, {i, j, k, l}, {m, n, o, p}]), do: <<a::32, e::32, i::32, m::32, b::32, f::32, j::32, n::32, c::32, g::32, k::32, o::32, d::32, h::32, l::32, p::32>>
  defp stripe([{a, b, c, d}, {e, f, g, h}]), do: <<a::32, e::32, b::32, f::32, c::32, g::32, d::32, h::32>>

  # A macroblock with a way for each small block.
  defp smalls(ways, blocks, above, next, left, corner) do
    {stripes, {{a, b, c, d}, _, _}} = Enum.zip_with(Tuple.to_list(ways), Tuple.to_list(left), &{&1, &2}) |> Enum.map_reduce({above, corner, blocks}, fn {{w0, w1, w2, w3}, l}, {{a, b, c, d}, x, blocks} ->
      {[b0, b1, b2, b3], blocks} = if(blocks, do: Enum.split(blocks, 4), else: {[0, 0, 0, 0], nil})
      e = w0 |> small(a, b, l, x) |> added(b0)
      f = w1 |> small(b, c, side(e), a &&& 255) |> added(b1)
      g = w2 |> small(c, d, side(f), b &&& 255) |> added(b2)
      h = w3 |> small(d, next, side(g), c &&& 255) |> added(b3)
      {{stripe([e, f, g, h]), side(h)}, {{elem(e, 3), elem(f, 3), elem(g, 3), elem(h, 3)}, l &&& 255, blocks}}
    end)
    {stripes |> Enum.map(&elem(&1, 0)) |> IO.iodata_to_binary(), [a, b, c, d], stripes |> Enum.map(&elem(&1, 1)) |> List.to_tuple()}
  end

  # The names are those of the text: A to H above, I to L on the left from the top down, and X in the corner.
  defp small(0, above, _, left, _), do: (v = ((sum(above) + sum(left) + 4) >>> 3) * 0x01010101; {v, v, v, v})
  defp small(1, above, _, left, x) do
    <<i, j, k, l>> = <<left::32>>
    {slope(above, i - x), slope(above, j - x), slope(above, k - x), slope(above, l - x)}
  end
  defp small(2, above, next, _, x) do
    <<a, b, c, d>> = <<above::32>>
    v = four(three(x, a, b), three(a, b, c), three(b, c, d), three(c, d, next >>> 24))
    {v, v, v, v}
  end
  defp small(3, _, _, left, x) do
    <<i, j, k, l>> = <<left::32>>
    {three(x, i, j) * 0x01010101, three(i, j, k) * 0x01010101, three(j, k, l) * 0x01010101, three(k, l, l) * 0x01010101}
  end
  defp small(4, above, next, _, _) do
    <<a, b, c, d, e, f, g, h>> = <<above::32, next::32>>
    {p, q, r, s, t, u, v} = {three(a, b, c), three(b, c, d), three(c, d, e), three(d, e, f), three(e, f, g), three(f, g, h), three(g, h, h)}
    {four(p, q, r, s), four(q, r, s, t), four(r, s, t, u), four(s, t, u, v)}
  end
  defp small(5, above, _, left, x) do
    {<<a, b, c, d>>, <<i, j, k, l>>} = {<<above::32>>, <<left::32>>}
    {p, q, r, s, t, u, v} = {three(j, k, l), three(i, j, k), three(x, i, j), three(a, x, i), three(b, a, x), three(c, b, a), three(d, c, b)}
    {four(s, t, u, v), four(r, s, t, u), four(q, r, s, t), four(p, q, r, s)}
  end
  defp small(6, above, _, left, x) do
    {<<a, b, c, d>>, <<i, j, k, _>>} = {<<above::32>>, <<left::32>>}
    {p, q, r, s} = {two(x, a), two(a, b), two(b, c), two(c, d)}
    {t, u, v, w} = {three(i, x, a), three(x, a, b), three(a, b, c), three(b, c, d)}
    {four(p, q, r, s), four(t, u, v, w), four(three(j, i, x), p, q, r), four(three(k, j, i), t, u, v)}
  end
  defp small(7, above, next, _, _) do
    <<a, b, c, d, e, f, g, h>> = <<above::32, next::32>>
    {q, r, s} = {two(b, c), two(c, d), two(d, e)}
    {u, v, w} = {three(b, c, d), three(c, d, e), three(d, e, f)}
    {four(two(a, b), q, r, s), four(three(a, b, c), u, v, w), four(q, r, s, three(e, f, g)), four(u, v, w, three(f, g, h))}
  end
  defp small(8, above, _, left, x) do
    {<<a, b, c, _>>, <<i, j, k, l>>} = {<<above::32>>, <<left::32>>}
    {p, q, r, s, t, u} = {two(i, x), three(i, x, a), two(j, i), three(j, i, x), two(k, j), three(k, j, i)}
    {four(p, q, three(x, a, b), three(a, b, c)), four(r, s, p, q), four(t, u, r, s), four(two(l, k), three(l, k, j), t, u)}
  end
  defp small(9, _, _, left, _) do
    <<i, j, k, l>> = <<left::32>>
    {p, q, r, s} = {two(j, k), three(j, k, l), two(k, l), three(k, l, l)}
    {four(two(i, j), three(i, j, k), p, q), four(p, q, r, s), four(r, s, l, l), l * 0x01010101}
  end

  @compile {:inline, four: 4, three: 3, two: 2, byte: 1, sum: 1, side: 1, plus: 5, wave: 4, a: 1, b: 1}
  defp four(a, b, c, d), do: a <<< 24 ||| b <<< 16 ||| c <<< 8 ||| d
  defp three(a, b, c), do: (a + 2 * b + c + 2) >>> 2
  defp two(a, b), do: (a + b + 1) >>> 1
  defp byte(v) when v < 0, do: 0
  defp byte(v) when v > 255, do: 255
  defp byte(v), do: v

  # The numbers of a block become 16 steps, which are added to its pixels.
  defp added(four, 0), do: four
  defp added({a, b, c, d}, x) when is_integer(x) do
    case (x + 4) >>> 3 do 0 -> {a, b, c, d}; x -> {plus(a, x, x, x, x), plus(b, x, x, x, x), plus(c, x, x, x, x), plus(d, x, x, x, x)} end
  end
  defp added({p, q, r, s}, {x, others}) do
    <<b::signed-16, e::signed-16, i::signed-16, f::signed-16, c::signed-16, d::signed-16, g::signed-16, j::signed-16, m::signed-16, n::signed-16, k::signed-16, h::signed-16, l::signed-16, o::signed-16, t::signed-16, _::binary>> = <<others::binary, 0::size(240 - bit_size(others))>>
    # The letters are the places from the left to the right, row by row, with `x` for a and `t` for p. The columns come first.
    {a0, a1, a2, a3} = wave(x, e, i, m)
    {b0, b1, b2, b3} = wave(b, f, j, n)
    {c0, c1, c2, c3} = wave(c, g, k, o)
    {d0, d1, d2, d3} = wave(d, h, l, t)
    {e0, e1, e2, e3} = wave(a0 + 4, b0, c0, d0)
    {f0, f1, f2, f3} = wave(a1 + 4, b1, c1, d1)
    {g0, g1, g2, g3} = wave(a2 + 4, b2, c2, d2)
    {h0, h1, h2, h3} = wave(a3 + 4, b3, c3, d3)
    {plus(p, e0 >>> 3, e1 >>> 3, e2 >>> 3, e3 >>> 3), plus(q, f0 >>> 3, f1 >>> 3, f2 >>> 3, f3 >>> 3), plus(r, g0 >>> 3, g1 >>> 3, g2 >>> 3, g3 >>> 3), plus(s, h0 >>> 3, h1 >>> 3, h2 >>> 3, h3 >>> 3)}
  end
  defp plus(p, a, b, c, d), do: byte((p >>> 24) + a) <<< 24 ||| byte((p >>> 16 &&& 255) + b) <<< 16 ||| byte((p >>> 8 &&& 255) + c) <<< 8 ||| byte((p &&& 255) + d)
  # The two factors are the square root of 2 times the cosine and the sine of 22.5 degrees, times 65,536.
  defp wave(x, y, z, w) do
    {p, q, r, s} = {x + z, x - z, a(y) - b(w), b(y) + a(w)}
    {p + s, q + r, q - r, p - s}
  end
  defp a(v), do: (v * 35_468) >>> 16
  defp b(v), do: ((v * 20_091) >>> 16) + v

  ## The edges

  # Rows of macroblocks become the lines of the three planes. A row below changes up to 3 lines of the one above, so the last 4 lines wait for it.
  defp smooth(rows, %{filter: nil}), do: Stream.map(rows, fn row -> {plane(row, 1, 16), plane(row, 2, 8), plane(row, 3, 8)} end)
  defp smooth(rows, f) do
    [rows, [nil]] |> Stream.concat() |> Stream.transform(nil, fn
      nil, {ys, bs, rs} -> {[{lines(ys, 16, 4, 4), lines(bs, 8, 4, 4), lines(rs, 8, 4, 4)}], nil}
      row, above -> smoothed(row, above, f)
    end)
  end
  defp plane(row, at, w), do: row |> Enum.map(&elem(&1, at)) |> IO.iodata_to_binary() |> lines(w, w, w)
  # The first `count` lines of blocks that are `w` wide, in a row. A block has `rows` lines.
  defp lines(blocks, w, rows, count) do
    for y <- 0..(count - 1), into: <<>> do
      {a, b} = {y * w, (rows - 1 - y) * w}
      for <<_::binary-size(^a), line::binary-size(^w), _::binary-size(^b) <- blocks>>, into: <<>>, do: line
    end
  end

  # Each macroblock goes twice through `edges/6`: with its lines, and then turned, with its columns. Its last 4 columns wait for the next one. `above` has the last 4 lines of the row above.
  defp smoothed(row, above, f) do
    {ys, bs, rs} = above || {nil, nil, nil}
    {y, ys} = plane(row, 1, 16, ys, f.filter, <<>>, <<>>, nil, 0)
    {b, bs} = if(f.filter == :simple, do: raw(row, 2, bs), else: plane(row, 2, 8, bs, f.filter, <<>>, <<>>, nil, 0))
    {r, rs} = if(f.filter == :simple, do: raw(row, 3, rs), else: plane(row, 3, 8, rs, f.filter, <<>>, <<>>, nil, 0))
    {[{y, b, r}], {ys, bs, rs}}
  end
  # The simple way leaves the colors as they are.
  defp raw(row, at, above) do
    lines = plane(row, at, 8)
    n = div(byte_size(lines), 2)
    <<a::binary-size(^n), b::binary>> = lines
    {if(above, do: lines(above, 8, 4, 4) <> a, else: a), blocks(b, div(n, 4), 8)}
  end
  # Four lines as blocks beside each other again.
  defp blocks(lines, wide, w), do: for(x <- 0..(div(wide, w) - 1), y <- 0..3, into: <<>>, do: binary_part(lines, y * wide + x * w, w))

  # `out` gets the finished blocks, first the 4 lines above and then the lines of this row without its last 4. `left` is the macroblock before, whose last 4 columns are not finished.
  defp plane([], _, w, above, _, tops, out, left, _) do
    out = <<out::binary, left::binary>>
    n = w * (w - 4)
    body = lines(out, w, w, w - 4)
    {if(above, do: lines(tops, w, 4, 4) <> body, else: body), for(<<_::binary-size(^n), last::binary-size(^w * 4) <- out>>, into: <<>>, do: last)}
  end
  defp plane([mb | row], at, w, above, kind, tops, out, left, x) do
    {edges, inner} = elem(mb, 0) || {nil, false}
    pixels = elem(mb, at)
    # The lines, with the last 4 columns of the macroblock before.
    {left, pixels} = if edges do
      {sides, pixels} = edges(pixels, left && sides(left, w), w, edges, inner, kind)
      {left && with_sides(left, sides, w), pixels}
    else
      {left, pixels}
    end
    out = if(left, do: <<out::binary, left::binary>>, else: out)
    top = above && binary_part(above, x * w * 4, w * 4)
    if edges do
      {sides, columns} = pixels |> turn(w) |> edges(top && turn_top(top, w), w, edges, inner, kind)
      plane(row, at, w, above, kind, if(top, do: <<tops::binary, turn_back(sides, w)::binary>>, else: tops), out, turn(columns, w), x + 1)
    else
      plane(row, at, w, above, kind, if(top, do: <<tops::binary, top::binary>>, else: tops), out, pixels, x + 1)
    end
  end

  # The last 4 pixels of each line, and the lines with others there.
  defp sides(pixels, 16), do: for(<<_::96, side::32 <- pixels>>, into: <<>>, do: <<side::32>>)
  defp sides(pixels, 8), do: for(<<_::32, side::32 <- pixels>>, into: <<>>, do: <<side::32>>)
  defp with_sides(pixels, sides, w), do: with_sides(pixels, sides, w, <<>>)
  defp with_sides(<<a::binary-12, _::32, pixels::binary>>, <<b::32, sides::binary>>, 16, out), do: with_sides(pixels, sides, 16, <<out::binary, a::binary, b::32>>)
  defp with_sides(<<a::32, _::32, pixels::binary>>, <<b::32, sides::binary>>, 8, out), do: with_sides(pixels, sides, 8, <<out::binary, a::32, b::32>>)
  defp with_sides(<<>>, <<>>, _, out), do: out

  # Lines become columns, in stripes of 4 lines.
  defp turn(pixels, 16) do
    <<a::binary-64, b::binary-64, c::binary-64, d::binary-64>> = pixels
    zip(turn_top(a, 16), turn_top(b, 16), turn_top(c, 16), turn_top(d, 16), <<>>)
  end
  defp turn(<<a::binary-32, b::binary-32>>, 8), do: zip(turn_top(a, 8), turn_top(b, 8), <<>>)
  defp zip(<<a::32, b::32, as::binary>>, <<c::32, d::32, cs::binary>>, <<e::32, f::32, es::binary>>, <<g::32, h::32, gs::binary>>, out), do: zip(as, cs, es, gs, <<out::binary, a::32, c::32, e::32, g::32, b::32, d::32, f::32, h::32>>)
  defp zip(<<>>, _, _, _, out), do: out
  defp zip(<<a::32, b::32, as::binary>>, <<c::32, d::32, cs::binary>>, out), do: zip(as, cs, <<out::binary, a::32, c::32, b::32, d::32>>)
  defp zip(<<>>, _, out), do: out
  # 4 lines become columns of 4, and the other way around.
  defp turn_top(<<a::binary-16, b::binary-16, c::binary-16, d::binary-16>>, 16), do: columns(a, b, c, d, <<>>)
  defp turn_top(<<a::binary-8, b::binary-8, c::binary-8, d::binary-8>>, 8), do: columns(a, b, c, d, <<>>)
  defp columns(<<a, b, c, d, as::binary>>, <<e, f, g, h, es::binary>>, <<i, j, k, l, is::binary>>, <<m, n, o, p, ms::binary>>, out), do: columns(as, es, is, ms, <<out::binary, a, e, i, m, b, f, j, n, c, g, k, o, d, h, l, p>>)
  defp columns(<<>>, _, _, _, out), do: out
  defp turn_back(columns, w), do: turn_back(columns, w, <<>>, <<>>, <<>>, <<>>)
  defp turn_back(<<a, e, i, m, b, f, j, n, c, g, k, o, d, h, l, p, rest::binary>>, w, x, y, z, v), do: turn_back(rest, w, <<x::binary, a, b, c, d>>, <<y::binary, e, f, g, h>>, <<z::binary, i, j, k, l>>, <<v::binary, m, n, o, p>>)
  defp turn_back(<<>>, _, x, y, z, v), do: <<x::binary, y::binary, z::binary, v::binary>>

  # The edge on the left of each line, and then the ones inside, each 4 pixels. The first one changes `sides` too.
  defp edges(pixels, sides, w, {limit, inner_limit, sharp}, inner, kind) do
    {sides, pixels} = if(sides, do: outer(pixels, sides, w, kind, 2 * (limit + 4) + 1, inner_limit, sharp, <<>>, <<>>), else: {nil, pixels})
    {sides, if(inner, do: inner(pixels, w, kind, 2 * limit + 1, inner_limit, sharp, <<>>), else: pixels)}
  end
  for w <- [16, 8] do
    defp outer(<<q0, q1, q2, q3, more::binary-size(unquote(w - 4)), pixels::binary>>, <<p3, p2, p1, p0, sides::binary>>, unquote(w), kind, t, i, sharp, out, all) do
      {p2, p1, p0, q0, q1, q2} = if(kind == :simple, do: soft(p2, p1, p0, q0, q1, q2, t), else: six(p3, p2, p1, p0, q0, q1, q2, q3, t, i, sharp))
      outer(pixels, sides, unquote(w), kind, t, i, sharp, <<out::binary, p3, p2, p1, p0>>, <<all::binary, q0, q1, q2, q3, more::binary>>)
    end
  end
  defp outer(<<>>, <<>>, _, _, _, _, _, out, all), do: {out, all}
  defp inner(<<a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, pixels::binary>>, 16, kind, t, limit, sharp, out) do
    {c, d, e, f} = if(kind == :simple, do: soft(c, d, e, f, t), else: four(a, b, c, d, e, f, g, h, t, limit, sharp))
    {g, h, i, j} = if(kind == :simple, do: soft(g, h, i, j, t), else: four(e, f, g, h, i, j, k, l, t, limit, sharp))
    {k, l, m, n} = if(kind == :simple, do: soft(k, l, m, n, t), else: four(i, j, k, l, m, n, o, p, t, limit, sharp))
    inner(pixels, 16, kind, t, limit, sharp, <<out::binary, a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p>>)
  end
  defp inner(<<a, b, c, d, e, f, g, h, pixels::binary>>, 8, kind, t, limit, sharp, out) do
    {c, d, e, f} = four(a, b, c, d, e, f, g, h, t, limit, sharp)
    inner(pixels, 8, kind, t, limit, sharp, <<out::binary, a, b, c, d, e, f, g, h>>)
  end
  defp inner(<<>>, _, _, _, _, _, out), do: out

  # `p` are the pixels before the edge and `q` those behind it. A step over the limit is a part of the picture and stays.
  defp soft(p2, p1, p0, q0, q1, q2, t), do: ({p1, p0, q0, q1} = soft(p1, p0, q0, q1, t); {p2, p1, p0, q0, q1, q2})
  defp soft(p1, p0, q0, q1, t) when 4 * abs(p0 - q0) + abs(p1 - q1) > t, do: {p1, p0, q0, q1}
  defp soft(p1, p0, q0, q1, _), do: ({p0, q0} = both(p1, p0, q0, q1); {p1, p0, q0, q1})
  defp both(p1, p0, q0, q1) do
    a = 3 * (q0 - p0) + small(p1 - q1)
    {byte(p0 + tiny((a + 3) >>> 3)), byte(q0 - tiny((a + 4) >>> 3))}
  end
  defguardp keeps(p3, p2, p1, p0, q0, q1, q2, q3, t, i) when 4 * abs(p0 - q0) + abs(p1 - q1) > t or abs(p3 - p2) > i or abs(p2 - p1) > i or abs(p1 - p0) > i or abs(q3 - q2) > i or abs(q2 - q1) > i or abs(q1 - q0) > i
  defp six(p3, p2, p1, p0, q0, q1, q2, q3, t, i, _) when keeps(p3, p2, p1, p0, q0, q1, q2, q3, t, i), do: {p2, p1, p0, q0, q1, q2}
  defp six(_, p2, p1, p0, q0, q1, q2, _, _, _, sharp) when abs(p1 - p0) > sharp or abs(q1 - q0) > sharp, do: ({p0, q0} = both(p1, p0, q0, q1); {p2, p1, p0, q0, q1, q2})
  defp six(_, p2, p1, p0, q0, q1, q2, _, _, _, _) do
    a = small(3 * (q0 - p0) + small(p1 - q1))
    {b, c, d} = {(27 * a + 63) >>> 7, (18 * a + 63) >>> 7, (9 * a + 63) >>> 7}
    {byte(p2 + d), byte(p1 + c), byte(p0 + b), byte(q0 - b), byte(q1 - c), byte(q2 - d)}
  end
  defp four(p3, p2, p1, p0, q0, q1, q2, q3, t, i, _) when keeps(p3, p2, p1, p0, q0, q1, q2, q3, t, i), do: {p1, p0, q0, q1}
  defp four(_, _, p1, p0, q0, q1, _, _, _, _, sharp) when abs(p1 - p0) > sharp or abs(q1 - q0) > sharp, do: ({p0, q0} = both(p1, p0, q0, q1); {p1, p0, q0, q1})
  defp four(_, _, p1, p0, q0, q1, _, _, _, _, _) do
    a = 3 * (q0 - p0)
    {b, c} = {tiny((a + 4) >>> 3), tiny((a + 3) >>> 3)}
    d = (b + 1) >>> 1
    {byte(p1 + d), byte(p0 + c), byte(q0 - b), byte(q1 - d)}
  end
  defp small(v), do: v |> max(-128) |> min(127)
  defp tiny(v), do: v |> max(-16) |> min(15)

  ## The colors

  # A pixel of color is there for each 2 x 2 pixels of the picture. Each pixel takes 9 of 16 parts from the nearest one and 3, 3 and 1 from the others around it.
  # Blue and red are one number here, with 32 bits between them, and the four of them are mixed at once.
  defp colors({ys, bs, rs}, wide, w, h, alpha) do
    {half, n} = {div(wide, 2), div(w + 1, 2)}
    line = fn y -> binary_part(ys, y * wide, w) end
    cs = fn y -> {binary_part(bs, y * half, n), binary_part(rs, y * half, n)} end
    # The first line stands alone, and then two lines lie between two lines of color.
    0..div(h, 2) |> Stream.chunk_every(16) |> Task.async_stream(fn all ->
      for i <- all do
        {above, below} = {max(i - 1, 0), min(i, div(h + 1, 2) - 1)}
        for {y, near, far} <- [{2 * i - 1, above, below}, {2 * i, below, above}], y >= 0 and y < h do
          {{b, r}, {b2, r2}} = {cs.(near), cs.(far)}
          pixels = line(line.(y), b, r, b2, r2)
          if(alpha, do: join(pixels, binary_part(alpha, y * w, w), <<>>), else: pixels)
        end
      end |> IO.iodata_to_binary()
    end, max_concurrency: min(System.schedulers_online(), 8), timeout: :infinity) |> Enum.map(fn {:ok, part} -> part end) |> IO.iodata_to_binary()
  end
  defp join(<<c::24, _, d::24, _, pixels::binary>>, <<a, b, alpha::binary>>, out), do: join(pixels, alpha, <<out::binary, c::24, a, d::24, b>>)
  defp join(<<c::24, _>>, <<a>>, out), do: <<out::binary, c::24, a>>
  defp join(<<>>, <<>>, out), do: out

  defp line(<<y, ys::binary>>, <<b, bs::binary>>, <<r, rs::binary>>, <<b2, bs2::binary>>, <<r2, rs2::binary>>) do
    {near, far} = {b <<< 32 ||| r, b2 <<< 32 ||| r2}
    line(ys, bs, rs, bs2, rs2, near, far, <<rgb(y, (3 * near + far + 0x200000002) >>> 2)::binary>>)
  end
  defp line(<<y, z, ys::binary>>, <<b, bs::binary>>, <<r, rs::binary>>, <<b2, bs2::binary>>, <<r2, rs2::binary>>, near, far, out) do
    {next, next_far} = {b <<< 32 ||| r, b2 <<< 32 ||| r2}
    all = near + far + next + next_far + 0x800000008
    # Half of a color can lie on the border of the two, so only the 9 bits of each count.
    {p, q} = {((all + 2 * (next + far)) >>> 3) &&& 0x1FF000001FF, ((all + 2 * (near + next_far)) >>> 3) &&& 0x1FF000001FF}
    line(ys, bs, rs, bs2, rs2, next, next_far, <<out::binary, rgb(y, (p + near) >>> 1)::binary, rgb(z, (q + next) >>> 1)::binary>>)
  end
  defp line(<<y>>, _, _, _, _, near, far, out), do: <<out::binary, rgb(y, (3 * near + far + 0x200000002) >>> 2)::binary>>
  defp line(<<>>, _, _, _, _, _, _, out), do: out

  # The way from luma, blue and red to the colors, each a sum with 6 bits behind the point. Three sums are one number with 18 bits for each, and 32,768 more in each says at once if one is under 0 or over 255.
  # The eight numbers that y, b and r are multiplied with are those of `src/dsp/yuv.h` in libwebp, because RFC 6386 has none.
  @luma List.to_tuple(for y <- 0..255, do: ((y * 19_077) >>> 8) * 0x1000040001 + ((32_768 - 14_234) <<< 36) + ((32_768 + 8708) <<< 18) + (32_768 - 17_685))
  @blue List.to_tuple(for b <- 0..255, do: ((b * 33_050) >>> 8) - (((b * 6419) >>> 8) <<< 18))
  @red List.to_tuple(for r <- 0..255, do: (((r * 26_149) >>> 8) <<< 36) - (((r * 13_320) >>> 8) <<< 18))
  @compile {:inline, rgb: 2, part: 1}
  defp rgb(y, c) do
    v = elem(@luma, y) + elem(@blue, c >>> 32 &&& 255) + elem(@red, c &&& 255)
    if (v &&& 0x3C000F0003C000) == 0x8000200008000, do: <<v >>> 42, v >>> 24, v >>> 6, 255>>, else: <<part(v >>> 36), part(v >>> 18 &&& 0x3FFFF), part(v &&& 0x3FFFF), 255>>
  end
  defp part(v), do: byte((v - 32_768) >>> 6)
end
