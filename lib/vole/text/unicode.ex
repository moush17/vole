defmodule Vole.Text.Unicode do
  @moduledoc false
  # What Unicode 18.0.0 says about a text: the properties of a character, the direction of each one (UAX 9), the places where a line can end (UAX 14)
  # and the ends of words (UAX 29). The clusters, which a person sees as one letter, are those of `String.graphemes/1`.
  #
  # A character is a number, as in `String.to_charlist/1`. A text can come from a stranger: the time of each function grows with the length of the text only,
  # and bytes that are not UTF-8 raise an `ArgumentError` with their place.
  import Bitwise

  # tools/unicode.exs makes this file.
  @file_name "registry/unicode.bin"
  @external_resource @file_name
  @data (try do @file_name |> File.read!() |> :erlang.binary_to_term() rescue ArgumentError -> raise "#{@file_name} is wrong or cut off. Get it again, or make it with tools/unicode.exs" end)
  @index @data.index
  @blocks @data.blocks
  @mirrors @data.mirrors
  @brackets @data.brackets
  @indic @data.indic
  @scripts for {a, b, list} <- @data.scripts, c <- a..b, into: %{}, do: {c, list}

  [directions, lines, scripts, joinings, words] = Enum.map(@data.names, &List.to_tuple/1)
  sets = for <<a, b, c, d, e, f, flags::16 <- @data.sets>>, do: {elem(directions, a), elem(lines, b), elem(scripts, c), elem(joinings, d), e, elem(words, f), flags}
  @sets List.to_tuple(sets)

  # The two tables for `units/4`: the class of each set, one more property, and how a mark stands to it. A `:mark` or `:zwj` is a part of the character before it,
  # but an `:alone` takes none. LB1 and LB10 are in the first table. It cuts some classes in two, because the rules ask for more than the class:
  # wide brackets (:OPW, :CPW), quotation marks that open and close (:QUI, :QUF), and emoji of the future (:XP is as :ID, :XA as :AL). The second property is the width.
  @lines sets |> Enum.map(fn {_, class, _, _, _, _, flags} ->
    wide = (flags &&& 4) != 0
    case class do
      :ZWJ -> {:AL, false, :zwj}
      :CM -> {:AL, false, :mark}
      :SA when (flags &&& 3) != 0 -> {:AL, false, :mark}
      _ when class in [:AI, :SG, :XX, :SA] and (flags &&& 264) == 264 -> {:XA, wide, :base}
      _ when class in [:AI, :SG, :XX, :SA] -> {:AL, wide, :base}
      :ID when (flags &&& 264) == 264 -> {:XP, wide, :base}
      :CJ -> {:NS, wide, :base}
      :OP when wide -> {:OPW, wide, :base}
      :CP when wide -> {:CPW, wide, :base}
      :QU when (flags &&& 64) != 0 -> {:QUI, wide, :base}
      :QU when (flags &&& 128) != 0 -> {:QUF, wide, :base}
      _ when class in [:BK, :CR, :LF, :NL, :SP, :ZW] -> {class, wide, :alone}
      _ -> {class, wide, :base}
    end
  end) |> List.to_tuple()
  # The second property is that of an emoji with a picture.
  @words sets |> Enum.map(fn {_, _, _, _, _, class, flags} ->
    kind = case class do
      :zwj -> :zwj
      _ when class in [:extend, :format] -> :mark
      _ when class in [:cr, :lf, :newline] -> :alone
      _ -> :base
    end
    {class, (flags &&& 8) != 0, kind}
  end) |> List.to_tuple()

  @doc """
  The properties of a character: `{direction, line, script, joining, combining, word, flags}`.

  - `direction`: its class in UAX 9, such as `:L`, `:AL` or `:EN`. `line`: its class in UAX 14, such as `:ID`
  - `script`: the four letters of ISO 15924, such as `:Latn`. `joining`: how an Arabic letter joins, `:U`, `:R`, `:L`, `:D`, `:C` or `:T`
  - `combining`: the number of its combining class. `word`: its class in UAX 29 in small letters, such as `:aletter`
  - `flags`: the sum of 1 (`Mn` or `Me`, a mark), 2 (`Mc`, a mark with a width), 4 (an East Asian width of `F`, `W` or `H`), 8 (`Extended_Pictographic`),
    16 (`Emoji_Presentation`), 32 (`Default_Ignorable_Code_Point`), 64 (`Pi`), 128 (`Pf`) and 256 (not assigned)
  """
  def of(char), do: elem(@sets, set(char))

  # The number of the set of a character. The table has two steps: a block for each 128 characters, and the sets in a block.
  defp set(char) when char in 0..0x10FFFF do
    block = char >>> 7
    <<_::binary-size(^block)-unit(16), block::16, _::binary>> = @index
    place = block * 128 + (char &&& 127)
    <<_::binary-size(^place)-unit(16), n::16, _::binary>> = @blocks
    n
  end
  defp set(char), do: raise(ArgumentError, "a character is a number from 0 to 0x10FFFF, not #{inspect(char)}")

  @doc "The character that looks like this one in a mirror, for text from right to left. A character with no partner gives itself."
  def mirror(char), do: Map.get(@mirrors, char, char)

  @doc "`{:open, partner}` or `{:close, partner}` for a bracket that comes in a pair, or `nil`."
  def bracket(char), do: Map.get(@brackets, char)

  @doc false
  # The ranges of `IndicSyllabicCategory.txt` with their place from `IndicPositionalCategory.txt`, or `nil`: `{from, to, :Vowel_Dependent, :Left}`. The shaper is compiled with them.
  def indic, do: @indic

  @doc "The scripts that use this character. Most characters have one."
  def scripts(char), do: Map.get_lazy(@scripts, char, fn -> [elem(of(char), 2)] end)

  # ---- Direction, UAX 9

  @doc """
  The direction of one paragraph, a list of characters: `{level of the paragraph, levels}` with one level for each character. An even level goes from left to right,
  an odd one from right to left. `direction` is `:ltr`, `:rtl`, or `:auto` for that of the first letter with a direction.

  The spaces at the end have the level of the paragraph, as if the text is one line (rule L1). When a line ends before the text does, the spaces at its end take that level too.
  A control character for directions, which has no level in UAX 9, takes that of the character before it.
  """
  def levels(chars, direction) when is_list(chars) and direction in [:auto, :ltr, :rtl] do
    if direction != :rtl and plain?(chars) do
      {0, List.duplicate(0, length(chars))}
    else
      types = Enum.map(chars, &elem(of(&1), 0))
      base = case direction do
        :auto -> if first(types, 0) in [:R, :AL], do: 1, else: 0
        :ltr -> 0
        :rtl -> 1
      end
      levels = chars |> explicit(types, base) |> Enum.reduce([], &resolve/2) |> List.keysort(0)
      {base, types |> Enum.zip(levels) |> Enum.reduce({[], base}, &before/2) |> elem(0) |> ends(base, true, [])}
    end
  end

  # Left to right only, with no control character: all levels are 0.
  defp plain?([c | rest]), do: elem(of(c), 0) not in [:R, :AL, :AN, :LRE, :RLE, :LRO, :RLO, :PDF, :LRI, :RLI, :FSI, :PDI] and plain?(rest)
  defp plain?([]), do: true

  # P2: the first letter with a direction, outside of isolates. `depth` counts them.
  defp first([t | _], 0) when t in [:L, :R, :AL], do: t
  defp first([:B | _], _), do: nil
  defp first([t | rest], depth) when t in [:LRI, :RLI, :FSI], do: first(rest, depth + 1)
  defp first([:PDI | rest], depth), do: first(rest, max(depth - 1, 0))
  defp first([_ | rest], depth), do: first(rest, depth)
  defp first([], _), do: nil

  # X1 to X8, and X10: gives the isolating run sequences, each one as {level, sos, eos, items from the last to the first}. An item is {place, type, char}.
  # `s` has the stack of {level, override, sequence of the isolate that began here, or nil}, `isolates` and `embeddings` count those that are too deep,
  # `run` for the sequence that is open, `last` for the level before, and `done`.
  @deepest 125
  defp explicit(chars, types, base) do
    s = %{stack: [{base, nil, nil}], isolates: 0, embeddings: 0, run: nil, last: base, done: []}
    s = explicit(chars, types, 0, base, fsi(types), s)
    close(s, base).done
  end

  defp explicit([c | chars], [t | types], i, base, fsi, s) do
    [{level, override, _} | below] = s.stack
    {t, fsi} = if t == :FSI, do: {hd(fsi), tl(fsi)}, else: {t, fsi}
    s = case t do
      _ when t in [:RLE, :LRE, :RLO, :LRO] ->
        new = next(level, t in [:RLE, :RLO])
        s = cond do
          new <= @deepest and s.isolates == 0 and s.embeddings == 0 -> %{s | stack: [{new, %{RLO: :R, LRO: :L}[t], nil} | s.stack]}
          s.isolates == 0 -> %{s | embeddings: s.embeddings + 1}
          true -> s
        end
        gone(s, i)
      _ when t in [:RLI, :LRI] ->
        s = put(s, level, {i, override || t, c})
        new = next(level, t == :RLI)
        if new <= @deepest and s.isolates == 0 and s.embeddings == 0,
          do: %{s | stack: [{new, nil, s.run} | s.stack], run: nil},
          else: %{s | isolates: s.isolates + 1}
      :PDI ->
        s = cond do
          s.isolates > 0 -> %{s | isolates: s.isolates - 1}
          true ->
            case Enum.drop_while(s.stack, &(elem(&1, 2) == nil)) do
              [] -> s
              [{_, _, run} | [{level, _, _} | _] = stack] -> %{finish(s, level) | stack: stack, embeddings: 0, run: run}
            end
        end
        [{level, override, _} | _] = s.stack
        put(s, level, {i, override || t, c})
      :PDF ->
        gone(cond do
          s.isolates > 0 -> s
          s.embeddings > 0 -> %{s | embeddings: s.embeddings - 1}
          elem(hd(s.stack), 2) == nil and below != [] -> %{s | stack: below}
          true -> s
        end, i)
      :BN -> gone(s, i)
      # The end of a paragraph ends all that is open.
      :B -> s |> close(base) |> Map.merge(%{stack: [{base, nil, nil}], isolates: 0, embeddings: 0}) |> put(base, {i, :B, c})
      _ -> put(s, level, {i, override || t, c})
    end
    explicit(chars, types, i + 1, base, fsi, s)
  end
  defp explicit([], [], _, _, _, s), do: s

  # The next odd level or the next even one.
  defp next(level, true), do: (level + 1) ||| 1
  defp next(level, false), do: (level + 2) &&& bnot(1)

  defp gone(s, i), do: %{s | done: [{:gone, i} | s.done]}
  defp put(%{run: {level, sos, items}} = s, level, item), do: %{s | run: {level, sos, [item | items]}, last: level}
  defp put(s, level, item), do: %{finish(s, level) | run: {level, side(max(level, s.last)), [item]}, last: level}
  # Ends the open sequence. `level` is that of the character after it.
  defp finish(%{run: nil} = s, _), do: s
  defp finish(%{run: {level, sos, items}} = s, next), do: %{s | run: nil, done: [{level, sos, side(max(level, next)), items} | s.done]}
  # At the end of the text, the sequences whose isolate did not end are still in the stack.
  defp close(s, base), do: Enum.reduce(s.stack, finish(s, base), fn {_, _, run}, s -> finish(%{s | run: run}, base) end)
  defp side(level), do: if((level &&& 1) == 1, do: :R, else: :L)

  # X5c: what each FSI is, :RLI or :LRI, by the first letter inside of it. One walk from the end, with the answer of each open isolate in a stack.
  defp fsi(types) do
    {_, _, found} = types |> Enum.reverse() |> Enum.reduce({nil, [], []}, fn
      :PDI, {now, stack, found} -> {nil, [now | stack], found}
      t, {now, stack, found} when t in [:LRI, :RLI, :FSI] ->
        found = if t == :FSI, do: [if(now in [:R, :AL], do: :RLI, else: :LRI) | found], else: found
        case stack do
          [outer | stack] -> {outer, stack, found}
          [] -> {nil, [], found}
        end
      :B, {_, _, found} -> {nil, [], found}
      t, {_, stack, found} when t in [:L, :R, :AL] -> {t, stack, found}
      _, s -> s
    end)
    found
  end

  # W1 to N2, I1 and I2 on one sequence. Puts {place, level} for each item before `out`.
  defp resolve({:gone, i}, out), do: [{i, nil} | out]
  defp resolve({level, sos, eos, items}, out) do
    dir = side(level)
    items |> Enum.reverse() |> numbers(sos, sos, []) |> Enum.reverse() |> terminators(false, sos, []) |> Enum.reverse()
    |> pairs(dir, sos) |> neutrals(level, dir, sos, eos, out)
  end

  # W1 to W4. An item becomes {place, type, kind}, where the kind is :nsm for a mark, or the bracket. `last` is the type before, `strong` the last letter.
  defp numbers([{i, t, c} | rest], last, strong, out) do
    {t, kind, strong} = case t do
      :NSM when last in [:LRI, :RLI, :PDI] -> {:ON, :nsm, strong}
      :NSM -> {last, :nsm, strong}
      :EN when strong == :AL -> {:AN, nil, strong}
      :AL -> {:R, nil, :AL}
      _ when t in [:L, :R] -> {t, nil, t}
      _ when t in [:ES, :CS] -> {number(t, last, rest, strong), nil, strong}
      :ON -> {t, pair(c), strong}
      _ -> {t, nil, strong}
    end
    numbers(rest, t, strong, [{i, t, kind} | out])
  end
  defp numbers([], _, _, out), do: out

  # A bracket as {:open | :close, the closing one}. U+232A and U+3009 are the same one.
  defp pair(c) do
    case bracket(c) do
      {:open, close} -> {:open, same(close)}
      {:close, _} -> {:close, same(c)}
      nil -> nil
    end
  end
  defp same(0x232A), do: 0x3009
  defp same(c), do: c

  defp number(_, :EN, [{_, :EN, _} | _], strong) when strong != :AL, do: :EN
  defp number(:CS, :AN, [{_, :EN, _} | _], :AL), do: :AN
  defp number(:CS, :AN, [{_, :AN, _} | _], _), do: :AN
  defp number(t, _, _, _), do: t

  # W5 to W7. `number` says that an EN is before this place.
  defp terminators([{i, :EN, kind} | rest], _, strong, out), do: terminators(rest, true, strong, [{i, en(strong), kind} | out])
  defp terminators([{i, :ET, kind} | rest], true, strong, out), do: terminators(rest, true, strong, [{i, en(strong), kind} | out])
  defp terminators([{_, :ET, _} | _] = list, false, strong, out) do
    {row, rest} = Enum.split_while(list, &(elem(&1, 1) == :ET))
    t = if match?([{_, :EN, _} | _], rest), do: en(strong), else: :ON
    terminators(rest, false, strong, Enum.reduce(row, out, fn {i, _, kind}, out -> [{i, t, kind} | out] end))
  end
  defp terminators([{i, t, kind} | rest], _, strong, out) do
    t = if t in [:ES, :CS], do: :ON, else: t
    terminators(rest, false, if(t in [:L, :R], do: t, else: strong), [{i, t, kind} | out])
  end
  defp terminators([], _, _, out), do: out
  defp en(:L), do: :L
  defp en(_), do: :EN

  # N0. The pairs first, as a map from both places to what is inside: a letter of the direction `dir` ({true, _}) or of the other one ({_, true}).
  defp pairs(items, dir, sos) do
    if Enum.any?(items, &is_tuple(elem(&1, 2))) do
      case match(items, dir, [{nil, nil, false, false}], %{}) do
        found when found == %{} -> items
        found -> brackets(items, found, dir, sos, nil, [])
      end
    else
      items
    end
  end

  # BD16. The stack has {closing bracket, place, letter of dir inside, letter of the other direction inside}. The last entry is for the text outside of all.
  # Not more than 63 brackets are open, or no pair counts.
  defp match([{i, _, {:open, close}} | rest], dir, stack, found) do
    if length(stack) > 63, do: %{}, else: match(rest, dir, [{close, i, false, false} | stack], found)
  end
  defp match([{i, _, {:close, close}} | rest], dir, stack, found) do
    case Enum.split_while(stack, &(elem(&1, 0) != close)) do
      {_, []} -> match(rest, dir, stack, found)
      {inner, [{_, from, a, b}, {c, at, same, other} | stack]} ->
        {a, b} = Enum.reduce(inner, {a, b}, fn {_, _, x, y}, {a, b} -> {a or x, b or y} end)
        match(rest, dir, [{c, at, same or a, other or b} | stack], Map.merge(found, %{from => {a, b}, i => from}))
    end
  end
  defp match([{_, t, _} | rest], dir, [{c, at, same, other} | stack], found) when t in [:L, :R, :EN, :AN] do
    t = strong(t)
    match(rest, dir, [{c, at, same or t == dir, other or t != dir} | stack], found)
  end
  defp match([_ | rest], dir, stack, found), do: match(rest, dir, stack, found)
  defp match([], _, _, found), do: found

  # A pair takes the direction `dir` when that one is inside, else that of the letter before it. With no letter inside, N1 and N2 do it.
  # Marks after a bracket go with it: `now` is the direction that the bracket has got. `last` is the last letter.
  defp brackets([{i, t, kind} | rest], found, dir, last, now, out) do
    now = case {kind, found} do
      {:nsm, _} -> now
      {_, %{^i => {true, _}}} -> dir
      {_, %{^i => {_, true}}} -> last
      {_, %{^i => from}} when is_integer(from) -> found[from]
      _ -> nil
    end
    found = if is_map_key(found, i), do: %{found | i => now}, else: found
    t = now || t
    brackets(rest, found, dir, if(t in [:L, :R, :EN, :AN], do: strong(t), else: last), now, [{i, t, kind} | out])
  end
  defp brackets([], _, _, _, _, out), do: Enum.reverse(out)

  defp strong(:L), do: :L
  defp strong(_), do: :R

  # N1, N2, I1 and I2.
  defp neutrals([{i, t, _} | rest], level, dir, _, eos, out) when t in [:L, :R, :EN, :AN], do: neutrals(rest, level, dir, strong(t), eos, [{i, implied(level, t)} | out])
  defp neutrals([], _, _, _, _, out), do: out
  defp neutrals(list, level, dir, last, eos, out) do
    {row, rest} = Enum.split_while(list, &(elem(&1, 1) not in [:L, :R, :EN, :AN]))
    next = case rest do
      [{_, t, _} | _] -> strong(t)
      [] -> eos
    end
    level_of = implied(level, if(last == next, do: last, else: dir))
    neutrals(rest, level, dir, last, eos, Enum.reduce(row, out, fn {i, _, _}, out -> [{i, level_of} | out] end))
  end
  defp implied(level, t) when (level &&& 1) == 1, do: if(t == :R, do: level, else: level + 1)
  defp implied(level, :L), do: level
  defp implied(level, :R), do: level + 1
  defp implied(level, _), do: level + 2

  defp before({t, {_, level}}, {out, last}), do: {[{t, level || last} | out], level || last}

  # L1, from the last character to the first. `free` says that only spaces lie between here and the end or a separator.
  defp ends([{t, _} | rest], base, _, out) when t in [:S, :B], do: ends(rest, base, true, [base | out])
  defp ends([{t, level} | rest], base, free, out) when t in [:WS, :LRI, :RLI, :FSI, :PDI, :BN, :LRE, :RLE, :LRO, :RLO, :PDF], do: ends(rest, base, free, [if(free, do: base, else: level) | out])
  defp ends([{_, level} | rest], base, _, out), do: ends(rest, base, false, [level | out])
  defp ends([], _, _, out), do: out

  @doc "The order on the screen from left to right (rule L2): a list with the place of each character in `levels`, the levels of one line. The first place is 0."
  # The stack has parts of the line that are in order, each one {level, tree of places}, with the highest level on top. A part goes into the one below it
  # when a lower level comes, on its left side when the level is odd. So each part moves one time, and the depth of the levels costs nothing.
  def order(levels) when is_list(levels) do
    levels |> Enum.with_index() |> Enum.reduce([], &place/2) |> flat()
  end
  defp place({level, _} = item, [{a, x}, {b, y} | rest]) when a > level and b >= level, do: place(item, [{b, join(b, y, x)} | rest])
  defp place({level, i}, [{a, x} | rest]) when a >= level, do: [{level, join(level, x, i)} | rest]
  defp place(item, stack), do: [item | stack]
  defp join(level, x, y) when (level &&& 1) == 1, do: [y | x]
  defp join(_, x, y), do: [x | y]

  defp flat([{_, x}, {b, y} | rest]), do: flat([{b, join(b, y, x)} | rest])
  defp flat([{_, tree}]), do: flat(tree, [])
  defp flat([]), do: []
  defp flat([x | y], out), do: flat(x, flat(y, out))
  defp flat(i, out), do: [i | out]

  # ---- Lines, UAX 14

  @doc """
  The places where a line can end: a list of `{byte, :can | :must}`, where the byte is the first one after the line. The end of the text is the last one, a `:must`.
  A line that ends at a space has the space.
  """
  def breaks(text) when is_binary(text), do: text |> units(0, @lines, []) |> lines(:sot, false, nil, nil, false, []) |> close_at(text, :must)

  # A text as a list of {byte, class, property, tail}: one for each character with its marks (LB9, WB4). The tail is :zwj when the last one is U+200D, :mark for another mark.
  defp units(<<c::utf8, rest::binary>>, at, table, out) do
    {class, more, kind} = elem(table, set(c))
    out = case out do
      [{from, class, more, tail} | out] when kind in [:mark, :zwj] and tail != :alone -> [{from, class, more, kind} | out]
      # LB28a asks for the dotted circle by its name.
      _ -> [{at, if(c == 0x25CC, do: :DC, else: class), more, kind} | out]
    end
    units(rest, at + if(c < 0x80, do: 1, else: if(c < 0x800, do: 2, else: if(c < 0x10000, do: 3, else: 4))), table, out)
  end
  defp units(<<>>, _, _, out), do: Enum.reverse(out)
  defp units(_, at, _, _), do: raise(ArgumentError, "the text is not UTF-8 at byte #{at}")

  defp close_at(_, "", _), do: []
  defp close_at(out, text, kind), do: Enum.reverse(out, [if(kind, do: {byte_size(text), kind}, else: byte_size(text))])

  defguardp al(c) when c in [:AL, :HL, :DC, :XA]
  defguardp ideograph(c) when c in [:ID, :EB, :EM, :XP]
  defguardp quote_mark(c) when c in [:QU, :QUI, :QUF]
  defguardp open(c) when c in [:OP, :OPW]
  defguardp close(c) when c in [:CL, :CP, :CPW]
  defguardp korean(c) when c in [:JL, :JV, :JT, :H2, :H3]
  defguardp aksara(c) when c in [:AK, :AS, :DC]

  # `p` is the class before this place, without spaces, `wide` and `tail` are of the same character, `space` says that spaces are between.
  # `mark` has what the rules must know of the text before `p`.
  defp lines([{at, c, w, z} | rest] = list, p, wide, tail, mark, space, out) do
    cond do
      # LB4 to LB7
      p in [:BK, :LF, :NL] or (p == :CR and c != :LF) -> lines(list, :sot, false, nil, nil, false, [{at, :must} | out])
      c == :SP -> lines(rest, p, wide, nil, mark, true, out)
      true ->
        out = if together?(p, wide, tail, mark, space, c, w, rest), do: out, else: [{at, :can} | out]
        lines(rest, c, w, z, mark(c, p, wide, mark, space), false, out)
    end
  end
  defp lines([], _, _, _, _, _, out), do: out

  # LB15a and LB19a, LB20a and LB21a, LB25, LB28a, LB30a
  defp mark(:QUI, p, _, _, space) when space or p in [:sot, :GL, :ZW] or open(p) or quote_mark(p), do: :first
  defp mark(:QUF, _, wide, _, space) when space or not wide, do: :narrow
  defp mark(c, p, _, _, space) when c in [:HY, :HH] and (space or p in [:sot, :ZW, :CB, :GL]), do: :first
  defp mark(c, :HL, _, _, false) when c in [:HY, :HH], do: :hebrew
  defp mark(:NU, _, _, _, _), do: :number
  defp mark(c, _, _, :number, false) when c in [:SY, :IS], do: :number
  defp mark(c, _, _, :number, false) when close(c), do: :closed
  defp mark(:VI, p, _, _, false) when aksara(p), do: :aksara
  defp mark(:RI, :RI, _, :odd, false), do: nil
  defp mark(:RI, _, _, _, _), do: :odd
  defp mark(_, _, _, _, _), do: nil

  # The rules in their order. The first one that fits says if the line goes on here.
  defp together?(p, wide, tail, mark, space, c, w, rest) do
    cond do
      p == :AL and c == :AL and not space -> true
      p == :sot and not space -> true
      # LB6 to LB12a
      c in [:BK, :CR, :LF, :NL, :ZW] -> true
      p == :ZW -> false
      tail == :zwj and not space -> true
      c == :WJ or (p in [:WJ, :GL] and not space) -> true
      c == :GL and not space and p not in [:HY, :HH] -> true
      # LB13 to LB15b
      close(c) or c in [:EX, :SY] or open(p) or (p == :QUI and mark == :first) -> true
      c == :QUF and ends?(rest) -> true
      # LB15c to LB18
      c == :IS -> not (space and match?([{_, :NU, _, _} | _], rest))
      close(p) and c == :NS -> true
      p == :B2 and c == :B2 -> true
      space -> false
      # LB19 and LB19a
      c in [:QU, :QUF] or p in [:QU, :QUI] -> true
      c == :QUI and (not wide or narrow?(rest)) -> true
      p == :QUF and (not w or mark == :narrow) -> true
      # LB20 to LB22
      c == :CB or p == :CB -> false
      p in [:HY, :HH] and ((mark == :first and al(c)) or (mark == :hebrew and c != :HL)) -> true
      c in [:BA, :HH, :HY, :NS, :IN] or p == :BB or (p == :SY and c == :HL) -> true
      # LB23 to LB24
      (al(p) and c in [:NU, :PR, :PO]) or (p in [:NU, :PR, :PO] and al(c)) -> true
      (p == :PR and ideograph(c)) or (ideograph(p) and c == :PO) -> true
      # LB25
      mark in [:number, :closed] and c in [:PO, :PR] -> true
      c == :NU and (mark == :number or p in [:PO, :PR, :HY, :IS]) -> true
      p in [:PO, :PR] and open(c) and number?(rest) -> true
      # LB26 and LB27
      (p == :JL and c in [:JL, :JV, :H2, :H3]) or (p in [:JV, :H2] and c in [:JV, :JT]) or (p in [:JT, :H3] and c == :JT) -> true
      (korean(p) and c == :PO) or (p == :PR and korean(c)) -> true
      # LB28 to LB29
      al(c) and (al(p) or p == :IS) -> true
      aksara(c) and (p == :AP or (aksara(p) and match?([{_, :VF, _, _} | _], rest)) or (mark == :aksara and c != :AS)) -> true
      aksara(p) and c in [:VF, :VI] -> true
      # LB30 to LB30b
      (c == :OP and (al(p) or p == :NU)) or (p == :CP and (al(c) or c == :NU)) -> true
      p == :RI and c == :RI -> mark == :odd
      true -> p in [:EB, :XP, :XA] and c == :EM
    end
  end

  defp ends?([{_, c, _, _} | _]), do: c in [:SP, :GL, :WJ, :EX, :IS, :SY, :BK, :CR, :LF, :NL, :ZW] or close(c) or quote_mark(c)
  defp ends?([]), do: true
  defp narrow?([{_, _, wide, _} | _]), do: not wide
  defp narrow?([]), do: true
  defp number?([{_, :IS, _, _}, {_, :NU, _, _} | _]), do: true
  defp number?(rest), do: match?([{_, :NU, _, _} | _], rest)

  # ---- Words, UAX 29

  @doc "The places where a word ends, a list of bytes: each one is the first byte after a word, a space or a sign. The end of the text is the last one."
  def words(text) when is_binary(text), do: text |> units(0, @words, []) |> words(:sot, nil, nil, []) |> close_at(text, nil)

  defguardp letter(c) when c in [:aletter, :hebrew_letter]
  defguardp in_word(c) when c in [:midletter, :midnumlet, :single_quote]
  defguardp in_number(c) when c in [:midnum, :midnumlet, :single_quote]

  # `b` is the class before `p`, or :odd for a second letter of a flag that has to come.
  defp words([{at, c, picture, tail} | rest], p, z, b, out) do
    next = case rest do
      [{_, c, _, _} | _] -> c
      [] -> nil
    end
    out = if p == :sot or same_word?(b, p, z, c, picture, next), do: out, else: [at | out]
    words(rest, c, tail, if(c == :regional_indicator and not (p == c and b == :odd), do: :odd, else: p), out)
  end
  defp words([], _, _, _, out), do: out

  defp same_word?(b, p, z, c, picture, next) do
    cond do
      # WB3 to WB3d
      p in [:cr, :lf, :newline] or c in [:cr, :lf, :newline] -> p == :cr and c == :lf
      z == :zwj and picture -> true
      p == :wsegspace and c == :wsegspace -> z == :base
      # WB5 to WB7c
      letter(p) and (letter(c) or (in_word(c) and letter(next))) -> true
      letter(b) and in_word(p) and letter(c) -> true
      p == :hebrew_letter and (c == :single_quote or (c == :double_quote and next == :hebrew_letter)) -> true
      b == :hebrew_letter and p == :double_quote and c == :hebrew_letter -> true
      # WB8 to WB12
      (p == :numeric or letter(p)) and (c == :numeric or letter(c)) -> true
      (b == :numeric and in_number(p) and c == :numeric) or (p == :numeric and in_number(c) and next == :numeric) -> true
      # WB13 to WB16
      p == :katakana and c == :katakana -> true
      c == :extendnumlet and (letter(p) or p in [:numeric, :katakana, :extendnumlet]) -> true
      p == :extendnumlet and (letter(c) or c in [:numeric, :katakana]) -> true
      true -> p == :regional_indicator and c == :regional_indicator and b == :odd
    end
  end
end
