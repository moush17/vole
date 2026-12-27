defmodule Vole.Font.Vary do
  @moduledoc false
  # A font at a place of its axes: the tables `fvar`, `avar`, `gvar`, `HVAR`, `MVAR` and the store of changes that `GDEF` and `CFF2` have too.
  # A wrong table raises here. `Vole.Font.vary/2` leaves it out, and `Vole.Font.curves/2` turns a wrong glyph into the empty box.
  #
  # A place is a tuple with a number for each axis: -16384 is its least, 0 its default and 16384 its most. `{}` is a font at its default, with no change at all.
  import Bitwise

  # How many changes one store can have, a row with one more than its regions. The lists can lie over each other, so the size of the file is no limit.
  # A font with 65,535 glyphs and 10 regions for each width has 720,896.
  @changes 10_000_000

  @doc "The place for `values`, a map from the tag of an axis to a number. `axes` is that of the font, and `bends` a list of `bends/1` for each axis."
  def place(values, axes, bends) do
    at = axes |> Enum.with_index() |> Enum.map(fn {{tag, least, default, most}, i} ->
      v = Map.get(values, tag, default) |> max(min(least, default)) |> min(max(most, default))
      part = cond do
        v < default -> (v - default) / (default - least)
        v > default -> (v - default) / (most - default)
        true -> 0
      end
      # A bend counts in 1/65536, as in HarfBuzz.
      v = bend(round(part * 65536) / 4, Enum.at(bends, i, []))
      floor((round(v * 4) + 2) / 4)
    end)
    if Enum.all?(at, &(&1 == 0)), do: {}, else: List.to_tuple(at)
  end
  @doc "The table `avar`: for each axis a list of `{from, to}`. A place between two of them goes between them."
  def bends(<<1::16, _::32, n::16, r::binary>>), do: bends(r, n)
  defp bends(_, 0), do: []
  defp bends(<<n::16, list::binary-size(n)-unit(32), r::binary>>, left), do: [for(<<a::16-signed, b::16-signed <- list>>, do: {a, b}) | bends(r, left - 1)]
  defp bend(v, [{a, b}, {c, d} | _]) when v > a and v < c, do: b + (d - b) * (v - a) / (c - a)
  defp bend(v, [{a, b} | r]) when v <= a or r == [], do: v - a + b
  defp bend(v, [_ | r]), do: bend(v, r)
  defp bend(v, []), do: v

  # How much a change counts at a place of one axis: all of it at `peak`, and nothing outside of `a` to `z`.
  defp part(_, _, 0, _), do: 1
  defp part(at, _, at, _), do: 1
  defp part(0, _, _, _), do: 0
  # What the format does not allow has no effect.
  defp part(_, a, peak, z) when a > peak or peak > z or (a < 0 and z > 0), do: 1
  defp part(at, a, _, z) when at <= a or at >= z, do: 0
  defp part(at, a, peak, _) when at < peak, do: (at - a) / (peak - a)
  defp part(at, _, peak, z), do: (z - at) / (z - peak)

  @doc "A store of changes at a place: a tuple with a tuple of numbers for each list of changes. `change/3` reads it."
  def store(b, at) do
    for {parts, <<n::16, bits::16, k::16, _::binary-size(k)-unit(16), rows::binary>>} <- lists(b, at) do
      {words, big} = {bits &&& 0x7FFF, if((bits &&& 0x8000) != 0, do: 32, else: 16)}
      size = div((k + words) * big, 16)
      true = words <= k
      for(i <- 0..(n - 1)//1, do: rows |> binary_part(i * size, size) |> sum(parts, words, big, 0)) |> List.to_tuple()
    end |> List.to_tuple()
  end
  defp sum(_, [], _, _, all), do: all
  defp sum(b, [part | parts], words, big, all) do
    bits = if words > 0, do: big, else: div(big, 2)
    <<d::signed-size(^bits), b::binary>> = b
    sum(b, parts, words - 1, big, all + d * part)
  end

  @doc "How much the change of each region counts at a place, for each list of a store: `{parts, bytes of the list}`."
  def lists(<<1::16, o::32, n::16, list::binary-size(n)-unit(32), _::binary>> = b, at) do
    <<axes::16, count::16, regions::binary-size(count * axes)-unit(48), _::binary>> = from(b, o)
    parts = if at == {}, do: Tuple.duplicate(0, count), else: for(i <- 0..(count - 1)//1, do: region(binary_part(regions, i * axes * 6, axes * 6), at, 0, 1)) |> List.to_tuple()
    {lists, _} = Enum.map_reduce(for(<<o::32 <- list>>, do: from(b, o)), @changes, fn <<n::16, _::16, k::16, l::binary-size(k)-unit(16), _::binary>> = b, left ->
      left = left - (n + 1) * (k + 1)
      left < 0 && raise ArgumentError, "a store has too many changes"
      {{for(<<i::16 <- l>>, do: elem(parts, i)), b}, left}
    end)
    lists
  end
  defp region("", _, _, all), do: all
  defp region(_, at, i, all) when all == 0 or i == tuple_size(at), do: all
  defp region(<<a::16-signed, peak::16-signed, z::16-signed, r::binary>>, at, i, all), do: region(r, at, i + 1, all * part(elem(at, i), a, peak, z))

  @doc "The change in one row of a store. A row that is not there changes nothing."
  def change(store, list, row) do
    rows = if list < tuple_size(store), do: elem(store, list), else: {}
    if row < tuple_size(rows), do: elem(rows, row), else: 0
  end

  @doc "The table `HVAR`: the widths at a place."
  def widths(<<1::16, _::16, o::32, map::32, _::binary>> = b, at, advances) do
    store = store(from(b, o), at)
    row = if map == 0, do: &{0, &1}, else: rows(from(b, map))
    for({w, g} <- advances |> Tuple.to_list() |> Enum.with_index(), {list, i} = row.(g), do: max(w + round(change(store, list, i)), 0)) |> List.to_tuple()
  end
  # From a glyph to its row. The glyphs after the last entry have that one.
  defp rows(<<format, how, r::binary>>) when format in [0, 1] do
    bits = if format == 0, do: 16, else: 32
    <<n::size(^bits), list::binary>> = r
    {size, low} = {(how >>> 4 &&& 3) + 1, (how &&& 15) + 1}
    fn g -> v = list |> binary_part(min(g, n - 1) * size, size) |> :binary.decode_unsigned(); {v >>> low, v &&& (1 <<< low) - 1} end
  end

  @doc "The table `MVAR`: a map from the name of a number of the font to its change at a place."
  def numbers(<<1::16, _::32, size::16, n::16, o::16, r::binary>> = b, at) do
    store = if n > 0, do: store(from(b, o), at)
    for i <- 0..(n - 1)//1, into: %{} do
      <<tag::binary-4, list::16, row::16>> = binary_part(r, i * size, 8)
      {tag, round(change(store, list, row))}
    end
  end

  @doc "Reads the head of the table `gvar`. `move/6` takes the answer."
  def gvar(<<1::16, _::16, axes::16, n::16, shared::32, glyphs::16, long::16, data::32, r::binary>> = b, at) when axes == tuple_size(at) do
    size = if (long &&& 1) == 1, do: 4, else: 2
    %{at: at, glyphs: glyphs, size: size, offsets: binary_part(r, 0, (glyphs + 1) * size), data: from(b, data), peaks: binary_part(b, shared, n * axes * 2)}
  end

  @doc """
  The ways that the points of a glyph go at a place of the axes: a list of `{x, y}`. `ends` has the last point of each contour. The last 4 points are no part of the
  outline: the first two of them are the start and the end of the width. A glyph made of others has a point for each part, and no `ends`.
  A point that the table leaves out goes as the points beside it on its contour go. Gives `{ways, steps that are left}`.
  """
  def move(nil, _, _, _, steps), do: {nil, steps}
  def move(%{glyphs: n}, g, _, _, steps) when g >= n, do: {nil, steps}
  def move(%{size: size} = v, g, points, ends, steps) do
    <<a::size(^size)-unit(8), z::size(^size)-unit(8)>> = binary_part(v.offsets, g * size, size * 2)
    {a, z} = if size == 2, do: {a * 2, z * 2}, else: {a, z}
    if a == z do
      {nil, steps}
    else
      <<bits::16, o::16, heads::binary>> = b = binary_part(v.data, a, z - a)
      data = from(b, o)
      {shared, data} = if (bits &&& 0x8000) != 0, do: chosen(data), else: {:all, data}
      ways(bits &&& 0xFFF, heads, data, shared, {v, points, ends, length(points)}, nil, steps)
    end
  end
  defp ways(0, _, _, _, _, all, steps), do: {all, steps}
  defp ways(_, _, _, _, {v, _, _, count}, _, steps) when steps < count + tuple_size(v.at), do: raise(ArgumentError, "a letter of the font has too many changes")
  defp ways(n, <<size::16, bits::16, r::binary>>, data, shared, {v, points, ends, count} = glyph, all, steps) do
    w = tuple_size(v.at) * 2
    {peak, r} = if (bits &&& 0x8000) != 0, do: cut(r, w), else: {binary_part(v.peaks, (bits &&& 0xFFF) * w, w), r}
    {a, r} = if (bits &&& 0x4000) != 0, do: cut(r, w), else: {nil, r}
    {z, r} = if a, do: cut(r, w), else: {nil, r}
    {own, data} = cut(data, size)
    part = whole(peak, a, z, v.at, 0, 1)
    if part == 0 do
      ways(n - 1, r, data, shared, glyph, all, steps - tuple_size(v.at))
    else
      {chosen, own} = if (bits &&& 0x2000) != 0, do: chosen(own), else: {shared, own}
      k = if chosen == :all, do: count, else: length(chosen)
      # A change can name more points than the glyph has.
      left = steps - tuple_size(v.at) - max(k, count)
      left < 0 && raise ArgumentError, "a letter of the font has too many changes"
      {xs, own} = changes(own, k, [])
      {ys, _} = changes(own, k, [])
      ways = Enum.zip(xs, ys)
      ways = if chosen == :all, do: ways, else: chosen |> spread(ways, 0, count) |> guess(points, ends, 0)
      all = if all, do: Enum.zip_with(all, ways, fn {x, y}, {dx, dy} -> {x + dx * part, y + dy * part} end), else: Enum.map(ways, fn {x, y} -> {x * part, y * part} end)
      ways(n - 1, r, data, shared, glyph, all, left)
    end
  end
  defp whole(_, _, _, at, i, all) when all == 0 or i == tuple_size(at), do: all
  defp whole(peaks, a, z, at, i, all) do
    peak = number(peaks, i)
    {from, to} = if a, do: {number(a, i), number(z, i)}, else: {min(peak, 0), max(peak, 0)}
    whole(peaks, a, z, at, i + 1, all * part(elem(at, i), from, peak, to))
  end
  defp number(b, i), do: (<<v::16-signed>> = binary_part(b, i * 2, 2); v)
  defp cut(b, n), do: (<<a::binary-size(^n), r::binary>> = b; {a, r})

  # The numbers of the points that a change names. They rise, so each one is stored as its way from the one before.
  defp chosen(<<0, r::binary>>), do: {:all, r}
  defp chosen(<<1::1, n::15, r::binary>>), do: chosen(r, n, 0, [])
  defp chosen(<<n, r::binary>>), do: chosen(r, n, 0, [])
  defp chosen(r, n, _, done) when n <= 0, do: {done |> Enum.concat() |> Enum.reverse(), r}
  defp chosen(<<wide::1, k::7, r::binary>>, n, last, done) do
    bits = if wide == 1, do: 16, else: 8
    <<list::binary-size((^k + 1) * ^bits)-unit(1), r::binary>> = r
    # The last one first.
    run = for(<<d::size(^bits) <- list>>, do: d) |> Enum.reduce([last], fn d, [i | _] = l -> [i + d | l] end)
    chosen(r, n - k - 1, hd(run), [Enum.drop(run, -1) | done])
  end
  defp changes(r, 0, done), do: {done |> Enum.reverse() |> Enum.concat(), r}
  defp changes(<<how::2, k::6, r::binary>>, n, done) do
    k = min(k + 1, n)
    bits = elem({8, 16, 0, 32}, how)
    <<list::binary-size(^k * ^bits)-unit(1), r::binary>> = r
    changes(r, n - k, [if(bits == 0, do: List.duplicate(0, k), else: for(<<d::signed-size(^bits) <- list>>, do: d)) | done])
  end

  # A way for each point, and `nil` for one that is not named.
  defp spread(_, _, i, i), do: []
  defp spread([i | [i | _] = r], [_ | ways], i, n), do: spread(r, ways, i, n)
  defp spread([i | r], [way | ways], i, n), do: [way | spread(r, ways, i + 1, n)]
  defp spread(chosen, ways, i, n), do: [nil | spread(chosen, ways, i + 1, n)]

  defp guess(ways, _, [], _), do: Enum.map(ways, &(&1 || {0, 0}))
  defp guess(ways, points, [last | ends], first) do
    {mine, ways} = Enum.split(ways, last + 1 - first)
    {contour, points} = Enum.split(points, last + 1 - first)
    contour(contour, mine) ++ guess(ways, points, ends, last + 1)
  end
  defp contour(points, ways) do
    all = Enum.zip(points, ways)
    case Enum.split_while(all, &(elem(&1, 1) == nil)) do
      {_, []} -> Enum.map(ways, fn _ -> {0, 0} end)
      {[], [first | _]} -> between(all, first)
      # From the first point that is named, around the contour.
      {before, [first | _] = r} -> {back, front} = (r ++ before) |> between(first) |> Enum.split(length(r)); front ++ back
    end
  end
  defp between([], _), do: []
  defp between([{{_, x, y}, {dx, dy} = way} | r], first) do
    {gap, r} = Enum.split_while(r, &(elem(&1, 1) == nil))
    {{_, a, b}, {da, db}} = List.first(r, first)
    [way | Enum.map(gap, fn {{_, p, q}, _} -> {go(p, x, a, dx, da), go(q, y, b, dy, db)} end)] ++ between(r, first)
  end
  defp go(_, _, _, d, d), do: d
  defp go(_, a, a, _, _), do: 0
  defp go(p, a, b, da, db) when a > b, do: go(p, b, a, db, da)
  defp go(p, a, _, da, _) when p <= a, do: da
  defp go(p, _, b, _, db) when p >= b, do: db
  defp go(p, a, b, da, db), do: da + (db - da) * (p - a) / (b - a)

  defp from(b, o), do: binary_part(b, o, byte_size(b) - o)
end
