defmodule Vole.Text.Myanmar do
  @moduledoc false
  # The syllables of Myanmar and the order of their glyphs, after "Developing OpenType Fonts for Myanmar Script" of Microsoft. Where that page and the fonts differ, it does what HarfBuzz 15 does.
  # The grammar and the order are after the source of HarfBuzz, `hb-ot-shaper-myanmar-machine.rl` and `hb-ot-shaper-myanmar.cc`. Its license is in registry/HARFBUZZ-LICENSE.txt.
  # Vole.Text.Shape calls the functions as those of Vole.Text.Indic.
  import Bitwise
  import Vole.Text.Syllables, only: [kind: 2]
  alias Vole.Text.Syllables

  # Fonts with the older tag "mymr" have their letters in another order, and get none here.
  def tags, do: %{Mymr: ["mym2", "mymr"]}

  # RA that can stand above, the medial letters (YA, RA, WA, HA and a LA of Mon), the signs above that keep a place of their own, the tones of Pwo and Shan, and the choices of a form.
  # This grouping is after the source of HarfBuzz, `gen-indic-table.py`. The names: `:c` consonant, `:cs` one with a stacker, `:ra` RA, `:v` vowel that stands alone, `:h` the virama that stacks, `:asat` the virama that shows,
  # `:my :mr :mw :mh :ml` the medial letters, `:vpre :vabv :vblw :vpst` a vowel sign before, above, below and behind, `:a` a sign above (anusvara), `:n` the dot below, `:pt` a tone of Pwo, `:sm` visarga and
  # the tones of Shan, `:smpst` such a sign with no place, `:vs` a choice of a form, `:holder` a digit or another stand-in for a letter, `:circle` the dotted circle, `:zwj :zwnj` the joiners, and `:x` all others.
  @categories Syllables.categories([0..0x24F, 0x1000..0x109F, 0xA9E0..0xA9FF, 0xAA60..0xAA7F, 0x116D0..0x116FF, 0x2000..0x25CC],
    for({kind, list} <- [c: [0x104E], ra: [0x1004, 0x101B, 0x105A], a: [0x1032, 0x1036], asat: [0x103A], my: [0x103B, 0x105E, 0x105F], mr: [0x103C], mw: [0x103D, 0x1082], mh: [0x103E], ml: [0x1060],
      pt: [0x1063, 0x1064, 0xAA7B | Enum.to_list(0x1069..0x106D)], sm: [0x1038, 0x108F | Enum.to_list(0x1087..0x108D) ++ Enum.to_list(0x109A..0x109C)], holder: [0x104A], vs: 0xFE00..0xFE0F], c <- list, do: {c, kind}))
  @doc "The seventh part of a glyph from its character, as in Vole.Text.Indic. The order below writes the place."
  def part(c), do: {0, nil, Map.get(@categories, c, :x), nil, c}

  above = [{:many, :a}, {:maybe, [:n, {:maybe, :asat}]}]
  medials = [{:maybe, :my}, {:maybe, :asat}, {:maybe, :mr}, {:maybe, [{:or, [[:mw, {:maybe, :mh}, {:maybe, :ml}], [:mh, {:maybe, :ml}], :ml]}, {:maybe, :asat}]}]
  main = [{:many, [:vpre, {:maybe, :vs}]}, {:many, :vabv}, {:many, :vblw}, above]
  later = [:vpst, {:maybe, :mh}, {:maybe, :ml}, {:many, :asat}, {:many, :vabv}, above]
  tone = {:or, [:sm, :smpst, [:pt, {:many, :a}, {:maybe, :n}, {:maybe, :asat}]]}
  tail = [{:many, :asat}, medials, main, {:many, later}, {:many, tone}, {:maybe, {:or, [:zwj, :zwnj]}}]
  rest = [{:maybe, :vs}, {:many, [:h, {:or, [:c, :ra, :v]}, {:maybe, :vs}]}, {:or, [:h, tail]}]
  kinzi = [:ra, :asat, :h]
  @machine Syllables.machine(consonant: [{:maybe, {:or, [kinzi, :cs]}}, {:or, [:c, :ra, :v, :holder, :circle]}, rest], other: {:or, [:zwj, :zwnj, :smpst]}, broken: [{:maybe, kinzi}, rest])
  def syllables(glyphs), do: Syllables.number(glyphs, @machine)

  @basic ~w(rphf pref blwf pstf)
  @later ~w(pres abvs blws psts)
  # These are for all letters here.
  def bits, do: Map.new(@basic, &{&1, 1})
  # The later features look over the end of a syllable.
  def sees, do: Map.new(~w(locl ccmp), &{&1, [:syllable]}) |> Map.merge(Map.new(@basic, &{&1, [:zwj, :syllable]})) |> Map.merge(Map.new(@later, &{&1, [:zwj]}))
  def stages(common), do: [:syllables, ~w(locl ccmp), :first] ++ Enum.map(@basic, &[&1]) ++ [@later ++ common]
  def plan(_, _, cmap, _), do: %{circle: cmap[0x25CC]}

  def first(glyphs, o), do: glyphs |> Syllables.circles(o.circle, nil) |> Syllables.each(fn t, type, _ -> if type == :other, do: t, else: order(t) end)

  # The places in a syllable, in their order: a vowel before the letter, what else stands before it, the letter, what stands behind it, a sign above that goes before a vowel below, such vowels, and the rest.
  [vowel: 0, before: 1, main: 2, later: 3, sign: 4, below: 5, rest: 6] |> Enum.each(fn {name, n} -> Module.put_attribute(__MODULE__, name, n) end)
  @ligated 1 <<< 30
  defp order(t) do
    n = tuple_size(t)
    kinzi = if n >= 3 and {kind(t, 0), kind(t, 1), kind(t, 2)} == {:ra, :asat, :h}, do: 3, else: 0
    main = Enum.find(kinzi..(n - 1)//1, if(kinzi > 0, do: 0, else: kinzi), &(kind(t, &1) in [:c, :cs, :ra, :v, :holder, :circle] and (elem(elem(t, &1), 2) &&& @ligated) == 0))
    {t, _, _} = Enum.reduce(0..(n - 1), {t, @later, nil}, fn i, {t, now, last} ->
      {place, now} = cond do
        i < kinzi -> {@later, now}
        i < main -> {@before, now}
        i == max(main, kinzi) -> {@main, now}
        true -> place(kind(t, i), now, last)
      end
      {put_elem(t, i, (g = elem(t, i); put_elem(g, 6, put_elem(elem(g, 6), 3, place)))), now, place}
    end)
    t |> sort(1, n) |> turn()
  end
  defp place(:mr, now, _), do: {@before, now}
  defp place(:vpre, now, _), do: {@vowel, now}
  defp place(:vs, now, last), do: {last, now}
  defp place(:vblw, now, _) when now in [@later, @below], do: {@below, @below}
  defp place(:a, @below, _), do: {@sign, @below}
  defp place(_, @below, _), do: {@rest, @rest}
  defp place(_, now, _), do: {now, now}

  defp place(t, i), do: elem(elem(elem(t, i), 6), 3)
  # A glyph that moves shares its cluster with those that it goes over.
  defp sort(t, i, n) when i >= n, do: t
  defp sort(t, i, n) do
    case to(t, i, place(t, i)) do
      ^i -> sort(t, i + 1, n)
      to -> t |> Syllables.merge(to, i + 1) |> Syllables.move(i, to) |> sort(i + 1, n)
    end
  end
  defp to(t, i, place), do: if(i > 0 and place(t, i - 1) > place, do: to(t, i - 1, place), else: i)
  # Of more than one vowel before the letter the last one stands first, each with the choice of its form behind it.
  defp turn(t) do
    {vowels, rest} = t |> Tuple.to_list() |> Enum.split_while(&(elem(elem(&1, 6), 3) == @vowel))
    if match?([_, _ | _], vowels) do
      vowels = Enum.chunk_while(vowels, [], fn g, all -> if(elem(elem(g, 6), 2) == :vpre and all != [], do: {:cont, Enum.reverse(all), [g]}, else: {:cont, [g | all]}) end, &{:cont, Enum.reverse(&1), []})
      List.to_tuple((vowels |> Enum.reverse() |> Enum.concat()) ++ rest)
    else
      t
    end
  end
end
