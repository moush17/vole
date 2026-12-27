defmodule Vole.Text.Indic do
  @moduledoc false
  # The syllables of nine scripts of India and the order of their glyphs, after the pages "Developing OpenType Fonts for ..." of Microsoft.
  # The tables of scripts and places, the grammar and the order are after the source of HarfBuzz 15, `hb-ot-shaper-indic.cc`, `hb-ot-shaper-indic.hh` and `hb-ot-shaper-indic-machine.rl`. Its license is in registry/HARFBUZZ-LICENSE.txt.
  # Vole.Text.Shape calls `syllables/1`, `first/2` and `last/2` between the features of a font. The places in the seventh part of a glyph are the numbers below.
  import Bitwise
  import Vole.Text.Syllables, only: [kind: 2, mask: 4]
  alias Vole.Text.{Syllables, Unicode}

  # The script: {tags, virama, where a reph goes, how a reph is written, do the letters before the main one take `blwf` too}.
  @scripts %{
    Deva: {~w(dev2 deva), 0x94D, :before_post, :plain, true}, Beng: {~w(bng2 beng), 0x9CD, :after_sub, :plain, true}, Guru: {~w(gur2 guru), 0xA4D, :before_sub, :plain, true},
    Gujr: {~w(gjr2 gujr), 0xACD, :before_post, :plain, true}, Orya: {~w(ory2 orya), 0xB4D, :after_main, :plain, true}, Taml: {~w(tml2 taml), 0xBCD, :after_post, :plain, true},
    Telu: {~w(tel2 telu), 0xC4D, :after_post, :joiner, false}, Knda: {~w(knd2 knda), 0xCCD, :after_post, :plain, false}, Mlym: {~w(mlm2 mlym), 0xD4D, :after_main, :letter, true}}
  def tags, do: Map.new(@scripts, fn {script, {tags, _, _, _, _}} -> {script, tags} end)

  # The places in a syllable, in their order.
  [start: 0, reph: 1, before_sign: 2, before: 3, main: 4, after_main: 5, above: 6, before_sub: 7, below: 8, after_sub: 9, before_post: 10, post: 11, after_post: 12, modifier: 13, last: 14]
  |> Enum.each(fn {name, n} -> Module.put_attribute(__MODULE__, name, n) end)

  # ---- The categories

  # The words: a virama takes the vowel from the letter before it and joins that letter with the next one. When nothing joins, it shows as a stroke. A nukta is a dot that makes another letter. A reph is an RA with a virama
  # at the start of a syllable, which becomes a hook over the letters behind it. So र्कि is RA, virama, KA and the sign I, and it shows as the sign I, KA and the hook.
  # The names: `:c` consonant, `:ra` RA, `:cs` a consonant that has the next one below it, `:cm` a consonant as a sign on another one, `:repha` a reph that is a character of its own, `:v` vowel that stands alone,
  # `:m` vowel sign, `:mpst` a vowel sign that can stand behind `:sm`, `:h` virama, `:n` nukta, `:rs` a sign that changes the row of a letter, `:sm` a sign at the end such as anusvara and visarga,
  # `:smpst` such a sign with no place, `:a` an accent of the Vedas, `:symbol` a sign that is a syllable by itself, `:holder` a digit or another stand-in for a letter, `:circle` the dotted circle,
  # `:zwj :zwnj` the joiners, and `:x` all others.
  @kinds %{Avagraha: :symbol, Bindu: :sm, Brahmi_Joining_Number: :holder, Cantillation_Mark: :a, Consonant: :c, Consonant_Dead: :c, Consonant_Final: :cm, Consonant_Head_Letter: :c,
    Consonant_Initial_Postfixed: :c, Consonant_Killer: :m, Consonant_Medial: :cm, Consonant_Placeholder: :holder, Consonant_Preceding_Repha: :repha, Consonant_Subjoined: :cm,
    Consonant_Succeeding_Repha: :cm, Consonant_With_Stacker: :cs, Gemination_Mark: :sm, Invisible_Stacker: :h, Joiner: :zwj, Non_Joiner: :zwnj, Nukta: :n, Number: :holder, Number_Joiner: :holder,
    Pure_Killer: :m, Register_Shifter: :rs, Syllable_Modifier: :sm, Tone_Mark: :n, Virama: :h, Visarga: :sm, Vowel: :v, Vowel_Dependent: :m, Vowel_Independent: :v}
  # What fonts expect in another way than Unicode says. These exceptions and the places by block in `sign` are after `gen-indic-table.py` of HarfBuzz, and the letters that stay whole
  # in Vole.Text.Shape after `hb-ot-shaper-indic.cc`.
  @other Map.new(
    for(c <- [0x2015, 0x2022, 0x25FB, 0x25FC, 0x25FD, 0x25FE, 0x9FC, 0xC80, 0xD04], do: {c, :holder}) ++ for(c <- [0x930, 0x9B0, 0x9F0, 0xA30, 0xAB0, 0xB30, 0xBB0, 0xC30, 0xCB0, 0xD30], do: {c, :ra}) ++
    for(c <- [0x1CE2..0x1CE8, [0x1CED]], c <- c, do: {c, :a}) ++ for(c <- [0xA8F2..0xA8F7, 0x1CE9..0x1CEC, 0x1CEE..0x1CF1], c <- c, do: {c, :symbol}) ++
    [{0x11301, :sm}, {0x11302, :sm}, {0x11303, :sm}, {0x1133B, :n}, {0x1133C, :n}, {0x953, :sm}, {0x954, :sm}, {0xA40, :mpst}, {0xA72, :c}, {0xA73, :c}, {0xA51, :m}, {0xAFB, :n}, {0xB55, :n}, {0x25CC, :circle}])
  @right [:Right, :Bottom_And_Right, :Left_And_Right, :Top_And_Bottom_And_Right, :Top_And_Left_And_Right, :Top_And_Right]
  @bottom [:Bottom, :Top_And_Bottom, :Top_And_Bottom_And_Left]
  sign = fn c, place ->
    side = cond do place in @right -> 0; place in @bottom -> 2; place == :Left -> 3; true -> 1 end
    # A row is a block of 128 characters: the place of a sign on the right, above and below.
    rows = %{0x12 => {@after_sub, @after_sub, @after_sub}, 0x13 => {@after_post, @after_sub, @after_sub}, 0x14 => {@after_post, @after_post, @after_post}, 0x15 => {@after_post, @after_sub, @after_post},
      0x16 => {@after_post, @after_main, @after_sub}, 0x17 => {@after_post, @after_sub, @after_post}, 0x18 => {if(c <= 0xC42, do: @before_sub, else: @after_sub), @before_sub, @before_sub},
      0x19 => {if(c < 0xCC3 or c > 0xCD6, do: @before_sub, else: @after_sub), @before_sub, @before_sub}, 0x1A => {@after_post, @after_sub, @after_post}}
    if side == 3, do: @before_sign, else: rows |> Map.get(c >>> 7, {@after_sub, @after_sub, @after_sub}) |> elem(side)
  end
  known = for {a, b, kind, place} <- Unicode.indic(), c <- a..b, c < 0xD80 or c in 0x1CD0..0x1CFF or c in 0x2000..0x25CC or c in 0xA8E0..0xA8FF or c in [0x11301, 0x11302, 0x11303, 0x1133B, 0x1133C], into: %{} do
    {c, {if(kind in [:Bindu, :Gemination_Mark, :Syllable_Modifier, :Visarga] and place == nil, do: :smpst, else: Map.get(@kinds, kind, :x)), place}}
  end
  @categories known |> Map.merge(Map.new(@other, fn {c, kind} -> {c, {kind, known[c] && elem(known[c], 1)}} end)) |> Map.new(fn {c, {kind, place}} ->
    {c, {kind, cond do
      c == 0xA51 -> @below
      c == 0xB01 -> @before_sub
      kind in [:c, :cs, :ra, :cm, :v, :holder, :circle] -> @main
      kind in [:m, :mpst] -> sign.(c, place)
      kind in [:sm, :smpst, :a, :symbol] -> @modifier
      # Only `last` matters here, because the order gives these the place of the glyph before them.
      true -> @last
    end}}
  end)
  @doc "The seventh part of a glyph from its character."
  def part(c), do: (case @categories do %{^c => {kind, place}} -> {0, nil, kind, place, c}; _ -> {0, nil, :x, @last, c} end)

  # ---- The syllables

  n = [{:maybe, [{:maybe, :zwnj}, :rs]}, {:maybe, [:n, {:maybe, :n}]}]
  z = {:or, [:zwj, :zwnj]}
  sm = {:or, [:sm, :smpst]}
  reph = {:or, [[:ra, :h], :repha]}
  consonant = [{:or, [:c, :ra]}, {:maybe, :zwj}, n]
  signs = {:many, [{:many, z}, {:or, [:m, [{:maybe, sm}, :mpst]]}, {:maybe, :n}, {:maybe, :h}]}
  tail = [{:maybe, [{:maybe, z}, sm, {:maybe, sm}, {:maybe, :zwnj}]}, {:many, :a}]
  halant = [{:maybe, z}, :h, {:maybe, [:zwj, {:maybe, :n}]}]
  rest = [{:many, [halant, consonant]}, {:maybe, :cm}, {:or, [halant, [:h, :zwnj], signs]}, tail]
  @machine Syllables.machine(
    consonant: [{:maybe, {:or, [:repha, :cs]}}, consonant, rest],
    vowel: [{:maybe, reph}, :v, n, {:or, [:zwj, rest]}],
    standalone: [{:or, [[{:maybe, {:or, [:repha, :cs]}}, :holder], [{:maybe, reph}, :circle]]}, n, rest],
    symbol: [:symbol, {:maybe, :n}, tail],
    other: :smpst,
    broken: [{:maybe, reph}, n, rest])

  def syllables(glyphs), do: Syllables.number(glyphs, @machine)

  # ---- The plan

  @features [nukt: 1, akhn: 1, rphf: 1 <<< 14, rkrf: 1, pref: 1 <<< 15, blwf: 1 <<< 16, abvf: 1 <<< 17, half: 1 <<< 18, pstf: 1 <<< 19, vatu: 1, cjct: 1]
  @later ~w(init pres abvs blws psts haln)
  @bits Map.new(for({tag, bit} <- @features, bit > 1, do: {Atom.to_string(tag), bit}))
  def bits, do: @bits
  @doc "What a feature does not skip (`:zwj`, `:zwnj`), and if it stays in one `:syllable`."
  def sees, do: Map.merge(Map.new(~w(locl ccmp), &{&1, [:syllable]}), Map.new(Enum.map(@features, &Atom.to_string(elem(&1, 0))) ++ @later, &{&1, [:zwj, :zwnj, :syllable]}))
  def stages(common), do: [:syllables, ~w(locl ccmp), :first] ++ Enum.map(@features, &[Atom.to_string(elem(&1, 0))]) ++ [:last, @later ++ (common -- ["liga"])]

  @doc "What the order needs to know about a font. `tag` is the script that the font has, and `has` says if it has a feature. In the order of a text, `would.(tags, glyphs)` says if one of these features changes all these glyphs."
  def plan(script, tag, cmap, has) do
    {_, virama, reph, how, both} = @scripts[script]
    %{script: script, old: tag != nil and not String.ends_with?(tag, "2"), virama: cmap[virama], reph: reph, how: how, both: both, circle: cmap[0x25CC],
      mask: Map.new(for tag <- [:rphf, :pref, :blwf, :abvf, :half, :pstf, :init], do: {tag, if(has.(Atom.to_string(tag)), do: if(tag == :init, do: 16, else: @features[tag]), else: 0)})}
  end

  # ---- The order before the features

  @letters [:c, :cs, :ra, :cm, :v, :holder, :circle]
  @ligated 1 <<< 30
  @many 1 <<< 28
  defp place(t, i), do: elem(elem(elem(t, i), 6), 3)
  defp place(t, i, place), do: put_elem(t, i, (g = elem(t, i); put_elem(g, 6, put_elem(elem(g, 6), 3, place))))
  # A ligature is no letter, virama or joiner any more.
  defp one?(t, i, kinds), do: (elem(elem(t, i), 2) &&& @ligated) == 0 and kind(t, i) in kinds
  defp letter?(t, i), do: one?(t, i, @letters)
  defp joiner?(t, i), do: one?(t, i, [:zwj, :zwnj])
  defp halant?(t, i), do: one?(t, i, [:h])
  defp glyph(t, i), do: elem(elem(t, i), 0)

  def first(glyphs, o) do
    glyphs = if o.virama, do: Enum.map(glyphs, &consonant(&1, o)), else: glyphs
    glyphs |> Syllables.circles(o.circle, @last) |> Syllables.each(fn t, type, _ -> if type in [:symbol, :other], do: t, else: first_order(t, o) end)
  end
  # The font says which consonants have a form below or after the main one.
  defp consonant(g, o) do
    with {_, _, _, @main, _} = part <- elem(g, 6) do
      {c, v} = {elem(g, 0), o.virama}
      cond do
        o.would.(~w(blwf vatu), [v, c]) or o.would.(~w(blwf vatu), [c, v]) -> put_elem(g, 6, put_elem(part, 3, @below))
        o.would.(~w(pstf pref), [v, c]) or o.would.(~w(pstf pref), [c, v]) -> put_elem(g, 6, put_elem(part, 3, @post))
        true -> g
      end
    else
      _ -> g
    end
  end
  defp first_order(t, o) do
    n = tuple_size(t)
    # RA, virama and U+200D of Kannada is the RA with a letter below it, and not a reph.
    t = if o.script == :Knda and n >= 3 and one?(t, 0, [:ra]) and halant?(t, 1) and one?(t, 2, [:zwj]), do: t |> Syllables.merge(1, 3) |> Syllables.move(1, 2), else: t
    limit = cond do
      o.mask.rphf != 0 and n >= 3 and ((o.how == :plain and not joiner?(t, 2)) or (o.how == :joiner and kind(t, 2) == :zwj)) ->
        two = [glyph(t, 0), glyph(t, 1)]
        if o.would.(~w(rphf), two) or (o.how == :joiner and o.would.(~w(rphf), two ++ [glyph(t, 2)])), do: joiners(t, 2), else: 0
      o.how == :letter and kind(t, 0) == :repha -> joiners(t, 1)
      true -> 0
    end
    base = base(t, n - 1, limit, if(limit > 0, do: 0, else: n), false)
    # A reph needs another letter that it stands on.
    reph = limit > 0 and not (base == 0 and limit <= 2)
    t = Enum.reduce(0..(base - 1)//1, t, &place(&2, &1, min(@before, place(&2, &1))))
    t = if base < n, do: place(t, base, @main), else: t
    t = if reph, do: place(t, 0, @reph), else: t
    t = if o.old, do: old_halant(t, base, n, o.script == :Knda), else: t
    t = t |> small_marks(0, n, @start) |> with_letter(base + 1, n, base)
    {t, base} = sorted(t, n, base, o)
    # The letters take the features of their places.
    t = if reph, do: mask(t, 0, Enum.find(0..(n - 1), n, &(place(t, &1) != @reph)), o.mask.rphf), else: t
    t = mask(t, 0, base, o.mask.half ||| if(not o.old and o.both, do: o.mask.blwf, else: 0))
    t = mask(t, base + 1, n, o.mask.blwf ||| o.mask.abvf ||| o.mask.pstf)
    t = if o.old and o.script == :Deva do
      # The form of RA below a letter, such as in KRA, comes from `blwf` in old fonts.
      Enum.reduce(0..(base - 2)//1, t, fn i, t -> if kind(t, i) == :ra and kind(t, i + 1) == :h and (i + 2 == base or kind(t, i + 2) != :zwj), do: mask(t, i, i + 2, o.mask.blwf), else: t end)
    else
      t
    end
    at = o.mask.pref != 0 && base + 2 < n && Enum.find((base + 1)..(n - 2)//1, &o.would.(~w(pref), [glyph(t, &1), glyph(t, &1 + 1)]))
    t = if at, do: mask(t, at, at + 2, o.mask.pref), else: t
    # A letter before U+200C takes no half form.
    Enum.reduce(1..(n - 1)//1, t, fn i, t -> if joiner?(t, i) and kind(t, i) == :zwnj, do: whole(t, i - 1, o.mask.half), else: t end)
  end
  defp joiners(t, i), do: if(i < tuple_size(t) and joiner?(t, i), do: joiners(t, i + 1), else: i)
  defp base(t, i, limit, base, below) do
    if letter?(t, i) do
      case place(t, i) do
        p when p == @below or (p == @post and not below) -> if i > limit, do: base(t, i - 1, limit, i, below or p == @below), else: i
        _ -> i
      end
    else
      # A virama with U+200D asks for a half form, so the letters before it do not count.
      if (i > 0 and kind(t, i) == :zwj and kind(t, i - 1) == :h) or i <= limit, do: base, else: base(t, i - 1, limit, base, below)
    end
  end
  # An old font has the virama behind the consonant that it belongs to.
  defp old_halant(t, base, n, once) do
    with i when i != nil <- Enum.find((base + 1)..(n - 1)//1, &(kind(t, &1) == :h)),
         j when j != nil <- Enum.find((n - 1)..(i + 1)//-1, &(letter?(t, &1) or (once and kind(t, &1) == :h))), true <- kind(t, j) != :h do
      Syllables.move(t, i, j)
    else
      _ -> t
    end
  end
  # A joiner, a nukta and a virama stay with the glyph before them.
  defp small_marks(t, n, n, _), do: t
  defp small_marks(t, i, n, last) do
    cond do
      kind(t, i) in [:zwj, :zwnj, :n, :rs, :cm, :h] ->
        # But a virama does not go to the front with a sign.
        now = if kind(t, i) == :h and last == @before_sign, do: Enum.find_value((i - 1)..0//-1, last, &(place(t, &1) != @before_sign && place(t, &1))), else: last
        t |> place(i, now) |> small_marks(i + 1, n, last)
      place(t, i) != @modifier ->
        t = if kind(t, i) == :mpst and i > 0 and kind(t, i - 1) == :sm, do: place(t, i - 1, place(t, i)), else: t
        small_marks(t, i + 1, n, place(t, i))
      true -> small_marks(t, i + 1, n, last)
    end
  end
  # What stands before a consonant after the main one goes with it.
  defp with_letter(t, i, n, _) when i >= n, do: t
  defp with_letter(t, i, n, last) do
    cond do
      letter?(t, i) -> (last + 1)..(i - 1)//1 |> Enum.reduce(t, &if(place(&2, &1) < @modifier, do: place(&2, &1, place(&2, i)), else: &2)) |> with_letter(i + 1, n, i)
      kind(t, i) in [:m, :mpst] -> with_letter(t, i + 1, n, i)
      true -> with_letter(t, i + 1, n, last)
    end
  end
  defp sorted(t, n, _, o) do
    list = t |> Tuple.to_list() |> Enum.with_index() |> Enum.sort_by(fn {g, _} -> elem(elem(g, 6), 3) end)
    {front, rest} = Enum.split_while(list, fn {g, _} -> elem(elem(g, 6), 3) != @main end)
    # Two signs before the letter: the last one comes first, and each one keeps its nukta behind it.
    {start, signs} = Enum.split_while(front, fn {g, _} -> elem(elem(g, 6), 3) != @before_sign end)
    {signs, later} = Enum.split_while(signs, fn {g, _} -> elem(elem(g, 6), 3) == @before_sign end)
    signs = if match?([_, _ | _], signs), do: signs |> Enum.reverse() |> Enum.chunk_while([], fn {g, _} = one, all -> if(elem(elem(g, 6), 2) in [:m, :mpst], do: {:cont, [one | all], []}, else: {:cont, [one | all]}) end, &{:cont, &1, []}) |> Enum.concat(), else: signs
    front = start ++ signs ++ later
    base = length(front)
    {list, from} = Enum.unzip(front ++ rest)
    t = List.to_tuple(list)
    t = if o.old or n > 127, do: Syllables.merge(t, base, n), else: moved(t, base, n, List.to_tuple(from), MapSet.new())
    {t, base}
  end
  # Glyphs that changed places have one cluster together: from each place to the one where its glyph stood, until it comes back.
  defp moved(t, i, n, _, _) when i >= n, do: t
  defp moved(t, i, n, from, seen) do
    if MapSet.member?(seen, i) or elem(from, i) == i do
      moved(t, i + 1, n, from, seen)
    else
      circle = [i | Enum.take_while(Stream.iterate(elem(from, i), &elem(from, &1)), &(&1 != i))]
      t |> Syllables.merge(max(base_of(t), Enum.min(circle)), Enum.max(circle) + 1) |> moved(i + 1, n, from, MapSet.union(seen, MapSet.new(circle)))
    end
  end
  defp base_of(t), do: Enum.find(0..(tuple_size(t) - 1), tuple_size(t), &(place(t, &1) == @main))
  defp whole(t, i, half) do
    t = put_elem(t, i, (g = elem(t, i); put_elem(g, 5, elem(g, 5) &&& bnot(half))))
    if i > 0 and not letter?(t, i), do: whole(t, i - 1, half), else: t
  end

  # ---- The order after the features that make the forms

  def last(glyphs, o), do: Syllables.each(glyphs, fn t, _, before -> last_order(t, before, o) end)

  defp last_order(t, before, o) do
    n = tuple_size(t)
    # A ligature that a lookup cut again can give the virama back.
    t = Enum.reduce(0..(n - 1), t, fn i, t ->
      {g, _, k, _, _, _, part} = glyph = elem(t, i)
      if g == o.virama and (k &&& (@ligated ||| @many)) == (@ligated ||| @many), do: put_elem(t, i, glyph |> put_elem(2, k &&& bnot(@ligated ||| @many)) |> put_elem(6, put_elem(part, 2, :h))), else: t
    end)
    {t, base, pref} = last_base(t, n, o)
    {t, base} = if n > 1 and base > 0, do: signs(t, n, base, o), else: {t, base}
    {t, base} = if n > 1 and place(t, 0) == @reph and (kind(t, 0) == :repha) != ligature?(t, 0), do: reph(t, n, base, o), else: {t, base}
    t = if pref, do: before_main(t, n, base, o), else: t
    # The first form of a sign at the start of a word, in Bengali.
    if place(t, 0) == @before_sign and not (before != nil and word?(elem(elem(before, 6), 4))), do: mask(t, 0, 1, o.mask.init), else: t
  end
  defp ligature?(t, i), do: (elem(elem(t, i), 2) &&& (@ligated ||| @many)) == @ligated
  defp word?(c) do
    {_, _, script, _, _, word, flags} = Unicode.of(c)
    (flags &&& 3) != 0 or word in [:aletter, :hebrew_letter, :extend, :format, :zwj, :katakana] or script in [:Hani, :Hira, :Kana]
  end

  defp last_base(t, n, o) do
    pref = o.mask.pref != 0
    case Enum.find(0..(n - 1), &(place(t, &1) >= @main)) do
      nil -> {t, no_base(t, n), pref}
      base ->
        # A RA that the font did not change is the main letter itself.
        at = pref && Enum.find((base + 1)..(n - 1)//1, &((elem(elem(t, &1), 5) &&& o.mask.pref) != 0))
        {t, base, pref} = if at && not ligature?(t, at) do
          base = Enum.find(at..(n - 1), n, &(not halant?(t, &1)))
          {if(base < n, do: place(t, base, @main), else: t), base, false}
        else
          {t, base, pref}
        end
        cond do
          base == n -> {t, no_base(t, n), pref}
          true ->
            {t, base} = if o.script == :Mlym, do: below(t, base + 1, n, base), else: {t, base}
            {t, down(t, if(base > 0 and place(t, base) > @main, do: base - 1, else: base), n), pref}
        end
    end
  end
  defp no_base(t, n), do: if(one?(t, n - 1, [:zwj]), do: down(t, n - 1, n), else: n)
  defp down(t, base, n), do: if(base < n and base > 0 and one?(t, base, [:n, :h]), do: down(t, base - 1, n), else: base)
  # A letter below that the font has no form for is the main one, as in Malayalam.
  defp below(t, i, n, base) do
    i = joiners(t, i)
    if i < n and halant?(t, i) do
      i = joiners(t, i + 1)
      if i < n and letter?(t, i) and place(t, i) == @below, do: t |> place(i, @main) |> below(i + 1, n, i), else: below(t, i + 1, n, base)
    else
      {t, base}
    end
  end

  # The signs before the letter stand behind the last virama that is still there.
  defp signs(t, n, base, o) do
    to = if base == n, do: base - 2, else: base - 1
    to = if o.script in [:Mlym, :Taml], do: to, else: virama(t, max(to, 0), n)
    if to > 0 and place(t, to) != @before_sign do
      {t, base, _} = Enum.reduce(to..1//-1, {t, base, to}, fn i, {t, base, to} ->
        if place(t, i - 1) == @before_sign do
          base = if i - 1 < base and base <= to, do: base - 1, else: base
          {t |> Syllables.move(i - 1, to) |> Syllables.merge(to, min(n, base + 1)), base, to - 1}
        else
          {t, base, to}
        end
      end)
      {t, base}
    else
      i = Enum.find(0..(base - 1), &(place(t, &1) == @before_sign))
      {if(i, do: Syllables.merge(t, i, min(n, base + 1)), else: t), base}
    end
  end
  defp virama(t, i, n) do
    i = Enum.find(i..0//-1, 0, &one?(t, &1, [:m, :mpst, :h]))
    cond do
      not halant?(t, i) or place(t, i) == @before_sign -> 0
      i + 1 < n and kind(t, i + 1) == :zwj and i > 0 -> virama(t, i - 1, n)
      true -> i
    end
  end

  defp reph(t, n, base, o) do
    halant = Enum.find(1..(base - 1)//1, &halant?(t, &1))
    to = cond do
      halant -> if halant + 1 < base and joiner?(t, halant + 1), do: halant + 1, else: halant
      o.reph == :after_main and base < n -> while(t, base, n, &(&1 <= @after_main))
      o.reph == :after_sub and base < n -> while(t, base, n, &(&1 not in [@post, @after_post, @modifier]))
      true ->
        to = Enum.find((n - 1)..1//-1, 0, &(place(t, &1) != @modifier))
        # Behind the signs, but before a virama that still shows.
        if halant?(t, to), do: to - Enum.count((base + 1)..(to - 1)//1, &(kind(t, &1) in [:m, :mpst])), else: to
    end
    {t |> Syllables.merge(0, to + 1) |> Syllables.move(0, to), if(0 < base and base <= to, do: base - 1, else: base)}
  end
  defp while(t, i, n, fun), do: if(i + 1 < n and fun.(place(t, i + 1)), do: while(t, i + 1, n, fun), else: i)

  # The form of RA that stands before the main letter.
  defp before_main(t, n, base, o) do
    at = Enum.find((base + 1)..(n - 1)//1, &((elem(elem(t, &1), 5) &&& o.mask.pref) != 0))
    if at && ligature?(t, at) do
      to = if o.script in [:Mlym, :Taml], do: base, else: Enum.find(base..1//-1, 0, &one?(t, &1 - 1, [:m, :mpst, :h]))
      to = if to > 0 and halant?(t, to - 1) and joiner?(t, to), do: to + 1, else: to
      t |> Syllables.merge(to, at + 1) |> Syllables.move(at, to)
    else
      t
    end
  end
end
