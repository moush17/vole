defmodule Vole.Text.Universal do
  @moduledoc false
  # The syllables of the scripts that share one set of rules, such as Sinhala, Tibetan, Javanese, Balinese and Mongolian, after "Creating and supporting OpenType fonts for the Universal Shaping Engine" of Microsoft.
  # Where that page and the fonts differ, it does what HarfBuzz 15 does: the grammar is after its source `hb-ot-shaper-use-machine.rl`, the categories after `gen-use-table.py`, and the steps and the order after `hb-ot-shaper-use.cc`. Its license is in registry/HARFBUZZ-LICENSE.txt.
  # Vole.Text.Shape calls the functions as those of Vole.Text.Indic.
  #
  # Words of these scripts, for a reader who does not know them:
  # - A letter has a vowel in it. A sign for another vowel stands before, above, below or behind the letter, and the text always has it behind the letter.
  # - A virama takes the vowel away. A virama that stacks puts the next letter below this one, and then nobody sees the virama.
  # - A medial letter is a small letter that goes with the one before it, and a final one ends the syllable.
  # - A repha is an R that starts a syllable and stands above the end of it.
  # - A nukta is a dot that makes another letter of a letter.
  #
  # The categories. A name with `abv`, `blw`, `pst` or `pre` stands above, below, behind or before the letter:
  # `:b` a letter, `:gb` a stand-in for one (such as U+00A0), `:cs` a letter that has the next one below it, `:repha` a letter that is a repha, `:sub` a letter below, `:n` a number that joins and `:hn` its joiner,
  # `:cmabv :cmblw` a nukta and what doubles a letter, `:m...` a medial letter, `:v...` a vowel sign, `:vm...` a sign behind the vowel (a tone, a sound of the nose), `:f...` a final letter, `:fm...` a sign behind it,
  # `:h` a virama, `:hvm` the one of Sinhala, which can also stand behind a vowel, `:is` one that only stacks, `:sk` the SAKOT of Tai Tham, `:rk` a virama that moves the letters, `:smabv :smblw` a mark on a sign of music,
  # `:g` a hieroglyph, `:j` its joiner, `:hr` turns it, `:hm` a damage of it, `:sb :se` the start and the end of a row of them,
  # `:zwnj` U+200C, `:cgj` a mark or a joiner that nobody sees and no rule counts, `:wj` others with no picture, and `:o` all others.
  import Bitwise
  import Vole.Text.Syllables, only: [kind: 2]
  alias Vole.Text.{Syllables, Unicode}

  @scripts ~w(Adlm Ahom Bali Batk Berf Bhks Brah Bugi Buhd Cakm Cham Chrs Cpmn Diak Dogr Dupl Egyp Elym Gara Gong Gonm Gran Gukh Hano Hmng Hmnp Java Jurc Kali Kawi Khar Khoj Kits Krai Kthi Lana Lepc Limb Mahj Maka Mand Mani Marc
    Medf Modi Mong Mtei Mult Nagm Nand Newa Nkoo Onao Ougr Pcun Phag Phlp Plrd Rjng Rohg Saur Seal Shrd Sidd Sidt Sind Sinh Sogd Sogo Soyo Sund Sunu Sylo Tagb Takr Tale Tavt Tayo Tfng Tglg Tibt Tirh Tnsa Todr Tols Toto Tutg Vith Wcho Yezi Zanb)
  def tags, do: Map.new(@scripts, &{String.to_atom(&1), [if(&1 == "Nkoo", do: "nko ", else: String.downcase(&1))]})
  # These take the forms of their letters from the letters beside them, as Arabic does. All others take them from the syllables beside them.
  @joined [:Adlm, :Chrs, :Mand, :Mani, :Mong, :Nkoo, :Ougr, :Phag, :Phlp, :Rohg, :Sogd]
  def joined, do: @joined

  # ---- The category of a character

  # Two tables of Microsoft say where these rules differ from those of Unicode. Their license stands beside them.
  @tables for name <- ["Syllabic", "Positional"], do: "registry/use/Indic#{name}Category-Additional.txt"
  for file <- @tables, do: @external_resource(file)
  [kinds, places] = for file <- @tables do
    for line <- file |> File.read!() |> String.split("\n"), [range, name] <- [line |> String.split("#") |> hd() |> String.split(";")], into: %{} do
      [from | to] = range |> String.trim() |> String.split("..") |> Enum.map(&String.to_integer(&1, 16))
      {{from, List.first(to) || from}, name |> String.trim() |> String.to_atom()}
    end |> Enum.flat_map(fn {{a, b}, name} -> for c <- a..b, do: {c, name} end) |> Map.new()
  end
  # Unicode gives some characters a place and no kind, so their place is not in the table of Vole.Text.Unicode.
  own = Map.new(Enum.map(0x1CE2..0x1CE8, &{&1, {:Cantillation_Mark, :Overstruck}}) ++ [{0x1CED, {:Tone_Mark, :Bottom}}, {0xF18, {:Vowel_Dependent, :Bottom}}, {0xF19, {:Vowel_Dependent, :Bottom}}, {0xF3E, {:Vowel_Dependent, :Right}}, {0xF3F, {:Vowel_Dependent, :Left}}])
  unicode = for {a, b, kind, place} <- Unicode.indic(), c <- a..b, into: own, do: {c, {kind, place}}
  above = [0xF86, 0xF87, 0x11302, 0x11303, 0x114C1 | Enum.to_list(0x1B6B..0x1B73)]
  # These have no categories here, because other rules shape them.
  outside = [:Arab, :Laoo, :Samr, :Syrc, :Thai]

  final = %{Top: :fabv, Bottom: :fblw, Right: :fpst}
  tone = %{Top: :vmabv, Bottom: :vmblw, Overstruck: :vmblw, Right: :vmpst, Left: :vmpre}
  medial = %{Top: :mabv, Bottom: :mblw, Bottom_And_Left: :mblw, Bottom_And_Right: :mblw, Right: :mpst, Left: :mpre, Top_And_Bottom_And_Left: :mpre}
  change = %{Top: :cmabv, Bottom: :cmblw, Overstruck: :cmblw}
  vowel = %{Top: :vabv, Top_And_Bottom: :vabv, Top_And_Bottom_And_Right: :vabv, Top_And_Right: :vabv, Bottom: :vblw, Overstruck: :vblw, Bottom_And_Right: :vblw, Right: :vpst,
    Left: :vpre, Top_And_Left: :vpre, Top_And_Left_And_Right: :vpre, Left_And_Right: :vpre}
  modifier = %{Top: :fmabv, Bottom: :fmblw, nil: :fmpst}
  # A name, or a name for each place.
  names = %{Number: :b, Consonant: :b, Consonant_Head_Letter: :b, Tone_Letter: :b, Vowel_Independent: :b, Brahmi_Joining_Number: :n, Number_Joiner: :hn, Consonant_Placeholder: :gb, Joiner: :cgj, Non_Joiner: :zwnj,
    Consonant_Final: final, Consonant_Succeeding_Repha: final, Consonant_Final_Modifier: modifier, Syllable_Modifier: modifier, Consonant_Medial: medial, Consonant_Initial_Postfixed: medial,
    Nukta: change, Gemination_Mark: change, Consonant_Killer: change, Consonant_Subjoined: :sub, Consonant_With_Stacker: :cs, Consonant_Preceding_Repha: :repha, Consonant_Prefixed: :repha,
    Virama: :h, Invisible_Stacker: :is, Reordering_Killer: :rk, Pure_Killer: vowel, Vowel: vowel, Vowel_Dependent: vowel, Tone_Mark: tone, Cantillation_Mark: tone, Register_Shifter: tone, Visarga: tone, Bindu: tone,
    Symbol_Modifier: %{Top: :smabv, Bottom: :smblw}, Hieroglyph: :g, Hieroglyph_Joiner: :j, Hieroglyph_Mirror: :hr, Hieroglyph_Modifier: :hm, Hieroglyph_Mark_Begin: :sb, Hieroglyph_Segment_Begin: :sb,
    Hieroglyph_Mark_End: :se, Hieroglyph_Segment_End: :se}
  # What is no mark is a letter, also when it is one of these. Three signs are not.
  letters = [:Avagraha, :Bindu, :Consonant_Final, :Consonant_Medial, :Consonant_Subjoined, :Vowel, :Vowel_Dependent]
  categories = for c <- Enum.uniq(Map.keys(unicode) ++ Map.keys(kinds)), {_, _, script, joining, _, _, flags} = Unicode.of(c), script not in outside, into: %{} do
    {kind, place} = unicode[c] || {nil, nil}
    kind = kinds[c] || kind
    place = if c in above, do: :Top, else: (case places[c] || place do :NA -> nil; place -> place end)
    mark = (flags &&& 3) != 0
    {c, cond do
      c == 0xDCA -> :hvm
      c == 0x1A60 -> :sk
      kind == :Joiner or (mark and (flags &&& 32) != 0) -> :cgj
      (not mark and kind in letters and c not in [0xF85, 0x16D40, 0x16D41]) or joining in [:C, :D, :L, :R] -> :b
      true -> case names[kind] do nil -> :o; %{} = by -> Map.fetch!(by, place); name -> name end
    end}
  end
  @categories categories

  @doc "The seventh part of a glyph from its character, as in Vole.Text.Indic."
  def part(c), do: {0, nil, category(c), nil, c}
  def category(c) when is_map_key(@categories, c), do: :erlang.map_get(c, @categories)
  def category(c) do
    {_, _, script, joining, _, _, flags} = Unicode.of(c)
    cond do
      script in unquote(outside) -> :o
      joining in [:C, :D, :L, :R] -> :b
      (flags &&& 32) == 0 or c in [0x115F, 0x1160, 0x3164, 0xFFA0] or c in 0x1BCA0..0x1BCA3 -> :o
      (flags &&& 3) != 0 -> :cgj
      true -> :wj
    end
  end

  # ---- The syllables

  virama = {:or, [:h, :hvm, :is, :sk]}
  changes = [{:many, :cmabv}, {:many, :cmblw}]
  changes = [changes, {:many, [{:or, [[virama, :b], :sub]}, changes]}]
  start = [{:maybe, {:or, [:repha, :cs]}}, {:or, [:b, :gb]}]
  middle = [changes, {:maybe, :mpre}, {:maybe, :mabv}, {:maybe, :mblw}, {:maybe, :mpst}, {:or, [[{:many, :vpre}, {:many, :vabv}, {:many, :vblw}, {:many, :vpst}], :h]},
    {:maybe, :hvm}, {:many, :vmpre}, {:many, :vmabv}, {:many, :vmblw}, {:many, :vmpst}, {:many, [:sk, :b]}]
  tail = [middle, {:many, :fabv}, {:many, :fblw}, {:many, :fpst}, {:or, [[{:many, :fmabv}, {:many, :fmblw}], {:maybe, :fmpst}]}]
  music = {:or, [[:smabv, {:many, :smabv}, {:many, :smblw}], [:smblw, {:many, :smblw}]]}
  stacks = [changes, {:or, [:is, :rk]}]
  tails = {:or, [tail, [middle, :sk], music, stacks]}
  numbers = {:many, [:hn, :n]}
  row = [:g, {:maybe, :hr}, {:maybe, :hm}, {:many, :se}]
  rules = [virama: [start, stacks], sakot: [start, middle, :sk], standard: [start, tail], joiner: [:n, numbers, :hn], numeral: [:n, numbers], symbol: [{:or, [:o, :gb, :sb]}, tails],
    hieroglyph: [{:many, :sb}, row, {:many, [:j, {:many, :sb}, {:maybe, row}]}], broken: [{:maybe, :repha}, {:or, [tails, [numbers, :hn], [:hn, :n, numbers]]}]]
  @machine Syllables.machine((for {type, rule} <- rules, do: {type, [rule, {:maybe, :zwnj}]}) |> List.insert_at(7, {:other, :fmpst}))

  # What the font says for R at the start of a syllable is for its first three glyphs only.
  @rphf 1 <<< 14
  @doc "Each glyph with its syllable. A character that no rule counts belongs to the syllable before it."
  def syllables(glyphs) do
    {first, all, _} = glyphs |> Enum.reverse() |> Enum.reduce({[], [], false}, fn g, {unseen, all, mark} ->
      {_, _, kind, _, c} = elem(g, 6)
      # Before a mark, U+200C counts as little as U+200D does.
      cond do
        kind == :cgj or (kind == :zwnj and mark) -> {[g | unseen], all, mark and kind == :cgj}
        true -> {[], [[g | unseen] | all], (elem(Unicode.of(c), 6) &&& 3) != 0}
      end
    end)
    all = Syllables.cut(all, @machine, :other, &elem(elem(hd(&1), 6), 2))
    if(first == [], do: all, else: [{:virama, [first]} | all]) |> Enum.with_index() |> Enum.flat_map(fn {{type, all}, i} ->
      all |> Enum.concat() |> number(i, type, if(elem(elem(hd(hd(all)), 6), 2) == :repha, do: 1, else: 3))
    end)
  end
  defp number([], _, _, _), do: []
  defp number([g | rest], i, type, n), do: [g |> put_elem(6, elem(g, 6) |> put_elem(0, i) |> put_elem(1, type)) |> put_elem(5, if(n > 0, do: elem(g, 5) ||| @rphf, else: elem(g, 5))) | number(rest, i, type, n - 1)]

  # ---- The steps and the order

  @first ~w(locl ccmp nukt)
  @basic ~w(rkrf abvf blwf half pstf vatu cjct)
  @forms ~w(isol init medi fina)
  @later ~w(abvs blws haln pres psts)
  # But for the forms and `rphf`, these are for all letters.
  def bits, do: Map.new(["pref" | @basic], &{&1, 1}) |> Map.put("rphf", @rphf)
  # The forms and the later features look over the end of a syllable.
  def sees, do: Map.new(@first, &{&1, [:syllable]}) |> Map.merge(Map.new(["akhn", "rphf", "pref" | @basic], &{&1, [:zwj, :syllable]})) |> Map.merge(Map.new(@later, &{&1, [:zwj]}))
  def stages(common), do: [:syllables, :forms, @first ++ ["akhn"], :clear, ["rphf"], :reph, ["pref"], :pref, @basic, :first, @forms, @later ++ common]
  def plan(script, _, cmap, has), do: %{circle: cmap[0x25CC], forms: script not in @joined and Enum.any?(@forms, has)}

  # A row of syllables gets the forms: the first one `init`, the last one `fina`, those between `medi`, and one alone `isol`. The bits are those of Vole.Text.Shape.
  def forms(glyphs, %{forms: false}), do: glyphs
  def forms(glyphs, _), do: glyphs |> Enum.chunk_by(&elem(elem(&1, 6), 0)) |> forms(false, [])
  defp forms([], _, out), do: out |> Enum.reverse() |> Enum.concat()
  defp forms([all | rest], before, out) do
    joins = joins?(all)
    later = rest != [] and joins?(hd(rest))
    bit = case {joins, before, later} do {false, _, _} -> 0; {_, false, false} -> 2; {_, false, true} -> 16; {_, true, true} -> 8; {_, true, false} -> 4 end
    forms(rest, joins, [Enum.map(all, &put_elem(&1, 5, elem(&1, 5) ||| bit)) | out])
  end
  defp joins?([g | _]), do: elem(elem(g, 6), 1) not in [:hieroglyph, :other]

  @changed 1 <<< 31
  defp changed?(g), do: (elem(g, 2) &&& @changed) != 0
  # The glyphs that a lookup changes from here on have a mark.
  def clear(glyphs, _), do: Enum.map(glyphs, &if(changed?(&1), do: put_elem(&1, 2, elem(&1, 2) &&& bnot(@changed)), else: &1))
  # The first glyph of a syllable that `rphf` changed is a repha, and the first one that `pref` changed goes before the letter as a vowel sign does.
  def reph(glyphs, o), do: glyphs |> mark(:repha, @rphf, nil) |> clear(o)
  def pref(glyphs, _), do: mark(glyphs, :vpre, 1, nil)
  # `done` is the number of the syllable that needs no more.
  defp mark([], _, _, _), do: []
  defp mark([g | rest], kind, bits, done) do
    i = elem(elem(g, 6), 0)
    cond do
      i == done -> [g | mark(rest, kind, bits, done)]
      (elem(g, 5) &&& bits) == 0 -> [g | mark(rest, kind, bits, i)]
      changed?(g) -> [put_elem(g, 6, put_elem(elem(g, 6), 2, kind)) | mark(rest, kind, bits, i)]
      true -> [g | mark(rest, kind, bits, done)]
    end
  end

  def first(glyphs, o), do: glyphs |> Syllables.circles(o.circle, nil) |> Syllables.each(fn t, type, _ -> if type in [:joiner, :numeral, :hieroglyph, :other], do: t, else: order(t) end)

  @ligated 1 <<< 30
  @signs Map.new(~w(fabv fblw fpst fmabv fmblw fmpst mabv mblw mpst mpre vabv vblw vpst vpre vmabv vmblw vmpst vmpre)a, &{&1, true})
  defp order(t) do
    n = tuple_size(t)
    t = if n > 1 and kind(t, 0) == :repha, do: repha(t, 1, n), else: t
    front(t, 0, 0, n)
  end
  # A virama that is still to see.
  defp virama?(t, i), do: kind(t, i) in [:h, :hvm, :is] and (elem(elem(t, i), 2) &&& @ligated) == 0
  # A repha goes behind the letters, up to the first sign.
  defp repha(t, i, n) do
    cond do
      is_map_key(@signs, kind(t, i)) or virama?(t, i) -> t |> Syllables.merge(0, i) |> Syllables.move(0, i - 1)
      i == n - 1 -> t |> Syllables.merge(0, n) |> Syllables.move(0, i)
      true -> repha(t, i + 1, n)
    end
  end
  # A sign before the letter goes to the front, or behind the last virama. `to` is that place. Of a sign that a lookup cut, only the first piece goes.
  defp front(t, i, _, n) when i >= n, do: t
  defp front(t, i, to, n) do
    cond do
      virama?(t, i) -> front(t, i + 1, i + 1, n)
      to < i and kind(t, i) in [:vpre, :vmpre] and elem(elem(t, i), 4) <= 0 -> t |> Syllables.merge(to, i + 1) |> Syllables.move(i, to) |> front(i + 1, to, n)
      true -> front(t, i + 1, to, n)
    end
  end

  # ---- Mongolian

  # A selector (U+180B to U+180D, U+180F) takes the form of the character before it. An item is that of Vole.Text.Shape, and 30 are the bits of the four forms.
  def selectors(items) do
    items |> Enum.map_reduce(0, fn one, form ->
      form = if elem(one, 0) in [0x180B, 0x180C, 0x180D, 0x180F], do: form, else: elem(one, 5) &&& 30
      {put_elem(one, 5, elem(one, 5) ||| form), form}
    end) |> elem(0)
  end
end
