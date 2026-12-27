defmodule Vole.Text.Syllables do
  @moduledoc false
  # Cuts a text into syllables with a small automaton, which a shaper makes from its grammar when it is compiled.
  # It also has what the shapers of all scripts with syllables share. A glyph has a seventh part there: {number of its syllable, type of it, category, place, character}.
  # The dotted circle of a broken syllable is after the source of HarfBuzz, `hb-ot-shaper-syllabic.cc`. Its license is in registry/HARFBUZZ-LICENSE.txt.
  import Bitwise
  alias Vole.Text.Unicode

  # A rule is a category, a list of rules that follow each other, `{:or, rules}`, `{:maybe, rule}` or `{:many, rule}` (0 times or more, and the rule in it is never empty).

  @doc "The automaton for `[{type, rule}]`, as `{next, type}` for each state. Of two types for the same text the first one wins."
  def machine(rules) do
    start = for {{_, rule}, i} <- Enum.with_index(rules), do: {i, [rule]}
    all = states([start], %{})
    names = all |> Map.keys() |> Enum.sort_by(&(&1 != start)) |> Enum.with_index() |> Map.new()
    for {state, _} <- Enum.sort_by(names, &elem(&1, 1)) do
      type = case for({i, rest} <- state, empty?(rest), do: i) do [] -> nil; all -> rules |> Enum.at(Enum.min(all)) |> elem(0) end
      {Map.new(all[state], fn {c, to} -> {c, names[to]} end), type}
    end |> List.to_tuple()
  end
  defp states([], seen), do: seen
  defp states([state | rest], seen) when is_map_key(seen, state), do: states(rest, seen)
  defp states([state | rest], seen) do
    next = for({i, rules} <- state, {c, after_it} <- steps(rules), do: {c, {i, after_it}}) |> Enum.group_by(&elem(&1, 0), &elem(&1, 1)) |> Map.new(fn {c, to} -> {c, Enum.uniq(Enum.sort(to))} end)
    states(Map.values(next) ++ rest, Map.put(seen, state, next))
  end
  # The categories that can come now, each with the rules after it.
  defp steps([]), do: []
  defp steps([c | rest]) when is_atom(c), do: [{c, rest}]
  defp steps([rules | rest]) when is_list(rules), do: steps(rules ++ rest)
  defp steps([{:or, rules} | rest]), do: Enum.flat_map(rules, &steps([&1 | rest]))
  defp steps([{:maybe, rule} | rest]), do: steps([rule | rest]) ++ steps(rest)
  defp steps([{:many, rule} = many | rest]), do: steps([rule, many | rest]) ++ steps(rest)
  defp empty?([]), do: true
  defp empty?([c | _]) when is_atom(c), do: false
  defp empty?([rules | rest]) when is_list(rules), do: empty?(rules ++ rest)
  defp empty?([{:or, rules} | rest]), do: Enum.any?(rules, &empty?([&1 | rest]))
  defp empty?([{_, _} | rest]), do: empty?(rest)

  # shortcut: a syllable that is not complete after so many characters more than its last end is over there, so a text of joiners only takes no more time than others.
  @ahead 64

  @kinds %{Bindu: :sm, Cantillation_Mark: :a, Consonant: :c, Consonant_Placeholder: :holder, Consonant_With_Stacker: :cs, Gemination_Mark: :sm, Invisible_Stacker: :h, Joiner: :zwj, Non_Joiner: :zwnj, Nukta: :n, Number: :holder,
    Syllable_Modifier: :sm, Tone_Mark: :n, Visarga: :sm, Vowel_Independent: :v}
  @doc "The categories of Khmer and Myanmar from those of Unicode, for the characters in `ranges`, with `other` over them. A vowel sign is `:vpre`, `:vabv`, `:vblw` or `:vpst` by its last part."
  def categories(ranges, other) do
    for({a, b, kind, place} <- Unicode.indic(), c <- a..b, Enum.any?(ranges, &(c in &1)), into: %{}, do: {c, category(@kinds[kind], kind, place)}) |> Map.merge(Map.new([{0x25CC, :circle} | other]))
  end
  defp category(:sm, _, nil), do: :smpst
  defp category(nil, kind, place) when kind in [:Vowel_Dependent, :Pure_Killer] do
    cond do
      place == :Left -> :vpre
      place in [:Top, :Top_And_Left] -> :vabv
      place in [:Bottom, :Top_And_Bottom, :Top_And_Bottom_And_Left] -> :vblw
      true -> :vpst
    end
  end
  defp category(kind, _, _), do: kind || :x

  @doc "The longest syllable at each place, as `{type, list}`. `other` is the type of a character that starts none."
  def cut([], _, _, _), do: []
  def cut([one | rest] = all, machine, other, category) do
    case go(all, machine, elem(machine, 0), category, [], 0, nil) do
      nil -> [{other, [one]} | cut(rest, machine, other, category)]
      {type, syllable, rest} -> [{type, Enum.reverse(syllable)} | cut(rest, machine, other, category)]
    end
  end
  defp go([one | rest], machine, {next, _}, category, seen, n, last) when n < @ahead do
    case next[category.(one)] do
      nil -> last
      to ->
        {_, type} = to = elem(machine, to)
        seen = [one | seen]
        if type, do: go(rest, machine, to, category, seen, 0, {type, seen, rest}), else: go(rest, machine, to, category, seen, n + 1, last)
    end
  end
  defp go(_, _, _, _, _, _, last), do: last

  @doc "Each glyph with the number and the type of its syllable. A `broken` one gets a dotted circle later."
  def number(glyphs, machine) do
    glyphs |> cut(machine, :other, &elem(elem(&1, 6), 2)) |> Enum.with_index() |> Enum.flat_map(fn {{type, all}, i} ->
      for g <- all, do: put_elem(g, 6, elem(g, 6) |> put_elem(0, i) |> put_elem(1, type))
    end)
  end

  @doc "Puts a dotted circle into each broken syllable, behind a reph that is a letter of its own. `glyph` is that of the circle, or `nil`."
  def circles(glyphs, glyph, place) do
    if glyph && Enum.any?(glyphs, &(elem(elem(&1, 6), 1) == :broken)), do: glyphs |> Enum.chunk_by(&elem(elem(&1, 6), 0)) |> Enum.flat_map(&circle(&1, glyph, place)), else: glyphs
  end
  defp circle([g | _] = all, glyph, place) do
    if elem(elem(g, 6), 1) == :broken do
      {reph, rest} = Enum.split_while(all, &(elem(elem(&1, 6), 2) == :repha))
      reph ++ [{glyph, elem(g, 1), 1, 0, 0, elem(g, 5), {elem(elem(g, 6), 0), :broken, :circle, place, 0x25CC}} | rest]
    else
      all
    end
  end

  @doc "The category of the glyph `i`, and the bits of features for the glyphs from one place up to another one (not with it)."
  def kind(t, i), do: elem(elem(elem(t, i), 6), 2)
  def mask(t, from, to, bits), do: Enum.reduce(from..(to - 1)//1, t, fn i, t -> put_elem(t, i, (g = elem(t, i); put_elem(g, 5, elem(g, 5) ||| bits))) end)

  # Characters that together look like another letter get a dotted circle between them. The list is IndicShapingInvalidCluster.txt of Microsoft, see registry/HARFBUZZ-LICENSE.txt.
  @wrong %{
    0x905 => [0x93A, 0x93B, 0x93E, 0x945, 0x946, 0x949, 0x94A, 0x94B, 0x94C, 0x94F, 0x956, 0x957], 0x906 => [0x93A, 0x945, 0x946, 0x947, 0x948], 0x909 => [0x941], 0x90F => [0x945, 0x946, 0x947],
    0x985 => [0x9BE], 0x98B => [0x9C3], 0x98C => [0x9E2],
    0xA05 => [0xA3E, 0xA48, 0xA4C], 0xA72 => [0xA3F, 0xA40, 0xA47], 0xA73 => [0xA41, 0xA42, 0xA4B],
    0xA85 => [0xABE, 0xAC5, 0xAC7, 0xAC8, 0xAC9, 0xACB, 0xACC], 0xAC5 => [0xABE],
    0xB05 => [0xB3E], 0xB0F => [0xB57], 0xB13 => [0xB57], 0xB85 => [0xBC2],
    0xC12 => [0xC4C, 0xC55], 0xC3F => [0xC55], 0xC46 => [0xC55], 0xC4A => [0xC55], 0xC89 => [0xCBE], 0xC8B => [0xCBE], 0xC92 => [0xCCC],
    0xD07 => [0xD57], 0xD09 => [0xD57], 0xD0E => [0xD46], 0xD12 => [0xD3E, 0xD57],
    0xD85 => [0xDCF, 0xDD0, 0xDD1], 0xD8B => [0xDDF], 0xD8D => [0xDD8], 0xD8F => [0xDDF], 0xD91 => [0xDCA, 0xDD9, 0xDDA, 0xDDC, 0xDDD, 0xDDE], 0xD94 => [0xDDF],
    0x11005 => [0x11038], 0x1100B => [0x1103E], 0x1100F => [0x11042], 0x11680 => [0x116AD, 0x116B4, 0x116B5], 0x11686 => [0x116B2], 0x11200 => [0x1122C, 0x11231, 0x11233],
    0x11240 => [0x1122E], 0x11206 => [0x1122C], 0x1122C => [0x11230, 0x11231], 0x112B0 => [0x112E0, 0x112E5, 0x112E6, 0x112E7, 0x112E8], 0x11481 => [0x114B0], 0x114AA => [0x114B5, 0x114B6],
    0x1148B => [0x114BA], 0x1148D => [0x114BA], 0x11600 => [0x11639, 0x1163A], 0x11601 => [0x11639, 0x1163A]}
  @doc "Puts the dotted circles between such characters. An item of the shaper starts with its character."
  def apart([a | [b | _] = rest]) do
    c = elem(a, 0)
    wrong = case @wrong do
      %{^c => list} -> elem(b, 0) in list
      # RA with a virama before the vowel I.
      _ -> c == 0x930 and elem(b, 0) == 0x94D and match?([_, {0x907, _, _, _, _, _} | _], rest)
    end
    cond do
      not wrong -> [a | apart(rest)]
      c == 0x930 -> [a, b, put_elem(hd(tl(rest)), 0, 0x25CC) | apart(tl(rest))]
      true -> [a, put_elem(b, 0, 0x25CC) | apart(rest)]
    end
  end
  def apart(rest), do: rest

  @doc "The clusters from `a` up to `b` (not with it) of a syllable become one, and all others that have the number of the last one."
  def merge(t, a, b) when b - a < 2 or b > tuple_size(t), do: t
  def merge(t, a, b) do
    numbers = for i <- a..(b - 1), do: elem(elem(t, i), 1)
    {least, first, last} = {Enum.min(numbers), hd(numbers), List.last(numbers)}
    a = down(t, a, first)
    b = up(t, b, last)
    Enum.reduce(a..(b - 1), t, fn i, t -> if elem(elem(t, i), 1) == least, do: t, else: put_elem(t, i, put_elem(elem(t, i), 1, least)) end)
  end
  defp down(t, a, first), do: if(a > 0 and elem(elem(t, a - 1), 1) == first, do: down(t, a - 1, first), else: a)
  defp up(t, b, last), do: if(b < tuple_size(t) and elem(elem(t, b), 1) == last, do: up(t, b + 1, last), else: b)

  @doc "Moves the glyph `from` to the place `to`."
  def move(t, from, to), do: (g = elem(t, from); t |> Tuple.delete_at(from) |> Tuple.insert_at(to, g))

  # shortcut: a longer syllable keeps its order, because the order takes more time than its length. No word has one.
  @longest 255
  @doc "Changes the order of each syllable with `fun.(glyphs as a tuple, type, the glyph before)`. The seventh part of a glyph starts with the number and the type of its syllable."
  def each(glyphs, fun), do: glyphs |> Enum.chunk_by(&elem(elem(&1, 6), 0)) |> each(nil, nil, fun)
  defp each([], _, _, _), do: []
  defp each([all | rest], before, same, fun) do
    # A cluster can go over the end of a syllable, and over more than one.
    old = elem(List.last(all), 1)
    all = case same do {old, new} -> Enum.map(all, &if(elem(&1, 1) == old, do: put_elem(&1, 1, new), else: &1)); nil -> all end
    t = List.to_tuple(all)
    n = tuple_size(t)
    new = if n > @longest, do: t, else: fun.(t, elem(elem(hd(all), 6), 1), before)
    list = Tuple.to_list(new)
    last = elem(new, n - 1)
    list ++ each(rest, last, if(rest != [] and not Enum.any?(list, &(elem(&1, 1) == old)), do: {old, elem(last, 1)}, else: nil), fun)
  end
end
