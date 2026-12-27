defmodule Vole.Text.Runs do
  @moduledoc false
  # Cuts a piece of a text into runs: one direction, script, font and style each. It also keeps the fonts that were read.
  alias Vole.Text.{Fonts, Shape, Unicode}

  # A face is `{source, axes}`. Its tables live in `:persistent_term`, so all processes share them with no copy.
  # shortcut: a font stays for as long as the program runs. Change this when a program moves an axis in many small steps.
  # `again: false` keeps a failure too, for so many seconds. So a broken font of the system is not read for each letter, and one that was away for a moment comes back.
  @failed 300
  def face({source, axes} = face, again \\ true) do
    now = System.monotonic_time(:second)
    case :persistent_term.get({__MODULE__, face}, nil) do
      {:ok, _} = kept -> kept
      {:error, text, till} when not again and now < till -> {:error, text}
      _ ->
        answer = Fonts.load(%{source: source, axes: axes})
        case answer do
          {:ok, _} -> :persistent_term.put({__MODULE__, face}, answer)
          {:error, text} -> if not again, do: :persistent_term.put({__MODULE__, face}, {:error, text, now + @failed})
        end
        answer
    end
  end
  def face!(face), do: elem({:ok, _} = face(face), 1)
  # A font as in `Vole.Text.font/2` from one of `Vole.Font.load/1`.
  def own(font) do
    face = {{:own, :erlang.md5(:erlang.term_to_binary(font))}, %{}}
    :persistent_term.put({__MODULE__, face}, {:ok, font})
    %{faces: [face], like: :default, weight: 400, width: 100, italic: false}
  end

  # The runs of the bytes `at` to `to`, which stand in one paragraph: `{runs, missing}`. A run is `{from, to, level, script, face, style}` and a style `{font, size, features}`.
  # `styles` is a list of `{from, to, style}` with no gap. `missing` is a list of `{from, to, why}`, the last one first.
  def cut(text, at, to, direction, [{_, till, {%{faces: [face | _]}, _, _} = style} | _] = styles, lang) do
    # A text of plain Latin letters is one run, and most lines of a program are such a text.
    with true <- direction == :ltr and till >= to and till > at, script when script != nil <- latin(binary_part(text, at, to - at), face!(face).cmap, :Zyyy) do
      {[{at, to, 0, script, face, style}], []}
    else
      _ -> cut_all(text, at, to, direction, styles, lang)
    end
  end
  defp latin(<<c, rest::binary>>, cmap, script) when c in 0x20..0x7E and is_map_key(cmap, c), do: latin(rest, cmap, if(c in ?a..?z or c in ?A..?Z, do: :Latn, else: script))
  defp latin("", _, script), do: script
  defp latin(_, _, _), do: nil

  defp cut_all(text, at, to, direction, styles, lang) do
    chars = for <<c::utf8 <- binary_part(text, at, to - at)>>, do: c
    {_, levels} = Unicode.levels(chars, direction)
    scripts = scripts(chars)
    {parts, missing} = parts(styles, text, at, to, chars, scripts, lang, [], [])
    runs = join(parts, chars, levels, scripts, at, [])
    {runs, for({from, to, _, s, _, _} <- runs, s != :Zyyy, not Shape.script?(s), do: {from, to, {:script, s}}) |> Enum.reverse(missing)}
  end

  # A character of all scripts, such as a point, takes the script before it, or the first one of the text. A closing bracket takes that of its partner.
  @deepest 63
  def scripts(chars) do
    {none, rest} = chars |> scripts(nil, [], []) |> Enum.reverse() |> Enum.split_while(&(&1 == nil))
    List.duplicate(List.first(rest, :Zyyy), length(none)) ++ rest
  end
  defp scripts([c | rest], _, open, out) when c in ?a..?z or c in ?A..?Z, do: scripts(rest, :Latn, open, [:Latn | out])
  defp scripts([c | rest], now, open, out) when c < 0x80 and c not in ~c"()[]{}", do: scripts(rest, now, open, [now | out])
  defp scripts([c | rest], now, open, out) do
    case {Unicode.bracket(c), elem(Unicode.of(c), 2)} do
      {{:open, partner}, _} -> scripts(rest, now, Enum.take([{partner, now} | open], @deepest), [now | out])
      {{:close, _}, _} ->
        case Enum.drop_while(open, &(elem(&1, 0) != c)) do
          [{_, before} | open] when before != nil -> scripts(rest, before, open, [before | out])
          _ -> scripts(rest, now, open, [now | out])
        end
      {_, :Zinh} -> scripts(rest, now, open, [now | out])
      {_, :Zyyy} ->
        list = Unicode.scripts(c)
        now = if list == [:Zyyy] or now in list, do: now, else: hd(list)
        scripts(rest, now, open, [now | out])
      {_, script} -> scripts(rest, script, open, [script | out])
    end
  end
  defp scripts([], _, _, out), do: out

  # The fonts of each style, as `{how many characters, face, style}`.
  defp parts([{_, till, _} | more], text, at, to, chars, scripts, lang, out, missing) when till <= at and more != [], do: parts(more, text, at, to, chars, scripts, lang, out, missing)
  defp parts([{_, till, style} | more], text, at, to, chars, scripts, lang, out, missing) do
    if till >= to do
      {new, missing} = faces(style, text, at, to, chars, scripts, lang, missing)
      {Enum.reverse(out, new), missing}
    else
      n = count(text, at, till, 0)
      {{mine, chars}, {my, scripts}} = {Enum.split(chars, n), Enum.split(scripts, n)}
      {new, missing} = faces(style, text, at, till, mine, my, lang, missing)
      parts(more, text, till, to, chars, scripts, lang, Enum.reverse(new, out), missing)
    end
  end
  defp count(text, at, to, n), do: if(at < to, do: count(text, at + 1, to, if(:binary.at(text, at) in 0x80..0xBF, do: n, else: n + 1)), else: n)

  # No character here is an emoji by itself, so the first font takes all that it has.
  defguardp plain(c) when c < 0x231A or c in 0x3040..0xFAFF
  defp faces({%{faces: [first | _]}, _, _} = style, text, at, to, chars, scripts, lang, missing) do
    cmap = face!(first).cmap
    if Enum.all?(chars, &(plain(&1) and is_map_key(cmap, &1))) do
      {[{length(chars), first, style}], missing}
    else
      guess = cond do
        Enum.any?(scripts, &(&1 in [:Hira, :Kana])) -> "ja"
        :Hang in scripts -> "ko"
        true -> nil
      end
      clusters(binary_part(text, at, to - at), at, scripts, first, style, [lang: lang, guess: guess], %{}, [], missing)
    end
  end

  defp clusters("", _, _, _, _, _, _, out, missing), do: {Enum.reverse(out), missing}
  defp clusters(text, at, [script | _] = scripts, last, {font, _, _} = style, opts, seen, out, missing) do
    {cluster, rest} = String.next_grapheme(text)
    key = {cluster, script}
    {n, face, why} = seen[key] || choose(String.to_charlist(cluster), font, script, opts)
    to = at + byte_size(cluster)
    # What needs no picture stays in the font before it.
    next = face || last
    out = case out do
      [{m, ^next, _} | more] -> [{m + n, next, style} | more]
      _ -> [{n, next, style} | out]
    end
    missing = case missing do
      _ when why == nil -> missing
      [{from, ^at, ^why} | more] -> [{from, to, why} | more]
      _ -> [{at, to, why} | missing]
    end
    clusters(rest, to, Enum.drop(scripts, n), next, style, opts, Map.put(seen, key, {n, face, why}), out, missing)
  end

  # `{how many characters, face or nil, what is missing or nil}` of a cluster.
  @asked 32
  defp choose(chars, font, script, opts) do
    n = length(chars)
    # A control character, and one that Unicode says to ignore, needs no font.
    need = Enum.reject(chars, &(&1 < 0x20 or &1 in 0x7F..0x9F or :erlang.band(elem(Unicode.of(&1), 6), 32) != 0))
    emoji = 0xFE0F in chars or (chars != [] and :erlang.band(elem(Unicode.of(hd(chars)), 6), 16) != 0 and 0xFE0E not in chars)
    cond do
      need == [] -> {n, nil, nil}
      # U+FE0E asks for a letter without color.
      face = 0xFE0E in chars && Enum.find(font.faces, &(has?(face!(&1), need) and not color?(face!(&1)))) -> {n, face, nil}
      face = Enum.find(font.faces, &(has?(face!(&1), need) and (not emoji or color?(face!(&1))))) -> {n, face, nil}
      true ->
        # A stranger can hang thousands of marks on a letter. The kept answers of the index must stay small.
        # The two selectors say if this is an emoji.
        asked = (need |> Enum.uniq() |> Enum.take(@asked)) ++ Enum.filter([0xFE0E, 0xFE0F], &(&1 in chars))
        case system(asked, [script: script, like: font.like, weight: font.weight, width: font.width, italic: font.italic] ++ opts, []) do
          {:ok, face} -> {n, face, nil}
          why -> case Enum.find(font.faces, &has?(face!(&1), need)) do
            nil -> {n, hd(font.faces), if(why == :indexing, do: :indexing, else: :font)}
            face -> {n, face, if(why == :indexing, do: :indexing)}
          end
        end
    end
  end
  # The font of the system for these characters. After one that can not be read comes the next one. Each can take 5 seconds to fail, so there are at most so many.
  @fonts 4
  defp system(chars, opts, without) do
    with {:ok, %{source: source, axes: axes}} <- Fonts.fallback(chars, [without: without] ++ opts) do
      case face({source, axes}, false) do
        {:ok, _} -> {:ok, {source, axes}}
        _ -> if length(without) + 1 < @fonts, do: system(chars, opts, [source | without])
      end
    end
  end
  @doc "Can this font have pictures in color?"
  def color?(font), do: Enum.any?(~w(COLR CBDT sbix), &is_map_key(font.tables, &1))
  # The shaping can take a letter with its mark as one character, or in its parts.
  defp has?(font, chars) do
    all = fn chars -> Enum.all?(chars, &is_map_key(font.cmap, &1)) end
    all.(chars) or all.(:unicode.characters_to_nfc_list(chars)) or all.(:unicode.characters_to_nfd_list(chars))
  end

  defp join([{n, face, style} | parts], [_ | _] = chars, [level | _] = levels, [script | _] = scripts, at, out) do
    {left, chars, levels, scripts, to} = same(n, chars, levels, scripts, level, script, at)
    join(if(left > 0, do: [{left, face, style} | parts], else: parts), chars, levels, scripts, to, [{at, to, level, script, face, style} | out])
  end
  defp join(_, [], _, _, _, out), do: Enum.reverse(out)
  defp same(n, [c | chars], [level | levels], [script | scripts], level, script, at) when n > 0, do: same(n - 1, chars, levels, scripts, level, script, at + bytes(c))
  # A mark and a joiner stay with their letter, also where the direction ends (L1 gives the ones at the end of a line that of the text).
  defp same(n, [c | chars] = all, [_ | later] = levels, [_ | others] = scripts, level, script, at) when n > 0 and c >= 0x300 do
    if c in 0x200C..0x200D or :erlang.band(elem(Unicode.of(c), 6), 3) != 0, do: same(n - 1, chars, later, others, level, script, at + bytes(c)), else: {n, all, levels, scripts, at}
  end
  defp same(n, chars, levels, scripts, _, _, at), do: {n, chars, levels, scripts, at}
  defp bytes(c), do: if(c < 0x80, do: 1, else: if(c < 0x800, do: 2, else: if(c < 0x10000, do: 3, else: 4)))

  # The borders between the letters of a text that was shaped in one go: `[{byte, way}]`, both from its start and in the order of the text, from `{0, 0}` to the end.
  # A ligature has the places that the font gives, or parts of one width. In a script with syllables whose letters stand below and over each other it has none.
  def stops(text, glyphs, level, font) do
    back = rem(level, 2) == 1
    list = for <<g::16, c::16, w::16, _::32 <- glyphs>>, do: {c, w, g}
    groups = if(back, do: Enum.reverse(list), else: list) |> groups([])
    walk(borders(text), groups, 0, text, back, font.carets, [])
  end
  defp groups([{c, w, g} | rest], [{c, w0, all} | out]), do: groups(rest, [{c, w0 + w, [g | all]} | out])
  defp groups([{c, w, g} | rest], out), do: groups(rest, [{c, w, [g]} | out])
  defp groups([], out), do: Enum.reverse(out)

  defp walk(borders, [{c, w, glyphs} | rest], x, text, back, carets, out) do
    next = with [{next, _, _} | _] <- rest, do: next, else: (_ -> byte_size(text))
    {here, later} = Enum.split_while(borders, &(&1 < next))
    {first, inside} = Enum.split_while(here, &(&1 <= c))
    inside = Enum.reject(inside, &syllable?(text, &1))
    out = Enum.reduce(first, out, &[{&1, x} | &2])
    n = length(inside)
    given = if n > 0, do: Enum.find_value(glyphs, &(length(Map.get(carets, &1, [])) == n and Map.get(carets, &1)))
    ways = cond do
      n == 0 -> []
      given && back -> given |> Enum.map(&(w - &1)) |> Enum.sort()
      given -> Enum.sort(given)
      true -> for i <- 1..n, do: w * i / (n + 1)
    end
    out = inside |> Enum.zip(ways) |> Enum.reduce(out, fn {b, way}, out -> [{b, x + min(max(way, 0), w)} | out] end)
    walk(later, rest, x + w, text, back, carets, out)
  end
  defp walk(borders, [], x, _, _, _, out), do: Enum.reverse(out, Enum.map(borders, &{&1, x}))
  defp syllable?(text, at), do: (<<_::binary-size(^at), c::utf8, _::binary>> = text; Shape.syllables?(elem(Unicode.of(c), 2)))

  # The places between the letters that a person sees, with the start and the end.
  # shortcut: only the font knows that it joined the two letters of a syllable such as ក្រ of Khmer, so this has a place between them, and `stops/4` has none. Then `Vole.Text.next/3`, `prev/3`
  # and the letters of a screen reader can stop there. Needed otherwise when a program has the layout and wants the places of `Vole.Text.step/3`.
  def borders(text), do: borders(text, 0, [0])
  defp borders(<<a, b, _::binary>> = text, at, out) when a in 0x20..0x7E and b in 0x20..0x7E, do: borders(binary_part(text, 1, byte_size(text) - 1), at + 1, [at + 1 | out])
  defp borders("", _, out), do: Enum.reverse(out)
  defp borders(text, at, out) do
    {cluster, rest} = String.next_grapheme(text)
    borders(rest, at + byte_size(cluster), [at + byte_size(cluster) | out])
  end
end
