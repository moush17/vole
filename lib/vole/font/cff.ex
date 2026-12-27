defmodule Vole.Font.Cff do
  @moduledoc false
  # The outlines of the tables `CFF ` and `CFF2`. Each glyph is a small program for a machine with a stack, and its curves are cubic.
  # A wrong table or glyph raises here. `Vole.Font.load/1` turns that into an error, and `Vole.Font.curves/2` into the empty box.
  #
  # Hints and the width in a program are left out: `hmtx` has the widths.
  alias Vole.Font.Vary

  # shortcut: the FontMatrix is not read, and `head` gives the size of the units. Needed for a font where the two differ.
  # shortcut: of the arithmetic operators only `div`, as in fontTools. A glyph with another one is the empty box. Needed when a real font has one.

  # What the format allows for calls and numbers. A program can call the same one again and again, so its steps have an end too.
  @calls 10
  @stack 513
  @steps 1_000_000
  @points 100_000
  # No real letter goes so far. Without an end, `div` can make numbers that nothing can count with.
  @far 1_000_000

  @doc "Reads all of the table but the programs. `place` is where a font of `CFF2` is on its axes, as in `Vole.Font.Vary`. `contours/2` takes the answer."
  def open(b, place \\ {})
  def open(<<1, _, head, _::binary>> = b, _) do
    {_names, at} = index(b, head, 16)
    {tops, at} = index(b, at, 16)
    {_strings, at} = index(b, at, 16)
    open(b, dict(item(tops, 0)), at, 16, {})
  end
  def open(<<2, _, head, size::16, _::binary>> = b, place), do: open(b, b |> binary_part(head, size) |> dict(), head + size, 32, place)

  # `wide` is how many bits the count of an index has. It is the only thing that differs in the two tables.
  defp open(b, %{17 => [programs]} = top, at, wide, place) do
    {global, _} = index(b, at, wide)
    {programs, _} = index(b, programs, wide)
    # A font by CID and each `CFF2` have a list of fonts, each one with its own subroutines.
    fonts = case top do
      %{{12, 36} => [at]} -> {{n, _, _, _} = list, _} = index(b, at, wide); for(i <- 0..(n - 1)//1, do: dict(item(list, i)))
      _ -> [top]
    end
    %{
      programs: programs, global: global, fonts: fonts |> Enum.map(&private(b, &1, wide)) |> List.to_tuple(),
      select: with(%{{12, 37} => [at]} <- top, do: from(b, at), else: (_ -> nil)),
      # The names of the glyphs, for `seac`. A font by CID has none.
      names: if(wide == 16 and not is_map_key(top, {12, 30}), do: {b, hd(top[15] || [0]), elem(programs, 0)}),
      # For each `vsindex`, how much the change of each region counts, the last one first. The store stands behind its length.
      regions: with(%{24 => [at]} <- top, do: for({parts, _} <- b |> from(at + 2) |> Vary.lists(place), do: few(parts)) |> List.to_tuple(), else: (_ -> {}))}
  end

  # A program has at most 513 numbers, so it can not use more regions. The last one first.
  defp few(parts) when length(parts) <= @stack, do: Enum.reverse(parts)

  # `{subroutines, vsindex}`
  defp private(b, %{18 => [at, size]}, wide) when size > 0 do
    d = dict(binary_part(b, at, size))
    {with(%{19 => [o]} <- d, do: elem(index(b, at + o, wide), 0), else: (_ -> nil)), hd(d[22] || [0])}
  end
  defp private(_, _, _), do: {nil, 0}

  defp from(b, o), do: binary_part(b, o, byte_size(b) - o)

  # `{{count, bytes of an offset, offsets, data}, the place behind it}`. An offset of 1 is the first byte.
  defp index(b, at, wide) do
    case from(b, at) do
      <<0::size(^wide), _::binary>> -> {{0, 1, "", ""}, at + div(wide, 8)}
      <<n::size(^wide), size, _::binary>> ->
        list = at + div(wide, 8) + 1
        data = list + (n + 1) * size
        {{n, size, binary_part(b, list, data - list), from(b, data)}, data + :binary.decode_unsigned(binary_part(b, data - size, size)) - 1}
    end
  end
  defp item({n, size, offsets, data}, i) when i in 0..(n - 1)//1 do
    <<a::size(^size)-unit(8), z::size(^size)-unit(8)>> = binary_part(offsets, i * size, 2 * size)
    binary_part(data, a - 1, z - a)
  end

  # A map from an operator to its numbers, the last one first. In `CFF2`, `blend` changes only numbers of hints, so it needs no care here.
  defp dict(b), do: dict(b, [], %{})
  defp dict("", _, d), do: d
  defp dict(<<12, op, r::binary>>, st, d), do: dict(r, [], Map.put(d, {12, op}, st))
  defp dict(<<op, r::binary>>, st, d) when op < 28, do: dict(r, [], Map.put(d, op, st))
  defp dict(<<29, v::32-signed, r::binary>>, st, d), do: dict(r, [v | st], d)
  # A number with digits behind the point. No operator that counts here has one, so it is only left out.
  defp dict(<<30, r::binary>>, st, d), do: dict(real(r), [nil | st], d)
  defp dict(<<b, _::binary>> = r, st, d) when b != 255, do: ({v, r} = number(r); dict(r, [v | st], d))

  defp real(<<a::4, z::4, r::binary>>), do: if(a == 15 or z == 15, do: r, else: real(r))

  defp number(<<28, v::16-signed, r::binary>>), do: {v, r}
  defp number(<<255, v::32-signed, r::binary>>), do: {v / 65536, r}
  defp number(<<b, r::binary>>) when b in 32..246, do: {b - 139, r}
  defp number(<<b, c, r::binary>>) when b in 247..250, do: {(b - 247) * 256 + c + 108, r}
  defp number(<<b, c, r::binary>>) when b in 251..254, do: {(251 - b) * 256 - c - 108, r}

  @doc "The contours of a glyph, in the form of `Vole.Font.curves/2`."
  def contours(cff, g, steps \\ @steps) do
    {local, vary} = elem(cff.fonts, select(cff.select, g))
    run(item(cff.programs, g), [], steps, [], %{cff: cff, local: local, vary: vary, stems: 0, at: {0, 0}, start: {0, 0}, pieces: [], done: [], points: @points})
  end

  # Which font of the list a glyph has.
  defp select(nil, _), do: 0
  defp select(<<0, list::binary>>, g), do: :binary.at(list, g)
  defp select(<<3, n::16, r::binary>>, g), do: range(r, g, 16, 8, n)
  defp select(<<4, n::32, r::binary>>, g), do: range(r, g, 32, 16, min(n, 0xFFFF))
  # At most so many ranges, because a font has at most 65,535 glyphs.
  defp range(b, g, wide, small, n) when n > 0 do
    <<a::size(^wide), i::size(^small), r::binary>> = b
    <<z::size(^wide), _::binary>> = r
    if g >= a and g < z, do: i, else: range(r, g, wide, small, n - 1)
  end

  # The program, the stack with its top first, the steps that are left, and the rest of each program that called this one.
  defp run(_, _, 0, _, _), do: raise(ArgumentError, "a letter of the font has too many steps")
  # `CFF2` has no operators for the end of a program and of a glyph.
  defp run("", _, _, [], s), do: finish(s)
  defp run("", st, n, [r | calls], s), do: run(r, st, n - 1, calls, s)
  # The numbers of `number/1` again, because a call for each one takes a half more time.
  defp run(<<b, r::binary>>, st, n, calls, s) when b in 32..246, do: run(r, [b - 139 | st], n - 1, calls, s)
  defp run(<<b, c, r::binary>>, st, n, calls, s) when b in 247..250, do: run(r, [(b - 247) * 256 + c + 108 | st], n - 1, calls, s)
  defp run(<<b, c, r::binary>>, st, n, calls, s) when b in 251..254, do: run(r, [(251 - b) * 256 - c - 108 | st], n - 1, calls, s)
  defp run(<<28, v::16-signed, r::binary>>, st, n, calls, s), do: run(r, [v | st], n - 1, calls, s)
  defp run(<<255, v::32-signed, r::binary>>, st, n, calls, s), do: run(r, [v / 65536 | st], n - 1, calls, s)
  defp run(<<11, _::binary>>, st, n, calls, s), do: run("", st, n - 1, calls, s)
  # An old way to put an accent on a letter (`seac`): how far the accent moves, and the places of both in the standard encoding.
  defp run(<<14, _::binary>>, [accent, base, dy, dx | _], n, _, s) do
    [base, accent] = for code <- [base, accent], do: contours(%{s.cff | names: nil}, named(s.cff.names, code), div(n, 2))
    move = fn {x, y} -> to(x + dx, y + dy); kind -> kind end
    finish(s) ++ base ++ for({start, pieces} <- accent, do: {move.(start), for(p <- pieces, do: p |> Tuple.to_list() |> Enum.map(move) |> List.to_tuple())})
  end
  defp run(<<14, _::binary>>, _, _, _, s), do: finish(s)
  defp run(<<op, r::binary>>, [i | st], n, calls, s) when op in [10, 29] do
    length(calls) >= @calls && raise ArgumentError, "a letter of the font has too many programs inside of each other"
    {count, _, _, _} = list = if op == 10, do: s.local, else: s.cff.global
    more = cond do count < 1240 -> 107; count < 33900 -> 1131; true -> 32768 end
    run(item(list, i + more), st, n - 1, [r | calls], s)
  end
  # Which list of regions the numbers of a `blend` have.
  defp run(<<15, r::binary>>, [i | _], n, calls, s), do: run(r, [], n - 1, calls, %{s | vary: i})
  defp run(<<16, r::binary>>, [0 | st], n, calls, s), do: run(r, st, n - 1, calls, s)
  # So many numbers, and behind all of them the changes of each one, a change for each region.
  defp run(<<16, r::binary>>, [count | st], n, calls, s) when count >= 0 do
    size(st)
    parts = elem(s.cff.regions, s.vary)
    st = if parts == [], do: st, else: (({changes, st} = Enum.split(st, count * length(parts))); blend(count, st, changes, parts))
    run(r, st, n - 1, calls, s)
  end
  defp run(<<12, 12, r::binary>>, [b, a | st], n, calls, s), do: run(r, [a / b | st], n - 1, calls, s)
  defp run(<<12, op, r::binary>>, st, n, calls, s), do: run(r, [], n - 1, calls, draw(s, flex(op, Enum.reverse(st))))
  # A first number too much is the width. So a move takes the top of the stack, and a hint counts pairs.
  defp run(<<21, r::binary>>, [y, x | _], n, calls, s), do: run(r, [], n - 1, calls, move(s, x, y))
  defp run(<<22, r::binary>>, [x | _], n, calls, s), do: run(r, [], n - 1, calls, move(s, x, 0))
  defp run(<<4, r::binary>>, [y | _], n, calls, s), do: run(r, [], n - 1, calls, move(s, 0, y))
  defp run(<<op, r::binary>>, st, n, calls, s) when op in [1, 3, 18, 23, 19, 20] do
    stems = s.stems + div(size(st), 2)
    # A mask has one bit for each hint so far.
    r = if op in [19, 20], do: from(r, div(stems + 7, 8)), else: r
    run(r, [], n - 1, calls, %{s | stems: stems})
  end
  defp run(<<op, r::binary>>, st, n, calls, s), do: (size(st); run(r, [], n - 1, calls, draw(s, path(op, Enum.reverse(st)))))

  defp blend(0, st, [], _), do: st
  defp blend(n, [v | st], changes, parts) do
    {v, changes} = Enum.reduce(parts, {v, changes}, fn part, {v, [d | changes]} -> {v + d * part, changes} end)
    [v | blend(n - 1, st, changes, parts)]
  end

  defp size(st), do: if(length(st) > @stack, do: raise(ArgumentError, "a letter of the font has too many numbers"), else: length(st))

  # The ways of the lines `{x, y}` and curves `{x, y, x, y, x, y}`, each one from the point before.
  defp path(5, l), do: lines(l)
  defp path(6, l), do: turns(l, true)
  defp path(7, l), do: turns(l, false)
  defp path(op, l) when op in [8, 24], do: curves(l)
  defp path(25, l), do: ({l, curve} = Enum.split(l, -6); lines(l) ++ curves(curve))
  defp path(26, l), do: (if rem(length(l), 4) == 1, do: up(tl(l), hd(l)), else: up(l, 0))
  defp path(27, l), do: (if rem(length(l), 4) == 1, do: right(tl(l), hd(l)), else: right(l, 0))
  defp path(30, l), do: bends(l, false)
  defp path(31, l), do: bends(l, true)

  defp lines([x, y | r]), do: [{x, y} | lines(r)]
  defp lines([]), do: []
  # Lines to the side (true) and up in turn.
  defp turns([d | r], side), do: [if(side, do: {d, 0}, else: {0, d}) | turns(r, not side)]
  defp turns([], _), do: []
  # Operator 24 has a line at the end.
  defp curves([a, b, c, d, e, f | r]), do: [{a, b, c, d, e, f} | curves(r)]
  defp curves(l), do: lines(l)
  defp up([b, c, d, f | r], a), do: [{a, b, c, d, 0, f} | up(r, 0)]
  defp up([], _), do: []
  defp right([a, c, d, e | r], b), do: [{a, b, c, d, e, 0} | right(r, 0)]
  defp right([], _), do: []
  # Curves that start to the side (true) and end upward, and the other way, in turn. The last one can have a fifth number.
  defp bends([a, c, d, e, f], side), do: bend(a, c, d, e, f, side)
  defp bends([a, c, d, e | r], side), do: bend(a, c, d, e, 0, side) ++ bends(r, not side)
  defp bends([], _), do: []
  defp bend(a, c, d, e, f, true), do: [{a, 0, c, d, f, e}]
  defp bend(a, c, d, e, f, false), do: [{0, a, c, d, e, f}]

  # Two curves that are nearly a line. The first operator is an old hint.
  defp flex(0, _), do: []
  defp flex(34, [a, b, h, c, d, e, f]), do: [{a, 0, b, h, c, 0}, {d, 0, e, -h, f, 0}]
  defp flex(35, l), do: l |> Enum.take(12) |> curves()
  defp flex(36, [a, b, c, d, e, f, g, h, i]), do: [{a, b, c, d, e, 0}, {f, 0, g, h, i, -(b + d + h)}]
  defp flex(37, [a, b, c, d, e, f, g, h, i, j, k]) do
    {x, y} = {a + c + e + g + i, b + d + f + h + j}
    [{a, b, c, d, e, f}, if(abs(x) > abs(y), do: {g, h, i, j, k, -y}, else: {g, h, i, j, -x, k})]
  end

  defp draw(s, ways) do
    points = s.points - length(ways)
    points < 0 && raise ArgumentError, "a letter of the font has too many points"
    {pieces, at} = Enum.reduce(ways, {s.pieces, s.at}, fn
      {a, b}, {l, {x, y}} -> p = to(x + a, y + b); {[{:line, p} | l], p}
      {a, b, c, d, e, f}, {l, {x, y}} -> {x, y} = c1 = to(x + a, y + b); {x, y} = c2 = to(x + c, y + d); p = to(x + e, y + f); {[{:cubic, c1, c2, p} | l], p}
    end)
    %{s | pieces: pieces, at: at, points: points}
  end
  defp move(%{at: {x, y}} = s, dx, dy), do: (at = to(x + dx, y + dy); %{close(s) | at: at, start: at})
  defp to(x, y) when abs(x) <= @far and abs(y) <= @far, do: {x, y}
  defp close(%{pieces: []} = s), do: s
  defp close(%{at: at, start: start} = s), do: %{s | pieces: [], done: [{start, Enum.reverse(if(at == start, do: s.pieces, else: [{:line, start} | s.pieces]))} | s.done]}
  defp finish(s), do: Enum.reverse(close(s).done)

  # The standard encoding as `{first code, last code, name of the first one}`. Names are numbers here, and the first 149 are those of this encoding.
  @standard [{32, 126, 1}, {161, 175, 96}, {177, 180, 111}, {182, 189, 115}, {191, 191, 123}, {193, 200, 124}, {202, 203, 132}, {205, 208, 134},
    {225, 225, 138}, {227, 227, 139}, {232, 235, 140}, {241, 241, 144}, {245, 245, 145}, {248, 251, 146}]
  # The glyph with the name of this code. The list of names starts with that of glyph 1, and has one for each of the `glyphs`.
  defp named({b, at, glyphs}, code) do
    [name] = for {a, z, name} <- @standard, code in a..z, do: name + code - a
    case at do
      # A list that the format has by itself, where the name is the glyph. The lists 1 and 2 have no letters for accents.
      0 -> name
      _ when at > 2 -> <<format, r::binary>> = from(b, at); find(r, name, 1, format, glyphs)
    end
  end
  defp find(<<name::16, _::binary>>, name, g, 0, _), do: g
  defp find(<<_::16, r::binary>>, name, g, 0, glyphs) when g < glyphs, do: find(r, name, g + 1, 0, glyphs)
  defp find(b, name, g, format, glyphs) when format in [1, 2] and g < glyphs do
    <<a::16, more::size(^format)-unit(8), r::binary>> = b
    if name in a..(a + more), do: g + name - a, else: find(r, name, g + more + 1, format, glyphs)
  end
end
