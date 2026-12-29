defmodule Vole.Basis.Uastc do
  @moduledoc false
  # UASTC LDR 4x4 of Basis Universal: blocks of 4 x 4 pixels in 16 bytes, to blocks of BC7 or to plain pixels. The rules are those of the UASTC specification, which is in the public domain.
  # A block of a mode or a pattern that does not exist is purple, as the specification has it, so no block raises. The hints for ETC1, ETC2 and BC1 are not read.
  # The first field of a block is in its lowest bits. So each block is turned around at first, and then one match gives all fields as small numbers, with the last field first.
  import Bitwise
  alias Vole.Basis.Tables

  @kinds Tables.kinds()
  @purple {255, 0, 255, 255}
  # The blocks for one task, at the least.
  @some 2048
  # The modes with parts. The mode 1 is one of them, because BC7 has two parts for it.
  @parts [1, 2, 3, 4, 7, 9, 16]
  @pairs2 Tables.pairs(2)
  @pairs3 Tables.pairs(3)
  @pairs5 Tables.pairs(5)
  @to5 Tables.rounded(5)
  @to7 Tables.rounded(7)
  @six Tables.six()
  @five Tables.five()

  @doc "The same blocks as BC7."
  def bc7(blocks), do: at_once(blocks, @some * 16, fn some -> for(<<block::binary-16 <- some>>, into: <<>>, do: block |> turn() |> one() |> turn()) end)

  @doc "The pixels of an image of this size as RGBA with 8 bits, row after row from the top. The blocks at the right and at the bottom can be larger than it."
  def pixels(blocks, {w, h}) do
    row = div(w + 3, 4) * 16
    all = at_once(blocks, max(div(@some * 16, row), 1) * row, fn some -> for(<<one::binary-size(^row) <- some>>, into: <<>>, do: rows(one, w * 4, <<>>, <<>>, <<>>, <<>>)) end)
    binary_part(all, 0, w * h * 4)
  end

  # The parts and the result are in memory together for a moment, so twice the result.
  defp at_once(blocks, size, fun) when byte_size(blocks) <= size, do: fun.(blocks)
  defp at_once(blocks, size, fun) do
    0..div(byte_size(blocks) - 1, size)
    |> Task.async_stream(&fun.(binary_part(blocks, &1 * size, min(size, byte_size(blocks) - &1 * size))), timeout: :infinity)
    |> Enum.map(fn {:ok, part} -> part end) |> IO.iodata_to_binary()
  end

  defp rows(<<block::binary-16, rest::binary>>, w, a, b, c, d) do
    [a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3] = block |> turn() |> colors()
    rows(rest, w, <<a::binary, a0::32, a1::32, a2::32, a3::32>>, <<b::binary, b0::32, b1::32, b2::32, b3::32>>, <<c::binary, c0::32, c1::32, c2::32, c3::32>>, <<d::binary, d0::32, d1::32, d2::32, d3::32>>)
  end
  defp rows(<<>>, w, a, b, c, d), do: <<binary_part(a, 0, w)::binary, binary_part(b, 0, w)::binary, binary_part(c, 0, w)::binary, binary_part(d, 0, w)::binary>>

  # All 16 bytes in the other order.
  defp turn(<<a::32, b::32, c::32, d::32>>), do: <<d::little-32, c::little-32, b::little-32, a::little-32>>

  # --- the fields of a block ---

  # `{more, ends, low, high}` for a mode with one part: `more` is the channel of the second plane, and `low` and `high` have the weights of 8 pixels each, the first one in the lowest bits.
  # `{more, ends, low}` for a mode with parts: `more` is the number of the pattern, `ends` has those of each part, and `low` all weights without the bits that the pattern leaves out.
  # The ends of a part are `{r, r, g, g, b, b, a, a}`, from 0 to 255.
  for {mode, start, more, kind, bits, count, weight, planes} <- Tables.modes() do
    var = fn name, n -> Macro.var(:"#{name}#{n}", __MODULE__) end
    field = fn v, size -> quote(do: unquote(v) :: size(unquote(size))) end
    {many, sizes, _} = if kind == :bits, do: {count, nil, nil}, else: Tables.group(kind)
    groups = if kind == :bits, do: [], else: Enum.chunk_every(0..(count - 1), many)
    pixel = weight * planes
    weights = cond do
      # The first weight of each plane has its highest bit left out.
      mode in @parts -> [field.(quote(do: low), 16 * weight - Map.get(%{1 => 1, 3 => 3}, mode, 2))]
      planes == 1 -> [field.(quote(do: first), pixel - 1), field.(quote(do: low), 7 * pixel), field.(quote(do: high), 8 * pixel)]
      weight == 1 -> [field.(quote(do: low), 7 * pixel), field.(quote(do: high), 8 * pixel)]
      true -> [field.(quote(do: first), 1), field.(quote(do: second), 1), field.(quote(do: low), 7 * pixel), field.(quote(do: high), 8 * pixel)]
    end
    fields = [field.(quote(do: _), start)] ++ if(more > 0, do: [field.(quote(do: more), more)], else: []) ++
      for({g, n} <- Enum.with_index(groups), do: field.(var.(:g, n), elem(sizes, length(g)))) ++ for(n <- 0..(count - 1), do: field.(var.(:e, n), bits)) ++ weights
    used = Enum.sum_by(fields, fn {:"::", _, [_, {:size, _, [size]}]} -> size end)
    # What the trits or quints and the bits of each end are together.
    split = for {g, n} <- Enum.with_index(groups) do
      names = for i <- 0..(many - 1), do: if(i < length(g), do: var.(:t, n * many + i), else: quote(do: _))
      quote do: {unquote_splicing(names)} = elem(unquote(Macro.escape(elem(Tables.group(kind), 2))), unquote(var.(:g, n)))
    end
    table = Macro.escape(Tables.ends(kind, bits))
    value = fn n ->
      e = var.(:e, n)
      cond do kind != :bits -> quote(do: elem(unquote(table), unquote(var.(:t, n)) <<< unquote(bits) ||| unquote(e))); bits == 8 -> e; true -> quote(do: elem(unquote(table), unquote(e))) end
    end
    parts = case mode do 3 -> 3; m when m in [2, 4, 7, 9, 16] -> 2; _ -> 1 end
    ends = for part <- Enum.chunk_every(0..(count - 1), div(count, parts)) do
      case Enum.map(part, value) do
        [l, h, a, b] -> quote(do: (l = unquote(l); h = unquote(h); {l, h, l, h, l, h, unquote(a), unquote(b)}))
        [_, _, _, _, _, _] = rgb -> quote(do: {unquote_splicing(rgb), 255, 255})
        all -> quote(do: {unquote_splicing(all)})
      end
    end
    # The mode 17 always has its alpha in the second plane.
    more = cond do more > 0 -> quote(do: more); mode == 17 -> 3; true -> 0 end
    low = cond do planes == 1 -> quote(do: low <<< unquote(pixel) ||| first); weight == 1 -> quote(do: low <<< 2); true -> quote(do: low <<< 4 ||| second <<< 2 ||| first) end
    answer = if mode in @parts, do: quote(do: {unquote(more), {unquote_splicing(ends)}, low}), else: quote(do: {unquote(more), unquote(hd(ends)), unquote(low), high})
    defp weights(unquote(mode)), do: {unquote(weight), unquote(Macro.escape(Tables.shares(weight)))}
    if mode in @parts do
      patterns = Tables.patterns(mode, weight)
      defp pattern(unquote(mode), n) when n < unquote(tuple_size(patterns)), do: elem(unquote(Macro.escape(patterns)), n)
    end
    defp fields(unquote(mode), <<_::size(unquote(128 - used)), unquote_splicing(Enum.reverse(fields))>>) do
      unquote_splicing(split)
      unquote(answer)
    end
  end
  defp pattern(_, _), do: nil
  defp solid(<<_::91, a::8, b::8, g::8, r::8, _::5>>), do: {r, g, b, a}

  # The weights with 0 in the places that the pattern leaves out, and without other places.
  defp grow(s, [at | rest]), do: grow(s >>> at <<< (at + 1) ||| (s &&& (1 <<< at) - 1), rest)
  defp grow(s, []), do: s
  defp cut(s, [at | rest]), do: cut(s >>> (at + 1) <<< at ||| (s &&& (1 <<< at) - 1), rest)
  defp cut(s, []), do: s

  # --- to BC7 ---

  # A block of BC7, which is turned around too.
  defp one(<<_::121, first::7>> = block) do
    case elem(@kinds, first) do
      8 -> block |> solid() |> flat()
      19 -> flat(@purple)
      mode when mode in [0, 5, 18] -> ({_, e, low, high} = fields(mode, block); mode6(Tuple.insert_at(Tuple.insert_at(rgb(e), 8, 127), 9, 127), four(mode, low), four(mode, high)))
      mode when mode in [10, 12, 14, 15] -> ({_, e, low, high} = fields(mode, block); mode6(rgba7(e), four(mode, low), four(mode, high)))
      mode when mode in [6, 11, 13, 17] -> ({channel, e, low, high} = fields(mode, block); two_planes(mode, channel, e, low, high))
      mode -> ({n, ends, s} = fields(mode, block); parts(mode, pattern(mode, n), ends, s))
    end
  end

  # The 8 weights with 4 bits each.
  defp four(5, s), do: four(s, @pairs3, 6)
  defp four(12, s), do: four(s, @pairs3, 6)
  defp four(14, s), do: four(s, @pairs2, 4)
  defp four(18, s), do: four(s, @pairs5, 10)
  defp four(_, s), do: s
  defp four(s, pairs, bits) do
    most = (1 <<< bits) - 1
    elem(pairs, s &&& most) ||| elem(pairs, s >>> bits &&& most) <<< 8 ||| elem(pairs, s >>> (2 * bits) &&& most) <<< 16 ||| elem(pairs, s >>> (3 * bits)) <<< 24
  end

  # Each color of BC7 has a last bit for all of its channels. The better one is taken, and 0 when both are as good.
  for {name, bits} <- [last5: 5, last6: 6, last7: 7] do
    {near, worse} = Tables.last(bits)
    defp unquote(name)(v, last), do: elem(unquote(Macro.escape(near)), v <<< 1 ||| last)
    defp unquote(:"#{name}?")(v), do: elem(unquote(Macro.escape(worse)), v)
  end
  defp bit(worse) when worse > 0, do: 1
  defp bit(_), do: 0

  defp rgb({r0, r1, g0, g1, b0, b1, _, _}) do
    p = bit(last7?(r0) + last7?(g0) + last7?(b0))
    q = bit(last7?(r1) + last7?(g1) + last7?(b1))
    {p, q, last7(r0, p), last7(r1, q), last7(g0, p), last7(g1, q), last7(b0, p), last7(b1, q)}
  end
  defp rgba7({r0, r1, g0, g1, b0, b1, a0, a1}) do
    p = bit(last7?(r0) + last7?(g0) + last7?(b0) + last7?(a0))
    q = bit(last7?(r1) + last7?(g1) + last7?(b1) + last7?(a1))
    {p, q, last7(r0, p), last7(r1, q), last7(g0, p), last7(g1, q), last7(b0, p), last7(b1, q), last7(a0, p), last7(a1, q)}
  end
  defp rgba5({r0, r1, g0, g1, b0, b1, a0, a1}) do
    p = bit(last5?(r0) + last5?(g0) + last5?(b0) + last5?(a0))
    q = bit(last5?(r1) + last5?(g1) + last5?(b1) + last5?(a1))
    {p, q, last5(r0, p), last5(r1, q), last5(g0, p), last5(g1, q), last5(b0, p), last5(b1, q), last5(a0, p), last5(a1, q)}
  end
  defp shared({r0, r1, g0, g1, b0, b1, _, _}) do
    p = bit(last6?(r0) + last6?(g0) + last6?(b0) + last6?(r1) + last6?(g1) + last6?(b1))
    {p, last6(r0, p), last6(r1, p), last6(g0, p), last6(g1, p), last6(b0, p), last6(b1, p)}
  end

  # The first weight has one bit less.
  defp mode6({p, q, r0, r1, g0, g1, b0, b1, a0, a1}, low, high), do:
    <<high::32, low >>> 4::28, low::3, q::1, p::1, a1::7, a0::7, b1::7, b0::7, g1::7, g0::7, r1::7, r0::7, 64::7>>
  defp mode5(turned, {r0, r1, g0, g1, b0, b1, a0, a1}, colors, alphas), do:
    <<alphas >>> 2::30, alphas::1, colors >>> 2::30, colors::1, a1::8, a0::8, seven(b1)::7, seven(b0)::7, seven(g1)::7, seven(g0)::7, seven(r1)::7, seven(r0)::7, turned::2, 32::6>>

  # BC7 has the channel of the second plane in the place of alpha.
  defp two_planes(mode, channel, {r0, r1, g0, g1, b0, b1, a0, a1} = e, low, high) do
    e = case channel do 0 -> {a0, a1, g0, g1, b0, b1, r0, r1}; 1 -> {r0, r1, a0, a1, b0, b1, g0, g1}; 2 -> {r0, r1, g0, g1, a0, a1, b0, b1}; 3 -> e end
    {bits, _} = weights(mode)
    mode5(channel + 1, e, plane(bits, low) ||| plane(bits, high) <<< 16, plane(bits, low >>> bits) ||| plane(bits, high >>> bits) <<< 16)
  end
  # The first of each two weights, with 2 bits each.
  defp plane(1, s), do: (s &&& 0x5555) * 3
  defp plane(2, s) do
    s = s &&& 0x33333333
    s = (s ||| s >>> 2) &&& 0x0F0F0F0F
    s = (s ||| s >>> 4) &&& 0x00FF00FF
    (s ||| s >>> 8) &&& 0xFFFF
  end

  defp parts(_, nil, _, _), do: flat(@purple)
  defp parts(mode, {number, _, short, sets, cut}, ends, s) do
    {ends, s} = sets(sets, ends, grow(s, short), [])
    pack(mode, number, ends, cut(s, cut))
  end
  # The ends of each part of BC7, the last one first. When the bit that must be 0 is 1, the two ends change their places, and each weight is counted from the other one.
  defp sets([{part, bit, all} | rest], ends, s, done) do
    {r0, r1, g0, g1, b0, b1, a0, a1} = e = elem(ends, part)
    if (s &&& bit) == 0, do: sets(rest, ends, s, [e | done]), else: sets(rest, ends, bxor(s, all), [{r1, r0, g1, g0, b1, b0, a1, a0} | done])
  end
  defp sets([], _, s, done), do: {done, s}

  # The mode 3 of BC7.
  defp pack(mode, number, [f, e], s) when mode in [1, 4] do
    {p0, q0, r0, r1, g0, g1, b0, b1} = rgb(e)
    {p1, q1, r2, r3, g2, g3, b2, b3} = rgb(f)
    <<s::30, q1::1, p1::1, q0::1, p0::1, b3::7, b2::7, b1::7, b0::7, g3::7, g2::7, g1::7, g0::7, r3::7, r2::7, r1::7, r0::7, number::6, 8::4>>
  end
  # The mode 1 of BC7, where both ends share the last bit.
  defp pack(2, number, [f, e], s) do
    {p, r0, r1, g0, g1, b0, b1} = shared(e)
    {q, r2, r3, g2, g3, b2, b3} = shared(f)
    <<s::46, q::1, p::1, b3::6, b2::6, b1::6, b0::6, g3::6, g2::6, g1::6, g0::6, r3::6, r2::6, r1::6, r0::6, number::6, 2::2>>
  end
  # The mode 7 of BC7.
  defp pack(mode, number, [f, e], s) when mode in [9, 16] do
    {p0, q0, r0, r1, g0, g1, b0, b1, a0, a1} = rgba5(e)
    {p1, q1, r2, r3, g2, g3, b2, b3, a2, a3} = rgba5(f)
    <<s::30, q1::1, p1::1, q0::1, p0::1, a3::5, a2::5, a1::5, a0::5, b3::5, b2::5, b1::5, b0::5, g3::5, g2::5, g1::5, g0::5, r3::5, r2::5, r1::5, r0::5, number::6, 128::8>>
  end
  # The mode 2 of BC7, with three parts and no last bits.
  defp pack(_, number, [{r4, r5, g4, g5, b4, b5, _, _}, {r2, r3, g2, g3, b2, b3, _, _}, {r0, r1, g0, g1, b0, b1, _, _}], s), do:
    <<s::29, five(b5)::5, five(b4)::5, five(b3)::5, five(b2)::5, five(b1)::5, five(b0)::5, five(g5)::5, five(g4)::5, five(g3)::5, five(g2)::5, five(g1)::5, five(g0)::5,
      five(r5)::5, five(r4)::5, five(r3)::5, five(r2)::5, five(r1)::5, five(r0)::5, number::6, 4::3>>
  defp five(v), do: elem(@to5, v)
  defp seven(v), do: elem(@to7, v)

  # One color, exact in the mode 5 when the mode 6 is not.
  defp flat({r, g, b, a}) do
    {{r6, r7}, {g6, g7}, {b6, b7}, {a6, a7}} = {elem(@six, r), elem(@six, g), elem(@six, b), elem(@six, a)}
    even = elem(r6, 0) + elem(g6, 0) + elem(b6, 0) + elem(a6, 0)
    odd = elem(r7, 0) + elem(g7, 0) + elem(b7, 0) + elem(a7, 0)
    cond do
      even > 0 and odd > 0 -> flat5(elem(@five, r), elem(@five, g), elem(@five, b), a)
      odd < even -> flat6(1, r7, g7, b7, a7)
      true -> flat6(0, r6, g6, b6, a6)
    end
  end
  defp flat6(p, {_, {r0, r1}}, {_, {g0, g1}}, {_, {b0, b1}}, {_, {a0, a1}}), do: mode6({p, p, r0, r1, g0, g1, b0, b1, a0, a1}, 0x55555555, 0x55555555)
  defp flat5({r0, r1}, {g0, g1}, {b0, b1}, a), do: <<0::31, 0x55555555::31, a::8, a::8, b1::7, b0::7, g1::7, g0::7, r1::7, r0::7, 0::2, 32::6>>

  # --- to pixels ---

  # The 16 pixels, each one as the number of its four bytes.
  defp colors(<<_::121, first::7>> = block) do
    case elem(@kinds, first) do
      8 -> block |> solid() |> same()
      19 -> same(@purple)
      mode when mode in @parts -> ({n, ends, s} = fields(mode, block); mixed(mode, pattern(mode, n), ends, s))
      mode when mode in [6, 11, 13, 17] ->
        {channel, e, low, high} = fields(mode, block)
        {bits, shares} = weights(mode)
        line = line(e)
        other = 0xFF <<< (24 - 8 * channel)
        both(8, low, bits, shares, line, other, both(8, high, bits, shares, line, other, []))
      mode ->
        {_, e, low, high} = fields(mode, block)
        {bits, shares} = weights(mode)
        line = line(e)
        run(8, low, bits, shares, line, run(8, high, bits, shares, line, []))
    end
  end
  defp same({r, g, b, a}), do: List.duplicate(r <<< 24 ||| g <<< 16 ||| b <<< 8 ||| a, 16)

  defp mixed(_, nil, _, _), do: same(@purple)
  defp mixed(mode, {_, parts, short, _, _}, ends, s) do
    {bits, shares} = weights(mode)
    mix(parts, grow(s, short), bits, shares, ends |> Tuple.to_list() |> Enum.map(&line/1) |> List.to_tuple())
  end
  defp mix([part | rest], s, bits, shares, lines), do: [color(elem(lines, part), elem(shares, s &&& (1 <<< bits) - 1)) | mix(rest, s >>> bits, bits, shares, lines)]
  defp mix([], _, _, _, _), do: []
  defp run(0, _, _, _, _, rest), do: rest
  defp run(n, s, bits, shares, line, rest), do: [color(line, elem(shares, s &&& (1 <<< bits) - 1)) | run(n - 1, s >>> bits, bits, shares, line, rest)]
  # One channel takes the weight of the second plane.
  defp both(0, _, _, _, _, _, rest), do: rest
  defp both(n, s, bits, shares, line, other, rest) do
    most = (1 <<< bits) - 1
    {one, two} = {color(line, elem(shares, s &&& most)), color(line, elem(shares, s >>> bits &&& most))}
    [bxor(one, bxor(one, two) &&& other) | both(n - 1, s >>> (2 * bits), bits, shares, line, other, rest)]
  end

  # The ends have 16 bits for this, and the shares are parts of 64, so 14 bits go away.
  defp line({r0, r1, g0, g1, b0, b1, a0, a1}), do: {r0 * 0x4040 + 32, (r1 - r0) * 0x101, g0 * 0x4040 + 32, (g1 - g0) * 0x101, b0 * 0x4040 + 32, (b1 - b0) * 0x101, a0 * 0x4040 + 32, (a1 - a0) * 0x101}
  defp color({r, r1, g, g1, b, b1, a, a1}, share), do:
    (r + r1 * share) >>> 14 <<< 24 ||| (g + g1 * share) >>> 14 <<< 16 ||| (b + b1 * share) >>> 14 <<< 8 ||| (a + a1 * share) >>> 14
end
