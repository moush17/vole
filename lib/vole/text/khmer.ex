defmodule Vole.Text.Khmer do
  @moduledoc false
  # The syllables of Khmer and the order of their glyphs, after "Developing OpenType Fonts for Khmer Script" of Microsoft. Where that page and the fonts differ, it does what HarfBuzz 15 does.
  # The grammar and the order are after the source of HarfBuzz, `hb-ot-shaper-khmer-machine.rl` and `hb-ot-shaper-khmer.cc`. Its license is in registry/HARFBUZZ-LICENSE.txt.
  # Vole.Text.Shape calls the functions as those of Vole.Text.Indic.
  import Bitwise
  alias Vole.Text.Syllables

  def tags, do: %{Khmr: ["khmr"]}

  # COENG (U+17D2) puts the next letter below the one before it, as the `:h` of the other scripts, and never shows. ROBAT (U+17CC) is a hook over a letter, which was an RA before it.
  # The names: `:c :ra :v` letters, `:robat :above :ending` as below, `:vpre :vabv :vblw :vpst` a vowel sign before, above, below and behind, `:holder` a stand-in for a letter, `:circle` the dotted circle,
  # `:zwj :zwnj` the joiners, and `:x` all others.
  # The signs that are no vowels: ROBAT and the two that change the row of a letter, those above, and those at the end. This grouping is after the source of HarfBuzz, `gen-indic-table.py`.
  @categories Syllables.categories([0..0x24F, 0x1780..0x17FF, 0x2000..0x25CC], for({kind, list} <- [ra: [0x179A], robat: [0x17C9, 0x17CA, 0x17CC], above: [0x17C6, 0x17CB, 0x17CD, 0x17CE, 0x17CF, 0x17D0, 0x17D1],
    ending: [0x17C7, 0x17C8, 0x17D3, 0x17DD], holder: [0x17D9]], c <- list, do: {c, kind}))
  @doc "The seventh part of a glyph from its character, as in Vole.Text.Indic. A place is not used."
  def part(c), do: {0, nil, Map.get(@categories, c, :x), nil, c}

  letter = {:or, [:c, :ra, :v]}
  z = {:or, [:zwj, :zwnj]}
  marked = [letter, {:maybe, [{:maybe, z}, :robat]}]
  above = {:many, [{:many, z}, :above]}
  tail = [above, {:maybe, :vpre}, above, {:maybe, :vblw}, above, {:maybe, [{:maybe, z}, :vabv]}, above, {:maybe, :vpst}, above, {:maybe, [:h, letter]}, {:many, :ending}]
  rest = [{:maybe, :robat}, {:many, [:h, marked]}, {:or, [:h, tail]}]
  @machine Syllables.machine(consonant: [{:or, [marked, :holder, :circle]}, rest], broken: rest)
  def syllables(glyphs), do: Syllables.number(glyphs, @machine)

  @below 1 <<< 16 ||| 1 <<< 17 ||| 1 <<< 19
  @before 1 <<< 15
  @after_ra 1 <<< 22
  def bits, do: %{"pref" => @before, "blwf" => 1 <<< 16, "abvf" => 1 <<< 17, "pstf" => 1 <<< 19, "cfar" => @after_ra}
  @basic ~w(pref blwf abvf pstf cfar)
  @later ~w(pres abvs blws psts)
  # The later features look over the end of a syllable.
  def sees, do: Map.new(~w(locl ccmp), &{&1, [:syllable]}) |> Map.merge(Map.new(@basic, &{&1, [:zwj, :zwnj, :syllable]})) |> Map.merge(Map.new(@later, &{&1, [:zwj, :zwnj]}))
  def stages(common), do: [:syllables, :first, ~w(locl ccmp) ++ @basic, @later ++ (common -- ["liga"])]
  def plan(_, _, cmap, _), do: %{circle: cmap[0x25CC]}

  def first(glyphs, o) do
    glyphs |> Syllables.circles(o.circle, nil) |> Syllables.each(fn t, type, _ ->
      n = tuple_size(t)
      if type == :other, do: t, else: t |> Syllables.mask(1, n, @below) |> order(1, n, 0)
    end)
  end
  # A COENG with RO goes to the front of the syllable, and so does the sign that stands before the letter. Only the first three COENG count, and one more after each one with RO.
  defp order(t, i, n, _) when i >= n, do: t
  defp order(t, i, n, coengs) do
    case Syllables.kind(t, i) do
      :h when coengs <= 2 and i + 1 < n ->
        if Syllables.kind(t, i + 1) == :ra do
          t = t |> Syllables.mask(i, i + 2, @before) |> Syllables.mask(i + 2, n, @after_ra) |> Syllables.merge(0, i + 2)
          t |> Syllables.move(i, 0) |> Syllables.move(i + 1, 1) |> order(i + 1, n, 2)
        else
          order(t, i + 1, n, coengs + 1)
        end
      :vpre -> t |> Syllables.merge(0, i + 1) |> Syllables.move(i, 0) |> order(i + 1, n, coengs)
      _ -> order(t, i + 1, n, coengs)
    end
  end
end
